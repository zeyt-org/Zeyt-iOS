import XCTest
import ZeytCrypto
@testable import PairxChatCore

final class SealedChatsTests: XCTestCase {
    private var dir: URL!
    private var stand: SealedStand!
    private var accounts: [String: AccountKey] = [:]

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-sealed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stand = SealedStand()
        accounts = [:]
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func device(_ account: String, _ number: UInt8, storage: SealedChatsStorage = MemorySealedChatsStorage()) throws -> SealedChats {
        try stand.engine(account, number, in: dir, keys: &accounts, storage: storage)
    }

    private let chat: Int64 = 7001
    private func entry(_ id: String) -> Data { Data(id.utf8) }

    func testTwoPeopleProtectAChatAndReadEachOther() async throws {
        let alice = try device("alice", 1), bob = try device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()

        let hello = try await alice.seal(.message, conversation: chat, group: group, peer: "bob", entry: entry("m1"), content: Data("привет".utf8))
        let read = try await bob.open(.message, conversation: chat, group: group, peer: "alice", entry: entry("m1"), author: "alice", recordedAt: 1_000, block: hello.block)
        XCTAssertEqual(read.content, Data("привет".utf8))
        XCTAssertEqual(read.deviceID, Data(repeating: 1, count: 16))
        let answer = try await bob.seal(.message, conversation: chat, group: group, peer: "alice", entry: entry("m2"), content: Data("и вам".utf8))
        let back = try await alice.open(.message, conversation: chat, group: group, peer: "bob", entry: entry("m2"), author: "bob", recordedAt: 1_000, block: answer.block)
        XCTAssertEqual(back.content, Data("и вам".utf8))

        // The server says Bob wrote Alice's message, or gives it for another message.
        do {
            _ = try await bob.open(.message, conversation: chat, group: group, peer: "alice", entry: entry("m1"), author: "bob", recordedAt: 1_000, block: hello.block)
            XCTFail("another author")
        } catch GroupError.Unverified {} catch { XCTFail("\(error)") }
        do {
            _ = try await bob.open(.message, conversation: chat, group: group, peer: "alice", entry: entry("m9"), author: "alice", recordedAt: 1_000, block: hello.block)
            XCTFail("another message")
        } catch GroupError.Undecryptable {} catch { XCTFail("\(error)") }
        // And a group that is not this chat's is refused before anything is opened with it.
        do {
            _ = try await bob.open(.message, conversation: chat, group: group, peer: "carol", entry: entry("m1"), author: "alice", recordedAt: 1_000, block: hello.block)
            XCTFail("another chat")
        } catch SealedFailure.notThisChat {} catch { XCTFail("\(error)") }
    }

