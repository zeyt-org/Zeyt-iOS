import XCTest
@testable import PairxChatCore

/// One account's documents on this phone never reach another's: each account keeps its queue and its copies
/// in its own encrypted base, in its own folder under its own key (the app's DocAccount: Docs/<account>, Keychain
/// «outbox.<account>»), and signing out — or another account opening — wipes them whole.
final class DocAccountIsolationTests: XCTestCase {
    private let volume = Data(repeating: 3, count: 16), doc = Data(repeating: 4, count: 16)
    private func key(_ byte: UInt8) -> Data { Data(repeating: byte, count: 32) }

    func testAnotherAccountSeesNothingOfTheFirstAndAWipeLeavesNothing() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("docs-accounts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folderA = root.appendingPathComponent("A"), folderB = root.appendingPathComponent("B")

        // A keeps a queue mark and a copy.
        let a = try DocFileStore(folder: folderA, outboxKey: key(1)) { _ in nil }
        try a.outbox.saveMark(volume: volume, docId: doc, mark: Data("seen by A".utf8), after: 7)
        try a.saveLocalCopy(DocLocalCopy(state: Data("A's text".utf8), peer: 1), volume: volume, docId: doc)
        XCTAssertEqual(try a.outbox.mark(volume: volume, docId: doc)?.after, 7)

        // B, in its own folder: nothing of A's document.
        let b = try DocFileStore(folder: folderB, outboxKey: key(5)) { _ in nil }
        XCTAssertNil(try b.outbox.mark(volume: volume, docId: doc))
        XCTAssertNil(try b.localCopy(volume: volume, docId: doc))
        XCTAssertTrue(try b.outbox.pending(volume: volume, docId: doc).isEmpty)

        // B's key does not open A's base, where A's queue and copy both are.
        XCTAssertThrowsError(try DocOutbox.open(path: folderA.appendingPathComponent("outbox.db").path, key: key(5)).localCopy(volume: volume, docId: doc))
        XCTAssertNotNil(try a.localCopy(volume: volume, docId: doc))

        // A signs out (or B opens after it): A's folder goes whole; A's own keys find nothing there again.
        DocFileStore.wipe(folder: folderA)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folderA.path))
        let again = try DocFileStore(folder: folderA, outboxKey: key(1)) { _ in nil }
        XCTAssertNil(try again.outbox.mark(volume: volume, docId: doc))
        XCTAssertNil(try again.localCopy(volume: volume, docId: doc))
    }
}
