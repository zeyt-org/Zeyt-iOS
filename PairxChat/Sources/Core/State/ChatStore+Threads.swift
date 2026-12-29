import Foundation

// Threads of a community's chats, as Discord's: a message of a text chat becomes the
// root of a thread with a title. A thread opens over its chat on the same screen: the chat stays selected and the history,
// the sends (their queue and repeats), the read mark and the composer take the thread's root. Its messages come with the
// chat's events, and the store files each by its `thread_id`: into the open thread, or onto its root's counter.

private struct ThreadsReply: Decodable { let threads: [ThreadInfo]; let messages: [Message]? }

/// The thread open over its chat, and what the chat had before it opened.
struct OpenThread {
    var info: ThreadInfo
    /// The chat's draft, kept aside while the thread has the composer; thread drafts stay on the device.
    var chatDraft: String?
}

/// What the store keeps of threads.
@MainActor final class ThreadState {
    var open: OpenThread?
    /// What was typed in each thread or post's comments and not sent, by its root, while the app runs: a sheet swiped
    /// away by mistake gives the words back when it opens again.
    var drafts: [String: String] = [:]
    init() {}
}

extension ChatStore {
    /// The server has threads and this app shows them; not through the shared core, which does not file them yet.
    public var threadsSupported: Bool { client.supports("threads") || demo != nil }
    /// The thread open over its chat, as last read.
    public var openThread: ThreadInfo? { threadState.open?.info }
    /// The root's id of the open thread: the scope of the history, the sends and the read mark.
    var threadRoot: String? { threadState.open?.info.root_id }

    /// A community's text chat, where the reader may start a thread from a message.
    public func canStartThread(_ conversation: Conversation? = nil) -> Bool {
        guard let chat = conversation ?? selected, threadsSupported, threadRoot == nil, chat.isSection, chat.sectionKind == "text", sectionBar(chat) == nil else { return false }
        return SpaceRights.has(chat.rights, SpaceRights.threadCreate)
    }
    /// The reader may write in the open thread: their right to write in threads, and a closed one only for who keeps order.
    public var mayWriteInThread: Bool {
        guard let thread = openThread, let chat = selected else { return true }
        if thread.locked && !SpaceRights.has(chat.rights, SpaceRights.deleteMessages) { return false }
        // Timed out, one only reads. Rules not accepted yet are said by the field itself.
        if case .timeout = sectionBar(chat) { return false }
        return SpaceRights.has(chat.rights, SpaceRights.threadSend)
    }
    /// Renames, archives and its time: its maker and those who keep order; closing: only they.
    public func managesThread(_ thread: ThreadInfo) -> Bool {
        thread.created_by == selfID || SpaceRights.has(selected?.rights ?? 0, SpaceRights.deleteMessages)
    }
    /// It may be changed by me now: not while I am timed out. Following it is mine to change always.
    public func canEditThread(_ thread: ThreadInfo) -> Bool {
        if case .timeout = sectionBar() { return false }
        return managesThread(thread)
    }
    public var keepsOrderInChat: Bool { SpaceRights.has(selected?.rights ?? 0, SpaceRights.deleteMessages) }

    /// A thread from a message of the open chat; it opens at once, as in Discord.
    @discardableResult
    public func createThread(root: String, title: String, archiveAfter: Int = ThreadInfo.day) async throws -> ThreadInfo {
        guard let chat = selected, chat.isSection else { throw ChatError.server(code: 0, message: Strings.Thread.onlyInCommunity) }
        if let bar = sectionBar(chat) { throw ChatError.server(code: 403, message: Self.words(bar)) }
        let made = try await client.request("thread_create", ["conversation_id": chat.id, "message_id": root,
                                                              "title": title.trimmingCharacters(in: .whitespacesAndNewlines), "archive_after": archiveAfter],
                                            as: ThreadInfo.self)
        keepThread(made)
        if selected?.id == chat.id { openThread(made) }
        return made
    }

