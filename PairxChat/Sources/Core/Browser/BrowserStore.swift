import Foundation

/// Core state store for the built-in iOS browser (tabs, private mode, bookmarks, history, downloads, and eviction).
@MainActor
public final class BrowserStore {
    public nonisolated static let maxLiveWebViews = 4
    public nonisolated static let maxTabs = 15
    public nonisolated static let maxHistory = 200
    public nonisolated static let maxBookmarks = 100
    /// The longest address a tab takes over from its page (Chrome's limit): comparing more on every step of a load would
    /// stop the screen.
    public nonisolated static let maxTabURLBytes = 2 * 1024 * 1024

    public let account: String
    public let preview: Bool
    private let preferences: any BrowserPreferencesStoring
    private let storage: any BrowserDataStoring

    public private(set) var tabs: [BrowserTab] = []
    public private(set) var activeTabID: UUID?
    public private(set) var isPresented = false
    public private(set) var isMinimized = false
    public private(set) var pendingSearch: BrowserPendingSearch?
    public private(set) var needsEngineChoice = false

    public private(set) var bookmarks: [BrowserBookmark] = []
    public private(set) var history: [BrowserHistoryEntry] = []
    public private(set) var downloads: [BrowserDownloadItem] = []

    public var onChange: (() -> Void)?
    /// Tabs that are never closed or frozen to make room for others: the Watch Together one, one that is playing.
    public var protectedTabIDs: Set<UUID> = []

    private let restoresTabs: Bool
    /// The file was read (or there is none). Until then nothing is written over it.
    private var loaded = false
    private var savedTabs: [BrowserSavedTab] = []
    private var savedActiveTabID: UUID?
    /// Sites whose protection was turned off in a private tab: forgotten with the private tabs, never written down.
    private var privateProtectionDisabledHosts: Set<String> = []

    public init(
        account: String,
        preview: Bool = false,
        preferences: any BrowserPreferencesStoring = UserDefaultsBrowserPreferences(),
        storage: (any BrowserDataStoring)? = nil,
        restoresTabs: Bool = false
    ) {
        self.account = account
        self.preview = preview
        self.preferences = preferences
        self.storage = storage ?? FileBrowserDataStore(account: account)
        self.restoresTabs = restoresTabs && !preview
        if preview {
            self.bookmarks = BrowserDemo.sampleBookmarks
            self.history = BrowserDemo.sampleHistory
        } else {
            loadIfNeeded()
        }
    }

    /// Reads the saved data once. A launch by a push before the phone's first unlock cannot read it yet: what was added
    /// meanwhile is joined with the file when it opens.
    private func loadIfNeeded() {
        guard !loaded, !preview, let persisted = storage.load() else { return }
        loaded = true
        let newBookmarks = Set(bookmarks.map { BrowserAddress.pageKey($0.url) })
        bookmarks = Array((bookmarks + persisted.bookmarks.filter { !newBookmarks.contains(BrowserAddress.pageKey($0.url)) }).prefix(Self.maxBookmarks))
        let newHistory = Set(history.map { BrowserAddress.pageKey($0.url) })
        history = Array((history + persisted.history.filter { !newHistory.contains(BrowserAddress.pageKey($0.url)) }).prefix(Self.maxHistory))
        savedTabs = persisted.tabs
        savedActiveTabID = persisted.activeTabID
        guard restoresTabs else { return }
        let open = Set(tabs.map(\.id))
        let restored = persisted.tabs.filter { BrowserAddress.isWebURL($0.url) && !open.contains($0.id) }.prefix(max(0, Self.maxTabs - tabs.count)).map(\.tab)
        guard !restored.isEmpty else { return }
        tabs = restored + tabs
        if activeTabID == nil {
            activeTabID = restored.contains { $0.id == persisted.activeTabID } ? persisted.activeTabID : restored.last?.id
            isMinimized = !isPresented
        }
    }

    /// The app is in front (the phone is unlocked): data that could not be read at launch is read now.
    public func reloadIfNeeded() {
        guard !loaded, !preview else { return }
        loadIfNeeded()
        if loaded { notify() }
    }

    /// The app goes to the background or quits: what is not written yet is written now.
    public func saveNow() { storage.flush() }

