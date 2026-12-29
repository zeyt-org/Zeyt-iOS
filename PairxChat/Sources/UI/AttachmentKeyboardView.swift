// Adapted from Oplexx AttachmentKeyboardView.swift; reference in native/PairxChat/Upstream.
import Photos
import UIKit

protocol AttachmentKeyboardDelegate: AnyObject {
    /// Photos and videos picked in the panel, by their library ids in the order picked: sent at once, or opened on the
    /// review screen first (`review`).
    func didChooseRecentMedia(_ ids: [String], review: Bool)
    /// «Все фото»: the photo library, photos and videos together.
    func didTapPhotos()
}

/// «Фото» of the «+» menu: the recent photos and videos in place of the system keyboard, as Messages' photos under the
/// field. Top: the grid. Bottom: «Все фото», the whole library (the camera, files and the rest are in the menu itself).
final class AttachmentKeyboardView: UIInputView {

    weak var delegate: AttachmentKeyboardDelegate?

    private let recentPhotosGrid: RecentPhotosGrid
    private let allPhotosButton = UIButton(type: .system)
    /// Over the buttons while something is picked: «Изменить» and «Отправить N».
    private let selectionBar = MediaSelectionBar()
    private var cachedKeyboardHeight: CGFloat = SystemKeyboardHeight.current
    private var topConstraint: NSLayoutConstraint?
    private var heightConstraint: NSLayoutConstraint?
    private var lastLayoutWidth: CGFloat = 0

    private struct SizeClassKey: Hashable {
        let horizontal: UIUserInterfaceSizeClass
        let vertical: UIUserInterfaceSizeClass
    }

    private static var cachedKeyboardHeights: [SizeClassKey: CGFloat] = [:]

    private var topInset: CGFloat {
        // Close to the input above, as the system keyboard sits: a wide empty band left the photos floating.
        guard #available(iOS 26, *) else { return 12 }
        return traitCollection.verticalSizeClass == .compact ? 12 : 18
    }

    // MARK: - Init

