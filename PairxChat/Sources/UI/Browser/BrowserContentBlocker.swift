import CryptoKit
import Foundation
import UIKit
import WebKit

/// Compiles and caches Zeyt Browser's native WebKit `WKContentRuleList` bytecode once per
/// rule bundle hash, attaches/detaches it per tab without recompiling on site toggles, and
/// checks `zeyt.org` in the background (at most once every 24h, anonymous/no-cookies) for
/// refreshed `protection-rules.zlib` bundles without requiring an App Store release.
@MainActor
final class BrowserContentBlocker {
    private var compiledList: WKContentRuleList?
    private var activeIdentifier: String?
    private var activeManifest: BrowserFilterManifest?
    private var isPreparing = false
    private var isCheckingRemote = false
    /// Not even the built-in list compiled: not tried again on every page of this launch.
    private var failedToPrepare = false
    /// Maps each attached `WKUserContentController` to the exact `WKContentRuleList` currently installed on it.
    private var attachedLists: [ObjectIdentifier: (controller: WeakContentController, list: WKContentRuleList)] = [:]

    private let compileGuard: BrowserFilterCompileGuard
    private static let launchedAt = Date()
    /// The list being compiled now.
    private var compiling: String?
    private var observers: [NSObjectProtocol] = []
    /// A list is there for every page (or there can be none): loads wait for it (`BrowserRuntime.whenProtected`).
    var isSettled: Bool { compiledList != nil || failedToPrepare }
    private static let quietDelaySeconds: TimeInterval = 15

    private let defaults: UserDefaults
    private let lastCheckKey = "zeyt.browser.filters.last_check"

