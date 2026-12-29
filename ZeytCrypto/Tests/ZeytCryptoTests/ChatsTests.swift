import XCTest
@testable import ZeytCrypto

/// Personal chats through the boundary: the vector of libzeyt/crates/content, a chat of
/// two people on real SQLCipher files, records sealed on one device and opened on the other, and what is refused.
final class ChatsTests: XCTestCase {
    private var dir: URL!
    private let storageKey = Data(repeating: 0x5a, count: 32)
    private let serverKey = Data(repeating: 0x42, count: 32)
    private let noticeVector = "0100000003434343434343434343434343aeb723d9df467032a3755d2cbc8e2cf8a4b8a8edac481e18ca027a09dc59e633dcad3fab3f67c60b831791270377b4c846acf8f88d537d45ef27ccea5bdc110925c496fc141a19492bfa3f3674c58ce1e4a8b52407b1216fa0793a3c1ac5c3d56cefbde0ec3dd03e7fd2868bb075581dd9e6b60a45d37eb2f0a9229e907d15119ce1e6fcb2772ec1aed952eafb0b3dd2240fc1f0e78b937bffa158fbddd82c0e33e46dd9efdf8937e2751140c57214be58f50e07745472a06d4596536f68c81a86acfe38ecf196db744dde4f7e61bb5ef2ea4ea665424496622b605a0ea46ae09653a08f3d9bcec1a33edbfddb6db1df17dc1db1159d6f9ec6d94db59e529ee17dcba4f8d2c7b406af60b04b190449da8cdada42c6bebd9224dde236eaf49db701a76d5834d7191af42d6553884947f87fcf099184c7fea8846f8ba1b26eabebc0a2d15442b82cef0e918c37ca4f8b5c328bf0c36ff028b647c2fa45e2535654b3f57cafaa7521e7473662b155ef9b468588db7bf39ca8c8a7b5993f6326c9051c8fef869776df4258574c2390e60023b9a90645a3528674af6bad0503a8cb0dc89036166fb362cffc8e62f0688f9f05e2346fa5d146d034abe2abb65563aa74b295d679be4e26d5ddeb8cae31f93c7bd87b05a8d72b4b2420e439806c005b7fffc8f13e212e4360d6a911ea20fc1bb6089d1e255c2605"
    private let noticeKey = "4759c4d03e75886758427f28cde41281187c038c4154d7434ee8f0942a1ab189"

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-chats-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func unhex(_ text: String) -> Data {
        var out = Data(), index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            out.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return out
    }

    private func device(_ account: AccountKey, _ id: String, _ number: UInt8) throws -> MlsDevice {
        let signer = try MlsSigner.generate()
        let cert = try account.issueCert(accountId: id, accountKeyVersion: 1, deviceId: Data(repeating: number, count: 16),
                                         signatureKey: try signer.publicKey(), kind: .full, createdAt: 0)
        let path = dir.appendingPathComponent("\(id)-\(number).db").path
        return try MlsDevice.create(path: path, storageKey: storageKey, signer: signer, cert: cert, serverKey: serverKey)
    }

    private func entry(_ id: String, _ key: AccountKey, _ role: RoleValue) throws -> RosterEntryValue {
        RosterEntryValue(accountId: id, accountKeyVersion: 1, accountKey: try key.publicKey(), role: role)
    }

    func testTheNoticeVectorOpensAsInRust() throws {
        let alice = try AccountKey.fromSeed(seed: Data(repeating: 1, count: 32))
        let other = try AccountKey.fromSeed(seed: Data(repeating: 2, count: 32))
        let open = { (keys: [Data], expectedVersion: UInt32, revoked: [RevokedDeviceValue]) in
            try recordNoticeOpen(noticeKey: self.unhex(self.noticeKey), expectedRingVersion: expectedVersion,
                                 groupId: Data("chat-generation-1".utf8), conversationId: 7_001,
                                 entryId: Data("0b8f3c0e-6f0a-4c56-9d1e-2f7a5c1d9e10".utf8), author: "alice", accountKeys: keys,
                                 revokedDevices: revoked, recordedAt: 2_000, block: self.unhex(self.noticeVector))
        }
        let opened = try open([try alice.publicKey()], 3, [RevokedDeviceValue(deviceId: Data(repeating: 2, count: 16), revokedAt: 1_000)])
        XCTAssertEqual(opened.content, unhex("0880909282e733a2010c") + Data("Привет".utf8))
        XCTAssertEqual(opened.ringVersion, 3)
        XCTAssertEqual(opened.deviceId, Data(repeating: 1, count: 16))
        // Not the key the chat pins for Alice, or a device revoked before the server recorded the message.
        for attempt in [
            { try open([try other.publicKey()], 3, []) },
            { try open([try alice.publicKey()], 3, [RevokedDeviceValue(deviceId: Data(repeating: 1, count: 16), revokedAt: 1_999)]) },
        ] {
            XCTAssertThrowsError(try attempt()) { error in
                guard case GroupError.Unverified = error else { return XCTFail("\(error)") }
            }
        }
        // Wrong expected ring version is refused before opening.
        XCTAssertThrowsError(try open([try alice.publicKey()], 2, [])) { error in
            guard case GroupError.Mismatch = error else { return XCTFail("\(error)") }
        }
    }