    /// `limit`: how many photos and videos one send takes here.
    init(delegate: AttachmentKeyboardDelegate?, limit: Int = OutboxLimits.albumItems) {
        self.delegate = delegate
        recentPhotosGrid = RecentPhotosGrid(limit: limit)
        super.init(frame: CGRect(x: 0, y: 0, width: UIScreen.main.bounds.width, height: SystemKeyboardHeight.current), inputViewStyle: .default)

        backgroundColor = .clear
        allowsSelfSizing = true

        // Create height constraint immediately (Signal: CustomKeyboard creates it in init)
        let hc = heightAnchor.constraint(equalToConstant: cachedKeyboardHeight)
        hc.isActive = true
        heightConstraint = hc

        recentPhotosGrid.onChoose = { [weak self] ids, review in
            guard let self, self.superview != nil else { return }
            self.delegate?.didChooseRecentMedia(ids, review: review)
        }
        recentPhotosGrid.onSelectionChange = { [weak self] count in self?.showSelection(count) }
        selectionBar.onEdit = { [weak self] in
            guard let self, self.superview != nil else { return }
            self.delegate?.didChooseRecentMedia(self.recentPhotosGrid.selection, review: true)
        }
        selectionBar.onSend = { [weak self] in
            guard let self, self.superview != nil else { return }
            self.delegate?.didChooseRecentMedia(self.recentPhotosGrid.selection, review: false)
        }

        // As wide as the send bar that takes its place while something is picked, on the same glass.
        var all = PairxGlass.button()
        all.title = Strings.Attach.allPhotos
        all.image = UIImage(systemName: "photo.on.rectangle", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        all.imagePadding = 6
        all.baseForegroundColor = .label
        allPhotosButton.configuration = all
        allPhotosButton.addAction(UIAction { [weak self] _ in self?.delegate?.didTapPhotos() }, for: .touchUpInside)
        let footer = UIView()
        footer.addSubview(allPhotosButton)
        allPhotosButton.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            allPhotosButton.topAnchor.constraint(equalTo: footer.topAnchor),
            allPhotosButton.bottomAnchor.constraint(equalTo: footer.bottomAnchor, constant: -8),
            allPhotosButton.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 16),
            allPhotosButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -16),
            allPhotosButton.heightAnchor.constraint(equalToConstant: 50),
        ])

        let stack = UIStackView(arrangedSubviews: [recentPhotosGrid, footer])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(stack)
        let topConstraint = stack.topAnchor.constraint(equalTo: topAnchor, constant: topInset)
        self.topConstraint = topConstraint
        NSLayoutConstraint.activate([
            topConstraint,
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor),
        ])

        footer.setContentHuggingPriority(.required, for: .vertical)
        footer.setContentCompressionResistancePriority(.required, for: .vertical)

        selectionBar.translatesAutoresizingMaskIntoConstraints = false
        selectionBar.isHidden = true
        addSubview(selectionBar)
        NSLayoutConstraint.activate([
            selectionBar.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            selectionBar.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            selectionBar.centerYAnchor.constraint(equalTo: allPhotosButton.centerYAnchor),
        ])
    }

    /// «Все фото» gives way to the send bar while something is picked, and comes back when nothing is.
    private func showSelection(_ count: Int) {
        let picking = count > 0
        selectionBar.count = count
        guard picking == allPhotosButton.isUserInteractionEnabled else { return }
        allPhotosButton.isUserInteractionEnabled = !picking
        selectionBar.isHidden = false
        UIView.animate(withDuration: 0.2, animations: {
            self.allPhotosButton.alpha = picking ? 0 : 1
            self.selectionBar.alpha = picking ? 1 : 0
        }, completion: { _ in
            // As things are now: a pick taken back and made again at once left the bar hidden for a moment.
            self.selectionBar.isHidden = self.allPhotosButton.isUserInteractionEnabled
        })
    }

    required init?(coder: NSCoder) { fatalError() }

    func setSystemKeyboardHeight(_ height: CGFloat, forTraitCollection traitCollection: UITraitCollection) {
        guard height > 170 else { return }
        let key = SizeClassKey(horizontal: traitCollection.horizontalSizeClass, vertical: traitCollection.verticalSizeClass)
        Self.cachedKeyboardHeights[key] = height
    }

    static func hasCachedHeight(for traitCollection: UITraitCollection) -> Bool {
        let key = SizeClassKey(horizontal: traitCollection.horizontalSizeClass, vertical: traitCollection.verticalSizeClass)
        return cachedKeyboardHeights[key] != nil
    }

    func updateHeightForPresentation() {
        let key = SizeClassKey(horizontal: traitCollection.horizontalSizeClass, vertical: traitCollection.verticalSizeClass)
        if let cachedHeight = Self.cachedKeyboardHeights[key] {
            cachedKeyboardHeight = cachedHeight
            // Signal: activate height constraint + allowsSelfSizing together
            allowsSelfSizing = true
            if let hc = heightConstraint {
                hc.constant = cachedKeyboardHeight
            } else {
                let hc = heightAnchor.constraint(equalToConstant: cachedKeyboardHeight)
                hc.isActive = true
                heightConstraint = hc
            }
        } else {
            // No cached height — let system auto-size
            allowsSelfSizing = false
            heightConstraint?.isActive = false
        }
    }

    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)
        if newSuperview != nil {
            willPresent()
        } else {
            recentPhotosGrid.cancelPendingCallbacks()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard abs(lastLayoutWidth - bounds.width) > 0.5 else { return }
        lastLayoutWidth = bounds.width
        recentPhotosGrid.updateLayout(for: bounds.width)
        if bounds.height > 170, abs(cachedKeyboardHeight - bounds.height) > 2 {
            cachedKeyboardHeight = bounds.height
            heightConstraint?.constant = bounds.height
        }
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.superview != nil {
                self.wasPresented()
            }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.userInterfaceStyle != previousTraitCollection?.userInterfaceStyle { setNeedsLayout() }
        guard
            previousTraitCollection?.horizontalSizeClass != traitCollection.horizontalSizeClass ||
            previousTraitCollection?.verticalSizeClass != traitCollection.verticalSizeClass
        else { return }
        topConstraint?.constant = topInset
        updateHeightForPresentation()
    }

    // MARK: - Presentation lifecycle

    private func willPresent() {
        updateHeightForPresentation()
        recentPhotosGrid.prepareForPresentation()
    }

    private func wasPresented() {
        recentPhotosGrid.performPresentationAnimation()
    }
}

