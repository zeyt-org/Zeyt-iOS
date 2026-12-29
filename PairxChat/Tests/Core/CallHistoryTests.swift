import XCTest
@testable import PairxChatCore

final class CallRecordTests: XCTestCase {
    func testRecordsReadAsInTelegram() {
        let call = { (reason: String, video: Bool) in CallRecord(id: "c", video: video, reason: reason, duration: reason == "hangup" ? 183 : nil) }
        XCTAssertEqual(CallRecordText.title(call("hangup", false), outgoing: true), "Outgoing call")
        XCTAssertEqual(CallRecordText.title(call("hangup", true), outgoing: false), "Incoming video call")
        XCTAssertEqual(CallRecordText.title(call("missed", false), outgoing: false), "Missed call")
        XCTAssertEqual(CallRecordText.title(call("busy", true), outgoing: false), "Missed video call")
        XCTAssertEqual(CallRecordText.title(call("declined", false), outgoing: false), "Declined call")
        // Whatever kept the other side from answering, the caller's call was cancelled.
        for reason in ["missed", "declined", "failed"] { XCTAssertEqual(CallRecordText.title(call(reason, false), outgoing: true), "Cancelled call") }
        // A busy line is said as one: the caller did not cancel anything.
        XCTAssertEqual(CallRecordText.title(call("busy", false), outgoing: true), "Line was busy")
        XCTAssertEqual(CallRecordText.title(call("busy", true), outgoing: true), "Line was busy · video")
        XCTAssertEqual(CallRecordText.kind(call("busy", false), outgoing: true), "Busy")
        XCTAssertEqual(CallRecordText.preview(call("hangup", false), outgoing: true), "📞 Outgoing call · 3 min")
        XCTAssertEqual(CallRecordText.preview(call("missed", true), outgoing: false), "📞 Missed video call")
        XCTAssertEqual(CallRecordText.kind(call("declined", false), outgoing: false), "Declined")
        XCTAssertTrue(call("busy", false).missed(outgoing: false))
        XCTAssertFalse(call("missed", false).missed(outgoing: true), "an unanswered call of mine is not missed by me")
    }

    func testLengths() {
        XCTAssertEqual(CallRecordText.length(45), "45 s")
        XCTAssertEqual(CallRecordText.length(125), "2 min")
        XCTAssertEqual(CallRecordText.length(2520), "42 min")
        XCTAssertEqual(CallRecordText.length(3600), "1 h")
        XCTAssertEqual(CallRecordText.length(3900), "1 h 5 min")
    }

