import UIKit

/// The chats and voice rooms of a community over one of its chats, as Discord's channel list beside a channel: the glass
/// capsule of «Заметки» (PairxProfileTabsView), the one open selected at once, the count of
/// my mentions on a chat and of the people in a voice room on it; it scrolls when they do not fit.
final class ChatChannelStrip: UIView {
    static let height: CGFloat = 46

    struct Item: Equatable {
        let id: String
        let title: String
        let symbol: String
        let selected: Bool
        let unread: Bool
        let mentions: Int
        let voicePeople: Int
    }

    var onSelect: ((String) -> Void)?
    /// Said once, the first time a community's chat is open: what the strip is.
    static let hintKey = "pairx.communities.stripHintSeen"
    static var hintSeen: Bool {
        get { UserDefaults.standard.bool(forKey: hintKey) }
        set { UserDefaults.standard.set(newValue, forKey: hintKey) }
    }

    /// The capsule of «Заметки» and a person's shared media (PairxProfileTabsView), in place of the
    /// system segmented control.
    private let tabs = PairxProfileTabsView()
    private var items: [Item] = []
    private var dark = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        tabs.onSelect = { [weak self] id in
            guard let self, let item = self.items.first(where: { $0.id == id }) else { return }
            Self.hintSeen = true
            // A voice room opens its lobby over this chat, which stays the one selected.
            if item.symbol == CommunityKit.voiceSymbol {
                self.show(self.items)
            }
            self.onSelect?(id)
        }
        addSubview(tabs)
        accessibilityLabel = Strings.Strip.label
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ next: [Item], dark: Bool) {
        guard next != items || dark != self.dark else { return }
        items = next
        self.dark = dark
        show(next)
    }

    private func show(_ items: [Item]) {
        tabs.update(tabs: items.map { item in
            // A voice room by the speaker symbol and how many are in it; a chat, the count of my mentions.
            let title = item.symbol == CommunityKit.voiceSymbol ? item.title + (item.voicePeople > 0 ? " · \(item.voicePeople)" : "")
                : item.title + (item.mentions > 0 ? " · @\(item.mentions)" : "")
            return (id: item.id, title: title)
        }, selected: items.first(where: \.selected)?.id ?? "", palette: PairxChatPalette.resolved(dark: dark),
           symbols: Dictionary(uniqueKeysWithValues: items.filter { $0.symbol == CommunityKit.voiceSymbol }.map { ($0.id, CommunityKit.voiceSymbol) }))
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // As in «Заметки»: sized to its titles and centred; past the width they scroll inside it.
        let width = min(tabs.intrinsicContentSize.width, bounds.width - 24)
        tabs.frame = CGRect(x: ((bounds.width - width) / 2).rounded(), y: ((bounds.height - 44) / 2).rounded(), width: width, height: 44)
    }
}

/// A one-time word over a chat in a filled card; a tap puts it away.
final class PaddedHintLabel: UIView {
    var onTap: (() -> Void)?
    private let label = UILabel()
    private let close = UIImageView(image: UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
    var text: String? { get { label.text } set { label.text = newValue; accessibilityLabel = (newValue ?? "") + Strings.Strip.tapToHide } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        // Solid: the messages scroll under it, and through a tint of 12 % their words ran into its own.
        backgroundColor = .pairxSurface
        layer.cornerRadius = 14
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .footnote)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
        close.tintColor = .secondaryLabel
        addSubview(label); addSubview(close)
        isAccessibilityElement = true
        accessibilityTraits = .button
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func tapped() { onTap?() }
    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let text = label.sizeThatFits(CGSize(width: size.width - 14 - 34, height: .greatestFiniteMagnitude))
        return CGSize(width: size.width, height: ceil(text.height) + 20)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = CGRect(x: 14, y: 10, width: bounds.width - 14 - 34, height: bounds.height - 20)
        close.frame = CGRect(x: bounds.width - 26, y: (bounds.height - 14) / 2, width: 14, height: 14)
    }
}
