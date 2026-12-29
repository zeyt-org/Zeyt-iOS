import UIKit
import QuickLook
import AVKit

/// One kind of a chat's shared things on a page of its own, opened from a tile of the person's page: photos and videos
/// in a grid, files, voice messages, links and apps in a list. The title switches the kind, as the Photos app's does;
/// there are no tabs, and no sideways swipe between kinds: it took the edge swipe back. The page reads the same profile
/// snapshot as the person's page; the chat's list is `chat.media` once `chat.category` is this page's kind.
final class PairxSharedMediaController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegate {
    var onAction: ((_ action: String, _ id: String, _ text: String) -> Void)?
    var onMediaForward: ((String) -> Void)?
    /// The page has gone (popped or its sheet closed): the person's page takes its own list back.
    var onClose: (() -> Void)?
    /// Opened as a sheet (the friends screen): the button closes it, and a jump into the chat closes it first.
    var closes = false
    private(set) var category: String

    private var snapshot: PairxProfileSnapshot?
    private var palette = PairxChatPalette.resolved(dark: false)
    private lazy var grid = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    /// The month of the photos at the top while the grid is scrolled, in place of the person's name under the title.
    private var month: String?
    private let topEdge = ChatEdgeBlurView(edge: .top)
    private let back = UIButton(configuration: PairxGlass.button())
    private let titleButton = UIButton(configuration: PairxGlass.button())
    private lazy var titleWidth = titleButton.widthAnchor.constraint(equalToConstant: 0)
    private let status = UIStackView()
    private var statusCentre: NSLayoutConstraint!
    private var statusFoot: NSLayoutConstraint!
    private let mediaStatus = UILabel()
    /// Over `mediaStatus`: the folder of the empty kind, or the dropped envelope when it did not load.
    private let mediaBird = PairxAnimationView()
    private let retry = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var requestedMore = false
    /// What the grid shows now: it reloads only when this changes.
    private var shown: (items: [PairxMessage], category: String, dark: Bool)?
    private var laidOut: (category: String, dark: Bool)?
    private var attachmentTask: Task<Void, Never>?
    private var photoViewer: PhotoViewerController?
    private var hiddenPhotoID: String?
    private var attachmentGeneration = UUID()
    private let attachmentSpinner = UIActivityIndicatorView(style: .large)
    private lazy var voiceOverlay = PairxVoiceOverlay(owner: self)
    private var voiceObserver: NSObjectProtocol?

