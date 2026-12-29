import XCTest
@testable import PairxChatCore

/// What I change of a community or a group shows at once and goes back when the server refuses (ChatStore+Spaces.swift,
/// ChatStore+AtOnce.swift), and nothing is read again only to learn what is already known.
@MainActor final class SpaceChangesTests: ScriptedChatCase {
    private var answers: [String: ([String: Any]) -> Any?] = [:]
    private var title = "Клуб"

    private var space: [String: Any] {
        func section(_ id: String, _ name: String) -> [String: Any] {
            ["id": id, "type": "section", "kind": "text", "name": name, "synced": true, "category_id": "910", "rights": 0xFFFF]
        }
        let category: [String: Any] = ["id": "910", "type": "category", "name": "Чаты"]
        let older: [String: Any] = ["id": "921", "name": "Старшие", "position": 2, "permissions": 1]
        let guests: [String: Any] = ["id": "922", "name": "Гости", "position": 1, "permissions": 0]
        return ["id": "900", "kind": "community", "title": title, "role": "owner", "rights": SpaceRights.all, "notify": "all", "pts": "1",
                "sections": [category, section("911", "общий"), section("912", "мемы")],
                "roles": [older, guests]]
    }
    private func ready() async throws -> ChatStore {
        server.features += ["channels", "slow_mode", "auto_delete"]
        server.answer = { [unowned self] op, params in
            if let given = self.answers[op] { return given(params) }
            switch op {
            case "list": return ["conversations": [self.json(self.chat("500", group: true))], "spaces": [["id": "900", "title": self.title, "pts": "1"]]] as [String: Any]
            case "space_get": return self.space
            default: return [String: Any]()
            }
        }
        let store = await connected()
        await wait("the communities") { store.spaces != nil }
        try await store.loadSpace("900")
        server.log = []
        return store
    }
    /// The answers of an operation, each held until it is let go.
    private final class Line { var held: [ScriptedServer.Held] = [] }
    private func hold(_ op: String) -> Line {
        let line = Line()
        answers[op] = { _ in let answer = ScriptedServer.Held(); line.held.append(answer); return answer }
        return line
    }
    private func refused(_ task: Task<Void, Error>) async -> Bool { if case .failure = await task.result { return true }; return false }

    func testASwitchShowsAtOnceAndNothingIsReadAgain() async throws {
        let store = try await ready()
        let line = hold("space_edit")
        let change = Task { try await store.setSpaceNotify("900", "none") }
        await wait("asked") { line.held.count == 1 }
        XCTAssertEqual(store.space("900")?.notify, "none")
        line.held[0].go?([String: Any]())
        try await change.value
        XCTAssertEqual(store.space("900")?.notify, "none"); XCTAssertEqual(server.count("space_get"), 0)
    }

    func testTheLastChoiceWinsAndChoicesGoInOrder() async throws {
        let store = try await ready()
        let line = hold("space_edit")
        let first = Task { try await store.setSpaceNotify("900", "mentions") }
        await wait("the first") { line.held.count == 1 }
        let second = Task { try await store.setSpaceNotify("900", "none") }
        await wait("shown") { store.space("900")?.notify == "none" }
        await pause(0.05)
        XCTAssertEqual(line.held.count, 1, "the second waits for the first one's answer")
        line.held[0].go?([String: Any]())
        try await first.value
        XCTAssertEqual(store.space("900")?.notify, "none")
        await wait("the second") { line.held.count == 2 }
        // Refused, it goes back to the first, which the server took.
        line.held[1].go?(ScriptedServer.Refusal(code: 403))
        let back = await refused(second)
        XCTAssertTrue(back); XCTAssertEqual(store.space("900")?.notify, "mentions"); XCTAssertEqual(server.count("space_get"), 0)
    }

    func testARefusalTakesBackOnlyItsOwnChange() async throws {
        let store = try await ready()
        let edits = hold("space_edit"), mutes = hold("mute")
        let name = Task { try await store.editSpace("900", title: "Другой") }
        let sound = Task { try await store.muteSection("900", "911", muted: true) }
        await wait("both asked") { edits.held.count == 1 && mutes.held.count == 1 }
        XCTAssertEqual(store.space("900")?.title, "Другой"); XCTAssertEqual(store.space("900")?.section("911")?.is_muted, true)
        // A read of the community meanwhile leaves both on screen.
        try await store.loadSpace("900")
        XCTAssertEqual(store.space("900")?.title, "Другой")
        edits.held[0].go?(ScriptedServer.Refusal(code: 403))
        let back = await refused(name)
        XCTAssertTrue(back); XCTAssertEqual(store.space("900")?.title, "Клуб"); XCTAssertEqual(store.space("900")?.section("911")?.is_muted, true)
        mutes.held[0].go?([String: Any]())
        try await sound.value
        XCTAssertEqual(store.space("900")?.section("911")?.is_muted, true)
    }

