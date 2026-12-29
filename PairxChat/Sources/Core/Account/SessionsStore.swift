import Foundation

/// One active Pairx login. Optional metadata is absent on sessions created by older app versions.
struct AccountSession: Identifiable, Equatable, Sendable {
    let id: String
    let current: Bool
    let method: String
    let platform: String?
    let appVersion: String?
    let osVersion: String?
    let name: String?
    let createdAt: Date
    let lastUsed: Date
    let locationCity: String?
    let locationCountryCode: String?
    let locationObservedAt: Date?
    /// `apps.dev` belongs to the developer CLI; absent on older servers and ordinary app sessions.
    var scope: String? = nil
    /// The confirmed device of end-to-end encryption on this session (hex id); «Завершить сеанс» revokes it with a
    /// revocation signed by the account key.
    var keyDevice: String? = nil

    var title: String {
        if let name, !name.isEmpty { return name }
        switch platform {
        case "ios": return "iPhone"
        case "android": return "Android"
        case "web": return Strings.Sessions.browser
        case "cli": return Strings.Cli.computer
        default: return Strings.Sessions.device
        }
    }
    /// The first versions of the apps that set their data aside when the account key is replaced, by platform. Earlier ones erase it. A platform that is not here has none yet:
    /// each is added by the very release that has it, with its own number. A number written down before that may be
    /// taken by a release without it, whose data would then be erased without a word; without one the device is only
    /// asked to be updated or signed out.
    static let keepsDataSince: [String: String] = ["ios": "1.0.7"]

    /// A confirmed device whose app would erase what it has: it is updated, or its session ended, before anything of
    /// the replacement is prepared. One that does not tell its version counts as old.
    var losesDataOnReplacement: Bool { losesDataOnReplacement(keeping: Self.keepsDataSince) }
    func losesDataOnReplacement(keeping: [String: String]) -> Bool {
        guard !current, keyDevice != nil else { return false }
        guard let since = platform.flatMap({ keeping[$0] }), let appVersion else { return true }
        func parts(_ version: String) -> [Int]? {
            let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return parts.contains(nil) ? nil : parts.compactMap { $0 }
        }
        guard let mine = parts(appVersion), let least = parts(since) else { return true }
        for index in 0..<max(mine.count, least.count) {
            let (a, b) = (index < mine.count ? mine[index] : 0, index < least.count ? least[index] : 0)
            if a != b { return a < b }
        }
        return false
    }

    var methodTitle: String {
        ["email": Strings.Sessions.methodEmail, "import": Strings.Sessions.methodImport, "device": Strings.Sessions.methodDevice][method] ?? Strings.Sessions.methodUnknown
    }
    var versionLine: String {
        if platform == "cli" { return [appVersion.map { "\(Brand.app) CLI \($0)" } ?? "\(Brand.app) CLI", Strings.Sessions.appsOnly].joined(separator: " · ") }
        return [appVersion.map { "\(Brand.app) \($0)" }, osVersion].compactMap { $0 }.joined(separator: " · ")
    }
    var locationTitle: String? {
        let country = locationCountryCode.flatMap { AppLanguage.locale.localizedString(forRegionCode: $0) }
        switch (locationCity?.isEmpty == false ? locationCity : nil, country) {
        case let (city?, country?): return "\(city), \(country)"
        case let (city?, nil): return city
        case let (nil, country?): return country
        default: return nil
        }
    }
}

struct SessionsReply: Equatable, Sendable {
    let sessions: [AccountSession]
    let revokedCount: Int?

