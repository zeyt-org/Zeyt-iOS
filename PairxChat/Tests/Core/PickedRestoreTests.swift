import XCTest
@testable import PairxChatCore

/// What was sent and still being made ready when the app was closed (PickedRecord.swift), and albums whose items go up as they
/// are ready (ChatStore+Early.swift).
@MainActor final class PickedRestoreTests: ScriptedChatCase {
    override var account: String { "picked-account" }
    /// The app's side: makes an item when the test says so.
    private final class Maker: PickedMedia {
        var asked: [String] = [], originals: [String: Data] = [:], shows = 0
        var results: [String: Result<AlbumItemDraft, Error>] = [:]
        func shown(_ key: String, _ source: Data, original: URL?) async -> AlbumItemDraft? {
            shows += 1
            return AlbumItemDraft(key: key, photo: PhotoDraft(id: ChatIDs.messageKey(), image: demoPhotoBase64), poster: Data(base64Encoded: demoPhotoBase64))
        }
        func make(_ source: Data, original: URL?, big: Bool, turns: MakingTurns, progress: @escaping @Sendable (Double) -> Void) async throws -> AlbumItemDraft {
            let name = String(decoding: source, as: UTF8.self)
            asked.append(name)
            if let original { originals[name] = try? Data(contentsOf: original) }
            while results[name] == nil { try await Task.sleep(nanoseconds: 3_000_000) }
            return try results[name]!.get()
        }
    }

