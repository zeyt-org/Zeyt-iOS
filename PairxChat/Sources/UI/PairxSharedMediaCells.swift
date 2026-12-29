import UIKit

// The cells and layout of the shared things' page (PairxSharedMediaController): a photo grid as the system's photo picker
// draws it on iOS 26, and the system's inset grouped list for files, voice messages, links and apps.

/// A photo grid edge to edge or a system list. While the number of columns changes, the photo under the fingers stays there.
final class SharedMediaLayout: UICollectionViewCompositionalLayout {
    static let gap: CGFloat = 1
    /// The item to hold and how far its middle stands from the top of the screen.
    var anchor: (index: IndexPath, y: CGFloat)?

    static func grid(columns: Int) -> SharedMediaLayout {
        SharedMediaLayout { _, environment in
            let side = (environment.container.contentSize.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(side), heightDimension: .absolute(side)))
            let row = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(side)),
                                                         repeatingSubitem: item, count: columns)
            row.interItemSpacing = .fixed(gap)
            let section = NSCollectionLayoutSection(group: row)
            section.interGroupSpacing = gap
            return section
        }
    }

    static func list(separator: UIColor) -> SharedMediaLayout {
        SharedMediaLayout { _, environment in
            var list = UICollectionLayoutListConfiguration(appearance: .insetGrouped)
            list.backgroundColor = .clear
            list.separatorConfiguration.color = separator
            let section = NSCollectionLayoutSection.list(using: list, layoutEnvironment: environment)
            section.contentInsets.top = 8
            return section
        }
    }

    override func targetContentOffset(forProposedContentOffset proposed: CGPoint) -> CGPoint {
        guard let anchor, let view = collectionView, let frame = layoutAttributesForItem(at: anchor.index)?.frame else {
            return super.targetContentOffset(forProposedContentOffset: proposed)
        }
        let top = -view.contentInset.top, bottom = max(top, collectionViewContentSize.height + view.contentInset.bottom - view.bounds.height)
        return CGPoint(x: proposed.x, y: min(bottom, max(top, frame.midY - anchor.y)))
    }
}

/// A photo or a video's first frame, with the video's length in the corner. Thumbnails go through the chat's media
/// session, never an unauthenticated request.
final class SharedPhotoCell: UICollectionViewCell {
    let photoView = UIImageView()
    private let length = UILabel()
    private var task: Task<Void, Never>?
    private var represented = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        photoView.contentMode = .scaleAspectFill; photoView.clipsToBounds = true
        // Masks, not constraints: they follow the cell inside the animation that changes the columns.
        photoView.frame = contentView.bounds; photoView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        length.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold); length.textColor = .white
        length.layer.shadowColor = UIColor.black.cgColor; length.layer.shadowOpacity = 0.6
        length.layer.shadowRadius = 2; length.layer.shadowOffset = .zero
        length.autoresizingMask = [.flexibleLeftMargin, .flexibleTopMargin]
        contentView.addSubview(photoView); contentView.addSubview(length)
        isAccessibilityElement = true; accessibilityTraits = .button; accessibilityHint = Strings.Profile.openHint
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { task?.cancel() }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel(); task = nil; represented = ""; photoView.image = nil
    }

    override var isHighlighted: Bool { didSet { contentView.alpha = isHighlighted ? 0.7 : 1 } }

    func configure(_ message: PairxMessage, palette: PairxChatPalette) {
        task?.cancel(); task = nil
        represented = message.id
        let video = message.media?.kind == "video"
        photoView.backgroundColor = palette.secondary
        length.text = video ? (message.media?.metadata?.duration).map { GroupMediaLoader.duration(Double($0.rounded())) } : nil
        length.isHidden = length.text == nil
        length.sizeToFit()
        length.frame.origin = CGPoint(x: contentView.bounds.width - length.bounds.width - 6, y: contentView.bounds.height - length.bounds.height - 4)
        let day = GroupMediaLoader.day(message.created_at)
        accessibilityLabel = video ? Strings.Media.videoOn(day) : Strings.Media.photoOn(day)
        guard let address = message.attachment_thumb_url, let url = URL(string: address), AttachmentURL.canLoad(url) else { photoView.image = nil; return }
        if let cached = ImageCache.shared.getFromMemory(address) { photoView.image = cached; return }
        photoView.image = nil
        let id = message.id
        task = Task { [weak self] in
            guard let image = await GroupMediaLoader.image(address), !Task.isCancelled, let self, self.represented == id else { return }
            self.photoView.image = image
        }
    }

    /// The picture is in the viewer: its tile is empty, with no length over nothing. Back, the picture is there at once,
    /// under the flight that lands on it, and the length comes softly.
    func setPhotoHidden(_ hidden: Bool, animated: Bool) {
        photoView.alpha = hidden ? 0 : 1
        let mark = { self.length.alpha = hidden ? 0 : 1 }
        if animated { UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction, animations: mark) }
        else { UIView.performWithoutAnimation(mark) }
    }
}

