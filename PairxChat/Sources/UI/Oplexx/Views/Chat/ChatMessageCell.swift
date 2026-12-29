// Adapted from Oplexx Views/Chat/ChatMessageCell.swift
import AVFoundation
import UIKit

// MARK: - Waveform Bar View (pure CALayer, no Auto Layout)

final class WaveformBarView: UIView {
    var samples: [UInt8] = [] { didSet { updateBarHeights() } }
    /// Set 20 times a second by the chat's playback tick (ChatCollectionViewController.syncPlayback), mostly to the same
    /// value: only a change recolours the 40 bars, so an idle voice message costs nothing while the chat scrolls.
    var progress: Float = 0 { didSet { if progress != oldValue { updateBarColors() } } }
    var activeColor: UIColor = .white { didSet { updateBarColors() } }
    var inactiveColor: UIColor = UIColor.white.withAlphaComponent(0.3) { didSet { updateBarColors() } }

    private var barLayers: [CALayer] = []
    private let barCount = 40

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        createBars()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func createBars() {
        for _ in 0..<barCount {
            let bar = CALayer()
            bar.cornerRadius = 1.25
            layer.addSublayer(bar)
            barLayers.append(bar)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateBarHeights()
        updateBarColors()
    }

    private func updateBarHeights() {
        let normalized = normalizeSamples()
        let totalSpacing = CGFloat(barCount - 1) * 1.5
        let barW = (bounds.width - totalSpacing) / CGFloat(barCount)
        for i in 0..<barCount {
            let h = max(3, CGFloat(normalized[i]) * bounds.height)
            let x = CGFloat(i) * (barW + 1.5)
            let y = (bounds.height - h) / 2
            barLayers[i].frame = CGRect(x: x, y: y, width: barW, height: h)
            barLayers[i].cornerRadius = barW / 2
        }
    }

    private func updateBarColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for i in 0..<barCount {
            let isActive = Float(i) / Float(barCount) <= progress
            barLayers[i].backgroundColor = (isActive ? activeColor : inactiveColor).cgColor
        }
        CATransaction.commit()
    }

    private func normalizeSamples() -> [Float] {
        guard !samples.isEmpty else { return Array(repeating: 0.15, count: barCount) }
        var result = [Float]()
        let step = Float(samples.count) / Float(barCount)
        for i in 0..<barCount {
            let startIdx = Int(Float(i) * step)
            let endIdx = min(Int(Float(i + 1) * step), samples.count)
            let slice = samples[startIdx..<endIdx]
            let avg = slice.isEmpty ? 0 : Float(slice.reduce(0) { $0 + Int($1) }) / Float(slice.count) / 255.0
            result.append(max(0.1, avg))
        }
        return result
    }
}

// MARK: - Measurement (Signal-style pre-calculated layout)

/// The side the bubble's tail points to, as in Apple's Messages: only the last bubble of a run has one, on the sender's side.
enum ChatBubbleTail { case none, left, right }

struct ChatCellMeasurement {
    var cellHeight: CGFloat
    var bubbleFrame: CGRect
    var cornerRadii: (tl: CGFloat, tr: CGFloat, bl: CGFloat, br: CGFloat)
    /// Drawn outside `bubbleFrame` (`ChatMessageCell.tailOut` sideways, `tailDrop` down), so nothing inside moves for it.
    var tail: ChatBubbleTail = .none

    /// Pairx bots: the buttons under a bot's message, relative to the cell (BotButtonsView).
    var keyboardFrame: CGRect?

    // Sub-component frames (relative to bubbleView origin)
    var senderFrame: CGRect?
    var replyFrame: CGRect?
    var replyBarFrame: CGRect?
    var replySenderFrame: CGRect?
    var replyTextFrame: CGRect?
    var replyQuoteIconFrame: CGRect?
    var forwardFrame: CGRect?
    var forwardIconFrame: CGRect?
    var forwardHeaderFrame: CGRect?
    var forwardTextFrame: CGRect?
    var imageFrame: CGRect?
    /// Pairx: an album's tiles, in `imageFrame`'s own coordinates.
    var albumFrames: [CGRect] = []
    var textFrame: CGRect?
    var metaFrame: CGRect = .zero
    var pinIconFrame: CGRect?
    var editedFrame: CGRect?
    var timeFrame: CGRect = .zero
    var readCheckFrame: CGRect?

    // Voice message (inside bubble)
    var voicePlayBtnFrame: CGRect?
    var voiceWaveformFrame: CGRect?
    var voiceDurationFrame: CGRect?
    var voiceTranscribeBtnFrame: CGRect?
    var voiceTranscriptionFrame: CGRect?

    // Video circle (relative to contentView, no bubble)
    var isVideoCircleLayout: Bool = false
    var videoCircleFrame: CGRect?
    var videoCirclePlayFrame: CGRect?
    var videoCircleDurBadgeFrame: CGRect?
    // For video circle, meta is relative to contentView too
    var videoCircleMetaFrame: CGRect?

    // Image overlay meta (pill on image-only messages)
    var imageOverlayPillFrame: CGRect?  // relative to imageWrapper
    var imageOverlayTimeFrame: CGRect?  // relative to pill
    var imageOverlayCheckFrame: CGRect? // relative to pill

    // Big emoji (no bubble, large font)
    var isBigEmojiLayout: Bool = false
    var bigEmojiFont: UIFont?

    // Link preview (accent bar + site name + title + optional image)
    var linkPreviewFrame: CGRect?       // container relative to bubbleView
    var linkPreviewBarFrame: CGRect?    // accent bar relative to preview container
    var linkPreviewSiteFrame: CGRect?   // site name relative to preview container
    var linkPreviewTitleFrame: CGRect?  // title relative to preview container
    var linkPreviewDescFrame: CGRect?   // description relative to preview container
    var linkPreviewImageFrame: CGRect?  // thumbnail relative to preview container

    // File attachment
    var fileIconFrame: CGRect?
    var fileNameFrame: CGRect?
    var fileSizeFrame: CGRect?

    // Call bubble
    var isCallLayout: Bool = false
    var callIconFrame: CGRect?
    var callTitleFrame: CGRect?
    var callDurationFrame: CGRect?
    var callButtonFrame: CGRect?

    // Collapsed long message
    var isTextCollapsed: Bool = false
    var moreButtonFrame: CGRect?        // relative to bubbleView
    var textGradientFrame: CGRect?      // gradient overlay area relative to bubbleView

    // Reactions (relative to contentView)
    var reactionsFrame: CGRect?
    /// Each reaction's chip from the corner of `reactionsFrame`, and the width its rows were broken at.
    var reactionFrames: [CGRect] = []
    var reactionsMaxWidth: CGFloat = 0
}

// MARK: - ChatMessageCell (Signal-style manual layout)

final class ChatMessageCell: UICollectionViewCell {
    static let reuseId = "ChatMessageCell"

    // MARK: - Views (all direct subviews, NO Auto Layout)

    private let bubbleView = UIView()
    /// The bubble's fill in its own shape, a stretchable picture: a shape mask on every
    /// bubble made the GPU draw each one apart on every frame, and the chat scrolled at 60 Hz on a 120 Hz screen. The
    /// mask stays only where the content must be cut to the shape (`clipsBubble`).
    private let bubbleShape = UIImageView()
    private let bubbleClip = CAShapeLayer()
    /// The colour the bubble is filled with (`setBubbleFill`).
    private var bubbleFill: UIColor?
    private let outgoingGradient = CAGradientLayer()
    private let senderLabel = UILabel()
    private let replyView = UIView()
    private let replyBar = UIView()
    private let replySenderLabel = UILabel()
    private let replyTextLabel = UILabel()
    private let forwardView = UIView()
    private let forwardIcon = UIImageView()
    private let forwardHeaderLabel = UILabel()
    private let forwardTextLabel = UILabel()
    private let imageWrapper = UIView()
    private let imageView = UIImageView()
    /// Pairx: an album's tiles in the picture's place (`send_album`).
    private let albumView = AlbumMosaicView()
    private let videoPlayIcon = UIImageView()
    private let imagePlaceholder = UIActivityIndicatorView(style: .medium)
    /// The photo could not be loaded: in the spinner's place, a tap asks again (`retryImage`).
    private let imageRetryIcon = UIImageView()
    private var failedImageURL: URL?
    private let imageMetaPill = UIView()
    private let imageTimeLabel = UILabel()
    private let imageReadCheck = UIImageView()
    private let textLabel = LinkOnlyTextView()
    private let pinIcon = UIImageView()
    private let editedLabel = UILabel()
    private let timeLabel = UILabel()
    private let readCheck = UIImageView()
    /// Tiny spinner shown in place of `readCheck` while a message is still
    /// being sent to the server — i.e. the optimistic row has a negative
    /// temp id (equivalent: animated `clock` glyph in status).
    /// Scaled to ~60% so it sits flush with the rest of the meta pill.
    private let sendingIndicator = UIActivityIndicatorView(style: .medium)
    /// Pairx: an own message that is queued on the device and did not go out. Which moves aside for it; an outgoing bubble always has that room, so nothing is re-measured.
    private let unsentBadge = UIImageView()
    private let senderAvatar = UIAvatarView()
    private static let unsentInset: CGFloat = 30

    // Voice message views
    private let voicePlayBtn = UIButton(type: .system)
    private let voiceWaveform = WaveformBarView()
    private let voiceDurationLabel = UILabel()

    // Video circle views
    private let videoCircleContainer = UIView()
    private let videoCircleThumbnail = UIImageView()
    private let videoCirclePlayIcon = UIImageView()
    private let videoCircleDurBadge = UIView()
    /// «Прослушано»: a dot after the length while nobody played mine, or until I play another's.
    private let voiceListenedDot = UIView()
    private let vcListenedDot = UIView()
    private let videoCircleDurLabel = UILabel()
    private let videoCircleBorder = CAShapeLayer()
    // Video circle meta (outside bubble, on contentView)
    private let vcTimeLabel = UILabel()
    private let vcReadCheck = UIImageView()

    // Link preview views
    private let linkPreviewContainer = UIView()
    private let linkPreviewBar = UIView()
    private let linkPreviewSiteLabel = UILabel()
    private let linkPreviewTitleLabel = UILabel()
    private let linkPreviewDescLabel = UILabel()
    private let linkPreviewImage = UIImageView()

    // File attachment views
    private let fileIconView = UIImageView()
    /// Pairx: how much of a queued photo, file or voice message has gone up, over the photo or around its button.
    private let uploadRing = UploadRingView()
    /// The upload ring of a just sent attachment playing its close (`UploadRingView.finish`).
    private var finishingUpload = false
    private enum UploadAnchor { case image, file, voice }
    private var uploadAnchor: UploadAnchor?
    private let fileNameLabel = UILabel()
    private let fileSizeLabel = UILabel()
    /// Pairx: how much of a big attachment has gone or come and how long is left, on its picture (`setTransfer`); a file
    /// says it in the line of its size.
    private let transferPill = UILabel()
    /// Over a photo, a video or an album whose files wait for a tap.
    private let loadPill = MediaLoadPill()
    /// The bytes of this bubble's video, as its message says.
    private var videoSize: Int64?
    private var transfer: TransferMeter.Reading?
    /// A file's size as it stands when nothing moves.
    private var fileSizeText: String?

    // Collapsed long message views
    private let textGradientView = UIView()
    private let textGradientLayer = CAGradientLayer()
    private let moreButton = UIButton(type: .system)

    // Reactions (rebuilt on each configure)
    private var reactionViews: [UIView] = []

    // Selection
    private let selectionCircle = UIView()
    private let selectionCheckmark = UIImageView()
    private(set) var isInSelectionMode = false
    private(set) var isSelectedForMulti = false
    static let selectionOffset: CGFloat = 32 // Signal: 24pt circle + 8pt spacing
    /// Pairx: in a group, incoming messages leave room for the author's avatar (32pt and a 6pt gap).
    static let groupAvatarColumn: CGFloat = 38

    // MARK: - State

    private(set) var messageId: Int = 0
    /// The bubble in the content view: a removed message draws back into its corner (ChatRemovalMotion).
    var bubbleFrameInContent: CGRect { bubbleView.convert(bubbleView.bounds, to: contentView) }

    /// The message itself as measured, a bubble or a round video, which has no bubble: what makes room for the selection's
    /// circle and what the circle stands beside.
    var selectionAnchor: CGRect? { measurement.map { $0.videoCircleFrame ?? $0.bubbleFrame } }

