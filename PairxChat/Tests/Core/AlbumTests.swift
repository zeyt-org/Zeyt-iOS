import XCTest
@testable import PairxChatCore

private func key(_ n: Int) -> String { "00000000-0000-4000-8000-" + String(format: "%012d", n) }
private let jpeg = Data(base64Encoded: demoPhotoBase64)!

private func album(_ items: [AlbumItemDraft]) -> PendingMessage {
    var message = PendingMessage(key: items.first?.key ?? key(1), conversation: "123", text: "Подпись", status: .sending)
    message.album = items
    return message
}
private func photo(_ n: Int) -> AlbumItemDraft {
    AlbumItemDraft(key: key(n), photo: PhotoDraft(id: key(100 + n), image: jpeg.base64EncodedString()), width: 4, height: 3)
}
private func video(_ n: Int) -> AlbumItemDraft {
    AlbumItemDraft(key: key(n), media: MediaDraft(id: key(100 + n), kind: .video, name: "пара.mp4", size: 3, bytes: Data([1, 2, 3])))
}

/// Albums (`send_album`): queued whole, checked as the server checks them, sent as one.
final class AlbumTests: XCTestCase {
    func testAnAlbumIsQueuedOnDiskItemByItemAndComesBackWhole() async throws {
        let documents = FileManager.default.temporaryDirectory.appendingPathComponent("album-tests-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: documents) }
        let storage = try FileOutboxStorage(account: "albums", documents: documents)
        let queued = album([photo(1), video(2), photo(3)])
        _ = try await Outbox(storage: storage).put(queued)
        let entry = storage.root.appendingPathComponent(queued.key)
        XCTAssertEqual(try String(contentsOf: entry.appendingPathComponent("album-0.txt"), encoding: .utf8), jpeg.base64EncodedString())
        XCTAssertEqual(try Data(contentsOf: entry.appendingPathComponent("album-1.bin")), Data([1, 2, 3]))
        let manifest = try Data(contentsOf: entry.appendingPathComponent("message.json"))
        XCTAssertLessThan(manifest.count, 2048, "the pictures and videos stay out of the manifest")
        let restored = try await Outbox(storage: storage).load()
        XCTAssertEqual(restored.first?.album, queued.album)
    }

    func testAnAlbumIsTwoToTenPhotosAndVideosUnderItsFirstKey() {
        XCTAssertNoThrow(try OutboxValidation.validate(album([photo(1), video(2)])))
        XCTAssertThrowsError(try OutboxValidation.validate(album([photo(1)])), "one item is no album")
        XCTAssertThrowsError(try OutboxValidation.validate(album((1...11).map(photo))), "eleven are too many")
        var other = album([photo(1), photo(2)]); other.key = key(9)
        XCTAssertThrowsError(try OutboxValidation.validate(other), "the album goes by its first item's key")
        XCTAssertThrowsError(try OutboxValidation.validate(album([photo(1), photo(1)])), "every item has a key of its own")
        var voice = video(2); voice.media?.kind = .voice
        XCTAssertThrowsError(try OutboxValidation.validate(album([photo(1), voice])), "a voice message is no album item")
        var both = photo(2); both.media = video(3).media
        XCTAssertThrowsError(try OutboxValidation.validate(album([photo(1), both])), "one photo or one video per item")
        var attached = album([photo(1), photo(2)]); attached.photo = PhotoDraft(id: key(50), image: jpeg.base64EncodedString())
        XCTAssertThrowsError(try OutboxValidation.validate(attached))
    }

    func testAlbumsAreNamedByWhatTheyHold() {
        XCTAssertEqual(AlbumText.label([photo(1), photo(2), photo(3)]), "3 photos")
        XCTAssertEqual(AlbumText.label([video(1), video(2)]), "2 videos")
        XCTAssertEqual(AlbumText.label([photo(1), video(2)]), "Album")
        var message = Message(id: "1", conversation_id: "2", sender_id: "3", text: "", created_at: 0, photo_id: key(5))
        XCTAssertEqual(listPreview(message), "Photo")
        message.album_id = "1"
        XCTAssertEqual(listPreview(message), "Album")
        message.text = "С пары"
        XCTAssertEqual(listPreview(message), "С пары", "the caption names the album")
    }
}

@MainActor extension DemoStoreTests {
    func testPhotosPickedTogetherGoAsOneAlbumAndLeaveAsOne() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading }, "history")
        let items = [photo(1), video(2), photo(3)]
        // One picked alone is an attachment of its own; the «×» on all but one leaves that one.
        store.attach(album: [items[0]], to: "201")
        XCTAssertNil(store.albums["201"]); XCTAssertNotNil(store.photos["201"])
        store.attach(album: items, to: "201")
        XCTAssertEqual(store.albums["201"]?.count, 3); XCTAssertNil(store.photos["201"])
        XCTAssertEqual(store.attachmentName(for: "201"), "Album")
        store.removeAlbumItem(items[1].key); store.removeAlbumItem(items[2].key)
        XCTAssertNil(store.albums["201"]); XCTAssertEqual(store.photos["201"]?.id, items[0].photo?.id)

        store.attach(album: items, to: "201")
        store.send("С пары", entities: [TextEntity(type: "bold", offset: 0, length: 1)])
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.suffix(3).allSatisfy { $0.album_id != nil } }, "album sent")
        let sent = Array(store.messages.suffix(3))
        XCTAssertEqual(Set(sent.map(\.album_id)).count, 1)
        XCTAssertEqual(sent.map(\.text), ["С пары", "", ""])
        XCTAssertEqual(sent.map(\.client_message_id), items.map(\.key))
        XCTAssertEqual(sent[0].entities?.first?.type, "bold")
        XCTAssertEqual(sent[1].media?.kind, .video)
        XCTAssertEqual(store.demoMedia?.photos[sent[2].photo_id!], jpeg)
        XCTAssertNil(store.albums["201"], "the composer is empty again")
        XCTAssertEqual(store.album(of: sent[1]).map(\.id), sent.map(\.id))

        // Deleted as it came: the whole album.
        store.delete(sent[0].id, forEveryone: true)
        await waitUntil({ !self.store.messages.contains { $0.album_id == sent[0].album_id } }, "album deleted")
    }

    /// The ring's «×»: while the file goes up nothing has been sent, so cancelling it leaves nothing anywhere — not in the
    /// chat, the queue or on the disk, from where the next start would send it.
    func testACancelledUploadIsNeverSent() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading }, "history")
        store.demoMedia?.uploadSeconds = 20
        let before = store.messages.count
        store.attach(media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "a.pdf", size: 3, bytes: Data([1, 2, 3])), to: "201")
        store.send(nil)
        await waitUntil({ self.store.pending.first.map { self.store.canCancelUpload($0.key) } ?? false }, "uploading")
        let key = try XCTUnwrap(store.pending.first?.key)
        XCTAssertTrue(store.cancelUpload(key))
        XCTAssertTrue(store.pending.isEmpty)
        XCTAssertFalse(store.cancelUpload(key), "once is enough")
        try await Task.sleep(nanoseconds: 500_000_000)
        let queued = try await store.outbox.load()
        XCTAssertTrue(queued.isEmpty, "nothing on the disk to send at the next start")
        XCTAssertTrue(store.pending.isEmpty, "it does not come back as a failed message")
        XCTAssertFalse(store.messages.contains { $0.client_message_id == key })
        XCTAssertEqual(store.messages.count, before)
        XCTAssertFalse(store.cancelUpload(ChatIDs.messageKey()), "nothing to cancel")
        // The next one goes as usual.
        store.demoMedia?.uploadSeconds = 0
        store.attach(media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "b.pdf", size: 3, bytes: Data([1, 2, 3])), to: "201")
        store.send(nil)
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.last?.media?.name == "b.pdf" }, "the next one is sent")
    }
}
