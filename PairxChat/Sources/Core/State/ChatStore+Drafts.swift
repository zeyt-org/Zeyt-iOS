import Foundation

private struct DraftSaved: Decodable { let draft_at: Double? }

/// A chat's draft on every device. What I start writing here goes to
/// the server once typing pauses, or at once when I leave the chat; a draft changed on another device comes with the
/// list, into a chat that is not open or into an empty field. My own edits not yet on the server always win, and of two
/// changes the server's newer one does; a message sent clears the draft everywhere. Port of ChatStoreDrafts.kt.
extension ChatStore {
    /// How long typing pauses before a draft goes to the server.
    static let draftPause: TimeInterval = 1.5

    public var cloudDraftsSupported: Bool { client.supports("cloud_drafts") || demo != nil }

    /// What is being written in the chat itself: while a thread is open over it, `drafts` has the thread's words there
    /// (ChatStore+Threads.swift), which are not for the server, and the chat's wait aside.
    func chatDraft(_ id: String) -> String { threadOver(id) ? threadState.open?.chatDraft ?? "" : drafts[id] ?? "" }
    func setChatDraft(_ id: String, _ text: String) { if threadOver(id) { threadState.open?.chatDraft = text } else { drafts[id] = text } }
    private func threadOver(_ id: String) -> Bool { threadState.open?.info.conversation_id == id }
    /// All of them, as the device keeps them.
    var chatDrafts: [String: String] {
        guard let id = threadState.open?.info.conversation_id else { return drafts }
        var own = drafts; own[id] = chatDraft(id); return own
    }

    /// A draft changed here: it goes to the server once typing pauses.
    func draftChanged(_ id: String, inChat: Bool = false) {
        // What I write in a thread stays here: the chat's draft on the server is the chat's own. Without a connection
        // nothing says what the server supports: it is noted all the same, and asked when it goes (`uploadDraft`).
        guard inChat || threadRoot == nil else { return }
        draftsDirty.insert(id); draftsSealedAway.remove(id)
        debounced("draft-\(id)", Self.draftPause) { [weak self] in await self?.uploadDraft(id) }
    }

    /// Sends a chat's draft now, when its chat is left.
    func flushDraft(_ id: String) {
        guard draftsDirty.contains(id) else { return }
        debounced("draft-\(id)", 0) { [weak self] in await self?.uploadDraft(id) }
    }

    private func uploadDraft(_ id: String) async {
        guard draftsDirty.contains(id), draftsHeld[id] == nil, !draftsSealedAway.contains(id) else { return }
        let text = chatDraft(id)
        guard connected, cloudDraftsSupported else { return }
        // A failure of the connection keeps it waiting: the next edit, a list or leaving the chat sends it again. A refusal
        // (a chat gone or hidden, a draft too long) is final: sending it again would be refused again.
        let reply: DraftSaved
        do {
            // In a protected chat the draft goes sealed by the account's own group, or — empty — is cleared (ChatStore+Sealed.swift).
            let params = try await sealedDraft(id, text) ?? ["conversation_id": id, "text": text]
            reply = try await client.request("save_draft", params, as: DraftSaved.self)
        }
        catch {
            if let code = (error as? ChatError)?.code, (400..<500).contains(code), code != 429 { draftsDirty.remove(id); notify() }
            return
        }
        if chatDraft(id) == text { draftsDirty.remove(id) }
        if let at = reply.draft_at { draftsAt[id] = max(at, draftsAt[id] ?? 0) }
        // Kept on the device with the draft itself (`saveHistory`).
        notify()
    }

    /// The list's drafts: a change newer than any this device knows replaces the draft here, unless this device has edits
    /// not yet sent or the chat is open with words in its field. Edits not yet sent go out with the list.
    func mergeDrafts(_ items: [Conversation]) {
        guard cloudDraftsSupported else { return }
        for c in items where draftsHeld[c.id] == nil {
            // A protected chat's draft is a block: it is opened first and merged then (ChatStore+Sealed.swift).
            if let block = c.draft_sealed { openSealedDraft(c, block); continue }
            guard let at = c.draft_at, !draftsDirty.contains(c.id), at > (draftsAt[c.id] ?? 0) else { continue }
            draftsAt[c.id] = at
            let text = c.draft ?? "", mine = chatDraft(c.id)
            if mine == text || (selected?.id == c.id && !mine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { continue }
            setChatDraft(c.id, text)
        }
        for id in draftsDirty { flushDraft(id) }
    }

    // MARK: Sent from elsewhere

    /// The server clears a chat's draft with every message sent there, whatever
    /// sent it. A message that does not come from the chat's own field — a forward, a reply from a notification or to a
    /// story, an app, a share — is not what was being written there: while it goes, the chat's draft neither goes to the
    /// server nor comes from it, and afterwards it is saved there again.
    func holdDraft(_ chat: String) { draftsHeld[chat, default: 0] += 1 }

    /// Lets the chat's draft go once none of `keys` is on its way any more (a refused one is not).
    func releaseDraft(_ chat: String, after keys: Set<String> = []) {
        let mount = mountRevision
        Task { [weak self] in
            while let self, self.mountRevision == mount,
                  self.pending.contains(where: { keys.contains($0.key) && $0.status != .failed }) || self.awaitingTurn.contains(where: { keys.contains($0.key) }) {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            guard let self, self.mountRevision == mount else { return }
            let holds = (self.draftsHeld[chat] ?? 1) - 1
            self.draftsHeld[chat] = holds > 0 ? holds : nil
            guard holds <= 0, self.cloudDraftsSupported else { return }
            if !self.chatDraft(chat).isEmpty { self.draftsDirty.insert(chat) }
            self.flushDraft(chat)
        }
    }

    /// One message queued for another chat than the field's: sent with its draft kept.
    /// False when the device could not keep it (`transmit`).
    @discardableResult
    func transmitKeepingDraft(_ item: PendingMessage, onPersist: (() -> Void)? = nil) async -> Bool {
        holdDraft(item.conversation)
        let kept = await transmit(item, onPersist: onPersist)
        releaseDraft(item.conversation, after: [item.key])
        return kept
    }

    /// What the server sends to these chats straight away, not through the queue (a story shared into chats): their
    /// drafts stay as they are.
    public func keepingDrafts<T>(of chats: [String], _ work: () async throws -> T) async rethrows -> T {
        chats.forEach(holdDraft)
        defer { chats.forEach { releaseDraft($0) } }
        return try await work()
    }

    /// Words shared into a chat from inside the app (a lesson of the schedule): what was being written there stays, the
    /// shared words after it, as Android's «Поделиться» puts them.
    public func shareText(_ text: String, to conversation: String) {
        guard !text.isEmpty, conversations.contains(where: { $0.id == conversation }) else { return }
        var before = chatDraft(conversation)
        while let last = before.last, last.isWhitespace { before.removeLast() }
        setChatDraft(conversation, before.isEmpty ? text : before + "\n" + text)
        draftChanged(conversation, inChat: true)
        notify()
    }
}
