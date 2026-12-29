import Lottie
import UIKit

/// The transcription mark's motion (assets/branding/lottie/source/composer.py, `transcribe`), drawn frame by frame
/// into template images for every button to share: frames 0…`open` open the text, `open`…`end` fold it away; 0,
/// `open` and `end` are the owner's mark at rest. Never on screen itself, as the composer's «+» renderer.
@MainActor enum TranscribeMark {
    static let open: AnimationFrameTime = 50
    static let end: AnimationFrameTime = 94
    /// The canvas with its tenth of room on each side for the motion; the mark itself is 20 pt.
    static let side: CGFloat = 24

    private static let renderer: LottieAnimationView? = {
        let path = Bundle.main.resourceURL?.appendingPathComponent("PairxBrand/pairx-transcribe.json").path ?? ""
        guard let animation = LottieAnimation.filepath(path) else { return nil }
        let view = LottieAnimationView(animation: animation, configuration: LottieConfiguration(renderingEngine: .mainThread))
        view.frame = CGRect(x: 0, y: 0, width: side, height: side)
        view.contentMode = .scaleAspectFit
        return view
    }()
    static var framerate: Double { renderer?.animation?.framerate ?? 60 }
    /// By half frame (120 a second, for ProMotion).
    private static var frames: [Int: UIImage] = [:]
    private static var warming = false

    static func image(_ frame: AnimationFrameTime) -> UIImage? {
        let key = Int((frame * 2).rounded())
        if let image = frames[key] { return image }
        guard let renderer else { return nil }
        renderer.currentFrame = AnimationFrameTime(key) / 2
        renderer.forceDisplayUpdate()
        renderer.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(size: renderer.bounds.size).image { renderer.layer.render(in: $0.cgContext) }
            .withRenderingMode(.alwaysTemplate)
        frames[key] = image
        return image
    }
    /// The mark at rest: from the file, or the same mark drawn from its SVG where the file is missing.
    static var still: UIImage { image(0) ?? PairxGlyph.transcribe.image(side: 20) }

    /// Draws every frame ahead of the first press, a few per turn of the run loop, so no tick of a motion draws one.
    static func prewarm(from key: Int = 0) {
        if key == 0 {
            guard !warming else { return }
            warming = true
        }
        guard renderer != nil, key <= Int(2 * end) else { return }
        for k in key..<min(key + 6, Int(2 * end) + 1) { _ = image(AnimationFrameTime(k) / 2) }
        DispatchQueue.main.async { prewarm(from: key + 6) }
    }
}

/// The button in a voice message's bubble that shows its text: the owner's mark, four bars of a voice
/// and a spark. Quiet while the text is not shown; in the accent, with a ring turning round the button, while the
/// device listens, and in the accent while the text is shown, when a tap folds the text away. Pressed, the mark
/// plays its opening or its closing (`TranscribeMark`).
final class ChatTranscribeButton: UIControl {
    enum Phase: Equatable { case idle, running, expanded }

    var phase: Phase = .idle { didSet { if phase != oldValue { apply() } } }
    /// The ink of the icon and the ring while the text is asked for or shown (the owner's «active» state); the plate
    /// under them is the same colour, faint.
    var ink: UIColor = .pairxAccent { didSet { apply() } }
    /// The ink before that (the «inactive» state): the bubble's own quiet colour.
    var resting: UIColor = .secondaryLabel { didSet { apply() } }

    private let icon = UIImageView()
    private let ring = CAShapeLayer()

    /// Whether each message's text was asked for when its button was last drawn. A row is drawn anew when its
    /// text comes or goes, in another cell as often as not, so the button cannot remember this itself: the change
    /// it plays is the one between what the message showed and what it shows now.
    private static var asked: [Int: Bool] = [:]
    private var pending: (from: AnimationFrameTime, to: AnimationFrameTime)?
    private var run: (frame: AnimationFrameTime, to: AnimationFrameTime, last: CFTimeInterval)?
    private var link: CADisplayLink?

    /// Sets the state for `message`; a press that has just opened or folded its text plays the mark's motion.
    func setPhase(_ phase: Phase, message: Int) {
        let active = phase != .idle
        let was = Self.asked[message]
        Self.asked[message] = active
        stop()
        pending = nil
        self.phase = phase
        apply()
        guard let was, was != active, !UIAccessibility.isReduceMotionEnabled else { return }
        pending = active ? (0, TranscribeMark.open) : (TranscribeMark.open, TranscribeMark.end)
        if window != nil { playPending() }
    }

