import AVFoundation
import MediaPlayer
import UIKit

/// One account-scoped player shared by message cells, the peer gallery and the voice overlay.
@MainActor final class AudioPlayerManager {
    static let shared = AudioPlayerManager()
    static let didChange = Notification.Name("PairxVoicePlaybackDidChange")

    struct Item: Equatable {
        let id: String
        let messageId: Int
        let url: URL
        let type: AttachmentType
        let duration: Float
        let waveform: [UInt8]
        let senderName: String
        let chatTitle: String
        var conversationID = ""
        var createdAt: Double = 0
        /// For fetching ahead (VoiceAhead): bytes, 0 when not known; mine; heard already.
        var size: Int64 = 0
        var mine = false
        var heard = true
        static func == (lhs: Item, rhs: Item) -> Bool { lhs.id == rhs.id && lhs.conversationID == rhs.conversationID }
    }

    private(set) var currentItem: Item?
    private(set) var account = ""
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var currentTime: Float = 0
    private(set) var duration: Float = 0
    var playbackRate: Float = 1 {
        didSet {
            if isPlaying { player?.rate = playbackRate }
            UserDefaults.standard.set(playbackRate, forKey: "voicePlaybackRate")
            notify()
        }
    }
    var avPlayer: AVPlayer? { player }
    private(set) var playlist: [Item] = []
    private(set) var currentIndex = -1
    var canPlayPrevious: Bool { currentIndex > 0 }
    var canPlayNext: Bool { currentIndex >= 0 && currentIndex + 1 < playlist.count }
    var totalDuration: Float {
        let value = duration > 0 ? duration : currentItem?.duration ?? 0
        return value.isFinite ? max(0, value) : 0
    }
    var progress: Float { totalDuration > 0 ? min(1, max(0, currentTime / totalDuration)) : 0 }
    var speedLabel: String { String(format: "%gx", playbackRate) }

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var playerStatus: NSKeyValueObservation?
    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var downloadTask: Task<Void, Never>?
    private var localFile: URL?
    private var generation = UUID()
    private var registryAccount = ""
    private var prepared: [String: [Item]] = [:]
    /// Moves with every registration, so that a screen knows its own is still the last (PairxChatController.apply).
    private(set) var preparedRevision = 0
    private var resumeAfterInterruption = false
    private var seekRevision = 0
    private var seeking = false