    func testServiceLinesOfRecords() throws {
        let message = try JSONDecoder().decode(Message.self, from: Data(#"{"id":"9","conversation_id":"201","sender_id":"101","text":"","created_at":1,"service":{"type":"call","call":{"id":"c","video":true,"reason":"hangup","duration":40}}}"#.utf8))
        XCTAssertEqual(message.service?.call, CallRecord(id: "c", video: true, reason: "hangup", duration: 40))
        XCTAssertEqual(ServiceText.describe(message.service!, actor: nil, actorID: "101", selfID: "101"), "📞 Outgoing video call · 40 s")
        XCTAssertEqual(ServiceText.describe(message.service!, actor: nil, actorID: "101", selfID: "102"), "📞 Incoming video call · 40 s")
        let started = ServiceAction(type: "video_chat", call: CallRecord(id: "g", video: false))
        XCTAssertEqual(ServiceText.describe(started, actor: "Анна", actorID: "103", selfID: "101"), "Анна started a video chat")
        XCTAssertEqual(ServiceText.describe(started, actor: nil, actorID: "101", selfID: "101"), "You started a video chat")
        let ended = ServiceAction(type: "video_chat_end", call: CallRecord(id: "g", video: false, duration: 2520))
        XCTAssertEqual(ServiceText.describe(ended, actor: "Анна", actorID: "103", selfID: "101"), "Video chat ended · 42 min")
    }
}

final class CallHistoryFoldTests: XCTestCase {
    private func item(_ id: Int, chat: String = "201", outgoing: Bool = false, reason: String = "hangup", at: Double) -> CallHistoryItem {
        CallHistoryItem(message_id: String(id), conversation_id: chat, peer_id: "p\(chat)", peer_name: "Анна", outgoing: outgoing,
                        call: CallRecord(id: "c\(id)", video: false, reason: reason), created_at: at)
    }

    func testCallsInARowWithOnePersonFoldAsInSignal() {
        let hour = 3600.0, now = 100 * hour
        let rows = CallHistoryFold.rows([
            item(9, reason: "missed", at: now), item(8, reason: "missed", at: now - hour), item(7, reason: "busy", at: now - 3 * hour),
            // Past four hours of the row's newest: a row of its own.
            item(6, reason: "missed", at: now - 5 * hour),
            // Another direction, another person, answered: each breaks the row.
            item(5, outgoing: true, at: now - 5.1 * hour), item(4, outgoing: true, at: now - 5.2 * hour), item(3, chat: "202", outgoing: true, at: now - 5.3 * hour),
            item(2, outgoing: true, at: now - 5.4 * hour), item(1, outgoing: false, at: now - 5.5 * hour),
        ])
        XCTAssertEqual(rows.map { $0.items.map(\.message_id) }, [["9", "8", "7"], ["6"], ["5", "4"], ["3"], ["2"], ["1"]])
        XCTAssertEqual(rows[0].id, "9")
    }

    /// A call people were added to is one row, and every record of it — whichever page brought it — goes with the row.
    func testRecordsOfOneGroupCallFromLaterPagesGoWithItsRow() {
        func party(_ id: Int, chat: String, records: [String] = [], at: Double) -> CallHistoryItem {
            var one = item(id, chat: chat, outgoing: true, at: at)
            one.call.group = true
            one.party = CallParty(call_id: "abc", people: [VoicePerson(id: "102", name: "B")], records: records)
            return one
        }
        let rows = CallHistoryFold.rows([party(10, chat: "201", records: ["9"], at: 1000), item(8, chat: "301", at: 900), party(3, chat: "401", at: 100)])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].newest.messages, ["10", "9", "3"])
        XCTAssertEqual(rows[1].newest.messages, ["8"])
    }

    func testARowHoldsAtMostFiftyCalls() {
        let items = (0..<60).map { item(1000 - $0, reason: "missed", at: 1000 - Double($0)) }
        XCTAssertEqual(CallHistoryFold.rows(items).map(\.items.count), [50, 10])
    }
}

@MainActor final class CallHistoryStoreTests: XCTestCase {
    private final class Fake: CallHistoryService {
        var pages: [String: CallHistoryPage] = [:]
        var asked: [(String?, Bool)] = []
        var deleted: [[String]] = []
        var failing = false
        func page(cursor: String?, missed: Bool) async throws -> CallHistoryPage {
            asked.append((cursor, missed))
            if failing { throw ChatError.server(code: 503, message: "Чат временно недоступен.") }
            return pages[cursor ?? (missed ? "missed" : "")] ?? CallHistoryPage(calls: [])
        }
        func delete(messages: [String]) async throws { deleted.append(messages.sorted()) }
    }

