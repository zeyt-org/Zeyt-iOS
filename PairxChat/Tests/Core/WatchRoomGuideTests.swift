import XCTest
@testable import PairxChatCore

@MainActor
final class WatchRoomGuideTests: XCTestCase {
    private func headline(
        phase: WatchRoomPhase = .connected, hasPage: Bool = true, canChoosePage: Bool = false, hostName: String = "Anna",
        others: [String] = [], waitingFor: String? = nil, bufferingNames: [String] = [], pageLoading: Bool = false
    ) -> String {
        WatchRoomHeadline.text(
            phase: phase, hasPage: hasPage, canChoosePage: canChoosePage, hostName: hostName, others: others,
            waitingFor: waitingFor, bufferingNames: bufferingNames, pageLoading: pageLoading
        )
    }

    func testATroubleOfTheConnectionComesBeforeEverythingElse() {
        let expected: [(WatchRoomPhase, String)] = [
            (.connecting, Strings.Browser.watchConnecting),
            (.reconnecting, Strings.Browser.watchReconnecting),
            (.idle, Strings.Browser.watchClosedNotice),
            (.failed("x"), Strings.Browser.watchClosedNotice),
        ]
        for (phase, text) in expected {
            XCTAssertEqual(headline(phase: phase, hasPage: false, others: ["Bob"], bufferingNames: ["Bob"], pageLoading: true), text)
        }
    }

    func testARoomWithoutAPageSaysWhoChoosesIt() {
        XCTAssertEqual(headline(hasPage: false, canChoosePage: true, pageLoading: true), Strings.Browser.watchChoosePage)
        XCTAssertEqual(headline(hasPage: false, hostName: ""), Strings.Browser.watchChoosePage)
        XCTAssertEqual(headline(hasPage: false, others: ["Anna"]), Strings.Browser.watchHostChoosing("Anna"))
    }

    func testLoadingAndBufferingAreNamedWhileTheyLast() {
        XCTAssertEqual(headline(others: ["Bob"], pageLoading: true), Strings.Browser.watchSyncingPage)
        XCTAssertEqual(headline(others: ["Bob"], bufferingNames: ["Bob"]), Strings.Browser.watchBufferingOne("Bob"))
        XCTAssertEqual(headline(others: ["Bob", "Eve"], bufferingNames: ["Bob", "Eve"]), Strings.Browser.watchBufferingMany(2))
    }

    func testOtherwiseItSaysWhoIsHere() {
        XCTAssertEqual(headline(), Strings.Browser.watchWaitingGroup)
        XCTAssertEqual(headline(waitingFor: ""), Strings.Browser.watchWaitingGroup)
        XCTAssertEqual(headline(waitingFor: "Lucas"), Strings.Browser.watchWaitingOne("Lucas"))
        XCTAssertEqual(headline(others: ["Lucas"], waitingFor: "Lucas"), Strings.Browser.watchWithOne("Lucas"))
        XCTAssertEqual(headline(others: [""]), Strings.Browser.watchWithMany(2))
        XCTAssertEqual(headline(others: ["Bob", "Eve"]), Strings.Browser.watchWithMany(3))
    }

    // MARK: - Who else is here, and how one leaves

    private func joined(as me: String, host: String, members: [String], reconnecting: Set<String> = []) -> WatchRoomStore {
        let store = WatchRoomStore()
        store.handleIncoming([
            "type": "hello",
            "rev": 1,
            "server_time_ms": 1_000_000,
            "you": ["user_id": me, "name": "n\(me)"],
            "room": [
                "conversation_id": "42",
                "host_id": host,
                "host_name": "n\(host)",
                "control_mode": "host_only",
                "started_at_ms": 1,
                "participants": members.map {
                    ["user_id": $0, "name": "n\($0)", "joined_at_ms": 1, "reconnecting": reconnecting.contains($0)] as [String: Any]
                },
            ] as [String: Any],
        ])
        return store
    }

    func testOthersAreEveryoneButThisPersonTheOnesComingBackIncluded() {
        XCTAssertTrue(WatchRoomStore().others.isEmpty)
        let store = joined(as: "1", host: "1", members: ["1", "2", "3"], reconnecting: ["3"])
        XCTAssertEqual(store.others.map(\.userID), ["2", "3"])
    }

