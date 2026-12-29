import Foundation

private struct AppContextReply: Decodable { let token: String; let expires_at: Double }
private struct AppSavedReply: Decodable { let conversation: Conversation }
private struct AppSentReply: Decodable { let message: Message }
private struct AppPresentReply: Decodable { let apps: [AppPresence.Item]? }

/// Apps in chats: an app goes out through the outbox like any
/// message; opening one asks the chat for a context token the apps service accepts for that message.
extension ChatStore {
    /// The server offers apps; the demonstration has them without a server.
    public var appsSupported: Bool { client.supports("apps") || demo != nil }

    /// Queues the app in the open chat; it goes out like a message and survives a lost connection.
    public func sendApp(_ app: AppRef) {
        guard let selected, appsSupported, AppRef.isID(app.id), outboxReady else { return }
        if !hasRoomForWords() { setError(Strings.Store.waitSending); return }
        queueApp(app, in: selected)
    }

    /// Whether an app may go to `chat` (pairx.share.toChat lists only these): not a blocked dialog, and in a group the
    /// rights to write and to attach (an app needs MEDIA, as a photo does).
    public func canSendApp(to chat: Conversation) -> Bool {
        !chat.blocked && (!chat.isGroup || (GroupRights.has(chat.rights, GroupRights.send) && GroupRights.has(chat.rights, GroupRights.media)))
    }

    /// pairx.share.toChat: a new instance of an app goes to `target` (nil: Saved Messages, made on demand) without
    /// leaving the chat on screen; it goes out like any message, through the outbox.
    public func sendApp(_ app: AppRef, to target: Conversation?) async throws {
        guard appsSupported, AppRef.isID(app.id), app.start.map(AppsHash.isSegment) ?? true, outboxReady else {
            throw ChatError.server(code: 0, message: Strings.Store.appCannotSend)
        }
        if !hasRoomForWords() { throw ChatError.server(code: 0, message: Strings.Store.waitSending) }
        let destination: Conversation
        if let target {
            guard canSendApp(to: target) else { throw ChatError.server(code: 403, message: Strings.Store.noAppsHere) }
            destination = target
        } else if let saved {
            destination = saved
        } else {
            guard connected else { throw ChatError.server(code: 0, message: Strings.Store.waitConnection) }
            destination = taken(try await client.request("create", ["user_id": selfID], as: AppSavedReply.self).conversation)
        }
        queueApp(app, in: destination)
    }

