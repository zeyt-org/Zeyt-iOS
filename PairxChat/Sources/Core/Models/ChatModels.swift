import Foundation

// Wire models of the mobile chat protocol. Property names follow
// the JSON so the Swift core, the TypeScript client and the server agree without
// a mapping layer. Identifiers are decimal snowflakes kept as strings.

public struct QuotePreview: Codable, Equatable, Sendable {
    public var id: String
    public var sender_name: String
    public var text: String
    /// A quote: `text` is the part of the message the reply quotes, `quote_offset`
    /// UTF-16 units into it, formatted by `entities`. Absent from a plain reply and from an older server.
    public var entities: [TextEntity]?
    public var quote: Bool?
    public var quote_offset: Int?
    /// A message of another chat: that chat, and its name as the reply's sender saw it. The reply keeps both.
    public var conversation_id: String?
    public var conversation_name: String?
    /// The quoted message's author when the reader may know them: whom a personal name is put over (ChatStore+PersonalNames).
    public var sender_id: String?
    public init(id: String, sender_name: String, text: String, entities: [TextEntity]? = nil, quote: Bool? = nil, quote_offset: Int? = nil,
                conversation_id: String? = nil, conversation_name: String? = nil) {
        self.id = id; self.sender_name = sender_name; self.text = text; self.entities = entities; self.quote = quote
        self.quote_offset = quote_offset; self.conversation_id = conversation_id; self.conversation_name = conversation_name
    }
    /// Kept as it was sent: a quote or a message of another chat does not follow the message's edits.
    public var kept: Bool { quote == true || conversation_id != nil }
}

/// A sealed record of a protected chat as the server gives it (proto/client/messages.proto `Sealed`): bytes in base64.
/// `entry_id`: what the block was sealed for — the message's `client_message_id`, after an edit the edit's.
public struct SealedBlock: Codable, Equatable, Hashable, Sendable {
    public var block: String
    public var group_id: String
    public var ring_version: Int?
    public var entry_id: String
    public var media: [String]?
    public init(block: String, group_id: String, ring_version: Int? = nil, entry_id: String, media: [String]? = nil) {
        self.block = block; self.group_id = group_id; self.ring_version = ring_version; self.entry_id = entry_id; self.media = media
    }
}

/// A person's reactions on a message, sealed (proto/client/messages.proto `SealedReaction`): bytes in base64.
public struct SealedReactionRow: Codable, Equatable, Hashable, Sendable {
    public var user_id: String
    public var block: String
    public var entry_id: String
    public var group_id: String
    public init(user_id: String, block: String, entry_id: String, group_id: String) {
        self.user_id = user_id; self.block = block; self.entry_id = entry_id; self.group_id = group_id
    }
}

/// My draft in a protected chat as the server keeps it for my other devices (`draft_sealed`): a block sealed by the
/// account's own group, bytes in base64.
public struct SealedDraft: Codable, Equatable, Hashable, Sendable {
    public var block: String
    public var entry_id: String
    public var group_id: String
    public init(block: String, entry_id: String, group_id: String) { self.block = block; self.entry_id = entry_id; self.group_id = group_id }
}

/// Where a sealed message stands on this device.
public enum SealedState: String, Codable, Equatable, Sendable {
    /// Being opened: the keys are here or on their way.
    case waiting
    /// This device is not confirmed: «Подтвердите этот iPhone, чтобы читать защищённые чаты».
    case locked
    /// Opened, and its author is who the server says: the message reads as any other.
    case opened
    /// It opened, but its author is not who the server says, or it is not a block of this place: «Не удалось проверить сообщение».
    case unverified
    /// The other person's account key changed and nobody here has compared the code yet.
    case keyChanged
    /// Of a key the other person had before this device was there, and nothing vouches for it here: «На этом устройстве его
    /// не прочитать».
    case earlierKey
    /// Of a key this account had before: the other person may share it («Собеседник может поделиться историей»).
    case ownEarlierKey
    /// The same of a note: «Заметки» have nobody who could share them.
    case ownEarlierNote
    /// Of a group this device cannot come into, or a note whose key is lost: the chat goes on in another group.
    case noKeys
    /// It did not open now (no connection to the group yet): tried again when the connection returns.
    case failed
    /// A group chat's message written before this account joined, as a scheduled one that comes later is: «Отправлено
    /// до вашего входа» (point 7).
    case beforeJoin
    /// The server's own line of a protected chat that it is not the server's to word — who came into a group and went:
    /// not shown; the app words those from the group's verified commits.
    case hidden
}

/// A generation of a protected chat: the MLS group that seals the messages after `from_message_id`.
public struct ChatGeneration: Codable, Equatable, Hashable, Sendable {
    public var group_id: String
    public var from_message_id: String
    public init(group_id: String, from_message_id: String) { self.group_id = group_id; self.from_message_id = from_message_id }
}

