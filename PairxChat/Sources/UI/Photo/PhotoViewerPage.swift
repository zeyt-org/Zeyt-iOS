import UIKit
import AVFoundation
import ImageIO

/// One photo or video of the full-screen viewer.
struct PhotoViewerItem: Equatable {
    let id: String
    let url: URL
    let thumbnail: URL?
    /// A video of the chat (not a round one): it plays in the viewer as it downloads (VideoStream).
    let isVideo: Bool
    /// The video's length in seconds, from the message.
    let duration: Double?
    /// Pixel size from the message; zero until the server reports one.
    let size: CGSize
    let author: String
    let date: Date
    let caption: String
    let mine: Bool
    /// A picture sent as a file and already on the phone (AttachmentStore): read from the disk, not asked of the server.
    let localFile: URL?

    /// A picture sent as a file: it opens alone, from its downloaded copy (DocumentKind.image).
    init(imageFile file: URL, id: String, author: String, date: Date, caption: String, mine: Bool) {
        self.id = id; url = file; localFile = file
        thumbnail = nil; isVideo = false; duration = nil; size = .zero
        self.author = author; self.date = date; self.caption = caption; self.mine = mine
    }

    init?(_ message: PairxMessage, selfID: String, peer: String) {
        let video = message.photo_id == nil && message.media?.kind == "video"
        guard message.photo_id != nil || video, let string = message.attachment_url, let url = URL(string: string), AttachmentURL.canLoad(url) else { return nil }
        id = message.id; self.url = url; localFile = nil
        isVideo = video
        duration = video ? (message.media?.metadata?.duration).map(Double.init) : nil
        thumbnail = message.attachment_thumb_url.flatMap(URL.init(string:)).flatMap { AttachmentURL.canLoad($0) ? $0 : nil }
        // The demo photo reports 1×1; such a size says nothing about the shape.
        let width = (video ? message.media?.metadata?.width : message.photo?.width) ?? 0
        let height = (video ? message.media?.metadata?.height : message.photo?.height) ?? 0
        size = width > 1 && height > 1 ? CGSize(width: width, height: height) : .zero
        mine = message.sender_id == selfID
        // In a group the one who sent it; a personal chat's messages carry no name, the chat is the person's.
        author = message.forward_sender_name ?? (mine ? Strings.Chat.you : message.sender_name ?? peer)
        date = Date(timeIntervalSince1970: message.created_at)
        caption = message.text.isEmpty ? message.forward_text ?? "" : message.text
    }

    /// «сегодня в 14:05», as under the author in Telegram's gallery.
    var dateText: String { Self.dateText(date) }
    /// «Сегодня в 12:30», as the viewers' bottom line says when something was sent.
    static func dateText(_ date: Date) -> String {
        let calendar = Calendar.current, time = date.timeOnly
        if calendar.isDateInToday(date) { return Strings.Photo.todayAt(time) }
        if calendar.isDateInYesterday(date) { return Strings.Photo.yesterdayAt(time) }
        return Strings.Photo.dateAt(Date.formatter(calendar.isDate(date, equalTo: Date(), toGranularity: .year) ? "d MMMM" : "d MMMM yyyy").string(from: date), time)
    }
}

/// A zoomable page: the bubble's thumbnail first, the full photo once it is downloaded. A video's page shows its
/// first frame, plays when it is the page on screen (`activate`) and pauses when it is left, with a play button and a
/// scrubber with the time.
final class PhotoViewerPage: UIView, UIScrollViewDelegate {
    /// Replaced when the message changes without its photo (an edited caption).
    var item: PhotoViewerItem
    let imageView = UIImageView()
    private let scroll = UIScrollView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let retry = UIButton(type: .system)
    private var shape: CGSize
    private var laidOut = CGSize.zero
    private var task: Task<Void, Never>?
    /// The downloaded file, kept for sharing and saving the original.
    private(set) var original: Data?
    private(set) var isFull = false
    var onFailure: (() -> Void)?
    private let wish = FetchWish(.next)
    /// The page looked at, not one made beside it: its photo goes before everything else.
    var isCurrent = false {
        didSet {
            guard isCurrent != oldValue else { return }
            wish.want = isCurrent ? .opened : .next
            if isCurrent, !item.isVideo { load() }
        }
    }
    // A video's player, and the loader it plays through (VideoStream); made when the page is first shown.
    private var player: AVPlayer?
    private var stream: AnyObject?
    private var warming: Task<Void, Never>?
    private let videoView = PlayerLayerView()
    /// The video's own buttons and scrubber: they fade together as the picture is carried away (`controlsShare`).
    private let controls = ControlsView()
    private let playButton = UIButton(type: .system)
    private let scrubber = UISlider()
    private let elapsed = UILabel()
    private let remaining = UILabel()
    private var timeObserver: Any?
    private var observations: [NSKeyValueObservation] = []
    private var endObserver: NSObjectProtocol?
    private var scrubbing = false
    /// Where the finger last put the video in this scrub.
    private var scrubbed: Double?
    /// The seek under way, by its number, and where the finger has gone since: one at a time, or the player starts each anew
    /// and shows none.
    private var seeking: Int?
    private var seeks = 0
    private var nextSeek: Double?
    /// The position the video has reached, and the one a new player begins from after a failure.
    private var reached = 0.0
    private var resume: Double?
    private var controlsHidden = false
    /// Where the viewer's bottom controls begin (the caption included): the scrubber sits just above.
    var controlsBottom: CGFloat = 0 { didSet { if controlsBottom != oldValue { setNeedsLayout() } } }
    /// The video began to play: the viewer hides its controls after a while, as a player does.
    var onPlay: (() -> Void)?
    var isPlaying: Bool { (player?.rate ?? 0) != 0 }

