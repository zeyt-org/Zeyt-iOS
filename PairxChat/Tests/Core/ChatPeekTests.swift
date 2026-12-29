import XCTest
@testable import PairxChatCore

/// A chat looked into from the list (ChatStore+Peek.swift) is shown where opening it would put it: with unread messages,
/// from the first of them to the newest.
@MainActor final class ChatPeekTests: XCTestCase {
    var store: ChatStore?
    override func tearDown() { store?.teardown(); store = nil }

    private func row(_ id: String, _ chat: String, from sender: String = "u") -> Message {
        Message(id: id, conversation_id: chat, sender_id: sender, text: id, created_at: 1)
    }

    func testTheDevicesCopyIsShownOnlyWhenItHoldsTheChatFromItsFirstUnreadMessage() {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "a", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: nil)
        let store = ChatStore(account: "a", demo: nil, dependencies: dependencies)
        self.store = store
        store.selfID = "me"
        var chat = Conversation(id: "c", peer_id: "u", name: "Аня", unread: 2)
        chat.read_id = "11"; chat.last_id = "13"
        store.conversations([chat])
        func keep(_ ids: [String]) { store.history.save(self: "me", conversations: [chat], open: "c", messages: ids.map { row($0, "c") }) }

        keep(["10", "11", "12", "13"])
        XCTAssertEqual(store.peekMessages("c").map(\.id), ["10", "11", "12", "13"], "from the read one to the newest")
        keep(["10", "11", "12"])
        XCTAssertEqual(store.peekMessages("c"), [], "the newest is not in it: kept when the chat was last open")
        keep(["13"])
        XCTAssertEqual(store.peekMessages("c"), [], "left scrolled down to the last: the first unread one is older")
        keep(["12", "13"])
        XCTAssertEqual(store.peekMessages("c").count, 2, "as many messages of the other as are unread")

        chat.unread = 0
        store.conversations([chat])
        keep(["10", "11", "12"])
        XCTAssertEqual(store.peekMessages("c").count, 3, "a read chat shows what is kept at once, and the server's page after")
    }

    func testOlderPagesComeBackToTheFirstUnreadMessage() async throws {
        let server = DemoChatServer(empty: false)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        let store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        self.store = store
        store.setActive(true)
        await store.start()
        let deadline = Date().addingTimeInterval(3)
        while !(store.connected && !store.conversations.isEmpty), Date() < deadline { try await Task.sleep(nanoseconds: 5_000_000) }
        var chat = try XCTUnwrap(store.conversations.first { !$0.isGroup && !$0.is_saved && !$0.isProtected && !$0.isSection })
        // 120 messages of the other after the last one read: more than two pages of 50.
        let fresh = (5000..<5120).map { row(String($0), chat.id, from: chat.peer_id) }
        server.messages += fresh
        chat.read_id = "5000"; chat.last_id = "5119"

        chat.unread = 119
        store.conversations(store.conversations.map { $0.id == chat.id ? chat : $0 })
        let looked = await store.peekPage(chat.id)
        let unread = try XCTUnwrap(looked)
        XCTAssertTrue(unread.contains { $0.id == "5000" } && unread.contains { $0.id == "5001" }, "from the last read message, three pages")
        XCTAssertEqual(unread.last?.id, "5119")

        chat.unread = 0
        store.conversations(store.conversations.map { $0.id == chat.id ? chat : $0 })
        let latest = await store.peekPage(chat.id)
        let read = try XCTUnwrap(latest)
        XCTAssertEqual(read.map(\.id), (5070..<5120).map(String.init), "a read chat: its latest page alone")
    }

    func testTheRuleOfTheOpenChat() {
        let rows = ["19", "20", "21"].map { row($0, "g") }
        XCTAssertTrue(ChatStore.reachesUnread(rows, unread: 0, readMark: nil, selfID: "me"))
        XCTAssertTrue(ChatStore.reachesUnread(rows, unread: 3, readMark: nil, selfID: "me"))
        XCTAssertFalse(ChatStore.reachesUnread(rows, unread: 4, readMark: "10", selfID: "me"))
        XCTAssertTrue(ChatStore.reachesUnread(rows, unread: 40, readMark: "19", selfID: "me"))
        XCTAssertFalse(ChatStore.reachesUnread(rows, unread: 1, readMark: nil, selfID: "u"), "my own messages are not unread")
        XCTAssertTrue(ChatStore.reachesUnread([], unread: 5, readMark: nil, selfID: "me"), "nothing to reach back from")
    }
}