    /// Opens a thread of the open chat over it.
    public func openThread(_ given: ThreadInfo) {
        let info = readHere(given)
        guard let chat = selected, chat.id == info.conversation_id, threadsSupported else { return }
        intentRevision += 1
        if let current = threadState.open { if current.info.root_id == info.root_id { return } } else {
            flushDraft(chat.id)
            threadState.open = OpenThread(info: info, chatDraft: drafts[chat.id])
        }
        threadState.open?.info = info
        drafts[chat.id] = threadState.drafts[info.root_id] ?? ""
        draftRevision += 1
        stopTyping()
        reply = nil; editing = nil; editText = ""; highlight = ""; jumpReturn = false
        messageSearch = false; searchQuery = ""; searchResults = []
        let kept = channelKept(chat.id, thread: info.root_id)
        let reach = history.marks.mark(ReadingMarks.scope(conversation: chat.id, thread: info.root_id))?.message
        // Never seen, or left further back than is kept, it begins with the message it is about, there in the chat already;
        // the rest is loading.
        let root = messages.filter { $0.id == info.root_id }
        messages = Self.beyond(kept, reach) ? [] : kept; cursor = ""; restartHistory()
        loading = messages.isEmpty && connected
        if messages.isEmpty { messages = root }
        reachTarget = reach
        // With unread replies it opens at the first of them, as a chat does, by the thread's own mark; the root is no reply.
        readingBottom = info.unread_count == 0
        openedUnreadCount = info.unread_count
        openedReadMark = info.unread_count > 0 ? info.read_message_id ?? info.root_id : nil
        historyFresh = false; openedWhole = false
        mentionQueue = []
        onRead?(["\(chat.id)/\(info.root_id)"])
        sync?.opened()
        refresh()
        notify()
    }

    /// The thread of a message of the open chat, by the message alone: a push or a banner names no more. What is kept of the channel
    /// knows it already, as a rule; otherwise the message is read.
    func openThread(root: String) {
        guard let chat = selected, chat.isSection else { return }
        let intent = intentRevision, known = messages.first { $0.id == root } ?? channelKept(chat.id).first { $0.id == root }
        Task { [weak self] in
            guard let self else { return }
            var post = known
            do { post = try await self.message(root, in: chat.id) ?? known } catch {
                guard known?.thread != nil else {
                    if self.selected?.id == chat.id, self.intentRevision == intent { self.setError((error as? ChatError)?.message ?? Strings.Store.openMessageFailed) }
                    return
                }
            }
            guard self.selected?.id == chat.id, self.intentRevision == intent else { return }
            if post?.thread == nil, known?.thread != nil { post = known }
            guard let post, post.thread != nil || chat.sectionKind == "feed" else { self.setError(Strings.Store.openMessageFailed); return }
            if chat.sectionKind == "feed" { self.openComments(post) } else if let thread = post.thread { self.openThread(thread) }
        }
    }
    /// One message as it is now; nil when it is gone.
    func message(_ id: String, in conversation: String, thread: String? = nil) async throws -> Message? {
        var params: [String: Any] = ["conversation_id": conversation, "message_id": id]
        if let thread { params["thread_id"] = thread }
        return try await client.request("messages", params, as: MessagePage.self).messages.first { $0.id == id }
    }

    /// The thread as it was read here, when the server has not told that yet.
    private func readHere(_ info: ThreadInfo) -> ThreadInfo {
        guard let mark = (sync ?? retiredSync)?.readHere(info.conversation_id, thread: info.root_id),
              info.read_message_id.map({ ChatIDs.before($0, mark) }) ?? true else { return info }
        var info = info
        info.read_message_id = mark
        if let last = info.last_message_id, !ChatIDs.before(mark, last) { info.unread_count = 0 }
        return info
    }

    /// A post's comments in announcements: its thread, opened even before the first
    /// comment, which makes it on the server.
    public func openComments(_ post: Message) {
        openThread(post.thread ?? ThreadInfo(conversation_id: post.conversation_id, root_id: post.id, title: ThreadInfo.comments,
                                             created_by: post.sender_id, archive_after: 604800, following: false))
    }
    /// The open chat is announcements whose posts take comments.
    public var commentsOpen: Bool {
        guard let chat = selected, chat.isSection, chat.sectionKind == "feed", threadsSupported, let spaceID = chat.space_id else { return false }
        return space(spaceID)?.section(chat.id)?.comments ?? true
    }

    /// The server takes `section_notify`: it came with threads (stage 4 of).
    public var sectionNotifySupported: Bool { client.supports("threads") || demo != nil }
    /// How I hear one chat of a community: `all`, `mentions`, `none`, or nil for as the community says.
    public func setSectionNotify(space spaceID: String, section: String, _ notify: String?) {
        var params: [String: Any] = ["conversation_id": section]
        if let notify { params["notify"] = notify }
        Task { [weak self, params] in
            guard let self else { return }
            do {
                try await self.changeSpace(spaceID, "notify:" + section, "section_notify", params) { space in
                    if let index = space.sections.firstIndex(where: { $0.id == section }) { space.sections[index].notify = notify }
                }
            } catch { self.setError((error as? ChatError)?.message ?? Strings.Thread.notificationsFailed) }
        }
    }

