import Foundation

/// The reaction picker's emoji (assets/emoji/emoji.tsv): categories and words to find each one by, in
/// Russian and English.
public struct EmojiCatalog: Sendable {
    public struct Group: Sendable, Identifiable, Equatable {
        public let id: Int
        public let title: String
        public let emoji: [String]
    }
    public let groups: [Group]
    private let words: [String: String]

    /// The reactions on the bar over a message; «+» opens the rest (with `reactions_any` on the server).
    public static let quick = ["❤️", "👍", "👎", "😂", "😮", "😢", "🔥"]
    /// What every server takes, the bar without «+».
    public static let basic = ["❤️", "👍", "👎", "😂", "😮", "😢", "🔥", "🎉"]
    /// Different reactions a message can hold (messaging Reactions.kt).
    public static let maxDifferent = 20

    public static func parse(_ text: String) -> EmojiCatalog {
        var groups: [Group] = []
        var title: String?
        var emoji: [String] = []
        var words: [String: String] = [:]
        func close() {
            if let title, !emoji.isEmpty { groups.append(Group(id: groups.count, title: title, emoji: emoji)) }
            emoji = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("@") { close(); title = String(line.dropFirst()); continue }
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard let first = parts.first, title != nil else { continue }
            let value = String(first)
            emoji.append(value)
            if parts.count > 1 { words[value] = parts[1].lowercased() }
        }
        close()
        return EmojiCatalog(groups: groups, words: words)
    }

    /// Emoji whose words contain every word typed. First those named so (the Russian name leads each line, the
    /// English one ends it: «огонь», «fire» → 🔥), then those tagged with exactly that, then by the beginning of a
    /// word, then anywhere; the catalog's order within each.
    public func find(_ query: String) -> [String] {
        let terms = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !terms.isEmpty else { return [] }
        let phrase = terms.joined(separator: " ")
        var ranked: [[String]] = [[], [], [], []]
        for emoji in groups.flatMap(\.emoji) {
            guard let text = words[emoji], terms.allSatisfy({ text.contains($0) }) else { continue }
            let phrases = text.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            let wordsOf = text.split(whereSeparator: { $0 == " " || $0 == "|" || $0 == ":" })
            if phrases.first == phrase || phrases.last == phrase { ranked[0].append(emoji) }
            else if phrases.contains(phrase) { ranked[1].append(emoji) }
            else if terms.allSatisfy({ term in wordsOf.contains { $0.hasPrefix(term) } }) { ranked[2].append(emoji) }
            else { ranked[3].append(emoji) }
        }
        return ranked.flatMap { $0 }
    }
}

/// Reactions used lately, newest first, for «Недавние» on top of the picker.
/// The reaction a double tap on a message puts, chosen in «Поведение»; ❤️ until chosen. Kept on this device.
public enum DoubleTapReaction {
    static let key = "pairx.reactions.doubleTap"
    public static let standard = "❤️"
    public static func emoji(_ defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: key).flatMap { $0.isEmpty ? nil : $0 } ?? standard
    }
    public static func set(_ emoji: String, _ defaults: UserDefaults = .standard) { defaults.set(emoji, forKey: key) }
}

public enum EmojiRecents {
    static let key = "pairx.reactions.recent"
    static let limit = 24
    public static func list(_ defaults: UserDefaults = .standard) -> [String] { defaults.stringArray(forKey: key) ?? [] }
    public static func used(_ emoji: String, _ defaults: UserDefaults = .standard) {
        defaults.set(Array(([emoji] + list(defaults).filter { $0 != emoji }).prefix(limit)), forKey: key)
    }
    /// The reaction bar over a message: my recent reactions first, the newest on the left, filled up with `fallback`
    /// to its length. `allowed` keeps an older server's bar to the emoji it takes.
    public static func bar(fallback: [String], allowed: Set<String>? = nil, _ defaults: UserDefaults = .standard) -> [String] {
        var bar: [String] = []
        for emoji in list(defaults) + fallback where !bar.contains(emoji) && allowed.map({ $0.contains(emoji) }) ?? true {
            bar.append(emoji)
            if bar.count == fallback.count { break }
        }
        return bar
    }
}
