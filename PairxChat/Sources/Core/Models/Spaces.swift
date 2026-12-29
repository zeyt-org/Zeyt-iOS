import Foundation

// Channels and communities: both are spaces on the server. A community (Discord's server) holds
// categories and its channels, here called sections, as the server names them; each section is a chat of its own, opened with
// the operations of every chat. Ids are strings, as every id of the protocol. Port of Spaces.kt.

/// The rights of a community's roles and channels.
public enum SpaceRights {
    public static let send = 1, media = 2, invite = 4, pin = 8
    /// In a community: manage its channels — create, change, delete, their permissions.
    public static let changeInfo = 16
    public static let deleteMessages = 32
    /// Remove, ban, time out.
    public static let ban = 64
    /// Manage roles; in a channel, appoint admins.
    public static let addAdmins = 128
    public static let manageCalls = 256, view = 512, react = 1024, threadSend = 2048, threadCreate = 4096, mentionAll = 8192
    public static let connect = 16384, speak = 32768, video = 65536, apps = 131072
    /// Change the community itself: its name, photo, description and link.
    public static let manageSpace = 262144
    public static let viewLog = 524288
    public static let admin = 1073741824
    /// Everything: the owner, an admin.
    public static let all = 1074790399
    /// What a channel's (or a category's) permissions may allow or deny: what means something in one channel.
    public static let section = send | media | pin | changeInfo | deleteMessages | manageCalls | view | react | threadSend | threadCreate
        | mentionAll | connect | speak | video | apps
    public static func has(_ rights: Int?, _ right: Int) -> Bool { (rights ?? 0) & right == right }
}

/// The switches of a role and of a channel's permissions, by group, with the words of. Threads and the
/// log of actions come with their stages (5 and 6): their bits are kept as they are, not shown.
public enum SpaceRightsText {
    public struct Group: Equatable, Sendable {
        public let title: String
        public let rights: [(bit: Int, label: String)]
        public static func == (a: Group, b: Group) -> Bool { a.title == b.title && a.rights.map(\.bit) == b.rights.map(\.bit) }
    }
    public static var role: [Group] { [
        Group(title: Strings.SpaceRights.basic, rights: [(SpaceRights.view, Strings.SpaceRights.view), (SpaceRights.invite, Strings.SpaceRights.invite)]),
        Group(title: Strings.SpaceRights.messages, rights: [(SpaceRights.send, Strings.SpaceRights.send), (SpaceRights.media, Strings.SpaceRights.media),
                                           (SpaceRights.react, Strings.SpaceRights.react), (SpaceRights.pin, Strings.SpaceRights.pin),
                                           (SpaceRights.mentionAll, Strings.SpaceRights.mentionAll), (SpaceRights.apps, Strings.SpaceRights.apps)]),
        Group(title: Strings.SpaceRights.voice, rights: [(SpaceRights.connect, Strings.SpaceRights.connect), (SpaceRights.speak, Strings.SpaceRights.speak),
                                       (SpaceRights.video, Strings.SpaceRights.video)]),
        Group(title: Strings.SpaceRights.manage, rights: [(SpaceRights.changeInfo, Strings.SpaceRights.changeInfo), (SpaceRights.deleteMessages, Strings.SpaceRights.deleteMessages),
                                            (SpaceRights.ban, Strings.SpaceRights.ban), (SpaceRights.addAdmins, Strings.SpaceRights.addAdmins),
                                            (SpaceRights.manageCalls, Strings.SpaceRights.manageCalls), (SpaceRights.manageSpace, Strings.SpaceRights.manageSpace)]),
    ] }
    /// A channel's switches: a text channel or announcements have no voice; a voice channel and a category have all.
    public static func section(_ kind: String?) -> [Group] {
        role.compactMap { group in
            if group.title == Strings.SpaceRights.voice, kind != nil, kind != "voice" { return nil }
            // Managing voice means something only where there is voice.
            let rights = group.rights.filter { $0.bit & SpaceRights.section == $0.bit && ($0.bit != SpaceRights.manageCalls || kind == nil || kind == "voice") }
                .map { (bit: $0.bit, label: $0.bit == SpaceRights.view ? Strings.SpaceRights.viewChat : $0.bit == SpaceRights.changeInfo ? Strings.SpaceRights.changeChat : $0.label) }
            return rights.isEmpty ? nil : Group(title: group.title, rights: rights)
        }
    }
}

