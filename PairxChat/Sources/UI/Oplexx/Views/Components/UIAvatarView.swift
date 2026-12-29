// Adapted from Oplexx Views/Components/UIAvatarView.swift; upstream provenance: ../../../Upstream/manifest.json
import UIKit

/// Pure UIKit avatar view — circular image with initials fallback and online indicator.
/// Used directly in UIKit screens; SwiftUI `AvatarView` wraps this via UIViewRepresentable.
final class UIAvatarView: UIView {

    // MARK: - Public properties

    var avatarSize: CGFloat = 40 {
        didSet {
            invalidateIntrinsicContentSize(); setNeedsLayout()
            // The photo was decoded for a smaller circle.
            if avatarSize > oldValue, let url = currentImageURL { loadImage(from: url) }
        }
    }
    /// The corner as a part of the side; nil: a circle.
    var cornerFraction: CGFloat? { didSet { setNeedsLayout() } }
    var isOnline: Bool = false { didSet { onlineDot.isHidden = !isOnline; setNeedsLayout() } }
    var showRing: Bool = false { didSet { updateRing() } }

    // MARK: - Private views

    private let imageView = UIImageView()
    private let initialsLabel = UILabel()
    private let initialsBackground = UIView()
    private let onlineDot = UIView()
    private let ringLayer = CAShapeLayer()
    private let groupBadge = UIView()
    private let groupBadgeIcon = UIImageView()
    private var isGroupBadgeVisible = false

    /// URL the view is currently showing / loading. `configure(url:name:)`
    /// no-ops when the same URL comes in again — that's the common case
    /// (cell reuse, view-model refresh, pull-to-refresh) and reloading
    /// would cause the avatar to flash initials before the network swap.
    private var currentImageURL: URL?
    /// Whose photo was asked for last.
    private var shownOwner: String?
    /// The address last given and the URL made of it (`configure`).
    private var lastAddress: (text: String, url: URL?)?
    /// Which loading of a photo is the latest: an earlier one that ends after it shows nothing.
    private var photoLoad = 0

    // MARK: - Colors

    private let cardColor = UIColor.pairxSurface // bgSecondary

    // The accent, when no `colorSeed` is supplied (Saved Messages, unauthenticated states).
    private static let defaultTop = UIColor.pairxAccentFill

