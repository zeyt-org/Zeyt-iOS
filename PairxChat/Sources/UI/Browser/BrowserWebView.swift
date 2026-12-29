import AVFoundation
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import WebKit

/// Custom `WKWebView` that adds «Отправить цитату в Zeyt» to the native text selection menu.
final class BrowserWKWebView: WKWebView {
    var onRequestQuote: (() -> Void)?
    /// What the person last did on the page: the navigation that follows is theirs. A page's own script can click its links
    /// as well, so the kind of a navigation alone does not tell.
    var personAction = BrowserPersonAction()

    func watchTouches() {
        addGestureRecognizer(TouchWitness { [weak self] in self?.personAction.note(life: BrowserPersonAction.touchLife) })
    }

    /// Tells of clicks and Enter presses that WebKit itself made of a person's input: a touch, a keyboard, VoiceOver, Voice
    /// Control, Switch Control. Those of a script are not `isTrusted`. It runs apart from the page, which cannot reach it.
    static let clickHandlerName = "zeytClick"
    static let clickScript = WKUserScript(
        source: """
        (function() {
          function tell(e) {
            if (e.isTrusted && (e.type === 'click' || e.key === 'Enter')) window.webkit.messageHandlers.zeytClick.postMessage(0);
          }
          window.addEventListener('click', tell, true);
          window.addEventListener('keydown', tell, true);
        })();
        """,
        injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient
    )

    /// Sees touches end and never takes part in what they do.
    private final class TouchWitness: UIGestureRecognizer {
        private let ended: () -> Void

        init(ended: @escaping () -> Void) {
            self.ended = ended
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesEnded = false
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            ended()
            state = .failed
        }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
        override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        let quoteAction = UIAction(
            title: Strings.Browser.sendQuote,
            image: UIImage(systemName: "quote.opening")
        ) { [weak self] _ in
            self?.onRequestQuote?()
        }
        let menu = UIMenu(title: "", options: .displayInline, children: [quoteAction])
        builder.insertSibling(menu, beforeMenu: .standardEdit)
    }
}

/// Takes the message at once, not in a task: the navigation the click leads to is next in the queue.
private final class BrowserClickHandler: NSObject, WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated { (message.webView as? BrowserWKWebView)?.personAction.note() }
    }
}

/// Snapshot of live navigation state reported back to `BrowserStore`.
struct BrowserWebState {
    let url: URL?
    let title: String?
    let canGoBack: Bool
    let canGoForward: Bool
    let isLoading: Bool
    let progress: Double
    let isSecure: Bool
    let errorMessage: String?
    /// `NSURLErrorDomain` code behind `errorMessage`, when there is one.
    let errorCode: Int?
    /// HTTP method of the navigation that failed: a submitted form must not be asked for again as a page.
    let failedMethod: String?
}

/// Manages one live `BrowserWKWebView` tab, including KVO, pull-to-refresh, popups (`window.open`),
/// JS dialogs, Zeyt link interception, and isolated selection quote extraction.
@MainActor
final class BrowserTabWebController: UIViewController {
    let tabID: UUID
    let webView: BrowserWKWebView
    private let preview: Bool
    private var observations: [NSKeyValueObservation] = []
    private var lastErrorMessage: String?
    private var lastNormalURL: URL?
    private var committedURL: URL?
    private var committedSite = ""
    /// Address of a navigation that never committed: the error screen and Retry belong to it, not to the page below.
    private var failedURL: URL?
    private var lastErrorCode: Int?
    /// HTTP method of the main frame's navigation under way.
    private var pendingMethod = "GET"
    private var requestedURL: URL?
    /// The last load asked for here, until its page is there or it has failed.
    private var requestedLoad: (navigation: WKNavigation, url: URL)?
    /// A server that accepts the connection and says nothing would leave an empty page for minutes.
    private var commitTimeout: Task<Void, Never>?
    private static let commitTimeoutSeconds: UInt64 = 30
    private var needsReloadAfterTermination = false
    private var newWindowByPerson = false
    /// The person asked for the next navigation with the browser itself: an address, Back, a reload.
    private var ownActionAt: Date?
    /// The navigation under way is the person's, and so is every redirect of it: a short link may lead to an invitation.
    private(set) var navigationByPerson = false
    private var isProvisional = false
    private var lastTerminationAt: Date?
    private var pendingDialogs: [UUID: () -> Void] = [:]
    private var dialogs = BrowserDialogLimiter()
    /// Links to other apps a page follows by itself.
    private var appLinks = BrowserPromptLimiter()
    /// The person looks at this page now. A minimised browser keeps its page in the window for the sound, so being in a
    /// window is not enough: a question of the page would stand over the chats.
    var isOnScreen: () -> Bool = { true }
    private weak var popupController: BrowserPopupController?
    private var lastScrollY: CGFloat = 0
    private var chromeCompact = false
    private let videoHub: WatchVideoHub
    /// How to reach a frame that has reported in; `nil` stands for the main one.
    private var frameHandles: [String: WKFrameInfo?] = [:]
    private var isNavigatingMainFrame = false {
        didSet { videoHub.isNavigating = isNavigatingMainFrame }
    }
    private var mainFrameURLReport: Task<Void, Never>?
    private weak var watchHandlerProxy: WatchScriptMessageProxy?
    private weak var imageLongPress: UILongPressGestureRecognizer?
    private weak var twoFingerMinimizePan: UIPanGestureRecognizer?
    var twoFingerMinimizeEnabled = true {
        didSet {
            guard oldValue != twoFingerMinimizeEnabled else { return }
            twoFingerMinimizePan?.isEnabled = twoFingerMinimizeEnabled
            if !twoFingerMinimizeEnabled && twoFingerGestureEngaged {
                twoFingerGestureEngaged = false
                twoFingerThresholdHapticFired = false
                onTwoFingerMinimizeProgress?(0)
            }
        }
    }
    private var twoFingerGestureEngaged = false
    private var twoFingerThresholdHapticFired = false
    private static let twoFingerEngageDeadZone: CGFloat = 12
    private static let twoFingerCommitDistance: CGFloat = 90
    private static let twoFingerCommitVelocity: CGFloat = 500
    var hasVideoOnPage: Bool { videoHub.hasVideo }
    var isVideoPlaying: Bool { videoHub.isPlaying }
    var isVideoMuted: Bool { videoHub.isMuted }

