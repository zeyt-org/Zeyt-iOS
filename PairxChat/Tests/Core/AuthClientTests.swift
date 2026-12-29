import XCTest
@testable import PairxChatCore

/// Ports of tests/auth.test.ts, one to one.
final class AuthClientTests: XCTestCase {
    private actor Store: AuthTokenStore {
        var token: String?
        init(_ token: String? = nil) { self.token = token }
        func get() -> String? { token }
        func set(_ value: String) { token = value }
        func clear() { token = nil }
    }
    private actor Counter { var value = 0; var flag = false; func add() { value += 1 }; func set(_ next: Bool) { flag = next } }
    private actor Gate {
        private var waiting: CheckedContinuation<(Data, Int), Never>?
        var armed: Bool { waiting != nil }
        func wait() async -> (Data, Int) { await withCheckedContinuation { waiting = $0 } }
        func deliver(_ value: (Data, Int)) { waiting?.resume(returning: value); waiting = nil }
    }
    private struct Offline: Error {}
    private let user = AuthUser(id: "account-1", fullName: "Студент")
    private static func response(_ value: [String: Any], _ status: Int = 200) -> (Data, Int) { (try! JSONSerialization.data(withJSONObject: value), status) }
    private static let profile: [String: Any] = ["success": true, "user": ["id": "account-1", "full_name": "Студент"]]
    private static let session: [String: Any] = ["success": true, "access_token": "access", "refresh_token": "refresh", "user": ["id": "account-1", "full_name": "Студент"]]
    private static func path(_ request: URLRequest) -> String { request.url?.path ?? "" }
    private func client(_ store: Store, _ transport: @escaping AuthClient.Transport) -> AuthClient { AuthClient(base: "https://example.invalid", storage: store, transport: transport) }
    private func failure(_ work: () async throws -> Void) async -> ApiError? {
        do { try await work(); return nil } catch { return error as? ApiError ?? ApiError(message: "\(error)", status: -1) }
    }

