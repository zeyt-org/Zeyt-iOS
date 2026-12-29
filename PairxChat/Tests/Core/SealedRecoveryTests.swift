import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// What must not lose a group or its keys: answers that never come, an app that stops
/// halfway, two things at once, and every device of both people lost.
class SealedRecoveryTests: XCTestCase {
    /// The server tells of all the groups at once (`mls_sync`), or each is asked about by itself.
    var syncs: Bool { false }
    private var dir: URL!
    private var stand: SealedStand!
    private var accounts: [String: AccountKey] = [:]
    private let chat: Int64 = 7001

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-recovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stand = SealedStand()
        stand.keepsCopies = true
        accounts = [:]
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func device(_ account: String, _ number: UInt8, _ storage: SealedChatsStorage = MemorySealedChatsStorage()) async throws -> SealedChats {
        let engine = try stand.engine(account, number, in: dir, keys: &accounts, storage: storage)
        await engine.connected(copies: stand.keepsCopies, sync: syncs)
        return engine
    }

    private func say(_ engine: SealedChats, _ group: Data, _ peer: String?, _ id: String, _ words: String) async throws -> Data {
        try await engine.seal(.message, conversation: chat, group: group, peer: peer, entry: Data(id.utf8), content: Data(words.utf8)).block
    }

    private func read(_ engine: SealedChats, _ group: Data, _ peer: String?, _ id: String, from author: String, _ block: Data) async throws -> String {
        let opened = try await engine.open(.message, conversation: chat, group: group, peer: peer, entry: Data(id.utf8), author: author, recordedAt: 1, block: block)
        return String(decoding: opened.content, as: UTF8.self)
    }

    private func commits(_ name: String) -> [Data] { stand.lock.withLock { stand.requests.filter { $0.name == name && $0.op == "commit" }.map(\.bytes) } }

    /// Both write, and both read the other.
    private func talk(_ alice: SealedChats, _ bob: SealedChats, _ group: Data, _ id: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let toBob = try await say(alice, group, "bob", "\(id)-a", "от Алисы")
        let heard = try await read(bob, group, "alice", "\(id)-a", from: "alice", toBob)
        XCTAssertEqual(heard, "от Алисы", file: file, line: line)
        let toAlice = try await say(bob, group, "alice", "\(id)-b", "от Боба")
        let answered = try await read(alice, group, "bob", "\(id)-b", from: "bob", toAlice)
        XCTAssertEqual(answered, "от Боба", file: file, line: line)
    }

    // MARK: Answers that never come

    /// The server took the change, or never saw it: either way the device sends the same bytes again — in the same run
    /// of the app or the next — and the chat goes on with one new version.
    func testALostAnswerOrRequestIsSentAgainAsItWas() async throws {
        for (fault, restarts) in [(SealedStand.Fault.lostAnswer, false), (.lostRequest, false), (.lostAnswer, true), (.lostRequest, true)] {
            try tearDownWithError(); try setUpWithError()
            let storage = MemorySealedChatsStorage()
            var alice: SealedChats! = try await device("alice", 1, storage)
            let bob = try await device("bob", 2)
            let group = try await alice.protect(conversation: "7001", peer: "bob")
            await bob.connected(copies: true, sync: syncs)
            try await talk(alice, bob, group, "m0")
            let before = commits("alice-1").count

            stand.fail("alice-1", "commit", fault)
            do { try await alice.rotate(group: group); XCTFail("there was no answer") } catch let error as ChatError { XCTAssertEqual(error.code, 0) }
            // No connection: what is here is still read.
            if restarts {
                alice = nil
                alice = try stand.restarted("alice", 1, in: dir, keys: accounts, storage: storage)
                await alice.connected(copies: true, sync: syncs)
            }
            let sealed = try await alice.seal(.message, conversation: chat, group: group, peer: "bob", entry: Data("m1".utf8), content: Data("после".utf8))
            XCTAssertEqual(sealed.ringVersion, 2, "the change counts before anything is written")
            let words = try await read(bob, group, "alice", "m1", from: "alice", sealed.block)
            XCTAssertEqual(words, "после")
            try await talk(alice, bob, group, "m2")

            let sent = Array(commits("alice-1").dropFirst(before))
            XCTAssertGreaterThanOrEqual(sent.count, 1)
            XCTAssertEqual(Set(sent).count, 1, "the same bytes each time")
            for account in ["alice", "bob"] { XCTAssertEqual(stand.kept(group, account), [1, 2]) }
        }
    }

    /// While this device's change got nowhere, the other person's came first: this one takes theirs, and loses nothing.
    func testAChangeThatCameTooLateGivesWay() async throws {
        let alice = try await device("alice", 1), bob = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected(copies: true, sync: syncs)
        stand.fail("alice-1", "commit", .lostRequest)
        do { try await alice.rotate(group: group); XCTFail("there was no answer") } catch is ChatError {}
        try await bob.rotate(group: group)
        await alice.heard(group: group)
        try await talk(alice, bob, group, "m1")
        XCTAssertEqual(stand.lock.withLock { stand.spaces[group]?.newest }, 2, "Alice's version was never made")
    }

    /// The other person's commit reaches this device while its own waits for an answer. Read in the middle of that, it
    /// would not apply and be passed over for good.
    func testACommitThatComesWhileThisDevicesOwnIsOnItsWayIsNotLost() async throws {
        let alice = try await device("alice", 1), bob = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected(copies: true, sync: syncs)
        let heard = expectation(description: "the frame was handled")
        stand.fail("alice-1", "commit", .after {
            try? await bob.rotate(group: group)
            // The frame comes at once, and has all the time it wants before the answer.
            Task { await alice.heard(group: group); heard.fulfill() }
            try? await Task.sleep(nanoseconds: 150_000_000)
        })
        try await alice.rotate(group: group)
        await fulfillment(of: [heard], timeout: 5)
        await bob.heard(group: group)
        XCTAssertEqual(stand.lock.withLock { stand.spaces[group]?.newest }, 3, "Bob's version, then Alice's on top of it")
        try await talk(alice, bob, group, "m1")
    }

