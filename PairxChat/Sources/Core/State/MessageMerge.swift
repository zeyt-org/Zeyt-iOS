import Foundation

/// Pure history helpers, ported from src/chat/client.ts.
public enum MessageMerge {
    /// Deduplicates by id and sorts chronologically (snowflake order).
    public static func merge(_ pages: [Message]...) -> [Message] {
        // Every live message of the open chat: one, newer than all of a history that is in order. It goes at the end,
        // which is where sorting the whole history again would put it.
        if pages.count == 2, pages[1].count == 1, let last = pages[0].last, ChatIDs.before(last.id, pages[1][0].id), inOrder(pages[0]) {
            return pages[0] + pages[1]
        }
        var unique: [String: Message] = [:]
        var order: [String] = []
        for page in pages {
            for message in page {
                if unique[message.id] == nil { order.append(message.id) }
                unique[message.id] = message
            }
        }
        return order.compactMap { unique[$0] }.sorted { ChatIDs.before($0.id, $1.id) }
    }

    /// Each id after the one before it: sorted, and none twice.
    private static func inOrder(_ page: [Message]) -> Bool {
        for index in page.indices.dropFirst() where !ChatIDs.before(page[index - 1].id, page[index].id) { return false }
        return true
    }

    public struct Reconciled: Equatable {
        public var messages: [Message]
        public var reset: Bool
    }

    /// A burst can exceed one page between invalidations. If the previous snapshot no longer
    /// overlaps, pagination restarts rather than presenting a history gap. Absence inside the
    /// covered range is a deletion, not a reason to keep a stale bubble.
    public static func reconcile(existing: [Message], page: [Message], previousTop: String? = nil, complete: Bool = false) -> Reconciled {
        let sorted = merge(page)
        // The newest one known, deleted meanwhile, is missing from a page that reaches past its place: that is no gap.
        let reset = previousTop.map { top in !page.contains { $0.id == top } && (sorted.first.map { ChatIDs.before(top, $0.id) } ?? false) } ?? false
        let older: [Message]
        if let first = sorted.first?.id { older = existing.filter { ChatIDs.before($0.id, first) } } else { older = [] }
        return Reconciled(messages: reset || complete ? sorted : merge(older, sorted), reset: reset)
    }

    /// Updates loaded history and reply quotes, including messages outside the newest page.
    /// An event for an unloaded old message must not create a gap in history.
    public static func applyChange(_ messages: [Message], id: String, replacement: Message?) -> [Message] {
        let updated: [Message] = messages.filter { $0.id != id }.map { message in
            // A message of another chat stays as it was sent, and a quote keeps its words while the message is there.
            guard message.reply_to_id == id, message.reply_preview?.conversation_id == nil else { return message }
            var copy = message
            if let replacement, var preview = copy.reply_preview {
                if preview.quote != true { preview.text = messageText(replacement) }
                copy.reply_preview = preview
            } else { copy.reply_preview = nil }
            return copy
        }
        if let replacement, messages.contains(where: { $0.id == id }) { return merge(updated, [replacement]) }
        return updated
    }
}
