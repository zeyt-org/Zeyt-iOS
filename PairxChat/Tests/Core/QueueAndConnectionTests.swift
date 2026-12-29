import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// The queue, notifications, pins and the connection where they lost something without a word.
@MainActor final class QueueAndConnectionTests: ScriptedChatCase {
    private func serve(_ chats: [Conversation], _ others: @escaping (String, [String: Any]) -> Any? = { _, _ in [String: Any]() }) {
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return ["conversations": chats.map { self.json($0) }]
            case "messages": return self.page(50...50, params["conversation_id"] as! String)
            default: return others(op, params)
            }
        }
    }

    // MARK: The queue

    func testOneDamagedEntryIsSetAsideAndSaidOnce() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = try FileOutboxStorage(account: "a", documents: folder), box = Outbox(storage: storage)
        func queue(_ text: String, media: Bool = false) async throws -> String {
            var item = PendingMessage(key: ChatIDs.messageKey(), conversation: "100", text: text, status: .sending)
            if media { item.media = MediaDraft(id: ChatIDs.messageKey(), kind: .voice, name: "v.m4a", size: 3, bytes: Data([1, 2, 3])) }
            return try await box.put(item).key
        }
        let good = try await queue("хорошее"), lost = try await queue("", media: true), broken = try await queue("манифест")
        try FileManager.default.removeItem(at: storage.root.appendingPathComponent(lost).appendingPathComponent("media.bin"))
        try Data("{".utf8).write(to: storage.root.appendingPathComponent(broken).appendingPathComponent("message.json"))
        let items = try await box.load()
        XCTAssertEqual(items.map(\.key), [good])
        XCTAssertEqual(try storage.keys(), [good], "the places are free")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.root.path).filter { $0.hasPrefix(".damaged-") }.count, 1, "the last one is kept aside")
        let said = await box.takeDamaged(), again = await box.takeDamaged()
        XCTAssertTrue(said); XCTAssertFalse(again)
        // A repeated key reads the queue: it goes on.
        let repeated = try await box.put(items[0]); XCTAssertEqual(repeated.key, good)
    }

    /// Five texts and the recordings past them: all are there after the app was closed, and go as they were written.
    func testRecordingsWaitPastTheFiveAndKeepTheOrderAcrossARelaunch() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        serve([chat("100")]) { [unowned self] op, params in
            guard op == "send" else { return [String: Any]() }
            return ["message": self.json(self.message(60 + self.server.count("send"), "100", "", from: "1", key: params["client_message_id"] as? String))]
        }
        let first = await connected(outbox: try FileOutboxStorage(account: "a", documents: folder))
        await open(first, "100", shows: 1)
        server.drop(); await wait("offline") { !first.connected }
        for index in 0..<OutboxLimits.items { XCTAssertTrue(first.send("\(index)")); await wait("kept") { first.pending.count == index + 1 } }
        for index in 0..<OutboxLimits.recordings {
            let key = index % 2 == 0 ? first.sendVoice(Data([UInt8(index + 1)]), duration: 1) : first.sendVoice(Data([9, UInt8(index + 1)]), duration: 2)
            XCTAssertNotNil(key); await wait("kept") { first.pending.contains { $0.key == key } }
        }
        XCTAssertNil(first.sendVoice(Data([1]), duration: 1)); XCTAssertEqual(first.error, Strings.Store.waitSending)
        XCTAssertEqual(first.reply, nil)
        let written = first.pending.map(\.key)
        XCTAssertEqual(written.count, 15)
        first.teardown()

        server.networkGone = false; server.log = []
        let second = await make(outbox: try FileOutboxStorage(account: "a", documents: folder))
        await wait("all go", 10) { self.server.count("send") == 15 && second.pending.isEmpty }
        XCTAssertEqual(server.log.filter { $0.op == "send" }.compactMap { $0.params["client_message_id"] as? String }, written)
        second.teardown()
    }
    /// A trip without a network: the texts written there are all kept, go in their order, and take neither the recordings'
    /// places nor more than their own.
    func testTextsWaitPastTheFiveAndKeepTheOrderAcrossARelaunch() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("queue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        serve([chat("100")]) { [unowned self] op, params in
            guard op == "send" else { return [String: Any]() }
            return ["message": self.json(self.message(60 + self.server.count("send"), "100", params["text"] as? String, from: "1", key: params["client_message_id"] as? String))]
        }
        let first = await connected(outbox: try FileOutboxStorage(account: "a", documents: folder))
        await open(first, "100", shows: 1)
        server.drop(); await wait("offline") { !first.connected }
        for index in 0..<12 { XCTAssertTrue(first.send("\(index)"), "\(index)"); await wait("kept") { first.pending.count == index + 1 } }
        let photos = try XCTUnwrap(first.prepareSend(items: (0..<6).map { _ in SendItem(.photo) }))
        XCTAssertEqual(photos.taken.count, OutboxLimits.items, "the files have their own five")
        first.cancelSend(photos)
        let voice = first.sendVoice(Data([1]), duration: 1)
        XCTAssertNotNil(voice); await wait("kept") { first.pending.count == 13 }
        let written = first.pending.map(\.key)
        first.teardown()

        server.networkGone = false; server.log = []
        let second = await make(outbox: try FileOutboxStorage(account: "a", documents: folder))
        await wait("all go", 10) { self.server.count("send") == 13 && second.pending.isEmpty }
        XCTAssertEqual(server.log.filter { $0.op == "send" }.compactMap { $0.params["client_message_id"] as? String }, written)
        second.teardown()
    }
    func testTheTextsHaveABoundAndFilesKeepTheirs() async throws {
        let text = { PendingMessage(key: ChatIDs.messageKey(), conversation: "1", text: "x", status: .sending) }
        let file = { (kind: MediaKind) -> PendingMessage in
            PendingMessage(key: ChatIDs.messageKey(), conversation: "1", text: "", status: .sending, media: MediaDraft(id: ChatIDs.messageKey(), kind: kind, name: "f", size: 1, bytes: Data([1])))
        }
        // The store and the queue on the disk count alike, here and after a relaunch.
        let disk = MemoryOutboxStorage()
        var box = Outbox(storage: disk)
        let store = await make(starts: false)
        func refuses(_ item: PendingMessage) async -> Bool {
            do { store.pending.append(try await box.put(item)); return false } catch { return (error as? ChatError)?.reason == Outbox.full }
        }
        for _ in 0..<OutboxLimits.items { let no = await refuses(file(.file)); XCTAssertFalse(no) }
        for _ in 0..<OutboxLimits.texts { XCTAssertTrue(store.hasRoom(for: text())); let no = await refuses(text()); XCTAssertFalse(no) }
        XCTAssertTrue(store.hasRoom(for: file(.voice))); let voice = await refuses(file(.voice)); XCTAssertFalse(voice)
        for _ in 0..<2 {
            XCTAssertFalse(store.hasRoom(for: text())); let words = await refuses(text()); XCTAssertTrue(words)
            XCTAssertFalse(store.hasRoom(for: file(.file))); let sixth = await refuses(file(.file)); XCTAssertTrue(sixth)
            box = Outbox(storage: disk); _ = try await box.load()
        }
        // One text less is one text more, and still no file.
        let gone = try XCTUnwrap(store.pending.first(where: { $0.kind == .words })?.key)
        try await box.remove(key: gone); store.pending.removeAll { $0.key == gone }
        let still = await refuses(file(.file)); XCTAssertTrue(still)
        XCTAssertTrue(store.hasRoom(for: text())); let last = await refuses(text()); XCTAssertFalse(last)
    }
    /// The list that names a message's chat comes at any moment of its being refused for want of that chat: it goes all the same,
    /// once, before what was written after it.
    func testAMessageWhoseChatComesAsItBeginsToWaitStillGoes() async {
        serve([chat("100")]) { [unowned self] op, params in
            op == "send" ? ["message": self.json(self.message(60 + self.server.count("send"), params["conversation_id"] as! String, "", from: "1", key: params["client_message_id"] as? String))] : [String: Any]()
        }
        let store = await connected()
        for turns in 0..<12 {
            let id = String(200 + turns), keys = [ChatIDs.messageKey(), ChatIDs.messageKey()]
            for key in keys {
                let item = PendingMessage(key: key, conversation: id, text: "x", status: .sending)
                store.pending.append(item)
                Task { await store.transmit(item) }
            }
            // It may begin and be refused between two looks: then it waits already, which the list must end as well.
            let end = Date().addingTimeInterval(0.2)
            while store.uploads.isEmpty, Date() < end { await Task.yield() }
            for _ in 0..<turns { await Task.yield() }
            store.conversations([chat("100"), chat(id)])
            await wait("both go, \(turns) turns later", 2) { !store.pending.contains { $0.conversation == id } }
            XCTAssertEqual(server.log.filter { $0.op == "send" && $0.params["conversation_id"] as? String == id }.compactMap { $0.params["client_message_id"] as? String }, keys, "\(turns)")
        }
    }
    func testRecordingsPastTheFiveHaveOnlySoMuchRoom() async {
        let store = await make(starts: false)
        func recording(_ bytes: Int) -> PendingMessage {
            PendingMessage(key: ChatIDs.messageKey(), conversation: "1", text: "", status: .uncertain,
                           media: MediaDraft(id: ChatIDs.messageKey(), kind: .videoCircle, name: "v.mp4", size: Int64(bytes), bytes: Data(count: bytes)))
        }
        store.pending = (0..<5).map { _ in
            PendingMessage(key: ChatIDs.messageKey(), conversation: "1", text: "x", status: .uncertain, media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "f", size: 1, bytes: Data([1])))
        } + [recording(10_000_000), recording(10_000_000)]
        XCTAssertTrue(store.hasRoom(for: recording(10_000_000)))
        XCTAssertFalse(store.hasRoom(for: recording(OutboxLimits.recordingsBytes - 20_000_000 + 1)))
        XCTAssertFalse(store.hasRoom(for: PendingMessage(key: ChatIDs.messageKey(), conversation: "1", text: "", status: .sending, media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "f", size: 1, bytes: Data([1])))))
    }

    func testAReplyFromANotificationIsNeverGone() async throws {
        serve([chat("100")]) { [unowned self] op, params in
            op == "send" ? ["message": self.json(self.message(60, "100", params["text"] as? String, from: "1", key: params["client_message_id"] as? String))] : [String: Any]()
        }
        // The notification started the app: the queue is not read yet.
        let store = await make(starts: false)
        async let sent = store.replyFromNotification(conversation: "100", text: "уже еду", readUpTo: nil)
        await store.start()
        _ = await sent
        await wait("it goes") { self.server.count("send") == 1 }
        // No room: the words are in the chat's field.
        store.pending = []
        server.drop(); await wait("offline") { !store.connected }
        for index in 0..<OutboxLimits.texts { await store.transmit(PendingMessage(key: ChatIDs.messageKey(), conversation: "100", text: "\(index)", status: .sending)) }
        let kept = await store.replyFromNotification(conversation: "100", text: "перезвоню", readUpTo: nil)
        XCTAssertFalse(kept)
        XCTAssertEqual(store.drafts["100"], "перезвоню")
    }

    /// An attachment that went up is not sent again because the message after it failed.
    func testWhatIsInTheStorageIsNotUploadedAgain() async throws {
        let store = await make(starts: false)
        let item = PendingMessage(key: "m", conversation: "1", text: "", status: .failed)
        let first = await store.keptUpload(item, "a")
        var uploads = 0
        for _ in 0..<2 {
            _ = try await store.keptUpload(item, "a").once("file") { uploads += 1; return UploadedObject(object: "o", key: Data(), sha256: Data(), size: 1) }
        }
        XCTAssertEqual(uploads, 1)
        let again = await store.keptUpload(item, "a"), other = await store.keptUpload(item, "b")
        XCTAssertTrue(again === first); XCTAssertFalse(other === first)
        store.pending = [item]
        store.removePending("m")
        let anew = await store.keptUpload(item, "a")
        XCTAssertFalse(anew === first, "taken out of the queue")
    }

    // MARK: What waited for the connection

    func testPinsOfAChatOpenedBeforeTheConnectionLoadWithTheList() async {
        var row = chat("900", group: true, pts: 3); row.pinned = PinnedMessage(id: "7", text: "x"); row.pinned_count = 2
        var failing = true
        serve([row]) { [unowned self] op, _ in
            guard op == "pinned_messages" else { return [String: Any]() }
            return failing ? ScriptedServer.Refusal(code: 503) as Any : self.page(7...8, "900")
        }
        server.networkGone = true
        let store = await make()
        store.conversations = [row]
        store.open(row)
        server.networkGone = false
        await wait("asked") { self.server.count("pinned_messages") == 1 }
        await pause(0.05); failing = false
        store.refresh()
        await wait("a failure is asked again") { store.pins.count == 2 }
        store.refresh(); await pause(0.2)
        XCTAssertEqual(server.count("pinned_messages"), 2, "and not once they are known")
        XCTAssertGreaterThan(server.count("group_info"), 0, "nor is who is online left out")
    }
    func testAPushThatWaitsForItsChatDoesNotPullTheReaderOut() async {
        serve([chat("800"), chat("801")])
        server.networkGone = true
        let store = await make()
        store.conversations = [chat("800")]
        store.openConversation(id: "801")
        store.open(store.conversations[0])
        server.networkGone = false
        await wait("the list") { store.connected && store.conversations.count == 2 }; await pause(0.2)
        XCTAssertEqual(store.selected?.id, "800")
        store.openConversation(id: "801")
        XCTAssertEqual(store.selected?.id, "801")
    }
    func testScheduledAgainAfterALostAnswerIsTheSameMessage() async {
        let first = Date().addingTimeInterval(3600), second = first.addingTimeInterval(120)
        var silent = true
        serve([chat("150")]) { op, params in
            guard op == "schedule_message" || op == "scheduled_edit" else { return [String: Any]() }
            if silent { return nil }
            let at = op == "scheduled_edit" ? params["send_at"]! : Int(first.timeIntervalSince1970)
            return ["message": ["id": "77", "conversation_id": "150", "text": "завтра", "send_at": at]]
        }
        let store = await connected()
        await open(store, "150", shows: 1)
        store.draft("завтра"); store.schedule(nil, at: first)
        await wait("no answer", 5) { !store.error.isEmpty }
        silent = false
        store.schedule(nil, at: second)
        await wait("moved to the time picked now") { self.server.count("scheduled_edit") == 1 }
        let keys = server.log.filter { $0.op == "schedule_message" }.compactMap { ($0.params["message"] as? [String: Any])?["client_message_id"] as? String }
        XCTAssertEqual(keys.count, 2); XCTAssertEqual(Set(keys).count, 1)
        // The next one with the same words is another.
        store.schedule("завтра", at: second)
        await wait("another") { self.server.count("schedule_message") == 3 }
        let last = (server.log.last { $0.op == "schedule_message" }?.params["message"] as? [String: Any])?["client_message_id"] as? String
        XCTAssertNotEqual(last, keys[0])
    }

    // MARK: The list and the history

    func testARowThatDoesNotReadHidesNothingElse() async {
        var broken = false
        let rows = [json(chat("180")), json(chat("181"))]
        server.answer = { op, _ in
            op == "list" ? ["conversations": broken ? [rows[0], ["id": "181", "name": 5]] : rows] : [String: Any]()
        }
        let store = await connected()
        broken = true; store.refresh(); await pause(0.2)
        XCTAssertEqual(Set(store.conversations.map(\.id)), ["180", "181"], "it is not gone: its last row stands")
    }
    /// The newest message deleted while the socket was away is no gap: the older pages stay.
    func testTheNewestMessageDeletedDoesNotStartTheHistoryAgain() {
        let have = (1...20).map { message($0, "1") }
        let page = MessageMerge.reconcile(existing: have, page: (11...19).map { message($0, "1") }, previousTop: "20")
        XCTAssertFalse(page.reset)
        XCTAssertEqual(page.messages.map(\.id), (1...19).map(String.init))
    }
    /// What came through the log, not by an event of its own, is marked read too.
    func testAMessageFromTheLogIsMarkedRead() async {
        var pts = 5
        server.answer = { [unowned self] op, _ in
            switch op {
            case "list": return self.list(self.chat("190", group: true, pts: pts, last: "20"))
            case "messages": return self.page(11...20, "190")
            case "difference": return ["pts": String(pts), "events": [["kind": "message", "message": self.json(self.message(21, "190"))]], "more": false, "too_long": false]
            default: return [String: Any]()
            }
        }
        let store = await connected()
        await open(store, "190", shows: 10)
        pts = 6
        server.push(["type": "changed", "event": "pts", "conversation_id": "190", "pts": "6", "seq": "1"])
        await wait("marked") { self.server.log.contains { $0.op == "read" && $0.params["message_id"] as? String == "21" } }
    }
    func testTheCacheKeepsTheOpenChatAndThenTheListsFirst() throws {
        let long = String(repeating: "длинное сообщение ", count: 60)
        let chats = (0..<60).map { chat(String(1_000 + $0)) }
        var snapshot = HistorySnapshot(version: 1, account: "a", selfID: "1", conversations: chats, histories: [:])
        for row in chats { snapshot.histories[row.id] = (1...30).map { message($0, row.id, long) } }
        let raw = try XCTUnwrap(HistoryCache.payload(snapshot, open: "1059"))
        XCTAssertLessThanOrEqual(raw.utf16.count, HistoryCache.maxChars)
        let kept = try JSONDecoder().decode(HistorySnapshot.self, from: Data(raw.utf8)).histories.keys
        XCTAssertTrue(kept.contains("1059")); XCTAssertTrue(kept.contains("1000")); XCTAssertFalse(kept.contains("1058"))
        XCTAssertGreaterThan(kept.count, 10)
    }

    // MARK: The connection

    private func client(_ server: ScriptedServer) -> ChatClient {
        ChatClient(ticket: { ChatTicket(ticket: "t", url: URL(string: "wss://example.invalid")!) }, transports: server, requestTimeout: 0.1)
    }
    func testAServerThatDropsEveryConnectionIsAskedLessAndLess() async {
        let client = client(server)
        var waits: [Int] = []
        client.delay = { waits.append($0); return 0.01 }
        client.onReady = { [server] _, _ in server.sockets.last!.close() }
        client.start(); await wait("five times") { waits.count >= 5 }
        XCTAssertEqual(Array(waits.prefix(5)), [0, 1, 2, 3, 4])
        client.onReady = nil
        await wait("ready") { client.isConnected }
        client.steady = 0; waits = []
        server.sockets.last!.close(); await wait("again") { !waits.isEmpty }
        XCTAssertEqual(waits.first, 0, "one that lasted starts the count anew")
        client.stop()
    }
    func testAChangeOfNetworkStartsAStuckAttemptAgain() async {
        let client = client(server)
        server.silent = true
        client.start(); await wait("connecting") { self.server.sockets.count == 1 }; await pause(0.05)
        client.networkChanged(); await pause(0.05)
        XCTAssertEqual(server.sockets.count, 1, "one just begun goes on")
        client.stale = 0; server.silent = false
        client.networkChanged()
        await wait("a new one") { client.isConnected }
        XCTAssertTrue(server.sockets[0].closed)
        client.stop()
    }
    func testARequestThatWaitsForSomeoneElseHasItsOwnTime() async throws {
        let client = client(server)
        var held: ScriptedServer.Held?
        server.answer = { _, _ in held = .init(); return held }
        client.start(); await wait("ready") { client.isConnected }
        async let answer = client.request("bot_callback", [:], timeout: 3, as: EmptyPayload.self)
        await wait("asked") { held != nil }; await pause(0.3)
        held?.go?([String: Any]())
        _ = try await answer
        client.stop()
    }
    func testAStoreTornDownWhileItStartsStaysDown() async {
        serve([chat("1")])
        let store = await make(starts: false)
        let starting = Task { await store.start() }
        await Task.yield()
        store.teardown()
        await starting.value; await pause(0.1)
        XCTAssertFalse(store.connected); XCTAssertTrue(server.sockets.isEmpty)
    }
}

