import XCTest
@testable import PairxChatCore

/// A socket the test drives by hand: records what the client sent and pushes frames back.
final class FakeTransport: ChatTransport, @unchecked Sendable {
    let frames: AsyncStream<ServerFrame>
    private var continuation: AsyncStream<ServerFrame>.Continuation?
    /// The client sends off the main actor while a test reads here: without the lock that ends the whole run now and then.
    private let lock = NSLock()
    private var written: [[String: Any]] = []
    private var isClosed = false
    var sent: [[String: Any]] { lock.withLock { written } }
    var opened: URL?
    var closed: Bool { lock.withLock { isClosed } }
    var wasStalled = false
    func stalled() { wasStalled = true }
    init() {
        var stored: AsyncStream<ServerFrame>.Continuation?
        frames = AsyncStream { stored = $0 }
        continuation = stored
    }
    func open(url: URL) async throws { opened = url }
    func send(_ data: Data) async throws {
        if closed { throw ChatError.transport("closed") }
        let frame = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        lock.withLock { written.append(frame) }
    }
    func close() { lock.withLock { isClosed = true }; continuation?.finish() }
    func receive(_ json: String) { continuation?.yield(try! ChatProtocol.decode(json)) }
    func end() { continuation?.finish() }
}
final class FakeTransports: ChatTransportFactory, @unchecked Sendable {
    var made: [FakeTransport] = []
    func make() -> ChatTransport { let t = FakeTransport(); made.append(t); return t }
}

@MainActor final class ChatClientTests: XCTestCase {
    struct Harness {
        let client: ChatClient; let transports: FakeTransports
        var socket: FakeTransport { transports.made.last! }
        var states: [ConnectionState] { recorder.states }
        var identities: [String] { recorder.identities }
        var changes: [ChatChange] { recorder.changes }
        let recorder: Recorder
    }
    final class Recorder { var states: [ConnectionState] = []; var identities: [String] = []; var changes: [ChatChange] = [] }

