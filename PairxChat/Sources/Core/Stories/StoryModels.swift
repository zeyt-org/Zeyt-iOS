import Foundation

/// Stories as the server describes them. IDs are strings, times are Unix
/// seconds, positions on the media are percent of its width and height.

public enum StoryAudience: String, Codable, CaseIterable, Sendable {
    case everyone, friends = "contacts", close_friends, selected

    public init?(rawValue: String) {
        switch rawValue {
        case "everyone": self = .everyone
        case "contacts", "friends": self = .friends
        case "close_friends": self = .close_friends
        case "selected": self = .selected
        default: return nil
        }
    }

    public var rawValue: String {
        switch self {
        case .everyone: return "everyone"
        case .friends: return "contacts"
        case .close_friends: return "close_friends"
        case .selected: return "selected"
        }
    }

    public var title: String {
        switch self {
        case .everyone: return Strings.Privacy.everyone
        case .friends: return Strings.Privacy.friends
        case .close_friends: return Strings.Story.closeFriends
        case .selected: return Strings.Story.audienceSelectedShort
        }
    }
}

/// How long a story stays in the bar: 6, 12, 24 or 48 hours.
public enum StoryPeriod: Int, Codable, CaseIterable, Sendable {
    case six = 21_600, twelve = 43_200, day = 86_400, two = 172_800
    public var title: String {
        switch self {
        case .six: return Strings.Story.hours6
        case .twelve: return Strings.Story.hours12
        case .day: return Strings.Story.hours24
        case .two: return Strings.Story.hours48
        }
    }
}

public struct StoryMedia: Codable, Equatable, Sendable {
    public var kind: String
    /// Signed links that live about an hour; the file itself is cached by `key`. For a file of the media storage
    /// (`file`) they are `zeyt-story:<object>`, which StoryMediaCache opens through EncryptedMedia.
    public var url: String
    public var poster: String
    /// A tiny JPEG (base64) shown blurred until the media arrives.
    public var thumb: String
    public var width: Int
    public var height: Int
    public var duration_ms: Int?
    /// A file of the media storage, encrypted by its author's phone.
    public var file: MediaFile?

    enum CodingKeys: String, CodingKey { case kind, url, poster, thumb, width, height, duration_ms, file }

    public init(kind: String, url: String, poster: String, thumb: String, width: Int, height: Int, duration_ms: Int? = nil, file: MediaFile? = nil) {
        self.kind = kind; self.url = url; self.poster = poster; self.thumb = thumb; self.width = width; self.height = height
        self.duration_ms = duration_ms; self.file = file
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        poster = try c.decodeIfPresent(String.self, forKey: .poster) ?? ""
        thumb = try c.decodeIfPresent(String.self, forKey: .thumb) ?? ""
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? 0
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? 0
        duration_ms = try c.decodeIfPresent(Int.self, forKey: .duration_ms)
        file = try c.decodeIfPresent(MediaFile.self, forKey: .file).flatMap { $0.valid ? $0 : nil }
        if let file {
            EncryptedFiles.shared.markStory(file)
            url = StoryMedia.storage(file.object, video: file.kind == "video")
            poster = file.thumbnail.map { StoryMedia.storage($0.object, video: false) } ?? url
        }
    }

    /// The address of an object of the media storage for StoryMediaCache, its extension telling the player the format.
    public static func storage(_ object: String, video: Bool) -> String { "zeyt-story:" + object + (video ? ".mp4" : ".jpg") }

    public var isVideo: Bool { kind == "video" }
    /// How long the story plays: a photo 6 seconds, a video its own length.
    public var duration: TimeInterval { isVideo ? max(1, Double(duration_ms ?? 6000) / 1000) : 6 }
    public var thumbData: Data? { Data(base64Encoded: thumb) }
    /// The file's name in the store: the same file has the same key whatever the link.
    public var cacheKey: String { StoryMedia.key(of: url) }
    public var posterKey: String { StoryMedia.key(of: poster) }
    public static func key(of url: String) -> String {
        if url.hasPrefix("zeyt-story:") { return String(url.dropFirst("zeyt-story:".count)) }
        return URL(string: url)?.lastPathComponent ?? url
    }
}

/// Caption formatting and links, offsets in UTF-16 units as everywhere in the chat.
public struct StoryEntity: Codable, Equatable, Sendable {
    public var type: String
    public var offset: Int
    public var length: Int
    public var user_id: String?
    public var url: String?
    public init(type: String, offset: Int, length: Int, user_id: String? = nil, url: String? = nil) {
        self.type = type; self.offset = offset; self.length = length; self.user_id = user_id; self.url = url
    }

