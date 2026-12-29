import AVFoundation
import UIKit

/// The step between picking and sending: the picked photos and videos one by one, a strip
/// of them below in the order they will go (held and dragged to change it), each one's edits (a photo's crop, a video's
/// trim and sound), one caption and whether they go as an album or one by one.
final class MediaReviewController: UIViewController {
    var onSend: (([MediaPickItem], String, Bool, MediaSendOptions) -> Void)?
    var onCancel: (() -> Void)?
    /// What was already written as the caption where the items were picked; set before the screen is shown.
    var startCaption = ""
    /// Closes this screen together with the one it was opened over, once sent; nil where only this one goes.
    var closeAll: (() -> Void)?
    /// Asked at the tap on «Отправить», before anything closes: the reason nothing may go now (slow mode), or nil. Refused,
    /// the picks and their edits stay here.
    /// Given what `onSend` would be.
    var refusal: (([MediaPickItem], String, Bool, MediaSendOptions) -> String?)?

    private var items: [MediaPickItem]
    private let groupable: Bool
    private let hdAllowed: Bool
    /// Photos at 2560 px instead of 1600.
    private var hd = false
    private let hdButton = UIButton(type: .system)
    private let qualityButton = UIButton(type: .system)
    private let coverButton = UIButton(type: .system)
    private let separable: Bool
    private var grouped: Bool
    private var index = 0
    private var finished = false

