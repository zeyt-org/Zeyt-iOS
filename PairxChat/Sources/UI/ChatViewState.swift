import Foundation

struct PairxConversation: Equatable {
    let id: String
    let peer_id: String
    let name: String
    let last_text: String
    let last_at: Double?
    let unread: Int
    let blocked: Bool
    let is_saved: Bool
    let is_pinned: Bool?
    let is_muted: Bool?
    var is_archived: Bool?
    /// A protected chat: the lock in its header; and the other person's account, for «Код безопасности».
    var protected = false
    var peer_account: String? = nil
    var marked_unread: Bool?
    var last_sender_id: String?
    var last_read: Bool?
    var avatar_url: String?
    var username: String? = nil
    /// Group chats.
    var kind: String? = nil
    /// A personal chat's peer is in my contacts; nil while unknown (the folders' «Контакты» and «Не контакты»).
    var is_friend: Bool? = nil
    /// An unaccepted incoming message request: lives in «Запросы» at the top of the chat list.
    var is_request = false
    /// The peer's own Zeyt display name when visible (never a private personal name), used by local search.
    var public_name: String? = nil
    /// A personal chat with a bot: «бот» under its name, no call button.
    var is_bot = false
    /// An official account of Zeyt (@Bots): the blue check by its name in the list and the header.
    var is_official = false
    var folderKind: FolderKind? { FolderKind.of(kind: kind, saved: is_saved, friend: is_friend) }
    var member_count: Int? = nil
    var role: String? = nil
    /// The reader's rights in the group, `GroupRights`.
    var rights: Int? = nil
    var unread_mentions: Int? = nil
    /// The last message I read: where a look into the chat puts «Непрочитанные сообщения» (ChatPeek.swift).
    var read_id: String? = nil
    /// «Вы» or the author of a group's last message; nil for a service message and in a personal dialog.
    var last_sender_name: String? = nil
    /// The message pinned for everyone: the bar over the conversation.
    var pinned_id: String? = nil
    var pinned_text: String? = nil
    /// Whether the reader may pin and unpin here.
    var can_pin = false
    /// Why the composer is closed (a group closed to members, or my own restriction), or nil.
    var composer_restriction: String? = nil
    /// A community's chat where I only read for now, timed out or before accepting its rules, and why; `rules_pending`: the
    /// closed field opens the rules. No new reactions or votes then either.
    var barred: String? = nil
    var rules_pending = false
    var may_react = true
    var may_vote = true
    /// The person was verified and their key changed: the chat waits for the code to be compared (KeyHoldBar).
    var key_hold = false
    /// Join requests waiting, for those who decide them.
    var pending_requests: Int? = nil
    /// Who is typing there right now, worded («печатает…», «Анна печатает…»); nil when nobody is.
    var typing_text: String? = nil
    /// A community's channel: its community's title and its kind (`text`, `feed`).
    var space_id: String? = nil
    var space_title: String? = nil
    var section_kind: String? = nil
    /// The thread open over this chat; nil in the chat itself.
    var thread: ThreadInfo? = nil
    /// The reader may start a thread from a message here; the chat has threads to list.
    var can_start_thread = false
    var threads_supported = false
    /// The open thread is the reader's to rename and archive; they keep order (close it).
    var thread_manages = false
    var keeps_order = false
    var isSection: Bool { kind == "section" }
    /// A community's channel is drawn as a group's chat: authors named, mentions, moderation; it has no page of its own.
    var isGroup: Bool { kind == "group" || isSection }
    /// The avatar's colour, as on the chat's row (`ChatListItem.colorSeed`).
    var colorSeed: Int { UIAvatarView.colorSeed(id: isGroup || peer_id.isEmpty ? id : peer_id, name: name) }