    /// Pairx's seven avatar hues, in the order people's chosen colours are stored (AvatarColors): terracotta, ochre,
    /// indigo, green, teal, blue, plum. Muted on purpose, and drawn «тон в тон»: initials in the
    /// hue's deep shade on a pale shade of it, the dark theme the other way round, instead of Telegram's bright
    /// gradients under white letters.
    private static let hues: [(base: UInt32, lightFill: UInt32, lightInk: UInt32, darkFill: UInt32, darkInk: UInt32)] = [
        (0xCF5536, 0xEEDCDB, 0x953D27, 0x4E2C28, 0xF39B81),
        (0xC9850F, 0xEDE4D4, 0x91600B, 0x4C3B1C, 0xF0C063),
        (0x5F52D4, 0xDCDCF4, 0x443B99, 0x2D2C57, 0xAFA6FF),
        (0x5A9A3B, 0xDBE7DB, 0x416F2A, 0x2B412A, 0x9FD27F),
        (0x13998A, 0xD0E7E8, 0x0E6E63, 0x164141, 0x6FD6C8),
        (0x2F6FE4, 0xD4E0F6, 0x2250A4, 0x1E345C, 0x8DB2FF),
        (0x9C4A90, 0xE6DAE9, 0x703568, 0x3F2943, 0xE19BD6),
    ]
    private static let tones: [(fill: UIColor, ink: UIColor)] = hues.map { hue in
        let fill = UIColor { $0.userInterfaceStyle == .dark ? rgb(hue.darkFill) : rgb(hue.lightFill) }
        let ink = UIColor { $0.userInterfaceStyle == .dark ? rgb(hue.darkInk) : rgb(hue.lightInk) }
        return (fill, ink)
    }
    /// The hue itself, slightly deeper at the bottom: large surfaces under white text (the profile cover, the call
    /// screen) and colour swatches.
    private static let palette: [(top: UIColor, bottom: UIColor)] = hues.map { hue in
        let base = rgb(hue.base)
        var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        base.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
        return (base, UIColor(hue: h, saturation: sat, brightness: b * 0.88, alpha: a))
    }
    /// The gradient under white initials in the chat's header, as Messages': the hue let down with white at the top, itself at
    /// the foot, and about half as bright in the dark theme (measured on iOS 26.5). Without a seed, grey.
    static func initialsGradient(forSeed seed: Int?, dark: Bool) -> (top: UIColor, bottom: UIColor) {
        let base = seed.map { hues[paletteIndex(forSeed: $0)].base } ?? 0x7E828F
        let shade = { (white: UInt32, light: UInt32) -> UIColor in
            let channel = { (shift: UInt32) -> UInt32 in
                let part = (base >> shift) & 255
                return ((part + (255 - part) * white / 100) * light / 100) << shift
            }
            return rgb(channel(16) | channel(8) | channel(0))
        }
        return (shade(45, dark ? 55 : 100), shade(0, dark ? 55 : 100))
    }
    private static func rgb(_ value: UInt32) -> UIColor {
        UIColor(red: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255, blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    /// The seed of a person or chat everywhere it is drawn: its numeric id, or for a name without one a hash that,
    /// unlike `hashValue`, is the same on every launch.
    static func colorSeed(id: String?, name: String) -> Int {
        // A real id may carry a colour its owner chose (AvatarColors): asked for once it is drawn.
        if let id, let value = Int(id) { AvatarColors.shared.want(value); return value }
        // FNV-1a over the UTF-8 bytes: Cyrillic names, whose letters differ little, still spread over the colours.
        return Int(name.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 })
    }

    /// Stable color lookup. Exposed so other surfaces (chat header,
    /// search results) can match the chat-list color when needed.
    static func paletteGradient(forSeed seed: Int) -> (top: UIColor, bottom: UIColor) { palette[paletteIndex(forSeed: seed)] }
    /// Initials' colours «тон в тон», following the theme: `fill` under the letters, `ink` for them.
    /// Pairx's own rows (Archive, Notes, saved): neutral in the monochrome language — the secondary grey
    /// with the text colour on it, not a hue that reads as a person.
    static let systemTone: (fill: UIColor, ink: UIColor) = (
        UIColor { PairxChatPalette.resolved(dark: $0.userInterfaceStyle == .dark).secondary },
        UIColor { PairxChatPalette.resolved(dark: $0.userInterfaceStyle == .dark).text })
    static func tone(forSeed seed: Int) -> (fill: UIColor, ink: UIColor) { tones[paletteIndex(forSeed: seed)] }

    /// Which of the seven colours a seed takes: the id modulo seven. Neighbouring ids get
    /// different colours, and ids whose low bits are zero still spread, seven being odd. A group author's name
    /// uses the same one as their avatar.
    static func paletteIndex(forSeed seed: Int) -> Int { AvatarColors.shared.index(seed) ?? countedIndex(forSeed: seed) }
    /// The colour counted from the seed alone, before anyone chose one («Авто» in the profile editor).
    static func countedIndex(forSeed seed: Int) -> Int { Int(seed.magnitude % UInt(palette.count)) }
    static var paletteCount: Int { palette.count }
    static func paletteGradient(index: Int) -> (top: UIColor, bottom: UIColor) { palette[min(max(index, 0), palette.count - 1)] }

    /// Layer colours do not follow the theme by themselves: the ring and the borders of the online dot and the group
    /// badge are resolved again when it changes, or they kept the light card colour in the dark theme.
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        let card = cardColor.resolvedColor(with: traitCollection).cgColor
        ringLayer.strokeColor = card
        onlineDot.layer.borderColor = card
        groupBadge.layer.borderColor = card
    }

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    convenience init(size: CGFloat) {
        self.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        self.avatarSize = size
    }

