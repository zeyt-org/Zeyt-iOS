import XCTest
@testable import PairxChatCore

/// A chat server with a memory — messages, each group's log, the account's event numbers — and the troubles of a real one:
/// answers that take their time while events go on, events that never come, refusals, connections that end.
@MainActor private final class TroubledServer {
    struct Row { let id: Int; let chat: String; let sender: String; var text: String; let key: String? }
    let wire = ScriptedServer()
    let kind: String
    private(set) var rows: [Row] = []
    private var logs: [String: [[String: Any]]] = [:]
    private var seq = 0, nextID = 100
    var random: SeededRandom
    /// Answers take up to so long (seconds).
    var lag = 0.0
    /// What to do with a request: nil answers it; 503 refuses; -1 never answers, though it was done.
    var trouble: (String, [String: Any]) -> Int? = { _, _ in nil }
    private let page = 10
    /// The log is told by so many entries at a time, and not at all once this many are behind.
    var logPage = Int.max, logReach = Int.max

    init(kind: String, seed: UInt64) {
        self.kind = kind; random = SeededRandom(seed)
        wire.answer = { [weak self] op, params in self?.answer(op, params) }
    }
    private func json<T: Encodable>(_ value: T) -> Any { try! JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
    private func message(_ row: Row) -> Any { json(Message(id: String(row.id), conversation_id: row.chat, sender_id: row.sender, text: row.text, created_at: Double(row.id), client_message_id: row.key)) }
    func ids(_ chat: String) -> [Int] { rows.filter { $0.chat == chat }.map(\.id) }

    private func answer(_ op: String, _ params: [String: Any]) -> Any? {
        let trouble = trouble(op, params)
        if trouble == 503 { return ScriptedServer.Refusal(code: 503) }
        // As it is now; told later.
        let value = value(op, params)
        if trouble == -1 { return nil }
        guard lag > 0 else { return value }
        let held = ScriptedServer.Held(), pause = UInt64(Double.random(in: 0...lag, using: &random) * 1_000_000_000)
        Task { try? await Task.sleep(nanoseconds: pause); held.go?(value) }
        return held
    }
    private func value(_ op: String, _ params: [String: Any]) -> Any {
        let chat = params["conversation_id"] as? String ?? ""
        switch op {
        case "list":
            return ["conversations": ["1", "2"].map { id -> Any in
                var c = Conversation(id: id, peer_id: "9" + id, name: id, last_at: Double(rows.last { $0.chat == id }?.id ?? 0))
                c.last_id = rows.last { $0.chat == id }.map { String($0.id) }
                if kind == "group" { c.kind = "group"; c.rights = 255; c.pts = String(logs[id]?.count ?? 0) }
                return json(c)
            }]
        case "messages":
            let all = rows.filter { $0.chat == chat }
            if let id = params["message_id"] as? String { return ["messages": all.filter { String($0.id) == id }.map(message)] }
            let before = (params["cursor"] as? String).flatMap { Int($0) } ?? .max
            let older = all.filter { $0.id < before }, shown = Array(older.suffix(page))
            return ["messages": shown.map(message), "next_cursor": older.count > page ? String(shown[0].id) : ""]
        case "difference":
            let from = Int(params["pts"] as! String)!, log = logs[chat] ?? []
            if log.count - from > logReach { return ["pts": String(log.count), "events": [Any](), "more": false, "too_long": true] }
            let some = Array(log.dropFirst(from).prefix(logPage))
            return ["pts": String(from + some.count), "events": some, "more": from + some.count < log.count, "too_long": false]
        case "send":
            let key = params["client_message_id"] as! String
            if let known = rows.first(where: { $0.key == key }) { return ["message": message(known)] }
            return ["message": message(say(chat, params["text"] as! String, from: "1", key: key))]
        default: return [String: Any]()
        }
    }
    private weak var told: ScriptedServer.Socket?
    /// An event goes out at once, or is lost on the way. The first of a connection is not: `ready` does not name the account's
    /// last number, so nothing would ever tell the phone that one was lost before it.
    private func tell(_ frame: [String: Any], lost: Bool) {
        seq += 1
        guard let socket = wire.sockets.last, !socket.closed, socket.ready, !lost || told !== socket else { return }
        told = socket
        var frame = frame
        frame["type"] = "changed"; frame["seq"] = String(seq)
        socket.push(frame)
    }
    private func logged(_ chat: String, _ event: [String: Any], _ frame: inout [String: Any]) {
        guard kind == "group" else { return }
        logs[chat, default: []].append(event)
        frame["pts"] = String(logs[chat]!.count)
    }
    @discardableResult func say(_ chat: String, _ text: String, from sender: String = "2", key: String? = nil, lost: Bool = false) -> Row {
        nextID += 1
        let row = Row(id: nextID, chat: chat, sender: sender, text: text, key: key)
        rows.append(row)
        var frame: [String: Any] = ["event": "message", "conversation_id": chat, "message": message(row)]
        logged(chat, ["kind": "message", "message": message(row)], &frame)
        tell(frame, lost: lost)
        return row
    }
    func delete(_ id: Int) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        let chat = rows.remove(at: index).chat
        var frame: [String: Any] = ["event": "deleted", "conversation_id": chat, "message_id": String(id)]
        logged(chat, ["kind": "delete", "message_ids": [String(id)]], &frame)
        tell(frame, lost: false)
    }
    func edit(_ id: Int, _ text: String) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].text = text
        var frame: [String: Any] = ["event": "edited", "conversation_id": rows[index].chat, "message_id": String(id)]
        logged(rows[index].chat, ["kind": "edit", "message": message(rows[index])], &frame)
        tell(frame, lost: false)
    }
}

struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}

/// The disk takes its time, as a phone's does.
private final class SlowStorage: OutboxStorage {
    private let inner = MemoryOutboxStorage()
    private let pause: UInt32
    init(_ milliseconds: UInt32) { pause = milliseconds * 1_000 }
    func list() throws -> [PendingMessage] { try inner.list() }
    func keys() throws -> [String] { try inner.keys() }
    func item(key: String) throws -> PendingMessage? { usleep(pause); return try inner.item(key: key) }
    func write(_ item: PendingMessage) throws { usleep(pause); try inner.write(item) }
    func remove(key: String) throws { try inner.remove(key: key) }
}

/// What no single case shows: many troubles in a row, the same for a seed. After them the chat is what the server has.
@MainActor final class RandomChatTests: XCTestCase {
    override func tearDown() async throws { try? FileManager.default.removeItem(at: StickerLibraryStore.file(account: "random")) }
    /// More of them outside the suite: `RANDOM_CHAT_SEEDS=300 swift test --filter RandomChatTests`.
    private func seeds(_ usual: UInt64) -> UInt64 { ProcessInfo.processInfo.environment["RANDOM_CHAT_SEEDS"].flatMap(UInt64.init) ?? usual }
    private func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private func make(_ server: TroubledServer, _ storage: OutboxStorage = MemoryOutboxStorage()) async -> ChatStore {
        let store = ChatStore(account: "random", demo: nil, dependencies: .init(session: ScriptedSession(), transports: server.wire, outbox: Outbox(storage: storage),
                                                                              history: HistoryCache(account: "random", storage: MemoryHistoryStorage()), media: nil), requestTimeout: 0.15)
        let client = store.client as! ChatClient
        client.delay = { (_: Int) in 0.005 }
        store.syncRetryUnit = 0.01; store.resendPauses = [0.02, 0.05, 0.1]
        store.setActive(true)
        await store.start()
        store.sync?.logPause = 10_000_000
        await until { store.connected && !store.conversations.isEmpty && !store.loading }
        return store
    }
    private func until(_ timeout: Double = 4, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !condition(), Date() < end { await pause(0.003) }
    }
    private func feed(_ store: ChatStore) -> [Int] { store.messages.compactMap { Int($0.id) } }

