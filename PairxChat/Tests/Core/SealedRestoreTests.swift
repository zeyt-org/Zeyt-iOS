import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// The server's database came back from a copy, and the devices are ahead of it.
final class SealedRestoreTests: XCTestCase {
    private var dir: URL!
    private var stand: SealedStand!
    private var accounts: [String: AccountKey] = [:]
    private let chat: Int64 = 7001

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stand = SealedStand()
        stand.keepsCopies = true
        accounts = [:]
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    /// `keeps`: the device keeps the last changes of its groups.
    private func device(_ account: String, _ number: UInt8, keeps: Bool = true) async throws -> SealedChats {
        let changes = keeps ? SealedChanges(folder: dir.appendingPathComponent("changes-\(account)-\(number)"), storageKey: Data(repeating: 7, count: 32)) : nil
        let engine = try stand.engine(account, number, in: dir, keys: &accounts, changes: changes)
        await open(engine)
        return engine
    }
    private func open(_ engine: SealedChats) async { await engine.connected(copies: true, sync: true) }
    private func space(_ group: Data) throws -> SealedStand.Space { try XCTUnwrap(stand.lock.withLock { stand.spaces[group] }) }
    private func returns(_ name: String) -> Int { stand.lock.withLock { stand.asked[name]?.filter { $0 == "return" }.count ?? 0 } }

    /// `from` writes, and `to` reads it.
    private func pass(_ id: String, _ group: Data, from: SealedChats, _ author: String, to: SealedChats, _ reader: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let notes = author == reader
        let block = try await from.seal(.message, conversation: chat, group: group, peer: notes ? nil : reader, entry: Data(id.utf8), content: Data(id.utf8)).block
        let opened = try await to.open(.message, conversation: chat, group: group, peer: notes ? nil : author, entry: Data(id.utf8), author: author, recordedAt: 1, block: block)
        XCTAssertEqual(opened.content, Data(id.utf8), file: file, line: line)
    }

    /// A chat of Alice and Bob whose last two changes the server has forgotten; what it had before.
    private func forgotten(_ alice: SealedChats, _ bob: SealedChats, marked: Bool = true) async throws -> (group: Data, before: SealedStand.Space) {
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await open(bob)
        let copy = try space(group)
        try await alice.rotate(group: group)
        try await alice.rotate(group: group)
        await open(bob)
        let before = try space(group)
        stand.restore(group, to: copy, marked: marked)
        return (group, before)
    }

    func testADeviceGivesBackWhatTheServerForgot() async throws {
        let alice = try await device("alice", 1), bob = try await device("bob", 1)
        let (group, before) = try await forgotten(alice, bob)
        await open(alice)
        let now = try space(group)
        XCTAssertEqual(now.epoch, before.epoch)
        XCTAssertEqual(now.entries.map(\.message), before.entries.map(\.message))
        XCTAssertEqual(now.newest, before.newest)
        for account in ["alice", "bob"] { XCTAssertEqual(stand.kept(group, account), Array(1...before.newest)) }
        // Bob's device has them all, and nothing to give.
        await open(bob)
        XCTAssertEqual(returns("bob-1"), 0)
        // Both go on, and so does a device that comes in now.
        try await bob.rotate(group: group)
        await alice.heard(group: group)
        try await pass("m1", group, from: alice, "alice", to: bob, "bob")
        try await pass("m2", group, from: bob, "bob", to: alice, "alice")
        let tablet = try await device("bob", 2)
        _ = try await tablet.joined(group)
        await alice.heard(group: group)
        try await pass("m3", group, from: alice, "alice", to: tablet, "bob")
        XCTAssertEqual(returns("alice-1"), 1)
    }

    /// Whoever made the changes may be away: the other person's device has them too.
    func testWhoeverReadTheChangesGivesThemBackToo() async throws {
        let alice = try await device("alice", 1), bob = try await device("bob", 1)
        let (group, before) = try await forgotten(alice, bob)
        await open(bob)
        XCTAssertEqual(returns("bob-1"), 1)
        XCTAssertEqual(try space(group).epoch, before.epoch)
        await open(alice)
        XCTAssertEqual(returns("alice-1"), 0)
        try await pass("m1", group, from: alice, "alice", to: bob, "bob")
    }

