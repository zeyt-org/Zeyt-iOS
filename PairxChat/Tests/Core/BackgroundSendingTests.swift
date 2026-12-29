import XCTest
@testable import PairxChatCore

/// What was on its way when the app was put away goes out, and a reply from a notification brings the connection up for itself.
@MainActor final class BackgroundSendingTests: ScriptedChatCase {
    /// How each time off the screen ended.
    private final class Ends { var unsent: [String?] = [] }
    /// Chat 100; a sent message is accepted unless `send` says otherwise.
    private func serve(send: ((String) -> Any?)? = nil) {
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.chat("100"))
            case "messages": return self.page(50...50, "100")
            case "send":
                let key = params["client_message_id"] as! String
                if let send { return send(key) }
                return self.accepted(key)
            default: return [String: Any]()
            }
        }
    }
    private func accepted(_ key: String) -> [String: Any] { ["message": json(message(60, "100", "x", from: "1", key: key))] }
    private func text(_ words: String = "привет") -> PendingMessage {
        PendingMessage(key: ChatIDs.messageKey(), conversation: "100", text: words, status: .sending)
    }
    private func putAway(_ store: ChatStore, linger: TimeInterval) -> Ends {
        let ends = Ends()
        store.setActive(false)
        store.putAway(linger: linger) { ends.unsent.append($0) }
        return ends
    }
    /// What the server was last told of the app.
    private var saidActive: Bool? { server.log.last { $0.op == "app_state" }?.params["active"] as? Bool }
    private var saidBackground: Bool { (server.identified.last?["capabilities"] as? [String])?.contains("background") == true }

    // MARK: Put away

    func testWithNothingOnItsWayTheSocketStaysOnlyItsUsualTime() async {
        serve()
        let store = await connected()
        let ends = putAway(store, linger: 0.3)
        await pause(0.1)
        XCTAssertTrue(store.connected); XCTAssertEqual(saidActive, false)
        await wait("closed") { ends.unsent.count == 1 }
        XCTAssertEqual(ends.unsent, [nil]); XCTAssertFalse(store.connected)
    }
    func testWithNothingOnItsWayAndNoSocketItClosesAtOnce() async {
        serve()
        let store = await connected()
        server.drop(); await wait("offline") { !store.connected }
        let ends = putAway(store, linger: 5)
        XCTAssertEqual(ends.unsent, [nil]); XCTAssertFalse(store.running)
    }
    func testWhatWaitedForTheConnectionGoesOutOffTheScreen() async {
        serve()
        let store = await connected()
        server.drop(); await wait("offline") { !store.connected }
        await store.transmit(text())
        XCTAssertEqual(store.pending.first?.status, .uncertain)
        let ends = putAway(store, linger: 5)
        await pause(0.1)
        XCTAssertTrue(ends.unsent.isEmpty, "it waits for a connection")
        server.networkGone = false
        await wait("closed once it went") { ends.unsent.count == 1 }
        XCTAssertEqual(ends.unsent, [nil]); XCTAssertEqual(server.count("send"), 1); XCTAssertTrue(store.pending.isEmpty)
        XCTAssertFalse(store.connected); XCTAssertFalse(store.foreground)
        XCTAssertTrue(saidBackground); XCTAssertEqual(saidActive, false)
    }
    func testAMessageOnItsWayHoldsTheSocketPastItsUsualTime() async {
        var held: ScriptedServer.Held?, key = ""
        serve { key = $0; let answer = ScriptedServer.Held(); held = answer; return answer }
        let store = await connected()
        let sending = Task { await store.transmit(self.text()) }
        await wait("on its way") { held?.go != nil }
        let ends = putAway(store, linger: 0.1)
        await pause(0.5)
        XCTAssertTrue(store.connected); XCTAssertTrue(ends.unsent.isEmpty)
        held?.go?(accepted(key))
        _ = await sending.value
        await wait("closed") { ends.unsent.count == 1 }
        XCTAssertEqual(ends.unsent, [nil]); XCTAssertEqual(server.count("send"), 1)
    }
    func testTheSystemTakesTheTimeBackAndTheChatOfWhatIsLeftIsTold() async {
        serve()
        let store = await connected()
        server.drop(); await wait("offline") { !store.connected }
        await store.transmit(text())
        let ends = putAway(store, linger: 5)
        XCTAssertEqual(store.endBackground(), "100")
        XCTAssertNil(store.endBackground(), "told once")
        XCTAssertFalse(store.running)
        await pause(0.3)
        XCTAssertTrue(ends.unsent.isEmpty); XCTAssertEqual(store.pending.first?.status, .uncertain, "it stays in the queue")
    }
    func testARefusedMessageHoldsNothing() async {
        serve { _ in ScriptedServer.Refusal(code: 403) }
        let store = await connected()
        await store.transmit(text())
        XCTAssertEqual(store.pending.first?.status, .failed)
        server.drop(); await wait("offline") { !store.connected }
        XCTAssertFalse(store.hasUnsent)
        XCTAssertEqual(putAway(store, linger: 5).unsent, [nil])
    }
    /// A video still being exported when the app is put away comes to the queue later.
    func testWhatIsStillBeingMadeReadyHoldsTheSocketToo() async {
        serve()
        let store = await connected()
        let place = UUID()
        store.reserved[place] = (1, Date())
        let ends = putAway(store, linger: 0.1)
        await pause(0.5)
        XCTAssertTrue(store.connected)
        let sending = Task { await store.transmit(self.text()) }
        await wait("sent") { self.server.count("send") == 1 }
        store.reserved[place] = nil
        _ = await sending.value
        await wait("closed") { ends.unsent.count == 1 }
        XCTAssertEqual(ends.unsent, [nil])
    }
    func testComingBackEndsTheWait() async {
        serve()
        let store = await connected()
        server.drop(); await wait("offline") { !store.connected }
        await store.transmit(text())
        let ends = putAway(store, linger: 5)
        store.leaveBackground(); store.setActive(true)
        server.networkGone = false
        await wait("it goes") { store.pending.isEmpty && self.server.count("send") == 1 }
        await pause(0.4)
        XCTAssertTrue(ends.unsent.isEmpty); XCTAssertTrue(store.connected); XCTAssertFalse(saidBackground)
    }
    /// The socket named itself a background one, and the person came back before it was ready.
    func testComingBackWhileTheSocketOpensIsSaid() async {
        serve()
        let store = await connected()
        server.drop(); await wait("offline") { !store.connected }
        await store.transmit(text())
        server.silent = true; server.networkGone = false
        let ends = putAway(store, linger: 5)
        await wait("identified") { self.saidBackground }
        store.leaveBackground(); store.setActive(true)
        server.sockets.last!.push(["type": "ready", "user_id": "1", "features": server.features])
        await wait("said") { self.saidActive == true }
        XCTAssertTrue(ends.unsent.isEmpty)
    }

    // MARK: A reply

    private func closed() async -> ChatStore {
        let store = await connected()
        _ = putAway(store, linger: 0)
        XCTAssertFalse(store.running)
        return store
    }
    func testAReplyBringsTheConnectionUpAndClosesIt() async {
        serve()
        let store = await closed()
        let outcome = await store.answerNotification(conversation: "100", text: "уже еду", readUpTo: "50")
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(server.count("send"), 1)
        XCTAssertTrue(server.log.contains { $0.op == "read" && $0.params["message_id"] as? String == "50" })
        XCTAssertFalse(store.running); XCTAssertFalse(store.foreground)
        XCTAssertTrue(saidBackground); XCTAssertNotEqual(saidActive, true)
    }
    func testAReplyThatDidNotGoWaitsAndGoesOnceOnReturn() async {
        serve()
        let store = await closed()
        server.networkGone = true
        let outcome = await store.answerNotification(conversation: "100", text: "уже еду", readUpTo: nil, patience: 0.4)
        XCTAssertEqual(outcome, .waiting)
        XCTAssertFalse(store.running); XCTAssertEqual(store.pending.map(\.text), ["уже еду"])
        server.networkGone = false
        store.leaveBackground(); store.setActive(true)
        await wait("it goes") { store.pending.isEmpty }
        XCTAssertEqual(server.count("send"), 1); XCTAssertFalse(saidBackground)
    }
    func testARefusedReplyIsToldApart() async {
        serve { _ in ScriptedServer.Refusal(code: 403) }
        let store = await closed()
        let outcome = await store.answerNotification(conversation: "100", text: "уже еду", readUpTo: nil)
        XCTAssertEqual(outcome, .refused); XCTAssertFalse(store.running)
    }
    func testAReplyLeavesTheSocketToACallAndToAReturn() async {
        serve()
        let store = await closed()
        store.setCallActive(true)
        let first = await store.answerNotification(conversation: "100", text: "раз", readUpTo: nil)
        XCTAssertEqual(first, .sent); XCTAssertTrue(store.running, "the call has it")
        store.setCallActive(false); XCTAssertFalse(store.running)

        server.networkGone = true
        let second = Task { await store.answerNotification(conversation: "100", text: "два", readUpTo: nil) }
        await wait("queued") { store.pending.count == 1 }
        store.leaveBackground(); store.setActive(true)
        server.networkGone = false
        let outcome = await second.value
        XCTAssertEqual(outcome, .sent); XCTAssertTrue(store.running, "the app is in front")
    }
    func testTheSystemTakesTheReplysTimeBack() async {
        serve()
        let store = await closed()
        server.networkGone = true
        let reply = Task { await store.answerNotification(conversation: "100", text: "уже еду", readUpTo: nil) }
        await wait("queued") { store.pending.count == 1 }
        store.endErrands()
        XCTAssertFalse(store.running)
        let outcome = await reply.value
        XCTAssertEqual(outcome, .waiting); XCTAssertFalse(store.running)
    }
    func testSigningOutEndsBoth() async {
        serve()
        let store = await closed()
        server.networkGone = true
        let reply = Task { await store.answerNotification(conversation: "100", text: "уже еду", readUpTo: nil) }
        await wait("queued") { store.pending.count == 1 }
        store.teardown()
        _ = await reply.value
        server.networkGone = false; await pause(0.2)
        XCTAssertFalse(store.running); XCTAssertEqual(server.count("send"), 0)
    }
}
