import Foundation

/// Invite links and join requests: the primary link everyone with INVITE shares, the links
/// admins make with a title, a term, a limit or approval, and the requests waiting for a decision.
public struct InviteLink: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var code: String
    public var url: String
    public var title: String?
    public var created_by: String
    /// Who made it, for the owner's list of everyone's links.
    public var creator_name: String?
    public var created_at: Double?
    public var expires_at: Double?
    public var usage_limit: Int?
    public var usage_count: Int
    public var requires_approval: Bool
    public var revoked: Bool
    public var primary: Bool
    /// Requests that came through it and wait.
    public var pending: Int
    public init(id: String, code: String, url: String, title: String? = nil, created_by: String, creator_name: String? = nil, created_at: Double? = nil,
                expires_at: Double? = nil, usage_limit: Int? = nil, usage_count: Int = 0, requires_approval: Bool = false, revoked: Bool = false,
                primary: Bool = false, pending: Int = 0) {
        self.id = id; self.code = code; self.url = url; self.title = title; self.created_by = created_by; self.creator_name = creator_name
        self.created_at = created_at; self.expires_at = expires_at; self.usage_limit = usage_limit; self.usage_count = usage_count
        self.requires_approval = requires_approval; self.revoked = revoked; self.primary = primary; self.pending = pending
    }
    public func expired(now: Date = Date()) -> Bool { expires_at.map { $0 <= now.timeIntervalSince1970 } ?? false }
    public var usedUp: Bool { usage_limit.map { usage_count >= $0 } ?? false }
    public func working(now: Date = Date()) -> Bool { !revoked && !expired(now: now) && !usedUp }
}

/// A group's or a community's links as its page lists them: `revoked` only for those who manage them.
struct InviteLists: Equatable {
    var primary: InviteLink?
    var links: [InviteLink] = []
    var revoked: [InviteLink] = []

    /// A link made or changed, as the server gave it back.
    mutating func saved(_ link: InviteLink) {
        if link.primary { primary = link }
        else if let index = links.firstIndex(where: { $0.id == link.id }) { links[index] = link }
        else { links.insert(link, at: 0) }
    }
    /// `invite_action` on a link (nil: the primary one, or all revoked) was taken, with the link it gave back.
    mutating func took(_ action: String, _ link: InviteLink?, reply: InviteLink?) {
        switch action {
        case "reset", "revoke":
            var old = primary
            if let link, !link.primary { old = link; links.removeAll { $0.id == link.id } }
            if var old, !revoked.contains(where: { $0.id == old.id }) {
                old.revoked = true
                revoked.insert(old, at: 0)
            }
            // A new primary link takes the place of the one that went.
            if let reply, reply.primary, !reply.revoked { primary = reply }
        case "delete": revoked.removeAll { $0.id == link?.id }
        case "delete_revoked": revoked = []
        default: break
        }
    }
}

/// What a link shows before joining.
public struct InvitePreview: Codable, Equatable, Sendable {
    public var conversation_id: String
    public var code: String
    public var title: String
    public var about: String
    public var member_count: Int
    public var requires_approval: Bool
    public var member: Bool
    public var requested: Bool
    public var photo: String?
    /// `community` or `channel` for a link to one, nil for a group's.
    public var kind: String?
    /// A protected group: its name and description are sealed, the server has none.
    public var protected: Bool?
    /// What the link shows for its name.
    public var shownTitle: String { protected == true && title.isEmpty ? Strings.Group.protectedName : title }
}

/// Someone who asked to join a group.
public struct JoinRequestItem: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var mobile_account_id: String?
    public var requested_at: Double?
    public var invite_id: String?
}

/// Invite codes in the addresses people send: `https://zeyt.me/join/<code>` (or an earlier host, Brand.linkHosts), the code
/// alone, or with a query.
public enum InviteCode {
    public static let host = Brand.links
    public static func parse(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidate = trimmed
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() {
            guard scheme == "https" || scheme == "http", Brand.isLinkHost(url.host) else { return nil }
            let parts = url.path.split(separator: "/")
            guard parts.count == 2, parts[0] == "join" else { return nil }
            candidate = String(parts[1])
        }
        guard (20...32).contains(candidate.count), candidate.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return candidate
    }
    public static func url(_ code: String) -> String { "https://\(host)/join/\(code)" }
}

private struct InviteLinkReply: Decodable { let link: InviteLink? }
private struct InviteLinksReply: Decodable { let links: [InviteLink] }
private struct InviteJoinedReply: Decodable { let users: [GroupReader] }
private struct InviteJoinReply: Decodable { let conversation_id: String; let state: String }
private struct JoinRequestsReply: Decodable { let requests: [JoinRequestItem] }
private struct JoinDecisionReply: Decodable { let approved: [String]; let refused: [String] }