    private lazy var pager: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.isPagingEnabled = true
        view.showsHorizontalScrollIndicator = false
        view.backgroundColor = .clear
        view.contentInsetAdjustmentBehavior = .never
        view.dataSource = self
        view.delegate = self
        view.register(MediaReviewPage.self, forCellWithReuseIdentifier: "page")
        return view
    }()
    private lazy var rail: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = CGSize(width: 46, height: 46)
        layout.minimumLineSpacing = 6
        layout.sectionInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        let view = UICollectionView(frame: .zero, collectionViewLayout: layout)
        view.showsHorizontalScrollIndicator = false
        view.backgroundColor = .clear
        view.dataSource = self
        view.delegate = self
        view.register(MediaReviewThumb.self, forCellWithReuseIdentifier: "thumb")
        view.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(reorder(_:))))
        view.accessibilityHint = Strings.Attach.reorderHint
        return view
    }()
    private let titleLabel = UILabel()
    private let groupButton = UIButton(type: .system)
    private let trimBar = MediaTrimBar()
    private let trimLabel = UILabel()
    private let muteButton = UIButton(type: .system)
    /// The editor's tools, each opening it on its own tab.
    private var toolButtons: [UIButton] = []
    /// The circle at the top right: whether the item shown goes, and its number among those that go.
    private let selectButton = UIButton(type: .custom)
    private let selectCircle = UILabel()
    /// The items left out with the circle stay on the strip, dimmed, and are not sent.
    private var skipped: Set<ObjectIdentifier> = []
    private var chrome: [UIView] = []
    private let caption = UITextView()
    private let placeholder = UILabel()
    private let sendButton = UIButton(type: .system)
    private var captionHeight: NSLayoutConstraint?

    private let notice = ReviewNotice()

    private let player = AVPlayer()
    private var endObserver: Any?
    private var timeObserver: Any?

    /// `limit` how many may go at once, `groupable` whether they may be an album, `separable` whether one by one.
    private let limit: Int

    init(items: [MediaPickItem], limit: Int, groupable: Bool, separable: Bool, hdAllowed: Bool = false) {
        self.limit = max(1, limit)
        self.hdAllowed = hdAllowed
        self.items = Array(items.prefix(max(1, limit)))
        self.groupable = groupable
        self.separable = separable
        grouped = groupable || !separable
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
        overrideUserInterfaceStyle = .dark
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let endObserver { player.removeTimeObserver(endObserver) }
        if let timeObserver { player.removeTimeObserver(timeObserver) }
    }

    override var prefersStatusBarHidden: Bool { true }

    // MARK: Layout

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        pager.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(pager)
        pager.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(pageTapped)))

        let close = Self.glassIcon("xmark", label: Strings.Common.close)
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        titleLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.textAlignment = .center
        groupButton.configuration = Self.glassIcon("square.grid.2x2", label: "").configuration
        groupButton.addTarget(self, action: #selector(groupTapped), for: .touchUpInside)
        groupButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        groupButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let top = UIView()
        top.translatesAutoresizingMaskIntoConstraints = false
        selectCircle.font = .systemFont(ofSize: 15, weight: .bold)
        selectCircle.textAlignment = .center
        selectCircle.textColor = .pairxOnAccentFill
        selectCircle.layer.cornerRadius = 15
        selectCircle.layer.borderWidth = 2
        selectCircle.clipsToBounds = true
        selectCircle.isUserInteractionEnabled = false
        selectCircle.translatesAutoresizingMaskIntoConstraints = false
        selectButton.addSubview(selectCircle)
        selectButton.addTarget(self, action: #selector(selectTapped), for: .touchUpInside)
        selectButton.accessibilityLabel = Strings.Attach.select
        [close, titleLabel, groupButton, selectButton].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; top.addSubview($0) }
        view.addSubview(top)

        trimBar.translatesAutoresizingMaskIntoConstraints = false
        trimBar.onChange = { [weak self] start, end, handle, ended in self?.trimmed(start, end, handle: handle, ended: ended) }
        trimLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        trimLabel.textColor = UIColor.white.withAlphaComponent(0.8)
        trimLabel.textAlignment = .center

        // The editor's four tools by their own icons, the same as its tabs: what each does is seen before a tap.
        let editorTools: [(MediaEditorController.Tab, String, String)] = [
            (.crop, "crop.rotate", Strings.Editor.tabCrop), (.adjust, "slider.horizontal.3", Strings.Editor.tabAdjust),
            (.draw, "scribble.variable", Strings.Editor.tabDraw), (.text, "textformat", Strings.Editor.tabText),
        ]
        toolButtons = editorTools.map { tab, symbol, label in
            let button = Self.toolIcon(symbol, label: label)
            button.addAction(UIAction { [weak self] _ in self?.edit(tab) }, for: .touchUpInside)
            return button
        }
        muteButton.configuration = Self.toolIcon("speaker.wave.2.fill", label: Strings.Attach.mute).configuration
        muteButton.addTarget(self, action: #selector(muteTapped), for: .touchUpInside)
        coverButton.configuration = Self.toolIcon("photo.on.rectangle", label: Strings.Attach.cover).configuration
        coverButton.accessibilityLabel = Strings.Attach.cover
        coverButton.addTarget(self, action: #selector(coverTapped), for: .touchUpInside)
        var pill = UIButton.Configuration.plain()
        pill.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        qualityButton.configuration = pill
        qualityButton.showsMenuAsPrimaryAction = true
        qualityButton.accessibilityLabel = Strings.Attach.quality
        hdButton.configuration = pill
        hdButton.accessibilityLabel = Strings.Attach.hdLabel
        hdButton.addTarget(self, action: #selector(hdTapped), for: .touchUpInside)
        for button in [qualityButton, hdButton] {
            button.layer.cornerRadius = 7
            button.layer.borderWidth = 1.5
            button.heightAnchor.constraint(equalToConstant: 30).isActive = true
        }
        for button in toolButtons + [muteButton, coverButton] {
            button.widthAnchor.constraint(equalToConstant: 42).isActive = true
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
        }
        let tools = UIStackView(arrangedSubviews: toolButtons + [muteButton, coverButton, hdButton, qualityButton])
        tools.spacing = 2
        tools.alignment = .center
        tools.setCustomSpacing(8, after: coverButton)

        let trimStack = UIStackView(arrangedSubviews: [trimBar, trimLabel])
        trimStack.axis = .vertical
        trimStack.spacing = 6
        trimStack.isLayoutMarginsRelativeArrangement = true
        trimStack.layoutMargins = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)

        rail.heightAnchor.constraint(equalToConstant: 46).isActive = true

        // The caption, in a glass field like the chat's composer, with the send button beside it.
        let field = PairxGlass.view(interactive: false)
        if !PairxGlass.available { field.backgroundColor = UIColor(white: 0.16, alpha: 1) }
        field.layer.cornerRadius = 20
        field.layer.cornerCurve = .continuous
        field.clipsToBounds = true
        caption.backgroundColor = .clear
        // The field starts at 40 pt: past this size its first line was cut.
        caption.font = .preferredFont(forTextStyle: .body, compatibleWith: UITraitCollection(preferredContentSizeCategory: min(traitCollection.preferredContentSizeCategory, .extraLarge)))
        caption.textColor = .white
        caption.tintColor = .pairxAccentFill
        caption.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        caption.isScrollEnabled = false
        caption.delegate = self
        caption.keyboardAppearance = .dark
        placeholder.text = Strings.Attach.caption
        placeholder.font = caption.font
        caption.text = startCaption
        placeholder.isHidden = !startCaption.isEmpty
        placeholder.textColor = UIColor.white.withAlphaComponent(0.45)
        [caption, placeholder].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; field.contentView.addSubview($0) }
        var send = UIButton.Configuration.filled()
        send.image = UIImage(systemName: "arrow.up", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .bold))
        send.baseBackgroundColor = .pairxAccentFill
        send.baseForegroundColor = .pairxOnAccentFill
        send.cornerStyle = .capsule
        sendButton.configuration = send
        sendButton.accessibilityLabel = Strings.Chat.send
        sendButton.addTarget(self, action: #selector(sendTapped), for: .touchUpInside)
        // A long press offers the originals as files.
        sendButton.menu = UIMenu(children: [UIAction(title: Strings.Attach.sendAsFiles, image: UIImage(systemName: "doc")) { [weak self] _ in
            self?.finish(send: true, asFiles: true)
        }])
        let captionRow = UIStackView(arrangedSubviews: [field, sendButton])
        captionRow.alignment = .bottom
        captionRow.spacing = 8
        captionRow.isLayoutMarginsRelativeArrangement = true
        captionRow.layoutMargins = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)

        let toolsRow = UIStackView(arrangedSubviews: [UIView(), tools, UIView()])
        toolsRow.distribution = .equalCentering
        let bottom = UIStackView(arrangedSubviews: [trimStack, toolsRow, rail, captionRow])
        bottom.axis = .vertical
        bottom.spacing = 12
        bottom.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottom)

        notice.font = .systemFont(ofSize: 15, weight: .medium)
        notice.textColor = .white
        notice.textAlignment = .center
        notice.numberOfLines = 0
        notice.backgroundColor = UIColor(white: 0.12, alpha: 0.92)
        notice.layer.cornerRadius = 16
        notice.layer.cornerCurve = .continuous
        notice.clipsToBounds = true
        notice.alpha = 0
        notice.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(notice)

        let guide = view.safeAreaLayoutGuide
        let height = caption.heightAnchor.constraint(equalToConstant: 40)
        captionHeight = height
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: guide.topAnchor, constant: 4),
            top.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            top.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            top.heightAnchor.constraint(equalToConstant: 44),
            close.leadingAnchor.constraint(equalTo: top.leadingAnchor),
            close.centerYAnchor.constraint(equalTo: top.centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 44), close.heightAnchor.constraint(equalToConstant: 44),
            titleLabel.centerXAnchor.constraint(equalTo: top.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: top.centerYAnchor),
            selectButton.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            selectButton.centerYAnchor.constraint(equalTo: top.centerYAnchor),
            selectButton.widthAnchor.constraint(equalToConstant: 44), selectButton.heightAnchor.constraint(equalToConstant: 44),
            selectCircle.centerXAnchor.constraint(equalTo: selectButton.centerXAnchor),
            selectCircle.centerYAnchor.constraint(equalTo: selectButton.centerYAnchor),
            selectCircle.widthAnchor.constraint(equalToConstant: 30), selectCircle.heightAnchor.constraint(equalToConstant: 30),
            groupButton.trailingAnchor.constraint(equalTo: selectButton.leadingAnchor, constant: -8),
            groupButton.centerYAnchor.constraint(equalTo: top.centerYAnchor),

            pager.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 8),
            pager.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            pager.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            pager.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -12),

            bottom.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            trimBar.heightAnchor.constraint(equalToConstant: MediaTrimBar.height),

            caption.topAnchor.constraint(equalTo: field.contentView.topAnchor),
            caption.leadingAnchor.constraint(equalTo: field.contentView.leadingAnchor, constant: 4),
            caption.trailingAnchor.constraint(equalTo: field.contentView.trailingAnchor, constant: -4),
            caption.bottomAnchor.constraint(equalTo: field.contentView.bottomAnchor),
            height,
            placeholder.leadingAnchor.constraint(equalTo: caption.leadingAnchor, constant: 15),
            placeholder.centerYAnchor.constraint(equalTo: caption.topAnchor, constant: 20),
            sendButton.widthAnchor.constraint(equalToConstant: 40),
            sendButton.heightAnchor.constraint(equalToConstant: 40),

            notice.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            notice.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12),
            notice.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            notice.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
        ])
        view.keyboardLayoutGuide.followsUndockedKeyboard = true
        chrome = [top, bottom, notice]
        update()
        attachPlayer()
        loadPictures()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let layout = pager.collectionViewLayout as? UICollectionViewFlowLayout, layout.itemSize != pager.bounds.size, pager.bounds.width > 0 {
            layout.itemSize = pager.bounds.size
            layout.invalidateLayout()
            pager.layoutIfNeeded()
            pager.contentOffset = CGPoint(x: CGFloat(index) * pager.bounds.width, y: 0)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isBeingDismissed { player.pause() }
    }

    /// A tool of the bar under the photo: a plain white icon, not a button in a bubble.
    private static func toolIcon(_ symbol: String, label: String) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .regular))
        config.baseForegroundColor = .white
        config.contentInsets = .zero
        let button = UIButton(configuration: config)
        button.accessibilityLabel = label
        return button
    }

    private static func glassIcon(_ symbol: String, label: String) -> UIButton {
        var config = PairxGlass.button(fallback: UIColor(white: 0.18, alpha: 1))
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
        config.baseForegroundColor = .white
        let button = UIButton(configuration: config)
        button.accessibilityLabel = label
        return button
    }

    // MARK: State

    private var current: MediaPickItem? { items.indices.contains(index) ? items[index] : nil }

    private func update() {
        titleLabel.text = items.count > 1 ? Strings.Attach.position(index + 1, items.count) : nil
        groupButton.isHidden = items.count < 2 || !groupable || !separable
        var config = groupButton.configuration
        config?.image = UIImage(systemName: grouped ? "square.grid.2x2.fill" : "square.grid.2x2", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
        config?.baseForegroundColor = grouped ? .pairxAccentFill : UIColor.white.withAlphaComponent(0.55)
        groupButton.configuration = config
        groupButton.accessibilityLabel = grouped ? Strings.Attach.separately : Strings.Attach.asAlbum
        rail.isHidden = items.count < 2
        guard let item = current else { return }
        // HD is the photo's, under a photo; a video has its quality instead.
        hdButton.isHidden = !hdAllowed || item.isVideo
        let hdTint: UIColor = hd ? .pairxOnAccentFill : UIColor.white.withAlphaComponent(0.55)
        hdButton.configuration?.attributedTitle = AttributedString(Strings.Attach.hd, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .heavy)]))
        hdButton.configuration?.baseForegroundColor = hdTint
        hdButton.backgroundColor = hd ? .pairxAccentFill : .clear
        hdButton.layer.borderColor = (hd ? UIColor.pairxAccentFill : hdTint).cgColor
        hdButton.accessibilityTraits = hd ? [.button, .selected] : .button
        qualityButton.layer.borderColor = UIColor.white.cgColor
        updateSelection()
        muteButton.isHidden = !item.isVideo
        coverButton.isHidden = !item.isVideo
        // Nothing to choose for a video already small: no button.
        qualityButton.isHidden = !item.isVideo || item.qualities.count < 2
        if item.isVideo { updateQualityMenu(item) }
        trimBar.superview?.isHidden = !item.isVideo
        if item.isVideo, let asset = item.asset {
            trimBar.show(asset, duration: item.duration, trim: item.edit.trim)
            var mute = muteButton.configuration
            mute?.image = UIImage(systemName: item.edit.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .regular))
            mute?.baseForegroundColor = item.edit.muted ? .pairxAccentFill : UIColor.white.withAlphaComponent(0.55)
            muteButton.configuration = mute
            muteButton.accessibilityLabel = item.edit.muted ? Strings.Attach.unmute : Strings.Attach.mute
            player.isMuted = item.edit.muted
            updateTrimLabel(item)
        }
    }

    /// «0:12 · 8,4 МБ»: how long the video sent is and about how large.
    private func updateTrimLabel(_ item: MediaPickItem) {
        let length = item.edit.duration(of: item.duration)
        var text = MediaTrimBar.clock(length)
        // A smaller quality is guessed from the encoder's rate; a changed picture at the original size is not guessed.
        if item.isVideo, !item.edit.changesPicture || item.quality != .original {
            let bytes = item.quality.estimatedBytes(duration: length, originalBytes: item.sourceBytes, originalDuration: item.duration)
            if bytes > 0 { text += " · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        }
        trimLabel.text = text
    }

    /// «720p ▾» under a video: the sizes it can go at, each with about how large it becomes.
    private func updateQualityMenu(_ item: MediaPickItem) {
        let length = item.edit.duration(of: item.duration), bytes = item.sourceBytes
        qualityButton.configuration?.attributedTitle = AttributedString(item.quality.title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 13, weight: .heavy)]))
        qualityButton.configuration?.baseForegroundColor = .white
        qualityButton.menu = UIMenu(title: Strings.Attach.quality, children: item.qualities.reversed().map { quality in
            let size = quality.estimatedBytes(duration: length, originalBytes: bytes, originalDuration: item.duration)
            let title = bytes > 0 ? Strings.Attach.qualitySize(quality.title, ByteCountFormatter.string(fromByteCount: size, countStyle: .file)) : quality.title
            return UIAction(title: title, state: quality == item.quality ? .on : .off) { [weak self, weak item] _ in
                guard let self, let item else { return }
                UISelectionFeedbackGenerator().selectionChanged()
                item.chosenQuality = quality
                self.update()
            }
        })
        qualityButton.accessibilityValue = item.quality.title
    }

    @objc private func hdTapped() {
        hd.toggle()
        UISelectionFeedbackGenerator().selectionChanged()
        update()
        show(notice: hd ? Strings.Attach.hdOn : Strings.Attach.hdOff)
    }

    /// The cover: a frame of the part kept, picked on a sheet.
    @objc private func coverTapped() {
        guard let item = current, let asset = item.asset else { return }
        player.pause(); pageState()
        let start = item.edit.trim?.lowerBound ?? 0, end = item.edit.trim?.upperBound ?? item.duration
        let picker = MediaCoverPicker(asset: asset, range: start...max(start, end), time: item.coverTime)
        picker.onPick = { [weak self, weak item] time in
            guard let self, let item else { return }
            item.cover = time
            self.edited(item)
        }
        whenFree { [weak self] in if let self, !self.finished { self.present(picker, animated: true) } }
    }

    /// The strip's and the pages' pictures, made in order, the current page first.
    private func loadPictures() {
        let order = [index] + items.indices.filter { $0 != index }
        let wanted = order.map { items[$0] }
        Task { [weak self] in
            for item in wanted {
                guard let self else { return }
                if item.preview == nil {
                    let look = item.look
                    item.preview = await MediaPickPictures.picture(item, edge: 1600)
                    item.previewLook = look
                }
                if item.thumbnail == nil { item.thumbnail = item.preview.flatMap { Self.thumbnail($0) } }
                self.refresh(item)
            }
        }
    }

    private static func thumbnail(_ image: UIImage) -> UIImage {
        let side: CGFloat = 138
        let scale = max(side / image.size.width, side / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
    }

    /// An item's pictures changed: its page and its thumbnail show them.
    private func refresh(_ item: MediaPickItem) {
        guard let position = items.firstIndex(where: { $0 === item }) else { return }
        let path = IndexPath(item: position, section: 0)
        (pager.cellForItem(at: path) as? MediaReviewPage)?.show(item, player: position == index ? player : nil)
        (rail.cellForItem(at: path) as? MediaReviewThumb)?.show(item, selected: position == index, number: position + 1, skipped: skipped.contains(ObjectIdentifier(item)))
    }

    /// The edits changed: the pictures are made again.
    private func edited(_ item: MediaPickItem) {
        let edge = 1600
        Task { [weak self] in
            let look = item.look
            let picture = await MediaPickPictures.picture(item, edge: edge)
            // Changed again meanwhile: that change makes its own.
            guard look == item.look else { return }
            item.preview = picture
            item.previewLook = look
            item.thumbnail = picture.map { Self.thumbnail($0) }
            self?.refresh(item)
        }
    }

    private func select(_ position: Int, scroll: Bool) {
        guard items.indices.contains(position) else { return }
        let changed = position != index
        index = position
        if scroll { pager.setContentOffset(CGPoint(x: CGFloat(position) * pager.bounds.width, y: 0), animated: false) }
        if changed { player.pause(); attachPlayer() }
        update()
        rail.reloadData()
        rail.scrollToItem(at: IndexPath(item: position, section: 0), at: .centeredHorizontally, animated: true)
    }

    // MARK: Video

    /// The current page's video in the player, from the start of its trim.
    private func attachPlayer() {
        if let endObserver { player.removeTimeObserver(endObserver); self.endObserver = nil }
        if let timeObserver { player.removeTimeObserver(timeObserver); self.timeObserver = nil }
        guard let item = current, let asset = item.asset else { player.replaceCurrentItem(with: nil); return }
        let playerItem = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: playerItem)
        // The video plays as it will be sent: cropped, coloured and drawn on.
        let edit = item.edit, size = item.pixelSize
        if edit.changesPicture {
            Task { [weak playerItem] in
                let overlay = await Task.detached(priority: .userInitiated) { MediaPickRender.videoOverlay(edit, size: size) }.value
                guard let composition = try? await MediaEditRendering.videoComposition(asset, edit: edit, overlay: overlay) else { return }
                playerItem?.videoComposition = composition
            }
        }
        player.isMuted = item.edit.muted
        seek(item.edit.trim?.lowerBound ?? 0)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.ticked(time) }
        }
        refresh(item)
    }

    /// The player's clock: the line on the trim bar, and a stop at the trim's end.
    private func ticked(_ time: CMTime) {
        guard let item = current, item.isVideo else { return }
        trimBar.playhead = player.rate > 0 ? time.seconds : nil
        let end = item.edit.trim?.upperBound ?? item.duration
        if player.rate > 0, time.seconds >= end - 0.02 { player.pause(); seek(item.edit.trim?.lowerBound ?? 0); pageState() }
    }

    private func seek(_ seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func pageState() {
        (pager.cellForItem(at: IndexPath(item: index, section: 0)) as? MediaReviewPage)?.playing = player.rate > 0
    }

    @objc private func pageTapped() {
        if caption.isFirstResponder { caption.resignFirstResponder(); return }
        guard let item = current, item.isVideo else { return }
        if player.rate > 0 { player.pause() } else {
            let time = player.currentTime().seconds, end = item.edit.trim?.upperBound ?? item.duration
            if time >= end - 0.05 || time < (item.edit.trim?.lowerBound ?? 0) { seek(item.edit.trim?.lowerBound ?? 0) }
            player.play()
        }
        pageState()
    }

    private func trimmed(_ start: Double, _ end: Double, handle: MediaTrimBar.Handle, ended: Bool) {
        guard let item = current else { return }
        player.pause(); pageState()
        if !ended { seek(handle == .start ? start : end); return }
        var next = item.edit
        next.trim = MediaEdit.clampedTrim(start...end, duration: item.duration)
        item.history.apply(next)
        seek(next.trim?.lowerBound ?? 0)
        updateTrimLabel(item)
        edited(item)
    }

    @objc private func muteTapped() {
        guard let item = current else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        var next = item.edit
        next.muted.toggle()
        item.history.apply(next)
        update()
        refresh(item)
    }

    // MARK: Actions

    /// The editor over the review screen on the tool tapped, for a photo or a video (its frame where the trim starts
    /// stands for it).
    private func edit(_ tab: MediaEditorController.Tab) {
        guard let item = current else { return }
        caption.resignFirstResponder()
        player.pause(); pageState()
        toolButtons.forEach { $0.isEnabled = false }
        Task { [weak self] in
            let base = await MediaPickPictures.editorBase(item)
            guard let self else { return }
            self.toolButtons.forEach { $0.isEnabled = true }
            guard let base, !self.finished else { return }
            let editor = MediaEditorController(base: base, history: item.history, tab: tab)
            editor.onDone = { [weak self] history in
                // The trim and the sound are the review screen's; the editor keeps them as they were.
                var current = history.current
                current.trim = item.edit.trim; current.muted = item.edit.muted
                var kept = history
                kept.apply(current)
                item.history = kept
                self?.edited(item)
                if item === self?.current { self?.attachPlayer() }
            }
            // The editor just closed may still be fading.
            self.whenFree { [weak self] in if let self, !self.finished { self.present(editor, animated: true) } }
        }
    }

    // MARK: Selection

    private var sending: [MediaPickItem] { items.filter { !skipped.contains(ObjectIdentifier($0)) } }

    /// The circle: in or out of what is sent.
    @objc private func selectTapped() {
        guard let item = current else { return }
        let key = ObjectIdentifier(item)
        if skipped.contains(key) {
            guard sending.count < limit else { UINotificationFeedbackGenerator().notificationOccurred(.warning); return }
            skipped.remove(key)
        } else { skipped.insert(key) }
        UISelectionFeedbackGenerator().selectionChanged()
        update()
        rail.reloadData()
    }

    private func updateSelection() {
        guard let item = current else { return }
        let number = sending.firstIndex { $0 === item }.map { $0 + 1 }
        selectCircle.text = number.map(String.init)
        selectCircle.backgroundColor = number == nil ? UIColor.black.withAlphaComponent(0.25) : .pairxAccentFill
        selectCircle.layer.borderColor = UIColor.white.cgColor
        selectButton.accessibilityValue = number.map(String.init)
        selectButton.accessibilityTraits = number == nil ? .button : [.button, .selected]
        // Nothing left to send: the send button waits.
        sendButton.isEnabled = !sending.isEmpty
        sendButton.alpha = sending.isEmpty ? 0.4 : 1
    }

    @objc private func groupTapped() {
        grouped.toggle()
        UISelectionFeedbackGenerator().selectionChanged()
        update()
        show(notice: grouped ? Strings.Attach.groupedOn : Strings.Attach.groupedOff)
    }

    private func show(notice text: String) {
        notice.text = text
        notice.layer.removeAllAnimations()
        // A reason of a few lines (slow mode, a full queue) stays long enough to be read.
        let stay = max(1.4, Double(text.count) / 18)
        UIView.animate(withDuration: 0.2) { self.notice.alpha = 1 } completion: { [notice] finished in
            // Shown again meanwhile, its earlier showing does not hide it.
            guard finished, notice.text == text else { return }
            UIView.animate(withDuration: 0.3, delay: stay) { notice.alpha = 0 }
        }
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    @objc private func closeTapped() {
        let changed = items.contains { !$0.edit.isIdentity } || !caption.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard changed else { finish(send: false); return }
        let sheet = UIAlertController(title: Strings.Attach.discardQuestion, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: Strings.Attach.discard, style: .destructive) { [weak self] _ in self?.finish(send: false) })
        sheet.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }

    @objc private func sendTapped() { finish(send: true) }

    private func finish(send: Bool, asFiles: Bool = false) {
        guard !finished else { return }
        let items = sending, text = String(caption.text.prefix(OutboxLimits.textCodePoints)), grouped = grouped
        let options = MediaSendOptions(hd: hd && hdAllowed, asFiles: asFiles)
        if send, let reason = refusal?(items, text, grouped, options) { show(notice: reason); return }
        finished = true
        player.pause()
        if send { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        caption.resignFirstResponder()
        // The buttons go first and the screen fades: glass controls slid down with the screen lagged behind it.
        UIView.animate(withDuration: 0.12, animations: { self.chrome.forEach { $0.alpha = 0 } }) { _ in
            self.modalTransitionStyle = .crossDissolve
            if send, let closeAll = self.closeAll { closeAll() } else { self.dismiss(animated: true) }
        }
        if send { onSend?(items, text, grouped, options) } else { onCancel?() }
    }

    // MARK: Reordering

    @objc private func reorder(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            guard let path = rail.indexPathForItem(at: gesture.location(in: rail)) else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            rail.beginInteractiveMovementForItem(at: path)
        case .changed:
            var point = gesture.location(in: rail)
            point.y = rail.bounds.midY
            rail.updateInteractiveMovementTargetPosition(point)
        case .ended: rail.endInteractiveMovement()
        default: rail.cancelInteractiveMovement()
        }
    }
}

