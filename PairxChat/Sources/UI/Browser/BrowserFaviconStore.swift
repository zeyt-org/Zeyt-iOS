import CryptoKit
import SwiftUI
import UIKit

/// Privacy-preserving favicon cache for Zeyt Browser.
///
/// - Never contacts third-party favicon proxies (icons come solely from pages the user opens).
/// - Regular tabs cache downscaled PNGs per account under `Caches/ZeytBrowser/<account>/favicons`
///   and wipe them on «Clear browsing data» or sign-out.
/// - Private tabs keep icons strictly in memory keyed by `tabID` (never reading from or writing
///   to the regular disk cache) and purge them as soon as the private tab closes.
@MainActor
final class BrowserFaviconStore: ObservableObject {
    @Published private(set) var hostIcons: [String: UIImage] = [:]
    /// With the site each icon came from: a private tab that moved on does not keep the previous site's icon.
    @Published private(set) var privateTabIcons: [UUID: (host: String, image: UIImage)] = [:]

    private var account: String?
    private var preview = false
    private var diskDirectory: URL?
    private var inFlightKeys: Set<String> = []
    private var failedKeys: Set<String> = []

    private nonisolated static let maxDownloadBytes = 512 * 1024
    private nonisolated static let maxIconDimension: CGFloat = 96
    private static let maxMemoryHosts = 80
    private static let diskFreshnessSeconds: TimeInterval = 7 * 24 * 60 * 60

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    func install(account: String, preview: Bool) {
        if self.account == account, self.preview == preview { return }
        hostIcons.removeAll()
        privateTabIcons.removeAll()
        inFlightKeys.removeAll()
        failedKeys.removeAll()
        self.account = account
        self.preview = preview
        self.diskDirectory = preview ? nil : Self.makeDirectory(for: account)
    }

    func uninstall(account: String, wipeDisk: Bool) {
        guard self.account == account else { return }
        if wipeDisk, let dir = diskDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
        hostIcons.removeAll()
        privateTabIcons.removeAll()
        inFlightKeys.removeAll()
        failedKeys.removeAll()
        self.account = nil
        self.diskDirectory = nil
    }

