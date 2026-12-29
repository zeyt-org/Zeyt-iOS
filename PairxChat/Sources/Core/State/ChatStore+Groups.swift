import Foundation

/// A group's details for the reader.
public struct GroupInfo: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var about: String
    public var member_count: Int
    public var role: String
    public var rights: Int
    public var member_rights: Int
    public var history_visible: Bool
    /// Members online whose presence the reader may see; absent when the reader hides their own.
    public var online: Int?
    /// The group's photo, by the id it is cached under.
    public var photo: String?
    /// The reader's own restriction and when it ends (Unix seconds; absent for good).
    public var restricted: Bool?
    public var restricted_until: Double?
    /// When the replacement of a protected group's owner may take effect (Unix seconds); absent while there is none.
    public var owner_change_at: Double?
}

/// Someone removed with a ban; `until` (Unix seconds) ends a ban for a time.
public struct GroupBan: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var mobile_account_id: String?
    public var until: Double?
}

/// A member restricted now: what they keep of what the group allows, and until when (absent: for good).
public struct GroupRestriction: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var mobile_account_id: String?
    public var rights: Int
    public var until: Double?
}

/// Someone who has read my message in a group.
public struct GroupReader: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var mobile_account_id: String?
}

private struct GroupReaders: Decodable { let readers: [GroupReader] }
private struct GroupUsers: Decodable { let users: [Person] }
private struct GroupBans: Decodable { let users: [GroupBan] }
private struct GroupRestrictions: Decodable { let users: [GroupRestriction] }
private struct GroupMentions: Decodable { let message_ids: [String] }

public struct ChatGroupMember: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var mobile_account_id: String?
    public var role: String
    public var admin_rights: Int
    public var appointed_by_me: Bool
    public var username: String?
    /// For moderators only: the rights taken from this member and when that ends (Unix seconds; absent for good).
    public var restricted_rights: Int?
    public var restricted_until: Double?
    public var isRestricted: Bool { (restricted_rights ?? 0) != 0 }
    /// A bot, and whether it gets every message here: its own setting or its admin role.
    public var is_bot: Bool?
    public var reads_all: Bool?
    public var isBot: Bool { is_bot == true }
    /// The member's own Zeyt display name when visible (never a private personal name); used for `@` mention insertion.
    public var public_name: String?
}

public struct GroupMembersPage: Codable, Equatable, Sendable {
    public var members: [ChatGroupMember]
    public var next_cursor: String?
    public var count: Int
}

struct GroupCreated: Decodable { let conversation: Conversation; let refused: [String] }
private struct GroupAdded: Decodable { let added: [String]; let refused: [String] }

/// Group chats: managing a group. Its messages go through the same operations as a personal dialog's.
/// Every change refreshes the list; the server checks every right.
extension ChatStore {
    public var groupsSupported: Bool { connected && client.supports("groups") }

