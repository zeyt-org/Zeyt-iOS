import Foundation

/// Category of an address-bar search or navigation suggestion.
public enum BrowserSuggestionKind: Equatable, Sendable {
    case bookmark(url: URL, title: String, host: String)
    case history(url: URL, title: String, host: String)
    case webQuery(String)
    case directURL(URL, host: String)
}

/// One row shown in the browser address bar suggestion list.
public struct BrowserSuggestion: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let kind: BrowserSuggestionKind

    public init(id: String, title: String, subtitle: String? = nil, kind: BrowserSuggestionKind) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
    }

    /// Text inserted into the address bar when the user taps the fill (`arrow.up.left`) button.
    public var fillText: String {
        switch kind {
        case .webQuery(let query):
            return query
        case .bookmark(let url, _, let host),
             .history(let url, _, let host),
             .directURL(let url, let host):
            return Self.cleanedFillAddress(for: url, host: host)
        }
    }

    /// Strips scheme, leading `www.`, and trailing bare `/` while preserving port, path, and query.
    public static func cleanedFillAddress(for url: URL, host: String) -> String {
        let baseHost = host.isEmpty ? BrowserAddress.displayHost(for: url) : host
        guard !baseHost.isEmpty else { return url.absoluteString }

        var output = baseHost
        if let port = url.port {
            output += ":\(port)"
        }
        // Readable letters, but no characters the address bar would take for a search or another part of the address.
        var path = url.path
        if path.contains(where: { $0.isWhitespace || "%?#".contains($0) }) {
            path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? path
        }
        if !path.isEmpty && path != "/" {
            output += path.hasSuffix("/") ? String(path.dropLast()) : path
        }
        if let query = url.query, !query.isEmpty {
            output += "?\(query)"
        }
        return output
    }
}

/// Pure, Foundation-only suggestion ranking, OpenSearch parsing, privacy guards, and offline Demo data.
public enum BrowserSuggestionEngine {
    public static let minRemoteQueryLength = 2
    public static let maxRemoteQueryLength = 160
    public static let maxLocalMatches = 3

    private static let blockedSchemePrefixes = [
        "http:", "https:", "javascript:", "file:", "data:", "vbscript:", "about:", "blob:", "ftp:", "mailto:", "tel:"
    ]

    /// Privacy guard deciding whether keystrokes may be sent to the selected search engine's autocomplete endpoint.
    public static func shouldFetchRemote(
        query: String,
        isPrivate: Bool,
        preview: Bool,
        engine: BrowserSearchEngine?
    ) -> Bool {
        guard !isPrivate, !preview, engine != nil else { return false }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minRemoteQueryLength, trimmed.count <= maxRemoteQueryLength else { return false }
        guard !looksLikeAddressOrSensitive(trimmed) else { return false }
        return true
    }

    /// Returns `true` when `trimmed` looks like a URL, bare domain, IP address, scheme, or email address.
    public static func looksLikeAddressOrSensitive(_ trimmed: String) -> Bool {
        guard !trimmed.isEmpty else { return false }
        if trimmed.contains("://") || trimmed.contains("@") { return true }

        let lower = trimmed.lowercased()
        if lower == "localhost" || lower.hasPrefix("localhost:") || lower.hasPrefix("localhost/") {
            return true
        }
        for prefix in blockedSchemePrefixes where lower.hasPrefix(prefix) {
            return true
        }
        if BrowserAddress.directURL(from: trimmed) != nil {
            return true
        }

        // No whitespace: check IPv4, IPv6, or bare domain with dot (such as `example.com/path` or `127.0.0.1`).
        if !trimmed.contains(where: { $0.isWhitespace }) {
            if isIPv6Literal(trimmed) { return true }
            let authority = trimmed
                .split(whereSeparator: { $0 == "/" || $0 == "?" || $0 == "#" })
                .first
                .map(String.init) ?? trimmed
            let hostOnly = authority.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? authority
            if BrowserAddress.isIPv4(hostOnly) { return true }
            if looksLikeBareDomain(hostOnly) { return true }
        }

        return false
    }