/// Lenient reading of the space JSON: a missing or odd field takes its default, as Android's SpaceWire reads it.
extension KeyedDecodingContainer {
    func value<T: Decodable>(_ key: Key, _ fallback: T) -> T { ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
    func optional<T: Decodable>(_ key: Key) -> T? { (try? decodeIfPresent(T.self, forKey: key)) ?? nil }
}

/// A community's role; «@все» is the one whose id is the community's. `color`: one of the seven author colours (0–6).
/// A thread of a community's chat: the messages answering its root, under a title.
/// `following`, `unread_count` and `read_message_id` are the reader's.
public struct ThreadInfo: Codable, Equatable, Hashable, Sendable {
    public var conversation_id: String
    public var root_id: String
    public var title: String
    public var created_by: String
    public var message_count: Int
    public var last_message_id: String?
    public var last_at: Double?
    public var archive_after: Int
    public var archived: Bool
    public var locked: Bool
    public var following: Bool
    public var unread_count: Int
    public var read_message_id: String?
    public init(conversation_id: String, root_id: String, title: String, created_by: String, message_count: Int = 0, last_message_id: String? = nil,
                last_at: Double? = nil, archive_after: Int = ThreadInfo.day, archived: Bool = false, locked: Bool = false, following: Bool = true,
                unread_count: Int = 0, read_message_id: String? = nil) {
        self.conversation_id = conversation_id; self.root_id = root_id; self.title = title; self.created_by = created_by
        self.message_count = message_count; self.last_message_id = last_message_id; self.last_at = last_at; self.archive_after = archive_after
        self.archived = archived; self.locked = locked; self.following = following; self.unread_count = unread_count; self.read_message_id = read_message_id
    }
    /// A post's comments are its thread under this title.
    public static var comments: String { Strings.Chat.comments }
    /// The server names every post's comments «Комментарии» (messaging-rs `send.rs`) whatever the reader's language: in
    /// English they were taken for a thread of their own. A wire value, not a text of the app: spelled in escapes so the
    /// catalog check (scripts/l10n.py) does not count it among the texts to translate.
    public static let serverComments = "\u{41A}\u{43E}\u{43C}\u{43C}\u{435}\u{43D}\u{442}\u{430}\u{440}\u{438}\u{438}"
    public var isComments: Bool { (title == Self.serverComments || title == Self.comments) && archive_after == 604800 }
    /// Quiet this long, a thread goes to the archive: a day, three days, a week.
    public static let day = 86400
    public static let archiveTimes = [86400, 259200, 604800]
}

/// What automoderation keeps out of a community's chats and comments.
public struct SpaceAutomod: Codable, Equatable, Hashable, Sendable {
    public var words: [String]
    public var links: Bool
    public var invites: Bool
    public var max_mentions: Int
    public init(words: [String] = [], links: Bool = false, invites: Bool = false, max_mentions: Int = 0) {
        self.words = words; self.links = links; self.invites = invites; self.max_mentions = max_mentions
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        words = (try? c.decodeIfPresent([String].self, forKey: .words)) ?? []; links = (try? c.decodeIfPresent(Bool.self, forKey: .links)) ?? false
        invites = (try? c.decodeIfPresent(Bool.self, forKey: .invites)) ?? false; max_mentions = (try? c.decodeIfPresent(Int.self, forKey: .max_mentions)) ?? 0
    }
}

/// A line of a community's log: who (none — automoderation), what, about whom.
public struct SpaceAuditEntry: Decodable, Equatable, Sendable, Identifiable {
    public var id: String
    public var actor_id: String?
    public var actor_name: String?
    public var action: String
    public var target_id: String?
    public var target_name: String?
    public var payload: [String: AuditValue]?
    public var created_at: Double?
    public init(id: String, actor_id: String? = nil, actor_name: String? = nil, action: String, target_id: String? = nil, target_name: String? = nil,
                payload: [String: AuditValue]? = nil, created_at: Double? = nil) {
        self.id = id; self.actor_id = actor_id; self.actor_name = actor_name; self.action = action; self.target_id = target_id
        self.target_name = target_name; self.payload = payload; self.created_at = created_at
    }
}

/// A value of a log line's payload: what the line is about, as words.
public enum AuditValue: Decodable, Equatable, Sendable {
    case text(String), number(Double), flag(Bool), list([AuditValue]), other
    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let v = try? c.decode(Bool.self) { self = .flag(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .text(v) }
        else if let v = try? c.decode([AuditValue].self) { self = .list(v) }
        else { self = .other }
    }
}

public struct SpaceRole: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var color: Int?
    public var position: Int
    public var permissions: Int
    public var hoist: Bool
    public var mentionable: Bool
    public var self_assignable: Bool
    /// How many have it; nil for «@все» and from a server that does not count.
    public var member_count: Int? = nil
    public init(id: String, name: String, color: Int?, position: Int, permissions: Int, hoist: Bool = false, mentionable: Bool = false, self_assignable: Bool = false) {
        self.id = id; self.name = name; self.color = color; self.position = position; self.permissions = permissions
        self.hoist = hoist; self.mentionable = mentionable; self.self_assignable = self_assignable
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.value(.name, ""); color = c.optional(.color); position = c.value(.position, 0); permissions = c.value(.permissions, 0)
        hoist = c.value(.hoist, false); mentionable = c.value(.mentionable, false); self_assignable = c.value(.self_assignable, false)
        member_count = c.optional(.member_count)
    }
}

