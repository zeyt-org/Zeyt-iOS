import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// A chat this device has seen protected stays protected here, whatever the server lists or gives (decision 5): nothing written in it leaves in the open, and an open row is never the other person's message.
/// What leaves is looked at in the frames themselves, between the store and the server.
private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

@MainActor final class ProtectedChatsTests: XCTestCase {
    /// Every frame the app sends, as JSON.
    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var frames: [[String: Any]] = []
        /// The messages that ever went, by their keys: whether each was sealed.
        private var messages: [String: Bool] = [:]
        func sealed(_ key: String) -> Bool? { lock.withLock { messages[key] } }
        /// A server that answers otherwise: what it gives instead of `data`, by the operation.
        private var instead: [String: @Sendable ([String: Any]) -> [String: Any]] = [:]
        private var asked: [Int: String] = [:]
        func answer(_ op: String, _ with: (@Sendable ([String: Any]) -> [String: Any])?) { lock.withLock { instead[op] = with } }
        func answered(_ frame: ServerFrame) -> ServerFrame {
            guard case let .response(id, _, data, _, _, _) = frame,
                  let with = lock.withLock({ asked[id].flatMap { instead[$0] } }) else { return frame }
            let given = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            return .response(id: id, ok: true, data: try? JSONSerialization.data(withJSONObject: with(given)), code: nil, message: nil)
        }
        func add(_ data: Data) {
            guard let frame = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            lock.withLock {
                frames.append(frame)
                if let id = frame["id"] as? Int, let op = frame["op"] as? String { asked[id] = op }
                if let key = frame["client_message_id"] as? String { messages[key] = frame["sealed"] != nil }
            }
        }
        func take() -> [[String: Any]] { lock.withLock { defer { frames = [] }; return frames } }
    }
    private final class Tap: ChatTransport, @unchecked Sendable {
        private let inner: ChatTransport, seen: Seen
        init(_ inner: ChatTransport, _ seen: Seen) { self.inner = inner; self.seen = seen }
        func open(url: URL) async throws { try await inner.open(url: url) }
        func send(_ data: Data) async throws { seen.add(data); try await inner.send(data) }
        var frames: AsyncStream<ServerFrame> {
            let (inner, seen) = (inner.frames, seen)
            return AsyncStream { out in
                let task = Task { for await frame in inner { out.yield(seen.answered(frame)) }; out.finish() }
                out.onTermination = { _ in task.cancel() }
            }
        }
        func close() { inner.close() }
    }
    private final class Taps: ChatTransportFactory, @unchecked Sendable {
        private let inner: DemoTransportFactory, seen: Seen
        init(_ inner: DemoTransportFactory, _ seen: Seen) { self.inner = inner; self.seen = seen }
        func make() -> ChatTransport { Tap(inner.make(), seen) }
    }
    /// The storage of what is remembered, which may not be readable or writable for a while.
    private final class Kept: HistoryStorage {
        struct Locked: Error {}
        var rows: [String: String] = [:], locked = false
        func read(key: String) throws -> String? { if locked { throw Locked() }; return rows[key] }
        func write(key: String, value: String) throws { if locked { throw Locked() }; rows[key] = value }
        func remove(key: String) throws { rows[key] = nil }
    }

    private var dir: URL!
    private var stand: SealedStand!
    private var keys: [String: AccountKey] = [:]
    private var alice: SealedChats!
    private var bob: SealedChats!
    private var group = Data()
    private var stores: [ChatStore] = []
    private let seen = Seen()
    private let kept = Kept()
    private let secret = "СЕКРЕТ"

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-protected-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stand = SealedStand(); keys = [:]
        alice = try stand.engine("alice", 1, in: dir, keys: &keys)
        bob = try stand.engine("bob", 2, in: dir, keys: &keys)
        group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
    }

    override func tearDown() async throws {
        stores.forEach { $0.teardown() }; stores = []
        try? FileManager.default.removeItem(at: dir)
    }

    private var protected: Conversation {
        var chat = Conversation(id: "7001", peer_id: "2", name: "Боб")
        chat.mobile_account_id = "bob"; chat.e2ee_since = "9000"; chat.e2ee_at = 1_000
        chat.generations = [ChatGeneration(group_id: group.base64EncodedString(), from_message_id: "9000")]
        return chat
    }
    /// The same chat as a server lists it that would have it open.
    private var opened: Conversation {
        var chat = protected
        chat.e2ee_since = nil; chat.e2ee_at = nil; chat.generations = nil
        return chat
    }
    private func shared(_ id: String, kind: String = "section") -> Conversation {
        var chat = Conversation(id: id, peer_id: "", name: "Канал")
        chat.kind = kind
        return chat
    }

    /// A start of the app: what it remembers and its queue are from before, its connection is up and its list is empty.
    private func store(outbox: OutboxStorage = MemoryOutboxStorage(), sealed: Bool = true, connects: Bool = true) async throws -> ChatStore {
        let server = DemoChatServer(empty: true)
        var dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: Taps(DemoTransportFactory(server: server), seen),
                                                  outbox: Outbox(storage: outbox), history: HistoryCache(account: "alice", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        dependencies.protectedChats = kept
        let store = ChatStore(account: "alice", demo: .data, dependencies: dependencies, requestTimeout: 1)
        // The demonstration's server stands in for the real one: the guard is as in the app.
        store.guardsInDemo = true
        stores.append(store)
        store.setActive(connects)
        await store.start()
        if connects { try await until("connected") { store.connected && store.outboxReady && !store.loading } }
        store.selfID = "1"
        if sealed { store.useSealed(alice) }
        if connects { _ = seen.take() }
        return store
    }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<1_000 where !condition() { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), what)
    }

    /// The chats the server lists from now on: the list is read again and again.
    private func lists(_ chats: [Conversation]) throws {
        let rows = UncheckedSendable(try JSONSerialization.jsonObject(with: JSONEncoder().encode(chats)))
        seen.answer("list") { _ in ["conversations": rows.value, "spaces": [Any]()] }
    }

    private func text(_ chat: String = "7001") -> PendingMessage { PendingMessage(key: ChatIDs.messageKey(), conversation: chat, text: secret, status: .sending) }

    /// The requests that went, and that none of them has the words in it.
    private func sent(_ what: String, file: StaticString = #filePath, line: UInt = #line) -> [[String: Any]] {
        let frames = seen.take()
        for frame in frames {
            XCTAssertFalse("\(frame)".contains(secret) || (try? JSONSerialization.data(withJSONObject: frame)).map { String(decoding: $0, as: UTF8.self).contains(secret) } == true,
                           "\(what): \(frame["op"] ?? "") has the words", file: file, line: line)
        }
        return frames.filter { ["send", "send_album", "forward_messages", "save_draft", "schedule_message", "edit", "react", "story_share", "link_preview"].contains($0["op"] as? String) }
    }

    // MARK: What leaves

    func testAChatOnceProtectedIsNeverWrittenIntoInTheOpen() async throws {
        let store = try await store()
        store.conversations = [protected]
        await store.transmit(text())
        XCTAssertEqual(sent("protected").filter { $0["sealed"] != nil }.count, 1)
        // The server lists it as an open chat: it is still sealed, for the generation this device knows.
        store.conversations([opened])
        XCTAssertTrue(store.conversations[0].isProtected)
        await store.transmit(text())
        XCTAssertEqual(sent("listed open").filter { $0["sealed"] != nil }.count, 1)
        // Its row is gone, and it is not on the screen.
        store.conversations([])
        await store.transmit(text())
        XCTAssertTrue(sent("gone").allSatisfy { $0["sealed"] != nil })
    }

    /// After a restart the list may not be there yet, or say otherwise; and the device may not be confirmed.
    func testARestartRemembers() async throws {
        var store = try await store()
        store.conversations = [protected]
        store.teardown()

        store = try await self.store()
        let waits = text()
        await store.transmit(waits)
        XCTAssertEqual(sent("no list yet").count, 0)
        XCTAssertEqual(store.pending.map(\.status), [.uncertain], "it waits")
        // Nor does one that says it is for a group, nor a request of its own.
        var group = text()
        group.shared = true
        await store.transmit(group)
        XCTAssertEqual(store.pending.map(\.status), [.uncertain, .uncertain])
        do {
            _ = try await store.client.request("send", ["conversation_id": "7001", "text": secret, "client_message_id": "k"], as: EmptyPayload.self)
            XCTFail("it went")
        } catch let error as ChatError { XCTAssertEqual(error.reason, "e2ee_required") }
        XCTAssertEqual(sent("no list yet, again").count, 0)
        XCTAssertNil(store.known("7001"))
        // The list comes, with the chat as an open one: it goes, sealed, by itself.
        store.conversations([opened])
        try await until("they went") { self.seen.sealed(waits.key) == true && self.seen.sealed(group.key) == true }
        XCTAssertTrue(sent("after the list").allSatisfy { $0["sealed"] != nil })
        store.teardown()

        store = try await self.store(sealed: false)
        store.conversations([opened])
        await store.transmit(text())
        XCTAssertEqual(sent("not confirmed").count, 0)
    }

    /// A revoked device is still in the chat, and its removal does not get to the server: the message waits in the queue,
    /// through a restart too, and nothing of it goes. Then it goes once, by its key, and the device cannot read it.
    func testAMessageWaitsUntilARevokedDeviceIsOut() async throws {
        let laptop = try stand.engine("alice", 3, in: dir, keys: &keys)
        await laptop.connected()
        let first = try await bob.seal(.message, conversation: 7001, group: group, peer: "alice", entry: Data("m0".utf8), content: Data("до".utf8))
        // It comes in by itself, and gets the keys once another device has handed them on.
        func reads() async throws {
            _ = try await laptop.open(.message, conversation: 7001, group: group, peer: "bob", entry: Data("m0".utf8), author: "bob", recordedAt: 1_000, block: first.block)
        }
        try? await reads()
        for engine in [alice!, bob!] { await engine.connected() }
        await laptop.connected()
        try await reads()
        let id = Data(repeating: 3, count: 16), device = try XCTUnwrap(stand.devices.first { $0.name == "alice-1" }).device
        XCTAssertTrue(try mlsGroupLoad(device: device, groupId: group).devices().contains { $0.deviceId == id })
        try device.noteRevoked(revocation: XCTUnwrap(keys["alice"]).revoke(accountId: "alice", accountKeyVersion: 1, deviceId: id, revokedAt: 2_000))
        for _ in 0..<50 { stand.fail("alice-1", "commit", .lostRequest) }

        let queue = MemoryOutboxStorage(), item = text()
        for start in 1...2 {
            let store = try await store(outbox: queue)
            store.conversations = [protected]
            if start == 1 { await store.transmit(item) } else { store.retryPending(item.key) }
            try await until("it waits, start \(start)") { store.pending.map(\.status) == [.uncertain] && store.pending.first?.key == item.key }
            XCTAssertEqual(sent("the device is still in, start \(start)").count, 0)
            XCTAssertNil(seen.sealed(item.key))
            XCTAssertEqual(try queue.list().map(\.key), [item.key])
            store.teardown()
        }

        stand.lock.withLock { stand.faults = [:] }
        let store = try await store(outbox: queue)
        store.conversations = [protected]
        store.retryPending(item.key)
        try await until("it goes") { self.seen.sealed(item.key) == true && store.pending.isEmpty }
        let went = sent("it goes")
        XCTAssertEqual(went.map { $0["client_message_id"] as? String }, [item.key])
        XCTAssertEqual(try queue.list().count, 0)
        XCTAssertFalse(try mlsGroupLoad(device: device, groupId: group).devices().contains { $0.deviceId == id })
        let sealed = try XCTUnwrap(went.first?["sealed"] as? [String: Any])
        let block = try XCTUnwrap((sealed["block"] as? String).flatMap { Data(base64Encoded: $0) }), entry = Data(item.key.utf8)
        await bob.connected()
        let opened = try await bob.open(.message, conversation: 7001, group: group, peer: "alice", entry: entry, author: "alice", recordedAt: 1_000, block: block)
        XCTAssertEqual(try SealedContent(decoding: opened.content).text, secret)
        await laptop.connected()
        do {
            _ = try await laptop.open(.message, conversation: 7001, group: group, peer: "bob", entry: entry, author: "alice", recordedAt: 1_000, block: block)
            XCTFail("the revoked device reads it")
        } catch {}
    }

    /// What was queued as a protected chat's message is never anything else.
    func testAQueuedSealedMessageNeverGoesOpen() async throws {
        let store = try await store()
        var item = text("7009")
        item.sealed = true
        var chat = Conversation(id: "7009", peer_id: "9", name: "Вера")
        chat.mobile_account_id = "vera"
        for rows in [[], [chat]] {
            store.conversations = rows
            await store.transmit(item)
            XCTAssertEqual(sent("\(rows.count) rows").count, 0)
        }
    }

    /// A chat this device knows nothing of waits for the list; groups and communities' channels, which are in no list,
    /// and chats known to be open go as before.
    func testOnlyAPersonalChatNobodyKnowsWaits() async throws {
        let queue = MemoryOutboxStorage()
        let store = try await store(outbox: queue)
        let unknown = PendingMessage(key: ChatIDs.messageKey(), conversation: "7010", text: "привет", status: .sending)
        await store.transmit(unknown)
        XCTAssertEqual(sent("unknown").count, 0)
        XCTAssertNil(store.pending.first?.sealed, "nothing says that it is protected")
        var open = Conversation(id: "7010", peer_id: "9", name: "Вера")
        open.mobile_account_id = "vera"
        store.conversations([open])
        try await until("it went") { self.seen.sealed(unknown.key) == false }

        store.open(shared("8001"))
        store.back()
        let said = PendingMessage(key: ChatIDs.messageKey(), conversation: "8001", text: "всем", status: .sending)
        _ = seen.take()
        await store.transmit(said)
        XCTAssertEqual(sent("a channel").count, 1)
        // One written without a connection goes after a restart, when the channel is in no list and not on the screen.
        store.teardown()
        let offline = try await self.store(outbox: queue, connects: false)
        offline.open(shared("8001"))
        offline.back()
        let waits = PendingMessage(key: ChatIDs.messageKey(), conversation: "8001", text: "ещё", status: .sending)
        await offline.transmit(waits)
        XCTAssertEqual(offline.pending.first { $0.key == waits.key }?.shared, true)
        offline.teardown()
        _ = seen.take()
        let again = try await self.store(outbox: queue)
        try await until("the channel's went") { self.seen.sealed(waits.key) == false }
        XCTAssertNil(again.known("8001"))
        // So does a reply to the notification of a channel that was never opened here.
        _ = seen.take()
        let replied = await again.replyFromNotification(conversation: "8002", text: "ответ", readUpTo: nil, shared: true)
        XCTAssertEqual(sent("a reply").count, 1)
        XCTAssertTrue(replied, "it went")
    }

    /// Two people have one chat, and so do «Заметки»: another one beside a protected one is not an open one.
    func testAnotherChatWithTheSamePersonIsNotOpen() async throws {
        let store = try await store()
        var notes = Conversation(id: "7002", peer_id: "1", name: "Заметки", is_saved: true)
        notes.e2ee_since = "0"
        var second = opened, others = notes
        second.id = "7101"; others.id = "7102"; others.e2ee_since = nil
        // In one answer, whichever comes first.
        store.conversations([second, others, protected, notes])
        XCTAssertEqual(store.conversations.filter(\.isProtected).count, 4)
        for id in ["7101", "7102"] {
            await store.transmit(text(id))
            XCTAssertEqual(sent(id).count, 0)
        }
        // Nor can the server say later that it is with someone else, and give a group of theirs.
        let eve = try stand.engine("eve", 5, in: dir, keys: &keys)
        let hers = try await eve.protect(conversation: "7777", peer: "alice")
        await alice.connected()
        let swapped = ["7101", "7102"].map { id -> Conversation in
            var chat = opened
            chat.id = id; chat.mobile_account_id = "eve"; chat.e2ee_since = "0"
            chat.generations = [ChatGeneration(group_id: hers.base64EncodedString(), from_message_id: "0")]
            return chat
        }
        store.conversations(swapped)
        for id in ["7101", "7102"] {
            let item = text(id)
            await store.transmit(item)
            XCTAssertEqual(sent(id).filter { $0["sealed"] != nil }.count, 0, "\(id) is sealed for her")
            XCTAssertNil(seen.sealed(item.key))
        }
        XCTAssertEqual(store.conversations.first { $0.id == "7101" }?.mobile_account_id, "bob")
        XCTAssertEqual(store.conversations.first { $0.id == "7102" }?.is_saved, true)
    }

    /// Who a protected chat is with is remembered too. Otherwise the server would name another person, and a group that
    /// person made with me: what I write to Bob would be sealed for them. Nor do «Заметки» become a chat with someone.
    func testTheServerDoesNotChangeWhoAChatIsWith() async throws {
        let eve = try stand.engine("eve", 5, in: dir, keys: &keys)
        let hers = try await eve.protect(conversation: "7777", peer: "alice")
        await alice.connected()
        let store = try await store()
        var notes = Conversation(id: "7002", peer_id: "1", name: "Заметки", is_saved: true)
        notes.e2ee_since = "0"
        store.conversations([protected, notes])
        var swapped = protected, given = notes
        for id in 0..<2 {
            let target = id == 0 ? "7001" : "7002"
            swapped.mobile_account_id = "eve"; given.mobile_account_id = "eve"; given.is_saved = false
            let generations = [ChatGeneration(group_id: hers.base64EncodedString(), from_message_id: "0")]
            swapped.generations = generations; given.generations = generations
            store.conversations([swapped, given])
            let item = text(target)
            await store.transmit(item)
            XCTAssertEqual(sent(target).filter { (($0["sealed"] as? [String: Any])?["group_id"] as? String) == hers.base64EncodedString() }.count, 0, "\(target) is sealed for her")
            XCTAssertNil(seen.sealed(item.key))
        }
        XCTAssertEqual(store.conversations.first { $0.id == "7001" }?.mobile_account_id, "bob")
        XCTAssertEqual(store.conversations.first { $0.id == "7002" }?.is_saved, true)
    }

    /// What is remembered cannot be read (a locked phone): no personal chat is open then.
    func testWithoutWhatIsRememberedNoPersonalChatIsOpen() async throws {
        var store = try await store()
        store.conversations = [protected]
        store.teardown()
        kept.locked = true
        store = try await self.store()
        var vera = Conversation(id: "7010", peer_id: "9", name: "Вера")
        vera.mobile_account_id = "vera"
        store.conversations([opened, vera])
        for id in ["7001", "7010"] { await store.transmit(text(id)) }
        XCTAssertEqual(sent("locked").count, 0)
        XCTAssertEqual(store.pending.map(\.status), [.uncertain, .uncertain], "they wait, and nothing of them was refused")
        store.open(shared("8001"))
        await store.transmit(PendingMessage(key: ChatIDs.messageKey(), conversation: "8001", text: "всем", status: .sending))
        XCTAssertEqual(sent("a channel").count, 1)
        store.back()
        // Read at last, it says which is which, and nothing of it was lost meanwhile.
        kept.locked = false
        store.conversations([opened, vera])
        XCTAssertEqual(store.conversations.map(\.isProtected), [true, false])
    }

    /// Whatever asks for it, a request with a person's words does not leave for a protected chat in the open.
    func testNoRequestTakesWordsOutOfAProtectedChat() async throws {
        let store = try await store()
        store.conversations = [protected]
        store.conversations([opened])
        store.messages = [Message(id: "8000", conversation_id: "7001", sender_id: "1", text: "до защиты", created_at: 900, client_message_id: ChatIDs.messageKey())]
        _ = seen.take()
        let requests: [(String, [String: Any])] = [
            ("send", ["conversation_id": "7001", "text": secret, "client_message_id": "k"]),
            ("send_album", ["conversation_id": "7001", "text": secret, "items": []]),
            ("forward_messages", ["conversation_id": "7001", "items": []]),
            ("save_draft", ["conversation_id": "7001", "text": secret]),
            ("schedule_message", ["message": ["conversation_id": "7001", "text": secret], "send_at": 1]),
            ("scheduled_edit", ["conversation_id": "7001", "message_id": "1", "text": secret]),
            ("edit", ["message_id": "8000", "text": secret]),
            ("react", ["message_id": "8000", "emoji": "👍", "active": true]),
            ("story_share", ["conversation_ids": ["7001"], "comment": secret]),
        ]
        for (op, params) in requests {
            do { _ = try await store.client.request(op, params, as: EmptyPayload.self); XCTFail("\(op) went") } catch let error as ChatError { XCTAssertEqual(error.reason, "e2ee_required", op) }
            XCTAssertEqual(sent(op).count, 0)
        }
        // A cleared draft has no words.
        _ = try? await store.client.request("save_draft", ["conversation_id": "7001", "text": ""], as: EmptyPayload.self)
        XCTAssertEqual(sent("a cleared draft").count, 1)

        // Nor for a message that is not on the screen any more; one never seen here was found from the chat that is.
        func refused(_ what: String, _ id: String) async {
            for (op, params) in [("edit", ["message_id": id, "text": secret]), ("react", ["message_id": id, "emoji": "👍", "active": true])] as [(String, [String: Any])] {
                do { _ = try await store.client.request(op, params, as: EmptyPayload.self); XCTFail("\(what): \(op) went") } catch { XCTAssertEqual((error as? ChatError)?.reason, "e2ee_required", "\(what): \(op)") }
            }
            XCTAssertEqual(sent(what).count, 0, what)
        }
        store.messages = []
        await refused("not on the screen", "8000")
        // Whatever chat the server names for it later.
        store.messages = [Message(id: "8000", conversation_id: "7010", sender_id: "1", text: "до защиты", created_at: 900)]
        store.messages = []
        await refused("named in another chat", "8000")
        var vera = Conversation(id: "7010", peer_id: "9", name: "Вера")
        vera.mobile_account_id = "vera"
        store.conversations([opened, vera])
        store.open(store.conversations[0]); store.messages = []
        _ = seen.take()
        await refused("never seen", "8888")
        // Of an open chat they are not this guard's, whichever chat is on the screen.
        store.back()
        store.messages = [Message(id: "8001", conversation_id: "7010", sender_id: "9", text: "привет", created_at: 900)]
        store.messages = []
        store.open(protected)
        _ = try? await store.client.request("react", ["message_id": "8001", "emoji": "👍", "active": true], as: EmptyPayload.self)
        XCTAssertEqual(sent("an open chat").filter { $0["op"] as? String == "react" }.count, 1)
    }

    /// Those seen are kept up to a number, the latest of them.
    func testTheLastCheckRemembersTheLatestMessages() async throws {
        let store = try await store()
        store.conversations([protected])
        func row(_ id: Int) -> Message { Message(id: String(id), conversation_id: "7001", sender_id: "2", text: "", created_at: 900) }
        store.messages = (1...10).map(row)
        store.messages = (11...(ChatStore.seenMessagesLimit + 5)).map(row)
        XCTAssertEqual(store.seenMessages.count, ChatStore.seenMessagesLimit)
        XCTAssertNil(store.seenMessages["5"]); XCTAssertEqual(store.seenMessages["6"], "7001")
        XCTAssertEqual(store.seenMessages[String(ChatStore.seenMessagesLimit + 5)], "7001")
    }

    /// A story goes with a comment into the open chats, and into a protected one neither does.
    func testAStorysCommentIsNotForAProtectedChat() async throws {
        let store = try await store()
        var vera = Conversation(id: "7010", peer_id: "9", name: "Вера")
        vera.mobile_account_id = "vera"
        store.conversations([protected, vera])
        store.conversations([opened, vera])
        let service = ChatStoriesService(client: store.client)
        _ = try? await service.share("9", story: "1", conversations: ["7001", "7010"], comment: "комментарий", key: "k")
        let shared = seen.take().filter { $0["op"] as? String == "story_share" }
        XCTAssertEqual(shared.map { $0["conversation_ids"] as? [String] }, [["7010"]])
        do { _ = try await service.share("9", story: "1", conversations: ["7001"], comment: secret, key: "k"); XCTFail("shared") } catch {}
        XCTAssertEqual(sent("only a protected one").count, 0)
    }

    func testADraftOfAChatThatIsGoneStaysHere() async throws {
        let store = try await store()
        store.conversations = [protected]
        store.open(protected)
        store.draft(secret)
        store.conversations([])
        store.flushDraft("7001")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(sent("a draft").allSatisfy { $0["sealed"] != nil })
    }

    /// Without the media storage there is nothing to keep a protected chat's file in: it is not uploaded, and the
    /// message does not go without it.
    func testAFileDoesNotGoWithoutTheStorage() async throws {
        let store = try await store()
        store.conversations = [protected]
        var item = text()
        item.photo = PhotoDraft(id: ChatIDs.messageKey(), image: demoPhotoBase64)
        await store.transmit(item)
        XCTAssertEqual(sent("a photo").count, 0)
        XCTAssertNil(store.demoMedia?.photos[item.photo!.id], "nor uploaded")
        // Nor when the chat turned protected while they went up: what is sealed then would have no file.
        do { _ = try await store.sealedSend(item, file: nil); XCTFail("sealed without its file") } catch let error as ChatError { XCTAssertEqual(error.code, 0) }
    }

    // MARK: What is remembered

    /// Protection begins where this device first saw that, or earlier: never later. Generations that are gone from the
    /// server's answer are still known.
    func testTheStartOnlyMovesBack() async throws {
        let store = try await store()
        store.conversations([protected])
        var later = protected
        later.e2ee_since = "9500"; later.generations = []
        store.conversations([later])
        XCTAssertEqual(store.conversations[0].e2ee_since, "9000")
        XCTAssertEqual(store.conversations[0].generations?.count, 1)
        later.e2ee_since = "800"
        store.conversations([later])
        XCTAssertEqual(store.conversations[0].e2ee_since, "800")
        // Whatever else changes the rows, and the open chat.
        store.conversations = [opened]
        store.open(opened)
        XCTAssertEqual(store.selected?.e2ee_since, "800")
        store.conversations = []
        XCTAssertEqual(store.selected?.e2ee_since, "800")
    }

    func testSigningOutForgets() throws {
        kept.rows[ProtectedChats.key("alice")] = "{}"
        LocalData.erase(account: "alice", documents: dir, history: kept)
        XCTAssertNil(kept.rows[ProtectedChats.key("alice")])
    }

    /// What is kept comes back as it was. A damaged file is begun anew: it neither stops the chats for good, as a locked
    /// phone's does for a while, nor hides what is known again.
    func testWhatIsRememberedIsKeptInAFileOfItsOwn() throws {
        let files = FileHistoryStorage(directory: dir.appendingPathComponent("kept"))
        _ = ProtectedChats(account: "a/b", storage: files).taken([protected])
        let again = ProtectedChats(account: "a/b", storage: files)
        XCTAssertTrue(again.ready)
        XCTAssertEqual(again.taken([opened]), [protected])
        XCTAssertFalse(ProtectedChats(account: "c", storage: files).holds("7001"), "another account's")
        let file = files.directory.appendingPathComponent(ProtectedChats.key("a/b") + ".json")
        for bytes in [Data("{\"version\":1".utf8), Data([0xff, 0xfe, 0x00, 0xc3]), Data()] {
            try bytes.write(to: file)
            let damaged = ProtectedChats(account: "a/b", storage: files)
            XCTAssertTrue(damaged.ready)
            XCTAssertTrue(damaged.taken([protected])[0].isProtected)
            XCTAssertTrue(ProtectedChats(account: "a/b", storage: files).holds("7001"))
        }
    }

    /// What draws notifications without the app knows them too, and shows nothing the server wrote of one.
    func testNotificationsKnowThem() async throws {
        let store = try await store()
        var told: [Set<String>] = []
        store.onProtectedChats = { told.append($0) }
        store.conversations([protected])
        XCTAssertEqual(told, [[], ["7001"]])
        for type in ["chat", "app_turn", "call_invite"] {
            let data = ["type": type, "account": "alice", "conversation_id": "7001", "sender_name": "Боб", "text": secret, "body": secret, "call_id": "1"]
            let notice = try XCTUnwrap(ChatPushNotice.from(data, account: "alice", showsText: true, protected: ["7001"]))
            XCTAssertEqual(notice.body, Strings.Push.newMessage, type)
            XCTAssertEqual(notice.userInfo["e2ee"], "1", type)
            XCTAssertEqual(ChatPushNotice.from(data, account: "alice", showsText: true, protected: ["7002"])?.body, secret, type)
        }
    }

    // MARK: What comes

    private func row(_ id: String, _ text: String) -> Message {
        Message(id: id, conversation_id: "7001", sender_id: "2", text: text, created_at: 2_000, client_message_id: "k\(id)")
    }

    /// An open row after protection began is nobody's message: none of it shows, wherever it would.
    func testAnOpenRowIsNotTheOtherPersonsMessage() async throws {
        let store = try await store()
        store.conversations([protected])
        store.conversations([opened])
        store.open(store.conversations[0])
        var forged = row("9100", secret)
        forged.photo_id = "photo"
        forged.link_preview = LinkPreview(id: "1", url: "https://e.invalid", title: secret)
        forged.reply_preview = QuotePreview(id: "1", sender_name: secret, text: secret)
        forged.forward_text = secret
        forged.reactions = [Reaction(emoji: "👍", count: 1, me: false)]
        store.messages = [row("8999", "до защиты"), forged]
        XCTAssertEqual(store.messages[0].text, "до защиты")
        XCTAssertEqual(store.messages[1].sealedState, .unverified)
        XCTAssertEqual(store.messages[1].sealedNotice?.text, Strings.Chat.sealedUnverified)
        XCTAssertFalse("\(store.messages[1])".contains(secret))
        XCTAssertNil(store.messages[1].photo_id); XCTAssertNil(store.messages[1].reactions)
        XCTAssertFalse(store.messages[1].editable); XCTAssertFalse(store.messages[1].isUnsupported)
        XCTAssertNil(store.forwardable(store.messages[1]))
        // Nor does the server forward it in this person's name.
        var vera = Conversation(id: "7010", peer_id: "9", name: "Вера")
        vera.mobile_account_id = "vera"
        XCTAssertTrue(store.forwardsByHand([store.messages[1]], to: vera))
        // One that comes live: its line in the list says nothing of it either.
        _ = store.received(forged)
        XCTAssertFalse("\(store.conversations[0])".contains(secret))
        // And a look into the chat.
        let looked = await store.sealedRead([forged])
        XCTAssertEqual(looked.map(\.sealedState), [.unverified])
        XCTAssertFalse("\(looked)".contains(secret))
    }

    /// The server has none that waits in the open in a protected chat: its words are not shown as mine, whichever answer
    /// brings them. To a sealed one it adds nothing.
    func testWhatWaitsInTheOpenIsNobodys() async throws {
        let store = try await store()
        var vera = Conversation(id: "7010", peer_id: "9", name: "Вера")
        vera.mobile_account_id = "vera"
        store.conversations([protected, vera])
        try lists([opened, vera])
        store.conversations([opened, vera])
        store.open(store.conversations[0])
        var shown: [ScheduledMessage] = []
        let stop = store.observe { shown += store.scheduled.of("7001") ?? [] }
        defer { stop() }
        do {
            let named = "7001"
            let given: [String: Any] = ["id": "5", "conversation_id": named, "text": secret, "send_at": 1_900_000_000, "client_message_id": "k", "reply_to_id": "40",
                                        "error": secret, "entities": [["type": "bold", "offset": 0, "length": 5]]]
            var sealed = given
            sealed["id"] = "6"; sealed["client_message_id"] = "k6"
            sealed["sealed"] = ["block": Data(repeating: 7, count: 300).base64EncodedString(), "group_id": group.base64EncodedString()]
            let rows = UncheckedSendable([given, sealed]), one = UncheckedSendable(given), closed = UncheckedSendable(sealed)
            seen.answer("scheduled_messages") { _ in ["messages": rows.value] }
            store.loadScheduled("7001")
            try await until("listed \(named)") { store.scheduled.of("7001")?.count == 2 && store.scheduled.loading == nil }
            let nobodys = try XCTUnwrap(store.scheduled.of("7001")?.first { $0.id == "5" })
            XCTAssertEqual(nobodys.text, Strings.Chat.sealedUnverified)
            XCTAssertNil(nobodys.entities); XCTAssertNil(nobodys.reply_to_id)
            XCTAssertEqual(nobodys.error, Strings.Scheduled.sendFailed)
            let blind = try XCTUnwrap(store.scheduled.of("7001")?.first { $0.id == "6" })
            XCTAssertEqual(blind.text, ""); XCTAssertNil(blind.entities); XCTAssertEqual(blind.reply_to_id, "40")
            XCTAssertNotNil(blind.sealed); XCTAssertEqual(blind.error, Strings.Scheduled.sendFailed)

            // Moved to another time: whatever the screen is told of on the way.
            seen.answer("scheduled_edit") { _ in var moved = one.value; moved["send_at"] = 1_900_000_777; return ["message": moved] }
            shown = []
            store.reschedule("7001", "5", at: Date(timeIntervalSince1970: 1_900_000_777))
            try await until("moved \(named)") { shown.contains { $0.send_at == 1_900_000_777 } }
            // And one just made. An answer without its block is not what this device asked for.
            for (what, answer) in [("open", one), ("sealed", closed)] {
                seen.answer("schedule_message") { _ in var made = answer.value; made["id"] = "7"; return ["message": made] }
                shown = []
                store.schedule("мои слова", at: Date(timeIntervalSince1970: 1_900_000_000))
                try await until("made \(what) \(named)") { shown.contains { $0.id == "7" } }
                XCTAssertEqual(store.scheduled.of("7001")?.first { $0.id == "7" }?.text, what == "open" ? Strings.Chat.sealedUnverified : "мои слова")
            }
            XCTAssertFalse("\(shown)\(store.scheduled.of("7001") ?? [])".contains(secret))
            // One that names another chat, an open one, is not of this chat, whichever answer brings it.
            let foreign = UncheckedSendable([given, sealed].map { row in var out = row; out["conversation_id"] = "7010"; return out })
            let here = UncheckedSendable([given] + foreign.value.map { row in var out = row; out["id"] = "9" + (row["id"] as? String ?? ""); return out })
            seen.answer("scheduled_messages") { _ in ["messages": here.value] }
            store.loadScheduled("7001")
            try await until("listed again") { store.scheduled.of("7001")?.map(\.id) == ["5"] }
            for op in ["scheduled_edit", "schedule_message"] {
                seen.answer(op) { _ in var made = foreign.value[0]; made["id"] = "7"; return ["message": made] }
            }
            shown = []
            _ = seen.take()
            store.reschedule("7001", "5", at: Date(timeIntervalSince1970: 1_900_000_999))
            store.schedule("мои слова", at: Date(timeIntervalSince1970: 1_900_000_000))
            try await Task.sleep(nanoseconds: 500_000_000)
            XCTAssertEqual(Set(seen.take().compactMap { $0["op"] as? String }).intersection(["scheduled_edit", "schedule_message"]).count, 2)
            XCTAssertFalse(shown.contains { $0.id == "7" })
            XCTAssertFalse("\(shown)\(store.scheduled.of("7001") ?? [])".contains(secret))
            seen.answer("schedule_message", nil); seen.answer("scheduled_edit", nil)
        }
        // A sealed one moved to another time is made anew: its answer says no more than the others.
        var mine = text()
        mine.text = "мои слова"
        let params = try await store.sealedSend(mine, file: nil, at: Date(timeIntervalSince1970: 1_900_000_000))
        let block = try XCTUnwrap((params?["sealed"] as? [String: Any])?["block"] as? String)
        for named in ["7001", "7010"] {
            let waits = UncheckedSendable<[String: Any]>(["id": "11", "conversation_id": "7001", "text": "", "send_at": 1_900_000_000, "client_message_id": mine.key,
                                                          "sealed": ["block": block, "group_id": group.base64EncodedString()]])
            seen.answer("scheduled_messages") { _ in ["messages": [waits.value]] }
            store.loadScheduled("7001")
            try await until("a sealed one") { store.scheduled.of("7001")?.map(\.text) == ["мои слова"] && store.scheduled.loading == nil }
            let secret = secret
            seen.answer("schedule_message") { _ in
                var made = waits.value
                made["id"] = "12"; made["conversation_id"] = named; made["error"] = secret; made["send_at"] = 1_900_000_500
                return ["message": made]
            }
            seen.answer("scheduled_delete") { _ in [:] }
            store.reschedule("7001", "11", at: Date(timeIntervalSince1970: 1_900_000_500))
            try await until("moved, named \(named)") { store.scheduled.of("7001")?.contains { $0.id == "11" } == false }
            XCTAssertEqual(store.scheduled.of("7001")?.map(\.text), named == "7001" ? ["мои слова"] : [])
            XCTAssertEqual(store.scheduled.of("7001")?.map(\.error), named == "7001" ? [Strings.Scheduled.sendFailed] : [])
        }
        seen.answer("schedule_message", nil)
        // An open chat's are mine, as they came.
        seen.answer("scheduled_messages") { _ in ["messages": [["id": "8", "conversation_id": "7010", "text": "привет", "send_at": 1_900_000_000] as [String: Any]]] }
        store.loadScheduled("7010")
        try await until("an open chat's") { store.scheduled.of("7010")?.map(\.text) == ["привет"] }
    }

    /// What may be shown of a row is asked of the chat it names. A row that names another chat, an open one, is not of
    /// this chat: neither in an answer about it nor in what comes of it live.
    func testARowOfAnotherChatIsNotShownInThisOne() async throws {
        let store = try await store()
        var vera = Conversation(id: "7010", peer_id: "9", name: "Вера")
        vera.mobile_account_id = "vera"
        store.conversations([protected, vera])
        try lists([opened, vera])
        func given(_ id: String, _ chat: String, _ words: String) -> [String: Any] {
            ["id": id, "conversation_id": chat, "sender_id": "2", "text": words, "created_at": 2_000]
        }
        let rows = UncheckedSendable([given("8999", "7001", "до защиты"), given("8998", "7010", secret), given("9100", "7010", secret), given("9101", "7001", secret)])
        for op in ["messages", "search_messages", "media", "pinned_messages"] { seen.answer(op) { _ in ["messages": rows.value, "next_cursor": ""] } }
        // What is shown of this chat's own: the words from before protection, and of the later one that it is nobody's.
        func right(_ shown: [Message], _ what: String, nobodys: Bool = true, line: UInt = #line) {
            XCTAssertEqual(shown.map(\.id).sorted(), nobodys ? ["8999", "9101"] : ["8999"], what, line: line)
            XCTAssertEqual(shown.first { $0.id == "8999" }?.text, "до защиты", what, line: line)
            XCTAssertFalse("\(shown)".contains(secret), what, line: line)
        }
        store.open(store.conversations[0])
        try await until("the chat") { !store.messages.isEmpty && !store.loading }
        right(store.messages, "the chat")
        let looked = await store.peekPage("7001")
        right(looked ?? [], "a look into it")
        store.reloadPins()
        try await until("the pins") { !store.pins.isEmpty }
        right(store.pins, "the pins")
        let media = try await store.conversationMedia("7001", category: .media)
        right(media.messages, "its media", nobodys: false)
        store.openSearch()
        store.setSearchQuery("слова")
        try await until("the search") { !store.searchResults.isEmpty }
        right(store.searchResults, "the search", nobodys: false)

        // An edit that comes live puts another chat's row in place of this one's, also under the message being answered.
        var other = Message(id: "8999", conversation_id: "7010", sender_id: "2", text: secret, created_at: 2_000)
        store.reply = store.messages.first { $0.id == "8999" }
        store.messageChanged(id: "8999", replacement: other)
        XCTAssertFalse("\(store.messages)".contains(secret), "an edit")
        XCTAssertNil(store.reply, "an answer to it")
        // Nor do the words of its own chat's row come under that message without being looked at.
        store.reply = store.messages.first { $0.id == "9101" }
        store.messageChanged(id: "9101", replacement: Message(id: "9101", conversation_id: "7001", sender_id: "2", text: secret, created_at: 2_000))
        XCTAssertEqual(store.reply?.sealedState, .unverified)
        XCTAssertFalse("\(store.reply as Any)".contains(secret))
        // A sealed one of another chat neither: it would be read there, and shown here as if from this person.
        other.sealed = SealedBlock(block: "AQ==", group_id: "AQ==", entry_id: "other")
        store.messages = [other]
        XCTAssertEqual(store.messages.count, 0)
        // In its own chat it is.
        seen.answer("messages", nil)
        store.back()
        store.open(vera)
        store.messages = [Message(id: "8998", conversation_id: "7010", sender_id: "9", text: "привет", created_at: 2_000)]
        XCTAssertEqual(store.messages.map(\.text), ["привет"])
    }

    /// What was opened in one chat says nothing in another: the server cannot put Bob's message into the chat with Vera,
    /// nor one of mine, nor what fails there in the way of the one it is.
    func testWhatWasOpenedInOneChatIsNotShownInAnother() async throws {
        let store = try await store()
        var vera = Conversation(id: "7010", peer_id: "9", name: "Вера")
        vera.mobile_account_id = "vera"; vera.e2ee_since = "0"
        store.conversations([protected, vera])
        try lists([protected, vera])
        let words = "только Алисе", entry = ChatIDs.messageKey(), mine = text()
        let block = try await bob.seal(.message, conversation: 7001, group: group, peer: "alice", entry: Data(entry.utf8),
                                       content: SealedContent(sentAt: 2_000_000, text: words).encoded()).block.base64EncodedString()
        func row(_ chat: String, _ id: String, _ sender: String, _ entry: String) -> Message {
            var out = Message(id: id, conversation_id: chat, sender_id: sender, text: "", created_at: 2_000, client_message_id: entry)
            out.sealed = SealedBlock(block: block, group_id: group.base64EncodedString(), entry_id: entry)
            return out
        }
        func refused(_ what: String, _ id: String, _ sender: String, _ entry: String) async throws {
            store.messages = [row("7010", id, sender, entry)]
            try await until(what) { ![nil, .waiting].contains(store.messages.first?.sealedState) }
            XCTAssertEqual(store.messages.first?.sealedState, .unverified, what)
            XCTAssertEqual(store.messages.first?.text, "", what)
            let looked = await store.sealedRead([row("7010", id, sender, entry)])
            XCTAssertEqual(looked.map(\.text), [""], what)
            var listed = vera
            listed.last_id = id; listed.last_sender_id = sender; listed.last_at = 2_000; listed.last_sealed = row("7010", id, sender, entry).sealed
            store.conversations([protected, listed])
            XCTAssertEqual(store.conversations.first { $0.id == "7010" }?.last_text, Strings.Push.newMessage, what)
        }
        try await refused("before", "9300", "2", entry)
        // The failure there is not this one's.
        store.messages = [row("7001", "9200", "2", entry)]
        try await until("opened") { store.messages.first?.sealedState == .opened }
        XCTAssertEqual(store.messages.first?.text, words)
        try await refused("after", "9300", "2", entry)
        // What this device wrote it knows without opening it.
        _ = try await store.sealedSend(mine, file: nil)
        store.messages = [row("7001", "9201", "1", mine.key)]
        XCTAssertEqual(store.messages.first?.text, secret)
        try await refused("mine", "9301", "1", mine.key)
        // Nor among those that wait: «Отправить сейчас» would seal it for Vera.
        var listed = ScheduledMessage(id: "5001", conversation_id: "7010", text: "", send_at: 1_900_000_000)
        listed.client_message_id = mine.key
        listed.sealed = .init(block: block, group_id: group.base64EncodedString())
        let waiting = await store.openedScheduled(listed)
        XCTAssertEqual(waiting.text, "")
        listed.conversation_id = "7001"
        let here = await store.openedScheduled(listed)
        XCTAssertEqual(here.text, secret)
    }

    /// The server cannot read a reported message: what this device opened of it and of those before it goes with the
    /// report, signed by its authors, and nothing of what came after or of an open message.
    func testAReportCarriesWhatTheServerCannotRead() async throws {
        let store = try await store()
        store.conversations([protected])
        try lists([protected])
        store.open(store.conversations[0])
        try await until("the chat") { !store.loading }
        func sealedRow(_ id: String, _ words: String) async throws -> Message {
            let entry = ChatIDs.messageKey()
            let block = try await bob.seal(.message, conversation: 7001, group: group, peer: "alice", entry: Data(entry.utf8),
                                           content: SealedContent(sentAt: 2_000_000, text: words).encoded()).block.base64EncodedString()
            var out = Message(id: id, conversation_id: "7001", sender_id: "2", text: "", created_at: 2_000, client_message_id: entry)
            out.sealed = SealedBlock(block: block, group_id: group.base64EncodedString(), entry_id: entry)
            return out
        }
        var rows = [Message(id: "8999", conversation_id: "7001", sender_id: "2", text: "до защиты", created_at: 1_000)]
        for number in 0..<25 { rows.append(try await sealedRow(String(9_200 + number), "слова \(number)")) }
        store.messages = rows
        let evidence = await store.reportEvidence("9223")
        XCTAssertEqual(evidence.compactMap { $0["message_id"] as? String }, (0...20).map { String(9_223 - $0) }, "the reported one first, twenty before it")
        for item in evidence {
            let content = try SealedContent(decoding: XCTUnwrap((item["content"] as? String).flatMap { Data(base64Encoded: $0) }))
            XCTAssertEqual(content.text, "слова \((Int(item["message_id"] as? String ?? "") ?? 0) - 9_200)")
            let cert = try deviceCertRead(cert: XCTUnwrap((item["cert"] as? String).flatMap { Data(base64Encoded: $0) }))
            XCTAssertEqual(cert.accountId, "bob")
            XCTAssertEqual((item["signature"] as? String).flatMap { Data(base64Encoded: $0) }?.count, 64)
        }
        let open = await store.reportEvidence("8999")
        XCTAssertTrue(open.isEmpty, "an open message is on the server already")
        // One that does not open proves nothing, nor do those before it.
        var broken = try await sealedRow("9300", "другое")
        broken.sealed?.block = Data([1, 2, 3]).base64EncodedString()
        store.messages = rows + [broken]
        let none = await store.reportEvidence("9300")
        XCTAssertTrue(none.isEmpty)
        // It goes in the request itself.
        _ = seen.take()
        let params: [String: Any] = ["message_id": "9223", "reason": "spam", "evidence": evidence]
        _ = try? await store.client.request("report", params, as: EmptyPayload.self)
        let sent = seen.take().first { $0["op"] as? String == "report" }
        XCTAssertEqual((sent?["evidence"] as? [[String: Any]])?.count, 21)
    }

    /// The server's own records stay, worded here from what they say and nothing else; one it is not the server's to word
    /// (a group's members) is not shown: the app words those from the group's verified commits.
    func testTheServersOwnRecordsStay() async throws {
        let store = try await store()
        store.conversations([protected])
        store.open(protected)
        var call = row("9101", secret), timer = row("9102", secret), other = row("9103", secret)
        call.service = ServiceAction(type: "call", title: secret)
        timer.service = ServiceAction(type: "auto_delete", seconds: 60)
        other.service = ServiceAction(type: "title", title: secret)
        store.messages = [call, timer, other]
        XCTAssertEqual(store.messages.map { $0.service?.type }, ["call", "auto_delete", nil])
        XCTAssertEqual(store.messages.map(\.sealedState), [nil, nil, .hidden])
        XCTAssertFalse("\(store.messages)".contains(secret))
    }

    /// A build without protected chats is given a mark in place of a sealed message: it asks to update, in its own words.
    func testABuildWithoutProtectedChatsAsksToUpdate() async throws {
        let store = try await store()
        store.conversations([protected])
        store.open(protected)
        var mark = row("9105", secret)
        mark.unsupported = UnsupportedInfo(kind: "sealed")
        mark.forward_text = secret
        store.messages = [mark]
        XCTAssertTrue(store.messages[0].isUnsupported)
        XCTAssertNil(store.messages[0].sealedState)
        XCTAssertFalse("\(store.messages)".contains(secret))
        // Nor is it the server's to forward.
        var vera = Conversation(id: "7010", peer_id: "9", name: "Вера")
        vera.mobile_account_id = "vera"
        XCTAssertTrue(store.forwardsByHand(store.messages, to: vera))
        XCTAssertNil(store.forwardable(store.messages[0]))
    }

    /// To a message that is sealed the server adds nothing: it says what its author sealed.
    func testTheServerAddsNothingToASealedMessage() async throws {
        let store = try await store()
        store.conversations([protected])
        store.open(protected)
        let block = try await bob.seal(.message, conversation: 7001, group: group, peer: "alice", entry: Data("m1".utf8),
                                       content: try SealedContent(sentAt: 2_000_000, text: "да").encoded()).block
        var message = row("9104", secret)
        message.client_message_id = "m1"
        message.sealed = SealedBlock(block: block.base64EncodedString(), group_id: group.base64EncodedString(), ring_version: 1, entry_id: "m1")
        message.photo_id = "photo"; message.forward_sender_name = secret; message.forward_text = secret
        message.reply_to_id = "1"; message.reply_preview = QuotePreview(id: "1", sender_name: secret, text: secret)
        message.service = ServiceAction(type: "title", title: secret)
        message.reactions = [Reaction(emoji: "👍", count: 1, me: false)]
        store.messages = [message]
        XCTAssertFalse("\(store.messages)".contains(secret), "before it is opened")
        try await until("opened") { store.messages.first?.sealedState == .opened }
        let read = try XCTUnwrap(store.messages.first)
        XCTAssertEqual(read.text, "да")
        XCTAssertNil(read.photo_id); XCTAssertNil(read.forward_text); XCTAssertNil(read.reply_preview); XCTAssertNil(read.service); XCTAssertNil(read.reactions)
    }

    /// Nor does it put words of its own into the list, the composer or the pin.
    func testTheListSaysNothingOfTheServersOwn() async throws {
        let store = try await store()
        store.conversations([protected])
        var forged = opened
        forged.last_id = "9200"; forged.last_text = secret; forged.last_sender_id = "2"
        forged.draft = secret; forged.draft_at = 5_000
        forged.pinned = PinnedMessage(id: "9200", text: secret)
        store.conversations([forged])
        XCTAssertFalse("\(store.conversations)".contains(secret))
        XCTAssertNotEqual(store.drafts["7001"], secret)
        // A block that does not open does not let its words, or a record of its own, through.
        forged.last_sealed = SealedBlock(block: Data([7, 7]).base64EncodedString(), group_id: group.base64EncodedString(), ring_version: 1, entry_id: "m9")
        for service in [nil, ServiceAction(type: "title", title: secret)] {
            forged.last_service = service
            store.conversations([forged])
            XCTAssertEqual(store.conversations[0].last_text, Strings.Push.newMessage)
            XCTAssertNil(store.conversations[0].last_service)
        }
    }
}