    func testTheRequestOrItsAnswerIsLost() async throws {
        for fault in [SealedStand.Fault.lostRequest, .lostAnswer] {
            try tearDownWithError(); try setUpWithError()
            let alice = try await device("alice", 1), bob = try await device("bob", 1)
            let (group, before) = try await forgotten(alice, bob)
            stand.fail("alice-1", "return", fault)
            await open(alice)
            await open(alice)
            let now = try space(group)
            XCTAssertEqual(now.entries.map(\.message), before.entries.map(\.message))
            for account in ["alice", "bob"] { XCTAssertEqual(stand.kept(group, account), Array(1...before.newest)) }
            // It was no reason to begin the chat anew.
            let same = try await alice.writable(group, conversation: "7001", peer: "bob")
            XCTAssertEqual(same, group)
            try await pass("m1", group, from: alice, "alice", to: bob, "bob")
        }
    }

    /// The server says nothing of a restore: nothing is sent to it.
    func testWithoutTheMarkNothingIsGivenBack() async throws {
        let alice = try await device("alice", 1), bob = try await device("bob", 1)
        let (group, _) = try await forgotten(alice, bob, marked: false)
        let epoch = try space(group).epoch
        await open(alice)
        XCTAssertEqual(returns("alice-1"), 0)
        XCTAssertEqual(try space(group).epoch, epoch)
        let same = try await alice.writable(group, conversation: "7001", peer: "bob")
        XCTAssertEqual(same, group)
    }

    /// Nobody has the changes: the chat goes on in a new group of the same people, one for all of their devices.
    func testAPersonalChatNobodyCanGiveBackGoesOnAnew() async throws {
        let alice = try await device("alice", 1, keeps: false), bob = try await device("bob", 1, keeps: false)
        let (group, _) = try await forgotten(alice, bob)
        await open(alice); await open(bob)
        XCTAssertEqual(returns("alice-1") + returns("bob-1"), 0)
        // Not until something is written.
        XCTAssertEqual(stand.lock.withLock { stand.chats["7001"] }, group)
        let next = try await alice.writable(group, conversation: "7001", peer: "bob")
        XCTAssertNotEqual(next, group)
        XCTAssertEqual(stand.lock.withLock { stand.chats["7001"] }, next)
        // Bob's device had found the same, and began one too: the first stays.
        let theirs = try await bob.writable(group, conversation: "7001", peer: "alice")
        XCTAssertEqual(theirs, next)
        XCTAssertEqual(stand.lock.withLock { stand.generations["7001"] }, [group, next])
        await open(alice)
        try await pass("m1", next, from: alice, "alice", to: bob, "bob")
        try await pass("m2", next, from: bob, "bob", to: alice, "alice")
    }

    /// The server went on another way: what this device has is refused, and the chat goes on anew.
    func testAPersonalChatWhoseChangesAreRefusedGoesOnAnew() async throws {
        let alice = try await device("alice", 1), bob = try await device("bob", 1)
        let (group, _) = try await forgotten(alice, bob)
        stand.lock.withLock { _ = stand.diverged.insert(group) }
        await open(alice)
        XCTAssertEqual(returns("alice-1"), 1)
        let next = try await alice.writable(group, conversation: "7001", peer: "bob")
        XCTAssertNotEqual(next, group)
        await open(bob)
        try await pass("m1", next, from: alice, "alice", to: bob, "bob")
    }

