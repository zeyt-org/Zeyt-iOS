import UIKit
import AVKit
import SwiftUI

/// «Заметки» keep the page they had before the person's page was redesigned («заметки менять не
/// надо было»): the header with the bookmark, the tabs of shared media under it. This is that page's code as it was in
/// main 6e192ba67; the person's page is PairxProfileController (PeerProfilePage). The media cell, the video player and
/// PairxGlass are shared with the shared-media page and live there.
final class PairxNotesProfileController: UIViewController, UIScrollViewDelegate, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    var onAction: ((_ action: String, _ id: String, _ text: String) -> Void)?
    var onMediaForward: ((String) -> Void)?
    var overChat = false

    private var snapshot: PairxProfileSnapshot?
    private var palette = PairxChatPalette.resolved(dark: false)
    private let scroll = UIScrollView()
    private let header = PairxProfileHeaderView()
    private var headerHeight: NSLayoutConstraint!
    private let body = UIStackView()
    private let actions = UIStackView()
    private let infoCard = PairxProfileCard()
    /// «Актуальное» of the person, under the actions.
    private let storiesStrip = UIHostingController(rootView: AnyView(EmptyView()))
    private var storiesListener: UUID?
    private var highlights: [StoryHighlight] = []
    private let notice = UILabel()
    private let padded = UIStackView()
    private let tabsBar = PairxProfileTabsView()
    private let tabsSpacer = UIView()
    private let mediaStatus = UILabel()
    /// Over `mediaStatus`: the folder of the empty tab, or the dropped envelope when it did not load.
    private let mediaBird = PairxAnimationView()
    private let retry = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let grid = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
    private var gridHeight: NSLayoutConstraint!
    private let topEdge = ChatEdgeBlurView(edge: .top)
    private let titleCapsule = UIButton(configuration: PairxGlass.button())
    private let back = UIButton(configuration: PairxGlass.button())
    private let ambient = CAGradientLayer()
    private var requestedMore = false
    private var laidOutWidth: CGFloat = 0
    private var contentReady = false
    private var renderedSnapshot: PairxProfileSnapshot?
    private var attachmentTask: Task<Void, Never>?
    private var photoViewer: PhotoViewerController?
    private var hiddenPhotoID: String?
    private var attachmentGeneration = UUID()
    private var attachmentDirectory: URL?
    private let attachmentSpinner = UIActivityIndicatorView(style: .large)
    private lazy var voiceOverlay = PairxVoiceOverlay(owner: self)
    private var voiceObserver: NSObjectProtocol?

    deinit {
        if let voiceObserver { NotificationCenter.default.removeObserver(voiceObserver) }
        attachmentTask?.cancel()
        if let attachmentDirectory { try? FileManager.default.removeItem(at: attachmentDirectory) }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        scroll.delegate = self
        scroll.alwaysBounceVertical = true
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)

        header.translatesAutoresizingMaskIntoConstraints = false
        // With stories the photo opens them.
        header.onTap = { [weak self] in if self?.openStories() != true { self?.toggleExpanded() } }
        header.onPhotoReady = { [weak self] in
            guard let self, let snapshot = self.snapshot else { return }
            self.updateAmbient(snapshot)
            self.view.setNeedsLayout()
        }
        body.axis = .vertical; body.spacing = 16
        body.isLayoutMarginsRelativeArrangement = true
        body.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: 32, right: 0)
        padded.axis = .vertical; padded.spacing = 16
        padded.isLayoutMarginsRelativeArrangement = true
        padded.layoutMargins = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        body.translatesAutoresizingMaskIntoConstraints = false
        ambient.locations = [0, 0.55, 1]
        scroll.layer.addSublayer(ambient)
        scroll.addSubview(header); scroll.addSubview(body)
        headerHeight = header.heightAnchor.constraint(equalToConstant: 220)
        let content = scroll.contentLayoutGuide, frame = scroll.frameLayoutGuide
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor), scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.topAnchor.constraint(equalTo: content.topAnchor), header.leadingAnchor.constraint(equalTo: frame.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: frame.trailingAnchor), headerHeight,
            body.topAnchor.constraint(equalTo: header.bottomAnchor), body.leadingAnchor.constraint(equalTo: frame.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: frame.trailingAnchor), body.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        actions.axis = .horizontal; actions.spacing = 8; actions.distribution = .fillEqually
        notice.font = .systemFont(ofSize: 13); notice.numberOfLines = 0; notice.textAlignment = .center
        tabsSpacer.heightAnchor.constraint(equalToConstant: 44).isActive = true
        tabsBar.onSelect = { [weak self] id in self?.emit("mediaCategory", text: id) }
        mediaStatus.font = .systemFont(ofSize: 15); mediaStatus.numberOfLines = 0; mediaStatus.textAlignment = .center
        mediaBird.heightAnchor.constraint(equalToConstant: PairxAnimation.side).isActive = true
        mediaBird.isHidden = true
        retry.setTitle(Strings.Common.retry, for: .normal)
        // With some already there only the next page is asked for again: the list kept its place.
        retry.addAction(UIAction { [weak self] _ in
            self?.emit(self?.snapshot?.chat.map { !$0.media.isEmpty && $0.hasMore } == true ? "mediaMore" : "mediaRetry")
        }, for: .touchUpInside)
        if let layout = grid.collectionViewLayout as? UICollectionViewFlowLayout { layout.minimumInteritemSpacing = 2; layout.minimumLineSpacing = 2 }
        grid.backgroundColor = .clear; grid.isScrollEnabled = false
        grid.dataSource = self; grid.delegate = self
        grid.register(PairxProfileMediaCell.self, forCellWithReuseIdentifier: "media")
        voiceObserver = NotificationCenter.default.addObserver(forName: AudioPlayerManager.didChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                for cell in self?.grid.visibleCells ?? [] { (cell as? PairxProfileMediaCell)?.syncVoicePlayback() }
            }
        }
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swipedPane(_:)))
            swipe.direction = direction; grid.addGestureRecognizer(swipe)
        }
        gridHeight = grid.heightAnchor.constraint(equalToConstant: 0); gridHeight.isActive = true
        storiesStrip.view.backgroundColor = .clear
        storiesStrip.view.isHidden = true
        addChild(storiesStrip)
        for item in [actions, storiesStrip.view, infoCard, notice] as [UIView] { padded.addArrangedSubview(item) }
        storiesStrip.didMove(toParent: self)
        if let kit = ChatRuntime.shared.session?.stories { storiesListener = kit.listen { [weak self] in self?.refreshStories() } }
        for item in [padded, tabsSpacer, grid, mediaBird, mediaStatus, spinner, retry] as [UIView] { body.addArrangedSubview(item) }
        body.setCustomSpacing(10, after: tabsSpacer)
        body.setCustomSpacing(2, after: mediaBird)

        topEdge.alpha = 0; topEdge.fadeLength = 44; topEdge.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topEdge)
        view.addSubview(tabsBar)
        titleCapsule.alpha = 0; titleCapsule.isUserInteractionEnabled = false
        titleCapsule.addAction(UIAction { [weak self] _ in self?.scroll.setContentOffset(.zero, animated: true) }, for: .touchUpInside)
        titleCapsule.translatesAutoresizingMaskIntoConstraints = false
        titleCapsule.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        back.configuration?.image = UIImage(systemName: "chevron.left", withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold))
        back.accessibilityLabel = Strings.Common.back
        back.addAction(UIAction { [weak self] _ in self?.emit("back") }, for: .touchUpInside)
        back.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(titleCapsule); view.addSubview(back)
        // The system's bar has the back button and the title now; the page's own are kept only hidden, so
        // the layout that hangs on them stays as it was.
        back.isHidden = true; titleCapsule.isHidden = true; topEdge.isHidden = true
        attachmentSpinner.hidesWhenStopped = true
        attachmentSpinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(attachmentSpinner)
        NSLayoutConstraint.activate([
            attachmentSpinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            attachmentSpinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            topEdge.topAnchor.constraint(equalTo: view.topAnchor), topEdge.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topEdge.trailingAnchor.constraint(equalTo: view.trailingAnchor), topEdge.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 84),
            back.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            back.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 2),
            back.widthAnchor.constraint(equalToConstant: 44), back.heightAnchor.constraint(equalToConstant: 44),
            titleCapsule.centerXAnchor.constraint(equalTo: view.centerXAnchor), titleCapsule.centerYAnchor.constraint(equalTo: back.centerYAnchor),
            titleCapsule.heightAnchor.constraint(equalToConstant: 44),
            titleCapsule.leadingAnchor.constraint(greaterThanOrEqualTo: back.trailingAnchor, constant: 10),
        ])
        tabsBar.isHidden = true
        // The whole page comes in with the push: not the photo and name first and the rest after.
        revealContent()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        SystemNavigationBar.appear(self, animated: animated, transparent: true) { [weak self] in self?.emit("back") }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        SystemNavigationBar.disappear(self, animated: animated)
        // Leaving for good: popped, dismissed, or inside a navigation controller that is dismissed (the friends screen).
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            if let listener = storiesListener { ChatRuntime.shared.session?.stories?.stopListening(listener); storiesListener = nil }
            cancelAttachment()
        }
    }

    private func revealContent() {
        guard !contentReady else { return }
        contentReady = true
        if let snapshot { render(snapshot, previous: nil) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        voiceOverlay.layout()
        // Below the system bar, which the safe area already holds.
        header.topInset = view.safeAreaInsets.top + 8
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ambient.frame = CGRect(x: 0, y: -600, width: view.bounds.width, height: 600 + header.topInset + 360)
        CATransaction.commit()
        if contentReady, laidOutWidth != view.bounds.width {
            laidOutWidth = view.bounds.width
            grid.collectionViewLayout.invalidateLayout()
        }
        updateHeights()
        // Height changes above invalidate the scroll content's nested stacks.
        // Resolve them before reading the spacer's position for the floating tabs.
        scroll.layoutIfNeeded()
        layoutTabs()
    }

    // MARK: - Stories

    private func refreshStories() {
        guard let snapshot, let kit = ChatRuntime.shared.session?.stories, kit.available, snapshot.saved != true else { header.storyRing = nil; return }
        guard let user = snapshot.user, !user.isEmpty else { header.storyRing = nil; return }
        header.storyRing = kit.store.ring(for: user)
    }

    private func openStories() -> Bool {
        guard let user = snapshot?.user, let session = ChatRuntime.shared.session, let kit = session.stories, header.storyRing != nil else { return false }
        let viewer = StoryViewerController(kit: kit, session: session, peers: [user], start: user)
        presentWhenFree(viewer)
        return true
    }

    private func loadHighlights(_ user: String?) {
        highlights = []
        storiesStrip.view.isHidden = true
        guard let kit = ChatRuntime.shared.session?.stories, kit.available, let user, !user.isEmpty else { return }
        Task { [weak self] in
            guard let found = try? await kit.store.service.highlights(user), let self, self.snapshot?.user == user else { return }
            self.highlights = found
            self.storiesStrip.rootView = AnyView(HighlightsStrip(kit: kit, user: user, highlights: found, own: false).padding(.vertical, 4)
                .environment(\.colorScheme, self.snapshot?.dark == true ? .dark : .light))
            self.storiesStrip.view.isHidden = found.isEmpty
            self.storiesStrip.view.invalidateIntrinsicContentSize()
            self.view.setNeedsLayout()
        }
    }

    func apply(_ value: PairxProfileSnapshot) {
        let previous = snapshot
        guard value != previous else { return }
        if previous?.account != value.account || previous?.peer != value.peer || previous?.chat?.conversation != value.chat?.conversation {
            cancelAttachment()
            if let previous, previous.account != value.account, AudioPlayerManager.shared.account == previous.account {
                AudioPlayerManager.shared.reset()
            }
            if presentedViewController != nil { dismiss(animated: false) }
        } else if previous?.chat?.category != value.chat?.category {
            cancelAttachment()
        }
        snapshot = value
        if value.chat != nil { PairxChatMedia.configure(account: value.account, ticket: value.mediaTicket) }
        photoViewer?.update(photoItems(value))
        if isViewLoaded {
            if contentReady { render(value, previous: renderedSnapshot) }
            else { renderHeader(value, previous: previous) }
        }
    }

    private func emit(_ action: String, id: String = "", text: String = "") { onAction?(action, id, text) }

    // MARK: Rendering

    private func renderHeader(_ value: PairxProfileSnapshot, previous: PairxProfileSnapshot?) {
        voiceOverlay.configure(account: value.account, dark: value.dark) { [weak self] item in
            self?.emit("voiceMessage", id: String(item.messageId), text: item.conversationID)
        }
        palette = .resolved(dark: value.dark)
        overrideUserInterfaceStyle = value.dark ? .dark : .light
        view.backgroundColor = overChat ? .clear : palette.background
        back.configuration?.baseForegroundColor = palette.text
        topEdge.color = palette.background
        var capsule = titleCapsule.configuration ?? PairxGlass.button()
        var title = AttributedString(value.name); title.font = .systemFont(ofSize: 15, weight: .semibold); title.foregroundColor = palette.text
        var subtitle = AttributedString(value.status); subtitle.font = .systemFont(ofSize: 12); subtitle.foregroundColor = value.online ? palette.accent : palette.muted
        capsule.attributedTitle = title; capsule.attributedSubtitle = subtitle
        capsule.titleAlignment = .center; capsule.titleLineBreakMode = .byTruncatingTail
        capsule.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 18, bottom: 4, trailing: 18)
        titleCapsule.configuration = capsule
        if previous?.peer != value.peer || previous?.user != value.user { header.expanded = false; scroll.contentOffset = .zero }
        // The person's colour from their chat row and their messages; by name, as on the friends screen, without a dialog.
        header.configure(name: value.name, status: value.status, online: value.online, avatar: value.avatar_url, palette: palette, saved: value.saved == true,
                         seed: UIAvatarView.colorSeed(id: value.user, name: value.name))
        if !header.hasPhoto { header.expanded = false }
        if previous?.peer != value.peer || previous?.user != value.user { loadHighlights(value.user) }
        refreshStories()
        updateAmbient(value)
    }

    private func updateAmbient(_ value: PairxProfileSnapshot) {
        ambient.colors = [header.tint.withAlphaComponent(value.dark ? 0.42 : 0.3).cgColor, header.tint.withAlphaComponent(value.dark ? 0.16 : 0.12).cgColor, header.tint.withAlphaComponent(0).cgColor]
    }

    private func render(_ value: PairxProfileSnapshot, previous: PairxProfileSnapshot?) {
        renderHeader(value, previous: previous)
        renderedSnapshot = value

        actions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let chat = value.chat
        if value.canMessage { actions.addArrangedSubview(actionButton("message.fill", Strings.Profile.message, action: "message")) }
        // As in the chat header: one button, then audio or video.
        if let chat, chat.calls == true {
            actions.addArrangedSubview(actionButton("phone.fill", Strings.Profile.call, menu: UIMenu(children: [
                UIAction(title: Strings.Profile.audioCall, image: UIImage(systemName: "phone")) { [weak self] _ in self?.emit("call", text: "audio") },
                UIAction(title: Strings.Chat.videoCall, image: UIImage(systemName: "video")) { [weak self] _ in self?.emit("call", text: "video") },
            ])))
        }
        if let chat, chat.preferences {
            actions.addArrangedSubview(actionButton(chat.muted ? "bell.fill" : "bell.slash.fill", chat.muted ? Strings.ChatList.unmuteShort : Strings.ChatList.muteShort,
                                                    enabled: chat.connected && !chat.busy, action: "mute", text: chat.muted ? "false" : "true"))
        }
        // Someone not yet a contact can be added right from the profile.
        if value.friendActions, value.friend == "none" {
            actions.addArrangedSubview(actionButton("person.badge.plus", Strings.Profile.addFriend, enabled: !value.busy, action: "addFriend"))
        }
        // Block, report and the rest live under «ещё».
        var more: [UIMenuElement] = []
        func item(_ title: String, _ symbol: String, destructive: Bool = false, enabled: Bool = true, handler: @escaping () -> Void) -> UIAction {
            var attributes: UIMenuElement.Attributes = destructive ? .destructive : []
            if !enabled { attributes.insert(.disabled) }
            return UIAction(title: title, image: UIImage(systemName: symbol), attributes: attributes) { _ in handler() }
        }
        if let chat, value.saved != true {
            let ready = chat.connected && !chat.busy
            if chat.preferences {
                more.append(item(chat.pinned ? Strings.Profile.unpinChat : Strings.Profile.pinChat, chat.pinned ? "pin.slash" : "pin", enabled: ready) { [weak self] in
                    self?.emit("pin", text: chat.pinned ? "false" : "true")
                })
            }
            // The timer for new messages of the chat, for both sides.
            if chat.autoDeleteSupported == true, chat.preferences {
                let current = chat.autoDelete ?? 0
                let choices = AutoDelete.options.map { option in
                    UIAction(title: option.seconds == 0 ? Strings.Profile.off : option.title, attributes: ready ? [] : .disabled, state: option.seconds == current ? .on : .off) { [weak self] _ in
                        self?.emit("autoDelete", text: String(option.seconds))
                    }
                }
                more.append(UIMenu(title: current > 0 ? Strings.Profile.autoDeleteValue(AutoDelete.title(current)) : Strings.Profile.autoDelete, image: UIImage(systemName: "timer"), children: choices))
            }
            if chat.reports {
                let reasons = [("spam", Strings.Chat.reportSpam), ("abuse", Strings.Chat.reportAbuse), ("illegal", Strings.Chat.reportIllegal), ("other", Strings.Chat.reportOther)].map { id, title in
                    UIAction(title: title, attributes: ready ? [] : .disabled) { [weak self] _ in self?.emit("report", text: id) }
                }
                more.append(UIMenu(title: Strings.Chat.report, image: UIImage(systemName: "exclamationmark.bubble"), children: reasons))
            }
            more.append(item(chat.blocked ? Strings.Chat.unblock : Strings.Chat.block, "hand.raised", destructive: !chat.blocked, enabled: ready) { [weak self] in self?.confirmBlock() })
        }
        if value.friendActions, value.friend != "none" {
            let title = value.friend == "friend" ? Strings.Profile.removeFriend : value.friend == "incoming" ? Strings.Profile.declineRequest : Strings.Profile.cancelRequest
            more.append(item(title, "person.badge.minus", destructive: true, enabled: !value.busy) { [weak self] in self?.confirmRemoveFriend(title) })
        }
        if !more.isEmpty { actions.addArrangedSubview(actionButton("ellipsis", Strings.Chat.moreActions, menu: UIMenu(children: more))) }
        actions.isHidden = actions.arrangedSubviews.isEmpty

        var rows: [PairxProfileCard.Row] = []
        if !value.bio.isEmpty { rows.append(.init(caption: Strings.Profile.bio, text: value.bio)) }
        if !value.group.isEmpty { rows.append(.init(caption: Strings.Profile.studyGroup, text: value.group)) }
        let relation = value.friend == "friend" ? Strings.Profile.isFriend : value.friend == "incoming" ? Strings.Profile.wantsFriend
            : value.friend == "outgoing" ? Strings.Profile.requestSent : ""
        // Without presence the relation is already the status line under the name.
        if !relation.isEmpty, relation != value.status { rows.append(.init(caption: Strings.Profile.friendsCaption, text: relation)) }
        // A running timer is said in the profile, and changed from there.
        if let chat, chat.autoDeleteSupported == true, chat.preferences, let timer = chat.autoDelete, timer > 0 {
            rows.append(.init(caption: Strings.Profile.autoDeleteCaption, text: AutoDelete.title(timer)) { [weak self] in self?.chooseAutoDelete(current: timer, enabled: chat.connected) })
        }
        if value.friendActions, value.friend == "incoming" {
            rows.append(.init(text: Strings.Profile.acceptRequest, color: palette.accent, enabled: !value.busy) { [weak self] in self?.confirmAcceptFriend() })
        }
        infoCard.update(rows, palette: palette); infoCard.isHidden = rows.isEmpty

        notice.text = value.notice; notice.textColor = palette.muted; notice.isHidden = value.notice.isEmpty

        let media = chat?.mediaSupported == true ? chat : nil
        tabsSpacer.isHidden = media == nil; tabsBar.isHidden = media == nil; grid.isHidden = media == nil
        if let media {
            tabsBar.update(tabs: panes, selected: media.category, palette: palette)
            let failed = !media.mediaError.isEmpty
            // What the tab will hold, as the group's page says it (GroupMedia.swift).
            let empty = media.category == "files" ? Strings.Profile.emptyFiles : media.category == "voice" ? Strings.Profile.emptyVoice
                : media.category == "links" ? Strings.Profile.emptyLinks : media.category == "apps" ? Strings.Profile.emptyApps
                : Strings.Profile.emptyMedia
            mediaStatus.text = failed ? media.mediaError : empty
            mediaStatus.textColor = palette.muted
            mediaStatus.isHidden = !(failed || (media.media.isEmpty && !media.mediaBusy))
            mediaBird.isHidden = mediaStatus.isHidden
            if !mediaBird.isHidden { mediaBird.show(failed ? .error : .folder(media.category), dark: value.dark) }
            retry.isHidden = !failed; retry.tintColor = palette.accent
            if media.mediaBusy && media.media.isEmpty { spinner.startAnimating() } else { spinner.stopAnimating() }
            spinner.isHidden = !spinner.isAnimating
            if previous?.chat?.media != media.media || previous?.chat?.category != media.category || previous?.dark != value.dark {
                grid.backgroundColor = .clear
                grid.reloadData()
            }
            if !media.mediaBusy { requestedMore = false }
        } else {
            mediaStatus.isHidden = true; mediaBird.isHidden = true; retry.isHidden = true; spinner.stopAnimating(); spinner.isHidden = true
        }
        view.setNeedsLayout()
    }

    /// The auto-delete row's choices: new messages of this chat go for both after the chosen time.
    private func chooseAutoDelete(current: Int, enabled: Bool) {
        let sheet = UIAlertController(title: Strings.Profile.autoDeleteTitle, message: Strings.Profile.autoDeleteNote, preferredStyle: .actionSheet)
        for option in AutoDelete.options {
            let action = UIAlertAction(title: option.seconds == 0 ? Strings.Profile.off : option.title, style: option.seconds == 0 ? .destructive : .default) { [weak self] _ in
                self?.emit("autoDelete", text: String(option.seconds))
            }
            action.isEnabled = enabled && option.seconds != current
            sheet.addAction(action)
        }
        sheet.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        sheet.popoverPresentationController?.sourceView = infoCard
        presentWhenFree(sheet)
    }

    private static var allPanes: [(id: String, title: String)] {
        [(id: "media", title: Strings.Profile.paneMedia), (id: "files", title: Strings.Profile.paneFiles), (id: "voice", title: Strings.Profile.paneVoice),
         (id: "links", title: Strings.Profile.paneLinks), (id: "apps", title: Strings.ChatList.sectionApps)]
    }
    /// «Ссылки» and «Приложения» where the server lists them (`conversation_media`).
    private var panes: [(id: String, title: String)] {
        Self.allPanes.filter { ($0.id != "links" || snapshot?.chat?.links == true) && ($0.id != "apps" || snapshot?.chat?.apps == true) }
    }

    /// The tab capsule rides with the content, then stays pinned under the top bar.
    private func layoutTabs() {
        guard !tabsBar.isHidden else { return }
        let size = tabsBar.intrinsicContentSize
        let natural = tabsSpacer.convert(tabsSpacer.bounds, to: view).minY
        let width = min(size.width, view.bounds.width - 32)
        tabsBar.frame = CGRect(x: ((view.bounds.width - width) / 2).rounded(), y: max(view.safeAreaInsets.top + 4, natural), width: width, height: size.height)
    }

    @objc private func swipedPane(_ gesture: UISwipeGestureRecognizer) {
        guard let current = snapshot?.chat?.category, let index = panes.firstIndex(where: { $0.id == current }) else { return }
        let next = index + (gesture.direction == .left ? 1 : -1)
        if panes.indices.contains(next) { emit("mediaCategory", text: panes[next].id) }
    }

    private func updateHeights() {
        let width = view.bounds.width
        guard width > 0 else { return }
        let target = header.height(for: width)
        if headerHeight.constant != target { headerHeight.constant = target }
        guard contentReady else { return }
        grid.layoutIfNeeded()
        let height = grid.isHidden ? 0 : grid.collectionViewLayout.collectionViewContentSize.height
        if gridHeight.constant != height { gridHeight.constant = height }
    }

    private func actionButton(_ symbol: String, _ title: String, enabled: Bool = true, action: String = "", text: String = "", menu: UIMenu? = nil) -> UIButton {
        var config = PairxGlass.button(fallback: palette.surface)
        // Glass buttons recolour template images; a pre-tinted image keeps the accent.
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .medium))?
            .withTintColor(palette.accent, renderingMode: .alwaysOriginal)
        config.imagePlacement = .top; config.imagePadding = 4
        var label = AttributedString(title); label.font = .systemFont(ofSize: 11)
        config.attributedTitle = label
        config.baseForegroundColor = palette.accent
        config.cornerStyle = .fixed; config.background.cornerRadius = 16
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 4, bottom: 8, trailing: 4)
        let button = UIButton(configuration: config, primaryAction: menu == nil ? UIAction { [weak self] _ in self?.emit(action, text: text) } : nil)
        if let menu { button.menu = menu; button.showsMenuAsPrimaryAction = true }
        button.isEnabled = enabled
        button.accessibilityLabel = title
        button.heightAnchor.constraint(equalToConstant: 58).isActive = true
        return button
    }

    private func confirm(title: String, message: String?, action: String, destructive: Bool = true, handler: @escaping () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: action, style: destructive ? .destructive : .default) { _ in handler() })
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.popoverPresentationController?.sourceView = actions
        presentWhenFree(alert)
    }
    private func confirmBlock() {
        guard let snapshot, let chat = snapshot.chat else { return }
        if chat.blocked { emit("block", text: "false"); return }
        confirm(title: Strings.Chat.blockQuestion(snapshot.name), message: Strings.Chat.blockNote, action: Strings.Chat.block) { [weak self] in
            self?.emit("block", text: "true")
        }
    }
    private func confirmAcceptFriend() {
        guard snapshot != nil else { return }
        emit("acceptFriend")
    }
    private func confirmRemoveFriend(_ title: String) {
        guard let snapshot else { return }
        confirm(title: "\(title)?", message: snapshot.friend == "friend" ? Strings.Profile.removeFriendNote(snapshot.name) : nil, action: title) { [weak self] in
            self?.emit("removeFriend")
        }
    }

    // MARK: Header

    private func toggleExpanded() { setExpanded(!header.expanded) }
    private func setExpanded(_ value: Bool) {
        guard header.hasPhoto || !value, header.expanded != value else { return }
        header.expanded = value
        headerHeight.constant = header.height(for: view.bounds.width)
        UIView.animate(withDuration: 0.42, delay: 0, usingSpringWithDamping: 0.86, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            if !value { self.scroll.contentOffset.y = 0 }
            self.view.layoutIfNeeded()
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let offset = scrollView.contentOffset.y
        if scrollView.isTracking {
            if !header.expanded, offset < -64 { setExpanded(true) }
            else if header.expanded, offset > 48 { setExpanded(false) }
        }
        let fade = header.titleBottom - view.safeAreaInsets.top
        let shown = max(0, min(1, (offset - fade + 24) / 24))
        layoutTabs()
        // The name goes into the system bar once it has scrolled under it.
        let title = shown > 0.5 ? snapshot?.name : nil
        if navigationItem.title != title { navigationItem.title = title }
        if contentReady, let chat = snapshot?.chat, chat.hasMore, !chat.mediaBusy, chat.mediaError.isEmpty, !requestedMore,
           offset + scrollView.bounds.height > scrollView.contentSize.height - 240 {
            requestedMore = true; emit("mediaMore")
        }
    }

    // MARK: Shared media

    private var items: [PairxMessage] { snapshot?.chat?.media ?? [] }
    private var gridMode: Bool { snapshot?.chat?.category == "media" }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { contentReady ? items.count : 0 }
    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "media", for: indexPath) as! PairxProfileMediaCell
        cell.configure(items[indexPath.item], grid: gridMode, palette: palette, last: indexPath.item == items.count - 1, link: link(items[indexPath.item]),
                       app: app(items[indexPath.item]), sender: sender(items[indexPath.item]))
        cell.photoView.alpha = items[indexPath.item].id == hiddenPhotoID ? 0 : 1
        return cell
    }
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = collectionView.bounds.width
        guard gridMode else { return CGSize(width: width, height: 62) }
        let side = floor((width - 4) / 3)
        return CGSize(width: side, height: side)
    }
    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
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
        return UIContextMenuConfiguration(identifier: id as NSString, previewProvider: nil) { [weak self] _ in
            guard let self, let message = self.currentMedia(id, scope: scope) else { return nil }
            func item(_ title: String, _ symbol: String, enabled: Bool = true, action: @escaping (PairxNotesProfileController, PairxMessage) -> Void) -> UIAction {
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
    private func openMedia(_ message: PairxMessage, action: MediaAction) { whenFree { [weak self] in self?.showMedia(message, action: action) } }
    private func showMedia(_ message: PairxMessage, action: MediaAction) {
        guard let scope = snapshot else { return }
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
                // Downloaded once and kept on the phone (MediaCache), as the person's page does: opening it again does
                // not download it again. The kept file is the cache's, never deleted here.
                let file = try await PairxSharedMediaController.localFile(message, url: url)
                guard let self, !Task.isCancelled, self.attachmentGeneration == generation,
                      self.currentMedia(message.id, scope: scope) != nil, self.view.window != nil,
                      self.navigationController.map({ $0.topViewController === self }) ?? true,
                      self.presentedViewController == nil else { return }
                if let old = self.attachmentDirectory { try? FileManager.default.removeItem(at: old) }
                // A photo's temporary copy for the share sheet goes when the next one comes; a kept file stays.
                self.attachmentDirectory = message.photo_id != nil ? file.deletingLastPathComponent() : nil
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
                        // A picture sent as a file in the photo viewer, alone; any other file as a page (DocumentReaderController),
                        // as on a person's page of shared things.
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

    // MARK: Photos

    /// Shared photos newest first, as the grid: the cell to the right of one there is the next photo to the right here.
    private func photoItems(_ scope: PairxProfileSnapshot) -> [PhotoViewerItem] {
        guard let chat = scope.chat, chat.category == "media" else { return [] }
        return chat.media.sorted { $0.created_at > $1.created_at }.compactMap { PhotoViewerItem($0, selfID: chat.selfID ?? "", peer: scope.name) }
    }

    private func photoCell(_ id: String) -> PairxProfileMediaCell? {
        guard gridMode, let index = items.firstIndex(where: { $0.id == id }) else { return nil }
        return grid.cellForItem(at: IndexPath(item: index, section: 0)) as? PairxProfileMediaCell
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
            if let previous = self.hiddenPhotoID { self.photoCell(previous)?.photoView.alpha = 1 }
            self.hiddenPhotoID = id
            if let id { self.photoCell(id)?.photoView.alpha = 0 }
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

// MARK: - Shared media tabs

/// A glass capsule sized to its titles with a pill that slides under the
/// selected one; tap a title or drag across the capsule.
final class PairxProfileTabsView: UIView, UIGestureRecognizerDelegate {
    var onSelect: ((String) -> Void)?
    private let glass = PairxGlass.view(interactive: true)
    /// Five or six tabs do not fit a narrow phone: they scroll inside the capsule.
    private let strip = UIScrollView()
    private let lens = UIView()
    private lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
    private var buttons: [UIButton] = []
    private var ids: [String] = []
    private var titles: [String] = []
    /// A symbol before a title, by the tab's id (a community's voice room: the speaker, not the 🔊 emoji).
    private var symbols: [String: String] = [:]
    private var selected = ""
    /// The tabs fill the capsule's frame (the chat folders): equally wide while they fit; otherwise each is as wide as its title.
    var fills = false { didSet { if fills != oldValue { setNeedsLayout() } } }
    private var palette = PairxChatPalette.resolved(dark: false)
    private var dragging = false
    /// The chat folders' «Изменить порядок»: the tabs after the first `fixed` ones shake and are dragged
    /// to their places; `onReorder` hears the new order of all ids when a drag ends.
    var onReorder: (([String]) -> Void)?
    var fixed = 1
    private(set) var reordering = false
    private var lifted: UIButton?
    private var liftOffset: CGFloat = 0
    private lazy var hold: UILongPressGestureRecognizer = {
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        // A hold of 0.2 s, and a finger that moves sideways first scrolls the row instead.
        hold.minimumPressDuration = 0.2
        hold.allowableMovement = 4
        hold.isEnabled = false
        hold.cancelsTouchesInView = true
        hold.delegate = self
        return hold
    }()
    private var edgeScroll: CADisplayLink?
    private var edgeSpeed: CGFloat = 0
    private static let font = UIFont.systemFont(ofSize: 15, weight: .medium)
    /// How far past a slot's border the held tab's centre goes before the tabs swap (and back before they swap back).
    private static let swapMargin: CGFloat = 14
    private static let inset: CGFloat = 3

    override init(frame: CGRect) {
        super.init(frame: frame)
        glass.frame = bounds; glass.autoresizingMask = [.flexibleWidth, .flexibleHeight]; glass.clipsToBounds = true
        glass.layer.cornerCurve = .continuous
        addSubview(glass)
        strip.showsHorizontalScrollIndicator = false; strip.alwaysBounceHorizontal = false; strip.clipsToBounds = true
        glass.contentView.addSubview(strip)
        lens.isUserInteractionEnabled = false; lens.layer.cornerCurve = .continuous
        strip.addSubview(lens)
        addGestureRecognizer(pan)
        addGestureRecognizer(hold)
        accessibilityTraits = .tabBar
    }
    required init?(coder: NSCoder) { fatalError() }

    private var widths: [CGFloat] {
        zip(ids, titles).map { id, title in ceil(Self.label(title, symbol: symbols[id], color: .label).size().width) + 32 }
    }
    /// A tab's words, after its symbol when it has one.
    private static func label(_ title: String, symbol: String?, color: UIColor) -> NSAttributedString {
        let words = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: color])
        guard let symbol else { return words }
        let line = NSMutableAttributedString(attributedString: TextIcon.prefix(symbol, font: font, color: color))
        line.append(words)
        return line
    }
    private static func widths(_ titles: [String]) -> [CGFloat] {
        titles.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) + 32 }
    }
    /// The capsule's natural width for these titles; a narrower frame makes them scroll inside it.
    static func width(for titles: [String]) -> CGFloat { widths(titles).reduce(0, +) + inset * 2 }
    override var intrinsicContentSize: CGSize { CGSize(width: widths.reduce(0, +) + Self.inset * 2, height: 44) }

    func update(tabs: [(id: String, title: String)], selected: String, palette: PairxChatPalette, symbols: [String: String] = [:]) {
        self.palette = palette
        // While a tab is held its place is the finger's: the next update waits for the drop.
        if lifted == nil, ids != tabs.map(\.id) || titles != tabs.map(\.title) || self.symbols != symbols {
            ids = tabs.map(\.id); titles = tabs.map(\.title); self.symbols = symbols
            buttons.forEach { $0.removeFromSuperview() }
            buttons = tabs.map { tab in
                let button = UIButton(type: .custom)
                button.setTitle(tab.title, for: .normal); button.titleLabel?.font = Self.font
                button.addAction(UIAction { [weak self] _ in if self?.reordering == false { self?.onSelect?(tab.id) } }, for: .touchUpInside)
                strip.addSubview(button)
                return button
            }
            invalidateIntrinsicContentSize(); setNeedsLayout()
            if reordering { buttons.forEach { $0.isUserInteractionEnabled = false }; shake() }
        }
        backgroundColor = PairxGlass.available ? .clear : palette.surface
        layer.cornerCurve = .continuous
        lens.backgroundColor = palette.text.withAlphaComponent(0.12)
        for (index, button) in buttons.enumerated() {
            let active = ids[index] == selected
            button.setTitleColor(active ? palette.text : palette.muted, for: .normal)
            if let symbol = symbols[ids[index]] {
                button.setAttributedTitle(Self.label(titles[index], symbol: symbol, color: active ? palette.text : palette.muted), for: .normal)
            }
            button.accessibilityTraits = active ? [.button, .selected] : .button
        }
        guard self.selected != selected else { return }
        let animated = !self.selected.isEmpty && window != nil
        self.selected = selected
        guard animated, !dragging else { setNeedsLayout(); return }
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.78, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) { self.placeLens() }
        revealSelected(animated: true)
    }

    /// The tab under a point of this view (a long press on a chat folder), if any.
    func tabID(at point: CGPoint) -> String? {
        let x = convert(point, to: strip).x
        return buttons.firstIndex { $0.frame.minX <= x && x < $0.frame.maxX }.map { ids[$0] }
    }

    /// The chosen tab is brought into view when the row scrolls.
    private func revealSelected(animated: Bool) {
        guard let index = ids.firstIndex(of: selected), buttons.indices.contains(index), strip.bounds.width > 0,
              strip.contentSize.width > strip.bounds.width else { return }
        // Worked out here rather than by scrollRectToVisible: a layout at zero width left the row scrolled past its first
        // tab (Медиа showed as «диа»), and a tab already partly visible was never brought back.
        let frame = buttons[index].frame.insetBy(dx: -24, dy: 0)
        var x = strip.contentOffset.x
        if frame.minX < x { x = frame.minX } else if frame.maxX > x + strip.bounds.width { x = frame.maxX - strip.bounds.width }
        x = min(max(0, x), strip.contentSize.width - strip.bounds.width)
        if abs(x - strip.contentOffset.x) > 0.5 { strip.setContentOffset(CGPoint(x: x, y: 0), animated: animated) }
    }

    private func placeLens() {
        guard let index = ids.firstIndex(of: selected), buttons.indices.contains(index) else { lens.frame = .zero; return }
        lens.frame = buttons[index].frame
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        glass.layer.cornerRadius = bounds.height / 2
        layer.cornerRadius = bounds.height / 2
        strip.frame = bounds
        let height = bounds.height - Self.inset * 2
        var x = Self.inset
        var natural = widths
        // Filling: equal tabs while the widest fits its share, as a segmented control's; else each gets an equal part of what is left.
        if fills, !natural.isEmpty {
            let room = bounds.width - Self.inset * 2, share = room / CGFloat(natural.count)
            if natural.max() ?? 0 <= share { natural = natural.map { _ in share } }
            else { let spare = max(0, room - natural.reduce(0, +)) / CGFloat(natural.count); natural = natural.map { $0 + spare } }
        }
        for (index, width) in natural.enumerated() where buttons.indices.contains(index) {
            let slot = CGRect(x: x, y: Self.inset, width: width, height: height); x += width
            // The held tab is lifted (scaled): it keeps the finger's place and is sized by bounds and centre.
            if buttons[index] === lifted {
                buttons[index].bounds.size = slot.size; buttons[index].center.y = slot.midY
            } else {
                buttons[index].frame = slot
            }
        }
        let scrolls = x + Self.inset > bounds.width + 0.5
        strip.contentSize = CGSize(width: x + Self.inset, height: bounds.height)
        // Dragging the lens across the tabs only while they all show; a row that scrolls is swiped instead.
        pan.isEnabled = !scrolls && !reordering
        lens.layer.cornerRadius = height / 2
        if !dragging { placeLens() }
        if scrolls, !strip.isDragging, !strip.isDecelerating { revealSelected(animated: false) }
    }

    // MARK: Reordering

    func setReordering(_ on: Bool) {
        guard on != reordering else { return }
        reordering = on
        hold.isEnabled = on
        // A quick swipe still scrolls a row that does not fit; a hold lifts a tab and stops the row (held, .began).
        for button in buttons { button.isUserInteractionEnabled = !on }
        lens.alpha = on ? 0 : 1
        setNeedsLayout()
        if on { shake() } else {
            for button in buttons { button.layer.removeAnimation(forKey: "shake"); button.transform = .identity }
        }
    }

    /// Shaking of what may be moved: each tab its own small turn, out of step with the others.
    private func shake() {
        for (index, button) in buttons.enumerated() {
            button.layer.removeAnimation(forKey: "shake")
            guard index >= fixed, !UIAccessibility.isReduceMotionEnabled else { continue }
            let turn = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            // Visible at a glance, as the home screen's: a few degrees, out of step with the neighbours.
            turn.values = [-0.035, 0.035, -0.035]
            turn.keyTimes = [0, 0.5, 1]
            turn.duration = 0.3
            turn.repeatCount = .infinity
            turn.timeOffset = Double.random(in: 0..<0.25)
            button.layer.add(turn, forKey: "shake")
        }
    }

    /// The capsule's context menu and the glass have presses of their own; while reordering the hold must not wait for them.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === hold
    }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        let x = gesture.location(in: strip).x
        switch gesture.state {
        case .began:
            guard let index = buttons.firstIndex(where: { $0.frame.minX <= x && x < $0.frame.maxX }), index >= fixed else {
                gesture.state = .cancelled; return
            }
            let button = buttons[index]
            lifted = button
            // The row stops under the finger: from here the drag is the tab's (scrollEdge scrolls it at an edge).
            strip.panGestureRecognizer.isEnabled = false; strip.panGestureRecognizer.isEnabled = true
            strip.isScrollEnabled = false
            liftOffset = x - button.center.x
            button.layer.removeAnimation(forKey: "shake")
            strip.bringSubviewToFront(button)
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
                button.transform = CGAffineTransform(scaleX: 1.15, y: 1.15); button.alpha = 0.9
            }
        case .changed:
            guard let button = lifted else { return }
            move(button, to: x)
            // Near an edge of a row that scrolls, the row follows the finger.
            let local = gesture.location(in: self).x
            edgeSpeed = local < 40 ? -(40 - local) / 3 : local > bounds.width - 40 ? (local - (bounds.width - 40)) / 3 : 0
            if edgeSpeed != 0, edgeScroll == nil, strip.contentSize.width > strip.bounds.width + 0.5 {
                let link = CADisplayLink(target: self, selector: #selector(scrollEdge))
                link.add(to: .main, forMode: .common)
                edgeScroll = link
            }
        default:
            edgeScroll?.invalidate(); edgeScroll = nil; edgeSpeed = 0
            strip.isScrollEnabled = true
            guard let button = lifted else { return }
            lifted = nil
            UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0) {
                button.transform = .identity; button.alpha = 1
                self.layoutSubviews()
            } completion: { _ in if self.reordering { self.shake() } }
            onReorder?(ids)
        }
    }

    @objc private func scrollEdge() {
        guard edgeSpeed != 0, let button = lifted else { edgeScroll?.invalidate(); edgeScroll = nil; return }
        let maxX = max(0, strip.contentSize.width - strip.bounds.width)
        let x = min(max(0, strip.contentOffset.x + edgeSpeed), maxX)
        guard x != strip.contentOffset.x else { return }
        let moved = x - strip.contentOffset.x
        strip.contentOffset.x = x
        move(button, to: button.center.x + liftOffset + moved)
    }

    /// The held tab follows the finger; passing a neighbour's middle swaps their places, the others glide.
    private func move(_ button: UIButton, to x: CGFloat) {
        guard let from = buttons.firstIndex(of: button) else { return }
        // Between the fixed tabs and the row's end: «Все чаты» keeps its place.
        let first = fixed > 0 && buttons.count >= fixed ? buttons[fixed - 1].frame.maxX : Self.inset
        let last = strip.contentSize.width - Self.inset
        let half = button.bounds.width / 2
        button.center.x = min(max(first + half, x - liftOffset), last - half)
        var to = from
        // The held tab's centre against the borders of its slot, with a margin either way: past the border by `swapMargin`
        // it moves into the next slot, and only a return past the same border by as much moves it back, so a small
        // wobble of the finger at the border does not swap the tabs to and fro.
        let centre = button.center.x
        if from + 1 < buttons.count, centre > buttons[from + 1].frame.minX + Self.swapMargin { to = from + 1 }
        else if from - 1 >= fixed, centre < buttons[from - 1].frame.maxX - Self.swapMargin { to = from - 1 }
        guard to != from else { return }
        buttons.swapAt(from, to); ids.swapAt(from, to); titles.swapAt(from, to)
        UISelectionFeedbackGenerator().selectionChanged()
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) { self.layoutSubviews() }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        guard !buttons.isEmpty else { return }
        let x = gesture.location(in: strip).x
        switch gesture.state {
        case .began, .changed:
            dragging = true
            let width = lens.bounds.width
            lens.frame.origin.x = max(Self.inset, min(bounds.width - Self.inset - width, x - width / 2))
        case .ended, .cancelled, .failed:
            dragging = false
            let nearest = buttons.enumerated().min { abs($0.element.frame.midX - x) < abs($1.element.frame.midX - x) }?.offset ?? 0
            let id = ids[nearest]
            if id == selected {
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0) { self.placeLens() }
            } else { onSelect?(id) }
        default: break
        }
    }
}

