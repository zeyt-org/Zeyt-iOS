import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// Protected chats in the store: a message the server gives as a block reads as any other once
/// libzeyt has opened it, what is sent goes sealed, and a block that is not its author's is never shown as theirs.
@MainActor final class SealedStoreTests: XCTestCase {
    private var dir: URL!
    private var stand: SealedStand!
    private var keys: [String: AccountKey] = [:]
    private var store: ChatStore!
    private var alice: SealedChats!
    private var bob: SealedChats!
    private var group = Data()

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-sealed-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stand = SealedStand(); keys = [:]
        alice = try stand.engine("alice", 1, in: dir, keys: &keys)
        bob = try stand.engine("bob", 2, in: dir, keys: &keys)
        group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "alice", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        // Alice's phone: she is user 1 of the chats, Bob is user 2.
        store = ChatStore(account: "alice", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.selfID = "1"
        var chat = Conversation(id: "7001", peer_id: "2", name: "Боб")
        chat.mobile_account_id = "bob"
        chat.e2ee_since = "0"
        chat.generations = [ChatGeneration(group_id: group.base64EncodedString(), from_message_id: "0")]
        store.conversations = [chat]
    }

    override func tearDown() async throws {
        store?.teardown(); store = nil
        try? FileManager.default.removeItem(at: dir)
    }

    private func waitUntil(_ condition: @escaping () -> Bool, _ what: String) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    /// A message of the chat as the server gives it: who and when, and a block instead of words.
    private func row(_ id: String, from sender: String, entry: String, block: Data) -> Message {
        var message = Message(id: id, conversation_id: "7001", sender_id: sender, text: "", created_at: 1_000, client_message_id: entry)
        message.sealed = SealedBlock(block: block.base64EncodedString(), group_id: group.base64EncodedString(), ring_version: 1, entry_id: entry)
        return message
    }

    private func sealedByBob(_ entry: String, _ text: String) async throws -> Data {
        let content = try SealedContent(sentAt: 1_000_000, text: text).encoded()
        return try await bob.seal(.message, conversation: 7001, group: group, peer: "alice", entry: Data(entry.utf8), content: content).block
    }

    func testASealedMessageReadsAsAnyOtherOnceItIsOpened() async throws {
        let block = try await sealedByBob("m1", "привет, это только для нас")
        // Without a confirmed device the message says so, and never «Обновите приложение».
        store.messages = [row("9001", from: "2", entry: "m1", block: block)]
        XCTAssertEqual(store.messages[0].sealedState, .locked)
        XCTAssertFalse(store.messages[0].isUnsupported)
        // The words, and «Подтвердить» under them as a link of the app's own.
        // «этот iPhone» on an iPhone; the Mac, which compiles this core too (and runs these tests), says «это устройство».
        #if os(iOS)
        let locked = Strings.Chat.sealedLocked
        #else
        let locked = Strings.Chat.sealedLockedDevice
        #endif
        XCTAssertEqual(store.messages[0].sealedNotice?.text, locked + "\n" + Strings.Chat.sealedLockedAction)
        XCTAssertEqual(store.messages[0].sealedNotice?.entities.last?.url, Message.confirmDeviceURL)
        XCTAssertFalse(store.messages[0].editable)

        store.useSealed(alice)
        await waitUntil({ self.store.messages.first?.sealedState == .opened }, "the block is opened")
        XCTAssertEqual(store.messages[0].text, "привет, это только для нас")
        XCTAssertNil(store.messages[0].sealedNotice)
        // Whatever brings the message again — a page, a sync — its words are there at once.
        store.messages = [row("9001", from: "2", entry: "m1", block: block)]
        XCTAssertEqual(store.messages[0].text, "привет, это только для нас")

        // The chat's row: the last message is a block, and its line is what it says.
        var chat = store.conversations[0]
        chat.last_sealed = SealedBlock(block: block.base64EncodedString(), group_id: group.base64EncodedString(), entry_id: "m1")
        chat.last_id = "9001"; chat.last_sender_id = "2"
        store.conversations = [chat]
        XCTAssertEqual(store.conversations[0].last_text, "привет, это только для нас")
    }

    /// A look into a protected chat from the list reads its messages as the chat does: the server's page is blocks,
    /// and the plain cache holds none of its words. Before, the preview showed only what was written before protection.
    func testALookIntoAProtectedChatReadsItsMessages() async throws {
        let archive = try XCTUnwrap(SealedArchive.open(folder: dir.appendingPathComponent("alice-archive"), key: Data(repeating: 0x5a, count: 32)))
        let first = try await sealedByBob("m1", "первое")
        let second = try await sealedByBob("m2", "второе")
        var open = Message(id: "8999", conversation_id: "7001", sender_id: "2", text: "до защиты", created_at: 900)
        open.client_message_id = "m0"
        let page = [open, row("9001", from: "2", entry: "m1", block: first), row("9002", from: "2", entry: "m2", block: second)]

        // The plain cache is not asked for a protected chat.
        XCTAssertTrue(store.peekMessages("7001").isEmpty)
        // Without this device's keys a block says so.
        let locked = await store.sealedRead(page)
        XCTAssertEqual(locked.map(\.sealedState), [nil, .locked, .locked])

        store.useSealed(alice, archive: archive)
        let read = await store.sealedRead(page)
        XCTAssertEqual(read.map(\.text), ["до защиты", "первое", "второе"])
        XCTAssertEqual(read.map(\.sealedState), [nil, .opened, .opened])
        XCTAssertTrue(read.allSatisfy { $0.sealedNotice == nil })
        // The chat on screen was not touched, and what was read is kept for the next look.
        XCTAssertTrue(store.messages.isEmpty)
        await waitUntil({ archive.count(conversation: "7001") == 2 }, "the archive has both")
    }

    /// The banner of a protected chat's message says what it says, as any other's: the event brings only a block.
    func testTheBannerOfAProtectedChatSaysWhatTheMessageSays() async throws {
        store.useSealed(alice)
        var notices: [InAppNotice] = []
        store.onInAppNotice = { notices.append($0) }
        var message = row("9001", from: "2", entry: "m1", block: try await sealedByBob("m1", "ужин в восемь?"))
        message.created_at = Date().timeIntervalSince1970
        store.announce(message)
        XCTAssertTrue(notices.isEmpty, "not before it is read")
        await waitUntil({ !notices.isEmpty }, "the banner")
        XCTAssertEqual(notices.map(\.text), ["ужин в восемь?"])

        // The chat was opened while the message was being read: it is no news any more.
        var second = row("9002", from: "2", entry: "m2", block: try await sealedByBob("m2", "ещё"))
        second.created_at = Date().timeIntervalSince1970
        store.announce(second)
        store.setActive(true)
        store.open(store.conversations[0])
        XCTAssertEqual(store.selected?.id, "7001")
        await waitUntil({ self.store.sealedNoticesDue.isEmpty }, "the second was decided")
        XCTAssertEqual(notices.count, 1)
    }

    /// What cannot be read — no keys here, or not its author's block — says «Новое сообщение», never an empty line.
    func testTheBannerOfAMessageThatCannotBeReadSaysNewMessage() async throws {
        var notices: [InAppNotice] = []
        store.onInAppNotice = { notices.append($0) }
        var message = row("9001", from: "2", entry: "m1", block: try await sealedByBob("m1", "секрет"))
        message.created_at = Date().timeIntervalSince1970
        store.announce(message)
        await waitUntil({ notices.count == 1 }, "the banner without keys")
        store.useSealed(alice)
        var forged = row("9002", from: "2", entry: "m2", block: Data(repeating: 7, count: 400))
        forged.created_at = Date().timeIntervalSince1970
        store.announce(forged)
        await waitUntil({ notices.count == 2 }, "the banner of a forged block")
        XCTAssertEqual(notices.map(\.text), [Strings.Push.newMessage, Strings.Push.newMessage])

        // Reading takes too long: the banner does not wait for it, and comes once.
        store.sealedNoticeWait = 0
        var slow = row("9003", from: "2", entry: "m3", block: try await sealedByBob("m3", "поздно"))
        slow.created_at = Date().timeIntervalSince1970
        store.announce(slow)
        await waitUntil({ notices.count == 3 }, "the banner of a slow message")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(notices.count, 3)
    }

