// Adapted from Oplexx Models/ChatItem.swift; upstream provenance: ../../../Upstream/manifest.json
import Foundation

/// Unified chat list item — merges DMs and groups into one sorted list.
enum ChatListItem: Identifiable, Hashable {
    case dm(ConversationData)
    case group(GroupData)

    var id: String {
        switch self {
        case .dm(let c): return "dm_\(c.id)"
        case .group(let g): return "group_\(g.id)"
        }
    }

    var name: String {
        switch self {
        case .dm(let c): return c.isSaved ? "" : c.friend.fullName
        case .group(let g): return g.name
        }
    }

    var avatarUrl: String? {
        switch self {
        case .dm(let c): return c.friend.avatarUrl
        case .group(let g): return g.avatarUrl
        }
    }

    var lastMessageText: String? {
        switch self {
        case .dm(let c): return c.lastMessageText
        case .group(let g): return g.lastMessageText
        }
    }

    var lastMessageAt: Date? {
        let str: String?
        switch self {
        case .dm(let c): str = c.lastMessageAt
        case .group(let g): str = g.lastMessageAt
        }
        return str.flatMap { Date(isoString: $0) }
    }

    var unreadCount: Int {
        switch self {
        case .dm(let c): return c.unreadCount
        case .group(let g): return g.unreadCount
        }
    }

    var isPinned: Bool {
        switch self {
        case .dm(let c): return c.isPinned
        case .group(let g): return g.isPinned
        }
    }

    var pinnedAt: Date? {
        let str: String?
        switch self {
        case .dm(let c): str = c.pinnedAt
        case .group(let g): str = g.pinnedAt
        }
        return str.flatMap { Date(isoString: $0) }
    }

    /// The colour of the avatar: a person's own id in a personal chat, so they look the same in a group and its
    /// members list; the chat's id for a group.
    var colorSeed: Int {
        switch self {
        case .dm(let c): return c.isGroup || c.friend.id == 0 ? c.id : c.friend.id
        case .group(let g): return g.id
        }
    }

    var numericId: Int {
        switch self {
        case .dm(let c): return c.id
        case .group(let g): return g.id
        }
    }

    var isSaved: Bool {
        if case .dm(let c) = self { return c.isSaved }
        return false
    }

    var isGroup: Bool {
        switch self {
        case .dm(let c): return c.isGroup
        case .group: return true
        }
    }

    var isMuted: Bool {
        switch self {
        case .dm(let c): return c.isMuted
        case .group(let g): return g.isMuted
        }
    }

    var lastMessageEntities: [MessageTextEntity] {
        switch self {
        case .dm(let c): return c.lastMessageEntities
        case .group(let g): return g.lastMessageEntities
        }
    }

    var lastMessageAttachmentType: AttachmentType? {
        switch self {
        case .dm(let c): return c.lastMessageAttachmentType
        case .group(let g): return g.lastMessageAttachmentType
        }
    }

    var lastMessageIsForward: Bool {
        switch self {
        case .dm(let c): return c.lastMessageIsForward
        case .group(let g): return g.lastMessageIsForward
        }
    }

    // For DMs
    var friendId: Int? {
        if case .dm(let c) = self { return c.friend.id }
        return nil
    }

    var lastMessageSenderId: Int? {
        if case .dm(let c) = self { return c.lastMessageSenderId }
        return nil
    }

    var lastMessageIsRead: Bool {
        if case .dm(let c) = self { return c.lastMessageIsRead }
        return true
    }

    // For groups
    var groupId: Int? {
        if case .group(let g) = self { return g.id }
        return nil
    }

    var lastMessageSenderName: String? {
        switch self {
        case .dm(let c): return c.lastMessageSenderName
        case .group(let g): return g.lastMessageSenderName
        }
    }

    var unreadMentions: Int {
        if case .dm(let c) = self { return c.unreadMentions }
        return 0
    }

    var memberCount: Int? {
        switch self {
        case .dm(let c): return c.memberCount
        case .group(let g): return g.memberCount
        }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: ChatListItem, rhs: ChatListItem) -> Bool {
        lhs.id == rhs.id
    }
}

extension GroupData: Hashable {
    static func == (lhs: GroupData, rhs: GroupData) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
