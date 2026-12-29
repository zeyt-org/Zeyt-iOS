import Foundation
import XCTest
@testable import PairxChatCore

private final class MemoryBrowserPreferences: BrowserPreferencesStoring {
    var openLinksInApp: Bool
    var searchEngine: BrowserSearchEngine?
    var trackingProtectionEnabled: Bool
    var protectionDisabledHosts: [String]

    init(
        openLinksInApp: Bool = true,
        searchEngine: BrowserSearchEngine? = nil,
        trackingProtectionEnabled: Bool = true,
        protectionDisabledHosts: [String] = []
    ) {
        self.openLinksInApp = openLinksInApp
        self.searchEngine = searchEngine
        self.trackingProtectionEnabled = trackingProtectionEnabled
        self.protectionDisabledHosts = protectionDisabledHosts
    }
}

private final class MemoryBrowserDataStore: BrowserDataStoring {
    var stored = BrowserPersistedData()
    var cleared = false

    func load() -> BrowserPersistedData? { stored }
    func save(_ data: BrowserPersistedData) { stored = data }
    func clear() { stored = BrowserPersistedData(); cleared = true }
}

@MainActor
final class BrowserStoreTests: XCTestCase {
    func testDirectURLAndSearchResolution() {
        XCTAssertEqual(BrowserAddress.resolve("https://zeyt.org/docs", engine: .duckDuckGo)?.absoluteString, "https://zeyt.org/docs")
        XCTAssertEqual(BrowserAddress.resolve("apple.com/ios", engine: .google)?.absoluteString, "https://apple.com/ios")
        XCTAssertEqual(BrowserAddress.resolve("localhost:8080/health", engine: .google)?.absoluteString, "http://localhost:8080/health")

        let jsResolved = BrowserAddress.resolve("javascript:alert(1)", engine: .duckDuckGo)
        XCTAssertEqual(jsResolved?.host, "duckduckgo.com")
        let fileResolved = BrowserAddress.resolve("file:///etc/passwd", engine: .google)
        XCTAssertEqual(fileResolved?.host, "www.google.com")

        let ddg = BrowserAddress.resolve("swift concurrency actor", engine: .duckDuckGo)
        XCTAssertEqual(ddg?.host, "duckduckgo.com")
        XCTAssertEqual(URLComponents(url: ddg!, resolvingAgainstBaseURL: false)?.queryItems, [URLQueryItem(name: "q", value: "swift concurrency actor")])

        let google = BrowserAddress.resolve("  hello\nworld  ", engine: .google)
        XCTAssertEqual(google?.host, "www.google.com")
        XCTAssertEqual(URLComponents(url: google!, resolvingAgainstBaseURL: false)?.queryItems, [URLQueryItem(name: "q", value: "hello world")])
    }

    func testDisplayHostStripsWWW() {
        XCTAssertEqual(BrowserAddress.displayHost(for: URL(string: "https://www.Example.com/path")), "example.com")
        XCTAssertEqual(BrowserAddress.displayHost(for: URL(string: "https://docs.zeyt.org")), "docs.zeyt.org")
        XCTAssertEqual(BrowserAddress.displayHost(for: nil), "")
    }

    func testFirstSearchPromptsEngineChoiceThenOpensSearchTab() {
        let prefs = MemoryBrowserPreferences(openLinksInApp: true, searchEngine: nil)
        let store = BrowserStore(account: "acc-1", preferences: prefs, storage: MemoryBrowserDataStore())
        let origin = BrowserOrigin(conversationID: "chat-42", conversationName: "Design", messageID: "99")

        let first = store.search("WKWebView interactionState", origin: origin)
        XCTAssertNil(first)
        XCTAssertTrue(store.needsEngineChoice)
        XCTAssertTrue(store.isPresented)
        XCTAssertEqual(store.pendingSearch?.query, "WKWebView interactionState")
        XCTAssertEqual(store.pendingSearch?.origin, origin)

        let opened = store.chooseEngine(.duckDuckGo)
        XCTAssertNotNil(opened)
        XCTAssertFalse(store.needsEngineChoice)
        XCTAssertNil(store.pendingSearch)
        XCTAssertEqual(prefs.searchEngine, .duckDuckGo)
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertEqual(store.activeTab?.url?.host, "duckduckgo.com")
        XCTAssertEqual(store.activeTab?.origin, origin)

        let second = store.search("SwiftUI glass")
        XCTAssertNotNil(second)
        XCTAssertFalse(store.needsEngineChoice)
        XCTAssertEqual(store.tabs.count, 2)
    }

    func testTabsMinimizeRestoreAndEviction() {
        let prefs = MemoryBrowserPreferences(openLinksInApp: true, searchEngine: .google)
        let store = BrowserStore(account: "acc-1", preferences: prefs, storage: MemoryBrowserDataStore())
        let base = Date(timeIntervalSince1970: 1_000)

        var created: [BrowserTab] = []
        for i in 0..<6 {
            let tab = store.openURL(URL(string: "https://example.com/\(i)")!, now: base.addingTimeInterval(Double(i)))
            created.append(tab)
        }
        XCTAssertEqual(store.tabs.count, 6)
        XCTAssertEqual(store.activeTabID, created.last?.id)

        let evicted = store.evictionCandidates(liveIDs: Set(created.map(\.id)), keeping: 4)
        XCTAssertEqual(evicted.count, 2)
        XCTAssertEqual(Set(evicted), Set([created[0].id, created[1].id]))

        store.minimize()
        XCTAssertFalse(store.isPresented)
        XCTAssertTrue(store.isMinimized)
        store.restore()
        XCTAssertTrue(store.isPresented)
        XCTAssertFalse(store.isMinimized)

        store.closeAllTabs()
        XCTAssertTrue(store.tabs.isEmpty)
        XCTAssertNil(store.activeTabID)
        XCTAssertFalse(store.isPresented)
        XCTAssertFalse(store.isMinimized)

        // Closing the last tab individually keeps the browser open (Safari-like tabs overview).
        let solo = store.openNewTab()
        XCTAssertTrue(store.isPresented)
        store.closeTab(solo.id)
        XCTAssertTrue(store.tabs.isEmpty)
        XCTAssertNil(store.activeTabID)
        XCTAssertTrue(store.isPresented)
        XCTAssertFalse(store.isMinimized)
    }

    func testQuoteMessageFormattingUTF16Offsets() {
        let quote = "Привет 🌍 мир"
        let url = URL(string: "https://zeyt.org/privacy")!
        let formatted = BrowserQuoteMessage.format(quote: "  \(quote)\n", url: url)
        XCTAssertNotNil(formatted)
        XCTAssertEqual(formatted?.text, "\(quote)\n\nhttps://zeyt.org/privacy")
        XCTAssertEqual(formatted?.entities, [TextEntity(type: "blockquote", offset: 0, length: quote.utf16.count)])
    }

