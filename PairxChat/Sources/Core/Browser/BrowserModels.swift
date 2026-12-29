import Foundation

/// Search engines offered by the built-in browser.
public enum BrowserSearchEngine: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case duckDuckGo = "ddg"
    case google = "google"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .duckDuckGo: return Strings.Browser.engineDdg
        case .google: return Strings.Browser.engineGoogle
        }
    }

    public var subtitle: String {
        switch self {
        case .duckDuckGo: return Strings.Browser.engineDdgNote
        case .google: return Strings.Browser.engineGoogleNote
        }
    }

    /// Maximum query length forwarded to a search engine to avoid oversized URLs.
    public static let maxQueryLength = 400

    /// Builds a clean search URL containing only the normalized query text and no messenger metadata.
    public func searchURL(for rawQuery: String) -> URL? {
        let normalized = Self.normalizeQuery(rawQuery)
        guard !normalized.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        switch self {
        case .duckDuckGo:
            components.host = "duckduckgo.com"
            components.path = "/"
            components.queryItems = [URLQueryItem(name: "q", value: normalized)]
        case .google:
            components.host = "www.google.com"
            components.path = "/search"
            components.queryItems = [URLQueryItem(name: "q", value: normalized)]
        }
        return components.url
    }

    /// Collapses whitespace/newlines and caps length cleanly.
    public static func normalizeQuery(_ raw: String) -> String {
        let collapsed = raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard collapsed.count > maxQueryLength else { return collapsed }
        return String(collapsed.prefix(maxQueryLength)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The chat (and optionally message) that opened a browser tab, so the user can return or reply in one tap.
public struct BrowserOrigin: Equatable, Hashable, Sendable {
    public let conversationID: String
    public let conversationName: String
    public let messageID: String?

    public init(conversationID: String, conversationName: String, messageID: String? = nil) {
        self.conversationID = conversationID
        self.conversationName = conversationName
        self.messageID = messageID
    }
}

/// A pending search waiting for the one-time search engine choice.
public struct BrowserPendingSearch: Equatable, Sendable {
    public let query: String
    public let origin: BrowserOrigin?
    /// The search was typed in a private tab: it must never continue in a regular one.
    public let isPrivate: Bool
    /// The tab whose address bar the query was typed in; `nil` for a search from a chat.
    public let tabID: UUID?

    public init(query: String, origin: BrowserOrigin?, isPrivate: Bool = false, tabID: UUID? = nil) {
        self.query = query
        self.origin = origin
        self.isPrivate = isPrivate
        self.tabID = tabID
    }
}

/// State of one browser tab managed by `BrowserStore`.
public struct BrowserTab: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var url: URL?
    public var title: String
    public var canGoBack: Bool
    public var canGoForward: Bool
    public var isLoading: Bool
    public var progress: Double
    public var isSecure: Bool
    /// Reserved for private tabs (Stage 2).
    public var isPrivate: Bool
    public var origin: BrowserOrigin?
    public var lastActiveAt: Date
    public var errorMessage: String?

    public init(
        id: UUID = UUID(),
        url: URL? = nil,
        title: String = "",
        canGoBack: Bool = false,
        canGoForward: Bool = false,
        isLoading: Bool = false,
        progress: Double = 0,
        isSecure: Bool = false,
        isPrivate: Bool = false,
        origin: BrowserOrigin? = nil,
        lastActiveAt: Date = Date(),
        errorMessage: String? = nil
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.isLoading = isLoading
        self.progress = progress
        self.isSecure = isSecure
        self.isPrivate = isPrivate
        self.origin = origin
        self.lastActiveAt = lastActiveAt
        self.errorMessage = errorMessage
    }

    public var displayHost: String { BrowserAddress.displayHost(for: url) }

    /// The page came over plain HTTP: marked wherever its address stands. A secure page has no mark of its own.
    public var isInsecure: Bool { errorMessage == nil && url?.scheme?.lowercased() == "http" }

    /// What VoiceOver says of the connection; empty while it is not known.
    public var connectionDescription: String {
        if isInsecure { return Strings.Browser.connectionInsecure }
        return isSecure ? Strings.Browser.connectionSecure : ""
    }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let host = displayHost
        if !host.isEmpty { return host }
        return Strings.Browser.newTab
    }
}

/// Pure URL / search parsing and display helpers.
public enum BrowserAddress {
    private static let blockedSchemes: Set<String> = ["javascript", "file", "data", "vbscript", "about", "blob"]

