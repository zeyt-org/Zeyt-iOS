import Foundation

/// Built-in declarative WebKit content blocking rules and URL tracking parameter cleaner
/// for Zeyt Browser. Uses WebKit's native `WKContentRuleList` format (no third-party
/// extension runtimes or GPL code).
public enum BrowserProtectionRules {
    /// Identifier passed to `WKContentRuleListStore`. Bump suffix whenever rules change
    /// so WebKit compiles the updated bytecode automatically.
    public static let rulesIdentifier = "zeyt.browser.protection.v1"

    /// Third-party advertising networks and exchanges blocked before requests leave the device.
    public static let adDomains: [String] = [
        // Google & global display networks
        "doubleclick.net",
        "googlesyndication.com",
        "googleadservices.com",
        "adservice.google.com",
        "adservice.google.ru",
        "pagead2.googlesyndication.com",
        "tpc.googlesyndication.com",
        "amazon-adsystem.com",
        "adnxs.com",
        "rubiconproject.com",
        "pubmatic.com",
        "openx.net",
        "casalemedia.com",
        "criteo.com",
        "criteo.net",
        "taboola.com",
        "outbrain.com",
        "mgid.com",
        "media.net",
        "adroll.com",
        "bidswitch.net",
        "sharethrough.com",
        "smartadserver.com",
        "teads.tv",
        "revcontent.com",
        "triplelift.com",
        "33across.com",
        "yieldmo.com",
        "gumgum.com",
        "kargo.com",
        "sovrn.com",
        "lijit.com",
        "adform.net",
        "flashtalking.com",
        "serving-sys.com",
        "adsrvr.org",
        "spotxchange.com",
        "indexww.com",
        "zemanta.com",
        "nativo.com",
        "zedo.com",
        "rtbhouse.com",
        "popads.net",
        "propellerads.com",
        "exoclick.com",
        "adsterra.com",
        "monetag.com",
        "inmobi.com",
        "smaato.net",
        "unityads.unity3d.com",
        "vungle.com",
        "applovin.com",
        // RU / CIS ad networks
        "an.yandex.ru",
        "yandexadexchange.net",
        "adfox.ru",
        "ad.mail.ru",
        "r.mradx.net",
        "target.my.com",
        "ads.vk.com",
        "begun.ru",
        "relap.io",
        "smi2.ru",
        "lentainform.com",
        "marketgid.com",
        // Data brokers / ad ID sync
        "crwdcntrl.net",
        "bluekai.com",
        "demdex.net",
        "krxd.net",
        "rlcdn.com",
        "tapad.com",
        "exelator.com",
        "eyeota.net",
        "agkn.com",
        "id5-sync.com",
        "liadm.com",
        "liveramp.com",
    ]

    /// Third-party analytics, session replay, and pixel tracking domains.
    public static let trackerDomains: [String] = [
        "google-analytics.com",
        "analytics.google.com",
        "ssl.google-analytics.com",
        "mc.yandex.ru",
        "mc.yandex.com",
        "mc.webvisor.org",
        "top-fwz1.mail.ru",
        "counter.rambler.ru",
        "counter.yadro.ru",
        "tns-counter.ru",
        "hotjar.com",
        "hotjar.io",
        "fullstory.com",
        "mixpanel.com",
        "amplitude.com",
        "segment.io",
        "segment.com",
        "heapanalytics.com",
        "clarity.ms",
        "analytics.tiktok.com",
        "tr.snapchat.com",
        "analytics.twitter.com",
        "ads-twitter.com",
        "px.ads.linkedin.com",
        "snap.licdn.com",
        "ct.pinterest.com",
        "scorecardresearch.com",
        "quantserve.com",
        "chartbeat.com",
        "chartbeat.net",
        "bam.nr-data.net",
        "js.hs-analytics.net",
        "track.hubspot.com",
        "munchkin.marketo.net",
        "crazyegg.com",
        "mouseflow.com",
        "luckyorange.com",
        "statcounter.com",
        "histats.com",
        "kissmetrics.com",
        "parsely.com",
        "omtrdc.net",
        "2o7.net",
        "adobedtm.com",
        "appsflyer.com",
        "adjust.com",
        "branch.io",
        "braze.com",
        "clevertap.com",
    ]

    /// Path-scoped third-party tracking beacons on multi-purpose hosts so first-party
    /// browsing and login on those domains keep working normally.
    public static let thirdPartyPathFilters: [String] = [
        "^https?://([^/]+\\.)?facebook\\.com/tr[/?]",
        "^https?://connect\\.facebook\\.net/.*/signals/",
        "^https?://([^/]+\\.)?vk\\.com/rtrg[/?]",
        "^https?://yastatic\\.net/pcode/",
    ]

