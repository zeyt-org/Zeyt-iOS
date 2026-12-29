import AVFoundation
import Foundation

/// The mark «через @бот» on a message: which bot made what the person sent. In an
/// open chat the server writes it (`Message.via_bot`); in a protected one it travels sealed inside `ZeytContent`.
public struct ViaBot: Codable, Equatable, Hashable, Sendable {
    public var id: Int64
    public var username: String
    public init(id: Int64, username: String) { self.id = id; self.username = username }

    enum CodingKeys: String, CodingKey { case id, username }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try MediaFile.long(c, .id)
        username = try c.decode(String.self, forKey: .username)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        // A 64-bit number as the protocol's JSON writes one.
        try c.encode(String(id), forKey: .id); try c.encode(username, forKey: .username)
    }

    /// A bot's username as `accounts` gives one: 4–32 of `A-Za-z0-9_` (`abot` is one), ending in `bot` whatever the case.
    public var valid: Bool {
        id > 0 && (4...32).contains(username.count) && username.lowercased().hasSuffix("bot")
            && username.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_") }
    }
}

/// A bot's file for a protected chat, as `bot_inline_take` hands it out: the object the bot uploaded with its key and
/// description, and the signed 15-minute link to read it (`BotInlineFile.url`; `media_urls` serves no bot's object).
public struct BotFileSource: Equatable, Sendable {
    public var file: MediaFile
    public var url: URL
    public init(file: MediaFile, url: URL) { self.file = file; self.url = url }
}

/// What a bot's file became on this phone: an attachment of the person's own, ready for the queue.
public enum BotFileDraft: Equatable, Sendable {
    case photo(PhotoDraft)
    case media(MediaDraft)
}

/// The first half of sending a bot's file into a protected chat (steps 2–3): the
/// object the bot encrypted is downloaded and decrypted on the phone, checked as any file of a stranger, and handed to
/// the queue as the person's own attachment. The queue then does what it does for a picked video (MediaSending): the
/// thumbnail and the placeholder made here, a new key, the upload, and the sealed message with `via_bot`. The server
/// sees that a result was taken, never which chat it went to: the bytes it stores for the chat are under a key it does
/// not know.
///
/// Nothing of the bot's description is trusted: the kind and type are checked against the bytes, sizes and lengths are
/// measured from the file, a photo is drawn again without its metadata. The download and the decryption go file to file,
/// never the whole video in memory.
public struct BotFileIntake: Sendable {
    /// The ciphertext of an object in a temporary file: the storage's download (EncryptedMedia), a fake in the tests.
    public typealias Fetch = @Sendable (EncryptedObject, URL, @escaping @Sendable (Double) -> Void) async throws -> URL

    /// What a bot may send, as its uploads take it: photos up to 10 MB, the rest up to 50 MB.
    public static let photoBytes: Int64 = 10 * 1024 * 1024
    public static let otherBytes: Int64 = 50 * 1024 * 1024
    /// Longer than a day is no video a bot honestly sends.
    static let maxSeconds: Double = 86_400

    let fetch: Fetch

    /// The storage's own download.
    public init() {
        fetch = { object, url, progress in
            try await FetchWant.$current.withValue(.opened) {
                try await EncryptedMedia.shared.dispatcher.run { try await EncryptedMedia.shared.ciphertext(object, url: url, progress: progress) }
            }
        }
    }
    public init(fetch: @escaping Fetch) { self.fetch = fetch }

