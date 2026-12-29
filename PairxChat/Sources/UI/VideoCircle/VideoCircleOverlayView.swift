import AVFoundation
import UIKit

/// The floating player Telegram shows when a playing round video is not on screen: a circle with its progress
/// ring that sits in a corner, can be dragged to another one and is thrown off the side to stop the playback.
final class VideoCircleOverlayView: UIView {
    /// Size: 150 pt, 120 pt on the narrowest screens.
    static func side(in bounds: CGSize) -> CGFloat { min(bounds.width, bounds.height) > 320 ? 150 : 120 }
    private static let inset: CGFloat = 4

    var onTap: (() -> Void)?
    /// Thrown off the screen.
    var onDismiss: (() -> Void)?
    private let content = UIView()
    private let playerLayer = AVPlayerLayer()
    private let ring = VideoCircleRing()
    /// The corner it rests in; top right until the user moves it.
    private var right = true, bottom = false
    private var area = CGRect.zero
    private(set) var shown = false
    private var dragging = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.28; layer.shadowRadius = 8; layer.shadowOffset = CGSize(width: 0, height: 2)
        content.clipsToBounds = true
        content.backgroundColor = .black
        addSubview(content)
        playerLayer.videoGravity = .resizeAspectFill
        content.layer.addSublayer(playerLayer)
        content.layer.addSublayer(ring)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        addGestureRecognizer(pan)
        isAccessibilityElement = true
        accessibilityLabel = Strings.Composer.videoMessage
        accessibilityHint = Strings.VideoCircle.hint
        accessibilityTraits = .button
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        content.frame = bounds
        content.layer.cornerRadius = bounds.width / 2
        layer.shadowPath = UIBezierPath(ovalIn: bounds).cgPath
        CATransaction.begin(); CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        ring.fit(bounds.size)
        CATransaction.commit()
    }

    func update(player: AVPlayer?, progress: CGFloat) {
        if playerLayer.player !== player { playerLayer.player = player }
        ring.strokeEnd = progress
    }

    /// `area` is the part of the host the circle may rest in: between the header and the composer.
    func place(in area: CGRect) {
        guard self.area != area else { return }
        self.area = area
        if shown, !dragging { frame = resting() }
    }

    private func resting(hidden: Bool = false) -> CGRect {
        let side = Self.side(in: superview?.bounds.size ?? UIScreen.main.bounds.size), inset = Self.inset
        var x = right ? area.maxX - inset - side : area.minX + inset
        if hidden { x = right ? (superview?.bounds.maxX ?? area.maxX) + inset : -side - inset }
        return CGRect(x: x, y: bottom ? area.maxY - inset - side : area.minY + inset, width: side, height: side)
    }

    /// Slides in from the side it rests at.
    func show() {
        guard !shown else { return }
        shown = true; isHidden = false; alpha = 1
        frame = resting(hidden: true)
        UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.82, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.frame = self.resting()
        }
    }

    func hide(animated: Bool = true) {
        guard shown else { return }
        shown = false
        let finish = { self.isHidden = true; self.playerLayer.player = nil }
        guard animated else { finish(); return }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .curveEaseIn], animations: {
            self.frame = self.resting(hidden: true)
        }, completion: { _ in if !self.shown { finish() } })
    }

    @objc private func tapped() { onTap?() }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool { shown }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard let host = superview else { return }
        switch gesture.state {
        case .began: dragging = true
        case .changed:
            let move = gesture.translation(in: host)
            center = CGPoint(x: center.x + move.x, y: center.y + move.y)
            gesture.setTranslation(.zero, in: host)
        case .ended, .cancelled, .failed:
            dragging = false
            let velocity = gesture.velocity(in: host)
            // A fast flick decides by its direction, a slow release by where the circle is. Off the side closes it.
            let fast = velocity.x * velocity.x + velocity.y * velocity.y >= 500 * 500
            let thrownOut = (fast && abs(velocity.x) > abs(velocity.y) * 1.5 && ((velocity.x > 0 && right) || (velocity.x < 0 && !right)))
                || center.x < area.minX || center.x > area.maxX
            if fast, abs(velocity.x) > 200 { right = velocity.x > 0 } else { right = center.x > area.midX }
            if fast, abs(velocity.y) > 200 { bottom = velocity.y > 0 } else { bottom = center.y > area.midY }
            if thrownOut, gesture.state == .ended {
                right = center.x > area.midX || velocity.x > 0
                shown = false
                UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseOut, animations: { self.frame = self.resting(hidden: true) },
                               completion: { _ in self.isHidden = true; self.playerLayer.player = nil; self.onDismiss?() })
                return
            }
            UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0, options: .allowUserInteraction) { self.frame = self.resting() }
        default: break
        }
    }
}
