import XCTest
@testable import PairxChatCore

/// What a send says of itself: taken or not, kept or not, and where it goes when it is ready late.
@MainActor final class SendingTests: ScriptedChatCase {
    private func serve(_ chats: [Conversation]) {
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return ["conversations": chats.map { self.json($0) }]
            case "messages": return self.page(50...50, params["conversation_id"] as! String)
            case "send": return ["message": self.json(self.message(60 + self.server.count("send"), params["conversation_id"] as! String, params["text"] as? String, from: "1", key: params["client_message_id"] as? String))]
            default: return [String: Any]()
            }
        }
    }
    private final class Full: OutboxStorage {
        struct NoRoom: Error {}
        func list() throws -> [PendingMessage] { [] }
        func write(_ item: PendingMessage) throws { throw NoRoom() }
        func remove(key: String) throws {}
    }

    func testARefusedTextSaysSoAndStays() async {
        serve([chat("200")])
        let store = await connected()
        await open(store, "200", shows: 1)
        store.draft("слова")
        // Too long: said as that, not as a full disk.
        XCTAssertFalse(store.send(String(repeating: "я", count: OutboxLimits.textCodePoints + 1)))
        XCTAssertEqual(store.error, Strings.Error.messageTooLong)
        XCTAssertEqual(store.outboxError, "")
        // As many as the queue takes wait for the person.
        store.pending = (0..<OutboxLimits.texts).map { _ in PendingMessage(key: ChatIDs.messageKey(), conversation: "200", text: "x", status: .failed) }
        XCTAssertFalse(store.send("слова"))
        XCTAssertEqual(store.error, Strings.Store.waitSending)
        XCTAssertEqual(store.drafts["200"], "слова")
        XCTAssertEqual(server.count("send"), 0)
    }

    /// A notice lies over the messages: it goes by itself, a newer one has its own time, and a failed load waits for the tap.
    func testANoticeGoesByItselfAndAFailedLoadStays() async {
        serve([chat("230")])
        let store = await connected()
        await open(store, "230", shows: 1)
        store.noticeTime = 0.4
        store.setError("раз"); await pause(0.25)
        store.setError("два"); await pause(0.25)
        XCTAssertEqual(store.error, "два", "not taken away by the time of the first")
        await wait("gone") { store.error.isEmpty }
        store.setError("не загрузилось", retry: true); await pause(0.6)
        XCTAssertEqual(store.error, "не загрузилось")
    }

    func testTwoQuickTextsBothGoInOrderAndTheSameTapTwiceGoesOnce() async {
        serve([chat("201")])
        let store = await connected()
        await open(store, "201", shows: 1)
        var kept: [Bool] = []
        XCTAssertTrue(store.send("раз") { kept.append($0) })
        XCTAssertFalse(store.send("раз"), "the same words, still being written down")
        XCTAssertTrue(store.send("два") { kept.append($0) })
        await wait("both") { self.server.count("send") == 2 && store.pending.isEmpty }
        XCTAssertEqual(server.log.filter { $0.op == "send" }.map { $0.params["text"] as? String }, ["раз", "два"])
        XCTAssertEqual(kept, [true, true])
    }

    func testADiskThatRefusesIsTold() async {
        serve([chat("202")])
        let store = await connected(outbox: Full())
        await open(store, "202", shows: 1)
        store.draft("слова")
        var kept: Bool?
        XCTAssertTrue(store.send("слова") { kept = $0 })
        await wait("told") { kept != nil }
        XCTAssertEqual(kept, false)
        XCTAssertEqual(store.outboxError, Strings.Store.saveFailed)
        XCTAssertEqual(store.drafts["202"], "слова")
    }

    /// A voice message trimmed while the person went to another chat goes where it was recorded, with the reply of that moment.
    func testWhatIsReadyLateGoesWhereItWasSentFrom() async throws {
        serve([chat("210"), chat("211")])
        let store = await connected()
        await open(store, "210", shows: 1)
        store.replyTo(store.messages[0])
        let prepared = try XCTUnwrap(store.prepareSend())
        XCTAssertNil(store.reply, "the reply went with it")
        await open(store, "211", shows: 1)
        store.replyTo(store.messages[0])
        XCTAssertNotNil(store.sendVoice(Data([1]), duration: 1, using: prepared))
        await wait("sent") { self.server.count("send") == 1 && store.pending.isEmpty }
        let sent = try XCTUnwrap(server.log.first { $0.op == "send" }?.params)
        XCTAssertEqual(sent["conversation_id"] as? String, "210"); XCTAssertEqual(sent["reply_to_id"] as? String, "50")
        XCTAssertEqual(store.reply?.conversation_id, "211", "the one written meanwhile is another")
        XCTAssertFalse(store.messages.contains { $0.conversation_id == "210" })
    }
    func testAnotherAccountOrAFailedExportSendsNothing() async throws {
        serve([chat("212")])
        let store = await connected()
        await open(store, "212", shows: 1)
        store.replyTo(store.messages[0])
        let prepared = try XCTUnwrap(store.prepareSend())
        store.cancelSend(prepared)
        XCTAssertEqual(store.reply?.id, "50", "the reply is back")
        let other = ChatStore(account: "another", demo: nil, dependencies: .init(session: ScriptedSession(), transports: ScriptedServer(), outbox: Outbox(storage: MemoryOutboxStorage()),
                                                                                history: HistoryCache(account: "another", storage: MemoryHistoryStorage()), media: nil))
        await other.start()
        XCTAssertNil(other.sendVoice(Data([1]), duration: 1, using: prepared))
        other.teardown()
        store.teardown()
        XCTAssertNil(store.sendVoice(Data([1]), duration: 1, using: prepared))
        XCTAssertEqual(server.count("send"), 0)
    }
    private func photo() -> AlbumItemDraft {
        AlbumItemDraft(key: ChatIDs.messageKey(), photo: PhotoDraft(id: ChatIDs.messageKey(), image: Data([0xFF, 0xD8, 0xFF, 0xD9]).base64EncodedString()))
    }
    /// What will not fit is known at the tap; what was promised a place has it, whatever comes meanwhile.
    func testTheTapTellsWhatWillGo() async throws {
        server.features += ["albums", "encrypted_media", "formatting", "video_circle"]; server.hosts = ["127.0.0.1:9"]
        var slow = chat("231", group: true, pts: 1); slow.role = "member"; slow.slow_mode = 60
        serve([chat("230"), slow])
        let store = await connected()
        defer { EncryptedMedia.shared.forget() }
        await open(store, "230", shows: 1)
        store.replyTo(store.messages[0])
        // Too big, and one that only the export will tell of.
        let mixed = try XCTUnwrap(store.prepareSend(items: [.init(.video, bytes: MediaFile.maxSize + 1), .init(.video), .init(.photo)], grouped: true))
        XCTAssertEqual(mixed.taken, [1, 2]); XCTAssertEqual(mixed.left, [0]); XCTAssertEqual(mixed.leftReason, Strings.Attach.tooLarge); XCTAssertTrue(mixed.bigFiles)
        store.cancelSend(mixed); XCTAssertEqual(store.reply?.id, "50")
        XCTAssertNil(store.prepareSend(items: [.init(.file, bytes: MediaFile.maxSize + 1)])); XCTAssertEqual(store.error, Strings.Attach.tooLarge)
        XCTAssertNil(store.prepareSend(items: [.init(.photo)], caption: String(repeating: "я", count: 4001))); XCTAssertEqual(store.reply?.id, "50", "the reply stays")

        // Offline everything waits in the queue, and nothing is «too large» for that.
        server.drop(); await wait("offline") { !store.connected }
        let three = (0..<3).map { _ in
            PendingMessage(key: ChatIDs.messageKey(), conversation: "999", text: "x", status: .failed, media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "f", size: 1, bytes: Data([1])))
        }
        store.pending = three
        let part = try XCTUnwrap(store.prepareSend(items: (0..<4).map { _ in SendItem(.file, bytes: MediaFile.maxSize) }))
        XCTAssertEqual(part.taken, [0, 1]); XCTAssertEqual(part.left, [2, 3]); XCTAssertEqual(part.leftReason, Strings.Store.waitSending)
        XCTAssertNil(store.prepareSend(items: [.init(.photo)]), "both places are promised")
        XCTAssertTrue(store.hasRoomForWords(), "a text takes none of them")
        // Its album is ready while the queue is full after all: it waits in sight, with what was chosen then.
        store.cancelSend(part)
        let album = try XCTUnwrap(store.prepareSend(items: [.init(.photo), .init(.photo)], grouped: true))
        store.pending = three + three.map { var p = $0; p.key = ChatIDs.messageKey(); return p }
        XCTAssertTrue(store.sendMedia([photo(), photo()], caption: "жирно", grouped: true, entities: [TextEntity(type: "bold", offset: 0, length: 5)], using: album))
        await pause(0.1)
        XCTAssertEqual(store.awaitingTurn.map { $0.album?.count }, [2])
        store.pending = []
        await wait("its turn") { store.pending.count == 1 }
        XCTAssertEqual(store.pending[0].entities?.count, 1)

        // One message in slow mode.
        store.pending = []; server.networkGone = false; await wait("back") { store.connected }
        await open(store, "231", shows: 1)
        let one = try XCTUnwrap(store.prepareSend(items: [.init(.file), .init(.file)]))
        XCTAssertEqual(one.taken, [0]); XCTAssertEqual(one.left, [1]); XCTAssertNotNil(one.leftReason)
        store.cancelSend(one)
        XCTAssertEqual(store.prepareSend(items: [.init(.photo), .init(.photo)], grouped: true)?.taken, [0, 1], "an album is one")
        // Picked in another chat than the one open now.
        let place = try XCTUnwrap(store.prepareSend(items: [.init(.photo)], to: (chat("230"), nil)))
        XCTAssertEqual(place.conversation.id, "230")
        store.error = ""
        XCTAssertTrue(store.sendMedia([photo(), photo()], caption: "", grouped: false, to: "231"))
        XCTAssertNotEqual(store.error, "", "the one left out is said")
    }
    /// The disk has no room though the queue seemed to: it waits, and is not dropped.
    func testAFullDiskQueueIsWaitedFor() async throws {
        serve([chat("232")])
        let box = MemoryOutboxStorage()
        let store = await connected(outbox: box)
        await open(store, "232", shows: 1)
        server.drop(); await wait("offline") { !store.connected }
        let others = (0..<5).map { _ in
            PendingMessage(key: ChatIDs.messageKey(), conversation: "999", text: "x", status: .uncertain, media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "f", size: 1, bytes: Data([1])))
        }
        for item in others { try box.write(item) }
        XCTAssertTrue(store.sendMedia([photo()], caption: "", grouped: false, to: "232"))
        await pause(0.3)
        XCTAssertEqual(store.awaitingTurn.count, 1); XCTAssertEqual(store.error, "")
        try box.remove(key: others[0].key)
        await wait("in the queue") { store.pending.count == 1 && store.awaitingTurn.isEmpty }
    }
    /// A round video has no field to go back to: without room, or before the queue is read, it stays in the chat.
    func testARoundVideoIsNeverLost() async throws {
        server.features += ["video_circle"]
        serve([chat("233")])
        let store = await connected()
        await open(store, "233", shows: 1)
        server.drop(); await wait("offline") { !store.connected }
        let prepared = try XCTUnwrap(store.prepareRecording())
        // Five texts, and the ten recordings past them.
        store.pending = (0..<15).map { index in
            var item = PendingMessage(key: ChatIDs.messageKey(), conversation: "999", text: "x", status: .uncertain)
            if index >= 5 { item.media = MediaDraft(id: ChatIDs.messageKey(), kind: .voice, name: "v.m4a", size: 1, bytes: Data([1])) }
            return item
        }
        let key = try XCTUnwrap(store.sendVideoCircle(Data([1]), duration: 2, using: prepared))
        XCTAssertEqual(store.pending.last?.key, key); XCTAssertEqual(store.pending.last?.status, .failed); XCTAssertEqual(store.error, Strings.Store.waitSending)
        XCTAssertNil(store.sendVoice(Data([1]), duration: 1), "a voice message goes back to its field")
        store.pending.removeAll { $0.key != key }
        server.networkGone = false; await wait("back") { store.connected }; await pause(0.05)
        XCTAssertEqual(server.count("send"), 0, "not by itself")
        store.retryPending(key)
        await wait("sent again") { self.server.count("send") == 1 && store.pending.isEmpty }
        // Before the queue is read: what is read then does not push it out.
        let box = MemoryOutboxStorage(), other = PendingMessage(key: ChatIDs.messageKey(), conversation: "999", text: "x", status: .failed)
        try box.write(other)
        let early = await make(outbox: box, starts: false)
        early.chosen = chat("233")
        let kept = try XCTUnwrap(early.sendVideoCircle(Data([1]), duration: 2, using: try XCTUnwrap(early.prepareRecording())))
        await early.start()
        XCTAssertEqual(Set(early.pending.map(\.key)), [kept, other.key])
    }

    /// «Into the chat itself» is as much a place as a thread is; and the thread's words are not the chat's draft.
    func testAThreadOpenedAfterwardsTakesNothingOfTheChats() async throws {
        var section = chat("214"); section.kind = "section"; section.space_id = "9"
        server.features += ["channels", "threads"]
        serve([chat("215")])
        let store = await connected()
        store.open(section)
        await wait("the history") { store.messages.count == 1 && !store.loading }
        store.draft("слова чата"); await pause(0.05)
        let prepared = try XCTUnwrap(store.prepareSend())
        store.openThread(ThreadInfo(conversation_id: "214", root_id: "50", title: "t", created_by: "2", archive_after: 86_400, following: true))
        XCTAssertNotNil(store.openThread)
        XCTAssertNotNil(store.sendVoice(Data([1]), duration: 1, using: prepared))
        store.draft("слова ветки")
        await wait("sent") { self.server.count("send") == 1 }
        XCTAssertNil(server.log.first { $0.op == "send" }?.params["thread_id"])
        store.refresh(); await pause(2)
        let drafts = server.log.filter { $0.op == "save_draft" }.compactMap { $0.params["text"] as? String }
        XCTAssertFalse(drafts.isEmpty); XCTAssertEqual(Set(drafts), ["слова чата"])
        XCTAssertTrue(store.back())
        XCTAssertEqual(store.drafts["214"], "слова чата")
    }
    /// The disk refused a recording: it cannot be made again, so it stays in the chat to be sent again.
    func testARecordingTheDiskRefusedStaysInTheChat() async {
        serve([chat("216")])
        let store = await connected(outbox: Full())
        await open(store, "216", shows: 1)
        let key = store.sendVoice(Data([1]), duration: 1)
        await wait("said") { !store.error.isEmpty }
        XCTAssertEqual(store.pending.map(\.key), [key]); XCTAssertEqual(store.pending.first?.status, .failed)
        XCTAssertEqual(store.pending.first?.media?.bytes, Data([1]))
    }
    /// Two messages' files go up at once; the rest wait, without their time running, and one taken back leaves the line.
    func testNotAllFilesGoUpAtOnce() async throws {
        let store = await make(starts: false)
        for key in ["a", "b"] { try await store.uploadPlace(key) }
        let third = Task { try await store.uploadPlace("c") }, fourth = Task { try await store.uploadPlace("d") }
        await pause(0.15)
        XCTAssertEqual(store.uploadsGoing, ["a", "b"]); XCTAssertTrue(store.sendWaiting.isSuperset(of: ["c", "d"]))
        third.cancel(); store.leaveUploads("a")
        try await fourth.value
        XCTAssertEqual(store.uploadsGoing, ["b", "d"]); XCTAssertTrue(store.uploadLine.isEmpty); XCTAssertTrue(store.sendWaiting.isEmpty)
    }
    /// The first text fails and goes again by itself: the second, written after it, still comes after it.
    func testATextWaitsForTheOneBeforeItThatGoesAgain() async {
        serve([chat("217")])
        let answer = server.answer
        var failures = 1
        server.answer = { op, params in
            if op == "send", params["text"] as? String == "раз", failures > 0 { failures -= 1; return ScriptedServer.Refusal(code: 503) }
            return answer(op, params)
        }
        let store = await connected()
        store.resendPauses = [0.3, 1, 1]
        await open(store, "217", shows: 1)
        store.send("раз"); await wait("failed once") { store.pending.first?.status == .uncertain }
        store.send("два")
        await wait("both") { self.server.count("send") == 3 && store.pending.isEmpty }
        XCTAssertEqual(server.log.filter { $0.op == "send" }.map { $0.params["text"] as? String }, ["раз", "раз", "два"])
    }

    /// The server is away for longer than the three pauses: the message still goes by itself, on the same connection. A refusal
    /// is not repeated.
    func testAMessageGoesOnTryingAfterTheThirdPause() async {
        serve([chat("219")])
        let answer = server.answer
        var failures = 6
        server.answer = { op, params in
            guard op == "send" else { return answer(op, params) }
            if params["text"] as? String == "нельзя" { return ScriptedServer.Refusal(code: 403) }
            if failures > 0 { failures -= 1; return ScriptedServer.Refusal(code: 503) }
            return answer(op, params)
        }
        let store = await connected()
        store.resendPauses = [0.02, 0.02, 0.02]; store.resendEvery = 0.03...0.06
        await open(store, "219", shows: 1)
        store.send("раз")
        await wait("it went") { self.server.count("send") == 7 && store.pending.isEmpty }
        XCTAssertEqual(Set(server.log.filter { $0.op == "send" }.compactMap { $0.params["client_message_id"] as? String }).count, 1, "one message")
        XCTAssertEqual(server.sockets.count, 1, "no new connection was needed")
        store.send("нельзя")
        await wait("refused") { store.pending.first?.status == .failed }; await pause(0.3)
        XCTAssertEqual(server.count("send"), 8)
    }
    /// The server is away for long and comes back on the same connection: one message at a time goes to see, and then all of
    /// them go, each chat's in the order they were written.
    func testAfterALongTroubleEachChatKeepsItsOrder() async throws {
        serve([chat("221"), chat("222")])
        let answer = server.answer
        var down = true
        server.answer = { op, params in op == "send" && down ? ScriptedServer.Refusal(code: 503) : answer(op, params) }
        let disk = MemoryOutboxStorage()
        for index in 0..<10 {
            try disk.write(PendingMessage(key: ChatIDs.messageKey(), conversation: index % 3 == 2 ? "222" : "221", text: "\(index)", status: .uncertain, queued_at: Double(index + 1)))
        }
        let store = await make(outbox: disk, starts: false)
        store.resendPauses = [0.02]; store.resendEvery = 0.3...0.4
        await store.start()
        await wait("all wait", 8) { store.slowWords.count == 10 && store.sending.isEmpty }
        let before = server.count("send")
        await pause(1)
        XCTAssertLessThanOrEqual(server.count("send") - before, 4, "one goes to see, not all")
        await wait("between two tries") { store.sending.isEmpty }
        let tried = server.count("send"); down = false
        await wait("all went", 8) { store.pending.isEmpty }
        let sent = server.log.filter { $0.op == "send" }.dropFirst(tried)
        XCTAssertEqual(sent.count, 10)
        for id in ["221", "222"] {
            let texts = sent.filter { $0.params["conversation_id"] as? String == id }.compactMap { ($0.params["text"] as? String).flatMap { Int($0) } }
            XCTAssertEqual(texts, texts.sorted(), id)
        }
        XCTAssertNil(store.slowAt)
    }
    /// The server is away while a video is being made ready: the slow tries are for what is in the queue. They neither send the
    /// video nor count it, and it holds none of the texts written before it or in other chats.
    func testTheSlowTriesLeaveAVideoBeingMadeReadyAlone() async throws {
        serve([chat("228"), chat("229")])
        let answer = server.answer
        var down = true
        server.answer = { op, params in op == "send" && down ? ScriptedServer.Refusal(code: 503) : answer(op, params) }
        let store = await connected()
        store.resendPauses = []; store.resendEvery = 0.03...0.06
        await open(store, "229", shows: 1)
        store.send("там"); await wait("the other chat waits") { store.slowWords.count == 1 && store.sending.isEmpty }
        await open(store, "228", shows: 1)
        store.send("до"); await wait("both wait") { store.slowWords.count == 2 || store.pending.count == 2 }
        let prepared = try XCTUnwrap(store.prepareSend(items: [SendItem(.video)]))
        let key = ChatIDs.messageKey()
        let shown = AlbumItemDraft(key: key, media: MediaDraft(id: ChatIDs.messageKey(), kind: .video, name: "video.mp4", size: 3_000_000, metadata: AttachmentMetadata(width: 720, height: 1280, duration: 9), bytes: Data()),
                                   width: 720, height: 1280)
        XCTAssertTrue(store.placeMedia([shown], caption: "", grouped: false, using: prepared))
        let alone = { store.awaitingTurn.map(\.key) == [key] && store.isPreparing(key) && !store.sending.contains(key) && store.autoResends[key] == nil && store.slowFiles[key] == nil }
        let tried = server.count("send")
        await wait("several slow tries") { self.server.count("send") >= tried + 4 }
        XCTAssertTrue(alone())
        down = false
        await wait("the texts went without it") { store.pending.isEmpty }
        XCTAssertTrue(alone())
        XCTAssertFalse(server.log.contains { $0.op == "send" && $0.params["client_message_id"] as? String == key })
        XCTAssertTrue(store.cancelUpload(key)); XCTAssertTrue(store.awaitingTurn.isEmpty)
    }
    /// Texts wait for the server to be tried again, and the person writes one more: it does not go before them, also while a
    /// message of another chat is being tried.
    func testANewTextGoesAfterThoseThatWait() async {
        for trying in [false, true] {
            serve([chat("226")])
            let answer = server.answer
            var down = true
            server.answer = { op, params in op == "send" && down ? ScriptedServer.Refusal(code: 503) : answer(op, params) }
            let store = await connected()
            store.resendPauses = []
            await open(store, "226", shows: 1)
            store.send("раз"); await wait("the first waits") { store.slowWords.count == 1 && store.sending.isEmpty }
            store.send("два"); await wait("both wait") { store.slowWords.count == 2 && store.sending.isEmpty }
            let tried = server.count("send"); down = false
            store.slowTrying = trying
            store.send("три"); await wait("all went, trying: \(trying)") { store.pending.isEmpty && self.server.count("send") >= tried + 3 }
            XCTAssertEqual(server.log.filter { $0.op == "send" }.dropFirst(tried).map { $0.params["text"] as? String }, ["раз", "два", "три"])
            store.teardown(); server.log = []
        }
    }
    /// The disk takes its time over a message that goes again, and the person deletes it meanwhile: nothing of it is sent.
    func testAMessageDeletedWhileTheDiskIsAskedIsNotSent() async throws {
        serve([chat("227")])
        let disk = Slow()
        let item = PendingMessage(key: ChatIDs.messageKey(), conversation: "227", text: "раз", status: .failed, queued_at: 1)
        let store = await connected(outbox: disk)
        store.pending = [item]
        disk.holds = true
        store.retryPending(item.key); await wait("on its way to the disk") { disk.asked }
        store.removePending(item.key)
        disk.holds = false
        await wait("gone") { store.pending.isEmpty && store.sending.isEmpty }; await pause(0.1)
        XCTAssertEqual(server.count("send"), 0); XCTAssertEqual(try disk.list().count, 0)
    }
    /// Writes only once `holds` is over.
    private final class Slow: OutboxStorage, @unchecked Sendable {
        private let lock = NSLock(), inner = MemoryOutboxStorage()
        private var held = false, came = false
        var holds: Bool { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }
        var asked: Bool { lock.withLock { came } }
        func list() throws -> [PendingMessage] { try lock.withLock { try inner.list() } }
        func write(_ item: PendingMessage) throws {
            lock.withLock { came = true }
            while holds { usleep(2_000) }
            try lock.withLock { try inner.write(item) }
        }
        func remove(key: String) throws { try lock.withLock { try inner.remove(key: key) } }
    }
    /// What no repeat can mend is said at once; too much at once is not the person's trouble.
    func testAFaultOfTheMessageIsSaidAndAHurryIsNot() async {
        serve([chat("223")])
        let answer = server.answer
        var hurried = 1
        server.answer = { op, params in
            guard op == "send" else { return answer(op, params) }
            if params["text"] as? String == "рано" { return ScriptedServer.Refusal(code: 429, reason: "slow_mode_wait") }
            if hurried > 0 { hurried -= 1; return ScriptedServer.Refusal(code: 429) }
            return answer(op, params)
        }
        let store = await connected()
        store.resendPauses = [0.02, 0.02]
        let photo = PendingMessage(key: ChatIDs.messageKey(), conversation: "223", text: "", status: .sending, photo: PhotoDraft(id: ChatIDs.messageKey(), image: "AAAA"))
        await store.transmit(photo)
        XCTAssertEqual(store.pending.map(\.status), [.failed]); XCTAssertEqual(store.pending.first?.error, Strings.Media.badPhoto)
        store.removePending(photo.key)
        await store.transmit(PendingMessage(key: ChatIDs.messageKey(), conversation: "223", text: "раз", status: .sending))
        XCTAssertEqual(store.pending.map(\.status), [.uncertain])
        await wait("again by itself") { store.pending.isEmpty }
        XCTAssertEqual(server.count("send"), 2)
        await store.transmit(PendingMessage(key: ChatIDs.messageKey(), conversation: "223", text: "рано", status: .sending))
        XCTAssertEqual(store.pending.map(\.status), [.failed])
    }
    /// Files wait longer and longer; a message without one beside them does not.
    func testFilesAreTriedMoreAndMoreSeldom() async {
        serve([chat("224")])
        let store = await connected()
        store.resendPauses = []
        let file = PendingMessage(key: ChatIDs.messageKey(), conversation: "224", text: "", status: .uncertain,
                                  media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "f", size: 1, bytes: Data([1])))
        var waits: [Double] = []
        for _ in 0..<6 { store.scheduleResend(file); waits.append(((store.slowFiles[file.key]?.timeIntervalSinceNow ?? 0) / 60).rounded()) }
        XCTAssertEqual(waits, [2, 4, 8, 16, 30, 30]); XCTAssertNil(store.slowAt)
    }
    /// Deleted while only the server knows: it goes when the attempt has failed, on the disk too.
    func testAMessageDeletedOnItsWayGoesIfItWasNotTaken() async throws {
        serve([chat("225")])
        let answer = server.answer, held = ScriptedServer.Held()
        server.answer = { op, params in op == "send" ? held : answer(op, params) }
        let disk = MemoryOutboxStorage()
        let store = await connected(outbox: disk)
        await open(store, "225", shows: 1)
        store.send("раз"); await wait("on its way") { self.server.count("send") == 1 }
        store.removePending(store.pending[0].key)
        XCTAssertEqual(store.pending.count, 1, "the server may have it")
        server.drop()
        await wait("gone") { store.pending.isEmpty }; await pause(0.05)
        XCTAssertEqual(try disk.keys(), [])
        server.networkGone = false; await wait("back") { store.connected }; await pause(0.1)
        XCTAssertEqual(server.count("send"), 1)
    }
    /// Without a connection nothing is tried: it goes with the next one.
    func testNothingIsTriedWithoutAConnection() async {
        serve([chat("220")])
        let answer = server.answer
        server.answer = { op, params in op == "send" ? ScriptedServer.Refusal(code: 503) : answer(op, params) }
        let store = await connected()
        store.resendPauses = [0.02]; store.resendEvery = 0.03...0.06
        await open(store, "220", shows: 1)
        store.send("раз")
        await wait("tried again") { self.server.count("send") > 2 }
        server.drop(); await wait("offline") { !store.connected }; await pause(0.1)
        let tried = server.count("send"); await pause(0.3)
        XCTAssertEqual(server.count("send"), tried); XCTAssertEqual(store.pending.map(\.status), [.uncertain])
        server.answer = answer; server.networkGone = false
        await wait("sent") { store.pending.isEmpty }
        XCTAssertEqual(server.count("send"), tried + 1)
    }

    /// A video too big for memory goes up for as long as an hour: the text written after it does not wait for that, and the
    /// video on its way can be deleted, on the disk too.
    func testABigFileHoldsNobodyAndCanBeDeletedOnItsWay() async throws {
        server.features += ["encrypted_media"]; server.hosts = ["127.0.0.1:9"]
        serve([chat("218")])
        let answer = server.answer
        server.answer = { op, params in op == "media_upload_begin" ? ScriptedServer.Held() : answer(op, params) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("big-" + UUID().uuidString)
        try Data([1, 2, 3]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file); EncryptedMedia.shared.forget() }
        let video = PendingMessage(key: ChatIDs.messageKey(), conversation: "218", text: "", status: .uncertain, queued_at: 1,
                                   media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "a.mp4", size: 3, bytes: Data(), file: file))
        let text = PendingMessage(key: ChatIDs.messageKey(), conversation: "218", text: "слова", status: .uncertain, queued_at: 2)
        // Left by an earlier run: both go again with the connection.
        let disk = MemoryOutboxStorage()
        try disk.write(video); try disk.write(text)
        let store = await connected(outbox: disk)
        await wait("the text went, the video still goes up", 1.5) { self.server.count("send") == 1 && store.pending.map(\.key) == [video.key] && self.server.count("media_upload_begin") == 1 }
        XCTAssertEqual(server.log.first { $0.op == "send" }?.params["text"] as? String, "слова")
        XCTAssertEqual(store.pending.first?.status, .sending); XCTAssertTrue(store.canCancelUpload(video.key))
        store.removePending(video.key)
        XCTAssertTrue(store.pending.isEmpty)
        await wait("off the disk") { (try? disk.list().isEmpty) == true && !store.sending.contains(video.key) }
        await pause(0.2)
        XCTAssertTrue(store.pending.isEmpty, "it does not come back"); XCTAssertEqual(server.count("send"), 1)
    }
    /// A text that waits for the one before it can be deleted; one the server already has is left alone.
    func testATextIsDeletedOnlyUntilItHasGone() async {
        serve([chat("219")])
        let answer = server.answer
        let held = ScriptedServer.Held()
        server.answer = { op, params in op == "send" && params["text"] as? String == "раз" ? held : answer(op, params) }
        let store = await connected()
        await open(store, "219", shows: 1)
        store.send("раз"); await wait("on its way") { self.server.count("send") == 1 }
        store.send("два"); await wait("waits") { store.pending.count == 2 && store.sendWaiting.contains(store.pending[1].key) }
        let first = store.pending[0].key, second = store.pending[1].key
        XCTAssertFalse(store.canCancelUpload(first)); XCTAssertTrue(store.canCancelUpload(second))
        store.removePending(first); store.removePending(second)
        XCTAssertEqual(store.pending.map(\.key), [first], "the server may have it")
        held.go?(["message": json(message(61, "219", "раз", from: "1", key: first))])
        await wait("the first is sent") { store.pending.isEmpty }
        await pause(0.2)
        XCTAssertEqual(server.log.filter { $0.op == "send" }.map { $0.params["text"] as? String }, ["раз"])
    }

    /// Slow mode is asked at the tap, not when the export ends.
    func testSlowModeIsOfTheMomentOfSending() async throws {
        var group = chat("213", group: true, pts: 1); group.role = "member"; group.slow_mode = 60
        serve([group])
        let store = await connected()
        await open(store, "213", shows: 1)
        let prepared = try XCTUnwrap(store.prepareSend())
        store.slowModeSent("213")
        XCTAssertNil(store.prepareSend(), "held now")
        XCTAssertNotNil(store.sendVoice(Data([1]), duration: 1, using: prepared))
        await wait("sent") { self.server.count("send") == 1 }
    }
}