/// The part of a message a reply quotes, as the composer holds it: its words and where they start in the message's
/// text (UTF-16 units). The server checks both and takes their formatting from the message.
public struct QuoteDraft: Codable, Equatable, Sendable {
    public var text: String
    public var offset: Int
    public init(text: String, offset: Int) { self.text = text; self.offset = offset }
    /// As the server takes it: up to 1024 UTF-16 units, not only spaces.
    public static let maxUnits = 1024
    public var valid: Bool { offset >= 0 && (1...Self.maxUnits).contains(text.utf16.count) && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// The words of `body` within `range` (UTF-16), without the spaces at its edges; nil without words. Not checked
    /// against the limit: `valid` says that.
    public static func selected(_ range: NSRange, in body: String) -> QuoteDraft? {
        let text = body as NSString
        var range = range
        guard range.location != NSNotFound, range.length > 0, range.location + range.length <= text.length else { return nil }
        let space = CharacterSet.whitespacesAndNewlines
        func blank(_ index: Int) -> Bool { UnicodeScalar(text.character(at: index)).map(space.contains) ?? false }
        while range.length > 0, blank(range.location) { range.location += 1; range.length -= 1 }
        while range.length > 0, blank(range.location + range.length - 1) { range.length -= 1 }
        guard range.length > 0 else { return nil }
        return QuoteDraft(text: text.substring(with: range), offset: range.location)
    }
}

/// The chat a message being answered elsewhere is in, by the name the sender sees it under.
public struct ReplyOrigin: Codable, Equatable, Sendable {
    public var conversation_id: String
    public var conversation_name: String
    public init(conversation_id: String, conversation_name: String) { self.conversation_id = conversation_id; self.conversation_name = conversation_name }
}

public struct Reaction: Codable, Equatable, Sendable {
    public var emoji: String
    public var count: Int
    public var me: Bool
    /// In a group or a community's chat: the latest who put it, up to three, newest first (server feature `reactors`).
    public var recent: [ReactionPerson]?
    public init(emoji: String, count: Int, me: Bool, recent: [ReactionPerson]? = nil) { self.emoji = emoji; self.count = count; self.me = me; self.recent = recent }
}

/// Someone who put a reaction, as the chat names them, with their account for the avatar.
public struct ReactionPerson: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var mobile_account_id: String?
    public init(id: String, name: String, mobile_account_id: String? = nil) { self.id = id; self.name = name; self.mobile_account_id = mobile_account_id }
}

public struct AttachmentMetadata: Codable, Equatable, Sendable {
    public var mime: String?
    public var width: Int?
    public var height: Int?
    public var duration: Double?
    public var waveform: [Int]?
    public var preview: Bool?
    public var size: Int64?
    public init(mime: String? = nil, width: Int? = nil, height: Int? = nil, duration: Double? = nil, waveform: [Int]? = nil, preview: Bool? = nil, size: Int64? = nil) {
        self.mime = mime; self.width = width; self.height = height; self.duration = duration; self.waveform = waveform; self.preview = preview; self.size = size
    }
}

/// `videoCircle` is what a round video message is uploaded as; in a received message it is a `video` marked `round`.
public enum MediaKind: String, Codable, Sendable { case file, video, voice, videoCircle = "video_circle" }

public struct MediaAttachment: Codable, Equatable, Sendable {
    public var id: String
    public var kind: MediaKind
    public var name: String
    public var size: Int64
    public var metadata: AttachmentMetadata?
    /// The server marks a round video message this way, so a client that predates it still shows a video.
    public var round: Bool?
    public init(id: String, kind: MediaKind, name: String, size: Int64, metadata: AttachmentMetadata? = nil, round: Bool? = nil) {
        self.id = id; self.kind = kind; self.name = name; self.size = size; self.metadata = metadata; self.round = round
    }
    public var isVideoCircle: Bool { kind == .videoCircle || (kind == .video && round == true) }
}

/// A sticker of a set the apps carry; the message's text is its emoji.
public struct StickerRef: Codable, Equatable, Hashable, Sendable {
    public var set: String
    public var name: String
    public var emoji: String
    /// The picture of a sticker of a set people make: `/stickers/file/{file}.png`.
    public var file: String?
    /// A video sticker: also `/stickers/file/{file}.webm`; the PNG is its first frame.
    public var video: Bool
    public init(set: String, name: String, emoji: String, file: String? = nil, video: Bool = false) {
        self.set = set; self.name = name; self.emoji = emoji; self.file = file; self.video = video
    }
    enum CodingKeys: String, CodingKey { case set, name, emoji, file, video }
    // The binary protocol and older servers leave `video` out; it is written only when set, so a request reads as before.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        set = try c.decode(String.self, forKey: .set)
        name = try c.decode(String.self, forKey: .name)
        emoji = try c.decodeIfPresent(String.self, forKey: .emoji) ?? ""
        file = try c.decodeIfPresent(String.self, forKey: .file)
        video = try c.decodeIfPresent(Bool.self, forKey: .video) ?? false
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(set, forKey: .set)
        try c.encode(name, forKey: .name)
        try c.encode(emoji, forKey: .emoji)
        try c.encodeIfPresent(file, forKey: .file)
        if video { try c.encode(true, forKey: .video) }
    }
    /// What a list, a reply or a notification says of it: «😂 Стикер».
    public var label: String { "\(emoji) \(Strings.Chat.sticker)".trimmingCharacters(in: .whitespaces) }
}

/// What a message held that this version does not show: the
/// server took it out and says only its kind.
public struct UnsupportedInfo: Codable, Equatable, Hashable, Sendable {
    public var kind: String
    public init(kind: String) { self.kind = kind }
}

/// An invitation to a community sent to a personal chat: the message's text is
/// its link; this is the community and what the invited person answered, which both people see.
public struct SpaceInviteInfo: Codable, Equatable, Hashable, Sendable {
    public var space_id: String
    public var code: String
    public var title: String
    public var photo: String?
    /// Who may answer it.
    public var recipient_id: String
    /// Unset until answered: `joined`, `requested` (the community approves) or `declined`.
    public var answer: String?
    public init(space_id: String, code: String, title: String, photo: String? = nil, recipient_id: String, answer: String? = nil) {
        self.space_id = space_id; self.code = code; self.title = title; self.photo = photo; self.recipient_id = recipient_id; self.answer = answer
    }
}

/// A relic given in a personal chat: the message is the gift itself. The apps show its text
/// since relics left them (the client code is kept under the tag `archive/relics-clients-20261204`).
public struct RelicGiftInfo: Codable, Equatable, Hashable, Sendable {
    public var number: Int
    public var model: String
    public var backdrop: String
    public var pattern: String
    /// Who received it.
    public var recipient_id: String
    public init(number: Int, model: String, backdrop: String, pattern: String, recipient_id: String) {
        self.number = number; self.model = model; self.backdrop = backdrop; self.pattern = pattern; self.recipient_id = recipient_id
    }
}