/// The queue of protected chats, which comes with the keys — after the connection.
@MainActor final class SealedQueueTests: ScriptedChatCase {
    private var folder: URL!, stand: SealedStand!, keys: [String: AccountKey] = [:], alice: SealedChats!, group = Data()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sealed-queue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        stand = SealedStand(); keys = [:]
        alice = try stand.engine("alice", 1, in: folder, keys: &keys)
        _ = try stand.engine("bob", 2, in: folder, keys: &keys)
        group = try await alice.protect(conversation: "7001", peer: "bob")
    }
    override func tearDown() async throws {
        try await super.tearDown()
        try? FileManager.default.removeItem(at: folder)
    }
    private func store(_ storage: SealedOutboxStorage) async -> ChatStore {
        var chat = Conversation(id: "7001", peer_id: "2", name: "Боб")
        chat.mobile_account_id = "bob"; chat.e2ee_since = "0"; chat.generations = [ChatGeneration(group_id: group.base64EncodedString(), from_message_id: "0")]
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(chat)
            case "messages": return ["messages": [Any]()]
            case "send": return ["message": self.json(Message(id: "9100", conversation_id: "7001", sender_id: "1", text: "", created_at: 1, client_message_id: params["client_message_id"] as? String))]
            default: return [String: Any]()
            }
        }
        var dependencies = ChatStore.Dependencies(session: ScriptedSession(), transports: server, outbox: Outbox(storage: storage),
                                                  history: HistoryCache(account: "alice", storage: MemoryHistoryStorage()), media: nil)
        dependencies.sealedOutbox = storage
        let store = ChatStore(account: "alice", demo: nil, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
        await wait("connected") { store.connected && !store.conversations.isEmpty }
        return store
    }
    private func archive() throws -> SealedArchive { try XCTUnwrap(SealedArchive.open(folder: folder.appendingPathComponent("archive"), key: Data(repeating: 1, count: 32))) }

    func testWhatWaitedGoesOnceTheKeysAreHere() async throws {
        let archive = try archive()
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: "7001", text: "привет", status: .sending)
        item.sealed = true; item.queued_at = 1
        try archive.queue(item)
        let store = await store(SealedOutboxStorage(plain: MemoryOutboxStorage()))
        defer { store.teardown() }
        store.useSealed(alice, archive: archive)
        await wait("it goes by itself") { self.server.count("send") == 1 && store.pending.isEmpty }
        XCTAssertNotNil(server.log.first { $0.op == "send" }?.params["sealed"])
        XCTAssertEqual(try archive.queuedKeys(), [])
    }
    func testSendNowKeepsTheScheduledMessageTheQueueHasNoRoomFor() async throws {
        let plain = MemoryOutboxStorage()
        for index in 0..<OutboxLimits.texts { try plain.write(PendingMessage(key: ChatIDs.messageKey(), conversation: "555\(index)", text: "x", status: .uncertain)) }
        let store = await store(SealedOutboxStorage(plain: plain))
        defer { store.teardown() }
        store.useSealed(alice, archive: try archive())
        var waiting = ScheduledMessage(id: "77", conversation_id: "7001", text: "важное", send_at: Date().timeIntervalSince1970 + 3600)
        waiting.client_message_id = ChatIDs.messageKey(); waiting.sealed = .init(block: "AA==", group_id: group.base64EncodedString())
        store.scheduled.put("7001", [waiting])
        store.sendScheduledNow("7001", "77")
        await wait("said") { !store.error.isEmpty }; await pause(0.2)
        XCTAssertEqual(server.count("scheduled_delete"), 0)
        XCTAssertEqual(store.scheduled.of("7001")?.count, 1)
    }
}