    /// The file as the person's attachment. `progress` follows the download (the rest takes a moment). Cancellation
    /// stops it and leaves nothing on the disk.
    public func prepare(_ source: BotFileSource, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> BotFileDraft {
        let file = source.file
        guard file.valid, let key = Data(base64Encoded: file.key), let sha = Data(base64Encoded: file.sha256) else { throw Self.bad }
        let kind = file.kind, mime = file.mime.lowercased()
        switch kind {
        case "photo": guard mime == "image/jpeg" else { throw Self.bad }
        case "video": guard mime == "video/mp4" else { throw Self.bad }
        case "file": break
        default: throw Self.bad
        }
        guard file.size <= (kind == "photo" ? Self.photoBytes : Self.otherBytes) else { throw ChatError.server(code: 413, message: Strings.Media.attachmentTooBig) }
        if source.url.scheme?.lowercased() != "https" { throw ChatError.server(code: 0, message: Strings.Media.unsafeAddress) }

        let object = EncryptedObject(object: file.object, key: key, sha256: sha, size: file.size, mime: mime)
        let sealed = try await fetch(object, source.url, progress)
        defer { try? FileManager.default.removeItem(at: sealed) }
        try Task.checkCancellation()
        // Where the queue takes a big file from by renaming it (OutboxStorage, SealedArchive), not by copying it.
        try FileManager.default.createDirectory(at: MediaDraft.drafts, withIntermediateDirectories: true)
        let plain = try EncryptedMedia.decrypt(sealed, object, into: MediaDraft.drafts.appendingPathComponent("bot-\(UUID().uuidString.lowercased())"))
        var handed = false
        defer { if !handed { try? FileManager.default.removeItem(at: plain) } }
        try Task.checkCancellation()
        // The content is exactly as long as the bot said: the queue and the message count on it.
        let written = ((try? FileManager.default.attributesOfItem(atPath: plain.path))?[.size] as? NSNumber)?.int64Value
        guard written == file.size else { throw ChatError.server(code: 0, message: Strings.Media.incomplete) }

        let draft: BotFileDraft
        switch kind {
        case "photo": draft = try photo(plain)
        case "video": draft = try await video(plain, size: file.size)
        default: draft = try document(plain, size: file.size, name: file.name, mime: mime)
        }
        try Task.checkCancellation()
        progress(1)
        // A photo went into memory, drawn again; its file is no longer needed.
        if case .media = draft { handed = true }
        return draft
    }

    /// A JPEG drawn again by this phone, as the picker makes one: upright, without metadata, within the chat's sizes.
    private func photo(_ plain: URL) throws -> BotFileDraft {
        let bytes = try Data(contentsOf: plain)
        guard MediaValidation.isJPEG(bytes), MediaSending.pixelSize(bytes) != nil,
              let jpeg = MediaSending.scaled(bytes, side: MediaLimits.photoLongEdge, quality: 0.85), jpeg.count <= MediaLimits.photoBytes else { throw Self.bad }
        return .photo(PhotoDraft(id: ChatIDs.messageKey(), image: jpeg.base64EncodedString()))
    }

    /// An MP4 the system can read, with a picture: its size and length measured here, not taken from the bot.
    private func video(_ plain: URL, size: Int64) async throws -> BotFileDraft {
        guard Self.isMP4(plain) else { throw Self.bad }
        // The player tells the format by the extension.
        let named = plain.appendingPathExtension("mp4")
        guard (try? FileManager.default.linkItem(at: plain, to: named)) != nil else { throw Self.bad }
        defer { try? FileManager.default.removeItem(at: named) }
        let asset = AVURLAsset(url: named)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform),
              let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0, seconds <= Self.maxSeconds else { throw Self.bad }
        let shown = natural.applying(transform)
        let width = Int(abs(shown.width).rounded()), height = Int(abs(shown.height).rounded())
        guard (1...16384).contains(width), (1...16384).contains(height) else { throw Self.bad }
        // The queue makes the thumbnail and the placeholder from the first frame, as for a picked video.
        let poster = await MediaSending.frame(of: named, at: 0)
        let metadata = AttachmentMetadata(mime: "video/mp4", width: width, height: height, duration: seconds, size: size)
        return .media(MediaDraft(id: ChatIDs.messageKey(), kind: .video, name: "video.mp4", size: size, metadata: metadata, bytes: Data(), file: plain, poster: poster))
    }

    /// Any other file goes as a file under a name that is safe to show.
    private func document(_ plain: URL, size: Int64, name: String?, mime: String) throws -> BotFileDraft {
        let safe = name.flatMap { try? MediaValidation.safeMediaName($0) } ?? "file"
        let metadata = AttachmentMetadata(mime: MediaSending.mime(kind: "file", name: safe, given: mime), size: size)
        return .media(MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: safe, size: size, metadata: metadata, bytes: Data(), file: plain))
    }

    /// A file prepared for nothing does not stay on the disk.
    public static func discard(_ draft: BotFileDraft?) {
        if case .media(let media)? = draft, let file = media.file { try? FileManager.default.removeItem(at: file) }
    }

    /// An ISO media file: its first box is `ftyp`.
    static func isMP4(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 8), head.count == 8 else { return false }
        return head.subdata(in: 4..<8) == Data("ftyp".utf8)
    }

    static var bad: ChatError { ChatError.server(code: 0, message: Strings.Media.badAttachment) }
}