    /// Whether `url` is a standard web address (`http` or `https`) with a host.
    public static func isWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        guard let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// Parses address bar input into either a direct web URL or a search URL on `engine`.
    public static func resolve(_ raw: String, engine: BrowserSearchEngine) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let direct = directURL(from: trimmed) {
            return direct
        }
        return engine.searchURL(for: trimmed)
    }

    /// Returns a web URL if `trimmed` explicitly looks like a website address, otherwise `nil`.
    public static func directURL(from trimmed: String) -> URL? {
        guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace }) else { return nil }

        if let colon = trimmed.firstIndex(of: ":"), trimmed[..<colon].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }) {
            let scheme = trimmed[..<colon].lowercased()
            if blockedSchemes.contains(scheme) { return nil }
            if scheme == "http" || scheme == "https" {
                let rest = trimmed[trimmed.index(after: colon)...]
                guard rest.hasPrefix("//") else { return nil }
                return webURL(scheme: scheme, rest: String(rest.dropFirst(2)))
            }
            // Host with port like `localhost:8080` or `example.com:3000/path` falls through below.
            if trimmed.contains("://") || !(scheme == "localhost" || scheme.contains(".")) { return nil }
        }

        let authority = String(trimmed.prefix { !"/?#".contains($0) })
        // `name@example.com` is an email address: it is searched for, never opened as a sign-in to the site.
        guard !authority.contains("@") else { return nil }
        if authority.hasPrefix("["), authority.contains("]"), authority.contains(":") {
            return webURL(scheme: "http", rest: trimmed)
        }
        let host = authority.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).first.map { $0.lowercased() } ?? ""
        if host == "localhost" || isIPv4(host) { return webURL(scheme: "http", rest: trimmed) }

        guard let dot = host.lastIndex(of: "."), dot != host.startIndex, !host.hasPrefix("."), !host.contains("..") else { return nil }
        // A numeric ending (`3.14`, `2.0`) is a number or a version, not a site.
        let tld = host[host.index(after: dot)...]
        guard tld.hasPrefix("xn--") ? tld.count > 4 : (tld.count >= 2 && tld.allSatisfy(\.isLetter)) else { return nil }
        return webURL(scheme: "https", rest: trimmed)
    }

    /// Builds a URL the same way on every iOS version: the host in its ASCII (`xn--`) form, the rest percent-encoded.
    private static func webURL(scheme: String, rest: String) -> URL? {
        let authority = String(rest.prefix { !"/?#".contains($0) })
        let tail = String(rest.dropFirst(authority.count))
        var user = "", hostPort = authority
        if let at = authority.lastIndex(of: "@") {
            user = String(authority[...at])
            hostPort = String(authority[authority.index(after: at)...])
        }
        var host = hostPort, port = ""
        if !hostPort.hasPrefix("["), let colon = hostPort.firstIndex(of: ":") {
            host = String(hostPort[..<colon])
            port = String(hostPort[colon...])
        }
        guard let ascii = hostPort.hasPrefix("[") ? host : asciiHost(host) else { return nil }
        guard let url = URL(string: "\(scheme)://\(encoded(user))\(ascii)\(port)\(encoded(tail))"), isWebURL(url) else { return nil }
        return url
    }

    /// Percent-encodes what a URL cannot hold as it is, keeping existing escapes and separators.
    private static func encoded(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var allowed = CharacterSet.urlQueryAllowed
        allowed.insert(charactersIn: "%#[]")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }), let value = Int(part) else { return false }
            return value <= 255
        }
    }

    /// `host` in the ASCII form used by DNS, WebKit and stored keys; `nil` when it is not a possible host name.
    public static func asciiHost(_ host: String) -> String? {
        var labels: [String] = []
        for label in host.precomposedStringWithCompatibilityMapping.lowercased().split(separator: ".", omittingEmptySubsequences: false) {
            if label.unicodeScalars.allSatisfy(\.isASCII) {
                guard label.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return nil }
                labels.append(String(label))
                continue
            }
            guard label.unicodeScalars.allSatisfy({ $0.properties.isAlphabetic || $0.properties.numericType != nil || $0 == "-" || $0.properties.generalCategory == .nonspacingMark }),
                  let puny = Punycode.encode(String(label)) else { return nil }
            labels.append("xn--" + puny)
        }
        return labels.joined(separator: ".")
    }

    /// The site of `url` as a key for per-site settings: ASCII, lowercased, without a leading `www.`.
    public static func siteKey(_ rawHost: String) -> String {
        let trimmed = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = asciiHost(trimmed) ?? trimmed.lowercased()
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Two spellings of one page: scheme and host ignore case, a trailing slash does not matter; the path and query are
    /// case-sensitive (`watch?v=aB` and `watch?v=Ab` are different videos).
    public static func pageKey(_ url: URL) -> String {
        var text = url.absoluteString
        if let start = text.range(of: "://") {
            let end = text[start.upperBound...].firstIndex { "/?#".contains($0) } ?? text.endIndex
            text = text[..<end].lowercased() + text[end...]
        }
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }

    /// Neither app loads plain HTTP pages (App Transport Security), so a public site is asked over HTTPS at once.
    /// Addresses of the local network have no certificates and stay as typed.
    public static func secured(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "http", url.port == nil || url.port == 80, let host = url.host?.lowercased(),
              host.contains("."), !host.hasSuffix(".local"), !host.hasSuffix(".localhost"), !host.contains(":"), !isIPv4(host),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.scheme = "https"
        parts.port = nil
        return parts.url ?? url
    }

    /// Clean host shown in the browser bar (strips leading `www.`). An internationalised host is shown in its own letters
    /// only when they cannot pass for Latin ones; any other stays in its `xn--` form, so a look-alike never reads as the real site.
    public static func displayHost(for url: URL?) -> String {
        guard let host = url?.host?.lowercased(), !host.isEmpty else { return "" }
        return readableHost(siteKey(host))
    }

    /// Cyrillic letters drawn like Latin ones: a name made only of them is a possible forgery.
    private static let latinLookalikes: Set<UInt32> = [
        0x0430, 0x0441, 0x0501, 0x0435, 0x04BB, 0x0456,
        0x0458, 0x04CF, 0x043E, 0x0440, 0x0517, 0x051B, 0x0455, 0x051D,
        0x0445, 0x0443, 0x044A, 0x044C, 0x04BD, 0x043F, 0x0433, 0x0475, 0x0461,
    ]

    private static func readableHost(_ host: String) -> String {
        guard host.contains("xn--") else { return host }
        var labels: [String] = []
        for label in host.split(separator: ".", omittingEmptySubsequences: false) {
            guard label.hasPrefix("xn--") else { labels.append(String(label)); continue }
            guard let decoded = Punycode.decode(String(label.dropFirst(4))),
                  decoded.unicodeScalars.allSatisfy({ (0x0430...0x045F).contains($0.value) || (0x048B...0x04FF).contains($0.value) || ("0"..."9").contains($0) || $0 == "-" }),
                  // Canonical: the decoded name must lead back to the same address.
                  asciiHost(decoded) == String(label) else { return host }
            labels.append(decoded)
        }
        let cyrillicZone = labels.last.map { !$0.unicodeScalars.allSatisfy(\.isASCII) } ?? false
        for label in labels where !cyrillicZone && !label.unicodeScalars.allSatisfy(\.isASCII) {
            let letters = label.unicodeScalars.filter { !$0.isASCII }
            if letters.allSatisfy({ latinLookalikes.contains($0.value) }) { return host }
        }
        return labels.joined(separator: ".")
    }

    /// Detects known Google OAuth WebView rejection pages so the UI can offer a 1-tap Safari fallback.
    public static func isOAuthBlockedURL(_ url: URL?) -> Bool {
        guard let url, let host = url.host?.lowercased() else { return false }
        guard host == "accounts.google.com" || host.hasSuffix(".google.com") else { return false }
        let full = url.absoluteString.lowercased()
        return full.contains("disallowed_useragent") || full.contains("signin/rejected")
    }
}