    public var openLinksInApp: Bool {
        get { preferences.openLinksInApp }
        set {
            guard preferences.openLinksInApp != newValue else { return }
            preferences.openLinksInApp = newValue
            notify()
        }
    }

    public var searchEngine: BrowserSearchEngine? {
        get { preferences.searchEngine }
        set {
            guard preferences.searchEngine != newValue else { return }
            preferences.searchEngine = newValue
            notify()
        }
    }

    public var trackingProtectionEnabled: Bool {
        get { preferences.trackingProtectionEnabled }
        set {
            guard preferences.trackingProtectionEnabled != newValue else { return }
            preferences.trackingProtectionEnabled = newValue
            notify()
        }
    }

    public var protectionDisabledHosts: [String] {
        preferences.protectionDisabledHosts
    }

    public func isProtectionDisabled(forHost rawHost: String, isPrivate: Bool = false) -> Bool {
        let host = BrowserAddress.siteKey(rawHost)
        guard !host.isEmpty else { return false }
        if isPrivate, privateProtectionDisabledHosts.contains(host) { return true }
        return preferences.protectionDisabledHosts.contains(host)
    }

    public func isProtectionActive(for url: URL?, isPrivate: Bool = false) -> Bool {
        guard trackingProtectionEnabled else { return false }
        guard let host = url?.host else { return true }
        return !isProtectionDisabled(forHost: host, isPrivate: isPrivate)
    }

    /// Toggles per-site ad & tracker protection for `rawHost`. Returns `true` if protection is now active.
    /// An exception made in a private tab lasts only as long as the private tabs.
    @discardableResult
    public func toggleProtection(forHost rawHost: String, isPrivate: Bool = false) -> Bool {
        let host = BrowserAddress.siteKey(rawHost)
        guard !host.isEmpty else { return trackingProtectionEnabled }
        let nowActive = isProtectionDisabled(forHost: host, isPrivate: isPrivate)
        if nowActive {
            privateProtectionDisabledHosts.remove(host)
            preferences.protectionDisabledHosts = preferences.protectionDisabledHosts.filter { $0 != host }
        } else if isPrivate {
            privateProtectionDisabledHosts.insert(host)
        } else {
            preferences.protectionDisabledHosts = Set(preferences.protectionDisabledHosts).union([host]).sorted()
        }
        notify()
        return nowActive && trackingProtectionEnabled
    }

    public func clearProtectionExceptions() {
        guard !preferences.protectionDisabledHosts.isEmpty || !privateProtectionDisabledHosts.isEmpty else { return }
        privateProtectionDisabledHosts = []
        preferences.protectionDisabledHosts = []
        notify()
    }

    /// Strips known tracking query parameters when protection is active for `url`.
    public func cleanURLForSharing(_ url: URL) -> URL {
        guard isProtectionActive(for: url) else { return url }
        return BrowserURLCleaner.stripTrackingParameters(from: url)
    }

    public var activeTab: BrowserTab? {
        guard let activeTabID else { return nil }
        return tabs.first { $0.id == activeTabID }
    }

    public func tabs(isPrivate: Bool) -> [BrowserTab] {
        tabs.filter { $0.isPrivate == isPrivate }
    }

    /// Opens `url` in a new tab (or focuses an identical active tab) and presents the browser.
    @discardableResult
    public func openURL(_ url: URL, origin: BrowserOrigin? = nil, isPrivate: Bool = false, now: Date = Date()) -> BrowserTab {
        if let active = activeTab, active.url == url, active.isPrivate == isPrivate {
            if let origin, active.origin == nil {
                updateOrigin(active.id, origin: origin)
            }
            touch(active.id, now: now)
            isPresented = true
            isMinimized = false
            notify()
            return activeTab ?? active
        }

        let tab = makeTab(url: url, title: "", origin: origin, isPrivate: isPrivate, now: now)
        isPresented = true
        isMinimized = false
        needsEngineChoice = false
        pendingSearch = nil
        notify()
        return tab
    }

