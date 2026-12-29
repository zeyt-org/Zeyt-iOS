import AVFoundation
import Photos
import PhotosUI
import SwiftUI
import UIKit

/// The library as the «+» sheet shows it, newest first. The list is kept between openings and read ahead when a chat
/// opens, so the sheet comes up with its photos; it never asks for access by itself.
@MainActor
enum AttachLibrary {
    static let manager = PHCachingImageManager()
    private(set) static var recent: PHFetchResult<PHAsset>?

    static var status: PHAuthorizationStatus { PHPhotoLibrary.authorizationStatus(for: .readWrite) }
    static var readable: Bool { status == .authorized || status == .limited }

    static func refresh(then done: (() -> Void)? = nil) {
        guard readable else { recent = nil; done?(); return }
        Task {
            recent = await fetch(nil)
            done?()
        }
    }

    nonisolated static func fetch(_ album: PHAssetCollection?) async -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
        if let album { return PHAsset.fetchAssets(in: album, options: options) }
        return PHAsset.fetchAssets(with: options)
    }
}

/// The chat's «+» from iOS 26: a system sheet that grows out of «+». The photos are the sheet, edge to edge; the rest of
/// what a chat takes stands in one glass bar over them. Something picked, the same bar becomes the caption, the count and
/// the send button. Pulled up it fills the screen; with something picked it asks before it goes.
@available(iOS 26.0, *)
@MainActor
final class AttachSheetController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching,
                                   UIGestureRecognizerDelegate, UISheetPresentationControllerDelegate {
    /// Sends at once; false when nothing may go now, and the sheet stays with what was picked.
    var onSend: (([String], String) -> Bool)?
    /// Opens the review screen on these, with the caption written so far.
    var onReview: (([String], String) -> Void)?
    var onClose: (() -> Void)?
    /// Makes a screen shown in this sheet; given the way back and the closing.
    var makePage: ((AttachPage, @escaping () -> Void, @escaping ((() -> Void)?) -> Void) -> UIViewController?)?
    /// Why the last send was refused, for the notice.
    var refusal: (() -> String)?

    private let limit: Int
    private let camera: () -> Void
    private let model: AttachBarModel
    private let layout = AttachGridLayout()
    private lazy var grid = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private lazy var bar = UIHostingController(rootView: AttachBar(model: model))
    private let titleButton = UIButton(type: .system)
    private let closeButton = UIButton(type: .system)
    private let empty = UIStackView()
    private var assets: PHFetchResult<PHAsset>?
    private var picked: [String] = []
    /// What a finger drawn over the photos does: picks or lets go, as its first photo says.
    private var painting: (adds: Bool, seen: Set<String>)?
    private var rig: CameraRig?
    /// The screen in the photos' place, and the height the sheet had before it.
    private var page: UIViewController?
    private var heightBefore: UISheetPresentationController.Detent.Identifier?
    /// The picks went: a second quick tap on «send» while the sheet closes is not another message.
    private var sent = false
    /// A closing asked for while the sheet was still coming up.
    private var onceUp: (() -> Void)?
    /// Counts the albums asked for: a slower one that comes late does not take the place of the last chosen.
    private var albumAsked = 0
    private var front: [UIView] { [grid, empty, closeButton, titleButton, bar.view] }

    /// A screen inside may hold the sheet too (a poll being written).
    override var isModalInPresentation: Bool {
        get { super.isModalInPresentation || page?.isModalInPresentation == true }
        set { super.isModalInPresentation = newValue }
    }

    init(items: [AttachMenuController.Item], limit: Int, dark: Bool, source: UIView, camera: @escaping () -> Void) {
        self.limit = max(1, limit)
        self.camera = camera
        model = AttachBarModel(items: items)
        super.init(nibName: nil, bundle: nil)
        overrideUserInterfaceStyle = dark ? .dark : .light
        modalPresentationStyle = .pageSheet
        preferredTransition = .zoom { [weak source] _ in source }
        if let sheet = sheetPresentationController {
            sheet.detents = [.custom(identifier: .medium) { $0.maximumDetentValue * 0.62 }, .large()]
            sheet.prefersGrabberVisible = true
            sheet.delegate = self
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Even, not the sheet's own glass: the chat's bubbles and photos showed through it as stains between the photos.
        // The system's sheet colour, the same as of the screens that open in it: nothing flashes as they change.
        view.backgroundColor = .attachSheet
        grid.backgroundColor = .clear
        grid.dataSource = self
        grid.delegate = self
        grid.prefetchDataSource = self
        grid.alwaysBounceVertical = true
        grid.showsVerticalScrollIndicator = false
        grid.keyboardDismissMode = .interactive
        grid.contentInsetAdjustmentBehavior = .never
        grid.register(AttachPhotoCell.self, forCellWithReuseIdentifier: "photo")
        grid.register(AttachCameraCell.self, forCellWithReuseIdentifier: "camera")
        let paint = UIPanGestureRecognizer(target: self, action: #selector(paint(_:)))
        paint.delegate = self
        grid.addGestureRecognizer(paint)
        grid.panGestureRecognizer.require(toFail: paint)

        var close = UIButton.Configuration.glass()
        close.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold))
        close.baseForegroundColor = .label
        close.cornerStyle = .capsule
        closeButton.configuration = close
        closeButton.accessibilityLabel = Strings.Common.close
        closeButton.addAction(UIAction { [weak self] _ in self?.askToClose() }, for: .touchUpInside)

        titleButton.showsMenuAsPrimaryAction = true
        titleButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.albums() ?? []) }])
        show(title: Strings.Attach.photos)

        addChild(bar)
        bar.view.backgroundColor = .clear
        bar.sizingOptions = .intrinsicContentSize
        bar.safeAreaRegions = []
        empty.axis = .vertical
        empty.alignment = .center
        empty.spacing = 14
        for part in [grid, empty, closeButton, titleButton, bar.view!] as [UIView] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
        }
        bar.didMove(toParent: self)
        for (part, edge) in [(bar.view!, UIRectEdge.bottom), (closeButton, .top), (titleButton, .top)] {
            let effect = UIScrollEdgeElementContainerInteraction()
            effect.scrollView = grid
            effect.edge = edge
            part.addInteraction(effect)
        }
        view.keyboardLayoutGuide.usesBottomSafeArea = false
        let foot = bar.view.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -20)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: view.topAnchor),
            grid.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            grid.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            grid.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            closeButton.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
            closeButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            titleButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            titleButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            titleButton.heightAnchor.constraint(equalToConstant: 44),
            titleButton.leadingAnchor.constraint(greaterThanOrEqualTo: closeButton.trailingAnchor, constant: 8),
            bar.view.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            bar.view.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            foot,
            empty.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -10),
            empty.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
        ])
        model.onItem = { [weak self] index in
            guard let self, self.model.items.indices.contains(index) else { return }
            let item = self.model.items[index]
            if let page = item.page, self.show(page) { return }
            self.leave { item.run() }
        }
        model.onSend = { [weak self] in self?.send() }
        model.onEdit = { [weak self] in
            guard let self, !self.picked.isEmpty else { return }
            let ids = self.picked, caption = self.model.caption
            self.onReview?(ids, caption)
        }
        model.onFocus = { [weak self] writing in
            // Clear of the home indicator, but close over a keyboard.
            foot.constant = writing ? -8 : -20
            guard writing else { return }
            self?.sheetPresentationController?.animateChanges { self?.sheetPresentationController?.selectedDetentIdentifier = .large }
        }
        assets = AttachLibrary.recent
        reload()
        AttachLibrary.refresh { [weak self] in if self?.albumAsked == 0 { self?.took(AttachLibrary.recent) } }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let inset = UIEdgeInsets(top: 72, left: 0, bottom: view.bounds.maxY - bar.view.frame.minY + 10, right: 0)
        if grid.contentInset != inset {
            let atTop = grid.contentOffset.y <= -grid.contentInset.top + 1
            grid.contentInset = inset
            if atTop { grid.contentOffset.y = -inset.top }
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        startCamera()
        // After this pass: the coming up itself ends only then.
        if let close = onceUp { onceUp = nil; Task { @MainActor in close() } }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        stopCamera()
        if isBeingDismissed || presentingViewController == nil { onClose?(); onClose = nil }
    }

    // MARK: What is shown

    private func took(_ found: PHFetchResult<PHAsset>?) {
        // The same photos as before: nothing blinks.
        if let found, let assets, found.count == assets.count, found.firstObject?.localIdentifier == assets.firstObject?.localIdentifier {
            self.assets = found
        } else {
            assets = found
            reload()
        }
    }

    private func reload() {
        grid.reloadData()
        empty.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let readable = AttachLibrary.readable
        titleButton.isHidden = !readable
        guard !readable else { return }
        let asks = AttachLibrary.status == .notDetermined
        if !asks {
            let label = UILabel()
            label.text = Strings.Attach.noPhotoAccess
            label.font = .preferredFont(forTextStyle: .subheadline)
            label.textColor = .secondaryLabel
            label.textAlignment = .center
            label.numberOfLines = 0
            empty.addArrangedSubview(label)
        }
        var config = UIButton.Configuration.filled()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = .pairxAccentFill
        config.baseForegroundColor = .pairxOnAccentFill
        config.title = asks ? Strings.Attach.showPhotos : Strings.Chat.openSettings
        config.contentInsets = NSDirectionalEdgeInsets(top: 13, leading: 22, bottom: 13, trailing: 22)
        empty.addArrangedSubview(UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
            guard asks else {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                return
            }
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { _ in
                Task { @MainActor in AttachLibrary.refresh { self?.took(AttachLibrary.recent); self?.reload() } }
            }
        }))
    }

    private func show(title: String) {
        var config = UIButton.Configuration.glass()
        config.baseForegroundColor = .label
        config.cornerStyle = .capsule
        config.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 17, weight: .semibold)]))
        config.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold))
        config.imagePlacement = .trailing
        config.imagePadding = 5
        titleButton.configuration = config
    }

    private func albums() -> [UIMenuElement] {
        var found: [PHAssetCollection] = []
        for kind in [PHAssetCollectionSubtype.smartAlbumFavorites, .smartAlbumVideos, .smartAlbumSelfPortraits, .smartAlbumScreenshots] {
            if let album = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: kind, options: nil).firstObject { found.append(album) }
        }
        PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil).enumerateObjects { album, _, _ in found.append(album) }
        var rows: [UIMenuElement] = [UIAction(title: Strings.Attach.photos, image: UIImage(systemName: "photo.on.rectangle")) { [weak self] _ in
            self?.open(nil, title: Strings.Attach.photos)
        }]
        for album in found where PHAsset.fetchKeyAssets(in: album, options: nil)?.firstObject != nil {
            guard let title = album.localizedTitle else { continue }
            rows.append(UIAction(title: title) { [weak self] _ in self?.open(album, title: title) })
        }
        guard AttachLibrary.status == .limited else { return rows }
        let more = UIAction(title: Strings.Attach.morePhotos, image: UIImage(systemName: "plus")) { [weak self] _ in
            guard let self else { return }
            PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: self) { _ in
                Task { @MainActor in AttachLibrary.refresh { self.took(AttachLibrary.recent) } }
            }
        }
        return [UIMenu(options: .displayInline, children: rows), more]
    }

    private func open(_ album: PHAssetCollection?, title: String) {
        show(title: title)
        albumAsked += 1
        let asked = albumAsked
        Task { [weak self] in
            let found = await AttachLibrary.fetch(album)
            guard let self, self.albumAsked == asked else { return }
            self.assets = found
            self.reload()
            self.grid.contentOffset.y = -self.grid.contentInset.top
        }
    }

    private func startCamera() {
        guard rig == nil, page == nil, AVCaptureDevice.authorizationStatus(for: .video) == .authorized, CameraRig.available, !AppAudio.inCall,
              let cell = grid.cellForItem(at: IndexPath(item: 0, section: 0)) as? AttachCameraCell else { return }
        let rig = CameraRig(preview: cell.preview)
        rig.configure(microphone: false, shots: false)
        self.rig = rig
    }

    private func stopCamera() {
        rig?.stop()
        rig = nil
    }

    // MARK: Screens in the sheet

    /// The photos roll over into `page`, in the same sheet: they shrink back and melt as it comes in from the side.
    private func show(_ page: AttachPage) -> Bool {
        guard self.page == nil else { return true }
        guard let screen = makePage?(page, { [weak self] in self?.back() }, { [weak self] next in self?.leave(then: next) }) else { return false }
        view.endEditing(true)
        stopCamera()
        self.page = screen
        addChild(screen)
        screen.view.frame = view.bounds
        screen.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(screen.view)
        screen.didMove(toParent: self)
        let edge = UIPanGestureRecognizer(target: self, action: #selector(swipeBack(_:)))
        edge.name = "back"
        edge.delegate = self
        screen.view.addGestureRecognizer(edge)
        screen.view.layoutIfNeeded()
        place(screen.view, at: 0)
        heightBefore = sheetPresentationController?.selectedDetentIdentifier
        roll(to: 1)
        // A poll is written with the keyboard up: at its full height from the start.
        if page == .poll { sheetPresentationController?.animateChanges { sheetPresentationController?.selectedDetentIdentifier = .large } }
        UIAccessibility.post(notification: .screenChanged, argument: screen.view)
        return true
    }

    private func back() {
        guard let screen = page else { return }
        page = nil
        screen.view.endEditing(true)
        screen.view.isUserInteractionEnabled = false
        screen.willMove(toParent: nil)
        roll(to: 0, screen: screen.view) {
            screen.view.removeFromSuperview()
            screen.removeFromParent()
        }
        sheetPresentationController?.animateChanges { sheetPresentationController?.selectedDetentIdentifier = heightBefore ?? .medium }
        startCamera()
        UIAccessibility.post(notification: .screenChanged, argument: titleButton)
    }

    /// `share` of the way from the photos (0) to the screen (1).
    private func place(_ screen: UIView, at share: CGFloat, fading: [UIView]? = nil) {
        let still = UIAccessibility.isReduceMotionEnabled
        let fades = { (part: UIView) in fading?.contains(part) ?? true }
        if fades(screen) { screen.alpha = min(1, share * 1.4) }
        screen.transform = still ? .identity : CGAffineTransform(translationX: (1 - share) * view.bounds.width * 0.28, y: 0)
        for part in front {
            if fades(part) { part.alpha = max(0, 1 - share * 1.6) }
            part.transform = still ? .identity : CGAffineTransform(translationX: -share * view.bounds.width * 0.1, y: 0).scaledBy(x: 1 - share * 0.04, y: 1 - share * 0.04)
        }
    }

    private func roll(to share: CGFloat, screen: UIView? = nil, then done: (() -> Void)? = nil) {
        guard let screen = screen ?? page?.view else { return }
        // What leaves is gone early, so the two never lie over each other half seen.
        let leaving = share == 0 ? [screen] : front
        UIView.animate(withDuration: 0.14, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) { leaving.forEach { $0.alpha = 0 } }
        UIView.animate(springDuration: 0.42, bounce: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            place(screen, at: share, fading: share == 0 ? front : [screen])
        } completion: { _ in done?() }
    }

    @objc private func swipeBack(_ gesture: UIPanGestureRecognizer) {
        guard let screen = page?.view else { return }
        let gone = min(1, max(0, gesture.translation(in: view).x / view.bounds.width))
        switch gesture.state {
        case .changed: place(screen, at: 1 - gone)
        case .ended: if gone > 0.35 || gesture.velocity(in: view).x > 500 { back() } else { roll(to: 1) }
        case .cancelled, .failed: roll(to: 1)
        default: break
        }
    }

    /// The screen's own first page: deeper in it a swipe is its navigation's.
    private var atPageStart: Bool {
        func depth(_ controller: UIViewController) -> Int {
            max((controller as? UINavigationController)?.viewControllers.count ?? 1, controller.children.map(depth).max() ?? 1)
        }
        guard let page else { return false }
        return depth(page) <= 1 && !page.isModalInPresentation
    }

    // MARK: Leaving

    private func leave(then run: (() -> Void)? = nil) {
        // Closing already: a second quick tap on a row would run it twice.
        guard !isBeingDismissed else { return }
        view.endEditing(true)
        presentingViewController?.dismiss(animated: true, completion: run)
        // iOS may turn down a closing asked for while the sheet still comes up: it goes the moment it is up.
        if isBeingPresented, !isBeingDismissed { onceUp = { [weak self] in self?.leave(then: run) } }
    }

    private func askToClose() {
        guard !picked.isEmpty else { leave(); return }
        let alert = UIAlertController(title: Strings.Attach.discardQuestion, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Strings.Attach.discard, style: .destructive) { [weak self] _ in self?.leave() })
        // «Отмена» and «×» again at once: the question comes back as the last one has gone.
        whenFree { [weak self] in self?.present(alert, animated: true) }
    }

    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
        // A screen inside asks for itself, by its own button.
        if page == nil { askToClose() }
    }

    private func send() {
        guard !picked.isEmpty, !sent, let onSend else { return }
        // The chat is taken at this tap; refused, the sheet stays as it is, and says why.
        guard onSend(picked, model.caption) else {
            PhotoToast.show(refusal?() ?? Strings.Store.waitSending, symbol: "exclamationmark.circle", in: view, above: view.bounds.maxY - bar.view.frame.minY + 12)
            return
        }
        sent = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        leave()
    }

    // MARK: Picking

    private func asset(_ path: IndexPath) -> PHAsset? {
        guard path.item > 0, let assets, path.item <= assets.count else { return nil }
        return assets[path.item - 1]
    }

    private func toggle(_ id: String) {
        if let place = picked.firstIndex(of: id) {
            picked.remove(at: place)
        } else if picked.count < limit {
            picked.append(id)
        } else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            PhotoToast.show(Strings.Attach.limit(limit), symbol: "photo.stack", in: view, above: view.bounds.maxY - bar.view.frame.minY + 12)
            return
        }
        UISelectionFeedbackGenerator().selectionChanged()
        isModalInPresentation = !picked.isEmpty
        withAnimation(.spring(duration: 0.35, bounce: 0.15)) { model.count = picked.count }
        // Every number follows: one taken out renumbers those after it.
        for case let cell as AttachPhotoCell in grid.visibleCells {
            cell.setNumber(cell.id.flatMap { picked.firstIndex(of: $0) }.map { $0 + 1 }, animated: true)
        }
    }

    @objc private func paint(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began, .changed:
            guard let path = grid.indexPathForItem(at: gesture.location(in: grid)), let id = asset(path)?.localIdentifier else { return }
            if painting == nil { painting = (!picked.contains(id), []) }
            guard let now = painting, !now.seen.contains(id) else { return }
            painting?.seen.insert(id)
            if picked.contains(id) != now.adds { toggle(id) }
        default: painting = nil
        }
    }

    /// Sideways picks; up and down stays the list's and the sheet's.
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard let pan = gesture as? UIPanGestureRecognizer else { return true }
        let speed = pan.velocity(in: view)
        if gesture.name == "back" { return pan.location(in: view).x - pan.translation(in: view).x < 32 && speed.x > abs(speed.y) && atPageStart }
        return abs(speed.x) > abs(speed.y) * 1.5
    }

    // MARK: Grid

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        AttachLibrary.readable ? (assets?.count ?? 0) + 1 : 0
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt path: IndexPath) -> UICollectionViewCell {
        guard let asset = asset(path) else { return collectionView.dequeueReusableCell(withReuseIdentifier: "camera", for: path) }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "photo", for: path) as! AttachPhotoCell
        let id = asset.localIdentifier
        cell.show(asset, size: pixels)
        cell.setNumber(picked.firstIndex(of: id).map { $0 + 1 }, animated: false)
        cell.onToggle = { [weak self] in self?.toggle(id) }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt path: IndexPath) {
        guard let asset = asset(path) else {
            // Refused or missing, the chat says so, and the sheet would cover its words.
            let access = AVCaptureDevice.authorizationStatus(for: .video)
            guard UIImagePickerController.isSourceTypeAvailable(.camera), access != .denied, access != .restricted else { leave(then: camera); return }
            // Over the sheet: closed without a shot, the photos are still there.
            stopCamera()
            camera()
            return
        }
        // Looked at while nothing is picked; once something is, a tap picks too.
        guard picked.isEmpty else { toggle(asset.localIdentifier); return }
        let caption = model.caption
        onReview?([asset.localIdentifier], caption)
    }

    private var pixels: CGSize {
        let side = (view.bounds.width / 3).rounded(.up) * traitCollection.displayScale
        return CGSize(width: side, height: side)
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt paths: [IndexPath]) {
        AttachLibrary.manager.startCachingImages(for: paths.compactMap(asset), targetSize: pixels, contentMode: .aspectFill, options: AttachPhotoCell.options)
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt paths: [IndexPath]) {
        AttachLibrary.manager.stopCachingImages(for: paths.compactMap(asset), targetSize: pixels, contentMode: .aspectFill, options: AttachPhotoCell.options)
    }
}

