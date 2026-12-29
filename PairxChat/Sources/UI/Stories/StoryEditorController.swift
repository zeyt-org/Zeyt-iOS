import AVFoundation
import PencilKit
import SwiftUI
import UIKit

/// What the editor starts from.
enum StorySource {
    case photo(UIImage)
    case video(URL)
}

/// Something placed over the story: text, an emoji, or an interactive sticker that becomes an area: a mention, a link, a place on the campus map, a reaction.
final class StoryCanvasItem: UIView {
    enum Kind: Equatable {
        case text(String, style: Int, color: Int, font: Int, align: Int)
        case emoji(String)
        case mention(user: String, name: String)
        case link(String)
        case place(title: String, building: String?, room: String?)
        case reaction(String)
    }
    static let colors: [UIColor] = [.white, .black, UIColor(red: 0.13, green: 0.42, blue: 0.94, alpha: 1), .systemRed, .systemOrange, .systemYellow, .systemGreen, .systemPurple, .systemPink]
    /// The text's typefaces, all with Cyrillic: the system face, rounded, serif (New York), monospaced and condensed.
    static var fonts: [String] { [Strings.Story.fontRegular, Strings.Story.fontRounded, Strings.Story.fontClassic, Strings.Story.fontMono, Strings.Story.fontNarrow] }
    /// A text's alignment, in the order the button goes through them.
    static var alignments: [(NSTextAlignment, symbol: String, name: String)] { [(.center, "text.aligncenter", Strings.Story.alignCenter),
                                                                                (.left, "text.alignleft", Strings.Story.alignLeft),
                                                                                (.right, "text.alignright", Strings.Story.alignRight)] }
    static func alignment(_ index: Int) -> NSTextAlignment { alignments[index % alignments.count].0 }
    static let blue = UIColor(red: 0.13, green: 0.42, blue: 0.94, alpha: 1)
    /// The looks of a mention, a link and a place, changed by a tap as in Instagram: background and words.
    static let pillLooks: [String: [(UIColor, UIColor)]] = [
        "mention": [(blue, .white), (.white, blue), (UIColor.black.withAlphaComponent(0.55), .white)],
        "link": [(.white, blue), (blue, .white), (UIColor.black.withAlphaComponent(0.55), .white)],
        "place": [(.white, .black), (UIColor.black.withAlphaComponent(0.55), .white), (blue, .white)],
    ]

    /// The look of a mention, a link or a place (`pillLooks`); text and emoji have none.
    var look = 0 { didSet { render() } }
    var hasLooks: Bool {
        switch kind {
        case .mention, .link, .place: return true
        default: return false
        }
    }

    static func font(_ index: Int, size: CGFloat) -> UIFont {
        let bold = UIFont.systemFont(ofSize: size, weight: .bold)
        func design(_ value: UIFontDescriptor.SystemDesign) -> UIFont {
            bold.fontDescriptor.withDesign(value).map { UIFont(descriptor: $0, size: size) } ?? bold
        }
        switch index % fonts.count {
        case 1: return design(.rounded)
        case 2: return design(.serif)
        case 3: return design(.monospaced)
        case 4: return UIFont.systemFont(ofSize: size, weight: .heavy, width: .condensed)
        default: return bold
        }
    }

    var kind: Kind { didSet { render() } }
    private let label = UILabel()
    private let background = UIView()

    init(kind: Kind) {
        self.kind = kind
        super.init(frame: .zero)
        background.layer.cornerRadius = 12
        addSubview(background)
        label.numberOfLines = 0
        label.textAlignment = .center
        addSubview(label)
        isUserInteractionEnabled = true
        render()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func render() {
        background.isHidden = true
        background.backgroundColor = .clear
        label.textColor = .white
        switch kind {
        case .text(let text, let style, let color, let font, let align):
            let tint = Self.colors[color % Self.colors.count]
            label.font = Self.font(font, size: 30)
            label.text = text
            label.textAlignment = Self.alignment(align)
            switch style {
            case 1:
                background.isHidden = false
                background.backgroundColor = tint
                label.textColor = tint == .white || tint == .systemYellow ? .black : .white
            case 2:
                label.textColor = tint
                label.layer.shadowColor = UIColor.black.cgColor; label.layer.shadowOpacity = 0.6; label.layer.shadowRadius = 3; label.layer.shadowOffset = .zero
            default:
                label.textColor = tint
                label.layer.shadowOpacity = 0
            }
        case .emoji(let emoji):
            label.textAlignment = .center
            label.font = .systemFont(ofSize: 80)
            label.text = emoji
        case .mention(_, let name):
            pill("@" + name, look: "mention")
        case .link(let url):
            pill(URL(string: url)?.host ?? url, symbol: "link", look: "link")
        case .place(let title, _, _):
            pill(title, symbol: "mappin", look: "place")
        case .reaction(let emoji):
            background.isHidden = false
            background.backgroundColor = .white
            background.layer.cornerRadius = 40
            label.font = .systemFont(ofSize: 52)
            label.text = emoji
        }
        sizeToContent()
    }

    private func pill(_ text: String, symbol: String? = nil, look name: String) {
        let looks = Self.pillLooks[name] ?? [(.white, .black)]
        let (color, textColor) = looks[look % looks.count]
        label.textAlignment = .center
        background.isHidden = false
        background.backgroundColor = color
        background.layer.cornerRadius = 14
        label.font = .systemFont(ofSize: 24, weight: .bold)
        label.textColor = textColor
        if let symbol { label.attributedText = TextIcon.line(symbol, text, font: label.font, color: textColor) } else { label.text = text }
    }

    func sizeToContent() {
        let transform = self.transform
        self.transform = .identity
        let fits = label.sizeThatFits(CGSize(width: 280, height: CGFloat.greatestFiniteMagnitude))
        let padding: CGSize
        switch kind {
        case .reaction: padding = CGSize(width: 28, height: 28)
        case .emoji: padding = .zero
        case .text(_, let style, _, _, _): padding = style == 1 ? CGSize(width: 24, height: 12) : .zero
        default: padding = CGSize(width: 28, height: 14)
        }
        let center = self.center
        bounds = CGRect(origin: .zero, size: CGSize(width: fits.width + padding.width, height: fits.height + padding.height))
        self.center = center
        background.frame = bounds
        label.frame = bounds
        if case .reaction = kind { background.layer.cornerRadius = min(bounds.width, bounds.height) / 2 }
        // A mention, a link and a place are capsules, as the app's other capsules; a long one wrapped in lines keeps
        // round corners. A soft shadow keeps a white one apart from a light photo.
        if hasLooks { background.layer.cornerRadius = bounds.height <= 60 ? bounds.height / 2 : 18 }
        let lifted = hasLooks || { if case .reaction = kind { return true } else { return false } }()
        background.layer.shadowColor = UIColor.black.cgColor
        background.layer.shadowOpacity = lifted ? 0.18 : 0
        background.layer.shadowRadius = 6
        background.layer.shadowOffset = CGSize(width: 0, height: 2)
        self.transform = transform
    }

    /// The area the server keeps for an interactive sticker: centre, size and turn in percent of the canvas.
    func area(in canvas: CGSize) -> StoryArea? {
        let scale = sqrt(transform.a * transform.a + transform.c * transform.c)
        let rotation = atan2(transform.b, transform.a) * 180 / .pi
        let w = bounds.width * scale / canvas.width * 100, h = bounds.height * scale / canvas.height * 100
        let x = center.x / canvas.width * 100, y = center.y / canvas.height * 100
        guard x >= 0, x <= 100, y >= 0, y <= 100 else { return nil }
        let clampedW = min(100, max(0.5, w)), clampedH = min(100, max(0.5, h))
        switch kind {
        case .mention(let user, _): return StoryArea(type: "mention", x: x, y: y, w: clampedW, h: clampedH, rotation: rotation, user_id: user)
        case .link(let url): return StoryArea(type: "link", x: x, y: y, w: clampedW, h: clampedH, rotation: rotation, url: url)
        case .place(let title, let building, let room):
            return StoryArea(type: "place", x: x, y: y, w: clampedW, h: clampedH, rotation: rotation, title: title, building: building, room_id: room)
        case .reaction(let emoji): return StoryArea(type: "reaction", x: x, y: y, w: clampedW, h: clampedH, rotation: rotation, emoji: emoji)
        default: return nil
        }
    }
}

/// The story editor: the media on a 9:16 canvas (pinch and drag to place it), text, drawing, stickers; for a video
/// the part to publish (at most 60 s) and the sound. «Далее» opens who sees it, then the story goes to the queue.
@MainActor final class StoryEditorController: UIViewController, UIGestureRecognizerDelegate, UITextViewDelegate, PKCanvasViewDelegate {
    private let source: StorySource
    private let kit: StoriesKit
    private weak var session: ChatSession?
    private let canvas = UIView()
    /// Behind a photo that does not fill the frame: a gradient of its own colours, as Instagram fills it.
    private let backdrop = UIImageView()
    /// The canvas's centre lines, shown while a sticker carried there snaps to them.
    private let guideX = UIView(), guideY = UIView()
    /// Where the carried sticker would be without snapping.
    private var dragCenter: CGPoint = .zero
    private let mediaImage = UIImageView()
    private let mediaVideo = StoryPlayerView()
    private let items = UIView()
    private let drawing = PKCanvasView()
    private let toolPicker = PKToolPicker()
    /// The bin a sticker is dropped on: a glass circle, as the other controls over the picture.
    private let trash = PairxGlass.circle("trash", label: Strings.Common.delete, pointSize: 22)
    private let topBar = UIStackView()
    private let nextButton = UIButton(configuration: PairxGlass.prominent(tint: .white, foreground: .black))
    private let close = PairxGlass.circle("xmark", label: Strings.Common.close)
    private let doneDrawing = UIButton(configuration: PairxGlass.control())
    /// Takes the last stroke away, beside «Готово» while drawing.
    private let undoStroke = PairxGlass.circle("arrow.uturn.backward", label: Strings.Story.undo, pointSize: 17)
    private let trim = StoryTrimView()
    private let progressHUD = GlassProgressOverlay()
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var videoSize: CGSize = .zero
    private var videoDuration: Double = 0
    private var muted = false
    private var mediaTransform = CGAffineTransform.identity
    private var drawingMode = false
    private var draft = StoryDraft()
    private var editingText: (StoryCanvasItem?, UITextView)?
    private var textStyle = 0, textColor = 0, textFont = 0, textAlign = 0
    /// The video's cover, seconds from its start; nil — the first frame published.
    private var cover: Double?
    private var muteButton: UIButton?
    /// A draft this editor continues; applied once the canvas has its size.
    private let restored: StoryEditorDraft?
    private var restoredApplied = false
    /// The source is already in the draft folder.
    private var draftHasSource = false
    /// The story went to the queue or was thrown away: nothing more to keep.
    private var finished = false
    /// The publication goes out; the creator closes the whole flow.
    var onFinish: (() -> Void)?

