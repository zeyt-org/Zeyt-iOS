import UIKit

/// The conversation's header as Messages': the photo in the middle of the bar, level with its buttons,
/// and under it a glass capsule with the name and «›». A tap opens the profile, a held capsule searches the chat. No ring
/// of stories round the photo (it looked silly there); the profile has it. Nothing else: no second line of «в сети» or «печатает» (the typing shows as a bubble in
/// the messages, ChatTypingCell), and the connection's state takes the name's place while it lasts.
/// It lies in the chat's own view over the messages, not in the system bar, which keeps the back and call buttons: a title
/// of the bar can't be this tall. The bar's title is an empty spot over the photo (`barSpot`) that hands it the taps the
/// bar takes in its own room.
final class ChatHeaderView: UIView {
    static let avatarSide: CGFloat = 60
    static let capsuleHeight: CGFloat = 32
    /// The photo's foot lies a little over the capsule's top, as in Messages.
    static let overlap: CGFloat = 5
    /// The bar's buttons are 44 pt rounds; the photo's top is level with theirs.
    private static let barButton: CGFloat = 44

    var onTap: (() -> Void)?
    var onHold: (() -> Void)?
    /// The bar's title: as big as the photo's part in the bar, empty, its taps the photo's.
    let barSpot = ChatHeaderBarSpot()

    private let photo = UIImageView()
    private let capsule = UIButton(type: .system)
    private var avatarName = ""
    private var colorSeed: Int?
    private var notice: String?

