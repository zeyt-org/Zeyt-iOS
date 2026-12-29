import Foundation

struct AuthUser: Equatable, Sendable { let id, fullName: String }
struct AuthChallenge: Equatable, Sendable { let state, kind: String }
enum AuthOutcome: Equatable, Sendable { case user(AuthUser), challenge(AuthChallenge) }
/// A new device waiting for one of the account's devices to approve its sign-in: the link it put on the relay and the secret it asks with. `account` is known after the password.
struct SignInWaiting: Equatable, Codable, Sendable {
    let id: Data
    let poll: String
    var expires: Date
    let account: String?
    let recovery: Bool
    /// The account has a passkey: «Войти с Face ID» is offered beside the recovery code. Absent in a wait kept by a
    /// build before passkeys.
    var passkey: Bool? = nil
}
/// `code`: nobody can approve the sign-in, so a letter's code follows the password (`state` is what it confirms).
enum PasswordSignIn: Equatable, Sendable { case user(AuthUser), approval(SignInWaiting), code(state: String) }
/// A sign-in by passkey that began: the link this device put on the
/// relay and the challenge its passkey signs.
struct PasskeySignInStart: Equatable, Sendable {
    let waiting: SignInWaiting
    let challenge: Data
    let rpID: String
}
/// The copy of the account key the service keeps beside a passkey, and whose account it is.
struct PasskeyOpened: Equatable, Sendable {
    let account: String
    let backup: Data
    let accountKeyVersion: UInt32
}
enum SignInAnswer: Equatable, Sendable {
    /// `until`: the seven days without another device end then. `codeRound`: how many codes the approving device has shown
    /// (nil when this sign-in takes no code); a new one after this device answered means its code did not match.
    case waiting(until: Date?, codeRound: Int? = nil)
    case denied, expired
    /// The keys sealed for this device; nil after the seven days.
    case approved(AuthUser, grant: Data?)
}
struct ApiError: LocalizedError, Equatable, Sendable {
    let message: String
    let status: Int
    /// The service's code of the refusal (`passkey_wait`): what the code compares, never the words.
    var reason: String? = nil
    var errorDescription: String? { message }
}
/// Only the refresh token is persisted; the access token lives in memory.
protocol AuthTokenStore: Sendable {
    func get() async throws -> String?
    func set(_ value: String) async throws
    func clear() async throws
}
/// Who the saved session belongs to, kept beside its refresh token: the app opens this account's chats at once, before any
/// request (AppSession.open). AuthClient alone writes it, so that it never names another account than the token's: it goes
/// before a new sign-in's token is saved and before a token is dropped.
protocol AuthUserStore: Sendable {
    func get() -> AuthUser?
    func set(_ user: AuthUser?)
}
enum AuthConfig {
    /// The mobile API root for an origin; nil unless it is HTTPS (HTTP only in development) without credentials, query or fragment.
    static func apiBase(_ value: String?, development: Bool) -> String? {
        guard let value, !value.isEmpty, let parts = URLComponents(string: value), let scheme = parts.scheme?.lowercased(), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              scheme == "https" || (development && scheme == "http"), var text = parts.string else { return nil }
        if text.hasSuffix("/") { text.removeLast() }
        // v2: sign-in and the account are served by the accounts service; the older apps keep v1 unchanged.
        return text + "/api/mobile/v2"
    }
}

