import Foundation

/// A person mentioned in a caption: the text shown («@Аня») and who it is.
public struct StoryMentionLabel: Equatable, Sendable {
    public var text: String
    public var userID: String
    public init(text: String, userID: String) { self.text = text; self.userID = userID }
}

/// Mentions and links of a story caption: the person picks whom to mention, links are found in
/// the text, and the server gets entities with UTF-16 offsets, as everywhere in the chat.
public enum StoryCaption {
    public static let maxEntities = 100

    /// Each mention where its text still stands (the first place not taken by an earlier one) and every web link of the text
    /// that does not overlap a mention, in order. A mention whose text was erased is dropped.
    public static func entities(caption: String, mentions: [StoryMentionLabel]) -> [StoryEntity] {
        let text = caption as NSString
        var taken: [NSRange] = []
        var found: [StoryEntity] = []
        func free(_ range: NSRange) -> Bool { !taken.contains { NSIntersectionRange($0, range).length > 0 } }
        for mention in mentions where !mention.text.isEmpty {
            var search = NSRange(location: 0, length: text.length)
            while search.length > 0 {
                let range = text.range(of: mention.text, options: [], range: search)
                guard range.location != NSNotFound else { break }
                if free(range) {
                    taken.append(range)
                    found.append(StoryEntity(type: "mention", offset: range.location, length: range.length, user_id: mention.userID))
                    break
                }
                let next = range.location + range.length
                search = NSRange(location: next, length: text.length - next)
            }
        }
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for match in detector.matches(in: caption, options: [], range: NSRange(location: 0, length: text.length)) {
                guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), free(match.range) else { continue }
                taken.append(match.range)
                found.append(StoryEntity(type: "url", offset: match.range.location, length: match.range.length))
            }
        }
        return Array(found.sorted { $0.offset < $1.offset }.prefix(maxEntities))
    }

    /// The mentions of a published caption, so that an edit keeps them where their text stays.
    public static func mentions(caption: String, entities: [StoryEntity]) -> [StoryMentionLabel] {
        let text = caption as NSString
        return entities.compactMap { entity in
            guard entity.type == "mention", let user = entity.user_id, entity.offset >= 0, entity.offset + entity.length <= text.length else { return nil }
            return StoryMentionLabel(text: text.substring(with: NSRange(location: entity.offset, length: entity.length)), userID: user)
        }
    }

    /// The link to open for a tap on an entity of the caption: a web address only (`pairx.org` reads as https). Whatever
    /// else a changed client marked as a link (`tel:`, another app's scheme) opens nothing.
    public static func target(of entity: StoryEntity, in caption: String) -> String? {
        let text = caption as NSString
        guard entity.offset >= 0, entity.offset + entity.length <= text.length else { return nil }
        switch entity.type {
        case "url": return web(text.substring(with: NSRange(location: entity.offset, length: entity.length)))
        case "text_link": return entity.url.flatMap(web)
        default: return nil
        }
    }

    /// An http(s) address as typed, with https added to one without a scheme; nil for anything else.
    public static func web(_ raw: String) -> String? {
        let value: String
        if raw.contains("://") { value = raw } else if raw.contains(":") || !raw.contains(".") { return nil } else { value = "https://" + raw }
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty, !value.contains(where: { $0.isWhitespace }) else { return nil }
        return value
    }
}