/// Where the Watch Together room is, seen from the tab on screen. Only its own tab is shared, so only that tab shows the
/// room's state, reactions and people; any other one must not look shared.
public enum BrowserRoomPlace: Equatable, Sendable {
    /// No room.
    case none
    /// The tab on screen is the room's.
    case here
    /// The room is in another tab: all this one shows is the way back.
    case elsewhere

    public static func of(_ tab: BrowserTab?, roomTabID: UUID?, phase: WatchRoomPhase) -> BrowserRoomPlace {
        guard phase != .idle, let roomTabID else { return .none }
        if let tab, tab.id == roomTabID, !tab.isPrivate { return .here }
        return phase.isActive ? .elsewhere : .none
    }
}

/// The one line that says how a Watch Together room is doing, the same in every place that shows it.
public enum BrowserWatchStatusText {
    /// `pageLoading`: the room's own tab is loading. With nothing to wait for the room is in step, video or not.
    public static func text(phase: WatchRoomPhase, bufferingNames: [String], pageLoading: Bool) -> String {
        switch phase {
        case .connecting: return Strings.Browser.watchConnecting
        case .reconnecting: return Strings.Browser.watchReconnecting
        case .failed, .idle: return Strings.Browser.watchClosedNotice
        case .connected:
            if pageLoading { return Strings.Browser.watchSyncingPage }
            if bufferingNames.count > 1 { return Strings.Browser.watchBufferingMany(bufferingNames.count) }
            return bufferingNames.first.map(Strings.Browser.watchBufferingOne) ?? Strings.Browser.watchSynced
        }
    }
}

/// How often a page may do something on its own, without a tap of the person (ask for another app, send the tab from HTTPS
/// back to HTTP): a few times in a row, then it is refused until it has been quiet.
public struct BrowserPromptLimiter: Equatable, Sendable {
    public static let limit = 4
    public static let period: TimeInterval = 30
    private var asked: [Date] = []

    public init() {}

    public mutating func allow(now: Date = Date()) -> Bool {
        asked.removeAll { now.timeIntervalSince($0) >= Self.period || $0 > now }
        guard asked.count < Self.limit else { return false }
        asked.append(now)
        return true
    }
}

/// An action of the person on a page (a tap on a link or a button) that answers for one navigation. A site may ask its
/// server first, so the navigation may come seconds later.
public struct BrowserPersonAction: Equatable, Sendable {
    /// After a click the page was seen to get.
    public static let clickLife: TimeInterval = 10
    /// After a touch alone, which may have been a scroll.
    public static let touchLife: TimeInterval = 2
    /// The touch and the click of one tap come this close together.
    static let sameTap: TimeInterval = 0.7
    private var until: Date?
    private var takenAt: Date?

    public init() {}

    public mutating func note(life: TimeInterval = clickLife, now: Date = Date()) {
        if let takenAt, now.timeIntervalSince(takenAt) < Self.sameTap { return }
        until = max(until ?? .distantPast, now.addingTimeInterval(life))
    }