    /// The bubble taken apart for the send flight (ChatCollectionViewController.flySent): its shape without content,
    /// its words, the message it answers and its time and ticks, each drawn as it stands, with frames in the bubble.
    struct SendFlightParts {
        /// Stretchable: it keeps its corners and tail at any size.
        let shape: UIImage
        /// How far the shape stands out of the bubble (its tail).
        let shapeOutset: UIEdgeInsets
        let bubble: CGRect
        let text: (image: UIImage, frame: CGRect)?
        /// Where the first letter stands in the bubble.
        let firstGlyph: CGPoint
        /// The quote of the message answered, at the bubble's top.
        let reply: (image: UIImage, frame: CGRect)?
        let meta: [(image: UIImage, frame: CGRect)]
    }
    func sendFlightParts() -> SendFlightParts? {
        layoutIfNeeded()
        guard bubbleView.bounds.width > 1, bubbleView.bounds.height > 1, !bubbleView.isHidden else { return nil }
        let format = UIGraphicsImageRendererFormat.preferred()
        func draw(_ view: UIView) -> UIImage? {
            guard view.bounds.width > 0, view.bounds.height > 0, !view.isHidden, view.alpha > 0.01 else { return nil }
            return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in _ = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true) }
        }
        let text = draw(textLabel).map { ($0, textLabel.frame) }
        let reply = draw(replyView).map { ($0, replyView.frame) }
        let meta = [pinIcon, editedLabel, timeLabel, readCheck, sendingIndicator].compactMap { view in draw(view).map { ($0, view.frame) } }
        // The shape is the bubble's own stretchable picture, tail and all (a masked view draws empty).
        let r = measurement?.cornerRadii ?? (Self.bubbleRadius, Self.bubbleRadius, Self.bubbleRadius, Self.bubbleRadius)
        let tail: ChatBubbleTail = bubbleFill == nil ? .none : measurement?.tail ?? .none
        let shape = Self.shapeImage(r, tail: tail, color: (bubbleFill ?? .clear).resolvedColor(with: traitCollection))
        let bounds = bubbleView.bounds
        let outset = Self.shapeFrame(bounds, tail: tail)
        let shapeOutset = UIEdgeInsets(top: 0, left: bounds.minX - outset.minX, bottom: outset.maxY - bounds.maxY, right: outset.maxX - bounds.maxX)
        let glyph = CGPoint(x: textLabel.frame.minX + textLabel.textContainerInset.left + textLabel.textContainer.lineFragmentPadding,
                            y: textLabel.frame.minY + textLabel.textContainerInset.top)
        return SendFlightParts(shape: shape, shapeOutset: shapeOutset, bubble: bubbleFrameInContent, text: text, firstGlyph: glyph, reply: reply, meta: meta)
    }
    /// `replyToId` of the message currently shown in this cell, captured at
    /// configure-time so the reply-preview tap handler knows where to jump.
    private var replyTargetMessageId: Int?
    /// Pairx: the chat of a replied message elsewhere (ChatReplyInfo); a tap opens it there.
    private var replyTargetChatId: Int?
    private let replyQuoteIcon = UIImageView(image: UIImage(systemName: "quote.closing", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold))
        ?? UIImage(systemName: "text.quote"))
    /// A tap on a reply to a message of another chat: (chat, message).
    var onReplyElsewhereTap: ((Int, Int) -> Void)?
    /// The flash of `flashHighlight`, gone on reuse.
    fileprivate var highlightLayers: [CALayer] = []
    private(set) var isMineMsg: Bool = false
    private var imageCacheKey: String = ""
    /// The photo itself, shown over its thumbnail once it is here (BubblePhoto); nil for a video, a GIF, a queued photo.
    private var sharpURL: URL?
    private var measurement: ChatCellMeasurement?
    private var imageLoadTask: Task<Void, Never>?
    /// The beginning of the video on screen, fetched before it is tapped (VideoStream.warm).
    private var videoWarming: Task<Void, Never>?
    /// The file of this bubble, which the rules may let come by itself (AttachmentStore.loadAhead).
    private var fileAhead: (url: URL, name: String, size: Int64?)?
    /// Out of the screen: nothing is fetched ahead for it (`rest`).
    private var resting = false
    /// The mark of what waits stands in the middle: a photo waits, not only a video.
    private var loadPillCentred = false
    /// The photo was asked for by a tap: the spinner turns until it is here, over its thumbnail.
    private var loadingByTap = false
    /// The picture whose sharp photo has not come yet: asked for at once when the connection is back (`retryImage`), or when the
    /// rules let it (`reconsider`).
    private var awaitedURL: URL?
    private var linkPreviewTask: Task<Void, Never>?
    private var linkPreviewImageKey: String?
    private var onImageTap: ((URL) -> Void)?
    private var onVideoTap: ((URL) -> Void)?
    private var onFileTap: ((URL, String?) -> Void)?
    var onReactionTap: ((Int, String) -> Void)?
    /// Invoked on link tap. `displayText` is set only when the visible text of
    /// the link differs from the URL (concealed/masked link) — VC should warn
    /// the user before opening.
    var onLinkTap: ((URL, _ displayText: String?) -> Void)?
    /// Pairx: the author's avatar or name over a group message.
    var onSenderTap: ((Int) -> Void)?
    /// Pairx bots: «через @бот» over a message was tapped — the bot's username.
    var onViaTap: ((String) -> Void)?
    /// Pairx bots: a button under the message pressed (row, column), and the buttons themselves.
    var onBotButton: ((Int, Int) -> Void)?
    private lazy var botButtons: BotButtonsView = {
        let view = BotButtonsView()
        view.isHidden = true
        view.onPress = { [weak self] row, column in self?.onBotButton?(row, column) }
        contentView.addSubview(view)
        return view
    }()
    /// The spinner on a pressed button until the bot answers.
    func setBotButtonBusy(_ position: (Int, Int)?) { botButtons.setBusy(position) }
    private var viaBot: String?
    private var namesSender = false
    private var senderID = 0
    var onLinkShare: ((URL) -> Void)?
    var onLinkOpenInBackground: ((URL) -> Void)?
    var onLinkPreviewLoaded: ((Int) -> Void)?
    var onImageSizeResolved: ((Int) -> Void)?
    var onExpandMessage: ((Int) -> Void)?
    /// Invoked when the user taps the inline reply-preview inside a bubble.
    /// The parameter is `replyToId` — the target message to jump to and
    /// highlight. Wired up by `ChatCollectionViewController.scrollToMessage(_:)`.
    var onReplyPreviewTap: ((Int) -> Void)?
    private var displayURL: URL?
    private var isVideoMsg = false
    /// Pairx: a sent file bubble, whose download AttachmentStore follows (`setDownload`).
    private var isFileMsg = false
    /// The file this bubble opens, for the download's progress to find it.
    var fileURL: URL? { isFileMsg ? displayURL : nil }
    private var photoHidden = false
    /// Spoiler ranges revealed by the current user's tap. Local to the cell
    /// instance — reset on reuse; not persisted across scroll.
    private var revealedSpoilerRanges: [NSRange] = []
    private var currentMessageText: String = ""
    private var currentMessageEntities: [MessageTextEntity] = []
    private var reactionEmojis: [String] = []
    private var linkPreviewURL: URL?

    // Call bubble views
    private let callDirectionIcon = UIImageView()
    private let callTitleLabel = UILabel()
    private let callDurationLabel = UILabel()
    private let callBackButton = UIButton(type: .system)
    var onCallBack: (() -> Void)?

    // Pairx: the text the device heard in a voice message (ChatTranscript.swift); a round video has none.
    private let voiceTranscribeBtn = ChatTranscribeButton()
    private let voiceTranscriptView = ChatTranscriptView()
    private var transcriptTarget: (id: Int, url: URL)?

    // Voice playback state (UI-only, playback managed by AudioPlayerManager)
    private var voiceIsPlaying = false
    private var voiceAudioURL: URL?
    private var voicePlaybackId: String = ""
    private var voiceTotalDuration: Float = 0
    private var voiceMessageId: Int = 0
    private var voiceWaveformSamples: [UInt8] = []

    // Video circle state
    private var vcThumbnailTask: Task<Void, Never>?
    private var vcVideoURL: URL?
    private var vcPlayerView: VideoCircleLayerView?
    private var vcIsPlaying = false
    private var vcPlaybackId: String = ""
    private var vcMessageId: Int = 0
    /// Whose loop it is (VideoCirclePreviews): the same message may stand in the preview of its chat too.
    private let vcOwner = UUID()
    private var vcDuration: Float = 0
    private var vcPreviewView: VideoCircleLayerView?
    private let vcRing = VideoCircleRing()
    private let vcMuteBadge = UIImageView()

    // MARK: - Fonts (shared with measure())

    // Signal: dynamicTypeBody for text, dynamicTypeCaption1 for timestamp. They follow the text size setting while
    // the app runs (refreshFonts), and the sender, reply and forward lines scale with them instead of staying fixed
    // next to a larger body.
    private(set) static var textFont = UIFont.preferredFont(forTextStyle: .body)        // ~17pt
    /// The time and «изм.»: capped like the other secondary lines.
    private(set) static var metaFont = scaled(.systemFont(ofSize: 12), .caption1)    // ~12pt
    private(set) static var senderFont = scaled(.systemFont(ofSize: 13, weight: .semibold), .footnote)
    private(set) static var replyLabelFont = scaled(.systemFont(ofSize: 13), .footnote)
    private(set) static var replySenderFont = scaled(.systemFont(ofSize: 12, weight: .semibold), .caption1)
    private(set) static var forwardFont = scaled(.systemFont(ofSize: 12, weight: .medium), .caption1)
    /// Which set of fonts the labels of a cell wear: a cell configured after a change of the setting takes the new one.
    private(set) static var fontGeneration = 0
    private var appliedFontGeneration = 0
    /// `font` at the text size setting, capped at 1.6x; the poll, app and story cards make theirs with it too.
    static func scaled(_ font: UIFont, _ style: UIFont.TextStyle) -> UIFont {
        UIFontMetrics(forTextStyle: style).scaledFont(for: font, maximumPointSize: font.pointSize * 1.6)
    }
    /// `value` points grown as `font` grew from `size`: the box of a line in a card grows with its text and is the
    /// same at the default size.
    static func grown(_ value: CGFloat, _ font: UIFont, from size: CGFloat) -> CGFloat {
        (value * font.pointSize / size).rounded()
    }
    /// The text size setting changed: the fonts are made again; the chat measures and configures its cells anew.
    static func refreshFonts() {
        textFont = .preferredFont(forTextStyle: .body)
        metaFont = scaled(.systemFont(ofSize: 12), .caption1)
        senderFont = scaled(.systemFont(ofSize: 13, weight: .semibold), .footnote)
        replyLabelFont = scaled(.systemFont(ofSize: 13), .footnote)
        replySenderFont = scaled(.systemFont(ofSize: 12, weight: .semibold), .caption1)
        forwardFont = scaled(.systemFont(ofSize: 12, weight: .medium), .caption1)
        linkSiteFont = scaled(.systemFont(ofSize: 13, weight: .semibold), .footnote)
        linkTitleFont = scaled(.systemFont(ofSize: 14, weight: .semibold), .subheadline)
        linkDescFont = scaled(.systemFont(ofSize: 13), .footnote)
        fileNameFont = scaled(.systemFont(ofSize: 14, weight: .medium), .subheadline)
        fileSizeFont = scaled(.systemFont(ofSize: 12), .caption1)
        callTitleFont = scaled(.systemFont(ofSize: 15, weight: .medium), .subheadline)
        callDurFont = scaled(.systemFont(ofSize: 13), .footnote)
        fontGeneration += 1
    }
    private func applyDynamicFonts() {
        guard appliedFontGeneration != Self.fontGeneration else { return }
        appliedFontGeneration = Self.fontGeneration
        senderLabel.font = Self.senderFont
        replySenderLabel.font = Self.replySenderFont
        replyTextLabel.font = Self.replyLabelFont
        forwardHeaderLabel.font = Self.forwardFont
        forwardTextLabel.font = Self.textFont
        for label in [imageTimeLabel, editedLabel, timeLabel, vcTimeLabel] { label.font = Self.metaFont }
        linkPreviewSiteLabel.font = Self.linkSiteFont
        linkPreviewTitleLabel.font = Self.linkTitleFont
        linkPreviewDescLabel.font = Self.linkDescFont
        fileNameLabel.font = Self.fileNameFont
        fileSizeLabel.font = Self.fileSizeFont
        callTitleLabel.font = Self.callTitleFont
        callDurationLabel.font = Self.callDurFont
    }
    /// Digits of one width: the label is as wide as the length it shows at rest, and a running «0:02» is wider than
    /// «0:11» in the proportional font, so the time was cut to «0:…» while the message played.
    static let voiceDurFont = UIFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    static let vcDurFont = UIFont.systemFont(ofSize: 12, weight: .medium)
    private(set) static var linkSiteFont = scaled(.systemFont(ofSize: 13, weight: .semibold), .footnote)
    private(set) static var linkTitleFont = scaled(.systemFont(ofSize: 14, weight: .semibold), .subheadline)
    private(set) static var linkDescFont = scaled(.systemFont(ofSize: 13), .footnote)
    // Telegram dark-theme link color (sRGB 0x3E88F7).
    static let linkTextColor = UIColor.pairxAccent
    private(set) static var fileNameFont = scaled(.systemFont(ofSize: 14, weight: .medium), .subheadline)
    private(set) static var fileSizeFont = scaled(.systemFont(ofSize: 12), .caption1)
    private(set) static var callTitleFont = scaled(.systemFont(ofSize: 15, weight: .medium), .subheadline)
    private(set) static var callDurFont = scaled(.systemFont(ofSize: 13), .footnote)

    // MARK: - Layout Constants

    static let padH: CGFloat = 12
    static let padTop: CGFloat = 8
    static let padBot: CGFloat = 6
    static let vSpacing: CGFloat = 4
    static let cellMarginH: CGFloat = 10
    /// My bubble: the text colour filled (`pairxAccentFill`: near-black on the light theme, near-white on the dark one),
    /// with the page's colour on it (`ownInk`) — the monochrome language the design calls for over blue.
    static var ownBubbleColor: UIColor { .pairxAccentFill }
    /// The time, the ticks not yet read and the quoted words on my bubble.
    static let ownMetaColor = UIColor { UIColor.pairxOnAccentFill.resolvedColor(with: $0).withAlphaComponent(0.6) }
    /// Words, quote bar, ticks and icons on my bubble.
    static var ownInk: UIColor { .pairxOnAccentFill }
    /// Messages' bubble: round all over, a tail on the last of a run.
    static let bubbleRadius: CGFloat = 18
    /// How far the tail stands out of the bubble sideways and below it: Messages' tail hangs under the corner and does
    /// not stick out sideways (the first one, out to the side, was Telegram's).
    static let tailOut: CGFloat = 0
    static let tailDrop: CGFloat = 7.6 * tailScale
    /// Messages' tail measured on an iPhone screenshot (bubble radius ~22 pt there), scaled to our 18 pt bubble.
    static let tailScale: CGFloat = 0.85
    /// Between the end of the last line and the time standing on it.
    static let inlineMetaGap: CGFloat = 8
    static let imageHeight: CGFloat = 200
    /// Synchronous image size cache — persisted to disk, loaded on launch.
    /// Keys are relative attachment URLs (attachmentThumbUrl ?? attachmentUrl).
    static var imageSizeCache: [String: CGSize] = {
        // Load from disk on first access
        guard let data = try? Data(contentsOf: imageSizeCacheURL),
              let dict = try? JSONDecoder().decode([String: [CGFloat]].self, from: data) else { return [:] }
        var cache: [String: CGSize] = [:]
        for (k, v) in dict where v.count == 2 {
            cache[AttachmentCacheKey.dimensions(k)] = CGSize(width: v[0], height: v[1])
        }
        // Rewrite legacy keys once so account tags do not remain on disk.
        if dict.keys.contains(where: { AttachmentCacheKey.dimensions($0) != $0 }),
           let cleaned = try? JSONEncoder().encode(cache.mapValues { [$0.width, $0.height] }) {
            try? cleaned.write(to: imageSizeCacheURL, options: .atomic)
        }
        return cache
    }()

    private static let imageSizeCacheURL: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("imageSizeCache.json")
    }()

    private static var sizeCacheSaveTask: DispatchWorkItem?

    private static let maxSizeCacheEntries = 500
    /// The keys in the order they came: a dictionary's own order is arbitrary, so «the oldest» were any entries,
    /// including the photos just on screen.
    private static var sizeCacheOrder: [String] = []

    static func cacheImageSize(_ size: CGSize, forKey key: String) {
        guard size.width > 0, size.height > 0 else { return }
        let dimensionsKey = AttachmentCacheKey.dimensions(key)
        if imageSizeCache[dimensionsKey] == size { return }
        if sizeCacheOrder.isEmpty { sizeCacheOrder = Array(imageSizeCache.keys) }
        if imageSizeCache[dimensionsKey] == nil { sizeCacheOrder.append(dimensionsKey) }
        imageSizeCache[dimensionsKey] = size
        // Evict the oldest entries over the limit.
        if imageSizeCache.count > maxSizeCacheEntries {
            let excess = imageSizeCache.count - maxSizeCacheEntries
            sizeCacheOrder.prefix(excess).forEach { imageSizeCache.removeValue(forKey: $0) }
            sizeCacheOrder.removeFirst(min(excess, sizeCacheOrder.count))
        }
        // Debounced save to disk (avoid writing on every image load)
        sizeCacheSaveTask?.cancel()
        let dict = imageSizeCache.mapValues { [$0.width, $0.height] }
        let task = DispatchWorkItem {
            if let data = try? JSONEncoder().encode(dict) {
                try? data.write(to: imageSizeCacheURL, options: .atomic)
            }
        }
        sizeCacheSaveTask = task
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1, execute: task)
    }
    /// Sign-out: the sizes of the account's photos leave the device with its other chat data.
    static func eraseImageSizes() {
        sizeCacheSaveTask?.cancel(); sizeCacheSaveTask = nil
        imageSizeCache.removeAll(); sizeCacheOrder.removeAll()
        try? FileManager.default.removeItem(at: imageSizeCacheURL)
    }
    static let metaHeight: CGFloat = 16
    static let voiceBtnSize: CGFloat = 36
    /// Pairx: the lines a quote in a reply shows at most.
    static let quoteLines = 4
    static let voiceWaveW: CGFloat = 140
    static let voiceWaveH: CGFloat = 28
    static let videoCircleSize: CGFloat = 200
    /// Pairx: the round video playing with sound is shown large.
    static var expandedVideoCircleId: Int?
    static func videoCircleSide(expanded: Bool, cellWidth: CGFloat) -> CGFloat { expanded ? max(videoCircleSize, min(404, cellWidth - 20)) : videoCircleSize }
    static let linkPreviewImageSize: CGFloat = 48
    static let linkPreviewBarW: CGFloat = 3
    static let fileIconSize: CGFloat = 36
    static let maxCollapsedTextLines: Int = 12
    static let moreButtonHeight: CGFloat = 24
    static let gradientHeight: CGFloat = 32

    /// Message IDs that the user expanded (managed by controller)
    static var expandedMessageIds: Set<Int> = []

    // Big emoji fonts (53pt base, scaled down for 2-3)
    static func bigEmojiFont(for count: Int) -> UIFont {
        switch count {
        case 1: return .systemFont(ofSize: 48)
        case 2: return .systemFont(ofSize: 38)
        default: return .systemFont(ofSize: 32)
        }
    }

    /// Returns emoji count if text is emoji-only (1-3 emoji), nil otherwise
    static func emojiOnlyCount(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var count = 0
        for char in trimmed {
            let scalars = char.unicodeScalars
            let hasEmoji = scalars.contains { $0.properties.isEmojiPresentation } ||
                           (scalars.count > 1 && scalars.first?.properties.isEmoji == true)
            guard hasEmoji else { return nil }
            count += 1
        }
        return (count >= 1 && count <= 3) ? count : nil
    }


    // Shared URL detector — links in attributedText are required for
    // LinkOnlyTextView.hitTest to recognize taps (dataDetectorTypes alone
    // doesn't populate attributedText attributes).
    private static let urlDetector: NSDataDetector? = {
        try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    }()

    /// Pairx: the texts as last built: looking for links in one took the main thread on every setting up of its row.
    private static let bodies: NSCache<TextCacheKey, NSAttributedString> = {
        let cache = NSCache<TextCacheKey, NSAttributedString>()
        cache.countLimit = 500
        return cache
    }()
    /// Sign-out: the words of the account's messages leave the memory with its other chat data.
    static func eraseBodies() { bodies.removeAllObjects() }
    private static let lightTraits = UITraitCollection(userInterfaceStyle: .light), darkTraits = UITraitCollection(userInterfaceStyle: .dark)

    static func attributedBody(
        _ text: String,
        entities: [MessageTextEntity] = [],
        font: UIFont,
        color: UIColor,
        linkColor: UIColor,
        underlineLinks: Bool,
        revealedSpoilerRanges: [NSRange] = []
    ) -> NSAttributedString {
        func build() -> NSAttributedString {
            makeBody(text, entities: entities, font: font, color: color, linkColor: linkColor, underlineLinks: underlineLinks, revealedSpoilerRanges: revealedSpoilerRanges)
        }
        guard revealedSpoilerRanges.isEmpty else { return build() }
        // The palette's colours are made anew at each use and are equal only by what they come to in each theme. The renderer
        // underlines links whose colour is the very one of the words (`isEqual`): that is a part of its own.
        let key = TextCacheKey(text, [entities, font, underlineLinks, linkColor.isEqual(color),
                                      color.resolvedColor(with: lightTraits), color.resolvedColor(with: darkTraits),
                                      linkColor.resolvedColor(with: lightTraits), linkColor.resolvedColor(with: darkTraits)])
        if let known = bodies.object(forKey: key) { return known }
        // A copy no one can change: the same one goes to every row.
        let body = NSAttributedString(attributedString: build())
        bodies.setObject(body, forKey: key)
        return body
    }

    private static func makeBody(
        _ text: String,
        entities: [MessageTextEntity],
        font: UIFont,
        color: UIColor,
        linkColor: UIColor,
        underlineLinks: Bool,
        revealedSpoilerRanges: [NSRange]
    ) -> NSAttributedString {
        // If the message carries server-provided entities, defer entirely to the
        // shared renderer — it handles bold/italic/strike/code/link/spoiler/etc.
        if !entities.isEmpty {
            let rendered = NSMutableAttributedString(attributedString: MessageTextRenderer.render(
                text: text,
                entities: entities,
                baseFont: font,
                boldFont: Self.boldFont(matching: font),
                italicFont: Self.italicFont(matching: font),
                boldItalicFont: Self.boldItalicFont(matching: font),
                monospaceFont: Self.monospaceFont(matching: font),
                baseColor: color,
                linkColor: linkColor,
                revealedSpoilerRanges: revealedSpoilerRanges
            ))
            // Pairx: links in the text are found here, as in a plain message; words with an address of their own,
            // a mention, code and a spoiler keep what they are.
            guard let detector = urlDetector else { return rendered }
            let taken = entities.filter {
                switch $0.kind { case .textUrl, .mention, .code, .pre, .spoiler: return true; default: return false }
            }.map(\.range)
            detector.enumerateMatches(in: text, options: [], range: NSRange(location: 0, length: (text as NSString).length)) { match, _, _ in
                guard let match, let url = match.url, !taken.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { return }
                rendered.addAttribute(.link, value: url, range: match.range)
                rendered.addAttribute(.foregroundColor, value: linkColor, range: match.range)
                if underlineLinks { rendered.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: match.range) }
            }
            return rendered
        }
        // No entities — just plain text with auto-detected URLs.
        let attr = NSMutableAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color
        ])
        guard let detector = urlDetector, !text.isEmpty else { return attr }
        let range = NSRange(location: 0, length: (text as NSString).length)
        detector.enumerateMatches(in: text, options: [], range: range) { match, _, _ in
            guard let match = match, let url = match.url else { return }
            attr.addAttribute(.link, value: url, range: match.range)
            attr.addAttribute(.foregroundColor, value: linkColor, range: match.range)
            if underlineLinks {
                attr.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: match.range)
            }
        }
        return attr
    }

    /// Called when the user taps a spoiler. Adds the range to the revealed set
    /// and re-renders the text in place (fade-in) without disturbing other cells.
    private func revealSpoiler(range: NSRange, font: UIFont, color: UIColor, linkColor: UIColor) {
        guard !revealedSpoilerRanges.contains(where: { NSEqualRanges($0, range) }) else { return }
        revealedSpoilerRanges.append(range)
        let rebuilt = Self.attributedBody(
            currentMessageText,
            entities: currentMessageEntities,
            font: font,
            color: color,
            linkColor: linkColor,
            underlineLinks: false,
            revealedSpoilerRanges: revealedSpoilerRanges
        )
        UIView.transition(with: textLabel, duration: 0.25, options: .transitionCrossDissolve) {
            self.textLabel.attributedText = rebuilt
        }
    }

    /// Single-line preview renderer (reply/forward labels). Drops block
    /// decorations (pre/quote paragraphs) since labels have no layout manager;
    /// keeps bold/italic/strike/code-font/link-color inline attrs.
    static func previewAttributed(text: String, entities: [MessageTextEntity], font: UIFont, color: UIColor, linkColor: UIColor) -> NSAttributedString {
        if let marked = PreviewMark.attributed(text, font: font, color: color) { return marked }
        let rendered = MessageTextRenderer.render(
            text: text,
            entities: entities,
            baseFont: font,
            boldFont: boldFont(matching: font),
            italicFont: italicFont(matching: font),
            boldItalicFont: boldItalicFont(matching: font),
            monospaceFont: monospaceFont(matching: font),
            baseColor: color,
            linkColor: linkColor
        )
        // Strip paragraph styles (UILabel shows a single line; indents/bars
        // from the block styles would look wrong).
        let mutable = NSMutableAttributedString(attributedString: rendered)
        mutable.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: mutable.length))
        // Pairx: a label has no layout manager to draw a spoiler; its dust comes as the background of the hidden words.
        mutable.enumerateAttribute(MessageTextAttributes.spoiler, in: NSRange(location: 0, length: mutable.length)) { value, range, _ in
            if value != nil { mutable.addAttribute(.backgroundColor, value: SpoilerDust.color(for: color), range: range) }
        }
        return mutable
    }

    static func boldFont(matching base: UIFont) -> UIFont {
        UIFont.systemFont(ofSize: base.pointSize, weight: .semibold)
    }
    static func italicFont(matching base: UIFont) -> UIFont {
        if let desc = base.fontDescriptor.withSymbolicTraits(.traitItalic) {
            return UIFont(descriptor: desc, size: base.pointSize)
        }
        return base
    }
    static func boldItalicFont(matching base: UIFont) -> UIFont {
        let bold = boldFont(matching: base)
        if let desc = bold.fontDescriptor.withSymbolicTraits(.traitItalic) {
            return UIFont(descriptor: desc, size: base.pointSize)
        }
        return bold
    }
    static func monospaceFont(matching base: UIFont) -> UIFont {
        UIFont.monospacedSystemFont(ofSize: base.pointSize, weight: .regular)
    }

    // MARK: - Init

    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: - Setup (no constraints, just add subviews + configure appearance)

    private func setupViews() {
        contentView.backgroundColor = .clear
        backgroundColor = .clear

        bubbleView.clipsToBounds = true
        bubbleShape.isUserInteractionEnabled = false
        bubbleView.addSubview(bubbleShape)
        contentView.addSubview(bubbleView)
        senderAvatar.avatarSize = 32
        senderAvatar.isHidden = true
        senderAvatar.isAccessibilityElement = false
        contentView.addSubview(senderAvatar)
        senderAvatar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(senderTapped)))
        senderLabel.isUserInteractionEnabled = true
        senderLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(senderTapped)))

        // Sender
        senderLabel.font = Self.senderFont
        senderLabel.numberOfLines = 1
        senderLabel.isHidden = true
        bubbleView.addSubview(senderLabel)

        // Reply
        replyBar.layer.cornerRadius = 1.5
        replyView.addSubview(replyBar)
        replySenderLabel.font = Self.replySenderFont
        replySenderLabel.numberOfLines = 1
        replyView.addSubview(replySenderLabel)
        replyTextLabel.font = Self.replyLabelFont
        replyTextLabel.numberOfLines = 1
        replyView.addSubview(replyTextLabel)
        replyQuoteIcon.contentMode = .center
        replyQuoteIcon.isHidden = true
        replyView.addSubview(replyQuoteIcon)
        replyView.isHidden = true
        replyView.isUserInteractionEnabled = true
        let replyTap = UITapGestureRecognizer(target: self, action: #selector(handleReplyPreviewTap))
        replyView.addGestureRecognizer(replyTap)
        bubbleView.addSubview(replyView)

        // Forward
        forwardIcon.image = UIImage(systemName: "arrowshape.turn.up.right.fill")
        forwardIcon.contentMode = .scaleAspectFit
        forwardView.addSubview(forwardIcon)
        forwardHeaderLabel.font = Self.forwardFont
        forwardHeaderLabel.numberOfLines = 1
        forwardView.addSubview(forwardHeaderLabel)
        forwardTextLabel.font = Self.textFont
        forwardTextLabel.numberOfLines = 0
        forwardTextLabel.lineBreakMode = .byWordWrapping
        forwardTextLabel.isHidden = true
        forwardView.addSubview(forwardTextLabel)
        forwardView.isHidden = true
        bubbleView.addSubview(forwardView)

        // Image
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 0  // bubble mask handles corners
        imageView.isUserInteractionEnabled = true
        let imgTap = UITapGestureRecognizer(target: self, action: #selector(imageTapped))
        imageView.addGestureRecognizer(imgTap)
        imageWrapper.addSubview(imageView)
        albumView.isHidden = true
        albumView.onTap = { [weak self] tile in
            guard let self, let string = tile.url, let url = URL(string: string, relativeTo: PairxChatMedia.baseURL) else { return }
            if self.loadWaitingPhotos() { return }
            if tile.video { self.onVideoTap?(url) } else { self.onImageTap?(url) }
        }
        imageWrapper.addSubview(albumView)

        let playConfig = UIImage.SymbolConfiguration(pointSize: 44)
        videoPlayIcon.image = UIImage(systemName: "play.circle.fill", withConfiguration: playConfig)
        videoPlayIcon.tintColor = UIColor.white.withAlphaComponent(0.9)
        videoPlayIcon.contentMode = .scaleAspectFit
        videoPlayIcon.isHidden = true
        imageWrapper.addSubview(videoPlayIcon)

        imagePlaceholder.hidesWhenStopped = true
        imageWrapper.addSubview(imagePlaceholder)
        imageRetryIcon.image = UIImage(systemName: "arrow.clockwise.circle.fill", withConfiguration: playConfig)
        imageRetryIcon.contentMode = .scaleAspectFit
        imageRetryIcon.isHidden = true
        imageWrapper.addSubview(imageRetryIcon)

        // Image overlay meta pill
        // Dark enough for the time to read over a bright photo.
        imageMetaPill.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        imageMetaPill.isHidden = true
        imageWrapper.addSubview(imageMetaPill)

        imageTimeLabel.font = Self.metaFont
        imageTimeLabel.textColor = .white
        imageMetaPill.addSubview(imageTimeLabel)

        imageReadCheck.contentMode = .scaleAspectFit
        imageReadCheck.isHidden = true
        imageMetaPill.addSubview(imageReadCheck)

        imageWrapper.isHidden = true
        bubbleView.addSubview(imageWrapper)

        // Link preview (accent bar + site + title + optional image)
        linkPreviewContainer.isHidden = true
        linkPreviewContainer.clipsToBounds = true
        linkPreviewContainer.isUserInteractionEnabled = true
        let lpTap = UITapGestureRecognizer(target: self, action: #selector(linkPreviewTapped))
        linkPreviewContainer.addGestureRecognizer(lpTap)
        bubbleView.addSubview(linkPreviewContainer)

        linkPreviewBar.layer.cornerRadius = Self.linkPreviewBarW / 2
        linkPreviewContainer.addSubview(linkPreviewBar)

        linkPreviewSiteLabel.font = Self.linkSiteFont
        linkPreviewSiteLabel.numberOfLines = 1
        linkPreviewContainer.addSubview(linkPreviewSiteLabel)

        linkPreviewTitleLabel.font = Self.linkTitleFont
        linkPreviewTitleLabel.numberOfLines = 2
        linkPreviewTitleLabel.lineBreakMode = .byTruncatingTail
        linkPreviewContainer.addSubview(linkPreviewTitleLabel)

        linkPreviewDescLabel.font = Self.linkDescFont
        linkPreviewDescLabel.numberOfLines = 3
        linkPreviewDescLabel.lineBreakMode = .byTruncatingTail
        linkPreviewDescLabel.isHidden = true
        linkPreviewContainer.addSubview(linkPreviewDescLabel)

        linkPreviewImage.contentMode = .scaleAspectFill
        linkPreviewImage.clipsToBounds = true
        linkPreviewImage.layer.cornerRadius = 4
        linkPreviewImage.isHidden = true
        linkPreviewContainer.addSubview(linkPreviewImage)

        // File attachment
        let fileIconConf = UIImage.SymbolConfiguration(pointSize: 22, weight: .medium)
        fileIconView.image = UIImage(systemName: "doc.fill", withConfiguration: fileIconConf)
        fileIconView.contentMode = .scaleAspectFit
        fileIconView.isUserInteractionEnabled = true
        let fileTap = UITapGestureRecognizer(target: self, action: #selector(fileTapped))
        fileIconView.addGestureRecognizer(fileTap)
        fileIconView.isHidden = true
        bubbleView.addSubview(fileIconView)

        fileNameLabel.font = Self.fileNameFont
        fileNameLabel.numberOfLines = 2
        fileNameLabel.lineBreakMode = .byTruncatingMiddle
        fileNameLabel.isHidden = true
        fileNameLabel.isUserInteractionEnabled = true
        fileNameLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(fileTapped)))
        bubbleView.addSubview(fileNameLabel)

        fileSizeLabel.font = Self.fileSizeFont
        fileSizeLabel.numberOfLines = 1
        fileSizeLabel.isHidden = true
        fileSizeLabel.isUserInteractionEnabled = true
        fileSizeLabel.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(fileTapped)))
        bubbleView.addSubview(fileSizeLabel)

        // Text (UITextView for clickable links)
        textLabel.font = Self.textFont
        textLabel.isScrollEnabled = false
        textLabel.isEditable = false
        textLabel.isSelectable = true
        textLabel.textContainerInset = .zero
        textLabel.textContainer.lineFragmentPadding = 0
        textLabel.textContainer.lineBreakMode = .byWordWrapping
        textLabel.textContainer.maximumNumberOfLines = 0
        textLabel.backgroundColor = .clear
        textLabel.isHidden = true
        textLabel.delegate = self
        bubbleView.addSubview(textLabel)

        // Text gradient + "More" button for collapsed long messages
        textGradientView.isHidden = true
        textGradientView.isUserInteractionEnabled = false
        textGradientLayer.locations = [0, 1]
        textGradientView.layer.addSublayer(textGradientLayer)
        bubbleView.addSubview(textGradientView)

        moreButton.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
        moreButton.isHidden = true
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        bubbleView.addSubview(moreButton)

        // Meta items
        pinIcon.image = UIImage(systemName: "pin.fill")
        pinIcon.tintColor = .orange
        pinIcon.contentMode = .scaleAspectFit
        pinIcon.isHidden = true
        bubbleView.addSubview(pinIcon)

        editedLabel.font = Self.metaFont
        editedLabel.text = L10n.chat.editedShort
        editedLabel.isHidden = true
        bubbleView.addSubview(editedLabel)

        timeLabel.font = Self.metaFont
        bubbleView.addSubview(timeLabel)

        readCheck.contentMode = .scaleAspectFit
        readCheck.isHidden = true
        bubbleView.addSubview(readCheck)

        sendingIndicator.color = UIColor.white.withAlphaComponent(0.7)
        sendingIndicator.hidesWhenStopped = true
        // UIActivityIndicatorView.medium is ~20pt; scale to match the
        // 12-14pt read-check glyph beside it.
        sendingIndicator.transform = CGAffineTransform(scaleX: 0.65, y: 0.65)
        bubbleView.addSubview(sendingIndicator)

        unsentBadge.image = UIImage(systemName: "exclamationmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
            .applying(UIImage.SymbolConfiguration(paletteColors: [.white, .systemRed])))
        unsentBadge.contentMode = .center
        unsentBadge.isHidden = true
        unsentBadge.isAccessibilityElement = true
        unsentBadge.accessibilityLabel = Strings.Bubble.unsentLabel
        contentView.addSubview(unsentBadge)

        // Voice message views
        voicePlayBtn.setImage(UIImage(systemName: "play.fill"), for: .normal)
        voicePlayBtn.addTarget(self, action: #selector(voicePlayTapped), for: .touchUpInside)
        voicePlayBtn.isHidden = true
        bubbleView.addSubview(voicePlayBtn)

        voiceWaveform.isHidden = true
        bubbleView.addSubview(voiceWaveform)

        voiceDurationLabel.font = Self.voiceDurFont
        voiceDurationLabel.isHidden = true
        bubbleView.addSubview(voiceDurationLabel)
        voiceListenedDot.layer.cornerRadius = 3
        voiceListenedDot.isHidden = true
        bubbleView.addSubview(voiceListenedDot)

        voiceTranscribeBtn.addTarget(self, action: #selector(transcribeTapped), for: .touchUpInside)
        voiceTranscribeBtn.isHidden = true
        bubbleView.addSubview(voiceTranscribeBtn)
        voiceTranscriptView.isHidden = true
        bubbleView.addSubview(voiceTranscriptView)

        // Call bubble views
        callDirectionIcon.contentMode = .scaleAspectFit
        callDirectionIcon.isHidden = true
        bubbleView.addSubview(callDirectionIcon)

        callTitleLabel.font = Self.callTitleFont
        callTitleLabel.numberOfLines = 2
        callTitleLabel.isHidden = true
        bubbleView.addSubview(callTitleLabel)

        callDurationLabel.font = Self.callDurFont
        callDurationLabel.numberOfLines = 1
        callDurationLabel.isHidden = true
        bubbleView.addSubview(callDurationLabel)

        let cbConf = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        callBackButton.setImage(UIImage(systemName: "phone.fill", withConfiguration: cbConf), for: .normal)
        callBackButton.isHidden = true
        callBackButton.addTarget(self, action: #selector(callBackTapped), for: .touchUpInside)
        bubbleView.addSubview(callBackButton)

        // Video circle views
        videoCircleContainer.isHidden = true
        videoCircleContainer.clipsToBounds = true
        contentView.addSubview(videoCircleContainer)

        videoCircleThumbnail.contentMode = .scaleAspectFill
        videoCircleThumbnail.clipsToBounds = true
        videoCircleContainer.addSubview(videoCircleThumbnail)

        let vcPlayConf = UIImage.SymbolConfiguration(pointSize: 32)
        videoCirclePlayIcon.image = UIImage(systemName: "play.fill", withConfiguration: vcPlayConf)
        videoCirclePlayIcon.tintColor = .white
        videoCirclePlayIcon.contentMode = .scaleAspectFit
        videoCircleContainer.addSubview(videoCirclePlayIcon)

        videoCircleDurBadge.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        videoCircleDurBadge.layer.cornerRadius = 10
        videoCircleDurBadge.clipsToBounds = true
        videoCircleContainer.addSubview(videoCircleDurBadge)

        videoCircleDurLabel.font = Self.vcDurFont
        videoCircleDurLabel.textColor = .white
        videoCircleDurLabel.textAlignment = .center
        videoCircleDurBadge.addSubview(videoCircleDurLabel)
        vcListenedDot.layer.cornerRadius = 3
        vcListenedDot.backgroundColor = .white
        vcListenedDot.isHidden = true
        videoCircleDurBadge.addSubview(vcListenedDot)

        videoCircleBorder.fillColor = UIColor.clear.cgColor
        videoCircleBorder.lineWidth = 2
        videoCircleContainer.layer.addSublayer(videoCircleBorder)
        vcRing.isHidden = true
        videoCircleContainer.layer.addSublayer(vcRing)
        vcMuteBadge.image = UIImage(systemName: "speaker.slash.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
        vcMuteBadge.tintColor = .white
        vcMuteBadge.contentMode = .center
        vcMuteBadge.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        vcMuteBadge.layer.cornerRadius = 10
        vcMuteBadge.clipsToBounds = true
        vcMuteBadge.isHidden = true
        videoCircleContainer.addSubview(vcMuteBadge)

        let vcTap = UITapGestureRecognizer(target: self, action: #selector(videoCircleTapped))
        videoCircleContainer.addGestureRecognizer(vcTap)
        videoCircleContainer.isUserInteractionEnabled = true

        vcTimeLabel.font = Self.metaFont
        vcTimeLabel.isHidden = true
        contentView.addSubview(vcTimeLabel)

        vcReadCheck.contentMode = .scaleAspectFit
        vcReadCheck.isHidden = true
        contentView.addSubview(vcReadCheck)

        // Signal-style selection circle (28pt, thick border, on contentView)
        selectionCircle.frame = CGRect(x: 10, y: 0, width: 28, height: 28)
        selectionCircle.layer.cornerRadius = 14
        selectionCircle.layer.borderWidth = 2
        selectionCircle.layer.borderColor = UIColor.white.cgColor
        selectionCircle.backgroundColor = .clear
        selectionCircle.isHidden = true
        contentView.addSubview(selectionCircle)

        let checkConfig = UIImage.SymbolConfiguration(pointSize: 13, weight: .bold)
        selectionCheckmark.image = UIImage(systemName: "checkmark", withConfiguration: checkConfig)
        selectionCheckmark.tintColor = .pairxOnAccentFill
        selectionCheckmark.contentMode = .scaleAspectFit
        selectionCheckmark.frame = CGRect(x: 6, y: 6, width: 16, height: 16)
        selectionCheckmark.isHidden = true
        selectionCircle.addSubview(selectionCheckmark)

        uploadRing.isHidden = true
        bubbleView.addSubview(uploadRing)
        transferPill.textColor = .white
        transferPill.textAlignment = .center
        transferPill.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        transferPill.clipsToBounds = true
        transferPill.isHidden = true
        // Spoken as the bubble's own value.
        transferPill.isAccessibilityElement = false
        bubbleView.addSubview(transferPill)
        loadPill.addAction(UIAction { [weak self] _ in self?.loadPillTapped() }, for: .touchUpInside)
        loadPill.onResize = { [weak self] in self?.setNeedsLayout() }
        bubbleView.addSubview(loadPill)
    }

    // MARK: - Prepare for Reuse

    override func prepareForReuse() {
        super.prepareForReuse()
        // A send's pop may have been cut short; the cell's next message is seen whole.
        contentView.alpha = 1
        imageLoadTask?.cancel()
        imageLoadTask = nil
        rest()
        fileAhead = nil
        loadPill.show(nil)
        loadingByTap = false
        awaitedURL = nil
        sharpURL = nil
        imageView.image = nil
        imageView.isHidden = false
        albumView.reset()
        albumView.isHidden = true
        imagePlaceholder.stopAnimating()
        if failedImageURL != nil { accessibilityHint = nil }
        imageRetryIcon.isHidden = true; failedImageURL = nil
        videoPlayIcon.isHidden = true
        senderLabel.isHidden = true
        replyView.isHidden = true
        forwardView.isHidden = true
        forwardTextLabel.isHidden = true
        imageWrapper.isHidden = true
        imageMetaPill.isHidden = true
        imageReadCheck.isHidden = true
        textLabel.isHidden = true
        textLabel.attributedText = nil
        textLabel.text = nil
        textLabel.font = Self.textFont
        revealedSpoilerRanges.removeAll()
        currentMessageText = ""
        currentMessageEntities = []
        editedLabel.isHidden = true
        pinIcon.isHidden = true
        readCheck.isHidden = true
        sendingIndicator.stopAnimating()
        sendingIndicator.isHidden = true
        unsentBadge.isHidden = true
        reactionViews.forEach { $0.removeFromSuperview() }
        reactionViews.removeAll()
        onImageTap = nil
        onVideoTap = nil
        onFileTap = nil
        onReactionTap = nil
        onLinkPreviewLoaded = nil
        onImageSizeResolved = nil
        linkPreviewTask?.cancel()
        linkPreviewTask = nil
        linkPreviewContainer.isHidden = true
        linkPreviewImage.isHidden = true
        linkPreviewImage.image = nil
        linkPreviewImageKey = nil
        linkPreviewSiteLabel.isHidden = false
        linkPreviewDescLabel.isHidden = true
        linkPreviewDescLabel.text = nil
        linkPreviewURL = nil
        onExpandMessage = nil
        onReplyPreviewTap = nil
        onReplyElsewhereTap = nil
        clearHighlight()
        replyTargetMessageId = nil
        replyTargetChatId = nil
        replyQuoteIcon.isHidden = true
        textGradientView.isHidden = true
        moreButton.isHidden = true
        contentView.backgroundColor = .clear
        measurement = nil

        // File cleanup
        isFileMsg = false
        fileIconView.isHidden = true
        fileNameLabel.isHidden = true
        fileSizeLabel.isHidden = true

        // Call cleanup
        callDirectionIcon.isHidden = true
        callTitleLabel.isHidden = true
        callDurationLabel.isHidden = true
        callBackButton.isHidden = true
        onCallBack = nil

        // Voice cleanup (UI only — don't stop global playback)
        voiceIsPlaying = false
        voicePlayBtn.setImage(UIImage(systemName: "play.fill"), for: .normal)
        voicePlayBtn.isHidden = true
        voiceWaveform.isHidden = true
        voiceWaveform.progress = 0
        voiceDurationLabel.isHidden = true
        voiceListenedDot.isHidden = true
        vcListenedDot.isHidden = true
        voiceTranscribeBtn.isHidden = true
        voiceTranscriptView.isHidden = true
        transcriptTarget = nil
        voiceAudioURL = nil
        voiceTotalDuration = 0
        voiceMessageId = 0
        voiceWaveformSamples = []

        // Video circle cleanup (UI only)
        detachVideoCircleLayer()
        releaseVideoCirclePreview()
        vcRing.isHidden = true
        vcMuteBadge.isHidden = true
        videoCirclePlayIcon.isHidden = false
        vcThumbnailTask?.cancel()
        vcThumbnailTask = nil
        videoCircleContainer.isHidden = true
        videoCircleThumbnail.image = nil
        vcTimeLabel.isHidden = true
        vcReadCheck.isHidden = true
        vcVideoURL = nil

        // Show bubble (video circle hides it)
        bubbleView.isHidden = false

        // Reset selection state (layout-based, no transforms to reset)
        isInSelectionMode = false
        isSelectedForMulti = false
        selectionCircle.isHidden = true
        selectionCheckmark.isHidden = true
        selectionCircle.backgroundColor = .clear
        updateSubviewInteractivity(enabled: true)
    }

    // MARK: - Selection Mode

    func setSelectionMode(active: Bool, selected: Bool, animated: Bool) {
        let modeChanged = isInSelectionMode != active
        let selChanged = isSelectedForMulti != selected
        guard modeChanged || selChanged else { return }
        isInSelectionMode = active
        isSelectedForMulti = selected

        updateSubviewInteractivity(enabled: !active)

        // Signal layout-based approach: no transforms, circle shown/hidden,
        // bubble position handled by measure() with isSelectionActive
        selectionCircle.isHidden = !active
        if active {
            positionSelectionCircle()
        }
        updateSelectionAppearance()
    }

    /// Selection has just been switched on or off and the cell is already laid out for it: what moved sideways (an
    /// incoming bubble makes room for the circle, `shift` is where it stood before less where it stands) glides
    /// there with the list's motion, and a circle that came slides in from the edge as it appears, instead of the
    /// whole row snapping.
    func slideForSelection(shift: CGFloat, entering: Bool) {
        if abs(shift) > 0.5 { ChatListMotion.glide(contentView, from: CGPoint(x: shift, y: 0)) }
        if !entering {
            // The circle that was there leaves the way it came: out to the edge while it fades. It stands off the
            // edge already and is shown from where it stood, riding with the row when the row moves.
            guard !isInSelectionMode else { return }
            positionSelectionCircle()
            selectionCircle.frame.origin.x -= Self.selectionOffset
            selectionCircle.isHidden = false
            selectionCircle.alpha = 1
            let own = Self.selectionOffset - shift
            if abs(own) > 0.5 { ChatListMotion.glide(selectionCircle, from: CGPoint(x: own, y: 0)) }
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseIn]) { self.selectionCircle.alpha = 0 } completion: { [weak self] _ in
                guard let self else { return }
                self.selectionCircle.alpha = 1
                if !self.isInSelectionMode { self.selectionCircle.isHidden = true }
            }
            return
        }
        guard !selectionCircle.isHidden else { return }
        // Riding with its row when the row moves; on its own beside a bubble that stays (mine).
        if abs(shift) <= 0.5 { ChatListMotion.glide(selectionCircle, from: CGPoint(x: -Self.selectionOffset, y: 0)) }
        ChatListMotion.appear(selectionCircle)
    }

    /// Signal: circle at leading edge, vertically centered on bubble
    private func positionSelectionCircle() {
        guard let anchor = selectionAnchor else {
            let cy = max(0, contentView.bounds.height / 2 - 14)
            selectionCircle.frame = CGRect(x: 10, y: cy, width: 28, height: 28)
            return
        }
        selectionCircle.frame = CGRect(x: 10, y: anchor.midY - 14, width: 28, height: 28)
    }

    /// Disable/enable interactive subviews so selection tap works everywhere
    private func updateSubviewInteractivity(enabled: Bool) {
        textLabel.isUserInteractionEnabled = enabled
        imageView.isUserInteractionEnabled = enabled
        linkPreviewContainer.isUserInteractionEnabled = enabled
        videoCircleContainer.isUserInteractionEnabled = enabled
        voicePlayBtn.isUserInteractionEnabled = enabled
        voiceTranscribeBtn.isUserInteractionEnabled = enabled
        moreButton.isUserInteractionEnabled = enabled
        loadPill.isUserInteractionEnabled = enabled
    }

    private func updateSelectionAppearance() {
        // Pairx: the accent when selected, a ring in the muted ink of either theme when not (ChatSelectionMark).
        let accent = UIColor.pairxAccent.resolvedColor(with: traitCollection)
        if isSelectedForMulti {
            selectionCircle.backgroundColor = accent
            selectionCircle.layer.borderColor = accent.cgColor
            selectionCheckmark.isHidden = false
        } else {
            selectionCircle.backgroundColor = .clear
            selectionCircle.layer.borderColor = UIColor.pairxMuted.resolvedColor(with: traitCollection).cgColor
            selectionCheckmark.isHidden = true
        }
    }

    // MARK: - Configure (set data + store measurement)

    func configure(
        message: any ChatMessageProtocol,
        isMine: Bool,
        grouping: MessageGrouping,
        isGroup: Bool,
        theme: AppTheme,
        replyInfo: ChatReplyInfo?,
        onImageTap: ((URL) -> Void)?,
        onVideoTap: ((URL) -> Void)?,
        onFileTap: ((URL, String?) -> Void)?
    ) {
        applyDynamicFonts()
        // Pairx: my ticks write themselves and a reaction I put bursts when they change (ChatMotion.swift): what the
        // cell showed before is kept to compare with, the old ticks to fade from.
        let oldTicks = [readCheck, imageReadCheck, vcReadCheck].map(\.image)
        let previous = (ticks: shownTicks, reactions: shownReactions)
        defer { playChanges(of: message, isMine: isMine, previous: previous, oldTicks: oldTicks, oldChips: removedChips) }
        self.messageId = message.id
        self.isMineMsg = isMine
        unsentBadge.isHidden = true
        voicePlayBtn.isUserInteractionEnabled = message.id >= 0 // Pairx: a queued voice message is not on the server yet.
        self.onImageTap = onImageTap
        self.onVideoTap = onVideoTap
        self.onFileTap = onFileTap

        // Clear old reactions (reconfigure doesn't call prepareForReuse); the old chips stay at hand for a moment, so one
        // whose reaction is gone can shrink away (playChanges).
        removedChips = reactionViews.compactMap { $0 as? ChatReactionChip }
        reactionViews.forEach { $0.removeFromSuperview() }
        reactionViews.removeAll()
        reactionEmojis.removeAll()

        // Pairx: the author's avatar stands by the last message of their run.
        senderID = message.senderId
        let showsAvatar = isGroup && !isMine && grouping.isLastInGroup
        senderAvatar.isHidden = !showsAvatar
        if showsAvatar { senderAvatar.configure(url: message.chatSenderAvatarUrl, name: message.chatSenderName, colorSeed: message.senderId) }

        let isVoice = message.attachmentType == .voice
        let isVideoCircle = message.attachmentType == .videoCircle
        let isVideoType = message.attachmentType == .video
        let isFile = message.attachmentType == .file
        let hasAttachment = message.attachmentUrl != nil && !isVoice && !isVideoCircle && !isFile
        self.isVideoMsg = isVideoType
        self.isFileMsg = isFile && message.id >= 0
        // Pairx: a queued photo, file or voice message in flight shows its upload (`setUploadProgress`); a failed one does not.
        // Just confirmed by the server: its ring closes into a tick once.
        finishingUpload = message.id >= 0 && Self.confirmed.contains(message.id)
        uploadAnchor = (message.id >= 0 && !finishingUpload) || message.isUnsent ? nil
            : isVoice ? .voice : isFile ? .file : message.attachmentType == .image || !message.albumTiles.isEmpty ? .image
            // A sent video has its play button in the place of the tick.
            : isVideoType && hasAttachment && message.id < 0 ? .image : nil
        fileAhead = nil
        loadPill.show(nil)
        transfer = nil; fileSizeText = nil; transferPill.isHidden = true
        uploadRing.isHidden = true
        if finishingUpload, uploadAnchor != nil, !UIAccessibility.isReduceMotionEnabled {
            uploadRing.finish()
        } else {
            finishingUpload = false
        }

        // Detect big emoji
        let isBigEmoji = !isVoice && !isFile && !hasAttachment && message.forwardSenderName == nil
            && replyInfo == nil && Self.emojiOnlyCount(message.text) != nil

        // Colors. As in Messages, my bubble is the brand blue with white on it; everything drawn on it
        // (words, quote bar, ticks, time) is white. What stands outside a bubble keeps the theme's colours.
        let onBlue = isMine && !isBigEmoji
        let bubbleColor = isMine ? Self.ownBubbleColor : UIColor(theme.bubbleIncoming)
        let textColor = onBlue ? Self.ownInk : UIColor(theme.fgPrimary)
        let themeAccent = UIColor(theme.accent)
        let accentColor = onBlue ? Self.ownInk : themeAccent
        let metaColor = onBlue ? Self.ownMetaColor : UIColor(theme.fgMuted)

        // Video circle: hide bubble, show circle
        if isVideoCircle {
            bubbleView.isHidden = true
            configureVideoCircle(message: message, isMine: isMine, theme: theme, metaColor: UIColor(theme.fgMuted))
            if !message.reactions.isEmpty {
                buildReactions(reactions: message.reactions, theme: theme, accentColor: themeAccent)
            }
            return
        }

        setBubbleFill(isBigEmoji ? nil : bubbleColor)
        outgoingGradient.isHidden = true

        // Call bubble (direction icon + title + duration + callback button)
        if message.attachmentType == .call {
            configureCall(message: message, isMine: isMine, theme: theme, bubbleColor: bubbleColor, metaColor: metaColor)
            return
        }

        // 1. Sender. Hidden first: a row configured again in place (no prepareForReuse) that stopped being the first of
        // its run, a reaction under the message above taken back, kept the name over its text.
        senderLabel.isHidden = true
        let rows = (message as? MessageData)?.botButtons ?? []
        if !rows.isEmpty || !botButtons.isHidden { botButtons.configure(rows) }
        viaBot = (message as? MessageData)?.viaBot
        namesSender = isGroup && !isMine && grouping.isFirstInGroup && message.chatSenderName != nil
        if namesSender, let name = message.chatSenderName {
            let line = NSMutableAttributedString(string: name, attributes: [.font: Self.senderFont])
            line.addAttribute(.foregroundColor, value: UIColor(theme.senderColor(for: message.senderId)), range: NSRange(location: 0, length: line.length))
            if let via = viaBot { line.append(Self.viaLine(via, color: accentColor, leading: " ")) }
            senderLabel.attributedText = line
            senderLabel.isHidden = false
        } else if let via = viaBot {
            // Pairx bots: «через @бот» where a group names the author.
            senderLabel.attributedText = Self.viaLine(via, color: accentColor, leading: "")
            senderLabel.isHidden = false
        }
        senderLabel.accessibilityTraits = viaBot != nil ? .button : .staticText

        // 2. Reply
        if let replyInfo {
            replyBar.backgroundColor = accentColor
            replySenderLabel.text = replyInfo.title
            replySenderLabel.textColor = accentColor
            // Pairx: a quote runs to a few lines under a quote mark.
            replyTextLabel.numberOfLines = replyInfo.quote ? Self.quoteLines : 1
            replyQuoteIcon.isHidden = !replyInfo.quote
            replyQuoteIcon.tintColor = accentColor
            replyTargetChatId = replyInfo.chatID
            let replyColor = onBlue ? Self.ownMetaColor : UIColor(theme.fgSecondary)
            replyTextLabel.attributedText = Self.previewAttributed(
                text: replyInfo.text,
                entities: replyInfo.entities,
                font: Self.replyLabelFont,
                color: replyColor,
                linkColor: replyColor
            )
            replyView.isHidden = false
            // Remember the reply target so `handleReplyPreviewTap` can ask
            // the VC to jump to it.
            replyTargetMessageId = message.replyToId
        }

        // 3. Forward
        if let fwdName = message.forwardSenderName {
            forwardIcon.tintColor = accentColor
            forwardHeaderLabel.text = L10n.chat.forwardedFrom(fwdName)
            forwardHeaderLabel.textColor = accentColor
            if let fwdText = message.forwardText {
                forwardTextLabel.attributedText = Self.previewAttributed(
                    text: fwdText,
                    entities: message.forwardEntities,
                    font: Self.textFont,
                    color: textColor,
                    linkColor: textColor
                )
                forwardTextLabel.isHidden = false
            }
            forwardView.isHidden = false
        }

        // 4. Voice message
        if isVoice {
            configureVoice(message: message, isMine: isMine, theme: theme, metaColor: metaColor, accentColor: accentColor)
        }
        // 4b. File attachment
        else if message.attachmentType == .file {
            let iconTint = accentColor
            fileIconView.tintColor = iconTint
            fileIconView.isHidden = false
            // Pairx: the plain document until the store says where the file is (`setDownload`); a reused cell may
            // still show another file's arrow or cross.
            fileIconView.contentMode = .scaleAspectFit
            fileIconView.image = UIImage(systemName: "doc.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22, weight: .medium))

            fileNameLabel.text = message.fileName ?? L10n.chat.document
            fileNameLabel.textColor = textColor
            fileNameLabel.isHidden = false

            if let size = message.fileSize, size > 0 {
                fileSizeText = ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
                fileSizeLabel.text = fileSizeText
                fileSizeLabel.textColor = metaColor
                fileSizeLabel.isHidden = false
            }

            if let urlStr = message.attachmentUrl,
               let url = URL(string: urlStr, relativeTo: PairxChatMedia.baseURL) {
                self.displayURL = url
                if message.id >= 0 { fileAhead = (url, message.fileName ?? Strings.Chat.previewFile, message.fileSize) }
            }
        }
        // 5a. Pairx: an album, its tiles in the picture's place.
        else if hasAttachment, let first = message.albumTiles.first {
            imageWrapper.isHidden = false
            imageView.isHidden = true
            albumView.isHidden = false
            albumView.configure(message.albumTiles)
            isVideoMsg = first.video
            displayURL = first.url.flatMap { URL(string: $0, relativeTo: PairxChatMedia.baseURL) }
        }
        // 5. Image/Video
        else if hasAttachment {
            imageWrapper.isHidden = false
            imagePlaceholder.startAnimating()
            imageRetryIcon.tintColor = metaColor
            if isVideoType { videoPlayIcon.isHidden = false }

            let thumbUrlStr = message.attachmentThumbUrl ?? message.attachmentUrl!
            imageCacheKey = AttachmentCacheKey.dimensions(thumbUrlStr)
            let fullUrl = URL(string: thumbUrlStr, relativeTo: PairxChatMedia.baseURL)
            let dispUrl = URL(string: message.attachmentUrl!, relativeTo: PairxChatMedia.baseURL)
            self.displayURL = dispUrl
            let sharpens = !isVideoType && message.id >= 0 && message.attachmentThumbUrl != nil && message.attachmentThumbUrl != message.attachmentUrl
                && dispUrl?.pathExtension.lowercased() != "gif"
            sharpURL = sharpens ? dispUrl : nil
            if isVideoType && message.attachmentThumbUrl == nil {
                // A video without a server preview is still playable; do not decode its MP4 as an image.
                imagePlaceholder.stopAnimating()
            } else { loadImage(url: fullUrl) }
        }
        videoSize = message.fileSize
        loadAhead()
        showLoadPill()

        // 6. Text (not for voice — voice has its own UI). Hidden first: a row configured again in place (no
        // prepareForReuse) whose words went — a sealed message's «Расшифровка…» once its photo was read, a caption
        // edited away — kept them drawn over the picture.
        textLabel.isHidden = true
        if !isVoice {
            if !message.text.isEmpty && message.forwardSenderName == nil {
                let txtColor = isBigEmoji ? UIColor(theme.fgPrimary) : textColor
                let txtFont = isBigEmoji
                    ? Self.bigEmojiFont(for: Self.emojiOnlyCount(message.text) ?? 1)
                    : Self.textFont
                textLabel.textColor = txtColor
                textLabel.font = txtFont
                // Telegram default dark-theme link color (0x3E88F7) — same on
                // both sides. Distinct from white body → no underline needed.
                // On my blue bubble links are white and underlined, as in Messages.
                let linkColor = onBlue ? Self.ownInk : Self.linkTextColor
                textLabel.tintColor = linkColor
                // Monochrome: a link is the bubble's own ink, told apart by its underline on both sides.
                textLabel.linkTextAttributes = [.foregroundColor: linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue]
                textLabel.chatLayoutManager?.accentColor = accentColor
                textLabel.chatLayoutManager?.textForegroundColor = txtColor
                textLabel.chatLayoutManager?.isOutgoing = isMine
                currentMessageText = message.text
                currentMessageEntities = message.entities
                textLabel.onSpoilerTap = { [weak self] range in
                    self?.revealSpoiler(range: range, font: txtFont, color: txtColor, linkColor: linkColor)
                }
                textLabel.attributedText = Self.attributedBody(
                    message.text,
                    entities: message.entities,
                    font: txtFont,
                    color: txtColor,
                    linkColor: linkColor,
                    underlineLinks: onBlue,
                    revealedSpoilerRanges: revealedSpoilerRanges
                )
                textLabel.isHidden = false

                // Configure gradient/more for collapsed text (colors match bubble)
                let gradientBase = bubbleColor
                textGradientLayer.colors = [
                    gradientBase.withAlphaComponent(0).cgColor,
                    gradientBase.cgColor
                ]
                moreButton.setTitleColor(accentColor, for: .normal)
            }
        }

        // 6b. Link preview: Pairx: the card the server fetched (`link_preview`).
        // Hidden first: a row configured again in place (no prepareForReuse) whose link was edited away kept its card,
        // which hung over the next message; a new card without a picture kept the last one's.
        linkPreviewContainer.isHidden = true
        linkPreviewImage.isHidden = true
        if !isVoice && !isFile && !hasAttachment, let preview = message.linkPreviewData {
            configureLinkPreview(preview: preview, isMine: onBlue, theme: theme)
        }

        // 7. Meta
        let time = Date(isoString: message.createdAt)?.timeOnly ?? ""
        let isImageOnly = hasAttachment && message.text.isEmpty && message.forwardSenderName == nil
        // Both places of the time start empty: a photo whose caption was added or edited away in place kept the time
        // and ticks of the other one.
        imageMetaPill.isHidden = true; imageReadCheck.isHidden = true
        readCheck.isHidden = true; editedLabel.isHidden = true

        if isImageOnly {
            // Overlay pill on image
            imageMetaPill.isHidden = false
            imageTimeLabel.text = time
            imageTimeLabel.textColor = .white

            if isMine {
                // Negative id = optimistic temp message still in flight;
                // show a spinner where the check would be.
                if message.id < 0 {
                    imageReadCheck.isHidden = true
                    sendingIndicator.isHidden = false
                    sendingIndicator.startAnimating()
                } else {
                    sendingIndicator.stopAnimating()
                    sendingIndicator.isHidden = true
                    imageReadCheck.isHidden = message.hidesTicks
                    imageReadCheck.image = message.isRead
                        ? Self.doubleCheck(color: .white)
                        : Self.singleCheck(color: .white)
                }
            }

            // Hide normal meta (it won't be visible anyway, but be explicit)
            timeLabel.text = time
            timeLabel.textColor = metaColor
        } else {
            timeLabel.text = time
            timeLabel.textColor = metaColor
        }

        // Hide footer for middle messages in group
        if !grouping.showFooter && !isImageOnly {
            timeLabel.isHidden = true
            readCheck.isHidden = true
            editedLabel.isHidden = true
            pinIcon.isHidden = true
        } else {
            // The pill over a photo has no place for the note (`measure`).
            if let note = message.metaNote, !isImageOnly {
                editedLabel.text = note
                editedLabel.isHidden = false
                editedLabel.textColor = metaColor
            }
            if message.isPinned {
                pinIcon.isHidden = false
            }
            if isMine && !isImageOnly {
                // Pairx: read checks take the accent, as in the chat list.
                let checkColor = message.isRead ? accentColor : metaColor
                if message.id < 0 {
                    // Still sending (optimistic negative id) — show the
                    // spinner at the readCheck's position.
                    readCheck.isHidden = true
                    sendingIndicator.color = checkColor
                    sendingIndicator.isHidden = false
                    sendingIndicator.startAnimating()
                } else {
                    sendingIndicator.stopAnimating()
                    sendingIndicator.isHidden = true
                    readCheck.isHidden = message.hidesTicks
                    readCheck.image = message.isRead
                        ? Self.doubleCheck(color: checkColor)
                        : Self.singleCheck(color: checkColor)
                }
            }
        }

        // 8. Reactions (under the bubble, in the theme's colours)
        if !message.reactions.isEmpty {
            buildReactions(reactions: message.reactions, theme: theme, accentColor: themeAccent)
        }

        // Pairx: a queued message (negative id) shows a clock while it waits or is in flight,
        // and a red mark beside the bubble once it failed.
        if isMine && message.id < 0 {
            sendingIndicator.stopAnimating()
            sendingIndicator.isHidden = true
            if message.isUnsent {
                unsentBadge.isHidden = false
            } else {
                let mark = isImageOnly ? imageReadCheck : readCheck
                mark.image = Self.clock(color: isImageOnly ? .white : metaColor)
                mark.isHidden = false
            }
            setNeedsLayout()
        }
    }

    // MARK: - Configure Call

    private func configureCall(
        message: any ChatMessageProtocol,
        isMine: Bool,
        theme: AppTheme,
        bubbleColor: UIColor,
        metaColor: UIColor
    ) {
        setBubbleFill(bubbleColor)

        // Pairx: the record says what the call was; the text is its title, worded
        // for the reader.
        let text = message.text
        let record = (message as? MessageData)?.call
        let isMissed = record?.missed(outgoing: isMine) ?? false
        let isVideo = record?.video ?? false

        // Direction icon (green arrow for a call that took place, red for one that did not)
        let arrowName = isMine ? "arrow.up.right" : "arrow.down.left"
        let arrowColor = record?.unanswered == true ? UIColor(red: 0.95, green: 0.25, blue: 0.26, alpha: 1) : UIColor(red: 0.14, green: 0.65, blue: 0.35, alpha: 1)
        let arrowConf = UIImage.SymbolConfiguration(pointSize: 14, weight: .bold)
        callDirectionIcon.image = UIImage(systemName: arrowName, withConfiguration: arrowConf)
        callDirectionIcon.tintColor = arrowColor
        callDirectionIcon.isHidden = false

        // Title
        callTitleLabel.text = text
        // Pairx: white on my blue bubble, the theme's on another's.
        callTitleLabel.textColor = isMissed && !isMine ? UIColor(red: 0.95, green: 0.25, blue: 0.26, alpha: 1) : isMine ? Self.ownInk : UIColor(theme.fgPrimary)
        callTitleLabel.isHidden = false

        // Duration
        let dur = message.duration ?? 0
        if dur > 0 {
            let secs = Int(dur)
            callDurationLabel.text = secs >= 3600
                ? String(format: "%d:%02d:%02d", secs / 3600, (secs % 3600) / 60, secs % 60)
                : String(format: "%d:%02d", secs / 60, secs % 60)
            callDurationLabel.textColor = metaColor
            callDurationLabel.isHidden = false
        } else {
            callDurationLabel.isHidden = true
        }

        // Callback button
        let btnIconName = isVideo ? "video.fill" : "phone.fill"
        let btnConf = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        callBackButton.setImage(UIImage(systemName: btnIconName, withConfiguration: btnConf), for: .normal)
        callBackButton.tintColor = isMine ? Self.ownInk : UIColor(theme.accent)
        callBackButton.isHidden = false

        // Meta
        if let date = Date(isoString: message.createdAt) { timeLabel.text = date.timeOnly }
        timeLabel.textColor = metaColor

        if isMine {
            let isRead = (message as? MessageData)?.isRead ?? false
            if message.id < 0 {
                readCheck.isHidden = true
                sendingIndicator.color = metaColor
                sendingIndicator.isHidden = false
                sendingIndicator.startAnimating()
            } else {
                sendingIndicator.stopAnimating()
                sendingIndicator.isHidden = true
                readCheck.image = isRead ? Self.doubleCheck(color: Self.ownInk) : Self.singleCheck(color: metaColor)
                readCheck.isHidden = false
            }
        }

    }

    // MARK: - Configure Voice

    private func configureVoice(
        message: any ChatMessageProtocol,
        isMine: Bool,
        theme: AppTheme,
        metaColor: UIColor,
        accentColor: UIColor
    ) {
        voicePlayBtn.isHidden = false
        voiceWaveform.isHidden = false
        voiceDurationLabel.isHidden = false

        let btnColor = accentColor
        voicePlayBtn.tintColor = btnColor
        voicePlayBtn.backgroundColor = isMine
            ? Self.ownInk.withAlphaComponent(0.15)
            : accentColor.withAlphaComponent(0.15)
        voicePlayBtn.layer.cornerRadius = Self.voiceBtnSize / 2

        voiceWaveform.activeColor = accentColor
        voiceWaveform.inactiveColor = accentColor.withAlphaComponent(0.3)
        voiceWaveform.samples = message.waveform ?? []
        voiceWaveform.progress = 0

        voiceTotalDuration = message.duration ?? 0
        voiceDurationLabel.text = formatDuration(voiceTotalDuration)
        voiceDurationLabel.textColor = metaColor
        voiceListenedDot.isHidden = message.listenedState != false
        voiceListenedDot.backgroundColor = isMine ? metaColor : accentColor

        if let urlStr = message.attachmentUrl {
            voiceAudioURL = URL(string: urlStr, relativeTo: PairxChatMedia.baseURL)
        }
        voicePlaybackId = "voice_\(message.id)"
        voiceMessageId = message.id
        voiceWaveformSamples = message.waveform ?? []

        // Pairx: the text the device heard (ChatTranscript.swift).
        if message.id > 0, let url = voiceAudioURL {
            transcriptTarget = (message.id, url)
            voiceTranscribeBtn.isHidden = false
            voiceTranscribeBtn.ink = accentColor
            voiceTranscribeBtn.resting = metaColor
            voiceTranscribeBtn.setPhase(TranscriptionService.shared.phase(message.id), message: message.id)
            if let shown = TranscriptionService.shared.shown(message.id) {
                voiceTranscriptView.isHidden = false
                voiceTranscriptView.show(shown, color: isMine ? Self.ownInk : UIColor(theme.fgPrimary))
            } else {
                // Folded away by a second press: the row is drawn again in this same cell (no `prepareForReuse`), so the
                // text shown before must be hidden here, or it stayed over the shrunk bubble and below it.
                voiceTranscriptView.isHidden = true
            }
        }

        // Sync with global player if this message is currently playing
        syncVoiceWithGlobalPlayback()
    }

    // MARK: - Configure Video Circle

    private func configureVideoCircle(
        message: any ChatMessageProtocol,
        isMine: Bool,
        theme: AppTheme,
        metaColor: UIColor
    ) {
        videoCircleContainer.isHidden = false
        videoCircleBorder.strokeColor = UIColor(theme.accent).withAlphaComponent(0.3).cgColor

        // Duration
        let dur = message.duration ?? 0
        videoCircleDurLabel.text = formatDuration(dur)
        vcListenedDot.isHidden = message.listenedState != false

        // Thumbnail
        let thumbStr = message.attachmentThumbUrl ?? message.attachmentUrl
        if let thumbStr, let url = URL(string: thumbStr, relativeTo: PairxChatMedia.baseURL) {
            if let held = ImageCache.shared.getFromMemory(url.absoluteString) { videoCircleThumbnail.image = held }
            vcThumbnailTask = Task { [weak self] in
                if let cached = await ImageCache.shared.get(url.absoluteString) {
                    guard !Task.isCancelled else { return }
                    await MainActor.run { self?.videoCircleThumbnail.image = cached }
                    return
                }
                let request = AttachmentURL.authorizedRequest(url)
                guard let (data, _) = try? await PairxChatMedia.session.data(for: request),
                      !Task.isCancelled,
                      let decoded = UIImage(data: data) else { return }
                let img = await decoded.byPreparingForDisplay() ?? decoded
                await ImageCache.shared.set(img, for: url.absoluteString)
                await MainActor.run { if let self { ChatListMotion.develop(self.videoCircleThumbnail, img) } }
            }
        }

        // Video URL for inline playback
        if let urlStr = message.attachmentUrl {
            vcVideoURL = URL(string: urlStr, relativeTo: PairxChatMedia.baseURL)
        }
        vcPlaybackId = "vc_\(message.id)"
        vcMessageId = message.id
        vcDuration = dur
        requestVideoCirclePreview()

        // Sync with global player
        syncVideoCircleWithGlobalPlayback()

        // Meta (time + read check) — on contentView
        let time = Date(isoString: message.createdAt)?.timeOnly ?? ""
        vcTimeLabel.text = time
        vcTimeLabel.textColor = metaColor
        vcTimeLabel.isHidden = false

        if isMine {
            vcReadCheck.isHidden = message.hidesTicks
            let checkColor = message.isRead ? UIColor(theme.accent) : metaColor
            vcReadCheck.image = message.isRead
                ? Self.doubleCheck(color: checkColor)
                : Self.singleCheck(color: checkColor)
        }
        // Pairx: a queued round video, like any queued message: a clock while it waits or is in flight, the red mark once it failed.
        if isMine && message.id < 0 {
            vcReadCheck.image = Self.clock(color: metaColor)
            vcReadCheck.isHidden = message.isUnsent
            unsentBadge.isHidden = !message.isUnsent
        }
    }

    // MARK: - Configure Link Preview

    private func configureLinkPreview(preview: LinkPreviewResponse, isMine: Bool, theme: AppTheme) {
        linkPreviewURL = preview.url.flatMap(URL.init(string:))
        // A link straight to a picture has no title: the site names it.
        guard preview.success, let title = preview.title ?? preview.siteName else { return }
        showLinkPreview(preview: preview, title: title, isMine: isMine, accentColor: UIColor(theme.accent), theme: theme)
    }

    private func showLinkPreview(preview: LinkPreviewResponse, title: String, isMine: Bool, accentColor: UIColor, theme: AppTheme) {
        linkPreviewContainer.isHidden = false

        let siteName = preview.siteName ?? {
            guard let url = preview.url ?? nil, let comps = URLComponents(string: url) else { return nil }
            return comps.host?.replacingOccurrences(of: "www.", with: "")
        }()

        // Link-preview accent bar + site name use the same
        // blue link color; title/description are body-colored.
        let headerColor = isMine ? Self.ownInk : Self.linkTextColor
        let bodyColor: UIColor = isMine ? Self.ownInk : UIColor(theme.fgPrimary)
        let descColor: UIColor = isMine
            ? Self.ownInk.withAlphaComponent(0.8)
            : UIColor(theme.fgSecondary)

        linkPreviewBar.backgroundColor = headerColor

        if let siteName {
            linkPreviewSiteLabel.text = siteName
            linkPreviewSiteLabel.textColor = headerColor
            linkPreviewSiteLabel.isHidden = false
        } else {
            linkPreviewSiteLabel.isHidden = true
        }

        linkPreviewTitleLabel.text = title
        linkPreviewTitleLabel.textColor = bodyColor

        if let desc = preview.description, !desc.isEmpty {
            linkPreviewDescLabel.text = desc
            linkPreviewDescLabel.textColor = descColor
            linkPreviewDescLabel.isHidden = false
        } else {
            linkPreviewDescLabel.isHidden = true
        }

        // Load thumbnail image if present
        if let imageUrlStr = preview.image, !imageUrlStr.isEmpty,
           let imageUrl = URL(string: imageUrlStr) {
            linkPreviewImage.isHidden = false
            let key = imageUrl.absoluteString
            // Another link's picture does not stand in for this one, nor come in after it: the row may be another message's.
            if linkPreviewImageKey != key { linkPreviewImage.image = nil; linkPreviewImageKey = key }
            if let held = ImageCache.shared.getFromMemory(key) { linkPreviewImage.image = held }
            linkPreviewTask?.cancel()
            linkPreviewTask = Task { [weak self] in
                if let cached = await ImageCache.shared.get(key) {
                    await MainActor.run { if let self, self.linkPreviewImageKey == key { self.linkPreviewImage.image = cached } }
                    return
                }
                let request = AttachmentURL.authorizedRequest(imageUrl)
                guard let (data, _) = try? await PairxChatMedia.session.data(for: request),
                      let img = await UIImage.decodedForDisplay(data) else { return }
                await ImageCache.shared.set(img, for: key)
                await MainActor.run { if let self, self.linkPreviewImageKey == key { ChatListMotion.develop(self.linkPreviewImage, img) } }
            }
        }
    }

    // MARK: - Apply Measurement (called from controller after configure)

    func applyMeasurement(_ m: ChatCellMeasurement) {
        self.measurement = m
        setNeedsLayout()
    }

    // MARK: - Layout (frame-based, Signal-style)

    override func layoutSubviews() {
        super.layoutSubviews()
        guard var m = measurement else { return }
        if !senderAvatar.isHidden {
            let anchor = m.isVideoCircleLayout ? (m.videoCircleFrame ?? m.bubbleFrame) : m.bubbleFrame
            senderAvatar.frame = CGRect(x: anchor.minX - Self.groupAvatarColumn, y: anchor.maxY - 32, width: 32, height: 32)
        }
        if !unsentBadge.isHidden {
            unsentBadge.frame = CGRect(x: m.bubbleFrame.maxX - 24, y: m.bubbleFrame.maxY - 26, width: 26, height: 26)
            m.bubbleFrame.origin.x -= Self.unsentInset
        }

        // Video circle layout (no bubble)
        if m.isVideoCircleLayout {
            layoutVideoCircle(m)
            return
        }

        // Call layout
        if m.isCallLayout {
            bubbleView.frame = m.bubbleFrame
            shapeBubble(m.cornerRadii, tail: m.tail)
            if let f = m.callIconFrame { callDirectionIcon.frame = f }
            if let f = m.callTitleFrame { callTitleLabel.frame = f }
            if let f = m.callDurationFrame { callDurationLabel.frame = f }
            if let f = m.callButtonFrame { callBackButton.frame = f }
            timeLabel.frame = m.timeFrame
            if let f = m.readCheckFrame {
            readCheck.frame = f
            sendingIndicator.center = CGPoint(x: f.midX, y: f.midY)
        }
            return
        }

        bubbleView.frame = m.bubbleFrame

        // Gradient layer for outgoing
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outgoingGradient.frame = bubbleView.bounds
        CATransaction.commit()

        // The bubble's shape (none for big emoji)
        if m.isBigEmojiLayout {
            bubbleView.layer.mask = nil
            bubbleView.backgroundColor = .clear
            bubbleShape.isHidden = true
        } else {
            shapeBubble(m.cornerRadii, tail: m.tail)
        }

        // Sub-components (all relative to bubbleView)
        if let f = m.senderFrame {
            senderLabel.frame = f
        }

        if let f = m.replyFrame {
            replyView.frame = f
            replyBar.frame = m.replyBarFrame ?? .zero
            replySenderLabel.frame = m.replySenderFrame ?? .zero
            replyTextLabel.frame = m.replyTextFrame ?? .zero
            replyQuoteIcon.frame = m.replyQuoteIconFrame ?? .zero
        }

        if let f = m.forwardFrame {
            forwardView.frame = f
            forwardIcon.frame = m.forwardIconFrame ?? .zero
            forwardHeaderLabel.frame = m.forwardHeaderFrame ?? .zero
            if let ftf = m.forwardTextFrame {
                forwardTextLabel.frame = ftf
            }
        }

        if let f = m.imageFrame {
            imageWrapper.frame = f
            imageView.frame = imageWrapper.bounds
            albumView.frame = imageWrapper.bounds
            albumView.layout(frames: m.albumFrames)
            videoPlayIcon.frame = CGRect(
                x: (f.width - 44) / 2, y: (f.height - 44) / 2,
                width: 44, height: 44
            )
            imageRetryIcon.frame = videoPlayIcon.frame
            imagePlaceholder.frame = CGRect(
                x: (f.width - 20) / 2, y: (f.height - 20) / 2,
                width: 20, height: 20
            )

            // Image overlay meta pill
            if let pillF = m.imageOverlayPillFrame {
                imageMetaPill.frame = pillF
                imageMetaPill.layer.cornerRadius = pillF.height / 2
                if let tf = m.imageOverlayTimeFrame { imageTimeLabel.frame = tf }
                if let cf = m.imageOverlayCheckFrame { imageReadCheck.frame = cf }
            }
        }
        applyPhotoHidden()

        if let f = m.textFrame {
            textLabel.frame = f
            // Collapsed text: clip via textContainer and show gradient + "more"
            textLabel.textContainer.maximumNumberOfLines = m.isTextCollapsed ? Self.maxCollapsedTextLines : 0
            // Every line laid out: UITextView sizes its container to the frame, and a line that does not fit it whole
            // is not laid out at all — a bubble measured a few points short lost its last line (23 emoji and «да»
            // showed only the emoji). Collapsed text stops at its line limit, not at the height.
            textLabel.textContainer.size = CGSize(width: f.width, height: .greatestFiniteMagnitude)
        }

        if m.isTextCollapsed, let gf = m.textGradientFrame {
            textGradientView.frame = gf
            textGradientView.isHidden = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            textGradientLayer.frame = textGradientView.bounds
            CATransaction.commit()
        } else {
            textGradientView.isHidden = true
        }

        if let bf = m.moreButtonFrame {
            moreButton.frame = bf
            moreButton.setTitle(m.isTextCollapsed ? L10n.chat.more : L10n.chat.collapse, for: .normal)
            moreButton.isHidden = false
        } else {
            moreButton.isHidden = true
        }

        // Link preview
        if let f = m.linkPreviewFrame {
            linkPreviewContainer.frame = f
            if let bf = m.linkPreviewBarFrame { linkPreviewBar.frame = bf }
            if let sf = m.linkPreviewSiteFrame { linkPreviewSiteLabel.frame = sf }
            if let tf = m.linkPreviewTitleFrame { linkPreviewTitleLabel.frame = tf }
            if let df = m.linkPreviewDescFrame {
                linkPreviewDescLabel.frame = df
                linkPreviewDescLabel.isHidden = false
            } else {
                linkPreviewDescLabel.isHidden = true
            }
            if let imgF = m.linkPreviewImageFrame { linkPreviewImage.frame = imgF }
        }

        // Voice
        if let f = m.voicePlayBtnFrame {
            voicePlayBtn.frame = f
        }
        if let f = m.voiceWaveformFrame {
            voiceWaveform.frame = f
        }
        if let f = m.voiceDurationFrame {
            voiceDurationLabel.frame = f
            voiceListenedDot.frame = CGRect(x: f.maxX + 5, y: f.midY - 3, width: 6, height: 6)
        }
        if let f = m.voiceTranscribeBtnFrame {
            voiceTranscribeBtn.frame = f
        }
        if let f = m.voiceTranscriptionFrame, !voiceTranscriptView.isHidden {
            voiceTranscriptView.frame = f
        }

        // File
        if let f = m.fileIconFrame { fileIconView.frame = f }
        if let f = m.fileNameFrame { fileNameLabel.frame = f }
        if let f = m.fileSizeFrame { fileSizeLabel.frame = f }
        showTransfer()
        layoutUploadRing()
        layoutLoadPill()

        // Meta items (absolute positions within bubbleView)
        if let f = m.pinIconFrame { pinIcon.frame = f }
        if let f = m.editedFrame { editedLabel.frame = f }
        timeLabel.frame = m.timeFrame
        if let f = m.readCheckFrame {
            readCheck.frame = f
            sendingIndicator.center = CGPoint(x: f.midX, y: f.midY)
        }

        // Reactions (relative to contentView)
        if let f = m.reactionsFrame {
            layoutReactions(in: f)
        }
        if let f = m.keyboardFrame { botButtons.frame = f; botButtons.isHidden = false } else if !botButtons.isHidden { botButtons.isHidden = true }

        // Update selection circle position if in selection mode
        if isInSelectionMode {
            positionSelectionCircle()
        }
    }

    private func layoutVideoCircle(_ m: ChatCellMeasurement) {
        guard var circleF = m.videoCircleFrame else { return }
        let s = circleF.width
        if !unsentBadge.isHidden {
            // The red mark sits right of the circle, which moves aside for it.
            unsentBadge.frame = CGRect(x: circleF.maxX - 24, y: circleF.maxY - 26, width: 26, height: 26)
            circleF.origin.x -= Self.unsentInset
        }

        videoCircleContainer.frame = circleF
        videoCircleContainer.layer.cornerRadius = s / 2

        videoCircleThumbnail.frame = CGRect(x: 0, y: 0, width: s, height: s)
        videoCircleThumbnail.layer.cornerRadius = s / 2

        // Play icon centered
        let playS: CGFloat = 64
        videoCirclePlayIcon.frame = CGRect(x: (s - playS) / 2, y: (s - playS) / 2, width: playS, height: playS)

        // Duration badge
        if let badgeF = m.videoCircleDurBadgeFrame {
            videoCircleDurBadge.frame = badgeF
            // The dot takes the badge's right end: the length stays centred in what is left.
            let dot: CGFloat = vcListenedDot.isHidden ? 0 : 10
            videoCircleDurLabel.frame = CGRect(x: 0, y: 0, width: badgeF.width - dot, height: badgeF.height)
            vcListenedDot.frame = CGRect(x: badgeF.width - 15, y: (badgeF.height - 6) / 2, width: 6, height: 6)
            vcMuteBadge.frame = CGRect(x: badgeF.maxX + 4, y: badgeF.minY, width: 20, height: 20)
        }
        // Views, so that they grow and shrink with the circle when it starts and stops playing with sound.
        vcPreviewView?.frame = CGRect(x: 0, y: 0, width: s, height: s)
        vcPlayerView?.frame = CGRect(x: 0, y: 0, width: s, height: s)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        vcRing.fit(CGSize(width: s, height: s))
        CATransaction.commit()

        // Border
        let borderPath = UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: s - 2, height: s - 2))
        videoCircleBorder.path = borderPath.cgPath
        videoCircleBorder.frame = CGRect(x: 0, y: 0, width: s, height: s)

        // Meta below circle
        if let metaF = m.videoCircleMetaFrame {
            let timeW = vcTimeLabel.sizeThatFits(CGSize(width: 100, height: 20)).width
            if !vcReadCheck.isHidden {
                // The ticks in the text's 18×13 box (readCheckFrame), so a pair is not squeezed into a square.
                let totalW = timeW + 4 + 18
                let startX = metaF.width - totalW
                vcTimeLabel.frame = CGRect(x: metaF.minX + startX, y: metaF.minY, width: timeW, height: metaF.height)
                vcReadCheck.frame = CGRect(x: metaF.minX + startX + timeW + 4, y: metaF.minY + (metaF.height - 13) / 2, width: 18, height: 13)
            } else {
                vcTimeLabel.frame = CGRect(x: metaF.maxX - timeW, y: metaF.minY, width: timeW, height: metaF.height)
            }
        }

        // Reactions
        if let f = m.reactionsFrame {
            layoutReactions(in: f)
        }
    }

    private func layoutReactions(in frame: CGRect) {
        for (view, place) in zip(reactionViews, measurement?.reactionFrames ?? []) {
            // Set through bounds and centre: a chip may be springing, and a frame under a transform would size it wrong.
            view.bounds = CGRect(origin: .zero, size: place.size)
            view.center = CGPoint(x: frame.minX + place.midX, y: frame.minY + place.midY)
        }
    }

    // MARK: - Self-Sizing DISABLED (Signal approach: sizes from measurement cache)

    override func preferredLayoutAttributesFitting(
        _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        return layoutAttributes
    }

    // MARK: - Static Measurement (pure function, no UIKit side effects)

    /// Aspect fit: scale (w,h) to fit within (maxW, maxH) preserving ratio
    private static func aspectFit(_ w: CGFloat, _ h: CGFloat, maxW: CGFloat, maxH: CGFloat) -> (w: CGFloat, h: CGFloat) {
        guard w > 0, h > 0 else { return (maxW, maxH) }
        let scaleW = maxW / w
        let scaleH = maxH / h
        let scale = min(scaleW, scaleH)
        return (w: floor(w * scale), h: floor(h * scale))
    }

    /// Every update of a chat measures all its messages again; a size depends only on these inputs, so TextKit lays
    /// a text out once and later passes read it back.
    private final class TextSizeKey: NSObject {
        let text: String, font: String, pointSize: CGFloat, width: CGFloat, lines: Int
        init(_ text: String, _ font: UIFont, _ width: CGFloat, _ lines: Int) {
            self.text = text; self.font = font.fontName; pointSize = font.pointSize; self.width = width; self.lines = lines
        }
        override var hash: Int {
            var hasher = Hasher()
            hasher.combine(text); hasher.combine(font); hasher.combine(pointSize); hasher.combine(width); hasher.combine(lines)
            return hasher.finalize()
        }
        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? TextSizeKey else { return false }
            return text == other.text && font == other.font && pointSize == other.pointSize && width == other.width && lines == other.lines
        }
    }
    private static let textSizes: NSCache<TextSizeKey, NSValue> = {
        let cache = NSCache<TextSizeKey, NSValue>()
        cache.countLimit = 4000
        return cache
    }()

    static func measureText(_ text: String, font: UIFont, maxWidth: CGFloat, maxLines: Int = 0) -> CGSize {
        guard !text.isEmpty else { return .zero }
        let key = TextSizeKey(text, font, maxWidth, maxLines)
        if let known = textSizes.object(forKey: key) { return known.cgSizeValue }
        let size = layOut(text, font: font, maxWidth: maxWidth, maxLines: maxLines)
        textSizes.setObject(NSValue(cgSize: size), forKey: key)
        return size
    }

    /// Pairx: formatted text measured as it is drawn: bold and code are wider, a quote or a code block is indented.
    /// `preview` measures the one-label form of a forward (no block indents).
    static func measureFormatted(_ text: String, entities: [MessageTextEntity], font: UIFont, maxWidth: CGFloat, maxLines: Int = 0, preview: Bool = false) -> CGSize {
        let shapes = entities.contains {
            switch $0.kind { case .bold, .italic, .code, .pre, .blockQuote: return true; default: return false }
        }
        guard shapes, !text.isEmpty else { return measureText(text, font: font, maxWidth: maxWidth, maxLines: maxLines) }
        let key = TextSizeKey(text + "\u{0}\(entities.hashValue)\u{0}\(preview)", font, maxWidth, maxLines)
        if let known = textSizes.object(forKey: key) { return known.cgSizeValue }
        let body = preview
            ? previewAttributed(text: text, entities: entities, font: font, color: .label, linkColor: .label)
            : attributedBody(text, entities: entities, font: font, color: .label, linkColor: .label, underlineLinks: false)
        let size = layOut(NSTextStorage(attributedString: body), maxWidth: maxWidth, maxLines: maxLines, floor: lineHeight(font))
        textSizes.setObject(NSValue(cgSize: size), forKey: key)
        return size
    }

    /// How far the last line of a message's words reaches, laid out as `measureFormatted` lays them; `.infinity` where the
    /// time must not stand on that line: right-to-left words, or words ending in a quote or code block with its own box.
    static func lastLineWidth(_ text: String, entities: [MessageTextEntity], font: UIFont, maxWidth: CGFloat) -> CGFloat {
        guard !text.isEmpty else { return .infinity }
        let key = TextSizeKey(text + "\u{0}\(entities.hashValue)\u{0}last", font, maxWidth, 0)
        if let known = textSizes.object(forKey: key) { return known.cgSizeValue.width }
        let length = (text as NSString).length
        let boxed = entities.contains { entity in
            switch entity.kind { case .pre, .blockQuote: return NSMaxRange(entity.range) >= length; default: return false }
        }
        let rtl = text.unicodeScalars.contains { (0x0590...0x08FF).contains($0.value) || (0xFB1D...0xFEFC).contains($0.value) }
        var width = CGFloat.infinity
        if !boxed && !rtl {
            let shapes = entities.contains {
                switch $0.kind { case .bold, .italic, .code, .pre, .blockQuote: return true; default: return false }
            }
            let storage = shapes
                ? NSTextStorage(attributedString: attributedBody(text, entities: entities, font: font, color: .label, linkColor: .label, underlineLinks: false))
                : NSTextStorage(string: text, attributes: [.font: font])
            let container = NSTextContainer(size: CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            container.lineBreakMode = .byWordWrapping
            let manager = NSLayoutManager()
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            _ = manager.glyphRange(for: container)
            if manager.numberOfGlyphs > 0 {
                width = ceil(manager.lineFragmentUsedRect(forGlyphAt: manager.numberOfGlyphs - 1, effectiveRange: nil).maxX)
            }
            // A last line break leaves an empty line the time can stand on, but it reads as a stray gap: own row.
            if text.hasSuffix("\n") { width = .infinity }
        }
        textSizes.setObject(NSValue(cgSize: CGSize(width: width, height: 0)), forKey: key)
        return width
    }

    private static func layOut(_ text: String, font: UIFont, maxWidth: CGFloat, maxLines: Int) -> CGSize {
        layOut(NSTextStorage(string: text, attributes: [.font: font]), maxWidth: maxWidth, maxLines: maxLines, floor: lineHeight(font))
    }

    /// The bubble's text view gives every line at least the height of a line of its font; a plain layout manager gives
    /// a line of emoji alone the emoji font's lower one. Measured without it, three lines of emoji came out 63 pt for
    /// 66 drawn, and the last line was not drawn at all.
    private final class LineFloor: NSObject, NSLayoutManagerDelegate {
        let height: CGFloat
        init(_ height: CGFloat) { self.height = height }
        func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<CGRect>,
                           lineFragmentUsedRect: UnsafeMutablePointer<CGRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                           in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
            guard lineFragmentRect.pointee.height < height else { return false }
            lineFragmentRect.pointee.size.height = height
            lineFragmentUsedRect.pointee.size.height = max(lineFragmentUsedRect.pointee.height, height)
            return true
        }
    }
    /// The height of one line of plain text in `font`, as the bubble lays it out.
    private static func lineHeight(_ font: UIFont) -> CGFloat {
        let key = TextSizeKey("\u{0}line", font, 0, 1)
        if let known = textSizes.object(forKey: key) { return known.cgSizeValue.height }
        let height = layOut(NSTextStorage(string: "Ag", attributes: [.font: font]), maxWidth: .greatestFiniteMagnitude, maxLines: 1, floor: 0).height
        textSizes.setObject(NSValue(cgSize: CGSize(width: 0, height: height)), forKey: key)
        return height
    }

    private static func layOut(_ textStorage: NSTextStorage, maxWidth: CGFloat, maxLines: Int, floor: CGFloat) -> CGSize {
        let container = NSTextContainer(size: CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.lineBreakMode = .byWordWrapping
        container.maximumNumberOfLines = maxLines
        let manager = NSLayoutManager()
        let lineFloor = LineFloor(floor)
        if floor > 0 { manager.delegate = lineFloor }
        defer { withExtendedLifetime(lineFloor) {} }
        manager.addTextContainer(container)
        textStorage.addLayoutManager(manager)
        _ = manager.glyphRange(for: container)
        let size = manager.usedRect(for: container).size
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    /// Pairx: the proportions of an album's tile: as the server measured it, or as its picture already loaded is.
    private static func albumTileSize(_ tile: AlbumTile) -> CGSize {
        if let width = tile.width, let height = tile.height, width > 0, height > 0 { return CGSize(width: width, height: height) }
        if let string = tile.thumbURL ?? tile.url, let url = URL(string: string, relativeTo: PairxChatMedia.baseURL),
           let cached = ImageCache.shared.getFromMemory(url.absoluteString), cached.size.width > 0, cached.size.height > 0 { return cached.size }
        return CGSize(width: 1, height: 1)
    }

    static func measure(
        message: any ChatMessageProtocol,
        isMine: Bool,
        grouping: MessageGrouping,
        isGroup: Bool,
        replyInfo: ChatReplyInfo?,
        cellWidth: CGFloat,
        isSelectionActive: Bool = false
    ) -> ChatCellMeasurement {
        var m = measureContent(message: message, isMine: isMine, grouping: grouping, isGroup: isGroup, replyInfo: replyInfo,
                               cellWidth: cellWidth, isSelectionActive: isSelectionActive)
        // Pairx bots: the bot's buttons under its message, at least as wide as a short bubble needs them.
        if let rows = (message as? MessageData)?.botButtons, !rows.isEmpty {
            // Clear of the bubble's tail, which reaches a few points under its frame.
            let top = max(m.bubbleFrame.maxY, m.reactionsFrame?.maxY ?? 0) + 8
            // As wide as the bubble, and wider when a row's words need it, up to the chat's width less its margins.
            let margin = isMine ? cellWidth - m.bubbleFrame.maxX : m.bubbleFrame.minX
            let widest = cellWidth - margin * 2
            let width = min(max(m.bubbleFrame.width, 260, BotButtonsView.neededWidth(rows)), widest)
            let x = isMine ? m.bubbleFrame.maxX - width : m.bubbleFrame.minX
            let height = BotButtonsView.height(rows: BotButtonsView.shownRows(rows))
            m.keyboardFrame = CGRect(x: x, y: top, width: width, height: height)
            m.cellHeight = max(m.cellHeight, top + height + 4)
        }
        return m
    }

    /// The widest a bubble may be: three quarters of the row beside the selection circle.
    static func maxBubbleWidth(_ cellWidth: CGFloat) -> CGFloat { (cellWidth - selectionOffset) * 0.75 }

    /// The reactions under a bubble from `y` on, `inset` from its edge on the sender's side, in as many rows as they need
    /// within the widest bubble; returns the row's height with them.
    private static func placeReactions(_ reactions: [ReactionSummary], into m: inout ChatCellMeasurement, at y: CGFloat, inset: CGFloat, isMine: Bool, cellWidth: CGFloat) -> CGFloat {
        m.reactionsMaxWidth = maxBubbleWidth(cellWidth)
        let chips = ChatReactionChip.layout(reactions, maxWidth: m.reactionsMaxWidth, trailing: isMine)
        m.reactionFrames = chips.frames
        m.reactionsFrame = CGRect(x: isMine ? m.bubbleFrame.maxX - chips.size.width - inset : m.bubbleFrame.minX + inset, y: y,
                                  width: chips.size.width + 8, height: chips.size.height)
        return y + chips.size.height + 4
    }

    private static func measureContent(
        message: any ChatMessageProtocol,
        isMine: Bool,
        grouping: MessageGrouping,
        isGroup: Bool,
        replyInfo: ChatReplyInfo?,
        cellWidth: CGFloat,
        isSelectionActive: Bool
    ) -> ChatCellMeasurement {
        let isVoice = message.attachmentType == .voice
        let isVideoCircle = message.attachmentType == .videoCircle
        let isVideoType = message.attachmentType == .video
        let isFile = message.attachmentType == .file
        let hasAttachment = message.attachmentUrl != nil && !isVoice && !isVideoCircle && !isFile

        // Signal: ALWAYS reserve 32pt so text wrapping doesn't change on selection toggle
        // Only bubbleX shifts for incoming when selection is active
        // Pairx: and by the avatar column in a group.
        let selectionInset: CGFloat = (isSelectionActive ? selectionOffset : 0) + (isGroup && !isMine ? groupAvatarColumn : 0)

        // Video circle: completely different layout
        if isVideoCircle {
            return measureVideoCircle(message: message, isMine: isMine, isGroup: isGroup, cellWidth: cellWidth, selectionInset: selectionInset)
        }

        // Call bubble: custom compact layout
        if message.attachmentType == .call {
            return measureCall(message: message, isMine: isMine, grouping: grouping, cellWidth: cellWidth, selectionInset: selectionInset)
        }

        // Big emoji: no bubble, large font (1-3 emoji only, no attachments/reply/forward)
        if !isVoice && !isFile && !hasAttachment && message.forwardSenderName == nil && replyInfo == nil,
           let emojiCount = emojiOnlyCount(message.text) {
            return measureBigEmoji(
                message: message, isMine: isMine, isGroup: isGroup,
                grouping: grouping, cellWidth: cellWidth, emojiCount: emojiCount,
                selectionInset: selectionInset
            )
        }

        // Signal: ALWAYS reduce max bubble width by selectionOffset so text never reflows
        let maxBubbleW = (cellWidth - selectionOffset) * 0.75
        let maxContentW = maxBubbleW - padH * 2

        let via = (message as? MessageData)?.viaBot
        let showName = isGroup && !isMine && grouping.isFirstInGroup && message.chatSenderName != nil
        let showSender = showName || via != nil
        let showReply = replyInfo != nil
        let showForward = message.forwardSenderName != nil
        let showForwardText = showForward && message.forwardText != nil
        let showImage = hasAttachment
        let showText = !isVoice && !message.text.isEmpty && message.forwardSenderName == nil

        var contentWidth: CGFloat = 0
        var y: CGFloat = padTop
        var m = ChatCellMeasurement(
            cellHeight: 0,
            bubbleFrame: .zero,
            cornerRadii: (0, 0, 0, 0)
        )

        // 1. Sender
        if showSender {
            let name = [showName ? message.chatSenderName : nil, via.map { Strings.Bots.via($0) }].compactMap { $0 }.joined(separator: " ")
            let sz = measureText(name, font: senderFont, maxWidth: max(1, maxContentW), maxLines: 1)
            m.senderFrame = CGRect(x: padH, y: y, width: sz.width, height: sz.height)
            contentWidth = max(contentWidth, sz.width)
            y += sz.height + vSpacing
        }

        // 2. Reply
        if showReply, let reply = replyInfo {
            let barW: CGFloat = 3
            let barGap: CGFloat = 8
            let replyMaxW = maxContentW - barW - barGap

            // Pairx: a quote keeps room for its mark at the top right and runs to `quoteLines`.
            let markW: CGFloat = reply.quote ? 14 : 0
            let senderSz = measureText(reply.title, font: replySenderFont, maxWidth: replyMaxW - markW, maxLines: 1)
            let textSz = measureText(reply.text, font: replyLabelFont, maxWidth: replyMaxW - markW, maxLines: reply.quote ? quoteLines : 1)

            let replyH = senderSz.height + 2 + textSz.height
            let replyW = barW + barGap + max(senderSz.width, textSz.width) + markW
            m.replyQuoteIconFrame = reply.quote ? CGRect(x: replyW - 12, y: 0, width: 12, height: 12) : nil

            m.replyBarFrame = CGRect(x: 0, y: 0, width: barW, height: replyH)
            m.replySenderFrame = CGRect(x: barW + barGap, y: 0, width: senderSz.width, height: senderSz.height)
            m.replyTextFrame = CGRect(x: barW + barGap, y: senderSz.height + 2, width: textSz.width, height: textSz.height)
            m.replyFrame = CGRect(x: padH, y: y, width: replyW, height: replyH)

            contentWidth = max(contentWidth, replyW)
            y += replyH + vSpacing
        }

        // 3. Forward
        if showForward, let fwdName = message.forwardSenderName {
            let headerText = L10n.chat.forwardedFrom(fwdName)
            let iconW: CGFloat = 12
            let iconGap: CGFloat = 4
            let headerSz = measureText(headerText, font: forwardFont, maxWidth: maxContentW - iconW - iconGap, maxLines: 1)

            var fwdW = iconW + iconGap + headerSz.width
            var fwdH = headerSz.height

            m.forwardIconFrame = CGRect(x: 0, y: (headerSz.height - 12) / 2, width: iconW, height: 12)
            m.forwardHeaderFrame = CGRect(x: iconW + iconGap, y: 0, width: headerSz.width, height: headerSz.height)

            if showForwardText, let fwdText = message.forwardText {
                let fwdTextSz = measureFormatted(fwdText, entities: message.forwardEntities, font: textFont, maxWidth: maxContentW, preview: true)
                m.forwardTextFrame = CGRect(x: 0, y: headerSz.height + 4, width: fwdTextSz.width, height: fwdTextSz.height)
                fwdW = max(fwdW, fwdTextSz.width)
                fwdH += 4 + fwdTextSz.height
            }

            m.forwardFrame = CGRect(x: padH, y: y, width: fwdW, height: fwdH)
            contentWidth = max(contentWidth, fwdW)
            y += fwdH + vSpacing
        }

        // 4. Voice message
        if isVoice {
            let btnX = padH
            let waveX = btnX + voiceBtnSize + 8
            let voiceContentW = voiceBtnSize + 8 + voiceWaveW

            let transcribeBtnSize: CGFloat = 28

            m.voicePlayBtnFrame = CGRect(x: btnX, y: y, width: voiceBtnSize, height: voiceBtnSize)
            m.voiceWaveformFrame = CGRect(x: waveX, y: y + (voiceBtnSize - voiceWaveH) / 2, width: voiceWaveW, height: voiceWaveH)
            m.voiceTranscribeBtnFrame = CGRect(x: waveX + voiceWaveW + 6, y: y + (voiceBtnSize - transcribeBtnSize) / 2, width: transcribeBtnSize, height: transcribeBtnSize)

            contentWidth = max(contentWidth, voiceContentW + 6 + transcribeBtnSize)
            y += voiceBtnSize + 2

            // Duration
            let durText = formatDurationStatic(message.duration ?? 0)
            let durSz = measureText(durText, font: voiceDurFont, maxWidth: 100, maxLines: 1)
            m.voiceDurationFrame = CGRect(x: padH + voiceBtnSize + 8, y: y, width: durSz.width, height: durSz.height)
            y += durSz.height + vSpacing

            // Pairx: the text the device heard, under the duration (ChatTranscript.swift).
            if message.id > 0, let shown = TranscriptionService.shared.shown(message.id) {
                let size = ChatTranscriptView.size(for: shown, width: maxContentW)
                m.voiceTranscriptionFrame = CGRect(x: padH, y: y, width: size.width, height: size.height)
                contentWidth = max(contentWidth, size.width)
                y += size.height + vSpacing
            }
        }
        // 4b. File attachment (icon + name + size)
        else if isFile {
            let iconSz = fileIconSize
            let iconGap: CGFloat = 10
            let textMaxW = maxContentW - iconSz - iconGap

            let name = message.fileName ?? L10n.chat.document
            let nameSz = measureText(name, font: fileNameFont, maxWidth: textMaxW, maxLines: 2)

            var fileH = nameSz.height
            var sizeStr: String?
            if let fs = message.fileSize, fs > 0 {
                sizeStr = ByteCountFormatter.string(fromByteCount: fs, countStyle: .file)
            }
            let sizeSz: CGSize
            if let s = sizeStr {
                // A big file's line also says how much has gone and how long is left: its place is ready, and the bubble
                // does not change under the count.
                let words = (message.fileSize ?? 0) >= TransferMeter.fromBytes
                    ? TransferText.longest(total: message.fileSize ?? 0) { transferWidth($0, font: fileSizeFont) <= textMaxW } : s
                let plain = measureText(s, font: fileSizeFont, maxWidth: textMaxW, maxLines: 1)
                sizeSz = CGSize(width: max(plain.width, measureText(words, font: fileSizeFont, maxWidth: textMaxW, maxLines: 1).width), height: plain.height)
                fileH += 2 + sizeSz.height
            } else {
                sizeSz = .zero
            }

            fileH = max(fileH, iconSz)
            let fileW = iconSz + iconGap + max(nameSz.width, sizeSz.width)

            let iconY = y + (fileH - iconSz) / 2
            m.fileIconFrame = CGRect(x: padH, y: iconY, width: iconSz, height: iconSz)

            let nameY = y + (fileH - nameSz.height - (sizeStr != nil ? 2 + sizeSz.height : 0)) / 2
            m.fileNameFrame = CGRect(x: padH + iconSz + iconGap, y: nameY, width: nameSz.width, height: nameSz.height)

            if sizeStr != nil {
                m.fileSizeFrame = CGRect(x: padH + iconSz + iconGap, y: nameY + nameSz.height + 2, width: sizeSz.width, height: sizeSz.height)
            }

            contentWidth = max(contentWidth, fileW)
            y += fileH + vSpacing
        }
        // 5. Image (Signal-style: aspect-fit, no cropping, clamped ratio)
        else if showImage {
            let imgMaxW: CGFloat = maxBubbleW          // 75% of cell width
            let imgMaxH: CGFloat = maxBubbleW * 1.5    // max height = 1.5× width (Signal ~1.5:1 ratio)
            let imgMinW: CGFloat = 150
            let imgMinH: CGFloat = 74
            let imgY = showSender || showReply || showForward ? y : 0

            var imgW = imgMaxW
            var imgH = imageHeight   // default when dimensions unknown

            // 1. Server-provided dimensions (Signal-style, always available for new uploads)
            let cacheKey = AttachmentCacheKey.dimensions(message.attachmentThumbUrl ?? message.attachmentUrl ?? "")
            // Pairx: an album is a mosaic across the bubble's width (AlbumLayout).
            if !message.albumTiles.isEmpty {
                let mosaic = AlbumLayout.layout(message.albumTiles.map(albumTileSize), width: imgMaxW, maxHeight: imgMaxW * 1.25)
                imgW = mosaic.size.width
                imgH = mosaic.size.height
                m.albumFrames = mosaic.frames
            }
            else if let w = message.attachmentWidth, let h = message.attachmentHeight, w > 0, h > 0 {
                let fitted = aspectFit(CGFloat(w), CGFloat(h), maxW: imgMaxW, maxH: imgMaxH)
                imgW = fitted.w
                imgH = fitted.h
            }
            // 2. Local size cache (persisted across sessions)
            else if let size = imageSizeCache[cacheKey], size.width > 0, size.height > 0 {
                let fitted = aspectFit(size.width, size.height, maxW: imgMaxW, maxH: imgMaxH)
                imgW = fitted.w
                imgH = fitted.h
            } else if let urlStr = message.attachmentThumbUrl ?? message.attachmentUrl,
                      let url = URL(string: urlStr, relativeTo: PairxChatMedia.baseURL),
                      let cached = ImageCache.shared.getFromMemory(url.absoluteString),
                      cached.size.width > 0, cached.size.height > 0 {
                let fitted = aspectFit(cached.size.width, cached.size.height, maxW: imgMaxW, maxH: imgMaxH)
                imgW = fitted.w
                imgH = fitted.h
                // Populate size cache for future lookups
                imageSizeCache[cacheKey] = cached.size
            }

            imgW = max(imgW, imgMinW)
            imgH = max(imgH, imgMinH)

            // Pairx: a narrow photo under a wider caption, sender or reply grows to the bubble's width, instead of leaving an empty strip at its right. It keeps its proportions up to the height
            // limit; past it the picture is cropped (the image view fills its frame).
            if message.albumTiles.isEmpty {
                var others = contentWidth
                if showText {
                    others = max(others, measureFormatted(message.text, entities: message.entities, font: textFont, maxWidth: maxContentW).width)
                }
                let wanted = min(others + padH * 2, maxBubbleW)
                if wanted > imgW + 0.5 {
                    imgH = max(imgMinH, min(floor(imgH * wanted / imgW), imgMaxH))
                    imgW = wanted
                }
            }

            m.imageFrame = CGRect(x: 0, y: imgY, width: imgW, height: imgH)
            contentWidth = max(contentWidth, imgW - padH * 2)
            if imgY == 0 { y = imgH + vSpacing } else { y += imgH + vSpacing }
        }

        // 6. Text
        if showText {
            let fullSz = measureFormatted(message.text, entities: message.entities, font: textFont, maxWidth: maxContentW)
            let collapsedSz = measureFormatted(message.text, entities: message.entities, font: textFont, maxWidth: maxContentW, maxLines: maxCollapsedTextLines)
            let isExpanded = expandedMessageIds.contains(message.id)
            let shouldCollapse = !isExpanded && fullSz.height > collapsedSz.height + 8

            let isLongMessage = fullSz.height > collapsedSz.height + 8

            if shouldCollapse {
                m.isTextCollapsed = true
                m.textFrame = CGRect(x: padH, y: y, width: fullSz.width, height: collapsedSz.height)
                contentWidth = max(contentWidth, fullSz.width)
                y += collapsedSz.height

                // Gradient overlay (last gradientHeight of text)
                let gradY = y - gradientHeight
                // As wide as the words: the widest a text may be reached past a narrower bubble's edge.
                m.textGradientFrame = CGRect(x: padH, y: gradY, width: fullSz.width, height: gradientHeight)

                // "More" button
                let moreSz = measureText(L10n.chat.more, font: .systemFont(ofSize: 13, weight: .medium), maxWidth: 100, maxLines: 1)
                m.moreButtonFrame = CGRect(x: padH, y: y + 2, width: moreSz.width + 8, height: moreButtonHeight)
                y += 2 + moreButtonHeight + vSpacing
            } else {
                m.textFrame = CGRect(x: padH, y: y, width: fullSz.width, height: fullSz.height)
                contentWidth = max(contentWidth, fullSz.width)
                y += fullSz.height

                // "Collapse" button for expanded long messages
                if isLongMessage && isExpanded {
                    let collapseSz = measureText(L10n.chat.collapse, font: .systemFont(ofSize: 13, weight: .medium), maxWidth: 100, maxLines: 1)
                    m.moreButtonFrame = CGRect(x: padH, y: y + 2, width: collapseSz.width + 8, height: moreButtonHeight)
                    y += 2 + moreButtonHeight
                }
                y += vSpacing
            }
        }

        // 6b. Link preview: Pairx: the card the server fetched, measured as configureLinkPreview shows it.
        if !isVoice && !isFile && !showImage,
           let preview = message.linkPreviewData,
           preview.success, let title = preview.title ?? preview.siteName {

            let barW = linkPreviewBarW
            let barGap: CGFloat = 8
            let textAreaW = maxContentW - barW - barGap
            let hasImage = preview.image != nil && !preview.image!.isEmpty
            let imgSize = linkPreviewImageSize
            let titleMaxW = hasImage ? textAreaW - imgSize - 8 : textAreaW

            // Site name
            let siteName = preview.siteName ?? {
                guard let u = preview.url, let c = URLComponents(string: u) else { return nil }
                return c.host?.replacingOccurrences(of: "www.", with: "")
            }()
            var innerY: CGFloat = 0
            var innerW: CGFloat = 0

            if let siteName {
                let siteSz = measureText(siteName, font: linkSiteFont, maxWidth: titleMaxW, maxLines: 1)
                m.linkPreviewSiteFrame = CGRect(x: barW + barGap, y: innerY, width: siteSz.width, height: siteSz.height)
                innerW = max(innerW, siteSz.width)
                innerY += siteSz.height + 2
            }

            let titleSz = measureText(title, font: linkTitleFont, maxWidth: titleMaxW, maxLines: 2)
            m.linkPreviewTitleFrame = CGRect(x: barW + barGap, y: innerY, width: titleSz.width, height: titleSz.height)
            innerW = max(innerW, titleSz.width)
            innerY += titleSz.height

            // Description (up to 3 lines, Telegram-style)
            if let desc = preview.description, !desc.isEmpty {
                let descSz = measureText(desc, font: linkDescFont, maxWidth: titleMaxW, maxLines: 3)
                m.linkPreviewDescFrame = CGRect(x: barW + barGap, y: innerY + 2, width: descSz.width, height: descSz.height)
                innerW = max(innerW, descSz.width)
                innerY += 2 + descSz.height
            }

            // Image thumbnail (far right of preview area)
            let previewH: CGFloat
            let previewW: CGFloat
            if hasImage {
                // Place image at the right edge, text on the left
                let totalW = barW + barGap + titleMaxW + 8 + imgSize
                let imgX = totalW - imgSize
                m.linkPreviewImageFrame = CGRect(x: imgX, y: 0, width: imgSize, height: imgSize)
                previewH = max(innerY, imgSize)
                previewW = totalW
            } else {
                previewH = innerY
                previewW = barW + barGap + innerW
            }

            // Accent bar
            m.linkPreviewBarFrame = CGRect(x: 0, y: 0, width: barW, height: previewH)
            m.linkPreviewFrame = CGRect(x: padH, y: y, width: previewW, height: previewH)
            contentWidth = max(contentWidth, previewW)
            y += previewH + vSpacing
        }

        // 7. Meta row
        let isImageOnly = showImage && !showText && !showForward
        let timeText = Date(isoString: message.createdAt)?.timeOnly ?? "00:00"
        let timeSz = measureText(timeText, font: metaFont, maxWidth: 100, maxLines: 1)

        if isImageOnly, let imgFrame = m.imageFrame {
            // Overlay pill on image (no separate meta row)
            // Pill padding: top 2, left 7, bottom 2, right 7
            let pillPadH: CGFloat = 7
            let pillPadV: CGFloat = 2
            // The ticks in the same 18×13 box as under a text (readCheckFrame), so one or two look alike everywhere:
            // a square 11 pt box shrank the pair to half and drew one tick unlike two.
            let marked = message.marked(mine: isMine)
            let checkW: CGFloat = marked ? 18 : 0
            let checkH: CGFloat = 13
            let checkGap: CGFloat = marked ? 4 : 0

            let pillContentW = timeSz.width + checkGap + checkW
            let pillW = pillPadH + pillContentW + pillPadH
            let pillH = pillPadV + timeSz.height + pillPadV

            // Position: 6pt from right edge, 6pt from bottom edge of image
            let pillX = imgFrame.width - pillW - 6
            let pillY = imgFrame.height - pillH - 6

            m.imageOverlayPillFrame = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
            m.imageOverlayTimeFrame = CGRect(x: pillPadH, y: pillPadV, width: timeSz.width, height: timeSz.height)

            if isMine {
                m.imageOverlayCheckFrame = CGRect(
                    x: pillPadH + timeSz.width + checkGap,
                    y: (pillH - checkH) / 2,
                    width: checkW, height: checkH
                )
            }

            // Bubble width = image width (image is edge-to-edge)
            let bubbleW = imgFrame.width

            // No separate meta row — bubble ends right after image
            // Trim trailing vSpacing from image
            if imgFrame.minY == 0 {
                y = imgFrame.height
            } else {
                y = imgFrame.maxY
            }
            // No bottom padding for image-only — image is edge-to-edge

            let bubbleH = y

            // Bubble position — Signal: incoming shifts right by selectionInset
            let topMargin: CGFloat = grouping.isFirstInGroup ? 12 : 2
            let bubbleX: CGFloat = isMine
                ? (cellWidth - bubbleW - cellMarginH)
                : (cellMarginH + selectionInset)
            m.bubbleFrame = CGRect(x: bubbleX, y: topMargin, width: bubbleW, height: bubbleH)

            var cellH = topMargin + bubbleH + 1

            // Messages: a photo alone is a plain rounded card, without a tail.
            m.cornerRadii = (bubbleRadius, bubbleRadius, bubbleRadius, bubbleRadius)

            // Reactions
            if !message.reactions.isEmpty {
                // Signal: 7pt overlap
                cellH = placeReactions(message.reactions, into: &m, at: m.bubbleFrame.maxY - 7, inset: 8, isMine: isMine, cellWidth: cellWidth)
            }

            m.cellHeight = cellH
            return m
        }

        // Normal meta (time + check + edited + pin)
        // Signal: hide footer for middle messages in a group
        if grouping.showFooter {
            var metaX: CGFloat = 0
            let metaItemH: CGFloat = metaHeight

            if message.isPinned {
                m.pinIconFrame = CGRect(x: metaX, y: (metaItemH - 12) / 2, width: 12, height: 12)
                metaX += 12 + 2
            }
            if let note = message.metaNote {
                let sz = measureText(note, font: metaFont, maxWidth: 160, maxLines: 1)
                m.editedFrame = CGRect(x: metaX, y: (metaItemH - sz.height) / 2, width: sz.width, height: sz.height)
                metaX += sz.width + 2
            }

            m.timeFrame = CGRect(x: metaX, y: (metaItemH - timeSz.height) / 2, width: timeSz.width, height: timeSz.height)
            metaX += timeSz.width

            if message.marked(mine: isMine) {
                metaX += 2
                m.readCheckFrame = CGRect(x: metaX, y: (metaItemH - 13) / 2, width: 18, height: 13)
                metaX += 18
            }

            let metaW = metaX
            // As in Messages, a bubble is only as tall as its words: the time and ticks stand at the end of the last
            // line when they fit there, and take a row of their own only when they do not.
            var inline = false
            if let text = m.textFrame, !m.isTextCollapsed, m.moreButtonFrame == nil, m.linkPreviewFrame == nil {
                let last = lastLineWidth(message.text, entities: message.entities, font: textFont, maxWidth: maxContentW)
                if last + inlineMetaGap + metaW <= maxContentW {
                    inline = true
                    contentWidth = max(contentWidth, last + inlineMetaGap + metaW)
                    y = text.maxY + 1 - metaItemH
                }
            }
            contentWidth = max(contentWidth, metaW)
            let bubbleW = max(min(contentWidth + padH * 2, maxBubbleW), 44)

            let metaOriginX = bubbleW - padH - metaW
            let metaOriginY = y
            if var f = m.pinIconFrame { f.origin.x += metaOriginX; f.origin.y += metaOriginY; m.pinIconFrame = f }
            if var f = m.editedFrame { f.origin.x += metaOriginX; f.origin.y += metaOriginY; m.editedFrame = f }
            m.timeFrame.origin.x += metaOriginX
            m.timeFrame.origin.y += metaOriginY
            if var f = m.readCheckFrame { f.origin.x += metaOriginX; f.origin.y += metaOriginY; m.readCheckFrame = f }
            m.metaFrame = CGRect(x: metaOriginX, y: metaOriginY, width: metaW, height: metaItemH)

            y += metaItemH + padBot
        } else {
            y += padBot // just bottom padding, no footer
        }

        let bubbleW = max(min(contentWidth + padH * 2, maxBubbleW), 44)
        let bubbleH = y

        // Bubble position — Signal: incoming shifts right by selectionInset when selection active
        let topMargin: CGFloat = grouping.isFirstInGroup ? 12 : 2 // Signal: 12pt between groups, 2pt compact
        let bubbleX: CGFloat = isMine
            ? (cellWidth - bubbleW - cellMarginH)
            : (cellMarginH + selectionInset)
        m.bubbleFrame = CGRect(x: bubbleX, y: topMargin, width: bubbleW, height: bubbleH)

        var cellH = topMargin + bubbleH + 1

        // Messages: every bubble of a run is round all over; the last one has the tail on the sender's side.
        m.cornerRadii = (bubbleRadius, bubbleRadius, bubbleRadius, bubbleRadius)
        if grouping.isLastInGroup { m.tail = isMine ? .right : .left }

        // Reactions — positioned below the bubble with slight overlap, clear of the tail.
        if !message.reactions.isEmpty {
            // Signal: 7pt overlap
            cellH = placeReactions(message.reactions, into: &m, at: m.bubbleFrame.maxY - 7, inset: reactionInset(m.tail), isMine: isMine, cellWidth: cellWidth)
        }

        m.cellHeight = cellH
        return m
    }

    // MARK: - Big Emoji Measurement

    private static func measureBigEmoji(
        message: any ChatMessageProtocol,
        isMine: Bool,
        isGroup: Bool,
        grouping: MessageGrouping,
        cellWidth: CGFloat,
        emojiCount: Int,
        selectionInset: CGFloat = 0
    ) -> ChatCellMeasurement {
        var m = ChatCellMeasurement(
            cellHeight: 0,
            bubbleFrame: .zero,
            cornerRadii: (0, 0, 0, 0)
        )
        m.isBigEmojiLayout = true
        m.bigEmojiFont = bigEmojiFont(for: emojiCount)

        let font = m.bigEmojiFont!
        let maxW = (cellWidth - selectionOffset) * 0.75
        let topMargin: CGFloat = grouping.isFirstInGroup ? 12 : 2

        // Measure emoji text
        let textSz = measureText(message.text, font: font, maxWidth: maxW)
        var y: CGFloat = 4 // small top padding
        m.textFrame = CGRect(x: padH, y: y, width: textSz.width, height: textSz.height)
        y += textSz.height + 2

        // Meta row (time + check)
        var metaX: CGFloat = 0
        let metaItemH: CGFloat = metaHeight

        if message.isPinned {
            m.pinIconFrame = CGRect(x: metaX, y: (metaItemH - 12) / 2, width: 12, height: 12)
            metaX += 12 + 2
        }
        if let note = message.metaNote {
            let sz = measureText(note, font: metaFont, maxWidth: 160, maxLines: 1)
            m.editedFrame = CGRect(x: metaX, y: (metaItemH - sz.height) / 2, width: sz.width, height: sz.height)
            metaX += sz.width + 2
        }

        let timeText = Date(isoString: message.createdAt)?.timeOnly ?? "00:00"
        let timeSz = measureText(timeText, font: metaFont, maxWidth: 100, maxLines: 1)
        m.timeFrame = CGRect(x: metaX, y: (metaItemH - timeSz.height) / 2, width: timeSz.width, height: timeSz.height)
        metaX += timeSz.width

        if message.marked(mine: isMine) {
            metaX += 2
            m.readCheckFrame = CGRect(x: metaX, y: (metaItemH - 13) / 2, width: 18, height: 13)
            metaX += 18
        }

        let metaW = metaX
        let contentW = max(textSz.width + padH * 2, metaW + padH * 2)
        let bubbleW = min(contentW, maxW)

        // Right-align meta
        let metaOriginX = bubbleW - padH - metaW
        let metaOriginY = y
        if var f = m.pinIconFrame { f.origin.x += metaOriginX; f.origin.y += metaOriginY; m.pinIconFrame = f }
        if var f = m.editedFrame { f.origin.x += metaOriginX; f.origin.y += metaOriginY; m.editedFrame = f }
        m.timeFrame.origin.x += metaOriginX
        m.timeFrame.origin.y += metaOriginY
        if var f = m.readCheckFrame { f.origin.x += metaOriginX; f.origin.y += metaOriginY; m.readCheckFrame = f }
        m.metaFrame = CGRect(x: metaOriginX, y: metaOriginY, width: metaW, height: metaItemH)

        y += metaItemH + 4
        let bubbleH = y

        let bubbleX: CGFloat = isMine
            ? (cellWidth - bubbleW - cellMarginH)
            : (cellMarginH + selectionInset)
        m.bubbleFrame = CGRect(x: bubbleX, y: topMargin, width: bubbleW, height: bubbleH)

        var cellH = topMargin + bubbleH + 1

        // Reactions
        if !message.reactions.isEmpty {
            // Signal: 7pt overlap
            cellH = placeReactions(message.reactions, into: &m, at: m.bubbleFrame.maxY - 7, inset: 8, isMine: isMine, cellWidth: cellWidth)
        }

        m.cellHeight = cellH
        return m
    }

    // MARK: - Call Measurement

    private static func measureCall(
        message: any ChatMessageProtocol,
        isMine: Bool,
        grouping: MessageGrouping,
        cellWidth: CGFloat,
        selectionInset: CGFloat = 0
    ) -> ChatCellMeasurement {
        // Layout: [icon 20] 6 [title + duration] flex [callBtn 32] | meta row
        let iconW: CGFloat = 20
        let btnW: CGFloat = 32
        let hPad: CGFloat = 12
        let vPad: CGFloat = 10
        let gap: CGFloat = 6
        // The time grows with the text size setting.
        let metaH = max(16, metaFont.lineHeight.rounded(.up))

        // Pairx: wide enough for «Пропущенный видеозвонок» on one line; a narrow phone wraps it to a second.
        let maxBubbleW = (cellWidth - selectionOffset) * 0.75
        let textMaxW = maxBubbleW - hPad * 2 - iconW - gap - btnW - gap

        let titleSize = measureText(message.text, font: callTitleFont, maxWidth: textMaxW, maxLines: 2)
        let dur = message.duration ?? 0
        let durText = dur > 0 ? (Int(dur) >= 3600
            ? String(format: "%d:%02d:%02d", Int(dur) / 3600, (Int(dur) % 3600) / 60, Int(dur) % 60)
            : String(format: "%d:%02d", Int(dur) / 60, Int(dur) % 60)) : ""
        let durSize = durText.isEmpty ? CGSize.zero : measureText(durText, font: callDurFont, maxWidth: textMaxW)

        let contentH = titleSize.height + (durSize.height > 0 ? gap - 2 + durSize.height : 0)
        let rowH = max(contentH, btnW) // at least button height
        let bubbleH = vPad + rowH + gap + metaH + vPad - 2
        let bubbleW = min(maxBubbleW, hPad + iconW + gap + max(titleSize.width, durSize.width) + gap + btnW + hPad)

        let bubbleX = isMine
            ? cellWidth - bubbleW - cellMarginH
            : cellMarginH + selectionInset

        let topSpacing: CGFloat = grouping.isFirstInGroup ? 6 : 2

        var m = ChatCellMeasurement(
            cellHeight: topSpacing + bubbleH + 2,
            bubbleFrame: CGRect(x: bubbleX, y: topSpacing, width: bubbleW, height: bubbleH),
            cornerRadii: (tl: bubbleRadius, tr: bubbleRadius, bl: bubbleRadius, br: bubbleRadius)
        )
        if grouping.isLastInGroup { m.tail = isMine ? .right : .left }

        // Frames relative to bubble
        let iconY = vPad + (rowH - iconW) / 2
        m.callIconFrame = CGRect(x: hPad, y: iconY, width: iconW, height: iconW)

        let textX = hPad + iconW + gap
        // On the line of the arrow and the button: a call without a length has one line, which hung at the row's top.
        let textY = vPad + (rowH - contentH) / 2
        m.callTitleFrame = CGRect(x: textX, y: textY, width: titleSize.width, height: titleSize.height)

        if durSize.height > 0 {
            m.callDurationFrame = CGRect(x: textX, y: textY + titleSize.height + gap - 2, width: durSize.width, height: durSize.height)
        }

        m.callButtonFrame = CGRect(x: bubbleW - hPad - btnW, y: vPad + (rowH - btnW) / 2, width: btnW, height: btnW)

        // Meta row
        // The time as it is shown, as the other bubbles measure it: «00:00» is narrower than «04:37», which then ended in «…».
        let timeText = Date(isoString: message.createdAt)?.timeOnly ?? "00:00"
        let timeSize = measureText(timeText, font: metaFont, maxWidth: 100, maxLines: 1)
        let checkW: CGFloat = isMine ? 18 : 0
        let metaW = timeSize.width + (isMine ? 4 + checkW : 0)
        let metaX = bubbleW - hPad - metaW
        let metaY = bubbleH - vPad - metaH + 2
        m.timeFrame = CGRect(x: metaX, y: metaY, width: timeSize.width, height: timeSize.height)
        if isMine {
            m.readCheckFrame = CGRect(x: metaX + timeSize.width + 4, y: metaY + 1, width: checkW, height: timeSize.height)
        }

        m.isCallLayout = true
        return m
    }

    // MARK: - Video Circle Measurement

    private static func measureVideoCircle(
        message: any ChatMessageProtocol,
        isMine: Bool,
        isGroup: Bool,
        cellWidth: CGFloat,
        selectionInset: CGFloat = 0
    ) -> ChatCellMeasurement {
        var m = ChatCellMeasurement(
            cellHeight: 0,
            bubbleFrame: .zero,
            cornerRadii: (0, 0, 0, 0)
        )
        m.isVideoCircleLayout = true

        let topMargin: CGFloat = 6
        // The large circle fits beside a group's avatar column and the selection circles, inside the screen's margins.
        let s = min(videoCircleSide(expanded: message.id == expandedVideoCircleId, cellWidth: cellWidth),
                    max(videoCircleSize, cellWidth - cellMarginH * 2 - selectionInset))
        let circleX: CGFloat = isMine ? (cellWidth - s - cellMarginH) : (cellMarginH + selectionInset)

        m.videoCircleFrame = CGRect(x: circleX, y: topMargin, width: s, height: s)

        // Duration badge (inside circle, bottom center)
        let durText = formatDurationStatic(message.duration ?? 0)
        let durSz = measureText(durText, font: vcDurFont, maxWidth: 100, maxLines: 1)
        let badgeW = durSz.width + 16 + (message.listenedState == false ? 10 : 0)
        let badgeH: CGFloat = 20
        m.videoCircleDurBadgeFrame = CGRect(x: (s - badgeW) / 2, y: s - badgeH - 8, width: badgeW, height: badgeH)

        // Play icon centered (not stored in measurement, handled in layout)
        m.videoCirclePlayFrame = CGRect(x: (s - 64) / 2, y: (s - 64) / 2, width: 64, height: 64)

        // Meta below circle
        let metaY = topMargin + s + 4
        let metaW: CGFloat = s
        m.videoCircleMetaFrame = CGRect(x: circleX, y: metaY, width: metaW, height: metaHeight)

        var cellH = metaY + metaHeight + 4

        // Reactions
        if !message.reactions.isEmpty {
            // From the circle's left edge on either side; mine, at the screen's right, have the circle's width.
            let reactionsY = topMargin + s - 10
            m.reactionsMaxWidth = isMine ? s - 8 : max(s - 8, maxBubbleWidth(cellWidth))
            let chips = ChatReactionChip.layout(message.reactions, maxWidth: m.reactionsMaxWidth, trailing: false)
            m.reactionFrames = chips.frames
            m.reactionsFrame = CGRect(x: circleX + 8, y: reactionsY, width: s - 16, height: chips.size.height)
            cellH = max(cellH, reactionsY + chips.size.height + 4)
        }

        m.cellHeight = cellH
        return m
    }

    // MARK: - Voice Playback (delegates to AudioPlayerManager)

    @objc private func voicePlayTapped() {
        let mgr = AudioPlayerManager.shared
        if mgr.currentItem?.id == voicePlaybackId {
            mgr.togglePlayback()
        } else {
            guard let url = voiceAudioURL else { return }
            let item = AudioPlayerManager.Item(
                id: voicePlaybackId,
                messageId: voiceMessageId,
                url: url,
                type: .voice,
                duration: voiceTotalDuration,
                waveform: voiceWaveformSamples,
                senderName: "",
                chatTitle: ""
            )
            mgr.play(item: item)
        }
    }

    /// Called by ChatCollectionViewController on a timer to sync UI with global player.
    func syncVoiceWithGlobalPlayback() {
        guard voiceAudioURL != nil else { return }
        let mgr = AudioPlayerManager.shared
        let isThis = mgr.currentItem?.id == voicePlaybackId
        if isThis && mgr.duration > 0 { voiceTotalDuration = mgr.duration }
        let shouldPlay = isThis && mgr.isPlaying

        if shouldPlay != voiceIsPlaying || (!isThis && voiceIsPlaying) {
            voiceIsPlaying = shouldPlay
            let mark = UIImage(systemName: shouldPlay ? "pause.fill" : "play.fill")
            // «Play» turns into «pause» and back through a short dissolve, not between two frames.
            if window != nil, !UIAccessibility.isReduceMotionEnabled {
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.18
                voicePlayBtn.layer.add(fade, forKey: "mark")
            }
            voicePlayBtn.setImage(mark, for: .normal)
        }

        if isThis {
            let progress = voiceTotalDuration > 0 ? mgr.currentTime / voiceTotalDuration : 0
            voiceWaveform.progress = min(progress, 1.0)
            setIfChanged(voiceDurationLabel, formatDuration(mgr.currentTime))
        } else if !voiceIsPlaying {
            voiceWaveform.progress = 0
            setIfChanged(voiceDurationLabel, formatDuration(voiceTotalDuration))
        }
    }

    // MARK: - Video Circle Inline Playback (delegates to AudioPlayerManager)

    @objc private func videoCircleTapped() {
        let mgr = AudioPlayerManager.shared
        if mgr.currentItem?.id == vcPlaybackId {
            mgr.togglePlayback()
        } else {
            guard let url = vcVideoURL else { return }
            let item = AudioPlayerManager.Item(
                id: vcPlaybackId,
                messageId: vcMessageId,
                url: url,
                type: .videoCircle,
                duration: vcDuration,
                waveform: [],
                senderName: "",
                chatTitle: ""
            )
            mgr.play(item: item)
        }
    }

    /// Pairx: where the circle is on screen, for the flight of a just-recorded message and for the floating player.
    var videoCircleFrameInWindow: CGRect? {
        guard !videoCircleContainer.isHidden, let window else { return nil }
        return videoCircleContainer.convert(videoCircleContainer.bounds, to: window)
    }

    /// Pairx: the shared player's picture with sound, on top of the silent preview.
    private func attachVideoCircleLayer() {
        guard let player = AudioPlayerManager.shared.avPlayer, vcPlayerView == nil else { return }
        let view = VideoCircleLayerView(frame: videoCircleContainer.bounds)
        view.playerLayer.player = player
        videoCircleContainer.insertSubview(view, aboveSubview: vcPreviewView ?? videoCircleThumbnail)
        vcPlayerView = view
        vcIsPlaying = true
    }

    private func detachVideoCircleLayer() {
        vcPlayerView?.playerLayer.player = nil
        vcPlayerView?.removeFromSuperview()
        vcPlayerView = nil
        vcIsPlaying = false
    }

    /// Pairx: the silent loop Telegram shows while the chat scrolls. The video is fetched once and cached.
    private func requestVideoCirclePreview() {
        guard let url = vcVideoURL, vcMessageId != 0 else { return }
        let id = vcMessageId
        VideoCirclePreviews.shared.request(id, url: url, owner: vcOwner) { [weak self] player in
            guard let self, self.vcMessageId == id, self.vcVideoURL != nil, let player else { return }
            let view = self.vcPreviewView ?? VideoCircleLayerView(frame: self.videoCircleContainer.bounds)
            view.playerLayer.player = player
            if view.superview == nil { self.videoCircleContainer.insertSubview(view, aboveSubview: self.videoCircleThumbnail) }
            self.vcPreviewView = view
            if self.window != nil, !VideoCirclePreviews.shared.suspended { player.play() }
            self.syncVideoCircleWithGlobalPlayback()
        }
        // The demo and a failed server preview leave the circle without a picture: take the first frame.
        if videoCircleThumbnail.image == nil {
            Task { [weak self] in
                guard let file = await VideoCircleLibrary.shared.ahead(for: url), let poster = await VideoCircleLibrary.shared.poster(for: file),
                      let self, self.vcMessageId == id, self.videoCircleThumbnail.image == nil else { return }
                self.videoCircleThumbnail.image = poster
            }
        }
    }

    private func releaseVideoCirclePreview() {
        // The id is forgotten with the loop: a later reuse of this cell must not stop it under another cell.
        if vcMessageId != 0 { VideoCirclePreviews.shared.cancel(vcMessageId, owner: vcOwner); vcMessageId = 0 }
        vcPreviewView?.playerLayer.player = nil
        vcPreviewView?.removeFromSuperview()
        vcPreviewView = nil
    }

    /// The chat was closed, and its rows with it: most were never used again, and their loops stayed for the life of the app.
    deinit {
        let id = vcMessageId, owner = vcOwner
        guard id != 0 else { return }
        Task { @MainActor in VideoCirclePreviews.shared.cancel(id, owner: owner) }
    }
    /// The chat left the screen (a page over it, another tab): its loops rest, and the playback tick starts them again.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { videoCircleDidEndDisplaying() }
    }

    /// A round video in sight: its loop is started again by the playback tick.
    var showsVideoCircle: Bool { vcVideoURL != nil && window != nil }

    /// The cell left the screen; its loop does not have to run until it is back.
    func videoCircleDidEndDisplaying() {
        guard vcVideoURL != nil else { return }
        VideoCirclePreviews.shared.player(vcMessageId)?.pause()
    }

    /// Called by ChatCollectionViewController on a timer to sync video circle UI with global player.
    /// Three looks: a silent loop with a mute badge; the sound playback with a progress ring and the
    /// time left; and a still picture with a play icon when neither runs.
    /// The playback tick's labels: a label given the same text again still lays itself out.
    private func setIfChanged(_ label: UILabel, _ text: String) { if label.text != text { label.text = text } }

    func syncVideoCircleWithGlobalPlayback() {
        guard vcVideoURL != nil else { return }
        let mgr = AudioPlayerManager.shared
        let active = mgr.currentItem?.id == vcPlaybackId
        let preview = VideoCirclePreviews.shared.player(vcMessageId)
        if active {
            preview?.pause()
            if mgr.avPlayer != nil { if !vcIsPlaying { attachVideoCircleLayer() } } else if vcIsPlaying { detachVideoCircleLayer() }
            vcRing.isHidden = false
            vcRing.strokeEnd = CGFloat(mgr.progress)
            setIfChanged(videoCircleDurLabel, formatDuration(max(0, mgr.totalDuration - mgr.currentTime)))
        } else {
            if vcIsPlaying {
                detachVideoCircleLayer()
                // It came to the phone with its playback: from now on it has its loop.
                if vcPreviewView == nil { requestVideoCirclePreview() }
            }
            vcRing.isHidden = true
            if let preview, preview.rate == 0, window != nil, !VideoCirclePreviews.shared.suspended, UIApplication.shared.applicationState == .active { preview.play() }
            setIfChanged(videoCircleDurLabel, formatDuration(vcDuration))
        }
        let moving = active ? vcIsPlaying : vcPreviewView != nil
        vcPreviewView?.isHidden = active && vcIsPlaying
        videoCirclePlayIcon.isHidden = moving && !(active && !mgr.isPlaying && !mgr.isLoading)
        vcMuteBadge.isHidden = active || vcPreviewView == nil
    }

    // MARK: - Image Loading

    /// The photo asked for again after a failure: by a tap, or by the chat once the connection is back.
    func retryImage() {
        guard let url = failedImageURL ?? awaitedURL else { return }
        imageLoadTask?.cancel()
        guard failedImageURL != nil else { loadImage(url: url); return }
        imagePlaceholder.startAnimating()
        loadImage(url: url)
    }
    // MARK: Ahead of the tap

    /// Fetches what the bubble may have before it is tapped (MediaAutoload): its video, whole or its beginning, or its file.
    private func loadAhead() {
        resting = false
        videoWarming?.cancel(); videoWarming = nil
        if !albumView.isHidden { albumView.loadAhead(); return }
        if isVideoMsg, messageId >= 0 { videoWarming = displayURL.flatMap { VideoStream.warm($0.absoluteURL) } }
        if let fileAhead { AttachmentStore.shared.loadAhead(fileAhead.url, name: fileAhead.name, size: fileAhead.size) }
    }
    /// The row left the screen: what it fetched ahead stops, and goes on when it is back (`wake`).
    func rest() {
        resting = true
        videoWarming?.cancel(); videoWarming = nil
        albumView.rest()
        if let fileAhead { AttachmentStore.shared.letGo(fileAhead.url) }
    }
    func wake() { if resting { loadAhead() } }
    /// The rules or the network changed: what is on the screen is decided anew; what may no longer come has stopped by itself.
    func reconsider() {
        guard !resting else { return }
        if !albumView.isHidden { albumView.reconsider() } else if awaitedURL != nil { retryImage() }
        loadAhead()
        showLoadPill()
        if vcVideoURL != nil, vcPreviewView == nil { requestVideoCirclePreview() }
    }

    // MARK: What waits for a tap

    /// The photo of this bubble does not come by itself, and is not here.
    private var photoWaits: Bool {
        guard messageId >= 0, albumView.isHidden, !isVideoMsg, !imageWrapper.isHidden, let displayURL else { return false }
        return !BubblePhoto.comes(displayURL)
    }
    /// The videos of this bubble that do not come whole by themselves and are not here.
    private var videosLeft: [(url: URL, size: Int64?)] {
        guard messageId >= 0, !imageWrapper.isHidden else { return [] }
        var all: [(url: URL, size: Int64?)] = []
        if !albumView.isHidden { for url in albumView.videoURLs { all.append((url: url, size: AttachmentURL.declaredSize(url))) } }
        else if isVideoMsg, let url = displayURL { all.append((url: url, size: videoSize ?? AttachmentURL.declaredSize(url))) }
        return all.filter { video in
            if case .local = AttachmentStore.shared.state(for: video.url) { return false }
            return !MediaAutoload.shared.loads(.video, size: video.size)
        }
    }

    /// The arrow and the size over what waits for a tap. A video plays at once all the same, so its mark stands in the corner; a
    /// photo's stands in the middle of the blurred thumbnail.
    func showLoadPill() {
        let photos: [URL] = albumView.isHidden ? (photoWaits ? [displayURL].compactMap { $0 } : []) : albumView.photosLeft
        let videos = videosLeft
        let shares = videos.compactMap { video -> Double? in
            if case .loading(let share) = AttachmentStore.shared.state(for: video.url) { return share }
            return nil
        }
        if photos.isEmpty, !shares.isEmpty {
            loadPill.show(.loading(shares.reduce(0, +) / Double(shares.count)))
        } else if photos.isEmpty, videos.isEmpty {
            loadPill.show(nil)
        } else {
            loadPill.show(.waiting(photos.compactMap(AttachmentURL.declaredSize).reduce(0, +) + videos.compactMap(\.size).reduce(0, +)))
        }
        loadPillCentred = !photos.isEmpty
        if loadPillCentred, albumView.isHidden { imagePlaceholder.stopAnimating() }
        speakLoadPill()
        setNeedsLayout()
    }
    private func layoutLoadPill() {
        guard !loadPill.isHidden else { return }
        let room = imageWrapper.frame, fit = loadPill.sizeThatFits(CGSize(width: room.width, height: room.height))
        let size = CGSize(width: min(fit.width, room.width - 16), height: fit.height)
        loadPill.frame = loadPillCentred
            ? CGRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height)
            : CGRect(x: room.minX + 8, y: room.maxY - size.height - 8, width: size.width, height: size.height)
    }

    private func loadPillTapped() {
        if case .loading? = loadPill.look { videosLeft.forEach { AttachmentStore.shared.cancel($0.url) }; return }
        loadWaiting()
    }
    /// Loads what the mark stands for: this file, or the whole album.
    private func loadWaiting() {
        let videos = videosLeft
        if !albumView.isHidden { albumView.askPhotos() } else if photoWaits, let displayURL {
            BubblePhoto.ask(displayURL)
            loadingByTap = true
            retryImage()
            imagePlaceholder.startAnimating()
        }
        for video in videos { AttachmentStore.shared.download(video.url, name: Strings.Profile.videoFileName, size: video.size, kind: .videos) }
        showLoadPill()
    }
    /// A tap on a photo that waits loads it instead of opening it. False when none waits here.
    private func loadWaitingPhotos() -> Bool {
        guard albumView.isHidden ? photoWaits : !albumView.photosLeft.isEmpty else { return false }
        loadWaiting()
        return true
    }
    /// A download moved on: `key` names it, nil for all of them.
    func attachmentChanged(_ key: String?) {
        guard !imageWrapper.isHidden, isVideoMsg || !albumView.isHidden else { return }
        let mine: [URL] = albumView.isHidden ? [displayURL].compactMap { $0 } : albumView.videoURLs
        if key == nil || mine.contains(where: { AttachmentStore.shared.key(for: $0) == key }) { showLoadPill() }
    }

    private func imageFailed(_ url: URL) {
        imagePlaceholder.stopAnimating()
        // A video still plays without its picture: its own mark stays.
        guard imageView.image == nil else { return }
        failedImageURL = url
        imageRetryIcon.isHidden = isVideoMsg
        if !isVideoMsg { accessibilityHint = Strings.Chat.tapToRetry }
    }

    /// The thumbnail is in its place: nothing more is on its way, unless the photo was asked for by a tap.
    private func settle() { if !loadingByTap || sharpURL == nil { imagePlaceholder.stopAnimating() } }
    /// The thumbnail of a photo that waits for a tap is shown blurred.
    private func veiled(_ image: UIImage, _ url: URL) -> UIImage {
        sharpURL != nil && photoWaits ? BubblePhoto.veiled(image, key: url.absoluteString) : image
    }

    private func loadImage(url: URL?) {
        guard let url else { return }
        if failedImageURL != nil { accessibilityHint = nil }
        failedImageURL = nil; imageRetryIcon.isHidden = true
        // Check if the full attachment is a GIF (thumbnail URL ends in _thumb.webp, but displayURL ends in .gif)
        let isGif = displayURL?.pathExtension.lowercased() == "gif"
        // For GIFs: load the full animated version, not the static thumbnail
        let loadUrl: URL
        if isGif, let fullUrl = displayURL, BubblePhoto.comes(fullUrl) {
            loadUrl = fullUrl
        } else {
            loadUrl = url
        }
        // A picture already in memory is in the bubble before its first frame: asked for through the task below, it
        // came a frame or two late, and every photo scrolled into view blinked empty under a spinner.
        // The photo already made the bubble's size goes in at once, without its thumbnail first.
        let sharp = sharpURL
        if let sharp, let held = BubblePhoto.held(sharp) {
            imageView.image = held
            imagePlaceholder.stopAnimating()
            return
        }
        if let held = ImageCache.shared.getFromMemory(loadUrl.absoluteString) {
            imageView.image = veiled(held, loadUrl)
            settle()
        }
        let whole = !isVideoMsg && loadUrl == displayURL && messageId >= 0
        let thumbnail = Task { [weak self] in
            if let cached = await ImageCache.shared.get(loadUrl.absoluteString) {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self else { return }
                    let shown = self.veiled(cached, loadUrl)
                    if self.imageView.image !== shown { self.imageView.image = shown }
                    self.settle()
                    Self.cacheImageSize(cached.size, forKey: self.imageCacheKey)
                    self.onImageSizeResolved?(self.messageId)
                }
                return
            }
            do {
                // Without a thumbnail this is the photo itself, for the rules to decide.
                let data = try await (whole ? BubblePhoto.bytes(loadUrl) : PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(loadUrl)).0)
                guard !Task.isCancelled else { return }
                let image: UIImage?
                if isGif {
                    image = UIImage.animatedImage(gifData: data) ?? UIImage(data: data)
                } else if let decoded = UIImage(data: data) {
                    // Decoded off the main thread before it is shown or cached: a lazily decoded photo was decoded on
                    // its first draw, in the middle of a scroll.
                    image = await decoded.byPreparingForDisplay() ?? decoded
                } else {
                    image = nil
                }
                guard !Task.isCancelled else { return }
                guard let image else { await MainActor.run { self?.imageFailed(url) }; return }
                await ImageCache.shared.set(image, for: loadUrl.absoluteString, originalData: isGif ? data : nil)
                await MainActor.run {
                    guard let self else { return }
                    ChatListMotion.develop(self.imageView, self.veiled(image, loadUrl))
                    self.settle()
                    Self.cacheImageSize(image.size, forKey: self.imageCacheKey)
                    self.onImageSizeResolved?(self.messageId)
                }
            } catch is MediaNotLoaded {
                await MainActor.run {
                    guard let self, !Task.isCancelled else { return }
                    self.imagePlaceholder.stopAnimating()
                    self.awaitedURL = url
                }
            } catch {
                Log.image.error("Image download failed: \(error)")
                // Cancelled, the row is another message's already.
                guard !Task.isCancelled else { return }
                await MainActor.run { self?.imageFailed(url) }
            }
        }
        imageLoadTask = Task { [weak self] in
            await withTaskCancellationHandler { await thumbnail.value } onCancel: { thumbnail.cancel() }
            // Then the photo itself: the thumbnail is 320 px, a third of what the bubble draws.
            guard let sharp, !Task.isCancelled else { return }
            await MainActor.run { if let self, self.sharpURL == sharp { self.awaitedURL = url } }
            let photo = await BubblePhoto.await(sharp)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.sharpURL == sharp else { return }
                self.loadingByTap = false
                guard let image = photo else { self.settle(); return }
                self.awaitedURL = nil
                BubblePhoto.sharpen(self.imageView, with: image)
                self.failedImageURL = nil; self.imageRetryIcon.isHidden = true
                self.imagePlaceholder.stopAnimating()
            }
        }
    }

    // MARK: - VoiceOver

    /// What a double tap opens: the content's own tap, as a finger would.
    private var spokenKind: AttachmentType?

    /// The bubble is one VoiceOver element: who, what and when in one phrase, the message menu's actions as its rotor
    /// actions. Its parts (text, time, checks) were read as separate fragments, and the menu was out of reach.
    /// The share (0…1) of this queued message's attachment already sent; nil hides the ring.
    func setUploadProgress(_ value: Double?) {
        if finishingUpload { return }
        guard let value, uploadAnchor != nil else {
            uploadRing.isHidden = true; accessibilityValue = nil
            return
        }
        let first = uploadRing.isHidden
        uploadRing.isHidden = false
        // The ring stands where a video's play button does, and there is nothing to play yet.
        if uploadAnchor == .image { videoPlayIcon.isHidden = true }
        uploadRing.setProgress(value, animated: !first)
        accessibilityValue = Strings.Bubble.uploadProgress(Int((value * 100).rounded()))
        if first { setNeedsLayout() }
    }
    /// How far a big attachment is on its way up or down; nil shows the plain size again.
    func setTransfer(_ reading: TransferMeter.Reading?) {
        guard reading != transfer else { return }
        transfer = reading
        showTransfer()
        if let reading, !uploadRing.isHidden { accessibilityValue = TransferText.line(reading) }
    }
    private func showTransfer() {
        if !fileSizeLabel.isHidden {
            transferPill.isHidden = true
            guard let transfer else { if let fileSizeText, fileSizeLabel.text != fileSizeText { fileSizeLabel.text = fileSizeText }; return }
            fileSizeLabel.text = Self.fitting(transfer, font: fileSizeLabel.font, width: fileSizeLabel.frame.width)
            return
        }
        guard let transfer, uploadAnchor == .image, !finishingUpload, !imageWrapper.isHidden, imageWrapper.frame.width > 40 else { transferPill.isHidden = true; return }
        // In the corner opposite the time, over the picture.
        let font = Self.transferFont
        let text = Self.fitting(transfer, font: font, width: imageWrapper.frame.width - 32)
        let size = Self.transferWidth(text, font: font)
        let height = ceil(font.lineHeight) + 6
        // The text size may have changed since the cell was made.
        transferPill.font = font
        transferPill.text = text
        transferPill.frame = CGRect(x: imageWrapper.frame.minX + 8, y: imageWrapper.frame.minY + 8, width: min(size + 16, imageWrapper.frame.width - 16), height: height)
        transferPill.layer.cornerRadius = height / 2
        transferPill.isHidden = false
    }
    /// Digits of one width: the count does not shake the line.
    private static var transferFont: UIFont { scaled(.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .caption1) }
    private static func transferWidth(_ text: String, font: UIFont) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
    private static func fitting(_ reading: TransferMeter.Reading, font: UIFont, width: CGFloat) -> String {
        TransferText.fitting(reading) { transferWidth($0, font: font) <= width + 1 }
    }
    /// Pairx: a sent file's place on the phone (AttachmentStore), Telegram's way: an arrow while it is not here, the
    /// upload's ring round the icon with a cross to cancel while it comes, the file's own kind once it is here.
    func setDownload(_ state: AttachmentStore.State) {
        guard isFileMsg, !finishingUpload else { return }
        let symbol: String
        // The ring was up for this file, or comes up now: the mark in its middle changes with it, not in one frame.
        var turns = uploadAnchor == .file
        switch state {
        case .loading(let value):
            symbol = "xmark"
            let first = uploadRing.isHidden || uploadAnchor != .file
            uploadAnchor = .file
            uploadRing.isHidden = false
            uploadRing.setProgress(max(0.02, value), animated: !first)
            accessibilityValue = Strings.Bubble.downloadProgress(Int((value * 100).rounded()))
            accessibilityHint = nil
            if first { setNeedsLayout(); turns = true }
        case .remote:
            symbol = "arrow.down.circle.fill"
            if uploadAnchor == .file { uploadRing.dismiss(completed: false); uploadAnchor = nil }
            accessibilityValue = nil; accessibilityHint = Strings.Bubble.downloadHint
        case .local(let file):
            symbol = Self.fileSymbol(file.pathExtension)
            // The file is here: its ring closes and goes out while the cross turns into the file's own mark. Hidden
            // at once, the ring and the cross were gone between two frames, as if the download had been dropped.
            if uploadAnchor == .file { uploadRing.dismiss(completed: true); uploadAnchor = nil }
            accessibilityValue = nil; accessibilityHint = nil
        }
        let cross = symbol == "xmark"
        // The cross keeps its own small size in the ring's middle; the file kinds fill the icon's square as before.
        if turns, window != nil, !UIAccessibility.isReduceMotionEnabled {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            fileIconView.layer.add(fade, forKey: "mark")
        }
        fileIconView.contentMode = cross ? .center : .scaleAspectFit
        fileIconView.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: cross ? 14 : 22, weight: cross ? .bold : .medium))
    }
    /// The kind of a downloaded file by its extension, as the Files app tells them apart.
    static func fileSymbol(_ ext: String) -> String {
        switch ext.lowercased() {
        case "pdf": return "doc.richtext.fill"
        case "zip", "rar", "7z", "tar", "gz": return "doc.zipper"
        case "txt", "md", "rtf", "doc", "docx", "pages", "odt": return "doc.text.fill"
        case "xls", "xlsx", "csv", "numbers", "ods": return "tablecells.fill"
        case "ppt", "pptx", "key", "odp": return "rectangle.on.rectangle.angled.fill"
        case "mp3", "m4a", "wav", "aac", "ogg", "flac": return "music.note"
        case "mp4", "mov", "m4v": return "film.fill"
        case "jpg", "jpeg", "png", "heic", "gif", "webp": return "photo.fill"
        default: return "doc.fill"
        }
    }
    private func layoutUploadRing() {
        guard let uploadAnchor else { return }
        switch uploadAnchor {
        case .image:
            // Ring in the middle of the photo, on a dark disc.
            uploadRing.overMedia = true
            uploadRing.frame = CGRect(x: imageWrapper.frame.midX - 24, y: imageWrapper.frame.midY - 24, width: 48, height: 48)
        case .file:
            uploadRing.overMedia = false
            uploadRing.color = fileIconView.tintColor
            // Close round the icon: wider, it ran into the file's name.
            let side = max(fileIconView.frame.width, fileIconView.frame.height) + 6
            uploadRing.frame = CGRect(x: fileIconView.frame.midX - side / 2, y: fileIconView.frame.midY - side / 2, width: side, height: side)
        case .voice:
            uploadRing.overMedia = false
            uploadRing.color = voicePlayBtn.tintColor
            uploadRing.frame = voicePlayBtn.frame.insetBy(dx: -3, dy: -3)
        }
    }

    func configureAccessibility(label: String, actions: [UIAccessibilityCustomAction], kind: AttachmentType?) {
        isAccessibilityElement = true
        accessibilityLabel = label
        spokenActions = actions
        spokenKind = kind
        accessibilityTraits = kind == nil || kind == .call ? .staticText : .button
        speakLoadPill()
    }
    private var spokenActions: [UIAccessibilityCustomAction] = []
    /// What waits for a tap, for VoiceOver: a photo is loaded by the bubble's own double tap, a video by an action beside its playback.
    private func speakLoadPill() {
        guard case .waiting(let size)? = loadPill.look else {
            accessibilityCustomActions = spokenActions
            if spokeWaiting { accessibilityValue = nil; accessibilityHint = nil; spokeWaiting = false }
            return
        }
        accessibilityCustomActions = [UIAccessibilityCustomAction(name: Strings.Bubble.download) { [weak self] _ in self?.loadPillTapped(); return true }] + spokenActions
        accessibilityValue = size > 0 ? Strings.Bubble.downloadSize(MediaLoadPill.text(size)) : nil
        accessibilityHint = loadPillCentred ? Strings.Bubble.downloadHint : nil
        spokeWaiting = true
    }
    private var spokeWaiting = false

    override func accessibilityActivate() -> Bool {
        switch spokenKind {
        case .voice: voicePlayTapped(); return true
        case .videoCircle: videoCircleTapped(); return true
        case .file: fileTapped(); return true
        case .image, .gif, .video: imageTapped(); return true
        // A plain message (or a queued one, whose tap the chat handles) gets the system's tap.
        default: return false
        }
    }

    @objc private func handleReplyPreviewTap() {
        guard let targetId = replyTargetMessageId else { return }
        if let chat = replyTargetChatId { onReplyElsewhereTap?(chat, targetId); return }
        onReplyPreviewTap?(targetId)
    }

    @objc private func imageTapped() {
        if failedImageURL != nil, !isVideoMsg { retryImage(); return }
        guard let url = displayURL, !loadWaitingPhotos() else { return }
        if isVideoMsg { onVideoTap?(url) } else { onImageTap?(url) }
    }

    @objc private func fileTapped() {
        guard let url = displayURL else { return }
        onFileTap?(url, fileNameLabel.text)
    }

    @objc private func callBackTapped() {
        onCallBack?()
    }

    @objc private func transcribeTapped() {
        guard let target = transcriptTarget else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        TranscriptionService.shared.toggle(messageId: target.id, url: target.url)
    }

    static func doubleCheck(color: UIColor) -> UIImage? {
        // Drawn once for a colour as it resolves here and on the screen (the theme, the contrast, bold text, the scale):
        // every read message of mine had a new picture drawn each time its bubble was set up.
        var known = true
        let key = [UITraitCollection.current, UIScreen.main.traitCollection].map { traits -> String in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            if !color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a) { known = false }
            return "\(r) \(g) \(b) \(a) \(traits.legibilityWeight.rawValue) \(traits.displayScale)"
        }.joined(separator: "|")
        if known, let drawn = doubleChecks[key] { return drawn }
        let config = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        guard let check = UIImage(systemName: "checkmark", withConfiguration: config)?
            .withTintColor(color, renderingMode: .alwaysOriginal) else { return nil }
        let offset: CGFloat = 5
        let size = CGSize(width: check.size.width + offset, height: check.size.height)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            check.draw(at: .zero)
            check.draw(at: CGPoint(x: offset, y: 0))
        }
        if known { doubleChecks[key] = image }
        return image
    }
    private static var doubleChecks: [String: UIImage] = [:]

    /// Pairx: the mark of a message that is still on its way.
    static func clock(color: UIColor) -> UIImage? {
        UIImage(systemName: "clock", withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold))?
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }

    /// Single checkmark image (sent, not yet read). Also exposed for
    /// chat-list preview parity.
    static func singleCheck(color: UIColor) -> UIImage? {
        let config = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        return UIImage(systemName: "checkmark", withConfiguration: config)?
            .withTintColor(color, renderingMode: .alwaysOriginal)
    }

    @objc private func linkPreviewTapped() {
        guard let url = linkPreviewURL else { return }
        // Pairx: the card of an invite, a community or an app opens in the app, as the link in the text does.
        AppLinks.follow(url)
    }

    @objc private func moreTapped() {
        // Toggle expand/collapse
        if Self.expandedMessageIds.contains(messageId) {
            Self.expandedMessageIds.remove(messageId)
        } else {
            Self.expandedMessageIds.insert(messageId)
        }
        onExpandMessage?(messageId)
    }

    // MARK: - Reactions

    private func buildReactions(reactions: [ReactionSummary], theme: AppTheme, accentColor: UIColor) {
        reactionEmojis = reactions.map(\.emoji)
        for (index, reaction) in reactions.enumerated() {
            let chip = ChatReactionChip(reaction: reaction, palette: theme.palette)
            chip.tag = index
            chip.addTarget(self, action: #selector(reactionBtnTapped(_:)), for: .touchUpInside)
            contentView.addSubview(chip)
            reactionViews.append(chip)
        }
    }

    /// Which of my message's ticks the cell showed last, and the reactions it showed, to see them change.
    private var shownTicks: (id: Int, read: Bool)?
    private var shownReactions: (id: Int, counts: [String: Int], mine: Set<String>)?
    /// Queued messages the server has just confirmed (ChatCollectionViewController): the first tick of each writes itself.
    static var confirmed = Set<Int>()
    private static let tickWidth = singleCheck(color: .black)?.size.width ?? 9

    /// Where a new reaction of mine will stand, in window coordinates: after my message's chips, or at the bubble's
    /// bottom edge when it has none (the measure's 7 pt overlap). The menu's flying emoji aims there.
    func nextReactionCentre(outgoing: Bool) -> CGPoint? {
        guard let window else { return nil }
        let half = ChatReactionChip.height / 2
        let others = reactionViews.compactMap { $0 as? ChatReactionChip }.filter { !$0.mine }
        // A round video's chips start at its left edge on either side.
        if let place = ChatReactionChip.nextCentre(after: others, maxWidth: measurement?.reactionsMaxWidth ?? .infinity,
                                                   trailing: outgoing && measurement?.isVideoCircleLayout != true, in: window) { return place }
        let bubble = bubbleView.convert(bubbleView.bounds, to: window)
        let inset = Self.reactionInset(measurement?.tail ?? .none)
        return CGPoint(x: outgoing ? bubble.maxX - inset - half - 4 : bubble.minX + inset + half + 4, y: bubble.maxY - 7 + half)
    }

    /// The chips the last configuration took down, kept for `playChanges`.
    private var removedChips: [ChatReactionChip] = []

    private func playChanges(of message: any ChatMessageProtocol, isMine: Bool, previous: (ticks: (id: Int, read: Bool)?, reactions: (id: Int, counts: [String: Int], mine: Set<String>)?),
                             oldTicks: [UIImage?], oldChips: [ChatReactionChip]) {
        removedChips = []
        let confirmedNow = Self.confirmed.remove(message.id) != nil
        if isMine, message.id >= 0 {
            shownTicks = (message.id, message.isRead)
            let change: ChatTicks.Change? = confirmedNow ? .sent
                : previous.ticks.map { $0.id == message.id && !$0.read && message.isRead } == true ? .read : nil
            let views = [readCheck, imageReadCheck, vcReadCheck]
            if let change, let index = views.firstIndex(where: { !$0.isHidden && $0.image != nil }) {
                ChatTicks.play(change, on: views[index], old: oldTicks[index], firstWidth: Self.tickWidth)
            }
        } else {
            shownTicks = nil
        }

        let reactions = message.reactions
        shownReactions = (message.id, Dictionary(reactions.map { ($0.emoji, $0.count) }, uniquingKeysWith: { a, _ in a }), Set(reactions.filter(\.me).map(\.emoji)))
        let chips = reactionViews.compactMap { $0 as? ChatReactionChip }
        // Whatever this cell showed before, a reaction of mine on its way lands in these chips.
        ChatReactionBurst.offer(chips.filter(\.mine), message: message.id)
        guard let before = previous.reactions, before.id == message.id else { return }
        for chip in chips {
            if chip.mine && !before.mine.contains(chip.emoji) {
                ChatReactionBurst.land(on: chip, message: message.id)
            } else if let old = before.counts[chip.emoji] {
                if chip.mine { ChatReactionBurst.follow(chip, message: message.id) }
                if old != chip.count { chip.rollCount(from: old) }
            } else {
                ChatReactionBurst.popIn(chip)
            }
        }
        // A reaction that is gone shrinks away where it stood.
        let now = Set(chips.map(\.emoji))
        for old in oldChips where !now.contains(old.emoji) && before.counts[old.emoji] != nil {
            ChatReactionBurst.fadeAway(old, in: contentView)
        }
    }

    @objc private func reactionBtnTapped(_ sender: UIControl) {
        let index = sender.tag
        guard index < reactionEmojis.count else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        onReactionTap?(messageId, reactionEmojis[index])
    }

    // MARK: - Helpers

    private func formatDuration(_ seconds: Float) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", mins, secs)
    }

    static func formatDurationStatic(_ seconds: Float) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        return String(format: "%d:%02d", mins, secs)
    }

    // MARK: - Context Menu Support

    // MARK: - Photo Viewer Support (Pairx)

    /// The picture of message `id` as the bubble shows it: a photo, a video's first frame or an album's tile; nil for
    /// messages without one, and for a video whose frame has not come yet.
    func photoView(for id: Int) -> UIImageView? {
        guard !imageWrapper.isHidden, !bubbleView.isHidden else { return nil }
        if !albumView.isHidden { return albumView.imageView(for: id) }
        return id == messageId && (!isVideoMsg || imageView.image != nil) ? imageView : nil
    }

    /// Empties the place of the photo the full-screen viewer shows (`id`, nil for none): the picture, or an album's tile.
    func setPhotoHidden(_ id: Int?) {
        albumView.setHidden(id)
        let hidden = id != nil && id == messageId && albumView.isHidden
        guard photoHidden != hidden else { return }
        photoHidden = hidden
        applyPhotoHidden()
    }

    /// A bubble that is nothing but the photo disappears whole.
    private func applyPhotoHidden() {
        let hidden = photoHidden && !imageWrapper.isHidden && albumView.isHidden
        imageWrapper.alpha = hidden ? 0 : 1
        bubbleView.alpha = hidden && imageWrapper.frame.size == bubbleView.bounds.size ? 0 : 1
    }

    /// Pairx: the message itself (its bubble, sticker or circle); the hold for its menu is taken only on it, not across the row.
    var contextMenuPressView: UIView {
        if !bubbleView.isHidden { return bubbleView }
        if measurement?.isVideoCircleLayout == true, !videoCircleContainer.isHidden { return videoCircleContainer }
        return contentView
    }

    /// The text of a bubble as it is laid out there, and where (in window coordinates), for selecting words in its
    /// message menu; nil without text of its own (a forward, a big emoji) or while it is cut short.
    func contextMenuText() -> (text: NSAttributedString, frame: CGRect)? {
        guard let window, !bubbleView.isHidden, !textLabel.isHidden, measurement?.isBigEmojiLayout != true,
              textLabel.textContainer.maximumNumberOfLines == 0,
              let text = textLabel.attributedText, text.length > 0, text.string == currentMessageText else { return nil }
        return (text, textLabel.convert(textLabel.bounds, to: window))
    }

    func contextMenuSnapshot() -> (view: UIView, frame: CGRect)? {
        guard let window = window else { return nil }

        // Standard bubble message
        if !bubbleView.isHidden {
            guard let snap = bubbleView.snapshotView(afterScreenUpdates: false) else { return nil }
            let bounds = bubbleView.bounds
            // A snapshot takes the bubble's bounds only, and its tail hangs below them: the menu showed the bubble with
            // its tail cut off. The tail is put back from the shape's own picture, under the snapshot.
            guard !bubbleShape.isHidden, let shape = bubbleShape.image, !bubbleShape.frame.equalTo(bounds) else {
                return (snap, bubbleView.convert(bounds, to: window))
            }
            let whole = bounds.union(bubbleShape.frame)
            let holder = UIView(frame: CGRect(origin: .zero, size: whole.size))
            let tail = UIImageView(image: shape)
            tail.frame = bubbleShape.frame.offsetBy(dx: -whole.minX, dy: -whole.minY)
            holder.addSubview(tail)
            snap.frame = bounds.offsetBy(dx: -whole.minX, dy: -whole.minY)
            holder.addSubview(snap)
            return (holder, bubbleView.convert(whole, to: window))
        }

        // Video circle
        if measurement?.isVideoCircleLayout == true, !videoCircleContainer.isHidden {
            guard let snap = videoCircleContainer.snapshotView(afterScreenUpdates: false) else { return nil }
            return (snap, videoCircleContainer.convert(videoCircleContainer.bounds, to: window))
        }

        // Fallback (big emoji, etc.) — render contentView via drawHierarchy
        let size = contentView.bounds.size
        guard size.width > 0, size.height > 0 else { return nil }
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { _ in
            contentView.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: false)
        }
        let iv = UIImageView(image: image)
        return (iv, contentView.convert(contentView.bounds, to: window))
    }

    // MARK: - Bubble shape

    private func setBubbleFill(_ color: UIColor?) {
        bubbleFill = color
        setNeedsLayout()
    }

    /// Content that reaches the bubble's edges (a picture, an album, a link card, a light over the whole bubble) is cut to
    /// its shape by a mask; anything else needs only the picture of the shape behind it.
    private var clipsBubble: Bool {
        !imageWrapper.isHidden || !albumView.isHidden || !linkPreviewContainer.isHidden || !highlightLayers.isEmpty
    }

    private func shapeBubble(_ r: (tl: CGFloat, tr: CGFloat, bl: CGFloat, br: CGFloat), tail requested: ChatBubbleTail) {
        let fill = bubbleFill ?? .clear
        // The tail stands outside the bubble's bounds, so a bubble with one does not clip to them (its mask, where
        // there is one, cuts to the shape with the tail).
        let tail = bubbleFill == nil ? .none : requested
        bubbleView.clipsToBounds = tail == .none
        let bounds = bubbleView.bounds
        if clipsBubble {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            bubbleClip.path = Self.bubblePath(rect: bounds, r, tail: tail).cgPath
            CATransaction.commit()
            if bubbleView.layer.mask !== bubbleClip { bubbleView.layer.mask = bubbleClip }
        } else if bubbleView.layer.mask != nil {
            bubbleView.layer.mask = nil
        }
        if clipsBubble && tail == .none {
            bubbleShape.isHidden = true
            bubbleView.backgroundColor = fill
        } else {
            bubbleView.backgroundColor = .clear
            bubbleShape.isHidden = bubbleFill == nil
            if let color = bubbleFill { bubbleShape.image = Self.shapeImage(r, tail: tail, color: color.resolvedColor(with: traitCollection)) }
            bubbleShape.frame = Self.shapeFrame(bounds, tail: tail)
            bubbleView.sendSubviewToBack(bubbleShape)
        }
    }

    /// The bubble's bounds and its tail.
    static func shapeFrame(_ bounds: CGRect, tail: ChatBubbleTail) -> CGRect {
        guard tail != .none else { return bounds }
        return bounds.inset(by: UIEdgeInsets(top: 0, left: tail == .left ? -tailOut : 0, bottom: -tailDrop, right: tail == .right ? -tailOut : 0))
    }

    private struct ShapeKey: Hashable { let tl, tr, bl, br: CGFloat; let tail: ChatBubbleTail; let rgba: [CGFloat] }
    private static var shapeImages: [ShapeKey: UIImage] = [:]
    /// The bubble's shape in its colour, its tail included, stretchable between its corners; a handful of them serve
    /// the whole chat.
    static func shapeImage(_ r: (tl: CGFloat, tr: CGFloat, bl: CGFloat, br: CGFloat), tail: ChatBubbleTail, color: UIColor) -> UIImage {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let key = ShapeKey(tl: r.tl, tr: r.tr, bl: r.bl, br: r.br, tail: tail, rgba: [red, green, blue, alpha])
        if let image = shapeImages[key] { return image }
        var left = ceil(max(r.tl, r.bl)), right = ceil(max(r.tr, r.br))
        let top = ceil(max(r.tl, r.tr))
        var bottom = ceil(max(r.bl, r.br))
        if tail == .right { right = max(right, tailReach) }
        if tail == .left { left = max(left, tailReach) }
        if tail != .none { bottom = max(bottom, tailRise) }
        let out = tail == .none ? 0 : tailOut, drop = tail == .none ? 0 : tailDrop
        let body = CGRect(x: tail == .left ? out : 0, y: 0, width: left + right + 1, height: top + bottom + 1)
        let size = CGSize(width: body.width + out, height: body.height + drop)
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            color.setFill()
            ChatMessageCell.bubblePath(rect: body, r, tail: tail).fill()
        }.resizableImage(withCapInsets: UIEdgeInsets(top: top, left: body.minX + left, bottom: bottom + drop,
                                                     right: right + (tail == .right ? out : 0)), resizingMode: .stretch)
        if shapeImages.count > 64 { shapeImages.removeAll() }
        shapeImages[key] = image
        return image
    }

    /// How far along the bottom edge the tail's curve reaches in from the bubble's side, and how far up that side it starts.
    private static let tailReach: CGFloat = ceil(26 * tailScale)
    /// Where reaction chips start in from the bubble's side: past the tail, which hangs where they would sit.
    static func reactionInset(_ tail: ChatBubbleTail) -> CGFloat { tail == .none ? 8 : tailReach + 4 }
    private static let tailRise: CGFloat = 18

    /// The bubble's outline: its rounded body and, on the last bubble of a run, the tail hanging from the bottom corner on
    /// the sender's side, as in Messages: the corner sweeps down into it, it flares a little outwards to a round tip some
    /// 10 pt in from the side and 7 pt below, and its inner edge runs back up into the bottom edge. Points measured on a
    /// Messages screenshot (in points from the corner), scaled by `tailScale`. Drawn for a tail on the right, mirrored
    /// for one on the left.
    static func bubblePath(rect: CGRect, _ r: (tl: CGFloat, tr: CGFloat, bl: CGFloat, br: CGFloat), tail: ChatBubbleTail) -> UIBezierPath {
        guard tail != .none, rect.width > 1, rect.height > 1 else { return cornerPath(rect: rect, tl: r.tl, tr: r.tr, bl: r.bl, br: r.br) }
        let mirrored = tail == .left
        let tl = mirrored ? r.tr : r.tl, tr = mirrored ? r.tl : r.tr, bl = mirrored ? r.br : r.bl
        let w = rect.width, h = rect.height, k = tailScale
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
        /// A point of the tail, from the bottom right corner of the body.
        func t(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: w + x * k, y: h + y * k) }
        let path = UIBezierPath()
        path.move(to: p(tl, 0))
        path.addLine(to: p(w - tr, 0))
        path.addArc(withCenter: p(w - tr, tr), radius: tr, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        // Down the side, the corner sweeping into the tail, the tail to its tip and its inner edge back to the bottom.
        let start = max(tr, h - 17 * k)
        path.addLine(to: p(w, start))
        path.addCurve(to: t(-11.8, 0), controlPoint1: p(w, start + (h - start) * 0.53), controlPoint2: t(-11.8, -5))
        path.addCurve(to: t(-9, 6.6), controlPoint1: t(-11.8, 3), controlPoint2: t(-9.8, 5.2))
        path.addCurve(to: t(-12, 7), controlPoint1: t(-8.8, 7.6), controlPoint2: t(-10.8, 7.7))
        path.addCurve(to: t(-26, 0), controlPoint1: t(-16, 4.6), controlPoint2: t(-22, 0))
        path.addLine(to: p(bl, h))
        path.addArc(withCenter: p(bl, h - bl), radius: bl, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        path.addLine(to: p(0, tl))
        path.addArc(withCenter: p(tl, tl), radius: tl, startAngle: .pi, endAngle: 3 * .pi / 2, clockwise: true)
        path.close()
        var transform = CGAffineTransform(translationX: rect.minX, y: rect.minY)
        if mirrored { transform = transform.translatedBy(x: w, y: 0).scaledBy(x: -1, y: 1) }
        path.apply(transform)
        return path
    }

    // MARK: - Corner Path

    private static func cornerPath(rect: CGRect, tl: CGFloat, tr: CGFloat, bl: CGFloat, br: CGFloat) -> UIBezierPath {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        path.addArc(withCenter: CGPoint(x: rect.maxX - tr, y: rect.minY + tr), radius: tr, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        path.addArc(withCenter: CGPoint(x: rect.maxX - br, y: rect.maxY - br), radius: br, startAngle: 0, endAngle: .pi / 2, clockwise: true)
        path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        path.addArc(withCenter: CGPoint(x: rect.minX + bl, y: rect.maxY - bl), radius: bl, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        path.addArc(withCenter: CGPoint(x: rect.minX + tl, y: rect.minY + tl), radius: tl, startAngle: .pi, endAngle: 3 * .pi / 2, clockwise: true)
        path.close()
        return path
    }
}

extension ChatMessageCell {
    @objc fileprivate func senderTapped() {
        // The line names the bot alone, or the author and the bot: the bot's page opens from «через @бот».
        if let via = viaBot, !namesSender { onViaTap?(via); return }
        if senderID > 0 { onSenderTap?(senderID) }
    }

    /// «через @бот» in the sender's line: the bubble's accent, as a link that opens the bot's page.
    static func viaLine(_ bot: String, color: UIColor, leading: String) -> NSAttributedString {
        NSAttributedString(string: leading + Strings.Bots.via(bot), attributes: [.font: senderFont, .foregroundColor: color])
    }
}

// MARK: - UITextViewDelegate (link tap + long-press menu)

extension ChatMessageCell: UITextViewDelegate {
    @available(iOS 17.0, *)
    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case .link(let url) = textItem.content else { return defaultAction }
        let concealed = concealedDisplay(for: url, range: textItem.range, in: textView)
        return UIAction { [weak self] _ in
            self?.onLinkTap?(url, concealed)
        }
    }

    @available(iOS 17.0, *)
    func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
        guard case .link(let url) = textItem.content, url.scheme != MessageTextRenderer.mentionScheme else { return nil }
        let concealed = concealedDisplay(for: url, range: textItem.range, in: textView)
        let open = UIAction(title: L10n.chat.linkOpen, image: UIImage(systemName: "safari")) { [weak self] _ in
            self?.onLinkTap?(url, concealed)
        }
        var items: [UIMenuElement] = [open]
        if concealed == nil, BrowserAddress.isWebURL(url), BrowserRuntime.shared.shouldOpenInApp, !AppLinks.shows(url) {
            let background = UIAction(
                title: Strings.Browser.openInBackground,
                image: UIImage(systemName: "plus.rectangle.on.rectangle")
            ) { [weak self] _ in
                self?.onLinkOpenInBackground?(url)
            }
            items.append(background)
        }
        let copy = UIAction(title: L10n.chat.linkCopy, image: UIImage(systemName: "doc.on.doc")) { _ in
            UIPasteboard.general.url = url
            UIPasteboard.general.string = url.absoluteString
        }
        let share = UIAction(title: L10n.chat.linkShare, image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
            self?.onLinkShare?(url)
        }
        items.append(contentsOf: [copy, share])
        return UITextItem.MenuConfiguration(menu: UIMenu(children: items))
    }

    /// Pairx: iOS 16 taps a link here; a mention, an invite and a word hiding its address go the same way as on iOS 17.
    @available(iOS, deprecated: 17.0)
    func textView(_ textView: UITextView, shouldInteractWith url: URL, in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
        guard interaction == .invokeDefaultAction else { return true }
        onLinkTap?(url, concealedDisplay(for: url, range: characterRange, in: textView))
        return false
    }

    /// Returns the visible text of a concealed link (display text that differs
    /// from the URL). Nil means the link is not concealed — just open it.
    private func concealedDisplay(for url: URL, range: NSRange, in textView: UITextView) -> String? {
        let ns = textView.attributedText?.string as NSString? ?? (textView.text ?? "") as NSString
        guard range.location >= 0, range.location + range.length <= ns.length else { return nil }
        let displayRaw = ns.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
        let urlStr = url.absoluteString
        // Not concealed: display text is (a) the URL itself, or (b) URL without
        // scheme prefix, or (c) just the host.
        if displayRaw == urlStr { return nil }
        if urlStr.hasSuffix(displayRaw) || displayRaw.hasSuffix(urlStr) { return nil }
        if let host = url.host, displayRaw.caseInsensitiveCompare(host) == .orderedSame { return nil }
        return displayRaw
    }
}