    func clearRegularData() {
        if let dir = diskDirectory {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        hostIcons.removeAll()
        failedKeys.removeAll()
        // An answer still on its way is dropped (`finish`), not stored after the clearing.
        inFlightKeys = inFlightKeys.filter { $0.hasPrefix("priv:") }
    }

    func removePrivateTab(_ tabID: UUID) {
        privateTabIcons.removeValue(forKey: tabID)
        forgetKeys(prefix: "priv:\(tabID.uuidString)")
    }

    func clearPrivate() {
        privateTabIcons.removeAll()
        forgetKeys(prefix: "priv:")
    }

    private func forgetKeys(prefix: String) {
        inFlightKeys = inFlightKeys.filter { !$0.hasPrefix(prefix) }
        failedKeys = failedKeys.filter { !$0.hasPrefix(prefix) }
    }

    /// Whether the answer to `key` is still wanted: the data was not cleared, the tab not closed, the account not left.
    private func finish(_ key: String) -> Bool { inFlightKeys.remove(key) != nil }

    /// Returns a cached favicon for `tab`, strictly isolating private tabs from regular cache.
    func icon(for tab: BrowserTab) -> UIImage? {
        if tab.isPrivate {
            return privateTabIcons[tab.id].flatMap { $0.host == tab.displayHost ? $0.image : nil }
        }
        return icon(forHost: tab.displayHost)
    }

    /// Returns a cached regular-mode favicon for `rawHost`, lazily hydrating from disk if available.
    func icon(forHost rawHost: String) -> UIImage? {
        let host = Self.normalizeHost(rawHost)
        guard !host.isEmpty else { return nil }
        if let cached = hostIcons[host] { return cached }
        guard let dir = diskDirectory else { return nil }
        let fileURL = Self.fileURL(in: dir, host: host)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let key = "disk:\(host)"
        guard !inFlightKeys.contains(key) else { return nil }
        inFlightKeys.insert(key)
        Task { @MainActor [weak self] in
            let loaded = await Task.detached(priority: .utility) { () -> UIImage? in
                guard let data = try? Data(contentsOf: fileURL) else { return nil }
                return UIImage(data: data)
            }.value
            guard let self, self.finish(key), let loaded else { return }
            self.storeInMemory(host: host, image: loaded)
        }
        return nil
    }

    /// Prefetches a real favicon for an already-bookmarked or previously-visited regular-mode URL
    /// (Start Page, Bookmarks, History). Never used for private tabs; never uses third-party proxies.
    func prefetchIfNeeded(for url: URL) {
        guard BrowserAddress.isWebURL(url) else { return }
        let host = BrowserAddress.displayHost(for: url)
        guard !host.isEmpty else { return }
        if hostIcons[host] != nil { return }
        if let dir = diskDirectory {
            let fileURL = Self.fileURL(in: dir, host: host)
            if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
               let modified = attrs[.modificationDate] as? Date,
               Date().timeIntervalSince(modified) < Self.diskFreshnessSeconds {
                _ = icon(forHost: host)
                return
            }
        }

        let dedupKey = "prefetch:\(host)"
        guard !inFlightKeys.contains(dedupKey), !failedKeys.contains(dedupKey) else { return }
        inFlightKeys.insert(dedupKey)

        let session = self.session
        let saveDir = self.diskDirectory

        Task { @MainActor [weak self] in
            let icon = await Self.discoverAndFetchIcon(for: url, session: session)
            guard let self, self.finish(dedupKey) else { return }
            if let icon {
                self.storeInMemory(host: host, image: icon.image)
                Self.write(icon.png, to: saveDir, host: host)
            } else {
                self.failedKeys.insert(dedupKey)
            }
        }
    }

    /// Downloads the best candidate favicon discovered on a page the user just loaded.
    func ingest(candidates: [URL], pageURL: URL, tabID: UUID, isPrivate: Bool) {
        let host = BrowserAddress.displayHost(for: pageURL)
        guard !host.isEmpty else { return }

        if isPrivate {
            if privateTabIcons[tabID]?.host == host { return }
        } else {
            if hostIcons[host] != nil { return }
            if let dir = diskDirectory {
                let fileURL = Self.fileURL(in: dir, host: host)
                if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                   let modified = attrs[.modificationDate] as? Date,
                   Date().timeIntervalSince(modified) < Self.diskFreshnessSeconds {
                    _ = icon(forHost: host)
                    return
                }
            }
        }

        let ordered = Self.filteredCandidates(candidates, pageURL: pageURL, isPrivate: isPrivate)
        guard !ordered.isEmpty else { return }

        let dedupKey = isPrivate ? "priv:\(tabID.uuidString):\(host)" : "reg:\(host)"
        guard !inFlightKeys.contains(dedupKey), !failedKeys.contains(dedupKey) else { return }
        inFlightKeys.insert(dedupKey)

        let session = self.session
        let saveDir = isPrivate ? nil : self.diskDirectory
        // The site's host as it is on the network: `host` may be written in its own letters.
        let site = isPrivate ? BrowserAddress.siteKey(pageURL.host ?? "") : nil

        Task { @MainActor [weak self] in
            let icon = await Self.fetchFirstValidIcon(from: ordered, session: session, sameSiteHost: site)
            guard let self, self.finish(dedupKey) else { return }
            if let icon {
                if isPrivate {
                    self.privateTabIcons[tabID] = (host, icon.image)
                } else {
                    self.storeInMemory(host: host, image: icon.image)
                    Self.write(icon.png, to: saveDir, host: host)
                }
            } else {
                self.failedKeys.insert(dedupKey)
            }
        }
    }

    // MARK: - Private Helpers

    private func storeInMemory(host: String, image: UIImage) {
        if hostIcons.count >= Self.maxMemoryHosts, hostIcons[host] == nil, let oldest = hostIcons.keys.first {
            hostIcons.removeValue(forKey: oldest)
        }
        hostIcons[host] = image
    }

    private struct FetchedIcon: @unchecked Sendable {
        let image: UIImage
        let png: Data?
    }

    private static func write(_ png: Data?, to dir: URL?, host: String) {
        guard let png, let dir else { return }
        let target = fileURL(in: dir, host: host)
        Task.detached(priority: .utility) { try? png.write(to: target, options: .atomic) }
    }

    private nonisolated static func normalizeHost(_ raw: String) -> String {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowered.hasPrefix("www.") ? String(lowered.dropFirst(4)) : lowered
    }

    private static func makeDirectory(for account: String) -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let hash = SHA256.hash(data: Data(account.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        let dir = caches
            .appendingPathComponent("ZeytBrowser", isDirectory: true)
            .appendingPathComponent(hash, isDirectory: true)
            .appendingPathComponent("favicons", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func fileURL(in dir: URL, host: String) -> URL {
        let hash = SHA256.hash(data: Data(host.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent("\(hash).png")
    }

    /// Keeps only safe HTTP(S) raster icon URLs; private tabs strictly require same-site icon hosts
    /// so fetching an icon never contacts a third-party domain.
    private nonisolated static func filteredCandidates(_ candidates: [URL], pageURL: URL, isPrivate: Bool) -> [URL] {
        let pageHost = normalizeHost(pageURL.host ?? "")
        var result: [URL] = []
        var seen: Set<String> = []

        func appendIfValid(_ url: URL) {
            guard BrowserAddress.isWebURL(url) else { return }
            let pathLower = url.path.lowercased()
            if pathLower.hasSuffix(".svg") { return }
            if isPrivate {
                let candidateHost = normalizeHost(url.host ?? "")
                guard candidateHost == pageHost || candidateHost.hasSuffix("." + pageHost) else { return }
            }
            let key = url.absoluteString
            if seen.insert(key).inserted {
                result.append(url)
            }
        }

        for url in candidates {
            appendIfValid(url)
        }
        if var root = URLComponents(url: pageURL, resolvingAgainstBaseURL: false) {
            root.query = nil
            root.fragment = nil
            for path in ["/apple-touch-icon.png", "/favicon.ico"] {
                root.path = path
                if let fallback = root.url {
                    appendIfValid(fallback)
                }
            }
        }
        return Array(result.prefix(5))
    }

    /// Tries `/apple-touch-icon.png`, then `<link rel="...icon...">` from the site's front page, then `/favicon.ico`.
    /// The visited page itself is never asked again: its address may hold a one-time link or do something when opened.
    private nonisolated static func discoverAndFetchIcon(for pageURL: URL, session: URLSession) async -> FetchedIcon? {
        var root = URLComponents(url: pageURL, resolvingAgainstBaseURL: false)
        root?.user = nil
        root?.password = nil
        root?.path = "/"
        root?.query = nil
        root?.fragment = nil

        // 1. Fast path: high-res /apple-touch-icon.png (hits on most modern sites in 1 request).
        if var touch = root {
            touch.path = "/apple-touch-icon.png"
            if let touchURL = touch.url,
               let image = await fetchFirstValidIcon(from: [touchURL], session: session) {
                return image
            }
        }

        // 2. Inspect <link rel="...icon..."> in the page HTML for custom paths (e.g. /assets/favicon.png).
        var fallbacks: [URL] = []
        if let front = root?.url { fallbacks = await fetchHTMLIconLinks(from: front, session: session) }
        if var ico = root {
            ico.path = "/favicon.ico"
            if let icoURL = ico.url {
                fallbacks.append(icoURL)
            }
        }
        let filtered = filteredCandidates(fallbacks, pageURL: pageURL, isPrivate: false)
        return await fetchFirstValidIcon(from: filtered, session: session)
    }

    private nonisolated static func fetchHTMLIconLinks(from pageURL: URL, session: URLSession) async -> [URL] {
        var request = URLRequest(url: pageURL)
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("bytes=0-32767", forHTTPHeaderField: "Range")
        guard let (data, http) = await readBounded(request: request, session: session, maxBytes: 32_768, truncateOnLimit: true, sameSiteHost: nil),
              (200..<300).contains(http.statusCode),
              !data.isEmpty else {
            return []
        }
        let snippet = String(decoding: data, as: UTF8.self)
        return parseIconLinks(in: snippet, baseURL: http.url ?? pageURL)
    }

    private nonisolated static func parseIconLinks(in html: String, baseURL: URL) -> [URL] {
        guard let linkRegex = try? NSRegularExpression(pattern: #"<link\b[^>]*>"#, options: [.caseInsensitive]),
              let relRegex = try? NSRegularExpression(pattern: #"\brel\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive]),
              let hrefRegex = try? NSRegularExpression(pattern: #"\bhref\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive]),
              let sizeRegex = try? NSRegularExpression(pattern: #"(\d+)x(\d+)"#, options: [.caseInsensitive]) else {
            return []
        }
        let ns = html as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        var scored: [(url: URL, score: Int)] = []

        for match in linkRegex.matches(in: html, range: fullRange) {
            let tag = ns.substring(with: match.range)
            let tagNS = tag as NSString
            let tagRange = NSRange(location: 0, length: tagNS.length)
            guard let relMatch = relRegex.firstMatch(in: tag, range: tagRange),
                  let hrefMatch = hrefRegex.firstMatch(in: tag, range: tagRange) else {
                continue
            }
            let rel = tagNS.substring(with: relMatch.range(at: 1)).lowercased()
            guard rel.contains("icon") else { continue }
            let href = tagNS.substring(with: hrefMatch.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !href.isEmpty, let resolved = URL(string: href, relativeTo: baseURL)?.absoluteURL else { continue }
            var score = rel.contains("apple-touch-icon") ? 300 : 100
            if let sMatch = sizeRegex.firstMatch(in: tag, range: tagRange),
               let dim = Int(tagNS.substring(with: sMatch.range(at: 1))) {
                score += min(dim, 256)
            }
            scored.append((resolved, score))
        }
        return scored.sorted { $0.score > $1.score }.map(\.url)
    }

    private nonisolated static func fetchFirstValidIcon(
        from urls: [URL],
        session: URLSession,
        sameSiteHost: String? = nil
    ) async -> FetchedIcon? {
        for url in urls {
            var request = URLRequest(url: url)
            request.httpShouldHandleCookies = false
            request.cachePolicy = .reloadIgnoringLocalCacheData
            guard let (data, http) = await readBounded(
                request: request,
                session: session,
                maxBytes: maxDownloadBytes,
                truncateOnLimit: false,
                sameSiteHost: sameSiteHost
            ),
                  (200..<300).contains(http.statusCode),
                  !data.isEmpty else {
                continue
            }
            guard let raw = UIImage(data: data), raw.size.width >= 12, raw.size.height >= 12 else { continue }
            let image = downscaleIfNeeded(raw, maxSide: maxIconDimension)
            return FetchedIcon(image: image, png: sameSiteHost == nil ? image.pngData() : nil)
        }
        return nil
    }

    private nonisolated static func readBounded(
        request: URLRequest,
        session: URLSession,
        maxBytes: Int,
        truncateOnLimit: Bool,
        sameSiteHost: String?
    ) async -> (Data, HTTPURLResponse)? {
        let delegate: URLSessionTaskDelegate? = sameSiteHost.map { FaviconSameSiteDelegate(allowedHost: $0) }
        guard let (bytes, response) = try? await session.bytes(for: request, delegate: delegate),
              let http = response as? HTTPURLResponse else {
            return nil
        }
        if let sameSiteHost {
            let finalHost = normalizeHost(http.url?.host ?? "")
            if finalHost != sameSiteHost && !finalHost.hasSuffix("." + sameSiteHost) {
                return nil
            }
        }
        if !truncateOnLimit && http.expectedContentLength > Int64(maxBytes) {
            return nil
        }
        var data = Data()
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= maxBytes {
                    if truncateOnLimit { break }
                    return nil
                }
            }
        } catch {
            if !truncateOnLimit || data.isEmpty { return nil }
        }
        return (data, http)
    }

    private nonisolated static func downscaleIfNeeded(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let size = image.size
        let longest = max(size.width, size.height)
        guard longest > maxSide, longest > 0 else { return image }
        let ratio = maxSide / longest
        let target = CGSize(width: floor(size.width * ratio), height: floor(size.height * ratio))
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}

/// Blocks cross-site HTTP redirects when fetching favicons for private tabs.
private final class FaviconSameSiteDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let allowedHost: String

    init(allowedHost: String) {
        self.allowedHost = allowedHost.lowercased()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url,
              let scheme = nextURL.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
              let rawHost = nextURL.host?.lowercased() else {
            completionHandler(nil)
            return
        }
        let host = rawHost.hasPrefix("www.") ? String(rawHost.dropFirst(4)) : rawHost
        if host == allowedHost || host.hasSuffix("." + allowedHost) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}

/// Reusable site icon showing a real cached favicon when available, or a crisp monogram fallback.
struct BrowserSiteIconView: View {
    let icon: UIImage?
    let title: String
    let host: String
    let size: CGFloat
    let cornerRadius: CGFloat
    let font: Font

    var body: some View {
        Group {
            if let icon {
                Image(uiImage: icon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .background(Color(uiColor: .pairxSurface))
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .stroke(Color(uiColor: .separator).opacity(0.25), lineWidth: 0.5)
                    )
            } else {
                let letterSource = host.isEmpty ? title : host
                let letter = letterSource.first.map { String($0).uppercased() } ?? "W"
                let seed = UIAvatarView.colorSeed(id: nil, name: host.isEmpty ? title : host)
                let tone = UIAvatarView.tone(forSeed: seed)
                ZStack {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color(uiColor: tone.fill))
                    Text(letter)
                        .font(font)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .foregroundStyle(Color(uiColor: tone.ink))
                }
                .frame(width: size, height: size)
            }
        }
        .accessibilityHidden(true)
    }
}