    var watchServerTimeProvider: (() -> Int64)?
    var onStateChange: ((BrowserWebState) -> Void)?
    var onOpenNewTab: ((URL) -> Void)?
    /// The page opened a new tab or one of our own links without the person: not followed, but not hidden either.
    var onBlockedOpen: ((URL) -> Void)?
    var onAppLink: ((URL) -> Void)?
    var onExternalScheme: ((URL) -> Void)?
    var onOAuthBlocked: ((URL) -> Void)?
    var onQuoteSelected: ((BrowserQuoteMessage.Formatted) -> Void)?
    var onPageVisited: ((URL, String) -> Void)?
    /// The main frame now shows a different address: a committed navigation or a same-document change
    /// (`history.pushState`, as on YouTube). Fires long before `didFinish`, which single-page sites may never reach.
    var onMainFrameURLChange: ((URL, String) -> Void)?
    /// The page on screen has another address, said at once: `nil` is one that cannot be shared. `byPerson` is a page the
    /// person went to; what a site does with its address is not.
    var onAddressChange: ((_ url: URL?, _ byPerson: Bool) -> Void)?
    /// A new document replaced the old one; not for same-document changes.
    var onMainFrameCommit: ((URL) -> Void)?
    /// A navigation the person started on the page itself: a tap on a link or a button.
    var onPersonNavigation: (() -> Void)?
    var onDownloadStarted: ((WKDownload) -> Void)?
    var onChromeCompactChange: ((Bool) -> Void)?
    var onImageLongPress: ((BrowserWebImage) -> Void)?
    var onPageColorChange: ((UIColor?) -> Void)?
    var onSnapshotReady: ((UIImage) -> Void)?
    var onWillNavigateMainFrame: ((URL) -> Void)?
    var onFaviconCandidates: ((URL, [URL]) -> Void)?
    var onWatchVideoEvent: ((String, Int, Double, String?) -> Void)?
    /// What the page plays while the room has no position of its own; returns whether the room took it.
    var onWatchVideoState: ((String, Int, Double, String?) -> Bool)?
    var onWatchBufferingChange: ((Bool) -> Void)?
    var onVideoPresenceChange: ((Bool, Bool) -> Void)?
    var onVideoMuteChange: ((Bool) -> Void)?
    var onTwoFingerMinimizeProgress: ((CGFloat) -> Void)?
    var onTwoFingerMinimizeCommit: (() -> Void)?

