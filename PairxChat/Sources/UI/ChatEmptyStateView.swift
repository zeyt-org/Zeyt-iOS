import UIKit

/// What an empty conversation shows: a glass card in the middle of the messages' place,
/// not a grey line under the title. Saved Messages say what they are for; a list with no conversations offers a new one,
/// one that cannot load them offers to try again. Each kind shows the bird (PairxAnimation) instead of a symbol, while
/// there is room for it (`fittingSize(in:room:)`).
final class ChatEmptyStateView: UIView {
    enum Kind: Equatable {
        case saved, personal, group, chats, offline, calls, missedCalls, communities
        /// A bot not started yet: what it says it does, as its description.
        case bot(name: String, about: String?)
    }

    private let background: UIVisualEffectView
    private let icon = UIImageView()
    private let bird = PairxAnimationView()
    private let title = UILabel()
    private let text = UILabel()
    private let stack = UIStackView()
    /// A filled brand-blue capsule on the glass card: prominent glass inside glass drew its white title pale blue.
    private let action: UIButton = {
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = .pairxAccentFill
        config.baseForegroundColor = .pairxOnAccentFill
        config.buttonSize = .medium
        config.title = Strings.Chat.newChat
        return UIButton(configuration: config)
    }()
    private static let actionGap: CGFloat = 16
    private(set) var kind: Kind?
    private var animated = false
    /// «Новый чат» of an empty list: the compose button's action; «Повторить» of an offline one.
    var onAction: (() -> Void)?

    override init(frame: CGRect) {
        if #available(iOS 26.0, *) { background = UIVisualEffectView(effect: UIGlassEffect()) }
        else { background = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial)) }
        super.init(frame: frame)
        background.layer.cornerRadius = 26
        background.layer.cornerCurve = .continuous
        background.clipsToBounds = true
        addSubview(background)
        icon.contentMode = .scaleAspectFit
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 34, weight: .medium)
        title.font = .preferredFont(forTextStyle: .headline)
        title.adjustsFontForContentSizeCategory = true
        title.textAlignment = .center
        title.numberOfLines = 0
        text.font = .preferredFont(forTextStyle: .subheadline)
        text.adjustsFontForContentSizeCategory = true
        text.textColor = .secondaryLabel
        text.textAlignment = .center
        text.numberOfLines = 0
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.setCustomSpacing(12, after: icon)
        bird.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([bird.widthAnchor.constraint(equalToConstant: PairxAnimation.side), bird.heightAnchor.constraint(equalToConstant: PairxAnimation.side)])
        bird.isHidden = true
        action.isHidden = true
        action.addAction(UIAction { [weak self] _ in self?.onAction?() }, for: .touchUpInside)
        for v in [icon, bird, title, text] { stack.addArrangedSubview(v) }
        background.contentView.addSubview(stack)
        addSubview(action)
        isHidden = true
        isUserInteractionEnabled = false
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isHidden: Bool { didSet { bird.active = !isHidden } }

    func configure(_ kind: Kind, accent: UIColor, dark: Bool = false) {
        icon.tintColor = accent
        let animation: PairxAnimation? = switch kind {
        case .chats: .emptyChats
        case .offline: .offline
        case .personal, .group, .bot: .hello
        case .calls, .missedCalls: .emptyCalls
        case .saved: .saved
        case .communities: .communities
        }
        if let animation { bird.show(animation, dark: dark) }
        guard kind != self.kind else { return }
        self.kind = kind
        animated = animation != nil
        showBird(animated)
        text.numberOfLines = 0
        switch kind {
        case .saved:
            icon.image = NotesGlyph.image(side: 64)
            title.text = Strings.ChatList.notes
            text.text = Strings.Empty.notesText
        case .personal:
            icon.image = UIImage(systemName: "hand.wave.fill")
            title.text = Strings.Empty.noMessages
            text.text = Strings.Empty.writeFirst
        case .bot(let name, let about):
            icon.image = UIImage(systemName: "hand.wave.fill")
            title.text = name
            text.text = about ?? Strings.Bots.chatNotice
            // A bot's description may be long: the card stays within the chat at any text size.
            text.numberOfLines = 7
        case .group:
            icon.image = PairxGlyph.uiImage("pairx.groups", pointSize: 34)
            title.text = Strings.Empty.noMessages
            text.text = Strings.Empty.groupFirst
        case .chats:
            icon.image = UIImage(systemName: "bubble.left.and.bubble.right.fill")
            title.text = Strings.Empty.noChats
            text.text = Strings.Empty.noChatsText
        case .offline:
            icon.image = UIImage(systemName: "bubble.left.and.bubble.right.fill")
            title.text = Strings.Empty.offline
            text.text = Strings.Empty.offlineText
        // The calls tab (CallsListController) when it has nothing to list.
        case .calls:
            icon.image = UIImage(systemName: "phone.fill")
            title.text = Strings.Empty.noCalls
            text.text = Strings.Empty.noCallsText
        case .missedCalls:
            icon.image = UIImage(systemName: "phone.arrow.down.left.fill")
            title.text = Strings.Empty.noMissed
            text.text = Strings.Empty.noMissedText
        // «Сообщества» (CommunitiesListController) before the first one.
        case .communities:
            icon.image = PairxGlyph.uiImage("pairx.communities", pointSize: 34)
            title.text = Strings.Empty.communitiesTitle
            text.text = Strings.Empty.communitiesText
        }
        action.configuration?.title = kind == .communities ? Strings.Empty.createCommunity : kind == .offline ? Strings.Common.retry : Strings.Chat.newChat
        // Only the list's card has a button: it takes touches, and VoiceOver reads its parts, the button among them.
        let acts = kind == .chats || kind == .offline || kind == .communities
        action.isHidden = !acts
        isUserInteractionEnabled = acts
        isAccessibilityElement = !acts
        accessibilityLabel = [title.text, text.text].compactMap { $0 }.joined(separator: ". ")
        setNeedsLayout()
    }

    private func showBird(_ on: Bool) {
        bird.isHidden = !on
        icon.isHidden = on
    }

    /// The card's size for the room it is given: at most 280 points wide, as tall as its text. Where the card would not fit
    /// in `room` with the bird — above the keyboard, on the largest text — the bird gives way to the symbol, so that the text
    /// and the button stay on screen, and comes back with the room.
    func fittingSize(in width: CGFloat, room: CGFloat = .greatestFiniteMagnitude) -> CGSize {
        let size = measure(width)
        guard animated else { return size }
        let shown = !bird.isHidden
        let withBird = size.height + (shown ? 0 : PairxAnimation.side - icon.intrinsicContentSize.height)
        guard (withBird <= room) != shown else { return size }
        showBird(!shown)
        return measure(width)
    }

    private func measure(_ width: CGFloat) -> CGSize {
        let cardWidth = min(280, width - 48)
        let height = stack.systemLayoutSizeFitting(CGSize(width: cardWidth - 40, height: 0),
                                                   withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        let button = action.isHidden ? 0 : Self.actionGap + action.intrinsicContentSize.height
        return CGSize(width: cardWidth, height: ceil(height + button) + 40)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        background.frame = bounds
        let inner = bounds.insetBy(dx: 20, dy: 20)
        guard !action.isHidden else { stack.frame = inner; return }
        let button = action.intrinsicContentSize
        action.frame = CGRect(x: bounds.midX - button.width / 2, y: inner.maxY - button.height, width: button.width, height: button.height)
        stack.frame = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: action.frame.minY - Self.actionGap - inner.minY)
    }
}
