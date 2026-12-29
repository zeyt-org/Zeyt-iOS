// Adapted from Oplexx Views/Chat/ChatJumpToBottomButton.swift; upstream provenance: ../../../Upstream/manifest.json
import UIKit

/// Floating "↓" button shown in the bottom-right of the chat when the
/// user has scrolled up. Uses `UIButton.Configuration.glass()` on iOS 26+
/// — the same native glass API as the composer's "+" and "send" buttons
/// (see `ChatInputToolbar.configurePlusButton`), so it matches the rest
/// of the chat UI exactly.
///
/// A red pill badge is overlaid top-right for unread-since-scrolled-up
/// counts.
final class ChatJumpToBottomButton: UIButton {

    /// Fixed diameter. 44pt matches the composer's `+` capsule.
    static let size: CGFloat = 44

    private let badgeView = UIView()
    private let badgeLabel = UILabel()

    var onTap: (() -> Void)?

    /// Unread incoming count shown on the red badge. 0 hides it.
    var unreadCount: Int = 0 {
        didSet { updateBadge(from: oldValue) }
    }

    /// Pairx: the same button with another symbol serves.
    init(symbol: String = "chevron.down") {
        super.init(frame: .zero)

        if #available(iOS 26.0, *) {
            // Native liquid-glass. No `UIVisualEffectView`, no manual
            // masking — `.glass()` renders the same material iOS uses for
            // the nav-bar buttons and the composer "+".
            var config = UIButton.Configuration.glass()
            config.image = UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
            )
            config.baseForegroundColor = .label
            config.cornerStyle = .capsule
            self.configuration = config
        } else {
            // Pre-iOS 26 fallback: the chat's surface colour, so the light theme does not get a dark slab.
            var config = UIButton.Configuration.filled()
            config.image = UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
            )
            config.baseForegroundColor = .label
            config.baseBackgroundColor = .pairxSurface
            config.cornerStyle = .capsule
            self.configuration = config
        }

        addTarget(self, action: #selector(didTap), for: .touchUpInside)

        // Red unread pill overlaid on the top-right corner.
        // Pairx: accent-coloured unread counter.
        badgeView.backgroundColor = .pairxAccentFill
        badgeView.layer.cornerRadius = 10
        badgeView.isHidden = true
        badgeView.isUserInteractionEnabled = false
        addSubview(badgeView)

        badgeLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        badgeLabel.textColor = .pairxOnAccentFill
        badgeLabel.textAlignment = .center
        badgeView.addSubview(badgeLabel)

        // Start hidden — `setVisible(true)` animates in when the user
        // scrolls up.
        alpha = 0
        transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize {
        CGSize(width: Self.size, height: Self.size)
    }

    /// The button pressed last, and when. Its tap often takes it away (the end is reached, the last mention is read), and
    /// the next tap of a quick row, on the same place, fell through to the message under it or to the other button that
    /// had moved there: for a moment the place is still its own.
    private static weak var pressed: ChatJumpToBottomButton?
    private static var pressedAt: (point: CGPoint, time: CFTimeInterval) = (.zero, 0)

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let last = Self.pressed, let superview, last.superview === superview, CACurrentMediaTime() - Self.pressedAt.time < 0.35 {
            let place = convert(point, to: superview)
            if hypot(place.x - Self.pressedAt.point.x, place.y - Self.pressedAt.point.y) < Self.size / 2 + 4 {
                guard last === self else { return nil }
                if event?.type == .touches { Self.pressedAt.time = CACurrentMediaTime() }
                return self
            }
        }
        return super.hitTest(point, with: event)
    }

    @objc private func didTap() {
        // On its way out: the tap is taken, there is nowhere further to go.
        guard alpha > 0 else { return }
        Self.pressed = self
        Self.pressedAt = (center, CACurrentMediaTime())
        // Subtle tap feedback.
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        // Pairx: the chevron dives the way the chat goes and comes back in from above.
        if !UIAccessibility.isReduceMotionEnabled, let chevron = imageView?.layer {
            let dive = CAKeyframeAnimation(keyPath: "transform.translation.y")
            dive.values = [0, 14, -14, 0]
            dive.keyTimes = [0, 0.4, 0.401, 1]
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [1, 0, 0, 1]
            fade.keyTimes = [0, 0.4, 0.45, 1]
            let group = CAAnimationGroup()
            group.animations = [dive, fade]
            group.duration = 0.42
            group.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.3, 1)
            chevron.add(group, forKey: "dive")
        }
        onTap?()
    }

    /// Pairx: something new came below: the chevron beckons twice.
    private func beckon() {
        guard !UIAccessibility.isReduceMotionEnabled, alpha > 0, let chevron = imageView?.layer else { return }
        let nod = CAKeyframeAnimation(keyPath: "transform.translation.y")
        nod.values = [0, 4.5, 0, 3, 0]
        nod.keyTimes = [0, 0.22, 0.5, 0.72, 1]
        nod.duration = 0.62
        nod.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        chevron.add(nod, forKey: "beckon")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !badgeView.isHidden else { return }
        let text = badgeLabel.text ?? ""
        let textW = (text as NSString).size(withAttributes: [.font: badgeLabel.font!]).width
        let w = max(20, ceil(textW) + 10)
        let h: CGFloat = 20
        // Through bounds and centre: the badge may be springing.
        badgeView.bounds = CGRect(x: 0, y: 0, width: w, height: h)
        badgeView.center = CGPoint(x: bounds.width + 4 - w / 2, y: -4 + h / 2)
        badgeLabel.frame = badgeView.bounds
    }

    private func updateBadge(from old: Int) {
        let moves = !UIAccessibility.isReduceMotionEnabled
        if unreadCount <= 0 {
            guard !badgeView.isHidden else { return }
            guard moves else { badgeView.isHidden = true; return }
            UIView.animate(withDuration: 0.18, delay: 0, options: .curveEaseIn) {
                self.badgeView.transform = CGAffineTransform(scaleX: 0.3, y: 0.3); self.badgeView.alpha = 0
            } completion: { _ in
                if self.unreadCount <= 0 { self.badgeView.isHidden = true }
                self.badgeView.transform = .identity; self.badgeView.alpha = 1
            }
        } else {
            let appearing = badgeView.isHidden
            badgeView.isHidden = false
            badgeLabel.text = unreadCount > 99 ? "99+" : "\(unreadCount)"
            setNeedsLayout()
            guard moves, unreadCount != old else { return }
            if appearing {
                // Pops out of the button's edge.
                badgeView.transform = CGAffineTransform(scaleX: 0.2, y: 0.2)
                UIView.animate(withDuration: 0.5, delay: 0, usingSpringWithDamping: 0.5, initialSpringVelocity: 0.8, options: [.allowUserInteraction]) {
                    self.badgeView.transform = .identity
                }
            } else {
                // The number rolls up to the new one, the pill nudges.
                let roll = CATransition()
                roll.type = .push
                roll.subtype = unreadCount > old ? .fromTop : .fromBottom
                roll.duration = 0.26
                roll.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                badgeLabel.layer.add(roll, forKey: "roll")
                let nudge = CAKeyframeAnimation(keyPath: "transform.scale")
                nudge.values = [1, 1.15, 0.97, 1]
                nudge.keyTimes = [0, 0.35, 0.7, 1]
                nudge.duration = 0.32
                badgeView.layer.add(nudge, forKey: "nudge")
            }
            if unreadCount > old { beckon() }
        }
    }

    /// Fades + spring-scales in/out. Called from `ChatViewController` on
    /// near-bottom transitions.
    func setVisible(_ visible: Bool, animated: Bool = true) {
        if visible && alpha >= 1 { return }
        if !visible && alpha <= 0 { return }

        // Pairx: it rises into place from just below with a spring and sinks back as it goes.
        let hidden = CGAffineTransform(translationX: 0, y: 14).scaledBy(x: 0.6, y: 0.6)
        if visible && animated && alpha <= 0 { transform = hidden }
        let work = {
            self.alpha = visible ? 1 : 0
            self.transform = visible ? .identity : hidden
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: visible ? 0.48 : 0.26,
                delay: 0,
                usingSpringWithDamping: visible ? 0.68 : 1,
                initialSpringVelocity: 0.4,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: work
            )
        } else {
            work()
        }
    }
}