    init(category: String) {
        self.category = category
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let voiceObserver { NotificationCenter.default.removeObserver(voiceObserver) }
        attachmentTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        grid.backgroundColor = .clear
        grid.alwaysBounceVertical = true
        grid.showsVerticalScrollIndicator = false
        grid.contentInsetAdjustmentBehavior = .never
        grid.dataSource = self; grid.delegate = self
        grid.register(SharedPhotoCell.self, forCellWithReuseIdentifier: "photo")
        grid.register(SharedRowCell.self, forCellWithReuseIdentifier: "row")
        grid.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))))
        grid.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(grid)
        voiceObserver = NotificationCenter.default.addObserver(forName: AudioPlayerManager.didChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                for cell in self?.grid.visibleCells ?? [] { (cell as? SharedRowCell)?.syncVoicePlayback() }
            }
        }

        mediaStatus.font = .systemFont(ofSize: 15); mediaStatus.numberOfLines = 0; mediaStatus.textAlignment = .center
        mediaBird.heightAnchor.constraint(equalToConstant: PairxAnimation.side).isActive = true
        mediaBird.widthAnchor.constraint(equalToConstant: PairxAnimation.side).isActive = true
        retry.setTitle(Strings.Common.retry, for: .normal)
        // With some already there only the next page is asked for again: the list kept its place.
        retry.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.emit(!self.items.isEmpty && self.snapshot?.chat?.hasMore == true ? "mediaMore" : "mediaRetry")
        }, for: .touchUpInside)
        status.axis = .vertical; status.alignment = .center; status.spacing = 6
        for item in [mediaBird, mediaStatus, retry, spinner] as [UIView] { status.addArrangedSubview(item) }
        status.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(status)
        statusCentre = status.centerYAnchor.constraint(equalTo: view.centerYAnchor, constant: -20)
        statusFoot = status.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -16)

        topEdge.fadeLength = 44; topEdge.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topEdge)
        back.configuration?.image = UIImage(systemName: closes ? "xmark" : "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        back.accessibilityLabel = closes ? Strings.Common.close : Strings.Common.back
        back.addAction(UIAction { [weak self] _ in self?.leave() }, for: .touchUpInside)
        back.translatesAutoresizingMaskIntoConstraints = false
        titleButton.showsMenuAsPrimaryAction = true
        titleButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.addSubview(back)
        // The system's bar: its back button, or «Закрыть» on a sheet, and the kind picker as its title.
        back.isHidden = true; topEdge.isHidden = true
        if closes {
            let close = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.leave() })
            navigationItem.leftBarButtonItem = close
        }
        titleWidth.priority = .defaultHigh; titleWidth.isActive = true
        navigationItem.titleView = titleButton
        attachmentSpinner.hidesWhenStopped = true
        attachmentSpinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(attachmentSpinner)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: view.topAnchor), grid.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            grid.leadingAnchor.constraint(equalTo: view.leadingAnchor), grid.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            status.centerXAnchor.constraint(equalTo: view.centerXAnchor), statusCentre,
            status.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 32),
            attachmentSpinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            attachmentSpinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            topEdge.topAnchor.constraint(equalTo: view.topAnchor), topEdge.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topEdge.trailingAnchor.constraint(equalTo: view.trailingAnchor), topEdge.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 84),
            back.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            back.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: closes ? 14 : 2),
            back.widthAnchor.constraint(equalToConstant: 44), back.heightAnchor.constraint(equalToConstant: 44),
        ])
        render()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        voiceOverlay.layout()
        let top = view.safeAreaInsets.top + 8, bottom = view.safeAreaInsets.bottom + 24
        if grid.contentInset.top != top || grid.contentInset.bottom != bottom {
            let atTop = grid.contentOffset.y <= -grid.contentInset.top + 1
            grid.contentInset = UIEdgeInsets(top: top, left: 0, bottom: bottom, right: 0)
            grid.verticalScrollIndicatorInsets = grid.contentInset
            if atTop { grid.contentOffset.y = -top }
            grid.collectionViewLayout.invalidateLayout()
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        SystemNavigationBar.appear(self, animated: animated) { [weak self] in self?.leave() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        SystemNavigationBar.disappear(self, animated: animated)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Gone for good: popped, or the sheet that holds it closed.
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            cancelAttachment()
            onClose?(); onClose = nil
        }
    }

    func apply(_ value: PairxProfileSnapshot) {
        let previous = snapshot
        guard value != previous else { return }
        if previous?.account != value.account || previous?.peer != value.peer || previous?.chat?.conversation != value.chat?.conversation {
            cancelAttachment()
            if presentedViewController != nil { dismiss(animated: false) }
        } else if previous?.chat?.category != value.chat?.category {
            cancelAttachment()
        }
        snapshot = value
        photoViewer?.update(photoItems(value))
        render()
    }

    private func emit(_ action: String, id: String = "", text: String = "") {
        // A jump into the chat from the sheet: the sheet goes first, then the chat opens beneath.
        if closes, action == "mediaJump" || action == "voiceMessage", let presenter = (navigationController ?? self).presentingViewController {
            let send = onAction
            presenter.dismiss(animated: true) { send?(action, id, text) }
            return
        }
        onAction?(action, id, text)
    }

    private func leave() {
        if closes { (navigationController ?? self).presentingViewController?.dismiss(animated: true) }
        // A second tap, while the page is already going, does not take the page under it too.
        else if navigationController?.topViewController === self { navigationController?.popViewController(animated: true) }
    }

    // MARK: Kinds

    static var allPanes: [(id: String, title: String)] {
        [(id: "media", title: Strings.Profile.paneMedia), (id: "files", title: Strings.Profile.paneFiles), (id: "voice", title: Strings.Profile.paneVoice),
         (id: "links", title: Strings.Profile.paneLinks), (id: "apps", title: Strings.ChatList.sectionApps)]
    }
    /// «Ссылки» and «Приложения» where the server lists them (`conversation_media`).
    private var panes: [(id: String, title: String)] {
        Self.allPanes.filter { ($0.id != "links" || snapshot?.chat?.links == true) && ($0.id != "apps" || snapshot?.chat?.apps == true) }
    }

    private func select(_ id: String) {
        guard id != category else { return }
        category = id; month = nil
        cancelAttachment()
        requestedMore = false
        emit("mediaCategory", text: id)
        render()
        grid.setContentOffset(CGPoint(x: 0, y: -grid.contentInset.top), animated: false)
    }

    private func updateMonth(offset: CGFloat) {
        var next: String?
        if gridMode, offset > 8, let index = grid.indexPathForItem(at: CGPoint(x: 8, y: grid.contentOffset.y + grid.contentInset.top + 8)), items.indices.contains(index.item) {
            let name = Date.formatter("LLLL yyyy").string(from: Date(timeIntervalSince1970: items[index.item].created_at))
            next = name.prefix(1).uppercased() + name.dropFirst()
        } else if gridMode, offset > 8 { next = month }
        guard next != month else { return }
        month = next
        renderTitle()
    }

    // MARK: Rendering

    private func render() {
        guard isViewLoaded, let value = snapshot else { return }
        palette = .resolved(dark: value.dark)
        overrideUserInterfaceStyle = value.dark ? .dark : .light
        view.backgroundColor = palette.background
        topEdge.color = palette.background
        back.configuration?.baseForegroundColor = palette.text
        voiceOverlay.configure(account: value.account, dark: value.dark) { [weak self] item in
            self?.emit("voiceMessage", id: String(item.messageId), text: item.conversationID)
        }

        renderTitle()
        let chat = value.chat
        let current = chat?.category == category
        let failed = current && chat?.mediaError.isEmpty == false
        // What the kind will hold, as the group's page says it (GroupMedia.swift).
        let empty = category == "files" ? Strings.Profile.emptyFiles : category == "voice" ? Strings.Profile.emptyVoice
            : category == "links" ? Strings.Profile.emptyLinks : category == "apps" ? Strings.Profile.emptyApps
            : Strings.Profile.emptyMedia
        mediaStatus.text = failed ? chat?.mediaError : empty
        mediaStatus.textColor = palette.muted
        mediaStatus.isHidden = !(failed || (current && chat?.media.isEmpty == true && chat?.mediaBusy == false))
        // Over things already there a failure stands on a card at the foot: in the middle its words lay on the photos.
        let foot = failed && !items.isEmpty
        mediaBird.isHidden = mediaStatus.isHidden || foot
        (foot ? statusCentre : statusFoot)?.isActive = false
        (foot ? statusFoot : statusCentre)?.isActive = true
        status.backgroundColor = foot ? palette.surface : .clear
        status.layer.cornerRadius = 20; status.layer.cornerCurve = .continuous
        status.isLayoutMarginsRelativeArrangement = foot
        status.layoutMargins = UIEdgeInsets(top: 12, left: 20, bottom: 8, right: 20)
        if !mediaBird.isHidden { mediaBird.show(failed ? .error : .folder(category), dark: value.dark) }
        retry.isHidden = !failed; retry.tintColor = palette.accent
        if !current || (chat?.mediaBusy == true && chat?.media.isEmpty == true) { spinner.startAnimating() } else { spinner.stopAnimating() }
        spinner.isHidden = !spinner.isAnimating
        if shown?.items != items || shown?.category != category || shown?.dark != value.dark {
            shown = (items, category, value.dark)
            grid.reloadData()
            if laidOut?.category != category || laidOut?.dark != value.dark {
                laidOut = (category, value.dark)
                grid.setCollectionViewLayout(makeLayout(), animated: false)
            }
        }
        if chat?.mediaBusy != true {
            requestedMore = false
            DispatchQueue.main.async { [weak self] in self?.loadMoreIfNeeded() }
        }
    }

    private func renderTitle() {
        guard let value = snapshot else { return }
        let title = panes.first { $0.id == category }?.title ?? Strings.Profile.paneMedia
        // Plain text in the bar: the system bar draws its own glass around the title.
        var capsule = UIButton.Configuration.plain()
        var head = AttributedString(title); head.font = .systemFont(ofSize: 15, weight: .semibold); head.foregroundColor = palette.text
        var name = AttributedString(month ?? value.name); name.font = .systemFont(ofSize: 12); name.foregroundColor = month == nil ? palette.muted : palette.text
        capsule.attributedTitle = head; capsule.attributedSubtitle = name
        capsule.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .bold))
        capsule.imagePlacement = .trailing; capsule.imagePadding = 6
        capsule.baseForegroundColor = palette.muted
        capsule.titleAlignment = .center; capsule.titleLineBreakMode = .byTruncatingTail
        capsule.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 18, bottom: 4, trailing: 16)
        titleButton.configuration = capsule
        // Measured here: the button sizes itself by the line under the title and cut a longer title.
        let widest = max((title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 15, weight: .semibold)]).width,
                         ((month ?? value.name) as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 12)]).width)
        titleWidth.constant = min(260, widest.rounded(.up) + 58)
        titleButton.accessibilityLabel = Strings.Profile.sectionLabel(title)
        titleButton.menu = UIMenu(children: panes.map { pane in
            UIAction(title: pane.title, state: pane.id == category ? .on : .off) { [weak self] _ in self?.select(pane.id) }
        })
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let offset = scrollView.contentOffset.y + scrollView.contentInset.top
        topEdge.alpha = max(0, min(1, offset / 24))
        updateMonth(offset: offset)
        loadMoreIfNeeded()
    }

    /// The next page once the end is near, also when small tiles or a short page leave nothing to scroll.
    private func loadMoreIfNeeded() {
        // After a failure «Повторить» asks: the scroll alone asked again at every point of it.
        if let chat = snapshot?.chat, chat.category == category, chat.hasMore, !chat.mediaBusy, chat.mediaError.isEmpty, !requestedMore,
           grid.bounds.height > 0, grid.contentOffset.y + grid.bounds.height > grid.collectionViewLayout.collectionViewContentSize.height - 240 {
            requestedMore = true; emit("mediaMore")
        }
    }

    // MARK: Shared media

    /// The chat's list once it is this page's kind; nothing while the other kind's list is still there.
    private var items: [PairxMessage] {
        guard let chat = snapshot?.chat, chat.category == category else { return [] }
        return chat.media
    }
    private var gridMode: Bool { category == "media" }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { items.count }
    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let message = items[indexPath.item]
        guard gridMode else {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "row", for: indexPath) as! SharedRowCell
            configure(cell, message)
            return cell
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "photo", for: indexPath) as! SharedPhotoCell
        cell.configure(message, palette: palette)
        cell.setPhotoHidden(message.id == hiddenPhotoID, animated: false)
        return cell
    }

    /// What a row says: an app's name, who sent it and when; a link's page and where it leads; a file's name and size; who
    /// spoke and for how long.
    private func configure(_ cell: SharedRowCell, _ message: PairxMessage) {
        let date = Date.formatter("d MMM").string(from: Date(timeIntervalSince1970: message.created_at))
        if let app = app(message) {
            let detail = [sender(message), date].filter { !$0.isEmpty }.joined(separator: " · ")
            cell.configure(title: app.name, detail: detail, icon: PairxGlyph.uiImage("pairx.apps", pointSize: 20, weight: .regular),
                           label: Strings.Profile.appLabel(app.name) + detail, palette: palette)
        } else if let link = link(message) {
            cell.configure(title: link.title, detail: link.shown + " · " + date, icon: UIImage(systemName: "link"), link: true,
                           label: link.title + ", " + link.site, palette: palette)
        } else if message.media?.kind == "voice" {
            let length = message.media?.metadata?.duration.map { GroupMediaLoader.duration(Double($0.rounded())) }
            cell.configure(title: sender(message), detail: [length, date].compactMap { $0 }.joined(separator: " · "), icon: UIImage(systemName: "play.fill"),
                           voiceID: "voice_\(message.id)", palette: palette)
        } else {
            let size = message.media.map { GroupMediaLoader.size($0.size) }
            cell.configure(title: message.media?.name ?? Strings.Chat.previewFile, detail: [size, date].compactMap { $0 }.joined(separator: " · "),
                           icon: UIImage(systemName: "doc"), palette: palette)
        }
    }

    // MARK: Columns

    /// Three across, or five after a pinch, as in Photos; kept while the app runs.
    private static var columns = 3
    private func makeLayout() -> SharedMediaLayout { gridMode ? .grid(columns: Self.columns) : .list(separator: palette.line) }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        guard gridMode, gesture.state == .changed, !items.isEmpty else { return }
        let next = gesture.scale < 0.8 ? 5 : gesture.scale > 1.25 ? 3 : Self.columns
        guard next != Self.columns else { return }
        Self.columns = next
        gesture.scale = 1
        UISelectionFeedbackGenerator().selectionChanged()
        let at = gesture.location(in: grid), layout = makeLayout()
        if let index = grid.indexPathForItem(at: at) ?? grid.indexPathsForVisibleItems.min(), let frame = grid.layoutAttributesForItem(at: index)?.frame {
            layout.anchor = (index, frame.midY - grid.contentOffset.y)
        }
        if UIAccessibility.isReduceMotionEnabled { grid.setCollectionViewLayout(layout, animated: false); layout.anchor = nil; loadMoreIfNeeded(); return }
        UIView.animate(withDuration: 0.45, delay: 0, usingSpringWithDamping: 0.9, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.grid.setCollectionViewLayout(layout, animated: false)
            self.grid.layoutIfNeeded()
        } completion: { [weak self] _ in layout.anchor = nil; self?.loadMoreIfNeeded() }
    }
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard items.indices.contains(indexPath.item) else { return }
        if let link = link(items[indexPath.item]) { openLink(link.url); return }
        if app(items[indexPath.item]) != nil { openApp(items[indexPath.item]); return }
        openMedia(items[indexPath.item], action: .preview)
    }

    /// A row of «Приложения»: the app a message carries.
    private func app(_ message: PairxMessage) -> AppRef? { snapshot?.chat?.category == "apps" ? message.app : nil }
    /// Who sent it: «Вы», the group member, or the peer.
    private func sender(_ message: PairxMessage) -> String {
        message.sender_id == snapshot?.chat?.selfID ? Strings.Chat.you : message.sender_name ?? snapshot?.name ?? ""
    }
    /// An app from «Приложения» opens as from its card in the chat.
    private func openApp(_ message: PairxMessage) {
        guard let app = message.app, let chat = snapshot?.chat else { return }
        AppsRuntime.shared.openInChat(messageID: message.id, author: message.sender_name, dark: snapshot?.dark == true, from: self,
                                      conversation: chat.conversation, appID: app.id)
    }

    /// A row of «Ссылки»: the link a message carries.
    private func link(_ message: PairxMessage) -> SharedLink? {
        snapshot?.chat?.category == "links" ? SharedLink.of(card: message.link_preview, entities: message.entities, text: message.text, forward: message.forward_text) : nil
    }
    /// A link from «Ссылки» opens as one in the chat does: an invite inside Pairx, a web address in the browser.
    private func openLink(_ value: String) {
        if let code = InviteCode.parse(value) { emit("invite", text: code); return }
        if let name = SpaceName.link(value) { ChatRuntime.shared.openCommunity(name); return }
        guard let url = URL(string: value), ["https", "http", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") else { return }
        AppLinks.follow(url)
    }

    func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard items.indices.contains(indexPath.item), let scope = snapshot else { return nil }
        let id = items[indexPath.item].id
        // A photo is shown large over its menu; a row is lifted as it is.
        let message = items[indexPath.item], bounds = view.bounds.size
        let thumbnail = photoCell(id)?.photoView.image
        let preview: UIContextMenuContentPreviewProvider? = thumbnail.map { image in
            { SharedPhotoPreview(thumbnail: image, photo: message.photo_id != nil ? message.attachment_url : nil, within: bounds) }
        }
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: preview) { [weak self] _ in
            guard let self, let message = self.currentMedia(id, scope: scope) else { return nil }
            func item(_ title: String, _ symbol: String, enabled: Bool = true, action: @escaping (PairxSharedMediaController, PairxMessage) -> Void) -> UIAction {
                UIAction(title: title, image: UIImage(systemName: symbol), attributes: enabled ? [] : .disabled) { [weak self] _ in
                    guard let self, let current = self.currentMedia(id, scope: scope) else { return }
                    action(self, current)
                }
            }
            if self.app(message) != nil {
                return UIMenu(children: [
                    item(Strings.Common.open, "arrow.up.forward.app") { controller, message in controller.openApp(message) },
                    item(Strings.Profile.showInChat, "bubble.left.and.text.bubble.right") { controller, message in controller.emit("mediaJump", id: message.id) },
                ])
            }
            if let link = self.link(message) {
                return UIMenu(children: [
                    item(Strings.Profile.showInChat, "bubble.left.and.text.bubble.right") { controller, message in controller.emit("mediaJump", id: message.id) },
                    item(Strings.Common.open, "safari") { controller, _ in controller.openLink(link.url) },
                    item(Strings.Chat.linkCopy, "doc.on.doc") { _, _ in UIPasteboard.general.string = link.url },
                ])
            }
            let available = message.attachment_url.flatMap(URL.init(string:)).map(AttachmentURL.canLoad) == true
            var actions = [
                item(Strings.Profile.showInChat, "bubble.left.and.text.bubble.right") { controller, message in controller.emit("mediaJump", id: message.id) },
                item(message.media?.kind == "voice" ? Strings.Profile.listen : Strings.Common.open, "play.rectangle", enabled: available) { controller, message in controller.openMedia(message, action: .preview) },
            ]
            if self.onMediaForward != nil {
                actions.append(item(Strings.Chat.forward, "arrowshape.turn.up.right", enabled: scope.chat?.connected == true && scope.chat?.busy == false) { controller, message in controller.onMediaForward?(message.id) })
            }
            actions.append(item(Strings.Chat.linkShare, "square.and.arrow.up", enabled: available) { controller, message in controller.openMedia(message, action: .share) })
            actions.append(item(Strings.Profile.saveToFiles, "folder", enabled: available) { controller, message in controller.openMedia(message, action: .save) })
            let caption = message.text.isEmpty ? message.forward_text ?? "" : message.text
            if !caption.isEmpty {
                actions.append(item(Strings.Profile.copyCaption, "doc.on.doc") { _, message in UIPasteboard.general.string = message.text.isEmpty ? message.forward_text : message.text })
            }
            return UIMenu(children: actions)
        }
    }

    /// A tap on the large preview opens the photo itself.
    func collectionView(_ collectionView: UICollectionView, willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
                        animator: UIContextMenuInteractionCommitAnimating) {
        guard gridMode, let id = configuration.identifier as? String else { return }
        animator.addCompletion { [weak self] in
            guard let self, let scope = self.snapshot, let message = self.currentMedia(id, scope: scope) else { return }
            self.openMedia(message, action: .preview)
        }
    }

    private func currentMedia(_ id: String, scope: PairxProfileSnapshot) -> PairxMessage? {
        guard snapshot?.account == scope.account, snapshot?.peer == scope.peer,
              snapshot?.chat?.conversation == scope.chat?.conversation else { return nil }
        return items.first { $0.id == id && $0.conversation_id == scope.chat?.conversation }
    }

    private enum MediaAction { case preview, share, save }

    private func cancelAttachment() {
        attachmentGeneration = UUID()
        attachmentTask?.cancel(); attachmentTask = nil
        attachmentSpinner.stopAnimating()
    }

    /// Download with the existing chat transport; viewers and export sheets receive only a local file.
    private func openMedia(_ message: PairxMessage, action: MediaAction) {
        guard let scope = snapshot else { return }
        if presentedViewController != nil {
            // Tapped while the last screen is still closing.
            let id = message.id
            whenFree { [weak self] in
                guard let self, let current = self.currentMedia(id, scope: scope) else { return }
                self.openMedia(current, action: action)
            }
            return
        }
        if action == .preview, message.media?.kind == "voice", let chat = scope.chat {
            cancelAttachment()
            let player = AudioPlayerManager.shared
            player.prepare(chat.media, chatTitle: scope.name, selfID: chat.selfID ?? "")
            player.playVoice(id: message.id, conversation: chat.conversation)
            return
        }
        // A photo or a video opens in the gallery; a video plays there as it downloads.
        if action == .preview, message.photo_id != nil || message.media?.kind == "video", openPhoto(message, scope: scope) { return }
        guard let string = message.attachment_url, let url = URL(string: string), AttachmentURL.canLoad(url) else {
            attachmentError(); return
        }
        cancelAttachment()
        let generation = attachmentGeneration
        // A file or video kept on the phone opens at once (AttachmentStore); the spinner shows only while it downloads.
        if message.photo_id != nil || AttachmentStore.shared.localFile(for: url) == nil { attachmentSpinner.startAnimating() }
        attachmentTask = Task { [weak self] in
            defer {
                if self?.attachmentGeneration == generation {
                    self?.attachmentSpinner.stopAnimating(); self?.attachmentTask = nil
                }
            }
            do {
                let file = try await Self.localFile(message, url: url)
                guard let self, !Task.isCancelled, self.attachmentGeneration == generation,
                      self.currentMedia(message.id, scope: scope) != nil, self.view.window != nil,
                      self.navigationController.map({ $0.topViewController === self }) ?? true,
                      self.presentedViewController == nil else { return }
                self.attachmentSpinner.stopAnimating(); self.attachmentTask = nil
                switch action {
                case .preview:
                    if message.media?.kind == "video" {
                        AudioPlayerManager.shared.stop()
                        try AppAudio.take(.playback)
                        let viewer = PairxProfilePlayerController()
                        viewer.player = AVPlayer(url: file)
                        self.present(viewer, animated: true) { viewer.player?.play() }
                    } else {
                        let mine = message.sender_id == scope.chat?.selfID
                        let author = message.forward_sender_name ?? (mine ? Strings.Chat.you : message.sender_name ?? scope.name)
                        let forward = scope.chat?.connected == true ? self.onMediaForward : nil
                        // A picture sent as a file in the photo viewer, alone; any other file as a page (DocumentReaderController).
                        if let viewer = PhotoViewerController.imageFile(file, message: message, author: author, mine: mine) {
                            viewer.actions.showInChat = { [weak self] id in self?.emit("mediaJump", id: id) }
                            if let forward { viewer.actions.forward = { id in forward(id) } }
                            self.present(viewer, animated: false)
                        } else {
                            var actions = DocumentReaderController.Actions()
                            actions.showInChat = { [weak self] in self?.emit("mediaJump", id: message.id) }
                            if let forward { actions.forward = { forward(message.id) } }
                            DocumentReaderController(file: file, name: message.media?.name, author: author, dark: scope.dark, actions: actions).show(from: self)
                        }
                    }
                case .share:
                    let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
                    sheet.popoverPresentationController?.sourceView = self.grid
                    sheet.popoverPresentationController?.sourceRect = self.sourceRect(for: message.id)
                    self.present(sheet, animated: true)
                case .save:
                    self.present(UIDocumentPickerViewController(forExporting: [file], asCopy: true), animated: true)
                }
            } catch {
                guard let self, !Task.isCancelled, self.attachmentGeneration == generation,
                      self.currentMedia(message.id, scope: scope) != nil else { return }
                self.attachmentSpinner.stopAnimating(); self.attachmentTask = nil
                self.attachmentError()
            }
        }
    }

    /// The attachment as a file on the phone: a file, video or voice message from AttachmentStore (downloaded once and
    /// kept), a photo written to a temporary folder for the share sheet or Files.
    static func localFile(_ message: PairxMessage, url: URL) async throws -> URL {
        if message.photo_id == nil {
            let fallback = message.media?.kind == "voice" ? Strings.Profile.voiceFileName : message.media?.kind == "video" ? Strings.Profile.videoFileName : Strings.Chat.previewFile
            let name = message.media.map(\.name).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            let kind: AttachmentFiles.Kind = message.media?.kind == "voice" ? .voice : message.media?.kind == "video" ? .videos : .files
            let task = AttachmentStore.shared.download(url, name: name, size: message.media?.size, kind: kind)
            // The download goes on if the page stops waiting: the file is kept for the next tap.
            let outcome = await task.value
            try Task.checkCancellation()
            guard case .file(let file) = outcome else { throw URLError(.cannotDecodeContentData) }
            AttachmentStore.shared.touch(file)
            return file
        }
        let (bytes, _) = try await FetchWant.$current.withValue(.opened) { try await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url)) }
        try Task.checkCancellation()
        guard !bytes.isEmpty else { throw URLError(.cannotDecodeContentData) }
        return try PhotoExport.temporaryFile(bytes)
    }

    // MARK: Photos

    /// Shared photos newest first, as the grid: the cell to the right of one there is the next photo to the right here.
    private func photoItems(_ scope: PairxProfileSnapshot) -> [PhotoViewerItem] {
        guard let chat = scope.chat, chat.category == "media" else { return [] }
        return chat.media.sorted { $0.created_at > $1.created_at }.compactMap { PhotoViewerItem($0, selfID: chat.selfID ?? "", peer: scope.name) }
    }

    private func photoCell(_ id: String) -> SharedPhotoCell? {
        guard gridMode, let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return grid.cellForItem(at: IndexPath(item: index, section: 0)) as? SharedPhotoCell
    }

    /// A photo of the grid opens in the same viewer as in the conversation. False leaves it to the generic preview.
    private func openPhoto(_ message: PairxMessage, scope: PairxProfileSnapshot) -> Bool {
        if photoViewer != nil { return true }
        guard let viewer = PhotoViewerController(items: photoItems(scope), current: message.id) else { return false }
        cancelAttachment()
        viewer.actions.source = { [weak self] id in
            self?.photoCell(id).map { PhotoViewerSource(view: $0.photoView, image: $0.photoView.image, radius: 0) }
        }
        viewer.actions.hide = { [weak self] id in
            guard let self else { return }
            if let previous = self.hiddenPhotoID { self.photoCell(previous)?.setPhotoHidden(false, animated: true) }
            self.hiddenPhotoID = id
            if let id { self.photoCell(id)?.setPhotoHidden(true, animated: false) }
        }
        viewer.actions.showInChat = { [weak self] id in self?.emit("mediaJump", id: id) }
        if onMediaForward != nil { viewer.actions.forward = { [weak self] id in self?.onMediaForward?(id) } }
        viewer.actions.closed = { [weak self, weak viewer] in if self?.photoViewer === viewer { self?.photoViewer = nil } }
        photoViewer = viewer
        present(viewer, animated: false)
        return true
    }

    private func sourceRect(for id: String) -> CGRect {
        guard let index = items.firstIndex(where: { $0.id == id }),
              let cell = grid.cellForItem(at: IndexPath(item: index, section: 0)) else { return grid.bounds }
        return cell.frame
    }

    private func attachmentError() {
        guard view.window != nil, presentedViewController == nil else { return }
        let alert = UIAlertController(title: Strings.Profile.attachmentOpenFailed, message: Strings.Profile.attachmentOpenFailedNote, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default))
        present(alert, animated: true)
    }

}

