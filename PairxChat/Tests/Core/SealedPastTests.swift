import CryptoKit
import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// Replacing the account key and keeping the history in the engine, over the stand: what
/// passes to the new key, what still reads after that and on which device, and what never does.
final class SealedPastTests: XCTestCase {
    private var dir = URL(fileURLWithPath: NSTemporaryDirectory())

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private let chat: Int64 = 7
    private let notes: Int64 = 8

    /// A record as the server keeps it.
    private struct Said {
        var group: Data
        var conversation: Int64
        var entry: Data
        var author: String
        var at: UInt64 = 1_000
        var block: Data
    }

    private func say(_ words: String, by account: String, _ chats: SealedChats, _ group: Data, _ conversation: Int64, peer: String?) async throws -> Said {
        let entry = Data(UUID().uuidString.utf8)
        let sealed = try await chats.seal(.message, conversation: conversation, group: group, peer: peer, entry: entry, content: Data(words.utf8))
        return Said(group: group, conversation: conversation, entry: entry, author: account, block: sealed.block)
    }

    private func read(_ said: Said, _ chats: SealedChats, peer: String?, at place: SealedPlace = .none, when: UInt64? = nil) async throws -> String {
        let opened = try await chats.open(.message, conversation: said.conversation, group: said.group, peer: peer, entry: said.entry, author: said.author,
                                          recordedAt: when ?? said.at, block: said.block, at: place)
        return String(decoding: opened.content, as: UTF8.self)
    }

    private func throwsAny(_ what: String, _ work: () async throws -> Void) async {
        do { try await work(); XCTFail(what) } catch {}
    }

    /// Alice and Bob talk, Alice has notes; the server keeps copies and the archive.
    private struct World {
        var stand: SealedStand
        var keys: [String: AccountKey]
        var alice: SealedChats
        var bob: SealedChats
        var chatGroup: Data
        var own: Data
        var said: [Said]
        var note: Said
    }

    private func world(pace: SealedPace = .unlimited) async throws -> World {
        let stand = SealedStand(), dir = dir
        stand.keepsCopies = true
        var keys: [String: AccountKey] = [:]
        let alice = try stand.engine("alice", 1, in: dir, keys: &keys, pace: pace)
        let bob = try stand.engine("bob", 2, in: dir, keys: &keys)
        for engine in [alice, bob] { await engine.connected(copies: true, sync: true, archive: true) }
        let group = try await alice.protect(conversation: "7", peer: "bob")
        await bob.connected(copies: true, sync: true, archive: true)
        let own = try await alice.protect(conversation: "8", peer: nil)
        let said = [try await say("привет", by: "alice", alice, group, chat, peer: "bob"), try await say("и тебе", by: "bob", bob, group, chat, peer: "alice")]
        let note = try await say("заметка", by: "alice", alice, own, notes, peer: nil)
        return World(stand: stand, keys: keys, alice: alice, bob: bob, chatGroup: group, own: own, said: said, note: note)
    }

    /// Alice's phone passes everything on and its key is replaced by `heir`'s.
    private func replaced(_ world: World, _ number: UInt8 = 9) async throws -> (heir: KeyHeir, chats: SealedChats) {
        let heir = try world.stand.heir("alice", number, in: dir)
        try await world.alice.pass(to: heir)
        try world.stand.replace(heir, number)
        let chats = try world.stand.engine(heir, number)
        await chats.connected(copies: true, sync: true, archive: true)
        return (heir, chats)
    }

    // MARK: The whole of it

    func testEverythingReadsAfterTheKeyIsReplacedAndTheChatsGoOn() async throws {
        let world = try await world()
        let (_, alice) = try await replaced(world)
        let all = world.said + [world.note]
        for said in all {
            let peer = said.conversation == notes ? nil : "bob"
            let words = try await read(said, alice, peer: peer)
            XCTAssertEqual(words, said.group == world.own ? "заметка" : said.author == "alice" ? "привет" : "и тебе")
        }
        // Of another person's chat it is not, whoever says so.
        do { _ = try await read(world.said[0], alice, peer: "carol"); XCTFail("another chat") } catch { XCTAssertEqual(error as? SealedFailure, .notThisChat) }
        do { _ = try await read(world.said[0], alice, peer: nil); XCTFail("no notes") } catch { XCTAssertEqual(error as? SealedFailure, .notThisChat) }
        // Nor is a chat's group the notes', nor theirs a chat's, in the groups of now.
        do { _ = try await read(world.said[0], world.alice, peer: nil); XCTFail("no notes") } catch { XCTAssertEqual(error as? SealedFailure, .notThisChat) }
        do { _ = try await read(world.note, world.alice, peer: "bob"); XCTFail("no chat") } catch { XCTAssertEqual(error as? SealedFailure, .notThisChat) }
        do {
            _ = try await world.alice.seal(.message, conversation: notes, group: world.chatGroup, peer: nil, entry: Data([1]), content: Data([1]))
            XCTFail("a note for Bob")
        } catch { XCTAssertEqual(error as? SealedFailure, .notThisChat) }
        // Nothing can be written into the earlier groups.
        await throwsAny("the earlier group is not written into") { _ = try await self.say("по-старому", by: "alice", alice, world.chatGroup, self.chat, peer: "bob") }

        let seen = Told()
        await alice.moveChats { seen.add($0) }
        XCTAssertEqual(seen.all.last, .init(done: 2, total: 2))
        let generations = world.stand.generations
        XCTAssertEqual(generations["7"]?.count, 2); XCTAssertEqual(generations["8"]?.count, 2)
        let next = try XCTUnwrap(generations["7"]?.last), newOwn = try XCTUnwrap(generations["8"]?.last)
        XCTAssertEqual(world.stand.own["alice"], newOwn)
        let own = try await alice.ownGroupID()
        XCTAssertEqual(own, newOwn)

        // Bob takes the new key, and both write in the new group; the earlier words still read on both sides.
        let change = await world.bob.changedKey(of: "alice")
        await world.bob.accept(account: "alice", key: try XCTUnwrap(change).key)
        await world.bob.connected(copies: true, sync: true, archive: true)
        let hers = try await say("с новым ключом", by: "alice", alice, next, chat, peer: "bob")
        let his = try await say("вижу", by: "bob", world.bob, next, chat, peer: "alice")
        let place = SealedPlace(message: 5, sent: true, generations: [.init(group: world.chatGroup, from: 0), .init(group: next, from: 3)])
        for (said, words) in [(hers, "с новым ключом"), (his, "вижу")] {
            let aliceReads = try await read(said, alice, peer: "bob", at: place), bobReads = try await read(said, world.bob, peer: "alice", at: place)
            XCTAssertEqual(aliceReads, words); XCTAssertEqual(bobReads, words)
        }
        let again = try await read(world.said[0], alice, peer: "bob", at: SealedPlace(message: 1, generations: place.generations))
        XCTAssertEqual(again, "привет")

        // A second time there is nothing to do, and it costs nothing.
        let asked = world.stand.count("alice-9")
        await alice.moveChats { seen.add($0) }
        XCTAssertEqual(world.stand.count("alice-9"), asked)
    }

    /// Whoever confirms another device of the account gives it the key alone: what it reads comes from the archive.
    func testAnotherDeviceOfTheNewKeyReadsAllOfItFromTheArchiveAlone() async throws {
        let world = try await world()
        let (heir, alice) = try await replaced(world)
        await alice.moveChats()
        let tablet = try world.stand.engine(try world.stand.confirmed(by: heir, 10, in: dir), 10)
        await tablet.connected(copies: true, sync: true, archive: true)
        for (said, words) in [(world.said[0], "привет"), (world.said[1], "и тебе")] {
            let read = try await read(said, tablet, peer: "bob")
            XCTAssertEqual(read, words)
        }
        let note = try await read(world.note, tablet, peer: nil)
        XCTAssertEqual(note, "заметка")
        // Once read, it is this device's: neither the archive nor the connection is needed for it, and it is not read again.
        let asked = world.stand.asked["alice-10"]?.filter { $0 == "archive" }.count
        await tablet.connected(copies: true, sync: true, archive: true)
        XCTAssertEqual(world.stand.asked["alice-10"]?.filter { $0 == "archive" }.count, (asked ?? 0) + 1)
        _ = try await read(world.note, tablet, peer: nil)
        _ = try? await read(Said(group: Data([1]), conversation: chat, entry: Data([1]), author: "bob", block: Data([1])), tablet, peer: "bob")
        XCTAssertEqual(world.stand.asked["alice-10"]?.filter { $0 == "archive" }.count, (asked ?? 0) + 1, "once a connection")

        // The archive could not be read when the connection opened: it is, with the first record that needs it.
        let laptop = try world.stand.engine(try world.stand.confirmed(by: heir, 11, in: dir), 11)
        world.stand.fail("alice-11", "archive", .lostRequest)
        await laptop.connected(copies: true, sync: true, archive: true)
        let late = try await read(world.note, laptop, peer: nil)
        XCTAssertEqual(late, "заметка")
    }

