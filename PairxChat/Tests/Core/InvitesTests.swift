import XCTest
@testable import PairxChatCore

/// Invite links and join requests in the client core.
@MainActor final class InvitesTests: XCTestCase {
    var store: ChatStore!

    func make() async {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false, group: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
        await waitUntil({ self.store.connected && self.store.conversations.count == 6 }, "connected")
    }
    override func tearDown() { store?.teardown(); store = nil }
    func waitUntil(_ condition: @escaping () -> Bool, _ what: String) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func testCodesComeFromTheAddressesPeopleSend() {
        let code = "AbCdEfGhIjKlMnOpQrStUv"
        XCTAssertEqual(InviteCode.parse("https://zeyt.me/join/\(code)"), code)
        XCTAssertEqual(InviteCode.parse("  https://zeyt.me/join/\(code)?from=tg \n"), code)
        XCTAssertEqual(InviteCode.parse(code), code)
        XCTAssertNil(InviteCode.parse("https://evil.example/join/\(code)"), "another site's link is not ours")
        XCTAssertNil(InviteCode.parse("https://pairx.org/privacy"))
        XCTAssertNil(InviteCode.parse("https://zeyt.me/join/../\(code)"))
        XCTAssertNil(InviteCode.parse("короткий"))
        XCTAssertEqual(InviteCode.url(code), "https://zeyt.me/join/\(code)")
        // Links are zeyt.me's; zeyt.org's and the earlier pairx.org's open the same invite.
        for host in ["zeyt.me", "ZEYT.me", "zeyt.org", "www.zeyt.org"] { XCTAssertEqual(InviteCode.parse("https://\(host)/join/\(code)"), code, host) }
        XCTAssertNil(InviteCode.parse("https://zeyt.example/join/\(code)"))
    }

    func testJoiningServiceMessagesSayHowPeopleCame() {
        let names = ["2": "Пётр", "3": "Анна"]
        func say(_ action: ServiceAction, by actor: String = "1") -> String { ServiceText.describe(action, actor: "Иван", actorID: actor, selfID: "9", names: names) }
        XCTAssertEqual(say(ServiceAction(type: "join", via: "link")), "Иван joined the group via a link")
        XCTAssertEqual(say(ServiceAction(type: "join", via: "link"), by: "9"), "You joined the group via a link")
        XCTAssertEqual(say(ServiceAction(type: "join", users: ["2", "3"], via: "request")), "Иван accepted Пётр, Анна into the group")
        XCTAssertEqual(say(ServiceAction(type: "join", users: ["9"], via: "request")), "Иван accepted you into the group")
    }

    func testALinkOpensAGroupTheReaderJoins() async throws {
        await make()
        store.openInvite(DemoInvite.foreign)
        XCTAssertEqual(store.takeInvite(), DemoInvite.foreign); XCTAssertNil(store.takeInvite(), "shown once")
        let preview = try await store.resolveInvite(DemoInvite.foreign)
        XCTAssertEqual(preview.title, "Photo club"); XCTAssertFalse(preview.member)
        let joined = try await store.joinInvite(DemoInvite.foreign)
        XCTAssertEqual(joined.state, "joined")
        await waitUntil({ self.store.selected?.id == DemoInvite.foreignID }, "the joined group opens")
        let again = try await store.joinInvite(InviteCode.url(DemoInvite.foreign))
        XCTAssertEqual(again.state, "member")
        do { _ = try await store.resolveInvite("NoSuchInviteCodeAtAll12"); XCTFail("a link that is gone") } catch {}
    }

    func testAdminsManageLinksAndDecideRequests() async throws {
        await make()
        XCTAssertEqual(store.conversations.first { $0.id == "206" }?.pending_requests, 2, "the approver sees how many wait")
        let primary = try await store.primaryInviteLink("206")
        XCTAssertEqual(primary?.primary, true)
        let made = try await store.saveInviteLink("206", invite: nil, title: "Для старост", expires: Date().addingTimeInterval(86_400), limit: 10, approval: false)
        XCTAssertEqual(made?.title, "Для старост"); XCTAssertEqual(made?.usage_limit, 10)
        let links = try await store.inviteLinks("206")
        XCTAssertEqual(Set(links.map(\.id)), Set([primary?.id, made?.id].compactMap { $0 }))
        try await store.inviteAction("206", invite: made?.id, "revoke")
        let revoked = try await store.inviteLinks("206", revoked: true)
        XCTAssertEqual(revoked.map(\.id), [made?.id].compactMap { $0 })
        let requests = try await store.joinRequests("206")
        XCTAssertEqual(requests.map(\.id), ["107", "105"])
        let decided = try await store.decideJoinRequests("206", users: ["107"], approve: true)
        XCTAssertEqual(decided.approved, ["107"])
        try await store.decideJoinRequests("206", users: [], all: true, approve: false)
        let left = try await store.joinRequests("206")
        XCTAssertEqual(left, [])
        XCTAssertFalse(InviteLink(id: "1", code: "x", url: "", created_by: "1", usage_limit: 1, usage_count: 1).working(), "used up")
        XCTAssertFalse(InviteLink(id: "1", code: "x", url: "", created_by: "1", expires_at: 1).working(), "expired")
    }

    /// builds call api.zeyt.org while the server still hands out api.zeyt.org links; both are one server.
    func testBothApiHostsAreOneServer() {
        XCTAssertTrue(Brand.sameServer("api.zeyt.org", "api.zeyt.org"))
        XCTAssertTrue(Brand.sameServer("127.0.0.1", "127.0.0.1"))
        XCTAssertFalse(Brand.sameServer("api.zeyt.org", "evil.example"))
        XCTAssertFalse(Brand.sameServer(nil, "api.zeyt.org"))
        let base = URL(string: "https://api.zeyt.org/ws/chat")!
        XCTAssertTrue(MediaURL.isPrivate(URL(string: "https://api.zeyt.org/chat/media/1")!, base: base))
        XCTAssertFalse(MediaURL.isPrivate(URL(string: "https://zeyt.org/chat/media/1")!, base: base))
    }
}

