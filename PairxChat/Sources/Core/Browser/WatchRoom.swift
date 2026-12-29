import Foundation

/// Who is allowed to navigate the Watch Together room to a new URL.
public enum WatchControlMode: String, Codable, Equatable, Sendable {
    case hostOnly = "host_only"
    case everyone = "everyone"
}

/// Canonicalizes web URLs for Watch Together comparison so harmless host/scheme/tracking
/// redirects (such as `youtube.com` <-> `m.youtube.com`, `youtu.be/<id>`, `www.`, trailing slashes,
/// and tracking query params) compare equal and never cause redirect loops or bogus host errors.
public enum WatchURLNormalizer {
    private static let mobileOrWWWPrefixes: Set<String> = ["www", "m", "mobile"]
    private static let wikimediaMobileDomains: Set<String> = [
        "wikipedia.org",
        "wiktionary.org",
        "wikiquote.org",
        "wikibooks.org",
        "wikinews.org",
        "wikisource.org",
        "wikiversity.org",
        "wikivoyage.org",
    ]
    private static let youtubeNoiseParams: Set<String> = [
        "si",
        "feature",
        "pp",
        "app",
        "persist_app",
        "cbrd",
        "ucbcb",
        "embeds_referring_euri",
        "source_ve_path",
    ]

    /// Returns whether two optional URLs represent the same canonical web destination.
    public static func isEquivalent(_ lhs: URL?, _ rhs: URL?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (left?, right?):
            return canonicalKey(for: left) == canonicalKey(for: right)
        default:
            return false
        }
    }

    /// Produces a deterministic canonical comparison key for `url`.
    public static func canonicalKey(for url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawHost = components.host?.lowercased(), !rawHost.isEmpty
        else {
            var fallback = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            while fallback.hasSuffix("/") { fallback.removeLast() }
            return fallback
        }

        let scheme = components.scheme?.lowercased() ?? ""
        var host = canonicalHost(rawHost)
        var path = components.path
        var queryItems = components.queryItems ?? []

        // Normalize `youtu.be/<id>` short links to `youtube.com/watch?v=<id>`.
        if host == "youtu.be" {
            let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let videoID = trimmedPath.split(separator: "/").first, !videoID.isEmpty {
                host = "youtube.com"
                path = "/watch"
                if !queryItems.contains(where: { $0.name.lowercased() == "v" }) {
                    queryItems.append(URLQueryItem(name: "v", value: String(videoID)))
                }
            }
        }

        // Strip trailing slashes from path (root `/` normalizes to empty string).
        while path.hasSuffix("/") {
            path.removeLast()
        }

        // Filter tracking and YouTube redirect noise parameters, then sort deterministically.
        let isYouTube = host == "youtube.com"
        let filteredQuery: [URLQueryItem] = queryItems.filter { item in
            let name = item.name.lowercased()
            if BrowserURLCleaner.trackingParameters.contains(name) { return false }
            if name.hasPrefix("utm_") { return false }
            if isYouTube && youtubeNoiseParams.contains(name) { return false }
            return true
        }.sorted { lhs, rhs in
            if lhs.name != rhs.name { return lhs.name < rhs.name }
            return (lhs.value ?? "") < (rhs.value ?? "")
        }

        var normalizedPort = ""
        if let port = components.port {
            let isDefault = (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
            if !isDefault {
                normalizedPort = ":\(port)"
            }
        }

        var result = host + normalizedPort + path
        if !filteredQuery.isEmpty {
            components.queryItems = filteredQuery
            if let encodedQuery = components.percentEncodedQuery, !encodedQuery.isEmpty {
                result += "?" + encodedQuery
            }
        }

        // Preserve hash-routed SPA paths (`#/route`, `#!/route`) while ignoring plain in-page anchors.
        if let fragment = components.fragment, !fragment.isEmpty,
           fragment.hasPrefix("/") || fragment.hasPrefix("!/") {
            result += "#" + fragment
        }

        return result
    }

    private static func canonicalHost(_ rawHost: String) -> String {
        var host = rawHost
        if host.hasSuffix(".") { host.removeLast() }
        var labels = host.split(separator: ".").map(String.init)
        while labels.count >= 3, mobileOrWWWPrefixes.contains(labels[0]) {
            labels.removeFirst()
        }
        // Normalize `<lang>.m.wikipedia.org` -> `<lang>.wikipedia.org`.
        if labels.count >= 4, labels[1] == "m" {
            let rootDomain = labels.suffix(2).joined(separator: ".")
            if wikimediaMobileDomains.contains(rootDomain) {
                labels.remove(at: 1)
            }
        }
        return labels.joined(separator: ".")
    }
}

/// Which page of the room's tab is the room's. Sites turn the address they were opened with into another one (a regional
/// mirror, a consent page): that is still the room's page. Any other page is the person's own: its film neither follows
/// the room nor commands it.
public struct WatchRoomPage: Equatable, Sendable {
    /// How long after the room's page has opened a site may go on rewriting its address.
    public static let settling: TimeInterval = 4
    private static let placeInFilm: Set<String> = ["t", "time_continue", "ab_channel"]

    private var current: String?
    private var room: String?
    /// What the site has made of the room's address here.
    private var taken: Set<String> = []
    private var isOpening = false
    private var settledAt: Date?

    public init() {}

    /// The room's page is being opened here on the room's word.
    public mutating func open(_ url: URL) {
        self = WatchRoomPage()
        room = Self.key(url)
        isOpening = true
    }

    /// The tab shows another address; `nil` is one that cannot belong to a room.
    public mutating func moved(to url: URL?, byPerson: Bool, room roomURL: URL?, now: Date = Date()) {
        let key = url.map(Self.key) ?? ""
        let roomKey = roomURL.map(Self.key)
        if roomKey != room {
            room = roomKey
            taken = []
            isOpening = false
            settledAt = nil
        }
        current = key
        let wasOpening = isOpening
        isOpening = false
        if wasOpening, !byPerson { settledAt = now.addingTimeInterval(Self.settling) }
        if key != roomKey, url != nil, !byPerson, let settledAt, now < settledAt { taken.insert(key) }
    }

    /// Whether the room's film may be synchronised with the page on screen. A tab without a page waits for the room's.
    public func isShown(room roomURL: URL?) -> Bool { current == nil || isOpened(room: roomURL) }

    public func isOpened(room roomURL: URL?) -> Bool {
        guard let current, let roomURL else { return false }
        let key = Self.key(roomURL)
        return current == key || (room == key && taken.contains(current))
    }

    private static func key(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let items = parts.queryItems else {
            return WatchURLNormalizer.canonicalKey(for: url)
        }
        parts.queryItems = items.filter { !placeInFilm.contains($0.name) }
        return WatchURLNormalizer.canonicalKey(for: parts.url ?? url)
    }
}

/// One participant currently in a Watch Together room.
public struct WatchParticipant: Identifiable, Equatable, Codable, Sendable {
    public let userID: String
    public let name: String
    public let joinedAtMs: Int64
    public let reconnecting: Bool
    public let buffering: Bool

    public var id: String { userID }

    public init(
        userID: String,
        name: String,
        joinedAtMs: Int64,
        reconnecting: Bool = false,
        buffering: Bool = false
    ) {
        self.userID = userID
        self.name = name
        self.joinedAtMs = joinedAtMs
        self.reconnecting = reconnecting
        self.buffering = buffering
    }

    private enum CodingKeys: String, CodingKey {
        case userID, name, joinedAtMs, reconnecting, buffering
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.userID = try container.decode(String.self, forKey: .userID)
        self.name = try container.decode(String.self, forKey: .name)
        self.joinedAtMs = try container.decode(Int64.self, forKey: .joinedAtMs)
        self.reconnecting = try container.decodeIfPresent(Bool.self, forKey: .reconnecting) ?? false
        self.buffering = try container.decodeIfPresent(Bool.self, forKey: .buffering) ?? false
    }
}

/// One ephemeral emoji reaction broadcast in a Watch Together room.
public struct WatchReaction: Identifiable, Equatable, Sendable {
    public static let allowedEmojis: [String] = ["❤️", "😂", "🔥", "😮", "👏", "😭", "👍"]
    public static let allowedEmojiSet: Set<String> = Set(allowedEmojis)

    public let id: UUID
    public let userID: String
    public let name: String
    public let emoji: String
    public let serverTimeMs: Int64

    public init(
        id: UUID = UUID(),
        userID: String,
        name: String,
        emoji: String,
        serverTimeMs: Int64
    ) {
        self.id = id
        self.userID = userID
        self.name = name
        self.emoji = emoji
        self.serverTimeMs = serverTimeMs
    }
}