public struct Message: Codable, Equatable, Sendable {
    public var id: String
    public var conversation_id: String
    public var sender_id: String
    public var text: String
    public var created_at: Double
    public var client_message_id: String?
    public var edited_at: Double?
    public var reply_to_id: String?
    public var reply_preview: QuotePreview?
    public var forward_sender_name: String?
    /// The forwarded message's author when the reader may know them: whom a personal name is put over (ChatStore+PersonalNames).
    public var forward_sender_id: String?
    public var forward_text: String?
    /// A former upload's photo, or the photo of `file`.
    public var photo_id: String? {
        get { storedPhotoID ?? file.flatMap { $0.isPhoto ? $0.object : nil } }
        set { storedPhotoID = newValue }
    }
    public var photo: AttachmentMetadata? {
        get { storedPhoto ?? file.flatMap { $0.isPhoto ? $0.metadata : nil } }
        set { storedPhoto = newValue }
    }
    /// A former upload's file, video or voice message, or the attachment of `file`.
    public var media: MediaAttachment? {
        get { storedMedia ?? file?.attachment }
        set { storedMedia = newValue }
    }
    private var storedPhotoID: String?
    private var storedPhoto: AttachmentMetadata?
    private var storedMedia: MediaAttachment?
    /// A file of the media storage, encrypted by the phone; drawn as `photo_id`/`media`
    /// are, fetched and opened by EncryptedMedia.
    public var file: MediaFile?
    public var reactions: [Reaction]?
    /// A service message of a group; worded by `ServiceText`.
    public var service: ServiceAction?
    /// In a group: the author as the reader may see them, and their account for the avatar.
    public var sender_name: String?
    public var sender_account_id: String?
    /// Members named in the text of a group message.
    public var mentions: [Mention]?
    /// Roles named in the text of a community's chat; whoever they named also finds
    /// themselves in `mentions`.
    public var role_mentions: [RoleMention]?
    /// A message of a thread of a community's chat: its root. The chat's own
    /// history leaves it out.
    public var thread_id: String?
    /// The thread started from this message, as its root shows it.
    public var thread: ThreadInfo?
    /// A post of announcements: how many have read it.
    public var views: Int?
    /// Bold, links, spoilers… of the text and of the forward (`entities`).
    public var entities: [TextEntity]?
    public var forward_entities: [TextEntity]?
    /// The card of the page a link in the text leads to (`link_preview`).
    public var link_preview: LinkPreview?
    /// The album the message is one of (`send_album`): its messages are drawn as one bubble,
    /// the caption is the first one's text.
    public var album_id: String?
    /// A poll as the reader sees it; the text is its question.
    public var poll: Poll?
    /// An app of the apps service; this message is its instance.
    public var app: AppRef?
    /// A reply to a story, a shared story or a mention in one.
    public var story: StoryRef?
    /// When the chat's auto-delete timer erases it, Unix seconds.
    public var expires_at: Double?
    /// «Прослушано» of a voice or round video message: for mine, someone played it; for
    /// another's, I did.
    public var listened: Bool?
    /// A sticker; the text is its emoji.
    public var sticker: StickerRef?
    /// An invitation to a community; the text is its link.
    public var invite: SpaceInviteInfo?
    /// A relic given in a personal chat; the text is a plain line about it.
    public var relic: RelicGiftInfo?
    /// A message of a kind this version does not show, as the server says; `isUnsupported` also catches one it sent bare.
    public var unsupported: UnsupportedInfo?
    /// Sent «через @бот»: the bot whose result this is. In a protected chat it
    /// comes from inside the block. Shown only where the server has `bots`.
    public var via_bot: ViaBot?
    /// Its author is a bot (a bot's personal chat, a group a bot is in).
    public var sender_is_bot: Bool?
    /// A bot's buttons under the message, its keyboard in place of the reader's, and the id of an inline message that
    /// has buttons.
    public var reply_markup: InlineKeyboard?
    public var reply_keyboard: ReplyKeyboard?
    public var inline_id: String?
    /// A message of a protected chat: the block libzeyt opens. The server gives it with no
    /// words; the store fills them in once the block is opened (ChatStore+Sealed.swift).
    public var sealed: SealedBlock?
    /// Where that stands: never on the wire.
    public var sealedState: SealedState?
    /// In a protected chat: each person's reactions on the message as their own sealed block; the store opens them
    /// and counts `reactions` from what they say.
    public var sealed_reactions: [SealedReactionRow]?
    /// The server's time of a sealed message is not the time its sender signed (earlier by more than five minutes, or
    /// later by more than a day): `created_at` is then the sender's, and the message says «с задержкой». Never on the wire.
    public var delayed: Bool? = nil
    /// A protected chat's album: one message with several files, `file` being
    /// the first. nil for a message of one file or none. Never on the wire: the files are inside the block.
    public var files: [MediaFile]? = nil
    /// The picture of a protected chat's link card: a file of the media storage inside the block, not the server's
    /// own picture by `link_preview.id`. Never on the wire.
    public var link_photo: MediaFile? = nil
    /// The words, or the reactions, are as the person here wants them and not yet as the server has them
    /// (ChatStore+Wishes.swift). Never on the wire nor in the cache.
    public var wishedWords: Bool? = nil
    public var wishedReactions: Bool? = nil
    /// Whether its author may change it: the text of a message, or the caption of a photo, video, file or album. A voice
    /// or round video message, a sticker, a poll, an app, a forward and a service line stay as they were sent, and a
    /// story's card with nothing written to it has no text to change.
    public var editable: Bool {
        guard forward_sender_name == nil, service == nil, poll == nil, app == nil, sticker == nil, invite == nil, relic == nil, !isUnsupported else { return false }
        // A sealed message is changed only once this device has read what it says.
        if let state = sealedState ?? (sealed == nil ? nil : .waiting), state != .opened { return false }
        if let media, media.kind == .voice || media.isVideoCircle { return false }
        if story != nil, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        return true
    }
    enum CodingKeys: String, CodingKey {
        case id, conversation_id, sender_id, text, created_at, client_message_id, edited_at, reply_to_id, reply_preview, forward_sender_name, forward_sender_id, forward_text, storedPhotoID = "photo_id", storedPhoto = "photo", storedMedia = "media", reactions, service, sender_name, sender_account_id, mentions, role_mentions, thread_id, thread, views, entities, forward_entities, link_preview, album_id, poll, app, story, expires_at, listened, sticker, file, invite, relic, unsupported, sealed, sealed_reactions, via_bot, sender_is_bot, reply_markup, reply_keyboard, inline_id
    }
    /// Drawn as a notice with a link to update (`Message.unsupportedNotice`): the server says the message is of a kind
    /// this version does not show, or it holds nothing this version can draw — a kind added later that the server
    /// still sent as it is.
    public var isUnsupported: Bool {
        if unsupported != nil { return true }
        // A sealed message that is not open yet says so itself (`sealedNotice`), not «Обновите приложение».
        if let state = sealedState ?? (sealed == nil ? nil : .waiting), state != .opened { return false }
        guard service == nil, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let nothing = forward_text.map { $0.isEmpty } ?? true
        return nothing && forward_sender_name == nil && photo_id == nil && media == nil && file == nil && poll == nil && app == nil
            && story == nil && sticker == nil && invite == nil && relic == nil && link_preview == nil && album_id == nil
    }
    /// «этот iPhone» only where it is one: the Mac compiles this core too.
    private static var sealedLockedText: String {
        #if os(iOS)
        return Strings.Chat.sealedLocked
        #else
        return Strings.Chat.sealedLockedDevice
        #endif
    }
    /// What a sealed message says of itself while this device has not read it:
    /// being opened, waiting for this iPhone to be confirmed, or not its author's — as an open row of such a chat never
    /// is (`ProtectedChats`). nil once it is open, and for any other message.
    public var sealedNotice: (text: String, entities: [TextEntity])? { sealedNotice(held: false) }
    /// `held`: the chat waits for the code of its verified person to be compared, and the screen answers the two links
    /// under the words (`compareKeyURL`, `goOnURL`). A message that waits in a chat that does not gets none: there is
    /// nothing to choose.
    public func sealedNotice(held: Bool) -> (text: String, entities: [TextEntity])? {
        guard let state = sealedState, state != .opened else { return nil }
        let text: String = switch state {
        case .locked: Self.sealedLockedText
        case .unverified: Strings.Chat.sealedUnverified
        case .keyChanged: Strings.Chat.sealedKeyChanged
        case .earlierKey: Strings.Chat.sealedEarlierKey
        case .ownEarlierKey: Strings.Chat.sealedOwnEarlierKey
        case .ownEarlierNote: Strings.Chat.sealedOwnEarlierNote
        case .noKeys: Strings.Chat.sealedNoKeys
        case .beforeJoin: Strings.Chat.sentBeforeJoin
        case .waiting, .failed, .opened, .hidden: Strings.Chat.sealedWaiting
        }
        var entities = [TextEntity(type: "italic", offset: 0, length: text.utf16.count)]
        // «Подтвердить» under the words: the step that confirms this iPhone opens (`Message.confirmDeviceURL`).
        let actions: [(title: String, url: String)] = switch state {
        case .locked: [(Strings.Chat.sealedLockedAction, Message.confirmDeviceURL)]
        case .keyChanged where held: [(Strings.Chat.keyChangedAction, Message.compareKeyURL), (Strings.Chat.keyHoldGoOn, Message.goOnURL)]
        default: []
        }
        var words = text
        for action in actions {
            entities.append(TextEntity(type: "text_link", offset: words.utf16.count + 1, length: action.title.utf16.count, url: action.url))
            words += "\n" + action.title
        }
        return (words, entities)
    }
    /// The link of «Подтвердить» in a protected chat's message on a device that is not confirmed: the app's own, it
    /// leaves the app for nowhere.
    public static let confirmDeviceURL = "zeyt-keys://confirm"
    /// «Сверить код» and «Продолжить без сверки» in a message that waits for the code to be compared.
    public static let compareKeyURL = "zeyt-keys://compare"
    public static let goOnURL = "zeyt-keys://go-on"
    /// The row the screen puts where a chat's protection begins: its id is no
    /// message's, a tap on it opens the explanation.
    public static let protectedStartID = "1"
    /// The row at the top of a protected group chat joined later: «Сообщения до вашего входа не видны».
    public static let beforeJoinID = "1000"
    /// The rows where the person's key changed: ids no message has (server ids are far above).
    public static func keyChangeID(_ index: Int) -> String { String(2 + min(max(index, 0), 997)) }
    /// The service lines of a protected group chat, from its verified commits.
    public static func groupLineID(_ index: Int) -> String { String(1001 + min(max(index, 0), 998)) }
    public static func isKeyChangeID(_ id: String) -> Bool { Int(id).map { (2...999).contains($0) } ?? false }
    /// The notice an unsupported message shows instead of its text: what happened, then a link to the
    /// download page.
    public static var unsupportedNotice: (text: String, entities: [TextEntity]) {
        let notice = Strings.Chat.unsupportedMessage, update = Strings.Chat.unsupportedUpdate
        let text = notice + "\n" + update
        let start = notice.utf16.count + 1
        return (text, [TextEntity(type: "italic", offset: 0, length: notice.utf16.count),
                       TextEntity(type: "text_link", offset: start, length: update.utf16.count, url: Strings.Chat.downloadUrl)])
    }
    public init(id: String, conversation_id: String, sender_id: String, text: String, created_at: Double, client_message_id: String? = nil,
                edited_at: Double? = nil, reply_to_id: String? = nil, reply_preview: QuotePreview? = nil, forward_sender_name: String? = nil,
                forward_text: String? = nil, photo_id: String? = nil, photo: AttachmentMetadata? = nil, media: MediaAttachment? = nil, reactions: [Reaction]? = nil,
                service: ServiceAction? = nil, sender_name: String? = nil) {
        self.id = id; self.conversation_id = conversation_id; self.sender_id = sender_id; self.text = text; self.created_at = created_at
        self.client_message_id = client_message_id; self.edited_at = edited_at; self.reply_to_id = reply_to_id; self.reply_preview = reply_preview
        self.forward_sender_name = forward_sender_name; self.forward_text = forward_text; self.photo_id = photo_id; self.photo = photo
        self.media = media; self.reactions = reactions; self.service = service; self.sender_name = sender_name
    }
}

