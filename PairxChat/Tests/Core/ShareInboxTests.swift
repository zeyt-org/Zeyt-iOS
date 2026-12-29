import XCTest
@testable import PairxChatCore

/// «Поделиться» from another app: what the Share Extension leaves in the App Group and the app takes, as Android's SharePlan.
final class ShareInboxTests: XCTestCase {
    private var base: URL!
    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("share-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    func testWordsAndSummaryAreAndroids() {
        XCTAssertEqual(ShareInbox.words("https://pairx.org", subject: "Pairx"), "Pairx\nhttps://pairx.org", "a page's title before its link")
        XCTAssertEqual(ShareInbox.words("Pairx — мессенджер", subject: "Pairx"), "Pairx — мессенджер", "the title already in the text")
        XCTAssertEqual(ShareInbox.words(nil, subject: " Тема "), "Тема")
        XCTAssertEqual(ShareInbox.words(String(repeating: "я", count: 4100), subject: nil).count, ShareInbox.textCodePoints)
        XCTAssertEqual(ShareInbox.summary(text: "https://pairx.org", kinds: []), "Link")
        XCTAssertEqual(ShareInbox.summary(text: "привет", kinds: []), "Text")
        XCTAssertEqual(ShareInbox.summary(text: "", kinds: [.photo]), "Photo")
        XCTAssertEqual(ShareInbox.summary(text: "", kinds: [.photo, .photo, .photo]), "3 photos")
        XCTAssertEqual(ShareInbox.summary(text: "", kinds: [.file, .file]), "2 files")
        XCTAssertEqual(ShareInbox.summary(text: "", kinds: [.photo, .video]), "2 attachments")
    }

    func testAShareWaitsForItsAccountOnly() throws {
        ShareInbox.saveChats(account: "acc-1", chats: [SharedChat(id: "1", name: "Избранное", saved: true, group: false, media: true, archived: false, subtitle: nil)], base: base)
        XCTAssertEqual(ShareInbox.chats(base: base)?.account, "acc-1")

        let (id, folder) = try XCTUnwrap(ShareInbox.begin(base: base))
        try Data([1, 2, 3]).write(to: folder.appendingPathComponent("0.bin"))
        XCTAssertTrue(ShareInbox.pending(account: "acc-1", base: base).isEmpty, "not finished until its manifest is written")
        let item = ShareEntry.Item(key: UUID().uuidString.lowercased(), kind: .file, name: "отчёт.pdf", file: "0.bin")
        let entry = ShareEntry(id: id, account: "acc-1", conversation: "42", text: "Смотрите", textKey: UUID().uuidString.lowercased(), items: [item], created: Date().timeIntervalSince1970)
        try ShareInbox.commit(entry, base: base)

        XCTAssertEqual(ShareInbox.pending(account: "acc-1", base: base), [entry])
        XCTAssertEqual(ShareInbox.data(item, of: entry, base: base), Data([1, 2, 3]))
        var outside = item; outside.file = "../chats.json"
        XCTAssertNil(ShareInbox.data(outside, of: entry, base: base), "a file only inside its share")

        XCTAssertTrue(ShareInbox.pending(account: "acc-2", base: base).isEmpty)
        XCTAssertTrue(ShareInbox.pending(account: "acc-1", base: base).isEmpty, "another account's share is dropped")

        let (old, _) = try XCTUnwrap(ShareInbox.begin(base: base))
        try ShareInbox.commit(ShareEntry(id: old, account: "acc-1", conversation: "42", text: "x", textKey: "", items: [], created: 0), base: base)
        XCTAssertTrue(ShareInbox.pending(account: "acc-1", base: base).isEmpty, "a week-old share is dropped")

        ShareInbox.clear(base: base)
        XCTAssertNil(ShareInbox.chats(base: base), "signed out: nothing waits")
    }
}
