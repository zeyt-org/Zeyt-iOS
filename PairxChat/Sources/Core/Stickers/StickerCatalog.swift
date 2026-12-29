import Foundation

/// The sticker sets the app carries: `PairxStickers/<set>.json` in the bundle, the
/// animations beside it as `sticker-<name>.json`. A sticker of a set the app does not carry is drawn as its emoji.
public struct StickerSet: Decodable, Equatable, Sendable {
    public struct Item: Decodable, Equatable, Sendable {
        public let name: String
        public let emoji: String
        public let title: String
    }
    public let set: String
    public let title: String
    public let stickers: [Item]

    public func ref(_ item: Item) -> StickerRef { StickerRef(set: set, name: item.name, emoji: item.emoji) }
    public var refs: [StickerRef] { stickers.map(ref) }
}

public enum StickerCatalog {
    /// The sets in the order the panel shows them.
    public static let sets: [StickerSet] = ["pairx"].compactMap(load)

    /// A set or a sticker name as the server takes it.
    public static func isName(_ value: String) -> Bool {
        (1...32).contains(value.utf8.count) && value.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7a) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2d || $0 == 0x5f }
    }

    /// The sets the apps carry are named `pairx…`; people's sets never are.
    public static func isCarriedSet(_ set: String) -> Bool { set.hasPrefix("pairx") }

    /// A sticker of a set people make, with the picture the server gave: a 32-hex file id.
    public static func isMade(_ sticker: StickerRef) -> Bool {
        guard !isCarriedSet(sticker.set), let file = sticker.file else { return false }
        return file.utf8.count == 32 && file.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }

    /// Whether the app can draw the sticker.
    public static func carries(_ sticker: StickerRef) -> Bool {
        sets.contains { $0.set == sticker.set && $0.stickers.contains { $0.name == sticker.name } }
    }

    /// The animation of a sticker the app carries.
    public static func animation(_ sticker: StickerRef) -> URL? {
        guard carries(sticker) else { return nil }
        return Bundle.main.url(forResource: "sticker-\(sticker.name)", withExtension: "json", subdirectory: "PairxStickers")
    }

    /// Stickers for an emoji typed alone in the composer: the app's sets first, then the
    /// person's (`more`, each with all its emoji). The variation selector is ignored.
    public static func matching(_ text: String, more: [(StickerRef, [String])] = []) -> [StickerRef] {
        let typed = plain(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !typed.isEmpty, typed.count <= 2 else { return [] }
        return sets.flatMap(\.refs).filter { plain($0.emoji) == typed } + more.filter { $0.1.contains { plain($0) == typed } }.map(\.0)
    }

    static func plain(_ emoji: String) -> String { emoji.replacingOccurrences(of: "\u{FE0F}", with: "") }

    private static func load(_ name: String) -> StickerSet? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "PairxStickers"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(StickerSet.self, from: data)
    }
}

/// «Недавние» of the sticker panel: kept on the device, newest first, at most 20.
public enum StickerRecents {
    public static let limit = 20
    private static let key = "pairx.stickers.recent"

    public static func list(_ defaults: UserDefaults = .standard) -> [StickerRef] {
        guard let data = defaults.data(forKey: key), let list = try? JSONDecoder().decode([StickerRef].self, from: data) else { return [] }
        return list.filter { StickerCatalog.carries($0) || StickerCatalog.isMade($0) }
    }

    public static func used(_ sticker: StickerRef, _ defaults: UserDefaults = .standard) {
        var list = list(defaults).filter { $0 != sticker }
        list.insert(sticker, at: 0)
        if let data = try? JSONEncoder().encode(Array(list.prefix(limit))) { defaults.set(data, forKey: key) }
    }

    public static func remove(_ sticker: StickerRef, _ defaults: UserDefaults = .standard) {
        let list = list(defaults).filter { $0.set != sticker.set || $0.name != sticker.name }
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: key) }
    }

    public static func clear(_ defaults: UserDefaults = .standard) { defaults.removeObject(forKey: key) }
}

/// The emoji of a sticker as a person types them: one to three different emoji, nothing else (the server checks the same).
public enum StickerEmoji {
    public static func parse(_ typed: String) -> [String]? {
        var found: [String] = []
        for character in typed where !character.isWhitespace {
            guard isEmoji(character) else { return nil }
            let value = String(character)
            if !found.contains(value) { found.append(value) }
        }
        return (1...3).contains(found.count) ? found : nil
    }

    static func isEmoji(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard let first = scalars.first else { return false }
        return first.properties.isEmojiPresentation || (first.properties.isEmoji && scalars.count > 1)
    }
}

/// Where the sets the app carries stand among the person's in the panel: first
/// by default, anywhere once moved. Kept on the device; the order of the person's own sets is the server's.
public enum StickerCarriedPlace {
    private static let key = "pairx.stickers.carried-index"

    public static func index(_ defaults: UserDefaults = .standard) -> Int { max(0, defaults.integer(forKey: key)) }
    public static func set(_ index: Int, _ defaults: UserDefaults = .standard) { defaults.set(max(0, index), forKey: key) }

    /// The panel's sets in order: the carried ones go in at their place.
    public static func merge<T>(carried: [T], made: [T], _ defaults: UserDefaults = .standard) -> [T] {
        var all = made
        all.insert(contentsOf: carried, at: min(index(defaults), made.count))
        return all
    }
}
