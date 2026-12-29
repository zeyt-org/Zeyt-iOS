import UIKit

/// The round mark of a message while messages are being selected: an empty ring, or an accent disc
/// with a check when the message is selected. Message bubbles draw their own; this one stands beside the cells that
/// draw a card (polls, apps, stories).
final class ChatSelectionMark: UIView {
    /// The bubbles' mark (ChatMessageCell.selectionCircle): one column of equal circles down the chat.
    static let size: CGFloat = 28
    static let leading: CGFloat = 10
    private let check = UIImageView(image: UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)))

    var isSelected = false { didSet { apply() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.borderWidth = 2
        check.tintColor = .pairxOnAccentFill
        check.contentMode = .center
        addSubview(check)
        apply()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.width / 2
        check.frame = bounds
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        apply()
    }

    private func apply() {
        backgroundColor = isSelected ? .pairxAccent : .clear
        layer.borderColor = (isSelected ? UIColor.pairxAccent : UIColor.pairxMuted).resolvedColor(with: traitCollection).cgColor
        check.isHidden = !isSelected
    }
}

extension UICollectionViewCell {
    private static let markTag = 0x5E1EC7

    /// Puts a card cell (a poll, an app, a story) into selection mode: its own controls rest so that a tap selects,
    /// a mark stands at the leading edge, and an incoming card moves aside for it.
    func applySelection(active: Bool, selected: Bool, incoming: Bool, shift: CGFloat) {
        contentView.isUserInteractionEnabled = !active
        shiftContent(active && incoming ? shift : 0)
        var mark = viewWithTag(Self.markTag) as? ChatSelectionMark
        if active, mark == nil {
            let made = ChatSelectionMark(frame: .zero)
            made.tag = Self.markTag
            addSubview(made)
            mark = made
        }
        mark?.isHidden = !active
        mark?.isSelected = selected
        let side = ChatSelectionMark.size
        mark?.frame = CGRect(x: ChatSelectionMark.leading, y: (bounds.height - side) / 2, width: side, height: side)
    }

    /// Moves what the cell draws to the right. By the origin of the content's bounds and not by a transform: the cell sets
    /// `contentView.frame` again on its layout, which under a transform puts the content back where it stood, so a
    /// sticker stayed under its mark.
    func shiftContent(_ shift: CGFloat) {
        guard contentView.bounds.origin.x != -shift else { return }
        contentView.bounds.origin.x = -shift
    }

    /// Selection has just been switched on or off and the card is already drawn for it (`applySelection`): the card
    /// and its mark go to their places with the list's motion, as a bubble's do (`ChatMessageCell.slideForSelection`).
    /// The mark slides in from the edge as it appears and leaves the same way.
    func slideCardSelection(entering: Bool, incoming: Bool, shift: CGFloat) {
        if incoming { ChatListMotion.glide(contentView, from: CGPoint(x: entering ? -shift : shift, y: 0)) }
        if entering {
            guard let mark = viewWithTag(Self.markTag), !mark.isHidden else { return }
            ChatListMotion.glide(mark, from: CGPoint(x: -shift, y: 0))
            ChatListMotion.appear(mark)
            return
        }
        // Leaving: the mark is shown once more, already off the edge, and comes from where it stood as it fades.
        let mark = (viewWithTag(Self.markTag) as? ChatSelectionMark) ?? {
            let made = ChatSelectionMark(frame: .zero)
            made.tag = Self.markTag
            addSubview(made)
            return made
        }()
        let side = ChatSelectionMark.size
        mark.isSelected = false
        mark.frame = CGRect(x: ChatSelectionMark.leading - shift, y: (bounds.height - side) / 2, width: side, height: side)
        mark.isHidden = false
        mark.alpha = 1
        ChatListMotion.glide(mark, from: CGPoint(x: shift, y: 0))
        UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseIn]) { mark.alpha = 0 } completion: { [weak self] _ in
            mark.alpha = 1
            // Still out of selection (its interaction is back): the mark goes; switched on again meanwhile, it stays.
            if self?.contentView.isUserInteractionEnabled != false { mark.isHidden = true }
        }
    }
}

