import AVFoundation
import Photos
import PhotosUI
import SwiftUI
import UIKit

/// The full-screen story viewer (2 and 12): people side
/// by side with a cube turn between them; a tap on the left or right goes back or forward, holding pauses and hides
/// the chrome, a swipe down closes, a swipe up opens who viewed (mine) or the reply (others'). Photos play 6 s,
/// videos their own length; the next stories load ahead; what was shown counts as seen.
@MainActor final class StoryViewerController: UIViewController, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, UIGestureRecognizerDelegate,
                                              UIAdaptivePresentationControllerDelegate, PHPickerViewControllerDelegate {
    private let kit: StoriesKit
    private weak var session: ChatSession?
    private var peers: [String]
    private var pageIndex: Int
    private var positions: [String: Int] = [:]
    /// Pages of a fixed list (a section of «Актуальное», the archive) instead of a person's active stories.
    private var fixed: [String: [Story]] = [:]
    private var titles: [String: String] = [:]
    private let collection: UICollectionView
    private var listener: UUID?
    /// Opens a person's profile or chat in the app.
    var onProfile: ((String) -> Void)?
    /// A place sticker with a room of the campus map.
    var onPlace: ((String, String) -> Void)?

    private var player: AVPlayer?
    private var playerEnd: NSObjectProtocol?
    private var covered: NSKeyValueObservation?
    private var link: CADisplayLink?
    private var elapsed: TimeInterval = 0
    private var lastTick: CFTimeInterval = 0
    private var duration: TimeInterval = 6
    private var playing = false
    private var pauses: Set<String> = []
    private var loading: Task<Void, Never>?
    /// The video's cover on its way, while the video itself loads beside it.
    private var cover: Task<Void, Never>?
    /// The people already looked ahead to (`lookAhead`): asked once for each opening of the viewer.
    private var ahead: Set<String> = []
    private var shownStory: String?
    private var muted = false
    /// The sound was turned on here (the button or the volume keys): it plays even with the silent switch.
    private var loud = false
    private var volumeObservation: NSKeyValueObservation?
    private var audioBefore: (category: AVAudioSession.Category, mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions)?
    /// The turn to another person, driven frame by frame (see `go(to:)`).
    private var turn: CADisplayLink?
    private var turnFrom: CGFloat = 0
    private var turnStart: CFTimeInterval = 0
    private let toast = GlassToast()
    /// The notice on screen now: an older one's fading does not hide a newer one.
    private var toastGeneration = 0
    private var keyboardHeight: CGFloat = 0
    /// The story and the words a gallery photo answers.
    private var photoReply: (story: Story, text: String)?
    /// Where a swipe down lets the pages go and how fast: the closing carries them on from there.
    private var thrown: (to: CGFloat, speed: CGFloat)?
    private weak var captionOverlay: StoryCaptionOverlay?

    init(kit: StoriesKit, session: ChatSession?, peers: [String], start: String) {
        self.kit = kit
        self.session = session
        self.peers = peers
        pageIndex = max(0, peers.firstIndex(of: start) ?? 0)
        let layout = StoryCubeLayout()
        layout.scrollDirection = .horizontal
        layout.minimumLineSpacing = 0
        collection = StoryPagesView(frame: .zero, collectionViewLayout: layout)
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = true
        transitioningDelegate = self
        for user in peers { positions[user] = kit.store.startIndex(of: user) }
    }
    /// One page of given stories: a section of «Актуальное» or the archive.
    convenience init(kit: StoriesKit, session: ChatSession?, fixed stories: [Story], title: String, start: Int) {
        self.init(kit: kit, session: session, peers: ["fixed"], start: "fixed")
        fixed["fixed"] = stories
        titles["fixed"] = title
        positions["fixed"] = max(0, min(start, stories.count - 1))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var prefersStatusBarHidden: Bool { true }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        // Over photos and video the glass is always dark, as in the system Photos, whatever the app's theme.
        overrideUserInterfaceStyle = .dark
        view.backgroundColor = .black
        collection.backgroundColor = .black
        collection.isPagingEnabled = true
        collection.showsHorizontalScrollIndicator = false
        collection.contentInsetAdjustmentBehavior = .never
        collection.dataSource = self
        collection.delegate = self
        collection.register(StoryPageCell.self, forCellWithReuseIdentifier: StoryPageCell.reuseID)
        view.addSubview(collection)
        view.addSubview(toast)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = 0.22
        hold.delegate = self
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.delegate = self
        for g in [tap, hold, pan] as [UIGestureRecognizer] { view.addGestureRecognizer(g) }
        listener = kit.listen { [weak self] in self?.storeChanged() }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(resignedActive), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(becameActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboard(_:)), name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Bounds and center, not the frame: a swipe down holds the pages in a transform.
        collection.bounds.size = view.bounds.size
        collection.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        (collection.collectionViewLayout as? UICollectionViewFlowLayout)?.itemSize = view.bounds.size
        for case let cell as StoryPageCell in collection.visibleCells { cell.page.screenInsets = view.safeAreaInsets }
        if collection.contentOffset.x != CGFloat(pageIndex) * view.bounds.width, turn == nil, !collection.isDragging, !collection.isDecelerating {
            collection.contentOffset.x = CGFloat(pageIndex) * view.bounds.width
        }
        let toastWidth = toast.fittingWidth(view.bounds.width - 40)
        toast.frame = CGRect(x: (view.bounds.width - toastWidth) / 2, y: view.safeAreaInsets.top + 60, width: toastWidth, height: 40)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        observeVolume()
        display()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        turn?.invalidate(); turn = nil
        stopPlayback()
        restoreAudio()
        if let listener { kit.stopListening(listener) }
        Task { await kit.store.flushViews() }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: - Pages

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { peers.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: StoryPageCell.reuseID, for: indexPath) as! StoryPageCell
        let user = peers[indexPath.item]
        configure(cell.page, user: user, active: indexPath.item == pageIndex)
        return cell
    }

    private var currentPage: StoryPageView? {
        (collection.cellForItem(at: IndexPath(item: pageIndex, section: 0)) as? StoryPageCell)?.page
    }

    private func stories(_ user: String) -> [Story] { fixed[user] ?? kit.store.stories(of: user) }

    private func configure(_ page: StoryPageView, user: String, active: Bool) {
        page.userID = user
        page.screenInsets = view.safeAreaInsets
        // A reused page does not keep a raise over a keyboard that belonged to another story.
        if page !== currentPage || page.footer.field.isFirstResponder == false { page.keyboardLift = 0 }
        let list = stories(user)
        let index = min(positions[user] ?? 0, max(0, list.count - 1))
        page.progress.configure(count: max(1, list.count), index: index)
        let author = index < list.count ? list[index].user_id : user
        let person = kit.store.users[author]
        page.avatar.configure(url: session?.avatars.url(for: person?.mobile_account_id), name: kit.store.name(of: author), colorSeed: Int(author))
        if let title = titles[user] ?? (author == kit.store.selfID ? Strings.Story.yours : nil) { page.name.text = title }
        else { page.name.text = kit.store.name(of: author) }
        page.close.removeTarget(nil, action: nil, for: .allEvents)
        page.close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        page.mute.removeTarget(nil, action: nil, for: .allEvents)
        page.mute.addTarget(self, action: #selector(muteTapped), for: .touchUpInside)
        guard index < list.count else { page.unavailable.isHidden = false; return }
        let story = list[index]
        page.unavailable.isHidden = true
        page.time.text = Self.ago(story.date)
        page.caption.attributedText = StoryText.caption(story)
        page.caption.isHidden = (story.caption ?? "").isEmpty
        page.captionTap.removeTarget(nil, action: nil)
        page.captionTap.addTarget(self, action: #selector(captionTapped))
        page.mute.isHidden = story.media?.isVideo != true
        let own = story.user_id == kit.store.selfID
        let audience: String? = own ? Self.symbol(story.audience) : (story.close_friends == true ? "star.circle.fill" : nil)
        page.audience.image = own && story.audience == .friends ? FriendsGlyph.image(side: 14) : audience.flatMap { UIImage(systemName: $0) }
        page.audience.tintColor = story.close_friends == true ? UIColor(cgColor: StoryRingView.closeGradient[0]) : .white
        page.secure.secure = !story.sharable && !own
        configureFooter(page, story)
        wireFooter(page, story: story)
        page.more.menu = menu(for: story)
        page.more.showsMenuAsPrimaryAction = true
        // One «…» for my story, the footer's: the same menu twice on one screen.
        page.more.isHidden = own
        page.footer.ownMore.menu = menu(for: story)
        page.footer.ownMore.showsMenuAsPrimaryAction = true
        // The story waits while its menu is open: otherwise it ends under the menu, the next person comes, and the
        // menu still names the previous one.
        for button in [page.more, page.footer.ownMore] {
            button.onMenu = { [weak self] open in if open { self?.pause("menu") } else { self?.resume("menu") } }
        }
        layoutAreas(page, story: story)
        // A neighbour shows its poster at once; the current page plays.
        if let thumb = story.media?.thumbData { page.blur.image = UIImage(data: thumb) } else { page.blur.image = nil }
        if !active {
            page.playerView.playerLayer.player = nil
            page.imageView.image = nil
            if let media = story.media {
                Task { [weak page] in
                    guard let file = await self.kit.file(media, poster: true), page?.userID == user else { return }
                    page?.imageView.image = UIImage(contentsOfFile: file.path)
                }
            }
        }
        page.setNeedsLayout()
    }

    /// Others' stories take a reply unless their author turned replies off for me; mine show who viewed.
    private func configureFooter(_ page: StoryPageView, _ story: Story) {
        let own = story.user_id == kit.store.selfID
        page.footer.configure(own: own, sharable: story.sharable, replies: !own && story.canReply, reaction: story.reaction,
                              views: story.views, reactions: story.reactions)
    }

    private static func symbol(_ audience: StoryAudience?) -> String? {
        switch audience {
        case .everyone: return "globe"
        case .friends: return "person.2.fill"
        case .close_friends: return "star.circle.fill"
        case .selected: return "lock.fill"
        case nil: return nil
        }
    }

    static func ago(_ date: Double) -> String {
        let seconds = Date().timeIntervalSince1970 - date
        if seconds < 60 { return Strings.Story.justNow }
        if seconds < 3600 { return Strings.Story.minutesAgo(Int(seconds / 60)) }
        if seconds < 86_400 { return Strings.Story.hoursAgo(Int(seconds / 3600)) }
        return Date.formatter("d MMMM").string(from: Date(timeIntervalSince1970: date))
    }

    // MARK: - Playback

    /// Shows the current story of the current page: placeholder, then the file, then plays it.
    private func display() {
        // A closing viewer starts nothing: its frame timer would keep it alive, with its sound.
        guard !isBeingDismissed else { return }
        guard pageIndex < peers.count else { leave(); return }
        let user = peers[pageIndex]
        stopPlayback()
        // Left open on the page turned away from, it held this one paused.
        if let captionOverlay { captionOverlay.removeFromSuperview(); pauses.remove("caption") }
        guard let page = currentPage else { return }
        configure(page, user: user, active: true)
        var list = stories(user)
        if list.isEmpty, fixed[user] != nil { page.unavailable.isHidden = false; return }
        if list.isEmpty {
            // A person opened from a ring elsewhere: their stories are fetched first.
            page.spinner.startAnimating()
            loading = Task { [weak self] in
                guard let self else { return }
                list = await self.kit.store.open(user)
                page.spinner.stopAnimating()
                guard !Task.isCancelled else { return }
                if list.isEmpty { page.unavailable.isHidden = false; return }
                self.positions[user] = self.kit.store.startIndex(of: user)
                self.display()
            }
            return
        }
        let index = min(positions[user] ?? 0, list.count - 1)
        positions[user] = index
        let story = list[index]
        page.progress.configure(count: list.count, index: index)
        page.progress.set(fraction: 0)
        elapsed = 0
        loading = Task { [weak self] in
            guard let self else { return }
            if !story.isFull {
                page.spinner.startAnimating()
                await self.kit.store.ensureFull(user, around: index)
                guard !Task.isCancelled else { return }
                let fresh = self.stories(user)
                guard index < fresh.count, fresh[index].isFull else {
                    page.spinner.stopAnimating(); page.unavailable.isHidden = false; return
                }
                self.configure(page, user: user, active: true)
                page.spinner.stopAnimating()
                self.loading = nil
                self.display()
                return
            }
            await self.play(story, on: page)
        }
        Task { await kit.store.ensureFull(user, around: index + 1) }
        kit.prefetch(Array(list.dropFirst(index + 1).prefix(3)))
        lookAhead()
    }

    /// The next two people: their stories when none are known yet, and the file of the one the viewer will open them at.
    /// Nothing here counts as seen.
    private func lookAhead() {
        guard kit.mayPrefetch else { return }
        let next = peers.dropFirst(pageIndex + 1).prefix(2).filter { fixed[$0] == nil && !ahead.contains($0) }
        guard !next.isEmpty else { return }
        ahead.formUnion(next)
        Task { [weak self] in for user in next { await self?.lookAhead(to: user) } }
    }
    private func lookAhead(to user: String) async {
        if stories(user).isEmpty {
            guard !(await kit.store.open(user)).isEmpty else { return }
            // Reached meanwhile: `display` has its own place in the list.
            if pageIndex < peers.count, peers[pageIndex] != user, let item = peers.firstIndex(of: user) {
                positions[user] = kit.store.startIndex(of: user)
                if let cell = collection.cellForItem(at: IndexPath(item: item, section: 0)) as? StoryPageCell { configure(cell.page, user: user, active: false) }
            }
        }
        let index = min(positions[user] ?? 0, max(0, stories(user).count - 1))
        await kit.store.ensureFull(user, around: index)
        let list = stories(user)
        if index < list.count { kit.prefetch([list[index]]) }
    }

    private func play(_ story: Story, on page: StoryPageView) async {
        guard let media = story.media else { return }
        // On the phone already: it comes at once, and no spinner flashes before it.
        let here = await kit.has(media)
        guard !Task.isCancelled else { return }
        if !here { page.spinner.startAnimating() }
        if media.isVideo {
            // The cover and the video are asked for together; the cover stands until the video has a frame.
            cover = Task { [weak self, weak page] in
                guard let poster = await self?.kit.file(media, poster: true, want: .opened), !Task.isCancelled, let page, page.imageView.image == nil else { return }
                page.imageView.image = UIImage(contentsOfFile: poster.path)
            }
            guard let file = await kit.file(media, want: .opened), !Task.isCancelled else { page.spinner.stopAnimating(); if !Task.isCancelled { showUnavailable(page) }; return }
            let player = AVPlayer(url: file)
            player.isMuted = muted
            page.playerView.playerLayer.player = player
            self.player = player
            playerEnd = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.next() }
            }
            duration = media.duration
            page.spinner.stopAnimating()
            // The cover stays until the video has a frame to show: taken away at once, it left a black screen for a moment.
            covered = page.playerView.playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self, weak page, weak player] layer, _ in
                guard layer.isReadyForDisplay else { return }
                DispatchQueue.main.async {
                    if let page, let player, page.playerView.playerLayer.player === player { self?.cover?.cancel(); page.imageView.image = nil }
                }
            }
            start(story)
        } else {
            guard let file = await kit.file(media, want: .opened), !Task.isCancelled, let image = UIImage(contentsOfFile: file.path) else {
                page.spinner.stopAnimating(); if !Task.isCancelled { showUnavailable(page) }; return
            }
            page.imageView.image = image
            page.playerView.playerLayer.player = nil
            duration = media.duration
            page.spinner.stopAnimating()
            start(story)
        }
    }

    private func showUnavailable(_ page: StoryPageView) {
        page.unavailable.text = Strings.Story.loadFailed
        page.unavailable.isHidden = false
    }

    private func start(_ story: Story) {
        shownStory = story.id
        kit.store.seen(story)
        playing = true
        lastTick = CACurrentMediaTime()
        link?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        if pauses.isEmpty { player?.play() } else { player?.pause() }
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        defer { lastTick = now }
        if pauses.contains("reactions"), presentedViewController == nil { resume("reactions") }
        guard pauses.isEmpty, playing else { return }
        if let player, let item = player.currentItem {
            let total = item.duration.seconds.isFinite && item.duration.seconds > 0 ? item.duration.seconds : duration
            currentPage?.progress.set(fraction: CGFloat(player.currentTime().seconds / total))
        } else {
            elapsed += now - lastTick
            currentPage?.progress.set(fraction: CGFloat(elapsed / duration))
            if elapsed >= duration { next() }
        }
    }

    private func stopPlayback() {
        loading?.cancel(); loading = nil
        cover?.cancel(); cover = nil
        link?.invalidate(); link = nil
        playing = false
        player?.pause()
        if let playerEnd { NotificationCenter.default.removeObserver(playerEnd) }
        playerEnd = nil
        covered = nil
        player = nil
    }

    private func pause(_ reason: String) {
        pauses.insert(reason)
        player?.pause()
    }

    private func resume(_ reason: String) {
        pauses.remove(reason)
        if pauses.isEmpty, playing { lastTick = CACurrentMediaTime(); player?.play() }
    }

    private func next() {
        let user = peers[pageIndex]
        let index = positions[user] ?? 0
        if index + 1 < stories(user).count {
            positions[user] = index + 1
            display()
        } else if pageIndex + 1 < peers.count {
            go(to: pageIndex + 1)
        } else {
            leave()
        }
    }

    /// Closes the viewer once, then runs `then`: a second tap while it goes does not close the screen under it too.
    private func leave(then: (() -> Void)? = nil) {
        guard !isBeingDismissed else { return }
        // Under a sheet of its own a plain `dismiss` would close only the sheet.
        if isCovered { presentingViewController?.dismiss(animated: true, completion: then); return }
        whenFree { [weak self] in
            guard let self, !self.isBeingDismissed else { return }
            self.dismiss(animated: true, completion: then)
        }
    }

    private func previous() {
        let user = peers[pageIndex]
        let index = positions[user] ?? 0
        if index > 0 {
            positions[user] = index - 1
            display()
        } else if pageIndex > 0 {
            go(to: pageIndex - 1)
        } else {
            display()
        }
    }

    /// Turns to another person. Driven frame by frame rather than by an animated `setContentOffset`: a touch stops that
    /// animation halfway without telling anyone, which left the cube half turned.
    private func go(to page: Int) {
        stopPlayback()
        pageIndex = page
        turnFrom = collection.contentOffset.x
        turnStart = CACurrentMediaTime()
        turn?.invalidate()
        let link = CADisplayLink(target: self, selector: #selector(turnStep))
        link.add(to: .main, forMode: .common)
        turn = link
    }

    @objc private func turnStep() {
        // The person took the page in hand: paging settles it.
        if collection.isDragging { turn?.invalidate(); turn = nil; return }
        let t = min(1, (CACurrentMediaTime() - turnStart) / 0.35)
        let eased = 1 - pow(1 - t, 3)
        let target = CGFloat(pageIndex) * view.bounds.width
        collection.contentOffset.x = turnFrom + (target - turnFrom) * eased
        if t >= 1 { turn?.invalidate(); turn = nil; settle() }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { pause("drag") }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { settle() } }
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { settle() }
    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { settle() }

    /// A gesture made while the pages are between two people completes the turn instead of acting. True when it did.
    private func finishTurn() -> Bool {
        if turn != nil { return true }
        return alignPages()
    }

    /// Pages left between two people go to theirs. True when there was something to finish.
    private func alignPages() -> Bool {
        let target = CGFloat(pageIndex) * view.bounds.width
        guard abs(collection.contentOffset.x - target) > 0.5, !collection.isDragging, !collection.isDecelerating else { return false }
        go(to: pageIndex)
        return true
    }

    private func settle() {
        let page = Int(round(collection.contentOffset.x / max(1, view.bounds.width)))
        let aligned = CGFloat(max(0, min(peers.count - 1, page))) * view.bounds.width
        if abs(collection.contentOffset.x - aligned) > 0.5 { collection.contentOffset.x = aligned }
        pauses.remove("drag")
        // The reply begun to the person before closes with their page, instead of holding the next one paused.
        if page != pageIndex { view.endEditing(true) }
        if page != pageIndex || !playing { pageIndex = max(0, min(peers.count - 1, page)); display() }
        else { resume("drag") }
    }

    // MARK: - Gestures

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view, current !== self.view {
            if current is UIControl || current is StoryAreaView || current is StoryCaptionOverlay || current === currentPage?.caption { return false }
            view = current.superview
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: view)
        return abs(velocity.y) > abs(velocity.x)
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard !isBeingDismissed else { return }
        if turn != nil {
            // A quick tap during the turn is not lost: the turn ends at once, and the tap acts on the person it led to.
            turn?.invalidate(); turn = nil
            collection.contentOffset.x = CGFloat(pageIndex) * view.bounds.width
            collection.layoutIfNeeded()
            settle()
        } else if alignPages() { return }
        // A touch that stopped the pages in place ends their drag without a word from the scroll view.
        if !collection.isDragging, !collection.isDecelerating { pauses.remove("drag") }
        if currentPage?.footer.field.isFirstResponder == true { view.endEditing(true); return }
        let x = gesture.location(in: view).x
        if x < view.bounds.width * 0.3 { previous() } else { next() }
    }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            pause("hold")
            UIView.animate(withDuration: 0.2) { self.chrome(alpha: 0) }
        case .ended, .cancelled, .failed:
            resume("hold")
            UIView.animate(withDuration: 0.2) { self.chrome(alpha: 1) }
            _ = finishTurn()
        default: break
        }
    }

    private func chrome(alpha: CGFloat) {
        guard let page = currentPage else { return }
        for v in [page.progress, page.avatar, page.name, page.time, page.audience, page.close, page.more, page.mute, page.caption, page.footer] as [UIView] { v.alpha = alpha }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let translation = gesture.translation(in: view).y
        switch gesture.state {
        case .began: pause("pan")
        case .changed:
            // Back above the start, the pages come back too instead of staying where the finger last was below it.
            let down = max(0, translation)
            collection.transform = Self.swipeTransform(down)
            view.backgroundColor = UIColor.black.withAlphaComponent(max(0.3, 1 - down / 600))
        case .ended, .cancelled:
            let velocity = gesture.velocity(in: view).y
            if translation > 0, translation > 120 || velocity > 900 {
                closeBySwipe(from: translation, velocity: velocity)
            } else {
                UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
                    self.collection.transform = .identity
                    self.view.backgroundColor = .black
                }
                resume("pan")
                if finishTurn() { return }
                if translation < -60 || velocity < -800 { swipedUp() }
            }
        default: break
        }
    }

    private static func swipeTransform(_ down: CGFloat) -> CGAffineTransform {
        let scale = max(0.85, 1 - down / 2000)
        return CGAffineTransform(translationX: 0, y: down).scaledBy(x: scale, y: scale)
    }

    /// A swipe down carries the pages on from under the finger, at its speed, and they fade with the dark behind them.
    /// The system closing slid the whole screen down from its top edge, the half-dark background with it.
    private func closeBySwipe(from translation: CGFloat, velocity: CGFloat) {
        let target = translation + view.bounds.height * 0.3
        let speed = max(0, velocity) / max(1, target - translation)
        // The closing itself carries them (StoryZoom): begun only after the flight, it kept the screen under it from
        // knowing that the viewer was going, and a tap there was lost.
        thrown = (target, speed)
        leave()
    }

    private func swipedUp() {
        guard let story = currentStory() else { return }
        if story.user_id == kit.store.selfID { showViewers() } else if story.canReply { currentPage?.footer.field.becomeFirstResponder() }
    }

    @objc private func closeTapped() { leave() }

    /// VoiceOver's two-finger scrub closes the viewer, as the «Закрыть» button does.
    override func accessibilityPerformEscape() -> Bool { leave(); return true }

    @objc private func muteTapped() { setSound(muted) }

    /// Sound on also overrides the silent switch; during a call the call keeps the audio.
    private func setSound(_ on: Bool) {
        muted = !on
        player?.isMuted = muted
        let audio = AVAudioSession.sharedInstance()
        if on { loud = true }
        if on, !AppAudio.inCall, audio.category != .playback { try? audio.setCategory(.playback, mode: .default) }
        currentPage?.mute.configuration?.image = PairxGlass.symbol(muted ? "speaker.slash.fill" : "speaker.wave.2.fill", pointSize: 14)
    }

    /// The volume buttons turn the sound on: the session must be active to hear them.
    private func observeVolume() {
        guard volumeObservation == nil else { return }
        let audio = AVAudioSession.sharedInstance()
        if !AppAudio.inCall {
            // Quiet with the silent switch until the sound is turned on; the app's own setting comes back on close.
            if audioBefore == nil { audioBefore = (audio.category, audio.mode, audio.categoryOptions) }
            try? audio.setCategory(loud ? .playback : .ambient, mode: .default)
            try? audio.setActive(true)
        }
        volumeObservation = audio.observe(\.outputVolume, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.muted || !self.loud else { return }
                self.setSound(true)
            }
        }
    }

    /// The app's audio as it was before the viewer, unless a call took it meanwhile.
    private func restoreAudio() {
        volumeObservation?.invalidate()
        volumeObservation = nil
        guard let before = audioBefore, !AppAudio.inCall else { return }
        audioBefore = nil
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(before.category, mode: before.mode, options: before.options)
        try? audio.setActive(false, options: .notifyOthersOnDeactivation)
    }

    @objc private func resignedActive() { pause("app") }
    @objc private func becameActive() { resume("app") }

    @objc private func keyboard(_ note: Notification) {
        guard let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue, let page = currentPage else { return }
        // The keyboard's frame is the screen's: the overlap is measured in this view, wherever it stands.
        let overlap = max(0, view.bounds.maxY - view.convert(frame, from: nil).minY)
        keyboardHeight = overlap
        // The field 8 pt over the keyboard, as it stands 8 pt over the home indicator.
        page.keyboardLift = overlap > 0 ? max(0, overlap - page.screenInsets.bottom - 8) : 0
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
        let curve = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 7
        UIView.animate(withDuration: duration, delay: 0, options: UIView.AnimationOptions(rawValue: curve << 16)) { page.layoutIfNeeded() }
    }

    // MARK: - Footer and menus

    private func currentStory() -> Story? {
        guard pageIndex < peers.count else { return nil }
        let list = stories(peers[pageIndex])
        let index = positions[peers[pageIndex]] ?? 0
        return index < list.count ? list[index] : nil
    }

    private func wireFooter(_ page: StoryPageView, story: Story) {
        let footer = page.footer
        footer.onFocus = { [weak self, weak page] focused in
            if focused { self?.pause("reply") } else { self?.resume("reply") }
            // The caption goes while the quick reactions stand over its place.
            UIView.animate(withDuration: 0.2) { page?.dim.alpha = focused ? 1 : 0; page?.caption.alpha = focused ? 0 : 1 }
        }
        footer.onSend = { [weak self] text in self?.reply(text, to: story) }
        footer.onSticker = { [weak self] in self?.replySticker(story) }
        footer.onAttach = { [weak self] text in self?.replyPhoto(story, text: text) }
        footer.onQuick = { [weak self] emoji in
            self?.view.endEditing(true)
            self?.react(story, emoji)
        }
        // An action with the same identifier replaces the previous one, so a reused page never acts on an earlier story.
        func action(_ id: String, _ handler: @escaping () -> Void) -> UIAction {
            UIAction(identifier: UIAction.Identifier("pairx.story.\(id)")) { _ in handler() }
        }
        footer.heart.addAction(action("heart") { [weak self] in
            guard let self else { return }
            let fresh = self.kit.store.story(story.user_id, story.id) ?? story
            self.react(fresh, fresh.reaction == nil ? "❤️" : nil)
        }, for: .touchUpInside)
        footer.heart.gestureRecognizers?.forEach { footer.heart.removeGestureRecognizer($0) }
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(heartHeld(_:)))
        footer.heart.addGestureRecognizer(hold)
        footer.share.addAction(action("share") { [weak self] in self?.share(story) }, for: .touchUpInside)
        footer.ownShare.addAction(action("share") { [weak self] in self?.share(story) }, for: .touchUpInside)
        footer.viewers.addAction(action("viewers") { [weak self] in self?.showViewers() }, for: .touchUpInside)
    }

    @objc private func heartHeld(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let story = currentStory() else { return }
        let sheet = EmojiReactionPicker.sheet(mine: Set([story.reaction].compactMap { $0 }), dark: true) { [weak self] emoji in
            self?.react(story, emoji)
        }
        if let host = sheet as? UIHostingController<AnyView> { host.rootView = AnyView(host.rootView.storySheetBackground()) }
        whenFree { [weak self] in
            // The picker closes itself, and its «Отмена» told no one: `tick` sees it gone.
            self?.pause("reactions")
            self?.present(sheet, animated: true)
        }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { sheetGone(presentationController.presentedViewController) }

    /// The story goes on, unless another sheet has come meanwhile.
    private func sheetGone(_ sheet: UIViewController) {
        if presentedViewController == nil || presentedViewController === sheet { resume("sheet") }
    }

    private func react(_ story: Story, _ reaction: String?) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if let reaction { burst(reaction) }
        Task {
            if let error = await kit.store.react(story, reaction) { show(error) }
            if let page = currentPage, let fresh = kit.store.story(story.user_id, story.id), currentStory()?.id == fresh.id { configureFooter(page, fresh) }
        }
    }

    /// The reaction flies up from the button.
    private func burst(_ emoji: String) {
        guard let page = currentPage else { return }
        let label = UILabel()
        label.text = emoji
        label.font = .systemFont(ofSize: 64)
        label.sizeToFit()
        label.center = page.convert(page.footer.heart.center, from: page.footer)
        page.addSubview(label)
        UIView.animate(withDuration: 0.9, delay: 0, options: .curveEaseOut) {
            label.center.y -= 260
            label.transform = CGAffineTransform(scaleX: 1.6, y: 1.6)
            label.alpha = 0
        } completion: { _ in label.removeFromSuperview() }
    }

    private func reply(_ text: String, to story: Story, photo: Data? = nil) {
        guard let session else { return }
        Task {
            if let error = await session.store.sendStoryReply(author: story.user_id, authorName: kit.store.name(of: story.user_id), story: story.id,
                                                              text: text, photo: photo) {
                show(error)
            } else {
                show(Strings.Story.replySent)
            }
        }
    }

    /// A sticker answers as its emoji, which the chat shows large.
    private func replySticker(_ story: Story) {
        view.endEditing(true)
        let host = UIHostingController(rootView: StoryReplyStickers { [weak self] emoji in
            // The second of two quick taps is not a second answer.
            guard let sheet = self?.presentedViewController, self?.takeDownSheet(then: { self?.sheetGone(sheet) }) == true else { return }
            if let emoji { self?.reply(emoji, to: story) }
        }.storySheetBackground().environment(\.colorScheme, .dark))
        host.overrideUserInterfaceStyle = .dark
        host.sheetPresentationController?.detents = [.medium(), .large()]
        host.sheetPresentationController?.prefersGrabberVisible = true
        host.presentationController?.delegate = self
        presentPaused(host)
    }

    /// The story waits only when the sheet really comes: paused for one that did not, it stood still for good.
    private func presentPaused(_ sheet: UIViewController, reason: String = "sheet") {
        whenFree { [weak self] in
            guard let self, !self.isBeingDismissed else { return }
            self.pause(reason)
            self.present(sheet, animated: true)
        }
    }

    /// A photo from the gallery answers, with the words typed so far as its caption.
    private func replyPhoto(_ story: Story, text: String) {
        view.endEditing(true)
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        picker.presentationController?.delegate = self
        photoReply = (story, text)
        presentPaused(picker)
    }

    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        Task { @MainActor in
            guard !picker.isBeingDismissed else { return }
            picker.dismiss(animated: true) { [weak self] in self?.sheetGone(picker) }
            guard let target = self.photoReply, let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
                self.photoReply = nil
                return
            }
            self.photoReply = nil
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                let jpeg = (object as? UIImage).flatMap { PhotoPreparer.jpeg($0.normalized()) }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    guard let jpeg else { self.show(Strings.Story.photoPrepareFailed); return }
                    self.currentPage?.footer.field.text = ""
                    self.reply(target.text, to: target.story, photo: jpeg)
                }
            }
        }
    }

    func show(_ text: String) {
        toastGeneration += 1
        let generation = toastGeneration
        toast.layer.removeAllAnimations()
        toast.text = text
        view.setNeedsLayout()
        UIView.animate(withDuration: 0.2) { self.toast.alpha = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self, self.toastGeneration == generation else { return }
            UIView.animate(withDuration: 0.3) { self.toast.alpha = 0 }
        }
    }

    private func menu(for story: Story) -> UIMenu {
        let own = story.user_id == kit.store.selfID
        if own {
            return UIMenu(children: [
                UIAction(title: Strings.Common.change, image: UIImage(systemName: "pencil")) { [weak self] _ in self?.edit(story) },
                UIAction(title: Strings.Story.toHighlights, image: UIImage(systemName: "heart.circle")) { [weak self] _ in self?.addToHighlight(story) },
                UIAction(title: Strings.Chat.saveToPhotos, image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in self?.save(story) },
                // An ended story from the archive or «Актуальное» goes out again as a new one, as in Instagram.
                story.expires_at <= Date().timeIntervalSince1970 || story.active == false
                    ? UIAction(title: Strings.Story.republish, image: UIImage(systemName: "arrow.clockwise.circle")) { [weak self] _ in self?.republish(story) } : nil,
                UIAction(title: Strings.Common.delete, image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.confirmDelete(story) },
            ].compactMap { $0 })
        }
        let peer = kit.store.hiddenPeers.contains { $0.user_id == story.user_id }
        return UIMenu(children: [
            // It opens the personal chat (where the profile is one tap away), so it says so, as the viewers list does.
            UIAction(title: Strings.Profile.message, image: UIImage(systemName: "bubble.left")) { [weak self] _ in
                self?.leave { self?.onProfile?(story.user_id) }
            },
            // The person is named in the header above: «Скрыть истории Анна» read as a broken sentence.
            UIAction(title: peer ? Strings.Story.showStories : Strings.Story.hide, image: UIImage(systemName: peer ? "eye" : "eye.slash")) { [weak self] _ in
                guard let self else { return }
                Task { if let error = await self.kit.store.setHidden(story.user_id, !peer) { self.show(error) } else { self.show(peer ? Strings.Story.backInFeed : Strings.Story.storiesHidden) } }
            },
            // A switch: on until turned off again.
            kit.store.notifies(story.user_id)
                ? UIAction(title: Strings.Story.muteNew, image: UIImage(systemName: "bell.slash")) { [weak self] _ in self?.setNotify(story.user_id, false) }
                : UIAction(title: Strings.Story.notifyNew, image: UIImage(systemName: "bell")) { [weak self] _ in self?.setNotify(story.user_id, true) },
            UIMenu(title: Strings.Chat.report, image: UIImage(systemName: "exclamationmark.bubble"), children: [
                ("spam", Strings.Chat.reportSpam), ("abuse", Strings.Chat.reportAbuse), ("nudity", Strings.Story.reportNudity), ("violence", Strings.Story.reportViolence),
                ("illegal", Strings.Chat.reportIllegal), ("other", Strings.Chat.reportOther),
            ].map { reason, title in
                UIAction(title: title) { [weak self] _ in
                    guard let self else { return }
                    Task {
                        do { try await self.kit.store.service.report(story.user_id, story: story.id, reason: reason, comment: ""); self.show(Strings.Report.sentTitle) }
                        catch { self.show((error as? ChatError)?.message ?? Strings.Story.reportFailed) }
                    }
                }
            }),
        ])
    }

    private func setNotify(_ user: String, _ on: Bool) {
        Task {
            if let error = await kit.store.setNotify(user, on) { show(error) }
            else { show(on ? Strings.Story.notifyOn : Strings.Story.notifyOff) }
            if let story = currentStory(), story.user_id == user { currentPage?.more.menu = menu(for: story) }
        }
    }

    /// «Опубликовать снова»: the same picture or video as a new story, through the usual publication sheet.
    private func republish(_ story: Story) {
        guard let media = story.media, let session else { return }
        pause("sheet")
        Task {
            guard let file = await kit.file(media, want: .opened) else { resume("sheet"); show(Strings.Story.loadFailedDot); return }
            var draft = StoryDraft()
            draft.caption = story.caption ?? ""
            draft.entities = story.entities ?? []
            draft.areas = story.areas ?? []
            draft.audience = StoryAudience(rawValue: UserDefaults.standard.string(forKey: "pairx.stories.audience") ?? "") ?? .friends
            draft.period = StoryPeriod(rawValue: UserDefaults.standard.integer(forKey: "pairx.stories.period")) ?? .day
            draft.allowSharing = story.sharable
            let sheet = UIHostingController(rootView: StoryPublishSheet(kit: kit, session: session, draft: draft) { [weak self] result in
                // Tapped twice, it goes out once.
                guard let self, let shown = self.presentedViewController, self.takeDownSheet(then: { self.sheetGone(shown) }) else { return }
                guard let result else { return }
                do {
                    try self.kit.queue.enqueue(file: file, kind: media.isVideo ? "video" : "photo", draft: result, preview: media.thumbData)
                    self.show(Strings.Story.republishing)
                } catch {
                    self.show(Strings.Story.republishFailed)
                }
            }.environment(\.colorScheme, .dark).pairxTint())
            sheet.overrideUserInterfaceStyle = .dark
            sheet.sheetPresentationController?.detents = [.large()]
            sheet.presentationController?.delegate = self
            // An alert opened while the file loaded: the sheet does not come, and does not leave the story paused.
            if presentedViewController is UIAlertController { resume("sheet"); return }
            presentPaused(sheet)
        }
    }

    private func confirmDelete(_ story: Story) {
        let alert = UIAlertController(title: Strings.Story.deleteQuestion, message: Strings.Story.deleteNote, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: Strings.Common.delete, style: .destructive) { [weak self] _ in
            guard let self else { return }
            Task {
                if let error = await self.kit.store.delete([story.id]) { self.show(error); self.resume("alert"); return }
                self.resume("alert")
                let page = self.peers[self.pageIndex]
                self.fixed[page]?.removeAll { $0.id == story.id }
                if self.stories(page).isEmpty { self.leave() } else {
                    self.positions[page] = min(self.positions[page] ?? 0, self.stories(page).count - 1)
                    self.display()
                }
            }
        })
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel) { [weak self] _ in self?.resume("alert") })
        // The story screens are dark whatever the theme, and so are their alerts: a presented alert takes the window's
        // theme, and in the light one it stood out over the story.
        alert.overrideUserInterfaceStyle = .dark
        presentPaused(alert, reason: "alert")
    }

    private func save(_ story: Story) {
        guard let media = story.media else { return }
        Task {
            guard let file = await kit.file(media, want: .opened) else { show(Strings.Common.saveFailed); return }
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else { show(Strings.Story.photosDenied); return }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    if media.isVideo { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: file) }
                    else { PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: file) }
                }
                show(Strings.Story.savedToPhotos)
            } catch { show(Strings.Common.saveFailed) }
        }
    }

    private func sheet<Content: View>(_ content: Content, detents: [UISheetPresentationController.Detent] = [.medium(), .large()]) {
        let host = UIHostingController(rootView: content.storySheetBackground().environment(\.colorScheme, .dark).pairxTint())
        host.overrideUserInterfaceStyle = .dark
        host.sheetPresentationController?.detents = detents
        host.sheetPresentationController?.prefersGrabberVisible = true
        host.presentationController?.delegate = self
        presentPaused(host)
    }

    private func closeSheet() {
        if takeDownSheet() { resume("sheet") }
    }

    private func showViewers() {
        guard let story = currentStory(), story.user_id == kit.store.selfID else { return }
        sheet(StoryViewersSheet(kit: kit, session: session, story: story, open: { [weak self] user in
            self?.takeDownSheet { self?.leave { self?.onProfile?(user) } }
        }))
    }

    private func share(_ story: Story) {
        guard let session else { return }
        sheet(StoryShareSheet(session: session, kit: kit, story: story, done: { [weak self] message in
            self?.closeSheet()
            if let message { self?.show(message) }
        }))
    }

    private func addToHighlight(_ story: Story) {
        // A row of circles needs a low sheet, not half the screen.
        sheet(HighlightPickerSheet(kit: kit, story: story, done: { [weak self] message in
            self?.closeSheet()
            if let message { self?.show(message) }
        }), detents: [.custom { _ in 250 }, .large()])
    }

    private func edit(_ story: Story) {
        sheet(StoryEditSheet(kit: kit, session: session, story: story, saved: { [weak self] fresh in self?.replaced(fresh) }, done: { [weak self] message in
            self?.closeSheet()
            if let message { self?.show(message) }
        }), detents: [.large()])
    }

    /// A story changed under the viewer (its caption, areas, audience): the page shows it now, in a list of the
    /// archive or «Актуальное» too. Before, the new caption appeared only once the story was opened again.
    private func replaced(_ fresh: Story) {
        guard pageIndex < peers.count else { return }
        let user = peers[pageIndex]
        if let index = fixed[user]?.firstIndex(where: { $0.id == fresh.id }) { fixed[user]?[index] = fresh }
        guard let page = currentPage, currentStory()?.id == fresh.id else { return }
        let fraction = page.progress.fraction
        configure(page, user: user, active: true)
        page.progress.set(fraction: fraction)
    }

    // MARK: - Caption

    @objc private func captionTapped() {
        guard let page = currentPage, let story = currentStory(), !(story.caption ?? "").isEmpty else { return }
        pause("caption")
        let overlay = StoryCaptionOverlay(story: story) { [weak self] target in
            guard let self else { return }
            self.resume("caption")
            switch target {
            case .person(let user): self.leave { self.onProfile?(user) }
            case .link(let url): self.confirmOpen(url)
            case .none: break
            }
        }
        captionOverlay = overlay
        overlay.frame = page.bounds
        page.addSubview(overlay)
        overlay.present()
    }

    private func confirmOpen(_ link: String) {
        guard let url = URL(string: link.contains("://") ? link : "https://" + link) else { return }
        let alert = UIAlertController(title: Strings.Chat.concealedLinkTitle, message: link, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.open, style: .default) { [weak self] _ in
            guard let self else { return }
            self.resume("alert")
            if AppLinks.shows(url) || (BrowserAddress.isWebURL(url) && BrowserRuntime.shared.shouldOpenInApp) {
                self.leave { AppLinks.follow(url) }
            } else {
                UIApplication.shared.open(url)
            }
        })
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel) { [weak self] _ in self?.resume("alert") })
        alert.overrideUserInterfaceStyle = .dark
        presentPaused(alert, reason: "alert")
    }

    // MARK: - Areas

    private func layoutAreas(_ page: StoryPageView, story: Story) {
        page.areas.subviews.forEach { $0.removeFromSuperview() }
        for area in story.areas ?? [] {
            let view = StoryAreaView(area: area)
            view.addAction(UIAction { [weak self] _ in self?.tapped(area: area, story: story) }, for: .touchUpInside)
            page.areas.addSubview(view)
        }
        page.areas.setNeedsLayout()
        page.areas.layoutIfNeeded()
        for case let view as StoryAreaView in page.areas.subviews { view.place(in: page.areas.bounds) }
    }

    private func tapped(area: StoryArea, story: Story) {
        switch area.type {
        case "mention":
            guard let user = area.user_id else { return }
            leave { [weak self] in self?.onProfile?(user) }
        case "link":
            guard let link = area.url else { return }
            confirmOpen(link)
        case "place":
            let title = area.title ?? Strings.Story.place
            if let room = area.room_id, let onPlace {
                leave { onPlace(room, title) }
            } else {
                show(title)
            }
        case "reaction":
            if let emoji = area.emoji, story.user_id != kit.store.selfID { react(story, emoji) }
        default: break
        }
    }

    private func storeChanged() {
        guard isViewLoaded, let page = currentPage, pageIndex < peers.count else { return }
        let user = peers[pageIndex]
        let list = stories(user)
        if list.isEmpty, !kit.store.loaded { return }
        // A story deleted under the viewer: move on.
        if let shown = shownStory, !list.contains(where: { $0.id == shown }), !list.isEmpty, playing {
            positions[user] = min(positions[user] ?? 0, list.count - 1)
            display()
            return
        }
        if let story = currentStory() {
            configureFooter(page, story)
            page.progress.configure(count: list.count, index: positions[user] ?? 0)
        }
    }
}

