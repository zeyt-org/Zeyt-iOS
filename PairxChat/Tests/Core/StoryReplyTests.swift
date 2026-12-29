import XCTest
@testable import PairxChatCore

/// A reply to a story stays tied to it, in the demo as on the server.
@MainActor final class StoryReplyTests: XCTestCase {
    var store: ChatStore!

    func make() async {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false, group: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
        await waitUntil({ self.store.connected && self.store.outboxReady && self.store.conversations.count == 6 }, "connected")
    }
    override func tearDown() { store?.teardown(); store = nil }
    func waitUntil(_ condition: @escaping () -> Bool, _ what: String) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func testAReplyKeepsItsStory() async {
        await make()
        let error = await store.sendStoryReply(author: "102", authorName: "Elliot Alderson", story: "9001", text: "Классно!")
        XCTAssertNil(error)
        store.open(id: "201")
        await waitUntil({ self.store.selected?.id == "201" && self.store.messages.contains { $0.text == "Классно!" && $0.story != nil } }, "the reply in the chat")
        XCTAssertEqual(store.messages.last { $0.text == "Классно!" }?.story, StoryRef(user_id: "102", story_id: "9001", kind: "reply"))
    }

    func testAReplyGoesOnlyToTheAuthor() async {
        await make()
        do {
            _ = try await store.client.request("send", ["conversation_id": "206", "text": "Классно!", "client_message_id": ChatIDs.messageKey(),
                                                        "reply_to_story": ["user_id": "102", "story_id": "9001"]], as: EmptyPayload.self)
            XCTFail("a group takes no replies to stories")
        } catch {
            XCTAssertEqual((error as? ChatError)?.message, "A reply to a story goes to its author.")
        }
    }
}
