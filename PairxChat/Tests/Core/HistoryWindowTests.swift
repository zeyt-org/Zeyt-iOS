import XCTest
@testable import PairxChatCore

/// A part of the history away from its newest messages (ChatStore+Window.swift): one request opens it, it never passes for the
/// whole history, and nothing of it is kept or read out of order.
@MainActor final class HistoryWindowTests: ScriptedChatCase {
    private var top = 600, unread = 0, mark: Int?, group = false, tooLong = false
    private var gone: Set<Int> = [], texts: [Int: String] = [:]
    private var held: ScriptedServer.Held?
    /// Messages of mine and what they carry; what the server refuses; answers to my changes that wait for the test.
    private var mine: Set<Int> = [], marks: [Int: [Reaction]] = [:], refuses = false
    private var acts: [(held: ScriptedServer.Held, op: String, params: [String: Any])]?
    /// Pages around a message wait for the test.
    private var holds = false
    /// While it is not nil, what an open chat catches up by waits here.
    private var late: [(held: ScriptedServer.Held, op: String, params: [String: Any])]?

    private func ids(_ store: ChatStore) -> [Int] { store.messages.compactMap { Int($0.id) } }
    private var asked: [[String: Any]] { server.log.filter { $0.op == "messages" && $0.params["conversation_id"] as? String == "1" }.map(\.params) }
    private var reads: [String] { server.log.filter { $0.op == "read" }.compactMap { $0.params["message_id"] as? String } }

