import Foundation
import XCTest
@testable import PairxChatCore

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
        self.storage = value
    }

    func withValue<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }

    var value: Value {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }
}

@MainActor
final class BrowserSuggestionsTests: XCTestCase {

    // MARK: - OpenSearch JSON Parsing

    func testParseOpenSearchJSONValidAndFiltering() throws {
        let json = """
        ["Swift", ["  swift  ", "Swift Concurrency", "swift concurrency", "SwiftUI\\nLiquid Glass", "", "   ", 42, "Swift Package Manager", "Swift 6", "Swift Testing", "Swift Macros", "Swift Extra"]]
        """
        let data = try XCTUnwrap(json.data(using: .utf8))

        let parsed = BrowserSuggestionEngine.parseOpenSearchJSON(data, originalQuery: "swift", limit: 5)
        XCTAssertEqual(parsed, [
            "Swift Concurrency",
            "SwiftUI Liquid Glass",
            "Swift Package Manager",
            "Swift 6",
            "Swift Testing"
        ])
    }

    func testParseOpenSearchJSONMalformedAndEdgeCases() throws {
        XCTAssertEqual(BrowserSuggestionEngine.parseOpenSearchJSON(Data(), originalQuery: "test"), [])
        XCTAssertEqual(BrowserSuggestionEngine.parseOpenSearchJSON(Data("not json".utf8), originalQuery: "test"), [])
        XCTAssertEqual(BrowserSuggestionEngine.parseOpenSearchJSON(Data("{\"q\":\"test\"}".utf8), originalQuery: "test"), [])
        XCTAssertEqual(BrowserSuggestionEngine.parseOpenSearchJSON(Data("[\"only-one\"]".utf8), originalQuery: "test"), [])
        XCTAssertEqual(BrowserSuggestionEngine.parseOpenSearchJSON(Data("[\"q\", {\"not\":\"array\"}]".utf8), originalQuery: "q"), [])

        let valid = Data("[\"q\", [\"q one\", \"q two\"]]".utf8)
        XCTAssertEqual(BrowserSuggestionEngine.parseOpenSearchJSON(valid, originalQuery: "q", limit: 0), [])
    }

    // MARK: - Privacy Guards

    func testShouldFetchRemotePrivacyGuards() {
        // Private tab, preview mode, or nil search engine never send keystrokes remotely.
        XCTAssertFalse(BrowserSuggestionEngine.shouldFetchRemote(query: "swiftui", isPrivate: true, preview: false, engine: .duckDuckGo))
        XCTAssertFalse(BrowserSuggestionEngine.shouldFetchRemote(query: "swiftui", isPrivate: false, preview: true, engine: .duckDuckGo))
        XCTAssertFalse(BrowserSuggestionEngine.shouldFetchRemote(query: "swiftui", isPrivate: false, preview: false, engine: nil))

        // Length bounds: < 2 or > 160 rejected; 2 and 160 accepted.
        XCTAssertFalse(BrowserSuggestionEngine.shouldFetchRemote(query: "", isPrivate: false, preview: false, engine: .google))
        XCTAssertFalse(BrowserSuggestionEngine.shouldFetchRemote(query: " ", isPrivate: false, preview: false, engine: .google))
        XCTAssertFalse(BrowserSuggestionEngine.shouldFetchRemote(query: "s", isPrivate: false, preview: false, engine: .google))
        XCTAssertTrue(BrowserSuggestionEngine.shouldFetchRemote(query: "sw", isPrivate: false, preview: false, engine: .google))
        XCTAssertTrue(BrowserSuggestionEngine.shouldFetchRemote(query: String(repeating: "a", count: 160), isPrivate: false, preview: false, engine: .google))
        XCTAssertFalse(BrowserSuggestionEngine.shouldFetchRemote(query: String(repeating: "a", count: 161), isPrivate: false, preview: false, engine: .google))

        // URLs, schemes, localhost, IPs, emails, and bare domains never leak to autocomplete.
        let blockedInputs = [
            "https://zeyt.org",
            "http://example.com/login?token=secret",
            "HTTP://INTERNAL.CORP",
            "ftp://files.example.org/doc",
            "custom://deep-link",
            "javascript:alert(1)",
            "file:///Users/me/secret.txt",
            "localhost",
            "localhost:8080",
            "localhost/admin",
            "127.0.0.1",
            "192.168.1.1:3000/status",
            "[::1]:8080",
            "user@example.com",
            "@handle",
            "example.com",
            "example.com/path/to/page",
            "docs.zeyt.org?tab=1"
        ]
        for input in blockedInputs {
            XCTAssertFalse(
                BrowserSuggestionEngine.shouldFetchRemote(query: input, isPrivate: false, preview: false, engine: .duckDuckGo),
                "Expected remote fetch to be blocked for input: \(input)"
            )
        }

        // Normal search queries (including spaced versions with dots and Cyrillic) are permitted.
        let allowedInputs = [
            "swift concurrency",
            "swift 6.0 actors",
            "погода москва",
            "dr. house cast"
        ]
        for input in allowedInputs {
            XCTAssertTrue(
                BrowserSuggestionEngine.shouldFetchRemote(query: input, isPrivate: false, preview: false, engine: .duckDuckGo),
                "Expected remote fetch to be allowed for input: \(input)"
            )
        }
    }