/// Server-anchored HTML5 `<video>` playback state.
public struct WatchPlayback: Equatable, Codable, Sendable {
    /// The server refuses positions from 24 hours on (live streams can report such a `currentTime`).
    public static let maxPositionMs = 86_399_999

    public let status: String
    public let positionMs: Int
    public let rate: Double
    public let anchorServerMs: Int64
    public let mediaID: String?
    public let updatedBy: String

    public var isPlaying: Bool { status == "playing" }

    public init(
        status: String,
        positionMs: Int,
        rate: Double,
        anchorServerMs: Int64,
        mediaID: String? = nil,
        updatedBy: String
    ) {
        self.status = status
        self.positionMs = max(0, positionMs)
        self.rate = min(max(rate, 0.25), 2.0)
        self.anchorServerMs = anchorServerMs
        self.mediaID = mediaID
        self.updatedBy = updatedBy
    }

    /// Computes expected playback position at `serverTimeMs`, extrapolating when playing.
    public func expectedPositionMs(atServerTimeMs serverTimeMs: Int64) -> Int {
        guard isPlaying else { return positionMs }
        let rawElapsed = serverTimeMs > anchorServerMs ? serverTimeMs - anchorServerMs : 0
        let elapsed = min(rawElapsed, 86_400_000)
        let scaled = (Double(elapsed) * rate).rounded()
        guard scaled.isFinite, scaled >= 0 else { return positionMs }
        let clampedDelta = Int(min(scaled, Double(Int.max / 2)))
        let (sum, overflow) = positionMs.addingReportingOverflow(clampedDelta)
        return overflow ? Int.max : max(0, sum)
    }
}

/// `media_id` is "v1:d<seconds>" or "v1:live": a hint for telling an advert from the film, never an identity.
/// Older apps send a part of the video's address; that, like a missing value, means "unknown" and is never shown.
public enum WatchMedia {
    static func seconds(_ mediaID: String?) -> Int? {
        guard let mediaID, mediaID.hasPrefix("v1:d"), let value = Int(mediaID.dropFirst(4)), value > 0 else { return nil }
        return value
    }

    /// Whether the two are clearly different recordings. Unknown never differs; the same film may vary by a few seconds.
    public static func differs(_ lhs: String?, _ rhs: String?) -> Bool {
        let live = "v1:live"
        if lhs == live || rhs == live {
            return lhs != rhs && (lhs == live || seconds(lhs) != nil) && (rhs == live || seconds(rhs) != nil)
        }
        guard let a = seconds(lhs), let b = seconds(rhs) else { return false }
        return Double(abs(a - b)) > max(3, 0.02 * Double(max(a, b)))
    }
}

/// Full live state of the joined Watch Together room.
public struct WatchRoomSnapshot: Equatable, Sendable {
    public let conversationID: String
    public var conversationTitle: String
    public var rev: Int
    public var hostID: String
    public var hostName: String
    public var controlMode: WatchControlMode
    public var url: URL?
    public var title: String
    public var startedAtMs: Int64
    public var playback: WatchPlayback?
    public var participants: [WatchParticipant]

    public init(
        conversationID: String,
        conversationTitle: String,
        rev: Int,
        hostID: String,
        hostName: String,
        controlMode: WatchControlMode,
        url: URL?,
        title: String,
        startedAtMs: Int64,
        playback: WatchPlayback?,
        participants: [WatchParticipant]
    ) {
        self.conversationID = conversationID
        self.conversationTitle = conversationTitle
        self.rev = rev
        self.hostID = hostID
        self.hostName = hostName
        self.controlMode = controlMode
        self.url = url
        self.title = title
        self.startedAtMs = startedAtMs
        self.playback = playback
        self.participants = participants
    }
}

/// Lock-free public summary returned by `GET /api/mobile/v2/watch/rooms/:id/status` (never includes URL).
public struct WatchRoomStatusSummary: Equatable, Sendable {
    public let conversationID: String
    public let hostID: String
    public let hostName: String
    public let viewersCount: Int
    public let controlMode: WatchControlMode
    public let startedAtMs: Int64

    public init(
        conversationID: String,
        hostID: String,
        hostName: String,
        viewersCount: Int,
        controlMode: WatchControlMode,
        startedAtMs: Int64
    ) {
        self.conversationID = conversationID
        self.hostID = hostID
        self.hostName = hostName
        self.viewersCount = viewersCount
        self.controlMode = controlMode
        self.startedAtMs = startedAtMs
    }
}

/// Connection lifecycle phase of `WatchRoomStore`.
public enum WatchRoomPhase: Equatable, Sendable {
    case idle
    case connecting
    case connected
    case reconnecting
    case failed(String)

    public var isActive: Bool {
        switch self {
        case .connecting, .connected, .reconnecting: return true
        case .idle, .failed: return false
        }
    }
}

/// Derives Watch Together WebSocket and HTTP status URLs from the chat ticket's WebSocket URL.
public enum WatchRoomEndpoint {
    public static func webSocketURL(fromChatURL chatURL: URL, conversationID: String) -> URL? {
        guard let encoded = conversationID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              !encoded.isEmpty,
              var components = URLComponents(url: chatURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss" || scheme == "http" || scheme == "https"
        else { return nil }
        if scheme == "http" { components.scheme = "ws" }
        if scheme == "https" { components.scheme = "wss" }
        components.path = "/ws/watch/\(encoded)"
        components.query = nil
        components.fragment = nil
        return components.url
    }

    public static func statusURL(fromChatURL chatURL: URL, conversationID: String) -> URL? {
        guard let encoded = conversationID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              !encoded.isEmpty,
              var components = URLComponents(url: chatURL, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss" || scheme == "http" || scheme == "https"
        else { return nil }
        if scheme == "ws" { components.scheme = "http" }
        if scheme == "wss" { components.scheme = "https" }
        components.path = "/api/mobile/v2/watch/rooms/\(encoded)/status"
        components.query = nil
        components.fragment = nil
        return components.url
    }
}

/// What the server says about a chat's room right now.
public enum WatchRoomAnswer: Equatable, Sendable {
    case active(WatchRoomStatusSummary)
    case none
    /// Not reached, or no longer this account's question.
    case unknown
}

/// What «Watch together» does in a chat. A page is shared only by a person who starts a room, never by one who joins.
public enum WatchRoomEntry: Equatable, Sendable {
    case joinWithoutPage
    case startWithPage
    /// The chat still showed a room that has just ended: the person wanted that one, not a new one with their own page.
    case nothing

    public static func after(_ answer: WatchRoomAnswer, chatShowedRoom: Bool) -> WatchRoomEntry {
        switch answer {
        case .active, .unknown: return .joinWithoutPage
        case .none: return chatShowedRoom ? .nothing : .startWithPage
        }
    }

    /// The page «Watch together» may share: the one the person looks at as they tap. A minimised browser, or one brought
    /// back after a restart, holds pages of another time, and a private page is never shared.
    public static func page(_ tab: BrowserTab?, onScreen: Bool) -> BrowserTab? {
        guard onScreen, let tab, !tab.isPrivate else { return nil }
        return tab
    }
}

/// Parses incoming JSON frames from.
public enum WatchProtocolCodec {
    public static func parsePlayback(_ dict: [String: Any]?) -> WatchPlayback? {
        guard let dict,
              let status = dict["status"] as? String,
              status == "playing" || status == "paused",
              let pos = intValue(dict["position_ms"]),
              let anchor = int64Value(dict["anchor_server_ms"]),
              let updatedBy = dict["updated_by"] as? String
        else { return nil }
        let rate = doubleValue(dict["rate"]) ?? 1.0
        let mediaID = dict["media_id"] as? String
        return WatchPlayback(
            status: status,
            positionMs: pos,
            rate: rate,
            anchorServerMs: anchor,
            mediaID: mediaID,
            updatedBy: updatedBy
        )
    }

    public static func parseParticipants(_ list: Any?) -> [WatchParticipant] {
        guard let raw = list as? [[String: Any]] else { return [] }
        return raw.compactMap { item in
            guard let uid = item["user_id"] as? String else { return nil }
            let name = item["name"] as? String ?? ""
            let joined = int64Value(item["joined_at_ms"]) ?? 0
            let reconnecting = item["reconnecting"] as? Bool ?? false
            let buffering = item["buffering"] as? Bool ?? false
            return WatchParticipant(
                userID: uid,
                name: name,
                joinedAtMs: joined,
                reconnecting: reconnecting,
                buffering: buffering
            )
        }
    }

    public static func parseReaction(_ dict: [String: Any]) -> WatchReaction? {
        guard let userID = dict["user_id"] as? String,
              !userID.isEmpty,
              let emoji = dict["emoji"] as? String,
              WatchReaction.allowedEmojiSet.contains(emoji)
        else { return nil }
        let name = dict["name"] as? String ?? ""
        let serverTimeMs = int64Value(dict["server_time_ms"]) ?? 0
        return WatchReaction(userID: userID, name: name, emoji: emoji, serverTimeMs: serverTimeMs)
    }

    public static func parseRoom(_ dict: [String: Any], rev: Int, conversationTitle: String) -> WatchRoomSnapshot? {
        guard let convID = dict["conversation_id"] as? String else { return nil }
        let hostID = dict["host_id"] as? String ?? ""
        let hostName = dict["host_name"] as? String ?? ""
        let mode = WatchControlMode(rawValue: dict["control_mode"] as? String ?? "") ?? .hostOnly
        let url = webURL(dict["url"])
        let title = dict["title"] as? String ?? ""
        let startedAt = int64Value(dict["started_at_ms"]) ?? 0
        let playback = parsePlayback(dict["playback"] as? [String: Any])
        let participants = parseParticipants(dict["participants"])
        return WatchRoomSnapshot(
            conversationID: convID,
            conversationTitle: conversationTitle,
            rev: rev,
            hostID: hostID,
            hostName: hostName,
            controlMode: mode,
            url: url,
            title: title,
            startedAtMs: startedAt,
            playback: playback,
            participants: participants
        )
    }

    public static func parseStatusResponse(_ data: Data) -> WatchRoomStatusSummary? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["active"] as? Bool == true,
              let room = obj["room"] as? [String: Any],
              let convID = room["conversation_id"] as? String
        else { return nil }
        let hostID = room["host_id"] as? String ?? ""
        let hostName = room["host_name"] as? String ?? ""
        let viewers = intValue(room["viewers_count"]) ?? 0
        let mode = WatchControlMode(rawValue: room["control_mode"] as? String ?? "") ?? .hostOnly
        let started = int64Value(room["started_at_ms"]) ?? 0
        return WatchRoomStatusSummary(
            conversationID: convID,
            hostID: hostID,
            hostName: hostName,
            viewersCount: viewers,
            controlMode: mode,
            startedAtMs: started
        )
    }

    /// Whatever the room says, only a web page is ever opened.
    static func webURL(_ value: Any?) -> URL? {
        (value as? String).flatMap(URL.init(string:)).flatMap { BrowserAddress.isWebURL($0) ? $0 : nil }
    }

    static func intValue(_ value: Any?) -> Int? {
        if let v = value as? Int { return v }
        if let v = value as? NSNumber { return v.intValue }
        return nil
    }

    static func int64Value(_ value: Any?) -> Int64? {
        if let v = value as? Int64 { return v }
        if let v = value as? Int { return Int64(v) }
        if let v = value as? NSNumber { return v.int64Value }
        return nil
    }

    static func doubleValue(_ value: Any?) -> Double? {
        if let v = value as? Double { return v }
        if let v = value as? NSNumber { return v.doubleValue }
        return nil
    }
}

/// Manages the active Watch Together room session, WebSocket sync, clock-offset estimation,
/// active chat room status summaries, and full offline demo simulation.
@MainActor
public final class WatchRoomStore {
    public private(set) var phase: WatchRoomPhase = .idle
    public private(set) var room: WatchRoomSnapshot?
    public private(set) var myUserID: String = ""
    public private(set) var clockOffsetMs: Int64 = 0
    public private(set) var activeStatuses: [String: WatchRoomStatusSummary] = [:]
    /// The chat whose room is on screen right beside it: its header does not offer the room again.
    public var statusHiddenFor: String?

