import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// Bob made his account key anew, and the chat went on in another group. Then Alice
/// gets a new phone: what both wrote before his key changed is hers to read there, as on the phone that was there.
///
/// The key Bob had then is only on the old phone (`SealedChatsState.past`), and the server's word for it is not enough: the
/// new one goes by what Alice's own devices signed into her account's copies of the keys (SealedEarlier.swift).
final class EarlierGenerationTests: XCTestCase {
    private var dir: URL!
    private var stand: SealedStand!
    private var accounts: [String: AccountKey] = [:]
    private let chat: Int64 = 7001

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-earlier-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stand = SealedStand(); stand.keepsCopies = true; accounts = [:]
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private struct Said { var id: String, author: String, group: Data, block: Data, place: SealedPlace }
    private struct World {
        var alice: SealedChats, bob: SealedChats
        var first: Data, second: Data
        /// Before his key changed and after, oldest first.
        var said: [Said]
        var old: Data, new: Data
    }

    private func device(_ account: String, _ number: UInt8, version: UInt32 = 1, storage: SealedChatsStorage = MemorySealedChatsStorage()) async throws -> SealedChats {
        let engine = try stand.engine(account, number, in: dir, keys: &accounts, storage: storage, version: version)
        await engine.connected(copies: true)
        return engine
    }

    private func world() async throws -> World {
        let alice = try await device("alice", 1), before = try await device("bob", 2)
        let first = try await alice.protect(conversation: "7001", peer: "bob")
        await before.connected(copies: true)
        let old = try XCTUnwrap(stand.lock.withLock { stand.keys["bob"]?.key })
        let early = [("a1", "alice", alice), ("b1", "bob", before)]
        var blocks: [(String, String, Data, Data)] = []
        for (id, author, engine) in early { blocks.append((id, author, first, try await say(engine, id, in: first, to: author == "bob" ? "alice" : "bob"))) }
        let bob = try await device("bob", 3, version: 2)
        let new = try XCTUnwrap(stand.lock.withLock { stand.keys["bob"]?.key })
        await alice.accept(account: "bob", key: new)
        let second = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected(copies: true)
        for (id, author, engine) in [("a2", "alice", alice), ("b2", "bob", bob)] {
            blocks.append((id, author, second, try await say(engine, id, in: second, to: author == "bob" ? "alice" : "bob")))
        }
        // What the server lacks of the keys goes with the next connection.
        await alice.connected(copies: true)
        let generations = [SealedPlace.Generation(group: first, from: 0), .init(group: second, from: 2)]
        let said = blocks.enumerated().map { Said(id: $1.0, author: $1.1, group: $1.2, block: $1.3, place: SealedPlace(message: Int64($0 + 1), sent: true, generations: generations)) }
        return World(alice: alice, bob: bob, first: first, second: second, said: said, old: old, new: new)
    }

    private func say(_ engine: SealedChats, _ id: String, in group: Data, to peer: String) async throws -> Data {
        try await engine.seal(.message, conversation: chat, group: group, peer: peer, entry: Data(id.utf8), content: Data("слова \(id)".utf8)).block
    }
    private func read(_ engine: SealedChats, _ one: Said) async -> String {
        do {
            let opened = try await engine.open(.message, conversation: chat, group: one.group, peer: "bob", entry: Data(one.id.utf8), author: one.author, recordedAt: 1_000, block: one.block, at: one.place)
            return String(decoding: opened.content, as: UTF8.self)
        } catch { return "\(error)".prefix { $0 != "(" }.description }
    }
    /// The newest first, as a chat opens; twice, as the app tries again what did not read.
    private func readAll(_ engine: SealedChats, _ said: [Said]) async -> [String] {
        var out: [String: String] = [:]
        for _ in 0..<2 { for one in said.reversed() where out[one.id]?.hasPrefix("слова") != true { out[one.id] = await read(engine, one) } }
        return said.map { out[$0.id] ?? "" }
    }
    private let everything = ["слова a1", "слова b1", "слова a2", "слова b2"]

    /// The copies the server keeps of a group, without those `gone` says.
    private func forget(_ group: Data, _ gone: (_ device: String, _ version: UInt32) -> Bool) {
        stand.lock.withLock { stand.spaces[group]?.copies.removeAll { gone($0.device, $0.version) } }
    }
    private func signers(_ group: Data) -> Set<String> { stand.lock.withLock { Set(stand.spaces[group]?.copies.map(\.device) ?? []) } }

