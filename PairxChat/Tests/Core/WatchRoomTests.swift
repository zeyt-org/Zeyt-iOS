import XCTest
@testable import PairxChatCore

@MainActor
final class WatchRoomTests: XCTestCase {
    func testEndpointDerivationFromChatWebSocketURL() {
        let prod = URL(string: "wss://api.pairx.org/ws/chat")!
        XCTAssertEqual(
            WatchRoomEndpoint.webSocketURL(fromChatURL: prod, conversationID: "42")?.absoluteString,
            "wss://api.pairx.org/ws/watch/42"
        )
        XCTAssertEqual(
            WatchRoomEndpoint.statusURL(fromChatURL: prod, conversationID: "42")?.absoluteString,
            "https://api.pairx.org/api/mobile/v2/watch/rooms/42/status"
        )

        let local = URL(string: "ws://127.0.0.1:18081/ws/chat?foo=1")!
        XCTAssertEqual(
            WatchRoomEndpoint.webSocketURL(fromChatURL: local, conversationID: "grp-1")?.absoluteString,
            "ws://127.0.0.1:18081/ws/watch/grp-1"
        )
        XCTAssertEqual(
            WatchRoomEndpoint.statusURL(fromChatURL: local, conversationID: "grp-1")?.absoluteString,
            "http://127.0.0.1:18081/api/mobile/v2/watch/rooms/grp-1/status"
        )
    }

    func testServerAnchoredPlaybackDriftCalculation() {
        let playing = WatchPlayback(
            status: "playing",
            positionMs: 10_000,
            rate: 1.5,
            anchorServerMs: 1_000_000,
            mediaID: "v1",
            updatedBy: "101"
        )
        // After 4_000 ms at 1.5x, expected = 10_000 + 6_000 = 16_000 ms
        XCTAssertEqual(playing.expectedPositionMs(atServerTimeMs: 1_004_000), 16_000)

        let paused = WatchPlayback(
            status: "paused",
            positionMs: 10_000,
            rate: 1.0,
            anchorServerMs: 1_000_000,
            updatedBy: "101"
        )
        XCTAssertEqual(paused.expectedPositionMs(atServerTimeMs: 1_020_000), 10_000)
    }

    func testIncomingFramesMaintainMonotonicRevAndClockSync() {
        let store = WatchRoomStore(preview: false)
        var navigated: [URL] = []
        var playbacks: [WatchPlayback] = []
        store.onRemoteNavigate = { url, _ in navigated.append(url) }
        store.onRemotePlayback = { pb in playbacks.append(pb) }

        store.handleIncoming([
            "type": "hello",
            "rev": 3,
            "server_time_ms": 2_000_000,
            "until": Int64(Date().timeIntervalSince1970) + 300,
            "you": ["user_id": "101", "name": "Alice"],
            "room": [
                "conversation_id": "42",
                "host_id": "101",
                "host_name": "Alice",
                "control_mode": "host_only",
                "url": "https://zeyt.org",
                "title": "Zeyt",
                "started_at_ms": 1_999_000,
                "participants": [
                    ["user_id": "101", "name": "Alice", "joined_at_ms": 1_999_000, "reconnecting": false],
                    ["user_id": "102", "name": "Bob", "joined_at_ms": 1_999_500, "reconnecting": false],
                ],
            ],
        ])

        XCTAssertEqual(store.phase, .connected)
        XCTAssertTrue(store.isHost)
        XCTAssertEqual(store.room?.rev, 3)
        XCTAssertEqual(navigated.map(\.absoluteString), ["https://zeyt.org"])
        XCTAssertEqual(store.status(for: "42")?.viewersCount, 2)

        // Stale rev <= 3 must be ignored
        store.handleIncoming([
            "type": "navigated",
            "rev": 2,
            "url": "https://stale.example.org",
            "title": "Stale",
            "navigated_by": ["user_id": "102", "name": "Bob"],
        ])
        XCTAssertEqual(store.room?.url?.absoluteString, "https://zeyt.org")

        // Valid remote playback (rev 4)
        store.handleIncoming([
            "type": "playback",
            "rev": 4,
            "playback": [
                "status": "playing",
                "position_ms": 5_000,
                "rate": 1.0,
                "anchor_server_ms": 2_001_000,
                "updated_by": "102",
            ],
        ])
        XCTAssertEqual(playbacks.count, 1)
        XCTAssertEqual(store.room?.playback?.positionMs, 5_000)

        // Valid remote navigate (rev 5) resets playback and fires callback
        store.handleIncoming([
            "type": "navigated",
            "rev": 5,
            "url": "https://zeyt.org/about",
            "title": "About",
            "navigated_by": ["user_id": "102", "name": "Bob"],
        ])
        XCTAssertNil(store.room?.playback)
        XCTAssertEqual(navigated.last?.absoluteString, "https://zeyt.org/about")

        // Host transfer to Bob
        store.handleIncoming([
            "type": "host_changed",
            "rev": 6,
            "host_id": "102",
            "host_name": "Bob",
            "reason": "transfer",
        ])
        XCTAssertFalse(store.isHost)
        XCTAssertFalse(store.canNavigate)

        // Control mode switch to everyone allows navigation again
        store.handleIncoming([
            "type": "control_mode",
            "rev": 7,
            "control_mode": "everyone",
            "updated_by": "102",
        ])
        XCTAssertTrue(store.canNavigate)
    }