    /// Back from the thread to its chat, with the chat's own draft and history.
    @discardableResult
    func closeThread() -> Bool {
        guard let thread = threadState.open, let chat = selected else { return false }
        threadState.open = nil
        let typed = drafts[chat.id] ?? ""
        threadState.drafts[thread.info.root_id] = typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : typed
        drafts[chat.id] = thread.chatDraft ?? ""
        draftRevision += 1
        open(chat)
        // The kept channel may hold the thread as it was before it was read.
        if let read = thread.info.read_message_id {
            changeRow(thread.info.root_id) { if let mark = $0.thread?.read_message_id, !ChatIDs.before(mark, read) { return }; $0.thread = thread.info }
        }
        return true
    }

    /// The threads of the open chat, going on or archived, with their roots.
    public func threads(archived: Bool = false) async throws -> (threads: [ThreadInfo], roots: [Message]) {
        guard let chat = selected else { return ([], []) }
        let reply = try await client.request("threads", ["conversation_id": chat.id, "archived": archived], as: ThreadsReply.self)
        return (reply.threads, reply.messages ?? [])
    }

    /// A change of a thread (its title, archive time, archive, closing, my following): what comes back is shown at once.
    @discardableResult
    public func editThread(_ thread: ThreadInfo, title: String? = nil, archiveAfter: Int? = nil, archived: Bool? = nil, locked: Bool? = nil,
                           following: Bool? = nil) async throws -> ThreadInfo {
        if case .timeout(let until) = sectionBar(), title != nil || archiveAfter != nil || archived != nil || locked != nil {
            throw ChatError.server(code: 403, message: Self.words(.timeout(until: until)))
        }
        var params: [String: Any] = ["conversation_id": thread.conversation_id, "root_id": thread.root_id]
        if let title { params["title"] = title.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let archiveAfter { params["archive_after"] = archiveAfter }
        if let archived { params["archived"] = archived }
        if let locked { params["locked"] = locked }
        if let following { params["following"] = following }
        let edited = try await client.request("thread_edit", params, as: ThreadInfo.self)
        keepThread(edited)
        return edited
    }

    /// A change the screen asks for, by its word: `follow`, `unfollow`, `archive`, `unarchive`, `lock`, `unlock`, `title`
    /// (`value`), `archive_after` (`value`, seconds). A failure is told as any other.
    public func changeThread(_ thread: ThreadInfo, _ change: String, value: String = "") {
        Task { [weak self] in
            guard let self else { return }
            do {
                switch change {
                case "follow", "unfollow": try await self.editThread(thread, following: change == "follow")
                case "archive", "unarchive": try await self.editThread(thread, archived: change == "archive")
                case "lock", "unlock": try await self.editThread(thread, locked: change == "lock")
                case "title": try await self.editThread(thread, title: value)
                case "archive_after": if let seconds = Int(value) { try await self.editThread(thread, archiveAfter: seconds) }
                default: break
                }
            } catch { self.setError((error as? ChatError)?.message ?? Strings.Thread.changeFailed) }
        }
    }
    /// «Создать ветку» from the screen: it opens once made; a failure is told as any other.
    public func startThread(root: String, title: String) {
        Task { [weak self] in
            guard let self else { return }
            do { try await self.createThread(root: root, title: title) }
            catch { self.setError((error as? ChatError)?.message ?? Strings.Thread.createFailed) }
        }
    }

    /// The open thread was read up to `message` (ChatSync): its counter, here and on its root.
    public func threadRead(_ thread: ThreadInfo) {
        keepThread(thread)
        if thread.unread_count == 0 { onRead?(["\(thread.conversation_id)/\(thread.root_id)"]) }
    }

    /// A thread as the server gives it: the open one and its root in the loaded history follow.
    func keepThread(_ info: ThreadInfo) {
        if threadState.open?.info.root_id == info.root_id { threadState.open?.info = info }
        changeRows { m in
            guard m.id == info.root_id else { return m }
            var copy = m; copy.thread = info; return copy
        }
        notify()
    }

    /// A message of the open chat's thread arrived: into the open thread, or onto its root's counter in the chat's history.
    /// False for a message of the chat itself.
    func threadReceived(_ message: Message) -> Bool {
        guard let root = message.thread_id else { return threadRoot != nil && message.id != threadRoot }
        guard threadRoot != root else { return false }
        let mine = message.sender_id == selfID
        changeRows { m in
            guard m.id == root, var thread = m.thread else { return m }
            thread.message_count += 1; thread.last_message_id = message.id; thread.last_at = message.created_at; thread.archived = false
            if mine { thread.following = true; thread.read_message_id = message.id } else if thread.following { thread.unread_count += 1 }
            var copy = m; copy.thread = thread; return copy
        }
        if mine, let key = message.client_message_id { confirm(keys: [key]) }
        notify()
        return true
    }
}
