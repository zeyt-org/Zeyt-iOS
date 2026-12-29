import XCTest
@testable import PairxChatCore

private func item(_ n: Int) -> PendingMessage {
    PendingMessage(key: "00000000-0000-4000-8000-" + String(format: "%012d", n), conversation: "123", text: "Сообщение", reply_to_id: "456", status: .sending)
}

final class OutboxTests: XCTestCase {
    func testRestartRestoresExactIDsReplyAndBinaryBytesNoImplicitSending() async throws {
        let disk = MemoryOutboxStorage()
        var original = item(1)
        original.media = MediaDraft(id: item(2).key, kind: .file, name: "file.bin", size: 3, bytes: Data([0, 127, 255]))
        _ = try await Outbox(storage: disk).put(original)
        let restored = try await Outbox(storage: disk).load()
        XCTAssertEqual(restored[0].status, .uncertain)
        XCTAssertEqual(restored[0].key, original.key)
        XCTAssertEqual(restored[0].reply_to_id, original.reply_to_id)
        XCTAssertEqual(restored[0].media, original.media)
    }
    func testImmutablePayloadWinsOnRepeatedKeyConfirmedRemovalSurvivesRestart() async throws {
        let disk = MemoryOutboxStorage(), queue = Outbox(storage: disk)
        _ = try await queue.put(item(1))
        var changed = item(1); changed.text = "changed"
        let retry = try await queue.put(changed)
        XCTAssertEqual(retry.text, "Сообщение")
        try await queue.remove(key: item(1).key); try await queue.remove(key: item(1).key)
        let after = try await Outbox(storage: disk).load()
        XCTAssertEqual(after, [])
    }
    func testParallelWritersShareAnAccountLimitDifferentAccountsStayIsolated() async throws {
        let disk = MemoryOutboxStorage()
        let a = Outbox(storage: disk), b = Outbox(storage: disk)
        var fulfilled = 0
        for i in 0..<6 {
            var file = item(i + 1)
            file.media = MediaDraft(id: item(i + 101).key, kind: .file, name: "f.bin", size: 3, bytes: Data([1, 2, 3]))
            if (try? await (i % 2 == 1 ? a : b).put(file)) != nil { fulfilled += 1 }
        }
        XCTAssertEqual(fulfilled, 5)
        let loaded = try await a.load(); XCTAssertEqual(loaded.count, 5)
        // Texts have a limit of their own, kept over both writers as well.
        var texts = 0
        for i in 0...OutboxLimits.texts { if (try? await (i % 2 == 1 ? a : b).put(item(i + 201))) != nil { texts += 1 } }
        XCTAssertEqual(texts, OutboxLimits.texts)
        let other = try await Outbox(storage: MemoryOutboxStorage()).load(); XCTAssertEqual(other.count, 0)
    }
    final class FailingOnce: OutboxStorage {
        let inner = MemoryOutboxStorage(); var fails = true
        func list() throws -> [PendingMessage] { try inner.list() }
        func write(_ item: PendingMessage) throws { if fails { throw ChatError.transport("disk full") }; try inner.write(item) }
        func remove(key: String) throws { try inner.remove(key: key) }
    }
    func testStorageFailureIsPropagatedBeforeCallerCanSubmitLaterAttemptsRecover() async throws {
        let disk = FailingOnce(), queue = Outbox(storage: disk)
        var sent = false
        do { _ = try await queue.put(item(1)); sent = true; XCTFail() } catch { XCTAssertEqual((error as? ChatError)?.message, "disk full") }
        let empty = try await queue.load(); XCTAssertFalse(sent); XCTAssertEqual(empty, [])
        disk.fails = false; _ = try await queue.put(item(1)); let one = try await queue.load(); XCTAssertEqual(one.count, 1)
    }
    /// What can never be sent does not hold back the rest; it is said, not passed over (on the disk it is set aside:
    /// QueueAndConnectionTests).
    func testMalformedRestoredAttachmentsAreReportedNeverSilentlyDiscarded() async throws {
        let disk = MemoryOutboxStorage()
        var bad = item(1); bad.media = MediaDraft(id: item(2).key, kind: .file, name: "bad", size: 10, bytes: Data([1]))
        try disk.write(bad); try disk.write(item(3))
        let queue = Outbox(storage: disk)
        let items = try await queue.load(), said = await queue.takeDamaged()
        XCTAssertEqual(items.map(\.key), [item(3).key]); XCTAssertTrue(said)
    }
    func testValidationMatchesTheTypeScriptRules() {
        var long = item(1); long.text = String(repeating: "я", count: 4001)
        XCTAssertThrowsError(try OutboxValidation.validate(long))
        var emoji = item(1); emoji.text = String(repeating: "👍", count: 4000)
        XCTAssertNoThrow(try OutboxValidation.validate(emoji), "code points, not UTF-16 units")
        var both = item(1); both.photo = PhotoDraft(id: item(2).key, image: "/9j/"); both.media = MediaDraft(id: item(3).key, kind: .file, name: "a", size: 1, bytes: Data([1]))
        XCTAssertThrowsError(try OutboxValidation.validate(both))
        var voice = item(1); voice.media = MediaDraft(id: item(2).key, kind: .voice, name: "v.m4a", size: 2_097_153, bytes: Data(count: 2_097_153))
        XCTAssertThrowsError(try OutboxValidation.validate(voice))
        var photo = item(1); photo.photo = PhotoDraft(id: item(2).key, image: "not base64!")
        XCTAssertThrowsError(try OutboxValidation.validate(photo))
    }
}