    init(source: StorySource, kit: StoriesKit, session: ChatSession?, restored: StoryEditorDraft? = nil) {
        self.source = source
        self.kit = kit
        self.session = session
        self.restored = restored
        self.draftHasSource = restored != nil
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        overrideUserInterfaceStyle = .dark
        canvas.clipsToBounds = true
        canvas.layer.cornerRadius = 28
        canvas.layer.cornerCurve = .continuous
        canvas.backgroundColor = UIColor(white: 0.08, alpha: 1)
        view.addSubview(canvas)
        backdrop.contentMode = .scaleAspectFill
        backdrop.clipsToBounds = true
        canvas.addSubview(backdrop)
        mediaImage.contentMode = .scaleAspectFill
        canvas.addSubview(mediaImage)
        canvas.addSubview(mediaVideo)
        items.isUserInteractionEnabled = true
        canvas.addSubview(items)
        // Over the stickers, not among them: the video's overlay is drawn from `items` alone.
        for guide in [guideX, guideY] {
            guide.backgroundColor = UIColor.pairxAccentFill
            guide.isUserInteractionEnabled = false
            guide.alpha = 0
            canvas.addSubview(guide)
        }
        drawing.delegate = self
        drawing.backgroundColor = .clear
        drawing.isOpaque = false
        drawing.drawingPolicy = .anyInput
        // The ink keeps the colour picked: in a dark interface PencilKit inverts it, and the story would not match.
        drawing.overrideUserInterfaceStyle = .light
        drawing.isUserInteractionEnabled = false
        canvas.addSubview(drawing)
        trash.isUserInteractionEnabled = false
        trash.alpha = 0
        view.addSubview(trash)
        setUpBars()
        switch source {
        case .photo(let image):
            mediaImage.image = image
            mediaVideo.isHidden = true
            backdrop.image = Self.backdrop(for: image)
        case .video(let url):
            mediaImage.isHidden = true
            Task { await loadVideo(url) }
        }
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(mediaPinched(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(mediaPanned(_:)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(canvasTapped(_:)))
        for g in [pinch, pan, tap] as [UIGestureRecognizer] { g.delegate = self; canvas.addGestureRecognizer(g) }
        draft.audience = StoryAudience(rawValue: UserDefaults.standard.string(forKey: "pairx.stories.audience") ?? "") ?? .friends
        draft.period = StoryPeriod(rawValue: UserDefaults.standard.integer(forKey: "pairx.stories.period")) ?? .day
        if let restored { draft = restored.story; muted = restored.muted; cover = restored.cover; setMuteImage() }
        // The canvas itself observes the picker: only so does the chosen tool and colour reach the strokes.
        toolPicker.addObserver(drawing)
        // The picker shows the colours as the canvas draws them, whatever the app's own theme.
        toolPicker.colorUserInterfaceStyle = .light
        // Put away mid-edit, the story waits as a draft.
        NotificationCenter.default.addObserver(self, selector: #selector(saveDraftNow), name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// Published, kept as a draft or thrown away: the recorded or picked video is not needed any more (the queue and the
    /// draft hold their own; a draft's source is not touched). Once off the screen, so the player keeps its picture to the end.
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard finished, case .video(let url) = source else { return }
        player?.pause()
        MediaTemporary.removeStorySource(url)
    }

    /// The colours of the photo's top and bottom edges, a little darker, in a gradient from one to the other: a background
    /// that matches it, as Instagram's, drawn into the story as well. (A blur of the photo itself turned the middle of a
    /// landscape into dark blots.)
    private static func backdrop(for image: UIImage) -> UIImage? {
        guard let small = image.preparingThumbnail(of: CGSize(width: 60, height: 60 * image.size.height / max(1, image.size.width))),
              let input = CIImage(image: small) else { return nil }
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        func average(_ rect: CGRect) -> UIColor {
            var pixel = [UInt8](repeating: 0, count: 4)
            let mean = input.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: rect)])
            context.render(mean, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: nil)
            let shade: CGFloat = 0.82 / 255
            return UIColor(red: CGFloat(pixel[0]) * shade, green: CGFloat(pixel[1]) * shade, blue: CGFloat(pixel[2]) * shade, alpha: 1)
        }
        // Core Image counts from the bottom.
        let band = input.extent.height * 0.2
        let top = average(CGRect(x: 0, y: input.extent.maxY - band, width: input.extent.width, height: band))
        let bottom = average(CGRect(x: 0, y: input.extent.minY, width: input.extent.width, height: band))
        let size = CGSize(width: 90, height: 160)
        return UIGraphicsImageRenderer(size: size).image { drawing in
            let colors = [top.cgColor, bottom.cgColor] as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) else { return }
            drawing.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
        }
    }

    /// A photo close to the frame (a portrait, the camera's 3:4) fills it; a wider one fits its
    /// width over its own blurred backdrop, as Instagram does, instead of losing its sides.
    private static func fills(_ size: CGSize) -> Bool { size.width / max(1, size.height) <= 0.8 }

