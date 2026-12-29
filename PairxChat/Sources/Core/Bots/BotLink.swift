import Foundation

/// A bot's link: `https://zeyt.me/<bot_username>?start=<param>` (or an earlier
/// host, Brand.linkHosts). It opens the bot's chat; with `start`, «Начать» there sends `/start <param>`.
public enum BotLink {
    public struct Target: Equatable, Sendable {
        public var bot: String
        public var start: String?
    }

    /// The bot's name: one path segment, a username as Zeyt's bots have them (4–32 of `A-Za-z0-9_`, ending in «bot», or the official «Bots»), so
    /// no other address of the links' host (`/join/…`, `/c/…`, `/app/…`) is taken for one. A `start` that is not 1–64 of
    /// `A-Za-z0-9_-` is dropped: the chat still opens.
    public static func parse(_ url: URL) -> Target? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", Brand.isLinkHost(url.host) else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 1 else { return nil }
        let name = String(parts[0])
        // A bot's name ends in «bot»; the official @Bots is the one without it.
        guard (4...32).contains(name.count), name.lowercased().hasSuffix("bot") || name.lowercased() == "bots",
              name.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_") }) else { return nil }
        let start = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "start" }?.value
        return Target(bot: name, start: start.flatMap { validStart($0) ? $0 : nil })
    }

    static func validStart(_ value: String) -> Bool {
        (1...64).contains(value.count) && value.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") }
    }
}