    func testOnlyAConnectedHostWithOthersIsAskedHowToLeave() {
        XCTAssertFalse(WatchRoomStore().exitNeedsChoice)
        XCTAssertTrue(joined(as: "1", host: "1", members: ["1", "2"]).exitNeedsChoice)
        XCTAssertTrue(joined(as: "1", host: "1", members: ["1", "2"], reconnecting: ["2"]).exitNeedsChoice)
        XCTAssertFalse(joined(as: "1", host: "1", members: ["1"]).exitNeedsChoice)
        XCTAssertFalse(joined(as: "2", host: "1", members: ["1", "2"]).exitNeedsChoice)

        let lost = joined(as: "1", host: "1", members: ["1", "2"])
        lost.handleDisconnect(closeCode: nil, reason: nil)
        XCTAssertEqual(lost.phase, .reconnecting)
        XCTAssertFalse(lost.exitNeedsChoice)
        lost.resetForAccountSwitch()
    }

    // MARK: - The demo's other person

    private let delay: TimeInterval = 0.05

    private func demo(_ chat: String = "chat-1") -> WatchRoomStore {
        let store = WatchRoomStore(preview: true)
        store.demoPeerDelay = delay
        start(store, chat)
        return store
    }

    private func start(_ store: WatchRoomStore, _ chat: String) {
        store.joinOrStart(conversationID: chat, conversationTitle: "Lucas", initialURL: URL(string: "https://zeyt.org"), initialTitle: "Zeyt")
    }

    /// Long enough for a peer that was going to come.
    private func wait() async { try? await Task.sleep(nanoseconds: UInt64(delay * 6 * 1_000_000_000)) }

    func testTheDemoRoomStartsAloneAndTheOtherComesOnce() async {
        let store = demo()
        var changes = 0
        store.onChange = { changes += 1 }
        XCTAssertEqual(WatchRoomStore(preview: true).demoPeerDelay, 3)
        XCTAssertTrue(store.others.isEmpty)
        XCTAssertFalse(store.exitNeedsChoice)
        XCTAssertEqual(store.status(for: "chat-1")?.viewersCount, 1)
        start(store, "chat-1")
        await wait()
        XCTAssertEqual(store.others.map(\.name), ["Lucas"])
        XCTAssertTrue(store.exitNeedsChoice)
        XCTAssertEqual(store.status(for: "chat-1")?.viewersCount, 2)
        XCTAssertEqual(changes, 1)
        await wait()
        XCTAssertEqual(changes, 1)
    }

    func testLeavingAloneEndsTheDemoRoomAndNobodyComesAfterwards() async {
        let store = demo()
        store.leave()
        var changes = 0
        store.onChange = { changes += 1 }
        await wait()
        XCTAssertNil(store.room)
        XCTAssertNil(store.status(for: "chat-1"))
        XCTAssertEqual(changes, 0)
    }

    func testNobodyComesToAnEndedRoomOrToAnotherAccount() async {
        for end in [{ (store: WatchRoomStore) in store.closeRoom() }, { $0.resetForAccountSwitch() }, { $0.configure(preview: false, ticketProvider: nil) }] {
            let store = demo()
            end(store)
            var changes = 0
            store.onChange = { changes += 1 }
            await wait()
            XCTAssertNil(store.room)
            XCTAssertNil(store.status(for: "chat-1"))
            XCTAssertEqual(changes, 0)
        }
    }

    func testStartingInAnotherChatLeavesTheFirstAndTheOtherComesOnlyToTheSecond() async {
        let store = demo()
        start(store, "chat-2")
        XCTAssertNil(store.status(for: "chat-1"))
        await wait()
        XCTAssertNil(store.status(for: "chat-1"))
        XCTAssertEqual(store.status(for: "chat-2")?.viewersCount, 2)
    }

    func testStartingAgainAfterLeavingWaitsAgainAndBringsOneOther() async {
        let store = demo()
        store.leave()
        start(store, "chat-1")
        XCTAssertTrue(store.others.isEmpty)
        await wait()
        XCTAssertEqual(store.others.count, 1)
    }
}