// MARK: - Highlight (Pairx)

extension ChatMessageCell {
    /// Jump highlight: a warm wash, about #FFD54F.
    private static let flashColor = UIColor(red: 0xFF / 255, green: 0xD5 / 255, blue: 0x4F / 255, alpha: 1)

    /// The flash of a message reached from a reply: the bubble lights up in its own shape — over a photo or
    /// a round video, under the text otherwise — or, with a quote found in the text, only the quoted words' lines do.
    func flashHighlight(quote: (offset: Int, text: String)?) {
        clearHighlight()
        var layers: [CALayer] = []
        if let quote, !textLabel.isHidden, let range = textLabel.range(of: quote.text, near: quote.offset) {
            let lines = textLabel.lineRects(for: range).map { textLabel.convert($0, to: bubbleView).insetBy(dx: -3, dy: -1) }
            for line in lines {
                let layer = CALayer()
                layer.backgroundColor = Self.flashColor.withAlphaComponent(0.4).cgColor
                layer.cornerRadius = 5
                layer.cornerCurve = .continuous
                layer.frame = line
                bubbleView.layer.insertSublayer(layer, at: 0)
                layers.append(layer)
            }
        }
        if layers.isEmpty {
            let circle = !videoCircleContainer.isHidden
            let host: UIView = circle ? videoCircleContainer : bubbleView
            let layer = CALayer()
            layer.frame = host.bounds
            if circle || !imageWrapper.isHidden {
                // A picture fills the bubble: the light goes over it.
                layer.backgroundColor = Self.flashColor.withAlphaComponent(0.3).cgColor
                host.layer.addSublayer(layer)
            } else {
                layer.backgroundColor = Self.flashColor.withAlphaComponent(0.28).cgColor
                host.layer.insertSublayer(layer, at: 0)
            }
            layers.append(layer)
        }
        highlightLayers = layers
        // A light over the whole bubble is cut to its shape while it shows (`clipsBubble`).
        setNeedsLayout(); layoutIfNeeded()
        for layer in layers {
            let appear = CABasicAnimation(keyPath: "opacity")
            appear.fromValue = 0; appear.toValue = 1; appear.duration = 0.2
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1; fade.toValue = 0; fade.beginTime = 1.7; fade.duration = 0.3
            let flash = CAAnimationGroup()
            flash.animations = [appear, fade]
            flash.duration = 2.0
            flash.fillMode = .forwards
            flash.isRemovedOnCompletion = false
            layer.add(flash, forKey: "flash")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self, self.highlightLayers.first === layers.first else { return }
            self.clearHighlight()
        }
    }

