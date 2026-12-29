import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// The system's passkeys, faked: one place that keeps passkeys, each with the secret its PRF extension answers.
@MainActor final class FakePasskeySystem: PasskeySystem {
    struct Kept { let id: Data; let user: Data; var secret: Data }
    var kept: [Kept] = []
    /// The provider does the PRF extension at all, and answers it already at the registration.
    var prf = true
    var prfAtRegistration = true
    /// The person closes the sheet.
    var cancels = false
    var created: [PasskeyRegistration] = []
    var asserted: [(challenge: Data, allow: [Data])] = []

    func create(_ request: PasskeyRegistration) async throws -> PasskeyCreated {
        if cancels { throw PasskeyFailure.cancelled }
        if kept.contains(where: { request.exclude.contains($0.id) }) { throw PasskeyFailure.exists }
        created.append(request)
        let one = Kept(id: KeysStore.random(16), user: request.userID, secret: KeysStore.random(32))
        kept.append(one)
        // The fake service reads the passkey's id from the attestation and the challenge from the client data.
        return PasskeyCreated(credentialID: one.id, clientData: request.challenge, attestation: one.id, secret: prf && prfAtRegistration ? one.secret : nil)
    }
    func assert(challenge: Data, rpID: String, allow: [Data]) async throws -> PasskeyAnswer {
        if cancels { throw PasskeyFailure.cancelled }
        asserted.append((challenge, allow))
        guard let one = allow.isEmpty ? kept.last : kept.first(where: { allow.contains($0.id) }) else { throw PasskeyFailure.cancelled }
        return PasskeyAnswer(credentialID: one.id, clientData: challenge, authenticatorData: one.user, signature: Data([1]), secret: prf ? one.secret : nil)
    }
}

/// The passkey side of `accounts` as far as the apps see it, in
/// memory beside FakeKeysServer: the passkeys with their copies, the hour, and a sign-in by passkey up to its session.
@MainActor final class FakePasskeyService {
    struct Kept { let id: String; let account: String; let credential: Data; let backup: Data; let version: UInt32; let name: String }
    struct SignIn { let poll: String; let challenge: Data; var account: String? }
    let keys: FakeKeysServer
    var available = true
    /// A service before `GET auth/passkey`, and one that cannot be reached.
    var noAvailabilityRoute = false
    var unreachable = false
    /// Whether the question about passkeys came with a session's token (it must not).
    var askedWithToken: Bool?
    var kept: [Kept] = []
    var challenges: [String: Data] = [:]
    /// Deleting a passkey or adding another asks for the hour, and whether it is over.
    var waits = false
    var waitOver = false
    /// The hour looks over to `wait`, and the change is refused all the same (used up by the recovery code): by this reason.
    var refusesHour: String?
    var signIns: [String: SignIn] = [:]
    /// The certificates that opened a session.
    var recovered: [Data] = []
    var requests: [String] = []
    var bodies: [String: [String: Any]] = [:]
    init(keys: FakeKeysServer) { self.keys = keys }

