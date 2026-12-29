import XCTest
@testable import PairxChatCore

/// What was wanted of messages and not answered yet (ActionWishes.swift): one wish of a kind for a message, taps never dropped,
/// and what is shown not taken back by an answer or an event read while others wait.
final class ActionWishesTests: XCTestCase {
    private func wish(_ kind: ActionWish.Kind, _ message: String = "9", at: Double = 1) -> ActionWish {
        ActionWish(kind: kind, message: message, conversation: "5", at: at)
    }
    private func edit(_ text: String, from original: String = "было", at: Double = 1) -> ActionWish {
        var made = wish(.edit, at: at)
        made.edit = ActionWish.Edit(text: text, original: original, editedAt: nil, known: [original])
        return made
    }
    private func taps(_ wishes: ActionWishes, _ message: String = "9") -> [String] {
        (wishes.wish(message, .reaction)?.taps ?? []).map { ($0.active ? "+" : "-") + $0.emoji }
    }
    private func row(_ text: String = "было", _ reactions: [Reaction]? = nil) -> Message {
        var message = Message(id: "9", conversation_id: "5", sender_id: "1", text: text, created_at: 1)
        message.reactions = reactions
        return message
    }

    // MARK: Reactions

    func testAQuickChangeOfEmojiQueuesBothTaps() throws {
        var wishes = ActionWishes()
        XCTAssertTrue(wishes.tap(wish(.reaction), "👍", active: true))
        let id = try XCTUnwrap(wishes.wish("9", .reaction)).id
        // The second tap comes while the first is still on its way: kept, not dropped.
        wishes.leaves(id, [.init(emoji: "👍", active: true)])
        XCTAssertTrue(wishes.tap(wish(.reaction), "👍", active: false))
        XCTAssertTrue(wishes.tap(wish(.reaction), "❤️", active: true))
        XCTAssertEqual(wishes.items.count, 1, "one wish for the message")
        XCTAssertEqual(taps(wishes), ["-👍", "+❤️"])
        wishes.took(id, [.init(emoji: "👍", active: true)])
        XCTAssertEqual(taps(wishes), ["-👍", "+❤️"], "the answer to the first tap takes nothing of the others")
        wishes.took(id, [.init(emoji: "👍", active: false)])
        XCTAssertEqual(taps(wishes), ["+❤️"])
        wishes.took(id, [.init(emoji: "❤️", active: true)])
        XCTAssertTrue(wishes.isEmpty)
    }
    func testATapUndoneBeforeItIsSentGoesNowhere() throws {
        var wishes = ActionWishes()
        _ = wishes.tap(wish(.reaction), "🔥", active: true)
        let id = try XCTUnwrap(wishes.wish("9", .reaction)).id
        wishes.leaves(id, [.init(emoji: "🔥", active: true)])
        _ = wishes.tap(wish(.reaction), "😂", active: true)
        // Taken back while still waiting: neither tap of 😂 goes to the server.
        _ = wishes.tap(wish(.reaction), "😂", active: false)
        XCTAssertEqual(taps(wishes), ["+🔥"])
        wishes.took(id, [.init(emoji: "🔥", active: true)])
        XCTAssertTrue(wishes.isEmpty)
        _ = wishes.tap(wish(.reaction), "🔥", active: false)
        _ = wishes.tap(wish(.reaction), "🔥", active: true)
        XCTAssertTrue(wishes.isEmpty, "undone whole: no wish is left")
    }
    func testTheTapOnItsWayIsNeverCancelled() throws {
        var wishes = ActionWishes()
        _ = wishes.tap(wish(.reaction), "🔥", active: true)
        let id = try XCTUnwrap(wishes.wish("9", .reaction)).id
        wishes.leaves(id, [.init(emoji: "🔥", active: true)])
        // The first tap is already sent: taking it back is a tap of its own.
        _ = wishes.tap(wish(.reaction), "🔥", active: false)
        XCTAssertEqual(taps(wishes), ["-🔥"])
        wishes.took(id, [.init(emoji: "🔥", active: true)])
        XCTAssertEqual(taps(wishes), ["-🔥"])
    }
    /// One without an answer is not sent again: put back as it was, it is that one again; what never left leaves nothing to undo.
    func testWhatLeftKeepsItsMark() throws {
        var wishes = ActionWishes()
        _ = wishes.tap(wish(.reaction), "🔥", active: true)
        let id = try XCTUnwrap(wishes.wish("9", .reaction)).id, on = ActionWish.Tap(emoji: "🔥", active: true)
        XCTAssertFalse(wishes.items[0].uncertain)
        wishes.leaves(id, [on]); XCTAssertTrue(wishes.items[0].uncertain)
        _ = wishes.tap(wish(.reaction), "🔥", active: false); XCTAssertFalse(wishes.items[0].uncertain, "a tap of its own, not sent yet")
        _ = wishes.tap(wish(.reaction), "🔥", active: true); XCTAssertTrue(wishes.items[0].uncertain)
        let read = try JSONDecoder().decode([ActionWish].self, from: JSONEncoder().encode(wishes.items))
        XCTAssertEqual(read, wishes.items)
        _ = wishes.tap(wish(.reaction), "🔥", active: false)
        wishes.leaves(id, [on], left: false); XCTAssertTrue(wishes.isEmpty)
        _ = wishes.delete([wish(.delete, "8")])
        wishes.leaves(wishes.items[0].id); XCTAssertTrue(wishes.items[0].uncertain)
    }
    func testTheWishOutlivesAStaleAnswer() {
        // The server answered the first tap (👍) while the others wait: its reactions show 👍 still mine.
        let server = [Reaction(emoji: "👍", count: 2, me: true), Reaction(emoji: "🔥", count: 1, me: false)]
        let wanted: [ActionWish.Tap] = [.init(emoji: "👍", active: false), .init(emoji: "❤️", active: true)]
        let shown = ActionWishes.reactions(server, wanted)
        XCTAssertEqual(shown, [Reaction(emoji: "👍", count: 1, me: false), Reaction(emoji: "🔥", count: 1, me: false), Reaction(emoji: "❤️", count: 1, me: true)])
        // Laid again over what it gave, nothing changes: an overlay of an overlay is the same.
        XCTAssertEqual(ActionWishes.reactions(shown, wanted), shown)
    }
    func testARefusalDropsWhatWaits() throws {
        var wishes = ActionWishes()
        _ = wishes.tap(wish(.reaction), "👍", active: true)
        let id = try XCTUnwrap(wishes.wish("9", .reaction)).id
        wishes.leaves(id, [.init(emoji: "👍", active: true)])
        _ = wishes.tap(wish(.reaction), "❤️", active: true)
        wishes.remove([id])
        XCTAssertNil(wishes.wish("9", .reaction))
        XCTAssertEqual(wishes.laid(row()), row())
    }

