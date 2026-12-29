import Foundation

/// «Вышло обновление»: once per App Store version, someone whose app is older than the one in the
/// App Store is told that an update is out, with a button to the store. Nothing is forced and nothing comes from our
/// servers: the version is Apple's public lookup for the app's bundle, asked with no account or device data.
public enum AppStoreUpdate {
    /// What the App Store lookup says of the app.
    public struct Release: Equatable, Sendable {
        public let version: String
        /// The app's id in the App Store; the store page opens by it.
        public let trackID: Int
        public init(version: String, trackID: Int) { self.version = version; self.trackID = trackID }
    }

    /// `https://itunes.apple.com/lookup?bundleId=…`, in the App Store country of the person (it holds the app's page
    /// in that store); nil without a country, so Apple picks its default store.
    public static func lookupURL(bundleID: String, country: String?) -> URL? {
        var parts = URLComponents(string: "https://itunes.apple.com/lookup")
        var items = [URLQueryItem(name: "bundleId", value: bundleID)]
        if let country, !country.isEmpty { items.append(URLQueryItem(name: "country", value: country.lowercased())) }
        parts?.queryItems = items
        return parts?.url
    }

    /// The first result of a lookup reply; nil when the app is not in that store or the reply is not one.
    public static func release(from data: Data) -> Release? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let first = (object["results"] as? [[String: Any]])?.first,
              let version = first["version"] as? String, !version.isEmpty,
              let track = first["trackId"] as? Int else { return nil }
        return Release(version: version, trackID: track)
    }

    /// Whether `store` is a later version than `installed`, part by part as numbers ("1.0.10" is after "1.0.9",
    /// "1.1" is after "1.0.3", "1.0" is "1.0.0"). Anything that does not read as numbers is never newer.
    public static func isNewer(_ store: String, than installed: String) -> Bool {
        guard let a = numbers(store), let b = numbers(installed) else { return false }
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }
    private static func numbers(_ version: String) -> [Int]? {
        let parts = version.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty else { return nil }
        var out: [Int] = []
        for part in parts {
            guard let value = Int(part), value >= 0 else { return nil }
            out.append(value)
        }
        return out
    }

    /// The update is told once for each App Store version: shown for `store` only if that version was not told yet.
    public static func shouldShow(installed: String, store: Release?, told: String?) -> Bool {
        guard let store, isNewer(store.version, than: installed) else { return false }
        return told != store.version
    }

    private static let toldKey = "zeyt.update.told"
    private static let checkedKey = "zeyt.update.checked"
    /// The App Store version already told about.
    public static func told(defaults: UserDefaults = .standard) -> String? { defaults.string(forKey: toldKey) }
    public static func markTold(_ version: String, defaults: UserDefaults = .standard) { defaults.set(version, forKey: toldKey) }

    /// Apple is asked at most once in this many seconds; the version changes a few times a month.
    public static let interval: TimeInterval = 6 * 60 * 60
    public static func isDue(now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        guard let last = defaults.object(forKey: checkedKey) as? Date else { return true }
        return now.timeIntervalSince(last) >= interval || now < last
    }
    public static func markChecked(now: Date = Date(), defaults: UserDefaults = .standard) { defaults.set(now, forKey: checkedKey) }
}