public struct Conversation: Codable, Equatable, Sendable {
    public var id: String
    public var peer_id: String
    public var name: String
    public var last_text: String
    public var last_at: Double?
    public var unread: Int
    public var blocked: Bool
    public var is_saved: Bool
    public var is_pinned: Bool?
    public var is_muted: Bool?
    public var is_archived: Bool?
    public var marked_unread: Bool?
    public var last_sender_id: String?
    public var last_read: Bool?
    /// Read cursors: previewed message, how far I read, how far the peer read. Nil until anything is read.
    public var last_id: String?
    public var read_id: String?
    public var peer_read_id: String?
    /// Present only when the peer's presence may be shown to me (server feature `presence`).
    public var peer_online: Bool?
    public var peer_seen_at: Double?
    /// The app the peer has open, while they are online and may be seen (server feature `app_activity`).
    public var peer_activity: AppActivity?
    public var mobile_account_id: String?
    /// The peer's username without `@` (server feature `usernames`).
    public var username: String?
    /// Group chats: `group`, or absent / `dm` for a personal dialog and Saved Messages.
    public var kind: String?
    public var member_count: Int?
    public var role: String?
    /// The reader's rights, the bitmask of `GroupRights`.
    public var rights: Int?
    public var unread_mentions: Int?
    public var last_service: ServiceAction?
    /// Who wrote the group's last message, named as the reader may see them.
    public var last_sender_name: String?
    /// The group's photo, by the id it is cached under; absent without one.
    public var photo: String?
    /// The number of the chat's last event.
    public var pts: String?
    /// The message pinned for everyone in the chat, as the reader may see it; absent when nothing is pinned.
    public var pinned: PinnedMessage?
    /// The reader is personally restricted in the group: `rights` already lacks what was
    /// taken; `restricted_until` (Unix seconds) is when it ends, absent for good.
    public var restricted: Bool?
    public var restricted_until: Double?
    /// Join requests waiting, for those who decide them.
    public var pending_requests: Int?
    /// How many messages are pinned for the reader; `pinned` is the latest of them.
    public var pinned_count: Int?
    /// My messages scheduled here.
    public var scheduled_count: Int?
    /// The chat's auto-delete timer in seconds; absent when it is off.
    public var auto_delete: Int?
    /// A group's slow mode in seconds, and when it lets me send next (Unix seconds).
    public var slow_mode: Int?
    public var slow_mode_until: Double?
    /// My draft here as the server keeps it for my other devices, and when it last changed.
    public var draft: String?
    public var draft_at: Double?
    /// A channel's feed row (`kind: channel`) or a community's channel (`kind: section`): its space.
    public var space_id: String?
    /// A personal chat's peer is in my one-way contacts (`is_contact` from new servers, `is_friend` from older ones).
    public var is_friend: Bool?
    public var is_contact: Bool?
    /// An unaccepted incoming message request (`message_requests`): hidden from folders and main unread badge.
    public var is_request: Bool?
    /// The peer's own Zeyt display name when visible (never a private personal name), used on profiles and E2EE forwards/replies.
    public var public_name: String?
    public var isContact: Bool? { is_contact ?? is_friend }
    public var isRequest: Bool { is_request == true }
    /// A protected chat: the last message before protection began; nil for an open chat. A
    /// device that has seen a chat protected never takes an open message in it again (`ProtectedChats`).
    public var e2ee_since: String?
    /// When protection began (seconds Unix): «Защищено с …» in the chat's profile.
    public var e2ee_at: Double?
    /// Its generations, oldest first; the last one seals what is sent now.
    public var generations: [ChatGeneration]?
    /// The last message as its block: the store opens it for the row's line.
    public var last_sealed: SealedBlock?
    /// My draft here as a block; `draft` is then empty.
    public var draft_sealed: SealedDraft?
    /// A protected group chat's name, description and photo, sealed: `name` is
    /// then empty. `profile_sealed_by`: the user who sealed it.
    public var profile_sealed: SealedDraft?
    public var profile_sealed_by: String?
    /// A group chat: the last message before my history begins (I joined after it).
    public var history_from: String?
    /// A personal chat whose peer is a bot: never protected, «Начать» until
    /// the first message, the bot's commands at the composer. In a protected chat the server's word of it is not taken:
    /// the other side there is a person, whatever a replaced server calls them.
    public var peer_is_bot: Bool?
    public var isBot: Bool { peer_is_bot == true && !isProtected }
    /// A personal chat whose peer is an official account of Zeyt (for now @Bots): the blue check by its name.
    public var peer_official: Bool?
    public var isOfficial: Bool { peer_official == true && !isProtected }
    public var isProtected: Bool { e2ee_since != nil }
    /// A community's channel as the app opens it: the community's title and the channel's kind (`text`, `feed`); never on the wire.
    public var spaceTitle: String?
    public var sectionKind: String?
    public var isGroup: Bool { kind == "group" }
    /// A channel of a community: many people as in a group, but its members and settings are the
    /// community's.
    public var isSection: Bool { kind == "section" }
    /// Many people write here: authors are named, mentions and rights apply — a group or a community's channel.
    public var isShared: Bool { isGroup || isSection }
    public init(id: String, peer_id: String, name: String, last_text: String = "", last_at: Double? = nil, unread: Int = 0, blocked: Bool = false,
                is_saved: Bool = false, is_pinned: Bool? = nil, is_muted: Bool? = nil, is_archived: Bool? = nil, marked_unread: Bool? = nil,
                last_sender_id: String? = nil, last_read: Bool? = nil, last_id: String? = nil, read_id: String? = nil, peer_read_id: String? = nil,
                mobile_account_id: String? = nil) {
        self.id = id; self.peer_id = peer_id; self.name = name; self.last_text = last_text; self.last_at = last_at; self.unread = unread
        self.blocked = blocked; self.is_saved = is_saved; self.is_pinned = is_pinned; self.is_muted = is_muted; self.is_archived = is_archived
        self.marked_unread = marked_unread; self.last_sender_id = last_sender_id; self.last_read = last_read; self.last_id = last_id
        self.read_id = read_id; self.peer_read_id = peer_read_id; self.mobile_account_id = mobile_account_id
    }
}