    /// What is written waits for the answer, since the change may have removed a device. What was written is read all
    /// the same, without a connection too.
    func testWithoutAnAnswerTheChatIsReadAndNotWrittenInto() async throws {
        let alice = try await device("alice", 1), bob = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected(copies: true, sync: syncs)
        let block = try await say(bob, group, "alice", "m1", "читается")
        for _ in 0..<2 { stand.fail("alice-1", "commit", .lostRequest) }
        do { try await alice.rotate(group: group); XCTFail("there was no answer") } catch is ChatError {}
        do { _ = try await say(alice, group, "bob", "m2", "x"); XCTFail("written past an unanswered change") } catch is ChatError {}
        for _ in 0..<2 { stand.fail("alice-1", "commit", .lostRequest) }
        let words = try await read(alice, group, "bob", "m1", from: "bob", block)
        XCTAssertEqual(words, "читается")
        stand.lock.withLock { stand.faults = [:] }
        try await talk(alice, bob, group, "m3")
    }

    /// The log cannot be applied at some point: the device stays there and goes on from the very same entry.
    func testAnEntryThatDoesNotApplyIsNotPassedOver() async throws {
        let storage = MemorySealedChatsStorage()
        let alice = try await device("alice", 1), bob = try await device("bob", 2, storage)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected(copies: true, sync: syncs)
        let place = storage.load().cursors
        try await alice.rotate(group: group)
        try await alice.rotate(group: group)
        let entries = stand.lock.withLock { stand.spaces[group]!.entries }
        let first = entries.count - 2
        // The first of the two is damaged on the way, and then missing.
        stand.lock.withLock { stand.spaces[group]!.entries[first].message = Data([1, 2, 3]) }
        await bob.heard(group: group)
        XCTAssertEqual(storage.load().cursors, place)
        stand.lock.withLock { stand.spaces[group]!.entries = entries; stand.spaces[group]!.entries.remove(at: first) }
        await bob.heard(group: group)
        XCTAssertEqual(storage.load().cursors, place)
        stand.lock.withLock { stand.spaces[group]!.entries = entries }
        await bob.heard(group: group)
        try await talk(alice, bob, group, "m1")
    }

    /// The ring of an epoch did not come with its commit, in this run of the app or the one before: the next look
    /// brings it, though the keys from before are still there and nobody was removed.
    func testARingThatDidNotComeIsAskedForAgain() async throws {
        for restarts in [false, true] {
            try tearDownWithError(); try setUpWithError()
            let storage = MemorySealedChatsStorage()
            let alice = try await device("alice", 1)
            var bob: SealedChats! = try await device("bob", 2, storage)
            let group = try await alice.protect(conversation: "7001", peer: "bob")
            await bob.connected(copies: true, sync: syncs)
            try await alice.rotate(group: group)
            stand.fail("bob-2", "ring", .lostAnswer)
            await bob.heard(group: group)
            if restarts {
                bob = nil
                bob = try stand.restarted("bob", 2, in: dir, keys: accounts, storage: storage)
                await bob.connected(copies: true, sync: syncs)
            }
            try await talk(alice, bob, group, "m1")
        }
    }

    /// An earlier build took the commit, not its ring, and went on: this one asks for the ring of the epoch it is in.
    func testARingAnEarlierBuildMissedIsAskedFor() async throws {
        let storage = MemorySealedChatsStorage()
        let alice = try await device("alice", 1)
        var bob: SealedChats! = try await device("bob", 2, storage)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected(copies: true, sync: syncs)
        try await alice.rotate(group: group)
        stand.fail("bob-2", "ring", .lostRequest)
        await bob.heard(group: group)
        bob = nil
        var state = storage.load()
        state.cursors[group.base64EncodedString()] = stand.lock.withLock { stand.spaces[group]!.entries.last!.seq }
        state.ringed = nil
        storage.save(state)
        bob = try stand.restarted("bob", 2, in: dir, keys: accounts, storage: storage)
        await bob.connected(copies: true, sync: syncs)
        try await talk(alice, bob, group, "m1")
    }

    /// Alice refreshes the keys and loses her phone; her new one joins, and no ring comes with that. Bob reads both
    /// commits at once and the first one's ring does not come: he does not go on to where it no longer opens.
    func testNoEpochIsLeftWithoutItsRing() async throws {
        for copies in [true, false] {
            try tearDownWithError(); try setUpWithError()
            stand.keepsCopies = copies
            var alice: SealedChats! = try await device("alice", 1)
            let bob = try await device("bob", 2)
            let group = try await alice.protect(conversation: "7001", peer: "bob")
            await bob.connected(copies: copies, sync: syncs)
            try await alice.rotate(group: group)
            let block = try await say(alice, group, "bob", "m1", "новыми ключами")
            alice = nil
            stand.lose("alice")
            let again = try await device("alice", 11)
            stand.lock.withLock { stand.faults["alice-11"] = [("copies-read", .lostRequest)] }
            _ = try? await read(again, group, "bob", "m1", from: "alice", block)
            stand.fail("bob-2", "ring", .lostRequest)
            await bob.heard(group: group)
            let words = try await read(bob, group, "alice", "m1", from: "alice", block)
            XCTAssertEqual(words, "новыми ключами")
            await again.heard(group: group)
            try await talk(again, bob, group, "m2")
        }
    }

    /// Bob has not got Alice's new version yet when he makes one: his goes after hers. Two versions with one number
    /// would split the chat, and a server without copies cannot tell them apart.
    func testANewVersionNeverTakesTheNumberOfOneNotHereYet() async throws {
        for copies in [true, false] {
            try tearDownWithError(); try setUpWithError()
            stand.keepsCopies = copies
            let alice = try await device("alice", 1), bob = try await device("bob", 2)
            let group = try await alice.protect(conversation: "7001", peer: "bob")
            await bob.connected(copies: copies, sync: syncs)
            try await alice.rotate(group: group)
            let block = try await say(alice, group, "bob", "m1", "второй версией")
            stand.fail("bob-2", "ring", .lostRequest)
            await bob.heard(group: group)
            stand.fail("bob-2", "ring", .lostRequest)
            do { try await bob.rotate(group: group); XCTFail("changed without the keys of before") } catch is ChatError {}
            try await bob.rotate(group: group)
            XCTAssertEqual(stand.lock.withLock { stand.spaces[group]?.newest }, 3)
            await alice.heard(group: group)
            let words = try await read(bob, group, "alice", "m1", from: "alice", block)
            XCTAssertEqual(words, "второй версией")
            try await talk(alice, bob, group, "m2")
        }
    }

