import Foundation

/// The edition of a legal document as a date, `2026-11-10`, read from its edition line — the first line after the title:
/// «Редакция от 10 ноября 2026 г.» or «Effective as of November 10, 2026.» (their English
/// editions). Sign-up sends the edition the app showed, so the server records which text was accepted. The month is read by the system's calendar in Russian or English.
public enum LegalEdition {
    public static func of(_ markdown: String) -> String? {
        guard let line = markdown.split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { !$0.isEmpty && !$0.hasPrefix("#") }) else { return nil }
        // «10 ноября 2026» or «November 10, 2026».
        let patterns: [(String, String, String)] = [
            (#"(\d{1,2}) (\p{L}+) (\d{4})"#, "d MMMM yyyy", "ru_RU"),
            (#"(\p{L}+) (\d{1,2}), (\d{4})"#, "MMMM d, yyyy", "en_US_POSIX"),
        ]
        for (pattern, format, locale) in patterns {
            guard let range = line.range(of: pattern, options: .regularExpression) else { continue }
            let parser = DateFormatter()
            parser.locale = Locale(identifier: locale)
            parser.timeZone = TimeZone(identifier: "UTC")
            parser.dateFormat = format
            guard let date = parser.date(from: String(line[range])) else { continue }
            let printer = DateFormatter()
            printer.locale = Locale(identifier: "en_US_POSIX")
            printer.timeZone = TimeZone(identifier: "UTC")
            printer.dateFormat = "yyyy-MM-dd"
            return printer.string(from: date)
        }
        return nil
    }
}