    func testWhatAProtectedChatSaysIsKeptOnlyInTheArchive() async throws {
        let archive = try XCTUnwrap(SealedArchive.open(folder: dir.appendingPathComponent("alice-archive"), key: Data(repeating: 0x5a, count: 32)))
        store.useSealed(alice, archive: archive)
        let block = try await sealedByBob("m1", "привет из защищённого чата")
        store.messages = [row("9001", from: "2", entry: "m1", block: block)]
        await waitUntil({ self.store.messages.first?.sealedState == .opened }, "the block is opened")
        await waitUntil({ archive.count(conversation: "7001") == 1 }, "the archive has it")
        let found = await store.sealedSearch("защищ", conversation: nil)
        XCTAssertEqual(found.map(\.text), ["привет из защищённого чата"])

        // The app starts again without the network: the chat opens with what the device kept, opened by nobody anew.
        store.useSealed(nil)
        store.messages = []
        XCTAssertEqual(store.sealedOpened.count, 0)
        store.useSealed(alice, archive: archive)
        store.open(store.conversations[0])
        await waitUntil({ self.store.messages.first?.text == "привет из защищённого чата" }, "the kept message is shown")
        XCTAssertEqual(store.messages.first?.sealedState, .opened)

        // Deleted for everyone: the archive and the search forget it.
        store.messageChanged(id: "9001", replacement: nil)
        await waitUntil({ archive.count(conversation: "7001") == 0 }, "the archive forgot it")
        let after = await store.sealedSearch("защищ", conversation: nil)
        XCTAssertEqual(after.count, 0)
    }

    func testADraftOfAProtectedChatIsSealedForMyOwnDevicesAndNeverGoesBack() async throws {
        let archive = try XCTUnwrap(SealedArchive.open(folder: dir.appendingPathComponent("alice-archive"), key: Data(repeating: 0x5a, count: 32)))
        store.useSealed(alice, archive: archive)
        // What goes to the server: a block and no words.
        let firstParams = try await store.sealedDraft("7001", "куплю билеты зав")
        let first = try XCTUnwrap(firstParams)
        XCTAssertEqual(first["text"] as? String, "")
        let one = try XCTUnwrap(first["sealed"] as? [String: String])
        let secondParams = try await store.sealedDraft("7001", "куплю билеты завтра")
        let second = try XCTUnwrap(secondParams)
        let two = try XCTUnwrap(second["sealed"] as? [String: String])
        XCTAssertNotEqual(one["entry_id"], two["entry_id"])
        // Emptied, it is cleared; an open chat's draft is not this function's.
        let cleared = try await store.sealedDraft("7001", "  ")
        XCTAssertNil(cleared?["sealed"])
        let open = try await store.sealedDraft("9999", "x")
        XCTAssertNil(open)

        // The list brings the draft back as a block (another device of mine wrote it): it is opened into the field.
        func listed(_ block: [String: String], at: Double) -> Conversation {
            var chat = store.conversations[0]
            chat.draft_sealed = SealedDraft(block: block["block"] ?? "", entry_id: block["entry_id"] ?? "", group_id: block["group_id"] ?? "")
            chat.draft_at = at
            return chat
        }
        store.mergeDrafts([listed(two, at: 10)])
        await waitUntil({ self.store.drafts["7001"] == "куплю билеты завтра" }, "the draft is opened")
        // The server gives the older one again as if it were newer: it is not taken.
        store.drafts["7001"] = ""
        store.mergeDrafts([listed(one, at: 20)])
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(store.drafts["7001"], "")
        // Bob cannot read it: it is not his group, and the chat's group seals no drafts.
        let entry = try XCTUnwrap(Data(base64Encoded: two["entry_id"] ?? "")), block = try XCTUnwrap(Data(base64Encoded: two["block"] ?? ""))
        do {
            _ = try await bob.open(.draft, conversation: 7001, group: group, peer: "alice", entry: entry, author: "alice", recordedAt: 1, block: block)
            XCTFail("the chat's group opened a draft")
        } catch {}
    }

    func testAPersonalNameIsSealedForMyOwnDevicesAndLaidOverTheServersName() async throws {
        let archive = try XCTUnwrap(SealedArchive.open(folder: dir.appendingPathComponent("alice-archive"), key: Data(repeating: 0x5a, count: 32)))
        store.useSealed(alice, archive: archive)
        // What goes to the server: a block, no name and no note.
        let sealed = try await store.sealPersonalNote(account: "bob", name: "  Боб   с работы ", note: "Звонить после 18")
        XCTAssertNil(sealed.body["custom_name"]); XCTAssertNil(sealed.body["note"])
        let block = try XCTUnwrap(sealed.body["sealed"] as? [String: String])
        let row = { (id: String, at: Double) in
            SealedNoteRow(id: id, sealed: .init(block: block["block"] ?? "", entryID: block["entry_id"] ?? "", groupID: block["group_id"] ?? ""), updatedAt: at)
        }
        // The server gives it back (another device of mine saved it): opened and laid over the server's name.
        store.setSealedNotes([row("bob", 10)])
        await waitUntil({ self.store.notes["bob"]?.customName == "Боб с работы" }, "the name is opened")
        XCTAssertEqual(store.notes["bob"]?.note, "Звонить после 18")
        XCTAssertEqual(store.conversations[0].name, "Боб с работы")
        XCTAssertEqual(store.withoutPersonalNames(store.conversations[0]).name, "Боб", "the plain cache keeps the server's name")
        XCTAssertEqual(store.personalName(user: "2"), "Боб с работы")
        // Filed by the server under someone else: never taken, so it cannot put my name for Bob over another person.
        store.setSealedNotes([row("carol", 11)])
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(store.notes["carol"])
        XCTAssertNil(store.notes["bob"], "a record gone from the server is a name removed")
        XCTAssertEqual(store.conversations[0].name, "Боб", "the server's name comes back")
        // Bob's devices cannot open it: the chat's group seals no names.
        let entry = try XCTUnwrap(Data(base64Encoded: block["entry_id"] ?? "")), bytes = try XCTUnwrap(Data(base64Encoded: block["block"] ?? ""))
        do {
            _ = try await bob.open(.contact, conversation: 0, group: group, peer: "alice", entry: entry, author: "alice", recordedAt: 1, block: bytes)
            XCTFail("the chat's group opened a personal name")
        } catch {}
        // A plain record is never taken: the server would name Bob as it liked.
        store.setSealedNotes(SealedNoteRow.rows([["id": "bob", "legacy": ["custom_name": "Мама"], "updated_at": 3]]))
        XCTAssertNil(store.notes["bob"])
        XCTAssertEqual(store.conversations[0].name, "Боб")
    }

    func testAVerifiedPersonsNewKeyStopsTheChatUntilTheCodeIsComparedAgain() async throws {
        // Alice compared the code with Bob once: his key then.
        var verified = stand.lock.withLock { stand.keys["bob"]?.key }
        store.sealedTrust = { account in account == "bob" ? verified : nil }
        store.useSealed(alice)
        // Bob comes back with a new account key and a new phone.
        _ = try stand.engine("bob", 3, in: dir, keys: &keys, version: 2)
        let newKey = try XCTUnwrap(stand.lock.withLock { stand.keys["bob"]?.key })
        store.open(store.conversations[0])
        await waitUntil({ self.store.sealedKeyHolds["7001"] != nil }, "the chat is held")
        XCTAssertEqual(store.sealedKeyHolds["7001"]?.key, newKey)
        // Nothing is sealed for either key while it waits.
        do {
            _ = try await store.sealedSend(PendingMessage(key: ChatIDs.messageKey(), conversation: "7001", text: "привет", status: .sending), file: nil)
            XCTFail("sent while the key waits to be compared")
        } catch let error as ChatError { XCTAssertEqual(error.reason, "e2ee_key_changed") }
        XCTAssertEqual(stand.lock.withLock { stand.generations["7001"]?.count }, 1, "no new generation without the person's word")

        // The code is compared again («Код безопасности»): the chat goes on in a new generation, and says where.
        verified = newKey
        store.sealedTrustChanged()
        await waitUntil({ self.stand.lock.withLock { self.stand.generations["7001"]?.count } == 2 }, "the next generation is started")
        await waitUntil({ self.store.sealedKeyHolds["7001"] == nil && self.store.sealedKeyLines["7001"]?.count == 1 }, "the feed says the key changed")
    }

    /// The chat's group list as the server gives it now: the test's own list is not asked for.
    private func listGenerations() {
        var chat = store.conversations[0]
        let groups = stand.lock.withLock { stand.generations["7001"] } ?? []
        chat.generations = groups.enumerated().map { ChatGeneration(group_id: $1.base64EncodedString(), from_message_id: String($0 * 9100)) }
        store.conversations = [chat]
    }

