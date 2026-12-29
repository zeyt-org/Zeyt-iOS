import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// The recovery code in the password manager and in a password's field.
final class RecoveryRecordTests: XCTestCase {
    private let code = "AAAS-EA2E-AWDA-QCAK-BJFS-2DJQ-B6JB-CESV"
    private let qr = "ZEYTRECOVERY1-AAASEA2EAWDAQCAKBJFS2DJQB6JBCESV"

    private actor Memory: AuthTokenStore {
        var token: String? = "refresh"
        func get() -> String? { token }
        func set(_ value: String) { token = value }
        func clear() { token = nil }
    }
    /// Everything that was sent, and an answer good enough for each request.
    private final class Wire: @unchecked Sendable {
        private let lock = NSLock()
        private var sent: [String] = []
        var paths: [String] { lock.withLock { sent } }
        func transport(_ request: URLRequest) -> (Data, Int) {
            lock.withLock { sent.append(request.url?.path ?? "") }
            let answer: [String: Any] = ["success": true, "access_token": "access", "refresh_token": "refresh", "state": "state", "ok": true,
                                         "user": ["id": "account-1", "full_name": "Anna"]]
            return ((try? JSONSerialization.data(withJSONObject: answer)) ?? Data(), 200)
        }
    }
    private func client(_ wire: Wire) -> AuthClient {
        AuthClient(base: "https://example.invalid", storage: Memory(), transport: { wire.transport($0) })
    }

    // MARK: The record

    /// Never the address alone: that record of the domain is the account's password, and the code would wipe it.
    func testTheRecordIsNamedApartFromTheAccountsPassword() {
        var account = AccountInfo(name: "Anna", email: "anna@example.org", hasPassword: true, emailAvailable: true)
        XCTAssertEqual(RecoveryRecord.user(account), "anna@example.org (recovery code)")
        account.email = nil
        XCTAssertEqual(RecoveryRecord.user(account), "Anna (recovery code)")
        account.email = ""
        XCTAssertEqual(RecoveryRecord.user(account), "Anna (recovery code)")
        XCTAssertEqual(RecoveryRecord.domain, "id.zeyt.org")
    }

    func testAPickedRecordGivesTheCodeOrNothing() {
        XCTAssertEqual(RecoveryRecord.code(code), code)
        XCTAssertEqual(RecoveryRecord.code(" aaasea2eawdaqcakbjfs2djqb6jbcesv "), code)
        XCTAssertEqual(RecoveryRecord.code(qr), code)
        for other in ["", "my password", "correct-horse-battery-staple", "AAAS-EA2E"] { XCTAssertNil(RecoveryRecord.code(other), other) }
    }

    /// What a copy from the PDF brings: two lines, and whatever dashes the reader made of ours.
    func testATypedCodeTakesWhatACopyBrings() {
        XCTAssertEqual(RecoveryRecord.code(typed: "AAAS-EA2E-AWDA-QCAK\nBJFS-2DJQ-B6JB-CESV\n"), code)
        XCTAssertEqual(RecoveryRecord.code(typed: "AAAS\u{2013}EA2E\u{2014}AWDA\u{2011}QCAK\u{00A0}BJFS 2DJQ\tB6JB CESV"), code)
        XCTAssertEqual(RecoveryRecord.code(typed: qr), code)
        XCTAssertNil(RecoveryRecord.code(typed: "AAAS-EA2E-AWDA-QCAK"))
        XCTAssertNil(RecoveryRecord.code(typed: "ZEYTLINK2-" + code))
    }