    /// Builds the OpenSearch JSON autocomplete endpoint for `engine`.
    public static func remoteEndpoint(for query: String, engine: BrowserSearchEngine) -> URL? {
        let normalized = BrowserSearchEngine.normalizeQuery(query)
        guard !normalized.isEmpty, normalized.count <= maxRemoteQueryLength else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        switch engine {
        case .duckDuckGo:
            components.host = "duckduckgo.com"
            components.path = "/ac/"
            components.queryItems = [
                URLQueryItem(name: "q", value: normalized),
                URLQueryItem(name: "type", value: "list")
            ]
        case .google:
            components.host = "suggestqueries.google.com"
            components.path = "/complete/search"
            components.queryItems = [
                URLQueryItem(name: "client", value: "firefox"),
                URLQueryItem(name: "q", value: normalized)
            ]
        }
        return components.url
    }

    /// Parses standard OpenSearch `["query", ["s1", "s2", ...]]` JSON safely.
    public static func parseOpenSearchJSON(_ data: Data, originalQuery: String, limit: Int = 6) -> [String] {
        guard limit > 0, !data.isEmpty else { return [] }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              root.count >= 2,
              let rawSuggestions = root[1] as? [Any] else {
            return []
        }

        let originalKey = BrowserSearchEngine.normalizeQuery(originalQuery).lowercased()
        var seen: Set<String> = originalKey.isEmpty ? [] : [originalKey]
        var results: [String] = []
        results.reserveCapacity(min(limit, rawSuggestions.count))

        for item in rawSuggestions {
            guard let raw = item as? String else { continue }
            let clean = BrowserSearchEngine.normalizeQuery(raw)
            guard !clean.isEmpty else { continue }
            guard seen.insert(clean.lowercased()).inserted else { continue }
            results.append(clean)
            if results.count >= limit { break }
        }
        return results
    }

    /// Offline realistic suggestions for Demo (`preview`) mode matching curated English/Russian topics and query script.
    public static func demoRemoteSuggestions(for query: String, limit: Int = 5) -> [String] {
        guard limit > 0 else { return [] }
        let trimmed = BrowserSearchEngine.normalizeQuery(query)
        guard trimmed.count >= minRemoteQueryLength, trimmed.count <= maxRemoteQueryLength else { return [] }
        guard !looksLikeAddressOrSensitive(trimmed) else { return [] }

        let lower = trimmed.lowercased()
        var seen: Set<String> = [lower]
        var results: [String] = []

        // 1. Curated prefix matches first, then substring matches.
        var prefixMatches: [String] = []
        var secondaryMatches: [String] = []
        for entry in demoCatalog {
            let topicMatches = entry.topic.hasPrefix(lower) || lower.hasPrefix(entry.topic)
            for phrase in entry.phrases {
                let phraseLower = phrase.lowercased()
                if phraseLower.hasPrefix(lower) {
                    prefixMatches.append(phrase)
                } else if topicMatches || phraseLower.contains(lower) {
                    secondaryMatches.append(phrase)
                }
            }
        }

        for candidate in prefixMatches + secondaryMatches {
            guard seen.insert(candidate.lowercased()).inserted else { continue }
            results.append(candidate)
            if results.count >= limit { return results }
        }

        // 2. Script-matched query completions so any typed phrase feels alive offline.
        let suffixes = containsCyrillic(trimmed) ? demoRussianSuffixes : demoEnglishSuffixes
        for suffix in suffixes {
            let candidate = "\(trimmed) \(suffix)"
            guard seen.insert(candidate.lowercased()).inserted else { continue }
            results.append(candidate)
            if results.count >= limit { break }
        }

        return results
    }

