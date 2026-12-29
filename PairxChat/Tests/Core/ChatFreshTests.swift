import XCTest
@testable import PairxChatCore

/// An opened chat shows at once what the app already knows (ChatStore+Ahead.swift): what came live or with the list is in
/// its first frame, without a hole, and nothing is lost, doubled or read before it was seen.
@MainActor final class ChatFreshTests: ScriptedChatCase {
    private func ids(_ store: ChatStore) -> [Int] { store.messages.compactMap { Int($0.id) } }
    private func kept(_ store: ChatStore, _ id: String) -> [Int] { store.history.messages(id).compactMap { Int($0.id) } }
    /// Pages of 50 of a chat whose newest message is `last`, as the server gives them.
    private func pages(_ params: [String: Any], _ last: Int, first: Int = 1) -> [String: Any] {
        let chat = params["conversation_id"] as! String
        let end = (params["cursor"] as? String).flatMap { Int($0) }.map { $0 - 1 } ?? last
        guard end >= first else { return ["messages": [Any]()] }
        let start = max(first, end - 49)
        return page(start...end, chat, cursor: start > first ? String(start) : "")
    }
    private func requests(_ op: String = "messages", of chat: String) -> Int { server.log.filter { $0.op == op && $0.params["conversation_id"] as? String == chat }.count }
    private var reads: Int { server.count("read") }

