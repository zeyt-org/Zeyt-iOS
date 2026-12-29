import XCTest
@testable import PairxChatCore

/// The same numbers for the same seed (SplitMix64).
private struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func below(_ limit: Int) -> Int { Int.random(in: 0..<limit, using: &self) }
}

/// Two chats with their logs behind a `ScriptedServer`. It reads as the gateway does (ops.ex, `@parallel`): lists, pages and logs side
/// by side, each at a moment of its own, in no order. Events keep their order, but one may come after an answer that already
/// counts it.
@MainActor private final class SideBySide {
    struct Row { let id: Int; let chat: String; var text: String }
    static let page = 5
    private let server: ScriptedServer, group: Bool, most: Int
    private var dice: Dice
    private(set) var rows: [Row] = []
    private var pts: [String: Int] = [:]
    private var log: [String: [(place: Int, event: [String: Any])]] = [:]
    private var seq = 0
    /// Answers and events on their way.
    private(set) var going = 0
    private var last: Task<Void, Never>?
    /// The connection that has had an event: only on it does the device know which number comes next.
    private weak var counted: ScriptedServer.Socket?
    private var deaf = false

    init(_ server: ScriptedServer, group: Bool, most: Int, seed: UInt64) {
        self.server = server; self.group = group; self.most = most; dice = Dice(state: seed)
    }
    private var live: ScriptedServer.Socket? { server.sockets.last.flatMap { $0.ready && !$0.closed ? $0 : nil } }
    var numbered: Bool { live != nil && live === counted }
    func of(_ chat: String) -> [Row] { rows.filter { $0.chat == chat } }

    // MARK: What happens

    func say(_ id: Int, _ chat: String) {
        let row = Row(id: id, chat: chat, text: "m\(id)")
        rows.append(row)
        let place = logged(chat, ["kind": "message", "message": json(row)])
        event(["event": "message", "conversation_id": chat, "message": json(row)], place)
    }
    func edit(_ id: Int, _ text: String) {
        guard let at = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[at].text = text
        let row = rows[at], place = logged(row.chat, ["kind": "edit", "message": json(row)])
        event(["event": "edited", "conversation_id": row.chat, "message_id": String(id)], place)
    }
    func delete(_ id: Int, _ chat: String) {
        rows.removeAll { $0.id == id }
        let place = logged(chat, ["kind": "delete", "message_ids": [String(id)]])
        event(["event": "deleted", "conversation_id": chat, "message_id": String(id)], place)
    }
    /// What happens here is numbered but never reaches the device.
    func lose(_ happens: () -> Void) { deaf = true; happens(); deaf = false }

    private func logged(_ chat: String, _ event: [String: Any]) -> Int {
        let place = pts[chat, default: 0] + 1
        pts[chat] = place
        log[chat, default: []].append((place, event))
        return place
    }
    private func event(_ given: [String: Any], _ place: Int? = nil) {
        seq += 1
        guard !deaf, let socket = live else { return }
        counted = socket
        var frame = given
        frame["type"] = "changed"; frame["seq"] = String(seq)
        if group, let place { frame["pts"] = String(place) }
        let told = frame, before = last, wait = dice.below(most)
        going += 1
        last = Task {
            await before?.value
            await Self.pass(wait)
            if !socket.closed { socket.push(told) }
            self.going -= 1
        }
    }
    static func pass(_ milliseconds: Int) async { try? await Task.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000) }

    // MARK: What it answers

    func answer(_ op: String, _ params: [String: Any]) -> Any? {
        let side = ["list", "messages", "difference"].contains(op)
        let late = side ? 1 + dice.below(most) : 0, way = 1 + dice.below(most)
        let held = ScriptedServer.Held()
        // What is not read side by side is done as it comes.
        let now: Any? = side ? nil : read(op, params)
        going += 1
        Task {
            await Self.pass(late)
            let value = now ?? self.read(op, params)
            await Self.pass(way)
            held.go?(value)
            self.going -= 1
            // A read mark that moved is told to all devices of its person, this one included.
            if op == "read", let chat = params["conversation_id"] as? String, let mark = params["message_id"] as? String {
                self.event(["event": "read", "conversation_id": chat, "reader_id": "1", "read_id": mark])
            }
        }
        return held
    }
    private func read(_ op: String, _ params: [String: Any]) -> Any {
        let chat = params["conversation_id"] as? String ?? ""
        switch op {
        case "list": return ["conversations": ["1", "2"].map { row($0) }]
        case "messages":
            let all = of(chat)
            if let id = params["message_id"] as? String { return ["messages": all.filter { String($0.id) == id }.map { json($0) }, "next_cursor": ""] as [String: Any] }
            let before = (params["cursor"] as? String).flatMap { Int($0) } ?? Int.max
            let older = all.filter { $0.id < before }, page = Array(older.suffix(Self.page))
            return ["messages": page.map { json($0) }, "next_cursor": older.count > page.count ? String(page[0].id) : ""] as [String: Any]
        case "difference":
            let from = (params["pts"] as? String).flatMap { Int($0) } ?? 0
            let events = (log[chat] ?? []).filter { $0.place > from }.map { $0.event }
            return ["pts": String(pts[chat] ?? 0), "events": events, "more": false, "too_long": false] as [String: Any]
        default: return [String: Any]()
        }
    }
    private func encoded<T: Encodable>(_ value: T) -> Any { try! JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) }
    private func json(_ row: Row) -> Any {
        encoded(Message(id: String(row.id), conversation_id: row.chat, sender_id: "2", text: row.text, created_at: Double(row.id)))
    }
    private func row(_ id: String) -> Any {
        var chat = Conversation(id: id, peer_id: group ? "" : "9" + id, name: "chat" + id, last_at: 5, unread: 0)
        if group { chat.kind = "group"; chat.rights = 255; chat.pts = String(pts[id] ?? 0) }
        if let last = of(id).last { chat.last_id = String(last.id); chat.last_at = Double(last.id) }
        return encoded(chat)
    }
}

