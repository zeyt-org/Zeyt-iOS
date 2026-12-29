import XCTest
@testable import PairxChatCore

final class ReadingReturnTests: XCTestCase {
    private let place = ReadingReturn.Place(message: 95, offset: -24)
    private func waiting() -> ReadingReturn { var way = ReadingReturn(); way.begin(place); return way }

    func testThePlaceWaitsForItsMessage() {
        var way = waiting()
        XCTAssertNil(way.next(settled: false, sent: false) { $0 > 700 }, "the newest page is shown first")
        XCTAssertTrue(way.waits)
        XCTAssertEqual(way.next(settled: true, sent: false) { (70...120).contains($0) }, place)
        way.arrived()
        XCTAssertNil(way.next(settled: true, sent: false) { _ in true }, "gone to once")
    }
    func testAPlaceTheListCouldNotTakeStillWaits() {
        var way = waiting()
        XCTAssertNotNil(way.next(settled: false, sent: false) { _ in true })
        XCTAssertTrue(way.waits)
    }
    func testThePlaceIsForgottenWhenTheHistoryCameWithoutIt() {
        var way = waiting()
        XCTAssertNil(way.next(settled: true, sent: false) { _ in false })
        XCTAssertFalse(way.waits)
    }
    func testAReaderWhoWentElsewhereIsNotPulledBack() {
        var way = waiting()
        way.forget()
        XCTAssertNil(way.next(settled: false, sent: false) { _ in true })
        way = waiting()
        XCTAssertNil(way.next(settled: false, sent: true) { _ in true }, "a message sent shows itself")
        XCTAssertFalse(way.waits)
    }
    func testLeavingBeforeItComesKeepsThePlace() {
        var way = waiting()
        XCTAssertEqual(way.left(at: nil), place)
        way.forget()
        XCTAssertNil(way.left(at: nil), "at the bottom nothing is kept")
        XCTAssertEqual(way.left(at: .init(message: 7, offset: 1))?.message, 7)
    }
    func testAnotherChatHasItsOwnPlace() {
        var way = waiting()
        way.begin(nil)
        XCTAssertFalse(way.waits)
    }
}
