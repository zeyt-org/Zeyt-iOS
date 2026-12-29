import XCTest
@testable import PairxChatCore

/// A profile opened outside the chat shows the dialog's attachments without opening the dialog.
@MainActor final class ConversationMediaTests: XCTestCase {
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

    func testAttachmentsLoadWithoutOpeningOrReadingTheDialog() async throws {
        await make()
        let deadline = Date().addingTimeInterval(3)
        while !(store.connected && store.conversations.count == 5) && Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        let unread = store.conversations.first { $0.id == "201" }?.unread
        let page = try await store.conversationMedia("201", category: .media)
        XCTAssertFalse(page.messages.isEmpty, "the demo dialog has a photo")
        XCTAssertTrue(page.messages.allSatisfy { $0.conversation_id == "201" && ($0.photo_id != nil || $0.media?.kind == .video) })
        XCTAssertNil(store.selected, "nothing was opened")
        XCTAssertEqual(store.conversations.first { $0.id == "201" }?.unread, unread, "nothing was read")
        XCTAssertFalse(store.infoOpen)
    }
}