    /// What the notification extension does: the push of a protected chat's
    /// message is opened with the notice key the app left, and with nothing else of the chat.
    func testANotificationIsOpenedWithItsNoticeKeyAlone() async throws {
        let left = MemorySealedNoticeStore()
        let alice = try device("alice", 1)
        let bob = try stand.engine("bob", 2, in: dir, keys: &accounts, notices: left)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
        // Bob's app reads the chat once: from then on the keys wait for the extension.
        let first = try await alice.seal(.message, conversation: chat, group: group, peer: "bob", entry: entry("m0"), content: Data("x".utf8))
        _ = try await bob.open(.message, conversation: chat, group: group, peer: "alice", entry: entry("m0"), author: "alice", recordedAt: 1_000, block: first.block)
        let kept = try XCTUnwrap(left.load(group: group))
        XCTAssertEqual(kept.author, "alice")
        XCTAssertEqual(kept.keys.map(\.version), [1])

        let notice = try await alice.seal(.notice, conversation: chat, group: group, peer: "bob", entry: entry("m1"), content: try SealedContent.notice("ужин в восемь?"))
        let message = try await alice.seal(.message, conversation: chat, group: group, peer: "bob", entry: entry("m1"), content: try SealedContent(sentAt: 1, text: "ужин в восемь?").encoded())
        func push(_ change: (inout [String: String]) -> Void = { _ in }) -> [String: String] {
            var data = ["type": "chat", "account": "bob", "conversation_id": "7001", "message_id": "9001", "sent_at": "1000", "sender_name": "Алиса",
                        "sender_account": "alice", "text": "Новое сообщение", "e2ee_group": group.base64EncodedString(), "e2ee_entry": "m1",
                        "e2ee_notice": notice.block.base64EncodedString()]
            change(&data)
            return data
        }
        XCTAssertEqual(SealedNotices.text(push(), store: left), "ужин в восемь?")
        XCTAssertEqual(ChatPushNotice.from(push(), account: "bob", showsText: true, notices: left)?.body, "ужин в восемь?")
        // «Показывать текст» off, or no keys here: the safe words.
        XCTAssertEqual(ChatPushNotice.from(push(), account: "bob", showsText: false, notices: left)?.body, Strings.Push.newMessage)
        XCTAssertEqual(ChatPushNotice.from(push(), account: "bob", showsText: true, notices: MemorySealedNoticeStore())?.body, Strings.Push.newMessage)
        XCTAssertEqual(ChatPushNotice.from(push(), account: "bob", showsText: true)?.body, Strings.Push.newMessage)
        // They are this app's: whatever the server wrote beside the block is not shown.
        XCTAssertEqual(ChatPushNotice.from(push { $0["text"] = "подделка" }, account: "bob", showsText: true)?.body, Strings.Push.newMessage)

        // The server cannot pass the notice for another message, another chat or another author, nor the message
        // itself for its notice; and what is not a block opens nothing.
        XCTAssertNil(SealedNotices.text(push { $0["e2ee_entry"] = "m2" }, store: left))
        XCTAssertNil(SealedNotices.text(push { $0["conversation_id"] = "7002" }, store: left))
        XCTAssertNil(SealedNotices.text(push { $0["sender_account"] = "mallory" }, store: left))
        XCTAssertNil(SealedNotices.text(push { $0["e2ee_notice"] = message.block.base64EncodedString() }, store: left))
        XCTAssertNil(SealedNotices.text(push { $0["e2ee_notice"] = Data(repeating: 7, count: 300).base64EncodedString() }, store: left))
        XCTAssertNil(SealedNotices.text(push { $0["e2ee_group"] = Data(repeating: 9, count: 32).base64EncodedString() }, store: left))
        // A notice key is not the chat's key: it opens no message.
        let key = try XCTUnwrap(kept.keys.first?.key)
        XCTAssertThrowsError(try recordNoticeOpen(noticeKey: key, expectedRingVersion: 1, groupId: group, conversationId: chat, entryId: entry("m1"), author: "alice",
                                                  accountKeys: kept.authorKeys, revokedDevices: [], recordedAt: 1_000, block: message.block))

        // After a planned refresh of the keys the new version's key is there as well.
        try await alice.rotate(group: group)
        await bob.heard(group: group)
        let later = try await alice.seal(.notice, conversation: chat, group: group, peer: "bob", entry: entry("m3"), content: try SealedContent.notice("после обновления ключей"))
        XCTAssertEqual(left.load(group: group)?.keys.map(\.version), [1, 2])
        XCTAssertEqual(SealedNotices.text(push { $0["e2ee_entry"] = "m3"; $0["e2ee_notice"] = later.block.base64EncodedString() }, store: left), "после обновления ключей")

        // A revoked device of Alice's cannot open notifications even while its ring version's key is still kept.
        let aliceKey = try XCTUnwrap(accounts["alice"])
        let revocation = try aliceKey.revoke(accountId: "alice", accountKeyVersion: 1, deviceId: Data(repeating: 1, count: 16), revokedAt: 999)
        try XCTUnwrap(stand.devices.first { $0.name == "bob-2" }?.device).noteRevoked(revocation: revocation)
        await bob.connected()
        XCTAssertEqual(left.load(group: group)?.revoked, [.init(deviceId: Data(repeating: 1, count: 16), revokedAt: 999)])
        XCTAssertNil(SealedNotices.text(push { $0["e2ee_entry"] = "m3"; $0["e2ee_notice"] = later.block.base64EncodedString() }, store: left))
    }

    func testOfTwoDevicesStartingAtOnceTheSecondTakesTheFirstsGroup() async throws {
        let alice = try device("alice", 1), bob = try device("bob", 2)
        let first = try await alice.protect(conversation: "7001", peer: "bob")
        // Bob's device opens the chat a moment later, before it heard of Alice's group.
        let second = try await bob.protect(conversation: "7001", peer: "alice")
        XCTAssertEqual(second, first)
        let block = try await bob.seal(.message, conversation: chat, group: second, peer: "alice", entry: entry("m1"), content: Data("x".utf8)).block
        let read = try await alice.open(.message, conversation: chat, group: first, peer: "bob", entry: entry("m1"), author: "bob", recordedAt: 1, block: block)
        XCTAssertEqual(read.content, Data("x".utf8))
    }

