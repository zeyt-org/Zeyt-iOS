import Foundation

public enum UnreadCounter {
    /// Unread messages shown on the chat tab. Muted chats, Saved Messages and pending message requests do not count; a chat marked unread counts as one.
    public static func count(_ conversations: [Conversation]) -> Int {
        conversations.reduce(0) { sum, c in
            if c.is_saved || c.is_muted == true || c.isRequest { return sum }
            return sum + max(c.marked_unread == true ? 1 : 0, max(0, c.unread))
        }
    }
    /// A community with something unread in a channel I hear counts as one chat; muted, it does not.
    public static func communities(_ spaces: [SpaceSummary]?) -> Int {
        (spaces ?? []).filter { $0.unread && !$0.is_muted }.count
    }
    public static func badgeText(_ count: Int) -> String { count <= 0 ? "" : count > 99 ? "99+" : String(count) }

    public static func isUnreadChat(_ c: Conversation) -> Bool { !c.isRequest && (c.unread > 0 || c.marked_unread == true) }

    /// Folder counter: unread chats with sound.
    public static func unreadChats(_ conversations: [Conversation], folder: ChatFolder? = nil) -> Int {
        guard let folder else { return conversations.filter { !$0.isRequest && $0.is_archived != true && $0.is_muted != true && !$0.is_saved && isUnreadChat($0) }.count }
        let member = FolderMembership(folder)
        return conversations.filter { member.contains($0) && $0.is_muted != true && isUnreadChat($0) }.count
    }

    /// Unread in every conversation except the open one, Saved Messages, muted, archived and pending requests (the back button badge).
    public static func others(_ conversations: [Conversation], except open: String?) -> Int {
        conversations.reduce(0) { sum, c in
            if c.id == open || c.is_saved || c.is_muted == true || c.is_archived == true || c.isRequest { return sum }
            return sum + max(max(0, c.unread), c.marked_unread == true ? 1 : 0)
        }
    }
}
