// Adapted from Oplexx Models/Conversation.swift; upstream provenance: ../../../Upstream/manifest.json
import Foundation

struct ConversationFriend: Codable, Identifiable, Hashable {
    let id: Int
    let fullName: String
    var username: String?
    var avatarUrl: String?

    enum CodingKeys: String, CodingKey {
        case id, username
        case fullName = "full_name"
        case avatarUrl = "avatar_url"
    }
}

struct ConversationData: Codable, Identifiable, Hashable {
    let id: Int
    let friend: ConversationFriend
    var lastMessageText: String?
    var lastMessageAt: String?
    var unreadCount: Int
    var lastMessageSenderId: Int?
    var lastMessageIsRead: Bool
    var isSaved: Bool
    var isPinned: Bool
    var pinnedAt: String?
    var isMuted: Bool = false
    /// Formatting entities of the last message (for chat-list preview rendering).
    var lastMessageEntities: [MessageTextEntity] = []
    /// Attachment type of the last message; used as a fallback preview
    /// (e.g. "📷 Фото") when `lastMessageText` is empty.
    var lastMessageAttachmentType: AttachmentType?
    /// True when the last message is a forward (server populates this
    /// from `forward_from_name IS NOT NULL`). Lets the chat list render a
    /// localized "📩 Forwarded message" placeholder for caption-less
    /// forwards that would otherwise have an empty preview.
    var lastMessageIsForward: Bool = false
    /// Pairx: the member marked this chat unread by hand (not encoded).
    var markedUnread: Bool = false
    /// Pairx bots: a personal chat with a bot.
    var isBot = false
    /// An official account of Zeyt (@Bots): the blue check after its name.
    var isOfficial = false
    /// Pairx group chats; not encoded. A group has no peer: `friend` carries its title.
    var isGroup = false
    var memberCount: Int?
    /// «Вы» or the author of a group's last message, shown before it in the list.
    var lastMessageSenderName: String?
    /// Unread mentions of me in a group: the «@» mark on its row.
    var unreadMentions = 0

    enum CodingKeys: String, CodingKey {
        case id, friend
        case lastMessageText = "last_message_text"
        case lastMessageAt = "last_message_at"
        case unreadCount = "unread_count"
        case lastMessageSenderId = "last_message_sender_id"
        case lastMessageIsRead = "last_message_is_read"
        case isSaved = "is_saved"
        case isPinned = "is_pinned"
        case pinnedAt = "pinned_at"
        case isMuted = "is_muted"
    }

    init(
        id: Int, friend: ConversationFriend, lastMessageText: String? = nil,
        lastMessageAt: String? = nil, unreadCount: Int = 0,
        lastMessageSenderId: Int? = nil, lastMessageIsRead: Bool = false,
        isSaved: Bool = false, isPinned: Bool = false, pinnedAt: String? = nil,
        isMuted: Bool = false,
        lastMessageEntities: [MessageTextEntity] = [],
        lastMessageAttachmentType: AttachmentType? = nil
    ) {
        self.id = id; self.friend = friend; self.lastMessageText = lastMessageText
        self.lastMessageAt = lastMessageAt; self.unreadCount = unreadCount
        self.lastMessageSenderId = lastMessageSenderId; self.lastMessageIsRead = lastMessageIsRead
        self.isSaved = isSaved; self.isPinned = isPinned; self.pinnedAt = pinnedAt
        self.isMuted = isMuted
        self.lastMessageEntities = lastMessageEntities
        self.lastMessageAttachmentType = lastMessageAttachmentType
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        friend = try c.decode(ConversationFriend.self, forKey: .friend)
        lastMessageText = try c.decodeIfPresent(String.self, forKey: .lastMessageText)
        lastMessageAt = try c.decodeIfPresent(String.self, forKey: .lastMessageAt)
        unreadCount = try c.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0
        lastMessageSenderId = try c.decodeIfPresent(Int.self, forKey: .lastMessageSenderId)
        lastMessageIsRead = try c.decodeIfPresent(Bool.self, forKey: .lastMessageIsRead) ?? false
        isSaved = try c.decodeIfPresent(Bool.self, forKey: .isSaved) ?? false
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        pinnedAt = try c.decodeIfPresent(String.self, forKey: .pinnedAt)
        isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        lastMessageEntities = []
    }
}

