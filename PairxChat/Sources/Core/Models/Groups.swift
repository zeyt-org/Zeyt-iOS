import Foundation

/// The rights bitmask of.
public enum GroupRights {
    public static let send = 1, media = 2, invite = 4, pin = 8, changeInfo = 16, deleteMessages = 32, ban = 64, addAdmins = 128
    /// What an ordinary member may be allowed.
    public static let memberMask = send | media | invite | pin | changeInfo
    public static let all = 255
    /// What a new admin may do: everything but appointing admins.
    public static let adminDefaults = changeInfo | deleteMessages | ban | invite | pin
    /// Start, end and moderate the group's video chats; an admin right, never a member's.
    public static let manageCalls = 256
    public static func has(_ rights: Int?, _ right: Int) -> Bool { (rights ?? 0) & right == right }
    /// Owner and admins, as the gateway decides, until `manageCalls` reaches the rights editor.
    public static func canManageCalls(role: String?, rights: Int?) -> Bool { role == "owner" || role == "admin" }
    /// Who pins a message for everyone: in a group those with PIN, in a personal dialog either person.
    /// A community's chat as a group: by its right (SpaceRights.pin is the same bit).
    public static func canPin(_ c: Conversation) -> Bool { !c.blocked && (!c.isShared || has(c.rights, pin)) }
}

/// Personal restrictions in words.
public enum RestrictionText {
    /// The rights a restriction can take, with their names, in the order the screens list them.
    public static var rights: [(right: Int, title: String)] { [
        (GroupRights.send, Strings.Rights.send), (GroupRights.media, Strings.Rights.media), (GroupRights.invite, Strings.Rights.invite),
        (GroupRights.pin, Strings.Rights.pin), (GroupRights.changeInfo, Strings.Rights.changeInfo),
    ] }
    /// The terms offered; nil is «Навсегда».
    public static var terms: [(title: String, seconds: TimeInterval?)] { [
        (Strings.Restrict.day, 86_400), (Strings.Restrict.week, 7 * 86_400), (Strings.Restrict.month, 30 * 86_400), (Strings.Restrict.forever, nil),
    ] }

    /// Why the composer is closed in a group, or nil when the reader may write.
    public static func composer(_ c: Conversation, now: Date = Date(), calendar: Calendar = .current) -> String? {
        if c.isSection { return section(c, now: now, calendar: calendar) }
        guard c.isGroup, !GroupRights.has(c.rights, GroupRights.send) else { return nil }
        guard c.restricted == true else { return Strings.Restrict.adminsOnly }
        guard let until = c.restricted_until else { return Strings.Restrict.youBanned }
        return Strings.Restrict.youBannedUntil + term(Date(timeIntervalSince1970: until), now: now, calendar: calendar)
    }
    /// A community's channel: a timeout and until when, or a channel the reader only reads.
    private static func section(_ c: Conversation, now: Date, calendar: Calendar) -> String? {
        guard !GroupRights.has(c.rights, GroupRights.send) else { return nil }
        if c.restricted == true, let until = c.restricted_until, until > now.timeIntervalSince1970 {
            return Strings.Restrict.modsBannedUntil + term(Date(timeIntervalSince1970: until), now: now, calendar: calendar)
        }
        // Said as what happens here, not as a refusal: someone new reads it before anything else in the channel.
        return c.sectionKind == "feed" ? Strings.Restrict.feedOnly : Strings.Restrict.organisersOnly
    }
    /// «до 18:00» today, «до завтра, 18:00», «до 21 октября, 18:00», with the year when it is not this one.
    public static func term(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = DateFormatter(); time.locale = AppLanguage.locale; time.calendar = calendar; time.timeZone = calendar.timeZone
        time.dateFormat = "HH:mm"
        if calendar.isDate(date, inSameDayAs: now) { return Strings.Restrict.until + time.string(from: date) }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return Strings.Restrict.untilTomorrow + time.string(from: date) }
        let day = DateFormatter(); day.locale = time.locale; day.calendar = calendar; day.timeZone = calendar.timeZone
        day.dateFormat = calendar.component(.year, from: date) == calendar.component(.year, from: now) ? "d MMMM" : "d MMMM yyyy"
        return Strings.Restrict.until + day.string(from: date) + ", " + time.string(from: date)
    }
    /// A restriction in a list: what was taken, and until when. «Без сообщений, без медиа · до 18:00».
    public static func summary(keeps: Int, allowed: Int, until: Double?, now: Date = Date(), calendar: Calendar = .current) -> String {
        let taken = rights.filter { allowed & $0.right != 0 && keeps & $0.right == 0 }.map(\.right)
        let words: [Int: String] = [GroupRights.send: Strings.Restrict.noMessages, GroupRights.media: Strings.Restrict.noMedia, GroupRights.invite: Strings.Restrict.noInvites,
                                    GroupRights.pin: Strings.Restrict.noPins, GroupRights.changeInfo: Strings.Restrict.noInfo]
        var what = taken.compactMap { words[$0] }.joined(separator: ", ")
        // Nothing specific taken: the state, not a gendered «ограничен(а)».
        if what.isEmpty { what = Strings.Restrict.some }
        what = what.prefix(1).uppercased() + what.dropFirst()
        return what + " · " + (until.map { term(Date(timeIntervalSince1970: $0), now: now, calendar: calendar) } ?? Strings.Restrict.foreverLower)
    }
}

