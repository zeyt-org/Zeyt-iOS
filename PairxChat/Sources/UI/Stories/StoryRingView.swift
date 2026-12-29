import UIKit

/// The photo of a person with stories: a ring cut into one segment per story (up to 30), the unread
/// ones in the Pairx gradient (green for close friends), the seen ones grey; while my story uploads, a progress arc.
final class StoryRingView: UIView {
    struct Model: Equatable {
        var name: String
        /// The avatar as the chat has it (a data URL from the session bridge).
        var avatar: String?
        /// The person's ID: the same initials colour as in the chat list.
        var seed: Int
        var segments: Int
        var unread: Int
        var closeFriends: Bool
        /// 0…1 while my story uploads; nil otherwise.
        var progress: Double?
        var failed: Bool
        /// A symbol on a grey disc instead of a photo: «Скрытые», as the chat list draws «Архив».
        var symbol: String? = nil
    }

    static let gradient = [UIColor(red: 0.13, green: 0.42, blue: 0.94, alpha: 1).cgColor, UIColor(red: 0.53, green: 0.32, blue: 0.96, alpha: 1).cgColor,
                           UIColor(red: 0.21, green: 0.78, blue: 0.95, alpha: 1).cgColor]
    static let closeGradient = [UIColor(red: 0.18, green: 0.78, blue: 0.40, alpha: 1).cgColor, UIColor(red: 0.53, green: 0.89, blue: 0.27, alpha: 1).cgColor]

    var lineWidth: CGFloat = 2.5
    var seenColor: UIColor = UIColor.systemGray3
    private let avatar = UIAvatarView()
    private let unreadMask = CAShapeLayer()
    private let unreadGradient = CAGradientLayer()
    private let seenLayer = CAShapeLayer()
    private let progressLayer = CAShapeLayer()
    /// The upload's arc shows this gradient, turning as the arc grows (progressLayer is its mask).
    private let progressGradient = CAGradientLayer()
    private let failedBadge = UIImageView(image: UIImage(systemName: "exclamationmark.circle.fill"))
    private let symbolView = UIImageView()
    private var model: Model?

