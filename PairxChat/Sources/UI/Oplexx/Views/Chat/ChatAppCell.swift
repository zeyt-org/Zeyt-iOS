import UIKit

/// Pairx: an app in a chat, drawn:
/// a bubble with the app's square, its name, the «Код пользователя» mark that says it is not Pairx (an official app of
/// Pairx, by the service's list, gets Pairx's blue check instead), and «Открыть». Under the name the app's live card
/// («Счёт 3:2») and who of the others is in it now; my turn makes the button «Ваш ход». The whole card opens it. `height(...)` measures exactly as it lays out.
final class ChatAppCell: UICollectionViewCell {
    static let reuseId = "ChatAppCell"

    private static let inset = UIEdgeInsets(top: 10, left: 12, bottom: 8, right: 12)
    private static let side: CGFloat = 8
    private static let avatarSpace: CGFloat = 44

    // MARK: - Fonts (shared with height(...))

    /// The fonts follow the text size setting as the message bubbles' do (ChatMessageCell.scaled); the icon grows with
    /// the name and mark beside it, the button and lines with their text: at the default size the card is as it was.
    @MainActor struct Fonts {
        let sender = ChatMessageCell.scaled(.systemFont(ofSize: 14, weight: .semibold), .subheadline)
        let icon = ChatMessageCell.scaled(.systemFont(ofSize: 20, weight: .semibold), .title3)
        let name = ChatMessageCell.scaled(.systemFont(ofSize: 16, weight: .semibold), .callout)
        let mark = ChatMessageCell.scaled(.systemFont(ofSize: 13), .footnote)
        let official = ChatMessageCell.scaled(.systemFont(ofSize: 13, weight: .semibold), .footnote)
        let button = ChatMessageCell.scaled(.systemFont(ofSize: 15, weight: .semibold), .subheadline)
        let line = ChatMessageCell.scaled(.systemFont(ofSize: 15), .subheadline)
        let present = ChatMessageCell.scaled(.systemFont(ofSize: 14), .footnote)
        let time = ChatMessageCell.scaled(.systemFont(ofSize: 12), .caption1)
    }
    private(set) static var fonts = Fonts()
    /// Which fonts the labels of a cell wear: a cell configured after a change of the setting takes the new ones.
    private static var fontGeneration = 0
    private var appliedFontGeneration = -1
    /// The text size setting changed: the chat measures and configures its cells anew (ChatCollectionViewController).
    static func refreshFonts() { fonts = Fonts(); fontGeneration += 1 }
    private static var senderHeight: CGFloat { ChatMessageCell.grown(18, fonts.sender, from: 14) }
    private static var iconSize: CGFloat { ChatMessageCell.grown(44, fonts.name, from: 16) }
    private static var buttonHeight: CGFloat { ChatMessageCell.grown(38, fonts.button, from: 15) }
    private static var timeHeight: CGFloat { ChatMessageCell.grown(16, fonts.time, from: 12) }