// MARK: - Header

/// Collapsed: a round avatar above the centred name. Expanded (tap or pull
/// down, only with a photo): the photo fills the width and the name moves
/// onto it.
final class PairxProfileHeaderView: UIView {
    var onTap: (() -> Void)?
    var onPhotoReady: (() -> Void)?
    var expanded = false { didSet { if oldValue != expanded { setNeedsLayout() } } }
    /// Stories of the person around the collapsed photo: the gradient while some are new, grey once seen.
    var storyRing: StoryRing? { didSet { if oldValue != storyRing { setNeedsLayout() } } }
    private let ringGradient = CAGradientLayer()
    private let ringMask = CAShapeLayer()
    var topInset: CGFloat = 96 { didSet { if oldValue != topInset { setNeedsLayout() } } }
    private(set) var hasPhoto = false
    /// Dominant colour of the photo or of the generated avatar; tints the backdrop behind the glass.
    private(set) var tint = UIColor.systemBlue
    /// Bottom of the name in this view's coordinates: where the bar title takes over.
    private(set) var titleBottom: CGFloat = 0

    private let avatar = UIImageView()
    private let initials = UILabel()
    /// The bookmark of Saved Messages in place of initials.
    private let symbol = UIImageView()
    private let gradient = CAGradientLayer()
    private let shade = CAGradientLayer()
    private let name = UILabel()
    private let status = UILabel()
    private var palette = PairxChatPalette.resolved(dark: false)
    private var online = false
    private var avatarKey: String?
    private var photoTint: UIColor?
    private var placeholderTint = UIColor.systemBlue
    private var avatarGeneration = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        avatar.contentMode = .scaleAspectFill; avatar.clipsToBounds = true; avatar.isUserInteractionEnabled = true
        avatar.layer.cornerCurve = .continuous
        avatar.layer.insertSublayer(gradient, at: 0)
        shade.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.55).cgColor]
        avatar.layer.addSublayer(shade)
        initials.font = .systemFont(ofSize: 38, weight: .semibold); initials.textColor = .white; initials.textAlignment = .center
        name.font = .systemFont(ofSize: 24, weight: .semibold); name.numberOfLines = 1; name.lineBreakMode = .byTruncatingTail
        status.font = .systemFont(ofSize: 16)
        symbol.image = NotesGlyph.image(side: 100)
        symbol.tintColor = .white; symbol.contentMode = .center; symbol.isHidden = true
        addSubview(avatar); avatar.addSubview(initials); avatar.addSubview(symbol); addSubview(name); addSubview(status)
        avatar.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        avatar.isAccessibilityElement = true; avatar.accessibilityLabel = Strings.Profile.photo; avatar.accessibilityTraits = .button
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func tapped() { onTap?() }

    func configure(name text: String, status statusText: String, online: Bool, avatar dataURL: String?, palette: PairxChatPalette, saved: Bool = false, seed: Int? = nil) {
        self.palette = palette; self.online = online
        name.text = text; status.text = statusText
        if avatarKey != dataURL {
            avatarKey = dataURL
            avatarGeneration += 1
            let generation = avatarGeneration
            avatar.image = nil; hasPhoto = false; photoTint = nil
            if let dataURL {
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let image: UIImage? = {
                        guard let comma = dataURL.firstIndex(of: ","), let data = Data(base64Encoded: String(dataURL[dataURL.index(after: comma)...])),
                              let decoded = UIImage(data: data) else { return nil }
                        return decoded.preparingForDisplay() ?? decoded
                    }()
                    let tint = image.flatMap(PairxGlass.averageColor)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.avatarGeneration == generation else { return }
                        self.avatar.image = image; self.hasPhoto = image != nil; self.photoTint = tint
                        self.initials.isHidden = self.hasPhoto; self.gradient.isHidden = self.hasPhoto
                        self.tint = tint ?? self.placeholderTint
                        self.setNeedsLayout(); self.onPhotoReady?()
                    }
                }
            }
        }
        initials.isHidden = hasPhoto || saved; gradient.isHidden = hasPhoto; symbol.isHidden = !saved
        initials.text = UIAvatarView.initials(from: text)
        let colorSeed = seed ?? UIAvatarView.colorSeed(id: nil, name: text)
        let colors = saved ? (top: UIColor.pairxAccentFill, bottom: UIColor.pairxAccentFill.withAlphaComponent(0.8))
            : UIAvatarView.paletteGradient(forSeed: colorSeed)
        // Initials «тон в тон», as everywhere (UIAvatarView); the hue itself still tints the backdrop.
        let tone = saved ? UIAvatarView.systemTone : UIAvatarView.tone(forSeed: colorSeed)
        let fill = tone.fill.resolvedColor(with: traitCollection).cgColor
        gradient.colors = [fill, fill]
        initials.textColor = tone.ink
        symbol.tintColor = tone.ink
        placeholderTint = colors.top
        tint = photoTint ?? colors.top
        setNeedsLayout()
    }

    func height(for width: CGFloat) -> CGFloat {
        expanded && hasPhoto ? width : topInset + 100 + 12 + 32 + 1 + 20 + 20
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        let open = expanded && hasPhoto
        let nameSize = name.sizeThatFits(CGSize(width: width - 40, height: 40))
        let statusSize = status.sizeThatFits(CGSize(width: width - 40, height: 30))
        let nameWidth = min(nameSize.width, width - 40), statusWidth = min(statusSize.width, width - 40)
        if open {
            avatar.frame = CGRect(x: 0, y: 0, width: width, height: width)
            avatar.layer.cornerRadius = 0
            status.frame = CGRect(x: 20, y: width - 18 - 20, width: statusWidth, height: 20)
            name.frame = CGRect(x: 20, y: status.frame.minY - 2 - 34, width: nameWidth, height: 34)
            name.textColor = .white; status.textColor = UIColor.white.withAlphaComponent(0.82)
        } else {
            avatar.frame = CGRect(x: (width - 100) / 2, y: topInset, width: 100, height: 100)
            avatar.layer.cornerRadius = 50
            name.frame = CGRect(x: (width - nameWidth) / 2, y: avatar.frame.maxY + 12, width: nameWidth, height: 32)
            status.frame = CGRect(x: (width - statusWidth) / 2, y: name.frame.maxY + 1, width: statusWidth, height: 20)
            name.textColor = palette.text; status.textColor = online ? palette.accent : palette.muted
        }
        titleBottom = name.frame.maxY
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if ringGradient.superlayer == nil {
            ringGradient.type = .conic; ringGradient.startPoint = CGPoint(x: 0.5, y: 0.5); ringGradient.endPoint = CGPoint(x: 0.5, y: 0)
            ringMask.fillColor = nil; ringMask.lineWidth = 3
            ringGradient.mask = ringMask
            layer.insertSublayer(ringGradient, below: avatar.layer)
        }
        let ringFrame = avatar.frame.insetBy(dx: -6, dy: -6)
        ringGradient.frame = ringFrame
        ringMask.path = UIBezierPath(ovalIn: CGRect(origin: .zero, size: ringFrame.size).insetBy(dx: 1.5, dy: 1.5)).cgPath
        ringMask.strokeColor = UIColor.black.cgColor
        ringGradient.isHidden = open || storyRing == nil
        if let ring = storyRing {
            ringGradient.colors = ring.unread ? (ring.closeFriends ? StoryRingView.closeGradient : StoryRingView.gradient) : [UIColor.systemGray3.cgColor, UIColor.systemGray3.cgColor]
        }
        gradient.frame = avatar.bounds
        shade.frame = CGRect(x: 0, y: avatar.bounds.height - 130, width: avatar.bounds.width, height: 130)
        CATransaction.commit()
        shade.opacity = open ? 1 : 0
        initials.frame = avatar.bounds
        symbol.frame = avatar.bounds
    }
}

