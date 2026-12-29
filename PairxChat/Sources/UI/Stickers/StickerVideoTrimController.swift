import AVFoundation
import UIKit

/// A video sticker's first step after the choice: which part of the video,
/// at most three seconds. The part plays round above a strip of the video's frames; the window over the strip moves
/// with a finger and its ends drag shorter or longer. Always dark, as the editor is.
final class StickerVideoTrimController: UIViewController {
    var onDone: ((CMTimeRange) -> Void)?
    var onCancel: (() -> Void)?

    private let asset: AVAsset
    private let step: Int
    private let totalSteps: Int
    private var duration: Double = 0
    private var start: Double = 0
    private var length: Double = 0
    private static let longest = StickerVideoComposer.longest
    private static let shortest = 0.5

    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private let playerLayer = AVPlayerLayer()
    private let stage = UIView()
    private let strip = UIView()
    private let frames = UIStackView()
    private let window = UIView()
    private let dimLeft = UIView()
    private let dimRight = UIView()
    private let leftHandle = UIView()
    private let rightHandle = UIView()
    private let lengthLabel = UILabel()
    private let backButton = StickerKit.circle("xmark", label: Strings.Common.close)
    private let stepLabel = UILabel()
    private let titleLabel = UILabel()
    private let hint = UILabel()
    private let nextButton = StickerKit.primary(Strings.Sticker.next, symbol: "chevron.right")
    private var dragging: Drag?
    private var dragOrigin: (start: Double, length: Double) = (0, 0)
    private enum Drag { case body, left, right }

