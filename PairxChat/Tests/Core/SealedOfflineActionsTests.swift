import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// The same in a protected chat (ChatStore+Wishes.swift): the words wait in the device's archive and
/// nowhere else, and go sealed or not at all.
@MainActor final class SealedOfflineActionsTests: ScriptedChatCase {
    private var folder: URL!, stand: SealedStand!, keys: [String: AccountKey] = [:], alice: SealedChats!, bob: SealedChats!, group = Data()
    private let disk = MemoryHistoryStorage()
    /// 9001 is Bob's, 9002 mine.
    private var rows: [Message] = []
    private let secret = "СЕКРЕТ"

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sealed-actions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        stand = SealedStand(); keys = [:]
        alice = try stand.engine("alice", 1, in: folder, keys: &keys)
        bob = try stand.engine("bob", 2, in: folder, keys: &keys)
        group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
        rows = [try await row("9001", from: "2", by: bob, to: "alice"), try await row("9002", from: "1", by: alice, to: "bob")]
        serve()
    }
    override func tearDown() async throws {
        try await super.tearDown()
        try? FileManager.default.removeItem(at: folder)
    }
    private func row(_ id: String, from sender: String, by engine: SealedChats, to peer: String) async throws -> Message {
        let entry = "k" + id, content = try SealedContent(sentAt: 1_000_000, text: "\(secret) \(id)").encoded()
        let block = try await engine.seal(.message, conversation: 7001, group: group, peer: peer, entry: Data(entry.utf8), content: content).block
        var message = Message(id: id, conversation_id: "7001", sender_id: sender, text: "", created_at: 1_000, client_message_id: entry)
        message.sealed = SealedBlock(block: block.base64EncodedString(), group_id: group.base64EncodedString(), ring_version: 1, entry_id: entry)
        return message
    }
    private func serve() {
        server.answer = { [unowned self] op, params in
            let id = params["message_id"] as? String ?? "", sealed = params["sealed"] as? [String: Any]
            let index = self.rows.firstIndex { $0.id == id }
            switch op {
            case "list":
                var chat = Conversation(id: "7001", peer_id: "2", name: "Боб", last_at: 5, unread: 0)
                chat.mobile_account_id = "bob"; chat.last_id = self.rows.last?.id; chat.last_sender_id = self.rows.last?.sender_id; chat.last_sealed = self.rows.last?.sealed
                chat.e2ee_since = "9000"; chat.generations = [ChatGeneration(group_id: self.group.base64EncodedString(), from_message_id: "9000")]
                return self.list(chat, self.chat("2"))
            case "messages":
                guard params["conversation_id"] as? String == "7001" else { return ["messages": [Any](), "next_cursor": ""] }
                return ["messages": self.rows.filter { id.isEmpty || $0.id == id }.map { self.json($0) }, "next_cursor": ""]
            case "react":
                guard let index, let sealed, let block = sealed["block"] as? String, let entry = sealed["entry_id"] as? String else { return ScriptedServer.Refusal(code: 412, reason: "e2ee_required") }
                self.rows[index].sealed_reactions = (self.rows[index].sealed_reactions ?? []).filter { $0.user_id != "1" }
                    + [SealedReactionRow(user_id: "1", block: block, entry_id: entry, group_id: sealed["group_id"] as? String ?? "")]
            case "edit":
                guard let index, let sealed, let block = sealed["block"] as? String, let entry = sealed["entry_id"] as? String else { return ScriptedServer.Refusal(code: 412, reason: "e2ee_required") }
                self.rows[index].sealed = SealedBlock(block: block, group_id: sealed["group_id"] as? String ?? "", entry_id: entry)
                self.rows[index].edited_at = 2_000
            case "delete": self.rows.removeAll { $0.id == id }
            default: break
            }
            return [String: Any]()
        }
    }
    private func archive() throws -> SealedArchive { try XCTUnwrap(SealedArchive.open(folder: folder.appendingPathComponent("archive"), key: Data(repeating: 1, count: 32))) }
    private func store() async -> ChatStore {
        let store = ChatStore(account: "alice", demo: nil, dependencies: .init(session: ScriptedSession(), transports: server, outbox: Outbox(storage: MemoryOutboxStorage()),
                                                                               history: HistoryCache(account: "alice", storage: disk), media: nil), requestTimeout: 2)
        (store.client as? ChatClient)?.delay = { (_: Int) in 0.02 }
        store.sealedBackfillAllowed = { false }
        store.resendPauses = [0.1, 0.1]; store.resendEvery = 0.2...0.25; store.wishLookPause = 0.05
        store.setActive(true)
        await store.start()
        return store
    }
    private func opened(_ store: ChatStore) async {
        await wait("connected") { store.connected && !store.conversations.isEmpty && !store.loading }
        store.open(id: "7001")
        await wait("opened") { store.messages.count == self.rows.count && store.messages.allSatisfy { $0.sealedState == .opened } && store.historyFresh }
        await pause(0.05)
    }
    private func edit(_ store: ChatStore, _ text: String) {
        guard let message = store.messages.first(where: { $0.id == "9002" }) else { return XCTFail("no message") }
        store.edit(message)
        XCTAssertTrue(store.send(text))
    }
    /// Neither on the disk in the open nor in anything sent.
    private func nowhere(_ store: ChatStore, file: StaticString = #filePath, line: UInt = #line) async {
        await store.history.flush()
        XCTAssertFalse(disk.rows.values.contains { $0.contains(secret) || $0.contains("👍") }, "in a plain file", file: file, line: line)
        for sent in server.log {
            let body = (try? JSONSerialization.data(withJSONObject: sent.params)).map { String(decoding: $0, as: UTF8.self) } ?? secret
            XCTAssertFalse(body.contains(secret), "sent in the open", file: file, line: line)
            if sent.op == "react" { XCTAssertEqual(sent.params["emoji"] as? String, "", file: file, line: line) }
        }
    }

    func testTheyWaitInTheArchiveAndGoSealed() async throws {
        let kept = try archive(), first = await store()
        first.useSealed(alice, archive: kept)
        await opened(first)
        server.drop(); await wait("away") { !first.connected }
        first.react("9001", emoji: "👍"); edit(first, "\(secret) новый")
        XCTAssertEqual(first.messages.map(\.text), ["\(secret) 9001", "\(secret) новый"])
        XCTAssertEqual(first.messages[0].reactions, [Reaction(emoji: "👍", count: 1, me: true)])
        await first.wishWriting?.value
        XCTAssertNotNil(kept.note("actions"))
        await nowhere(first)
        first.teardown(); await pause(0.05)

        // The next run, before the keys: they are shown, and nothing goes even with the connection up.
        let second = await store()
        defer { second.teardown() }
        XCTAssertTrue(second.wishes.isEmpty, "the plain file knows nothing of them")
        second.readKept(kept)
        await wait("from the archive") { second.wishes.items.count == 2 }
        server.networkGone = false
        await wait("connected") { second.connected && !second.catchingUp }
        second.open(id: "7001")
        await wait("shown") { second.messages.last?.text == "\(self.secret) новый" && second.messages.first?.reactions?.first?.me == true }
        await pause(0.3)
        XCTAssertEqual(server.count("edit") + server.count("react"), 0)
        second.useSealed(alice, archive: kept)
        await wait("sent", 8) { second.wishes.isEmpty && !second.wishesGoing }; await pause(0.1)
        XCTAssertEqual(server.count("edit"), 1); XCTAssertEqual(server.count("react"), 1)
        XCTAssertEqual(second.messages.map(\.text), ["\(secret) 9001", "\(secret) новый"])
        XCTAssertEqual(second.messages[0].reactions, [Reaction(emoji: "👍", count: 1, me: true)])
        await nowhere(second)
        // Bob reads it as an edit of my message.
        let block = try XCTUnwrap(rows[1].sealed), entry = Data(block.entry_id.utf8)
        let read = try await bob.open(.message, conversation: 7001, group: group, peer: "alice", entry: entry, author: "alice", recordedAt: 2_000,
                                      block: try XCTUnwrap(Data(base64Encoded: block.block)))
        let content = try SealedContent(decoding: read.content)
        XCTAssertEqual(content.text, "\(secret) новый"); XCTAssertEqual(content.editOf, "k9002")
        await second.wishWriting?.value
        XCTAssertNotEqual(kept.note("actions")?.isEmpty, false, "nothing is left in the archive")
    }

    /// The keys are refused: this session forgets the words at once, and shows the message as the server has it.
    func testWithoutTheKeysTheyAreOutOfSight() async throws {
        let store = await store()
        defer { store.teardown() }
        store.useSealed(alice, archive: try archive())
        await opened(store)
        server.drop(); await wait("away") { !store.connected }
        edit(store, "\(secret) новый"); store.delete("9001", forEveryone: false)
        store.useSealed(nil)
        XCTAssertEqual(store.wishes.items.map(\.kind), [.delete], "a deletion says nothing of the chat")
        XCTAssertFalse(store.messages.contains { $0.text.contains("новый") })
        server.networkGone = false
        await wait("deleted") { self.server.count("delete") == 1 }; await pause(0.2)
        XCTAssertEqual(server.count("edit"), 0)
        await nowhere(store)
    }

    /// My earlier reaction stays in the set the new one is sealed with, as the server has it by then.
    func testAReactionJoinsTheSetOnTheServer() async throws {
        let store = await store()
        defer { store.teardown() }
        store.useSealed(alice, archive: try archive())
        await opened(store)
        store.react("9001", emoji: "🔥")
        await wait("the first") { store.wishes.isEmpty && self.server.count("react") == 1 }
        XCTAssertEqual(store.messages[0].reactions, [Reaction(emoji: "🔥", count: 1, me: true)])
        server.drop(); await wait("away") { !store.connected }
        store.react("9001", emoji: "👍")
        XCTAssertEqual(Set((store.messages[0].reactions ?? []).filter(\.me).map(\.emoji)), ["🔥", "👍"])
        server.networkGone = false
        await wait("the second") { store.wishes.isEmpty && self.server.count("react") == 2 }; await pause(0.1)
        XCTAssertEqual(Set((store.messages[0].reactions ?? []).filter(\.me).map(\.emoji)), ["🔥", "👍"])
        XCTAssertEqual(rows[0].sealed_reactions?.count, 1)
        await nowhere(store)
    }

    /// The app is ended with my set on its way: the archive says that it left, and the next run only looks.
    func testAReactionSentAsTheAppEndedIsOnlyLookedFor() async throws {
        for does in [true, false] {
            server.log = []; server.networkGone = false; serve(); rows[0].sealed_reactions = nil
            let kept = try archive(), first = await store(), answers = server.answer
            first.useSealed(alice, archive: kept)
            await opened(first)
            var noted: [ActionWish] = []
            server.answer = { op, params in
                guard op == "react" else { return answers(op, params) }
                noted = kept.note("actions").flatMap { try? JSONDecoder().decode([ActionWish].self, from: $0) } ?? []
                if does { _ = answers(op, params) }
                return nil
            }
            first.react("9001", emoji: "👍")
            await wait("it left") { self.server.count("react") == 1 }
            XCTAssertEqual(noted.first?.uncertain, true, "the mark is in the archive before it leaves")
            first.teardown(); await pause(0.05)
            let second = await store()
            second.useSealed(alice, archive: kept)
            await wait("found out", 8) { second.wishArchive === kept && second.connected && second.wishes.isEmpty && !second.wishesGoing }
            await opened(second)
            await wait("shown") { (second.messages[0].reactions ?? []) == (does ? [Reaction(emoji: "👍", count: 1, me: true)] : []) }
            XCTAssertEqual(server.count("react"), 1)
            await nowhere(second)
            second.teardown(); await pause(0.05)
        }
    }

    /// Wanted while the chat was still open: the words leave the plain file only once the archive has them.
    func testAChatTurnedProtectedMovesThemIntoTheArchive() async throws {
        var wish = ActionWish(kind: .edit, message: "9002", conversation: "7001")
        wish.edit = ActionWish.Edit(text: "старые слова", original: "\(secret) 9002", known: ["\(secret) 9002"])
        HistoryCache(account: "alice", storage: disk).wishes.save([wish])
        let store = await store(), key = ActionWishFile.key("alice")
        defer { store.teardown() }
        await wait("the list") { store.connected && !store.conversations.isEmpty && !store.catchingUp }
        XCTAssertEqual(store.wishes.items.first?.sealed, true)
        XCTAssertTrue(disk.rows[key]?.contains("старые слова") == true, "there is nowhere else yet")
        await pause(0.2)
        XCTAssertEqual(server.count("edit"), 0)
        server.drop(); await wait("away") { !store.connected }
        let kept = try archive()
        store.useSealed(alice, archive: kept)
        await wait("moved") { self.disk.rows[key] == nil }
        let noted = try JSONDecoder().decode([ActionWish].self, from: try XCTUnwrap(kept.note("actions")))
        XCTAssertEqual(noted.map(\.id), [wish.id]); XCTAssertEqual(noted.first?.edit?.text, "старые слова")
        server.networkGone = false
        await wait("sent", 8) { store.wishes.isEmpty && self.server.count("edit") == 1 }
        XCTAssertEqual(server.log.last { $0.op == "edit" }?.params["text"] as? String, "")
    }

    /// Taken back while it is being sealed or is just leaving: whichever it was, the set of before is the one that stays, and a
    /// block that never left is not taken for the newest.
    func testATapTakenBackWhileItIsSealed() async throws {
        let store = await store()
        defer { store.teardown() }
        store.useSealed(alice, archive: try archive())
        await opened(store)
        store.react("9001", emoji: "🔥")
        await wait("the first") { store.wishes.isEmpty && self.server.count("react") == 1 }
        let newest = store.sealedReactionNewest["9001|1"]?.entry
        store.react("9001", emoji: "👍")
        for _ in 0..<3 { await Task.yield() }
        store.react("9001", emoji: "👍")
        await wait("nothing waits") { store.wishes.isEmpty && !store.wishesGoing }; await pause(0.1)
        if server.count("react") == 1 { XCTAssertEqual(store.sealedReactionNewest["9001|1"]?.entry, newest) }
        XCTAssertEqual(rows[0].sealed_reactions?.count, 1)
        XCTAssertEqual(store.messages[0].reactions, [Reaction(emoji: "🔥", count: 1, me: true)])
    }

    func testAnEditGivesWayToAnotherDevices() async throws {
        let store = await store()
        defer { store.teardown() }
        store.useSealed(alice, archive: try archive())
        await opened(store)
        server.drop(); await wait("away") { !store.connected }
        edit(store, "\(secret) с телефона")
        // My other device was first.
        var content = SealedContent(sentAt: 2_000_000, text: "\(secret) с компьютера"); content.editOf = "k9002"
        let block = try await alice.seal(.message, conversation: 7001, group: group, peer: "bob", entry: Data("other".utf8), content: try content.encoded()).block
        rows[1].sealed = SealedBlock(block: block.base64EncodedString(), group_id: group.base64EncodedString(), entry_id: "other"); rows[1].edited_at = 1_500
        server.networkGone = false
        await wait("said") { store.error == Strings.Store.editConflict }
        await wait("the other words") { store.messages.last?.text == "\(self.secret) с компьютера" }
        XCTAssertTrue(store.wishes.isEmpty); XCTAssertEqual(server.count("edit"), 0)
        await nowhere(store)
    }
}