    // MARK: - Remote Endpoints

    func testRemoteEndpointsForEngines() throws {
        let ddg = try XCTUnwrap(BrowserSuggestionEngine.remoteEndpoint(for: "  swift   glass ", engine: .duckDuckGo))
        XCTAssertEqual(ddg.scheme, "https")
        XCTAssertEqual(ddg.host, "duckduckgo.com")
        let ddgComponents = try XCTUnwrap(URLComponents(url: ddg, resolvingAgainstBaseURL: false))
        XCTAssertEqual(ddgComponents.path, "/ac/")
        XCTAssertEqual(ddgComponents.queryItems, [
            URLQueryItem(name: "q", value: "swift glass"),
            URLQueryItem(name: "type", value: "list")
        ])

        let google = try XCTUnwrap(BrowserSuggestionEngine.remoteEndpoint(for: "погода сегодня", engine: .google))
        XCTAssertEqual(google.scheme, "https")
        XCTAssertEqual(google.host, "suggestqueries.google.com")
        XCTAssertEqual(google.path, "/complete/search")
        let googleItems = URLComponents(url: google, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(googleItems, [
            URLQueryItem(name: "client", value: "firefox"),
            URLQueryItem(name: "q", value: "погода сегодня")
        ])

        XCTAssertNil(BrowserSuggestionEngine.remoteEndpoint(for: "   ", engine: .duckDuckGo))
    }

    // MARK: - Merging, Ranking & Fill Text

    func testMergeDirectURLFirstDedupesLocalAndRemote() {
        let local: [BrowserLibraryMatch] = [
            BrowserLibraryMatch(url: URL(string: "https://zeyt.org/")!, title: "Zeyt", host: "zeyt.org", isBookmark: true),
            BrowserLibraryMatch(url: URL(string: "https://dev.zeyt.org")!, title: "Zeyt Developers", host: "dev.zeyt.org", isBookmark: true),
            BrowserLibraryMatch(url: URL(string: "https://zeyt.org/privacy")!, title: "Privacy — Zeyt", host: "zeyt.org", isBookmark: false),
            BrowserLibraryMatch(url: URL(string: "https://zeyt.org/docs")!, title: "Zeyt Docs", host: "zeyt.org", isBookmark: false),
            BrowserLibraryMatch(url: URL(string: "https://zeyt.org/blog")!, title: "Zeyt Blog", host: "zeyt.org", isBookmark: false)
        ]

        let merged = BrowserSuggestionEngine.merge(
            query: "zeyt.org",
            localMatches: local,
            remoteQueries: ["zeyt.org", "Zeyt Developers", "zeyt messenger", "zeyt browser", "zeyt app", "zeyt extra"],
            maxTotal: 6
        )

        XCTAssertEqual(merged.count, 6)

        // 1. Direct URL first.
        if case .directURL(let url, let host) = merged[0].kind {
            XCTAssertEqual(url.absoluteString, "https://zeyt.org")
            XCTAssertEqual(host, "zeyt.org")
            XCTAssertEqual(merged[0].fillText, "zeyt.org")
        } else {
            XCTFail("Expected .directURL first, got \(merged[0].kind)")
        }

        // 2. Up to 3 local matches, with https://zeyt.org/ deduped against the direct URL.
        let localKinds = merged.filter {
            switch $0.kind {
            case .bookmark, .history: return true
            default: return false
            }
        }
        XCTAssertEqual(localKinds.count, 3)
        XCTAssertEqual(localKinds.map(\.title), ["Zeyt Developers", "Privacy — Zeyt", "Zeyt Docs"])
        XCTAssertEqual(localKinds[1].fillText, "zeyt.org/privacy")

        // 3. Remaining slots filled by remote queries, deduped against query and local titles ("Zeyt Developers").
        let webQueries = merged.compactMap { item -> String? in
            if case .webQuery(let q) = item.kind { return q }
            return nil
        }
        XCTAssertEqual(webQueries, ["zeyt messenger", "zeyt browser"])
    }

    func testMergeDedupesLocalURLsAndCleansFillText() {
        let local: [BrowserLibraryMatch] = [
            BrowserLibraryMatch(url: URL(string: "https://www.example.com/docs/")!, title: "Example Docs", host: "example.com", isBookmark: true),
            BrowserLibraryMatch(url: URL(string: "https://www.example.com/docs")!, title: "Example Docs Duplicate", host: "example.com", isBookmark: false),
            BrowserLibraryMatch(url: URL(string: "http://localhost:8080/api?v=2")!, title: "Local API", host: "localhost", isBookmark: false)
        ]

        let merged = BrowserSuggestionEngine.merge(
            query: "example",
            localMatches: local,
            remoteQueries: ["example", "Example Docs", "example tutorial"],
            maxTotal: 7
        )

        XCTAssertEqual(merged.count, 3)
        XCTAssertEqual(merged[0].title, "Example Docs")
        XCTAssertEqual(merged[0].subtitle, "example.com")
        XCTAssertEqual(merged[0].fillText, "example.com/docs")

        XCTAssertEqual(merged[1].title, "Local API")
        XCTAssertEqual(merged[1].fillText, "localhost:8080/api?v=2")

        XCTAssertEqual(merged[2].kind, .webQuery("example tutorial"))
        XCTAssertEqual(merged[2].fillText, "example tutorial")
        XCTAssertNil(merged[2].subtitle)
    }

    // MARK: - Demo Offline Suggestions

    func testDemoRemoteSuggestionsEnglishAndRussian() {
        let swiftResults = BrowserSuggestionEngine.demoRemoteSuggestions(for: "swift", limit: 5)
        XCTAssertEqual(swiftResults.count, 5)
        XCTAssertTrue(swiftResults.contains("swift concurrency"))
        XCTAssertFalse(swiftResults.contains("swift"))

        let weatherRu = BrowserSuggestionEngine.demoRemoteSuggestions(for: "погода", limit: 5)
        XCTAssertEqual(weatherRu.count, 5)
        XCTAssertTrue(weatherRu.contains("погода сегодня"))
        XCTAssertTrue(weatherRu.contains("погода москва"))

        let cinemaRu = BrowserSuggestionEngine.demoRemoteSuggestions(for: "кино", limit: 4)
        XCTAssertEqual(cinemaRu.count, 4)
        XCTAssertTrue(cinemaRu.contains("кино онлайн"))

        // Arbitrary Russian query uses Cyrillic completions.
        let customRu = BrowserSuggestionEngine.demoRemoteSuggestions(for: "рецепт пасты", limit: 3)
        XCTAssertEqual(customRu, [
            "рецепт пасты онлайн",
            "рецепт пасты википедия",
            "рецепт пасты скачать"
        ])

        // Arbitrary English query uses Latin completions.
        let customEn = BrowserSuggestionEngine.demoRemoteSuggestions(for: "rust borrow checker", limit: 3)
        XCTAssertEqual(customEn, [
            "rust borrow checker online",
            "rust borrow checker wikipedia",
            "rust borrow checker download"
        ])

        // URLs and short strings return empty demo suggestions.
        XCTAssertEqual(BrowserSuggestionEngine.demoRemoteSuggestions(for: "https://zeyt.org"), [])
        XCTAssertEqual(BrowserSuggestionEngine.demoRemoteSuggestions(for: "a"), [])
    }

    // MARK: - Fetcher Ephemeral Config, Debounce & Cancellation

    func testFetcherEphemeralConfigurationIsPrivacyHardened() {
        let config = BrowserSuggestionFetcher.makeEphemeralConfiguration()
        XCTAssertFalse(config.httpShouldSetCookies)
        XCTAssertNil(config.httpCookieStorage)
        XCTAssertNil(config.urlCache)
        XCTAssertEqual(config.timeoutIntervalForRequest, 3.0)
    }

    func testFetcherReturnsLocalSynchronouslyAndDebouncesRemote() async {
        let fetchedURLs = LockedBox<[URL]>([])
        let fetcher = BrowserSuggestionFetcher(debounceNanoseconds: 20_000_000) { url in
            fetchedURLs.withValue { $0.append(url) }
            return Data("[\"swift\", [\"swift\", \"swift actors\", \"swift glass\"]]".utf8)
        }

        let local = [
            BrowserLibraryMatch(url: URL(string: "https://swift.org")!, title: "Swift.org", host: "swift.org", isBookmark: false)
        ]

        var updates: [[BrowserSuggestion]] = []
        let immediate = fetcher.update(
            query: "swift",
            localMatches: local,
            isPrivate: false,
            preview: false,
            engine: .duckDuckGo
        ) { suggestions in
            updates.append(suggestions)
        }

        // Synchronous 0 ms return has local match only.
        XCTAssertEqual(immediate.count, 1)
        XCTAssertEqual(immediate[0].title, "Swift.org")
        XCTAssertEqual(updates.count, 1)

        try? await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(fetchedURLs.value.count, 1)
        XCTAssertEqual(fetchedURLs.value.first?.host, "duckduckgo.com")
        XCTAssertEqual(updates.count, 2)
        XCTAssertEqual(updates.last?.map(\.title), ["Swift.org", "swift actors", "swift glass"])
    }

    func testFetcherCancelsPreviousInFlightRequest() async {
        let requestedQueries = LockedBox<[String]>([])
        let fetcher = BrowserSuggestionFetcher(debounceNanoseconds: 30_000_000) { url in
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "q" })?.value ?? ""
            requestedQueries.withValue { $0.append(q) }
            return Data("[\"\(q)\", [\"\(q) result\"]]".utf8)
        }