    /// «Продолжить без сверки», with the app's own store of keys: the mark goes, the
    /// chat is written and read under the new key, the feed keeps its line, the new key is not verified and the history
    /// is not given to it. Another change after that is one of a person never verified.
    func testGoingOnWithoutComparingOpensTheChatAndNothingElse() async throws {
        let server = FakeKeysServer(), vault = MemoryKeyVault()
        let keysStore = KeysStore(environment: .init(api: server.phone("alice", "s1"), vault: vault, directory: dir.appendingPathComponent("keys"),
                                                     serverKey: try AccountKey.generate().publicKey(), pause: { _ in try await Task.sleep(nanoseconds: 1_000_000) }))
        defer { keysStore.teardown() }
        keysStore.start(account: "alice", enabled: true)
        await waitUntil({ keysStore.phase == .confirmed }, "the phone is confirmed")
        keysStore.markVerified(peer: "bob", key: try XCTUnwrap(stand.lock.withLock { stand.keys["bob"]?.key }))
        keysStore.markVerified(peer: "carol", key: Data(repeating: 7, count: 32))
        store.sealedTrust = { keysStore.verifiedKey($0) }
        store.sealedUnmark = { keysStore.goOnUnverified(peer: $0, under: $1) }
        let wired = keysStore.$verifiedRevision.dropFirst().sink { [store] _ in DispatchQueue.main.async { store?.sealedTrustChanged() } }
        defer { wired.cancel() }
        store.useSealed(alice)
        let before = try await alice.seal(.message, conversation: 7001, group: group, peer: "bob", entry: Data("m1".utf8),
                                          content: try SealedContent(sentAt: 1_000_000, text: "до смены").encoded())

        // Bob comes back with a new key, and his new phone begins the chat's next generation and writes first.
        let phone = try stand.engine("bob", 3, in: dir, keys: &keys, version: 2)
        let newKey = try XCTUnwrap(stand.lock.withLock { stand.keys["bob"]?.key })
        let second = try await phone.protect(conversation: "7001", peer: "alice")
        await alice.connected()
        listGenerations()
        store.open(store.conversations[0])
        await waitUntil({ self.store.sealedKeyHolds["7001"]?.key == newKey }, "the chat is held")
        let said = try await phone.seal(.message, conversation: 7001, group: second, peer: "alice", entry: Data("m2".utf8),
                                        content: try SealedContent(sentAt: 1_000_000, text: "это новый телефон").encoded())
        var incoming = Message(id: "9101", conversation_id: "7001", sender_id: "2", text: "", created_at: 1_000, client_message_id: "m2")
        incoming.sealed = SealedBlock(block: said.block.base64EncodedString(), group_id: second.base64EncodedString(), ring_version: 1, entry_id: "m2")
        store.messages = [incoming]
        await waitUntil({ self.store.messages.first?.sealedState == .keyChanged }, "the message waits for the code")
        XCTAssertEqual(store.messages[0].text, "")

        // The person goes on without comparing.
        let wentOn = await store.goOnUnverified("7001")
        XCTAssertTrue(wentOn)
        XCTAssertNil(keysStore.verifiedKey("bob"), "the mark is gone, and the new key has none")
        XCTAssertEqual(try vault.load("alice")?.current?.verified, ["carol": Data(repeating: 7, count: 32)], "kept so, and nobody else's mark is touched")
        await waitUntil({ self.store.sealedKeyHolds["7001"] == nil && self.store.sealedStarting.isEmpty && self.store.sealedKeyLines["7001"]?.count == 1 }, "the chat goes on, and the feed says the key changed")
        await waitUntil({ self.store.messages.first?.sealedState == .opened }, "the message reads")
        XCTAssertEqual(store.messages[0].text, "это новый телефон")

        // What is written goes for the new key.
        let key = ChatIDs.messageKey()
        let sent = try await store.sealedSend(PendingMessage(key: key, conversation: "7001", text: "привет", status: .sending), file: nil)
        let sealed = try XCTUnwrap(sent?["sealed"] as? [String: Any])
        XCTAssertEqual(sealed["group_id"] as? String, second.base64EncodedString())
        let block = try XCTUnwrap((sealed["block"] as? String).flatMap { Data(base64Encoded: $0) })
        let read = try await phone.open(.message, conversation: 7001, group: second, peer: "alice", entry: Data(key.utf8), author: "alice", recordedAt: 2_000, block: block)
        XCTAssertEqual(try SealedContent(decoding: read.content).text, "привет")

        // «Файлы» still seal nothing new for the new key: the choice was about the chat.
        var files = await alice.filesKeys(of: ["bob"])
        guard case .changed(_, newKey) = files["bob"] else { return XCTFail("shared folders opened to a key nobody compared") }

        // The history stays closed to the new key until the code is compared for real.
        XCTAssertTrue(store.hasHistoryToShare(with: "bob"))
        func newPhoneReadsTheHistory() async -> Bool {
            await phone.connected()
            return (try? await phone.open(.message, conversation: 7001, group: group, peer: "alice", entry: Data("m1".utf8), author: "alice", recordedAt: 1_000, block: before.block)) != nil
        }
        do { try await store.shareHistory(with: "bob"); XCTFail("the history went to a key nobody compared") } catch let error as ChatError { XCTAssertEqual(error.reason, "e2ee_not_compared") }
        var reads = await newPhoneReadsTheHistory()
        XCTAssertFalse(reads)
        // A mark of the key before gives nothing either.
        store.sealedTrust = { _ in Data(repeating: 5, count: 32) }
        do { try await store.shareHistory(with: "bob"); XCTFail("the history went to a key that is not the one compared") } catch let error as ChatError { XCTAssertEqual(error.reason, "e2ee_not_compared") }
        store.sealedTrust = { keysStore.verifiedKey($0) }
        keysStore.markVerified(peer: "bob", key: newKey)
        try await store.shareHistory(with: "bob")
        reads = await newPhoneReadsTheHistory()
        XCTAssertTrue(reads, "compared, it is shared as before")
        for _ in 0..<500 where await !alice.unchecked.isEmpty { try await Task.sleep(nanoseconds: 2_000_000) }
        files = await alice.filesKeys(of: ["bob"])
        XCTAssertEqual(files["bob"], .pinned(newKey), "compared, the shared folders take the key too")
    }

    /// After «Продолжить без сверки» the person is one never verified: their next key is taken by itself, with its own
    /// line. Verified again, they are stopped at again.
    func testAnotherChangeAfterGoingOnWithoutComparing() async throws {
        var verified = stand.lock.withLock { stand.keys["bob"]?.key }
        store.sealedTrust = { account in account == "bob" ? verified : nil }
        store.useSealed(alice)
        _ = try stand.engine("bob", 3, in: dir, keys: &keys, version: 2)
        store.open(store.conversations[0])
        await waitUntil({ self.store.sealedKeyHolds["7001"] != nil }, "the chat is held")
        // Not kept: the chat still waits.
        store.sealedUnmark = { _, _ in false }
        var wentOn = await store.goOnUnverified("7001")
        XCTAssertFalse(wentOn)
        XCTAssertNotNil(store.sealedKeyHolds["7001"])
        XCTAssertEqual(stand.lock.withLock { stand.generations["7001"]?.count }, 1)
        store.sealedUnmark = { _, _ in verified = nil; return true }
        wentOn = await store.goOnUnverified("7001")
        XCTAssertTrue(wentOn)
        await waitUntil({ self.stand.lock.withLock { self.stand.generations["7001"]?.count } == 2 && self.store.sealedStarting.isEmpty }, "the chat goes on")

        _ = try stand.engine("bob", 4, in: dir, keys: &keys, version: 3)
        listGenerations()
        store.checkPeerKey("7001", again: true)
        await waitUntil({ self.stand.lock.withLock { self.stand.generations["7001"]?.count } == 3 && self.store.sealedStarting.isEmpty }, "the next key is taken by itself")
        XCTAssertNil(store.sealedKeyHolds["7001"])
        XCTAssertEqual(store.sealedKeyLines["7001"]?.count, 2, "each change has its line")
        let files = await alice.filesKeys(of: ["bob"])
        guard case .changed = files["bob"] else { return XCTFail("one more change opened the shared folders") }

        verified = stand.lock.withLock { stand.keys["bob"]?.key }
        _ = try stand.engine("bob", 5, in: dir, keys: &keys, version: 4)
        listGenerations()
        store.checkPeerKey("7001", again: true)
        await waitUntil({ self.store.sealedKeyHolds["7001"] != nil }, "verified again, the chat is held again")
        XCTAssertEqual(stand.lock.withLock { stand.generations["7001"]?.count }, 3)
    }

