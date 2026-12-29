import XCTest
@testable import PairxChatCore

final class MediaRangeTests: XCTestCase {
    func testHeaderAsksForTheRangeOrTheRest() {
        XCTAssertEqual(MediaRange.header(offset: 0, length: 2), "bytes=0-1")
        XCTAssertEqual(MediaRange.header(offset: 1000, length: 500), "bytes=1000-1499")
        XCTAssertEqual(MediaRange.header(offset: 1000, length: nil), "bytes=1000-")
        XCTAssertEqual(MediaRange.header(offset: -5, length: 0), "bytes=0-")
    }

    func testTotalComesFromContentRange() {
        XCTAssertEqual(MediaRange.total(contentRange: "bytes 0-1/5000"), 5000)
        XCTAssertEqual(MediaRange.total(contentRange: "bytes */10485760"), 10_485_760)
        XCTAssertNil(MediaRange.total(contentRange: "bytes 0-1/*"))
        XCTAssertNil(MediaRange.total(contentRange: "items 0-1/5"))
        XCTAssertNil(MediaRange.total(contentRange: nil))
        XCTAssertNil(MediaRange.total(contentRange: "bytes 0-1/0"))
    }
}