    private var stand: MediaStand!, folder: URL!, storage: FileOutboxStorage!
    private let picture = Data(base64Encoded: demoPhotoBase64)!
    private var texts: [String] { server.log.filter { $0.op == "send" }.map { $0.params["text"] as? String ?? "" } }
    private var root: URL { FileOutboxStorage.root(account: account, documents: folder) }
    private func records() -> [URL] { ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix("picked-") } }

    override func setUp() async throws {
        stand = try await MediaStand.start()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("picked-" + UUID().uuidString)
        storage = try FileOutboxStorage(account: account, documents: folder)
        BucketRoute.shared.retryDelays = []
        server.features += ["encrypted_media", "albums"]; server.hosts = [stand.host]
        server.answer = { [unowned self] op, params in
            let made: @MainActor (Int, Any?) -> Any = { n, key in self.json(self.message(60 + n, "220", params["text"] as? String ?? "", from: "1", key: key as? String)) }
            switch op {
            case "list": return self.list(self.chat("220"))
            case "messages": return self.page(50...50, params["conversation_id"] as! String)
            case "send": return ["message": made(self.server.count("send"), params["client_message_id"])]
            case "send_album": return ["messages": (params["items"] as! [[String: Any]]).enumerated().map { made($0, $1["client_message_id"]) }]
            case let op where op.hasPrefix("media_upload_"): return try? self.stand.answer(op, params)
            default: return [String: Any]()
            }
        }
    }
    override func tearDown() async throws {
        try await super.tearDown()
        stand.stop(); BucketRoute.shared.retryDelays = [2, 5]
        EncryptedMedia.shared.forget(); try? FileManager.default.removeItem(at: folder)
    }

    private func start(_ maker: Maker, offline: Bool = false, history: HistoryStorage = MemoryHistoryStorage()) async -> ChatStore {
        server.networkGone = offline
        let store = await make(outbox: storage, history: history, starts: false)
        store.pickedMedia = maker
        await store.start()
        if !offline {
            await wait("the first list") { store.connected && !store.conversations.isEmpty && !store.loading }
            if store.selected == nil { await open(store, "220", shows: 1) }
        }
        return store
    }
    /// The app is closed: nothing more is written, and the disk is as it was.
    private func close(_ store: ChatStore) async { await store.pickedWriting?.value; store.teardown(); await pause(0.05) }
    private func video(_ key: String) -> AlbumItemDraft {
        AlbumItemDraft(key: key, media: MediaDraft(id: ChatIDs.messageKey(), kind: .video, name: "video.mp4", size: 3_000_000, metadata: AttachmentMetadata(width: 720, height: 1280, duration: 9), bytes: Data()),
                       width: 720, height: 1280, poster: picture)
    }
    private func photo(_ key: String) -> AlbumItemDraft { AlbumItemDraft(key: key, photo: PhotoDraft(id: ChatIDs.messageKey(), image: demoPhotoBase64), width: 4, height: 3) }
    private func ready(_ size: Int = 5) -> AlbumItemDraft {
        AlbumItemDraft(key: ChatIDs.messageKey(), media: MediaDraft(id: ChatIDs.messageKey(), kind: .video, name: "video.mp4", size: Int64(size), metadata: AttachmentMetadata(width: 720, height: 1280, duration: 9),
                                                                    bytes: Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 7) })), poster: picture)
    }
    /// Sends items by names: each source is its name.
    @discardableResult private func place(_ store: ChatStore, _ names: [String], caption: String = "", grouped: Bool = false, photos: Bool = false, original: URL? = nil) throws -> (keys: [String], prepared: PreparedSend) {
        let keys = names.map { _ in ChatIDs.messageKey() }
        let prepared = try XCTUnwrap(store.prepareSend(items: names.map { _ in SendItem(photos ? .photo : .video) }, grouped: grouped, caption: caption))
        let picked = Dictionary(uniqueKeysWithValues: zip(keys, names.map { PickedItem(source: Data($0.utf8), original: original) }))
        XCTAssertTrue(store.placeMedia(keys.map { photos ? photo($0) : video($0) }, caption: caption, grouped: grouped, picked: picked, using: prepared))
        return (keys, prepared)
    }

    // MARK: After a restart

    func testAVideoGoesOnInItsPlaceBetweenTheTexts() async throws {
        let first = await start(Maker())
        first.reply = first.messages.last
        let (keys, _) = try place(first, ["a"], caption: "Смотри")
        let at = first.awaitingTurn.first?.queued_at
        XCTAssertTrue(first.send("Потом"))
        await wait("the text is kept") { (try? self.storage.keys().count) == 1 }
        XCTAssertTrue(texts.isEmpty, "it waits for the video")
        await close(first)

        let maker = Maker(), again = await start(maker)
        let item = try XCTUnwrap(again.awaitingTurn.first)
        XCTAssertEqual(item.key, keys[0]); XCTAssertEqual(item.queued_at, at); XCTAssertEqual(item.text, "Смотри"); XCTAssertEqual(item.reply_to_id, "50")
        XCTAssertEqual(item.media?.metadata?.duration, 9)
        await wait("its picture") { again.awaitingTurn.first?.media?.poster != nil }
        XCTAssertEqual(maker.asked, ["a"])
        await pause(0.2); XCTAssertTrue(texts.isEmpty, "the text still waits")
        maker.results["a"] = .success(ready())
        await wait("both went") { self.texts == ["Смотри", "Потом"] && again.pending.isEmpty }
        XCTAssertEqual(server.log.first { $0.op == "send" }?.params["client_message_id"] as? String, keys[0])
        XCTAssertEqual(server.log.first { $0.op == "send" }?.params["reply_to_id"] as? String, "50")
        await wait("the record goes") { self.records().isEmpty }
        XCTAssertTrue(again.preparing.isEmpty); XCTAssertEqual(again.placesTaken, 0)
    }

    func testOnlyWhatIsNotInTheQueueIsMadeAgain() async throws {
        let first = await start(Maker(), offline: true)
        first.conversations = [chat("220")]; first.open(first.conversations[0])
        let (keys, prepared) = try place(first, ["a", "b"], caption: "Два")
        await first.pickedWriting?.value
        let stale = try Data(contentsOf: records()[0].appendingPathComponent("record.json"))
        first.mediaMade(keys[0], ready(), using: prepared)
        await wait("the first is queued") { (try? self.storage.keys()) == [keys[0]] }
        await close(first)
        // Closed between the queue's write and the record's: the record still names both.
        try stale.write(to: records()[0].appendingPathComponent("record.json"))
        let maker = Maker(); maker.results["b"] = .success(ready())
        let again = await start(maker)
        await wait("both went") { again.pending.isEmpty && again.awaitingTurn.isEmpty && self.server.count("send") == 2 }
        XCTAssertEqual(maker.asked, ["b"])
        XCTAssertEqual(server.log.filter { $0.op == "send" }.compactMap { $0.params["client_message_id"] as? String }, keys)
    }

    func testAnAlbumComesBackWithoutWhatFellOut() async throws {
        let first = await start(Maker())
        let (keys, prepared) = try place(first, ["a", "b", "c"], caption: "Альбом", grouped: true)
        first.mediaNotMade(keys[0], "Не вышло", using: prepared)
        await close(first)
        let maker = Maker(); maker.results["b"] = .success(ready()); maker.results["c"] = .success(ready())
        let again = await start(maker)
        await wait("the album went") { self.server.count("send_album") == 1 && again.awaitingTurn.isEmpty }
        let items = server.log.first { $0.op == "send_album" }?.params["items"] as? [[String: Any]]
        XCTAssertEqual(items?.compactMap { $0["client_message_id"] as? String }, Array(keys[1...]))
        XCTAssertEqual(server.log.first { $0.op == "send_album" }?.params["text"] as? String, "Альбом")
    }

    func testWhatWasTakenBackDoesNotReturn() async throws {
        let first = await start(Maker())
        let (keys, _) = try place(first, ["a"], caption: "Нет")
        XCTAssertTrue(first.cancelUpload(keys[0]), "in the same turn, before the record was written")
        let (later, _) = try place(first, ["b"])
        await first.pickedWriting?.value
        XCTAssertEqual(records().count, 1)
        XCTAssertTrue(first.cancelUpload(later[0]))
        await close(first)
        XCTAssertTrue(records().isEmpty)
        let maker = Maker(), again = await start(maker)
        await pause(0.1)
        XCTAssertTrue(maker.asked.isEmpty); XCTAssertTrue(again.awaitingTurn.isEmpty)
    }

    func testWhatCannotBeReadIsSaidOnceThereIsAScreenAndItsWordsReturn() async throws {
        let history = MemoryHistoryStorage(), first = await start(Maker(), history: history)
        try place(first, ["a", "b"], caption: "Слова")
        await close(first)
        struct Gone: Error {}
        let maker = Maker(); maker.results["a"] = .failure(Gone()); maker.results["b"] = .failure(Gone())
        let again = await start(maker, history: history)
        await wait("given up") { again.awaitingTurn.isEmpty && maker.asked.count == 2 }
        XCTAssertEqual(again.drafts["220"], "Слова")
        var said: [String] = []
        again.onNotice = { title, _ in said.append(title) }
        XCTAssertEqual(said, [Strings.Attach.someFailed], "once for the send")
        await wait("the record goes") { self.records().isEmpty }
        XCTAssertEqual(server.count("send"), 0)
    }

    func testABrokenRecordIsSaidAndTheOthersGoOn() async throws {
        let first = await start(Maker())
        try place(first, ["a"])
        await close(first)
        let broken = root.appendingPathComponent("picked-" + UUID().uuidString.lowercased())
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("{".utf8).write(to: broken.appendingPathComponent("record.json"))
        let maker = Maker(), again = await start(maker)
        XCTAssertEqual(again.outboxError, Strings.Outbox.queueDamaged)
        maker.results["a"] = .success(ready())
        await wait("the other went") { self.server.count("send") == 1 }
        XCTAssertFalse(FileManager.default.fileExists(atPath: broken.path))
    }

    func testAfterFourStartsItIsGivenUp() async throws {
        let first = await start(Maker())
        try place(first, ["a"], caption: "Слова")
        await close(first)
        for _ in 0..<PickedRecord.limit {
            let maker = Maker(), store = await start(maker)
            await wait("begun") { maker.asked == ["a"] }
            await close(store)
        }
        let maker = Maker(), last = await start(maker)
        var said = 0
        last.onNotice = { _, _ in said += 1 }
        await pause(0.05)
        XCTAssertTrue(maker.asked.isEmpty); XCTAssertEqual(said, 1); XCTAssertEqual(last.drafts["220"], "Слова")
        XCTAssertTrue(last.awaitingTurn.isEmpty); XCTAssertTrue(records().isEmpty)
    }

    func testOffTheScreenNothingIsTried() async throws {
        let first = await start(Maker())
        try place(first, ["a"])
        await close(first)
        let maker = Maker(), store = await make(outbox: storage, starts: false)
        store.pickedMedia = maker; store.setForeground(false)
        await store.start(); await pause(0.4)
        XCTAssertEqual(store.awaitingTurn.count, 1); XCTAssertTrue(maker.asked.isEmpty)
        store.setForeground(true)
        await wait("begun on the screen") { maker.asked == ["a"] }
    }

    func testTheOriginalIsKeptAsLongAsItIsWanted() async throws {
        let file = folder.appendingPathComponent("camera.mov")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: file)
        let first = await start(Maker())
        try place(first, ["a"], original: file)
        await close(first)
        try FileManager.default.removeItem(at: file)
        let maker = Maker(), again = await start(maker)
        await wait("read") { maker.originals["a"] == Data("original".utf8) }
        maker.results["a"] = .success(ready())
        await wait("gone with the record") { self.records().isEmpty && again.awaitingTurn.isEmpty }
    }

    func testLeavingTheAccountErasesIt() async throws {
        let first = await start(Maker())
        try place(first, ["a"])
        await first.pickedWriting?.value
        XCTAssertEqual(records().count, 1)
        // A write queued a moment before must not bring it back.
        first.savePicked(first.pickedSends.keys.first!)
        first.teardown()
        LocalData.signOut(account: account, history: MemoryHistoryStorage(), documents: folder, temporary: false)
        try storage.keepPicked(PickedRecord(id: UUID(), messages: [], sources: [:], bigFiles: false), originals: [:])
        await pause(0.1)
        XCTAssertTrue(records().isEmpty)
        let maker = Maker(), again = await start(maker)
        XCTAssertTrue(again.awaitingTurn.isEmpty)
        // The next sign-in keeps what it sends.
        try place(again, ["b"])
        await again.pickedWriting?.value
        XCTAssertEqual(records().count, 1)
    }

    func testAProtectedChatsRecordIsInTheArchiveAlone() throws {
        let place = folder.appendingPathComponent("archive"), key = Data(repeating: 7, count: 32), file = folder.appendingPathComponent("camera.mov")
        let queue = SealedOutboxStorage(plain: storage)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("оригинал".utf8).write(to: file)
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: "220", text: "секретная подпись", status: .sending)
        item.media = video(item.key).media
        var record = PickedRecord(id: UUID(), messages: [item], sources: [item.key: Data("источник".utf8)], bigFiles: true)
        try queue.keepPicked(record, originals: [item.key: file])
        XCTAssertEqual(records().count, 1, "an open chat's is in the plain queue")
        record.messages[0].sealed = true
        XCTAssertThrowsError(try queue.keepPicked(record, originals: [item.key: file]), "no archive: it is kept nowhere")
        XCTAssertTrue(records().isEmpty, "protected since: nothing of it stays in the open")
        queue.use(try XCTUnwrap(SealedArchive.open(folder: place, key: key)))
        try queue.keepPicked(record, originals: [item.key: file])
        XCTAssertTrue(records().isEmpty)
        for case let file as URL in FileManager.default.enumerator(at: place, includingPropertiesForKeys: nil)! {
            guard let data = try? Data(contentsOf: file) else { continue }
            for words in ["секретная подпись", "источник", "оригинал"] { XCTAssertNil(data.range(of: Data(words.utf8))) }
        }
        let kept = queue.picked()
        XCTAssertEqual(kept.count, 1); XCTAssertEqual(kept.first?.record.messages.first?.text, "секретная подпись"); XCTAssertEqual(kept.first?.originals, [:])
        queue.removePicked(record.id)
        XCTAssertTrue(queue.picked().isEmpty)
    }

    func testASourceKeepsTheEditsAndTheChoices() {
        var edit = MediaEdit()
        edit.trim = 1...4; edit.muted = true; edit.quarterTurns = 1
        let source = PickedSource(video: true, asset: "A/L0/001", name: "a.mov", edit: edit, quality: .p1080, cover: 2.5, options: MediaSendOptions(hd: true, asFiles: true))
        XCTAssertEqual(PickedSource(source.data), source)
        XCTAssertEqual(source.options, MediaSendOptions(hd: true, asFiles: true))
        XCTAssertNil(PickedSource(Data("{".utf8)))
    }

    // MARK: Albums

    func testTwoPhotosAndOneVideoAreMadeAtATime() async throws {
        let turns = MakingTurns()
        var photos = 0, videos = 0, most = (0, 0), order: [Int] = []
        await withTaskGroup(of: Void.self) { group in
            for n in 0..<8 {
                let video = n % 4 == 3
                group.addTask { @MainActor in
                    try? await turns.take(video: video) {
                        if video { videos += 1 } else { photos += 1; order.append(n) }
                        most = (max(most.0, photos), max(most.1, videos))
                        try await Task.sleep(nanoseconds: 30_000_000)
                        if video { videos -= 1 } else { photos -= 1 }
                    }
                }
            }
        }
        XCTAssertEqual(most.0, 2); XCTAssertEqual(most.1, 1); XCTAssertEqual(order, order.sorted())
        // One that gave up leaves the line.
        let long = Task { try await turns.take(video: true) { try await Task.sleep(nanoseconds: 200_000_000) } }
        await pause(0.03)
        let left = Task { try await turns.take(video: true) { XCTFail("cancelled") } }
        await pause(0.03); left.cancel()
        var went = false
        try await turns.take(video: true) { went = true }
        XCTAssertTrue(went)
        try await long.value
    }

    func testAnAlbumsItemGoesUpWhileTheRestIsStillBeingMade() async throws {
        let store = await start(Maker())
        var seen: [Double] = []
        store.onUploadProgress = { _, fraction in seen.append(fraction) }
        let (keys, prepared) = try place(store, ["a", "b", "c"], caption: "Альбом", grouped: true)
        // The third is ready first: it goes up, and stays the third.
        store.mediaMade(keys[2], ready(9), using: prepared)
        await wait("up") { self.stand.log.filter { $0 == "media_upload_finish" }.count == 2 }
        XCTAssertEqual(server.count("send_album"), 0); XCTAssertEqual(store.awaitingTurn.first?.album?.map(\.key), keys)
        // The storage has it a moment before the phone reads the answer.
        await wait("its turn is over") { store.uploadsGoing.isEmpty }
        store.mediaMade(keys[0], ready(7), using: prepared); store.mediaMade(keys[1], ready(8), using: prepared)
        await wait("sent") { self.server.count("send_album") == 1 && store.pending.isEmpty }
        let items = try XCTUnwrap(server.log.first { $0.op == "send_album" }?.params["items"] as? [[String: Any]])
        XCTAssertEqual(items.compactMap { $0["client_message_id"] as? String }, keys)
        XCTAssertEqual(items.compactMap { ($0["file"] as? [String: Any])?["size"] as? String }, ["7", "8", "9"], "each under its own key")
        XCTAssertEqual(stand.log.filter { $0 == "media_upload_finish" }.count, 6, "nothing went up twice")
        XCTAssertEqual(seen, seen.sorted(), "the ring never goes back")
        XCTAssertTrue(store.earlyUploads.isEmpty); XCTAssertTrue(store.uploadsGoing.isEmpty); XCTAssertTrue(store.uploadsKept.isEmpty)
    }

    func testAnEarlyUploadOnItsWayIsWaitedForAndNotRepeated() async throws {
        let store = await start(Maker())
        stand.latency = 0.3
        let (keys, prepared) = try place(store, ["a", "b", "c", "d"], grouped: true)
        for key in keys { store.mediaMade(key, ready(6), using: prepared) }
        await wait("sent", 12) { self.server.count("send_album") == 1 && store.pending.isEmpty }
        XCTAssertEqual(stand.log.filter { $0 == "media_upload_finish" }.count, 8)
        XCTAssertEqual(Set(server.log.filter { $0.op == "media_upload_begin" }.compactMap { $0.params["client_request_id"] as? String }).count, 8, "each file under one request")
    }

    func testOneTakenBackStopsItsEarlyUploads() async throws {
        let store = await start(Maker())
        stand.latency = 0.3
        let (keys, prepared) = try place(store, ["a", "b"], grouped: true)
        store.mediaMade(keys[0], ready(), using: prepared)
        await wait("begun") { store.earlyUploads[keys[0]]?.begun == true }
        XCTAssertTrue(store.cancelUpload(keys[0]))
        XCTAssertTrue(store.earlyUploads.isEmpty)
        await wait("its place is free") { store.uploadsGoing.isEmpty }
        XCTAssertEqual(server.count("send_album"), 0)
    }

    /// The app closed with a big early upload on its way: the queue goes on with the same one.
    func testTheQueueTakesTheEarlyUploadOver() throws {
        let entry = folder.appendingPathComponent("entry")
        try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: entry.appendingPathComponent("message.json"))
        let place = FileKeptUpload(folder: entry, slot: "album-0-media")
        var early: EarlyKeptUpload? = EarlyKeptUpload()
        try Data("sealed".utf8).write(to: early!.sealed)
        let record = UploadRecord(request: "r", upload: nil, key: Data([1]), sha256: Data([2]), size: 5, total: 6)
        early?.write(record)
        early?.handOver(to: place)
        XCTAssertEqual(place.read(), record); XCTAssertEqual(try Data(contentsOf: place.sealed), Data("sealed".utf8))
        var named = record; named.upload = "u"
        early?.write(named)
        XCTAssertEqual(place.read(), named)
        early = nil
        XCTAssertEqual(try Data(contentsOf: place.sealed), Data("sealed".utf8), "it outlives the early one")
        // Handed over before anything was encrypted, it comes with the first record.
        let late = EarlyKeptUpload(), other = FileKeptUpload(folder: entry, slot: "album-1-media")
        late.handOver(to: other)
        XCTAssertNil(other.read())
        try Data("later".utf8).write(to: late.sealed); late.write(record)
        XCTAssertEqual(try Data(contentsOf: other.sealed), Data("later".utf8))
    }
}
