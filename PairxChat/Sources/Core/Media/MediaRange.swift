import Foundation

/// Byte ranges of a chat video played as it downloads (the app's VideoStream): what to ask the server for and how
/// long the whole file is. The server's the server serves the media files with ranges.
public enum MediaRange {
    /// The `Range` header for bytes from `offset`: `length` of them, or all to the end.
    public static func header(offset: Int64, length: Int64?) -> String {
        guard let length, length > 0 else { return "bytes=\(max(0, offset))-" }
        return "bytes=\(max(0, offset))-\(max(0, offset) + length - 1)"
    }

    /// The first byte a `Content-Range` answer starts at («bytes 100-199/5000» → 100); nil when it is missing or malformed.
    public static func start(contentRange: String?) -> Int64? {
        guard let value = contentRange?.trimmingCharacters(in: .whitespaces), value.lowercased().hasPrefix("bytes "),
              let first = value.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false).first else { return nil }
        guard let start = Int64(first.trimmingCharacters(in: .whitespaces)), start >= 0 else { return nil }
        return start
    }

    /// The whole file's length from `Content-Range` («bytes 0-1/5000», «bytes */5000»); nil when it is missing,
    /// unknown («/*») or malformed.
    public static func total(contentRange: String?) -> Int64? {
        guard let value = contentRange?.trimmingCharacters(in: .whitespaces), value.lowercased().hasPrefix("bytes "),
              let slash = value.lastIndex(of: "/") else { return nil }
        guard let total = Int64(value[value.index(after: slash)...].trimmingCharacters(in: .whitespaces)), total > 0 else { return nil }
        return total
    }
}
