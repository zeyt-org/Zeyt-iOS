import Foundation

// Communities: their rows come with `list` (`spaces`), each one in full with `space_get`. A
// community's channel opens as a chat (`kind: section`) through the operations of every chat; the socket says which one it
// shows (`section_watch`), and the others' new messages come as short hints (`event: space`). Channels: until then their rows stay out of «Чаты». Port of ChatStoreSpaces.kt.

/// What the store keeps of communities.
@MainActor public final class SpacesState {
    /// My communities from the last list; nil until a server that has them listed.
    var summaries: [SpaceSummary]?
    /// Communities read in full, by id.
    var details: [String: Space] = [:]
    /// Changes of mine shown in `details` and not answered for yet, by community, and the same of the communities' rows.
    var going: [String: ChangesGoing<Space>] = [:]
    var rowsGoing: [String: ChangesGoing<SpaceSummary>] = [:]
    /// How many of my changes of a community were answered: a read asked for before one of them may not have it.
    var answered: [String: Int] = [:]
    /// Bumped when a community changed (an event, a hint, my own action): its open page shows it again.
    var revisions: [String: Int] = [:]
    /// The community channel this socket shows; said again after every reconnect.
    var watched: String?
    /// The newest telling of it, and the channels being told as no longer shown.
    var watching: UUID?
    var unwatching: [String: Task<Void, Never>] = [:]
    /// A community the shell opens as soon as it can: joined by a link, or the channel of a push tapped.
    var pendingOpen: (space: String, section: String?)?
    /// Where in a channel to go once it opens: a thread (a push of it), or a message (a mention's banner, what a search found).
    var place: (section: String, thread: String?, message: String?, since: Date)?
    /// Communities read in full, the last read first; those among them shown as they were kept, not read in this run yet.
    var read: [String] = []
    var kept: Set<String> = []
    /// `revisions` as the kept communities were last written.
    var written: [String: Int]?
    /// Bumped when a community itself changed — its people, their roles, its settings — and not when something was written there.
    var peopleRevisions: [String: Int] = [:]
    /// Mentions already told by a banner.
    var announced = RecentIDs()
    /// Communities whose log moved past what was read (an event, a newer `pts` in the list): their page reads them again.
    var stale: Set<String> = []
    /// Communities something was written, read or deleted in since they were read, or whose connection was away: their page
    /// reads them again while it is on screen, or once it is.
    var news: Set<String> = []
    /// Counts what is heard of channels, and when each was heard of last: an answer asked for before that does not take it back.
    var heard = 0
    var heardAt: [String: Int] = [:]
    /// The last message a hint counted in a channel: a hint does not say whose it is, and my own is taken off again.
    var hinted: [String: String] = [:]
    /// Channels I am deleting: they close without a word.
    var deleting: Set<String> = []
    /// The open channel was deleted or closed to me: its community, and what its page says of it.
    var sectionGone: (space: String, text: String)?
    /// My timeout in a community ends then: it is read again, and its channels open for writing.
    var timeoutEnds: [String: Task<Void, Never>] = [:]
    /// Communities I just deleted or left, and when: a list or a page read before that, answered after it, must not bring them
    /// back (a deleted community stayed on an endless spinner until the list was read again).
    var forgotten: [String: Date] = [:]
    func isForgotten(_ id: String) -> Bool { forgotten[id].map { Date().timeIntervalSince($0) < 60 } ?? false }
    init() {}
}

private struct BannedReply: Decodable { let users: [GroupBan]? }
private struct AuditPage: Decodable { let entries: [SpaceAuditEntry] }

extension ChatStore {
    /// The server has communities and this app shows them.
    public var spacesSupported: Bool { connected && client.supports("channels") }
    /// My communities, as the last list gave them; nil until known.
    public var spaces: [SpaceSummary]? { spacesState.summaries }
    /// A community read in full, as last read.
    public func space(_ id: String) -> Space? { spacesState.details[id] }
    /// What is shown of the community was kept on the device: the server has not answered for it in this run yet.
    public func spaceIsKept(_ id: String) -> Bool { spacesState.kept.contains(id) }
    /// Changes when the community's people, their roles or its settings did, not with its messages: an open list of members is read again.
    public func spaceMembersRevision(_ id: String) -> Int { spacesState.peopleRevisions[id] ?? 0 }
    /// Changes with every event of the community: an open page reads it again.
    public func spaceRevision(_ id: String) -> Int { spacesState.revisions[id] ?? 0 }
    /// The community is to be read again by its page: it changed itself, or, for a page on screen, something came in its channels.
    public func awaitsReading(_ id: String, shown: Bool) -> Bool { spacesState.stale.contains(id) || shown && spacesState.news.contains(id) }
    /// Why the open channel of the community closed by itself, once: its page says it.
    public func takeSectionGone(_ id: String) -> String? {
        guard let gone = spacesState.sectionGone, gone.space == id else { return nil }
        spacesState.sectionGone = nil
        return gone.text
    }
    /// Unread mentions of me across my communities: the tab's badge.
    public var spaceMentions: Int { spacesState.summaries?.reduce(0) { $0 + $1.unread_mentions } ?? 0 }

    /// Reads a community in full: its channels, roles and my rights.
    @discardableResult
    public func loadSpace(_ id: String) async throws -> Space {
        let answered = spacesState.answered[id], asked = spacesState.heard
        // What comes from here on may be missing from the answer, and asks for another read.
        spacesState.stale.remove(id); spacesState.news.remove(id)
        let space: Space
        do { space = try await client.request("space_get", ["space_id": id], as: Space.self) } catch {
            // Not mine any more: the list says so, and its pages close (`lostSpace`).
            if let code = (error as? ChatError)?.code, code == 403 || code == 404, spacesState.details[id] != nil, let sync { Task { await sync.syncListCoalesced() } }
            throw error
        }
        guard answered == spacesState.answered[id] else { return try await loadSpace(id) }
        keepSpace(space, asked: asked)
        return space
    }

