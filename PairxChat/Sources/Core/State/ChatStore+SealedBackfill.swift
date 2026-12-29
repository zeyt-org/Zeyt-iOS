import Foundation

/// How far the history of protected chats is on this device, for «Поиск по защищённым чатам» in the settings.
public struct SealedBackfillProgress: Equatable, Sendable {
    /// Protected chats whose whole history is kept here, of all the protected chats.
    public var done: Int
    public var total: Int
    public var paused: Bool
    public var running: Bool
}

/// The history of protected chats on the device. The search of a protected chat
/// runs here, so it finds only what this device has opened; the app therefore reads the older history of each
/// protected chat in the background — page by page, opening every block and giving it to the archive — until the
/// place where protection began. Quietly: one page at a time with a pause between, only while the app allows it
/// (Wi-Fi), and the person can switch it off.
extension ChatStore {
    private static let pausedKey = "zeyt.e2ee.backfill.paused"
    /// A page, then this long before the next: the chat on screen is never slowed by it.
    static let backfillPause: UInt64 = 400_000_000

    public var sealedBackfill: SealedBackfillProgress {
        let chats = conversations.filter { $0.isProtected && !$0.isSection }
        return SealedBackfillProgress(done: chats.filter { sealedBackfillDone.contains($0.id) }.count, total: chats.count,
                                      paused: sealedBackfillPaused, running: sealedBackfillRunning)
    }
    public var sealedBackfillPaused: Bool { UserDefaults.standard.bool(forKey: Self.pausedKey) }
    public func setSealedBackfillPaused(_ paused: Bool) {
        UserDefaults.standard.set(paused, forKey: Self.pausedKey)
        if !paused { sealedBackfillKick() }
        notify()
    }

    private struct Mark: Codable {
        var cursor: String?
        var done: Bool
    }
    private nonisolated static func note(_ conversation: String) -> String { "backfill:" + conversation }

    /// Starts the reading if nothing stops it: called when the keys or the connection come, and when the chats do.
    func sealedBackfillKick() {
        guard backfillOnline, !sealedBackfillRunning, !sealedBackfillPaused, sealedBackfillAllowed?() ?? true,
              let chats = sealedChats, let archive = sealedArchive else { return }
        let run = runID
        sealedBackfillRunning = true
        Task { [weak self] in
            defer { Task { @MainActor [weak self] in self?.sealedBackfillRunning = false; self?.notify() } }
            while let self, let next = await self.backfillNext(archive), self.backfillMay(run, archive) {
                let finished = await self.backfillPage(next.conversation, mark: next.mark, chats: chats, archive: archive, run: run)
                guard finished != nil else { return }
                try? await Task.sleep(nanoseconds: Self.backfillPause)
            }
        }
    }

    private var backfillOnline: Bool { connected || sealedBackfillFetch != nil }

    private func backfillMay(_ run: Int, _ archive: SealedArchive) -> Bool {
        runID == run && backfillOnline && sealedChats != nil && sealedArchive === archive && !sealedBackfillPaused && (sealedBackfillAllowed?() ?? true)
    }

    /// The next protected chat whose history is not all here, with where its reading stopped.
    private func backfillNext(_ archive: SealedArchive) async -> (conversation: Conversation, mark: Mark)? {
        for chat in conversations where chat.isProtected && !chat.isSection && !sealedBackfillDone.contains(chat.id) {
            let id = chat.id
            let mark = await Task.detached { archive.note(Self.note(id)).flatMap { try? JSONDecoder().decode(Mark.self, from: $0) } }.value ?? Mark(cursor: nil, done: false)
            if mark.done { sealedBackfillDone.insert(id); continue }
            return (chat, mark)
        }
        notify()
        return nil
    }

    /// Reads one page of the chat's history and keeps what it opens. nil: stopped (the connection, the keys or the
    /// person's word); otherwise whether the chat is read through.
    private func backfillPage(_ conversation: Conversation, mark: Mark, chats: SealedChats, archive: SealedArchive, run: Int) async -> Bool? {
        var params: [String: Any] = ["conversation_id": conversation.id]
        if let cursor = mark.cursor, !cursor.isEmpty { params["cursor"] = cursor }
        let fetched = sealedBackfillFetch != nil ? try? await sealedBackfillFetch?(params) : try? await client.request("messages", params, as: MessagePage.self)
        guard let page = fetched, backfillMay(run, archive) else { return nil }
        guard let peer = sealedPeerOf(conversation), let chat = Int64(conversation.id) else { sealedBackfillDone.insert(conversation.id); return true }
        let mine = account, me = selfID
        for message in page.messages {
            guard let block = message.sealed, !message.id.isEmpty, let group = Data(base64Encoded: block.group_id), let bytes = Data(base64Encoded: block.block) else { continue }
            let entry = block.entry_id
            if await Task.detached(operation: { archive.content(conversation: message.conversation_id, id: message.id, entry: entry, sender: message.sender_id) != nil }).value { continue }
            let author = peer == SealedChats.groupChat ? sealedAuthor(message.sender_id, message.sender_account_id, peer) : message.sender_id == me ? mine : (peer ?? mine)
            // A block that does not open — not its author's, or its keys are not here yet — is simply not kept: the
            // chat shows it as it does, and the search does not find what nobody could read.
            guard let opened = try? await chats.open(.message, conversation: chat, group: group, peer: peer, entry: Data(entry.utf8), author: author,
                                                     recordedAt: UInt64(max(0, message.created_at)), block: bytes, at: sealedPlace(message, in: conversation)),
                  let content = try? SealedContent(decoding: opened.content) else { continue }
            if await Self.sealedSettled(content, ended: opened.ended, message, archive).kept { continue }
            await Task.detached { try? archive.keep(message, content: content) }.value
            guard backfillMay(run, archive) else { return nil }
        }
        // Read through at the chat's beginning, or at the place where protection began: what is older is the
        // server's to search.
        let since = conversation.e2ee_since ?? "0"
        let reachedOpen = page.messages.contains { !ChatIDs.before(since, $0.id) }
        let done = (page.next_cursor ?? "").isEmpty || reachedOpen || page.messages.isEmpty
        let next = Mark(cursor: done ? nil : page.next_cursor, done: done)
        let id = conversation.id
        await Task.detached { archive.setNote(Self.note(id), try? JSONEncoder().encode(next)) }.value
        if done { sealedBackfillDone.insert(id) }
        notify()
        return done
    }
}