    func testTheHistoryHasNoHolesAfterManyAbsences() async {
        for kind in ["group", "dm"] {
            for seed in 1...seeds(16) {
                let server = TroubledServer(kind: kind, seed: seed)
                for index in 0..<14 { server.say("1", "\(index)") }
                server.say("2", "другой")
                server.lag = seed % 2 == 0 ? 0.02 : 0
                var dice = SeededRandom(seed &+ 7_000), failures = 0
                server.trouble = { op, _ in
                    guard failures > 0, op != "read" else { return nil }
                    failures -= 1; return 503
                }
                let store = await make(server)
                store.open(store.conversations.first { $0.id == "1" }!)
                await until { !store.loading && !store.messages.isEmpty }
                store.nearBottom(true)
                for _ in 0..<60 {
                    switch Int.random(in: 0..<11, using: &dice) {
                    case 0: store.setActive(false); store.enterBackground(linger: 0.01) {}
                    case 1: store.leaveBackground(); store.setActive(true)
                    case 2: server.wire.sockets.last?.close()
                    case 3: server.say("1", "пропало", lost: true)
                    case 4: for _ in 0..<Int.random(in: 1...14, using: &dice) { server.say("1", "пропало", lost: true) }
                    case 5, 6: server.say("1", "новое")
                    case 7: server.say("2", "в другом")
                    case 8: store.more()
                    // A personal chat has no log on the phone: of a deletion while it was away only the newest page tells.
                    case 9 where kind == "group": if let id = server.ids("1").randomElement(using: &dice) { server.delete(id) }
                    default: failures = 1
                    }
                    await pause([0, 0.001, 0.01, 0.04][Int.random(in: 0..<4, using: &dice)])
                }
                failures = 0
                store.leaveBackground(); store.setActive(true)
                await until { store.connected }
                await pause(0.1)
                // An event after the silence tells that some never came.
                server.say("2", "ещё"); server.say("1", "последнее")
                let right = { () -> Bool in
                    let have = self.feed(store), all = server.ids("1")
                    return !have.isEmpty && have == all.filter { $0 >= have[0] }
                }
                await until(4, right)
                let have = feed(store), want = server.ids("1").filter { $0 >= (have.first ?? 0) }
                XCTAssertTrue(have == want, "\(kind), seed \(seed): missing \(want.filter { !have.contains($0) }), left over \(have.filter { !want.contains($0) }) of \(want.count)")
                let last = server.ids("1").last
                await until { server.wire.log.last { $0.op == "read" }?.params["message_id"] as? String == last.map(String.init) }
                XCTAssertEqual(server.wire.log.last { $0.op == "read" }?.params["message_id"] as? String, last.map(String.init), "read, \(kind), seed \(seed)")
                store.teardown()
            }
        }
    }