    static func decode(_ data: Data) throws -> SessionsReply {
        let failure = ApiError(message: Strings.Apps.badResponse, status: 502)
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = object["sessions"] as? [[String: Any]] else { throw failure }
        var seen = Set<String>()
        var current = 0
        let sessions = try rows.map { row -> AccountSession in
            func optional(_ key: String) throws -> String? {
                guard let value = row[key], !(value is NSNull) else { return nil }
                guard let text = value as? String else { throw failure }
                return text
            }
            func optionalDate(_ key: String) throws -> Date? {
                guard let value = row[key], !(value is NSNull) else { return nil }
                guard let timestamp = (value as? NSNumber)?.doubleValue, timestamp.isFinite, timestamp >= 0 else { throw failure }
                return Date(timeIntervalSince1970: timestamp)
            }
            guard let id = row["id"] as? String, !id.isEmpty, id.count <= 64, seen.insert(id).inserted,
                  let isCurrent = row["current"] as? Bool,
                  let method = row["login_method"] as? String,
                  let created = (row["created_at"] as? NSNumber)?.doubleValue, created.isFinite, created >= 0,
                  let used = (row["last_used_at"] as? NSNumber)?.doubleValue, used.isFinite, used >= 0 else { throw failure }
            if isCurrent { current += 1 }
            return AccountSession(id: id, current: isCurrent, method: method, platform: try optional("platform"),
                                  appVersion: try optional("app_version"), osVersion: try optional("os_version"), name: try optional("device_name"),
                                  createdAt: Date(timeIntervalSince1970: created), lastUsed: Date(timeIntervalSince1970: used),
                                  locationCity: try optional("location_city"), locationCountryCode: try optional("location_country_code"),
                                  locationObservedAt: try optionalDate("location_observed_at"), scope: try optional("scope"),
                                  keyDevice: try optional("key_device_id"))
        }
        // The authenticated session must be present: an incomplete security list is an error, not an empty state.
        guard current == 1 else { throw failure }
        return SessionsReply(sessions: sessions.sorted {
            if $0.current != $1.current { return $0.current }
            if $0.lastUsed != $1.lastUsed { return $0.lastUsed > $1.lastUsed }
            return $0.id < $1.id
        }, revokedCount: (object["revoked_count"] as? NSNumber)?.intValue)
    }
}

/// Active sessions of one account. No data is persisted. A mutation invalidates an older list request, and only the
/// authoritative server reply changes the visible list. Main actor, like the account and AuthClient facades.
@MainActor final class SessionsStore {
    typealias Request = @MainActor (String, Data?) async throws -> Data
    enum Step: Equatable { case done, failed }
    enum Pending: Equatable { case session(String), others }

    var onChange: (() -> Void)?
    /// Face ID or the passcode before ending another session (KeysStore.confirmOwner); nil: nothing is asked.
    var confirmOwner: (@MainActor (String) async -> Bool)?
    private(set) var sessions: [AccountSession]?
    private(set) var loading = false
    private(set) var refreshing = false
    private(set) var error: String?
    private(set) var notice: String?
    private(set) var pending: Pending?
    private let preview: Bool
    private let request: Request
    private var generation = 0
    private var loadID = 0
    private var loadTask: Task<Void, Never>?
    private var active = false

    var current: AccountSession? { sessions?.first(where: \.current) }
    var others: [AccountSession] { sessions?.filter { !$0.current } ?? [] }
    var busy: Bool { pending != nil }

    init(preview: Bool, request: @escaping Request) {
        self.preview = preview; self.request = request
        if preview {
            let now = Date()
            sessions = [
                AccountSession(id: "demo-current", current: true, method: "email", platform: "ios", appVersion: "1.0.0", osVersion: "iOS 26.0", name: "iPhone", createdAt: now.addingTimeInterval(-86400 * 40), lastUsed: now, locationCity: "Amsterdam", locationCountryCode: "NL", locationObservedAt: now),
                AccountSession(id: "demo-iphone", current: false, method: "email", platform: "ios", appVersion: "1.0.7", osVersion: "iOS 26.0", name: "iPhone 15", createdAt: now.addingTimeInterval(-86400 * 30), lastUsed: now.addingTimeInterval(-900), locationCity: "Amsterdam", locationCountryCode: "NL", locationObservedAt: now, keyDevice: "0f"),
                AccountSession(id: "demo-android", current: false, method: "email", platform: "android", appVersion: "1.0.0", osVersion: "Android 16", name: "Pixel 10 Pro", createdAt: now.addingTimeInterval(-86400 * 12), lastUsed: now.addingTimeInterval(-320), locationCity: "Amsterdam", locationCountryCode: "NL", locationObservedAt: now.addingTimeInterval(-320)),
                AccountSession(id: "demo-web", current: false, method: "email", platform: "web", appVersion: nil, osVersion: nil, name: nil, createdAt: now.addingTimeInterval(-86400 * 90), lastUsed: now.addingTimeInterval(-86400 * 3), locationCity: nil, locationCountryCode: nil, locationObservedAt: nil),
            ]
        }
    }

