import XCTest
@testable import PairxChatCore

final class TypingStateTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_000)
    func testAPeersTypingIsShownForSixSecondsAndEndsEarlyWhenTheyStop() {
        var state = TypingState()
        state.received(conversation: "1", typing: true, now: start)
        state.received(conversation: "2", typing: true, now: start.addingTimeInterval(2))
        XCTAssertEqual(state.active(now: start.addingTimeInterval(5)), ["1", "2"])
        XCTAssertEqual(state.active(now: start.addingTimeInterval(6)), ["2"])
        XCTAssertEqual(state.nextExpiry, start.addingTimeInterval(6))
        XCTAssertTrue(state.expire(now: start.addingTimeInterval(6)))
        XCTAssertFalse(state.expire(now: start.addingTimeInterval(6)))
        state.received(conversation: "2", typing: false, now: start.addingTimeInterval(7))
        XCTAssertEqual(state.active(now: start.addingTimeInterval(7)), [])
        XCTAssertNil(state.nextExpiry)
    }
    func testInAGroupEachMemberTypesOnTheirOwn() {
        var state = TypingState()
        state.received(conversation: "g", user: "5", typing: true, now: start)
        state.received(conversation: "g", user: "6", typing: true, now: start.addingTimeInterval(1))
        XCTAssertEqual(state.typists(in: "g", now: start.addingTimeInterval(2)), ["5", "6"], "the first to start comes first")
        state.received(conversation: "g", user: "5", typing: false, now: start.addingTimeInterval(3))
        XCTAssertEqual(state.typists(in: "g", now: start.addingTimeInterval(3)), ["6"])
        XCTAssertEqual(state.active(now: start.addingTimeInterval(3)), ["g"], "one typist is enough")
        XCTAssertTrue(state.expire(now: start.addingTimeInterval(7)))
        XCTAssertEqual(state.active(now: start.addingTimeInterval(7)), [])
        XCTAssertNil(state.nextExpiry)
    }
    func testOwnTypingIsAnnouncedAtMostEveryFourSecondsAndStopsOnce() {
        var state = TypingState()
        XCTAssertNil(state.composing(conversation: "1", hasText: false, now: start), "an empty field announces nothing")
        XCTAssertEqual(state.composing(conversation: "1", hasText: true, now: start), true)
        XCTAssertNil(state.composing(conversation: "1", hasText: true, now: start.addingTimeInterval(3.9)))
        XCTAssertEqual(state.composing(conversation: "1", hasText: true, now: start.addingTimeInterval(4)), true)
        XCTAssertEqual(state.composing(conversation: "1", hasText: false, now: start.addingTimeInterval(5)), false)
        XCTAssertNil(state.composing(conversation: "1", hasText: false, now: start.addingTimeInterval(5)), "stopped is said once")
        XCTAssertEqual(state.composing(conversation: "2", hasText: true, now: start.addingTimeInterval(5)), true, "another conversation is announced at once")
    }
    func testLeavingOrSendingSaysStoppedOnlyWhileTheAnnouncementIsFresh() {
        var state = TypingState()
        XCTAssertNil(state.stopped(now: start))
        _ = state.composing(conversation: "1", hasText: true, now: start)
        XCTAssertEqual(state.stopped(now: start.addingTimeInterval(1)), "1")
        XCTAssertNil(state.stopped(now: start.addingTimeInterval(1)))
        _ = state.composing(conversation: "1", hasText: true, now: start.addingTimeInterval(10))
        XCTAssertNil(state.stopped(now: start.addingTimeInterval(30)), "the peer's indicator has already run out")
    }
    func testTypingFramesAreDecodedAndAnythingMalformedIsIgnored() throws {
        XCTAssertEqual(try ChatProtocol.decode(#"{"type":"typing","conversation_id":"7","user_id":"42","typing":true}"#), .typing(conversation: "7", user: "42", typing: true))
        XCTAssertEqual(try ChatProtocol.decode(#"{"type":"typing","conversation_id":"7","user_id":"42","typing":false}"#), .typing(conversation: "7", user: "42", typing: false))
        XCTAssertEqual(try ChatProtocol.decode(#"{"type":"typing","conversation_id":7,"user_id":"42","typing":true}"#), .unknown)
        XCTAssertEqual(try ChatProtocol.decode(#"{"type":"typing","conversation_id":"7","user_id":"42"}"#), .unknown)
    }
}