    /// Opens `url` quietly in a background tab without presenting the browser full-screen.
    /// Shows/updates the minimized pill above chats so the user can keep reading and switch later.
    @discardableResult
    public func openInBackground(_ url: URL, origin: BrowserOrigin? = nil, isPrivate: Bool = false, now: Date = Date()) -> BrowserTab {
        let key = BrowserAddress.pageKey(url)
        if let existing = tabs.first(where: { $0.isPrivate == isPrivate && $0.url.map(BrowserAddress.pageKey) == key }) {
            if let origin, existing.origin == nil {
                updateOrigin(existing.id, origin: origin)
            }
            if activeTabID == nil { activeTabID = existing.id }
            if !isPresented { isMinimized = true }
            notify()
            return tabs.first(where: { $0.id == existing.id }) ?? existing
        }

        let previousActive = activeTabID
        let tab = makeTab(url: url, title: "", origin: origin, isPrivate: isPrivate, now: now)
        if let previousActive, tabs.contains(where: { $0.id == previousActive }) {
            activeTabID = previousActive
        }
        if !isPresented {
            isMinimized = true
        }
        notify()
        return tab
    }

    /// Searches `rawText` from a chat message or address bar. On first search without a chosen engine, asks once.
    @discardableResult
    public func search(_ rawText: String, origin: BrowserOrigin? = nil, isPrivate: Bool = false, now: Date = Date()) -> BrowserTab? {
        let query = BrowserSearchEngine.normalizeQuery(rawText)
        guard !query.isEmpty else { return nil }

        guard let engine = preferences.searchEngine else {
            pendingSearch = BrowserPendingSearch(query: query, origin: origin, isPrivate: isPrivate)
            needsEngineChoice = true
            isPresented = true
            isMinimized = false
            notify()
            return nil
        }

        guard let url = engine.searchURL(for: query) else { return nil }
        return openURL(url, origin: origin, isPrivate: isPrivate, now: now)
    }

    /// Submits text typed in the browser's address/search bar for the active tab (or opens a new tab).
    @discardableResult
    public func submitAddress(_ raw: String, now: Date = Date()) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let direct = BrowserAddress.directURL(from: trimmed) {
            if let id = activeTabID, let index = tabs.firstIndex(where: { $0.id == id }) {
                startNavigation(at: index, to: direct, now: now)
                notify()
            } else {
                _ = openURL(direct, now: now)
            }
            return direct
        }

        guard let engine = preferences.searchEngine else {
            pendingSearch = BrowserPendingSearch(
                query: BrowserSearchEngine.normalizeQuery(trimmed),
                origin: activeTab?.origin,
                isPrivate: activeTab?.isPrivate == true,
                tabID: activeTabID
            )
            needsEngineChoice = true
            isPresented = true
            isMinimized = false
            notify()
            return nil
        }

