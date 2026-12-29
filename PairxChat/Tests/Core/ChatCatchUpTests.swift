import XCTest
@testable import PairxChatCore

/// Nothing between a page, the group's log and live events is lost, shown twice or brought back, and nothing is read again without need.
@MainActor final class ChatCatchUpTests: ScriptedChatCase {
    private func deleted(_ id: Int, _ chat: String, pts: Int, seq: Int) -> [String: Any] {
        ["type": "changed", "event": "deleted", "conversation_id": chat, "message_id": String(id), "pts": String(pts), "seq": String(seq)]
    }
    private func log(_ pts: Int, _ events: [[String: Any]]) -> [String: Any] { ["pts": String(pts), "events": events, "more": false, "too_long": false] }
    private func ids(_ store: ChatStore) -> [String] { store.messages.map(\.id) }

    // MARK: The chat is open, but the app is away

    /// The socket lives 20 s more after the app is put away. What comes then goes into no history, so the group's place in
    /// the log waits too.
    private func away(longer: Bool, _ event: [String: Any], _ change: [String: Any], page after: [Int]) async -> ChatStore {
        var pts = 5, left = false
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.chat("610", group: true, pts: pts, last: "20"))
            case "messages":
                if params["cursor"] != nil { return self.page(1...10, "610") }
                return ["messages": (left ? after : Array(11...20)).map { self.json(self.message($0, "610")) }, "next_cursor": "older"]
            case "difference": return self.log(pts, Int(params["pts"] as! String)! < pts ? [change] : [])
            default: return [String: Any]()
            }
        }
        let store = await connected()
        await open(store, "610", shows: 10)
        store.more(); await wait("older ones") { store.messages.count == 20 }
        store.setActive(false)
        store.enterBackground(linger: longer ? 0.3 : 5) {}
        pts = 6; left = true
        server.push(event)
        await pause(longer ? 0.6 : 0.2)
        XCTAssertEqual(store.connected, !longer)
        store.leaveBackground(); store.setActive(true)
        await wait("back") { store.connected }; await pause(0.4)
        return store
    }
    func testAMessageWhileAwayIsThereOnReturn() async {
        for longer in [true, false] {
            let store = await away(longer: longer, arrives(message(21, "610"), pts: 6, seq: 1), ["kind": "message", "message": json(message(21, "610"))], page: Array(11...21))
            XCTAssertEqual(ids(store), (1...21).map(String.init), "away longer than the socket: \(longer)")
            store.teardown()
        }
    }
    func testADeletionWhileAwayReachesTheOlderPagesToo() async {
        for longer in [true, false] {
            let store = await away(longer: longer, deleted(5, "610", pts: 6, seq: 1), ["kind": "delete", "message_ids": ["5"]], page: Array(11...20))
            XCTAssertFalse(ids(store).contains("5"), "away longer than the socket: \(longer)")
            store.teardown()
        }
    }

    // MARK: A full pass

    /// A pass retried after a failure reads the newest page only: the log still says what happened in the older ones.
    func testAFullPassDoesNotSkipTheLog() async {
        var pts = 5, failing = false
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return failing ? ScriptedServer.Refusal(code: 503) as Any : self.list(self.chat("110", group: true, pts: pts, last: "20"))
            case "messages": return params["cursor"] != nil ? self.page(1...10, "110") : self.page(11...20, "110", cursor: "older")
            case "difference": return self.log(6, Int(params["pts"] as! String)! < 6 ? [["kind": "delete", "message_ids": ["5"]]] : [])
            default: return [String: Any]()
            }
        }
        let store = await connected()
        await open(store, "110", shows: 10)
        store.more(); await wait("older ones") { store.messages.count == 20 }
        failing = true; server.drop(); await wait("offline") { !store.connected }
        pts = 6; server.networkGone = false
        await wait("back") { store.connected }; await pause(0.2)
        failing = false
        await wait("the deletion", 5) { !self.ids(store).contains("5") }
        XCTAssertEqual(store.messages.count, 19)
    }
    /// A log that cannot be read is asked again, not for ever, and the newest page is read meanwhile.
    func testAFailingLogIsGivenUpAfterAWhile() async {
        var broken = true
        server.answer = { [unowned self] op, _ in
            switch op {
            case "list": return self.list(self.chat("111", group: true, pts: 6, last: "20"))
            case "messages": return self.page(11...20, "111")
            case "difference": return broken ? ScriptedServer.Refusal(code: 500) as Any : self.log(6, [])
            default: return [String: Any]()
            }
        }
        let store = await connected()
        await open(store, "111", shows: 10)
        store.sync?.logPause = 20_000_000
        server.push(deleted(5, "111", pts: 9, seq: 1))
        await pause(1)
        XCTAssertEqual(server.count("difference"), 4, "the first time and three more")
        let passes = server.count("messages")
        await pause(0.4)
        XCTAssertEqual(server.count("messages"), passes, "and quiet after that")
        broken = false
    }

    /// More came than a page holds while the connection was away, and one more while the pass reads: the hole before it is
    /// filled, not taken for the history's place.
    func testAMessageDuringTheCatchUpLeavesNoHole() async {
        for group in [false, true] {
            var last = 10, held: ScriptedServer.Held?, holding = false
            server.networkGone = false
            server.answer = { [unowned self] op, params in
                switch op {
                case "list": return self.list(self.chat("700", group: group, pts: group ? last : nil, last: String(last)))
                case "messages":
                    let before = (params["cursor"] as? String).flatMap { Int($0) } ?? last + 1, first = max(1, before - 6)
                    let page = self.page(first...(before - 1), "700", cursor: first > 1 ? String(first) : "")
                    if holding, params["cursor"] == nil { holding = false; held = .init(); held?.go = nil; let now = held!; Task { await self.pause(0.15); now.go?(page) }; return now }
                    return page
                case "difference":
                    let from = Int(params["pts"] as! String)!
                    return self.log(last, from < last ? ((from + 1)...last).map { ["kind": "message", "message": self.json(self.message($0, "700"))] } : [])
                default: return [String: Any]()
                }
            }
            let store = await connected()
            await open(store, "700", shows: 6)
            store.more(); await wait("older") { store.messages.count == 10 }
            server.drop(); await wait("offline") { !store.connected }
            last = 24; server.networkGone = false; holding = true
            await wait("back") { store.connected }; await pause(0.05)
            last = 25
            server.push(arrives(message(25, "700"), pts: group ? 25 : nil, seq: 1))
            await wait("whole, a group: \(group)") { self.ids(store) == (1...25).map(String.init) }
            store.teardown()
        }
    }

    /// A page asked before a deletion and answered after it does not bring the message back, nor the words before an edit.
    func testAPageReadMeanwhileBringsNothingBack() async {
        var pts = 5, held: ScriptedServer.Held?, holding = false
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.chat("710", group: true, pts: pts, last: "20"))
            case "messages":
                if holding { holding = false; held = .init(); return held }
                return held == nil ? self.page(11...20, "710") : nil   // the pass after it gets no answer
            case "difference": return self.log(7, [["kind": "delete", "message_ids": ["15"]], ["kind": "edit", "message": self.json(self.message(16, "710", "правка"))]])
            default: return [String: Any]()
            }
        }
        let store = await connected()
        await open(store, "710", shows: 10)
        holding = true
        store.refresh(); await wait("the page is asked") { held != nil }
        pts = 7
        server.push(["type": "changed", "event": "pts", "conversation_id": "710", "pts": "7", "seq": "1"])
        await wait("deleted") { !self.ids(store).contains("15") }
        held?.go?(page(11...20, "710")); await pause(0.2)
        XCTAssertFalse(ids(store).contains("15")); XCTAssertEqual(store.messages.first { $0.id == "16" }?.text, "правка")
    }

    /// An edit that comes while the list is read after the one before it: the log is read again, not left until the chat's next
    /// event — whether the list was made before that edit or after it.
    func testAnEditDuringTheListAfterACatchUpIsShown() async {
        for late in [true, false] {
            var pts = 10, texts = [1: "a", 2: "b"], events: [[String: Any]] = [], holding = false
            let held = ScriptedServer.Held()
            server.networkGone = false
            server.answer = { [unowned self] op, params in
                switch op {
                case "list":
                    if holding { holding = false; held.go = nil; return held }
                    return self.list(self.chat("1", group: true, pts: pts, last: "2"))
                case "messages": return ["messages": [1, 2].map { self.json(self.message($0, "1", texts[$0])) }]
                case "difference": return self.log(pts, Array(events.dropFirst(Int(params["pts"] as! String)! - 10)))
                default: return [String: Any]()
                }
            }
            func edit(_ id: Int, _ text: String, seq: Int) {
                texts[id] = text; pts += 1; events.append(["kind": "edit", "message": json(message(id, "1", text))])
                server.push(["type": "changed", "event": "edited", "conversation_id": "1", "message_id": String(id), "seq": String(seq), "pts": String(pts)])
            }
            let store = await connected()
            await open(store, "1", shows: 2)
            holding = true
            edit(1, "a2", seq: 1); await wait("the list is asked") { held.go != nil }
            edit(2, "b2", seq: 2); await pause(0.05)
            held.go?(list(chat("1", group: true, pts: late ? 11 : 12, last: "2")))
            await wait("both") { store.messages.map(\.text) == ["a2", "b2"] }
            store.teardown()
        }
    }
    /// The log reached no further, and the pass that was to read the chat whole did not come through: a new connection still
    /// reads it whole.
    func testAWholeReadingOwedOutlivesTheConnection() async {
        var pts = 10, failing = false, gone = false
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return failing ? ScriptedServer.Refusal(code: 503) as Any : self.list(self.chat("2", group: true, pts: pts, last: "20"))
            case "messages":
                if params["cursor"] != nil { return gone ? self.page(2...10, "2") : self.page(1...10, "2") }
                return self.page(11...20, "2", cursor: "older")
            case "difference": failing = true; return ["pts": String(pts), "events": [Any](), "more": false, "too_long": true]
            default: return [String: Any]()
            }
        }
        let store = await connected()
        await open(store, "2", shows: 10)
        store.more(); await wait("older") { store.messages.count == 20 }
        pts = 12_000; gone = true
        server.push(deleted(1, "2", pts: 12_000, seq: 1)); await wait("too long") { failing }; await pause(0.05)
        server.drop(); await wait("offline") { !store.connected }
        failing = false; server.networkGone = false
        await wait("read whole") { store.connected && self.ids(store) == (11...20).map(String.init) }
        store.more(); await wait("older again") { store.messages.count == 19 }
        XCTAssertEqual(ids(store).first, "2")
    }
    /// An older page asked before a deletion and answered after it does not bring the message back.
    func testAnOlderPageBringsNothingBack() async {
        var held: ScriptedServer.Held?
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.chat("3", group: true, pts: 5, last: "20"))
            case "messages":
                guard params["cursor"] != nil else { return self.page(11...20, "3", cursor: "older") }
                held = .init(); return held
            case "difference": return self.log(6, [["kind": "delete", "message_ids": ["4"]]])
            default: return [String: Any]()
            }
        }
        let store = await connected()
        await open(store, "3", shows: 10)
        store.more(); await wait("asked") { held != nil }
        server.push(deleted(4, "3", pts: 6, seq: 1)); await wait("the log") { self.server.count("difference") == 1 }; await pause(0.05)
        held?.go?(page(1...10, "3"))
        await wait("older") { store.messages.count > 10 }
        XCTAssertEqual(ids(store), (1...20).filter { $0 != 4 }.map(String.init))
    }

    // MARK: Opening

    /// The place a chat was left at is far up: a message that comes while the pages to it load is shown.
    func testAMessageWhileTheChatReachesBackIsShown() async {
        var held: ScriptedServer.Held?
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.chat("400", group: true, pts: 5, last: "20"))
            case "messages":
                guard params["cursor"] != nil else { return self.page(11...20, "400", cursor: "older") }
                held = .init(); return held
            default: return [String: Any]()
            }
        }
        let store = await connected()
        store.rememberReading(conversation: "400", thread: nil, message: "5", offset: 0)
        store.open(store.conversations[0])
        await wait("reaching") { held != nil }
        server.push(arrives(message(21, "400"), pts: 6, seq: 1)); await pause(0.1)
        held?.go?(page(1...10, "400"))
        await wait("shown") { !store.loading }
        XCTAssertEqual(ids(store), (1...21).map(String.init))
    }
    /// An event of another group reads the list; that says nothing of the chat whose page is still on its way.
    func testAnotherGroupsEventDoesNotEndTheOpening() async {
        var held: ScriptedServer.Held?, holding = false
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.chat("300", group: true, pts: 5, last: "20"), self.chat("301", group: true, pts: 7, last: "30"))
            case "messages":
                if params["cursor"] != nil { return self.page(1...10, "300") }
                if holding { held = .init(); return held }
                return ["messages": [Any]()]
            default: return [String: Any]()
            }
        }
        let store = await connected()
        store.rememberReading(conversation: "300", thread: nil, message: "5", offset: 0)
        holding = true
        store.open(store.conversations.first { $0.id == "300" }!)
        await wait("the page is asked") { held != nil }
        server.push(arrives(message(31, "301"), pts: 8, seq: 1)); await pause(0.2)
        XCTAssertTrue(store.loading); XCTAssertFalse(store.historyFresh)
        holding = false
        held?.go?(page(11...20, "300", cursor: "older"))
        await wait("shown") { !store.loading }
        XCTAssertEqual(ids(store).first, "1", "it opens where it was left")
    }

    // MARK: Jumps

    /// What was deleted or edited while a far jump loads its pages stays so.
    func testAFarJumpBringsNothingBack() async {
        var held: ScriptedServer.Held?
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.chat("500", group: true, pts: 5, last: "20"))
            case "messages":
                if params["cursor"] != nil { held = .init(); return held }
                if let id = params["message_id"] as? String { return self.page(Int(id)!...Int(id)!, "500") }
                return self.page(11...20, "500", cursor: "older")
            case "difference": return self.log(7, [["kind": "delete", "message_ids": ["15"]], ["kind": "edit", "message": self.json(self.message(16, "500", "правка"))]])
            default: return [String: Any]()
            }
        }
        let store = await connected()
        await open(store, "500", shows: 10)
        store.jump(to: "3"); await wait("on its way") { held != nil }
        server.push(["type": "changed", "event": "pts", "conversation_id": "500", "pts": "7", "seq": "1"])
        await wait("deleted") { !self.ids(store).contains("15") }
        held?.go?(page(1...10, "500"))
        await wait("there") { store.highlight == "3" }
        XCTAssertEqual(ids(store), (1...20).filter { $0 != 15 }.map(String.init))
        XCTAssertEqual(store.messages.first { $0.id == "16" }?.text, "правка")
    }

    // MARK: Read marks

    private func serveReading(unread: Int, group: Bool = true) {
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.chat("200", group: group, unread: unread, pts: group ? 5 : nil, last: "12"), self.chat("201"))
            case "messages": return params["conversation_id"] as? String == "200" ? self.page(11...12, "200") : ["messages": [Any]()]
            case "difference": return self.log(5, [])
            default: return [String: Any]()
            }
        }
    }
    func testAGroupReadWithoutAConnectionIsMarkedOnceItIsBack() async {
        serveReading(unread: 2)
        let store = await connected()
        await open(store, "200", shows: 2)
        XCTAssertEqual(server.count("read"), 0, "it opened at the first unread message")
        server.drop(); await wait("offline") { !store.connected }
        store.seen(upTo: "12"); store.nearBottom(true); await pause(0.05)
        server.networkGone = false
        await wait("marked") { self.server.log.contains { $0.op == "read" && $0.params["message_id"] as? String == "12" } }
        await wait("its answer") { store.conversations.first { $0.id == "200" }?.unread == 0 }
        await pause(0.3)
        XCTAssertEqual(store.conversations.first { $0.id == "200" }?.unread, 0, "and no list read before it brings the count back")
        XCTAssertEqual(server.count("read"), 1)
    }
    /// Read without a connection and left before it came back: the mark is not lost with the screen.
    func testTheMarkOfAChatLeftMeanwhileGoesToo() async {
        for group in [true, false] {
            serveReading(unread: 2, group: group); server.networkGone = false; server.log = []
            let store = await connected()
            await open(store, "200", shows: 2)
            server.drop(); await wait("offline") { !store.connected }
            store.seen(upTo: "12"); await pause(0.05)
            store.back()
            server.networkGone = false
            await wait("marked") { self.server.log.contains { $0.op == "read" && $0.params["conversation_id"] as? String == "200" && $0.params["message_id"] as? String == "12" } }
            await pause(0.2)
            XCTAssertEqual(server.count("read"), 1)
            store.teardown()
        }
    }
    func testARefusedMarkOfAChatLeftIsNotAskedForEver() async {
        serveReading(unread: 2)
        let serve = server.answer
        server.answer = { op, params in op == "read" ? ScriptedServer.Refusal(code: 403) : serve(op, params) }
        let store = await connected()
        await open(store, "200", shows: 2)
        server.drop(); await wait("offline") { !store.connected }
        store.seen(upTo: "12"); await pause(0.05); store.back()
        server.networkGone = false
        await wait("asked") { self.server.count("read") == 1 }
        store.refresh(); await pause(0.3); store.refresh(); await pause(0.3)
        XCTAssertEqual(server.count("read"), 1)
    }

    /// One chat's mark that keeps failing holds neither the others' nor the pass.
    func testAMarkThatFailsHoldsNoOther() async {
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.chat("210"), self.chat("211"))
            case "messages": return self.page(11...12, params["conversation_id"] as! String)
            case "read": return params["conversation_id"] as? String == "210" ? ScriptedServer.Refusal(code: 503) as Any : [String: Any]()
            default: return [String: Any]()
            }
        }
        let store = await connected()
        store.open(store.conversations.first { $0.id == "210" }!)
        await wait("shown, whatever the mark says") { !store.loading && store.messages.count == 2 && !store.catchingUp }
        store.open(store.conversations.first { $0.id == "211" }!)
        await wait("the other's goes") { self.server.log.contains { $0.op == "read" && $0.params["conversation_id"] as? String == "211" } }
    }

    // MARK: Nothing in vain

    func testReadMarksCostNoPass() async {
        for group in [false, true] {
            server.log = []
            server.answer = { [unowned self] op, _ in
                switch op {
                case "list": return self.list(self.chat("620", group: group, pts: group ? 5 : nil, last: "20"))
                case "messages": return self.page(11...20, "620")
                case "difference": return self.log(9, [])
                default: return [String: Any]()
                }
            }
            let store = await connected()
            await open(store, "620", shows: 10)
            let read = { (reader: String, id: String, pts: Int, seq: Int) -> [String: Any] in
                var frame: [String: Any] = ["type": "changed", "event": "read", "conversation_id": "620", "reader_id": reader, "read_id": id, "seq": String(seq)]
                if group { frame["pts"] = String(pts) }
                return frame
            }
            server.push(arrives(message(21, "620"), pts: group ? 6 : nil, seq: 1)); await wait("read here") { self.server.log.last?.op == "read" }; await pause(0.05)
            server.log = []
            server.push(read("1", "21", 7, 2)); await pause(0.1)
            server.push(read("2", "21", 8, 3)); await pause(0.1)
            server.push(arrives(message(22, "620"), pts: group ? 9 : nil, seq: 4)); await pause(0.2)
            XCTAssertEqual(server.log.map(\.op), ["read"], "only the mark of the new message; a group: \(group)")
            XCTAssertEqual(store.messages.last?.id, "22")
            // My mark made on another device, and a missed event, still bring the list.
            server.log = []
            server.push(read("1", "30", 10, 5)); await pause(0.2)
            XCTAssertTrue(server.log.contains { $0.op == "list" })
            server.log = []
            server.push(read("2", "30", 11, 9)); await pause(0.2)
            XCTAssertTrue(server.log.contains { $0.op == "list" }, "three events were missed before it")
            store.teardown()
        }
    }
}