    /// Who may see a channel, or join, is not said to be saved before the server says so.
    func testAccessShowsOnlyOnceTheServerHasIt() async throws {
        let store = try await ready()
        let line = hold("section_permissions"), names = hold("space_edit")
        let closed = SpaceOverride(target_kind: "role", target_id: "900", allow: 0, deny: 1)
        let rights = Task { try await store.setSectionPermissions("900", "911", [closed]) }
        let open = Task { try await store.editSpace("900", publicName: "cyberclub") }
        await wait("asked") { line.held.count == 1 && names.held.count == 1 }
        XCTAssertEqual(store.space("900")?.section("911")?.overrides, []); XCTAssertEqual(store.space("900")?.section("911")?.synced, true)
        XCTAssertNil(store.space("900")?.public_name)
        line.held[0].go?([String: Any]()); names.held[0].go?([String: Any]())
        try await rights.value; try await open.value
        XCTAssertEqual(store.space("900")?.section("911")?.overrides, [closed]); XCTAssertEqual(store.space("900")?.section("911")?.synced, false)
        XCTAssertEqual(store.space("900")?.public_name, "cyberclub"); XCTAssertEqual(server.count("space_get"), 0)
    }

    func testTheOrderOfChannelsAndRolesShowsAtOnce() async throws {
        let store = try await ready()
        let line = hold("sections_order"), roles = hold("roles_order")
        let order = Task { try await store.orderSections("900", [("912", nil), ("910", nil), ("911", "910")]) }
        let above = Task { try await store.orderRoles("900", ["922", "921"]) }
        await wait("asked") { line.held.count == 1 && roles.held.count == 1 }
        XCTAssertEqual(store.space("900")?.sections.map(\.id), ["912", "910", "911"])
        XCTAssertNil(store.space("900")?.section("912")?.category_id); XCTAssertEqual(store.space("900")?.roles.map(\.position), [2, 1])
        XCTAssertEqual(store.space("900")?.roles.map(\.id), ["922", "921"])
        line.held[0].go?(ScriptedServer.Refusal(code: 403)); roles.held[0].go?([String: Any]())
        let back = await refused(order)
        try await above.value
        XCTAssertTrue(back); XCTAssertEqual(store.space("900")?.sections.map(\.id), ["910", "911", "912"])
        XCTAssertEqual(store.space("900")?.roles.map(\.id), ["922", "921"])
    }

    /// The server's own reply says what a channel or a role is now.
    func testANewChannelAndRoleComeFromTheReply() async throws {
        let store = try await ready()
        answers["section_save"] = { _ in ["id": "913", "type": "section", "kind": "text", "name": "правила", "category_id": "910", "synced": true, "rights": 1] as [String: Any] }
        answers["role_save"] = { _ in ["id": "923", "name": "Новые", "position": 1, "permissions": 0] as [String: Any] }
        try await store.saveSection("900", section: nil, kind: "text", name: "правила", categoryID: "910")
        try await store.saveRole("900", role: nil, name: "Новые", color: nil, permissions: 0, hoist: false, mentionable: false)
        XCTAssertEqual(store.space("900")?.section("913")?.name, "правила")
        XCTAssertEqual(store.space("900")?.roles.map(\.id), ["921", "922", "923"]); XCTAssertEqual(store.space("900")?.roles.map(\.position), [3, 2, 1])
        XCTAssertEqual(server.count("space_get"), 0)
    }

    /// No answer: the change is not sent again, and what the server has is read.
    func testAnUnknownOutcomeIsReadNotRepeated() async throws {
        let store = try await ready()
        answers["space_edit"] = { [unowned self] _ in self.title = "Взято"; return ScriptedServer.Refusal(code: 503) }
        let back = await refused(Task { try await store.editSpace("900", title: "Взято") })
        XCTAssertTrue(back)
        await wait("read") { store.space("900")?.title == "Взято" }
        XCTAssertEqual(server.count("space_edit"), 1); XCTAssertEqual(server.count("space_get"), 1)
    }