    override init(frame: CGRect) {
        super.init(frame: frame)
        photo.contentMode = .scaleAspectFit
        photo.isUserInteractionEnabled = true
        photo.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(photoTapped)))
        photo.isAccessibilityElement = false

        var config: UIButton.Configuration
        if #available(iOS 26.0, *) { config = .glass() } else { config = .filled(); config.baseBackgroundColor = .pairxSurface }
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 12)
        config.titleLineBreakMode = .byTruncatingTail
        config.baseForegroundColor = .label
        capsule.configuration = config
        capsule.titleLabel?.numberOfLines = 1
        capsule.addTarget(self, action: #selector(tapped), for: .touchUpInside)
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.4
        // A tap answers at once: by default the recognizer held the lifted finger back from the capsule for ~0.15 s.
        hold.delaysTouchesEnded = false
        capsule.addGestureRecognizer(hold)
        addSubview(capsule)
        // The photo in front of the capsule, as in Messages.
        addSubview(photo)

        barSpot.onTap = { [weak self] in self?.photoTapped() }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Where the profile grows out of and folds back into, as in Messages (a zoom transition from the photo); nil while the
    /// header is not on screen, and the page then comes and goes as the system's zoom does without a source.
    var zoomSource: UIView? {
        guard window != nil, !isHidden, alpha > 0.01, !photo.isHidden else { return nil }
        return photo
    }

    @objc private func tapped() { onTap?() }
    @objc private func photoTapped() { onTap?() }
    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        onHold?()
    }

    /// Lays the header out under a bar whose buttons stand round `barMidY`, across `width`; returns where its capsule ends.
    @discardableResult func place(barMidY: CGFloat, width: CGFloat) -> CGFloat {
        let top = barMidY - Self.barButton / 2
        let side = Self.avatarSide
        let capsuleTop = top + side - Self.overlap
        frame = CGRect(x: 0, y: top, width: width, height: capsuleTop + Self.capsuleHeight - top)
        photo.frame = CGRect(x: (width - side) / 2, y: 0, width: side, height: side)
        // As wide as the name needs, never wider than the screen leaves.
        let fits = capsule.sizeThatFits(CGSize(width: .greatestFiniteMagnitude, height: Self.capsuleHeight)).width
        let capsuleWidth = min(ceil(fits), width - 40)
        capsule.frame = CGRect(x: (width - capsuleWidth) / 2, y: side - Self.overlap, width: capsuleWidth, height: Self.capsuleHeight)
        barSpot.bounds.size = CGSize(width: side, height: Self.barButton)
        return frame.maxY
    }

    /// Touches between the photo and the capsule go to the messages under the header.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        photo.frame.contains(point) || capsule.frame.contains(point)
    }

    /// What the header last showed: every update of the chat (a message, presence) configures it again, and redrawing the
    /// initials before a photo that is not in memory made it blink.
    private var configured: (name: String, url: String?, saved: Bool, seed: Int?, style: UIUserInterfaceStyle)?
    private var initialsName: String?

    /// `initialsOf`: whose initials the photo shows until it loads, when not the title's (a community's channel: its community).
    func configure(name: String, avatarUrl: String?, isSaved: Bool, seed: Int? = nil, initialsOf: String? = nil) {
        let style = theme.userInterfaceStyle
        if let configured, configured.name == name, configured.url == avatarUrl, configured.saved == isSaved, configured.seed == seed, configured.style == style,
           initialsOf == initialsName { return }
        initialsName = initialsOf
        configured = (name, avatarUrl, isSaved, seed, style)
        avatarName = name
        colorSeed = seed
        self.isSaved = isSaved
        updateTitle()
        loadAvatar(url: avatarUrl, name: initialsOf ?? name)
    }

    /// The connection's state («соединение…») in the name's place while it lasts; nil gives the name back.
    func show(notice: String?) {
        guard notice != self.notice else { return }
        self.notice = notice
        updateTitle()
    }

    /// An official account of Zeyt (@Bots): the blue check after the name.
    var official = false { didSet { if oldValue != official, configured != nil { updateTitle() } } }
    /// A protected chat: a small lock before the name.
    var protected = false { didSet { if oldValue != protected, configured != nil { updateTitle() } } }

    /// The chat's theme. The header's own traits turn dark over dark messages and back (the scroll edge, setSoftTopEdge): the
    /// glass follows them, but initials redrawn at every dark bubble passing under them would blink.
    private var theme: UITraitCollection { superview?.traitCollection ?? traitCollection }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // The initials are drawn into the photo in the theme's colours.
        if let configured, configured.style != theme.userInterfaceStyle {
            self.configured = nil
            configure(name: configured.name, avatarUrl: configured.url, isSaved: configured.saved, seed: configured.seed, initialsOf: initialsName)
        }
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory { updateTitle() }
    }

    private func updateTitle() {
        let font = UIFontMetrics(forTextStyle: .headline).scaledFont(for: .systemFont(ofSize: 17, weight: .semibold), maximumPointSize: 19)
        let line = NSMutableAttributedString()
        func symbol(_ image: UIImage?, _ gap: Bool) {
            guard let image else { return }
            let attachment = NSTextAttachment(image: image)
            // On the text's line, a little above its baseline, as the system puts a symbol beside a title.
            attachment.bounds = CGRect(x: 0, y: (font.capHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
            if gap, line.length > 0 { line.append(NSAttributedString(string: "\u{2009}", attributes: [.font: font])) }
            line.append(NSAttributedString(attachment: attachment))
            if !gap { line.append(NSAttributedString(string: "\u{2009}", attributes: [.font: font])) }
        }
        if notice == nil, protected {
            symbol(UIImage(systemName: "lock.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.68, weight: .semibold))?
                .withTintColor(.secondaryLabel, renderingMode: .alwaysOriginal), false)
        }
        line.append(NSAttributedString(string: notice ?? avatarName, attributes: [.font: font, .foregroundColor: notice == nil ? UIColor.label : UIColor.secondaryLabel]))
        if notice == nil, official { symbol(OfficialMark.image(pointSize: font.pointSize), true) }
        // «›» after the name, as Messages' capsule says it opens the details.
        let chevron = UIImage(systemName: "chevron.right", withConfiguration: UIImage.SymbolConfiguration(pointSize: font.pointSize * 0.62, weight: .bold))?
            .withTintColor(.tertiaryLabel, renderingMode: .alwaysOriginal)
        if notice == nil, let chevron {
            line.append(NSAttributedString(string: " ", attributes: [.font: font]))
            let attachment = NSTextAttachment(image: chevron)
            attachment.bounds = CGRect(x: 0, y: (font.capHeight - chevron.size.height) / 2, width: chevron.size.width, height: chevron.size.height)
            line.append(NSAttributedString(attachment: attachment))
        }
        // The symbols too: without a font of their own the button gives them its own, which grows without a limit with the
        // system's text and pushes the name down in the capsule.
        line.addAttribute(.font, value: font, range: NSRange(location: 0, length: line.length))
        var config = capsule.configuration ?? .plain()
        config.attributedTitle = AttributedString(line)
        capsule.configuration = config
        capsule.accessibilityLabel = [notice ?? avatarName, protected ? Strings.Chat.protectedLabel : nil, official ? Strings.Bots.officialMark : nil]
            .compactMap { $0 }.joined(separator: ", ")
        updateActions()
        superview?.setNeedsLayout()
    }

    /// The hold's search for VoiceOver, which reaches only the capsule.
    private func updateActions() {
        capsule.accessibilityCustomActions = [UIAccessibilityCustomAction(name: Strings.ChatList.search) { [weak self] _ in self?.onHold?(); return true }]
    }

    // MARK: - Avatar

    private func setAvatarImage(_ image: UIImage) {
        let size = CGSize(width: Self.avatarSide, height: Self.avatarSide)
        photo.image = UIGraphicsImageRenderer(size: size).image { _ in
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).addClip()
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// The avatar being loaded, so that a slow answer for an earlier chat does not replace it.
    private var avatarURL: String?
    /// Saved Messages wear the bookmark, as on their row, not the «И» of «Избранное».
    private var isSaved = false
    private func loadAvatar(url: String?, name: String) {
        avatarURL = url
        if isSaved { setInitialsAvatar(nil); return }
        // The same initials as the chat's row and the messages («EA», not «E»).
        setInitialsAvatar(UIAvatarView.initials(from: name))

        // The photo as the chat's row has it already: at hand, and as large as this circle.
        if let url, let held = AvatarThumbnails.held(url, side: Self.avatarSide) { setAvatarImage(held); return }
        if let url, url.hasPrefix("data:image/"), let encoded = url.split(separator: ",", maxSplits: 1).last,
           let bytes = Data(base64Encoded: String(encoded)), let image = UIImage(data: bytes) { setAvatarImage(image) }
        // Pairx: a group's photo is a private attachment, loaded with the chat ticket like the list's avatars.
        else if let url, let resolved = URL(string: url), AttachmentURL.canLoad(resolved) {
            if let cached = ImageCache.shared.getFromMemory(url) { setAvatarImage(cached); return }
            Task { @MainActor [weak self] in
                let image: UIImage?
                if let cached = await ImageCache.shared.get(url) { image = cached }
                else if let (data, _) = try? await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(resolved)), let decoded = await UIImage.decodedForDisplay(data) {
                    await ImageCache.shared.set(decoded, for: url, originalData: data); image = decoded
                } else { image = nil }
                guard let self, let image, self.avatarURL == url else { return }
                self.setAvatarImage(image)
            }
        }
    }

    /// White initials on the chat's hue, pale at the top and full at the foot, as Messages draws a contact without a photo, darker in the dark theme. The rows keep their flat tone. Saved Messages wear their bookmark.
    private func setInitialsAvatar(_ initials: String?) {
        let side = Self.avatarSide
        let size = CGSize(width: side, height: side)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            guard let initials else {
                UIAvatarView.systemTone.fill.resolvedColor(with: theme).setFill()
                ctx.fill(CGRect(origin: .zero, size: size))
                let ink = UIAvatarView.systemTone.ink.resolvedColor(with: theme)
                let symbol = NotesGlyph.image(side: side).withTintColor(ink, renderingMode: .alwaysOriginal)
                symbol.draw(at: CGPoint(x: (side - symbol.size.width) / 2, y: (side - symbol.size.height) / 2))
                return
            }
            let shades = UIAvatarView.initialsGradient(forSeed: colorSeed, dark: theme.userInterfaceStyle == .dark)
            if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [shades.top.cgColor, shades.bottom.cgColor] as CFArray, locations: nil) {
                ctx.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: side), options: [])
            }
            // The rounded letters of Messages; two wide ones shrink to stay clear of the edge.
            func attributes(_ points: CGFloat) -> [NSAttributedString.Key: Any] {
                let plain = UIFont.systemFont(ofSize: points, weight: .semibold)
                return [.font: plain.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: points) } ?? plain, .foregroundColor: UIColor.white]
            }
            let text = NSString(string: initials)
            let points: CGFloat = 28, room = side * 0.74
            let wide = text.size(withAttributes: attributes(points)).width
            let attrs = attributes(wide > room ? points * room / wide : points)
            let textSize = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: (side - textSize.width) / 2, y: (side - textSize.height) / 2), withAttributes: attrs)
        }
        setAvatarImage(image)
    }
}