    public var onChange: (() -> Void)?
    public var onRemoteNavigate: ((URL, String) -> Void)?
    /// The room's position to show here. Also called again for the same command (reconnect, a better clock estimate).
    public var onRemotePlayback: ((WatchPlayback) -> Void)?
    /// Somebody else has just played, paused or moved the film: once per command, for a notice.
    public var onPlaybackChangedBy: ((_ name: String, _ playback: WatchPlayback) -> Void)?
    public var onReaction: ((WatchReaction) -> Void)?
    public var onNotice: ((String) -> Void)?

    /// Internal test hook called before writing an outbound JSON frame to `socketTask`.
    var onSendFrameForTesting: (([String: Any]) -> Void)?

    private var preview: Bool
    private var ticketProvider: (() async throws -> ChatTicket)?
    private var session: URLSession
    private var socketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var reauthTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var activeConversationID: String?
    private var activeConversationTitle: String = ""
    private var pendingInitialURL: URL?
    private var pendingInitialTitle: String = ""
    private var reconnectAttempt: Int = 0
    private var intentionalClose = false
    private var lastSentBuffering = false

    private static let maxTitleBytes = 256
    private static let maxURLBytes = 2_048
    /// The server takes 20 playback frames in 10 seconds; scrubbing makes far more.
    private static let playbackSpacingMs: Int64 = 600
    private static let pingPeriod: TimeInterval = 15
    private static let answerTimeout: TimeInterval = 8

    private struct LocalPlayback {
        let status: String
        let positionMs: Int
        let rate: Double
        let mediaID: String?
        let atMs: Int64
        let rev: Int?
    }
    /// The newest local command waiting for its turn, the last one sent, and how many the room has not confirmed yet.
    /// Until it does, other people's older commands are not applied: ours comes after them and wins.
    private var queuedPlayback: LocalPlayback?
    private var lastSentPlayback: LocalPlayback?
    private var lastPlaybackSentAtMs: Int64 = 0
    private var unconfirmedPlaybacks = 0
    private var unconfirmedNavigation: URL?
    private var navigationRetried = false
    private var pageOpenedByMe = false
    private var playbackTask: Task<Void, Never>?
    private var confirmTask: Task<Void, Never>?
    private var helloTask: Task<Void, Never>?
    private var clockTask: Task<Void, Never>?
    private var lastResyncAtMs: Int64 = 0
    private var lastFrameAtMs: Int64 = 0
    private var bestRTTMs: Int64?
    private var wasConnected = false

    /// A server release replaces the room: the new copy starts an empty one, with the first person back as its host.
    /// What the room was is kept for a while to carry on from, not for anyone to fight over: each part is done once.
    private struct KeptRoom {
        var playback: WatchPlayback?
        let hostID: String
        let controlMode: WatchControlMode
        let untilMs: Int64
        /// The role was given back here: tried once.
        var handedBack = false
        /// The previous host has the role again: whoever gets it next was chosen by a person.
        var hostSettled = false
    }
    private static let keptRoomMs: Int64 = 30_000
    private var keptRoom: KeptRoom?
    private var lostAtMs: Int64 = 0
    /// The host's page change that had no confirmation when the connection went.
    private var lostNavigation: URL?
    /// Grows at every account switch: an answer that was on its way belongs to the previous account.
    private var accountEpoch = 0
    private var demoRooms: [String: WatchRoomSnapshot] = [:]
    /// The demo's other person comes a moment after the room is started, so that the waiting for them is seen.
    var demoPeerDelay: TimeInterval = 3
    /// Their name in a group's demo room; in a one-to-one chat it is the chat's.
    public var demoPeerName: String?
    private var demoPeerTask: Task<Void, Never>?
    private var cachedTicket: (ticket: ChatTicket, expiresAt: Date)?

    public init(preview: Bool = false, session: URLSession = .shared) {
        self.preview = preview
        self.session = session
    }

    /// The room's page as this person sees it: their own change counts before the room has confirmed it.
    public var pageURL: URL? { unconfirmedNavigation ?? lostNavigation ?? room?.url }

    public var isHost: Bool {
        guard let room, !myUserID.isEmpty else { return false }
        return room.hostID == myUserID
    }

    public var canNavigate: Bool {
        guard let room else { return false }
        return isHost || room.controlMode == .everyone
    }

    public var estimatedServerTimeMs: Int64 {
        Self.localNowMs() + clockOffsetMs
    }

    public func configure(preview: Bool, ticketProvider: (() async throws -> ChatTicket)?) {
        let switchedPreview = self.preview != preview
        self.preview = preview
        self.ticketProvider = ticketProvider
        if switchedPreview {
            resetForAccountSwitch()
        }
    }