final class PairxProfilePlayerController: AVPlayerViewController {
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        player?.pause(); player = nil
        AppAudio.release()
    }
}

// MARK: - Shared media cell

/// Square thumbnail in the media grid; icon, name and details in the lists.
/// Thumbnails go through PairxMediaTransport, never an unauthenticated request.
final class PairxProfileMediaCell: UICollectionViewCell {
    private let thumb = UIImageView()
    /// The grid tile, for the photo viewer's flight out of it and back.
    var photoView: UIImageView { thumb }
    /// The picture is in the viewer: its tile is empty, with no ▶ or length over nothing. Back, the picture is there at
    /// once, under the flight that lands on it, and the marks come softly.
    func setPhotoHidden(_ hidden: Bool, animated: Bool) {
        thumb.alpha = hidden ? 0 : 1
        let marks = { self.icon.alpha = hidden ? 0 : 1; self.badge.alpha = hidden ? 0 : 1 }
        if animated { UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction, animations: marks) }
        else { UIView.performWithoutAnimation(marks) }
    }
    private let icon = UIImageView()
    private let title = UILabel()
    private let detail = UILabel()
    private let badge = UILabel()
    private let line = UIView()
    private var task: Task<Void, Never>?
    private var represented = ""
    private var grid = true
    private var voiceID: String?
    private var detailText = ""
    private let progress = UIProgressView(progressViewStyle: .bar)

    override init(frame: CGRect) {
        super.init(frame: frame)
        thumb.contentMode = .scaleAspectFill; thumb.clipsToBounds = true
        icon.contentMode = .center
        title.font = .systemFont(ofSize: 16); title.lineBreakMode = .byTruncatingMiddle
        detail.font = .systemFont(ofSize: 13)
        badge.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold); badge.textColor = .white; badge.textAlignment = .center
        badge.backgroundColor = UIColor.black.withAlphaComponent(0.5); badge.layer.cornerRadius = 9; badge.clipsToBounds = true
        for item in [thumb, icon, title, detail, badge, line, progress] as [UIView] { contentView.addSubview(item) }
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { task?.cancel() }

    override func prepareForReuse() {
        super.prepareForReuse()
        task?.cancel(); task = nil; represented = ""; thumb.image = nil
    }

    /// `link`: a row of «Ссылки» — the page's title, then where it leads and the date. `app`: a row of «Приложения» — the
    /// app's name, who sent it (`sender`) and when.
    func configure(_ message: PairxMessage, grid: Bool, palette: PairxChatPalette, last: Bool, link: SharedLink? = nil, app: AppRef? = nil, sender: String = "") {
        task?.cancel(); task = nil
        self.grid = grid; represented = message.id
        if let app {
            voiceID = nil; progress.isHidden = true; thumb.isHidden = true; badge.isHidden = true
            title.isHidden = false; detail.isHidden = false; line.isHidden = last; icon.isHidden = false
            icon.image = PairxGlyph.uiImage("pairx.apps", pointSize: 18, weight: .medium)
            icon.tintColor = palette.accent; icon.backgroundColor = palette.accentSoft; icon.layer.cornerRadius = 12; icon.clipsToBounds = true
            title.textColor = palette.text; detail.textColor = palette.muted; line.backgroundColor = palette.line
            title.text = app.name
            detail.text = [sender, Self.dates.string(from: Date(timeIntervalSince1970: message.created_at))].filter { !$0.isEmpty }.joined(separator: " · ")
            detailText = detail.text ?? ""
            isAccessibilityElement = true; accessibilityTraits = .button
            accessibilityLabel = Strings.Profile.appLabel(app.name) + detailText; accessibilityValue = nil
            accessibilityHint = Strings.Profile.openHint
            setNeedsLayout()
            return
        }
        if let link {
            voiceID = nil; progress.isHidden = true; thumb.isHidden = true; badge.isHidden = true
            title.isHidden = false; detail.isHidden = false; line.isHidden = last; icon.isHidden = false
            icon.image = UIImage(systemName: "link", withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
            icon.tintColor = palette.accent; icon.backgroundColor = palette.accentSoft; icon.layer.cornerRadius = 20; icon.clipsToBounds = true
            title.textColor = palette.text; detail.textColor = palette.muted; line.backgroundColor = palette.line
            title.text = link.title
            detail.text = link.shown + " · " + Self.dates.string(from: Date(timeIntervalSince1970: message.created_at))
            detailText = detail.text ?? ""
            isAccessibilityElement = true; accessibilityTraits = .link
            accessibilityLabel = link.title + ", " + link.site; accessibilityValue = nil
            accessibilityHint = Strings.Profile.openHint
            setNeedsLayout()
            return
        }
        let kind = message.photo_id != nil ? "photo" : message.media?.kind ?? "file"
        voiceID = kind == "voice" ? "voice_\(message.id)" : nil
        progress.isHidden = voiceID == nil; progress.progressTintColor = palette.accent; progress.trackTintColor = palette.line
        let duration = (message.media?.metadata?.duration ?? message.photo?.duration).map { value -> String in
            let seconds = Int(value.rounded()); return String(format: "%d:%02d", seconds / 60, seconds % 60)
        }
        thumb.isHidden = !grid; thumb.backgroundColor = palette.secondary
        title.isHidden = grid; detail.isHidden = grid; line.isHidden = grid || last
        badge.isHidden = !(grid && kind == "video" && duration != nil); badge.text = duration
        icon.isHidden = grid && kind == "photo"
        icon.image = UIImage(systemName: kind == "voice" ? "waveform" : kind == "video" ? "play.fill" : kind == "photo" ? "photo" : "doc.fill",
                             withConfiguration: UIImage.SymbolConfiguration(pointSize: grid ? 22 : 18, weight: .medium))
        icon.tintColor = grid ? UIColor.white.withAlphaComponent(0.9) : palette.accent
        icon.backgroundColor = grid ? .clear : palette.accentSoft
        icon.layer.cornerRadius = grid ? 0 : 20; icon.clipsToBounds = true
        title.textColor = palette.text; detail.textColor = palette.muted; line.backgroundColor = palette.line
        title.text = kind == "voice" ? Strings.Chat.previewVoice : message.media?.name ?? (message.text.isEmpty ? Strings.Chat.previewPhoto : message.text)
        let date = Self.dates.string(from: Date(timeIntervalSince1970: message.created_at))
        let size = message.media.map { ByteCountFormatter.string(fromByteCount: $0.size, countStyle: .file) }
        detail.text = [kind == "voice" ? duration : size, date].compactMap { $0 }.joined(separator: " · ")
        detailText = detail.text ?? ""
        syncVoicePlayback()
        isAccessibilityElement = true; accessibilityTraits = .button
        accessibilityLabel = grid ? (kind == "video" ? Strings.Chat.previewVideo : Strings.Chat.previewPhoto) + ", " + date : [title.text, detail.text].compactMap { $0 }.joined(separator: ", ")
        accessibilityHint = Strings.Profile.openHint
        setNeedsLayout()

        guard grid, let string = message.attachment_thumb_url, let url = URL(string: string), AttachmentURL.canLoad(url) else { return }
        if let cached = ImageCache.shared.getFromMemory(string) { thumb.image = cached; return }
        let id = message.id
        task = Task { [weak self] in
            guard let (data, _) = try? await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url)),
                  !Task.isCancelled, let image = await UIImage.decodedForDisplay(data) else { return }
            await ImageCache.shared.set(image, for: string)
            await MainActor.run { if self?.represented == id { self?.thumb.image = image } }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        if grid {
            thumb.frame = bounds; icon.frame = bounds
            badge.frame = CGRect(x: 5, y: bounds.height - 23, width: 44, height: 18)
        } else {
            icon.frame = CGRect(x: 14, y: (bounds.height - 40) / 2, width: 40, height: 40)
            title.frame = CGRect(x: 66, y: 10, width: bounds.width - 82, height: 21)
            detail.frame = CGRect(x: 66, y: 32, width: bounds.width - 82, height: 18)
            progress.frame = CGRect(x: 66, y: 55, width: bounds.width - 82, height: 2)
            line.frame = CGRect(x: 66, y: bounds.height - 1 / UIScreen.main.scale, width: bounds.width - 66, height: 1 / UIScreen.main.scale)
        }
    }

    func syncVoicePlayback() {
        guard let voiceID else { return }
        let player = AudioPlayerManager.shared, active = player.currentItem?.id == voiceID
        accessibilityValue = active ? player.error ?? (player.isLoading ? Strings.Profile.playerLoading : player.isPlaying ? Strings.Profile.playerPlaying : Strings.Profile.playerPaused) : nil
        icon.image = UIImage(systemName: active && player.isPlaying ? "pause.fill" : "play.fill")
        progress.progress = active ? player.progress : 0
        if active {
            let seconds = max(0, Int(player.currentTime))
            detail.text = player.error != nil ? Strings.Profile.playerFailed : player.isLoading ? Strings.Common.loading : String(format: "%d:%02d · ", seconds / 60, seconds % 60) + detailText
        } else { detail.text = detailText }
    }

    private static let dates: DateFormatter = {
        let formatter = DateFormatter(); formatter.locale = AppLanguage.locale; formatter.dateFormat = "d MMM"
        return formatter
    }()
}
