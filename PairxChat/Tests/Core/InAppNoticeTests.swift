import XCTest
@testable import PairxChatCore

/// Which live messages get a banner while the app is open: the server's push rules.
final class InAppNoticeTests: XCTestCase {
    let me = "101", now: TimeInterval = 1_000_000
    func chat(_ id: String = "7", group: Bool = false, muted: Bool = false) -> Conversation {
        var c = Conversation(id: id, peer_id: group ? "" : "102", name: group ? "Друзья" : "Адам", is_muted: muted)
        if group { c.kind = "group" }
        return c
    }
    func message(_ conversation: String = "7", from sender: String = "102", text: String = "Привет", at: TimeInterval? = nil) -> Message {
        var m = Message(id: "900", conversation_id: conversation, sender_id: sender, text: text, created_at: at ?? now - 1)
        m.sender_name = "Адам"
        return m
    }
    func notice(_ m: Message, in c: Conversation?, open: String? = nil, mine: Set<String> = []) -> InAppNotice? {
        InAppNoticeRule.notice(m, in: c, me: me, open: open, mine: { mine.contains($0) }, now: now)
    }

    func testAnotherChatsMessageIsNews() {
        let shown = notice(message(), in: chat(), open: "8")
        XCTAssertEqual(shown?.title, "Адам")
        XCTAssertEqual(shown?.text, "Привет", "a personal chat's line is the message alone")
        XCTAssertEqual(shown?.addressed, false)
    }

    func testNoBannerForTheOpenChatMineOrOld() {
        XCTAssertNil(notice(message(), in: chat(), open: "7"), "the chat on screen shows the message itself")
        XCTAssertNil(notice(message(from: me), in: chat()), "my own message")
        XCTAssertNil(notice(message(at: now - 120), in: chat()), "a socket catching up after a pause")
        XCTAssertNil(notice(message(), in: nil), "a chat the list does not have yet")
        var saved = chat(); saved.is_saved = true
        XCTAssertNil(notice(message(), in: saved), "notes")
        var blocked = chat(); blocked.blocked = true
        XCTAssertNil(notice(message(), in: blocked))
        var thread = message(); thread.thread_id = "5"
        XCTAssertNil(notice(thread, in: chat(group: true)), "a thread's message is no news of its chat")
    }

    func testGroupLineNamesTheAuthor() {
        XCTAssertEqual(notice(message(), in: chat(group: true))?.text, "Адам: Привет")
    }

    func testMutedChatsOnlyForMentionsAndReplies() {
        XCTAssertNil(notice(message(), in: chat(muted: true)), "a muted personal chat")
        XCTAssertNil(notice(message(), in: chat(group: true, muted: true)), "a muted group")
        var mention = message(); mention.mentions = [Mention(user_id: me, offset: 0, length: 6)]
        XCTAssertEqual(notice(mention, in: chat(group: true, muted: true))?.addressed, true, "a mention of me sounds in a muted group")
        var other = message(); other.mentions = [Mention(user_id: "104", offset: 0, length: 6)]
        XCTAssertNil(notice(other, in: chat(group: true, muted: true)), "a mention of someone else")
        var reply = message(); reply.reply_to_id = "850"
        XCTAssertEqual(notice(reply, in: chat(group: true, muted: true), mine: ["850"])?.addressed, true, "a reply to my message")
        XCTAssertNil(notice(reply, in: chat(group: true, muted: true), mine: ["851"]), "a reply to someone else's")
    }

    func testServiceLines() {
        var pin = message(); pin.service = ServiceAction(type: "pin", message_id: "850")
        XCTAssertNotNil(notice(pin, in: chat(group: true)), "a pin announced aloud")
        pin.service?.silent = true
        XCTAssertNil(notice(pin, in: chat(group: true)), "a silent pin")
        var join = message(); join.service = ServiceAction(type: "join", users: ["104"])
        XCTAssertNil(notice(join, in: chat(group: true)))
        var call = message(); call.service = ServiceAction(type: "call")
        XCTAssertNil(notice(call, in: chat()), "the call already rang")
    }

    func testRecentIDsKeepTheNewest() {
        var ids = RecentIDs(limit: 2)
        ids.insert("1"); ids.insert("2"); ids.insert("2"); ids.insert("3")
        XCTAssertFalse(ids.contains("1"))
        XCTAssertTrue(ids.contains("2") && ids.contains("3"))
        XCTAssertEqual(ids.order, ["2", "3"])
    }
}

