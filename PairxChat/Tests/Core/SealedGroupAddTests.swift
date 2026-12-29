import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// Bringing people into a protected group chat: who cannot come in is told
/// apart without using up anyone's key packages, named with a reason, and keeps nobody else out.
@MainActor final class SealedGroupAddTests: XCTestCase {
    private var dir: URL!
    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    /// Alice's phone with a protected group of her own, and the people she may add.
    private func group(_ people: [String]) async throws -> (stand: SealedStand, alice: SealedChats, id: Data) {
        let stand = SealedStand()
        var keys: [String: AccountKey] = [:]
        let alice = try stand.engine("alice", 1, in: dir, keys: &keys)
        for (index, name) in people.enumerated() { _ = try stand.engine(name, UInt8(index + 2), in: dir, keys: &keys) }
        let id = try await alice.protectGroup(conversation: "7", people: [.init(account: "alice", role: .owner)], profile: Data("profile".utf8))
        return (stand, alice, id)
    }
    private func members(_ alice: SealedChats, _ id: Data) async -> [String] { await alice.roster(of: id)?.accounts.map(\.accountId).sorted() ?? [] }

    @MainActor private final class Begun { var ids: [Data] = [] }
    /// Whichever answer was lost on the way, a repeat goes on with the group begun at first.
    func testAGroupIsNotMadeTwice() async throws {
        for (number, op) in ["create", "commit", "start"].enumerated() {
            for (other, fault) in [SealedStand.Fault.lostRequest, .lostAnswer].enumerated() {
                let stand = SealedStand(), place = dir.appendingPathComponent("\(number)-\(other)")
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                var keys: [String: AccountKey] = [:]
                let alice = try stand.engine("alice", 1, in: place, keys: &keys)
                _ = try stand.engine("bob", 2, in: place, keys: &keys)
                let people = [SealedChats.GroupPerson(account: "alice", role: .owner), .init(account: "bob", role: .member)]
                let begun = Begun()
                stand.fail("alice-1", op, fault)
                do {
                    _ = try await alice.protectGroup(conversation: "7", people: people, profile: Data("profile".utf8)) { begun.ids.append($0) }
                    XCTFail("\(op) had no answer")
                } catch {}
                let id = try await alice.protectGroup(conversation: "7", people: people, profile: Data("profile".utf8), left: begun.ids.first) { begun.ids.append($0) }
                XCTAssertEqual(begun.ids, [id], op)
                XCTAssertEqual(stand.lock.withLock { stand.spaces.count }, 1, op); XCTAssertEqual(stand.lock.withLock { stand.chats["7"] }, id, op)
                let all = await members(alice, id)
                XCTAssertEqual(all, ["alice", "bob"], op)
            }
        }
    }

    /// Bob lost every phone and every way back, and made a new account key: Alice's phone finds it out and brings him back in
    /// one commit, as someone new.
    func testSomeoneWithANewKeyIsBroughtBack() async throws {
        let stand = SealedStand()
        var keys: [String: AccountKey] = [:]
        let alice = try stand.engine("alice", 1, in: dir, keys: &keys, pace: stand.clock.pace)
        _ = try stand.engine("bob", 2, in: dir, keys: &keys)
        let id = try await alice.protectGroup(conversation: "7", people: [.init(account: "alice", role: .owner), .init(account: "bob", role: .member)], profile: Data("profile".utf8))
        let before = try await bob(alice, id)
        let none = await alice.returning(to: id)
        XCTAssertEqual(none, [], "his phone is in the group")

        // His old phone is taken out, and he signs in anew with a new key.
        try await alice.takeOut(Data(repeating: 2, count: 16), of: id)
        let waits = await alice.returning(to: id)
        XCTAssertEqual(waits, [], "his key is still the one the group knows")
        _ = try stand.engine("bob", 4, in: dir, keys: &keys, version: 2)
        let soon = await alice.returning(to: id)
        XCTAssertEqual(soon, [], "the directory is not asked again at once")
        while stand.clock.now < 1_700 { await stand.clock.pace.pause() }
        let back = await alice.returning(to: id)
        XCTAssertEqual(back, [.init(account: "bob", key: try XCTUnwrap(keys["bob"]).publicKey(), version: 2)])

        let refused = try await alice.addPeople(group: id, accounts: ["bob"])
        XCTAssertEqual(refused, [:])
        let after = try await bob(alice, id)
        XCTAssertEqual(after.accountKeyVersion, 2)
        XCTAssertNotEqual(after.accountKey, before.accountKey)
        XCTAssertEqual(stand.lock.withLock { stand.waiting["bob-4"]?.count }, 1, "a welcome waits for the new phone")
        let lines = await alice.groupLines(of: [id])
        XCTAssertEqual(lines.last?.joined, ["bob"], "the feed says that he came in")
    }