    init(tabID: UUID, configuration: WKWebViewConfiguration, preview: Bool, handlerToken: String = "") {
        self.tabID = tabID
        self.preview = preview
        self.videoHub = WatchVideoHub(token: handlerToken)
        self.webView = BrowserWKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = true
        webView.isFindInteractionEnabled = true
        webView.backgroundColor = .appBackground
        webView.isOpaque = false
        webView.scrollView.backgroundColor = .appBackground
        webView.scrollView.delegate = self
        webView.onRequestQuote = { [weak self] in self?.extractSelectedQuote() }
        installRefreshControl()
        installImageLongPress()
        webView.watchTouches()
        let scripts = webView.configuration.userContentController
        scripts.addUserScript(BrowserWKWebView.clickScript)
        scripts.add(BrowserClickHandler(), contentWorld: .defaultClient, name: BrowserWKWebView.clickHandlerName)
        installTwoFingerMinimizeGesture()
        installWatchMessageHandler()
        observeWebView()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var webViewTop: NSLayoutConstraint?
    private var topCover: CGFloat = 0
    private var hasCoveredTop = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .appBackground
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        let top = webView.topAnchor.constraint(equalTo: view.topAnchor)
        webViewTop = top
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            top,
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    /// Glass floats over the page's top: the page and its own fixed header start below it, and scroll under it.
    /// `color` is what shows behind the glass while the page is at its top: the same as above the page, without a band.
    func coverTop(_ height: CGFloat, color: UIColor) {
        let behind: UIColor = height > 0 ? color : .appBackground
        if hasCoveredTop || height > 0, webView.scrollView.backgroundColor != behind {
            webView.backgroundColor = behind
            webView.scrollView.backgroundColor = behind
        }
        guard height != topCover else { return }
        loadViewIfNeeded()
        topCover = height
        hasCoveredTop = true
        if #available(iOS 26.0, *) {
            let scroll = webView.scrollView
            let atTop = scroll.contentOffset.y <= -scroll.adjustedContentInset.top + 1
            scroll.contentInset.top = height
            scroll.verticalScrollIndicatorInsets.top = height
            updateObscuredInsets()
            if atTop { scroll.contentOffset.y = -scroll.adjustedContentInset.top }
        } else {
            webViewTop?.constant = height
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateObscuredInsets()
    }

    /// Once set, they replace the safe area for the page, so the bottom is said too.
    private func updateObscuredInsets() {
        guard hasCoveredTop, #available(iOS 26.0, *) else { return }
        let insets = UIEdgeInsets(top: topCover, left: 0, bottom: view.safeAreaInsets.bottom, right: 0)
        if webView.obscuredContentInsets != insets { webView.obscuredContentInsets = insets }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard needsReloadAfterTermination else { return }
        needsReloadAfterTermination = false
        retryOrReload(byPerson: false)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        cancelPendingDialogs()
    }

    private func cancelPendingDialogs() {
        let dialogs = pendingDialogs.values
        pendingDialogs.removeAll()
        dialogs.forEach { $0() }
    }

    /// Loads the address that failed, or reloads the current page. Returns `false` when there is nothing to load.
    @discardableResult
    func retryOrReload(byPerson: Bool = true) -> Bool {
        if byPerson {
            ownActionAt = Date()
            dialogs.startAgain()
        }
        if let failedURL {
            load(url: failedURL, preview: preview, byPerson: byPerson)
            return true
        }
        // Nothing has opened in this tab yet: there is no page to reload, only an address to ask again.
        if committedURL == nil, let requestedURL {
            load(url: requestedURL, preview: preview, byPerson: byPerson)
            return true
        }
        guard webView.url != nil else { return false }
        webView.reload()
        return true
    }

    /// Leaves the error screen for the page that is still loaded below it, or goes one page back.
    func navigateBack() {
        if failedURL != nil, committedURL != nil {
            failedURL = nil
            lastErrorMessage = nil
            publishState()
        } else {
            ownActionAt = Date()
            webView.goBack()
        }
    }

    func navigateForward() {
        ownActionAt = Date()
        webView.goForward()
    }

    /// `byPerson: false` is a load nobody asked for here: a restored tab, the next page of a room.
    func load(url: URL, preview: Bool, byPerson: Bool = false) {
        ownActionAt = byPerson ? Date() : nil
        if !byPerson { webView.personAction.forget() }
        navigationByPerson = byPerson
        isProvisional = false
        lastErrorMessage = nil
        failedURL = nil
        isNavigatingMainFrame = true
        onWillNavigateMainFrame?(url)
        requestedURL = url
        pendingMethod = "GET"
        awaitCommit()
        var request = URLRequest(url: url)
        request.attribution = .user
        requestedLoad = webView.load(request).map { ($0, url) }
    }

    /// For silence only: every redirect starts the time anew, the site's answer ends it, and a submitted form is never cut.
    private func awaitCommit() {
        commitTimeout?.cancel()
        guard pendingMethod == "GET" else { return }
        commitTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.commitTimeoutSeconds * 1_000_000_000)
            guard let self, !Task.isCancelled, self.isNavigatingMainFrame else { return }
            // While a navigation is pending this is its address, redirects included.
            let target = self.webView.url ?? self.requestedURL
            self.webView.stopLoading()
            self.isNavigatingMainFrame = false
            self.mainFrameURLReport?.cancel()
            self.failedURL = target
            self.lastErrorCode = NSURLErrorTimedOut
            self.lastErrorMessage = BrowserPageError.message(for: URLError(.timedOut))
            self.publishState()
        }
    }

    private func stopAwaitingCommit() {
        commitTimeout?.cancel()
        commitTimeout = nil
    }

    func presentFind() {
        webView.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    func captureSnapshot(_ completion: @escaping @MainActor (UIImage?) -> Void) {
        let bounds = webView.bounds
        guard bounds.width > 1, bounds.height > 1 else {
            completion(nil)
            return
        }
        let config = WKSnapshotConfiguration()
        // Frame the top portrait card region (~0.72 aspect, matching Safari's tab overview cards).
        let targetHeight = min(bounds.height, bounds.width / 0.72)
        config.rect = CGRect(x: 0, y: 0, width: bounds.width, height: targetHeight)
        config.snapshotWidth = 380
        webView.takeSnapshot(with: config) { image, _ in
            Task { @MainActor in completion(image) }
        }
    }

    func teardown() {
        observations.removeAll()
        mainFrameURLReport?.cancel()
        mainFrameURLReport = nil
        stopAwaitingCommit()
        isNavigatingMainFrame = false
        videoHub.run = nil
        frameHandles.removeAll()
        twoFingerGestureEngaged = false
        twoFingerThresholdHapticFired = false
        if let pan = twoFingerMinimizePan {
            webView.removeGestureRecognizer(pan)
            twoFingerMinimizePan = nil
        }
        if let press = imageLongPress {
            webView.removeGestureRecognizer(press)
            imageLongPress = nil
        }
        webView.configuration.userContentController.removeScriptMessageHandler(forName: WatchVideoBridge.handlerName, contentWorld: .defaultClient)
        webView.configuration.userContentController.removeScriptMessageHandler(forName: BrowserWKWebView.clickHandlerName, contentWorld: .defaultClient)
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.scrollView.delegate = nil
        webView.onRequestQuote = nil
        cancelPendingDialogs()
        popupController?.dismiss(animated: false)
    }

    /// Builds an isolated `WKUserScript` injected across main frame and all `<iframe>`s in `.defaultClient`.
    static func makeVideoBridgeUserScript(handlerToken: String = "") -> WKUserScript {
        WKUserScript(
            source: WatchVideoBridge.script(token: handlerToken, mobile: true),
            injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .defaultClient
        )
    }

    var isWatchSyncEnabled: Bool { videoHub.isEnabled }

    func setWatchSyncEnabled(_ enabled: Bool) {
        videoHub.setEnabled(enabled)
    }

    func requestPictureInPicture() {
        activatePlaybackAudioSessionIfIdle()
        videoHub.pictureInPicture()
    }

    func setVideoMuted(_ muted: Bool) {
        videoHub.setMuted(muted)
    }

    func applyRemoteWatchPlayback(_ playback: WatchPlayback) {
        guard videoHub.isEnabled else { return }
        if playback.isPlaying { activatePlaybackAudioSessionIfIdle() }
        videoHub.apply(playback)
    }

    func clearPendingWatchPlayback() {
        videoHub.clear()
    }

    /// Configures `.playback` audio session for native PiP & background media without disturbing an active or ringing call.
    private func activatePlaybackAudioSessionIfIdle() {
        guard !AppAudio.inCall else { return }
        try? AppAudio.take(.playback, mode: .moviePlayback, options: [.mixWithOthers])
    }

    private func installWatchMessageHandler() {
        let hub = videoHub
        hub.serverTime = { [weak self] in
            self?.watchServerTimeProvider?() ?? Int64((Date().timeIntervalSince1970 * 1_000).rounded())
        }
        hub.run = { [weak self] script, frameID in
            guard let self, let frame = self.frameHandles[frameID] else { return }
            self.webView.evaluateJavaScript(script, in: frame, in: .defaultClient) { _ in }
        }
        hub.onPlayback = { [weak self] status, positionMs, rate, mediaID in
            if status == "playing" { self?.activatePlaybackAudioSessionIfIdle() }
            self?.onWatchVideoEvent?(status, positionMs, rate, mediaID)
        }
        hub.onState = { [weak self] status, positionMs, rate, mediaID in
            self?.onWatchVideoState?(status, positionMs, rate, mediaID) ?? false
        }
        hub.onBuffering = { [weak self] buffering in self?.onWatchBufferingChange?(buffering) }
        hub.onMuted = { [weak self] muted in self?.onVideoMuteChange?(muted) }
        videoHub.onPresence = { [weak self] hasVideo, isPlaying in
            if isPlaying, self?.videoHub.isEnabled == true { self?.activatePlaybackAudioSessionIfIdle() }
            self?.onVideoPresenceChange?(hasVideo, isPlaying)
        }

        let proxy = WatchScriptMessageProxy { [weak self] body, frame, sender in
            // Popups share this tab's configuration, and with it the script and this handler.
            guard let self, sender === self.webView, let message = body as? [String: Any] else { return }
            self.videoHub.receive(
                message,
                isMainFrame: frame.isMainFrame,
                register: { self.frameHandles[$0] = .some(frame.isMainFrame ? nil : frame) },
                forget: { self.frameHandles.removeValue(forKey: $0) }
            )
        }
        watchHandlerProxy = proxy
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: WatchVideoBridge.handlerName, contentWorld: .defaultClient)
        controller.add(proxy, contentWorld: .defaultClient, name: WatchVideoBridge.handlerName)
    }

    func setChromeCompact(_ compact: Bool) {
        guard chromeCompact != compact else { return }
        chromeCompact = compact
        onChromeCompactChange?(compact)
    }

    // MARK: - Private Helpers

    private func installRefreshControl() {
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(handleRefresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refresh
    }

    private func installImageLongPress() {
        let press = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        press.minimumPressDuration = 0.5
        press.delegate = self
        webView.addGestureRecognizer(press)
        imageLongPress = press
    }

    private func installTwoFingerMinimizeGesture() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerMinimizePan(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.isEnabled = twoFingerMinimizeEnabled
        pan.delegate = self
        webView.addGestureRecognizer(pan)
        twoFingerMinimizePan = pan
    }

    @objc private func handleTwoFingerMinimizePan(_ gesture: UIPanGestureRecognizer) {
        guard twoFingerMinimizeEnabled else {
            if twoFingerGestureEngaged {
                twoFingerGestureEngaged = false
                twoFingerThresholdHapticFired = false
                onTwoFingerMinimizeProgress?(0)
            }
            return
        }
        let isPinchScaling: Bool = {
            guard let pinch = webView.scrollView.pinchGestureRecognizer else { return false }
            return (pinch.state == .began || pinch.state == .changed) && abs(pinch.scale - 1.0) > 0.08
        }()

        switch gesture.state {
        case .began:
            twoFingerGestureEngaged = false
            twoFingerThresholdHapticFired = false

        case .changed:
            if isPinchScaling {
                if twoFingerGestureEngaged {
                    twoFingerGestureEngaged = false
                    twoFingerThresholdHapticFired = false
                    onTwoFingerMinimizeProgress?(0)
                }
                return
            }
            let translation = gesture.translation(in: view)
            if !twoFingerGestureEngaged {
                guard webView.scrollView.refreshControl?.isRefreshing != true else { return }
                guard translation.y > Self.twoFingerEngageDeadZone,
                      translation.y > abs(translation.x) * 1.5
                else { return }
                twoFingerGestureEngaged = true
                webView.scrollView.panGestureRecognizer.isEnabled = false
                webView.scrollView.panGestureRecognizer.isEnabled = true
                if webView.scrollView.refreshControl?.isRefreshing == true {
                    webView.scrollView.refreshControl?.endRefreshing()
                }
            }
            let effectiveY = max(0, translation.y - Self.twoFingerEngageDeadZone)
            let span = max(1, Self.twoFingerCommitDistance - Self.twoFingerEngageDeadZone)
            let progress = min(max(effectiveY / span, 0), 1)
            onTwoFingerMinimizeProgress?(progress)

            if translation.y >= Self.twoFingerCommitDistance, !twoFingerThresholdHapticFired {
                twoFingerThresholdHapticFired = true
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            } else if translation.y < Self.twoFingerCommitDistance * 0.7 {
                twoFingerThresholdHapticFired = false
            }

        case .ended:
            let translation = gesture.translation(in: view)
            let velocity = gesture.velocity(in: view)
            let shouldCommit = twoFingerGestureEngaged && !isPinchScaling && (
                translation.y >= Self.twoFingerCommitDistance ||
                (translation.y > 24 && velocity.y > Self.twoFingerCommitVelocity)
            )
            twoFingerGestureEngaged = false
            twoFingerThresholdHapticFired = false
            onTwoFingerMinimizeProgress?(0)
            if shouldCommit {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                onTwoFingerMinimizeCommit?()
            }

        case .cancelled, .failed:
            if twoFingerGestureEngaged {
                twoFingerGestureEngaged = false
                twoFingerThresholdHapticFired = false
                onTwoFingerMinimizeProgress?(0)
            }

        default:
            break
        }
    }

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        let pt = gesture.location(in: webView)
        let js = """
        (function(x, y) {
          var el = document.elementFromPoint(x, y);
          while (el && el.tagName !== 'IMG') {
            if (el.querySelector && el.tagName === 'PICTURE') {
              var inner = el.querySelector('img');
              if (inner) { el = inner; break; }
            }
            el = el.parentElement;
          }
          if (!el || el.tagName !== 'IMG') return null;
          var src = el.currentSrc || el.src || '';
          if (!src) return null;
          var w = el.naturalWidth || el.clientWidth || 0;
          var h = el.naturalHeight || el.clientHeight || 0;
          if (w < 48 || h < 48) return null;
          return { src: src, alt: el.alt || '' };
        })(\(pt.x), \(pt.y));
        """
        let pageURL = lastNormalURL ?? webView.url
        let dataStore = webView.configuration.websiteDataStore
        webView.evaluateJavaScript(js, in: nil, in: .defaultClient) { [weak self] result in
            Task { @MainActor in
                guard let self,
                      let dict = try? result.get() as? [String: Any],
                      let src = dict["src"] as? String, !src.isEmpty else { return }
                let alt = (dict["alt"] as? String) ?? ""
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                self.onImageLongPress?(BrowserWebImage(src: src, alt: alt, pageURL: pageURL, dataStore: dataStore))
            }
        }
    }

    @objc private func handleRefresh(_ sender: UIRefreshControl) {
        guard !twoFingerGestureEngaged else {
            sender.endRefreshing()
            return
        }
        ownActionAt = Date()
        onPersonNavigation?()
        webView.reload()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { sender.endRefreshing() }
    }

    private func observeWebView() {
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in
                    self?.adoptSameDocumentURL()
                    self?.publishState()
                    self?.scheduleMainFrameURLReport()
                }
            },
            webView.observe(\.title, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.publishState() } },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.publishState() } },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.publishState() } },
            webView.observe(\.isLoading, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.publishState() } },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.publishState() } },
            webView.observe(\.hasOnlySecureContent, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.publishState() } },
            webView.observe(\.themeColor, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.publishPageColor() } },
            webView.observe(\.underPageBackgroundColor, options: [.new]) { [weak self] _, _ in Task { @MainActor in self?.publishPageColor() } },
        ]
    }

    /// `history.pushState` (one YouTube video to the next) changes the address without a commit. The origin must match:
    /// `webView.url` also shows a pending navigation, which must not reach the address bar over the old page.
    private func adoptSameDocumentURL() {
        guard !isNavigatingMainFrame, failedURL == nil, let current = webView.url, let committed = committedURL,
              current != committed, current.scheme == committed.scheme, current.host == committed.host,
              current.port == committed.port
        else { return }
        committedURL = current
        publishAddress(byPerson: false)
    }

    private func publishAddress(byPerson: Bool) {
        onAddressChange?(committedURL.flatMap { BrowserAddress.isWebURL($0) && !BrowserAddress.isOAuthBlockedURL($0) ? $0 : nil }, byPerson)
    }

    private func publishPageColor() {
        onPageColorChange?(webView.themeColor ?? webView.underPageBackgroundColor)
    }

    private func publishState() {
        // Keep displaying the committed document's URL while an existing document is on screen so a hanging provisional
        // navigation cannot spoof the address bar or padlock over attacker HTML.
        let shownURL = failedURL ?? committedURL ?? webView.url
        if let committedURL, BrowserAddress.isWebURL(committedURL), !BrowserAddress.isOAuthBlockedURL(committedURL) {
            lastNormalURL = committedURL
        }
        let isCommittedHTTPS = committedURL?.scheme?.lowercased() == "https"
        onStateChange?(BrowserWebState(
            url: shownURL,
            title: webView.title,
            canGoBack: webView.canGoBack || (failedURL != nil && committedURL != nil),
            canGoForward: webView.canGoForward,
            isLoading: webView.isLoading,
            progress: webView.estimatedProgress,
            isSecure: failedURL == nil && webView.hasOnlySecureContent && isCommittedHTTPS,
            errorMessage: lastErrorMessage,
            errorCode: lastErrorMessage == nil ? nil : lastErrorCode,
            failedMethod: lastErrorMessage == nil ? nil : pendingMethod
        ))
    }

    private func extractSelectedQuote() {
        let sourceURL = lastNormalURL ?? webView.url
        webView.evaluateJavaScript("window.getSelection ? String(window.getSelection()) : ''", in: nil, in: .defaultClient) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                let text = (try? result.get() as? String) ?? ""
                if let formatted = BrowserQuoteMessage.format(quote: text, url: sourceURL) {
                    self.onQuoteSelected?(formatted)
                }
            }
        }
    }

    /// Asks before a form is sent to the site once more; nobody to ask means no.
    private func maySendFormAgain(byPerson: Bool) async -> Bool {
        guard byPerson, viewIfLoaded?.window != nil, isOnScreen(), pendingDialogs.isEmpty,
              let presenter = presenterForDialogs(), !presenter.isBeingDismissed else { return false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let alert = UIAlertController(title: Strings.Browser.formAgainTitle, message: Strings.Browser.formAgainNote, preferredStyle: .alert)
            let id = UUID()
            pendingDialogs[id] = { continuation.resume(returning: false) }
            let answer = { [weak self] (send: Bool) in
                if self?.pendingDialogs.removeValue(forKey: id) != nil { continuation.resume(returning: send) }
            }
            alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel) { _ in answer(false) })
            alert.addAction(UIAlertAction(title: Strings.Browser.formAgainSend, style: .destructive) { _ in answer(true) })
            presenter.present(alert, animated: true)
        }
    }

    private func presenterForDialogs() -> UIViewController? {
        var top: UIViewController? = self
        while let presented = top?.presentedViewController { top = presented }
        return top
    }

    /// Shows a page's JS dialog. UIKit drops `present` from a controller outside a window, and the page's script would
    /// then wait forever, so `cancel` answers for a dialog nobody can see and for one dropped with the screen.
    /// `claim` returns `false` when that has already happened: the page must get exactly one answer.
    private func presentDialog(
        for frame: WKFrameInfo,
        message: String,
        cancel: @escaping () -> Void,
        configure: (UIAlertController, _ claim: @escaping () -> Bool) -> Void
    ) {
        guard viewIfLoaded?.window != nil, isOnScreen(), pendingDialogs.isEmpty,
              let presenter = presenterForDialogs(), !presenter.isBeingDismissed, let offersStop = dialogs.show() else {
            cancel()
            return
        }
        let host = frame.securityOrigin.host
        let alert = UIAlertController(
            title: host.isEmpty ? Strings.Browser.title : host,
            message: String(message.prefix(500)),
            preferredStyle: .alert
        )
        let id = UUID()
        pendingDialogs[id] = cancel
        let claim = { [weak self] in self?.pendingDialogs.removeValue(forKey: id) != nil }
        configure(alert, claim)
        if offersStop {
            alert.addAction(UIAlertAction(title: Strings.Browser.dialogStop, style: .destructive) { [weak self] _ in
                guard claim() else { return }
                self?.dialogs.stop()
                cancel()
            })
        }
        presenter.present(alert, animated: true)
    }
}