    /// The pages of `messages` as the design notes has them. A thread's messages are 1001 to 1300.
    private func history(_ params: [String: Any]) -> [String: Any] {
        let chat = params["conversation_id"] as! String, root = params["thread_id"] as? String
        let all = (root != nil ? Array(1001...1300) : Array(1...(chat == "1" ? top : 10))).filter { !gone.contains($0) }
        func number(_ key: String) -> Int? { (params[key] as? String).flatMap { Int($0) } }
        func answer(_ rows: [Int], newer: Bool) -> [String: Any] {
            var out: [String: Any] = ["messages": rows.reversed().map { id -> Any in
                var row = message(id, chat, texts[id], from: chat == "1" && mine.contains(id) ? "1" : "2"); row.thread_id = root
                if chat == "1" { row.reactions = marks[id] }
                return json(row)
            }]
            if let first = rows.first, first > all[0] { out["next_cursor"] = String(first) }
            if newer, let last = rows.last, last < all.last! { out["newer_cursor"] = String(last) }
            return out
        }
        func around(_ place: Int) -> [String: Any] { answer(Array(all.filter { $0 <= place }.suffix(25)) + Array(all.filter { $0 > place }.prefix(25)), newer: true) }
        if let one = number("message_id") { return answer(all.filter { $0 == one }, newer: false) }
        if let place = number("around_message_id") { return around(place) }
        if let after = number("after") { return answer(Array(all.filter { $0 > after }.prefix(50)), newer: true) }
        if params["from_unread"] as? Bool == true { return around(mark ?? 0) }
        let end = number("cursor") ?? Int.max
        return answer(Array(all.filter { $0 < end }.suffix(50)), newer: false)
    }
    private func serve(around: Bool = true) {
        if around { server.features.append("history_around") }
        server.features.append("threads")
        server.answer = { [unowned self] op, params in
            if self.late != nil, op == "difference" || op == "messages" && Set(params.keys).isDisjoint(with: ["around_message_id", "after", "message_id"]) {
                let held = ScriptedServer.Held(); self.late?.append((held, op, params)); return held
            }
            switch op {
            case "list":
                var one = self.chat("1", group: self.group, unread: self.unread, pts: self.group ? self.top : nil, last: String(self.top))
                one.last_at = 10; one.read_id = self.mark.map(String.init)
                return self.list(one, self.chat("2", last: "10"))
            case "messages":
                if self.holds, params["around_message_id"] != nil { let held = ScriptedServer.Held(); self.held = held; return held }
                return self.history(params)
            case "difference":
                if self.tooLong { return ["pts": String(self.top), "events": [Any](), "more": false, "too_long": true] }
                let from = Int(params["pts"] as! String)!
                return ["pts": String(self.top), "events": from < self.top ? ((from + 1)...self.top).map { ["kind": "message", "message": self.json(self.message($0, "1"))] } : [], "more": false, "too_long": false]
            case "send":
                self.top += 1
                return ["message": self.json(self.message(self.top, "1", params["text"] as? String, from: "1", key: params["client_message_id"] as? String))]
            case "react", "edit", "delete":
                if self.acts != nil { let held = ScriptedServer.Held(); self.acts?.append((held, op, params)); return held }
                return self.act(op, params)
            default: return [String: Any]()
            }
        }
    }
    private func act(_ op: String, _ params: [String: Any]) -> Any {
        if refuses { return ScriptedServer.Refusal(code: 403) }
        let id = Int(params["message_id"] as! String)!
        switch op {
        case "react": marks[id] = [Reaction(emoji: params["emoji"] as! String, count: 1, me: true)]
        case "edit": texts[id] = params["text"] as? String
        default: gone.insert(id)
        }
        return [String: Any]()
    }
    /// The answers that waited, and all that come after them.
    private func answerActs() {
        let waiting = acts ?? []
        acts = nil
        for one in waiting { one.held.go?(act(one.op, one.params)) }
    }
    private func settled(_ store: ChatStore) async { await wait("nothing waits") { store.wishes.isEmpty && !store.wishesGoing }; await pause(0.1) }
    private func change(_ store: ChatStore, react: Int, edit: Int, delete: [Int]) {
        store.react(String(react), emoji: "👍")
        guard let message = store.messages.first(where: { $0.id == String(edit) }) else { return XCTFail("no message \(edit)") }
        store.edit(message); XCTAssertTrue(store.send("правка"))
        delete.forEach { store.delete(String($0), forEveryone: false) }
    }
    private func assertChanged(_ rows: [Message], react: Int, edit: Int, _ changed: Bool, line: UInt = #line) {
        let reacted = rows.first { $0.id == String(react) }, edited = rows.first { $0.id == String(edit) }
        XCTAssertEqual(reacted?.reactions ?? [], changed ? [Reaction(emoji: "👍", count: 1, me: true)] : [], line: line)
        XCTAssertEqual(edited?.text, changed ? "правка" : "m\(edit)", line: line)
    }
    private func numbers(_ rows: [Message]?) -> [Int] { (rows ?? []).compactMap { Int($0.id) } }
    /// Chat 1 open at its newest page.
    private func opened(around: Bool = true, shows: Bool = true, history: HistoryStorage = MemoryHistoryStorage()) async -> ChatStore {
        serve(around: around)
        let store = await connected(history: history)
        store.showsWindows = shows
        await open(store, "1", shows: 50)
        server.log = []
        return store
    }
    /// And gone from there to message 100.
    private func away(history: HistoryStorage = MemoryHistoryStorage()) async -> ChatStore {
        let store = await opened(history: history)
        store.jump(to: "100"); await wait("there") { store.highlight == "100" && !store.jumpBusy }
        XCTAssertEqual(ids(store), Array(76...125)); XCTAssertNotNil(store.window)
        return store
    }
    private func deleted(_ id: Int, seq: Int) { gone.insert(id); server.push(["type": "changed", "event": "deleted", "conversation_id": "1", "message_id": String(id), "seq": String(seq)]) }

    // MARK: Jumps

