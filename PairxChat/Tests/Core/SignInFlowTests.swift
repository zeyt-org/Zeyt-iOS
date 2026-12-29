import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// Signing in with approval: one action opens the account and
/// the keys. The relay is faked; the keys are the real libzeyt's, sealed the way an approving phone seals them.
@MainActor final class SignInFlowTests: XCTestCase {
    private actor Store: AuthTokenStore {
        var token: String?
        func get() -> String? { token }
        func set(_ value: String) { token = value }
        func clear() { token = nil }
    }
    /// What the fake relay saw and what it answers next.
    private actor Relay {
        var requests: [String: Data] = [:]
        var answers: [[String: Any]] = []
        var paths: [String] = []
        /// The approving device's side of a code: its round and SPAKE2 message, and the new device's answer.
        var code: [String: Any] = ["success": true, "round": 0]
        var answer: [String: Any]?
        /// The copy of the account key the service keeps under the recovery code.
        var backup = Data()
        func keep(_ sealed: Data) { backup = sealed }
        func saw(_ path: String, _ body: [String: Any]) {
            paths.append(path)
            if let id = body["id"] as? String, let request = (body["request"] as? String).flatMap({ Data(base64Encoded: $0) }) { requests[id] = request }
            if let link = body["link"] as? [String: Any], let id = link["id"] as? String,
               let request = (link["request"] as? String).flatMap({ Data(base64Encoded: $0) }) { requests[id] = request }
        }
        func answer(_ value: [String: Any]) { answers.append(value) }
        func show(round: Int, message: Data) { code = ["success": true, "round": round, "message": message.base64EncodedString()] }
        func answered(_ body: [String: Any]) { answer = body }
        func next() -> [String: Any] { answers.isEmpty ? ["status": "waiting"] : answers.removeFirst() }
    }

    private func client(_ store: Store, _ relay: Relay, password: [String: Any] = [:]) -> AuthClient {
        AuthClient(base: "https://example.invalid", storage: store, transport: { request in
            let path = request.url?.path ?? ""
            let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            await relay.saw(path, body)
            let reply: [String: Any]
            if path.hasSuffix("/auth/approval") { reply = ["success": true, "poll": "secret", "expires_in": 120] }
            else if path.hasSuffix("/auth/password") { reply = password }
            else if path.hasSuffix("/auth/approval/poll") { reply = await relay.next() }
            else if path.hasSuffix("/auth/approval/code") { reply = await relay.code }
            else if path.hasSuffix("/auth/approval/backup") { reply = ["success": true, "backup": await relay.backup.base64EncodedString()] }
            else if path.hasSuffix("/auth/approval/code/answer") { await relay.answered(body); reply = ["success": true] }
            else { reply = ["success": true, "user": ["id": "account-1", "full_name": "Аня"]] }
            return (try JSONSerialization.data(withJSONObject: reply), 200)
        })
    }