    func presentation() throws -> ConversationData {
        guard let id = Int(id), let peer = isGroup ? 0 : Int(peer_id) else { throw ChatViewStateError.invalidID }
        var data = ConversationData(id: id, friend: ConversationFriend(id: peer, fullName: name, avatarUrl: avatar_url),
                                    lastMessageText: last_text, lastMessageAt: last_at.map(isoDate),
                                    unreadCount: unread, lastMessageSenderId: last_sender_id.flatMap { Int($0) },
                                    lastMessageIsRead: last_read ?? false, isSaved: is_saved,
                                    isPinned: is_pinned ?? false, isMuted: is_muted ?? false)
        data.markedUnread = marked_unread ?? false
        data.isBot = is_bot
        data.isOfficial = is_official
        data.isGroup = isGroup; data.memberCount = member_count; data.lastMessageSenderName = last_sender_name
        data.unreadMentions = unread_mentions ?? 0
        return data
    }
}
struct PairxMessage: Decodable, Equatable {
    struct Metadata: Decodable, Equatable { let width: Int?; let height: Int?; let duration: Float?; let waveform: [UInt8]? }
    struct Media: Decodable, Equatable { let id: String; let kind: String; let name: String; let size: Int64; let metadata: Metadata? }
    var photo: Metadata?
    let id: String
    let conversation_id: String
    let sender_id: String
    let text: String
    let created_at: Double
    var edited_at: Double?
    var reply_to_id: String?
    var forward_sender_name: String?
    var forward_text: String?
    var reactions: [ReactionSummary]?
    var photo_id: String?
    var media: Media?
    struct Reply: Decodable, Equatable {
        let id: String; let sender_name: String; let text: String
        /// A quote, formatted by `entities`; a message of another chat and its name.
        var entities: [TextEntity]? = nil
        var quote: Bool? = nil
        var quote_offset: Int? = nil
        var conversation_id: String? = nil
        var conversation_name: String? = nil
    }
    var reply_preview: Reply?
    var attachment_url: String?
    var attachment_thumb_url: String?
    /// Computed by the chat store from the conversation's read cursors; absent in search results and media lists.
    var is_read: Bool?
    /// A sealed message whose server time is not its sender's (`Message.delayed`): «с задержкой» beside its time.
    var delayed: Bool? = nil
    /// The author's name over a group message from someone else, and their avatar beside it.
    var sender_name: String? = nil
    var sender_avatar_url: String? = nil
    /// A group's service message, worded for the reader: drawn as a centred line instead of a bubble.
    var poll: Poll? = nil
    var app: AppRef? = nil
    var service_text: String? = nil
    var service_target: String? = nil
    /// Members named in the text, highlighted like links.
    var mentions: [Mention]? = nil
    /// Roles named in a community's chat, highlighted as mentions are.
    var role_mentions: [RoleMention]? = nil
    /// The thread under this message in its chat; none inside the thread itself.
    var thread: ThreadInfo? = nil
    /// A post of announcements: how many have read it.
    var views: Int? = nil
    /// Bold, links, spoilers… of the text and of the forward.
    var entities: [TextEntity]? = nil
    var forward_entities: [TextEntity]? = nil
    /// The card of a link in the text, and where its picture is.
    var link_preview: LinkPreview? = nil
    var link_photo_url: String? = nil
    /// A reply to a story, a shared story or a mention in one.
    var story: StoryRef? = nil
    /// The album the message is one of; its items are drawn as one bubble (AlbumFold).
    var album_id: String? = nil
    /// A personal chat's call record and its title for the reader: drawn as a call bubble.
    var call: CallRecord? = nil
    var call_title: String? = nil
    /// «Прослушано» of a voice or round video message: the dot stays while it is false.
    var listened: Bool? = nil
    /// A sticker: drawn by ChatStickerCell, without a bubble.
    var sticker: StickerRef? = nil
    /// An invitation to a community: drawn by ChatInviteCell as a card.
    var invite: SpaceInviteInfo? = nil
    var invite_photo_url: String? = nil
    /// Sent through an inline bot: its username, for «через @бот» over the content.
    var via_bot: String? = nil
    var reply_markup: InlineKeyboard? = nil
    func presentation() throws -> MessageData {
        guard let id = Int(id), let conversation = Int(conversation_id), let sender = Int(sender_id),
              reply_to_id == nil || Int(reply_to_id!) != nil else { throw ChatViewStateError.invalidID }
        let kind: AttachmentType? = call != nil ? .call : photo_id != nil ? .image : media.map { $0.kind == "voice" ? .voice : $0.kind == "video_circle" ? .videoCircle : $0.kind == "video" ? .video : .file }
        let metadata = photo ?? media?.metadata
        var data = MessageData(id: id, conversationId: conversation, senderId: sender, text: call_title ?? text,
                           isRead: is_read ?? false, createdAt: isoDate(created_at), editedAt: edited_at.map(isoDate),
                           forwardSenderName: forward_sender_name, forwardText: forward_text,
                           attachmentType: kind, attachmentUrl: attachment_url,
                           attachmentThumbUrl: attachment_thumb_url, attachmentWidth: metadata?.width, attachmentHeight: metadata?.height,
                           replyToId: reply_to_id.flatMap(Int.init), reactions: reactions ?? [],
                           duration: call.map { $0.duration.map(Float.init) } ?? metadata?.duration, waveform: metadata?.waveform, fileName: media?.name, fileSize: media?.size)
        data.call = call
        data.senderName = sender_name; data.senderAvatarUrl = sender_avatar_url; data.serviceText = service_text; data.poll = poll; data.story = story
        data.app = app
        data.sticker = sticker
        data.invite = invite
        data.invitePhotoUrl = invite_photo_url
        data.viaBot = via_bot
        data.botButtons = reply_markup?.rows ?? []
        data.thread = thread
        data.views = views
        data.albumId = album_id
        data.listened = listened
        data.serviceTarget = service_target.flatMap(Int.init)
        data.delayed = delayed == true
        // A role that named me comes in `mentions` too, at its own place: it shows as the role, not as my name.
        let roles = (role_mentions ?? []).compactMap { r in Int(r.role_id).map { MessageTextEntity(range: NSRange(location: r.offset, length: r.length), kind: .roleMention(roleId: $0)) } }
        data.entities = (mentions ?? []).filter { m in !roles.contains { $0.range == NSRange(location: m.offset, length: m.length) } }
            .compactMap { m in Int(m.user_id).map { MessageTextEntity(range: NSRange(location: m.offset, length: m.length), kind: .mention(userId: $0)) } }
            + roles + (entities ?? []).compactMap(MessageTextEntity.init)
        data.forwardEntities = (forward_entities ?? []).compactMap(MessageTextEntity.init)
        data.linkPreview = link_preview.flatMap { card in
            card.showable ? LinkPreviewResponse(success: true, title: card.title, description: card.description, image: link_photo_url, siteName: card.site_name, url: card.url) : nil
        }
        return data
    }
}
struct ChatViewState {
    let account: String
    let selfID: String
    let dark: Bool
    let status: String
    /// Conversations whose peer is typing right now.
    var typing: Set<String> = []
    /// «в сети» or the last visit of the open conversation's peer; nil when it is not shown.
    var presence: String? = nil
    /// The server accepts round video messages; only then the composer offers its camera mode.
    var videoCircles: Bool = false
    let error: String
    let loading: Bool
    let connected: Bool
    let conversations: [PairxConversation]
    /// My communities, each one row among the chats: its photo and second line.
    struct Community: Equatable {
        let summary: SpaceSummary; let photo: String?; let activity: String
        /// As the folder editor lists the chats to pick from.
        var folderEntry: PairxConversation {
            PairxConversation(id: summary.id, peer_id: "", name: summary.title, last_text: activity, last_at: summary.last_at, unread: 0, blocked: false, is_saved: false,
                              is_pinned: summary.is_pinned, is_muted: summary.is_muted, is_archived: summary.is_archived, avatar_url: photo, kind: "community")
        }
    }
    /// A community's chat open: its community's chats and rooms, for the strip over it (ChatChannelStrip).
    var channelStrip: [ChatChannelStrip.Item] = []
    /// The chats and communities a folder may hold.
    var folderEntries: [PairxConversation] { conversations + communities.map(\.folderEntry) }
    var communities: [Community] = []
    /// The server reads a whole community at once («Прочитать» on its row).
    var spaceRead = false
    let messages: [PairxMessage]
    var selected: PairxConversation?
    let drafts: [String: String]
    let draftRevision: Int
    let draft: String
    let editing: Bool
    let replyName: String?
    let replyText: String?
    /// The reply's quote and, for a message of another chat, that chat's name.
    var replyQuote: String? = nil
    var replyChat: String? = nil
    /// The server keeps quotes: «Цитировать» and «Ответить в другом чате» are offered.
    var quotes = false
    /// The message being answered, as the reply options show it (QuoteSheetController).
    struct ReplyTarget: Equatable {
        let id: String
        let sender: String
        let body: String
        let entities: [TextEntity]
        let quote: QuoteDraft?
    }
    var replyTarget: ReplyTarget? = nil
    /// Where the reader left this chat scrolled up (ReadingMarks); the list opens there.
    var readingMark: ReadingMark? = nil
    let hasMore: Bool
    /// The part of the history shown when it does not end at the newest message, and how many came there meanwhile
    /// (ChatStore+Window.swift).
    var part: Int? = nil
    var newWhileAway = 0
    struct Person: Equatable {
        let id: String; let name: String
        var public_name: String? = nil
        var username: String? = nil
        /// Found by the beginning of the username: someone the user does not know yet.
        var global = false
    }
    /// A message queued on the device. `text` is a one-line label; the rest is what its bubble in the conversation shows.
    struct Pending: Equatable {
        let key: String; let text: String; let status: String; let error: String?
        var conversation = ""
        var body = ""
        /// The formatting of `body`, so that the bubble looks as it will once sent.
        var entities: [TextEntity] = []
        /// Seconds since the epoch.
        var queuedAt: Double? = nil
        var replyTo: String? = nil
        /// The part of the replied message it quotes.
        var replyQuote: String? = nil
        /// Where the cell finds the queued photo; see `ChatViewStateBuilder.queuedPhoto`.
        var photoURL: String? = nil
        /// The recording of a queued round video on this device, so its bubble plays before it is sent.
        var mediaURL: String? = nil
        /// A queued video's first frame in the image cache; see `ChatViewStateBuilder.videoPicture`.
        var posterURL: String? = nil
        var media: PairxMessage.Media? = nil
        /// A queued app: its card shows at once, «Открыть» waits for the server.
        var app: AppRef? = nil
        var sticker: StickerRef? = nil
        /// A queued album: its photos and videos as they will stand in its bubble.
        var album: [AlbumTile] = []
        /// Saved while there was no connection: it goes out by itself once the connection is back.
        var waiting = false
        /// On its way, but nothing of it has gone to the chat: it can still be deleted.
        var cancellable = false
        /// Its file is on its way and can still be stopped; words alone are cancellable too, but only for a blink.
        var fileCancellable: Bool { cancellable && (media != nil || photoURL != nil || !album.isEmpty) }
        var sending: Bool { status == "sending" }
        /// Neither in flight nor waiting: only the user can send it again.
        var failed: Bool { !sending && !waiting }
    }
    let active: Bool
    let messageSearch: Bool
    let searchQuery: String
    let searchResults: [PairxMessage]
    let searchBusy: Bool
    let searchHasMore: Bool
    let pending: [Pending]
    let attachmentName: String?
    let canSend: Bool
    let highlight: String
    var highlightRevision = 0
    let mediaTicket: String
    let mediaOrigin: String
    /// The server accepts reports about messages and users.
    let reportsSupported: Bool?
    // List; absent until the server advertises `chat_list`.
    struct Folder: Equatable {
        let id: String; let name: String; let conversation_ids: [String]; let exclude_muted: Bool; let exclude_read: Bool
        var rules = FolderRules()
        var membership: FolderMembership { FolderMembership(conversationIDs: conversation_ids, excludeMuted: exclude_muted, excludeRead: exclude_read, rules: rules) }
    }
    struct Hit: Equatable {
        let id: String; let conversation_id: String; let sender_id: String; let text: String; let created_at: Double
        /// In a community's channel: the community, its name and the channel's.
        var space_id: String? = nil; var space_title: String? = nil; var section_name: String? = nil
    }
    struct ListSearch: Equatable { let query: String; let people: [Person]; let messages: [Hit]; let busy: Bool; let hasMore: Bool; let error: String }
    let chatList: Bool?
    /// The list's header (search, stories, «Изм.») once the server has offered `chat_list`: it stays through a dropped
    /// connection, the background and the next launch instead of collapsing and pushing the rows back and forth.
    var chatListShown = false
    let folders: [Folder]?
    let folderError: String?
    let listSearch: ListSearch?
    /// The server has group chats: the new-chat screen offers to create one.
    var groups = false
    /// The photo waiting in the composer, for the thumbnail in its banner.
    var attachmentPhoto: PhotoDraft?
    /// The video waiting in the composer: where its first frame is in the image cache, and its length.
    struct VideoAttachment: Equatable { let id: String; let image: String; let duration: Double? }
    var attachmentVideo: VideoAttachment?
    /// Calls can be placed: the header offers one in a personal chat. The server has them; whether
    /// the chat is connected right now is `callsOnline`, so the header keeps its shape through a short drop.
    var calls = false
    var callsOnline = false
    /// What the title says about the connection, only once a state has lasted (ChatStore+Connection.swift).
    var banner: ConnectionBanner = .none
    /// The chat stopped for good (access refused); `status` says why and a tap retries.
    var stopped = false
    /// The chat lost its connection and is retrying (not while it connects for the first time).
    var offline = false
    /// Who types in the open conversation, worded («Анна печатает…»); nil while nobody does.
    var typingLabel: String? = nil
    /// Who types in the open group, by user id, the first longest (its photo beside the typing bubble); empty elsewhere.
    var typingSenders: [String] = []
    /// Reactions may be any emoji: «+» on the reaction bar opens them all.
    var reactionsAny = false
    /// The server names who put reactions: «N реакций» in a group's message menu opens them (server feature `reactors`).
    var reactorsSupported = false
    /// `error` is a failed load a tap repeats, not a notice to read («Фото слишком большое»).
    var errorRetry = false
    /// Members suggested for the «@» being typed in a group.
    var mentionSuggestions: [Person] = []
    /// The composer's inline query and its results, over the composer.
    struct BotInlineView: Equatable {
        var bot: String
        var queryID: String?
        /// What the bot asks for, while nothing is typed after its name.
        var placeholder: String?
        var phase: BotInline.Phase
        var items: [BotInlineItem]
        var button: BotInlineButton?
        var more: Bool
        var loadingMore: Bool
        /// A protected chat's results being prepared, by result: the message's key and the share done.
        struct Take: Equatable { var key: String; var share: Double }
        var takes: [String: Take]
    }
    var botInline: BotInlineView? = nil
    /// A recent inline bot: its username, and its name and chat id once its page is known (the avatar's colour).
    struct RecentBot: Equatable { var username: String; var name: String; var user: String? }
    /// The field holds only «@»: the inline bots used last.
    var recentBots: [RecentBot] = []
    /// One command row in the «/» menu (1:1 bot chat or group/community chat with multiple bots).
    struct BotCommandEntry: Equatable {
        var command: BotCommand
        var botUsername: String? = nil
        var showUsername: Bool = false
    }
    /// A personal chat with a bot: its commands for the «/» menu, custom menu button and «Начать» before the first message.
    struct BotChat: Equatable {
        var userID: String = ""
        var username: String
        var commands: [BotCommand]
        var needsStart: Bool
        var about: String? = nil
        var menuButton: BotMenuButton? = nil
    }
    var botChat: BotChat? = nil
    /// Slash commands of bots in the open group or community section (`bot_group_commands`).
    var groupBotCommands: [BotCommandEntry] = []
    /// Live streaming draft from a bot (`ServerFrame.bot_draft`) docked above the composer.
    struct BotDraftView: Equatable {
        var senderID: String
        var senderName: String?
        var draftID: String
        var text: String
        var entities: [TextEntity]
    }
    var botDraft: BotDraftView? = nil
    /// The bot's keyboard of the open chat, or the reply it asks for.
    struct BotKeyboard: Equatable {
        var messageID: String
        var rows: [[ReplyKeyboardButton]]
        var resize: Bool
        var placeholder: String?
        var forceReply: Bool
        /// A one-time keyboard already used: it stays behind the button by the field.
        var folded = false
    }
    var botKeyboard: BotKeyboard? = nil
    /// The open group: members online, and my unread mentions the «@» button goes through.
    var groupOnline: Int? = nil
    var mentionCount = 0
    /// The open chat's pinned messages, newest first.
    struct Pin: Equatable { let id: String; let text: String; let onlyMe: Bool }
    var pins: [Pin] = []
    /// The server takes polls: a group's attachments offer «Опрос».
    var polls = false
    /// The server takes apps: the attachments offer «Приложение».
    var apps = false
    /// How many photos and videos one send takes here (ChatStore.mediaPickLimit).
    var mediaPickLimit = 10
    /// The server keeps formatting (`entities`): the composer offers «Форматирование».
    var formatting = false
    /// Held «Отправить» offers «Отправить без звука» and «Отправить позже».
    var silentSend = false
    /// The open chat takes stickers from me: the composer shows their button.
    var stickers = false
    var scheduleSend = false
    /// My messages waiting in the open chat: a calendar by the field opens them.
    var scheduledCount = 0
    /// What the open group's empty field says while slow mode holds me.
    var slowModeHint: String? = nil
    /// The formatting of the message being edited, so that the composer shows it as it was.
    var editEntities: [TextEntity] = []
    /// The card of the link being typed, over the composer.
    var composerLink: LinkPreview? = nil
    /// Photos and videos picked together, over the composer as a strip until they go as an album.
    struct AlbumItem: Equatable { let key: String; let image: String; let video: Bool }
    var composerAlbum: [AlbumItem] = []
}
enum ChatViewStateError: Error { case invalidID }

