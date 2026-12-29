import UIKit

/// Pairx: an invitation to a community sent to a personal chat, as a card: the
/// community's photo and name, then for the invited person «Закрыть» and «Вступить» until they answer, and for both what
/// was answered. The answer is the server's, so the one who invited sees it too. `height(...)` measures as it lays out.
final class ChatInviteCell: UICollectionViewCell {
    static let reuseId = "ChatInviteCell"
    static let width: CGFloat = 272
    private static let inset: CGFloat = 12
    private static let side: CGFloat = 8
    private static let photo: CGFloat = 52
    private static let buttonHeight: CGFloat = 38

    /// The fonts follow the text size setting as the bubbles' do (ChatMessageCell.scaled).
    @MainActor struct Fonts {
        let title = ChatMessageCell.scaled(.systemFont(ofSize: 16, weight: .semibold), .callout)
        let kind = ChatMessageCell.scaled(.systemFont(ofSize: 13), .footnote)
        let button = ChatMessageCell.scaled(.systemFont(ofSize: 15, weight: .semibold), .subheadline)
        let status = ChatMessageCell.scaled(.systemFont(ofSize: 14, weight: .medium), .subheadline)
        let time = ChatMessageCell.scaled(.systemFont(ofSize: 12), .caption1)
    }
    private(set) static var fonts = Fonts()
    private static var fontGeneration = 0
    private var appliedFontGeneration = -1
    static func refreshFonts() { fonts = Fonts(); fontGeneration += 1 }
    private static var timeHeight: CGFloat { ChatMessageCell.grown(16, fonts.time, from: 12) }
    private static var rowHeight: CGFloat { max(buttonHeight, ChatMessageCell.grown(buttonHeight, fonts.button, from: 15)) }

    /// What the card shows under the community: the two answers, the answer given, or «Открыть» after joining.
    enum State: Equatable {
        case ask(approval: Bool)
        case status(String, symbol: String, tint: UIColor, open: Bool)
    }

