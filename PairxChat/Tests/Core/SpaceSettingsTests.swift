import XCTest
@testable import PairxChatCore

/// A community's settings and members (stages 2b and 2c): the store against the demonstration's
/// server, which checks as messaging does. Port of SpaceSettingsTest.kt and SpaceMembersTest.kt.
@MainActor final class SpaceSettingsTests: XCTestCase {
    private let owned = "402", club = "401"
    var store: ChatStore!

    func make() async {
        let server = DemoChatServer(empty: false)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
        let deadline = Date().addingTimeInterval(4)
        while !(store.connected && store.spaces != nil) && Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertNotNil(store.spaces)
    }
    override func tearDown() { store?.teardown(); store = nil }
    private func fails(_ block: () async throws -> Void) async -> Bool {
        do { try await block(); return false } catch { return true }
    }
    private func member(_ space: String, _ id: String) async throws -> SpaceMember {
        let members = try await store.spaceMembers(space).members
        return try XCTUnwrap(members.first { $0.id == id })
    }

    // MARK: Settings

    func testAChannelIsMadeInACategoryChangedWhollyAndDeleted() async throws {
        await make()
        let space = try await store.loadSpace(owned)
        let text = try XCTUnwrap(space.sections.first(where: \.isCategory))
        let made = try await store.saveSection(owned, section: nil, kind: "text", name: "  правила ", topic: "Читать всем", categoryID: text.id)
        XCTAssertEqual(made.name, "правила"); XCTAssertEqual(made.category_id, text.id); XCTAssertTrue(made.synced, "a new channel follows its category")
        // A change states the whole channel: the slow mode set, the topic and the following stay.
        let changed = try await store.saveSection(owned, section: made, kind: nil, name: "правила", topic: made.topic, slowMode: 30)
        XCTAssertEqual(changed.slow_mode, 30); XCTAssertEqual(changed.topic, "Читать всем"); XCTAssertTrue(changed.synced)
        XCTAssertEqual(store.space(owned)?.section(made.id)?.slow_mode, 30)
        let refused = await fails { _ = try await self.store.saveSection(self.owned, section: changed, kind: nil, name: "правила", slowMode: 7) }
        XCTAssertTrue(refused, "a refused change says why")
        try await store.deleteSection(owned, made.id)
        XCTAssertNil(store.space(owned)?.item(made.id))
    }

    func testChannelsMoveBetweenCategoriesAndADeletedCategoryKeepsThem() async throws {
        await make()
        try await store.loadSpace(owned)
        let games = try await store.saveSection(owned, section: nil, kind: "category", name: "Игры")
        var space = try XCTUnwrap(store.space(owned))
        XCTAssertEqual(space.sections.filter(\.isCategory).map(\.name), ["Text channels", "Voice rooms", "Игры"])
        // «мемы» into «Игры», which goes first: every category and channel in the new order.
        let memes = try XCTUnwrap(space.sections.first { $0.name == "memes" })
        var order: [(id: String, category: String?)] = [(games.id, nil), (memes.id, games.id)]
        for group in SpaceLayout.groups(space) {
            guard let category = group.category, category.id != games.id else { continue }
            order.append((category.id, nil))
            for section in group.sections where section.id != memes.id { order.append((section.id, category.id)) }
        }
        try await store.orderSections(owned, order)
        space = try XCTUnwrap(store.space(owned))
        XCTAssertEqual(space.sections.filter(\.isCategory).map(\.name), ["Игры", "Text channels", "Voice rooms"])
        XCTAssertEqual(space.section(memes.id)?.category_id, games.id)
        XCTAssertEqual(space.section(memes.id)?.synced, false, "moved to another category, it no longer follows the old one")
        try await store.deleteSection(owned, games.id)
        space = try XCTUnwrap(store.space(owned))
        XCTAssertNil(space.section(memes.id)?.category_id)
        XCTAssertEqual(SpaceLayout.groups(space).first?.sections.first?.id, memes.id, "a channel outside categories comes first")
    }