// MARK: - Grid pieces

/// Three columns, a hairline apart; the camera, first, stands two photos tall.
private final class AttachGridLayout: UICollectionViewLayout {
    private let gap: CGFloat = 2
    private var width: CGFloat { collectionView?.bounds.width ?? 0 }
    private var side: CGFloat { (width - gap * 2) / 3 }
    private var count: Int { collectionView.map { $0.numberOfSections > 0 ? $0.numberOfItems(inSection: 0) : 0 } ?? 0 }

    private func frame(_ item: Int) -> CGRect {
        if item == 0 { return CGRect(x: 0, y: 0, width: side, height: side * 2 + gap) }
        let row = item < 5 ? (item - 1) / 2 : 2 + (item - 5) / 3
        let column = item < 5 ? 1 + (item - 1) % 2 : (item - 5) % 3
        return CGRect(x: CGFloat(column) * (side + gap), y: CGFloat(row) * (side + gap), width: side, height: side)
    }

    override var collectionViewContentSize: CGSize {
        CGSize(width: width, height: count == 0 ? 0 : max(frame(0).maxY, frame(count - 1).maxY))
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard count > 0, side > 0 else { return [] }
        let first = max(0, Int(rect.minY / (side + gap))), last = max(first, Int(rect.maxY / (side + gap)))
        // Rows 0 and 1 hold items 0–4, each next row three.
        let from = first < 2 ? 0 : 5 + (first - 2) * 3, to = min(count - 1, last < 2 ? 4 : 5 + (last - 2) * 3 + 2)
        guard from <= to else { return [] }
        return (from...to).compactMap { layoutAttributesForItem(at: IndexPath(item: $0, section: 0)) }
    }

