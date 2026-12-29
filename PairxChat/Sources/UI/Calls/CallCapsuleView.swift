import UIKit

/// The minimized call without a picture: a capsule of system glass in a window exactly its size, so the app underneath keeps
/// every other touch. «Имя 1:23», as wide as its words: the time is always whole, the name is cut, or left out where there
/// is no room for it. A tap brings the call back, a drag moves it to another corner (CallCenter).
final class CallCapsuleController: UIViewController {
    var onTap: (() -> Void)?
    /// The capsule let go: its middle and the finger's speed. CallCenter settles it.
    var onDropped: ((CGPoint, CGPoint) -> Void)?
    /// The finger holds it: nothing else moves it meanwhile.
    private(set) var held = false
    /// On its way to its corner; a finger stops it there.
    private var settling: UIViewPropertyAnimator?
    /// From the finger to the capsule's middle, where the finger was last, and its speed, all on the screen.
    private var grip = CGPoint.zero
    private var last = (point: CGPoint.zero, at: CFTimeInterval(0))
    private var speed = CGPoint.zero
    private weak var store: CallStore?
    private let button = UIButton(configuration: .plain())
    private var shown: (symbol: String, name: String, time: String, room: CGFloat, size: UIContentSizeCategory)?

    init(store: CallStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) { config = .glass() } else {
            config = .filled()
            config.baseBackgroundColor = .pairxSurface
            view.layer.shadowColor = UIColor.black.cgColor
            view.layer.shadowOpacity = 0.18
            view.layer.shadowRadius = 8
            view.layer.shadowOffset = CGSize(width: 0, height: 3)
        }
        config.cornerStyle = .capsule
        config.baseForegroundColor = .label
        config.imagePadding = 8
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 14)
        config.titleLineBreakMode = .byClipping
        button.configuration = config
        button.addAction(UIAction { [weak self] _ in self?.onTap?() }, for: .primaryActionTriggered)
        button.frame = view.bounds
        button.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(button)
        view.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragged(_:))))
    }

    /// Writes the call as it is now; the size the capsule wants, at most `room` wide.
    func refresh(room: CGFloat) -> CGSize {
        loadViewIfNeeded()
        guard let store, var config = button.configuration else { return view.bounds.size }
        // A voice room is named, as Discord's bar «🔊 Лобби»: someone in several knows which one.
        let name = store.kind == .party ? Strings.Calls.groupCall : store.isGroup && !store.isVoice ? Strings.Group.videoChat : store.title
        let time = store.phase == .active ? CallText.duration(store.elapsed() ?? 0) : store.status()
        // The room by the speaker symbol, not the 🔊 emoji.
        let symbol = !store.local.micOn ? "mic.slash.fill" : store.isVoice ? "speaker.wave.2.fill" : store.video ? "video.fill" : "phone.fill"
        let size = traitCollection.preferredContentSizeCategory
        if let shown, shown == (symbol, name, time, room, size) { return wanted(room) }
        shown = (symbol, name, time, room, size)

        let base = UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traitCollection).pointSize
        let nameFont = UIFont.systemFont(ofSize: base, weight: .semibold), timeFont = UIFont.monospacedDigitSystemFont(ofSize: base, weight: .regular)
        let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: base * 0.9, weight: .semibold))
        let width = { (text: String, font: UIFont) in ceil((text as NSString).size(withAttributes: [.font: font]).width) }
        let gap = "  "
        // The button's own rounding may want a point or two more than the words measure.
        let around = config.contentInsets.leading + config.contentInsets.trailing + config.imagePadding + ceil(image?.size.width ?? 0) + 4
        let left = room - around - width(gap + time, timeFont)
        var title = AttributedString()
        if let name = CallPlacement.name(name, in: left, measure: { width($0, nameFont) }) {
            title = AttributedString(name)
            title.font = nameFont
            title.append(AttributedString(gap))
        }
        var tail = AttributedString(time)
        tail.font = timeFont
        title.append(tail)
        config.attributedTitle = title
        // Green as a call is; red while the other side does not hear me. Coloured itself: a glass button paints its symbol white.
        config.image = image?.withTintColor(store.local.micOn ? .systemGreen : .systemRed, renderingMode: .alwaysOriginal)
        button.configuration = config
        let label = store.isVoice ? Strings.Calls.voiceRoomBack(store.title) : store.kind == .party ? Strings.Calls.groupCallBack
            : store.isGroup ? Strings.Calls.videoChatBack : Strings.Calls.callBack(store.title, time)
        button.accessibilityLabel = store.local.micOn ? label : label + ", " + Strings.Calls.micOffLower
        return wanted(room)
    }

    private func wanted(_ room: CGFloat) -> CGSize {
        let size = button.intrinsicContentSize
        return CGSize(width: min(ceil(size.width), room), height: max(44, ceil(size.height)))
    }

    /// Into its place at `frame` (the window's); `velocity` — the finger's, let go. The time ticking changes only its width.
    func settle(at frame: CGRect, velocity: CGPoint = .zero, animated: Bool = true) {
        guard let window = view.window else { return }
        if window.bounds.size != frame.size {
            // It grows from the edge it stands at.
            let left = abs(window.frame.minX - frame.minX) < abs(window.frame.maxX - frame.maxX)
            let old = window.frame
            window.frame = CGRect(x: left ? old.minX : old.maxX - frame.width, y: old.maxY - frame.height, width: frame.width, height: frame.height)
        }
        let to = CGPoint(x: frame.midX, y: frame.midY)
        guard window.center != to else { return }
        settling?.stopAnimation(true)
        settling = nil
        guard animated else { window.center = to; return }
        let animator = CallSpring.animator(from: window.center, to: to, velocity: velocity)
        animator.addAnimations { window.center = to }
        settling = animator
        animator.startAnimation()
    }

    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
        guard let window = view.window else { return }
        switch gesture.state {
        case .began:
            held = true
            settling?.stopAnimation(true)
            settling = nil
        case .changed: break
        default: held = false
        }
        // The window moves with the finger, so both the place and the speed are read on the screen, not in the window.
        let finger = window.convert(gesture.location(in: window), to: window.screen.coordinateSpace)
        let now = CACurrentMediaTime()
        if gesture.state == .began {
            grip = CGPoint(x: window.center.x - finger.x, y: window.center.y - finger.y)
            speed = .zero
        } else if gesture.state == .changed {
            let since = max(now - last.at, 0.001)
            speed = CGPoint(x: (finger.x - last.point.x) / since, y: (finger.y - last.point.y) / since)
        } else if now - last.at > 0.1 {
            // Held still before it was let go: not thrown.
            speed = .zero
        }
        last = (finger, now)
        if gesture.state == .began || gesture.state == .changed {
            window.center = CGPoint(x: finger.x + grip.x, y: finger.y + grip.y)
        } else {
            onDropped?(window.center, gesture.state == .ended ? speed : .zero)
        }
    }
}

/// How a minimized call goes to its corner: a spring that takes up the finger's speed.
@MainActor enum CallSpring {
    static func animator(from: CGPoint, to: CGPoint, velocity: CGPoint) -> UIViewPropertyAnimator {
        // With motion reduced it goes there with no swing.
        let damping: CGFloat = UIAccessibility.isReduceMotionEnabled ? 1 : 0.8
        let timing = UISpringTimingParameters(dampingRatio: damping, initialVelocity: CallPlacement.springVelocity(velocity, from: from, to: to))
        return UIViewPropertyAnimator(duration: 0.45, timingParameters: timing)
    }
}
