import UIKit

/// The player of the voice message or round video that is playing, as a bar. A chat puts it under its header among
/// its other bars (`docked`); a screen without such bars gets room for it above its content. It never covers the
/// shell or scanner.
@MainActor final class PairxVoiceOverlay {
    static let barHeight: CGFloat = 48
    private weak var owner: UIViewController?
    private let bar = PairxVoiceBar()
    private var observer: NSObjectProtocol?
    private var account = ""
    private var dark = false
    private var inset: CGFloat = 0
    private var onMessage: ((AudioPlayerManager.Item) -> Void)?
    private weak var expanded: PairxVoicePlayerController?

    /// The bar itself, for an owner that places it (`docked`).
    var view: UIView { bar }
    /// Something of this account is playing: the bar has what to show.
    private(set) var shown = false
    /// The owner lays the bar out and shows or hides it (`onShownChange`); no room is taken above its content.
    var docked = false { didSet { if docked != oldValue { update() } } }
    var onShownChange: (() -> Void)?

    init(owner: UIViewController) {
        self.owner = owner
        owner.view.addSubview(bar); bar.isHidden = true
        bar.onExpand = { [weak self] in self?.expand() }
        observer = NotificationCenter.default.addObserver(forName: AudioPlayerManager.didChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.update() }
        }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func configure(account: String, dark: Bool, onMessage: @escaping (AudioPlayerManager.Item) -> Void) {
        self.account = account; self.dark = dark; self.onMessage = onMessage
        update()
    }
    private func update() {
        guard let owner else { return }
        let player = AudioPlayerManager.shared
        // A round video plays through the same player: scrolled away or left behind in its chat, it is paused,
        // followed and closed from here like a voice message.
        let visible = player.currentItem != nil && player.account == account && !account.isEmpty
        if visible { bar.update(dark: dark) } else { expanded?.dismiss(animated: true) }
        if docked {
            if inset != 0 { owner.additionalSafeAreaInsets.top -= inset; inset = 0; owner.view.setNeedsLayout() }
            if visible != shown { shown = visible; onShownChange?() }
            return
        }
        shown = visible
        bar.isHidden = !visible
        bar.alpha = 1
        let next: CGFloat = visible ? Self.barHeight + 8 : 0
        let moves = next != inset && owner.view.window != nil
        if next != inset {
            owner.additionalSafeAreaInsets.top += next - inset
            inset = next; owner.view.setNeedsLayout()
        }
        // The screen's content slides with the bar, and the bar fades in; they jumped in one frame.
        if moves {
            if visible { bar.alpha = 0 }
            UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                owner.view.layoutIfNeeded()
                self.bar.alpha = 1
            }
        }
    }
    func layout() {
        guard let owner, !docked, !bar.isHidden else { return }
        bar.frame = CGRect(x: 12, y: owner.view.safeAreaInsets.top - inset + 4, width: max(0, owner.view.bounds.width - 24), height: Self.barHeight)
        owner.view.bringSubviewToFront(bar)
    }
    private func expand() {
        // Closed and tapped again at once: it opens as soon as the player has gone.
        owner?.whenFree { [weak self] in self?.expandNow() }
    }
    private func expandNow() {
        guard let owner, AudioPlayerManager.shared.currentItem != nil, AudioPlayerManager.shared.account == account else { return }
        // A round video is something to look at: the bar leads back to it in its chat. A voice message opens
        // seeking and the queue.
        if let item = AudioPlayerManager.shared.currentItem, item.type == .videoCircle, !item.conversationID.isEmpty {
            onMessage?(item)
            return
        }
        let controller = PairxVoicePlayerController(account: account, dark: dark)
        controller.onMessage = { [weak self] item in self?.onMessage?(item) }
        let nav = UINavigationController(rootViewController: controller)
        let palette = PairxChatPalette.resolved(dark: dark)
        nav.overrideUserInterfaceStyle = dark ? .dark : .light
        nav.navigationBar.tintColor = palette.accent
        let appearance = UINavigationBarAppearance()
        appearance.configureWithTransparentBackground()
        appearance.titleTextAttributes = [.foregroundColor: palette.text]
        nav.navigationBar.standardAppearance = appearance
        nav.navigationBar.scrollEdgeAppearance = appearance
        nav.navigationBar.compactAppearance = appearance
        nav.modalPresentationStyle = .pageSheet
        if let sheet = nav.sheetPresentationController { sheet.detents = [.medium(), .large()]; sheet.prefersGrabberVisible = true }
        expanded = controller
        owner.present(nav, animated: true)
    }
}

