import Foundation

/// What a picture or a laid out text made of `text` is kept by in an NSCache: the text and everything else it depends on.
final class TextCacheKey: NSObject, @unchecked Sendable {
    private let text: String
    private let parts: [AnyHashable]
    init(_ text: String, _ parts: [AnyHashable]) { self.text = text; self.parts = parts }

    override var hash: Int {
        var hasher = Hasher()
        let bytes = text.utf8
        hasher.combine(bytes.count)
        // A photo's data URL is a hundred kilobytes: its middle tells it from another, its beginning is every JPEG's.
        if bytes.count <= 1024 { hasher.combine(text) }
        else { for byte in bytes[bytes.index(bytes.startIndex, offsetBy: bytes.count / 2)...].prefix(64) { hasher.combine(byte) } }
        hasher.combine(parts)
        return hasher.finalize()
    }
    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? TextCacheKey else { return false }
        return parts == other.parts && text == other.text
    }
}
