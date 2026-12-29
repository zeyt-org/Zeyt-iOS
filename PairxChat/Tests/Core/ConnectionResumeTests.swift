import XCTest
@testable import PairxChatCore

/// Reconnecting: with the resume key instead of a ticket, at the moment a release
/// asks for, and telling the server when the app is away.
@MainActor final class ConnectionResumeTests: XCTestCase {
    final class Tickets: @unchecked Sendable { var count = 0 }

    func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 2, _ what: String = "") async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func make() async -> (ChatClient, FakeTransports, Tickets) {
        let transports = FakeTransports(), tickets = Tickets()
        let client = ChatClient(ticket: { tickets.count += 1; return ChatTicket(ticket: "ticket", url: URL(string: "wss://example.invalid/ws/chat")!) },
                                transports: transports, requestTimeout: 0.5, handshakeTimeout: 5)
        client.delay = { _ in 0.01 }
        client.start()
        await waitUntil({ transports.made.count == 1 && transports.made[0].sent.count == 1 }, "identify")
        transports.made[0].receive(#"{"type":"ready","user_id":"7","features":["app_state","resume","reconnect"],"resume":"key-1"}"#)
        await waitUntil({ client.isConnected }, "ready")
        return (client, transports, tickets)
    }

    func testAReconnectUsesTheResumeKeyWithoutATicket() async {
        let (client, transports, tickets) = await make()
        XCTAssertEqual(tickets.count, 1)
        XCTAssertEqual(transports.made[0].sent[0]["capabilities"] as? [String], ["groups", "polls", "calls", "voice_channels", "resume", "stories", "apps", "formatting", "call_records", "app_present", "channels", "notifications", "stickers", "call_confirm", "threads", "thread_hints", "encrypted_media", "unsupported", "contacts", "message_requests", "bots", "bot_drafts", "auto_delete"])
        transports.made[0].end()
        await waitUntil({ transports.made.count == 2 && transports.made[1].sent.count == 1 }, "reconnect")
        let identify = transports.made[1].sent[0]
        XCTAssertEqual(identify["resume"] as? String, "key-1")
        XCTAssertNil(identify["ticket"])
        XCTAssertEqual(transports.made[1].opened?.absoluteString, "wss://example.invalid/ws/chat")
        XCTAssertEqual(tickets.count, 1, "no ticket asked for")
        client.stop()
    }

    func testARefusedResumeKeyFallsBackToATicketAtOnce() async {
        let (client, transports, tickets) = await make()
        transports.made[0].end()
        await waitUntil({ transports.made.count == 2 && transports.made[1].sent.count == 1 }, "resume attempt")
        transports.made[1].receive(#"{"type":"closed","code":401}"#)
        await waitUntil({ transports.made.count == 3 && transports.made[2].sent.count == 1 }, "ticket attempt")
        XCTAssertEqual(transports.made[2].sent[0]["ticket"] as? String, "ticket")
        XCTAssertEqual(tickets.count, 2)
        transports.made[2].receive(#"{"type":"ready","user_id":"7"}"#)
        await waitUntil({ client.isConnected }, "ready with the ticket")
        client.stop()
    }

    /// A block is said with 403: the ticket is asked once more, and its refusal is final.
    func testABlockIsAskedOnceMoreWithATicketAndThenFinal() async {
        let (client, transports, tickets) = await make()
        var states: [ConnectionState] = []
        client.onState = { state, _ in states.append(state) }
        transports.made[0].end()
        await waitUntil({ transports.made.count == 2 && transports.made[1].sent.count == 1 }, "resume attempt")
        transports.made[1].receive(#"{"type":"closed","code":403}"#)
        await waitUntil({ transports.made.count == 3 && transports.made[2].sent.count == 1 }, "ticket attempt")
        XCTAssertEqual(transports.made[2].sent[0]["ticket"] as? String, "ticket")
        XCTAssertEqual(tickets.count, 2)
        transports.made[2].receive(#"{"type":"closed","code":403}"#)
        await waitUntil({ states.last == .stopped }, "stopped")
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(transports.made.count, 3, "and nothing after it")
        client.stop()
    }

    /// A service is away for a moment: the key stays, the pauses grow, and nobody is asked for a ticket.
    func testATemporaryRefusalKeepsTheKeyAndTheGrowingPauses() async {
        let (client, transports, tickets) = await make()
        var tries: [Int] = []
        client.delay = { tries.append($0); return 0.01 }
        transports.made[0].end()
        for (index, frame) in [#"{"type":"closed","code":503}"#, #"{"type":"closed","code":429}"#, #"{"type":"closed","message":"Not connected yet"}"#].enumerated() {
            await waitUntil({ transports.made.count == index + 2 && transports.made[index + 1].sent.count == 1 }, "attempt \(index + 1)")
            XCTAssertEqual(transports.made[index + 1].sent[0]["resume"] as? String, "key-1")
            transports.made[index + 1].receive(frame)
        }
        await waitUntil({ transports.made.count == 5 && transports.made[4].sent.count == 1 }, "the attempt that goes through")
        XCTAssertEqual(transports.made[4].sent[0]["resume"] as? String, "key-1")
        XCTAssertNil(transports.made[4].sent[0]["ticket"])
        transports.made[4].receive(#"{"type":"ready","user_id":"7","resume":"key-2"}"#)
        await waitUntil({ client.isConnected }, "ready")
        XCTAssertEqual(tickets.count, 1, "no ticket asked for")
        XCTAssertEqual(tries, [0, 1, 2, 3], "each pause is the next one")
        client.stop()
    }

    /// A key that is refused for ever with a passing code does not hold the client: after four refusals a ticket is asked for.
    func testAKeyRefusedAgainAndAgainGivesWayToATicket() async {
        let (client, transports, tickets) = await make()
        transports.made[0].end()
        for attempt in 1...4 {
            await waitUntil({ transports.made.count == attempt + 1 && transports.made[attempt].sent.count == 1 }, "attempt \(attempt)")
            XCTAssertEqual(transports.made[attempt].sent[0]["resume"] as? String, "key-1")
            transports.made[attempt].receive(#"{"type":"closed","code":503}"#)
        }
        await waitUntil({ transports.made.count == 6 && transports.made[5].sent.count == 1 }, "ticket attempt")
        XCTAssertEqual(transports.made[5].sent[0]["ticket"] as? String, "ticket")
        XCTAssertNil(transports.made[5].sent[0]["resume"])
        XCTAssertEqual(tickets.count, 2)
        transports.made[5].receive(#"{"type":"ready","user_id":"7","resume":"key-2"}"#)
        await waitUntil({ client.isConnected }, "ready with the ticket")
        client.stop()
    }

    func testAReleaseMovesTheClientWithoutCallingItALoss() async {
        let (client, transports, _) = await make()
        client.delay = { _ in 30 }
        transports.made[0].receive(#"{"type":"reconnect","after_ms":20}"#)
        await waitUntil({ client.movingSince != nil }, "moving")
        transports.made[0].end()
        await waitUntil({ transports.made.count == 2 && transports.made[1].sent.count == 1 }, "moved at the asked moment, not after the backoff")
        transports.made[1].receive(#"{"type":"ready","user_id":"7","resume":"key-2"}"#)
        await waitUntil({ client.isConnected }, "ready")
        XCTAssertNil(client.movingSince)
        client.stop()
    }

    func testTheServerLearnsWhenTheAppIsAway() async {
        let (client, transports, _) = await make()
        client.setAppActive(false)
        await waitUntil({ transports.made[0].sent.count == 2 }, "app_state")
        XCTAssertEqual(transports.made[0].sent[1]["op"] as? String, "app_state")
        XCTAssertEqual(transports.made[0].sent[1]["active"] as? Bool, false)
        // A socket opened while away says so right after `ready`.
        transports.made[0].end()
        await waitUntil({ transports.made.count == 2 && transports.made[1].sent.count == 1 }, "reconnect")
        transports.made[1].receive(#"{"type":"ready","user_id":"7","features":["app_state"]}"#)
        await waitUntil({ transports.made[1].sent.count == 2 }, "app_state on the new socket")
        XCTAssertEqual(transports.made[1].sent[1]["active"] as? Bool, false)
        client.stop()
    }

    func testAPeerWhoBlinksDuringAReleaseStaysOnline() {
        var state = PresenceState()
        let now = Date()
        let dialog = Conversation(id: "1", peer_id: "5", name: "Аня")
        state.received(user: "5", online: true, seenAt: nil, now: now)
        state.received(user: "5", online: false, seenAt: now.timeIntervalSince1970, now: now)
        XCTAssertEqual(state.of(dialog, now: now.addingTimeInterval(2))?.online, true, "settling")
        XCTAssertEqual(state.of(dialog, now: now.addingTimeInterval(6))?.online, false, "gone once settled")
        state.received(user: "5", online: true, seenAt: nil, now: now.addingTimeInterval(3))
        XCTAssertEqual(state.of(dialog, now: now.addingTimeInterval(6))?.online, true, "back before it settled")
    }
}
