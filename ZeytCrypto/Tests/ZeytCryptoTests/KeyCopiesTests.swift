import CryptoKit
import XCTest
@testable import ZeytCrypto

/// The copy of content keys through the boundary: the address vector of
/// libzeyt/crates/keys, and an account that loses its only device and gets its notes back with the recovery code.
final class KeyCopiesTests: XCTestCase {
    private var dir: URL!
    private let storageKey = Data(repeating: 0x5a, count: 32)
    private let serverKey = Data(repeating: 0x42, count: 32)
    /// SHA-256 of Bob's address (`ADDRESS_SHA256` in libzeyt/crates/keys/src/copy.rs): format 2, its X-Wing copy key
    /// is 1216 bytes.
    private let addressSha256 = "30a1e4220f9af4d6ab241f46030a42b01366bb9b52f8e92887674d2a558f5c62"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-copies-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func device(_ account: AccountKey, _ number: UInt8) throws -> MlsDevice {
        let signer = try MlsSigner.generate()
        let cert = try account.issueCert(accountId: "me", accountKeyVersion: 1, deviceId: Data(repeating: number, count: 16),
                                         signatureKey: try signer.publicKey(), kind: .full, createdAt: 0)
        return try MlsDevice.create(path: dir.appendingPathComponent("\(number).db").path, storageKey: storageKey, signer: signer,
                                    cert: cert, serverKey: serverKey)
    }

    private func seal(_ group: MlsGroup, _ id: String, _ text: String) throws -> Data {
        try group.sealRecord(kind: .message, conversationId: 1, entryId: Data(id.utf8), content: Data(text.utf8)).block
    }

    private func open(_ group: MlsGroup, _ id: String, _ block: Data) throws -> Data {
        try group.openRecord(kind: .message, conversationId: 1, entryId: Data(id.utf8), author: "me", recordedAt: 1, block: block).content
    }

    func testTheAddressIsTheOneRustMakes() throws {
        let bob = try AccountKey.fromSeed(seed: Data(repeating: 2, count: 32))
        let address = try bob.copyAddress(accountId: "bob", accountKeyVersion: 1)
        XCTAssertEqual(address.count, 1321)
        XCTAssertEqual(SHA256.hash(data: address).map { String(format: "%02x", $0) }.joined(), addressSha256)
    }

    func testTheRecoveryCodeBringsTheNotesBack() throws {
        let account = try AccountKey.generate()
        let start = try mlsGroupCreateOwn(device: try device(account, 1), groupId: Data("own".utf8),
                                          me: RosterEntryValue(accountId: "me", accountKeyVersion: 1, accountKey: try account.publicKey(), role: .owner))
        let mine = try account.copyAddress(accountId: "me", accountKeyVersion: 1)
        var kept = try start.group.keyCopies(addresses: [mine], after: 0).map(\.sealed)
        let first = try seal(start.group, "n1", "первая")
        // A new version: its copy is taken while the change is pending, and goes to the server with the commit.
        let out = try start.group.rotate()
        let made = try start.group.keyCopies(addresses: [mine], after: try start.group.ringVersion())
        XCTAssertEqual(made.map(\.ringVersion), [2])
        kept += made.map(\.sealed)
        try start.group.confirm()
        let second = try seal(start.group, "n2", "вторая")

        // Only the recovery code is left.
        let code = try recoveryCodeGenerate()
        let backup = try backupSeal(code: code, accountId: "me", accountKeyVersion: 1, account: account, verified: [])
        let restored = try backupRestore(code: code, backup: backup, accountId: "me").account
        let joined = try mlsGroupJoinExternal(device: try device(restored, 2), groupInfo: out.groupInfo)

        // Without the last version it reads what it can and says what is missing.
        let partly = try joined.group.restoreRing(account: restored, copies: [kept[0]], newest: 2)
        XCTAssertFalse(partly.whole)
        XCTAssertEqual(partly.missing, [2])
        XCTAssertEqual(try open(joined.group, "n1", first), Data("первая".utf8))
        XCTAssertThrowsError(try open(joined.group, "n2", second))

        let whole = try joined.group.restoreRing(account: restored, copies: kept + [Data("garbage".utf8)], newest: 2)
        XCTAssertEqual(whole, RestoredValue(whole: true, versions: [1, 2], missing: [], conflicting: [], refused: 1, later: 0))
        XCTAssertEqual(try open(joined.group, "n2", second), Data("вторая".utf8))

        // Nothing is written before a new version.
        XCTAssertThrowsError(try seal(joined.group, "n3", "третья")) { error in
            guard case GroupError.NotNow = error else { return XCTFail("\(error)") }
        }
        _ = try joined.group.rotate()
        try joined.group.confirm()
        XCTAssertEqual(try open(joined.group, "n3", try seal(joined.group, "n3", "третья")), Data("третья".utf8))
    }
}
