import XCTest
@testable import PairxChatCore

/// A community's channel on screen is a chat as any other, though it is no row of the list and has no log here.
@MainActor final class SectionChatTests: ScriptedChatCase {
    private var top = 20, gone: Set<Int> = [], mark: Int?
    /// How many times in a row the server does not take `section_watch`.
    private var refusals = 0
    private var pinned = [5], mentions: [String]? = ["18"]

    private func ids(_ store: ChatStore) -> [Int] { store.messages.compactMap { Int($0.id) } }
    /// Pages asked of the channel: the newest, the older and the one around the first unread message.
    private var asked: [[String: Any]] { server.log.filter { $0.op == "messages" && $0.params["conversation_id"] as? String == "41" }.map(\.params) }
    private func history(_ params: [String: Any]) -> [String: Any] {
        let all = (1...top).filter { !gone.contains($0) }
        func answer(_ rows: [Int], newer: Bool = false) -> [String: Any] {
            var out: [String: Any] = ["messages": rows.map { json(message($0, "41")) }, "next_cursor": ""]
            if let first = rows.first, first > all[0] { out["next_cursor"] = String(first) }
            if newer, let last = rows.last, last < all.last! { out["newer_cursor"] = String(last) }
            return out
        }
        if params["from_unread"] as? Bool == true {
            let place = mark ?? 0
            return answer(Array(all.filter { $0 <= place }.suffix(25)) + Array(all.filter { $0 > place }.prefix(25)), newer: true)
        }
        let end = (params["cursor"] as? String).flatMap { Int($0) } ?? Int.max
        return answer(Array(all.filter { $0 < end }.suffix(50)))
    }
    private func serve() {
        server.features += ["channels", "threads", "history_around"]
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return ["conversations": [self.json(self.chat("1"))], "spaces": [self.json(SpaceSummary(id: "40", title: "Club"))]] as [String: Any]
            case "messages": return params["conversation_id"] as? String == "41" ? self.history(params) : ["messages": [Any](), "next_cursor": ""]
            case "section_watch":
                guard params["watching"] as? Bool == true, self.refusals > 0 else { return [String: Any]() }
                self.refusals -= 1
                return ScriptedServer.Refusal(code: 503)
            case "pinned_messages": return ["messages": self.pinned.map { self.json(self.message($0, "41")) }]
            case "group_mentions":
                guard let mentions = self.mentions else { return ScriptedServer.Refusal(code: 404) }
                return ["message_ids": mentions]
            default: return [String: Any]()
            }
        }
    }
    private func enter(_ store: ChatStore, unread: Int = 0, mentions: Int = 0, slow: Int = 0) async {
        let section = SpaceSection(id: "41", type: "section", kind: "text", name: "general", slow_mode: slow, rights: SpaceRights.send, last_id: String(top),
                                   read_id: String(mark ?? top), unread_mentions: mentions, unread_count: unread)
        let space = Space(id: "40", title: "Club", sections: [section])
        store.keepSpace(space); store.openSection(space, section)
        await wait("the page") { store.historyFresh && !store.loading }
        await pause(0.05)
    }

    /// What came before the server knew that the channel is on screen came to nobody; an ordinary opening asks for one page.
    func testALateWatchReadsThePageAgain() async {
        serve()
        let store = await connected()
        await enter(store)
        XCTAssertEqual(asked.count, 1)
        store.back(); await pause(0.05)
        refusals = 1
        await enter(store)
        top = 21
        await wait("what was missed") { self.ids(store).last == 21 }
        // A hint about the channel on screen is a message that did not come whole.
        top = 22
        server.push(["type": "changed", "event": "space", "space_id": "40", "conversation_id": "41", "message_id": "22", "mention": false])
        await wait("what the hint is about") { self.ids(store).last == 22 }
    }

    func testAReconnectLeavesNothingDeletedInOlderPages() async {
        serve(); top = 120
        let store = await connected()
        await enter(store)
        store.more(); await wait("an older page") { store.messages.count == 100 && !store.moreBusy }
        store.nearBottom(false)
        server.drop(); await wait("away") { !store.connected }
        gone = [30]; top = 121; server.networkGone = false
        await wait("as the server has it") { store.connected && self.ids(store).last == 121 && !self.ids(store).contains(30) }
        XCTAssertTrue(ids(store).contains(22), "scrolled up, the reader keeps the place")
        XCTAssertEqual(ids(store), ids(store).sorted())
    }

    func testManyUnreadOpenAtTheFirstOfThemAndTheRestStaysUnread() async {
        serve(); top = 300; mark = 100
        let store = await connected()
        store.showsWindows = true
        await enter(store, unread: 200)
        XCTAssertEqual(ids(store), Array(76...125)); XCTAssertEqual(store.openedUnreadCount, 200)
        store.nearBottom(true); await pause(0.05)
        XCTAssertEqual(server.count("read"), 0, "its end is not the channel's")
        store.seen(upTo: "110")
        await wait("read so far") { self.server.log.last { $0.op == "read" }?.params["message_id"] as? String == "110" && store.selected?.unread == 190 }
    }

    func testPinsAndMentionsAreReadThoughNoListTellsOfThem() async {
        serve(); mark = 10
        let store = await connected()
        await enter(store, unread: 10, mentions: 1)
        await wait("both") { store.pins.map(\.id) == ["5"] && store.mentionQueue == ["18"] }
        pinned = [7, 5]
        server.push(["type": "changed", "event": "pts", "conversation_id": "41", "pts": "9"])
        await wait("someone's pin") { store.pins.map(\.id) == ["7", "5"] }
        // A server that gives a channel no mentions: no button and no error.
        store.back(); mentions = nil
        await enter(store, unread: 10, mentions: 1)
        XCTAssertTrue(store.mentionQueue.isEmpty); XCTAssertEqual(store.error, "")
    }

    func testTheDraftOutlivesTheAppAndSlowModeTheChannelLeft() async {
        serve()
        let disk = MemoryHistoryStorage(), store = await connected(history: disk)
        await enter(store, slow: 60)
        store.draft("half a tho")
        store.slowModeSent("41")
        store.back(); await pause(0.05)
        await enter(store, slow: 60)
        XCTAssertNotNil(store.selected.flatMap { SlowMode.wait($0, now: Date().timeIntervalSince1970) })
        await pause(0.05); await store.history.flush(); store.teardown()
        let again = await connected(history: disk)
        XCTAssertEqual(again.drafts["41"], "half a tho")
        // The first list and what is saved after it leave it there too.
        await pause(0.1); await again.history.flush()
        let kept = await HistoryCache(account: account, storage: disk).load()
        XCTAssertEqual(kept.drafts?["41"], "half a tho")
    }
}
