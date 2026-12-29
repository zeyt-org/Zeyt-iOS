import UIKit

/// The chat's pinned message under the header: a glass bar that leads to the message, with «×»
/// for those who may unpin it. Glass on iOS 26, a filled surface before, like the title capsule.
final class ChatPinnedBar: UIView {
    static let height: CGFloat = 48

    var onTap: (() -> Void)?
    var onUnpin: (() -> Void)?
    /// With several pins the trailing button opens their list instead of unpinning.
    var onList: (() -> Void)?
    private var listing = false
    /// Which of several pins is shown.
    private let indicator = PinIndicator()

    private let button = UIButton(configuration: .plain())
    private let close = UIButton(configuration: .plain())
    private(set) var messageID: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) { config = .glass() } else {
            config = .filled()
            config.baseBackgroundColor = .pairxSurface
        }
        config.cornerStyle = .capsule
        config.image = UIImage(systemName: "pin.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        config.imagePlacement = .leading
        config.imagePadding = 10
        config.titleAlignment = .leading
        config.titlePadding = 1
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 48)
        config.titleLineBreakMode = .byTruncatingTail
        config.subtitleLineBreakMode = .byTruncatingTail
        config.baseForegroundColor = .label
        button.configuration = config
        button.contentHorizontalAlignment = .leading
        button.tintColor = .pairxAccent
        button.addTarget(self, action: #selector(tapped), for: .touchUpInside)

        var closeConfig = UIButton.Configuration.plain()
        closeConfig.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        closeConfig.baseForegroundColor = .secondaryLabel
        close.configuration = closeConfig
        close.accessibilityLabel = Strings.ChatList.unpin
        close.addTarget(self, action: #selector(unpin), for: .touchUpInside)

        for v in [button, close, indicator] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        indicator.isUserInteractionEnabled = false
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: topAnchor), button.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.leadingAnchor.constraint(equalTo: leadingAnchor), button.trailingAnchor.constraint(equalTo: trailingAnchor),
            close.centerYAnchor.constraint(equalTo: centerYAnchor), close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            close.widthAnchor.constraint(equalToConstant: 44), close.heightAnchor.constraint(equalToConstant: 44),
            indicator.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), indicator.centerYAnchor.constraint(equalTo: centerYAnchor),
            indicator.widthAnchor.constraint(equalToConstant: 2), indicator.heightAnchor.constraint(equalToConstant: 30),
        ])
        isAccessibilityElement = false
        button.accessibilityHint = Strings.Pinned.show
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The place among the pins of the one shown, to tell which way the next one comes from.
    private var shownIndex = 0

    /// `text` is what the message says, or its kind («Фото») when it has no text. `index` of `count` pins, newest
    /// first: Telegram numbers them from the oldest («#2»).
    func configure(id: String, text: String, canUnpin: Bool, index: Int = 0, count: Int = 1) {
        // Another pin takes the bar: its line rolls in the way the marker beside it steps, down from above for an
        // older pin and up from below for a newer one, instead of the words changing between two frames.
        if let shown = messageID, shown != id, window != nil, !UIAccessibility.isReduceMotionEnabled {
            // Each line rolls within itself: the bar's glass stays where it is.
            for label in [button.titleLabel, button.subtitleLabel] {
                let roll = CATransition()
                roll.type = .push
                roll.subtype = index > shownIndex ? .fromBottom : .fromTop
                roll.duration = 0.24
                roll.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
                label?.layer.add(roll, forKey: "pin")
            }
        }
        shownIndex = index
        messageID = id
        listing = count > 1
        indicator.update(index: index, count: count)
        let line = PreviewMark.plain(text).split(whereSeparator: \.isNewline).joined(separator: " ")
        var config = button.configuration ?? .plain()
        var title = AttributedString(count > 1 ? Strings.Pinned.titleN(count - index) : Strings.Pinned.title)
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        title.foregroundColor = UIColor.pairxAccent
        var subtitle = AttributedString(line.isEmpty ? Strings.Chat.message : line)
        subtitle.font = .systemFont(ofSize: 14)
        subtitle.foregroundColor = UIColor.label
        config.attributedTitle = title
        config.attributedSubtitle = subtitle
        config.contentInsets.trailing = canUnpin || listing ? 48 : 16
        config.contentInsets.leading = count > 1 ? 22 : 16
        config.image = count > 1 ? nil : UIImage(systemName: "pin.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        button.configuration = config
        button.accessibilityLabel = count > 1 ? Strings.Pinned.labelN(count - index, count, line) : Strings.Pinned.label(line)
        var closeConfig = close.configuration ?? .plain()
        closeConfig.image = UIImage(systemName: listing ? "list.bullet" : "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold))
        close.configuration = closeConfig
        close.accessibilityLabel = listing ? Strings.Pinned.all : Strings.ChatList.unpin
        close.isHidden = !(canUnpin || listing)
    }

    /// The same bar for something other than a pinned message: join requests waiting.
    func configure(title: String, text: String, symbol: String) {
        messageID = nil
        var config = button.configuration ?? .plain()
        var heading = AttributedString(title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.foregroundColor = UIColor.pairxAccent
        var line = AttributedString(text)
        line.font = .systemFont(ofSize: 14)
        line.foregroundColor = UIColor.label
        config.attributedTitle = heading
        config.attributedSubtitle = line
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        config.contentInsets.trailing = 16
        button.configuration = config
        button.accessibilityLabel = "\(title): \(text)"
        button.accessibilityHint = Strings.Pinned.openRequests
        close.isHidden = true
        listing = false
        indicator.update(index: 0, count: 1)
    }

    @objc private func tapped() { onTap?() }
    @objc private func unpin() { if listing { onList?() } else { onUnpin?() } }
}

/// Segments on the pinned bar's leading edge: up to four visible, the shown pin highlighted.
private final class PinIndicator: UIView {
    private var index = 0, count = 1
    func update(index: Int, count: Int) {
        self.index = index; self.count = count
        isHidden = count < 2
        setNeedsDisplay()
    }
    override init(frame: CGRect) { super.init(frame: frame); isOpaque = false; backgroundColor = .clear; contentMode = .redraw }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) {
        guard count > 1 else { return }
        let shown = min(count, 4), gap: CGFloat = 2
        let height = (bounds.height - gap * CGFloat(shown - 1)) / CGFloat(shown)
        // The window of four segments moves with the shown pin, oldest at the top.
        let position = count - 1 - index
        let first = min(max(0, position - shown + 1), count - shown)
        for slot in 0..<shown {
            let path = UIBezierPath(roundedRect: CGRect(x: 0, y: CGFloat(slot) * (height + gap), width: bounds.width, height: height), cornerRadius: 1)
            (first + slot == position ? UIColor.pairxAccent : UIColor.pairxAccent.withAlphaComponent(0.3)).setFill()
            path.fill()
        }
    }
}
