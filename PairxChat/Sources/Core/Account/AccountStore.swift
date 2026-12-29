import Foundation

/// The signed-in account as `GET /account` of the accounts service describes it.
struct AccountInfo: Equatable, Sendable {
    var name: String
    var email: String?
    var hasPassword: Bool
    /// Whether the server can send letters: adding an address needs one.
    var emailAvailable: Bool

    static func decode(_ data: Data) throws -> AccountInfo {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let user = object["user"] as? [String: Any], let name = user["full_name"] as? String else {
            throw ApiError(message: Strings.Apps.badResponse, status: 502)
        }
        return AccountInfo(name: name, email: object["email"] as? String, hasPassword: object["has_password"] as? Bool ?? false,
                           emailAvailable: object["email_available"] as? Bool ?? false)
    }
}

/// Name, address and password of the signed-in account. Device sessions have their own
/// SessionsStore. Tokens stay in AuthClient: the store gets a request function (`body == nil` is a GET).
@MainActor final class AccountStore {
    typealias Request = @MainActor (String, Data?) async throws -> Data
    /// `waiting`: the change was taken and happens in 7 days (`emailWait`), unless it is stopped.
    enum Step: Equatable { case done, code, waiting, failed }
    struct Pending: Equatable {
        let state, detail: String
        /// The second code, to the address the account has now (`oldDetail`): with it the change is at once.
        var oldState: String? = nil
        var oldDetail: String? = nil
        /// The new address's code, kept until the old one is typed: both go in one request.
        var newCode: String? = nil
        /// The new address's code is in; the old one is asked for now.
        var askingOld: Bool { oldState != nil && newCode != nil }
    }
    var onChange: (() -> Void)?
    /// The messenger name changed here; the shell shows it without signing in again.
    var onName: ((String) -> Void)?
    private(set) var info: AccountInfo?
    private(set) var loading = false
    private(set) var error: String?
    private(set) var busy = false
    private(set) var notice: String?
    /// A code went to `detail` (the address) to confirm it.
    private(set) var emailCode: Pending?
    /// The address change that waits, as the service answered it.
    private(set) var emailWait: PendingAction?
    private let request: Request
    private let preview: Bool
    private var generation = 0

    init(preview: Bool, request: @escaping Request) {
        self.preview = preview; self.request = request
        if preview { info = AccountInfo(name: DemoText.selfName, email: nil, hasPassword: false, emailAvailable: true) }
    }
    func load() {
        guard !preview, !loading else { return }
        loading = true; error = nil; changed()
        let token = generation
        Task { [weak self] in
            guard let self else { return }
            let result: Result<AccountInfo, Error>
            do { result = .success(try AccountInfo.decode(try await self.request("/account", nil))) } catch { result = .failure(error) }
            guard self.generation == token else { return }
            self.loading = false
            switch result {
            case .success(let value): self.accept(value)
            case .failure(let failure): self.error = Self.message(failure, Strings.Account.loadFailed)
            }
            self.changed()
        }
    }
    func teardown() { generation += 1 }
    /// The account's letters come in the app's language: the server learns it once per
    /// language and account. A failure tries again at the next start.
    func tellLanguage(account: String) {
        guard !preview else { return }
        let key = "pairx.language.told.\(account)", code = AppLanguage.code
        guard UserDefaults.standard.string(forKey: key) != code,
              let body = try? JSONSerialization.data(withJSONObject: ["language": code]) else { return }
        Task { [weak self] in
            guard let self, (try? await self.request("/account/language", body)) != nil else { return }
            UserDefaults.standard.set(code, forKey: key)
        }
    }
    func clearNotice() { guard notice != nil else { return }; notice = nil; changed() }

