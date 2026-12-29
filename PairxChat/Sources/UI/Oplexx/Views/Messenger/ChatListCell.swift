// Adapted from Oplexx Views/Messenger/ChatListCell.swift; upstream provenance: ../../../Upstream/manifest.json
import UIKit

/// Pure-UIKit chat list row with manual-frame layout (no Auto Layout, no
/// SwiftUI). Matches the render strategy of `ChatMessageCell` and avoids
/// the SwiftUI body-eval hop that caused visible lag on list updates.
///
/// Layout:
///
///   |--16--| avatar 60x60 |--10--| title [mute?] ......... [checks] date |
///                           | | preview, up to two lines badge |
final class ChatListCell: UITableViewCell {

    static let reuseId = "ChatListCell"

    // MARK: - Colors (dark theme only; mirrors Color+Theme.swift constants)

    private static let colorPrimary = UIColor.pairxText
    private static let colorSecondary = UIColor.pairxMuted
    private static let colorMuted = UIColor.pairxMuted
    private static let colorAccent = UIColor.pairxAccent
    /// Fills under `pairxOnAccentFill` (unread counters, the bookmark of «Избранное»): the text colour, as main buttons.
    private static let colorAccentFill = UIColor.pairxAccentFill
    private static let colorDraft = UIColor(red: 0xEB/255, green: 0x55/255, blue: 0x45/255, alpha: 1)
    private static let unsentMark = UIImage(systemName: "exclamationmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        .applying(UIImage.SymbolConfiguration(paletteColors: [.white, colorDraft])))
    private static let colorHighlight = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.07) : UIColor(white: 0, alpha: 0.05) }
    private static let colorPinned = UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.035) : UIColor(white: 0, alpha: 0.025) }
    /// The archive hidden with a swipe and pulled out: the page's grey with a muted box. Pinned, it wears the blue tone of
    /// «Избранное» (UIAvatarView.systemTone).
    private static let colorArchiveHidden = UIColor { PairxChatPalette.resolved(dark: $0.userInterfaceStyle == .dark).secondary }
    private static let colorArchiveHiddenIcon = UIColor.pairxMuted
    /// The palette's hairline (monochrome): the list is drawn by type and thin lines, not by fills.
    private static let colorSeparator = UIColor { PairxChatPalette.resolved(dark: $0.userInterfaceStyle == .dark).line }

    // MARK: - Layout constants

    /// The system text size as a factor of the default (1 at «Large»), held between 0.9 and 1.35: the list follows the
    /// setting as the chat's bubbles do, and stays a list of chats at the largest sizes.
    private(set) static var scale: CGFloat = currentScale()
    private static func currentScale() -> CGFloat {
        min(1.35, max(0.9, UIFontMetrics(forTextStyle: .body).scaledValue(for: 17) / 17))
    }
    /// Which scale a cell's labels wear: a cell configured after a change of the setting takes the new one.
    private static var scaleGeneration = 0
    private var appliedScaleGeneration = -1
    /// The text size setting changed: true when the list's fonts and row height change with it.
    @discardableResult static func refreshScale() -> Bool {
        let value = currentScale()
        guard value != scale else { return false }
        scale = value; previewFont = .systemFont(ofSize: 15 * value); scaleGeneration += 1
        return true
    }
    static var rowHeight: CGFloat { (76 * scale).rounded() }

    private static let horizontalPadding: CGFloat = 16
    /// Smaller with a smaller row, never larger: at the smallest text sizes a full-size photo touched the separators.
    private static var avatarSize: CGFloat { (60 * min(1, scale)).rounded() }
    private static let avatarTrailingGap: CGFloat = 10
    private static let iconSize: CGFloat = 14
    private static var topPadding: CGFloat { (8 * scale).rounded() }
    /// Bottom of the text column; the badge and pin sit on this line.
    private static var contentBottom: CGFloat { (63 * scale).rounded() }
    private static var previewFont = UIFont.systemFont(ofSize: 15 * scale)

    /// Hidden on the last row.
    var showsSeparator = true { didSet { separator.isHidden = !showsSeparator } }

    // MARK: - Subviews

    private let avatarView = UIAvatarView(size: 60)
    /// Pairx: the person's stories around the photo; a tap on the photo then opens them.
    private let storyOutline = StoryRingOutline()
    private let storyTap = UITapGestureRecognizer()
    var onStoryAvatar: (() -> Void)?
    var storyRing: StoryRing? {
        get { storyOutline.ring }
        set {
            guard newValue != storyOutline.ring else { return }
            storyOutline.ring = newValue
            storyTap.isEnabled = newValue != nil
            setNeedsLayout()
        }
    }
    private let savedBackground = UIView()
    private let savedIcon = UIImageView()
    /// Pairx: the scanner button on Pairx's row (AppPairx.swift), right of the text.
    private let scanButton = UIButton(type: .system)
    private static let scanSide: CGFloat = 40
    var onScan: (() -> Void)?

    private let titleLabel = UILabel()
    private let muteIcon = UIImageView()
    /// Pairx: the official mark of Zeyt's own accounts after the name (@Bots).
    private let markIcon = UIImageView()
    /// The mark fitted into a 20 pt square, scaled with the row.
    private static func markSize(_ image: UIImage) -> CGSize {
        let longest = max(image.size.width, image.size.height)
        guard longest > 0 else { return .zero }
        let factor = 20 * scale / longest
        return CGSize(width: image.size.width * factor, height: image.size.height * factor)
    }
    private let dateLabel = UILabel()
    /// Read-state checkmarks. Uses `UIImageView` (not a UILabel with
    /// Unicode `✓✓`) so the glyph matches the compacted double-check
    /// rendered inside outgoing chat bubbles — Telegram-parity.
    private let checksImageView = UIImageView()

    private let previewLabel = UILabel()
    /// A symbol before the preview line (an official app's seal), in its own colour.
    func prefixPreview(symbol: String, color: UIColor) {
        let line = NSMutableAttributedString(attributedString: TextIcon.prefix(symbol, font: Self.previewFont, color: color))
        line.append(previewLabel.attributedText ?? NSAttributedString(string: previewLabel.text ?? ""))
        previewLabel.attributedText = line
    }
    /// A found message of a community's channel: the community's photo is a rounded square, as in its own row.
    func squarePhoto() { avatarView.cornerFraction = 0.3 }
    /// «печатает» runs three dots after it (ChatMotion.swift); the preview shown while someone types, to know it again.
    private let typingDots = TypingDotsView()
    private var typingText: String?
    private let badgeLabel = UILabel()
    /// The chat whose badge this row shows and what the badge says (nil: none), to move it only when it changes.
    private var badgeOwner: String?
    private var shownBadge: String?
    /// Which mark stands by the date: none, one tick, two, or «not sent».
    private var shownChecks = 0
    /// Pairx: «@» before the counter while a group holds unread mentions of me.
    private let mentionBadge = UILabel()
    private var spokenMentions = 0
    private let pinIcon = UIImageView()
    private let forwardIcon = UIImageView()

    private let highlightOverlay = UIView()
    /// Opaque row surface: swipe actions sit behind the sliding content view.
    private let backdrop = UIView()
    private let pinnedTint = UIView()
    private let separator = UIView()

    // MARK: - Init

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        // UIKit fills the edit mode's selection circle («Изм.») only for a cell with a selection style; the press is
        // drawn by highlightOverlay, so the selected backgrounds stay clear.
        selectionStyle = .default
        selectedBackgroundView = UIView()
        multipleSelectionBackgroundView = UIView()
        contentView.backgroundColor = .clear
        backdrop.backgroundColor = .appBackground
        pinnedTint.backgroundColor = Self.colorPinned
        pinnedTint.isHidden = true
        contentView.addSubview(backdrop)
        contentView.addSubview(pinnedTint)

        // Avatar (reuses existing UIAvatarView — initials gradient + optional image + online dot).
        contentView.addSubview(avatarView)
        storyOutline.lineWidth = 2.3
        contentView.addSubview(storyOutline)
        storyTap.addTarget(self, action: #selector(storyAvatarTapped))
        storyTap.isEnabled = false
        avatarView.isUserInteractionEnabled = true
        avatarView.addGestureRecognizer(storyTap)

        // Saved Messages: bookmark icon on top of accent-filled circle in place of avatar.
        savedBackground.backgroundColor = Self.colorAccentFill
        savedBackground.clipsToBounds = true
        savedBackground.isHidden = true
        contentView.addSubview(savedBackground)

        savedIcon.image = UIImage(
            systemName: "bookmark.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        )
        savedIcon.tintColor = .white
        savedIcon.contentMode = .center
        savedIcon.isHidden = true
        contentView.addSubview(savedIcon)

        // Top row — note: group conversations no longer get an inline
        // prefix icon here. They're distinguished by a badge baked into
        // the avatar (see `UIAvatarView.configure(..., isGroup:)`), so
        // every title aligns at the same x regardless of chat type.
        titleLabel.textColor = Self.colorPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(titleLabel)

        muteIcon.image = UIImage(
            systemName: "bell.slash.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        )
        muteIcon.tintColor = Self.colorMuted
        muteIcon.contentMode = .scaleAspectFit
        muteIcon.isHidden = true
        contentView.addSubview(muteIcon)
        markIcon.contentMode = .scaleAspectFit
        markIcon.isHidden = true
        contentView.addSubview(markIcon)

        dateLabel.textColor = Self.colorMuted
        dateLabel.textAlignment = .right
        contentView.addSubview(dateLabel)

        checksImageView.contentMode = .scaleAspectFit
        checksImageView.isHidden = true
        contentView.addSubview(checksImageView)

        // Bottom row
        previewLabel.textColor = Self.colorSecondary
        previewLabel.numberOfLines = 2
        previewLabel.lineBreakMode = .byTruncatingTail
        contentView.addSubview(previewLabel)
        typingDots.color = Self.colorAccent
        typingDots.isHidden = true
        contentView.addSubview(typingDots)

        badgeLabel.textColor = .pairxOnAccentFill
        badgeLabel.textAlignment = .center
        badgeLabel.textInsets = UIEdgeInsets(top: 2, left: 6, bottom: 2, right: 6)
        badgeLabel.clipsToBounds = true
        badgeLabel.isHidden = true
        contentView.addSubview(badgeLabel)
        mentionBadge.text = "@"
        mentionBadge.textColor = .pairxOnAccentFill
        mentionBadge.textAlignment = .center
        mentionBadge.backgroundColor = Self.colorAccentFill
        mentionBadge.clipsToBounds = true
        mentionBadge.isHidden = true
        contentView.addSubview(mentionBadge)

        // Pin glyph — sits in the bottom-right next to the unread badge.
        // Telegram shows it whenever the chat is pinned; on chats with
        // unread the badge takes priority on the far right and the pin
        // hugs its left edge.
        pinIcon.image = UIImage(
            systemName: "pin.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        pinIcon.tintColor = Self.colorMuted
        pinIcon.contentMode = .scaleAspectFit
        pinIcon.isHidden = true
        contentView.addSubview(pinIcon)

        // Forward glyph — prefixes the preview text when the latest
        // message is a forward. Standalone UIImageView (not embedded in
        // an NSAttributedString attachment) so vertical alignment is
        // independent of the body font's baseline metrics.
        forwardIcon.image = UIImage(
            systemName: "arrowshape.turn.up.right.fill",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        forwardIcon.tintColor = Self.colorMuted
        forwardIcon.contentMode = .scaleAspectFit
        forwardIcon.isHidden = true
        contentView.addSubview(forwardIcon)

        // Highlight
        highlightOverlay.backgroundColor = Self.colorHighlight
        highlightOverlay.alpha = 0
        highlightOverlay.isUserInteractionEnabled = false
        contentView.addSubview(highlightOverlay)

        separator.backgroundColor = Self.colorSeparator
        separator.isUserInteractionEnabled = false
        contentView.addSubview(separator)

        scanButton.setImage(UIImage(systemName: "qrcode.viewfinder", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)), for: .normal)
        scanButton.tintColor = .white
        scanButton.backgroundColor = PairxChatPalette.scannerButtonFill
        scanButton.layer.cornerRadius = Self.scanSide / 2
        scanButton.accessibilityLabel = Strings.Study.openScanner
        scanButton.isHidden = true
        scanButton.addAction(UIAction { [weak self] _ in self?.onScan?() }, for: .touchUpInside)
        contentView.addSubview(scanButton)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Configure

    /// Archive entry: grey box avatar, archived names as preview.
    private func applyScale() {
        guard appliedScaleGeneration != Self.scaleGeneration else { return }
        appliedScaleGeneration = Self.scaleGeneration
        let s = Self.scale
        titleLabel.font = .systemFont(ofSize: 16 * s, weight: .bold)
        dateLabel.font = .systemFont(ofSize: 14 * s)
        previewLabel.font = Self.previewFont
        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 12 * s, weight: .semibold)
        mentionBadge.font = .systemFont(ofSize: 13 * s, weight: .bold)
    }

    func configureRequests(count: Int, names: String, lastAt: Date?) {
        applyScale()
        avatarView.isHidden = true
        savedBackground.isHidden = false; savedIcon.isHidden = false
        savedBackground.backgroundColor = UIAvatarView.systemTone.fill
        savedIcon.tintColor = UIAvatarView.systemTone.ink
        savedIcon.image = UIImage(systemName: "tray.and.arrow.down.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 21, weight: .semibold))
        titleLabel.text = Strings.ChatList.requests
        muteIcon.isHidden = true; checksImageView.isHidden = true; forwardIcon.isHidden = true; pinIcon.isHidden = true
        dateLabel.text = lastAt.map { Self.stamp(for: $0) }; dateLabel.isHidden = lastAt == nil; dateLabel.textColor = Self.colorMuted
        previewLabel.attributedText = NSAttributedString(string: names, attributes: [.foregroundColor: Self.colorSecondary, .font: Self.previewFont])
        mentionBadge.isHidden = true
        badgeLabel.isHidden = count <= 0
        badgeLabel.text = count > 99 ? "99+" : "\(count)"
        // Grey muted pill — pending requests never use the red unread accent badge.
        badgeLabel.backgroundColor = Self.colorMuted
        pinnedTint.isHidden = true
        accessibilityLabel = Strings.ChatList.requestsLabel(Strings.ChatList.requestsCount(count))
        accessibilityTraits = [.button]
        setNeedsLayout()
    }

    func configureArchive(count: Int, unread: Int, names: String, lastAt: Date?, hidden: Bool) {
        applyScale()
        avatarView.isHidden = true
        savedBackground.isHidden = false; savedIcon.isHidden = false
        // «Тон в тон», as photos without a picture are: blue, or the page's grey while hidden with a swipe.
        savedBackground.backgroundColor = hidden ? Self.colorArchiveHidden : UIAvatarView.systemTone.fill
        savedIcon.tintColor = hidden ? Self.colorArchiveHiddenIcon : UIAvatarView.systemTone.ink
        savedIcon.image = UIImage(systemName: "archivebox.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold))
        titleLabel.text = Strings.ChatList.archive
        muteIcon.isHidden = true; checksImageView.isHidden = true; forwardIcon.isHidden = true; pinIcon.isHidden = true
        dateLabel.text = lastAt.map { Self.stamp(for: $0) }; dateLabel.isHidden = lastAt == nil; dateLabel.textColor = Self.colorMuted
        previewLabel.attributedText = NSAttributedString(string: names, attributes: [.foregroundColor: Self.colorSecondary, .font: Self.previewFont])
        mentionBadge.isHidden = true
        badgeLabel.isHidden = unread == 0
        badgeLabel.text = unread > 99 ? "99+" : "\(unread)"
        badgeLabel.backgroundColor = Self.colorMuted
        pinnedTint.isHidden = true
        accessibilityLabel = unread > 0 ? Strings.ChatList.archiveUnreadLabel(Strings.ChatList.chatsCount(count), unread) : Strings.ChatList.archiveLabel(Strings.ChatList.chatsCount(count))
        accessibilityTraits = [.button]
        setNeedsLayout()
    }

    /// Pairx: «Найти «имя»» in the chats' search, a public community not yet joined: a magnifier on the brand blue, as
    /// «Архив» draws its box, not initials taken from the words «Найти «…».
    func configureFindCommunity(name: String) {
        applyScale()
        avatarView.isHidden = true
        savedBackground.isHidden = false; savedIcon.isHidden = false
        savedBackground.backgroundColor = Self.colorAccentFill
        savedIcon.tintColor = .pairxOnAccentFill
        savedIcon.image = UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold))
        titleLabel.text = Strings.ChatList.find(name)
        muteIcon.isHidden = true; checksImageView.isHidden = true; forwardIcon.isHidden = true; pinIcon.isHidden = true
        dateLabel.isHidden = true
        previewLabel.attributedText = NSAttributedString(string: Strings.ChatList.publicCommunity(name),
                                                         attributes: [.foregroundColor: Self.colorSecondary, .font: Self.previewFont])
        mentionBadge.isHidden = true; badgeLabel.isHidden = true; pinnedTint.isHidden = true
        accessibilityLabel = Strings.ChatList.findLabel(name)
        accessibilityTraits = [.button]
        setNeedsLayout()
    }

    /// Built-in browser row in chat list search: open a typed website or search the query in the browser.
    func configureBrowserSearch(query: String, directURL: URL?, engineTitle: String?) {
        applyScale()
        avatarView.isHidden = true
        savedBackground.isHidden = false; savedIcon.isHidden = false
        savedBackground.backgroundColor = Self.colorAccentFill
        savedIcon.tintColor = .pairxOnAccentFill
        savedIcon.image = directURL != nil
            ? PairxGlyph.browser.image(side: 24)
            : UIImage(systemName: "magnifyingglass", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold))
        let title: String
        let subtitle: String
        if let directURL {
            let host = BrowserAddress.displayHost(for: directURL)
            title = Strings.Browser.openSite(host.isEmpty ? directURL.absoluteString : host)
            subtitle = directURL.absoluteString
        } else {
            title = Strings.Browser.searchQuery(query)
            subtitle = engineTitle ?? Strings.Browser.title
        }
        titleLabel.text = title
        muteIcon.isHidden = true; checksImageView.isHidden = true; forwardIcon.isHidden = true; pinIcon.isHidden = true
        dateLabel.isHidden = true
        previewLabel.attributedText = NSAttributedString(string: subtitle,
                                                         attributes: [.foregroundColor: Self.colorSecondary, .font: Self.previewFont])
        mentionBadge.isHidden = true; badgeLabel.isHidden = true; pinnedTint.isHidden = true
        accessibilityLabel = title
        accessibilityTraits = [.button]
        setNeedsLayout()
    }

    /// Local browser bookmark or regular history match shown in chat list search under «Браузер».
    func configureBrowserMatch(_ match: BrowserLibraryMatch, favicon: UIImage?) {
        applyScale()
        appIconMode = true
        avatarView.isHidden = true
        savedBackground.isHidden = false; savedIcon.isHidden = false
        if let favicon {
            savedBackground.backgroundColor = .pairxSurface
            savedIcon.contentMode = .scaleAspectFit
            savedIcon.image = favicon
        } else {
            let tone = UIAvatarView.tone(forSeed: UIAvatarView.colorSeed(id: nil, name: match.host.isEmpty ? match.title : match.host))
            savedBackground.backgroundColor = tone.fill
            savedIcon.tintColor = tone.ink
            savedIcon.contentMode = .center
            savedIcon.image = Self.letter(match.host.isEmpty ? match.title : match.host, color: tone.ink)
        }
        titleLabel.text = match.title
        titleLabel.textColor = Self.colorPrimary
        muteIcon.isHidden = true; checksImageView.isHidden = true; forwardIcon.isHidden = true; pinIcon.isHidden = true
        dateLabel.text = match.isBookmark ? Strings.Browser.bookmarks : Strings.Browser.history
        dateLabel.isHidden = false; dateLabel.textColor = Self.colorMuted
        previewLabel.attributedText = NSAttributedString(
            string: match.host.isEmpty ? match.url.absoluteString : match.host,
            attributes: [.foregroundColor: Self.colorSecondary, .font: Self.previewFont]
        )
        mentionBadge.isHidden = true; badgeLabel.isHidden = true; pinnedTint.isHidden = true
        accessibilityLabel = "\(match.title), \(match.host)"
        accessibilityTraits = [.button]
        setNeedsLayout()
    }

    /// Pairx: the built-in app for a university (AppPairx.swift) as a row: a mortarboard on the brand blue, its name and what
    /// it does; in the chats a scanner button on the right opens its scanner at once, and the row is tinted as a pinned one.
    func configurePairx(scanner: Bool, pinned: Bool) {
        applyScale()
        avatarView.isHidden = true
        savedBackground.isHidden = false; savedIcon.isHidden = false
        savedBackground.backgroundColor = Self.colorAccentFill
        savedIcon.tintColor = .pairxOnAccentFill
        savedIcon.image = UIImage(systemName: "graduationcap.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold))
        titleLabel.text = PairxEntry.name
        titleLabel.textColor = Self.colorPrimary
        muteIcon.isHidden = true; checksImageView.isHidden = true; forwardIcon.isHidden = true; pinIcon.isHidden = true
        dateLabel.isHidden = true; badgeLabel.isHidden = true; mentionBadge.isHidden = true
        pinnedTint.isHidden = !pinned
        previewLabel.attributedText = NSAttributedString(string: PairxEntry.summary, attributes: [.foregroundColor: Self.colorSecondary, .font: Self.previewFont])
        scanButton.isHidden = !scanner
        accessibilityLabel = Strings.Study.rowLabel(PairxEntry.name, PairxEntry.summary)
        accessibilityTraits = [.button]
        setNeedsLayout()
    }

    /// Pairx: a mini app the person added to the chats: its icon as a
    /// rounded square, as apps are drawn everywhere, its name and line; «приложение» where a chat has its time, so it never
    /// reads as a conversation. The icon comes later (`setAppIcon`); until then the app's letter on its colour.
    func configureChatApp(name: String, line: String, official: Bool) {
        applyScale()
        appIconMode = true
        avatarView.isHidden = true
        savedBackground.isHidden = false; savedIcon.isHidden = false
        let tone = UIAvatarView.tone(forSeed: UIAvatarView.colorSeed(id: nil, name: name))
        savedBackground.backgroundColor = tone.fill
        savedIcon.tintColor = tone.ink
        savedIcon.contentMode = .center
        savedIcon.image = Self.letter(name, color: tone.ink)
        titleLabel.text = name
        titleLabel.textColor = Self.colorPrimary
        muteIcon.isHidden = true; checksImageView.isHidden = true; forwardIcon.isHidden = true; pinIcon.isHidden = true
        badgeLabel.isHidden = true; mentionBadge.isHidden = true; pinnedTint.isHidden = true
        dateLabel.text = Strings.Apps.inChatsLabel; dateLabel.isHidden = false; dateLabel.textColor = Self.colorMuted
        previewLabel.attributedText = NSAttributedString(string: line, attributes: [.foregroundColor: Self.colorSecondary, .font: Self.previewFont])
        if official { prefixPreview(symbol: "checkmark.seal.fill", color: .systemBlue) }
        accessibilityLabel = "\(name), \(Strings.Apps.inChatsLabel). \(line)"
        accessibilityTraits = [.button]
        setNeedsLayout()
    }

    /// The app's own icon over its letter, once loaded.
    func setAppIcon(_ image: UIImage) {
        guard appIconMode else { return }
        savedIcon.contentMode = .scaleAspectFill
        savedIcon.image = image
    }

    private var appIconMode = false {
        didSet { setNeedsLayout() }
    }

    private static func letter(_ name: String, color: UIColor) -> UIImage? {
        let text = String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased() as NSString
        let font = UIFont.systemFont(ofSize: 24, weight: .semibold)
        let size = text.size(withAttributes: [.font: font])
        return UIGraphicsImageRenderer(size: size).image { _ in text.draw(at: .zero, withAttributes: [.font: font, .foregroundColor: color]) }
    }

    /// Pairx: a row of the calls tab (CallsListController), so that it reads as the chat list does: the person, the
    /// kind of the newest call after its arrow, the name red when the call was missed («Анна (3)» for a run of calls),
    /// and when it was.
    func configureCall(name: String, count: Int, avatarURL: String?, colorSeed: Int, missed: Bool, outgoing: Bool, summary: String, at: Date) {
        applyScale()
        avatarView.isHidden = false; savedBackground.isHidden = true; savedIcon.isHidden = true
        avatarView.isOnline = false
        avatarView.configure(url: avatarURL, name: name, colorSeed: colorSeed)
        titleLabel.text = count > 1 ? "\(name) (\(count))" : name
        titleLabel.textColor = missed ? .systemRed : Self.colorPrimary
        muteIcon.isHidden = true; checksImageView.isHidden = true; forwardIcon.isHidden = true; pinIcon.isHidden = true
        badgeLabel.isHidden = true; mentionBadge.isHidden = true; pinnedTint.isHidden = true
        markIcon.isHidden = true
        dateLabel.text = Self.stamp(for: at); dateLabel.isHidden = false; dateLabel.textColor = Self.colorMuted
        let arrow = UIImage(systemName: outgoing ? "arrow.up.right" : "arrow.down.left",
                            withConfiguration: UIImage.SymbolConfiguration(pointSize: 11 * Self.scale, weight: .bold))?.withTintColor(Self.colorSecondary, renderingMode: .alwaysOriginal)
        let line = NSMutableAttributedString()
        if let arrow {
            let attachment = NSTextAttachment(image: arrow)
            attachment.bounds = CGRect(x: 0, y: (Self.previewFont.capHeight - arrow.size.height) / 2, width: arrow.size.width, height: arrow.size.height)
            line.append(NSAttributedString(attachment: attachment))
            line.append(NSAttributedString(string: " "))
        }
        line.append(NSAttributedString(string: summary))
        line.addAttributes([.foregroundColor: Self.colorSecondary, .font: Self.previewFont], range: NSRange(location: 0, length: line.length))
        previewLabel.attributedText = line
        accessibilityLabel = "\(titleLabel.text ?? name), \(summary), \(dateLabel.text ?? "")"
        accessibilityTraits = [.button]
        setNeedsLayout()
    }

    /// Pairx: a community's row among the chats, as a group's row: its photo as a rounded square, its name, the last activity
    /// «#общий · Анна: текст» after «🔊 3» while people are in its voice channels, a dot for unread or «@» with the count of my
    /// mentions.
    func configureCommunity(_ s: SpaceSummary, photoURL: String?, activity: String) {
        applyScale()
        avatarView.isHidden = false; savedBackground.isHidden = true; savedIcon.isHidden = true
        avatarView.isOnline = false
        avatarView.cornerFraction = 0.3
        avatarView.configure(url: photoURL, name: s.title, colorSeed: UIAvatarView.colorSeed(id: s.id, name: s.title))
        titleLabel.text = s.title
        titleLabel.textColor = Self.colorPrimary
        muteIcon.isHidden = !s.is_muted; checksImageView.isHidden = true; forwardIcon.isHidden = true
        dateLabel.text = s.last_at.map { Self.stamp(for: Date(timeIntervalSince1970: $0)) }; dateLabel.isHidden = s.last_at == nil; dateLabel.textColor = Self.colorMuted
        // People in a voice room by the speaker symbol, not the 🔊 emoji (icons, not emoji).
        let line = NSMutableAttributedString()
        // Who waits to be let in, for those who decide, first: the row is where they learn of it.
        let requests = s.pending_requests ?? 0
        if requests > 0 {
            line.append(TextIcon.line("person.badge.clock", "\(requests) · ", font: Self.previewFont, color: Self.colorAccent))
        }
        if s.voice_people > 0 {
            line.append(TextIcon.line(CommunityKit.voiceSymbol, "\(s.voice_people) · ", font: Self.previewFont, color: Self.colorSecondary))
        }
        line.append(NSAttributedString(string: activity, attributes: [.foregroundColor: Self.colorSecondary, .font: Self.previewFont]))
        previewLabel.attributedText = line
        // The count of my mentions, as a chat's; unread without one is a dot, grey when it does not sound.
        mentionBadge.isHidden = s.unread_mentions == 0
        badgeLabel.isHidden = !(s.unread_mentions > 0 || s.unread)
        badgeLabel.text = s.unread_mentions > 0 ? (s.unread_mentions > 99 ? "99+" : "\(s.unread_mentions)") : " "
        badgeLabel.backgroundColor = s.is_muted ? Self.colorMuted : Self.colorAccentFill
        mentionBadge.backgroundColor = s.is_muted ? Self.colorMuted : Self.colorAccentFill
        spokenMentions = 0
        pinIcon.isHidden = !s.is_pinned || !badgeLabel.isHidden
        pinnedTint.isHidden = !s.is_pinned
        accessibilityLabel = [Strings.ChatList.communityLabel(s.title), s.is_pinned ? Strings.ChatList.pinnedF : nil, s.unread ? Strings.ChatList.hasUnread : nil,
                              s.unread_mentions > 0 ? Strings.ChatList.mentions(Int(s.unread_mentions)) : nil, s.is_muted ? Strings.ChatList.muted : nil,
                              requests > 0 ? Strings.Chat.joinRequestsCount(requests) : nil, s.voice_people > 0 ? Strings.ChatList.inVoice(Int(s.voice_people)) : nil, activity].compactMap { $0 }.joined(separator: ", ")
        accessibilityTraits = [.button]
        setNeedsLayout()
    }

    /// Pairx: the call going on, over the calls tab's rows: a green phone in the photo's place, a tap brings it back.
    func configureOngoingCall(title: String) {
        applyScale()
        avatarView.isHidden = true
        savedBackground.isHidden = false; savedIcon.isHidden = false
        savedBackground.backgroundColor = .systemGreen
        savedIcon.tintColor = .white
        savedIcon.image = UIImage(systemName: "phone.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold))
        titleLabel.text = title
        titleLabel.textColor = Self.colorPrimary
        muteIcon.isHidden = true; checksImageView.isHidden = true; forwardIcon.isHidden = true; pinIcon.isHidden = true
        badgeLabel.isHidden = true; mentionBadge.isHidden = true; pinnedTint.isHidden = true; dateLabel.isHidden = true
        previewLabel.attributedText = NSAttributedString(string: Strings.ChatList.callOngoing, attributes: [.foregroundColor: UIColor.systemGreen, .font: Self.previewFont])
        accessibilityLabel = Strings.ChatList.callOngoingLabel(title)
        accessibilityTraits = [.button]
        setNeedsLayout()
    }

    /// `found`: a search result, whose line is what was found and not what goes on in the chat (typing, a draft).
    func configure(item: ChatListItem, isOnline: Bool, currentUserId: Int?, found: Bool = false) {
        applyScale()
        savedBackground.backgroundColor = UIAvatarView.systemTone.fill
        savedIcon.tintColor = UIAvatarView.systemTone.ink
        savedIcon.image = NotesGlyph.image(side: Self.avatarSize)
        let markedUnread: Bool = { if case .dm(let c) = item { return c.markedUnread }; return false }()
        let hasUnread = item.unreadCount > 0
        let isMine: Bool = {
            guard let sid = item.lastMessageSenderId, let uid = currentUserId else { return false }
            return sid == uid
        }()

        // Avatar / saved bubble.
        if item.isSaved {
            avatarView.isHidden = true
            savedBackground.isHidden = false
            savedIcon.isHidden = false
        } else {
            avatarView.isHidden = false
            savedBackground.isHidden = true
            savedIcon.isHidden = true
            avatarView.isOnline = !item.isGroup && isOnline
            // A person keeps one colour everywhere (their id), a group its own.
            // Pairx: a group's avatar carries no badge.
            avatarView.configure(
                url: item.avatarUrl,
                name: item.name,
                colorSeed: item.colorSeed
            )
        }

        // Title line
        titleLabel.text = item.isSaved ? Strings.ChatList.notes : item.name
        muteIcon.isHidden = !item.isMuted
        if case .dm(let c) = item, c.isOfficial {
            // An official account of Zeyt (@Bots): the blue check after the name.
            markIcon.image = OfficialMark.image(pointSize: titleLabel.font.pointSize)
            markIcon.isHidden = false
            markIcon.accessibilityLabel = Strings.Bots.officialMark
        } else {
            markIcon.isHidden = true
        }

        // Date
        if let date = item.lastMessageAt {
            dateLabel.text = Self.stamp(for: date)
            dateLabel.textColor = Self.colorMuted
            dateLabel.isHidden = false
        } else {
            dateLabel.text = nil
            dateLabel.isHidden = true
        }

        // Read checkmarks (outgoing last message; in a group, read by anyone). Render the
        // same double-check image the chat-bubble footer uses, so the
        // preview and the bubble glyphs match pixel-for-pixel.
        // Pairx: a message here did not go out. The row shows it as the last one, with a red mark by the date.
        let unsent = ChatListStore.shared.unsentText(for: item.id) != nil
        // The same chat still in this row and on screen: what changes in it dissolves (the tick turning into two,
        // the last message giving way to «печатает» and back) instead of changing between two frames.
        let sameChat = badgeOwner == item.id && window != nil && !UIAccessibility.isReduceMotionEnabled
        func dissolve(_ view: UIView) {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.18
            view.layer.add(fade, forKey: "dissolve")
        }
        // The notes have one reader: no ticks beside them, only the mark of what is not sent.
        let checks = unsent ? 3 : isMine && !item.isSaved ? (item.lastMessageIsRead ? 2 : 1) : 0
        if sameChat, checks != shownChecks { dissolve(checksImageView) }
        shownChecks = checks
        if unsent {
            checksImageView.image = Self.unsentMark
            checksImageView.isHidden = false
        } else if checks > 0 {
            let color: UIColor = item.lastMessageIsRead ? Self.colorAccent : Self.colorMuted
            checksImageView.image = item.lastMessageIsRead
                ? ChatMessageCell.doubleCheck(color: color)
                : ChatMessageCell.singleCheck(color: color)
            checksImageView.isHidden = false
        } else {
            checksImageView.isHidden = true
            checksImageView.image = nil
        }

        // Preview + forward-icon decision (linked: icon only appears
        // alongside the regular text/attachment preview, not in front of
        // a typing/draft override).
        let preview = buildPreview(for: item, hasUnread: hasUnread, found: found)
        if sameChat, previewLabel.attributedText?.string != preview.text.string { dissolve(previewLabel) }
        previewLabel.attributedText = preview.text
        forwardIcon.isHidden = !preview.showForwardIcon

        // Badge; a chat marked unread by hand shows an empty dot.
        // The same chat still in this row and on screen: its badge comes, counts and goes with a motion. A row
        // given to another chat, or drawn off screen, just shows what is true.
        let badgeText: String? = hasUnread ? (item.unreadCount > 99 ? "99+" : "\(item.unreadCount)") : markedUnread ? "" : nil
        let moves = badgeOwner == item.id && window != nil && !UIAccessibility.isReduceMotionEnabled
        let badgeWas = shownBadge
        badgeOwner = item.id
        shownBadge = badgeText
        if let badgeText {
            badgeLabel.isHidden = false
            badgeLabel.text = badgeText
            badgeLabel.backgroundColor = item.isMuted ? Self.colorMuted : Self.colorAccentFill
            if moves, badgeWas == nil {
                // Pops out of nothing.
                let pop = CASpringAnimation(keyPath: "transform.scale")
                pop.fromValue = 0.3; pop.toValue = 1
                pop.damping = 12; pop.stiffness = 300; pop.mass = 0.8
                pop.duration = pop.settlingDuration
                badgeLabel.layer.add(pop, forKey: "badge")
            } else if moves, badgeWas != badgeText {
                // The count changed: the number dissolves into the new one and the pill nudges.
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.18
                badgeLabel.layer.add(fade, forKey: "count")
                let nudge = CAKeyframeAnimation(keyPath: "transform.scale")
                nudge.values = [1, 1.15, 0.97, 1]
                nudge.keyTimes = [0, 0.35, 0.7, 1]
                nudge.duration = 0.3
                badgeLabel.layer.add(nudge, forKey: "badge")
            }
        } else {
            // Read: the badge shrinks away. Its picture does, so the row is laid out without it at once.
            if moves, badgeWas != nil, !badgeLabel.isHidden, let picture = badgeLabel.snapshotView(afterScreenUpdates: false) {
                picture.frame = badgeLabel.frame
                contentView.addSubview(picture)
                UIView.animate(withDuration: 0.18, delay: 0, options: .curveEaseIn) {
                    picture.transform = CGAffineTransform(scaleX: 0.3, y: 0.3)
                    picture.alpha = 0
                } completion: { _ in picture.removeFromSuperview() }
            }
            badgeLabel.isHidden = true
            badgeLabel.text = nil
        }

        mentionBadge.isHidden = item.unreadMentions == 0
        mentionBadge.backgroundColor = item.isMuted ? Self.colorMuted : Self.colorAccentFill
        if item.unreadMentions > 0 { spokenMentions = item.unreadMentions } else { spokenMentions = 0 }

        // Pin glyph — visible only when there's no unread badge to keep
        // the right column uncluttered (badge wins; pin status is still
        // implied by the row position above unpinned chats).
        pinIcon.isHidden = !item.isPinned || hasUnread || markedUnread
        pinnedTint.isHidden = !item.isPinned

        let title = item.isSaved ? Strings.ChatList.notes : item.name
        let previewText = item.lastMessageText?.isEmpty == false ? item.lastMessageText! : nil
        var spoken = previewText.map { "\(title), \($0)" } ?? title
        if let date = dateLabel.text, !date.isEmpty { spoken += ", \(date)" }
        if unsent { spoken += ", " + Strings.ChatList.notSent }
        if hasUnread { spoken += ", " + Strings.ChatList.unread(item.unreadCount) }
        if spokenMentions > 0 { spoken += ", " + Strings.ChatList.mentions(spokenMentions) }
        else if markedUnread { spoken += ", " + Strings.ChatList.markedUnread }
        if item.isPinned { spoken += ", " + Strings.ChatList.pinnedM }
        if item.isMuted { spoken += ", " + Strings.ChatList.muted }
        accessibilityLabel = spoken
        accessibilityTraits = [.button]

        setNeedsLayout()
    }

    /// Result of `buildPreview` — the rendered preview string plus
    /// whether the cell should show the forward arrow glyph alongside.
    /// Glyph is only set when the regular text preview wins (no
    /// typing / draft override).
    private struct PreviewResult {
        let text: NSAttributedString
        let showForwardIcon: Bool
    }

    private func buildPreview(for item: ChatListItem, hasUnread: Bool, found: Bool) -> PreviewResult {
        // Priority over the normal preview, in order:
        //   1. someone is typing in this chat → "<name> печатает…" (accent)
        //   2. we have an unsent draft here → "Черновик: <text>" (red label)
        // Otherwise fall through to the regular text/attachment preview.

        if !found, let typing = ChatListStore.shared.typingText(for: item.id) {
            return PreviewResult(text: typingPreview(typing), showForwardIcon: false)
        }
        if !found, let unsent = ChatListStore.shared.unsentText(for: item.id) {
            return PreviewResult(text: NSAttributedString(string: unsent, attributes: [.foregroundColor: Self.colorSecondary, .font: Self.previewFont]), showForwardIcon: false)
        }
        if !found, let draft = ChatListStore.shared.draftText(for: item.id) {
            return PreviewResult(text: draftPreview(text: draft), showForwardIcon: false)
        }

        // Fall back to an attachment-type placeholder if the last message
        // has no text. DM protos used to send an empty string here for
        // photo/video-only messages; now the server also sends
        // `last_message_attachment_type` so we can render the same
        // placeholder the chat cell would show ("📷 Фото", etc.).
        let effectiveText: String? = {
            if let t = item.lastMessageText, !t.isEmpty { return t }
            if let type = item.lastMessageAttachmentType {
                switch type {
                case .image: return L10n.chatPreview.photo
                case .gif: return L10n.chatPreview.gif
                case .video: return L10n.chatPreview.video
                case .videoCircle: return L10n.chatPreview.videoCircle
                case .voice: return L10n.chatPreview.voice
                case .file: return L10n.chatPreview.file
                case .call: return Strings.ChatList.callPreview
                }
            }
            // Last fallback: caption-less forward (no text, no attachment).
            // Server sets `lastMessageIsForward` when the underlying message
            // has `forward_from_name`, so the chat-list can show a localized
            // placeholder instead of an empty row.
            if item.lastMessageIsForward { return L10n.chatPreview.forwarded }
            return nil
        }()

        if let text = effectiveText, !text.isEmpty {
            let result = NSMutableAttributedString()

            if let sender = item.lastMessageSenderName, !sender.isEmpty {
                result.append(NSAttributedString(
                    string: "\(sender): ",
                    attributes: [.foregroundColor: Self.colorMuted]
                ))
            }
            let textColor = Self.colorSecondary
            // «🧩 Очередь», «📊 Когда?», «📞 Звонок»: the kind's icon in place of the emoji mark.
            if let marked = PreviewMark.attributed(text, font: Self.previewFont, color: textColor) {
                result.append(marked)
                return PreviewResult(text: result, showForwardIcon: item.lastMessageIsForward)
            }
            // Render message formatting (bold/italic/code/…)
            // in chat-list previews, at the preview's own size, links not underlined.
            let baseFont = Self.previewFont
            // Entities apply only to the ORIGINAL message text. When
            // `text` is a synthesized attachment placeholder ("📷 Фото"),
            // drop the entity spans — they'd point into character offsets
            // that don't exist here.
            let usingRealText = (item.lastMessageText?.isEmpty == false)
            let previewEntities = usingRealText ? item.lastMessageEntities : []
            let previewText = MessageTextRenderer.render(
                text: text,
                entities: previewEntities,
                baseFont: baseFont,
                boldFont: ChatMessageCell.boldFont(matching: baseFont),
                italicFont: ChatMessageCell.italicFont(matching: baseFont),
                boldItalicFont: ChatMessageCell.boldItalicFont(matching: baseFont),
                monospaceFont: ChatMessageCell.monospaceFont(matching: baseFont),
                baseColor: textColor,
                linkColor: textColor // same color → no underline
            )
            // Strip paragraph styles — chat-list is a single-line label.
            let mutable = NSMutableAttributedString(attributedString: previewText)
            let fullRange = NSRange(location: 0, length: mutable.length)
            mutable.removeAttribute(NSAttributedString.Key.paragraphStyle, range: fullRange)
            mutable.removeAttribute(NSAttributedString.Key.backgroundColor, range: fullRange)
            result.append(mutable)
            return PreviewResult(text: result, showForwardIcon: item.lastMessageIsForward)
        }
        if item.isGroup, let count = item.memberCount {
            return PreviewResult(
                text: NSAttributedString(
                    string: PairxChatController.members(count),
                    attributes: [.foregroundColor: Self.colorMuted]
                ),
                showForwardIcon: false
            )
        }
        return PreviewResult(text: NSAttributedString(string: ""), showForwardIcon: false)
    }

    /// "Анна печатает…" (group) or "печатает…" (DM), as the store words it. Accent-coloured
    /// so it stands out from regular previews.
    private func typingPreview(_ label: String) -> NSAttributedString {
        let word = label.hasSuffix("…") ? String(label.dropLast()) : label
        typingText = word
        return NSAttributedString(
            string: word,
            attributes: [
                .foregroundColor: Self.colorAccent,
                .font: Self.previewFont,
            ]
        )
    }

    /// "Черновик: <text>" — red label, body text in regular secondary
    /// colour.
    private func draftPreview(text: String) -> NSAttributedString {
        let result = NSMutableAttributedString()
        result.append(NSAttributedString(
            string: "\(L10n.chatPreview.draft): ",
            attributes: [
                .foregroundColor: Self.colorDraft,
                .font: Self.previewFont,
            ]
        ))
        result.append(NSAttributedString(
            string: text,
            attributes: [
                .foregroundColor: Self.colorSecondary,
                .font: Self.previewFont,
            ]
        ))
        return result
    }

    // MARK: - Manual frame layout

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        highlightOverlay.frame = bounds
        backdrop.frame = bounds
        // The cell's whole width: in edit mode the content moves right for the selection circle, and the pinned band
        // still runs under the circle.
        pinnedTint.frame = CGRect(x: -contentView.frame.minX, y: 0, width: self.bounds.width, height: bounds.height)
        let scale = window?.screen.scale ?? traitCollection.displayScale
        let hairline = 1 / max(1, scale)

        // Avatar — centered vertically, 16pt from left.
        let avatarY = ((bounds.height - Self.avatarSize) / 2).rounded()
        let avatarFrame = CGRect(
            x: Self.horizontalPadding,
            y: avatarY,
            width: Self.avatarSize,
            height: Self.avatarSize
        )
        // With stories the photo shrinks inside the ring, which keeps the photo's place.
        let ringed = storyOutline.ring != nil && !avatarView.isHidden
        // The avatar draws itself at 60 pt: a smaller row scales it, as the ring does.
        let photoScale = Self.avatarSize / 60 * (ringed ? 52 / 60 : 1)
        avatarView.transform = .identity
        avatarView.frame = CGRect(x: avatarFrame.midX - 30, y: avatarFrame.midY - 30, width: 60, height: 60)
        avatarView.transform = photoScale == 1 ? .identity : CGAffineTransform(scaleX: photoScale, y: photoScale)
        storyOutline.frame = avatarFrame
        storyOutline.isHidden = !ringed
        savedBackground.frame = avatarFrame
        // An app is a rounded square, as its icon is everywhere; everything else here is a circle.
        savedBackground.layer.cornerRadius = appIconMode ? Self.avatarSize * 0.26 : Self.avatarSize / 2
        savedIcon.frame = avatarFrame
        savedIcon.layer.cornerRadius = appIconMode ? Self.avatarSize * 0.26 : 0
        savedIcon.clipsToBounds = appIconMode

        // Right-side content column; Pairx's scanner button takes the right edge.
        let contentX = avatarFrame.maxX + Self.avatarTrailingGap
        var rightMax = bounds.width - Self.horizontalPadding
        if !scanButton.isHidden {
            scanButton.frame = CGRect(x: rightMax - Self.scanSide, y: ((bounds.height - Self.scanSide) / 2).rounded(), width: Self.scanSide, height: Self.scanSide)
            rightMax = scanButton.frame.minX - 12
        }

        // ── Top row: [group-icon?] title [mute?] ... [checks?] [date?]
        let topRowY: CGFloat = Self.topPadding
        let topRowHeight = (20 * Self.scale).rounded()
        separator.frame = CGRect(x: contentX, y: bounds.height - hairline, width: bounds.width - contentX, height: hairline)

        var topRightCursor = rightMax
        if !dateLabel.isHidden {
            dateLabel.sizeToFit()
            let dw = min(dateLabel.bounds.width, 120)
            dateLabel.frame = CGRect(
                x: topRightCursor - dw,
                y: topRowY + 2,
                width: dw,
                height: dateLabel.bounds.height
            )
            topRightCursor = dateLabel.frame.minX - 4
        }
        if !checksImageView.isHidden, let img = checksImageView.image {
            let cw = img.size.width
            let ch = img.size.height
            checksImageView.frame = CGRect(
                x: topRightCursor - cw,
                y: topRowY + ((topRowHeight - ch) / 2).rounded(),
                width: cw, height: ch
            )
            topRightCursor = checksImageView.frame.minX - 4
        }

        let titleX = contentX

        // Reserve space for mute icon if shown; clamp title width accordingly.
        let markSize = markIcon.image.map { Self.markSize($0) } ?? .zero
        let muteReserve: CGFloat = (muteIcon.isHidden ? 0 : (Self.iconSize + 4)) + (markIcon.isHidden ? 0 : markSize.width + 4)
        let titleMaxW = max(0, topRightCursor - titleX - muteReserve)
        // A chat with nothing in it yet (a new account's «Избранное»): the title alone, centred beside the avatar
        // rather than over an empty line.
        let empty = (previewLabel.attributedText?.length ?? 0) == 0 && dateLabel.isHidden && badgeLabel.isHidden && mentionBadge.isHidden
        let titleY = empty ? ((bounds.height - topRowHeight) / 2).rounded() : topRowY
        titleLabel.frame = CGRect(x: titleX, y: titleY, width: titleMaxW, height: topRowHeight)

        var afterTitle = titleX + min(titleLabel.intrinsicContentSize.width, titleMaxW) + 4
        if !markIcon.isHidden {
            markIcon.frame = CGRect(x: afterTitle, y: titleY + ((topRowHeight - markSize.height) / 2).rounded(), width: markSize.width, height: markSize.height)
            afterTitle = markIcon.frame.maxX + 4
        }
        if !muteIcon.isHidden {
            muteIcon.frame = CGRect(
                x: afterTitle,
                y: titleY + ((topRowHeight - Self.iconSize) / 2).rounded(),
                width: Self.iconSize, height: Self.iconSize
            )
        }

        // ── Text below the title; badge and pin hug the bottom of the column.
        let bottomRowY = topRowY + topRowHeight - 2
        let bottomRowHeight = (20 * Self.scale).rounded()
        let accessoryY = Self.contentBottom - bottomRowHeight

        var bottomRightCursor = rightMax
        if !badgeLabel.isHidden {
            let textSize = (badgeLabel.text as NSString?)?.size(withAttributes: [.font: badgeLabel.font!]) ?? .zero
            let badgeH = bottomRowHeight
            let badgeW = max(badgeH, textSize.width + 12)
            badgeLabel.frame = CGRect(
                x: bottomRightCursor - badgeW,
                y: accessoryY + ((bottomRowHeight - badgeH) / 2).rounded(),
                width: badgeW, height: badgeH
            )
            badgeLabel.layer.cornerRadius = badgeH / 2
            bottomRightCursor = badgeLabel.frame.minX - 6
        }
        if !mentionBadge.isHidden {
            mentionBadge.frame = CGRect(x: bottomRightCursor - bottomRowHeight, y: accessoryY, width: bottomRowHeight, height: bottomRowHeight)
            mentionBadge.layer.cornerRadius = bottomRowHeight / 2
            bottomRightCursor = mentionBadge.frame.minX - 6
        }
        if !pinIcon.isHidden {
            let pinSize: CGFloat = 14
            pinIcon.frame = CGRect(
                x: bottomRightCursor - pinSize,
                y: accessoryY + ((bottomRowHeight - pinSize) / 2).rounded(),
                width: pinSize, height: pinSize
            )
            bottomRightCursor = pinIcon.frame.minX - 6
        }

        // Forward arrow lives at the LEFT edge of the bottom row, with
        // the preview label shifted right to make room. Standalone view
        // (not a text attachment) so its vertical centering is exact
        // regardless of font metrics.
        var previewX = contentX
        if !forwardIcon.isHidden {
            let fwdSize: CGFloat = 13
            forwardIcon.frame = CGRect(
                x: contentX,
                y: bottomRowY + ((bottomRowHeight - fwdSize) / 2).rounded(),
                width: fwdSize, height: fwdSize
            )
            previewX = forwardIcon.frame.maxX + 4
        }
        let previewW = max(0, bottomRightCursor - previewX)
        // Top-align: a one-line preview stays under the title, not centred.
        let previewH = min(previewLabel.sizeThatFits(CGSize(width: previewW, height: .greatestFiniteMagnitude)).height,
                           ceil(Self.previewFont.lineHeight * 2))
        previewLabel.frame = CGRect(x: previewX, y: bottomRowY, width: previewW, height: max(bottomRowHeight, previewH))
        layoutTypingDots(lineHeight: previewH)
    }

    /// After the typing words, on their baseline, while the preview is them.
    private func layoutTypingDots(lineHeight: CGFloat) {
        let typing = typingText != nil && previewLabel.attributedText?.string == typingText
        typingDots.isHidden = !typing
        guard typing, let word = typingText else { return }
        let font = Self.previewFont
        let frame = previewLabel.frame
        let size = TypingDotsView.size
        let width = min(ceil((word as NSString).size(withAttributes: [.font: font]).width), max(0, frame.width - size.width - 2))
        let top = frame.minY + (frame.height - min(frame.height, lineHeight)) / 2
        typingDots.frame = CGRect(x: frame.minX + width + 2, y: top + font.ascender - size.height + 1, width: size.width, height: size.height)
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        let target: CGFloat = highlighted ? 1 : 0
        if animated {
            UIView.animate(withDuration: 0.15, delay: highlighted ? 0 : 0.05, options: .curveEaseOut) {
                self.highlightOverlay.alpha = target
            }
        } else {
            highlightOverlay.alpha = target
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        badgeOwner = nil
        shownBadge = nil
        avatarView.cornerFraction = nil
        titleLabel.text = nil
        titleLabel.textColor = Self.colorPrimary
        markIcon.isHidden = true
        markIcon.image = nil
        previewLabel.attributedText = nil
        typingText = nil
        typingDots.isHidden = true
        dateLabel.text = nil
        checksImageView.image = nil
        checksImageView.isHidden = true
        badgeLabel.text = nil
        muteIcon.isHidden = true
        badgeLabel.isHidden = true
        pinIcon.isHidden = true
        forwardIcon.isHidden = true
        savedBackground.isHidden = true
        savedIcon.isHidden = true
        avatarView.isHidden = false
        showsSeparator = true
        storyRing = nil
        onStoryAvatar = nil
        scanButton.isHidden = true
        onScan = nil
        appIconMode = false
        savedIcon.contentMode = .center
    }

    @objc private func storyAvatarTapped() { onStoryAvatar?() }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = .autoupdatingCurrent; f.timeStyle = .short; f.dateStyle = .none; return f
    }()
    private static let weekdayFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = .autoupdatingCurrent; f.setLocalizedDateFormatFromTemplate("EE"); return f
    }()
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = .autoupdatingCurrent; f.dateStyle = .short; f.timeStyle = .none; return f
    }()

    /// Chat-list stamp: time today, weekday within a week, else a date.
    static func stamp(for date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        // The app's language can change while the app runs (AppLanguage): the formatters take it at each use.
        if timeFormatter.locale != AppLanguage.locale {
            for formatter in [timeFormatter, weekdayFormatter, dayFormatter] { formatter.locale = AppLanguage.locale }
            weekdayFormatter.setLocalizedDateFormatFromTemplate("EE")
        }
        if calendar.isDate(date, inSameDayAs: now) { return timeFormatter.string(from: date) }
        let today = calendar.startOfDay(for: now)
        if date < today, let weekAgo = calendar.date(byAdding: .day, value: -6, to: today), date >= weekAgo {
            return weekdayFormatter.string(from: date).capitalized
        }
        return dayFormatter.string(from: date)
    }
}

// MARK: - PaddedLabel (badge with insets)

/// UILabel variant that honours `textInsets` in intrinsic / text-rect sizing.
/// Used to give the unread badge pill-shaped padding around its number.
private extension UILabel {
    private static var textInsetsKey: UInt8 = 0

    var textInsets: UIEdgeInsets {
        get {
            (objc_getAssociatedObject(self, &Self.textInsetsKey) as? NSValue)?.uiEdgeInsetsValue ?? .zero
        }
        set {
            objc_setAssociatedObject(self, &Self.textInsetsKey, NSValue(uiEdgeInsets: newValue), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            invalidateIntrinsicContentSize()
        }
    }
}