    // MARK: Edits and deletions

    func testANewerEditTakesThePlaceOfTheOlder() throws {
        var wishes = ActionWishes()
        XCTAssertTrue(wishes.edit(edit("раз")))
        XCTAssertTrue(wishes.tap(wish(.reaction, "8"), "👍", active: true))
        XCTAssertTrue(wishes.edit(edit("два", from: "раз")))
        XCTAssertEqual(wishes.items.map(\.kind), [.reaction, .edit], "after what was made since")
        let last = try XCTUnwrap(wishes.wish("9", .edit)?.edit)
        XCTAssertEqual(last.text, "два"); XCTAssertEqual(last.original, "было"); XCTAssertEqual(last.known, ["было"], "«раз» never left")
        // Back to what the message said: nothing is wanted any more.
        XCTAssertTrue(wishes.edit(edit("было", from: "два")))
        XCTAssertNil(wishes.wish("9", .edit))
    }
    func testAnEditThatLeftIsRemembered() throws {
        var wishes = ActionWishes()
        _ = wishes.edit(edit("раз"))
        wishes.leaves(try XCTUnwrap(wishes.wish("9", .edit)).id)
        _ = wishes.edit(edit("было", from: "раз"))
        let last = try XCTUnwrap(wishes.wish("9", .edit)?.edit, "the server may have «раз»: the old words are an edit too")
        XCTAssertEqual(last.known, ["было", "раз"])
        var landed = row("раз"); landed.edited_at = 50
        XCTAssertFalse(last.conflicts(with: landed), "it is mine")
        landed.text = "чужое"
        XCTAssertTrue(last.conflicts(with: landed))
        landed.edited_at = nil
        XCTAssertFalse(last.conflicts(with: landed), "not edited since")
    }
    /// The words are the same, only what is bold changed: after a lost try it is not taken for made.
    func testTheSameWordsAreNotTheEditByThemselves() throws {
        let bold = [TextEntity(type: "bold", offset: 0, length: 4)]
        var made = ActionWish.Edit(text: "было", entities: bold, original: "было", editedAt: nil, known: ["было"])
        made.tried = true
        XCTAssertFalse(made.landed(as: row(), entry: "e")); XCTAssertFalse(made.conflicts(with: row()))
        var there = row(); there.entities = bold; there.edited_at = 50
        XCTAssertTrue(made.landed(as: there, entry: "e"))
        // Only who is named or the link's card changed: the time of the edit tells.
        var card = ActionWish.Edit(text: "было", noLink: true, original: "было", editedAt: nil, known: ["было"])
        card.tried = true
        XCTAssertFalse(card.landed(as: row(), entry: "e"))
        var later = row(); later.edited_at = 50
        XCTAssertTrue(card.landed(as: later, entry: "e"))
        card.tried = false
        XCTAssertFalse(card.landed(as: later, entry: "e"), "another device wrote it: the card is still mine to close")
        // The words I tried to write are no one else's, whatever the formatting says.
        var tried = ActionWish.Edit(text: "стало", original: "было", editedAt: nil, known: ["было"])
        tried.tried = true
        var other = row("стало", nil); other.entities = bold; other.edited_at = 50
        XCTAssertFalse(tried.conflicts(with: other))
        // A block sealed for this very edit is this edit.
        var sealed = row("иначе"); sealed.sealed = SealedBlock(block: "", group_id: "", entry_id: "e")
        XCTAssertTrue(tried.landed(as: sealed, entry: "e")); XCTAssertFalse(tried.landed(as: sealed, entry: "другой"))
    }
    func testTheRowsOfTheListFollowThem() throws {
        var chat = Conversation(id: "5", peer_id: "95", name: "chat", last_at: 9, unread: 0)
        chat.last_id = "9"; chat.last_text = "было"; chat.pinned = PinnedMessage(id: "9", text: "было"); chat.pinned_count = 1
        var wishes = ActionWishes(), change = edit("стало")
        change.edit?.line = "стало"
        _ = wishes.edit(change)
        XCTAssertEqual(wishes.lines(wishes.rows([chat])).first?.last_text, "стало")
        var last = wish(.delete), before = wish(.delete, "8")
        last.before = ActionWish.Before(id: "8", sender: "2", at: 8, line: "восемь")
        before.before = ActionWish.Before(id: "7", sender: "1", at: 7, line: "семь")
        _ = wishes.delete([last]); _ = wishes.delete([before])
        let shown = try XCTUnwrap(wishes.lines(wishes.rows([chat])).first)
        XCTAssertEqual(shown.last_id, "7"); XCTAssertEqual(shown.last_text, "семь"); XCTAssertEqual(shown.last_sender_id, "1")
        XCTAssertNil(shown.pinned); XCTAssertEqual(shown.pinned_count, 0)
        XCTAssertEqual(wishes.rows([shown]), [shown])
        chat.last_id = "10"; chat.last_text = "новое"
        XCTAssertEqual(wishes.rows([chat]).first?.last_text, "новое", "something newer came")
    }
    func testADeletionDropsTheRest() {
        var wishes = ActionWishes()
        _ = wishes.tap(wish(.reaction), "👍", active: true); _ = wishes.edit(edit("раз")); _ = wishes.tap(wish(.reaction, "8"), "👍", active: true)
        XCTAssertTrue(wishes.delete([wish(.delete)]))
        XCTAssertEqual(wishes.items.map(\.kind), [.reaction, .delete])
        XCTAssertNil(wishes.laid(row()))
        // Another device deleted it: my deletion for everyone still goes.
        wishes.gone("9"); wishes.gone("8")
        XCTAssertEqual(wishes.items.map(\.kind), [.delete])
    }
    func testThereIsRoomForTwoHundred() {
        var wishes = ActionWishes()
        for id in 0..<ActionWishes.limit { XCTAssertTrue(wishes.tap(wish(.reaction, String(id)), "👍", active: true)) }
        XCTAssertFalse(wishes.tap(wish(.reaction, "1000"), "👍", active: true))
        var another = edit("раз"); another.message = "1000"
        XCTAssertFalse(wishes.edit(another))
        XCTAssertFalse(wishes.delete([wish(.delete, "1000")]))
        XCTAssertTrue(wishes.tap(wish(.reaction, "7"), "❤️", active: true), "one it already has takes no place")
        XCTAssertTrue(wishes.delete([wish(.delete, "7")]))
        XCTAssertEqual(wishes.items.count, ActionWishes.limit)
    }
    func testWhatAnEarlierRunKeptGivesWayToWhatIsNewer() {
        var wishes = ActionWishes()
        _ = wishes.edit(edit("новое", at: 9)); _ = wishes.delete([wish(.delete, "8", at: 10)])
        wishes.merge([edit("старое", at: 1), wish(.reaction, "8", at: 2), wish(.delete, "7", at: 3)])
        XCTAssertEqual(wishes.items.map(\.message), ["7", "9", "8"], "in the order they were made")
        XCTAssertEqual(wishes.wish("9", .edit)?.edit?.text, "новое")
        XCTAssertNil(wishes.wish("8", .reaction))
    }
    func testTheyAreLaidOverTheMessage() throws {
        var wishes = ActionWishes()
        _ = wishes.edit(edit("стало", at: 7)); _ = wishes.tap(wish(.reaction), "👍", active: true)
        let shown = try XCTUnwrap(wishes.laid(row("было", [Reaction(emoji: "👍", count: 1, me: false)])))
        XCTAssertEqual(shown.text, "стало"); XCTAssertEqual(shown.edited_at, 7)
        XCTAssertEqual(shown.reactions, [Reaction(emoji: "👍", count: 2, me: true)])
        XCTAssertEqual(shown.wishedWords, true); XCTAssertEqual(shown.wishedReactions, true)
        let raw = String(decoding: try JSONEncoder().encode(shown), as: UTF8.self)
        XCTAssertFalse(raw.contains("wished"), "the marks are this device's only")
        // A sealed message that is not open yet says so first.
        var closed = row(""); closed.sealed = SealedBlock(block: "", group_id: "", entry_id: "e"); closed.sealedState = .waiting
        XCTAssertEqual(wishes.laid(closed)?.text, "")
    }
}
