import XCTest
@testable import PairxChatCore

/// «Автор снимка» only for someone else's snapshot. Kept as a test because merges of the
/// shared Core lost it once: the header, the rows and the restore confirmation all read DocNetVersions.shownAuthor.
final class DocSnapshotAuthorTests: XCTestCase {
    func testOwnSnapshotHasNoAuthorLine() {
        XCTAssertNil(DocNetVersions.shownAuthor("acc-me", me: "acc-me"))
    }

    func testSomeoneElsesSnapshotNamesItsSigner() {
        XCTAssertEqual(DocNetVersions.shownAuthor("acc-anna", me: "acc-me"), "acc-anna")
    }

    func testNoSignerOrNoAccountKnown() {
        XCTAssertNil(DocNetVersions.shownAuthor(nil, me: "acc-me"))
        XCTAssertNil(DocNetVersions.shownAuthor("", me: "acc-me"))
        // Before this device's account is known, a signer is shown: never hide someone else's snapshot by mistake.
        XCTAssertEqual(DocNetVersions.shownAuthor("acc-anna", me: nil), "acc-anna")
    }

    func testCopyWrittenSaysQueuedApartFromSent() {
        // The offline copy's capsule depends on these three staying apart (8b3956fd2, lost once in a merge).
        let all: [DocNetDocument.CopyWritten] = [.sent, .queued, .failed]
        XCTAssertEqual(Set(all.map { "\($0)" }).count, 3)
    }
}