/// The viewer grows out of the screen under it and shrinks back into it, instead of a sheet sliding
/// up from the bottom with its black top edge. A swipe down hands its own offset and scale over to the closing.
extension StoryViewerController: UIViewControllerTransitioningDelegate {
    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        StoryZoom(arriving: true)
    }
    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        StoryZoom(arriving: false)
    }

    private final class StoryZoom: NSObject, UIViewControllerAnimatedTransitioning {
        private static let small: CGFloat = 0.88
        let arriving: Bool
        init(arriving: Bool) { self.arriving = arriving }

        func transitionDuration(using context: UIViewControllerContextTransitioning?) -> TimeInterval { arriving ? 0.42 : 0.32 }

        func animateTransition(using context: UIViewControllerContextTransitioning) {
            let key: UITransitionContextViewControllerKey = arriving ? .to : .from
            guard let viewer = context.viewController(forKey: key) as? StoryViewerController else { context.completeTransition(true); return }
            let view = viewer.view!, pages = viewer.collection
            if arriving {
                view.frame = context.finalFrame(for: viewer)
                context.containerView.addSubview(view)
                view.layoutIfNeeded()
                view.backgroundColor = .clear
                pages.alpha = 0
                pages.transform = CGAffineTransform(scaleX: Self.small, y: Self.small).translatedBy(x: 0, y: 24)
            }
            if !arriving, let thrown = viewer.thrown {
                // The chat under a swiped away viewer is free while the pages fly off.
                context.containerView.isUserInteractionEnabled = false
                UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 1, initialSpringVelocity: thrown.speed) {
                    pages.transform = StoryViewerController.swipeTransform(thrown.to)
                    pages.alpha = 0
                    view.backgroundColor = .clear
                } completion: { _ in
                    view.removeFromSuperview()
                    context.completeTransition(true)
                }
                return
            }
            let duration = transitionDuration(using: context)
            let animations = {
                if self.arriving {
                    view.backgroundColor = .black
                    pages.alpha = 1
                    pages.transform = .identity
                } else {
                    view.backgroundColor = .clear
                    pages.alpha = 0
                    // From wherever a swipe down left the pages: further down and smaller.
                    let current = pages.transform
                    pages.transform = current.ty > 0 ? current.translatedBy(x: 0, y: 60).scaledBy(x: 0.9, y: 0.9)
                        : CGAffineTransform(scaleX: Self.small, y: Self.small).translatedBy(x: 0, y: 24)
                }
            }
            let animator = UIViewPropertyAnimator(duration: duration, dampingRatio: arriving ? 0.86 : 1, animations: animations)
            animator.addCompletion { _ in
                let completed = !context.transitionWasCancelled
                if !self.arriving && completed { view.removeFromSuperview() }
                context.completeTransition(completed)
            }
            animator.startAnimation()
        }
    }
}

