import XCTest
@testable import PairxChatCore

/// What the open chat does when the list or a delivered message changes under it.
@MainActor final class OpenChatTests: XCTestCase {
    /// A store that never connects: the list and the messages come only from the test.
    func offline() -> ChatStore {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "a", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: nil)
        let store = ChatStore(account: "a", demo: nil, dependencies: dependencies)
        store.setActive(true)
        return store
    }

    func testAnOpenDialogThatLeavesTheListCloses() {
        let store = offline()
        let dialog = Conversation(id: "1", peer_id: "2", name: "Аня")
        store.conversations([dialog]); store.open(dialog)
        store.conversations([])
        XCTAssertNil(store.selected, "deleted for both or on another device: the screen closes instead of failing to load it")
        XCTAssertEqual(store.error, "", "a dialog closes without a message")

        var group = Conversation(id: "g", peer_id: "", name: "Курс"); group.kind = "group"
        store.conversations([group]); store.open(group)
        store.conversations([])
        XCTAssertNil(store.selected)
        XCTAssertEqual(store.error, "You’re no longer a member of the group «Курс».")
    }

    func testAChatOpenedFromAStaleListOpensAsTheServerCountsIt() {
        let store = offline()
        store.selfID = "me"
        var kept = Conversation(id: "g", peer_id: "", name: "Курс", unread: 0); kept.kind = "group"; kept.read_id = "100"
        store.conversations([kept]); store.open(kept)
        XCTAssertTrue(store.canMarkRead(), "as the list kept while away says: nothing unread")
        var fresh = kept; fresh.unread = 300; fresh.read_id = "100"
        store.conversations([fresh])
        XCTAssertEqual(store.openedUnreadCount, 300, "the server's count, before the chat's page comes")
        XCTAssertEqual(store.openedReadMark, "100")
        XCTAssertFalse(store.canMarkRead(), "nothing is marked read on the way to the first unread message")
        store.messages { _ in [Message(id: "150", conversation_id: "g", sender_id: "u", text: "x", created_at: 1)] }
        fresh.unread = 0
        store.conversations([fresh])
        XCTAssertEqual(store.openedUnreadCount, 300, "once the history came, the count it opened at stays")
    }

    func testOlderPagesAreWantedUntilTheReadMarkOrTheUnreadCount() {
        let store = offline()
        store.selfID = "me"
        var group = Conversation(id: "g", peer_id: "", name: "Курс", unread: 3); group.kind = "group"; group.read_id = "10"
        store.conversations([group]); store.open(group)
        let page = { (ids: [String], sender: String) in ids.map { Message(id: $0, conversation_id: "g", sender_id: sender, text: $0, created_at: 1) } }
        XCTAssertTrue(store.wantsOlderForUnread(page(["20", "21"], "u")))
        XCTAssertFalse(store.wantsOlderForUnread(page(["10", "21"], "u")), "the read message is loaded")
        XCTAssertFalse(store.wantsOlderForUnread(page(["19", "20", "21"], "u")), "as many incoming messages as unread")
        XCTAssertTrue(store.wantsOlderForUnread(page(["19", "20", "21"], "me")), "my own messages are not unread")
        group.unread = 0
        store.conversations([group]); store.open(group)
        XCTAssertFalse(store.wantsOlderForUnread(page(["20"], "u")), "a read chat loads one page")
    }

    func testAChatJustCreatedIsNotClosedByAnOlderList() {
        let store = offline()
        let old = Conversation(id: "1", peer_id: "2", name: "Аня"), fresh = Conversation(id: "3", peer_id: "4", name: "Пётр")
        store.conversations([old])
        store.open(fresh)
        store.conversations([old])
        XCTAssertEqual(store.selected?.id, "3", "a list read before the chat existed does not close it")
        store.conversations([old, fresh]); store.conversations([old])
        XCTAssertNil(store.selected, "once listed, its leaving the list closes it")
    }

    func testALiveMentionRaisesTheMentionCounterAtOnce() {
        let store = offline()
        store.selfID = "me"
        var group = Conversation(id: "g", peer_id: "", name: "Курс", last_id: "1"); group.kind = "group"; group.unread_mentions = 0
        store.conversations([group])
        var mention = Message(id: "5", conversation_id: "g", sender_id: "u", text: "@me смотри", created_at: 5)
        mention.mentions = [Mention(user_id: "me", offset: 0, length: 3)]
        XCTAssertTrue(store.received(mention))
        XCTAssertEqual(store.conversations.first?.unread_mentions, 1, "the «@» shows before the next list")
        var other = Message(id: "6", conversation_id: "g", sender_id: "u", text: "@ann", created_at: 6)
        other.mentions = [Mention(user_id: "ann", offset: 0, length: 4)]
        XCTAssertTrue(store.received(other))
        XCTAssertEqual(store.conversations.first?.unread_mentions, 1, "someone else's mention is not mine")
        XCTAssertEqual(store.conversations.first?.unread, 2)
    }

    func testReadChatsAndTheOpenedOneHandTheirNotificationsBack() {
        let store = offline()
        var read: [Set<String>] = []
        store.onRead = { read.append($0) }
        var unread = Conversation(id: "2", peer_id: "3", name: "Пётр"); unread.unread = 2
        let done = Conversation(id: "1", peer_id: "2", name: "Аня")
        store.conversations([done, unread])
        XCTAssertEqual(read.last, ["1"], "only what the server lists as read")
        store.open(unread)
        XCTAssertEqual(read.last, ["2"], "an opened chat's notifications go")
    }
}