/// Two fingers drawn up or down the chat select the messages they pass:
/// it begins once the fingers have moved 5 pt up or down and stay within 200 pt of each other.
final class ChatSelectionPanGesture: UIPanGestureRecognizer {
    private var start: CGPoint?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        minimumNumberOfTouches = 2
        maximumNumberOfTouches = 2
    }

    override func reset() {
        super.reset()
        start = nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        if start == nil, let touch = touches.first { start = touch.location(in: view) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        let all = event.touches(for: self) ?? touches
        if state == .possible, let start, all.count == 2 {
            let points = all.map { $0.location(in: view) }
            if hypot(points[0].x - points[1].x, points[0].y - points[1].y) > 200 { state = .failed; return }
            guard abs(points[0].y - start.y) >= 5 else { return }
        }
        super.touchesMoved(touches, with: event)
    }
}

/// The bar that takes the composer's place while messages are selected: delete, copy and forward.
final class ChatSelectionBar: UIView {
    var onDelete: (() -> Void)?
    var onCopy: (() -> Void)?
    var onForward: (() -> Void)?

    private let delete = ChatSelectionBar.button("trash", label: Strings.Common.delete, tint: .systemRed)
    private let copy = ChatSelectionBar.button("doc.on.doc", label: Strings.Chat.copy)
    private let forward = ChatSelectionBar.button("arrowshape.turn.up.right", label: Strings.Chat.forward)

    override init(frame: CGRect) {
        super.init(frame: frame)
        for (button, action) in [(delete, #selector(deleteTapped)), (copy, #selector(copyTapped)), (forward, #selector(forwardTapped))] {
            button.addTarget(self, action: action, for: .touchUpInside)
            addSubview(button)
        }
        setCount(0, canForward: true)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Nothing selected leaves the actions resting; a selection with an open poll is not forwarded.
    func setCount(_ count: Int, canForward: Bool) {
        delete.isEnabled = count > 0
        copy.isEnabled = count > 0
        forward.isEnabled = count > 0 && canForward
        // A symbol drawn as is does not fade with its button.
        delete.imageView?.alpha = delete.isEnabled ? 1 : 0.4
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side: CGFloat = 44, inset: CGFloat = 12
        let y = (min(bounds.height, 60) - side) / 2
        delete.frame = CGRect(x: inset, y: y, width: side, height: side)
        copy.frame = CGRect(x: (bounds.width - side) / 2, y: y, width: side, height: side)
        forward.frame = CGRect(x: bounds.width - inset - side, y: y, width: side, height: side)
    }

    private static func button(_ symbol: String, label: String, tint: UIColor = .label) -> UIButton {
        let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
        let button: UIButton
        if #available(iOS 26.0, *) {
            // Glass draws its symbols in the label colour whatever the configuration asks, so a coloured one is drawn as is.
            var configuration = UIButton.Configuration.glass()
            configuration.image = tint == .label ? image : image?.withTintColor(tint, renderingMode: .alwaysOriginal)
            configuration.baseForegroundColor = tint
            configuration.cornerStyle = .capsule
            button = UIButton(configuration: configuration)
        } else {
            var configuration = UIButton.Configuration.filled()
            configuration.image = image
            configuration.baseBackgroundColor = .pairxSurface
            configuration.baseForegroundColor = tint
            configuration.cornerStyle = .capsule
            button = UIButton(configuration: configuration)
        }
        button.tintColor = tint
        button.accessibilityLabel = label
        return button
    }

    @objc private func deleteTapped() { onDelete?() }
    @objc private func copyTapped() { onCopy?() }
    @objc private func forwardTapped() { onForward?() }
}