    private func reply(_ value: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: value) }
    private func refuse(_ reason: String, _ status: Int = 400) -> ApiError { ApiError(message: reason, status: status, reason: reason) }

    /// A phone's key directory: the passkeys here, everything else at the keys' fake.
    func phone(_ account: String, _ session: String) -> KeysAPI {
        KeysAPI { method, path, body in
            guard path.hasPrefix("/keys/passkeys") else { return try self.keys.handle(account, session, method, path, body) }
            let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            return try self.directory(account, session, method, path, json)
        }
    }
    private func directory(_ me: String, _ session: String, _ method: String, _ path: String, _ json: [String: Any]) throws -> Data {
        requests.append("\(method) \(path)")
        func bytes(_ key: String) -> Data { Data(base64Encoded: json[key] as? String ?? "") ?? Data() }
        let mine = kept.filter { $0.account == me }
        switch (method, path) {
        case ("GET", "/keys/passkeys"):
            return reply(["available": available, "rp_id": "id.zeyt.org",
                          "passkeys": mine.map { ["id": $0.id, "name": $0.name, "created_at": 100, "last_used_at": NSNull()] as [String: Any] }])
        case ("POST", "/keys/passkeys/wait"):
            if mine.isEmpty || !waits || waitOver { return reply(["ready": true]) }
            return reply(["ready": false, "pending": ["id": "wait-1", "kind": "backup", "ends_at": 4_000_000_000]])
        case ("POST", "/keys/passkeys/start"):
            let challenge = KeysStore.random(32)
            challenges[session] = challenge
            return reply(["challenge": challenge.base64EncodedString(), "rp": ["id": "id.zeyt.org", "name": "Zeyt"],
                          "user": ["id": Data(me.utf8).base64EncodedString(), "name": "a@example.org", "display_name": "Аня"],
                          "exclude": mine.map { $0.credential.base64EncodedString() }])
        case ("POST", "/keys/passkeys"):
            guard let challenge = challenges[session], bytes("client_data") == challenge, !bytes("attestation").isEmpty else { throw refuse("keys_bad") }
            if !mine.isEmpty, waits, !waitOver { throw refuse("passkey_wait", 409) }
            guard let version = json["account_key_version"] as? Int, keys.keys[me]?.version == UInt32(version), !bytes("backup").isEmpty else { throw refuse("keys_bad") }
            challenges[session] = nil
            let id = "pk-\(kept.count + 1)"
            kept.append(Kept(id: id, account: me, credential: bytes("attestation"), backup: bytes("backup"), version: UInt32(version), name: json["name"] as? String ?? ""))
            return reply(["id": id])
        case ("DELETE", _):
            let id = String(path.dropFirst("/keys/passkeys/".count))
            guard mine.contains(where: { $0.id == id }) else { throw refuse("not found", 404) }
            if let refusesHour { throw refuse(refusesHour, 409) }
            if waits, !waitOver { throw refuse("passkey_wait", 409) }
            kept.removeAll { $0.id == id }
            return reply([:])
        default: throw refuse("not found", 404)
        }
    }

    /// The sign-in requests of a device that has no session yet.
    func client(_ store: AuthTokenStore, password: [String: Any] = [:]) -> AuthClient {
        AuthClient(base: "https://example.invalid", storage: store, device: ["platform": "ios", "name": "iPhone 17"], transport: { request in
            let path = request.url?.path ?? ""
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            if await self.unreachable { throw URLError(.notConnectedToInternet) }
            if request.httpMethod == "GET", path.hasSuffix("/auth/passkey") {
                let token = request.value(forHTTPHeaderField: "Authorization") != nil
                return try await self.availability(token)
            }
            do { return (try await self.signIn(path, body, password), 200) }
            catch let error as ApiError { return (try JSONSerialization.data(withJSONObject: ["success": false, "message": error.message, "reason": error.reason ?? ""]), error.status) }
        })
    }
    private func availability(_ token: Bool) throws -> (Data, Int) {
        requests.append("GET /auth/passkey")
        askedWithToken = token
        if noAvailabilityRoute { return (reply(["success": false, "message": "not found"]), 404) }
        return (reply(["success": true, "available": available, "rp_id": "id.zeyt.org"]), 200)
    }
    private func signIn(_ path: String, _ json: [String: Any], _ password: [String: Any]) throws -> Data {
        requests.append("POST \(path)")
        bodies[path] = json
        func bytes(_ key: String) -> Data { Data(base64Encoded: json[key] as? String ?? "") ?? Data() }
        let id = json["id"] as? String ?? ""
        let session: [String: Any] = ["success": true, "access_token": "access", "refresh_token": "refresh", "token_type": "Bearer", "expires_in": 600]
        switch path {
        case "/auth/passkey":
            guard available else { throw refuse("passkey_off", 503) }
            guard !id.isEmpty, !bytes("request").isEmpty, json["device"] != nil else { throw refuse("bad request") }
            let challenge = KeysStore.random(32)
            signIns[id] = SignIn(poll: "poll-\(id)", challenge: challenge)
            return reply(["success": true, "poll": "poll-\(id)", "challenge": challenge.base64EncodedString(), "rp_id": "id.zeyt.org", "expires_in": 600])
        case "/auth/passkey/open":
            guard let asked = signIns[id], asked.poll == json["poll"] as? String, bytes("client_data") == asked.challenge, !bytes("signature").isEmpty else { throw refuse("keys_bad") }
            guard let passkey = kept.first(where: { $0.credential == bytes("credential_id") }) else { throw refuse("keys_bad") }
            signIns[id]?.account = passkey.account
            return reply(["success": true, "account": passkey.account, "backup": passkey.backup.base64EncodedString(), "account_key_version": passkey.version])
        case "/auth/approval/recover":
            guard let asked = signIns[id], asked.poll == json["poll"] as? String, let account = asked.account else { throw refuse("bad link") }
            let info = try deviceCertRead(cert: bytes("cert"))
            guard let key = keys.keys[account], key.key == info.accountKey, key.version == info.accountKeyVersion else { throw refuse("keys_bad") }
            recovered.append(bytes("cert"))
            return reply(session.merging(["user": ["id": account, "full_name": "Аня"]]) { $1 })
        case "/auth/password": return reply(password)
        case "/auth/password/code":
            guard json["state"] as? String == "letter-1", json["code"] as? String == "123456", json["device"] != nil else { throw refuse("wrong code", 401) }
            return reply(session)
        case "/me": return reply(["success": true, "user": ["id": "account-1", "full_name": "Аня"]])
        default: throw refuse("not found", 404)
        }
    }
}

