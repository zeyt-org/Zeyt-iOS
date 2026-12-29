// Adapted from Oplexx Models/Group.swift; upstream provenance: ../../../Upstream/manifest.json
import Foundation

struct AdminPermissions: Codable {
    var canDeleteMessages: Bool
    var canKickMembers: Bool
    var canPinMessages: Bool
    var canEditInfo: Bool
    var canAddMembers: Bool
    var canPromote: Bool

    enum CodingKeys: String, CodingKey {
        case canDeleteMessages = "can_delete_messages"
        case canKickMembers = "can_kick_members"
        case canPinMessages = "can_pin_messages"
        case canEditInfo = "can_edit_info"
        case canAddMembers = "can_add_members"
        case canPromote = "can_promote"
    }

    static let all = AdminPermissions(
        canDeleteMessages: true, canKickMembers: true, canPinMessages: true,
        canEditInfo: true, canAddMembers: true, canPromote: true
    )
}

struct GroupMemberPermissions: Codable {
    var membersCanSendMessages: Bool
    var membersCanSendMedia: Bool
    var membersCanAddMembers: Bool
    var membersCanPinMessages: Bool
    var membersCanEditInfo: Bool

    enum CodingKeys: String, CodingKey {
        case membersCanSendMessages = "members_can_send_messages"
        case membersCanSendMedia = "members_can_send_media"
        case membersCanAddMembers = "members_can_add_members"
        case membersCanPinMessages = "members_can_pin_messages"
        case membersCanEditInfo = "members_can_edit_info"
    }

    static let defaults = GroupMemberPermissions(
        membersCanSendMessages: true, membersCanSendMedia: true,
        membersCanAddMembers: true, membersCanPinMessages: false,
        membersCanEditInfo: true
    )
}

struct GroupData: Codable, Identifiable {
    let id: Int
    var name: String
    var description: String?
    var avatarUrl: String?
    var creatorId: Int?
    var memberCount: Int
    var unreadCount: Int
    var lastMessageText: String?
    var lastMessageAt: String?
    var lastMessageSenderName: String?
    var myRole: GroupRole
    var isMuted: Bool
    var isPinned: Bool
    var myPermissions: AdminPermissions?
    var memberPermissions: GroupMemberPermissions?
    var postsEnabled: Bool
    var channelsEnabled: Bool
    var pinnedAt: String?
    var isPublic: Bool
    var inviteCode: String?
    var tag: String?
    /// Formatting entities of the last message (for chat-list preview rendering).
    var lastMessageEntities: [MessageTextEntity] = []
    /// Attachment type of the last message; used as a fallback preview
    /// ("📷 Photo" etc.) when `lastMessageText` is empty.
    var lastMessageAttachmentType: AttachmentType?
    /// Same semantics as `ConversationData.lastMessageIsForward` — the
    /// server marks it true when the latest message in the group is a
    /// forward, so the chat-list can render a localized "Forwarded"
    /// placeholder for caption-less forwards.
    var lastMessageIsForward: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, name, description
        case avatarUrl = "avatar_url"
        case creatorId = "creator_id"
        case memberCount = "member_count"
        case unreadCount = "unread_count"
        case lastMessageText = "last_message_text"
        case lastMessageAt = "last_message_at"
        case lastMessageSenderName = "last_message_sender_name"
        case myRole = "my_role"
        case isMuted = "is_muted"
        case isPinned = "is_pinned"
        case myPermissions = "my_permissions"
        case memberPermissions = "member_permissions"
        case postsEnabled = "posts_enabled"
        case channelsEnabled = "channels_enabled"
        case pinnedAt = "pinned_at"
        case isPublic = "is_public"
        case inviteCode = "invite_code"
        case tag
    }

    init(id: Int, name: String, description: String? = nil, avatarUrl: String? = nil,
         creatorId: Int? = nil, memberCount: Int, unreadCount: Int = 0,
         lastMessageText: String? = nil, lastMessageAt: String? = nil,
         lastMessageSenderName: String? = nil,
         myRole: GroupRole = .member, isMuted: Bool = false, isPinned: Bool = false,
         myPermissions: AdminPermissions? = nil, memberPermissions: GroupMemberPermissions? = nil,
         postsEnabled: Bool = false, channelsEnabled: Bool = false, pinnedAt: String? = nil) {
        self.id = id; self.name = name; self.description = description
        self.avatarUrl = avatarUrl; self.creatorId = creatorId
        self.memberCount = memberCount; self.unreadCount = unreadCount
        self.lastMessageText = lastMessageText; self.lastMessageAt = lastMessageAt
        self.lastMessageSenderName = lastMessageSenderName
        self.myRole = myRole; self.isMuted = isMuted; self.isPinned = isPinned
        self.myPermissions = myPermissions; self.memberPermissions = memberPermissions
        self.postsEnabled = postsEnabled; self.channelsEnabled = channelsEnabled
        self.pinnedAt = pinnedAt
        self.isPublic = false; self.inviteCode = nil; self.tag = nil
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        avatarUrl = try c.decodeIfPresent(String.self, forKey: .avatarUrl)
        creatorId = try c.decodeIfPresent(Int.self, forKey: .creatorId)
        memberCount = try c.decodeIfPresent(Int.self, forKey: .memberCount) ?? 0
        unreadCount = try c.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0
        lastMessageText = try c.decodeIfPresent(String.self, forKey: .lastMessageText)
        lastMessageAt = try c.decodeIfPresent(String.self, forKey: .lastMessageAt)
        lastMessageSenderName = try c.decodeIfPresent(String.self, forKey: .lastMessageSenderName)
        myRole = try c.decodeIfPresent(GroupRole.self, forKey: .myRole) ?? .member
        isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        myPermissions = try c.decodeIfPresent(AdminPermissions.self, forKey: .myPermissions)
        memberPermissions = try c.decodeIfPresent(GroupMemberPermissions.self, forKey: .memberPermissions)
        postsEnabled = try c.decodeIfPresent(Bool.self, forKey: .postsEnabled) ?? false
        channelsEnabled = try c.decodeIfPresent(Bool.self, forKey: .channelsEnabled) ?? false
        pinnedAt = try c.decodeIfPresent(String.self, forKey: .pinnedAt)
        isPublic = try c.decodeIfPresent(Bool.self, forKey: .isPublic) ?? false
        inviteCode = try c.decodeIfPresent(String.self, forKey: .inviteCode)
        tag = try c.decodeIfPresent(String.self, forKey: .tag)
    }


}

