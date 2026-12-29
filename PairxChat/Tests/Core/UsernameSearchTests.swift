import XCTest
@testable import PairxChatCore

/// Writing to anyone by username, and hiding one's name from non-friends.
@MainActor final class UsernameSearchTests: XCTestCase {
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

    func testTheServerSaysWhetherMyNameIsHiddenAndHowPeopleAreFound() throws {
        let ready = try ChatProtocol.decode(#"{"type":"ready","user_id":"7","features":["usernames"],"presence_visible":true,"name_hidden":true}"#)
        XCTAssertEqual(ready, ServerFrame.ready(userID: "7", features: ["usernames"], presenceVisible: true, nameHidden: true))
        let older = try ChatProtocol.decode(#"{"type":"ready","user_id":"7","features":[]}"#)
        XCTAssertEqual(older, ServerFrame.ready(userID: "7", features: [], presenceVisible: nil, nameHidden: nil))
        let person = try JSONDecoder().decode(Person.self, from: Data(#"{"id":"9","name":"@lisbeth","mobile_account_id":"a","username":"lisbeth","global":true}"#.utf8))
        XCTAssertEqual(person, Person(id: "9", name: "@lisbeth", mobile_account_id: "a", username: "lisbeth", global: true))
        let conversation = try JSONDecoder().decode(Conversation.self, from: Data(#"{"id":"1","peer_id":"9","name":"Лиза","last_text":"","unread":0,"blocked":false,"is_saved":false,"username":"lisbeth"}"#.utf8))
        XCTAssertEqual(conversation.username, "lisbeth")
    }

    func testStrangersAreFoundOnlyByTheBeginningOfTheirUsername() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.chatListReady }, "connected")
        XCTAssertEqual(store.nameHidden, false)
        store.setListQuery("@rde")
        await waitUntil({ !self.store.listBusy }, "short search")
        XCTAssertTrue(store.listPeople.isEmpty, "three letters find nobody new")
        store.setListQuery("@rdev")
        await waitUntil({ !self.store.listBusy && !self.store.listPeople.isEmpty }, "username search")
        XCTAssertEqual(store.listPeople.map(\.id), ["107"]); XCTAssertEqual(store.listPeople.first?.global, true)
        // Without `@` the text is also tried as a username; "Ryan" begins none.
        store.setListQuery("Ryan")
        await waitUntil({ !self.store.listBusy }, "name search")
        XCTAssertTrue(store.listPeople.isEmpty, "a stranger is not found by name")
        store.setListQuery("rdev")
        await waitUntil({ !self.store.listBusy && !self.store.listPeople.isEmpty }, "username without @")
        XCTAssertEqual(store.listPeople.map(\.id), ["107"])
        store.setListQuery("john")
        await waitUntil({ !self.store.listBusy && !self.store.listPeople.isEmpty }, "known by username")
        XCTAssertEqual(store.listPeople.map(\.id), ["103"]); XCTAssertNotEqual(store.listPeople.first?.global, true)
    }
}