    func clearHighlight() {
        let had = !highlightLayers.isEmpty
        highlightLayers.forEach { $0.removeFromSuperlayer() }
        highlightLayers = []
        if had { setNeedsLayout() }
    }
}

// MARK: - LinkOnlyTextView (blocks text selection, keeps links tappable)

final class LinkOnlyTextView: UITextView {

    /// Invoked when the user taps a spoiler entity. Receiver should add the range
    /// to its revealed set and re-render.
    var onSpoilerTap: ((NSRange) -> Void)?

    convenience init() {
        // TextKit 1 with our custom layout manager so messages get the same
        // visual decorations (code pill, pre/quote panels)
        // as the composer.
        let storage = NSTextStorage()
        let layout = ChatTextLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    var chatLayoutManager: ChatTextLayoutManager? {
        layoutManager as? ChatTextLayoutManager
    }

    /// Pairx: where `words` stand in the text: at `offset` (UTF-16) when they are there, else where they first are.
    func range(of words: String, near offset: Int) -> NSRange? {
        guard let text = attributedText?.string as NSString?, !words.isEmpty else { return nil }
        let length = (words as NSString).length
        if offset >= 0, offset + length <= text.length, text.substring(with: NSRange(location: offset, length: length)) == words {
            return NSRange(location: offset, length: length)
        }
        let found = text.range(of: words)
        return found.location == NSNotFound ? nil : found
    }

    /// Pairx: the rects of a range's lines, in this view, as far as the view shows them.
    func lineRects(for range: NSRange) -> [CGRect] {
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rects: [CGRect] = []
        layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer) { rect, _ in
            rects.append(rect.offsetBy(dx: self.textContainerInset.left, dy: self.textContainerInset.top))
        }
        return rects.compactMap { $0.intersection(self.bounds).isNull ? nil : $0.intersection(self.bounds) }
    }

