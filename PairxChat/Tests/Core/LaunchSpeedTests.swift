import XCTest
@testable import PairxChatCore

/// What the main thread pays at launch and with each change on a large account: 300 chats, 80 messages in each opened one.
/// Numbers are printed, not judged: machines differ. `ZEYT_SPEED=1 swift test --filter LaunchSpeedTests` runs it.
@MainActor final class LaunchSpeedTests: ScriptedChatCase {
    private static let words = "Посмотрите вечером, как это выглядит на телефоне, и напишите, если что-то не так. "
    private func rows(_ count: Int) -> [Conversation] {
        (0..<count).map { i in
            var c = Conversation(id: String(1000 + i), peer_id: "9\(i)", name: "Анна Иванова \(i)", last_text: Self.words, last_at: Double(2_000_000 - i),
                                 unread: i % 7, last_sender_id: "2", last_id: String(50_000 + i), read_id: String(49_000 + i), peer_read_id: String(49_000 + i),
                                 mobile_account_id: "account-\(i)")
            c.username = "anna_\(i)"
            if i % 3 == 0 { c.kind = "group"; c.peer_id = ""; c.rights = 255; c.last_sender_name = "Пётр"; c.member_count = 20 }
            return c
        }
    }
    private func history(_ chat: String, _ count: Int = 80) -> [Message] {
        (0..<count).map { i in
            var m = Message(id: String(40_000 + i), conversation_id: chat, sender_id: i % 2 == 0 ? "1" : "2", text: Self.words, created_at: Double(i), client_message_id: "k\(chat)-\(i)")
            m.sender_name = "Анна"; m.sender_account_id = "account-1"
            return m
        }
    }
    private func snapshot(chats: Int, histories: Int) -> HistorySnapshot {
        let list = rows(chats)
        var value = HistorySnapshot(version: 1, account: account, selfID: "1", conversations: list, histories: [:])
        for c in list.prefix(histories) { value.histories[c.id] = history(c.id) }
        return value
    }
    /// The median of `times` runs, in milliseconds.
    private func time(_ name: String, _ times: Int = 15, _ work: () throws -> Void) rethrows {
        var all: [Double] = []
        for _ in 0..<times { let start = DispatchTime.now().uptimeNanoseconds; try work(); all.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6) }
        print(String(format: "SPEED %@: %.2f ms", name, all.sorted()[times / 2]))
    }
    /// The longest the main thread was held while `work` ran.
    private func held(_ name: String, _ work: () async throws -> Void) async rethrows {
        var last = DispatchTime.now().uptimeNanoseconds, worst: UInt64 = 0
        let watch = Task { @MainActor in
            while !Task.isCancelled {
                let now = DispatchTime.now().uptimeNanoseconds; worst = max(worst, now - last); last = now
                await Task.yield()
                try? await Task.sleep(nanoseconds: 200_000)
            }
        }
        await pause(0.02); worst = 0
        let start = DispatchTime.now().uptimeNanoseconds
        try await work()
        let took = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        await pause(0.05)
        watch.cancel()
        print(String(format: "SPEED %@: main held %.2f ms, took %.2f ms", name, Double(worst) / 1e6, took))
    }

    /// Signed out while the kept file is read off the main thread: nothing of the account is shown after.
    func testSigningOutWhileTheKeptChatsAreReadShowsNothing() async throws {
        let raw = try XCTUnwrap(HistoryCache.payload(snapshot(chats: 100, histories: 100), open: nil))
        let disk = MemoryHistoryStorage(); disk.rows[HistoryCache.key(account)] = raw
        let store = await make(history: disk, starts: false)
        async let started: Void = store.start()
        await pause(0.002)
        XCTAssertFalse(store.cacheReady, "the file is still being read")
        store.teardown()
        await started
        XCTAssertEqual(store.conversations.count, 0)
        XCTAssertFalse(store.cacheReady)
    }

    func testLargeAccount() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ZEYT_SPEED"] != nil, "a measurement, run by hand")
        let raw = try XCTUnwrap(HistoryCache.payload(snapshot(chats: 100, histories: 100), open: "1000"))
        print("SPEED cache file: \(raw.utf8.count / 1024) KB")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-speed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let disk = FileHistoryStorage(directory: folder)
        try disk.write(key: HistoryCache.key(account), value: raw)
        for _ in 0..<3 {
            let cache = HistoryCache(account: account, storage: disk)
            await held("reading the kept chats") { _ = await cache.load() }
        }
        server.networkGone = true
        for _ in 0..<3 {
            let store = await make(history: disk, starts: false)
            await held("the store's start") { await store.start() }
        }
        let store = await make(history: MemoryHistoryStorage())
        store.selfID = "1"
        let list = rows(300), page = history("1000")
        time("300 rows set") { store.conversations = list }
        store.chosen = list[0]
        time("80 messages set") { store.messages = page }
        var turn = 0
        for _ in 0..<3 {
            await held("one message of another chat") {
                turn += 1
                var next = list; next[5].last_text = "Новое \(turn)"; next[5].unread += turn
                store.conversations = next; store.publishUnread(); store.notify()
                await Task.yield(); await Task.yield()
            }
        }
        let cache = HistoryCache(account: account, storage: MemoryHistoryStorage()); cache.writeDelay = 1_000_000_000
        time("the change handed to the cache") { turn += 1; var next = list; next[5].last_text = "\(turn)"; cache.save(self: "1", conversations: next, open: "1000", messages: page) }
        let full = snapshot(chats: 100, histories: 100)
        time("the file made (off the main thread)", 5) { _ = HistoryCache.payload(full, open: "1000") }
        time("the list's JSON from the server", 5) { _ = try? JSONDecoder().decode([Conversation].self, from: JSONEncoder().encode(list)) }
    }
}
