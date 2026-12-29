import XCTest
@testable import PairxChatCore

/// Ports of tests/review-access.test.ts and the legal parser's contract.
final class ReviewAccessTests: XCTestCase {
    func testDigestMatchesKnownSHA256Vectors() {
        XCTAssertEqual(ReviewAccess.sha256(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(ReviewAccess.sha256("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
    func testOrdinaryCredentialsNeverOpenTheDemonstration() {
        XCTAssertFalse(ReviewAccess.matches(login: "", password: ""))
        XCTAssertFalse(ReviewAccess.matches(login: "student@example.org", password: "password"))
        XCTAssertFalse(ReviewAccess.matches(login: "someone@example.org", password: ""))
    }
    func testLoginIsMatchedWithoutCaseOrSurroundingSpacesThePasswordExactly() {
        XCTAssertEqual(ReviewAccess.digest(login: " someone@example.org ", password: "x"), ReviewAccess.digest(login: "someone@example.org", password: "x"))
        XCTAssertNotEqual(ReviewAccess.digest(login: "someone@example.org", password: "x"), ReviewAccess.digest(login: "someone@example.org", password: "X"))
    }
    func testLegalMarkdownSubset() {
        let blocks = LegalText.parse("# Title\n\n## Head\n- item **bold** tail\nplain\n")
        XCTAssertEqual(blocks.map(\.kind), [.title, .heading, .bullet, .paragraph])
        XCTAssertEqual(blocks[2].spans, [.init(text: "item ", bold: false), .init(text: "bold", bold: true), .init(text: " tail", bold: false)])
    }
}