    override var selectedTextRange: UITextRange? {
        get { nil }
        set {}
    }

    // Only capture touches on links or unrevealed spoilers — everything else
    // passes through to the cell so double-tap reactions and long-press context
    // menu keep working across the full message area.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if urlAtPoint(point) != nil { return super.hitTest(point, with: event) }
        if spoilerRangeAt(point) != nil { return super.hitTest(point, with: event) }
        return nil
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        if let range = spoilerRangeAt(point) {
            onSpoilerTap?(range)
        }
    }

    private func spoilerRangeAt(_ point: CGPoint) -> NSRange? {
        guard attributedText.length > 0 else { return nil }
        let lm = layoutManager
        let container = textContainer
        var location = point
        location.x -= textContainerInset.left
        location.y -= textContainerInset.top
        let glyphIndex = lm.glyphIndex(for: location, in: container, fractionOfDistanceThroughGlyph: nil)
        let glyphRect = lm.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: container)
        guard glyphRect.contains(location) else { return nil }
        let charIndex = lm.characterIndexForGlyph(at: glyphIndex)
        guard charIndex < attributedText.length else { return nil }
        var effective = NSRange()
        if attributedText.attribute(MessageTextAttributes.spoiler, at: charIndex, effectiveRange: &effective) != nil {
            return effective
        }
        return nil
    }

    override var canBecomeFirstResponder: Bool { false }

    private func urlAtPoint(_ point: CGPoint) -> URL? {
        guard attributedText.length > 0 else { return nil }
        // Accessing .layoutManager forces TextKit 1, which exposes the
        // glyph-level APIs we need for exact hit testing.
        let lm = layoutManager
        let container = textContainer
        var location = point
        location.x -= textContainerInset.left
        location.y -= textContainerInset.top
        let glyphIndex = lm.glyphIndex(for: location, in: container, fractionOfDistanceThroughGlyph: nil)
        let glyphRect = lm.boundingRect(forGlyphRange: NSRange(location: glyphIndex, length: 1), in: container)
        guard glyphRect.contains(location) else { return nil }
        let charIndex = lm.characterIndexForGlyph(at: glyphIndex)
        guard charIndex < attributedText.length else { return nil }
        return attributedText.attribute(.link, at: charIndex, effectiveRange: nil) as? URL
    }
}

