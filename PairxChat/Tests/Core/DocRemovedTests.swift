import XCTest
@testable import PairxChatCore

/// rule 2dc113323: removed from a document, the window shows no one live and offers no «Поделиться».
final class DocRemovedTests: XCTestCase {
    private let people = [
        DocCoauthor(id: "anna", name: "Аня", seed: 1, caret: Data([1]), anchor: Data([2])),
        DocCoauthor(id: "boris", name: "Борис", seed: 2, caret: Data([3]), anchor: Data([4])),
    ]

    func testRemovedShowsNoFacesOrCarets() {
        XCTAssertTrue(DocRemoved.people(people, removed: true).isEmpty)
    }

    func testWithAccessEveryoneStays() {
        XCTAssertEqual(DocRemoved.people(people, removed: false), people)
    }

    func testRemovedOffersNoSharing() {
        XCTAssertFalse(DocRemoved.offersShare(removed: true))
        XCTAssertTrue(DocRemoved.offersShare(removed: false))
    }
}
