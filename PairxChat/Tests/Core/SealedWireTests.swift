import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// Between the engine of protected chats and the chat connection: what the server's answers mean for a group's change,
/// and when the store tells the engine of the connection.
@MainActor final class SealedWireTests: XCTestCase {
    private func waitUntil(_ what: String, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    private func connected(_ transports: FakeTransports) async -> ChatClient {
        let client = ChatClient(ticket: { ChatTicket(ticket: "t", url: URL(string: "wss://example.invalid/ws/chat")!) },
                                transports: transports, requestTimeout: 5, handshakeTimeout: 5)
        client.start()
        await waitUntil("identify") { transports.made.first?.sent.count == 1 }
        transports.made[0].receive(#"{"type":"ready","user_id":"1"}"#)
        await waitUntil("ready") { client.isConnected }
        return client
    }

    /// Only a refusal the delivery service makes before it stores anything ends a change. After anything else the
    /// server may have taken it: the change stays, and is sent again as it was.
    func testOnlyTheServicesOwnRefusalsEndAChange() async throws {
        let transports = FakeTransports()
        let client = await connected(transports)
        defer { client.stop() }
        let link = ChatSealedLink(client: client), socket = transports.made[0]
        let requests: [(String, () async throws -> Void)] = [
            ("mls_create", { try await link.create(group: Data([1]), purpose: "self", groupInfo: Data([2]), ring: Data([3]), copies: [], replaces: nil) }),
            ("mls_commit", { _ = try await link.commit(group: Data([1]), commit: Data([2]), groupInfo: Data([3]), welcome: nil, ring: nil, copies: []) }),
            ("mls_ring_put", { try await link.put(ring: Data([1]), group: Data([1]), epoch: 4) })
        ]
        func answer(_ op: String, _ work: @escaping () async throws -> Void, code: Int, reason: String?) async -> Error? {
            let before = socket.sent.count
            let task = Task { () -> Error? in do { try await work(); return nil } catch { return error } }
            await waitUntil("the request") { socket.sent.count > before }
            XCTAssertEqual(socket.sent.last?["op"] as? String, op)
            let id = socket.sent.last?["id"] as? Int ?? 0
            socket.receive(#"{"id":\#(id),"ok":false,"code":\#(code),"message":"no"\#(reason.map { #","reason":"\#($0)""# } ?? "")}"#)
            return await task.value
        }
        for (op, work) in requests {
            for (code, reason, means) in [(409, "stale_epoch", SealedFailure.stale), (409, "stale_ring", .staleRing), (409, "copies_missing", .copiesMissing),
                                          (403, "refused", .refused("refused")), (400, "bad_request", .refused("bad_request")),
                                          (409, "exists", .refused("exists")), (404, "not_found", .refused("not_found"))] {
                let error = await answer(op, work, code: code, reason: reason)
                XCTAssertEqual(error as? SealedFailure, means, "\(op) \(reason)")
            }
            for (code, reason) in [(500, "failed"), (503, "mls_unavailable"), (504, nil), (502, nil), (429, "rate_limited"), (429, nil), (401, "unauthorized"), (409, nil), (400, nil)] {
                let error = await answer(op, work, code: code, reason: reason)
                XCTAssertEqual((error as? ChatError)?.code, code, "\(op) \(reason ?? "-")")
            }
        }
    }

    func testCopiesGoAndComeAsTheServerHasThem() async throws {
        let transports = FakeTransports()
        let client = await connected(transports)
        defer { client.stop() }
        let link = ChatSealedLink(client: client), socket = transports.made[0]
        func reply(_ json: String) async {
            let before = socket.sent.count
            await waitUntil("the request") { socket.sent.count > before }
            socket.receive(#"{"id":\#(socket.sent.last?["id"] as? Int ?? 0),"ok":true,"data":\#(json)}"#)
        }
        async let seq = link.commit(group: Data([1]), commit: Data([2]), groupInfo: Data([3]), welcome: nil, ring: Data([4]),
                                    copies: [KeyCopyValue(accountId: "acc_bob", ringVersion: 7, sealed: Data([5]))])
        await reply(#"{"seq":"41"}"#)
        let number = try await seq
        XCTAssertEqual(number, 41)
        let copy = (socket.sent.last?["copies"] as? [[String: Any]])?.first
        XCTAssertEqual(copy?["account_id"] as? String, "acc_bob")
        XCTAssertEqual(copy?["ring_version"] as? Int, 7)
        XCTAssertEqual(copy?["sealed"] as? String, "BQ==")

        async let first = link.copies(group: Data([1]), after: "0")
        await reply(#"{"copies":[{"id":"8","sealed":"AQ=="},{"id":"12","sealed":"Ag=="}],"more":true,"newest_version":3}"#)
        let page = try await first
        XCTAssertEqual(page.copies, [Data([1]), Data([2])])
        XCTAssertEqual(page.next, "12")
        XCTAssertEqual(page.newest, 3)
        async let last = link.copies(group: Data([1]), after: "12")
        await reply(#"{"copies":[]}"#)
        let end = try await last
        XCTAssertNil(end.next)
        XCTAssertEqual(socket.sent.last?["after"] as? String, "12")
    }

    func testManyGroupsAreAskedAboutAndKeptInOneRequest() async throws {
        let transports = FakeTransports()
        let client = await connected(transports)
        defer { client.stop() }
        let link = ChatSealedLink(client: client), socket = transports.made[0]
        func reply(_ json: String) async {
            let before = socket.sent.count
            await waitUntil("the request") { socket.sent.count > before }
            socket.receive(#"{"id":\#(socket.sent.last?["id"] as? Int ?? 0),"ok":true,"data":\#(json)}"#)
        }
        async let asked = link.sync([SealedGroupPlace(group: Data([1]), after: 7, epoch: 3, ring: true), SealedGroupPlace(group: Data([2]), after: 0, epoch: 0, ring: false)])
        await reply(#"{"groups":[{"group_id":"AQ==","entries":[{"entry":{"seq":"8","epoch":"4","kind":"commit","sender":"acc_bob","message":"CQ==","created_at":"1"},"ring":"Cg=="},{"entry":{"seq":"9","epoch":"4","kind":"proposal","message":"Cw=="}}],"seq":"9","ring_read":true,"ring":"DA=="},{"group_id":"Aw==","seq":"5"}],"later":["Ag=="]}"#)
        let news = try await asked
        let places = socket.sent.last?["groups"] as? [[String: Any]]
        XCTAssertEqual(places?.map { $0["group_id"] as? String }, ["AQ==", "Ag=="])
        XCTAssertEqual(places?.map { $0["after"] as? String }, ["7", "0"])
        XCTAssertEqual(places?.map { $0["epoch"] as? String }, ["3", "0"])
        XCTAssertEqual(places?.map { $0["ring"] as? Bool }, [true, false])
        let first = try XCTUnwrap(news.groups[Data([1])])
        XCTAssertEqual(first.entries.map(\.entry.seq), [8, 9]); XCTAssertEqual(first.entries.map(\.entry.epoch), [4, 4])
        XCTAssertEqual(first.entries.map(\.entry.kind), ["commit", "proposal"]); XCTAssertEqual(first.entries.map(\.entry.message), [Data([9]), Data([11])])
        XCTAssertEqual(first.entries.map(\.ring), [Data([10]), nil])
        XCTAssertEqual(first.seq, 9); XCTAssertTrue(first.ringRead); XCTAssertEqual(first.ring, Data([12]))
        let quiet = try XCTUnwrap(news.groups[Data([3])])
        XCTAssertTrue(quiet.entries.isEmpty); XCTAssertEqual(quiet.seq, 5); XCTAssertFalse(quiet.ringRead); XCTAssertNil(quiet.ring)
        XCTAssertEqual(news.later, [Data([2])])

        async let addresses = link.addresses(of: ["acc_alice", "acc_bob"])
        await reply(#"{"addresses":[{"account_id":"acc_bob","address":"AQ=="},{"account_id":"acc_alice","address":"Ag=="},{"account_id":"acc_bob","address":"Aw=="}]}"#)
        let found = try await addresses
        XCTAssertEqual(found, ["acc_bob": [Data([1]), Data([3])], "acc_alice": [Data([2])]])

        async let put = link.put(copies: [SealedGroupCopies(group: Data([1]), copies: [KeyCopyValue(accountId: "acc_bob", ringVersion: 7, sealed: Data([5]))]),
                                          SealedGroupCopies(group: Data([2]), copies: [])])
        await reply(#"{"stored":["AQ=="]}"#)
        let stored = try await put
        XCTAssertEqual(stored, [Data([1])])
        let groups = socket.sent.last?["groups"] as? [[String: Any]]
        XCTAssertEqual(groups?.map { $0["group_id"] as? String }, ["AQ==", "Ag=="])
        XCTAssertEqual((groups?.first?["copies"] as? [[String: Any]])?.first?["ring_version"] as? Int, 7)
    }

    /// A chat opened from the search comes without its protection from servers of before: the list's line has it, and
    /// no second group is made for the chat.
    func testAChatTheListHasProtectedIsNotProtectedAgain() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-wire-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stand = SealedStand()
        var keys: [String: AccountKey] = [:]
        let store = ChatStore(account: "alice", demo: nil, dependencies: .init(
            session: DemoSessionProvider(scenario: .data), transports: FakeTransports(), outbox: Outbox(storage: MemoryOutboxStorage()),
            history: HistoryCache(account: "alice", storage: MemoryHistoryStorage()), media: nil))
        defer { store.teardown() }
        let alice = try stand.engine("alice", 1, in: dir, keys: &keys)
        _ = try stand.engine("bob", 2, in: dir, keys: &keys)
        _ = try stand.engine("vera", 3, in: dir, keys: &keys)
        store.useSealed(alice)
        store.features = ["mls", "e2ee_dm"]
        var opened = Conversation(id: "7001", peer_id: "2", name: "Боб")
        opened.mobile_account_id = "bob"
        var listed = opened
        listed.e2ee_since = "0"
        listed.generations = [ChatGeneration(group_id: Data([1]).base64EncodedString(), from_message_id: "0")]
        store.conversations = [listed]
        store.open(opened)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(stand.lock.withLock { stand.requests.isEmpty })
        // Nor when its line is gone: this device remembers.
        store.conversations = []
        store.open(opened)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(stand.lock.withLock { stand.requests.isEmpty })
        // One never seen protected, which the list does not have yet, is protected as before.
        stand.lock.withLock { stand.keys["bob"] = nil }
        var vera = Conversation(id: "7003", peer_id: "3", name: "Вера")
        vera.mobile_account_id = "vera"
        store.open(vera)
        await waitUntil("its group") { stand.lock.withLock { stand.chats["7003"] != nil } }
    }

    /// On `ready` the store tells the engine whether this server keeps copies — as it says now, not on the connection
    /// before.
    func testTheEngineLearnsWhatTheServerOffersOnThisConnection() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-wire-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stand = SealedStand()
        stand.keepsCopies = true
        var keys: [String: AccountKey] = [:]
        let transports = FakeTransports()
        let store = ChatStore(account: "alice", demo: nil, dependencies: .init(
            session: DemoSessionProvider(scenario: .data), transports: transports, outbox: Outbox(storage: MemoryOutboxStorage()),
            history: HistoryCache(account: "alice", storage: MemoryHistoryStorage()), media: nil))
        defer { store.teardown() }
        store.useSealed(try stand.engine("alice", 1, in: dir, keys: &keys))
        await store.start()
        store.setActive(true)
        await waitUntil("identify") { transports.made.first?.sent.count == 1 }
        transports.made[0].receive(#"{"type":"ready","user_id":"1","features":["mls","mls_copies"]}"#)
        await waitUntil("this account's address") { stand.lock.withLock { stand.addresses["alice"]?.count == 1 } }
        XCTAssertFalse(stand.lock.withLock { stand.asked["alice-1"]?.contains("sync") == true })
    }

    /// Copies on X-Wing (≈1.5 KB each): a request with them goes in parts once it would not fit a frame of
    /// the gateway, and the copies kept apart go 12 at a time, which fits one.
    func testXWingCopiesAreMeasuredByTheirSize() {
        let copy = KeyCopyValue(accountId: "acc_bob", ringVersion: 7, sealed: Data(count: 1_500))
        XCTAssertFalse(ChatSealedLink.tooBig(1_000, Array(repeating: copy, count: 5)))
        XCTAssertTrue(ChatSealedLink.tooBig(1_000, Array(repeating: copy, count: 12)), "the old 600 bytes a copy would have sent this whole")
        XCTAssertEqual(SealedChats.copiesAtOnce, 12)
        XCTAssertEqual(SealedChats.fitting(Array(repeating: copy, count: 12)), 10, "20 KB of base64 a request")
        XCTAssertEqual(SealedChats.fitting([KeyCopyValue(accountId: "a", ringVersion: 1, sealed: Data(count: 30_000))]), 1)
        XCTAssertEqual(SealedChats.fitting([]), 0)
        XCTAssertEqual(SealedChats.addressesAtOnce, 25)
        let put = SealedChats.copiesAtOnce * ((copy.sealed.count + 2) / 3 * 4 + 150)
        XCTAssertLessThan(put, 32 * 1024)
    }
}