    private func setUpBars() {
        // Glass circles over the picture, as in the system Photos editor.
        func button(_ symbol: String, _ label: String, _ action: Selector) -> UIButton {
            let b = PairxGlass.circle(symbol, label: label, pointSize: 18)
            b.addTarget(self, action: action, for: .touchUpInside)
            b.widthAnchor.constraint(equalToConstant: 44).isActive = true
            b.heightAnchor.constraint(equalToConstant: 44).isActive = true
            return b
        }
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(close)
        // A column down the right edge, as Instagram's: five circles in a row ran into «Закрыть» on small iPhones.
        topBar.axis = .vertical
        topBar.spacing = 12
        topBar.addArrangedSubview(button("textformat", Strings.Story.text, #selector(addText)))
        topBar.addArrangedSubview(button("scribble.variable", Strings.Story.draw, #selector(startDrawing)))
        topBar.addArrangedSubview(button(PairxGlass.stickerSymbol, Strings.Composer.stickers, #selector(showStickers)))
        if case .video = source {
            topBar.addArrangedSubview(button("photo.on.rectangle", Strings.Story.cover, #selector(chooseCover)))
            let mute = button("speaker.wave.2.fill", Strings.Story.sound, #selector(toggleMute(_:)))
            muteButton = mute
            topBar.addArrangedSubview(mute)
        }
        view.addSubview(topBar)
        nextButton.configuration?.attributedTitle = AttributedString(Strings.Common.next, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]))
        nextButton.configuration?.image = PairxGlass.symbol("chevron.right", pointSize: 13, weight: .bold)
        nextButton.configuration?.imagePlacement = .trailing
        nextButton.configuration?.imagePadding = 6
        nextButton.addTarget(self, action: #selector(nextTapped), for: .touchUpInside)
        view.addSubview(nextButton)
        doneDrawing.configuration?.attributedTitle = AttributedString(Strings.Common.done, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]))
        doneDrawing.isHidden = true
        doneDrawing.addTarget(self, action: #selector(stopDrawing), for: .touchUpInside)
        view.addSubview(doneDrawing)
        undoStroke.isHidden = true
        undoStroke.isEnabled = false
        undoStroke.addTarget(self, action: #selector(undoTapped), for: .touchUpInside)
        view.addSubview(undoStroke)
        trim.isHidden = true
        trim.onChange = { [weak self] range in self?.trimmed(range) }
        view.addSubview(trim)
        view.addSubview(progressHUD)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        // The camera's frame exactly (StoryCanvasFrame): the picture stays put from the shot to the edit; «Далее» in the strip
        // under it.
        canvas.frame = StoryCanvasFrame.rect(in: view.bounds, safe: view.window?.safeAreaInsets ?? safe)
        items.frame = canvas.bounds
        drawing.frame = canvas.bounds
        backdrop.frame = canvas.bounds
        guideX.frame = CGRect(x: canvas.bounds.midX - 0.5, y: 0, width: 1, height: canvas.bounds.height)
        guideY.frame = CGRect(x: 0, y: canvas.bounds.midY - 0.5, width: canvas.bounds.width, height: 1)
        layoutMedia()
        let frame = canvas.frame
        close.frame = CGRect(x: frame.minX + 12, y: frame.minY + 12, width: 44, height: 44)
        let barSize = topBar.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        topBar.frame = CGRect(x: frame.maxX - 12 - barSize.width, y: frame.minY + 12, width: barSize.width, height: barSize.height)
        let doneWidth = doneDrawing.sizeThatFits(CGSize(width: 200, height: 44)).width
        doneDrawing.frame = CGRect(x: frame.maxX - 12 - doneWidth, y: frame.minY + 12, width: doneWidth, height: 44)
        undoStroke.frame = CGRect(x: frame.minX + 12, y: frame.minY + 12, width: 44, height: 44)
        let nextWidth = max(120, nextButton.sizeThatFits(CGSize(width: 240, height: 48)).width)
        let stripHeight = view.bounds.height - safe.bottom - frame.maxY
        nextButton.frame = CGRect(x: frame.maxX - 12 - nextWidth, y: frame.maxY + max(4, (stripHeight - 48) / 2), width: nextWidth, height: 48)
        trim.frame = CGRect(x: frame.minX + 12, y: frame.maxY - 66, width: frame.width - 24, height: 54)
        trash.frame = CGRect(x: frame.midX - 28, y: frame.maxY - 80, width: 56, height: 56)
        progressHUD.frame = view.bounds
        applyRestored()
    }

    /// Fills the canvas with the media (cover), then applies the person's pinch and drag.
    private var baseMediaFrame: CGRect {
        let content: CGSize
        var fill = true
        switch source {
        case .photo(let image): content = image.size; fill = Self.fills(image.size)
        case .video: content = videoSize == .zero ? canvas.bounds.size : videoSize
        }
        let across = canvas.bounds.width / max(1, content.width), down = canvas.bounds.height / max(1, content.height)
        let scale = fill ? max(across, down) : min(across, down)
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        return CGRect(x: (canvas.bounds.width - size.width) / 2, y: (canvas.bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    private func layoutMedia() {
        let base = baseMediaFrame
        for view in [mediaImage, mediaVideo] as [UIView] {
            view.transform = .identity
            view.frame = base
            view.transform = mediaTransform
        }
    }

    private func loadVideo(_ url: URL) async {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (natural, preferred) = try? await track.load(.naturalSize, .preferredTransform),
              let duration = try? await asset.load(.duration) else { return }
        let upright = CGRect(origin: .zero, size: natural).applying(preferred)
        videoSize = CGSize(width: abs(upright.width), height: abs(upright.height))
        videoDuration = duration.seconds
        let item = AVPlayerItem(asset: asset)
        let player = AVQueuePlayer()
        looper = AVPlayerLooper(player: player, templateItem: item, timeRange: CMTimeRange(start: .zero, duration: CMTime(seconds: min(videoDuration, StoryExport.maxDuration), preferredTimescale: 600)))
        mediaVideo.playerLayer.videoGravity = .resizeAspectFill
        mediaVideo.playerLayer.player = player
        self.player = player
        player.play()
        trim.configure(duration: videoDuration, asset: asset)
        trim.isHidden = videoDuration <= 1
        player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.05, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.trim.position = time.seconds }
        }
        player.isMuted = muted
        if let restored, restored.trimEnd > restored.trimStart, restored.trimStart < videoDuration {
            let range = restored.trimStart...min(videoDuration, restored.trimEnd)
            trim.set(range)
            trimmed(range)
        }
        view.setNeedsLayout()
    }

    private func trimmed(_ range: ClosedRange<Double>) {
        guard let player, let item = player.items().first ?? player.currentItem else { return }
        looper?.disableLooping()
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: item.asset),
                                timeRange: CMTimeRange(start: CMTime(seconds: range.lowerBound, preferredTimescale: 600),
                                                       end: CMTime(seconds: range.upperBound, preferredTimescale: 600)))
        player.play()
    }

    // MARK: - Media placement

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard !drawingMode, editingText == nil else { return false }
        // A sticker's own drag, pinch and turn always get it; only the media's pan and pinch stay off the stickers.
        // (The rule once applied to the stickers' recognizers too, and nothing on the story could be moved.)
        if gestureRecognizer is UITapGestureRecognizer || gestureRecognizer.view is StoryCanvasItem { return true }
        var view = touch.view
        while let current = view, current !== canvas {
            if current is StoryCanvasItem { return false }
            view = current.superview
        }
        return true
    }

    @objc private func mediaPinched(_ g: UIPinchGestureRecognizer) {
        let point = g.location(in: canvas)
        let pivot = CGPoint(x: point.x - canvas.bounds.midX, y: point.y - canvas.bounds.midY)
        mediaTransform = mediaTransform.translatedBy(x: 0, y: 0)
            .concatenating(CGAffineTransform(translationX: -pivot.x, y: -pivot.y))
            .concatenating(CGAffineTransform(scaleX: g.scale, y: g.scale))
            .concatenating(CGAffineTransform(translationX: pivot.x, y: pivot.y))
        let scale = sqrt(mediaTransform.a * mediaTransform.a + mediaTransform.c * mediaTransform.c)
        if scale < 0.5 { mediaTransform = mediaTransform.scaledBy(x: 0.5 / scale, y: 0.5 / scale) }
        if scale > 5 { mediaTransform = mediaTransform.scaledBy(x: 5 / scale, y: 5 / scale) }
        g.scale = 1
        layoutMedia()
    }

    @objc private func mediaPanned(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: canvas)
        mediaTransform = mediaTransform.concatenating(CGAffineTransform(translationX: t.x, y: t.y))
        g.setTranslation(.zero, in: canvas)
        layoutMedia()
    }

    @objc private func canvasTapped(_ g: UITapGestureRecognizer) {
        if let hit = items.hitTest(g.location(in: items), with: nil), let item = (hit as? StoryCanvasItem) ?? (hit.superview as? StoryCanvasItem) {
            if case .text = item.kind { editText(item) }
            if item.hasLooks {
                item.look += 1
                UISelectionFeedbackGenerator().selectionChanged()
            }
            return
        }
        addText()
    }

    // MARK: - Items

    private func place(_ item: StoryCanvasItem, at point: CGPoint? = nil, quiet: Bool = false) {
        item.center = point ?? CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        items.addSubview(item)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(itemPanned(_:)))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(itemPinched(_:)))
        let rotate = UIRotationGestureRecognizer(target: self, action: #selector(itemRotated(_:)))
        for g in [pan, pinch, rotate] as [UIGestureRecognizer] { g.delegate = self; item.addGestureRecognizer(g) }
        if !quiet { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    }

    @objc private func itemPanned(_ g: UIPanGestureRecognizer) {
        guard let item = g.view else { return }
        if g.state == .began { dragCenter = item.center }
        let t = g.translation(in: items)
        dragCenter = CGPoint(x: dragCenter.x + t.x, y: dragCenter.y + t.y)
        g.setTranslation(.zero, in: items)
        // Near the middle it holds on the centre line, as in Instagram, until the finger moves on.
        let snapX = abs(dragCenter.x - items.bounds.midX) < 8, snapY = abs(dragCenter.y - items.bounds.midY) < 8
        let wasSnapped = (guideX.alpha > 0, guideY.alpha > 0)
        item.center = CGPoint(x: snapX ? items.bounds.midX : dragCenter.x, y: snapY ? items.bounds.midY : dragCenter.y)
        let carrying = g.state == .began || g.state == .changed
        if carrying, (snapX && !wasSnapped.0) || (snapY && !wasSnapped.1) { UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6) }
        guideX.alpha = carrying && snapX ? 0.9 : 0
        guideY.alpha = carrying && snapY ? 0.9 : 0
        let overTrash = view.convert(trash.frame, to: items).insetBy(dx: -20, dy: -20).contains(g.location(in: items))
        switch g.state {
        case .began:
            // As in Instagram: the buttons step aside while a sticker is carried, the bin comes up.
            UIView.animate(withDuration: 0.2) { self.trash.alpha = 1; for v in [self.topBar, self.close, self.nextButton, self.trim] as [UIView] { v.alpha = 0 } }
            items.bringSubviewToFront(item)
        case .changed:
            if overTrash != (item.alpha < 1) { UISelectionFeedbackGenerator().selectionChanged() }
            UIView.animate(withDuration: 0.15) {
                self.trash.transform = overTrash ? CGAffineTransform(scaleX: 1.3, y: 1.3) : .identity
                item.alpha = overTrash ? 0.5 : 1
            }
        case .ended, .cancelled:
            UIView.animate(withDuration: 0.2) {
                self.trash.alpha = 0; self.trash.transform = .identity
                for v in [self.topBar, self.close, self.nextButton, self.trim] as [UIView] { v.alpha = 1 }
            }
            if overTrash { UIView.animate(withDuration: 0.15, animations: { item.alpha = 0; item.transform = item.transform.scaledBy(x: 0.3, y: 0.3) }) { _ in item.removeFromSuperview() } }
        default: break
        }
    }

    @objc private func itemPinched(_ g: UIPinchGestureRecognizer) {
        guard let item = g.view else { return }
        item.transform = item.transform.scaledBy(x: g.scale, y: g.scale)
        g.scale = 1
    }

    @objc private func itemRotated(_ g: UIRotationGestureRecognizer) {
        guard let item = g.view else { return }
        item.transform = item.transform.rotated(by: g.rotation)
        g.rotation = 0
    }

    // MARK: - Text

    @objc private func addText() { editText(nil) }

    private func editText(_ item: StoryCanvasItem?) {
        guard editingText == nil else { return }
        let field = UITextView()
        field.backgroundColor = .clear
        field.textColor = .white
        field.font = .systemFont(ofSize: 30, weight: .bold)
        field.textAlignment = .center
        field.tintColor = .white
        field.isScrollEnabled = false
        field.textContainerInset = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        field.delegate = self
        if case .text(let text, let style, let color, let font, let align)? = item?.kind { field.text = text; textStyle = style; textColor = color; textFont = font; textAlign = align }
        field.font = StoryCanvasItem.font(textFont, size: 30)
        field.textAlignment = StoryCanvasItem.alignment(textAlign)
        let dim = UIView(frame: view.bounds)
        dim.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        dim.tag = 4242
        // A tap beside the text finishes it, as in Instagram; touches in the text still place the cursor.
        let outside = UITapGestureRecognizer(target: self, action: #selector(dimTapped(_:)))
        outside.cancelsTouchesInView = false
        dim.addGestureRecognizer(outside)
        view.addSubview(dim)
        dim.addSubview(field)
        applyLook(field)
        fit(field)
        let palette = StoryColorBar(selected: textColor, style: textStyle) { [weak self, weak field] color, style in
            self?.textColor = color; self?.textStyle = style
            if let field { self?.applyLook(field); self?.fit(field) }
        }
        palette.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: 50)
        field.inputAccessoryView = palette
        var doneConfig = PairxGlass.control()
        doneConfig.attributedTitle = AttributedString(Strings.Common.done, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]))
        let done = UIButton(configuration: doneConfig)
        let doneWidth = done.sizeThatFits(CGSize(width: 200, height: 44)).width
        done.frame = CGRect(x: view.bounds.width - 16 - doneWidth, y: view.safeAreaInsets.top + 6, width: doneWidth, height: 44)
        done.addTarget(self, action: #selector(finishText), for: .touchUpInside)
        dim.addSubview(done)
        // The alignment where «Закрыть» was: one button going through centre, left and right, as Instagram's.
        let align = PairxGlass.circle(StoryCanvasItem.alignments[textAlign % 3].symbol, label: Strings.Story.alignment, pointSize: 17)
        align.accessibilityValue = StoryCanvasItem.alignments[textAlign % 3].name
        align.frame = CGRect(x: 16, y: view.safeAreaInsets.top + 6, width: 44, height: 44)
        align.addAction(UIAction { [weak self, weak field, weak align] _ in
            guard let self else { return }
            self.textAlign = (self.textAlign + 1) % StoryCanvasItem.alignments.count
            let next = StoryCanvasItem.alignments[self.textAlign]
            align?.configuration?.image = PairxGlass.symbol(next.symbol, pointSize: 17)
            align?.accessibilityValue = next.name
            field?.textAlignment = next.0
            UISelectionFeedbackGenerator().selectionChanged()
        }, for: .touchUpInside)
        dim.addSubview(align)
        // The typefaces in a row of chips under «Готово», as Instagram shows them.
        let fonts = StoryFontChips(selected: textFont) { [weak self, weak field] index in
            self?.textFont = index
            field?.font = StoryCanvasItem.font(index, size: 30)
            if let field { self?.fit(field) }
        }
        fonts.frame = CGRect(x: 0, y: view.safeAreaInsets.top + 56, width: view.bounds.width, height: 40)
        dim.addSubview(fonts)
        // Only «Готово» stays over the text, as in Instagram.
        topBar.isHidden = true; close.isHidden = true; nextButton.isHidden = true
        item?.isHidden = true
        editingText = (item, field)
        field.becomeFirstResponder()
    }

    /// The text being typed looks as it will on the story: its colour, background or shadow.
    private func applyLook(_ field: UITextView) {
        let tint = StoryCanvasItem.colors[textColor % StoryCanvasItem.colors.count]
        field.backgroundColor = textStyle == 1 ? tint : .clear
        field.layer.cornerRadius = 12
        field.textColor = textStyle == 1 && (tint == .white || tint == .systemYellow) ? .black : textStyle == 1 ? .white : tint
        field.layer.shadowColor = UIColor.black.cgColor
        field.layer.shadowOpacity = textStyle == 2 ? 0.6 : 0
        field.layer.shadowRadius = 3
        field.layer.shadowOffset = .zero
    }

    /// The field grows with its lines, clear of the font chips above and the keyboard below; past that it scrolls.
    /// At a fixed height the fourth line was cut off.
    private func fit(_ field: UITextView) {
        let width = view.bounds.width - 48
        let top = max(view.safeAreaInsets.top + 110, view.bounds.height * 0.2)
        let limit = view.bounds.height * 0.32
        let needed = field.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        field.isScrollEnabled = needed > limit
        // The capsule of a text on a background hugs its words, as on the story.
        let padding = field.textContainerInset.left + field.textContainerInset.right + field.textContainer.lineFragmentPadding * 2
        let words = ((field.text.isEmpty ? " " : field.text) as NSString).boundingRect(
            with: CGSize(width: width - padding, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin,
            attributes: [.font: field.font ?? StoryCanvasItem.font(textFont, size: 30)], context: nil).width
        let shown = textStyle == 1 ? min(width, max(60, ceil(words) + padding + 2)) : width
        field.frame = CGRect(x: (view.bounds.width - shown) / 2, y: top, width: shown, height: min(max(52, needed), limit))
    }

    func textViewDidChange(_ textView: UITextView) { fit(textView) }

    @objc private func dimTapped(_ gesture: UITapGestureRecognizer) {
        guard let (_, field) = editingText, let dim = field.superview else { return }
        let point = gesture.location(in: dim)
        // The text itself, «Готово» and the font chips answer their own taps.
        guard !dim.subviews.contains(where: { $0.frame.insetBy(dx: -8, dy: -8).contains(point) }) else { return }
        finishText()
    }

    @objc private func finishText() {
        guard let (item, field) = editingText else { return }
        editingText = nil
        let text = field.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // The colour bar rides on the keyboard: it goes with it.
        field.resignFirstResponder()
        view.viewWithTag(4242)?.removeFromSuperview()
        topBar.isHidden = false; close.isHidden = false; nextButton.isHidden = false
        if text.isEmpty { item?.removeFromSuperview(); return }
        let kind = StoryCanvasItem.Kind.text(text, style: textStyle, color: textColor, font: textFont, align: textAlign)
        if let item { item.kind = kind; item.isHidden = false } else { place(StoryCanvasItem(kind: kind)) }
    }

    // MARK: - Drawing

    @objc private func startDrawing() {
        drawingMode = true
        drawing.isUserInteractionEnabled = true
        toolPicker.setVisible(true, forFirstResponder: drawing)
        drawing.becomeFirstResponder()
        topBar.isHidden = true; close.isHidden = true; nextButton.isHidden = true; trim.isHidden = true
        doneDrawing.isHidden = false
        undoStroke.isHidden = false
        undoStroke.isEnabled = !drawing.drawing.strokes.isEmpty
    }

    @objc private func stopDrawing() {
        drawingMode = false
        drawing.isUserInteractionEnabled = false
        toolPicker.setVisible(false, forFirstResponder: drawing)
        drawing.resignFirstResponder()
        topBar.isHidden = false; close.isHidden = false; nextButton.isHidden = false
        trim.isHidden = videoDuration <= 1
        doneDrawing.isHidden = true
        undoStroke.isHidden = true
    }

    /// The last stroke goes; the button stays only while there is one.
    @objc private func undoTapped() {
        var current = drawing.drawing
        guard !current.strokes.isEmpty else { return }
        current.strokes.removeLast()
        drawing.drawing = current
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        undoStroke.isEnabled = !canvasView.drawing.strokes.isEmpty
    }

    // MARK: - Stickers

    @objc private func showStickers() {
        let sheet = UIHostingController(rootView: StoryStickerSheet(kit: kit, session: session) { [weak self] kind in
            self?.takeDownSheet { if let kind { self?.place(StoryCanvasItem(kind: kind)) } }
        }.storySheetBackground().environment(\.colorScheme, .dark).pairxTint())
        sheet.overrideUserInterfaceStyle = .dark
        sheet.sheetPresentationController?.detents = [.medium(), .large()]
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }

    @objc private func toggleMute(_ sender: UIButton) {
        muted.toggle()
        player?.isMuted = muted
        setMuteImage()
    }

    private func setMuteImage() {
        muteButton?.configuration?.image = PairxGlass.symbol(muted ? "speaker.slash.fill" : "speaker.wave.2.fill", pointSize: 18)
    }

    /// The video's cover: a frame of the chosen part, shown before the story plays and in grids.
    @objc private func chooseCover() {
        guard case .video(let url) = source else { return }
        let picker = StoryCoverPicker(url: url, range: trim.range, current: cover) { [weak self] seconds in
            if let seconds { self?.cover = seconds }
            self?.player?.play()
        }
        whenFree { [weak self] in
            self?.player?.pause()
            self?.present(picker, animated: true)
        }
    }

    @objc private func closeTapped() {
        // Closed or published already, the screen is on its way out.
        guard !finished else { return }
        // A continued draft is asked about too: closing it said nothing and threw it away.
        guard !items.subviews.isEmpty || !drawing.drawing.strokes.isEmpty || restored != nil else { discard(); return }
        // The story is not published yet: what goes is the edit, and the draft is the way to keep it.
        let alert = UIAlertController(title: Strings.Story.closeEditorQuestion, message: Strings.Story.closeEditorNote, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: Strings.Story.saveDraft, style: .default) { [weak self] _ in
            self?.saveDraft()
            self?.finished = true
            self?.dismiss(animated: true)
        })
        alert.addAction(UIAlertAction(title: Strings.Common.delete, style: .destructive) { [weak self] _ in self?.discard() })
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.overrideUserInterfaceStyle = .dark
        whenFree { [weak self] in self?.present(alert, animated: true) }
    }

    private func discard() {
        finished = true
        kit.drafts.clear()
        dismiss(animated: true)
    }

    // MARK: - Draft

    @objc private func saveDraftNow() { if !finished { saveDraft() } }

    /// Keeps the story being edited on the device: the source once, the stickers and text by their place on the canvas,
    /// the drawing, the media's placement, the video's part and cover, and what the publication sheet chose.
    private func saveDraft() {
        let width = canvas.bounds.width, height = canvas.bounds.height
        guard width > 0, height > 0 else { return }
        let entries: [StoryEditorDraft.Item] = items.subviews.compactMap { view in
            guard let item = view as? StoryCanvasItem else { return nil }
            let t = item.transform
            var entry = StoryEditorDraft.Item(kind: "", x: item.center.x / width, y: item.center.y / height,
                                              scale: sqrt(t.a * t.a + t.c * t.c), rotation: atan2(t.b, t.a) * 180 / .pi)
            switch item.kind {
            case .text(let text, let style, let color, let font, let align):
                entry.kind = "text"; entry.text = text; entry.style = style; entry.color = color; entry.font = font; entry.align = align
            case .emoji(let emoji): entry.kind = "emoji"; entry.emoji = emoji
            case .mention(let user, let name): entry.kind = "mention"; entry.user_id = user; entry.name = name
            case .link(let url): entry.kind = "link"; entry.url = url
            case .place(let title, let building, let room): entry.kind = "place"; entry.title = title; entry.building = building; entry.room = room
            case .reaction(let emoji): entry.kind = "reaction"; entry.emoji = emoji
            }
            // A mention's, a link's or a place's look rides in `style`, which only text uses otherwise.
            if item.hasLooks { entry.style = item.look }
            return entry
        }
        let t = mediaTransform
        var file = "source.jpg"
        var sourceURL: URL?
        switch source {
        case .photo(let image):
            if !draftHasSource, let data = image.jpegData(compressionQuality: 0.92) {
                let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("story-draft-\(UUID().uuidString).jpg")
                if (try? data.write(to: temporary)) != nil { sourceURL = temporary }
            }
        case .video(let url):
            file = "source." + (url.pathExtension.isEmpty ? "mov" : url.pathExtension.lowercased())
            if !draftHasSource { sourceURL = url }
        }
        if let restored, draftHasSource { file = restored.file }
        let value = StoryEditorDraft(kind: { if case .video = source { return "video" } else { return "photo" } }(), file: file, items: entries,
                                     media: [t.a, t.b, t.c, t.d, t.tx / width, t.ty / height], trimStart: trim.range.lowerBound, trimEnd: trim.range.upperBound,
                                     cover: cover, muted: muted, canvasWidth: width, story: draft, savedAt: Date().timeIntervalSince1970)
        let strokes = drawing.drawing.strokes.isEmpty ? nil : drawing.drawing.dataRepresentation()
        do {
            try kit.drafts.save(value, source: sourceURL, drawing: strokes)
            if sourceURL != nil { draftHasSource = true }
        } catch {}
        if case .photo = source, let sourceURL { try? FileManager.default.removeItem(at: sourceURL) }
    }

    /// A continued draft: its stickers, text, drawing and placement on this canvas.
    private func applyRestored() {
        guard let restored, !restoredApplied, canvas.bounds.width > 0 else { return }
        restoredApplied = true
        let width = canvas.bounds.width, height = canvas.bounds.height
        let ratio = width / max(1, restored.canvasWidth)
        for entry in restored.items {
            let kind: StoryCanvasItem.Kind?
            switch entry.kind {
            case "text": kind = .text(entry.text ?? "", style: entry.style ?? 0, color: entry.color ?? 0, font: entry.font ?? 0, align: entry.align ?? 0)
            case "emoji": kind = entry.emoji.map { .emoji($0) }
            case "mention": kind = entry.user_id.map { .mention(user: $0, name: entry.name ?? "") }
            case "link": kind = entry.url.map { .link($0) }
            case "place": kind = entry.title.map { .place(title: $0, building: entry.building, room: entry.room) }
            case "reaction": kind = entry.emoji.map { .reaction($0) }
            default: kind = nil
            }
            guard let kind else { continue }
            let item = StoryCanvasItem(kind: kind)
            if item.hasLooks { item.look = entry.style ?? 0 }
            place(item, at: CGPoint(x: entry.x * width, y: entry.y * height), quiet: true)
            item.transform = CGAffineTransform(rotationAngle: entry.rotation * .pi / 180).scaledBy(x: entry.scale * ratio, y: entry.scale * ratio)
        }
        if restored.media.count == 6 {
            let m = restored.media
            mediaTransform = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4] * width, ty: m[5] * height)
        }
        if restored.drawing, let data = try? Data(contentsOf: kit.drafts.drawingURL), let saved = try? PKDrawing(data: data) {
            drawing.drawing = ratio == 1 ? saved : saved.transformed(using: CGAffineTransform(scaleX: ratio, y: ratio))
        }
        layoutMedia()
    }

    // MARK: - Publishing

    @objc private func nextTapped() {
        // Mentions in stickers must see the story; the sheet starts from the last audience.
        draft.areas = items.subviews.compactMap { ($0 as? StoryCanvasItem)?.area(in: canvas.bounds.size) }
        let snapshot = UIGraphicsImageRenderer(size: CGSize(width: 108, height: 192)).image { _ in
            canvas.drawHierarchy(in: CGRect(x: 0, y: 0, width: 108, height: 192), afterScreenUpdates: false)
        }
        let sheet = UIHostingController(rootView: StoryPublishSheet(kit: kit, session: session, draft: draft, preview: snapshot) { [weak self] result in
            self?.takeDownSheet { if let result { self?.publish(result) } }
        }.environment(\.colorScheme, .dark).pairxTint())
        sheet.overrideUserInterfaceStyle = .dark
        sheet.sheetPresentationController?.detents = [.large()]
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }

    private func publish(_ result: StoryDraft) {
        guard !finished, progressHUD.isHidden else { return }
        draft = result
        draft.areas = items.subviews.compactMap { ($0 as? StoryCanvasItem)?.area(in: canvas.bounds.size) }
        UserDefaults.standard.set(draft.audience == .selected ? StoryAudience.friends.rawValue : draft.audience.rawValue, forKey: "pairx.stories.audience")
        UserDefaults.standard.set(draft.period.rawValue, forKey: "pairx.stories.period")
        // The drawing's picture as the canvas shows it: PencilKit renders the ink for the current traits, and in the
        // app's dark theme a white stroke would come out black.
        var drawn: UIImage?
        if !drawing.drawing.strokes.isEmpty {
            drawing.traitCollection.performAsCurrent {
                drawn = drawing.drawing.image(from: canvas.bounds, scale: StoryExport.size.width / max(1, canvas.bounds.width))
            }
        }
        progressHUD.isHidden = false
        progressHUD.text = Strings.Common.preparing
        switch source {
        case .photo:
            // The drawing is drawn once, from its own picture, not from the live canvas view.
            drawing.isHidden = true
            defer { drawing.isHidden = false }
            do {
                let file = try StoryExport.photo(canvas: canvas, drawing: drawn)
                enqueue(file: file, kind: "photo", cover: 0)
            } catch { fail(error) }
        case .video(let url):
            let overlay = StoryExport.overlay(items: items, canvasSize: canvas.bounds.size, drawing: drawn)
            let range = trim.range
            let placement = videoPlacement()
            let canvasSize = canvas.bounds.size
            let muted = self.muted
            player?.pause()
            Task {
                do {
                    let file = try await StoryExport.video(source: url, range: CMTimeRange(start: CMTime(seconds: range.lowerBound, preferredTimescale: 600),
                                                                                         end: CMTime(seconds: range.upperBound, preferredTimescale: 600)),
                                                           placement: placement, canvasSize: canvasSize, overlay: overlay, muted: muted) { [weak self] fraction in
                        Task { @MainActor in self?.progressHUD.text = Strings.Story.processingVideoShort(Int(fraction * 100)) }
                    }
                    // The cover is counted from the start of the published part.
                    let coverMs = Int(max(0, min(range.upperBound, self.cover ?? range.lowerBound) - range.lowerBound) * 1000)
                    enqueue(file: file, kind: "video", cover: min(coverMs, 60_000))
                } catch { fail(error) }
            }
        }
    }

    /// Upright video pixels → canvas points, as the video view is placed now.
    private func videoPlacement() -> CGAffineTransform {
        let base = baseMediaFrame
        let scale = base.width / max(1, videoSize.width)
        let toBase = CGAffineTransform(scaleX: scale, y: scale).concatenating(CGAffineTransform(translationX: base.minX, y: base.minY))
        // The view's transform turns around its centre.
        let center = CGPoint(x: base.midX, y: base.midY)
        let user = CGAffineTransform(translationX: -center.x, y: -center.y).concatenating(mediaTransform).concatenating(CGAffineTransform(translationX: center.x, y: center.y))
        return toBase.concatenating(user)
    }

    private func enqueue(file: URL, kind: String, cover: Int) {
        let preview = UIGraphicsImageRenderer(size: CGSize(width: 90, height: 160)).image { _ in canvas.drawHierarchy(in: CGRect(x: 0, y: 0, width: 90, height: 160), afterScreenUpdates: false) }
        do {
            try kit.queue.enqueue(file: file, kind: kind, coverMs: cover, draft: draft, preview: preview.jpegData(compressionQuality: 0.6))
            try? FileManager.default.removeItem(at: file)
            finished = true
            kit.drafts.clear()
            progressHUD.isHidden = true
            player?.pause()
            onFinish?()
        } catch { fail(error) }
    }

    private func fail(_ error: Error) {
        progressHUD.isHidden = true
        let alert = UIAlertController(title: Strings.Story.prepareOneFailed, message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default))
        alert.overrideUserInterfaceStyle = .dark
        present(alert, animated: true)
    }
}

