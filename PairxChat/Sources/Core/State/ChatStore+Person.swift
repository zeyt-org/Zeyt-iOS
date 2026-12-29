import Foundation

/// A person's page, the same wherever it opens (`person`): who they are as I may see them, our
/// personal chat if there is one, contact/note state, and whether a message from me reaches them.
public struct PersonPage: Decodable, Equatable, Sendable {
    public let person: Person
    public let conversation_id: String?
    public let can_message: Bool
    public let is_contact: Bool?
    public let custom_name: String?
    public let note: String?
    public init(person: Person, conversation_id: String?, can_message: Bool, is_contact: Bool? = nil, custom_name: String? = nil, note: String? = nil) {
        self.person = person; self.conversation_id = conversation_id; self.can_message = can_message
        self.is_contact = is_contact; self.custom_name = custom_name; self.note = note
    }
}

extension ChatStore {
    /// My personal chat with the person of a page. `user` and `account` are what the door to it knew, `page` what the server
    /// answered. A protected chat with them comes first: the answer's `conversation_id` (and who it says they are) may be a
    /// replaced server's, and would open another chat in its place.
    public func personChat(user: String?, account: String?, page: PersonPage?) -> Conversation? {
        let dialogs = conversations.filter { !$0.isGroup && !$0.is_saved }
        let users = [user, page?.person.id].compactMap { $0 }.filter { !$0.isEmpty }
        let accounts = [account, page?.person.mobile_account_id].compactMap { $0 }.filter { !$0.isEmpty }
        func with(_ chat: Conversation) -> Bool { users.contains(chat.peer_id) || chat.mobile_account_id.map(accounts.contains) == true }
        if let protected = dialogs.first(where: { $0.isProtected && with($0) }) { return protected }
        if let id = page?.conversation_id, let found = dialogs.first(where: { $0.id == id }) { return found }
        if let id = users.last, let found = dialogs.first(where: { $0.peer_id == id }) { return found }
        return accounts.last.flatMap { id in dialogs.first { $0.mobile_account_id == id } }
    }

    /// The person of a page is one I have a protected chat with, as this device knows it: never a bot, whatever the server
    /// says of them — a bot's page has no security code.
    public func isProtectedPerson(user: String?, account: String?, page: PersonPage? = nil) -> Bool {
        personChat(user: user, account: account, page: page)?.isProtected == true
            || (guardsChats && [account, page?.person.mobile_account_id].contains { $0.map(protectedChats.holds(peer:)) == true })
    }

    /// The bot a page is of; nil for a person.
    public func personBot(user: String?, account: String?, page: PersonPage?) -> BotInfo? {
        guard !isProtectedPerson(user: user, account: account, page: page) else { return nil }
        return personChat(user: user, account: account, page: page).flatMap { knownBot($0) } ?? (page?.person.id ?? user).flatMap { cachedBot(userID: $0) }
    }

    /// An older server does not know the page; the apps then go by what they know (a dialog, a contact).
    public var personSupported: Bool { demo != nil || features.contains("person") }

    /// By chat id or, when only that is known (a contact), by their account.
    public func person(user: String?, account: String?) async throws -> PersonPage {
        var params: [String: Any] = [:]
        if let user, !user.isEmpty { params["user_id"] = user } else if let account, !account.isEmpty { params["mobile_account_id"] = account }
        let page = try await client.request("person", params, as: PersonPage.self)
        for id in [user, page.person.id].compactMap({ $0 }) where !id.isEmpty { memory.keep(page, "person:user:" + id) }
        for id in [account, page.person.mobile_account_id].compactMap({ $0 }) where !id.isEmpty { memory.keep(page, "person:account:" + id) }
        return page
    }
    /// Their page as last answered, for the screen to open with.
    public func knownPerson(user: String?, account: String?) -> PersonPage? {
        if let user, !user.isEmpty { return memory.recall("person:user:" + user) }
        return account.flatMap { memory.recall("person:account:" + $0) }
    }

    /// Accepts an incoming message request so it moves to the main chat list and enables replies/read receipts/presence.
    /// It moves at once and goes back if the server refuses, as do the changes below (`changeRow`).
    public func acceptRequest(_ id: String) async throws {
        try await changeRow(id, \Conversation.is_request, to: Optional(false), op: "request_accept", ["conversation_id": id])
        // What is on screen was not marked read while the server knew the chat as a request.
        if selected?.id == id { await sync?.markRead() }
    }

    /// Declines and removes an incoming message request, optionally blocking its sender.
    public func declineRequest(_ id: String, block: Bool = false) async throws {
        var params: [String: Any] = ["conversation_id": id]
        if block { params["block"] = true }
        _ = try await client.request("request_decline", params, as: EmptyPayload.self)
        conversations.removeAll { $0.id == id }
        if selected?.id == id {
            if infoOpen { infoOpen = false; closeInfoState() }
            back()
        }
        publishUnread(); notify(); refresh()
    }

    /// Pins or mutes one of my chats from its person's page, which may be open outside the chat.
    public func setPreference(_ op: String, conversation id: String, _ value: Bool) async throws {
        guard op == "pin" || op == "mute" else { return }
        let field: WritableKeyPath<Conversation, Bool?> = op == "pin" ? \.is_pinned : \.is_muted
        try await changeRow(id, field, to: value, op: op, ["conversation_id": id, op == "pin" ? "pinned" : "muted": value])
    }

    /// Blocks or unblocks the person of a dialog from their page.
    public func setBlocked(_ user: String, _ blocked: Bool) async throws {
        let chat = conversations.first { !$0.isGroup && !$0.is_saved && $0.peer_id == user }?.id ?? ""
        try await changeRow(chat, \Conversation.blocked, to: blocked, op: "block", ["user_id": user, "blocked": blocked])
    }
}