    public mutating func take(now: Date = Date()) -> Bool {
        defer { until = nil }
        guard let until, now <= until else { return false }
        takenAt = now
        return true
    }

    public mutating func forget() { until = nil }
}

/// The alerts and questions of one site. They are not refused behind its back: from the second in a row on, the person can
/// end them, and that holds until another site is opened or the person loads the page anew.
public struct BrowserDialogLimiter: Equatable, Sendable {
    /// Dialogs closer together than this are a row of them.
    public static let row: TimeInterval = 30
    private var site: String?
    private var lastShown: Date?
    public private(set) var stopped = false

    public init() {}

    /// Whether the dialog may be shown, and whether it offers to end them; `nil` when they were ended.
    public mutating func show(now: Date = Date()) -> Bool? {
        guard !stopped else { return nil }
        defer { lastShown = now }
        return lastShown.map { now.timeIntervalSince($0) < Self.row } ?? false
    }

    public mutating func stop() { stopped = true }

    /// A page opened at `url`.
    public mutating func committed(_ url: URL) {
        let next = BrowserAddress.siteKey(url.host ?? "")
        if next != site { stopped = false }
        site = next
    }

    /// The person loads or reloads the page.
    public mutating func startAgain() { stopped = false }
}

/// One navigation of a tab as far as plain HTTP goes: the apps load public sites only over HTTPS, so an address asked for
/// over HTTP, or a redirect to one, is tried over HTTPS. Each host is tried once in a navigation: `http://site` may well
/// lead over `https://site` and `http://www.site` to `https://www.site`, while a host that was tried and led back to HTTP
/// has nothing else to say, whatever address it names. Every navigation the person starts (an address, a tap, Retry, a
/// reload) begins anew; those a page starts by itself are also counted, as it could go on for ever.
public struct BrowserHTTPSFallback: Equatable, Sendable {
    /// Hosts one navigation may be taken over to HTTPS on.
    public static let maxHops = 5
    /// The plain address that could not be used as it is: the way out to the system browser, which still opens it.
    public private(set) var original: URL?
    private var upgradedHosts: Set<String> = []
    private var byPerson = false
    /// The page that opened last. A secure page that sends itself back to HTTP would open again and again.
    private var landed: String?
    /// The same with an address that changes every time: every page opens, so only their number tells.
    private var recent = BrowserPromptLimiter()

    public init() {}

    /// The person opens `url`; returns the address to load.
    public mutating func start(_ url: URL) -> URL {
        let secured = BrowserAddress.secured(url)
        startAgain()
        original = nil
        if secured != url {
            original = url
            upgradedHosts.insert(Self.host(url))
        }
        return secured
    }

    /// The person tapped something on the page that leads to another one.
    public mutating func personNavigated() {
        original = nil
        startAgain()
    }

    /// «Retry» on the error screen or a reload: the same address, with everything a navigation may try.
    public mutating func startAgain() {
        upgradedHosts = []
        byPerson = true
        landed = nil
        recent = BrowserPromptLimiter()
    }

    /// A page opened at `url`: what it leads to next is another navigation.
    public mutating func committed(_ url: URL) {
        original = nil
        upgradedHosts = []
        byPerson = false
        landed = BrowserAddress.pageKey(url)
    }

    /// The navigation ended in an error at `url`. Returns the address to load instead, or `nil` to show the error.
    /// A submitted form is never repeated: asked again as a plain page it would lose what was typed.
    public mutating func retry(after url: URL, method: String?, now: Date = Date()) -> URL? {
        let secured = BrowserAddress.secured(url)
        guard secured != url else { return nil }
        guard (method ?? "GET").uppercased() == "GET" else { return nil }
        original = url
        guard !upgradedHosts.contains(Self.host(url)), upgradedHosts.count < Self.maxHops,
              BrowserAddress.pageKey(secured) != landed,
              // One navigation counts once, however many hosts it goes over.
              byPerson || !upgradedHosts.isEmpty || recent.allow(now: now) else { return nil }
        upgradedHosts.insert(Self.host(url))
        return secured
    }

    private static func host(_ url: URL) -> String { url.host?.lowercased() ?? "" }

    /// The error's text. «No secure connection» is said only when that was seen: HTTPS was asked and the site refused it
    /// or led back to HTTP.
    public func message(_ message: String, code: Int?) -> String {
        switch code {
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            return original.map { upgradedHosts.contains(Self.host($0)) } == true ? Strings.Browser.errorHttpOnly : message
        case NSURLErrorCannotConnectToHost, NSURLErrorSecureConnectionFailed:
            return original != nil ? Strings.Browser.errorHttpOnly : message
        default:
            return message
        }
    }
}

/// Why a page did not open, in the app's language: the system's own texts come in the phone's.
public enum BrowserPageError {
    public static func message(for error: Error) -> String {
        let error = error as NSError
        guard error.domain == NSURLErrorDomain else { return error.localizedDescription }
        switch error.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff:
            return Strings.Apps.offline
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return Strings.Browser.errorNotFound
        case NSURLErrorTimedOut, NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
            return Strings.Browser.errorTimeout
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            // Plain HTTP was not even asked: what the site can do is known to `BrowserHTTPSFallback`.
            return Strings.Browser.loadFailed
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
             NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired:
            return Strings.Browser.errorInsecure
        default:
            return error.localizedDescription
        }
    }
}

