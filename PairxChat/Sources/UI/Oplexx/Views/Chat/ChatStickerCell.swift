import UIKit

/// Pairx: a sticker: no bubble, the animation at 160 points, played
/// while it is on screen; the reply it answers in a small plate over it, the time and the marks in a plate under its
/// corner, the reactions under it as the same chips a bubble has (tapped to put or take back, with the same motion). A
/// sticker the app does not carry is its emoji in a plate. `height(...)` measures exactly as it lays out.
final class ChatStickerCell: UICollectionViewCell, UIGestureRecognizerDelegate {
    static let reuseId = "ChatStickerCell"
    static let side: CGFloat = 160
    private static let margin: CGFloat = 8

    @MainActor struct Fonts {
        let sender = ChatMessageCell.scaled(.systemFont(ofSize: 14, weight: .semibold), .subheadline)
        let reply = ChatMessageCell.scaled(.systemFont(ofSize: 13), .footnote)
        let time = ChatMessageCell.scaled(.systemFont(ofSize: 12), .caption1)
    }
    private(set) static var fonts = Fonts()
    private static var fontGeneration = 0
    private var appliedFontGeneration = -1
    static func refreshFonts() { fonts = Fonts(); fontGeneration += 1 }
    private static var senderHeight: CGFloat { ChatMessageCell.grown(18, fonts.sender, from: 14) }
    private static var replyHeight: CGFloat { ChatMessageCell.grown(38, fonts.reply, from: 13) }
    private static var plateHeight: CGFloat { ChatMessageCell.grown(20, fonts.time, from: 12) }
    private static let reactionsGap: CGFloat = 4