// MARK: - WKNavigationDelegate

extension BrowserTabWebController: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .allow }
        let scheme = url.scheme?.lowercased() ?? ""
        let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
        var byPerson = false
        if isMainFrame, isProvisional, navigationByPerson {
            // A redirect of what the person started.
            byPerson = true
        } else if navigationAction.targetFrame?.isMainFrame != false {
            let own = isMainFrame && (ownActionAt.map { Date().timeIntervalSince($0) < 2 } ?? false)
            let tapped = !own && self.webView.personAction.take()
            if isMainFrame {
                ownActionAt = nil
                navigationByPerson = own || tapped
                if tapped, BrowserAddress.isWebURL(url) { onPersonNavigation?() }
            } else {
                newWindowByPerson = tapped
            }
            byPerson = own || tapped
        }

        // A reload, going back, a restored tab or a page that crashed would send a form once more: an order, a payment.
        if navigationAction.navigationType == .formResubmitted, await !maySendFormAgain(byPerson: byPerson || !isMainFrame) {
            if isMainFrame, !byPerson {
                // Nobody asked for it: the page stays closed, and Retry opens its address without the form.
                isNavigatingMainFrame = false
                stopAwaitingCommit()
                mainFrameURLReport?.cancel()
                failedURL = url
                lastErrorCode = nil
                lastErrorMessage = Strings.Browser.formAgainNote
                publishState()
            }
            return .cancel
        }

        if scheme == "about" || scheme == "blob" {
            return .allow
        }

        // Zeyt's own links open in the app, join rooms and leave others: only after a tap. A script's `a.click()` is a
        // «link activated» as well.
        if AppLinks.shows(url) {
            if byPerson {
                navigationByPerson = false
                onAppLink?(url)
            } else if navigationAction.targetFrame?.isMainFrame != false, isOnScreen() {
                onBlockedOpen?(url)
            }
            return .cancel
        }

        // Non-HTTP(S) schemes (tel:, mailto:, third-party apps) require explicit user confirmation.
        if !BrowserAddress.isWebURL(url) {
            if navigationAction.targetFrame?.isMainFrame != false {
                if isOnScreen(), byPerson || appLinks.allow() { onExternalScheme?(url) }
            }
            return .cancel
        }

        if navigationAction.shouldPerformDownload {
            return .download
        }

        // target="_blank" links open in a new tab of the browser, again only after a tap: the limit of tabs would close the
        // person's own ones for those a page opens.
        if navigationAction.targetFrame == nil && navigationAction.navigationType == .linkActivated {
            if byPerson { onOpenNewTab?(url) } else if isOnScreen() { onBlockedOpen?(url) }
            return .cancel
        }

        if isMainFrame {
            // Asked again for every redirect, with the method the next request will have.
            pendingMethod = (navigationAction.request.httpMethod ?? "GET").uppercased()
            if isNavigatingMainFrame { awaitCommit() }
            onWillNavigateMainFrame?(url)
        }

        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame { stopAwaitingCommit() }
        if !navigationResponse.canShowMIMEType {
            return .download
        }
        if let http = navigationResponse.response as? HTTPURLResponse,
           http.value(forHTTPHeaderField: "Content-Disposition")?
               .trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment") == true {
            return .download
        }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        onDownloadStarted?(download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        onDownloadStarted?(download)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        lastErrorMessage = nil
        failedURL = nil
        isNavigatingMainFrame = true
        isProvisional = true
        if let url = webView.url { requestedURL = url }
        awaitCommit()
        setChromeCompact(false)
        publishState()
    }

    /// No page, no frames: after a new document has replaced the old one, or its process died.
    private func resetPageMediaState() {
        frameHandles.removeAll()
        videoHub.reset()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        committedURL = address(of: navigation)
        isProvisional = false
        let byPerson = navigationByPerson
        navigationByPerson = false
        if requestedLoad?.navigation === navigation { requestedLoad = nil }
        stopAwaitingCommit()
        failedURL = nil
        lastErrorMessage = nil
        // The new document replaced the old one: playback pushes no longer reach a page that is going away.
        // Waiting for `didFinish` held them back until every ad and tracker loaded, or forever on some sites.
        resetPageMediaState()
        publishAddress(byPerson: byPerson)
        isNavigatingMainFrame = false
        if let committedURL {
            if BrowserAddress.siteKey(committedURL.host ?? "") != committedSite { appLinks = BrowserPromptLimiter() }
            committedSite = BrowserAddress.siteKey(committedURL.host ?? "")
            dialogs.committed(committedURL)
            onMainFrameCommit?(committedURL)
        }
        publishState()
        scheduleMainFrameURLReport()
    }

    /// The address of the document that has just replaced the old one. It is `webView.url`, unless another load was asked
    /// for meanwhile: then that is the next address, and the list of pages has this one. The list alone will not do:
    /// WebKit leaves addresses over two megabytes out of it, and the previous site would be named over the new page.
    private func address(of navigation: WKNavigation?) -> URL? {
        if let requestedLoad, requestedLoad.navigation !== navigation, webView.url == requestedLoad.url {
            return webView.backForwardList.currentItem?.url ?? webView.url
        }
        return webView.url
    }

    /// Reports the main frame's address shortly after it settles. Skipped while a provisional navigation is pending,
    /// so redirects and pages that never commit are not reported; `didCommit` schedules it again.
    /// Nor under an error screen: WebKit goes back to the old page's address there, and nobody visited it again.
    private func scheduleMainFrameURLReport() {
        mainFrameURLReport?.cancel()
        guard failedURL == nil else { return }
        mainFrameURLReport = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self, !Task.isCancelled, !self.isNavigatingMainFrame, self.failedURL == nil,
                  let url = self.committedURL, BrowserAddress.isWebURL(url),
                  !BrowserAddress.isOAuthBlockedURL(url)
            else { return }
            self.onMainFrameURLChange?(url, self.webView.title ?? "")
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        lastErrorMessage = nil
        isNavigatingMainFrame = false
        webView.scrollView.refreshControl?.endRefreshing()
        if let currentURL = committedURL, BrowserAddress.isWebURL(currentURL) {
            if BrowserAddress.isOAuthBlockedURL(currentURL) {
                onOAuthBlocked?(lastNormalURL ?? currentURL)
            } else {
                onPageVisited?(currentURL, webView.title ?? "")
                discoverFavicons(for: currentURL)
            }
        }
        publishPageColor()
        publishState()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.captureSnapshot { image in
                if let image { self?.onSnapshotReady?(image) }
            }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if requestedLoad?.navigation === navigation { requestedLoad = nil }
        isProvisional = false
        // Read by the runtime while it hears of the error: a retry over HTTPS is the same navigation.
        handleLoadError(error, provisional: true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleLoadError(error, provisional: false)
    }

    /// WebKit killed the page's process (memory, long background): without a reload the tab stays blank for good.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        resetPageMediaState()
        let now = Date()
        let crashedAgain = lastTerminationAt.map { now.timeIntervalSince($0) < 10 } ?? false
        lastTerminationAt = now
        if crashedAgain {
            isNavigatingMainFrame = false
            lastErrorCode = nil
            lastErrorMessage = Strings.Browser.pageCrashed
            publishState()
            return
        }
        isNavigatingMainFrame = true
        if viewIfLoaded?.window != nil {
            retryOrReload(byPerson: false)
        } else {
            needsReloadAfterTermination = true
        }
    }

    /// Stopped, replaced by the next one, or turned into a download.
    private func endInterruptedNavigation() {
        guard !webView.isLoading else { return }
        isNavigatingMainFrame = false
        stopAwaitingCommit()
    }

    private func handleLoadError(_ error: Error, provisional: Bool) {
        webView.scrollView.refreshControl?.endRefreshing()
        let nsError = error as NSError
        // Ignore user/redirect cancellations and WebKit frame load interruptions.
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            endInterruptedNavigation()
            return
        }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            endInterruptedNavigation()
            return
        }
        isNavigatingMainFrame = false
        stopAwaitingCommit()
        mainFrameURLReport?.cancel()
        lastErrorCode = nsError.domain == NSURLErrorDomain ? nsError.code : nil
        failedURL = provisional ? nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? requestedURL : nil
        lastErrorMessage = BrowserPageError.message(for: error)
        publishState()
    }

    private func discoverFavicons(for pageURL: URL) {
        let js = """
        (function() {
          var links = Array.prototype.slice.call(document.querySelectorAll('link[rel*="icon"]'));
          var scored = [];
          for (var i = 0; i < links.length; i++) {
            var el = links[i];
            var href = el.href;
            if (!href) continue;
            var rel = (el.rel || '').toLowerCase();
            var sizes = (el.getAttribute('sizes') || '').toLowerCase();
            var score = rel.indexOf('apple-touch-icon') !== -1 ? 300 : 100;
            var m = sizes.match(/(\\d+)x(\\d+)/);
            if (m) score += Math.min(parseInt(m[1], 10) || 0, 256);
            scored.push({ href: href, score: score });
          }
          scored.sort(function(a, b) { return b.score - a.score; });
          return scored.slice(0, 5).map(function(x) { return x.href; });
        })();
        """
        webView.evaluateJavaScript(js, in: nil, in: .defaultClient) { [weak self] result in
            guard case .success(let value) = result else {
                Task { @MainActor [weak self] in self?.onFaviconCandidates?(pageURL, []) }
                return
            }
            let rawList = value as? [String] ?? []
            let urls = rawList.compactMap { URL(string: $0, relativeTo: pageURL)?.absoluteURL }
            Task { @MainActor [weak self] in
                self?.onFaviconCandidates?(pageURL, urls)
            }
        }
    }
}