    /// Creates a community from a template (`community`, `games`, `friends`, `empty`); `publicName` makes it public. A photo
    /// goes after it, as a group's does. The same `requestID` repeated returns the same community.
    public func createSpace(template: String, title: String, about: String?, publicName: String?, photo: Data? = nil,
                            requestID: String = ChatIDs.messageKey()) async throws -> Space {
        var params: [String: Any] = ["kind": "community", "template": template, "title": title, "client_request_id": requestID]
        if let about = about?.trimmingCharacters(in: .whitespacesAndNewlines), !about.isEmpty { params["about"] = about }
        if let publicName, !publicName.isEmpty { params["public_name"] = publicName }
        let created = try await client.request("space_create", params, as: Space.self)
        spacesState.forgotten[created.id] = nil
        keepSpace(created)
        refresh()
        // It opens at once; the photo comes after it, or it is said why not.
        if let photo {
            Task { [weak self] in
                do { try await self?.setSpacePhoto(created.id, jpeg: photo) } catch { self?.setError(Strings.Media.photoUploadFailed) }
            }
        }
        return spacesState.details[created.id] ?? created
    }
    /// A public community by its name, before joining it.
    public func resolveSpace(_ publicName: String) async throws -> SpacePreview {
        try await client.request("space_resolve", ["public_name": publicName], as: SpacePreview.self)
    }
    /// Joins a public community by its name.
    @discardableResult
    public func joinSpace(_ publicName: String) async throws -> Space {
        let joined = try await client.request("space_join", ["public_name": publicName], as: Space.self)
        spacesState.forgotten[joined.id] = nil
        keepSpace(joined)
        refresh()
        return joined
    }
    /// Leaves a community; its owner hands it to the next in line.
    public func leaveSpace(_ id: String) async throws {
        _ = try await client.request("space_leave", ["space_id": id], as: EmptyPayload.self)
        forgetSpace(id); refresh()
    }
    /// The owner deletes the community for everyone, with all its channels.
    public func deleteSpace(_ id: String) async throws {
        _ = try await client.request("space_delete", ["space_id": id], as: EmptyPayload.self)
        forgetSpace(id); refresh()
    }
    public func editSpace(_ id: String, title: String? = nil, about: String? = nil, publicName: String? = nil) async throws {
        var params: [String: Any] = ["space_id": id]
        if let title { params["title"] = title }
        if let about { params["about"] = about }
        if let publicName { params["public_name"] = publicName }
        // Who may find and join it is not said to be changed before the server says so; its name and description show at once.
        try await changeSpace(id, "info", at: publicName == nil ? .once : .answer, "space_edit", params) { space in
            if let title { space.title = title.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let about { space.about = about.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let publicName { space.public_name = publicName.isEmpty ? nil : publicName }
        }
    }
    /// The rules (empty takes them away); everyone accepts new ones anew.
    public func setSpaceRules(_ id: String, _ rules: String) async throws {
        let rules = rules.trimmingCharacters(in: .whitespacesAndNewlines)
        try await changeSpace(id, "rules", at: .answer, "space_edit", ["space_id": id, "rules": rules]) { $0.rules = rules.isEmpty ? nil : rules }
    }
    /// I accept the rules: I may write.
    public func acceptSpaceRules(_ id: String) async throws {
        try await changeSpace(id, "rules", at: .answer, "space_accept_rules", ["space_id": id]) { $0.rules_accepted = true }
    }
    /// What automoderation keeps out.
    public func setSpaceAutomod(_ id: String, _ automod: SpaceAutomod) async throws {
        try await changeSpace(id, "automod", at: .answer, "space_automod",
                              ["space_id": id, "words": automod.words, "links": automod.links, "invites": automod.invites, "max_mentions": automod.max_mentions]) { $0.automod = automod }
    }
    /// The log, newest first, a page before `before`.
    public func spaceAudit(_ id: String, before: String? = nil) async throws -> [SpaceAuditEntry] {
        var params: [String: Any] = ["space_id": id]
        if let before { params["before_id"] = before }
        return try await client.request("space_audit", params, as: AuditPage.self).entries
    }
    /// The roles I take myself: those anyone may take, the rest of mine kept.
    public func takeRoles(_ id: String, _ taken: Set<String>) async throws {
        guard let space = space(id) else { return }
        let free = Set(space.rolesToTake.map(\.id))
        let mine = space.my_roles.filter { !free.contains($0) } + space.rolesToTake.map(\.id).filter { taken.contains($0) }
        try await changeMemberRoles(id, selfID, from: space.my_roles, to: mine)
    }

    /// How I hear the community: `all`, `mentions`, `none`.
    public func setSpaceNotify(_ id: String, _ notify: String) async throws {
        try await changeSpace(id, "notify", "space_edit", ["space_id": id, "notify": notify]) { $0.notify = notify }
    }
    /// A photo picked becomes the community's: staged as a group's photo, then set.
    public func setSpacePhoto(_ id: String, jpeg: Data, uploadID: String = ChatIDs.messageKey()) async throws {
        if demoMedia != nil || media != nil { try await uploadOpen(.photo(id: uploadID, jpeg: jpeg), conversation: id, marked: false, shared: true) }
        else { throw ChatError.server(code: 503, message: Strings.Store.photoUploadUnavailable) }
        _ = try await client.request("space_edit", ["space_id": id, "photo_upload_id": uploadID], as: EmptyPayload.self)
        await reloadSpace(id)
    }
    public func removeSpacePhoto(_ id: String) async throws {
        try await changeSpace(id, "photo", "space_edit", ["space_id": id, "remove_photo": true]) { $0.photo = nil }
    }
    public func spaceMembers(_ id: String, query: String? = nil, cursor: String? = nil) async throws -> SpaceMembersPage {
        var params: [String: Any] = ["space_id": id]
        if let query, !query.isEmpty { params["query"] = String(query.prefix(64)) }
        if let cursor { params["cursor"] = cursor }
        return try await client.request("space_members", params, as: SpaceMembersPage.self)
    }

    // MARK: The community's structure

    /// A new channel or category (`section` nil; `kind`: `category`, `text`, `feed` or `voice`), or a change to one. A change
    /// states the whole channel — its name, topic, slow mode, limit and whether it follows its category — as the server replaces
    /// them all.
    @discardableResult
    public func saveSection(_ spaceID: String, section: SpaceSection?, kind: String?, name: String, topic: String? = nil, categoryID: String? = nil,
                            synced: Bool? = nil, slowMode: Int? = nil, userLimit: Int? = nil) async throws -> SpaceSection {
        var params: [String: Any] = ["space_id": spaceID, "name": name.trimmingCharacters(in: .whitespacesAndNewlines),
                                     "synced": synced ?? section?.synced ?? (categoryID != nil), "slow_mode": slowMode ?? section?.slow_mode ?? 0,
                                     "user_limit": userLimit ?? section?.user_limit ?? 0]
        if let section {
            params["section_id"] = section.id; params["signatures"] = section.signatures; params["comments"] = section.comments
        } else {
            if let kind { params["kind"] = kind }
            if let categoryID { params["category_id"] = categoryID }
        }
        if section?.isCategory != true, let topic = topic?.trimmingCharacters(in: .whitespacesAndNewlines) { params["topic"] = topic }
        // Following its category or not decides who sees it: that waits for the server, as a new one does.
        guard let section else {
            return try await changeSpace(spaceID, "structure", at: .answer, "section_save", params, as: SpaceSection.self, shows: nil) { space, saved in
                if !space.sections.contains(where: { $0.id == saved.id }) { space.sections.append(saved) }
            }
        }
        func set(_ space: inout Space, _ change: (inout SpaceSection) -> Void) {
            if let index = space.sections.firstIndex(where: { $0.id == section.id }) { change(&space.sections[index]) }
        }
        let named = params["name"] as? String ?? name, about = params["topic"] as? String
        return try await changeSpace(spaceID, "section:" + section.id, at: (synced ?? section.synced) == section.synced ? .once : .answer, "section_save", params,
                                     as: SpaceSection.self, shows: { space in
            set(&space) {
                $0.name = named; $0.slow_mode = slowMode ?? section.slow_mode; $0.user_limit = userLimit ?? section.user_limit
                if let about { $0.topic = about.isEmpty ? nil : about }
            }
        }) { space, saved in
            set(&space) {
                $0.name = saved.name; $0.topic = saved.topic; $0.slow_mode = saved.slow_mode; $0.user_limit = saved.user_limit
                $0.synced = saved.synced; $0.rights = saved.rights; $0.overrides = saved.overrides
            }
        }
    }
    /// A channel goes with its messages for everyone; a category's channels stay, outside any category.
    public func deleteSection(_ spaceID: String, _ sectionID: String) async throws {
        spacesState.deleting.insert(sectionID)
        defer { spacesState.deleting.remove(sectionID) }
        try await changeSpace(spaceID, "structure", at: .answer, "section_delete", ["space_id": spaceID, "section_id": sectionID]) { space in
            space.sections.removeAll { $0.id == sectionID }
            for index in space.sections.indices where space.sections[index].category_id == sectionID {
                space.sections[index].category_id = nil; space.sections[index].synced = false
            }
        }
        if selected?.id == sectionID { closeSection() }
    }
    /// Every category and channel in their new order: each channel with its category (nil: none).
    public func orderSections(_ spaceID: String, _ places: [(id: String, category: String?)]) async throws {
        let list: [[String: Any]] = places.map { place in place.category.map { ["id": place.id, "category_id": $0] } ?? ["id": place.id] }
        try await ordered(spaceID) { try await self.changeSpace(spaceID, "structure", "sections_order", ["space_id": spaceID, "places": list]) { space in
            let place = Dictionary(places.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            // One made or found meanwhile stays after those named, as the server leaves it.
            space.sections = space.sections.enumerated().sorted { a, b in
                (place[a.element.id] ?? places.count, a.offset) < (place[b.element.id] ?? places.count, b.offset)
            }.map { item -> SpaceSection in
                guard let index = place[item.element.id], !item.element.isCategory else { return item.element }
                var section = item.element
                section.category_id = places[index].category
                if section.category_id == nil { section.synced = false }
                return section
            }
        } }
    }
    /// The server takes an order only of all there is now: refused, someone has just added or deleted something, and what there
    /// is now is read before the person is told to try again.
    private func ordered(_ spaceID: String, _ work: () async throws -> Void) async throws {
        do { try await work() } catch let error as ChatError where error.code == 400 || error.code == 404 || error.code == 409 {
            await reloadSpace(spaceID)
            throw ChatError.server(code: error.code, message: Strings.Space.orderChanged, reason: error.reason)
        }
    }
    /// All of a channel's (or a category's) permissions for roles and people; a channel set apart from its category stops
    /// following it.
    public func setSectionPermissions(_ spaceID: String, _ sectionID: String, _ overrides: [SpaceOverride]) async throws {
        let list: [[String: Any]] = overrides.filter { $0.allow != 0 || $0.deny != 0 }
            .map { ["target_kind": $0.target_kind, "target_id": $0.target_id, "allow": $0.allow, "deny": $0.deny] }
        let kept = overrides.filter { $0.allow != 0 || $0.deny != 0 }
        try await changeSpace(spaceID, "structure", at: .answer, "section_permissions", ["space_id": spaceID, "section_id": sectionID, "overrides": list]) { space in
            guard let index = space.sections.firstIndex(where: { $0.id == sectionID }) else { return }
            space.sections[index].overrides = kept; space.sections[index].synced = false
        }
    }
    /// A new role (`role` nil), just above «@все», or a change to one; «@все» changes only its permissions.
    @discardableResult
    public func saveRole(_ spaceID: String, role: SpaceRole?, name: String, color: Int?, permissions: Int, hoist: Bool, mentionable: Bool,
                         selfAssignable: Bool? = nil) async throws -> SpaceRole {
        var params: [String: Any] = ["space_id": spaceID, "name": name.trimmingCharacters(in: .whitespacesAndNewlines), "permissions": permissions,
                                     "hoist": hoist, "mentionable": mentionable, "self_assignable": selfAssignable ?? role?.self_assignable ?? false]
        if let role { params["role_id"] = role.id }
        if let color { params["color"] = color }
        func set(_ space: inout Space, _ change: (inout SpaceRole) -> Void) {
            guard let role else { return }
            if role.id == spaceID { if var everyone = space.everyone { change(&everyone); space.everyone = everyone } }
            else if let index = space.roles.firstIndex(where: { $0.id == role.id }) { change(&space.roles[index]) }
        }
        let named = params["name"] as? String ?? name
        // What a role may do waits for the server; its name and look show at once.
        return try await changeSpace(spaceID, role.map { "role:" + $0.id } ?? "roles", at: role?.permissions == permissions ? .once : .answer, "role_save", params,
                                     as: SpaceRole.self, shows: { space in
            guard role?.id != spaceID else { return }
            set(&space) { $0.name = named; $0.color = color; $0.hoist = hoist; $0.mentionable = mentionable }
        }) { space, saved in
            if role != nil {
                set(&space) { let position = $0.position, count = $0.member_count; $0 = saved; $0.position = position; $0.member_count = saved.member_count ?? count }
            } else if !space.roles.contains(where: { $0.id == saved.id }) {
                // Just above «@все», under the older ones.
                for index in space.roles.indices where space.roles[index].position >= saved.position { space.roles[index].position += 1 }
                space.roles.append(saved)
            }
        }
    }
    public func deleteRole(_ spaceID: String, _ roleID: String) async throws {
        try await changeSpace(spaceID, "roles", at: .answer, "role_delete", ["space_id": spaceID, "role_id": roleID]) { space in
            space.roles.removeAll { $0.id == roleID }; space.my_roles.removeAll { $0 == roleID }
        }
    }
    /// Every role but «@все», highest first: the hierarchy.
    public func orderRoles(_ spaceID: String, _ ids: [String]) async throws {
        try await ordered(spaceID) { try await self.changeSpace(spaceID, "roles", "roles_order", ["space_id": spaceID, "role_ids": ids]) { space in
            guard Set(ids) == Set(space.roles.map(\.id)) else { return }
            space.roles = ids.enumerated().compactMap { index, id -> SpaceRole? in
                var role = space.roles.first { $0.id == id }
                role?.position = ids.count - index
                return role
            }
        } }
    }

    // MARK: Members

    /// All of a member's roles; those that change must be below my highest.
    public func setMemberRoles(_ spaceID: String, _ userID: String, _ roles: [String]) async throws {
        let mine = userID == selfID
        try await changeSpace(spaceID, "member:" + userID, at: .answer, "space_member", ["space_id": spaceID, "user_id": userID, "set_roles": true, "roles": roles]) { space in
            if mine { space.my_roles = roles }
        }
    }
    /// A member's roles as a change: `was` — those the screen opened with, `roles` — those they should be. What another organiser gave
    /// or took meanwhile stays. The whole list goes beside it for a server that knows no changes.
    public func changeMemberRoles(_ spaceID: String, _ userID: String, from was: [String], to roles: [String]) async throws {
        let added = roles.filter { !was.contains($0) }, removed = was.filter { !roles.contains($0) }
        guard !added.isEmpty || !removed.isEmpty else { return }
        let mine = userID == selfID
        try await changeSpace(spaceID, "member:" + userID, at: .answer, "space_member",
                              ["space_id": spaceID, "user_id": userID, "role_changes": true, "add_roles": added, "remove_roles": removed,
                               "set_roles": true, "roles": roles]) { space in
            if mine { space.my_roles = space.my_roles.filter { !removed.contains($0) } + added.filter { !space.my_roles.contains($0) } }
        }
        peopleChanged(spaceID)
    }
    /// A nickname in the community, empty removing it: one's own, or another's by whoever may ban them.
    public func setMemberNickname(_ spaceID: String, _ userID: String, _ nickname: String) async throws {
        if userID == selfID, let space = self.space(spaceID), !mayEditNickname(space) { throw ChatError.server(code: 403, message: Self.words(.timeout(until: space.timeout_until ?? 0))) }
        let nickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines), mine = userID == selfID
        try await changeSpace(spaceID, "nickname:" + userID, "space_member", ["space_id": spaceID, "user_id": userID, "nickname": nickname]) { space in
            if mine { space.nickname = nickname.isEmpty ? nil : nickname }
        }
    }
    /// «Добавить бота»: a bot by its username joins the community, for one who may change it.
    public func addSpaceBot(_ spaceID: String, bot: String) async throws {
        try await changeSpace(spaceID, "bot:" + bot, at: .answer, "space_add_bot", ["space_id": spaceID, "bot": bot]) { _ in }
    }
    /// A timeout of so many seconds (up to 28 days) from now, by the server's clock; 0 lifts it. The member reads and does not write.
    /// `timeout_until`, by this phone's clock, goes beside it for a server that knows no other.
    public func timeoutMember(_ spaceID: String, _ userID: String, for seconds: Int) async throws {
        let until = seconds > 0 ? Int64(Date().timeIntervalSince1970) + Int64(seconds) : 0
        _ = try await client.request("space_member", ["space_id": spaceID, "user_id": userID, "timeout_for": seconds, "timeout_until": until], as: EmptyPayload.self)
        peopleChanged(spaceID)
    }
    /// The same until a time (Unix seconds).
    public func timeoutMember(_ spaceID: String, _ userID: String, until: Int64) async throws {
        try await timeoutMember(spaceID, userID, for: until == 0 ? 0 : max(1, Int(until - Int64(Date().timeIntervalSince1970))))
    }
    /// Takes a member out; `ban` keeps them out, `until` for a time (nil: until lifted).
    public func removeSpaceMember(_ spaceID: String, _ userID: String, ban: Bool, until: Int64? = nil) async throws {
        var params: [String: Any] = ["space_id": spaceID, "user_id": userID, "ban": ban]
        if ban, let until { params["until"] = until }
        // How many are left comes with its event (`spaceChanged`).
        try await changeSpace(spaceID, "member:" + userID, at: .answer, "space_remove", params) { _ in }
    }
    public func unbanSpaceMember(_ spaceID: String, _ userID: String) async throws {
        _ = try await client.request("space_unban", ["space_id": spaceID, "user_id": userID], as: EmptyPayload.self)
    }
    /// Who was banned, newest first, for those who may lift it.
    public func spaceBanned(_ spaceID: String) async throws -> [GroupBan] {
        try await client.request("space_banned", ["space_id": spaceID], as: BannedReply.self).users ?? []
    }

    /// A channel's sound, as any chat's (`mute`): muted, only mentions of me and replies to me reach me.
    public func muteSection(_ spaceID: String, _ sectionID: String, muted: Bool) async throws {
        try await changeSpace(spaceID, "mute:" + sectionID, "mute", ["conversation_id": sectionID, "muted": muted]) { space in
            if let index = space.sections.firstIndex(where: { $0.id == sectionID }) { space.sections[index].is_muted = muted }
        }
    }
    /// The whole community's sound: on its page and in its row.
    public func muteSpace(_ spaceID: String, muted: Bool) async throws {
        let page = laySpace(spaceID) { $0.is_muted = muted }
        do {
            try await arrangeSpace(spaceID, op: "mute", ["muted": muted]) { $0.is_muted = muted }
            spaceAnswered(spaceID, page, nil)
        } catch { spaceAnswered(spaceID, page, error); throw error }
        await rereadDemoSpace(spaceID)
    }
    /// A community's row pinned among the chats, as a chat's.
    public func pinSpace(_ spaceID: String, pinned: Bool) async throws {
        try await arrangeSpace(spaceID, op: "pin", ["pinned": pinned]) { $0.is_pinned = pinned }
    }
    /// A community's row in the archive; archiving unpins, as a chat's.
    public func archiveSpace(_ spaceID: String, archived: Bool) async throws {
        try await arrangeSpace(spaceID, op: "archive", ["archived": archived]) { s in s.is_archived = archived; if archived { s.is_pinned = false } }
    }
    /// The row changes at once and goes back if the server refuses, under what was changed after it; the next list settles it.
    private func arrangeSpace(_ id: String, op: String, _ params: [String: Any], change: @escaping (inout SpaceSummary) -> Void) async throws {
        let token = UUID()
        if let row = spacesState.summaries?.first(where: { $0.id == id }) {
            spacesState.rowsGoing[id, default: ChangesGoing(row)].lay(token, change)
            laySpaceRows()
        }
        let request = inTurn(["space_row:" + id]) { [weak self] in
            guard let self else { return }
            _ = try await self.client.request(op, params.merging(["conversation_id": id]) { a, _ in a }, as: EmptyPayload.self)
        }
        let result = await request.result
        guard !ended else { try result.get(); return }
        var taken = false
        if case .success = result { taken = true }
        spacesState.rowsGoing[id]?.answered(token, taken: taken)
        laySpaceRows()
        // Whether an unanswered one was taken, the list says.
        if case .failure(let error) = result {
            if Self.uncertain(error) { refresh() }
            throw error
        }
        await sync?.syncListCoalesced()
    }
    /// The rows with my changes over them.
    private func laySpaceRows() {
        spacesState.summaries = spacesState.summaries.map { rows in Self.ordered(rows.map { spacesState.rowsGoing[$0.id]?.shown ?? $0 }) }
        spacesState.rowsGoing = spacesState.rowsGoing.filter { !$0.value.isEmpty }
        publishUnread(); notify()
    }
    /// «Не уведомлять об @все», «Не уведомлять о ролях».
    public func setSpaceSuppress(_ spaceID: String, all: Bool? = nil, roles: Bool? = nil) async throws {
        var params: [String: Any] = ["space_id": spaceID]
        if let all { params["suppress_all"] = all }
        if let roles { params["suppress_roles"] = roles }
        // Each switch in its own order: they are changed apart.
        try await changeSpace(spaceID, all == nil ? "suppress_roles" : "suppress_all", "space_edit", params) { space in
            if let all { space.suppress_all = all }
            if let roles { space.suppress_roles = roles }
        }
    }

    /// Opens a community's channel as a chat, at the place asked for with it (`openPushedSection`).
    public func openSection(_ space: Space, _ section: SpaceSection) {
        guard !section.isCategory else { return }
        let asked = spacesState.place.flatMap { $0.section == section.id && Date().timeIntervalSince($0.since) < 60 ? $0 : nil }
        open(SpaceLayout.conversation(space, section))
        guard let asked else { return }
        if let root = asked.thread { openThread(root: root) }
        else if let message = asked.message { reachTarget = nil; pendingJump = (section.id, message, 0) }
    }
    /// The newest messages kept of a channel, or of a thread over it: it opens with them while its page is on the way.
    func channelKept(_ id: String, thread: String? = nil) -> [Message] {
        demo == nil ? history.channel(ReadingMarks.scope(conversation: id, thread: thread)) : []
    }
    /// The open channel's history, or its thread's, as it stands; nothing for a chat of the list. Not a channel that my community
    /// does not show me any more.
    func keepChannel(_ rows: [Message]) {
        guard let chat = selected, chat.isSection, let spaceID = chat.space_id, space(spaceID)?.section(chat.id) != nil else { return }
        let root = threadRoot
        // A message being deleted is among the rows again (`withoutWishes`), the chat's own also while a thread is open.
        history.keepChannel(ReadingMarks.scope(conversation: chat.id, thread: root), space: spaceID,
                            rows.filter { $0.sealed == nil && ($0.thread_id == root || $0.id == root) })
    }
    /// The server takes people into voice rooms.
    public var voiceSupported: Bool { client.supports("voice_channels") }
    /// A `call` frame of a voice room: who is in it now shows on its community's page. A community not read in full waits for it.
    public func voiceChanged(_ spaceID: String, _ sectionID: String, _ voice: VoiceState?) {
        guard let space = spacesState.details[spaceID], let section = space.item(sectionID), section.call != voice else { return }
        patchSection(spaceID, sectionID) { $0.call = voice }
        // How many are in its voice rooms stands on the community's row as well.
        let people = spacesState.details[spaceID]?.sections.reduce(0) { $0 + ($1.call?.participants ?? 0) } ?? 0
        patchRow(spaceID) { $0.voice_people = people }
        bumpSpace(spaceID)
        notify()
    }

    /// «Прочитано» on a channel: its cursor goes to its last message.
    public func markSectionRead(_ spaceID: String, _ sectionID: String) {
        guard let section = spacesState.details[spaceID]?.section(sectionID), let last = section.last_id, section.unread, connected else { return }
        sectionCursor(spaceID, sectionID, last)
        Task { [weak self] in
            guard let self else { return }
            do { _ = try await self.client.request("read", ["conversation_id": sectionID, "message_id": last], as: EmptyPayload.self) }
            catch {
                self.patchSection(spaceID, sectionID) { $0.read_id = section.read_id }
                await self.reloadSpace(spaceID)
            }
            await self.sync?.syncListCoalesced()
        }
    }

    /// The shell opens this community (and channel) once it can: joined by a link, or a push of it tapped.
    public func requestOpenSpace(_ space: String, section: String? = nil) { spacesState.pendingOpen = (space, section); notify() }
    public func takeOpenSpace() -> (space: String, section: String?)? {
        defer { spacesState.pendingOpen = nil }
        return spacesState.pendingOpen
    }
    /// A community's channel tapped in a push, in a banner or among what a search found: its community opens on its page, then the
    /// channel, then `thread` over it or `message` in it.
    public func openPushedSection(space: String, section: String, thread: String? = nil, message: String? = nil) {
        guard ChatIDs.isDigits(space), ChatIDs.isDigits(section) else { return }
        spacesState.place = nil
        let thread = thread.flatMap { ChatIDs.isDigits($0) ? $0 : nil }, message = message.flatMap { ChatIDs.isDigits($0) ? $0 : nil }
        // On screen already: only the place in it.
        if active, let open = selected, open.id == section, thread != nil || message != nil {
            if let thread { if threadRoot != thread { openThread(root: thread) } }
            else if let message {
                if threadRoot != nil { closeThread() }
                jump(to: message)
            }
            return
        }
        if thread != nil || message != nil { spacesState.place = (section, thread, message, Date()) }
        requestOpenSpace(space, section: section)
    }
    /// A chat this app can open by its id: one of the list, or a channel of a community read here.
    public func knowsChat(_ id: String) -> Bool { conversations.contains { $0.id == id } || sectionHome(id) != nil }
    /// What the search of all chats found: its chat, or its community's channel, at that message.
    public func openFound(_ hit: ChatListHit) {
        if let space = hit.space_id { openPushedSection(space: space, section: hit.conversation_id, message: hit.id) }
        else { openMessage(hit.id, in: hit.conversation_id) }
    }

    // MARK: Everything read

    public var spaceReadSupported: Bool { client.supports("space_read") }
    /// Something in the community waits to be read: a channel, or a mention of me.
    public func spaceHasUnread(_ id: String) -> Bool {
        if let row = spacesState.summaries?.first(where: { $0.id == id }), row.unread || row.unread_mentions > 0 { return true }
        return spacesState.details[id]?.sections.contains { $0.unread || $0.unread_mentions > 0 } ?? false
    }
    /// «Прочитано» on the whole community: every channel I see, voice rooms' chats and the threads I follow.
    public func markSpaceRead(_ id: String) {
        guard spaceReadSupported else { return }
        guard connected else { setError(Strings.Store.waitConnection); return }
        for section in spacesState.details[id]?.sections ?? [] where !section.isCategory {
            hear(section.id)
            patchSection(id, section.id) { section in
                section.read_id = Self.maxID(section.read_id, section.last_id); section.unread_count = 0; section.unread_mentions = 0
            }
        }
        patchRow(id) { $0.unread = false; $0.unread_mentions = 0 }
        bumpSpace(id); notify()
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.client.request("space_read", ["space_id": id], as: EmptyPayload.self)
                self.onRead?(Set((self.spacesState.details[id]?.sections ?? []).filter { !$0.isCategory }.map { $0.id + "/*" }))
            } catch {
                guard !self.ended else { return }
                self.setError((error as? ChatError)?.message ?? Strings.Store.actionFailed)
                // My cursors were moved here only: what the server has is taken as it is.
                for section in self.spacesState.details[id]?.sections ?? [] { self.patchSection(id, section.id) { $0.read_id = nil } }
            }
            await self.reloadSpace(id)
            await self.sync?.syncListCoalesced()
        }
    }