public struct Person: Codable, Equatable, Sendable {
    public var id: String
    /// What the searcher may see: personal name when set, otherwise Zeyt name or `@username` when hidden.
    public var name: String
    public var mobile_account_id: String?
    public var username: String?
    /// Found by the beginning of the username, not among the people the searcher already knows.
    public var global: Bool?
    /// The person's own Zeyt display name when visible (never a private personal name).
    public var public_name: String?
    public init(id: String, name: String, mobile_account_id: String? = nil, username: String? = nil, global: Bool? = nil, public_name: String? = nil) {
        self.id = id; self.name = name; self.mobile_account_id = mobile_account_id; self.username = username; self.global = global; self.public_name = public_name
    }
}

/// Personal chat folder; conversation ids are rechecked by the server on every read.
public struct ChatFolder: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var conversation_ids: [String]
    public var exclude_muted: Bool
    public var exclude_read: Bool
    /// Chat types and chats left out (the server's code chats.proto `FolderRules`); nil from a server before them.
    public var rules: FolderRules?
    public init(id: String, name: String, conversation_ids: [String], exclude_muted: Bool, exclude_read: Bool, rules: FolderRules? = nil) {
        self.id = id; self.name = name; self.conversation_ids = conversation_ids; self.exclude_muted = exclude_muted; self.exclude_read = exclude_read
        self.rules = rules
    }
}