    func testNotesNobodyCanGiveBackGoOnAnew() async throws {
        let phone = try await device("carol", 1, keeps: false)
        let own = try await phone.protect(conversation: "7001", peer: nil)
        let copy = try space(own)
        try await phone.rotate(group: own)
        stand.restore(own, to: copy)
        await open(phone)
        let next = try await phone.writable(own, conversation: "7001", peer: nil)
        XCTAssertNotEqual(next, own)
        let drafts = try await phone.ownGroupID()
        XCTAssertEqual(drafts, next)
        let tablet = try await device("carol", 2)
        let same = try await tablet.protect(conversation: "7001", peer: nil)
        XCTAssertEqual(same, next)
        await open(phone)
        try await pass("n1", next, from: phone, "carol", to: tablet, "carol")
    }

    /// Its people cannot be told from the ones who were taken out since: a group chat only waits.
    func testAGroupChatDoesNotGoOnAnew() async throws {
        let alice = try await device("alice", 1, keeps: false), bob = try await device("bob", 1, keeps: false)
        let (group, _) = try await forgotten(alice, bob)
        await open(alice)
        let same = try await alice.writable(group, conversation: "7001", peer: SealedChats.groupChat)
        XCTAssertEqual(same, group)
        XCTAssertEqual(stand.lock.withLock { stand.generations["7001"] }, [group])
    }

    /// The server takes no changes for the first day: a device tries twice, and what is written waits for nothing.
    func testAPausedServerIsNotAskedAgainAndAgain() async throws {
        let alice = try await device("alice", 1), bob = try await device("bob", 1)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await open(bob)
        let sent = { self.stand.lock.withLock { self.stand.requests.filter { $0.name == "alice-1" && $0.op == "commit" }.count } }
        let before = sent()
        stand.lock.withLock { stand.pauses = true }
        do { try await alice.rotate(group: group); XCTFail("the server takes nothing") } catch SealedFailure.stale {}
        XCTAssertEqual(sent(), before + 2)
        try await pass("m1", group, from: alice, "alice", to: bob, "bob")
        stand.lock.withLock { stand.pauses = false }
        try await alice.rotate(group: group)
        XCTAssertEqual(sent(), before + 3)
        // One refusal, as while a device is being revoked, is not a pause.
        stand.lock.withLock { stand.hiccups = 1 }
        try await alice.rotate(group: group)
        XCTAssertEqual(sent(), before + 5)
        try await pass("m2", group, from: alice, "alice", to: bob, "bob")
    }

    /// Alice's tablet went on from the restored state before her phone could give back what it had. The phone is told so,
    /// and lets nothing go: it stays in the group as it was, and opens what it could open.
    func testADeviceOfAGroupChatThatWentOnAnotherWayKeepsWhatItHas() async throws {
        let phone = try await device("alice", 1)
        let id = try await phone.protectGroup(conversation: "7001", people: [.init(account: "alice", role: .owner)], profile: Data("profile".utf8))
        let tablet = try await device("alice", 2)
        _ = try await tablet.joined(id)
        await open(phone)
        await open(tablet)
        let written = try await tablet.seal(.message, conversation: chat, group: id, peer: SealedChats.groupChat, entry: Data("m1".utf8), content: Data("m1".utf8)).block
        let copy = try space(id)
        try await phone.rotate(group: id)
        try await phone.rotate(group: id)
        stand.restore(id, to: copy)
        try await tablet.rotate(group: id)
        // The stand tells changes by their epoch alone, and the phone's second one would seem to follow the tablet's.
        stand.lock.withLock { _ = stand.diverged.insert(id) }
        let sent = { self.stand.lock.withLock { self.stand.requests.filter { $0.name == "alice-1" }.count } }
        let before = sent()
        await open(phone)
        XCTAssertEqual(returns("alice-1"), 1)
        for _ in 0..<2 { try await tablet.rotate(group: id) }
        await open(phone)
        XCTAssertEqual(sent(), before, "it neither changes the group nor comes into it anew")
        let opened = try await phone.open(.message, conversation: chat, group: id, peer: SealedChats.groupChat, entry: Data("m1".utf8), author: "alice", recordedAt: 1, block: written)
        XCTAssertEqual(opened.content, Data("m1".utf8))
    }
}