    /// Bob was taken out of the chat, and his phone went with another change, which left him in the roster: added again as he
    /// stands there he would not come in. He leaves the roster first, and then comes in as someone new.
    func testSomeoneLeftInTheRosterIsDroppedAndBroughtBack() async throws {
        let stand = SealedStand()
        var keys: [String: AccountKey] = [:]
        let alice = try stand.engine("alice", 1, in: dir, keys: &keys, pace: stand.clock.pace)
        _ = try stand.engine("bob", 2, in: dir, keys: &keys)
        let id = try await alice.protectGroup(conversation: "7", people: [.init(account: "alice", role: .owner), .init(account: "bob", role: .member)], profile: Data("profile".utf8))
        let was = try await bob(alice, id).joined
        let nobody = await alice.deviceless(in: id)
        XCTAssertEqual(nobody, [], "his phone is in the group")
        try await alice.takeOut(Data(repeating: 2, count: 16), of: id)
        let left = await alice.deviceless(in: id), soon = await alice.deviceless(in: id), anyway = await alice.deviceless(in: id, anyway: true)
        XCTAssertEqual(left, ["bob"]); XCTAssertEqual(soon, [], "not asked again at once"); XCTAssertEqual(anyway, ["bob"])

        let held = try await alice.dropGone(group: id, ["bob"], back: ["bob"])
        XCTAssertEqual(held, [])
        let without = await members(alice, id)
        XCTAssertEqual(without, ["alice"])
        let commits = stand.lock.withLock { stand.requests.count }
        _ = try await alice.dropGone(group: id, ["bob"])
        XCTAssertEqual(stand.lock.withLock { stand.requests.count }, commits, "nothing is left to change")

        _ = try stand.engine("bob", 4, in: dir, keys: &keys)
        let refused = try await alice.addPeople(group: id, accounts: ["bob"])
        XCTAssertEqual(refused, [:])
        let joined = try await bob(alice, id).joined
        XCTAssertGreaterThan(joined, was, "he reads what comes after")
    }

    /// An admin taken out of the chat leaves the roster only by the word of whoever brings them back, and is a member then.
    func testAnAdminTakenOutIsDroppedOnlyToBeBroughtBack() async throws {
        let stand = SealedStand()
        var keys: [String: AccountKey] = [:]
        let alice = try stand.engine("alice", 1, in: dir, keys: &keys)
        _ = try stand.engine("bob", 2, in: dir, keys: &keys)
        let id = try await alice.protectGroup(conversation: "7", people: [.init(account: "alice", role: .owner), .init(account: "bob", role: .admin)], profile: Data("profile".utf8))
        try await alice.takeOut(Data(repeating: 2, count: 16), of: id)
        let held = try await alice.dropGone(group: id, ["bob"])
        XCTAssertEqual(held, ["bob"], "not on the server's word")
        let none = try await alice.dropGone(group: id, ["bob"], back: ["bob"])
        XCTAssertEqual(none, [])
    }

    /// While the owner has a phone in the group nobody replaces them, and there is nothing to call off.
    func testAnOwnerWithAPhoneIsNotReplaced() async throws {
        let (_, alice, id) = try await group([])
        let stands = await alice.succession(in: id)
        XCTAssertEqual(stands, GroupSuccession())
        do { try await alice.beginSuccession(group: id); XCTFail("the owner replaced themselves") } catch {}
        let calledOff = await alice.keepOwnership(of: id)
        XCTAssertFalse(calledOff)
    }