/// What a section or category allows and denies a role (`role`) or a person (`member`).
public struct SpaceOverride: Codable, Equatable, Hashable, Sendable {
    public var target_kind: String
    public var target_id: String
    public var allow: Int
    public var deny: Int
    /// A person's name as I may see it, in the server's answers.
    public var name: String? = nil
    public init(target_kind: String, target_id: String, allow: Int, deny: Int, name: String? = nil) {
        self.target_kind = target_kind; self.target_id = target_id; self.allow = allow; self.deny = deny; self.name = name
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        target_id = try c.decode(String.self, forKey: .target_id)
        target_kind = c.value(.target_kind, ""); allow = c.value(.allow, 0); deny = c.value(.deny, 0); name = c.optional(.name)
    }
}

/// A community's category (`type == "category"`) or channel. A channel's `kind`: `text`, `feed` (announcements) or `voice`. The
/// reader's own: `rights`, the read cursor against the last message, the sound and the unread mentions.
public struct SpaceSection: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var type: String
    public var kind: String?
    public var name: String
    public var topic: String?
    public var position: Int
    public var category_id: String?
    public var synced: Bool
    public var slow_mode: Int
    public var signatures: Bool
    public var comments: Bool
    public var user_limit: Int
    public var rights: Int
    public var last_id: String?
    public var read_id: String?
    public var is_muted: Bool
    /// `all`, `mentions` or `none`; nil: as the community.
    public var notify: String?
    public var overrides: [SpaceOverride]
    public var unread_mentions: Int
    /// A voice room's call while anyone is in it (`call` of `space_get`).
    public var call: VoiceState?
    /// Its last message for the community's page, its author by the community's names, and when.
    public var last_text: String?
    public var last_sender_id: String?
    public var last_sender_name: String?
    public var last_at: Double?
    /// Others' messages after my cursor and since I joined, at most 1000: the count beside a chat on its community's page.
    public var unread_count: Int
    /// `unread_count` is not known (a server that does not count): the cursor alone says whether something is unread.
    public var uncounted: Bool

    public init(id: String, type: String, kind: String?, name: String, topic: String? = nil, position: Int = 0, category_id: String? = nil,
                synced: Bool = false, slow_mode: Int = 0, signatures: Bool = false, comments: Bool = true, user_limit: Int = 0, rights: Int = 0,
                last_id: String? = nil, read_id: String? = nil, is_muted: Bool = false, notify: String? = nil, overrides: [SpaceOverride] = [],
                unread_mentions: Int = 0, call: VoiceState? = nil, unread_count: Int = 0) {
        self.id = id; self.type = type; self.kind = kind; self.name = name; self.topic = topic; self.position = position; self.category_id = category_id
        self.synced = synced; self.slow_mode = slow_mode; self.signatures = signatures; self.comments = comments; self.user_limit = user_limit
        self.rights = rights; self.last_id = last_id; self.read_id = read_id; self.is_muted = is_muted; self.notify = notify; self.overrides = overrides
        self.unread_mentions = unread_mentions; self.call = call; self.unread_count = unread_count
        uncounted = unread_count == 0 && last_id != nil
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        call = (try? c.decodeIfPresent(VoiceState.self, forKey: .call)).flatMap { $0 }.flatMap { $0.participants > 0 ? $0 : nil }
        last_text = c.optional(.last_text); last_sender_id = c.optional(.last_sender_id); last_sender_name = c.optional(.last_sender_name); last_at = c.optional(.last_at)
        type = c.value(.type, "section"); kind = c.optional(.kind); name = c.value(.name, ""); topic = c.optional(.topic)
        position = c.value(.position, 0); category_id = c.optional(.category_id); synced = c.value(.synced, false); slow_mode = c.value(.slow_mode, 0)
        signatures = c.value(.signatures, false); comments = c.value(.comments, true); user_limit = c.value(.user_limit, 0); rights = c.value(.rights, 0)
        last_id = c.optional(.last_id); read_id = c.optional(.read_id); is_muted = c.value(.is_muted, false); notify = c.optional(.notify)
        overrides = c.value(.overrides, []); unread_mentions = c.value(.unread_mentions, 0); unread_count = c.value(.unread_count, 0)
        uncounted = c.value(.uncounted, false)
    }

    public var isCategory: Bool { type == "category" }
    public var isVoice: Bool { kind == "voice" }
    public var isFeed: Bool { kind == "feed" }
    /// A voice room with no place left for someone its limit holds.
    public var isFull: Bool { user_limit > 0 && (call?.participants ?? 0) >= user_limit && !SpaceRights.has(rights, SpaceRights.manageCalls) }
    /// Others wrote after the reader's cursor: my own last message, or one I deleted for myself, is no news. A voice channel's
    /// chat is not counted, as Discord does not.
    public var unread: Bool {
        guard !isCategory, !isVoice else { return false }
        if unread_count > 0 { return true }
        guard uncounted, let last = last_id else { return false }
        return read_id.map { ChatIDs.before($0, last) } ?? true
    }
}

