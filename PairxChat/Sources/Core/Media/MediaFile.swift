import Foundation

/// A file of the media storage (proto/client/media.proto `MediaFile`), as its sender's
/// phone described it: the object in the bucket, the file's own key, the SHA-256 of the ciphertext and what it is.
/// The phone encrypts each file in the core (`zeyt-media`, Tink AES-GCM-HKDF-Streaming); this is not end-to-end
/// encryption of chats — the key is in the message on the server.
///
/// Everything here is the sender's word: sizes, kinds and names are bounded before anything is drawn, and the bytes are
/// checked against `sha256` before they are decrypted (EncryptedMedia).
public struct MediaFile: Codable, Equatable, Sendable {
    public var object: String
    /// 32 bytes, base64.
    public var key: String
    /// 32 bytes, base64.
    public var sha256: String
    /// The content itself, before padding and encryption.
    public var size: Int64
    /// `photo`, `video`, `voice` or `file`.
    public var kind: String
    public var mime: String
    public var name: String?
    public var width: Int?
    public var height: Int?
    public var duration_ms: Int?
    public var waveform: [Int]?
    public var round: Bool?
    public var thumbnail: MediaThumbnail?
    /// A blurred picture of up to 1 KB, base64.
    public var placeholder: String?

    public init(object: String, key: String, sha256: String, size: Int64, kind: String, mime: String, name: String? = nil, width: Int? = nil,
                height: Int? = nil, duration_ms: Int? = nil, waveform: [Int]? = nil, round: Bool? = nil, thumbnail: MediaThumbnail? = nil,
                placeholder: String? = nil) {
        self.object = object; self.key = key; self.sha256 = sha256; self.size = size; self.kind = kind; self.mime = mime; self.name = name
        self.width = width; self.height = height; self.duration_ms = duration_ms; self.waveform = waveform; self.round = round
        self.thumbnail = thumbnail; self.placeholder = placeholder
    }

    enum CodingKeys: String, CodingKey { case object, key, sha256, size, kind, mime, name, width, height, duration_ms, waveform, round, thumbnail, placeholder }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        object = try c.decode(String.self, forKey: .object).lowercased()
        key = try c.decode(String.self, forKey: .key)
        sha256 = try c.decode(String.self, forKey: .sha256)
        size = try MediaFile.long(c, .size)
        kind = try c.decode(String.self, forKey: .kind)
        mime = try c.decode(String.self, forKey: .mime)
        // Protobuf leaves unset values at their defaults: an empty name, a zero width.
        name = try c.decodeIfPresent(String.self, forKey: .name).flatMap { $0.isEmpty ? nil : $0 }
        width = try c.decodeIfPresent(Int.self, forKey: .width).flatMap { $0 > 0 ? $0 : nil }
        height = try c.decodeIfPresent(Int.self, forKey: .height).flatMap { $0 > 0 ? $0 : nil }
        duration_ms = try c.decodeIfPresent(Int.self, forKey: .duration_ms).flatMap { $0 > 0 ? $0 : nil }
        waveform = try c.decodeIfPresent([Int].self, forKey: .waveform).flatMap { $0.isEmpty ? nil : $0 }
        round = try c.decodeIfPresent(Bool.self, forKey: .round).flatMap { $0 ? true : nil }
        thumbnail = try c.decodeIfPresent(MediaThumbnail.self, forKey: .thumbnail)
        placeholder = try c.decodeIfPresent(String.self, forKey: .placeholder).flatMap { $0.isEmpty ? nil : $0 }
        // A description out of bounds leaves its message's text and draws no file; the key is not kept.
        // A reader learns the key of a file it was shown: kept for the downloads (EncryptedFiles), never written elsewhere.
        if valid { EncryptedFiles.shared.remember(self) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(object, forKey: .object); try c.encode(key, forKey: .key); try c.encode(sha256, forKey: .sha256)
        // A 64-bit number as the protocol's JSON writes one.
        try c.encode(String(size), forKey: .size)
        try c.encode(kind, forKey: .kind); try c.encode(mime, forKey: .mime)
        try c.encodeIfPresent(name, forKey: .name); try c.encodeIfPresent(width, forKey: .width); try c.encodeIfPresent(height, forKey: .height)
        try c.encodeIfPresent(duration_ms, forKey: .duration_ms); try c.encodeIfPresent(waveform, forKey: .waveform)
        try c.encodeIfPresent(round, forKey: .round); try c.encodeIfPresent(thumbnail, forKey: .thumbnail)
        try c.encodeIfPresent(placeholder, forKey: .placeholder)
    }

    static func long<K: CodingKey>(_ c: KeyedDecodingContainer<K>, _ key: K) throws -> Int64 {
        if let text = try? c.decode(String.self, forKey: key), let value = Int64(text) { return value }
        return try c.decode(Int64.self, forKey: key)
    }

    /// The limits of realtime/src/encrypted_media.rs: what the server took is drawn, the rest is not.
    public static let maxSize: Int64 = 2 * 1024 * 1024 * 1024

    var valid: Bool {
        ChatIDs.isUUID(object) && Data(base64Encoded: key)?.count == 32 && Data(base64Encoded: sha256)?.count == 32
            && (1...Self.maxSize).contains(size) && ["photo", "video", "voice", "file"].contains(kind) && mime.count <= 127
            && (name.map { $0.utf8.count <= 255 } ?? true) && (waveform.map { $0.count <= 64 } ?? true)
            && (thumbnail.map { $0.valid && $0.object != object } ?? true)
    }

    /// Unbounded numbers of the sender drawn within sense.
    static func bounded(_ value: Int?, _ max: Int) -> Int? { value.map { Swift.min(Swift.max($0, 0), max) } }