    func testAFarJumpIsOneRequestAndNothingOfItIsKept() async {
        let disk = MemoryHistoryStorage(), store = await away(history: disk)
        XCTAssertEqual(asked.count, 1); XCTAssertEqual(asked.first?["around_message_id"] as? String, "100")
        XCTAssertEqual(store.cursor, "76"); XCTAssertFalse(store.canMarkRead())
        await pause(0.05); await store.history.flush()
        XCTAssertEqual(store.history.messages("1").compactMap { Int($0.id) }, Array(551...600), "the kept history is the newest one, without a hole")
        store.more(); await wait("older") { !store.moreBusy && self.ids(store).first == 26 }
        XCTAssertEqual(ids(store), Array(26...125))
    }
    /// A video is seen under the newest messages at the tap; ready later, it leaves the reader where they have gone since.
    func testAVideoSentBringsTheNewestMessagesAtTheTapAndNotOnceItIsReady() async throws {
        let store = await away(), key = "00000000-0000-4000-8000-000000000001"
        func video(_ bytes: Data) -> AlbumItemDraft {
            AlbumItemDraft(key: key, media: MediaDraft(id: "00000000-0000-4000-8000-000000000002", kind: .video, name: "video.mp4", size: 3_000_000,
                                                       metadata: AttachmentMetadata(width: 720, height: 1280, duration: 9), bytes: bytes), width: 720, height: 1280)
        }
        let prepared = try XCTUnwrap(store.prepareSend(items: [SendItem(.video)]))
        XCTAssertTrue(store.placeMedia([video(Data())], caption: "", grouped: false, using: prepared))
        XCTAssertNil(store.window); XCTAssertEqual(ids(store), Array(551...600))
        store.jump(to: "100"); await wait("there again") { store.window != nil && !store.jumpBusy }
        XCTAssertTrue(store.mediaMade(key, video(Data([1, 2, 3, 4, 5])), using: prepared))
        await wait("through the queue and sent") { self.server.count("send") == 1 && store.awaitingTurn.isEmpty && store.pending.isEmpty }
        XCTAssertNotNil(store.window, "the reader stays where they went"); XCTAssertEqual(ids(store), Array(76...125))
    }
    func testANearJumpJoinsTheHistory() async {
        let store = await opened()
        store.jump(to: "540"); await wait("there") { store.highlight == "540" }
        XCTAssertEqual(asked.count, 1); XCTAssertNil(store.window)
        XCTAssertEqual(ids(store), Array(516...600)); XCTAssertEqual(store.cursor, "516")
    }
    func testAMessageThatIsGoneMovesNothing() async {
        let store = await opened()
        gone = [100]
        store.jump(to: "100"); await wait("said") { !store.error.isEmpty }
        XCTAssertEqual(ids(store), Array(551...600)); XCTAssertNil(store.window)
    }
    /// A place far back is kept; the newest page is shown while the page around it is on its way.
    private func reaching() async -> ChatStore {
        serve(); holds = true
        let store = await connected()
        store.showsWindows = true
        store.rememberReading(conversation: "1", thread: nil, message: "100", offset: -24)
        store.placeWait = 0.1
        store.open(store.conversations[0])
        await wait("reaching") { self.held != nil && !store.messages.isEmpty }
        XCTAssertEqual(ids(store), Array(551...600)); XCTAssertTrue(store.loading)
        return store
    }
    func testAChatLeftFarBackOpensThere() async {
        let store = await reaching()
        held?.go?(history(["conversation_id": "1", "around_message_id": "100"]))
        await wait("there") { !store.loading }
        XCTAssertEqual(ids(store), Array(76...125)); XCTAssertNotNil(store.window)
        XCTAssertEqual(asked.filter { $0["around_message_id"] != nil }.count, 1, "asked once, however late it came")
    }
    /// Opens chat 1, left at `place`, and tells every history that was drawn on the way. `meanwhile` runs once the newest page
    /// was given and the page around the place is still held.
    private func openings(at place: String, thread: String? = nil, meanwhile: ((ChatStore) async -> Void)? = nil) async -> (store: ChatStore, drawn: [[Int]]) {
        serve()
        let store = await connected()
        store.showsWindows = true; store.placeWait = 3
        // The chats are read ahead right after the list: what is kept is there before the chat opens.
        if thread == nil, unread == 0 { await wait("read ahead") { !store.history.messages("1").isEmpty } }
        if thread != nil { await open(store, "1", shows: 50) }
        store.rememberReading(conversation: "1", thread: thread, message: place, offset: -24)
        server.log = []; holds = meanwhile != nil
        var drawn: [[Int]] = []
        let stop = store.observe { let now = self.ids(store); if !now.isEmpty, drawn.last != now { drawn.append(now) } }
        if let thread { store.openThread(ThreadInfo(conversation_id: "1", root_id: thread, title: "t", created_by: "2")) } else { store.open(store.conversations[0]) }
        if let meanwhile {
            await wait("asked") { self.held != nil }; await pause(0.1)
            await meanwhile(store)
        }
        await wait("open") { !store.loading && !store.messages.isEmpty }; await pause(0.1); stop()
        return (store, drawn)
    }
    func testTheNewestMessagesAreNotShownBeforeThePlace() async {
        let (store, drawn) = await openings(at: "100") { store in
            XCTAssertTrue(store.messages.isEmpty); XCTAssertTrue(store.loading)
            self.held?.go?(self.history(["conversation_id": "1", "around_message_id": "100"]))
        }
        XCTAssertEqual(drawn, [Array(76...125)]); XCTAssertNotNil(store.window)
        XCTAssertEqual(asked.count, 2, "both at once, each once")
        store.showNewest(); XCTAssertEqual(ids(store), Array(551...600))
    }
    func testAThreadOpensAtItsPlaceToo() async {
        let (_, drawn) = await openings(at: "1100", thread: "590")
        XCTAssertEqual(drawn, [[590], Array(1076...1125)], "the message it is about, then the place: never the newest page")
        XCTAssertTrue(asked.allSatisfy { $0["thread_id"] as? String == "590" })
    }
    func testAPlaceAboveManyUnreadMessagesIsShownAtOnce() async {
        unread = 400; mark = 200
        let (_, drawn) = await openings(at: "100")
        XCTAssertEqual(drawn, [Array(76...125)])
    }
    func testAPlaceAmongTheNewestMessagesWaitsForNothing() async {
        let (store, drawn) = await openings(at: "580")
        XCTAssertEqual(drawn, [Array(551...600)]); XCTAssertNil(store.window)
        XCTAssertTrue(asked.allSatisfy { $0["around_message_id"] == nil }, "it is among what is kept")
        // Nothing is kept of a thread: its place is asked for, and the newest page that has it does not wait.
        let (_, thread) = await openings(at: "1290", thread: "590") { _ in }
        XCTAssertEqual(thread, [[590], Array(1251...1300)])
    }
    func testARefusedPlaceDoesNotHoldTheChat() async {
        let (store, drawn) = await openings(at: "100") { _ in
            self.holds = false; self.gone = [100]
            self.held?.go?(ScriptedServer.Refusal(code: 403))
        }
        XCTAssertEqual(drawn, [Array(551...600)]); XCTAssertNil(store.window); XCTAssertEqual(store.error, "")
    }
    /// Deleted after the server read the page: it does not come back with it.
    func testAMessageDeletedWhileThePlaceWasOnItsWayStaysDeleted() async {
        let (store, _) = await openings(at: "100") { store in
            let page = self.history(["conversation_id": "1", "around_message_id": "100"])
            self.deleted(110, seq: 1); await self.pause(0.05)
            self.held?.go?(page)
        }
        XCTAssertEqual(ids(store), Array(76...125).filter { $0 != 110 })
    }
    func testAReaderWhoWentElsewhereMeanwhileKeepsWhatIsShown() async {
        let store = await reaching(), page = held
        store.stopReaching()
        XCTAssertFalse(store.loading)
        page?.go?(history(["conversation_id": "1", "around_message_id": "100"])); await pause(0.1)
        XCTAssertEqual(ids(store), Array(551...600)); XCTAssertNil(store.window)
        XCTAssertEqual(store.readingMark(conversation: "1", thread: nil)?.message, "100", "the list tells what is kept")
        // A tap on a reply goes at once, not after «подождите».
        holds = false
        store.jump(to: "300"); await wait("jumped") { store.highlight == "300" && !store.jumpBusy }
        XCTAssertEqual(ids(store), Array(276...325))
    }
    func testDownFromThereItBecomesTheWholeHistory() async {
        let store = await away()
        var pages = 0
        while store.window != nil, pages < 20 {
            let last = ids(store).last!
            store.moreNewer(); store.moreNewer()
            await wait("the next page") { !store.newerBusy }
            XCTAssertGreaterThan(ids(store).last!, last); pages += 1
            XCTAssertEqual(ids(store), Array(76...ids(store).last!), "never with a hole")
        }
        XCTAssertEqual(asked.filter { $0["after"] != nil }.count, 9, "each page once, up to the newest one already here")
        XCTAssertEqual(ids(store), Array(76...600)); XCTAssertEqual(store.cursor, "76")
        await pause(0.05)
        XCTAssertEqual(store.history.messages("1").compactMap { Int($0.id) }, Array(521...600))
    }
    func testAJumpBackToTheNewestAsksNothing() async {
        let store = await away()
        server.log = []
        store.jump(to: "580"); await wait("there") { store.highlight == "580" }
        XCTAssertEqual(asked.count, 0); XCTAssertNil(store.window); XCTAssertEqual(ids(store), Array(551...600))
    }
    func testAnotherChatOpenedMeanwhileGetsNothingOfIt() async {
        let store = await opened()
        holds = true
        store.jump(to: "100"); await wait("on its way") { self.held != nil }
        store.open(id: "2"); await wait("the other chat") { store.historyFresh && !store.loading }
        held?.go?(history(["conversation_id": "1", "around_message_id": "100"])); await pause(0.1)
        XCTAssertEqual(ids(store), Array(1...10)); XCTAssertNil(store.window)
        XCTAssertEqual(store.highlight, ""); XCTAssertEqual(store.error, "")
    }
    func testAThreadIsReadByItself() async {
        let store = await opened()
        store.openThread(ThreadInfo(conversation_id: "1", root_id: "590", title: "t", created_by: "2"))
        await wait("the thread") { self.ids(store) == Array(1251...1300) && !store.loading }
        server.log = []
        store.jump(to: "1100"); await wait("there") { store.highlight == "1100" && !store.jumpBusy }
        XCTAssertEqual(ids(store), Array(1076...1125))
        store.moreNewer(); await wait("below") { self.ids(store).last == 1175 }
        XCTAssertEqual(asked.count, 2); XCTAssertTrue(asked.allSatisfy { $0["thread_id"] as? String == "590" })
        store.back(); await wait("the chat again") { store.historyFresh && !store.loading }
        XCTAssertNil(store.window); XCTAssertEqual(ids(store), Array(551...600))
    }