    func testBookmarksHistoryPrivateTabsAndDownloads() {
        let prefs = MemoryBrowserPreferences(openLinksInApp: true, searchEngine: .duckDuckGo)
        let disk = MemoryBrowserDataStore()
        let store = BrowserStore(account: "acc-1", preferences: prefs, storage: disk)

        let url1 = URL(string: "https://zeyt.org/")!
        let url2 = URL(string: "https://swift.org/docs")!

        // Bookmarks toggle & persist.
        XCTAssertFalse(store.isBookmarked(url1))
        XCTAssertTrue(store.toggleBookmark(url: url1, title: "Zeyt"))
        XCTAssertTrue(store.isBookmarked(URL(string: "https://zeyt.org")))
        XCTAssertEqual(disk.stored.bookmarks.count, 1)
        XCTAssertFalse(store.toggleBookmark(url: url1, title: "Zeyt"))
        XCTAssertTrue(store.bookmarks.isEmpty)

        // History skips private tabs and deduplicates regular visits.
        store.recordVisit(url: url1, title: "Zeyt", isPrivate: true)
        XCTAssertTrue(store.history.isEmpty)
        store.recordVisit(url: url1, title: "Zeyt", isPrivate: false)
        store.recordVisit(url: url2, title: "Swift Docs", isPrivate: false)
        store.recordVisit(url: url1, title: "Zeyt Home", isPrivate: false)
        XCTAssertEqual(store.history.count, 2)
        XCTAssertEqual(store.history.first?.title, "Zeyt Home")
        XCTAssertEqual(store.filteredHistory(query: "swift").count, 1)

        // Private tabs are isolated from regular tabs.
        let regTab = store.openURL(url1, isPrivate: false)
        let privTab = store.openNewTab(isPrivate: true)
        XCTAssertEqual(store.tabs(isPrivate: false).map(\.id), [regTab.id])
        XCTAssertEqual(store.tabs(isPrivate: true).map(\.id), [privTab.id])
        store.closeTabs(isPrivate: true)
        XCTAssertTrue(store.tabs(isPrivate: true).isEmpty)
        XCTAssertEqual(store.activeTabID, regTab.id)

        // Download lifecycle.
        let dlID = store.beginDownload(fileName: "guide.pdf", sourceURL: url2)
        store.updateDownload(dlID, bytesWritten: 50, totalBytes: 100)
        XCTAssertEqual(store.downloads.first?.progress, 0.5)
        let local = URL(fileURLWithPath: "/tmp/guide.pdf")
        store.finishDownload(dlID, localURL: local)
        XCTAssertEqual(store.downloads.first?.status, .completed)
        XCTAssertEqual(store.downloads.first?.localURL, local)

        // Teardown with wipeDisk clears persisted data on sign-out.
        store.teardown(wipeDisk: true)
        XCTAssertTrue(disk.cleared)
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertTrue(store.bookmarks.isEmpty)
        XCTAssertTrue(store.downloads.isEmpty)
    }

    func testTrackingProtectionRulesAndURLCleaning() throws {
        // Generated WebKit rule list must be valid JSON with no unsupported '|' alternation.
        let json = BrowserProtectionRules.compiledJSON()
        XCTAssertFalse(json.contains("|"))
        let data = try XCTUnwrap(json.data(using: .utf8))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertGreaterThan(parsed.count, 100)
        for rule in parsed {
            XCTAssertNotNil(rule["trigger"])
            XCTAssertNotNil(rule["action"])
        }

        // URL tracking parameter stripping keeps real query parameters and fragments intact.
        let dirty = URL(string: "https://example.com/article?id=42&utm_source=tg&fbclid=abc&yclid=99#top")!
        let clean = BrowserURLCleaner.stripTrackingParameters(from: dirty)
        XCTAssertEqual(clean.absoluteString, "https://example.com/article?id=42#top")

        let onlyTracking = URL(string: "https://zeyt.org/?utm_medium=social&gclid=123")!
        XCTAssertEqual(BrowserURLCleaner.stripTrackingParameters(from: onlyTracking).absoluteString, "https://zeyt.org/")

        // Per-site exceptions toggle and reset cleanly.
        let prefs = MemoryBrowserPreferences()
        let store = BrowserStore(account: "acc-1", preferences: prefs, storage: MemoryBrowserDataStore())
        let siteURL = URL(string: "https://www.example.com/page")!
        let otherURL = URL(string: "https://zeyt.org/")!

        XCTAssertTrue(store.isProtectionActive(for: siteURL))
        XCTAssertFalse(store.toggleProtection(forHost: "www.example.com"))
        XCTAssertFalse(store.isProtectionActive(for: siteURL))
        XCTAssertTrue(store.isProtectionActive(for: otherURL))
        XCTAssertEqual(store.protectionDisabledHosts, ["example.com"])

        // When protection is disabled for a host, cleanURLForSharing leaves its URL untouched.
        XCTAssertEqual(store.cleanURLForSharing(dirty), dirty)
        store.clearProtectionExceptions()
        XCTAssertTrue(store.isProtectionActive(for: siteURL))
        XCTAssertEqual(store.cleanURLForSharing(dirty), clean)
    }

    func testFilterManifestValidationAndOrdering() throws {
        let validSHA = String(repeating: "a", count: 64)
        let newerSHA = String(repeating: "b", count: 64)
        let base = BrowserFilterManifest(
            version: 1,
            sha256: validSHA,
            rulesCount: 85_000,
            updatedAt: "2026-12-09T02:00:00Z",
            url: URL(string: "https://zeyt.org/browser/filters/protection-rules.zlib")!
        )
        XCTAssertTrue(base.isValid)
        XCTAssertEqual(base.storeIdentifier, "zeyt.browser.protection.\(String(repeating: "a", count: 12))")

        let newer = BrowserFilterManifest(
            version: 1,
            sha256: newerSHA,
            rulesCount: 86_000,
            updatedAt: "2026-12-10T02:00:00Z",
            url: URL(string: "https://cdn.zeyt.org/browser/filters/protection-rules.zlib")!
        )
        XCTAssertTrue(newer.isValid)
        XCTAssertTrue(newer.isNewer(than: base))
        XCTAssertFalse(base.isNewer(than: newer))
        XCTAssertFalse(base.isNewer(than: base))

        // Reject HTTP, third-party hosts, bad SHA-256, and excessive rule counts.
        let httpBad = BrowserFilterManifest(
            version: 1,
            sha256: validSHA,
            rulesCount: 100,
            updatedAt: "2026-12-09T02:00:00Z",
            url: URL(string: "http://zeyt.org/browser/filters/protection-rules.zlib")!
        )
        XCTAssertFalse(httpBad.isValid)

        let thirdPartyBad = BrowserFilterManifest(
            version: 1,
            sha256: validSHA,
            rulesCount: 100,
            updatedAt: "2026-12-09T02:00:00Z",
            url: URL(string: "https://evil-zeyt.org/rules.zlib")!
        )
        XCTAssertFalse(thirdPartyBad.isValid)

        let badSHA = BrowserFilterManifest(
            version: 1,
            sha256: "not-a-sha256",
            rulesCount: 100,
            updatedAt: "2026-12-09T02:00:00Z",
            url: URL(string: "https://zeyt.org/browser/filters/protection-rules.zlib")!
        )
        XCTAssertFalse(badSHA.isValid)
    }