    @MainActor func testTheRecordIsNamedByTheAddressTheServiceHas() async throws {
        let api = KeysAPI { method, path, body in
            XCTAssertEqual([method, path], ["GET", "/account"])
            XCTAssertNil(body)
            return try JSONSerialization.data(withJSONObject: ["user": ["full_name": "Anna"], "email": "anna@example.org", "has_password": true])
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = KeysStore(environment: .init(api: api, vault: MemoryKeyVault(), directory: folder, serverKey: nil))
        let name = try await store.recoveryRecordName()
        XCTAssertEqual(name, "anna@example.org (recovery code)")
    }

    /// The system answers «cancelled» both for a closed sheet and for nothing to show; only the second is said.
    func testNothingToPickIsToldFromAClosedSheet() {
        XCTAssertEqual(PasswordsFailure.closed(after: 0.02), .nothing)
        XCTAssertEqual(PasswordsFailure.closed(after: 2), .cancelled)
    }

    // MARK: The password's field

    func testWhatCountsAsACodeInAPasswordsField() throws {
        for shown in [code, code.lowercased(), code.replacingOccurrences(of: "-", with: " "), code.replacingOccurrences(of: "-", with: ""), " \(code)\n", qr, qr.lowercased()] {
            XCTAssertTrue(RecoveryCodeGuard.isCode(shown), shown)
        }
        for _ in 0..<20 { XCTAssertTrue(RecoveryCodeGuard.isCode(try recoveryCodeGenerate())) }
    }

    /// 32 letters in a row with small ones may be a real password of that length: refused, its owner could not sign in.
    func testARealPasswordIsNotTakenForACode() {
        for password in ["", "password", "correct-horse-battery-staple", "aaasea2eawdaqcakbjfs2djqb6jbcesv", "Aaasea2eawdaqcakbjfs2djqb6jbcesv",
                         "AAASEA2EAWDAQCAKBJFS2DJQB6JBCES0", "AAASEA2E-AWDAQCAK-BJFS2DJQ-B6JBCESV", "AAAS-EA2E-AWDA-QCAK", "ZEYTRECOVERY1-x"] {
            XCTAssertFalse(RecoveryCodeGuard.isCode(password), password)
        }
    }

    /// Every request with a password, signing in and signed in: refused before anything is sent, and said as it is.
    func testACodeInAPasswordsFieldNeverLeavesTheDevice() async throws {
        let wire = Wire(), client = client(wire), code = code
        let offer = (id: Data(repeating: 1, count: 16), request: Data(repeating: 2, count: 64))
        func body(_ value: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: value)) ?? Data() }
        let attempts: [(String, () async throws -> Void)] = [
            ("sign in", { _ = try await client.login(email: "anna@example.org", password: code, link: offer, confirm: true) }),
            ("sign in, before approval", { _ = try await client.login(email: "anna@example.org", password: code) }),
            ("the university", { _ = try await client.login("login", password: code) }),
            ("sign up", { _ = try await client.startRegistration(name: "Anna", email: "anna@example.org", password: code) }),
            ("reset", { _ = try await client.confirmReset(state: "state", code: "123456", password: code) }),
            ("current password", { _ = try await client.post("/account/password", body: body(["current_password": code, "new_password": "another one"])) }),
            ("new password", { _ = try await client.post("/account/password", body: body(["current_password": "the old one", "new_password": code])) }),
            ("a new key", { _ = try await client.send("POST", "/keys/account/replace/start", body: body(["password": code])) }),
            ("a new email", { _ = try await client.post("/account/email", body: body(["email": "anna@example.net", "password": code])) }),
            ("a stolen device's switch", { _ = try await client.send("POST", "/keys/account/replace/switch", body: body(["state": "s", "code": "123456", "password": code])) }),
        ]
        for (name, attempt) in attempts {
            do {
                try await attempt()
                XCTFail("\(name): sent")
            } catch let error as ApiError {
                XCTAssertEqual(error.reason, RecoveryCodeGuard.reason, name)
                XCTAssertEqual(error.message, Strings.RecoveryCode.notAPassword, name)
            }
        }
        XCTAssertEqual(wire.paths, [])
        // An ordinary password goes as before.
        _ = try await client.login(email: "anna@example.org", password: "an ordinary password")
        XCTAssertEqual(wire.paths.first, "/auth/password")
    }

    /// What is not a password is not looked at: the code's own requests carry no code, and a message may hold anything.
    func testOtherRequestsAreLeftAlone() throws {
        XCTAssertNoThrow(try RecoveryCodeGuard.check(nil))
        XCTAssertNoThrow(try RecoveryCodeGuard.check(Data("password".utf8)))
        XCTAssertNoThrow(try RecoveryCodeGuard.check(try JSONSerialization.data(withJSONObject: ["name": code, "note": "password"])))
        XCTAssertNoThrow(try RecoveryCodeGuard.check(try JSONSerialization.data(withJSONObject: ["password": NSNull(), "has_password": true])))
    }

    // MARK: Other scanners

    @MainActor func testEveryRefusalSaysWhatItWas() {
        XCTAssertNil(RecoveryQR.refusal(RecoveryQR.read(qr)))
        let said = ["ZEYTLINK2-AAAA", "ZEYTSAFE1-AAAA", "ZEYTRECOVERY2-AAAA", "ZEYTRECOVERY1-AAAA", "https://example.org"].map { RecoveryQR.refusal(RecoveryQR.read($0)) }
        XCTAssertEqual(said, [Strings.RecoveryCode.qrIsSignIn, Strings.RecoveryCode.qrIsSafety, Strings.RecoveryCode.qrIsNewer, Strings.RecoveryCode.qrIsDamaged,
                              Strings.RecoveryCode.qrIsOther])
        // A mini app's scanner keeps all of ours to itself, also one it cannot read.
        for ours in [qr, "ZEYTRECOVERY2-AAAA", "ZEYTRECOVERY1-AAAA"] { XCTAssertTrue(RecoveryQR.isRecovery(ours), ours) }
        for other in ["ZEYTLINK2-AAAA", "ZEYTSAFE1-AAAA", code, "https://example.org"] { XCTAssertFalse(RecoveryQR.isRecovery(other), other) }
    }
}
