import Combine
import UIKit

/// «Совместная работа» in a chat: a message that is a link of
/// «Файлы» alone (`https://zeyt.org/f/<share>/<node>`) is drawn as a card, the Mac's FilesCardView. The link carries no
/// name or picture: this iPhone says what it is with its own key. With access — the kind's icon, the name in one line cut
/// in the middle, «Папка · 12 файлов · Правка»; an invitation not answered yet — «Приглашение · Правка», opening takes
/// it; without access — the file icon at 40 %, «Файл в Zeyt», «Нет доступа · Вера» and a quiet «Запросить доступ». The
/// width does not change between them; the height follows the content (the designer, 05.12): the time sits at the
/// bottom right beside the second line when both fit, else in a row of its own — with «Запросить доступ» when there is
/// one. No lock. In a group another's card stands past the authors' avatar column as their bubbles do,
/// with the author's name over the first of a run and the avatar by the last (the card at the screen's
/// edge, out of line and nameless, left it unclear who had sent it).
final class ChatDriveCell: UICollectionViewCell {
    static let reuseId = "ChatDriveCell"
    /// The chat runs the demonstration: the cards read the demonstration's «Файлы» (ChatRuntime sets it).
    static var preview = false
    static let width: CGFloat = 272
    private static let inset: CGFloat = 12
    /// The bubbles' own margin from the screen's edge, so the card lines up with them.
    private static var side: CGFloat { ChatMessageCell.cellMarginH }
    private static let icon: CGFloat = 40
    private static let askHeight: CGFloat = 28

    @MainActor struct Fonts {
        let name = ChatMessageCell.scaled(.systemFont(ofSize: 15, weight: .semibold), .subheadline)
        let line = ChatMessageCell.scaled(.systemFont(ofSize: 13), .footnote)
        let ask = ChatMessageCell.scaled(.systemFont(ofSize: 13, weight: .semibold), .footnote)
        let time = ChatMessageCell.scaled(.systemFont(ofSize: 12), .caption1)
    }
    private(set) static var fonts = Fonts()
    private static var fontGeneration = 0
    private var appliedFontGeneration = -1
    static func refreshFonts() { fonts = Fonts(); fontGeneration += 1 }
    private static var timeHeight: CGFloat { ChatMessageCell.grown(16, fonts.time, from: 12) }
    private static var textHeight: CGFloat { fonts.name.lineHeight.rounded(.up) + 2 + fonts.line.lineHeight.rounded(.up) }
    private static var headerHeight: CGFloat { max(icon, textHeight) }
    private static var authorHeight: CGFloat { ChatMessageCell.senderFont.lineHeight.rounded(.up) }
    /// Where the header starts: under the author's name in a group, as a bubble's first line, else at the inset.
    private static func top(named: Bool) -> CGFloat { named ? 10 + authorHeight + 6 : inset }

    /// The time's own row: «Запросить доступ» on the left and the time on the right, or the time alone.
    private static func rowHeight(asks: Bool) -> CGFloat { asks ? max(timeHeight, askHeight) : timeHeight }
    private static func bubbleHeight(timeRow: Bool, asks: Bool, named: Bool) -> CGFloat {
        let top = top(named: named)
        return timeRow ? top + headerHeight + (asks ? 8 : 4) + rowHeight(asks: asks) + (asks ? 8 : 10) : top + headerHeight + inset
    }
    private static var textWidth: CGFloat { width - inset - (inset + icon + 10) }

    /// What the card says now: the second line, and whether it offers «Запросить доступ» (no access, and the shares are
    /// read — until then it does not offer to ask for what may already be there).
    private static func state(_ link: FilesShareLink, preview: Bool) -> (card: FilesChatCard, line: String, asks: Bool) {
        let model = FilesPresentation.shared(preview: preview)
        let card = model.shares.card(link, files: model.store)
        switch card {
        case .open(_, let text, _, _): return (card, text, false)
        case .invited(let invite): return (card, Strings.Files.cardInvited(FilesShareStore.roleTitle(invite.role)), false)
        case .none: return (card, "", !model.shares.loading)
        }
    }

    /// Whether the time needs a row of its own: with the button, or when the second line and the time do not fit side
    /// by side (the line is never cut for the time).
    private static func timeRow(_ now: (card: FilesChatCard, line: String, asks: Bool), time: String, ticks: Bool) -> Bool {
        if now.asks { return true }
        let line = (now.line as NSString).size(withAttributes: [.font: fonts.line]).width
        let stamp = (time as NSString).size(withAttributes: [.font: fonts.time]).width + (ticks ? 18 : 0)
        return ceil(line) + 8 + ceil(stamp) > textWidth
    }

    /// The row's height for what the card says now; `named`: it carries its author's name (another's, the first of a run
    /// in a group).
    static func height(_ link: FilesShareLink, preview: Bool, time: String, ticks: Bool, named: Bool) -> CGFloat {
        let now = state(link, preview: preview)
        return bubbleHeight(timeRow: timeRow(now, time: time, ticks: ticks), asks: now.asks, named: named) + 4
    }

