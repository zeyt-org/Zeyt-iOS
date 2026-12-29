import XCTest
@testable import PairxChatCore

@MainActor final class HistoryCacheTests: XCTestCase {
    let conversation = Conversation(id: "c1", peer_id: "p1", name: "Друг", last_text: "Привет", last_at: 1)
    func message(_ id: Int) -> Message { Message(id: String(id), conversation_id: "c1", sender_id: "s1", text: "Привет", created_at: Double(id)) }

    func testHistorySurvivesRecreationAndStaysIsolatedBetweenAccounts() async {
        let disk = MemoryHistoryStorage(), first = HistoryCache(account: "a", storage: disk)
        first.save(self: "s1", conversations: [conversation], open: "c1", messages: [message(1)]); await first.flush()
        let restored = HistoryCache(account: "a", storage: disk)
        let loaded = await restored.load(); XCTAssertEqual(loaded.selfID, "s1")
        XCTAssertEqual(restored.messages("c1"), [message(1)])
        let other = await HistoryCache(account: "b", storage: disk).load(); XCTAssertEqual(other.conversations.count, 0)
    }
    /// The communities of the list come back from the cache at launch; a save before this run's list keeps the cached ones.
    func testCommunitiesSurviveRecreationUntilTheServerListsThemAgain() async {
        let disk = MemoryHistoryStorage(), first = HistoryCache(account: "a", storage: disk)
        let space = SpaceSummary(id: "sp1", title: "Ночной рейд")
        first.save(self: "s1", conversations: [conversation], spaces: [space]); await first.flush()
        let second = HistoryCache(account: "a", storage: disk)
        let loaded = await second.load(); XCTAssertEqual(loaded.spaces, [space])
        second.save(self: "s1", conversations: [conversation], open: "c1", messages: [message(1)]); await second.flush()
        let third = await HistoryCache(account: "a", storage: disk).load(); XCTAssertEqual(third.spaces, [space], "not listed yet this run: the cached list stays")
    }
    func testServerReplacementRemovesDeletedMessagesAndInaccessibleConversations() async {
        let disk = MemoryHistoryStorage(), cache = HistoryCache(account: "a", storage: disk)
        cache.save(self: "s1", conversations: [conversation], open: "c1", messages: [message(1), message(2)])
        cache.save(self: "s1", conversations: [conversation], open: "c1", messages: [message(2)])
        XCTAssertEqual(cache.messages("c1"), [message(2)])
        cache.save(self: "s1", conversations: []); await cache.flush()
        let next = HistoryCache(account: "a", storage: disk)
        _ = await next.load(); XCTAssertEqual(next.messages("c1"), [])
    }
    func testCacheBoundsHistoryAndIgnoresMessagesFromADifferentConversation() async {
        let cache = HistoryCache(account: "a", storage: MemoryHistoryStorage())
        var other = message(500); other.conversation_id = "other"
        cache.save(self: "s1", conversations: [conversation], open: "c1", messages: (0..<120).map(message) + [other])
        XCTAssertEqual(cache.messages("c1").count, 80)
        XCTAssertEqual(cache.messages("c1")[0].id, "40")
    }
    final class Broken: HistoryStorage {
        var readThrows = false
        func read(key: String) throws -> String? { if readThrows { throw ChatError.transport("disk") }; return "{broken" }
        func write(key: String, value: String) throws { throw ChatError.transport("disk") }
        func remove(key: String) throws {}
    }
    func testCorruptOrUnavailableStorageDoesNotPreventLiveChat() async {
        let broken = Broken()
        let corrupt = await HistoryCache(account: "a", storage: broken).load(); XCTAssertEqual(corrupt.conversations.count, 0)
        broken.readThrows = true
        let unavailable = await HistoryCache(account: "a", storage: broken).load(); XCTAssertEqual(unavailable.conversations.count, 0)
    }
    func testDelayedWritesCannotOverwriteNewerSnapshotsEvenAcrossInstances() async {
        let disk = MemoryHistoryStorage()
        let first = HistoryCache(account: "a", storage: disk), second = HistoryCache(account: "a", storage: disk)
        first.save(self: "s1", conversations: [conversation], open: "c1", messages: [message(1)])
        second.save(self: "s1", conversations: [conversation], open: "c1", messages: [message(2)])
        await first.flush(); await second.flush()
        let restored = HistoryCache(account: "a", storage: disk); _ = await restored.load()
        XCTAssertEqual(restored.messages("c1")[0].id, "2")
    }
    func testTrimmingWritesTheTrimmedPayloadInsteadOfThePreTrimSnapshot() async {
        let disk = MemoryHistoryStorage(), cache = HistoryCache(account: "a", storage: disk)
        func large(_ id: Int, _ conversationId: String) -> Message { var m = message(id); m.conversation_id = conversationId; m.text = String(repeating: "x", count: 30_000); return m }
        let conversations = (0..<35).map { i -> Conversation in var c = conversation; c.id = "c\(i)"; c.peer_id = "p\(i)"; return c }
        for i in 0..<35 { cache.save(self: "s1", conversations: conversations, open: "c\(i)", messages: [large(i, "c\(i)")]) }
        await cache.flush()
        let raw = disk.rows[HistoryCache.key("a")]!
        XCTAssertLessThanOrEqual(raw.utf16.count, 750_000)
        let restored = HistoryCache(account: "a", storage: disk); _ = await restored.load()
        XCTAssertEqual(restored.messages("c34").map(\.id), ["34"])
    }
    func testDraftsOfListedChatsSurviveTheAppBeingClosed() async {
        let disk = MemoryHistoryStorage(), cache = HistoryCache(account: "a", storage: disk)
        cache.save(self: "s1", conversations: [conversation], drafts: ["c1": "Недописанное", "gone": "чат удалён", "c2": "  "]); await cache.flush()
        let restored = await HistoryCache(account: "a", storage: disk).load()
        XCTAssertEqual(restored.drafts, ["c1": "Недописанное"], "only drafts of listed chats with something written")
        cache.save(self: "s1", conversations: [conversation], drafts: ["c1": ""]); await cache.flush()
        let sent = await HistoryCache(account: "a", storage: disk).load()
        XCTAssertNil(sent.drafts, "a sent draft is gone")
    }
    final class Counting: HistoryStorage {
        var writes = 0, rows: [String: String] = [:]
        func read(key: String) throws -> String? { rows[key] }
        func write(key: String, value: String) throws { writes += 1; rows[key] = value }
        func remove(key: String) throws { rows[key] = nil }
    }
    func testABurstOfChangesWritesOnceAndNoChangeWritesNothing() async {
        let disk = Counting(), cache = HistoryCache(account: "a", storage: disk)
        for i in 1...20 { cache.save(self: "s1", conversations: [conversation], open: "c1", messages: (1...i).map(message)) }
        await cache.flush()
        XCTAssertEqual(disk.writes, 1, "typing or a burst of events writes the file once")
        cache.save(self: "s1", conversations: [conversation], open: "c1", messages: (1...20).map(message)); await cache.flush()
        XCTAssertEqual(disk.writes, 1, "the same state is not written again")
        let restored = HistoryCache(account: "a", storage: disk); _ = await restored.load()
        XCTAssertEqual(restored.messages("c1").count, 20, "the last state is the one written")
    }
    /// The history is written in the background while the reading marks and the wishes of the same storage are read.
    func testMemoryStorageBearsUseFromSeveralThreads() throws {
        let disk = MemoryHistoryStorage()
        DispatchQueue.concurrentPerform(iterations: 20_000) { i in
            let key = "k\(i % 200)"
            switch i % 4 {
            case 0, 1: try? disk.write(key: key, value: String(i))
            case 2: _ = try? disk.read(key: key)
            default: try? disk.remove(key: key)
            }
        }
        try disk.write(key: "last", value: "1")
        XCTAssertEqual(try disk.read(key: "last"), "1")
    }
    func testFileStorageRoundTripsAndErases() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("history-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = FileHistoryStorage(directory: directory)
        try storage.write(key: "acc%2F1", value: "{}")
        XCTAssertEqual(try storage.read(key: "acc%2F1"), "{}")
        LocalData.erase(account: "acc/1", documents: directory, history: storage)
        XCTAssertNil(try storage.read(key: "acc%2F1"))
    }
}
