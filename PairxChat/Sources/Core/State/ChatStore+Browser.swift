import Foundation

/// Sending links, quotes, and downloaded files from the built-in browser to any chat or Saved Messages («Заметки») without opening it.
extension ChatStore {
    /// Whether a text message from the browser may be sent to `chat`: not a blocked dialog, and in a group the right to write.
    public func canSendBrowserMessage(to chat: Conversation) -> Bool {
        !chat.blocked && (!chat.isGroup || GroupRights.has(chat.rights, GroupRights.send))
    }

    /// Whether a Watch Together room may be started in `chat`: with people, not in Saved Messages and not with a bot.
    public func canWatchTogether(in chat: Conversation) -> Bool {
        !chat.is_saved && !chat.isBot && canSendBrowserMessage(to: chat)
    }

    /// Whether a downloaded file from the browser may be sent to `chat`: write + media rights in groups.
    public func canSendBrowserMedia(to chat: Conversation) -> Bool {
        !chat.blocked && (!chat.isGroup || (GroupRights.has(chat.rights, GroupRights.send) && GroupRights.has(chat.rights, GroupRights.media)))
    }

    /// Sends `text` (optionally with formatting `entities` such as `blockquote` and an optional `replyToID`
    /// referencing the originating message in `target`) to `target` (`nil`: Saved Messages, created on demand),
    /// keeping the current chat and its composer draft intact.
    public func sendBrowserMessage(
        _ text: String,
        entities: [TextEntity] = [],
        replyToID: String? = nil,
        to target: Conversation?
    ) async throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, outboxReady else {
            throw ChatError.server(code: 0, message: Strings.Browser.sendFailed)
        }
        let destination = try await resolveBrowserDestination(target, requiresMedia: false)
        var item = PendingMessage(
            key: ChatIDs.messageKey(),
            conversation: destination.id,
            conversation_name: destination.name,
            is_saved: destination.is_saved,
            text: trimmed,
            reply_to_id: (replyToID?.isEmpty == false && target != nil) ? replyToID : nil,
            status: .sending,
            entities: TextEntity.trimmed(entities, in: trimmed)
        )
        if destination.isShared { item.shared = true }
        Task { [weak self] in await self?.transmitKeepingDraft(item) }
    }

    /// Inserts browser text (such as a clean link or quote) into `conversationID`'s composer draft,
    /// optionally attaching `replyToID` if that message is loaded in the conversation.
    public func insertBrowserDraft(_ text: String, replyToID: String? = nil, in conversationID: String) {
        let snippet = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !snippet.isEmpty else { return }
        if selected?.id != conversationID {
            openConversation(id: conversationID)
        }
        let existing = (drafts[conversationID] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let merged = existing.isEmpty ? snippet : (existing.contains(snippet) ? existing : existing + "\n" + snippet)
        drafts[conversationID] = merged
        draftRevision += 1
        draftChanged(conversationID)
        if selected?.id == conversationID {
            composeLink(merged)
            if let replyToID, !replyToID.isEmpty, let msg = visible(replyToID) {
                reply = msg
                editing = nil
            }
        }
        notify()
    }

    /// Opens `conversationID` and, when `messageID` is provided, jumps to and highlights that exact message.
    public func openConversationAndJump(conversationID: String, messageID: String?) {
        openConversation(id: conversationID)
        guard let messageID, !messageID.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            var waited = 0
            while (self.selected?.id != conversationID || self.loading) && waited < 40 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                waited += 1
            }
            guard self.selected?.id == conversationID else { return }
            try? await self.jumpTo(messageID)
        }
    }

    /// Sends a downloaded file (`data`, `name`) to `target` (`nil`: Saved Messages) without disturbing the open chat draft.
    public func sendBrowserFile(name: String, data: Data, to target: Conversation?) async throws {
        guard outboxReady else {
            throw ChatError.server(code: 0, message: Strings.Browser.sendFailed)
        }
        guard !data.isEmpty, data.count <= MediaLimits.mediaBytes else {
            throw ChatError.server(code: 0, message: Strings.Attach.tooLarge)
        }
        let safeName: String
        do { safeName = try MediaValidation.safeMediaName(name) }
        catch { throw ChatError.server(code: 0, message: Strings.Attach.badName) }

        let destination = try await resolveBrowserDestination(target, requiresMedia: true)
        var item = PendingMessage(
            key: ChatIDs.messageKey(),
            conversation: destination.id,
            conversation_name: destination.name,
            is_saved: destination.is_saved,
            text: "",
            status: .sending
        )
        item.media = MediaDraft(id: item.key, kind: .file, name: safeName, size: Int64(data.count), bytes: data)
        if destination.isShared { item.shared = true }
        Task { [weak self] in await self?.transmitKeepingDraft(item) }
    }

    /// Sends a JPEG photo saved from a web page to `target` (`nil`: Saved Messages) without disturbing the open chat draft.
    public func sendBrowserPhoto(jpegData: Data, to target: Conversation?) async throws {
        guard outboxReady else {
            throw ChatError.server(code: 0, message: Strings.Browser.sendFailed)
        }
        guard MediaValidation.isJPEG(jpegData), jpegData.count <= MediaLimits.photoBytes else {
            throw ChatError.server(code: 0, message: Strings.Attach.tooLarge)
        }
        let destination = try await resolveBrowserDestination(target, requiresMedia: true)
        var item = PendingMessage(
            key: ChatIDs.messageKey(),
            conversation: destination.id,
            conversation_name: destination.name,
            is_saved: destination.is_saved,
            text: "",
            status: .sending
        )
        item.photo = PhotoDraft(id: item.key, image: jpegData.base64EncodedString())
        if destination.isShared { item.shared = true }
        Task { [weak self] in await self?.transmitKeepingDraft(item) }
    }

    private func resolveBrowserDestination(_ target: Conversation?, requiresMedia: Bool) async throws -> Conversation {
        if !(requiresMedia ? hasRoomForFiles() : hasRoomForWords()) {
            throw ChatError.server(code: 0, message: Strings.Store.waitSending)
        }
        if let target {
            let allowed = requiresMedia ? canSendBrowserMedia(to: target) : canSendBrowserMessage(to: target)
            guard allowed else {
                throw ChatError.server(code: 403, message: Strings.Browser.sendFailed)
            }
            return target
        }
        if let saved { return saved }
        guard connected else {
            throw ChatError.server(code: 0, message: Strings.Store.waitConnection)
        }
        return taken(try await client.request("create", ["user_id": selfID], as: BrowserSavedReply.self).conversation)
    }
}

private struct BrowserSavedReply: Decodable { let conversation: Conversation }
