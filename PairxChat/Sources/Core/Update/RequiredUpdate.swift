import Foundation

/// The mandatory update. The app says its version with every request (`X-Zeyt-App-Version`); the accounts service refuses a
/// chat ticket to a build older than the one it requires (426, `update_required`) and, for a week before that day,
/// gives the ticket with `update {version, by}`. Sign-in and the session never depend on the version.
public enum RequiredUpdate {
    public static let header = "X-Zeyt-App-Version"
    /// The status of a refused chat ticket.
    public static let status = 426
    public static let required = Notification.Name("zeyt.update.required")
    public static let warned = Notification.Name("zeyt.update.warned")

    /// This version stops working at `by`.
    public struct Warning: Equatable, Sendable {
        public let version: String
        public let by: Date
        public init(version: String, by: Date) { self.version = version; self.by = by }
    }

    /// The warning of a ticket reply, if it carries one.
    public static func warning(_ reply: [String: Any]) -> Warning? {
        guard let update = reply["update"] as? [String: Any], let version = update["version"] as? String, !version.isEmpty,
              let by = (update["by"] as? NSNumber)?.doubleValue, by > 0 else { return nil }
        return Warning(version: version, by: Date(timeIntervalSince1970: by))
    }

    private static let warnedKey = "zeyt.update.warned"
    /// The warning closes, and comes back the next day: once in a calendar day, until the update or the day itself.
    public static func shouldWarn(now: Date = Date(), calendar: Calendar = .current, defaults: UserDefaults = .standard) -> Bool {
        guard let last = defaults.object(forKey: warnedKey) as? Date else { return true }
        return !calendar.isDate(last, inSameDayAs: now)
    }
    public static func markWarned(now: Date = Date(), defaults: UserDefaults = .standard) { defaults.set(now, forKey: warnedKey) }
}