/// Passkeys (the design notes and «Только пароль — ещё и код из письма»): the system's
/// sheet and the service are faked, the keys are the real libzeyt's — the copy is really sealed and really opened.
@MainActor final class PasskeyTests: XCTestCase {
    private actor Tokens: AuthTokenStore {
        var token: String?
        func get() -> String? { token }
        func set(_ value: String) { token = value }
        func clear() { token = nil }
    }
    private var folders: [URL] = []
    private let serverKey = try! AccountKey.generate().publicKey()

    override func setUp() async throws {
        for mark in ["v1", "v2"] { UserDefaults.standard.removeObject(forKey: "zeyt.keys.passkey.offered.acc_alice.\(mark)") }
    }
    override func tearDown() async throws {
        KeysStore.signedIn = nil
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<2000 where !condition() { try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(condition(), what)
        if !condition() { throw XCTSkip("gave up waiting: \(what)") }
    }
    /// A confirmed phone of the account on a system with passkeys.
    private func phone(_ service: FakePasskeyService, _ system: FakePasskeySystem?) async throws -> KeysStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("passkeys-\(UUID().uuidString)")
        folders.append(directory)
        let store = KeysStore(environment: .init(api: service.phone("acc_alice", "s1"), vault: MemoryKeyVault(), directory: directory, serverKey: serverKey,
                                                 pause: { _ in try await Task.sleep(nanoseconds: 1_000_000) }))
        store.passkeySystem = system
        store.start(account: "acc_alice", enabled: true)
        try await eventually("the first phone confirms itself") { store.phase == .confirmed }
        if system != nil { try await eventually("the passkeys are asked about") { store.passkeys != nil } }
        return store
    }