    /// Without a connection the client knows no features: the jump waits for it and does not add a lone message to the part.
    func testAJumpFromAPartWithoutAConnectionWaitsForIt() async {
        let store = await away()
        server.log = []
        server.drop(); await wait("away") { !store.connected }
        store.jump(to: "300"); await pause(0.2)
        XCTAssertEqual(ids(store), Array(76...125)); XCTAssertNotNil(store.window)
        server.networkGone = false
        await wait("there") { store.highlight == "300" && !store.jumpBusy }
        XCTAssertEqual(ids(store), Array(276...325)); XCTAssertNotNil(store.window)
        XCTAssertTrue(asked.allSatisfy { $0["message_id"] == nil }); XCTAssertEqual(asked.filter { $0["around_message_id"] != nil }.count, 1)
    }
    /// Just after a reconnect the history ends where it was: a page newer than all of it does not follow it.
    func testAPageNewerThanTheHistoryWaitsUntilItCatchesUp() async {
        group = true
        let store = await opened()
        server.drop(); await wait("away") { !store.connected }
        top = 700; late = []; server.networkGone = false
        await wait("back") { store.connected }
        store.jump(to: "650")
        await wait("asked") { self.asked.contains { $0["around_message_id"] != nil } }; await pause(0.1)
        XCTAssertEqual(ids(store), Array(551...600), "601 to 624 are missing between the two"); XCTAssertEqual(reads.last ?? "600", "600")
        let waiting = late ?? []; late = nil
        for one in waiting { one.held.go?(server.answer(one.op, one.params)!) }
        await wait("there") { store.highlight == "650" && !store.jumpBusy }
        let shown = ids(store)
        XCTAssertEqual(shown, Array(shown[0]...shown.last!), "without a hole"); XCTAssertTrue(shown.contains(650))
    }
    func testRunsJoinOnlyWhereTheyOverlap() {
        let rows = { (range: ClosedRange<Int>) in range.map { self.message($0, "1") } }
        XCTAssertTrue(HistoryPaging.touches(rows(520...560), rows(551...600))); XCTAssertTrue(HistoryPaging.touches(rows(580...630), rows(551...600)))
        XCTAssertFalse(HistoryPaging.touches(rows(500...550), rows(551...600))); XCTAssertFalse(HistoryPaging.touches(rows(625...675), rows(551...600)))
        XCTAssertFalse(HistoryPaging.touches([], rows(551...600)))
    }