    /// The group does not take this phone now and may later: its messages are tried again, not called false.
    func testAGroupThatDoesNotTakeThePhoneYetIsTriedAgain() async throws {
        let (_, alice, id) = try await group([])
        let block = try await alice.seal(.message, conversation: 7, group: id, peer: SealedChats.groupChat, entry: Data("m".utf8), content: Data("x".utf8)).block
        let stand = SealedStand()
        var keys: [String: AccountKey] = [:]
        let phone = try stand.engine("bob", 9, in: dir, keys: &keys)
        await phone.refused(by: id)
        do {
            _ = try await phone.open(.message, conversation: 7, group: id, peer: SealedChats.groupChat, entry: Data("m".utf8), author: "alice", recordedAt: 1, block: block)
            XCTFail("it is not in the group")
        } catch { XCTAssertEqual(error as? SealedFailure, .unavailable) }
    }

    func testWhoIsReadyIsAskedWithoutTakingPackages() async throws {
        let (stand, alice, _) = try await group(["bob", "carol", "dave"])
        stand.unready = ["carol": .noDevice]
        let before = stand.claims
        let missing = try await alice.notReady(["alice", "bob", "carol"])
        XCTAssertEqual(missing, ["carol": .noDevice])
        XCTAssertEqual([stand.claims, stand.questions], [before, 1], "nobody's packages are used up")

        // Where the server keeps copies of keys, someone without an address cannot be in it either.
        await alice.connected(copies: true)
        stand.addresses["bob"] = [Data([1])]
        let without = try await alice.notReady(["bob", "carol", "dave"])
        XCTAssertEqual(without, ["carol": .noDevice, "dave": .outdated])
        XCTAssertEqual(stand.claims, before)
    }

    /// A directory of before the question: as until now, by a package of each.
    func testAnEarlierDirectoryIsAskedAsBefore() async throws {
        let (stand, alice, _) = try await group(["bob", "carol"])
        stand.devices.removeAll { $0.account == "carol" }
        let before = stand.claims
        let missing = try await alice.notReady(["bob", "carol", "nobody"])
        XCTAssertEqual(missing, ["carol": .outdated, "nobody": .noKey])
        XCTAssertEqual(stand.claims, before + 1)
    }

    func testOneWithAPackageTheGroupDoesNotTakeKeepsNobodyOut() async throws {
        let (stand, alice, id) = try await group(["bob", "carol", "dave", "erin"])
        stand.unfit = ["carol"]
        let refused = try await alice.addPeople(group: id, accounts: ["bob", "carol", "dave", "erin", "nobody"])
        XCTAssertEqual(refused, ["carol": .outdated, "nobody": .noKey])
        let inside = await members(alice, id)
        XCTAssertEqual(inside, ["alice", "bob", "dave", "erin"])

        // Once her app is updated she comes in, and those who are in already are no one's failure.
        stand.unfit = []
        let later = try await alice.addPeople(group: id, accounts: ["bob", "carol"])
        XCTAssertEqual(later, [:])
        let all = await members(alice, id)
        XCTAssertEqual(all, ["alice", "bob", "carol", "dave", "erin"])
    }

    func testOneWhoLetsNobodyAddThemKeepsNobodyOut() async throws {
        let (stand, alice, id) = try await group(["bob", "carol", "dave"])
        stand.unwelcome = ["dave"]
        let claims = stand.claims
        let refused = try await alice.addPeople(group: id, accounts: ["bob", "carol", "dave"])
        XCTAssertEqual(refused, ["dave": .notAllowed])
        let inside = await members(alice, id)
        XCTAssertEqual(inside, ["alice", "bob", "carol"])
        XCTAssertEqual(stand.claims, claims + 1, "the packages are asked for once")
        // Alone, too: a reason, not a failure.
        let alone = try await alice.addPeople(group: id, accounts: ["dave"])
        XCTAssertEqual(alone, ["dave": .notAllowed])
    }

