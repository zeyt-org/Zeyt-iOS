import UIKit

/// Where a photo sits in the chat: the viewer flies out of this view and back into it.
struct PhotoViewerSource {
    let view: UIView
    let image: UIImage?
    let radius: CGFloat
    /// The scroll view the photo lies in, where something floats over it (the chat's header and field): the photo comes and
    /// goes under those.
    var under: UIScrollView? = nil
}

/// Full-screen photos modelled on Telegram's gallery: the photo grows out of its bubble, pages sideways through
/// the conversation's photos, zooms with a pinch or a double tap and is thrown away with a vertical drag.
final class PhotoViewerController: UIViewController, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    struct Actions {
        /// The photo's place in the chat while it is on screen.
        var source: (String) -> PhotoViewerSource? = { _ in nil }
        /// Empties the bubble of the photo while it moves over the chat; nil puts it back. At rest the viewer covers the chat, and
        /// the bubble keeps its photo: emptied all that time, it left white under the chat's header, whose edge turned light
        /// for it and was still light when the photo came back.
        var hide: (String?) -> Void = { _ in }
        var showInChat: ((String) -> Void)?
        var reply: ((String) -> Void)?
        var forward: ((String) -> Void)?
        var delete: ((String, _ everyone: Bool) -> Void)?
        /// False in the notes, where the reader is the only one: one «Удалить», no choice of whose copy.
        var deleteForEveryone = true
        /// The oldest loaded photo is on screen; earlier history may hold more.
        var reachedOldest: (() -> Void)?
        var loadFailed: (() -> Void)?
        var closed: (() -> Void)?
    }
    var actions = Actions()

    private enum Phase { case created, opening, shown, closing }
    private var phase = Phase.created
    private var items: [PhotoViewerItem]
    private var gallery: PhotoGallery
    private var pages: [String: PhotoViewerPage] = [:]
    private let backdrop = UIView()
    private let pager = PhotoPagerView()
    private let chrome = PhotoViewerChrome()
    /// The flight of the photo out of its bubble, while it lasts.
    private var opening: (animator: UIViewPropertyAnimator, flight: UIImageView, twin: UIView?)?
    /// The photo was taken before it had opened (takeOverOpening): what waits for that is still to be done.
    private var takenOpening = false
    /// Two fingers closing over a photo at its own size put it away, as in the system's Photos.
    private lazy var dismissPinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
    /// How the photo stood when a finger or a pinch took it, and where on it (from the page's middle).
    private var hold: (transform: CGAffineTransform, backdrop: CGFloat, chrome: CGFloat, at: CGPoint, grip: CGPoint)?
    private lazy var dismissPan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
    private var chromeHidden = false
    private var drag: CGFloat = 0
    /// The finger's speed when it let go (points per second): a close carries on at it, without a stop.
    private var throwVelocity = CGPoint.zero
    private var pagerSize = CGSize.zero
    private var settingOffset = false
    private var askedOlderAt: String?

    init?(items: [PhotoViewerItem], current: String) {
        guard let gallery = PhotoGallery(ids: items.map(\.id), current: current) else { return nil }
        self.items = items; self.gallery = gallery
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalPresentationCapturesStatusBarAppearance = true
        overrideUserInterfaceStyle = .dark
    }
    required init?(coder: NSCoder) { fatalError() }

    override var prefersStatusBarHidden: Bool { chromeHidden }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var prefersHomeIndicatorAutoHidden: Bool { chromeHidden }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .portrait }

    private var currentItem: PhotoViewerItem? { items.first { $0.id == gallery.current } }
    private var currentPage: PhotoViewerPage? { pages[gallery.current] }
    private var pageWidth: CGFloat { view.bounds.width + PhotoViewerGeometry.pageGap * 2 }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.accessibilityViewIsModal = true
        backdrop.backgroundColor = .black
        pager.delegate = self
        pager.isPagingEnabled = true; pager.alwaysBounceHorizontal = true
        pager.showsHorizontalScrollIndicator = false; pager.showsVerticalScrollIndicator = false
        pager.contentInsetAdjustmentBehavior = .never
        for subview in [backdrop, pager, chrome] { view.addSubview(subview) }
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        tap.require(toFail: doubleTap); tap.delegate = self
        dismissPan.delegate = self; dismissPan.maximumNumberOfTouches = 1
        dismissPinch.delegate = self
        for gesture in [doubleTap, tap, dismissPan, dismissPinch] { pager.addGestureRecognizer(gesture) }
        chrome.onBack = { [weak self] in self?.close() }
        chrome.onDelete = { [weak self] in self?.confirmDelete() }
        chrome.moreMenu = { [weak self] in self?.moreMenu() ?? [] }
        chrome.shareMenu = { [weak self] in self?.shareMenu() ?? [] }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        backdrop.frame = view.bounds; chrome.frame = view.bounds
        if pagerSize != view.bounds.size { pagerSize = view.bounds.size; layoutPager() }
        if phase == .created { phase = .opening; open() }
    }

    /// The presenter may go away with the viewer on top of it (a sheet closed from outside).
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard phase != .closing else { return }
        phase = .closing
        actions.hide(nil); actions.closed?()
    }

    override func accessibilityPerformEscape() -> Bool { close(); return true }

    // MARK: Pages

    private func layoutPager() {
        settingOffset = true
        pager.frame = view.bounds.insetBy(dx: -PhotoViewerGeometry.pageGap, dy: 0)
        pager.contentSize = CGSize(width: pageWidth * CGFloat(items.count), height: view.bounds.height)
        pager.contentOffset = CGPoint(x: pageWidth * CGFloat(gallery.index), y: 0)
        settingOffset = false
        loadPages()
    }

    /// Only the photo on screen and its neighbours are kept.
    private func loadPages() {
        let index = gallery.index
        var wanted: [String: Int] = [:]
        for position in max(0, index - 1)...min(items.count - 1, index + 1) { wanted[items[position].id] = position }
        for (id, page) in pages where wanted[id] == nil { page.removeFromSuperview(); pages[id] = nil }
        for (id, position) in wanted {
            let page = pages[id] ?? makePage(items[position])
            page.bounds = CGRect(origin: .zero, size: view.bounds.size)
            page.center = CGPoint(x: pageWidth * CGFloat(position) + PhotoViewerGeometry.pageGap + view.bounds.width / 2, y: view.bounds.height / 2)
            page.isCurrent = id == gallery.current
            if id != gallery.current { page.resetZoom() }
        }
    }

    private func makePage(_ item: PhotoViewerItem) -> PhotoViewerPage {
        let page = PhotoViewerPage(item: item, placeholder: actions.source(item.id)?.image)
        page.onFailure = { [weak self] in self?.actions.loadFailed?() }
        page.onPlay = { [weak self, weak page] in if let page { self?.hideChromeSoon(over: page) } }
        page.controlsBottom = chrome.bottomTop
        pager.addSubview(page); pages[item.id] = page
        return page
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === pager, !settingOffset, phase != .created, pageWidth > 0, !items.isEmpty else { return }
        let index = min(items.count - 1, max(0, Int((pager.contentOffset.x / pageWidth).rounded())))
        guard items[index].id != gallery.current else { return }
        // The video left behind pauses; one paged to plays.
        currentPage?.deactivate()
        gallery.select(items[index].id)
        loadPages(); refreshChrome()
        if phase == .shown { currentPage?.setControlsHidden(chromeHidden); currentPage?.activate() }
        if gallery.index == 0 { askOlder() }
    }

    /// Pulling past the oldest photo asks for earlier history once more.
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if scrollView === pager, gallery.index == 0, pager.contentOffset.x < -30 { askOlder(again: true) }
    }

    private func askOlder(again: Bool = false) {
        guard phase == .shown, let oldest = items.first?.id, again || askedOlderAt != oldest else { return }
        askedOlderAt = oldest
        actions.reachedOldest?()
    }

    /// The conversation changed underneath: earlier photos arrived, a caption was edited or a photo was deleted.
    func update(_ next: [PhotoViewerItem]) {
        guard next != items, phase != .closing else { return }
        guard gallery.update(ids: next.map(\.id)) else { close(flight: false); return }
        items = next
        for item in next {
            guard let page = pages[item.id] else { continue }
            if page.item.url == item.url { page.item = item } else { page.removeFromSuperview(); pages[item.id] = nil }
        }
        guard isViewLoaded, phase != .created else { return }
        layoutPager(); refreshChrome()
    }

    private func refreshChrome() {
        guard let item = currentItem else { return }
        chrome.configure(title: gallery.title, item: item, canDelete: actions.delete != nil)
        // A video's scrubber sits above this item's caption.
        chrome.layoutIfNeeded()
        currentPage?.controlsBottom = chrome.bottomTop
    }

    private var chromeHide: DispatchWorkItem?
    /// A playing video has the screen to itself after a few seconds; a tap brings the controls back.
    private func hideChromeSoon(over page: PhotoViewerPage) {
        chromeHide?.cancel()
        let work = DispatchWorkItem { [weak self, weak page] in
            guard let self, let page, self.phase == .shown, self.currentPage === page, page.isPlaying, !self.chromeHidden else { return }
            // Hidden, they are out of VoiceOver's reach, and it has no way to see that a tap brings them back.
            if UIAccessibility.isVoiceOverRunning { return }
            self.tapped()
        }
        chromeHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    // MARK: Opening and closing

    private func visibleSource(_ id: String) -> PhotoViewerSource? {
        guard let source = actions.source(id), source.view.window != nil, source.view.window === view.window else { return nil }
        let frame = source.view.convert(source.view.bounds, to: view)
        return frame.width > 1 && frame.height > 1 && frame.intersects(view.bounds) ? source : nil
    }

    private func makeFlight(_ image: UIImage?) -> UIImageView {
        let flight = UIImageView(image: image)
        flight.contentMode = .scaleAspectFill; flight.clipsToBounds = true
        view.insertSubview(flight, belowSubview: chrome)
        return flight
    }

    /// The flying photo once more, in the chat itself: under its header and its field, as Messages does. The one over the
    /// chat only fades in and out on the way, so what floats there dims and comes back with the chat, and never at once.
    private func makeTwin(of flight: UIImageView, in source: PhotoViewerSource) -> UIImageView? {
        guard let under = source.under else { return nil }
        let twin = UIImageView(image: flight.image ?? source.image)
        twin.contentMode = .scaleAspectFill; twin.clipsToBounds = true
        twin.isUserInteractionEnabled = false
        twin.frame = under.convert(flight.frame, from: view)
        twin.layer.cornerRadius = flight.layer.cornerRadius
        // Over the messages, but under the scroll view's own edge effect, which blurs it as it does them.
        if let last = under.subviews.last(where: { $0 is UICollectionReusableView }) { under.insertSubview(twin, aboveSubview: last) }
        else { under.addSubview(twin) }
        return twin
    }

    private func open() {
        refreshChrome()
        // A photo of the viewer before is still on its way down: its place is given back before this one's is emptied.
        PhotoFlightView.current?.settle()
        let id = gallery.current
        let source = visibleSource(id)
        // Fading over the chat, the viewer comes and goes over a bubble with its photo in it.
        let still = UIAccessibility.isReduceMotionEnabled
        if !still { actions.hide(id) }
        backdrop.alpha = 0; chrome.alpha = 0
        let shown = { [weak self] in
            guard let self, self.phase == .opening else { return }
            self.phase = .shown
            self.actions.hide(nil)
            self.opened()
        }
        guard !still, let source, let page = pages[id] else {
            // Opened from a list without the bubble on screen, or with Reduce Motion: a plain fade.
            pager.alpha = 0; pager.transform = still ? .identity : CGAffineTransform(scaleX: 0.94, y: 0.94)
            UIView.animate(withDuration: 0.22, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.backdrop.alpha = 1; self.chrome.alpha = 1
                self.pager.alpha = 1; self.pager.transform = .identity
            } completion: { _ in shown() }
            return
        }
        page.layoutIfNeeded()
        let flight = makeFlight(page.imageView.image ?? source.image)
        flight.frame = source.view.convert(source.view.bounds, to: view)
        flight.layer.cornerRadius = source.radius
        let target = page.photoFrame(in: view)
        page.isHidden = true
        let twin = makeTwin(of: flight, in: source), twinTarget = source.under?.convert(target, from: view)
        let animator = UIViewPropertyAnimator(duration: 0.38, dampingRatio: 1) {
            flight.frame = target; flight.layer.cornerRadius = 0
            if let twin, let twinTarget { twin.frame = twinTarget; twin.layer.cornerRadius = 0 }
            self.backdrop.alpha = 1; self.chrome.alpha = 1
        }
        if twin != nil {
            flight.alpha = 0
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) { flight.alpha = 1 }
        }
        opening = (animator, flight, twin)
        animator.addCompletion { [weak self] _ in
            page.isHidden = false; flight.removeFromSuperview(); twin?.removeFromSuperview()
            page.controlsShare = 0
            UIView.animate(withDuration: 0.2, delay: 0, options: .allowUserInteraction) { page.controlsShare = 1 }
            self?.opening = nil
            shown()
        }
        animator.startAnimation()
    }

    private func opened() {
        // A video opened from its bubble plays at once, as in a messenger's gallery.
        currentPage?.activate()
        if gallery.index == 0 { askOlder() }
    }

    /// A finger or a tap on the way back meets the photo still opening: the page takes over where the flight is, at its
    /// size, and goes on from there. Nil when there is no flight to take over; else how much of it was seen, and its twin.
    private func takeOverOpening() -> (alpha: CGFloat, twin: UIView?)? {
        guard phase == .opening, let (animator, flight, twin) = opening, let page = currentPage else { return nil }
        opening = nil
        // The views keep the values they show now; the completion is not called.
        animator.stopAnimation(true)
        let target = page.photoFrame(in: view), now = flight.frame
        let alpha = flight.layer.presentation().map { CGFloat($0.opacity) } ?? flight.alpha
        flight.removeFromSuperview(); page.isHidden = false
        // Taken before it had faded in over the chat: it goes on doing so, and its twin there goes.
        if let twin {
            pager.alpha = alpha
            UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                self.pager.alpha = 1; twin.alpha = 0
            } completion: { _ in twin.removeFromSuperview() }
        }
        if target.width > 0 {
            let scale = now.width / target.width
            page.transform = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: now.midX - target.midX, ty: now.midY - target.midY)
        }
        phase = .shown
        takenOpening = true
        return (alpha, twin)
    }

    /// `flight: false` fades out instead of returning to the bubble, for when the chat itself is about to move.
    func close(animated: Bool = true, flight: Bool = true, then completion: (() -> Void)? = nil) {
        guard phase != .closing else { return }
        let taken = animated ? takeOverOpening() : nil
        currentPage?.deactivate()
        guard animated, phase == .shown || phase == .opening, view.window != nil else { leave(completion); return }
        let fadingIn = phase == .opening
        phase = .closing
        // Closed while it was still fading in: it goes from what is seen of it now.
        if fadingIn {
            for view in [backdrop, pager, chrome] {
                let alpha = view.layer.presentation().map { CGFloat($0.opacity) } ?? view.alpha
                view.layer.removeAllAnimations()
                view.alpha = alpha
            }
        }
        pager.isUserInteractionEnabled = false; chrome.isUserInteractionEnabled = false
        let id = gallery.current, page = pages[id]
        let still = UIAccessibility.isReduceMotionEnabled
        if flight, !still, let page, let source = visibleSource(id) {
            actions.hide(id)
            let flying = makeFlight(page.imageView.image)
            let start = page.photoFrame(in: view)
            flying.frame = start
            page.handOverVideo(to: flying)
            flying.alpha = taken?.alpha ?? pager.layer.presentation().map { CGFloat($0.opacity) } ?? pager.alpha
            page.isHidden = true
            let twin = makeTwin(of: flying, in: source), twinTarget = source.under?.convert(source.view.bounds, from: source.view)
            taken?.twin?.removeFromSuperview()
            let target = source.view.convert(source.view.bounds, to: view)
            // A spring from rest would stop the photo where the finger let go; it starts at the finger's speed instead,
            // as a share of the way left to the bubble.
            func share(_ speed: CGFloat, of way: CGFloat) -> CGFloat { abs(way) > 1 ? min(12, max(-12, speed / way)) : 0 }
            let velocity = CGVector(dx: share(throwVelocity.x, of: target.midX - start.midX), dy: share(throwVelocity.y, of: target.midY - start.midY))
            let timing = UISpringTimingParameters(dampingRatio: 0.95, initialVelocity: velocity)
            let animator = UIViewPropertyAnimator(duration: 0.36, timingParameters: timing)
            // When something is to follow, the viewer stays until the photo is down, as the chat is about to move.
            let aside = completion == nil ? stepAside([backdrop, flying, chrome]) : nil
            aside?.twin = twin
            let dark = backdrop, bars = chrome, radius = source.radius
            animator.addAnimations {
                flying.frame = target; flying.layer.cornerRadius = radius
                if let twin, let twinTarget { twin.frame = twinTarget; twin.layer.cornerRadius = radius }
                dark.alpha = 0; bars.alpha = 0
            }
            if let aside {
                animator.addCompletion { _ in
                    // Settled by a touch meanwhile, it is already gone.
                    guard aside.flying else { return }
                    aside.twin = nil
                    Self.melt(flying, twin: twin, from: aside)
                    aside.settle()
                }
            } else {
                animator.addCompletion { _ in self.land(flying, twin: twin, then: completion) }
            }
            animator.startAnimation()
            // Gone by the time the photo is near the header; the twin under it is what lands.
            if twin != nil {
                UIView.animate(withDuration: 0.17, delay: 0, options: .curveEaseInOut) { flying.alpha = 0 }
            }
            if aside != nil { leave(nil, flying: true) }
            return
        }
        if still { actions.hide(nil) }
        // Nothing to return to: the photo leaves the way it was thrown, or fades.
        // Thrown, it keeps at least the finger's speed: an ease-in would start it from rest.
        let thrown = drag == 0 || still ? 0 : drag + (drag > 0 ? 1 : -1) * view.bounds.height
        let speed = max(abs(throwVelocity.y), 1600)
        let duration = thrown == 0 ? 0.2 : min(0.25, max(0.12, Double(view.bounds.height / speed)))
        let aside = completion == nil ? stepAside([backdrop, pager, chrome]) : nil
        let dark = backdrop, strip = pager, bars = chrome
        UIView.animate(withDuration: duration, delay: 0, options: thrown == 0 ? .curveEaseIn : .curveLinear) {
            dark.alpha = 0; bars.alpha = 0
            if thrown != 0, let page { page.transform.ty = thrown } else { strip.alpha = 0 }
        } completion: { _ in
            if let aside { aside.settle() } else { self.leave(completion) }
        }
        if aside != nil { leave(nil, flying: true) }
    }

    /// The viewer is dismissed at once, and what it showed ends its motion over the window: while the photo flew back, the
    /// screen under it took no touch, and a photo tapped right after was not opened.
    private func stepAside(_ views: [UIView]) -> PhotoFlightView? {
        guard let window = view.window else { return nil }
        let hide = actions.hide
        let aside = PhotoFlightView(frame: view.convert(view.bounds, to: window)) { hide(nil) }
        window.addSubview(aside)
        for view in views { aside.addSubview(view) }
        PhotoFlightView.current = aside
        return aside
    }

    /// The photo is down on its bubble: it melts away there over the real one, so that the bubble's time and whatever
    /// covers a part of it come back softly, while the chat is already free to touch. In the chat it is the twin, already
    /// under the header and the field.
    private func land(_ flight: UIView, twin: UIView?, then completion: (() -> Void)?) {
        Self.melt(flight, twin: twin, from: view)
        leave(completion)
    }
    private static func melt(_ flight: UIView, twin: UIView?, from view: UIView) {
        if twin == nil, let window = view.window {
            flight.frame = view.convert(flight.frame, to: window)
            window.addSubview(flight)
        }
        let flight = twin ?? flight
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { flight.alpha = 0 } completion: { _ in flight.removeFromSuperview() }
    }

    /// `flying`: the photo is still in the air (PhotoFlightView), and its place stays empty until it is down.
    private func leave(_ completion: (() -> Void)?, flying: Bool = false) {
        phase = .closing
        if !flying { actions.hide(nil) }
        let closed = actions.closed
        let done = { closed?(); completion?() }
        if let presenter = presentingViewController { presenter.dismiss(animated: false, completion: done) } else { done() }
    }

    // MARK: Gestures

    @objc private func tapped() {
        guard phase == .shown else { return }
        chromeHidden.toggle()
        currentPage?.setControlsHidden(chromeHidden)
        // Shown again over a playing video: they go again after a while.
        if !chromeHidden, let page = currentPage, page.isPlaying { hideChromeSoon(over: page) }
        UIView.animate(withDuration: 0.2) {
            self.chrome.alpha = self.chromeHidden ? 0 : 1
            self.setNeedsStatusBarAppearanceUpdate(); self.setNeedsUpdateOfHomeIndicatorAutoHidden()
        }
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        guard phase == .shown, let page = currentPage else { return }
        page.toggleZoom(at: gesture.location(in: page))
    }

    /// The second tap of a double tap on the photo in the chat falls on the viewer still opening: it is not a tap to hide
    /// the controls.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        gestureRecognizer !== tap || phase == .shown
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === dismissPan || gestureRecognizer === dismissPinch else { return true }
        guard phase == .shown || (phase == .opening && opening != nil), hold == nil,
              let page = currentPage, !page.isZoomed, !pager.isDecelerating else { return false }
        // Fingers spreading zoom the photo; closing ones put it away.
        if gestureRecognizer === dismissPinch { return dismissPinch.scale == 1 ? dismissPinch.velocity < 0 : dismissPinch.scale < 1 }
        // A flick may come with its whole way in the first move, when there is no speed to tell yet.
        let velocity = dismissPan.velocity(in: view), way = velocity == .zero ? dismissPan.translation(in: view) : velocity
        return abs(way.y) > abs(way.x)
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === dismissPan && other is UIPanGestureRecognizer
    }

    /// A photo's own zoom waits for the pinch that would put it away. Asked here, as the scroll view makes its pinch only
    /// once there is something to zoom.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        gestureRecognizer === dismissPinch && other is UIPinchGestureRecognizer
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began: take(at: gesture.location(in: view), from: gesture.translation(in: view))
        case .changed:
            let moved = gesture.translation(in: view)
            drag = moved.y
            carry(moved, scale: PhotoViewerGeometry.dragScale(moved.y))
        case .ended, .cancelled, .failed:
            let velocity = gesture.velocity(in: view)
            // The last of the way comes with the finger lifted, without a change of its own.
            if gesture.state == .ended { drag = gesture.translation(in: view).y }
            release(closing: gesture.state == .ended && PhotoViewerGeometry.dismisses(drag: drag, velocity: velocity.y), velocity: velocity)
        default: break
        }
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began: take(at: gesture.location(in: view), from: .zero)
        case .changed:
            // With one finger lifted the middle of the pinch would jump to the other.
            guard gesture.numberOfTouches > 1, let hold else { return }
            let at = gesture.location(in: view)
            carry(CGPoint(x: at.x - hold.at.x, y: at.y - hold.at.y), scale: min(1, gesture.scale))
        case .ended, .cancelled, .failed:
            release(closing: gesture.state == .ended && PhotoViewerGeometry.dismisses(pinch: gesture.scale, velocity: gesture.velocity), velocity: .zero)
        default: break
        }
    }

    /// The photo is in hand, from wherever it is: at rest, still opening or on its way back after a release.
    private func take(at point: CGPoint, from moved: CGPoint) {
        let fromFlight = phase != .shown
        guard !fromFlight || takeOverOpening() != nil, let page = currentPage else { return }
        if !UIAccessibility.isReduceMotionEnabled { actions.hide(gallery.current) }
        // The pager started on the same touch; it must not creep sideways under the photo.
        pager.isScrollEnabled = false
        settingOffset = true
        pager.contentOffset = CGPoint(x: pageWidth * CGFloat(gallery.index), y: 0)
        settingOffset = false
        func shown(_ view: UIView) -> CGFloat { view.layer.presentation().map { CGFloat($0.opacity) } ?? view.alpha }
        // Just put where the flight was, the page is not on screen there yet: what it shows is its old place.
        let transform = fromFlight ? page.transform : page.layer.presentation()?.affineTransform() ?? page.transform
        let alpha = (shown(backdrop), shown(chrome))
        for view in [page, backdrop, chrome] { view.layer.removeAllAnimations() }
        page.transform = transform; backdrop.alpha = alpha.0; chrome.alpha = alpha.1
        let start = CGPoint(x: point.x - moved.x, y: point.y - moved.y)
        hold = (transform, alpha.0, alpha.1, start,
                CGPoint(x: start.x - view.bounds.midX - transform.tx, y: start.y - view.bounds.midY - transform.ty))
    }

    private func carry(_ moved: CGPoint, scale: CGFloat) {
        guard let hold, let page = currentPage else { return }
        let shift = PhotoViewerGeometry.follow(moved: moved, grip: hold.grip, scale: scale)
        let size = hold.transform.a * scale
        page.transform = CGAffineTransform(a: size, b: 0, c: 0, d: size, tx: hold.transform.tx + shift.x, ty: hold.transform.ty + shift.y)
        backdrop.alpha = hold.backdrop * PhotoViewerGeometry.backdropAlpha(scale: scale)
        if !chromeHidden { chrome.alpha = hold.chrome * PhotoViewerGeometry.chromeAlpha(scale: scale) }
        page.controlsShare = PhotoViewerGeometry.chromeAlpha(scale: scale)
    }

    private func release(closing: Bool, velocity: CGPoint) {
        guard hold != nil, let page = currentPage else { return }
        hold = nil
        pager.isScrollEnabled = true
        if closing { throwVelocity = velocity; close(); return }
        drag = 0
        // Back to its place at the speed it was let go with.
        func share(_ speed: CGFloat, of way: CGFloat) -> CGFloat { abs(way) > 1 ? min(12, max(-12, speed / way)) : 0 }
        let timing = UISpringTimingParameters(dampingRatio: 0.86, initialVelocity: CGVector(dx: share(velocity.x, of: -page.transform.tx), dy: share(velocity.y, of: -page.transform.ty)))
        let animator = UIViewPropertyAnimator(duration: 0.34, timingParameters: timing)
        animator.addAnimations {
            page.transform = .identity
            page.controlsShare = 1
            self.backdrop.alpha = 1
            if !self.chromeHidden { self.chrome.alpha = 1 }
        }
        animator.addCompletion { [weak self] _ in
            // Taken again meanwhile, it is over the chat once more.
            guard let self, self.phase == .shown, self.hold == nil else { return }
            self.actions.hide(nil)
        }
        animator.startAnimation()
        // Taken while it was opening: only now is it open.
        if takenOpening { takenOpening = false; opened() }
    }

    // MARK: Actions

    private func moreMenu() -> [UIMenuElement] {
        guard let id = currentItem?.id else { return [] }
        var elements: [UIMenuElement] = []
        if let show = actions.showInChat {
            elements.append(UIAction(title: Strings.Profile.showInChat, image: UIImage(systemName: "bubble.left.and.text.bubble.right")) { [weak self] _ in self?.close { show(id) } })
        }
        let video = currentItem?.isVideo == true
        elements.append(UIAction(title: Strings.Chat.saveToPhotos, image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
            if video { self?.saveVideo() } else { self?.savePhoto() }
        })
        // A video has no picture to copy.
        if !video { elements.append(UIAction(title: Strings.Common.copy, image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in self?.copyPhoto() }) }
        if let reply = actions.reply {
            elements.append(UIAction(title: Strings.Chat.reply, image: UIImage(systemName: "arrowshape.turn.up.left")) { [weak self] _ in self?.close { reply(id) } })
        }
        if actions.delete != nil {
            elements.append(UIAction(title: Strings.Common.delete, image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.confirmDelete() })
        }
        return elements
    }

    private func shareMenu() -> [UIMenuElement] {
        guard let id = currentItem?.id else { return [] }
        var elements: [UIMenuElement] = []
        if let forward = actions.forward {
            elements.append(UIAction(title: Strings.Chat.forward, image: UIImage(systemName: "arrowshape.turn.up.right")) { [weak self] _ in self?.close { forward(id) } })
        }
        let video = currentItem?.isVideo == true
        elements.append(UIAction(title: Strings.Chat.linkShare, image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
            if video { self?.shareVideo() } else { self?.sharePhoto() }
        })
        return elements
    }

    private func notice(_ text: String, _ symbol: String) {
        guard phase == .shown else { return }
        view.layoutIfNeeded()
        PhotoToast.show(text, symbol: symbol, in: view, above: view.bounds.height - chrome.bottomTop + 10)
    }
    private static var unavailable: (text: String, symbol: String) { (text: Strings.Photo.loadFailed, symbol: "exclamationmark.triangle") }

    private func savePhoto() {
        guard let page = currentPage else { return }
        Task { [weak self] in
            guard let data = await page.originalData() else { self?.notice(Self.unavailable.text, Self.unavailable.symbol); return }
            let result = PhotoExport.notice(for: await PhotoExport.save(data))
            self?.notice(result.text, result.symbol)
        }
    }

    private func copyPhoto() {
        guard let page = currentPage else { return }
        Task { [weak self] in
            guard let data = await page.originalData() else { self?.notice(Self.unavailable.text, Self.unavailable.symbol); return }
            PhotoExport.copy(data)
            self?.notice(Strings.Photo.copied, "doc.on.doc")
        }
    }

    private func sharePhoto() {
        guard let page = currentPage else { return }
        Task { [weak self] in
            guard let data = await page.originalData(), let file = try? PhotoExport.temporaryFile(data) else {
                self?.notice(Self.unavailable.text, Self.unavailable.symbol); return
            }
            let folder = file.deletingLastPathComponent()
            guard let self, self.phase == .shown, !self.isCovered else { try? FileManager.default.removeItem(at: folder); return }
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            sheet.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: folder) }
            sheet.popoverPresentationController?.sourceView = self.view
            // The viewer is dark whatever the theme; what it presents follows it, not the window's light theme.
            sheet.overrideUserInterfaceStyle = .dark
            self.whenFree { [weak self] in if let self, self.phase == .shown { self.present(sheet, animated: true) } }
        }
    }

    /// A video's file, downloaded once and kept (AttachmentStore), for Photos and the share sheet.
    private func videoFile() async -> URL? {
        guard let item = currentItem, item.isVideo else { return nil }
        let task = AttachmentStore.shared.download(item.url, name: Strings.Profile.videoFileName, size: nil, kind: .videos)
        guard case .file(let file) = await task.value else { return nil }
        return file
    }

    private func saveVideo() {
        Task { [weak self] in
            guard let file = await self?.videoFile() else { self?.notice(Self.unavailable.text, Self.unavailable.symbol); return }
            let result = PhotoExport.notice(for: await PhotoExport.saveVideo(file), video: true)
            self?.notice(result.text, result.symbol)
        }
    }

    private func shareVideo() {
        Task { [weak self] in
            guard let file = await self?.videoFile() else { self?.notice(Self.unavailable.text, Self.unavailable.symbol); return }
            guard let self, self.phase == .shown else { return }
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = self.view
            sheet.overrideUserInterfaceStyle = .dark
            self.whenFree { [weak self] in if let self, self.phase == .shown { self.present(sheet, animated: true) } }
        }
    }

    private func confirmDelete() {
        guard phase == .shown, let item = currentItem, let delete = actions.delete else { return }
        let alert = UIAlertController(title: Strings.Photo.deleteQuestion, message: nil, preferredStyle: .actionSheet)
        let choice = actions.deleteForEveryone
        alert.addAction(UIAlertAction(title: choice ? Strings.ChatList.deleteForMe : Strings.Common.delete, style: .destructive) { _ in delete(item.id, false) })
        if choice, item.mine { alert.addAction(UIAlertAction(title: Strings.Chat.deleteForEveryone, style: .destructive) { _ in delete(item.id, true) }) }
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.popoverPresentationController?.sourceView = chrome.deleteAnchor
        // A light popover stood out over the black viewer: the viewer's own dark theme, as its menus have.
        alert.overrideUserInterfaceStyle = .dark
        whenFree { [weak self] in if let self, self.phase == .shown, self.currentItem?.id == item.id { self.present(alert, animated: true) } }
    }
}

