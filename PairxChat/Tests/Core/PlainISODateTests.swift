import XCTest
@testable import PairxChatCore

final class PlainISODateTests: XCTestCase {
    /// Every date the state writes is read as the system's formatter reads it.
    func testReadsAsTheSystemDoes() {
        let formatter = ISO8601DateFormatter()
        for seconds in stride(from: 0.0, to: 5_000_000_000, by: 12_345_678) {
            let text = formatter.string(from: Date(timeIntervalSince1970: seconds))
            XCTAssertEqual(PlainISODate.read(text), formatter.date(from: text), text)
        }
        XCTAssertEqual(PlainISODate.read("2028-02-29T23:59:59Z"), formatter.date(from: "2028-02-29T23:59:59Z"))
    }

    /// Other shapes are left to the system's formatters.
    func testLeavesOtherShapes() {
        for text in ["", "2026-12-26T21:10:05.123Z", "2026-12-26T21:10:05", "2026-12-26T21:10:05+03:00", "2026-13-01T00:00:00Z",
                     "2026-02-29T00:00:00Z", "2026-12-26T24:00:00Z", "2026-12-26 21:10:05Z", "+026-12-26T21:10:05Z"] {
            XCTAssertNil(PlainISODate.read(text), text)
        }
    }
}
