import XCTest
@testable import PairxChatCore

final class ChatIDsTests: XCTestCase {
    func testSnowflakesCompareNumericallyBeyond2Pow53AndAcrossLengths() {
        XCTAssertGreaterThan(ChatIDs.compare("9223372036854775807", "9223372036854775806"), 0)
        XCTAssertLessThan(ChatIDs.compare("999", "1000"), 0)
        XCTAssertEqual(ChatIDs.compare("42", "42"), 0)
    }
    func testShapes() {
        XCTAssertTrue(ChatIDs.isSnowflake("9223372036854775807"))
        XCTAssertFalse(ChatIDs.isSnowflake("0"))
        XCTAssertFalse(ChatIDs.isSnowflake("012"))
        XCTAssertFalse(ChatIDs.isSnowflake("123456789012345678901"))
        XCTAssertTrue(ChatIDs.isDigits("0"))
        XCTAssertTrue(ChatIDs.isUUID("00000000-0000-4000-8000-000000000904"))
        XCTAssertTrue(ChatIDs.isUUID("E1B2D4A7-623A-442C-B450-729F04912DB7"))
        XCTAssertFalse(ChatIDs.isUUID("e1b2d4a7623a442cb450729f04912db7"))
        XCTAssertTrue(ChatIDs.isUUID(ChatIDs.messageKey()))
    }
    func testIntBoundaryNeverTruncates() {
        XCTAssertEqual(ChatIDs.int("9223372036854775807"), Int.max)
        XCTAssertNil(ChatIDs.int("9223372036854775808"), "beyond Int64 is a bridge error, not a wrap")
        XCTAssertNil(ChatIDs.int("-1"))
        XCTAssertNil(ChatIDs.int("abc"))
    }
}