/// The typefaces of a text: a row of chips, the chosen one filled.
final class StoryFontChips: UIScrollView {
    private var selected: Int
    private let onChange: (Int) -> Void
    private var chips: [UIButton] = []

    init(selected: Int, onChange: @escaping (Int) -> Void) {
        self.selected = selected; self.onChange = onChange
        super.init(frame: .zero)
        showsHorizontalScrollIndicator = false
        // The glass chips' shadow reaches past the row's 4 pt margins: clipped, it ended in hard lines. The row is as
        // wide as the screen, so nothing else shows past its edges.
        clipsToBounds = false
        for (index, name) in StoryCanvasItem.fonts.enumerated() {
            let chip = UIButton(configuration: PairxGlass.control())
            chip.accessibilityLabel = Strings.Story.fontNamed(name)
            chip.addAction(UIAction { [weak self] _ in self?.pick(index) }, for: .touchUpInside)
            addSubview(chip)
            chips.append(chip)
        }
        paint()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func pick(_ index: Int) { selected = index; paint(); onChange(index) }

    /// The chosen typeface is a white capsule, the others glass.
    private func paint() {
        for (index, chip) in chips.enumerated() {
            var config = index == selected ? PairxGlass.prominent(tint: .white, foreground: .black) : PairxGlass.control()
            config.attributedTitle = AttributedString(StoryCanvasItem.fonts[index], attributes: AttributeContainer([.font: StoryCanvasItem.font(index, size: 15)]))
            config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14)
            chip.configuration = config
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var x: CGFloat = 16
        for chip in chips {
            let size = chip.sizeThatFits(CGSize(width: 200, height: 32))
            chip.frame = CGRect(x: x, y: 4, width: size.width, height: 32)
            x += size.width + 8
        }
        contentSize = CGSize(width: x + 8, height: bounds.height)
    }
}

/// Colours and the text look (plain, on a background, with a shadow) above the keyboard.
final class StoryColorBar: UIView {
    private var selected: Int
    private var style: Int
    private let onChange: (Int, Int) -> Void
    private let stack = UIStackView()
    private let styleButton = UIButton(type: .system)

