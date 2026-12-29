import XCTest
@testable import ZeytCrypto

/// MLS groups through the boundary: two people's devices on real SQLCipher files,
/// a folder they share, content sealed on one and opened on the other, and a device that comes back after a restart.
final class GroupsTests: XCTestCase {
    private var dir: URL!
    private let storageKey = Data(repeating: 0x5a, count: 32)
    private let serverKey = Data(repeating: 0x42, count: 32)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-groups-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func device(_ account: AccountKey, _ id: String, _ number: UInt8) throws -> (MlsDevice, String) {
        let signer = try MlsSigner.generate()
        let cert = try account.issueCert(accountId: id, accountKeyVersion: 1, deviceId: Data(repeating: number, count: 16),
                                         signatureKey: try signer.publicKey(), kind: .full, createdAt: 0)
        let path = dir.appendingPathComponent("\(id)-\(number).db").path
        return (try MlsDevice.create(path: path, storageKey: storageKey, signer: signer, cert: cert, serverKey: serverKey), path)
    }

    func testTwoPeopleShareAFolderAndAPhoneComesBackAfterARestart() throws {
        let aliceKey = try AccountKey.generate(), bobKey = try AccountKey.generate()
        let (alice, _) = try device(aliceKey, "alice", 1)
        let (bob, bobPath) = try device(bobKey, "bob", 2)

        let start = try mlsGroupCreate(device: alice, groupId: Data("folder".utf8),
                                       owner: RosterEntryValue(accountId: "alice", accountKeyVersion: 1, accountKey: try aliceKey.publicKey(), role: .owner))
        let out = try start.group.addPeople(
            people: [RosterEntryValue(accountId: "bob", accountKeyVersion: 1, accountKey: try bobKey.publicKey(), role: .member)],
            keyPackages: [try bob.keyPackage(lastResort: false)])
        try start.group.confirm()
        let bobGroup = try mlsGroupJoinWelcome(device: bob, welcome: try XCTUnwrap(out.welcome), ring: out.ring)
        XCTAssertEqual(try bobGroup.roster().accounts.map(\.accountId), ["alice", "bob"])

        let sealed = try start.group.sealContent(entryId: Data("e1".utf8), plaintext: Data("contract.pdf".utf8))
        XCTAssertEqual(try bobGroup.openContent(entryId: Data("e1".utf8), version: sealed.version, sealed: sealed.sealed), Data("contract.pdf".utf8))

        // A member cannot add people: refused before anything leaves the phone.
        XCTAssertThrowsError(try bobGroup.addPeople(people: [], keyPackages: [])) { error in
            guard case GroupError.Refused = error else { return XCTFail("\(error)") }
        }

        // The app is killed and started again: the device and its group come back from the database.
        let reopened = try MlsDevice.open(path: bobPath, storageKey: storageKey)
        XCTAssertEqual(try reopened.groups(), [Data("folder".utf8)])
        let again = try mlsGroupLoad(device: reopened, groupId: Data("folder".utf8))
        XCTAssertEqual(try again.openContent(entryId: Data("e1".utf8), version: sealed.version, sealed: sealed.sealed), Data("contract.pdf".utf8))
        XCTAssertThrowsError(try MlsDevice.open(path: bobPath, storageKey: Data(repeating: 1, count: 32))) { error in
            guard case GroupError.WrongStorageKey = error else { return XCTFail("\(error)") }
        }
    }
}