/// The bar's title while the header shows: empty, as big as the photo's part in the bar, which takes the touches in its
/// own room; it hands them to the photo under it.
final class ChatHeaderBarSpot: UIView {
    var onTap: (() -> Void)?
    override init(frame: CGRect) {
        super.init(frame: CGRect(x: 0, y: 0, width: ChatHeaderView.avatarSide, height: 44))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func tapped() { onTap?() }
    override var intrinsicContentSize: CGSize { bounds.size }
}

/// The chat list's title while the connection is not back: a small spinner and «Соединение…».
final class ChatConnectionTitleView: UIView {
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let label = UILabel()
    var text: String? {
        get { label.text }
        set { label.text = newValue; accessibilityLabel = newValue; invalidateIntrinsicContentSize() }
    }
    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 17, weight: .semibold)
        label.textColor = .label
        label.adjustsFontForContentSizeCategory = false
        spinner.hidesWhenStopped = false
        spinner.startAnimating()
        let stack = UIStackView(arrangedSubviews: [spinner, label])
        stack.axis = .horizontal; stack.spacing = 8; stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .updatesFrequently
    }
    required init?(coder: NSCoder) { fatalError() }
    // The spinner stops when the view leaves the window; it turns again when the title comes back.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { spinner.startAnimating() }
    }
}

