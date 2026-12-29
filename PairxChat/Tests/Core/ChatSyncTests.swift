import XCTest
@testable import PairxChatCore

private func conversation(_ id: String, lastAt: Double? = nil) -> Conversation { Conversation(id: id, peer_id: "p" + id, name: id, last_at: lastAt, unread: 1) }
private func message(_ id: String, conversation: String = "c1", text: String? = nil, key: String? = nil) -> Message {
    Message(id: id, conversation_id: conversation, sender_id: "u2", text: text ?? id, created_at: Double(id) ?? 0, client_message_id: key)
}

/// In-memory server. `holdWhen` pauses matching requests until released, to interleave user actions.
@MainActor final class FakeServer: SyncSocket {
    var pages: [String: [Message]]
    var log: [(op: String, params: [String: Any])] = []
    var held: [CheckedContinuation<Void, Never>] = []
    var holdWhen: ((String) -> Bool)?
    var fail: String?
    /// Older pages by cursor: what `cursor` gives, and the cursor after it.
    var older: [String: ([Message], String)] = [:]
    init(pages: [String: [Message]] = ["c1": [message("11"), message("12")]]) { self.pages = pages }
    var ops: [String] { log.map { entry in entry.params["message_id"].map { "\(entry.op):\($0)" } ?? entry.op } }
    func release() { held.removeFirst().resume() }

    private func reply(_ op: String, _ params: [String: Any]) throws -> Any {
        if let fail { throw ChatError.transport(fail) }
        if op == "list" { return ["conversations": [encode(conversation("c2", lastAt: 1)), encode(conversation("c1", lastAt: 5))]] }
        if op == "messages" {
            let all = pages[params["conversation_id"] as? String ?? ""] ?? []
            if let id = params["message_id"] as? String { return ["messages": all.filter { $0.id == id }.map(encode)] }
            if let cursor = params["cursor"] as? String, let page = older[cursor] { return ["messages": page.0.map(encode), "next_cursor": page.1] }
            return ["messages": all.map(encode), "next_cursor": all.isEmpty ? "" : "older"]
        }
        return [:]
    }
    private func encode<T: Encodable>(_ value: T) -> Any { try! JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
    func request<T: Decodable>(_ op: String, _ params: [String: Any], as type: T.Type) async throws -> T {
        log.append((op, params))
        if holdWhen?(op) == true { await withCheckedContinuation { held.append($0) } }
        let value = try reply(op, params)
        return try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: value))
    }
}

@MainActor final class Host: SyncHost {
    var activeFlag = true; var selectedID: String? = "c1"; var canMark = true
    var conversations: [Conversation] = []; var messages: [Message] = []; var cursorValue = "unset"
    var changed: [(String, Message?)] = []; var confirmed: [[String]] = []; var read: [String] = []; var readUpTo: [String: String] = [:]
    var syncedCount = 0; var errors: [String] = []
    var accepts = true; var received: [String] = []
    func isActive() -> Bool { activeFlag }
    func selectedConversation() -> String? { selectedID }
    func canMarkRead() -> Bool { canMark }
    func conversations(_ items: [Conversation]) { conversations = items }
    func messages(_ update: ([Message]) -> [Message]) { messages = update(messages) }
    func cursor(_ value: String) { cursorValue = value }
    func messageChanged(id: String, replacement: Message?) { changed.append((id, replacement)) }
    var purges: [(String, String, String)] = []
    func purged(conversation: String, user: String, upTo: String) { purges.append((conversation, user, upTo)) }
    func confirm(keys: Set<String>) { confirmed.append(keys.sorted()) }
    func received(_ message: Message) -> Bool {
        guard accepts else { return false }
        received.append(message.id)
        if activeFlag, selectedID == message.conversation_id { messages = MessageMerge.merge(messages, [message]) }
        return true
    }
    func markedRead(conversation: String, message: String) { read.append(conversation); readUpTo[conversation] = message }
    func synced() { syncedCount += 1 }
    func failed(_ message: String) { errors.append(message) }
    var wantsOlder: ([Message]) -> Bool = { _ in false }
    func wantsOlderForUnread(_ loaded: [Message]) -> Bool { wantsOlder(loaded) }
}

@MainActor final class ChatSyncTests: XCTestCase {
    func tick() async { for _ in 0..<10 { await Task.yield() } }

