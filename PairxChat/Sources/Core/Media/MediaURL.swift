import Foundation

/// Attachment HTTP endpoints derived from the socket URL (port of src/chat/photos.ts, media.ts).
public enum MediaURL {
    static let loopback: Set<String> = ["localhost", "127.0.0.1", "[::1]", "::1"]

    /// `wss://host/ws/chat?...` → `https://host`; `ws://` only on loopback. Credentials in the URL are refused.
    public static func base(from socket: URL) throws -> URL {
        guard let scheme = socket.scheme, let host = socket.host, socket.user == nil, socket.password == nil else { throw ChatError.server(code: 0, message: Strings.Media.badUploadAddress) }
        let secure: Bool
        switch scheme {
        case "wss": secure = true
        case "ws": guard loopback.contains(host) else { throw ChatError.server(code: 0, message: Strings.Media.unsafeAddress) }; secure = false
        default: throw ChatError.server(code: 0, message: Strings.Media.unsafeAddress)
        }
        var components = URLComponents()
        components.scheme = secure ? "https" : "http"
        components.host = host
        components.port = socket.port
        guard let url = components.url else { throw ChatError.server(code: 0, message: Strings.Media.badUploadAddress) }
        return url
    }

    public static func photo(base: URL, id: String, preview: Bool = false) throws -> URL {
        guard ChatIDs.isUUID(id) else { throw ChatError.server(code: 0, message: Strings.Media.badPhoto) }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = "/chat/photos/" + id.lowercased()
        components.queryItems = preview ? [URLQueryItem(name: "preview", value: "1")] : nil
        return components.url!
    }
    public static func media(base: URL, id: String, preview: Bool = false) throws -> URL {
        guard ChatIDs.isUUID(id) else { throw ChatError.server(code: 0, message: Strings.Media.badAttachment) }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = "/chat/media/" + id.lowercased() + (preview ? "/preview" : "")
        components.queryItems = nil
        return components.url!
    }
    /// A link preview's picture (`link_preview`): an id of 32 hex digits from the server.
    public static func linkPhoto(base: URL, id: String) -> URL? {
        guard id.count == 32, id.allSatisfy(\.isHexDigit) else { return nil }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = "/chat/photos/link/" + id.lowercased()
        components.queryItems = nil
        return components.url
    }
    /// A file of the media storage (MediaFile): `/chat/files/<object>`, its thumbnail with `preview=1`. Never fetched
    /// from this server — EncryptedMedia takes such an address to the storage by a signed link and opens the file.
    public static func file(base: URL, object: String, preview: Bool = false) -> URL? {
        guard ChatIDs.isUUID(object) else { return nil }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        components.path = "/chat/files/" + object.lowercased()
        components.queryItems = preview ? [URLQueryItem(name: "preview", value: "1")] : nil
        return components.url
    }
    /// The object an address of `file(base:object:preview:)` names, and whether it is the thumbnail's.
    public static func fileObject(_ url: URL) -> (object: String, preview: Bool)? {
        guard url.path.hasPrefix("/chat/files/") else { return nil }
        let object = String(url.path.dropFirst("/chat/files/".count))
        guard ChatIDs.isUUID(object) else { return nil }
        let preview = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "preview" && $0.value == "1" } == true
        return (object.lowercased(), preview)
    }
    /// Full-size attachment of a message, or nil for text.
    public static func attachment(base: URL, message: Message) -> URL? {
        if let file = message.file { return file.isPhoto || file.attachment != nil ? self.file(base: base, object: file.object) : nil }
        if let photo = message.photo_id { return try? self.photo(base: base, id: photo) }
        if let media = message.media { return try? self.media(base: base, id: media.id) }
        return nil
    }
    /// Thumbnail only when the server produced one (`preview` metadata flag).
    public static func thumbnail(base: URL, message: Message) -> URL? {
        if let file = message.file { return file.thumbnail.flatMap { _ in self.file(base: base, object: file.object, preview: true) } }
        if let photo = message.photo_id, message.photo?.preview == true { return try? self.photo(base: base, id: photo, preview: true) }
        if let media = message.media, media.metadata?.preview == true { return try? self.media(base: base, id: media.id, preview: true) }
        return nil
    }
    /// A message's own photo or file on the chat's server, not a group's photo or a link's picture beside them.
    static func isAttachment(_ url: URL) -> Bool {
        url.path.hasPrefix("/chat/media/") || (url.path.hasPrefix("/chat/photos/") && ChatIDs.isUUID(String(url.path.dropFirst("/chat/photos/".count))))
    }
    /// Its thumbnail.
    static func isPreview(_ url: URL) -> Bool {
        url.path.hasSuffix("/preview") || URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "preview" && $0.value == "1" } == true
    }
    /// Pinned to the socket host over TLS (or loopback), on the attachment paths, without credentials.
    public static func isPrivate(_ url: URL, base: URL) -> Bool {
        url.scheme == base.scheme && Brand.sameServer(url.host, base.host) && url.port == base.port && url.user == nil && url.password == nil
            && (url.path.hasPrefix("/chat/photos/") || url.path.hasPrefix("/chat/media/"))
    }
}