    // MARK: Meanwhile

    func testAnAnswerBegunInAPartStaysUntilItsMessageIsDeleted() async {
        let store = await away()
        store.replyTo(store.messages.first { $0.id == "110" }!); store.showNewest()
        store.messageChanged(id: "110", replacement: message(110, "1", "правка"))
        XCTAssertEqual(store.reply?.id, "110")
        store.messageChanged(id: "110", replacement: nil)
        XCTAssertNil(store.reply)
    }

    func testWhatComesWaitsAtTheNewestMessages() async {
        let store = await away()
        top = 601; server.push(arrives(message(601, "1"), seq: 1))
        await wait("counted") { store.newWhileAway == 1 }
        XCTAssertEqual(ids(store), Array(76...125)); XCTAssertEqual(store.conversations.first?.last_id, "601"); XCTAssertEqual(store.conversations.first?.unread, 1)
        await pause(0.05); XCTAssertEqual(reads, [])
        server.log = []
        store.showNewest()
        XCTAssertEqual(ids(store), Array(551...601), "at once"); XCTAssertEqual(asked.count, 0)
        await wait("read at the bottom") { self.reads.last == "601" }
    }
    func testEditsAndDeletionsReachBothParts() async {
        let store = await away()
        deleted(110, seq: 1); await wait("gone here") { !self.ids(store).contains(110) }
        XCTAssertNotNil(store.window, "a pass leaves the reader where they are")
        texts[112] = "правка"; server.push(["type": "changed", "event": "edited", "conversation_id": "1", "message_id": "112", "seq": "2"])
        await wait("edited here") { store.messages.first { $0.id == "112" }?.text == "правка" }
        deleted(590, seq: 3); await wait("gone there") { store.window?.attached.contains { $0.id == "590" } == false }
        XCTAssertEqual(ids(store), Array(76...125).filter { $0 != 110 })
        store.showNewest()
        // With one gone, the newest page the pass reads again may reach one message further back.
        let newest = ids(store)
        XCTAssertTrue([550, 551].contains(newest.first ?? 0)); XCTAssertEqual(newest, Array((newest.first ?? 0)...600).filter { $0 != 590 })
    }
    func testAMessageOfMineIsShownAfterTheNewest() async {
        let store = await away()
        XCTAssertTrue(store.send("слова"))
        await wait("sent") { store.window == nil && self.ids(store).last == 601 }
        XCTAssertEqual(ids(store), Array(551...601))
    }
    func testAForwardIntoTheOpenChatIsShownAfterTheNewest() async throws {
        let store = await away(), here = try XCTUnwrap(store.selected)
        store.forward(["100"], to: [here]) { _ in }
        await wait("the newest") { store.window == nil }
        XCTAssertEqual(Array(ids(store).prefix(50)), Array(551...600))
    }
    func testAReconnectKeepsThePlace() async {
        group = true
        let store = await away()
        server.drop(); await wait("away") { !store.connected }
        top = 602; server.networkGone = false
        await wait("caught up") { store.connected && store.window?.attached.last?.id == "602" }
        XCTAssertEqual(ids(store), Array(76...125))
        store.showNewest(); XCTAssertEqual(ids(store), Array(551...602))
    }
    func testAHistoryThatBeginsAgainLeavesThePlace() async {
        group = true
        let store = await away()
        tooLong = true; top = 700
        server.push(["type": "changed", "event": "pts", "conversation_id": "1", "pts": "700", "seq": "1"])
        await wait("again from the newest") { store.window == nil && self.ids(store).last == 700 }
        XCTAssertEqual(ids(store), Array(651...700))
    }