/// A folder's chat types. The notes are none of them.
public enum FolderKind: String, CaseIterable, Codable, Sendable {
    case friends = "contacts", others, groups, communities

    public init?(rawValue: String) {
        switch rawValue {
        case "contacts", "friends": self = .friends
        case "others": self = .others
        case "groups": self = .groups
        case "communities": self = .communities
        default: return nil
        }
    }

    public var rawValue: String {
        switch self {
        case .friends: return "contacts"
        case .others: return "others"
        case .groups: return "groups"
        case .communities: return "communities"
        }
    }

    /// The type of a chat of the list; nil for the notes, a community's channel, and a personal chat whose contact status is
    /// not known yet.
    public static func of(kind: String?, saved: Bool, friend: Bool?) -> FolderKind? {
        if saved { return nil }
        switch kind {
        case "group": return .groups
        case nil, "dm": return friend.map { $0 ? .friends : .others }
        default: return nil
        }
    }
}

/// What a folder takes in beyond the chats added by hand.
public struct FolderRules: Codable, Equatable, Sendable {
    public var include_kinds: [String]
    /// Archived chats taken in by their type are left out; a chat added by hand stays.
    public var exclude_archived: Bool
    /// Chats left out by hand, never one added by hand.
    public var exclude_ids: [String]
    public init(include_kinds: [String] = [], exclude_archived: Bool = false, exclude_ids: [String] = []) {
        self.include_kinds = include_kinds; self.exclude_archived = exclude_archived; self.exclude_ids = exclude_ids
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        include_kinds = try c.decodeIfPresent([String].self, forKey: .include_kinds) ?? []
        exclude_archived = try c.decodeIfPresent(Bool.self, forKey: .exclude_archived) ?? false
        exclude_ids = try c.decodeIfPresent([String].self, forKey: .exclude_ids) ?? []
    }
    public var kinds: Set<FolderKind> { Set(include_kinds.compactMap(FolderKind.init(rawValue:))) }
}

/// Whether a chat is in a folder: added by hand, or of a type the folder takes in (an archived
/// one only while archived chats are not left out); never when left out by hand; muted and read chats leave a folder
/// that leaves them out, also those added by hand. The list, its tabs' counters and the server agree on it.
public struct FolderMembership: Equatable, Sendable {
    public let included: Set<String>
    public let excluded: Set<String>
    public let kinds: Set<FolderKind>
    public let excludeMuted: Bool
    public let excludeRead: Bool
    public let excludeArchived: Bool