/// What a closed viewer still shows on its way out, over the window. The screen under it is already free: a touch there
/// settles the photo in its place first, so that the same photo can be tapped again and nothing scrolls away from under it.
private final class PhotoFlightView: UIView {
    static weak var current: PhotoFlightView?
    private var settled: (() -> Void)?
    /// The photo's twin in the chat, while it flies: it goes with the rest.
    weak var twin: UIView?
    var flying: Bool { settled != nil }

    init(frame: CGRect, settled: @escaping () -> Void) {
        self.settled = settled
        super.init(frame: frame)
        overrideUserInterfaceStyle = .dark
        accessibilityElementsHidden = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func settle() {
        guard let settled else { return }
        self.settled = nil
        isHidden = true
        twin?.removeFromSuperview()
        settled()
        // Not at once: a touch settles it while the window goes through its views.
        DispatchQueue.main.async { self.removeFromSuperview() }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard flying, event?.type == .touches else { return nil }
        settle()
        return nil
    }
}

/// The viewer's pages: a drag that begins on a video's scrubber moves the video, not the page.
final class PhotoPagerView: UIScrollView {
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === panGestureRecognizer {
            var view = hitTest(gestureRecognizer.location(in: self), with: nil)
            while let current = view, current !== self { if current is UISlider { return false }; view = current.superview }
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }
}