/// RFC 3492 for one host label, without the `xn--` prefix.
enum Punycode {
    private static let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700, initialBias = 72, initialN = 128

    static func encode(_ label: String) -> String? {
        let scalars = label.unicodeScalars.map { Int($0.value) }
        guard !scalars.isEmpty, scalars.count <= 63 else { return nil }
        var output = scalars.filter { $0 < 128 }.compactMap { UnicodeScalar($0).map(Character.init) }
        let basic = output.count
        var handled = basic, n = initialN, delta = 0, bias = initialBias
        if basic > 0 { output.append("-") }
        while handled < scalars.count {
            guard let next = scalars.filter({ $0 >= n }).min() else { return nil }
            delta += (next - n) * (handled + 1)
            n = next
            for value in scalars {
                if value < n { delta += 1 }
                guard value == n else { continue }
                var q = delta, k = base
                while true {
                    let t = threshold(k, bias)
                    if q < t { break }
                    output.append(digit(t + (q - t) % (base - t)))
                    q = (q - t) / (base - t)
                    k += base
                }
                output.append(digit(q))
                bias = adapt(delta, handled + 1, first: handled == basic)
                delta = 0
                handled += 1
            }
            delta += 1
            n += 1
        }
        return output.count <= 59 ? String(output) : nil
    }

    static func decode(_ text: String) -> String? {
        guard text.count <= 59, text.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        var output: [UnicodeScalar] = []
        var rest = Substring(text)
        if let dash = text.lastIndex(of: "-") {
            output = Array(text[..<dash].unicodeScalars)
            rest = text[text.index(after: dash)...]
        }
        var n = initialN, i = 0, bias = initialBias
        while !rest.isEmpty {
            let old = i
            var weight = 1, k = base
            while true {
                guard let character = rest.popFirst(), let value = value(of: character) else { return nil }
                let (product, overflow) = value.multipliedReportingOverflow(by: weight)
                guard !overflow, product < 0x110000 * 64 else { return nil }
                i += product
                let t = threshold(k, bias)
                if value < t { break }
                weight *= base - t
                guard weight < 1 << 40 else { return nil }
                k += base
            }
            bias = adapt(i - old, output.count + 1, first: old == 0)
            n += i / (output.count + 1)
            i %= output.count + 1
            guard n < 0x110000, let scalar = UnicodeScalar(n) else { return nil }
            output.insert(scalar, at: i)
            i += 1
        }
        var result = String.UnicodeScalarView()
        result.append(contentsOf: output)
        return String(result)
    }

    private static func threshold(_ k: Int, _ bias: Int) -> Int { min(max(k - bias, tMin), tMax) }
    private static func digit(_ value: Int) -> Character { Character(UnicodeScalar(UInt8(value < 26 ? value + 97 : value + 22))) }
    private static func value(of character: Character) -> Int? {
        guard let ascii = character.asciiValue else { return nil }
        switch ascii {
        case 97...122: return Int(ascii) - 97
        case 65...90: return Int(ascii) - 65
        case 48...57: return Int(ascii) - 22
        default: return nil
        }
    }
    private static func adapt(_ delta: Int, _ count: Int, first: Bool) -> Int {
        var delta = first ? delta / damp : delta / 2, k = 0
        delta += delta / count
        while delta > ((base - tMin) * tMax) / 2 {
            delta /= base - tMin
            k += base
        }
        return k + (base - tMin + 1) * delta / (delta + skew)
    }
}

/// Safe local names for files whose name a web server chose.
public enum BrowserDownloadName {
    /// The longest name APFS takes is 255 bytes; room is left for the ` 2` of a repeated download.
    static let maxBytes = 200

    /// Strips folders, control and direction-override characters and leading dots; keeps the extension when shortening.
    public static func safe(_ raw: String) -> String {
        let base = raw.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? ""
        let kept = base.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0..<0x20, 0x7F...0x9F, 0x200B...0x200F, 0x2028...0x202E, 0x2060...0x2069, 0x061C, 0xFEFF: return false
            default: return true
            }
        }
        var name = String(String.UnicodeScalarView(kept)).replacingOccurrences(of: ":", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return "download" }
        guard name.utf8.count > maxBytes else { return name }
        var ext = (name as NSString).pathExtension
        if ext.utf8.count > 16 { ext = "" }
        var stem = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        let room = maxBytes - (ext.isEmpty ? 0 : ext.utf8.count + 1)
        while stem.utf8.count > room { stem.removeLast() }
        stem = stem.trimmingCharacters(in: .whitespacesAndNewlines)
        return ext.isEmpty ? stem : stem + "." + ext
    }

    /// `name`, or `name 2`, `name 3`… until `taken` says it is free.
    public static func unique(_ name: String, taken: (String) -> Bool) -> String {
        guard taken(name) else { return name }
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var counter = 2
        while true {
            let next = ext.isEmpty ? "\(stem) \(counter)" : "\(stem) \(counter).\(ext)"
            if !taken(next) { return next }
            counter += 1
        }
    }
}

