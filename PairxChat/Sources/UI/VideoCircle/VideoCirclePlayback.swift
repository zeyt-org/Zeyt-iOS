import AVFoundation
import UIKit

/// Round videos are played from local files: the bytes are fetched once through the chat's media transport and kept
/// in the media cache (MediaCache, under the limit of «Хранилище»). The circles recorded on this device stay in a folder
/// of their own here: one may still be waiting to be sent, and no limit or clearing may take that one (`clear`).
@MainActor final class VideoCircleLibrary {
    static let shared = VideoCircleLibrary()
    private static let limit = 24
    nonisolated private static let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("pairx-video-circles", isDirectory: true)
    private var directory: URL { Self.directory }
    private var scoped: String?

    /// Another account must not find the previous one's recordings. The owner is written next to the files,
    /// so the cache survives a relaunch of the same account.
    private func scope() {
        let account = PairxChatMedia.account
        guard scoped != account, !account.isEmpty else { return }
        scoped = account
        let marker = directory.appendingPathComponent("owner")
        if (try? String(contentsOf: marker, encoding: .utf8)) == account { return }
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data(account.utf8).write(to: marker, options: [.atomic, .completeFileProtection])
    }

    /// Only a file of this cache is a recording to send.
    func owns(_ file: URL) -> Bool { file.isFileURL && file.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path && key(file) != nil }

    /// The upload id a media address ends with; only such addresses are cached.
    fileprivate func key(_ url: URL) -> String? {
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        return ChatIDs.isUUID(name) ? name : nil
    }

    /// Where a recording made on this device is written: once sent, it plays from here without a download.
    func recordingURL(id: String) -> URL? {
        scope()
        guard scoped != nil, ChatIDs.isUUID(id) else { return nil }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        prune()
        return directory.appendingPathComponent(id.lowercased() + ".mp4")
    }

    /// The recording with this upload id, while it is still on the device.
    func recording(id: String) -> URL? {
        // Asked for every circle on each pass over the chat: no folder work here, only a look.
        scope()
        guard scoped != nil, ChatIDs.isUUID(id) else { return nil }
        let file = directory.appendingPathComponent(id.lowercased() + ".mp4")
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    func cached(_ url: URL) -> URL? {
        if AttachmentURL.isDemo(url) { return url }
        // A queued round video is addressed by its own file.
        if owns(url) { return FileManager.default.fileExists(atPath: url.path) ? url : nil }
        scope()
        guard scoped != nil, AttachmentURL.isPrivate(url) || AttachmentURL.isEncrypted(url), let key = key(url) else { return nil }
        // Recorded here, or kept from an earlier download (a release before the media cache kept them here too).
        let file = directory.appendingPathComponent(key + ".mp4")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        return MediaCache.shared.file(for: url)
    }

    func file(for url: URL) async -> URL? {
        if let cached = cached(url) { return cached }
        guard scoped != nil, AttachmentURL.isPrivate(url) || AttachmentURL.isEncrypted(url), key(url) != nil else { return nil }
        let account = PairxChatMedia.account
        guard let file = try? await MediaCache.shared.file(for: url, kind: .circles), PairxChatMedia.account == account else { return nil }
        return file
    }

    /// The video of a circle on the screen, for its silent loop: fetched while the rules let it (MediaAutoload).
    func ahead(for url: URL) async -> URL? {
        if let cached = cached(url) { return cached }
        return try? await MediaAutoload.shared.whileAllowed(.circle, size: nil) { await VideoCircleLibrary.shared.file(for: url) }
    }

    /// The first frame, for a circle that has no preview from the server.
    func poster(for file: URL) async -> UIImage? {
        let key = "circle-poster:" + file.lastPathComponent
        if let cached = ImageCache.shared.getFromMemory(key) { return cached }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        guard let frame = try? await generator.image(at: .zero).image else { return nil }
        let image = UIImage(cgImage: frame)
        await ImageCache.shared.set(image, for: key)
        return image
    }

    /// What the recordings take («Хранилище»).
    nonisolated static func size() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.filter { $0.pathExtension == "mp4" }.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// «Хранилище» was cleared: the recordings go, but not one that waits to be sent, plays or loops on the screen.
    func clear() {
        var used = VideoCirclePreviews.shared.keys
        if let playing = AudioPlayerManager.shared.currentItem, playing.type == .videoCircle, let key = key(playing.url) { used.insert(key) }
        for message in ChatRuntime.shared.session?.store.pending ?? [] {
            if let media = message.media, media.kind == .videoCircle { used.insert(media.id.lowercased()) }
        }
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "mp4" {
            if let key = key(file), used.contains(key) { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Signed out: the account's recordings go with its other media. A folder another account has already taken stays.
    func erase(account: String) {
        guard !account.isEmpty, scoped == nil || scoped == account else { return }
        if let owner = try? String(contentsOf: directory.appendingPathComponent("owner"), encoding: .utf8), owner != account { return }
        scoped = nil
        try? FileManager.default.removeItem(at: directory)
    }

    /// Keeps the recordings' folder small once they are sent.
    private func prune() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys).filter({ $0.pathExtension == "mp4" }),
              files.count > Self.limit else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast) }.sorted { $0.1 > $1.1 }
        for (file, _) in dated.dropFirst(Self.limit) { try? FileManager.default.removeItem(at: file) }
    }
}