    /// Creates the group and opens it. Returns the people who could not be added (their privacy, a block).
    /// The request is kept on the device first: when its answer is lost, it goes again under the same ID, by itself or with the
    /// person's next try, and makes no second group.
    @discardableResult public func createGroup(title: String, members: [String], requestID: String? = nil) async throws -> [String] {
        let key = requestID ?? protectedChats.creating.first { $0.value.title == title && $0.value.chosen == members }?.key ?? ChatIDs.messageKey()
        // Without a connection the request does not leave at all.
        if demo == nil, connected { expectGroup(key, title: title, members: members) }
        let created: GroupCreated
        do { created = try await askForGroup(key, title: title, members: members) } catch {
            groupUnanswered(key, error)
            throw error
        }
        // Protected at once when everyone in it can be. Before the chat opens: what
        // is written there waits from its first word.
        groupMade(created, by: key)
        refresh()
        open(created.conversation)
        // Nothing was written there yet: it is ready at once, and the line of its making comes with the first page.
        if selected?.id == created.conversation.id, messages.isEmpty { loading = false; notify() }
        return created.refused
    }
    public func groupInfo(_ id: String) async throws -> GroupInfo {
        var info = try await client.request("group_info", ["conversation_id": id], as: GroupInfo.self)
        groupOnline[id] = info.online
        // A protected group's name and description are sealed: the server has none.
        if let chat = known(id), chat.isGroup, chat.isProtected {
            let profile = await sealedProfile(chat)
            info.title = profile?.title ?? Strings.Group.protectedName
            info.about = profile?.about ?? ""
            // The photo by the object it is in: the group's photo address opens it (ChatSession.groupPhotoURL).
            info.photo = profile?.photo?.object
        }
        return info
    }
    /// A protected group chat's people as its MLS roster has them: whom «Совместная работа»
    /// gives access to a file and whose leaving a folder's managers are told of — never
    /// the server's list, which could name someone the group does not have. Nil for any other chat; empty while this
    /// device is not in the group yet.
    public func protectedGroupAccounts(_ id: String) async -> [String]? {
        guard let chat = known(id), chat.isGroup, chat.isProtected else { return nil }
        guard let chats = sealedChats, let group = chat.generations?.last.flatMap({ Data(base64Encoded: $0.group_id) }),
              let roster = await chats.roster(of: group) else { return [] }
        return roster.accounts.map(\.accountId)
    }

