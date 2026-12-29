import Combine
import CryptoKit
import SwiftUI
import UIKit
import WebKit

/// What the app's shell draws of the browser. The shell holds every tab of the app, so it must not be drawn again for a
/// page's loading progress or a title: those change `BrowserRuntime`, never this.
@MainActor
final class BrowserShellState: ObservableObject {
    @Published fileprivate(set) var isPresented = false
    @Published fileprivate(set) var isMinimized = false
    @Published fileprivate(set) var isSplitMode = false
    @Published fileprivate(set) var needsBackgroundWebHost = false
    /// The browser's line in the profile's settings.
    @Published fileprivate(set) var settingsValue = ""
}

/// Coordinates the built-in iOS browser (`BrowserStore`), its account-isolated `WKWebsiteDataStore`,
/// private `.nonPersistent()` tabs, downloads, the LRU pool of live `WKWebView`s, and chat / Files sharing.
@MainActor
final class BrowserRuntime: ObservableObject {
    static let shared = BrowserRuntime()
    let shell = BrowserShellState()

    private(set) var store: BrowserStore?
    private let preferences = UserDefaultsBrowserPreferences()
    private var account: String?
    private var websiteDataStore: WKWebsiteDataStore = .default()
    private var privateDataStore: WKWebsiteDataStore = .nonPersistent()
    private let contentBlocker = BrowserContentBlocker()
    private let suggestionFetcher = BrowserSuggestionFetcher()
    let favicons = BrowserFaviconStore()
    let watch = WatchRoomStore()
    private var downloadCoordinator: BrowserDownloadCoordinator?
    private var faviconCancellable: AnyCancellable?
    private(set) var watchTabID: UUID? {
        didSet {
            roomPage = WatchRoomPage()
            updateProtectedTabs()
        }
    }
    private var roomPage = WatchRoomPage()
    /// The tab opened only for the room: it closes with the person's way out. A page they had open before stays.
    private(set) var tabOpenedForRoom: UUID?

    /// Live `WKWebView` controllers keyed by tab ID (capped at `BrowserStore.maxLiveWebViews`).
    private var liveControllers: [UUID: BrowserTabWebController] = [:]
    /// Frozen WebKit `interactionState` data for evicted tabs.
    private var frozenStates: [UUID: Data] = [:]
    /// Cached snapshots shown in the tabs switcher.
    @Published private(set) var snapshots: [UUID: UIImage] = [:]
    /// Live address-bar suggestions (0 ms local bookmarks/history + debounced remote/demo queries).
    @Published private(set) var suggestions: [BrowserSuggestion] = []

    /// Transient UI state presented by `BrowserSheet`.
    @Published var toast: String?
    @Published var pendingQuote: BrowserQuoteMessage.Formatted?
    @Published var pendingShareURL: URL?
    @Published var pendingShareFile: BrowserDownloadItem?
    @Published var composeShare: BrowserComposeShare?
    @Published var completedDownloadBanner: BrowserDownloadItem?
    @Published var activeImagePrompt: BrowserWebImage?
    @Published var pendingShareImageData: Data?
    @Published var externalSchemePrompt: URL?
    @Published var oauthFallbackURL: URL?
    /// A link a page opened by itself: offered, not followed. Once closed it is not offered over and over.
    @Published var blockedLink: BlockedLink?
    private var blockedLinkLimiter = BrowserPromptLimiter()
    struct BlockedLink: Equatable {
        let url: URL
        let origin: BrowserOrigin?
        let isPrivate: Bool
    }

    func openBlockedLink() {
        guard let link = blockedLink, let store else { return }
        blockedLink = nil
        if AppLinks.shows(link.url) {
            minimize()
            AppLinks.shared.open(link.url)
        } else {
            openTab(url: link.url, origin: link.origin, isPrivate: link.isPrivate, in: store)
        }
    }
    @Published var showingDownloads = false
    @Published var library: BrowserLibrarySection?
    @Published var showingWatchSheet = false
    @Published var showingWatchChatPicker = false
    @Published var isSplitMode = false {
        didSet {
            if oldValue != isSplitMode {
                syncTwoFingerMinimizeEnabled()
                refreshShell()
            }
        }
    }
    @Published var splitFraction: CGFloat = 0.42
    @Published var activeTabHasVideo = false
    @Published var activeTabVideoPlaying = false { didSet { if oldValue != activeTabVideoPlaying { refreshShell() } } }
    @Published var isVideoMuted = false
    @Published var twoFingerMinimizeProgress: CGFloat = 0
    @Published var isChromeCompact = false
    @Published var activePageTopColor: UIColor?

    /// Wired by `AppShell` to jump back to the chat (and message) that opened a browser tab.
    var onReturnToOrigin: ((BrowserOrigin) -> Void)?
    /// Wired by `AppShell` to insert a link or quote into a chat's composer draft (with optional reply).
    var onInsertDraft: ((BrowserOrigin, String) -> Void)?

    private var toastTask: Task<Void, Never>?
    private var downloadBannerTask: Task<Void, Never>?
    private var foregroundObserver: NSObjectProtocol?
    private var memoryObserver: NSObjectProtocol?
    /// The tab whose page colour, video and other readouts are published now.
    private var shownTabID: UUID?
    private var hadPrivateTabs = false
    /// The tabs screen is open on the private ones.
    var showsPrivateTabs = false
    private var privacyCover: UIView?
    private var privacyObservers: [NSObjectProtocol] = []
    /// How far each tab's navigation got with plain HTTP (`BrowserHTTPSFallback`).
    private var httpsFallbacks: [UUID: BrowserHTTPSFallback] = [:]
    private var waitingLoads: [UUID: () -> Void] = [:]
    /// Asking the server before «Watch together» joins or starts a room.
    private var watchAsk: Task<Void, Never>?
    private weak var askingNotice: UIView?
    /// The sheet that asks what to watch, and its way to the screen.
    private var watchStart: WatchStartController?
    private var watchStartTask: Task<Void, Never>?
    /// The invite of a room started there, until the room has opened or has not.
    private var watchInvite: WatchStartInvite?
    /// The chat of the room being entered: the room itself does not name it before it has answered.
    private var watchConversationID: String?
    /// The last visit written down for each tab and the history item of its page: a page that only rewrites its address
    /// stays in the same item.
    private var lastVisits: [UUID: LastVisit] = [:]
    private struct LastVisit {
        weak var item: WKBackForwardListItem?
        let url: URL
    }

