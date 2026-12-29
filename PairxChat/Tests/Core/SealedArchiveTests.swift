import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// What a device keeps of its protected chats: opened messages, the queue
/// and the search live in the encrypted archive, and none of their words or bytes are readable in its files.
final class SealedArchiveTests: XCTestCase {
    private var dir: URL!
    private let key = Data(repeating: 0x5a, count: 32)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-archive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func archive(_ key: Data? = nil) throws -> SealedArchive { try XCTUnwrap(SealedArchive.open(folder: dir, key: key ?? self.key)) }

    private func row(_ id: String, chat: String = "7001", entry: String) -> Message {
        var message = Message(id: id, conversation_id: chat, sender_id: "2", text: "", created_at: 1_000, client_message_id: entry)
        message.sealed = SealedBlock(block: "AQID", group_id: "Zw==", ring_version: 1, entry_id: entry)
        return message
    }

    /// Every file under the archive's folder, read whole.
    private func everyByte() -> [Data] {
        let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return files.compactMap { try? Data(contentsOf: $0) }
    }
    private func assertNowhere(_ secret: String, file: StaticString = #filePath, line: UInt = #line) {
        let needle = Data(secret.utf8)
        XCTAssertFalse(everyByte().contains { $0.range(of: needle) != nil }, "«\(secret)» is readable on disk", file: file, line: line)
    }

    func testOpenedMessagesComeBackAndAreFoundByTheirWords() throws {
        let kept = try archive()
        try kept.keep(row("9001", entry: "m1"), content: SealedContent(sentAt: 1, text: "Встречаемся у главного входа"))
        try kept.keep(row("9002", entry: "m2"), content: SealedContent(sentAt: 2, text: "возьму зонт"))
        try kept.keep(row("9101", chat: "7002", entry: "n1"), content: SealedContent(sentAt: 3, text: "вход со двора"))

        let page = kept.page(conversation: "7001")
        XCTAssertEqual(page.map(\.message.id), ["9001", "9002"], "oldest first, as the chat shows them")
        XCTAssertEqual(page.map(\.message.text), ["Встречаемся у главного входа", "возьму зонт"])
        XCTAssertTrue(page.allSatisfy { $0.message.sealedState == .opened && $0.message.sealed != nil })
        XCTAssertEqual(kept.page(conversation: "7001", before: "9002").map(\.message.id), ["9001"])
        // What a block said is given only for that very block: an edit is another one.
        XCTAssertEqual(kept.content(conversation: "7001", id: "9001", entry: "m1", sender: "2")?.text, "Встречаемся у главного входа")
        XCTAssertNil(kept.content(conversation: "7001", id: "9001", entry: "m1-edited", sender: "2"))
        // And only as its sender's: the same message given as another person's is not the one that was kept.
        XCTAssertNil(kept.content(conversation: "7001", id: "9001", entry: "m1", sender: "1"))

        XCTAssertEqual(kept.search("ВХОД").map(\.message.id), ["9101", "9001"])
        XCTAssertEqual(kept.search("вход", conversation: "7001").map(\.message.id), ["9001"])
        XCTAssertEqual(kept.search("глав вх").map(\.message.id), [], "every word is required, only the last may be a beginning")
        XCTAssertEqual(kept.search("главного вх").map(\.message.id), ["9001"])

        // An edit replaces the message and its words; a deleted one is gone with them.
        try kept.keep(row("9001", entry: "m1-edited"), content: SealedContent(sentAt: 4, text: "встречаемся в другом месте"))
        XCTAssertEqual(kept.search("главного").count, 0)
        XCTAssertEqual(kept.count(conversation: "7001"), 2)
        kept.forget(conversation: "7001", ids: ["9002"])
        XCTAssertEqual(kept.search("зонт").count, 0)
        kept.forget(conversation: "7002")
        XCTAssertEqual(kept.count(conversation: "7002"), 0)
        XCTAssertEqual(kept.search("вход").count, 0)

        for secret in ["главного", "зонт", "другом месте", "SQLite format 3"] { assertNowhere(secret) }
    }

    func testAnotherKeyReadsNothingAndStartsOver() throws {
        do {
            let kept = try archive()
            try kept.keep(row("9001", entry: "m1"), content: SealedContent(sentAt: 1, text: "только для этого ключа"))
        }
        // The device's keys were made anew: the old archive is nobody's, the new one is empty and works.
        let other = try archive(Data(repeating: 0x11, count: 32))
        XCTAssertEqual(other.count(conversation: "7001"), 0)
        try other.keep(row("9001", entry: "m1"), content: SealedContent(sentAt: 1, text: "заново"))
        XCTAssertEqual(other.page(conversation: "7001").map(\.message.text), ["заново"])
        XCTAssertNil(SealedArchive.open(folder: dir, key: Data([1, 2, 3])), "a key of another length opens nothing")
    }