/// Someone in a voice room, named as their community names them.
public struct VoicePerson: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var mobile_account_id: String?
    public var public_name: String?
    public init(id: String, name: String, mobile_account_id: String? = nil, public_name: String? = nil) {
        self.id = id; self.name = name; self.mobile_account_id = mobile_account_id; self.public_name = public_name
    }
}

/// A voice room's call while people are in it: `participants`, all of them, and the first of them by name.
public struct VoiceState: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var participants: Int
    public var people: [VoicePerson]
    public init(id: String, participants: Int, people: [VoicePerson]) { self.id = id; self.participants = participants; self.people = people }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        participants = (try? c.decodeIfPresent(Int.self, forKey: .participants)) ?? 0
        people = (try? c.decodeIfPresent([VoicePerson].self, forKey: .people)) ?? []
    }
}

/// A community (or a channel) as its member sees it. `role`: `owner` or `member`.
public struct Space: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var title: String
    public var about: String
    /// The photo's version, the group photo path caches it by.
    public var photo: String?
    public var public_name: String?
    public var owner_id: String
    public var member_count: Int
    public var pts: String
    public var role: String
    public var rights: Int
    public var my_roles: [String]
    /// Every role but «@все», highest first.
    public var roles: [SpaceRole]
    public var everyone: SpaceRole?
    /// Categories and channels in their order, a category before its channels.
    public var sections: [SpaceSection]
    public var nickname: String?
    /// How the reader hears it: `all`, `mentions` or `none`; nil: the default of each channel's kind.
    public var notify: String?
    public var suppress_all: Bool
    public var suppress_roles: Bool
    /// The reader's timeout ends then (Unix seconds); they read but do not write until it does.
    public var timeout_until: Double?
    public var is_muted: Bool
    /// Members on now who show it; nil for whoever hides their own presence.
    public var online: Int?
    /// The rules, accepted before the first message, and whether I did.
    public var rules: String?
    public var rules_accepted: Bool = true
    /// What automoderation keeps out; for those who change the community.
    public var automod: SpaceAutomod?
    /// Requests to join that wait, for those who decide them; nil for everyone else.
    public var pending_requests: Int?
    /// How text chats sound to me when I chose nothing: `all` or `mentions`, as it was when I joined;
    /// nil from an older server.
    public var default_notify: String?
    /// I may write here only once I accept its rules.
    public var mustAcceptRules: Bool { !(rules ?? "").isEmpty && !rules_accepted }
    /// The roles I may take or drop myself.
    public var rolesToTake: [SpaceRole] { roles.filter(\.self_assignable) }

    public init(id: String, kind: String = "community", title: String, about: String = "", photo: String? = nil, public_name: String? = nil, owner_id: String = "",
                member_count: Int = 0, pts: String = "0", role: String = "member", rights: Int = 0, my_roles: [String] = [], roles: [SpaceRole] = [],
                everyone: SpaceRole? = nil, sections: [SpaceSection] = [], nickname: String? = nil, notify: String? = nil, suppress_all: Bool = false,
                suppress_roles: Bool = false, timeout_until: Double? = nil, is_muted: Bool = false) {
        self.id = id; self.kind = kind; self.title = title; self.about = about; self.photo = photo; self.public_name = public_name; self.owner_id = owner_id
        self.member_count = member_count; self.pts = pts; self.role = role; self.rights = rights; self.my_roles = my_roles; self.roles = roles
        self.everyone = everyone; self.sections = sections; self.nickname = nickname; self.notify = notify; self.suppress_all = suppress_all
        self.suppress_roles = suppress_roles; self.timeout_until = timeout_until; self.is_muted = is_muted
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = c.value(.kind, "community"); title = c.value(.title, ""); about = c.value(.about, ""); photo = c.optional(.photo)
        public_name = c.optional(.public_name); owner_id = c.value(.owner_id, ""); member_count = c.value(.member_count, 0); pts = c.value(.pts, "0")
        role = c.value(.role, "member"); rights = c.value(.rights, 0); my_roles = c.value(.my_roles, []); roles = c.value(.roles, [])
        everyone = c.optional(.everyone); sections = c.value(.sections, []); nickname = c.optional(.nickname); notify = c.optional(.notify)
        suppress_all = c.value(.suppress_all, false); suppress_roles = c.value(.suppress_roles, false)
        timeout_until = (c.optional(.timeout_until) as Double?).flatMap { $0 > 0 ? $0 : nil }; is_muted = c.value(.is_muted, false)
        online = c.optional(.online)
        rules = (c.optional(.rules) as String?).flatMap { $0.isEmpty ? nil : $0 }; rules_accepted = c.value(.rules_accepted, true); automod = c.optional(.automod)
        pending_requests = c.optional(.pending_requests); default_notify = c.optional(.default_notify)
        // The server that says what was written last counts the unread as well; an older one gives neither.
        if !sections.contains(where: { $0.unread_count > 0 || $0.last_at != nil }) {
            for index in sections.indices { sections[index].uncounted = true }
        }
    }

    public var isCommunity: Bool { kind == "community" }
    public var isOwner: Bool { role == "owner" }
    /// What leaving means: an owner hands it over, and the last one in it deletes it.
    public var leaveNote: String {
        if isOwner { return member_count == 1 ? Strings.Space.deleteNoteChannelsFinal : Strings.Space.leaveOwnerNote }
        return public_name != nil ? Strings.Space.leavePublicNote : Strings.Space.leavePrivateNote
    }
    /// How its text chats sound to me: what I chose, else what joining gave me, else by its size, as the server decides.
    public var notifyLevel: String { notify ?? default_notify ?? (member_count <= 100 ? "all" : "mentions") }
    /// What «as the community» means for a chat: announcements are all heard and voice rooms' chats are not, unless I chose otherwise.
    public func inheritedNotify(_ section: SpaceSection) -> String {
        notify ?? (section.isFeed ? "all" : section.isVoice ? "none" : notifyLevel)
    }
    /// How one of its chats sounds to me now.
    public func notifyLevel(_ section: SpaceSection) -> String { section.notify ?? inheritedNotify(section) }
    /// I may not write, react or vote until then (Unix seconds).
    public func timeout(at now: Double) -> Double? { timeout_until.flatMap { $0 > now ? $0 : nil } }
    public func section(_ id: String) -> SpaceSection? { sections.first { $0.id == id && !$0.isCategory } }
    /// May change the community's name, photo, description or link.
    public var canEdit: Bool { SpaceRights.has(rights, SpaceRights.manageSpace) }
    public var canInvite: Bool { SpaceRights.has(rights, SpaceRights.invite) }
    /// May create, change and delete its channels.
    public var canManageSections: Bool { SpaceRights.has(rights, SpaceRights.changeInfo) }
    public var canManageRoles: Bool { isCommunity && SpaceRights.has(rights, SpaceRights.addAdmins) }
    /// A channel's permissions take both (the server's rule).
    public var canEditPermissions: Bool { canManageSections && canManageRoles }
    /// The place of my highest role (the hierarchy); the owner stands above every role.
    public var myTop: Int { isOwner ? Int.max : roles.filter { my_roles.contains($0.id) }.map(\.position).max() ?? 0 }
    /// A role I may change: one below my highest; «@все», whoever manages roles.
    public func canEdit(_ role: SpaceRole) -> Bool { canManageRoles && (role.id == id || role.position < myTop) }
    /// A new role goes just above «@все»: someone with no role of their own above it may not add one.
    public var canAddRole: Bool { canManageRoles && myTop > 1 }
    /// Rights I may give a role or a channel: those I have; the owner and an admin, any.
    public func mayGrant(_ bits: Int) -> Bool { rights == SpaceRights.all || bits & rights == bits }
    public func role(_ id: String) -> SpaceRole? { id == self.id ? everyone : roles.first { $0.id == id } }
    public func category(_ id: String?) -> SpaceSection? { id.flatMap { c in sections.first { $0.id == c && $0.isCategory } } }
    /// Any category or channel, by its id.
    public func item(_ id: String) -> SpaceSection? { sections.first { $0.id == id } }
}