    private let bubble = UIControl()
    private let sender = UILabel()
    private let icon = UILabel()
    private let name = UILabel()
    private let mark = UILabel()
    private let open = UIButton(type: .system)
    /// The live card's line, set by the app.
    private let line = UILabel()
    /// «В приложении: Анна и Пётр».
    private let present = UILabel()
    private var lineText: String?
    private var presentText: String?
    private var accent = UIColor.pairxAccent
    private var myTurn = false
    private let time = UILabel()
    private let status = UIImageView()
    /// The author's photo beside an incoming card in a group, as the message bubbles show it: on the last message of a
    /// run, and a tap opens their profile.
    private let avatar = UIAvatarView(size: 32)
    /// The author's chat id, for the tap on their photo.
    private var senderID = 0
    var onSenderTap: ((Int) -> Void)?
    private var isMine = false
    private var isGroup = false
    private var showsSender = false
    private var appID = ""
    private var appName = ""
    private var mutedColor = UIColor.secondaryLabel
    private var textColor = UIColor.label
    private(set) var messageId = 0
    var onOpen: ((Int) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear; contentView.backgroundColor = .clear
        bubble.layer.cornerRadius = 18; bubble.layer.cornerCurve = .continuous
        bubble.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        contentView.addSubview(bubble)
        for view in [sender, icon, name, mark, line, present, time] as [UIView] { view.isUserInteractionEnabled = false; bubble.addSubview(view) }
        line.numberOfLines = 2; present.numberOfLines = 2
        bubble.addSubview(status); status.contentMode = .center; status.isUserInteractionEnabled = false
        icon.textColor = .white; icon.textAlignment = .center
        icon.backgroundColor = .pairxAccent; icon.layer.cornerCurve = .continuous; icon.clipsToBounds = true
        name.textColor = .label; name.numberOfLines = 2
        mark.textColor = .secondaryLabel
        time.textColor = .secondaryLabel
        // A system glass capsule, as the chat's other buttons (a tinted capsule before iOS 26).
        var config: UIButton.Configuration
        if #available(iOS 26.0, *) { config = .glass() } else { config = .tinted(); config.baseBackgroundColor = .pairxAccent }
        config.cornerStyle = .capsule
        config.baseForegroundColor = .pairxAccent
        open.configuration = config
        open.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        bubble.addSubview(open)
        avatar.isAccessibilityElement = false
        avatar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(senderTapped)))
        contentView.addSubview(avatar)
        isAccessibilityElement = false
        NotificationCenter.default.addObserver(self, selector: #selector(officialChanged), name: AppsRuntime.officialChanged, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func senderTapped() { if senderID != 0 { onSenderTap?(senderID) } }

    @objc private func officialChanged() { updateMark() }

    private func applyDynamicFonts() {
        guard appliedFontGeneration != Self.fontGeneration else { return }
        appliedFontGeneration = Self.fontGeneration
        sender.font = Self.fonts.sender
        icon.font = Self.fonts.icon
        name.font = Self.fonts.name
        // Before updateMark: the space after the seal takes the label's font.
        mark.font = Self.fonts.mark
        line.font = Self.fonts.line
        present.font = Self.fonts.present
        time.font = Self.fonts.time
        let font = Self.fonts.button
        open.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes; attributes.font = font; return attributes
        }
    }

    /// «Pairx» with the blue check for an official app, «Код пользователя» for everyone else's code.
    private func updateMark() {
        if AppsRuntime.shared.isOfficial(appID) {
            let text = NSMutableAttributedString()
            if let seal = UIImage(systemName: "checkmark.seal.fill")?.withTintColor(.systemBlue, renderingMode: .alwaysOriginal) {
                let attachment = NSTextAttachment(image: seal)
                let size = ChatMessageCell.grown(14, Self.fonts.official, from: 13)
                attachment.bounds = CGRect(x: 0, y: -ChatMessageCell.grown(2, Self.fonts.official, from: 13), width: size, height: size)
                text.append(NSAttributedString(attachment: attachment))
                text.append(NSAttributedString(string: " "))
            }
            text.append(NSAttributedString(string: Brand.app, attributes: [.font: Self.fonts.official, .foregroundColor: textColor]))
            mark.attributedText = text
            open.accessibilityLabel = openLabel(Strings.AppCard.official)
        } else {
            mark.attributedText = TextIcon.line("chevron.left.forwardslash.chevron.right", Strings.AppCard.userCode, font: Self.fonts.mark, color: mutedColor)
            open.accessibilityLabel = openLabel(Strings.AppCard.userCodeLower)
        }
    }

    /// What VoiceOver reads on the button: whose turn, the card's line and who is in it, and whose code it is.
    private func openLabel(_ origin: String) -> String {
        (myTurn ? Strings.AppCard.yourTurnIn(appName) : Strings.AppCard.openApp(appName))
            + (lineText.map { ", \($0)" } ?? "") + (presentText.map { ", \($0)" } ?? "") + ", " + origin
    }

    /// Colours come from the chat's theme, as the bubble's do: Pairx's theme may differ from the system's.
    func configure(messageId: Int, app: AppRef, isMine: Bool, isGroup: Bool, senderName: String?, senderColor: UIColor, time text: String, bubbleColor: UIColor,
                   textColor: UIColor, mutedColor: UIColor, accent: UIColor, status image: UIImage?, senderId: Int = 0, avatarURL: String? = nil,
                   lastInRun: Bool = true) {
        applyDynamicFonts()
        self.messageId = messageId; self.isMine = isMine; self.isGroup = isGroup
        showsSender = senderName != nil && isGroup && !isMine
        avatar.isHidden = !showsSender || !lastInRun
        senderID = senderId
        if !avatar.isHidden { avatar.configure(url: avatarURL, name: senderName ?? "", colorSeed: senderId) }
        bubble.backgroundColor = bubbleColor
        name.textColor = textColor; mark.textColor = mutedColor; time.textColor = mutedColor
        // The app's colour by its name, as its icon in the catalog (AppIconView).
        icon.backgroundColor = UIAvatarView.paletteGradient(forSeed: UIAvatarView.colorSeed(id: nil, name: app.name)).bottom
        sender.text = senderName; sender.textColor = senderColor; sender.isHidden = !showsSender
        icon.text = String(app.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased()
        name.text = app.name
        appID = app.id; appName = app.name; self.mutedColor = mutedColor; self.textColor = textColor; self.accent = accent
        // Still on its way: the server has no message to vouch for yet.
        let sending = messageId < 0
        let card = app.card.flatMap { $0.isEmpty ? nil : $0 }
        lineText = card?.text; presentText = AppPresence.line(app.present)
        line.text = lineText; line.textColor = textColor; line.isHidden = lineText == nil
        present.text = presentText; present.textColor = mutedColor; present.isHidden = presentText == nil
        // My turn: the button says so, as «Your move» in iMessage games, and is filled.
        myTurn = !sending && card?.your_turn == true
        updateMark()
        time.text = text
        status.image = isMine ? image : nil
        status.isHidden = status.image == nil
        styleButton()
        open.configuration?.title = sending ? Strings.AppCard.sending : myTurn ? Strings.AppCard.yourTurn : Strings.Common.open
        open.isEnabled = !sending
        bubble.isEnabled = !sending
        bubble.isAccessibilityElement = false
        accessibilityElements = [name, open]
        line.isAccessibilityElement = false; present.isAccessibilityElement = false
        setNeedsLayout()
    }

    /// «Открыть» is a glass capsule in the accent; «Ваш ход» the filled accent one, its text readable on the fill in both themes.
    private func styleButton() {
        var config: UIButton.Configuration
        if myTurn {
            // A filled capsule, not glass: it sits on the card, and glass recolours its text away from white.
            config = .filled()
            config.baseBackgroundColor = .pairxAccentFill
            config.baseForegroundColor = .pairxOnAccentFill
            config.cornerStyle = .capsule
        } else {
            if #available(iOS 26.0, *) { config = .glass() } else { config = .tinted(); config.baseBackgroundColor = accent }
            config.baseForegroundColor = accent
            config.cornerStyle = .capsule
        }
        let font = Self.fonts.button, color: UIColor = myTurn ? .pairxOnAccentFill : accent
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes; attributes.font = font; attributes.foregroundColor = color; return attributes
        }
        open.configuration = config
    }

    @objc private func tapped() { if messageId > 0 { onOpen?(messageId) } }

    /// Wider with a larger text, up to a text bubble's width, so the grown icon leaves the name and mark their room.
    private static func bubbleWidth(_ width: CGFloat, isGroup: Bool, isMine: Bool) -> CGFloat {
        min(width - side * 2 - (isGroup && !isMine ? avatarSpace : 0) - 40, max(280, ChatMessageCell.grown(280, fonts.name, from: 16)))
    }

    /// The icon and, beside it, the name in up to two lines with the mark under it. With a one-line name, as at the
    /// default size: the name at 3 pt and the mark at 24 pt beside a 44 pt icon, grown with the text.
    private struct Header { let nameTop, nameHeight, markTop, markHeight, height: CGFloat }
    /// Measures a name as the card's label draws it.
    private static let nameSizer: UILabel = { let label = UILabel(); label.numberOfLines = 2; return label }()
    private static func header(name text: String, inner: CGFloat) -> Header {
        let fonts = Self.fonts, line = ChatMessageCell.grown(20, fonts.name, from: 16)
        nameSizer.font = fonts.name; nameSizer.text = text
        let measured = ceil(nameSizer.sizeThatFits(CGSize(width: inner - iconSize - 10, height: .greatestFiniteMagnitude)).height)
        let nameHeight = max(line, measured)
        let markTop = ChatMessageCell.grown(24, fonts.name, from: 16) + nameHeight - line
        let markHeight = ChatMessageCell.grown(17, fonts.mark, from: 13)
        return Header(nameTop: ChatMessageCell.grown(3, fonts.name, from: 16), nameHeight: nameHeight, markTop: markTop, markHeight: markHeight,
                      height: max(iconSize, markTop + markHeight))
    }

    static func height(app: AppRef, width: CGFloat, isGroup: Bool, isMine: Bool, showsSender: Bool) -> CGFloat {
        let inner = bubbleWidth(width, isGroup: isGroup, isMine: isMine) - inset.left - inset.right
        let card = app.card.flatMap { $0.isEmpty ? nil : $0 }?.text
        return inset.top + (showsSender ? senderHeight + 2 : 0) + header(name: app.name, inner: inner).height
            + (card.map { 8 + lineHeight($0, fonts.line, inner) } ?? 0) + (AppPresence.line(app.present).map { 6 + lineHeight($0, fonts.present, inner) } ?? 0)
            + 10 + buttonHeight + 4 + timeHeight + inset.bottom + 6
    }

    /// A line under the header: up to two lines of its text.
    private static let lineSizer: UILabel = { let label = UILabel(); label.numberOfLines = 2; return label }()
    private static func lineHeight(_ text: String, _ font: UIFont, _ width: CGFloat) -> CGFloat {
        lineSizer.font = font; lineSizer.text = text
        return ceil(lineSizer.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = Self.bubbleWidth(contentView.bounds.width, isGroup: isGroup, isMine: isMine)
        let inner = width - Self.inset.left - Self.inset.right
        var y = Self.inset.top
        if showsSender { sender.frame = CGRect(x: Self.inset.left, y: y, width: inner, height: Self.senderHeight); y += Self.senderHeight + 2 }
        let iconSize = Self.iconSize, header = Self.header(name: appName, inner: inner)
        icon.frame = CGRect(x: Self.inset.left, y: y, width: iconSize, height: iconSize)
        icon.layer.cornerRadius = (iconSize / 4).rounded()
        let textX = icon.frame.maxX + 10
        name.frame = CGRect(x: textX, y: y + header.nameTop, width: inner - (textX - Self.inset.left), height: header.nameHeight)
        mark.frame = CGRect(x: textX, y: y + header.markTop, width: inner - (textX - Self.inset.left), height: header.markHeight)
        y += header.height
        if let text = lineText {
            let height = Self.lineHeight(text, Self.fonts.line, inner)
            line.frame = CGRect(x: Self.inset.left, y: y + 8, width: inner, height: height); y += 8 + height
        }
        if let text = presentText {
            let height = Self.lineHeight(text, Self.fonts.present, inner)
            present.frame = CGRect(x: Self.inset.left, y: y + 6, width: inner, height: height); y += 6 + height
        }
        y += 10
        open.frame = CGRect(x: Self.inset.left, y: y, width: inner, height: Self.buttonHeight)
        y += Self.buttonHeight + 4
        let timeHeight = Self.timeHeight
        time.sizeToFit()
        let markWidth: CGFloat = status.isHidden ? 0 : (status.image?.size.width ?? 0) + 3
        time.frame = CGRect(x: Self.inset.left + inner - markWidth - time.bounds.width, y: y, width: time.bounds.width, height: timeHeight)
        status.frame = CGRect(x: time.frame.maxX + 3, y: y, width: max(0, markWidth - 3), height: timeHeight)
        y += timeHeight + Self.inset.bottom
        let x = isMine ? contentView.bounds.width - Self.side - width : Self.side + (isGroup ? Self.avatarSpace : 0)
        bubble.frame = CGRect(x: x, y: 3, width: width, height: y)
        avatar.frame = CGRect(x: Self.side + 4, y: bubble.frame.maxY - 32, width: 32, height: 32)
    }

    /// The bubble for the long-press menu, as the other cells give theirs.
    /// Pairx: the message itself (its bubble, sticker or circle); the hold for its menu is taken only on it, not across the row.
    var contextMenuPressView: UIView { bubble }

    func contextMenuSnapshot() -> (view: UIView, frame: CGRect)? {
        guard let window, let snap = bubble.snapshotView(afterScreenUpdates: false) else { return nil }
        return (snap, bubble.convert(bubble.bounds, to: window))
    }
}