    private init() {
        let saved = UserDefaults.standard.float(forKey: "voicePlaybackRate")
        playbackRate = [Float(0.5), 1, 1.5, 2].contains(saved) ? saved : 1
        interruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? NSNumber)?.uintValue
            let options = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? NSNumber)?.uintValue ?? 0
            Task { @MainActor in
                guard let self else { return }
                if type == AVAudioSession.InterruptionType.began.rawValue {
                    let wasPlaying = self.isPlaying
                    self.pause(); self.resumeAfterInterruption = wasPlaying
                } else if type == AVAudioSession.InterruptionType.ended.rawValue {
                    let resume = self.resumeAfterInterruption && AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
                    self.resumeAfterInterruption = false
                    if resume { self.resume() }
                }
            }
        }
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? NSNumber)?.uintValue
            if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                Task { @MainActor in self?.pause() }
            }
        }
    }

    private func notify() { NotificationCenter.default.post(name: Self.didChange, object: self) }

    /// Register the visible history without replacing a queue playing in another conversation.
    func prepare(_ messages: [PairxMessage], chatTitle: String, selfID: String = "") {
        preparedRevision += 1
        if registryAccount != PairxChatMedia.account {
            if currentItem != nil { stop() }
            registryAccount = PairxChatMedia.account; prepared = [:]
            aheadTasks.forEach { $0.cancel() }
            aheadTasks = []; aheadTried = [:]
        }
        // Voice and round video messages form one queue: the next one starts when one ends.
        let items = messages.sorted { $0.created_at < $1.created_at }.compactMap { message -> Item? in
            let circle = message.media?.kind == "video_circle"
            guard message.media?.kind == "voice" || circle, let id = Int(message.id),
                  let string = message.attachment_url, let url = URL(string: string), AttachmentURL.canLoad(url) else { return nil }
            return Item(id: "\(circle ? "vc" : "voice")_\(id)", messageId: id, url: url, type: circle ? .videoCircle : .voice,
                        duration: message.media?.metadata?.duration ?? 0, waveform: message.media?.metadata?.waveform ?? [],
                        senderName: message.sender_id == selfID ? Strings.Chat.you : message.sender_name ?? chatTitle, chatTitle: chatTitle,
                        conversationID: message.conversation_id, createdAt: message.created_at,
                        size: message.media?.size ?? 0, mine: message.sender_id == selfID, heard: message.listened != false)
        }
        guard let conversation = items.first?.conversationID else { return }
        prepared[conversation] = items
        if let current = currentItem, items.contains(current) { setPlaylist(items) }
        fetchAhead(VoiceAhead.opening(Self.voices(items), unmetered: UnmeteredNetwork.shared.available), of: items, as: .voice)
    }

    // MARK: Ahead of the tap

    private var aheadTasks: [Task<Void, Never>] = []
    /// When an address may be asked for ahead again: not in this run once it was, half a minute after a failure.
    private var aheadTried: [URL: Date] = [:]

    private static func voices(_ items: [Item]) -> [VoiceAhead.Voice] {
        items.filter { $0.type == .voice }.map { VoiceAhead.Voice(id: $0.id, mine: $0.mine, heard: $0.heard, size: $0.size) }
    }

    /// Puts these on the phone, the first of them first, so that a tap plays at once, while the rules let it (MediaAutoload).
    /// Nothing of a protected chat, whose files stay only once they were opened. Nothing is marked heard by it.
    private func fetchAhead(_ ids: [String], of items: [Item], as what: MediaWhat) {
        let now = Date()
        let found = ids.compactMap { id in items.first { $0.id == id } }
            .filter { (aheadTried[$0.url] ?? .distantPast) <= now && MediaAutoload.shared.loads(what, size: $0.size) }
        guard !found.isEmpty, UnmeteredNetwork.shared.mayFetchAhead, let chat = items.first?.conversationID,
              ChatRuntime.shared.session?.store.known(chat)?.isProtected == false else { return }
        // Asked for last, it goes first (MediaDispatcher); of a chat left meanwhile only a few still wait.
        for item in found.reversed() where MediaCache.shared.file(for: item.url, touch: false) == nil {
            let url = item.url, size = item.size
            aheadTried[url] = .distantFuture
            aheadTasks.append(Task { [weak self] in
                do {
                    _ = try await FetchWant.$current.withValue(.next) {
                        try await MediaAutoload.shared.whileAllowed(what, size: size) { try await MediaCache.shared.file(for: url, kind: .voice) }
                    }
                }
                catch { self?.aheadTried[url] = Date(timeIntervalSinceNow: 30) }
            })
        }
        while aheadTasks.count > VoiceAhead.opened + VoiceAhead.following { aheadTasks.removeFirst().cancel() }
    }

    func playVoice(id: String, conversation: String) {
        guard let item = prepared[conversation]?.first(where: { String($0.messageId) == id }) else { return }
        if item == currentItem { togglePlayback() } else { play(item: item) }
    }

    func play(item: Item) {
        // Cells carry a small playback handle; registered history supplies sender and conversation metadata.
        let queue = prepared.values.first { $0.contains(where: { $0.id == item.id }) }
        let resolved = queue?.first { $0.id == item.id } ?? item
        if let queue { playlist = queue }
        else if !playlist.contains(resolved) { playlist = [resolved] }
        currentIndex = playlist.firstIndex(of: resolved) ?? 0
        startPlayback(item: resolved)
    }

    func setPlaylist(_ items: [Item]) {
        playlist = items
        currentIndex = currentItem.flatMap { items.firstIndex(of: $0) } ?? -1
        notify()
    }
    func togglePlayback() { isPlaying ? pause() : resume() }
    func pause() { player?.pause(); isPlaying = false; resumeAfterInterruption = false; notify() }
    func resume() {
        guard let item = currentItem else { return }
        if error != nil { startPlayback(item: item); return }
        guard player != nil || isLoading else { return }
        AppAudio.resume()
        isPlaying = true; player?.rate = playbackRate; notify()
    }
    func stop() {
        // Only a player that had something gives the session back: `stop()` is also how screens make sure nothing plays.
        let held = player != nil || currentItem != nil || isLoading
        cleanup(); currentItem = nil; isPlaying = false; isLoading = false; error = nil
        currentTime = 0; duration = 0; playlist = []; currentIndex = -1; account = ""
        resumeAfterInterruption = false
        if held { AppAudio.release() }
        notify()
    }
    func reset() { stop(); prepared = [:]; preparedRevision += 1; registryAccount = "" }
    func cycleSpeed() {
        playbackRate = playbackRate == 1 ? 1.5 : playbackRate == 1.5 ? 2 : 1
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    func seek(to seconds: Float) {
        guard let player, seconds.isFinite, totalDuration > 0, !isLoading else { return }
        let target = min(totalDuration, max(0, seconds))
        seekRevision += 1; let revision = seekRevision, token = generation
        seeking = true; currentTime = target; notify()
        player.seek(to: CMTime(seconds: Double(target), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == token, self.seekRevision == revision else { return }
                self.seeking = false; self.notify()
            }
        }
    }
    func skip(_ seconds: Float) { seek(to: currentTime + seconds) }
    func playPrevious() {
        if currentTime > 3 { seek(to: 0) }
        else if canPlayPrevious { currentIndex -= 1; startPlayback(item: playlist[currentIndex]) }
        else { seek(to: 0) }
    }
    func playNext() {
        guard canPlayNext else { return }
        currentIndex += 1; startPlayback(item: playlist[currentIndex])
    }

    static func buildPlaylist(from messages: [any ChatMessageProtocol], chatTitle: String) -> [Item] {
        messages.compactMap { msg in
            guard let type = msg.attachmentType, type == .voice || type == .videoCircle,
                  let string = msg.attachmentUrl, let url = URL(string: string, relativeTo: PairxChatMedia.baseURL) else { return nil }
            return Item(id: "\(type == .videoCircle ? "vc" : "voice")_\(msg.id)", messageId: msg.id, url: url, type: type,
                        duration: msg.duration ?? 0, waveform: msg.waveform ?? [], senderName: msg.chatSenderName ?? chatTitle, chatTitle: chatTitle)
        }
    }

    private func startPlayback(item: Item) {
        VoiceNowPlaying.shared.install()
        cleanup()
        currentItem = item; account = PairxChatMedia.account
        currentTime = 0; duration = 0; error = nil; isPlaying = true; isLoading = true
        let token = generation, expectedAccount = account
        notify()
        fetchAhead(VoiceAhead.next(Self.voices(playlist), after: item.id), of: playlist, as: .nextVoice)
        downloadTask = Task { [weak self] in
            do {
                // Stopped or changed for another before this began: the session just given back is not taken again.
                guard !Task.isCancelled else { return }
                try AppAudio.take(.playback)
                let file: URL
                if item.type == .videoCircle {
                    // A round video plays from the cache its silent preview already filled; that file is not ours to delete.
                    guard let cached = await FetchWant.$current.withValue(.opened, operation: { await VideoCircleLibrary.shared.file(for: item.url) }) else { throw URLError(.cannotDecodeContentData) }
                    guard let self, !Task.isCancelled, self.generation == token, PairxChatMedia.account == expectedAccount else { return }
                    file = cached
                } else {
                    // Kept on the phone once heard (MediaCache): played again, it is not downloaded again. The kept file
                    // is the cache's, not a temporary one to delete.
                    let kept = try await FetchWant.$current.withValue(.opened) { try await MediaCache.shared.file(for: item.url, kind: .voice) }
                    guard let self, !Task.isCancelled, self.generation == token, PairxChatMedia.account == expectedAccount else { return }
                    file = kept
                }
                guard let self else { return }
                let duration = try await AVURLAsset(url: file).load(.duration)
                guard !Task.isCancelled, self.generation == token, PairxChatMedia.account == expectedAccount else { return }
                guard duration.seconds.isFinite, duration.seconds > 0 else { throw URLError(.cannotDecodeContentData) }
                self.duration = Float(duration.seconds)
                self.beginPlayback(url: file, token: token)
            } catch {
                guard let self, !Task.isCancelled, self.generation == token else { return }
                self.failPlayback()
            }
        }
    }

    private func beginPlayback(url: URL, token: UUID) {
        let playerItem = AVPlayerItem(url: url)
        playerItem.audioTimePitchAlgorithm = .timeDomain
        let p = AVPlayer(playerItem: playerItem); player = p
        playerStatus = playerItem.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
            let status = item.status
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                if status == .failed { self.failPlayback() }
                else if status == .readyToPlay { self.isLoading = false; self.notify() }
            }
        }
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self, self.generation == token, !self.seeking, time.seconds.isFinite else { return }
                self.currentTime = Float(time.seconds); self.notify()
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                if self.canPlayNext { self.playNext() } else { self.stop() }
            }
        }
        p.rate = isPlaying ? playbackRate : 0
        notify()
    }

    private func failPlayback() {
        cleanup(); isPlaying = false; isLoading = false
        error = Strings.Voice.loadFailedHint; notify()
    }
    private func cleanup() {
        generation = UUID(); seeking = false
        downloadTask?.cancel(); downloadTask = nil
        playerStatus = nil
        if let observer = timeObserver { player?.removeTimeObserver(observer); timeObserver = nil }
        if let observer = endObserver { NotificationCenter.default.removeObserver(observer); endObserver = nil }
        player?.pause(); player = nil
        if let file = localFile { try? FileManager.default.removeItem(at: file); localFile = nil }
    }
}

