import XCTest
@testable import PairxChatCore

@MainActor
final class WatchStartTests: XCTestCase {
    private func url(_ text: String) -> URL { URL(string: text)! }
    private func page(_ text: String) -> WatchStartPage { WatchStartPage(url: url(text)) }

    func testNothingIsChosenUntilThePersonChooses() {
        XCTAssertEqual(WatchStartChoice.of(text: "", picked: nil, engine: .google), .nothing)
        XCTAssertEqual(WatchStartChoice.of(text: "  \n", picked: nil, engine: nil), .nothing)
        XCTAssertEqual(WatchStartChoice.of(text: " ", picked: page("https://a.example/1"), engine: nil), .page(page("https://a.example/1")))
    }

    func testTypedTextIsALinkOrASearch() {
        XCTAssertEqual(WatchStartChoice.of(text: " youtube.com/watch?v=aB ", picked: nil, engine: nil), .page(page("https://youtube.com/watch?v=aB")))
        XCTAssertEqual(WatchStartChoice.of(text: "http://example.org", picked: nil, engine: nil), .page(page("https://example.org")))
        XCTAssertEqual(WatchStartChoice.of(text: "funny cats", picked: nil, engine: nil), .searchWithoutEngine)
        XCTAssertEqual(
            WatchStartChoice.of(text: "funny cats", picked: page("https://a.example/1"), engine: .duckDuckGo),
            .page(WatchStartPage(url: BrowserSearchEngine.duckDuckGo.searchURL(for: "funny cats")!))
        )
    }

    func testPagesTheOthersCannotOpenAreRefused() {
        for text in ["localhost:8080", "192.168.1.1", "10.0.0.2/admin", "http://router.local", "https://me:pw@example.org",
                     "https://example.org/" + String(repeating: "a", count: 2_100)] {
            XCTAssertEqual(WatchStartChoice.of(text: text, picked: nil, engine: .google), .unsupported, text)
        }
        XCTAssertFalse(WatchStart.canShare(url("http://[::1]/")))
        XCTAssertFalse(WatchStart.canShare(url("https://intranet/")))
        XCTAssertTrue(WatchStart.canShare(url("https://8.8.8.8/")))
        XCTAssertTrue(WatchStart.canShare(url("https://172.32.0.1/")))
        XCTAssertTrue(WatchStart.canShare(url("https://localnews.com/")))
    }

    func testOnlyARegularOpenPageIsOffered() {
        let tab = BrowserTab(url: url("https://a.example/film"), title: "Film")
        XCTAssertEqual(WatchStart.current(tab), WatchStartPage(url: tab.url!, title: "Film", tabID: tab.id))
        XCTAssertNil(WatchStart.current(BrowserTab(url: tab.url, isPrivate: true)))
        XCTAssertNil(WatchStart.current(BrowserTab()))
        XCTAssertNil(WatchStart.current(BrowserTab(url: url("http://localhost:3000"))))
        XCTAssertNil(WatchStart.current(nil))
    }

    func testRecentPagesComeOnceAndWithoutTheOpenOne() {
        let history = ["https://a.example/film", "https://b.example/", "https://b.example", "http://192.168.0.1/", "https://c.example/x", "https://d.example/"]
            .map { BrowserHistoryEntry(url: url($0), title: "") }
        let recent = WatchStart.recent(history, without: page("https://a.example/film"), limit: 2)
        XCTAssertEqual(recent.map(\.url.absoluteString), ["https://b.example/", "https://c.example/x"])
        XCTAssertEqual(recent.first?.title, "b.example")
        XCTAssertEqual(WatchStart.recent([], without: nil), [])
    }

    func testAnUnknownAnswerNeverLeadsToSharingAPage() {
        let summary = WatchRoomStatusSummary(conversationID: "7", hostID: "1", hostName: "Anna", viewersCount: 2, controlMode: .hostOnly, startedAtMs: 1)
        XCTAssertEqual(WatchStartStage.after(.active(summary)), .running)
        XCTAssertEqual(WatchStartStage.after(.none), .start)
        XCTAssertEqual(WatchStartStage.after(.unknown), .unreachable)
    }

    private func room(_ conversationID: String = "7", host: String = "1", people: [String] = ["1"]) -> WatchRoomSnapshot {
        WatchRoomSnapshot(
            conversationID: conversationID, conversationTitle: "Chat", rev: 1, hostID: host, hostName: "", controlMode: .hostOnly,
            url: nil, title: "", startedAtMs: 1, playback: nil,
            participants: people.map { WatchParticipant(userID: $0, name: $0, joinedAtMs: 1) }
        )
    }

    func testTheInviteWaitsForTheRoom() {
        let invite = WatchStartInvite(conversationID: "7")
        XCTAssertEqual(invite.step(phase: .connecting, room: nil, myUserID: ""), .wait)
        XCTAssertEqual(invite.step(phase: .reconnecting, room: nil, myUserID: ""), .wait)
        XCTAssertEqual(invite.step(phase: .connected, room: room(), myUserID: "1"), .send)
    }

    func testTheInviteIsForgottenWhenTheRoomDidNotStart() {
        let invite = WatchStartInvite(conversationID: "7")
        XCTAssertEqual(invite.step(phase: .idle, room: nil, myUserID: "1"), .drop)
        XCTAssertEqual(invite.step(phase: .failed("no"), room: nil, myUserID: "1"), .drop)
        XCTAssertEqual(invite.step(phase: .connected, room: room("8"), myUserID: "1"), .drop)
        XCTAssertEqual(invite.step(phase: .connected, room: room(host: "2", people: ["2", "1"]), myUserID: "1"), .drop)
        XCTAssertEqual(invite.step(phase: .connected, room: room(people: ["2"]), myUserID: "1"), .drop)
        XCTAssertEqual(invite.step(phase: .connected, room: room(), myUserID: ""), .drop)
    }

    /// The whole way through the store, with its owner's rule: forgotten after the first answer.
    func testOneInviteAcrossAReconnect() {
        let store = WatchRoomStore(preview: false)
        var invite: WatchStartInvite? = WatchStartInvite(conversationID: "7")
        var sent = 0
        store.onChange = {
            switch invite?.step(phase: store.phase, room: store.room, myUserID: store.myUserID) {
            case .send: invite = nil; sent += 1
            case .drop: invite = nil
            case .wait, nil: break
            }
        }
        store.joinOrStart(conversationID: "7", conversationTitle: "Chat", initialURL: url("https://a.example/"), initialTitle: "")
        XCTAssertEqual(sent, 0)
        let hello: [String: Any] = [
            "type": "hello", "rev": 1, "server_time_ms": 1_000, "you": ["user_id": "1", "name": "Me"],
            "room": ["conversation_id": "7", "host_id": "1", "host_name": "Me", "control_mode": "host_only", "url": "https://a.example/",
                     "title": "", "started_at_ms": 1, "participants": [["user_id": "1", "name": "Me", "joined_at_ms": 1]]] as [String: Any],
        ]
        store.handleIncoming(hello)
        XCTAssertEqual(sent, 1)
        store.handleIncoming(["type": "reconnect", "after_ms": 100])
        store.handleIncoming(hello)
        XCTAssertEqual(sent, 1)
        store.leave()
        XCTAssertEqual(sent, 1)
    }
}
