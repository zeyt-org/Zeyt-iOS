import XCTest
@testable import PairxChatCore

/// Coming back to the app, and what a person does while the chat reconnects.
@MainActor final class ReturnToTheAppTests: ScriptedChatCase {
    /// `quiet`: how long the socket may be silent before it proves itself, from its first request on.
    private func stand(quiet: TimeInterval? = nil) async -> ChatStore {
        server.answer = { [self] op, _ in op == "list" ? list(chat("5")) : op == "messages" ? page(1...3, "5") : [String: Any]() }
        let store = await make(starts: false)
        if let quiet { (store.client as? ChatClient)?.quiet = quiet; (store.client as? ChatClient)?.proofTimeout = quiet }
        await store.start()
        await wait("the first list") { store.connected && !store.conversations.isEmpty && !store.loading }
        // The socket has been working for a while: the reconnect needs no pause.
        (store.client as? ChatClient)?.steady = 0
        return store
    }
    private func ops() -> [String] { server.log.map(\.op) }

    func testAMomentAwayTrustsTheSocket() async {
        let store = await stand()
        store.enterBackground(linger: 20) {}
        store.leaveBackground(); await pause(0.05)
        XCTAssertEqual(server.sockets.count, 1); XCTAssertEqual(server.count("ping"), 0)
    }
    func testAShortAbsenceProvesTheSocketAndKeepsIt() async {
        let store = await stand()
        store.enterBackground(linger: 20) {}
        store.clock = { Date().addingTimeInterval(5) }
        store.leaveBackground()
        await wait("the proof") { self.server.count("ping") == 1 }; await pause(0.05)
        XCTAssertEqual(server.sockets.count, 1); XCTAssertTrue(store.connected); XCTAssertEqual(store.banner, .none)
    }
    /// The socket looks alive and is dead: another one opens beside it, and takes over as soon as the proof has failed.
    func testADeadSocketIsReplacedByOneOpenedBeside() async {
        let store = await stand()
        let client = store.client as! ChatClient
        client.spareAfter = 0.05
        // Everything after the return meets silence on the first socket.
        let answers = server.answer
        server.answer = { [server] op, params in server.sockets.count < 3 && !server.sockets[0].closed ? nil : answers(op, params) }
        client.networkChanged(probeTimeout: 0.25)
        await wait("the spare") { self.server.sockets.count == 2 }
        XCTAssertFalse(server.sockets[0].closed, "the old one still has its time")
        await wait("moved") { self.server.sockets[0].closed && store.connected }
        XCTAssertEqual(server.sockets.count, 2, "the spare is the socket, no third was opened")
        XCTAssertEqual(store.banner, .none)
    }
    func testASocketKeptPastItsLingerIsReplacedAtOnce() async {
        let store = await stand()
        store.enterBackground(linger: 20) {}
        store.clock = { Date().addingTimeInterval(1800) }
        store.leaveBackground()
        XCTAssertTrue(server.sockets[0].closed, "nobody waits for it")
        await wait("a new one") { store.connected }
        XCTAssertEqual(server.sockets.count, 2); XCTAssertEqual(store.banner, .none)
    }
    /// The first tap on a dead socket, not the next heartbeat, finds it out; the read goes again by itself, once.
    func testAReadOnADeadSocketGoesAgainOnTheNextOne() async throws {
        let store = await stand(quiet: 0.05)
        let client = store.client as! ChatClient
        var asked = 0
        server.answer = { [self] op, _ in
            if op == "search" { asked += 1 }
            return server.sockets[0].closed ? (op == "list" ? list(chat("5")) : [String: Any]()) : nil
        }
        _ = try await client.request("search", ["query": "x"], as: EmptyPayload.self)
        XCTAssertEqual(asked, 2)
        XCTAssertTrue(server.sockets[0].closed)
    }
    func testAChangeThatLeftIsNeverSentTwice() async {
        let store = await stand(quiet: 0.05)
        let client = store.client as! ChatClient
        var sent = 0
        server.answer = { [self] op, _ in
            if op == "react" { sent += 1 }
            return server.sockets[0].closed ? (op == "list" ? list(chat("5")) : [String: Any]()) : nil
        }
        do { _ = try await client.request("react", ["message_id": "1"], as: EmptyPayload.self); XCTFail("its outcome is unknown") } catch {}
        await wait("reconnected") { store.connected }; await pause(0.1)
        XCTAssertEqual(sent, 1)
    }
    func testAReactionDuringAReconnectWaitsAndGoesOnce() async {
        let store = await stand()
        await open(store, "5", shows: 3)
        (store.client as? ChatClient)?.delay = { _ in 0.2 }
        server.sockets[0].close()
        await wait("lost") { !store.connected }
        store.react("3", emoji: "👍")
        XCTAssertEqual(store.error, "")
        await wait("sent on the new socket") { self.server.count("react") == 1 }; await pause(0.1)
        XCTAssertEqual(server.count("react"), 1); XCTAssertEqual(store.error, ""); XCTAssertEqual(server.sockets.count, 2)
    }
    /// The way changes with a reaction in flight: its answer still comes on the old socket, and it goes once.
    func testAMoveToAnotherWayWaitsForTheAnswersOnTheirWay() async throws {
        let store = await stand()
        let held = ScriptedServer.Held(), answers = server.answer
        server.answer = { op, params in op == "react" ? held as Any : answers(op, params) }
        let step = Task { try await store.client.request("react", ["message_id": "1"], as: EmptyPayload.self) }
        await wait("it left") { held.go != nil }
        (store.client as? ChatClient)?.routeChanged()
        await pause(0.1)
        XCTAssertFalse(server.sockets[0].closed); XCTAssertEqual(server.sockets.count, 2, "the next one opens meanwhile")
        held.go?([String: Any]())
        _ = try await step.value
        await wait("moved") { self.server.sockets[0].closed && store.connected }
        XCTAssertEqual(server.count("react"), 1); XCTAssertEqual(server.sockets.count, 2); XCTAssertEqual(store.banner, .none)
    }
    /// An old way that no longer answers holds the move up only so long.
    func testAMoveDoesNotWaitForAWayThatWentSilent() async {
        let store = await stand()
        (store.client as? ChatClient)?.moveWithin = 0.1
        let answers = server.answer
        server.answer = { [server] op, params in server.sockets[0].closed ? answers(op, params) : nil }
        let step = Task { try await store.client.request("react", ["message_id": "1"], as: EmptyPayload.self) }
        await wait("it left") { self.server.count("react") == 1 }
        (store.client as? ChatClient)?.routeChanged()
        await wait("moved", 1) { self.server.sockets[0].closed && store.connected }
        let result = await step.result
        XCTAssertThrowsError(try result.get()); XCTAssertEqual(server.count("react"), 1)
    }
    func testWithoutANetworkNothingWaits() async {
        let store = await stand()
        (store.client as? ChatClient)?.delay = { _ in 5 }
        server.sockets[0].close()
        await wait("lost") { !store.connected }
        let reading = Task { try await store.client.request("search", [:], as: EmptyPayload.self) }
        await pause(0.03)
        let began = Date()
        store.setNetwork(available: false)
        let result = await reading.result
        XCTAssertThrowsError(try result.get()); XCTAssertLessThan(Date().timeIntervalSince(began), 1)
    }
    /// Putting the app away ends what waited for a connection, so nothing goes out unasked on the next return.
    func testWhatWaitedEndsWithTheRun() async {
        let store = await stand()
        (store.client as? ChatClient)?.delay = { _ in 5 }
        server.sockets[0].close()
        await wait("lost") { !store.connected }
        let step = Task { try await store.client.request("react", [:], as: EmptyPayload.self) }
        await pause(0.03)
        store.setForeground(false)
        let result = await step.result
        XCTAssertThrowsError(try result.get()); XCTAssertEqual(server.count("react"), 0)
    }
    /// Connected at the end of the grace, the chat does not flash «Обновление…».
    func testCatchingUpHasAGraceOfItsOwn() async {
        let store = await stand()
        store.bannerGrace = 0.3
        (store.client as? ChatClient)?.delay = { _ in 0.2 }
        let held = ScriptedServer.Held()
        server.answer = { op, _ in op == "list" ? held as Any : [String: Any]() }
        server.sockets[0].close()
        await wait("catching up") { held.go != nil }; await pause(0.18)
        XCTAssertEqual(store.banner, .none)
        await wait("said once it lasts") { store.banner == .updating }
    }
}

