import XCTest
@testable import PairxChatCore

/// Bridge 1.1 on the chat's side: an app that shares itself to another chat with a
/// start_param, and the members an app with chat.members learns of.
@MainActor final class AppsChatTests: XCTestCase {
    var store: ChatStore!

    func make() async {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false, group: true)),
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

    func testStartParamsAreTheServices() throws {
        XCTAssertTrue(AppRef.isStart("lab-3_A"))
        XCTAssertTrue(AppRef.isStart(String(repeating: "x", count: 64)))
        for bad in ["", "a b", "я", "a/b", String(repeating: "x", count: 65)] { XCTAssertFalse(AppRef.isStart(bad), bad) }
        // Messages of older servers carry no start; the outbox keeps one across a restart.
        XCTAssertNil(try JSONDecoder().decode(AppRef.self, from: Data(#"{"id":"x","name":"n"}"#.utf8)).start)
        let kept = try JSONDecoder().decode(AppRef.self, from: JSONEncoder().encode(AppRef(id: "x", name: "n", start: "q")))
        XCTAssertEqual(kept.start, "q")
    }

    func testAnAppGoesToAnotherChatWithItsStartParamWithoutLeavingTheOpenOne() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 6 }, "connected")
        let open = store.conversations.first { !$0.isGroup && !$0.is_saved }!
        let target = store.conversations.first { $0.id == "206" }!
        store.open(id: open.id)
        XCTAssertTrue(store.canSendApp(to: target), "the demo group lets members attach")
        var muted = target; muted.rights = GroupRights.send
        XCTAssertFalse(store.canSendApp(to: muted), "an app needs MEDIA in a group, as a photo does")
        var blocked = open; blocked.blocked = true
        XCTAssertFalse(store.canSendApp(to: blocked))

        // The demo chat sends only apps it knows by name: the tests' own come with their catalog.
        _ = TestApps.entries
        try await store.sendApp(AppRef(id: TestApps.queueID, name: "Очередь", start: "lab-3"), to: target)
        await waitUntil({ self.store.pending.isEmpty }, "sent")
        XCTAssertEqual(store.selected?.id, open.id, "the chat on screen stays")
        store.open(id: target.id)
        await waitUntil({ self.store.messages.contains { $0.app?.start == "lab-3" } }, "the new instance with its start_param")
        XCTAssertEqual(store.messages.last { $0.app != nil }?.app?.id, TestApps.queueID)

        do {
            try await store.sendApp(AppRef(id: TestApps.queueID, name: "Очередь", start: "a b"), to: target)
            XCTFail("a start_param the service would refuse")
        } catch {}
        do {
            try await store.sendApp(AppRef(id: TestApps.queueID, name: "Очередь"), to: muted)
            XCTFail("a group without MEDIA")
        } catch let error as ChatError { XCTAssertEqual(error.code, 403) }
    }

    func testMembersAreThePeopleOfTheChatWithTheReaderMarked() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 6 }, "connected")
        let group = try await store.appMembers("206", cursor: nil)
        XCTAssertEqual(group.members.filter(\.isSelf).count, 1, "the reader once")
        XCTAssertTrue(group.members.filter { !$0.isSelf }.allSatisfy { $0.account?.hasPrefix("demo-chat-") == true && !$0.name.isEmpty })
        XCTAssertNil(group.cursor)
        let dialog = store.conversations.first { !$0.isGroup && !$0.is_saved }!
        let two = try await store.appMembers(dialog.id, cursor: nil)
        XCTAssertEqual(two.members.map(\.isSelf), [true, false])
        XCTAssertEqual(two.members.first?.account, "preview")
        XCTAssertEqual(two.members.last?.name, dialog.name)
        let after = try await store.appMembers(dialog.id, cursor: "x")
        XCTAssertEqual(after.members, [], "a dialog is one page")
        if let saved = store.saved {
            let alone = try await store.appMembers(saved.id, cursor: nil)
            XCTAssertEqual(alone.members.map(\.isSelf), [true])
        }
        do { _ = try await store.appMembers("no-such-chat", cursor: nil); XCTFail("an unknown chat") } catch {}
    }
}
