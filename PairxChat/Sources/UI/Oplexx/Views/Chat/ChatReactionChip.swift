import UIKit

/// A reaction under a message: the emoji and how many put it, on a capsule cut out of the bubble's edge — or, while a
/// message has few reactions, the faces of who put it instead of the number. Mine is filled
/// with the accent, the others' are tinted with it. Its size is pure arithmetic (`size(for:)`), so the cell's measure
/// and its layout agree.
final class ChatReactionChip: UIControl {
    static let height: CGFloat = 28
    static let spacing: CGFloat = 5
    static let rowSpacing: CGFloat = 4
    private static let emojiFont = UIFont.systemFont(ofSize: 17)
    private static let countFont: UIFont = {
        let base = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 13) } ?? base
    }()
    private static let inset: CGFloat = 8
    private static let gap: CGFloat = 3
    private static let face: CGFloat = 20
    /// How much of a face the next one covers.
    private static let faceOverlap: CGFloat = 6

    let emoji: String
    let count: Int
    let mine: Bool
    let faces: [ReactionFace]
    private let emojiLabel = UILabel()
    private var faceViews: [UIAvatarView] = []
    private let countLabel = UILabel()
    private let fill = UIView()

    init(reaction: ReactionSummary, palette: PairxChatPalette) {
        emoji = reaction.emoji
        count = reaction.count
        mine = reaction.me
        faces = Array((reaction.faces ?? []).prefix(3))
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = !faces.isEmpty ? ([reaction.emoji] + faces.map(\.name)).joined(separator: ", ")
            : reaction.count > 1 ? "\(reaction.emoji), \(reaction.count)" : reaction.emoji
        accessibilityTraits = mine ? [.button, .selected] : .button

        fill.isUserInteractionEnabled = false
        fill.layer.cornerCurve = .continuous
        // Mine in the strong accent of the send button (the dark theme's light accent made white digits unreadable).
        fill.backgroundColor = mine ? .pairxAccentFill : palette.accent.withAlphaComponent(0.16)
        // The chat's background round it: the chip reads as cut out of the bubble it overlaps.
        fill.layer.borderColor = palette.background.cgColor
        fill.layer.borderWidth = 2
        addSubview(fill)

        emojiLabel.text = reaction.emoji
        emojiLabel.font = Self.emojiFont
        emojiLabel.textAlignment = .center
        addSubview(emojiLabel)

        countLabel.text = reaction.count > 1 ? "\(reaction.count)" : nil
        countLabel.font = Self.countFont
        countLabel.textColor = mine ? .pairxOnAccentFill : palette.accent
        countLabel.isHidden = reaction.count <= 1 || !faces.isEmpty
        addSubview(countLabel)
        for label in [emojiLabel, countLabel] { label.isUserInteractionEnabled = false }
        // Faces from the last drawn to the first, so that the newest lies on top, at the left.
        for face in faces.reversed() {
            let view = UIAvatarView(size: Self.face)
            view.configure(url: face.avatar, name: face.name, colorSeed: UIAvatarView.colorSeed(id: face.id, name: face.name))
            view.isUserInteractionEnabled = false
            // The chip's own colour round each face, so that the one under it reads apart.
            view.layer.borderColor = (mine ? UIColor.pairxAccentFill : palette.background).cgColor
            view.layer.borderWidth = 1.5
            view.layer.cornerRadius = Self.face / 2
            view.clipsToBounds = true
            addSubview(view)
            faceViews.insert(view, at: 0)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    static func size(for reaction: ReactionSummary) -> CGSize {
        let emoji = ceil((reaction.emoji as NSString).size(withAttributes: [.font: emojiFont]).width)
        let faces = min(reaction.faces?.count ?? 0, 3)
        if faces > 0 {
            return CGSize(width: inset * 2 + 2 + emoji + gap + facesWidth(faces), height: height)
        }
        let count = reaction.count > 1 ? ceil(("\(reaction.count)" as NSString).size(withAttributes: [.font: countFont]).width) + gap : 0
        // The border sits inside the frame: two points more on each side keep the content's room.
        return CGSize(width: max(height + 6, inset * 2 + 4 + emoji + count + (reaction.count > 1 ? 1 : 0)), height: height)
    }

    /// Where the chips of a message stand, from the corner of the block they make, for the cell's measure and its layout
    /// alike. One row while they fit `maxWidth`, as many rows as they need beyond it: twenty different reactions in one
    /// row ran off the screen. Under my message (`trailing`) every row ends at the block's right edge.
    static func layout(_ widths: [CGFloat], maxWidth: CGFloat, trailing: Bool) -> (frames: [CGRect], size: CGSize) {
        var rows: [[CGFloat]] = [], width: CGFloat = 0
        for chip in widths {
            if let last = rows.indices.last, width + spacing + chip <= maxWidth { rows[last].append(chip); width += spacing + chip }
            else { rows.append([chip]); width = chip }
        }
        let rowWidths = rows.map { $0.reduce(0, +) + spacing * CGFloat($0.count - 1) }
        let widest = rowWidths.max() ?? 0
        var frames: [CGRect] = []
        for (index, row) in rows.enumerated() {
            var x = trailing ? widest - rowWidths[index] : 0
            for chip in row {
                frames.append(CGRect(x: x, y: CGFloat(index) * (height + rowSpacing), width: chip, height: height))
                x += chip + spacing
            }
        }
        return (frames, CGSize(width: widest, height: rows.isEmpty ? 0 : CGFloat(rows.count) * (height + rowSpacing) - rowSpacing))
    }
    static func layout(_ reactions: [ReactionSummary], maxWidth: CGFloat, trailing: Bool) -> (frames: [CGRect], size: CGSize) {
        layout(reactions.map { size(for: $0).width }, maxWidth: maxWidth, trailing: trailing)
    }
    /// Where one more chip will stand after `chips`, in window coordinates: the menu's flying emoji aims there.
    static func nextCentre(after chips: [ChatReactionChip], maxWidth: CGFloat, trailing: Bool, in window: UIWindow) -> CGPoint? {
        guard let last = chips.last else { return nil }
        let frames = chips.map { $0.convert($0.bounds, to: window) }
        let next = layout(chips.map(\.bounds.width) + [height + 6], maxWidth: maxWidth, trailing: trailing)
        guard next.size.height > height, let place = next.frames.last else {
            let frame = last.convert(last.bounds, to: window), half = height / 2
            return trailing ? CGPoint(x: frame.maxX - half, y: frame.midY) : CGPoint(x: frame.maxX + spacing + half, y: frame.midY)
        }
        let left = frames.map(\.minX).min() ?? 0, right = frames.map(\.maxX).max() ?? 0, top = frames.map(\.minY).min() ?? 0
        return CGPoint(x: trailing ? right - next.size.width + place.midX : left + place.midX, y: top + place.midY)
    }

    private static func facesWidth(_ count: Int) -> CGFloat { count == 0 ? 0 : face + CGFloat(count - 1) * (face - faceOverlap) }

    override func sizeThatFits(_ size: CGSize) -> CGSize { Self.size(for: ReactionSummary(emoji: emoji, count: count, me: mine, faces: faces)) }

    override func layoutSubviews() {
        super.layoutSubviews()
        fill.frame = bounds
        fill.layer.cornerRadius = bounds.height / 2
        let emojiWidth = ceil((emoji as NSString).size(withAttributes: [.font: Self.emojiFont]).width)
        if !faceViews.isEmpty {
            let x = (bounds.width - emojiWidth - Self.gap - Self.facesWidth(faceViews.count)) / 2
            emojiLabel.frame = CGRect(x: x, y: 0, width: emojiWidth, height: bounds.height)
            for (index, view) in faceViews.enumerated() {
                view.frame = CGRect(x: x + emojiWidth + Self.gap + CGFloat(index) * (Self.face - Self.faceOverlap), y: (bounds.height - Self.face) / 2,
                                    width: Self.face, height: Self.face)
            }
            return
        }
        let countWidth = countLabel.isHidden ? 0 : ceil(((countLabel.text ?? "") as NSString).size(withAttributes: [.font: Self.countFont]).width)
        let content = emojiWidth + (countLabel.isHidden ? 0 : Self.gap + countWidth)
        let x = (bounds.width - content) / 2
        emojiLabel.frame = CGRect(x: x, y: 0, width: emojiWidth, height: bounds.height)
        countLabel.frame = CGRect(x: x + emojiWidth + Self.gap, y: 0, width: countWidth, height: bounds.height)
    }

    /// Where the emoji is drawn, in `view`'s coordinates: a reaction flying in lands there.
    func emojiCentre(in view: UIView) -> CGPoint { emojiLabel.convert(CGPoint(x: emojiLabel.bounds.midX, y: emojiLabel.bounds.midY), to: view) }
    var emojiPointSize: CGFloat { Self.emojiFont.pointSize }

    /// Hides the emoji while a flying one is on its way to it.
    func setEmojiHidden(_ hidden: Bool) { emojiLabel.alpha = hidden ? 0 : 1 }

    /// The number rolls up (or down) to its new value.
    func rollCount(from old: Int) {
        guard !UIAccessibility.isReduceMotionEnabled, !countLabel.isHidden || old > 1 else { return }
        let up = count > old
        let roll = CATransition()
        roll.type = .push
        roll.subtype = up ? .fromTop : .fromBottom
        roll.duration = 0.28
        roll.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
        countLabel.layer.add(roll, forKey: "roll")
        ChatReactionBurst.nudge(self)
    }

    // A press sinks the chip a little, as the system's buttons do.
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            UIView.animate(withDuration: isHighlighted ? 0.12 : 0.35, delay: 0, usingSpringWithDamping: isHighlighted ? 1 : 0.5,
                           initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                self.fill.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.9, y: 0.9) : .identity
                self.emojiLabel.transform = self.fill.transform
                self.countLabel.transform = self.fill.transform
                self.faceViews.forEach { $0.transform = self.fill.transform }
            }
        }
    }
}