    /// Cross-site domains whose cookies are stripped on third-party requests while
    /// first-party logins remain unaffected.
    public static let thirdPartyCookieDomains: [String] = [
        "facebook.com",
        "instagram.com",
        "tiktok.com",
        "twitter.com",
        "x.com",
        "linkedin.com",
        "pinterest.com",
        "vk.com",
        "ok.ru",
        "doubleclick.net",
        "googlesyndication.com",
        "criteo.com",
        "adsrvr.org",
        "adnxs.com",
        "scorecardresearch.com",
        "quantserve.com",
        "mc.yandex.ru",
    ]

    /// Conservative cosmetic selectors hiding collapsed ad slots without affecting page content.
    public static let cosmeticSelectors: [String] = [
        ".adsbygoogle",
        "ins.adsbygoogle",
        "[id^=\"google_ads_iframe\"]",
        "[id^=\"div-gpt-ad\"]",
        "[data-ad-slot]",
        "[data-google-query-id]",
        "iframe[src*=\"doubleclick.net\"]",
        "iframe[src*=\"googlesyndication.com\"]",
        "iframe[src*=\"an.yandex.ru\"]",
        "div[id^=\"yandex_rtb_\"]",
        ".OUTBRAIN",
        ".taboola-container",
        "[id^=\"taboola-\"]",
        "[data-taboola-container]",
    ]

    /// Builds a valid WebKit Content Blocker JSON document suitable for `WKContentRuleListStore`.
    public static func compiledJSON() -> String {
        var rules: [[String: Any]] = []
        rules.reserveCapacity(adDomains.count + trackerDomains.count + thirdPartyPathFilters.count + thirdPartyCookieDomains.count + 1)

        for domain in adDomains + trackerDomains {
            rules.append([
                "trigger": [
                    "url-filter": domainFilter(domain),
                    "load-type": ["third-party"],
                ],
                "action": ["type": "block"],
            ])
        }

        for filter in thirdPartyPathFilters {
            rules.append([
                "trigger": [
                    "url-filter": filter,
                    "load-type": ["third-party"],
                ],
                "action": ["type": "block"],
            ])
        }

        for domain in thirdPartyCookieDomains {
            rules.append([
                "trigger": [
                    "url-filter": domainFilter(domain),
                    "load-type": ["third-party"],
                ],
                "action": ["type": "block-cookies"],
            ])
        }

        if !cosmeticSelectors.isEmpty {
            rules.append([
                "trigger": [
                    "url-filter": "^https?://",
                ],
                "action": [
                    "type": "css-display-none",
                    "selector": cosmeticSelectors.joined(separator: ", "),
                ],
            ])
        }

        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: []),
              let json = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return json
    }

    private static func domainFilter(_ domain: String) -> String {
        let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
        return "^https?://([^/]+\\.)?\(escaped)[:/]"
    }
}

/// Removes well-known cross-site tracking query parameters from web URLs (for clean sharing and navigation).
public enum BrowserURLCleaner {
    /// Unambiguous advertising and campaign tracking query parameters.
    public static let trackingParameters: Set<String> = [
        "utm_source",
        "utm_medium",
        "utm_campaign",
        "utm_term",
        "utm_content",
        "utm_id",
        "utm_cid",
        "utm_reader",
        "utm_name",
        "utm_referrer",
        "fbclid",
        "gclid",
        "gbraid",
        "wbraid",
        "dclid",
        "yclid",
        "ysclid",
        "ymclid",
        "mc_cid",
        "mc_eid",
        "msclkid",
        "ttclid",
        "twclid",
        "igshid",
        "igsh",
        "_hsenc",
        "_hsmi",
        "mkt_tok",
        "vero_id",
        "oly_enc_id",
        "oly_anon_id",
        "rb_clickid",
        "s_cid",
    ]

    /// Returns a URL with tracking query parameters stripped, or the original URL if unchanged.
    public static func stripTrackingParameters(from url: URL) -> URL {
        guard BrowserAddress.isWebURL(url),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems, !items.isEmpty else {
            return url
        }
        let filtered = items.filter { !trackingParameters.contains($0.name.lowercased()) }
        guard filtered.count != items.count else { return url }
        components.queryItems = filtered.isEmpty ? nil : filtered
        return components.url ?? url
    }
}

/// Signed metadata describing a downloadable `protection-rules.zlib` bundle hosted on `zeyt.org`.
public struct BrowserFilterManifest: Codable, Equatable, Sendable {
    public static let defaultManifestURL = URL(string: "https://zeyt.org/browser/filters/manifest.json")!
    public static let maxCompressedBytes = 5 * 1024 * 1024
    public static let maxRulesCount = 150_000
    public static let updateIntervalSeconds: TimeInterval = 24 * 60 * 60

    public let version: Int
    public let sha256: String
    public let rulesCount: Int
    public let updatedAt: String
    public let url: URL