enum GroupRole: String, Codable {
    case admin
    case member
}

struct GroupMember: Codable, Identifiable {
    var id: Int { userId }
    let userId: Int
    let fullName: String
    var username: String?
    var avatarUrl: String?
    var role: GroupRole
    var permissions: AdminPermissions?

    enum CodingKeys: String, CodingKey {
        case fullName = "full_name"
        case userId = "user_id"
        case username
        case avatarUrl = "avatar_url"
        case role
        case permissions
    }
}

struct GroupMessageData: Codable, Identifiable {
    let id: Int
    let groupId: Int
    let senderId: Int
    let senderName: String
    var senderAvatarUrl: String?
    let text: String
    var replyToId: Int?
    var replyPreview: ReplyPreview?
    var forwardSenderName: String?
    var forwardText: String?
    var attachmentType: AttachmentType?
    var attachmentUrl: String?
    var attachmentThumbUrl: String?
    var attachmentWidth: Int?
    var attachmentHeight: Int?
    var isPinned: Bool
    var reactions: [ReactionSummary]
    var editedAt: String?
    let createdAt: String
    var duration: Float?
    var waveform: [UInt8]?
    var fileName: String?
    var fileSize: Int64?
    var entities: [MessageTextEntity] = []

    enum CodingKeys: String, CodingKey {
        case id, text, reactions, duration, waveform
        case groupId = "group_id"
        case senderId = "sender_id"
        case senderName = "sender_name"
        case senderAvatarUrl = "sender_avatar_url"
        case replyToId = "reply_to_id"
        case replyPreview = "reply_preview"
        case forwardSenderName = "forward_sender_name"
        case forwardText = "forward_text"
        case attachmentType = "attachment_type"
        case attachmentUrl = "attachment_url"
        case attachmentThumbUrl = "attachment_thumb_url"
        case attachmentWidth = "attachment_width"
        case attachmentHeight = "attachment_height"
        case isPinned = "is_pinned"
        case editedAt = "edited_at"
        case createdAt = "created_at"
        case fileName = "file_name"
        case fileSize = "file_size"
    }

