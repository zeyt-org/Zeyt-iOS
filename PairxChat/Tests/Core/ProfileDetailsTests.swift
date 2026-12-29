import XCTest
@testable import PairxChatCore

final class ProfileDetailsTests: XCTestCase {
    func testDecodesTheServersReply() throws {
        let details = try ProfileDetails.decode(Data(#"{"registration_day":19,"description":"Hello\nWorld 🌱"}"#.utf8))
        XCTAssertEqual(details, ProfileDetails(registrationDay: 19, description: "Hello\nWorld 🌱"))
    }

    func testRefusesABrokenReply() {
        XCTAssertThrowsError(try ProfileDetails.decode(Data(#"{"registration_day":-1,"description":""}"#.utf8)))
        XCTAssertThrowsError(try ProfileDetails.decode(Data(#"{"description":""}"#.utf8)))
        XCTAssertThrowsError(try ProfileDetails.decode(Data(#"{"registration_day":3}"#.utf8)))
    }

    func testAnotherPersonsPathEncodesTheAccount() {
        XCTAssertEqual(ProfileDetails.path(account: "a b&c"), "/account/profile?account=a%20b%26c")
    }

    /// The day is a UTC day: the date is the same wherever the phone is.
    func testTheDateIsTheUTCDay() {
        let date = ProfileDetails(registrationDay: 20_750, description: "").registrationDate()
        XCTAssertTrue(date.contains("2026"), date)
        XCTAssertTrue(date.contains("24"), date)
    }

    func testTheLimitCountsCharactersAsTheServer() {
        XCTAssertTrue(ProfileDetails.fits(String(repeating: "x", count: 160)))
        XCTAssertFalse(ProfileDetails.fits(String(repeating: "x", count: 161)))
        XCTAssertTrue(ProfileDetails.fits(String(repeating: "🌱", count: 160)))
    }
}
