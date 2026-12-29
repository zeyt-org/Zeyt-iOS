import UIKit

/// Who is typing in the open chat: shown at the foot of the messages as Messages does, a bubble of
/// three breathing dots where the next message from the other side will stand, instead of «печатает» in the header.
/// `sender` is whose photo stands beside it in a group (the first who types); nil in a personal chat.
struct ChatTypingIndicator: Equatable {
    var sender: Int?
}

/// The typing bubble: an incoming bubble's shape and colour with its tail, three dots in it, a group's typist's photo
/// beside it as beside their messages.
final class ChatTypingCell: UICollectionViewCell {
    static let reuseId = "typing"
    static let bubbleSize = CGSize(width: 64, height: 38)
    /// Above it the gap of a new run of messages, as a message from another sender would have.
    static let topMargin: CGFloat = 12
    static var cellHeight: CGFloat { topMargin + bubbleSize.height + 8 }

    private let bubble = UIImageView()
    private let dots = (0..<3).map { _ in UIView() }
    private let avatar = UIAvatarView()
    private var appeared = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        // It grows out of its tail's corner (didMoveToWindow), so it stands by that corner.
        bubble.layer.anchorPoint = CGPoint(x: 0, y: 1)
        contentView.addSubview(bubble)
        for dot in dots { dot.layer.cornerRadius = 4.5; bubble.addSubview(dot) }
        avatar.avatarSize = 32
        avatar.isHidden = true
        contentView.addSubview(avatar)
        isAccessibilityElement = true
        accessibilityTraits = .updatesFrequently
    }
    required init?(coder: NSCoder) { fatalError() }

    /// `photo`: a group's typist (their photo, name and colour); nil in a personal chat.
    func configure(photo: (url: String?, name: String?, seed: Int)?, isGroup: Bool, bubbleColor: UIColor, label: String) {
        avatar.isHidden = photo == nil
        if let photo { avatar.configure(url: photo.url, name: photo.name, colorSeed: photo.seed) }
        groupInset = isGroup ? ChatMessageCell.groupAvatarColumn : 0
        bubble.image = ChatMessageCell.shapeImage((ChatMessageCell.bubbleRadius, ChatMessageCell.bubbleRadius, ChatMessageCell.bubbleRadius, ChatMessageCell.bubbleRadius),
                                                  tail: .left, color: bubbleColor.resolvedColor(with: traitCollection))
        // The dots in the colour of an incoming bubble's time: quiet on its fill in both themes.
        for dot in dots { dot.backgroundColor = UIColor.secondaryLabel.resolvedColor(with: traitCollection) }
        accessibilityLabel = label
        setNeedsLayout()
    }
    private var groupInset: CGFloat = 0
    /// Where its tail's corner stands: it comes out of it and draws back into it.
    var tailX: CGFloat { ChatMessageCell.cellMarginH + groupInset }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = Self.bubbleSize
        let body = CGRect(x: ChatMessageCell.cellMarginH + groupInset, y: Self.topMargin, width: size.width, height: size.height)
        // The shape stands out of the body by its tail, as a message's does.
        let shape = ChatMessageCell.shapeFrame(body, tail: .left)
        bubble.bounds = CGRect(origin: .zero, size: shape.size)
        bubble.center = CGPoint(x: shape.minX, y: shape.maxY)
        let inBubble = body.offsetBy(dx: -shape.minX, dy: -shape.minY)
        let side: CGFloat = 9, gap: CGFloat = 4.5
        let start = inBubble.midX - (3 * side + 2 * gap) / 2
        for (k, dot) in dots.enumerated() {
            dot.frame = CGRect(x: start + CGFloat(k) * (side + gap), y: inBubble.midY - side / 2, width: side, height: side)
        }
        avatar.frame = CGRect(x: body.minX - ChatMessageCell.groupAvatarColumn, y: body.maxY - 32, width: 32, height: 32)
        breathe()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { appeared = false; dots.forEach { $0.layer.removeAllAnimations() }; return }
        breathe()
        guard !appeared else { return }
        appeared = true
        // It comes out of its tail, as Messages' bubble does.
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        bubble.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
        bubble.alpha = 0
        UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.7, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            self.bubble.transform = .identity
            self.bubble.alpha = 1
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        appeared = false
    }

    /// The dots darken in turn, over and over, as Messages' do; still with Reduce Motion.
    private func breathe() {
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        for (k, dot) in dots.enumerated() where dot.layer.animation(forKey: "breathe") == nil {
            let pulse = CAKeyframeAnimation(keyPath: "opacity")
            pulse.values = [0.35, 1, 0.35, 0.35]
            pulse.keyTimes = [0, 0.2, 0.45, 1]
            pulse.duration = 1.2
            pulse.repeatCount = .infinity
            pulse.beginTime = CACurrentMediaTime() + Double(k) * 0.18
            pulse.fillMode = .backwards
            dot.layer.add(pulse, forKey: "breathe")
        }
    }
}