    /// Signed in with the password: the account's passkey confirms the phone, and the screen knows of it before it offers a
    /// new key, which would delete it.
    func testAPasskeyConfirmsAPhoneThatIsSignedIn() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer()), system = FakePasskeySystem()
        let first = try await phone(service, system)
        let made = await first.createPasskey(name: "iPhone")
        XCTAssertTrue(made, first.notice ?? "")
        first.teardown()

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("passkeys-\(UUID().uuidString)")
        folders.append(directory)
        let store = KeysStore(environment: .init(api: service.phone("acc_alice", "s2"), vault: MemoryKeyVault(), directory: directory, serverKey: serverKey,
                                                 pause: { _ in try await Task.sleep(nanoseconds: 1_000_000) }))
        store.passkeySystem = system
        store.signInClient = service.client(Tokens())
        store.start(account: "acc_alice", enabled: true)
        try await eventually("waits to be confirmed") { if case .unconfirmed = store.phase { true } else { false } }
        XCTAssertTrue(store.passkeyConfirms)

        system.cancels = true
        let closed = await store.restorePasskey()
        XCTAssertFalse(closed)
        XCTAssertNil(store.notice, "a closed sheet says nothing")
        system.cancels = false
        // A passkey of another account opens nothing here.
        let mine = service.kept
        service.kept = mine.map { .init(id: $0.id, account: "acc_bob", credential: $0.credential, backup: $0.backup, version: $0.version, name: $0.name) }
        let wrong = await store.restorePasskey()
        XCTAssertFalse(wrong)
        XCTAssertNotNil(store.notice)
        service.kept = mine

        let confirmed = await store.restorePasskey()
        XCTAssertTrue(confirmed, store.notice ?? "")
        XCTAssertEqual(store.phase, .confirmed)
        XCTAssertEqual(service.recovered, [], "no second session is made")
    }

    /// What signing out would do to the protected chats.
    func testSigningOutSaysWhetherTheProtectedChatsOpenAgain() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer()), system = FakePasskeySystem()
        let store = try await phone(service, system)
        store.protects(false)
        XCTAssertEqual(store.signOutLoss, .nothing, "nothing is written there")
        store.protects(true)
        try await eventually("the ways back are known") { store.waysBack != nil }
        XCTAssertEqual(store.signOutLoss, .lost)
        let made = await store.createPasskey(name: "iPhone")
        XCTAssertTrue(made, store.notice ?? "")
        XCTAssertEqual(store.signOutLoss, .nothing)
    }

    func testAPasskeyIsCreatedAndBringsTheAccountBackOnANewPhone() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer()), system = FakePasskeySystem()
        let store = try await phone(service, system)
        var asked: [String] = []
        store.confirmOwner = { asked.append($0); return true }
        let friend = try AccountKey.generate().publicKey()
        store.markVerified(peer: "acc_bob", key: friend)
        XCTAssertTrue(store.passkeysShown)
        try await eventually("there is no way back yet") { store.waysBack?.passkey == false }

        let created = await store.createPasskey(name: "iPhone 17")
        XCTAssertTrue(created)
        XCTAssertNil(store.notice)
        XCTAssertEqual(asked, [Strings.Owner.passkey], "Face ID in the app before the system's sheet")
        XCTAssertEqual(system.created.first?.rpID, "id.zeyt.org")
        XCTAssertEqual(system.created.first?.userID, Data("acc_alice".utf8))
        XCTAssertTrue(system.asserted.isEmpty, "the registration answered the PRF: no second sheet")
        XCTAssertEqual(service.kept.map(\.name), ["iPhone 17"])
        XCTAssertEqual(store.passkeys?.passkeys.map(\.id), ["pk-1"])
        XCTAssertEqual(store.waysBack?.passkey, true)

        // A new phone with the same password manager: no address, no other device.
        let tokens = Tokens()
        let user = try await PasskeySignIn.run(client: service.client(tokens), system: system)
        XCTAssertEqual(user, AuthUser(id: "acc_alice", fullName: "Аня"))
        let token = await tokens.token
        XCTAssertEqual(token, "refresh", "the session is the client's")
        XCTAssertEqual(system.asserted.last?.allow, [], "any passkey of the domain: the person picks")
        let keys = try XCTUnwrap(KeysStore.signedIn, "the keys came with the sign-in")
        XCTAssertEqual(keys.account, "acc_alice")
        XCTAssertEqual(keys.key.publicKey(), service.keys.keys["acc_alice"]?.key, "the copy opened to the account key")
        XCTAssertEqual(keys.verified, ["acc_bob": friend], "and the people verified came with it")
        let cert = try deviceCertRead(cert: try XCTUnwrap(service.recovered.first))
        XCTAssertEqual(cert.deviceId, keys.deviceID, "the account key certified this very device")
        XCTAssertEqual(cert.signatureKey, try keys.signer.publicKey())
        XCTAssertEqual(service.requests.suffix(3), ["POST /auth/passkey", "POST /auth/passkey/open", "POST /auth/approval/recover"])
    }

    func testARegistrationWithoutThePRFAsksThePasskeyOnceMore() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer()), system = FakePasskeySystem()
        system.prfAtRegistration = false
        let store = try await phone(service, system)
        let created = await store.createPasskey(name: "iPhone 17")
        XCTAssertTrue(created)
        XCTAssertEqual(system.asserted.map(\.allow), [[try XCTUnwrap(system.kept.first).id]], "one assertion right after, of that passkey only")
        // The copy opens with what the assertion answered.
        let restored = try backupRestorePasskey(secret: system.kept[0].secret, backup: try XCTUnwrap(service.kept.first).backup, accountId: "acc_alice")
        XCTAssertEqual(restored.account.publicKey(), service.keys.keys["acc_alice"]?.key)
    }

    func testAProviderWithoutThePRFIsNotSavedAndSaysSo() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer()), system = FakePasskeySystem()
        system.prf = false
        let store = try await phone(service, system)
        let created = await store.createPasskey(name: "iPhone 17")
        XCTAssertFalse(created)
        XCTAssertEqual(store.notice, Strings.Passkey.noPrf)
        XCTAssertTrue(service.kept.isEmpty)
        XCTAssertFalse(service.requests.contains("POST /keys/passkeys"), "nothing went to the service")
        XCTAssertFalse(store.busy)
    }

    func testAClosedSheetIsNotAnError() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer()), system = FakePasskeySystem()
        let store = try await phone(service, system)
        system.cancels = true
        let created = await store.createPasskey(name: "iPhone 17")
        XCTAssertFalse(created)
        XCTAssertNil(store.notice, "closing the sheet says nothing")
        XCTAssertFalse(store.busy)
        XCTAssertTrue(service.kept.isEmpty)

        // The same at sign-in, from the wait after the password.
        let tokens = Tokens()
        let waiting = SignInWaiting(id: Data(repeating: 7, count: 16), poll: "secret", expires: Date().addingTimeInterval(600), account: "acc_alice", recovery: true, passkey: true)
        var signedIn = false
        let flow = SignInFlow.resume(client: service.client(tokens), waiting: waiting, keep: { _ in }) { _ in signedIn = true }
        flow.pause = { _ in try await Task.sleep(nanoseconds: 3_600_000_000_000) }
        XCTAssertTrue(flow.passkeyOffered)
        await flow.signInWithPasskey(system)
        flow.cancel()
        XCTAssertNil(flow.notice)
        XCTAssertFalse(flow.busy)
        XCTAssertFalse(signedIn)
        XCTAssertNil(KeysStore.signedIn)
    }

    func testAnUnknownPasskeyAndAnotherPasskeysCopyDoNotSignIn() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer()), system = FakePasskeySystem()
        let store = try await phone(service, system)
        let created = await store.createPasskey(name: "iPhone 17")
        XCTAssertTrue(created)
        let tokens = Tokens()
        var signedIn = false
        let flow = SignInFlow.resume(client: service.client(tokens), waiting: SignInWaiting(id: Data(repeating: 7, count: 16), poll: "secret",
                                                                                         expires: Date().addingTimeInterval(600), account: "acc_alice", recovery: false, passkey: true),
                                     keep: { _ in }) { _ in signedIn = true }
        flow.pause = { _ in try await Task.sleep(nanoseconds: 3_600_000_000_000) }
        defer { flow.cancel() }

        // The copy is there, and the passkey answers another secret (another passkey's copy, or a changed one).
        let secret = system.kept[0].secret
        system.kept[0].secret = KeysStore.random(32)
        await flow.signInWithPasskey(system)
        XCTAssertEqual(flow.notice, Strings.Passkey.wrong)
        XCTAssertTrue(service.recovered.isEmpty, "no certificate was made")
        system.kept[0].secret = secret

        // The service no longer has the passkey: deleted, or the account key was replaced.
        service.kept = []
        await flow.signInWithPasskey(system)
        XCTAssertEqual(flow.notice, Strings.Passkey.wrong, "one message for a passkey that did not fit")
        XCTAssertEqual(service.requests.last, "POST /auth/passkey/open")
        XCTAssertFalse(signedIn)
        XCTAssertNil(KeysStore.signedIn)
        let token = await tokens.token
        XCTAssertNil(token)

        // A service with passkeys off.
        service.available = false
        do { _ = try await PasskeySignIn.run(client: service.client(tokens), system: system); XCTFail("signed in") }
        catch let error as ApiError { XCTAssertEqual(error.status, 503) }
    }

    func testAnotherPasskeyAndDeletingWaitTheHour() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer()), system = FakePasskeySystem()
        let store = try await phone(service, system)
        var asked = 0
        store.confirmOwner = { _ in asked += 1; return true }
        service.waits = true
        let first = await store.createPasskey(name: "iPhone 17")
        XCTAssertTrue(first, "the first passkey needs no hour")
        XCTAssertEqual(asked, 1)
        XCTAssertNil(store.passkeyWait)

        let notYet = await store.deletePasskey("pk-1")
        XCTAssertFalse(notYet)
        XCTAssertEqual(store.passkeyWait?.kind, .backup, "the hour began, and the page says until when")
        XCTAssertEqual(asked, 2, "Face ID when the hour begins")
        XCTAssertEqual(service.kept.count, 1)
        let another = await store.createPasskey(name: "1Password")
        XCTAssertFalse(another, "a second one waits the same hour")
        XCTAssertEqual(asked, 2, "not again while it goes on")
        XCTAssertTrue(system.created.count == 1, "no sheet before the hour is over")

        // The hour was used up meanwhile: the service refuses, and the page says so in its own words, by either reason.
        service.waitOver = true
        for reason in ["passkey_wait", "keys_backup_wait"] {
            service.refusesHour = reason
            let refusedHour = await store.deletePasskey("pk-1")
            XCTAssertFalse(refusedHour)
            XCTAssertEqual(store.notice, Strings.Passkey.waitRefused)
        }
        service.refusesHour = nil
        asked = 2
        let deleted = await store.deletePasskey("pk-1")
        XCTAssertTrue(deleted)
        XCTAssertEqual(asked, 3, "and Face ID at the change")
        XCTAssertNil(store.passkeyWait)
        XCTAssertEqual(store.passkeys?.passkeys, [])
        XCTAssertTrue(service.kept.isEmpty)

        // Face ID refused: nothing is asked of the system or the service.
        store.confirmOwner = { _ in false }
        let before = service.requests.count
        let refused = await store.createPasskey(name: "iPhone 17")
        XCTAssertFalse(refused)
        XCTAssertEqual(service.requests.count, before)
        XCTAssertEqual(store.notice, Strings.Owner.cancelled)
    }

    func testNothingIsShownWithoutTheSystemOrTheService() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer())
        let old = try await phone(service, nil)
        XCTAssertFalse(old.passkeysShown, "a system before passkeys with the PRF")
        try await eventually("but a passkey made elsewhere is still a way back") { old.waysBack == WaysBack(passkey: false, code: false, devices: 0) }

        let off = FakePasskeyService(keys: FakeKeysServer())
        off.available = false
        let store = try await phone(off, FakePasskeySystem())
        XCTAssertFalse(store.passkeysShown, "the service does not do passkeys yet")
    }

    func testTheSignInLinkFollowsTheServicesAnswerAndIsRemembered() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer())
        let client = service.client(Tokens())
        let name = "passkey-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let availability = PasskeyAvailability(defaults: defaults)
        XCTAssertFalse(availability.remembered, "hidden until the service says yes")

        let yes = await availability.ask(client)
        XCTAssertTrue(yes)
        XCTAssertTrue(availability.remembered, "kept for the next launch: the link does not blink in")
        XCTAssertEqual(service.askedWithToken, false, "asked without a session")
        XCTAssertEqual(service.requests.last, "GET /auth/passkey")

        service.available = false
        let off = await availability.ask(client)
        XCTAssertFalse(off, "passkeys are off")
        XCTAssertFalse(availability.remembered)

        // A service without the route, and no network: hidden.
        service.available = true
        _ = await availability.ask(client)
        service.noAvailabilityRoute = true
        let old = await availability.ask(client)
        XCTAssertFalse(old)
        XCTAssertFalse(availability.remembered)
        service.noAvailabilityRoute = false
        _ = await availability.ask(client)
        service.unreachable = true
        let offline = await availability.ask(client)
        XCTAssertFalse(offline)
        XCTAssertFalse(availability.remembered)
    }

    func testAfterThePasswordALettersCodeSignsIn() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer())
        let tokens = Tokens()
        let client = service.client(tokens, password: ["success": true, "code": ["state": "letter-1"]])
        let offer = try SignInFlow.Offer.make(now: Date())
        let step = try await client.login(email: "a@example.org", password: "correct horse", link: offer.link, confirm: true)
        XCTAssertEqual(step, .code(state: "letter-1"), "nobody can approve: the password is followed by a letter's code")
        XCTAssertEqual(service.bodies["/auth/password"]?["confirm"] as? Bool, true)
        var token = await tokens.token
        XCTAssertNil(token, "no session before the code")

        do { _ = try await client.confirmPassword(state: "letter-1", code: "000000"); XCTFail("a wrong code signed in") }
        catch let error as ApiError { XCTAssertEqual(error.status, 401) }
        let user = try await client.confirmPassword(state: "letter-1", code: "123456")
        XCTAssertEqual(user.id, "account-1")
        token = await tokens.token
        XCTAssertEqual(token, "refresh")

        // A build that does not say `confirm` is answered as before.
        _ = try? await client.login(email: "a@example.org", password: "correct horse", link: offer.link)
        XCTAssertNil(service.bodies["/auth/password"]?["confirm"])
        // The approval's answer says whether the account has a passkey.
        let asking = service.client(Tokens(), password: ["success": true, "approval": ["id": "", "account": "acc_alice", "poll": "p", "expires_in": 600, "recovery": false, "passkey": true]])
        guard case .approval(let waiting) = try await asking.login(email: "a@example.org", password: "correct horse", link: offer.link, confirm: true) else { return XCTFail("no approval") }
        XCTAssertEqual(waiting.passkey, true)
        // A wait kept by a build before passkeys still reads.
        let old = try JSONDecoder().decode(SignInWaiting.self, from: Data(#"{"id":"BwcH","poll":"p","expires":0,"account":"a","recovery":true}"#.utf8))
        XCTAssertNil(old.passkey)
    }
}