final class FileOutboxStorageTests: XCTestCase {
    var documents: URL!
    override func setUpWithError() throws {
        documents = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: documents) }

    func testAccountDirectoryMatchesEncodeURIComponent() throws {
        XCTAssertEqual(JSEncoding.encodeURIComponent("pulse:123"), "pulse%3A123")
        XCTAssertEqual(JSEncoding.encodeURIComponent("acc/1 ö!*'()"), "acc%2F1%20%C3%B6!*'()")
        let storage = try FileOutboxStorage(account: "pulse:123", documents: documents)
        XCTAssertEqual(storage.root.lastPathComponent, "account-pulse%3A123")
        XCTAssertEqual(storage.root.deletingLastPathComponent().lastPathComponent, "chat-outbox-v1")
        XCTAssertThrowsError(try FileOutboxStorage(account: "", documents: documents))
    }
    /// A file bigger than the chat's own uploads (for the media storage) goes through the queue on disk: the picker's
    /// draft is moved in, not copied or read, and comes back as the queue's media.bin.
    func testABigFileStaysOnDiskThroughTheQueue() async throws {
        let storage = try FileOutboxStorage(account: "pulse:123", documents: documents)
        try FileManager.default.createDirectory(at: MediaDraft.drafts, withIntermediateDirectories: true)
        let picked = MediaDraft.drafts.appendingPathComponent(UUID().uuidString + ".mov")
        let size = OutboxLimits.mediaBytes + 4096
        XCTAssertTrue(FileManager.default.createFile(atPath: picked.path, contents: Data(count: size)))
        let key = "deadbeef-0000-4000-8000-0000000000b1"
        var item = PendingMessage(key: key, conversation: "123", text: "", status: .sending)
        item.media = MediaDraft(id: "deadbeef-0000-4000-8000-0000000000b2", kind: .video, name: "пара.mov", size: Int64(size), bytes: Data(), file: picked)
        let outbox = Outbox(storage: storage)
        let saved = try await outbox.put(item)
        XCTAssertFalse(FileManager.default.fileExists(atPath: picked.path), "moved, not copied")
        let kept = storage.root.appendingPathComponent(key).appendingPathComponent("media.bin")
        XCTAssertEqual(saved.media?.file?.standardizedFileURL, kept.standardizedFileURL)
        XCTAssertEqual(saved.media?.byteCount, Int64(size))
        let restored = try await outbox.load()
        XCTAssertEqual(restored.first?.media?.file?.standardizedFileURL, kept.standardizedFileURL)
        XCTAssertEqual(restored.first?.media?.bytes.isEmpty, true, "never read into memory")
        // A big file must say its size truly, and only a file may be big.
        var lying = item; lying.media?.file = kept; lying.media?.size = 5
        XCTAssertThrowsError(try OutboxValidation.validate(lying))
        var inMemory = item; inMemory.media?.file = nil; inMemory.media?.bytes = Data(count: size)
        XCTAssertThrowsError(try OutboxValidation.validate(inMemory), "10 MiB in memory at most")
    }
    func testReadsEntriesWrittenByTheTypeScriptLayerAndWritesTheSameLayout() throws {
        let storage = try FileOutboxStorage(account: "pulse:123", documents: documents)
        let key = "deadbeef-0000-4000-8000-000000000001"
        let entry = storage.root.appendingPathComponent(key)
        try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)
        let manifest = #"{"key":"\#(key)","conversation":"123","text":"hi","status":"sending","queued_at":1700000000000,"photo":{"id":"deadbeef-0000-4000-8000-000000000002"},"conversation_name":"Алина"}"#
        try Data(manifest.utf8).write(to: entry.appendingPathComponent("message.json"))
        try Data("/9j/AQ==".utf8).write(to: entry.appendingPathComponent("photo.txt"))
        try FileManager.default.createDirectory(at: storage.root.appendingPathComponent(".staging-" + key), withIntermediateDirectories: true)
        let items = try storage.list()
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].photo, PhotoDraft(id: "deadbeef-0000-4000-8000-000000000002", image: "/9j/AQ=="))
        XCTAssertEqual(items[0].queued_at, 1_700_000_000_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.root.appendingPathComponent(".staging-" + key).path), "leftover staging is removed")

        var media = item(2)
        media.media = MediaDraft(id: item(3).key, kind: .file, name: "notes.pdf", size: 3, bytes: Data([1, 2, 3]))
        try storage.write(media)
        let written = storage.root.appendingPathComponent(media.key)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: written.appendingPathComponent("message.json"))) as? [String: Any]
        XCTAssertNil((json?["media"] as? [String: Any])?["bytes"], "bytes live in media.bin")
        XCTAssertEqual(try Data(contentsOf: written.appendingPathComponent("media.bin")), Data([1, 2, 3]))
        XCTAssertThrowsError(try storage.write(media), "never replaces an existing entry")
        XCTAssertEqual(try storage.list().count, 2)
        try storage.remove(key: media.key)
        XCTAssertEqual(try storage.list().map(\.key), [key])
    }
    func testKeysListPublishedEntriesWithoutReadingThemAndCountTheQueue() async throws {
        let storage = try FileOutboxStorage(account: "keys", documents: documents)
        for n in 1...5 {
            var queued = item(n)
            queued.media = MediaDraft(id: item(n + 10).key, kind: .file, name: "f.bin", size: 3, bytes: Data([1, 2, 3]))
            try storage.write(queued)
        }
        // A staging leftover and a stray file are not entries.
        try FileManager.default.createDirectory(at: storage.root.appendingPathComponent(".staging-" + item(9).key), withIntermediateDirectories: true)
        try Data().write(to: storage.root.appendingPathComponent("notes.txt"))
        // An attachment that list() would refuse does not stop the count.
        try Data().write(to: storage.root.appendingPathComponent(item(1).key).appendingPathComponent("media.bin"))
        XCTAssertEqual(try storage.keys(), (1...5).map { item($0).key })
        var sixth = item(6)
        sixth.media = MediaDraft(id: item(16).key, kind: .file, name: "f.bin", size: 3, bytes: Data([1, 2, 3]))
        do { _ = try await Outbox(storage: storage).put(sixth); XCTFail() } catch {
            XCTAssertEqual((error as? ChatError)?.message, "There are already five messages in the queue. Send or remove one of them.")
        }
        // Words alone have a bound of their own.
        let words = try await Outbox(storage: storage).put(item(7))
        XCTAssertEqual(words.key, item(7).key)
    }
    /// A reply from a notification comes to a queue nobody has read: it counts what is on the disk.
    func testAQueueNotReadCountsWhatIsThere() async throws {
        let writer = Outbox(storage: try FileOutboxStorage(account: "bound", documents: documents))
        for n in 1...OutboxLimits.texts { _ = try await writer.put(item(n)) }
        let storage = try FileOutboxStorage(account: "bound", documents: documents)
        XCTAssertEqual(try storage.kind(key: item(1).key), .words)
        do { _ = try await Outbox(storage: storage).put(item(900)); XCTFail("one too many") } catch { XCTAssertEqual((error as? ChatError)?.reason, Outbox.full) }
        // A voice message has its own places.
        var voice = item(901)
        voice.media = MediaDraft(id: item(902).key, kind: .voice, name: "v.m4a", size: 1, bytes: Data([1]))
        _ = try await Outbox(storage: storage).put(voice)
        XCTAssertEqual(try storage.kind(key: voice.key), .recording)
    }
    func testCorruptManifestIsReported() throws {
        let storage = try FileOutboxStorage(account: "a", documents: documents)
        let key = "deadbeef-0000-4000-8000-000000000001"
        let entry = storage.root.appendingPathComponent(key)
        try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)
        try Data(#"{"key":"other","conversation":"1","text":"","status":"sending"}"#.utf8).write(to: entry.appendingPathComponent("message.json"))
        XCTAssertEqual(try storage.list(), [])
        XCTAssertEqual(storage.takeDamaged(), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: entry.path))
    }
}