    func testANewPhoneJoinsByItselfAndReadsTheHistory() async throws {
        let alice = try device("alice", 1), bob = try device("bob", 2)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
        let old = try await bob.seal(.message, conversation: chat, group: group, peer: "alice", entry: entry("m1"), content: Data("до нового телефона".utf8)).block

        // Alice's new phone: it was not there when the group was made, so nobody welcomed it.
        let phone = try device("alice", 3)
        do {
            _ = try await phone.open(.message, conversation: chat, group: group, peer: "bob", entry: entry("m1"), author: "bob", recordedAt: 1, block: old)
            XCTFail("it has joined, but nobody has sealed the ring for its epoch yet")
        } catch {}
        // Any device that is there sees it come in and seals the ring for the new epoch.
        await bob.heard(group: group)
        let read = try await phone.open(.message, conversation: chat, group: group, peer: "bob", entry: entry("m1"), author: "bob", recordedAt: 1, block: old)
        XCTAssertEqual(read.content, Data("до нового телефона".utf8))
        // And what it writes the others read.
        await alice.heard(group: group)
        let new = try await phone.seal(.message, conversation: chat, group: group, peer: "bob", entry: entry("m2"), content: Data("с нового".utf8)).block
        let seen = try await bob.open(.message, conversation: chat, group: group, peer: "alice", entry: entry("m2"), author: "alice", recordedAt: 1, block: new)
        XCTAssertEqual(seen.deviceID, Data(repeating: 3, count: 16))
    }

    func testNotesAndDraftsAreSealedByTheAccountsOwnGroup() async throws {
        let phone = try device("alice", 1), mac = try device("alice", 2)
        let own = try await phone.protect(conversation: "500", peer: nil)
        // The Mac asks for its own group too and gets the phone's.
        let same = try await mac.protect(conversation: "500", peer: nil)
        XCTAssertEqual(same, own)
        let note = try await phone.seal(.message, conversation: 500, group: own, peer: nil, entry: entry("n1"), content: Data("заметка".utf8)).block
        let read = try await mac.open(.message, conversation: 500, group: own, peer: nil, entry: entry("n1"), author: "alice", recordedAt: 1, block: note)
        XCTAssertEqual(read.content, Data("заметка".utf8))
        let draftID = Data(repeating: 9, count: 16)
        let draft = try await mac.seal(.draft, conversation: chat, group: own, peer: nil, entry: draftID, content: Data("черновик".utf8)).block
        let opened = try await phone.open(.draft, conversation: chat, group: own, peer: nil, entry: draftID, author: "alice", recordedAt: 1, block: draft)
        XCTAssertEqual(opened.content, Data("черновик".utf8))
    }

    func testAChangedAccountKeyIsNotTakenSilently() async throws {
        let storage = MemorySealedChatsStorage()
        let alice = try device("alice", 1, storage: storage), bob = try device("bob", 2)
        _ = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
        // Whoever answers for the directory now names another key for Bob.
        let other = try AccountKey.generate().publicKey()
        stand.lock.withLock { stand.keys["bob"] = (2, other) }
        do {
            _ = try await alice.protect(conversation: "7002", peer: "bob")
            XCTFail("a new key for a person this device knows")
        } catch SealedFailure.keyChanged(let account, let key) {
            XCTAssertEqual(account, "bob"); XCTAssertEqual(key, other)
        }
        // The pin survives a restart of the app; a person never seen before is pinned at first sight.
        XCTAssertNotNil(storage.load().pins["bob"])
        XCTAssertNotEqual(storage.load().pins["bob"], other)
        // Someone without an account key: the chat stays open.
        do {
            _ = try await alice.protect(conversation: "7003", peer: "nobody")
            XCTFail("no key")
        } catch SealedFailure.noKey {}
    }

