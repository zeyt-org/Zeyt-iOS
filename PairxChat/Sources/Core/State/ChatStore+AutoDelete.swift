import Foundation

/// A chat's auto-delete timers: off, a day, a week, a month.
public enum AutoDelete {
    public static var options: [(seconds: Int, title: String)] { [(0, Strings.Profile.off), (86_400, Strings.Restrict.day), (604_800, Strings.Restrict.week), (2_592_000, Strings.Restrict.month)] }
    public static let seconds = Set(options.map(\.seconds))
    public static func title(_ seconds: Int?) -> String { options.first { $0.seconds == (seconds ?? 0) }?.title ?? Strings.AutoDelete.days((seconds ?? 0) / 86_400) }
    /// «через день», «через неделю», «через месяц».
    public static func span(_ seconds: Int) -> String {
        switch seconds { case 86_400: return Strings.AutoDelete.day; case 604_800: return Strings.AutoDelete.week; case 2_592_000: return Strings.AutoDelete.month; default: return Strings.AutoDelete.days(seconds / 86_400) }
    }
    /// Shown here: the message's timer ran out; the server takes it away for everyone within half a minute.
    public static func gone(_ expiresAt: Double?, now: Double = Date().timeIntervalSince1970) -> Bool { expiresAt.map { $0 <= now } ?? false }
}

/// In a personal chat either side sets the timer; in a group those who may change its profile. Messages sent after go with
/// their end (`expires_at`); the server erases them then for everyone, and the screen stops showing them at once.
/// Port of ChatStoreAutoDelete.kt.
extension ChatStore {
    public var autoDeleteSupported: Bool { client.supports("auto_delete") || demo != nil }

    /// Sets a chat's timer, 0 turning it off; the chat says so with a service message.
    public func setAutoDelete(_ conversation: String, seconds: Int) async throws {
        try await changeRow(conversation, \.auto_delete, to: seconds > 0 ? seconds : nil, op: "auto_delete", ["conversation_id": conversation, "seconds": seconds])
    }

    /// From the open chat's profile.
    public func changeAutoDelete(_ seconds: Int) {
        guard let chat = selected, AutoDelete.seconds.contains(seconds) else { return }
        guard connected else { setError(Strings.Store.waitConnection); return }
        guard (chat.auto_delete ?? 0) != seconds else { return }
        Task { [weak self] in
            do { try await self?.setAutoDelete(chat.id, seconds: seconds) }
            catch { self?.stepFailed(error, in: chat.id, or: Strings.AutoDelete.failed) }
        }
    }
}