    init(item: PhotoViewerItem, placeholder: UIImage?) {
        self.item = item
        shape = item.size
        super.init(frame: .zero)
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false; scroll.showsHorizontalScrollIndicator = false
        scroll.decelerationRate = .fast
        imageView.contentMode = .scaleAspectFill; imageView.clipsToBounds = true
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        imageView.accessibilityLabel = item.caption.isEmpty ? Strings.Chat.previewPhoto : Strings.Photo.captionPrefix + item.caption
        scroll.addSubview(imageView); addSubview(scroll)
        spinner.color = .white; spinner.hidesWhenStopped = true
        addSubview(spinner)
        // The viewer's other controls are glass circles over the photo; «Повторить» is the same glass.
        var configuration = PairxGlass.control()
        configuration.title = Strings.Common.retry; configuration.image = UIImage(systemName: "arrow.clockwise")
        configuration.imagePadding = 6
        retry.configuration = configuration
        retry.isHidden = true
        retry.addTarget(self, action: #selector(load), for: .touchUpInside)
        addSubview(retry)
        if item.isVideo {
            setUpVideo(placeholder: placeholder)
            return
        }
        let cached = ImageCache.shared.getFromMemory(item.url.absoluteString)
        if let cached { show(cached, full: true) }
        else if let image = placeholder ?? item.thumbnail.flatMap({ ImageCache.shared.getFromMemory($0.absoluteString) }) { show(image, full: false) }
        load()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        task?.cancel(); warming?.cancel()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        player?.pause()
    }

    var isZoomed: Bool { scroll.zoomScale > scroll.minimumZoomScale + 0.01 }

    /// The photo's rectangle in `view`, for the opening and closing flights.
    func photoFrame(in view: UIView) -> CGRect { imageView.convert(imageView.bounds, to: view) }

    override func layoutSubviews() {
        super.layoutSubviews()
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        if item.isVideo { layoutVideoControls() }
        let size = retry.sizeThatFits(bounds.size)
        retry.frame = CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
        guard laidOut != bounds.size else { return }
        laidOut = bounds.size
        fit()
    }

    private func fit() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        scroll.frame = bounds
        scroll.minimumZoomScale = 1; scroll.maximumZoomScale = 1; scroll.zoomScale = 1
        let frame = PhotoViewerGeometry.fitted(shape, in: bounds.size)
        imageView.frame = CGRect(origin: .zero, size: frame.size)
        scroll.contentSize = frame.size
        // A video is not zoomed: a pinch or double tap would only blur its frames.
        scroll.maximumZoomScale = item.isVideo ? 1 : PhotoViewerGeometry.maximumZoom(content: shape, bounds: bounds.size)
        centre()
    }
    private func centre() {
        let content = scroll.contentSize
        scroll.contentInset = UIEdgeInsets(top: max(0, (bounds.height - content.height) / 2), left: max(0, (bounds.width - content.width) / 2), bottom: 0, right: 0)
    }

    private func show(_ image: UIImage, full: Bool) {
        imageView.image = image; isFull = full
        // The message's own size wins; without it the picture tells its shape.
        if item.size == .zero || full, image.size.width > 0, image.size.height > 0, shape != image.size {
            let zoomed = isZoomed
            shape = image.size
            if !zoomed { fit() }
        }
    }

