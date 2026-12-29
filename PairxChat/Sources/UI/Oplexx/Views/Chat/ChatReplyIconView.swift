import UIKit

/// The mark beside a bubble swiped to the left for a reply. As the swipe goes (`progress` 0 → 1) the disc grows in, a
/// ring runs round it and the reply arrow draws itself, its shaft first and its head last; when the swipe counts
/// (`playSuccess`) the disc fills, the arrow kicks towards the bubble and a ring goes out.
final class ChatReplyIconView: UIView {
    private let disc = CAShapeLayer()
    private let track = CAShapeLayer()
    private let ring = CAShapeLayer()
    private let shaft = CAShapeLayer()
    private let head = CAShapeLayer()
    private let content = CALayer()
    private var succeeded = false

    /// The ink of the disc, the ring and the arrow: light on the dark theme, dark on the light one.
    var tintColor_: UIColor = UIColor(white: 1, alpha: 0.7) {
        didSet { applyTint() }
    }

    /// 0…1: how far the swipe is toward the point where it becomes a reply.
    var progress: CGFloat = 0 {
        didSet { applyProgress() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        layer.addSublayer(content)
        for shape in [disc, track, ring, shaft, head] {
            shape.fillColor = UIColor.clear.cgColor
            shape.lineCap = .round
            shape.lineJoin = .round
            content.addSublayer(shape)
        }
        ring.lineWidth = 2
        track.lineWidth = 2
        shaft.lineWidth = 2.4
        head.lineWidth = 2.4
        applyTint()
        applyProgress()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:)") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        content.frame = bounds
        let side = min(bounds.width, bounds.height)
        let box = CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
        for shape in [disc, track, ring, shaft, head] { shape.frame = bounds }
        disc.path = UIBezierPath(ovalIn: box.insetBy(dx: 1, dy: 1)).cgPath
        let circle = UIBezierPath(arcCenter: CGPoint(x: box.midX, y: box.midY), radius: side / 2 - 1, startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
        track.path = circle
        ring.path = circle
        // The reply arrow, in a 32 pt box: the shaft from its tail at the bottom right round to the point, then the head.
        let unit = side / 32, x0 = box.minX, y0 = box.minY
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x0 + x * unit, y: y0 + y * unit) }
        let shaftPath = UIBezierPath()
        shaftPath.move(to: p(22.5, 22.5))
        shaftPath.addCurve(to: p(16, 14.5), controlPoint1: p(22.5, 17.5), controlPoint2: p(20, 14.5))
        shaftPath.addLine(to: p(9.5, 14.5))
        shaft.path = shaftPath.cgPath
        let headPath = UIBezierPath()
        headPath.move(to: p(14, 9.5))
        headPath.addLine(to: p(9, 14.5))
        headPath.addLine(to: p(14, 19.5))
        head.path = headPath.cgPath
        CATransaction.commit()
    }

    private func applyTint() {
        disc.fillColor = tintColor_.withAlphaComponent(succeeded ? 0.3 : 0.12).cgColor
        track.strokeColor = tintColor_.withAlphaComponent(0.12).cgColor
        ring.strokeColor = tintColor_.withAlphaComponent(0.55).cgColor
        shaft.strokeColor = tintColor_.cgColor
        head.strokeColor = tintColor_.cgColor
    }

    private func applyProgress() {
        let p = max(0, min(1, progress))
        // Quick at first and settling at the end, so the mark is readable early in the swipe.
        let eased = 1 - (1 - p) * (1 - p)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        content.transform = CATransform3DMakeScale(0.45 + 0.55 * eased, 0.45 + 0.55 * eased, 1)
        ring.strokeEnd = p
        ring.opacity = succeeded ? 0 : 1
        // The shaft takes the first two thirds of the swipe, the head the last third.
        shaft.strokeEnd = min(1, p / 0.66)
        head.strokeEnd = max(0, min(1, (p - 0.62) / 0.36))
        CATransaction.commit()
    }

    /// The swipe now counts as a reply: the disc fills, the arrow kicks towards the bubble and a ring goes out. The
    /// chat removes the pulse by its key ("success-bounce") when the bubble springs back, so the two never add up.
    func playSuccess() {
        succeeded = true
        applyTint()
        applyProgress()
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
        pulse.values = [1, 1.16, 0.97, 1]
        pulse.keyTimes = [0, 0.35, 0.7, 1]
        pulse.duration = 0.32
        layer.add(pulse, forKey: "success-bounce")
        let kick = CAKeyframeAnimation(keyPath: "transform.translation.x")
        kick.values = [0, -3.5, 0.8, 0]
        kick.keyTimes = [0, 0.35, 0.7, 1]
        kick.duration = 0.3
        for shape in [shaft, head] { shape.add(kick, forKey: "kick") }
        let wave = CAShapeLayer()
        wave.frame = bounds
        wave.path = disc.path
        wave.fillColor = UIColor.clear.cgColor
        wave.strokeColor = tintColor_.withAlphaComponent(0.5).cgColor
        wave.lineWidth = 1.5
        wave.opacity = 0
        layer.insertSublayer(wave, below: content)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 1; grow.toValue = 1.7
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9; fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.duration = 0.42
        group.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.7, 0.3, 1)
        CATransaction.begin()
        CATransaction.setCompletionBlock { wave.removeFromSuperlayer() }
        wave.add(group, forKey: "wave")
        CATransaction.commit()
    }
}
