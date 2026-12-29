import XCTest
@testable import PairxChatCore

/// Files of a protected chat never reach the chat's own uploads, which the server can read — whatever happens to the connection
/// or the chat while they wait. Looked at where the bytes leave.
@MainActor final class UploadRouteTests: ScriptedChatCase {
    /// The chat's plain uploads. Answers as the server does; `held`: the next one waits.
    private final class Spy: MediaTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var sent: [String] = []
        private var gate: CheckedContinuation<Void, Never>?
        private var holds = false
        var puts: [String] { lock.withLock { sent } }
        func hold() { lock.withLock { holds = true } }
        func release() { lock.withLock { defer { gate = nil }; return gate }?.resume() }
        var waiting: Bool { lock.withLock { gate != nil } }
        func perform(_ request: URLRequest, body: Data?) async throws -> (Data, Int) {
            let path = request.url!.path, id = request.url!.lastPathComponent
            let wait = lock.withLock { sent.append(path); defer { holds = false }; return holds }
            if wait { await withCheckedContinuation { c in lock.withLock { gate = c } } }
            return (try JSONSerialization.data(withJSONObject: ["photo_id": id, "media_id": id]), 200)
        }
        func cancelAll() {}
    }
    /// A ticket that can be waited for: the last wait before an upload leaves.
    private final class SlowSession: SessionProvider, @unchecked Sendable {
        private let lock = NSLock()
        private var gate: CheckedContinuation<Void, Never>?
        private var holds = false
        func hold() { lock.withLock { holds = true } }
        var waiting: Bool { lock.withLock { gate != nil } }
        func release() { lock.withLock { defer { gate = nil }; return gate }?.resume() }
        func ticket() async throws -> ChatTicket {
            if lock.withLock({ defer { holds = false }; return holds }) { await withCheckedContinuation { c in lock.withLock { gate = c } } }
            return ChatTicket(ticket: "t", url: URL(string: "wss://example.invalid/ws/chat")!)
        }
        func avatar(account: String) async throws -> String? { nil }
    }
    private enum Kind: CaseIterable { case photo, video, file, voice, circle, album, mixedAlbum, composerPhoto, composerFile }
    private let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 16, 0x4A, 0x46, 0x49, 0x46, 0, 1, 1, 0, 0, 1, 0, 1, 0, 0, 0xFF, 0xD9])

    override func tearDown() async throws {
        try await super.tearDown()
        EncryptedMedia.shared.forget()
    }

    private func send(_ kind: Kind, _ store: ChatStore, to chat: String) {
        let photo = { AlbumItemDraft(key: ChatIDs.messageKey(), photo: PhotoDraft(id: ChatIDs.messageKey(), image: self.jpeg.base64EncodedString())) }
        let media = { (kind: MediaKind) in AlbumItemDraft(key: ChatIDs.messageKey(), media: MediaDraft(id: ChatIDs.messageKey(), kind: kind, name: "a.mp4", size: 3, bytes: Data([1, 2, 3]), poster: self.jpeg)) }
        switch kind {
        case .photo: XCTAssertTrue(store.sendMedia([photo()], caption: "", grouped: false, to: chat))
        case .video: XCTAssertTrue(store.sendMedia([media(.video)], caption: "", grouped: false, to: chat))
        case .file: XCTAssertTrue(store.sendMedia([media(.file)], caption: "", grouped: false, to: chat))
        case .voice: XCTAssertNotNil(store.sendVoice(Data([1]), duration: 1))
        case .circle: XCTAssertNotNil(store.sendVideoCircle(Data([1]), duration: 2))
        case .album: XCTAssertTrue(store.sendMedia([photo(), photo()], caption: "", grouped: true, to: chat))
        case .mixedAlbum: XCTAssertTrue(store.sendMedia([photo(), media(.video)], caption: "", grouped: true, to: chat))
        case .composerPhoto: store.attach(photo: jpeg, to: chat); XCTAssertTrue(store.send(""))
        case .composerFile: store.attach(media: media(.file).media!, to: chat); XCTAssertTrue(store.send(""))
        }
    }
    /// A store in the chat `row`, its plain uploads seen by the spy.
    private func open(_ row: @escaping () -> Conversation, storage: Bool) async -> (ChatStore, Spy, SlowSession) {
        server.features += ["albums", "video_circle"] + (storage ? ["encrypted_media"] : [])
        server.hosts = storage ? ["127.0.0.1:9"] : []
        server.log = []; server.networkGone = false
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(row())
            case "messages": return ["messages": [Any]()]
            case "media_upload_begin": return nil
            case "send", "send_album": return ScriptedServer.Refusal(code: 503)
            default: return [String: Any]()
            }
        }
        let spy = Spy(), session = SlowSession()
        let store = await make(timeout: 0.5, media: MediaClient(tickets: TicketCache(provider: session, maxAge: 0), transport: spy))
        store.resendPauses = []
        await wait("the list") { store.connected && !store.conversations.isEmpty && !store.loading }
        store.open(store.conversations[0])
        await wait("open") { !store.loading && store.historyFresh }
        return (store, spy, session)
    }
    private var secret: Conversation { var c = chat("400"); c.mobile_account_id = "b"; c.e2ee_since = "1"; return c }
    private var plain: Conversation { var c = chat("400"); c.mobile_account_id = "b"; return c }

    /// The connection goes while the file waits for its place, and while the storage is asked; then it comes back.
    func testALostConnectionDoesNotSendAProtectedChatsFilesInTheOpen() async {
        for kind in Kind.allCases {
            for point in ["place", "begin", "before"] {
                let features = server.features
                let (store, spy, _) = await open({ self.secret }, storage: true)
                XCTAssertTrue(store.selected!.isProtected && store.storageReady)
                if point == "place" { store.uploadsGoing = ["x", "y"] }
                if point == "before" { server.drop(); await wait("off") { !store.connected } }
                send(kind, store, to: "400")
                if point == "place" { await wait("in line \(kind)") { store.uploadLine.count == 1 } }
                if point == "begin" { await wait("asked \(kind)") { self.server.count("media_upload_begin") > 0 } }
                if point != "before" { server.drop(); await wait("off") { !store.connected } }
                store.uploadsGoing = []
                await pause(0.15)
                XCTAssertEqual(spy.puts, [], "\(kind), lost at \(point)")
                let asked = server.count("media_upload_begin")
                server.networkGone = false
                await wait("back") { store.connected }
                await wait("it goes the storage's way, \(kind), \(point)") { self.server.count("media_upload_begin") > asked }
                XCTAssertEqual(spy.puts, [], "\(kind), after \(point)")
                store.teardown(); server.features = features
            }
        }
    }

    /// A server without the storage: the chat turns protected while its file waits for a place, or for the ticket — the last
    /// wait there is; and while the first picture of an album goes up.
    func testAChatThatTurnsProtectedMeanwhileKeepsItsFiles() async {
        for kind in Kind.allCases {
            for point in ["place", "ticket"] {
                var row = plain
                let features = server.features
                let (store, spy, session) = await open({ row }, storage: false)
                if point == "place" { store.uploadsGoing = ["x", "y"] } else { session.hold() }
                send(kind, store, to: "400")
                if point == "place" { await wait("in line \(kind)") { store.uploadLine.count == 1 } } else { await wait("the ticket \(kind)") { session.waiting } }
                row = secret
                store.refresh(); await wait("protected") { store.selected?.isProtected == true }
                store.uploadsGoing = []; session.release()
                await pause(0.15)
                XCTAssertEqual(spy.puts, [], "\(kind), at \(point)")
                store.teardown(); server.features = features
            }
        }
        var row = plain
        let (store, spy, _) = await open({ row }, storage: false)
        spy.hold()
        send(.album, store, to: "400")
        await wait("the first goes") { spy.waiting }
        row = secret
        store.refresh(); await wait("protected") { store.selected?.isProtected == true }
        spy.release(); await pause(0.15)
        XCTAssertEqual(spy.puts.count, 1, "the one sent while the chat was open, and no other")
    }

    /// What was once written for a protected chat, and what nothing is known of, is refused by the upload itself.
    func testTheOpenUploadRefusesByItself() async {
        let (store, spy, _) = await open({ self.plain }, storage: false)
        for (conversation, marked) in [("400", true), ("777", false)] {
            do {
                try await store.uploadOpen(.photo(id: ChatIDs.messageKey(), jpeg: jpeg), conversation: conversation, marked: marked, shared: false)
                XCTFail("it went")
            } catch { XCTAssertEqual((error as? ChatError)?.code, 0) }
        }
        XCTAssertEqual(spy.puts, [])
        // An open chat's goes, where there is no storage; and not where there is one, though the connection is away.
        send(.photo, store, to: "400"); await wait("it goes") { spy.puts.count == 1 }
        store.teardown()
        let (other, seen, _) = await open({ self.plain }, storage: true)
        other.uploadsGoing = ["x", "y"]
        send(.photo, other, to: "400"); await wait("in line") { other.uploadLine.count == 1 }
        server.drop(); await wait("off") { !other.connected }
        other.uploadsGoing = []; await pause(0.15)
        XCTAssertEqual(seen.puts, [])
    }
}
