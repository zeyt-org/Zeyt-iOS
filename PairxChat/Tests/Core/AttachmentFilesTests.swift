import XCTest
@testable import PairxChatCore

final class AttachmentFilesTests: XCTestCase {
    private var root: URL!
    private var files: AttachmentFiles!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("attachment-files-\(UUID().uuidString)")
        files = AttachmentFiles(root: root)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func download(_ bytes: Int) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("download-\(UUID().uuidString)")
        try Data(repeating: 7, count: bytes).write(to: file)
        return file
    }

    func testKeyIsStableAndHidesTheAddress() {
        let key = AttachmentFiles.key("/chat/media/1e2b8c1a-0000-4000-8000-000000000001")
        XCTAssertEqual(key, AttachmentFiles.key("/chat/media/1e2b8c1a-0000-4000-8000-000000000001"))
        XCTAssertNotEqual(key, AttachmentFiles.key("/chat/media/1e2b8c1a-0000-4000-8000-000000000002"))
        XCTAssertEqual(key.count, 32)
        XCTAssertFalse(key.contains("chat"))
    }

    func testIdentityDropsTheAccountButKeepsThePreview() throws {
        let full = try XCTUnwrap(URL(string: "https://api.zeyt.org/chat/photos/abc?pairx_session=1"))
        let again = try XCTUnwrap(URL(string: "https://api.zeyt.org/chat/photos/abc?pairx_session=2"))
        let preview = try XCTUnwrap(URL(string: "https://api.zeyt.org/chat/photos/abc?pairx_session=1&preview=1"))
        XCTAssertEqual(AttachmentFiles.identity(of: full), "/chat/photos/abc")
        XCTAssertEqual(AttachmentFiles.identity(of: full), AttachmentFiles.identity(of: again), "the account query is not part of what the file is")
        XCTAssertEqual(AttachmentFiles.identity(of: preview), "/chat/photos/abc?preview=1", "a preview is another file than the photo")
    }

    func testSafeNameStaysInsideItsFolder() {
        XCTAssertEqual(AttachmentFiles.safeName("Отчёт.pdf"), "Отчёт.pdf")
        XCTAssertEqual(AttachmentFiles.safeName("../../etc/passwd"), "passwd")
        XCTAssertEqual(AttachmentFiles.safeName(".hidden"), "file")
        XCTAssertEqual(AttachmentFiles.safeName(""), "file")
        XCTAssertEqual(AttachmentFiles.safeName(".."), "file")
    }

    func testStoredFileIsFoundAgainUnderItsNameAndOnlyForItsAccount() throws {
        let stored = try files.store(try download(10), account: "a", kind: .files, key: "k", name: "Plan.pdf")
        XCTAssertEqual(stored.lastPathComponent, "Plan.pdf")
        XCTAssertEqual(files.localFile(account: "a", key: "k")?.standardizedFileURL, stored.standardizedFileURL)
        XCTAssertNil(files.localFile(account: "b", key: "k"), "another account sees nothing of it")
        XCTAssertNil(files.localFile(account: "a", key: "other"))
        // A new download of the same attachment replaces the old copy, even as another kind.
        let again = try files.store(Data(repeating: 1, count: 20), account: "a", kind: .videos, key: "k", name: "Plan v2.pdf")
        XCTAssertEqual(files.localFile(account: "a", key: "k")?.standardizedFileURL, again.standardizedFileURL)
        XCTAssertEqual(files.usage(account: "a")[.files], 0)
        XCTAssertEqual(files.usage(account: "a")[.videos], 20)
    }

    func testUsageCountsEachKind() throws {
        try files.store(Data(repeating: 1, count: 100), account: "a", kind: .photos, key: "p1", name: "1.jpg")
        try files.store(Data(repeating: 1, count: 50), account: "a", kind: .photos, key: "p2", name: "2.jpg")
        try files.store(Data(repeating: 1, count: 30), account: "a", kind: .voice, key: "v", name: "v.m4a")
        let usage = files.usage(account: "a")
        XCTAssertEqual(usage[.photos], 150)
        XCTAssertEqual(usage[.voice], 30)
        XCTAssertEqual(usage[.videos], 0)
        files.erase(account: "a", kind: .photos)
        XCTAssertEqual(files.usage(account: "a")[.photos], 0)
        XCTAssertNotNil(files.localFile(account: "a", key: "v"), "clearing photos leaves voice messages")
    }

    func testTrimRemovesTheFilesOpenedLongestAgoAcrossKinds() throws {
        let old = try files.store(try download(400), account: "a", kind: .photos, key: "old", name: "old.bin")
        let middle = try files.store(try download(400), account: "a", kind: .videos, key: "middle", name: "middle.bin")
        let recent = try files.store(try download(400), account: "a", kind: .files, key: "recent", name: "recent.bin")
        files.touch(old, at: Date(timeIntervalSinceNow: -300))
        files.touch(middle, at: Date(timeIntervalSinceNow: -200))
        files.touch(recent, at: Date(timeIntervalSinceNow: -100))
        // Opening the oldest makes it the newest.
        files.touch(old)
        files.trim(account: "a", limit: 900)
        XCTAssertNil(files.localFile(account: "a", key: "middle"), "the one opened longest ago goes, whatever its kind")
        XCTAssertNotNil(files.localFile(account: "a", key: "old"))
        XCTAssertNotNil(files.localFile(account: "a", key: "recent"))
        files.trim(account: "a", limit: 0)
        XCTAssertNotNil(files.localFile(account: "a", key: "recent"), "no limit keeps everything")
    }

    func testTrimByAgeRemovesOnlyWhatWasNotOpenedSince() throws {
        let stale = try files.store(try download(10), account: "a", kind: .photos, key: "stale", name: "s.jpg")
        let fresh = try files.store(try download(10), account: "a", kind: .voice, key: "fresh", name: "f.m4a")
        files.touch(stale, at: Date(timeIntervalSinceNow: -8 * 86_400))
        files.touch(fresh, at: Date(timeIntervalSinceNow: -2 * 86_400))
        files.trim(account: "a", olderThan: Date(timeIntervalSinceNow: -7 * 86_400))
        XCTAssertNil(files.localFile(account: "a", key: "stale"), "not opened for eight days: gone with a one-week keep")
        XCTAssertNotNil(files.localFile(account: "a", key: "fresh"), "opened two days ago: kept")
    }

    func testTrimsSayWhetherAnythingWent() throws {
        try files.store(try download(10), account: "a", kind: .photos, key: "k", name: "p.jpg")
        XCTAssertEqual(files.trim(account: "a", limit: 0), 0)
        XCTAssertEqual(files.trim(account: "a", limit: 100), 0)
        XCTAssertEqual(files.trim(account: "a", olderThan: Date(timeIntervalSinceNow: -86_400)), 0)
        XCTAssertEqual(files.trim(account: "a", limit: 5), 0, "the only one is the newest")
        let newer = try files.store(try download(10), account: "a", kind: .photos, key: "k2", name: "p2.jpg")
        files.touch(newer, at: Date(timeIntervalSinceNow: 60))
        XCTAssertEqual(files.trim(account: "a", limit: 5), 1)
    }

    /// Downloaded a moment ago to be opened, and by itself more than the limit allows: only the others make room.
    func testTheNewestFileStaysEvenOverTheLimit() throws {
        let old = try files.store(try download(100), account: "a", kind: .photos, key: "old", name: "old.jpg")
        let big = try files.store(try download(2000), account: "a", kind: .videos, key: "big", name: "big.mp4")
        files.touch(old, at: Date(timeIntervalSinceNow: -100))
        files.touch(big, at: Date(timeIntervalSinceNow: -50))
        XCTAssertEqual(files.trim(account: "a", limit: 1000), 1)
        XCTAssertNil(files.localFile(account: "a", key: "old"))
        XCTAssertNotNil(files.localFile(account: "a", key: "big"))
        // Something else is opened: the big one is then the oldest.
        try files.store(try download(100), account: "a", kind: .photos, key: "next", name: "next.jpg")
        XCTAssertEqual(files.trim(account: "a", limit: 1000), 1)
        XCTAssertNil(files.localFile(account: "a", key: "big"))
        XCTAssertNotNil(files.localFile(account: "a", key: "next"))
    }

    func testTidyRemovesTheLayoutWithoutKinds() throws {
        let kept = try files.store(try download(10), account: "a", kind: .files, key: "new", name: "new.pdf")
        // A build before the kinds kept `<account>/<attachment>/<name>`.
        let old = files.folder(account: "a").appendingPathComponent("0123456789abcdef0123456789abcdef", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 10).write(to: old.appendingPathComponent("old.pdf"))
        XCTAssertEqual(files.tidy(account: "a"), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertEqual(files.localFile(account: "a", key: "new")?.standardizedFileURL, kept.standardizedFileURL)
        XCTAssertEqual(files.tidy(account: "a"), 0)
        XCTAssertEqual(files.tidy(account: "nobody"), 0)
    }

    func testEraseRemovesOnlyThatAccount() throws {
        try files.store(try download(5), account: "a", kind: .files, key: "k", name: "a.txt")
        try files.store(try download(5), account: "b", kind: .files, key: "k", name: "b.txt")
        files.erase(account: "a")
        XCTAssertNil(files.localFile(account: "a", key: "k"))
        XCTAssertNotNil(files.localFile(account: "b", key: "k"))
    }

    func testDemoDocumentIsAValidPDF() throws {
        let text = String(decoding: DemoFile.pdf, as: UTF8.self)
        XCTAssertTrue(text.hasPrefix("%PDF-1.4"))
        XCTAssertTrue(text.hasSuffix("%%EOF\n"))
        // The cross-reference table points at each object.
        for number in 1...5 {
            let marker = "\(number) 0 obj"
            let offset = try XCTUnwrap(text.range(of: marker)).lowerBound.utf16Offset(in: text)
            XCTAssertTrue(text.contains(String(format: "%010d 00000 n", offset)), "object \(number) at \(offset)")
        }
    }

    // MARK: Kept by message (the Mac)

    func testWhatWasSentIsFoundByItsMessageWithoutFetching() throws {
        let video = try download(5), poster = try download(3), document = try download(4)
        files.keep(SentMedia(object: "a", preview: false, kind: .videos, name: nil, file: video), account: "1")
        files.keep(SentMedia(object: "a", preview: true, kind: .photos, name: nil, file: poster), account: "1")
        files.keep(SentMedia(object: "b", preview: false, kind: .files, name: "Plan.pdf", file: document), account: "1")
        let kept = try XCTUnwrap(files.localFile(account: "1", key: AttachmentFiles.key(object: "a", preview: false)))
        XCTAssertEqual(try Data(contentsOf: kept).count, 5)
        XCTAssertEqual(kept.pathExtension, "mp4", "a player tells the kind by the name")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.localFile(account: "1", key: AttachmentFiles.key(object: "a", preview: true)))).count, 3)
        XCTAssertEqual(files.localFile(account: "1", key: AttachmentFiles.key(object: "b", preview: false))?.lastPathComponent, "Plan.pdf")
        XCTAssertNil(files.localFile(account: "2", key: AttachmentFiles.key(object: "a", preview: false)), "another account's")
        for file in [video, poster, document] { XCTAssertFalse(FileManager.default.fileExists(atPath: file.path)) }
    }

    func testWhatWasSentIsNotKeptWithoutAnAccountAndGoesWithARefusedMessage() throws {
        let nobody = try download(2)
        XCTAssertNil(files.keep(SentMedia(object: "a", preview: false, kind: .photos, name: nil, file: nobody), account: ""))
        XCTAssertFalse(FileManager.default.fileExists(atPath: nobody.path))
        for (object, preview) in [("a", false), ("a", true), ("b", false)] {
            files.keep(SentMedia(object: object, preview: preview, kind: .photos, name: nil, file: try download(2)), account: "1")
        }
        files.drop(["a"], account: "1")
        XCTAssertNil(files.localFile(account: "1", key: AttachmentFiles.key(object: "a", preview: false)))
        XCTAssertNil(files.localFile(account: "1", key: AttachmentFiles.key(object: "a", preview: true)))
        XCTAssertNotNil(files.localFile(account: "1", key: AttachmentFiles.key(object: "b", preview: false)))
    }
}
