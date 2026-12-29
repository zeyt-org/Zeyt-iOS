import UIKit

/// Pairx: a poll in a group, drawn: a bubble with the kind of poll, the
/// question, the options — circles to vote in, then bars with percentages once results may be seen — and a footer
/// with the number of votes, «Голосовать» for several answers, or «Результаты» for an open poll. A quiz marks the
/// right answer green and a wrong pick red, and shows its explanation. `height(...)` measures exactly as it lays out.
final class ChatPollCell: UICollectionViewCell {
    static let reuseId = "ChatPollCell"

    struct Actions {
        var vote: (Int, [Int]) -> Void = { _, _ in }
        var results: (Int) -> Void = { _ in }
    }

    private static let bubbleInset = UIEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
    private static let side: CGFloat = 8
    private static let avatarSpace: CGFloat = 44

    // MARK: - Fonts (shared with height(...))

    /// The fonts follow the text size setting as the message bubbles' do (ChatMessageCell.scaled), and the lines, option
    /// rows and footer grow with them: at the default size the card is as it was.
    @MainActor struct Fonts {
        let sender = ChatMessageCell.scaled(.systemFont(ofSize: 14, weight: .semibold), .subheadline)
        let kind = ChatMessageCell.scaled(.systemFont(ofSize: 13), .footnote)
        let question = ChatMessageCell.scaled(.systemFont(ofSize: 17, weight: .semibold), .body)
        let option = ChatMessageCell.scaled(.systemFont(ofSize: 16), .callout)
        let percent = ChatMessageCell.scaled(.systemFont(ofSize: 14, weight: .semibold), .subheadline)
        let explanation = ChatMessageCell.scaled(.systemFont(ofSize: 14), .subheadline)
        let footer = ChatMessageCell.scaled(.systemFont(ofSize: 15, weight: .semibold), .subheadline)
        let time = ChatMessageCell.scaled(.systemFont(ofSize: 12), .caption1)
        /// How much the options grew: their rows, marks and percentages grow as much.
        var optionScale: CGFloat { option.pointSize / 16 }
    }
    private(set) static var fonts = Fonts()
    /// Which fonts the labels of a cell wear: a cell configured after a change of the setting takes the new ones.
    private static var fontGeneration = 0
    private var appliedFontGeneration = -1
    /// The text size setting changed: the chat measures and configures its cells anew (ChatCollectionViewController).
    static func refreshFonts() { fonts = Fonts(); fontGeneration += 1 }
    private static var senderHeight: CGFloat { ChatMessageCell.grown(18, fonts.sender, from: 14) }
    private static var kindHeight: CGFloat { ChatMessageCell.grown(18, fonts.kind, from: 13) }
    /// An option's row while its text fits one line; a longer option adds its lines (PollOptionRow.height).
    fileprivate static var optionHeight: CGFloat { ChatMessageCell.grown(44, fonts.option, from: 16) }
    private static var footerHeight: CGFloat { ChatMessageCell.grown(36, fonts.footer, from: 15) }

