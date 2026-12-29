import XCTest
@testable import PairxChatCore

/// A server with one group and its event log.
@MainActor private final class GroupLogServer: SyncSocket {
    var pts = 5
    var log: [String] = []
    var events: [[String: Any]] = []
    var tooLong = false
    /// The list answers after a while, as over a real connection.
    var slowList = false
    /// The newest page of the history, and whether its request waits for `release()`.
    var page: [(String, String)] = [("1", "раз")]
    var holdMessages = false
    private var held: [CheckedContinuation<Void, Never>] = []
    func release() { held.removeFirst().resume() }
    private func encode<T: Encodable>(_ value: T) -> Any { try! JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
    func request<T: Decodable>(_ op: String, _ params: [String: Any], as type: T.Type) async throws -> T {
        if op != "read" { log.append(op == "difference" ? "difference:\(params["pts"] as? String ?? "")" : op) }
        if op == "list" && slowList { try? await Task.sleep(nanoseconds: 20_000_000) }
        // The page is read when the request comes, and answered later.
        let snapshot = page
        if op == "messages" && holdMessages { await withCheckedContinuation { held.append($0) } }
        let value: Any
        switch op {
        case "list":
            var group = Conversation(id: "g1", peer_id: "", name: "Группа")
            group.kind = "group"; group.pts = String(pts)
            value = ["conversations": [encode(group)]]
        case "messages": value = ["messages": snapshot.map { message($0.0, $0.1) }, "next_cursor": ""]
        case "difference": value = ["pts": String(pts), "events": tooLong ? [] : events, "more": false, "too_long": tooLong]
        default: value = [String: Any]()
        }
        return try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value))
    }
    func message(_ id: String, _ text: String) -> Any { encode(Message(id: id, conversation_id: "g1", sender_id: "u2", text: text, created_at: Double(id) ?? 0)) }
}

@MainActor final class GroupSyncTests: XCTestCase {
    func testAnOpenGroupCatchesUpThroughItsEventLogWithoutRereadingTheHistory() async {
        let server = GroupLogServer(), host = Host()
        host.selectedID = "g1"
        let sync = ChatSync(socket: server, host: host)
        sync.eventLog = true; sync.setConnected(true)
        await sync.ready()
        XCTAssertEqual(server.log, ["list", "messages"])

        server.log = []; server.pts = 7
        server.events = [["pts": "6", "kind": "edit", "message": server.message("1", "правка")], ["pts": "7", "kind": "message", "message": server.message("2", "два")]]
        await sync.invalidate(ChatChange(event: "edited", conversation_id: "g1", message_id: "1", pts: 6))
        XCTAssertEqual(server.log, ["difference:5", "list"], "no history page and no separate message read")
        XCTAssertEqual(host.changed.map(\.0), ["1"]); XCTAssertEqual(host.changed.first?.1?.text, "правка")
        XCTAssertEqual(host.received, ["2"])

        server.log = []; server.pts = 8
        server.events = [["pts": "8", "kind": "delete", "message_ids": ["2"]]]
        await sync.invalidate(ChatChange(event: "pts", conversation_id: "g1", pts: 8))
        XCTAssertEqual(server.log, ["difference:7", "list"], "it goes on from the last applied event")
        XCTAssertEqual(host.changed.last?.0, "2"); XCTAssertNil(host.changed.last?.1)

        server.log = []; server.pts = 20; server.tooLong = true
        await sync.invalidate(ChatChange(event: "pts", conversation_id: "g1", pts: 20))
        XCTAssertEqual(server.log, ["difference:8", "list", "messages"], "a log that no longer reaches that far: a full pass")
    }

    func testAModeratorsPurgeReachesTheOpenGroup() async {
        let server = GroupLogServer(), host = Host()
        host.selectedID = "g1"
        let sync = ChatSync(socket: server, host: host)
        sync.eventLog = true; sync.setConnected(true)
        await sync.ready()
        server.pts = 6
        server.events = [["pts": "6", "kind": "purge", "payload": ["user": "u2", "up_to": "9"]]]
        await sync.invalidate(ChatChange(event: "pts", conversation_id: "g1", pts: 6))
        XCTAssertEqual(host.purges.map { [$0.0, $0.1, $0.2] }, [["g1", "u2", "9"]])
    }

    func testAGroupThatIsNotOpenOnlyRefreshesTheList() async {
        let server = GroupLogServer(), host = Host()
        host.selectedID = nil
        let sync = ChatSync(socket: server, host: host)
        sync.eventLog = true; sync.setConnected(true)
        await sync.ready()
        server.log = []; server.pts = 9
        await sync.invalidate(ChatChange(event: "pts", conversation_id: "g1", pts: 9))
        XCTAssertEqual(server.log, ["list"])
    }