    /// Loads on entry and on a return to the foreground; there is deliberately no background polling.
    func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        if active { load() }
    }
    func load() {
        guard !preview, pending == nil else { return }
        let context = beginLoad()
        loadTask = Task { [weak self] in await self?.fetch(context) }
    }
    /// Awaited by pull-to-refresh so the system indicator ends with the actual request.
    func reload() async {
        guard !preview, pending == nil else { return }
        await fetch(beginLoad())
    }
    private func beginLoad() -> (generation: Int, id: Int) {
        invalidateLoad()
        let context = (generation, loadID)
        loading = sessions == nil; refreshing = sessions != nil
        error = nil; notice = nil; changed()
        return context
    }
    private func fetch(_ context: (generation: Int, id: Int)) async {
        do {
            let reply = try SessionsReply.decode(try await request("/account/sessions", nil))
            guard generation == context.generation, loadID == context.id else { return }
            sessions = reply.sessions
        } catch {
            guard generation == context.generation, loadID == context.id else { return }
            self.error = Self.message(error, Strings.Sessions.loadFailed)
        }
        loading = false; refreshing = false
        changed()
    }
    func clearMessages() {
        guard error != nil || notice != nil else { return }
        error = nil; notice = nil; changed()
    }

    func endSession(_ id: String) async -> Step {
        guard others.contains(where: { $0.id == id }) else { return .failed }
        return await mutate(.session(id), ["session_id": id]) { reply in
            reply.revokedCount == 0 ? Strings.Sessions.alreadyEnded : Strings.Sessions.ended
        }
    }
    func endOtherSessions() async -> Step {
        guard !others.isEmpty else { return .failed }
        return await mutate(.others, ["others": true]) { reply in
            reply.revokedCount == 0 ? Strings.Sessions.othersAlreadyEnded : Strings.Sessions.othersEnded
        }
    }
    private func mutate(_ operation: Pending, _ body: [String: Any], success: (SessionsReply) -> String) async -> Step {
        guard pending == nil else { return .failed }
        if preview { notice = Strings.Common.demoUnchanged; changed(); return .failed }
        if let confirmOwner {
            guard await confirmOwner(Strings.Owner.sessions) else { notice = Strings.Owner.cancelled; changed(); return .failed }
            guard pending == nil else { return .failed }
        }
        pending = operation
        invalidateLoad()
        loading = false; refreshing = false
        error = nil; notice = nil; changed()
        let token = generation
        defer {
            if generation == token { pending = nil; changed() }
        }
        do {
            let data = try await request("/account/sessions/revoke", JSONSerialization.data(withJSONObject: body))
            let reply = try SessionsReply.decode(data)
            guard generation == token else { return .failed }
            sessions = reply.sessions
            notice = success(reply)
            return .done
        } catch {
            guard generation == token else { return .failed }
            let message = Self.message(error, Strings.Sessions.endFailed)
            notice = (error as? ApiError)?.status == 0 ? message + Strings.Sessions.refreshToCheck : message
            return .failed
        }
    }

    func teardown() {
        generation += 1; active = false
        invalidateLoad()
        sessions = nil; loading = false; refreshing = false; pending = nil; error = nil; notice = nil
    }
    private func invalidateLoad() {
        loadID += 1
        loadTask?.cancel(); loadTask = nil
    }
    private func changed() { onChange?() }
    private static func message(_ error: Error, _ fallback: String) -> String { (error as? ApiError)?.message ?? fallback }
}