    /// The metadata the bubbles draw from, as the server's measurement of a former upload gave it.
    public var metadata: AttachmentMetadata {
        AttachmentMetadata(mime: mime, width: Self.bounded(width, 16384), height: Self.bounded(height, 16384),
                           duration: duration_ms.map { Double(Swift.min($0, 86_400_000)) / 1000 },
                           waveform: waveform?.prefix(64).map { Swift.min(Swift.max($0, 0), 255) }, preview: thumbnail != nil ? true : nil, size: size)
    }

    /// A photo is drawn as a photo; the rest as an attachment of their kind. The id is the object's.
    public var isPhoto: Bool { kind == "photo" && valid }
    public var attachment: MediaAttachment? {
        guard !isPhoto, valid else { return nil }
        let kind: MediaKind = self.kind == "video" ? .video : self.kind == "voice" ? .voice : .file
        let fallback = self.kind == "video" ? "video.mp4" : self.kind == "voice" ? "voice.m4a" : "file"
        let safe = name.flatMap { try? MediaValidation.safeMediaName($0) } ?? fallback
        return MediaAttachment(id: object, kind: kind, name: safe, size: size, metadata: metadata, round: round)
    }
}

/// The picture of a photo or a video, up to 320 px: an object of its own with its own key.
public struct MediaThumbnail: Codable, Equatable, Sendable {
    public var object: String
    public var key: String
    public var sha256: String
    public var size: Int64
    public var kind: String
    public var mime: String
    public var width: Int?
    public var height: Int?

    public init(object: String, key: String, sha256: String, size: Int64, mime: String = "image/jpeg", width: Int? = nil, height: Int? = nil) {
        self.object = object; self.key = key; self.sha256 = sha256; self.size = size; kind = "photo"; self.mime = mime; self.width = width; self.height = height
    }

    enum CodingKeys: String, CodingKey { case object, key, sha256, size, kind, mime, width, height }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        object = try c.decode(String.self, forKey: .object).lowercased()
        key = try c.decode(String.self, forKey: .key)
        sha256 = try c.decode(String.self, forKey: .sha256)
        size = try MediaFile.long(c, .size)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "photo"
        mime = try c.decodeIfPresent(String.self, forKey: .mime) ?? "image/jpeg"
        width = try c.decodeIfPresent(Int.self, forKey: .width).flatMap { $0 > 0 ? $0 : nil }
        height = try c.decodeIfPresent(Int.self, forKey: .height).flatMap { $0 > 0 ? $0 : nil }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(object, forKey: .object); try c.encode(key, forKey: .key); try c.encode(sha256, forKey: .sha256)
        try c.encode(String(size), forKey: .size); try c.encode(kind, forKey: .kind); try c.encode(mime, forKey: .mime)
        try c.encodeIfPresent(width, forKey: .width); try c.encodeIfPresent(height, forKey: .height)
    }

    /// Up to 256 KB, as the server takes one.
    var valid: Bool {
        ChatIDs.isUUID(object) && Data(base64Encoded: key)?.count == 32 && Data(base64Encoded: sha256)?.count == 32 && (1...262_144).contains(size)
    }
}

/// What it takes to open an object: its key, the hash of its ciphertext and the size of its content.
public struct EncryptedObject: Equatable, Sendable {
    public let object: String
    public let key: Data
    public let sha256: Data
    public let size: Int64
    public let mime: String
    /// How long it plays, in seconds: with the size it says how many bytes a second takes.
    var duration: Double?
}

/// The keys of the files this account was shown, by object, for the downloads (EncryptedMedia): a message's file and
/// its thumbnail. Forgotten when the account changes; the messages keep them for the next launch.
public final class EncryptedFiles: @unchecked Sendable {
    public static let shared = EncryptedFiles()
    private let lock = NSLock()
    private var objects: [String: EncryptedObject] = [:]

    func remember(_ file: MediaFile) {
        guard let key = Data(base64Encoded: file.key), let sha = Data(base64Encoded: file.sha256) else { return }
        var found = [file.object: EncryptedObject(object: file.object, key: key, sha256: sha, size: file.size, mime: file.mime, duration: file.duration_ms.map { Double($0) / 1000 })]
        var thumbnail: String?
        if let thumb = file.thumbnail, let key = Data(base64Encoded: thumb.key), let sha = Data(base64Encoded: thumb.sha256) {
            found[thumb.object] = EncryptedObject(object: thumb.object, key: key, sha256: sha, size: thumb.size, mime: "image/jpeg")
            thumbnail = thumb.object
        }
        lock.withLock {
            objects.merge(found) { _, new in new }
            if let thumbnail { thumbnails[file.object] = thumbnail }
        }
    }
    private var thumbnails: [String: String] = [:]
    private var stories: Set<String> = []

    public func object(_ id: String) -> EncryptedObject? { lock.withLock { objects[id.lowercased()] } }

    /// A story's file and cover: their links come from the stories service (`story_media_urls`), not the chats.
    public func markStory(_ file: MediaFile) {
        lock.withLock {
            stories.insert(file.object)
            if let thumb = file.thumbnail { stories.insert(thumb.object) }
        }
    }
    public func isStory(_ id: String) -> Bool { lock.withLock { stories.contains(id.lowercased()) } }
    /// The thumbnail of a file, by the file's object.
    public func thumbnail(of id: String) -> EncryptedObject? { lock.withLock { thumbnails[id.lowercased()].flatMap { objects[$0] } } }

    /// Another account is in, or none.
    public func forget() { lock.withLock { objects.removeAll(); thumbnails.removeAll(); stories.removeAll() } }
}
