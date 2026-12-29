import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// A protected chat opens at once with what the device's archive has, and nothing of it goes anywhere else
/// (ChatStore+Ahead.swift).
@MainActor final class SealedFreshTests: ScriptedChatCase {
    private var folder: URL!, stand: SealedStand!, keys: [String: AccountKey] = [:], alice: SealedChats!, bob: SealedChats!, group = Data()
    private let disk = MemoryHistoryStorage()
    /// The chat's messages on the server: ten of before its protection (8991…9000), then sealed ones.
    private var said: [Message] = []
    private var unread = 0, mark: String?, archived = false
    private let secret = "СЕКРЕТ"

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sealed-fresh-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        stand = SealedStand(); keys = [:]; unread = 0; mark = nil
        alice = try stand.engine("alice", 1, in: folder, keys: &keys)
        bob = try stand.engine("bob", 2, in: folder, keys: &keys)
        group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
        said = (8991...9000).map { message($0, "7001") }
        for _ in 0..<3 { try await say() }
    }
    override func tearDown() async throws {
        try await super.tearDown()
        try? FileManager.default.removeItem(at: folder)
    }
    /// Bob says one more; `broken`: a block that does not open.
    @discardableResult private func say(broken: Bool = false) async throws -> Message {
        let id = 8991 + said.count, entry = "k\(id)"
        let content = try SealedContent(sentAt: 1_000_000, text: "\(secret) \(id)").encoded()
        let block = try await bob.seal(.message, conversation: 7001, group: group, peer: "alice", entry: Data(entry.utf8), content: content).block
        var message = Message(id: String(id), conversation_id: "7001", sender_id: "2", text: "", created_at: 1_000, client_message_id: entry)
        message.sealed = SealedBlock(block: (broken ? Data(block.reversed()) : block).base64EncodedString(), group_id: group.base64EncodedString(), ring_version: 1, entry_id: entry)
        said.append(message)
        return message
    }
    private func row(protected: Bool = true) -> Conversation {
        var chat = Conversation(id: "7001", peer_id: "2", name: "Боб", last_at: 5, unread: unread)
        chat.mobile_account_id = "bob"; chat.last_id = said.last?.id; chat.last_sender_id = "2"; chat.read_id = mark
        if archived { chat.is_archived = true }
        guard protected else { return chat }
        chat.last_sealed = said.last?.sealed
        chat.e2ee_since = "9000"; chat.generations = [ChatGeneration(group_id: group.base64EncodedString(), from_message_id: "9000")]
        return chat
    }
    private func serve() {
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.row(), self.chat("2"))
            case "messages":
                let end = params["cursor"] as? String
                let rows = self.said.filter { row in end.map { ChatIDs.before(row.id, $0) } ?? true }.suffix(50)
                return ["messages": rows.map { self.json($0) }, "next_cursor": rows.first.map { $0.id == "8991" ? "" : $0.id } ?? ""]
            default: return [String: Any]()
            }
        }
    }
    private func archive() throws -> SealedArchive { try XCTUnwrap(SealedArchive.open(folder: folder.appendingPathComponent("archive"), key: Data(repeating: 1, count: 32))) }
    private func store(_ archive: SealedArchive) async -> ChatStore {
        serve()
        let store = ChatStore(account: "alice", demo: nil, dependencies: .init(session: ScriptedSession(), transports: server, outbox: Outbox(storage: MemoryOutboxStorage()),
                                                                               history: HistoryCache(account: "alice", storage: disk), media: nil), requestTimeout: 2)
        (store.client as? ChatClient)?.delay = { (_: Int) in 0.02 }
        // The background reading of the search is not what is tested here.
        store.sealedBackfillAllowed = { false }
        store.setActive(true)
        await store.start()
        store.useSealed(alice, archive: archive)
        await wait("connected") { store.connected && !store.conversations.isEmpty && !store.loading }
        return store
    }
    private func ids(_ store: ChatStore) -> [String] { store.messages.map(\.id) }
    /// Nothing the chat says is in the plain file or in what is kept to be written there.
    private func nowhere(_ store: ChatStore, file: StaticString = #filePath, line: UInt = #line) async {
        await store.history.flush()
        XCTAssertFalse(disk.rows.values.contains { $0.contains(secret) }, "in the plain file", file: file, line: line)
        XCTAssertFalse(store.history.messages("7001").contains { $0.sealed != nil || $0.text.contains(secret) }, "in the plain cache", file: file, line: line)
    }

    /// The chat was open before its protection and its plain history stayed: it opened with that, and its newest messages
    /// waited for the server although the device had them.
    func testItOpensWithTheArchiveAndNotWithWhatWasBeforeProtection() async throws {
        let before = HistoryCache(account: "alice", storage: disk); before.writeDelay = 0
        before.save(self: "1", conversations: [row(protected: false)], open: "7001", messages: Array(said.prefix(10))); await before.flush()
        let kept = try archive()
        let first = await store(kept)
        await wait("read ahead") { kept.count(conversation: "7001") == 3 }
        first.teardown(); await pause(0.05)
        server.networkGone = true
        serve()
        let store = ChatStore(account: "alice", demo: nil, dependencies: .init(session: ScriptedSession(), transports: server, outbox: Outbox(storage: MemoryOutboxStorage()),
                                                                               history: HistoryCache(account: "alice", storage: disk), media: nil), requestTimeout: 2)
        defer { store.teardown() }
        store.setActive(true); await store.start()
        store.useSealed(alice, archive: kept)
        store.open(id: "7001")
        await wait("without the network") { self.ids(store).last == "9003" }
        XCTAssertEqual(store.messages.last?.text, "\(secret) 9003")
        XCTAssertEqual(ids(store), (8991...9003).map(String.init), "with what was said before it: the two touch")
        await nowhere(store)
    }

    func testALiveMessageIsThereBeforeTheServerAnswers() async throws {
        let kept = try archive(), store = await store(kept)
        defer { store.teardown() }
        await wait("read ahead") { kept.count(conversation: "7001") == 3 }; await pause(0.1)
        let asked = server.count("messages")
        let came = try await say(); unread = 1; mark = "9003"
        server.push(arrives(came, seq: 1))
        await wait("in the archive") { kept.count(conversation: "7001") == 4 }; await pause(0.05)
        XCTAssertEqual(server.count("messages"), asked, "nothing is asked for it")
        server.answer = { _, _ in nil }
        store.open(id: "7001")
        await wait("shown") { !store.loading }
        XCTAssertEqual(store.messages.last?.text, "\(secret) 9004"); XCTAssertTrue(store.openedWhole)
        XCTAssertEqual(server.count("read"), 0)
        await nowhere(store)
    }

    func testAfterAReturnItIsReadAhead() async throws {
        let kept = try archive(), store = await store(kept)
        defer { store.teardown() }
        await wait("read ahead") { kept.count(conversation: "7001") == 3 }
        server.drop(); await wait("away") { !store.connected }
        for _ in 0..<70 { try await say() }
        unread = 70; mark = "9003"; server.networkGone = false
        await wait("all of it", 8) { kept.count(conversation: "7001") == 73 }; await pause(0.05)
        server.answer = { _, _ in nil }
        store.open(id: "7001")
        await wait("shown") { !store.loading }
        XCTAssertTrue(store.openedWhole); XCTAssertTrue(ids(store).contains("9004")); XCTAssertEqual(ids(store).last, "9073")
        await nowhere(store)
    }

    /// Hundreds unread, but the archive has the last read one: one page joins it, and the chat opens whole.
    func testWithManyUnreadItIsStillReadAheadWhereTheArchiveHasTheLastReadOne() async throws {
        server.features.append("history_around")
        let kept = try archive(), store = await store(kept)
        defer { store.teardown() }
        store.showsWindows = true
        await wait("read ahead") { kept.count(conversation: "7001") == 3 }; await pause(0.1)
        server.drop(); await wait("away") { !store.connected }
        for _ in 0..<5 { try await say() }
        unread = 400; mark = "9003"; server.networkGone = false
        await wait("the rest") { kept.count(conversation: "7001") == 8 }
    }

    /// Opened at its first unread message, the chat gives the archive two runs of messages: the next time, without the network,
    /// it is not shown as if one followed the other. Archived, it is not read ahead, so nothing was known of it before.
    func testAPartOfTheHistoryIsNotGivenAgainAsTheWhole() async throws {
        for _ in 0..<120 { try await say() }
        unread = 120; mark = "9003"; archived = true
        server.features.append("history_around")
        let kept = try archive(), store = await store(kept)
        defer { store.teardown() }
        store.showsWindows = true
        let answer = server.answer
        server.answer = { [unowned self] op, params in
            guard op == "messages", params["from_unread"] as? Bool == true else { return answer(op, params) }
            return ["messages": self.said.prefix(38).map { self.json($0) }, "next_cursor": "", "newer_cursor": "9028"]
        }
        store.open(id: "7001")
        await wait("at the first unread") { store.window != nil && !store.loading }
        XCTAssertEqual(ids(store), (8991...9028).map(String.init))
        await wait("both in the archive", 8) { kept.count(conversation: "7001") == 78 }; await pause(0.1)
        store.back(); server.drop(); await wait("away") { !store.connected }
        store.open(id: "7001"); await wait("shown") { !store.messages.isEmpty }
        XCTAssertEqual(ids(store), (9074...9123).map(String.init))
        await nowhere(store)
    }

    /// A block that does not open is not in the archive: what is after it is not shown as if it followed what is before.
    func testAMessageThatDoesNotOpenIsNoHole() async throws {
        let kept = try archive(), store = await store(kept)
        defer { store.teardown() }
        await wait("read ahead") { kept.count(conversation: "7001") == 3 }; await pause(0.1)
        let broken = try await say(broken: true), next = try await say()
        server.push(arrives(broken, seq: 1)); server.push(arrives(next, seq: 2))
        await wait("the last is kept") { kept.count(conversation: "7001") == 4 }; await pause(0.2)
        let answer = server.answer
        server.answer = { _, _ in nil }
        store.open(id: "7001"); await wait("shown") { !store.loading }
        XCTAssertFalse(ids(store).contains("9003") && ids(store).contains("9005") && !ids(store).contains("9004"))
        store.back(); server.answer = answer
        store.open(id: "7001")
        await wait("whole", 6) { self.ids(store).suffix(3) == ["9003", "9004", "9005"] }
        await wait("said") { store.messages.first { $0.id == "9004" }?.sealedState == .unverified }
    }

    /// The app starts without a network: nobody can say yet whether this device still counts, and the engine is not here.
    /// What the device opened before is read all the same, what is written waits, and all of it goes once the keys come.
    func testWithoutTheAnswerAboutTheKeysItReadsWhatWasKept() async throws {
        let kept = try archive()
        let first = await store(kept)
        await wait("read ahead") { kept.count(conversation: "7001") == 3 }
        await wait("the row is said") { first.conversations.first { $0.id == "7001" }?.last_text == "\(self.secret) 9003" }
        await first.history.flush()
        first.teardown(); await pause(0.05)
        server.networkGone = true
        serve()
        let queue = SealedOutboxStorage(plain: MemoryOutboxStorage())
        var dependencies = ChatStore.Dependencies(session: ScriptedSession(), transports: server, outbox: Outbox(storage: queue),
                                                  history: HistoryCache(account: "alice", storage: disk), media: nil)
        dependencies.sealedOutbox = queue
        let store = ChatStore(account: "alice", demo: nil, dependencies: dependencies, requestTimeout: 2)
        defer { store.teardown() }
        (store.client as? ChatClient)?.delay = { (_: Int) in 0.02 }
        store.sealedBackfillAllowed = { false }
        store.setActive(true); await store.start()
        store.readKept(kept)
        XCTAssertFalse(store.sealedReady)
        store.open(id: "7001")
        await wait("without the network") { self.ids(store).last == "9003" }
        XCTAssertEqual(store.messages.last?.text, "\(secret) 9003")
        XCTAssertFalse(store.messages.contains { $0.sealedState == .locked })
        await wait("its row") { store.conversations.first { $0.id == "7001" }?.last_text == "\(self.secret) 9003" }

        store.send("ответ без сети")
        await wait("kept") { store.pending.first?.sealed == true && (try? kept.queuedKeys().count) == 1 }

        // The network is back before the answer about the keys: nothing goes yet, in the open least of all.
        server.networkGone = false
        await wait("connected", 8) { store.connected && store.historyFresh }; await pause(0.2)
        XCTAssertEqual(server.count("send"), 0)
        XCTAssertEqual(store.pending.map(\.status), [.uncertain])

        let answer = server.answer
        server.answer = { [unowned self] op, params in
            guard op == "send" else { return answer(op, params) }
            var sent = Message(id: "9004", conversation_id: "7001", sender_id: "1", text: "", created_at: 2_000, client_message_id: params["client_message_id"] as? String)
            if let sealed = params["sealed"] as? [String: Any], let block = sealed["block"] as? String, let group = sealed["group_id"] as? String, let key = sent.client_message_id {
                sent.sealed = SealedBlock(block: block, group_id: group, ring_version: 1, entry_id: key)
            }
            return ["message": self.json(sent)]
        }
        store.useSealed(alice, archive: kept)
        await wait("it goes once the keys are here") { self.server.count("send") == 1 && store.pending.isEmpty }
        XCTAssertNotNil(server.log.first { $0.op == "send" }?.params["sealed"])
        await pause(0.2)
        XCTAssertEqual(server.count("send"), 1)
        XCTAssertEqual(try kept.queuedKeys(), [])
        await nowhere(store)
    }

    /// The service answered that this device does not count: nothing of what was read stays on the screens.
    func testARefusedDeviceStopsReadingWhatWasKept() async throws {
        let kept = try archive()
        let first = await store(kept)
        await wait("read ahead") { kept.count(conversation: "7001") == 3 }
        first.teardown(); await pause(0.05)
        server.networkGone = true
        let store = ChatStore(account: "alice", demo: nil, dependencies: .init(session: ScriptedSession(), transports: server, outbox: Outbox(storage: MemoryOutboxStorage()),
                                                                               history: HistoryCache(account: "alice", storage: disk), media: nil), requestTimeout: 2)
        defer { store.teardown() }
        store.setActive(true); await store.start()
        store.readKept(kept)
        store.open(id: "7001")
        await wait("read") { self.ids(store).last == "9003" }
        store.useSealed(nil)
        XCTAssertTrue(store.sealedOpened.isEmpty); XCTAssertNil(store.sealedArchive)
        store.back(); store.open(id: "7001"); await pause(0.1)
        XCTAssertFalse(store.messages.contains { $0.text.contains(secret) })
    }
}