    // MARK: Reports

    /// The server takes reports on communities and their members.
    public var spaceReportsSupported: Bool { reportsSupported && client.supports("report_spaces") }

    // MARK: Inside the store

    /// `asked`: what had been heard (`SpacesState.heard`) when this was asked for; nil: nothing can have come since.
    func keepSpace(_ given: Space, asked: Int? = nil) {
        // Read before I deleted or left it: not mine any more.
        guard !spacesState.isForgotten(given.id) else { return }
        spacesState.kept.remove(given.id)
        spacesState.read = [given.id] + spacesState.read.filter { $0 != given.id }
        let before = spacesState.details[given.id], space = withNews(given, over: before, asked: asked)
        history.forgetChannels { $0.space == space.id && space.section($0.conversation) == nil }
        spacesState.timeoutEnds.removeValue(forKey: space.id)?.cancel()
        if let until = space.timeout_until {
            let wait = until + 1 - Date().timeIntervalSince1970
            if wait > 0 {
                let id = space.id
                spacesState.timeoutEnds[id] = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    guard !Task.isCancelled else { return }
                    await self?.reloadSpace(id)
                }
            }
        }
        spacesState.going[space.id]?.read(space)
        showSpace(spacesState.going[space.id]?.shown ?? space)
        // Read on another device meanwhile: their notifications go.
        let read = space.sections.filter { !$0.isCategory && !$0.isVoice && !$0.unread && before?.section($0.id)?.unread != false }
        // So does the word of waiting requests, once there are none.
        let decided = (space.pending_requests ?? 0) == 0 && before.map { ($0.pending_requests ?? 0) > 0 } != false
        if !read.isEmpty || decided { onRead?(Set(read.map(\.id) + (decided ? [space.id] : []))) }
    }

    /// An answer of the server with what came while it was on its way: a message newer than its last one stays on its channel's
    /// row, and my cursor never goes back.
    private func withNews(_ given: Space, over known: Space?, asked: Int?) -> Space {
        guard let known else { return given }
        var space = given
        for index in space.sections.indices {
            guard let mine = known.section(space.sections[index].id) else { continue }
            var section = space.sections[index]
            let newer = asked.map { (spacesState.heardAt[section.id] ?? 0) > $0 } == true && Self.isLater(mine.last_id, than: section.last_id)
            let further = Self.isLater(mine.read_id, than: section.read_id)
            guard newer || further else { continue }
            if newer {
                section.last_id = mine.last_id; section.last_text = mine.last_text; section.last_at = mine.last_at
                section.last_sender_id = mine.last_sender_id; section.last_sender_name = mine.last_sender_name
            }
            if further { section.read_id = mine.read_id }
            if section.last_id == mine.last_id {
                section.unread_count = mine.unread_count; section.unread_mentions = mine.unread_mentions; section.uncounted = mine.uncounted
            }
            // Which of the two counts is right, the next read says.
            if newer || section.last_id != mine.last_id { spacesState.news.insert(space.id) }
            space.sections[index] = section
        }
        return space
    }
    private static func isLater(_ a: String?, than b: String?) -> Bool {
        guard let a else { return false }
        return b.map { ChatIDs.before($0, a) } ?? true
    }
    private func hear(_ sectionID: String) { spacesState.heard += 1; spacesState.heardAt[sectionID] = spacesState.heard }
    /// The community of a channel, among those read.
    private func sectionHome(_ sectionID: String) -> String? { spacesState.details.values.first { $0.section(sectionID) != nil }?.id }

    /// The open channel closes whole, with its thread, search and info: `back()` takes one step at a time.
    private func closeSection() {
        guard let id = selected?.id else { return }
        while selected?.id == id, back() {}
    }

    private func showSpace(_ space: Space) {
        spacesState.details[space.id] = space
        bumpSpace(space.id)
        // The open channel follows its community: rights, sound, a timeout.
        if let open = selected, open.isSection, open.space_id == space.id {
            guard let section = space.section(open.id) else {
                // Deleted, or closed to me: nothing of it loads any more.
                closeSection()
                if !spacesState.deleting.contains(open.id) {
                    let text = Strings.Store.chatGone(open.name)
                    spacesState.sectionGone = (space.id, text)
                    setError(text)
                }
                notify()
                return
            }
            var updated = SpaceLayout.conversation(space, section)
            updated.unread = open.unread
            updated.last_id = Self.maxID(open.last_id, section.last_id); updated.read_id = Self.maxID(open.read_id, section.read_id)
            chosen = slowed(updated)
        }
        notify()
    }

    // MARK: My changes

    /// When a change shows: at once, or once the server has taken it — what decides who may see, join or write there.
    enum SpaceShows { case once, answer }

    /// A change of a community, sent once those made earlier under `key` are answered. A refusal takes only this change off
    /// what is shown. The community is not read again: what the server works out itself comes with the change's event, for
    /// the open page to read (`awaitsReading`).
    @discardableResult
    private func changeSpace<Reply: Decodable>(_ id: String, _ key: String, at shows: SpaceShows, _ op: String, _ params: [String: Any], as type: Reply.Type,
                                               shows lay: ((inout Space) -> Void)?, taken: @escaping (inout Space, Reply) -> Void) async throws -> Reply {
        let token = UUID()
        if shows == .once, let lay { laySpace(id, token, lay) }
        var answer: Reply?
        let request = inTurn(["space:" + key + ":" + id]) { [weak self] in
            guard let self else { return }
            answer = try await self.client.request(op, params, as: type)
        }
        if case .failure(let error) = await request.result { spaceAnswered(id, token, error); throw error }
        guard let reply = answer else { throw CancellationError() }
        spaceAnswered(id, token, nil) { taken(&$0, reply) }
        await rereadDemoSpace(id)
        return reply
    }
    func changeSpace(_ id: String, _ key: String, at shows: SpaceShows = .once, _ op: String, _ params: [String: Any],
                     _ change: @escaping (inout Space) -> Void) async throws {
        try await changeSpace(id, key, at: shows, op, params, as: EmptyPayload.self, shows: change) { space, _ in change(&space) }
    }
    @discardableResult
    private func laySpace(_ id: String, _ token: UUID = UUID(), _ change: @escaping (inout Space) -> Void) -> UUID {
        guard let space = spacesState.details[id] else { return token }
        spacesState.going[id, default: ChangesGoing(space)].lay(token, change)
        if let shown = spacesState.going[id]?.shown { showSpace(shown) }
        return token
    }
    /// The server took the change (`taken` says what it has now) or did not.
    private func spaceAnswered(_ id: String, _ token: UUID, _ error: Error?, _ taken: ((inout Space) -> Void)? = nil) {
        guard !ended, let space = spacesState.details[id] else { return }
        var going = spacesState.going[id] ?? ChangesGoing(space)
        going.answered(token, taken: error == nil)
        if error == nil, let taken { var confirmed = going.confirmed; taken(&confirmed); going.read(confirmed) }
        spacesState.going[id] = going.isEmpty ? nil : going
        spacesState.answered[id, default: 0] += 1
        showSpace(going.shown)
        // Whether it was taken is not known: what the server has is read, the change is not sent again.
        if let error, Self.uncertain(error) { Task { [weak self] in await self?.reloadSpace(id) } }
    }
    /// The demonstration sends no events of my own changes.
    private func rereadDemoSpace(_ id: String) async { if demo != nil { await reloadSpace(id) } }

    /// One channel's news — a message, a cursor, a call: under my changes on their way as well.
    private func patchSection(_ spaceID: String, _ sectionID: String, _ change: (inout SpaceSection) -> Void) {
        func patched(_ space: Space) -> Space {
            var space = space
            if let index = space.sections.firstIndex(where: { $0.id == sectionID }) { change(&space.sections[index]) }
            return space
        }
        if let going = spacesState.going[spaceID] { spacesState.going[spaceID]?.read(patched(going.confirmed)) }
        if let space = spacesState.details[spaceID] { spacesState.details[spaceID] = patched(space) }
    }
    /// The same of the community's row in the list, the tab's badge with it.
    private func patchRow(_ spaceID: String, _ change: (inout SpaceSummary) -> Void) {
        func patched(_ row: SpaceSummary) -> SpaceSummary { var row = row; change(&row); return row }
        if let going = spacesState.rowsGoing[spaceID] { spacesState.rowsGoing[spaceID]?.read(patched(going.confirmed)) }
        spacesState.summaries = spacesState.summaries.map { rows in Self.ordered(rows.map { $0.id == spaceID ? patched($0) : $0 }) }
        publishUnread()
    }

    /// Reads the community again after a change of mine; a failure leaves what is shown.
    func reloadSpace(_ id: String) async {
        do { try await loadSpace(id) } catch { bumpSpace(id); notify() }
    }

    private func forgetSpace(_ id: String) {
        spacesState.forgotten[id] = Date()
        spacesState.details[id] = nil; spacesState.going[id] = nil; spacesState.rowsGoing[id] = nil
        spacesState.read.removeAll { $0 == id }; spacesState.kept.remove(id)
        history.forgetChannels { $0.space == id }
        spacesState.summaries = spacesState.summaries?.filter { $0.id != id }
        bumpSpace(id)
        if let open = selected, open.isSection, open.space_id == id { closeSection() }
        notify()
    }

    private func bumpSpace(_ id: String) { spacesState.revisions[id, default: 0] += 1 }
    private func peopleChanged(_ id: String) { spacesState.peopleRevisions[id, default: 0] += 1; notify() }

    // MARK: Without a connection

    /// The communities as they were last read, for their pages to open before the server answers; those I am still in.
    func showKept(_ spaces: [Space]) {
        guard let mine = spacesState.summaries.map({ Set($0.map(\.id)) }) else { return }
        for space in spaces where mine.contains(space.id) && spacesState.details[space.id] == nil && !spacesState.isForgotten(space.id) {
            spacesState.details[space.id] = space
            spacesState.kept.insert(space.id); spacesState.read.append(space.id)
            bumpSpace(space.id)
        }
        spacesState.written = spacesState.revisions
    }
    /// The last communities read go to the disk as the server has them: a change of mine not answered for yet is not among them.
    func saveSpaces() {
        guard spacesState.written != spacesState.revisions else { return }
        spacesState.written = spacesState.revisions
        history.communities.save(spacesState.read.prefix(KeptSpaces.maxSpaces).compactMap { spacesState.going[$0]?.confirmed ?? spacesState.details[$0] })
    }

    static func maxID(_ a: String?, _ b: String?) -> String? {
        guard let a else { return b }
        guard let b else { return a }
        return ChatIDs.before(a, b) ? b : a
    }

    /// My cursor in a channel moved, here or on another device: its bold name and the community's dot follow before the server's list.
    private func sectionCursor(_ spaceID: String, _ sectionID: String, _ readID: String) {
        guard let section = spacesState.details[spaceID]?.section(sectionID) else { return }
        // This device's own mark told back.
        if let last = section.last_id, ChatIDs.before(readID, last), !Self.isLater(readID, than: section.read_id) { return }
        let left = unreadLeft(section, after: readID)
        hear(sectionID)
        patchSection(spaceID, sectionID) { section in
            section.read_id = Self.maxID(section.read_id, readID)
            guard let left else { return }
            section.unread_count = left; section.unread_mentions = min(section.unread_mentions, left)
        }
        // Read part of the way: how much is left there, the server knows.
        if left != 0 { spacesState.news.insert(spaceID) } else { onRead?([sectionID]) }
        bumpSpace(spaceID)
        notify()
    }
    /// How many of others' messages stay unread in a channel read up to `cursor`; nil when what is loaded does not say.
    private func unreadLeft(_ section: SpaceSection, after cursor: String) -> Int? {
        guard let last = section.last_id, ChatIDs.before(cursor, last) else { return 0 }
        let rows = (window?.attached ?? messages).filter { $0.conversation_id == section.id }
        guard selected?.id == section.id, threadRoot == nil, let first = rows.first?.id, let newest = rows.last?.id,
              !ChatIDs.before(cursor, first), !ChatIDs.before(newest, last) else { return nil }
        return rows.filter { $0.sender_id != selfID && ChatIDs.before(cursor, $0.id) }.count
    }

    /// A new message of a channel I see: its row on the community's page and the community's own say it at once, as a group's
    /// row does. `seen`: it came onto the screen, nothing to count.
    private func sectionNews(_ spaceID: String, _ message: Message, seen: Bool) {
        guard let place = spacesState.details[spaceID]?.section(message.conversation_id), !Self.isLater(place.last_id, than: message.id) else { return }
        let mine = message.sender_id == selfID, new = place.last_id != message.id
        let mention = new && !mine && !seen && message.mentions?.contains { $0.user_id == selfID } == true
        // A hint that came first took my own message for another's.
        let miscounted = mine && !new && spacesState.hinted.removeValue(forKey: place.id) == message.id
        hear(place.id)
        patchSection(spaceID, place.id) { section in
            Self.counts(&section)
            if new, !mine, !seen, !section.isVoice, !section.uncounted { section.unread_count += 1 }
            if miscounted { section.unread_count = max(0, section.unread_count - 1) }
            if mention { section.unread_mentions += 1 }
            section.last_id = message.id
            // A pin says nothing in the row, as in the server's.
            guard message.service == nil else { return }
            section.last_text = listPreview(message); section.last_at = message.created_at
            section.last_sender_id = message.sender_id; section.last_sender_name = message.sender_name
        }
        patchRow(spaceID) { row in
            if mention { row.unread_mentions += 1 }
            guard !place.isVoice else { return }
            if new, !mine, !seen, !place.is_muted, !row.is_muted { row.unread = true }
            guard message.service == nil, (row.last_at ?? 0) <= message.created_at else { return }
            row.last_text = listPreview(message); row.last_at = message.created_at; row.last_section = place.name
            row.last_sender_id = message.sender_id; row.last_sender_name = message.sender_name
        }
        bumpSpace(spaceID)
        notify()
    }
    /// A channel of a server that does not count, read to its end, is counted from here.
    private static func counts(_ section: inout SpaceSection) { if section.uncounted, !section.unread { section.uncounted = false } }
    /// The server took my messages after I left the channel I wrote them in.
    func sectionSent(_ sent: [Message]) {
        for message in sent where message.thread_id == nil {
            if let spaceID = sectionHome(message.conversation_id) { sectionNews(spaceID, message, seen: true) }
        }
    }
    /// The last thing I wrote in a channel that has not gone yet: its row says it meanwhile.
    public func sectionWaiting(_ section: SpaceSection) -> PendingMessage? {
        // One waiting for the network since before the row's message stands behind it.
        pending.last { $0.conversation == section.id && $0.thread_id == nil
            && ($0.status == .sending || $0.status == .uncertain && ($0.queued_at ?? 0) / 1000 >= (section.last_at ?? 0)) }
    }
    /// A new connection: what was written, read and said while the one before was away came as no event.
    func spacesReconnected() { spacesState.news.formUnion(spacesState.details.keys) }

    /// The communities of a list: their rows; a community I left or lost closes, and one whose log moved is read again by its
    /// page. One just created or joined may be missing from a list read before it: only a listed community can be gone.
    func applySpaces(_ items: [SpaceSummary]?) {
        // Binary frames read an absent list as empty: only a server with communities has them.
        guard let items, client.supports("channels") else { return }
        let known = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        history.forgetChannels { known[$0.space] == nil }
        let listed = Set(spacesState.summaries?.map(\.id) ?? [])
        let shown = Dictionary((spacesState.summaries ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in Array(spacesState.details.keys) {
            if let summary = known[id] {
                if summary.pts != spacesState.details[id]?.pts || summary.pending_requests.map({ $0 != spacesState.details[id]?.pending_requests ?? 0 }) == true {
                    spacesState.stale.insert(id); bumpSpace(id); peopleChanged(id)
                }
                // Messages do not move the community's log: a row that says otherwise than before is news of its channels.
                else if let row = shown[id], (row.unread, row.unread_mentions) != (summary.unread, summary.unread_mentions) || row.last_at != summary.last_at {
                    spacesState.news.insert(id); bumpSpace(id)
                }
            } else if listed.contains(id) {
                lostSpace(id)
            }
        }
        // What was changed here and is still on its way stays changed, whatever list comes.
        for row in items { spacesState.rowsGoing[row.id]?.read(row) }
        spacesState.summaries = Self.ordered(items.filter { !spacesState.isForgotten($0.id) }.map { spacesState.rowsGoing[$0.id]?.shown ?? $0 })
        publishUnread()
    }
    /// As the chats stand: pinned first, then by the last activity.
    static func ordered(_ items: [SpaceSummary]) -> [SpaceSummary] {
        items.sorted { a, b in a.is_pinned != b.is_pinned ? a.is_pinned : (a.last_at ?? 0) > (b.last_at ?? 0) }
    }

    /// I am no longer in the community: removed, banned, or it was deleted. Its open channel closes, as a group's chat does.
    private func lostSpace(_ id: String) {
        let title = spacesState.details[id]?.title
        spacesState.details[id] = nil; spacesState.going[id] = nil; spacesState.rowsGoing[id] = nil
        spacesState.read.removeAll { $0 == id }; spacesState.kept.remove(id)
        bumpSpace(id)
        if let open = selected, open.isSection, open.space_id == id {
            closeSection()
            if let title { setError(Strings.Store.leftCommunity(title)) }
        }
    }

    /// An event of communities. A hint — a new message in a channel this socket does not show — bolds the channel and the
    /// community at once and reads the list for the row's last message; true: nothing more to do. A change of a community
    /// itself marks it for its page and goes on as any change.
    func spaceChanged(_ change: ChatChange) -> Bool {
        let id = change.conversation_id
        if change.event == "space" {
            guard let spaceID = change.space_id else { return true }
            if change.mention, let id, let message = change.message_id { announceMention(space: spaceID, section: id, message: message, thread: change.thread_id) }
            // Of the community itself (a request to join, an edit in a channel nobody has open), or of a thread, whose messages the
            // channel does not count: it is only read again.
            guard id != nil, change.thread_id == nil else {
                if id == nil { spacesState.stale.insert(spaceID); peopleChanged(spaceID) } else { spacesState.news.insert(spaceID) }
                bumpSpace(spaceID); notify()
                if let sync { Task { await sync.syncListCoalesced() } }
                return true
            }
            let place = id.flatMap { spacesState.details[spaceID]?.section($0) }
            // One shown already (my own, sent from the channel just left) is no news.
            let new = place.map { place in change.message_id.map { Self.isLater($0, than: place.last_id) } ?? true } ?? true
            if let place, new {
                hear(place.id)
                if !place.isVoice, let message = change.message_id { spacesState.hinted[place.id] = message }
                patchSection(spaceID, place.id) { section in
                    Self.counts(&section)
                    // It counts as one more, until the page is read again.
                    if change.message_id != nil, !section.isVoice, !section.uncounted { section.unread_count += 1 }
                    section.last_id = Self.maxID(section.last_id, change.message_id)
                    if change.mention { section.unread_mentions += 1 }
                }
            }
            if place != nil { spacesState.news.insert(spaceID) }
            // A voice room's chat marks nothing unread, as on the page.
            let heard = place.map { !$0.is_muted && !$0.isVoice } ?? true
            if new {
                patchRow(spaceID) { row in
                    row.unread = row.unread || (heard && !row.is_muted)
                    if change.mention { row.unread_mentions += 1 }
                }
            }
            bumpSpace(spaceID)
            notify()
            // Of the channel on screen it stands for a message that did not come whole.
            if let id, id == selected?.id, threadRoot == nil, let message = change.message_id,
               (window?.attached ?? messages).last.map({ ChatIDs.before($0.id, message) }) ?? true { sectionPassedBy() }
            if let sync { Task { await sync.syncListCoalesced() } }
            return true
        }
        if let id, spacesState.details[id] != nil { spacesState.stale.insert(id); bumpSpace(id); peopleChanged(id) }
        else if let id, let spaceID = sectionHome(id) { sectionChanged(spaceID, id, change) }
        return false
    }
    /// An event of a channel itself, on screen or not: my cursor moved on another device, its last message was edited, one was deleted.
    private func sectionChanged(_ spaceID: String, _ sectionID: String, _ change: ChatChange) {
        switch change.event {
        case "read":
            if change.reader_id == selfID, let cursor = change.read_id { sectionCursor(spaceID, sectionID, cursor) }
        case "deleted", "edited":
            let last = spacesState.details[spaceID]?.section(sectionID)?.last_id
            guard change.event == "deleted" || change.message_id == last else { return }
            // An answer without it is right: it is not put back over it.
            spacesState.heardAt[sectionID] = nil
            spacesState.news.insert(spaceID); bumpSpace(spaceID); notify()
        case "conversation_preference", "pts":
            spacesState.news.insert(spaceID); bumpSpace(spaceID); notify()
        default: break
        }
    }

    /// A new message of a channel, which is no row of the list: its community's page and row take it. False: not the open
    /// channel's, the list and page decide.
    func sectionReceived(_ message: Message, open: Bool, readable: Bool) -> Bool {
        guard let chat = selected, chat.isSection, chat.id == message.conversation_id else {
            if let spaceID = sectionHome(message.conversation_id) { sectionNews(spaceID, message, seen: false) }
            return false
        }
        let mine = message.sender_id == selfID
        var updated = chat
        updated.last_id = Self.maxID(chat.last_id, message.id); updated.last_at = message.created_at
        if !mine, !(open && readable) {
            updated.unread += 1
            // As of a group: the «@» button has where to go at once.
            if message.mentions?.contains(where: { $0.user_id == selfID }) == true, !mentionQueue.contains(message.id) {
                updated.unread_mentions = (updated.unread_mentions ?? 0) + 1
                if open, threadRoot == nil { mentionQueue.append(message.id) }
            }
        }
        chosen = updated
        if let spaceID = chat.space_id { sectionNews(spaceID, message, seen: open && readable) }
        return true
    }

    /// My cursor in the open channel moved: its community's page and row follow.
    func sectionMarkedRead(_ conversation: String, _ message: String) {
        guard let chat = selected, chat.isSection, chat.id == conversation else { return }
        var updated = chat
        // Read part of the way, the rest is still unread, and so are the mentions in it.
        updated.unread = min(chat.unread, unread(after: message, in: conversation))
        mentionQueue.removeAll { !ChatIDs.before(message, $0) }
        updated.unread_mentions = min(chat.unread_mentions ?? 0, mentionQueue.count)
        updated.read_id = Self.maxID(chat.read_id, message)
        chosen = updated
        guard let spaceID = chat.space_id else { return }
        sectionCursor(spaceID, conversation, message)
        if let sync { Task { await sync.syncListCoalesced() } }
    }

    /// The open channel's history arrived: its newest message is the one the screen waits for, and what came after my cursor is
    /// the unread count it opens at. One that does not reach back to the cursor yet leaves the server's count, by which the
    /// older pages, or the one around the first unread message, are asked for.
    func sectionHistory(opening: Bool) {
        guard let chat = selected, chat.isSection else { return }
        let loaded = messages.filter { $0.conversation_id == chat.id }
        guard let newest = loaded.last?.id else { return }
        // A thread's messages are not the channel's.
        if threadRoot == nil {
            var updated = chat
            updated.last_id = Self.maxID(chat.last_id, newest)
            chosen = updated
        }
        if opening {
            // As the channel or its thread was opened: what is kept of it may have been read since, before its page came.
            let cursor = openedReadMark
            let came = loaded.filter { m in m.sender_id != selfID && (cursor.map { ChatIDs.before($0, m.id) } ?? true) }.count
            let reaches = cursor.map { mark in !ChatIDs.before(mark, loaded[0].id) } ?? false
            openedUnreadCount = openedUnreadCount == 0 ? 0 : reaches ? came : max(openedUnreadCount, came)
        }
    }

    /// Tells the server which channel this socket shows, and that the one before is no longer shown.
    func watchSection(_ id: String?) {
        let before = spacesState.watched
        guard before != id else { return }
        spacesState.watched = id
        guard connected, client.supports("channels") else { return }
        if let id { sayWatched(id) }
        guard let before else { return }
        spacesState.unwatching[before] = Task { [weak self] in
            _ = try? await self?.client.request("section_watch", ["conversation_id": before, "watching": false], as: EmptyPayload.self)
            self?.spacesState.unwatching[before] = nil
        }
    }

    /// Said before the channel's page is asked for, it leaves nothing between the two. Said later — after a refusal, or once the
    /// server has answered that the same channel was left — the page may lack what came before it: it is read again.
    private func sayWatched(_ id: String) {
        let telling = UUID(), left = spacesState.unwatching[id]
        spacesState.watching = telling
        Task { [weak self] in
            if let left { await left.value }
            var late = left != nil
            for pause in [0, 1, 3, 9] as [UInt64] {
                if pause > 0 { try? await Task.sleep(nanoseconds: pause * 1_000_000_000) }
                guard let self, !self.ended, self.connected, self.spacesState.watched == id, self.spacesState.watching == telling else { return }
                do {
                    _ = try await self.client.request("section_watch", ["conversation_id": id, "watching": true], as: EmptyPayload.self)
                    if late, self.spacesState.watched == id { self.sectionPassedBy() }
                    return
                } catch { late = true }
            }
        }
    }
    /// News of the open channel may have passed this socket by: its newest page and its pins are read again.
    private func sectionPassedBy() {
        pinsSignature = ""
        if let sync { Task { await sync.passedBy() } }
    }

    /// A new connection knows nothing of what the one before showed.
    func rewatchSection() {
        spacesState.unwatching = [:]
        guard let id = spacesState.watched, client.supports("channels") else { return }
        sayWatched(id)
    }

    /// Members whose name matches what follows «@» in a community's channel, for the suggestions.
    func sectionMentions(_ chat: Conversation, query: String) async throws -> [ChatGroupMember] {
        guard let spaceID = chat.space_id else { return [] }
        return try await spaceMembers(spaceID, query: query).members.map {
            ChatGroupMember(id: $0.id, name: $0.name, mobile_account_id: $0.mobile_account_id, role: $0.role, admin_rights: 0, appointed_by_me: false, username: $0.username)
        }
    }
}
