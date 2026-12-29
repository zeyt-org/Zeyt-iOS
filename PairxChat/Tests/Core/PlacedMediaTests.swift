import XCTest
@testable import PairxChatCore

private func key(_ n: Int) -> String { "00000000-0000-4000-8000-" + String(format: "%012d", n) }
private let jpeg = Data(base64Encoded: demoPhotoBase64)!

/// A send is seen in its chat at the tap, while its photos and videos are still being made ready (ChatStore+Placed.swift).
@MainActor final class PlacedMediaTests: XCTestCase {
    private var store: ChatStore!

    override func setUp() async throws {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false, group: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
        await waitUntil({ self.store.connected && !self.store.conversations.isEmpty }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading }, "history")
    }
    override func tearDown() { store?.teardown(); store = nil }

    private func waitUntil(_ condition: @escaping () -> Bool, _ what: String) async {
        let deadline = Date().addingTimeInterval(4)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }
    private func shown(_ n: Int, size: Int64 = 3_000_000) -> AlbumItemDraft {
        AlbumItemDraft(key: key(n), media: MediaDraft(id: key(100 + n), kind: .video, name: "video.mp4", size: size, metadata: AttachmentMetadata(width: 720, height: 1280, duration: 9), bytes: Data()),
                       width: 720, height: 1280, poster: jpeg)
    }
    private func made(_ n: Int) -> AlbumItemDraft {
        AlbumItemDraft(key: key(900 + n), media: MediaDraft(id: key(800 + n), kind: .video, name: "video.mp4", size: 5, metadata: AttachmentMetadata(width: 720, height: 1280, duration: 9), bytes: Data([1, 2, 3, 4, 5])),
                       width: 720, height: 1280, poster: jpeg)
    }
    private func take(_ count: Int, grouped: Bool, caption: String) throws -> PreparedSend {
        try XCTUnwrap(store.prepareSend(items: (0..<count).map { _ in SendItem(.video) }, grouped: grouped, caption: caption))
    }

    func testAVideoIsSeenAtTheTapAndATextWrittenLaterStaysBehindIt() async throws {
        store.reply = store.messages.last
        let answered = store.reply?.id
        let prepared = try take(1, grouped: false, caption: "Смотри")
        XCTAssertTrue(store.placeMedia([shown(1)], caption: " Смотри ", grouped: false, using: prepared))
        let item = try XCTUnwrap(store.awaitingTurn.first)
        XCTAssertEqual(item.key, key(1)); XCTAssertEqual(item.text, "Смотри"); XCTAssertEqual(item.reply_to_id, answered)
        XCTAssertEqual(item.media?.id, key(101)); XCTAssertEqual(item.media?.size, 3_000_000); XCTAssertEqual(item.media?.metadata?.duration, 9)
        XCTAssertEqual(item.media?.poster, jpeg)
        XCTAssertTrue(store.canCancelUpload(key(1)))
        XCTAssertTrue(store.send("Потом"))
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertFalse(store.messages.contains { $0.text == "Потом" }, "it waits for the video sent before it")
        XCTAssertTrue(store.mediaMade(key(1), made(1), using: prepared))
        XCTAssertEqual(store.awaitingTurn.first?.media?.id, key(101), "the picture shown stays")
        await waitUntil({ self.store.pending.isEmpty && self.store.awaitingTurn.isEmpty && self.store.messages.last?.text == "Потом" }, "both sent")
        XCTAssertEqual(store.messages.suffix(2).map(\.text), ["Смотри", "Потом"])
        XCTAssertEqual(store.messages.suffix(2).first?.client_message_id, key(1))
        XCTAssertTrue(store.reserved.isEmpty); XCTAssertTrue(store.preparing.isEmpty)
    }

    func testTheDemonstrationKeepsTheShapeAndThePictureOfAVideoSent() async throws {
        let prepared = try take(1, grouped: false, caption: "")
        XCTAssertTrue(store.placeMedia([shown(3)], caption: "", grouped: false, using: prepared))
        XCTAssertTrue(store.mediaMade(key(3), made(3), using: prepared))
        await waitUntil({ self.store.messages.last?.client_message_id == key(3) }, "sent")
        let media = try XCTUnwrap(store.messages.last?.media)
        XCTAssertEqual(media.metadata?.width, 720); XCTAssertEqual(media.metadata?.height, 1280)
        XCTAssertEqual(store.demoMedia?.media[media.id]?.poster, jpeg)
    }

    func testTheRingNeverGoesBackWhenTheUploadBegins() async throws {
        var seen: [Double] = []
        store.onUploadProgress = { _, fraction in seen.append(fraction) }
        store.demoMedia?.uploadSeconds = 0.2
        let prepared = try take(1, grouped: false, caption: "")
        XCTAssertTrue(store.placeMedia([shown(2)], caption: "", grouped: false, using: prepared))
        for step in 1...10 { store.mediaProgress(key(2), Double(step) / 10) }
        XCTAssertEqual(seen.last ?? 0, ChatStore.preparingShare, accuracy: 0.001)
        store.mediaMade(key(2), made(2), using: prepared)
        await waitUntil({ self.store.pending.isEmpty && self.store.awaitingTurn.isEmpty }, "sent")
        XCTAssertEqual(seen, seen.sorted(), "never back")
        XCTAssertEqual(seen.last ?? 0, 1, accuracy: 0.001)
    }

    func testCancellingStopsTheWorkAndSendsNothing() async throws {
        let before = store.messages.count
        let prepared = try take(1, grouped: false, caption: "Подпись")
        XCTAssertTrue(store.placeMedia([shown(3)], caption: "Подпись", grouped: false, using: prepared))
        var stopped = false
        store.whilePreparing(key(3)) { stopped = true }
        XCTAssertTrue(store.cancelUpload(key(3)))
        XCTAssertTrue(stopped); XCTAssertTrue(store.awaitingTurn.isEmpty)
        XCTAssertFalse(store.mediaMade(key(3), made(3), using: prepared), "nobody waits for it any more")
        await waitUntil({ self.store.reserved.isEmpty }, "its place is free")
        XCTAssertEqual(store.messages.count, before)
    }

    func testAFailureTakesTheMessageAwayAndGivesTheCaptionAndTheReplyBack() async throws {
        store.reply = store.messages.last
        let answered = store.reply?.id
        let prepared = try take(1, grouped: false, caption: "Подпись")
        XCTAssertNil(store.reply)
        XCTAssertTrue(store.placeMedia([shown(4)], caption: "Подпись", grouped: false, using: prepared))
        store.mediaNotMade(key(4), "Не вышло", using: prepared)
        XCTAssertTrue(store.awaitingTurn.isEmpty)
        XCTAssertEqual(store.error, "Не вышло")
        XCTAssertEqual(store.drafts["201"], "Подпись")
        XCTAssertEqual(store.reply?.id, answered)
    }

    func testAnAlbumIsOneMessageAndLosesOnlyWhatFailed() async throws {
        let prepared = try take(3, grouped: true, caption: "Альбом")
        XCTAssertTrue(store.placeMedia([shown(5), shown(6), shown(7)], caption: "Альбом", grouped: true, using: prepared))
        XCTAssertEqual(store.awaitingTurn.count, 1); XCTAssertEqual(store.awaitingTurn.first?.album?.count, 3)
        store.mediaNotMade(key(5), "Не вышло", using: prepared)
        XCTAssertEqual(store.awaitingTurn.first?.key, key(6), "a message goes by its first item")
        store.mediaMade(key(6), made(6), using: prepared)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(store.awaitingTurn.count, 1, "the last is still being made ready")
        store.mediaMade(key(7), made(7), using: prepared)
        await waitUntil({ self.store.awaitingTurn.isEmpty && self.store.pending.isEmpty }, "sent")
        XCTAssertEqual(store.messages.suffix(2).map(\.client_message_id), [key(6), key(7)])
        XCTAssertEqual(store.messages.suffix(2).map(\.text), ["Альбом", ""])
        XCTAssertNotNil(store.messages.last?.album_id)
    }

    func testTheCaptionGoesOnWithTheNextWhenTheFirstOfSeveralFails() async throws {
        let prepared = try take(2, grouped: false, caption: "Подпись")
        XCTAssertTrue(store.placeMedia([shown(8), shown(9)], caption: "Подпись", grouped: false, using: prepared))
        store.mediaNotMade(key(8), "Не вышло", using: prepared)
        store.mediaMade(key(9), made(9), using: prepared)
        await waitUntil({ self.store.awaitingTurn.isEmpty && self.store.pending.isEmpty }, "sent")
        XCTAssertEqual(store.messages.last?.client_message_id, key(9)); XCTAssertEqual(store.messages.last?.text, "Подпись")
        XCTAssertEqual(store.drafts["201"] ?? "", "")
    }

    /// It takes one of the places for files and none of those for texts.
    func testWhatIsBeingMadeReadyTakesAPlaceOnlyAmongFiles() async throws {
        let prepared = try take(1, grouped: false, caption: "")
        XCTAssertTrue(store.placeMedia([shown(14)], caption: "", grouped: false, using: prepared))
        XCTAssertEqual(store.placesTaken, 1)
        XCTAssertTrue(store.hasRoomForFiles(OutboxLimits.items - 1)); XCTAssertFalse(store.hasRoomForFiles(OutboxLimits.items))
        XCTAssertTrue(store.hasRoomForWords(OutboxLimits.texts))
        let texts = (1...OutboxLimits.items + 3).map { "Текст \($0)" }
        for (n, text) in texts.enumerated() {
            XCTAssertTrue(store.send(text), text)
            await waitUntil({ self.store.pending.count == n + 1 }, "queued")
        }
        XCTAssertEqual(store.placesTaken, 1, "the texts took none of the files' places")
        // In another chat nothing waits for it at all.
        store.open(id: "202")
        await waitUntil({ self.store.selected?.id == "202" && !self.store.loading }, "another chat")
        XCTAssertTrue(store.send("Туда"))
        await waitUntil({ self.store.messages.last?.text == "Туда" }, "sent there")
        XCTAssertTrue(store.isPreparing(key(14)))
        store.open(id: "201")
        await waitUntil({ self.store.selected?.id == "201" && !self.store.loading }, "back")
        XCTAssertTrue(store.mediaMade(key(14), made(14), using: prepared))
        await waitUntil({ self.store.awaitingTurn.isEmpty && self.store.pending.isEmpty && self.store.messages.last?.text == texts.last }, "all sent")
        let mine = store.messages.filter { $0.client_message_id == key(14) || texts.contains($0.text) }
        XCTAssertEqual(mine.first?.client_message_id, key(14)); XCTAssertEqual(mine.dropFirst().map(\.text), texts)
        XCTAssertEqual(store.placesTaken, 0)
    }

    func testAFullQueueOfFilesHoldsTheVideoAndNotTheTextsAfterIt() async throws {
        let prepared = try take(1, grouped: false, caption: "")
        XCTAssertTrue(store.placeMedia([shown(10)], caption: "", grouped: false, using: prepared))
        XCTAssertTrue(store.send("Текст"))
        // Other files took every place all the same: the text goes on without the video, and the video once there is room.
        for n in 0..<OutboxLimits.items {
            store.pending.append(PendingMessage(key: key(50 + n), conversation: "202", text: "", status: .failed, media: made(50 + n).media))
        }
        XCTAssertTrue(store.mediaMade(key(10), made(10), using: prepared))
        await waitUntil({ self.store.messages.last?.text == "Текст" }, "the text went")
        XCTAssertEqual(store.awaitingTurn.map(\.key), [key(10)])
        store.removePending(key(50))
        await waitUntil({ self.store.awaitingTurn.isEmpty && self.store.messages.last?.client_message_id == key(10) }, "the video went")
    }

    func testLeavingTheChatKeepsTheSendAndLeavingTheAccountStopsIt() async throws {
        let prepared = try take(1, grouped: false, caption: "Туда")
        XCTAssertTrue(store.placeMedia([shown(11)], caption: "Туда", grouped: false, using: prepared))
        store.open(id: "202")
        await waitUntil({ !self.store.loading }, "another chat")
        XCTAssertTrue(store.mediaMade(key(11), made(11), using: prepared))
        await waitUntil({ self.store.awaitingTurn.isEmpty && self.store.pending.isEmpty }, "sent")
        XCTAssertFalse(store.messages.contains { $0.client_message_id == key(11) })
        store.open(id: "201")
        await waitUntil({ self.store.messages.contains { $0.client_message_id == key(11) } }, "it is in its own chat")

        let second = try take(1, grouped: false, caption: "")
        XCTAssertTrue(store.placeMedia([shown(12)], caption: "", grouped: false, using: second))
        var stopped = false
        store.whilePreparing(key(12)) { stopped = true }
        store.teardown()
        XCTAssertTrue(stopped); XCTAssertTrue(store.awaitingTurn.isEmpty)
        XCTAssertFalse(store.mediaMade(key(12), made(12), using: second))
    }

    func testSlowModeCountsWhatIsBeingMadeReady() async throws {
        let index = try XCTUnwrap(store.conversations.firstIndex { $0.isGroup })
        store.conversations[index].role = "member"; store.conversations[index].slow_mode = 60; store.conversations[index].slow_mode_until = nil
        let group = store.conversations[index]
        store.open(id: group.id)
        await waitUntil({ self.store.selected?.id == group.id && !self.store.loading }, "the group")
        guard let at = store.conversations.firstIndex(where: { $0.id == group.id }) else { return XCTFail("gone") }
        store.conversations[at].role = "member"; store.conversations[at].slow_mode = 60; store.conversations[at].slow_mode_until = nil
        let prepared = try take(1, grouped: false, caption: "")
        XCTAssertTrue(store.placeMedia([shown(13)], caption: "", grouped: false, using: prepared))
        XCTAssertFalse(store.send("Ещё"))
        XCTAssertFalse(store.error.isEmpty)
        store.cancelUpload(key(13))
        XCTAssertTrue(store.send("Ещё"), "taken back, it holds nobody")
    }
}