        guard let url = engine.searchURL(for: trimmed) else { return nil }
        if let id = activeTabID, let index = tabs.firstIndex(where: { $0.id == id }) {
            startNavigation(at: index, to: url, now: now)
            notify()
        } else {
            _ = openURL(url, now: now)
        }
        return url
    }

    /// The address bar keeps showing the page that is on screen until the new one replaces it (`updateTab` reports that);
    /// an empty tab has nothing to keep and shows the new address at once.
    private func startNavigation(at index: Int, to url: URL, now: Date) {
        if tabs[index].url == nil {
            tabs[index].url = url
            tabs[index].isSecure = url.scheme?.lowercased() == "https"
        }
        tabs[index].errorMessage = nil
        tabs[index].lastActiveAt = now
    }

    /// Saves the user's chosen search engine and executes any pending search.
    @discardableResult
    public func chooseEngine(_ engine: BrowserSearchEngine, now: Date = Date()) -> BrowserTab? {
        preferences.searchEngine = engine
        needsEngineChoice = false
        guard let pending = pendingSearch else {
            notify()
            return nil
        }
        pendingSearch = nil
        guard let url = engine.searchURL(for: pending.query) else {
            notify()
            return nil
        }
        // Typed in a tab's address bar: it goes on in that tab. From a chat: in the empty tab on screen, else in a new one.
        let target = tabs.firstIndex { $0.id == pending.tabID }
            ?? tabs.firstIndex { $0.id == activeTabID && $0.url == nil && $0.isPrivate == pending.isPrivate }
        guard let index = target else {
            return openURL(url, origin: pending.origin, isPrivate: pending.isPrivate, now: now)
        }
        tabs[index].url = url
        tabs[index].title = ""
        tabs[index].isSecure = true
        tabs[index].errorMessage = nil
        tabs[index].origin = pending.origin ?? tabs[index].origin
        tabs[index].lastActiveAt = now
        activeTabID = tabs[index].id
        isPresented = true
        isMinimized = false
        notify()
        return tabs[index]
    }

    public func cancelEngineChoice() {
        needsEngineChoice = false
        pendingSearch = nil
        if tabs.isEmpty {
            isPresented = false
            isMinimized = false
        }
        notify()
    }

    /// Opens an empty new tab (regular or private).
    @discardableResult
    public func openNewTab(origin: BrowserOrigin? = nil, isPrivate: Bool = false, now: Date = Date()) -> BrowserTab {
        let tab = makeTab(url: nil, title: "", origin: origin, isPrivate: isPrivate, now: now)
        isPresented = true
        isMinimized = false
        notify()
        return tab
    }

    public func selectTab(_ id: UUID, now: Date = Date()) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        activeTabID = id
        touch(id, now: now)
        isPresented = true
        isMinimized = false
        notify()
    }

    public func closeTab(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let wasPrivate = tabs[index].isPrivate
        tabs.remove(at: index)
        if activeTabID == id {
            if let sameKind = tabs.last(where: { $0.isPrivate == wasPrivate }) {
                activeTabID = sameKind.id
            } else if let fallback = tabs.last {
                activeTabID = fallback.id
            } else {
                activeTabID = nil
                isMinimized = false
            }
        }
        notify()
    }

    public func closeTabs(isPrivate: Bool) {
        tabs.removeAll { $0.isPrivate == isPrivate }
        if let current = activeTabID, !tabs.contains(where: { $0.id == current }) {
            activeTabID = tabs.last?.id
        }
        if tabs.isEmpty {
            isMinimized = false
        }
        notify()
    }

    public func closeAllTabs() {
        tabs.removeAll()
        activeTabID = nil
        isPresented = false
        isMinimized = false
        needsEngineChoice = false
        pendingSearch = nil
        notify()
    }

    /// `droppingEmptyTabs`: when no tab holds a page there is nothing to come back to, and nothing stays.
    public func minimize(droppingEmptyTabs: Bool = false) {
        if droppingEmptyTabs, !tabs.contains(where: { $0.url != nil }) {
            tabs.removeAll()
            activeTabID = nil
        }
        guard !tabs.isEmpty else {
            isPresented = false
            isMinimized = false
            notify()
            return
        }
        isPresented = false
        isMinimized = true
        notify()
    }

    public func restore() {
        guard !tabs.isEmpty else { return }
        isPresented = true
        isMinimized = false
        notify()
    }

    /// Updates live navigation metadata coming from `WKWebView`.
    public func updateTab(
        _ id: UUID,
        url: URL?,
        title: String?,
        canGoBack: Bool,
        canGoForward: Bool,
        isLoading: Bool,
        progress: Double,
        isSecure: Bool,
        errorMessage: String? = nil
    ) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        var tab = tabs[index]
        let url = url.map(Self.shown)
        let cleanTitle = BrowserPersistedData.title(title ?? "")
        if !cleanTitle.isEmpty {
            tab.title = cleanTitle
        } else if let url, let old = tab.url, BrowserAddress.pageKey(old) != BrowserAddress.pageKey(url) {
            // Another page without a title of its own (yet): never under the previous page's name.
            tab.title = ""
        }
        if let url { tab.url = url }
        tab.canGoBack = canGoBack
        tab.canGoForward = canGoForward
        tab.isLoading = isLoading
        tab.progress = min(max(progress, 0), 1)
        tab.isSecure = isSecure
        tab.errorMessage = errorMessage
        if tabs[index] != tab {
            tabs[index] = tab
            notify()
        }
    }

    /// An endless address is cut down to its site. Never left out: the bar would go on naming the site before it, over the
    /// new one's page, title and lock.
    private static func shown(_ url: URL) -> URL {
        guard url.absoluteString.utf8.count > maxTabURLBytes else { return url }
        var site = URLComponents()
        site.scheme = url.scheme
        site.percentEncodedHost = url.host.flatMap(BrowserAddress.asciiHost) ?? url.host
        site.port = url.port
        site.path = "/"
        return site.url ?? URL(string: "about:blank")!
    }

    // MARK: - Bookmarks

    public func isBookmarked(_ url: URL?) -> Bool {
        guard let url else { return false }
        let target = BrowserAddress.pageKey(url)
        return bookmarks.contains { BrowserAddress.pageKey($0.url) == target }
    }

    /// Whether `url` can be kept: an address longer than a page of text is not written down.
    public func canBookmark(_ url: URL?) -> Bool { url.map(BrowserPersistedData.holds) ?? false }

    /// Toggles a bookmark for `url`. Returns `true` if added, `false` if removed (or too long to keep, `canBookmark`).
    @discardableResult
    public func toggleBookmark(url: URL, title: String, now: Date = Date()) -> Bool {
        let key = BrowserAddress.pageKey(url)
        if let existing = bookmarks.firstIndex(where: { BrowserAddress.pageKey($0.url) == key }) {
            bookmarks.remove(at: existing)
            persist()
            notify()
            return false
        }
        guard canBookmark(url) else { return false }
        let item = BrowserBookmark(url: url, title: BrowserPersistedData.title(title), createdAt: now)
        bookmarks.insert(item, at: 0)
        if bookmarks.count > Self.maxBookmarks {
            bookmarks = Array(bookmarks.prefix(Self.maxBookmarks))
        }
        persist()
        notify()
        return true
    }

    public func removeBookmark(_ id: UUID) {
        let before = bookmarks.count
        bookmarks.removeAll { $0.id == id }
        guard bookmarks.count != before else { return }
        persist()
        notify()
    }

    public func filteredBookmarks(query: String) -> [BrowserBookmark] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return bookmarks }
        return bookmarks.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(term)
                || $0.displayHost.localizedCaseInsensitiveContains(term)
                || $0.url.absoluteString.localizedCaseInsensitiveContains(term)
        }
    }

    // MARK: - History

    /// Records a visited webpage. Strictly ignored for private tabs and non-web URLs.
    /// `replacing`: the same page under its previous address — a map rewrites its own with every move, and would otherwise
    /// push every other site out of the list. Its line is updated instead of adding one.
    public func recordVisit(url: URL, title: String, isPrivate: Bool, replacing previous: URL? = nil, now: Date = Date()) {
        guard !isPrivate, BrowserAddress.isWebURL(url), BrowserPersistedData.holds(url) else { return }
        let key = BrowserAddress.pageKey(url)
        var cleanTitle = BrowserPersistedData.title(title)
        if cleanTitle.isEmpty { cleanTitle = history.first { BrowserAddress.pageKey($0.url) == key }?.title ?? "" }
        let previousKey = previous.map(BrowserAddress.pageKey)
        history.removeAll { [key, previousKey].contains(BrowserAddress.pageKey($0.url)) }
        history.insert(BrowserHistoryEntry(url: url, title: cleanTitle, visitedAt: now), at: 0)
        if history.count > Self.maxHistory {
            history = Array(history.prefix(Self.maxHistory))
        }
        persist()
        notify()
    }

    /// The newest visit got its title after it was recorded: sites that change pages without loading them name them late.
    public func updateVisitTitle(url: URL, title: String, isPrivate: Bool) {
        let cleanTitle = BrowserPersistedData.title(title)
        guard !isPrivate, !cleanTitle.isEmpty, let last = history.first, last.title != cleanTitle,
              BrowserAddress.pageKey(last.url) == BrowserAddress.pageKey(url) else { return }
        history[0].title = cleanTitle
        persist()
        notify()
    }

    public func filteredHistory(query: String) -> [BrowserHistoryEntry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return history }
        return history.filter {
            $0.displayTitle.localizedCaseInsensitiveContains(term)
                || $0.displayHost.localizedCaseInsensitiveContains(term)
                || $0.url.absoluteString.localizedCaseInsensitiveContains(term)
        }
    }

    /// Returns up to `limit` local matches across bookmarks (prioritized) and regular browsing history.
    /// Private tabs are never indexed or returned here.
    /// `includingHistory: false` is for a private tab: bookmarks were saved on purpose, the history was not.
    public func searchLibrary(query: String, limit: Int = 3, includingHistory: Bool = true) -> [BrowserLibraryMatch] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard term.count >= 2, limit > 0 else { return [] }
        var seen: Set<String> = []
        var matches: [BrowserLibraryMatch] = []

        for item in filteredBookmarks(query: term) {
            let key = BrowserAddress.pageKey(item.url)
            guard seen.insert(key).inserted else { continue }
            matches.append(BrowserLibraryMatch(url: item.url, title: item.displayTitle, host: item.displayHost, isBookmark: true))
            if matches.count >= limit { return matches }
        }
        for entry in includingHistory ? filteredHistory(query: term) : [] {
            let key = BrowserAddress.pageKey(entry.url)
            guard seen.insert(key).inserted else { continue }
            matches.append(BrowserLibraryMatch(url: entry.url, title: entry.displayTitle, host: entry.displayHost, isBookmark: false))
            if matches.count >= limit { return matches }
        }
        return matches
    }

    public func removeHistoryEntry(_ id: UUID) {
        let before = history.count
        history.removeAll { $0.id == id }
        guard history.count != before else { return }
        persist()
        notify()
    }

    public func clearHistory() {
        storage.clearDamagedCopy()
        guard !history.isEmpty else { return }
        history.removeAll()
        persist()
        notify()
    }

    // MARK: - Downloads

    @discardableResult
    public func beginDownload(fileName: String, sourceURL: URL?, now: Date = Date()) -> UUID {
        let item = BrowserDownloadItem(fileName: fileName, sourceURL: sourceURL, startedAt: now)
        downloads.insert(item, at: 0)
        notify()
        return item.id
    }

    public func updateDownload(_ id: UUID, bytesWritten: Int64, totalBytes: Int64?) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        downloads[index].bytesWritten = bytesWritten
        downloads[index].totalBytes = totalBytes
        notify()
    }

    public func finishDownload(_ id: UUID, localURL: URL) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        downloads[index].localURL = localURL
        downloads[index].status = .completed
        notify()
    }

    public func failDownload(_ id: UUID, message: String) {
        guard let index = downloads.firstIndex(where: { $0.id == id }) else { return }
        downloads[index].status = .failed(message)
        notify()
    }

    public func removeDownload(_ id: UUID) {
        downloads.removeAll { $0.id == id }
        notify()
    }

    // MARK: - Eviction & Lifecycle

    /// Returns tab IDs that exceed `maxLiveWebViews` (oldest inactive first) so the UI can freeze their `WKWebView`.
    public func evictionCandidates(liveIDs: Set<UUID>, keeping limit: Int = BrowserStore.maxLiveWebViews) -> [UUID] {
        guard liveIDs.count > limit else { return [] }
        let ordered = tabs
            .filter { liveIDs.contains($0.id) }
            .sorted { lhs, rhs in
                if lhs.id == activeTabID { return true }
                if rhs.id == activeTabID { return false }
                let kept = (protectedTabIDs.contains(lhs.id), protectedTabIDs.contains(rhs.id))
                if kept.0 != kept.1 { return kept.0 }
                return lhs.lastActiveAt > rhs.lastActiveAt
            }
        return ordered.dropFirst(limit).map(\.id).filter { !protectedTabIDs.contains($0) }
    }

    /// Clears browsing history and downloads while preserving user-saved bookmarks.
    public func clearBrowsingData() {
        storage.clearDamagedCopy()
        history.removeAll()
        downloads.removeAll()
        persist()
        notify()
    }

    /// Clears in-memory browser state and account disk data on sign-out.
    public func teardown(wipeDisk: Bool = false) {
        tabs.removeAll()
        activeTabID = nil
        isPresented = false
        isMinimized = false
        needsEngineChoice = false
        pendingSearch = nil
        downloads.removeAll()
        privateProtectionDisabledHosts.removeAll()
        protectedTabIDs.removeAll()
        // From here on nothing is written: the empty tabs of a closing store are not what was open.
        loaded = false
        if wipeDisk {
            bookmarks.removeAll()
            history.removeAll()
            if !preview { storage.clear() }
            // The list names sites this person visited; the demonstration writes to the same one.
            preferences.protectionDisabledHosts = []
        }
        onChange?()
    }

    // MARK: - Helpers

    private func makeTab(url: URL?, title: String, origin: BrowserOrigin?, isPrivate: Bool, now: Date) -> BrowserTab {
        if tabs.count >= Self.maxTabs,
           let oldest = tabs.filter({ $0.id != activeTabID && !protectedTabIDs.contains($0.id) }).min(by: { $0.lastActiveAt < $1.lastActiveAt }) {
            tabs.removeAll { $0.id == oldest.id }
        }
        let tab = BrowserTab(
            url: url,
            title: title,
            isSecure: url?.scheme?.lowercased() == "https",
            isPrivate: isPrivate,
            origin: origin,
            lastActiveAt: now
        )
        tabs.append(tab)
        activeTabID = tab.id
        return tab
    }

    private func forgetPrivateExceptionsIfDone() {
        if !privateProtectionDisabledHosts.isEmpty, !tabs.contains(where: \.isPrivate) { privateProtectionDisabledHosts.removeAll() }
    }

    private func touch(_ id: UUID, now: Date) {
        if let index = tabs.firstIndex(where: { $0.id == id }) {
            tabs[index].lastActiveAt = now
        }
    }

    private func updateOrigin(_ id: UUID, origin: BrowserOrigin) {
        if let index = tabs.firstIndex(where: { $0.id == id }) {
            tabs[index].origin = origin
        }
    }

    private func persist() {
        guard !preview else { return }
        loadIfNeeded()
        guard loaded else { return }
        storage.save(BrowserPersistedData(bookmarks: bookmarks, history: history, tabs: savedTabs, activeTabID: savedActiveTabID))
    }

    private func notify() {
        forgetPrivateExceptionsIfDone()
        saveTabsIfChanged()
        onChange?()
    }

    /// The open regular tabs survive the app being closed by iOS; written only when their addresses, titles or order changed.
    private func saveTabsIfChanged() {
        guard restoresTabs, loaded else { return }
        let current = tabs.compactMap(BrowserSavedTab.init)
        let active = current.contains { $0.id == activeTabID } ? activeTabID : nil
        guard current != savedTabs || active != savedActiveTabID else { return }
        savedTabs = current
        savedActiveTabID = active
        persist()
    }
}