/// Formats a webpage selection and its source link as a chat message with a `blockquote` entity.
public enum BrowserQuoteMessage {
    public static let maxQuoteLength = 1200

    public struct Formatted: Equatable, Sendable {
        public let text: String
        public let entities: [TextEntity]

        public init(text: String, entities: [TextEntity]) {
            self.text = text
            self.entities = entities
        }
    }

    public static func format(quote rawQuote: String, url: URL?, comment rawComment: String = "") -> Formatted? {
        var clean = rawQuote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if clean.count > maxQuoteLength {
            clean = String(clean.prefix(maxQuoteLength)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
        }
        let comment = rawComment.trimmingCharacters(in: .whitespacesAndNewlines)
        let quoteUnits = clean.utf16.count
        var entities: [TextEntity] = [TextEntity(type: "blockquote", offset: 0, length: quoteUnits)]

        var parts = [clean]
        if !comment.isEmpty {
            parts.append(comment)
        }
        if let url, BrowserAddress.isWebURL(url) {
            parts.append(url.absoluteString)
        }
        let text = parts.joined(separator: "\n\n")
        entities = TextEntity.trimmed(entities, in: text)
        return Formatted(text: text, entities: entities)
    }
}

/// Formats links shared to chats (with optional comment) and Saved Messages («Заметки», with page title).
public enum BrowserShareMessage {
    public static func formatLink(url: URL, comment rawComment: String = "") -> String {
        let comment = rawComment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !comment.isEmpty else { return url.absoluteString }
        return comment + "\n" + url.absoluteString
    }

    public static func formatNote(title rawTitle: String?, url: URL) -> String {
        let title = (rawTitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let host = BrowserAddress.displayHost(for: url)
        if !title.isEmpty,
           title.caseInsensitiveCompare(host) != .orderedSame,
           title.caseInsensitiveCompare(url.absoluteString) != .orderedSame {
            return title + "\n" + url.absoluteString
        }
        return url.absoluteString
    }
}

/// Compact local match from browser bookmarks or regular browsing history shown inside chat list search.
public struct BrowserLibraryMatch: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let url: URL
    public let title: String
    public let host: String
    public let isBookmark: Bool

    public init(url: URL, title: String, host: String, isBookmark: Bool) {
        self.id = url.absoluteString
        self.url = url
        self.title = title
        self.host = host
        self.isBookmark = isBookmark
    }
}

/// Persistence contract for browser user preferences (testable in-memory).
public protocol BrowserPreferencesStoring: AnyObject {
    var openLinksInApp: Bool { get set }
    var searchEngine: BrowserSearchEngine? { get set }
    var trackingProtectionEnabled: Bool { get set }
    var protectionDisabledHosts: [String] { get set }
}

/// Default `UserDefaults`-backed browser preferences.
public final class UserDefaultsBrowserPreferences: BrowserPreferencesStoring {
    private let defaults: UserDefaults
    private let inAppKey: String
    private let engineKey: String
    private let protectionKey: String
    private let disabledHostsKey: String

    public init(defaults: UserDefaults = .standard, prefix: String = "zeyt.browser") {
        self.defaults = defaults
        self.inAppKey = "\(prefix).open_in_app"
        self.engineKey = "\(prefix).search_engine"
        self.protectionKey = "\(prefix).tracking_protection"
        self.disabledHostsKey = "\(prefix).protection_disabled_hosts"
    }

    public var openLinksInApp: Bool {
        get {
            if defaults.object(forKey: inAppKey) == nil { return true }
            return defaults.bool(forKey: inAppKey)
        }
        set { defaults.set(newValue, forKey: inAppKey) }
    }

    public var searchEngine: BrowserSearchEngine? {
        get {
            guard let raw = defaults.string(forKey: engineKey) else { return nil }
            return BrowserSearchEngine(rawValue: raw)
        }
        set {
            if let newValue { defaults.set(newValue.rawValue, forKey: engineKey) }
            else { defaults.removeObject(forKey: engineKey) }
        }
    }

    public var trackingProtectionEnabled: Bool {
        get {
            if defaults.object(forKey: protectionKey) == nil { return true }
            return defaults.bool(forKey: protectionKey)
        }
        set { defaults.set(newValue, forKey: protectionKey) }
    }

    public var protectionDisabledHosts: [String] {
        get { defaults.stringArray(forKey: disabledHostsKey) ?? [] }
        set { defaults.set(newValue, forKey: disabledHostsKey) }
    }
}

/// A locally saved browser bookmark belonging to the signed-in account.
public struct BrowserBookmark: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public let url: URL
    public var title: String
    public let createdAt: Date

    public init(id: UUID = UUID(), url: URL, title: String, createdAt: Date = Date()) {
        self.id = id
        self.url = url
        self.title = title
        self.createdAt = createdAt
    }

    public var displayHost: String { BrowserAddress.displayHost(for: url) }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let host = displayHost
        return host.isEmpty ? url.absoluteString : host
    }
}

