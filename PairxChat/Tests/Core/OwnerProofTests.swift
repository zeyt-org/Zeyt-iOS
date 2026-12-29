import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// When a confirmed device sends its owner key to the service, and how a refusal that wants the owner's proof is answered.
@MainActor final class OwnerProofTests: XCTestCase {
    private let me = "acc_alice"
    private let serverKey = try! AccountKey.generate().publicKey()
    private var folders: [URL] = []
    private var suites: [String] = []

    override func setUp() async throws {
        for version in 1...3 { UserDefaults.standard.removeObject(forKey: KeyReminders.key(me, UInt32(version))) }
    }
    override func tearDown() async throws {
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
        for suite in suites { UserDefaults.standard.removePersistentDomain(forName: suite) }
    }
    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<2000 where !condition() { try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(condition(), what)
    }

    // MARK: Registration

    /// One phone over its launches. `sent`: the keys the service was given, "null" for none; `status`: how it refuses them.
    @MainActor private final class Phone {
        let server = FakeKeysServer(), vault = MemoryKeyVault(), key = MemoryOwnerKey()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("owner-\(UUID().uuidString)")
        let suite = "owner-\(UUID().uuidString)"
        var sent: [String] = []
        var status: Int?

        func api(_ account: String) -> KeysAPI {
            let service = server.phone(account, "s1")
            return KeysAPI { method, path, body in
                guard path == "/keys/devices/owner" else { return try await service.send(method, path, body) }
                XCTAssertEqual(method, "PUT")
                let object = (try? JSONSerialization.jsonObject(with: body ?? Data())) as? [String: Any]
                self.sent.append(object?["public_key"] is NSNull ? "null" : object?["public_key"] as? String ?? "?")
                if let status = self.status { throw ApiError(message: "refused", status: status) }
                return Data("{}".utf8)
            }
        }
    }
    private func phone() -> Phone {
        let phone = Phone()
        folders.append(phone.folder); suites.append(phone.suite)
        return phone
    }
    private func launch(_ phone: Phone) async throws -> KeysStore {
        let store = KeysStore(environment: .init(api: phone.api(me), vault: phone.vault, directory: phone.folder, serverKey: serverKey,
                                                 pause: { _ in try await Task.sleep(nanoseconds: 1_000_000) },
                                                 defaults: UserDefaults(suiteName: phone.suite)!, ownerKey: phone.key))
        store.start(account: me, enabled: true)
        try await eventually("confirmed") { store.phase == .confirmed }
        return store
    }
    /// Nothing more comes: what a launch sends is on its way as soon as the device is confirmed.
    private func settle() async throws { try await Task.sleep(nanoseconds: 50_000_000) }

    func testTheKeyIsSentOnceWhenTheDeviceIsConfirmed() async throws {
        let phone = phone()
        var store = try await launch(phone)
        try await eventually("sent") { phone.sent.count == 1 }
        XCTAssertEqual(Data(base64Encoded: phone.sent[0])?.count, 65)
        try await settle()
        store.refreshWaysBack()
        store.teardown()
        store = try await launch(phone)
        try await settle()
        XCTAssertEqual(phone.sent.count, 1, "remembered over launches")
        XCTAssertEqual(phone.key.made, 1)
        store.teardown()
    }
    func testARefusalWaitsForTheNextLaunchWithTheSameKey() async throws {
        let phone = phone()
        phone.status = 404
        var store = try await launch(phone)
        try await eventually("tried") { phone.sent.count == 1 }
        try await settle()
        store.refreshWaysBack()
        try await settle()
        XCTAssertEqual(phone.sent.count, 1, "once a launch")
        XCTAssertNil(store.notice)
        store.teardown()
        phone.status = nil
        store = try await launch(phone)
        try await eventually("sent again") { phone.sent.count == 2 }
        XCTAssertEqual(phone.sent[0], phone.sent[1])
        XCTAssertEqual(phone.key.made, 1)
        store.teardown()
    }
    func testOnlyASureChangeMakesANewKey() async throws {
        let phone = phone()
        // One launch from the confirmation to the end, `sent` keys in all by then.
        func use(_ what: String, sent: Int) async throws {
            let store = try await launch(phone)
            try await eventually(what) { phone.sent.count >= sent }
            try await settle()
            XCTAssertEqual(phone.sent.count, sent, what)
            store.teardown()
        }
        try await use("the first key", sent: 1)
        phone.key.locked = true
        try await use("nothing sure is known: the key keeps its age", sent: 1)
        XCTAssertEqual(phone.key.made, 1)

        phone.key.locked = false; phone.key.faces = "another"
        try await use("the new key", sent: 2)
        XCTAssertNotEqual(phone.sent[0], phone.sent[1])

        phone.key.faces = nil
        try await use("none any more", sent: 3)
        XCTAssertEqual(phone.sent.last, "null")
    }
    func testALockedPhoneIsAskedAgainWhenTheAppIsOpened() async throws {
        let phone = phone()
        phone.key.locked = true
        let store = try await launch(phone)
        try await settle()
        XCTAssertEqual(phone.sent, [])
        phone.key.locked = false
        store.refreshWaysBack()
        try await eventually("sent") { phone.sent.count == 1 }
        store.teardown()
    }
    func testSigningOutErasesTheKey() async throws {
        let phone = phone()
        let store = try await launch(phone)
        try await eventually("sent") { phone.sent.count == 1 }
        store.forget(account: me)
        XCTAssertEqual(phone.key.state(me), .changed)
        XCTAssertNil(UserDefaults(suiteName: phone.suite)?.string(forKey: KeysStore.ownerMark(me)))
    }

