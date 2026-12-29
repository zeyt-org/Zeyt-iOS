import XCTest
@testable import PairxChatCore

/// Forwarding in the demonstration copies what the server copies (messaging `send_once`), alone or as a selection
/// (`forward_messages`).
@MainActor final class ForwardingTests: XCTestCase {
    var store: ChatStore!
    var server: DemoChatServer!

    func make() async {
        server = DemoChatServer(empty: false, group: true)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
    }
    override func tearDown() { store?.teardown(); store = nil; server = nil }
    func waitUntil(_ condition: @escaping () -> Bool, _ what: String) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func testASelectedStickerStaysASticker() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 6 }, "connected")
        store.open(id: "206")
        await waitUntil({ !self.store.loading && self.store.messages.contains { $0.id == "867" } }, "the group's history")
        let target = try XCTUnwrap(store.conversations.first { $0.id == "201" })
        store.forward(["865", "867"], to: target)
        let copies = { self.server.messages.filter { $0.conversation_id == "201" && $0.forward_sender_name != nil } }
        await waitUntil({ self.store.pending.isEmpty && copies().count == 2 }, "forwarded")
        let sticker = try XCTUnwrap(copies().first { $0.sticker != nil }, "the sticker goes as a sticker, not as its emoji")
        XCTAssertEqual(sticker.forward_sender_name, "Ethan")
        XCTAssertNil(sticker.forward_text)
        XCTAssertEqual(copies().first { $0.sticker == nil }?.forward_text, "Adam, you had their number, right?")
    }
}