    @objc private func load() {
        // «Повторить» over a video that failed: a new player in place of the old one, from where that one was.
        if item.isVideo { retry.isHidden = true; dropPlayer(); resume = reached > 0 ? reached : nil; activate(); return }
        // Beside the one looked at a photo is not asked for yet: the rules say whether it may come (MediaAutoload).
        guard !isFull, task == nil, isCurrent || item.localFile != nil || BubblePhoto.comes(item.url) else { return }
        retry.isHidden = true; spinner.startAnimating()
        let url = item.url, local = item.localFile, wish = wish
        task = Task { [weak self] in
            let result: (Data, UIImage)? = await {
                if let local { return await Task.detached(priority: .userInitiated) { Self.picture(at: local) }.value }
                guard let (data, _) = try? await FetchWish.$current.withValue(wish, operation: { try await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url)) }),
                      let image = UIImage(data: data) else { return nil }
                return (data, await image.byPreparingForDisplay() ?? image)
            }()
            guard let self, !Task.isCancelled else { return }
            self.task = nil; self.spinner.stopAnimating()
            guard let (data, image) = result else { self.retry.isHidden = false; self.onFailure?(); return }
            self.original = data
            self.show(image, full: true)
        }
    }

    /// A picture file from the disk, no larger than a screen can use zoomed in: a file may hold far more pixels than
    /// a chat photo, and decoding them all would take the memory of the whole app.
    private nonisolated static func picture(at file: URL) -> (Data, UIImage)? {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096, kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return (data, UIImage(cgImage: image))
    }

    /// The original bytes for the share sheet and the photo library; downloads them when the page was shown from memory.
    func originalData() async -> Data? {
        if let original { return original }
        if let local = item.localFile { return try? Data(contentsOf: local) }
        guard let (data, _) = try? await FetchWant.$current.withValue(.opened, operation: { try await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(item.url)) }) else { return nil }
        original = data
        return data
    }

    func toggleZoom(at point: CGPoint) {
        guard isZoomed else {
            let scale = min(scroll.maximumZoomScale, PhotoViewerGeometry.doubleTapZoom(content: shape, bounds: bounds.size))
            scroll.zoom(to: PhotoViewerGeometry.zoomRect(around: convert(point, to: imageView), scale: scale, bounds: bounds.size), animated: true)
            return
        }
        scroll.setZoomScale(scroll.minimumZoomScale, animated: true)
    }
    func resetZoom() { if isZoomed { scroll.setZoomScale(scroll.minimumZoomScale, animated: false) } }

    // MARK: Video

    private func setUpVideo(placeholder: UIImage?) {
        imageView.accessibilityLabel = item.caption.isEmpty ? Strings.Chat.previewVideo : Strings.Chat.previewVideo + ", " + item.caption
        videoView.frame = imageView.bounds
        videoView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        videoView.playerLayer.videoGravity = .resizeAspectFill
        imageView.addSubview(videoView)
        var play = PairxGlass.control()
        play.image = UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .semibold))
        playButton.configuration = play
        playButton.accessibilityLabel = Strings.Video.play
        playButton.addAction(UIAction { [weak self] _ in self?.togglePlay() }, for: .touchUpInside)
        controls.frame = bounds
        controls.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(controls)
        controls.addSubview(playButton)
        scrubber.accessibilityLabel = Strings.Voice.position
        scrubber.minimumTrackTintColor = .white
        scrubber.maximumTrackTintColor = UIColor(white: 1, alpha: 0.3)
        scrubber.setThumbImage(Self.thumb, for: .normal)
        scrubber.addAction(UIAction { [weak self] _ in self?.scrub() }, for: .valueChanged)
        scrubber.addAction(UIAction { [weak self] _ in self?.scrubbing = true; self?.scrubbed = nil }, for: .touchDown)
        scrubber.addAction(UIAction { [weak self] _ in self?.endScrub() }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        for label in [elapsed, remaining] {
            label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            label.textColor = UIColor(white: 1, alpha: 0.85)
            controls.addSubview(label)
        }
        controls.addSubview(scrubber)
        showTime(0, total: item.duration ?? 0)
        // A page made beside the one on screen: its video starts at once when it is paged to.
        warming = VideoStream.warm(item.url)
        if let image = placeholder ?? item.thumbnail.flatMap({ ImageCache.shared.getFromMemory($0.absoluteString) }) { show(image, full: false) }
        else if let thumbnail = item.thumbnail {
            task = Task { [weak self] in
                guard let (data, _) = try? await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(thumbnail)),
                      let image = await UIImage.decodedForDisplay(data) else { return }
                guard let self, !Task.isCancelled else { return }
                self.task = nil
                if self.imageView.image == nil { self.show(image, full: false) }
            }
        }
    }

    private static let thumb: UIImage = {
        UIGraphicsImageRenderer(size: CGSize(width: 14, height: 14)).image { _ in
            UIColor.white.setFill(); UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: 14, height: 14)).fill()
        }
    }()

    private func layoutVideoControls() {
        let side: CGFloat = 64
        playButton.frame = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        // Above the viewer's bottom controls and the caption (PhotoViewerChrome.bottomTop).
        let bottom = controlsBottom > 0 ? controlsBottom : bounds.height - safeAreaInsets.bottom - 54
        let y = bottom - 38
        elapsed.frame = CGRect(x: 16, y: y, width: 48, height: 30)
        remaining.frame = CGRect(x: bounds.width - 64, y: y, width: 48, height: 30)
        remaining.textAlignment = .right
        scrubber.frame = CGRect(x: 68, y: y, width: max(0, bounds.width - 136), height: 30)
    }

    /// The page is on screen: the video plays, from the start once it has ended.
    func activate() {
        guard item.isVideo else { return }
        if player == nil { makePlayer() }
        guard let player else { return }
        release?.cancel(); release = nil
        AudioPlayerManager.shared.stop()
        // Off the main thread: a page paged to mid-swipe must not stop the swipe (AppAudio.takeLater).
        AppAudio.takeLater(.playback, mode: .moviePlayback)
        if let item = player.currentItem, item.duration.isValid, CMTimeCompare(player.currentTime(), item.duration) >= 0 { player.seek(to: .zero) }
        player.playAtOnce()
        onPlay?()
    }

    /// The page was left or the viewer closes: the video pauses where it is.
    func deactivate() {
        guard item.isVideo, let player, player.rate != 0 || release != nil else { return }
        release?.cancel(); release = nil
        player.pause()
        // The page is leaving under the finger or closing: giving the session back would hold the motion up.
        AppAudio.releaseLater()
    }

    /// The viewer's controls were hidden or shown with a tap; the video's own go with them.
    func setControlsHidden(_ hidden: Bool) {
        guard item.isVideo else { return }
        controlsHidden = hidden
        UIView.animate(withDuration: 0.2) { for view in [self.scrubber, self.elapsed, self.remaining] { view.alpha = hidden ? 0 : 1 } }
        updatePlayButton()
    }

    /// How much of the video's controls is seen: they go as the viewer's do under a finger that carries the picture.
    var controlsShare: CGFloat {
        get { controls.alpha }
        set { controls.alpha = newValue }
    }

    /// The video goes on into `flight` with the frame it stopped at, so that the bubble is met by what was seen last and
    /// not by the first frame. Nothing when it has not shown one.
    func handOverVideo(to flight: UIView) {
        guard item.isVideo, videoView.playerLayer.isReadyForDisplay else { return }
        videoView.frame = flight.bounds
        flight.addSubview(videoView)
    }

    private func dropPlayer() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil; endObserver = nil; observations = []
        player?.pause()
        // Handed over to the flight, it keeps its last frame until that is gone.
        if videoView.superview === imageView { videoView.playerLayer.player = nil }
        player = nil; stream = nil
        seeking = nil; nextSeek = nil
    }

    private func makePlayer() {
        let (asset, stream) = VideoStream.asset(for: item.url)
        self.stream = stream
        (stream as? EncryptedVideoLoader)?.onFailure = { [weak self] in DispatchQueue.main.async { self?.checkBroken() } }
        let playerItem = AVPlayerItem(asset: asset)
        // So much ahead and no more: a video opened and left does not cost the mobile network its whole length.
        playerItem.preferredForwardBufferDuration = 15
        let player = AVPlayer(playerItem: playerItem)
        self.player = player
        videoView.playerLayer.player = player
        if let resume { player.seek(to: Self.time(resume), toleranceBefore: .zero, toleranceAfter: .zero) }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            // A new player tells zero until it is where the last one stopped.
            guard let self, !self.scrubbing, self.seeking == nil, self.resume == nil, playerItem.status == .readyToPlay else { return }
            if time.isNumeric { self.reached = time.seconds }
            let total = playerItem.duration.isNumeric ? playerItem.duration.seconds : self.item.duration ?? 0
            self.showTime(time.seconds, total: total)
        }
        observations = [
            player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
                DispatchQueue.main.async {
                    if player.timeControlStatus == .waitingToPlayAtSpecifiedRate { self?.spinner.startAnimating() } else { self?.spinner.stopAnimating() }
                    // The finger took it to where it can play.
                    if player.timeControlStatus == .playing { self?.retry.isHidden = true }
                    self?.updatePlayButton()
                    self?.checkBroken()
                }
            },
            playerItem.observe(\.status, options: [.new]) { [weak self] item, _ in
                if item.status == .readyToPlay {
                    // Asked to play before there was anything to show: the first frames go now, not after seconds of buffering.
                    DispatchQueue.main.async {
                        guard let self, let player = self.player, player.currentItem === item else { return }
                        // On its way to where the last one failed it waits for that place: told to play at once, it says that it
                        // plays while nothing moves, and neither the wait nor a new failure shows.
                        let resuming = self.resume != nil
                        self.arrive(player)
                        if player.rate != 0, !resuming { player.playAtOnce() }
                    }
                }
                guard item.status == .failed else { return }
                DispatchQueue.main.async { self?.showFailure() }
            },
        ]
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main) { [weak self] _ in
            self?.updatePlayButton()
        }
    }

    private func showFailure() {
        spinner.stopAnimating()
        guard retry.isHidden else { return }
        retry.isHidden = false; playButton.isHidden = true
        onFailure?()
    }

    /// The video ran dry and the rest is not coming (EncryptedVideoLoader.failed). What had come before plays to its end first.
    private func checkBroken() {
        guard (stream as? EncryptedVideoLoader)?.failed == true, player?.timeControlStatus == .waitingToPlayAtSpecifiedRate else { return }
        showFailure()
    }

    private func togglePlay() {
        guard let player, player.rate != 0 else { activate(); return }
        player.pause()
        // Giving the session back stops whatever plays through it: «play» pressed right after «pause» was stopped by the
        // pause's own release, still on its way. It waits a moment, and playing again calls it off.
        release?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.release = nil; AppAudio.releaseLater() }
        release = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }
    /// The pause button's giving back of the audio session, while it waits.
    private var release: DispatchWorkItem?

    private func updatePlayButton() {
        let playing = (player?.rate ?? 0) != 0 || player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
        // A big play button while paused; while playing it shows only with the controls, as a pause button.
        playButton.isHidden = !retry.isHidden || (playing && controlsHidden)
        var configuration = playButton.configuration
        configuration?.image = UIImage(systemName: playing ? "pause.fill" : "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 26, weight: .semibold))
        playButton.configuration = configuration
        playButton.accessibilityLabel = playing ? Strings.Video.pause : Strings.Video.play
        playButton.alpha = playing ? 0.85 : 1
    }

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 600) }

    /// The new player can play: it is where the last one failed, or goes there now, should it have missed the first asking.
    private func arrive(_ player: AVPlayer) {
        guard let resume else { return }
        self.resume = nil
        let now = player.currentTime()
        if !now.isNumeric || abs(now.seconds - resume) > 1 { seek(to: resume, exact: true) }
    }

    /// While the finger moves the picture only follows it roughly; VoiceOver's steps have no finger and are exact.
    private func scrub() {
        guard let item = player?.currentItem, item.duration.isNumeric else { return }
        let target = Double(scrubber.value) * item.duration.seconds
        reached = target
        if scrubbing { scrubbed = target }
        showTime(target, total: item.duration.seconds)
        seek(to: target, exact: !scrubbing)
    }

    private func endScrub() {
        scrubbing = false
        guard let target = scrubbed else { return }
        scrubbed = nil
        seek(to: target, exact: true)
    }

    /// A rough seek waits for the one under way, only the last of them; an exact one takes its place at once.
    private func seek(to seconds: Double, exact: Bool) {
        guard let player, player.currentItem?.status == .readyToPlay else { return }
        if !exact, seeking != nil { nextSeek = seconds; return }
        nextSeek = nil
        seeks += 1
        let number = seeks, tolerance: CMTime = exact ? .zero : CMTime(value: 1, timescale: 1)
        seeking = number
        player.seek(to: Self.time(seconds), toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.seeking == number else { return }
                self.seeking = nil
                if let next = self.nextSeek { self.seek(to: next, exact: false) }
            }
        }
    }

    private func showTime(_ seconds: Double, total: Double) {
        func text(_ value: Double) -> String { let s = max(0, Int(value.rounded(.down))); return String(format: "%d:%02d", s / 60, s % 60) }
        elapsed.text = text(seconds)
        remaining.text = "-" + text(max(0, total - seconds))
        if !scrubbing, total > 0 { scrubber.value = Float(min(1, max(0, seconds / total))) }
        scrubber.accessibilityValue = text(seconds) + " / " + text(total)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }
}

/// A view whose layer is the player's, so the video follows the page's frame as it zooms and flies.
final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// Holds controls over a picture; a touch beside them goes to the picture.
private final class ControlsView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}
