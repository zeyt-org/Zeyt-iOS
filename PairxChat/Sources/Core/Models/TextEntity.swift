import Foundation

/// A formatting run of a message: `bold`,
/// `italic`, `underline`, `strikethrough`, `spoiler`, `code`, `pre` (`language`), `text_link` (`url`) or `blockquote`.
/// Offsets are UTF-16 units of the text, as NSString counts. Mentions are not here: they are `mentions`.
public struct TextEntity: Codable, Equatable, Hashable, Sendable {
    public var type: String
    public var offset: Int
    public var length: Int
    public var url: String?
    public var language: String?

    public init(type: String, offset: Int, length: Int, url: String? = nil, language: String? = nil) {
        self.type = type; self.offset = offset; self.length = length; self.url = url; self.language = language
    }

    /// What the server takes: at most this many runs in one message.
    public static let limit = 100
    public static let kinds: Set<String> = ["bold", "italic", "underline", "strikethrough", "spoiler", "code", "pre", "text_link", "blockquote"]

    /// The runs of `raw` once it is trimmed as a message is sent (`.whitespacesAndNewlines`): moved with its start,
    /// cut at its end; runs left empty, of an unknown kind or past the text are dropped.
    public static func trimmed(_ entities: [TextEntity], in raw: String) -> [TextEntity] {
        let units = Array(raw.utf16)
        func blank(_ unit: UInt16) -> Bool { UnicodeScalar(unit).map(CharacterSet.whitespacesAndNewlines.contains) ?? false }
        var start = 0, end = units.count
        while start < end, blank(units[start]) { start += 1 }
        while end > start, blank(units[end - 1]) { end -= 1 }
        let kept: [TextEntity] = entities.compactMap { entity in
            guard kinds.contains(entity.type), entity.offset >= 0, entity.length > 0 else { return nil }
            let from = max(entity.offset, start), to = min(entity.offset + entity.length, end)
            guard to > from else { return nil }
            var moved = entity
            moved.offset = from - start; moved.length = to - from
            return moved
        }
        return Array(kept.prefix(limit))
    }

    /// The text with each spoiler's UTF-16 units as «•», as the server shows a message wherever it is plain text.
    public static func hidingSpoilers(_ text: String, _ entities: [TextEntity]?) -> String {
        let spoilers = (entities ?? []).filter { $0.type == "spoiler" && $0.offset >= 0 && $0.length > 0 }
        guard !spoilers.isEmpty else { return text }
        var units = Array(text.utf16)
        for spoiler in spoilers {
            let start = min(spoiler.offset, units.count), end = min(spoiler.offset + spoiler.length, units.count)
            for index in start..<end { units[index] = 0x2022 }
        }
        // Half of a surrogate pair left outside a spoiler becomes one U+FFFD: one unit as well.
        return String(decoding: units, as: UTF16.self)
    }

    /// The request's form of the runs.
    public static func payload(_ entities: [TextEntity]) -> [[String: Any]] {
        entities.map { entity in
            var value: [String: Any] = ["type": entity.type, "offset": entity.offset, "length": entity.length]
            if let url = entity.url { value["url"] = url }
            if let language = entity.language, !language.isEmpty { value["language"] = language }
            return value
        }
    }
}
