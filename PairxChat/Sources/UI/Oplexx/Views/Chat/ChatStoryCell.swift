import UIKit

/// Pairx: a story in a message: the story's
/// cover in 9:16 with a line saying what it is — a shared story, a reply to one, a mention — and the sender's words
/// under it. The cover comes from the stories service only while the reader may see the story; otherwise
/// «История недоступна». `height(...)` measures exactly as it lays out.
final class ChatStoryCell: UICollectionViewCell {
    static let reuseId = "ChatStoryCell"
    private static let coverSize = CGSize(width: 116, height: 206)
    private static let inset: CGFloat = 8
    private static let side: CGFloat = 8

    // MARK: - Fonts (shared with height(...))

    /// The fonts follow the text size setting as the message bubbles' do (ChatMessageCell.scaled); the cover keeps its
    /// size, the lines on it and under it grow with their text: at the default size the card is as it was.
    @MainActor struct Fonts {
        let sender = ChatMessageCell.scaled(.systemFont(ofSize: 14, weight: .semibold), .subheadline)
        let line = ChatMessageCell.scaled(.systemFont(ofSize: 13, weight: .medium), .footnote)
        let text = ChatMessageCell.scaled(.systemFont(ofSize: 16), .callout)
        let time = ChatMessageCell.scaled(.systemFont(ofSize: 12), .caption1)
    }
    private(set) static var fonts = Fonts()
    /// Which fonts the labels of a cell wear: a cell configured after a change of the setting takes the new ones.
    private static var fontGeneration = 0
    private var appliedFontGeneration = -1
    /// The text size setting changed: the chat measures and configures its cells anew (ChatCollectionViewController).
    static func refreshFonts() { fonts = Fonts(); fontGeneration += 1 }
    private static var senderHeight: CGFloat { ChatMessageCell.grown(18, fonts.sender, from: 14) }
    private static var timeHeight: CGFloat { ChatMessageCell.grown(16, fonts.time, from: 12) }