    override func layoutAttributesForItem(at path: IndexPath) -> UICollectionViewLayoutAttributes? {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: path)
        attributes.frame = frame(path.item)
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange bounds: CGRect) -> Bool { bounds.width != collectionView?.bounds.width }
}

private final class AttachCameraCell: UICollectionViewCell {
    let preview = AVCaptureVideoPreviewLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .attachTile
        contentView.clipsToBounds = true
        contentView.layer.addSublayer(preview)
        let icon = UIImageView(image: UIImage(systemName: "camera.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .medium)))
        icon.tintColor = .label
        icon.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = Strings.Attach.camera
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        preview.frame = contentView.bounds
    }
}

private final class AttachPhotoCell: UICollectionViewCell {
    static let options: PHImageRequestOptions = {
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.isNetworkAccessAllowed = true
        return options
    }()

    private(set) var id: String?
    var onToggle: (() -> Void)?
    private var request: PHImageRequestID?
    private let picture = UIImageView()
    private let tick = UIButton(type: .custom)
    private let circle = UILabel()
    private let clock = UILabel()
    private var number: Int?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .attachTile
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.layer.cornerCurve = .continuous
        circle.textAlignment = .center
        circle.font = .monospacedDigitSystemFont(ofSize: 14, weight: .semibold)
        circle.textColor = .black
        circle.layer.cornerRadius = 12
        circle.layer.borderWidth = 1.5
        circle.layer.borderColor = UIColor.white.cgColor
        circle.clipsToBounds = true
        clock.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        clock.textColor = .white
        clock.layer.shadowOpacity = 0.6
        clock.layer.shadowRadius = 2
        clock.layer.shadowOffset = .zero
        tick.addAction(UIAction { [weak self] _ in self?.onToggle?() }, for: .touchUpInside)
        tick.accessibilityLabel = Strings.Attach.select
        for part in [picture, clock, tick] as [UIView] { contentView.addSubview(part) }
        tick.addSubview(circle)
        circle.isUserInteractionEnabled = false
        setNumber(nil, animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let box = contentView.bounds
        picture.bounds = box
        picture.center = CGPoint(x: box.midX, y: box.midY)
        tick.frame = CGRect(x: box.maxX - 46, y: 0, width: 46, height: 46)
        circle.frame = CGRect(x: 46 - 24 - 7, y: 7, width: 24, height: 24)
        clock.frame = CGRect(x: 8, y: box.maxY - 23, width: box.width - 16, height: 16)
    }

