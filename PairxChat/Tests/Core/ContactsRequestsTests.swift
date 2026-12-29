import XCTest
@testable import PairxChatCore

@MainActor final class ContactsRequestsTests: XCTestCase {
    func testGraphemeClusterLimitsForCustomNameAndNote() {
        // 64 multi-byte emoji clusters pass (counts visible characters, not UTF-8 bytes!)
        let family = "👨‍👩‍👧‍👦"
        XCTAssertEqual(ContactsLimits.visibleCount(family), 1)
        let sixtyFourEmoji = String(repeating: "🇷🇺", count: 64)
        XCTAssertEqual(ContactsLimits.visibleCount(sixtyFourEmoji), 64)
        XCTAssertTrue(ContactsLimits.validCustomName(sixtyFourEmoji))
        XCTAssertFalse(ContactsLimits.validCustomName(sixtyFourEmoji + "🇷🇺"))

        // 64 Cyrillic characters pass, 65 fails
        let cyr64 = String(repeating: "Ж", count: 64)
        XCTAssertTrue(ContactsLimits.validCustomName(cyr64))
        XCTAssertFalse(ContactsLimits.validCustomName(cyr64 + "Ж"))

        // Decomposed combining sequence normalizes to 1 grapheme
        let decomposed = "e\u{0301}"
        XCTAssertEqual(ContactsLimits.visibleCount(decomposed), 1)
        XCTAssertTrue(ContactsLimits.validCustomName(String(repeating: decomposed, count: 64)))

        // Note supports multiline up to 500 visible characters
        let note500 = String(repeating: "а", count: 249) + "\n" + String(repeating: "б", count: 250)
        XCTAssertEqual(ContactsLimits.visibleCount(note500), 500)
        XCTAssertTrue(ContactsLimits.validNote(note500))
        XCTAssertFalse(ContactsLimits.validNote(note500 + "в"))

        // Empty or whitespace normalizes to nil (clears personal name/note)
        XCTAssertNil(ContactsLimits.normalizedCustomName("   \n\t  "))
        XCTAssertNil(ContactsLimits.normalizedNote("   \n  "))
    }

    func testUnreadCounterAndFoldersExcludePendingMessageRequests() {
        var normal = Conversation(id: "1", peer_id: "10", name: "Alice", unread: 3)
        normal.is_contact = true
        var request = Conversation(id: "2", peer_id: "11", name: "Bob", unread: 4)
        request.is_contact = false
        request.is_request = true

        XCTAssertEqual(UnreadCounter.count([normal, request]), 3, "pending requests never inflate main unread badge")
        XCTAssertEqual(UnreadCounter.others([normal, request], except: "1"), 0)
        XCTAssertEqual(UnreadCounter.unreadChats([normal, request]), 1)
        XCTAssertFalse(UnreadCounter.isUnreadChat(request))

        let folder = ChatFolder(id: "f1", name: "Non-Contacts", conversation_ids: [], exclude_muted: false, exclude_read: false,
                                rules: FolderRules(include_kinds: ["others"], exclude_archived: false, exclude_ids: []))
        let membership = FolderMembership(folder)
        XCTAssertFalse(membership.contains(request), "pending requests never appear inside folders")
    }

    func testFolderKindAndStoryAudienceAcceptBothContactsAndFriends() throws {
        XCTAssertEqual(FolderKind.friends.rawValue, "contacts")
        XCTAssertEqual(FolderKind(rawValue: "contacts"), .friends)
        XCTAssertEqual(FolderKind(rawValue: "friends"), .friends)

        XCTAssertEqual(StoryAudience.friends.rawValue, "contacts")
        XCTAssertEqual(StoryAudience(rawValue: "contacts"), .friends)
        XCTAssertEqual(StoryAudience(rawValue: "friends"), .friends)

        let decodedOld = try JSONDecoder().decode(StoryAudience.self, from: Data("\"friends\"".utf8))
        let decodedNew = try JSONDecoder().decode(StoryAudience.self, from: Data("\"contacts\"".utf8))
        XCTAssertEqual(decodedOld, .friends)
        XCTAssertEqual(decodedNew, .friends)
        let encoded = String(decoding: try JSONEncoder().encode(StoryAudience.friends), as: UTF8.self)
        XCTAssertEqual(encoded, "\"contacts\"")
    }

    func testChatWireEncodesRequestAcceptAndDeclineFrames() throws {
        let acceptJSON = try ChatProtocol.encode(op: "request_accept", id: 7, params: ["conversation_id": "207"])
        let acceptBytes = try ChatWire.clientFrame(fromJSON: acceptJSON)
        let decodedAccept = try Pairx_Chat_V1_ClientFrame(serializedBytes: acceptBytes)
        if case .requestAccept(let req)? = decodedAccept.op {
            XCTAssertEqual(req.conversationID, 207)
        } else {
            XCTFail("expected requestAccept")
        }

        let declineJSON = try ChatProtocol.encode(op: "request_decline", id: 8, params: ["conversation_id": "207", "block": true])
        let declineBytes = try ChatWire.clientFrame(fromJSON: declineJSON)
        let decodedDecline = try Pairx_Chat_V1_ClientFrame(serializedBytes: declineBytes)
        if case .requestDecline(let req)? = decodedDecline.op {
            XCTAssertEqual(req.conversationID, 207)
            XCTAssertTrue(req.block)
        } else {
            XCTFail("expected requestDecline")
        }
    }

    func testPublicDisplayNameNeverLeaksPrivateCustomName() async {
        let server = DemoChatServer(empty: false, group: true, calls: true)
        let deps = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                          outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                          media: nil, demoMedia: DemoMediaStore())
        let store = ChatStore(account: "preview", demo: .data, dependencies: deps, requestTimeout: 2)
        defer { store.teardown() }
        store.setNotes(["demo-1": PersonNote(id: "demo-1", customName: "Adam (Secret Nick)", note: nil)])
        store.setActive(true)
        await store.start()
        let deadline = Date().addingTimeInterval(3)
        while !(store.connected && store.conversations.contains { $0.id == "201" }) && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        let adamChat = store.conversations.first { $0.id == "201" }
        // The device lays its own personal name over the server's (ChatStore+PersonalNames.swift).
        XCTAssertEqual(adamChat?.name, "Adam (Secret Nick)")
        XCTAssertEqual(adamChat?.public_name, "Adam")
        let safe = store.publicDisplayName(userID: "102", accountID: "demo-1", fallback: "Adam (Secret Nick)", in: adamChat)
        XCTAssertEqual(safe, "Adam", "E2EE reply/forward must use public name, never private personal name")
    }

    func testRequestChatSuppressesReadReceiptsAndAcceptMovesItToMainList() async throws {
        let server = DemoChatServer(empty: false, group: true, calls: true)
        let deps = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                          outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                          media: nil, demoMedia: DemoMediaStore())
        let store = ChatStore(account: "preview", demo: .data, dependencies: deps, requestTimeout: 2)
        defer { store.teardown() }
        store.setActive(true)
        await store.start()
        let deadline = Date().addingTimeInterval(3)
        while !(store.connected && store.conversations.contains { $0.id == "207" }) && Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        guard let req = store.conversations.first(where: { $0.id == "207" }) else {
            return XCTFail("expected demo request conversation 207")
        }
        XCTAssertTrue(req.isRequest)
        store.open(id: "207")
        XCTAssertFalse(store.canMarkRead(), "pending request chat must never mark messages read before acceptance")
        try await store.acceptRequest("207")
        XCTAssertEqual(store.conversations.first(where: { $0.id == "207" })?.isRequest, false)
    }
}