/// The header of a post's comments in their sheet: «Комментарии» and how many there are, plainly, as a
/// system sheet names itself; the chat's own capsule (community photo, «к посту в …») belonged to a screen of its own.
final class ChatSheetTitleView: UIView {
    private let title = UILabel()
    private let subtitle = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        title.font = .systemFont(ofSize: 17, weight: .semibold)
        title.textColor = .label
        title.textAlignment = .center
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .pairxMuted
        subtitle.textAlignment = .center
        let stack = UIStackView(arrangedSubviews: [title, subtitle])
        stack.axis = .vertical; stack.alignment = .center; stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .header
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(title: String, subtitle: String) {
        guard self.title.text != title || self.subtitle.text != subtitle else { return }
        self.title.text = title; self.subtitle.text = subtitle
        accessibilityLabel = title + ", " + subtitle
        invalidateIntrinsicContentSize()
    }
    override var intrinsicContentSize: CGSize {
        CGSize(width: max(title.intrinsicContentSize.width, subtitle.intrinsicContentSize.width), height: 38)
    }
}

/// The blue check of an official account of Zeyt (@Bots): a white tick in a blue seal, the
/// same in both themes. Drawn by the app beside a name the server marks; nothing a person sends can draw it.
enum OfficialMark {
    static func image(pointSize: CGFloat) -> UIImage? {
        // Drawn from two plain symbols, a blue seal and a white tick over it: a palette's layer order differs between
        // UIKit and SwiftUI and once gave a white seal.
        let config = UIImage.SymbolConfiguration(pointSize: pointSize * 0.82, weight: .semibold)
        guard let seal = UIImage(systemName: "seal.fill", withConfiguration: config)?.withTintColor(.systemBlue, renderingMode: .alwaysOriginal),
              let tick = UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize * 0.4, weight: .heavy))?
                .withTintColor(.white, renderingMode: .alwaysOriginal) else { return nil }
        let image = UIGraphicsImageRenderer(size: seal.size).image { _ in
            seal.draw(at: .zero)
            tick.draw(at: CGPoint(x: (seal.size.width - tick.size.width) / 2, y: (seal.size.height - tick.size.height) / 2))
        }
        return image.withRenderingMode(.alwaysOriginal)
    }
}
