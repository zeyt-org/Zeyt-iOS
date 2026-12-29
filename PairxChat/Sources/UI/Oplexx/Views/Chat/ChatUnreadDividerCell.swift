import UIKit

/// Thin horizontal banner inserted between the last read and first unread
/// message in a chat: `"Unread messages"` centered on a subtle grey strip.
///
/// Looks.
/// Height is fixed (`cellHeight`) so the collection-view layout can
/// pre-compute it without calling `sizeThatFits`.
final class ChatUnreadDividerCell: UICollectionViewCell {
    static let reuseId = "ChatUnreadDividerCell"
    /// The strip itself.
    static let stripHeight: CGFloat = 28
    /// The clear room seen above and below the strip, whatever stands there (it touched the message
    /// above and stood 6 pt off the row below). The cell takes what its neighbours do not already keep.
    static let gap: CGFloat = 12
    static func height(top: CGFloat, bottom: CGFloat) -> CGFloat { stripHeight + top + bottom }
    /// Where the strip sits in the cell.
    var stripTop: CGFloat = 0 { didSet { if stripTop != oldValue { setNeedsLayout() } } }

    private let backgroundStrip = UIView()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear

        // Pairx: both themes; the white-on-white strip vanished in the light one.
        backgroundStrip.backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.06) : UIColor.black.withAlphaComponent(0.05) }
        contentView.addSubview(backgroundStrip)

        label.text = L10n.chat.unreadMessages
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .pairxMuted
        label.textAlignment = .center
        contentView.addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let strip = CGRect(x: 0, y: stripTop, width: contentView.bounds.width, height: Self.stripHeight)
        backgroundStrip.frame = strip
        label.frame = strip
    }
}
