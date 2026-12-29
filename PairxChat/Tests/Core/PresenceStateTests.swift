import XCTest
@testable import PairxChatCore

final class PresenceStateTests: XCTestCase {
    private var calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = TimeZone(identifier: "Europe/Moscow")!
        return value
    }()
    private func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    func testListValuesAreUsedUntilAFrameArrives() {
        var state = PresenceState()
        let now = Date()
        var chat = Conversation(id: "1", peer_id: "7", name: "А")
        XCTAssertNil(state.of(chat))
        chat.peer_online = false; chat.peer_seen_at = 100
        XCTAssertEqual(state.of(chat), Presence(online: false, seenAt: 100))
        state.received(user: "7", online: true, seenAt: 100, now: now)
        XCTAssertEqual(state.of(chat), Presence(online: true))
        state.received(user: "7", online: false, seenAt: 200, now: now)
        XCTAssertEqual(state.of(chat, now: now), Presence(online: true), "an ended visit settles first (chat/CONNECTION.md)")
        XCTAssertEqual(state.of(chat, now: now.addingTimeInterval(PresenceState.settle + 1)), Presence(online: false, seenAt: 200))
    }

    func testHiddenFrameRemovesPresenceAndSavedOrBlockedShowNothing() {
        var state = PresenceState()
        var chat = Conversation(id: "1", peer_id: "7", name: "А")
        chat.peer_online = true
        state.received(user: "7", online: false, seenAt: nil, now: Date())
        XCTAssertNil(state.of(chat))
        state.reset()
        XCTAssertEqual(state.of(chat), Presence(online: true))
        chat.blocked = true
        XCTAssertNil(state.of(chat))
        var saved = Conversation(id: "2", peer_id: "9", name: "Избранное", is_saved: true)
        saved.peer_online = true
        XCTAssertNil(state.of(saved))
    }

    func testANewListReplacesOnlyFramesItCanBeNewerThan() {
        var state = PresenceState()
        let start = Date()
        var chat = Conversation(id: "1", peer_id: "7", name: "А")
        chat.peer_online = false; chat.peer_seen_at = 50
        state.received(user: "7", online: true, seenAt: nil, now: start)
        state.listed(now: start.addingTimeInterval(2))
        XCTAssertEqual(state.of(chat), Presence(online: true))
        state.listed(now: start.addingTimeInterval(PresenceState.fresh + 1))
        XCTAssertEqual(state.of(chat), Presence(online: false, seenAt: 50))
    }

    func testText() {
        let now = date(2026, 10, 13, 15, 0)
        let text = { (seen: Date) in PresenceState.text(Presence(online: false, seenAt: seen.timeIntervalSince1970), now: now, calendar: self.calendar) }
        XCTAssertNil(PresenceState.text(nil, now: now, calendar: calendar))
        XCTAssertNil(PresenceState.text(Presence(online: false), now: now, calendar: calendar))
        XCTAssertEqual(PresenceState.text(Presence(online: true), now: now, calendar: calendar), "online")
        XCTAssertEqual(text(now.addingTimeInterval(-30)), "last seen just now")
        XCTAssertEqual(text(date(2026, 10, 13, 9, 5)), "last seen at 09:05")
        XCTAssertEqual(text(date(2026, 10, 12, 23, 59)), "last seen yesterday at 23:59")
        XCTAssertEqual(text(date(2026, 10, 5, 14, 32)), "last seen 5 октября at 14:32")
        XCTAssertEqual(text(date(2025, 10, 5, 14, 32)), "last seen 05.10.2025")
    }
}