/// A file, voice message, link or app as a row of the system's list: it grows with the text size setting on its own.
final class SharedRowCell: UICollectionViewListCell {
    private let progress = UIProgressView(progressViewStyle: .bar)
    private var voiceID: String?
    private var detail = ""
    private var palette = PairxChatPalette.resolved(dark: false)

    override init(frame: CGRect) {
        super.init(frame: frame)
        progress.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(progress)
        NSLayoutConstraint.activate([
            progress.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            progress.bottomAnchor.constraint(equalTo: contentView.bottomAnchor), progress.heightAnchor.constraint(equalToConstant: 2),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// `voiceID`: the player's name of a voice message, whose row shows its playback.
    func configure(title: String, detail: String, icon: UIImage?, voiceID: String? = nil, link: Bool = false, label: String? = nil, palette: PairxChatPalette) {
        self.voiceID = voiceID; self.detail = detail; self.palette = palette
        var content = UIListContentConfiguration.subtitleCell()
        content.text = title; content.secondaryText = detail; content.image = icon
        content.textProperties.color = palette.text; content.textProperties.numberOfLines = 2
        content.textProperties.lineBreakMode = voiceID == nil && !link ? .byTruncatingMiddle : .byTruncatingTail
        content.secondaryTextProperties.color = palette.muted
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
        content.imageProperties.tintColor = palette.accent
        content.imageProperties.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .title3)
        content.imageProperties.reservedLayoutSize = CGSize(width: 30, height: 30)
        content.textToSecondaryTextVerticalPadding = 2
        content.directionalLayoutMargins.top = 10; content.directionalLayoutMargins.bottom = 10
        contentConfiguration = content
        contentView.bringSubviewToFront(progress)
        progress.isHidden = true; progress.progressTintColor = palette.accent; progress.trackTintColor = .clear
        isAccessibilityElement = true; accessibilityTraits = link ? .link : .button
        accessibilityLabel = label ?? title + ", " + detail
        accessibilityHint = Strings.Profile.openHint
        accessibilityValue = nil
        syncVoicePlayback()
    }

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        var background = UIBackgroundConfiguration.listGroupedCell().updated(for: state)
        background.backgroundColor = state.isHighlighted || state.isSelected ? palette.secondary : palette.surface
        backgroundConfiguration = background
    }

    func syncVoicePlayback() {
        guard let voiceID, var content = contentConfiguration as? UIListContentConfiguration else { return }
        let player = AudioPlayerManager.shared, active = player.currentItem?.id == voiceID
        content.image = UIImage(systemName: active && player.isPlaying ? "pause.fill" : "play.fill")
        progress.isHidden = !active; progress.progress = active ? player.progress : 0
        if active {
            accessibilityValue = player.error ?? (player.isLoading ? Strings.Profile.playerLoading : player.isPlaying ? Strings.Profile.playerPlaying : Strings.Profile.playerPaused)
            content.secondaryText = player.error != nil ? Strings.Profile.playerFailed : player.isLoading ? Strings.Common.loading
                : GroupMediaLoader.duration(max(0, Double(player.currentTime))) + " · " + detail
        } else {
            accessibilityValue = nil
            content.secondaryText = detail
        }
        contentConfiguration = content
        contentView.bringSubviewToFront(progress)
    }
}

/// A photo held in the grid, large and whole, as the Photos app shows it over its menu: the thumbnail first, then the photo.
final class SharedPhotoPreview: UIViewController {
    private let picture = UIImageView()
    private let address: String?
    private var task: Task<Void, Never>?

    init(thumbnail: UIImage, photo address: String?, within bounds: CGSize) {
        self.address = address
        super.init(nibName: nil, bundle: nil)
        picture.image = thumbnail
        picture.contentMode = .scaleAspectFill
        let size = thumbnail.size
        guard size.width > 0, size.height > 0 else { return }
        let scale = min((bounds.width - 32) / size.width, bounds.height * 0.55 / size.height)
        preferredContentSize = CGSize(width: size.width * scale, height: size.height * scale)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { task?.cancel() }

    override func loadView() { view = picture }
    override func viewDidLoad() {
        super.viewDidLoad()
        guard let address, let url = URL(string: address), AttachmentURL.canLoad(url) else { return }
        task = Task { [weak self] in
            guard let image = await GroupMediaLoader.image(address), !Task.isCancelled else { return }
            self?.picture.image = image
        }
    }
}