    private func playPending() {
        guard let motion = pending, TranscribeMark.image(motion.from) != nil else { pending = nil; return }
        pending = nil
        run = (motion.from, motion.to, CACurrentMediaTime())
        let link = CADisplayLink(target: Ticker(self), selector: #selector(Ticker.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
        icon.image = TranscribeMark.image(motion.from)
    }
    private func stop() {
        link?.invalidate(); link = nil; run = nil
    }
    fileprivate func tick() {
        guard let run else { stop(); return }
        // A held main thread does not throw the mark to its end: at most a 30th of a second per tick.
        let now = CACurrentMediaTime()
        let frame = min(run.to, run.frame + AnimationFrameTime(min(now - run.last, 1.0 / 30) * TranscribeMark.framerate))
        self.run = (frame, run.to, now)
        icon.image = TranscribeMark.image(frame)
        if frame >= run.to { stop(); icon.image = TranscribeMark.still }
    }
    /// The display link holds its target strongly; this keeps it from holding the button.
    private final class Ticker: NSObject {
        weak var button: ChatTranscribeButton?
        init(_ button: ChatTranscribeButton) { self.button = button; super.init() }
        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated { if let button { button.tick() } else { link.invalidate() } }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        icon.contentMode = .center
        icon.isUserInteractionEnabled = false
        addSubview(icon)
        ring.fillColor = UIColor.clear.cgColor
        ring.lineWidth = 2
        ring.lineCap = .round
        layer.addSublayer(ring)
        isAccessibilityElement = true
        accessibilityTraits = .button
        TranscribeMark.prewarm()
        apply()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = 8
        icon.frame = bounds
        ring.frame = bounds
        let inset: CGFloat = 3
        guard bounds.width > inset * 4, bounds.height > inset * 4 else { return }
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let radius: CGFloat = 6
        ring.path = UIBezierPath(roundedRect: rect, cornerRadius: radius).cgPath
        // A quarter of the outline runs round it (`spin`).
        let length = 2 * (rect.width + rect.height) - 8 * radius + 2 * .pi * radius
        if length != outline {
            outline = length
            ring.lineDashPattern = [NSNumber(value: Double(length / 4)), NSNumber(value: Double(length * 3 / 4))]
            ring.removeAnimation(forKey: "spin")
            spin(phase == .running && window != nil)
        }
    }
    private var outline: CGFloat = 0

    override func didMoveToWindow() {
        super.didMoveToWindow()
        spin(phase == .running && window != nil)
        if window == nil {
            stop()
            icon.image = TranscribeMark.still
        } else if pending != nil {
            playPending()
        }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        apply()
    }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }

    private func apply() {
        let active = self.ink.resolvedColor(with: traitCollection)
        let ink = phase == .idle ? resting.resolvedColor(with: traitCollection) : active
        backgroundColor = ink.withAlphaComponent(0.15)
        if run == nil { icon.image = TranscribeMark.still }
        icon.tintColor = ink
        ring.strokeColor = active.cgColor
        ring.isHidden = phase != .running
        accessibilityLabel = phase == .expanded ? Strings.Bubble.hideTranscript : phase == .running ? Strings.Transcript.running : Strings.Bubble.transcribe
        spin(phase == .running && window != nil)
    }

    private func spin(_ on: Bool) {
        guard on else { ring.removeAnimation(forKey: "spin"); return }
        guard ring.animation(forKey: "spin") == nil, outline > 0 else { return }
        let run = CABasicAnimation(keyPath: "lineDashPhase")
        run.fromValue = 0; run.toValue = -outline
        run.duration = 1.1; run.repeatCount = .infinity
        ring.add(run, forKey: "spin")
    }
}

/// The text the device heard, under a voice message's waveform. While it listens, the text
/// grows under a light that passes over it; before the first words, two grey lines stand in its place.
final class ChatTranscriptView: UIView {
    static var font: UIFont { ChatMessageCell.textFont }
    static var nothing: String { Strings.Transcript.nothing }
    private static let placeholderWidth: CGFloat = 180
    private static let placeholderLine: CGFloat = 10
    private static let placeholderGap: CGFloat = 8

    private let label = UILabel()
    private let lines = [CALayer(), CALayer()]
    private let light = CAGradientLayer()
    private var transcript: Transcript?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        // Whole words, as `size(for:width:)` measures them: no hyphens.
        label.lineBreakStrategy = []
        addSubview(label)
        for line in lines { line.cornerRadius = Self.placeholderLine / 2; layer.addSublayer(line) }
        light.startPoint = CGPoint(x: 0, y: 0.5)
        light.endPoint = CGPoint(x: 1, y: 0.5)
        light.colors = [UIColor.black.cgColor, UIColor.black.withAlphaComponent(0.35).cgColor, UIColor.black.cgColor]
        light.locations = [0, 0.15, 0.3]
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The room the text takes at most `width` wide: its own size, the stand-in lines while nothing is heard yet.
    static func size(for transcript: Transcript, width: CGFloat) -> CGSize {
        if transcript.running && transcript.text.isEmpty {
            return CGSize(width: min(width, placeholderWidth), height: placeholderLine * 2 + placeholderGap + 4)
        }
        let text = transcript.text.isEmpty ? nothing : transcript.text
        let rect = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                   attributes: [.font: font], context: nil)
        return CGSize(width: min(width, ceil(rect.width)), height: ceil(rect.height))
    }

    func show(_ transcript: Transcript, color: UIColor) {
        self.transcript = transcript
        let waiting = transcript.running && transcript.text.isEmpty
        label.isHidden = waiting
        label.font = Self.font
        label.text = transcript.text.isEmpty ? Self.nothing : transcript.text
        label.textColor = transcript.text.isEmpty ? color.withAlphaComponent(0.55) : color
        for line in lines { line.isHidden = !waiting; line.backgroundColor = color.withAlphaComponent(0.15).cgColor }
        setNeedsLayout()
        shine(transcript.running && window != nil)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
        let width = min(bounds.width, Self.placeholderWidth)
        lines[0].frame = CGRect(x: 0, y: 2, width: width, height: Self.placeholderLine)
        lines[1].frame = CGRect(x: 0, y: 2 + Self.placeholderLine + Self.placeholderGap, width: width * 0.6, height: Self.placeholderLine)
        light.frame = bounds
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        shine(transcript?.running == true && window != nil)
    }

    /// The light that passes over the text while it grows: a band of the view seen through a moving mask.
    private func shine(_ on: Bool) {
        guard on else { layer.mask = nil; light.removeAllAnimations(); return }
        layer.mask = light
        guard light.animation(forKey: "shine") == nil else { return }
        let move = CABasicAnimation(keyPath: "locations")
        move.fromValue = [-0.3, -0.15, 0]
        move.toValue = [1, 1.15, 1.3]
        move.duration = 1.4
        move.repeatCount = .infinity
        light.add(move, forKey: "shine")
    }
}