        var latest: [BrowserSuggestion] = []
        fetcher.update(query: "sw", localMatches: [], isPrivate: false, preview: false, engine: .google) { latest = $0 }
        fetcher.update(query: "swift", localMatches: [], isPrivate: false, preview: false, engine: .google) { latest = $0 }

        try? await Task.sleep(nanoseconds: 90_000_000)

        XCTAssertEqual(requestedQueries.value, ["swift"])
        XCTAssertEqual(latest.map(\.title), ["swift result"])
    }

    func testFetcherNeverCallsNetworkInPrivatePreviewOrNilEngine() async {
        let networkCalls = LockedBox<Int>(0)
        let fetcher = BrowserSuggestionFetcher(debounceNanoseconds: 10_000_000) { _ in
            networkCalls.withValue { $0 += 1 }
            return Data("[\"swift\", [\"swift remote\"]]".utf8)
        }

        var previewResults: [BrowserSuggestion] = []
        fetcher.update(query: "swift", localMatches: [], isPrivate: false, preview: true, engine: nil) { previewResults = $0 }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(networkCalls.value, 0)
        XCTAssertFalse(previewResults.isEmpty)

        var privateResults: [BrowserSuggestion] = []
        fetcher.update(query: "swift", localMatches: [], isPrivate: true, preview: false, engine: .duckDuckGo) { privateResults = $0 }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(networkCalls.value, 0)
        XCTAssertTrue(privateResults.isEmpty)

        var nilEngineResults: [BrowserSuggestion] = []
        fetcher.update(query: "swift", localMatches: [], isPrivate: false, preview: false, engine: nil) { nilEngineResults = $0 }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(networkCalls.value, 0)
        XCTAssertTrue(nilEngineResults.isEmpty)
    }
}