    /// The newest message of each chat, as the server has them.
    private var tops: [String: Int] = [:]
    private var unread: [String: Int] = [:]
    private var marks: [String: Int] = [:]
    private func row(_ id: String, group: Bool = false) -> Conversation {
        var row = chat(id, group: group, unread: unread[id] ?? 0, pts: group ? tops[id] : nil, last: tops[id].map(String.init))
        row.last_at = Double(tops[id] ?? 0)
        row.read_id = marks[id].map(String.init)
        return row
    }
    private func serve(groups: Set<String> = []) {
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return ["conversations": self.tops.keys.sorted().map { self.json(self.row($0, group: groups.contains($0))) }]
            case "messages": return self.pages(params, self.tops[params["conversation_id"] as! String]!)
            case "difference":
                let from = Int(params["pts"] as! String)!, chat = params["conversation_id"] as! String, top = self.tops[chat]!
                return ["pts": String(top), "events": from < top ? ((from + 1)...top).map { ["kind": "message", "message": self.json(self.message($0, chat))] } : [], "more": false, "too_long": false]
            default: return [String: Any]()
            }
        }
    }
    /// A store on which chat 1 was opened, read and closed; chat 2 stands beside it.
    private func seen(groups: Set<String> = [], history: HistoryStorage = MemoryHistoryStorage()) async -> ChatStore {
        tops = tops.isEmpty ? ["1": 60, "2": 10] : tops
        serve(groups: groups)
        let store = await connected(history: history)
        await wait("all of it is kept") { self.tops.allSatisfy { self.kept(store, $0.key).last == $0.value } }
        store.open(id: "1"); await wait("open") { store.historyFresh && !store.loading }
        store.back(); await pause(0.05)
        return store
    }
    private func come(_ id: Int, _ chat: String, seq: Int, group: Bool = false) {
        tops[chat] = id; unread[chat, default: 0] += 1; marks[chat] = marks[chat] ?? id - 1
        server.push(arrives(message(id, chat), pts: group ? id : nil, seq: seq))
    }

    // MARK: It came live

    func testAMessageThatCameWhileTheChatWasClosedIsInItsFirstFrame() async {
        for group in [false, true] {
            tops = [:]; unread = [:]; marks = ["1": 60]
            let store = await seen(groups: group ? ["1"] : [])
            let asked = requests(of: "1"), read = reads
            come(61, "1", seq: 1, group: group); come(62, "1", seq: 2, group: group)
            await wait("the row") { store.conversations.first?.last_id == "62" }
            XCTAssertEqual(requests(of: "1"), asked, "nothing is asked for it")
            store.open(id: "1")
            XCTAssertEqual(ids(store).suffix(3), [60, 61, 62], "in the first frame, a group: \(group)")
            XCTAssertTrue(store.openedWhole); XCTAssertFalse(store.loading)
            XCTAssertEqual(reads, read, "shown is not read")
            await wait("fresh") { store.historyFresh }
            XCTAssertEqual(ids(store), Array(Set(ids(store))).sorted(), "in order, none twice")
            XCTAssertEqual(store.openedUnreadCount, 2)
            store.teardown()
        }
    }
    /// With the network gone the chat still opens with it, and after the app was closed too.
    func testItIsThereWithoutAConnectionAndAfterARestart() async {
        let disk = MemoryHistoryStorage()
        let store = await seen(history: disk)
        come(61, "1", seq: 1); await wait("the row") { store.conversations.first?.last_id == "61" }
        server.drop(); await wait("offline") { !store.connected }
        store.open(id: "1")
        XCTAssertEqual(ids(store).last, 61)
        store.back(); await store.history.flush(); store.teardown()
        let next = await make(history: disk)
        next.open(id: "1")
        XCTAssertEqual(ids(next).last, 61); XCTAssertEqual(ids(next), Array(ids(next)[0]...61), "no hole")
    }
    /// An event was missed: what comes after it is not put beside what is kept, as if nothing lay between.
    func testAMissedEventLeavesNoHole() async {
        let store = await seen()
        var held: ScriptedServer.Held?
        let answer = server.answer
        server.answer = { op, params in if op == "list" { held = .init(); return held }; return answer(op, params) }
        come(63, "1", seq: 5); await wait("the row") { store.conversations.first?.last_id == "63" }
        come(65, "1", seq: 7); await wait("a list is asked") { held != nil }
        XCTAssertFalse(kept(store, "1").contains(65), "61, 62 and 64 never came")
        store.open(id: "1")
        XCTAssertFalse(store.openedWhole)
        XCTAssertFalse(ids(store).contains(65))
        server.answer = answer; held?.go?(answer("list", [:])!)
        await wait("filled") { self.ids(store).suffix(6) == [60, 61, 62, 63, 64, 65] }
    }
    func testADeletedMessageLeavesWhatIsKept() async {
        let store = await seen()
        tops["1"] = 59
        server.push(["type": "changed", "event": "deleted", "conversation_id": "1", "message_id": "60", "seq": "1"])
        await wait("gone") { self.kept(store, "1").last == 59 }
        come(61, "1", seq: 2); await wait("the next one follows") { self.kept(store, "1").suffix(2) == [59, 61] }
    }

    // MARK: It came with the list

    func testAfterAReturnChatsWithNewsAreReadAheadFromTheTop() async {
        tops = Dictionary(uniqueKeysWithValues: (1...14).map { (String($0), 100 + $0) })
        serve()
        let store = await connected()
        await wait("the first ten") { self.server.count("messages") == ChatStore.aheadChats }
        server.drop(); await wait("away") { !store.connected }
        server.log = []; server.networkGone = false
        tops["14"] = 214; unread["14"] = 100; marks["14"] = 114; tops["13"] = 113 + 3
        await wait("back") { self.kept(store, "14").last == 214 && self.kept(store, "13").last == 116 }
        await pause(0.1)
        XCTAssertEqual(Set(server.log.filter { $0.op == "messages" }.prefix(2).compactMap { $0.params["conversation_id"] as? String }), ["13", "14"], "side by side")
        XCTAssertEqual(server.count("messages"), 2 + 1, "only the chats with news: 100 unread take the pages back to the first of them")
        XCTAssertEqual(kept(store, "14"), Array(115...214)); XCTAssertEqual(reads, 0)
        store.open(id: "14")
        XCTAssertTrue(store.openedWhole)
        XCTAssertTrue(ids(store).contains(115)); XCTAssertEqual(ids(store).last, 214)
        let first = ids(store).first
        await wait("fresh") { store.historyFresh && !store.loading }
        XCTAssertLessThanOrEqual(ids(store).first!, first!, "the page takes nothing away from under the reader")
        XCTAssertEqual(ids(store).last, 214)
    }
    /// Far more than is read ahead: what is kept stays with its old end, and the chat is filled as it opens.
    func testMoreUnreadThanIsKeptIsFilledWithoutAHole() async {
        let store = await seen()
        server.drop(); await wait("away") { !store.connected }
        tops["1"] = 660; unread["1"] = 600; marks["1"] = 60
        server.networkGone = false
        await wait("back") { store.connected && store.conversations.first?.last_id == "660" }; await pause(0.3)
        XCTAssertEqual(kept(store, "1").last, 60, "no hole is kept")
        store.open(id: "1")
        XCTAssertEqual(ids(store).last, 60); XCTAssertFalse(store.openedWhole)
        await wait("filled") { store.historyFresh && !store.loading }
        XCTAssertEqual(ids(store), Array(ids(store).first!...660)); XCTAssertTrue(ids(store).contains(61), "the first unread one")
    }
    /// The file keeps 80; after a restart a chat with 100 unread messages does not open at its bottom to jump afterwards.
    func testAShortHistoryDoesNotOpenAtTheWrongPlace() async {
        tops = ["1": 200, "2": 10]; unread = ["1": 100]; marks = ["1": 100]
        serve()
        let store = await connected()
        await wait("read ahead") { self.kept(store, "1").contains(101) }
        store.history.put("1", (121...200).map { message($0, "1") })
        store.open(id: "1")
        XCTAssertEqual(ids(store), []); XCTAssertTrue(store.loading)
        await wait("at the first unread one") { !store.loading }
        XCTAssertTrue(ids(store).contains(101)); XCTAssertEqual(ids(store).last, 200)
    }

    // MARK: Round trips

    /// The page goes with the list, not after its answer.
    func testTheListAndThePageAreAskedTogether() async {
        let store = await seen()
        await pause(0.05)
        var held: [ScriptedServer.Held] = []
        server.log = []
        server.answer = { _, _ in held.append(.init()); return held.last }
        store.open(id: "2")
        await wait("both") { held.count >= 2 }
        XCTAssertEqual(server.log.prefix(2).map(\.op).sorted(), ["list", "messages"])
    }
    /// Closing a chat reads the list; the next chat opened meanwhile does not wait for it.
    func testAChatOpenedDuringAPassIsAskedAtOnce() async {
        let store = await seen()
        await pause(0.05)
        var lists: [ScriptedServer.Held] = []
        let answer = server.answer
        server.log = []
        server.answer = { op, params in if op == "list" { lists.append(.init()); return lists.last }; return answer(op, params) }
        store.refresh(); await wait("a pass") { lists.count == 1 }
        store.open(id: "2")
        await wait("its page") { self.requests(of: "2") == 1 }
        XCTAssertEqual(lists.count, 1)
        server.answer = answer; lists[0].go?(answer("list", [:])!)
        await wait("fresh") { store.historyFresh }
        XCTAssertEqual(ids(store).last, 10)
    }
    /// The app comes back to an open group: the log is asked with the list.
    func testAnOpenGroupCatchesUpInOneRoundTrip() async {
        tops = ["1": 60, "2": 10]
        serve(groups: ["1"])
        let store = await connected()
        store.open(id: "1"); await wait("open") { store.historyFresh && !store.loading }; await pause(0.1)
        server.drop(); await wait("away") { !store.connected }
        tops["1"] = 63; server.networkGone = false; server.log = []
        let answer = server.answer
        server.answer = { op, params in op == "list" ? nil : answer(op, params) }
        await wait("the news, the list still on its way") { self.ids(store).last == 63 }
        XCTAssertEqual(ids(store), Array(ids(store).first!...63))
    }
    /// The list on its way was read before the mark: applied after it, it brought the badge of a chat just read back.
    func testTheMarkGoesAfterTheList() async {
        tops = ["1": 60, "2": 10]; unread = ["1": 2]; marks = ["1": 58]
        serve(groups: ["1"])
        let store = await connected()
        store.open(id: "1"); await wait("open") { store.historyFresh && !store.loading }; await pause(0.1)
        server.drop(); await wait("away") { !store.connected }
        store.seen(upTo: "60"); store.nearBottom(true); await pause(0.05)
        let answer = server.answer
        var held: ScriptedServer.Held?
        server.answer = { op, params in if op == "list" { held = held ?? .init(); return held }; return answer(op, params) }
        server.networkGone = false; server.log = []
        await wait("the log is read") { held != nil && self.requests("difference", of: "1") == 1 }; await pause(0.1)
        XCTAssertEqual(reads, 0, "it waits for the list")
        let old = answer("list", [:])!
        server.answer = answer; held?.go?(old)
        await wait("marked") { self.reads == 1 && store.conversations.first { $0.id == "1" }?.unread == 0 }
        await pause(0.1)
        XCTAssertEqual(store.conversations.first { $0.id == "1" }?.unread, 0); XCTAssertEqual(reads, 1)
    }
    /// The gateway reads requests side by side: the page may be from before an edit, and the list, with its place in the log,
    /// from after it. The edit's event, coming last, is still read.
    func testAPageOlderThanTheListLosesNothing() async {
        tops = ["1": 60, "2": 10]
        serve(groups: ["1"])
        let store = await connected()
        await wait("kept") { self.kept(store, "1").last == 60 }; await pause(0.05)
        let answer = server.answer
        var held: ScriptedServer.Held?, listed = false
        server.answer = { [unowned self] op, params in
            if op == "list" { listed = true; var row = self.row("1", group: true); row.pts = "61"; return self.list(row, self.row("2")) }
            if op == "messages", held == nil { held = .init(); return held }
            if op == "difference" {
                return ["pts": "61", "events": params["pts"] as? String == "60" ? [["kind": "edit", "message": self.json(self.message(60, "1", "правка"))]] : [], "more": false, "too_long": false]
            }
            return answer(op, params)
        }
        store.open(id: "1"); await wait("both are asked") { held != nil && listed }; await pause(0.05)
        held?.go?(answer("messages", ["conversation_id": "1"])!)
        await wait("open") { store.historyFresh && !store.loading }; await pause(0.1)
        XCTAssertEqual(store.messages.last?.text, "m60")
        server.push(["type": "changed", "event": "edited", "conversation_id": "1", "message_id": "60", "pts": "61", "seq": "1"])
        await wait("the edit") { store.messages.last?.text == "правка" }
    }
    /// The page is asked together with the list and waits for its answer: a vote taken meanwhile is newer than the page.
    func testAVoteWhileThePageWaitsForTheListStays() async {
        tops = ["1": 60, "2": 10]
        let store = await seen()
        var poll = Poll(id: "p", question: "?", options: [Poll.Option(text: "a"), Poll.Option(text: "b")])
        var asked = message(60, "1"); asked.poll = poll
        let answer = server.answer
        var held: ScriptedServer.Held?, holds = true
        server.answer = { [unowned self] op, params in
            switch op {
            case "list" where holds: held = ScriptedServer.Held(); return held
            case "messages": return ["messages": (11...59).map { self.json(self.message($0, "1")) } + [self.json(asked)], "next_cursor": "11"]
            case "vote_poll": poll.options[0].chosen = true; poll.options[0].voters = 1; poll.total_voters = 1; var row = self.message(60, "1"); row.poll = poll; return ["message": self.json(row)]
            default: return answer(op, params)
            }
        }
        store.history.put("1", store.history.messages("1").map { $0.id == "60" ? asked : $0 })
        server.log = []
        store.open(id: "1"); await wait("both are asked") { held != nil && self.requests(of: "1") == 1 }
        XCTAssertNotNil(store.messages.last?.poll, "opened from what is kept")
        store.vote("60", options: [0]); await wait("the vote") { store.messages.last?.poll?.total_voters == 1 }
        holds = false; held?.go?(answer("list", [:])!)
        await wait("fresh") { store.historyFresh }; await pause(0.05)
        XCTAssertEqual(store.messages.last?.poll?.options[0].chosen, true); XCTAssertEqual(store.messages.last?.poll?.total_voters, 1)
    }
    /// So is a message of mine whose answer came before the page was shown.
    func testAMessageSentWhileThePageWaitsForTheListStays() async {
        let store = await seen()
        let answer = server.answer
        var held: ScriptedServer.Held?, holds = true
        server.answer = { [unowned self] op, params in
            switch op {
            case "list" where holds: held = ScriptedServer.Held(); return held
            case "send": return ["message": self.json(self.message(61, "1", "привет", from: "1", key: params["client_message_id"] as? String))]
            default: return answer(op, params)
            }
        }
        server.log = []
        store.open(id: "1"); await wait("both are asked") { held != nil && self.requests(of: "1") == 1 }
        store.send("привет"); await wait("sent") { store.messages.last?.id == "61" }
        var lost = false
        let stop = store.observe { if store.messages.last?.id != "61" { lost = true } }
        holds = false; held?.go?(answer("list", [:])!)
        await wait("fresh") { store.historyFresh }; await pause(0.05); stop()
        XCTAssertFalse(lost); XCTAssertEqual(ids(store).last, 61)
    }
    // MARK: The page before the list

    /// The lists on their way, from `holdLists` on; everything else is answered as before.
    private var lists: [ScriptedServer.Held] = []
    private func holdLists() -> (String, [String: Any]) -> Any? {
        let answer = server.answer
        lists = []
        server.answer = { [unowned self] op, params in
            guard op == "list" else { return answer(op, params) }
            self.lists.append(.init())
            return self.lists.last
        }
        return answer
    }
    /// The list of every chat takes long on a slow network: the opened chat does not wait for it, its read mark does.
    func testTheOpenedPageDoesNotWaitForTheList() async {
        for group in [false, true] {
            tops = [:]; unread = [:]; marks = [:]
            let store = await seen(groups: group ? ["2"] : [])
            store.history.put("2", (1...8).map { message($0, "2") })
            let read = reads, answer = holdLists()
            store.open(id: "2")
            await wait("the page, a group: \(group)") { store.historyFresh && !store.loading && self.ids(store) == Array(1...10) }
            await pause(0.1)
            XCTAssertEqual(lists.count, 1, "the list is still on its way")
            XCTAssertEqual(reads, read, "the mark goes after the list: its count would come back with it")
            let asked = requests(of: "2")
            server.answer = answer; lists[0].go?(answer("list", [:])!)
            await wait("marked") { self.reads == read + 1 }; await pause(0.05)
            XCTAssertEqual(requests(of: "2"), asked, "the page is not read again")
            XCTAssertEqual(ids(store), Array(1...10))
            store.teardown()
        }
    }
    func testTheOpenedPageIsShownThoughTheListFails() async {
        for group in [false, true] {
            tops = [:]; unread = [:]; marks = [:]
            let store = await seen(groups: group ? ["2"] : [])
            store.history.put("2", (1...8).map { message($0, "2") })
            let answer = server.answer
            server.answer = { op, params in op == "list" ? ScriptedServer.Refusal(code: 503) : answer(op, params) }
            store.open(id: "2")
            await wait("the page, a group: \(group)") { store.historyFresh && !store.loading && self.ids(store) == Array(1...10) }
            await wait("the pass is still owed") { store.catchingUp }
            tops["2"] = 11; server.answer = answer
            await wait("the next pass", 6) { !store.catchingUp && self.ids(store) == Array(1...11) }
            store.teardown()
        }
    }
    /// A message that comes between the two answers, or while both are still to come, is shown at once and stays.
    func testAMessageBetweenThePageAndTheListIsNotLost() async {
        for group in [false, true] {
            for early in [false, true] {
                let what = "a group: \(group), before the page: \(early)"
                tops = [:]; unread = [:]; marks = [:]
                let store = await seen(groups: group ? ["1"] : [])
                store.history.put("1", [])
                let answer = holdLists(), old = answer("list", [:])!, page = answer("messages", ["conversation_id": "1"])!
                let holding = server.answer
                var held: ScriptedServer.Held?
                if early { server.answer = { op, params in if op == "messages", held == nil { held = .init(); return held }; return holding(op, params) } }
                store.open(id: "1")
                if early { await wait("both are asked") { held != nil && self.lists.count == 1 } } else { await wait("the page, \(what)") { store.historyFresh && !store.loading } }
                come(61, "1", seq: 1, group: group)
                await wait("its event") { store.conversations.first { $0.id == "1" }?.last_id == "61" }; await pause(0.05)
                held?.go?(page)
                await wait("shown, \(what)") { !store.loading && self.ids(store).last == 61 }
                XCTAssertEqual(ids(store), Array(11...61), what)
                XCTAssertEqual(lists.count, 1, "the list is still on its way, \(what)")
                var lost = false
                let stop = store.observe { if store.messages.last?.id != "61" { lost = true } }
                server.answer = answer; lists[0].go?(old)
                await pause(0.2); stop()
                XCTAssertFalse(lost, "an older list takes nothing away, \(what)")
                XCTAssertEqual(ids(store), Array(11...61), what)
                await wait("the next list, \(what)") { store.conversations.first { $0.id == "1" }?.last_id == "61" }
                store.teardown()
            }
        }
    }
    /// So is a deletion: neither the page nor the list, both read before it, brings the message back.
    func testADeletionBetweenThePageAndTheListStays() async {
        for group in [false, true] {
            for early in [false, true] {
                let what = "a group: \(group), before the page: \(early)"
                tops = [:]; unread = [:]; marks = [:]
                let store = await seen(groups: group ? ["1"] : [])
                var gone = false, held: ScriptedServer.Held?, list: ScriptedServer.Held?, holds = true
                let answer: (String, [String: Any]) -> Any? = { [unowned self] op, params in
                    switch op {
                    case "list":
                        var row = self.row("1", group: group)
                        if gone { row.last_id = "59" }
                        if group { row.pts = gone ? "61" : "60" }
                        return self.list(row, self.row("2"))
                    case "messages":
                        if let id = params["message_id"] as? String { return ["messages": gone && id == "60" ? [Any]() : [self.json(self.message(Int(id)!, "1"))]] }
                        return self.pages(params, gone ? 59 : 60)
                    case "difference":
                        let deletion: [String: Any] = ["kind": "delete", "message_ids": ["60"]]
                        return ["pts": gone ? "61" : "60", "events": gone && params["pts"] as? String == "60" ? [deletion] : [], "more": false, "too_long": false]
                    default: return [String: Any]()
                    }
                }
                server.answer = { op, params in
                    if op == "list", holds { list = .init(); return list }
                    if op == "messages", early, held == nil { held = .init(); return held }
                    return answer(op, params)
                }
                let oldList = answer("list", [:])!, oldPage = answer("messages", ["conversation_id": "1"])!
                store.open(id: "1")
                await wait("asked, \(what)") { list != nil && (early ? held != nil : store.historyFresh) }
                XCTAssertEqual(ids(store).last, 60)
                gone = true
                var frame: [String: Any] = ["type": "changed", "event": "deleted", "conversation_id": "1", "message_id": "60", "seq": "1"]
                if group { frame["pts"] = "61" }
                server.push(frame)
                await wait("gone, the list still on its way, \(what)") { self.ids(store).last == 59 }; await pause(0.05)
                var back = false
                let stop = store.observe { if store.messages.contains(where: { $0.id == "60" }) { back = true } }
                held?.go?(oldPage)
                await wait("the page, \(what)") { store.historyFresh }; await pause(0.05)
                holds = false; list?.go?(oldList)
                await pause(0.2); stop()
                XCTAssertFalse(back, what)
                XCTAssertEqual(ids(store), Array(ids(store).first!...59), what)
                store.teardown()
            }
        }
    }
    /// A group's list is newer than the page shown before it: what the log says between the two is read, though its event has
    /// not come yet.
    func testAnEditBetweenThePageAndTheListIsReadFromTheLog() async {
        let store = await seen(groups: ["1"])
        let answer = holdLists()
        store.open(id: "1"); await wait("the page") { store.historyFresh && !store.loading }
        XCTAssertEqual(store.messages.last?.text, "m60")
        server.answer = { [unowned self] op, params in
            guard op == "difference" else { return answer(op, params) }
            return ["pts": "61", "events": params["pts"] as? String == "60" ? [["kind": "edit", "message": self.json(self.message(60, "1", "правка"))]] : [], "more": false, "too_long": false]
        }
        var row = self.row("1", group: true); row.pts = "61"
        lists[0].go?(list(row, self.row("2")))
        await wait("the edit") { store.messages.last?.text == "правка" }
        XCTAssertEqual(ids(store).last, 60)
    }
    /// The log is read ahead of the events still on their way: a message as it was written, coming last, does not undo its edit
    /// or bring it back once deleted.
    func testALateMessageDoesNotUndoWhatTheLogTold() async {
        for deleted in [false, true] {
            tops = [:]; unread = [:]; marks = [:]
            let store = await seen(groups: ["1"])
            store.open(id: "1"); await wait("open") { store.historyFresh && !store.loading }; await pause(0.05)
            let answer = server.answer
            let first: [String: Any] = ["kind": "edit", "message": json(message(60, "1", "первая"))]
            let second: [String: Any] = ["kind": "message", "message": json(message(61, "1"))]
            let third: [String: Any] = deleted ? ["kind": "delete", "message_ids": ["61"]] : ["kind": "edit", "message": json(message(61, "1", "правка"))]
            server.answer = { [unowned self] op, params in
                switch op {
                case "list":
                    var row = self.row("1", group: true); row.pts = "63"; row.last_id = deleted ? "60" : "61"
                    return self.list(row, self.row("2"))
                case "difference": return ["pts": "63", "events": params["pts"] as? String == "60" ? [first, second, third] : [], "more": false, "too_long": false]
                default: return answer(op, params)
                }
            }
            let text = deleted ? "первая" : "правка"
            server.push(["type": "changed", "event": "edited", "conversation_id": "1", "message_id": "60", "pts": "61", "seq": "1"])
            await wait("the log") { store.messages.last?.text == text }; await pause(0.05)
            var undone = false
            let stop = store.observe { if store.messages.last?.text != text { undone = true } }
            server.push(arrives(message(61, "1"), pts: 62, seq: 2))
            server.push(["type": "changed", "event": deleted ? "deleted" : "edited", "conversation_id": "1", "message_id": "61", "pts": "63", "seq": "3"])
            await pause(0.2); stop()
            XCTAssertFalse(undone, "deleted: \(deleted)")
            XCTAssertEqual(store.messages.last?.text, text); XCTAssertEqual(ids(store).last, deleted ? 60 : 61)
            store.teardown()
        }
    }
    /// A chat opened during a pass whose list then fails: the page asked for it, older than what came since, is not the next pass's.
    func testAPageOlderThanAnEventIsNotTakenByTheNextPass() async {
        for group in [false, true] {
            tops = [:]; unread = [:]; marks = [:]
            let store = await seen(groups: group ? ["1"] : [])
            store.history.put("1", [])
            let answer = server.answer, old = answer("messages", ["conversation_id": "1"])!
            var asked: [ScriptedServer.Held] = [], pages: [ScriptedServer.Held] = []
            server.answer = { op, params in
                if op == "list" { asked.append(.init()); return asked.last }
                if op == "messages", params["conversation_id"] as? String == "1" { pages.append(.init()); return pages.last }
                return answer(op, params)
            }
            store.refresh(); await wait("a pass") { asked.count == 1 }
            store.open(id: "1"); await wait("its page") { pages.count == 1 }
            come(61, "1", seq: 1, group: group)
            await wait("its event") { store.conversations.first { $0.id == "1" }?.last_id == "61" }; await pause(0.05)
            asked[0].go?(ScriptedServer.Refusal(code: 503)); await wait("the list failed") { store.catchingUp }
            store.refresh(); await wait("the next pass, a group: \(group)") { asked.count == 2 && pages.count == 2 }
            pages[0].go?(old); await pause(0.05)
            XCTAssertFalse(store.historyFresh, "the old page is not shown")
            server.answer = answer
            asked[1].go?(answer("list", [:])!); pages[1].go?(answer("messages", ["conversation_id": "1"])!)
            await wait("shown, a group: \(group)") { store.historyFresh && !store.loading && self.ids(store).last == 61 }
            XCTAssertEqual(ids(store), Array(ids(store).first!...61))
            store.teardown()
        }
    }
    /// The page is from before a message, the list with the chat's place in the log from after it, and the connection goes before
    /// anything else is read: the next one goes on from before the message.
    func testAnEventDuringTheFirstPageOutlivesTheConnection() async {
        for group in [false, true] {
            tops = [:]; unread = [:]; marks = [:]
            let store = await seen(groups: group ? ["1"] : [])
            store.history.put("1", [])
            let answer = server.answer, old = answer("messages", ["conversation_id": "1"])!
            var asked: [ScriptedServer.Held] = [], pages: [ScriptedServer.Held] = []
            server.answer = { op, params in
                if op == "list" { asked.append(.init()); return asked.last }
                if op == "messages", params["conversation_id"] as? String == "1" { pages.append(.init()); return pages.last }
                return op == "difference" ? nil : answer(op, params)
            }
            // After a missed event the page waits for the list.
            server.push(arrives(message(11, "2"), seq: 1)); server.push(arrives(message(13, "2"), seq: 3)); tops["2"] = 13
            await wait("a pass") { asked.count == 1 }
            store.open(id: "1"); await wait("its page") { pages.count == 1 }
            come(61, "1", seq: 4, group: group)
            await wait("its event") { store.conversations.first { $0.id == "1" }?.last_id == "61" }; await pause(0.05)
            asked[0].go?(answer("list", [:])!); pages[0].go?(old)
            await wait("the page, a group: \(group)") { store.historyFresh && self.ids(store).contains(60) }
            await wait("the pass goes once more") { asked.count == 2 }
            server.drop(); await wait("away") { !store.connected }
            server.answer = answer; server.networkGone = false
            await wait("the message, a group: \(group)") { self.ids(store).last == 61 }
            XCTAssertEqual(ids(store), Array(ids(store).first!...61))
            store.teardown()
        }
    }
    /// After a missed event the row does not say how much is unread: the chat would open at its bottom and be read in passing.
    /// There the page waits for the list.
    func testThePageWaitsForTheListWhenTheRowIsOld() async {
        let store = await seen()
        store.history.put("1", [])
        let answer = holdLists(), read = reads, asked = requests(of: "1")
        server.push(arrives(message(11, "2"), seq: 1)); server.push(arrives(message(13, "2"), seq: 3))
        await wait("a list is asked") { self.lists.count == 1 }
        tops["1"] = 70; tops["2"] = 13; unread["1"] = 10; marks["1"] = 60
        store.open(id: "1"); await wait("its page") { self.requests(of: "1") == asked + 1 }; await pause(0.1)
        XCTAssertTrue(store.loading); XCTAssertFalse(store.historyFresh)
        server.answer = answer; lists[0].go?(answer("list", [:])!)
        await wait("open") { store.historyFresh && !store.loading }; await pause(0.05)
        XCTAssertEqual(store.openedUnreadCount, 10); XCTAssertEqual(ids(store).last, 70)
        XCTAssertEqual(reads, read, "nothing was read in passing")
    }
    /// A personal chat has no log: after a reconnect its page brings the news, and does not wait for the list either.
    func testAnOpenPersonalChatCatchesUpBeforeTheList() async {
        let store = await seen()
        store.open(id: "1"); await wait("open") { store.historyFresh && !store.loading }; await pause(0.1)
        server.drop(); await wait("away") { !store.connected }
        tops["1"] = 63; unread["1"] = 3; marks["1"] = 60
        let read = reads, answer = holdLists()
        server.networkGone = false
        await wait("the news, the list still on its way") { self.ids(store).last == 63 }; await pause(0.1)
        XCTAssertEqual(ids(store), Array(ids(store).first!...63)); XCTAssertEqual(lists.count, 1)
        XCTAssertEqual(reads, read, "the mark waits for the list")
        server.answer = answer; lists[0].go?(answer("list", [:])!)
        await wait("marked") { self.reads == read + 1 && store.conversations.first { $0.id == "1" }?.unread == 0 }
    }

    /// A chat left scrolled up within what is kept: the place in view is not taken away while its pages load.
    func testTheReadersPlaceStaysWhileThePageComes() async {
        tops = ["1": 200, "2": 10]
        let store = await seen()
        store.open(id: "1"); await wait("open") { store.historyFresh && !store.cursor.isEmpty }
        store.more(); await wait("older, and kept") { self.ids(store).count == 100 && self.kept(store, "1").contains(130) }
        store.back(); await pause(0.05)
        store.rememberReading(conversation: "1", thread: nil, message: "130", offset: 0)
        store.open(id: "1")
        XCTAssertTrue(ids(store).contains(130))
        var lost = false
        let stop = store.observe { if !store.messages.contains(where: { $0.id == "130" }) { lost = true } }
        await wait("fresh") { store.historyFresh && !store.loading }; stop()
        XCTAssertFalse(lost); XCTAssertEqual(ids(store).last, 200)
    }

    // MARK: From a push, on a bad connection

    /// The app was in the background, the push told of a message, and it is tapped before the connection is back.
    func testOpenedFromAPushWhileConnecting() async {
        let store = await seen()
        server.drop(); await wait("away") { !store.connected }
        tops["1"] = 64; unread["1"] = 4; marks["1"] = 60
        store.openConversation(id: "1")
        XCTAssertEqual(ids(store).last, 60, "what is known is there at once")
        XCTAssertFalse(store.openedWhole)
        server.log = []; server.networkGone = false
        await wait("the news") { self.ids(store).last == 64 && store.historyFresh }
        XCTAssertEqual(ids(store), Array(ids(store).first!...64))
        XCTAssertEqual(store.openedUnreadCount, 4)
        XCTAssertEqual(requests(of: "1"), 1, "one page, and not once more to read ahead")
    }
    /// The page is lost with the connection: what was shown stays, and the next connection brings the rest.
    func testAPageLostWithTheConnection() async {
        let store = await seen()
        come(61, "1", seq: 1); await wait("the row") { store.conversations.first?.last_id == "61" }
        let answer = server.answer, read = reads
        server.answer = { op, params in op == "messages" ? nil : answer(op, params) }
        store.open(id: "1"); await pause(0.05)
        server.drop(); await wait("away") { !store.connected }
        XCTAssertEqual(ids(store).last, 61); XCTAssertEqual(reads, read)
        tops["1"] = 63; server.answer = answer; server.networkGone = false
        await wait("the rest") { store.historyFresh && self.ids(store).last == 63 }
        XCTAssertEqual(ids(store), Array(ids(store).first!...63))
    }
}