    func testBackgroundTabsShareFormattingAndLibrarySearch() {
        let prefs = MemoryBrowserPreferences(openLinksInApp: true, searchEngine: .duckDuckGo)
        let store = BrowserStore(account: "acc-1", preferences: prefs, storage: MemoryBrowserDataStore())
        let origin = BrowserOrigin(conversationID: "42", conversationName: "Design", messageID: "901")

        // Background tabs open minimized without popping full-screen.
        let url1 = URL(string: "https://zeyt.org/docs")!
        let url2 = URL(string: "https://swift.org/blog")!
        let tab1 = store.openInBackground(url1, origin: origin)
        XCTAssertFalse(store.isPresented)
        XCTAssertTrue(store.isMinimized)
        XCTAssertEqual(store.activeTabID, tab1.id)
        XCTAssertEqual(tab1.origin, origin)

        let tab2 = store.openInBackground(url2, origin: origin)
        XCTAssertFalse(store.isPresented)
        XCTAssertTrue(store.isMinimized)
        XCTAssertEqual(store.tabs.count, 2)
        XCTAssertEqual(store.activeTabID, tab1.id)
        XCTAssertNotEqual(tab2.id, tab1.id)

        // Notes and link-with-comment formatting.
        XCTAssertEqual(BrowserShareMessage.formatNote(title: "Zeyt Docs", url: url1), "Zeyt Docs\nhttps://zeyt.org/docs")
        XCTAssertEqual(BrowserShareMessage.formatNote(title: "zeyt.org", url: url1), "https://zeyt.org/docs")
        XCTAssertEqual(BrowserShareMessage.formatLink(url: url1, comment: "Check this"), "Check this\nhttps://zeyt.org/docs")

        // Quote + comment preserves exact UTF-16 blockquote entity range.
        let quote = BrowserQuoteMessage.format(quote: "Важный абзац", url: url1, comment: "Вот ответ")
        XCTAssertEqual(quote?.text, "Важный абзац\n\nВот ответ\n\nhttps://zeyt.org/docs")
        XCTAssertEqual(quote?.entities, [TextEntity(type: "blockquote", offset: 0, length: "Важный абзац".utf16.count)])

        // Library search prioritizes bookmarks, deduplicates, and never indexes private visits.
        _ = store.toggleBookmark(url: url1, title: "Zeyt Docs")
        store.recordVisit(url: url1, title: "Zeyt Docs", isPrivate: false)
        store.recordVisit(url: url2, title: "Swift Blog", isPrivate: false)
        store.recordVisit(url: URL(string: "https://secret.example.com")!, title: "Secret Swift", isPrivate: true)

        let results = store.searchLibrary(query: "zeyt", limit: 3)
        XCTAssertEqual(results.count, 1)
        XCTAssertTrue(results[0].isBookmark)

        let swiftResults = store.searchLibrary(query: "swift", limit: 3)
        XCTAssertEqual(swiftResults.map(\.url), [url2])
        XCTAssertFalse(swiftResults[0].isBookmark)
    }

    func testCleanURLForSharingComposesWithWatchURLCanonicalization() {
        let prefs = MemoryBrowserPreferences(openLinksInApp: true, searchEngine: .duckDuckGo)
        let store = BrowserStore(account: "acc-1", preferences: prefs, storage: MemoryBrowserDataStore())

        let sharedDesktop = URL(string: "https://www.youtube.com/watch?v=abc123XYZ&utm_source=zeyt&fbclid=999")!
        let mobileRedirect = URL(string: "https://m.youtube.com/watch?v=abc123XYZ&feature=share&si=tok")!

        // With tracking protection enabled, cleanURLForSharing strips tracking params and matches mobile redirect canonically
        let cleanedDesktop = store.cleanURLForSharing(sharedDesktop)
        XCTAssertEqual(cleanedDesktop.absoluteString, "https://www.youtube.com/watch?v=abc123XYZ")
        XCTAssertTrue(WatchURLNormalizer.isEquivalent(cleanedDesktop, mobileRedirect))

        // Even if protection is disabled for youtube.com, WatchURLNormalizer still prevents redirect loops
        _ = store.toggleProtection(forHost: "youtube.com")
        let untouchedDesktop = store.cleanURLForSharing(sharedDesktop)
        XCTAssertEqual(untouchedDesktop, sharedDesktop)
        XCTAssertTrue(WatchURLNormalizer.isEquivalent(untouchedDesktop, mobileRedirect))
    }

    // MARK: - Addresses

    func testAddressParsingOfHostsNumbersAndEmails() {
        func direct(_ text: String) -> String? { BrowserAddress.directURL(from: text)?.absoluteString }
        XCTAssertEqual(direct("192.168.1.1"), "http://192.168.1.1")
        XCTAssertEqual(direct("192.168.1.1:8080/a"), "http://192.168.1.1:8080/a")
        XCTAssertEqual(direct("[::1]:8080"), "http://[::1]:8080")
        XCTAssertEqual(direct("example.com?q=1"), "https://example.com?q=1")
        XCTAssertEqual(direct("example.com:3000/x#y"), "https://example.com:3000/x#y")
        XCTAssertEqual(direct("https://example.com/100%25?a=%20b"), "https://example.com/100%25?a=%20b")
        for text in ["3.14", "2.0", "1.2.3.4.5", "name@example.com", "a..b.com", "hello,world.com", "data:text/html,x", "JavaScript:alert(1)", "blob:https://a.com/1", "pairx://join/x", "tel:123", "https:example.com"] {
            XCTAssertNil(direct(text), text)
        }
    }

    func testInternationalHosts() {
        // Typed in letters, loaded in the ASCII form, shown in letters again.
        let site = BrowserAddress.directURL(from: "Пример.рф/путь")
        XCTAssertEqual(site?.absoluteString, "https://xn--e1afmkfd.xn--p1ai/%D0%BF%D1%83%D1%82%D1%8C")
        XCTAssertEqual(BrowserAddress.displayHost(for: site), "пример.рф")
        XCTAssertEqual(BrowserAddress.directURL(from: "xn--e1afmkfd.xn--p1ai")?.host, "xn--e1afmkfd.xn--p1ai")
        XCTAssertEqual(BrowserAddress.directURL(from: "bücher.de")?.host, "xn--bcher-kva.de")
        XCTAssertEqual(BrowserAddress.displayHost(for: URL(string: "https://www.xn--e1afmkfd.com")), "пример.com")

        // Look-alikes never read as the real site: Cyrillic "арр" and "сосо", a mixed "аpple", and any script but Cyrillic.
        for host in ["арр.com", "сосо.com", "аpple.com", "bücher.de", "ɡoogle.com"] {
            let shown = BrowserAddress.displayHost(for: BrowserAddress.directURL(from: host))
            XCTAssertTrue(shown.hasPrefix("xn--"), "\(host) → \(shown)")
        }
        XCTAssertEqual(BrowserAddress.displayHost(for: URL(string: "https://google.com@evil.example/login")), "evil.example")
        XCTAssertNil(Punycode.decode("99999999999999"))
        for label in ["пример", "bücher", "日本語", "қазақстан", "a", "-а-"] {
            XCTAssertEqual(Punycode.encode(label).flatMap(Punycode.decode), label)
        }
        XCTAssertEqual(Punycode.encode("日本語"), "wgv71a119e")
    }

