import Foundation

public enum PendingStatus: String, Codable, Sendable { case sending, uncertain, failed }

/// Base64 is only a local picker/outbox representation, never the HTTP format. `image` lives in photo.txt on disk.
public struct PhotoDraft: Codable, Equatable, Sendable {
    public var id: String
    public var image: String
    public init(id: String, image: String) { self.id = id; self.image = image }
    /// About what its JPEG takes, by its base64.
    var byteCount: Int64 { Int64(image.utf8.count) * 3 / 4 }
    enum CodingKeys: String, CodingKey { case id }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); image = ""
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self); try c.encode(id, forKey: .id)
    }
}

/// An attachment waiting to be uploaded. `bytes` lives in media.bin on disk.
///
/// A file bigger than the chat's own uploads take (10 MiB, up to the media storage's 2 GiB) is never read into memory:
/// `file` names it on disk — the picker's copy in `drafts`, then the queue's media.bin — and `bytes` stays empty.
public struct MediaDraft: Codable, Equatable, Sendable {
    public var id: String
    public var kind: MediaKind
    public var name: String
    public var size: Int64
    public var metadata: AttachmentMetadata?
    public var bytes: Data
    public var file: URL?
    /// A video's first frame as JPEG, for the composer, the bubble while it is sent and the thumbnail; not kept on disk.
    public var poster: Data?
    public init(id: String, kind: MediaKind, name: String, size: Int64, metadata: AttachmentMetadata? = nil, bytes: Data, file: URL? = nil, poster: Data? = nil) {
        self.id = id; self.kind = kind; self.name = name; self.size = size; self.metadata = metadata; self.bytes = bytes; self.file = file; self.poster = poster
    }
    /// The attachment's bytes, in memory or on disk.
    public var byteCount: Int64 {
        guard let file else { return Int64(bytes.count) }
        return ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
    /// Where the picker leaves a big file for the queue to take.
    public static var drafts: URL { FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-drafts", isDirectory: true) }
    enum CodingKeys: String, CodingKey { case id, kind, name, size, metadata }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(MediaKind.self, forKey: .kind)
        name = try c.decode(String.self, forKey: .name)
        size = try c.decode(Int64.self, forKey: .size)
        metadata = try c.decodeIfPresent(AttachmentMetadata.self, forKey: .metadata)
        bytes = Data()
        file = nil
        poster = nil
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(kind, forKey: .kind); try c.encode(name, forKey: .name); try c.encode(size, forKey: .size)
        try c.encodeIfPresent(metadata, forKey: .metadata)
    }
    public var attachment: MediaAttachment { MediaAttachment(id: id, kind: kind, name: name, size: size, metadata: metadata) }
}

/// An item of an album waiting to be sent (`send_album`): its own `client_message_id`, reused
/// on every retry, and one photo or one video. On disk the photo is album-<index>.txt, the video album-<index>.bin.
/// `width` and `height` are what the picker measured, for the bubble before the server answers; `poster` is a video's
/// first frame as JPEG, for the composer and the bubble, and is not kept on disk.
public struct AlbumItemDraft: Codable, Equatable, Sendable {
    public var key: String
    public var photo: PhotoDraft?
    public var media: MediaDraft?
    public var width: Int?
    public var height: Int?
    public var poster: Data?
    public init(key: String, photo: PhotoDraft? = nil, media: MediaDraft? = nil, width: Int? = nil, height: Int? = nil, poster: Data? = nil) {
        self.key = key; self.photo = photo; self.media = media; self.width = width; self.height = height; self.poster = poster
    }
    enum CodingKeys: String, CodingKey { case key, photo, media, width, height }
}

/// A message of a selection being forwarded (`forward_messages`), with its copy's own
/// `client_message_id`, reused on every retry.
public struct ForwardDraft: Codable, Equatable, Sendable {
    public var key: String
    public var message_id: String
    /// What the message says, when the copy is the device's own work and not the server's: into a protected chat it is
    /// sealed here, and out of one the server has nothing to copy. An encoded
    /// `ZeytContent`. Absent for a forward the server makes.
    public var content: Data?
    public init(key: String, message_id: String, content: Data? = nil) { self.key = key; self.message_id = message_id; self.content = content }
}

/// A message queued on the device. `key` is the `client_message_id`, reused on every retry.
public struct PendingMessage: Codable, Equatable, Sendable {
    public var key: String
    public var conversation: String
    public var conversation_name: String?
    public var is_saved: Bool?
    public var text: String
    public var reply_to_id: String?
    public var forward_message_id: String?
    public var displayText: String?
    public var status: PendingStatus
    public var error: String?
    /// Milliseconds since the epoch, as the TypeScript layer wrote it.
    public var queued_at: Double?
    public var photo: PhotoDraft?
    public var media: MediaDraft?
    /// Members named in a group message; absent from queues written before groups.
    public var mentions: [Mention]?
    /// The text's formatting, offsets in the trimmed text; absent from queues written before it.
    public var entities: [TextEntity]?
    /// The link whose card the composer showed, or the card closed; absent from queues written before link previews.
    public var link_preview: String?
    public var no_link_preview: Bool?
    /// A poll waiting to be sent; the text is its question.
    public var poll: PollDraft?
    /// An app waiting to be sent; the text is its name.
    public var app: AppRef?
    /// A reply to the chat peer's story; absent from queues written before stories.
    public var reply_to_story: StoryRef?
    /// An album: 2–10 photos and videos sent as one; `key` is its first item's. Absent from queues written before albums.
    public var album: [AlbumItemDraft]?
    /// Selected messages forwarded at once, in their order; `key` is the first copy's. Absent from older queues.
    public var forwards: [ForwardDraft]?
    /// A reply to a message of another chat names that chat; a reply may quote a part of the message. Absent from older queues.
    public var reply_to_conversation_id: String?
    public var quote: QuoteDraft?
    /// «Отправить без звука»; absent from older queues.
    public var silent: Bool?
    /// A sticker waiting to be sent; the text is its emoji. Absent from older queues.
    public var sticker: StickerRef?
    /// Into a thread of a community's chat: its root. Absent from older queues.
    public var thread_id: String?
    /// Written into a protected chat: the queue keeps it in the device's encrypted
    /// store, never in a plain file. Absent from older queues and for an open chat.
    public var sealed: Bool?
    /// Written to a group or a community's channel: those are in no list after a restart, and unlike a personal chat that
    /// is in none, they may be written into. Absent from older queues.
    public var shared: Bool?
    /// Sent «через @бот»: a bot's file the phone took into a protected chat as its
    /// own attachment, the mark sealed with it. Absent from older queues and from everything else.
    public var via_bot: ViaBot?
    /// The inline result it is: in an open chat the server makes the message of it (`send.via_bot`); in a protected
    /// one it is told once the message is accepted (`bot_inline_sent`). Absent from older queues and from everything else.
    public var bot_result: BotResultRef?
    /// An invitation to a community sealed into a protected chat (ChatStore+SpaceInvites.swift): the card inside the
    /// block, the text its link. Never queued: it goes at once or is told as not sent.
    public var space_invite: SpaceInviteInfo?
    public init(key: String, conversation: String, conversation_name: String? = nil, is_saved: Bool? = nil, text: String, reply_to_id: String? = nil,
                forward_message_id: String? = nil, displayText: String? = nil, status: PendingStatus, error: String? = nil, queued_at: Double? = nil,
                photo: PhotoDraft? = nil, media: MediaDraft? = nil, mentions: [Mention]? = nil, entities: [TextEntity]? = nil) {
        self.key = key; self.conversation = conversation; self.conversation_name = conversation_name; self.is_saved = is_saved; self.text = text
        self.reply_to_id = reply_to_id; self.forward_message_id = forward_message_id; self.displayText = displayText; self.status = status
        self.error = error; self.queued_at = queued_at; self.photo = photo; self.media = media; self.mentions = mentions
        self.entities = entities
    }
}

public extension PendingMessage {
    /// A voice or round video message.
    var isRecording: Bool { media.map { $0.kind == .voice || $0.kind == .videoCircle } ?? false }
    /// Which places of the queue it takes (`OutboxLimits`).
    var kind: OutboxKind { photo == nil && media == nil && album == nil ? .words : isRecording ? .recording : .file }
    /// About how much its attachments take.
    var attachedBytes: Int64 {
        (media?.byteCount ?? 0) + (photo?.byteCount ?? 0) + (album ?? []).reduce(0) { $0 + ($1.media?.byteCount ?? 0) + ($1.photo?.byteCount ?? 0) }
    }
    /// It carries a file too big for memory, which only the media storage takes (`MediaDraft.file`).
    var hasBigFile: Bool { media?.file != nil || album?.contains { $0.media?.file != nil } == true }
}

/// Each kind has places of its own in the queue, and takes none of the others'.
public enum OutboxKind: Sendable {
    /// Without a file of its own to upload: a text, a sticker, a poll, an app, a forward, a bot's result.
    case words
    case file
    /// A voice or round video message.
    case recording
}

public enum OutboxLimits {
    /// Messages with files: the queue is read into memory at launch, and each of them may be a big one.
    public static let items = 5
    /// Messages without files: they weigh next to nothing, so a trip without a network does not end at the fifth. Still
    /// bounded: all of them go at once when the network is back, and the server queues 64 changes of a connection
    /// (socket.ex). The same on Android.
    public static let texts = 50
    /// Voice and round video messages: they cannot be typed again. Together they take at most so
    /// much there, since the queue is read into memory at launch. The same on Android.
    public static let recordings = 10
    public static let recordingsBytes = 31_457_280
    public static let manifestBytes = 65_536
    public static let photoBase64Chars = 2_796_204
    public static let mediaBytes = 10_485_760
    public static let voiceBytes = 2_097_152
    public static let textCodePoints = 4000
    public static let nameChars = 240
    public static let albumItems = 10
    /// Messages forwarded or deleted at once, as the server takes them.
    public static let selected = 100
}

public enum OutboxValidation {
    static let base64 = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
    public static func isBase64(_ value: String) -> Bool {
        guard !value.isEmpty else { return false }
        var body = Substring(value)
        var padding = 0
        while body.last == "=" && padding < 2 { body.removeLast(); padding += 1 }
        return !body.isEmpty && body.unicodeScalars.allSatisfy { base64.contains($0) }
    }
    /// Port of `validatePending`: the stored payload must be exactly what the UI produced.
    public static func validate(_ item: PendingMessage) throws {
        guard ChatIDs.isUUID(item.key), ChatIDs.isSnowflake(item.conversation), item.text.unicodeScalars.count <= OutboxLimits.textCodePoints else {
            throw ChatError.server(code: 0, message: Strings.Outbox.unreadable)
        }
        for id in [item.reply_to_id, item.forward_message_id, item.reply_to_conversation_id] { if let id, !ChatIDs.isSnowflake(id) { throw ChatError.server(code: 0, message: Strings.Outbox.linkDamaged) } }
        if item.reply_to_id == nil, item.quote != nil || item.reply_to_conversation_id != nil { throw ChatError.server(code: 0, message: Strings.Outbox.quoteDamaged) }
        if let quote = item.quote, !quote.valid { throw ChatError.server(code: 0, message: Strings.Outbox.quoteDamaged) }
        if item.photo != nil && item.media != nil { throw ChatError.server(code: 0, message: Strings.Outbox.severalAttachments) }
        if let album = item.album {
            let keys = album.map(\.key)
            guard (2...OutboxLimits.albumItems).contains(album.count), keys.first == item.key, Set(keys).count == keys.count, keys.allSatisfy(ChatIDs.isUUID),
                  item.photo == nil, item.media == nil, item.poll == nil, item.app == nil, item.forward_message_id == nil,
                  album.allSatisfy({ ($0.photo == nil) != ($0.media == nil) && ($0.media.map { $0.kind == .video } ?? true) }) else {
                throw ChatError.server(code: 0, message: Strings.Outbox.savedAlbumDamaged)
            }
            for entry in album { try validate(photo: entry.photo); try validate(media: entry.media) }
        }
        if let forwards = item.forwards {
            let keys = forwards.map(\.key)
            guard (1...OutboxLimits.selected).contains(forwards.count), keys.first == item.key, Set(keys).count == keys.count, keys.allSatisfy(ChatIDs.isUUID),
                  forwards.allSatisfy({ ChatIDs.isSnowflake($0.message_id) }), Set(forwards.map(\.message_id)).count == forwards.count,
                  item.photo == nil, item.media == nil, item.album == nil, item.poll == nil, item.app == nil, item.forward_message_id == nil else {
                throw ChatError.server(code: 0, message: Strings.Outbox.forwardsDamaged)
            }
        }
        if let app = item.app, !AppRef.isID(app.id) || item.photo != nil || item.media != nil || item.poll != nil {
            throw ChatError.server(code: 0, message: Strings.Outbox.appDamaged)
        }
        if let sticker = item.sticker, !StickerCatalog.isName(sticker.set) || !StickerCatalog.isName(sticker.name) || item.photo != nil || item.media != nil
            || item.poll != nil || item.app != nil || item.album != nil || item.forwards != nil || item.forward_message_id != nil {
            throw ChatError.server(code: 0, message: Strings.Outbox.stickerDamaged)
        }
        // Only what a bot's result becomes: its file, or its text, with an optional caption.
        if let result = item.bot_result, !result.valid || item.photo != nil && item.via_bot == nil || item.media != nil && item.via_bot == nil {
            throw ChatError.server(code: 0, message: Strings.Outbox.savedAttachmentDamaged)
        }
        if let via = item.via_bot, !via.valid || item.poll != nil || item.app != nil || item.album != nil || item.forwards != nil
            || item.forward_message_id != nil || item.sticker != nil || item.reply_to_story != nil {
            throw ChatError.server(code: 0, message: Strings.Outbox.savedAttachmentDamaged)
        }
        try validate(photo: item.photo)
        try validate(media: item.media)
    }
    static func validate(photo: PhotoDraft?) throws {
        if let photo, !ChatIDs.isUUID(photo.id) || !isBase64(photo.image) || photo.image.count > OutboxLimits.photoBase64Chars {
            throw ChatError.server(code: 0, message: Strings.Outbox.photoDamaged)
        }
    }
    static func validate(media: MediaDraft?) throws {
        if let media {
            // A big file only goes to the media storage, from disk.
            let limit = media.file != nil ? MediaFile.maxSize : Int64(media.kind == .voice ? OutboxLimits.voiceBytes : OutboxLimits.mediaBytes)
            let count = media.byteCount
            if !ChatIDs.isUUID(media.id) || media.name.utf16.count > OutboxLimits.nameChars || count == 0 || media.size != count || media.size > limit
                || (media.file != nil && !media.bytes.isEmpty) {
                throw ChatError.server(code: 0, message: Strings.Outbox.savedAttachmentDamaged)
            }
        }
    }
}