// MARK: - WKUIDelegate

extension BrowserTabWebController: WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let byPerson = newWindowByPerson || self.webView.personAction.take()
        newWindowByPerson = false

        // Regular link clicks opening a new window become a new tab.
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url, BrowserAddress.isWebURL(url) {
            if byPerson { onOpenNewTab?(url) } else if isOnScreen() { onBlockedOpen?(url) }
            return nil
        }
        guard byPerson else {
            if isOnScreen(), let url = navigationAction.request.url, BrowserAddress.isWebURL(url) { onBlockedOpen?(url) }
            return nil
        }

        guard viewIfLoaded?.window != nil, isOnScreen() else { return nil }
        // One window at a time; the last one, closed and still sliding away, does not hold up the next.
        if let nav = popupController?.navigationController, !nav.isBeingDismissed { return nil }

        // Script-opened popups (e.g. OAuth flows needing `window.opener`) open in a modal sheet sharing `configuration`.
        let popup = BrowserPopupController(configuration: configuration)
        popup.onOAuthBlocked = { [weak self] url in
            guard let self else { return }
            self.onOAuthBlocked?(self.lastNormalURL ?? url)
        }
        let nav = UINavigationController(rootViewController: popup)
        nav.modalPresentationStyle = .pageSheet
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let presenter = top
        presenter.whenFree { presenter.present(nav, animated: true) }
        popupController = popup
        return popup.webView
    }

    /// The system's own question, naming the site; never over the chats on behalf of a page out of sight.
    func webView(
        _ webView: WKWebView,
        decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
        initiatedBy frame: WKFrameInfo,
        type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        viewIfLoaded?.window != nil && isOnScreen() ? .prompt : .deny
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            presentDialog(for: frame, message: message, cancel: { continuation.resume() }) { alert, claim in
                alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default) { _ in
                    if claim() { continuation.resume() }
                })
            }
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            presentDialog(for: frame, message: message, cancel: { continuation.resume(returning: false) }) { alert, claim in
                alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel) { _ in
                    if claim() { continuation.resume(returning: false) }
                })
                alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default) { _ in
                    if claim() { continuation.resume(returning: true) }
                })
            }
        }
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo
    ) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            presentDialog(for: frame, message: prompt, cancel: { continuation.resume(returning: nil) }) { alert, claim in
                alert.addTextField { $0.text = defaultText }
                alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel) { _ in
                    if claim() { continuation.resume(returning: nil) }
                })
                alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default) { [weak alert] _ in
                    if claim() { continuation.resume(returning: alert?.textFields?.first?.text) }
                })
            }
        }
    }
}