    /// A group made while the list is read, of an id that was already passed, is in it all the same.
    func testTheListOfGroupsMissesNoneMadeMeanwhile() async throws {
        let world = try await world(), stand = world.stand, early = Data([0])
        var pages = 0
        stand.afterGroups = {
            pages += 1
            if pages == 1 { stand.spaces[early] = SealedStand.Space(accounts: ["alice"], purpose: "folder") }
        }
        let listed = try await world.alice.allGroups().map(\.group)
        XCTAssertEqual(Set(listed), [early, world.chatGroup, world.own])
    }

    /// The archive has another earlier copy key than this device's: there is no telling which one a device will get.
    func testAnotherCopyKeyInTheArchiveStopsIt() async throws {
        let world = try await world()
        let heir = try world.stand.heir("alice", 9, in: dir)
        let other = try MlsPastCopyKey.of(account: AccountKey.generate(), accountId: "alice", accountKeyVersion: 1)
        let place = SealedStand.place("alice", try heir.key())
        world.stand.archives[place] = [(0, try XCTUnwrap(try heir.sealed(KeyLegacy(copyKeys: [other])).first))]
        world.stand.archives[place]?[0].number = 1
        await throwsAny("another copy key") { try await world.alice.pass(to: heir) }
        XCTAssertEqual(try heir.device.pastGroups(), [])
    }

    /// Between the snapshot and the next generation Bob changes the earlier group's keys and writes with them: the last
    /// versions come from the copies, also to a device that was not there.
    func testWhatBobWroteWithLaterKeysIsReadFromHisCopies() async throws {
        let world = try await world()
        let heir = try world.stand.heir("alice", 9, in: dir)
        try await world.alice.pass(to: heir)
        try await world.bob.rotate(group: world.chatGroup)
        let between = try await say("между", by: "bob", world.bob, world.chatGroup, chat, peer: "alice")
        try world.stand.replace(heir, 9)
        try await world.bob.rotate(group: world.chatGroup)
        let after = try await say("после", by: "bob", world.bob, world.chatGroup, chat, peer: "alice")

        // The phone that replaced the key broke right then: another device finishes.
        let tablet = try world.stand.engine(try world.stand.confirmed(by: heir, 10, in: dir), 10)
        await tablet.connected(copies: true, sync: true, archive: true)
        for (said, words) in [(between, "между"), (after, "после")] {
            let read = try await read(said, tablet, peer: "bob")
            XCTAssertEqual(read, words)
        }
        await tablet.moveChats()
        XCTAssertEqual(world.stand.generations["7"]?.count, 2)
    }

    // MARK: What passes on

    /// The other device of the account began a chat this phone never was in: it comes in before the archive is made.
    func testTheGroupsThisDeviceWasNotInPassOnToo() async throws {
        let stand = SealedStand()
        stand.keepsCopies = true
        var keys: [String: AccountKey] = [:]
        let laptop = try stand.engine("alice", 3, in: dir, keys: &keys)
        let bob = try stand.engine("bob", 2, in: dir, keys: &keys)
        for engine in [laptop, bob] { await engine.connected(copies: true, sync: true, archive: true) }
        let group = try await laptop.protect(conversation: "7", peer: "bob")
        let said = try await say("с ноутбука", by: "alice", laptop, group, chat, peer: "bob")
        let phone = try stand.engine("alice", 1, in: dir, keys: &keys)
        await phone.connected(copies: true, sync: true, archive: true)

        let heir = try stand.heir("alice", 9, in: dir), seen = Told()
        try await phone.pass(to: heir) { seen.add($0) }
        XCTAssertEqual(seen.all.last, .init(done: 1, total: 1))
        try stand.replace(heir, 9)
        let alice = try stand.engine(heir, 9)
        await alice.connected(copies: true, sync: true, archive: true)
        let words = try await read(said, alice, peer: "bob")
        XCTAssertEqual(words, "с ноутбука")
    }

    /// Without the whole list, and without every answer, nothing is said to be kept. What was done stays done, and a
    /// repeat goes on from there.
    func testALostAnswerAnywhereStopsItAndTheNextTryFinishes() async throws {
        for op in ["groups", "archive", "archive-put", "log", "ring"] {
            for fault in [SealedStand.Fault.lostRequest, .lostAnswer] {
                dir.appendPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                defer { dir.deleteLastPathComponent() }
                let world = try await world()
                let heir = try world.stand.heir("alice", 9, in: dir)
                world.stand.fail("alice-1", op, fault)
                if op != "ring" { await throwsAny("\(op) failed") { try await world.alice.pass(to: heir) } }
                try await world.alice.pass(to: heir)
                let records = world.stand.archives.values.first ?? []
                XCTAssertEqual(records.count, 3, "two groups and the copy key, each once (\(op))")
                try world.stand.replace(heir, 9)
                let alice = try world.stand.engine(heir, 9)
                await alice.connected(copies: true, sync: true, archive: true)
                let words = try await read(world.said[1], alice, peer: "bob")
                XCTAssertEqual(words, "и тебе")
            }
        }
    }

    /// The archive that comes back is not the one that was put: the key is not replaced on its word.
    func testAnArchiveThatDoesNotComeBackWholeIsNotCountedOn() async throws {
        let world = try await world()
        let heir = try world.stand.heir("alice", 9, in: dir)
        world.stand.hides = [world.chatGroup]
        do {
            try await world.alice.pass(to: heir)
            XCTFail("one group is hidden")
        } catch { XCTAssertEqual(error as? SealedFailure, .notKept) }
        XCTAssertEqual(try heir.device.pastGroups(), [])
        world.stand.hides = []
        world.stand.damages = 2
        world.stand.archives = [:]
        try await world.alice.pass(to: heir)
        XCTAssertEqual(try heir.device.pastGroups().count, 2)
        // One that never arrives whole is not sent for ever.
        world.stand.archives = [:]
        world.stand.damages = 100
        await throwsAny("damaged every time") { try await world.alice.pass(to: heir) }
        XCTAssertLessThan(100 - world.stand.damages, 20)
    }

    /// What is new between the first archive and the switch is added, and nothing is put twice.
    func testThePassingOnAgainAddsOnlyWhatIsNew() async throws {
        let world = try await world()
        let heir = try world.stand.heir("alice", 9, in: dir)
        try await world.alice.pass(to: heir)
        try await world.alice.pass(to: heir)
        XCTAssertEqual(world.stand.archives.values.first?.count, 3)
        try await world.alice.rotate(group: world.own)
        let late = try await say("ещё одна", by: "alice", world.alice, world.own, notes, peer: nil)
        try await world.alice.pass(to: heir)
        XCTAssertEqual(world.stand.archives.values.first?.filter { $0.record.kind == 1 }.map(\.record.name).filter { $0 == world.own }.count, 2)
        XCTAssertEqual(world.stand.archives.values.first?.count, 4)
        try world.stand.replace(heir, 9)
        let alice = try world.stand.engine(heir, 9)
        await alice.connected(copies: true, sync: true, archive: true)
        let words = try await read(late, alice, peer: nil)
        XCTAssertEqual(words, "ещё одна")
    }

    /// While it is not known whether the key was replaced, this device makes no version that would be in no archive.
    func testNothingChangesWhileTheKeyIsBeingReplaced() async throws {
        let world = try await world()
        await world.alice.hold(true)
        let epoch = world.stand.spaces[world.own]?.epoch
        await throwsAny("no new version") { try await world.alice.rotate(group: world.own) }
        await throwsAny("no new group") { _ = try await world.alice.protect(conversation: "9", peer: "bob") }
        XCTAssertEqual(world.stand.spaces[world.own]?.epoch, epoch)
        XCTAssertEqual(world.stand.spaces.count, 2)
        // It reads and writes as before.
        _ = try await say("пока так", by: "alice", world.alice, world.chatGroup, chat, peer: "bob")
        await world.alice.hold(false)
        try await world.alice.rotate(group: world.own)
    }

