import Foundation

/// The network as the rules see it: Low Data Mode before all, then a paid or limited one (a phone's hotspot too), else Wi-Fi.
public enum MediaNetwork: String, CaseIterable, Codable, Sendable { case wifi, mobile, saver }

/// What may be loaded before anybody taps it.
public enum MediaWhat: Sendable {
    case photo
    /// A whole video, and only what its first seconds need.
    case video, videoStart
    case file
    /// A voice message of the open chat (VoiceAhead.opening), and the next one of a queue that plays.
    case voice, nextVoice
    /// A round video on the screen, for its silent loop.
    case circle
    /// The next story while the viewer is open.
    case nextStory
}

/// What the phone loads by itself: the table built into the app, with what the server
/// put in its place in `ready`, and over both what the person chose.
public struct MediaRules: Equatable, Sendable {
    public struct Network: Equatable, Sendable {
        public var photos: Bool
        /// The biggest one loaded, in bytes; 0 for none.
        public var videoMax: Int64
        public var videoStart: Bool
        public var fileMax: Int64
        /// Anything at all may come by itself. It is not of the server's table: false in Low Data Mode and where the person switched
        /// loading off, which stops also what has no switch of its own.
        public var automatic = true
        public init(photos: Bool, videoMax: Int64, videoStart: Bool, fileMax: Int64) {
            self.photos = photos; self.videoMax = videoMax; self.videoStart = videoStart; self.fileMax = fileMax
        }
        static let nothing: Network = {
            var nothing = Network(photos: false, videoMax: 0, videoStart: false, fileMax: 0)
            nothing.automatic = false
            return nothing
        }()
    }
    public struct Reserve: Equatable, Sendable {
        public var enabled: Bool
        public var dailyBytes: Int64
        public var chats: Int
    }

    public var wifi, mobile, saver: Network
    public var reserve: Reserve

    /// The most a size may be set to, by the server or the person.
    public static let sizeLimit: Int64 = 100 << 20
    static let dailyLimit: Int64 = 1 << 30, chatsLimit = 20

    public static let builtIn = MediaRules(wifi: Network(photos: true, videoMax: 20 << 20, videoStart: true, fileMax: 0),
                                           mobile: Network(photos: true, videoMax: 0, videoStart: true, fileMax: 0),
                                           saver: .nothing, reserve: Reserve(enabled: true, dailyBytes: 200 << 20, chats: 5))

    public subscript(network: MediaNetwork) -> Network {
        get {
            switch network {
            case .wifi: return wifi
            case .mobile: return mobile
            case .saver: return saver
            }
        }
        set {
            switch network {
            case .wifi: wifi = newValue
            case .mobile: mobile = newValue
            case .saver: saver = newValue
            }
        }
    }

    /// The server's word. A field of a wrong type or out of its limits is the built-in one; what is not known is passed over;
    /// nil for another version, or for what is no table at all.
    static func served(_ json: Data) -> MediaRules? {
        guard let table = try? JSONSerialization.jsonObject(with: json) as? [String: Any], AppJSON.int(table["version"]) == 1 else { return nil }
        func size(_ value: Any?, upTo most: Int64, or known: Int64) -> Int64 {
            guard let size = AppJSON.int(value), (0...most).contains(Int64(size)) else { return known }
            return Int64(size)
        }
        func network(_ value: Any?, _ known: Network) -> Network {
            guard let value = value as? [String: Any] else { return known }
            return Network(photos: AppJSON.bool(value["photos"]) ?? known.photos, videoMax: size(value["video_max"], upTo: sizeLimit, or: known.videoMax),
                           videoStart: AppJSON.bool(value["video_start"]) ?? known.videoStart, fileMax: size(value["file_max"], upTo: sizeLimit, or: known.fileMax))
        }
        var rules = builtIn
        rules.wifi = network(table["wifi"], builtIn.wifi)
        rules.mobile = network(table["mobile"], builtIn.mobile)
        // Low Data Mode is the person's wish: the server may only take from it.
        let saver = network(table["saver"], builtIn.saver), least = builtIn.saver
        rules.saver = Network(photos: saver.photos && least.photos, videoMax: min(saver.videoMax, least.videoMax),
                              videoStart: saver.videoStart && least.videoStart, fileMax: min(saver.fileMax, least.fileMax))
        rules.saver.automatic = least.automatic
        if let value = table["reserve"] as? [String: Any] {
            rules.reserve = Reserve(enabled: AppJSON.bool(value["enabled"]) ?? builtIn.reserve.enabled,
                                    dailyBytes: size(value["daily_bytes"], upTo: dailyLimit, or: builtIn.reserve.dailyBytes),
                                    chats: Int(size(value["chats"], upTo: Int64(chatsLimit), or: Int64(builtIn.reserve.chats))))
        }
        return rules
    }

    /// Whether this is loaded by itself. `size`: as the message declares it; a photo, a video or a file that does not say is left
    /// for a tap.
    public func loads(_ what: MediaWhat, size: Int64?, on network: MediaNetwork) -> Bool {
        let rule = self[network]
        switch what {
        case .nextVoice, .circle, .nextStory: return rule.automatic
        case .voice: return rule.automatic && (network == .wifi ? (size ?? 0) <= VoiceAhead.largest : (1...VoiceAhead.largestMetered).contains(size ?? 0))
        case .photo, .video, .videoStart, .file: break
        }
        guard let size, size > 0 else { return false }
        switch what {
        case .photo: return rule.photos
        case .video: return size <= rule.videoMax
        case .videoStart: return rule.videoStart
        case .file: return size <= rule.fileMax
        case .voice, .nextVoice, .circle, .nextStory: return false
        }
    }
}

/// What the person changed on «Автозагрузка», by network: only those fields; the others go on following the server.
public struct MediaChoices: Codable, Equatable, Sendable {
    public struct Network: Codable, Equatable, Sendable {
        /// Off: nothing at all is loaded by itself; the choices below wait for it.
        public var off: Bool?
        public var photos: Bool?
        public var videoMax: Int64?
        public var fileMax: Int64?
        public init(off: Bool? = nil, photos: Bool? = nil, videoMax: Int64? = nil, fileMax: Int64? = nil) {
            self.off = off; self.photos = photos; self.videoMax = videoMax; self.fileMax = fileMax
        }
        var isEmpty: Bool { self == Network() }
    }
    private var networks: [String: Network] = [:]
    public init() {}

    public subscript(network: MediaNetwork) -> Network {
        get { networks[network.rawValue] ?? Network() }
        set { networks[network.rawValue] = newValue.isEmpty ? nil : newValue }
    }

    func over(_ rules: MediaRules) -> MediaRules {
        var result = rules
        for network in MediaNetwork.allCases {
            let chosen = self[network]
            guard chosen.off != true else { result[network] = .nothing; continue }
            if let photos = chosen.photos { result[network].photos = photos }
            if let size = chosen.videoMax { result[network].videoMax = min(max(0, size), MediaRules.sizeLimit) }
            if let size = chosen.fileMax { result[network].fileMax = min(max(0, size), MediaRules.sizeLimit) }
        }
        return result
    }
}