// MARK: - Scroll-to-Compact Chrome & Gesture Delegate

extension BrowserTabWebController: UIScrollViewDelegate, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if (gestureRecognizer === twoFingerMinimizePan && otherGestureRecognizer === imageLongPress)
            || (gestureRecognizer === imageLongPress && otherGestureRecognizer === twoFingerMinimizePan) {
            return false
        }
        return true
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        lastScrollY = scrollView.contentOffset.y
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let topOffset = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        guard scrollView.contentSize.height > scrollView.bounds.height + 60 else {
            setChromeCompact(false)
            return
        }
        if topOffset <= 12 {
            setChromeCompact(false)
            lastScrollY = scrollView.contentOffset.y
            return
        }
        // Ignore bounce at the very bottom of the page.
        let maxOffset = scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        if scrollView.contentOffset.y >= maxOffset - 16 { return }

        guard scrollView.isDragging || scrollView.isTracking else { return }
        let delta = scrollView.contentOffset.y - lastScrollY
        if delta > 24 && topOffset > 48 {
            setChromeCompact(true)
            lastScrollY = scrollView.contentOffset.y
        } else if delta < -16 {
            setChromeCompact(false)
            lastScrollY = scrollView.contentOffset.y
        }
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        setChromeCompact(false)
        return true
    }
}