    func testAChannelsPermissionsSetItApartFromItsCategory() async throws {
        await make()
        let space = try await store.loadSpace(owned)
        XCTAssertTrue(space.canEditPermissions)
        let general = try XCTUnwrap(space.sections.first { $0.name == "general" })
        XCTAssertTrue(general.synced)
        let readOnly = SpaceOverride(target_kind: "role", target_id: space.id, allow: 0, deny: SpaceRights.send)
        try await store.setSectionPermissions(owned, general.id, [readOnly, SpaceOverride(target_kind: "role", target_id: "nobody", allow: 0, deny: 0)])
        let after = try XCTUnwrap(store.space(owned)?.section(general.id))
        XCTAssertEqual(after.overrides, [readOnly], "an empty override is none")
        XCTAssertFalse(after.synced, "its own permissions now")
        let refused = await fails {
            try await self.store.setSectionPermissions(self.owned, general.id, [SpaceOverride(target_kind: "role", target_id: space.id, allow: SpaceRights.ban, deny: 0)])
        }
        XCTAssertTrue(refused, "a right that means nothing in a channel is refused")
    }

    func testRolesFollowTheHierarchy() async throws {
        await make()
        var space = try await store.loadSpace(owned)
        XCTAssertTrue(space.canAddRole); XCTAssertEqual(space.myTop, Int.max)
        let hosts = try await store.saveRole(owned, role: nil, name: "Ведущие", color: 2, permissions: SpaceRights.pin | SpaceRights.mentionAll, hoist: true, mentionable: true)
        let guests = try await store.saveRole(owned, role: nil, name: "Гости", color: nil, permissions: 0, hoist: false, mentionable: false)
        space = try XCTUnwrap(store.space(owned))
        XCTAssertEqual(space.roles.map(\.name), ["Ведущие", "Гости"], "a new role goes just above «@все», under the older ones")
        try await store.orderRoles(owned, [guests.id, hosts.id])
        space = try XCTUnwrap(store.space(owned))
        XCTAssertEqual(space.roles.map(\.name), ["Гости", "Ведущие"]); XCTAssertEqual(space.roles.map(\.position), [2, 1])
        let everyone = try XCTUnwrap(space.everyone)
        try await store.saveRole(owned, role: everyone, name: "", color: nil, permissions: everyone.permissions & ~SpaceRights.media, hoist: false, mentionable: false)
        XCTAssertFalse(SpaceRights.has(store.space(owned)?.everyone?.permissions, SpaceRights.media), "«@все» changes its permissions only")
        try await store.deleteRole(owned, guests.id)
        XCTAssertEqual(store.space(owned)?.roles.map(\.name), ["Ведущие"])
        // A member without a role of their own manages none.
        let club = try await store.loadSpace(self.club)
        XCTAssertFalse(club.canManageRoles); XCTAssertFalse(club.canAddRole); XCTAssertEqual(club.myTop, 0)
        XCTAssertFalse(club.mayGrant(SpaceRights.ban)); XCTAssertTrue(club.mayGrant(SpaceRights.send))
    }

    func testTheSwitchesAreTheWordsOfThePlan() {
        let text = SpaceRightsText.section("text").flatMap { $0.rights.map(\.bit) }
        XCTAssertFalse(text.contains(SpaceRights.connect), "a text channel has no voice")
        XCTAssertFalse(text.contains(SpaceRights.invite), "inviting is the community's, not a channel's")
        XCTAssertTrue(SpaceRightsText.section("voice").flatMap { $0.rights.map(\.bit) }.contains(SpaceRights.connect))
        let role = SpaceRightsText.role.flatMap { $0.rights.map(\.bit) }
        XCTAssertEqual(role.count, Set(role).count, "each switch once")
        XCTAssertFalse(role.contains(SpaceRights.threadSend), "threads come in stage 5")
    }

    // MARK: Members

    func testMembersComeOwnerAndRolesFirstNamedAsTheCommunityNamesThem() async throws {
        await make()
        let club = try await store.loadSpace(self.club)
        let page = try await store.spaceMembers(self.club)
        XCTAssertEqual(page.members.prefix(3).map(\.id), ["103", "105", "104"], "the owner, then the highest roles")
        let saul = try XCTUnwrap(page.members.first { $0.id == "104" })
        XCTAssertEqual(saul.name, "Ghost", "a nickname is the name everyone sees"); XCTAssertEqual(saul.nickname, "Ghost")
        XCTAssertEqual(saul.roles, ["4012"])
        let found = try await store.spaceMembers(self.club, query: "gho")
        XCTAssertEqual(found.members.map(\.name), ["Ghost"])
        // A member with no role of their own acts on nobody; nobody acts on the owner.
        XCTAssertFalse(club.outranks(saul))
        let owned = try await store.loadSpace(self.owned)
        var elliot = try await member(self.owned, "102")
        XCTAssertTrue(owned.outranks(elliot))
        elliot.role = "owner"
        XCTAssertFalse(owned.outranks(elliot))
    }