    /// A person lost every device and made their account key anew: the chat goes on
    /// in a new generation, the one with the new key reads nothing written before it — until the other one shares
    /// the history on purpose.
    func testANewAccountKeyStartsANewGenerationAndHistoryIsSharedOnPurpose() async throws {
        let storage = MemorySealedChatsStorage()
        let alice = try device("alice", 1, storage: storage), bob = try device("bob", 2)
        let first = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
        let before = try await alice.seal(.message, conversation: chat, group: first, peer: "bob", entry: entry("m1"), content: Data("до смены ключа".utf8))
        let bobs = try await bob.seal(.message, conversation: chat, group: first, peer: "alice", entry: entry("m2"), content: Data("от прежнего Боба".utf8))
        let unchanged = await alice.changedKey(of: "bob")
        XCTAssertNil(unchanged)

        // Bob comes back with a new key and a new phone.
        let phone = try stand.engine("bob", 3, in: dir, keys: &accounts, version: 2)
        let found = await alice.changedKey(of: "bob")
        let change = try XCTUnwrap(found)
        XCTAssertEqual(change.version, 2)
        // Until Alice's device takes the key nothing new is started with it.
        do { _ = try await alice.protect(conversation: "7001", peer: "bob"); XCTFail("the new key was taken silently") } catch SealedFailure.keyChanged {}

        await alice.accept(account: "bob", key: change.key, now: Date(timeIntervalSince1970: 5_000))
        let second = try await alice.protect(conversation: "7001", peer: "bob")
        XCTAssertNotEqual(second, first)
        XCTAssertEqual(stand.lock.withLock { stand.generations["7001"] }, [first, second])
        let changes = await alice.keyChanges(of: "bob")
        XCTAssertEqual(changes, [5_000])
        XCTAssertEqual(storage.load().past?["bob"]?.count, 1, "the key before is remembered, for what was signed with it")

        // The chat goes on in the new generation.
        await phone.connected()
        let after = try await alice.seal(.message, conversation: chat, group: second, peer: "bob", entry: entry("m3"), content: Data("после смены".utf8))
        let read = try await phone.open(.message, conversation: chat, group: second, peer: "alice", entry: entry("m3"), author: "alice", recordedAt: 6_000, block: after.block)
        XCTAssertEqual(read.content, Data("после смены".utf8))

        // Alice still reads what was written before, her own and the old Bob's; she writes nothing more under the old key.
        let mine = try await alice.open(.message, conversation: chat, group: first, peer: "bob", entry: entry("m1"), author: "alice", recordedAt: 1_000, block: before.block)
        XCTAssertEqual(mine.content, Data("до смены ключа".utf8))
        let his = try await alice.open(.message, conversation: chat, group: first, peer: "bob", entry: entry("m2"), author: "bob", recordedAt: 1_000, block: bobs.block)
        XCTAssertEqual(his.content, Data("от прежнего Боба".utf8))
        do {
            _ = try await alice.seal(.message, conversation: chat, group: first, peer: "bob", entry: entry("m4"), content: Data("x".utf8))
            XCTFail("sealed for the key the person no longer has")
        } catch SealedFailure.keyChanged {}

        // The new Bob does not read the history: whoever reset the key would have got it all.
        do {
            _ = try await phone.open(.message, conversation: chat, group: first, peer: "alice", entry: entry("m1"), author: "alice", recordedAt: 1_000, block: before.block)
            XCTFail("the new key read what was written before it")
        } catch {}

        // «Поделиться историей», after the code was compared: now he does.
        try await alice.shareHistory(group: first, peer: "bob")
        try await alice.shareHistory(group: first, peer: "bob")   // a second time changes nothing
        await phone.connected()
        let shared = try await phone.open(.message, conversation: chat, group: first, peer: "alice", entry: entry("m1"), author: "alice", recordedAt: 1_000, block: before.block)
        XCTAssertEqual(shared.content, Data("до смены ключа".utf8))
        // And what the old Bob wrote is still Bob's, by the key he had then.
        let old = try await phone.open(.message, conversation: chat, group: first, peer: "alice", entry: entry("m2"), author: "bob", recordedAt: 1_000, block: bobs.block)
        XCTAssertEqual(old.content, Data("от прежнего Боба".utf8))
    }

    // MARK: Where a generation ends

    /// Alice and Bob's chat after Bob replaced his account key: whoever has his old phone still writes into the first
    /// group, and the server gives that out as it likes.
    private struct Replaced {
        var alice: SealedChats, thief: SealedChats, bob: SealedChats
        var first: Data, second: Data
        var old: Data, new: Data
        var storage: MemorySealedChatsStorage, thiefs: MemorySealedChatsStorage
        /// The first group's messages end at 100.
        var generations: [SealedPlace.Generation] { [.init(group: first, from: 0), .init(group: second, from: 100)] }
    }