/// The people's pages. A scroll view scrolls by itself to show a text field that becomes first responder; here that
/// is the reply field of the page already on screen, and the scroll left the cube half turned.
private final class StoryPagesView: UICollectionView {
    override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {}
}

/// The cube turn between people, as Instagram's: each page turns about its edge by how far it is from the middle.
/// The layout owns the turn, so the collection never reads the frame of a turned cell.
private final class StoryCubeLayout: UICollectionViewFlowLayout {
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { true }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        super.layoutAttributesForElements(in: rect)?.map(turned)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        super.layoutAttributesForItem(at: indexPath).map(turned)
    }

    private func turned(_ original: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
        guard let view = collectionView, view.bounds.width > 0,
              let attributes = original.copy() as? UICollectionViewLayoutAttributes else { return original }
        let width = view.bounds.width
        let offset = (attributes.frame.minX - view.contentOffset.x) / width
        guard abs(offset) > 0.0005 else { return attributes }
        var transform = CATransform3DIdentity
        transform.m34 = -1 / 1200
        let edge = offset > 0 ? -width / 2 : width / 2
        transform = CATransform3DTranslate(transform, -edge, 0, 0)
        transform = CATransform3DRotate(transform, max(-1, min(1, offset)) * .pi / 2, 0, 1, 0)
        transform = CATransform3DTranslate(transform, edge, 0, 0)
        attributes.transform3D = transform
        return attributes
    }
}