@MainActor private func voiceButton(_ symbol: String, label: String, action: @escaping () -> Void) -> UIButton {
    let button = UIButton(type: .system)
    button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)), for: .normal)
    button.accessibilityLabel = label
    button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    return button
}

@MainActor private func voiceSpeedMenu() -> UIMenu {
    let player = AudioPlayerManager.shared
    return UIMenu(title: Strings.Voice.speed, children: [Float(0.5), 1, 1.5, 2].map { rate in
        UIAction(title: String(format: "%g×", rate), state: player.playbackRate == rate ? .on : .off) { _ in player.playbackRate = rate }
    })
}

private func voiceTime(_ seconds: Float) -> String {
    let value = seconds.isFinite ? max(0, Int(seconds)) : 0
    return String(format: "%d:%02d", value / 60, value % 60)
}

/// What is playing, in one line of the chat's bars: the pinned bar's glass capsule and height, a round play button
/// like the one in the bubble, who and how far, the speed and a quiet cross.
@MainActor private final class PairxVoiceBar: UIView {
    var onExpand: (() -> Void)?
    private let play = UIButton(type: .custom)
    private let close = UIButton(type: .system)
    /// The capsule itself, the same glass button the pinned bar is: a tap anywhere on it opens what plays.
    private let info = UIButton(configuration: PairxGlass.button())
    private let title = UILabel()
    private let subtitle = UILabel()
    private let speed = UIButton(type: .custom)
    /// How far it has played, as a ring round the play button: a line under the words read as their underline.
    private let ring = CAShapeLayer()
    private var displayedRate: Float?
    private var playing: Bool?

