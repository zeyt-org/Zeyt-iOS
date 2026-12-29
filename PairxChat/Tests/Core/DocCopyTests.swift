import XCTest
@testable import PairxChatCore

/// A new document from what a document shows: only a version's saved copy for a new peer —
/// the state with a co-author's edits is refused by the core.
final class DocCopyTests: XCTestCase {
    func testACopyIsASavedVersionForANewPeer() throws {
        let mine = try DocText.create(peer: 1)
        try mine.replace(from: 0, to: 0, text: "Черновик договора")
        // A co-author's edit, as it comes over the stream.
        let theirs = try DocText.open(state: try mine.state(), peer: 2)
        try theirs.replace(from: theirs.lengthUtf16() - 1, to: theirs.lengthUtf16() - 1, text: " Пункт 2.")
        let both = try DocText.open(state: try theirs.state(), peer: 1)
        XCTAssertThrowsError(try DocText.createFrom(state: try both.state(), peer: 3))
        let seed = try both.openVersion(version: both.version()).saveCopy(peer: 3)
        let copy = try DocText.createFrom(state: seed, peer: 3)
        XCTAssertEqual(copy.plainText(), both.plainText())
    }
}
