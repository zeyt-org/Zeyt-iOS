import UIKit

/// Pairx: a service message of a group («Иван добавил(а) Петра»), centred in a pill like the date. It may wrap; `height(for:width:)` measures it the way the cell lays it out.
final class ChatServiceCell: UICollectionViewCell {
    static let reuseId = "ChatServiceCell"
    private static let font = UIFont.systemFont(ofSize: 13, weight: .medium)
    private static let inset = UIEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
    private static let margin: CGFloat = 6

    private let label = UILabel()
    private let capsule: UIVisualEffectView = {
        let view: UIVisualEffectView
        if #available(iOS 26.0, *) { view = UIVisualEffectView(effect: UIGlassEffect()) }
        else { view = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial)) }
        view.layer.cornerRadius = 12; view.layer.cornerCurve = .continuous; view.clipsToBounds = true
        return view
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear; contentView.backgroundColor = .clear
        contentView.addSubview(capsule)
        label.font = Self.font; label.textColor = .secondaryLabel; label.textAlignment = .center; label.numberOfLines = 0
        capsule.contentView.addSubview(label)
        isUserInteractionEnabled = false
        capsule.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.35
        capsule.addGestureRecognizer(hold)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// «… закрепил(а) «…»» leads to the message (`onTap`), and a moderator holds a line to delete it (`onHold`).
    private var onTap: (() -> Void)?
    private var onHold: (() -> Void)?

    func configure(text: String, onTap: (() -> Void)? = nil, onHold: (() -> Void)? = nil) {
        label.text = text; label.accessibilityLabel = text
        self.onTap = onTap; self.onHold = onHold
        isUserInteractionEnabled = onTap != nil || onHold != nil
        label.accessibilityTraits = onTap != nil ? .button : .staticText
        setNeedsLayout()
    }
    @objc private func tapped() { onTap?() }
    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let onHold else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onHold()
    }

    private static func textWidth(_ width: CGFloat) -> CGFloat { min(width - 64, 320) - inset.left - inset.right }

    static func height(for text: String, width: CGFloat) -> CGFloat {
        let size = (text as NSString).boundingRect(with: CGSize(width: textWidth(width), height: .greatestFiniteMagnitude),
                                                   options: [.usesLineFragmentOrigin], attributes: [.font: font], context: nil)
        return ceil(size.height) + inset.top + inset.bottom + margin * 2
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = label.sizeThatFits(CGSize(width: Self.textWidth(contentView.bounds.width), height: .greatestFiniteMagnitude))
        let width = ceil(size.width) + Self.inset.left + Self.inset.right, height = ceil(size.height) + Self.inset.top + Self.inset.bottom
        capsule.frame = CGRect(x: (contentView.bounds.width - width) / 2, y: Self.margin, width: width, height: height)
        label.frame = CGRect(x: Self.inset.left, y: Self.inset.top, width: ceil(size.width), height: ceil(size.height))
    }
}