    /// What reading the earlier generation leaves behind: nothing at all.
    private func nothingChanged(_ phone: SealedChats, _ storage: SealedChatsStorage, _ world: World, file: StaticString = #filePath, line: UInt = #line) async {
        let state = storage.load()
        XCTAssertEqual(state.pins["bob"], world.new, "his key of now is the one it was", file: file, line: line)
        XCTAssertNil(state.past, "the earlier one is not kept", file: file, line: line)
        XCTAssertNil(state.changes, "and nobody is told that his key has just changed", file: file, line: line)
        let files = await phone.filesKeys(of: ["bob"])
        XCTAssertEqual(files["bob"], .pinned(world.new), file: file, line: line)
        do { try await phone.shareHistory(group: world.first, peer: "bob"); XCTFail("let someone into a group it was not in", file: file, line: line) }
        catch SealedFailure.earlierKey {} catch { XCTFail("\(error)", file: file, line: line) }
        // It signs nothing for a group whose person it does not know: the next device would take that for a proof.
        await phone.connected(copies: true)
        XCTAssertFalse(signers(world.first).contains("alice-4"), file: file, line: line)
        XCTAssertTrue(signers(world.second).contains("alice-4"), file: file, line: line)
    }

    /// Confirmed by the old phone, which is there and hands out the keys.
    func testAPhoneConfirmedByAnotherReadsWhatWasBeforeTheKeyChanged() async throws {
        let world = try await world(), storage = MemorySealedChatsStorage()
        let phone = try await device("alice", 4, storage: storage)
        _ = await read(phone, world.said[3]); _ = await read(phone, world.said[0])
        for group in [world.first, world.second] { await world.alice.heard(group: group) }
        let read = await readAll(phone, world.said)
        XCTAssertEqual(read, everything)
        await nothingChanged(phone, storage, world)
    }

    /// Every device of Alice's is gone: the keys come from her account's copies.
    func testAPhoneBroughtBackByTheCodeReadsWhatWasBeforeTheKeyChanged() async throws {
        let world = try await world(), storage = MemorySealedChatsStorage()
        stand.lose("alice")
        let phone = try await device("alice", 4, storage: storage)
        let read = await readAll(phone, world.said)
        XCTAssertEqual(read, everything)
        await nothingChanged(phone, storage, world)
        // And he writes on as before.
        let next = try await say(phone, "a3", in: world.second, to: "bob")
        let heard = try await world.bob.open(.message, conversation: chat, group: world.second, peer: "alice", entry: Data("a3".utf8), author: "alice", recordedAt: 1_000, block: next)
        XCTAssertEqual(heard.content, Data("слова a3".utf8))
    }

    /// The oldest first, as a chat opened at its first unread message: the same comes out, and no line of a key that changed.
    func testTheOrderOfReadingChangesNothing() async throws {
        let world = try await world(), storage = MemorySealedChatsStorage()
        stand.lose("alice")
        let phone = try await device("alice", 4, storage: storage)
        var read: [String] = []
        for one in world.said { read.append(await self.read(phone, one)) }
        XCTAssertEqual(read, everything)
        let change = await phone.changedKey(of: "bob")
        XCTAssertNil(change)
        await nothingChanged(phone, storage, world)
    }

    /// Only Bob's side says what the keys were: the phone has them and opens nothing with them.
    func testACopyThatIsNotHersVouchesForNothing() async throws {
        let world = try await world()
        stand.lose("alice")
        forget(world.first) { device, _ in !device.hasPrefix("bob") }
        XCTAssertEqual(signers(world.first), ["bob-2"])
        let phone = try await device("alice", 4)
        let read = await readAll(phone, world.said)
        XCTAssertEqual(read, ["earlierKey", "earlierKey", "слова a2", "слова b2"])
    }

    /// Her devices vouch for the first version of the keys and not for the second: what that sealed stays closed.
    func testAVersionNobodyOfHersVouchesForStaysClosed() async throws {
        let alice = try await device("alice", 1), before = try await device("bob", 2)
        let first = try await alice.protect(conversation: "7001", peer: "bob")
        await before.connected(copies: true)
        let one = try await say(before, "b1", in: first, to: "alice")
        try await before.rotate(group: first)
        let two = try await say(before, "b2", in: first, to: "alice")
        await alice.heard(group: first)
        let bob = try await device("bob", 3, version: 2)
        await alice.accept(account: "bob", key: try XCTUnwrap(stand.lock.withLock { stand.keys["bob"]?.key }))
        let second = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected(copies: true); await alice.connected(copies: true)
        stand.lose("alice")
        forget(first) { device, version in device.hasPrefix("alice") && version == 2 }
        let generations = [SealedPlace.Generation(group: first, from: 0), .init(group: second, from: 2)]
        let said = [("b1", one), ("b2", two)].enumerated().map { Said(id: $1.0, author: "bob", group: first, block: $1.1, place: SealedPlace(message: Int64($0 + 1), sent: true, generations: generations)) }
        let phone = try await device("alice", 4)
        let read = await readAll(phone, said)
        XCTAssertEqual(read, ["слова b1", "earlierKey"])
    }