    func testTheOwnerGivesRolesNicknamesAndTimeouts() async throws {
        await make()
        try await store.loadSpace(owned)
        let hosts = try await store.saveRole(owned, role: nil, name: "Ведущие", color: 2, permissions: SpaceRights.pin, hoist: true, mentionable: false)
        try await store.setMemberRoles(owned, "102", [hosts.id])
        try await store.setMemberNickname(owned, "102", "  Эл ")
        let until = Int64(Date().timeIntervalSince1970) + 3600
        try await store.timeoutMember(owned, "102", until: until)
        var elliot = try await member(owned, "102")
        XCTAssertEqual(elliot.roles, [hosts.id]); XCTAssertEqual(elliot.name, "Эл"); XCTAssertEqual(try XCTUnwrap(elliot.timeout_until), Double(until), accuracy: 2, "so long from now, by the server's clock")
        let tooLong = await fails { try await self.store.timeoutMember(self.owned, "102", until: until + 30 * 86400) }
        XCTAssertTrue(tooLong, "a timeout is up to 28 days")
        try await store.timeoutMember(owned, "102", until: 0)
        try await store.setMemberNickname(owned, "102", "")
        elliot = try await member(owned, "102")
        XCTAssertNil(elliot.timeout_until); XCTAssertNil(elliot.nickname); XCTAssertEqual(elliot.name, "Adam")
    }

    func testARemovedMemberGoesAndABannedOneWaitsInTheList() async throws {
        await make()
        try await store.loadSpace(owned)
        try await store.removeSpaceMember(owned, "106", ban: false)
        try await store.removeSpaceMember(owned, "104", ban: true, until: Int64(Date().timeIntervalSince1970) + 86400)
        let left = try await store.spaceMembers(owned).members.map(\.id)
        XCTAssertFalse(left.contains("106")); XCTAssertFalse(left.contains("104"))
        let banned = try await store.spaceBanned(owned).map(\.id)
        XCTAssertEqual(banned, ["104"])
        try await store.unbanSpaceMember(owned, "104")
        let none = try await store.spaceBanned(owned)
        XCTAssertTrue(none.isEmpty)
        let me = store.selfID
        let leaving = await fails { try await self.store.removeSpaceMember(self.owned, me, ban: false) }
        XCTAssertTrue(leaving, "leaving is for oneself")
        // A member without the right to ban sees nobody banned and removes nobody.
        try await store.loadSpace(club)
        let seen = await fails { _ = try await self.store.spaceBanned(self.club) }
        let removed = await fails { try await self.store.removeSpaceMember(self.club, "102", ban: false) }
        XCTAssertTrue(seen); XCTAssertTrue(removed)
    }

    func testMyOwnNicknameIsMine() async throws {
        await make()
        try await store.loadSpace(club)
        try await store.setMemberNickname(club, store.selfID, "Ты из клуба")
        XCTAssertEqual(store.space(club)?.nickname, "Ты из клуба")
        let another = await fails { try await self.store.setMemberNickname(self.club, "102", "Эл") }
        XCTAssertTrue(another, "another's nickname takes the right to ban")
    }

    func testAChannelAndTheCommunityAreMutedAsAnyChat() async throws {
        await make()
        try await store.loadSpace(club)
        try await store.muteSection(club, "414", muted: true)
        XCTAssertEqual(store.space(club)?.section("414")?.is_muted, true)
        try await store.muteSpace(club, muted: true)
        XCTAssertEqual(store.space(club)?.is_muted, true)
        let deadline = Date().addingTimeInterval(3)
        while store.spaces?.first(where: { $0.id == club })?.is_muted != true && Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(store.spaces?.first { $0.id == club }?.is_muted, true)
        try await store.setSpaceSuppress(club, all: true)
        XCTAssertEqual(store.space(club)?.suppress_all, true)
    }
}