    // MARK: Many unread

    func testAChatWithManyUnreadOpensAtTheFirstOfThem() async {
        unread = 400; mark = 200
        serve()
        let store = await make(starts: false)
        store.showsWindows = true
        await store.start(); await wait("the list") { store.connected && !store.conversations.isEmpty && !store.loading }
        XCTAssertEqual(asked.count, 0, "not read ahead: it would not reach")
        store.open(id: "1"); await wait("open") { store.historyFresh && !store.loading }
        XCTAssertEqual(ids(store), Array(176...225)); XCTAssertEqual(store.openedUnreadCount, 400)
        XCTAssertEqual(asked.count, 2, "the newest page and this one, side by side"); XCTAssertEqual(asked.filter { $0["from_unread"] as? Bool == true }.count, 1)
        store.nearBottom(true); await pause(0.05)
        XCTAssertEqual(reads, [], "its end is not the chat's")

        store.seen(upTo: "210"); await wait("read so far") { self.reads == ["210"] && store.conversations.first?.unread == 390 }
        store.nearBottom(false)
        store.jump(to: "400"); await wait("further down") { store.highlight == "400" && !store.jumpBusy }
        store.seen(upTo: "405"); await pause(0.05)
        XCTAssertEqual(reads, ["210"], "nobody has seen 226 to 375")
        store.showNewest()
        XCTAssertEqual(ids(store), Array(551...600))
        store.seen(upTo: "560"); await pause(0.05); XCTAssertEqual(reads, ["210"])
        store.nearBottom(true); await wait("read at the bottom") { self.reads.last == "600" && store.conversations.first?.unread == 0 }
    }
    func testThePeekReadsOnePageToo() async {
        unread = 400; mark = 200
        serve()
        let store = await make(starts: false)
        store.showsWindows = true
        await store.start(); await wait("the list") { store.connected && !store.conversations.isEmpty && !store.loading }
        let page = await store.peekPage("1")
        XCTAssertEqual(page?.compactMap { Int($0.id) }, Array(176...225)); XCTAssertEqual(asked.count, 1); XCTAssertEqual(reads, [])
    }