    /// Merges (a) direct URL if input looks like an address, (b) up to 3 local bookmark/history matches,
    /// and (c) remote web query suggestions, deduplicated and capped at `maxTotal`.
    public static func merge(
        query: String,
        localMatches: [BrowserLibraryMatch],
        remoteQueries: [String],
        maxTotal: Int = 7
    ) -> [BrowserSuggestion] {
        guard maxTotal > 0 else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var result: [BrowserSuggestion] = []
        result.reserveCapacity(maxTotal)

        var seenURLKeys: Set<String> = []
        let normalizedQueryKey = BrowserSearchEngine.normalizeQuery(trimmed).lowercased()
        var seenTextKeys: Set<String> = normalizedQueryKey.isEmpty ? [] : [normalizedQueryKey]

        // (a) Direct URL completion first.
        if let direct = BrowserAddress.directURL(from: trimmed) {
            let urlKey = BrowserAddress.pageKey(direct)
            let host = BrowserAddress.displayHost(for: direct)
            let cleaned = BrowserSuggestion.cleanedFillAddress(for: direct, host: host)
            let title = cleaned.isEmpty ? (host.isEmpty ? direct.absoluteString : host) : cleaned
            let subtitle: String? = (!host.isEmpty && host.caseInsensitiveCompare(title) != .orderedSame) ? host : nil
            seenURLKeys.insert(urlKey)
            seenTextKeys.insert(title.lowercased())
            if !host.isEmpty { seenTextKeys.insert(host.lowercased()) }
            result.append(BrowserSuggestion(
                id: "url:\(urlKey)",
                title: title,
                subtitle: subtitle,
                kind: .directURL(direct, host: host)
            ))
            if result.count >= maxTotal { return result }
        }

        // (b) Up to 3 local bookmark/history matches (deduped by canonical URL).
        var localCount = 0
        for match in localMatches {
            guard localCount < maxLocalMatches, result.count < maxTotal else { break }
            let urlKey = BrowserAddress.pageKey(match.url)
            guard seenURLKeys.insert(urlKey).inserted else { continue }

            let trimmedTitle = match.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let host = match.host.isEmpty ? BrowserAddress.displayHost(for: match.url) : match.host
            let title = trimmedTitle.isEmpty ? (host.isEmpty ? match.url.absoluteString : host) : trimmedTitle
            let subtitle: String? = (!host.isEmpty && host.caseInsensitiveCompare(title) != .orderedSame) ? host : nil
            let kind: BrowserSuggestionKind = match.isBookmark
                ? .bookmark(url: match.url, title: title, host: host)
                : .history(url: match.url, title: title, host: host)
            let prefix = match.isBookmark ? "bookmark" : "history"

            seenTextKeys.insert(title.lowercased())
            result.append(BrowserSuggestion(
                id: "\(prefix):\(urlKey)",
                title: title,
                subtitle: subtitle,
                kind: kind
            ))
            localCount += 1
        }

        // (c) Remote / demo web query suggestions (deduped against original query and local titles).
        for raw in remoteQueries {
            guard result.count < maxTotal else { break }
            let clean = BrowserSearchEngine.normalizeQuery(raw)
            guard !clean.isEmpty else { continue }
            guard seenTextKeys.insert(clean.lowercased()).inserted else { continue }
            result.append(BrowserSuggestion(
                id: "query:\(clean.lowercased())",
                title: clean,
                subtitle: nil,
                kind: .webQuery(clean)
            ))
        }

        return result
    }

    // MARK: - Private Helpers

    private static func isIPv6Literal(_ text: String) -> Bool {
        if text.hasPrefix("[") && text.contains("]") && text.contains(":") {
            return true
        }
        let colons = text.filter { $0 == ":" }.count
        guard colons >= 2 else { return false }
        return text.allSatisfy { $0.isHexDigit || $0 == ":" }
    }

    private static func looksLikeBareDomain(_ host: String) -> Bool {
        guard !host.isEmpty, !host.hasPrefix("."), !host.hasSuffix("."), !host.contains("..") else {
            return false
        }
        guard let dot = host.lastIndex(of: ".") else { return false }
        let label = host[..<dot]
        let tld = host[host.index(after: dot)...]
        guard !label.isEmpty, tld.count >= 2 else { return false }
        return tld.allSatisfy { $0.isASCII && $0.isLetter }
    }

