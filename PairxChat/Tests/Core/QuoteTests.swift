import XCTest
@testable import PairxChatCore

/// Quotes and replies to another chat.
final class QuoteTests: XCTestCase {
    func testAQuoteGoesWithAReplyAndHasWords() {
        let key = "00000000-0000-4000-8000-000000000001"
        var item = PendingMessage(key: key, conversation: "123", text: "да", status: .sending)
        item.quote = QuoteDraft(text: "в три", offset: 0)
        XCTAssertThrowsError(try OutboxValidation.validate(item), "a quote goes with a reply")
        item.reply_to_id = "901"
        XCTAssertNoThrow(try OutboxValidation.validate(item))
        item.quote = QuoteDraft(text: "  ", offset: 0)
        XCTAssertThrowsError(try OutboxValidation.validate(item), "a quote has words")
        item.quote = QuoteDraft(text: String(repeating: "😀", count: 513), offset: 0)
        XCTAssertThrowsError(try OutboxValidation.validate(item), "at most 1024 UTF-16 units")
        item.quote = nil; item.reply_to_conversation_id = "chat"
        XCTAssertThrowsError(try OutboxValidation.validate(item))
    }

    func testAQuoteKeepsItsWordsAndAnotherChatsMessageStays() {
        let original = Message(id: "901", conversation_id: "1", sender_id: "2", text: "Встреча в три часа", created_at: 1)
        var quoted = Message(id: "902", conversation_id: "1", sender_id: "3", text: "ок", created_at: 2)
        quoted.reply_to_id = "901"
        quoted.reply_preview = QuotePreview(id: "901", sender_name: "Аня", text: "в три", quote: true, quote_offset: 8)
        var plain = quoted; plain.id = "903"
        plain.reply_preview = QuotePreview(id: "901", sender_name: "Аня", text: "Встреча в три часа")
        var elsewhere = quoted; elsewhere.id = "904"
        elsewhere.reply_preview = QuotePreview(id: "901", sender_name: "Аня", text: "Встреча", conversation_id: "7", conversation_name: "ГР-01")
        var edited = original; edited.text = "Встреча в четыре"
        let after = MessageMerge.applyChange([original, quoted, plain, elsewhere], id: "901", replacement: edited)
        XCTAssertEqual(after.map { $0.reply_preview?.text }, [nil, "в три", "Встреча в четыре", "Встреча"])
        let gone = MessageMerge.applyChange([original, quoted, plain, elsewhere], id: "901", replacement: nil)
        XCTAssertEqual(gone.map { $0.reply_preview?.text }, [nil, nil, "Встреча"], "a quote goes with the message, a message of another chat stays")
    }
}

@MainActor extension DemoStoreTests {
    func testAQuotedReplyAndAReplyInAnotherChat() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading }, "history")
        let message = try XCTUnwrap(store.messages.first { $0.id == "901" })
        XCTAssertEqual(ChatStore.quotable(message), "Are we still on for Saturday? 🏔")

        // In the chat: the quote shows in place of the message's beginning.
        store.reply(to: message, quoting: QuoteDraft(text: "for Saturday", offset: 16))
        XCTAssertEqual(store.replyQuote?.offset, 16)
        store.send("Да")
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.last?.text == "Да" }, "sent")
        let quoted = try XCTUnwrap(store.messages.last?.reply_preview)
        XCTAssertEqual(quoted.text, "for Saturday"); XCTAssertEqual(quoted.quote, true); XCTAssertEqual(quoted.quote_offset, 16)
        XCTAssertNil(store.reply); XCTAssertNil(store.replyQuote, "the reply is done")

        // In another chat: the reply names this one, and a new reply forgets it.
        let target = try XCTUnwrap(store.conversations.first { $0.id == "203" })
        store.replyElsewhere("901", quote: nil, to: target)
        await waitUntil({ self.store.selected?.id == "203" && self.store.reply?.id == "901" }, "opened with the reply")
        XCTAssertEqual(store.replyOrigin, ReplyOrigin(conversation_id: "201", conversation_name: "Adam"))
        store.send("Смотри, что пишут")
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.last?.text == "Смотри, что пишут" }, "sent elsewhere")
        let elsewhere = try XCTUnwrap(store.messages.last?.reply_preview)
        XCTAssertEqual(elsewhere.conversation_id, "201"); XCTAssertEqual(elsewhere.conversation_name, "Adam")
        XCTAssertEqual(elsewhere.sender_name, "Adam"); XCTAssertNil(elsewhere.quote)
        XCTAssertEqual(elsewhere.text, "Are we still on for Saturday? 🏔")
        XCTAssertNil(store.replyOrigin)
    }
}