    /// Damaged on the disk, the archive does not keep the protected chats shut: it is set aside for a while, and an empty one
    /// goes on in its place. One that cannot be read now is not touched.
    func testADamagedArchiveIsSetAsideAndStartsOver() throws {
        let files = FileManager.default, file = dir.appendingPathComponent("vault.db"), aside = dir.appendingPathComponent("vault-damaged")
        do {
            let kept = try archive()
            try kept.keep(row("9001", entry: "m1"), content: SealedContent(sentAt: 1, text: "до повреждения"))
        }
        let whole = try Data(contentsOf: file)
        XCTAssertGreaterThan(whole.count, 8192)
        try files.removeItem(at: file)
        try files.createDirectory(at: file, withIntermediateDirectories: true)
        XCTAssertNil(SealedArchive.open(folder: dir, key: key), "it cannot be read now")
        XCTAssertFalse(files.fileExists(atPath: aside.path))
        try files.removeItem(at: file)

        let broken = whole.prefix(4096) + Data(repeating: 7, count: whole.count - 4096)
        try broken.write(to: file)
        do {
            let new = try archive()
            XCTAssertEqual(new.count(conversation: "7001"), 0)
            try new.keep(row("9001", entry: "m1"), content: SealedContent(sentAt: 1, text: "заново"))
            var text = PendingMessage(key: ChatIDs.messageKey(), conversation: "7001", text: "после", status: .uncertain)
            text.sealed = true
            try new.queue(text)
        }
        XCTAssertTrue(files.fileExists(atPath: aside.appendingPathComponent("vault.db").path))
        // The next time it is the new one, and the damaged one goes when its days are over.
        try files.setAttributes([.modificationDate: Date().addingTimeInterval(-SealedArchive.damagedKept - 60)], ofItemAtPath: aside.path)
        let again = try archive()
        XCTAssertEqual(again.page(conversation: "7001").map(\.message.text), ["заново"])
        XCTAssertEqual(try again.queued().map(\.text), ["после"])
        XCTAssertFalse(files.fileExists(atPath: aside.path))
    }

    func testTheQueueKeepsWordsAndAttachmentsEncrypted() throws {
        let kept = try archive()
        let storage = SealedOutboxStorage(plain: MemoryOutboxStorage())
        var text = PendingMessage(key: ChatIDs.messageKey(), conversation: "7001", text: "неотправленный секрет", status: .uncertain)
        text.sealed = true
        // Until the device's keys are here a protected chat's message is not written anywhere.
        XCTAssertThrowsError(try storage.write(text))
        XCTAssertEqual(try storage.list().count, 0)
        storage.use(kept)

        var photo = PendingMessage(key: ChatIDs.messageKey(), conversation: "7001", text: "", status: .uncertain,
                                   photo: PhotoDraft(id: ChatIDs.messageKey(), image: Data("фотография как она есть".utf8).base64EncodedString()))
        photo.sealed = true
        let voiceBytes = Data("голосовое как оно есть, байт в байт".utf8)
        var voice = PendingMessage(key: ChatIDs.messageKey(), conversation: "7001", text: "", status: .uncertain,
                                   media: MediaDraft(id: ChatIDs.messageKey(), kind: .voice, name: "voice.m4a", size: Int64(voiceBytes.count), bytes: voiceBytes))
        voice.sealed = true
        // A big file is never read into memory: it goes from the picker's place, and comes back as a file.
        try FileManager.default.createDirectory(at: MediaDraft.drafts, withIntermediateDirectories: true)
        let picked = MediaDraft.drafts.appendingPathComponent("picked-\(UUID().uuidString).mov")
        let videoBytes = Data("видео как оно есть ".utf8) + Data(repeating: 0x42, count: 200_000)
        try videoBytes.write(to: picked)
        var video = PendingMessage(key: ChatIDs.messageKey(), conversation: "7001", text: "подпись к видео", status: .uncertain,
                                   media: MediaDraft(id: ChatIDs.messageKey(), kind: .video, name: "clip.mov", size: Int64(videoBytes.count), bytes: Data(), file: picked))
        video.sealed = true
        let open = PendingMessage(key: ChatIDs.messageKey(), conversation: "7002", text: "в открытый чат", status: .uncertain)

        for item in [text, photo, voice, video, open] { try storage.write(item) }
        let working = try XCTUnwrap(storage.stored(video).media?.file)
        XCTAssertEqual(try Data(contentsOf: working), videoBytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: picked.path), "the picker's copy does not stay behind")

        // The queue comes back whole, in the order it was written — also when the system has cleared temporary files.
        try FileManager.default.removeItem(at: working)
        let restored = try SealedOutboxStorage(plain: MemoryOutboxStorage()).list()
        XCTAssertEqual(restored.count, 0, "a queue without the archive knows nothing of protected chats")
        let again = SealedOutboxStorage(plain: MemoryOutboxStorage()); again.use(try archive())
        let items = try again.list()
        XCTAssertEqual(items.map(\.key), [text, photo, voice, video].map(\.key))
        XCTAssertEqual(items[0].text, "неотправленный секрет")
        XCTAssertEqual(items[1].photo?.image, photo.photo?.image)
        XCTAssertEqual(items[2].media?.bytes, voiceBytes)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(items[3].media?.file)), videoBytes)
        XCTAssertEqual(try again.keys().count, 4)
        for item in items { try OutboxValidation.validate(item) }

        // On disk: no words, no names, no bytes of any attachment.
        for secret in ["неотправленный", "подпись к видео", "clip.mov", "голосовое как оно есть", "видео как оно есть",
                       Data("фотография как она есть".utf8).base64EncodedString()] { assertNowhere(secret) }

        // Sent or given up: nothing of it stays.
        for item in items { try again.remove(key: item.key) }
        XCTAssertEqual(try again.list().count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: working.path))
        let left = (try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("vault-queue").path)) ?? []
        XCTAssertEqual(left, [])
    }
}