    /// A hundred people at once, some of whom let nobody here add them: the server says only that the commit was refused.
    /// Whatever the app does to tell them apart ends, and stays within what the gateway lets a connection ask.
    private func crowd(_ unwelcome: [Int], people count: Int = 100, inside: Int = 0) async throws -> (refused: [String: GroupRefusal], inside: Set<String>, minute: Int, all: Int, commits: Int, seconds: TimeInterval) {
        let stand = SealedStand()
        stand.keepsCopies = true
        var keys: [String: AccountKey] = [:]
        let alice = try stand.engine("alice", 1, in: dir, keys: &keys, pace: stand.clock.pace)
        let names = (0..<(count + inside)).map { String(format: "p%03d", $0) }
        for name in names {
            _ = try stand.engine(name, 1, in: dir, keys: &keys)
            stand.addresses[name] = [try XCTUnwrap(keys[name]).copyAddress(accountId: name, accountKeyVersion: 1)]
        }
        await alice.connected(copies: true)
        let already = names.suffix(inside).map { SealedChats.GroupPerson(account: $0, role: .member) }
        let id = try await alice.protectGroup(conversation: "7", people: [.init(account: "alice", role: .owner)] + already, profile: Data("profile".utf8))
        stand.unwelcome = Set(unwelcome.map { names[$0] })
        for _ in 0..<120 { await stand.clock.pace.pause() }
        let before = (stand.gateway("alice-1").all, stand.asked["alice-1"]?.filter { $0 == "commit" }.count ?? 0, stand.clock.now)
        let refused = try await alice.addPeople(group: id, accounts: Array(names.prefix(count)))
        let after = stand.gateway("alice-1")
        let roster = Set(await members(alice, id)).subtracting(["alice"]).subtracting(names.suffix(inside))
        XCTAssertTrue(roster.isDisjoint(with: refused.keys))
        XCTAssertEqual(roster.union(refused.keys), Set(names.prefix(count)), "everyone is in or named")
        return (refused, roster, after.minute, after.all - before.0, (stand.asked["alice-1"]?.filter { $0 == "commit" }.count ?? 0) - before.1, stand.clock.now - before.2)
    }

    private func told(_ unwelcome: [Int], people count: Int = 100, inside: Int = 0) async throws -> (refused: [String: GroupRefusal], inside: Set<String>, seconds: TimeInterval) {
        let ended = try await crowd(unwelcome, people: count, inside: inside)
        print("crowd: \(count) people, \(unwelcome.count) refused, \(inside) inside: \(ended.commits) commits, \(ended.all) frames, \(ended.minute) in the busiest minute, \(ended.seconds) s waited, \(ended.inside.count) came in, undecided \(ended.refused.values.filter { $0 != .notAllowed }.count)")
        XCTAssertLessThanOrEqual(ended.minute, 180, "the gateway closes the connection")
        XCTAssertLessThanOrEqual(ended.seconds, 180)
        return (ended.refused, ended.inside, ended.seconds)
    }
    private func names(_ numbers: [Int]) -> [String: GroupRefusal] { Dictionary(uniqueKeysWithValues: numbers.map { (String(format: "p%03d", $0), .notAllowed) }) }