    /// The same with edits, a log told in parts or not at all, and older pages read meanwhile. Then a connection on which nothing
    /// is lost: the chat is the server's by what came there alone, with no event after it to bring the rest.
    func testEditsAndDeletionsNeedNoLaterEvent() async {
        for seed in 1...seeds(16) {
            let server = TroubledServer(kind: "group", seed: seed &+ 555_000)
            for index in 0..<25 { server.say("1", "\(index)") }
            server.say("2", "другой")
            server.lag = 0.02; server.logPage = 4; server.logReach = 40
            var dice = SeededRandom(seed &+ 31_337), failures = 0
            server.trouble = { op, _ in guard failures > 0, op != "read" else { return nil }; failures -= 1; return failures % 2 == 0 ? 503 : -1 }
            let store = await make(server)
            store.sync?.listPause = 10_000_000
            store.open(store.conversations.first { $0.id == "1" }!)
            await until { !store.loading && !store.messages.isEmpty }
            store.nearBottom(true)
            var number = 0
            func step(healthy: Bool) async {
                number += 1
                switch Int.random(in: healthy ? 4..<10 : 0..<10, using: &dice) {
                case 0: store.setActive(false); store.enterBackground(linger: 0.01) {}
                case 1: store.leaveBackground(); store.setActive(true)
                case 2: server.wire.sockets.last?.close()
                case 3: failures = Int.random(in: 1...3, using: &dice)
                case 4: if healthy { server.say("2", "в другом") } else { for _ in 0..<Int.random(in: 1...50, using: &dice) { server.say("1", "пропало", lost: true) } }
                case 5, 6: if let id = server.ids("1").suffix(20).randomElement(using: &dice) { server.edit(id, "правка \(number)") }
                case 7: if let id = server.ids("1").suffix(20).randomElement(using: &dice) { server.delete(id) }
                case 8: store.more()
                default: server.say("1", "новое \(number)")
                }
                await pause([0, 0.002, 0.01, 0.03][Int.random(in: 0..<4, using: &dice)])
            }
            for _ in 0..<40 { await step(healthy: false) }
            failures = 0
            store.leaveBackground(); store.setActive(true)
            await pause(0.02); server.wire.sockets.last?.close(); await pause(0.02)
            await until { store.connected && store.historyFresh && !store.loading }
            await pause(0.1)
            for _ in 0..<15 { await step(healthy: true) }
            let have = { store.messages.map { "\($0.id) \($0.text)" } }
            let want = { () -> [String] in
                let first = self.feed(store).first ?? 0
                return server.rows.filter { $0.chat == "1" && $0.id >= first }.map { "\($0.id) \($0.text)" }
            }
            await until(3) { !have().isEmpty && have() == want() }
            let shown = Set(have()), real = Set(want())
            XCTAssertFalse(shown.isEmpty)
            XCTAssertEqual(have(), want(), "seed \(seed): not shown \(real.subtracting(shown).sorted()), stale \(shown.subtracting(real).sorted())")
            store.teardown()
        }
    }

    /// Every text goes once and in the order it was written in its chat, over refusals, lost answers, a slow disk and absences.
    func testEveryMessageGoesOnceAndInOrder() async {
        for seed in 1...seeds(24) {
            let server = TroubledServer(kind: "dm", seed: seed)
            server.say("1", "a"); server.say("2", "b")
            server.lag = 0.01
            var dice = SeededRandom(seed &+ 90_000), trouble: Int?, failed = Set<String>()
            // A message fails once: one that fails again and again lets the others by, as it should.
            server.trouble = { op, params in
                guard op == "send", let now = trouble, failed.insert(params["client_message_id"] as! String).inserted else { return nil }
                trouble = nil; return now
            }
            let store = await make(server, SlowStorage(seed % 3 == 0 ? 8 : 1))
            store.open(store.conversations.first { $0.id == "1" }!)
            await until { !store.loading }
            var written: [String: [String]] = ["1": [], "2": []], refused = Set<String>(), number = 0
            for _ in 0..<40 {
                switch Int.random(in: 0..<8, using: &dice) {
                case 0...3:
                    let chat = Int.random(in: 0..<4, using: &dice) == 0 ? "2" : "1"
                    if store.selected?.id != chat { store.open(store.conversations.first { $0.id == chat }!) }
                    let text = "\(number)"; number += 1
                    // The queue may be full on the disk a moment longer than here: the words are then back in the field.
                    if store.send(text, persisted: { if !$0 { refused.insert(text) } }) { written[chat]!.append(text) }
                case 4: server.wire.sockets.last?.close()
                case 5: trouble = 503
                case 6: trouble = -1
                default: store.enterBackground(linger: 0.01) {}; await pause(0.015); store.leaveBackground()
                }
                await pause([0, 0.002, 0.01, 0.06][Int.random(in: 0..<4, using: &dice)])
            }
            trouble = nil
            await until { store.connected }
            let allGone = { store.pending.isEmpty && store.stagingDrafts.isEmpty }
            await until(1, allGone)
            if !allGone() { server.wire.sockets.last?.close(); await pause(0.05); await until(4, allGone) }
            for chat in ["1", "2"] {
                let got = server.rows.filter { $0.chat == chat && $0.sender == "1" }.map(\.text)
                XCTAssertEqual(got, written[chat]!.filter { !refused.contains($0) }, "chat \(chat), seed \(seed)")
            }
            XCTAssertEqual(store.pending, [], "seed \(seed)")
            store.teardown()
        }
    }
}
