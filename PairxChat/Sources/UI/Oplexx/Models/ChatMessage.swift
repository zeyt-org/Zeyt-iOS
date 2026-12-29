// Adapted from Oplexx Models/ChatMessage.swift; upstream provenance: ../../../Upstream/manifest.json
import Foundation

/// Unified protocol for DM and Group messages
protocol ChatMessageProtocol: Identifiable {
    var id: Int { get }
    var senderId: Int { get }
    var text: String { get }
    var createdAt: String { get }
    var editedAt: String? { get }
    var forwardSenderName: String? { get }
    var forwardText: String? { get }
    var attachmentType: AttachmentType? { get }
    var attachmentUrl: String? { get }
    var attachmentThumbUrl: String? { get }
    var attachmentWidth: Int? { get }
    var attachmentHeight: Int? { get }
    var replyToId: Int? { get }
    var reactions: [ReactionSummary] { get }
    var duration: Float? { get }
    var waveform: [UInt8]? { get }
    var fileName: String? { get }
    var fileSize: Int64? { get }
    var entities: [MessageTextEntity] { get }
    /// Pairx: the formatting of `forwardText`.
    var forwardEntities: [MessageTextEntity] { get }
    /// Pairx: the card of a link in the text, as the server fetched it.
    var linkPreviewData: LinkPreviewResponse? { get }
    /// Pairx: the photos and videos of an album this message stands for (`send_album`);
    /// empty for a message of its own.
    var albumTiles: [AlbumTile] { get }

    // Group-specific (defaults provided via extension)
    var chatSenderName: String? { get }
    var chatSenderAvatarUrl: String? { get }
    var isPinned: Bool { get }
    var isRead: Bool { get }
    var replyPreviewData: ReplyPreview? { get }
    /// Pairx: the message is queued on the device (its id is negative) and is not being sent right now.
    var isUnsent: Bool { get }
    /// Pairx: the notes have one reader, so a sent message shows no ticks there; the clock and the red mark stay.
    var hidesTicks: Bool { get }
    /// Pairx: a group's service message, worded; it stands between bubbles and breaks a run of one sender.
    var chatServiceText: String? { get }
    /// Pairx: «Прослушано» of a voice or round video message; false keeps its dot.
    var listenedState: Bool? { get }
}

extension MessageData: ChatMessageProtocol {
    var linkPreviewData: LinkPreviewResponse? { linkPreview }
    var albumTiles: [AlbumTile] { album }
    var chatSenderName: String? { senderName }
    var chatSenderAvatarUrl: String? { senderAvatarUrl }
    var isPinned: Bool { false }
    var replyPreviewData: ReplyPreview? { nil }
    var chatServiceText: String? { serviceText }
    var listenedState: Bool? { listened }
}

extension GroupMessageData: ChatMessageProtocol {
    var chatSenderName: String? { senderName }
    var chatSenderAvatarUrl: String? { senderAvatarUrl }
    var isRead: Bool { true }
    var replyPreviewData: ReplyPreview? { replyPreview }
    var isUnsent: Bool { false }
    var hidesTicks: Bool { false }
    var chatServiceText: String? { nil }
    var forwardEntities: [MessageTextEntity] { [] }
    var linkPreviewData: LinkPreviewResponse? { nil }
    var albumTiles: [AlbumTile] { [] }
    var listenedState: Bool? { nil }
}

extension ChatMessageProtocol {
    /// What stands before the time in small letters: «изм.», and for a protected chat's message whose server time
    /// is not its sender's, «с задержкой». nil when there is nothing to say.
    var metaNote: String? {
        let late = (self as? MessageData)?.delayed == true
        switch (editedAt != nil, late) {
        case (true, true): return L10n.chat.editedShort + " · " + Strings.Chat.sealedDelayedShort
        case (true, false): return L10n.chat.editedShort
        case (false, true): return Strings.Chat.sealedDelayedShort
        case (false, false): return nil
        }
    }
    /// Whether a mark stands beside my message's time: its ticks, or the clock of a queued one.
    func marked(mine: Bool) -> Bool { mine && (id < 0 || !hidesTicks) }
    /// Single line for the reply banner / quote preview / notification —
    /// always returns *something* (falls back to a localized media
    /// placeholder so callers don't have to special-case empty text).
    var previewText: String {
        // Pairx: a spoiler's words stay hidden in a one-line preview, as everywhere a message is plain text.
        if !text.isEmpty { return TextEntity.hidingSpoilers(text, entities.compactMap(\.run)) }
        // Forward bodies live in `forwardText`, so prefer it over a
        // generic "Forwarded message" string.
        if let fwd = forwardText, !fwd.isEmpty { return TextEntity.hidingSpoilers(fwd, forwardEntities.compactMap(\.run)) }
        if forwardSenderName != nil { return L10n.chatPreview.forwarded }
        switch attachmentType {
        case .video: return L10n.chatPreview.video
        case .videoCircle: return L10n.chatPreview.videoCircle
        case .image: return L10n.chatPreview.photo
        case .gif: return L10n.chatPreview.gif
        case .voice: return L10n.chatPreview.voice
        case .file: return fileName ?? L10n.chatPreview.file
        case .call: return text.isEmpty ? Strings.Chat.call : text
        case nil: return ""
        }
    }

