import XCTest
@testable import PairxChatCore

/// What Docs ask of «Файлы» for a document node: its item in the extension, and «Доступно без сети» with its notice.
@MainActor final class FilesForDocsTests: XCTestCase {
    func testANodeIsTheEnginesTwoHalvesInOwnFilesThenInEachShare() {
        // isomorph/crates/bridge/src/docs.rs: Uuid::from_u64_pair(7, 9) is `d7-9`, `s<share>/d7-9` in a share.
        let node = "00000000-0000-0007-0000-000000000009"
        XCTAssertEqual(FilesDocItem.items(node: node, shares: ["s1"]), ["d7-9", "ss1/d7-9"])
        XCTAssertEqual(FilesDocItem.items(node: "00000000000000070000000000000009", shares: []), ["d7-9"])
        XCTAssertEqual(FilesDocItem.items(node: "not a node", shares: ["s1"]), [])
        let big = "ffffffff-ffff-ffff-0000-000000000001"
        XCTAssertEqual(FilesDocItem.halves(big)?.0, UInt64.max)
    }

    func testKeepingAnnouncesTheChangeOnceAndAFolderKeepsWhatIsInside() async {
        let store = FilesStore(preview: true, backend: FilesDemo())
        var notices = 0
        let observer = NotificationCenter.default.addObserver(forName: FilesStore.keptChanged, object: store, queue: nil) { _ in notices += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        let doc = "\(Strings.Files.demoDocuments)/a.zdoc"
        XCTAssertFalse(store.isKept(id: doc))
        store.setKept(id: doc, true)
        store.setKept(id: doc, true)
        XCTAssertTrue(store.isKept(id: doc))
        XCTAssertEqual(notices, 1)
        store.setKept(id: doc, false)
        store.setKept(id: Strings.Files.demoDocuments, true)
        XCTAssertTrue(store.isKept(id: doc), "kept through its folder")
        XCTAssertEqual(notices, 3)
        store.setKept(id: Strings.Files.demoDocuments, false)
    }
}