    private let bubble = UIView()
    private let avatar = UIAvatarView()
    private let title = UILabel()
    private let kind = UILabel()
    private let decline = UIButton(type: .system)
    private let accept = UIButton(type: .system)
    private let statusIcon = UIImageView()
    private let statusLabel = UILabel()
    private let open = UIButton(type: .system)
    private let time = UILabel()
    private let status = UIImageView()
    private var isMine = false
    private var state: State = .ask(approval: false)
    /// The message shown, and the one whose answer is on its way: both buttons wait, the chosen one with a spinner,
    /// until the answer comes back (or a few seconds pass without one).
    private var messageID = ""
    private static var answering: [String: (join: Bool, at: Date)] = [:]
    private let spinner = UIActivityIndicatorView(style: .medium)
    var onAnswer: ((Bool) -> Void)?
    var onOpen: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear; contentView.backgroundColor = .clear
        bubble.layer.cornerRadius = 20; bubble.layer.cornerCurve = .continuous
        contentView.addSubview(bubble)
        avatar.avatarSize = Self.photo
        avatar.cornerFraction = 0.3
        avatar.isUserInteractionEnabled = false
        title.numberOfLines = 2; title.textColor = .label
        kind.textColor = .secondaryLabel; kind.text = Strings.SpaceInvite.cardKind
        for button in [decline, accept, open] {
            button.layer.cornerRadius = 12; button.layer.cornerCurve = .continuous
            button.titleLabel?.adjustsFontForContentSizeCategory = false
        }
        decline.setTitle(Strings.SpaceInvite.close, for: .normal)
        decline.setTitleColor(.label, for: .normal)
        decline.backgroundColor = .tertiarySystemFill
        accept.setTitleColor(.pairxOnAccentFill, for: .normal)
        open.setTitle(Strings.SpaceInvite.open, for: .normal)
        decline.addTarget(self, action: #selector(declined), for: .touchUpInside)
        accept.addTarget(self, action: #selector(accepted), for: .touchUpInside)
        open.addTarget(self, action: #selector(opened), for: .touchUpInside)
        statusIcon.contentMode = .scaleAspectFit
        time.textColor = .secondaryLabel
        status.contentMode = .center
        for v in [avatar, title, kind, decline, accept, statusIcon, statusLabel, open, time, status] { bubble.addSubview(v) }
        spinner.hidesWhenStopped = true
        bubble.addSubview(spinner)
        NotificationCenter.default.addObserver(self, selector: #selector(answerDidFail(_:)), name: Self.failed, object: nil)
        isAccessibilityElement = false
    }
    required init?(coder: NSCoder) { fatalError() }

    private func applyDynamicFonts() {
        guard appliedFontGeneration != Self.fontGeneration else { return }
        appliedFontGeneration = Self.fontGeneration
        title.font = Self.fonts.title
        kind.font = Self.fonts.kind
        for button in [decline, accept, open] { button.titleLabel?.font = Self.fonts.button }
        statusLabel.font = Self.fonts.status
        time.font = Self.fonts.time
    }

    /// What the reader sees on an invitation: they are the one invited or the one who invited.
    static func state(_ invite: SpaceInviteInfo, mine: Bool, approval: Bool = false) -> State {
        switch (invite.answer, mine) {
        case (nil, false): return .ask(approval: approval)
        case (nil, true): return .status(Strings.SpaceInvite.waiting, symbol: "clock", tint: .secondaryLabel, open: false)
        case ("joined", false): return .status(Strings.SpaceInvite.joined, symbol: "checkmark.circle.fill", tint: .systemGreen, open: true)
        case ("joined", true): return .status(Strings.SpaceInvite.peerJoined, symbol: "checkmark.circle.fill", tint: .systemGreen, open: false)
        case ("requested", false): return .status(Strings.SpaceInvite.requested, symbol: "hourglass", tint: .secondaryLabel, open: false)
        case ("requested", true): return .status(Strings.SpaceInvite.peerRequested, symbol: "hourglass", tint: .secondaryLabel, open: false)
        case (_, false): return .status(Strings.SpaceInvite.declined, symbol: "xmark.circle", tint: .secondaryLabel, open: false)
        case (_, true): return .status(Strings.SpaceInvite.peerDeclined, symbol: "xmark.circle", tint: .secondaryLabel, open: false)
        }
    }

    private static func titleHeight(_ text: String) -> CGFloat {
        let width = Self.width - inset * 2 - photo - 12
        let bounds = (text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
                                                     attributes: [.font: fonts.title], context: nil)
        return min(bounds.height.rounded(.up), (fonts.title.lineHeight * 2).rounded(.up))
    }
    private static func headerHeight(_ text: String) -> CGFloat {
        max(photo, titleHeight(text) + 2 + fonts.kind.lineHeight.rounded(.up))
    }

    static func height(invite: SpaceInviteInfo) -> CGFloat {
        inset + headerHeight(invite.title) + 12 + rowHeight + 6 + timeHeight + 8 + 4
    }

    func configure(messageID: String, invite: SpaceInviteInfo, photo: String?, state: State, isMine: Bool, accent: UIColor, bubbleColor: UIColor,
                   time stamp: String, status mark: UIImage?) {
        applyDynamicFonts()
        self.messageID = messageID
        if case .status = state { Self.answering[messageID] = nil }
        self.isMine = isMine
        self.state = state
        bubble.backgroundColor = bubbleColor
        avatar.configure(url: photo, name: invite.title, colorSeed: Int(invite.space_id))
        title.text = invite.title
        // The app's filled accent, as its other main buttons; its words and spinner take `pairxOnAccentFill`.
        accept.backgroundColor = .pairxAccentFill
        open.setTitleColor(accent, for: .normal)
        open.backgroundColor = accent.withAlphaComponent(0.14)
        switch state {
        case .ask(let approval):
            accept.setTitle(approval ? Strings.SpaceInvite.ask : Strings.SpaceInvite.join, for: .normal)
            for v in [decline, accept] as [UIView] { v.isHidden = false }
            for v in [statusIcon, statusLabel, open] as [UIView] { v.isHidden = true }
        case let .status(text, symbol, tint, canOpen):
            for v in [decline, accept] as [UIView] { v.isHidden = true }
            statusIcon.isHidden = false; statusLabel.isHidden = false
            statusIcon.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(font: Self.fonts.status))
            statusIcon.tintColor = tint
            statusLabel.text = text
            statusLabel.textColor = tint == .secondaryLabel ? .secondaryLabel : .label
            open.isHidden = !canOpen
        }
        time.text = stamp
        status.image = mark
        status.isHidden = mark == nil
        accessibilityElements = [title, decline, accept, statusLabel, open].filter { !$0.isHidden }
        showAnswering()
        setNeedsLayout()
    }

    /// While an answer of this card is on its way: no second tap, a spinner on the chosen button.
    private func showAnswering() {
        if let pending = Self.answering[messageID], Date().timeIntervalSince(pending.at) > 10 { Self.answering[messageID] = nil }
        let pending = Self.answering[messageID]
        for button in [decline, accept] { button.isEnabled = pending == nil; button.alpha = pending == nil ? 1 : 0.55 }
        // The chosen button's words give way to the spinner; the other keeps its own.
        decline.setTitleColor(pending?.join == false ? .clear : .label, for: .disabled)
        accept.setTitleColor(pending?.join == true ? .clear : .pairxOnAccentFill, for: .disabled)
        if let pending, case .ask = state {
            let button = pending.join ? accept : decline
            spinner.color = pending.join ? .pairxOnAccentFill : .label
            spinner.center = button.center
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
    }
    private func answer(_ join: Bool) {
        guard Self.answering[messageID] == nil else { return }
        Self.answering[messageID] = (join, Date())
        showAnswering()
        onAnswer?(join)
        // Without an answer (no connection, an error shown) the card takes taps again.
        let id = messageID
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.messageID == id else { return }
            self.showAnswering()
        }
    }
    /// The answer failed: the card takes taps again at once.
    private static let failed = Notification.Name("ChatInviteCell.answerFailed")
    static func answerFailed(_ messageID: String) {
        answering[messageID] = nil
        NotificationCenter.default.post(name: failed, object: messageID)
    }
    @objc private func answerDidFail(_ note: Notification) {
        if note.object as? String == messageID { showAnswering() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = Self.width, inset = Self.inset
        let header = Self.headerHeight(title.text ?? "")
        avatar.frame = CGRect(x: inset, y: inset + (header - Self.photo) / 2, width: Self.photo, height: Self.photo)
        let textX = avatar.frame.maxX + 12, textWidth = width - textX - inset
        let titleHeight = Self.titleHeight(title.text ?? "")
        let kindHeight = Self.fonts.kind.lineHeight.rounded(.up)
        let textTop = inset + (header - titleHeight - 2 - kindHeight) / 2
        title.frame = CGRect(x: textX, y: textTop, width: textWidth, height: titleHeight)
        kind.frame = CGRect(x: textX, y: title.frame.maxY + 2, width: textWidth, height: kindHeight)
        let rowY = inset + header + 12, row = Self.rowHeight
        let half = (width - inset * 2 - 8) / 2
        decline.frame = CGRect(x: inset, y: rowY, width: half, height: row)
        accept.frame = CGRect(x: inset + half + 8, y: rowY, width: half, height: row)
        if spinner.isAnimating, let pending = Self.answering[messageID] { spinner.center = (pending.join ? accept : decline).center }
        let iconSide = Self.fonts.status.lineHeight.rounded(.up)
        statusIcon.frame = CGRect(x: inset + 2, y: rowY + (row - iconSide) / 2, width: iconSide, height: iconSide)
        let openWidth: CGFloat = open.isHidden ? 0 : max(84, (open.titleLabel?.intrinsicContentSize.width ?? 0) + 28)
        open.frame = CGRect(x: width - inset - openWidth, y: rowY, width: openWidth, height: row)
        let labelX = statusIcon.frame.maxX + 6
        statusLabel.frame = CGRect(x: labelX, y: rowY, width: (open.isHidden ? width - inset : open.frame.minX - 8) - labelX, height: row)
        let timeY = rowY + row + 6, timeHeight = Self.timeHeight
        time.sizeToFit()
        let statusWidth: CGFloat = status.isHidden ? 0 : 18
        time.frame = CGRect(x: width - 12 - statusWidth - time.bounds.width, y: timeY, width: time.bounds.width, height: timeHeight)
        status.frame = CGRect(x: width - 12 - 16, y: timeY + (timeHeight - 16) / 2, width: 16, height: 16)
        let x = isMine ? bounds.width - Self.side - width : Self.side
        bubble.frame = CGRect(x: x, y: 2, width: width, height: timeY + timeHeight + 8)
    }

    @objc private func declined() { answer(false) }
    @objc private func accepted() { answer(true) }
    @objc private func opened() { onOpen?() }

    /// The card lifted by the message menu on a long press, as a poll or a story card is.
    var contextMenuPressView: UIView { bubble }

    func contextMenuSnapshot() -> (view: UIView, frame: CGRect)? {
        guard let window, let snap = bubble.snapshotView(afterScreenUpdates: false) else { return nil }
        return (snap, bubble.convert(bubble.bounds, to: window))
    }
}