    public init(conversationIDs: [String], excludeMuted: Bool, excludeRead: Bool, rules: FolderRules?) {
        included = Set(conversationIDs)
        excluded = Set(rules?.exclude_ids ?? [])
        kinds = rules?.kinds ?? []
        self.excludeMuted = excludeMuted; self.excludeRead = excludeRead
        excludeArchived = rules?.exclude_archived ?? false
    }
    public init(_ folder: ChatFolder) {
        self.init(conversationIDs: folder.conversation_ids, excludeMuted: folder.exclude_muted, excludeRead: folder.exclude_read, rules: folder.rules)
    }

    public func contains(id: String, kind: FolderKind?, muted: Bool, unread: Bool, archived: Bool) -> Bool {
        if excluded.contains(id) { return false }
        let taken = included.contains(id) || kind.map { kinds.contains($0) && !(excludeArchived && archived) } == true
        return taken && !(excludeMuted && muted) && !(excludeRead && !unread)
    }
    public func contains(_ c: Conversation) -> Bool {
        guard !c.isRequest else { return false }
        return contains(id: c.id, kind: FolderKind.of(kind: c.kind, saved: c.is_saved, friend: c.isContact), muted: c.is_muted == true,
                        unread: UnreadCounter.isUnreadChat(c), archived: c.is_archived == true)
    }
}

/// A message found by the list-wide search; opening it jumps inside its conversation.
public struct ChatListHit: Codable, Equatable, Sendable {
    public var id: String
    public var conversation_id: String
    public var sender_id: String
    public var text: String
    public var created_at: Double
    /// Of a community's chat, which is no row of the list: the community, its title and the chat's name.
    public var space_id: String?
    public var space_title: String?
    public var section_name: String?
    public init(id: String, conversation_id: String, sender_id: String, text: String, created_at: Double, space_id: String? = nil, space_title: String? = nil,
                section_name: String? = nil) {
        self.id = id; self.conversation_id = conversation_id; self.sender_id = sender_id; self.text = text; self.created_at = created_at
        self.space_id = space_id; self.space_title = space_title; self.section_name = section_name
    }
}

/// A `changed` frame. `read` carries whose cursor moved and where to instead of a `message_id`;
/// `message` carries the new message itself. `seq` counts the account's events, so a skipped number is a missed event.
public struct ChatChange: Equatable, Sendable {
    public var event: String?
    public var conversation_id: String?
    public var message_id: String?
    public var reader_id: String?
    public var read_id: String?
    public var seq: UInt64?
    public var message: Message?
    /// The number of this change in its chat's event log; nil from servers without it.
    public var pts: Int64?
    /// `event: space`: a new message in a community's channel not on screen, and whether it
    /// mentions me.
    public var space_id: String?
    public var mention: Bool
    /// The mention is in this thread or these comments (`thread_hints`): the channel's own count does not grow.
    public var thread_id: String?
    public init(event: String? = nil, conversation_id: String? = nil, message_id: String? = nil, reader_id: String? = nil, read_id: String? = nil,
                seq: UInt64? = nil, message: Message? = nil, pts: Int64? = nil, space_id: String? = nil, mention: Bool = false, thread_id: String? = nil) {
        self.event = event; self.conversation_id = conversation_id; self.message_id = message_id; self.reader_id = reader_id; self.read_id = read_id
        self.seq = seq; self.message = message; self.pts = pts; self.space_id = space_id; self.mention = mention; self.thread_id = thread_id
    }
}

/// What a block is known by here. A block belongs to its chat: the same id in another one is another block, and what
/// was opened in one chat says nothing in the other.
struct SealedEntry: Hashable, Sendable {
    let chat: String
    let id: String
    init(chat: String, id: String) { self.chat = chat; self.id = id }
    init?(_ message: Message) {
        guard let sealed = message.sealed else { return nil }
        self.init(chat: message.conversation_id, id: sealed.entry_id)
    }
}

/// An answer with rows of one chat, the one that was asked about. What may be shown of a row is asked of the chat it
/// names: one that names another chat is not of this answer.
protocol RowsOfOneChat {
    mutating func keep(only chat: String)
}
extension MessagePage: RowsOfOneChat {
    mutating func keep(only chat: String) { messages.removeAll { $0.conversation_id != chat } }
}

public struct MessagePage: Codable, Equatable, Sendable {
    public var messages: [Message]
    public var next_cursor: String?
    /// Of a page around a message or after one (`history_around`): what `after` takes next; none at the newest message.
    public var newer_cursor: String?
    public init(messages: [Message], next_cursor: String? = nil, newer_cursor: String? = nil) { self.messages = messages; self.next_cursor = next_cursor; self.newer_cursor = newer_cursor }
}

/// Text shown for a message in previews and quotes; attachments get a label like the server does.
/// The chat list's last-message line, worded as the server words it in `list`.
public func listPreview(_ message: Message) -> String {
    if let service = message.service { return ServiceText.describe(service, actor: message.sender_name, actorID: message.sender_id) }
    // A sticker's text is its emoji; the list names it «😹 Стикер», as the server's `preview` does.
    if let sticker = message.sticker { return sticker.label }
    if !message.text.isEmpty { return TextEntity.hidingSpoilers(message.text, message.entities) }
    if let forward = message.forward_text, !forward.isEmpty { return TextEntity.hidingSpoilers(forward, message.forward_entities) }
    // An album without a caption, as the server names it in the list.
    if message.album_id != nil { return Strings.Chat.album }
    if message.photo_id != nil { return Strings.Chat.previewPhoto }
    if message.media?.isVideoCircle == true { return Strings.Composer.videoMessage }
    switch message.media?.kind {
    case .video, .videoCircle: return Strings.Chat.previewVideo
    case .voice: return Strings.Chat.previewVoice
    case .file: return Strings.Chat.previewFile
    case nil: return ""
    }
}