/// Muted, looping previews of the round videos on screen: Telegram plays them silently while the chat scrolls.
/// A preview has no audio track at all, so it never touches the audio session or whatever else is playing.
@MainActor final class VideoCirclePreviews {
    static let shared = VideoCirclePreviews()
    private struct Loop { let player: AVQueuePlayer; let looper: AVPlayerLooper; let file: URL }
    /// A loop is let go with the last row that shows it: the open chat and the preview of a chat may show the same message.
    private struct Entry { let loop: Loop; var owners: Set<UUID>; var player: AVQueuePlayer { loop.player } }
    private struct Loading { let task: Task<Void, Never>; let url: URL; var waiting: [UUID: (AVPlayer?) -> Void] }
    private var entries: [Int: Entry] = [:]
    private var loading: [Int: Loading] = [:]

    /// Low Power Mode turns the autoplay off, as it does in Telegram.
    var enabled: Bool { !ProcessInfo.processInfo.isLowPowerModeEnabled }

    /// While a round video is being recorded the loops stand still: the camera and the microphone come first.
    var suspended = false { didSet { if suspended { entries.values.forEach { $0.player.pause() } } } }

    /// The circles whose files the loops read, by the library's keys.
    fileprivate var keys: Set<String> {
        let files: [URL] = entries.values.map { $0.loop.file } + loading.values.map { $0.url }
        return Set(files.compactMap { VideoCircleLibrary.shared.key($0) })
    }

    func player(_ message: Int) -> AVPlayer? { entries[message]?.player }

    /// Calls back once the video is on the device and its silent loop is ready; nil when it cannot be shown.
    func request(_ message: Int, url: URL, owner: UUID, ready: @escaping (AVPlayer?) -> Void) {
        if let entry = entries[message] { entries[message]?.owners.insert(owner); ready(entry.player); return }
        guard enabled else { ready(nil); return }
        if loading[message] != nil { loading[message]?.waiting[owner] = ready; return }
        let task = Task { [weak self] in
            let loop = await Self.make(url)
            guard let self, !Task.isCancelled, let waiting = self.loading.removeValue(forKey: message)?.waiting else { return }
            if let loop { self.entries[message] = Entry(loop: loop, owners: Set(waiting.keys)) }
            waiting.values.forEach { $0(loop?.player) }
        }
        loading[message] = Loading(task: task, url: url, waiting: [owner: ready])
    }

    func cancel(_ message: Int, owner: UUID) {
        if loading[message]?.waiting.removeValue(forKey: owner) != nil, loading[message]?.waiting.isEmpty == true {
            loading[message]?.task.cancel(); loading[message] = nil
        }
        if entries[message]?.owners.remove(owner) != nil, entries[message]?.owners.isEmpty == true {
            entries[message]?.player.pause(); entries[message] = nil
        }
    }

    func reset() {
        loading.values.forEach { $0.task.cancel() }; loading = [:]
        entries.values.forEach { $0.player.pause() }; entries = [:]
    }

    private static func make(_ url: URL) async -> Loop? {
        guard let file = await VideoCircleLibrary.shared.ahead(for: url) else { return nil }
        let asset = AVURLAsset(url: file), composition = AVMutableComposition()
        guard let video = try? await asset.loadTracks(withMediaType: .video).first, let duration = try? await asset.load(.duration), duration.seconds > 0,
              let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              (try? track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: video, at: .zero)) != nil else { return nil }
        if let transform = try? await video.load(.preferredTransform) { track.preferredTransform = transform }
        let player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.automaticallyWaitsToMinimizeStalling = false
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: composition))
        return Loop(player: player, looper: looper, file: file)
    }
}

/// Ring around a playing round video: white at 60 %.
final class VideoCircleRing: CAShapeLayer {
    override init() {
        super.init()
        fillColor = UIColor.clear.cgColor
        strokeColor = UIColor(white: 1, alpha: 0.6).cgColor
        lineWidth = 3
        lineCap = .round
        strokeEnd = 0
        actions = ["strokeEnd": NSNull(), "path": NSNull(), "bounds": NSNull(), "position": NSNull()]
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    func fit(_ size: CGSize) {
        frame = CGRect(origin: .zero, size: size)
        let inset = lineWidth / 2 + 1.5
        path = UIBezierPath(arcCenter: CGPoint(x: size.width / 2, y: size.height / 2), radius: max(0, min(size.width, size.height) / 2 - inset),
                            startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true).cgPath
    }
}

/// A player's picture as a view: its frame animates with the circle it sits in.
final class VideoCircleLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        playerLayer.videoGravity = .resizeAspectFill
    }
    required init?(coder: NSCoder) { fatalError() }
}