/// A chat's pinned message: what the bar over the chat shows and where it leads.
public struct PinnedMessage: Codable, Equatable, Sendable {
    public var id: String
    public var text: String
    public init(id: String, text: String) { self.id = id; self.text = text }
}

/// A service message of a group: who did what. The client words it (`ServiceText`).
public struct ServiceAction: Codable, Equatable, Sendable {
    public var type: String
    public var title: String?
    public var users: [String]?
    public var user: String?
    public var role: String?
    /// The people it is about, named as the reader may see them; filled by the server.
    public var names: [String: String]?
    /// `photo`: the group's photo was removed rather than changed.
    public var removed: Bool?
    /// `pin`: the message that was pinned.
    public var message_id: String?
    /// `join`: through a link, or approved on request (`users` then names the people let in).
    public var via: String?
    /// `pin`: pinned without a notification.
    public var silent: Bool?
    /// `call` in a personal chat, `video_chat` and `video_chat_end` in a group: the call it records.
    public var call: CallRecord?
    /// `auto_delete`: the chat's new timer in seconds, 0 when it was turned off.
    public var seconds: Int?
    /// `bot_token` in @Bots: the one-time ticket `bot_token_reveal` takes, and the bot
    /// whose token it shows. The token itself is never in the message.
    public var ticket: String?
    public var bot_username: String?
    public init(type: String, title: String? = nil, users: [String]? = nil, user: String? = nil, role: String? = nil, names: [String: String]? = nil, removed: Bool? = nil,
                message_id: String? = nil, via: String? = nil, call: CallRecord? = nil, seconds: Int? = nil) {
        self.type = type; self.title = title; self.users = users; self.user = user; self.role = role; self.names = names; self.removed = removed
        self.message_id = message_id; self.via = via; self.call = call; self.seconds = seconds
    }
}

/// How a service message reads. Names of the people it is about come with the action from the
/// server, or from `names` (the group's members the screen knows); unknown ones are counted instead.
public enum ServiceText {
    /// `quote`: what the pinned message says, when the screen has it.
    public static func describe(_ action: ServiceAction, actor: String?, actorID: String, selfID: String = "", names known: [String: String] = [:],
                                quote: String? = nil) -> String {
        let names = known.merging(action.names ?? [:]) { _, server in server }
        let me = !selfID.isEmpty && actorID == selfID
        let who = me ? Strings.Chat.you : (actor?.isEmpty == false ? actor! : Strings.ChatSearch.member)
        func person(_ id: String?) -> String {
            guard let id else { return Strings.Service.aMember }
            if !selfID.isEmpty && id == selfID { return Strings.Service.youObject }
            return names[id] ?? Strings.Service.aMember
        }
        func people(_ ids: [String]) -> String {
            let known = ids.compactMap { id in id == selfID && !selfID.isEmpty ? Strings.Service.youObject : names[id] }
            if known.count == ids.count, !known.isEmpty { return known.joined(separator: ", ") }
            return ids.count == 1 ? Strings.Service.aMember : Strings.Service.membersObject(ids.count)
        }
        switch action.type {
        case "create": return me ? Strings.Service.youCreated(action.title ?? "") : Strings.Service.created(who, action.title ?? "")
        case "add": return me ? Strings.Service.youAdded(people(action.users ?? [])) : Strings.Service.added(who, people(action.users ?? []))
        // Approved requests name the people let in; the actor is who approved them.
        case "join" where action.via == "request": return me ? Strings.Service.youAccepted(people(action.users ?? [])) : Strings.Service.accepted(who, people(action.users ?? []))
        case "join" where action.via == "link": return me ? Strings.Service.youJoinedLink : Strings.Service.joinedLink(who)
        case "join": return me ? Strings.Service.youJoined : Strings.Service.joined(who)
        // The chat's auto-delete timer, in a personal chat as in a group.
        // Nothing is said of a time the server did not name.
        case "auto_delete" where action.seconds == nil: return Strings.Profile.autoDeleteTitle
        case "auto_delete" where action.seconds == 0: return me ? Strings.Service.youAutoDeleteOff : Strings.Service.autoDeleteOff(who)
        case "auto_delete": return me ? Strings.Service.youAutoDeleteOn(AutoDelete.title(action.seconds)) : Strings.Service.autoDeleteOn(who, AutoDelete.title(action.seconds))
        case "remove": return me ? Strings.Service.youRemoved(person(action.user)) : Strings.Service.removed(who, person(action.user))
        case "leave": return me ? Strings.Service.youLeft : Strings.Service.left(who)
        case "title": return me ? Strings.Service.youRenamed(action.title ?? "") : Strings.Service.renamed(who, action.title ?? "")
        case "photo" where action.removed == true: return me ? Strings.Service.youPhotoRemoved : Strings.Service.photoRemoved(who)
        case "photo": return me ? Strings.Service.youPhotoChanged : Strings.Service.photoChanged(who)
        case "pin":
            // «Анна закрепил(а) «Встреча в 10…»», or just the message when it is not on screen.
            let what = quote.map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") }.flatMap { $0.isEmpty ? nil : $0 }
                .map { "«\($0.count > 30 ? String($0.prefix(30)) + "…" : $0)»" } ?? Strings.Service.aMessage
            return me ? Strings.Service.youPinned(what) : Strings.Service.pinned(who, what)
        // A personal chat's record is a call bubble; its line in the chat list is worded here.
        case "call": return action.call.map { CallRecordText.preview($0, outgoing: me) } ?? Strings.Service.call(PreviewMark.call.rawValue)
        case "video_chat": return me ? Strings.Service.youVideoChat : Strings.Service.videoChat(who)
        case "video_chat_end": return Strings.Service.videoChatEnded + (action.call?.duration.map { " · \(CallRecordText.length($0))" } ?? "")
        case "role":
            let target = action.user == selfID && !selfID.isEmpty ? Strings.Chat.you : (action.user.flatMap { names[$0] } ?? Strings.ChatSearch.member)
            switch action.role {
            case "owner": return target == Strings.Chat.you ? Strings.Service.youOwner : Strings.Service.owner(target)
            case "admin": return me ? Strings.Service.youMadeAdmin(person(action.user)) : Strings.Service.madeAdmin(who, person(action.user))
            default: return me ? Strings.Service.youRemovedAdmin(person(action.user)) : Strings.Service.removedAdmin(who, person(action.user))
            }
        // A token's card in @Bots.
        case "bot_token": return Strings.Bots.tokenTitle(action.bot_username ?? "")
        default: return Strings.Service.changed
        }
    }