public func messageText(_ message: Message) -> String {
    if let service = message.service { return ServiceText.describe(service, actor: message.sender_name, actorID: message.sender_id) }
    if let app = message.app { return "🧩 " + app.name }
    if let sticker = message.sticker { return sticker.label }
    if !message.text.isEmpty { return TextEntity.hidingSpoilers(message.text, message.entities) }
    if let forward = message.forward_text, !forward.isEmpty { return TextEntity.hidingSpoilers(forward, message.forward_entities) }
    if message.photo_id != nil { return Strings.Chat.previewPhoto }
    guard let media = message.media else { return "" }
    if media.isVideoCircle { return Strings.Composer.videoMessage }
    switch media.kind {
    case .video, .videoCircle: return Strings.Chat.previewVideo
    case .voice: return Strings.Chat.previewVoice
    case .file: return media.name
    }
}

/// An app in a message: its public id (zeyt.me/app/<id>) and the name it had when sent.
public struct AppRef: Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    /// The instance's start_param, when an app sent itself here (`pairx.share.toChat`): whoever opens it gets it.
    public var start: String?
    /// Its live card as I see it.
    public var card: AppCard?
    /// Who of the others is in it now, by first name: the open chat's view
    /// state sets it, it is never stored.
    public var present: [String] = []
    public init(id: String, name: String, start: String? = nil, card: AppCard? = nil) { self.id = id; self.name = name; self.start = start; self.card = card }
    /// 128 random bits in base62, as the apps service makes them.
    public static func isID(_ value: String) -> Bool { value.count == 22 && value.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.alphanumerics.contains($0) } }
    /// A start_param as the apps service takes it: up to 64 of `[A-Za-z0-9_-]`.
    public static func isStart(_ value: String) -> Bool { AppsHash.isSegment(value) }

    private enum CodingKeys: String, CodingKey { case id, name, start, card }
}

/// The live card of an app's message, set by the app open there: a line
/// under its name («Счёт 3:2») and whether it is my turn — then the card's button says «Ваш ход».
public struct AppCard: Codable, Equatable, Hashable, Sendable {
    public var text: String?
    public var your_turn: Bool
    public var updated_at: Double
    public init(text: String?, your_turn: Bool, updated_at: Double = 0) { self.text = text; self.your_turn = your_turn; self.updated_at = updated_at }

    /// The server's line, still one line of up to 60 characters here: a card never grows a bubble.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let raw = try? c.decodeIfPresent(String.self, forKey: .text)
        let line = raw.map { $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }.map { String($0.prefix(Self.textLimit)) }
        text = line?.isEmpty == false ? line : nil
        your_turn = (try? c.decodeIfPresent(Bool.self, forKey: .your_turn)) ?? false
        updated_at = (try? c.decodeIfPresent(Double.self, forKey: .updated_at)) ?? 0
    }

    private enum CodingKeys: String, CodingKey { case text, your_turn, updated_at }

    /// A card with neither a line nor my turn shows nothing.
    public var isEmpty: Bool { text == nil && !your_turn }
    public static let textLimit = 60
    public static let turnLimit = 20
}

/// Who is in the apps of a chat now.
public enum AppPresence {
    /// `app_present`'s `apps` of `conversation`: by message, the users in the order they came; anything else is left out.
    public static func parse(_ apps: [Item], conversation: String) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for item in apps where item.conversation_id == conversation {
            guard let message = item.message_id, ChatIDs.isSnowflake(message), let users = item.users else { continue }
            var ids: [String] = []
            for id in users where ChatIDs.isDigits(id) && !ids.contains(id) { ids.append(id) }
            if !ids.isEmpty { out[message] = ids }
        }
        return out
    }

    /// One of `app_present`'s `apps`.
    public struct Item: Codable, Equatable, Sendable {
        public var conversation_id: String?
        public var message_id: String?
        public var users: [String]?
        public init(conversation_id: String?, message_id: String?, users: [String]?) {
            self.conversation_id = conversation_id; self.message_id = message_id; self.users = users
        }
    }

    /// The card's line: «В приложении: Анна», «… Анна и Пётр», «… Анна, Пётр и ещё 3».
    public static func line(_ names: [String]) -> String? {
        switch names.count {
        case 0: return nil
        case 1: return Strings.Presence.inAppOne(names[0])
        case 2: return Strings.Presence.inAppTwo(names[0], names[1])
        default: return Strings.Presence.inAppMore(names[0], names[1], names.count - 2)
        }
    }
}

/// The app someone has open, shown where their «в сети» is, as Discord shows what one plays: its ID, its name as the apps service gives it, and since when (Unix seconds).
public struct AppActivity: Codable, Equatable, Hashable, Sendable {
    public var app_id: String
    public var name: String
    public var since: Double
    public init(app_id: String, name: String, since: Double = 0) { self.app_id = app_id; self.name = name; self.since = since }

    /// `{app_id, name, since}`; nil without an app's ID or a name.
    public static func parse(_ value: Any?) -> AppActivity? {
        guard let o = value as? [String: Any], let app = o["app_id"] as? String, AppRef.isID(app) || AppsHash.isSegment(app),
              let name = (o["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return AppActivity(app_id: app, name: String(name.prefix(64)), since: (o["since"] as? NSNumber)?.doubleValue ?? 0)
    }

    /// Never fails the conversation it comes in: one without a name is simply not shown (`shown`).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app_id = (try? c.decodeIfPresent(String.self, forKey: .app_id)) ?? ""
        name = String(((try? c.decodeIfPresent(String.self, forKey: .name)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        since = (try? c.decodeIfPresent(Double.self, forKey: .since)) ?? 0
    }
    private enum CodingKeys: String, CodingKey { case app_id, name, since }

    /// Itself when it names an app; nil otherwise.
    public var shown: AppActivity? { app_id.isEmpty || name.isEmpty ? nil : self }
}