    public var payload: [String: Any] {
        var item: [String: Any] = ["type": type, "offset": offset, "length": length]
        if let user_id { item["user_id"] = user_id }
        if let url { item["url"] = url }
        return item
    }
}

/// An interactive area over the media (media areas): a mention, a link, a place or a reaction.
public struct StoryArea: Codable, Equatable, Sendable {
    public var type: String
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var rotation: Double
    public var user_id: String?
    public var url: String?
    public var title: String?
    public var building: String?
    public var room_id: String?
    public var emoji: String?
    public var dark: Bool?
    public var flipped: Bool?

    public init(type: String, x: Double, y: Double, w: Double, h: Double, rotation: Double = 0, user_id: String? = nil, url: String? = nil,
                title: String? = nil, building: String? = nil, room_id: String? = nil, emoji: String? = nil, dark: Bool? = nil, flipped: Bool? = nil) {
        self.type = type; self.x = x; self.y = y; self.w = w; self.h = h; self.rotation = rotation; self.user_id = user_id; self.url = url
        self.title = title; self.building = building; self.room_id = room_id; self.emoji = emoji; self.dark = dark; self.flipped = flipped
    }

    public var payload: [String: Any] {
        var value: [String: Any] = ["type": type, "x": x, "y": y, "w": w, "h": h, "rotation": rotation]
        if let user_id { value["user_id"] = user_id }
        if let url { value["url"] = url }
        if let title { value["title"] = title }
        if let building { value["building"] = building }
        if let room_id { value["room_id"] = room_id }
        if let emoji { value["emoji"] = emoji }
        if let dark { value["dark"] = dark }
        if let flipped { value["flipped"] = flipped }
        return value
    }
}

public struct Story: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var user_id: String
    public var date: Double
    public var expires_at: Double
    public var media: StoryMedia?
    public var caption: String?
    public var entities: [StoryEntity]?
    public var areas: [StoryArea]?
    public var allow_sharing: Bool?
    public var edited: Bool?
    public var close_friends: Bool?
    public var active: Bool?
    /// My reaction.
    public var reaction: String?
    /// A placeholder: only that it exists; fetched in full when the viewer reaches it.
    public var skipped: Bool?
    /// Not visible to me (expired, deleted, or not for me): «История недоступна».
    public var unavailable: Bool?
    /// False on someone else's story whose author takes no replies from me: no reply field then.
    public var can_reply: Bool?
    // The author's own fields.
    public var audience: StoryAudience?
    public var period: Int?
    public var views: Int?
    public var reactions: Int?
    public var shares: Int?
    public var viewers_expired: Bool?
    public var in_highlight: Bool?
    public var allow: [String]?
    public var except: [String]?
    public var highlight_ids: [String]?

    public var isFull: Bool { media != nil && skipped != true && unavailable != true }
    public var numericID: Int64 { Int64(id) ?? 0 }
    public var sharable: Bool { allow_sharing ?? true }
    public var canReply: Bool { can_reply ?? true }

    public init(id: String, user_id: String, date: Double, expires_at: Double, media: StoryMedia? = nil, caption: String? = nil) {
        self.id = id; self.user_id = user_id; self.date = date; self.expires_at = expires_at; self.media = media; self.caption = caption
    }
}

/// A person in the feed: their stories I may see and how far I have watched them.
public struct StoryPeer: Codable, Equatable, Sendable {
    public var user_id: String
    public var max_id: String?
    public var max_read_id: String?
    public var close_friends: Bool?
    public var count: Int?
    public var hidden: Bool?
    public var notify: Bool?
    public var stories: [Story]

    public var hasUnread: Bool { (Int64(max_id ?? "") ?? 0) > (Int64(max_read_id ?? "") ?? 0) }
    public var storyCount: Int { max(count ?? 0, stories.count) }
}

/// A person as the reader may see them: the chat's hidden-name rule, the account for the photo.
public struct StoryUser: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var username: String?
    public var mobile_account_id: String?
}

public struct StoryFeed: Codable, Equatable, Sendable {
    public var state: String?
    public var not_modified: Bool?
    public var peers: [StoryPeer]?
    public var hidden_count: Int?
    public var users: [StoryUser]?
}

public struct StoryViewer: Codable, Equatable, Sendable, Identifiable {
    public var user_id: String
    public var viewed_at: Double
    public var reaction: String?
    public var id: String { user_id }
}

public struct StoryCounters: Codable, Equatable, Sendable {
    public var views: Int
    public var reactions: Int
    public var shares: Int
}