    private let bubble = UIView()
    private let sender = UILabel()
    private let kind = UILabel()
    private let question = UILabel()
    private let explanation = UILabel()
    private var rows: [PollOptionRow] = []
    private let footer = UIButton(type: .system)
    private let time = UILabel()
    /// The author's own poll: a clock while it is on its way, then the read marks other bubbles show.
    private let status = UIImageView()
    private var sending = false
    private(set) var messageId = 0
    private var poll: Poll?
    private var isMine = false
    private var isGroup = false
    private var showsSender = false
    /// The author's photo beside an incoming card in a group, as the message bubbles show it: on the last message of a
    /// run, and a tap opens their profile.
    private let avatar = UIAvatarView(size: 32)
    /// The author's chat id, for the tap on their photo.
    private var senderID = 0
    var onSenderTap: ((Int) -> Void)?
    /// Options picked before «Голосовать» in a poll with several answers.
    private var picked: Set<Int> = []
    var actions = Actions()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear; contentView.backgroundColor = .clear
        bubble.layer.cornerRadius = 18; bubble.layer.cornerCurve = .continuous
        contentView.addSubview(bubble)
        for label in [sender, kind, question, explanation, time] { bubble.addSubview(label) }
        bubble.addSubview(status); status.contentMode = .center
        kind.textColor = .secondaryLabel
        question.numberOfLines = 0; question.textColor = .label
        explanation.numberOfLines = 0; explanation.textColor = .secondaryLabel
        time.textColor = .secondaryLabel
        footer.addTarget(self, action: #selector(footerTapped), for: .touchUpInside)
        bubble.addSubview(footer)
        avatar.isAccessibilityElement = false
        avatar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(senderTapped)))
        contentView.addSubview(avatar)
        isAccessibilityElement = false
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func senderTapped() { if senderID != 0 { onSenderTap?(senderID) } }

    override func prepareForReuse() {
        super.prepareForReuse()
        picked = []
    }

    private func applyDynamicFonts() {
        guard appliedFontGeneration != Self.fontGeneration else { return }
        appliedFontGeneration = Self.fontGeneration
        sender.font = Self.fonts.sender
        kind.font = Self.fonts.kind
        question.font = Self.fonts.question
        explanation.font = Self.fonts.explanation
        time.font = Self.fonts.time
        footer.titleLabel?.font = Self.fonts.footer
    }

    func configure(messageId: Int, poll: Poll, isMine: Bool, isGroup: Bool, senderName: String?, senderColor: UIColor, time text: String, bubbleColor: UIColor,
                   status mark: UIImage? = nil, senderId: Int = 0, avatarURL: String? = nil, lastInRun: Bool = true) {
        applyDynamicFonts()
        if self.messageId != messageId { picked = [] }
        // A poll still on its way has no id on the server yet: nothing to vote in.
        sending = messageId < 0
        status.image = isMine ? mark : nil
        status.isHidden = status.image == nil
        self.messageId = messageId; self.poll = poll; self.isMine = isMine; self.isGroup = isGroup
        showsSender = senderName != nil && isGroup && !isMine
        avatar.isHidden = !showsSender || !lastInRun
        senderID = senderId
        if !avatar.isHidden { avatar.configure(url: avatarURL, name: senderName ?? "", colorSeed: senderId) }
        // The theme's own bubble colours, so a poll sits among the other messages as one of them.
        bubble.backgroundColor = bubbleColor
        sender.text = senderName; sender.textColor = senderColor; sender.isHidden = !showsSender
        kind.text = poll.kindTitle + (poll.multiple && !poll.closed ? Strings.Poll.multipleSuffix : "")
        question.text = poll.question
        explanation.attributedText = poll.quiz && poll.results_visible ? poll.explanation.map(Self.explanationLine) : nil
        explanation.isHidden = explanation.attributedText == nil
        time.text = text
        while rows.count < poll.options.count { let row = PollOptionRow(); row.onTap = { [weak self] index in self?.tapped(index) }; bubble.addSubview(row); rows.append(row) }
        while rows.count > poll.options.count { rows.removeLast().removeFromSuperview() }
        // A vote on its way: my options are marked, and there is nothing to change until the server counts it.
        let casting = poll.casting
        let percents = poll.percents, leader = poll.options.map(\.voters).max() ?? 0
        for (index, option) in poll.options.enumerated() {
            rows[index].configure(index: index, option: option, percent: percents[index], results: poll.results_visible, multiple: poll.multiple,
                                  quiz: poll.quiz, picked: picked.contains(index) || (!poll.results_visible && option.chosen), leading: option.voters == leader && leader > 0, enabled: !sending && !casting && !poll.closed && !(poll.quiz && poll.voted))
        }
        let pending = poll.multiple && !poll.voted && !poll.closed && !casting
        footer.setTitle(pending ? (picked.isEmpty ? poll.votersText : Strings.Poll.vote) : (!poll.anonymous && poll.results_visible ? Strings.Chat.results : poll.votersText), for: .normal)
        footer.isEnabled = !sending && (pending ? !picked.isEmpty : (!poll.anonymous && poll.results_visible))
        footer.setTitleColor(.pairxAccent, for: .normal); footer.setTitleColor(.secondaryLabel, for: .disabled)
        accessibilityElements = [question] + rows + [footer]
        setNeedsLayout()
    }

    private func tapped(_ index: Int) {
        guard let poll, !sending, !poll.casting, !poll.closed, !(poll.quiz && poll.voted) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if poll.multiple && !poll.voted {
            if picked.contains(index) { picked.remove(index) } else { picked.insert(index) }
            rows[index].setPicked(picked.contains(index))
            footer.setTitle(picked.isEmpty ? poll.votersText : Strings.Poll.vote, for: .normal)
            footer.isEnabled = !picked.isEmpty
            return
        }
        // A single answer votes at once; with results shown, a tap on another option changes the vote.
        if poll.voted && !poll.multiple && poll.options[index].chosen { return }
        actions.vote(messageId, poll.multiple ? [index] : [index])
    }
    @objc private func footerTapped() {
        guard let poll else { return }
        if poll.multiple && !poll.voted && !poll.closed, !picked.isEmpty {
            actions.vote(messageId, picked.sorted()); picked = []
        } else if !poll.anonymous && poll.results_visible {
            actions.results(messageId)
        }
    }

    /// The bubble's width for a screen: as wide as a text bubble may be.
    private static func bubbleWidth(_ width: CGFloat, isGroup: Bool, isMine: Bool) -> CGFloat {
        min(width - side * 2 - (isGroup && !isMine ? avatarSpace : 0) - 40, 340)
    }
    fileprivate static func textHeight(_ text: String, font: UIFont, width: CGFloat) -> CGFloat {
        ceil((text as NSString).boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
                                              attributes: [.font: font], context: nil).height)
    }
    /// The quiz's explanation after a light bulb.
    private static func explanationLine(_ text: String) -> NSAttributedString {
        TextIcon.line("lightbulb", text, font: fonts.explanation, color: .secondaryLabel)
    }
    private static func textHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
        ceil(text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin], context: nil).height)
    }
    static func height(poll: Poll, width: CGFloat, isGroup: Bool, isMine: Bool, showsSender: Bool) -> CGFloat {
        let inner = bubbleWidth(width, isGroup: isGroup, isMine: isMine) - bubbleInset.left - bubbleInset.right
        var height = bubbleInset.top + (showsSender ? senderHeight + 2 : 0) + kindHeight + 4 + textHeight(poll.question, font: fonts.question, width: inner) + 8
        height += poll.options.reduce(0) { $0 + PollOptionRow.height($1.text, results: poll.results_visible, width: inner + 8) }
        if poll.quiz && poll.results_visible, let text = poll.explanation { height += 6 + textHeight(explanationLine(text), width: inner) }
        height += 6 + footerHeight + bubbleInset.bottom
        return height + 6
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let poll else { return }
        let width = Self.bubbleWidth(contentView.bounds.width, isGroup: isGroup, isMine: isMine)
        let inner = width - Self.bubbleInset.left - Self.bubbleInset.right
        var y = Self.bubbleInset.top
        if showsSender { sender.frame = CGRect(x: Self.bubbleInset.left, y: y, width: inner, height: Self.senderHeight); y += Self.senderHeight + 2 }
        kind.frame = CGRect(x: Self.bubbleInset.left, y: y, width: inner, height: Self.kindHeight); y += Self.kindHeight + 4
        let questionHeight = Self.textHeight(poll.question, font: Self.fonts.question, width: inner)
        question.frame = CGRect(x: Self.bubbleInset.left, y: y, width: inner, height: questionHeight); y += questionHeight + 8
        for (row, option) in zip(rows, poll.options) {
            let h = PollOptionRow.height(option.text, results: poll.results_visible, width: inner + 8)
            row.frame = CGRect(x: Self.bubbleInset.left - 4, y: y, width: inner + 8, height: h); y += h
        }
        // Measured from the poll as height(...) measures it: while the text size changes, the label's own copy can
        // still hold the light bulb drawn for the previous size, and the bubble came out taller than its cell.
        if !explanation.isHidden, let text = poll.explanation {
            y += 6
            let h = Self.textHeight(Self.explanationLine(text), width: inner)
            explanation.frame = CGRect(x: Self.bubbleInset.left, y: y, width: inner, height: h); y += h
        }
        y += 6
        let footerHeight = Self.footerHeight
        time.sizeToFit()
        let markWidth: CGFloat = status.isHidden ? 0 : (status.image?.size.width ?? 0) + 3
        time.frame = CGRect(x: Self.bubbleInset.left + inner - markWidth - time.bounds.width, y: y + (footerHeight - time.bounds.height) / 2, width: time.bounds.width, height: time.bounds.height)
        status.frame = CGRect(x: time.frame.maxX + 3, y: time.frame.minY, width: markWidth - 3, height: time.frame.height)
        // Up to the time, which widens with the text size: a larger footer title stops before it.
        footer.frame = CGRect(x: Self.bubbleInset.left, y: y, width: min(inner - 44, time.frame.minX - 8 - Self.bubbleInset.left), height: footerHeight)
        footer.contentHorizontalAlignment = .leading
        y += footerHeight + Self.bubbleInset.bottom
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

private extension Poll {
    /// My options are marked, but the server has not counted the first vote yet (ChatStore.layVote).
    var casting: Bool { !voted && options.contains { $0.chosen } }
}

/// One option: a circle or a check before voting; a bar with its share and a mark after. The option is shown in full: a longer one wraps and its row grows, the circle, percentage and mark beside its first line.
private final class PollOptionRow: UIControl {
    var onTap: ((Int) -> Void)?
    private var index = 0
    private let mark = UIImageView()
    private let title = UILabel()
    private let percent = UILabel()
    private let track = UIView()
    private let bar = UIView()
    private var share: CGFloat = 0
    private var results = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        title.numberOfLines = 0; title.lineBreakMode = .byWordWrapping
        percent.textAlignment = .right
        track.layer.cornerRadius = 2; bar.layer.cornerRadius = 2
        mark.contentMode = .scaleAspectFit
        for view in [track, bar, mark, title, percent] { view.isUserInteractionEnabled = false; addSubview(view) }
        addTarget(self, action: #selector(tap), for: .touchUpInside)
        isAccessibilityElement = true; accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(index: Int, option: Poll.Option, percent value: Int, results: Bool, multiple: Bool, quiz: Bool, picked: Bool, leading: Bool, enabled: Bool) {
        self.index = index; self.results = results
        title.font = ChatPollCell.fonts.option; percent.font = ChatPollCell.fonts.percent
        title.text = option.text; title.textColor = .label
        percent.text = results ? "\(value)%" : nil
        percent.textColor = .label
        share = results ? CGFloat(value) / 100 : 0
        let color: UIColor = quiz && results ? (option.correct ? .systemGreen : option.chosen ? .systemRed : .pairxAccent) : .pairxAccent
        bar.backgroundColor = color.withAlphaComponent(results ? 1 : 0)
        track.backgroundColor = results ? UIColor.secondaryLabel.withAlphaComponent(0.15) : .clear
        let symbol: String
        if results { symbol = option.chosen || (quiz && option.correct) ? (quiz && !option.correct ? "xmark.circle.fill" : "checkmark.circle.fill") : "" }
        else { symbol = picked ? (multiple ? "checkmark.square.fill" : "largecircle.fill.circle") : (multiple ? "square" : "circle") }
        mark.image = symbol.isEmpty ? nil : UIImage(systemName: symbol, withConfiguration: Self.markConfiguration(results ? 15 : 20))
        mark.tintColor = results ? color : (picked ? .pairxAccent : .tertiaryLabel)
        isEnabled = enabled
        accessibilityLabel = results ? Strings.Poll.optionLabel(option.text, value) + (option.chosen ? ", " + Strings.Poll.yourChoice : "") + (quiz && option.correct ? ", " + Strings.Poll.correctAnswer : "") : option.text
        accessibilityTraits = enabled ? [.button] : [.staticText]
        if picked { accessibilityTraits.insert(.selected) }
        setNeedsLayout()
    }
    func setPicked(_ picked: Bool) {
        mark.image = UIImage(systemName: picked ? "checkmark.square.fill" : "square", withConfiguration: Self.markConfiguration(20))
        mark.tintColor = picked ? .pairxAccent : .tertiaryLabel
    }
    /// A mark of `size` points at the default text size, grown as the option's text grew.
    private static func markConfiguration(_ size: CGFloat) -> UIImage.SymbolConfiguration {
        UIImage.SymbolConfiguration(pointSize: size * ChatPollCell.fonts.optionScale, weight: .regular)
    }
    @objc private func tap() { onTap?(index) }

    /// The default row's measures, grown with the option's text: the percentage keeps room for «100%».
    private static func grown(_ value: CGFloat) -> CGFloat { (value * ChatPollCell.fonts.optionScale).rounded() }
    /// The title's width in a row `width` wide: beside the circle before voting, between the percentage and the mark after.
    private static func titleWidth(_ width: CGFloat, results: Bool) -> CGFloat {
        results ? width - (grown(44) + 8) - grown(16) - 10 : width - grown(24) - 20
    }
    private static func titleHeight(_ text: String, results: Bool, width: CGFloat) -> CGFloat {
        ChatPollCell.textHeight(text, font: ChatPollCell.fonts.option, width: titleWidth(width, results: results))
    }
    /// The row for `text` in a row `width` wide, measured as it lays out: the default row while the option fits one line.
    static func height(_ text: String, results: Bool, width: CGFloat) -> CGFloat {
        max(ChatPollCell.optionHeight, titleHeight(text, results: results, width: width) + grown(24))
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height
        let titleWidth = Self.titleWidth(bounds.width, results: results)
        let titleHeight = Self.titleHeight(title.text ?? "", results: results, width: bounds.width)
        if results {
            let textX = Self.grown(44) + 8, markSize = Self.grown(16)
            percent.frame = CGRect(x: 4, y: Self.grown(6), width: Self.grown(44), height: Self.grown(20))
            mark.frame = CGRect(x: bounds.width - 6 - markSize, y: Self.grown(8), width: markSize, height: markSize)
            title.frame = CGRect(x: textX, y: Self.grown(6), width: titleWidth, height: max(Self.grown(20), titleHeight))
            track.frame = CGRect(x: textX, y: h - Self.grown(10), width: bounds.width - textX - 4, height: 4)
            bar.frame = CGRect(x: textX, y: h - Self.grown(10), width: max(4, (bounds.width - textX - 4) * share), height: 4)
        } else {
            // The text in the middle of the row, the circle beside its first line: centred while the option fits one.
            let markSize = Self.grown(24), titleY = (h - titleHeight) / 2
            mark.frame = CGRect(x: 4, y: titleY + (ceil(title.font.lineHeight) - markSize) / 2, width: markSize, height: markSize)
            title.frame = CGRect(x: markSize + 16, y: titleY, width: titleWidth, height: titleHeight)
            percent.frame = .zero; track.frame = .zero; bar.frame = .zero
        }
    }
}