/// One of the seven author colours (`UIAvatarView`'s: a role's colour is 0–6), their names as a picker says them.
public enum SpaceRoleColors {
    public static var names: [String] { [Strings.Color.red, Strings.Color.orange, Strings.Color.purple, Strings.Color.green, Strings.Color.teal, Strings.Color.blue, Strings.Color.pink] }
}

/// A community's row among the chats, from `list`.
public struct SpaceSummary: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var photo: String?
    public var pts: String
    /// Something unread in a channel the reader hears.
    public var unread: Bool
    public var unread_mentions: Int
    public var last_at: Double?
    public var last_text: String?
    /// The channel the last message is in, by its name.
    public var last_section: String?
    public var last_sender_id: String?
    public var last_sender_name: String?
    public var is_muted: Bool
    public var is_pinned: Bool
    public var member_count: Int
    public var rights: Int
    /// How many are in the voice channels the reader sees.
    public var voice_people: Int
    /// In the reader's archive, as a chat can be.
    public var is_archived: Bool
    /// Requests to join that wait, for those who decide them.
    public var pending_requests: Int? = nil

    public init(id: String, title: String, photo: String? = nil, pts: String = "0", unread: Bool = false, unread_mentions: Int = 0, last_at: Double? = nil,
                last_text: String? = nil, last_section: String? = nil, last_sender_id: String? = nil, last_sender_name: String? = nil, is_muted: Bool = false,
                is_pinned: Bool = false, member_count: Int = 0, rights: Int = 0, voice_people: Int = 0, is_archived: Bool = false) {
        self.id = id; self.title = title; self.photo = photo; self.pts = pts; self.unread = unread; self.unread_mentions = unread_mentions
        self.last_at = last_at; self.last_text = last_text; self.last_section = last_section; self.last_sender_id = last_sender_id
        self.last_sender_name = last_sender_name; self.is_muted = is_muted; self.is_pinned = is_pinned; self.member_count = member_count; self.rights = rights
        self.voice_people = voice_people; self.is_archived = is_archived
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = c.value(.title, ""); photo = c.optional(.photo); pts = c.value(.pts, "0"); unread = c.value(.unread, false)
        unread_mentions = c.value(.unread_mentions, 0); last_at = c.optional(.last_at); last_text = c.optional(.last_text)
        last_section = c.optional(.last_section); last_sender_id = c.optional(.last_sender_id); last_sender_name = c.optional(.last_sender_name)
        is_muted = c.value(.is_muted, false); is_pinned = c.value(.is_pinned, false); member_count = c.value(.member_count, 0); rights = c.value(.rights, 0)
        voice_people = c.value(.voice_people, 0); is_archived = c.value(.is_archived, false); pending_requests = c.optional(.pending_requests)
    }
}

