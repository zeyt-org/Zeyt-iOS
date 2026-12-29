import UIKit

/// The day pill over the message list. The list decides the day, the place and the moment;
/// the view fades itself in and, when nobody calls it for a while, out.
final class ChatFloatingDateView: UIView {
    /// Called at the moment the pill begins to fade out by itself.
    var onIdleFade: (() -> Void)?

    private let pill = UIVisualEffectView(effect: ChatFloatingDateView.makeMaterial())
    private let label = UILabel()
    private var textWidth: CGFloat = 0

    /// Where the pill is or is fading to.
    private var isShown = false
    private var idleTimer: Timer?

    private static let idleDelay: TimeInterval = 1.2
    private static let fadeInDuration: TimeInterval = 0.15
    private static let fadeOutDuration: TimeInterval = 0.3

    override init(frame: CGRect) {
        super.init(frame: frame)
        alpha = 0
        isUserInteractionEnabled = false
        // The day line in the list says the same to VoiceOver.
        accessibilityElementsHidden = true

        pill.layer.cornerRadius = 12
        pill.layer.cornerCurve = .continuous
        pill.clipsToBounds = true
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        label.numberOfLines = 1
        pill.contentView.addSubview(label)
        addSubview(pill)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    deinit {
        idleTimer?.invalidate()
    }

    private static func makeMaterial() -> UIVisualEffect {
        if #available(iOS 26.0, *) {
            return UIGlassEffect(style: .regular)
        }
        return UIBlurEffect(style: .systemThinMaterial)
    }

    // MARK: Content

    func setDate(_ date: Date) {
        let text = date.dateSeparator
        // Called on every scroll frame; the day changes rarely.
        guard text != label.text else { return }
        label.text = text
        textWidth = min(label.intrinsicContentSize.width.rounded(.up), 300)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = textWidth + 24
        pill.frame = CGRect(x: (bounds.width - width) / 2, y: 6, width: width, height: 24)
        label.frame = CGRect(x: 12, y: 0, width: textWidth, height: 24)
    }

    // MARK: Showing

    func show(immediately: Bool = false) {
        restartIdleTimer()
        if immediately {
            isShown = true
            setAlphaNow(1)
        } else if !isShown {
            isShown = true
            fade(to: 1, duration: Self.fadeInDuration)
        }
    }

    func hideImmediately() {
        idleTimer?.invalidate()
        idleTimer = nil
        isShown = false
        setAlphaNow(0)
    }

    private func setAlphaNow(_ value: CGFloat) {
        // Only the fade is stopped: the owner may be animating `transform` on the same layer.
        layer.removeAnimation(forKey: "opacity")
        guard alpha != value else { return }
        // The caller may be inside an animation of its own.
        UIView.performWithoutAnimation { self.alpha = value }
    }

    /// Goes on from what is on the screen when the last fade is not over. That one is replaced, not stopped:
    /// glass whose fade is stopped halfway stays invisible, and the name comes back without its capsule.
    private func fade(to value: CGFloat, duration: TimeInterval) {
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
            self.alpha = value
        }
    }

    // MARK: Idle

    private func restartIdleTimer() {
        let deadline = Date(timeIntervalSinceNow: Self.idleDelay)
        // Moving a timer is much cheaper than making one, and this runs on every scroll frame.
        if let idleTimer, idleTimer.isValid {
            idleTimer.fireDate = deadline
            return
        }
        let timer = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.idleDelayPassed() }
        }
        // Common modes: in the default one it would wait for the finger to leave the list.
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    private func idleDelayPassed() {
        idleTimer = nil
        guard isShown else { return }
        isShown = false
        fade(to: 0, duration: Self.fadeOutDuration)
        onIdleFade?()
    }
}