    private func wait(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(2)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 2_000_000) }
    }

    private func item(_ id: Int, missed: Bool = false, chat: String = "201", at: Double) -> CallHistoryItem {
        CallHistoryItem(message_id: String(id), conversation_id: chat, peer_id: "102", peer_name: "Анна", outgoing: false,
                        call: CallRecord(id: "c\(id)", video: false, reason: missed ? "missed" : "hangup"), created_at: at)
    }

    func testPagesFilterDeletionAndAFailedRefreshKeepsTheList() async {
        let fake = Fake()
        fake.pages[""] = CallHistoryPage(calls: [item(30, at: 3000), item(20, chat: "202", at: 2000)], next_cursor: "20")
        fake.pages["20"] = CallHistoryPage(calls: [item(20, chat: "202", at: 2000), item(10, chat: "203", at: 1000)])
        fake.pages["missed"] = CallHistoryPage(calls: [item(25, missed: true, at: 2500)])
        let store = CallHistoryStore(service: fake, account: "a", defaults: UserDefaults(suiteName: "calls-\(UUID())")!)
        store.load()
        await wait { store.loaded }
        XCTAssertEqual(store.rows.map(\.id), ["30", "20"])
        store.more()
        await wait { store.rows.count == 3 }
        XCTAssertEqual(store.rows.map(\.id), ["30", "20", "10"], "a repeated item is listed once")
        store.filter = .missed
        await wait { store.loaded }
        XCTAssertEqual(store.rows.map(\.id), ["25"])
        XCTAssertEqual(fake.asked.last?.1, true)
        store.delete(store.rows[0])
        XCTAssertTrue(store.rows.isEmpty)
        await wait { !fake.deleted.isEmpty }
        XCTAssertEqual(fake.deleted, [["25"]])
        fake.failing = true
        fake.pages["missed"] = CallHistoryPage(calls: [item(26, missed: true, at: 2600)])
        store.load()
        await wait { store.error != nil }
        XCTAssertEqual(store.error, "Чат временно недоступен.")
        XCTAssertTrue(store.loaded)
    }

    /// The other list shows what is known of it at once, and the server's answer takes its place.
    func testSwitchingTheListShowsWhatIsKnownAtOnce() async {
        let fake = Fake()
        fake.pages[""] = CallHistoryPage(calls: [item(30, missed: true, at: 3000), item(20, chat: "202", at: 2000)])
        fake.pages["missed"] = CallHistoryPage(calls: [item(30, missed: true, at: 3000), item(5, missed: true, chat: "203", at: 500)])
        let store = CallHistoryStore(service: fake, account: "a", defaults: UserDefaults(suiteName: "calls-\(UUID())")!)
        store.load()
        await wait { store.loaded }
        store.filter = .missed
        XCTAssertEqual(store.rows.map(\.id), ["30"], "the missed calls among those listed")
        XCTAssertTrue(store.loaded && store.loading)
        await wait { !store.loading }
        XCTAssertEqual(store.rows.map(\.id), ["30", "5"])
        store.delete(store.rows[0])
        store.filter = .all
        XCTAssertEqual(store.rows.map(\.id), ["20"], "a call deleted from one list does not come back from the other")
        // Switched back before the answer came: a call deleted since does not return, one older than the list stays.
        store.filter = .missed
        XCTAssertEqual(store.rows.map(\.id), ["5"])
        await wait { !store.loading }
        store.clearAll()
        store.filter = .all
        XCTAssertTrue(store.rows.isEmpty)
    }

    /// A history that really loses what is deleted, fifty calls a page as the server lists them.
    @MainActor private final class Shelf: CallHistoryService {
        var calls: [CallHistoryItem] = []
        var batches: [Int] = []
        /// Calls the server will not delete.
        var stuck: Set<String> = []
        var failAfter: Int?
        func page(cursor: String?, missed: Bool) async throws -> CallHistoryPage {
            CallHistoryPage(calls: Array(calls.prefix(50)), next_cursor: calls.count > 50 ? "more" : nil)
        }
        func delete(messages: [String]) async throws {
            if let failAfter, batches.count >= failAfter { throw ChatError.server(code: 503, message: "Чат временно недоступен.") }
            batches.append(messages.count)
            let doomed = Set(messages).subtracting(stuck)
            calls.removeAll { doomed.contains($0.message_id) }
        }
    }

    func testClearAllTakesEveryCallNotOnlyTheListedOnes() async {
        let shelf = Shelf()
        shelf.calls = (1...130).reversed().map { item($0, missed: $0 % 3 == 0, chat: "20\($0 % 4)", at: Double($0)) }
        let store = CallHistoryStore(service: shelf, account: "a", defaults: UserDefaults(suiteName: "calls-\(UUID())")!)
        store.load()
        await wait { store.loaded }
        XCTAssertFalse(store.rows.isEmpty)
        store.clearAll()
        XCTAssertTrue(store.rows.isEmpty, "the list empties at once")
        XCTAssertTrue(store.clearing)
        store.load()
        XCTAssertTrue(store.rows.isEmpty, "nothing is listed again while the calls go")
        await wait { !store.clearing && !store.loading }
        XCTAssertTrue(shelf.calls.isEmpty)
        XCTAssertEqual(shelf.batches, [50, 50, 30])
        XCTAssertTrue(store.rows.isEmpty)
        XCTAssertNil(store.error)
        XCTAssertEqual(store.unseenMissed, 0)
    }

    func testClearAllEndsOverACallThatWillNotGoAndSaysWhatFailed() async {
        let shelf = Shelf()
        shelf.calls = (1...60).reversed().map { item($0, at: Double($0)) }
        shelf.stuck = ["60"]
        let store = CallHistoryStore(service: shelf, account: "a", defaults: UserDefaults(suiteName: "calls-\(UUID())")!)
        store.clearAll()
        await wait { !store.clearing && !store.loading }
        XCTAssertEqual(shelf.calls.map(\.message_id), ["60"], "the passes end; the call that stayed is listed")
        XCTAssertEqual(store.rows.map(\.id), ["60"])

        shelf.calls = (1...120).reversed().map { item($0, at: Double($0)) }
        shelf.stuck = []; shelf.batches = []; shelf.failAfter = 1
        store.clearAll()
        await wait { !store.clearing && !store.loading }
        XCTAssertEqual(shelf.calls.count, 70, "what went before the failure is gone, the rest stays")
        XCTAssertEqual(store.error, "Чат временно недоступен.")
        XCTAssertEqual(store.rows.reduce(0) { $0 + $1.items.count }, 50, "the first page of what is left is listed again")
    }

    func testMissedCallsCountUntilTheTabIsSeen() async {
        let fake = Fake()
        let defaults = UserDefaults(suiteName: "calls-\(UUID())")!
        fake.pages[""] = CallHistoryPage(calls: [item(30, missed: true, at: 3000), item(20, at: 2000)])
        let store = CallHistoryStore(service: fake, account: "a", defaults: defaults)
        store.load()
        await wait { store.loaded }
        XCTAssertEqual(store.unseenMissed, 0, "the history found on a new device is no news")
        fake.pages[""] = CallHistoryPage(calls: [item(50, missed: true, at: 5000), item(40, missed: true, at: 4000), item(30, missed: true, at: 3000), item(20, at: 2000)])
        store.load()
        await wait { store.unseenMissed == 2 }
        XCTAssertEqual(store.unseenMissed, 2)
        store.markSeen()
        XCTAssertEqual(store.unseenMissed, 0)
        // Another store of the same account on this device remembers it.
        let again = CallHistoryStore(service: fake, account: "a", defaults: defaults)
        again.load()
        await wait { again.loaded }
        XCTAssertEqual(again.unseenMissed, 0)
    }

    func testTheFirstMissedCallCountsWhereThereWasNone() async {
        let fake = Fake()
        let store = CallHistoryStore(service: fake, account: "a", defaults: UserDefaults(suiteName: "calls-\(UUID())")!)
        store.load()
        await wait { store.loaded }
        fake.pages[""] = CallHistoryPage(calls: [item(10, missed: true, at: 1000)])
        store.load()
        await wait { store.unseenMissed == 1 }
        XCTAssertEqual(store.unseenMissed, 1)
    }
}

