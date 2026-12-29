import UIKit

/// Pairx: the thread under its root in a community's chat, as Discord shows a
/// thread's starter: a glass pill on the bubble's side — «Название · 12 сообщений · 5 мин», a dot while it has news for
/// a follower, a lock when closed. Tapping opens the thread over the chat.
final class ChatThreadCell: UICollectionViewCell {
    static let reuseId = "ChatThreadCell"
    static let cellHeight: CGFloat = 44

    private let pill = UIView()
    private let icon = UIImageView()
    private let title = UILabel()
    private let detail = UILabel()
    private let dot = UIView()
    /// «›» on a pill that opens something: the comments sheet, a thread.
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)))
    /// The line between a post and its comments in their sheet, instead of a pill (`configureDivider`).
    private var divider = false
    private let lines = [UIView(), UIView()]
    private static let pillColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.09) : UIColor.black.withAlphaComponent(0.05) }
    private var mine = false
    /// Where the bubbles of others start: past the avatar in a group.
    private var leading: CGFloat = 52
    private var onTap: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        pill.backgroundColor = Self.pillColor
        pill.layer.cornerRadius = 15
        pill.layer.cornerCurve = .continuous
        contentView.addSubview(pill)
        icon.contentMode = .scaleAspectFit
        icon.tintColor = .pairxMuted
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.textColor = .label
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = .pairxMuted
        dot.layer.cornerRadius = 4
        chevron.tintColor = .pairxMuted
        chevron.contentMode = .center
        for view in [icon, title, detail, dot, chevron] { pill.addSubview(view) }
        for line in lines { line.backgroundColor = .separator; line.isHidden = true; contentView.addSubview(line) }
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = Strings.Chat.openThread
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func tapped() { onTap?() }

    /// `views`: a post of announcements, whose thread is its comments: «12 комментариев · 5 мин · 👁 1,2 тыс.».
    func configure(_ thread: ThreadInfo, mine: Bool, leading: CGFloat, accent: UIColor, views: Int? = nil, now: Date = Date(), onTap: @escaping () -> Void) {
        self.mine = mine; self.leading = leading; self.onTap = onTap
        setDivider(false)
        chevron.isHidden = false
        let comments = views != nil || thread.isComments
        icon.image = UIImage(systemName: thread.locked ? "lock.fill" : comments ? "bubble.left.fill" : "bubble.left.and.bubble.right.fill")
        title.text = comments ? Self.comments(thread.message_count) : thread.title
        let time = comments ? (thread.message_count > 0 ? thread.last_at.map { Self.ago(Date(timeIntervalSince1970: $0), now: now) } : nil) : Self.detail(thread, now: now)
        // Views by the owner's eye (PairxGlyph.views) instead of the emoji, in the line's own grey.
        let line = NSMutableAttributedString(string: time ?? "", attributes: [.font: detail.font!, .foregroundColor: UIColor.pairxMuted])
        if let views {
            if time != nil { line.append(NSAttributedString(string: " · ", attributes: [.font: detail.font!, .foregroundColor: UIColor.pairxMuted])) }
            line.append(Self.viewsMark(font: detail.font, color: UIColor.pairxMuted.resolvedColor(with: traitCollection)))
            line.append(NSAttributedString(string: " " + Self.compact(views), attributes: [.font: detail.font!, .foregroundColor: UIColor.pairxMuted]))
        }
        detail.attributedText = line
        dot.backgroundColor = accent
        dot.isHidden = thread.unread_count == 0
        accessibilityLabel = (comments ? (title.text ?? "") : Strings.Thread.label(thread.title, Self.detail(thread, now: now)))
            + (views.map { ", " + Strings.Thread.views($0) } ?? "")
            + (thread.unread_count > 0 ? ", " + Strings.Thread.hasNew : "") + (thread.locked ? ", " + Strings.Thread.closed : "")
        accessibilityHint = comments ? Strings.Thread.openComments : Strings.Chat.openThread
        accessibilityTraits = .button
        setNeedsLayout()
    }

    /// A post of announcements without comments: its views alone, nothing to open.
    func configure(views: Int, mine: Bool, leading: CGFloat) {
        self.mine = mine; self.leading = leading; onTap = nil
        setDivider(false)
        chevron.isHidden = true
        icon.image = PairxGlyph.views.image(side: 16)
        title.text = Self.compact(views)
        // «просмотров» under the number: the plural phrase of the language, its number taken off (the catalog keeps the number).
        detail.text = String(Strings.Thread.views(views).drop { !$0.isWhitespace }.dropFirst())
        dot.isHidden = true
        accessibilityLabel = Strings.Thread.views(views)
        accessibilityHint = nil
        accessibilityTraits = .staticText
        setNeedsLayout()
    }

    /// In a post's comments sheet, between the post and them: «12 комментариев», or before the first
    /// one «Напишите первый комментарий», so the sheet reads as the post's discussion and not as another chat.
    func configureDivider(_ thread: ThreadInfo) {
        onTap = nil
        setDivider(true)
        title.text = thread.message_count > 0 ? Strings.Thread.comments(thread.message_count)
            : thread.locked ? Strings.Chat.commentsClosed.trimmingCharacters(in: CharacterSet(charactersIn: ".")) : Strings.Thread.writeFirst
        detail.text = nil
        accessibilityLabel = title.text
        accessibilityHint = nil
        accessibilityTraits = .staticText
        setNeedsLayout()
    }
    private func setDivider(_ on: Bool) {
        divider = on
        pill.backgroundColor = on ? .clear : Self.pillColor
        title.font = on ? .systemFont(ofSize: 13, weight: .medium) : .systemFont(ofSize: 14, weight: .semibold)
        title.textColor = on ? .pairxMuted : .label
        for view in [icon, detail] { view.isHidden = on }
        if on { dot.isHidden = true; chevron.isHidden = true }
        for line in lines { line.isHidden = !on }
    }

    /// The eye of views, sized and set on the line of `font`, grey as the words beside it.
    static func viewsMark(font: UIFont, color: UIColor) -> NSAttributedString {
        let side = (font.capHeight * 1.5).rounded()
        let attachment = NSTextAttachment(image: PairxGlyph.views.image(side: side).withTintColor(color, renderingMode: .alwaysOriginal))
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - side) / 2, width: side, height: side)
        return NSAttributedString(attachment: attachment)
    }

    /// «Прокомментировать», «1 комментарий», «12 комментариев».
    static func comments(_ count: Int) -> String {
        count == 0 ? Strings.Thread.comment : Strings.Thread.comments(count)
    }

    /// «980», «1,2 тыс.», «15 тыс.», «1,2 млн» — «1.2K» in English: the language's own short numbers.
    static func compact(_ n: Int) -> String {
        n.formatted(.number.notation(.compactName).precision(.fractionLength(0...1)).locale(AppLanguage.locale))
    }

    /// «12 сообщений · 5 мин»; a new one says so.
    static func detail(_ thread: ThreadInfo, now: Date = Date()) -> String {
        guard thread.message_count > 0 else { return Strings.Thread.noReplies }
        let count = Strings.Thread.messages(thread.message_count)
        guard let at = thread.last_at else { return count }
        return count + " · " + Self.ago(Date(timeIntervalSince1970: at), now: now)
    }

    static func ago(_ date: Date, now: Date) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return Strings.Date.now }
        if seconds < 3600 { return Strings.Date.minutesAgo(Int(seconds / 60)) }
        if seconds < 86400 { return Strings.Date.hoursAgo(Int(seconds / 3600)) }
        return Date.formatter("d MMM", template: true).string(from: date)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let height: CGFloat = 30, inner: CGFloat = 10
        if divider {
            let bounds = contentView.bounds
            title.sizeToFit()
            let width = min(title.bounds.width, bounds.width - 96)
            pill.frame = CGRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2, width: width, height: height)
            title.frame = pill.bounds
            let y = (bounds.height / 2).rounded() - 0.25
            lines[0].frame = CGRect(x: 24, y: y, width: max(0, pill.frame.minX - 12 - 24), height: 0.5)
            lines[1].frame = CGRect(x: pill.frame.maxX + 12, y: y, width: max(0, bounds.width - 24 - pill.frame.maxX - 12), height: 0.5)
            return
        }
        let arrow: CGFloat = chevron.isHidden ? 0 : 14
        // While messages are selected the content stands aside for their circles (`shiftContent`), and the pill is as much narrower.
        let available = contentView.bounds.width - leading - 16 - arrow + contentView.bounds.minX
        title.sizeToFit(); detail.sizeToFit()
        let words = available - 16 - inner * 3 - (dot.isHidden ? 0 : 14)
        // Half of it at most, or what a short detail leaves: «Прокомментировать» is a little over half.
        let titleWidth = min(title.bounds.width, max(available * 0.5, words - detail.bounds.width))
        let detailWidth = min(detail.bounds.width, max(0, words - titleWidth))
        let width = inner + 16 + 6 + titleWidth + 8 + detailWidth + (dot.isHidden ? 0 : 14) + arrow + inner
        let x = mine ? contentView.bounds.width - 12 - width : leading
        pill.frame = CGRect(x: x, y: 4, width: width, height: height)
        icon.frame = CGRect(x: inner, y: (height - 16) / 2, width: 16, height: 16)
        title.frame = CGRect(x: icon.frame.maxX + 6, y: 0, width: titleWidth, height: height)
        detail.frame = CGRect(x: title.frame.maxX + 8, y: 0, width: detailWidth, height: height)
        dot.frame = CGRect(x: detail.frame.maxX + 6, y: (height - 8) / 2, width: 8, height: 8)
        chevron.frame = CGRect(x: width - inner - 10, y: 0, width: 10, height: height)
    }
}