    private init() {
        faviconCancellable = favicons.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.watch.handleAppDidBecomeActive()
                self?.store?.reloadIfNeeded()
            }
        }
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.evictIfNeeded(keeping: 1) }
        }
        let center = NotificationCenter.default
        privacyObservers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.store?.saveNow() }
            },
            center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.coverPrivatePage() }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.privacyCover?.removeFromSuperview()
                    self?.privacyCover = nil
                }
            },
        ]
    }

    /// The app switcher's picture does not show a private page. At once and without SwiftUI: iOS takes the picture as the
    /// app leaves.
    private func coverPrivatePage() {
        guard privacyCover == nil, isPresented || isSplitMode, activeTab?.isPrivate == true || showsPrivateTabs,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).compactMap(\.keyWindow).first
        else { return }
        let cover = UIView(frame: window.bounds)
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        cover.backgroundColor = .appBackground
        let icon = UIImageView(image: UIImage(systemName: "eye.slash", withConfiguration: UIImage.SymbolConfiguration(textStyle: .largeTitle)))
        icon.tintColor = .pairxMuted
        icon.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: cover.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: cover.centerYAnchor),
        ])
        cover.accessibilityElementsHidden = true
        window.addSubview(cover)
        privacyCover = cover
    }

    // MARK: - Lifecycle

    func install(account: String, preview: Bool) {
        if self.account == account, let existing = store, existing.preview == preview { return }
        resetTransientState()
        store?.teardown()
        teardownPool()
        downloadCoordinator?.teardown()
        self.account = account
        if !preview { Self.forgetOtherAccounts(than: account) }
        self.websiteDataStore = Self.makeDataStore(for: account, preview: preview)
        self.privateDataStore = .nonPersistent()
        self.favicons.install(account: account, preview: preview)
        self.contentBlocker.onReady = { [weak self] in
            self?.loadWaitingPages()
        }
        self.contentBlocker.prepare(allowRemoteUpdate: !preview)

        let coordinator = BrowserDownloadCoordinator(account: account)
        coordinator.onBegin = { [weak self] fileName, sourceURL in
            self?.store?.beginDownload(fileName: fileName, sourceURL: sourceURL) ?? UUID()
        }
        coordinator.onProgress = { [weak self] id, written, total in
            self?.store?.updateDownload(id, bytesWritten: written, totalBytes: total)
        }
        coordinator.onFinish = { [weak self] id, localURL in
            guard let self else { return }
            self.store?.finishDownload(id, localURL: localURL)
            if let item = self.store?.downloads.first(where: { $0.id == id }) {
                self.showCompletedDownloadBanner(item)
                // The banner has no room over half a screen or over the chats.
                if !self.isPresented { self.showToast(Strings.Browser.downloaded) }
            } else {
                self.showingDownloads = true
            }
        }
        coordinator.onFail = { [weak self] id, message in
            guard let self else { return }
            self.store?.failDownload(id, message: message)
            self.showToast(Strings.Browser.downloadFailed)
        }
        self.downloadCoordinator = coordinator

        let newStore = BrowserStore(account: account, preview: preview, preferences: preferences, restoresTabs: true)
        newStore.onChange = { [weak self] in
            guard let self else { return }
            self.syncPoolWithStore()
            self.syncActiveTabState()
            self.syncTwoFingerMinimizeEnabled()
            self.objectWillChange.send()
            self.refreshShell()
        }
        self.store = newStore
        configureWatchStore(preview: preview)
        objectWillChange.send()
        refreshShell()
    }

    func uninstall(account: String) {
        guard self.account == account else { return }
        let oldStore = websiteDataStore
        let wasPreview = store?.preview == true
        resetTransientState()
        store?.teardown(wipeDisk: true)
        store = nil
        favicons.uninstall(account: account, wipeDisk: true)
        self.account = nil
        teardownPool()
        downloadCoordinator?.teardown()
        downloadCoordinator = nil
        privateDataStore = .nonPersistent()
        if !wasPreview {
            Task { @MainActor in
                await Self.wipe(dataStore: oldStore)
            }
        }
        objectWillChange.send()
        refreshShell()
    }

    /// Everything on screen that belongs to the account being left: its room, prompts, sheets and notices.
    private func resetTransientState() {
        watch.resetForAccountSwitch()
        clearSuggestions()
        watchTabID = nil
        showingWatchSheet = false
        showingWatchChatPicker = false
        isSplitMode = false
        activeTabHasVideo = false
        activeTabVideoPlaying = false
        isVideoMuted = false
        twoFingerMinimizeProgress = 0
        toastTask?.cancel()
        toast = nil
        pendingQuote = nil
        pendingShareURL = nil
        pendingShareFile = nil
        composeShare = nil
        completedDownloadBanner = nil
        downloadBannerTask?.cancel()
        activeImagePrompt = nil
        pendingShareImageData = nil
        externalSchemePrompt = nil
        blockedLink = nil
        askingNotice?.removeFromSuperview()
        closeWatchStart()
        watchInvite = nil
        watchConversationID = nil
        oauthFallbackURL = nil
        showingDownloads = false
        library = nil
        showsPrivateTabs = false
        privacyCover?.removeFromSuperview()
        privacyCover = nil
        isChromeCompact = false
        activePageTopColor = nil
        shownTabID = nil
        hadPrivateTabs = false
        httpsFallbacks.removeAll()
        waitingLoads.removeAll()
        watchAsk?.cancel()
        watchAsk = nil
        lastVisits.removeAll()
    }

    /// Tells the shell only what it draws, and only when it changed. A browser that comes forward or goes away takes the
    /// keyboard with it: it lies over the chats in one window, so iOS would leave the chat's keyboard over the page.
    private func refreshShell() {
        let presented = isPresented
        if shell.isPresented != presented {
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            shell.isPresented = presented
        }
        if shell.isMinimized != isMinimized { shell.isMinimized = isMinimized }
        let split = isSplitMode && activeTab != nil
        if shell.isSplitMode != split { shell.isSplitMode = split }
        if shell.needsBackgroundWebHost != needsBackgroundWebHost { shell.needsBackgroundWebHost = needsBackgroundWebHost }
        // In the split view the room is right above its chat: the chat's own bar does not offer it a second time.
        let roomAbove = isSplitMode && roomPlace == .here ? watch.room?.conversationID : nil
        if watch.statusHiddenFor != roomAbove {
            watch.statusHiddenFor = roomAbove
            NotificationCenter.default.post(name: .pairxWatchStatusChanged, object: nil)
        }
        let settings = BrowserSettingsPage.settingsRowValue
        if shell.settingsValue != settings { shell.settingsValue = settings }
    }

    // MARK: - Preferences & Readouts

    var openLinksInApp: Bool {
        get { store?.openLinksInApp ?? preferences.openLinksInApp }
        set {
            if let store { store.openLinksInApp = newValue }
            else { preferences.openLinksInApp = newValue; objectWillChange.send() }
        }
    }

    var searchEngine: BrowserSearchEngine? {
        get { store?.searchEngine ?? preferences.searchEngine }
        set {
            if let store { store.searchEngine = newValue }
            else { preferences.searchEngine = newValue; objectWillChange.send() }
        }
    }

    var trackingProtectionEnabled: Bool {
        get { store?.trackingProtectionEnabled ?? preferences.trackingProtectionEnabled }
        set {
            if let store { store.trackingProtectionEnabled = newValue }
            else { preferences.trackingProtectionEnabled = newValue; objectWillChange.send() }
            reapplyProtectionToLiveTabs()
        }
    }

    var protectionDisabledHosts: [String] {
        store?.protectionDisabledHosts ?? preferences.protectionDisabledHosts
    }

    func isProtectionActive(for url: URL?, isPrivate: Bool? = nil) -> Bool {
        if let store { return store.isProtectionActive(for: url, isPrivate: isPrivate ?? (activeTab?.isPrivate == true)) }
        guard preferences.trackingProtectionEnabled else { return false }
        guard let host = url?.host else { return true }
        return !preferences.protectionDisabledHosts.contains(BrowserAddress.siteKey(host))
    }

    func toggleProtectionForActiveSite() {
        guard let tab = activeTab, let site = tab.url?.host else { return }
        let host = tab.displayHost
        guard !host.isEmpty else { return }
        let nowActive = store?.toggleProtection(forHost: site, isPrivate: tab.isPrivate) ?? true
        if let controller = liveControllers[tab.id] {
            contentBlocker.apply(to: controller.webView.configuration.userContentController, active: nowActive)
            controller.retryOrReload()
        }
        showToast(nowActive ? Strings.Browser.protectionEnabledToast(host) : Strings.Browser.protectionDisabledToast(host))
    }

    func clearProtectionExceptions() {
        store?.clearProtectionExceptions()
        reapplyProtectionToLiveTabs()
    }

    func cleanURLForSharing(_ url: URL) -> URL {
        store?.cleanURLForSharing(url) ?? url
    }

    var shouldOpenInApp: Bool { store != nil && openLinksInApp }
    var isPresented: Bool { store?.isPresented == true && !isSplitMode }
    var isMinimized: Bool { store?.isMinimized == true && !isSplitMode }
    /// Keeps the live `WKWebView` attached offscreen while minimized so native iOS PiP & Watch audio never stop.
    var needsBackgroundWebHost: Bool {
        isMinimized && activeTab != nil && (activeTabVideoPlaying || roomPlace == .here)
    }
    var tabs: [BrowserTab] { store?.tabs ?? [] }
    /// Whether the tab on screen is the Watch Together room's, or only shows the way to it.
    var roomPlace: BrowserRoomPlace { .of(activeTab, roomTabID: watchTabID, phase: watch.phase) }
    func returnToRoomTab() { if let watchTabID { selectTab(watchTabID) } }
    /// «Open» of the room the person is already in: its tab comes forward. Joining again would tie the room to whatever
    /// tab is on screen, and share that page.
    private func reopenRoom(of conversationID: String) -> Bool {
        guard isInWatchRoom(of: conversationID),
              let watchTabID, tabs.contains(where: { $0.id == watchTabID }) else { return false }
        isSplitMode = false
        selectTab(watchTabID)
        return true
    }
    /// Also while the room is only being entered and has not answered yet.
    func isInWatchRoom(of conversationID: String) -> Bool {
        watch.phase.isActive && (watch.room?.conversationID ?? watchConversationID) == conversationID
    }
    var activeTab: BrowserTab? { store?.activeTab }
    var needsEngineChoice: Bool { store?.needsEngineChoice == true }
    var isPreview: Bool { store?.preview == true }
    var bookmarks: [BrowserBookmark] { store?.bookmarks ?? [] }
    var history: [BrowserHistoryEntry] { store?.history ?? [] }
    var recentHistory: [BrowserHistoryEntry] { Array(history.prefix(6)) }
    var downloads: [BrowserDownloadItem] { store?.downloads ?? [] }
    var activeDownload: BrowserDownloadItem? { downloads.first { $0.status == .inProgress } }
    var isActivePageBookmarked: Bool { store?.isBookmarked(activeTab?.url) == true }
    var canBookmarkActivePage: Bool { isActivePageBookmarked || store?.canBookmark(activeTab?.url) == true }
    var canSaveToZeytFiles: Bool { !isPreview && FilesShared.config() != nil }

    /// Active Watch Together participants currently buffering video playback (excluding reconnecting peers).
    var bufferingParticipants: [WatchParticipant] {
        guard watch.phase == .connected, let participants = watch.room?.participants else { return [] }
        return participants.filter { $0.buffering && !$0.reconnecting }
    }

    /// Other active Watch Together participants currently buffering video playback (excluding local user).
    var watchSyncHasBufferingPeers: [WatchParticipant] {
        bufferingParticipants.filter { $0.userID != watch.myUserID }
    }

    func tabs(isPrivate: Bool) -> [BrowserTab] { store?.tabs(isPrivate: isPrivate) ?? [] }
    func filteredHistory(query: String) -> [BrowserHistoryEntry] { store?.filteredHistory(query: query) ?? [] }

    // MARK: - Entry Points

    /// Opens a web URL inside the built-in browser (or hands it off to the system browser if disabled).
    func open(url: URL, origin: BrowserOrigin? = nil, isPrivate: Bool = false) {
        guard BrowserAddress.isWebURL(url) else {
            UIApplication.shared.open(url)
            return
        }
        if AppLinks.shows(url) {
            AppLinks.shared.open(url)
            return
        }
        guard let store, openLinksInApp else {
            UIApplication.shared.open(url)
            return
        }
        openTab(url: url, origin: origin, isPrivate: isPrivate, in: store)
    }

    private func openTab(url: URL, origin: BrowserOrigin?, isPrivate: Bool, in store: BrowserStore) {
        oauthFallbackURL = nil
        prepareToPresent()
        let cleanURL = store.cleanURLForSharing(url)
        let tab = store.openURL(BrowserAddress.secured(cleanURL), origin: origin, isPrivate: isPrivate)
        // The same link again after an error is another try.
        loadURLIfNeeded(cleanURL, in: tab.id, force: tab.errorMessage != nil)
    }

    /// The browser is about to come forward: the call window and a sheet over the chats (comments, a profile) give way,
    /// or the page would open out of sight behind them.
    private func prepareToPresent() {
        isChromeCompact = false
        twoFingerMinimizeProgress = 0
        minimizeActiveCallIfNeeded()
        guard !shell.isPresented else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let root = scenes.compactMap(\.keyWindow).first?.rootViewController
        // Sheets only: what covers the whole screen (a mandatory update) is not ours to close.
        if let cover = root?.presentedViewController, !cover.isBeingDismissed,
           [.automatic, .pageSheet, .formSheet, .popover].contains(cover.modalPresentationStyle) { root?.dismiss(animated: true) }
    }

    /// Opens `url` quietly in a background regular tab without presenting the browser full-screen.
    func openInBackground(url: URL, origin: BrowserOrigin? = nil) {
        if AppLinks.shows(url) {
            AppLinks.shared.open(url)
            return
        }
        guard let store, openLinksInApp else {
            UIApplication.shared.open(url)
            return
        }
        var fallback = BrowserHTTPSFallback()
        let tab = store.openInBackground(fallback.start(store.cleanURLForSharing(url)), origin: origin)
        if liveControllers[tab.id] == nil { httpsFallbacks[tab.id] = fallback }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Loads `url` into the current tab (used from Start Page, Bookmarks, and History).
    func navigateActiveTab(to url: URL) {
        guard let store else { return }
        oauthFallbackURL = nil
        isChromeCompact = false
        if store.submitAddress(BrowserAddress.secured(url).absoluteString) != nil, let id = store.activeTabID {
            loadURLIfNeeded(url, in: id, force: true)
        }
    }

    /// Searches text from a chat message or selection. Prompts DuckDuckGo vs Google once if not yet chosen.
    func search(_ text: String, origin: BrowserOrigin? = nil, isPrivate: Bool = false) {
        guard let store else { return }
        oauthFallbackURL = nil
        prepareToPresent()
        if let tab = store.search(text, origin: origin, isPrivate: isPrivate), let url = tab.url {
            loadURLIfNeeded(url, in: tab.id)
        }
    }

    func chooseEngine(_ engine: BrowserSearchEngine) {
        guard let store else { return }
        let pendingTabID = store.pendingSearch?.tabID
        if let tab = store.chooseEngine(engine), let url = tab.url {
            loadURLIfNeeded(url, in: tab.id, force: tab.id == pendingTabID)
        }
    }

    func cancelEngineChoice() { store?.cancelEngineChoice() }

    func submitAddress(_ raw: String) {
        guard let store else { return }
        clearSuggestions()
        oauthFallbackURL = nil
        if let url = store.submitAddress(raw), let id = store.activeTabID {
            loadURLIfNeeded(url, in: id, force: true)
        }
    }

    // MARK: - Address Bar Suggestions

    func updateSuggestions(for query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearSuggestions()
            return
        }
        let isPrivate = activeTab?.isPrivate == true
        let localMatches = store?.searchLibrary(query: trimmed, limit: BrowserSuggestionEngine.maxLocalMatches, includingHistory: !isPrivate) ?? []
        suggestionFetcher.update(
            query: trimmed,
            localMatches: localMatches,
            isPrivate: isPrivate,
            preview: isPreview,
            engine: searchEngine
        ) { [weak self] updated in
            guard let self, self.suggestions != updated else { return }
            self.suggestions = updated
        }
    }

    func clearSuggestions() {
        suggestionFetcher.cancel()
        if !suggestions.isEmpty {
            suggestions = []
        }
    }

    func selectSuggestion(_ suggestion: BrowserSuggestion) {
        clearSuggestions()
        switch suggestion.kind {
        case .bookmark(let url, _, _),
             .history(let url, _, _),
             .directURL(let url, _):
            navigateActiveTab(to: url)
        case .webQuery(let query):
            if let engine = searchEngine, let url = engine.searchURL(for: query) {
                navigateActiveTab(to: url)
            } else {
                submitAddress(query)
            }
        }
    }

    func openNewTab(origin: BrowserOrigin? = nil, isPrivate: Bool = false) {
        clearSuggestions()
        oauthFallbackURL = nil
        prepareToPresent()
        captureSnapshotForActiveTab()
        _ = store?.openNewTab(origin: origin, isPrivate: isPrivate)
    }

    func selectTab(_ id: UUID) {
        clearSuggestions()
        oauthFallbackURL = nil
        prepareToPresent()
        captureSnapshotForActiveTab()
        store?.selectTab(id)
    }

    /// Switches to the adjacent tab within the same Regular/Private group (horizontal swipe on address pill).
    @discardableResult
    func selectAdjacentTab(offset: Int) -> Bool {
        guard let active = activeTab else { return false }
        let group = tabs(isPrivate: active.isPrivate)
        guard group.count > 1, let index = group.firstIndex(where: { $0.id == active.id }) else { return false }
        let nextIndex = index + offset
        guard group.indices.contains(nextIndex) else { return false }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        selectTab(group[nextIndex].id)
        return true
    }

    func closeOtherTabs(keeping id: UUID) {
        guard let kept = tabs.first(where: { $0.id == id }) else { return }
        for tab in tabs(isPrivate: kept.isPrivate) where tab.id != id {
            closeTab(tab.id)
        }
    }

    func closeTab(_ id: UUID) {
        removeController(for: id)
        frozenStates.removeValue(forKey: id)
        snapshots.removeValue(forKey: id)
        favicons.removePrivateTab(id)
        store?.closeTab(id)
    }

    func closeTabs(isPrivate: Bool) {
        for tab in tabs(isPrivate: isPrivate) {
            removeController(for: tab.id)
            frozenStates.removeValue(forKey: tab.id)
            snapshots.removeValue(forKey: tab.id)
        }
        store?.closeTabs(isPrivate: isPrivate)
    }

    func closeAllTabs() {
        clearSuggestions()
        isSplitMode = false
        activeTabHasVideo = false
        activeTabVideoPlaying = false
        isVideoMuted = false
        twoFingerMinimizeProgress = 0
        if watch.phase.isActive { leaveWatchRoom() }
        teardownPool()
        oauthFallbackURL = nil
        privateDataStore = .nonPersistent()
        favicons.clearPrivate()
        store?.closeAllTabs()
    }

    func minimize() {
        clearSuggestions()
        isSplitMode = false
        isChromeCompact = false
        twoFingerMinimizeProgress = 0
        captureSnapshotForActiveTab()
        // An empty tab of a room waits for the room's page.
        store?.minimize(droppingEmptyTabs: !watch.phase.isActive)
    }

    func restore() {
        isSplitMode = false
        prepareToPresent()
        store?.restore()
    }

    /// Docks the live browser to the top half of the screen above live Zeyt Messenger (0 reloads).
    func enterSplitMode(openChatOrigin origin: BrowserOrigin? = nil) {
        guard activeTab != nil else { return }
        clearSuggestions()
        isChromeCompact = false
        twoFingerMinimizeProgress = 0
        isSplitMode = true
        minimizeActiveCallIfNeeded()
        store?.minimize()
        if let origin {
            onReturnToOrigin?(origin)
        }
    }

    /// Splits screen with the active Watch Together room's chat right below the synced webpage/video.
    func openWatchChatAlongside() {
        guard let room = watch.room else {
            enterSplitMode(openChatOrigin: activeTab?.origin)
            return
        }
        let origin = BrowserOrigin(conversationID: room.conversationID, conversationName: room.conversationTitle)
        enterSplitMode(openChatOrigin: origin)
    }

    func requestPictureInPicture() {
        activeController()?.requestPictureInPicture()
    }

    func toggleActiveVideoMute() {
        let next = !isVideoMuted
        isVideoMuted = next
        activeController()?.setVideoMuted(next)
    }

    /// Minimizes the full-screen call window when presenting the browser or Watch Together during an active call,
    /// keeping the call alive in the background/capsule without obstructing the browser.
    private func minimizeActiveCallIfNeeded() {
        if let call = CallCenter.shared.store, !call.phase.ended, !call.minimized {
            CallCenter.shared.minimize()
        }
    }

    func expandChrome() {
        isChromeCompact = false
        activeController()?.setChromeCompact(false)
    }

    func openExternal(_ url: URL) {
        UIApplication.shared.open(url)
    }

    func returnToOrigin(_ origin: BrowserOrigin) {
        minimize()
        onReturnToOrigin?(origin)
    }

    // MARK: - Bookmarks & History

    func toggleActiveBookmark() {
        guard let store, let tab = activeTab, let url = tab.url, store.isBookmarked(url) || store.canBookmark(url) else { return }
        let added = store.toggleBookmark(url: url, title: tab.displayTitle)
        showToast(added ? Strings.Browser.bookmarked : Strings.Browser.bookmarkRemoved)
    }

    func removeBookmark(_ id: UUID) { store?.removeBookmark(id) }
    func removeHistoryEntry(_ id: UUID) { store?.removeHistoryEntry(id) }
    func clearHistory() { store?.clearHistory() }

    // MARK: - Downloads & File Actions

    func cancelDownload(_ id: UUID) {
        downloadCoordinator?.cancel(id)
        store?.removeDownload(id)
    }

    func removeDownload(_ id: UUID) {
        if completedDownloadBanner?.id == id { dismissCompletedDownloadBanner() }
        if let local = store?.downloads.first(where: { $0.id == id })?.localURL {
            try? FileManager.default.removeItem(at: local)
        }
        downloadCoordinator?.cancel(id)
        store?.removeDownload(id)
    }

    /// Saves a completed download into Zeyt «Файлы» strictly through the File Provider boundary.
    func saveDownloadToZeytFiles(_ item: BrowserDownloadItem) async {
        guard canSaveToZeytFiles, let localURL = item.localURL else {
            showToast(Strings.Browser.fileSaveFailed)
            return
        }
        let backend = FilesSystemBackend(client: AppSession.shared.client)
        let saved = await backend.add([localURL], to: "")
        showToast(saved > 0 ? Strings.Browser.savedToFiles : Strings.Browser.fileSaveFailed)
    }

    func sendDownloadToChat(_ item: BrowserDownloadItem, target: Conversation?) {
        guard let session = ChatRuntime.shared.session, let localURL = item.localURL else {
            showToast(Strings.Browser.sendFailed)
            return
        }
        Task { @MainActor in
            do {
                // A video of a gigabyte is refused by its size, not read into memory first.
                let size = (try localURL.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0
                guard size <= MediaLimits.mediaBytes else {
                    showToast(Strings.Attach.tooLarge)
                    return
                }
                let data = try await Task.detached(priority: .userInitiated) { try Data(contentsOf: localURL) }.value
                try await session.store.sendBrowserFile(name: item.fileName, data: data, to: target)
                if let target {
                    showToast(Strings.Browser.sentTo(target.name))
                } else {
                    showToast(Strings.Browser.savedToNotes)
                }
            } catch {
                showToast((error as? ChatError)?.message ?? Strings.Browser.sendFailed)
            }
        }
    }

    // MARK: - Active WebView Controls

    func activeController() -> BrowserTabWebController? {
        guard let tab = activeTab else { return nil }
        return controller(for: tab)
    }

    func goBack() {
        forgetFallbackOfActiveTab()
        activeController()?.navigateBack()
    }
    func goForward() {
        forgetFallbackOfActiveTab()
        activeController()?.navigateForward()
    }
    private func forgetFallbackOfActiveTab() { if let id = activeTab?.id { httpsFallbacks.removeValue(forKey: id) } }
    /// Where «Open in system browser» leads: a site without HTTPS opens there by the address it was asked for.
    func addressForSystemBrowser(_ tab: BrowserTab) -> URL? {
        tab.errorMessage != nil ? httpsFallbacks[tab.id]?.original ?? tab.url : tab.url
    }

    func reloadOrStop() {
        guard let controller = activeController(), let tab = activeTab else { return }
        httpsFallbacks[tab.id]?.startAgain()
        if tab.isLoading {
            controller.webView.stopLoading()
        } else if !controller.retryOrReload(), let url = tab.url {
            controller.load(url: url, preview: isPreview, byPerson: true)
        }
    }

    func findOnPage() {
        activeController()?.presentFind()
    }

    // MARK: - Website Data Isolation

    /// Clears cookies, caches, browsing history, and temporary downloads for the browser's dedicated store.
    func clearWebsiteData() async {
        await Self.wipe(dataStore: websiteDataStore)
        privateDataStore = .nonPersistent()
        favicons.clearRegularData()
        favicons.clearPrivate()
        downloadCoordinator?.clearFiles()
        frozenStates.removeAll()
        snapshots.removeAll()
        store?.clearBrowsingData()
        showToast(Strings.Browser.settingsCleared)
    }

    /// Wipes all persisted browser state on disk and in WebKit when a session ends or is refused on cold start.
    func forgetAllLocalData() {
        if let activeAccount = account {
            uninstall(account: activeAccount)
        } else {
            teardownPool()
            downloadCoordinator?.teardown()
            downloadCoordinator = nil
            privateDataStore = .nonPersistent()
            FileBrowserDataStore.clearAll()
            preferences.protectionDisabledHosts = []
        }
        // Remembered until it is empty: the app may be closed before WebKit is done.
        if let identifier = Self.lastDataStoreIdentifier { Self.wipeDataStore(identifier) }
        Self.removeFiles()
    }

    /// Another account was opened here last and left without signing out (its session ended elsewhere): none of its
    /// cookies, history, tabs, icons or downloads stay on the phone.
    private static func forgetOtherAccounts(than account: String) {
        let own = storeIdentifier(for: account)
        defer { lastDataStoreIdentifier = own }
        guard let last = lastDataStoreIdentifier, last != own else { return }
        FileBrowserDataStore.clearAll()
        UserDefaultsBrowserPreferences().protectionDisabledHosts = []
        wipeDataStore(last)
        removeFiles()
    }

    /// The WebKit store opened last: an account's name is not known any more when its session is refused at launch.
    private static var lastDataStoreIdentifier: UUID? {
        get { UserDefaults.standard.string(forKey: "zeyt.browser.data_store").flatMap(UUID.init(uuidString:)) }
        set { UserDefaults.standard.set(newValue?.uuidString, forKey: "zeyt.browser.data_store") }
    }

    private static func wipeDataStore(_ identifier: UUID) {
        Task { @MainActor in
            if #available(iOS 17.0, *) {
                await wipe(dataStore: WKWebsiteDataStore(forIdentifier: identifier))
            } else {
                await wipe(dataStore: .default())
            }
            // Not when somebody has signed in meanwhile: then it is their store that is remembered.
            if shared.account == nil, lastDataStoreIdentifier == identifier { lastDataStoreIdentifier = nil }
        }
    }

    private static func removeFiles() {
        let fm = FileManager.default
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? fm.removeItem(at: docs.appendingPathComponent("ZeytBrowser", isDirectory: true))
        }
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? fm.removeItem(at: caches.appendingPathComponent("ZeytBrowser", isDirectory: true))
        }
        for name in (try? fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path)) ?? [] where name.hasPrefix("zeyt-browser-") || name.hasPrefix("zeyt-img-") {
            try? fm.removeItem(at: fm.temporaryDirectory.appendingPathComponent(name))
        }
    }

    func favicon(for tab: BrowserTab) -> UIImage? {
        favicons.icon(for: tab)
    }

    func favicon(forHost host: String) -> UIImage? {
        favicons.icon(forHost: host)
    }

    func prefetchFavicons(for urls: [URL]) {
        for url in urls {
            favicons.prefetchIfNeeded(for: url)
        }
    }

    func searchLibrary(query: String, limit: Int = 3) -> [BrowserLibraryMatch] {
        store?.searchLibrary(query: query, limit: limit) ?? []
    }

    /// Whether the currently open chat allows inserting the active browser tab's URL.
    var canInsertActiveTabInCurrentChat: Bool {
        guard let url = activeTab?.url, BrowserAddress.isWebURL(url),
              let session = ChatRuntime.shared.session,
              session.store.active,
              let current = session.store.selected else {
            return false
        }
        return session.store.canSendBrowserMessage(to: current)
    }

    /// Inserts the active tab's cleaned URL into the currently open chat's composer draft.
    @discardableResult
    func insertActiveTabInCurrentChat() -> Bool {
        guard let tab = activeTab, let url = tab.url, BrowserAddress.isWebURL(url),
              let session = ChatRuntime.shared.session,
              let current = session.store.selected,
              session.store.canSendBrowserMessage(to: current) else {
            return false
        }
        let cleaned = cleanURLForSharing(url)
        let replyID = (tab.origin?.conversationID == current.id) ? tab.origin?.messageID : nil
        session.store.insertBrowserDraft(cleaned.absoluteString, replyToID: replyID, in: current.id)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        return true
    }

    /// Creates a persistent data store scoped to `account` (iOS 17+), completely separate from `PairxApps`.
    private static func makeDataStore(for account: String, preview: Bool) -> WKWebsiteDataStore {
        if preview { return .nonPersistent() }
        if #available(iOS 17.0, *) {
            return WKWebsiteDataStore(forIdentifier: Self.storeIdentifier(for: account))
        }
        return .default()
    }

    /// Deterministic UUIDv5-like identifier derived from the account ID and app instance.
    private static func storeIdentifier(for account: String) -> UUID {
        let seed = "zeyt.browser.\(Brand.instance).\(account)"
        var bytes = Array(SHA256.hash(data: Data(seed.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    private static func wipe(dataStore: WKWebsiteDataStore) async {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        await dataStore.removeData(ofTypes: types, modifiedSince: .distantPast)
    }

    /// Safari-like User-Agent suffix matching the current iOS version so OAuth and modern sites work cleanly.
    static func safariApplicationName() -> String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "Version/\(version.majorVersion).\(version.minorVersion) Mobile/15E148 Safari/604.1"
    }

    // MARK: - Live WKWebView Pool

    /// The tab's live page, made when there is none: as it was left (`interactionState`) and then at `url`, or at the
    /// tab's own address. The address is loaded once, here: the caller loads only into a page that was live already.
    func controller(for tab: BrowserTab, opening url: URL? = nil, byPerson: Bool = false) -> BrowserTabWebController {
        if let existing = liveControllers[tab.id] {
            return existing
        }
        let (configuration, bridgeToken) = makeWebViewConfiguration(isPrivate: tab.isPrivate, initialURL: url ?? tab.url)
        let controller = BrowserTabWebController(
            tabID: tab.id,
            configuration: configuration,
            preview: isPreview,
            handlerToken: bridgeToken
        )
        wireCallbacks(controller, tabID: tab.id, isPrivate: tab.isPrivate)
        liveControllers[tab.id] = controller

        let frozen = frozenStates.removeValue(forKey: tab.id)
        whenProtected(tab.id, url ?? tab.url) { [weak self, weak controller] in
            guard let self, let controller else { return }
            if let frozen { controller.webView.interactionState = frozen }
            // A state WebKit does not take back leaves the page empty: the address is loaded instead.
            let restored = controller.webView.backForwardList.currentItem != nil
            if let target = url ?? (restored ? nil : tab.url) {
                controller.load(url: target, preview: self.isPreview, byPerson: byPerson)
            }
        }
        evictIfNeeded()
        return controller
    }

    private func makeWebViewConfiguration(isPrivate: Bool, initialURL: URL? = nil) -> (WKWebViewConfiguration, String) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = isPrivate ? privateDataStore : websiteDataStore
        configuration.applicationNameForUserAgent = Self.safariApplicationName()
        configuration.allowsInlineMediaPlayback = true
        configuration.allowsPictureInPictureMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.isFraudulentWebsiteWarningEnabled = true
        // WebKit would drop a new window silently when the site asked its server for too long after a tap. They all come to
        // `createWebViewWith`, which lets one through for each tap and offers the others.
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        let bridgeToken = UUID().uuidString
        let bridgeScript = BrowserTabWebController.makeVideoBridgeUserScript(handlerToken: bridgeToken)
        configuration.userContentController.addUserScript(bridgeScript)
        contentBlocker.apply(to: configuration.userContentController, active: isProtectionActive(for: initialURL, isPrivate: isPrivate))
        return (configuration, bridgeToken)
    }

    private func reapplyProtectionToLiveTabs() {
        for (id, controller) in liveControllers {
            let tab = store?.tabs.first(where: { $0.id == id })
            let tabURL = controller.webView.url ?? tab?.url
            contentBlocker.apply(
                to: controller.webView.configuration.userContentController,
                active: isProtectionActive(for: tabURL, isPrivate: tab?.isPrivate == true)
            )
        }
    }

    private func wireCallbacks(_ controller: BrowserTabWebController, tabID: UUID, isPrivate: Bool) {
        controller.onStateChange = { [weak self] state in
            guard let self, !self.retryOverHTTPS(state, tabID: tabID) else { return }
            self.store?.updateTab(
                tabID,
                url: state.url,
                // The page still loaded under an error screen has another address and another name.
                title: state.errorMessage == nil ? state.title : nil,
                canGoBack: state.canGoBack,
                canGoForward: state.canGoForward,
                isLoading: state.isLoading,
                // WebKit reports every thousandth; the bar is drawn for every fiftieth.
                progress: (state.progress * 50).rounded(.up) / 50,
                isSecure: state.isSecure,
                errorMessage: state.errorMessage.map { self.httpsFallbacks[tabID]?.message($0, code: state.errorCode) ?? $0 }
            )
            if state.errorMessage == nil, let url = state.url, let title = state.title {
                self.store?.updateVisitTitle(url: url, title: title, isPrivate: isPrivate)
            }
        }
        controller.isOnScreen = { [weak self] in
            guard let self else { return false }
            return self.activeTab?.id == tabID && (self.isPresented || self.isSplitMode)
        }
        controller.onOpenNewTab = { [weak self] url in
            guard let self, let store = self.store else { return }
            // Stays in the browser whatever the setting for links from chats says, private above all.
            let origin = store.tabs.first(where: { $0.id == tabID })?.origin
            self.openTab(url: url, origin: origin, isPrivate: isPrivate, in: store)
        }
        controller.onBlockedOpen = { [weak self] url in
            guard let self, self.blockedLink == nil, self.blockedLinkLimiter.allow() else { return }
            self.blockedLink = BlockedLink(url: url, origin: self.store?.tabs.first(where: { $0.id == tabID })?.origin, isPrivate: isPrivate)
        }
        controller.onAppLink = { [weak self] url in
            self?.minimize()
            AppLinks.shared.open(url)
        }
        controller.onExternalScheme = { [weak self] url in
            // One question at a time: the next one does not change what the person is about to answer.
            guard let self, self.externalSchemePrompt == nil else { return }
            self.externalSchemePrompt = url
        }
        controller.onOAuthBlocked = { [weak self] url in
            guard let self, self.activeTab?.id == tabID else { return }
            self.oauthFallbackURL = url
        }
        controller.onQuoteSelected = { [weak self] quote in
            guard let self else { return }
            let tab = self.store?.tabs.first(where: { $0.id == tabID })
            if let origin = tab?.origin, let url = tab?.url {
                // Entity lengths count UTF-16 units, not characters.
                let rawQuote = quote.entities.first.map { (quote.text as NSString).substring(to: $0.length) } ?? quote.text
                self.composeShare = BrowserComposeShare(
                    url: self.cleanURLForSharing(url),
                    title: tab?.displayTitle ?? "",
                    quote: rawQuote,
                    origin: origin
                )
            } else {
                self.pendingQuote = quote
            }
        }
        controller.onMainFrameCommit = { [weak self] url in
            self?.httpsFallbacks[tabID, default: BrowserHTTPSFallback()].committed(url)
        }
        controller.onPersonNavigation = { [weak self] in
            self?.httpsFallbacks[tabID]?.personNavigated()
        }
        controller.onPageVisited = { [weak self] url, title in
            self?.recordVisit(url: url, title: title, tabID: tabID, isPrivate: isPrivate)
        }
        controller.onAddressChange = { [weak self] url, byPerson in
            self?.roomTabMoved(tabID: tabID, to: url, byPerson: byPerson)
        }
        controller.onMainFrameURLChange = { [weak self] url, title in
            // Sites that change pages without loading them (YouTube) never finish another load: recorded here as well.
            self?.recordVisit(url: url, title: title, tabID: tabID, isPrivate: isPrivate)
            self?.handleWatchPageVisited(tabID: tabID, isPrivate: isPrivate, url: url, title: title)
        }
        controller.onDownloadStarted = { [weak self] download in
            self?.downloadCoordinator?.attach(download)
        }
        controller.onChromeCompactChange = { [weak self] compact in
            guard let self, self.activeTab?.id == tabID else { return }
            if self.isChromeCompact != compact { self.isChromeCompact = compact }
        }
        controller.onImageLongPress = { [weak self] image in
            self?.activeImagePrompt = image
        }
        controller.onPageColorChange = { [weak self] color in
            guard let self, self.activeTab?.id == tabID else { return }
            self.activePageTopColor = color
        }
        controller.onSnapshotReady = { [weak self] image in
            guard let self, self.tabs.contains(where: { $0.id == tabID }) else { return }
            self.snapshots[tabID] = image
        }
        controller.onWillNavigateMainFrame = { [weak self, weak controller] url in
            guard let self, let controller else { return }
            self.contentBlocker.apply(
                to: controller.webView.configuration.userContentController,
                active: self.isProtectionActive(for: url, isPrivate: isPrivate)
            )
        }
        controller.onFaviconCandidates = { [weak self] pageURL, candidates in
            self?.favicons.ingest(candidates: candidates, pageURL: pageURL, tabID: tabID, isPrivate: isPrivate)
        }
        controller.watchServerTimeProvider = { [weak self] in
            self?.watch.estimatedServerTimeMs ?? Int64((Date().timeIntervalSince1970 * 1_000).rounded())
        }
        controller.onWatchVideoEvent = { [weak self] status, posMs, rate, mediaID in
            guard let self, self.watchTabID == tabID, !isPrivate else { return }
            self.watch.sendPlayback(status: status, positionMs: posMs, rate: rate, mediaID: mediaID)
        }
        controller.onWatchVideoState = { [weak self] status, posMs, rate, mediaID in
            guard let self, self.watchTabID == tabID, !isPrivate else { return false }
            return self.watch.announcePlayback(status: status, positionMs: posMs, rate: rate, mediaID: mediaID)
        }
        controller.onWatchBufferingChange = { [weak self] isBuffering in
            guard let self, self.watchTabID == tabID, !isPrivate, self.watch.phase == .connected else { return }
            self.watch.sendBuffering(isBuffering)
        }
        controller.onVideoPresenceChange = { [weak self] hasVideo, isPlaying in
            guard let self else { return }
            self.updateProtectedTabs()
            guard self.activeTab?.id == tabID else { return }
            self.activeTabHasVideo = hasVideo
            self.activeTabVideoPlaying = isPlaying
        }
        controller.onVideoMuteChange = { [weak self] isMuted in
            guard let self, self.activeTab?.id == tabID else { return }
            if self.isVideoMuted != isMuted { self.isVideoMuted = isMuted }
        }
        controller.onTwoFingerMinimizeProgress = { [weak self] progress in
            guard let self, self.activeTab?.id == tabID, self.isPresented else { return }
            if self.twoFingerMinimizeProgress != progress {
                self.twoFingerMinimizeProgress = progress
            }
        }
        controller.onTwoFingerMinimizeCommit = { [weak self] in
            guard let self, self.activeTab?.id == tabID, self.isPresented else { return }
            self.twoFingerMinimizeProgress = 0
            self.minimize()
        }
        controller.twoFingerMinimizeEnabled = isPresented && !isSplitMode
        controller.setWatchSyncEnabled(showsRoom(tabID, isPrivate: isPrivate))
    }

    private func syncTwoFingerMinimizeEnabled() {
        let enabled = isPresented && !isSplitMode
        for controller in liveControllers.values {
            controller.twoFingerMinimizeEnabled = enabled
        }
    }

    private func loadURLIfNeeded(_ url: URL, in tabID: UUID, force: Bool = false, byPerson: Bool = true) {
        guard let tab = store?.tabs.first(where: { $0.id == tabID }) else { return }
        // A load the person started: plain HTTP gets its one try over HTTPS back.
        let url = httpsFallbacks[tabID, default: BrowserHTTPSFallback()].start(url)
        guard let controller = liveControllers[tabID] else {
            _ = self.controller(for: tab, opening: force || tab.url != url ? url : nil, byPerson: byPerson)
            return
        }
        if force || controller.webView.url != url {
            whenProtected(tabID, url) { [weak self, weak controller] in
                guard let self else { return }
                controller?.load(url: url, preview: self.isPreview, byPerson: byPerson)
            }
        }
    }

    /// A page is loaded with the ad and tracker list in place. The list is there a moment after the app starts; a page
    /// opened in that moment waits for it (`loadWaitingPages`). Of several loads of one tab only the last is of use.
    private func whenProtected(_ tabID: UUID, _ url: URL?, load: @escaping () -> Void) {
        let isPrivate = store?.tabs.first { $0.id == tabID }?.isPrivate == true
        guard !contentBlocker.isSettled, isProtectionActive(for: url, isPrivate: isPrivate) else {
            waitingLoads.removeValue(forKey: tabID)
            load()
            return
        }
        if waitingLoads.isEmpty {
            // WebKit did not answer at all: better an unprotected page than a browser that opens nothing.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                self?.loadWaitingPages()
            }
        }
        waitingLoads[tabID] = load
    }

    private func loadWaitingPages() {
        reapplyProtectionToLiveTabs()
        let loads = waitingLoads.values
        waitingLoads.removeAll()
        loads.forEach { $0() }
    }

    /// A page or a redirect led to plain HTTP, which iOS does not load: asked over HTTPS instead of showing the error.
    private func retryOverHTTPS(_ state: BrowserWebState, tabID: UUID) -> Bool {
        guard state.errorMessage != nil, let url = state.url, let controller = liveControllers[tabID],
              let secured = httpsFallbacks[tabID, default: BrowserHTTPSFallback()].retry(after: url, method: state.failedMethod) else { return false }
        controller.load(url: secured, preview: isPreview, byPerson: controller.navigationByPerson)
        return true
    }

    private func recordVisit(url: URL, title: String, tabID: UUID, isPrivate: Bool) {
        guard !isPrivate else { return }
        let item = liveControllers[tabID]?.webView.backForwardList.currentItem
        let last = lastVisits[tabID]
        store?.recordVisit(url: url, title: title, isPrivate: isPrivate, replacing: item != nil && last?.item === item ? last?.url : nil)
        lastVisits[tabID] = LastVisit(item: item, url: url)
    }

    private func syncPoolWithStore() {
        let validIDs = Set(tabs.map(\.id))
        for id in Array(liveControllers.keys) where !validIDs.contains(id) {
            removeController(for: id)
        }
        for id in Array(frozenStates.keys) where !validIDs.contains(id) {
            frozenStates.removeValue(forKey: id)
        }
        for id in Array(snapshots.keys) where !validIDs.contains(id) {
            snapshots.removeValue(forKey: id)
        }
        for id in Array(httpsFallbacks.keys) where !validIDs.contains(id) {
            httpsFallbacks.removeValue(forKey: id)
        }
        for id in Array(waitingLoads.keys) where !validIDs.contains(id) {
            waitingLoads.removeValue(forKey: id)
        }
        for id in Array(lastVisits.keys) where !validIDs.contains(id) {
            lastVisits.removeValue(forKey: id)
        }
        // The last private tab takes the private cookies and icons with it, however it was closed.
        let hasPrivateTabs = tabs.contains(where: \.isPrivate)
        if hadPrivateTabs, !hasPrivateTabs {
            privateDataStore = .nonPersistent()
            favicons.clearPrivate()
        }
        hadPrivateTabs = hasPrivateTabs
        if isSplitMode, validIDs.isEmpty { isSplitMode = false }
        evictIfNeeded()
        // The tab of the room was closed: the person left it. Kept, the next page of the room would open a tab by itself.
        if let watchTabID, !validIDs.contains(watchTabID), watch.phase.isActive { leaveWatchRoom() }
    }

    /// The page colour, video and mute buttons always belong to the tab on screen, whichever way it got there.
    private func syncActiveTabState() {
        let id = activeTab?.id
        guard shownTabID != id else { return }
        shownTabID = id
        let controller = id.flatMap { liveControllers[$0] }
        activePageTopColor = controller.flatMap { $0.webView.themeColor ?? $0.webView.underPageBackgroundColor }
        activeTabHasVideo = controller?.hasVideoOnPage ?? false
        activeTabVideoPlaying = controller?.isVideoPlaying ?? false
        isVideoMuted = controller?.isVideoMuted ?? false
        isChromeCompact = false
        externalSchemePrompt = nil
        blockedLink = nil
    }

    private func updateProtectedTabs() {
        var kept = Set(liveControllers.filter(\.value.isVideoPlaying).keys)
        if let watchTabID, watch.phase.isActive { kept.insert(watchTabID) }
        store?.protectedTabIDs = kept
    }

    private func evictIfNeeded(keeping limit: Int = BrowserStore.maxLiveWebViews) {
        guard let store else { return }
        updateProtectedTabs()
        let candidates = store.evictionCandidates(liveIDs: Set(liveControllers.keys), keeping: limit)
        for id in candidates {
            guard let controller = liveControllers.removeValue(forKey: id) else { continue }
            // Without a page in its list there is nothing to freeze: the tab's address is loaded when it is opened again.
            if controller.webView.backForwardList.currentItem != nil, let data = controller.webView.interactionState as? Data {
                frozenStates[id] = data
            }
            controller.captureSnapshot { [weak self] image in
                guard let self, let image, self.tabs.contains(where: { $0.id == id }) else { return }
                self.snapshots[id] = image
            }
            contentBlocker.forget(controller.webView.configuration.userContentController)
            controller.teardown()
        }
    }

    func captureSnapshotForActiveTab() {
        guard let id = activeTab?.id, let controller = liveControllers[id] else { return }
        controller.captureSnapshot { [weak self] image in
            guard let self, let image, self.tabs.contains(where: { $0.id == id }) else { return }
            self.snapshots[id] = image
        }
    }

    private func removeController(for id: UUID) {
        if let controller = liveControllers.removeValue(forKey: id) {
            contentBlocker.forget(controller.webView.configuration.userContentController)
            controller.teardown()
        }
    }

    private func teardownPool() {
        for controller in liveControllers.values {
            contentBlocker.forget(controller.webView.configuration.userContentController)
            controller.teardown()
        }
        liveControllers.removeAll()
        frozenStates.removeAll()
        snapshots.removeAll()
    }

    // MARK: - Chat & Notes Sharing

    func copyLink(_ url: URL) {
        UIPasteboard.general.string = cleanURLForSharing(url).absoluteString
        showToast(Strings.Browser.linkCopied)
    }

    func saveToNotes(_ url: URL, title: String? = nil) {
        let cleaned = cleanURLForSharing(url)
        let noteText = BrowserShareMessage.formatNote(title: title, url: cleaned)
        sendToChat(text: noteText, entities: [], replyToID: nil, target: nil, notesLabel: true)
    }

    func presentReplySheet(url: URL, title: String, quote: String? = nil, origin: BrowserOrigin) {
        composeShare = BrowserComposeShare(
            url: cleanURLForSharing(url),
            title: title,
            quote: quote,
            origin: origin
        )
    }

    func insertIntoDraft(url: URL, quote: String? = nil, comment: String = "", origin: BrowserOrigin) {
        let cleaned = cleanURLForSharing(url)
        let text: String
        if let quote, let formatted = BrowserQuoteMessage.format(quote: quote, url: cleaned, comment: comment) {
            text = formatted.text
        } else {
            text = BrowserShareMessage.formatLink(url: cleaned, comment: comment)
        }
        minimize()
        onInsertDraft?(origin, text)
    }

    func sendComposeShare(_ share: BrowserComposeShare, comment: String) {
        let cleaned = cleanURLForSharing(share.url)
        let target: Conversation? = share.origin.flatMap { origin in
            ChatRuntime.shared.session?.store.conversations.first(where: { $0.id == origin.conversationID })
        }
        let replyToID = (target != nil) ? share.origin?.messageID : nil

        if let quote = share.quote,
           let formatted = BrowserQuoteMessage.format(quote: quote, url: cleaned, comment: comment) {
            if let target {
                sendToChat(text: formatted.text, entities: formatted.entities, replyToID: replyToID, target: target, notesLabel: false)
            } else {
                pendingQuote = formatted
            }
        } else {
            let text = BrowserShareMessage.formatLink(url: cleaned, comment: comment)
            if let target {
                sendToChat(text: text, entities: [], replyToID: replyToID, target: target, notesLabel: false)
            } else {
                pendingShareURL = cleaned
            }
        }
    }

    func sendToOrigin(_ url: URL, title: String = "", origin: BrowserOrigin) {
        presentReplySheet(url: url, title: title, origin: origin)
    }

    func sendToChat(text: String, entities: [TextEntity], replyToID: String? = nil, target: Conversation?, notesLabel: Bool = false) {
        guard let session = ChatRuntime.shared.session else {
            showToast(Strings.Browser.sendFailed)
            return
        }
        Task { @MainActor in
            do {
                try await session.store.sendBrowserMessage(text, entities: entities, replyToID: replyToID, to: target)
                if target == nil || notesLabel {
                    showToast(Strings.Browser.savedToNotes)
                } else if let target {
                    showToast(Strings.Browser.sentTo(target.name))
                }
            } catch {
                showToast((error as? ChatError)?.message ?? Strings.Browser.sendFailed)
            }
        }
    }

    func dismissCompletedDownloadBanner() {
        downloadBannerTask?.cancel()
        completedDownloadBanner = nil
    }

    private func showCompletedDownloadBanner(_ item: BrowserDownloadItem) {
        downloadBannerTask?.cancel()
        completedDownloadBanner = item
        downloadBannerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            if self?.completedDownloadBanner?.id == item.id {
                self?.completedDownloadBanner = nil
            }
        }
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            if self?.toast == message { self?.toast = nil }
        }
    }

    // MARK: - Web Page Image Actions

    func saveWebImageToPhotos(_ webImage: BrowserWebImage) {
        Task { @MainActor in
            guard let data = await webImage.loadData() else {
                showToast(Strings.Chat.photoLoadFailed)
                return
            }
            let notice = PhotoExport.notice(for: await PhotoExport.save(data))
            showToast(notice.text)
        }
    }

    func copyWebImage(_ webImage: BrowserWebImage) {
        Task { @MainActor in
            guard let data = await webImage.loadData() else {
                showToast(Strings.Chat.photoLoadFailed)
                return
            }
            PhotoExport.copy(data)
            showToast(Strings.Browser.imageCopied)
        }
    }

    func saveWebImageToZeytFiles(_ webImage: BrowserWebImage) {
        Task { @MainActor in
            guard canSaveToZeytFiles, let data = await webImage.loadData() else {
                showToast(Strings.Browser.fileSaveFailed)
                return
            }
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("zeyt-img-\(UUID().uuidString.prefix(8)).\(webImage.suggestedExtension)")
            do {
                try data.write(to: temp, options: .atomic)
                defer { try? FileManager.default.removeItem(at: temp) }
                let saved = await FilesSystemBackend(client: AppSession.shared.client).add([temp], to: "")
                showToast(saved > 0 ? Strings.Browser.savedToFiles : Strings.Browser.fileSaveFailed)
            } catch {
                showToast(Strings.Browser.fileSaveFailed)
            }
        }
    }

    func prepareWebImageForChat(_ webImage: BrowserWebImage) {
        Task { @MainActor in
            guard let data = await webImage.loadData(),
                  let jpeg = await Task.detached(priority: .userInitiated, operation: { Self.encodeForChatPhoto(data) }).value else {
                showToast(Strings.Chat.photoLoadFailed)
                return
            }
            pendingShareImageData = jpeg
        }
    }

    func sendPreparedImageToChat(_ jpegData: Data, target: Conversation?) {
        guard let session = ChatRuntime.shared.session else {
            showToast(Strings.Browser.sendFailed)
            return
        }
        Task { @MainActor in
            do {
                try await session.store.sendBrowserPhoto(jpegData: jpegData, to: target)
                if let target {
                    showToast(Strings.Browser.sentTo(target.name))
                } else {
                    showToast(Strings.Browser.savedToNotes)
                }
            } catch {
                showToast((error as? ChatError)?.message ?? Strings.Browser.sendFailed)
            }
        }
    }

    private nonisolated static func encodeForChatPhoto(_ raw: Data) -> Data? {
        if MediaValidation.isJPEG(raw), raw.count <= MediaLimits.photoBytes { return raw }
        guard let image = UIImage(data: raw) else { return nil }
        return PhotoPreparer.jpeg(image) ?? image.jpegData(compressionQuality: 0.82)
    }

    // MARK: - Watch Together Rooms

    private func configureWatchStore(preview: Bool) {
        watch.configure(preview: preview) {
            guard let bridge = ChatRuntime.shared.session?.bridge else {
                throw ChatError.ticket(code: 503, message: Strings.Browser.watchErrorUnavailable)
            }
            return try await bridge.ticket()
        }
        watch.onChange = { [weak self] in
            guard let self else { return }
            if self.watch.phase == .idle {
                if let tabID = self.watchTabID {
                    self.liveControllers[tabID]?.clearPendingWatchPlayback()
                }
            }
            self.settleWatchInvite()
            self.updateProtectedTabs()
            self.syncWatchVideoBridges()
            self.objectWillChange.send()
            self.refreshShell()
            NotificationCenter.default.post(name: .pairxWatchStatusChanged, object: nil)
        }
        watch.onRemoteNavigate = { [weak self] url, _ in
            guard let self else { return }
            self.applyRemoteWatchNavigation(url)
        }
        watch.onRemotePlayback = { [weak self] playback in
            guard let self, let tabID = self.watchTabID else { return }
            let controller: BrowserTabWebController?
            if let existing = self.liveControllers[tabID] {
                controller = existing
            } else if let tab = self.store?.tabs.first(where: { $0.id == tabID && !$0.isPrivate }) {
                controller = self.controller(for: tab)
            } else {
                controller = nil
            }
            guard let controller else { return }
            // On a page of the person's own the bridge is off, and this does nothing.
            controller.applyRemoteWatchPlayback(playback)
        }
        // Said once for a person's own command; `onRemotePlayback` also repeats it after a reconnect.
        watch.onPlaybackChangedBy = { [weak self] name, playback in
            self?.showToast(playback.isPlaying ? Strings.Browser.watchPlayingBy(name) : Strings.Browser.watchPausedBy(name))
        }
        watch.onNotice = { [weak self] message in
            self?.showToast(message)
        }
    }

    /// Joins an existing Watch Together room from an invite link without leaking any currently open tab's URL/title.
    func joinWatchRoomFromLink(conversationID: String, conversationTitle: String) {
        guard let store, !reopenRoom(of: conversationID) else { return }
        oauthFallbackURL = nil
        prepareToPresent()

        let origin = BrowserOrigin(conversationID: conversationID, conversationName: conversationTitle)
        let targetTab = store.openNewTab(origin: origin, isPrivate: false)
        watchTabID = targetTab.id
        tabOpenedForRoom = targetTab.id
        watchConversationID = conversationID
        watchInvite = nil
        store.restore()
        nameDemoPeer(in: conversationID)
        watch.joinOrStart(
            conversationID: conversationID,
            conversationTitle: conversationTitle,
            initialURL: nil,
            initialTitle: ""
        )
        syncWatchVideoBridges()
    }

    /// «Watch together» in a chat: says what it is and asks what to watch. Nothing starts, and nobody sees anything,
    /// before the person confirms there. A room they are already in just comes forward.
    func openWatchStart(conversationID: String, conversationTitle: String) {
        guard store != nil, !reopenRoom(of: conversationID) else { return }
        // A second tap while the sheet is there; one while it slides away opens it again.
        if let sheet = watchStart, sheet.viewIfLoaded?.window != nil, !sheet.isBeingDismissed { return }
        closeWatchStart()
        watchAsk?.cancel()
        watchAsk = nil
        askingNotice?.removeFromSuperview()
        showingWatchChatPicker = false

        let chat = ChatRuntime.shared.session?.store.conversations.first { $0.id == conversationID }
        let model = WatchStartModel(runtime: self, conversationTitle: conversationTitle, isGroup: chat?.isGroup == true) { [weak self] in
            await self?.watch.askStatus(for: conversationID, timeout: 8) ?? .unknown
        }
        if watch.phase.isActive { model.leavesChat = watch.room?.conversationTitle ?? "" }
        let sheet = WatchStartController(model: model, favicons: favicons)
        model.onConfirm = { [weak self] page in
            self?.finishWatchStart(sheet: sheet) { runtime in
                if let page {
                    runtime.startWatchRoom(conversationID: conversationID, conversationTitle: conversationTitle, page: page)
                } else {
                    runtime.joinWatchRoomFromLink(conversationID: conversationID, conversationTitle: conversationTitle)
                }
            }
        }
        model.onCancel = { [weak self, weak sheet] in
            if let self, self.watchStart === sheet { self.watchStart = nil }
        }
        watchStart = sheet
        watchStartTask = Task { @MainActor [weak self] in
            // The tap came from a menu or from the choice of a chat, which are closing now: a sheet presented by a
            // screen that goes away goes with it. Shown once the top screen has stood still for a moment.
            var last: UIViewController?
            for _ in 0..<40 {
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard !Task.isCancelled else { return }
                let top = Self.settledTopController()
                if let top, top === last {
                    top.present(sheet, animated: true)
                    return
                }
                last = top
            }
            if self?.watchStart === sheet { self?.closeWatchStart() }
        }
    }

    /// The browser comes forward in the sheet's place, so the sheet goes first.
    private func finishWatchStart(sheet: WatchStartController, then: @escaping (BrowserRuntime) -> Void) {
        watchStartTask?.cancel()
        watchStartTask = Task { @MainActor [weak self] in
            // The choice of a search engine lies over the sheet and may still be closing.
            for _ in 0..<20 where sheet.presentedViewController != nil {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard !Task.isCancelled, let self, self.watchStart === sheet else { return }
            guard let presenter = sheet.presentingViewController, !sheet.isBeingDismissed else {
                self.watchStart = nil
                return
            }
            presenter.dismiss(animated: true) { [weak self] in
                guard let self, self.watchStart === sheet else { return }
                self.watchStart = nil
                then(self)
            }
        }
    }

    private func closeWatchStart() {
        watchStartTask?.cancel()
        watchStartTask = nil
        guard let sheet = watchStart else { return }
        watchStart = nil
        sheet.model.close()
        // On its way out already: told once more, its presenter would close itself.
        guard !sheet.isBeingDismissed else { return }
        sheet.presentingViewController?.dismiss(animated: true)
    }

    /// The screen on top, or `nil` while one of them is still coming or going.
    private static func settledTopController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard var top = scenes.compactMap(\.keyWindow).first?.rootViewController else { return nil }
        while let next = top.presentedViewController {
            if next.isBeingPresented || next.isBeingDismissed { return nil }
            top = next
        }
        return top
    }

    /// The sentence of the room's strip.
    var watchHeadline: String {
        let chat = ChatRuntime.shared.session?.store.conversations.first { $0.id == watch.room?.conversationID }
        return WatchRoomHeadline.text(
            phase: watch.phase, hasPage: watch.pageURL != nil, canChoosePage: watch.canNavigate,
            hostName: watch.room?.hostName ?? "", others: watch.others.map(\.name),
            waitingFor: chat?.isGroup == true ? nil : watch.room?.conversationTitle,
            bufferingNames: watchSyncHasBufferingPeers.map(\.name),
            pageLoading: tabs.first { $0.id == watchTabID }?.isLoading == true
        )
    }

    /// «Join» of a chat that shows a room: enters it at once. When there is none after all, a new one is never started
    /// from here: the person is asked what to watch.
    func joinOrStartWatchRoom(conversationID: String, conversationTitle: String) {
        guard store != nil, !reopenRoom(of: conversationID) else { return }
        let chatShowedRoom = watch.status(for: conversationID) != nil
        watchAsk?.cancel()
        showAsking(Strings.Browser.watchConnecting, spinning: true)
        watchAsk = Task { @MainActor [weak self] in
            guard let answer = await self?.watch.askStatus(for: conversationID), !Task.isCancelled, let self else { return }
            self.watchAsk = nil
            self.askingNotice?.removeFromSuperview()
            switch WatchRoomEntry.after(answer, chatShowedRoom: chatShowedRoom) {
            case .joinWithoutPage: self.joinWatchRoomFromLink(conversationID: conversationID, conversationTitle: conversationTitle)
            case .startWithPage: self.openWatchStart(conversationID: conversationID, conversationTitle: conversationTitle)
            case .nothing: self.showAsking(Strings.Browser.watchClosedNotice, spinning: false)
            }
        }
    }

    /// A short notice over whatever is on screen: «Watch together» is tapped in a chat, where the browser has no place.
    private func showAsking(_ text: String, spinning: Bool) {
        askingNotice?.removeFromSuperview()
        guard let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).compactMap(\.keyWindow).first else { return }
        let host = UIHostingController(rootView: HStack(spacing: 10) {
            if spinning { ProgressView() }
            Text(text).font(.footnote.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxText))
        }.padding(.horizontal, 16).padding(.vertical, 12).background(Color(uiColor: .pairxSurface), in: Capsule()))
        guard let notice = host.view else { return }
        notice.backgroundColor = .clear
        notice.isUserInteractionEnabled = false
        notice.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(notice)
        NSLayoutConstraint.activate([
            notice.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            notice.topAnchor.constraint(equalTo: window.safeAreaLayoutGuide.topAnchor, constant: 56),
            notice.widthAnchor.constraint(lessThanOrEqualTo: window.widthAnchor, constant: -32),
        ])
        askingNotice = notice
        UIAccessibility.post(notification: .announcement, argument: text)
        // The question itself ends within seconds; the notice never outlives it by much.
        DispatchQueue.main.asyncAfter(deadline: .now() + (spinning ? 8 : 2.5)) { [weak notice] in notice?.removeFromSuperview() }
    }

    /// Opens a room with the page chosen in the sheet. The invite follows when the room has really opened.
    private func startWatchRoom(conversationID: String, conversationTitle: String, page: WatchStartPage) {
        guard let store, !reopenRoom(of: conversationID) else { return }
        oauthFallbackURL = nil
        prepareToPresent()

        var url = cleanURLForSharing(page.url)
        let targetTab: BrowserTab
        var opensPage = true
        if let open = store.tabs.first(where: { $0.id == page.tabID }), open.url == page.url, !open.isPrivate {
            // The open page keeps its tab, and its film the place where it is.
            if store.activeTabID != open.id { store.selectTab(open.id) }
            targetTab = open
            opensPage = open.errorMessage != nil
        } else {
            let origin = BrowserOrigin(conversationID: conversationID, conversationName: conversationTitle)
            url = BrowserAddress.secured(url)
            let before = Set(store.tabs.map(\.id))
            targetTab = store.openURL(url, origin: origin, isPrivate: false)
            if !before.contains(targetTab.id) { tabOpenedForRoom = targetTab.id }
        }

        watchTabID = targetTab.id
        watchConversationID = conversationID
        watchInvite = WatchStartInvite(conversationID: conversationID)
        store.restore()
        nameDemoPeer(in: conversationID)
        watch.joinOrStart(
            conversationID: conversationID,
            conversationTitle: conversationTitle,
            initialURL: url,
            initialTitle: page.title
        )
        // After the room: a page that loads while the person is still in another chat's room would be sent there.
        if opensPage {
            roomPage.open(url)
            loadURLIfNeeded(url, in: targetTab.id, force: targetTab.errorMessage != nil, byPerson: false)
        }
        syncWatchVideoBridges()
    }

    /// Forgotten before it is sent: a reconnect, or the change the sending itself makes, does not send it again.
    private func settleWatchInvite() {
        guard let invite = watchInvite else { return }
        switch invite.step(phase: watch.phase, room: watch.room, myUserID: watch.myUserID) {
        case .wait: break
        case .drop: watchInvite = nil
        case .send:
            watchInvite = nil
            sendWatchInviteToRoomChat()
        }
    }

    /// A group's own name is nobody's: the demo's other person there has a name of their own.
    private func nameDemoPeer(in conversationID: String) {
        let chat = ChatRuntime.shared.session?.store.conversations.first { $0.id == conversationID }
        watch.demoPeerName = chat?.isGroup == true ? Strings.Browser.watchDemoPeer : nil
    }

    func leaveWatchRoom() {
        if let tabID = watchTabID {
            liveControllers[tabID]?.clearPendingWatchPlayback()
        }
        watch.leave()
        watchTabID = nil
        syncWatchVideoBridges()
    }

    func closeWatchRoom() {
        if let tabID = watchTabID {
            liveControllers[tabID]?.clearPendingWatchPlayback()
        }
        watch.closeRoom()
        if watch.phase == .idle {
            watchTabID = nil
            syncWatchVideoBridges()
        }
    }

    func refreshWatchStatus(for conversationID: String) {
        watch.refreshStatus(for: conversationID)
    }

    func sendWatchInviteToRoomChat() {
        guard let room = watch.room,
              let session = ChatRuntime.shared.session,
              let target = session.store.conversations.first(where: { $0.id == room.conversationID })
        else { return }
        let joinLink = WatchLink.url(conversationID: room.conversationID)?.absoluteString ?? ""
        let text = joinLink.isEmpty
            ? Strings.Browser.watchInviteMessage
            : "\(Strings.Browser.watchInviteMessage)\n\(joinLink)"
        Task { @MainActor in
            do {
                try await session.store.sendBrowserMessage(text, entities: [], replyToID: nil, to: target)
                showToast(Strings.Browser.watchInviteSent)
            } catch {
                showToast((error as? ChatError)?.message ?? Strings.Browser.sendFailed)
            }
        }
    }

    /// Said at once, before the new page's film can get the position of the one before it.
    private func roomTabMoved(tabID: UUID, to url: URL?, byPerson: Bool) {
        guard watchTabID == tabID else { return }
        roomPage.moved(to: url.map(cleanURLForSharing), byPerson: byPerson, room: watch.pageURL)
        syncWatchVideoBridges()
    }

    private func handleWatchPageVisited(tabID: UUID, isPrivate: Bool, url: URL, title: String) {
        // A site's own rewriting of the room's page is not the person's choice: never sent back, never answered with
        // "only the host can change the page".
        guard !isPrivate, watchTabID == tabID, watch.phase.isActive, watch.room != nil,
              !roomPage.isShown(room: watch.pageURL), watch.canNavigate
        else { return }
        liveControllers[tabID]?.clearPendingWatchPlayback()
        watch.navigate(url: cleanURLForSharing(url), title: title)
        syncWatchVideoBridges()
    }

    private func applyRemoteWatchNavigation(_ url: URL) {
        guard let store, BrowserAddress.isWebURL(url), !AppLinks.shows(url) else { return }
        let cleanURL = cleanURLForSharing(url)

        if let boundID = watchTabID,
           let boundTab = store.tabs.first(where: { $0.id == boundID && !$0.isPrivate }) {
            let currentURL = liveControllers[boundID]?.webView.url ?? boundTab.url
            let alreadyOnEquivalentPage = boundTab.errorMessage == nil && currentURL != nil
                && (WatchURLNormalizer.isEquivalent(currentURL, cleanURL) || roomPage.isOpened(room: cleanURL))
            // The screen stays with the tab the person chose; a button there leads to the room's.
            if !alreadyOnEquivalentPage {
                roomPage.open(cleanURL)
                liveControllers[boundID]?.clearPendingWatchPlayback()
                loadURLIfNeeded(cleanURL, in: boundID, force: true, byPerson: false)
            }
        } else {
            let tab = store.openURL(cleanURL, isPrivate: false)
            watchTabID = tab.id
            roomPage.open(cleanURL)
            loadURLIfNeeded(cleanURL, in: tab.id, force: true, byPerson: false)
        }
        syncWatchVideoBridges()
    }

    /// The bridge works only on the room's page: what a person plays on one of their own is their own business.
    private func showsRoom(_ tabID: UUID, isPrivate: Bool) -> Bool {
        watch.phase == .connected && tabID == watchTabID && !isPrivate && roomPage.isShown(room: watch.pageURL)
    }

    private func syncWatchVideoBridges() {
        for (id, controller) in liveControllers {
            let isPrivate = store?.tabs.first(where: { $0.id == id })?.isPrivate == true
            let shows = showsRoom(id, isPrivate: isPrivate)
            let returns = shows && !controller.isWatchSyncEnabled
            controller.setWatchSyncEnabled(shows)
            if returns, let playback = watch.room?.playback { controller.applyRemoteWatchPlayback(playback) }
        }
    }
}