    private func queueApp(_ app: AppRef, in chat: Conversation) {
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: chat.id, conversation_name: chat.name, is_saved: chat.is_saved,
                                  text: app.name, displayText: "🧩 " + app.name, status: .sending)
        item.app = app
        if chat.isShared { item.shared = true }
        Task { [weak self] in await self?.transmitKeepingDraft(item) }
    }

    /// chat.members: a page of the people of `conversation` as this device knows them —
    /// their Pairx account and the name the chat shows. Names stay on the device; only accounts go to the apps service,
    /// to learn the members' IDs in the app. A group pages through the server; a dialog and Saved Messages are one page.
    public func appMembers(_ conversation: String, cursor: String?) async throws -> AppChatMembers {
        guard let chat = conversations.first(where: { $0.id == conversation }) ?? (selected?.id == conversation ? selected : nil) else {
            throw ChatError.server(code: 404, message: Strings.Error.chatUnavailable)
        }
        if chat.isGroup {
            let page = try await groupMembers(conversation, cursor: cursor)
            return AppChatMembers(members: page.members.map { member in
                AppChatMember(account: member.mobile_account_id ?? (demo != nil ? "demo-chat-" + member.id : nil), name: member.name, isSelf: member.id == selfID)
            }, cursor: page.next_cursor?.isEmpty == false ? page.next_cursor : nil)
        }
        guard cursor == nil else { return AppChatMembers(members: [], cursor: nil) }
        var people = [AppChatMember(account: account, name: "", isSelf: true)]
        if !chat.is_saved, chat.peer_id != selfID {
            people.append(AppChatMember(account: chat.mobile_account_id ?? (demo != nil ? "demo-chat-" + chat.peer_id : nil), name: chat.name, isSelf: false))
        }
        return AppChatMembers(members: people, cursor: nil)
    }

    /// An app for a group's video chat: a new instance goes to the group now, not
    /// through the outbox, because the video chat needs its message to point to. The message as the server wrote it.
    public func sendAppNow(_ app: AppRef, to chat: Conversation) async throws -> Message {
        guard appsSupported, AppRef.isID(app.id) else { throw ChatError.server(code: 0, message: Strings.Store.appCannotSend) }
        guard canSendApp(to: chat) else { throw ChatError.server(code: 403, message: Strings.Store.noAppsHere) }
        guard connected else { throw ChatError.server(code: 0, message: Strings.Store.waitConnection) }
        await groupSettled(chat.id)
        let params: [String: Any] = ["conversation_id": chat.id, "text": "", "client_message_id": ChatIDs.messageKey(), "app": ["id": app.id]]
        let message = try await keepingDrafts(of: [chat.id]) { try await client.request("send", params, as: AppSentReply.self).message }
        _ = received(message)
        return message
    }

    /// A five-minute token for the app of `messageID`, for the apps service. The demonstration gets a stand-in,
    /// `demo:<message>:<app>`, that its own apps backend reads; `appID` names the app when the message is not on screen (a
    /// video chat's app from another chat).
    public func appContext(_ messageID: String, appID: String? = nil) async throws -> (token: String, expiresAt: Double) {
        if demo != nil {
            guard let app = messages.first(where: { $0.id == messageID })?.app?.id ?? appID else { throw ChatError.server(code: 404, message: Strings.Store.appNotFound) }
            return ("demo:\(messageID):\(app)", Date().timeIntervalSince1970 + 300)
        }
        guard connected else { throw ChatError.server(code: 0, message: Strings.Store.waitConnection) }
        let reply = try await client.request("app_context", ["message_id": messageID], as: AppContextReply.self)
        return (reply.token, reply.expires_at)
    }

    /// The server keeps apps' live cards; the demonstration has them too.
    public var appCardsSupported: Bool { client.supports("app_cards") || demo != nil }

    /// card.set of the app open on `messageID`: the line under its name and whose turn it is — `turn` are people by their
    /// IDs in the app, `others` everyone in the chat but me. The members read the message again, this device too, and see
    /// it. Without a line and a turn the card goes.
    public func setAppCard(_ messageID: String, text: String?, turn: [String], others: Bool) async throws {
        guard appCardsSupported else { throw ChatError.server(code: 400, message: Strings.Store.cardsUnsupported) }
        guard connected || demo != nil else { throw ChatError.server(code: 0, message: Strings.Store.waitConnection) }
        var params: [String: Any] = ["message_id": messageID]
        if let text { params["text"] = text }
        if !turn.isEmpty { params["turn"] = turn }
        if others { params["turn_others"] = true }
        _ = try await client.request("app_card", params, as: EmptyPayload.self)
    }

    /// The server says who is in the apps of a chat (`app_present`); the demonstration does too.
    public var appPresentSupported: Bool { client.supports("app_present") || demo != nil }

    /// Who is in the apps of the open chat now: asked when it
    /// opens and when the connection comes back, kept current by the server's frames between.
    func syncAppPresent() {
        guard let chat = selected, appPresentSupported, connected || demo != nil else { return }
        let run = runID
        Task { [weak self] in
            guard let reply = try? await self?.client.request("app_present", ["conversation_id": chat.id], as: AppPresentReply.self),
                  let self, run == self.runID, self.selected?.id == chat.id else { return }
            self.appPresent = AppPresence.parse(reply.apps ?? [], conversation: chat.id)
            self.notify()
        }
    }

    /// An app opened (or none, nil): told now and again after a reconnect, since the server forgets it with the last
    /// socket («в приложении «…»»).
    public func appOpened(_ app: String?) {
        guard openApp != app else { return }
        openApp = app
        tellActivity()
    }

    func tellActivity() {
        guard demo == nil, connected, client.supports("app_activity") else { return }
        let params: [String: Any] = openApp.map { ["app_id": $0] } ?? [:]
        Task { [weak self] in _ = try? await self?.client.request("activity_set", params, as: EmptyPayload.self) }
    }
}

/// One person of a chat as the device knows them (`ChatStore.appMembers`): the Pairx account (nil when they have none, and
/// then no ID in apps) and the chat's name for them; the reader's own name is the caller's to fill in.
public struct AppChatMember: Equatable, Sendable {
    public var account: String?
    public var name: String
    public var isSelf: Bool
    public init(account: String?, name: String, isSelf: Bool) { self.account = account; self.name = name; self.isSelf = isSelf }
}

public struct AppChatMembers: Equatable, Sendable {
    public var members: [AppChatMember]
    /// The next page's cursor; nil on the last page.
    public var cursor: String?
    public init(members: [AppChatMember], cursor: String?) { self.members = members; self.cursor = cursor }
}