    private let bubble = UIView()
    private let picture = UIImageView()
    private let name = UILabel()
    private let line = UILabel()
    private let ask = UIButton(type: .system)
    private let time = UILabel()
    private let status = UIImageView()
    /// The author's name over the card and their photo by it, in a group (another's card).
    private let author = UILabel()
    private let avatar = UIAvatarView(size: 32)
    private var named = false
    private var avatarColumn = false
    private var senderID = 0
    private var isMine = false
    private var link: FilesShareLink?
    private var sender = ""
    private var preview = false
    private var ink = UIColor.label, muted = UIColor.secondaryLabel
    private var watch: AnyCancellable?
    private var openable = false
    /// Whether the time was measured in a row of its own: when that changes (a button came or went, a longer line),
    /// the chat measures the card again.
    private var timeRow = false
    private var measured: CGFloat = 0
    private var stamp = ""
    var onOpen: ((FilesShareLink) -> Void)?
    var onResize: (() -> Void)?
    var onSenderTap: ((Int) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear; contentView.backgroundColor = .clear
        bubble.layer.cornerRadius = 20; bubble.layer.cornerCurve = .continuous
        contentView.addSubview(bubble)
        picture.contentMode = .scaleAspectFit
        name.lineBreakMode = .byTruncatingMiddle
        line.lineBreakMode = .byTruncatingTail
        ask.layer.cornerRadius = Self.askHeight / 2; ask.layer.cornerCurve = .continuous
        ask.titleLabel?.adjustsFontForContentSizeCategory = false
        ask.backgroundColor = .tertiarySystemFill
        ask.addTarget(self, action: #selector(requestAccess), for: .touchUpInside)
        time.textColor = .secondaryLabel
        status.contentMode = .center
        author.lineBreakMode = .byTruncatingTail
        for v in [author, picture, name, line, ask, time, status] { bubble.addSubview(v) }
        bubble.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        bubble.isAccessibilityElement = true
        bubble.accessibilityTraits = .button
        avatar.isHidden = true
        avatar.isAccessibilityElement = false
        avatar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(avatarTapped)))
        contentView.addSubview(avatar)
    }

    @objc private func avatarTapped() { if senderID != 0 { onSenderTap?(senderID) } }
    required init?(coder: NSCoder) { fatalError() }

    private func applyDynamicFonts() {
        guard appliedFontGeneration != Self.fontGeneration else { return }
        appliedFontGeneration = Self.fontGeneration
        name.font = Self.fonts.name
        line.font = Self.fonts.line
        author.font = ChatMessageCell.senderFont
        ask.titleLabel?.font = Self.fonts.ask
        time.font = Self.fonts.time
    }

    /// `group`: in a group, another's card — its author's colour and id, their photo, and where it stands in their run
    /// (the name over the first, the avatar by the last).
    func configure(link: FilesShareLink, sender: String, preview: Bool, isMine: Bool, bubbleColor: UIColor, textColor: UIColor, mutedColor: UIColor,
                   time stamp: String, status mark: UIImage?, height: CGFloat,
                   group: (color: UIColor, id: Int, avatarURL: String?, first: Bool, last: Bool)? = nil) {
        applyDynamicFonts()
        measured = height
        self.stamp = stamp
        self.link = link; self.sender = sender; self.preview = preview; self.isMine = isMine
        avatarColumn = group != nil && !isMine
        named = avatarColumn && group?.first == true && !sender.isEmpty
        senderID = group?.id ?? 0
        author.isHidden = !named
        author.text = sender
        author.textColor = group?.color
        avatar.isHidden = !(avatarColumn && group?.last == true)
        if !avatar.isHidden { avatar.configure(url: group?.avatarURL, name: sender, colorSeed: senderID) }
        ink = textColor; muted = mutedColor
        bubble.backgroundColor = bubbleColor
        time.text = stamp
        time.textColor = mutedColor
        status.image = mark
        status.isHidden = mark == nil
        // The shares change on their own beat (a name found, an invitation taken): the card follows them.
        let model = FilesPresentation.shared(preview: preview)
        watch = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in DispatchQueue.main.async { self?.paint() } }
        paint()
    }

    private func paint() {
        guard let link else { return }
        let model = FilesPresentation.shared(preview: preview)
        // The shares are read with «Файлы»' screens; a card in a chat asks for them itself, once.
        if model.shares.loading { model.shares.refresh() }
        if model.store.loading { model.store.refresh() }
        let state = Self.state(link, preview: preview)
        let card = state.card
        openable = card != .none
        ask.isHidden = !state.asks
        timeRow = Self.timeRow(state, time: stamp, ticks: !status.isHidden)
        if Self.bubbleHeight(timeRow: timeRow, asks: state.asks, named: named) + 4 != measured { onResize?() }
        name.textColor = ink
        line.textColor = muted
        switch card {
        case .open(let title, let text, let folder, _):
            setIcon(folder ? "type-folder-shared" : "type-" + FilesEntryKind(name: title).rawValue, faded: false)
            name.text = title; line.text = text
        case .invited(let invite):
            setIcon("type-folder-shared", faded: false)
            name.text = invite.name ?? Strings.Files.cardNoAccessTitle
            line.text = Strings.Files.cardInvited(FilesShareStore.roleTitle(invite.role))
        case .none:
            setIcon("type-file", faded: true)
            name.text = Strings.Files.cardNoAccessTitle
            line.text = Strings.Files.cardNoAccess(sender)
            let asked = model.shares.askedAccess.contains(link.share)
            ask.setTitle(asked ? Strings.Files.accessAsked : Strings.Files.askAccess, for: .normal)
            ask.setTitleColor(asked ? muted : ink, for: .normal)
            ask.isEnabled = !asked
        }
        bubble.accessibilityLabel = [named ? sender : nil, name.text, line.text].compactMap { $0 }.joined(separator: ", ")
        bubble.accessibilityHint = openable ? nil : (ask.isEnabled ? Strings.Files.askAccess : nil)
        accessibilityElements = ask.isHidden ? [bubble] : [bubble, ask]
        setNeedsLayout()
    }

    private func setIcon(_ asset: String, faded: Bool) {
        picture.image = UIImage(named: asset)?.withRenderingMode(.alwaysTemplate)
        picture.tintColor = ink
        picture.alpha = faded ? 0.4 : 1
    }

    @objc private func tapped() {
        guard openable, let link else { return }
        onOpen?(link)
    }

    @objc private func requestAccess() {
        guard let link else { return }
        let model = FilesPresentation.shared(preview: preview)
        ask.isEnabled = false
        Task { @MainActor [weak self] in
            if await model.shares.requestAccess(link.share) == false { self?.ask.isEnabled = true }
            self?.paint()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = Self.width, inset = Self.inset, header = Self.headerHeight, head = Self.top(named: named)
        author.frame = CGRect(x: inset, y: 10, width: width - inset * 2, height: Self.authorHeight)
        picture.frame = CGRect(x: inset, y: head + (header - Self.icon) / 2, width: Self.icon, height: Self.icon)
        let textX = picture.frame.maxX + 10
        let textWidth = max(0, width - inset - textX)
        let nameHeight = Self.fonts.name.lineHeight.rounded(.up), lineHeight = Self.fonts.line.lineHeight.rounded(.up)
        let top = head + (header - Self.textHeight) / 2
        let timeHeight = Self.timeHeight
        time.sizeToFit()
        let statusWidth: CGFloat = status.isHidden ? 0 : 18
        let timeWidth = time.bounds.width + statusWidth
        let asks = !ask.isHidden
        let rowY = head + header + (asks ? 8 : 4), row = Self.rowHeight(asks: asks)
        // With the button the time is in its row; without it, at the bottom right, the second line ending before it.
        let timeY = timeRow ? rowY + row - timeHeight : top + nameHeight + 2 + lineHeight - timeHeight
        name.frame = CGRect(x: textX, y: top, width: textWidth, height: nameHeight)
        line.frame = CGRect(x: textX, y: name.frame.maxY + 2, width: timeRow ? textWidth : max(0, textWidth - timeWidth - 8), height: lineHeight)
        time.frame = CGRect(x: width - 12 - statusWidth - time.bounds.width, y: timeY, width: time.bounds.width, height: timeHeight)
        status.frame = CGRect(x: width - 12 - 16, y: timeY + (timeHeight - 16) / 2, width: 16, height: 16)
        let askWidth = min(ceil(ask.titleLabel?.intrinsicContentSize.width ?? 0) + 28, time.frame.minX - 8 - textX)
        ask.frame = CGRect(x: textX, y: rowY + (row - Self.askHeight) / 2, width: max(0, askWidth), height: Self.askHeight)
        // Past the avatar column in a group, as the bubbles stand, and the avatar by the card's foot as by theirs.
        let x = isMine ? bounds.width - Self.side - width : Self.side + (avatarColumn ? ChatMessageCell.groupAvatarColumn : 0)
        bubble.frame = CGRect(x: x, y: 2, width: width, height: Self.bubbleHeight(timeRow: timeRow, asks: asks, named: named))
        avatar.frame = CGRect(x: bubble.frame.minX - ChatMessageCell.groupAvatarColumn, y: bubble.frame.maxY - 32, width: 32, height: 32)
    }


    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        // The capsule is small: its touch area reaches 44 pt high around it.
        if !ask.isHidden {
            let inBubble = convert(point, to: bubble)
            if ask.frame.insetBy(dx: -6, dy: -8).contains(inBubble), ask.isEnabled { return ask }
        }
        return super.hitTest(point, with: event)
    }

    /// The card lifted by the message menu on a long press, as an invitation's card is.
    var contextMenuPressView: UIView { bubble }

    func contextMenuSnapshot() -> (view: UIView, frame: CGRect)? {
        guard let window, let snap = bubble.snapshotView(afterScreenUpdates: false) else { return nil }
        return (snap, bubble.convert(bubble.bounds, to: window))
    }
}
