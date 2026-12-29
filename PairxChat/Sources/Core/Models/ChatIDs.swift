import Foundation

/// Decimal snowflake identifiers, compared numerically without parsing: length first, then digits.
public enum ChatIDs {
    public static func compare(_ a: String, _ b: String) -> Int {
        // Identifiers are ASCII digits: their length in bytes is their length, and is read without walking the string.
        let la = a.utf8.count, lb = b.utf8.count
        if la != lb { return la < lb ? -1 : 1 }
        return a < b ? -1 : a > b ? 1 : 0
    }
    public static func before(_ a: String, _ b: String) -> Bool { compare(a, b) < 0 }
    /// Server ids are positive int64 values (`^[1-9][0-9]{0,19}$`).
    public static func isSnowflake(_ value: String) -> Bool {
        guard let first = value.first, first != "0", !value.isEmpty, value.count <= 20 else { return false }
        return value.allSatisfy { $0.isASCII && $0.isNumber }
    }
    /// Also accepts a leading zero: push payloads use `^[0-9]{1,19}$`.
    public static func isDigits(_ value: String, max: Int = 19) -> Bool {
        !value.isEmpty && value.count <= max && value.allSatisfy { $0.isASCII && $0.isNumber }
    }
    /// Lowercase or uppercase RFC 4122 shape; idempotency keys and upload ids.
    public static func isUUID(_ value: String) -> Bool {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 5, parts.map(\.count) == [8, 4, 4, 4, 12] else { return false }
        return value.allSatisfy { $0 == "-" || $0.isHexDigit }
    }
    /// An idempotency identifier, never a credential.
    public static func messageKey() -> String { UUID().uuidString.lowercased() }
    /// Snowflakes fit `Int64`; the UI models use `Int`. Anything else is a bridge error, never a truncation.
    public static func int(_ value: String) -> Int? { isSnowflake(value) ? Int(value) : nil }
}
