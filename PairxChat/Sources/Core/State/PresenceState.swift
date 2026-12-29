import Foundation

/// Whether the peer of a personal conversation is in the app, or when they last were.
public struct Presence: Equatable, Sendable {
    public var online: Bool
    /// Unix seconds of the last visit; nil while online, hidden or unknown.
    public var seenAt: Double?
    /// The app they have open while online.
    public var activity: AppActivity?
    public init(online: Bool, seenAt: Double? = nil, activity: AppActivity? = nil) { self.online = online; self.seenAt = seenAt; self.activity = activity }
}

/// Live `presence` frames laid over the values the conversation list carried.
/// The server sends presence only to people allowed to see it, so absence means "not shown".
public struct PresenceState {
    /// A list answer may have been composed before a frame that arrived first; such a frame outlives it.
    public static let fresh: TimeInterval = 10
    /// A visit that ends and starts again within this time is not shown as ended: a server release moves the peer's
    /// socket to the next instance.
    public static let settle: TimeInterval = 5
    private var live: [String: (presence: Presence, at: Date)] = [:]
    private var leaving: [String: Date] = [:]
    public init() {}

    public mutating func received(user: String, online: Bool, seenAt: Double?, now: Date, activity: AppActivity? = nil) {
        // Only a visit seen live settles; a hidden presence (no time) goes at once.
        if online || seenAt == nil { leaving[user] = nil } else if live[user]?.presence.online == true { leaving[user] = now }
        live[user] = (Presence(online: online, seenAt: online ? nil : seenAt, activity: online ? activity?.shown : nil), now)
    }
    /// A new conversation list was applied: it replaces everything it can be newer than.
    public mutating func listed(now: Date) {
        live = live.filter { now.timeIntervalSince($0.value.at) < Self.fresh }
    }
    /// What was heard live, without when.
    var known: [String: Presence] { live.mapValues(\.presence) }
    public mutating func reset() { live.removeAll(); leaving.removeAll() }

    public func of(_ conversation: Conversation, now: Date = Date()) -> Presence? {
        guard !conversation.is_saved, !conversation.blocked, !conversation.peer_id.isEmpty else { return nil }
        if let left = leaving[conversation.peer_id], now.timeIntervalSince(left) < Self.settle, live[conversation.peer_id]?.presence.online == false {
            return Presence(online: true)
        }
        if let item = live[conversation.peer_id] { return item.presence.online || item.presence.seenAt != nil ? item.presence : nil }
        guard let online = conversation.peer_online else { return nil }
        if online { return Presence(online: true, activity: conversation.peer_activity?.shown) }
        return conversation.peer_seen_at.map { Presence(online: false, seenAt: $0) }
    }

    /// The line of `text` says they are here now: «в сети», or the app they have open.
    public static func isOnline(_ line: String?) -> Bool { line == Strings.Presence.online || line?.hasPrefix(Strings.Presence.inAppPrefix) == true }

    /// «в сети» or «в приложении «Пати»», «был(а) в 14:32», «был(а) вчера в 14:32», «был(а) 5 октября в 14:32», «был(а)».
    public static func text(_ presence: Presence?, now: Date, calendar: Calendar = .current) -> String? {
        guard let presence else { return nil }
        if presence.online { return presence.activity.map { Strings.Presence.inApp($0.name) } ?? Strings.Presence.online }
        guard let seenAt = presence.seenAt else { return nil }
        let seen = Date(timeIntervalSince1970: seenAt)
        if now.timeIntervalSince(seen) < 60 { return Strings.Presence.justNow }
        let format = DateFormatter()
        format.calendar = calendar; format.timeZone = calendar.timeZone; format.locale = AppLanguage.locale
        format.dateFormat = "HH:mm"
        let time = format.string(from: seen)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: seen), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return Strings.Presence.seenAt(time) }
        if days == 1 { return Strings.Presence.seenYesterday(time) }
        if calendar.component(.year, from: seen) == calendar.component(.year, from: now) {
            format.dateFormat = "d MMMM"
            return Strings.Presence.seenDateAt(format.string(from: seen), time)
        }
        format.dateFormat = "dd.MM.yyyy"
        return Strings.Presence.seenDate(format.string(from: seen))
    }
}
