import AVFoundation
import UIKit

/// Round video messages of one chat screen: recording, the flight of a sent circle to its bubble and the floating player.
/// The recorder and the camera come from Oplexx; the.
@MainActor final class ChatVideoCircles {
    private enum State { case idle, starting, recording, locked, finishing }
    private unowned let owner: PairxChatController
    private var state = State.idle
    private var scope: (account: String, conversation: String)?
    private lazy var recordingView = VideoMessageRecordingView()
    private let overlay = VideoCircleOverlayView()
    private var playbackObserver: NSObjectProtocol?
    private var dismissedItem: String?
    /// The still circle of a recording on its way to the bubble, and the circles that were in the chat when it left.
    private var flight: UIView?
    private var flightKnown: Set<String> = []
    private var flightTimeout: Task<Void, Never>?
    /// Which press is served, and whether its recording has begun: the camera may take over a second to start, and by then
    /// the button can be let go, the recording cancelled, another one begun.
    private var attempt = 0
    private var began = false
    /// A recording that reached the minute: it stops and waits on its screen for the button to be let go, «Отправить» or
    /// «Отмена», and never goes by itself.
    private var full: (data: Data, thumbnail: UIImage, duration: Float)?
    /// The chat a finished recording goes to, taken as the button was let go: it is sent there even if the chat is left
    /// while its last frames are written. `sender` keeps this screen until then.
    private var prepared: PreparedSend?
    private static var sender: PairxChatController?
    private func takeChat() {
        guard prepared == nil, let taken = owner.recordings?.prepareRecording() else { return }
        prepared = taken
        Self.sender = owner
    }