    private func replaced(notices: SealedNoticeStore? = nil) async throws -> Replaced {
        let storage = MemorySealedChatsStorage(), thiefs = MemorySealedChatsStorage()
        let alice = try stand.engine("alice", 1, in: dir, keys: &accounts, storage: storage, notices: notices)
        let thief = try stand.engine("bob", 2, in: dir, keys: &accounts, storage: thiefs)
        let first = try await alice.protect(conversation: "7001", peer: "bob")
        await thief.connected()
        let old = try XCTUnwrap(storage.load().pins["bob"])
        let bob = try stand.engine("bob", 3, in: dir, keys: &accounts, version: 2)
        let found = await alice.changedKey(of: "bob"), change = try XCTUnwrap(found)
        await alice.accept(account: "bob", key: change.key, now: Date(timeIntervalSince1970: 5_000))
        let second = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
        return Replaced(alice: alice, thief: thief, bob: bob, first: first, second: second, old: old, new: change.key, storage: storage, thiefs: thiefs)
    }

    private func written(_ engine: SealedChats, _ id: String, in group: Data, to peer: String) async throws -> Data {
        try await engine.seal(.message, conversation: chat, group: group, peer: peer, entry: entry(id), content: Data(id.utf8)).block
    }

    private func read(_ engine: SealedChats, _ id: String, _ block: Data, in group: Data, at: UInt64 = 1_000, _ place: SealedPlace, kind: RecordKindValue = .message) async throws -> SealedChats.Opened {
        try await engine.open(kind, conversation: chat, group: group, peer: "bob", entry: entry(id), author: "bob", recordedAt: at, block: block, at: place)
    }

    private func refused(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ work: () async throws -> SealedChats.Opened) async {
        do { _ = try await work(); XCTFail("opened: \(what)", file: file, line: line) } catch SealedFailure.ended {} catch { XCTFail("\(what): \(error)", file: file, line: line) }
    }

    func testAnEarlierGenerationTakesNothingPastItsEnd() async throws {
        let now = try await replaced()
        let honest = try await written(now.thief, "honest", in: now.first, to: "alice"), forged = try await written(now.thief, "forged", in: now.first, to: "alice")

        // What was written before stays readable; the same key seals nothing new, whatever time the server gives it.
        let before = try await read(now.alice, "honest", honest, in: now.first, SealedPlace(message: 100, sent: true, generations: now.generations))
        XCTAssertEqual(before.content, Data("honest".utf8))
        XCTAssertTrue(before.ended)
        await refused("past the end") { try await self.read(now.alice, "forged", forged, in: now.first, SealedPlace(message: 101, sent: true, generations: now.generations)) }

        // A reaction has no number of its own: it goes by its message's.
        let set = try await now.thief.seal(.reaction, conversation: chat, group: now.first, peer: "alice", entry: entry("r"), content: Data("r".utf8)).block
        _ = try await read(now.alice, "r", set, in: now.first, at: 9_000, SealedPlace(message: 100, generations: now.generations), kind: .reaction)
        await refused("a reaction on a later message") {
            try await self.read(now.alice, "r", set, in: now.first, SealedPlace(message: 101, generations: now.generations), kind: .reaction)
        }
        // The group the chat goes on in has no end, and edits older messages too.
        let edit = try await written(now.bob, "edit", in: now.second, to: "alice")
        let edited = try await read(now.alice, "edit", edit, in: now.second, at: 9_000, SealedPlace(message: 50, generations: now.generations))
        XCTAssertFalse(edited.ended)
        XCTAssertEqual(now.storage.load().closed, [now.first.base64EncodedString(): 100], "an edit's number is not of its group's time")
    }