    init(selected: Int, style: Int, onChange: @escaping (Int, Int) -> Void) {
        self.selected = selected; self.style = style; self.onChange = onChange
        super.init(frame: .zero)
        // Over the dimmed story, as Instagram's colours: no bar of its own.
        backgroundColor = .clear
        styleButton.setImage(UIImage(systemName: "textformat", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)), for: .normal)
        styleButton.tintColor = .white
        // VoiceOver heard «textformat» and nothing of what it does or which style is on.
        styleButton.accessibilityLabel = Strings.Story.textStyle
        styleButton.accessibilityHint = Strings.Story.textStyleHint
        styleButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.style = (self.style + 1) % 3
            self.onChange(self.selected, self.style)
            self.updateAccessibility()
        }, for: .touchUpInside)
        addSubview(styleButton)
        stack.axis = .horizontal
        stack.distribution = .fillEqually
        for (index, color) in StoryCanvasItem.colors.enumerated() {
            let dot = UIButton(type: .custom)
            dot.backgroundColor = color
            dot.layer.cornerRadius = 13
            dot.layer.borderWidth = 2
            dot.layer.borderColor = UIColor.white.cgColor
            dot.accessibilityLabel = Self.colorNames.indices.contains(index) ? Self.colorNames[index] : Strings.Story.colorNumber(index + 1)
            dot.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.selected = index
                self.onChange(index, self.style)
                self.updateAccessibility()
            }, for: .touchUpInside)
            stack.addArrangedSubview(dot)
        }
        addSubview(stack)
        updateAccessibility()
    }
    /// The names of `StoryCanvasItem.colors`, in its order.
    private static var colorNames: [String] { [Strings.Color.white, Strings.Color.black, Strings.Color.blue, Strings.Color.red, Strings.Color.orange, Strings.Color.yellow, Strings.Color.green, Strings.Color.purple, Strings.Color.pink] }
    private func updateAccessibility() {
        styleButton.accessibilityValue = [Strings.Story.stylePlain, Strings.Story.styleFilled, Strings.Story.styleShadow][style % 3]
        // The style button shows which look is on: plain, filled or with a shadow.
        styleButton.backgroundColor = style == 1 ? .white : .clear
        styleButton.tintColor = style == 1 ? .black : .white
        styleButton.layer.shadowOpacity = style == 2 ? 0.8 : 0
        for (index, dot) in stack.arrangedSubviews.enumerated() {
            dot.accessibilityTraits = index == selected ? [.button, .selected] : .button
            // The chosen colour stands out: a thicker ring and a little larger.
            dot.layer.borderWidth = index == selected ? 3 : 1.5
            let chosen = index == selected
            UIView.animate(withDuration: 0.15) { dot.transform = chosen ? CGAffineTransform(scaleX: 1.18, y: 1.18) : .identity }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        styleButton.frame = CGRect(x: 12, y: 7, width: 36, height: 36)
        styleButton.layer.cornerRadius = 10
        styleButton.layer.shadowColor = UIColor.black.cgColor
        styleButton.layer.shadowRadius = 3
        styleButton.layer.shadowOffset = .zero
        stack.frame = CGRect(x: 60, y: 11, width: bounds.width - 76, height: 28)
        stack.spacing = 10
        for case let dot as UIButton in stack.arrangedSubviews { dot.layer.cornerRadius = 14 }
    }
}