private final class StoryPageCell: UICollectionViewCell {
    static let reuseID = "StoryPageCell"
    let page = StoryPageView()
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(page)
        layer.isDoubleSided = false
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() { super.layoutSubviews(); page.frame = contentView.bounds }
    override func prepareForReuse() {
        super.prepareForReuse()
        page.dim.alpha = 0
        page.playerView.playerLayer.player = nil
        page.imageView.image = nil
    }
}

/// An interactive area: an invisible button over a sticker drawn into the story, positioned in percent of the media
/// (centre, size, rotation).
final class StoryAreaView: UIControl {
    let area: StoryArea
    init(area: StoryArea) {
        self.area = area
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .button
        switch area.type {
        case "mention": accessibilityLabel = Strings.Story.mention
        case "link": accessibilityLabel = Strings.Story.linkNamed(area.url ?? "")
        case "place": accessibilityLabel = Strings.Story.placeNamed(area.title ?? "")
        case "reaction": accessibilityLabel = Strings.Story.reactionNamed(area.emoji ?? "")
        default: break
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func place(in bounds: CGRect) {
        let size = CGSize(width: bounds.width * area.w / 100, height: bounds.height * area.h / 100)
        self.bounds = CGRect(origin: .zero, size: size)
        center = CGPoint(x: bounds.width * area.x / 100, y: bounds.height * area.y / 100)
        transform = CGAffineTransform(rotationAngle: area.rotation * .pi / 180)
    }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
}

/// Caption text with its formatting (bold, italic, links) for the viewer.
enum StoryText {
    static func caption(_ story: Story) -> NSAttributedString {
        let text = story.caption ?? ""
        let result = NSMutableAttributedString(string: text, attributes: [.font: UIFont.systemFont(ofSize: 15), .foregroundColor: UIColor.white])
        let units = (text as NSString).length
        for entity in story.entities ?? [] where entity.offset >= 0 && entity.offset + entity.length <= units {
            let range = NSRange(location: entity.offset, length: entity.length)
            switch entity.type {
            case "bold": result.addAttribute(.font, value: UIFont.systemFont(ofSize: 15, weight: .bold), range: range)
            case "italic": result.addAttribute(.font, value: UIFont.italicSystemFont(ofSize: 15), range: range)
            case "underline": result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            case "strikethrough": result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            case "mention", "url", "text_link":
                result.addAttribute(.font, value: UIFont.systemFont(ofSize: 15, weight: .semibold), range: range)
                result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            default: break
            }
        }
        let shadow = NSShadow(); shadow.shadowColor = UIColor.black.withAlphaComponent(0.5); shadow.shadowBlurRadius = 3; shadow.shadowOffset = .zero
        result.addAttribute(.shadow, value: shadow, range: NSRange(location: 0, length: units))
        return result
    }
}

/// The whole caption over the bottom of the story, as Instagram opens a long one: mentions open the person, links ask first.
final class StoryCaptionOverlay: UIView, UITextViewDelegate, UIGestureRecognizerDelegate {
    enum Target { case person(String), link(String), none }
    private var closing = false
    private let shade = CAGradientLayer()
    private let text = UITextView()
    private let done: (Target) -> Void

    init(story: Story, done: @escaping (Target) -> Void) {
        self.done = done
        super.init(frame: .zero)
        shade.colors = [UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.85).cgColor]
        shade.locations = [0, 0.45]
        layer.addSublayer(shade)
        let value = NSMutableAttributedString(attributedString: StoryText.caption(story))
        value.addAttribute(.font, value: UIFont.systemFont(ofSize: 17), range: NSRange(location: 0, length: value.length))
        let caption = story.caption ?? ""
        for entity in story.entities ?? [] where entity.offset >= 0 && entity.offset + entity.length <= value.length {
            let range = NSRange(location: entity.offset, length: entity.length)
            if entity.type == "mention", let user = entity.user_id, let url = URL(string: "pairx-mention://\(user)") {
                value.addAttribute(.link, value: url, range: range)
            } else if let link = StoryCaption.target(of: entity, in: caption), let url = URL(string: link.contains("://") ? link : "https://" + link) {
                value.addAttribute(.link, value: url, range: range)
            }
        }
        text.attributedText = value
        text.linkTextAttributes = [.foregroundColor: UIColor.white, .underlineStyle: NSUnderlineStyle.single.rawValue]
        text.backgroundColor = .clear
        text.isEditable = false
        text.isScrollEnabled = true
        text.textContainerInset = UIEdgeInsets(top: 8, left: 16, bottom: 24, right: 16)
        text.delegate = self
        addSubview(text)
        let tap = UITapGestureRecognizer(target: self, action: #selector(closeTapped))
        tap.delegate = self
        addGestureRecognizer(tap)
        alpha = 0
    }
    required init?(coder: NSCoder) { fatalError() }

    func present() { UIView.animate(withDuration: 0.2) { self.alpha = 1 } }

    override func layoutSubviews() {
        super.layoutSubviews()
        shade.frame = bounds
        let height = min(bounds.height * 0.6, text.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height)
        text.frame = CGRect(x: 0, y: bounds.height - height - safeAreaInsets.bottom - 60, width: bounds.width, height: height)
    }

    @objc private func closeTapped() { close(.none) }

    /// Links in the text answer their own taps; elsewhere a tap closes.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view?.isDescendant(of: text) ?? false)
    }

    private func close(_ target: Target) {
        guard !closing else { return }
        closing = true
        UIView.animate(withDuration: 0.2, animations: { self.alpha = 0 }) { _ in self.removeFromSuperview(); self.done(target) }
    }

    func textView(_ textView: UITextView, shouldInteractWith url: URL, in characterRange: NSRange, interaction: UITextItemInteraction) -> Bool {
        if url.scheme == "pairx-mention", let user = url.host { close(.person(user)) } else { close(.link(url.absoluteString)) }
        return false
    }
}