    init(owner: PairxChatController) {
        self.owner = owner
        overlay.onTap = { AudioPlayerManager.shared.togglePlayback() }
        overlay.onDismiss = { [weak self] in
            self?.dismissedItem = AudioPlayerManager.shared.currentItem?.id
            AudioPlayerManager.shared.stop()
        }
        playbackObserver = NotificationCenter.default.addObserver(forName: AudioPlayerManager.didChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.syncOverlay() }
        }
    }
    deinit { if let playbackObserver { NotificationCenter.default.removeObserver(playbackObserver) } }

    private func current(_ scope: (account: String, conversation: String)) -> Bool {
        owner.snapshot?.account == scope.account && owner.snapshot?.selected?.id == scope.conversation
    }

    // MARK: Recording

    /// The record button is held in its camera mode.
    func begin() {
        // The camera is still writing the end of the one just sent from a chat that was left.
        guard state == .idle, Self.sender == nil, let value = owner.snapshot, value.active, value.videoCircles, let selected = value.selected, !selected.blocked else {
            owner.composer.forceResetRecordingUI(); return
        }
        // The camera's capture session with a microphone would take the audio session from a call (AppAudio).
        if AppAudio.inCall { owner.composer.forceResetRecordingUI(); owner.photoNotice(Strings.Chat.recordInCall, "phone"); return }
        let scope = (account: value.account, conversation: selected.id)
        self.scope = scope; state = .starting
        attempt += 1; began = false; full = nil
        let attempt = attempt
        Task { [weak self] in
            let camera = await Self.access(.video)
            // A system prompt takes the finger off the button; the press that follows it starts over.
            guard let self, self.attempt == attempt, self.state == .starting, self.current(scope) else { return }
            guard camera else { self.fail(Strings.Camera.allowInSettings); return }
            _ = await Self.access(.audio)
            guard self.attempt == attempt, self.state == .starting, self.current(scope) else { return }
            self.start(scope)
        }
    }

    private static func access(_ media: AVMediaType) async -> Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: media)
        default: return false
        }
        #endif
    }

    private func start(_ scope: (account: String, conversation: String)) {
        guard let host = owner.view else { return }
        let recorder = VideoCircleRecorderService.shared
        AudioPlayerManager.shared.stop()
        VideoCirclePreviews.shared.suspended = true
        state = .recording
        recordingView.frame = host.bounds
        recordingView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        recordingView.panelFrame = owner.composer.frame
        recordingView.elapsed = { [weak self] in self?.full.map { TimeInterval($0.duration) } ?? recorder.recordingDuration }
        recordingView.onCancel = { [weak self] in self?.owner.composer.forceResetRecordingUI(); self?.cancel() }
        recordingView.onLockedStop = { [weak self] in self?.owner.composer.forceResetRecordingUI(); self?.finish() }
        recordingView.onFlipCamera = { recorder.flipCamera() }
        host.addSubview(recordingView)
        recordingView.attach(camera: recorder.camera)
        #if targetEnvironment(simulator)
        recorder.simulatorFeed.onFrame = { [weak self] image in self?.recordingView.showSimulated(image) }
        #endif
        recordingView.appear()
        UIApplication.shared.isIdleTimerDisabled = true
        recorder.onLimitReached = nil
        let attempt = attempt
        recorder.startSession { [weak self] in
            // Let go or cancelled while the camera was starting: nothing is recorded.
            guard let self, self.attempt == attempt, self.state == .recording || self.state == .locked else { return }
            self.began = true
            recorder.startRecording { [weak self] result in
                guard let self, self.attempt == attempt else { return }
                self.recorded(result, scope)
            }
        }
    }

    /// The finger went up far enough: the recording continues hands-free.
    func lock() {
        // The system's question about the camera took the finger: the attempt ends, and the next press starts over. Left as it
        // was, the recording began after the answer with no finger on it and no button to stop it by.
        if state == .starting { state = .idle; scope = nil; owner.composer.forceResetRecordingUI(); return }
        guard state == .recording else { return }
        state = .locked
        recordingView.enterLockedMode()
    }

    func drag(_ translation: CGPoint) { if state == .recording { recordingView.apply(dragOffset: translation) } }

    /// The finger was lifted, or send was pressed in the hands-free mode.
    func finish() {
        switch state {
        case .recording, .locked:
            if let full, let scope {
                takeChat()
                state = .finishing; self.full = nil
                recorded(full, scope)
                return
            }
            // Less than a second recorded is not a message, however long the camera took to start: a hint instead of sending.
            let recorder = VideoCircleRecorderService.shared
            if !began || recorder.recordingDuration < MediaLimits.videoCircleMinimumSeconds { cancel(); hint(); return }
            takeChat()
            state = .finishing
            recorder.stopRecording()
        case .starting: state = .idle; scope = nil
        case .idle, .finishing: break
        }
    }

    /// Slid to the left, «Отмена», or the screen went away.
    func cancel() {
        switch state {
        case .idle: return
        case .starting: state = .idle; scope = nil; return
        // Let go already: it is on its way, whoever leaves the chat now.
        case .finishing where prepared != nil: return
        case .recording, .locked, .finishing: break
        }
        state = .idle; scope = nil; full = nil
        let recorder = VideoCircleRecorderService.shared
        recorder.cancelRecording(); recorder.stopSession()
        close { [weak self] in self?.recordingView.disappear(completion: $0) }
    }

    private func hint() {
        guard let host = owner.view else { return }
        PhotoToast.show(Strings.VideoRecord.holdHint, symbol: "video", in: host, above: host.bounds.maxY - owner.composer.frame.minY + 12)
    }

    private func fail(_ message: String) {
        state = .idle; scope = nil
        owner.composer.forceResetRecordingUI()
        owner.status.text = message
    }

    private func close(_ leave: (@escaping () -> Void) -> Void) {
        UIApplication.shared.isIdleTimerDisabled = false
        VideoCirclePreviews.shared.suspended = false
        leave { [weak self] in
            guard let self, self.state == .idle else { return }
            self.recordingView.detach(); self.recordingView.removeFromSuperview()
        }
    }

    private func recorded(_ result: (data: Data, thumbnail: UIImage, duration: Float)?, _ scope: (account: String, conversation: String)) {
        guard state == .finishing else {
            guard state == .recording || state == .locked else { return }
            if let result { full = result; VideoCircleRecorderService.shared.stopSession() }
            // It broke off by itself, or could not begin.
            else { cancel(); fail(Strings.Chat.videoMessageFailed) }
            return
        }
        let taken = prepared, store = owner.recordings
        state = .idle; self.scope = nil; prepared = nil
        defer { Self.sender = nil }
        VideoCircleRecorderService.shared.stopSession()
        let id = ChatIDs.messageKey()
        guard taken != nil || current(scope), let result, Double(result.duration) >= MediaLimits.videoCircleMinimumSeconds, !result.data.isEmpty, result.data.count <= MediaLimits.mediaBytes,
              let file = VideoCircleLibrary.shared.recordingURL(id: id), (try? result.data.write(to: file, options: [.atomic, .completeFileProtection])) != nil else {
            close { [weak self] in self?.recordingView.disappear(completion: $0) }
            if let taken { store?.cancelSend(taken) }
            if current(scope) { hint() }
            return
        }
        var snapshot: UIView?
        close { [weak self] done in snapshot = self?.recordingView.disappearForSending(completion: done) }
        // Nobody looks at this chat any more: nothing flies.
        if current(scope) { fly(snapshot) } else { snapshot?.removeFromSuperview() }
        if let taken, let store {
            if store.sendVideoCircle(result.data, duration: Double(result.duration), mediaID: id, using: taken) == nil { store.cancelSend(taken) }
            return
        }
        owner.emit("videoCircleReady", id: String(result.duration), text: file.absoluteString)
    }

    // MARK: Flight to the bubble

    /// Telegram sends the recorded circle to its place in the chat: the horizontal and the vertical movement run on
    /// curves of their own while the circle shrinks to the size of a bubble.
    private func fly(_ snapshot: UIView?) {
        guard let snapshot, let host = owner.view else { return }
        land(animated: false)
        let side = ChatMessageCell.videoCircleSize
        snapshot.frame = recordingView.convert(snapshot.frame, to: host)
        // Above the fading backdrop, so the circle stays sharp on its way.
        host.addSubview(snapshot)
        flight = snapshot
        flightKnown = Set((owner.snapshot?.messages ?? []).filter { $0.media?.kind == MediaKind.videoCircle.rawValue }.map(\.id))
            .union((owner.snapshot?.pending ?? []).filter { $0.media?.kind == MediaKind.videoCircle.rawValue }.map(\.key))
        // Where the bubble of a new outgoing circle appears: the right edge, right above the composer.
        let target = CGRect(x: host.bounds.width - ChatMessageCell.cellMarginH - side, y: owner.composer.frame.minY - 34 - side, width: side, height: side)
        let from = snapshot.layer.position, to = CGPoint(x: target.midX, y: target.midY), scale = side / max(1, snapshot.bounds.width)
        let duration = 0.36
        func animation(_ key: String, _ fromValue: Any, _ toValue: Any, _ curve: CAMediaTimingFunction) -> CABasicAnimation {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = fromValue; animation.toValue = toValue
            animation.duration = duration; animation.timingFunction = curve
            return animation
        }
        let horizontal = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
        let vertical = CAMediaTimingFunction(controlPoints: 0.1992, 0.0106, 0.2792, 0.9103)
        snapshot.layer.add(animation("position.x", from.x, to.x, horizontal), forKey: "x")
        snapshot.layer.add(animation("position.y", from.y, to.y, vertical), forKey: "y")
        snapshot.layer.add(animation("transform.scale", 1, scale, horizontal), forKey: "scale")
        snapshot.layer.position = to
        snapshot.transform = CGAffineTransform(scaleX: scale, y: scale)
        // The message normally arrives within moments; without a connection it waits in the queue instead.
        flightTimeout?.cancel()
        flightTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if !Task.isCancelled { self?.land(animated: true) }
        }
    }

    /// The real bubble took over, or nothing came: the flown circle fades away.
    private func land(animated: Bool, onto frame: CGRect? = nil) {
        flightTimeout?.cancel(); flightTimeout = nil
        guard let view = flight else { return }
        flight = nil; flightKnown = []
        guard animated else { view.removeFromSuperview(); return }
        UIView.animate(withDuration: 0.2, animations: {
            if let frame { view.center = CGPoint(x: frame.midX, y: frame.midY) }
            view.alpha = 0
        }, completion: { _ in view.removeFromSuperview() })
    }

    // MARK: Following the chat

    /// Every new state of the chat: whether circles can be recorded, the message a flight is waiting for, the floating player.
    func sync(_ value: ChatViewState, changedChat: Bool) {
        owner.composer.videoModeAvailable = value.videoCircles && value.selected?.blocked != true
        if changedChat || !value.active { cancel(); land(animated: false) }
        // The circle lands on its queued bubble, which appears at once; without one, on the sent message.
        let queued = value.pending.first { $0.media?.kind == MediaKind.videoCircle.rawValue && !flightKnown.contains($0.key) }
        let arrived = value.messages.last { $0.media?.kind == MediaKind.videoCircle.rawValue && $0.sender_id == value.selfID && !flightKnown.contains($0.id) }
        if flight != nil, let id = queued?.bubbleID ?? arrived.flatMap({ Int($0.id) }) {
            // Give the list a moment to lay the new cell out and finish its own entrance.
            if let queued { flightKnown.insert(queued.key) }
            if let arrived { flightKnown.insert(arrived.id) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, self.flight != nil, let host = self.owner.view else { return }
                let frame = self.owner.collection.videoCircleFrame(messageId: id).map { host.convert($0, from: nil) }
                self.land(animated: true, onto: frame)
            }
        }
        syncOverlay()
    }

    /// The floating circle is shown while a round video is the playing item and its bubble is not on screen.
    func syncOverlay() {
        guard owner.isViewLoaded, let host = owner.view, host.window != nil, let value = owner.snapshot else { overlay.hide(animated: false); return }
        let player = AudioPlayerManager.shared
        guard state == .idle, let item = player.currentItem, item.type == .videoCircle, player.account == value.account, player.error == nil, item.id != dismissedItem else {
            if player.currentItem == nil { dismissedItem = nil }
            overlay.hide(); return
        }
        let inConversation = value.selected != nil && !owner.collection.view.isHidden
        let onScreen = inConversation && value.selected?.id == item.conversationID && owner.collection.videoCircleFrame(messageId: item.messageId) != nil
        guard !onScreen else { overlay.hide(); return }
        if overlay.superview !== host { host.addSubview(overlay) }
        host.bringSubviewToFront(overlay)
        let top = inConversation ? owner.collection.additionalTopInset : owner.listContentTop()
        let bottom = inConversation ? owner.collection.additionalBottomInset : PairxChatController.tabBarInset
        overlay.place(in: host.bounds.inset(by: UIEdgeInsets(top: top, left: host.safeAreaInsets.left, bottom: bottom, right: host.safeAreaInsets.right)))
        overlay.update(player: player.avPlayer, progress: CGFloat(player.progress))
        overlay.show()
    }
}
