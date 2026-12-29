import XCTest
@testable import PairxChatCore

/// The chat's server as a closure: what it answers to each operation, frames pushed by hand, a network that can be taken away.
/// Unlike `DemoChatServer` the store runs as in the app (`demo: nil`): the cache, the drafts and the guards of protected chats
/// are the real ones.
final class ScriptedServer: ChatTransportFactory, @unchecked Sendable {
    /// Answers `held` later; `go` gives the answer, or a `Refusal`.
    final class Held { var go: ((Any) -> Void)? }
    struct Refusal { let code: Int; var reason: String? }
    /// nil: no answer ever comes.
    var answer: (String, [String: Any]) -> Any? = { _, _ in [String: Any]() }
    var log: [(op: String, params: [String: Any])] = []
    var features = ["events", "chat_list", "cloud_drafts", "groups", "scheduled_messages", "polls", "app_state"]
    /// The media storage's, as `ready` names them; a loopback one is not looked for on the network (BucketRoute).
    var hosts: [String] = []
    var sockets: [Socket] = []
    /// What each socket said of itself.
    var identified: [[String: Any]] = []
    var networkGone = false
    /// Accepts the socket and then says nothing.
    var silent = false

    func make() -> ChatTransport { let socket = Socket(self); sockets.append(socket); return socket }
    func push(_ frame: [String: Any]) { sockets.last!.push(frame) }
    func count(_ op: String) -> Int { log.filter { $0.op == op }.count }
    func drop() { networkGone = true; sockets.last!.close() }

    final class Socket: ChatTransport, @unchecked Sendable {
        private let server: ScriptedServer
        let frames: AsyncStream<ServerFrame>
        private var out: AsyncStream<ServerFrame>.Continuation?
        private(set) var closed = false
        /// It was told `ready`: a gateway sends no event before that.
        private(set) var ready = false
        init(_ server: ScriptedServer) {
            self.server = server
            var stored: AsyncStream<ServerFrame>.Continuation?
            frames = AsyncStream { stored = $0 }
            out = stored
        }
        func open(url: URL) async throws { if server.networkGone { throw ChatError.transport("no network") } }
        func send(_ data: Data) async throws {
            let body = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            await MainActor.run { self.take(body) }
        }
        @MainActor private func take(_ body: [String: Any]) {
            let op = body["op"] as! String, id = body["id"] as! Int
            if op == "identify" { server.identified.append(body); if !server.silent { ready = true; push(["type": "ready", "user_id": "1", "features": server.features, "media_hosts": server.hosts]) }; return }
            server.log.append((op, body))
            guard let value = server.answer(op, body) else { return }
            if let held = value as? Held { held.go = { [weak self] in self?.reply(id, $0) } } else { reply(id, value) }
        }
        private func reply(_ id: Int, _ value: Any) {
            if let refusal = value as? Refusal { push(["id": id, "ok": false, "code": refusal.code, "message": "refused"].merging(refusal.reason.map { ["reason": $0] } ?? [:]) { $1 }) }
            else { push(["id": id, "ok": true, "data": value]) }
        }
        func push(_ frame: [String: Any]) {
            let data = try! JSONSerialization.data(withJSONObject: frame)
            out?.yield(try! ChatProtocol.decode(String(decoding: data, as: UTF8.self)))
        }
        func close() { closed = true; out?.finish() }
    }
}

final class ScriptedSession: SessionProvider, @unchecked Sendable {
    func ticket() async throws -> ChatTicket { ChatTicket(ticket: "t", url: URL(string: "wss://example.invalid/ws/chat")!) }
    func avatar(account: String) async throws -> String? { nil }
}

/// A store on a `ScriptedServer`, and what its tests say it with.
@MainActor class ScriptedChatCase: XCTestCase {
    var account: String { "scripted-account" }
    let server = ScriptedServer()
    private var stores: [ChatStore] = []

    override func tearDown() async throws {
        stores.forEach { $0.teardown() }; stores = []
        try? FileManager.default.removeItem(at: StickerLibraryStore.file(account: account))
    }

    func json<T: Encodable>(_ value: T) -> Any { try! JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
    func wait(_ what: String, _ timeout: TimeInterval = 4, file: StaticString = #filePath, line: UInt = #line, until condition: @escaping () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition() && Date() < end { try? await Task.sleep(nanoseconds: 3_000_000) }
        XCTAssertTrue(condition(), "timed out: \(what)", file: file, line: line)
    }
    func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    func chat(_ id: String, group: Bool = false, unread: Int = 0, pts: Int? = nil, last: String? = nil) -> Conversation {
        var chat = Conversation(id: id, peer_id: group ? "" : "9" + id, name: "chat" + id, last_at: 5, unread: unread)
        if group { chat.kind = "group"; chat.rights = 255 }
        chat.pts = pts.map(String.init); chat.last_id = last
        return chat
    }
    func message(_ id: Int, _ chat: String, _ text: String? = nil, from sender: String = "2", key: String? = nil) -> Message {
        Message(id: String(id), conversation_id: chat, sender_id: sender, text: text ?? "m\(id)", created_at: Double(id), client_message_id: key)
    }
    func page(_ ids: ClosedRange<Int>, _ chat: String, cursor: String = "") -> [String: Any] { ["messages": ids.map { json(message($0, chat)) }, "next_cursor": cursor] }
    func list(_ chats: Conversation...) -> [String: Any] { ["conversations": chats.map { json($0) }] }
    /// A message as the gateway tells it live: without `message_id`, which only edits and deletions carry.
    func arrives(_ message: Message, pts: Int? = nil, seq: Int) -> [String: Any] {
        var frame: [String: Any] = ["type": "changed", "event": "message", "conversation_id": message.conversation_id, "seq": String(seq), "message": json(message)]
        if let pts { frame["pts"] = String(pts) }
        return frame
    }

    func make(outbox: OutboxStorage = MemoryOutboxStorage(), history: HistoryStorage = MemoryHistoryStorage(), writeDelay: UInt64 = 0, starts: Bool = true,
              timeout: TimeInterval = 2, media: MediaClient? = nil) async -> ChatStore {
        let cache = HistoryCache(account: account, storage: history); cache.writeDelay = writeDelay
        let store = ChatStore(account: account, demo: nil, dependencies: .init(session: ScriptedSession(), transports: server, outbox: Outbox(storage: outbox),
                                                                               history: cache, media: media), requestTimeout: timeout)
        (store.client as? ChatClient)?.delay = { (_: Int) in 0.02 }
        stores.append(store)
        store.setActive(true)
        if starts { await store.start() }
        return store
    }
    /// A store connected, with its first list.
    func connected(history: HistoryStorage = MemoryHistoryStorage(), outbox: OutboxStorage = MemoryOutboxStorage()) async -> ChatStore {
        let store = await make(outbox: outbox, history: history)
        await wait("the first list") { store.connected && !store.conversations.isEmpty && !store.loading }
        return store
    }
    func open(_ store: ChatStore, _ id: String, shows count: Int) async {
        store.open(store.conversations.first { $0.id == id }!)
        await wait("the history") { store.messages.count == count && !store.loading && store.historyFresh }
        await pause(0.05)
    }
}