extension LinkOnlyTextView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // Only our own tap needs to coexist with the text view's internal link gestures.
        return true
    }
}

/// Pairx: upload ring — the arc grows with the share sent, from the top, clockwise. Over a photo it is white
/// on a dark disc; around a file's or a voice message's button it takes the button's colour.
final class UploadRingView: UIView {
    private let disc = CAShapeLayer()
    private let track = CAShapeLayer()
    private let arc = CAShapeLayer()
    /// Turns the arc while the upload goes on, so a slow one is still seen moving; the tick of a finished one.
    private let spinner = CALayer()
    private let tick = CAShapeLayer()
    var overMedia = false { didSet { if overMedia != oldValue { applyColors(); setNeedsLayout() } } }
    var color: UIColor = .systemBlue { didSet { applyColors() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        for layer in [disc, track, spinner, tick] { self.layer.addSublayer(layer) }
        spinner.addSublayer(arc)
        for layer in [track, arc, tick] { layer.fillColor = UIColor.clear.cgColor; layer.lineCap = .round }
        tick.lineJoin = .round
        tick.strokeEnd = 0
        arc.strokeEnd = 0
        applyColors()
    }

    override var isHidden: Bool {
        didSet {
            guard isHidden != oldValue else { return }
            if isHidden { spinner.removeAnimation(forKey: "spin"); return }
            dismissing = false
            appear()
        }
    }

    /// Springs in and starts turning.
    private func appear() {
        guard !UIAccessibility.isReduceMotionEnabled, !finishing else { return }
        tick.strokeEnd = 0
        arc.opacity = 1
        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 0.55; pop.toValue = 1
        pop.damping = 11; pop.stiffness = 260; pop.mass = 0.8
        pop.duration = pop.settlingDuration
        layer.add(pop, forKey: "appear")
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0; fade.toValue = 1; fade.duration = 0.18
        layer.add(fade, forKey: "fadeIn")
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0; spin.toValue = 2 * Double.pi
        spin.duration = 1.6
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        spinner.add(spin, forKey: "spin")
    }

    /// The upload went through: the arc closes, a tick draws itself in the ring and the whole fades out.
    private var finishing = false
    func finish() {
        finishing = true
        isHidden = false
        finishing = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.strokeEnd = 1
        tick.strokeEnd = 1
        CATransaction.commit()
        spinner.removeAnimation(forKey: "spin")
        let now = CACurrentMediaTime()
        let close = CABasicAnimation(keyPath: "strokeEnd")
        close.fromValue = 0.72; close.toValue = 1
        close.duration = 0.22
        close.beginTime = now
        close.fillMode = .backwards
        close.timingFunction = CAMediaTimingFunction(name: .easeOut)
        arc.add(close, forKey: "close")
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0; draw.toValue = 1
        draw.duration = 0.24
        draw.beginTime = now + 0.16
        draw.fillMode = .backwards
        draw.timingFunction = CAMediaTimingFunction(controlPoints: 0.4, 0, 0.2, 1)
        tick.add(draw, forKey: "draw")
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [1, 1.12, 1]
        pop.keyTimes = [0, 0.5, 1]
        pop.duration = 0.3
        pop.beginTime = now + 0.36
        pop.fillMode = .backwards
        layer.add(pop, forKey: "pop")
        UIView.animate(withDuration: 0.3, delay: 0.85, options: [.curveEaseIn]) {
            self.alpha = 0
            self.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        } completion: { done in
            self.alpha = 1
            self.transform = .identity
            // A cell configured again meanwhile decides for itself.
            if done { self.isHidden = true }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// A download that came through (`completed`) or was called off: the ring goes out, the finished one closing
    /// first, instead of vanishing.
    private var dismissing = false
    func dismiss(completed: Bool) {
        guard !isHidden, window != nil, !UIAccessibility.isReduceMotionEnabled else { isHidden = true; return }
        if completed { setProgress(1, animated: true) }
        dismissing = true
        UIView.animate(withDuration: 0.2, delay: completed ? 0.15 : 0, options: [.curveEaseIn]) {
            self.alpha = 0
            self.transform = CGAffineTransform(scaleX: 0.8, y: 0.8)
        } completion: { _ in
            self.alpha = 1
            self.transform = .identity
            // Shown again meanwhile (the file asked for once more, the cell given to another message): it stays.
            if self.dismissing { self.dismissing = false; self.isHidden = true }
        }
    }

    func setProgress(_ value: Double, animated: Bool) {
        if dismissing, value < 1 {
            dismissing = false
            layer.removeAllAnimations()
        }
        // A sliver from the start, so a just-begun upload is seen as one.
        let end = CGFloat(max(0.04, min(1, value)))
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.25)
        arc.strokeEnd = end
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        applyColors()
    }
    private func applyColors() {
        let tint = (overMedia ? UIColor.white : color).resolvedColor(with: traitCollection)
        disc.fillColor = overMedia ? UIColor.black.withAlphaComponent(0.45).cgColor : UIColor.clear.cgColor
        track.strokeColor = tint.withAlphaComponent(0.25).cgColor
        arc.strokeColor = tint.cgColor
        tick.strokeColor = tint.cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let line: CGFloat = overMedia ? 3 : 2.5
        disc.path = UIBezierPath(ovalIn: bounds).cgPath
        let inset = overMedia ? 8 : line / 2
        let circle = bounds.insetBy(dx: inset, dy: inset)
        let path = UIBezierPath(arcCenter: CGPoint(x: circle.midX, y: circle.midY), radius: circle.width / 2,
                                startAngle: -.pi / 2, endAngle: .pi * 1.5, clockwise: true).cgPath
        for layer in [disc, track, spinner, arc, tick] { layer.frame = bounds }
        track.path = path; arc.path = path
        track.lineWidth = line; arc.lineWidth = line
        let mark = UIBezierPath()
        let r = circle.width / 2
        mark.move(to: CGPoint(x: circle.midX - r * 0.42, y: circle.midY + r * 0.02))
        mark.addLine(to: CGPoint(x: circle.midX - r * 0.12, y: circle.midY + r * 0.32))
        mark.addLine(to: CGPoint(x: circle.midX + r * 0.44, y: circle.midY - r * 0.3))
        tick.path = mark.cgPath
        tick.lineWidth = line + 0.5
        CATransaction.commit()
    }
}