    override init(frame: CGRect) {
        super.init(frame: frame)
        play.layer.cornerRadius = 17
        ring.fillColor = UIColor.clear.cgColor
        ring.lineWidth = 2
        ring.lineCap = .round
        ring.strokeEnd = 0
        play.layer.addSublayer(ring)
        play.addAction(UIAction { _ in AudioPlayerManager.shared.togglePlayback() }, for: .touchUpInside)
        close.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        close.accessibilityLabel = Strings.Voice.closePlayer
        close.addAction(UIAction { _ in AudioPlayerManager.shared.stop() }, for: .touchUpInside)
        info.addAction(UIAction { [weak self] _ in self?.onExpand?() }, for: .touchUpInside)
        info.accessibilityHint = Strings.Voice.openHint
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        subtitle.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        for label in [title, subtitle] { label.isUserInteractionEnabled = false; label.lineBreakMode = .byTruncatingTail }
        speed.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        speed.layer.cornerRadius = 13; speed.layer.cornerCurve = .continuous
        speed.addAction(UIAction { _ in AudioPlayerManager.shared.cycleSpeed() }, for: .touchUpInside)
        speed.accessibilityLabel = Strings.Voice.speed
        speed.showsMenuAsPrimaryAction = false
        for child in [info, title, subtitle, play, speed, close] { addSubview(child) }
    }
    required init?(coder: NSCoder) { fatalError() }
    func update(dark: Bool) {
        let player = AudioPlayerManager.shared, palette = PairxChatPalette.resolved(dark: dark)
        let item = player.currentItem
        let circle = item?.type == .videoCircle
        tintColor = palette.accent
        if playing != player.isPlaying {
            // «Play» turns into «pause» through a short dissolve, as in the bubble.
            if playing != nil, window != nil, !UIAccessibility.isReduceMotionEnabled {
                let fade = CATransition(); fade.type = .fade; fade.duration = 0.18
                play.layer.add(fade, forKey: "mark")
            }
            playing = player.isPlaying
            play.setImage(UIImage(systemName: player.isPlaying ? "pause.fill" : "play.fill",
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)), for: .normal)
        }
        play.tintColor = palette.accent
        play.backgroundColor = palette.accent.withAlphaComponent(0.16)
        play.accessibilityLabel = player.error != nil ? Strings.Voice.retryLoad : player.isPlaying ? Strings.Voice.pause : Strings.Voice.play
        let kind = circle ? Strings.Composer.videoMessage : Strings.Chat.previewVoice
        title.text = item?.senderName.isEmpty == false ? item!.senderName : kind
        title.textColor = palette.text
        let times = "\(voiceTime(player.currentTime)) / \(voiceTime(player.totalDuration))"
        subtitle.text = player.error != nil ? Strings.Voice.loadError : player.isLoading ? Strings.Common.loading
            : circle ? "\(kind) · \(times)" : Strings.Voice.progress(voiceTime(player.currentTime), voiceTime(player.totalDuration))
        subtitle.textColor = palette.muted
        info.accessibilityLabel = [title.text, subtitle.text].compactMap { $0 }.joined(separator: ", ")
        speed.setTitle(player.speedLabel, for: .normal); speed.accessibilityValue = player.speedLabel
        speed.setTitleColor(player.playbackRate == 1 ? palette.muted : palette.accent, for: .normal)
        speed.backgroundColor = (player.playbackRate == 1 ? palette.text : palette.accent).withAlphaComponent(0.1)
        if displayedRate != player.playbackRate { displayedRate = player.playbackRate; speed.menu = voiceSpeedMenu() }
        close.tintColor = palette.muted
        ring.strokeColor = palette.accent.cgColor
        // The ring follows the playback between the player's reports instead of stepping with them.
        CATransaction.begin()
        CATransaction.setAnimationDuration(player.isPlaying ? 0.25 : 0)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
        ring.strokeEnd = CGFloat(max(0, min(1, player.progress)))
        CATransaction.commit()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let height = bounds.height
        play.frame = CGRect(x: 7, y: (height - 34) / 2, width: 34, height: 34)
        close.frame = CGRect(x: bounds.width - 44, y: 0, width: 44, height: height)
        speed.frame = CGRect(x: close.frame.minX - 40, y: (height - 26) / 2, width: 40, height: 26)
        let textX = play.frame.maxX + 10, textWidth = max(0, speed.frame.minX - 10 - textX)
        info.frame = bounds
        title.frame = CGRect(x: textX, y: 7, width: textWidth, height: 18)
        subtitle.frame = CGRect(x: textX, y: 25, width: textWidth, height: 15)
        // From twelve o'clock, clockwise, on the button's own edge.
        ring.frame = play.bounds
        ring.path = UIBezierPath(arcCenter: CGPoint(x: 17, y: 17), radius: 16, startAngle: -.pi / 2, endAngle: 1.5 * .pi, clockwise: true).cgPath
    }
}