    /// The server's own «Bob»: a group with Alice's true key and a key of its own as his, and what his device «wrote».
    /// `stolen`: a device of Alice's that works with the server is in it too, and signs its keys into her copies.
    private func madeUp(stolen: Bool) async throws -> (group: Data, block: Data) {
        let evil = SealedStand(); evil.keepsCopies = true
        var keys: [String: AccountKey] = ["alice": try XCTUnwrap(accounts["alice"])]
        let folder = dir.appendingPathComponent("evil", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hers = try evil.engine("alice", 9, in: folder, keys: &keys)
        await hers.connected(copies: true)
        let impostor = try evil.engine("bob", 8, in: folder, keys: &keys)
        await impostor.connected(copies: true)
        let made = try await impostor.protect(conversation: "7001", peer: "alice")
        if stolen {
            await hers.connected(copies: true)
            _ = try await hers.seal(.message, conversation: chat, group: made, peer: "bob", entry: Data("x0".utf8), content: Data())
            await hers.connected(copies: true)
        }
        let block = try await say(impostor, "x1", in: made, to: "alice")
        let space = try XCTUnwrap(evil.lock.withLock { evil.spaces[made] })
        XCTAssertEqual(space.copies.contains { $0.device == "alice-9" }, stolen)
        stand.lock.withLock { stand.spaces[made] = space }
        return (made, block)
    }
    private func forged(_ made: (group: Data, block: Data), _ world: World) -> Said {
        let generations = [SealedPlace.Generation(group: made.group, from: 0), .init(group: world.first, from: 1), .init(group: world.second, from: 3)]
        return Said(id: "x1", author: "bob", group: made.group, block: made.block, place: SealedPlace(message: 1, sent: true, generations: generations))
    }

    /// Nobody of hers was ever in it: nothing of it reads as Bob's, and the phone puts no word of its own to it.
    func testAGenerationTheServerMadeUpIsNotBobs() async throws {
        let world = try await world()
        stand.lose("alice")
        let made = try await madeUp(stolen: false)
        let phone = try await device("alice", 4)
        let read = await readAll(phone, [forged(made, world)] + world.said.suffix(2))
        XCTAssertEqual(read, ["earlierKey", "слова a2", "слова b2"])
        await phone.connected(copies: true); await phone.heard(group: made.group)
        XCTAssertFalse(signers(made.group).contains("alice-4"))
        // Nor does the next one take the word of this one.
        let next = try await device("alice", 5)
        let again = await readAll(next, [forged(made, world)])
        XCTAssertEqual(again, ["earlierKey"])
    }

    /// The limit of it: a device of hers that works with the server vouches for what
    /// they made up together. The phone that was there knows the key Bob had, and is not deceived.
    func testAStolenDeviceOfHersDeceivesANewPhoneAndNotTheOldOne() async throws {
        let world = try await world()
        let made = try await madeUp(stolen: true)
        let one = forged(made, world)
        let old = await readAll(world.alice, [one])
        XCTAssertEqual(old, ["notThisChat"], "she knows another key of his of that time")
        let phone = try await device("alice", 4)
        let new = await readAll(phone, [one])
        XCTAssertEqual(new, ["слова x1"])
    }

    /// The same two deceive a new phone without this rule, and did before it: her device «shares the history» of the group
    /// they made up with Bob's true key, and the group then names the made-up key as one he had (`previous_keys`).
    func testAStolenDeviceOfHersCanNameAnEarlierKeyOfHisAnyway() async throws {
        let world = try await world()
        let evil = SealedStand(); evil.keepsCopies = true
        var keys: [String: AccountKey] = ["alice": try XCTUnwrap(accounts["alice"])]
        let folder = dir.appendingPathComponent("evil", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hers = try evil.engine("alice", 9, in: folder, keys: &keys)
        await hers.connected(copies: true)
        let impostor = try evil.engine("bob", 8, in: folder, keys: &keys)
        await impostor.connected(copies: true)
        let made = try await impostor.protect(conversation: "7001", peer: "alice")
        let block = try await say(impostor, "x1", in: made, to: "alice")
        await hers.connected(copies: true)
        // Bob's true phone, whose key packages are the server's to give, and the address of his key of now.
        let (bobs, address) = try stand.lock.withLock { (try XCTUnwrap(stand.devices.first { $0.name == "bob-3" }), stand.addresses["bob"] ?? []) }
        evil.lock.withLock {
            evil.keys["bob"] = (2, world.new)
            evil.addresses["bob"]?.append(contentsOf: address)
            evil.devices.removeAll { $0.account == "bob" }
            evil.devices.append(bobs)
        }
        await hers.accept(account: "bob", key: world.new)
        try await hers.shareHistory(group: made, peer: "bob")
        stand.lock.withLock { stand.spaces[made] = evil.lock.withLock { evil.spaces[made] } }
        // Nothing of hers vouches for that group's keys.
        forget(made) { device, _ in device.hasPrefix("alice") }
        let phone = try await device("alice", 4)
        let read = await readAll(phone, [forged((made, block), world)])
        XCTAssertEqual(read, ["слова x1"])
    }
}