    enum CodingKeys: String, CodingKey {
        case version
        case sha256
        case rulesCount = "rules_count"
        case updatedAt = "updated_at"
        case url
    }

    public init(version: Int, sha256: String, rulesCount: Int, updatedAt: String, url: URL) {
        self.version = version
        self.sha256 = sha256.lowercased()
        self.rulesCount = rulesCount
        self.updatedAt = updatedAt
        self.url = url
    }

    /// Validates schema version, SHA-256 format, rule count cap, and strict HTTPS `zeyt.org` origin pinning.
    public var isValid: Bool {
        guard version == 1 else { return false }
        guard (1...Self.maxRulesCount).contains(rulesCount) else { return false }
        guard Self.isValidSHA256(sha256) else { return false }
        guard Self.isAllowedOrigin(url) else { return false }
        guard parsedUpdatedAt != nil else { return false }
        return true
    }

    /// Stable WebKit `WKContentRuleListStore` identifier derived from the bundle checksum.
    public var storeIdentifier: String {
        "zeyt.browser.protection.\(sha256.prefix(12))"
    }

    public var parsedUpdatedAt: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: updatedAt)
    }

    public func isNewer(than other: BrowserFilterManifest?) -> Bool {
        guard let other else { return true }
        guard sha256.lowercased() != other.sha256.lowercased() else { return false }
        guard let lhs = parsedUpdatedAt, let rhs = other.parsedUpdatedAt else { return false }
        return lhs > rhs
    }

    public static func isAllowedOrigin(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty else {
            return false
        }
        return host == "zeyt.org" || host.hasSuffix(".zeyt.org")
    }

    public static func isValidSHA256(_ value: String) -> Bool {
        guard value.count == 64 else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57) ||
            (scalar.value >= 97 && scalar.value <= 102) ||
            (scalar.value >= 65 && scalar.value <= 70)
        }
    }
}

/// Guards the compilation of a large filter list, which takes seconds and a few hundred megabytes: iOS may close the app
/// in the middle of it, and the next launch would begin it again.
public struct BrowserFilterCompileGuard {
    /// Launches that may end during the compilation of one list before the short list is used instead of it.
    public static let maxInterrupted = 2
    private static let key = "zeyt.browser.filters.compiling"
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// Deaths so long ago say nothing about the phone as it is now.
    public static let remembered: TimeInterval = 7 * 24 * 60 * 60

    /// `false`: compiling `identifier` ended the app twice. The next bundle has another identifier and is tried again, and
    /// the same one after a while.
    public func mayCompile(_ identifier: String, now: Date = Date()) -> Bool { interrupted(identifier, now) < Self.maxInterrupted }

    public func begin(_ identifier: String, now: Date = Date()) { mark(identifier, interrupted(identifier, now) + 1, now) }

    /// The app leaves the screen. iOS closes apps there for reasons of its own, and the person from the app switcher:
    /// neither is the list's fault. `begin` follows when the app comes back and the compilation still goes on.
    public func suspend(_ identifier: String, now: Date = Date()) {
        let before = interrupted(identifier, now) - 1
        if before > 0 { mark(identifier, before, now) } else { end() }
    }

    /// The compilation ended, well or not: the app is still here.
    public func end() { defaults.removeObject(forKey: Self.key) }

    private func mark(_ identifier: String, _ count: Int, _ now: Date) {
        defaults.set(["id": identifier, "count": count, "at": now], forKey: Self.key)
    }

    private func interrupted(_ identifier: String, _ now: Date) -> Int {
        guard let mark = defaults.dictionary(forKey: Self.key), mark["id"] as? String == identifier,
              let at = mark["at"] as? Date, abs(now.timeIntervalSince(at)) < Self.remembered else { return 0 }
        return mark["count"] as? Int ?? 0
    }

    /// WebKit writes a list as `ContentRuleList` and six random characters and renames it when it is whole
    /// (`ContentRuleList-<identifier>`). One whose compilation was cut off stays for good, tens of megabytes each.
    static func isLeftover(_ name: String) -> Bool {
        let prefix = "ContentRuleList"
        return name.hasPrefix(prefix) && name.count == prefix.count + 6 && name.dropFirst(prefix.count).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// Removes such files written before `launch`: a later one may belong to a compilation that is running now.
    public static func removeLeftovers(in directory: URL, before launch: Date) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where isLeftover(file.lastPathComponent) {
            guard let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, changed < launch else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Where `WKContentRuleListStore.default()` keeps its lists.
    public static var defaultListDirectory: URL? {
        guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first, let bundle = Bundle.main.bundleIdentifier else { return nil }
        return library.appendingPathComponent("WebKit/\(bundle)/ContentRuleLists", isDirectory: true)
    }
}