    /// Several things want to change the group at once, and each gets its turn: none is lost, none is refused.
    func testChangesWantedAtOnceAllHappen() async throws {
        let alice = try await device("alice", 1), bob = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected(copies: true, sync: syncs)
        for _ in 0..<4 { stand.fail("alice-1", "commit", .after { try? await Task.sleep(nanoseconds: 5_000_000) }) }
        try await withThrowingTaskGroup(of: Void.self) { tasks in
            for _ in 0..<4 { tasks.addTask { try await alice.rotate(group: group) } }
            for _ in 0..<4 { tasks.addTask { await alice.heard(group: group) } }
            try await tasks.waitForAll()
        }
        XCTAssertEqual(stand.lock.withLock { stand.spaces[group]?.newest }, 5)
        await bob.heard(group: group)
        try await talk(alice, bob, group, "m1")
    }

    /// Two people with two devices each write, refresh keys and catch up all at once, while requests and answers are
    /// lost and held up and the app starts anew. When the connection is good again, every device reads every message,
    /// and both accounts have a copy of every version. The seeds make the choices the same each time; what runs first
    /// still varies.
    func testWhateverIsLostEveryDeviceEndsUpReadingEverything() async throws {
        struct Dice: RandomNumberGenerator {
            var state: UInt64
            mutating func next() -> UInt64 { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return state ^ (state >> 33) }
        }
        let names: [(account: String, number: UInt8)] = [("alice", 1), ("alice", 3), ("bob", 2), ("bob", 4)]
        let peer = ["alice": "bob", "bob": "alice"]
        // More of them for a long run: ZEYT_SEALED_SEEDS=400 swift test --filter testWhateverIsLost
        let seeds = ProcessInfo.processInfo.environment["ZEYT_SEALED_SEEDS"].flatMap(UInt64.init) ?? 6
        for seed in 1...max(1, seeds) {
            try tearDownWithError(); try setUpWithError()
            var dice = Dice(state: seed)
            let storages = names.map { _ in MemorySealedChatsStorage() }
            var engines: [SealedChats?] = [try await device("alice", 1, storages[0])]
            for index in 1..<names.count { engines.append(try await device(names[index].account, names[index].number, storages[index])) }
            let group = try await engines[0]!.protect(conversation: "7001", peer: "bob")
            for engine in engines { await engine?.connected(copies: true, sync: syncs) }
            var written: [(id: String, author: String, block: Data)] = []

            let syncs = syncs
            for round in 0..<12 {
                stand.lock.withLock { stand.newsMost = Int.random(in: 1...4, using: &dice) }
                for (account, number) in names {
                    for op in ["commit", "log", "sync", "ring", "copies", "address", "addresses"] where Int.random(in: 0..<4, using: &dice) == 0 {
                        let fault: SealedStand.Fault = [.lostRequest, .lostAnswer, .after { try? await Task.sleep(nanoseconds: 2_000_000) }].randomElement(using: &dice)!
                        stand.fail("\(account)-\(number)", op, fault)
                    }
                }
                let wanted = names.indices.map { index in (index, Int.random(in: 0..<4, using: &dice)) } + names.indices.map { ($0, Int.random(in: 0..<4, using: &dice)) }
                let chat = chat
                // Not held past this: the app that starts anew is the only one with its database.
                var running = engines
                await withTaskGroup(of: (String, String, Data)?.self) { tasks in
                    for (step, (index, what)) in wanted.enumerated() {
                        let engine = running[index]!, account = names[index].account, id = "\(round)-\(step)"
                        tasks.addTask {
                            switch what {
                            case 0: try? await engine.rotate(group: group)
                            case 1: await engine.heard(group: group)
                            case 2: await engine.connected(copies: true, sync: syncs)
                            default:
                                if let sealed = try? await engine.seal(.message, conversation: chat, group: group, peer: peer[account]!, entry: Data(id.utf8), content: Data(id.utf8)) {
                                    return (id, account, sealed.block)
                                }
                            }
                            return nil
                        }
                    }
                    for await message in tasks { if let message { written.append(message) } }
                }
                running = []
                if Int.random(in: 0..<2, using: &dice) == 0 {
                    let index = Int.random(in: 0..<names.count, using: &dice)
                    engines[index] = nil
                    engines[index] = try stand.restarted(names[index].account, names[index].number, in: dir, keys: accounts, storage: storages[index])
                }
            }

            stand.lock.withLock { stand.faults = [:] }
            for _ in 0..<3 { for engine in engines { await engine?.connected(copies: true, sync: syncs) } }
            XCTAssertGreaterThan(written.count, 5, "seed \(seed)")
            for (index, engine) in engines.enumerated() {
                for message in written {
                    do {
                        let words = try await read(engine!, group, peer[names[index].account]!, message.id, from: message.author, message.block)
                        XCTAssertEqual(words, message.id)
                    } catch { XCTFail("seed \(seed): \(names[index]) does not read \(message.id): \(error)") }
                }
            }
            let newest = stand.lock.withLock { stand.spaces[group]!.newest }
            for account in ["alice", "bob"] { XCTAssertEqual(stand.kept(group, account), Array(1...newest), "seed \(seed)") }
            try await talk(engines[1]!, engines[3]!, group, "last")
        }
    }

    // MARK: Many chats

    /// Alice with a chat with each of `count` people, of a build that kept no copies; each has come since.
    private func crowd(_ count: Int, rotations: Int = 0, _ storage: SealedChatsStorage, pace: SealedPace = .unlimited) async throws -> (alice: SealedChats, others: [(SealedChats, Data)]) {
        stand.keepsCopies = false
        let alice = try stand.engine("alice", 1, in: dir, keys: &accounts, storage: storage, pace: pace)
        var others: [(SealedChats, Data)] = []
        for index in 0..<count {
            // Only the two of a chat have keys when it is made: the stand takes them for its people.
            stand.lock.withLock { stand.keys = stand.keys.filter { $0.key == "alice" } }
            let name = "peer\(index)"
            let other = try stand.engine(name, UInt8(index + 2), in: dir, keys: &accounts)
            let group = try await alice.protect(conversation: String(8000 + index), peer: name)
            await other.connected()
            for _ in 0..<rotations { try await alice.rotate(group: group) }
            others.append((other, group))
        }
        stand.keepsCopies = true
        for (other, _) in others { await other.connected(copies: true, sync: syncs) }
        return (alice, others)
    }

    private func requests(_ name: String) -> [String] { stand.lock.withLock { defer { stand.asked[name] = [] }; return stand.asked[name] ?? [] } }