/// Offline preview data for demo mode (`preview`: DEV button / Apple Review), never touches the network.
public enum BrowserDemo {
    public static let sampleBookmarks: [BrowserBookmark] = [
        BrowserBookmark(url: URL(string: "https://zeyt.org")!, title: "Zeyt"),
        BrowserBookmark(url: URL(string: "https://dev.zeyt.org")!, title: "Zeyt Developers"),
        BrowserBookmark(url: URL(string: "https://developer.apple.com")!, title: "Apple Developer"),
        BrowserBookmark(url: URL(string: "https://duckduckgo.com")!, title: "DuckDuckGo"),
    ]

    public static let sampleHistory: [BrowserHistoryEntry] = [
        BrowserHistoryEntry(url: URL(string: "https://zeyt.org/privacy")!, title: "Privacy — Zeyt"),
        BrowserHistoryEntry(url: URL(string: "https://swift.org")!, title: "Swift.org"),
    ]

    public static func sampleHTML(for url: URL?) -> String {
        let host = BrowserAddress.displayHost(for: url)
        let title = host.isEmpty ? Strings.Browser.title : host
        let address = (url?.absoluteString ?? "https://zeyt.org")
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let notice = Strings.Browser.demoNotice
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
        return """
        <!doctype html>
        <html>
        <head>
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>\(title)</title>
        <style>
          :root { color-scheme: light dark; }
          body {
            font-family: -apple-system, BlinkMacSystemFont, sans-serif;
            margin: 0; padding: 28px 20px; line-height: 1.5;
            background: #ffffff; color: #0f1114;
          }
          @media (prefers-color-scheme: dark) {
            body { background: #000000; color: #f1f3f5; }
            .card { background: #111316; border-color: #25292f; }
            .muted { color: #7e858f; }
          }
          .card {
            background: #f4f5f7; border: 1px solid #e5e7eb;
            border-radius: 16px; padding: 20px;
          }
          h1 { font-size: 22px; margin: 0 0 8px; }
          .url { font-size: 13px; word-break: break-all; margin: 0 0 14px; }
          .muted { color: #687079; font-size: 15px; margin: 0; }
        </style>
        </head>
        <body>
          <div class="card">
            <h1>\(title)</h1>
            <p class="url muted">\(address)</p>
            <p class="muted">\(notice)</p>
          </div>
        </body>
        </html>
        """
    }
}