    // MARK: The proof

    /// Answers for the person.
    private final class Person: OwnerProver, @unchecked Sendable {
        var signature = OwnerSignature.signed(Data([7]))
        /// What is typed, one after another; then «Отмена».
        var passwords: [String] = []
        private(set) var signed: [Data] = []
        private(set) var refusals: [String?] = []
        @MainActor func sign(_ message: Data, account: String) async -> OwnerSignature {
            signed.append(message)
            try? await Task.sleep(nanoseconds: 20_000_000)
            return signature
        }
        @MainActor func password(refusal: String?) async -> String? {
            refusals.append(refusal)
            return passwords.isEmpty ? nil : passwords.removeFirst()
        }
    }
    /// The service: its actions want a proof until one is given.
    private actor Service {
        var requests: [String] = []
        var start: [String: String]
        var proven = false
        /// The proof is taken, and the action refused all the same.
        var stubborn = false
        /// `needed` of the start's answer; nil: a service of before the proof.
        var needed: Bool?
        init(_ start: [String: String], stubborn: Bool = false, needed: Bool? = true) { self.start = start; self.stubborn = stubborn; self.needed = needed }

        func answer(_ request: URLRequest) -> (Data, Int) {
            let path = request.url?.path.replacingOccurrences(of: "/api", with: "") ?? ""
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            requests.append(path)
            func reply(_ value: [String: Any], _ status: Int = 200) -> (Data, Int) { (try! JSONSerialization.data(withJSONObject: value), status) }
            switch path {
            case "/auth/password", "/auth/refresh":
                let claims = Data(#"{"sub":"account-1","sid":"session-1"}"#.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
                return reply(["success": true, "access_token": "h.\(claims).s", "refresh_token": "refresh"])
            case "/me": return reply(["user": ["id": "account-1", "full_name": "Аня"]])
            case "/account/owner/start":
                guard let needed else { return reply(["message": "not found"], 404) }
                var value: [String: Any] = start
                value["needed"] = needed
                return reply(value)
            case "/account/owner/prove":
                if let password = body["password"] as? String, password != "right" { return reply(["message": "wrong"], 400) }
                proven = true
                return reply([:])
            default:
                return proven && !stubborn ? reply(["done": true]) : reply(["message": "prove it", "reason": "owner_proof_required"], 409)
            }
        }
        func count(_ path: String) -> Int { requests.filter { $0 == path }.count }
    }
    private actor Tokens: AuthTokenStore {
        var token: String?
        func get() -> String? { token }
        func set(_ value: String) { token = value }
        func clear() { token = nil }
    }
    private func client(_ service: Service, _ person: Person?) async throws -> AuthClient {
        let client = AuthClient(base: "https://example.invalid/api", storage: Tokens(), transport: { await service.answer($0) })
        _ = try await client.login(email: "a@example.com", password: "right")
        if let person { await client.provesOwner(by: person) }
        return client
    }
    private func failure(_ work: () async throws -> Void) async -> ApiError? {
        do { try await work(); return nil } catch { return error as? ApiError ?? ApiError(message: "\(error)", status: -1) }
    }
    private let action = "/account/pending/cancel", start = "/account/owner/start", prove = "/account/owner/prove"
    private let biometry = ["proof": "biometry", "challenge": "abc"]

    func testTheActionGoesOnceMoreAfterTheProof() async throws {
        let service = Service(biometry), person = Person()
        let client = try await client(service, person)
        _ = try await client.post(action, body: Data("{}".utf8))
        XCTAssertEqual(person.signed, [Data("zeyt-owner-v1\0account-1\0session-1\0abc".utf8)])
        let requests = await service.requests
        XCTAssertEqual(Array(requests.suffix(4)), [action, start, prove, action])
    }
    func testASecondRefusalIsTheError() async throws {
        let service = Service(biometry, stubborn: true), person = Person()
        let client = try await client(service, person)
        let error = await failure { _ = try await client.post(action, body: Data("{}".utf8)) }
        XCTAssertEqual(error?.message, "prove it")
        XCTAssertEqual(person.signed.count, 1)
        let tries = await service.count(action)
        XCTAssertEqual(tries, 2)
    }
    func testRequestsRefusedTogetherAskOnce() async throws {
        let service = Service(biometry), person = Person()
        let client = try await client(service, person)
        async let first = client.post(action, body: Data("{}".utf8))
        async let second = client.post("/account/sessions/revoke", body: Data("{}".utf8))
        _ = try await (first, second)
        XCTAssertEqual(person.signed.count, 1)
    }
    func testNoAnswerChangesNothing() async throws {
        for (answer, message) in [(OwnerSignature.cancelled, Strings.Owner.cancelled), (.failed, Strings.Owner.failed)] {
            let service = Service(biometry), person = Person()
            person.signature = answer
            let client = try await client(service, person)
            let error = await failure { _ = try await client.post(action, body: Data("{}".utf8)) }
            XCTAssertEqual(error, ApiError(message: message, status: 409, reason: OwnerProof.needed))
            let proofs = await service.count(prove), tries = await service.count(action)
            XCTAssertEqual(proofs, 0); XCTAssertEqual(tries, 1)
        }
    }
    func testAWrongPasswordIsTypedAgain() async throws {
        let service = Service(["proof": "password"]), person = Person()
        person.passwords = ["wrong one", "right"]
        let client = try await client(service, person)
        _ = try await client.post(action, body: Data("{}".utf8))
        XCTAssertEqual(person.refusals, [nil, "wrong"])
        let proofs = await service.count(prove)
        XCTAssertEqual(proofs, 2)
    }
    func testNoProofPossibleShowsTheServicesWords() async throws {
        let service = Service(["proof": "none", "message": "use another device"]), person = Person()
        let client = try await client(service, person)
        let error = await failure { _ = try await client.post(action, body: Data("{}".utf8)) }
        XCTAssertEqual(error?.message, "use another device")
    }
    func testWhatTheAppDoesByItselfAsksNobody() async throws {
        let service = Service(biometry), person = Person()
        let client = try await client(service, person)
        let error = await failure { try await OwnerProof.$quiet.withValue(true) { _ = try await client.post("/keys/devices/revoke", body: Data("{}".utf8)) } }
        XCTAssertEqual(error?.reason, OwnerProof.needed)
        let starts = await service.count(start)
        XCTAssertEqual(starts, 0)
        XCTAssertEqual(person.signed, [])
    }
    /// Deleting the account leaves its groups first: who cannot prove the owner is told before that.
    func testTheProofOfADeletionIsAskedForAhead() async throws {
        let service = Service(biometry), person = Person()
        let asked = try await client(service, person).proveOwnerAhead()
        XCTAssertTrue(asked)
        XCTAssertEqual(person.signed.count, 1)
        person.signature = .cancelled
        var error = await failure { try await self.client(Service(self.biometry), person).proveOwnerAhead() }
        XCTAssertEqual(error?.message, Strings.Owner.cancelled)
        error = await failure { try await self.client(Service(self.biometry), nil).proveOwnerAhead() }
        XCTAssertEqual(error?.reason, OwnerProof.needed, "nobody to ask")
        for needed in [false, nil] {
            let asked = try await client(Service(biometry, needed: needed), person).proveOwnerAhead()
            XCTAssertFalse(asked)
        }
        XCTAssertEqual(person.signed.count, 2, "nothing wanted, or a service of before the proof")
    }
    func testWithoutAProverTheRefusalIsTheError() async throws {
        let service = Service(biometry)
        let client = try await client(service, nil)
        let error = await failure { _ = try await client.post(action, body: Data("{}".utf8)) }
        XCTAssertEqual(error?.message, "prove it")
    }
}