    public func resetForAccountSwitch() {
        accountEpoch += 1
        cancelDemoPeer()
        intentionalClose = true
        teardownSocket()
        phase = .idle
        room = nil
        myUserID = ""
        clockOffsetMs = 0
        bestRTTMs = nil
        activeConversationID = nil
        activeConversationTitle = ""
        pendingInitialURL = nil
        pendingInitialTitle = ""
        wasConnected = false
        keptRoom = nil
        lostNavigation = nil
        lastSentBuffering = false
        activeStatuses.removeAll()
        demoRooms.removeAll()
        cachedTicket = nil
        notify()
    }

    /// Invoked when app returns to foreground: verifies the live socket, resyncs, and does not wait out a retry delay.
    public func handleAppDidBecomeActive() {
        guard !preview, activeConversationID != nil else { return }
        switch phase {
        case .connected:
            guard socketTask != nil else {
                handleDisconnect(closeCode: nil, reason: nil)
                return
            }
            sendFrame(["type": "resync"])
            startHeartbeat(pingNow: true)
        case .reconnecting:
            reconnectAttempt = 0
            connectLive(delayMs: 0)
        case .failed where wasConnected:
            reconnectAttempt = 0
            phase = .reconnecting
            notify()
            connectLive(delayMs: 0)
        case .idle, .connecting, .failed:
            break
        }
    }

    /// Returns a cached valid `ChatTicket` (with >= 60s margin before JWT `exp`) to avoid hitting `accounts` on status polls.
    public func validTicket(forceRefresh: Bool = false) async throws -> ChatTicket {
        if !forceRefresh, let cached = cachedTicket, cached.expiresAt > Date() {
            return cached.ticket
        }
        guard let provider = ticketProvider else {
            throw ChatError.ticket(code: 503, message: Strings.Browser.watchErrorUnavailable)
        }
        let epoch = accountEpoch
        let fresh = try await provider()
        guard epoch == accountEpoch else { throw CancellationError() }
        let expiry = Self.parseJWTExpiry(fresh.ticket)?.addingTimeInterval(-60) ?? Date().addingTimeInterval(180)
        cachedTicket = (fresh, max(expiry, Date().addingTimeInterval(15)))
        return fresh
    }