/// Modal popup host for `window.open` (OAuth dialogs that require `window.opener` and `window.close()`).
@MainActor
private final class BrowserPopupController: UIViewController, WKUIDelegate, WKNavigationDelegate {
    let webView: WKWebView
    var onOAuthBlocked: ((URL) -> Void)?

    init(configuration: WKWebViewConfiguration) {
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(nibName: nil, bundle: nil)
        webView.uiDelegate = self
        webView.navigationDelegate = self
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .appBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "xmark"),
            style: .plain,
            target: self,
            action: #selector(closeTapped)
        )
        navigationItem.leftBarButtonItem?.accessibilityLabel = Strings.Common.close
        webView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            webView.topAnchor.constraint(equalTo: view.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    @objc private func closeTapped() { dismiss(animated: true) }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" || scheme == "blob" {
            return .allow
        }
        if AppLinks.shows(url) || !BrowserAddress.isWebURL(url) {
            return .cancel
        }
        return .allow
    }

    func webViewDidClose(_ webView: WKWebView) {
        dismiss(animated: true)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        title = BrowserAddress.displayHost(for: webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        title = BrowserAddress.displayHost(for: webView.url)
        if BrowserAddress.isOAuthBlockedURL(webView.url), let url = webView.url {
            onOAuthBlocked?(url)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView.url == nil || title == nil {
            dismiss(animated: true)
        }
    }
}

/// SwiftUI host that swaps live `BrowserTabWebController` children without tearing down active `WKWebView`s.
struct BrowserWebHostView: UIViewControllerRepresentable {
    @ObservedObject var runtime: BrowserRuntime
    let tab: BrowserTab
    var topInset: CGFloat = 0
    var topColor: UIColor = .appBackground
    var bottomInset: CGFloat = 0

    func makeUIViewController(context: Context) -> Container { Container() }

    func updateUIViewController(_ container: Container, context: Context) {
        // The top is the web view's own business (`coverTop`): a page that takes the whole screen ignores the safe area.
        let insets = UIEdgeInsets(top: 0, left: 0, bottom: bottomInset, right: 0)
        if container.additionalSafeAreaInsets != insets {
            container.additionalSafeAreaInsets = insets
        }
        let controller = runtime.controller(for: tab)
        controller.twoFingerMinimizeEnabled = runtime.isPresented && !runtime.isSplitMode
        container.show(controller)
        controller.coverTop(topInset, color: topColor)
    }

    final class Container: UIViewController {
        private weak var current: UIViewController?

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .appBackground
        }

        func show(_ child: UIViewController) {
            guard current !== child else { return }
            if let current {
                current.willMove(toParent: nil)
                current.view.removeFromSuperview()
                current.removeFromParent()
            }
            if child.parent != nil {
                child.willMove(toParent: nil)
                child.view.removeFromSuperview()
                child.removeFromParent()
            }
            addChild(child)
            child.view.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child.view)
            NSLayoutConstraint.activate([
                child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                child.view.topAnchor.constraint(equalTo: view.topAnchor),
                child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            child.didMove(toParent: self)
            current = child
        }
    }
}

/// Weak-callback `WKScriptMessageHandler` wrapper to avoid `WKUserContentController` retain cycles.
private final class WatchScriptMessageProxy: NSObject, WKScriptMessageHandler {
    private let onMessage: @MainActor (Any, WKFrameInfo, WKWebView?) -> Void

    init(onMessage: @escaping @MainActor (Any, WKFrameInfo, WKWebView?) -> Void) {
        self.onMessage = onMessage
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        let frameInfo = message.frameInfo
        let webView = message.webView
        Task { @MainActor [onMessage, weak webView] in
            onMessage(body, frameInfo, webView)
        }
    }
}