    /// However many chats there are, a connection asks about all of them at once, and puts the copies of many together.
    func testManyChatsTakeFewRequests() async throws {
        guard syncs else { throw XCTSkip("the server of before is asked about each group") }
        stand.newsMost = 1_000
        let (alice, others) = try await crowd(30, rotations: 2, MemorySealedChatsStorage())
        _ = requests("alice-1")
        // 30 chats × 2 people × 3 versions = 180 copies of ≈1.5 KB on X-Wing, 20 KB of them a request (10); the addresses of
        // 31 accounts, 25 a request.
        await alice.connected(copies: true, sync: true)
        let first = requests("alice-1")
        XCTAssertEqual(Array(first.prefix(5)), ["address", "welcomes", "sync", "addresses", "addresses"])
        XCTAssertEqual(first.dropFirst(5).filter { $0 == "copies" }.count, first.count - 5)
        XCTAssertLessThanOrEqual(first.count - 5, 180 / SealedChats.fitting(Array(repeating: KeyCopyValue(accountId: "a", ringVersion: 1, sealed: Data(count: 1_500)), count: 12)) + 1)
        for (index, (_, group)) in others.enumerated() {
            for account in ["alice", "peer\(index)"] { XCTAssertEqual(stand.kept(group, account, by: "alice-1"), [1, 2, 3]) }
        }
        await alice.connected(copies: true, sync: true)
        XCTAssertEqual(requests("alice-1"), ["address", "welcomes", "sync"])

        // Away while every chat's keys were refreshed twice: the rings come with the commits.
        for (other, group) in others { for _ in 0..<2 { try await other.rotate(group: group) } }
        _ = requests("alice-1")
        stand.newsMost = 25
        await alice.connected(copies: true, sync: true)
        let asked = requests("alice-1")
        XCTAssertEqual(asked.filter { $0 == "sync" }.count, 3)
        XCTAssertEqual(Set(asked), ["address", "welcomes", "sync", "addresses", "copies"])
        for (index, (other, group)) in others.enumerated() {
            let block = try await say(other, group, "alice", "m\(index)", "слово")
            let words = try await read(alice, group, "peer\(index)", "m\(index)", from: "peer\(index)", block)
            XCTAssertEqual(words, "слово")
        }
        XCTAssertEqual(requests("alice-1"), [], "everything was here already")
    }