    init(
        id: Int, groupId: Int, senderId: Int, senderName: String,
        senderAvatarUrl: String? = nil, text: String, replyToId: Int? = nil,
        replyPreview: ReplyPreview? = nil, forwardSenderName: String? = nil,
        forwardText: String? = nil, attachmentType: AttachmentType? = nil,
        attachmentUrl: String? = nil, attachmentThumbUrl: String? = nil,
        attachmentWidth: Int? = nil, attachmentHeight: Int? = nil,
        isPinned: Bool = false, reactions: [ReactionSummary] = [],
        editedAt: String? = nil, createdAt: String,
        duration: Float? = nil, waveform: [UInt8]? = nil,
        fileName: String? = nil, fileSize: Int64? = nil,
        entities: [MessageTextEntity] = []
    ) {
        self.id = id; self.groupId = groupId; self.senderId = senderId
        self.senderName = senderName; self.senderAvatarUrl = senderAvatarUrl
        self.text = text; self.replyToId = replyToId; self.replyPreview = replyPreview
        self.forwardSenderName = forwardSenderName; self.forwardText = forwardText
        self.attachmentType = attachmentType; self.attachmentUrl = attachmentUrl
        self.attachmentThumbUrl = attachmentThumbUrl
        self.attachmentWidth = attachmentWidth; self.attachmentHeight = attachmentHeight
        self.isPinned = isPinned
        self.reactions = reactions; self.editedAt = editedAt; self.createdAt = createdAt
        self.duration = duration; self.waveform = waveform
        self.fileName = fileName; self.fileSize = fileSize
        self.entities = entities
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        groupId = try c.decode(Int.self, forKey: .groupId)
        senderId = try c.decode(Int.self, forKey: .senderId)
        senderName = try c.decode(String.self, forKey: .senderName)
        senderAvatarUrl = try c.decodeIfPresent(String.self, forKey: .senderAvatarUrl)
        text = try c.decode(String.self, forKey: .text)
        replyToId = try c.decodeIfPresent(Int.self, forKey: .replyToId)
        replyPreview = try c.decodeIfPresent(ReplyPreview.self, forKey: .replyPreview)
        forwardSenderName = try c.decodeIfPresent(String.self, forKey: .forwardSenderName)
        forwardText = try c.decodeIfPresent(String.self, forKey: .forwardText)
        attachmentType = try c.decodeIfPresent(AttachmentType.self, forKey: .attachmentType)
        attachmentUrl = try c.decodeIfPresent(String.self, forKey: .attachmentUrl)
        attachmentThumbUrl = try c.decodeIfPresent(String.self, forKey: .attachmentThumbUrl)
        attachmentWidth = try c.decodeIfPresent(Int.self, forKey: .attachmentWidth)
        attachmentHeight = try c.decodeIfPresent(Int.self, forKey: .attachmentHeight)
        isPinned = try c.decode(Bool.self, forKey: .isPinned)
        reactions = (try? c.decode([ReactionSummary].self, forKey: .reactions)) ?? []
        editedAt = try c.decodeIfPresent(String.self, forKey: .editedAt)
        createdAt = try c.decode(String.self, forKey: .createdAt)
        duration = try c.decodeIfPresent(Float.self, forKey: .duration)
        waveform = try c.decodeIfPresent([UInt8].self, forKey: .waveform)
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
        fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize)
        entities = []
    }


}

struct ReplyPreview: Codable {
    let senderName: String
    let text: String

    enum CodingKeys: String, CodingKey {
        case senderName = "sender_name"
        case text
    }
}

struct GroupsResponse: Codable {
    let success: Bool
    let groups: [GroupData]
}

struct GroupMessagesResponse: Codable {
    let success: Bool
    let messages: [GroupMessageData]
    let nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case success, messages
        case nextCursor = "next_cursor"
    }
}

struct SendGroupMessageResponse: Codable {
    let success: Bool
    let message: GroupMessageData
}

struct GroupDetailData: Codable {
    let id: Int
    let name: String
    var description: String?
    var avatarUrl: String?
    var creatorId: Int?
    var memberCount: Int?
    var myRole: String?
    var isMuted: Bool?
    var myPermissions: AdminPermissions?
    var memberPermissions: GroupMemberPermissions?

    enum CodingKeys: String, CodingKey {
        case id, name, description
        case avatarUrl = "avatar_url"
        case creatorId = "creator_id"
        case memberCount = "member_count"
        case myRole = "my_role"
        case isMuted = "is_muted"
        case myPermissions = "my_permissions"
        case memberPermissions = "member_permissions"
    }
}

struct GroupDetailFullResponse: Codable {
    let success: Bool
    let group: GroupDetailData
    let members: [GroupMember]
}

struct GroupMediaItem: Codable, Identifiable {
    var id: Int { messageId }
    let messageId: Int
    let mediaType: String
    let url: String
    var thumbUrl: String?
    let duration: Float?
    let waveform: [UInt8]?
    let createdAt: String

    enum CodingKeys: String, CodingKey {
        case messageId = "message_id"
        case mediaType = "type"
        case url
        case thumbUrl = "thumb_url"
        case duration
        case waveform
        case createdAt = "created_at"
    }
}

struct GroupMediaResponse: Codable {
    let success: Bool
    let media: [GroupMediaItem]
    let nextCursor: String?

    enum CodingKeys: String, CodingKey {
        case success, media
        case nextCursor = "next_cursor"
    }
}