/// The part of a video to publish: at most 60 seconds, chosen with two handles over a strip of its frames, as the
/// system Photos and Instagram trim; a line follows what plays.
final class StoryTrimView: UIView {
    private(set) var range: ClosedRange<Double> = 0...StoryExport.maxDuration
    private var duration: Double = 0
    private let track = UIView()
    private let frames = UIStackView()
    /// The parts left out, darkened.
    private let before = UIView(), after = UIView()
    private let selection = UIView()
    private let lowerHandle = UIImageView(), upperHandle = UIImageView()
    private let playhead = UIView()
    private let label = UILabel()
    private var generator: AVAssetImageGenerator?
    var onChange: ((ClosedRange<Double>) -> Void)?
    /// Seconds into the video now playing.
    var position: Double = 0 { didSet { placePlayhead() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        track.backgroundColor = UIColor.white.withAlphaComponent(0.25)
        track.layer.cornerRadius = 8
        track.clipsToBounds = true
        frames.axis = .horizontal
        frames.distribution = .fillEqually
        track.addSubview(frames)
        for dim in [before, after] {
            dim.backgroundColor = UIColor.black.withAlphaComponent(0.55)
            track.addSubview(dim)
        }
        selection.layer.borderColor = UIColor.white.cgColor
        selection.layer.borderWidth = 2
        selection.layer.cornerRadius = 8
        selection.isUserInteractionEnabled = false
        for (handle, symbol) in [(lowerHandle, "chevron.compact.left"), (upperHandle, "chevron.compact.right")] {
            handle.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))
            handle.tintColor = .black
            handle.contentMode = .center
            handle.backgroundColor = .white
            handle.layer.cornerRadius = 8
            selection.addSubview(handle)
        }
        lowerHandle.layer.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        upperHandle.layer.maskedCorners = [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        playhead.backgroundColor = .white
        playhead.layer.cornerRadius = 1
        playhead.layer.shadowColor = UIColor.black.cgColor
        playhead.layer.shadowOpacity = 0.5
        playhead.layer.shadowRadius = 2
        playhead.layer.shadowOffset = .zero
        playhead.isUserInteractionEnabled = false
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        label.textColor = .white
        label.textAlignment = .center
        label.layer.shadowColor = UIColor.black.cgColor
        label.layer.shadowOpacity = 0.5
        label.layer.shadowRadius = 2
        label.layer.shadowOffset = .zero
        for v in [track, selection, playhead, label] { addSubview(v) }
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(panned(_:))))
        isAccessibilityElement = true
        accessibilityLabel = Strings.Story.trim
        accessibilityTraits = .adjustable
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(duration: Double, asset: AVAsset? = nil) {
        self.duration = duration
        range = 0...min(duration, StoryExport.maxDuration)
        if let asset { loadFrames(asset) }
        setNeedsLayout()
    }

    /// Nine frames across the whole video, small, filled in as they come.
    private func loadFrames(_ asset: AVAsset) {
        frames.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let count = 9
        for _ in 0..<count {
            let image = UIImageView()
            image.contentMode = .scaleAspectFill
            image.clipsToBounds = true
            frames.addArrangedSubview(image)
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 120, height: 120)
        self.generator = generator
        let times = (0..<count).map { NSValue(time: CMTime(seconds: duration * (Double($0) + 0.5) / Double(count), preferredTimescale: 600)) }
        generator.generateCGImagesAsynchronously(forTimes: times) { [weak self] requested, image, _, _, _ in
            guard let image, let index = times.firstIndex(where: { CMTimeCompare($0.timeValue, requested) == 0 }) else { return }
            let picture = UIImage(cgImage: image)
            Task { @MainActor in
                guard let frames = self?.frames.arrangedSubviews, index < frames.count else { return }
                (frames[index] as? UIImageView)?.image = picture
            }
        }
    }

    private static func seconds(_ value: Double) -> String {
        (value < 10 ? String(format: "%.1f", value) : String(Int(value.rounded()))).replacingOccurrences(of: ".", with: ",")
    }

    private func placePlayhead() {
        guard duration > 0, bounds.width > 0 else { playhead.isHidden = true; return }
        playhead.isHidden = position < range.lowerBound || position > range.upperBound
        let x = bounds.width * position / duration
        playhead.frame = CGRect(x: min(max(x - 1, 0), bounds.width - 2), y: track.frame.minY - 2, width: 2, height: track.frame.height + 4)
    }

    override func accessibilityIncrement() { shift(by: 1) }
    override func accessibilityDecrement() { shift(by: -1) }

    /// VoiceOver moves the whole window a second at a time.
    private func shift(by step: Double) {
        let length = range.upperBound - range.lowerBound
        let start = max(0, min(duration - length, range.lowerBound + step))
        range = start...(start + length)
        setNeedsLayout()
        onChange?(range)
    }

    /// A range kept in a draft, within the video and at most a minute.
    func set(_ value: ClosedRange<Double>) {
        guard duration > 0 else { return }
        let lower = max(0, min(value.lowerBound, duration - 1))
        range = lower...max(lower + 1, min(duration, value.upperBound, lower + StoryExport.maxDuration))
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        track.frame = CGRect(x: 0, y: 18, width: bounds.width, height: bounds.height - 18)
        frames.frame = track.bounds
        guard duration > 0 else { return }
        let x0 = bounds.width * range.lowerBound / duration, x1 = bounds.width * range.upperBound / duration
        selection.frame = CGRect(x: x0, y: track.frame.minY, width: max(32, x1 - x0), height: track.frame.height)
        lowerHandle.frame = CGRect(x: 0, y: 0, width: 14, height: selection.bounds.height)
        upperHandle.frame = CGRect(x: selection.bounds.width - 14, y: 0, width: 14, height: selection.bounds.height)
        before.frame = CGRect(x: 0, y: 0, width: x0, height: track.bounds.height)
        after.frame = CGRect(x: x1, y: 0, width: max(0, track.bounds.width - x1), height: track.bounds.height)
        label.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 14)
        label.text = Strings.Story.trimLength(Self.seconds(range.upperBound - range.lowerBound), Self.seconds(duration))
        accessibilityValue = Strings.Story.trimRange(Self.seconds(range.lowerBound), Self.seconds(range.upperBound))
        placePlayhead()
    }

    @objc private func panned(_ g: UIPanGestureRecognizer) {
        guard duration > 0 else { return }
        let point = g.location(in: self)
        let time = max(0, min(duration, Double(point.x / max(1, bounds.width)) * duration))
        let length = range.upperBound - range.lowerBound
        // Near a handle the handle moves; inside the window the whole window slides.
        let lowerX = bounds.width * range.lowerBound / duration, upperX = bounds.width * range.upperBound / duration
        if abs(point.x - lowerX) < 24 {
            range = max(0, min(time, range.upperBound - 1), range.upperBound - StoryExport.maxDuration)...range.upperBound
        } else if abs(point.x - upperX) < 24 {
            range = range.lowerBound...min(duration, max(time, range.lowerBound + 1), range.lowerBound + StoryExport.maxDuration)
        } else {
            let start = max(0, min(duration - length, time - length / 2))
            range = start...(start + length)
        }
        setNeedsLayout()
        if g.state == .ended { onChange?(range) }
    }
}