    func testAChatOpenedWithManyUnreadReadsOlderPagesUpToTheFirstUnreadOnce() async {
        let s = FakeServer(), h = Host(); h.canMark = false
        s.older = ["older": ([message("9"), message("10")], "p2"), "p2": ([message("7"), message("8")], "p3"), "p3": ([message("5"), message("6")], "p4")]
        h.wantsOlder = { loaded in loaded.count < 6 }
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        XCTAssertEqual(h.messages.map(\.id), ["7", "8", "9", "10", "11", "12"], "the chat opens with its first unread message loaded")
        XCTAssertEqual(h.cursorValue, "p3", "scrolling up goes on from the last page read")
        s.log.removeAll()
        await sync.invalidate()
        XCTAssertEqual(s.ops, ["list", "messages"], "a later pass reads only the newest page")
        XCTAssertEqual(h.messages.map(\.id), ["7", "8", "9", "10", "11", "12"])
    }
    func testOlderPagesForUnreadStopAtTheLimit() async {
        let s = FakeServer(), h = Host(); h.canMark = false
        h.wantsOlder = { _ in true }
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        XCTAssertEqual(s.ops.filter { $0 == "messages" }.count, 1 + ChatSync.unreadPages, "an endless history is not read to its start")
    }

    func testNothingIsRequestedBeforeTheSocketIsConnected() async {
        let s = FakeServer(), h = Host()
        let sync = ChatSync(socket: s, host: h)
        await sync.ready(); await sync.invalidate()
        XCTAssertEqual(s.ops, [])
    }
    func testReadyLoadsSortedConversationsReplacesHistorySetsTheCursorAndMarksTheLatestMessageReadOnce() async {
        let s = FakeServer(), h = Host()
        h.messages = [message("1", conversation: "stale")]
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        XCTAssertEqual(h.conversations.map(\.id), ["c1", "c2"])
        XCTAssertEqual(h.messages.map(\.id), ["11", "12"])
        XCTAssertEqual(h.cursorValue, "older")
        XCTAssertEqual(h.read, ["c1"])
        XCTAssertEqual(h.readUpTo["c1"], "12", "the screen learns the cursor it just advanced")
        XCTAssertEqual(s.log.last?.op, "read"); XCTAssertEqual(s.log.last?.params["message_id"] as? String, "12")
        await sync.invalidate()
        XCTAssertEqual(h.read, ["c1"], "the same latest message is not marked again")
        XCTAssertEqual(h.syncedCount, 2)
    }
    func testAHiddenScreenOrNoOpenConversationOnlyRefreshesTheList() async {
        for setup in [{ (h: Host) in h.activeFlag = false }, { (h: Host) in h.selectedID = nil }] {
            let s = FakeServer(), h = Host(); setup(h)
            let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
            await sync.ready()
            XCTAssertEqual(s.ops, ["list"]); XCTAssertEqual(h.read, []); XCTAssertEqual(h.syncedCount, 1)
        }
    }
    func testMessageSearchOrAJumpInProgressPreventsReadMarks() async {
        let s = FakeServer(), h = Host(); h.canMark = false
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        XCTAssertEqual(s.ops, ["list", "messages"]); XCTAssertEqual(h.read, [])
    }
    func testChangedMessagesInTheOpenConversationAreReReadOthersAreDropped() async {
        let s = FakeServer(), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        s.log.removeAll()
        s.pages["c1"] = [message("11", text: "edited")]
        await sync.invalidate(ChatChange(event: "edited", conversation_id: "c1", message_id: "11"))
        await sync.invalidate(ChatChange(event: "deleted", conversation_id: "c1", message_id: "12"))
        await sync.invalidate(ChatChange(event: "edited", conversation_id: "c9", message_id: "99"))
        XCTAssertEqual(h.changed.map { [$0.0, $0.1?.text] }, [["11", "edited"], ["12", nil]])
        XCTAssertFalse(s.ops.contains("messages:99"))
    }
    func testAnOlderLoadedPageSurvivesARefreshThatStillOverlaps() async {
        let s = FakeServer(), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        h.messages = [message("5")] + h.messages
        s.pages["c1"] = [message("11"), message("12"), message("13")]
        await sync.invalidate()
        XCTAssertEqual(h.messages.map(\.id), ["5", "11", "12", "13"]); XCTAssertEqual(h.cursorValue, "older")
    }
    func testABurstLargerThanOnePageRestartsPaginationInsteadOfLeavingAGap() async {
        let s = FakeServer(), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        h.messages = [message("5")] + h.messages; h.cursorValue = "manual"
        s.pages["c1"] = [message("20"), message("21")]
        await sync.invalidate()
        XCTAssertEqual(h.messages.map(\.id), ["20", "21"]); XCTAssertEqual(h.cursorValue, "older")
    }
    func testABurstOfAFewPagesIsReadBackAndTheReadersHistoryStays() async {
        let s = FakeServer(), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        h.messages = [message("5")] + h.messages; h.cursorValue = "manual"
        s.pages["c1"] = [message("20"), message("21")]
        s.older = ["older": ([message("15"), message("16")], "p3"), "p3": ([message("12"), message("13")], "p4")]
        await sync.invalidate()
        XCTAssertEqual(h.messages.map(\.id), ["5", "11", "12", "13", "15", "16", "20", "21"], "the gap is filled, the older pages stay")
        XCTAssertEqual(h.cursorValue, "manual", "paging older history goes on from where it was")
    }
    func testOpeningAConversationReplacesTheShownHistoryWithItsFirstPage() async {
        let s = FakeServer(pages: ["c1": [message("11")], "c2": [message("31", conversation: "c2")]]), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        h.selectedID = "c2"; h.messages = []; sync.opened()
        await sync.invalidate()
        XCTAssertEqual(h.messages.map(\.id), ["31"]); XCTAssertEqual(h.read, ["c1", "c2"])
    }
    func testServerConfirmedClientIdsAreReported() async {
        let s = FakeServer(pages: ["c1": [message("11", key: "k1"), message("12")]]), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        XCTAssertEqual(h.confirmed, [["k1"]])
    }
    func testConcurrentTriggersCoalesceIntoOneMorePass() async {
        let s = FakeServer(), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        s.holdWhen = { $0 == "list" }
        let first = Task { await sync.ready() }
        await tick()
        Task { await sync.invalidate() }; Task { await sync.invalidate() }; Task { await sync.invalidate() }
        await tick()
        s.holdWhen = nil
        s.release()
        await first.value
        XCTAssertEqual(s.ops.filter { $0 == "list" }.count, 2)
    }
    func testSwitchingConversationDuringAPageRequestDiscardsThatPage() async {
        let s = FakeServer(), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        s.holdWhen = { $0 == "messages" }
        let run = Task { await sync.ready() }
        await tick()
        h.selectedID = "c2"
        s.holdWhen = nil
        s.release()
        await run.value
        XCTAssertEqual(h.messages, []); XCTAssertEqual(h.read, []); XCTAssertEqual(h.syncedCount, 0)
    }
    func testFailuresAreReportedNothingIsAppliedOrReportedAfterDispose() async {
        let s = FakeServer(), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        s.fail = "Нет соединения"
        await sync.ready()
        XCTAssertEqual(h.errors, ["Нет соединения"])
        s.fail = nil
        s.holdWhen = { $0 == "list" }
        let run = Task { await sync.invalidate() }
        await tick()
        sync.dispose()
        s.release()
        await run.value
        XCTAssertEqual(h.conversations, []); XCTAssertEqual(h.syncedCount, 0)
        await sync.invalidate()
        XCTAssertEqual(s.ops.filter { $0 == "list" }.count, 2, "disposed engine sends nothing")
    }
    func testReconnectForgetsReadMarksAndKeepsTheLoadedHistory() async {
        // An older page the reader scrolled to stays; the newest page is merged.
        let s = FakeServer(), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        h.messages = [message("5")] + h.messages
        await sync.ready()
        XCTAssertEqual(h.read, ["c1", "c1"]); XCTAssertEqual(h.messages.map(\.id), ["5", "11", "12"])
    }
    func testAnEngineAfterTheBackgroundCatchesUpFromTheLastOne() async {
        let s = FakeServer(), h = Host()
        let first = ChatSync(socket: s, host: h); first.setConnected(true)
        await first.ready()
        h.messages = [message("5")] + h.messages
        first.dispose()
        let next = ChatSync(socket: s, host: h); next.setConnected(true)
        next.inherit(first)
        await next.ready()
        XCTAssertEqual(h.messages.map(\.id), ["5", "11", "12"], "not reloaded from scratch")
    }
    func testScrolledUpNothingIsMarkedReadAndReturningToTheBottomMarksOnceWithoutReloading() async {
        let s = FakeServer(), h = Host()
        h.canMark = false
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        XCTAssertFalse(s.ops.contains("read:12"), "the newest message was not on screen")
        await sync.markRead()
        XCTAssertFalse(s.ops.contains("read:12"))
        h.canMark = true
        let before = s.ops.count
        await sync.markRead()
        XCTAssertEqual(Array(s.ops[before...]), ["read:12"], "one read, no list or history reload")
        XCTAssertEqual(h.readUpTo["c1"], "12")
        await sync.markRead()
        XCTAssertEqual(s.ops.count, before + 1, "the same message is not marked twice")
        h.selectedID = nil
        s.pages["c1"]?.append(message("13"))
        await sync.markRead()
        XCTAssertEqual(s.ops.count, before + 1, "nothing is marked with no conversation open")
    }
    func testAwayFromTheBottomOnlyWhatWasSeenIsReadAndTheMarkNeverGoesBack() async {
        let s = FakeServer(pages: ["c1": [message("11"), message("12"), message("13"), message("14")]]), h = Host()
        h.canMark = false
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        XCTAssertFalse(s.ops.contains { $0.hasPrefix("read:") }, "opened at the first unread message, nothing seen yet")
        await sync.seen(upTo: "12")
        XCTAssertEqual(s.ops.filter { $0.hasPrefix("read:") }, ["read:12"], "read as far as it was on screen")
        XCTAssertEqual(h.readUpTo["c1"], "12")
        await sync.seen(upTo: "11")
        await sync.seen(upTo: "12")
        XCTAssertEqual(s.ops.filter { $0.hasPrefix("read:") }, ["read:12"], "an older or the same message changes nothing")
        await sync.seen(upTo: "99")
        XCTAssertEqual(s.ops.filter { $0.hasPrefix("read:") }.last, "read:14", "never past the newest message the server gave")
        h.canMark = true
        let before = s.ops.count
        await sync.markRead()
        XCTAssertEqual(s.ops.count, before, "at the bottom with the newest already read: nothing to send")
        await sync.seen(upTo: "x")
        XCTAssertEqual(s.ops.count, before, "not a message id")
    }
    private func arrival(_ id: String, conversation: String = "c1", seq: UInt64? = nil) -> ChatChange {
        ChatChange(event: "message", conversation_id: conversation, seq: seq, message: message(id, conversation: conversation))
    }
    func testADeliveredMessageIsShownAndMarkedReadWithoutAPass() async {
        let s = FakeServer(), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        let before = s.ops.count
        await sync.invalidate(arrival("13", seq: 7))
        XCTAssertEqual(h.messages.map(\.id), ["11", "12", "13"])
        XCTAssertEqual(Array(s.ops[before...]), ["read:13"], "no list, no page")
        XCTAssertEqual(h.readUpTo["c1"], "13")
        await sync.invalidate(arrival("14", conversation: "c2", seq: 8))
        XCTAssertEqual(h.received, ["13", "14"]); XCTAssertEqual(s.ops.count, before + 1, "another conversation: nothing to load or mark")
        h.canMark = false
        await sync.invalidate(arrival("15", seq: 9))
        XCTAssertEqual(s.ops.count, before + 1, "scrolled up: shown, not marked")
        h.canMark = true
        await sync.markRead()
        XCTAssertEqual(s.ops.last, "read:15")
    }
    func testADeliveredMessageStillTakesAPassWhenItCannotBeTrusted() async {
        let s = FakeServer(), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        func lists() -> Int { s.ops.filter { $0 == "list" }.count }
        await sync.invalidate(arrival("13", seq: 3))
        XCTAssertEqual(lists(), 1)
        await sync.invalidate(arrival("15", seq: 5))
        XCTAssertEqual(lists(), 2, "seq 4 never came")
        await sync.invalidate(arrival("16", seq: 6))
        XCTAssertEqual(lists(), 2, "back in order")
        h.accepts = false
        await sync.invalidate(arrival("17", seq: 7))
        XCTAssertEqual(lists(), 3, "the screen could not place it")
        h.accepts = true
        await sync.invalidate(ChatChange(event: "message", conversation_id: "c1", seq: 8))
        XCTAssertEqual(lists(), 4, "a server that sends no message")
        await sync.ready()
        await sync.invalidate(arrival("30", seq: 40))
        XCTAssertEqual(lists(), 5, "numbering restarts with the connection")
    }
    func testADeliveredMessageDuringAPassSchedulesAnotherPass() async {
        let s = FakeServer(), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        s.holdWhen = { $0 == "list" }
        let run = Task { await sync.invalidate() }
        await tick()
        s.holdWhen = nil
        await sync.invalidate(arrival("13", seq: 1))
        XCTAssertEqual(h.received, ["13"], "shown at once")
        s.pages["c1"]?.append(message("13"))
        s.release()
        await run.value
        XCTAssertEqual(s.ops.filter { $0 == "list" }.count, 3, "the held pass may have read an older list")
        XCTAssertEqual(h.messages.map(\.id), ["11", "12", "13"])
    }
    func testADeliveredMessageInAConversationThatIsStillLoadingWaitsForItsPage() async {
        let s = FakeServer(pages: ["c1": [message("11")], "c3": [message("21", conversation: "c3")]]), h = Host()
        let sync = ChatSync(socket: s, host: h); sync.setConnected(true)
        await sync.ready()
        h.selectedID = "c3"; sync.opened()
        await sync.invalidate(arrival("22", conversation: "c3", seq: 1))
        XCTAssertEqual(s.ops.filter { $0 == "list" }.count, 2, "no synced page to append to")
    }
}
