import UIKit

/// A bot's buttons under its message, row by row: glass under
/// the bubble, the width of the bubble or more. A pressed callback button spins until the bot answers (15 s at most).
final class BotButtonsView: UIView {
    static let spacing: CGFloat = 4
    /// A row as tall as its words need at the reader's text size, 40 pt at least.
    static var rowHeight: CGFloat { max(40, ceil(UIFont.preferredFont(forTextStyle: .subheadline).lineHeight) + 18) }
    /// At the accessibility text sizes each button has a row of its own, the width of the block.
    static var stacked: Bool { UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory }
    /// How many rows the buttons take as drawn.
    static func shownRows(_ rows: [[InlineButton]]) -> Int { stacked ? rows.reduce(0) { $0 + $1.count } : rows.count }

    var onPress: ((Int, Int) -> Void)?
    private var buttons: [[UIButton]] = []
    private var rows: [[InlineButton]] = []
    private var busy: (Int, Int)?

    /// The width the widest row needs for its words whole: its buttons are equal, so each is as wide as the longest of
    /// them — its title, its mark and its insets.
    static func neededWidth(_ rows: [[InlineButton]]) -> CGFloat {
        let font = UIFont.preferredFont(forTextStyle: .subheadline).withTraits(.traitBold)
        return (stacked ? rows.flatMap { $0 }.map { [$0] } : rows).map { row in
            let longest = row.map { item -> CGFloat in
                let hasIcon: Bool = switch item.action {
                case .url, .switchInline, .switchInlineChosenChat, .webApp, .copy: true
                case .callback, .unsupported: false
                }
                return ceil((item.text as NSString).size(withAttributes: [.font: font]).width) + 28 + (hasIcon ? 20 : 0)
            }.max() ?? 0
            return longest * CGFloat(row.count) + spacing * CGFloat(max(row.count - 1, 0))
        }.max() ?? 0
    }

    static func height(rows: Int) -> CGFloat { rows == 0 ? 0 : CGFloat(rows) * rowHeight + CGFloat(rows - 1) * spacing }

    func configure(_ rows: [[InlineButton]]) {
        guard rows != self.rows else { return }
        self.rows = rows
        busy = nil
        buttons.flatMap { $0 }.forEach { $0.removeFromSuperview() }
        buttons = rows.enumerated().map { r, row in
            row.enumerated().map { c, item in
                let button = UIButton(configuration: Self.style(item, busy: false, dark: traitCollection.userInterfaceStyle == .dark))
                // Drawn for the theme it is in, and with the spinner while this one waits for the bot.
                button.configurationUpdateHandler = { [weak self] button in
                    let waiting = self?.busy.map { $0.0 == r && $0.1 == c } ?? false
                    button.configuration = Self.style(item, busy: waiting, dark: button.traitCollection.userInterfaceStyle == .dark)
                }
                button.titleLabel?.adjustsFontForContentSizeCategory = true
                button.accessibilityLabel = item.text
                button.accessibilityTraits = item.isLink ? .link : .button
                button.addAction(UIAction { [weak self] _ in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    self?.onPress?(r, c)
                }, for: .touchUpInside)
                addSubview(button)
                return button
            }
        }
        isHidden = rows.isEmpty
        setNeedsLayout()
    }

    /// The spinner on a pressed button, or none.
    func setBusy(_ position: (Int, Int)?) {
        let old = busy
        busy = position
        for (spot, waiting) in [(old, false), (position, true)] {
            guard let spot, buttons.indices.contains(spot.0), buttons[spot.0].indices.contains(spot.1) else { continue }
            let button = buttons[spot.0][spot.1]
            UIView.performWithoutAnimation { button.updateConfiguration(); button.layoutIfNeeded() }
            button.accessibilityValue = waiting ? Strings.Bots.buttonsWaiting : nil
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = Self.rowHeight
        if Self.stacked {
            for (index, button) in buttons.flatMap({ $0 }).enumerated() {
                button.frame = CGRect(x: 0, y: CGFloat(index) * (height + Self.spacing), width: bounds.width, height: height)
            }
            return
        }
        for (r, row) in buttons.enumerated() {
            let count = CGFloat(row.count)
            let width = (bounds.width - Self.spacing * (count - 1)) / count
            for (c, button) in row.enumerated() {
                button.frame = CGRect(x: CGFloat(c) * (width + Self.spacing), y: CGFloat(r) * (height + Self.spacing), width: width, height: height)
            }
        }
    }

    /// Glass on the dark chat; on the light one glass is white on white, so the grey of a received bubble.
    private static func style(_ item: InlineButton, busy: Bool, dark: Bool) -> UIButton.Configuration {
        var config: UIButton.Configuration
        if dark, #available(iOS 26.0, *) { config = .glass() } else {
            config = .filled()
            config.baseBackgroundColor = dark ? .tertiarySystemFill : .secondarySystemFill
        }
        config.cornerStyle = .large
        config.baseForegroundColor = .label
        config.title = item.text
        config.titleLineBreakMode = .byTruncatingTail
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var out = attributes
            out.font = UIFont.preferredFont(forTextStyle: .subheadline).withTraits(.traitBold)
            return out
        }
        // Waiting: the spinner alone in the button's place, its words back once the bot answered.
        config.showsActivityIndicator = busy
        if busy { config.title = nil }
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        // A link leaves the app; a corner mark says so.
        switch item.action {
        case .url: config.image = UIImage(systemName: "arrow.up.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        case .switchInline, .switchInlineChosenChat: config.image = UIImage(systemName: "arrowshape.turn.up.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        case .webApp: config.image = UIImage(systemName: "arrow.up.forward.app", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        case .copy: config.image = UIImage(systemName: "doc.on.doc", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        case .callback, .unsupported: config.image = nil
        }
        if busy { config.image = nil }
        config.imagePlacement = .trailing
        config.imagePadding = 4
        return config
    }
}

extension InlineButton {
    var isLink: Bool { if case .url = action { true } else { false } }
}

private extension UIFont {
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: 0) } ?? self
    }
}