/// Pairx: a voice or round video message playing with the screen locked shows its controls there and in Control Center: who sent it, in which chat, play and pause, the previous and next message, the position. The info is
/// sent when something changes, not on every tick of the player; the system moves the time itself at the given rate.
@MainActor final class VoiceNowPlaying {
    static let shared = VoiceNowPlaying()
    private var observer: NSObjectProtocol?
    private var commands: [(MPRemoteCommand, Any)] = []
    /// What was last sent: the item, playing or not, the rate, the duration, and where the time stood then.
    private var sent: (id: String, playing: Bool, rate: Float, duration: Float, time: Float, at: Date)?

    func install() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: AudioPlayerManager.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    private func update() {
        let audio = AudioPlayerManager.shared
        guard let item = audio.currentItem else { return clear() }
        let playing = audio.isPlaying && !audio.isLoading
        let duration = audio.totalDuration, time = audio.currentTime, rate = audio.playbackRate
        if let sent, sent.id == item.id, sent.playing == playing, sent.rate == rate, sent.duration == duration {
            // The same state: only a seek or a stall, where the time left the line the system draws, is sent again.
            let expected = sent.time + (playing ? Float(Date().timeIntervalSince(sent.at)) * rate : 0)
            if abs(expected - time) < 1.5 { return }
        }
        enableCommands()
        let center = MPRemoteCommandCenter.shared()
        center.previousTrackCommand.isEnabled = audio.canPlayPrevious || time > 3
        center.nextTrackCommand.isEnabled = audio.canPlayNext
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: item.type == .videoCircle ? Strings.Composer.videoMessage : Strings.Chat.previewVoice,
            MPMediaItemPropertyArtist: item.senderName,
            MPMediaItemPropertyAlbumTitle: item.chatTitle,
            MPMediaItemPropertyPlaybackDuration: Double(duration),
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(time),
            MPNowPlayingInfoPropertyPlaybackRate: playing ? Double(rate) : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
        ]
        sent = (item.id, playing, rate, duration, time, Date())
    }

    private func clear() {
        guard sent != nil || !commands.isEmpty else { return }
        sent = nil
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        // Nothing left to control: the lock screen and Control Center let go of Pairx.
        for (command, target) in commands { command.removeTarget(target); command.isEnabled = false }
        commands = []
    }

    private func enableCommands() {
        guard commands.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping (MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus) {
            command.isEnabled = true
            commands.append((command, command.addTarget { event in MainActor.assumeIsolated { action(event) } }))
        }
        let audio = AudioPlayerManager.shared
        on(center.playCommand) { _ in audio.resume(); return .success }
        on(center.pauseCommand) { _ in audio.pause(); return .success }
        on(center.togglePlayPauseCommand) { _ in audio.togglePlayback(); return .success }
        on(center.previousTrackCommand) { _ in audio.playPrevious(); return .success }
        on(center.nextTrackCommand) { _ in audio.canPlayNext ? { audio.playNext(); return .success }() : .noSuchContent }
        on(center.changePlaybackPositionCommand) { event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            audio.seek(to: Float(event.positionTime)); return .success
        }
    }
}
