import Foundation

/// «Сведения»: the counter's numbers and the rows' words, the same on every platform.
public struct DocInfo: Equatable, Sendable {
    public var words: Int
    public var characters: Int
    public var withoutSpaces: Int
    public var paragraphs: Int

    /// Objects (tables, pictures) are not text: their marks are left out; a paragraph is a line with something in it.
    public init(_ text: String) {
        let plain = text.replacingOccurrences(of: "\u{FFFC}", with: "")
        var words = 0
        plain.enumerateSubstrings(in: plain.startIndex..., options: [.byWords, .substringNotRequired]) { _, _, _, _ in words += 1 }
        self.words = words
        characters = plain.filter { !$0.isNewline }.count
        withoutSpaces = plain.filter { !$0.isWhitespace }.count
        paragraphs = plain.split(whereSeparator: \.isNewline).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
    }

    /// «1 540 · 9 812 · 8 330 · 42», with the system's grouping.
    public func line(locale: Locale = AppLanguage.locale) -> String {
        [words, characters, withoutSpaces, paragraphs].map { Self.number($0, locale: locale) }.joined(separator: " · ")
    }

    /// «Выделено: 120 слов из 1 540».
    public static func selected(_ selection: String, of all: DocInfo, locale: Locale = AppLanguage.locale) -> String {
        Strings.Docs.infoSelected(DocInfo(selection).words, number(all.words, locale: locale))
    }

    /// «Аня: сегодня, 14:20» — the name first, as §12 writes names; an earlier day as the comments write it.
    public static func modified(by name: String, at date: Date, now: Date = Date(), locale: Locale = AppLanguage.locale) -> String {
        let when: String
        if Calendar.current.isDate(date, inSameDayAs: now) {
            let time = DateFormatter()
            time.locale = locale
            time.dateStyle = .none
            time.timeStyle = .short
            when = Strings.Docs.infoToday(time.string(from: date))
        } else {
            when = DocCommentTime.short(date, now: now, locale: locale)
        }
        return name.isEmpty ? when : name + ": " + when
    }

    /// «2 дек. 2026».
    public static func created(_ date: Date, locale: Locale = AppLanguage.locale) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.dateStyle = .medium
        f.timeStyle = .none
        return f.string(from: date)
    }

    static func number(_ n: Int, locale: Locale) -> String {
        let f = NumberFormatter()
        f.locale = locale
        f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? "\(n)"
    }
}