    public static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let tens = n % 100, ones = n % 10
        if (11...14).contains(tens) { return many }
        if ones == 1 { return one }
        if (2...4).contains(ones) { return few }
        return many
    }
}

/// A member named in a group message: the server notifies them and counts it for them.
/// `offset` and `length` are in UTF-16 code units, as in `NSString`.
public struct Mention: Codable, Equatable, Sendable {
    public var user_id: String
    public var offset: Int
    public var length: Int
    public init(user_id: String, offset: Int, length: Int) { self.user_id = user_id; self.offset = offset; self.length = length }
}

/// A role of a community named in its chat; UTF-16 offsets, as a `Mention`'s.
public struct RoleMention: Codable, Equatable, Sendable {
    public var role_id: String
    public var offset: Int
    public var length: Int
    public init(role_id: String, offset: Int, length: Int) { self.role_id = role_id; self.offset = offset; self.length = length }
}

extension Mention {
    /// A role picked from the suggestions is kept among the names as `role:<id>`.
    public static let rolePrefix = "role:"
    public static func role(_ id: String) -> String { rolePrefix + id }
    /// How a send names it: a member, or a role (`role_id`).
    public var wire: [String: Any] {
        if user_id.hasPrefix(Self.rolePrefix) { return ["role_id": String(user_id.dropFirst(Self.rolePrefix.count)), "offset": offset, "length": length] }
        return ["user_id": user_id, "offset": offset, "length": length]
    }
}

public enum MentionScan {
    /// Where the text names people: every whole occurrence of a token («@ivan», «Иван Петров») picked for a member.
    /// A longer token wins where two overlap; at most 50, as the server accepts.
    public static func find(in text: String, tokens: [String: String]) -> [Mention] {
        let ns = text as NSString
        var found: [Mention] = []
        for (token, user) in tokens.sorted(by: { ($0.key as NSString).length > ($1.key as NSString).length }) where !token.isEmpty {
            var from = 0
            while from < ns.length {
                let range = ns.range(of: token, options: [], range: NSRange(location: from, length: ns.length - from))
                guard range.location != NSNotFound else { break }
                from = range.location + range.length
                guard boundary(ns, before: range.location), boundary(ns, after: from),
                      !found.contains(where: { NSIntersectionRange(NSRange(location: $0.offset, length: $0.length), range).length > 0 }) else { continue }
                found.append(Mention(user_id: user, offset: range.location, length: range.length))
            }
        }
        return Array(found.sorted { $0.offset < $1.offset }.prefix(50))
    }
    private static func word(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return true }
        return CharacterSet.alphanumerics.contains(scalar) || scalar == "_"
    }
    private static func boundary(_ ns: NSString, before index: Int) -> Bool { index == 0 || !word(ns.character(at: index - 1)) }
    private static func boundary(_ ns: NSString, after index: Int) -> Bool { index >= ns.length || !word(ns.character(at: index)) }
}