    private func setup() {
        // Initials on a flat fill of the seed's tone (configure).
        initialsBackground.clipsToBounds = true
        initialsBackground.backgroundColor = Self.defaultTop
        addSubview(initialsBackground)

        initialsLabel.textAlignment = .center
        initialsLabel.textColor = .white
        initialsLabel.font = .systemFont(ofSize: avatarSize * 0.36, weight: .semibold)
        initialsBackground.addSubview(initialsLabel)

        // Image view (on top)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.isHidden = true
        addSubview(imageView)

        // Ring
        ringLayer.fillColor = nil
        ringLayer.strokeColor = cardColor.cgColor
        ringLayer.lineWidth = 3
        ringLayer.isHidden = true
        layer.addSublayer(ringLayer)

        // Online dot
        onlineDot.backgroundColor = .systemGreen
        onlineDot.isHidden = true
        onlineDot.layer.borderColor = cardColor.cgColor
        onlineDot.layer.borderWidth = 2
        addSubview(onlineDot)

        // Group badge — small chip in the bottom-right corner that marks
        // group conversations. Replaces the old `person.2.fill` prefix in
        // the chat list title row, which broke title alignment between
        // DMs and groups. Mutually exclusive with the online dot
        // (groups don't have an "online" state).
        groupBadge.backgroundColor = UIColor.white.withAlphaComponent(0.92)
        groupBadge.layer.borderColor = cardColor.cgColor
        groupBadge.layer.borderWidth = 2
        groupBadge.isHidden = true
        addSubview(groupBadge)

        groupBadgeIcon.tintColor = UIColor.pairxSurface
        groupBadgeIcon.contentMode = .scaleAspectFit
        groupBadgeIcon.isHidden = true
        addSubview(groupBadgeIcon)
    }

    // MARK: - Configure

    func configure(url: String?, name: String?, colorSeed: Int? = nil, isGroup: Bool = false) {
        let initials = Self.initials(from: name)
        initialsLabel.text = initials
        initialsLabel.font = .systemFont(ofSize: avatarSize * 0.36, weight: .semibold)

        // The seed's tone; without one (Saved Messages, callers with no seed) the accent under white letters.
        let tone: (fill: UIColor, ink: UIColor) = colorSeed.map(Self.tone(forSeed:)) ?? (Self.defaultTop, .white)
        initialsBackground.backgroundColor = tone.fill
        initialsLabel.textColor = tone.ink

        // Group badge visibility — laid out in `layoutSubviews`.
        isGroupBadgeVisible = isGroup
        groupBadge.isHidden = !isGroup
        groupBadgeIcon.isHidden = !isGroup
        if isGroup {
            // Sized in layoutSubviews; configure the symbol here so the
            // point size tracks avatar size on configure-only refreshes.
            // Pairx's own mark of a group (PairxGlyph.groups).
            groupBadgeIcon.image = PairxGlyph.uiImage("pairx.groups", pointSize: avatarSize * 0.18, weight: .bold)
            // Hide the online dot — mutually exclusive visual real
            // estate and groups don't have a presence concept.
            onlineDot.isHidden = true
        }
        setNeedsLayout()

        let resolved: URL? = {
            guard let url, !url.isEmpty else { return nil }
            // A photo comes as a data URL, hundreds of kilobytes of text: the same text as the last time is not read
            // into a URL again with every setting up of the row.
            if let last = lastAddress, last.text == url { return last.url }
            let made = url.hasPrefix("http") ? URL(string: url) : URL(string: url, relativeTo: PairxChatMedia.baseURL)
            lastAddress = (url, made)
            return made
        }()

        // Same URL as the last configure — keep whatever is already on
        // screen. Re-running loadImage would briefly hide imageView and
        // show initials before the (cached) image swaps back in, which
        // reads as a "flash" on pull-to-refresh / view-model refreshes.
        if resolved == currentImageURL {
            return
        }
        currentImageURL = resolved
        // Another person's row now (a cell used again): the photo it showed is not theirs to wait behind, and stayed for
        // good when the new one could not be loaded. Someone's own new photo still comes in over their old one.
        let owner = "\(colorSeed.map(String.init) ?? "")|\(name ?? "")"
        if owner != shownOwner { imageView.image = nil; imageView.isHidden = true; initialsBackground.isHidden = false }
        shownOwner = owner

        if let resolved {
            loadImage(from: resolved)
            return
        }

        imageView.isHidden = true
        imageView.image = nil
        initialsBackground.isHidden = false
    }