/// A queued message is drawn as a bubble of its own; the Oplexx cells take a negative id for "not on the server yet".
extension ChatViewState.Pending {
    /// Stable for the queue key, which is a UUID.
    var bubbleID: Int { Self.bubbleID(key: key) }
    static func bubbleID(key: String) -> Int {
        guard let uuid = UUID(uuidString: key) else { return -1 - abs(key.hashValue % (1 << 48)) }
        let b = uuid.uuid
        return -1 - [b.0, b.1, b.2, b.3, b.4, b.5].reduce(0) { $0 << 8 | Int($1) }
    }
    /// `notBefore` keeps the bubble below the history even when it was queued before the newest message came.
    func presentation(conversation: Int, sender: Int, notBefore: Double) -> MessageData {
        let kind: AttachmentType? = album.first.map { $0.video ? .video : .image }
            ?? (photoURL != nil ? .image : posterURL != nil ? .video : media.map { $0.kind == "voice" ? .voice : $0.kind == "video_circle" ? .videoCircle : .file })
        // A video is sized by what the picker measured, as it will stand once sent.
        let size = posterURL != nil ? media?.metadata : nil
        var data = MessageData(id: bubbleID, conversationId: conversation, senderId: sender, text: body.isEmpty && kind == nil ? text : body,
                               isRead: false, createdAt: isoDate(max(queuedAt ?? Date().timeIntervalSince1970, notBefore)), attachmentType: kind,
                               attachmentUrl: album.first?.url ?? photoURL ?? posterURL ?? mediaURL, attachmentThumbUrl: posterURL,
                               attachmentWidth: size?.width, attachmentHeight: size?.height,
                               replyToId: replyTo.flatMap { Int($0) }, duration: media?.metadata?.duration, waveform: media?.metadata?.waveform,
                               fileName: media?.name, fileSize: media?.size)
        data.isUnsent = failed
        data.app = app
        data.sticker = sticker
        data.album = album
        data.entities = entities.compactMap(MessageTextEntity.init)
        return data
    }
}
private func isoDate(_ seconds: Double) -> String {
    // One formatter for every message of every state the chat is drawn from, not one each.
    Date.isoPlain.string(from: Date(timeIntervalSince1970: seconds))
}