    func testTwoPeopleWriteInAPersonalChatAndNobodyElseJoins() throws {
        let aliceKey = try AccountKey.generate(), bobKey = try AccountKey.generate(), carolKey = try AccountKey.generate()
        let alice = try device(aliceKey, "alice", 1), bob = try device(bobKey, "bob", 2), carol = try device(carolKey, "carol", 3)

        let start = try mlsGroupCreateConversation(device: alice, groupId: Data("chat".utf8),
                                                   me: try entry("alice", aliceKey, .member), peer: try entry("bob", bobKey, .member))
        let out = try start.group.addDevices(keyPackages: [try bob.keyPackage(lastResort: false)])
        try start.group.confirm()
        let bobGroup = try mlsGroupJoinWelcome(device: bob, welcome: try XCTUnwrap(out.welcome), ring: out.ring)
        XCTAssertEqual(try bobGroup.roster().purpose, .conversation)

        let id = Data("5c0e7a52-1f3b-4a57-8f0e-0d3c1b2a9f44".utf8)
        let sealed = try start.group.sealRecord(kind: .message, conversationId: 42, entryId: id, content: Data("привет".utf8))
        let opened = try bobGroup.openRecord(kind: .message, conversationId: 42, entryId: id, author: "alice", recordedAt: 1_000, block: sealed.block)
        XCTAssertEqual(opened.content, Data("привет".utf8))
        XCTAssertEqual(opened.ringVersion, sealed.ringVersion)
        // Every short message is one size: the server sees the step, not the length.
        let longer = try start.group.sealRecord(kind: .message, conversationId: 42, entryId: id, content: Data(repeating: 7, count: 200))
        XCTAssertEqual(longer.block.count, sealed.block.count)

        // The server names another author, another chat or another kind of record.
        XCTAssertThrowsError(try bobGroup.openRecord(kind: .message, conversationId: 42, entryId: id, author: "bob", recordedAt: 1_000, block: sealed.block)) { error in
            guard case GroupError.Unverified = error else { return XCTFail("\(error)") }
        }
        for (kind, conversation) in [(RecordKindValue.message, Int64(43)), (.reaction, 42)] {
            XCTAssertThrowsError(try bobGroup.openRecord(kind: kind, conversationId: conversation, entryId: id, author: "alice", recordedAt: 1_000, block: sealed.block)) { error in
                guard case GroupError.Undecryptable = error else { return XCTFail("\(error)") }
            }
        }
        // A third person never joins a personal chat.
        XCTAssertThrowsError(try start.group.addPeople(people: [try entry("carol", carolKey, .member)], keyPackages: [try carol.keyPackage(lastResort: false)])) { error in
            guard case GroupError.Refused = error else { return XCTFail("\(error)") }
        }

        // The account's own group keeps drafts.
        let own = try mlsGroupCreateOwn(device: alice, groupId: Data("own".utf8), me: try entry("alice", aliceKey, .owner))
        let draftId = Data(repeating: 9, count: 16)
        let draft = try own.group.sealRecord(kind: .draft, conversationId: 42, entryId: draftId, content: Data("черновик".utf8))
        XCTAssertEqual(try own.group.openRecord(kind: .draft, conversationId: 42, entryId: draftId, author: "alice", recordedAt: 1_000, block: draft.block).content,
                       Data("черновик".utf8))
    }
}