/// A public community or channel before joining it (`space_resolve`).
/// A chat or voice room of a public community as a newcomer sees it before joining: «@все» may see it; a room says how many
/// are in it, not who.
public struct SpacePreviewSection: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var name: String
    public var category: String?
    public var voice_people: Int
    public init(id: String, kind: String, name: String, category: String? = nil, voice_people: Int = 0) {
        self.id = id; self.kind = kind; self.name = name; self.category = category; self.voice_people = voice_people
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = c.value(.kind, "text"); name = c.value(.name, ""); category = c.optional(.category); voice_people = c.value(.voice_people, 0)
    }
    public var isVoice: Bool { kind == "voice" }
}

public struct SpacePreview: Codable, Equatable, Sendable {
    public var space_id: String
    public var kind: String
    public var title: String
    public var about: String
    public var photo: String?
    public var public_name: String
    public var member_count: Int
    public var member: Bool
    /// What is inside, from servers that tell it; an older one leaves them empty.
    public var sections: [SpacePreviewSection]
    public var online: Int?
    public init(space_id: String, kind: String = "community", title: String, about: String = "", photo: String? = nil, public_name: String, member_count: Int = 0,
                member: Bool = false, sections: [SpacePreviewSection] = [], online: Int? = nil) {
        self.space_id = space_id; self.kind = kind; self.title = title; self.about = about; self.photo = photo; self.public_name = public_name
        self.member_count = member_count; self.member = member; self.sections = sections; self.online = online
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        space_id = try c.decode(String.self, forKey: .space_id)
        kind = c.value(.kind, "community"); title = c.value(.title, ""); about = c.value(.about, ""); photo = c.optional(.photo)
        public_name = c.value(.public_name, ""); member_count = c.value(.member_count, 0); member = c.value(.member, false)
        sections = c.value(.sections, []); online = c.optional(.online)
    }
}