    /// One member, for the profile opened from a message.
    public func groupMember(_ id: String, user: String) async throws -> ChatGroupMember? {
        peopleOnly(try await client.request("group_members", ["conversation_id": id, "user_id": user], as: GroupMembersPage.self), in: id).members.first
    }
    /// Removed with a ban, for those who may ban.
    public func bannedMembers(_ id: String) async throws -> [GroupBan] {
        try await client.request("group_banned", ["conversation_id": id], as: GroupBans.self).users
    }
    /// Members restricted now (exceptions in «Разрешения»), for those who may ban.
    public func restrictedMembers(_ id: String) async throws -> [GroupRestriction] {
        try await client.request("group_restricted", ["conversation_id": id], as: GroupRestrictions.self).users
    }
    /// Takes rights from an ordinary member: `keep` is what they keep of what the group allows; `until` ends it
    /// (nil: for good). Keeping everything lifts the restriction.
    public func restrictMember(_ id: String, user: String, keep: Int, until: Date?) async throws {
        _ = try await client.request("restrict_member", ["conversation_id": id, "user_id": user, "rights": keep,
                                                         "until": until.map { Int64($0.timeIntervalSince1970) } ?? 0], as: EmptyPayload.self)
        refresh()
    }
    public func unban(_ id: String, user: String) async throws {
        _ = try await client.request("group_unban", ["conversation_id": id, "user_id": user], as: EmptyPayload.self)
    }
    /// Friends who use the chat: offered first when a group is started.
    public func contacts() async throws -> [Person] {
        let users = try await client.request("contacts", [:], as: GroupUsers.self).users
        memory.keep(users, "contacts")
        return users
    }
    /// The same as last answered, for a screen to open with.
    public var knownContacts: [Person] { memory.recall("contacts") ?? [] }
    /// Who of the group has read my message (groups of up to 100).
    public func readers(_ messageID: String) async throws -> [GroupReader] {
        // The menu, the touch before it and the sheet after it ask about the same message at almost the same time.
        try await memory.ask("readers:" + messageID) { [client] in
            try await client.request("readers", ["message_id": messageID], as: GroupReaders.self).readers
        }
    }
    /// Who had read it when last asked: shown at once while `readers` asks again.
    public func knownReaders(_ messageID: String) -> [GroupReader]? { memory.recall("readers:" + messageID) }
    /// The open group's details the conversation shows: how many are online, and where my unread mentions are.
    func loadGroupDetails() {
        // A community's channel has only the mentions here, and a thread over it none of its own.
        guard let selected, selected.isShared, threadRoot == nil, connected else { return }
        let id = selected.id, run = groupDetailsRun &+ 1
        groupDetailsRun = run
        Task { [weak self] in
            guard let self else { return }
            if selected.isGroup { _ = try? await self.groupInfo(id) }
            let mentions = (selected.unread_mentions ?? 0) > 0
                ? (try? await self.client.request("group_mentions", ["conversation_id": id], as: GroupMentions.self))?.message_ids ?? [] : []
            guard run == self.groupDetailsRun, self.selected?.id == id, self.threadRoot == nil else { return }
            self.mentionQueue = mentions
            self.notify()
        }
    }
    /// The «@» button: the oldest unread mention of me in the open group.
    public func nextMention() {
        guard let selected, selected.isShared else { return }
        if mentionQueue.isEmpty { loadGroupDetails(); return }
        let id = mentionQueue.removeFirst()
        notify()
        jump(to: id)
    }
    /// A photo the person picked becomes the group's photo: staged like a message photo, then set.
    public func setGroupPhoto(_ id: String, jpeg: Data, uploadID: String = ChatIDs.messageKey()) async throws {
        // A new group's waits until it is known which it is.
        await groupSettled(id)
        // A protected group's photo is encrypted by this phone and sealed in its profile (ChatStore+SealedGroups.swift).
        if let chat = known(id), sealedGroup(of: chat) != nil { try await sealedGroupPhoto(chat, jpeg: jpeg); return }
        if isClosed(id) { throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required") }
        if demoMedia != nil || media != nil { try await uploadOpen(.photo(id: uploadID, jpeg: jpeg), conversation: id, marked: false, shared: true) }
        else { throw ChatError.server(code: 503, message: Strings.Store.photoUploadUnavailable) }
        _ = try await client.request("group_edit", ["conversation_id": id, "photo_upload_id": uploadID], as: EmptyPayload.self)
        refresh()
    }
    public func removeGroupPhoto(_ id: String) async throws {
        if let chat = known(id), sealedGroup(of: chat) != nil { try await sealedGroupPhoto(chat, jpeg: nil); return }
        if isClosed(id) { throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required") }
        _ = try await client.request("group_edit", ["conversation_id": id, "remove_photo": true], as: EmptyPayload.self)
        refresh()
    }
    /// A group's people. In a protected group they are whom its MLS group holds, with the roles it gives them; the server
    /// only names them (ChatStore+SealedGroups.swift `rosterMembers`), so the whole list comes as one page.
    public func groupMembers(_ id: String, cursor: String? = nil, query: String? = nil) async throws -> GroupMembersPage {
        if cursor == nil, let chat = known(id), sealedGroup(of: chat) != nil {
            let listed = try await allGroupMembers(id)
            if var held = await rosterMembers(id, listed: listed) {
                if let query, !query.isEmpty {
                    let asked = query.lowercased()
                    held = held.filter { $0.name.lowercased().contains(asked) || ($0.username?.lowercased().hasPrefix(asked) ?? false) }
                }
                return personallyNamed(GroupMembersPage(members: held, next_cursor: nil, count: held.count))
            }
        }
        return personallyNamed(try await serverGroupMembers(id, cursor: cursor, query: query))
    }
    /// The server's page of a group's people.
    func serverGroupMembers(_ id: String, cursor: String? = nil, query: String? = nil) async throws -> GroupMembersPage {
        var params: [String: Any] = ["conversation_id": id]
        if let cursor { params["cursor"] = cursor }
        if let query, !query.isEmpty { params["query"] = String(query.prefix(64)) }
        return peopleOnly(try await client.request("group_members", params, as: GroupMembersPage.self), in: id)
    }
    /// A protected group has no bots among its members: the server's mark of
    /// one there is not taken.
    private func peopleOnly(_ page: GroupMembersPage, in id: String) -> GroupMembersPage {
        guard knownProtected(id) else { return page }
        var page = page
        for index in page.members.indices { page.members[index].is_bot = nil; page.members[index].reads_all = nil }
        return page
    }
    /// People come into a protected group chat by this device's commit.
    /// `notice`: of a protected group, whom it did not bring in and why, in words to go under `Strings.GroupAdd.title`.
    public func addMembers(_ id: String, people: [Person]) async throws -> (added: [String], refused: [String], notice: String?) {
        if let chat = known(id), sealedGroup(of: chat) != nil { return try await sealedAdd(chat, people) }
        let result = try await addMembers(id, people.map(\.id))
        return (result.added, result.refused, nil)
    }
    public func addMembers(_ id: String, _ users: [String]) async throws -> (added: [String], refused: [String]) {
        let result = try await client.request("group_add", ["conversation_id": id, "user_ids": users], as: GroupAdded.self)
        refresh()
        return (result.added, result.refused)
    }
    /// `until` ends a ban for a time; nil keeps them out until the ban is lifted.
    public func removeMember(_ id: String, user: String, ban: Bool, until: Date? = nil) async throws {
        var params: [String: Any] = ["conversation_id": id, "user_id": user, "ban": ban]
        if ban, let until { params["until"] = Int64(until.timeIntervalSince1970) }
        _ = try await client.request("group_remove", params, as: EmptyPayload.self)
        refresh()
        // Someone with no device in a protected group: the server has nothing to propose, and this device drops them.
        if let chat = known(id), sealedGroup(of: chat) != nil { Task { await sealedDropGone(chat, anyway: true) } }
    }
    /// Leaves the group and its screen.
    public func leaveGroup(_ id: String) async throws {
        // A protected group: the proposals to remove this account's devices go first (section 3.2).
        if let chat = known(id), sealedGroup(of: chat) != nil { try await sealedLeave(chat) }
        _ = try await client.request("group_leave", ["conversation_id": id], as: EmptyPayload.self)
        endSettling(id, .gone)
        closeGroup(id)
        refresh()
    }
    public func setGroupRole(_ id: String, user: String, role: String, rights: Int = 0) async throws {
        // A protected group's roles are its MLS group's, changed by this device's commit (section 3.3); the server only
        // changes an admin's rights.
        if let chat = known(id), sealedGroup(of: chat) != nil, (try? await groupMember(id, user: user))?.role != role {
            try await sealedRole(chat, user: user, role: role)
            return
        }
        _ = try await client.request("group_role", ["conversation_id": id, "user_id": user, "role": role, "admin_rights": rights], as: EmptyPayload.self)
        refresh()
    }
    public func editGroup(_ id: String, title: String? = nil, about: String? = nil, memberRights: Int? = nil, historyVisible: Bool? = nil) async throws {
        if title != nil || about != nil { await groupSettled(id) }
        var params: [String: Any] = ["conversation_id": id]
        var resealed: (before: SealedContent.Profile?, after: SealedContent.Profile)?
        if let chat = known(id), sealedGroup(of: chat) != nil, title != nil || about != nil {
            // Sealed, never open (section 7): what is not changed is sealed again as it was.
            let now = sealedProfiles[id]
            let next = SealedContent.Profile(title: title ?? now?.title ?? "", about: about ?? now?.about, photo: now?.photo)
            params["sealed_profile"] = try await sealedProfileEdit(chat, next)
            resealed = (now, next)
            laySealedProfile(id, next)
        } else {
            if (title != nil || about != nil) && isClosed(id) {
                throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required")
            }
            if let title { params["title"] = title }
            if let about { params["about"] = about }
        }
        if let memberRights { params["member_rights"] = memberRights }
        if let historyVisible { params["history_visible"] = historyVisible }
        do { _ = try await client.request("group_edit", params, as: EmptyPayload.self) } catch {
            if let resealed, sealedProfiles[id] == resealed.after { laySealedProfile(id, resealed.before); refresh() }
            throw error
        }
        refresh()
    }
    /// The owner deletes the group for everyone and leaves its screen.
    public func deleteGroup(_ id: String) async throws {
        _ = try await client.request("group_delete", ["conversation_id": id], as: EmptyPayload.self)
        endSettling(id, .gone)
        closeGroup(id)
        refresh()
    }
    /// Leaves the group's screen: its media list too, which `back()` would otherwise close alone.
    private func closeGroup(_ id: String) {
        guard selected?.id == id else { return }
        if infoOpen { infoOpen = false; closeInfoState() }
        back()
    }
    /// Normalizes legacy `"friends"` and new `"contacts"` privacy values into canonical `"contacts"`.
    public static func canonicalPrivacy(_ value: String?) -> String? {
        value == "friends" ? "contacts" : value
    }
    /// Who may add me to groups: `everyone` or `contacts`. Shown at once and put back if the server refuses.
    public func setGroupPrivacy(_ value: String) {
        let normalized = Self.canonicalPrivacy(value) ?? value
        let current = Self.canonicalPrivacy(groupPrivacy)
        guard connected, current != nil, current != normalized, ["everyone", "contacts"].contains(normalized) else { return }
        let wire = (normalized == "contacts" && !client.supports("contacts") && demo == nil) ? "friends" : normalized
        changePrivacy("group", now: groupPrivacy, to: normalized, op: "group_privacy", ["value": wire]) { $0.groupPrivacy = $1 }
    }
    /// «Кто может мне писать»: `everyone` or `contacts`. Shown at once and put back if the server
    /// refuses, as the group privacy.
    public func setMessagePrivacy(_ value: String) {
        let normalized = Self.canonicalPrivacy(value) ?? value
        let current = Self.canonicalPrivacy(messagePrivacy)
        guard connected, current != nil, current != normalized, ["everyone", "contacts"].contains(normalized) else { return }
        let wire = (normalized == "contacts" && !client.supports("contacts") && demo == nil) ? "friends" : normalized
        changePrivacy("message", now: messagePrivacy, to: normalized, op: "message_privacy", ["value": wire]) { $0.messagePrivacy = $1 }
    }
    /// Members whose name or username matches what follows «@» in the composer; nil hides the suggestions.
    public func findMentions(_ query: String?) {
        mentionGeneration += 1
        let version = mentionGeneration
        guard let query, let selected, selected.isShared, connected else {
            if !mentionResults.isEmpty { mentionResults = []; notify() }
            return
        }
        let id = selected.id, me = selfID
        // «@все» for the owner and admins, first, as the server takes it.
        // In a community's channel, for those whose rights have MENTION_ALL.
        let mayAll = selected.isSection ? SpaceRights.has(selected.rights, SpaceRights.mentionAll) : selected.role != nil && selected.role != "member"
        let everyone = mentionAllSupported && mayAll && MentionAll.offered(query) ? [MentionAll.member] : []
        // A community's roles next: those anyone may mention, every one for whoever may
        // mention everyone; the server tells only their holders.
        let roles = selected.isSection && (client.supports("role_mentions") || demo != nil) ? MentionRole.offered(space(selected.space_id ?? "")?.roles ?? [], query: query, all: mayAll) : []
        let chat = selected
        debounced("mentions", 0.15) { [weak self] in
            guard let self, version == self.mentionGeneration else { return }
            // A community's channel suggests the community's members, named as everyone there names them.
            let found = chat.isSection ? try? await self.sectionMentions(chat, query: query) : (try? await self.groupMembers(id, query: query))?.members
            guard version == self.mentionGeneration, self.selected?.id == id else { return }
            self.mentionResults = everyone + roles + Array((found ?? []).filter { $0.id != me }.prefix(5))
            self.notify()
        }
    }
    /// The server mentions every member of a group for «@все» of its owner or an admin.
    public var mentionAllSupported: Bool { client.supports("mention_all") || demo != nil }
    /// People to add to a group: the ones I know by name, and anyone by the beginning of the username.
    public func findPeople(_ term: String) async throws -> [Person] {
        let term = term.trimmingCharacters(in: .whitespaces)
        guard term.count >= 2 else { return [] }
        return withPersonalMatches(try await client.request("search", ["query": String(term.prefix(64))], as: UsersResponse.self).users, term: term)
    }

    /// The nearest end of my restrictions: a list read a second after it. Rescheduled with every list.
    func scheduleRestrictionEnd(now: Date = Date()) {
        let next = conversations.compactMap { c in c.restricted == true ? c.restricted_until : nil }
            .filter { $0 > now.timeIntervalSince1970 }.min()
        guard next != restrictionEndAt else { return }
        restrictionEnd?.cancel(); restrictionEnd = nil; restrictionEndAt = next
        guard let next else { return }
        let delay = UInt64(max(0, next - now.timeIntervalSince1970 + 1) * 1_000_000_000)
        restrictionEnd = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self else { return }
            self.restrictionEndAt = nil
            self.refresh()
        }
    }

    /// A moderator's one action on a member: `message` and, with `deleteAll`, everything
    /// they wrote here erased for everyone; then `action` — a restriction (`keep`, `until`) or a ban (`until`).
    /// `report` files the message as spam first, while its text is still there. Returns how many messages went.
    public enum ModerationAction: Equatable, Sendable { case none, restrict(keep: Int), ban }
    @discardableResult
    public func moderate(_ id: String, user: String, message: String?, deleteAll: Bool, action: ModerationAction, until: Date?, report: Bool) async throws -> Int {
        var params: [String: Any] = ["conversation_id": id, "user_id": user, "delete_all": deleteAll, "report": report,
                                     "until": until.map { Int64($0.timeIntervalSince1970) } ?? 0]
        if let message { params["message_id"] = message }
        switch action {
        case .none: break
        case .restrict(let keep): params["action"] = "restrict"; params["rights"] = keep
        case .ban: params["action"] = "ban"
        }
        let result = try await client.request("moderate_member", params, as: Moderated.self)
        // The screen follows at once; the event brings it to everyone else.
        if deleteAll, let last = loadedRows.filter({ $0.conversation_id == id && $0.sender_id == user && $0.service == nil }).map(\.id).max(by: ChatIDs.before) {
            purged(conversation: id, user: user, upTo: last)
        } else if let message {
            messageChanged(id: message, replacement: nil)
        }
        refresh()
        return result.deleted
    }
}
private struct Moderated: Decodable { let deleted: Int; let reported: Bool }

/// A community's role offered for «@»: named by `Mention.role`, it goes as a role mention.
public enum MentionRole {
    /// The roles whose name has a word starting with what follows «@», highest first, at most three.
    public static func offered(_ roles: [SpaceRole], query: String, all: Bool) -> [ChatGroupMember] {
        let q = query.lowercased()
        return roles.filter { ($0.mentionable || all) && (q.isEmpty || $0.name.lowercased().split(separator: " ").contains { $0.hasPrefix(q) }) }
            .sorted { $0.position > $1.position }.prefix(3)
            .map { ChatGroupMember(id: Mention.role($0.id), name: $0.name, mobile_account_id: nil, role: "member", admin_rights: 0, appointed_by_me: false, username: $0.name) }
    }
}

/// «@все»: a word in the text, not a mention entity — the server finds it and
/// mentions everyone. Picked from the suggestions it goes as text; its id is no user's, so no entity is made of it.
public enum MentionAll {
    public static let id = "all"
    public static var member: ChatGroupMember { ChatGroupMember(id: id, name: Strings.Mention.everyone, mobile_account_id: nil, role: "member", admin_rights: 0, appointed_by_me: false, username: "все") }
    /// Offered while what follows «@» could still become «все» or «all».
    public static func offered(_ query: String) -> Bool {
        query.count <= 4 && ["все", "всем", "all"].contains { $0.hasPrefix(query.lowercased()) }
    }
}