    /// The server is not believed about the end of a generation once the device has seen the next one.
    func testAServerCannotOpenAnEndedGenerationAgain() async throws {
        let now = try await replaced()
        let forged = try await written(now.thief, "forged", in: now.first, to: "alice"), fresh = try await written(now.bob, "fresh", in: now.second, to: "alice")
        // Its list puts the end as far as it likes, and the first message of the next generation comes before that.
        let far = [SealedPlace.Generation(group: now.first, from: 0), .init(group: now.second, from: 1_000_000)]
        _ = try await read(now.alice, "fresh", fresh, in: now.second, at: 9_000, SealedPlace(message: 201, sent: true, generations: far))
        await refused("after a later message") { try await self.read(now.alice, "forged", forged, in: now.first, SealedPlace(message: 202, sent: true, generations: far)) }

        // Then it forgets the next generation, or turns the order around; the device started again remembers.
        let alice = now.alice
        await alice.refreshSettled()
        let lists: [[SealedPlace.Generation]] = [[], [.init(group: now.first, from: 0)], [.init(group: now.second, from: 0), .init(group: now.first, from: 100)]]
        for list in lists {
            await refused("\(list.count) listed") { try await self.read(alice, "forged", forged, in: now.first, SealedPlace(message: 202, sent: true, generations: list)) }
            _ = try? await read(alice, "forged", forged, in: now.first, SealedPlace(message: 150, sent: true, generations: list))
        }
        XCTAssertEqual(now.storage.load().closed, [now.first.base64EncodedString(): 200], "an ended generation ends no other")
    }

    /// What ends a generation is the next one this device trusts, and nothing moves that end further.
    func testOnlyATrustedNextGenerationEndsTheOneBefore() async throws {
        let now = try await replaced(), first = now.first.base64EncodedString()
        let far = [SealedPlace.Generation(group: now.first, from: 0), .init(group: now.second, from: 1_000_000)]
        let turned = [SealedPlace.Generation(group: now.second, from: 0), .init(group: now.first, from: 100)]
        // The server turns the two around, and gives a message of the one with the earlier key.
        _ = try await read(now.alice, "old", try await written(now.thief, "old", in: now.first, to: "alice"), in: now.first, SealedPlace(message: 150, sent: true, generations: turned))
        XCTAssertNil(now.storage.load().closed)
        for (id, message) in [("fresh", Int64(201)), ("later", 500)] {
            let block = try await written(now.bob, id, in: now.second, to: "alice")
            _ = try await read(now.alice, id, block, in: now.second, at: 9_000, SealedPlace(message: message, sent: true, generations: far))
            XCTAssertEqual(now.storage.load().closed, [first: 200])
        }
        // With the person's new key in it («Поделиться историей»), the earlier one has still ended.
        try await now.alice.shareHistory(group: now.first, peer: "bob")
        await now.alice.sent(group: now.first, peer: "bob", at: SealedPlace(message: 10, sent: true, generations: turned))
        XCTAssertEqual(now.storage.load().closed, [first: 200])
    }

    /// A group with another key of this device's own account is not where its chat goes on. libzeyt lets in only devices
    /// of the key a group has, so this one has just been let out: the person's earlier device, once the other shared the
    /// history with the new key.
    func testAGroupWithAnotherOwnKeyEndsNothing() async throws {
        let now = try await replaced()
        try await now.alice.shareHistory(group: now.first, peer: "bob")
        await now.thief.heard(group: now.first)
        let turned = [SealedPlace.Generation(group: now.second, from: 0), .init(group: now.first, from: 100)]
        await now.thief.sent(group: now.first, peer: "alice", at: SealedPlace(message: 150, sent: true, generations: turned))
        XCTAssertNil(now.thiefs.load().closed)
    }

    /// A message of one's own is never opened: its number is told when it comes back.
    func testOnesOwnMessageEndsTheEarlierGenerationToo() async throws {
        let now = try await replaced()
        _ = try await written(now.alice, "mine", in: now.second, to: "bob")
        let far = [SealedPlace.Generation(group: now.first, from: 0), .init(group: now.second, from: 1_000_000)]
        await now.alice.sent(group: now.second, peer: "bob", at: SealedPlace(message: 301, sent: true, generations: far))
        XCTAssertEqual(now.storage.load().closed, [now.first.base64EncodedString(): 300])
        // A generation that is not trusted with its people's keys of now ends nothing.
        await now.alice.sent(group: now.first, peer: "bob", at: SealedPlace(message: 10, sent: true, generations: far.reversed()))
        XCTAssertEqual(now.storage.load().closed, [now.first.base64EncodedString(): 300])
    }