/// The video's cover: a frame of the published part, chosen with a slider over a large preview.
final class StoryCoverPicker: UIViewController {
    private let generator: AVAssetImageGenerator
    private let range: ClosedRange<Double>
    private var seconds: Double
    private let done: (Double?) -> Void
    private let preview = UIImageView()
    private let slider = UISlider()
    private let titleLabel = UILabel()
    private let cancel = UIButton(configuration: PairxGlass.control())
    private let confirm = UIButton(configuration: PairxGlass.prominent(tint: .white, foreground: .black))

    init(url: URL, range: ClosedRange<Double>, current: Double?, done: @escaping (Double?) -> Void) {
        generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 1280)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        self.range = range
        self.seconds = min(range.upperBound, max(range.lowerBound, current ?? range.lowerBound))
        self.done = done
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override var prefersStatusBarHidden: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        overrideUserInterfaceStyle = .dark
        preview.contentMode = .scaleAspectFill
        preview.clipsToBounds = true
        preview.layer.cornerRadius = 14
        preview.backgroundColor = UIColor(white: 0.1, alpha: 1)
        view.addSubview(preview)
        titleLabel.text = Strings.Story.cover
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        view.addSubview(titleLabel)
        cancel.configuration?.title = Strings.Common.cancel
        cancel.addAction(UIAction { [weak self] _ in self?.finish(nil) }, for: .touchUpInside)
        view.addSubview(cancel)
        confirm.configuration?.attributedTitle = AttributedString(Strings.Common.done, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]))
        confirm.addAction(UIAction { [weak self] _ in self?.finish(self?.seconds) }, for: .touchUpInside)
        view.addSubview(confirm)
        slider.minimumValue = Float(range.lowerBound)
        slider.maximumValue = Float(max(range.lowerBound + 0.1, range.upperBound - 0.05))
        slider.value = Float(seconds)
        slider.tintColor = .white
        slider.accessibilityLabel = Strings.Story.coverFrame
        slider.addTarget(self, action: #selector(moved), for: .valueChanged)
        view.addSubview(slider)
        render()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets
        titleLabel.frame = CGRect(x: 80, y: safe.top + 8, width: view.bounds.width - 160, height: 40)
        let cancelWidth = cancel.sizeThatFits(CGSize(width: 200, height: 44)).width
        let confirmWidth = confirm.sizeThatFits(CGSize(width: 200, height: 44)).width
        cancel.frame = CGRect(x: 16, y: safe.top + 6, width: cancelWidth, height: 44)
        confirm.frame = CGRect(x: view.bounds.width - 16 - confirmWidth, y: safe.top + 6, width: confirmWidth, height: 44)
        let available = view.bounds.height - safe.top - safe.bottom - 140
        let height = min(available, (view.bounds.width - 48) * 16 / 9)
        let width = height * 9 / 16
        preview.frame = CGRect(x: (view.bounds.width - width) / 2, y: safe.top + 60, width: width, height: height)
        slider.frame = CGRect(x: 24, y: preview.frame.maxY + 24, width: view.bounds.width - 48, height: 32)
    }

    @objc private func moved() {
        seconds = Double(slider.value)
        render()
    }

    private func render() {
        generator.cancelAllCGImageGeneration()
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        generator.generateCGImageAsynchronously(for: time) { [weak self] image, _, _ in
            guard let image else { return }
            let picture = UIImage(cgImage: image)
            Task { @MainActor in self?.preview.image = picture }
        }
    }

    private func finish(_ value: Double?) {
        guard !isBeingDismissed else { return }
        generator.cancelAllCGImageGeneration()
        dismiss(animated: true) { [done] in done(value) }
    }
}