/// An image detected under a long press inside `WKWebView`, with cookie-aware loading.
@MainActor
struct BrowserWebImage: Identifiable {
    let id = UUID()
    let src: String
    let alt: String
    let pageURL: URL?
    let dataStore: WKWebsiteDataStore

    var webURL: URL? {
        guard let url = URL(string: src), BrowserAddress.isWebURL(url) else { return nil }
        return url
    }

    var suggestedExtension: String {
        if src.hasPrefix("data:image/png") { return "png" }
        if src.hasPrefix("data:image/webp") { return "webp" }
        if src.hasPrefix("data:image/gif") { return "gif" }
        if let ext = webURL?.pathExtension.lowercased(), ["jpg", "jpeg", "png", "webp", "gif", "heic"].contains(ext) {
            return ext
        }
        return "jpg"
    }

    func loadData() async -> Data? {
        let maxBytes = 25 * 1024 * 1024
        if src.hasPrefix("data:image/"), let comma = src.firstIndex(of: ",") {
            let payload = String(src[src.index(after: comma)...])
            guard payload.utf8.count <= maxBytes * 2,
                  let decoded = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
                  !decoded.isEmpty, decoded.count <= maxBytes else { return nil }
            return decoded
        }
        guard let url = webURL else { return nil }
        let cookies = await dataStore.httpCookieStore.allCookies()
        return await Self.fetch(url, cookies: cookies, referrer: pageURL, maxBytes: maxBytes)
    }