extension ChatStore {
    public func inviteLinks(_ id: String, revoked: Bool = false) async throws -> [InviteLink] {
        try await client.request("invite_links", ["conversation_id": id, "revoked": revoked], as: InviteLinksReply.self).links
    }
    /// The group's primary link, made by the server on first need.
    public func primaryInviteLink(_ id: String) async throws -> InviteLink? {
        try await inviteAction(id, invite: nil, "primary")
    }
    /// "reset" (a new primary link), "revoke", "delete" (a revoked one), "delete_revoked".
    @discardableResult
    public func inviteAction(_ id: String, invite: String?, _ action: String) async throws -> InviteLink? {
        var params: [String: Any] = ["conversation_id": id, "action": action]
        if let invite { params["invite_id"] = invite }
        return try await client.request("invite_action", params, as: InviteLinkReply.self).link
    }
    /// Creates a link (`invite` nil) or changes one. `expires` nil is no term, `limit` nil no limit of joins.
    public func saveInviteLink(_ id: String, invite: String?, title: String, expires: Date?, limit: Int?, approval: Bool,
                               requestID: String = ChatIDs.messageKey()) async throws -> InviteLink? {
        var params: [String: Any] = ["conversation_id": id, "title": title, "requires_approval": approval,
                                     "expires_at": expires.map { Int64($0.timeIntervalSince1970) } ?? 0, "client_request_id": requestID]
        if let invite { params["invite_id"] = invite }
        if let limit { params["usage_limit"] = limit }
        return try await client.request("invite_save", params, as: InviteLinkReply.self).link
    }
    public func inviteJoined(_ invite: String) async throws -> [GroupReader] {
        try await client.request("invite_joined", ["invite_id": invite], as: InviteJoinedReply.self).users
    }
    public func resolveInvite(_ code: String) async throws -> InvitePreview {
        try await client.request("invite_resolve", ["code": code], as: InvitePreview.self)
    }
    /// Joins through a link, or asks to. Joined (or already in it): the group opens once it is in the list.
    @discardableResult
    /// Joins through a link, or asks to. Joined (or already in it): the group opens once it is in the list; a community on its
    /// page in «Сообщества» (ChatStore+Spaces.swift).
    public func joinInvite(_ code: String, community: Bool = false) async throws -> (conversation: String, state: String) {
        let reply = try await client.request("invite_join", ["code": code], as: InviteJoinReply.self)
        if reply.state != "requested" {
            // A community left a moment ago and joined again by its link is mine again at once.
            spacesState.forgotten[reply.conversation_id] = nil
            refresh()
            if community { requestOpenSpace(reply.conversation_id) } else { openConversation(id: reply.conversation_id) }
        }
        return (reply.conversation_id, reply.state)
    }
    public func cancelJoinRequest(_ id: String) async throws {
        _ = try await client.request("join_request_cancel", ["conversation_id": id], as: EmptyPayload.self)
    }
    public func joinRequests(_ id: String, invite: String? = nil) async throws -> [JoinRequestItem] {
        var params: [String: Any] = ["conversation_id": id]
        if let invite { params["invite_id"] = invite }
        return try await client.request("join_requests", params, as: JoinRequestsReply.self).requests
    }
    @discardableResult
    public func decideJoinRequests(_ id: String, users: [String], all: Bool = false, approve: Bool) async throws -> (approved: [String], refused: [String], notice: String?) {
        // In a protected group an approved request is this device's commit, which brings the person in (section 6).
        if approve, let chat = known(id), sealedGroup(of: chat) != nil {
            let waiting = try await joinRequests(id).filter { all || users.contains($0.id) }
            let people = waiting.map { Person(id: $0.id, name: $0.name, mobile_account_id: $0.mobile_account_id) }
            let result = try await sealedAdd(chat, people)
            return (result.added, result.refused, result.notice)
        }
        let reply = try await client.request("join_request_decide", ["conversation_id": id, "user_ids": users, "all": all, "approve": approve], as: JoinDecisionReply.self)
        refresh()
        return (reply.approved, reply.refused, nil)
    }

    /// An invite link opened from outside the chat (Universal Links, another app) or tapped in a message: the chat
    /// screen shows it as soon as it can.
    public func openInvite(_ code: String) {
        invite = code
        notify()
    }
    /// The chat screen took the invite to show it.
    public func takeInvite() -> String? {
        defer { invite = nil }
        return invite
    }
}