    /// The server never starts the next generation, so nothing ends the first one: the time when this device took the
    /// new key does, for what the old one signed.
    func testAReplacedKeySignsNothingLater() async throws {
        let now = try await replaced()
        let forged = try await written(now.thief, "forged", in: now.first, to: "alice")
        let alone = SealedPlace(message: 500, sent: true, generations: [.init(group: now.first, from: 0)])
        _ = try await read(now.alice, "forged", forged, in: now.first, at: 5_300, alone)
        await refused("signed after the key was replaced") { try await self.read(now.alice, "forged", forged, in: now.first, at: 5_301, alone) }

        // This device's clock was behind: what the server had by then stays readable.
        await now.alice.accept(account: "bob", key: Data(repeating: 9, count: 32), now: Date(timeIntervalSince1970: 10), seen: 8_000)
        XCTAssertEqual(now.storage.load().retired?["bob"], [now.old.base64EncodedString(): 5_000, now.new.base64EncodedString(): 8_000])
    }

    /// Versions of a person's key only grow: an answer with one they had before changes nothing.
    func testAKeyThePersonHadBeforeIsNotTakenBack() async throws {
        let now = try await replaced()
        stand.lock.withLock { stand.keys["bob"] = (1, now.old) }
        let back = await now.alice.changedKey(of: "bob")
        XCTAssertNil(back)
        await now.alice.accept(account: "bob", key: now.old)
        XCTAssertEqual(now.storage.load().pins["bob"], now.new)
    }

    func testTheNoticeKeysOfAnEarlierGenerationGo() async throws {
        let left = MemorySealedNoticeStore()
        let now = try await replaced(notices: left)
        XCTAssertNil(left.load(group: now.first))
        _ = try await written(now.alice, "mine", in: now.second, to: "bob")
        XCTAssertNotNil(left.load(group: now.second))

        // «Поделиться историей» puts the person's new key into the earlier group: that does not open it again.
        _ = try await read(now.alice, "x", try await written(now.bob, "x", in: now.second, to: "alice"), in: now.second, at: 9_000,
                           SealedPlace(message: 101, sent: true, generations: now.generations))
        try await now.alice.shareHistory(group: now.first, peer: "bob")
        await now.alice.connected()
        XCTAssertNil(left.load(group: now.first))
    }

    /// The planned refresh: a chat written into for a week gets new keys from
    /// whoever writes next, and the message that set it off is not held back by it.
    func testAChatsKeysAreRefreshedAfterAWeekOfWriting() async throws {
        final class Clock: @unchecked Sendable { let lock = NSLock(); var now = Date(timeIntervalSince1970: 1_000_000) }
        let clock = Clock()
        let left = MemorySealedNoticeStore()
        let alice = try stand.engine("alice", 1, in: dir, keys: &accounts, clock: { clock.lock.withLock { clock.now } })
        let bob = try stand.engine("bob", 2, in: dir, keys: &accounts, notices: left)
        let group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()

        let first = try await alice.seal(.message, conversation: chat, group: group, peer: "bob", entry: entry("m1"), content: Data("раз".utf8))
        await alice.refreshSettled()
        XCTAssertEqual(first.ringVersion, 1)
        // Six days on: nothing changes.
        clock.lock.withLock { clock.now += 6 * 86_400 }
        let second = try await alice.seal(.message, conversation: chat, group: group, peer: "bob", entry: entry("m2"), content: Data("два".utf8))
        await alice.refreshSettled()
        XCTAssertEqual(second.ringVersion, 1)
        // A week: the message goes with the keys it had, and the next one with new ones.
        clock.lock.withLock { clock.now += 2 * 86_400 }
        let third = try await alice.seal(.message, conversation: chat, group: group, peer: "bob", entry: entry("m3"), content: Data("три".utf8))
        XCTAssertEqual(third.ringVersion, 1)
        await alice.refreshSettled()
        let fourth = try await alice.seal(.message, conversation: chat, group: group, peer: "bob", entry: entry("m4"), content: Data("четыре".utf8))
        await alice.refreshSettled()
        XCTAssertEqual(fourth.ringVersion, 2)
        // Bob reads all of it, and his notification extension has the new version's key too.
        for (id, sealed, words) in [("m3", third, "три"), ("m4", fourth, "четыре")] {
            let read = try await bob.open(.message, conversation: chat, group: group, peer: "alice", entry: entry(id), author: "alice", recordedAt: 1_000, block: sealed.block)
            XCTAssertEqual(read.content, Data(words.utf8))
        }
        XCTAssertEqual(left.load(group: group)?.keys.map(\.version), [1, 2])
    }
}