// MARK: - Collections

extension MediaReviewController: UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDelegateFlowLayout {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let item = items[indexPath.item]
        if collectionView === pager {
            let page = collectionView.dequeueReusableCell(withReuseIdentifier: "page", for: indexPath) as! MediaReviewPage
            page.show(item, player: indexPath.item == index ? player : nil)
            return page
        }
        let thumb = collectionView.dequeueReusableCell(withReuseIdentifier: "thumb", for: indexPath) as! MediaReviewThumb
        thumb.show(item, selected: indexPath.item == index, number: indexPath.item + 1, skipped: skipped.contains(ObjectIdentifier(item)))
        return thumb
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard collectionView === rail else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        select(indexPath.item, scroll: true)
    }

    func collectionView(_ collectionView: UICollectionView, canMoveItemAt indexPath: IndexPath) -> Bool { collectionView === rail }

    func collectionView(_ collectionView: UICollectionView, moveItemAt source: IndexPath, to destination: IndexPath) {
        let shown = current
        let moved = items.remove(at: source.item)
        items.insert(moved, at: destination.item)
        index = shown.flatMap { item in items.firstIndex { $0 === item } } ?? 0
        pager.reloadData()
        pager.layoutIfNeeded()
        pager.contentOffset = CGPoint(x: CGFloat(index) * pager.bounds.width, y: 0)
        update()
        // The numbers follow the new order.
        DispatchQueue.main.async { self.rail.reloadData() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === pager, pager.bounds.width > 0 else { return }
        select(Int((pager.contentOffset.x / pager.bounds.width).rounded()), scroll: false)
    }
}

