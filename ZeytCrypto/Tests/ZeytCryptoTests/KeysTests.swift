import XCTest
@testable import ZeytCrypto

/// Account and device keys through the boundary: the same vectors as
/// libzeyt/crates/keys/tests/keys.rs, a new device linked by QR and by code, a backup restored by its code.
final class KeysTests: XCTestCase {
    private let account = "acc_0123456789abcdefghijklmnopqrstu"
    private let certVector = "01236163635f303132333435363738396162636465666768696a6b6c6d6e6f70717273747500000001d04ab232742bb4ab3a1368bd4615e4e6d0224ab71a016baf8520a332c97787370707070707070707070707070707070709090909090909090909090909090909090909090909090909090909090909090100000000006b09bbc0c38866946d2d865575b28ea670b22ef7ba47952c8f7428c5229162f564b63a3458cd8f65e531a2ae12042404bc7a6658fc7d65bc7ce1f04e888053524060220d"

    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    func testTheVectorsMatchRust() throws {
        let alice = try AccountKey.fromSeed(seed: Data(repeating: 0x11, count: 32))
        let bob = try AccountKey.fromSeed(seed: Data(repeating: 0x22, count: 32))
        let cert = try alice.issueCert(accountId: account, accountKeyVersion: 1, deviceId: Data(repeating: 7, count: 16),
                                       signatureKey: Data(repeating: 9, count: 32), kind: .full, createdAt: 1_795_800_000)
        XCTAssertEqual(hex(cert), certVector)
        let number = try safetyNumber(myId: "alice", myKey: alice.publicKey(), theirId: "bob", theirKey: bob.publicKey())
        XCTAssertEqual(number.digits, "624593921209926005812379114066039398323028818496617620009759")
        XCTAssertTrue(try safetyNumberMatches(myId: "bob", myKey: bob.publicKey(), theirId: "alice", theirKey: alice.publicKey(), scanned: number.qr))
        XCTAssertTrue(try safetyNumberMatchesText(myId: "bob", myKey: bob.publicKey(), theirId: "alice", theirKey: alice.publicKey(), scanned: number.qrText))
    }

    func testACertificateOfAnotherKeyDoesNotPass() throws {
        let mine = try AccountKey.generate(), server = try AccountKey.generate()
        let forged = try server.issueCert(accountId: account, accountKeyVersion: 1, deviceId: Data(count: 16),
                                          signatureKey: Data(count: 32), kind: .web, createdAt: 1)
        XCTAssertEqual(try deviceCertRead(cert: forged).kind, .web)
        XCTAssertThrowsError(try deviceCertCheck(cert: forged, accountId: account, pinnedKey: mine.publicKey())) { error in
            guard case KeysError.Mismatch = error else { return XCTFail("\(error)") }
        }
    }

    func testANewPhoneLinksByQrAndByCode() throws {
        let old = try AccountKey.generate()
        let offer = try LinkOffer(deviceId: Data(repeating: 1, count: 16), signatureKey: Data(repeating: 2, count: 32), kind: .full)
        XCTAssertTrue(offer.qrText().hasPrefix("ZEYTLINK2-"))
        XCTAssertEqual(try linkRequestKind(request: offer.request()), .full)
        XCTAssertEqual(try linkQrId(qrText: offer.qrText()), offer.linkId())
        XCTAssertThrowsError(try linkQrId(qrText: "ZEYTLINK2-nonsense"))
        let grant = try linkApprove(qrText: offer.qrText(), request: offer.request(), account: old, accountId: account, accountKeyVersion: 1, now: 100)
        let linked = try offer.accept(sealed: grant, accountId: account)
        XCTAssertEqual(try linked.account?.publicKey(), try old.publicKey())
        XCTAssertEqual(try deviceCertCheck(cert: linked.cert, accountId: account, pinnedKey: old.publicKey()).deviceId, Data(repeating: 1, count: 16))

        let code = try linkCode()
        let approver = try LinkCodeExchange(code: code, sessionId: Data("s".utf8), side: .approver)
        let newDevice = try LinkCodeExchange(code: code, sessionId: Data("s".utf8), side: .newDevice)
        let oldKey = try approver.finish(peer: newDevice.message()), newKey = try newDevice.finish(peer: approver.message())
        XCTAssertEqual(try oldKey.openQr(sealed: newKey.sealQr(offer: offer)), offer.qrText())
        XCTAssertThrowsError(try approver.finish(peer: newDevice.message()))
    }

    func testABackupComesBackWithItsCodeOnly() throws {
        let key = try AccountKey.generate()
        let code = try recoveryCodeGenerate()
        let bob = VerifiedPerson(accountId: "acc_bob", accountKey: try AccountKey.generate().publicKey())
        let backup = try backupSeal(code: code, accountId: account, accountKeyVersion: 2, account: key, verified: [bob])
        let restored = try backupRestore(code: code.lowercased(), backup: backup, accountId: account)
        XCTAssertEqual(try restored.account.publicKey(), try key.publicKey())
        XCTAssertEqual(restored.accountKeyVersion, 2)
        XCTAssertEqual(restored.verified, [bob])
        XCTAssertThrowsError(try backupRestore(code: try recoveryCodeGenerate(), backup: backup, accountId: account)) { error in
            guard case KeysError.BadCode = error else { return XCTFail("\(error)") }
        }
    }
}