    /// The new key is taken, and starting the next generation fails — no connection, or their new phone has nothing
    /// there yet to be added with. It is started later: otherwise nothing could be written into the chat any more.
    func testANextGenerationThatCouldNotBeginBeginsLater() async throws {
        store.useSealed(alice)
        _ = try stand.engine("bob", 3, in: dir, keys: &keys, version: 2)
        stand.fail("alice-1", "start", .lostRequest)
        store.open(store.conversations[0])
        await waitUntil({ self.store.sealedKeyLines["7001"]?.count == 1 && self.store.sealedStarting.isEmpty }, "the new key is taken")
        XCTAssertEqual(stand.lock.withLock { stand.generations["7001"]?.count }, 1)
        // The chat is opened again, or the connection is back with it open.
        stand.fail("alice-1", "start", .lostRequest)
        store.open(store.conversations[0])
        await waitUntil({ self.stand.lock.withLock { self.stand.faults["alice-1"]?.isEmpty != false } && self.store.sealedStarting.isEmpty }, "tried again")
        XCTAssertEqual(stand.lock.withLock { stand.generations["7001"]?.count }, 1)
        store.sealedConnected()
        await waitUntil({ self.stand.lock.withLock { self.stand.generations["7001"]?.count } == 2 && self.store.sealedStarting.isEmpty }, "the next generation is started")
        XCTAssertEqual(store.sealedKeyLines["7001"]?.count, 1, "the key changed once")
    }

    func testAnOpenChatTriesItsNextGenerationAgainByItself() async throws {
        store.useSealed(alice)
        store.sealedAgainAfter = 0.2
        _ = try stand.engine("bob", 3, in: dir, keys: &keys, version: 2)
        for _ in 0..<3 { stand.fail("alice-1", "start", .lostRequest) }
        store.open(store.conversations[0])
        await waitUntil({ self.stand.lock.withLock { self.stand.generations["7001"]?.count } == 2 && self.store.sealedStarting.isEmpty }, "the next generation is started")
        XCTAssertEqual(store.sealedKeyLines["7001"]?.count, 1, "the key changed once")
    }

    /// Forwarding into a protected chat, or out of one, is this device's own work: the server
    /// copies nothing it cannot read.
    func testAForwardIntoAProtectedChatIsANewSealedMessage() async throws {
        store.useSealed(alice)
        let target = store.conversations[0]
        var open = Conversation(id: "7002", peer_id: "3", name: "Карл")
        open.mobile_account_id = "carl"
        // What can be carried: words with their formatting, a file of the media storage, a sticker.
        var words = Message(id: "8001", conversation_id: "7002", sender_id: "3", text: "жирно и просто", created_at: 1_000)
        words.entities = [TextEntity(type: "bold", offset: 0, length: 5)]
        words.sender_name = "Карл"
        var content = try XCTUnwrap(store.forwardable(words))
        XCTAssertEqual(content.text, "жирно и просто"); XCTAssertEqual(content.entities.count, 1)
        // A poll, an old attachment, or a block this device has not opened cannot.
        var poll = words; poll.photo_id = "p1"
        XCTAssertNil(store.forwardable(poll))
        var unopened = words; unopened.sealed = SealedBlock(block: "AQID", group_id: "Zw==", entry_id: "x"); unopened.sealedState = .waiting
        XCTAssertNil(store.forwardable(unopened))
        // Whose work it is.
        XCTAssertTrue(store.forwardsByHand([words], to: target), "into a protected chat")
        XCTAssertFalse(store.forwardsByHand([words], to: open), "between open chats the server copies")
        var sealedSource = words; sealedSource.sealed = SealedBlock(block: "AQID", group_id: "Zw==", entry_id: "x"); sealedSource.sealedState = .opened
        XCTAssertTrue(store.forwardsByHand([sealedSource], to: open), "out of a protected chat")

        // It goes as a new sealed message that says whose words these are; Bob reads it.
        content.forward = .init(fromName: "Карл")
        let key = ChatIDs.messageKey()
        let params = try await store.sealedParams(target, key: key, content: content)
        XCTAssertEqual(params["text"] as? String, "")
        XCTAssertNil(params["forward_message_id"], "the server is not told what was forwarded")
        let sealed = try XCTUnwrap(params["sealed"] as? [String: Any])
        let block = try XCTUnwrap((sealed["block"] as? String).flatMap { Data(base64Encoded: $0) })
        let opened = try await bob.open(.message, conversation: 7001, group: group, peer: "alice", entry: Data(key.utf8), author: "alice", recordedAt: 2_000, block: block)
        var shown = Message(id: "9100", conversation_id: "7001", sender_id: "1", text: "", created_at: Date().timeIntervalSince1970)
        try SealedContent(decoding: opened.content).apply(to: &shown)
        XCTAssertEqual(shown.forward_sender_name, "Карл")
        XCTAssertEqual(shown.forward_text, "жирно и просто")
        XCTAssertEqual(shown.forward_entities?.count, 1)
        XCTAssertNil(shown.delayed)
    }

    /// A scheduled message waits sealed and is signed for the time it is due.
    func testAScheduledMessageWaitsSealedForItsTime() async throws {
        store.useSealed(alice)
        let due = Date(timeIntervalSince1970: 1_900_000_000)
        let item = PendingMessage(key: ChatIDs.messageKey(), conversation: "7001", text: "с днём рождения!", status: .sending)
        let made = try await store.sealedSend(item, file: nil, at: due)
        let params = try XCTUnwrap(made)
        let sealed = try XCTUnwrap(params["sealed"] as? [String: Any])
        let block = try XCTUnwrap(sealed["block"] as? String)

        // When it goes, the server's time is the due one: Bob sees nothing odd about it.
        let opened = try await bob.open(.message, conversation: 7001, group: group, peer: "alice", entry: Data(item.key.utf8), author: "alice",
                                        recordedAt: 1_900_000_000, block: try XCTUnwrap(Data(base64Encoded: block)))
        let content = try SealedContent(decoding: opened.content)
        XCTAssertEqual(content.sentAt, 1_900_000_000_000)
        var shown = Message(id: "9200", conversation_id: "7001", sender_id: "1", text: "", created_at: 1_900_000_003)
        content.apply(to: &shown)
        XCTAssertNil(shown.delayed)
        // Sent by the server long before its time, it would say so.
        var early = Message(id: "9200", conversation_id: "7001", sender_id: "1", text: "", created_at: 1_800_000_000)
        content.apply(to: &early)
        XCTAssertEqual(early.delayed, true)

        // The list of scheduled messages gives the block back: another device of Alice's opens it for the list.
        store.sealedOpened = [:]
        var listed = ScheduledMessage(id: "5001", conversation_id: "7001", text: "", send_at: 1_900_000_000)
        listed.client_message_id = item.key
        listed.sealed = .init(block: block, group_id: group.base64EncodedString())
        let read = await store.openedScheduled(listed)
        XCTAssertEqual(read.text, "с днём рождения!")
        // A block that is not hers keeps no words.
        listed.sealed = .init(block: Data(repeating: 7, count: 300).base64EncodedString(), group_id: group.base64EncodedString())
        listed.client_message_id = ChatIDs.messageKey()
        let refused = await store.openedScheduled(listed)
        XCTAssertEqual(refused.text, "")
    }

    /// An album into a protected chat is one message with every file in it; the screen lays
    /// it out as the tiles of an album, and whatever is done to a tile is done to the message.
    func testAnAlbumIsOneSealedMessageAndTilesOnScreen() async throws {
        store.useSealed(alice)
        func described(_ n: UInt8, kind: String = "photo") -> [String: Any] {
            ["object": "0b8f3c0e-6f0a-4c56-9d1e-2f7a5c1d9e1\(n)", "key": Data(repeating: n, count: 32).base64EncodedString(),
             "sha256": Data(repeating: n &+ 100, count: 32).base64EncodedString(), "size": 1000 + Int(n), "kind": kind,
             "mime": kind == "photo" ? "image/jpeg" : "video/mp4", "width": 800, "height": 600]
        }
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: "7001", text: "поездка", status: .sending)
        item.reply_to_id = nil
        let made = try await store.sealedSend(item, file: nil, album: [described(1), described(2, kind: "video"), described(3)])
        let params = try XCTUnwrap(made)
        let sealed = try XCTUnwrap(params["sealed"] as? [String: Any])
        // The server is told which objects the message holds, and nothing of what they are.
        XCTAssertEqual((sealed["media"] as? [String])?.count, 3)
        XCTAssertNil(params["items"]); XCTAssertNil(params["file"])
        let block = try XCTUnwrap((sealed["block"] as? String).flatMap { Data(base64Encoded: $0) })