    private func loadImage(from url: URL) {
        photoLoad += 1
        let load = photoLoad, side = avatarSize
        // A data URL by the text it was given as: the caches compare it with itself, not with a copy.
        let address = url.scheme == "data" ? lastAddress?.text ?? url.absoluteString : url.absoluteString

        // Check memory cache synchronously; a photo another screen holds whole will do too.
        if let cached = AvatarThumbnails.held(address, side: side) ?? ImageCache.shared.getFromMemory(address) {
            show(cached)
            return
        }

        // Cache miss. Only fall back to initials if there's nothing
        // already showing — if the previous URL had loaded an image,
        // keep it visible while the new one streams in to avoid the
        // avatar visibly blinking through the placeholder.
        if let small = AvatarThumbnails.smaller(address, side: side) {
            show(small)
        } else if imageView.image == nil {
            // Pairx: a list that stands still shows its faces from the first frame; one that scrolls does not wait for them.
            if url.scheme == "data", !scrolls, let image = AvatarThumbnails.now(address, side: side) { show(image); return }
            imageView.isHidden = true
            initialsBackground.isHidden = false
        }

        // Pairx: decoded off the main thread at the circle's size; a photo is up to 512 px, decoded in the middle of a scroll.
        Task { @MainActor [weak self] in
            guard self?.photoLoad == load else { return }
            var data: Data?
            if url.scheme != "data" {
                guard let (fetched, _) = try? await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url)) else { return }
                data = fetched
            }
            guard let image = await AvatarThumbnails.decode(address, side: side, data: data),
                  let self, self.photoLoad == load, self.currentImageURL != nil else { return }
            self.show(image)
        }
    }

    /// In a list that is being scrolled.
    private var scrolls: Bool {
        var above = superview
        while let view = above {
            if let list = view as? UIScrollView, list.isDragging || list.isDecelerating { return true }
            above = view.superview
        }
        return false
    }

    private func show(_ image: UIImage) {
        imageView.image = image
        imageView.isHidden = false
        initialsBackground.isHidden = true
    }

    // MARK: - Layout

    override var intrinsicContentSize: CGSize {
        CGSize(width: avatarSize, height: avatarSize)
    }

    override func layoutSubviews() {
        super.layoutSubviews()

        let s = avatarSize
        let frame = CGRect(x: 0, y: 0, width: s, height: s)

        initialsBackground.frame = frame
        // A community's photo is a rounded square, as Discord draws a server.
        let radius = cornerFraction.map { s * $0 } ?? s / 2
        initialsBackground.layer.cornerRadius = radius
        initialsLabel.frame = frame

        imageView.frame = frame
        imageView.layer.cornerRadius = radius

        // Ring
        ringLayer.path = UIBezierPath(ovalIn: frame).cgPath
        ringLayer.isHidden = !showRing

        // Online dot
        let dotSize = s * 0.3
        onlineDot.frame = CGRect(x: s - dotSize + 1, y: s - dotSize + 1, width: dotSize, height: dotSize)
        onlineDot.layer.cornerRadius = dotSize / 2

        // Group badge — same anchor as the online dot but slightly
        // bigger so the SF Symbol inside is legible. White chip with a
        // dark icon reads cleanly over every palette gradient.
        if isGroupBadgeVisible {
            let badgeSize = s * 0.36
            groupBadge.frame = CGRect(
                x: s - badgeSize + 1,
                y: s - badgeSize + 1,
                width: badgeSize,
                height: badgeSize
            )
            groupBadge.layer.cornerRadius = badgeSize / 2
            groupBadgeIcon.frame = groupBadge.frame
        }
    }

    private func updateRing() {
        ringLayer.isHidden = !showRing
        setNeedsLayout()
    }

    // MARK: - Helpers

    static func initials(from name: String?) -> String {
        // A person who hides their name shows as «@username», and personal names may carry parenthetical tags like «Adam (Design)».
        let name = name.map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 }
        guard let name, !name.isEmpty else { return "?" }
        let parts = name.split(separator: " ").filter { !$0.isEmpty }
        let firstLetter: (Substring) -> Character? = { part in
            part.first(where: { $0.isLetter || $0.isNumber }) ?? part.first
        }
        if parts.count >= 2, let a = firstLetter(parts[0]), let b = firstLetter(parts[1]) {
            return "\(a)\(b)".uppercased()
        }
        return firstLetter(parts.first ?? Substring(name)).map { String($0).uppercased() } ?? "?"
    }
}

extension Conversation {
    /// The avatar's colour, as on the chat's row (`ChatListItem.colorSeed`): the person's id, or the group's.
    @MainActor var colorSeed: Int { UIAvatarView.colorSeed(id: isGroup || peer_id.isEmpty ? id : peer_id, name: name) }
}