    /// As people do it: ten at once into a group of sixty. Nobody waits.
    func testOneRefusalAmongTenIsFoundAtOnce() async throws {
        let ended = try await told([6], people: 10, inside: 60)
        XCTAssertEqual(ended.refused, names([6]))
        XCTAssertEqual(ended.seconds, 0)
    }
    /// While the app waits for the gateway's minute, the group is not held: another admin's change comes in between.
    func testTheGroupIsNotHeldWhileItWaits() async throws {
        let stand = SealedStand()
        var keys: [String: AccountKey] = [:]
        let pauses = Pauses()
        let pace = SealedPace(most: SealedPace.app.most, now: stand.clock.pace.now) { await stand.clock.pace.pause(); await pauses.ran() }
        let alice = try stand.engine("alice", 1, in: dir, keys: &keys, pace: pace)
        for name in ["bob", "carol", "dave"] { _ = try stand.engine(name, 2, in: dir, keys: &keys) }
        let id = try await alice.protectGroup(conversation: "7", people: [.init(account: "alice", role: .owner)], profile: Data("profile".utf8))
        stand.unwelcome = ["bob"]
        // The minute is all but used up when the first commit is refused, so the halves have to wait.
        await alice.spend(SealedPace.room)
        await pauses.then { try? await alice.setRole(group: id, account: "alice", role: .owner) }
        let refused = try await alice.addPeople(group: id, accounts: ["bob", "carol", "dave"])
        XCTAssertEqual(refused, ["bob": .notAllowed])
        let done = await pauses.done
        XCTAssertTrue(done, "what else there was to do in the group did not wait for the end")
        XCTAssertGreaterThan(stand.clock.now, 1050)
    }
    private actor Pauses {
        private var work: (@Sendable () async -> Void)?
        var done = false
        func then(_ work: @escaping @Sendable () async -> Void) { self.work = work }
        func ran() async {
            guard let work else { return }
            self.work = nil
            await work()
            done = true
        }
    }
    func testAHundredPeopleComeInWithOneCommit() async throws {
        let ended = try await told([])
        XCTAssertEqual(ended.refused, [:])
    }
    func testOneRefusalAmongAHundredIsFound() async throws {
        let ended = try await told([50])
        XCTAssertEqual(ended.refused, names([50]))
    }
    func testOneRefusalAmongAHundredIsFoundInABigGroup() async throws {
        let ended = try await told([50], inside: 150)
        XCTAssertEqual(ended.refused, names([50]))
    }
    func testAFewRefusalsAmongAHundredAreFound() async throws {
        let ended = try await told([3, 50, 51, 97])
        XCTAssertEqual(ended.refused, names([3, 50, 51, 97]))
    }
    /// Everyone refuses: it ends all the same, and whoever it had no time to tell apart is named with the rest.
    func testAHundredRefusalsEnd() async throws {
        let ended = try await told(Array(0..<100))
        XCTAssertEqual([ended.inside.count, ended.refused.count], [0, 100])
        XCTAssertTrue(ended.refused.values.contains(.notAllowed))
    }

    /// The connection breaks before anyone is in: an error, as before, and the change is ended when it is asked again.
    func testABrokenConnectionBeforeAnyoneIsIn() async throws {
        let (stand, alice, id) = try await group(["bob", "carol"])
        stand.fail("alice-1", "commit", .lostRequest)
        do { _ = try await alice.addPeople(group: id, accounts: ["bob", "carol"]); XCTFail("nobody came in") } catch {}
        let empty = await members(alice, id)
        XCTAssertEqual(empty, ["alice"])
        let again = try await alice.addPeople(group: id, accounts: ["bob", "carol"])
        XCTAssertEqual(again, [:])
        let all = await members(alice, id)
        XCTAssertEqual(all, ["alice", "bob", "carol"])
    }

    /// Carol's package splits the commit: Bob is in with the first one, and the second gets no answer. Those who are in
    /// are not lost with an error, and the rest are named.
    func testABrokenConnectionAfterSomeoneIsIn() async throws {
        let (stand, alice, id) = try await group(["bob", "carol", "dave", "erin"])
        stand.unfit = ["carol"]
        stand.fail("alice-1", "commit", .after {}); stand.fail("alice-1", "commit", .lostAnswer)
        let people = ["bob", "carol", "dave", "erin"]
        let refused = try await alice.addPeople(group: id, accounts: people)
        XCTAssertEqual(refused, ["carol": .outdated, "dave": .failed, "erin": .failed])
        // Asked again, the commit that had no answer is found taken.
        let again = try await alice.addPeople(group: id, accounts: people)
        XCTAssertEqual(again, ["carol": .outdated])
        let all = await members(alice, id)
        XCTAssertEqual(all, ["alice", "bob", "dave", "erin"])
    }

