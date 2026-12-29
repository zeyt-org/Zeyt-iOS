import XCTest
@testable import ZeytCrypto

/// A call's MLS group through the boundary: three devices and a stand-in for the calls
/// service agree on every sender's frame key and on the emoji; a device that is not admitted gets no keys.
final class CallGroupsTests: XCTestCase {
    private let seed = Data(repeating: 0x42, count: 32)

    func testThreeDevicesShareKeysAndEmoji() throws {
        let service = try CallMlsStandIn(seed: seed)
        let make = { (identity: String) in
            try CallGroup(callId: "c1", generation: 0, identity: identity, externalSender: service.publicKey())
        }
        let anna = try make("101:a"), boris = try make("102:b"), vera = try make("103:c")
        XCTAssertEqual(try anna.keyPackage(), try anna.keyPackage())
        _ = try anna.create()
        XCTAssertEqual(callGroupId(callId: "c1", generation: 0).count, 16)

        let proposals = [try service.proposeAdd(group: anna, keyPackage: try boris.keyPackage()),
                         try service.proposeAdd(group: anna, keyPackage: try vera.keyPackage())]
        let commit = try XCTUnwrap(try anna.commit(epoch: 0, proposals: proposals, admission: .room))
        let applied = try anna.apply(epoch: 0, commit: commit.commit, admission: .room)
        XCTAssertEqual(applied.epoch, 1)
        XCTAssertEqual(applied.added, ["102:b", "103:c"])
        let tree = try service.ratchetTree(group: anna)
        let welcome = try XCTUnwrap(commit.welcome)
        XCTAssertEqual(try boris.join(welcome: welcome, ratchetTree: tree), 1)
        XCTAssertEqual(try vera.join(welcome: welcome, ratchetTree: tree), 1)

        for group in [boris, vera] {
            XCTAssertEqual(try group.members(), try anna.members())
            XCTAssertEqual(try group.emoji(), try anna.emoji())
            XCTAssertEqual(try group.keyIndex(), 9)
            for member in try anna.members() {
                XCTAssertEqual(try group.frameKey(identity: member), try anna.frameKey(identity: member))
            }
        }
        // A newcomer's update of its path (step 4a): every key changes, everyone agrees again.
        let before = try anna.frameKey(identity: "101:a")
        let update = try vera.update(epoch: 1, proposals: [], admission: .room)
        for group in [anna, boris, vera] {
            let applied = try group.apply(epoch: 1, commit: update.commit, admission: .room)
            XCTAssertEqual(applied.epoch, 2)
        }
        XCTAssertNotEqual(try anna.frameKey(identity: "101:a"), before)
        XCTAssertEqual(try boris.frameKey(identity: "101:a"), try anna.frameKey(identity: "101:a"))
        XCTAssertEqual(try vera.emoji(), try anna.emoji())
        XCTAssertEqual(try anna.emoji().count, 4)
        XCTAssertEqual(try anna.frameKey(identity: "101:a").count, 32)

        // A party's roster travels inside the group.
        let roster = try anna.sealRoster(version: 2, users: ["102", "101"])
        let opened = try boris.openRoster(message: roster)
        XCTAssertEqual(opened.sender, "101:a")
        XCTAssertEqual(opened.version, 2)
        XCTAssertEqual(opened.users, ["101", "102"])

        // A device of someone not admitted: an honest device leaves it out, and refuses a commit that brings it in.
        let stranger = try make("104:x")
        let add = try service.proposeAdd(group: boris, keyPackage: try stranger.keyPackage())
        let admitted = CallAdmission.people(users: ["101", "102", "103"])
        XCTAssertNil(try boris.commit(epoch: 2, proposals: [add], admission: admitted))
        let forced = try XCTUnwrap(try vera.commit(epoch: 2, proposals: [add], admission: .room))
        XCTAssertThrowsError(try anna.apply(epoch: 2, commit: forced.commit, admission: admitted)) { error in
            guard case let CallMlsError.NotAdmitted(_, identities) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(identities, ["104:x"])
        }
        XCTAssertEqual(try anna.epoch(), 2)
        XCTAssertThrowsError(try anna.apply(epoch: 0, commit: commit.commit, admission: .room)) { error in
            guard case CallMlsError.StaleEpoch = error else { return XCTFail("\(error)") }
        }
    }

    /// The pairwise mode flag opens for its recipient from its sender only.
    func testAModeFlagOpensOnlyForItsRecipient() throws {
        let anna = try CallKeys(callId: "c1", identity: "1:a")
        let boris = try CallKeys(callId: "c1", identity: "2:b")
        let flag = try anna.sealModeFor(recipient: "2:b", peer: try boris.publicKey())
        XCTAssertTrue(try boris.openModeFrom(sealed: flag, sender: "1:a", peer: try anna.publicKey()))
        XCTAssertFalse(try boris.openModeFrom(sealed: flag, sender: "3:e", peer: try anna.publicKey()))
        XCTAssertFalse(try anna.openModeFrom(sealed: flag, sender: "2:b", peer: try boris.publicKey()))
    }
}