    init(asset: AVAsset, step: Int, totalSteps: Int) {
        self.asset = asset
        self.step = step
        self.totalSteps = totalSteps
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        overrideUserInterfaceStyle = .dark
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
        stage.layer.addSublayer(playerLayer)
        stage.layer.cornerRadius = 28; stage.layer.cornerCurve = .continuous; stage.clipsToBounds = true
        stage.backgroundColor = UIColor(white: 0.08, alpha: 1)
        stage.isAccessibilityElement = true
        stage.accessibilityLabel = Strings.Sticker.videoPart
        view.addSubview(stage)

        frames.axis = .horizontal
        frames.distribution = .fillEqually
        frames.isUserInteractionEnabled = false
        strip.layer.cornerRadius = 10; strip.clipsToBounds = true
        strip.backgroundColor = UIColor(white: 0.12, alpha: 1)
        strip.addSubview(frames)
        for dim in [dimLeft, dimRight] { dim.backgroundColor = UIColor.black.withAlphaComponent(0.6); dim.isUserInteractionEnabled = false; strip.addSubview(dim) }
        view.addSubview(strip)
        window.layer.borderColor = StickerKit.accent.cgColor
        window.layer.borderWidth = 3
        window.layer.cornerRadius = 10; window.layer.cornerCurve = .continuous
        window.isUserInteractionEnabled = false
        view.addSubview(window)
        for handle in [leftHandle, rightHandle] {
            handle.backgroundColor = StickerKit.accent
            handle.layer.cornerRadius = 4
            handle.isUserInteractionEnabled = false
            let grip = UIView(); grip.backgroundColor = .pairxOnAccentFill; grip.layer.cornerRadius = 1; grip.tag = 1
            handle.addSubview(grip)
            view.addSubview(handle)
        }
        strip.isAccessibilityElement = true
        strip.accessibilityTraits = .adjustable
        lengthLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        lengthLabel.textColor = .pairxOnAccentFill
        lengthLabel.textAlignment = .center
        lengthLabel.backgroundColor = StickerKit.accent
        lengthLabel.layer.cornerRadius = 10; lengthLabel.clipsToBounds = true
        view.addSubview(lengthLabel)

        stepLabel.font = .systemFont(ofSize: 12, weight: .medium)
        stepLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        stepLabel.textAlignment = .center
        stepLabel.text = Strings.Sticker.step(step, totalSteps)
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        titleLabel.text = Strings.Sticker.videoPart
        hint.font = .preferredFont(forTextStyle: .subheadline)
        hint.adjustsFontForContentSizeCategory = true
        hint.textColor = UIColor.white.withAlphaComponent(0.7)
        hint.textAlignment = .center
        hint.numberOfLines = 3
        hint.text = Strings.Sticker.videoPartHint
        backButton.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)
        nextButton.addAction(UIAction { [weak self] _ in self?.done() }, for: .touchUpInside)
        nextButton.isEnabled = false
        for v in [stepLabel, titleLabel, backButton, hint, nextButton] as [UIView] { view.addSubview(v) }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)

        Task { await load() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        player.pause()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if looper != nil { player.play() }
    }

    private func load() async {
        let seconds = (try? await asset.load(.duration))?.seconds ?? 0
        guard seconds > 0.1 else { onCancel?(); return }
        duration = seconds
        length = min(Self.longest, seconds)
        // The middle of a long video is likelier to be the moment than its start.
        start = seconds > Self.longest * 2 ? (seconds - length) / 2 : 0
        nextButton.isEnabled = true
        view.setNeedsLayout()
        view.layoutIfNeeded()
        loop()
        await thumbnails()
    }

    private var range: CMTimeRange {
        CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: CMTime(seconds: length, preferredTimescale: 600))
    }

    private func loop() {
        looper?.disableLooping()
        player.removeAllItems()
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: asset), timeRange: range)
        player.isMuted = true
        player.play()
    }

    private func thumbnails() async {
        let count = 8
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        let times = (0..<count).map { CMTime(seconds: duration * (Double($0) + 0.5) / Double(count), preferredTimescale: 600) }
        for time in times {
            let image = await Task.detached(priority: .userInitiated) { (try? generator.copyCGImage(at: time, actualTime: nil)).map { UIImage(cgImage: $0) } }.value
            let view = UIImageView(image: image)
            view.contentMode = .scaleAspectFill
            view.clipsToBounds = true
            frames.addArrangedSubview(view)
        }
    }

    // MARK: Layout

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        let top = max(safe.top, 12) + 4
        let width = view.bounds.width
        let gutter = StickerStyle.gutter
        backButton.frame = CGRect(x: gutter, y: top, width: 44, height: 44)
        stepLabel.frame = CGRect(x: 70, y: top + 3, width: width - 140, height: 16)
        titleLabel.frame = CGRect(x: 70, y: top + 19, width: width - 140, height: 22)
        let bottom = view.bounds.height - max(safe.bottom, 16)
        nextButton.frame = CGRect(x: gutter, y: bottom - StickerStyle.buttonHeight, width: width - gutter * 2, height: StickerStyle.buttonHeight)
        let stripHeight: CGFloat = 56
        strip.frame = CGRect(x: gutter + 12, y: nextButton.frame.minY - 28 - stripHeight, width: width - (gutter + 12) * 2, height: stripHeight)
        frames.frame = strip.bounds
        let hintHeight = min(ceil(hint.sizeThatFits(CGSize(width: width - 48, height: .greatestFiniteMagnitude)).height), hint.font.lineHeight * 3 + 2)
        hint.frame = CGRect(x: 24, y: strip.frame.minY - 44 - hintHeight, width: width - 48, height: hintHeight)
        let available = hint.frame.minY - 12 - (top + 56)
        let side = floor(min(width - gutter * 2, available))
        stage.frame = CGRect(x: (width - side) / 2, y: top + 56 + (available - side) / 2, width: side, height: side)
        playerLayer.frame = stage.bounds
        layoutWindow()
    }

    private func layoutWindow() {
        guard duration > 0 else { window.isHidden = true; leftHandle.isHidden = true; rightHandle.isHidden = true; lengthLabel.isHidden = true; return }
        for v in [window, leftHandle, rightHandle, lengthLabel] { v.isHidden = false }
        let k = strip.bounds.width / CGFloat(duration)
        let x0 = CGFloat(start) * k, x1 = CGFloat(start + length) * k
        dimLeft.frame = CGRect(x: 0, y: 0, width: x0, height: strip.bounds.height)
        dimRight.frame = CGRect(x: x1, y: 0, width: strip.bounds.width - x1, height: strip.bounds.height)
        let frame = CGRect(x: strip.frame.minX + x0, y: strip.frame.minY, width: x1 - x0, height: strip.frame.height)
        window.frame = frame.insetBy(dx: -2, dy: -2)
        for (handle, x) in [(leftHandle, frame.minX - 10), (rightHandle, frame.maxX - 4)] {
            handle.frame = CGRect(x: x, y: frame.minY - 2, width: 14, height: frame.height + 4)
            handle.viewWithTag(1)?.frame = CGRect(x: 6, y: frame.height / 2 - 8, width: 2, height: 20)
        }
        lengthLabel.text = Strings.Sticker.seconds(Self.format(length))
        let labelWidth = max(54, lengthLabel.intrinsicContentSize.width + 16)
        lengthLabel.frame = CGRect(x: min(max(frame.midX - labelWidth / 2, strip.frame.minX), strip.frame.maxX - labelWidth), y: frame.minY - 30, width: labelWidth, height: 22)
        strip.accessibilityLabel = Strings.Sticker.videoPart
        strip.accessibilityValue = Strings.Sticker.seconds(Self.format(length))
    }

    // MARK: Dragging

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard duration > 0 else { return }
        let k = CGFloat(duration) / strip.bounds.width
        switch gesture.state {
        case .began:
            let point = gesture.location(in: view)
            let zone = strip.frame.insetBy(dx: -24, dy: -28)
            guard zone.contains(point) else { dragging = nil; return }
            if abs(point.x - window.frame.minX) < 26 { dragging = .left }
            else if abs(point.x - window.frame.maxX) < 26 { dragging = .right }
            else if window.frame.insetBy(dx: 0, dy: -28).contains(point) { dragging = .body }
            else {
                // A tap-drag outside the window moves it there.
                dragging = .body
                start = min(max(0, Double((point.x - strip.frame.minX) * k) - length / 2), duration - length)
            }
            dragOrigin = (start, length)
            player.pause()
        case .changed:
            guard let dragging else { return }
            let delta = Double(gesture.translation(in: view).x * k)
            switch dragging {
            case .body:
                start = min(max(0, dragOrigin.start + delta), duration - length)
            case .left:
                let end = dragOrigin.start + dragOrigin.length
                start = min(max(0, end - Self.longest, dragOrigin.start + delta), end - Self.shortest)
                length = end - start
            case .right:
                length = min(max(Self.shortest, dragOrigin.length + delta), Self.longest, duration - dragOrigin.start)
            }
            player.seek(to: CMTime(seconds: dragging == .right ? start + length : start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            layoutWindow()
        default:
            guard dragging != nil else { return }
            dragging = nil
            UISelectionFeedbackGenerator().selectionChanged()
            loop()
        }
    }

    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        // The app's language, not the phone's region: «2,4 с» in Russian.
        formatter.locale = AppLanguage.locale
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        return formatter
    }()
    private static func format(_ seconds: Double) -> String { formatter.string(from: NSNumber(value: seconds)) ?? String(format: "%.1f", seconds) }

    private func done() {
        player.pause()
        onDone?(range)
    }
}