    func testDemoRoomLifecycleAndRejoinStatus() async {
        let store = WatchRoomStore(preview: true)
        store.demoPeerDelay = 0.02
        let url1 = URL(string: "https://zeyt.org")!
        store.joinOrStart(conversationID: "chat-1", conversationTitle: "Lucas", initialURL: url1, initialTitle: "Zeyt")

        XCTAssertEqual(store.phase, .connected)
        XCTAssertTrue(store.isHost)
        for _ in 0..<200 where store.room?.participants.count != 2 { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(store.room?.participants.count, 2)
        XCTAssertEqual(store.status(for: "chat-1")?.viewersCount, 2)

        store.setControlMode(.everyone)
        XCTAssertEqual(store.room?.controlMode, .everyone)

        // Leaving demo room promotes peer and keeps banner visible for rejoin testing
        store.leave()
        XCTAssertEqual(store.phase, .idle)
        XCTAssertEqual(store.status(for: "chat-1")?.hostName, "Lucas")
        XCTAssertEqual(store.status(for: "chat-1")?.viewersCount, 1)

        // Rejoining restores room; closing removes status completely
        store.joinOrStart(conversationID: "chat-1", conversationTitle: "Lucas", initialURL: nil, initialTitle: "")
        XCTAssertEqual(store.phase, .connected)
        XCTAssertFalse(store.isHost)

        // Promote back via demo peer wouldn't happen unless host; test fresh room close
        store.leave()
        store.resetForAccountSwitch()
        XCTAssertNil(store.status(for: "chat-1"))
    }

    func testTicketCachingReusesValidTicketUntilForcedOrAccountReset() async throws {
        let store = WatchRoomStore(preview: false)
        var calls = 0
        let futureExp = Int64(Date().timeIntervalSince1970) + 600
        let payloadData = try JSONSerialization.data(withJSONObject: ["exp": futureExp])
        let b64Payload = payloadData.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let fakeJWT = "eyJhbGciOiJIUzI1NiJ9.\(b64Payload).sig"

        store.configure(preview: false) {
            calls += 1
            return ChatTicket(ticket: fakeJWT, url: URL(string: "wss://api.pairx.org/ws/chat")!)
        }

        let t1 = try await store.validTicket()
        let t2 = try await store.validTicket()
        XCTAssertEqual(t1.ticket, t2.ticket)
        XCTAssertEqual(calls, 1)

        _ = try await store.validTicket(forceRefresh: true)
        XCTAssertEqual(calls, 2)

        store.resetForAccountSwitch()
        _ = try await store.validTicket()
        XCTAssertEqual(calls, 3)
    }

    func testCanonicalURLMatchingAndAntiLoopNavigation() {
        // Equivalent the server's code variants
        XCTAssertTrue(WatchURLNormalizer.isEquivalent(
            URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
            URL(string: "https://m.youtube.com/watch?v=dQw4w9WgXcQ")
        ))
        XCTAssertTrue(WatchURLNormalizer.isEquivalent(
            URL(string: "https://youtu.be/dQw4w9WgXcQ?si=share123"),
            URL(string: "https://m.youtube.com/watch?v=dQw4w9WgXcQ&feature=youtu.be")
        ))
        XCTAssertTrue(WatchURLNormalizer.isEquivalent(
            URL(string: "http://www.example.com/article/?b=2&a=1&utm_source=tg&fbclid=abc"),
            URL(string: "https://example.com/article?a=1&b=2#comments")
        ))
        XCTAssertTrue(WatchURLNormalizer.isEquivalent(
            URL(string: "https://en.m.wikipedia.org/wiki/Swift"),
            URL(string: "https://en.wikipedia.org/wiki/Swift/")
        ))
        XCTAssertTrue(WatchURLNormalizer.isEquivalent(
            URL(string: "http://example.com:80/page"),
            URL(string: "https://example.com:443/page/")
        ))
        XCTAssertTrue(WatchURLNormalizer.isEquivalent(nil, nil))

        // Distinct destinations must remain distinct
        XCTAssertFalse(WatchURLNormalizer.isEquivalent(
            URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"),
            URL(string: "https://www.youtube.com/watch?v=otherVideo1")
        ))
        XCTAssertFalse(WatchURLNormalizer.isEquivalent(
            URL(string: "https://spa.example.com/#/video/1"),
            URL(string: "https://spa.example.com/#/video/2")
        ))
        XCTAssertFalse(WatchURLNormalizer.isEquivalent(
            URL(string: "http://localhost:8080/a"),
            URL(string: "http://localhost:3000/a")
        ))
        XCTAssertFalse(WatchURLNormalizer.isEquivalent(nil, URL(string: "https://zeyt.org")))

        // Non-host viewer receiving a mobile redirect must NOT send navigate or trigger "only host can navigate"
        let viewerStore = WatchRoomStore(preview: false)
        var sentFrames: [[String: Any]] = []
        var notices: [String] = []
        var remoteNavigates: [URL] = []
        viewerStore.onSendFrameForTesting = { sentFrames.append($0) }
        viewerStore.onNotice = { notices.append($0) }
        viewerStore.onRemoteNavigate = { url, _ in remoteNavigates.append(url) }

        viewerStore.handleIncoming([
            "type": "hello",
            "rev": 1,
            "server_time_ms": 2_000_000,
            "you": ["user_id": "102", "name": "Bob"],
            "room": [
                "conversation_id": "42",
                "host_id": "101",
                "host_name": "Alice",
                "control_mode": "host_only",
                "url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
                "title": "Video",
                "started_at_ms": 1_999_000,
                "participants": [
                    ["user_id": "101", "name": "Alice", "joined_at_ms": 1_999_000, "reconnecting": false],
                    ["user_id": "102", "name": "Bob", "joined_at_ms": 1_999_500, "reconnecting": false],
                ],
            ],
        ])
        XCTAssertEqual(remoteNavigates.count, 1)

        // Canonical redirect from desktop to mobile YouTube is silently ignored
        viewerStore.navigate(
            url: URL(string: "https://m.youtube.com/watch?v=dQw4w9WgXcQ&si=xyz&utm_source=yt")!,
            title: "Video"
        )
        XCTAssertTrue(sentFrames.isEmpty)
        XCTAssertTrue(notices.isEmpty)

        // Navigating to an actually different video as non-host triggers the host-only notice
        viewerStore.navigate(
            url: URL(string: "https://m.youtube.com/watch?v=otherVideo1")!,
            title: "Other"
        )
        XCTAssertTrue(sentFrames.isEmpty)
        XCTAssertEqual(notices, [Strings.Browser.watchOnlyHostNavigate])

        // Reconnect hello with canonically equivalent URL does not fire redundant remote navigation
        viewerStore.handleIncoming([
            "type": "hello",
            "rev": 2,
            "server_time_ms": 2_001_000,
            "you": ["user_id": "102", "name": "Bob"],
            "room": [
                "conversation_id": "42",
                "host_id": "101",
                "host_name": "Alice",
                "control_mode": "host_only",
                "url": "https://m.youtube.com/watch?v=dQw4w9WgXcQ",
                "title": "Video",
                "started_at_ms": 1_999_000,
                "participants": [
                    ["user_id": "101", "name": "Alice", "joined_at_ms": 1_999_000, "reconnecting": false],
                    ["user_id": "102", "name": "Bob", "joined_at_ms": 1_999_500, "reconnecting": false],
                ],
            ],
        ])
        XCTAssertEqual(remoteNavigates.count, 1)
    }

    func testReactionsParsingSendingAndDemoMode() {
        // Live mode: allowlist filtering + ephemeral incoming reaction without rev bump
        let liveStore = WatchRoomStore(preview: false)
        var sentFrames: [[String: Any]] = []
        var received: [WatchReaction] = []
        liveStore.onSendFrameForTesting = { sentFrames.append($0) }
        liveStore.onReaction = { received.append($0) }

        liveStore.handleIncoming([
            "type": "hello",
            "rev": 5,
            "server_time_ms": 3_000_000,
            "you": ["user_id": "101", "name": "Alice"],
            "room": [
                "conversation_id": "42",
                "host_id": "101",
                "host_name": "Alice",
                "control_mode": "host_only",
                "url": "https://zeyt.org",
                "title": "Zeyt",
                "started_at_ms": 2_999_000,
                "participants": [
                    ["user_id": "101", "name": "Alice", "joined_at_ms": 2_999_000, "reconnecting": false],
                ],
            ],
        ])

        liveStore.sendReaction("🔥")
        liveStore.sendReaction("💩") // disallowed, must be ignored
        XCTAssertEqual(sentFrames.count, 1)
        XCTAssertEqual(sentFrames[0]["type"] as? String, "reaction")
        XCTAssertEqual(sentFrames[0]["emoji"] as? String, "🔥")

        liveStore.handleIncoming([
            "type": "reaction",
            "user_id": "102",
            "name": "Bob",
            "emoji": "🔥",
            "server_time_ms": 3_000_500,
        ])
        liveStore.handleIncoming([
            "type": "reaction",
            "user_id": "102",
            "name": "Bob",
            "emoji": "🚀", // disallowed, must be dropped
            "server_time_ms": 3_000_600,
        ])
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(received[0].userID, "102")
        XCTAssertEqual(received[0].name, "Bob")
        XCTAssertEqual(received[0].emoji, "🔥")
        XCTAssertEqual(received[0].serverTimeMs, 3_000_500)
        XCTAssertEqual(liveStore.room?.rev, 5) // reactions never bump rev

        // Demo/preview mode: allowed emoji emits locally, disallowed ignored
        let demoStore = WatchRoomStore(preview: true)
        var demoReactions: [WatchReaction] = []
        demoStore.onReaction = { demoReactions.append($0) }
        demoStore.joinOrStart(conversationID: "chat-demo", conversationTitle: "Lucas", initialURL: URL(string: "https://zeyt.org"), initialTitle: "Zeyt")

        demoStore.sendReaction("❤️")
        demoStore.sendReaction("🤖")
        XCTAssertEqual(demoReactions.count, 1)
        XCTAssertEqual(demoReactions[0].userID, "demo-me")
        XCTAssertEqual(demoReactions[0].emoji, "❤️")
    }

    func testBufferingStateTransitionsDeduplicationAndNavigateReset() throws {
        // Codable backwards-compatibility when `buffering` key is absent
        let legacyJSON = Data("""
        {"userID":"101","name":"Alice","joinedAtMs":1000,"reconnecting":false}
        """.utf8)
        let decodedLegacy = try JSONDecoder().decode(WatchParticipant.self, from: legacyJSON)
        XCTAssertFalse(decodedLegacy.buffering)

        // Live mode parsing, deduplication, and navigate reset
        let liveStore = WatchRoomStore(preview: false)
        var sentFrames: [[String: Any]] = []
        liveStore.onSendFrameForTesting = { sentFrames.append($0) }

        liveStore.handleIncoming([
            "type": "hello",
            "rev": 1,
            "server_time_ms": 4_000_000,
            "you": ["user_id": "101", "name": "Alice"],
            "room": [
                "conversation_id": "42",
                "host_id": "101",
                "host_name": "Alice",
                "control_mode": "host_only",
                "url": "https://zeyt.org/v1",
                "title": "V1",
                "started_at_ms": 3_999_000,
                "participants": [
                    ["user_id": "101", "name": "Alice", "joined_at_ms": 3_999_000, "reconnecting": false],
                    ["user_id": "102", "name": "Bob", "joined_at_ms": 3_999_100, "reconnecting": false, "buffering": true],
                ],
            ],
        ])
        XCTAssertEqual(liveStore.room?.participants.first(where: { $0.userID == "101" })?.buffering, false)
        XCTAssertEqual(liveStore.room?.participants.first(where: { $0.userID == "102" })?.buffering, true)

        // Deduplicated buffering transitions
        liveStore.sendBuffering(false) // already false -> ignored
        XCTAssertTrue(sentFrames.isEmpty)

        liveStore.sendBuffering(true)
        liveStore.sendBuffering(true) // duplicate -> ignored
        XCTAssertEqual(sentFrames.count, 1)
        XCTAssertEqual(sentFrames[0]["type"] as? String, "buffering")
        XCTAssertEqual(sentFrames[0]["buffering"] as? Bool, true)

        liveStore.sendBuffering(false)
        liveStore.sendBuffering(false) // duplicate -> ignored
        XCTAssertEqual(sentFrames.count, 2)
        XCTAssertEqual(sentFrames[1]["buffering"] as? Bool, false)

        // Set buffering true, then incoming `navigated` resets all participants' buffering & dedup state
        liveStore.sendBuffering(true)
        XCTAssertEqual(sentFrames.count, 3)

        liveStore.handleIncoming([
            "type": "participants",
            "rev": 2,
            "participants": [
                ["user_id": "101", "name": "Alice", "joined_at_ms": 3_999_000, "reconnecting": false, "buffering": true],
                ["user_id": "102", "name": "Bob", "joined_at_ms": 3_999_100, "reconnecting": false, "buffering": true],
            ],
        ])
        XCTAssertTrue(liveStore.room?.participants.allSatisfy(\.buffering) == true)

        liveStore.handleIncoming([
            "type": "navigated",
            "rev": 3,
            "url": "https://zeyt.org/v2",
            "title": "V2",
            "navigated_by": ["user_id": "101", "name": "Alice"],
        ])
        XCTAssertTrue(liveStore.room?.participants.allSatisfy { !$0.buffering } == true)

        // Because navigate reset local dedup state, buffering=true can be sent again
        liveStore.sendBuffering(true)
        XCTAssertEqual(sentFrames.count, 4)
        XCTAssertEqual(sentFrames[3]["buffering"] as? Bool, true)

        // Incoming `participants` frame clearing our buffering flag reconciles `lastSentBuffering`
        liveStore.handleIncoming([
            "type": "participants",
            "rev": 4,
            "participants": [
                ["user_id": "101", "name": "Alice", "joined_at_ms": 3_999_000, "reconnecting": false, "buffering": false],
                ["user_id": "102", "name": "Bob", "joined_at_ms": 3_999_100, "reconnecting": false, "buffering": false],
            ],
        ])
        liveStore.sendBuffering(true)
        XCTAssertEqual(sentFrames.count, 5)
        XCTAssertEqual(sentFrames[4]["buffering"] as? Bool, true)

        // Demo mode buffering & navigate reset
        let demoStore = WatchRoomStore(preview: true)
        demoStore.joinOrStart(conversationID: "chat-demo", conversationTitle: "Lucas", initialURL: URL(string: "https://zeyt.org/1"), initialTitle: "1")
        let revBefore = demoStore.room?.rev ?? 0

        demoStore.sendBuffering(true)
        XCTAssertEqual(demoStore.room?.participants.first(where: { $0.userID == "demo-me" })?.buffering, true)
        XCTAssertEqual(demoStore.room?.rev, revBefore + 1)

        // Duplicate sendBuffering(true) is a no-op
        demoStore.sendBuffering(true)
        XCTAssertEqual(demoStore.room?.rev, revBefore + 1)

        // Navigating in demo resets buffering
        demoStore.navigate(url: URL(string: "https://zeyt.org/2")!, title: "2")
        XCTAssertEqual(demoStore.room?.participants.first(where: { $0.userID == "demo-me" })?.buffering, false)
    }

    func testPlaybackExtrapolationNeverRunsBackward() {
        let playing = WatchPlayback(
            status: "playing",
            positionMs: 10_000,
            rate: 1.0,
            anchorServerMs: 1_000_000,
            updatedBy: "101"
        )
        // At serverTime = 1_010_000, expected = 20_000 ms
        let t = Int64(1_010_000)
        XCTAssertEqual(playing.expectedPositionMs(atServerTimeMs: t), 20_000)

        // Clock skew (serverTime < anchorServerMs) never extrapolates backward
        XCTAssertEqual(playing.expectedPositionMs(atServerTimeMs: 999_000), 10_000)
    }

    func testCloseCode4000IsTerminalWithoutReconnectLoop() {
        let store = WatchRoomStore(preview: false)
        var notices: [String] = []
        store.onNotice = { notices.append($0) }

        store.handleIncoming([
            "type": "hello",
            "rev": 1,
            "server_time_ms": 2_000_000,
            "you": ["user_id": "101", "name": "Alice"],
            "room": [
                "conversation_id": "42",
                "host_id": "101",
                "host_name": "Alice",
                "control_mode": "host_only",
                "url": "https://zeyt.org",
                "title": "Zeyt",
                "started_at_ms": 1_999_000,
                "participants": [
                    ["user_id": "101", "name": "Alice", "joined_at_ms": 1_999_000, "reconnecting": false],
                ],
            ],
        ])
        XCTAssertEqual(store.phase, .connected)

        store.handleIncoming([
            "type": "error",
            "code": "invalid_url",
            "message": "Only http and https URLs are supported.",
        ])
        store.handleDisconnect(closeCode: 4000, reason: "invalid_url")

        XCTAssertEqual(store.phase, .idle)
        XCTAssertNil(store.room)
        // One notice, and one that is also true for an address the server refuses for another reason (local network).
        XCTAssertEqual(notices, [Strings.Browser.watchPageUnsupported])
    }

    // MARK: - Commands, echoes and lost frames

    /// A store in a room, what it sent and what it asked the page to do.
    @MainActor private final class Seat {
        let store = WatchRoomStore()
        var sent: [[String: Any]] = []
        var applied: [WatchPlayback] = []
        var opened: [String] = []
        var notices: [String] = []
        var actors: [String] = []

        init() {
            store.onSendFrameForTesting = { [unowned self] in self.sent.append($0) }
            store.onRemotePlayback = { [unowned self] in self.applied.append($0) }
            store.onRemoteNavigate = { [unowned self] url, _ in self.opened.append(url.absoluteString) }
            store.onNotice = { [unowned self] in self.notices.append($0) }
            store.onPlaybackChangedBy = { [unowned self] name, _ in self.actors.append(name) }
        }

        func frames(_ type: String) -> [[String: Any]] { sent.filter { $0["type"] as? String == type } }

        func hello(
            me: String = "101", host: String = "101", rev: Int = 1, started: Int64 = 1_000, mode: String = "host_only",
            url: String? = "https://zeyt.org/film", members: [String] = ["101", "102"], playback: [String: Any]? = nil
        ) {
            var room: [String: Any] = [
                "conversation_id": "42", "host_id": host, "host_name": "n\(host)", "control_mode": mode, "title": "",
                "started_at_ms": started,
                "participants": members.map { ["user_id": $0, "name": "n\($0)", "joined_at_ms": 1, "reconnecting": false] },
            ]
            room["url"] = url
            room["playback"] = playback
            store.handleIncoming([
                "type": "hello", "rev": rev, "server_time_ms": Self.now(), "you": ["user_id": me, "name": "me"], "room": room,
            ])
        }

        func playback(_ rev: Int, by user: String, _ status: String = "playing", at position: Int = 5_000, media: String? = nil) {
            store.handleIncoming(["type": "playback", "rev": rev, "playback": Self.state(by: user, status, at: position, media: media)])
        }

        static func state(by user: String, _ status: String = "playing", at position: Int = 5_000, media: String? = nil) -> [String: Any] {
            var result: [String: Any] = [
                "status": status, "position_ms": position, "rate": 1.0, "anchor_server_ms": now(), "updated_by": user,
            ]
            result["media_id"] = media
            return result
        }

        static func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1_000) }
    }

    func testOlderCommandOfSomebodyElseDoesNotUndoMine() {
        let seat = Seat()
        seat.hello()
        seat.store.sendPlayback(status: "paused", positionMs: 9_000, rate: 1, mediaID: "v1:d600")
        // Theirs reached the room first, mine comes right after it and wins.
        seat.playback(2, by: "102")
        XCTAssertEqual(seat.applied.count, 0)
        seat.playback(3, by: "101", "paused", at: 9_000)
        XCTAssertEqual(seat.applied.count, 0)
        XCTAssertEqual(seat.store.room?.playback?.status, "paused")
        // From here on the room leads again.
        seat.playback(4, by: "102")
        XCTAssertEqual(seat.applied.map(\.updatedBy), ["102"])
        XCTAssertEqual(seat.actors, ["n102"])
    }

    func testMyOtherDeviceIsFollowed() {
        let seat = Seat()
        seat.hello(host: "102")
        seat.playback(2, by: "101", "paused")
        XCTAssertEqual(seat.applied.map(\.status), ["paused"])
        XCTAssertEqual(seat.actors, [], "no notice about myself")
        seat.store.handleIncoming([
            "type": "navigated", "rev": 3, "url": "https://zeyt.org/next", "title": "", "navigated_by": ["user_id": "101", "name": "me"],
        ])
        XCTAssertEqual(seat.opened, ["https://zeyt.org/film", "https://zeyt.org/next"])
    }

    func testScrubbingSendsTheFirstAndThenOnlyTheNewest() async throws {
        let seat = Seat()
        seat.hello()
        for position in 1...10 { seat.store.sendPlayback(status: "paused", positionMs: position * 1_000, rate: 1, mediaID: nil) }
        XCTAssertEqual(seat.frames("playback").map { $0["position_ms"] as? Int }, [1_000])
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertEqual(seat.frames("playback").map { $0["position_ms"] as? Int }, [1_000, 10_000])
        XCTAssertEqual(seat.frames("playback").last?["rev"] as? Int, 1)
    }

    func testPositionIsAnnouncedOnlyByTheHostAndOnlyWhileTheRoomHasNone() {
        let guest = Seat()
        guest.hello(host: "102")
        XCTAssertFalse(guest.store.announcePlayback(status: "playing", positionMs: 0, rate: 1, mediaID: "v1:d600"))
        XCTAssertEqual(guest.frames("playback").count, 0)

        let host = Seat()
        host.hello()
        XCTAssertTrue(host.store.announcePlayback(status: "playing", positionMs: 125_000, rate: 1, mediaID: "v1:d15"))
        XCTAssertEqual(host.frames("playback").first?["position_ms"] as? Int, 125_000)
        host.playback(2, by: "101", at: 125_000, media: "v1:d15")
        XCTAssertFalse(host.store.announcePlayback(status: "playing", positionMs: 1, rate: 1, mediaID: "v1:d16"), "the same clip")
        XCTAssertFalse(host.store.announcePlayback(status: "playing", positionMs: 1, rate: 1, mediaID: nil), "unknown never differs")
        XCTAssertTrue(host.store.announcePlayback(status: "playing", positionMs: 1, rate: 1, mediaID: "v1:d5400"), "the advert is over")
    }

    func testMediaIdentifiersAreAHintWithTolerance() {
        XCTAssertFalse(WatchMedia.differs("v1:d600", "v1:d603"))
        XCTAssertFalse(WatchMedia.differs("v1:d5400", "v1:d5460"))
        XCTAssertTrue(WatchMedia.differs("v1:d15", "v1:d600"))
        XCTAssertTrue(WatchMedia.differs("v1:live", "v1:d600"))
        for unknown in [nil, "", "https://cdn.example/v.mp4?token=1", "v1:9f2a", "v1:dInfinity"] as [String?] {
            XCTAssertFalse(WatchMedia.differs(unknown, "v1:d600"))
            XCTAssertFalse(WatchMedia.differs("v1:live", unknown))
        }
    }

    func testLostFrameAsksForTheWholeStateOnce() {
        let seat = Seat()
        seat.hello()
        seat.playback(2, by: "102")
        XCTAssertEqual(seat.frames("resync").count, 0)
        seat.playback(5, by: "102")
        seat.playback(8, by: "102")
        XCTAssertEqual(seat.frames("resync").count, 1, "not for every gap in a burst")
        XCTAssertEqual(seat.store.room?.rev, 8)
    }

    func testErrorsOfTheAppsOwnFramesStaySilent() {
        let seat = Seat()
        seat.hello()
        for frame in [
            ["code": "rate_limited", "op": "playback"], ["code": "rate_limited"], ["code": "unsupported", "op": "leave"], ["code": "unsupported"],
        ] {
            seat.store.handleIncoming(frame.merging(["type": "error", "message": "m"]) { $1 })
        }
        XCTAssertEqual(seat.notices, [])
        seat.store.handleIncoming(["type": "error", "code": "target_not_found", "op": "transfer_host", "message": "m"])
        XCTAssertEqual(seat.notices, ["m"])
    }

    func testEveryTerminalCloseSaysWhatHappened() {
        let expected: [Int: String] = [
            4000: Strings.Browser.watchPageUnsupported, 4003: Strings.Browser.watchNoAccess, 4008: Strings.Browser.watchClosedNotice,
            4009: Strings.Browser.watchOtherDevice, 4010: Strings.Browser.watchClosedNotice, 4029: Strings.Browser.watchRoomFull,
        ]
        for (code, text) in expected {
            let seat = Seat()
            seat.hello()
            seat.store.handleDisconnect(closeCode: code, reason: nil)
            XCTAssertEqual(seat.store.phase, .idle, "\(code)")
            XCTAssertNil(seat.store.room)
            XCTAssertEqual(seat.notices, [text], "\(code)")
        }
        for code in [1001, 1008, 1011, 1012, 4001] {
            let seat = Seat()
            seat.hello()
            seat.store.handleDisconnect(closeCode: code, reason: nil)
            XCTAssertEqual(seat.store.phase, .reconnecting, "\(code)")
            XCTAssertEqual(seat.notices, [])
            seat.store.resetForAccountSwitch()
        }
    }

    func testTitleIsCutOnACharacterAndALongAddressIsNotSent() {
        let seat = Seat()
        seat.hello()
        seat.store.navigate(url: URL(string: "https://zeyt.org/a")!, title: String(repeating: "ж", count: 300))
        XCTAssertEqual((seat.frames("navigate").first?["title"] as? String)?.utf8.count, 256)
        seat.store.handleIncoming([
            "type": "navigated", "rev": 2, "url": "https://zeyt.org/a", "title": "", "navigated_by": ["user_id": "101", "name": "me"],
        ])
        seat.store.navigate(url: URL(string: "https://zeyt.org/?q=" + String(repeating: "a", count: 2_100))!, title: "")
        XCTAssertEqual(seat.frames("navigate").count, 1)
        XCTAssertEqual(seat.notices, [Strings.Browser.watchPageUnsupported])
    }

    func testClockTakesTheQuickestAnswer() {
        let seat = Seat()
        seat.hello()
        let now = Seat.now()
        // Asked 400 ms ago with the server 5 s ahead; then a slower, less exact answer that must not replace it.
        seat.store.handleIncoming(["type": "pong", "client_time_ms": now - 400, "server_time_ms": now - 200 + 5_000])
        XCTAssertEqual(Double(seat.store.clockOffsetMs), 5_000, accuracy: 20)
        seat.store.handleIncoming(["type": "pong", "client_time_ms": now - 900, "server_time_ms": now - 100 + 5_000])
        XCTAssertEqual(Double(seat.store.clockOffsetMs), 5_000, accuracy: 20)
    }

    func testAnswerForThePreviousAccountIsDropped() async {
        let store = WatchRoomStore()
        var waiting: CheckedContinuation<Void, Never>?
        store.configure(preview: false) {
            await withCheckedContinuation { waiting = $0 }
            return ChatTicket(ticket: "previous", url: URL(string: "wss://x/ws")!)
        }
        let request = Task { try? await store.validTicket() }
        while waiting == nil { await Task.yield() }
        store.resetForAccountSwitch()
        waiting?.resume()
        let late = await request.value
        XCTAssertNil(late)
        store.configure(preview: false) { ChatTicket(ticket: "next", url: URL(string: "wss://x/ws")!) }
        let fresh = try? await store.validTicket()
        XCTAssertEqual(fresh?.ticket, "next")
    }

    // MARK: - A server release: the room starts anew on the other copy

    private func drained(_ seat: Seat) {
        seat.store.handleIncoming(["type": "reconnect", "after_ms": 100])
        XCTAssertEqual(seat.store.phase, .reconnecting)
        seat.sent = []
        seat.applied = []
        seat.opened = []
    }

    func testHostBackFirstRestoresThePositionAndTheMode() throws {
        let seat = Seat()
        seat.hello(rev: 40, mode: "everyone", playback: Seat.state(by: "102", at: 60_000))
        drained(seat)
        seat.hello(rev: 1, started: 2_000)
        XCTAssertEqual(seat.store.room?.rev, 1)
        XCTAssertEqual(seat.opened, [], "the page stays")
        let restored = try XCTUnwrap(seat.frames("playback").first)
        XCTAssertEqual(try XCTUnwrap(restored["position_ms"] as? Int), 60_000, accuracy: 300)
        XCTAssertEqual(seat.frames("playback").count, 1)
        XCTAssertEqual(seat.frames("set_control_mode").first?["mode"] as? String, "everyone")
        XCTAssertEqual(seat.frames("transfer_host").count, 0)
    }

    func testGuestBackFirstHandsTheRoleBackOnce() {
        let seat = Seat()
        seat.hello(me: "102", host: "101", rev: 40, playback: Seat.state(by: "101", at: 60_000))
        drained(seat)
        seat.hello(me: "102", host: "102", started: 2_000, members: ["102"])
        XCTAssertEqual(seat.frames("playback").count, 1, "the host of the new room restores the position")
        XCTAssertEqual(seat.frames("transfer_host").count, 0)
        for rev in 2...4 {
            seat.store.handleIncoming(["type": "participants", "rev": rev, "participants": [
                ["user_id": "102", "name": "n102", "joined_at_ms": 1], ["user_id": "101", "name": "n101", "joined_at_ms": 2],
            ]])
        }
        XCTAssertEqual(seat.frames("transfer_host").compactMap { $0["target_user_id"] as? String }, ["101"])
        seat.store.handleIncoming(["type": "host_changed", "rev": 5, "host_id": "101", "host_name": "n101", "reason": "transfer"])
        XCTAssertEqual(seat.notices, [], "nothing has changed for anyone")
    }

    func testOtherGuestsStayQuietAndAnOrdinaryReconnectRestoresNothing() {
        let guest = Seat()
        guest.hello(me: "103", host: "101", rev: 40, playback: Seat.state(by: "101", at: 60_000))
        drained(guest)
        guest.hello(me: "103", host: "102", started: 2_000)
        XCTAssertFalse(guest.store.announcePlayback(status: "playing", positionMs: 60_000, rate: 1, mediaID: "v1:d600"))
        guest.playback(2, by: "102", at: 60_100)
        XCTAssertEqual(guest.applied.count, 1)
        XCTAssertEqual(guest.actors, [], "restoring is not an action of n102")
        XCTAssertEqual(guest.sent.filter { !["ping", "resync"].contains($0["type"] as? String) }.count, 0)

        let host = Seat()
        host.hello(rev: 40, playback: Seat.state(by: "101", at: 60_000))
        drained(host)
        host.hello(rev: 42, playback: Seat.state(by: "101", at: 60_000))
        XCTAssertEqual(host.frames("playback").count + host.frames("transfer_host").count, 0)
    }

    // MARK: - Asking before joining

    /// Answers the status request with `body`, after `gate` when there is one.
    private final class StatusServer: URLProtocol {
        nonisolated(unsafe) static var status = 200
        nonisolated(unsafe) static var body = ""
        nonisolated(unsafe) static var gate: DispatchSemaphore?
        static let active = #"{"active":true,"room":{"conversation_id":"42","host_id":"7","host_name":"Anna","viewers_count":2,"control_mode":"host","started_at_ms":1}}"#
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let gate = Self.gate
            DispatchQueue.global().async { [self] in
                gate?.wait()
                client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
        }
        @MainActor static func store() -> WatchRoomStore {
            status = 200; body = active; gate = nil
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [StatusServer.self]
            let store = WatchRoomStore(preview: false, session: URLSession(configuration: config))
            store.configure(preview: false) { ChatTicket(ticket: "t", url: URL(string: "wss://api.example/ws/chat")!) }
            return store
        }
    }

    @MainActor func testTheServerIsAskedBeforeJoiningOrStarting() async {
        let store = StatusServer.store()
        guard case .active(let summary) = await store.askStatus(for: "42") else { return XCTFail("no room") }
        XCTAssertEqual(store.status(for: "42"), summary)
        // Not reached: what is known stays known, and the answer is «unknown», not «no room».
        StatusServer.status = 503
        let failed = await store.askStatus(for: "42")
        XCTAssertEqual(failed, .unknown)
        XCTAssertNotNil(store.status(for: "42"))
        StatusServer.status = 200
        StatusServer.body = #"{"active":false}"#
        let gone = await store.askStatus(for: "42")
        XCTAssertEqual(gone, WatchRoomAnswer.none)
        XCTAssertNil(store.status(for: "42"))

        XCTAssertEqual(WatchRoomEntry.after(.active(summary), chatShowedRoom: false), .joinWithoutPage)
        XCTAssertEqual(WatchRoomEntry.after(.unknown, chatShowedRoom: false), .joinWithoutPage)
        XCTAssertEqual(WatchRoomEntry.after(.none, chatShowedRoom: false), .startWithPage)
        XCTAssertEqual(WatchRoomEntry.after(.none, chatShowedRoom: true), .nothing)
    }

    @MainActor func testAnAnswerForThePreviousAccountIsDropped() async {
        let store = StatusServer.store()
        let gate = DispatchSemaphore(value: 0)
        StatusServer.gate = gate
        let asking = Task { await store.askStatus(for: "42") }
        try? await Task.sleep(nanoseconds: 100_000_000)
        store.resetForAccountSwitch()
        gate.signal()
        let answer = await asking.value
        XCTAssertEqual(answer, .unknown)
        XCTAssertNil(store.status(for: "42"))
    }

    @MainActor func testLeavingDropsTheKnownRoom() async {
        let store = StatusServer.store()
        _ = await store.askStatus(for: "42")
        store.joinOrStart(conversationID: "42", conversationTitle: "Chat", initialURL: nil, initialTitle: "")
        StatusServer.gate = DispatchSemaphore(value: 0)
        store.leave()
        XCTAssertNil(store.status(for: "42"))
        StatusServer.gate?.signal()
    }

    // MARK: - Whose page is on screen

    private let film = URL(string: "https://kino.example/film?id=1")!
    private let other = URL(string: "https://kino.example/film?id=2")!

    func testAnotherPageIsNotTheRooms() {
        var page = WatchRoomPage()
        XCTAssertTrue(page.isShown(room: film), "a tab without a page waits for the room's")
        XCTAssertFalse(page.isOpened(room: film))
        page.open(film)
        page.moved(to: film, byPerson: false, room: film)
        XCTAssertTrue(page.isOpened(room: film))

        // Within the seconds in which a site may rewrite the address, too: the person went there.
        page.moved(to: other, byPerson: true, room: film)
        XCTAssertFalse(page.isShown(room: film))
        page.moved(to: nil, byPerson: true, room: film)
        XCTAssertFalse(page.isShown(room: film), "a page that cannot be shared is not the room's either")
        page.moved(to: URL(string: "https://www.kino.example/film?id=1&t=90")!, byPerson: true, room: film)
        XCTAssertTrue(page.isShown(room: film), "back, by whatever spelling")
        XCTAssertFalse(page.isShown(room: other), "the room has moved on")
        XCTAssertFalse(page.isShown(room: nil))
    }

    func testRegionalCopyOfTheRoomsPageStaysTheRooms() {
        let start = Date()
        let mirror = URL(string: "https://kz.kino.example/film/1")!
        let later = URL(string: "https://kz.kino.example/film/1/about")!
        var page = WatchRoomPage()
        page.open(film)
        page.moved(to: mirror, byPerson: false, room: film, now: start.addingTimeInterval(40))
        XCTAssertTrue(page.isOpened(room: film), "however slowly it opened")
        page.moved(to: later, byPerson: false, room: film, now: start.addingTimeInterval(43))
        XCTAssertTrue(page.isOpened(room: film))
        page.moved(to: other, byPerson: false, room: film, now: start.addingTimeInterval(45))
        XCTAssertFalse(page.isOpened(room: film), "the site has settled by now")
        page.moved(to: mirror, byPerson: true, room: film, now: start.addingTimeInterval(60))
        XCTAssertTrue(page.isOpened(room: film), "the copy he was given is known")

        // What the copy stood for does not carry over to the room's next page.
        page.moved(to: mirror, byPerson: true, room: other, now: start.addingTimeInterval(61))
        XCTAssertFalse(page.isOpened(room: other))
    }

    func testPersonWhoLeavesBeforeTheRoomsPageOpensIsOnHisOwn() {
        var page = WatchRoomPage()
        page.open(film)
        page.moved(to: other, byPerson: true, room: film)
        XCTAssertFalse(page.isShown(room: film))
    }

    func testOwnPageChangeCountsBeforeTheRoomConfirmsIt() {
        let seat = Seat()
        seat.hello(playback: Seat.state(by: "101", at: 300_000))
        let next = URL(string: "https://zeyt.org/next")!
        seat.store.navigate(url: next, title: "")
        XCTAssertEqual(seat.store.pageURL, next)
        XCTAssertNil(seat.store.room?.playback, "the old film's position does not go to the new page")
        // Back again before the answer: that is a change, too.
        seat.store.navigate(url: URL(string: "https://zeyt.org/film")!, title: "")
        XCTAssertEqual(seat.frames("navigate").compactMap { $0["url"] as? String }, ["https://zeyt.org/next", "https://zeyt.org/film"])

        // Refused: this page is the person's own from now on.
        seat.store.handleIncoming(["type": "error", "code": "invalid_url", "op": "navigate", "message": "m"])
        XCTAssertEqual(seat.store.pageURL?.absoluteString, "https://zeyt.org/film")
    }

    // MARK: - A page change lost with the connection

    private func losePageChange(_ seat: Seat, whileAway: Bool = false) {
        seat.hello(mode: "everyone", playback: Seat.state(by: "102"))
        let mine = URL(string: "https://zeyt.org/mine")!
        if whileAway {
            drained(seat)
            seat.store.navigate(url: mine, title: "")
        } else {
            seat.store.navigate(url: mine, title: "")
            drained(seat)
        }
        XCTAssertEqual(seat.frames("navigate").count, 0)
        XCTAssertEqual(seat.store.pageURL, mine)
    }

    func testLostPageChangeIsRepeatedWhenNobodyHasMovedTheRoom() {
        for whileAway in [false, true] {
            let seat = Seat()
            losePageChange(seat, whileAway: whileAway)
            seat.hello(rev: 2, mode: "everyone", playback: Seat.state(by: "102"))
            XCTAssertEqual(seat.frames("navigate").compactMap { $0["url"] as? String }, ["https://zeyt.org/mine"])
            XCTAssertEqual(seat.opened, [])
            XCTAssertEqual(seat.applied.count, 0, "the old page's position does not go to mine")
        }
    }

    func testLostPageChangeGivesWayToANewerChoice() {
        let seat = Seat()
        losePageChange(seat)
        seat.hello(rev: 5, mode: "everyone", url: "https://zeyt.org/theirs")
        XCTAssertEqual(seat.frames("navigate").count, 0)
        XCTAssertEqual(seat.opened, ["https://zeyt.org/theirs"])
        XCTAssertEqual(seat.store.pageURL?.absoluteString, "https://zeyt.org/theirs")
    }

    func testPageChangeLostLongAgoIsNotRepeated() {
        let seat = Seat()
        losePageChange(seat)
        seat.store.backdateConnectionLoss(byMs: 31_000)
        seat.hello(rev: 2, mode: "everyone")
        XCTAssertEqual(seat.frames("navigate").count, 0)
        XCTAssertEqual(seat.opened, ["https://zeyt.org/film"], "whoever made it goes back to the room's page")
    }

    // MARK: - After a release, continued

    func testRoomLostLongAgoIsTakenAsItIs() {
        let seat = Seat()
        seat.hello(rev: 40, mode: "everyone", playback: Seat.state(by: "102", at: 60_000))
        drained(seat)
        seat.store.backdateConnectionLoss(byMs: 30_000)
        seat.hello(rev: 1, started: 2_000)
        XCTAssertEqual(seat.frames("playback").count + seat.frames("set_control_mode").count, 0)

        let soon = Seat()
        soon.hello(rev: 40, mode: "everyone", playback: Seat.state(by: "102", at: 60_000))
        drained(soon)
        soon.store.backdateConnectionLoss(byMs: 29_000)
        soon.hello(rev: 1, started: 2_000)
        XCTAssertEqual(soon.frames("playback").count + soon.frames("set_control_mode").count, 2)
    }

    func testRoleGivenByTheReturnedHostIsKept() {
        // The host was first back; or got the role back from me; either way his next choice stands.
        for handedBack in [false, true] {
            let seat = Seat()
            seat.hello(me: "102", host: "101", rev: 40)
            drained(seat)
            if handedBack {
                seat.hello(me: "102", host: "102", started: 2_000)
                XCTAssertEqual(seat.frames("transfer_host").count, 1)
                seat.store.handleIncoming(["type": "host_changed", "rev": 2, "host_id": "101", "host_name": "n101", "reason": "transfer"])
            } else {
                seat.hello(me: "102", host: "101", started: 2_000)
            }
            XCTAssertEqual(seat.notices, [])
            seat.sent = []
            seat.store.handleIncoming(["type": "host_changed", "rev": 3, "host_id": "102", "host_name": "n102", "reason": "transfer"])
            XCTAssertEqual(seat.frames("transfer_host").count, 0, "handed back: \(handedBack)")
            XCTAssertEqual(seat.notices, [Strings.Browser.watchHostChanged(Strings.Browser.watchYou)])
            seat.store.handleIncoming(["type": "host_changed", "rev": 4, "host_id": "101", "host_name": "n101", "reason": "transfer"])
            XCTAssertEqual(seat.notices.count, 2, "a change a person made is said")
        }
    }

    // MARK: - No page leaves for where nobody sent it

    private func authURL(after prepare: (WatchRoomStore) -> Void, joining chat: String, page: URL?) async -> String? {
        let store = WatchRoomStore()
        var auth: [String: Any]?
        store.onSendFrameForTesting = { if $0["type"] as? String == "auth" { auth = $0 } }
        store.configure(preview: false) { ChatTicket(ticket: "t", url: URL(string: "ws://127.0.0.1:1/ws/chat")!) }
        prepare(store)
        auth = nil
        store.joinOrStart(conversationID: chat, conversationTitle: "", initialURL: page, initialTitle: "")
        for _ in 0..<200 where auth == nil { try? await Task.sleep(nanoseconds: 5_000_000) }
        store.resetForAccountSwitch()
        XCTAssertNotNil(auth)
        return auth?["url"] as? String
    }

    private func connected(_ store: WatchRoomStore) {
        store.joinOrStart(conversationID: "42", conversationTitle: "", initialURL: URL(string: "https://zeyt.org/old"), initialTitle: "Old")
        store.handleIncoming([
            "type": "hello", "rev": 1, "server_time_ms": Seat.now(), "you": ["user_id": "101"],
            "room": ["conversation_id": "42", "host_id": "101", "control_mode": "host_only", "url": "https://zeyt.org/old",
                     "title": "Old", "started_at_ms": 1, "participants": []],
        ])
    }

    func testAnotherChatNeverHearsOfThisRoomsPage() async {
        let url = await authURL(after: connected, joining: "43", page: nil)
        XCTAssertNil(url)
    }

    func testStartingAgainAfterAFailedRoomSendsOnlyTheNewPage() async {
        let failed: (WatchRoomStore) -> Void = { store in
            self.connected(store)
            for _ in 0...20 { store.handleDisconnect(closeCode: nil, reason: nil) }
            if case .failed = store.phase {} else { XCTFail("\(store.phase)") }
        }
        let new = await authURL(after: failed, joining: "42", page: URL(string: "https://zeyt.org/new"))
        XCTAssertEqual(new, "https://zeyt.org/new")
        let none = await authURL(after: failed, joining: "42", page: nil)
        XCTAssertNil(none, "joining without a page shares none")
    }

    // MARK: - What is restored, and what is not

    func testOnlyAnEmptyNewRoomIsRestored() {
        let kept = Seat.state(by: "102", at: 60_000)
        let same = Seat()
        same.hello(rev: 40, playback: kept)
        drained(same)
        same.hello(rev: 41)
        XCTAssertEqual(same.frames("playback").count, 0, "the same room has no position on purpose: its page has changed")

        let taken = Seat()
        taken.hello(rev: 40, playback: kept)
        drained(taken)
        taken.hello(rev: 3, started: 2_000, playback: Seat.state(by: "102", "paused", at: 90_000))
        XCTAssertEqual(taken.frames("playback").count, 0, "somebody has already said where the film is")
        XCTAssertEqual(taken.applied.map(\.positionMs), [90_000])

        let left = Seat()
        left.store.joinOrStart(conversationID: "42", conversationTitle: "", initialURL: nil, initialTitle: "")
        left.hello(rev: 40, mode: "everyone", playback: kept)
        left.store.handleIncoming(["type": "reconnect", "after_ms": 100])
        left.store.leave()
        left.sent = []
        left.hello(rev: 1, started: 2_000)
        XCTAssertEqual(left.frames("playback").count + left.frames("set_control_mode").count, 0, "left on purpose: forgotten")
    }

    func testReturningToTheAppAsksForTheState() {
        let seat = Seat()
        seat.store.joinOrStart(conversationID: "42", conversationTitle: "", initialURL: nil, initialTitle: "")
        seat.hello()
        seat.store.handleAppDidBecomeActive()
        // No real connection in this test: what matters is that the app does not go on as if nothing had happened.
        XCTAssertEqual(seat.store.phase, .reconnecting)
        seat.store.resetForAccountSwitch()
        seat.store.handleAppDidBecomeActive()
        XCTAssertEqual(seat.store.phase, .idle)
    }

    func testUnconfirmedCommandGivesWayToTheRoom() async throws {
        let seat = Seat()
        seat.hello()
        seat.store.sendPlayback(status: "paused", positionMs: 1, rate: 1, mediaID: nil)
        seat.playback(2, by: "102")
        XCTAssertEqual(seat.applied.count, 0)
        try await Task.sleep(nanoseconds: 3_200_000_000)
        XCTAssertEqual(seat.frames("resync").count, 1)
        seat.playback(3, by: "102")
        XCTAssertEqual(seat.applied.count, 1)
    }
}
