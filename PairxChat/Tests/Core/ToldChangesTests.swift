import XCTest
@testable import PairxChatCore

/// The screens are told of what changed, not of every step a pass of the sync takes (ChatStore+Shown.swift).
@MainActor final class ToldChangesTests: ScriptedChatCase {
    private var rows: [Message] = []
    private var row = Conversation(id: "610", peer_id: "", name: "")
    private var pts = 5
    private var log: [[String: Any]] = []
    private var told = 0

    override func setUp() async throws {
        rows = (1...5).map { message($0, "610") }
        row = chat("610", group: true, last: "5"); row.unread_mentions = 0; pts = 5; log = []; told = 0
        server.answer = { [unowned self] op, params in
            let id = params["message_id"] as? String ?? ""
            switch op {
            case "list":
                self.row.pts = String(self.pts)
                return self.list(self.row)
            case "messages": return ["messages": self.rows.filter { id.isEmpty || $0.id == id }.map { self.json($0) }, "next_cursor": ""]
            case "difference":
                let known = Int(params["pts"] as! String)!
                return ["pts": String(self.pts), "events": Array(self.log.suffix(self.pts - known)), "more": false, "too_long": false]
            case "react":
                self.reacted(id, params["emoji"] as? String ?? "", me: true)
                return [String: Any]()
            case "read":
                // The list that follows says how far it was read, as the server's does.
                self.row.read_id = id
                return [String: Any]()
            default: return [String: Any]()
            }
        }
    }
    /// The server counts the reaction and writes it to the chat's log.
    private func reacted(_ id: String, _ emoji: String, me: Bool) {
        let index = rows.firstIndex { $0.id == id }!
        rows[index].reactions = (rows[index].reactions ?? []) + [Reaction(emoji: emoji, count: 1, me: me)]
        pts += 1
        log.append(["kind": "edit", "message": json(rows[index])])
    }
    private func event(_ id: String, seq: Int) {
        server.push(["type": "changed", "event": "reaction", "conversation_id": "610", "message_id": id, "pts": String(pts), "seq": String(seq)])
    }
    private func stand() async -> ChatStore {
        let store = await connected()
        await open(store, "610", shows: 5); await pause(0.2)
        store.onChange = { [unowned self] in self.told += 1 }
        return store
    }
    private func reactions(_ store: ChatStore, _ id: String) -> [Reaction]? { store.messages.first { $0.id == id }?.reactions }

    func testAReactionOfMineIsToldOnce() async {
        let store = await stand()
        store.react("2", emoji: "👍")
        await wait("the server has it") { store.wishes.isEmpty && !store.wishesGoing }
        event("2", seq: 1)
        await pause(1.5)
        XCTAssertEqual(reactions(store, "2"), [Reaction(emoji: "👍", count: 1, me: true)])
        XCTAssertGreaterThan(server.count("difference") + server.count("list"), 1, "it was read again")
        XCTAssertEqual(told, 1)
    }
    func testAReactionOfAnotherIsToldOnce() async {
        let store = await stand()
        reacted("2", "👍", me: false); event("2", seq: 1)
        await wait("it is shown") { self.reactions(store, "2") != nil }
        await pause(1.5)
        XCTAssertEqual(told, 1)
    }
    func testAPassThatBringsNothingIsNotTold() async {
        let store = await stand()
        await store.sync?.sync(); await pause(0.1)
        XCTAssertEqual(told, 0)
    }
    /// What only the list brings is told as before.
    func testWhatAPassBringsIsTold() async {
        let store = await stand()
        row.name = "renamed"
        await store.sync?.sync(); await pause(0.1)
        XCTAssertEqual(store.selected?.name, "renamed"); XCTAssertEqual(told, 1)
        row.unread_mentions = 1
        await store.sync?.sync(); await pause(0.1)
        XCTAssertGreaterThan(told, 1)
        let before = told
        rows[1].text = "edited"; rows[1].edited_at = 100
        await store.sync?.sync(); await pause(0.1)
        XCTAssertEqual(store.messages[1].text, "edited"); XCTAssertEqual(told, before + 1)
    }
    /// Anything but a pass of the sync tells the screens whether or not it is known to be shown.
    func testAStepOfThePersonIsAlwaysTold() async {
        let store = await stand()
        store.notify(); store.notifyIfShown(); await pause(0.05)
        XCTAssertEqual(told, 1)
        store.notifyIfShown(); store.notify(); await pause(0.05)
        XCTAssertEqual(told, 2)
    }
}