    private static func parseJWTExpiry(_ token: String) -> Date? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 { b64 += String(repeating: "=", count: 4 - rem) }
        guard let data = Data(base64Encoded: b64),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = WatchProtocolCodec.int64Value(json["exp"])
        else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(exp))
    }

    // MARK: - Join / Leave / Close

    public func joinOrStart(
        conversationID: String,
        conversationTitle: String,
        initialURL: URL?,
        initialTitle: String
    ) {
        if activeConversationID == conversationID, phase.isActive {
            return
        }
        // Going from one demo room to another is leaving the first.
        if preview, let previous = activeConversationID, previous != conversationID {
            cancelDemoPeer()
            removeFromDemoRoom(conversationID: previous)
        }
        intentionalClose = true
        teardownSocket(leaving: true)
        intentionalClose = false

        // A previous room, also a failed one of this chat, must not lend its address, title or members to this one.
        room = nil
        wasConnected = false
        keptRoom = nil
        lostNavigation = nil
        pageOpenedByMe = false
        activeConversationID = conversationID
        activeConversationTitle = conversationTitle
        pendingInitialURL = initialURL
        pendingInitialTitle = initialTitle
        reconnectAttempt = 0
        lastSentBuffering = false

        if preview {
            startDemoRoom(
                conversationID: conversationID,
                conversationTitle: conversationTitle,
                initialURL: initialURL,
                initialTitle: initialTitle
            )
            return
        }

        phase = .connecting
        notify()
        connectLive(delayMs: 0)
    }

    public func leave() {
        guard let convID = activeConversationID else { return }
        lastSentBuffering = false
        if preview {
            leaveDemoRoom(conversationID: convID)
            return
        }
        intentionalClose = true
        teardownSocket(leaving: true)
        endSession()
        activeStatuses.removeValue(forKey: convID)
        notify()
        // The others may go on watching.
        refreshStatus(for: convID)
    }

    private func endSession() {
        phase = .idle
        room = nil
        wasConnected = false
        keptRoom = nil
        lostNavigation = nil
        pageOpenedByMe = false
        activeConversationID = nil
        activeConversationTitle = ""
        lastSentBuffering = false
    }

    public func closeRoom() {
        guard let convID = activeConversationID, isHost else { return }
        lastSentBuffering = false
        if preview {
            cancelDemoPeer()
            demoRooms.removeValue(forKey: convID)
            activeStatuses.removeValue(forKey: convID)
            phase = .idle
            room = nil
            activeConversationID = nil
            activeConversationTitle = ""
            notify()
            onNotice?(Strings.Browser.watchClosedNotice)
            return
        }
        sendFrame(["type": "close_room"])
        activeStatuses.removeValue(forKey: convID)
        notify()
    }

    // MARK: - Room Mutations

    public func navigate(url: URL, title: String) {
        guard phase == .connected || phase == .reconnecting, let current = room else { return }
        // Ignore harmless canonical-equivalent redirects (e.g. youtube.com <-> m.youtube.com, www.,
        // trailing slashes, tracking params) BEFORE checking host permissions to prevent loops and
        // bogus "only host can navigate" errors.
        if WatchURLNormalizer.isEquivalent(pageURL, url) { return }
        guard canNavigate else {
            onNotice?(Strings.Browser.watchOnlyHostNavigate)
            return
        }
        lastSentBuffering = false
        if preview {
            var updated = current
            updated.rev += 1
            updated.url = url
            updated.title = title
            updated.playback = nil
            updated.participants = updated.participants.map {
                WatchParticipant(
                    userID: $0.userID,
                    name: $0.name,
                    joinedAtMs: $0.joinedAtMs,
                    reconnecting: $0.reconnecting,
                    buffering: false
                )
            }
            room = updated
            demoRooms[updated.conversationID] = updated
            syncStatusFromRoom(updated)
            notify()
            return
        }
        guard url.absoluteString.utf8.count <= Self.maxURLBytes else {
            onNotice?(Strings.Browser.watchPageUnsupported)
            return
        }
        if phase == .reconnecting {
            // Said when the room is back, if nobody has changed the page meanwhile.
            lostNavigation = WatchURLNormalizer.isEquivalent(current.url, url) ? nil : url
            notify()
            return
        }
        // The position belongs to the page that is being left.
        dropLocalPlayback()
        room?.playback = nil
        unconfirmedNavigation = url
        navigationRetried = false
        sendNavigation(to: url, title: title)
    }

    private func sendNavigation(to url: URL, title: String) {
        sendFrame([
            "type": "navigate",
            "url": url.absoluteString,
            "title": Self.clamped(title),
        ])
        awaitConfirmation()
    }

    private static func clamped(_ title: String) -> String {
        guard title.utf8.count > maxTitleBytes else { return title }
        var result = ""
        var size = 0
        for character in title {
            size += character.utf8.count
            if size > maxTitleBytes { break }
            result.append(character)
        }
        return result
    }

    public func sendReaction(_ emoji: String) {
        guard phase == .connected, WatchReaction.allowedEmojiSet.contains(emoji) else { return }
        if preview {
            let reaction = WatchReaction(
                userID: myUserID,
                name: Strings.Browser.watchYou,
                emoji: emoji,
                serverTimeMs: Self.localNowMs()
            )
            onReaction?(reaction)
            return
        }
        sendFrame([
            "type": "reaction",
            "emoji": emoji,
        ])
    }

    public func sendBuffering(_ isBuffering: Bool) {
        guard phase == .connected, let current = room else { return }
        guard isBuffering != lastSentBuffering else { return }
        lastSentBuffering = isBuffering
        if preview {
            var updated = current
            updated.rev += 1
            updated.participants = updated.participants.map { person in
                guard person.userID == myUserID else { return person }
                return WatchParticipant(
                    userID: person.userID,
                    name: person.name,
                    joinedAtMs: person.joinedAtMs,
                    reconnecting: person.reconnecting,
                    buffering: isBuffering
                )
            }
            room = updated
            demoRooms[updated.conversationID] = updated
            notify()
            return
        }
        var frame: [String: Any] = ["type": "buffering", "buffering": isBuffering]
        if unconfirmedNavigation == nil { frame["rev"] = current.rev }
        sendFrame(frame)
    }

    public func sendPlayback(status: String, positionMs: Int, rate: Double, mediaID: String?) {
        guard phase == .connected, let current = room else { return }
        guard status == "playing" || status == "paused" else { return }
        let clampedPos = min(max(0, positionMs), WatchPlayback.maxPositionMs)
        let clampedRate = min(max(rate, 0.25), 2.0)

        if preview {
            var updated = current
            updated.rev += 1
            updated.playback = WatchPlayback(
                status: status,
                positionMs: clampedPos,
                rate: clampedRate,
                anchorServerMs: Self.localNowMs(),
                mediaID: mediaID,
                updatedBy: myUserID
            )
            room = updated
            demoRooms[updated.conversationID] = updated
            notify()
            return
        }

        queuedPlayback = LocalPlayback(
            status: status,
            positionMs: clampedPos,
            rate: clampedRate,
            mediaID: mediaID.flatMap { $0.isEmpty || $0.utf8.count > 128 ? nil : $0 },
            atMs: Self.localNowMs(),
            rev: unconfirmedNavigation == nil ? current.rev : nil
        )
        flushPlayback()
    }

    /// This page's state while the room has none: a room opened in the middle of a film, or the host's next video.
    /// Only the host, or whoever opened the page, may say it. Returns whether it was taken.
    public func announcePlayback(status: String, positionMs: Int, rate: Double, mediaID: String?) -> Bool {
        guard phase == .connected, let room, unconfirmedNavigation == nil,
              unconfirmedPlaybacks == 0, queuedPlayback == nil,
              isHost || pageOpenedByMe
        else { return false }
        if let known = room.playback {
            guard isHost || known.updatedBy == myUserID, WatchMedia.differs(known.mediaID, mediaID) else { return false }
        }
        sendPlayback(status: status, positionMs: positionMs, rate: rate, mediaID: mediaID)
        return true
    }

    /// Sends the first command at once and then at most one per `playbackSpacingMs`, always the newest.
    private func flushPlayback(afterWaiting: Bool = false) {
        guard playbackTask == nil, let next = queuedPlayback else { return }
        let nowMs = Self.localNowMs()
        let waitMs = Self.playbackSpacingMs - (nowMs - lastPlaybackSentAtMs)
        if !afterWaiting, waitMs > 0, waitMs <= Self.playbackSpacingMs {
            playbackTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(waitMs) * 1_000_000)
                guard let self, !Task.isCancelled else { return }
                self.playbackTask = nil
                self.flushPlayback(afterWaiting: true)
            }
            return
        }
        queuedPlayback = nil
        guard phase == .connected else { return }
        // The room counts from the moment the frame arrives: add what passed since, and the way there.
        let late = next.status == "playing" ? Double(max(0, nowMs - next.atMs) + (bestRTTMs ?? 0) / 2) * next.rate : 0
        var payload: [String: Any] = [
            "type": "playback",
            "status": next.status,
            "position_ms": min(next.positionMs + Int(late), WatchPlayback.maxPositionMs),
            "rate": next.rate,
        ]
        if let mediaID = next.mediaID { payload["media_id"] = mediaID }
        if let rev = next.rev { payload["rev"] = rev }
        lastPlaybackSentAtMs = nowMs
        lastSentPlayback = LocalPlayback(
            status: next.status, positionMs: payload["position_ms"] as? Int ?? next.positionMs,
            rate: next.rate, mediaID: next.mediaID, atMs: nowMs, rev: next.rev
        )
        unconfirmedPlaybacks += 1
        sendFrame(payload)
        awaitConfirmation()
    }

    private func dropLocalPlayback() {
        playbackTask?.cancel()
        playbackTask = nil
        queuedPlayback = nil
        lastSentPlayback = nil
        unconfirmedPlaybacks = 0
    }

    /// A command the room never confirmed (refused, lost) must not leave this screen on its own: take the room's state.
    private func awaitConfirmation() {
        confirmTask?.cancel()
        confirmTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled, self.phase == .connected,
                  self.unconfirmedPlaybacks > 0 || self.unconfirmedNavigation != nil
            else { return }
            self.revertToRoom()
        }
    }

    private func revertToRoom() {
        dropLocalPlayback()
        unconfirmedNavigation = nil
        requestResync(force: true)
    }

    private func requestResync(force: Bool = false) {
        let nowMs = Self.localNowMs()
        guard phase == .connected, force || abs(nowMs - lastResyncAtMs) > 2_000 else { return }
        lastResyncAtMs = nowMs
        sendFrame(["type": "resync"])
    }

    public func setControlMode(_ mode: WatchControlMode) {
        guard phase == .connected, isHost, let current = room else { return }
        if preview {
            var updated = current
            updated.rev += 1
            updated.controlMode = mode
            room = updated
            demoRooms[updated.conversationID] = updated
            syncStatusFromRoom(updated)
            notify()
            return
        }
        sendFrame(["type": "set_control_mode", "mode": mode.rawValue])
    }

    public func transferHost(to targetUserID: String) {
        guard phase == .connected, isHost, let current = room,
              let target = current.participants.first(where: { $0.userID == targetUserID && !$0.reconnecting })
        else { return }
        if preview {
            var updated = current
            updated.rev += 1
            updated.hostID = target.userID
            updated.hostName = target.name
            room = updated
            demoRooms[updated.conversationID] = updated
            syncStatusFromRoom(updated)
            notify()
            onNotice?(Strings.Browser.watchHostChanged(target.name))
            return
        }
        sendFrame(["type": "transfer_host", "target_user_id": targetUserID])
    }

    public func resync() {
        guard phase == .connected else { return }
        if preview {
            if let current = room, let url = current.url {
                onRemoteNavigate?(url, current.title)
                if let pb = current.playback { onRemotePlayback?(pb) }
            }
            return
        }
        sendFrame(["type": "resync"])
    }

    // MARK: - Chat Header Status Lookup

    public func status(for conversationID: String) -> WatchRoomStatusSummary? {
        guard conversationID != statusHiddenFor else { return nil }
        return activeStatuses[conversationID]
    }

    public func refreshStatus(for conversationID: String) {
        Task { [weak self] in _ = await self?.askStatus(for: conversationID, timeout: 5) }
    }

    /// Asks the server whether `conversationID` has a room now; what it says is also what the chat shows from then on.
    public func askStatus(for conversationID: String, timeout: TimeInterval = 3) async -> WatchRoomAnswer {
        guard !conversationID.isEmpty else { return .unknown }
        if preview {
            if let existing = demoRooms[conversationID] {
                syncStatusFromRoom(existing)
            } else {
                activeStatuses.removeValue(forKey: conversationID)
            }
            notify()
            return activeStatuses[conversationID].map(WatchRoomAnswer.active) ?? .none
        }
        guard ticketProvider != nil else { return .unknown }
        let epoch = accountEpoch
        do {
            let ticket = try await validTicket()
            guard epoch == accountEpoch, let url = WatchRoomEndpoint.statusURL(fromChatURL: ticket.url, conversationID: conversationID) else { return .unknown }
            var req = URLRequest(url: url)
            req.timeoutInterval = timeout
            req.setValue("Bearer \(ticket.ticket)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse, epoch == accountEpoch else { return .unknown }
            if http.statusCode == 401 { cachedTicket = nil }
            guard http.statusCode == 200 else { return .unknown }
            let summary = WatchProtocolCodec.parseStatusResponse(data)
            // An open chat asks every few seconds and is nearly always told the same: only a change redraws what shows it.
            let changed = activeStatuses[conversationID] != summary
            activeStatuses[conversationID] = summary
            if changed { notify() }
            return summary.map(WatchRoomAnswer.active) ?? .none
        } catch {
            // Not reached: what the chat shows stays.
            return .unknown
        }
    }

    // MARK: - Live WebSocket Lifecycle

    private func connectLive(delayMs: Int) {
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            if delayMs > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
            }
            guard let self, !Task.isCancelled, !self.intentionalClose,
                  let convID = self.activeConversationID,
                  self.ticketProvider != nil
            else { return }
            do {
                let ticket = try await self.validTicket(forceRefresh: self.reconnectAttempt > 0)
                guard !Task.isCancelled, !self.intentionalClose,
                      let wsURL = WatchRoomEndpoint.webSocketURL(fromChatURL: ticket.url, conversationID: convID)
                else { return }
                self.closeSocket()
                let task = self.session.webSocketTask(with: wsURL)
                self.socketTask = task
                task.resume()
                self.expectHello(on: task)

                var authFrame: [String: Any] = [
                    "type": "auth",
                    "ticket": ticket.ticket,
                ]
                // Too long for a frame: join without a page rather than be cut off at every attempt.
                if let url = self.room?.url ?? self.pendingInitialURL, url.absoluteString.utf8.count <= Self.maxURLBytes {
                    authFrame["url"] = url.absoluteString
                }
                let initialTitle = self.room?.title.isEmpty == false ? self.room!.title : self.pendingInitialTitle
                if !initialTitle.isEmpty {
                    authFrame["title"] = Self.clamped(initialTitle)
                }
                self.sendFrame(authFrame)
                self.startReceiveLoop(for: task)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                if case ChatError.ticket(let code, let message) = error, [401, 403, 404].contains(code) {
                    // The session itself is over: asking again cannot help.
                    self.teardownSocket()
                    self.phase = .failed(message.isEmpty ? Strings.Browser.watchErrorUnavailable : message)
                    self.notify()
                    return
                }
                self.handleDisconnect(closeCode: nil, reason: nil)
            }
        }
    }

    /// A connection that opens and then stays silent would show "Connecting…" forever.
    private func expectHello(on task: URLSessionWebSocketTask) {
        helloTask?.cancel()
        helloTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            guard let self, !Task.isCancelled, self.socketTask === task, self.phase != .connected else { return }
            self.handleDisconnect(closeCode: nil, reason: nil)
        }
    }

    private func startReceiveLoop(for task: URLSessionWebSocketTask) {
        receiveTask?.cancel()
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    guard let self, self.socketTask === task else { return }
                    self.lastFrameAtMs = Self.localNowMs()
                    switch message {
                    case .string(let text):
                        if let data = text.data(using: .utf8),
                           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                            self.handleIncoming(obj)
                        }
                    case .data(let data):
                        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                            self.handleIncoming(obj)
                        }
                    @unknown default:
                        break
                    }
                } catch {
                    guard let self, self.socketTask === task else { return }
                    let rawCode = task.closeCode.rawValue
                    self.handleDisconnect(closeCode: rawCode > 0 ? rawCode : nil, reason: nil)
                    return
                }
            }
        }
    }

    /// Pings, and gives up on a connection that no longer answers: a network change leaves it open with nobody there.
    private func startHeartbeat(pingNow: Bool = false) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            var wait = pingNow ? 0 : Self.pingPeriod
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard let self, !Task.isCancelled, self.phase == .connected else { return }
                let askedMs = Self.localNowMs()
                self.sendPing()
                try? await Task.sleep(nanoseconds: UInt64(Self.answerTimeout * 1_000_000_000))
                guard !Task.isCancelled, self.phase == .connected else { return }
                let passed = TimeInterval(Self.localNowMs() - askedMs) / 1_000
                if passed > Self.answerTimeout + 5 || passed < 0 {
                    // The app slept in between: the answer had no chance, ask again at once.
                    wait = 0
                    continue
                }
                if self.socketTask != nil, self.lastFrameAtMs < askedMs {
                    self.handleDisconnect(closeCode: nil, reason: nil)
                    return
                }
                wait = Self.pingPeriod - Self.answerTimeout
            }
        }
    }

    private func sendPing() {
        sendFrame(["type": "ping", "client_time_ms": Self.localNowMs()])
    }

    /// `hello` carries the server's time without its travel time. A few pings right after it find the real offset;
    /// the one with the shortest way is the most exact.
    private func measureClock() {
        clockTask?.cancel()
        clockTask = Task { [weak self] in
            for delay in [0.0, 0.25, 0.6, 1.2] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, !Task.isCancelled, self.phase == .connected else { return }
                self.sendPing()
            }
        }
    }

    private func takeClockSample(clientMs: Int64, serverMs: Int64, nowMs: Int64) {
        let rtt = max(0, nowMs - clientMs)
        guard rtt < 10_000 else { return }
        let offset = serverMs - (clientMs + rtt / 2)
        let wrong = abs(offset - clockOffsetMs) > rtt + 500
        // Let an old record fade, so that a changed route or clock is noticed in time.
        if let best = bestRTTMs, rtt > best, !wrong {
            bestRTTMs = best + max(1, (rtt - best) / 8)
            return
        }
        let moved = abs(offset - clockOffsetMs)
        bestRTTMs = rtt
        clockOffsetMs = offset
        if moved > 60, let playback = room?.playback, playback.isPlaying, playback.updatedBy != myUserID, !hasLocalCommand {
            onRemotePlayback?(playback)
        }
    }

    private var hasLocalCommand: Bool { unconfirmedPlaybacks > 0 || queuedPlayback != nil }

    private func scheduleReauth(untilUnixSec: Int64) {
        reauthTask?.cancel()
        // By the server's clock: a phone set ten minutes ahead would otherwise ask for a ticket every ten seconds.
        let leftMs = untilUnixSec * 1_000 - estimatedServerTimeMs
        let delaySec = max(10, leftMs / 1_000 - 30)
        reauthTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delaySec) * 1_000_000_000)
            for _ in 0..<3 {
                guard let self, !Task.isCancelled, self.phase == .connected, self.ticketProvider != nil else { return }
                if let ticket = try? await self.validTicket(forceRefresh: true) {
                    guard !Task.isCancelled, self.phase == .connected else { return }
                    self.sendFrame(["type": "reauth", "ticket": ticket.ticket])
                    return
                }
                try? await Task.sleep(nanoseconds: 6_000_000_000)
            }
        }
    }

    private func sendFrame(_ dict: [String: Any]) {
        onSendFrameForTesting?(dict)
        guard let task = socketTask,
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let text = String(data: data, encoding: .utf8)
        else { return }
        task.send(.string(text)) { _ in }
    }

    /// - Parameter leaving: the person left on purpose, so the others need not wait for them to come back.
    private func teardownSocket(leaving: Bool = false) {
        reconnectTask?.cancel()
        reconnectTask = nil
        closeSocket(leaving: leaving)
    }

    private func closeSocket(leaving: Bool = false) {
        for task in [receiveTask, pingTask, reauthTask, confirmTask, helloTask, clockTask] { task?.cancel() }
        receiveTask = nil
        pingTask = nil
        reauthTask = nil
        confirmTask = nil
        helloTask = nil
        clockTask = nil
        dropLocalPlayback()
        unconfirmedNavigation = nil
        guard let task = socketTask else { return }
        socketTask = nil
        guard leaving else {
            task.cancel(with: .goingAway, reason: nil)
            return
        }
        onSendFrameForTesting?(["type": "leave"])
        task.send(.string(#"{"type":"leave"}"#)) { _ in task.cancel(with: .normalClosure, reason: nil) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { task.cancel(with: .normalClosure, reason: nil) }
    }

    /// Processes a decoded server frame (internal visibility for deterministic unit tests).
    public func handleIncoming(_ frame: [String: Any]) {
        guard let type = frame["type"] as? String else { return }
        let nowMs = Self.localNowMs()

        switch type {
        case "hello":
            if let you = frame["you"] as? [String: Any], let uid = you["user_id"] as? String {
                myUserID = uid
            }
            if let serverMs = WatchProtocolCodec.int64Value(frame["server_time_ms"]),
               bestRTTMs == nil || abs(serverMs - nowMs - clockOffsetMs) > 1_000 {
                // After a reconnect the measured offset is better than this one, unless a clock was set meanwhile.
                bestRTTMs = nil
                clockOffsetMs = serverMs - nowMs
            }
            if let until = WatchProtocolCodec.int64Value(frame["until"]) {
                scheduleReauth(untilUnixSec: until)
            }
            let rev = WatchProtocolCodec.intValue(frame["rev"]) ?? 0
            if let rawRoom = frame["room"] as? [String: Any],
               let parsed = WatchProtocolCodec.parseRoom(rawRoom, rev: rev, conversationTitle: activeConversationTitle) {
                let previous = room
                let previousURL = previous?.url
                room = parsed
                phase = .connected
                wasConnected = true
                reconnectAttempt = 0
                helloTask?.cancel()
                dropLocalPlayback()
                unconfirmedNavigation = nil
                // A page change that got lost is repeated only over the page it was made on: the others may have moved on.
                let lost = lostNavigation
                lostNavigation = nil
                let repeated = lost.flatMap { mine in
                    canNavigate && WatchURLNormalizer.isEquivalent(parsed.url, previousURL)
                        && (0..<Self.keptRoomMs).contains(nowMs - lostAtMs) ? mine : nil
                }
                if let repeated {
                    room?.playback = nil
                    unconfirmedNavigation = repeated
                    navigationRetried = false
                }
                lastSentBuffering = parsed.participants.first(where: { $0.userID == myUserID })?.buffering ?? false
                syncStatusFromRoom(parsed)
                startHeartbeat()
                measureClock()
                notify()
                if parsed.url == nil, isHost, let mine = pendingInitialURL, mine.absoluteString.utf8.count > Self.maxURLBytes {
                    onNotice?(Strings.Browser.watchPageUnsupported)
                }
                if let repeated {
                    sendNavigation(to: repeated, title: "")
                } else {
                    if let url = parsed.url, lost != nil || !WatchURLNormalizer.isEquivalent(url, previousURL) {
                        onRemoteNavigate?(url, parsed.title)
                    }
                    if let pb = parsed.playback {
                        onRemotePlayback?(pb)
                    }
                }
                if let previous { carryOn(from: previous, nowMs: nowMs) }
            }

        case "snapshot":
            if bestRTTMs == nil, let serverMs = WatchProtocolCodec.int64Value(frame["server_time_ms"]) {
                clockOffsetMs = serverMs - nowMs
            }
            let rev = WatchProtocolCodec.intValue(frame["rev"]) ?? 0
            if let rawRoom = frame["room"] as? [String: Any],
               let parsed = WatchProtocolCodec.parseRoom(rawRoom, rev: rev, conversationTitle: activeConversationTitle),
               rev >= room?.rev ?? 0 {
                // An own page change or command still on its way comes after this state.
                guard unconfirmedNavigation == nil else { return }
                room = parsed
                lastSentBuffering = parsed.participants.first(where: { $0.userID == myUserID })?.buffering ?? false
                syncStatusFromRoom(parsed)
                notify()
                if let url = parsed.url {
                    onRemoteNavigate?(url, parsed.title)
                }
                if let pb = parsed.playback, !hasLocalCommand {
                    onRemotePlayback?(pb)
                }
            }

        case "navigated":
            guard var current = room else { return }
            let rev = WatchProtocolCodec.intValue(frame["rev"]) ?? 0
            guard rev > current.rev else { return }
            noteRevision(rev, after: current.rev)
            current.rev = rev
            if let url = WatchProtocolCodec.webURL(frame["url"]) {
                current.url = url
                current.title = frame["title"] as? String ?? ""
                current.playback = nil
                current.participants = current.participants.map {
                    WatchParticipant(
                        userID: $0.userID,
                        name: $0.name,
                        joinedAtMs: $0.joinedAtMs,
                        reconnecting: $0.reconnecting,
                        buffering: false
                    )
                }
                lastSentBuffering = false
                room = current
                syncStatusFromRoom(current)
                notify()
                let navBy = frame["navigated_by"] as? [String: Any]
                let navUID = navBy?["user_id"] as? String
                let navName = navBy?["name"] as? String ?? ""
                if let mine = unconfirmedNavigation {
                    // Our own page change: this is either its confirmation or something it is about to replace.
                    if navUID == myUserID, WatchURLNormalizer.isEquivalent(mine, url) {
                        unconfirmedNavigation = nil
                        pageOpenedByMe = true
                    }
                    return
                }
                pageOpenedByMe = navUID == myUserID
                dropLocalPlayback()
                // The same account on another device also changes the page: compared by address, not by name.
                onRemoteNavigate?(url, current.title)
                if navUID != myUserID {
                    if !navName.isEmpty {
                        onNotice?(Strings.Browser.watchNewPageBy(navName))
                    }
                }
            }

        case "playback":
            guard var current = room else { return }
            let rev = WatchProtocolCodec.intValue(frame["rev"]) ?? 0
            guard rev > current.rev else { return }
            noteRevision(rev, after: current.rev)
            if let pb = WatchProtocolCodec.parsePlayback(frame["playback"] as? [String: Any]) {
                current.rev = rev
                current.playback = pb
                room = current
                notify()
                if pb.updatedBy == myUserID, unconfirmedPlaybacks > 0 {
                    let isLast = lastSentPlayback.map { $0.status == pb.status && $0.positionMs == pb.positionMs } ?? true
                    unconfirmedPlaybacks = isLast ? 0 : max(1, unconfirmedPlaybacks - 1)
                    return
                }
                guard !hasLocalCommand else { return }
                onRemotePlayback?(pb)
                if pb.updatedBy != myUserID, !isCarriedOn(pb),
                   let name = current.participants.first(where: { $0.userID == pb.updatedBy })?.name, !name.isEmpty {
                    onPlaybackChangedBy?(name, pb)
                }
            }

        case "control_mode":
            guard var current = room else { return }
            let rev = WatchProtocolCodec.intValue(frame["rev"]) ?? 0
            guard rev > current.rev else { return }
            noteRevision(rev, after: current.rev)
            if let mode = WatchControlMode(rawValue: frame["control_mode"] as? String ?? "") {
                current.rev = rev
                current.controlMode = mode
                room = current
                syncStatusFromRoom(current)
                notify()
            }

        case "host_changed":
            guard var current = room else { return }
            let rev = WatchProtocolCodec.intValue(frame["rev"]) ?? 0
            guard rev > current.rev else { return }
            noteRevision(rev, after: current.rev)
            if let hostID = frame["host_id"] as? String {
                let hostName = frame["host_name"] as? String ?? ""
                current.rev = rev
                current.hostID = hostID
                current.hostName = hostName
                room = current
                syncStatusFromRoom(current)
                notify()
                if settleHost() { return }
                let display = hostID == myUserID ? Strings.Browser.watchYou : hostName
                if !display.isEmpty {
                    onNotice?(Strings.Browser.watchHostChanged(display))
                }
            }

        case "participants":
            guard var current = room else { return }
            let rev = WatchProtocolCodec.intValue(frame["rev"]) ?? 0
            guard rev > current.rev else { return }
            noteRevision(rev, after: current.rev)
            current.rev = rev
            current.participants = WatchProtocolCodec.parseParticipants(frame["participants"])
            lastSentBuffering = current.participants.first(where: { $0.userID == myUserID })?.buffering ?? false
            room = current
            syncStatusFromRoom(current)
            notify()
            settleHost()

        case "reaction":
            if let reaction = WatchProtocolCodec.parseReaction(frame) {
                onReaction?(reaction)
            }

        case "pong":
            if let clientMs = WatchProtocolCodec.int64Value(frame["client_time_ms"]),
               let serverMs = WatchProtocolCodec.int64Value(frame["server_time_ms"]) {
                takeClockSample(clientMs: clientMs, serverMs: serverMs, nowMs: nowMs)
            }

        case "reauth_ok":
            if let until = WatchProtocolCodec.int64Value(frame["until"]) {
                scheduleReauth(untilUnixSec: until)
            }

        case "reconnect":
            let afterMs = WatchProtocolCodec.intValue(frame["after_ms"]) ?? 500
            noteConnectionLost()
            teardownSocket()
            lastSentBuffering = false
            phase = .reconnecting
            notify()
            connectLive(delayMs: max(100, min(afterMs, 5_000)))

        case "room_closed":
            let reason = frame["reason"] as? String ?? ""
            if reason == "conflict_resolved" {
                noteConnectionLost()
                teardownSocket()
                lastSentBuffering = false
                phase = .reconnecting
                notify()
                connectLive(delayMs: 250)
            } else {
                let convID = activeConversationID
                intentionalClose = true
                teardownSocket()
                endSession()
                if let convID { activeStatuses.removeValue(forKey: convID) }
                notify()
                onNotice?(Strings.Browser.watchClosedNotice)
            }

        case "error":
            handleError(frame)

        default:
            break
        }
    }

    /// Frames the app sends by itself fail silently: the person did nothing. `op` names the frame (newer servers).
    private func handleError(_ frame: [String: Any]) {
        let code = frame["code"] as? String ?? ""
        let op = frame["op"] as? String
        if code == "unsupported", op == nil || op == "leave" { return }
        if unconfirmedNavigation != nil, op == nil || op == "navigate" {
            if code == "rate_limited", !navigationRetried, let url = unconfirmedNavigation {
                navigationRetried = true
                confirmTask?.cancel()
                confirmTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self, !Task.isCancelled, self.unconfirmedNavigation == url else { return }
                    self.sendNavigation(to: url, title: "")
                }
                return
            }
            if code == "invalid_url" {
                // The person stays on the page that cannot be shared; the room stays where it was.
                unconfirmedNavigation = nil
                notify()
                onNotice?(Strings.Browser.watchPageUnsupported)
                return
            }
            revertToRoom()
        } else if op == "playback" || (op == nil && unconfirmedPlaybacks > 0) {
            revertToRoom()
            return
        }
        if let op, ["playback", "buffering", "ping", "resync"].contains(op) { return }
        if op == nil, code == "rate_limited" { return }
        // Joining with a page the server refuses also closes the connection (4000), which has its own notice.
        if code == "invalid_url" { return }
        if let message = frame["message"] as? String, !message.isEmpty {
            onNotice?(message)
        }
    }

    /// After `hello`: the same room, or a new one that has to be brought back to where the previous one was.
    private func carryOn(from previous: WatchRoomSnapshot, nowMs: Int64) {
        guard let room, previous.conversationID == room.conversationID, previous.startedAtMs > 0,
              previous.startedAtMs != room.startedAtMs, nowMs - lostAtMs < Self.keptRoomMs
        else { return }
        // Two releases in a row: the person who was host before the first one is still the one to get the room back.
        let earlier = keptRoom.flatMap { $0.untilMs > nowMs && !$0.hostSettled ? $0 : nil }
        let kept = KeptRoom(
            playback: previous.playback ?? earlier?.playback,
            hostID: earlier?.hostID ?? previous.hostID,
            controlMode: earlier?.controlMode ?? previous.controlMode,
            untilMs: earlier?.untilMs ?? lostAtMs + Self.keptRoomMs
        )
        keptRoom = kept
        if isHost, room.playback == nil, unconfirmedNavigation == nil, let playback = kept.playback,
           WatchURLNormalizer.isEquivalent(room.url, previous.url) {
            // One client says where the film is, by the room's clock rather than by its own player.
            let position = playback.expectedPositionMs(atServerTimeMs: estimatedServerTimeMs)
            onRemotePlayback?(WatchPlayback(
                status: playback.status, positionMs: position, rate: playback.rate,
                anchorServerMs: estimatedServerTimeMs, mediaID: playback.mediaID, updatedBy: myUserID
            ))
            sendPlayback(status: playback.status, positionMs: position, rate: playback.rate, mediaID: playback.mediaID)
        }
        settleHost()
    }

    /// Whoever was first back became the host: give the role back to the person who had it, once.
    /// Returns whether that person has just got it, which is no news for anyone.
    @discardableResult
    private func settleHost() -> Bool {
        guard let kept = keptRoom, !kept.hostSettled, let room, phase == .connected else { return false }
        guard Self.localNowMs() < kept.untilMs else {
            keptRoom = nil
            return false
        }
        if room.hostID == kept.hostID {
            keptRoom?.hostSettled = true
            if isHost, kept.controlMode != room.controlMode { setControlMode(kept.controlMode) }
            return true
        }
        if isHost, !kept.handedBack, room.participants.contains(where: { $0.userID == kept.hostID && !$0.reconnecting }) {
            keptRoom?.handedBack = true
            transferHost(to: kept.hostID)
        }
        return false
    }

    /// The room is only being put back together: "Anna resumed" or "New host" would report nothing that happened.
    private func isCarriedOn(_ playback: WatchPlayback) -> Bool {
        guard let kept = keptRoom, kept.untilMs > Self.localNowMs(), let before = kept.playback else { return false }
        let now = estimatedServerTimeMs
        return before.status == playback.status
            && abs(before.expectedPositionMs(atServerTimeMs: now) - playback.expectedPositionMs(atServerTimeMs: now)) < 2_000
    }

    /// Every change of the room raises `rev` by one and is sent to everybody: a jump means a frame was lost.
    private func noteRevision(_ rev: Int, after known: Int) {
        if rev > known + 1 { requestResync() }
    }

    func handleDisconnect(closeCode: Int?, reason: String?) {
        guard !intentionalClose else { return }
        noteConnectionLost()
        teardownSocket()
        lastSentBuffering = false

        // Terminal close codes per the design notes
        if let code = closeCode, [4000, 4003, 4008, 4009, 4010, 4029].contains(code) {
            if let convID = activeConversationID, code == 4008 || code == 4010 {
                activeStatuses.removeValue(forKey: convID)
            }
            endSession()
            notify()
            onNotice?(Self.notice(forCloseCode: code))
            return
        }

        reconnectAttempt += 1
        // Someone already watching gets about three minutes (a tunnel, a lift); a first connection fails sooner.
        if reconnectAttempt > (wasConnected ? 20 : 6) {
            phase = .failed(reason ?? Strings.Browser.watchErrorUnavailable)
            notify()
            return
        }

        phase = .reconnecting
        notify()
        // Back in a room the first try comes soon: a release takes a few seconds, and so does the server's patience.
        let firstMs = wasConnected ? 400 : 1_000
        let baseMs = min(firstMs * (1 << min(reconnectAttempt - 1, 5)), 10_000)
        let jitter = Int.random(in: 0...400)
        connectLive(delayMs: baseMs + jitter)
    }

    func backdateConnectionLoss(byMs ms: Int64) { lostAtMs -= ms }

    /// Called before the socket is torn down; only the first loss counts, not the attempts that follow it.
    private func noteConnectionLost() {
        guard phase == .connected else { return }
        lostAtMs = Self.localNowMs()
        lostNavigation = unconfirmedNavigation
    }

    private static func notice(forCloseCode code: Int) -> String {
        switch code {
        case 4000: return Strings.Browser.watchPageUnsupported
        case 4003: return Strings.Browser.watchNoAccess
        case 4009: return Strings.Browser.watchOtherDevice
        case 4029: return Strings.Browser.watchRoomFull
        default: return Strings.Browser.watchClosedNotice
        }
    }

    // MARK: - Demo Simulation

    private func startDemoRoom(
        conversationID: String,
        conversationTitle: String,
        initialURL: URL?,
        initialTitle: String
    ) {
        let nowMs = Self.localNowMs()
        cancelDemoPeer()
        myUserID = "demo-me"
        let peerName = demoPeerName ?? (conversationTitle.isEmpty ? Strings.Browser.watchDemoPeer : conversationTitle)

        if var existing = demoRooms[conversationID] {
            if !existing.participants.contains(where: { $0.userID == myUserID }) {
                existing.participants.append(
                    WatchParticipant(userID: myUserID, name: Strings.Browser.watchYou, joinedAtMs: nowMs)
                )
            }
            existing.rev += 1
            demoRooms[conversationID] = existing
            room = existing
            phase = .connected
            syncStatusFromRoom(existing)
            notify()
            if let url = existing.url {
                onRemoteNavigate?(url, existing.title)
            }
            return
        }

        let created = WatchRoomSnapshot(
            conversationID: conversationID,
            conversationTitle: conversationTitle,
            rev: 1,
            hostID: myUserID,
            hostName: Strings.Browser.watchYou,
            controlMode: .hostOnly,
            url: initialURL,
            title: initialTitle,
            startedAtMs: nowMs,
            playback: nil,
            participants: [WatchParticipant(userID: myUserID, name: Strings.Browser.watchYou, joinedAtMs: nowMs)]
        )
        demoRooms[conversationID] = created
        room = created
        phase = .connected
        syncStatusFromRoom(created)
        notify()

        let delay = UInt64(demoPeerDelay * 1_000_000_000)
        demoPeerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            self?.demoPeerJoins(conversationID: conversationID, name: peerName)
        }
    }

    private func demoPeerJoins(conversationID: String, name: String) {
        guard preview, activeConversationID == conversationID, var current = room,
              !current.participants.contains(where: { $0.userID == "demo-peer" })
        else { return }
        current.rev += 1
        current.participants.append(WatchParticipant(userID: "demo-peer", name: name, joinedAtMs: Self.localNowMs()))
        room = current
        demoRooms[conversationID] = current
        syncStatusFromRoom(current)
        notify()
    }

    private func cancelDemoPeer() {
        demoPeerTask?.cancel()
        demoPeerTask = nil
    }

    private func leaveDemoRoom(conversationID: String) {
        cancelDemoPeer()
        removeFromDemoRoom(conversationID: conversationID)
        phase = .idle
        room = nil
        activeConversationID = nil
        activeConversationTitle = ""
        notify()
    }

    /// The others go on watching; a room with nobody left is over.
    private func removeFromDemoRoom(conversationID: String) {
        if var existing = demoRooms[conversationID] {
            existing.participants.removeAll { $0.userID == myUserID }
            if let remaining = existing.participants.first {
                existing.hostID = remaining.userID
                existing.hostName = remaining.name
                existing.rev += 1
                demoRooms[conversationID] = existing
                syncStatusFromRoom(existing)
            } else {
                demoRooms.removeValue(forKey: conversationID)
                activeStatuses.removeValue(forKey: conversationID)
            }
        }
    }

    private func syncStatusFromRoom(_ snapshot: WatchRoomSnapshot) {
        activeStatuses[snapshot.conversationID] = WatchRoomStatusSummary(
            conversationID: snapshot.conversationID,
            hostID: snapshot.hostID,
            hostName: snapshot.hostName,
            viewersCount: snapshot.participants.count,
            controlMode: snapshot.controlMode,
            startedAtMs: snapshot.startedAtMs
        )
    }

    private func notify() {
        onChange?()
    }

    private static func localNowMs() -> Int64 {
        Int64((Date().timeIntervalSince1970 * 1_000).rounded())
    }
}