    /// Off the main thread. Redirects are followed by hand so that each host gets its own cookies and no other's.
    private nonisolated static func fetch(_ start: URL, cookies: [HTTPCookie], referrer: URL?, maxBytes: Int) async -> Data? {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: BrowserNoRedirectDelegate.shared, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var url = start
        for _ in 0..<5 {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.httpShouldHandleCookies = false
            let matching = cookies.filter { matches($0, url) }
            if !matching.isEmpty {
                for (field, value) in HTTPCookie.requestHeaderFields(with: matching) { request.setValue(value, forHTTPHeaderField: field) }
            }
            // Only the site's origin, as browsers send it: many image hosts answer nobody else.
            if let referrer, BrowserAddress.isWebURL(referrer), let scheme = referrer.scheme, let host = referrer.host,
               scheme == "http" || url.scheme?.lowercased() == "https" {
                request.setValue("\(scheme)://\(host)/", forHTTPHeaderField: "Referer")
            }
            guard let (bytes, response) = try? await session.bytes(for: request), let http = response as? HTTPURLResponse else { return nil }
            if (300..<400).contains(http.statusCode) {
                guard let location = http.value(forHTTPHeaderField: "Location"),
                      let next = URL(string: location, relativeTo: url)?.absoluteURL, BrowserAddress.isWebURL(next),
                      next.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http" else { return nil }
                bytes.task.cancel()
                url = next
                continue
            }
            guard (200..<300).contains(http.statusCode), http.expectedContentLength <= Int64(maxBytes) else { return nil }
            var data = Data()
            data.reserveCapacity(min(max(Int(http.expectedContentLength), 4096), maxBytes))
            do {
                for try await byte in bytes {
                    data.append(byte)
                    if data.count > maxBytes { return nil }
                }
            } catch {
                return nil
            }
            return data.isEmpty ? nil : data
        }
        return nil
    }

    private nonisolated static func matches(_ cookie: HTTPCookie, _ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        if cookie.isSecure, url.scheme?.lowercased() != "https" { return false }
        if let expires = cookie.expiresDate, expires <= Date() { return false }
        let domain = cookie.domain.lowercased()
        guard domain.hasPrefix(".") ? (host == domain.dropFirst() || host.hasSuffix(domain)) : host == domain else { return false }
        let path = url.path.isEmpty ? "/" : url.path
        let cookiePath = cookie.path.isEmpty ? "/" : cookie.path
        if cookiePath == "/" { return true }
        return path == cookiePath || path.hasPrefix(cookiePath.hasSuffix("/") ? cookiePath : cookiePath + "/")
    }
}

private final class BrowserNoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = BrowserNoRedirectDelegate()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// Payload for the compact «Send with comment / Reply to message» sheet presented inside `BrowserSheet`.
struct BrowserComposeShare: Identifiable, Equatable {
    let id = UUID()
    let url: URL
    let title: String
    let quote: String?
    let origin: BrowserOrigin?
}