/// A bot's keyboard (Bot API `ReplyKeyboardMarkup`): its buttons send their words. Part of the chat's own screen, under the
/// composer, not the system keyboard's place: as an input view it slid up on its own after the chat
/// had come in, and every render reloaded it. The buttons are the system's glass capsules; past three rows the panel
/// scrolls.
final class BotReplyKeyboardView: UIView {
    var onPress: ((ReplyKeyboardButton) -> Void)?
    private var rows: [[ReplyKeyboardButton]] = []
    private var resize = true
    private var buttons: [[UIButton]] = []
    private let scroll = UIScrollView()
    static let spacing: CGFloat = 8
    /// A key as tall as its words need at the reader's text size, 44 pt at least.
    static var compactRowHeight: CGFloat { max(44, ceil(UIFont.preferredFont(forTextStyle: .body).lineHeight) + 14) }
    /// Standard keyboard panel height when `resize == false` (default ReplyKeyboardMarkup).
    static let standardMinHeight: CGFloat = 216
    static let standardMaxHeight: CGFloat = 280

    override init(frame: CGRect) {
        super.init(frame: frame)
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.clipsToBounds = false
        addSubview(scroll)
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(_ rows: [[ReplyKeyboardButton]], resize: Bool) {
        guard rows != self.rows || resize != self.resize else { return }
        self.rows = rows
        self.resize = resize
        buttons.flatMap { $0 }.forEach { $0.removeFromSuperview() }
        buttons = rows.map { row in
            row.map { item in
                var config: UIButton.Configuration
                if #available(iOS 26.0, *) { config = .glass() } else {
                    config = .filled()
                    config.baseBackgroundColor = .pairxSurface
                }
                config.baseForegroundColor = .pairxText
                config.cornerStyle = .capsule
                config.title = item.text
                config.titleLineBreakMode = .byTruncatingTail
                config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                    var out = attributes
                    out.font = UIFont.preferredFont(forTextStyle: .body)
                    return out
                }
                if item.web_app != nil {
                    config.image = UIImage(systemName: "arrow.up.forward.app", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold))
                    config.imagePlacement = .trailing
                    config.imagePadding = 6
                }
                let button = UIButton(configuration: config)
                button.accessibilityLabel = item.text
                button.accessibilityTraits = .button
                button.addAction(UIAction { [weak self] _ in
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    self?.onPress?(item)
                }, for: .touchUpInside)
                scroll.addSubview(button)
                return button
            }
        }
        setNeedsLayout()
    }

    private var effectiveRowHeight: CGFloat {
        guard !rows.isEmpty else { return Self.compactRowHeight }
        if resize { return Self.compactRowHeight }
        let count = CGFloat(rows.count)
        let distributed = floor((Self.standardMinHeight - Self.spacing * (count - 1)) / count)
        return max(Self.compactRowHeight, min(distributed, 64))
    }

    /// Compact when `resize == true` (up to 3.5 rows), standard keyboard height (216–280 pt) when `resize == false`.
    var preferredHeight: CGFloat {
        guard !rows.isEmpty else { return 0 }
        let rowH = effectiveRowHeight
        let content = CGFloat(rows.count) * rowH + CGFloat(rows.count - 1) * Self.spacing
        if resize {
            return min(content, 3.5 * Self.compactRowHeight + 3 * Self.spacing)
        }
        return min(max(content, Self.standardMinHeight), Self.standardMaxHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        let inset: CGFloat = 12
        let rowH = effectiveRowHeight
        for (r, row) in buttons.enumerated() {
            let count = CGFloat(row.count)
            let width = (bounds.width - inset * 2 - Self.spacing * (count - 1)) / count
            for (c, button) in row.enumerated() {
                button.frame = CGRect(x: inset + CGFloat(c) * (width + Self.spacing), y: CGFloat(r) * (rowH + Self.spacing),
                                      width: width, height: rowH)
            }
        }
        scroll.contentSize = CGSize(width: bounds.width, height: CGFloat(rows.count) * rowH + CGFloat(max(rows.count - 1, 0)) * Self.spacing)
    }
}