/// The open chat's page does not wait for the list, and nothing that happens between the two answers is lost, whatever the order they come in. Port of `whateverTheOrderOfAnswersNothingIsSkipped` in
/// ChatPageAheadTest.kt; the single cases are in ChatFreshTests.
@MainActor final class ChatPageAheadTests: ScriptedChatCase {
    /// Random moments of a chat being opened, or on screen while the connection goes: messages, edits, deletions and lost events at
    /// every moment of the pass. After each the chat is exactly as the server has it; looked at only in the end, the next opening
    /// would have healed what this one skipped. A seed gives the same steps and pauses; the clock is the real one here.
    func testWhateverTheOrderOfAnswersNothingIsSkipped() async {
        for seed in UInt64(1)...6 {
            for group in [true, false] {
                guard await story(seed, group: group) else { return }
            }
        }
    }
    /// False: the chat was not as the server has it.
    private func story(_ seed: UInt64, group: Bool) async -> Bool {
        let most = seed % 2 == 0 ? 8 : 30
        var dice = Dice(state: seed * 7), id = 20
        let world = SideBySide(server, group: group, most: most, seed: seed * 31)
        for first in 1...14 { world.say(first, "1") }
        world.say(15, "2")
        server.answer = { op, params in world.answer(op, params) }
        let store = await connected()
        for round in 0..<10 {
            if dice.below(4) == 0 { server.sockets.last?.close() } else { store.open(id: "2"); await SideBySide.pass(dice.below(2 * most)) }
            store.open(id: "1")
            for _ in 0..<(1 + dice.below(4)) {
                await SideBySide.pass(dice.below(most))
                let newest = Array(world.of("1").suffix(5))
                switch dice.below(6) {
                case 0, 1, 2: world.edit(newest[dice.below(newest.count)].id, "e\(id)"); id += 1
                case 3: world.say(id, "1"); id += 1
                case 4: if world.of("1").count > 6 { world.delete(newest[dice.below(newest.count)].id, "1") }
                default:
                    if world.numbered {
                        let lost = id
                        world.lose { world.say(lost, "1") }
                        world.say(id + 1, "2"); id += 2
                    }
                }
            }
            let what = "seed \(seed), a group: \(group), round \(round)"
            let shown = { store.messages.map { "\($0.id) \($0.text)" } }
            let have = { () -> [String] in
                guard let first = store.messages.first.flatMap({ Int($0.id) }) else { return ["nothing is shown"] }
                return world.of("1").filter { $0.id >= first }.map { "\($0.id) \($0.text)" }
            }
            // Until all has come and been taken; what is still wrong then would stay so.
            let end = Date().addingTimeInterval(6)
            while !(store.connected && !store.loading && store.historyFresh && world.going == 0 && shown() == have()), Date() < end { await SideBySide.pass(3) }
            await SideBySide.pass(20)
            while world.going > 0, Date() < end { await SideBySide.pass(3) }
            XCTAssertFalse(store.loading, what)
            XCTAssertEqual(shown(), have(), what)
            guard shown() == have() else { return false }
        }
        store.teardown()
        return true
    }
}