    // MARK: My changes on their way (ChatStore+Wishes.swift)

    func testMyChangesInAPartAreTaken() async {
        mine = [101]
        let store = await away()
        acts = []
        change(store, react: 100, edit: 101, delete: [76, 102, 125])
        let left = Array(77...124).filter { $0 != 102 }
        XCTAssertEqual(ids(store), left, "at once"); assertChanged(store.messages, react: 100, edit: 101, true)
        await wait("they left") { self.acts?.isEmpty == false }
        answerActs(); await settled(store)
        XCTAssertNotNil(store.window); XCTAssertEqual(ids(store), left); assertChanged(store.messages, react: 100, edit: 101, true)
        XCTAssertTrue(store.loadedRows.allSatisfy { $0.wishedWords == nil && $0.wishedReactions == nil }); XCTAssertTrue(store.wishBase.isEmpty)
        XCTAssertEqual(numbers(store.window?.attached), Array(551...600)); XCTAssertEqual(store.error, "")
    }
    func testMyChangesInAPartAreRefused() async {
        mine = [101]
        let store = await away()
        refuses = true; acts = []
        change(store, react: 100, edit: 101, delete: [76, 102, 125])
        await wait("they left") { self.acts?.isEmpty == false }
        answerActs(); await settled(store)
        XCTAssertNotNil(store.window); XCTAssertEqual(ids(store), Array(76...125), "each is back in its place, the ends too")
        assertChanged(store.messages, react: 100, edit: 101, false)
        XCTAssertEqual(numbers(store.window?.attached), Array(551...600)); XCTAssertFalse(store.error.isEmpty)
    }
    /// Made among the newest messages, answered while those stand aside.
    func testMyChangesAmongTheNewestAreTakenAside() async {
        mine = [591]
        let store = await opened()
        acts = []
        change(store, react: 590, edit: 591, delete: [551, 592])
        store.jump(to: "100"); await wait("there") { store.highlight == "100" && !store.jumpBusy }
        let left = Array(552...600).filter { $0 != 592 }
        XCTAssertEqual(ids(store), Array(76...125)); XCTAssertEqual(numbers(store.window?.attached), left)
        answerActs(); await settled(store)
        // With two gone, the newest page read again may reach further back.
        XCTAssertEqual(ids(store), Array(76...125)); XCTAssertEqual(numbers(store.window?.attached).filter { $0 > 550 }, left)
        assertChanged(store.window?.attached ?? [], react: 590, edit: 591, true)
        store.showNewest()
        XCTAssertEqual(numbers(store.messages).filter { $0 > 550 }, left); assertChanged(store.messages, react: 590, edit: 591, true)
    }
    func testMyChangesAmongTheNewestAreRefusedAside() async {
        mine = [591]
        let store = await opened()
        refuses = true; acts = []
        change(store, react: 590, edit: 591, delete: [551, 592])
        store.jump(to: "100"); await wait("there") { store.highlight == "100" && !store.jumpBusy }
        answerActs(); await settled(store)
        XCTAssertEqual(ids(store), Array(76...125)); XCTAssertEqual(numbers(store.window?.attached), Array(551...600), "back where they were, the oldest too")
        assertChanged(store.window?.attached ?? [], react: 590, edit: 591, false)
        store.showNewest()
        XCTAssertEqual(ids(store), Array(551...600)); assertChanged(store.messages, react: 590, edit: 591, false)
    }
    /// The part was left for another: a refused deletion brings nothing in among messages it does not belong to.
    func testARefusedDeletionLeavesNoHoleInAnotherPart() async {
        let store = await away()
        refuses = true; acts = []
        store.delete("102", forEveryone: false)
        await wait("it left") { self.acts?.isEmpty == false }
        store.jump(to: "300"); await wait("there") { store.highlight == "300" && !store.jumpBusy }
        answerActs(); await settled(store)
        XCTAssertEqual(ids(store), Array(276...325)); XCTAssertEqual(numbers(store.window?.attached), Array(551...600))
        store.showNewest(); XCTAssertEqual(ids(store), Array(551...600))
    }

    // MARK: Without it

    /// A server without the feature, and a screen that cannot show a part: read page after page, as before.
    func testWithoutTheFeatureHistoryIsReadAsBefore() async {
        for (around, shows) in [(false, true), (true, false)] {
            server.features.removeAll { $0 == "history_around" }
            let store = await opened(around: around, shows: shows)
            store.jump(to: "100"); await wait("there") { store.highlight == "100" && !store.jumpBusy }
            XCTAssertEqual(ids(store), Array(51...600)); XCTAssertNil(store.window)
            XCTAssertTrue(asked.allSatisfy { $0["around_message_id"] == nil && $0["after"] == nil && $0["from_unread"] == nil })
            store.teardown()
        }
    }
}