/// Port of src/auth/client.ts with the same guarantees: one refresh in flight, refresh is never replayed within one call, and
/// replies that arrive after the session changed are rejected. A refresh whose reply was lost may be presented again later
/// (restore from the launch screen): the server takes that as a retry, not a stolen secret, while nothing
/// issued for it was used (the server's code `rotate`).
actor AuthClient {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    /// Keeps the app running while a refresh is on its way, so that putting the app away does not lose the reply with the
    /// new secret; returns what ends it. The app asks iOS for background time; tests and the core need nothing.
    typealias Activity = @Sendable (String) async -> @Sendable () async -> Void
    /// The launch waits for the refresh and the profile: on a bad network the screen says so sooner instead of a minute later.
    static let restoreTimeout: TimeInterval = 20
    private let base: String
    private let storage: AuthTokenStore
    private let users: AuthUserStore?
    private let transport: Transport
    private var access: String?
    private var refreshToken: String?
    private var generation = 0
    private var refreshing: Task<Void, Error>?
    private var storageTail: Task<Void, Never>?
    /// Sent with every sign-in so the account's list of devices can name this one (platform, app_version, name).
    private let device: [String: String]
    private let activity: Activity
    /// Called once when the server refuses the saved session for good (a refresh answered 401, not a network failure),
    /// whether at launch or while the app is used: the app signs out here at once, as after «Выйти» (AppSession).
    private var refused: (@Sendable () async -> Void)?
    func onRefused(_ handler: @escaping @Sendable () async -> Void) { refused = handler }
    /// Asks the person for what the service wants before a protected action (OwnerProof.swift); nil: its refusal is the error.
    private var owner: OwnerProver?
    func provesOwner(by owner: OwnerProver) { self.owner = owner }
    private var proving: Task<Void, Error>?
    /// How many proofs the service took.
    private var proofs = 0

    init(base: String, storage: AuthTokenStore, users: AuthUserStore? = nil, device: [String: String] = [:], transport: @escaping Transport = AuthClient.network,
         activity: @escaping Activity = { _ in {} }) {
        self.base = base; self.storage = storage; self.users = users; self.device = device; self.transport = transport; self.activity = activity
    }
    static let network: Transport = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// Storage writes run one after another, in the order they were asked for.
    private func write(_ operation: @escaping () async throws -> Void) async throws {
        let previous = storageTail
        let task = Task { await previous?.value; try await operation() }
        storageTail = Task { _ = try? await task.value }
        try await task.value
    }
    private func request(_ path: String, body: Data? = nil, token: String? = nil, timeout: TimeInterval = 65, method: String? = nil) async throws -> Data {
        guard let url = URL(string: base + path) else { throw ApiError(message: Strings.Error.badAddress, status: 0) }
        // Before anything leaves the device: the service never gets a recovery code.
        try RecoveryCodeGuard.check(body)
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method ?? (body == nil ? "GET" : "POST"); request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        AppLanguage.tell(&request)
        // The build under a session changes many times: the service learns its version from here (RequiredUpdate.swift).
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String, !version.isEmpty {
            request.setValue(version, forHTTPHeaderField: RequiredUpdate.header)
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let data: Data, status: Int
        do { (data, status) = try await transport(request) }
        catch { throw ApiError(message: Strings.Error.noResponse, status: 0) }
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else { throw ApiError(message: Strings.Error.serverUnavailable, status: status) }
        guard let object = parsed as? [String: Any] else { throw ApiError(message: Strings.Error.badResponse, status: 502) }
        guard (200..<300).contains(status) else { throw ApiError(message: object["message"] as? String ?? Strings.Error.requestFailed, status: status, reason: object["reason"] as? String) }
        return data
    }
    private static func object(_ data: Data) -> [String: Any] { (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:] }
    private static func encode(_ value: [String: String]) -> Data { (try? JSONSerialization.data(withJSONObject: value)) ?? Data() }
    /// A sign-in request: its fields and the description of this device.
    private func signInBody(_ fields: [String: String]) -> Data {
        var value: [String: Any] = fields
        if !device.isEmpty { value["device"] = device }
        return (try? JSONSerialization.data(withJSONObject: value)) ?? Data()
    }
    private static func bundle(_ value: [String: Any]) throws -> (access: String, refresh: String) {
        guard let access = value["access_token"] as? String, let refresh = value["refresh_token"] as? String else {
            throw ApiError(message: Strings.Error.incompleteSession, status: 502)
        }
        return (access, refresh)
    }
    /// `signingIn`: the tokens are of a sign-in, maybe another account's, and not of the session's own refresh.
    private func accept(_ tokens: (access: String, refresh: String), _ generation: Int, signingIn: Bool) async throws {
        try await write { [self] in
            guard generation == self.generation else { return }
            if signingIn { users?.set(nil) }
            try await storage.set(tokens.refresh)
            guard generation == self.generation else { return }
            access = tokens.access; refreshToken = tokens.refresh
        }
        guard generation == self.generation else { throw ApiError(message: Strings.Error.signInCancelled, status: 409) }
    }

    func login(_ login: String, password: String) async throws -> AuthOutcome {
        generation += 1
        let generation = generation
        return try await complete(try await request("/auth/login", body: signInBody(["login": login, "password": password])), generation)
    }
    func confirm(state: String, code: String) async throws -> AuthOutcome {
        let generation = generation
        return try await complete(try await request("/auth/2fa", body: signInBody(["state": state, "code": code])), generation)
    }
    /// Pairx's own account. Sign-up and password reset start with a letter: the reply is the state the code confirms.
    /// The documents beside the sign-up checkbox open on zeyt.org, always the current edition: the server records the one
    /// it holds as current at that moment.
    static let currentLegalEdition = "current"
    /// `accepted` is the edition of the terms and the privacy policy shown beside the checkbox.
    func startRegistration(name: String, email: String, password: String, accepted: String? = nil) async throws -> String {
        var body = ["name": name, "email": email, "password": password]
        if let accepted { body["accepted"] = accepted }
        return try Self.state(try await request("/auth/register", body: Self.encode(body)))
    }
    func confirmRegistration(state: String, code: String) async throws -> AuthUser {
        try await signIn("/auth/register/confirm", ["state": state, "code": code])
    }
    func login(email: String, password: String) async throws -> AuthUser {
        try await signIn("/auth/password", ["email": email, "password": password])
    }
    func startReset(email: String) async throws -> String {
        try Self.state(try await request("/auth/reset", body: Self.encode(["email": email])))
    }
    func confirmReset(state: String, code: String, password: String) async throws -> AuthUser {
        try await signIn("/auth/reset/confirm", ["state": state, "code": code, "password": password])
    }
    private func signIn(_ path: String, _ body: [String: String]) async throws -> AuthUser {
        generation += 1
        let generation = generation
        guard case .user(let user) = try await complete(try await request(path, body: signInBody(body)), generation) else {
            throw ApiError(message: Strings.Error.signInRestart, status: 502)
        }
        return user
    }
    private static func state(_ data: Data) throws -> String {
        guard let state = object(data)["state"] as? String, !state.isEmpty else { throw ApiError(message: Strings.Error.badResponse, status: 502) }
        return state
    }
    private func complete(_ data: Data, _ generation: Int) async throws -> AuthOutcome {
        guard generation == self.generation else { throw ApiError(message: Strings.Error.signInCancelled, status: 409) }
        let value = Self.object(data)
        if value["needs_2fa"] as? Bool == true, let state = value["state"] as? String {
            let kind = (value["challenge_kind"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "otp"
            return .challenge(AuthChallenge(state: state, kind: kind))
        }
        guard value["success"] as? Bool == true else { throw ApiError(message: Strings.Error.signInCheck, status: 401) }
        try await accept(try Self.bundle(value), generation, signingIn: true)
        return .user(try await me())
    }
    // MARK: Signing in with approval

    /// The QR on the sign-in screen: this device's key request goes to the relay before it has a session.
    func startSignInQR(id: Data, request linkRequest: Data) async throws -> SignInWaiting {
        var body: [String: Any] = ["id": KeysAPI.hex(id), "request": linkRequest.base64EncodedString()]
        if !device.isEmpty { body["device"] = device }
        let value = Self.object(try await request("/auth/approval", body: try JSONSerialization.data(withJSONObject: body)))
        guard let poll = value["poll"] as? String, !poll.isEmpty else { throw ApiError(message: Strings.Error.badResponse, status: 502) }
        let life = (value["expires_in"] as? NSNumber)?.doubleValue ?? 120
        return SignInWaiting(id: id, poll: poll, expires: Date().addingTimeInterval(life), account: nil, recovery: false)
    }
    /// The password from a build that signs in with approval: a session at once when nobody can approve, otherwise what
    /// the new device waits with until one of the account's devices scans its QR.
    /// `confirm`: this build types a letter's code when nobody can approve («Только пароль — ещё и код из письма»).
    func login(email: String, password: String, link: (id: Data, request: Data), confirm: Bool = false) async throws -> PasswordSignIn {
        generation += 1
        let generation = generation
        // `code`: this build types the approving device's 6 digits instead of showing a QR.
        var body: [String: Any] = ["email": email, "password": password,
                                   "link": ["id": KeysAPI.hex(link.id), "request": link.request.base64EncodedString(), "code": true] as [String: Any]]
        if confirm { body["confirm"] = true }
        if !device.isEmpty { body["device"] = device }
        let data = try await request("/auth/password", body: try JSONSerialization.data(withJSONObject: body))
        guard generation == self.generation else { throw ApiError(message: Strings.Error.signInCancelled, status: 409) }
        if let approval = Self.object(data)["approval"] as? [String: Any] {
            guard let poll = approval["poll"] as? String, !poll.isEmpty, let account = approval["account"] as? String else {
                throw ApiError(message: Strings.Error.badResponse, status: 502)
            }
            let life = (approval["expires_in"] as? NSNumber)?.doubleValue ?? 600
            return .approval(SignInWaiting(id: link.id, poll: poll, expires: Date().addingTimeInterval(life), account: account,
                                           recovery: approval["recovery"] as? Bool ?? false, passkey: approval["passkey"] as? Bool ?? false))
        }
        if let code = Self.object(data)["code"] as? [String: Any] {
            guard let state = code["state"] as? String, !state.isEmpty else { throw ApiError(message: Strings.Error.badResponse, status: 502) }
            return .code(state: state)
        }
        guard case .user(let user) = try await complete(data, generation) else { throw ApiError(message: Strings.Error.signInRestart, status: 502) }
        return .user(user)
    }
    /// The code from the letter that followed the password: the session.
    func confirmPassword(state: String, code: String) async throws -> AuthUser {
        try await signIn("/auth/password/code", ["state": state, "code": code])
    }

    // MARK: Signing in with a passkey

    /// Whether the service signs in with passkeys (`GET auth/passkey`, no session): asked before «Войти с Face ID» is
    /// shown. Anything but a plain yes — a failure, a service without the route — is a no.
    func passkeySignInAvailable() async -> Bool {
        guard let data = try? await request("/auth/passkey", timeout: 20) else { return false }
        return Self.object(data)["available"] as? Bool == true
    }
    /// «Войти с Face ID»: this device's key request goes to the relay as the sign-in QR's does, and the answer is the
    /// challenge a passkey of the domain signs.
    func startPasskeySignIn(id: Data, request linkRequest: Data) async throws -> PasskeySignInStart {
        var body: [String: Any] = ["id": KeysAPI.hex(id), "request": linkRequest.base64EncodedString()]
        if !device.isEmpty { body["device"] = device }
        let value = Self.object(try await request("/auth/passkey", body: try JSONSerialization.data(withJSONObject: body)))
        guard let poll = value["poll"] as? String, !poll.isEmpty, let challenge = (value["challenge"] as? String).flatMap({ Data(base64Encoded: $0) }),
              !challenge.isEmpty, let rpID = value["rp_id"] as? String, !rpID.isEmpty else { throw ApiError(message: Strings.Error.badResponse, status: 502) }
        let life = (value["expires_in"] as? NSNumber)?.doubleValue ?? 600
        return PasskeySignInStart(waiting: SignInWaiting(id: id, poll: poll, expires: Date().addingTimeInterval(life), account: nil, recovery: false),
                                  challenge: challenge, rpID: rpID)
    }
    /// The passkey's answer: the service finds the account by it and hands out the copy its secret opens. Asked again
    /// after a lost reply, it answers the same.
    func openPasskey(_ waiting: SignInWaiting, credentialID: Data, clientData: Data, authenticatorData: Data, signature: Data) async throws -> PasskeyOpened {
        let body = ["id": KeysAPI.hex(waiting.id), "poll": waiting.poll, "credential_id": credentialID.base64EncodedString(),
                    "client_data": clientData.base64EncodedString(), "authenticator_data": authenticatorData.base64EncodedString(),
                    "signature": signature.base64EncodedString()]
        let value = Self.object(try await request("/auth/passkey/open", body: Self.encode(body)))
        guard let account = value["account"] as? String, !account.isEmpty, let backup = (value["backup"] as? String).flatMap({ Data(base64Encoded: $0) }),
              !backup.isEmpty, let version = (value["account_key_version"] as? NSNumber).flatMap({ UInt32(exactly: $0.int64Value) }) else {
            throw ApiError(message: Strings.Error.badResponse, status: 502)
        }
        return PasskeyOpened(account: account, backup: backup, accountKeyVersion: version)
    }

    /// What became of the sign-in. Approved: the session is this client's from now on, and the sealed keys come with it.
    func pollSignIn(_ waiting: SignInWaiting) async throws -> SignInAnswer {
        let data = try await request("/auth/approval/poll", body: Self.encode(["id": KeysAPI.hex(waiting.id), "poll": waiting.poll]), timeout: 20)
        let value = Self.object(data)
        switch value["status"] as? String {
        case "waiting":
            return .waiting(until: (value["wait_ends_at"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) },
                            codeRound: (value["code_round"] as? NSNumber)?.intValue)
        case "denied": return .denied
        case "approved":
            generation += 1
            let user = try await approved(value, generation)
            return .approved(user, grant: (value["grant"] as? String).flatMap { Data(base64Encoded: $0) })
        default: return .expired
        }
    }
    private func approved(_ value: [String: Any], _ generation: Int) async throws -> AuthUser {
        guard let user = value["user"] as? [String: Any], let id = user["id"] as? String, let name = user["full_name"] as? String else {
            throw ApiError(message: Strings.Error.badProfile, status: 502)
        }
        try await accept(try Self.bundle(value), generation, signingIn: true)
        let known = AuthUser(id: id, fullName: name)
        users?.set(known)
        return known
    }
    /// The copy of the account key under the recovery code, for a sign-in with no other device.
    func signInBackup(_ waiting: SignInWaiting) async throws -> Data {
        let value = Self.object(try await request("/auth/approval/backup", body: Self.encode(["id": KeysAPI.hex(waiting.id), "poll": waiting.poll])))
        guard let backup = (value["backup"] as? String).flatMap({ Data(base64Encoded: $0) }) else { throw ApiError(message: Strings.Error.badResponse, status: 502) }
        return backup
    }
    /// The certificate the recovery code's key signed for this device: the session and the device at once.
    func recoverSignIn(_ waiting: SignInWaiting, cert: Data) async throws -> AuthUser {
        generation += 1
        let generation = generation
        let body = ["id": KeysAPI.hex(waiting.id), "poll": waiting.poll, "cert": cert.base64EncodedString()]
        return try await approved(Self.object(try await request("/auth/approval/recover", body: Self.encode(body))), generation)
    }
    /// The approving device's SPAKE2 message for the code it shows now, and its round; nil message while none is shown.
    func signInCode(_ waiting: SignInWaiting) async throws -> (round: Int, message: Data?) {
        let value = Self.object(try await request("/auth/approval/code", body: Self.encode(["id": KeysAPI.hex(waiting.id), "poll": waiting.poll])))
        guard let round = (value["round"] as? NSNumber)?.intValue else { throw ApiError(message: Strings.Error.badResponse, status: 502) }
        return (round, (value["message"] as? String).flatMap { Data(base64Encoded: $0) })
    }
    /// This device's SPAKE2 message and its QR sealed with the key the typed code gave, once for the round.
    func answerSignInCode(_ waiting: SignInWaiting, round: Int, message: Data, sealed: Data) async throws {
        let body: [String: Any] = ["id": KeysAPI.hex(waiting.id), "poll": waiting.poll, "round": round,
                                   "message": message.base64EncodedString(), "sealed": sealed.base64EncodedString()]
        _ = try await request("/auth/approval/code/answer", body: try JSONSerialization.data(withJSONObject: body))
    }
    /// A code to the account's address, which begins the seven days.
    func startSignInWait(_ waiting: SignInWaiting) async throws -> String {
        try Self.state(try await request("/auth/approval/wait", body: Self.encode(["id": KeysAPI.hex(waiting.id), "poll": waiting.poll])))
    }
    /// When the seven days end.
    func confirmSignInWait(_ waiting: SignInWaiting, state: String, code: String) async throws -> Date {
        let body = ["id": KeysAPI.hex(waiting.id), "poll": waiting.poll, "state": state, "code": code]
        let value = Self.object(try await request("/auth/approval/wait/confirm", body: Self.encode(body)))
        guard let ends = value["wait_ends_at"] as? NSNumber else { throw ApiError(message: Strings.Error.badResponse, status: 502) }
        return Date(timeIntervalSince1970: ends.doubleValue)
    }

    /// The account of the saved session, known without a request; nil when nobody is signed in or it was never kept (the
    /// first launch of a build that keeps it), then `restore` asks the server.
    nonisolated var kept: AuthUser? { users?.get() }
    /// nil when there is no saved session or the server revoked it; a network failure is thrown and keeps the token for an explicit retry.
    func restore() async throws -> AuthUser? {
        do {
            guard try await readSession() else { return nil }
            try await refresh()
            return try await me(timeout: Self.restoreTimeout)
        } catch let error as ApiError where error.status == 401 { return nil }
    }
    /// The saved refresh token, read once: a secret already in memory is never put back by an older one from the storage,
    /// which the server would take for a stolen one. False: no session is saved.
    private func readSession() async throws -> Bool {
        if refreshToken != nil { return true }
        let generation = generation
        let saved = try await storage.get()
        guard generation == self.generation else { return false }
        if refreshToken == nil { refreshToken = saved }
        return refreshToken != nil
    }
    /// The first request of a session opened from what was kept: the tokens first, one refresh for everyone who asks. A
    /// request sent without a token would only be refused and sent again.
    private func openSession() async throws {
        guard access == nil else { return }
        guard refreshToken == nil else { return try await refresh() }
        guard users?.get() != nil else { return }
        guard try await readSession() else {
            // An account is kept and its secret is gone: the session is over, as after a refusal.
            users?.set(nil)
            await refused?()
            throw ApiError(message: Strings.Error.signInRequired, status: 401)
        }
        if access == nil { try await refresh() }
    }
    private func refresh() async throws {
        if let refreshing { return try await refreshing.value }
        let generation = generation, token = refreshToken
        let task = Task { [self] in
            defer { refreshing = nil }
            guard let token else { throw ApiError(message: Strings.Error.signInRequired, status: 401) }
            // Until the new secret is in the keychain: a reply lost to a suspended app costs a retry later.
            let end = await activity("refresh")
            do {
                defer { Task { await end() } }
                let data = try await request("/auth/refresh", body: Self.encode(["refresh_token": token]), timeout: Self.restoreTimeout)
                try await accept(try Self.bundle(Self.object(data)), generation, signingIn: false)
            } catch {
                if let failure = error as? ApiError, failure.status == 401, generation == self.generation {
                    access = nil; refreshToken = nil
                    users?.set(nil)
                    try await write { [self] in try await storage.clear() }
                    // Not repeated: the secret is gone, the session is over.
                    await refused?()
                }
                // Not retried here: the caller decides when to present the secret again (AppSession retries the launch).
                throw error
            }
        }
        refreshing = task
        try await task.value
    }
    func get(_ path: String, timeout: TimeInterval = 65) async throws -> Data { try await authenticated(path, nil, timeout: timeout) }
    /// `body` is an encoded JSON object.
    func post(_ path: String, body: Data) async throws -> Data { try await authenticated(path, body) }
    /// Another method than GET and POST (`PUT`, `DELETE`), as the key directory's backup route takes.
    func send(_ method: String, _ path: String, body: Data?) async throws -> Data { try await authenticated(path, body, method: method) }
    private func authenticated(_ path: String, _ body: Data?, timeout: TimeInterval = 65, method: String? = nil) async throws -> Data {
        let generation = generation, before = proofs
        do { return try await authorized(path, body, timeout: timeout, method: method) }
        catch let refusal as ApiError where refusal.reason == OwnerProof.needed {
            guard let owner, !OwnerProof.quiet, generation == self.generation else { throw refusal }
            // Another request may have proven it while this one was on its way: once is enough.
            if proofs == before { try await prove(owner, refusal) }
            guard generation == self.generation else { throw ApiError(message: Strings.Error.sessionChanged, status: 409) }
            return try await authorized(path, body, timeout: timeout, method: method)
        }
    }
    /// Before the account's deletion, whose first step cannot be taken back (it leaves its protected groups): the proof the
    /// service will want is asked for now, so that a «no» changes nothing. True: the
    /// person was asked just now, and proved it.
    @discardableResult func proveOwnerAhead() async throws -> Bool {
        let asked: [String: Any]
        do { asked = Self.object(try await authorized("/account/owner/start", Self.encode(["action": "delete"]))) }
        // A service of before the proof asks for none.
        catch let error as ApiError where error.status == 404 { return false }
        guard asked["needed"] as? Bool == true else { return false }
        let refusal = ApiError(message: Strings.Owner.failed, status: 409, reason: OwnerProof.needed)
        guard let owner else { throw refusal }
        try await prove(owner, refusal)
        return true
    }
    /// One question for every request that waits for it.
    private func prove(_ owner: OwnerProver, _ refusal: ApiError) async throws {
        if let proving { return try await proving.value }
        let task = Task { [self] in
            defer { proving = nil }
            try await askOwner(owner, refusal)
            proofs += 1
        }
        proving = task
        try await task.value
    }
    /// Every failure keeps the refusal's status: the action was surely not carried out.
    private func askOwner(_ owner: OwnerProver, _ refusal: ApiError) async throws {
        let generation = generation
        func refused(_ message: String) -> ApiError { ApiError(message: message, status: refusal.status, reason: refusal.reason) }
        func stillHere() throws { guard generation == self.generation else { throw ApiError(message: Strings.Error.sessionChanged, status: 409) } }
        let asked = Self.object(try await authorized("/account/owner/start", Data("{}".utf8)))
        switch asked["proof"] as? String {
        // What it was asked for is over by now.
        case nil where asked["needed"] as? Bool == false: return
        case "biometry":
            guard let challenge = asked["challenge"] as? String, !challenge.isEmpty, let holder = OwnerProof.holder(of: access) else {
                throw refused(Strings.Error.badResponse)
            }
            switch await owner.sign(OwnerProof.message(account: holder.account, session: holder.session, challenge: challenge), account: holder.account) {
            case .signed(let signature):
                try stillHere()
                _ = try await authorized("/account/owner/prove", Self.encode(["challenge": challenge, "signature": signature.base64EncodedString()]))
            case .cancelled: throw refused(Strings.Owner.cancelled)
            case .failed: throw refused(Strings.Owner.failed)
            }
        case "password":
            var told: String?
            while true {
                guard let password = await owner.password(refusal: told) else { throw refused(Strings.Owner.cancelled) }
                try stillHere()
                do {
                    _ = try await authorized("/account/owner/prove", Self.encode(["password": password]))
                    return
                } catch let error as ApiError where (400..<500).contains(error.status) && generation == self.generation && refreshToken != nil {
                    told = error.message
                }
            }
        case "none": throw refused(asked["message"] as? String ?? refusal.message)
        default: throw refusal
        }
    }
    private func authorized(_ path: String, _ body: Data?, timeout: TimeInterval = 65, method: String? = nil) async throws -> Data {
        let generation = generation
        try await openSession()
        guard generation == self.generation else { throw ApiError(message: Strings.Error.sessionChanged, status: 409) }
        let data: Data, used = access
        do { data = try await request(path, body: body, token: used, timeout: timeout, method: method) }
        catch let error as ApiError where error.status == 401 {
            if Task.isCancelled || generation != self.generation { throw error }
            // Another request may have renewed the tokens while this one was on its way: once is enough.
            if access == nil || used == access { try await refresh() }
            data = try await request(path, body: body, token: access, timeout: timeout, method: method)
        }
        guard generation == self.generation else { throw ApiError(message: Strings.Error.sessionChanged, status: 409) }
        return data
    }
    func me(timeout: TimeInterval = 65) async throws -> AuthUser {
        let generation = generation
        let user = Self.object(try await get("/me", timeout: timeout))["user"] as? [String: Any]
        guard let id = user?["id"] as? String, let name = user?["full_name"] as? String else { throw ApiError(message: Strings.Error.badProfile, status: 502) }
        let known = AuthUser(id: id, fullName: name)
        if generation == self.generation { users?.set(known) }
        return known
    }
    /// The account's name changed here: the next launch opens with it.
    func renamed(_ user: AuthUser) { if users?.get()?.id == user.id { users?.set(user) } }
    /// Drops the local session without telling the server (account deletion already revoked it).
    func forget() async throws {
        generation += 1; access = nil; refreshToken = nil
        users?.set(nil)
        try await write { [self] in try await storage.clear() }
    }
    /// Revokes on the server first; a network failure leaves the session in place so logout can be retried.
    func logout() async throws {
        // Wait for a rotation in flight: a newly issued token must not be left behind.
        _ = try? await refreshing?.value
        // Opened from what was kept, and no request made yet: the secret to revoke is still only in the storage.
        _ = try await readSession()
        if let refreshToken { _ = try await request("/auth/logout", body: Self.encode(["refresh_token": refreshToken])) }
        generation += 1; access = nil; refreshToken = nil
        users?.set(nil)
        try await write { [self] in try await storage.clear() }
    }
}
