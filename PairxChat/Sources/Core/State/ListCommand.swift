import Foundation

/// Native list actions that change one conversation's per-member state.
public enum ChatListAction: String, CaseIterable, Sendable { case pinChat, muteChat, archiveChat, readChat, unreadChat, deleteChat }

/// Server command plus the optimistic list change for a swipe, context menu or edit-mode action.
public struct ListCommand: Equatable {
    public var op: String
    public var params: [String: String]
    /// Nil removes the row.
    public var patch: ((inout Conversation) -> Void)?
    public var removes: Bool
    public static func == (lhs: ListCommand, rhs: ListCommand) -> Bool { lhs.op == rhs.op && lhs.params == rhs.params && lhs.removes == rhs.removes }

    public var requestParams: [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in params {
            switch value {
            case "true": result[key] = true
            case "false": result[key] = false
            default: result[key] = value
            }
        }
        return result
    }
}

public enum ListCommands {
    /// `text` carries `'true'`/`'false'` flags or `'me'`/`'all'` for deletion, as the native list sends them. Nil means invalid input.
    public static func command(_ action: ChatListAction, conversation: Conversation, text: String) -> ListCommand? {
        let flag: Bool? = text == "true" ? true : text == "false" ? false : nil
        let id = conversation.id
        if conversation.is_saved && action != .pinChat && action != .readChat { return nil }
        switch action {
        case .pinChat:
            guard let flag else { return nil }
            return ListCommand(op: "pin", params: ["conversation_id": id, "pinned": String(flag)], patch: { $0.is_pinned = flag }, removes: false)
        case .muteChat:
            guard let flag else { return nil }
            return ListCommand(op: "mute", params: ["conversation_id": id, "muted": String(flag)], patch: { $0.is_muted = flag }, removes: false)
        case .archiveChat:
            guard let flag else { return nil }
            return ListCommand(op: "archive", params: ["conversation_id": id, "archived": String(flag)], patch: { c in c.is_archived = flag; if flag { c.is_pinned = false } }, removes: false)
        case .readChat:
            return ListCommand(op: "read_all", params: ["conversation_id": id], patch: { c in c.unread = 0; c.marked_unread = false }, removes: false)
        case .unreadChat:
            guard let flag else { return nil }
            return ListCommand(op: "mark_unread", params: ["conversation_id": id, "unread": String(flag)], patch: { $0.marked_unread = flag }, removes: false)
        case .deleteChat:
            guard text == "all" || text == "me" else { return nil }
            return ListCommand(op: "delete_conversation", params: ["conversation_id": id, "for_all": String(text == "all")], patch: nil, removes: true)
        }
    }
}

public struct FolderDraft: Equatable, Sendable {
    public var folder_id: String?
    public var name: String
    public var conversation_ids: [String]
    public var exclude_muted: Bool
    public var exclude_read: Bool
    /// Chat types and chats left out; nil keeps what the folder has (a draft of an editor before folder types).
    public var rules: FolderRules?
    public init(folder_id: String? = nil, name: String, conversation_ids: [String], exclude_muted: Bool, exclude_read: Bool, rules: FolderRules? = nil) {
        self.folder_id = folder_id; self.name = name; self.conversation_ids = conversation_ids; self.exclude_muted = exclude_muted; self.exclude_read = exclude_read
        self.rules = rules
    }

    /// Validates a folder draft coming from the native editor (JSON text, as the bridge sends it).
    public static func parse(_ text: String) -> FolderDraft? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)), let value = object as? [String: Any] else { return nil }
        guard let name = value["name"] as? String, let ids = value["conversation_ids"] as? [Any] else { return nil }
        var list: [String] = []
        for id in ids { guard let id = id as? String, ChatIDs.isDigits(id) else { return nil }; list.append(id) }
        var folder: String? = nil
        if let raw = value["folder_id"] {
            guard let id = raw as? String, ChatIDs.isDigits(id) else { return nil }
            folder = id.isEmpty ? nil : id
        }
        var rules: FolderRules?
        if let raw = value["rules"] {
            guard let object = raw as? [String: Any] else { return nil }
            let kinds = object["include_kinds"] as? [String] ?? []
            guard kinds.allSatisfy({ FolderKind(rawValue: $0) != nil }) else { return nil }
            var excluded: [String] = []
            for id in object["exclude_ids"] as? [Any] ?? [] { guard let id = id as? String, ChatIDs.isDigits(id), !id.isEmpty else { return nil }; excluded.append(id) }
            rules = FolderRules(include_kinds: kinds, exclude_archived: object["exclude_archived"] as? Bool == true, exclude_ids: excluded)
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return FolderDraft(folder_id: folder, name: String(trimmed.utf16.prefix(12)) ?? String(trimmed.prefix(12)), conversation_ids: list,
                           exclude_muted: value["exclude_muted"] as? Bool == true, exclude_read: value["exclude_read"] as? Bool == true, rules: rules)
    }

    public var params: [String: Any] {
        var result: [String: Any] = ["name": name, "conversation_ids": conversation_ids, "exclude_muted": exclude_muted, "exclude_read": exclude_read]
        if let folder_id { result["folder_id"] = folder_id }
        if let rules {
            result["rules"] = ["include_kinds": rules.include_kinds, "exclude_archived": rules.exclude_archived, "exclude_ids": rules.exclude_ids] as [String: Any]
        }
        return result
    }
}