    /// Raw text for the chat-list `lastMessageText` slot — the actual
    /// caption (or forwarded body), without media placeholders. The cell
    /// derives "📷 Фото" / "↪ Forwarded" / etc. from the dedicated
    /// `lastMessageAttachmentType` and `lastMessageIsForward` fields, so
    /// stuffing a localized placeholder into the text would duplicate
    /// state and prevent the cell from rendering a richer preview.
    var chatListPreviewText: String? {
        if !text.isEmpty { return text }
        if let fwd = forwardText, !fwd.isEmpty { return fwd }
        return nil
    }
}

// MARK: - Chat Item (messages + date separators)

enum ChatItem: Identifiable {
    case message(any ChatMessageProtocol, MessageGrouping)
    case dateSeparator(Date)

    var id: String {
        switch self {
        case .message(let msg, _): return "msg_\(msg.id)"
        case .dateSeparator(let date):
            // Bucket by start-of-day so the id is stable across paged
            // loads. The previous keying used `timeIntervalSince1970`
            // of the FIRST message of the day, which differs between
            // paginations and made the diffable data source delete
            // and re-insert the separator on every page fetch (visual
            // jump under the new history above).
            let day = Calendar.current.startOfDay(for: date)
            return "date_\(Int(day.timeIntervalSince1970))"
        }
    }
}

struct MessageGrouping: Hashable {
    let isFirstInGroup: Bool
    let isLastInGroup: Bool
    let showFooter: Bool // Signal: hide footer for middle messages in group

    static let standalone = MessageGrouping(isFirstInGroup: true, isLastInGroup: true, showFooter: true)
}

// MARK: - Build chat items from messages

func buildChatItems<T: ChatMessageProtocol>(from messages: [T]) -> [ChatItem] {
    guard !messages.isEmpty else { return [] }
    var items: [ChatItem] = []
    // Each date is read from its string once: the day separator and the grouping with both neighbours ask for it, and
    // this runs over the whole history whenever a message changes.
    let dates = messages.map { Date(isoString: $0.createdAt) }
    let calendar = Calendar.current
    var lastDay: Date?
    var i = 0

    while i < messages.count {
        let msg = messages[i]

        // Date separator
        if let date = dates[i] {
            let day = calendar.startOfDay(for: date)
            if day != lastDay {
                items.append(.dateSeparator(date))
                lastDay = day
            }
        }

        // Pairx: photos stand together only as an album (AlbumFold); one sent after another stays apart.

        // Single message
        // Signal: reactions on the previous message break the cluster
        // Pairx: so does a service message on either side.
        let service = msg.chatServiceText != nil
        let prevSameGroup = i > 0 && !service && messages[i - 1].chatServiceText == nil
            && messages[i - 1].senderId == msg.senderId
            && messages[i - 1].reactions.isEmpty // Signal: reactions break cluster
            && areSameGroup(dates[i - 1], dates[i])
        let nextSameGroup = i < messages.count - 1 && !service && messages[i + 1].chatServiceText == nil
            && messages[i + 1].senderId == msg.senderId
            && msg.reactions.isEmpty // Signal: reactions break cluster
            && areSameGroup(dates[i], dates[i + 1])

        let isFirst = !prevSameGroup
        let isLast = !nextSameGroup

        let grouping = MessageGrouping(
            isFirstInGroup: isFirst,
            isLastInGroup: isLast,
            showFooter: true
        )
        items.append(.message(msg, grouping))
        i += 1
    }
    return items
}

// Signal: 3-minute grouping threshold
private func areSameGroup(_ a: Date?, _ b: Date?) -> Bool {
    guard let da = a, let db = b else { return false }
    return abs(da.timeIntervalSince(db)) < 180
}
