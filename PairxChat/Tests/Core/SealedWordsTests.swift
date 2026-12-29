import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// What a protected chat says where a message does not open because of a key.
/// «Сверьте код…» stands only where comparing helps; the other words only where nothing here would.
@MainActor final class SealedWordsTests: XCTestCase {
    private var dir: URL!
    private var stand: SealedStand!
    private var accounts: [String: AccountKey] = [:]
    private var stores: [ChatStore] = []
    private var first = Data(), second = Data()
    private var alice: SealedChats!, bob: SealedChats!
    /// Bob's messages, and Alice's: `a1` and `b1` of before his key changed, `a2` and `b2` of after.
    private var said: [Message] = []

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-words-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stand = SealedStand(); stand.keepsCopies = true; accounts = [:]; said = []
        alice = try await device("alice", 1)
        let before = try await device("bob", 2)
        first = try await alice.protect(conversation: "7001", peer: "bob")
        await before.connected(copies: true)
        try await say(alice, "a1", from: "1", to: "bob", in: first); try await say(before, "b1", from: "2", to: "alice", in: first)
        bob = try await device("bob", 3, version: 2)
        await alice.accept(account: "bob", key: try key("bob"))
        second = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected(copies: true); await alice.connected(copies: true)
        try await say(alice, "a2", from: "1", to: "bob", in: second); try await say(bob, "b2", from: "2", to: "alice", in: second)
    }
    override func tearDown() async throws {
        stores.forEach { $0.teardown() }; stores = []
        try? FileManager.default.removeItem(at: dir)
    }

    private func device(_ account: String, _ number: UInt8, version: UInt32 = 1) async throws -> SealedChats {
        let engine = try stand.engine(account, number, in: dir, keys: &accounts, version: version)
        await engine.connected(copies: true)
        return engine
    }
    private func key(_ account: String) throws -> Data { try XCTUnwrap(stand.lock.withLock { stand.keys[account]?.key }) }
    private func say(_ engine: SealedChats, _ id: String, from sender: String, to peer: String?, in group: Data) async throws {
        let content = try SealedContent(sentAt: 1_000_000, text: "слова \(id)").encoded()
        let block = try await engine.seal(.message, conversation: 7001, group: group, peer: peer, entry: Data(id.utf8), content: content).block
        var message = Message(id: String(9001 + said.count), conversation_id: "7001", sender_id: sender, text: "", created_at: 1_000, client_message_id: id)
        message.sealed = SealedBlock(block: block.base64EncodedString(), group_id: group.base64EncodedString(), ring_version: 1, entry_id: id)
        said.append(message)
    }

    /// The chat on a device of `account`, whose person in it is `peer`.
    private func store(_ account: String, _ user: String, with peer: (account: String, user: String), generations: [Data]) -> ChatStore {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: account, storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        let store = ChatStore(account: account, demo: .data, dependencies: dependencies, requestTimeout: 2)
        stores.append(store)
        store.selfID = user
        var chat = Conversation(id: "7001", peer_id: peer.user, name: peer.account)
        chat.mobile_account_id = peer.account; chat.e2ee_since = "0"
        // Each generation begins after the two messages of the one before.
        chat.generations = generations.enumerated().map { ChatGeneration(group_id: $1.base64EncodedString(), from_message_id: String(9000 + $0 * 2)) }
        store.conversations = [chat]
        return store
    }
    private func waitUntil(_ condition: @escaping () -> Bool, _ what: String, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(8)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)", file: file, line: line)
    }
    private func words(_ store: ChatStore) -> [String] { store.messages.map { $0.sealedNotice(held: store.sealedKeyHolds["7001"] != nil)?.text ?? $0.text } }

    /// A phone of Alice's that was not there, and nothing of hers says what the keys were then.
    func testBeforeThePersonsKeyChangedOnAPhoneThatWasNotThere() async throws {
        stand.lose("alice")
        stand.lock.withLock { stand.spaces[first]?.copies.removeAll { $0.device.hasPrefix("alice") } }
        let phone = try await device("alice", 4)
        let store = store("alice", "1", with: ("bob", "2"), generations: [first, second])
        var verified: Data?
        store.sealedTrust = { $0 == "bob" ? verified : nil }
        store.useSealed(phone)
        store.messages = said
        await waitUntil({ store.messages.map(\.sealedState) == [.earlierKey, .earlierKey, .opened, .opened] }, "each is settled")
        XCTAssertEqual(words(store), [Strings.Chat.sealedEarlierKey, Strings.Chat.sealedEarlierKey, "слова a2", "слова b2"])

        // Verified since, he changes his key once more: there comparing helps, and it is offered. Only there.
        verified = try key("bob")
        let third = try await device("bob", 5, version: 3)
        let group = try await third.protect(conversation: "7001", peer: "alice")
        await phone.connected(copies: true)
        try await say(third, "b3", from: "2", to: "alice", in: group)
        var chat = store.conversations[0]
        chat.generations?.append(ChatGeneration(group_id: group.base64EncodedString(), from_message_id: "9004"))
        store.conversations = [chat]
        store.open(chat)
        store.messages = said
        await waitUntil({ store.sealedKeyHolds["7001"] != nil && store.messages.last?.sealedState == .keyChanged }, "the new one waits for the code")
        XCTAssertEqual(store.messages.map(\.sealedState), [.earlierKey, .earlierKey, .opened, .opened, .keyChanged])
        XCTAssertEqual(words(store).last, [Strings.Chat.sealedKeyChanged, Strings.Chat.keyChangedAction, Strings.Chat.keyHoldGoOn].joined(separator: "\n"))
        XCTAssertEqual(words(store).first, Strings.Chat.sealedEarlierKey, "nothing to choose under the old ones")
    }

    /// With her own device's word for the keys the same phone reads it, and says nothing of keys.
    func testWhatHerDevicesVouchForReads() async throws {
        stand.lose("alice")
        let phone = try await device("alice", 4)
        let store = store("alice", "1", with: ("bob", "2"), generations: [first, second])
        store.useSealed(phone)
        store.messages = said
        await waitUntil({ store.messages.allSatisfy { $0.sealedState == .opened } }, "all of it reads")
        XCTAssertEqual(words(store), ["слова a1", "слова b1", "слова a2", "слова b2"])
    }

    /// Bob with his new key: what was before it is Alice's to share. A block that is not a message says so as before.
    func testBeforeOnesOwnKeyChanged() async throws {
        let store = store("bob", "2", with: ("alice", "1"), generations: [first, second])
        store.useSealed(bob)
        var broken = said[3]
        broken.id = "9005"; broken.client_message_id = "x"
        broken.sealed?.entry_id = "x"
        store.messages = said + [broken]
        await waitUntil({ store.messages.map(\.sealedState) == [.ownEarlierKey, .ownEarlierKey, .opened, .opened, .unverified] }, "each is settled")
        XCTAssertEqual(words(store), [Strings.Chat.sealedOwnEarlierKey, Strings.Chat.sealedOwnEarlierKey, "слова a2", "слова b2", Strings.Chat.sealedUnverified])

        // She shares it, and he reads it.
        try await alice.shareHistory(group: first, peer: "bob")
        await bob.connected(copies: true)
        store.messages = []
        store.useSealed(bob)
        store.messages = said
        await waitUntil({ store.messages.allSatisfy { $0.sealedState == .opened } }, "he reads what she shared")
    }

    /// Notes of before one's own key changed: nobody can share them, so they do not promise it. A note that is damaged says
    /// that it was not verified, as before, and one of the key of now reads.
    func testNotesOfBeforeOnesOwnKeyChanged() async throws {
        let carol = try await device("carol", 1)
        let notes = try await carol.protect(conversation: "7001", peer: nil)
        said = []
        try await say(carol, "n1", from: "3", to: nil, in: notes)
        let again = try await device("carol", 2, version: 2)
        let now = try await again.protect(conversation: "7001", peer: nil)
        try await say(again, "n2", from: "3", to: nil, in: now)
        var broken = said[1]
        broken.id = "9005"; broken.client_message_id = "x"; broken.sealed?.entry_id = "x"

        let store = store("carol", "3", with: ("", "3"), generations: [notes, now])
        store.conversations[0].is_saved = true
        store.useSealed(again)
        store.messages = said + [broken]
        await waitUntil({ store.messages.map(\.sealedState) == [.ownEarlierNote, .opened, .unverified] }, "each is settled")
        XCTAssertEqual(words(store), [Strings.Chat.sealedOwnEarlierNote, "слова n2", Strings.Chat.sealedUnverified])
        // The same in a look into them from the list.
        let looked = await store.sealedRead([said[0]])
        XCTAssertEqual(looked.map(\.sealedState), [.ownEarlierNote])
    }

    /// : a phone signed in again was refused by the group of the notes, with the same key, and nothing could be
    /// written there ever again. Now the notes go on in a new group, and what the old one sealed says that its keys are not
    /// here: nothing of it is shown unchecked.
    func testNotesGoOnWhenTheirGroupRefusesThisPhone() async throws {
        let before = try await device("carol", 1)
        let notes = try await before.protect(conversation: "7001", peer: nil)
        said = []
        try await say(before, "n1", from: "3", to: nil, in: notes)
        accounts["carol"] = nil
        let phone = try await device("carol", 2)
        let store = store("carol", "3", with: ("", "3"), generations: [notes])
        store.conversations[0].is_saved = true
        store.useSealed(phone)
        store.messages = said
        await waitUntil({ store.messages.map(\.sealedState) == [.noKeys] }, "the old note is settled")
        XCTAssertEqual(words(store), [Strings.Chat.sealedNoKeys])

        // Not while the server sees nothing wrong with it: it may be of a later build than this one.
        do { _ = try await phone.writable(notes, conversation: "7001", peer: nil); XCTFail("took the place of a good group") } catch {}
        XCTAssertEqual(stand.lock.withLock { stand.own["carol"] }, notes)
        XCTAssertEqual(stand.lock.withLock { stand.generations["7001"] }?.last, notes)
        stand.lock.withLock { _ = stand.outdated.insert(notes) }

        let params = try await store.sealedParams(store.conversations[0], key: "n2", content: SealedContent(sentAt: 1, text: "новая"))
        let sealed = try XCTUnwrap(params["sealed"] as? [String: Any])
        let now = try XCTUnwrap((sealed["group_id"] as? String).flatMap { Data(base64Encoded: $0) })
        XCTAssertNotEqual(now, notes)
        XCTAssertEqual(stand.lock.withLock { stand.generations["7001"] }?.suffix(2), [notes, now])
        // The drafts go with it, and the next note begins no group of its own.
        let own = try await phone.ownGroupID()
        XCTAssertEqual(own, now)
        let again = try await phone.writable(now, conversation: "7001", peer: nil)
        XCTAssertEqual(again, now)
    }

    /// The same with the key the account always had, and a device that is still in the old group: it reads what was there
    /// and goes on in the new one.
    func testNotesGoOnInANewGroupOnEveryDevice() async throws {
        let mac = try await device("carol", 1)
        let notes = try await mac.protect(conversation: "7001", peer: nil)
        let of = try await mac.ownGroupID()
        XCTAssertEqual(of, notes)
        said = []
        try await say(mac, "n1", from: "3", to: nil, in: notes)
        let phone = try await device("carol", 2)
        await phone.refused(by: notes)
        stand.lock.withLock { _ = stand.outdated.insert(notes) }
        let now = try await phone.writable(notes, conversation: "7001", peer: nil)
        XCTAssertNotEqual(now, notes)
        try await say(phone, "n2", from: "3", to: nil, in: now)

        let next = try await mac.writable(now, conversation: "7001", peer: nil)
        XCTAssertEqual(next, now, "no third one")
        try await say(mac, "n3", from: "3", to: nil, in: now)
        let own = try await mac.ownGroupID()
        XCTAssertEqual(own, now)
        let store = store("carol", "3", with: ("", "3"), generations: [notes, now])
        store.conversations[0].is_saved = true
        store.useSealed(mac)
        store.messages = said
        await waitUntil({ store.messages.map(\.text) == ["слова n1", "слова n2", "слова n3"] }, "all of it reads there")
    }

    /// A personal chat of before on a phone signed in again: nobody's key changed, and it goes on.
    func testAChatOfAnEarlierSuiteGoesOn() async throws {
        let phone = try await device("alice", 4)
        await phone.refused(by: second)
        stand.lock.withLock { _ = stand.outdated.insert(second) }
        let now = try await phone.writable(second, conversation: "7001", peer: "bob")
        XCTAssertFalse([first, second].contains(now))
        said = []
        try await say(phone, "a3", from: "1", to: "bob", in: now)
        let store = store("bob", "2", with: ("alice", "1"), generations: [first, second, now])
        store.useSealed(bob)
        store.messages = said
        await waitUntil({ store.messages.map(\.text) == ["слова a3"] }, "the other person reads it")
    }

    /// «Поделиться историей»: from the phone that was in the chat; the new one says where it can be done. A code that was
    /// not compared comes first on both.
    func testSharingOnAPhoneThatWasNotThere() async throws {
        let phone = try await device("alice", 4)
        for (engine, elsewhere) in [(phone, true), (alice!, false)] {
            let store = store("alice", "1", with: ("bob", "2"), generations: [first, second])
            var verified: Data?
            store.sealedTrust = { $0 == "bob" ? verified : nil }
            store.useSealed(engine)
            store.messages = said
            await waitUntil({ store.messages.allSatisfy { $0.sealedState == .opened } }, "the chat reads")
            let said = await store.historyIsElsewhere(with: "bob")
            XCTAssertEqual(said, elsewhere)
            do { try await store.shareHistory(with: "bob"); XCTFail("shared without comparing") }
            catch let error as ChatError { XCTAssertEqual(error.reason, "e2ee_not_compared"); XCTAssertEqual(error.message, Strings.Keys.shareHistoryNote) }
            verified = try key("bob")
            do {
                try await store.shareHistory(with: "bob")
                XCTAssertFalse(elsewhere, "shared from a phone that was not there")
            } catch let error as ChatError {
                XCTAssertTrue(elsewhere, error.message)
                XCTAssertEqual(error.reason, "e2ee_not_here"); XCTAssertEqual(error.message, Strings.Keys.shareHistoryElsewhere)
            }
        }
        await bob.connected(copies: true)
        let old = try XCTUnwrap(said.first?.sealed.flatMap { Data(base64Encoded: $0.block) })
        let read = try await bob.open(.message, conversation: 7001, group: first, peer: "alice", entry: Data("a1".utf8), author: "alice", recordedAt: 1_000, block: old)
        XCTAssertEqual(try SealedContent(decoding: read.content).text, "слова a1")
    }
}
