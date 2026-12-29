import Combine
import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// A mark «Проверено» says of one key that it was compared. Wherever the mark came
/// from, it stops the chat at any other key, also where this device has not met the person yet.
@MainActor final class VerifiedMarksTests: ScriptedChatCase {
    private var dir: URL!
    private var stand: SealedStand!
    private var secrets: [String: AccountKey] = [:]
    private let accounts = FakeKeysServer()
    /// The stand's.
    private let serverKey = Data(repeating: 0x42, count: 32)
    private var phones: [KeysStore] = []
    private var wires: [AnyCancellable] = []

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-marks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stand = SealedStand(); secrets = [:]
    }

    override func tearDown() async throws {
        wires = []
        phones.forEach { $0.teardown() }; phones = []
        try await super.tearDown()
        try? FileManager.default.removeItem(at: dir)
    }

    private func phone(_ session: String) async -> KeysStore {
        let store = KeysStore(environment: .init(api: accounts.phone("alice", session), vault: MemoryKeyVault(), directory: dir.appendingPathComponent(session),
                                                 serverKey: serverKey, pause: { _ in try await Task.sleep(nanoseconds: 1_000_000) }))
        phones.append(store)
        store.start(account: "alice", enabled: true)
        await wait("the service answered") { store.phase != .checking && store.phase != .off }
        return store
    }

    /// Bob's phone with his account key of now, in both directories.
    private func bob(_ number: UInt8, version: UInt32) throws -> SealedChats {
        let engine = try stand.engine("bob", number, in: dir, keys: &secrets, version: version)
        accounts.keys["bob"] = stand.lock.withLock { stand.keys["bob"] }
        return engine
    }

    /// The engine of a phone of Alice's, which others can add to their groups.
    private func engine(_ keys: KeysStore) async throws -> SealedChats {
        let name = "alice-\(keys.deviceID ?? "")"
        let chats = try XCTUnwrap(keys.sealedChats(link: stand.link(name, account: "alice")))
        let key = try XCTUnwrap(accounts.keys["alice"]), device = await chats.device
        stand.lock.withLock {
            stand.keys["alice"] = key
            if !stand.devices.contains(where: { $0.name == name }) { stand.devices.append((name, "alice", device)) }
        }
        return chats
    }

    /// As AppKeys.attach does.
    private func attach(_ keys: KeysStore, to store: ChatStore) {
        store.sealedTrust = { keys.verifiedKey($0) }
        store.sealedUnmark = { keys.goOnUnverified(peer: $0, under: $1) }
        wires.append(keys.$verifiedRevision.dropFirst().sink { _ in DispatchQueue.main.async { store.sealedTrustChanged() } })
    }

    /// Alice lost her phone and has the recovery code, which brings whom she verified. Before her new phone opened the
    /// chat for the first time, Bob's key changed: what it is told is the first it sees of him.
    func testAKeyChangedBeforeANewPhoneMetThePersonIsStoppedAt() async throws {
        let lost = await phone("s1")
        XCTAssertEqual(lost.phase, .confirmed)
        _ = try bob(2, version: 1)
        let compared = try XCTUnwrap(accounts.keys["bob"]?.key)
        lost.markVerified(peer: "bob", key: compared)
        let code = try XCTUnwrap(lost.newRecoveryCode())
        let saved = await lost.saveRecoveryCode(code)
        XCTAssertTrue(saved, lost.notice ?? "")
        lost.teardown()

        let theirs = try bob(3, version: 2)
        let keys = await phone("s2")
        let restored = await keys.restore(code: code)
        XCTAssertTrue(restored, keys.notice ?? "")
        XCTAssertEqual(keys.verifiedKey("bob"), compared, "the mark came with the code")
        let chats = try await engine(keys)
        let group = try await theirs.protect(conversation: "7001", peer: "alice")
        await chats.connected()

        var conversation = chat("7001")
        conversation.mobile_account_id = "bob"; conversation.e2ee_since = "0"
        conversation.generations = [ChatGeneration(group_id: group.base64EncodedString(), from_message_id: "0")]
        let said = try await theirs.seal(.message, conversation: 7001, group: group, peer: "alice", entry: Data("m1".utf8),
                                         content: try SealedContent(sentAt: 1_000_000, text: "это новый телефон").encoded())
        var incoming = message(9001, "7001", "", from: "97001", key: "m1")
        incoming.sealed = SealedBlock(block: said.block.base64EncodedString(), group_id: group.base64EncodedString(), ring_version: 1, entry_id: "m1")
        server.answer = { [unowned self] op, _ in
            switch op {
            case "list": return self.list(conversation)
            case "messages": return ["messages": [self.json(incoming)], "next_cursor": ""]
            default: return [String: Any]()
            }
        }
        let store = await connected()
        attach(keys, to: store)
        store.useSealed(chats)
        store.open(store.conversations[0])

        await wait("the chat is held") { store.sealedKeyHolds["7001"] != nil }
        await wait("the message waits for the code") { store.messages.first?.sealedState == .keyChanged }
        do {
            _ = try await store.sealedSend(PendingMessage(key: ChatIDs.messageKey(), conversation: "7001", text: "привет", status: .sending), file: nil)
            XCTFail("sealed for a key that is not the one compared")
        } catch let error as ChatError { XCTAssertEqual(error.reason, "e2ee_key_changed") }
        let files = await chats.filesKeys(of: ["bob"])
        XCTAssertEqual(files["bob"], .changed(pinned: compared, now: try XCTUnwrap(accounts.keys["bob"]?.key)))

        // Compared, or gone on with, it opens as on a phone that has known him.
        let wentOn = await store.goOnUnverified("7001")
        XCTAssertTrue(wentOn)
        await wait("the message reads") { store.messages.first?.text == "это новый телефон" }
    }

    /// The same where the chat is not protected yet: it does not turn protected under the new key by itself.
    func testAnOpenChatIsNotProtectedUnderAKeyThatIsNotTheOneCompared() async throws {
        _ = try bob(2, version: 1)
        let keys = await phone("s1")
        keys.markVerified(peer: "bob", key: try XCTUnwrap(accounts.keys["bob"]?.key))
        _ = try bob(3, version: 2)
        let chats = try await engine(keys)
        server.features += ["e2ee_dm"]
        var conversation = chat("7002")
        conversation.mobile_account_id = "bob"
        server.answer = { [unowned self] op, _ in op == "list" ? self.list(conversation) : op == "messages" ? ["messages": [Any]()] : [String: Any]() }
        let store = await connected()
        attach(keys, to: store)
        store.useSealed(chats)
        store.open(store.conversations[0])
        await wait("the chat is held") { store.sealedKeyHolds["7002"]?.key == self.accounts.keys["bob"]?.key }
        XCTAssertTrue(stand.lock.withLock { stand.generations["7002"] == nil })
        let wentOn = await store.goOnUnverified("7002")
        XCTAssertTrue(wentOn)
        await wait("it goes on") { store.sealedKeyHolds.isEmpty }
        let now = try XCTUnwrap(accounts.keys["bob"]?.key)
        for _ in 0..<500 where await !chats.isTaken(now, of: "bob") { await pause(0.002) }
        let taken = await chats.isTaken(now, of: "bob")
        XCTAssertTrue(taken)
    }

    /// A person compared before their chat began is known by that key; one this device knows already stays as known.
    func testAMarkIsTheKeyThePersonIsKnownBy() async throws {
        let first = Data(repeating: 5, count: 32), other = Data(repeating: 6, count: 32)
        let keys = await phone("s1")
        let chats = try await engine(keys)
        keys.markVerified(peer: "bob", key: first)
        for _ in 0..<500 where await !chats.isTaken(first, of: "bob") { await pause(0.002) }
        var known = await chats.isTaken(first, of: "bob")
        XCTAssertTrue(known)
        keys.markVerified(peer: "bob", key: other)
        await pause(0.05)
        known = await chats.isTaken(first, of: "bob")
        XCTAssertTrue(known, "another key is taken only as a change (accept)")
    }

    /// «Сверить код» and «Продолжить без сверки» stand under a message only where there is something to choose.
    func testOnlyAHeldChatsMessagesOfferTheChoice() throws {
        var message = message(1, "7001")
        message.sealedState = .keyChanged
        XCTAssertEqual(message.sealedNotice?.entities.compactMap(\.url), [])
        let held = try XCTUnwrap(message.sealedNotice(held: true))
        XCTAssertEqual(held.entities.compactMap(\.url), [Message.compareKeyURL, Message.goOnURL])
        let words = held.text as NSString
        XCTAssertEqual(held.entities.filter { $0.url != nil }.map { words.substring(with: NSRange(location: $0.offset, length: $0.length)) },
                       [Strings.Chat.keyChangedAction, Strings.Chat.keyHoldGoOn])
        message.sealedState = .unverified
        XCTAssertEqual(message.sealedNotice(held: true)?.entities.compactMap(\.url), [])
    }

    /// The demonstration's chat that waits: going on opens it with its message, and it does not wait again.
    func testTheDemonstrationShowsAChatThatWaitsAndGoesOn() async throws {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data),
                                                  transports: DemoTransportFactory(server: DemoChatServer(empty: false, group: true, calls: true, keyHold: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        let store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        defer { store.teardown() }
        store.setActive(true); await store.start()
        let id = DemoChatServer.held.conversation
        await wait("the list") { store.conversations.contains { $0.id == id } }
        XCTAssertEqual(store.conversations.first { $0.id == id }?.last_text, Strings.Push.newMessage)
        store.open(id: id)
        await wait("the message waits") { store.messages.last?.sealedState == .keyChanged }
        XCTAssertNotNil(store.sealedKeyHolds[id])
        let wentOn = await store.goOnUnverified(id)
        XCTAssertTrue(wentOn)
        XCTAssertNil(store.sealedKeyHolds[id])
        XCTAssertEqual(store.sealedKeyLines[id]?.count, 1)
        XCTAssertEqual(store.messages.last?.text, DemoChatServer.held.text)
        store.open(id: "202"); store.open(id: id)
        await wait("open again") { store.messages.last?.text == DemoChatServer.held.text }
        XCTAssertNil(store.sealedKeyHolds[id])
    }
}
