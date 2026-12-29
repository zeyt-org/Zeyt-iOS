import Foundation

/// Read state is derived from two per-conversation cursors the server keeps
/// (`channel_members.last_read_message_id`): `read_id` is how far I have read,
/// `peer_read_id` how far the other member has. Port of src/chat/readState.ts.
public enum ReadState {
    static func reached(_ cursor: String?, _ id: String) -> Bool {
        guard let cursor, !cursor.isEmpty else { return false }
        return ChatIDs.compare(id, cursor) <= 0
    }

    /// Outgoing: the peer has read it. Incoming: I have.
    public static func messageRead(_ message: Message, in conversation: Conversation?, selfID: String) -> Bool {
        guard let conversation else { return false }
        return reached(message.sender_id == selfID ? conversation.peer_read_id : conversation.read_id, message.id)
    }

    /// Double check in the chat list: my last message, read by the peer. `last_read` serves servers without cursors.
    public static func lastMessageRead(_ conversation: Conversation, selfID: String) -> Bool {
        if selfID.isEmpty || conversation.last_sender_id != selfID || conversation.is_saved { return false }
        if let last = conversation.last_id, !last.isEmpty { return reached(conversation.peer_read_id, last) }
        return conversation.last_read ?? false
    }

    public enum Cursor { case mine, peer }

    /// Cursors only move forward; a stale value returns the conversation unchanged.
    public static func withCursor(_ conversation: Conversation, _ cursor: Cursor, _ id: String) -> Conversation {
        var copy = conversation
        switch cursor {
        case .mine: if reached(copy.read_id, id) { return copy }; copy.read_id = id
        case .peer: if reached(copy.peer_read_id, id) { return copy }; copy.peer_read_id = id
        }
        return copy
    }

    /// A `read` change moves the reader's cursor locally; anything else (or an incomplete event) is left to a resync.
    public static func applyReadChange(_ conversations: [Conversation], _ change: ChatChange, selfID: String) -> [Conversation] {
        guard change.event == "read", let conversation = change.conversation_id, let reader = change.reader_id, let read = change.read_id else { return conversations }
        let cursor: Cursor = reader == selfID ? .mine : .peer
        return conversations.map { $0.id == conversation ? withCursor($0, cursor, read) : $0 }
    }

    /// True when a `read` change is fully described by its cursor and needs no refetch: someone else's cursor moved.
    public static func changeIsLocal(_ change: ChatChange, selfID: String) -> Bool {
        change.event == "read" && change.reader_id != nil && change.read_id != nil && change.reader_id != selfID
    }
}
