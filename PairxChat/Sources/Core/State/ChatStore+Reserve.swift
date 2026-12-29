import Foundation

/// What the smart reserve may fetch: the photos and videos of the unread messages this
/// device has already, in the chats opened most. Nothing is asked of the server for it, and nothing is marked read.
///
/// A protected chat's messages are read from the device's encrypted archive, as when the chat opens; of what they say only the
/// files' objects and sizes come out of here.
extension ChatStore {
    /// The most often opened chat first, in each the newest message first.
    public func reserveItems(chats count: Int, now: Date = Date()) async -> [MediaReserve.Item] {
        guard demo == nil, cacheReady, protectedChats.ready else { return [] }
        var items: [MediaReserve.Item] = []
        for id in history.habits.first(count, now: now) {
            // The open chat fetches its own.
            guard id != chosen?.id, let chat = conversations.first(where: { $0.id == id }), chat.unread > 0, !chat.blocked else { continue }
            if isClosed(id) { items += await sealedReserveItems(chat, now: now) }
            else { items += Self.reserveItems(history.messages(id).map { (message: $0, files: [$0.file].compactMap { $0 }) }, in: chat, selfID: selfID, now: now) }
        }
        return items
    }

    private func sealedReserveItems(_ chat: Conversation, now: Date) async -> [MediaReserve.Item] {
        guard let archive = sealedArchive else { return [] }
        let mark = "\(chat.last_id ?? "")|\(chat.read_id ?? "")|\(chat.unread)"
        if let found = reserveFound[chat.id], found.mark == mark { return found.items }
        let kept = await Task.detached(priority: .utility) { archive.page(conversation: chat.id, limit: HistoryCache.maxMessages) }.value
        guard sealedArchive === archive else { return [] }
        let items = Self.reserveItems(kept.map { (message: $0.message, files: $0.content.files) }, in: chat, selfID: selfID, now: now)
        // The newest message may still be on its way into the archive.
        if let last = chat.last_id, kept.last?.message.id == last { reserveFound[chat.id] = (mark, items) }
        return items
    }

    /// `rows` oldest first, each with its files.
    static func reserveItems(_ rows: [(message: Message, files: [MediaFile])], in chat: Conversation, selfID: String, now: Date) -> [MediaReserve.Item] {
        var unread = rows.filter { $0.message.sender_id != selfID }
        // Without the mark, as many of the others' messages as are unread.
        if let mark = chat.read_id { unread.removeAll { !ChatIDs.before(mark, $0.message.id) } } else { unread = Array(unread.suffix(chat.unread)) }
        return unread.reversed()
            .filter { row in row.message.expires_at.map { $0 > now.timeIntervalSince1970 } ?? true }
            .flatMap { $0.files.compactMap { MediaReserve.Item($0) } }
    }
}
