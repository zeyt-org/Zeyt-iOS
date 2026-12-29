import Foundation

/// Quotes and replies to a message of another chat.
extension ChatStore {
    /// The server keeps quotes and replies to another chat: only then the app offers them.
    public var quotesSupported: Bool { client.offers("quotes") || demo != nil }

    /// What of a message a quote is taken from: its text, or the forwarded text it carries, as the server reads it.
    public nonisolated static func quotable(_ message: Message) -> String { message.text.isEmpty ? (message.forward_text ?? "") : message.text }

    /// Quotes a part of the message being answered; nil answers it whole again.
    public func quote(_ draft: QuoteDraft?) {
        guard reply != nil, quotesSupported, draft?.valid != false else { return }
        replyQuote = draft
        notify()
    }

    /// «Цитировать»: a reply to the message with a part of it quoted.
    public func reply(to message: Message, quoting draft: QuoteDraft?) {
        replyTo(message)
        quote(draft)
    }

    /// «Ответить в другом чате»: opens the chat picked (none: «Избранное») with the reply ready; the reply names the
    /// chat the message is in, by the name it has here.
    public func replyElsewhere(_ messageID: String, quote draft: QuoteDraft?, to target: Conversation?) {
        guard quotesSupported, let source = visible(messageID), source.service == nil, let chat = selected else { return }
        let origin = ReplyOrigin(conversation_id: chat.id, conversation_name: chat.is_saved ? Strings.ChatList.notes : chat.name)
        runAction("reply:\(messageID):\(target?.id ?? "")") { [weak self] current in
            guard let self else { return }
            let destination: Conversation
            if let target { destination = target }
            else if let saved = self.saved { destination = saved }
            else { destination = self.taken(try await self.client.request("create", ["user_id": self.selfID], as: ConversationResponse.self).conversation) }
            guard current() else { return }
            self.open(destination)
            self.reply = source
            if destination.id != origin.conversation_id { self.replyOrigin = origin }
            self.replyQuote = draft?.valid == true ? draft : nil
            self.notify()
        }
    }

    /// The quote and the chat of the reply go with the message being queued.
    func quoteReply(_ item: inout PendingMessage) {
        guard let replyTo = item.reply_to_id, replyTo == reply?.id, quotesSupported else { return }
        item.quote = replyQuote
        item.reply_to_conversation_id = replyOrigin?.conversation_id
    }
}

/// The quote and the chat of a reply in a send's parameters.
enum ReplyParams {
    static func add(_ item: PendingMessage, to params: inout [String: Any]) {
        guard item.reply_to_id != nil else { return }
        if let chat = item.reply_to_conversation_id { params["reply_to_conversation_id"] = chat }
        if let quote = item.quote { params["quote"] = ["text": quote.text, "offset": quote.offset] as [String: Any] }
    }
}