    /// The gateway closes a connection that sends too much: the engine's own work waits, one group at a time, and the
    /// chat on the screen does not.
    func testTheEnginesOwnWorkKeepsWithinItsPace() async throws {
        final class Clock: @unchecked Sendable {
            let lock = NSLock(); var now: TimeInterval = 0, stopped = true
        }
        let clock = Clock()
        let pace = SealedPace(most: 6, now: { clock.lock.withLock { clock.now } },
                              pause: { clock.lock.withLock { if !clock.stopped { clock.now += 1 } }; try? await Task.sleep(nanoseconds: 100_000) })
        let (alice, others) = try await crowd(12, MemorySealedChatsStorage())
        await alice.connected(copies: true, sync: syncs)
        // A new phone of Alice's comes into every chat by itself; the keys come from her copies.
        let phone = try stand.engine("alice", 100, in: dir, keys: &accounts, pace: pace)
        await phone.connected(copies: true, sync: syncs)
        var blocks: [Data] = []
        for (index, (other, group)) in others.enumerated() { blocks.append(try await say(other, group, "alice", "m\(index)", "слово")) }
        for _ in 0..<6 { _ = try? await phone.ownGroupID() }
        XCTAssertGreaterThanOrEqual(stand.count("alice-100"), 6, "the minute's share is used up")
        let asked = stand.count("alice-100")

        let chat = chat
        let reading = others.indices.dropLast().map { index in
            let group = others[index].1, block = blocks[index]
            return Task { try await phone.open(.message, conversation: chat, group: group, peer: "peer\(index)", entry: Data("m\(index)".utf8), author: "peer\(index)", recordedAt: 1, block: block).content }
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(stand.count("alice-100"), asked, "they wait")
        let last = others.count - 1
        phone.look(at: [others[last].1])
        let shown = try await read(phone, others[last].1, "peer\(last)", "m\(last)", from: "peer\(last)", blocks[last])
        XCTAssertEqual(shown, "слово")
        // One that waits already goes on once its chat is opened.
        phone.look(at: [others[3].1])
        let opened = try await reading[3].value
        XCTAssertEqual(opened, Data("слово".utf8))
        phone.look(at: [])

        // Then time goes on, and so do they: what one group takes may pass the share, another never starts above it.
        let before = stand.count("alice-100"), most = Double(before - asked) / 2
        let began = clock.lock.withLock { clock.stopped = false; return clock.now }
        for (index, task) in reading.enumerated() { let words = try await task.value; XCTAssertEqual(words, Data("слово".utf8), "\(index)") }
        let minutes = (clock.lock.withLock { clock.now } - began) / 60
        XCTAssertLessThanOrEqual(Double(stand.count("alice-100") - before), (minutes + 1) * (5 + most))
        XCTAssertGreaterThan(minutes, 3)
    }

    /// A new connection goes through the groups from the start, and what went on for the one before ends.
    func testANewConnectionEndsTheWorkOfTheOneBefore() async throws {
        final class Gate: @unchecked Sendable { let lock = NSLock(); var open = false; var waits = 0 }
        let gate = Gate()
        let pace = SealedPace(most: 1, now: { gate.lock.withLock { gate.open } ? ProcessInfo.processInfo.systemUptime * 1e9 : 0 },
                              pause: { gate.lock.withLock { gate.waits += 1 }; try? await Task.sleep(nanoseconds: 1_000_000) })
        let storage = MemorySealedChatsStorage()
        _ = try await crowd(3, storage)
        let alice = try stand.restarted("alice", 1, in: dir, keys: accounts, storage: storage, pace: pace)
        _ = requests("alice-1")
        let first = Task { await alice.connected(copies: true, sync: syncs) }
        while gate.lock.withLock({ gate.waits }) < 3 { try await Task.sleep(nanoseconds: 1_000_000) }
        let second = Task { await alice.connected(copies: true, sync: syncs) }
        while gate.lock.withLock({ gate.waits }) < 10 { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(requests("alice-1"), ["address", "welcomes"])
        gate.lock.withLock { gate.open = true }
        await first.value
        await second.value
        let asked = requests("alice-1")
        let again = try XCTUnwrap(asked.firstIndex(of: "welcomes"), "the second went from the start"), copies = try XCTUnwrap(asked.firstIndex(of: "copies"))
        XCTAssertLessThan(again, copies, "the first ended")
    }

    /// However many records do not open before the group catches up, it does so once.
    func testOneCatchingUpServesEveryRecord() async throws {
        let alice = try await device("alice", 1), bob = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected(copies: stand.keepsCopies, sync: syncs)
        try await talk(alice, bob, group, "m0")
        try await bob.rotate(group: group)
        var blocks: [Data] = []
        for index in 1...6 { blocks.append(try await say(bob, group, "alice", "m\(index)", "слово")) }
        _ = requests("alice-1")
        let chat = chat
        let reading = blocks.enumerated().map { index, block in
            Task { try await alice.open(.message, conversation: chat, group: group, peer: "bob", entry: Data("m\(index + 1)".utf8), author: "bob", recordedAt: 1, block: block).content }
        }
        for task in reading { let words = try await task.value; XCTAssertEqual(words, Data("слово".utf8)) }
        XCTAssertEqual(requests("alice-1").filter { $0 == "log" }.count, 1)
    }

    /// While a change waits for its answer its version may never be the group's: nothing is kept of it, for another
    /// device may be giving its number to another key.
    func testAVersionWithoutAnAnswerIsNotKept() async throws {
        let alice = try await device("alice", 1), bob = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected(copies: true, sync: syncs)
        for _ in 0..<2 { stand.fail("alice-1", "commit", .lostRequest) }
        do { try await alice.rotate(group: group); XCTFail("there was no answer") } catch is ChatError {}
        try await bob.rotate(group: group)
        // She cannot settle it on this connection either, and puts nothing.
        await alice.connected(copies: true, sync: syncs)
        XCTAssertEqual(stand.kept(group, "alice", by: "alice-1"), [1])
        await alice.connected(copies: true, sync: syncs)
        try await talk(alice, bob, group, "m1")
        // What is restored is what both use.
        stand.lose("alice"); stand.lose("bob")
        let again = try await device("alice", 5)
        let block = try await say(bob, group, "alice", "m2", "слово")
        let words = try await read(again, group, "bob", "m2", from: "bob", block)
        XCTAssertEqual(words, "слово")
    }

    /// Nor is one kept that this device begins to make while the copies are on their way.
    func testAVersionBegunWhileCopiesAreMadeIsNotKept() async throws {
        stand.keepsCopies = false
        let alice = try await device("alice", 1), bob = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
        stand.keepsCopies = true
        for _ in 0..<2 { stand.fail("alice-1", "commit", .lostRequest) }
        stand.fail("alice-1", "addresses", .after {
            _ = try? await alice.rotate(group: group)
            _ = try? await bob.rotate(group: group)
        })
        await alice.connected(copies: true, sync: syncs)
        XCTAssertFalse(stand.kept(group, "alice", by: "alice-1").contains(2))
        await alice.connected(copies: true, sync: syncs)
        try await talk(alice, bob, group, "m1")
    }

    /// What the server did not keep goes again.
    func testCopiesTheServerRefusedGoAgain() async throws {
        let (alice, others) = try await crowd(2, MemorySealedChatsStorage())
        stand.refusesCopies = [others[0].1]
        await alice.connected(copies: true, sync: syncs)
        XCTAssertEqual(others.map { stand.kept($0.1, "alice", by: "alice-1") }, [[], [1]])
        stand.refusesCopies = []
        await alice.connected(copies: true, sync: syncs)
        for (index, (_, group)) in others.enumerated() {
            for account in ["alice", "peer\(index)"] { XCTAssertEqual(stand.kept(group, account, by: "alice-1"), [1]) }
        }
    }

    /// The server gives a hundred welcomes at a time, and a connection takes them all.
    func testEveryWelcomeIsTaken() async throws {
        let alice = try await device("alice", 1), bob = try await device("bob", 2)
        for index in 0..<101 { _ = try await bob.protect(conversation: String(8000 + index), peer: "alice") }
        XCTAssertEqual(stand.lock.withLock { stand.waiting["alice-1"]?.count }, 101)
        await alice.connected(copies: true, sync: syncs)
        XCTAssertEqual(stand.lock.withLock { stand.waiting["alice-1"]?.count }, 0)
    }

    /// One address that does not read is its account's trouble: the other chats' keys are kept.
    func testAnAddressThatDoesNotReadHoldsUpNobodyElse() async throws {
        let storage = MemorySealedChatsStorage()
        let (alice, others) = try await crowd(3, storage)
        stand.lock.withLock { stand.addresses["peer1"] = [Data([1, 2, 3])] }
        await alice.connected(copies: true, sync: syncs)
        XCTAssertEqual(stand.kept(others[0].1, "peer0", by: "alice-1"), [1])
        XCTAssertEqual(stand.kept(others[1].1, "peer1", by: "alice-1"), [])
        XCTAssertEqual(stand.kept(others[2].1, "peer2", by: "alice-1"), [1])
        for (_, group) in others { XCTAssertEqual(stand.kept(group, "alice", by: "alice-1"), [1]) }
    }

    // MARK: A group being made or joined

    /// The answer to the account's own group is lost, and the app may stop there: it is still one group, and other
    /// devices of the account come into it.
    func testTheOwnGroupIsMadeOnce() async throws {
        for (fault, restarts) in [(SealedStand.Fault.lostAnswer, false), (.lostRequest, false), (.lostAnswer, true), (.lostRequest, true)] {
            try tearDownWithError(); try setUpWithError()
            let storage = MemorySealedChatsStorage()
            var phone: SealedChats! = try await device("alice", 1, storage)
            stand.fail("alice-1", "create", fault)
            do { _ = try await phone.ownGroupID(); XCTFail("there was no answer") } catch is ChatError {}
            if restarts {
                phone = nil
                phone = try stand.restarted("alice", 1, in: dir, keys: accounts, storage: storage)
            }
            let own = try await phone.protect(conversation: "500", peer: nil)
            XCTAssertEqual(stand.lock.withLock { stand.spaces.count }, 1)
            let note = try await say(phone, own, nil, "n1", "заметка")
            let mac = try await device("alice", 2)
            let same = try await mac.ownGroupID()
            XCTAssertEqual(same, own)
            await phone.heard(group: own)
            let words = try await read(mac, own, nil, "n1", from: "alice", note)
            XCTAssertEqual(words, "заметка")
        }
    }

    /// «Заметки» of before copies: their keys are kept before the server lets them be protected.
    func testTheOwnGroupsKeysAreKeptBeforeNotesAreProtected() async throws {
        stand.keepsCopies = false
        let phone = try await device("alice", 1)
        let own = try await phone.ownGroupID()
        try await phone.rotate(group: own)
        stand.keepsCopies = true
        stand.fail("alice-1", "copies", .lostRequest)
        await phone.connected(copies: true, sync: syncs)
        XCTAssertEqual(stand.kept(own, "alice"), [])
        let same = try await phone.protect(conversation: "500", peer: nil)
        XCTAssertEqual(same, own)
        XCTAssertEqual(stand.kept(own, "alice"), [1, 2])
    }

    func testTwoThatNeedTheOwnGroupAtOnceGetOne() async throws {
        let phone = try await device("alice", 1)
        async let first = phone.ownGroupID()
        async let second = phone.ownGroupID()
        async let third = phone.protect(conversation: "500", peer: nil)
        let all = try await Set([first, second, third])
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(stand.lock.withLock { stand.spaces.count }, 1)
        XCTAssertEqual(stand.lock.withLock { stand.requests.filter { $0.op == "create" }.count }, 1, "asked for once")
    }

    /// Two devices of the account make the own group at once: the later one's is dropped, and it joins the other's.
    func testTheLaterOwnGroupGivesWay() async throws {
        let phone = try await device("alice", 1), mac = try await device("alice", 2)
        let made = expectation(description: "the Mac was first")
        stand.fail("alice-1", "create", .after { _ = try? await mac.ownGroupID(); made.fulfill() })
        let own = try await phone.ownGroupID()
        await fulfillment(of: [made], timeout: 5)
        let same = try await mac.ownGroupID()
        XCTAssertEqual(own, same)
        await mac.heard(group: own)
        let note = try await say(phone, own, nil, "n1", "с телефона")
        let words = try await read(mac, own, nil, "n1", from: "alice", note)
        XCTAssertEqual(words, "с телефона")
    }

    /// A new device's own way in: the answer is lost or the request is, the app may stop, someone else's commit may come
    /// first. On disk there is a group by then, and it is not taken for one the server let the device into.
    func testAWayInWithoutAnAnswerIsFinishedOrStartedAnew() async throws {
        for (fault, restarts, overtaken) in [(SealedStand.Fault.lostAnswer, false, false), (.lostRequest, false, false), (.lostAnswer, true, false),
                                             (.lostRequest, true, false), (.lostRequest, true, true), (.lostRequest, false, true)] {
            try tearDownWithError(); try setUpWithError()
            let alice = try await device("alice", 1), bob = try await device("bob", 2)
            let group = try await alice.protect(conversation: "7001", peer: "bob")
            await bob.connected(copies: true, sync: syncs)
            let block = try await say(bob, group, "alice", "m1", "до нового телефона")

            let storage = MemorySealedChatsStorage()
            var phone: SealedChats! = try await device("alice", 3, storage)
            stand.fail("alice-3", "commit", fault)
            do { _ = try await read(phone, group, "bob", "m1", from: "bob", block); XCTFail("there was no answer") } catch is ChatError {}
            if overtaken { try await bob.rotate(group: group) }
            if restarts {
                phone = nil
                phone = try stand.restarted("alice", 3, in: dir, keys: accounts, storage: storage)
                await phone.connected(copies: true, sync: syncs)
            }
            let words = try await read(phone, group, "bob", "m1", from: "bob", block)
            XCTAssertEqual(words, "до нового телефона")
            for engine in [alice, bob] { await engine.heard(group: group) }
            try await talk(phone, bob, group, "m2")
            try await talk(alice, bob, group, "m3")
        }
    }

    /// Someone else's commit comes between the group's state and this device's way in: it takes the new state.
    func testAWayInThatCameTooLateIsTakenAgain() async throws {
        let alice = try await device("alice", 1), bob = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected(copies: true, sync: syncs)
        let block = try await say(bob, group, "alice", "m1", "до нового телефона")
        let phone = try await device("alice", 3)
        for _ in 0..<2 { stand.fail("alice-3", "commit", .after { try? await bob.rotate(group: group) }) }
        let words = try await read(phone, group, "bob", "m1", from: "bob", block)
        XCTAssertEqual(words, "до нового телефона")
        await bob.heard(group: group)
        try await talk(phone, bob, group, "m2")
    }

    // MARK: Copies of the keys

    func testEveryVersionIsKeptForBothFromTheFirst() async throws {
        let storage = MemorySealedChatsStorage()
        let alice = try await device("alice", 1, storage), bob = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        XCTAssertEqual(stand.kept(group, "bob"), [1], "before Bob's device has heard of the chat")
        try await alice.rotate(group: group)
        XCTAssertEqual(stand.kept(group, "bob"), [1, 2])
        // Bob's device comes, and keeps its account's copy of both with its own word for them.
        await bob.connected(copies: true, sync: syncs)
        XCTAssertEqual(stand.kept(group, "bob", by: "bob-2"), [1, 2])
        XCTAssertEqual(stand.kept(group, "alice", by: "alice-1"), [1, 2])
        XCTAssertEqual(stand.kept(group, "alice", by: "bob-2"), [1, 2], "moved once, in case they came before Alice's address")

        // Nothing of it is sent again, by the next run of the app either.
        let uploads = stand.lock.withLock { stand.uploads }
        XCTAssertGreaterThan(uploads, 0)
        for engine in [alice, bob] { await engine.connected(copies: true, sync: syncs); await engine.heard(group: group) }
        let again = try stand.restarted("alice", 1, in: dir, keys: accounts, storage: storage)
        await again.connected(copies: true, sync: syncs)
        XCTAssertEqual(stand.lock.withLock { stand.uploads }, uploads)
        // A later version came to Bob's copy with Bob's own change: Alice's device does not send it once more.
        try await bob.rotate(group: group)
        await again.heard(group: group)
        XCTAssertEqual(stand.kept(group, "alice", by: "alice-1"), [1, 2, 3])
        XCTAssertEqual(stand.kept(group, "bob", by: "alice-1"), [1, 2])
    }

    /// Chats from before copies: every version goes to this account's, and to the other's as soon as it has an address.
    func testTheKeysOfEarlierChatsAreKeptToo() async throws {
        stand.keepsCopies = false
        let alice = try await device("alice", 1), bob = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
        try await alice.rotate(group: group)
        let own = try await alice.protect(conversation: "500", peer: nil)
        XCTAssertEqual(stand.kept(group, "alice"), [])
        XCTAssertTrue(stand.lock.withLock { stand.addresses.isEmpty })

        stand.keepsCopies = true
        // The upload does not get through the first time.
        stand.fail("alice-1", "copies", .lostRequest)
        await alice.connected(copies: true, sync: syncs)
        await alice.connected(copies: true, sync: syncs)
        XCTAssertEqual(stand.kept(group, "alice"), [1, 2])
        XCTAssertEqual(stand.kept(own, "alice"), [1])
        XCTAssertEqual(stand.kept(group, "bob"), [], "Bob has no address yet")
        // Alice alone goes on without one for him; then his app is there.
        try await alice.rotate(group: group)
        await bob.connected(copies: true, sync: syncs)
        XCTAssertEqual(stand.kept(group, "bob", by: "bob-2"), [1, 2, 3])
        await alice.connected(copies: true, sync: syncs)
        XCTAssertEqual(stand.kept(group, "bob", by: "alice-1"), [1, 2, 3])
        try await talk(alice, bob, group, "m1")
    }

    /// The copies for the other person do not get through: they go again at the next occasion, not only with the next
    /// connection.
    func testCopiesForTheOtherPersonThatDidNotGetThroughGoAgain() async throws {
        stand.keepsCopies = false
        let alice = try await device("alice", 1), bob = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
        try await alice.rotate(group: group)
        stand.keepsCopies = true
        stand.fail("bob-2", "copies", .lostRequest)
        await bob.connected(copies: true, sync: syncs)
        stand.fail("alice-1", "copies", .lostRequest)
        await alice.connected(copies: true, sync: syncs)
        XCTAssertEqual(stand.kept(group, "bob"), [])
        await alice.heard(group: group)
        XCTAssertEqual(stand.kept(group, "bob", by: "alice-1"), [1, 2])
    }

    /// An address comes between the device reading them and its change reaching the server.
    func testACopyForAnAddressThatJustCameIsMadeToo() async throws {
        stand.keepsCopies = false
        let alice = try await device("alice", 1), bob = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
        stand.keepsCopies = true
        await alice.connected(copies: true, sync: syncs)
        let syncs = syncs
        stand.fail("alice-1", "commit", .after { await bob.connected(copies: true, sync: syncs) })
        try await alice.rotate(group: group)
        XCTAssertEqual(stand.kept(group, "bob", by: "alice-1"), [2])
        // What came before is not forgotten for it.
        await alice.connected(copies: true, sync: syncs)
        XCTAssertEqual(stand.kept(group, "bob", by: "alice-1"), [1, 2])
        try await talk(alice, bob, group, "m1")
    }

    /// Without an address on the other side the keys could not be kept for them: the chat stays open, and nothing of
    /// the attempt is left.
    func testAChatWithSomeoneWithoutAnAddressStaysOpen() async throws {
        let alice = try await device("alice", 1)
        let bob = try stand.engine("bob", 2, in: dir, keys: &accounts)
        do { _ = try await alice.protect(conversation: "7001", peer: "bob"); XCTFail("protected without his copy") } catch SealedFailure.noKey {}
        XCTAssertTrue(stand.lock.withLock { stand.spaces.isEmpty && stand.chats.isEmpty })
        XCTAssertEqual(try stand.lock.withLock { try stand.devices[0].device.groups() }, [])
        await bob.connected(copies: true, sync: syncs)
        _ = try await alice.protect(conversation: "7001", peer: "bob")
        XCTAssertEqual(stand.lock.withLock { stand.chats.count }, 1)
    }

    // MARK: Every device is lost

    func testBothLoseEverythingAndComeBackToAllOfIt() async throws {
        var alice: SealedChats! = try await device("alice", 1)
        var bob: SealedChats! = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected(copies: true, sync: syncs)
        let first = try await say(bob, group, "alice", "m1", "первое")
        // A version Bob's phone never takes.
        try await alice.rotate(group: group)
        let unseen = try await say(alice, group, "bob", "m2", "пока Боба не было")
        let own = try await alice.protect(conversation: "500", peer: nil)
        let note = try await say(alice, own, nil, "n1", "заметка")
        alice = nil; bob = nil
        stand.lose("alice"); stand.lose("bob")

        // Their codes give back the account keys (`accounts`), and nothing else.
        let bobAgain = try await device("bob", 12)
        for (id, author, block, words) in [("m1", "bob", first, "первое"), ("m2", "alice", unseen, "пока Боба не было")] {
            let found = try await read(bobAgain, group, "alice", id, from: author, block)
            XCTAssertEqual(found, words)
        }
        let restored = await bobAgain.restored(group: group)
        XCTAssertEqual(restored, RestoredValue(whole: true, versions: [1, 2], missing: [], conflicting: [], refused: 0, later: 0))
        // He writes, with a new version that was kept for both before that.
        let back = try await bobAgain.seal(.message, conversation: chat, group: group, peer: "alice", entry: Data("m3".utf8), content: Data("я вернулся".utf8))
        XCTAssertEqual(back.ringVersion, 3)
        XCTAssertEqual(stand.kept(group, "alice"), [1, 2, 3])
        XCTAssertEqual(stand.kept(group, "bob", by: "bob-12"), [1, 2, 3])

        let aliceAgain = try await device("alice", 11)
        for (id, author, block, words) in [("m1", "bob", first, "первое"), ("m2", "alice", unseen, "пока Боба не было"), ("m3", "bob", back.block, "я вернулся")] {
            let found = try await read(aliceAgain, group, "bob", id, from: author, block)
            XCTAssertEqual(found, words)
        }
        let same = try await aliceAgain.protect(conversation: "500", peer: nil)
        XCTAssertEqual(same, own)
        let found = try await read(aliceAgain, own, nil, "n1", from: "alice", note)
        XCTAssertEqual(found, "заметка")
        _ = try await say(aliceAgain, own, nil, "n2", "ещё одна")
        await bobAgain.heard(group: group)
        try await talk(aliceAgain, bobAgain, group, "m4")
    }

    /// The new version after a restore gets no answer, and the app stops: the next run finishes it, and only then is
    /// anything written.
    func testARestoreIsFinishedByTheNextRunOfTheApp() async throws {
        var alice: SealedChats! = try await device("alice", 1)
        let own = try await alice.protect(conversation: "500", peer: nil)
        let note = try await say(alice, own, nil, "n1", "заметка")
        alice = nil
        stand.lose("alice")

        let storage = MemorySealedChatsStorage()
        var again: SealedChats! = try await device("alice", 11, storage)
        // Its way in goes through, then the new version's answer is lost, and so is the next one's.
        stand.fail("alice-11", "commit", .after {})
        stand.fail("alice-11", "commit", .lostAnswer)
        stand.fail("alice-11", "commit", .lostRequest)
        let words = try await read(again, own, nil, "n1", from: "alice", note)
        XCTAssertEqual(words, "заметка")
        do { _ = try await say(again, own, nil, "n2", "x"); XCTFail("written with restored keys") } catch is ChatError {}
        again = nil
        again = try stand.restarted("alice", 11, in: dir, keys: accounts, storage: storage)
        await again.connected(copies: true, sync: syncs)
        let sealed = try await again.seal(.message, conversation: chat, group: own, peer: nil, entry: Data("n2".utf8), content: Data("новая".utf8))
        XCTAssertEqual(sealed.ringVersion, 2)
        XCTAssertEqual(stand.kept(own, "alice", by: "alice-11"), [1, 2])
    }

    /// A version is missing from the copies — the last one too, which only the server's number tells of: what the
    /// others sealed is read, nothing is written, and nothing is given up. When the copy is there after all, the chat
    /// goes on.
    /// The keys are there, in a format of a later build: this one cannot read them, and must not give the group up.
    func testCopiesOfALaterBuildGiveNoGroupUp() async throws {
        let alice = try await device("alice", 1)
        let own = try await alice.protect(conversation: "500", peer: nil)
        stand.lose("alice")
        stand.lock.withLock { for n in stand.spaces[own]!.copies.indices { stand.spaces[own]!.copies[n].sealed[0] += 1 } }
        let again = try await device("alice", 11)
        for _ in 0..<2 {
            let kept = try await again.writable(own, conversation: "500", peer: nil)
            XCTAssertEqual(kept, own)
        }
        XCTAssertEqual(stand.lock.withLock { stand.own["alice"] }, own)
        let found = await again.restored(group: own)
        XCTAssertEqual(found?.later, 1)
        stand.lock.withLock { for n in stand.spaces[own]!.copies.indices { stand.spaces[own]!.copies[n].sealed[0] -= 1 } }
        await again.connected(copies: true, sync: syncs)
        _ = try await say(again, own, nil, "n1", "дальше")
    }

    /// A personal chat whose group refuses this phone while the server holds on to it: one try for each connection, for
    /// every try takes key packages of both people.
    func testARefusedChatIsTriedOnceForAConnection() async throws {
        let alice = try await device("alice", 1)
        _ = try await device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        let phone = try await device("alice", 3)
        await phone.refused(by: group)
        let claims = stand.claims
        for _ in 0..<3 {
            do { _ = try await phone.writable(group, conversation: "7001", peer: "bob"); XCTFail("came into a group that refuses it") } catch {}
        }
        XCTAssertEqual(stand.claims, claims + 1)
        await phone.connected(copies: true, sync: syncs)
        let now = try await phone.writable(group, conversation: "7001", peer: "bob")
        XCTAssertEqual(now, group, "asked anew, the group takes it")
    }

    func testWithoutOneVersionTheRestIsReadAndNothingIsWritten() async throws {
        for lost in [UInt32(1), 2, 3] {
            try tearDownWithError(); try setUpWithError()
            var alice: SealedChats! = try await device("alice", 1)
            let own = try await alice.protect(conversation: "500", peer: nil)
            var notes = [try await say(alice, own, nil, "n1", "1")]
            for n in 2...3 {
                try await alice.rotate(group: own)
                notes.append(try await say(alice, own, nil, "n\(n)", "\(n)"))
            }
            alice = nil
            stand.lose("alice")
            let all = stand.lock.withLock { stand.spaces[own]!.copies }
            stand.lock.withLock { stand.spaces[own]!.copies.removeAll { $0.version == lost } }

            let again = try await device("alice", 11)
            for n in 1...3 {
                let readable = n != lost
                do {
                    let words = try await read(again, own, nil, "n\(n)", from: "alice", notes[n - 1])
                    XCTAssertTrue(readable); XCTAssertEqual(words, "\(n)")
                } catch is GroupError { XCTAssertFalse(readable) }
            }
            let found = await again.restored(group: own)
            XCTAssertEqual(found?.whole, false)
            XCTAssertEqual(found?.missing, [lost])
            // Of a note it is said for good; another person may still hand the keys out.
            let (gone, waits) = await (again.hasNoKeys(of: own, notes: true), again.hasNoKeys(of: own, notes: false))
            XCTAssertEqual([gone, waits], [true, false])
            do { _ = try await say(again, own, nil, "n4", "x"); XCTFail("written over a missing version") } catch GroupError.NotNow {}
            XCTAssertEqual(stand.lock.withLock { stand.spaces[own]?.newest }, 3)
            // The notes do not wait for it, which may be for ever: they go on in a new group, and this one stays for reading.
            let next = try await again.writable(own, conversation: "500", peer: nil)
            XCTAssertNotEqual(next, own)
            let onward = try await say(again, next, nil, "n5", "дальше")
            let read5 = try await read(again, next, nil, "n5", from: "alice", onward)
            XCTAssertEqual(read5, "дальше")
            // Another device of the account comes into the new one and starts no third.
            let tablet = try await device("alice", 12)
            let same = try await tablet.protect(conversation: "500", peer: nil)
            XCTAssertEqual(same, next)

            stand.lock.withLock { stand.spaces[own]!.copies = all }
            await again.connected(copies: true, sync: syncs)
            let words = try await read(again, own, nil, "n\(lost)", from: "alice", notes[Int(lost) - 1])
            XCTAssertEqual(words, "\(lost)")
            let sealed = try await again.seal(.message, conversation: chat, group: own, peer: nil, entry: Data("n4".utf8), content: Data("4".utf8))
            XCTAssertEqual(sealed.ringVersion, 4)
        }
    }
}

/// The same with a server that tells of all the groups at once.
final class SealedRecoverySyncTests: SealedRecoveryTests {
    override var syncs: Bool { true }
}