// MARK: - Recent Photos Grid

final class RecentPhotosGrid: UIView, UICollectionViewDataSource, UICollectionViewDelegate {

    /// Items chosen by their library ids in order: at once (`review` false) or for the review screen.
    var onChoose: (([String], Bool) -> Void)?
    var onSelectionChange: ((Int) -> Void)?
    /// What is picked, in the order picked: that is the order they are sent in.
    private(set) var selection: [String] = []
    private let limit: Int

    private var assets: PHFetchResult<PHAsset>?
    private let imageManager = PHCachingImageManager()
    private var cellSize = CGSize(width: 88, height: 88)
    private var callbackGeneration = 0
    private let fallbackLabel = UILabel()
    /// Over «Нет доступа к фото», where the panel is tall enough: the bird at the closed shutter.
    private let fallbackBird = PairxAnimationView()
    private var fallbackCentre: NSLayoutConstraint?
    private static let birdSide: CGFloat = 120
    /// Under «Нет доступа к фото»: the way to allow it, instead of a dead end.
    private let settingsButton: UIButton = {
        var config = PairxGlass.button()
        config.title = Strings.Chat.openSettings
        config.baseForegroundColor = .pairxAccent
        config.buttonSize = .small
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        })
        button.isHidden = true
        return button
    }()

    private lazy var collectionView: UICollectionView = {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .horizontal
        layout.itemSize = cellSize
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 4
        layout.sectionInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)

        let cv = UICollectionView(frame: .zero, collectionViewLayout: layout)
        cv.backgroundColor = .clear
        cv.showsHorizontalScrollIndicator = false
        cv.dataSource = self
        cv.delegate = self
        cv.register(PhotoCell.self, forCellWithReuseIdentifier: "PhotoCell")
        return cv
    }()

    init(limit: Int) {
        self.limit = max(1, limit)
        super.init(frame: .zero)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(collectionView)
        fallbackLabel.textAlignment = .center
        fallbackLabel.textColor = .secondaryLabel
        fallbackLabel.font = .preferredFont(forTextStyle: .footnote)
        fallbackLabel.numberOfLines = 2
        fallbackLabel.isHidden = true
        fallbackLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(fallbackLabel)
        settingsButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(settingsButton)
        fallbackBird.isHidden = true
        fallbackBird.translatesAutoresizingMaskIntoConstraints = false
        addSubview(fallbackBird)
        let centre = fallbackLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
        fallbackCentre = centre
        NSLayoutConstraint.activate([
            centre,
            fallbackBird.centerXAnchor.constraint(equalTo: centerXAnchor),
            fallbackBird.bottomAnchor.constraint(equalTo: fallbackLabel.topAnchor, constant: -6),
            fallbackBird.widthAnchor.constraint(equalToConstant: Self.birdSide),
            fallbackBird.heightAnchor.constraint(equalToConstant: Self.birdSide),
            settingsButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            settingsButton.topAnchor.constraint(equalTo: fallbackLabel.bottomAnchor, constant: 10),
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
            fallbackLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            fallbackLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 20),
            fallbackLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -20),
        ])
        fetchPhotos()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func fetchPhotos() {
        callbackGeneration &+= 1
        let generation = callbackGeneration
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized, .limited:
            loadAssets()
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] newStatus in
                if newStatus == .authorized || newStatus == .limited {
                    DispatchQueue.main.async {
                        guard let self, self.callbackGeneration == generation else { return }
                        self.loadAssets()
                    }
                } else {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.callbackGeneration == generation else { return }
                        self.showFallback(Strings.Attach.noPhotoAccess)
                    }
                }
            }
        default:
            showFallback(Strings.Attach.noPhotoAccess)
        }
    }

    private func loadAssets() {
        let opts = PHFetchOptions()
        opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        opts.fetchLimit = 60
        // Photos and videos together, newest first, as the library shows them.
        opts.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        assets = PHAsset.fetchAssets(with: opts)
        collectionView.reloadData()
        showFallback(assets?.count == 0 ? Strings.Attach.noPhotos : nil)
    }

    func updateLayout(for width: CGFloat) { setNeedsLayout() }

    /// The photos fill the height the keyboard leaves them, in two rows when they fit (as Signal's grid), so the
    /// panel reads as a gallery and not as one small strip in an empty band.
    override func layoutSubviews() {
        super.layoutSubviews()
        placeFallbackBird()
        let height = bounds.height
        guard height > 0, let layout = collectionView.collectionViewLayout as? UICollectionViewFlowLayout else { return }
        let rows: CGFloat = height >= 2 * 76 + 4 ? 2 : 1
        let size = floor(min(140, (height - 4 * (rows - 1)) / rows))
        guard size > 0, abs(layout.itemSize.width - size) > 0.5 else { return }
        cellSize = CGSize(width: size, height: size)
        layout.itemSize = cellSize
        layout.invalidateLayout()
    }

    func cancelPendingCallbacks() { callbackGeneration &+= 1 }

    private func showFallback(_ message: String?) {
        fallbackLabel.text = message
        fallbackLabel.isHidden = message == nil
        settingsButton.isHidden = message == nil
        collectionView.isHidden = message != nil
        setNeedsLayout()
    }

    /// The bird only for a denied library, and only with room for it, the label and «Открыть настройки» together; the three
    /// stay centred as one.
    private func placeFallbackBird() {
        let shown = fallbackLabel.text == Strings.Attach.noPhotoAccess && !fallbackLabel.isHidden && bounds.height >= Self.birdSide + 130
        fallbackBird.isHidden = !shown
        fallbackCentre?.constant = shown ? Self.birdSide / 2 - 14 : 0
        if shown { fallbackBird.show(.accessPhotos, dark: traitCollection.userInterfaceStyle == .dark) }
    }

    // MARK: DataSource

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        assets?.count ?? 0
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "PhotoCell", for: indexPath) as! PhotoCell
        if let asset = assets?[indexPath.item] {
            cell.representedAssetID = asset.localIdentifier
            cell.duration = asset.mediaType == .video ? asset.duration : nil
            cell.number = selection.firstIndex(of: asset.localIdentifier).map { $0 + 1 }
            cell.onToggle = { [weak self] in self?.toggle(asset.localIdentifier) }
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.isNetworkAccessAllowed = true
            imageManager.requestImage(for: asset, targetSize: CGSize(width: cellSize.width * 2, height: cellSize.height * 2), contentMode: .aspectFill, options: options) { image, _ in
                DispatchQueue.main.async {
                    guard cell.representedAssetID == asset.localIdentifier else { return }
                    cell.imageView.image = image
                }
            }
        }
        return cell
    }

    // MARK: Delegate

    /// A tap on a photo opens it to look at and edit while nothing is picked; once something is, a tap picks too.
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let asset = assets?[indexPath.item] else { return }
        if selection.isEmpty {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onChoose?([asset.localIdentifier], true)
        } else {
            toggle(asset.localIdentifier)
        }
    }

    private func toggle(_ id: String) {
        if let position = selection.firstIndex(of: id) {
            selection.remove(at: position)
        } else {
            guard selection.count < limit else {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                UIAccessibility.post(notification: .announcement, argument: Strings.Attach.limit(limit))
                if let cell = visibleCell(id) { cell.shake() }
                return
            }
            selection.append(id)
        }
        UISelectionFeedbackGenerator().selectionChanged()
        // Every visible number follows: taking one out renumbers those after it.
        for cell in collectionView.visibleCells.compactMap({ $0 as? PhotoCell }) {
            cell.number = cell.representedAssetID.flatMap { selection.firstIndex(of: $0) }.map { $0 + 1 }
        }
        onSelectionChange?(selection.count)
    }

    private func visibleCell(_ id: String) -> PhotoCell? {
        collectionView.visibleCells.compactMap { $0 as? PhotoCell }.first { $0.representedAssetID == id }
    }

    // MARK: Animation

    func prepareForPresentation() {
        collectionView.alpha = 0
    }

    func performPresentationAnimation() {
        UIView.animate(withDuration: 0.3, delay: 0.05) {
            self.collectionView.alpha = 1
        }
    }

    // MARK: Cell

    private class PhotoCell: UICollectionViewCell {
        var representedAssetID: String?
        var onToggle: (() -> Void)?
        /// The place in the order picked; nil when not picked.
        var number: Int? { didSet { updateBadge() } }
        var duration: TimeInterval? { didSet {
            durationLabel.text = duration.map { MediaTrimBar.clock($0) }
            durationLabel.isHidden = duration == nil
        } }
        let imageView: UIImageView = {
            let iv = UIImageView()
            iv.contentMode = .scaleAspectFill
            iv.clipsToBounds = true
            iv.layer.cornerRadius = 10
            iv.layer.cornerCurve = .continuous
            return iv
        }()
        private let badge = UIButton(type: .custom)
        private let circle = UILabel()
        private let durationLabel = UILabel()

        override init(frame: CGRect) {
            super.init(frame: frame)
            imageView.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(imageView)
            circle.font = .systemFont(ofSize: 13, weight: .bold)
            circle.textColor = .pairxOnAccentFill
            circle.textAlignment = .center
            circle.layer.cornerRadius = 12
            circle.layer.borderWidth = 1.5
            circle.clipsToBounds = true
            circle.isUserInteractionEnabled = false
            circle.translatesAutoresizingMaskIntoConstraints = false
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .touchUpInside)
            badge.accessibilityLabel = Strings.Attach.select
            contentView.addSubview(badge)
            badge.addSubview(circle)
            durationLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
            durationLabel.textColor = .white
            durationLabel.layer.shadowColor = UIColor.black.cgColor
            durationLabel.layer.shadowOpacity = 0.7
            durationLabel.layer.shadowRadius = 2
            durationLabel.layer.shadowOffset = .zero
            durationLabel.isHidden = true
            durationLabel.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(durationLabel)
            NSLayoutConstraint.activate([
                imageView.topAnchor.constraint(equalTo: contentView.topAnchor),
                imageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                imageView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
                badge.topAnchor.constraint(equalTo: contentView.topAnchor),
                badge.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
                badge.widthAnchor.constraint(equalToConstant: 44),
                badge.heightAnchor.constraint(equalToConstant: 44),
                circle.topAnchor.constraint(equalTo: badge.topAnchor, constant: 6),
                circle.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -6),
                circle.widthAnchor.constraint(equalToConstant: 24),
                circle.heightAnchor.constraint(equalToConstant: 24),
                durationLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 7),
                durationLabel.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),
            ])
            updateBadge()
        }

        required init?(coder: NSCoder) { fatalError() }

        private func updateBadge() {
            let picked = number != nil
            circle.text = number.map(String.init)
            circle.backgroundColor = picked ? .pairxAccentFill : UIColor.black.withAlphaComponent(0.18)
            circle.layer.borderColor = picked ? UIColor.white.cgColor : UIColor.white.withAlphaComponent(0.95).cgColor
            UIView.animate(withDuration: 0.15) { self.imageView.transform = picked ? CGAffineTransform(scaleX: 0.92, y: 0.92) : .identity }
            badge.accessibilityValue = number.map { String($0) }
            badge.accessibilityTraits = picked ? [.button, .selected] : .button
        }

        func shake() {
            let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
            animation.values = [0, -6, 6, -4, 4, 0]
            animation.duration = 0.3
            circle.layer.add(animation, forKey: "shake")
        }

        override func prepareForReuse() {
            super.prepareForReuse()
            imageView.image = nil
            representedAssetID = nil
            onToggle = nil
            number = nil
            duration = nil
        }
    }
}