    func testLoginStoresOnlyRefreshTokenAndProfileIsAuthenticated() async throws {
        let saved = Store()
        let client = client(saved) { request in
            if Self.path(request).hasSuffix("/auth/login") { return Self.response(Self.session) }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access")
            return Self.response(Self.profile)
        }
        let outcome = try await client.login("name", password: "password")
        XCTAssertEqual(outcome, .user(user))
        let token = await saved.token
        XCTAssertEqual(token, "refresh")
    }
    func testChallengeDoesNotCreateALocalSession() async throws {
        let saved = Store()
        let client = client(saved) { request in
            if Self.path(request).hasSuffix("/auth/login") { return Self.response(["success": false, "needs_2fa": true, "state": "challenge", "challenge_kind": "email_code"]) }
            if Self.path(request).hasSuffix("/auth/2fa") { return Self.response(Self.session) }
            return Self.response(Self.profile)
        }
        let first = try await client.login("name", password: "password")
        XCTAssertEqual(first, .challenge(AuthChallenge(state: "challenge", kind: "email_code")))
        let token = await saved.token
        XCTAssertNil(token)
        let second = try await client.confirm(state: "challenge", code: "123456")
        XCTAssertEqual(second, .user(user))
    }
    /// The refresh runs inside the app's background time (so a suspended app still saves the new secret) and with the
    /// launch's shorter timeout; the background time ends after the secret is stored.
    func testRefreshRunsInsideBackgroundActivityWithTheLaunchTimeout() async throws {
        let saved = Store("refresh"), began = Counter(), ended = Counter()
        let client = AuthClient(base: "https://example.invalid", storage: saved, transport: { request in
            if Self.path(request).hasSuffix("/auth/refresh") {
                XCTAssertEqual(request.timeoutInterval, AuthClient.restoreTimeout)
                return Self.response(["access_token": "new", "refresh_token": "rotated"])
            }
            XCTAssertEqual(request.timeoutInterval, AuthClient.restoreTimeout)
            return Self.response(Self.profile)
        }, activity: { name in
            XCTAssertEqual(name, "refresh")
            await began.add()
            return { await ended.add() }
        })
        let restored = try await client.restore()
        XCTAssertEqual(restored, user)
        let token = await saved.token
        XCTAssertEqual(token, "rotated")
        let started = await began.value
        XCTAssertEqual(started, 1)
        // Ending is handed to a task of its own: give it a moment.
        for _ in 0..<50 where await ended.value == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        let finished = await ended.value
        XCTAssertEqual(finished, 1)
    }
    func testRestoringARevokedSessionRemovesThePersistedToken() async throws {
        let saved = Store("revoked")
        let client = client(saved) { _ in Self.response(["message": "Expired"], 401) }
        let restored = try await client.restore()
        XCTAssertNil(restored)
        let token = await saved.token
        XCTAssertNil(token)
    }
    func testARefusedRefreshWhileUsedSignsOutOnceAndIsNotRepeated() async throws {
        let saved = Store(), refused = Counter(), refreshes = Counter()
        let client = client(saved) { request in
            let path = Self.path(request)
            if path.hasSuffix("/auth/login") { return Self.response(Self.session) }
            if path.hasSuffix("/auth/refresh") { await refreshes.add(); return Self.response(["message": "Revoked"], 401) }
            // Signed in, then the server ends the session (another device removed this one).
            return await refreshes.flag ? Self.response([:], 401) : Self.response(Self.profile)
        }
        await client.onRefused { await refused.add() }
        _ = try await client.login("name", password: "password")
        await refreshes.set(true)
        let error = await failure { _ = try await client.me() }
        XCTAssertEqual(error?.status, 401)
        let count = await refused.value, asked = await refreshes.value, token = await saved.token
        XCTAssertEqual(count, 1)
        XCTAssertEqual(asked, 1)
        XCTAssertNil(token)
    }
    func testANetworkFailureOfARefreshIsNoRefusal() async throws {
        let saved = Store("refresh"), refused = Counter()
        let client = client(saved) { _ in throw Offline() }
        await client.onRefused { await refused.add() }
        _ = await failure { _ = try await client.restore() }
        let count = await refused.value, token = await saved.token
        XCTAssertEqual(count, 0)
        XCTAssertEqual(token, "refresh")
    }
    // MARK: Opening from what is kept

