import XCTest
@testable import PairxChatCore

/// «Вышло обновление»: which App Store version is newer, what the lookup reply gives, and that each version is told once.
final class AppStoreUpdateTests: XCTestCase {
    func testVersionsCompareAsNumbers() {
        XCTAssertTrue(AppStoreUpdate.isNewer("1.0.4", than: "1.0.3"))
        XCTAssertTrue(AppStoreUpdate.isNewer("1.0.10", than: "1.0.9"))
        XCTAssertTrue(AppStoreUpdate.isNewer("1.1", than: "1.0.3"))
        XCTAssertTrue(AppStoreUpdate.isNewer("2.0.0", than: "1.9.9"))
        XCTAssertFalse(AppStoreUpdate.isNewer("1.0.3", than: "1.0.3"))
        XCTAssertFalse(AppStoreUpdate.isNewer("1.0", than: "1.0.0"))
        XCTAssertFalse(AppStoreUpdate.isNewer("1.0.2", than: "1.0.3"))
        // A TestFlight build ahead of the store is never told to update.
        XCTAssertFalse(AppStoreUpdate.isNewer("1.0.3", than: "1.0.4"))
        XCTAssertFalse(AppStoreUpdate.isNewer("1.0.4-beta", than: "1.0.3"))
        XCTAssertFalse(AppStoreUpdate.isNewer("", than: "1.0.3"))
        XCTAssertFalse(AppStoreUpdate.isNewer("1.0.4", than: "dev"))
    }

    func testLookupReply() {
        let reply = #"{"resultCount":1,"results":[{"trackId":6816601120,"version":"1.0.3","bundleId":"org.example.zeyt"}]}"#
        XCTAssertEqual(AppStoreUpdate.release(from: Data(reply.utf8)), .init(version: "1.0.3", trackID: 6816601120))
        XCTAssertNil(AppStoreUpdate.release(from: Data(#"{"resultCount":0,"results":[]}"#.utf8)))
        XCTAssertNil(AppStoreUpdate.release(from: Data("<html>".utf8)))
    }

    func testLookupURL() {
        XCTAssertEqual(AppStoreUpdate.lookupURL(bundleID: "org.example.zeyt", country: "KZ")?.absoluteString,
                       "https://itunes.apple.com/lookup?bundleId=org.example.zeyt&country=kz")
        XCTAssertEqual(AppStoreUpdate.lookupURL(bundleID: "org.example.zeyt", country: nil)?.absoluteString,
                       "https://itunes.apple.com/lookup?bundleId=org.example.zeyt")
    }

    func testToldOncePerVersion() {
        let release = AppStoreUpdate.Release(version: "1.0.4", trackID: 1)
        XCTAssertTrue(AppStoreUpdate.shouldShow(installed: "1.0.3", store: release, told: nil))
        XCTAssertFalse(AppStoreUpdate.shouldShow(installed: "1.0.3", store: release, told: "1.0.4"))
        // The next version is told again.
        XCTAssertTrue(AppStoreUpdate.shouldShow(installed: "1.0.3", store: .init(version: "1.0.5", trackID: 1), told: "1.0.4"))
        XCTAssertFalse(AppStoreUpdate.shouldShow(installed: "1.0.4", store: release, told: nil))
        XCTAssertFalse(AppStoreUpdate.shouldShow(installed: "1.0.3", store: nil, told: nil))
    }

    func testCheckedAtMostEverySixHours() {
        let defaults = UserDefaults(suiteName: "AppStoreUpdateTests")!
        defaults.removePersistentDomain(forName: "AppStoreUpdateTests")
        let start = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertTrue(AppStoreUpdate.isDue(now: start, defaults: defaults))
        AppStoreUpdate.markChecked(now: start, defaults: defaults)
        XCTAssertFalse(AppStoreUpdate.isDue(now: start.addingTimeInterval(60), defaults: defaults))
        XCTAssertTrue(AppStoreUpdate.isDue(now: start.addingTimeInterval(6 * 3600), defaults: defaults))
        // A clock set back does not stop the checks for good.
        XCTAssertTrue(AppStoreUpdate.isDue(now: start.addingTimeInterval(-60), defaults: defaults))
    }

    /// The mandatory update: what a ticket reply warns of.
    func testATicketReplyWarnsOfTheDayThisVersionStops() {
        let reply: [String: Any] = ["ticket": "t", "url": "wss://x", "update": ["version": "1.0.7", "by": 1_764_547_200]]
        XCTAssertEqual(RequiredUpdate.warning(reply), RequiredUpdate.Warning(version: "1.0.7", by: Date(timeIntervalSince1970: 1_764_547_200)))
        XCTAssertNil(RequiredUpdate.warning(["ticket": "t", "url": "wss://x"]))
        XCTAssertNil(RequiredUpdate.warning(["update": ["version": "", "by": 1]]))
        XCTAssertNil(RequiredUpdate.warning(["update": ["version": "1.0.7"]]), "a refusal carries no day: it is not a warning")
    }

    func testTheWarningComesBackOnceADay() {
        let defaults = UserDefaults(suiteName: "zeyt-update-\(UUID().uuidString)")!
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "UTC")!
        let morning = Date(timeIntervalSince1970: 1_764_500_000)
        XCTAssertTrue(RequiredUpdate.shouldWarn(now: morning, calendar: calendar, defaults: defaults))
        RequiredUpdate.markWarned(now: morning, defaults: defaults)
        XCTAssertFalse(RequiredUpdate.shouldWarn(now: morning.addingTimeInterval(3_600), calendar: calendar, defaults: defaults))
        XCTAssertTrue(RequiredUpdate.shouldWarn(now: morning.addingTimeInterval(86_400), calendar: calendar, defaults: defaults))
    }
}