    func testTheWordsNameEveryoneByTheirReason() throws {
        XCTAssertNil(ChatStore.refusedNotice([]))
        let notice = try XCTUnwrap(ChatStore.refusedNotice([("Анна", .outdated), ("Борис", .noKey), ("Вера", .outdated), ("Глеб", .noDevice), ("Дина", .notAllowed), ("Егор", .failed)], bots: ["Квиз"]))
        XCTAssertEqual(notice.split(separator: "\n").map(String.init), [
            Strings.GroupAdd.outdated("Анна, Вера"), Strings.GroupAdd.noKey("Борис"), Strings.GroupAdd.noDevice("Глеб"),
            Strings.GroupAdd.notAllowed("Дина"), Strings.GroupAdd.failed("Егор"), Strings.GroupAdd.bots("Квиз"),
        ])
    }

    func testALongListOfNamesIsCutShort() throws {
        let many = (1...9).map { ("И\($0)", GroupRefusal.undecided) }
        XCTAssertEqual(ChatStore.refusedNotice(many), Strings.GroupAdd.undecided(Strings.GroupAdd.more("И1, И2, И3, И4, И5", 4)))
        XCTAssertEqual(ChatStore.refusedNotice(Array(many.prefix(6))), Strings.GroupAdd.undecided("И1, И2, И3, И4, И5, И6"))
    }

    /// The directory's requests as they go: 100 accounts at once, its words, and a service that does not know the question.
    func testTheDirectoryIsAskedInParts() async throws {
        actor Asked { var all: [(String, [String: Any])] = []; func add(_ path: String, _ body: [String: Any]) { all.append((path, body)) } }
        let asked = Asked()
        func directory(_ answer: @escaping @Sendable (String, [String]) throws -> [String: Any]) -> KeysSealedDirectory {
            KeysSealedDirectory(api: KeysAPI { _, path, body in
                let json = try JSONSerialization.jsonObject(with: body ?? Data("{}".utf8)) as? [String: Any] ?? [:]
                await asked.add(path, json)
                return try JSONSerialization.data(withJSONObject: try answer(path, json["account_ids"] as? [String] ?? []))
            }, device: Data([9]))
        }
        let accounts = (0..<230).map { "a\($0)" }
        let words = ["a0": "no_key", "a1": "no_device", "a2": "outdated", "a3": "no_packages", "a229": "a word of a later service"]
        let missing = try await directory { _, ids in ["accounts": ids.map { ["account_id": $0, "state": words[$0] ?? "ready"] }] }.notReady(accounts)
        XCTAssertEqual(missing, ["a0": .noKey, "a1": .noDevice, "a2": .outdated, "a3": .outdated, "a229": .outdated])
        var sent = await asked.all
        XCTAssertEqual(sent.map(\.0), Array(repeating: "/keys/packages/ready", count: 3))
        XCTAssertEqual(sent.map { ($0.1["account_ids"] as? [String] ?? []).count }, [100, 100, 30])
        XCTAssertEqual(sent.compactMap { $0.1["purpose"] as? String }, ["group", "group", "group"])

        let earlier = try await directory { _, _ in throw ApiError(message: "", status: 404) }.notReady(["a0"])
        XCTAssertNil(earlier)
        // An answer that leaves someone out is broken: they are not «ready».
        do { _ = try await directory { _, _ in ["accounts": [Any]()] }.notReady(["a0"]); XCTFail("a broken answer") } catch {}

        let given = try await directory { _, ids in ["packages": ids.map { ["account_id": $0, "device_id": "09\($0 == "a0" ? "" : "01")", "package": "AA=="] }] }.groupPackages(of: accounts)
        XCTAssertEqual(given.count, 229, "this device's own is left out")
        sent = await asked.all
        XCTAssertEqual(sent.suffix(3).map { $0.1["purpose"] as? String }, ["group", "group", "group"])
    }
}

extension SealedChats {
    /// As if this many requests had just gone.
    func spend(_ count: Int) { connection.asks(more: count) }
}

private func bob(_ engine: SealedChats, _ id: Data) async throws -> RosterEntryValue {
    let roster = await engine.roster(of: id)
    return try XCTUnwrap(roster?.accounts.first { $0.accountId == "bob" })
}

extension SealedChats {
    func takeOut(_ device: Data, of id: Data) async throws {
        _ = try await alone(id) { try await change(id) { try $0.removeDevices(deviceIds: [device]) } }
    }
}