    func testARowsSoundAndPinDoNotUndoEachOther() async throws {
        let store = try await ready()
        let mutes = hold("mute")
        let sound = Task { try await store.muteSpace("900", muted: true) }
        await wait("asked") { mutes.held.count == 1 }
        let pin = Task { try await store.pinSpace("900", pinned: true) }
        await wait("both shown") { store.spaces?.first?.is_muted == true && store.spaces?.first?.is_pinned == true }
        mutes.held[0].go?(ScriptedServer.Refusal(code: 403))
        let back = await refused(sound)
        try await pin.value
        XCTAssertTrue(back); XCTAssertEqual(store.spaces?.first?.is_muted, false); XCTAssertEqual(store.space("900")?.is_muted, false)
    }

    func testAGroupsSlowModeAndTimerShowAtOnceAndGoBackWhenRefused() async throws {
        let store = try await ready()
        let slow = hold("group_edit"), timer = hold("auto_delete")
        let first = Task { try await store.setSlowMode("500", seconds: 30) }, erase = Task { try await store.setAutoDelete("500", seconds: 86_400) }
        await wait("asked") { slow.held.count == 1 && timer.held.count == 1 }
        XCTAssertEqual(store.conversations.first?.slow_mode, 30); XCTAssertEqual(store.conversations.first?.auto_delete, 86_400)
        slow.held[0].go?(ScriptedServer.Refusal(code: 403)); timer.held[0].go?(ScriptedServer.Refusal(code: 403))
        let one = await refused(first), two = await refused(erase)
        XCTAssertTrue(one && two); XCTAssertNil(store.conversations.first?.slow_mode); XCTAssertNil(store.conversations.first?.auto_delete)
    }

    func testTheLinksFollowTheServersReplies() {
        func link(_ id: String, primary: Bool = false) -> InviteLink { InviteLink(id: id, code: id, url: id, created_by: "1", primary: primary) }
        var lists = InviteLists(primary: link("1", primary: true), links: [link("2")])
        lists.saved(link("3"))
        var renamed = link("2"); renamed.title = "Друзья"; lists.saved(renamed)
        XCTAssertEqual(lists.links.map(\.id), ["3", "2"]); XCTAssertEqual(lists.links.last?.title, "Друзья")
        var gone = renamed; gone.revoked = true
        lists.took("revoke", renamed, reply: gone)
        XCTAssertEqual(lists.links.map(\.id), ["3"]); XCTAssertEqual(lists.revoked, [gone]); XCTAssertEqual(lists.primary?.id, "1")
        lists.took("reset", nil, reply: link("4", primary: true))
        XCTAssertEqual(lists.primary?.id, "4"); XCTAssertEqual(lists.revoked.map(\.id), ["1", "2"])
        lists.took("delete", gone, reply: nil)
        XCTAssertEqual(lists.revoked.map(\.id), ["1"])
        lists.took("delete_revoked", nil, reply: nil)
        XCTAssertTrue(lists.revoked.isEmpty)
    }

    func testChangesOverTheServersWord() {
        var going = ChangesGoing([1: "a", 2: "b"])
        let first = UUID(), second = UUID()
        going.lay(first) { $0[1] = "x" }; going.lay(second) { $0[1] = "y" }
        XCTAssertEqual(going.shown[1], "y")
        going.read([1: "z", 2: "c"])
        XCTAssertEqual(going.shown, [1: "y", 2: "c"])
        going.answered(second, taken: false)
        XCTAssertEqual(going.shown[1], "x", "a refused one leaves those before it")
        going.answered(first, taken: false)
        XCTAssertEqual(going.shown[1], "z"); XCTAssertTrue(going.isEmpty)
    }

    func testARefusedRightDoesNotGoWithTheNext() {
        var going = ChangesGoing(0)
        let first = UUID(), second = UUID()
        going.lay(first) { $0 |= 1 }; going.lay(second) { $0 |= 2 }
        XCTAssertEqual(going.shown, 3); XCTAssertEqual(going.asked(first), 1)
        going.answered(first, taken: false)
        XCTAssertEqual(going.asked(second), 2)
        going.lay(first) { $0 |= 1 }; going.answered(first, taken: true)
        XCTAssertEqual(going.asked(second), 3, "a taken one stays")
    }
}