    private let bubble = UIView()
    private let sender = UILabel()
    private let cover = UIImageView()
    private let shade = CAGradientLayer()
    private let line = UILabel()
    private let unavailable = UILabel()
    private let ring = CAShapeLayer()
    private let text = UILabel()
    private let time = UILabel()
    private let status = UIImageView()
    private var isMine = false
    private var showsSender = false
    private var story: StoryRef?
    private var loading: Task<Void, Never>?
    var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear; contentView.backgroundColor = .clear
        bubble.layer.cornerRadius = 18; bubble.layer.cornerCurve = .continuous
        contentView.addSubview(bubble)
        cover.contentMode = .scaleAspectFill
        cover.clipsToBounds = true
        cover.layer.cornerRadius = 12
        cover.backgroundColor = UIColor.secondarySystemFill
        shade.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.55).cgColor]
        cover.layer.addSublayer(shade)
        ring.fillColor = nil; ring.lineWidth = 2; ring.strokeColor = UIColor(cgColor: StoryRingView.gradient[0]).cgColor
        cover.layer.addSublayer(ring)
        line.textColor = .white; line.numberOfLines = 2
        unavailable.textColor = .secondaryLabel
        unavailable.text = Strings.Chat.storyUnavailable; unavailable.textAlignment = .center; unavailable.numberOfLines = 2
        unavailable.isHidden = true
        text.numberOfLines = 0; text.textColor = .label
        time.textColor = .secondaryLabel
        status.contentMode = .center
        for v in [sender, cover, text, time, status] { bubble.addSubview(v) }
        cover.addSubview(line)
        cover.addSubview(unavailable)
        bubble.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError() }

    override func prepareForReuse() {
        super.prepareForReuse()
        loading?.cancel(); loading = nil
        cover.image = nil
    }

    private func applyDynamicFonts() {
        guard appliedFontGeneration != Self.fontGeneration else { return }
        appliedFontGeneration = Self.fontGeneration
        sender.font = Self.fonts.sender
        line.font = Self.fonts.line
        unavailable.font = Self.fonts.line
        text.font = Self.fonts.text
        time.font = Self.fonts.time
    }

    private static func label(_ story: StoryRef) -> String {
        switch story.kind {
        case "reply": return Strings.StoryCard.reply
        case "mention": return Strings.StoryCard.mention
        default: return Strings.StoryCard.story
        }
    }

    static func height(story: StoryRef, text: String, width: CGFloat, showsSender: Bool) -> CGFloat {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let textHeight = words.isEmpty ? 0 : (words as NSString).boundingRect(with: CGSize(width: coverSize.width + 80 - inset * 2, height: CGFloat.greatestFiniteMagnitude),
                                                                            options: [.usesLineFragmentOrigin], attributes: [.font: fonts.text], context: nil).height.rounded(.up) + 6
        return inset + (showsSender ? senderHeight + 2 : 0) + coverSize.height + textHeight + timeHeight + 4 + inset + 4
    }

    func configure(messageId: Int, story: StoryRef, text words: String, isMine: Bool, showsSender: Bool, senderName: String?, senderColor: UIColor,
                   time stamp: String, bubbleColor: UIColor, status mark: UIImage?) {
        applyDynamicFonts()
        self.isMine = isMine
        self.showsSender = showsSender
        bubble.backgroundColor = bubbleColor
        sender.isHidden = !showsSender
        sender.text = senderName
        sender.textColor = senderColor
        text.text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        text.isHidden = text.text?.isEmpty ?? true
        time.text = stamp
        status.image = mark
        status.isHidden = mark == nil
        accessibilityLabel = Self.label(story)
        guard self.story != story || cover.image == nil else { setNeedsLayout(); return }
        self.story = story
        line.text = Self.label(story)
        unavailable.isHidden = true
        line.isHidden = false
        loading?.cancel()
        loading = Task { @MainActor [weak self] in
            guard let kit = StoryPresenter.kit else { return }
            let found = await kit.store.fetch(story)
            guard let self, self.story == story, !Task.isCancelled else { return }
            guard let found, let media = found.media else {
                self.unavailable.isHidden = false
                self.line.isHidden = true
                return
            }
            let name = story.kind == "share" ? Strings.StoryCard.shared(kit.store.name(of: story.user_id)) : Self.label(story)
            self.line.text = name
            if let thumb = media.thumbData { self.cover.image = UIImage(data: thumb) }
            // The card is 180 pt wide, a cover 9:16.
            if let file = await kit.file(media, poster: true), let picture = await StoryCovers.image(file, side: 960),
               self.story == story, !Task.isCancelled { self.cover.image = picture }
        }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = Self.coverSize.width + 80
        var y = Self.inset
        if showsSender {
            sender.frame = CGRect(x: 12, y: y, width: width - 24, height: Self.senderHeight)
            y += Self.senderHeight + 2
        }
        cover.frame = CGRect(x: Self.inset, y: y, width: width - Self.inset * 2, height: Self.coverSize.height)
        // The line on the cover keeps its two lines and the shade under it grows with them.
        let lineFont = Self.fonts.line
        let shadeHeight = ChatMessageCell.grown(70, lineFont, from: 13)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        shade.frame = CGRect(x: 0, y: cover.bounds.height - shadeHeight, width: cover.bounds.width, height: shadeHeight)
        ring.path = UIBezierPath(roundedRect: cover.bounds.insetBy(dx: 1, dy: 1), cornerRadius: 11).cgPath
        CATransaction.commit()
        line.frame = CGRect(x: 10, y: cover.bounds.height - ChatMessageCell.grown(42, lineFont, from: 13), width: cover.bounds.width - 20,
                            height: ChatMessageCell.grown(36, lineFont, from: 13))
        unavailable.frame = cover.bounds.insetBy(dx: 8, dy: 0)
        y = cover.frame.maxY + 4
        if !text.isHidden {
            let size = text.sizeThatFits(CGSize(width: width - Self.inset * 2, height: CGFloat.greatestFiniteMagnitude))
            text.frame = CGRect(x: Self.inset + 2, y: y + 2, width: width - Self.inset * 2, height: size.height)
            y = text.frame.maxY + 2
        }
        let timeHeight = Self.timeHeight
        time.sizeToFit()
        let statusWidth: CGFloat = status.isHidden ? 0 : 18
        time.frame = CGRect(x: width - 12 - statusWidth - time.bounds.width, y: y, width: time.bounds.width, height: timeHeight)
        status.frame = CGRect(x: width - 12 - 16, y: y + (timeHeight - 16) / 2, width: 16, height: 16)
        let height = y + timeHeight + 4
        let x = isMine ? bounds.width - Self.side - width : Self.side
        bubble.frame = CGRect(x: x, y: 2, width: width, height: height)
    }

    @objc private func tapped() { onTap?() }

    /// The card lifted by the message menu on a long press, as a poll or an app card is.
    /// Pairx: the message itself (its bubble, sticker or circle); the hold for its menu is taken only on it, not across the row.
    var contextMenuPressView: UIView { bubble }

    func contextMenuSnapshot() -> (view: UIView, frame: CGRect)? {
        guard let window, let snap = bubble.snapshotView(afterScreenUpdates: false) else { return nil }
        return (snap, bubble.convert(bubble.bounds, to: window))
    }
}