    private func until(_ condition: @escaping () -> Bool) async {
        for _ in 0..<400 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    override func tearDown() { KeysStore.signedIn = nil }

    func testAScannedQRSignsInWithTheKeysInOneStep() async throws {
        let store = Store(), relay = Relay()
        var signedIn: AuthUser?
        let flow = SignInFlow.qr(client: client(store, relay)) { signedIn = $0 }
        flow.pause = { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        await until { if case .showing = flow.stage { return true }; return false }
        guard case .showing(let qr) = flow.stage else { return XCTFail("no QR: \(flow.stage)") }

        // The phone scans it and seals the account key to the key the QR named.
        let account = try AccountKey.generate()
        let id = KeysAPI.hex(try linkQrId(qrText: qr))
        let seen = await relay.requests[id]
        let request = try XCTUnwrap(seen)
        let grant = try linkApprove(qrText: qr, request: request, account: account, accountId: "account-1", accountKeyVersion: 1, now: 100)
        await relay.answer(["status": "approved", "access_token": "access", "refresh_token": "refresh", "token_type": "Bearer", "expires_in": 600,
                            "user": ["id": "account-1", "full_name": "Аня"], "grant": grant.base64EncodedString()])
        await until { signedIn != nil }

        XCTAssertEqual(signedIn, AuthUser(id: "account-1", fullName: "Аня"))
        let token = await store.token
        XCTAssertEqual(token, "refresh", "the session is the client's")
        let keys = try XCTUnwrap(KeysStore.signedIn, "the keys came with the sign-in")
        XCTAssertEqual(keys.account, "account-1")
        XCTAssertEqual(keys.key.publicKey(), account.publicKey())
        XCTAssertEqual(try deviceCertRead(cert: keys.cert).deviceId, keys.deviceID)
    }

    /// The recovery code in place of another device: a wrong one is told as a recovery code, not as a device's digits, and
    /// signs nobody in.
    func testAWrongRecoveryCodeIsToldAsOne() async throws {
        let store = Store(), relay = Relay()
        let account = try AccountKey.generate(), code = try recoveryCodeGenerate()
        await relay.keep(try backupSeal(code: code, accountId: "account-1", accountKeyVersion: 1, account: account, verified: []))
        let client = client(store, relay), offer = try SignInFlow.Offer.make(now: Date())
        let waiting = SignInWaiting(id: offer.link.id, poll: "secret", expires: Date().addingTimeInterval(600), account: "account-1", recovery: true)
        var signedIn: AuthUser?
        let flow = SignInFlow.password(client: client, email: "a@example.org", offer: offer, waiting: waiting, keep: { _ in }) { signedIn = $0 }
        flow.pause = { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        flow.chooseRecovery()
        await flow.recover(code: try recoveryCodeGenerate())
        XCTAssertEqual(flow.notice, Strings.Keys.wrongRecoveryCode)
        XCTAssertNil(KeysStore.signedIn)
        XCTAssertNil(signedIn)
        let early = await relay.paths.contains { $0.hasSuffix("/auth/approval/recover") }
        XCTAssertFalse(early, "nothing is asked with a code that opened nothing")
        flow.cancel()
    }

    func testAfterThePasswordADenialEndsTheSignIn() async throws {
        let store = Store(), relay = Relay()
        let password: [String: Any] = ["success": true, "approval": ["id": "", "account": "account-1", "poll": "secret", "expires_in": 600, "recovery": true]]
        let client = client(store, relay, password: password)
        let offer = try SignInFlow.Offer.make(now: Date())
        guard case .approval(let waiting) = try await client.login(email: "a@example.org", password: "correct horse", link: offer.link) else {
            return XCTFail("no approval asked")
        }
        XCTAssertEqual(waiting.account, "account-1")
        XCTAssertTrue(waiting.recovery)
        let sent = await relay.requests[KeysAPI.hex(offer.link.id)]
        XCTAssertEqual(sent, offer.link.request, "the key request went with the password")

        var kept: [SignInWaiting?] = []
        var signedIn = false
        let flow = SignInFlow.password(client: client, email: "a@example.org", offer: offer, waiting: waiting, keep: { kept.append($0) }) { _ in signedIn = true }
        flow.pause = { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(flow.stage, .code(sent: false), "the waiting screen takes the code the approving device shows")
        let sentPassword = await relay.paths.contains("/auth/password")
        XCTAssertTrue(sentPassword)
        flow.chooseQR()
        XCTAssertEqual(flow.stage, .showing(qr: offer.offer.qrText()), "an older build's phone scans the QR from the other ways")
        flow.backToCode()
        XCTAssertTrue(flow.recoveryOffered)
        await relay.answer(["status": "waiting"])
        await relay.answer(["status": "denied"])
        await until { flow.stage == .denied }
        XCTAssertEqual(flow.stage, .denied)
        XCTAssertFalse(signedIn)
        XCTAssertEqual(kept.last ?? nil, nil)
        let token = await store.token
        XCTAssertNil(token, "nothing is signed in")
    }

    func testSevenDaysAreKeptAndTheirEndSignsInWithoutKeys() async throws {
        let store = Store(), relay = Relay()
        let waiting = SignInWaiting(id: Data(repeating: 7, count: 16), poll: "secret", expires: Date().addingTimeInterval(600), account: "account-1", recovery: false)
        let until = Date().addingTimeInterval(7 * 86_400)
        await relay.answer(["status": "waiting", "wait_ends_at": until.timeIntervalSince1970])
        var kept: SignInWaiting?
        var signedIn: AuthUser?
        let flow = SignInFlow.resume(client: client(store, relay), waiting: waiting, keep: { kept = $0 }) { signedIn = $0 }
        flow.pause = { _ in try await Task.sleep(nanoseconds: 5_000_000) }
        await self.until { kept != nil }
        XCTAssertEqual(kept?.expires.timeIntervalSince1970 ?? 0, until.timeIntervalSince1970, accuracy: 1)
        await relay.answer(["status": "approved", "access_token": "access", "refresh_token": "refresh", "token_type": "Bearer", "expires_in": 600,
                            "user": ["id": "account-1", "full_name": "Аня"], "grant": NSNull()])
        await self.until { signedIn != nil }
        XCTAssertEqual(signedIn?.id, "account-1")
        XCTAssertNil(KeysStore.signedIn, "no keys after the wait: a new account key is made")
        XCTAssertNil(kept, "the wait is forgotten once signed in")
    }

    func testTheCodeFromTheApprovingDeviceCarriesTheQRAndAWrongOneAsksForTheNext() async throws {
        let store = Store(), relay = Relay()
        let password: [String: Any] = ["success": true, "approval": ["id": "", "account": "account-1", "poll": "secret", "expires_in": 600, "recovery": false]]
        let client = client(store, relay, password: password)
        let offer = try SignInFlow.Offer.make(now: Date())
        guard case .approval(let waiting) = try await client.login(email: "a@example.org", password: "correct horse", link: offer.link) else {
            return XCTFail("no approval asked")
        }
        var signedIn: AuthUser?
        let flow = SignInFlow.password(client: client, email: "a@example.org", offer: offer, waiting: waiting, keep: { _ in }) { signedIn = $0 }
        flow.pause = { _ in try await Task.sleep(nanoseconds: 5_000_000) }

        // Typed before any device showed a code: said so, nothing sent.
        let early = await flow.enterCode("123456")
        XCTAssertFalse(early)
        XCTAssertEqual(flow.notice, Strings.Auth.approvalCodeNotShown)
        let nothing = await relay.answer
        XCTAssertNil(nothing)

        // Round 1: the phone shows a code, a wrong one is typed.
        let code = try signInCode()
        XCTAssertEqual(code.count, 6)
        let approver = try LinkCodeExchange(code: code, sessionId: offer.link.id, side: .approver)
        await relay.show(round: 1, message: approver.message())
        let wrong = code == "000000" ? "000001" : "000000"
        let wentWrong = await flow.enterCode(wrong)
        XCTAssertTrue(wentWrong)
        XCTAssertEqual(flow.stage, .code(sent: true))
        let firstSeen = await relay.answer
        let first = try XCTUnwrap(firstSeen)
        XCTAssertEqual(first["round"] as? Int, 1)
        let firstKey = try approver.finish(peer: try XCTUnwrap((first["message"] as? String).flatMap { Data(base64Encoded: $0) }))
        XCTAssertThrowsError(try firstKey.openQr(sealed: try XCTUnwrap((first["sealed"] as? String).flatMap { Data(base64Encoded: $0) })))

        // The phone shows a new code: this device hears the first did not match.
        let next = try signInCode()
        let approver2 = try LinkCodeExchange(code: next, sessionId: offer.link.id, side: .approver)
        await relay.show(round: 2, message: approver2.message())
        await relay.answer(["status": "waiting", "code_round": 2])
        await until { flow.stage == .code(sent: false) }
        XCTAssertEqual(flow.notice, Strings.Auth.approvalCodeWrong)
        let wentRight = await flow.enterCode(next)
        XCTAssertTrue(wentRight)
        let secondSeen = await relay.answer
        let second = try XCTUnwrap(secondSeen)
        XCTAssertEqual(second["round"] as? Int, 2)
        let key = try approver2.finish(peer: try XCTUnwrap((second["message"] as? String).flatMap { Data(base64Encoded: $0) }))
        let qr = try key.openQr(sealed: try XCTUnwrap((second["sealed"] as? String).flatMap { Data(base64Encoded: $0) }))
        XCTAssertEqual(qr, offer.offer.qrText(), "the code carried this device's QR")

        // From there as after a scan: the keys sealed to it.
        let account = try AccountKey.generate()
        let grant = try linkApprove(qrText: qr, request: offer.link.request, account: account, accountId: "account-1", accountKeyVersion: 1, now: 100)
        await relay.answer(["status": "approved", "access_token": "access", "refresh_token": "refresh", "token_type": "Bearer", "expires_in": 600,
                            "user": ["id": "account-1", "full_name": "Аня"], "grant": grant.base64EncodedString()])
        await until { signedIn != nil }
        XCTAssertEqual(KeysStore.signedIn?.key.publicKey(), account.publicKey())
    }
}
