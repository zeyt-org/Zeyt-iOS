import Foundation

/// Reads the one shape the chat's own state writes its dates in: «2026-12-26T21:10:05Z». The system's formatter takes
/// tens of microseconds for it, and the chat reads the date of every message shown on each change of the history.
/// Any other shape is nil, left to the system's formatters.
public enum PlainISODate {
    public static func read(_ text: String) -> Date? {
        var text = text
        return text.withUTF8 { bytes -> Date? in
            guard bytes.count == 20, bytes[4] == 45, bytes[7] == 45, bytes[10] == 84, bytes[13] == 58, bytes[16] == 58,
                  bytes[19] == 90 else { return nil }
            func number(_ from: Int, _ count: Int) -> Int? {
                var value = 0
                for index in from..<(from + count) {
                    let digit = Int(bytes[index]) - 48
                    guard digit >= 0, digit <= 9 else { return nil }
                    value = value * 10 + digit
                }
                return value
            }
            guard let year = number(0, 4), let month = number(5, 2), let day = number(8, 2),
                  let hour = number(11, 2), let minute = number(14, 2), let second = number(17, 2),
                  year >= 1970, (1...12).contains(month), hour < 24, minute < 60, second < 60 else { return nil }
            let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
            guard day >= 1, day <= lengths[month - 1] else { return nil }
            // Leap days before this year, counted from 1970 (477 of them fall before it).
            let before = year - 1
            let days = (year - 1970) * 365 + before / 4 - before / 100 + before / 400 - 477
                + lengths[..<(month - 1)].reduce(0, +) + day - 1
            return Date(timeIntervalSince1970: Double(days * 86_400 + hour * 3_600 + minute * 60 + second))
        }
    }
}
