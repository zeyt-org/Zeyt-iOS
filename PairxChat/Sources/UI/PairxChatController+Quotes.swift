import UIKit

/// Quotes and replies to another chat: «Цитировать»
/// in a message's menu, or a tap on the reply banner, opens the message's text to select the words to quote, and
/// «Ответить в другом чате» picks a chat as forwarding does and opens it with the reply ready.
extension PairxChatController {
    /// «Цитировать» in the menu of a message with words, where the server keeps quotes and the reader may write.
    /// Where words select right in the bubble (a message with text of its own), the menu leaves it out: the
    /// selection brings «Цитировать» (`selectionActions`). A forward's words are not in the bubble's text, so it stays.
    func quoteAction(_ message: any ChatMessageProtocol, mine: Bool) -> ChatContextAction? {
        let body = message.text.isEmpty ? (message.forwardText ?? "") : message.text
        guard quotable(message), !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var action = ChatContextAction(title: Strings.Quote.quote, image: UIImage(systemName: "quote.opening"), isDestructive: false) { [weak self] in
            guard let self else { return }
            let author = mine ? Strings.Chat.you : self.snapshot?.selected?.isGroup == true ? (message.chatSenderName ?? Strings.ChatSearch.member) : (self.snapshot?.selected?.name ?? "")
            let entities = message.text.isEmpty ? message.forwardEntities : message.entities
            self.presentQuoteSheet(id: String(message.id), sender: author, body: body, entities: entities, current: nil, selectAll: true)
        }
        action.replacedBySelection = !message.text.isEmpty
        return action
    }

    /// Whether this reader may quote the message here: the server keeps quotes, they may write, and it is a message.
    private func quotable(_ message: any ChatMessageProtocol) -> Bool {
        snapshot?.quotes == true && canWrite && message.id > 0 && message.chatServiceText == nil
    }

    /// What the message menu offers for words selected in the bubble: quote them in the reply, or copy
    /// them. A selection over the limit cannot be quoted, and says so.
    func selectionActions(_ message: any ChatMessageProtocol, range: NSRange) -> [ChatContextAction] {
        let body = message.text as NSString
        guard range.location != NSNotFound, range.location + range.length <= body.length else { return [] }
        var actions: [ChatContextAction] = []
        if quotable(message) {
            let draft = QuoteDraft.selected(range, in: message.text)
            let id = String(message.id)
            var quote = ChatContextAction(title: Strings.Quote.quote, image: UIImage(systemName: "quote.opening"), isDestructive: false) { [weak self] in
                guard let draft, draft.valid else { return }
                self?.emit("quote", id: id, text: draft.text, extra: ["quote_offset": String(draft.offset)])
            }
            if draft?.valid != true {
                quote.isEnabled = false
                if range.length > QuoteDraft.maxUnits { quote.subtitle = Strings.Quote.tooLong }
            }
            actions.append(quote)
        }
        let words = body.substring(with: range)
        actions.append(ChatContextAction(title: Strings.Chat.copy, image: UIImage(systemName: "doc.on.doc"), isDestructive: false) { [weak self] in
            UIPasteboard.general.string = words
            self?.photoNotice(Strings.Chat.textCopied, "doc.on.doc")
        })
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let messageID = message.id > 0 ? String(message.id) : nil
            actions.append(ChatContextAction(title: Strings.Browser.searchIn, image: UIImage(systemName: "magnifyingglass"), isDestructive: false) { [weak self] in
                BrowserRuntime.shared.search(trimmed, origin: self?.currentBrowserOrigin(messageID: messageID))
            })
        }
        return actions
    }

    /// The reply banner tapped: the message being answered, with its quote selected again.
    func presentReplyOptions() {
        guard snapshot?.quotes == true, let target = snapshot?.replyTarget, !target.body.isEmpty else { return }
        presentQuoteSheet(id: target.id, sender: target.sender, body: target.body, entities: target.entities.compactMap(MessageTextEntity.init),
                          current: target.quote, selectAll: false)
    }

    private func presentQuoteSheet(id: String, sender: String, body: String, entities: [MessageTextEntity], current: QuoteDraft?, selectAll: Bool) {
        view.endEditing(true)
        let sheet = QuoteSheetController(sender: sender, body: body, entities: entities, current: current, selectAll: selectAll, elsewhere: true)
        sheet.onQuote = { [weak self] draft in self?.emit("quote", id: id, text: draft.text, extra: ["quote_offset": String(draft.offset)]) }
        sheet.onUnquote = { [weak self] in self?.emit("unquote", id: id) }
        sheet.onElsewhere = { [weak self] draft in
            guard let self, let message = Int(id) else { return }
            self.replyPick = draft.map { ReplyPick(text: $0.text, offset: $0.offset) } ?? ReplyPick(text: nil, offset: nil)
            self.forwarding = [message]
            self.renderCurrent()
        }
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }

    /// A chat picked to answer in (`replyPick`): the message, its quote and the chat go to the store together.
    func pickedReplyChat(_ chat: String, message: Int, pick: ReplyPick) {
        var extra: [String: String] = ["chat": chat]
        if let text = pick.text, let offset = pick.offset { extra["quote"] = text; extra["quote_offset"] = String(offset) }
        emit("replyElsewhere", id: String(message), extra: extra)
    }
}

/// The quote going with a reply in another chat while its chat is picked; no words for a plain reply.
struct ReplyPick: Equatable {
    let text: String?
    let offset: Int?
}