    // MARK: An earlier device's data

    /// Alice's laptop was away while the phone replaced the key. It had made a version of her notes' keys and lost the
    /// answer, and begun another that never got there. Confirmed again, it brings what only it had.
    func testAConfirmedDeviceBringsWhatOnlyItHad() async throws {
        let world = try await world()
        var keys = world.keys
        let laptop = try world.stand.engine("alice", 3, in: dir, keys: &keys)
        await laptop.connected(copies: true, sync: true, archive: true)
        _ = try await read(world.note, laptop, peer: nil)
        _ = try await read(world.said[0], laptop, peer: "bob")
        let heir = try world.stand.heir("alice", 9, in: dir)
        try await world.alice.pass(to: heir)

        // Taken, and the answer lost; another one never gets there.
        world.stand.fail("alice-3", "commit", .lostAnswer)
        await throwsAny("the answer is lost") { try await laptop.rotate(group: world.own) }
        world.stand.fail("alice-3", "commit", .lostRequest)
        await throwsAny("the request is lost") { try await laptop.rotate(group: world.chatGroup) }
        // The old phone takes the new version and writes with it. Then it is gone: only the laptop has that key, and it
        // does not know that the server took it.
        await world.alice.connected(copies: true, sync: true, archive: true)
        let late = try await say("новыми ключами", by: "alice", world.alice, world.own, notes, peer: nil)
        world.stand.late = ["alice-3"]
        try world.stand.replace(heir, 9)

        let phone = try world.stand.engine(heir, 9)
        await phone.connected(copies: true, sync: true, archive: true)
        await throwsAny("nobody has brought that key yet") { _ = try await self.read(late, phone, peer: nil) }

        // The laptop, confirmed again as another device.
        let made = try world.stand.confirmed(by: heir, 10, in: dir), chats = try world.stand.engine(made, 10)
        await chats.connected(copies: true, sync: true, archive: true)
        let old = try MlsDevice.open(path: dir.appendingPathComponent("alice-3.db").path, storageKey: Data(repeating: 0x5a, count: 32))
        let key = try XCTUnwrap(keys["alice"])
        // The server does not know yet that the laptop's old device is revoked: one request may still come.
        let first = try await chats.inherit(from: old, id: Data(repeating: 3, count: 16), account: key, version: 1)
        XCTAssertFalse(first)
        world.stand.revoked.insert("alice-3")
        let second = try await chats.inherit(from: old, id: Data(repeating: 3, count: 16), account: key, version: 1)
        XCTAssertTrue(second)
        XCTAssertNil(try mlsGroupLoad(device: old, groupId: world.chatGroup).unsentKind())
        XCTAssertEqual(try mlsPastGroupLoad(device: made.device, groupId: world.own).versions().max(), world.stand.spaces[world.own]?.newest)
        // Again, as after a crash before the old data went.
        let third = try await chats.inherit(from: old, id: Data(repeating: 3, count: 16), account: key, version: 1)
        XCTAssertTrue(third)

        // The phone reads it now, without connecting anew.
        let words = try await read(late, phone, peer: nil)
        XCTAssertEqual(words, "новыми ключами")
    }

    /// The archive does not give back what was put: nothing of the earlier device may go.
    func testAnEarlierDeviceIsNotLetGoOfWhenTheArchiveLacksIt() async throws {
        let world = try await world()
        let heir = try world.stand.heir("alice", 9, in: dir)
        try world.stand.replace(heir, 9)
        let chats = try world.stand.engine(heir, 9)
        await chats.connected(copies: true, sync: true, archive: true)
        let old = try MlsDevice.open(path: dir.appendingPathComponent("alice-1.db").path, storageKey: Data(repeating: 0x5a, count: 32))
        let key = try XCTUnwrap(world.keys["alice"])
        world.stand.hides = [world.own]
        do {
            _ = try await chats.inherit(from: old, id: Data(repeating: 1, count: 16), account: key, version: 1)
            XCTFail("the notes are hidden")
        } catch { XCTAssertEqual(error as? SealedFailure, .notKept) }
        world.stand.fail("alice-9", "outcomes", .lostAnswer)
        world.stand.hides = []
        let done = try await chats.inherit(from: old, id: Data(repeating: 1, count: 16), account: key, version: 1)
        XCTAssertTrue(done)
    }