    func rename(_ name: String) async -> Step {
        let name = name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !name.isEmpty, name.count <= 64 else { return fail(Strings.Account.nameRule) }
        return await run("/account/name", ["name": name]) { store, data in try store.accept(AccountInfo.decode(data)); return .done }
    }
    /// Adds an address (with a new password when the account has none) or changes it (with the current password).
    /// A code goes to the new address; `confirmEmail` finishes.
    func setEmail(_ email: String, password: String) async -> Step {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard email.contains("@"), email.contains(".") else { return fail(Strings.Account.checkEmail) }
        if info?.hasPassword == false, password.count < 8 { return fail(Strings.Account.passwordRule) }
        guard !password.isEmpty else { return fail(Strings.Account.enterCurrentPassword) }
        let old = info?.email
        return await run("/account/email", ["email": email, "password": password]) { store, data in
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let oldState = (object?["old_state"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            store.emailCode = Pending(state: try Self.state(data), detail: email, oldState: oldState, oldDetail: oldState == nil ? nil : old)
            return .code
        }
    }
    /// The new address's code; when the service sent a second one to the old address, that is asked for next
    /// (`askingOld`), and this one's typed code goes with it. Then the old address's code.
    func confirmEmail(_ code: String) async -> Step {
        guard var pending = emailCode else { return .failed }
        let digits = code.filter(\.isNumber)
        guard digits.count == 6 else { return fail(Strings.Account.enterCode) }
        if pending.oldState != nil, pending.newCode == nil {
            pending.newCode = digits; emailCode = pending; notice = nil; changed()
            return .code
        }
        var body: [String: Any] = ["state": pending.state, "code": pending.newCode ?? digits]
        if let oldState = pending.oldState { body["old_state"] = oldState; body["old_code"] = digits }
        return await confirm(body)
    }
    /// «Нет доступа к старой почте»: only the new address's code; the change happens in 7 days, and the old address
    /// and every device can stop it.
    func confirmEmailWithoutOld() async -> Step {
        guard let pending = emailCode, let newCode = pending.newCode else { return .failed }
        return await confirm(["state": pending.state, "code": newCode])
    }
    /// Back from the old address's code to the new one's.
    func retypeNewCode() { guard var pending = emailCode else { return }; pending.newCode = nil; emailCode = pending; notice = nil; changed() }
    private func confirm(_ body: [String: Any]) async -> Step {
        let detail = emailCode?.detail
        return await run("/account/email/confirm", body) { store, data in
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            store.emailCode = nil
            try store.accept(AccountInfo.decode(data))
            if let wait = PendingAction.one(object?["pending"] as? [String: Any], kind: .email) {
                var shown = wait; shown.email = shown.email ?? detail; shown.mine = true
                store.emailWait = shown
                return .waiting
            }
            store.emailWait = nil
            return .done
        }
    }
    func cancelEmail() { emailCode = nil; notice = nil; changed() }
    /// Other devices are signed out; this one stays. An open SessionsStore refreshes when it becomes visible again.
    func changePassword(current: String, new: String) async -> Step {
        guard new.count >= 8, new.count <= 128 else { return fail(Strings.Account.passwordRule) }
        return await run("/account/password", ["current_password": current, "new_password": new]) { _, _ in .done }
    }
    private func accept(_ value: AccountInfo) {
        let renamed = info.map { $0.name != value.name } ?? false
        info = value
        if renamed { onName?(value.name) }
    }
    private func run(_ path: String, _ body: [String: Any], _ finish: @escaping (AccountStore, Data) throws -> Step) async -> Step {
        guard !busy else { return .failed }
        if preview { return fail(Strings.Common.demoUnchanged) }
        busy = true; notice = nil; changed()
        let token = generation
        defer { if generation == token { busy = false; changed() } }
        do {
            let data = try await request(path, try JSONSerialization.data(withJSONObject: body))
            guard generation == token else { return .failed }
            return try finish(self, data)
        } catch {
            guard generation == token else { return .failed }
            notice = Self.message(error, Strings.Moderation.actionFailed)
            return .failed
        }
    }
    private func fail(_ message: String) -> Step { notice = message; changed(); return .failed }
    private func changed() { onChange?() }
    private static func message(_ error: Error, _ fallback: String) -> String { (error as? ApiError)?.message ?? fallback }
    private static func state(_ data: Data) throws -> String {
        guard let state = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["state"] as? String, !state.isEmpty else {
            throw ApiError(message: Strings.Apps.badResponse, status: 502)
        }
        return state
    }
}
