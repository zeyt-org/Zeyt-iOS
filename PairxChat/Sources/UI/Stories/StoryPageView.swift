import AVFoundation
import UIKit

/// The progress bar at the top: one segment per story, the current one filling.
final class StoryProgressView: UIView {
    private var segments: [CALayer] = []
    private var fills: [CALayer] = []
    private(set) var count = 0
    private var index = 0
    private(set) var fraction: CGFloat = 0

    func configure(count: Int, index: Int) {
        if count != self.count {
            segments.forEach { $0.removeFromSuperlayer() }
            segments = []; fills = []
            for _ in 0..<count {
                let track = CALayer(); track.backgroundColor = UIColor.white.withAlphaComponent(0.35).cgColor; track.cornerRadius = 1
                let fill = CALayer(); fill.backgroundColor = UIColor.white.cgColor; fill.cornerRadius = 1
                track.addSublayer(fill)
                layer.addSublayer(track)
                segments.append(track); fills.append(fill)
            }
            self.count = count
        }
        self.index = index
        fraction = 0
        setNeedsLayout()
    }

    func set(fraction: CGFloat) {
        self.fraction = max(0, min(1, fraction))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layoutFills()
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard count > 0 else { return }
        let gap: CGFloat = count > 30 ? 2 : 3
        let width = (bounds.width - gap * CGFloat(count - 1)) / CGFloat(count)
        for (i, track) in segments.enumerated() {
            track.frame = CGRect(x: CGFloat(i) * (width + gap), y: 0, width: max(1, width), height: bounds.height)
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layoutFills()
        CATransaction.commit()
    }

    private func layoutFills() {
        for (i, fill) in fills.enumerated() {
            let track = segments[i].bounds
            let amount: CGFloat = i < index ? 1 : i == index ? fraction : 0
            fill.frame = CGRect(x: 0, y: 0, width: track.width * amount, height: track.height)
        }
    }
}

/// A view whose content is left out of screenshots and screen recordings: the layer iOS uses for secure text
/// fields holds it. Plain view where that layer is missing.
final class StorySecureView: UIView {
    private let field = UITextField()
    let content = UIView()
    var secure = false { didSet { field.isSecureTextEntry = secure } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        field.isUserInteractionEnabled = false
        addSubview(field)
        let host = field.subviews.first ?? field
        host.addSubview(content)
        host.isUserInteractionEnabled = true
        content.isUserInteractionEnabled = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        field.frame = bounds
        field.subviews.first?.frame = bounds
        content.frame = bounds
    }
}

/// One person's page in the viewer: the media, the chrome around it and the interactive areas.
final class StoryPageView: UIView {
    let secure = StorySecureView()
    let blur = UIImageView()
    let imageView = UIImageView()
    let playerView = StoryPlayerView()
    let spinner = UIActivityIndicatorView(style: .large)
    let topShade = CAGradientLayer()
    let bottomShade = CAGradientLayer()
    let progress = StoryProgressView()
    let avatar = UIAvatarView()
    let name = UILabel()
    let time = UILabel()
    let audience = UIImageView()
    let close = PairxGlass.circle("xmark", label: Strings.Common.close, pointSize: 15)
    let more = PairxGlass.circle("ellipsis", label: Strings.Chat.more, pointSize: 15)
    let mute = PairxGlass.circle("speaker.wave.2.fill", label: Strings.Story.sound, pointSize: 14)
    let caption = UILabel()
    /// A tap on the caption opens it whole, with its mentions and links (the viewer sets the action).
    let captionTap = UITapGestureRecognizer()
    let areas = UIView()
    let unavailable = UILabel()
    /// Darkens the story while a reply is typed, as Instagram does, so the quick reactions read over any picture.
    let dim = UIView()
    let footer = StoryFooterView()
    var userID = ""
    /// The screen's safe area, set by the viewer. The page's own insets change under a swipe down, which moves and
    /// shrinks the pages, and the media stretched and the chrome jumped with every frame of the swipe.
    var screenInsets: UIEdgeInsets = .zero {
        didSet { if screenInsets != oldValue { setNeedsLayout() } }
    }
    /// How far the footer stands raised over the keyboard while a reply is typed (the viewer sets it). Part of the
    /// layout, not a transform: a layout pass while the keyboard comes up set the footer's frame again and took a
    /// transform away, and the field stayed under the keyboard.
    var keyboardLift: CGFloat = 0 {
        didSet { if keyboardLift != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        layer.cornerRadius = 0
        addSubview(secure)
        blur.contentMode = .scaleAspectFill
        imageView.contentMode = .scaleAspectFill
        for v in [blur, imageView, playerView] { secure.content.addSubview(v) }
        // The areas draw nothing and must take touches, which the protected layer never passes on.
        addSubview(areas)
        let effect = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
        effect.frame = bounds; effect.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        blur.addSubview(effect)
        topShade.colors = [UIColor.black.withAlphaComponent(0.45).cgColor, UIColor.clear.cgColor]
        bottomShade.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.55).cgColor]
        layer.addSublayer(topShade)
        layer.addSublayer(bottomShade)
        spinner.color = .white
        spinner.hidesWhenStopped = true
        avatar.avatarSize = 32
        name.font = .systemFont(ofSize: 15, weight: .semibold); name.textColor = .white
        time.font = .systemFont(ofSize: 13); time.textColor = UIColor.white.withAlphaComponent(0.75)
        audience.tintColor = .white
        audience.contentMode = .scaleAspectFit
        caption.font = .systemFont(ofSize: 15); caption.textColor = .white; caption.numberOfLines = 3
        caption.isUserInteractionEnabled = true
        caption.addGestureRecognizer(captionTap)
        unavailable.text = Strings.Story.unavailable
        unavailable.textColor = UIColor.white.withAlphaComponent(0.8)
        unavailable.font = .systemFont(ofSize: 16, weight: .medium)
        unavailable.textAlignment = .center
        unavailable.isHidden = true
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        dim.alpha = 0
        dim.isUserInteractionEnabled = false
        for v in [spinner, progress, avatar, name, time, audience, close, more, mute, caption, unavailable, dim, footer] { addSubview(v) }
        progress.isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The media keeps 9:16 inside the screen; the top and bottom chrome sit over it.
    var mediaFrame: CGRect {
        let top = screenInsets.top + 4
        let available = CGRect(x: 0, y: top, width: bounds.width, height: bounds.height - top - screenInsets.bottom - 64)
        let height = min(available.height, available.width * 16 / 9)
        let width = height * 9 / 16
        return CGRect(x: (bounds.width - width) / 2, y: top, width: width, height: height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        secure.frame = bounds
        dim.frame = bounds
        let media = mediaFrame
        for v in [blur, imageView, playerView, areas] { v.frame = media }
        blur.subviews.first?.frame = blur.bounds
        imageView.layer.cornerRadius = 12; imageView.clipsToBounds = true
        playerView.layer.cornerRadius = 12; playerView.clipsToBounds = true
        blur.layer.cornerRadius = 12; blur.clipsToBounds = true
        topShade.frame = CGRect(x: media.minX, y: media.minY, width: media.width, height: 110)
        bottomShade.frame = CGRect(x: media.minX, y: media.maxY - 160, width: media.width, height: 160)
        spinner.center = CGPoint(x: media.midX, y: media.midY)
        unavailable.frame = CGRect(x: 20, y: media.midY - 20, width: bounds.width - 40, height: 40)
        progress.frame = CGRect(x: media.minX + 8, y: media.minY + 8, width: media.width - 16, height: 2.5)
        avatar.frame = CGRect(x: media.minX + 12, y: progress.frame.maxY + 10, width: 32, height: 32)
        // Glass circles as the system Photos has over a picture, 36 pt with a gap.
        let right = media.maxX - 10
        close.frame = CGRect(x: right - 36, y: avatar.frame.minY - 2, width: 36, height: 36)
        more.frame = CGRect(x: close.frame.minX - 44, y: close.frame.minY, width: 36, height: 36)
        // My own story keeps its «…» in the footer beside «Поделиться»: the sound takes the place left at the top.
        let beside = more.isHidden ? close.frame : more.frame
        mute.frame = CGRect(x: beside.minX - 44, y: close.frame.minY, width: 36, height: 36)
        let textLeft = avatar.frame.maxX + 10
        let textRight = (mute.isHidden ? beside.minX : mute.frame.minX) - 4
        name.frame = CGRect(x: textLeft, y: avatar.frame.minY - 1, width: max(0, textRight - textLeft), height: 19)
        time.sizeToFit()
        time.frame = CGRect(x: textLeft, y: name.frame.maxY, width: min(time.bounds.width, textRight - textLeft - 20), height: 16)
        audience.frame = CGRect(x: time.frame.maxX + 5, y: time.frame.minY + 1, width: 14, height: 14)
        footer.frame = CGRect(x: 0, y: media.maxY + 8 - keyboardLift, width: bounds.width, height: bounds.height - media.maxY - 8)
        let captionWidth = media.width - 32
        let size = caption.sizeThatFits(CGSize(width: captionWidth, height: CGFloat.greatestFiniteMagnitude))
        caption.frame = CGRect(x: media.minX + 16, y: media.maxY - 16 - size.height, width: captionWidth, height: size.height)
    }
}

/// A layer-backed video view.
final class StoryPlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    override init(frame: CGRect) { super.init(frame: frame); playerLayer.videoGravity = .resizeAspectFill; backgroundColor = .clear }
    required init?(coder: NSCoder) { fatalError() }
}

/// Under the story: the reply field with reactions and sharing (others' stories), or who viewed and actions (mine).
/// Glass as in the system apps: a capsule for the field and for «who viewed», circles for the actions.
final class StoryFooterView: UIView, UITextFieldDelegate {
    let field = UITextField()
    /// The glass under the reply field.
    private let fieldBacking = PairxGlass.backing(interactive: true)
    let heart = PairxGlass.circle("heart", label: Strings.Story.like, pointSize: 19)
    let share = PairxGlass.circle("paperplane", label: Strings.Chat.linkShare, pointSize: 17)
    /// Eye 2, heart 1: opens who viewed. «В актуальное» and the rest are in «…».
    let viewers = UIButton(configuration: PairxGlass.control())
    let ownShare = PairxGlass.circle("paperplane", label: Strings.Chat.linkShare, pointSize: 17)
    let ownMore = PairxGlass.circle("ellipsis", label: Strings.Chat.more, pointSize: 17)
    let quick = UIStackView()
    /// In the reply field: a sticker or a photo instead of words.
    let sticker = UIButton(type: .system)
    let attach = UIButton(type: .system)
    /// In the reply field's place when the author takes no replies from me, as Instagram says it.
    private let repliesOff = UILabel()
    var onSend: ((String) -> Void)?
    var onQuick: ((String) -> Void)?
    var onFocus: ((Bool) -> Void)?
    var onSticker: (() -> Void)?
    /// The photo goes with the words typed so far.
    var onAttach: ((String) -> Void)?
    static let quickReactions = ["😂", "😮", "😍", "😢", "👏", "🔥", "🎉", "💯"]
    private(set) var own = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        fieldBacking.clipsToBounds = true
        fieldBacking.layer.cornerCurve = .continuous
        fieldBacking.isUserInteractionEnabled = false
        field.attributedPlaceholder = NSAttributedString(string: Strings.Story.replyPlaceholder, attributes: [.foregroundColor: UIColor.white.withAlphaComponent(0.7)])
        field.textColor = .white
        field.tintColor = .white
        field.font = .systemFont(ofSize: 16)
        field.keyboardAppearance = .dark
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: 16, height: 1)); field.leftViewMode = .always
        field.returnKeyType = .send
        field.delegate = self
        for (button, symbol, label) in [(sticker, PairxGlass.stickerSymbol, Strings.Chat.sticker), (attach, "paperclip", Strings.Chat.previewPhoto)] {
            button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)), for: .normal)
            button.tintColor = UIColor.white.withAlphaComponent(0.85)
            button.accessibilityLabel = label
            button.frame.size = CGSize(width: 36, height: 42)
        }
        sticker.addAction(UIAction { [weak self] _ in self?.onSticker?() }, for: .touchUpInside)
        attach.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onAttach?((self.field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
        }, for: .touchUpInside)
        let tools = UIStackView(arrangedSubviews: [sticker, attach])
        tools.axis = .horizontal
        tools.frame = CGRect(x: 0, y: 0, width: 84, height: 42)
        // The paperclip keeps clear of the capsule's rounded end.
        tools.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 12)
        tools.isLayoutMarginsRelativeArrangement = true
        field.rightView = tools
        field.rightViewMode = .always
        viewers.accessibilityLabel = Strings.Story.viewers
        repliesOff.text = Strings.Story.repliesOff
        repliesOff.font = .systemFont(ofSize: 15)
        repliesOff.textColor = UIColor.white.withAlphaComponent(0.6)
        repliesOff.isHidden = true
        quick.axis = .horizontal
        quick.distribution = .fillEqually
        quick.alpha = 0
        for emoji in Self.quickReactions {
            let button = UIButton(type: .system)
            button.setTitle(emoji, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: 30)
            button.addAction(UIAction { [weak self] _ in self?.onQuick?(emoji) }, for: .touchUpInside)
            quick.addArrangedSubview(button)
        }
        for v in [fieldBacking, field, repliesOff, heart, share, viewers, ownShare, ownMore, quick] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(own: Bool, sharable: Bool, replies: Bool, reaction: String?, views: Int?, reactions: Int?) {
        self.own = own
        for v in [field, fieldBacking, heart, share] as [UIView] { v.isHidden = own }
        for v in [viewers, ownShare, ownMore] as [UIView] { v.isHidden = !own }
        share.isHidden = own || !sharable
        field.isHidden = own || !replies
        fieldBacking.isHidden = field.isHidden
        repliesOff.isHidden = own || replies
        if field.isHidden, field.isFirstResponder { field.resignFirstResponder() }
        // A heart, a red heart for ❤️, or the emoji itself for another reaction.
        var config = heart.configuration ?? PairxGlass.control()
        if reaction == nil || reaction == "❤️" {
            config.image = PairxGlass.symbol(reaction == nil ? "heart" : "heart.fill", pointSize: 19)
            config.attributedTitle = nil
            config.baseForegroundColor = reaction == nil ? .white : .systemRed
        } else {
            config.image = nil
            config.attributedTitle = AttributedString(reaction!, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 22)]))
        }
        heart.configuration = config
        var counter = viewers.configuration ?? PairxGlass.control()
        // The owner's eye (PairxGlyph.views), as under a post of announcements.
        counter.image = PairxGlyph.uiImage("pairx.views", pointSize: 15)
        counter.imagePadding = 6
        counter.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 16)
        let font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        let text = NSMutableAttributedString(string: views.map { $0 == 0 ? Strings.Story.noViews : "\($0)" } ?? "", attributes: [.font: font])
        if let reactions, reactions > 0 {
            text.append(NSAttributedString(string: "   ", attributes: [.font: font]))
            text.append(TextIcon.line("heart.fill", "\(reactions)", font: font, color: .white))
        }
        counter.attributedTitle = (try? AttributedString(text, including: \.uiKit)) ?? AttributedString(text.string, attributes: AttributeContainer([.font: font]))
        viewers.configuration = counter
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let y: CGFloat = 4
        if own {
            let width = min(bounds.width - 140, max(44, viewers.sizeThatFits(CGSize(width: 400, height: 44)).width))
            viewers.frame = CGRect(x: 14, y: y, width: width, height: 44)
            ownMore.frame = CGRect(x: bounds.width - 58, y: y, width: 44, height: 44)
            ownShare.frame = CGRect(x: ownMore.frame.minX - 54, y: y, width: 44, height: 44)
        } else {
            var right = bounds.width - 14
            if !share.isHidden { share.frame = CGRect(x: right - 44, y: y, width: 44, height: 44); right -= 54 }
            heart.frame = CGRect(x: right - 44, y: y, width: 44, height: 44); right -= 54
            // The same 10 pt between the field and the heart as between the round buttons; the field ran up to the heart.
            field.frame = CGRect(x: 14, y: y, width: max(0, right - 14), height: 44)
            fieldBacking.frame = field.frame
            fieldBacking.layer.cornerRadius = 22
            repliesOff.frame = field.frame.insetBy(dx: 4, dy: 0)
        }
        quick.frame = CGRect(x: 10, y: -60, width: bounds.width - 20, height: 52)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let text = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        onSend?(text)
        textField.text = ""
        textField.resignFirstResponder()
        return false
    }
    func textFieldDidBeginEditing(_ textField: UITextField) {
        onFocus?(true)
        UIView.animate(withDuration: 0.2) { self.quick.alpha = 1 }
    }
    func textFieldDidEndEditing(_ textField: UITextField) {
        onFocus?(false)
        UIView.animate(withDuration: 0.2) { self.quick.alpha = 0 }
    }
}