    func show(_ asset: PHAsset, size: CGSize) {
        let id = asset.localIdentifier
        clock.text = asset.mediaType == .video ? MediaTrimBar.clock(asset.duration) : nil
        contentView.accessibilityLabel = asset.mediaType == .video ? Strings.Share.video : Strings.Share.photo
        guard self.id != id else { return }
        self.id = id
        request = AttachLibrary.manager.requestImage(for: asset, targetSize: size, contentMode: .aspectFill, options: Self.options) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self, self.id == id, let image else { return }
                self.picture.image = image
            }
        }
    }

    func setNumber(_ number: Int?, animated: Bool) {
        let changed = (self.number == nil) != (number == nil)
        self.number = number
        circle.text = number.map(String.init)
        tick.accessibilityValue = number.map(String.init)
        tick.accessibilityTraits = number == nil ? .button : [.button, .selected]
        let apply = {
            self.circle.backgroundColor = number == nil ? UIColor.black.withAlphaComponent(0.12) : .white
            self.picture.transform = number == nil ? .identity : CGAffineTransform(scaleX: 0.86, y: 0.86)
            self.picture.layer.cornerRadius = number == nil ? 0 : 14
        }
        guard animated, changed else { if changed || !animated { apply() }; return }
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.75, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState], animations: apply)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        if let request { AttachLibrary.manager.cancelImageRequest(request) }
        request = nil
        id = nil
        picture.image = nil
        onToggle = nil
    }
}