    override init(frame: CGRect) {
        super.init(frame: frame)
        unreadGradient.type = .conic
        unreadGradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        unreadGradient.endPoint = CGPoint(x: 0.5, y: 0)
        unreadGradient.mask = unreadMask
        for shape in [unreadMask, seenLayer, progressLayer] { shape.fillColor = nil; shape.lineCap = .round }
        // The mask shows the gradient where it is drawn: any opaque colour.
        unreadMask.strokeColor = UIColor.black.cgColor
        progressLayer.strokeColor = UIColor.black.cgColor
        progressGradient.type = .conic
        progressGradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        progressGradient.endPoint = CGPoint(x: 0.5, y: 0)
        progressGradient.colors = Self.gradient + [Self.gradient[0]]
        progressGradient.mask = progressLayer
        progressGradient.isHidden = true
        layer.addSublayer(seenLayer)
        layer.addSublayer(unreadGradient)
        layer.addSublayer(progressGradient)
        addSubview(avatar)
        symbolView.backgroundColor = .systemGray
        symbolView.tintColor = .white
        symbolView.contentMode = .center
        symbolView.clipsToBounds = true
        symbolView.isHidden = true
        addSubview(symbolView)
        failedBadge.tintColor = .systemRed
        failedBadge.backgroundColor = .appBackground
        failedBadge.layer.cornerRadius = 9
        failedBadge.clipsToBounds = true
        failedBadge.isHidden = true
        addSubview(failedBadge)
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func apply(_ next: Model) {
        guard next != model else { return }
        let before = model
        model = next
        playChange(from: before, to: next)
        avatar.configure(url: next.avatar, name: next.name, colorSeed: next.seed)
        avatar.isHidden = next.symbol != nil
        symbolView.isHidden = next.symbol == nil
        symbolView.image = next.symbol.flatMap { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)) }
        accessibilityLabel = next.unread > 0 ? Strings.Story.ringUnread(next.name) : next.name
        failedBadge.isHidden = !next.failed
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = min(bounds.width, bounds.height)
        let inset = lineWidth + 2.5
        // The initials are sized when configured: a ring laid out at another size configures its photo again (the
        // small faces of the title would show «…» otherwise).
        if avatar.avatarSize != side - inset * 2 {
            avatar.avatarSize = side - inset * 2
            if let model { avatar.configure(url: model.avatar, name: model.name, colorSeed: model.seed) }
        }
        avatar.frame = CGRect(x: (bounds.width - side) / 2 + inset, y: (bounds.height - side) / 2 + inset, width: side - inset * 2, height: side - inset * 2)
        symbolView.frame = avatar.frame
        symbolView.layer.cornerRadius = avatar.frame.width / 2
        failedBadge.frame = CGRect(x: bounds.maxX - 20, y: bounds.maxY - 20, width: 18, height: 18)
        unreadGradient.frame = bounds
        guard let model else { return }
        unreadGradient.colors = model.closeFriends ? Self.closeGradient : Self.gradient
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let radius = side / 2 - lineWidth / 2
        // No segments, no ring: your own circle before the first story.
        let count = max(0, min(model.segments, 30))
        let gap: CGFloat = count > 1 ? min(0.12, .pi / CGFloat(count) * 0.5) : 0
        let unreadPath = UIBezierPath(), seenPath = UIBezierPath()
        for index in 0..<count {
            let start = -CGFloat.pi / 2 + CGFloat(index) / CGFloat(count) * 2 * .pi + gap / 2
            let end = -CGFloat.pi / 2 + CGFloat(index + 1) / CGFloat(count) * 2 * .pi - gap / 2
            let arc = UIBezierPath(arcCenter: center, radius: radius, startAngle: start, endAngle: end, clockwise: true)
            // The seen ones come first, as the viewer goes from the oldest.
            if index >= count - model.unread { unreadPath.append(arc) } else { seenPath.append(arc) }
        }
        let uploading = model.progress != nil
        unreadMask.path = uploading ? nil : unreadPath.cgPath
        seenLayer.path = uploading ? UIBezierPath(arcCenter: center, radius: radius, startAngle: 0, endAngle: 2 * .pi, clockwise: true).cgPath : seenPath.cgPath
        for shape in [unreadMask, seenLayer, progressLayer] { shape.lineWidth = model.unread > 0 || uploading ? lineWidth : lineWidth * 0.6 }
        seenLayer.strokeColor = seenColor.cgColor
        if let progress = model.progress {
            progressGradient.frame = bounds
            progressLayer.frame = progressGradient.bounds
            progressLayer.path = UIBezierPath(arcCenter: CGPoint(x: progressGradient.bounds.midX, y: progressGradient.bounds.midY), radius: radius,
                                              startAngle: -.pi / 2, endAngle: -.pi / 2 + 2 * .pi, clockwise: true).cgPath
            // The arc grows smoothly to each new share instead of jumping.
            progressLayer.strokeEnd = max(0.04, min(1, progress))
            progressGradient.isHidden = false
            if progressGradient.animation(forKey: "spin") == nil {
                // The arc and its colours turn together, the colours a little faster, so the arc looks to flow.
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.byValue = 2 * Double.pi; spin.duration = 1.6; spin.repeatCount = .infinity
                // Kept when the app goes to the background, or the arc would stand still on return.
                spin.isRemovedOnCompletion = false
                progressGradient.add(spin, forKey: "spin")
            }
        } else {
            progressGradient.isHidden = true
            progressGradient.removeAllAnimations()
        }
    }
}

extension StoryRingView {
    /// A change worth seeing: my story is up (the arc closes, then the segments draw themselves round), or stories were
    /// seen (the colours give way to the grey).
    fileprivate func playChange(from before: Model?, to next: Model) {
        // Only the same person's ring changing: a reused cell showing someone else plays nothing.
        guard let before, before.seed == next.seed, before.name == next.name, before.symbol == next.symbol,
              !UIAccessibility.isReduceMotionEnabled, window != nil else { return }
        if before.progress != nil, next.progress == nil, !next.failed {
            layoutIfNeeded()
            let draw = CABasicAnimation(keyPath: "strokeEnd")
            draw.fromValue = 0; draw.toValue = 1
            draw.duration = 0.6
            draw.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0, 0.2, 1)
            unreadMask.add(draw, forKey: "draw")
            seenLayer.add(draw, forKey: "draw")
            Self.pop(layer)
        } else if next.unread < before.unread, next.segments == before.segments {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.5
            unreadGradient.add(fade, forKey: "seen")
            seenLayer.add(fade, forKey: "seen")
        } else if next.segments > before.segments || (before.unread == 0 && next.unread > 0) {
            Self.pop(layer)
        }
    }

    fileprivate static func pop(_ layer: CALayer) {
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [1, 1.07, 0.98, 1]
        pop.keyTimes = [0, 0.35, 0.7, 1]
        pop.duration = 0.45
        layer.add(pop, forKey: "pop")
    }
}

