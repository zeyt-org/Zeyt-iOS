import XCTest
@testable import PairxChatCore

/// Round video messages: how they travel and how they leave the device.
@MainActor final class VideoCircleTests: XCTestCase {
    var store: ChatStore!

    func make() async {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
    }
    override func tearDown() { store?.teardown(); store = nil }

    func waitUntil(_ condition: @escaping () -> Bool, _ what: String) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func testAReceivedRoundVideoIsAVideoMarkedRound() throws {
        let json = #"{"id":"9","conversation_id":"7","sender_id":"1","text":"","created_at":1,"media":{"id":"m","kind":"video","name":"a.mp4","size":5,"round":true}}"#
        let round = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        XCTAssertEqual(round.media?.kind, .video); XCTAssertEqual(round.media?.isVideoCircle, true)
        XCTAssertEqual(messageText(round), "Video message")
        let plain = try JSONDecoder().decode(Message.self, from: Data(json.replacingOccurrences(of: #","round":true"#, with: "").utf8))
        XCTAssertEqual(plain.media?.isVideoCircle, false); XCTAssertEqual(messageText(plain), "Video")
        XCTAssertEqual(MediaAttachment(id: "m", kind: .videoCircle, name: "a.mp4", size: 5).isVideoCircle, true)
        XCTAssertEqual(MediaKind.videoCircle.rawValue, "video_circle", "the upload kind the server stores")
    }

    func testARecordedCircleGoesOutAtOnceAndLeavesTheComposerAlone() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        XCTAssertTrue(store.videoCirclesSupported)
        store.open(id: "201")
        await waitUntil({ !self.store.loading && self.store.messages.count == 4 }, "history")
        store.draft("Недописанный текст")
        let bytes = Data([0, 1, 2, 3])
        let key = store.sendVideoCircle(bytes, duration: 3.5)
        XCTAssertNotNil(key)
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.count == 5 }, "sent")
        let sent = try XCTUnwrap(store.messages.last)
        XCTAssertEqual(sent.client_message_id, key); XCTAssertEqual(sent.text, "")
        XCTAssertEqual(sent.media?.isVideoCircle, true); XCTAssertEqual(sent.media?.kind, .video, "as the server sends it")
        XCTAssertEqual(sent.media?.metadata?.duration, 3.5)
        XCTAssertEqual(store.demoMedia?.media[sent.media!.id]?.bytes, bytes)
        XCTAssertEqual(store.drafts["201"], "Недописанный текст"); XCTAssertNil(store.mediaDrafts["201"])
    }

    func testTooShortEmptyOrOversizedRecordingsAreNotSent() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading }, "history")
        XCTAssertNil(store.sendVideoCircle(Data([1]), duration: 0.4))
        XCTAssertNil(store.sendVideoCircle(Data(), duration: 5))
        XCTAssertNil(store.sendVideoCircle(Data(count: MediaLimits.mediaBytes + 1), duration: 5))
        XCTAssertTrue(store.pending.isEmpty)
    }
}