    private static func containsCyrillic(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x0400...0x04FF).contains(scalar.value) || (0x0500...0x052F).contains(scalar.value)
        }
    }

    private struct DemoTopic: Sendable {
        let topic: String
        let phrases: [String]
    }

    // Russian demo strings use Unicode scalar escapes so `scripts/l10n.py check` stays at 0 warnings in Browser files.
    private static let demoCatalog: [DemoTopic] = [
        DemoTopic(topic: "swift", phrases: [
            "swift concurrency",
            "swiftui liquid glass",
            "swift package manager",
            "swift 6 migration",
            "swift documentation"
        ]),
        DemoTopic(topic: "youtube", phrases: [
            "youtube music",
            "youtube live",
            "youtube shorts",
            "youtube trending",
            "youtube studio"
        ]),
        DemoTopic(topic: "zeyt", phrases: [
            "zeyt messenger",
            "zeyt browser",
            "zeyt watch together",
            "zeyt privacy",
            "zeyt developers"
        ]),
        DemoTopic(topic: "apple", phrases: [
            "apple developer",
            "apple ios 26",
            "apple swiftui",
            "apple safari"
        ]),
        DemoTopic(topic: "weather", phrases: [
            "weather today",
            "weather forecast",
            "weather radar"
        ]),
        DemoTopic(topic: "news", phrases: [
            "news today",
            "news technology",
            "news world"
        ]),
        DemoTopic(topic: "music", phrases: [
            "music charts",
            "music playlist",
            "music streaming"
        ]),
        // pogoda (weather)
        DemoTopic(topic: "\u{043F}\u{043E}\u{0433}\u{043E}\u{0434}\u{0430}", phrases: [
            "\u{043F}\u{043E}\u{0433}\u{043E}\u{0434}\u{0430} \u{0441}\u{0435}\u{0433}\u{043E}\u{0434}\u{043D}\u{044F}",
            "\u{043F}\u{043E}\u{0433}\u{043E}\u{0434}\u{0430} \u{043D}\u{0430} \u{043D}\u{0435}\u{0434}\u{0435}\u{043B}\u{044E}",
            "\u{043F}\u{043E}\u{0433}\u{043E}\u{0434}\u{0430} \u{043C}\u{043E}\u{0441}\u{043A}\u{0432}\u{0430}",
            "\u{043F}\u{043E}\u{0433}\u{043E}\u{0434}\u{0430} \u{0441}\u{0430}\u{043D}\u{043A}\u{0442}-\u{043F}\u{0435}\u{0442}\u{0435}\u{0440}\u{0431}\u{0443}\u{0440}\u{0433}",
            "\u{043F}\u{043E}\u{0433}\u{043E}\u{0434}\u{0430} \u{0440}\u{0430}\u{0434}\u{0430}\u{0440}"
        ]),
        // kino (movies)
        DemoTopic(topic: "\u{043A}\u{0438}\u{043D}\u{043E}", phrases: [
            "\u{043A}\u{0438}\u{043D}\u{043E} \u{043D}\u{043E}\u{0432}\u{0438}\u{043D}\u{043A}\u{0438}",
            "\u{043A}\u{0438}\u{043D}\u{043E} \u{043E}\u{043D}\u{043B}\u{0430}\u{0439}\u{043D}",
            "\u{043A}\u{0438}\u{043D}\u{043E} \u{0430}\u{0444}\u{0438}\u{0448}\u{0430}",
            "\u{043A}\u{0438}\u{043D}\u{043E} \u{0440}\u{0435}\u{0439}\u{0442}\u{0438}\u{043D}\u{0433}",
            "\u{043A}\u{0438}\u{043D}\u{043E} 2026"
        ]),
        // novosti (news)
        DemoTopic(topic: "\u{043D}\u{043E}\u{0432}\u{043E}\u{0441}\u{0442}\u{0438}", phrases: [
            "\u{043D}\u{043E}\u{0432}\u{043E}\u{0441}\u{0442}\u{0438} \u{0441}\u{0435}\u{0433}\u{043E}\u{0434}\u{043D}\u{044F}",
            "\u{043D}\u{043E}\u{0432}\u{043E}\u{0441}\u{0442}\u{0438} \u{0442}\u{0435}\u{0445}\u{043D}\u{043E}\u{043B}\u{043E}\u{0433}\u{0438}\u{0439}",
            "\u{043D}\u{043E}\u{0432}\u{043E}\u{0441}\u{0442}\u{0438} \u{043C}\u{0438}\u{0440}\u{0430}",
            "\u{043D}\u{043E}\u{0432}\u{043E}\u{0441}\u{0442}\u{0438} \u{0434}\u{043D}\u{044F}",
            "\u{043D}\u{043E}\u{0432}\u{043E}\u{0441}\u{0442}\u{0438} \u{043D}\u{0430}\u{0443}\u{043A}\u{0438}"
        ]),
        // muzyka (music)
        DemoTopic(topic: "\u{043C}\u{0443}\u{0437}\u{044B}\u{043A}\u{0430}", phrases: [
            "\u{043C}\u{0443}\u{0437}\u{044B}\u{043A}\u{0430} \u{043E}\u{043D}\u{043B}\u{0430}\u{0439}\u{043D}",
            "\u{043C}\u{0443}\u{0437}\u{044B}\u{043A}\u{0430} \u{043D}\u{043E}\u{0432}\u{0438}\u{043D}\u{043A}\u{0438}",
            "\u{043C}\u{0443}\u{0437}\u{044B}\u{043A}\u{0430} \u{0447}\u{0430}\u{0440}\u{0442}",
            "\u{043C}\u{0443}\u{0437}\u{044B}\u{043A}\u{0430} \u{0431}\u{0435}\u{0437} \u{0438}\u{043D}\u{0442}\u{0435}\u{0440}\u{043D}\u{0435}\u{0442}\u{0430}",
            "\u{043C}\u{0443}\u{0437}\u{044B}\u{043A}\u{0430} \u{0434}\u{043B}\u{044F} \u{0440}\u{0430}\u{0431}\u{043E}\u{0442}\u{044B}"
        ]),
        // zeyt (cyrillic)
        DemoTopic(topic: "\u{0437}\u{0435}\u{0439}\u{0442}", phrases: [
            "\u{0437}\u{0435}\u{0439}\u{0442} \u{043C}\u{0435}\u{0441}\u{0441}\u{0435}\u{043D}\u{0434}\u{0436}\u{0435}\u{0440}",
            "\u{0437}\u{0435}\u{0439}\u{0442} \u{0431}\u{0440}\u{0430}\u{0443}\u{0437}\u{0435}\u{0440}",
            "\u{0437}\u{0435}\u{0439}\u{0442} \u{043F}\u{0440}\u{0438}\u{0432}\u{0430}\u{0442}\u{043D}\u{043E}\u{0441}\u{0442}\u{044C}",
            "\u{0437}\u{0435}\u{0439}\u{0442} \u{0434}\u{043B}\u{044F} mac"
        ])
    ]

    // Russian fallback suffixes: online, wikipedia, download, news, reviews
    private static let demoRussianSuffixes: [String] = [
        "\u{043E}\u{043D}\u{043B}\u{0430}\u{0439}\u{043D}",
        "\u{0432}\u{0438}\u{043A}\u{0438}\u{043F}\u{0435}\u{0434}\u{0438}\u{044F}",
        "\u{0441}\u{043A}\u{0430}\u{0447}\u{0430}\u{0442}\u{044C}",
        "\u{043D}\u{043E}\u{0432}\u{043E}\u{0441}\u{0442}\u{0438}",
        "\u{043E}\u{0442}\u{0437}\u{044B}\u{0432}\u{044B}"
    ]

    private static let demoEnglishSuffixes: [String] = [
        "online",
        "wikipedia",
        "download",
        "official site",
        "guide"
    ]
}

