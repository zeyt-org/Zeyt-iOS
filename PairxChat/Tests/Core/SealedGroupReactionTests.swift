import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// Reactions in a protected group chat: whose each is the page says only beside a message of theirs.
@MainActor final class SealedGroupReactionTests: XCTestCase {
    private var dir: URL!
    private var stand: SealedStand!
    private var accounts: [String: AccountKey] = [:]
    private var stores: [ChatStore] = []

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-group-reactions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        stand = SealedStand(); stand.keepsCopies = true; accounts = [:]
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
    private func block(_ engine: SealedChats, _ id: String, in group: Data) async throws -> Data {
        let content = try SealedContent(sentAt: 1_000_000, text: "слова \(id)").encoded()
        return try await engine.seal(.message, conversation: 7001, group: group, peer: SealedChats.groupChat, entry: Data(id.utf8), content: content).block
    }
    private func message(_ engine: SealedChats, _ id: String, _ number: String, from sender: String, _ account: String, in group: Data) async throws -> Message {
        let sealed = try await block(engine, id, in: group)
        var message = Message(id: number, conversation_id: "7001", sender_id: sender, text: "", created_at: 1_000, client_message_id: id)
        message.sender_account_id = account
        message.sealed = SealedBlock(block: sealed.base64EncodedString(), group_id: group.base64EncodedString(), ring_version: nil, entry_id: id)
        return message
    }
    private func store(_ account: String, _ user: String, group: Data) -> ChatStore {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: account, storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        let store = ChatStore(account: account, demo: .data, dependencies: dependencies, requestTimeout: 2)
        stores.append(store)
        store.selfID = user
        var chat = Conversation(id: "7001", peer_id: "", name: "Друзья")
        chat.kind = "group"; chat.e2ee_since = "0"
        chat.generations = [ChatGeneration(group_id: group.base64EncodedString(), from_message_id: "0")]
        store.conversations = [chat]
        return store
    }
    private func waitUntil(_ condition: @escaping () -> Bool, _ what: String, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)", file: file, line: line)
    }

    /// Someone puts a heart on a message and writes only after it. The page names their account with their own message, which
    /// comes later in it: the heart is counted all the same. (The stand has one device in a group chat, so it is both people.)
    func testAReactionOfSomeoneWhoWritesLaterIsCounted() async throws {
        let alice = try await device("alice", 1)
        let group = try await alice.protectGroup(conversation: "7001", people: [.init(account: "alice", role: .owner)], profile: Data("profile".utf8))
        var first = try await message(alice, "a1", "9001", from: "1", "alice", in: group)
        let entry = Data(repeating: 7, count: 16)
        let heart = try await alice.seal(.reaction, conversation: 7001, group: group, peer: SealedChats.groupChat, entry: entry,
                                         content: try SealedContent.reactions(on: "a1", emoji: ["❤️"], revision: 1)).block
        first.sealed_reactions = [SealedReactionRow(user_id: "5", block: heart.base64EncodedString(), entry_id: entry.base64EncodedString(),
                                                    group_id: group.base64EncodedString())]
        let second = try await message(alice, "b1", "9002", from: "5", "alice", in: group)

        let store = store("alice", "1", group: group)
        store.useSealed(alice)
        store.messages = [first]
        await waitUntil({ store.messages.first?.sealedState == .opened }, "the first is read")
        XCTAssertNil(store.messages.first?.reactions)
        XCTAssertNotEqual(store.sealedFailed[SealedEntry(chat: "7001", id: "r|" + entry.base64EncodedString())], .unverified, "whose it is is not known yet")
        store.messages = [first, second]
        store.sealedHeard(group: group)
        await waitUntil({ store.messages.allSatisfy { $0.sealedState == .opened } }, "both messages read")
        await waitUntil({ store.messages.first?.reactions?.first?.count == 1 }, "the heart is there")
    }
}