/// A member as everyone in the community names them.
public struct SpaceMember: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var username: String?
    public var mobile_account_id: String?
    public var role: String
    public var roles: [String]
    public var nickname: String?
    public var joined_at: Double?
    public var timeout_until: Double?
    /// A bot, and whether it gets every message of the community's chats.
    public var is_bot: Bool?
    public var reads_all: Bool?
    public var isBot: Bool { is_bot == true }
    public init(id: String, name: String, username: String? = nil, mobile_account_id: String? = nil, role: String = "member", roles: [String] = [],
                nickname: String? = nil, joined_at: Double? = nil, timeout_until: Double? = nil) {
        self.id = id; self.name = name; self.username = username; self.mobile_account_id = mobile_account_id; self.role = role; self.roles = roles
        self.nickname = nickname; self.joined_at = joined_at; self.timeout_until = timeout_until
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = c.value(.name, ""); username = c.optional(.username); mobile_account_id = c.optional(.mobile_account_id); role = c.value(.role, "member")
        roles = c.value(.roles, []); nickname = c.optional(.nickname); joined_at = c.optional(.joined_at)
        timeout_until = (c.optional(.timeout_until) as Double?).flatMap { $0 > 0 ? $0 : nil }
        is_bot = c.optional(.is_bot); reads_all = c.optional(.reads_all)
    }
}

public struct SpaceMembersPage: Decodable, Equatable, Sendable {
    public var members: [SpaceMember]
    public var next_cursor: String?
    public var count: Int
    public init(members: [SpaceMember], next_cursor: String? = nil, count: Int = 0) { self.members = members; self.next_cursor = next_cursor; self.count = count }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        members = c.value(.members, []); next_cursor = (c.optional(.next_cursor) as String?).flatMap { $0.isEmpty ? nil : $0 }; count = c.value(.count, 0)
    }
    private enum CodingKeys: String, CodingKey { case members, next_cursor, count }
}