/// The store tells of a live message of another chat, and only while the app is in front.
@MainActor final class InAppNoticeStoreTests: XCTestCase {
    func testDemoMentionWhileInAnotherChat() async {
        let server = DemoChatServer(empty: false, group: true)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        let store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        defer { store.teardown() }
        var notices: [InAppNotice] = []
        store.onInAppNotice = { notices.append($0) }
        store.setActive(true)
        await store.start()
        func wait(_ condition: () -> Bool, _ timeout: TimeInterval) async {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
        await wait({ !store.conversations.isEmpty }, 3)
        store.openConversation(id: "201")
        await wait({ store.selected?.id == "201" && !store.loading }, 3)
        store.draft("Сейчас буду")
        store.send(nil as String?)
        await wait({ !notices.isEmpty }, 6)
        XCTAssertEqual(notices.count, 1, "my own message is no banner; John's mention in the group is")
        XCTAssertEqual(notices.first?.conversation.id, "206")
        XCTAssertEqual(notices.first?.addressed, true)
        XCTAssertTrue(notices.first?.text.hasPrefix("John: @Daniel") == true, notices.first?.text ?? "")
    }

    /// A Mac's chat stays open and drawn while the person works in another app: what comes to it is not read, and it is
    /// announced as any other chat's. It was marked read in silence.
    func testTheOpenChatIsNewsWhileNobodyIsAtTheApp() async {
        let server = DemoChatServer(empty: false, group: true)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        let store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        defer { store.teardown() }
        var notices: [InAppNotice] = []
        store.onInAppNotice = { notices.append($0) }
        store.setActive(true)
        await store.start()
        func wait(_ condition: () -> Bool, _ timeout: TimeInterval) async {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
        func unread() -> Int { store.conversations.first { $0.id == "206" }?.unread ?? -1 }
        await wait({ !store.conversations.isEmpty }, 3)
        store.openConversation(id: "201")
        await wait({ store.selected?.id == "201" && !store.loading }, 3)
        store.draft("Сейчас буду")
        store.send(nil as String?)
        await wait({ store.pending.isEmpty && store.messages.last?.text == "Сейчас буду" }, 2)
        store.openConversation(id: "206")
        store.nearBottom(true)
        await wait({ store.selected?.id == "206" && !store.loading && unread() == 0 }, 2)
        XCTAssertEqual(unread(), 0, "read while the person is here")
        store.setAttended(false)
        await wait({ !notices.isEmpty }, 6)
        XCTAssertEqual(notices.map(\.conversation.id), ["206"], "announced though it is the open chat")
        let came = notices.first?.message.id
        XCTAssertTrue(store.messages.contains { $0.id == came }, "and seen in the open chat at once")
        if let came { store.seen(upTo: came) }
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(unread(), 1, "nothing on the screen is read while nobody is there")
        store.setAttended(true)
        await wait({ unread() == 0 }, 3)
        XCTAssertEqual(unread(), 0, "read once the person is back")
    }
}

/// A mention in a community's channel comes as a hint without words: the message is read for its banner.
@MainActor final class SpaceMentionNoticeTests: ScriptedChatCase {
    func testAMentionInAChannelIsABannerUnlessTheChannelIsSilent() async {
        server.features += ["channels", "threads"]
        var level: String?
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return ["conversations": [self.json(self.chat("1"))], "spaces": [self.json(SpaceSummary(id: "40", title: "Club"))]] as [String: Any]
            case "space_get":
                var space = Space(id: "40", title: "Club", sections: [SpaceSection(id: "41", type: "section", kind: "text", name: "general")])
                space.sections[0].notify = level
                return self.json(space)
            case "messages":
                guard let id = params["message_id"] as? String, let number = Int(id) else { return ["messages": [Any](), "next_cursor": ""] }
                var row = self.message(number, "41"); row.created_at = Date().timeIntervalSince1970; row.thread_id = params["thread_id"] as? String
                return ["messages": [self.json(row)], "next_cursor": ""]
            default: return [String: Any]()
            }
        }
        let store = await connected()
        var notices: [InAppNotice] = []
        store.onInAppNotice = { notices.append($0) }
        func hint(_ id: String) {
            server.push(["type": "changed", "event": "space", "space_id": "40", "conversation_id": "41", "message_id": id, "thread_id": "12", "mention": true])
        }
        hint("21"); hint("21")
        await wait("the banner") { notices.count == 1 }
        await pause(0.05)
        XCTAssertEqual(notices.count, 1, "told once")
        XCTAssertEqual(notices.first?.title, "Club · general")
        XCTAssertEqual(notices.first?.space, "40"); XCTAssertEqual(notices.first?.thread, "12")
        level = "none"
        _ = try? await store.loadSpace("40")
        hint("22"); await pause(0.1)
        XCTAssertEqual(notices.count, 1, "«Ничего» is silent for threads as well")
    }
}