struct MessageData: Codable, Identifiable {
    let id: Int
    let conversationId: Int
    let senderId: Int
    let text: String
    var isRead: Bool
    let createdAt: String
    var editedAt: String?
    var forwardSenderName: String?
    var forwardText: String?
    var attachmentType: AttachmentType?
    var attachmentUrl: String?
    var attachmentThumbUrl: String?
    var attachmentWidth: Int?
    var attachmentHeight: Int?
    var replyToId: Int?
    var reactions: [ReactionSummary]
    var duration: Float?
    var waveform: [UInt8]?
    var fileName: String?
    var fileSize: Int64?
    var entities: [MessageTextEntity] = []
    /// Pairx: the formatting of `forwardText` (`entities`).
    var forwardEntities: [MessageTextEntity] = []
    /// Pairx: the card of a link in the text (`link_preview`).
    var linkPreview: LinkPreviewResponse? = nil
    /// Pairx: queued on the device and not in flight; never part of the JSON.
    var isUnsent = false
    /// Pairx: a message of the notes, which shows no ticks once sent; never part of the JSON.
    var hidesTicks = false
    /// Pairx: moves whenever the message it was made from changed (PairxChatController.present); nil for what has no
    /// stable source (a queued bubble, an album's bubble). The list measures a row again only when it moved; never
    /// part of the JSON.
    var revision: Int? = nil
    /// Pairx albums (`send_album`): the album the message is one of, and, on the message that
    /// stands for it, its items as tiles (AlbumFold).
    var albumId: String? = nil
    var album: [AlbumTile] = []
    /// Pairx group chats: the author as the reader may see them, their avatar, and the worded
    /// text of a service message, which is drawn as a centred line instead of a bubble.
    var senderName: String? = nil
    var senderAvatarUrl: String? = nil
    var serviceText: String? = nil
    /// The message a service line is about (a pin): a tap on the line goes to it.
    var serviceTarget: Int? = nil
    /// Pairx protected chats: the time shown is its sender's, not the server's.
    var delayed = false
    /// Pairx polls: drawn as a poll bubble instead of text.
    var poll: Poll? = nil
    /// Pairx apps: drawn as an app card instead of text.
    var app: AppRef? = nil
    /// Pairx stories: a reply to a story, a shared story or a mention, drawn as a story card.
    var story: StoryRef? = nil
    /// Pairx calls: the record a call bubble draws; `text` is its title.
    var call: CallRecord? = nil
    /// Pairx: «Прослушано»: a voice or round video message keeps its dot while false.
    var listened: Bool? = nil
    /// Pairx stickers: drawn by ChatStickerCell instead of a bubble.
    var sticker: StickerRef? = nil
    /// An invitation to a community: drawn by ChatInviteCell as a card.
    var invite: SpaceInviteInfo? = nil
    var invitePhotoUrl: String? = nil
    /// Pairx: the thread started from this message, shown under it.
    var thread: ThreadInfo? = nil
    /// Pairx: a post of announcements, how many have read it; set only there.
    var views: Int? = nil
    /// Pairx bots: sent through this inline bot, «через @бот» over the content.
    var viaBot: String? = nil
    /// Pairx bots: the buttons under a bot's message.
    var botButtons: [[InlineButton]] = []

    enum CodingKeys: String, CodingKey {
        case id, text, reactions, duration, waveform
        case conversationId = "conversation_id"
        case senderId = "sender_id"
        case isRead = "is_read"
        case createdAt = "created_at"
        case editedAt = "edited_at"
        case forwardSenderName = "forward_sender_name"
        case forwardText = "forward_text"
        case attachmentType = "attachment_type"
        case attachmentUrl = "attachment_url"
        case attachmentThumbUrl = "attachment_thumb_url"
        case attachmentWidth = "attachment_width"
        case attachmentHeight = "attachment_height"
        case replyToId = "reply_to_id"
        case fileName = "file_name"
        case fileSize = "file_size"
    }