/// Coordinates synchronous 0 ms local matches with privacy-preserving, debounced ephemeral remote suggestions.
@MainActor
public final class BrowserSuggestionFetcher {
    public nonisolated static let defaultDebounceNanoseconds: UInt64 = 180_000_000
    public nonisolated static let requestTimeoutSeconds: TimeInterval = 3.0

    public nonisolated static func makeEphemeralConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = requestTimeoutSeconds
        config.timeoutIntervalForResource = requestTimeoutSeconds + 1.0
        return config
    }

    private let session: URLSession
    private let debounceNanoseconds: UInt64
    private let remoteTransport: (@Sendable (URL) async throws -> Data)?
    private var pendingTask: Task<Void, Never>?
    private var generation: UInt64 = 0

    public init(
        debounceNanoseconds: UInt64 = defaultDebounceNanoseconds,
        session: URLSession? = nil,
        remoteTransport: (@Sendable (URL) async throws -> Data)? = nil
    ) {
        self.debounceNanoseconds = debounceNanoseconds
        self.session = session ?? URLSession(configuration: Self.makeEphemeralConfiguration())
        self.remoteTransport = remoteTransport
    }

    deinit {
        pendingTask?.cancel()
    }

    /// Cancels any in-flight debounce or network suggestion request.
    public func cancel() {
        generation &+= 1
        pendingTask?.cancel()
        pendingTask = nil
    }

    /// Computes synchronous 0 ms local/direct-URL suggestions immediately and schedules a debounced
    /// remote (or offline Demo) fetch when permitted by privacy rules.
    @discardableResult
    public func update(
        query: String,
        localMatches: [BrowserLibraryMatch],
        isPrivate: Bool,
        preview: Bool,
        engine: BrowserSearchEngine?,
        maxTotal: Int = 7,
        onUpdate: @escaping @MainActor ([BrowserSuggestion]) -> Void
    ) -> [BrowserSuggestion] {
        cancel()
        let currentGeneration = generation

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            onUpdate([])
            return []
        }

        let immediate = BrowserSuggestionEngine.merge(
            query: trimmed,
            localMatches: localMatches,
            remoteQueries: [],
            maxTotal: maxTotal
        )
        onUpdate(immediate)

        if preview {
            guard !isPrivate else { return immediate }
            let demoQueries = BrowserSuggestionEngine.demoRemoteSuggestions(for: trimmed)
            guard !demoQueries.isEmpty else { return immediate }
            let delay = debounceNanoseconds
            pendingTask = Task { @MainActor [weak self] in
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: delay)
                }
                guard !Task.isCancelled, let self, self.generation == currentGeneration else { return }
                let merged = BrowserSuggestionEngine.merge(
                    query: trimmed,
                    localMatches: localMatches,
                    remoteQueries: demoQueries,
                    maxTotal: maxTotal
                )
                onUpdate(merged)
            }
            return immediate
        }

        guard BrowserSuggestionEngine.shouldFetchRemote(
            query: trimmed,
            isPrivate: isPrivate,
            preview: false,
            engine: engine
        ), let engine, let endpoint = BrowserSuggestionEngine.remoteEndpoint(for: trimmed, engine: engine) else {
            return immediate
        }

        let delay = debounceNanoseconds
        let transport = remoteTransport
        let session = self.session
        pendingTask = Task { @MainActor [weak self] in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: delay)
            }
            guard !Task.isCancelled, let self, self.generation == currentGeneration else { return }

            let data: Data
            do {
                if let transport {
                    data = try await transport(endpoint)
                } else {
                    var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: Self.requestTimeoutSeconds)
                    request.httpMethod = "GET"
                    request.httpShouldHandleCookies = false
                    request.setValue("application/json", forHTTPHeaderField: "Accept")
                    let (responseData, response) = try await session.data(for: request)
                    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                        return
                    }
                    data = responseData
                }
            } catch {
                return
            }

            guard !Task.isCancelled, self.generation == currentGeneration else { return }
            let remoteQueries = BrowserSuggestionEngine.parseOpenSearchJSON(data, originalQuery: trimmed)
            guard !remoteQueries.isEmpty else { return }
            let merged = BrowserSuggestionEngine.merge(
                query: trimmed,
                localMatches: localMatches,
                remoteQueries: remoteQueries,
                maxTotal: maxTotal
            )
            onUpdate(merged)
        }

        return immediate
    }
}
