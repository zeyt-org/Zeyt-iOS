import XCTest
@testable import PairxChatCore

/// A message's formatting in the client core (`entities`).
@MainActor final class FormattingTests: XCTestCase {
    var store: ChatStore!

    func make() async {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false, group: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
    }
    override func tearDown() { store?.teardown(); store = nil }
    func waitUntil(_ condition: @escaping () -> Bool, _ what: String) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func testRunsMoveWithTheTrimmedText() {
        let runs = [TextEntity(type: "bold", offset: 2, length: 6), TextEntity(type: "spoiler", offset: 9, length: 7),
                    TextEntity(type: "italic", offset: 0, length: 2), TextEntity(type: "mention", offset: 2, length: 6)]
        XCTAssertEqual(TextEntity.trimmed(runs, in: "  жирный тайна \n"),
                       [TextEntity(type: "bold", offset: 0, length: 6), TextEntity(type: "spoiler", offset: 7, length: 5)],
                       "moved with the start, cut at the end; one left empty and an unknown kind go")
        XCTAssertEqual(TextEntity.trimmed([TextEntity(type: "bold", offset: 0, length: 2)], in: "😀"), [TextEntity(type: "bold", offset: 0, length: 2)],
                       "offsets count UTF-16 units")
        XCTAssertEqual(TextEntity.trimmed((0..<150).map { _ in TextEntity(type: "bold", offset: 0, length: 1) }, in: "x").count, TextEntity.limit)
    }

    func testPlainTextHidesASpoilerUnitForUnit() {
        let runs = [TextEntity(type: "spoiler", offset: 7, length: 5), TextEntity(type: "bold", offset: 0, length: 5)]
        XCTAssertEqual(TextEntity.hidingSpoilers("ответ: 😀 42!", runs), "ответ: •••••!")
        XCTAssertEqual(TextEntity.hidingSpoilers("ответ", nil), "ответ")
        var message = Message(id: "1", conversation_id: "2", sender_id: "3", text: "", created_at: 0, forward_text: "код 4815")
        message.forward_entities = [TextEntity(type: "spoiler", offset: 4, length: 4)]
        XCTAssertEqual(messageText(message), "код ••••", "a quote, a pin or a pending forward")
        XCTAssertEqual(listPreview(message), "код ••••")
    }

    func testTheServersRunsAreRead() throws {
        let json = #"{"id":"1","conversation_id":"2","sender_id":"3","text":"сайт","created_at":0,"entities":[{"type":"text_link","offset":0,"length":4,"url":"https://pairx.org"}],"forward_entities":null}"#
        let message = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        XCTAssertEqual(message.entities, [TextEntity(type: "text_link", offset: 0, length: 4, url: "https://pairx.org")])
        XCTAssertNil(message.forward_entities)
        let payload = TextEntity.payload([TextEntity(type: "pre", offset: 0, length: 4, language: ""), TextEntity(type: "pre", offset: 0, length: 4, language: "swift")])
        XCTAssertNil(payload[0]["language"], "an empty language is not sent")
        XCTAssertEqual(payload[1]["language"] as? String, "swift")
    }

    func testASentAndEditedMessageKeepsItsFormatting() async throws {
        await make()
        await waitUntil({ self.store.connected && !self.store.conversations.isEmpty }, "connected")
        XCTAssertTrue(store.formattingSupported)
        store.open(id: "204")
        await waitUntil({ self.store.selected?.id == "204" && !self.store.loading }, "opened")
        store.send("  **не** жирный ", entities: [TextEntity(type: "bold", offset: 9, length: 6)])
        await waitUntil({ self.store.messages.contains { $0.text == "**не** жирный" } }, "sent")
        let sent = try XCTUnwrap(store.messages.last { $0.text == "**не** жирный" })
        XCTAssertEqual(sent.entities, [TextEntity(type: "bold", offset: 7, length: 6)], "offsets are taken after the text is trimmed")
        store.edit(sent)
        store.send(" жирный", entities: [TextEntity(type: "italic", offset: 1, length: 6)])
        await waitUntil({ self.store.messages.contains { $0.id == sent.id && $0.text == "жирный" } }, "edited")
        XCTAssertEqual(store.messages.first { $0.id == sent.id }?.entities, [TextEntity(type: "italic", offset: 0, length: 6)], "an edit replaces the formatting")
    }

    func testWordsTypedRightAfterASendStayWithoutTheSentOnes() async throws {
        await make()
        await waitUntil({ self.store.connected && !self.store.conversations.isEmpty }, "connected")
        store.open(id: "204")
        await waitUntil({ self.store.selected?.id == "204" && !self.store.loading }, "opened")
        store.draft("Привет")
        store.send("Привет")
        // Typed before the message is kept: the field still holds the words sent.
        store.draft("Привет как дела")
        await waitUntil({ self.store.messages.contains { $0.text == "Привет" } }, "sent")
        XCTAssertEqual(store.drafts["204"], "как дела")
        // A letter from a field not drawn yet without the words sent does not bring them back.
        store.wordsLeaving["204"] = "Привет"
        store.draft("Привет как дела?")
        XCTAssertEqual(store.drafts["204"], "как дела?")
        await waitUntil({ self.store.wordsLeaving.isEmpty }, "drawn")
        store.draft("Привет снова")
        XCTAssertEqual(store.drafts["204"], "Привет снова", "the same words written anew are mine to keep")
    }

    func testOnlyTheSentWordsLeaveTheField() {
        XCTAssertEqual(ChatStore.draft(" Привет ", without: "Привет"), "")
        XCTAssertEqual(ChatStore.draft("ПриветКак", without: "Привет "), "Как")
        XCTAssertEqual(ChatStore.draft("**да** и", without: "**да** "), "и")
        XCTAssertNil(ChatStore.draft("Другое", without: "Привет"), "something else typed instead is left alone")
        XCTAssertNil(ChatStore.draft("При", without: "Привет"))
        XCTAssertNil(ChatStore.draft("Текст", without: ""), "a photo sent without words takes none away")
    }

    func testTheDraftAsTypedClearsOnceMarkdownIsSent() async throws {
        await make()
        await waitUntil({ self.store.connected && !self.store.conversations.isEmpty }, "connected")
        store.open(id: "204")
        await waitUntil({ self.store.selected?.id == "204" && !self.store.loading }, "opened")
        store.draft("**жирный** ")
        store.send("жирный ", entities: [TextEntity(type: "bold", offset: 0, length: 6)], typed: "**жирный** ")
        await waitUntil({ self.store.messages.contains { $0.text == "жирный" } }, "sent")
        await waitUntil({ (self.store.drafts["204"] ?? "").isEmpty }, "the field as typed is cleared")
    }
}