    private let sender = UILabel()
    private let replyPlate = UIView()
    private let replyBar = UIView()
    private let replyName = UILabel()
    private let replyText = UILabel()
    private let sticker: StickerView = { let view = StickerView(); view.place = .chat; return view }()
    private let plate = UIView()
    private let time = UILabel()
    private let status = UIImageView()
    private let unsent = UIImageView(image: UIImage(systemName: "exclamationmark.circle.fill"))
    /// In a group, another's sticker stands past the authors' avatar column, as their bubbles do, with the avatar by
    /// the last message of their run (ChatMessageCell.groupAvatarColumn).
    private let senderAvatar = UIAvatarView()
    private var avatarColumn = false
    private var senderID = 0
    var onSenderTap: ((Int) -> Void)?
    /// The chips of the reactions, rebuilt on each configuration (as ChatMessageCell's).
    private var chips: [ChatReactionChip] = []
    /// The reactions this cell drew last, to see them change.
    private var shownReactions: (id: Int, counts: [String: Int], mine: Set<String>)?
    private(set) var messageId = 0
    private var isMine = false
    private var showsSender = false
    private var hasReply = false
    var onTap: (() -> Void)?
    var onReplyTap: (() -> Void)?
    /// A chip tapped: its emoji, to put or take back.
    var onReactionTap: ((String) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear; contentView.backgroundColor = .clear
        replyPlate.layer.cornerRadius = 10; replyPlate.layer.cornerCurve = .continuous
        replyBar.layer.cornerRadius = 1.5
        replyName.lineBreakMode = .byTruncatingTail
        replyText.lineBreakMode = .byTruncatingTail
        for v in [replyBar, replyName, replyText] { replyPlate.addSubview(v) }
        plate.layer.cornerRadius = 10; plate.layer.cornerCurve = .continuous
        status.contentMode = .center
        unsent.tintColor = .systemRed
        for v in [time, status] { plate.addSubview(v) }
        for v in [sender, replyPlate, sticker, plate, unsent] { contentView.addSubview(v) }
        senderAvatar.avatarSize = 32
        senderAvatar.isHidden = true
        senderAvatar.isAccessibilityElement = false
        contentView.addSubview(senderAvatar)
        senderAvatar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(avatarTapped)))
        // On the cell, not on the sticker: the chat's long press defers to a subview with a tap of its own (ChatCollectionViewController).
        // It leaves the chips their own taps.
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        addGestureRecognizer(tap)
        replyPlate.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(replyTapped)))
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        sticker.show(nil)
        onReactionTap = nil
    }

    private func applyDynamicFonts() {
        guard appliedFontGeneration != Self.fontGeneration else { return }
        appliedFontGeneration = Self.fontGeneration
        sender.font = Self.fonts.sender
        replyName.font = Self.fonts.reply.withWeight(.semibold)
        replyText.font = Self.fonts.reply
        time.font = Self.fonts.time
    }

    /// The chips under a sticker, in rows within the widest bubble as under one.
    private static func chipsWidth(_ width: CGFloat) -> CGFloat { ChatMessageCell.maxBubbleWidth(width) }

    static func height(showsSender: Bool, hasReply: Bool, reactions: [ReactionSummary], width: CGFloat) -> CGFloat {
        let chips = ChatReactionChip.layout(reactions, maxWidth: chipsWidth(width), trailing: false).size.height
        return margin / 2 + (showsSender ? senderHeight + 2 : 0) + (hasReply ? replyHeight + 4 : 0) + side + (chips > 0 ? chips + reactionsGap : 0) + margin / 2
    }

    func configure(messageId id: Int, sticker ref: StickerRef, isMine: Bool, showsSender: Bool, senderName: String?, senderColor: UIColor, reply: ChatReplyInfo?,
                   accent: UIColor, time stamp: String, status mark: UIImage?, unsent isUnsent: Bool, reactions summary: [ReactionSummary], palette: PairxChatPalette,
                   avatarColumn: Bool = false, showsAvatar: Bool = false, senderID: Int = 0, senderAvatarURL: String? = nil) {
        applyDynamicFonts()
        messageId = id
        self.isMine = isMine
        self.avatarColumn = avatarColumn && !isMine
        self.senderID = senderID
        senderAvatar.isHidden = !(self.avatarColumn && showsAvatar)
        if !senderAvatar.isHidden { senderAvatar.configure(url: senderAvatarURL, name: senderName, colorSeed: senderID) }
        setNeedsLayout()
        self.showsSender = showsSender
        sender.isHidden = !showsSender
        sender.text = senderName
        sender.textColor = senderColor
        hasReply = reply != nil
        replyPlate.isHidden = reply == nil
        replyPlate.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.85)
        replyBar.backgroundColor = accent
        replyName.textColor = accent
        replyName.text = reply?.sender
        replyText.text = reply?.text
        replyText.textColor = .label
        sticker.show(ref)
        plate.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.85)
        time.text = stamp
        time.textColor = .secondaryLabel
        status.image = mark
        status.isHidden = mark == nil
        unsent.isHidden = !isUnsent
        let oldChips = chips
        chips.forEach { $0.removeFromSuperview() }
        chips = summary.enumerated().map { index, reaction in
            let chip = ChatReactionChip(reaction: reaction, palette: palette)
            chip.tag = index
            chip.addTarget(self, action: #selector(chipTapped(_:)), for: .touchUpInside)
            contentView.addSubview(chip)
            return chip
        }
        accessibilityLabel = Strings.Bubble.stickerLabel(ref.emoji)
        // The chips must stand where they belong before they move (a pop, a landing emoji).
        setNeedsLayout()
        layoutIfNeeded()
        playChanges(summary, oldChips: oldChips)
    }

    /// As ChatMessageCell's: my new reaction lands on its chip, a count rolls, a new one pops in, a gone one shrinks away.
    private func playChanges(_ summary: [ReactionSummary], oldChips: [ChatReactionChip]) {
        let before = shownReactions
        shownReactions = (messageId, Dictionary(summary.map { ($0.emoji, $0.count) }, uniquingKeysWith: { a, _ in a }), Set(summary.filter(\.me).map(\.emoji)))
        ChatReactionBurst.offer(chips.filter(\.mine), message: messageId)
        guard let before, before.id == messageId else { return }
        for chip in chips {
            if chip.mine && !before.mine.contains(chip.emoji) {
                ChatReactionBurst.land(on: chip, message: messageId)
            } else if let old = before.counts[chip.emoji] {
                if chip.mine { ChatReactionBurst.follow(chip, message: messageId) }
                if old != chip.count { chip.rollCount(from: old) }
            } else {
                ChatReactionBurst.popIn(chip)
            }
        }
        let now = Set(chips.map(\.emoji))
        for old in oldChips where !now.contains(old.emoji) && before.counts[old.emoji] != nil {
            ChatReactionBurst.fadeAway(old, in: contentView)
        }
    }

    /// Where a new reaction of mine will stand, in window coordinates: after the others' chips, or under the sticker's
    /// side when it has none. The menu's flying emoji aims there.
    func nextReactionCentre(outgoing: Bool) -> CGPoint? {
        guard let window else { return nil }
        let half = ChatReactionChip.height / 2
        if let place = ChatReactionChip.nextCentre(after: chips.filter { !$0.mine }, maxWidth: Self.chipsWidth(bounds.width), trailing: outgoing, in: window) { return place }
        let frame = sticker.convert(sticker.bounds, to: window)
        return CGPoint(x: outgoing ? frame.maxX - half - 4 : frame.minX + half + 4, y: frame.maxY + Self.reactionsGap + half)
    }

    @objc private func avatarTapped() { if senderID > 0 { onSenderTap?(senderID) } }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = Self.side
        // Past the avatar column the sticker lines up with the bubbles, and its avatar with theirs.
        let lead = avatarColumn ? ChatMessageCell.cellMarginH + ChatMessageCell.groupAvatarColumn : Self.margin
        let x = isMine ? bounds.width - Self.margin - side : lead
        var y = Self.margin / 2
        if showsSender {
            sender.frame = CGRect(x: x + 4, y: y, width: side + 60, height: Self.senderHeight)
            y += Self.senderHeight + 2
        }
        if hasReply {
            let width = min(240, bounds.width - Self.margin * 2)
            let height = Self.replyHeight
            replyPlate.frame = CGRect(x: isMine ? bounds.width - Self.margin - width : lead, y: y, width: min(width, bounds.width - lead - Self.margin), height: height)
            replyBar.frame = CGRect(x: 6, y: 5, width: 3, height: height - 10)
            let line = (height - 8) / 2
            replyName.frame = CGRect(x: 14, y: 4, width: width - 22, height: line)
            replyText.frame = CGRect(x: 14, y: 4 + line, width: width - 22, height: line)
            y += height + 4
        }
        sticker.frame = CGRect(x: x, y: y, width: side, height: side)
        if !senderAvatar.isHidden {
            senderAvatar.frame = CGRect(x: x - ChatMessageCell.groupAvatarColumn, y: y + side - 32, width: 32, height: 32)
        }
        time.sizeToFit()
        let statusWidth: CGFloat = status.isHidden ? 0 : 18
        let plateWidth = time.bounds.width + statusWidth + 14
        let plateHeight = Self.plateHeight
        plate.frame = CGRect(x: x + side - plateWidth, y: y + side - plateHeight, width: plateWidth, height: plateHeight)
        time.frame = CGRect(x: 7, y: 0, width: time.bounds.width, height: plateHeight)
        status.frame = CGRect(x: time.frame.maxX + 2, y: (plateHeight - 16) / 2, width: 16, height: 16)
        unsent.frame = CGRect(x: isMine ? x - 26 : x + side + 6, y: y + side - 22, width: 20, height: 20)
        // Under the sticker, from its side, as under a bubble.
        if !chips.isEmpty {
            let placed = ChatReactionChip.layout(chips.map { $0.sizeThatFits(.zero).width }, maxWidth: Self.chipsWidth(bounds.width), trailing: isMine)
            let left = isMine ? max(lead, x + side - placed.size.width) : x
            for (chip, place) in zip(chips, placed.frames) { chip.frame = place.offsetBy(dx: left, dy: y + side + Self.reactionsGap) }
        }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        if sticker.frame.contains(gesture.location(in: contentView)) { onTap?() }
    }
    @objc private func replyTapped() { onReplyTap?() }
    @objc private func chipTapped(_ chip: UIControl) {
        guard let chip = chip as? ChatReactionChip else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onReactionTap?(chip.emoji)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view is ChatReactionChip)
    }

    /// The sticker lifted by the message menu on a long press, as a poll or an app card is.
    /// Pairx: the message itself (its bubble, sticker or circle); the hold for its menu is taken only on it, not across the row.
    var contextMenuPressView: UIView { sticker }

    func contextMenuSnapshot() -> (view: UIView, frame: CGRect)? {
        guard let window, let snap = sticker.snapshotView(afterScreenUpdates: false) else { return nil }
        return (snap, sticker.convert(sticker.bounds, to: window))
    }
}

private extension UIFont {
    func withWeight(_ weight: UIFont.Weight) -> UIFont {
        .systemFont(ofSize: pointSize, weight: weight)
    }
}