extension MediaReviewController: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) {
        placeholder.isHidden = !textView.text.isEmpty
        // Up to five lines, then it scrolls.
        let line = textView.font?.lineHeight ?? 20
        let fitting = textView.sizeThatFits(CGSize(width: textView.bounds.width, height: .greatestFiniteMagnitude)).height
        let height = min(max(40, fitting), line * 5 + 20)
        textView.isScrollEnabled = fitting > height
        captionHeight?.constant = height
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        let next = (textView.text as NSString).replacingCharacters(in: range, with: text)
        return next.unicodeScalars.count <= OutboxLimits.textCodePoints
    }
}

// MARK: - Cells

/// One item at full size: the photo as edited, or the video with its player.
private final class MediaReviewPage: UICollectionViewCell {
    private let imageView = UIImageView()
    private let playerView = PlayerView()
    private let playIcon = UIImageView(image: UIImage(systemName: "play.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 30, weight: .bold)))
    private let playBackground = PairxGlass.view(interactive: false)
    /// A photo has nothing to play: coming back from the editor put the button over it.
    private var isVideo = false
    var playing = false { didSet { playBackground.isHidden = playing || !isVideo } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        playerView.playerLayer.videoGravity = .resizeAspect
        playerView.isHidden = true
        playIcon.tintColor = .white
        playIcon.contentMode = .center
        playBackground.layer.cornerRadius = 32
        playBackground.clipsToBounds = true
        if !PairxGlass.available { playBackground.backgroundColor = UIColor.black.withAlphaComponent(0.45) }
        playBackground.contentView.addSubview(playIcon)
        playBackground.isAccessibilityElement = true
        playBackground.accessibilityLabel = Strings.Attach.play
        [imageView, playerView, playBackground].forEach { contentView.addSubview($0) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = contentView.bounds.insetBy(dx: 8, dy: 0)
        imageView.frame = area
        playerView.frame = area
        playBackground.frame = CGRect(x: contentView.bounds.midX - 32, y: contentView.bounds.midY - 32, width: 64, height: 64)
        playIcon.frame = playBackground.bounds.offsetBy(dx: 2, dy: 0)
    }

    func show(_ item: MediaPickItem, player: AVPlayer?) {
        imageView.image = item.preview
        let video = item.isVideo
        isVideo = video
        playBackground.isHidden = !video || (player?.rate ?? 0) > 0
        playerView.isHidden = !video || player == nil
        if video, let player { playerView.playerLayer.player = player } else { playerView.playerLayer.player = nil }
        // The frame stays under the player until the video draws its own.
        imageView.isHidden = false
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        playerView.playerLayer.player = nil
        imageView.image = nil
    }

    private final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

/// A thumbnail of the strip, with its place in the order and a mark when edited.
private final class MediaReviewThumb: UICollectionViewCell {
    private let imageView = UIImageView()
    private let mark = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 8
        imageView.layer.cornerCurve = .continuous
        imageView.backgroundColor = UIColor(white: 0.2, alpha: 1)
        mark.tintColor = .white
        mark.contentMode = .center
        mark.layer.shadowColor = UIColor.black.cgColor
        mark.layer.shadowOpacity = 0.6
        mark.layer.shadowRadius = 2
        mark.layer.shadowOffset = .zero
        contentView.addSubview(imageView)
        contentView.addSubview(mark)
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        imageView.frame = contentView.bounds
        mark.frame = CGRect(x: contentView.bounds.maxX - 18, y: contentView.bounds.maxY - 18, width: 16, height: 16)
    }

    /// `skipped`: left out with the circle, so not sent: dimmed.
    func show(_ item: MediaPickItem, selected: Bool, number: Int, skipped: Bool = false) {
        imageView.image = item.thumbnail
        imageView.layer.borderWidth = selected ? 2 : 0
        imageView.layer.borderColor = UIColor.white.cgColor
        imageView.alpha = skipped ? 0.3 : (selected ? 1 : 0.7)
        let symbol = item.edit.isIdentity ? (item.isVideo ? "video.fill" : nil) : (item.isVideo ? "scissors" : "crop")
        mark.image = symbol.map { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)) } ?? nil
        accessibilityLabel = "\(number)" + (item.edit.isIdentity ? "" : ", " + Strings.Attach.edited)
        accessibilityTraits = selected ? [.button, .selected] : .button
    }

    override func prepareForReuse() { super.prepareForReuse(); imageView.image = nil }
}

/// The words over the photo: a capsule a little wider than its text, also in several lines.
private final class ReviewNotice: UILabel {
    private static let insets = UIEdgeInsets(top: 7, left: 14, bottom: 7, right: 14)
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: Self.insets)) }
    override func textRect(forBounds bounds: CGRect, limitedToNumberOfLines lines: Int) -> CGRect {
        super.textRect(forBounds: bounds.inset(by: Self.insets), limitedToNumberOfLines: lines)
            .inset(by: UIEdgeInsets(top: -Self.insets.top, left: -Self.insets.left, bottom: -Self.insets.bottom, right: -Self.insets.right))
    }
}
