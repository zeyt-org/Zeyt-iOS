import Foundation

public enum ConversationOrder {
    /// Pinned first, then most recent activity; Saved Messages is ordered like any chat.
    public static func sorted(_ items: [Conversation]) -> [Conversation] {
        items.enumerated().sorted { a, b in
            let pa = a.element.is_pinned == true ? 1 : 0, pb = b.element.is_pinned == true ? 1 : 0
            if pa != pb { return pa > pb }
            let ta = a.element.last_at ?? 0, tb = b.element.last_at ?? 0
            if ta != tb { return ta > tb }
            return a.offset < b.offset
        }.map(\.element)
    }
}