/// The demonstration's chats hold call records, and the calls tab reads them through the chat socket as from the server.
@MainActor final class DemoCallHistoryTests: XCTestCase {
    var store: ChatStore!
    override func tearDown() { store?.teardown(); store = nil }

    func testTheDemoListsItsRecordsAndForgetsADeletedOne() async throws {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false, group: true, calls: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
        let deadline = Date().addingTimeInterval(3)
        while !(store.connected && store.conversations.count == 6) && Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        let service = ChatCallHistoryService(client: store.client)
        let all = try await service.page(cursor: nil, missed: false)
        // Newest first, group video chats left out.
        XCTAssertEqual(all.calls.map(\.message_id), ["805", "742", "741", "900", "899", "842", "898"])
        // The call more people were added to comes with its people; the others stay personal calls.
        XCTAssertEqual(all.calls.first { $0.message_id == "898" }?.party?.people.count, 3)
        XCTAssertEqual(all.calls.filter { $0.party != nil }.map(\.message_id), ["898"])
        XCTAssertEqual(all.calls.first { $0.message_id == "900" }?.outgoing, true)
        XCTAssertEqual(CallHistoryFold.rows(all.calls).map(\.items.count), [1, 2, 1, 1, 1, 1], "Heisenberg's two missed calls are one row")
        let missed = try await service.page(cursor: nil, missed: true)
        XCTAssertEqual(missed.calls.map(\.message_id), ["742", "741", "899"])
        // The chat list words a record as the server lists it.
        // John's chat ends with a missed call (Ethan's with an invitation to a community).
        XCTAssertEqual(store.conversations.first { $0.id == "202" }?.last_service?.call?.reason, "missed")
        try await service.delete(messages: ["742"])
        let after = try await service.page(cursor: nil, missed: true)
        XCTAssertEqual(after.calls.map(\.message_id), ["741", "899"])
    }
}
