import Foundation

/// A group's slow mode: a member sends once in the
/// interval; admins and the owner are not held.
public enum SlowMode {
    public static var options: [(seconds: Int, title: String)] { [(0, Strings.Slow.off), (10, Strings.Slow.s10), (30, Strings.Slow.s30), (60, Strings.Slow.m1), (300, Strings.Slow.m5), (900, Strings.Slow.m15), (3600, Strings.Slow.h1)] }
    /// «раз в 10 секунд», «раз в минуту», «раз в 5 минут», «раз в час».
    public static func span(_ seconds: Int) -> String {
        switch seconds {
        case 10: return Strings.Slow.span10s
        case 30: return Strings.Slow.span30s
        case 60: return Strings.Slow.spanMinute
        case 300: return Strings.Slow.span5m
        case 900: return Strings.Slow.span15m
        case 3600: return Strings.Slow.spanHour
        default: return Strings.Slow.seconds(seconds)
        }
    }
    /// Slow mode holds me in this group: I am a member, not an admin.
    /// In a community's channel it does not hold who may delete messages or manage channels.
    public static func holds(_ c: Conversation) -> Bool {
        guard (c.slow_mode ?? 0) > 0 else { return false }
        if c.isGroup { return c.role == "member" }
        if c.isSection { return !GroupRights.has(c.rights, GroupRights.deleteMessages) && !GroupRights.has(c.rights, GroupRights.changeInfo) }
        return false
    }
    /// What the empty field says while slow mode holds me.
    public static func hint(_ c: Conversation) -> String? { holds(c) ? Strings.Slow.hint(span(c.slow_mode ?? 0)) : nil }
    /// Seconds before I may send again, or nil when I may now.
    public static func wait(_ c: Conversation, now: Double) -> Int? {
        guard holds(c), let until = c.slow_mode_until else { return nil }
        let left = Int((until - now).rounded(.up))
        return left > 0 ? left : nil
    }
    /// «42 с», «4 мин 10 с», «5 мин».
    public static func left(_ seconds: Int) -> String {
        if seconds < 60 { return Strings.Slow.seconds(seconds) }
        return seconds % 60 == 0 ? Strings.Slow.minutes(seconds / 60) : Strings.Slow.minutesSeconds(seconds / 60, seconds % 60)
    }
}

/// Those who may change the group set it in «Разрешения»; a member then sends once in the interval. The server refuses an
/// early message; the app says so first and keeps the draft, and knows from the list (`slow_mode_until`) and its own sends
/// when the member may write again. Port of ChatStoreSlowMode.kt.
extension ChatStore {
    public var slowModeSupported: Bool { client.supports("slow_mode") || demo != nil }

    /// Sets a group's slow mode, 0 turning it off.
    public func setSlowMode(_ conversation: String, seconds: Int) async throws {
        try await changeRow(conversation, \.slow_mode, to: seconds > 0 ? seconds : nil, op: "group_edit", ["conversation_id": conversation, "slow_mode": seconds])
        if let index = conversations.firstIndex(where: { $0.id == conversation }), conversations[index].slow_mode == nil { conversations[index].slow_mode_until = nil }
    }

    /// Before a send: false, with the reason on screen, while slow mode still holds me in this group.
    func slowModeAllows(_ chat: Conversation, now: Double = Date().timeIntervalSince1970) -> Bool {
        let current = conversations.first { $0.id == chat.id } ?? chat
        // One sent and still being made ready is the one the interval allows.
        if SlowMode.holds(current), awaitingTurn.contains(where: { $0.conversation == chat.id && isPreparing($0) }) { setError(SlowMode.hint(current) ?? ""); return false }
        guard let wait = SlowMode.wait(current, now: now) else { return true }
        setError(Strings.Slow.wait(SlowMode.left(wait)))
        return false
    }

    /// After a send: slow mode holds me for its interval from now, until the list says otherwise.
    func slowModeSent(_ chat: String, now: Double = Date().timeIntervalSince1970) {
        // A community's channel is no row of the list.
        if let section = known(chat), section.isSection {
            guard SlowMode.holds(section) else { return }
            sectionSlowUntil[chat] = now + Double(section.slow_mode ?? 0)
            if let open = chosen, open.id == chat { chosen = slowed(open) }
            return
        }
        guard let index = conversations.firstIndex(where: { $0.id == chat }), SlowMode.holds(conversations[index]) else { return }
        conversations[index].slow_mode_until = now + Double(conversations[index].slow_mode ?? 0)
    }

    /// A community's channel with the end of my wait there: its community's page does not tell it.
    func slowed(_ chat: Conversation) -> Conversation {
        guard chat.isSection else { return chat }
        var chat = chat; chat.slow_mode_until = sectionSlowUntil[chat.id]; return chat
    }
}