/// A local browsing history entry (never recorded for private tabs or preview mode).
public struct BrowserHistoryEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: UUID
    public let url: URL
    public var title: String
    public var visitedAt: Date

    public init(id: UUID = UUID(), url: URL, title: String, visitedAt: Date = Date()) {
        self.id = id
        self.url = url
        self.title = title
        self.visitedAt = visitedAt
    }

    public var displayHost: String { BrowserAddress.displayHost(for: url) }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let host = displayHost
        return host.isEmpty ? url.absoluteString : host
    }
}

/// Tracks one file download initiated in the built-in browser.
public struct BrowserDownloadItem: Identifiable, Equatable, Sendable {
    public enum Status: Equatable, Sendable {
        case inProgress
        case completed
        case failed(String)
    }

    public let id: UUID
    public var fileName: String
    public let sourceURL: URL?
    public var localURL: URL?
    public var bytesWritten: Int64
    public var totalBytes: Int64?
    public var status: Status
    public let startedAt: Date

    public init(
        id: UUID = UUID(),
        fileName: String,
        sourceURL: URL?,
        localURL: URL? = nil,
        bytesWritten: Int64 = 0,
        totalBytes: Int64? = nil,
        status: Status = .inProgress,
        startedAt: Date = Date()
    ) {
        self.id = id
        self.fileName = fileName
        self.sourceURL = sourceURL
        self.localURL = localURL
        self.bytesWritten = bytesWritten
        self.totalBytes = totalBytes
        self.status = status
        self.startedAt = startedAt
    }

    public var progress: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(max(Double(bytesWritten) / Double(totalBytes), 0), 1)
    }
}

/// A regular tab kept between launches: where it was and which chat opened it. Private tabs are never saved.
public struct BrowserSavedTab: Codable, Equatable, Sendable {
    public let id: UUID
    public let url: URL
    public let title: String
    public let lastActiveAt: Date
    public let chatID: String?
    public let chatName: String?
    public let messageID: String?

    init?(_ tab: BrowserTab) {
        guard !tab.isPrivate, let url = tab.url, BrowserAddress.isWebURL(url), BrowserPersistedData.holds(url) else { return nil }
        id = tab.id
        self.url = url
        title = tab.title
        lastActiveAt = tab.lastActiveAt
        chatID = tab.origin?.conversationID
        chatName = tab.origin?.conversationName
        messageID = tab.origin?.messageID
    }

    var tab: BrowserTab {
        let origin = chatID.map { BrowserOrigin(conversationID: $0, conversationName: chatName ?? "", messageID: messageID) }
        return BrowserTab(id: id, url: url, title: title, isSecure: url.scheme?.lowercased() == "https", origin: origin, lastActiveAt: lastActiveAt)
    }
}

/// Account-scoped persisted bookmarks, history and open regular tabs.
public struct BrowserPersistedData: Codable, Equatable, Sendable {
    public var bookmarks: [BrowserBookmark]
    public var history: [BrowserHistoryEntry]
    public var tabs: [BrowserSavedTab]
    public var activeTabID: UUID?

    public init(
        bookmarks: [BrowserBookmark] = [],
        history: [BrowserHistoryEntry] = [],
        tabs: [BrowserSavedTab] = [],
        activeTabID: UUID? = nil
    ) {
        self.bookmarks = bookmarks
        self.history = history
        self.tabs = tabs
        self.activeTabID = activeTabID
    }

    /// The longest address written down. A page chooses its own (`history.replaceState` takes megabytes); one that carries
    /// its whole document in it is not worth keeping, and must not cost the rest of the file.
    public static let maxURLBytes = 8 * 1024
    public static func holds(_ url: URL) -> Bool { url.absoluteString.utf8.count <= maxURLBytes }

    /// A page's title as it is kept and shown; pages choose its length as well.
    public static func title(_ raw: String) -> String {
        String(raw.prefix(2_000).trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
    }

    /// One unreadable entry does not cost the others.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func list<T: Decodable>(_ key: CodingKeys) -> [T] {
            ((try? values.decodeIfPresent([Lossy<T>].self, forKey: key)) ?? nil)?.compactMap(\.value) ?? []
        }
        bookmarks = list(.bookmarks)
        history = list(.history)
        tabs = list(.tabs)
        activeTabID = (try? values.decodeIfPresent(UUID.self, forKey: .activeTabID)) ?? nil
    }

    private struct Lossy<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    /// The bookmarks of a file that does not read as a whole, cut short or damaged elsewhere: every entry that is whole.
    /// They were saved by hand, so they outlive whatever happens to the history and the tabs beside them.
    static func salvagedBookmarks(from data: Data) -> [BrowserBookmark] {
        guard let start = data.range(of: Data("\"bookmarks\":[".utf8)) else { return [] }
        var found: [BrowserBookmark] = []
        var depth = 0, inString = false, escaped = false
        var entry = start.upperBound
        for index in start.upperBound..<data.endIndex {
            let byte = data[index]
            if inString {
                if escaped { escaped = false }
                else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { inString = false }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""): inString = true
            case UInt8(ascii: "{"):
                if depth == 0 { entry = index }
                depth += 1
            case UInt8(ascii: "}"):
                depth -= 1
                if depth == 0, let bookmark = try? JSONDecoder().decode(BrowserBookmark.self, from: data[entry...index]) { found.append(bookmark) }
            case UInt8(ascii: "]"):
                if depth == 0 { return found }
            default: break
            }
        }
        return found
    }
}