    private let remoteSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    var onReady: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.compileGuard = BrowserFilterCompileGuard(defaults: defaults)
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self, let compiling = self.compiling { self.compileGuard.suspend(compiling) } }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self, let compiling = self.compiling { self.compileGuard.begin(compiling) } }
            },
        ]
    }

    /// Compiles a large list under the guard against launches that do not live to see the end of it.
    private func compile(_ json: String, as identifier: String, in store: WKContentRuleListStore) async -> WKContentRuleList? {
        compiling = identifier
        compileGuard.begin(identifier)
        let list = try? await store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json)
        compiling = nil
        compileGuard.end()
        return list
    }

    /// What protects until the full list is ready: one compiled for an earlier bundle, or the short one, ready in a moment.
    private func interimList(in store: WKContentRuleListStore) async -> (list: WKContentRuleList, name: String)? {
        let short = BrowserProtectionRules.rulesIdentifier
        for name in await store.availableIdentifiers() ?? [] where name.hasPrefix("zeyt.browser.protection.") && name != short {
            if let list = try? await store.contentRuleList(forIdentifier: name) { return (list, name) }
        }
        let list = try? await store.compileContentRuleList(forIdentifier: short, encodedContentRuleList: BrowserProtectionRules.compiledJSON())
        return list.map { ($0, short) }
    }

    /// Compiling takes seconds of work and memory: not while the app is starting, and not in the background, where iOS may
    /// stop it half way.
    private func waitForQuietMoment() async {
        let start = Date()
        while !Task.isCancelled {
            if Date().timeIntervalSince(start) >= Self.quietDelaySeconds, UIApplication.shared.applicationState == .active { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    /// Loads the newest valid local ruleset (cached remote update vs app bundle) and optionally
    /// schedules a throttled background update check against `https://zeyt.org/browser/filters/manifest.json`.
    func prepare(allowRemoteUpdate: Bool = false) {
        if compiledList != nil {
            // While the full list is still to come, its task asks for updates when it is done.
            if allowRemoteUpdate, !isPreparing { scheduleRemoteUpdateIfDue() }
            return
        }
        guard !isPreparing, !failedToPrepare else { return }
        guard let store = WKContentRuleListStore.default() else { return }
        isPreparing = true

        Task { @MainActor [weak self] in
            guard let self else { return }
            let local = await Self.resolveNewestLocalBundle()
            let identifier = local.identifier
            let launch = Self.launchedAt
            Task.detached(priority: .background) {
                if let directory = BrowserFilterCompileGuard.defaultListDirectory { BrowserFilterCompileGuard.removeLeftovers(in: directory, before: launch) }
            }

            if let existing = try? await store.contentRuleList(forIdentifier: identifier) {
                self.promote(list: existing, identifier: identifier, manifest: local.manifest)
                self.isPreparing = false
                if allowRemoteUpdate { self.scheduleRemoteUpdateIfDue() }
                return
            }

            // No page waits for the full list, and none goes without one: pages open meanwhile get it when it is ready.
            if let interim = await self.interimList(in: store) {
                self.promote(list: interim.list, identifier: interim.name, manifest: local.manifest)
            } else {
                self.failedToPrepare = true
                self.onReady?()
            }
            if local.compressed != nil, self.compileGuard.mayCompile(identifier) {
                await self.waitForQuietMoment()
                let json = await Task.detached(priority: .utility) { local.compressed.flatMap { Self.inflateJSON(from: $0) } }.value
                if let json, let full = await self.compile(json, as: identifier, in: store) {
                    self.promote(list: full, identifier: identifier, manifest: local.manifest)
                    await Self.removeOutdatedLists(keeping: identifier, in: store)
                }
            }
            self.isPreparing = false
            if allowRemoteUpdate {
                self.scheduleRemoteUpdateIfDue()
            }
        }
    }

    /// Attaches or detaches the active compiled WebKit rule list on a tab's `WKUserContentController`.
    func apply(to userContentController: WKUserContentController, active: Bool) {
        let key = ObjectIdentifier(userContentController)
        guard let list = compiledList else {
            if !isPreparing { prepare() }
            return
        }
        if active {
            // The key is an address in memory: a closed tab's one may be given to a new tab, which has no list yet.
            if let existing = attachedLists[key], existing.controller.value === userContentController {
                if existing.list === list { return }
                userContentController.remove(existing.list)
            }
            userContentController.add(list)
            attachedLists[key] = (WeakContentController(userContentController), list)
        } else if let existing = attachedLists.removeValue(forKey: key) {
            userContentController.remove(existing.list)
        }
    }

    func forget(_ userContentController: WKUserContentController) {
        attachedLists.removeValue(forKey: ObjectIdentifier(userContentController))
    }

    // MARK: - Background Remote Updates (zeyt.org)

    private func scheduleRemoteUpdateIfDue() {
        guard !isCheckingRemote else { return }
        if let last = defaults.object(forKey: lastCheckKey) as? Date,
           Date().timeIntervalSince(last) < BrowserFilterManifest.updateIntervalSeconds {
            return
        }
        isCheckingRemote = true
        let currentManifest = activeManifest
        let currentIdentifier = activeIdentifier
        let session = remoteSession

        Task { @MainActor [weak self] in
            defer { self?.isCheckingRemote = false }
            let answer = await Self.fetchValidatedRemoteUpdate(currentManifest: currentManifest, session: session)
            guard let self else { return }
            // Offline, or the download broke off: the next launch tries again instead of waiting a day.
            guard case .answered(let found) = answer else { return }
            self.defaults.set(Date(), forKey: self.lastCheckKey)
            guard let candidate = found, self.compileGuard.mayCompile(candidate.manifest.storeIdentifier) else { return }
            await self.waitForQuietMoment()
            guard let store = WKContentRuleListStore.default() else { return }

            // Compile and validate inside WebKit BEFORE persisting or promoting the new ruleset.
            guard let compiled = await self.compile(candidate.json, as: candidate.manifest.storeIdentifier, in: store) else { return }

            await Task.detached(priority: .utility) {
                Self.persistRemoteBundle(compressed: candidate.compressed, manifestData: candidate.manifestData)
            }.value

            self.promote(list: compiled, identifier: candidate.manifest.storeIdentifier, manifest: candidate.manifest)

            if let oldID = currentIdentifier, oldID != candidate.manifest.storeIdentifier {
                try? await store.removeContentRuleList(forIdentifier: oldID)
            }
        }
    }

    /// Promotes `list` as the active compiled ruleset and hot-swaps any already-attached live tabs.
    private func promote(list: WKContentRuleList, identifier: String, manifest: BrowserFilterManifest?) {
        compiledList = list
        activeIdentifier = identifier
        activeManifest = manifest

        var staleKeys: [ObjectIdentifier] = []
        for (key, entry) in attachedLists {
            guard let controller = entry.controller.value else {
                staleKeys.append(key)
                continue
            }
            if entry.list !== list {
                controller.remove(entry.list)
                controller.add(list)
                attachedLists[key] = (entry.controller, list)
            }
        }
        for key in staleKeys {
            attachedLists.removeValue(forKey: key)
        }
        onReady?()
    }

    // MARK: - Local & Remote Bundle Helpers

    private struct LocalBundle: Sendable {
        let identifier: String
        let compressed: Data?
        let manifest: BrowserFilterManifest?
    }

    private enum RemoteAnswer: Sendable {
        case unreachable
        /// The site answered; `nil` when there is nothing newer or the bundle does not pass the checks.
        case answered(RemoteCandidate?)
    }

    /// Lists of earlier app versions: WebKit keeps every compiled one, some ten megabytes each, until told otherwise.
    private static func removeOutdatedLists(keeping identifier: String, in store: WKContentRuleListStore) async {
        for old in await store.availableIdentifiers() ?? [] where old.hasPrefix("zeyt.browser.protection.") && old != identifier {
            try? await store.removeContentRuleList(forIdentifier: old)
        }
    }

    private struct RemoteCandidate: Sendable {
        let manifest: BrowserFilterManifest
        let manifestData: Data
        let compressed: Data
        let json: String
    }

    private nonisolated static func resolveNewestLocalBundle() async -> LocalBundle {
        let bundledDir = Bundle.main.resourceURL?.appendingPathComponent("PairxBrowser", isDirectory: true)
        let cachedDir = remoteCacheDirectory()

        return await Task.detached(priority: .utility) {
            let bundled = loadBundle(from: bundledDir)
            let cached = loadBundle(from: cachedDir)

            if let cached, let cachedManifest = cached.manifest,
               cachedManifest.isNewer(than: bundled?.manifest) {
                return cached
            }
            if let bundled {
                return bundled
            }
            if let cached {
                return cached
            }
            return LocalBundle(identifier: BrowserProtectionRules.rulesIdentifier, compressed: nil, manifest: nil)
        }.value
    }

    private nonisolated static func loadBundle(from dir: URL?) -> LocalBundle? {
        guard let dir else { return nil }
        let zlibURL = dir.appendingPathComponent("protection-rules.zlib")
        guard let compressed = try? Data(contentsOf: zlibURL), !compressed.isEmpty else { return nil }

        let manifestURL = dir.appendingPathComponent("manifest.json")
        if let manifestData = try? Data(contentsOf: manifestURL),
           let manifest = try? JSONDecoder().decode(BrowserFilterManifest.self, from: manifestData),
           manifest.isValid,
           sha256Hex(compressed) == manifest.sha256.lowercased() {
            return LocalBundle(identifier: manifest.storeIdentifier, compressed: compressed, manifest: manifest)
        }

        let digest = sha256Hex(compressed).prefix(12)
        return LocalBundle(identifier: "zeyt.browser.protection.\(digest)", compressed: compressed, manifest: nil)
    }

    private nonisolated static func fetchValidatedRemoteUpdate(
        currentManifest: BrowserFilterManifest?,
        session: URLSession
    ) async -> RemoteAnswer {
        var manifestReq = URLRequest(url: BrowserFilterManifest.defaultManifestURL)
        manifestReq.httpShouldHandleCookies = false
        manifestReq.cachePolicy = .reloadIgnoringLocalCacheData

        guard let (manifestData, manifestResp) = try? await session.data(for: manifestReq) else { return .unreachable }
        guard let http = manifestResp as? HTTPURLResponse,
              http.statusCode == 200,
              manifestData.count <= 16 * 1024,
              let manifest = try? JSONDecoder().decode(BrowserFilterManifest.self, from: manifestData),
              manifest.isValid,
              manifest.isNewer(than: currentManifest) else {
            return .answered(nil)
        }

        var rulesReq = URLRequest(url: manifest.url)
        rulesReq.httpShouldHandleCookies = false
        rulesReq.cachePolicy = .reloadIgnoringLocalCacheData

        guard let (compressed, rulesResp) = try? await session.data(for: rulesReq) else { return .unreachable }
        guard let rulesHTTP = rulesResp as? HTTPURLResponse,
              rulesHTTP.statusCode == 200,
              !compressed.isEmpty,
              compressed.count <= BrowserFilterManifest.maxCompressedBytes,
              sha256Hex(compressed) == manifest.sha256.lowercased(),
              let json = inflateJSON(from: compressed) else {
            return .answered(nil)
        }

        return .answered(RemoteCandidate(manifest: manifest, manifestData: manifestData, compressed: compressed, json: json))
    }

    private nonisolated static func persistRemoteBundle(compressed: Data, manifestData: Data) {
        guard let dir = remoteCacheDirectory() else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? compressed.write(to: dir.appendingPathComponent("protection-rules.zlib"), options: .atomic)
        try? manifestData.write(to: dir.appendingPathComponent("manifest.json"), options: .atomic)
    }

    private nonisolated static func remoteCacheDirectory() -> URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return appSupport
            .appendingPathComponent("ZeytBrowser", isDirectory: true)
            .appendingPathComponent("filters", isDirectory: true)
    }

    private nonisolated static func inflateJSON(from compressed: Data) -> String? {
        guard let raw = try? (compressed as NSData).decompressed(using: .zlib) as Data,
              let text = String(data: raw, encoding: .utf8),
              text.first == "[" else {
            return nil
        }
        return text
    }

    private nonisolated static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

private final class WeakContentController {
    weak var value: WKUserContentController?
    init(_ value: WKUserContentController) { self.value = value }
}