    func testEventsOfABusyGroupInTheBackgroundShareListFetches() async {
        let server = GroupLogServer(), host = Host()
        host.selectedID = nil
        let sync = ChatSync(socket: server, host: host)
        sync.eventLog = true; sync.setConnected(true); sync.listPause = 0
        await sync.ready()
        server.log = []; server.slowList = true
        let events = (10..<20).map { pts in Task { await sync.invalidate(ChatChange(event: "pts", conversation_id: "g1", pts: Int64(pts))) } }
        for event in events { await event.value }
        XCTAssertEqual(server.log, ["list", "list"], "one fetch, and one more for everything that came during it")
    }

    func testWithoutTheLogAGroupChangeIsAFullPass() async {
        let server = GroupLogServer(), host = Host()
        host.selectedID = "g1"
        let sync = ChatSync(socket: server, host: host)
        sync.setConnected(true)
        await sync.ready()
        server.log = []
        await sync.invalidate(ChatChange(event: "pts", conversation_id: "g1", pts: 6))
        XCTAssertEqual(server.log, ["list", "messages"])
    }

    /// The log is read ahead of the events still on their way: the message as it was written does not undo what came after it.
    func testALateMessageDoesNotUndoWhatTheLogTold() async {
        for deleted in [false, true] {
            let server = GroupLogServer(), host = Host()
            host.selectedID = "g1"
            let sync = ChatSync(socket: server, host: host)
            sync.eventLog = true; sync.setConnected(true)
            await sync.ready()
            let first: [String: Any] = ["pts": "6", "kind": "edit", "message": server.message("1", "правка")]
            let second: [String: Any] = ["pts": "7", "kind": "message", "message": server.message("2", "два")]
            let third: [String: Any] = deleted ? ["pts": "8", "kind": "delete", "message_ids": ["2"]] : ["pts": "8", "kind": "edit", "message": server.message("2", "правка")]
            server.pts = 8; server.events = [first, second, third]
            await sync.invalidate(ChatChange(event: "edited", conversation_id: "g1", message_id: "1", seq: 1, pts: 6))
            XCTAssertEqual(host.received, ["2"]); XCTAssertEqual(host.changed.map(\.0), ["1", "2"])

            server.log = []; server.events = []
            let two = Message(id: "2", conversation_id: "g1", sender_id: "u2", text: "два", created_at: 2)
            await sync.invalidate(ChatChange(event: "message", conversation_id: "g1", seq: 2, message: two, pts: 7))
            XCTAssertEqual(host.received, ["2"], "the log told of it"); XCTAssertEqual(server.log, [])
            await sync.invalidate(ChatChange(event: deleted ? "deleted" : "edited", conversation_id: "g1", message_id: "2", seq: 3, pts: 8))
            XCTAssertEqual(host.received, ["2"]); XCTAssertEqual(server.log, ["difference:8", "list"], "no event counts as missed")

            // One before the first list's place, which the page may lack: the log is read again from there.
            server.log = []
            await sync.invalidate(ChatChange(event: "message", conversation_id: "g1", seq: 4, message: two, pts: 5))
            XCTAssertEqual(server.log, ["difference:4", "list"])
        }
    }
    /// The place came with a list read beside the page, and the log said nothing yet: the message is shown.
    func testAMessageThePageMayLackIsShown() async {
        let server = GroupLogServer(), host = Host()
        host.selectedID = "g1"
        let sync = ChatSync(socket: server, host: host)
        sync.eventLog = true; sync.setConnected(true)
        await sync.ready()
        let two = Message(id: "2", conversation_id: "g1", sender_id: "u2", text: "два", created_at: 2)
        await sync.invalidate(ChatChange(event: "message", conversation_id: "g1", message: two, pts: 5))
        XCTAssertEqual(host.received, ["2"])
    }

    /// Friends write while the group's page is on its way: the page was read before their messages, whose events the
    /// log applies first. The page must not take them away again (they used to be missing until the next full pass,
    /// and a reply to one of them could not be opened).
    func testMessagesThatArriveWhileThePageIsOnItsWayStayInTheHistory() async {
        let server = GroupLogServer(), host = Host()
        host.selectedID = "g1"
        let sync = ChatSync(socket: server, host: host)
        sync.eventLog = true; sync.setConnected(true)
        server.holdMessages = true
        let opening = Task { await sync.ready() }
        for _ in 0..<20 { await Task.yield() }
        XCTAssertEqual(server.log, ["list", "messages"])

        server.pts = 6; server.page = [("1", "раз"), ("2", "два")]
        server.events = [["pts": "6", "kind": "message", "message": server.message("2", "два")]]
        server.holdMessages = false
        let two = Message(id: "2", conversation_id: "g1", sender_id: "u2", text: "два", created_at: 2)
        await sync.invalidate(ChatChange(event: "message", conversation_id: "g1", message: two, pts: 6))
        XCTAssertEqual(host.messages.map(\.id), ["2"], "shown from its event before the page")

        server.release()
        await opening.value
        XCTAssertEqual(host.messages.map(\.id), ["1", "2"], "the older page did not take it away")
        XCTAssertEqual(server.log.filter { $0 == "messages" }.count, 2, "the pass read the page once more")
    }
}