/// Persistence contract for account-scoped browser data (testable in-memory).
public protocol BrowserDataStoring: AnyObject {
    /// `nil`: there is a file, but it cannot be read now (before the phone's first unlock). It must not be overwritten.
    func load() -> BrowserPersistedData?
    func save(_ data: BrowserPersistedData)
    func clear()
    /// The copy of a damaged file set aside by `load` holds history too: it goes when the person clears the history.
    func clearDamagedCopy()
    /// Finishes what `save` put off: the app is leaving the screen and may be closed there.
    func flush()
}

extension BrowserDataStoring {
    public func clearDamagedCopy() {}
    public func flush() {}
}

/// JSON file store under `Brand.support/browser/<account>.json`, cleared on sign-out. Encoding and writing happen off the
/// main thread; of several saves in a row only the last one is written.
public final class FileBrowserDataStore: BrowserDataStoring, @unchecked Sendable {
    /// One for every account: a late save can never land after a wipe that followed it.
    private static let queue = DispatchQueue(label: "org.zeyt.browser.data", qos: .utility)
    /// Several saves within this time are one write: a page that renames itself every moment does not keep the disk busy.
    private static let delay: TimeInterval = 0.3
    /// Several times the fullest file there can be. A larger one is written without its tabs, then without its history.
    static let maxBytes = 16 * 1024 * 1024

    /// What waits to be written, by file and for every store of the app: wiping an account's data drops it whichever store
    /// asked for it, also one that was replaced a moment ago.
    private static let lock = NSLock()
    private nonisolated(unsafe) static var pending: [URL: BrowserPersistedData] = [:]

    private let fileURL: URL

    public convenience init(account: String) { self.init(account: account, directory: Self.directory) }

    init(account: String, directory: URL) {
        let safe = account.map { ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "_" }
        self.fileURL = directory.appendingPathComponent("\(String(safe)).json")
    }

    private static var directory: URL { Brand.support.appendingPathComponent("browser", isDirectory: true) }

    public func load() -> BrowserPersistedData? {
        Self.queue.sync {
            write()
            let data: Data
            do { data = try Data(contentsOf: fileURL) } catch {
                return FileManager.default.fileExists(atPath: fileURL.path) ? nil : BrowserPersistedData()
            }
            // Read whatever its size: files of earlier versions had no limit, and the next save puts them right.
            if var decoded = try? JSONDecoder().decode(BrowserPersistedData.self, from: data) {
                decoded.history.removeAll { !BrowserPersistedData.holds($0.url) }
                decoded.tabs.removeAll { !BrowserPersistedData.holds($0.url) }
                return decoded
            }
            // Damaged: set aside for a look, so the next save does not destroy it.
            try? FileManager.default.removeItem(at: damagedURL)
            try? FileManager.default.moveItem(at: fileURL, to: damagedURL)
            let salvaged = BrowserPersistedData(bookmarks: BrowserPersistedData.salvagedBookmarks(from: data))
            // Written back at once: the person may change nothing in this launch, and the next one would find no file.
            if !salvaged.bookmarks.isEmpty { write(salvaged) }
            return salvaged
        }
    }

    private var damagedURL: URL { fileURL.appendingPathExtension("damaged") }

    public func save(_ data: BrowserPersistedData) {
        let scheduled: Bool = Self.lock.withLock { Self.pending.updateValue(data, forKey: fileURL) != nil }
        guard !scheduled else { return }
        Self.queue.asyncAfter(deadline: .now() + Self.delay) { [self] in write() }
    }

    /// On the queue: writes what waits to be written.
    private func write() {
        if let data = Self.lock.withLock({ Self.pending.removeValue(forKey: fileURL) }) { write(data) }
    }

    private func write(_ data: BrowserPersistedData) {
        guard let encoded = Self.encoded(data) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoded.write(to: fileURL, options: .atomic)
    }

    static func encoded(_ data: BrowserPersistedData, maxBytes: Int = maxBytes) -> Data? {
        var data = data
        guard let whole = try? JSONEncoder().encode(data) else { return nil }
        if whole.count <= maxBytes { return whole }
        data.tabs = []
        data.activeTabID = nil
        if let smaller = try? JSONEncoder().encode(data), smaller.count <= maxBytes { return smaller }
        data.history = []
        return try? JSONEncoder().encode(data)
    }

    public func clear() {
        Self.queue.sync {
            _ = Self.lock.withLock { Self.pending.removeValue(forKey: fileURL) }
            try? FileManager.default.removeItem(at: fileURL)
            try? FileManager.default.removeItem(at: damagedURL)
        }
    }

    public func clearDamagedCopy() { Self.queue.async { [self] in try? FileManager.default.removeItem(at: damagedURL) } }

    public func flush() { Self.queue.sync { write() } }

    /// Sign-out on a launch where no account was opened: nobody's bookmarks, history or tabs stay.
    public static func clearAll() { clearAll(in: directory) }

    static func clearAll(in directory: URL) {
        queue.sync {
            lock.withLock { pending = pending.filter { $0.key.deletingLastPathComponent().standardizedFileURL != directory.standardizedFileURL } }
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
