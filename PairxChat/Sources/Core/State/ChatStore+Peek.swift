import Foundation

/// A chat looked into from the list: its messages without opening it.
/// Nothing here selects the chat, marks a message read or tells anyone the chat is on screen.
/// With unread messages it shows the chat where opening it would: from the first of them on.
extension ChatStore {
    /// What the device keeps of the chat, oldest first; the demo keeps nothing on the device. Nothing for a protected
    /// chat either: its words are never in the plain cache, and `peekPage` reads them. Nothing, too, when the chat has
    /// unread messages the copy does not hold from the first on to the newest (kept when the chat was last open, or left
    /// scrolled up): the preview waits for `peekPage` rather than show another place first and then move.
    public func peekMessages(_ id: String) -> [Message] {
        guard demo == nil, !isClosed(id) else { return [] }
        let kept = asWished(history.messages(id))
        guard let c = conversations.first(where: { $0.id == id }), Self.opensAtUnread(c) else { return kept }
        let newest = c.last_id.map { last in kept.last.map { !ChatIDs.before($0.id, last) } ?? false } ?? true
        return newest && Self.reachesUnread(kept, unread: c.unread, readMark: c.read_id, selfID: selfID) ? kept : []
    }

    /// The chat's latest page from the server, oldest first, and with more unread messages than a page holds the older
    /// pages back to the first of them, as the open chat loads them (ChatSync, `unreadPages`). Reading history
    /// (`GetMessages`) moves no read mark: that is `MarkRead`, sent only from an open chat. A protected chat's page comes
    /// as blocks: each is read as the open chat reads it (ChatStore+Sealed.swift); without the server, what the device's
    /// archive kept of the chat, and of another chat what the device keeps of it. Nil when cancelled.
    public func peekPage(_ id: String) async -> [Message]? {
        let protected = isClosed(id)
        let unread = conversations.first { $0.id == id }.flatMap { Self.opensAtUnread($0) ? (count: $0.unread, mark: $0.read_id) : nil }
        // Where the server gives it, one page around the first unread message; what is kept up to the newest is not cut short by it.
        if unread != nil, historyAround, peekMessages(id).isEmpty,
           let page = try? await client.request("messages", ["conversation_id": id, "from_unread": true], as: MessagePage.self), !page.messages.isEmpty {
            if Task.isCancelled { return nil }
            let rows = MessageMerge.merge(page.messages)
            return protected ? await sealedRead(rows) : rows
        }
        if let page = try? await client.request("messages", ["conversation_id": id], as: MessagePage.self) {
            var merged = MessageMerge.merge(page.messages), next = page.next_cursor ?? "", pages = 0
            if let unread {
                while pages < ChatSync.unreadPages, !next.isEmpty, !Task.isCancelled,
                      !Self.reachesUnread(merged, unread: unread.count, readMark: unread.mark, selfID: selfID) {
                    // Offline halfway: what came is shown, from the oldest of it.
                    guard let older = try? await client.request("messages", ["conversation_id": id, "cursor": next], as: MessagePage.self) else { break }
                    merged = MessageMerge.merge(merged, older.messages); next = older.next_cursor ?? ""; pages += 1
                }
            }
            if Task.isCancelled { return nil }
            return asWished(protected ? await sealedRead(merged) : merged)
        }
        guard protected else {
            let kept = demo == nil ? asWished(history.messages(id)) : []
            return kept.isEmpty ? nil : kept
        }
        guard let archive = sealedArchive else { return nil }
        let kept = await Task.detached { archive.page(conversation: id) }.value
        return kept.isEmpty ? nil : asWished(kept.map(\.message))
    }

    /// A chat with unread messages opens at the first of them; a community's section and a chat only marked unread at
    /// the bottom (ChatStore.open).
    static func opensAtUnread(_ c: Conversation) -> Bool { c.unread > 0 && !c.isSection }

    /// Whether `rows` (oldest first) reach back to the first unread message: the last read one is in them, or as many
    /// messages of the others as are unread. The rule the open chat's first pages follow (`wantsOlderForUnread`).
    static func reachesUnread(_ rows: [Message], unread: Int, readMark: String?, selfID: String) -> Bool {
        guard unread > 0, let oldest = rows.first?.id else { return true }
        if let mark = readMark, !ChatIDs.before(mark, oldest) { return true }
        return rows.lazy.filter { $0.sender_id != selfID }.count >= unread
    }
}