    func testPagesThatDifferOnlyByLetterCaseAreDifferent() {
        let store = BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: MemoryBrowserDataStore())
        let one = URL(string: "https://www.youtube.com/watch?v=aBcD")!, two = URL(string: "https://WWW.youtube.com/watch?v=AbCd")!
        store.recordVisit(url: one, title: "One", isPrivate: false)
        store.recordVisit(url: two, title: "Two", isPrivate: false)
        XCTAssertEqual(store.history.map(\.title), ["Two", "One"])
        store.toggleBookmark(url: one, title: "One")
        XCTAssertFalse(store.isBookmarked(two))
        XCTAssertNotEqual(store.openInBackground(one).id, store.openInBackground(two).id)
        XCTAssertEqual(BrowserAddress.pageKey(URL(string: "HTTPS://Example.com/")!), "https://example.com")
    }

    // MARK: - Tabs

    func testFirstSearchFromPrivateTabStaysPrivate() {
        let store = BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: MemoryBrowserDataStore())
        let regular = store.openURL(URL(string: "https://zeyt.org")!)
        let privateTab = store.openURL(URL(string: "https://example.com")!, isPrivate: true)
        XCTAssertNil(store.submitAddress("secret words"))
        let continued = store.chooseEngine(.duckDuckGo)
        XCTAssertEqual(continued?.id, privateTab.id)
        XCTAssertEqual(continued?.url?.host, "duckduckgo.com")
        XCTAssertEqual(store.tabs(isPrivate: false).map(\.id), [regular.id])

        // From a chat, asked for in private: a new private tab, also when a regular empty one is on screen.
        let other = BrowserStore(account: "acc-2", preferences: MemoryBrowserPreferences(), storage: MemoryBrowserDataStore())
        other.openNewTab()
        XCTAssertNil(other.search("secret", isPrivate: true))
        XCTAssertEqual(other.chooseEngine(.google)?.isPrivate, true)
        XCTAssertNil(other.tabs(isPrivate: false).first?.url)
    }

    func testAddressStaysUntilTheNewPageReplacesIt() {
        let store = BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(searchEngine: .google), storage: MemoryBrowserDataStore())
        let first = URL(string: "https://first.example/")!, second = URL(string: "https://second.example/")!
        let tab = store.openNewTab()
        XCTAssertEqual(store.submitAddress("https://first.example/"), first)
        XCTAssertEqual(store.activeTab?.url, first)
        store.updateTab(tab.id, url: first, title: "First", canGoBack: false, canGoForward: false, isLoading: false, progress: 1, isSecure: true)
        XCTAssertEqual(store.submitAddress("https://second.example/"), second)
        XCTAssertEqual(store.activeTab?.url, first)
        // The next page has no title yet: not under the first one's name.
        store.updateTab(tab.id, url: second, title: "", canGoBack: true, canGoForward: false, isLoading: true, progress: 0.4, isSecure: true)
        XCTAssertEqual(store.activeTab?.displayTitle, "second.example")
    }

    func testProtectedTabsAreNeitherFrozenNorClosed() {
        let store = BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: MemoryBrowserDataStore())
        let base = Date(timeIntervalSince1970: 1_000)
        let watched = store.openURL(URL(string: "https://example.com/watch")!, now: base)
        store.protectedTabIDs = [watched.id]
        for i in 1...BrowserStore.maxTabs { store.openURL(URL(string: "https://example.com/\(i)")!, now: base.addingTimeInterval(Double(i))) }
        XCTAssertEqual(store.tabs.count, BrowserStore.maxTabs)
        XCTAssertTrue(store.tabs.contains { $0.id == watched.id })
        let frozen = store.evictionCandidates(liveIDs: Set(store.tabs.map(\.id)), keeping: 1)
        XCTAssertFalse(frozen.contains(watched.id))
        XCTAssertFalse(frozen.contains(store.activeTabID!))
    }

    func testRegularTabsComeBackAfterRestartPrivateOnesDoNot() {
        let disk = MemoryBrowserDataStore()
        let store = BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: disk, restoresTabs: true)
        let origin = BrowserOrigin(conversationID: "7", conversationName: "Design", messageID: "9")
        let first = store.openURL(URL(string: "https://example.com/a")!, origin: origin)
        let second = store.openURL(URL(string: "https://example.com/b")!)
        store.openURL(URL(string: "https://secret.example/")!, isPrivate: true)
        store.openNewTab()
        store.selectTab(first.id)
        XCTAssertFalse(String(data: try! JSONEncoder().encode(disk.stored), encoding: .utf8)!.contains("secret"))

        let next = BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: disk, restoresTabs: true)
        XCTAssertEqual(next.tabs.map(\.id), [first.id, second.id])
        XCTAssertEqual(next.activeTabID, first.id)
        XCTAssertEqual(next.activeTab?.origin, origin)
        XCTAssertTrue(next.isMinimized)
        XCTAssertFalse(next.isPresented)

        // Where tabs are not restored, saving a bookmark does not lose them.
        BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: disk).toggleBookmark(url: first.url!, title: "A")
        XCTAssertEqual(disk.stored.tabs.count, 2)

        // Closing the app is not closing the tabs; closing the tabs is.
        next.teardown()
        XCTAssertEqual(disk.stored.tabs.count, 2)
        let last = BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: disk, restoresTabs: true)
        last.closeAllTabs()
        XCTAssertTrue(disk.stored.tabs.isEmpty)
        XCTAssertTrue(BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: disk).tabs.isEmpty)
    }

    // MARK: - Saved data

    private final class LockedBrowserDataStore: BrowserDataStoring {
        var readable = false
        var stored: BrowserPersistedData
        init(_ stored: BrowserPersistedData) { self.stored = stored }
        func load() -> BrowserPersistedData? { readable ? stored : nil }
        func save(_ data: BrowserPersistedData) { stored = data }
        func clear() {}
    }

    func testDataUnreadableBeforeFirstUnlockIsNotOverwritten() {
        let saved = BrowserBookmark(url: URL(string: "https://saved.example")!, title: "Saved")
        let disk = LockedBrowserDataStore(BrowserPersistedData(bookmarks: [saved]))
        let store = BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: disk)
        store.toggleBookmark(url: URL(string: "https://new.example")!, title: "New")
        XCTAssertEqual(disk.stored.bookmarks, [saved])
        disk.readable = true
        store.reloadIfNeeded()
        XCTAssertEqual(store.bookmarks.map(\.title), ["New", "Saved"])
        store.recordVisit(url: URL(string: "https://visited.example")!, title: "", isPrivate: false)
        XCTAssertEqual(disk.stored.bookmarks.map(\.title), ["New", "Saved"])
    }

    func testFileStoreKeepsGoodEntriesAndSetsDamagedFilesAside() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("browser-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = FileBrowserDataStore(account: "a/../b", directory: directory)
        XCTAssertEqual(disk.load(), BrowserPersistedData())
        let good = BrowserBookmark(url: URL(string: "https://good.example")!, title: "Good")
        for i in 0..<50 { disk.save(BrowserPersistedData(bookmarks: [BrowserBookmark(url: good.url, title: "\(i)")])) }
        disk.save(BrowserPersistedData(bookmarks: [good]))
        disk.flush()
        XCTAssertEqual(disk.load()?.bookmarks, [good])
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.map(\.lastPathComponent), ["a____b.json"])

        // One bad entry costs only itself; a file from before tabs were saved still opens.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: files[0])) as? [String: Any])
        json["bookmarks"] = (json["bookmarks"] as! [Any]) + [["id": "broken"]]
        json["tabs"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: files[0])
        XCTAssertEqual(disk.load()?.bookmarks, [good])

        try Data("not json".utf8).write(to: files[0])
        XCTAssertEqual(disk.load(), BrowserPersistedData())
        XCTAssertTrue(FileManager.default.fileExists(atPath: files[0].appendingPathExtension("damaged").path))
        disk.clear()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testVisitsGetTheirLateTitles() {
        let store = BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: MemoryBrowserDataStore())
        let url = URL(string: "https://example.com/v")!
        store.recordVisit(url: url, title: "", isPrivate: false)
        store.updateVisitTitle(url: url, title: "Video", isPrivate: true)
        XCTAssertEqual(store.history.first?.title, "")
        store.updateVisitTitle(url: url, title: "Video", isPrivate: false)
        store.recordVisit(url: url, title: "", isPrivate: false)
        XCTAssertEqual(store.history.map(\.title), ["Video"])
        store.recordVisit(url: URL(string: "https://example.com/?" + String(repeating: "a", count: 9_000))!, title: "Long", isPrivate: false)
        XCTAssertEqual(store.history.count, 1)
    }

    func testPrivateProtectionExceptionsAreNotWrittenDown() {
        let prefs = MemoryBrowserPreferences()
        let store = BrowserStore(account: "acc-1", preferences: prefs, storage: MemoryBrowserDataStore())
        let url = URL(string: "https://example.com")!
        let tab = store.openURL(url, isPrivate: true)
        XCTAssertFalse(store.toggleProtection(forHost: "example.com", isPrivate: true))
        XCTAssertFalse(store.isProtectionActive(for: url, isPrivate: true))
        XCTAssertTrue(store.isProtectionActive(for: url))
        XCTAssertEqual(prefs.protectionDisabledHosts, [])
        store.closeTab(tab.id)
        XCTAssertTrue(store.isProtectionActive(for: url, isPrivate: true))

        // A site written in letters is the same site as in its ASCII form.
        store.toggleProtection(forHost: "пример.рф")
        XCTAssertFalse(store.isProtectionActive(for: URL(string: "https://www.xn--e1afmkfd.xn--p1ai/x")))
        store.teardown(wipeDisk: true)
        XCTAssertEqual(prefs.protectionDisabledHosts, [])
        let demo = BrowserStore(account: "demo", preview: true, preferences: prefs, storage: MemoryBrowserDataStore())
        demo.toggleProtection(forHost: "example.com")
        demo.teardown(wipeDisk: true)
        XCTAssertEqual(prefs.protectionDisabledHosts, [])
    }

    func testDownloadNames() {
        XCTAssertEqual(BrowserDownloadName.safe("../../Library/Preferences/x.plist"), "x.plist")
        XCTAssertEqual(BrowserDownloadName.safe("..\\..\\evil.exe"), "evil.exe")
        XCTAssertEqual(BrowserDownloadName.safe(".htaccess"), "htaccess")
        XCTAssertEqual(BrowserDownloadName.safe("/"), "download")
        XCTAssertEqual(BrowserDownloadName.safe(" \u{0}\n. "), "download")
        XCTAssertEqual(BrowserDownloadName.safe("report\u{202E}fdp.exe"), "reportfdp.exe")
        let long = BrowserDownloadName.safe(String(repeating: "Отчёт ", count: 60) + ".pdf")
        XCTAssertLessThanOrEqual(long.utf8.count, 200)
        XCTAssertTrue(long.hasSuffix(".pdf"))
        XCTAssertEqual(BrowserDownloadName.unique("a.pdf") { ["a.pdf", "a 2.pdf"].contains($0) }, "a 3.pdf")
        XCTAssertEqual(BrowserDownloadName.unique("a") { $0 == "a" }, "a 2")
    }

    func testPublicSitesAreAskedOverHTTPS() {
        func secured(_ text: String) -> String { BrowserAddress.secured(URL(string: text)!).absoluteString }
        XCTAssertEqual(secured("http://example.com/a?b=1#c"), "https://example.com/a?b=1#c")
        XCTAssertEqual(secured("http://example.com:80/"), "https://example.com/")
        for kept in ["https://example.com/", "http://example.com:8080/", "http://localhost/", "http://router/", "http://tv.local/", "http://192.168.0.1/", "http://[::1]/"] {
            XCTAssertEqual(secured(kept), kept)
        }
    }

    func testPageErrorsSpeakTheAppsLanguage() {
        func message(_ code: Int) -> String { BrowserPageError.message(for: NSError(domain: NSURLErrorDomain, code: code)) }
        XCTAssertEqual(message(NSURLErrorCannotFindHost), Strings.Browser.errorNotFound)
        XCTAssertEqual(message(NSURLErrorServerCertificateUntrusted), Strings.Browser.errorInsecure)
        XCTAssertEqual(message(NSURLErrorAppTransportSecurityRequiresSecureConnection), Strings.Browser.loadFailed)
        XCTAssertEqual(message(NSURLErrorNotConnectedToInternet), Strings.Apps.offline)
    }

    func testMinimizingEmptyTabsLeavesNothing() {
        let store = BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: MemoryBrowserDataStore())
        store.openNewTab()
        store.openNewTab()
        // A room's empty tab waits for its page.
        store.minimize()
        XCTAssertTrue(store.isMinimized)
        store.minimize(droppingEmptyTabs: true)
        XCTAssertTrue(store.tabs.isEmpty)
        XCTAssertFalse(store.isMinimized)
        store.openURL(URL(string: "https://example.com")!)
        store.openNewTab()
        store.minimize(droppingEmptyTabs: true)
        XCTAssertEqual(store.tabs.count, 2)
        XCTAssertTrue(store.isMinimized)
    }

    func testPrivateSuggestionsLeaveTheHistoryOut() {
        let store = BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: MemoryBrowserDataStore())
        store.recordVisit(url: URL(string: "https://swift.org")!, title: "Swift", isPrivate: false)
        store.toggleBookmark(url: URL(string: "https://swift.example")!, title: "Swift notes")
        XCTAssertEqual(store.searchLibrary(query: "swift").count, 2)
        XCTAssertEqual(store.searchLibrary(query: "swift", includingHistory: false).map(\.isBookmark), [true])
    }

    func testOneWatchStatusForEveryPlace() {
        func text(_ phase: WatchRoomPhase, _ names: [String] = [], loading: Bool = false) -> String {
            BrowserWatchStatusText.text(phase: phase, bufferingNames: names, pageLoading: loading)
        }
        XCTAssertEqual(text(.connecting, loading: true), Strings.Browser.watchConnecting)
        XCTAssertEqual(text(.connected), Strings.Browser.watchSynced)
        XCTAssertEqual(text(.connected, loading: true), Strings.Browser.watchSyncingPage)
        XCTAssertEqual(text(.connected, ["Anna"]), Strings.Browser.watchBufferingOne("Anna"))
        XCTAssertEqual(text(.connected, ["Anna", "Oleg"]), Strings.Browser.watchBufferingMany(2))
    }

    func testOnlyTheRoomsOwnTabLooksShared() {
        let room = BrowserTab(url: URL(string: "https://example.com/film")), other = BrowserTab(url: URL(string: "https://example.com/mail"))
        let secret = BrowserTab(id: room.id, url: room.url, isPrivate: true)
        func place(_ tab: BrowserTab?, _ phase: WatchRoomPhase = .connected, room id: UUID? = nil) -> BrowserRoomPlace {
            .of(tab, roomTabID: id ?? room.id, phase: phase)
        }
        XCTAssertEqual(place(room), .here)
        XCTAssertEqual(place(room, .reconnecting), .here)
        XCTAssertEqual(place(other), .elsewhere)
        XCTAssertEqual(place(BrowserTab(isPrivate: true)), .elsewhere)
        XCTAssertEqual(place(secret), .elsewhere)
        XCTAssertEqual(place(nil), .elsewhere)
        XCTAssertEqual(place(room, .idle), .none)
        XCTAssertEqual(place(other, .idle), .none)
        XCTAssertEqual(BrowserRoomPlace.of(room, roomTabID: nil, phase: .connected), .none)
    }

    func testRoomsAreForPeople() {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false, group: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        let store = ChatStore(account: "preview", demo: .data, dependencies: dependencies)
        let person = Conversation(id: "1", peer_id: "7", name: "Anna")
        var bot = person, saved = person, blocked = person
        bot.peer_is_bot = true
        saved.is_saved = true
        blocked.blocked = true
        XCTAssertTrue(store.canWatchTogether(in: person))
        for chat in [bot, saved, blocked] { XCTAssertFalse(store.canWatchTogether(in: chat)) }
        // A link still goes to a bot.
        XCTAssertTrue(store.canSendBrowserMessage(to: bot))
    }

    // MARK: - Found by the review of 12.12

    func testARedirectBackToHTTPIsRetriedOnceWhateverItsAddress() {
        var fallback = BrowserHTTPSFallback()
        XCTAssertEqual(fallback.start(URL(string: "https://loop.example/")!).absoluteString, "https://loop.example/")
        var loads = 0
        for sid in 1...50 where fallback.retry(after: URL(string: "http://loop.example/?sid=\(sid)")!, method: "GET") != nil { loads += 1 }
        XCTAssertEqual(loads, 1)
        // A person's «Retry» gives one more try, not an endless row of them.
        fallback.startAgain()
        XCTAssertNotNil(fallback.retry(after: URL(string: "http://loop.example/?sid=51")!, method: nil))
        XCTAssertNil(fallback.retry(after: URL(string: "http://loop.example/?sid=52")!, method: nil))
    }

    func testSecurePagesThatSendThemselvesBackToHTTPEndOnTheErrorScreen() {
        // The same address: the page has just opened, opening it again changes nothing.
        var same = BrowserHTTPSFallback()
        same.committed(URL(string: "https://back.example/a")!)
        XCTAssertNil(same.retry(after: URL(string: "http://back.example/a")!, method: "GET"))
        XCTAssertNotNil(same.retry(after: URL(string: "http://back.example/b")!, method: "GET"))
        // Another address each time, and every one of them opens.
        var changing = BrowserHTTPSFallback()
        let start = Date(timeIntervalSince1970: 1_000)
        var loads = 0
        for sid in 1...200 {
            guard let next = changing.retry(after: URL(string: "http://back.example/?sid=\(sid)")!, method: "GET", now: start.addingTimeInterval(Double(sid) / 20)) else { continue }
            loads += 1
            changing.committed(next)
        }
        XCTAssertEqual(loads, BrowserPromptLimiter.limit)
        // Ordinary browsing over such links is not held up.
        changing.committed(URL(string: "https://elsewhere.example")!)
        XCTAssertNotNil(changing.retry(after: URL(string: "http://old.example/")!, method: "GET", now: start.addingTimeInterval(60)))
    }

    func testASiteThatMovesToWWWOverHTTPOpens() {
        func url(_ text: String) -> URL { URL(string: text)! }
        var fallback = BrowserHTTPSFallback()
        XCTAssertEqual(fallback.start(url("http://site.example/")), url("https://site.example/"))
        XCTAssertEqual(fallback.retry(after: url("http://www.site.example/"), method: "GET"), url("https://www.site.example/"))
        // The same when a page leads there by itself, and that is one navigation, not two.
        var page = BrowserHTTPSFallback()
        let now = Date(timeIntervalSince1970: 1_000)
        for _ in 0..<BrowserPromptLimiter.limit {
            page.committed(url("https://start.example/"))
            XCTAssertNotNil(page.retry(after: url("http://site.example/"), method: "GET", now: now))
            XCTAssertNotNil(page.retry(after: url("http://www.site.example/"), method: "GET", now: now))
        }
        // Back to a host that was tried: refused, and now the reason is known.
        XCTAssertNil(page.retry(after: url("http://site.example/again"), method: "GET", now: now))
        XCTAssertEqual(page.message("x", code: NSURLErrorAppTransportSecurityRequiresSecureConnection), Strings.Browser.errorHttpOnly)
        // Two sites that send the person to each other, or a new host every time, end as well.
        var chain = BrowserHTTPSFallback()
        _ = chain.start(url("http://h0.example/"))
        let hops = (1...50).filter { chain.retry(after: url("http://h\($0).example/"), method: "GET") != nil }.count
        XCTAssertEqual(hops, BrowserHTTPSFallback.maxHops - 1)
        XCTAssertEqual(chain.message("x", code: NSURLErrorAppTransportSecurityRequiresSecureConnection), "x", "the last host was never asked over HTTPS")
    }

    func testWhatThePersonOpensIsAlwaysTriedOverHTTPS() {
        func url(_ text: String) -> URL { URL(string: text)! }
        // An old link to the page that is open, and any number of old links in a row: each is a tap.
        var fallback = BrowserHTTPSFallback()
        fallback.committed(url("https://example.com/"))
        fallback.personNavigated()
        XCTAssertNotNil(fallback.retry(after: url("http://example.com/"), method: "GET"))
        for i in 0..<20 {
            fallback.committed(url("https://example.com/\(i)"))
            fallback.personNavigated()
            XCTAssertNotNil(fallback.retry(after: url("http://example.com/\(i + 1)"), method: "GET"), "\(i)")
            XCTAssertNil(fallback.retry(after: url("http://example.com/\(i + 1)"), method: "GET"), "one try each")
        }
        // Retry after a page used up what it may do by itself.
        fallback.committed(url("https://example.com/a"))
        XCTAssertNil(fallback.retry(after: url("http://example.com/a"), method: "GET"))
        XCTAssertEqual(fallback.message("x", code: NSURLErrorAppTransportSecurityRequiresSecureConnection), "x", "the site has a secure connection")
        fallback.startAgain()
        XCTAssertNotNil(fallback.retry(after: url("http://example.com/a"), method: "GET"))
        // Now HTTPS was asked and led back to HTTP.
        XCTAssertEqual(fallback.message("x", code: NSURLErrorAppTransportSecurityRequiresSecureConnection), Strings.Browser.errorHttpOnly)
    }

    func testAnEndlessAddressIsNeverShownUnderThePreviousSite() {
        let store = BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: MemoryBrowserDataStore())
        let tab = store.openURL(URL(string: "https://bank.example/")!)
        func update(_ text: String, _ title: String) {
            store.updateTab(tab.id, url: URL(string: text)!, title: title, canGoBack: false, canGoForward: false, isLoading: false, progress: 1, isSecure: true)
        }
        update("https://bank.example/", "Bank")
        update("https://evil.example:8443/?" + String(repeating: "a", count: BrowserStore.maxTabURLBytes), "Bank")
        XCTAssertEqual(store.activeTab?.url?.absoluteString, "https://evil.example:8443/")
        XCTAssertEqual(store.activeTab?.displayHost, "evil.example")
    }

    func testOneTapAnswersForOneNavigation() {
        let start = Date(timeIntervalSince1970: 1_000)
        func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        var action = BrowserPersonAction()
        XCTAssertFalse(action.take(now: at(0)))
        // The site asks its server first, then opens the page; the second page is its own idea.
        action.note(now: at(0))
        XCTAssertTrue(action.take(now: at(8)))
        XCTAssertFalse(action.take(now: at(8.1)))
        action.note(now: at(20))
        XCTAssertFalse(action.take(now: at(31)))
        // A touch may have been a scroll and answers for less; a click after it makes it a tap.
        action.note(life: BrowserPersonAction.touchLife, now: at(40))
        XCTAssertFalse(action.take(now: at(43)))
        action.note(life: BrowserPersonAction.touchLife, now: at(50))
        action.note(now: at(50.1))
        XCTAssertTrue(action.take(now: at(57)))
        // The click of a tap whose touch already opened a page is not another tap.
        action.note(life: BrowserPersonAction.touchLife, now: at(60))
        XCTAssertTrue(action.take(now: at(60)))
        action.note(now: at(60.1))
        XCTAssertFalse(action.take(now: at(60.2)))
        action.note(now: at(70))
        action.forget()
        XCTAssertFalse(action.take(now: at(70.1)))
    }

    func testOnlyAPageOnScreenIsShared() {
        let page = BrowserTab(url: URL(string: "https://example.com"))
        XCTAssertEqual(WatchRoomEntry.page(page, onScreen: true), page)
        XCTAssertNil(WatchRoomEntry.page(page, onScreen: false))
        XCTAssertNil(WatchRoomEntry.page(BrowserTab(url: page.url, isPrivate: true), onScreen: true))
        XCTAssertNil(WatchRoomEntry.page(nil, onScreen: true))
    }

    func testDialogsInARowCanBeEnded() {
        var dialogs = BrowserDialogLimiter()
        let start = Date(timeIntervalSince1970: 1_000), site = URL(string: "https://a.example/1")!
        dialogs.committed(site)
        XCTAssertEqual(dialogs.show(now: start), false)
        for i in 1...20 { XCTAssertEqual(dialogs.show(now: start.addingTimeInterval(Double(i))), true, "never refused silently") }
        dialogs.stop()
        XCTAssertNil(dialogs.show(now: start.addingTimeInterval(21)))
        // The site cannot lift it by opening its own next page; another site, or the person, can.
        dialogs.committed(URL(string: "https://www.a.example/2")!)
        XCTAssertNil(dialogs.show(now: start.addingTimeInterval(22)))
        var reloaded = dialogs
        reloaded.startAgain()
        XCTAssertNotNil(reloaded.show(now: start.addingTimeInterval(23)))
        dialogs.committed(URL(string: "https://b.example/")!)
        XCTAssertNotNil(dialogs.show(now: start.addingTimeInterval(23)))
    }

    func testWipingDropsWhatAnyStoreStillHadToWrite() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("browser-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let old = FileBrowserDataStore(account: "a", directory: directory), new = FileBrowserDataStore(account: "a", directory: directory)
        let other = FileBrowserDataStore(account: "b", directory: directory)
        let data = BrowserPersistedData(bookmarks: [BrowserBookmark(url: URL(string: "https://a.example")!, title: "A")])
        old.save(data)
        new.clear()
        old.flush()
        XCTAssertEqual(new.load(), BrowserPersistedData())
        old.save(data)
        other.save(data)
        FileBrowserDataStore.clearAll(in: directory)
        old.flush()
        other.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testASubmittedFormIsNotRepeated() {
        var fallback = BrowserHTTPSFallback()
        XCTAssertNil(fallback.retry(after: URL(string: "http://example.com/order")!, method: "POST"))
        XCTAssertNotNil(fallback.retry(after: URL(string: "http://example.com/order")!, method: "GET"))
    }

    func testASiteWithoutHTTPSKeepsItsAddressAndSaysWhy() {
        var fallback = BrowserHTTPSFallback()
        let plain = URL(string: "http://old.example/a")!
        XCTAssertEqual(fallback.start(plain).scheme, "https")
        XCTAssertEqual(fallback.original, plain)
        XCTAssertEqual(fallback.message("x", code: NSURLErrorCannotConnectToHost), Strings.Browser.errorHttpOnly)
        XCTAssertEqual(fallback.message("x", code: NSURLErrorServerCertificateHasBadDate), "x")
        XCTAssertEqual(fallback.message("x", code: NSURLErrorCannotFindHost), "x")
        XCTAssertEqual(fallback.message("x", code: NSURLErrorNotConnectedToInternet), "x")
        _ = fallback.start(URL(string: "https://new.example")!)
        XCTAssertNil(fallback.original)
        XCTAssertEqual(fallback.message("x", code: NSURLErrorCannotConnectToHost), "x")
    }

    func testAPagesEndlessAddressDoesNotCostTheBookmarks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("browser-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let disk = FileBrowserDataStore(account: "a", directory: directory)
        let store = BrowserStore(account: "a", preferences: MemoryBrowserPreferences(), storage: disk, restoresTabs: true)
        store.toggleBookmark(url: URL(string: "https://saved.example")!, title: "Saved")
        let ordinary = store.openURL(URL(string: "https://example.com/")!)
        let tab = store.openURL(URL(string: "https://bad.example/")!)
        let endless = URL(string: "https://bad.example/?" + String(repeating: "a", count: 17 * 1024 * 1024))!
        store.updateTab(tab.id, url: endless, title: String(repeating: "t", count: 100_000), canGoBack: false, canGoForward: false, isLoading: false, progress: 1, isSecure: true)
        XCTAssertLessThanOrEqual(store.activeTab!.title.count, 300)
        // Long, but not endless: the tab keeps it, the file does not.
        let long = URL(string: "https://example.com/?" + String(repeating: "b", count: 100_000))!
        store.updateTab(ordinary.id, url: long, title: "Long", canGoBack: false, canGoForward: false, isLoading: false, progress: 1, isSecure: true)
        XCTAssertFalse(store.canBookmark(long))
        XCTAssertFalse(store.toggleBookmark(url: long, title: "Long"))
        disk.flush()
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("a.json").path)[.size] as? Int)
        XCTAssertLessThan(size, 100_000)
        let next = BrowserStore(account: "a", preferences: MemoryBrowserPreferences(), storage: FileBrowserDataStore(account: "a", directory: directory), restoresTabs: true)
        XCTAssertEqual(next.bookmarks.map(\.title), ["Saved"])
        XCTAssertFalse(next.tabs.contains { $0.url == long })
    }

    func testBookmarksOutliveOversizedAndDamagedFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("browser-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("a.json"), disk = FileBrowserDataStore(account: "a", directory: directory)
        let saved = [BrowserBookmark(url: URL(string: "https://a.example/?q={[")!, title: "A \"quoted\" ]}"), BrowserBookmark(url: URL(string: "https://b.example")!, title: "\"bookmarks\":[")]
        let endless = BrowserHistoryEntry(url: URL(string: "https://bad.example/?" + String(repeating: "a", count: 17 * 1024 * 1024))!, title: "Endless")
        // A file of an earlier version, over the limit: everything but the endless entry.
        try JSONEncoder().encode(BrowserPersistedData(bookmarks: saved, history: [endless, BrowserHistoryEntry(url: URL(string: "https://c.example")!, title: "C")])).write(to: file)
        XCTAssertEqual(disk.load()?.bookmarks, saved)
        XCTAssertEqual(disk.load()?.history.map(\.title), ["C"])
        // Damaged after and inside the list.
        let list = String(data: try JSONEncoder().encode(saved), encoding: .utf8)!
        try Data("{\"bookmarks\":\(list),\"history\":[{\"broken".utf8).write(to: file)
        XCTAssertEqual(disk.load()?.bookmarks, saved)
        try Data("{\"bookmarks\":\(list.dropLast(8))".utf8).write(to: file)
        XCTAssertEqual(disk.load()?.bookmarks, [saved[0]])
        // Saved from the damage for good, not for one launch.
        XCTAssertEqual(FileBrowserDataStore(account: "a", directory: directory).load()?.bookmarks, [saved[0]])
        // Too much for one file: the bookmarks go in whatever is left out.
        let full = BrowserPersistedData(bookmarks: saved, history: [endless])
        let encoded = try XCTUnwrap(FileBrowserDataStore.encoded(full))
        XCTAssertLessThan(encoded.count, 10_000)
        XCTAssertEqual(try JSONDecoder().decode(BrowserPersistedData.self, from: encoded).bookmarks, saved)
    }

    func testClearingHistoryTakesTheDamagedCopyToo() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("browser-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("a.json"), copy = file.appendingPathExtension("damaged")
        for clear in [BrowserStore.clearHistory, BrowserStore.clearBrowsingData] {
            try Data("not json, but a visited address".utf8).write(to: file)
            let disk = FileBrowserDataStore(account: "a", directory: directory)
            let store = BrowserStore(account: "a", preferences: MemoryBrowserPreferences(), storage: disk)
            XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
            clear(store)()
            disk.flush()
            XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        }
    }

    func testAPageThatRewritesItsAddressKeepsOneLine() {
        let store = BrowserStore(account: "acc-1", preferences: MemoryBrowserPreferences(), storage: MemoryBrowserDataStore())
        for i in 0..<5 { store.recordVisit(url: URL(string: "https://site\(i).example")!, title: "\(i)", isPrivate: false) }
        var previous: URL?
        for i in 0..<500 {
            let url = URL(string: "https://map.example/@\(i)")!
            store.recordVisit(url: url, title: "Map", isPrivate: false, replacing: previous)
            previous = url
        }
        XCTAssertEqual(store.history.count, 6)
        XCTAssertEqual(store.history.first?.url.absoluteString, "https://map.example/@499")
    }

    func testAFilterListThatEndsTheAppIsGivenUpUntilTheNextOne() throws {
        let name = "browser-compile-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        // Each `begin` without `end` is a launch that did not live to see the list ready.
        BrowserFilterCompileGuard(defaults: defaults).begin("list-1")
        XCTAssertTrue(BrowserFilterCompileGuard(defaults: defaults).mayCompile("list-1"))
        BrowserFilterCompileGuard(defaults: defaults).begin("list-1")
        XCTAssertFalse(BrowserFilterCompileGuard(defaults: defaults).mayCompile("list-1"))
        // Not for good: the phone may have room again.
        XCTAssertTrue(BrowserFilterCompileGuard(defaults: defaults).mayCompile("list-1", now: Date().addingTimeInterval(BrowserFilterCompileGuard.remembered + 1)))
        XCTAssertTrue(BrowserFilterCompileGuard(defaults: defaults).mayCompile("list-2"))
        BrowserFilterCompileGuard(defaults: defaults).begin("list-2")
        BrowserFilterCompileGuard(defaults: defaults).end()
        XCTAssertTrue(BrowserFilterCompileGuard(defaults: defaults).mayCompile("list-2"))
    }

    func testSwitchingAppsDuringTheCompilationIsNotADeath() throws {
        let name = "browser-compile-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        for _ in 0..<5 {
            // Started, the person went to another app, iOS closed this one there.
            BrowserFilterCompileGuard(defaults: defaults).begin("list")
            BrowserFilterCompileGuard(defaults: defaults).suspend("list")
        }
        XCTAssertTrue(BrowserFilterCompileGuard(defaults: defaults).mayCompile("list"))
        // A real death before that still counts, and so does one after the app came back.
        BrowserFilterCompileGuard(defaults: defaults).begin("list")
        BrowserFilterCompileGuard(defaults: defaults).begin("list")
        BrowserFilterCompileGuard(defaults: defaults).suspend("list")
        XCTAssertTrue(BrowserFilterCompileGuard(defaults: defaults).mayCompile("list"))
        BrowserFilterCompileGuard(defaults: defaults).begin("list")
        XCTAssertFalse(BrowserFilterCompileGuard(defaults: defaults).mayCompile("list"))
    }

    func testOnlyListsCutOffInAnEarlierLaunchAreRemoved() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lists-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let launch = Date()
        for name in ["ContentRuleList6JiZxs", "ContentRuleList-zeyt.browser.protection.03d459a78089", "ContentRuleList-abcde", "Other"] {
            let file = directory.appendingPathComponent(name)
            try Data("x".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: launch.addingTimeInterval(-60)], ofItemAtPath: file.path)
        }
        let running = directory.appendingPathComponent("ContentRuleListAAbb11")
        try Data("x".utf8).write(to: running)
        try FileManager.default.setAttributes([.modificationDate: launch.addingTimeInterval(1)], ofItemAtPath: running.path)
        BrowserFilterCompileGuard.removeLeftovers(in: directory, before: launch)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)),
                       ["ContentRuleList-zeyt.browser.protection.03d459a78089", "ContentRuleList-abcde", "Other", "ContentRuleListAAbb11"])
    }

    func testAPageCannotAskWithoutEnd() {
        var limiter = BrowserPromptLimiter()
        let start = Date(timeIntervalSince1970: 1_000)
        XCTAssertEqual((0..<100).filter { limiter.allow(now: start.addingTimeInterval(Double($0) / 10)) }.count, BrowserPromptLimiter.limit)
        // Quiet for a while, it may ask again.
        XCTAssertTrue(limiter.allow(now: start.addingTimeInterval(BrowserPromptLimiter.period + 1)))
    }

    func testConnectionMark() {
        XCTAssertTrue(BrowserTab(url: URL(string: "http://192.168.0.1")).isInsecure)
        let secure = BrowserTab(url: URL(string: "https://example.com"), isSecure: true)
        XCTAssertFalse(secure.isInsecure)
        XCTAssertEqual(secure.connectionDescription, Strings.Browser.connectionSecure)
        XCTAssertEqual(BrowserTab(url: URL(string: "https://example.com")).connectionDescription, "")
    }

    func testFilledAddressOpensTheSamePage() {
        let url = URL(string: "https://example.com/a%20b/%D0%BF?q=1")!
        let filled = BrowserSuggestion.cleanedFillAddress(for: url, host: "example.com")
        XCTAssertEqual(BrowserAddress.directURL(from: filled), url)
    }
}