extension Space {
    /// A member's place in the hierarchy: their highest role; the owner above every role.
    public func top(_ member: SpaceMember) -> Int {
        member.role == "owner" ? Int.max : roles.filter { member.roles.contains($0.id) }.map(\.position).max() ?? 0
    }
    /// An administrator is not timed out (the server's rule).
    public func isAdmin(_ member: SpaceMember) -> Bool {
        member.role == "owner" || (roles.filter { member.roles.contains($0.id) } + [everyone].compactMap { $0 }).contains { SpaceRights.has($0.permissions, SpaceRights.admin) }
    }
    /// I may act on this member: they are not the owner and their highest role is below mine.
    public func outranks(_ member: SpaceMember) -> Bool { member.role != "owner" && (isOwner || top(member) < myTop) }
}

/// A community's channels as its page shows them: those outside any category first, then each category with its own.
public struct SpaceGroup: Equatable, Sendable {
    public var category: SpaceSection?
    public var sections: [SpaceSection]
}

public enum SpaceLayout {
    public static func groups(_ space: Space) -> [SpaceGroup] {
        let categories = space.sections.filter(\.isCategory)
        let channels = space.sections.filter { !$0.isCategory }
        let known = Set(categories.map(\.id))
        let loose = channels.filter { $0.category_id.map { !known.contains($0) } ?? true }
        var out: [SpaceGroup] = []
        if !loose.isEmpty { out.append(SpaceGroup(category: nil, sections: loose)) }
        for category in categories { out.append(SpaceGroup(category: category, sections: channels.filter { $0.category_id == category.id })) }
        return out
    }

    /// A channel of a community as the chat screens open it: a chat of many people (`kind: section`), titled by the channel and
    /// the community. Unread by a server that does not count, it has one until its first page says how many came after the cursor.
    public static func conversation(_ space: Space, _ section: SpaceSection) -> Conversation {
        var c = Conversation(id: section.id, peer_id: "", name: section.name, unread: section.unread ? max(1, section.unread_count) : 0, is_pinned: false,
                             is_muted: section.is_muted || space.is_muted, is_archived: false, marked_unread: false)
        c.last_id = section.last_id; c.read_id = section.read_id; c.kind = "section"; c.member_count = space.member_count; c.role = space.role
        c.rights = section.rights; c.unread_mentions = section.unread_mentions; c.photo = space.photo
        c.slow_mode = section.slow_mode > 0 ? section.slow_mode : nil
        c.restricted = space.timeout_until.map { _ in true }; c.restricted_until = space.timeout_until
        c.space_id = space.id; c.spaceTitle = space.title; c.sectionKind = section.kind
        return c
    }
}

/// Public names: `zeyt.me/c/<имя>`, 5–32 latin letters, digits and «_».
public enum SpaceName {
    public static func valid(_ name: String) -> Bool {
        (5...32).contains(name.count) && name.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }
    }
    /// The name in what someone typed or pasted: the name itself, `@имя` or the whole address; nil when it is none.
    public static func parse(_ text: String) -> String? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["https://", "http://", "www."] where t.hasPrefix(prefix) { t.removeFirst(prefix.count) }
        for host in Brand.linkHosts where t.hasPrefix(host + "/c/") { t.removeFirst(host.count + 3); break }
        if t.hasPrefix("@") { t.removeFirst() }
        while t.hasSuffix("/") { t.removeLast() }
        return valid(t) ? t : nil
    }
    /// The name in a link that opens the app, `https://zeyt.me/c/<имя>` or an earlier host (Universal Links, a tap in a
    /// chat); nil for any other address. A bare name or `@имя` is something typed, not a link.
    public static func link(_ text: String) -> String? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", Brand.isLinkHost(url.host) else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2, parts[0] == "c" else { return nil }
        let name = parts[1].lowercased()
        return valid(name) ? name : nil
    }
    public static func url(_ name: String) -> String { "https://\(Brand.links)/c/\(name)" }
}