    func settle() async { for _ in 0..<5 { await Task.yield() }; try? await Task.sleep(nanoseconds: 5_000_000) }
    func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 2, _ what: String = "") async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func connected(requestTimeout: TimeInterval = 0.035) async throws -> Harness {
        let transports = FakeTransports(), recorder = Recorder()
        let client = ChatClient(ticket: { ChatTicket(ticket: "only-in-identify", url: URL(string: "wss://example.invalid/ws/chat")!) },
                                transports: transports, requestTimeout: requestTimeout, handshakeTimeout: 5)
        client.delay = { _ in 0.01 }
        client.onState = { state, _ in recorder.states.append(state) }
        client.onReady = { user, _ in recorder.identities.append(user) }
        client.onChanged = { recorder.changes.append($0) }
        client.start()
        await waitUntil({ transports.made.count == 1 && transports.made[0].sent.count == 1 }, "identify")
        XCTAssertEqual(transports.made.count, 1)
        XCTAssertEqual(transports.made[0].opened?.absoluteString, "wss://example.invalid/ws/chat")
        XCTAssertEqual(transports.made[0].sent.first?["op"] as? String, "identify")
        XCTAssertEqual(transports.made[0].sent.first?["ticket"] as? String, "only-in-identify")
        transports.made[0].receive(#"{"type":"ready","user_id":"1000000000000"}"#)
        await waitUntil({ client.isConnected }, "ready")
        return Harness(client: client, transports: transports, recorder: recorder)
    }

    struct IDPayload: Decodable { let id: String }

    func testCorrelatesOutOfOrderRepliesAndPreservesLargeIDsAsStrings() async throws {
        // Replies come when the test sends them: a request timing out first (35 ms by default) on a busy machine would drop the
        // connection and leave nothing to answer.
        let h = try await connected(requestTimeout: 10)
        defer { h.client.stop() }
        async let first = h.client.request("list", as: IDPayload.self)
        async let second = h.client.request("messages", as: IDPayload.self)
        await waitUntil({ h.socket.sent.count == 3 }, timeout: 10, "two requests")
        // A request that never went fails this test alone, not the whole run.
        func id(_ op: String) throws -> Int {
            try XCTUnwrap(h.socket.sent.first { $0["op"] as? String == op }?["id"] as? Int, "no \(op) request")
        }
        let messagesID = try id("messages"), listID = try id("list")
        h.socket.receive(#"{"id":\#(messagesID),"ok":true,"data":{"id":"999999999999999999"}}"#)
        h.socket.receive(#"{"id":\#(listID),"ok":true,"data":{"id":"999999999999999998"}}"#)
        let firstID = try await first.id, secondID = try await second.id
        XCTAssertEqual(firstID, "999999999999999998"); XCTAssertEqual(secondID, "999999999999999999")
        XCTAssertEqual(h.identities, ["1000000000000"])
        h.socket.receive(#"{"type":"changed"}"#); await waitUntil({ h.changes.count == 1 }, "changed")
        h.socket.receive(#"{"type":"changed","event":"read","conversation_id":"5","reader_id":"7","read_id":"999999999999999997","message_id":3}"#); await waitUntil({ h.changes.count == 2 }, "read change")
        XCTAssertEqual(h.changes.last, ChatChange(event: "read", conversation_id: "5", message_id: nil, reader_id: "7", read_id: "999999999999999997"))
    }

    func testTimeoutDoesNotResendExplicitRetryRetainsTheIdempotencyKey() async throws {
        let h = try await connected()
        defer { h.client.stop() }
        let command: [String: Any] = ["client_message_id": "fixed-key", "text": "hello"]
        do { _ = try await h.client.request("send", command, as: IDPayload.self); XCTFail() } catch { XCTAssertEqual((error as? ChatError)?.code, 504) }
        // The silence has the socket prove itself with a ping; the command itself is not sent again.
        func sends() -> [[String: Any]] { h.socket.sent.filter { $0["op"] as? String == "send" } }
        XCTAssertEqual(sends().count, 1)
        async let retried = h.client.request("send", command, as: IDPayload.self)
        await waitUntil({ sends().count == 2 }, "retry sent")
        XCTAssertEqual(sends()[1]["client_message_id"] as? String, "fixed-key")
        h.socket.receive(#"{"id":\#(sends()[0]["id"] as! Int),"ok":true,"data":{"id":"stale acknowledgement"}}"#)
        h.socket.receive(#"{"id":\#(sends()[1]["id"] as! Int),"ok":true,"data":{"id":"same stored message"}}"#)
        let retriedID = try await retried.id; XCTAssertEqual(retriedID, "same stored message")
    }

    func testStopRejectsPendingWorkAndIgnoresLateResponses() async throws {
        let h = try await connected(requestTimeout: 10)
        let pending = Task { try await h.client.request("send", as: IDPayload.self) }
        await waitUntil({ h.socket.sent.count == 2 }, "send")
        h.client.stop()
        do { _ = try await pending.value; XCTFail() } catch { XCTAssertEqual((error as? ChatError)?.code, 0) }
        h.socket.receive(#"{"type":"ready","user_id":"another-account"}"#); await settle()
        XCTAssertEqual(h.identities, ["1000000000000"])
        XCTAssertTrue(h.socket.closed)
    }

    func testStopsReconnectionWhenTheMobileSessionIsRevoked() async throws {
        let h = try await connected()
        h.socket.receive(#"{"type":"closed","code":401}"#); await waitUntil({ h.states.last == .stopped }, "stopped")
        XCTAssertEqual(h.states.last, .stopped)
        XCTAssertTrue(h.socket.closed)
        do { _ = try await h.client.request("list", as: EmptyPayload.self); XCTFail() } catch {}
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(h.transports.made.count, 1, "no reconnect after a terminal close")
        h.client.stop()
    }

    func testReconnectsWithBackoffWhenTheSocketEnds() async throws {
        let h = try await connected()
        defer { h.client.stop() }
        h.socket.end(); await waitUntil({ h.states.last == .offline }, "offline")
        await waitUntil({ h.transports.made.count == 2 && h.transports.made[1].sent.count == 1 }, "reconnect")
        XCTAssertEqual(h.transports.made.count, 2)
        XCTAssertEqual(h.transports.made[1].sent.first?["op"] as? String, "identify")
        XCTAssertFalse(h.client.isConnected)
    }

    func testOfferedFeaturesOutliveALostConnection() async throws {
        let h = try await connected()
        defer { h.client.stop() }
        XCTAssertFalse(h.client.offers("stories"))
        h.socket.end(); await waitUntil({ h.states.last == .offline }, "offline")
        await waitUntil({ h.transports.made.count == 2 && h.transports.made[1].sent.count == 1 }, "reconnect")
        h.socket.receive(#"{"type":"ready","user_id":"1000000000000","features":["stories"]}"#)
        await waitUntil({ h.client.supports("stories") }, "features")
        h.socket.end(); await waitUntil({ h.states.last == .offline }, "offline again")
        XCTAssertFalse(h.client.supports("stories"))
        XCTAssertTrue(h.client.offers("stories"), "a screen keeps what the server had")
        await waitUntil({ h.transports.made.count == 3 && h.transports.made[2].sent.count == 1 }, "second reconnect")
        h.socket.receive(#"{"type":"ready","user_id":"1000000000000","features":["chat_list"]}"#)
        await waitUntil({ h.client.isConnected }, "ready again")
        XCTAssertFalse(h.client.offers("stories"), "the next ready replaces it")
        XCTAssertTrue(h.client.offers("chat_list"))
    }

    func testANetworkChangeCutsTheBackoffShortAndProbesALiveSocket() async throws {
        let h = try await connected()
        defer { h.client.stop() }
        h.client.delay = { _ in 60 }
        h.socket.end(); await waitUntil({ h.states.last == .offline }, "offline")
        await settle()
        XCTAssertEqual(h.transports.made.count, 1, "sitting out the delay")
        h.client.networkChanged()
        await waitUntil({ h.transports.made.count == 2 && h.transports.made[1].sent.count == 1 }, "reconnect at once")
        h.client.networkChanged()
        await settle()
        XCTAssertEqual(h.transports.made.count, 2, "a connection in progress is left alone")
        h.socket.receive(#"{"type":"ready","user_id":"1000000000000"}"#)
        await waitUntil({ h.client.isConnected }, "ready")
        h.client.networkChanged(probeTimeout: 0.03)
        await waitUntil({ h.socket.sent.last?["op"] as? String == "ping" }, "probe")
        await waitUntil({ h.states.last == .offline }, "a silent socket is dropped")
    }
    /// A new way to the server: a live socket on the old one is replaced at once, without the backoff.
    func testARouteChangeMovesALiveSocketAtOnce() async throws {
        let h = try await connected()
        defer { h.client.stop() }
        h.client.delay = { _ in 60 }
        h.client.routeChanged()
        XCTAssertTrue(h.transports.made[0].closed, "the old socket is closed")
        await waitUntil({ h.transports.made.count == 2 && h.transports.made[1].sent.count == 1 }, "reconnect at once")
        h.socket.receive(#"{"type":"ready","user_id":"1000000000000"}"#)
        await waitUntil({ h.client.isConnected }, "ready again")
        h.client.stop()
        h.client.routeChanged()
        await settle()
        XCTAssertEqual(h.transports.made.count, 2, "a stopped client stays stopped")
    }
    /// A slow socket is not a dead one: what comes while a ping waits for its answer keeps it.
    func testASocketThatStillDeliversIsKeptWithoutThePingsAnswer() async throws {
        let h = try await connected(requestTimeout: 10)
        defer { h.client.stop() }
        h.client.networkChanged(probeTimeout: 0.1)
        await waitUntil({ h.socket.sent.last?["op"] as? String == "ping" }, "probe")
        for _ in 0..<10 {
            h.socket.receive(#"{"type":"changed"}"#)
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertTrue(h.client.isConnected)
        XCTAssertEqual(h.transports.made.count, 1)
        // Then nothing more comes: it is dead after all.
        h.client.networkChanged(probeTimeout: 0.1)
        await waitUntil({ !h.client.isConnected }, "dropped")
    }
    /// A client whose silent sockets prove themselves quickly and are replaced at once.
    private func hasty(requestTimeout: TimeInterval) async throws -> Harness {
        let h = try await connected(requestTimeout: requestTimeout)
        h.client.quiet = 0.1; h.client.proofTimeout = 0.1; h.client.spareAfter = 60; h.client.delay = { _ in 0 }
        return h
    }
    /// The socket after one lost for its silence, ready and asked for the same messages.
    private func second(_ h: Harness) async -> FakeTransport {
        await waitUntil({ h.transports.made.count == 2 && h.transports.made[1].sent.count == 1 }, "replaced")
        h.transports.made[1].receive(#"{"type":"ready","user_id":"7"}"#)
        await waitUntil({ h.transports.made[1].sent.count == 2 }, "asked again")
        return h.transports.made[1]
    }
    /// The chats of someone who has many come slowly, and nothing shows until their frame is whole. The first silence may be a
    /// dead socket, so it is replaced; the next one is given the answer's whole time, or no socket would ever bring it.
    func testALongAnswerThatCostItsSocketIsWaitedForOnTheNext() async throws {
        let h = try await hasty(requestTimeout: 2)
        defer { h.client.stop() }
        async let messages = h.client.request("messages", as: IDPayload.self)
        let socket = await second(h)
        XCTAssertTrue(h.transports.made[0].wasStalled, "its way is looked at")
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertTrue(h.client.isConnected); XCTAssertEqual(h.transports.made.count, 2)
        socket.receive(#"{"id":\#(socket.sent[1]["id"] as! Int),"ok":true,"data":{"id":"1"}}"#)
        let id = try await messages.id
        XCTAssertEqual(id, "1")
    }
    /// Cloudflare without a VPN: the answer begins to come and stops for good. Its time over, the socket goes.
    func testALongAnswerThatNeverCameHoldsNothing() async throws {
        let h = try await hasty(requestTimeout: 0.4)
        defer { h.client.stop() }
        let messages = Task { try await h.client.request("messages", as: IDPayload.self) }
        let socket = await second(h)
        do { _ = try await messages.value; XCTFail() } catch { XCTAssertEqual((error as? ChatError)?.code, 504) }
        await waitUntil({ socket.closed }, timeout: 0.6, "dropped")
        XCTAssertTrue(socket.wasStalled)
    }
    /// A silent server does not keep a chat loading: the longer time is only for a try after one that ran out.
    func testALongAnswerHasItsUsualTimeUntilTheNetworkShowsItselfSlow() async throws {
        let h = try await connected(requestTimeout: 0.3)
        defer { h.client.stop() }
        func ask() async -> TimeInterval {
            let began = Date()
            do { _ = try await h.client.request("messages", as: IDPayload.self); XCTFail() } catch { XCTAssertEqual((error as? ChatError)?.code, 504) }
            return Date().timeIntervalSince(began)
        }
        let first = await ask(), second = await ask()
        XCTAssertLessThan(first, 0.8); XCTAssertGreaterThanOrEqual(second, 0.85)
    }
    /// On another network the socket of the one before is given only the probe's time.
    func testAfterAChangeOfNetworkALongAnswerIsNotWaitedFor() async throws {
        let h = try await connected(requestTimeout: 10)
        defer { h.client.stop() }
        let list = Task { try await h.client.request("list", as: IDPayload.self) }
        await waitUntil({ h.socket.sent.count == 2 }, "list")
        h.client.networkChanged(probeTimeout: 0.1)
        await waitUntil({ !h.client.isConnected }, timeout: 1, "dropped")
        _ = try? await list.value
    }
    /// A connection being made on the old way starts again on the new one.
    func testARouteChangeStartsAConnectionInProgressAgain() async throws {
        let transports = FakeTransports()
        let client = ChatClient(ticket: { ChatTicket(ticket: "t", url: URL(string: "wss://example.invalid")!) }, transports: transports, requestTimeout: 1, handshakeTimeout: 5)
        client.delay = { _ in 60 }
        client.start()
        await waitUntil({ transports.made.first?.sent.count == 1 }, "identify")
        client.routeChanged()
        XCTAssertTrue(transports.made[0].closed)
        await waitUntil({ transports.made.count == 2 && transports.made[1].sent.count == 1 }, "again at once")
        client.stop()
    }
    func testANewMessageArrivesInsideItsEvent() throws {
        let frame = try ChatProtocol.decode(#"{"type":"changed","seq":"41","event":"message","conversation_id":"7","message":{"id":"9007199254740993","conversation_id":"7","sender_id":"2","text":"привет","client_message_id":null,"created_at":1760000000,"edited_at":null,"reply_to_id":"5","reply_preview":{"id":"5","sender_name":"Аня","text":"Фото"},"forward_sender_name":null,"forward_text":null,"media":null,"photo_id":null,"reactions":[]}}"#)
        guard case .changed(let change) = frame else { return XCTFail() }
        XCTAssertEqual(change.seq, 41); XCTAssertEqual(change.event, "message"); XCTAssertNil(change.message_id)
        XCTAssertEqual(change.message?.id, "9007199254740993"); XCTAssertEqual(change.message?.reply_preview?.sender_name, "Аня")
        guard case .changed(let bare) = try ChatProtocol.decode(#"{"type":"changed","seq":"0","message":{"id":7}}"#) else { return XCTFail() }
        XCTAssertNil(bare.message, "what does not decode is fetched"); XCTAssertNil(bare.seq)
    }
    func testIgnoresATicketArrivingAfterAccountDisposal() async throws {
        let transports = FakeTransports()
        var finish: CheckedContinuation<ChatTicket, Error>?
        let gate = Gate()
        let client = ChatClient(ticket: { try await gate.wait() }, transports: transports)
        client.start()
        await settle()
        client.stop()
        await gate.resume(ChatTicket(ticket: "old-session", url: URL(string: "wss://example.invalid")!))
        await settle()
        XCTAssertEqual(transports.made.count, 0)
        _ = finish; finish = nil
    }

    func testTerminalTicketErrorsStopTheClient() async throws {
        let transports = FakeTransports(), recorder = Recorder()
        let client = ChatClient(ticket: { throw ChatError.ticket(code: 403, message: "Доступ к чату закрыт.") }, transports: transports)
        client.onState = { state, _ in recorder.states.append(state) }
        client.start(); await waitUntil({ recorder.states.count == 2 }, "stopped")
        XCTAssertEqual(recorder.states, [.connecting, .stopped])
        XCTAssertEqual(transports.made.count, 0)
    }

    func testAServiceThatIsRestartingIsRetriedNotGivenUp() async throws {
        let transports = FakeTransports(), recorder = Recorder()
        let attempts = Attempts()
        let client = ChatClient(ticket: {
            if await attempts.next() == 1 { throw ChatError.ticket(code: 503, message: "Сервис перезапускается.") }
            return ChatTicket(ticket: "t", url: URL(string: "wss://example.invalid")!)
        }, transports: transports)
        client.delay = { _ in 0.01 }
        client.onState = { state, _ in recorder.states.append(state) }
        client.start(); await waitUntil({ transports.made.count == 1 }, "a second attempt opens a socket")
        XCTAssertEqual(Array(recorder.states.prefix(3)), [.connecting, .offline, .connecting], "a 503 is a pause, not a stop")
        client.stop()
    }

    func testTheFirstReconnectComesAlmostAtOnce() {
        let client = ChatClient(ticket: { throw ChatError.ticket(code: 0, message: "") }, transports: FakeTransports())
        for _ in 0..<50 { XCTAssertLessThan(client.delay(0), 0.5) }
        XCTAssertGreaterThanOrEqual(client.delay(1), 1)
        XCTAssertLessThanOrEqual(client.delay(9), 15.3)
    }
}

actor Attempts {
    private var count = 0
    func next() -> Int { count += 1; return count }
}

actor Gate {
    private var continuation: CheckedContinuation<ChatTicket, Error>?
    private var value: ChatTicket?
    func wait() async throws -> ChatTicket {
        if let value { return value }
        return try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func resume(_ ticket: ChatTicket) { value = ticket; continuation?.resume(returning: ticket); continuation = nil }
}
