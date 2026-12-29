import XCTest
@testable import PairxChatCore

/// The reaction picker's catalog (assets/emoji).
final class EmojiCatalogTests: XCTestCase {
    /// The real file in assets/emoji, read in place.
    private func real() throws -> EmojiCatalog {
        var directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        while directory.path != "/" {
            let file = directory.appendingPathComponent("assets/emoji/emoji.tsv")
            if FileManager.default.fileExists(atPath: file.path) { return EmojiCatalog.parse(try String(contentsOf: file, encoding: .utf8)) }
            directory.deleteLastPathComponent()
        }
        throw XCTSkip("assets/emoji/emoji.tsv not found")
    }

    func testTheCatalogHasTelegramsCategoriesAndEveryQuickReaction() throws {
        let catalog = try real()
        XCTAssertEqual(catalog.groups.map(\.title), ["Смайлики и люди", "Животные и природа", "Еда и напитки", "Активность",
                                                     "Путешествия и места", "Предметы", "Символы", "Флаги"])
        let all = Set(catalog.groups.flatMap(\.emoji))
        XCTAssertGreaterThan(all.count, 1500)
        for emoji in EmojiCatalog.basic { XCTAssertTrue(all.contains(emoji), emoji) }
        // No skin tone variants: the picker shows one of each.
        XCTAssertFalse(all.contains("👍🏽"))
    }

    func testSearchFindsByRussianAndEnglishWordsWithWordStartsFirst() throws {
        let catalog = try real()
        XCTAssertEqual(catalog.find("огонь").first, "🔥")
        XCTAssertEqual(catalog.find("fire").first, "🔥")
        XCTAssertTrue(catalog.find("сердце").prefix(16).contains("❤️"))
        XCTAssertEqual(catalog.find("red heart").first, "❤️")
        XCTAssertEqual(catalog.find("флаг росс").first, "🇷🇺")
        XCTAssertTrue(catalog.find("   ").isEmpty)
        XCTAssertTrue(catalog.find("зщшгн").isEmpty)
    }

    func testParsingSkipsCommentsAndLinesOutsideACategory() {
        let catalog = EmojiCatalog.parse("# header\n😀\tlost\n@Один\n😀\tулыбка | grin\n😃\n@Пустая\n@Два\n🐶\tсобака\n")
        XCTAssertEqual(catalog.groups.map(\.title), ["Один", "Два"])
        XCTAssertEqual(catalog.groups.map(\.emoji), [["😀", "😃"], ["🐶"]])
        XCTAssertEqual(catalog.find("GRIN"), ["😀"])
    }

    func testRecentsKeepTheNewestFirstWithoutRepeats() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "EmojiRecentsTests"))
        defaults.removePersistentDomain(forName: "EmojiRecentsTests")
        for emoji in ["🔥", "❤️", "🔥"] { EmojiRecents.used(emoji, defaults) }
        XCTAssertEqual(EmojiRecents.list(defaults), ["🔥", "❤️"])
        for index in 0..<30 { EmojiRecents.used(String(UnicodeScalar(0x1F600 + index)!), defaults) }
        XCTAssertEqual(EmojiRecents.list(defaults).count, 24)
        defaults.removePersistentDomain(forName: "EmojiRecentsTests")
    }

    func testTheBarPutsRecentReactionsFirst() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "EmojiBarTests"))
        defaults.removePersistentDomain(forName: "EmojiBarTests")
        let fallback = ["❤️", "👍", "👎", "😂", "😮", "😢", "🔥"]
        // Nothing used yet: the usual bar.
        XCTAssertEqual(EmojiRecents.bar(fallback: fallback, defaults), fallback)
        // Used ones come first, the newest on the left; the bar keeps its length.
        for emoji in ["🎉", "👍", "🤯"] { EmojiRecents.used(emoji, defaults) }
        XCTAssertEqual(EmojiRecents.bar(fallback: fallback, defaults), ["🤯", "👍", "🎉", "❤️", "👎", "😂", "😮"])
        // An older server's bar keeps only what it takes.
        XCTAssertEqual(EmojiRecents.bar(fallback: ["❤️", "👍", "🎉"], allowed: ["❤️", "👍", "🎉"], defaults), ["👍", "🎉", "❤️"])
    }

    func testTheDoubleTapReactionIsAHeartUntilChosen() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "DoubleTapTests"))
        defaults.removePersistentDomain(forName: "DoubleTapTests")
        XCTAssertEqual(DoubleTapReaction.emoji(defaults), "❤️")
        DoubleTapReaction.set("🔥", defaults)
        XCTAssertEqual(DoubleTapReaction.emoji(defaults), "🔥")
    }
}