    init(
        id: Int, conversationId: Int, senderId: Int, text: String,
        isRead: Bool, createdAt: String, editedAt: String? = nil,
        forwardSenderName: String? = nil, forwardText: String? = nil,
        attachmentType: AttachmentType? = nil, attachmentUrl: String? = nil,
        attachmentThumbUrl: String? = nil, attachmentWidth: Int? = nil, attachmentHeight: Int? = nil,
        replyToId: Int? = nil, reactions: [ReactionSummary] = [],
        duration: Float? = nil, waveform: [UInt8]? = nil,
        fileName: String? = nil, fileSize: Int64? = nil,
        entities: [MessageTextEntity] = []
    ) {
        self.id = id; self.conversationId = conversationId; self.senderId = senderId
        self.text = text; self.isRead = isRead; self.createdAt = createdAt
        self.editedAt = editedAt; self.forwardSenderName = forwardSenderName
        self.forwardText = forwardText; self.attachmentType = attachmentType
        self.attachmentUrl = attachmentUrl; self.attachmentThumbUrl = attachmentThumbUrl
        self.attachmentWidth = attachmentWidth; self.attachmentHeight = attachmentHeight
        self.replyToId = replyToId; self.reactions = reactions
        self.duration = duration; self.waveform = waveform
        self.fileName = fileName; self.fileSize = fileSize
        self.entities = entities
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        conversationId = try c.decode(Int.self, forKey: .conversationId)
        senderId = try c.decode(Int.self, forKey: .senderId)
        text = try c.decode(String.self, forKey: .text)
        isRead = try c.decode(Bool.self, forKey: .isRead)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        editedAt = try c.decodeIfPresent(String.self, forKey: .editedAt)
        forwardSenderName = try c.decodeIfPresent(String.self, forKey: .forwardSenderName)
        forwardText = try c.decodeIfPresent(String.self, forKey: .forwardText)
        attachmentType = try c.decodeIfPresent(AttachmentType.self, forKey: .attachmentType)
        attachmentUrl = try c.decodeIfPresent(String.self, forKey: .attachmentUrl)
        attachmentThumbUrl = try c.decodeIfPresent(String.self, forKey: .attachmentThumbUrl)
        attachmentWidth = try c.decodeIfPresent(Int.self, forKey: .attachmentWidth)
        attachmentHeight = try c.decodeIfPresent(Int.self, forKey: .attachmentHeight)
        replyToId = try c.decodeIfPresent(Int.self, forKey: .replyToId)
        reactions = (try? c.decode([ReactionSummary].self, forKey: .reactions)) ?? []
        duration = try c.decodeIfPresent(Float.self, forKey: .duration)
        waveform = try c.decodeIfPresent([UInt8].self, forKey: .waveform)
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
        fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize)
        // entities never serialized to JSON — only arrive via proto path
        entities = []
    }
}

// MARK: - MessageTextEntity Codable stub

extension MessageTextEntity: Codable {
    // Not used over the wire (proto path only), but Codable conformance keeps
    // MessageData Codable. We encode/decode nothing.
    init(from decoder: Decoder) throws {
        // Unreachable in normal flows; return a no-op entity that callers filter.
        self.range = NSRange(location: 0, length: 0)
        self.kind = .bold
    }
    func encode(to encoder: Encoder) throws {}
}

enum AttachmentType: String, Codable {
    case image
    case video
    case voice
    case videoCircle = "video_circle"
    case file
    case call
    /// Animated image. Used ONLY in chat-list previews
    /// (`lastMessageAttachmentType`) so the list can show "GIF" instead of
    /// "Фото". Per-message attachments still arrive as `.image` — GIF
    /// playback is detected from the downloaded blob's magic bytes.
    case gif
}

struct ConversationsResponse: Codable {
    let success: Bool
    let conversations: [ConversationData]
}

struct MessagesResponse: Codable {
    let success: Bool
    let messages: [MessageData]
    let nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case success, messages
        case nextCursor = "next_cursor"
    }
}

struct SendMessageResponse: Codable {
    let success: Bool
    let message: MessageData
}