    private final class Users: AuthUserStore, @unchecked Sendable {
        private let lock = NSLock()
        private var user: AuthUser?
        init(_ user: AuthUser? = nil) { self.user = user }
        func get() -> AuthUser? { lock.withLock { user } }
        func set(_ user: AuthUser?) { lock.withLock { self.user = user } }
    }
    private func kept(_ store: Store, _ users: Users, _ transport: @escaping AuthClient.Transport) -> AuthClient {
        AuthClient(base: "https://example.invalid", storage: store, users: users, transport: transport)
    }
    /// The app opens without a request; everything it then asks for at once waits for one refresh, and nothing is sent
    /// without a token first.
    func testAKeptAccountOpensWithoutARequestAndItsFirstRequestsShareOneRefresh() async throws {
        let saved = Store("old"), users = Users(user), refreshes = Counter(), bare = Counter()
        let client = kept(saved, users) { request in
            if Self.path(request).hasSuffix("/auth/refresh") {
                await refreshes.add()
                try await Task.sleep(nanoseconds: 20_000_000)
                return Self.response(["access_token": "new", "refresh_token": "rotated"])
            }
            if request.value(forHTTPHeaderField: "Authorization") != "Bearer new" { await bare.add(); return Self.response([:], 401) }
            return Self.response(Self.profile)
        }
        XCTAssertEqual(client.kept, user)
        let before = await refreshes.value
        XCTAssertEqual(before, 0)
        async let me = client.me()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<12 { group.addTask { _ = try await client.post("/chat/session", body: Data("{}".utf8)) } }
            try await group.waitForAll()
        }
        let answered = try await me
        XCTAssertEqual(answered, user)
        let count = await refreshes.value, unsigned = await bare.value, token = await saved.token
        XCTAssertEqual(count, 1); XCTAssertEqual(unsigned, 0); XCTAssertEqual(token, "rotated")
    }
    func testARefusedKeptAccountIsForgottenWithItsToken() async throws {
        let saved = Store("revoked"), users = Users(user), refused = Counter()
        let client = kept(saved, users) { _ in Self.response(["message": "Revoked"], 401) }
        await client.onRefused { await refused.add() }
        let error = await failure { _ = try await client.me() }
        XCTAssertEqual(error?.status, 401)
        let count = await refused.value, token = await saved.token
        XCTAssertEqual(count, 1); XCTAssertNil(token); XCTAssertNil(users.get())
    }
    func testAKeptAccountStaysWithoutANetworkAndWithoutItsTokenItEnds() async throws {
        let saved = Store("refresh"), users = Users(user)
        let offline = kept(saved, users) { _ in throw Offline() }
        let error = await failure { _ = try await offline.me() }
        XCTAssertEqual(error?.status, 0)
        XCTAssertEqual(users.get(), user)
        // The secret is gone and the account is still kept: over, not half signed in.
        let refused = Counter()
        let bare = kept(Store(), users) { _ in XCTFail("nothing to ask with"); return Self.response([:]) }
        await bare.onRefused { await refused.add() }
        let ended = await failure { _ = try await bare.me() }
        XCTAssertEqual(ended?.status, 401)
        let count = await refused.value
        XCTAssertEqual(count, 1); XCTAssertNil(users.get())
    }
    /// Another account signs in: from its token's saving on, the earlier account is not the one kept, even if the app ends
    /// before the new one's profile comes.
    func testASignInNeverLeavesTheEarlierAccountBesideTheNewToken() async throws {
        let saved = Store("earlier"), users = Users(AuthUser(id: "account-0", fullName: "Прежний"))
        let client = kept(saved, users) { request in
            if Self.path(request).hasSuffix("/auth/password") { return Self.response(Self.session) }
            throw Offline()
        }
        let error = await failure { _ = try await client.login(email: "a@example.invalid", password: "p") }
        XCTAssertEqual(error?.status, 0)
        let token = await saved.token
        XCTAssertEqual(token, "refresh"); XCTAssertNil(users.get())
    }
    func testSigningInKeepsTheAccountAndLogoutRevokesASessionNeverUsedYet() async throws {
        let saved = Store(), users = Users()
        let first = kept(saved, users) { request in Self.path(request).hasSuffix("/auth/password") ? Self.response(Self.session) : Self.response(Self.profile) }
        _ = try await first.login(email: "a@example.invalid", password: "p")
        XCTAssertEqual(users.get(), user)
        await first.renamed(AuthUser(id: user.id, fullName: "Новое имя"))
        XCTAssertEqual(users.get()?.fullName, "Новое имя")
        let revoked = Counter()
        let next = kept(saved, users) { request in
            XCTAssertTrue(Self.path(request).hasSuffix("/auth/logout"))
            await revoked.add()
            return Self.response(["success": true])
        }
        try await next.logout()
        let count = await revoked.value, token = await saved.token
        XCTAssertEqual(count, 1); XCTAssertNil(token); XCTAssertNil(users.get())
    }
    func testOfflineRestoreKeepsRefreshForAnExplicitRetryWithoutReplay() async throws {
        let saved = Store("refresh"), calls = Counter()
        let client = client(saved) { _ in await calls.add(); throw Offline() }
        let error = await failure { _ = try await client.restore() }
        XCTAssertEqual(error?.status, 0)
        let count = await calls.value, token = await saved.token
        XCTAssertEqual(count, 1)
        XCTAssertEqual(token, "refresh")
    }
    func testParallelExpiredRequestsShareOneRefresh() async throws {
        let saved = Store("old"), state = Counter()
        let client = client(saved) { request in
            let path = Self.path(request)
            if path.hasSuffix("/auth/refresh") {
                await state.add()
                try await Task.sleep(nanoseconds: 20_000_000)
                return Self.response(["success": true, "access_token": "new", "refresh_token": "rotated"])
            }
            if path.hasSuffix("/auth/login") { return Self.response(Self.session) }
            if await state.flag, request.value(forHTTPHeaderField: "Authorization") == "Bearer access" { return Self.response([:], 401) }
            return Self.response(Self.profile)
        }
        _ = try await client.login("name", password: "password")
        await state.set(true)
        async let first = client.me()
        async let second = client.me()
        let users = try await [first, second]
        XCTAssertEqual(users, [user, user])
        let refreshes = await state.value, token = await saved.token
        XCTAssertEqual(refreshes, 1)
        XCTAssertEqual(token, "rotated")
    }
    func testLogoutRevokesBeforeClearingAndANetworkErrorStaysRetryable() async throws {
        let saved = Store(), offline = Counter()
        await offline.set(true)
        let client = client(saved) { request in
            let path = Self.path(request)
            if path.hasSuffix("/auth/login") { return Self.response(Self.session) }
            if path.hasSuffix("/auth/logout") {
                let token = await saved.token
                XCTAssertEqual(token, "refresh")
                if await offline.flag { throw Offline() }
                return Self.response(["success": true])
            }
            return Self.response(Self.profile)
        }
        _ = try await client.login("name", password: "password")
        let error = await failure { try await client.logout() }
        XCTAssertNotNil(error)
        var token = await saved.token
        XCTAssertEqual(token, "refresh")
        await offline.set(false)
        try await client.logout()
        token = await saved.token
        XCTAssertNil(token)
    }
    func testAWrongServerResponseCannotBeSavedAsASession() async throws {
        let saved = Store()
        let client = client(saved) { _ in Self.response(["success": true]) }
        let error = await failure { _ = try await client.login("name", password: "password") }
        XCTAssertEqual(error?.status, 502)
        let token = await saved.token
        XCTAssertNil(token)
    }
    func testReleaseAPIURLMustBeHTTPSAndCannotEmbedCredentials() {
        XCTAssertNil(AuthConfig.apiBase(nil, development: false))
        XCTAssertNil(AuthConfig.apiBase("http://localhost:8080", development: false))
        XCTAssertEqual(AuthConfig.apiBase("http://localhost:8080", development: true), "http://localhost:8080/api/mobile/v2")
        XCTAssertEqual(AuthConfig.apiBase("https://example.invalid/", development: false), "https://example.invalid/api/mobile/v2")
        XCTAssertNil(AuthConfig.apiBase("https://user:secret@example.invalid", development: true))
        XCTAssertNil(AuthConfig.apiBase("https://example.invalid?x=1", development: true))
        XCTAssertNil(AuthConfig.apiBase("example.invalid", development: true))
    }
    func testAResourceResponseArrivingAfterLogoutIsRejected() async throws {
        let gate = Gate()
        let client = client(Store()) { request in
            let path = Self.path(request)
            if path.hasSuffix("/auth/login") { return Self.response(Self.session) }
            if path.hasSuffix("/schedule") { return await gate.wait() }
            return Self.response(Self.profile)
        }
        _ = try await client.login("name", password: "password")
        let pending = Task { try await client.get("/schedule") }
        while await !gate.armed { await Task.yield() }
        try await client.logout()
        await gate.deliver(Self.response(["success": true, "events": []]))
        let error = await failure { _ = try await pending.value }
        XCTAssertEqual(error?.status, 409)
    }
    func testCancellingAResourceAbortsTheTransportWithoutATokenRefresh() async throws {
        let refreshes = Counter(), started = Counter()
        let client = client(Store()) { request in
            if Self.path(request).hasSuffix("/auth/refresh") { await refreshes.add() }
            await started.add()
            try await Task.sleep(nanoseconds: 10_000_000_000)
            return Self.response([:], 401)
        }
        let pending = Task { try await client.get("/schedule") }
        while await started.value == 0 { await Task.yield() }
        pending.cancel()
        let error = await failure { _ = try await pending.value }
        XCTAssertEqual(error?.status, 0)
        let count = await refreshes.value
        XCTAssertEqual(count, 0)
    }
    func testAnExpiredAccessTokenIsRefreshedOnceAndTheRequestRepeated() async throws {
        let saved = Store("old"), state = Counter()
        let client = client(saved) { request in
            let path = Self.path(request)
            if path.hasSuffix("/auth/refresh") { await state.add(); return Self.response(["access_token": "new", "refresh_token": "rotated"]) }
            if path.hasSuffix("/schedule"), request.value(forHTTPHeaderField: "Authorization") != "Bearer new" { return Self.response(["message": "Expired"], 401) }
            return Self.response(Self.profile)
        }
        let restored = try await client.restore()
        XCTAssertEqual(restored, user)
        _ = try await client.get("/schedule")
        let refreshes = await state.value
        XCTAssertEqual(refreshes, 1)
    }

    func testRegistrationStartsWithALetterAndTheCodeSignsIn() async throws {
        let saved = Store()
        let client = client(saved) { request in
            let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: String] ?? [:]
            switch Self.path(request) {
            case let path where path.hasSuffix("/auth/register"):
                XCTAssertEqual(body, ["name": "Аня", "email": "a@example.org", "password": "12345678"])
                return Self.response(["success": true, "state": "letter"])
            case let path where path.hasSuffix("/auth/register/confirm"):
                XCTAssertEqual(body, ["state": "letter", "code": "123456"])
                return Self.response(Self.session)
            default: return Self.response(Self.profile)
            }
        }
        let state = try await client.startRegistration(name: "Аня", email: "a@example.org", password: "12345678")
        XCTAssertEqual(state, "letter")
        let before = await saved.token
        XCTAssertNil(before)
        let signedIn = try await client.confirmRegistration(state: state, code: "123456")
        XCTAssertEqual(signedIn, user)
        let token = await saved.token
        XCTAssertEqual(token, "refresh")
    }
    func testWrongPasswordKeepsTheServerMessageAndNoSession() async throws {
        let saved = Store()
        let client = client(saved) { _ in Self.response(["success": false, "message": "Неверная почта или пароль."], 401) }
        let error = await failure { _ = try await client.login(email: "a@example.org", password: "wrong") }
        XCTAssertEqual(error, ApiError(message: "Неверная почта или пароль.", status: 401))
        let token = await saved.token
        XCTAssertNil(token)
    }
    func testResetSignsInWithTheNewPassword() async throws {
        let saved = Store("old")
        let client = client(saved) { request in
            switch Self.path(request) {
            case let path where path.hasSuffix("/auth/reset"): return Self.response(["success": true, "state": "reset"])
            case let path where path.hasSuffix("/auth/reset/confirm"): return Self.response(Self.session)
            default: return Self.response(Self.profile)
            }
        }
        let state = try await client.startReset(email: "a@example.org")
        let signedIn = try await client.confirmReset(state: state, code: "123456", password: "new password")
        XCTAssertEqual(signedIn, user)
        let token = await saved.token
        XCTAssertEqual(token, "refresh")
    }
    func testSignInsDescribeTheDevice() async throws {
        let client = AuthClient(base: "https://example.invalid", storage: Store(), device: ["platform": "ios", "app_version": "0.2.0"]) { request in
            if Self.path(request).hasSuffix("/auth/password") {
                let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any]
                XCTAssertEqual(body?["device"] as? [String: String], ["platform": "ios", "app_version": "0.2.0"])
                XCTAssertEqual(body?["email"] as? String, "a@example.org")
                return Self.response(Self.session)
            }
            return Self.response(Self.profile)
        }
        let signedIn = try await client.login(email: "a@example.org", password: "12345678")
        XCTAssertEqual(signedIn, user)
    }
    func testAStartWithoutStateIsRefused() async throws {
        let client = client(Store()) { _ in Self.response(["success": true]) }
        let error = await failure { _ = try await client.startReset(email: "a@example.org") }
        XCTAssertEqual(error?.status, 502)
    }
}