@MainActor private final class PairxVoicePlayerController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    var onMessage: ((AudioPlayerManager.Item) -> Void)?
    private let account: String
    private let dark: Bool
    private let name = UILabel()
    private let subtitle = UILabel()
    private let slider = UISlider()
    private let elapsed = UILabel()
    private let remaining = UILabel()
    private let play = voiceButton("play.fill", label: Strings.Voice.play) { AudioPlayerManager.shared.togglePlayback() }
    private let previous = voiceButton("backward.end.fill", label: Strings.Voice.previous) { AudioPlayerManager.shared.playPrevious() }
    private let nextButton = voiceButton("forward.end.fill", label: Strings.Voice.next) { AudioPlayerManager.shared.playNext() }
    private let rewind = voiceButton("gobackward.15", label: Strings.Voice.back15) { AudioPlayerManager.shared.skip(-15) }
    private let forward = voiceButton("goforward.15", label: Strings.Voice.forward15) { AudioPlayerManager.shared.skip(15) }
    private let speed = UIButton(type: .system)
    private let message = UIButton(type: .system)
    private let table = UITableView(frame: .zero, style: .plain)
    private var observer: NSObjectProtocol?
    private var displayedQueue: [AudioPlayerManager.Item] = []
    private var playingID: String?
    private var displayedRate: Float?

    init(account: String, dark: Bool) { self.account = account; self.dark = dark; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    override func viewDidLoad() {
        super.viewDidLoad()
        let palette = PairxChatPalette.resolved(dark: dark)
        overrideUserInterfaceStyle = dark ? .dark : .light
        view.backgroundColor = palette.background; view.tintColor = palette.accent
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: Strings.Chat.collapse, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "xmark"), primaryAction: UIAction { [weak self] _ in
            AudioPlayerManager.shared.stop(); self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem?.accessibilityLabel = Strings.Voice.stopClose
        name.font = .systemFont(ofSize: 22, weight: .semibold); name.textAlignment = .center; name.textColor = palette.text
        name.numberOfLines = 1; name.adjustsFontSizeToFitWidth = true; name.minimumScaleFactor = 0.7
        subtitle.font = .systemFont(ofSize: 13); subtitle.textAlignment = .center; subtitle.textColor = palette.muted; subtitle.numberOfLines = 2
        for label in [elapsed, remaining] { label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); label.textColor = palette.muted }
        remaining.textAlignment = .right
        slider.accessibilityLabel = Strings.Voice.position
        slider.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.previewSeek()
            // VoiceOver adjusts the value without a touch-up event.
            if !self.slider.isTracking { AudioPlayerManager.shared.seek(to: self.slider.value) }
        }, for: .valueChanged)
        slider.addAction(UIAction { [weak self] _ in guard let self else { return }; AudioPlayerManager.shared.seek(to: self.slider.value) }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        speed.showsMenuAsPrimaryAction = true; speed.accessibilityLabel = Strings.Voice.speed
        // The two choices under the controls are quiet capsules, the one thing to press is the round «play».
        var option = UIButton.Configuration.gray()
        option.cornerStyle = .capsule
        option.baseForegroundColor = palette.text
        option.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes; attributes.font = .systemFont(ofSize: 15, weight: .medium); return attributes
        }
        speed.configuration = option
        option.title = Strings.Profile.showInChat
        message.configuration = option
        var main = UIButton.Configuration.filled()
        main.cornerStyle = .capsule
        main.baseBackgroundColor = .pairxAccentFill
        main.baseForegroundColor = .pairxOnAccentFill
        play.configuration = main
        for button in [previous, rewind, forward, nextButton] {
            button.tintColor = palette.text
            button.widthAnchor.constraint(equalToConstant: 52).isActive = true
        }
        play.widthAnchor.constraint(equalToConstant: 64).isActive = true
        play.heightAnchor.constraint(equalToConstant: 64).isActive = true
        message.addAction(UIAction { [weak self] _ in
            guard let self, let item = AudioPlayerManager.shared.currentItem else { return }
            let action = self.onMessage, account = self.account
            self.dismiss(animated: true) { if AudioPlayerManager.shared.account == account { action?(item) } }
        }, for: .touchUpInside)
        let times = UIStackView(arrangedSubviews: [elapsed, remaining]); times.distribution = .fillEqually
        let controls = UIStackView(arrangedSubviews: [previous, rewind, play, forward, nextButton])
        controls.distribution = .equalSpacing; controls.alignment = .center
        controls.heightAnchor.constraint(equalToConstant: 72).isActive = true
        let options = UIStackView(arrangedSubviews: [speed, message]); options.distribution = .fillEqually; options.spacing = 10
        options.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let stack = UIStackView(arrangedSubviews: [name, subtitle, slider, times, controls, options]); stack.axis = .vertical; stack.spacing = 8
        stack.setCustomSpacing(12, after: controls)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        table.backgroundColor = .clear; table.dataSource = self; table.delegate = self
        table.rowHeight = 58; table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            table.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 8), table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor), table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        observer = NotificationCenter.default.addObserver(forName: AudioPlayerManager.didChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.update() }
        }
        update()
    }
    private func previewSeek() {
        elapsed.text = voiceTime(slider.value)
        remaining.text = "−" + voiceTime(AudioPlayerManager.shared.totalDuration - slider.value)
    }
    private func update() {
        let player = AudioPlayerManager.shared
        guard let item = player.currentItem, player.account == account else { dismiss(animated: true); return }
        name.text = item.senderName.isEmpty ? Strings.Chat.previewVoice : item.senderName
        let context = item.senderName == item.chatTitle ? Strings.Voice.contextPrefix + Self.dates.string(from: Date(timeIntervalSince1970: item.createdAt)) : item.chatTitle
        subtitle.text = player.error ?? (player.isLoading ? Strings.Common.loading : context)
        if !slider.isTracking {
            slider.maximumValue = max(1, player.totalDuration); slider.value = player.currentTime
            previewSeek()
        }
        slider.isEnabled = !player.isLoading && player.error == nil
        slider.accessibilityValue = Strings.Voice.positionValue(voiceTime(player.currentTime), voiceTime(player.totalDuration))
        play.configuration?.image = UIImage(systemName: player.isPlaying ? "pause.fill" : "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold))
        // The sheet is named after what plays: a round video is not a voice message.
        title = item.type == .videoCircle ? Strings.Composer.videoMessage : Strings.Voice.title
        play.accessibilityLabel = player.error != nil ? Strings.Voice.retryLoad : player.isPlaying ? Strings.Voice.pause : Strings.Voice.play
        previous.isEnabled = player.canPlayPrevious || player.currentTime > 0
        nextButton.isEnabled = player.canPlayNext
        rewind.isEnabled = slider.isEnabled; forward.isEnabled = slider.isEnabled
        speed.configuration?.title = Strings.Voice.speedValue(player.speedLabel)
        if displayedRate != player.playbackRate { displayedRate = player.playbackRate; speed.menu = voiceSpeedMenu() }
        message.isEnabled = !item.conversationID.isEmpty
        if displayedQueue != player.playlist || playingID != item.id {
            displayedQueue = player.playlist; playingID = item.id; table.reloadData()
        }
    }
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { displayedQueue.count }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "voice") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "voice")
        let item = displayedQueue[indexPath.row], active = item.id == playingID
        let palette = PairxChatPalette.resolved(dark: dark)
        cell.backgroundColor = .clear; cell.textLabel?.textColor = palette.text; cell.detailTextLabel?.textColor = palette.muted
        cell.textLabel?.text = item.senderName.isEmpty ? Strings.Chat.previewVoice : item.senderName
        cell.detailTextLabel?.text = "\(voiceTime(item.duration)) · \(Self.dates.string(from: Date(timeIntervalSince1970: item.createdAt)))"
        cell.imageView?.image = UIImage(systemName: active ? "waveform" : "play.circle"); cell.imageView?.tintColor = palette.accent
        cell.accessibilityTraits = active ? [.button, .selected] : .button
        return cell
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard displayedQueue.indices.contains(indexPath.row) else { return }
        let item = displayedQueue[indexPath.row]
        if AudioPlayerManager.shared.currentItem == item { AudioPlayerManager.shared.togglePlayback() }
        else { AudioPlayerManager.shared.play(item: item) }
    }
    private static let dates: DateFormatter = { let date = DateFormatter(); date.locale = AppLanguage.locale; date.dateFormat = "d MMM, HH:mm"; return date }()
}