/// The plain ring around a photo elsewhere (chat list, conversation header, my profile): the
/// gradient while new stories wait (green for close friends), a thinner grey one once all are seen.
final class StoryRingOutline: UIView {
    var ring: StoryRing? {
        didSet {
            guard oldValue != ring else { return }
            isHidden = ring == nil
            pending = (oldValue, ring)
            setNeedsLayout()
        }
    }
    /// The change the next layout plays: stories seen give way to the grey. A ring that comes from none plays nothing:
    /// a reused cell of the chat list gets its ring that way on every scroll.
    private var pending: (from: StoryRing?, to: StoryRing?)?
    var lineWidth: CGFloat = 2 { didSet { setNeedsLayout() } }
    private let gradient = CAGradientLayer()
    private let shape = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        gradient.type = .conic
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        shape.fillColor = nil
        shape.strokeColor = UIColor.black.cgColor
        gradient.mask = shape
        layer.addSublayer(gradient)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let ring else { return }
        let change = pending
        pending = nil
        // The colours as they were, to wipe away clockwise over the grey.
        if let from = change?.from, from.unread, !ring.unread, window != nil, !UIAccessibility.isReduceMotionEnabled, let path = shape.path {
            wipe(colours: gradient.colors, path: path, width: shape.lineWidth)
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        gradient.frame = bounds
        shape.lineWidth = ring.unread ? lineWidth : max(1, lineWidth * 0.65)
        shape.path = UIBezierPath(ovalIn: bounds.insetBy(dx: shape.lineWidth / 2, dy: shape.lineWidth / 2)).cgPath
        gradient.colors = ring.unread ? (ring.closeFriends ? StoryRingView.closeGradient : StoryRingView.gradient)
            : [UIColor.systemGray3.cgColor, UIColor.systemGray3.cgColor]
        CATransaction.commit()
    }

    /// The old colours over the new grey, taken away from the top clockwise.
    private func wipe(colours: [Any]?, path: CGPath, width: CGFloat) {
        let old = CAGradientLayer()
        old.type = .conic
        old.startPoint = gradient.startPoint; old.endPoint = gradient.endPoint
        old.colors = colours
        old.frame = bounds
        let mask = CAShapeLayer()
        mask.path = path
        mask.fillColor = nil
        mask.strokeColor = UIColor.black.cgColor
        mask.lineWidth = width
        mask.lineCap = .round
        mask.frame = old.bounds
        old.mask = mask
        layer.addSublayer(old)
        CATransaction.begin()
        CATransaction.setCompletionBlock { old.removeFromSuperlayer() }
        let wipe = CABasicAnimation(keyPath: "strokeStart")
        wipe.fromValue = 0; wipe.toValue = 1
        wipe.duration = 0.6
        wipe.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
        wipe.fillMode = .forwards
        wipe.isRemovedOnCompletion = false
        mask.add(wipe, forKey: "wipe")
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        setNeedsLayout()
    }
}

extension StoryRingOutline {
    /// The same ring drawn into a picture, for a photo that a view over it cannot follow: the conversation header's
    /// capsule is a glass button that moves and stretches its own picture on a press. From the top clockwise, as the
    /// conic gradient runs, in short arcs (`CGContextDrawConicGradient` is iOS 17 and later).
    static func draw(_ ring: StoryRing, in rect: CGRect, lineWidth: CGFloat = 2, traits: UITraitCollection) {
        let width = ring.unread ? lineWidth : max(1, lineWidth * 0.65)
        let colors = ring.unread ? (ring.closeFriends ? StoryRingView.closeGradient : StoryRingView.gradient).map { UIColor(cgColor: $0) }
            : [UIColor.systemGray3.resolvedColor(with: traits)]
        let box = rect.insetBy(dx: width / 2, dy: width / 2)
        let center = CGPoint(x: box.midX, y: box.midY), steps = 120
        for step in 0..<steps {
            let start = -CGFloat.pi / 2 + 2 * .pi * CGFloat(step) / CGFloat(steps)
            // A little overlap: no hairline seams between the arcs.
            let arc = UIBezierPath(arcCenter: center, radius: box.width / 2, startAngle: start, endAngle: start + 2 * .pi / CGFloat(steps) + 0.01, clockwise: true)
            arc.lineWidth = width
            color(at: (CGFloat(step) + 0.5) / CGFloat(steps), of: colors).setStroke()
            arc.stroke()
        }
    }

    private static func color(at position: CGFloat, of colors: [UIColor]) -> UIColor {
        guard colors.count > 1 else { return colors.first ?? .systemGray3 }
        let scaled = position * CGFloat(colors.count - 1)
        let index = min(Int(scaled), colors.count - 2), fraction = scaled - CGFloat(index)
        var a: (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0), b = a
        colors[index].getRed(&a.0, green: &a.1, blue: &a.2, alpha: &a.3)
        colors[index + 1].getRed(&b.0, green: &b.1, blue: &b.2, alpha: &b.3)
        return UIColor(red: a.0 + (b.0 - a.0) * fraction, green: a.1 + (b.1 - a.1) * fraction, blue: a.2 + (b.2 - a.2) * fraction, alpha: a.3 + (b.3 - a.3) * fraction)
    }
}