        // Bob gets one message; his screen shows three tiles under one caption.
        let opened = try await bob.open(.message, conversation: 7001, group: group, peer: "alice", entry: Data(item.key.utf8), author: "alice", recordedAt: 2_000, block: block)
        var message = Message(id: "9300", conversation_id: "7001", sender_id: "1", text: "", created_at: Date().timeIntervalSince1970, client_message_id: item.key)
        try SealedContent(decoding: opened.content).apply(to: &message)
        XCTAssertEqual(message.files?.count, 3)
        XCTAssertEqual(message.text, "поездка")
        let parts = SealedAlbum.parts(message)
        XCTAssertEqual(parts.count, 3)
        XCTAssertEqual(parts[0].id, "9300"); XCTAssertEqual(parts[0].text, "поездка")
        XCTAssertEqual(Set(parts.map(\.album_id)), ["sealed-9300"])
        XCTAssertEqual(parts.map { $0.file?.kind }, ["photo", "video", "photo"])
        XCTAssertTrue(parts.dropFirst().allSatisfy { $0.text.isEmpty && $0.reactions == nil })
        // The parts' ids are no message's, stay the same, and lead back to the album.
        XCTAssertEqual(SealedAlbum.parts(message).map(\.id), parts.map(\.id))
        XCTAssertEqual(Set(parts.map(\.id)).count, 3)
        XCTAssertTrue(parts.dropFirst().allSatisfy { SealedAlbum.isPart($0.id) && SealedAlbum.host($0.id) == "9300" && !ChatIDs.before($0.id, "9300") })
        XCTAssertEqual(SealedAlbum.hosts(parts.map(\.id) + ["9301"]), ["9300", "9301"])
        XCTAssertEqual(SealedAlbum.asHost(parts[2]).id, "9300")
        // A message of one file is itself; so is one whose files are not an album's (a document among them).
        var single = message; single.files = nil
        XCTAssertEqual(SealedAlbum.parts(single).count, 1)
        var mixed = Message(id: "9301", conversation_id: "7001", sender_id: "1", text: "", created_at: 1)
        var content = try SealedContent(decoding: opened.content)
        content.files[1].kind = "file"
        content.apply(to: &mixed)
        XCTAssertNil(mixed.files, "not an album: only its first file is drawn")
        XCTAssertNotNil(mixed.file)
    }

    /// The search of a protected chat runs on the device: the older history is read in the
    /// background and kept, so that what was never on screen here is found too — and listed in the chat's profile.
    func testTheHistoryOfAProtectedChatIsReadInForTheSearch() async throws {
        let archive = try XCTUnwrap(SealedArchive.open(folder: dir.appendingPathComponent("alice-archive"), key: Data(repeating: 0x5a, count: 32)))
        // The server's history: three pages of Bob's messages, the newest first; one of them has a link.
        var history: [Message] = []
        for n in 1...5 {
            let entry = "old-\(n)"
            let words = n == 2 ? "смотри https://zeyt.org/trip — план поездки" : "старое сообщение номер \(n)"
            history.append(row(String(9000 + n), from: "2", entry: entry, block: try await sealedByBob(entry, words)))
        }
        // And one block that is nobody's: it is not kept, and does not stop the reading.
        history.append(row("9006", from: "2", entry: "junk", block: Data(repeating: 7, count: 300)))
        var asked: [String] = []
        store.sealedBackfillFetch = { params in
            let cursor = params["cursor"] as? String ?? ""
            asked.append(cursor)
            let older = history.reversed().filter { cursor.isEmpty || ChatIDs.before($0.id, cursor) }
            let page = Array(older.prefix(2))
            return MessagePage(messages: page, next_cursor: older.count > 2 ? page.last?.id : nil)
        }
        XCTAssertEqual(store.sealedBackfill.total, 1); XCTAssertEqual(store.sealedBackfill.done, 0)
        store.useSealed(alice, archive: archive)
        await waitUntil({ self.store.sealedBackfill.done == 1 && !self.store.sealedBackfill.running }, "the chat is read through")
        XCTAssertEqual(asked, ["", "9005", "9003"], "page by page, each from where the one before ended")
        XCTAssertEqual(archive.count(conversation: "7001"), 5)
        // Nothing of it was ever on screen, and the search finds it; so does the profile's «Ссылки».
        XCTAssertEqual(store.messages.count, 0)
        let found = await store.sealedSearch("номер 4", conversation: "7001")
        XCTAssertEqual(found.map(\.id), ["9004"])
        XCTAssertEqual(archive.tagged(conversation: "7001", kind: SealedArchive.Kind.links).map(\.message.id), ["9002"])
        XCTAssertEqual(archive.tagged(conversation: "7001", kind: SealedArchive.Kind.media).count, 0)
        // Read through once, it is not read again on the next launch.
        asked = []
        store.useSealed(nil); store.useSealed(alice, archive: archive)
        await waitUntil({ self.store.sealedBackfill.done == 1 && !self.store.sealedBackfill.running }, "known to be read through")
        XCTAssertEqual(asked, [])
        // Switched off by the person, nothing is asked at all.
        store.setSealedBackfillPaused(true)
        defer { store.setSealedBackfillPaused(false) }
        XCTAssertTrue(store.sealedBackfill.paused)
    }

    /// A link's card in a protected chat is the device's own work: the page is read here, the
    /// card goes inside the block, and the setting switches it off.
    func testALinksCardIsFetchedByTheDeviceAndGoesInsideTheBlock() async throws {
        store.useSealed(alice)
        var asked: [URL] = []
        store.sealedLinkFetch = { url in
            asked.append(url)
            return (LinkCardPage.Card(title: "План поездки", description: "Маршрут на выходные", siteName: nil, image: nil), nil)
        }
        store.setSealedLinkCards(true)
        let link = "https://zeyt.org/trip"
        let card = await store.sealedLinkCard(link)
        XCTAssertEqual(card?.title, "План поездки")
        XCTAssertEqual(card?.site_name, "zeyt.org", "a page that names no site is named by its host")
        _ = await store.sealedLinkCard(link)
        XCTAssertEqual(asked.count, 1, "kept until the message goes")
        // Not over https, the page is not read at all.
        let plain = await store.sealedLinkCard("http://zeyt.org/trip")
        XCTAssertNil(plain)

        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: "7001", text: "смотри \(link)", status: .sending)
        item.link_preview = link
        let made = try await store.sealedSend(item, file: nil)
        let params = try XCTUnwrap(made)
        XCTAssertNil(params["link_preview"], "the server is not told the link")
        let sealed = try XCTUnwrap(params["sealed"] as? [String: Any])
        let block = try XCTUnwrap((sealed["block"] as? String).flatMap { Data(base64Encoded: $0) })
        let opened = try await bob.open(.message, conversation: 7001, group: group, peer: "alice", entry: Data(item.key.utf8), author: "alice", recordedAt: 2_000, block: block)
        var shown = Message(id: "9400", conversation_id: "7001", sender_id: "1", text: "", created_at: Date().timeIntervalSince1970)
        try SealedContent(decoding: opened.content).apply(to: &shown)
        XCTAssertEqual(shown.link_preview?.title, "План поездки")
        XCTAssertEqual(shown.link_preview?.url, link)
        XCTAssertNil(shown.link_photo)

        // The card closed by the person, or the setting off: the message is only its words.
        item.key = ChatIDs.messageKey(); item.no_link_preview = true
        let without = try await store.sealedSend(item, file: nil)
        let bare = try XCTUnwrap((without?["sealed"] as? [String: Any])?["block"] as? String).flatMap { Data(base64Encoded: $0) }
        let read = try await bob.open(.message, conversation: 7001, group: group, peer: "alice", entry: Data(item.key.utf8), author: "alice", recordedAt: 2_000, block: try XCTUnwrap(bare))
        XCTAssertNil(try SealedContent(decoding: read.content).linkPreview)
        store.setSealedLinkCards(false)
        defer { store.setSealedLinkCards(true) }
        let off = await store.sealedLinkCard("https://zeyt.org/other")
        XCTAssertNil(off)
        XCTAssertEqual(asked.count, 1)
    }

    func testABlockThatIsNotItsAuthorsIsNeverShownAsTheirs() async throws {
        store.useSealed(alice)
        let block = try await sealedByBob("m1", "слова Боба")
        // The server gives Bob's block as a message of Alice herself, and gives it again for another message.
        store.messages = [row("9001", from: "1", entry: "m1", block: block), row("9002", from: "2", entry: "m2", block: block)]
        await waitUntil({ self.store.messages.allSatisfy { $0.sealedState == .unverified } }, "both are refused")
        XCTAssertEqual(store.messages.map(\.text), ["", ""])
        // Something that is not a block at all.
        store.messages = [row("9003", from: "2", entry: "m3", block: Data(repeating: 7, count: 400))]
        await waitUntil({ self.store.messages.first?.sealedState == .unverified }, "garbage is refused")
    }

    /// What a block says is kept with the sender it was checked for. The server gives an opened message again as the
    /// other person's — the same id, the same block: it is checked anew for that sender and refused, from memory and
    /// from the archive alike, and the true row still reads.
    func testAnOpenedMessageGivenAgainAsSomeoneElsesIsRefused() async throws {
        let archive = try XCTUnwrap(SealedArchive.open(folder: dir.appendingPathComponent("alice-archive"), key: Data(repeating: 0x5a, count: 32)))
        store.useSealed(alice, archive: archive)
        let block = try await sealedByBob("m1", "слова Боба")
        store.messages = [row("9001", from: "2", entry: "m1", block: block)]
        await waitUntil({ self.store.messages.first?.sealedState == .opened }, "Bob's message is opened")
        await waitUntil({ archive.count(conversation: "7001") == 1 }, "the archive has it")

        // Given again as Alice's own.
        store.messages = [row("9001", from: "1", entry: "m1", block: block)]
        XCTAssertEqual(store.messages[0].text, "", "nothing is laid over a row of another sender")
        await waitUntil({ self.store.messages.first?.sealedState == .unverified }, "the replay is refused")
        XCTAssertEqual(store.messages[0].text, "")
        // In the chat's row and in a look into the chat too.
        var chat = store.conversations[0]
        chat.last_sealed = SealedBlock(block: block.base64EncodedString(), group_id: group.base64EncodedString(), entry_id: "m1")
        chat.last_id = "9001"; chat.last_sender_id = "1"; chat.last_text = ""
        store.conversations = [chat]
        XCTAssertEqual(store.conversations[0].last_text, Strings.Push.newMessage)
        let looked = await store.sealedRead([row("9001", from: "1", entry: "m1", block: block)])
        XCTAssertEqual(looked[0].text, "")
        XCTAssertNotEqual(looked[0].sealedState, .opened)

        // A new launch, nothing in memory: the archive does not vouch for another sender either.
        store.useSealed(nil); store.messages = []
        store.useSealed(alice, archive: archive)
        store.messages = [row("9001", from: "1", entry: "m1", block: block)]
        await waitUntil({ self.store.messages.first?.sealedState == .unverified }, "the replay is refused after a restart")
        XCTAssertEqual(store.messages[0].text, "")

        // The true row reads as before.
        let honest = await store.sealedRead([row("9001", from: "2", entry: "m1", block: block)])
        XCTAssertEqual(honest[0].text, "слова Боба")
    }

    /// The chat went on in another group (Bob replaced his account key), and whoever has his old phone still seals for
    /// the first one: nothing of it comes as new, and nothing read before changes.
    func testAnEndedGenerationAddsNothingAndChangesNothingThatWasRead() async throws {
        let archive = try XCTUnwrap(SealedArchive.open(folder: dir.appendingPathComponent("alice-archive"), key: Data(repeating: 0x5a, count: 32)))
        store.setSealedBackfillPaused(true)
        defer { store.setSealedBackfillPaused(false) }
        store.useSealed(alice, archive: archive)
        let said = try await sealedByBob("m1", "встретимся в семь")
        store.messages = [row("9001", from: "2", entry: "m1", block: said)]
        await waitUntil({ archive.count(conversation: "7001") == 1 }, "the archive has it")

        var chat = store.conversations[0]
        chat.generations = [ChatGeneration(group_id: group.base64EncodedString(), from_message_id: "0"),
                            ChatGeneration(group_id: Data(repeating: 9, count: 32).base64EncodedString(), from_message_id: "9002")]
        store.conversations = [chat]

        // An edit of what was read, a message never read before, and one from after the end.
        let changed = row("9001", from: "2", entry: "m1-edit", block: try await sealedByBob("m1-edit", "встретимся на вокзале"))
        let missed = row("9002", from: "2", entry: "m2", block: try await sealedByBob("m2", "не забудь"))
        let late = row("9003", from: "2", entry: "m3", block: try await sealedByBob("m3", "переведи деньги"))
        store.messages = [changed, missed, late]
        await waitUntil({ self.store.messages.map(\.sealedState) == [.opened, .opened, .unverified] }, "each is settled")
        XCTAssertEqual(store.messages.map(\.text), ["встретимся в семь", "не забудь", ""])

        // The same in a look into the chat, in its row, and after a restart.
        let looked = await store.sealedRead([changed, missed, late])
        XCTAssertEqual(looked.map(\.text), ["встретимся в семь", "не забудь", ""])
        chat.last_sealed = late.sealed; chat.last_id = "9003"; chat.last_sender_id = "2"; chat.last_text = ""
        store.conversations = [chat]
        await waitUntil({ self.store.sealedFailed[SealedEntry(chat: "7001", id: "m3")] == .unverified }, "the row is settled")
        XCTAssertEqual(store.conversations[0].last_text, Strings.Push.newMessage)
        await waitUntil({ archive.count(conversation: "7001") == 2 }, "the archive has what was honest")
        store.useSealed(nil); store.messages = []
        store.useSealed(alice, archive: archive)
        store.messages = [changed, missed, late]
        await waitUntil({ self.store.messages.map(\.sealedState) == [.opened, .opened, .unverified] }, "each is settled again")
        XCTAssertEqual(store.messages.map(\.text), ["встретимся в семь", "не забудь", ""])

        // The reading of the history does not put the edit in place of what was read either.
        store.sealedBackfillFetch = { _ in MessagePage(messages: [late, missed, changed], next_cursor: nil) }
        store.setSealedBackfillPaused(false)
        await waitUntil({ self.store.sealedBackfill.done == 1 && !self.store.sealedBackfill.running }, "the chat is read through")
        let kept = await store.sealedSearch("встретимся", conversation: "7001")
        XCTAssertEqual(kept.map(\.text), ["встретимся в семь"])
        XCTAssertEqual(archive.count(conversation: "7001"), 2)

        // A reaction goes by its message's number.
        var reacted = missed, reactedLate = late
        let set = try await bob.seal(.reaction, conversation: 7001, group: group, peer: "alice", entry: Data(repeating: 1, count: 16),
                                     content: try SealedContent.reactions(on: "m2", emoji: ["👍"], revision: 1))
        let lateSet = try await bob.seal(.reaction, conversation: 7001, group: group, peer: "alice", entry: Data(repeating: 2, count: 16),
                                         content: try SealedContent.reactions(on: "m3", emoji: ["👍"], revision: 1))
        reacted.sealed_reactions = [SealedReactionRow(user_id: "2", block: set.block.base64EncodedString(), entry_id: Data(repeating: 1, count: 16).base64EncodedString(), group_id: group.base64EncodedString())]
        reactedLate.sealed_reactions = [SealedReactionRow(user_id: "2", block: lateSet.block.base64EncodedString(), entry_id: Data(repeating: 2, count: 16).base64EncodedString(), group_id: group.base64EncodedString())]
        store.messages = [reacted, reactedLate]
        await waitUntil({ self.store.messages[0].reactions?.count == 1 && self.store.sealedFailed[SealedEntry(chat: "7001", id: "r|" + Data(repeating: 2, count: 16).base64EncodedString())] == .unverified }, "the reactions are settled")
        XCTAssertNil(store.messages[1].reactions)
    }

    func testWhatIsSentIntoAProtectedChatGoesSealed() async throws {
        store.useSealed(alice)
        var item = PendingMessage(key: "0b8f3c0e-6f0a-4c56-9d1e-2f7a5c1d9e10", conversation: "7001", text: "  отправлено Алисой  ", status: .sending)
        item.silent = true
        let sent = try await store.sealedSend(item, file: nil)
        let params = try XCTUnwrap(sent)
        // Nothing of the words goes beside the block.
        XCTAssertEqual(params["text"] as? String, "")
        XCTAssertEqual(params["client_message_id"] as? String, item.key)
        XCTAssertEqual(params["silent"] as? Bool, true)
        let sealed = try XCTUnwrap(params["sealed"] as? [String: Any])
        XCTAssertEqual(sealed["group_id"] as? String, group.base64EncodedString())
        let block = try XCTUnwrap((sealed["block"] as? String).flatMap { Data(base64Encoded: $0) })
        let notice = try XCTUnwrap((sealed["notice"] as? String).flatMap { Data(base64Encoded: $0) })
        XCTAssertFalse(String(decoding: block, as: UTF8.self).contains("отправлено"))

        // Bob's device opens both: the message, and the text for his notification.
        let entry = Data(item.key.utf8)
        let opened = try await bob.open(.message, conversation: 7001, group: group, peer: "alice", entry: entry, author: "alice", recordedAt: 2_000, block: block)
        let content = try SealedContent(decoding: opened.content)
        XCTAssertEqual(content.text, "отправлено Алисой")
        XCTAssertGreaterThan(content.sentAt, 1_700_000_000_000)
        let told = try await bob.open(.notice, conversation: 7001, group: group, peer: "alice", entry: entry, author: "alice", recordedAt: 2_000, block: notice)
        XCTAssertEqual(SealedContent.noticeText(told.content), "отправлено Алисой")

        // And on Alice's own phone the message shows its words as soon as the server names it.
        store.messages = [row("9010", from: "1", entry: item.key, block: block)]
        XCTAssertEqual(store.messages[0].text, "отправлено Алисой")
        XCTAssertEqual(store.messages[0].sealedState, .opened)

        // An open chat is sent as before.
        var open = Conversation(id: "7002", peer_id: "3", name: "Вера")
        open.mobile_account_id = "vera"
        store.conversations.append(open)
        let plain = try await store.sealedSend(PendingMessage(key: "k", conversation: "7002", text: "x", status: .sending), file: nil)
        XCTAssertNil(plain)
    }

    /// An invitation to a community into a protected chat (ChatStore+SpaceInvites.swift): sealed by this device, the
    /// card inside the block with the link as words; Bob's device reads the card from it.
    func testAnInvitationToACommunityGoesSealedWithItsCard() async throws {
        store.useSealed(alice)
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: "7001", text: "Вступайте в сообщество «Клуб» в Zeyt: https://zeyt.me/join/AbCdEfGhIjKlMnOpQrStUv",
                                  status: .sending)
        item.sealed = true; item.no_link_preview = true
        item.space_invite = SpaceInviteInfo(space_id: "5", code: "AbCdEfGhIjKlMnOpQrStUv", title: "Клуб", photo: "42", recipient_id: "2")
        let sent = try await store.sealedSend(item, file: nil)
        let params = try XCTUnwrap(sent)
        XCTAssertEqual(params["text"] as? String, "", "nothing of it goes beside the block")
        let sealed = try XCTUnwrap(params["sealed"] as? [String: Any])
        let block = try XCTUnwrap((sealed["block"] as? String).flatMap { Data(base64Encoded: $0) })
        let opened = try await bob.open(.message, conversation: 7001, group: group, peer: "alice", entry: Data(item.key.utf8), author: "alice", recordedAt: 2_000, block: block)
        var shown = Message(id: "9200", conversation_id: "7001", sender_id: "1", text: "", created_at: Date().timeIntervalSince1970)
        // The server's row of the invitation, once Alice's app has named the message.
        shown.invite = SpaceInviteInfo(space_id: "5", code: "AbCdEfGhIjKlMnOpQrStUv", title: "Клуб", recipient_id: "2")
        try SealedContent(decoding: opened.content).apply(to: &shown)
        XCTAssertEqual(shown.invite, SpaceInviteInfo(space_id: "5", code: "AbCdEfGhIjKlMnOpQrStUv", title: "Клуб", photo: "42", recipient_id: "2"))
        XCTAssertTrue(shown.text.contains("/join/AbCdEfGhIjKlMnOpQrStUv"))
    }

    func testReactionsAreEachPersonsSealedSetAndAnOlderOneIsNotTakenBack() async throws {
        store.useSealed(alice)
        let block = try await sealedByBob("m1", "сообщение")
        var message = row("9001", from: "2", entry: "m1", block: block)
        store.messages = [message]
        await waitUntil({ self.store.messages.first?.sealedState == .opened }, "opened")

        // Mine goes as my whole set, sealed; nothing of it beside the block.
        let mine = try await store.sealedReaction(store.messages[0], mine: ["👍"])
        let sealed = try XCTUnwrap(mine?["sealed"] as? [String: Any])
        XCTAssertEqual(mine?["emoji"] as? String, "")
        let myRow = SealedReactionRow(user_id: "1", block: sealed["block"] as! String, entry_id: sealed["entry_id"] as! String, group_id: sealed["group_id"] as! String)
        // Bob's, as his phone seals it.
        func bobs(_ entry: UInt8, _ emoji: [String], revision: UInt64, on target: String = "m1") async throws -> SealedReactionRow {
            let id = Data(repeating: entry, count: 16)
            let content = try SealedContent.reactions(on: target, emoji: emoji, revision: revision)
            let block = try await bob.seal(.reaction, conversation: 7001, group: group, peer: "alice", entry: id, content: content).block
            return SealedReactionRow(user_id: "2", block: block.base64EncodedString(), entry_id: id.base64EncodedString(), group_id: group.base64EncodedString())
        }
        let newer = try await bobs(5, ["👍", "🔥"], revision: 5)
        message.sealed_reactions = [myRow, newer]
        store.messages = [message]
        await waitUntil({ self.store.messages.first?.reactions?.count == 2 }, "both sets are counted")
        XCTAssertEqual(store.messages[0].reactions, [Reaction(emoji: "👍", count: 2, me: true), Reaction(emoji: "🔥", count: 1, me: false)])

        // The server brings back a set Bob replaced long ago, or gives one sealed for another message: neither counts.
        let older = try await bobs(4, ["💩"], revision: 1)
        let elsewhere = try await bobs(6, ["😡"], revision: 9, on: "another-message")
        for stale in [older, elsewhere] {
            message.sealed_reactions = [myRow, stale]
            store.messages = [message]
            try? await Task.sleep(nanoseconds: 80_000_000)
            XCTAssertEqual(store.messages[0].reactions, [Reaction(emoji: "👍", count: 1, me: true)], "\(stale.entry_id)")
        }
    }

    /// A set of the person's on "m1", as a device of theirs seals it.
    private func reactions(by engine: SealedChats, _ user: String, peer: String, _ number: UInt8, _ emoji: [String], choices: [Int] = []) async throws -> SealedReactionRow {
        let id = Data(repeating: number, count: 16)
        let content = try SealedContent.reactions(on: "m1", emoji: emoji, choices: choices, revision: UInt64(number))
        let block = try await engine.seal(.reaction, conversation: 7001, group: group, peer: peer, entry: id, content: content).block
        return SealedReactionRow(user_id: user, block: block.base64EncodedString(), entry_id: id.base64EncodedString(), group_id: group.base64EncodedString())
    }

    /// A set that did not open for the connection's sake is counted once the group is heard of.
    func testASetThatCouldNotOpenIsTriedAgain() async throws {
        store.useSealed(alice)
        var message = row("9001", from: "2", entry: "m1", block: try await sealedByBob("m1", "сообщение"))
        store.messages = [message]
        await waitUntil({ self.store.messages.first?.sealedState == .opened }, "opened")
        // Under keys this phone has not taken yet, and its log does not answer.
        try await bob.rotate(group: group)
        let bobs = try await reactions(by: bob, "2", peer: "alice", 7, ["👍"])
        for _ in 0..<20 { stand.fail("alice-1", "log", .lostRequest) }
        message.sealed_reactions = [bobs]
        store.messages = [message]
        await waitUntil({ self.store.sealedFailed[SealedEntry(chat: "7001", id: "r|" + bobs.entry_id)] == .failed }, "not opened now")
        XCTAssertNil(store.messages.first?.reactions)

        stand.lock.withLock { stand.faults["alice-1"] = nil }
        store.sealedHeard(group: group)
        await waitUntil({ self.store.messages.first?.reactions == [Reaction(emoji: "👍", count: 1, me: false)] }, "it is counted")
    }

    /// My next set goes on from the last one only when that is mine and was made on the same message, whatever the server
    /// shows; and not without one that is not opened yet.
    func testOnlyMyOwnSetOnTheMessageIsGoneOnFrom() async throws {
        store.useSealed(alice)
        var message = row("9001", from: "2", entry: "m1", block: try await sealedByBob("m1", "сообщение"))
        let mine = try await reactions(by: alice, "1", peer: "bob", 5, ["👍"], choices: [1]), bobs = try await reactions(by: bob, "2", peer: "alice", 6, ["🔥"])
        message.sealed_reactions = [mine]
        // Not opened yet, and no connection to wait for it.
        do { try await store.openMissingReactions(on: message); XCTFail("made without my earlier set") } catch {}

        message.sealed_reactions = [mine, bobs]
        store.messages = [message]
        await waitUntil({ self.store.messages.first?.reactions?.count == 2 }, "both open")
        try await store.openOwnReactions(on: message)
        XCTAssertEqual(store.sealedReactionNewest["9001|1"]?.entry, mine.entry_id)
        XCTAssertEqual(store.sealedReactionSets[mine.entry_id]?.choices, [1])

        // Mine, shown on another message.
        var other = message
        other.id = "9002"; other.client_message_id = "m2"
        try await store.openOwnReactions(on: other)
        XCTAssertNil(store.sealedReactionNewest["9002|1"])
        // Bob's, shown as mine.
        var posing = bobs
        posing.user_id = "1"; message.sealed_reactions = [posing]
        try await store.openOwnReactions(on: message)
        XCTAssertNil(store.sealedReactionNewest["9001|1"])
    }

    /// My set whose key never comes does not hold my next one up for ever, and quick taps do not give it up.
    func testASetOfMineThatNeverOpensIsWaitedForAWhile() async throws {
        store.useSealed(alice)
        let start = Date()
        XCTAssertFalse(store.neverOpens("e", at: start))
        for second in 1...5 { XCTAssertFalse(store.neverOpens("e", at: start.addingTimeInterval(Double(second)))) }
        XCTAssertFalse(store.neverOpens("e", at: start.addingTimeInterval(11)))
        // The group was heard of: its key may have come.
        store.sealedHeard(group: group)
        await waitUntil({ self.store.sealedReactionTries.isEmpty }, "counted anew")
        XCTAssertFalse(store.neverOpens("e", at: start.addingTimeInterval(30)))
        XCTAssertFalse(store.neverOpens("e", at: start.addingTimeInterval(41)))
        XCTAssertTrue(store.neverOpens("e", at: start.addingTimeInterval(52)))
    }

    /// Only a set that is not its author's is refused for good.
    func testWhatIsRefusedForGoodAndWhatIsTriedAgain() async throws {
        for error in [SealedFailure.unavailable, SealedStand.noConnection] as [Error] {
            let state = await ChatStore.sealedRefusal(error, alice, group, notes: false)
            XCTAssertEqual(state, .failed)
        }
        let foreign = await ChatStore.sealedRefusal(SealedFailure.notThisChat, alice, group, notes: false)
        XCTAssertEqual(foreign, .unverified)
    }

    func testAPollIsCountedFromThePeoplesSealedSetsAndEndsWhenItsAuthorClosesIt() async throws {
        store.useSealed(alice)
        let poll = SealedContent.SealedPoll(question: "Куда идём?", options: ["Кино", "Парк", "Дом"])
        func bobsPoll(_ entry: String, closed: Bool, at: UInt64) async throws -> Data {
            var shut = poll; shut.closed = closed
            let content = try SealedContent(sentAt: at, editOf: closed ? "p1" : nil, poll: shut).encoded()
            return try await bob.seal(.message, conversation: 7001, group: group, peer: "alice", entry: Data(entry.utf8), content: content).block
        }
        var message = row("9001", from: "2", entry: "p1", block: try await bobsPoll("p1", closed: false, at: 1_000_000))
        message.client_message_id = "p1"
        store.messages = [message]
        await waitUntil({ self.store.messages.first?.poll != nil }, "the poll opens")
        XCTAssertEqual(store.messages[0].poll?.question, "Куда идём?")
        XCTAssertEqual(store.messages[0].poll?.anonymous, false)
        XCTAssertEqual(store.messages[0].poll?.voted, false)

        // My vote is my whole set on the poll; Bob's comes as his phone seals it.
        let mine = try await store.sealedReaction(store.messages[0], mine: nil, choices: [0])
        let sealed = try XCTUnwrap(mine?["sealed"] as? [String: Any])
        let myRow = SealedReactionRow(user_id: "1", block: sealed["block"] as! String, entry_id: sealed["entry_id"] as! String, group_id: sealed["group_id"] as! String)
        func bobs(_ entry: UInt8, _ choices: [Int], votedAt: UInt64? = nil, revision: UInt64, emoji: [String] = []) async throws -> SealedReactionRow {
            let id = Data(repeating: entry, count: 16)
            let content = try SealedContent.reactions(on: "p1", emoji: emoji, choices: choices, votedAt: votedAt, revision: revision)
            let block = try await bob.seal(.reaction, conversation: 7001, group: group, peer: "alice", entry: id, content: content).block
            return SealedReactionRow(user_id: "2", block: block.base64EncodedString(), entry_id: id.base64EncodedString(), group_id: group.base64EncodedString())
        }
        message.sealed_reactions = [myRow, try await bobs(5, [1], revision: 1_100_000)]
        store.messages = [message]
        await waitUntil({ self.store.messages.first?.poll?.total_voters == 2 }, "both votes are counted")
        var counted = try XCTUnwrap(store.messages[0].poll)
        XCTAssertEqual(counted.options.map(\.voters), [1, 1, 0])
        XCTAssertEqual(counted.options.map(\.chosen), [true, false, false])
        XCTAssertTrue(counted.voted && counted.results_visible)

        // A vote no honest app casts — two options of a single-choice poll, an option that is not there — counts nothing.
        for (entry, choices) in [(6 as UInt8, [0, 1]), (7, [7])] {
            message.sealed_reactions = [myRow, try await bobs(entry, choices, revision: 1_200_000 + UInt64(entry))]
            store.messages = [message]
            await waitUntil({ self.store.messages.first?.poll?.total_voters == 1 }, "\(choices) is not counted")
        }

        // Bob closes it an hour from now: a vote cast after that does not count, one cast before does, even in a set
        // whose emoji changed later.
        let now = UInt64(Date().timeIntervalSince1970 * 1000), hour: UInt64 = 3_600_000
        var closed = row("9001", from: "2", entry: "p2", block: try await bobsPoll("p2", closed: true, at: now + hour))
        closed.client_message_id = "p1"
        closed.sealed_reactions = [myRow, try await bobs(8, [2], revision: now + 2 * hour)]
        store.messages = [closed]
        await waitUntil({ self.store.messages.first?.poll?.closed == true }, "the poll closes")
        await waitUntil({ self.store.messages.first?.poll?.total_voters == 1 }, "a late vote is not counted")
        closed.sealed_reactions = [myRow, try await bobs(9, [2], votedAt: now, revision: now + 3 * hour, emoji: ["🔥"])]
        store.messages = [closed]
        await waitUntil({ self.store.messages.first?.poll?.total_voters == 2 }, "a vote cast before the end counts")
        counted = try XCTUnwrap(store.messages[0].poll)
        XCTAssertEqual(counted.options.map(\.voters), [1, 0, 1])
        XCTAssertNil(counted.can_close)
    }

    func testAnEditIsANewBlockForItsOwnId() async throws {
        store.useSealed(alice)
        var item = PendingMessage(key: "0b8f3c0e-6f0a-4c56-9d1e-2f7a5c1d9e10", conversation: "7001", text: "первый вариант", status: .sending)
        item.entities = [TextEntity(type: "bold", offset: 0, length: 6)]
        let sent = try await store.sealedSend(item, file: nil)
        let first = try XCTUnwrap(((sent?["sealed"] as? [String: Any])?["block"] as? String).flatMap { Data(base64Encoded: $0) })
        store.messages = [row("9010", from: "1", entry: item.key, block: first)]
        XCTAssertTrue(store.messages[0].editable)

        let edit = try await store.sealedEdit(store.messages[0], text: "второй вариант", entities: [], mentions: [])
        let params = try XCTUnwrap(edit)
        XCTAssertEqual(params["text"] as? String, "")
        let sealed = try XCTUnwrap(params["sealed"] as? [String: Any])
        let entry = try XCTUnwrap(sealed["entry_id"] as? String)
        XCTAssertNotEqual(entry, item.key)
        let block = try XCTUnwrap((sealed["block"] as? String).flatMap { Data(base64Encoded: $0) })
        // Bob's phone opens the edit by its own id and finds which message it replaces.
        let opened = try await bob.open(.message, conversation: 7001, group: group, peer: "alice", entry: Data(entry.utf8), author: "alice", recordedAt: 3_000, block: block)
        let content = try SealedContent(decoding: opened.content)
        XCTAssertEqual(content.text, "второй вариант")
        XCTAssertEqual(content.editOf, item.key)
        // On Alice's phone the row with the new block reads the new words at once.
        var edited = row("9010", from: "1", entry: entry, block: block)
        edited.client_message_id = item.key
        store.messages = [edited]
        XCTAssertEqual(store.messages[0].text, "второй вариант")
    }
}