/// The first socket of a launch opens while its ticket is asked for.
@MainActor final class SocketAheadTests: XCTestCase {
    private final class Kept: @unchecked Sendable { var url: URL?; init(_ url: String?) { self.url = url.flatMap(URL.init(string:)) } }
    private func waitUntil(_ what: String, _ condition: @escaping () -> Bool) async {
        let end = Date().addingTimeInterval(3)
        while !condition() && Date() < end { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(condition(), what)
    }
    private func client(_ kept: Kept, _ transports: FakeTransports, _ gate: Gate) -> ChatClient {
        ChatClient(ticket: { try await gate.wait() }, transports: transports, address: SocketAddress(load: { kept.url }, save: { kept.url = $0 }))
    }
    private let address = "wss://example.invalid/ws/chat"

    func testTheSocketOpensBesideTheTicket() async {
        let transports = FakeTransports(), gate = Gate(), client = client(Kept(address), transports, gate)
        client.start()
        await waitUntil("opened without a ticket") { transports.made.first?.opened != nil }
        XCTAssertTrue(transports.made[0].sent.isEmpty, "nothing is said before the ticket")
        await gate.resume(ChatTicket(ticket: "t", url: URL(string: address)!))
        await waitUntil("identify") { transports.made[0].sent.count == 1 }
        XCTAssertEqual(transports.made[0].sent[0]["ticket"] as? String, "t"); XCTAssertEqual(transports.made.count, 1)
        client.stop(); XCTAssertTrue(transports.made[0].closed)
    }
    func testATicketForAnotherAddressIsNeverSaidOnTheOldOne() async {
        let kept = Kept("wss://old.invalid/ws/chat"), transports = FakeTransports(), gate = Gate(), client = client(kept, transports, gate)
        client.start()
        await waitUntil("opened") { transports.made.first?.opened != nil }
        await gate.resume(ChatTicket(ticket: "t", url: URL(string: address)!))
        await waitUntil("identify elsewhere") { transports.made.count == 2 && transports.made[1].sent.count == 1 }
        XCTAssertTrue(transports.made[0].closed); XCTAssertTrue(transports.made[0].sent.isEmpty)
        XCTAssertEqual(kept.url?.absoluteString, address)
        client.stop()
    }
    func testAnOldSocketOpenedAheadIsNotUsed() async {
        let transports = FakeTransports(), gate = Gate(), client = client(Kept(address), transports, gate)
        client.aheadLife = 0
        client.start()
        await waitUntil("opened") { transports.made.first?.opened != nil }
        await gate.resume(ChatTicket(ticket: "t", url: URL(string: address)!))
        await waitUntil("a new one") { transports.made.count == 2 && transports.made[1].sent.count == 1 }
        XCTAssertTrue(transports.made[0].closed)
        client.stop()
    }
    func testSignedOutBeforeTheTicketTheSocketGoes() async {
        let transports = FakeTransports(), gate = Gate(), client = client(Kept(address), transports, gate)
        client.start()
        await waitUntil("opened") { transports.made.first?.opened != nil }
        client.stop()
        XCTAssertTrue(transports.made[0].closed)
        await gate.resume(ChatTicket(ticket: "t", url: URL(string: address)!))
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(transports.made.count, 1)
    }
}

/// A second connection beside one that does not open.
final class SocketHedgeTests: XCTestCase {
    private final class Line: SocketConnection, @unchecked Sendable {
        var opened: (@Sendable (Bool) -> Void)?, ended: (@Sendable (Error?) -> Void)?
        var url: URL?, closed = false, sent = 0
        func open(_ url: URL, opened: @escaping @Sendable (Bool) -> Void, ended: @escaping @Sendable (Error?) -> Void) { self.url = url; self.opened = opened; self.ended = ended }
        func receive(_ done: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void) {}
        func send(_ message: URLSessionWebSocketTask.Message) async throws { sent += 1 }
        func close() { closed = true }
    }
    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Line] = []
        var all: [Line] { lock.withLock { list } }
        func make() -> Line { let line = Line(); lock.withLock { list.append(line) }; return line }
    }
    private func pause(_ seconds: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private func transport(_ lines: Lines, _ route: ServerRoute? = nil) -> WebSocketTransport {
        WebSocketTransport(route: route ?? ServerRoute(probe: { _, _ in false }, prove: { _, _ in .failed }), hedge: 0.05) { lines.make() }
    }
    private let url = URL(string: "wss://api.zeyt.org/ws/chat")!

    func testTheFirstToOpenIsTheSocket() async throws {
        let lines = Lines(), transport = transport(lines), url = url
        let opening = Task { try await transport.open(url: url) }
        await pause(0.15)
        XCTAssertEqual(lines.all.count, 2)
        lines.all[1].opened?(false)
        try await opening.value
        XCTAssertTrue(lines.all[0].closed); XCTAssertFalse(lines.all[1].closed)
        lines.all[0].ended?(nil)
        try await transport.send(Data("{}".utf8))
        XCTAssertEqual(lines.all.map(\.sent), [0, 1], "said once, on the one that opened")
        transport.close(); XCTAssertTrue(lines.all[1].closed)
    }
    func testAQuickConnectionIsAlone() async throws {
        let lines = Lines(), transport = transport(lines), url = url
        let opening = Task { try await transport.open(url: url) }
        await pause(0.01); lines.all[0].opened?(false); try await opening.value
        await pause(0.12)
        XCTAssertEqual(lines.all.count, 1)
        transport.close()
    }
    func testClosingEndsTheWaitAndSaysNothingOfTheWay() async {
        final class Count: @unchecked Sendable { var asked = 0 }
        let count = Count()
        let route = ServerRoute(probe: { _, _ in count.asked += 1; return true }, prove: { _, _ in count.asked += 1; return .proven })
        let lines = Lines(), transport = transport(lines, route), url = url
        let opening = Task { try await transport.open(url: url) }
        await pause(0.01)
        transport.close()
        let result = await opening.result
        XCTAssertThrowsError(try result.get()); XCTAssertTrue(lines.all[0].closed)
        await pause(0.1)
        XCTAssertEqual(count.asked, 0, "an app put away while it connects is no failure of the way"); XCTAssertEqual(lines.all.count, 1)
    }
}
