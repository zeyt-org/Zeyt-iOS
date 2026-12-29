import XCTest
@testable import PairxChatCore

/// The app's own keeping of documents: copies in the queue's encrypted base, never a file of their
/// own; a copy an earlier build kept as a sealed file goes; everything goes with the document.
final class DocFileStoreTests: XCTestCase {
    func testCopiesLiveInTheEncryptedBase() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("docstore-\(UUID().uuidString)")
        defer { DocFileStore.wipe(folder: folder) }
        let store = try DocFileStore(folder: folder, outboxKey: Data(repeating: 1, count: 32)) { $0 == "a" ? "Аня" : nil }
        let volume = Data(repeating: 3, count: 16), doc = Data(repeating: 4, count: 16), other = Data(repeating: 5, count: 16)
        XCTAssertNil(try store.localCopy(volume: volume, docId: doc))
        let state = try DocText.create(peer: 0x0102_0304_0506_0708)
        try state.replace(from: 0, to: 0, text: "state of the document")
        let copy = DocLocalCopy(state: try state.state(), peer: 0x0102_0304_0506_0708)
        try store.saveLocalCopy(copy, volume: volume, docId: doc)
        XCTAssertEqual(try store.localCopy(volume: volume, docId: doc), copy)
        XCTAssertNil(try store.localCopy(volume: volume, docId: other))
        // No file of the copy, and nothing of the text anywhere in the folder.
        let copies = try FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("copies"), includingPropertiesForKeys: nil)
        XCTAssertEqual(copies.count, 0)
        for case let file as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil) ?? FileManager.DirectoryEnumerator() {
            if let raw = try? Data(contentsOf: file) { XCTAssertNil(raw.range(of: Data("state of the document".utf8)), file.lastPathComponent) }
        }
        XCTAssertEqual(store.name(account: "a"), "Аня")
        store.forget(volume: volume, docId: doc)
        XCTAssertNil(try store.localCopy(volume: volume, docId: doc))
    }

    /// A copy an earlier build sealed into `copies/<vol>-<doc>.zcopy` goes when the store opens: the document opens
    /// from its stream once.
    func testAnEarlierFileGoes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("docstore-\(UUID().uuidString)")
        defer { DocFileStore.wipe(folder: folder) }
        let old = folder.appendingPathComponent("copies/" + String(repeating: "03", count: 16) + "-" + String(repeating: "04", count: 16) + ".zcopy")
        try FileManager.default.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("sealed".utf8).write(to: old)
        let store = try DocFileStore(folder: folder, outboxKey: Data(repeating: 1, count: 32)) { _ in nil }
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertNil(try store.localCopy(volume: Data(repeating: 3, count: 16), docId: Data(repeating: 4, count: 16)))
    }
}