public struct StoryViewersPage: Codable, Equatable, Sendable {
    public var expired: Bool
    public var viewers: [StoryViewer]
    public var counters: StoryCounters
    public var next_cursor: String?
    public var users: [StoryUser]?
}

public struct StoryHighlightCover: Codable, Equatable, Sendable {
    public var story_id: String
    public var poster: String
    public var thumb: String
    /// The cover story's file of the media storage: its thumbnail is the cover (`poster` becomes its address).
    public var file: MediaFile?

    enum CodingKeys: String, CodingKey { case story_id, poster, thumb, file }

    public init(story_id: String, poster: String, thumb: String, file: MediaFile? = nil) {
        self.story_id = story_id; self.poster = poster; self.thumb = thumb; self.file = file
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        story_id = try c.decode(String.self, forKey: .story_id)
        poster = try c.decodeIfPresent(String.self, forKey: .poster) ?? ""
        thumb = try c.decodeIfPresent(String.self, forKey: .thumb) ?? ""
        file = try c.decodeIfPresent(MediaFile.self, forKey: .file).flatMap { $0.valid ? $0 : nil }
        if let file {
            EncryptedFiles.shared.markStory(file)
            poster = StoryMedia.storage(file.thumbnail?.object ?? file.object, video: false)
        }
    }
}

/// A section of «Актуальное».
public struct StoryHighlight: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var count: Int
    public var cover: StoryHighlightCover?
    public var max_id: String?
    public var story_ids: [String]?
}

public struct StorySettings: Codable, Equatable, Sendable {
    public var default_audience: StoryAudience
    public var default_period: Int
    public var archive: Bool
    /// `everyone`, `friends` or `off`.
    public var replies: String
    public var notify_reactions: Bool
    public var close_friends_count: Int?
    public var hidden_from_count: Int?

    public static let initial = StorySettings(default_audience: .friends, default_period: 86_400, archive: true, replies: "everyone",
                                              notify_reactions: true, close_friends_count: 0, hidden_from_count: 0)
}

/// A live hint about stories (`{"type":"stories"}`): the app fetches what changed.
public struct StoryFrame: Equatable, Sendable {
    public var event: String
    public var userID: String
    public var storyID: String?
    public var storyIDs: [String]
    public var maxID: String?
    public var viewer: String?
    public var reaction: String?
    public init(event: String, userID: String, storyID: String? = nil, storyIDs: [String] = [], maxID: String? = nil, viewer: String? = nil, reaction: String? = nil) {
        self.event = event; self.userID = userID; self.storyID = storyID; self.storyIDs = storyIDs; self.maxID = maxID; self.viewer = viewer; self.reaction = reaction
    }
}

/// A story a message refers to (a reply to it, the story shared, or a mention of the reader in it).
public struct StoryRef: Codable, Equatable, Sendable, Hashable {
    public var user_id: String
    public var story_id: String
    public var kind: String
    public init(user_id: String, story_id: String, kind: String) { self.user_id = user_id; self.story_id = story_id; self.kind = kind }
}

/// What a new story says besides its file (the publication sheet).
public struct StoryDraft: Codable, Equatable, Sendable {
    public var caption: String = ""
    public var entities: [StoryEntity] = []
    public var areas: [StoryArea] = []
    public var audience: StoryAudience = .friends
    public var allow: [String] = []
    public var except: [String] = []
    public var allowGroups: [String] = []
    public var exceptGroups: [String] = []
    public var period: StoryPeriod = .day
    public var allowSharing = true
    public var highlightIDs: [String] = []
    public init() {}

    public func payload(uploadID: String, requestID: String) -> [String: Any] {
        var value = payload(requestID: requestID); value["upload_id"] = uploadID; return value
    }
    /// A story whose file is in the media storage (`file`, MediaSending.story).
    public func payload(file: [String: Any], requestID: String) -> [String: Any] {
        var value = payload(requestID: requestID); value["file"] = file; return value
    }
    private func payload(requestID: String) -> [String: Any] {
        var value: [String: Any] = [
            "client_request_id": requestID, "caption": caption, "audience": audience.rawValue,
            "period": period.rawValue, "allow_sharing": allowSharing,
            "entities": entities.map(\.payload),
            "areas": areas.map(\.payload),
        ]
        if audience == .selected { value["allow"] = allow; if !allowGroups.isEmpty { value["allow_groups"] = allowGroups } }
        if audience == .everyone || audience == .friends {
            value["except"] = except
            if !exceptGroups.isEmpty { value["except_groups"] = exceptGroups }
        }
        if !highlightIDs.isEmpty { value["highlight_ids"] = highlightIDs }
        return value
    }
}