    /// Alice's three devices and Bob write and refresh keys all at once while her key is replaced; requests and answers
    /// are lost, and the apps start anew. One of the three is revoked on the way, and the others hear of it at different
    /// times, before or after they read what it had done: it reads nothing they write from then on. In the end every message reads on each of her devices, and on one that has nothing
    /// but the new key. The seeds make the choices the same each time; what runs first still varies.
    func testWhateverIsLostTheReplacementKeepsEverything() async throws {
        let root = dir
        // More of them for a long run: ZEYT_SEALED_SEEDS=400 swift test --filter testWhateverIsLostTheReplacement
        let seeds = ProcessInfo.processInfo.environment["ZEYT_SEALED_SEEDS"].flatMap(UInt64.init) ?? 6
        for seed in 1...max(1, seeds) {
            dir = root.appendingPathComponent("\(seed)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir); dir = root }
            try await scenario("seed \(seed)", Dice(state: seed))
        }
        XCTAssertGreaterThan(counts.hidden, Int(seeds), "the scenarios write after the revocation")
        print("scenarios: \(seeds), written once the revocation was known: \(counts.hidden)")
    }
    private final class Counts { var hidden = 0 }
    private let counts = Counts()

    private final class Dice {
        private var state: UInt64
        init(state: UInt64) { self.state = state }
        func roll(_ sides: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state ^ (state >> 33)) >> 1) % sides
        }
    }

    private func scenario(_ what: String, _ dice: Dice) async throws {
        let stand = SealedStand(), dir = dir, chat = chat, notes = notes
        stand.keepsCopies = true
        var keys: [String: AccountKey] = [:]
        let names = ["alice-1", "alice-3", "bob-2", "alice-5"], numbers: [UInt8] = [1, 3, 2, 5]
        let storages = names.map { _ in MemorySealedChatsStorage() }
        var engines: [SealedChats?] = [try stand.engine("alice", 1, in: dir, keys: &keys, storage: storages[0]), nil, nil, nil]
        engines[2] = try stand.engine("bob", 2, in: dir, keys: &keys, storage: storages[2])
        for engine in engines { await engine?.connected(copies: true, sync: true, archive: true) }
        let group = try await engines[0]!.protect(conversation: "7", peer: "bob"), own = try await engines[0]!.protect(conversation: "8", peer: nil)
        engines[1] = try stand.engine("alice", 3, in: dir, keys: &keys, storage: storages[1])
        // The one that will be revoked may come in late, so that others read of it only when it is gone.
        let comes = dice.roll(3), gone = comes + 1 + dice.roll(2)
        var hears = [0: gone + dice.roll(2), 1: gone + dice.roll(4)]
        // Who has heard, and what they wrote from then on.
        var heard: Set<Int> = [], hidden: [Said] = []
        var stolen: [Int] = []
        let revocation = try XCTUnwrap(keys["alice"]).revoke(accountId: "alice", accountKeyVersion: 1, deviceId: Data(repeating: 5, count: 16), revokedAt: 2_000)
        func hear(_ index: Int) throws {
            guard hears.removeValue(forKey: index) != nil else { return }
            try XCTUnwrap(stand.devices.first { $0.name == names[index] }).device.noteRevoked(revocation: revocation)
            heard.insert(index)
        }
        for engine in engines { await engine?.connected(copies: true, sync: true, archive: true) }
        let heir = try stand.heir("alice", 9, in: dir)
        var written: [Said] = []

        func faults(_ names: [String], _ ops: [String]) {
            for name in names {
                for op in ops where dice.roll(4) == 0 {
                    stand.fail(name, op, [.lostRequest, .lostAnswer, .after { try? await Task.sleep(nanoseconds: 1_000_000) }][dice.roll(3)])
                }
            }
        }
        /// Each of `who` does a few things, all of them at once; `heir` is passed to by Alice's phone meanwhile.
        func busy(_ who: [Int], passes: Bool) async {
            let wanted = (0..<2).flatMap { _ in who.map { ($0, dice.roll(5), dice.roll(2)) } }
            var running = engines
            let knows = heard
            await withTaskGroup(of: (Int, Said)?.self) { tasks in
                if passes, let phone = running[0] { tasks.addTask { try? await phone.pass(to: heir); return nil } }
                for (index, what, place) in wanted {
                    let engine = running[index]!, his = index == 2, own = place == 1 && !his ? own : nil
                    tasks.addTask {
                        switch what {
                        case 0: try? await engine.rotate(group: own ?? group)
                        case 1: await engine.heard(group: own ?? group)
                        case 2: await engine.connected(copies: true, sync: true, archive: true)
                        default:
                            let entry = Data(UUID().uuidString.utf8), at = own == nil ? chat : notes
                            let peer = own != nil ? nil : his ? "alice" : "bob"
                            if let sealed = try? await engine.seal(.message, conversation: at, group: own ?? group, peer: peer, entry: entry, content: entry) {
                                return (index, Said(group: own ?? group, conversation: at, entry: entry, author: his ? "bob" : "alice", block: sealed.block))
                            }
                        }
                        return nil
                    }
                }
                for await said in tasks {
                    guard let (index, said) = said else { continue }
                    written.append(said)
                    if knows.contains(index) { hidden.append(said) }
                }
            }
            running = []
        }
        func again(_ name: String, _ work: () async throws -> Bool) async throws {
            var last: Error?
            for _ in 0..<60 { do { if try await work() { return } } catch { last = error } }
            XCTFail("\(what): \(name) never ends: \(String(describing: last))")
            throw SealedFailure.unavailable
        }
        let ops = ["commit", "log", "sync", "ring", "copies", "address", "addresses", "groups", "archive", "archive-put"]
        for round in 0..<7 {
            if round == comes {
                engines[3] = try stand.engine("alice", 5, in: dir, keys: &keys, storage: storages[3])
                await engines[3]!.connected(copies: true, sync: true, archive: true)
                stolen = [3]
            }
            // The service takes nothing more of it, whoever has heard.
            if round == gone { stand.lock.withLock { _ = stand.revoked.insert("alice-5") }; stolen = [] }
            for index in [0, 1] where hears[index] == round { try hear(index) }
            faults(names, ops)
            await busy([0, 1, 2] + stolen, passes: dice.roll(2) == 0)
            if dice.roll(2) == 0 {
                let index = dice.roll(3), account = index == 2 ? "bob" : "alice"
                engines[index] = nil
                engines[index] = try stand.restarted(account, numbers[index], in: dir, keys: keys, storage: storages[index])
                await engines[index]!.connected(copies: true, sync: true, archive: true)
            }
        }
        for index in [0, 1] { try hear(index) }
        faults(names, ops)
        await busy([0, 1, 2], passes: false)
        // The last pass of the switch, while the others go on; and they go on after it too, up to the switch itself.
        await engines[0]!.hold(true)
        faults(names, ops)
        try await again("the last pass") { try await engines[0]!.pass(to: heir); return true }
        faults(names, ops)
        await busy([0, 1, 2], passes: false)
        let thief = try XCTUnwrap(engines[3])
        for said in hidden {
            let peer = said.conversation == notes ? nil : "bob"
            await throwsAny("\(what): the revoked device reads what was written once it was known to be") { _ = try await self.read(said, thief, peer: peer) }
        }
        counts.hidden += hidden.count
        engines[3] = nil
        try stand.replace(heir, 9)
        engines[0] = nil; engines[1] = nil

        // The new key: chats go on, Bob writes on in the group of before, and the laptop comes back as another device.
        let storage = MemorySealedChatsStorage()
        var phone: SealedChats? = try stand.engine(heir, 9, storage: storage)
        let made = try stand.confirmed(by: heir, 10, in: dir), laptop = try stand.engine(made, 10)
        let after = ["create", "start", "commit", "groups", "archive", "archive-put", "outcomes", "copies", "copies-read", "addresses"]
        faults(["alice-9", "alice-10", "bob-2"], after)
        try await again("moving") {
            await phone!.connected(copies: true, sync: true, archive: true)
            await phone!.moveChats()
            let moved = await phone!.hasMoved
            if !moved, dice.roll(3) == 0 { phone = nil; phone = try stand.engine(heir, 9, storage: storage) }
            return moved
        }
        faults(["alice-9", "alice-10", "bob-2"], after)
        await busy([2], passes: false)
        let key = try XCTUnwrap(keys["alice"])
        for (number, chats) in [(UInt8(1), phone!), (3, laptop)] {
            let old = try MlsDevice.open(path: dir.appendingPathComponent("alice-\(number).db").path, storageKey: Data(repeating: 0x5a, count: 32))
            try await again("bringing what \(number) had") {
                await chats.connected(copies: true, sync: true, archive: true)
                return try await chats.inherit(from: old, id: Data(repeating: number, count: 16), account: key, version: 1)
            }
        }

        stand.lock.withLock { stand.faults = [:] }
        for _ in 0..<2 { for engine in [phone, laptop, engines[2]] { await engine?.connected(copies: true, sync: true, archive: true) } }
        let fresh = try stand.engine(try stand.confirmed(by: heir, 11, in: dir), 11)
        await fresh.connected(copies: true, sync: true, archive: true)
        XCTAssertGreaterThan(written.count, 5, what)
        for (index, engine) in [phone!, laptop, fresh].enumerated() {
            for said in written {
                do {
                    let words = try await read(said, engine, peer: said.conversation == notes ? nil : "bob")
                    XCTAssertEqual(words, String(decoding: said.entry, as: UTF8.self), what)
                } catch { XCTFail("\(what): device \(index) does not read what \(said.author) wrote in \(said.group == own ? "notes" : "the chat"): \(error)") }
            }
        }
        // And the chats are of the new key.
        let next = try XCTUnwrap(stand.generations["7"]?.last)
        XCTAssertNotEqual(next, group, what)
        await engines[2]?.accept(account: "alice", key: try heir.key())
        let last = try await say("дальше", by: "bob", try XCTUnwrap(engines[2]), next, chat, peer: "alice")
        for engine in [phone!, laptop, fresh] {
            let words = try await read(last, engine, peer: "bob")
            XCTAssertEqual(words, "дальше", what)
        }
    }

    /// A second replacement takes along what the first one left, with both earlier copy keys.
    func testASecondReplacementTakesAlongWhatTheFirstLeft() async throws {
        let world = try await world()
        let (_, second) = try await replaced(world)
        await second.moveChats()
        let middle = try XCTUnwrap(world.stand.generations["8"]?.last)
        let between = try await say("вторая", by: "alice", second, middle, notes, peer: nil)
        let heir = try world.stand.heir("alice", 11, in: dir)
        try await second.pass(to: heir)
        try world.stand.replace(heir, 11)
        // A device with nothing but the third key and its archive.
        let made = try world.stand.confirmed(by: heir, 12, in: dir), third = try world.stand.engine(made, 12)
        await third.connected(copies: true, sync: true, archive: true)
        XCTAssertEqual(try made.device.pastCopyKeys().map { $0.accountKeyVersion() }, [1, 2])
        let one = try await read(world.note, third, peer: nil), two = try await read(between, third, peer: nil)
        XCTAssertEqual([one, two], ["заметка", "вторая"])
        await third.moveChats()
        XCTAssertEqual(world.stand.generations["8"]?.count, 3)
        XCTAssertEqual(world.stand.generations["7"]?.count, 3)
    }

    // MARK: Whoever has the earlier key

    /// The thief has the earlier key and device. What it seals in the earlier group later is not Alice's on any device,
    /// though the server helps, and it cannot add to the archive.
    func testTheEarlierKeyWritesNothingAsAliceAfterTheReplacement() async throws {
        let world = try await world()
        let heir = try world.stand.heir("alice", 9, in: dir)
        try await world.alice.pass(to: heir)
        try world.stand.replace(heir, 9)
        let now: TimeInterval = 10_000
        let alice = try world.stand.engine(heir, 9, clock: { Date(timeIntervalSince1970: now) })
        await alice.connected(copies: true, sync: true, archive: true, seen: 10_500)
        let forged = try await say("это не Алиса", by: "alice", world.alice, world.chatGroup, chat, peer: "bob")
        // The chat has not gone on yet; what the server names a later time is not hers.
        let here = SealedPlace(message: 5, generations: [.init(group: world.chatGroup, from: 0)])
        do { _ = try await read(forged, alice, peer: "bob", at: here, when: 10_801); XCTFail("forged") } catch { XCTAssertEqual(error as? SealedFailure, .ended) }
        // One of her own that waits for its time has none yet: it opens, to be sealed anew.
        _ = try await read(world.said[0], alice, peer: "bob", when: 20_000)
        // What was said up to then is, and so is what Bob says in that group later.
        let words = try await read(world.said[0], alice, peer: "bob", at: here, when: 10_800)
        XCTAssertEqual(words, "привет")
        let his = try await say("ещё здесь", by: "bob", world.bob, world.chatGroup, chat, peer: "alice")
        let hisWords = try await read(his, alice, peer: "bob", at: here, when: 20_000)
        XCTAssertEqual(hisWords, "ещё здесь")
        // Once the chat has gone on, its place in the chat gives it away whatever time the server names.
        await alice.moveChats()
        let next = try XCTUnwrap(world.stand.generations["7"]?.last)
        let place = SealedPlace(message: 9, sent: true, generations: [.init(group: world.chatGroup, from: 0), .init(group: next, from: 4)])
        do { _ = try await read(forged, alice, peer: "bob", at: place, when: 1_000); XCTFail("forged") } catch { XCTAssertEqual(error as? SealedFailure, .ended) }

        // A record of the thief's own key counts for nothing, and takes nothing from what there is.
        let thief = try AccountKey.generate(), signer = try MlsSigner.generate()
        let cert = try thief.issueCert(accountId: "alice", accountKeyVersion: 2, deviceId: Data(repeating: 66, count: 16), signatureKey: try signer.publicKey(), kind: .full, createdAt: 0)
        let device = try MlsDevice.create(path: dir.appendingPathComponent("thief.db").path, storageKey: Data(repeating: 1, count: 32), signer: signer, cert: cert,
                                          serverKey: Data(repeating: 0x42, count: 32))
        let forger = KeyHeir(device: device, account: thief, accountID: "alice", version: 2)
        let records = try forger.sealed(try await world.alice.legacy())
        let place2 = SealedStand.place("alice", try heir.key())
        for record in records { world.stand.archives[place2, default: []].append((Int64(world.stand.next), record)); world.stand.next += 1 }
        let tablet = try world.stand.engine(try world.stand.confirmed(by: heir, 10, in: dir), 10)
        await tablet.connected(copies: true, sync: true, archive: true)
        let still = try await read(world.note, tablet, peer: nil)
        XCTAssertEqual(still, "заметка")
    }

    /// Whoever held the key of now may have said anything of who was in a past group. What this device knows of the
    /// other person decides: a key added after theirs counts for nothing, and takes nothing of theirs away.
    func testAKeyAddedToThePersonOfAPastGroupCountsForNothing() async throws {
        let world = try await world()
        let (_, alice) = try await replaced(world)
        _ = try await read(world.said[1], alice, peer: "bob")
        let bob = try XCTUnwrap(world.keys["bob"]).publicKey(), before = try AccountKey.generate().publicKey(), added = try AccountKey.generate().publicKey()
        func roster(_ keys: [Data], _ people: [String] = ["alice", "bob"]) -> RosterValue {
            RosterValue(purpose: .conversation,
                        accounts: people.map { RosterEntryValue(accountId: $0, accountKeyVersion: $0 == "bob" ? UInt32(keys.count) : 1,
                                                                accountKey: $0 == "bob" ? keys.last! : Data(repeating: 1, count: 32), role: .member) },
                        previousKeys: [.init(accountId: "alice", accountKeyVersion: 7, accountKey: added)]
                            + keys.dropLast().enumerated().reversed().map { .init(accountId: "bob", accountKeyVersion: UInt32($0.offset + 1), accountKey: $0.element) },
                        agents: [], formers: [])
        }
        func refused(_ what: String, _ expected: SealedFailure, _ roster: RosterValue, _ signer: Data) async {
            do { try await alice.trustedPast(roster, peer: "bob", signer: signer); XCTFail(what) } catch { XCTAssertEqual(error as? SealedFailure, expected, what) }
        }
        for signer in [bob, before, Data(repeating: 1, count: 32)] { try await alice.trustedPast(roster([before, bob]), peer: "bob", signer: signer) }
        for signer in [bob, before] { try await alice.trustedPast(roster([before, bob, added]), peer: "bob", signer: signer) }
        await refused("added", .keyChanged(account: "bob", key: added), roster([before, bob, added]), added)
        await refused("not his", .keyChanged(account: "bob", key: added), roster([added]), added)
        await refused("another chat", .notThisChat, roster([bob], ["alice", "carol"]), bob)
        await refused("another person too", .notThisChat, roster([bob], ["alice", "bob", "carol"]), bob)
        // Once the person here accepts a key of theirs, what it signed reads, and what they signed before does too.
        await alice.accept(account: "bob", key: added)
        for signer in [bob, added] { try await alice.trustedPast(roster([before, bob, added]), peer: "bob", signer: signer) }
    }

    /// The same in a real group: one of Alice's devices took Bob's new key into it, and this one has not accepted it. What
    /// he signed before reads on, though the archive now says of the group what that device knew.
    func testAPastGroupReadsOnWithAKeyOfThePersonThisDeviceDoesNotKnow() async throws {
        let world = try await world()
        var keys = world.keys
        var laptop: SealedChats? = try world.stand.engine("alice", 3, in: dir, keys: &keys)
        await laptop?.connected(copies: true, sync: true, archive: true)
        _ = try await read(world.said[1], try XCTUnwrap(laptop), peer: "bob")
        let heir = try world.stand.heir("alice", 9, in: dir)
        try await world.alice.pass(to: heir)
        let anew = try world.stand.engine("bob", 4, in: dir, keys: &keys, version: 2), added = try XCTUnwrap(keys["bob"]).publicKey()
        await anew.connected(copies: true, sync: true, archive: true)
        await laptop?.accept(account: "bob", key: added)
        try await laptop?.shareHistory(group: world.chatGroup, peer: "bob")
        await anew.connected(copies: true, sync: true, archive: true)
        let his = try await say("новым ключом", by: "bob", anew, world.chatGroup, chat, peer: "alice")
        laptop = nil
        try world.stand.replace(heir, 9)

        let phone = try world.stand.engine(heir, 9)
        await phone.connected(copies: true, sync: true, archive: true)
        _ = try await read(world.said[1], phone, peer: "bob")
        let made = try world.stand.confirmed(by: heir, 10, in: dir), chats = try world.stand.engine(made, 10)
        await chats.connected(copies: true, sync: true, archive: true)
        let old = try MlsDevice.open(path: dir.appendingPathComponent("alice-3.db").path, storageKey: Data(repeating: 0x5a, count: 32))
        let brought = try await chats.inherit(from: old, id: Data(repeating: 3, count: 16), account: try XCTUnwrap(keys["alice"]), version: 1)
        XCTAssertTrue(brought)
        await phone.connected(copies: true, sync: true, archive: true)
        XCTAssertEqual(try mlsPastGroupLoad(device: heir.device, groupId: world.chatGroup).roster().accounts.first { $0.accountId == "bob" }?.accountKey, added)
        for said in world.said { _ = try await read(said, phone, peer: "bob") }
        do { _ = try await read(his, phone, peer: "bob"); XCTFail("nobody here accepted that key") } catch {
            XCTAssertEqual(error as? SealedFailure, .keyChanged(account: "bob", key: added))
        }
        await phone.accept(account: "bob", key: added)
        for said in world.said { _ = try await read(said, phone, peer: "bob") }
        let words = try await read(his, phone, peer: "bob")
        XCTAssertEqual(words, "новым ключом")
    }

    /// What the account's key of now says of an earlier key's devices counts for nothing, and neither does what anyone
    /// but Bob says of his: nothing that was said before is hidden. What the earlier key itself said passes on.
    func testOnlyTheKeyOfADeviceTellsWhenItWasRevoked() async throws {
        let world = try await world()
        var keys = world.keys
        let laptop = try world.stand.engine("alice", 3, in: dir, keys: &keys)
        await laptop.connected(copies: true, sync: true, archive: true)
        let his = try await say("с ноутбука", by: "alice", laptop, world.chatGroup, chat, peer: "bob")
        await world.alice.connected(copies: true, sync: true, archive: true)
        let earlier = try XCTUnwrap(keys["alice"]), impostor = try AccountKey.generate()
        func revocation(_ key: AccountKey, _ account: String, _ version: UInt32, _ number: UInt8, _ at: UInt64) throws -> Data {
            try key.revoke(accountId: account, accountKeyVersion: version, deviceId: Data(repeating: number, count: 16), revokedAt: at)
        }
        let phone = try XCTUnwrap(world.stand.devices.first { $0.name == "alice-1" }).device
        try phone.noteRevoked(revocation: try revocation(earlier, "alice", 1, 3, 2_000))
        try phone.noteRevoked(revocation: try revocation(impostor, "bob", 1, 2, 1))

        let (heir, alice) = try await replaced(world)
        let made = try world.stand.confirmed(by: heir, 10, in: dir), tablet = try world.stand.engine(made, 10)
        await tablet.connected(copies: true, sync: true, archive: true)
        for device in [heir.device, made.device] {
            for number in [UInt8(1), 3] { try device.noteRevoked(revocation: try revocation(heir.account, "alice", 2, number, 1)) }
            try device.noteRevoked(revocation: try revocation(impostor, "bob", 1, 2, 1))
        }
        for chats in [alice, tablet] {
            for said in world.said + [his] { _ = try await read(said, chats, peer: "bob") }
            let last = try await read(his, chats, peer: "bob", when: 1_999)
            XCTAssertEqual(last, "с ноутбука")
            await throwsAny("the laptop was revoked by then") { _ = try await self.read(his, chats, peer: "bob", when: 2_000) }
            let mine = try await read(world.said[0], chats, peer: "bob", when: 9_000)
            XCTAssertEqual(mine, "привет")
        }
    }

    /// A phone hears of a revocation before or after it reads what the revoked device had changed, and starts anew. It
    /// reads on either way, puts the device out before it writes, and its key can be replaced.
    func testARevocationHeardBeforeAnEarlierChangeStopsNothing() async throws {
        for (hearsFirst, restarts) in [(false, false), (true, false), (true, true)] {
            let what = "hears first: \(hearsFirst), restarts: \(restarts)"
            dir.appendPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { dir.deleteLastPathComponent() }
            let world = try await world()
            var keys = world.keys
            let laptop = try world.stand.engine("alice", 3, in: dir, keys: &keys)
            await laptop.connected(copies: true, sync: true, archive: true)
            _ = try await read(world.said[0], laptop, peer: "bob")
            await world.alice.connected(copies: true, sync: true, archive: true)
            await world.bob.connected(copies: true, sync: true, archive: true)
            // An honest change, while the laptop was not revoked. Bob has read it and goes on.
            try await laptop.rotate(group: world.chatGroup)
            await world.bob.connected(copies: true, sync: true, archive: true)
            let said = try await say("дальше", by: "bob", world.bob, world.chatGroup, chat, peer: "alice")
            if !hearsFirst { await world.alice.connected(copies: true, sync: true, archive: true) }
            let device = try XCTUnwrap(world.stand.devices.first { $0.name == "alice-1" }).device
            try device.noteRevoked(revocation: XCTUnwrap(keys["alice"]).revoke(accountId: "alice", accountKeyVersion: 1, deviceId: Data(repeating: 3, count: 16),
                                                                               revokedAt: 2_000))
            world.stand.revoked.insert("alice-3")
            var phone = world.alice
            if restarts {
                phone = try world.stand.restarted("alice", 1, in: dir, keys: keys, storage: MemorySealedChatsStorage())
            }
            // It writes only once the laptop is out, though it is not told to do that first.
            if hearsFirst { await phone.connected(copies: true, sync: true, archive: true) }
            let mine = try await say("уже без ноутбука", by: "alice", phone, world.chatGroup, chat, peer: "bob")
            let group = try mlsGroupLoad(device: device, groupId: world.chatGroup)
            XCTAssertEqual(try group.devices().filter { $0.deviceId == Data(repeating: 3, count: 16) }.count, 0, what)
            await world.bob.connected(copies: true, sync: true, archive: true)
            let seen = try await read(mine, world.bob, peer: "alice")
            XCTAssertEqual(seen, "уже без ноутбука", what)
            let later = try await say("ещё", by: "bob", world.bob, world.chatGroup, chat, peer: "alice")
            for (message, words) in [(said, "дальше"), (later, "ещё")] {
                let read = try await read(message, phone, peer: "bob")
                XCTAssertEqual(read, words, what)
            }
            await throwsAny("the laptop reads what came after: \(what)") { _ = try await self.read(mine, laptop, peer: "bob") }
            await throwsAny("the laptop reads what Bob said after: \(what)") { _ = try await self.read(later, laptop, peer: "bob") }

            // And its key can be replaced: a device with nothing but the new one reads all of it.
            let heir = try world.stand.heir("alice", 9, in: dir)
            try await phone.pass(to: heir)
            try world.stand.replace(heir, 9)
            let fresh = try world.stand.engine(try world.stand.confirmed(by: heir, 10, in: dir), 10)
            await fresh.connected(copies: true, sync: true, archive: true)
            for (message, words) in [(world.said[0], "привет"), (said, "дальше"), (mine, "уже без ноутбука"), (later, "ещё")] {
                let read = try await read(message, fresh, peer: "bob")
                XCTAssertEqual(read, words, what)
            }
        }
    }

    /// There is no connection, or its answer is lost, or someone else's change is first, or it never ends well: nothing
    /// is sealed until the server has taken the removal, and then it is.
    func testNothingIsSealedUntilTheServerTakesTheRemoval() async throws {
        for fault in ["request", "answer", "race"] {
            dir.appendPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { dir.deleteLastPathComponent() }
            let world = try await world()
            var keys = world.keys
            let laptop = try world.stand.engine("alice", 3, in: dir, keys: &keys)
            await laptop.connected(copies: true, sync: true, archive: true)
            _ = try await read(world.said[0], laptop, peer: "bob")
            for engine in [world.alice, world.bob] { await engine.connected(copies: true, sync: true, archive: true) }
            let device = try XCTUnwrap(world.stand.devices.first { $0.name == "alice-1" }).device
            try device.noteRevoked(revocation: XCTUnwrap(keys["alice"]).revoke(accountId: "alice", accountKeyVersion: 1, deviceId: Data(repeating: 3, count: 16),
                                                                               revokedAt: 2_000))
            let bob = world.bob, group = world.chatGroup
            XCTAssertTrue(try mlsGroupLoad(device: device, groupId: group).devices().contains { $0.deviceId == Data(repeating: 3, count: 16) })
            switch fault {
            case "request": for _ in 0..<8 { world.stand.fail("alice-1", "commit", .lostRequest) }
            case "answer": for _ in 0..<8 { world.stand.fail("alice-1", "commit", .lostAnswer) }
            default: world.stand.fail("alice-1", "commit", .after { try? await bob.rotate(group: group) })
            }
            if fault != "race" {
                await throwsAny("sealed without the server's word: \(fault)") {
                    _ = try await self.say("рано", by: "alice", world.alice, group, self.chat, peer: "bob")
                }
                world.stand.lock.withLock { world.stand.faults = [:] }
            }
            let mine = try await say("вовремя", by: "alice", world.alice, group, chat, peer: "bob")
            await world.bob.connected(copies: true, sync: true, archive: true)
            let seen = try await read(mine, world.bob, peer: "alice")
            XCTAssertEqual(seen, "вовремя", fault)
            await laptop.connected(copies: true, sync: true, archive: true)
            await throwsAny("the laptop reads it: \(fault)") { _ = try await self.read(mine, laptop, peer: "bob") }
        }
    }

    /// The server had answered when the laptop came in and got the keys, and then the phone heard of its revocation, all
    /// before the answer came: it says nothing of the laptop, and the group was not read since. So with the log of one
    /// group, with the news of all, and with a server that gives no end of the log.
    func testAnAnswerFromBeforeTheRevocationIsNotTheEndOfTheLog() async throws {
        for op in ["sync", "log", "withholds"] {
            dir.appendPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { dir.deleteLastPathComponent() }
            let world = try await world(), stand = world.stand, said = world.said[0], group = world.chatGroup, chat = chat
            var keys = world.keys
            let laptop = try stand.engine("alice", 3, in: dir, keys: &keys), bob = world.bob
            let device = try XCTUnwrap(stand.devices.first { $0.name == "alice-1" }).device
            let revocation = try XCTUnwrap(keys["alice"]).revoke(accountId: "alice", accountKeyVersion: 1, deviceId: Data(repeating: 3, count: 16), revokedAt: 2_000)
            let comes: @Sendable () async -> Void = {
                await laptop.connected(copies: true, sync: true, archive: true)
                let read = { _ = try await laptop.open(.message, conversation: chat, group: group, peer: "bob", entry: said.entry, author: said.author, recordedAt: said.at, block: said.block) }
                try? await read()
                await bob.connected(copies: true, sync: true, archive: true)
                do { try await read() } catch { XCTFail("the laptop did not come in: \(error)") }
                stand.lock.withLock { _ = stand.revoked.insert("alice-3") }
                do { try device.noteRevoked(revocation: revocation) } catch { XCTFail("\(error)") }
            }
            if op == "withholds" { await comes(); stand.withholds = true } else { stand.fail("alice-1", op, .meanwhile(comes)) }
            switch op {
            case "sync": await world.alice.connected(copies: true, sync: true, archive: true)
            case "log": await world.alice.heard(group: group)
            default: await world.alice.connected(copies: true, sync: false, archive: true)
            }
            if op == "withholds" {
                await throwsAny("the log has no end") { _ = try await self.say("рано", by: "alice", world.alice, group, chat, peer: "bob") }
                stand.withholds = false
            } else {
                XCTAssertFalse(try mlsGroupLoad(device: device, groupId: group).devices().contains { $0.deviceId == Data(repeating: 3, count: 16) }, "not read yet: \(op)")
                XCTAssertThrowsError(try mlsGroupLoad(device: device, groupId: group).sealRing(), op)
            }
            let mine = try await say("не для ноутбука", by: "alice", world.alice, group, chat, peer: "bob")
            await throwsAny("the laptop reads it: \(op)") { _ = try await self.read(mine, laptop, peer: "bob") }
            await bob.connected(copies: true, sync: true, archive: true)
            let seen = try await read(mine, bob, peer: "alice")
            XCTAssertEqual(seen, "не для ноутбука", op)
        }
    }

    /// The news of all the groups come in parts, and the connection breaks between them: the first is not the end of the
    /// log, and the laptop came in with the rest.
    func testAPartOfTheNewsIsNotTheEndOfTheLog() async throws {
        let world = try await world(), stand = world.stand, group = world.chatGroup
        var keys = world.keys
        try await world.bob.rotate(group: group)
        let laptop = try stand.engine("alice", 3, in: dir, keys: &keys)
        await laptop.connected(copies: true, sync: true, archive: true)
        _ = try? await read(world.said[0], laptop, peer: "bob")
        await world.bob.connected(copies: true, sync: true, archive: true)
        _ = try await read(world.said[0], laptop, peer: "bob")
        stand.lock.withLock { _ = stand.revoked.insert("alice-3"); stand.newsMost = 1 }
        let device = try XCTUnwrap(stand.devices.first { $0.name == "alice-1" }).device
        try device.noteRevoked(revocation: XCTUnwrap(keys["alice"]).revoke(accountId: "alice", accountKeyVersion: 1, deviceId: Data(repeating: 3, count: 16),
                                                                           revokedAt: 2_000))
        let before = try mlsGroupLoad(device: device, groupId: group).epoch()
        stand.fail("alice-1", "sync", .after {})
        stand.fail("alice-1", "sync", .lostRequest)
        for _ in 0..<8 { stand.fail("alice-1", "log", .lostRequest) }
        await world.alice.connected(copies: true, sync: true, archive: true)
        let known = try mlsGroupLoad(device: device, groupId: group)
        XCTAssertEqual(try known.epoch(), before + 1, "one part was read")
        XCTAssertFalse(try known.devices().contains { $0.deviceId == Data(repeating: 3, count: 16) })
        await throwsAny("it is not read to the end") { _ = try await self.say("рано", by: "alice", world.alice, group, self.chat, peer: "bob") }
        stand.lock.withLock { stand.faults = [:] }
        let mine = try await say("не для ноутбука", by: "alice", world.alice, group, chat, peer: "bob")
        await throwsAny("the laptop reads it") { _ = try await self.read(mine, laptop, peer: "bob") }
    }

    /// A phone that has heard of a revocation still hands the keys on to a device that comes in by itself, once it has
    /// read the group; and what it read with the news of all its groups it does not read again to write.
    func testTheKeysAreHandedOnAfterARevocationToo() async throws {
        for sync in [true, false] {
            dir.appendPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { dir.deleteLastPathComponent() }
            let world = try await world()
            var keys = world.keys
            let device = try XCTUnwrap(world.stand.devices.first { $0.name == "alice-1" }).device
            let tablet = try world.stand.engine("alice", 4, in: dir, keys: &keys)
            // Nobody has their copies of the keys: only a member can hand them on.
            await tablet.connected(copies: false, sync: sync)
            await throwsAny("it has no keys yet") { _ = try await self.read(world.said[0], tablet, peer: "bob") }
            try device.noteRevoked(revocation: XCTUnwrap(keys["alice"]).revoke(accountId: "alice", accountKeyVersion: 1, deviceId: Data(repeating: 9, count: 16),
                                                                               revokedAt: 2_000))
            XCTAssertThrowsError(try mlsGroupLoad(device: device, groupId: world.chatGroup).sealRing())
            await world.alice.connected(copies: true, sync: sync, archive: true)
            XCTAssertNoThrow(try mlsGroupLoad(device: device, groupId: world.chatGroup).sealRing())
            for _ in 0..<4 { world.stand.fail("alice-1", "log", .lostRequest) }
            _ = try await say("сразу", by: "alice", world.alice, world.chatGroup, chat, peer: "bob")
            let words = try await read(world.said[0], tablet, peer: "bob")
            XCTAssertEqual(words, "привет", "sync: \(sync)")
        }
    }

    /// A thief with a device of the key of now adds to its archive. What a device has stays, a new one takes nothing
    /// that is disputed, and the archive of the next key is made anew from what there is.
    func testTheThiefOfTheNextKeyHarmsNothingThatADeviceHas() async throws {
        let world = try await world()
        let (heir, alice) = try await replaced(world)
        await alice.moveChats()
        let thief = try world.stand.confirmed(by: heir, 13, in: dir), place = SealedStand.place("alice", try heir.key())
        let other = try MlsPastCopyKey.of(account: AccountKey.generate(), accountId: "alice", accountKeyVersion: 1)
        for record in try thief.sealed(KeyLegacy(copyKeys: [other])) {
            world.stand.archives[place, default: []].append((Int64(world.stand.next), record)); world.stand.next += 1
        }
        await alice.connected(copies: true, sync: true, archive: true)
        let made = try world.stand.confirmed(by: heir, 10, in: dir), tablet = try world.stand.engine(made, 10)
        await tablet.connected(copies: true, sync: true, archive: true)
        XCTAssertEqual(try made.device.pastCopyKeys().count, 0)
        let here = try await read(world.note, tablet, peer: nil)
        XCTAssertEqual(here, "заметка")

        let third = try world.stand.heir("alice", 11, in: dir)
        try await alice.pass(to: third)
        try world.stand.replace(third, 11)
        let last = try world.stand.confirmed(by: third, 12, in: dir), phone = try world.stand.engine(last, 12)
        await phone.connected(copies: true, sync: true, archive: true)
        let mine = try MlsPastCopyKey.of(account: XCTUnwrap(world.keys["alice"]), accountId: "alice", accountKeyVersion: 1)
        let kept = try XCTUnwrap(last.device.pastCopyKeys().first { $0.accountKeyVersion() == 1 })
        XCTAssertTrue(kept.isSame(other: mine))
        for said in world.said { _ = try await read(said, phone, peer: "bob") }
    }

    /// The keys notifications are opened with are of the groups of now.
    func testTheNotificationsOfEarlierGroupsAreNotOpened() async throws {
        let world = try await world()
        let heir = try world.stand.heir("alice", 9, in: dir)
        try await world.alice.pass(to: heir)
        try world.stand.replace(heir, 9)
        let notices = MemorySealedNoticeStore()
        notices.save(group: world.chatGroup, SealedNoticeGroup(author: "bob", authorKeys: [], keys: []))
        let alice = try world.stand.engine(heir, 9, notices: notices)
        await alice.connected(copies: true, sync: true, archive: true)
        XCTAssertNil(notices.load(group: world.chatGroup))
    }

    // MARK: Moving the chats

    /// What cannot go on now stops nothing else, and is told; the connection's failure stops all, and the next one
    /// goes on where this one was.
    func testAChatThatCannotGoOnWaitsAndTheOthersDoNot() async throws {
        let world = try await world()
        var keys = world.keys
        let heir = try world.stand.heir("alice", 9, in: dir)
        try await world.alice.pass(to: heir)
        try world.stand.replace(heir, 9)
        world.stand.lose("bob")
        let alice = try world.stand.engine(heir, 9), seen = Told()
        await alice.connected(copies: true, sync: true, archive: true)
        world.stand.fail("alice-9", "start", .lostAnswer)
        await alice.moveChats { seen.add($0) }
        XCTAssertNotEqual(seen.all.last?.waiting, 1, "the connection failed first")
        await alice.connected(copies: true, sync: true, archive: true)
        await alice.moveChats { seen.add($0) }
        XCTAssertEqual(seen.all.last, .init(done: 1, total: 2, waiting: 1))
        XCTAssertEqual(world.stand.generations["7"]?.count, 1)
        XCTAssertEqual(world.stand.generations["8"]?.count, 2)
        let behind = await alice.isBehind(group: world.chatGroup, peer: "bob")
        XCTAssertTrue(behind)
        // Bob has a device again: the chat goes on when it is opened, or when something is written into it.
        _ = try world.stand.engine("bob", 5, in: dir, keys: &keys)
        let next = try await alice.writable(world.chatGroup, conversation: "7", peer: "bob")
        XCTAssertNotEqual(next, world.chatGroup)
        XCTAssertEqual(world.stand.generations["7"]?.last, next)
        let same = try await alice.writable(next, conversation: "7", peer: "bob")
        XCTAssertEqual(same, next)
        _ = try await say("снова вместе", by: "alice", alice, next, chat, peer: "bob")
    }

    /// Two hundred chats go on with few requests for packages, at the pace the gateway bears, the one on the screen
    /// first.
    func testManyChatsGoOnWithinTheLimits() async throws {
        let stand = SealedStand(), dir = dir
        stand.keepsCopies = true
        var keys: [String: AccountKey] = [:]
        let alice = try stand.engine("alice", 1, in: dir, keys: &keys)
        let bob = try stand.engine("bob", 2, in: dir, keys: &keys)
        for engine in [alice, bob] { await engine.connected(copies: true, sync: true, archive: true) }
        var groups: [Data] = []
        for chat in 1...60 { groups.append(try await alice.protect(conversation: String(chat), peer: "bob")) }
        let heir = try stand.heir("alice", 9, in: dir)
        try await alice.pass(to: heir)
        try stand.replace(heir, 9)
        let time = Time()
        let pace = SealedPace(most: 90, now: { time.now }, pause: { time.pass(0.5) })
        let next = try stand.engine(heir, 9, pace: pace)
        await next.connected(copies: true, sync: true, archive: true)
        // The one that would come last, with the second fifty of them.
        let open = try XCTUnwrap(groups.indices.max { groups[$0].lexicographicallyPrecedes(groups[$1]) })
        next.look(at: [groups[open]])
        let claims = stand.claims, asked = stand.count("alice-9"), began = time.now
        let order = Told()
        // Another chat is opened once three of them are done.
        let later = try XCTUnwrap(groups.indices.sorted { groups[$0].lexicographicallyPrecedes(groups[$1]) }.dropFirst(45).first), opened = groups[later]
        await next.moveChats {
            order.add($0)
            if $0.done == 3 { next.look(at: [opened]) }
        }
        XCTAssertEqual(stand.began.dropFirst(63).first, String(later + 1), "the one opened meanwhile")
        XCTAssertEqual(order.all.last, .init(done: 60, total: 60))
        XCTAssertEqual(stand.began.dropFirst(60).first, String(open + 1), "the one on the screen")
        XCTAssertEqual(stand.claims - claims, 2)
        let moved = stand.count("alice-9")
        await next.moveChats()
        XCTAssertEqual(stand.count("alice-9"), moved, "not gone through again")
        let requests = moved - asked, seconds = time.now - began
        XCTAssertLessThan(Double(requests), 90 * (seconds / 60 + 1) + 10, "\(requests) requests in \(seconds) s")
        let kinds = Dictionary(grouping: (stand.asked["alice-9"] ?? []).dropFirst(asked).prefix(requests)) { $0 }.mapValues(\.count).sorted { $0.key < $1.key }
        print("moving 60 chats: \(requests) requests, \(seconds) s of the gateway's time, \(kinds)")
        // Four for each chat; the stand lists two groups at a time, the server five hundred.
        XCTAssertLessThanOrEqual(requests - (kinds.first { $0.key == "groups" }?.value ?? 0), 60 * 4 + 10)
    }

    private final class Told: @unchecked Sendable {
        private let lock = NSLock()
        private var told: [SealedChats.Progress] = []
        var all: [SealedChats.Progress] { lock.withLock { told } }
        func add(_ progress: SealedChats.Progress) { lock.withLock { told.append(progress) } }
    }
    private final class Time: @unchecked Sendable {
        private let lock = NSLock()
        private var at: TimeInterval = 0
        var now: TimeInterval { lock.withLock { at } }
        func pass(_ seconds: TimeInterval) { lock.withLock { at += seconds } }
    }

    // MARK: Parts

    func testRecordsGoInPartsThatFitAndComeBackWhole() throws {
        let records = [10, 4_000, 12_000, 20_000, 60_001, 4_097, 1].enumerated().map { KeyRecord.group(Data([UInt8($0)]), Data(repeating: UInt8($0), count: $1)) }
        var upload = KeyRecordUpload(records), kept: [Data: Data] = [:], requests = 0
        while true {
            let parts = upload.next()
            if parts.isEmpty { break }
            requests += 1
            XCTAssertLessThan(parts.reduce(0) { $0 + 300 + $1.bytes.count * 4 / 3 }, 32 * 1024)
            XCTAssertEqual(Set(parts.map(\.name)).count, parts.count)
            try upload.received(parts.map { part in
                XCTAssertTrue(part.start + part.bytes.count == part.size || part.bytes.count >= 4096)
                XCTAssertEqual(kept[part.name]?.count ?? 0, part.start)
                kept[part.name, default: Data()] += part.bytes
                return kept[part.name]?.count ?? 0
            })
        }
        XCTAssertEqual(kept, Dictionary(uniqueKeysWithValues: records.map { ($0.name, $0.sealed) }))
        XCTAssertLessThan(requests, 10)

        func part(_ number: Int64, _ record: KeyRecord, _ start: Int, _ count: Int) -> KeyRecordPart {
            KeyRecordPart(record: number, kind: 1, name: record.name, digest: record.digest, size: record.sealed.count, start: start, bytes: Data(record.sealed.dropFirst(start).prefix(count)))
        }
        let a = records[0], b = records[1]
        var good = KeyRecordDownload()
        for one in [part(1, a, 0, 10), part(2, b, 0, 1_000), part(2, b, 1_000, 3_000)] { try good.take(one) }
        XCTAssertTrue(good.isWhole)
        XCTAssertEqual(good.records.map(\.record), [a, b])
        var damaged = part(1, a, 0, 10)
        damaged.bytes[3] ^= 1
        let empty = KeyRecordPart(record: 1, kind: 1, name: a.name, digest: a.digest, size: 10, start: 10, bytes: Data())
        for bad in [[damaged], [part(1, a, 5, 5)], [part(1, b, 0, 100), part(2, a, 0, 10)], [part(1, b, 0, 100), part(1, b, 200, 100)], [part(1, b, 0, 100), part(2, b, 100, 100)],
                    [part(2, a, 0, 10), part(1, b, 0, 4_000)], [part(1, a, 0, 10), empty]] {
            var download = KeyRecordDownload()
            XCTAssertThrowsError(try bad.forEach { try download.take($0) })
        }
        var half = KeyRecordDownload()
        try half.take(part(1, b, 0, 100))
        XCTAssertFalse(half.isWhole)
    }
}
