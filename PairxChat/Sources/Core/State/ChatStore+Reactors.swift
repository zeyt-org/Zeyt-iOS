import Foundation

/// One line of «who reacted»: a person once for each reaction they put.
public struct Reactor: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var mobile_account_id: String?
    public var emoji: String
    public init(id: String, name: String, mobile_account_id: String? = nil, emoji: String) {
        self.id = id; self.name = name; self.mobile_account_id = mobile_account_id; self.emoji = emoji
    }
}

/// Who put a message's reactions as far as the device knows before the server answers.
public struct KnownReactors: Equatable, Sendable {
    public var users: [Reactor]
    public var next: String?
    /// Some are missing: only the latest came with the message.
    public var partial = false
}

private struct ReactorsReply: Decodable { let users: [Reactor]; let next_cursor: String?; let count: Int }

/// Who put a message's reactions.
extension ChatStore {
    public var reactorsSupported: Bool { demo != nil || features.contains("reactors") }

    /// Newest first, 50 at a time; with `emoji`, that reaction's people only.
    public func reactors(_ messageID: String, emoji: String?, cursor: String? = nil) async throws -> (users: [Reactor], next: String?, count: Int) {
        var params: [String: Any] = ["message_id": messageID]
        if let emoji { params["emoji"] = emoji }
        if let cursor { params["cursor"] = cursor }
        let reply = try await client.request("reactors", params, as: ReactorsReply.self)
        if cursor == nil { memory.keep(KnownReactors(users: reply.users, next: reply.next_cursor), "reactors:\(messageID):\(emoji ?? "")") }
        return (reply.users, reply.next_cursor, reply.count)
    }

    /// The list to open with: everyone, when the message itself names them all; else the last answer; else those it names.
    /// The server is asked in any case.
    public func knownReactors(_ messageID: String, emoji: String?, reactions: [Reaction]) -> KnownReactors? {
        let shown = reactions.filter { emoji == nil || $0.emoji == emoji }
        let named = Self.namedReactors(shown, me: selfID)
        if !named.isEmpty, named.count == shown.reduce(0, { $0 + $1.count }) { return KnownReactors(users: named, next: nil) }
        if let last = memory.recall("reactors:\(messageID):\(emoji ?? "")", as: KnownReactors.self) { return last }
        return named.isEmpty ? nil : KnownReactors(users: named, next: nil, partial: true)
    }
    /// Mine taken back a moment ago may still stand among the names (ChatStore.reactions).
    static func namedReactors(_ reactions: [Reaction], me: String) -> [Reactor] {
        reactions.flatMap { reaction in
            (reaction.recent ?? []).filter { reaction.me || $0.id != me }.prefix(reaction.count).map { Reactor(id: $0.id, name: $0.name, mobile_account_id: $0.mobile_account_id, emoji: reaction.emoji) }
        }
    }
}