// MARK: - The bar

@available(iOS 26.0, *)
@MainActor
private final class AttachBarModel: ObservableObject {
    let items: [AttachMenuController.Item]
    @Published var count = 0
    @Published var caption = ""
    var onItem: ((Int) -> Void)?
    var onSend: (() -> Void)?
    var onEdit: (() -> Void)?
    var onFocus: ((Bool) -> Void)?
    init(items: [AttachMenuController.Item]) { self.items = items }
}

/// One glass over the photos: what else a chat takes, and once something is picked, the caption with its send button.
@available(iOS 26.0, *)
private struct AttachBar: View {
    @ObservedObject var model: AttachBarModel
    @FocusState private var writing: Bool

    var body: some View {
        ZStack {
            if model.count == 0 {
                actions.transition(.blurReplace)
            } else {
                caption.transition(.blurReplace)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 60)
        .clipShape(.rect(cornerRadius: 30, style: .continuous))
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 30, style: .continuous))
    }

    /// Every button is at least as wide as its name. All in sight when that fits, with the rest of the width shared
    /// between them; otherwise the row scrolls.
    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                ForEach(Array(model.items.enumerated()), id: \.offset) { index, item in
                    Spacer(minLength: 0)
                    button(index, item, minWidth: 48)
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 8)
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(model.items.enumerated()), id: \.offset) { index, item in button(index, item, minWidth: 72) }
                }
                .padding(.horizontal, 8)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func button(_ index: Int, _ item: AttachMenuController.Item, minWidth: CGFloat) -> some View {
        Button { model.onItem?(index) } label: {
            VStack(spacing: 4) {
                PairxGlyph.image(item.icon, size: 20, weight: .medium).frame(height: 24)
                Text(item.title).font(.system(size: 10, weight: .medium)).lineLimit(1).padding(.horizontal, 5)
            }
            .foregroundStyle(.primary)
            .frame(minWidth: minWidth, minHeight: 60)
            .fixedSize(horizontal: true, vertical: false)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var caption: some View {
        HStack(alignment: .bottom, spacing: 4) {
            Button { model.onEdit?() } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 18, weight: .medium)).frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Strings.Attach.edit)
            TextField(Strings.Attach.caption, text: $model.caption, axis: .vertical)
                .lineLimit(1...5)
                .focused($writing)
                .frame(minHeight: 44)
            Button { model.onSend?() } label: {
                HStack(spacing: 5) {
                    Text(model.count, format: .number).font(.system(size: 17, weight: .semibold).monospacedDigit()).contentTransition(.numericText())
                    Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
                }
                .foregroundStyle(Color(uiColor: .pairxOnAccentFill))
                .padding(.horizontal, 15)
                .frame(height: 44)
                .background(Color(uiColor: .pairxAccentFill), in: .capsule)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Strings.Attach.sendCount(model.count))
        }
        .padding(8)
        .onChange(of: writing) { _, now in model.onFocus?(now) }
    }
}