// MARK: - Cards

/// Inset grouped section: captioned values and tappable rows with hairlines.
final class PairxProfileCard: UIView {
    struct Row {
        var caption: String?
        var text: String
        var color: UIColor?
        var enabled = true
        var action: (() -> Void)?
        init(caption: String? = nil, text: String, color: UIColor? = nil, enabled: Bool = true, action: (() -> Void)? = nil) {
            self.caption = caption; self.text = text; self.color = color; self.enabled = enabled; self.action = action
        }
    }
    private let stack = UIStackView()
    private let glass = PairxGlass.view(interactive: false)
    private var handlers: [() -> Void] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 24; layer.cornerCurve = .continuous; clipsToBounds = true
        glass.frame = bounds; glass.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(glass)
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        glass.contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(_ rows: [Row], palette: PairxChatPalette) {
        backgroundColor = PairxGlass.available ? .clear : palette.surface
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        handlers = rows.map { $0.action ?? {} }
        for (index, row) in rows.enumerated() {
            let column = UIStackView(); column.axis = .vertical; column.spacing = 3
            column.isLayoutMarginsRelativeArrangement = true
            column.layoutMargins = UIEdgeInsets(top: 13, left: 20, bottom: 13, right: 20)
            if let caption = row.caption {
                let label = UILabel(); label.text = caption; label.font = .systemFont(ofSize: 13); label.textColor = palette.muted
                column.addArrangedSubview(label)
            }
            let label = UILabel(); label.text = row.text; label.font = .systemFont(ofSize: 17); label.numberOfLines = 0
            label.textColor = (row.color ?? palette.text).withAlphaComponent(row.enabled ? 1 : 0.4)
            column.addArrangedSubview(label)
            if row.action != nil {
                let control = PairxProfileRowControl()
                control.tag = index; control.isEnabled = row.enabled
                control.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
                control.accessibilityLabel = row.text; control.isAccessibilityElement = true; control.accessibilityTraits = .button
                column.isUserInteractionEnabled = false
                control.addSubview(column)
                column.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    column.topAnchor.constraint(equalTo: control.topAnchor), column.bottomAnchor.constraint(equalTo: control.bottomAnchor),
                    column.leadingAnchor.constraint(equalTo: control.leadingAnchor), column.trailingAnchor.constraint(equalTo: control.trailingAnchor),
                ])
                stack.addArrangedSubview(control)
            } else {
                stack.addArrangedSubview(column)
            }
            if index < rows.count - 1 {
                let line = UIView(); line.backgroundColor = palette.line
                let holder = UIView(); holder.addSubview(line)
                line.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    holder.heightAnchor.constraint(equalToConstant: 1 / UIScreen.main.scale),
                    line.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 20), line.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                    line.topAnchor.constraint(equalTo: holder.topAnchor), line.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                ])
                stack.addArrangedSubview(holder)
            }
        }
    }
    @objc private func tapped(_ sender: UIControl) { if handlers.indices.contains(sender.tag) { handlers[sender.tag]() } }
}

private final class PairxProfileRowControl: UIControl {
    override var isHighlighted: Bool { didSet { backgroundColor = isHighlighted ? UIColor.label.withAlphaComponent(0.08) : .clear } }
}
