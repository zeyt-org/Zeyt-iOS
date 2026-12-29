import Foundation

struct ConversationResponse: Decodable { let conversation: Conversation }
private struct MessageResponse: Decodable { let message: Message }
private struct AlbumResponse: Decodable { let messages: [Message] }
private struct FoldersResponse: Decodable { let folders: [ChatFolder] }
struct UsersResponse: Decodable { let users: [Person] }
private struct HitsResponse: Decodable { let messages: [ChatListHit]; let next_cursor: String? }

// MARK: - Navigation

extension ChatStore {
    public func open(_ conversation: Conversation) {
        intentRevision += 1
        editLeft = nil; dropStepError()
        // Another chat opened from a thread: the thread's chat gets its own draft back (ChatStore+Threads.swift).
        if let thread = threadState.open {
            let typed = drafts[thread.info.conversation_id] ?? ""
            threadState.drafts[thread.info.root_id] = typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : typed
            drafts[thread.info.conversation_id] = thread.chatDraft ?? ""; threadState.open = nil
        }
        createRequest = nil; openingSaved = false; pendingOpen = nil; spacesState.place = nil
        let conversation = slowed(conversation)
        let cached = conversation.isSection ? channelKept(conversation.id) : demo == nil ? history.messages(conversation.id) : []
        stopTyping()
        chosen = conversation
        if keepsHabits, demo == nil { history.habits.opened(conversation.id) }
        // A personal chat on a confirmed device turns protected where the server offers it (ChatStore+Sealed.swift).
        // The list's line knows more than the one a chat was just opened with.
        protectIfOffered(selected ?? conversation)
        // A community's channel shows its messages whole only to the socket that says it is on screen (ChatStore+Spaces.swift).
        watchSection(conversation.isSection ? conversation.id : nil)
        syncPins()
        startPollTicker()
        // With unread messages the screen opens at the first of them, not at the bottom: only what it then shows is
        // read. The message list reports where it is once it has laid out.
        readingBottom = conversation.unread == 0
        openedUnreadCount = conversation.unread
        openedReadMark = conversation.unread > 0 ? conversation.read_id : nil
        historyFresh = false
        messageSearch = false; jumpReturn = false; highlight = ""; reply = nil; editing = nil; editText = ""
        searchQuery = ""; searchResults = []; searchCursor = ""; searchError = ""; searchBusy = false
        // Left scrolled up, the chat returns there (the first unread message is reached by the sync's first page). When
        // that place is older than what the device keeps, the kept messages are not shown first: the chat would open at
        // its bottom and then jump.
        let reach = history.marks.mark(ReadingMarks.scope(conversation: conversation.id, thread: nil))?.message
        let beyondCache = Self.beyond(cached, reach)
        // A protected chat opens with the device's archive: the plain cache has at most what was said before its protection.
        let sealed = conversation.isProtected && sealedArchive != nil
        let first = sealed ? (rows: [], whole: false) : openingRows(cached, whole: keptWhole(conversation.id), of: conversation, reach: reach)
        openedWhole = first.whole && !beyondCache
        wishEdge = nil
        messages = beyondCache ? [] : first.rows; cursor = ""; restartHistory(); pendingJump = nil
        if sealed { sealedShowKept(conversation.id, before: cached) }
        checkPeerKey(conversation.id)
        sealedBringBack([conversation.id])
        refreshGroupLines(conversation.id)
        demoKeys(conversation)
        reachTarget = reach
        loading = messages.isEmpty && connected
        infoOpen = false; closeInfoState()
        mentionQueue = []
        // Opened while the app comes back (a push tapped) and its socket is not up yet: the next run inherits the mark,
        // so the chat's first page is read rather than the previous chat's log caught up.
        (sync ?? retiredSync)?.opened()
        if conversation.isShared { loadGroupDetails() }
        appPresent = [:]; syncAppPresent()
        onRead?([conversation.id])
        refresh()
        notify()
    }
    /// The place the chat was left at is older than all that is kept of it.
    static func beyond(_ kept: [Message], _ reach: String?) -> Bool {
        guard let reach, let first = kept.first?.id else { return false }
        return ChatIDs.before(reach, first)
    }
    /// The message list reports the newest message it has shown; the conversation is read up to it.
    public func seen(upTo message: String) {
        guard attended, selected != nil, ChatIDs.isSnowflake(message), readsInOrder else { return }
        Task { await sync?.seen(upTo: message) }
    }
    /// The message list reports whether its bottom is on screen.
    public func nearBottom(_ value: Bool) {
        guard readingBottom != value else { return }
        readingBottom = value
        if value { Task { await sync?.markRead() } }
    }
    public func open(id: String) { if let conversation = conversations.first(where: { $0.id == id }) { open(conversation) } }

    /// The open chat came from a list kept while the app was away (a push tapped as it comes back): until its history
    /// comes from the server, it opens as the server now counts it — at the first unread message, not at the bottom, and
    /// nothing is marked read in passing. The first list of a pass comes before the chat's page (ChatSync).
    func reanchorUnread(_ items: [Conversation]) {
        guard !historyFresh, !openedWhole, threadRoot == nil, let open = chosen, !open.isSection,
              let fresh = items.first(where: { $0.id == open.id }), fresh.unread != openedUnreadCount else { return }
        openedUnreadCount = fresh.unread
        openedReadMark = fresh.unread > 0 ? fresh.read_id : nil
        readingBottom = fresh.unread == 0
    }
    /// Whether the open chat's first page has to reach further back to its first unread message: a group with hundreds
    /// of new messages opens at the first of them, not at the oldest of the newest page.
    public func wantsOlderForUnread(_ loaded: [Message]) -> Bool {
        // Opened from what is kept, away from its bottom: the page that takes its place reaches as far back, or the messages
        // in view would go and the list would jump. A channel has the page around its place for that (`askPlace`).
        if threadRoot != nil || selected?.isSection != true, !historyFresh, let first = loaded.first?.id, let top = messages.first?.id, ChatIDs.before(top, first) {
            if openedWhole, openedUnreadCount > 0 { return true }
            if let target = reachTarget, ChatIDs.before(target, first), messages.contains(where: { $0.id == target }) { return true }
        }
        return !Self.reachesUnread(loaded, unread: openedUnreadCount, readMark: openedReadMark, selfID: selfID)
    }

    /// A push tap: opens once the conversation is in the list.
    public func openConversation(id: String) {
        guard ChatIDs.isDigits(id) else { return }
        if let conversation = conversations.first(where: { $0.id == id }) { open(conversation); return }
        pendingOpen = id
    }

    /// One step back: overlays first, then search, then the conversation. Returns false when nothing was open.
    @discardableResult public func back() -> Bool {
        if infoOpen { infoOpen = false; closeInfoState(); notify(); return true }
        if !messageSearch, closeThread() { return true }
        intentRevision += 1
        createRequest = nil; openingSaved = false
        if messageSearch {
            messageSearch = false; searchQuery = ""; searchResults = []; searchCursor = ""
            // While the search was open nothing was marked read; what came meanwhile is read now if the bottom is in view.
            Task { await sync?.markRead() }
            notify(); return true
        }
        guard chosen != nil else { return false }
        editLeft = nil; dropStepError()
        stopTyping()
        if let id = chosen?.id { flushDraft(id) }
        highlight = ""; chosen = nil; openedWhole = false; reply = nil; editing = nil; editText = ""; messages = []; cursor = ""; jumpReturn = false
        restartHistory(); pendingJump = nil
        watchSection(nil)
        syncPins()
        pollTicker?.cancel(); pollTicker = nil
        refresh()
        notify()
        return true
    }

    public func openSearch() {
        messageSearch = true; searchQuery = ""; searchResults = []; searchCursor = ""
        notify()
    }

    public func create(person: Person) {
        // A chat with them that is in the list opens as any other: nothing is asked, also without a connection.
        let known = conversations.filter { !$0.isShared && !$0.is_saved && !person.id.isEmpty && $0.peer_id == person.id }
        if let chat = known.first(where: \.isProtected) ?? known.first { open(chat); return }
        guard connected, createRequest == nil else { return }
        let request = UUID(); createRequest = request; openingSaved = true; notify()
        let run = runID
        Task { [weak self] in
            guard let self else { return }
            let current = { self.active && self.runID == run && self.createRequest == request }
            do {
                let data = try await self.client.request("create", ["user_id": person.id], as: ConversationResponse.self)
                if current() { self.open(data.conversation) }
            } catch { if current() { self.setError((error as? ChatError)?.message ?? Strings.Store.openChatFailed) } }
            if self.createRequest == request { self.createRequest = nil; self.openingSaved = false; self.notify() }
        }
    }
    public func openSaved() {
        if let saved { open(saved); return }
        guard !selfID.isEmpty, connected else { return }
        create(person: Person(id: selfID, name: Strings.ChatList.notes))
    }
    public func retryConnection() {
        if state == .stopped { retry() } else { refresh() }
        retrySearch(); loadFolders()
    }
    func checkPendingOpen() {
        guard let id = pendingOpen, let conversation = conversations.first(where: { $0.id == id }) else { return }
        pendingOpen = nil
        open(conversation)
    }
}

// MARK: - History and jumps

extension ChatStore {
    public func more() {
        guard let id = selected?.id, !cursor.isEmpty, !moreBusy, !jumpLock else { return }
        if let failed = moreFailedAt, Date().timeIntervalSince(failed) < 3 { return }
        moreRequest += 1
        let run = runID, page = cursor, ticket = moreRequest
        moreBusy = true; notify()
        Task { [weak self] in
            guard let self else { return }
            // The page continues the history the cursor was taken from. Any event (a message in another chat, a read)
            // moves `revision`, and a busy group has one nearly every second: judged by it, the page was thrown away
            // and the list stopped at that point for good. Only a history reset gives a new cursor.
            let current = { self.runID == run && self.selected?.id == id && self.cursor == page }
            do {
                var params: [String: Any] = ["conversation_id": id, "cursor": page]
                if let root = self.threadRoot { params["thread_id"] = root }
                let data = try await self.historyPage(params)
                self.moreFailedAt = nil
                if current() { self.messages = MessageMerge.merge(self.messages, data.messages); self.cursor = data.next_cursor ?? "" }
            } catch {
                self.moreFailedAt = Date()
                if current() {
                    self.error = (error as? ChatError)?.message ?? Strings.Store.historyFailed; self.errorRetry = true
                    // Nothing else asks again while the list stands still at its top: it is asked once the pause is over.
                    Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 3_200_000_000)
                        guard let self, current(), !self.moreBusy, self.connected else { return }
                        self.onMoreRetry?()
                    }
                }
            }
            // A request of a chat left behind does not free the next chat's.
            guard self.moreRequest == ticket else { return }
            self.moreBusy = false; self.notify()
        }
    }

    /// Loads older pages until the place the chat opens at is in the history: at most a few pages, otherwise the chat
    /// opens as before (at the oldest unread one loaded). True while it loads; `synced` keeps the chat «loading».
    func reachBack() -> Bool {
        guard let target = reachTarget else { return false }
        reachTarget = nil
        // Asked for as the chat was opened and still on its way. One that has come is asked for anew: nothing has kept up
        // with what was deleted since.
        let early = placeAsked.flatMap { $0.target == target && $0.run == runID && !$0.over ? $0.task : nil }
        placeAsked = nil
        guard let id = selected?.id, !cursor.isEmpty, !messages.contains(where: { $0.id == target }),
              let first = messages.first, ChatIDs.before(target, first.id) else { return false }
        let generation = historyGeneration, run = runID, root = threadRoot, loaded = messages, part = window?.id
        reachRequest += 1
        let ticket = reachRequest
        reaching = true; jumpLock = true; loading = true
        Task { [weak self] in
            guard let self else { return }
            let current = { self.runID == run && self.selected?.id == id && self.historyGeneration == generation && self.threadRoot == root && self.reachRequest == ticket }
            var pages = 0
            do {
                // One page around the place, where the server gives it (ChatStore+Window.swift).
                let around = self.historyAround
                if around {
                    let page: MessagePage
                    if let early { page = try await early.value } else { page = try await self.pageAround(target, of: id, root: root) }
                    if current(), page.messages.contains(where: { $0.id == target }) { self.show(page, joins: early == nil) }
                }
                let page: MessagePage? = try await around ? nil : self.gathering { try await HistoryPaging.historyThroughMessage(target: target, loaded: loaded, cursor: self.cursor, fetchPage: { next in
                    pages += 1
                    if pages > 6 { throw ChatError.cancelled }
                    var params: [String: Any] = ["conversation_id": id, "cursor": next]
                    if let root { params["thread_id"] = root }
                    return try await self.client.request("messages", params, as: MessagePage.self)
                }, check: { if !current() { throw ChatError.cancelled } }) }
                // The older pages continue what was shown then, not another part of the history.
                if let page, current(), self.window?.id == part { self.messages = HistoryPaging.add(page, besides: loaded, to: self.messages); self.cursor = page.next_cursor ?? "" }
            } catch {
                // Too far, gone or offline: the chat opens with what it has.
            }
            // A chat opened meanwhile has released these already, and may hold them for its own reach.
            guard self.reachRequest == ticket else { return }
            self.reaching = false; self.jumpLock = false
            if current() { self.loading = false; self.checkPendingJump() }
            self.notify()
        }
        return true
    }

    /// The reader went elsewhere before the place the chat was left at came: its page would take the messages in view away.
    public func stopReaching() {
        reachTarget = nil; placeAsked = nil
        guard reaching else { return }
        reachRequest += 1
        reaching = false; jumpLock = false; loading = false
        checkPendingJump(); notify()
    }

    public func readingMark(conversation: String, thread: String?) -> ReadingMark? {
        history.marks.mark(ReadingMarks.scope(conversation: conversation, thread: thread))
    }
    /// The list tells where the reader left a chat; nil when at its bottom.
    public func rememberReading(conversation: String, thread: String?, message: String?, offset: Double) {
        guard ChatIDs.isDigits(conversation) else { return }
        history.marks.set(ReadingMarks.scope(conversation: conversation, thread: thread),
                          message.flatMap { ChatIDs.isSnowflake($0) ? ReadingMark(message: $0, offset: offset) : nil })
    }

    /// The open history starts again: a page still on its way belongs to the one before.
    func restartHistory() {
        historyGeneration += 1
        reachRequest += 1; placeAsked = nil
        if reaching { reaching = false; jumpLock = false }
        forgetWindow()
    }

    /// Loads history through `target`, scrolls to it and highlights it. Throws when the history moved meanwhile.
    /// One already on screen or above it is gone to at once, whatever else is loading and without a connection.
    public func jumpTo(_ target: String, keepSearch: Bool = false) async throws {
        if goTo(target, keepSearch: keepSearch) { return }
        guard let id = selected?.id, !jumpLock else { throw ChatError.server(code: 0, message: Strings.Store.waitHistory) }
        // A tap while older history or the first page is loading waits for it (a jump is never refused
        // for that); the requests end within their time limit.
        jumpLock = true; jumpBusy = true
        jumpTicket += 1
        let ticket = jumpTicket
        notify()
        defer {
            jumpLock = false; jumpBusy = false
            notify()
            // Nothing was marked read during the jump; what is in view now is.
            Task { [weak self] in await self?.sync?.markRead() }
        }
        var waited = 0
        // A page around the message continues nothing: it waits only for the first page from the server.
        // Without a connection the client knows no features: a part shown then waits for it, for the jump page after page
        // continues only the history up to the newest messages.
        let waits = { self.loading || (self.historyAround ? !self.historyFresh : self.moreBusy || self.window != nil) }
        while waits() && waited < 240 && selected?.id == id {
            try? await Task.sleep(nanoseconds: 50_000_000); waited += 1
        }
        guard selected?.id == id, !waits() else { throw ChatError.server(code: 0, message: Strings.Store.waitHistory) }
        // Judged by the history it reads, not by `revision`: in a busy group some event comes during nearly every jump,
        // and the jump failed with «chat changed» each time.
        let generation = historyGeneration, intent = intentRevision, run = runID, around = historyAround
        let check = { [weak self] in
            guard let self, self.active, self.selected?.id == id, self.runID == run else { throw ChatError.server(code: 0, message: Strings.Store.jumpCancelled) }
            if self.historyGeneration != generation || self.intentRevision != intent || (!around && self.window != nil) { throw ChatError.server(code: 0, message: Strings.Store.chatChanged) }
        }
        try check()
        if around {
            var params: [String: Any] = ["conversation_id": id, "around_message_id": target]
            if let root = threadRoot { params["thread_id"] = root }
            let same = { [weak self] in
                guard let self, self.active, self.selected?.id == id, self.runID == run else { throw ChatError.server(code: 0, message: Strings.Store.jumpCancelled) }
                if self.intentRevision != intent { throw ChatError.server(code: 0, message: Strings.Store.chatChanged) }
            }
            // The history up to the newest may begin again meanwhile: the page then stands by itself.
            var asked = historyGeneration
            var page = try await historyPage(params)
            try same()
            // Newer than what is loaded, just after a reconnect: the history catches up first, and may then have the message.
            if ticket == jumpTicket, beyond(page) {
                refresh()
                var held = 0
                while beyond(page), held < 240, ticket == jumpTicket {
                    try? await Task.sleep(nanoseconds: 50_000_000); held += 1
                    try same()
                }
                guard ticket == jumpTicket else { return }
                guard !beyond(page) else { throw ChatError.server(code: 0, message: Strings.Store.waitHistory) }
                if goTo(target, keepSearch: keepSearch) { return }
                asked = historyGeneration
                page = try await historyPage(params)
                try same()
            }
            // Gone somewhere else meanwhile: the list is not pulled away.
            guard ticket == jumpTicket else { return }
            guard page.messages.contains(where: { $0.id == target }), show(page, joins: historyGeneration == asked) else {
                throw ChatError.server(code: 0, message: Strings.Store.messageUnavailable)
            }
            jumpReturn = true
            highlight = target
            highlightRevision += 1
            if !keepSearch { messageSearch = false }
            onScrollTarget?(target)
            return
        }
        let loaded = messages
        // In a thread or a post's comments only its own pages are read (`thread_id`): a page of the chat around the message
        // brought the chat's posts in among the comments.
        if let root = threadRoot {
            let page = try await gathering { try await HistoryPaging.historyThroughMessage(target: target, loaded: loaded, cursor: cursor, fetchPage: { next in
                try await self.client.request("messages", ["conversation_id": id, "cursor": next, "thread_id": root], as: MessagePage.self)
            }, check: check) }
            try check()
            // Merged with what is shown now: messages that came during the jump stay.
            messages = HistoryPaging.add(page, besides: loaded, to: messages); cursor = page.next_cursor ?? ""
            guard ticket == jumpTicket else { return }
            jumpReturn = true
            highlight = target
            highlightRevision += 1
            if !keepSearch { messageSearch = false }
            onScrollTarget?(target)
            return
        }
        let visible = try await historyPage(["conversation_id": id, "message_id": target])
        try check()
        guard visible.messages.contains(where: { $0.id == target }) else { throw ChatError.server(code: 0, message: Strings.Store.messageUnavailable) }
        // Missing among the loaded ones, though the server has it: no older page brings it. It is shown, and a pass fills
        // whatever else is missing around it.
        if let first = loaded.first?.id, ChatIDs.before(first, target), !loaded.contains(where: { $0.id == target }) {
            messages = HistoryPaging.add(visible, besides: loaded, to: messages)
            refresh()
        }
        let found = messages.contains { $0.id == target }
        let page = found ? MessagePage(messages: [], next_cursor: cursor) : try await gathering { try await HistoryPaging.historyThroughMessage(target: target, loaded: loaded, cursor: cursor, fetchPage: { next in
            try await self.client.request("messages", ["conversation_id": id, "cursor": next], as: MessagePage.self)
        }, check: check) }
        try check()
        messages = HistoryPaging.add(page, besides: loaded, to: messages); cursor = page.next_cursor ?? ""
        // Gone somewhere else meanwhile: what was read stays, the list is not pulled away.
        guard ticket == jumpTicket else { return }
        jumpReturn = true
        highlight = target
        highlightRevision += 1
        // Result navigation stays in search; other jumps leave it.
        if !keepSearch { messageSearch = false }
        onScrollTarget?(target)
    }

    /// Goes to a message the open history has; false when it has to be loaded. While the place the chat opens at is still
    /// being reached (`loading`) the list is not shown yet, and the jump waits for it as any other.
    private func goTo(_ target: String, keepSearch: Bool) -> Bool {
        guard let id = selected?.id, !loading else { return false }
        // Among the newest messages, which stand aside: they come back with it.
        if let part = window, !messages.contains(where: { $0.id == target }), part.attached.contains(where: { $0.id == target && $0.conversation_id == id }) { leaveWindow(part) }
        guard messages.contains(where: { $0.id == target && $0.conversation_id == id }) else { return false }
        jumpTicket += 1
        // Shown from what the device kept: the first page of the server reaches back to this place too, or the message
        // would go from under the reader (`wantsOlderForUnread`).
        if !historyFresh, reachTarget.map({ ChatIDs.before(target, $0) }) ?? true { reachTarget = target }
        jumpReturn = true
        highlight = target
        highlightRevision += 1
        if !keepSearch { messageSearch = false }
        onScrollTarget?(target)
        notify()
        // Nothing is marked read while the search is open; what is in view now is.
        Task { [weak self] in await self?.sync?.markRead() }
        return true
    }

    /// From a tap on a quote, a search result or the gallery.
    public func jump(to target: String, keepSearch: Bool = false) {
        let conversation = selected?.id, intent = intentRevision
        Task { [weak self] in
            guard let self else { return }
            do { try await self.jumpTo(target, keepSearch: keepSearch && self.messageSearch) }
            catch { if self.selected?.id == conversation, self.intentRevision == intent, self.active { self.setError((error as? ChatError)?.message ?? Strings.Store.openMessageFailed) } }
        }
    }

    /// Opens a list search hit: the jump waits until the conversation's first page is shown.
    public func openMessage(_ message: String, in conversation: String) {
        guard let target = conversations.first(where: { $0.id == conversation }), ChatIDs.isDigits(message) else {
            // A community's channel is no row of the list: it opens over its community's page.
            if let space = spacesState.details.values.first(where: { $0.section(conversation) != nil })?.id { openPushedSection(space: space, section: conversation, message: message) }
            return
        }
        open(target)
        reachTarget = nil
        pendingJump = (target.id, message, 0)
    }
    func checkPendingJump() {
        checkPendingOpen()
        guard let target = pendingJump, selected?.id == target.conversation, !loading, !jumpLock else { return }
        if target.attempts >= 3 { pendingJump = nil; return }
        pendingJump = (target.conversation, target.message, target.attempts + 1)
        let intent = intentRevision
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.jumpTo(target.message)
                if self.pendingJump?.message == target.message { self.pendingJump = nil }
            } catch {
                // A history refresh during the jump is retried on the next update.
                if self.pendingJump?.message == target.message, (self.pendingJump?.attempts ?? 0) >= 3 {
                    self.pendingJump = nil
                    if self.selected?.id == target.conversation, self.active, self.intentRevision == intent { self.setError((error as? ChatError)?.message ?? Strings.Store.openMessageFailed) }
                }
            }
        }
    }
    public func clearHighlight() { if !highlight.isEmpty { highlight = ""; notify() } }
}

// MARK: - Composer and sending

extension ChatStore {
    public func draft(_ text: String) {
        guard let id = selected?.id else { return }
        // Typed before the field was drawn without the words just sent: they are still in it, and do not come back.
        let text = editing == nil && threadRoot == nil ? wordsLeaving[id].flatMap { Self.draft(text, without: $0) } ?? text : text
        // The words an edit has just taken, still in the field, are not the chat's draft.
        if stillTheEdit(text) { return }
        if editing != nil { editText = text } else { drafts[id] = text; draftChanged(id) }
        // A bot's query is the bot's to answer: no card of its link under it.
        if botsSupported, BotInline.parse(text) != nil { resetLink() } else { composeLink(text) }
        inlineDraft(text, in: id)
        // Editing an old message and writing to yourself are not announced.
        if editing == nil, selected?.is_saved != true, selected?.blocked != true,
           let flag = typing.composing(conversation: id, hasText: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, now: Date()) { announceTyping(id, flag) }
        notify()
    }
    public func replyTo(_ message: Message) { reply = message; editing = nil; notify() }
    public func edit(_ message: Message) {
        guard message.sender_id == selfID, message.editable else { return }
        // The words of an edit of it that was not made are not lost: they are what is edited (`giveBack`), and the chat's draft no longer.
        var edited = message
        if let kept = editsKept[message.id] {
            kept.lay(on: &edited)
            let chat = message.conversation_id
            if threadRoot == nil, chosen?.id == chat, !kept.text.isEmpty, chatDraft(chat) == kept.text { setChatDraft(chat, ""); draftChanged(chat, inChat: true); draftRevision += 1 }
        }
        editing = edited; editText = edited.text; reply = nil; editLeft = nil
        // The edited text's card, as the composer shows it for the text being typed.
        resetLink(); composeLink(edited.text)
        notify()
    }
    public func cancelComposer() {
        // The person gave the edit up, with the words of one that was not made.
        if let editing { editsKept[editing.id] = nil }
        editLeft = nil
        reply = nil; editing = nil; editText = ""
        if let id = selected?.id { photos[id] = nil; mediaDrafts[id] = nil; albums[id] = nil }
        resetLink(); composeLink(selected.flatMap { drafts[$0.id] } ?? "")
        notify()
    }
    public func attach(photo jpeg: Data, to conversation: String) {
        guard MediaValidation.isJPEG(jpeg), jpeg.count <= MediaLimits.photoBytes else { setError(Strings.Store.badPhoto); return }
        photos[conversation] = PhotoDraft(id: ChatIDs.messageKey(), image: jpeg.base64EncodedString())
        mediaDrafts[conversation] = nil; albums[conversation] = nil
        notify()
    }
    /// A photo, a file or an album waits in the chat's field.
    public func hasAttachment(in conversation: String) -> Bool { photos[conversation] != nil || mediaDrafts[conversation] != nil || albums[conversation] != nil }
    /// False when it was refused (the reason is on screen): the caller's file is still the caller's.
    @discardableResult
    public func attach(media draft: MediaDraft, to conversation: String) -> Bool {
        var copy = draft
        copy.id = ChatIDs.isUUID(draft.id) ? draft.id : ChatIDs.messageKey()
        copy.size = draft.byteCount
        // A big file goes only to the media storage.
        if copy.file != nil, copy.size > fileLimit { setError(Strings.Attach.tooLarge); return false }
        mediaDrafts[conversation] = copy
        photos[conversation] = nil; albums[conversation] = nil
        notify()
        return true
    }
    /// The server takes albums (`send_album`): only then the gallery picks several at once.
    /// Not in a thread or a post's comments: the server takes one photo or video at a time there (messaging-rs `send.rs`).
    public var albumsSupported: Bool { (client.offers("albums") || demo != nil) && threadRoot == nil }
    /// Photos and videos picked together: two or more wait in the composer as an album, one as an attachment of its own.
    public func attach(album items: [AlbumItemDraft], to conversation: String) {
        var album: [AlbumItemDraft] = []
        for item in items.prefix(OutboxLimits.albumItems) {
            if let photo = item.photo {
                guard let jpeg = Data(base64Encoded: photo.image), MediaValidation.isJPEG(jpeg), jpeg.count <= MediaLimits.photoBytes else { setError(Strings.Store.badPhoto); return }
            } else if let media = item.media {
                let limit = media.file != nil ? fileLimit : Int64(MediaLimits.mediaBytes)
                guard media.kind == .video, media.byteCount > 0, media.byteCount <= limit else { setError(Strings.Attach.tooLarge); return }
            } else { continue }
            var copy = item; copy.key = ChatIDs.isUUID(item.key) ? item.key : ChatIDs.messageKey()
            copy.media?.size = item.media?.byteCount ?? 0
            album.append(copy)
        }
        if album.count == 1 { single(album[0], in: conversation); return }
        guard !album.isEmpty else { return }
        albums[conversation] = album
        photos[conversation] = nil; mediaDrafts[conversation] = nil
        notify()
    }
    /// The «×» on one item of the album in the composer: the last one left stays as an attachment of its own.
    public func removeAlbumItem(_ key: String) {
        guard let id = selected?.id, var album = albums[id] else { return }
        album.removeAll { $0.key == key }
        if album.count == 1 { single(album[0], in: id); return }
        albums[id] = album.isEmpty ? nil : album
        notify()
    }
    private func single(_ item: AlbumItemDraft, in conversation: String) {
        albums[conversation] = nil
        if let photo = item.photo { photos[conversation] = photo; mediaDrafts[conversation] = nil }
        else if var media = item.media {
            // The frame the picker took stays with the video: the composer and its bubble show it.
            if media.poster == nil { media.poster = item.poster }
            mediaDrafts[conversation] = media; photos[conversation] = nil
        }
        notify()
    }
    /// A recorded voice message goes out at once: it does not wait in the composer and leaves the typed text alone.
    /// `waveform` is what the recorder measured, for the bubble until the server's own arrives.
    @discardableResult public func sendVoice(_ data: Data, duration: Double, waveform: [Int] = []) -> String? {
        captured { sendVoice(data, duration: duration, waveform: waveform, using: $0) }
    }
    /// The same into the chat `prepareSend` captured, whatever is on screen by now. nil when nothing was taken.
    @discardableResult public func sendVoice(_ data: Data, duration: Double, waveform: [Int] = [], using prepared: PreparedSend) -> String? {
        guard !data.isEmpty, data.count <= MediaLimits.voiceBytes else { setError(Strings.Chat.voiceTooLarge); return nil }
        let metadata = AttachmentMetadata(duration: duration > 0 ? duration : nil, waveform: waveform.isEmpty ? nil : waveform)
        return sendRecording(MediaDraft(id: ChatIDs.messageKey(), kind: .voice, name: Strings.Profile.voiceFileName, size: Int64(data.count), metadata: metadata, bytes: data), label: Strings.Chat.previewVoice, using: prepared)
    }
    /// A recorded round video goes out at once too.
    @discardableResult public func sendVideoCircle(_ data: Data, duration: Double, mediaID: String? = nil) -> String? {
        captured { sendVideoCircle(data, duration: duration, mediaID: mediaID, using: $0) }
    }
    /// The same into the chat `prepareSend` captured.
    @discardableResult public func sendVideoCircle(_ data: Data, duration: Double, mediaID: String? = nil, using prepared: PreparedSend) -> String? {
        // Before the first connection of a run nothing says otherwise.
        guard videoCirclesSupported || demo == nil && features.isEmpty else { setError(Strings.Store.videoMessagesLater); return nil }
        guard !data.isEmpty, data.count <= MediaLimits.mediaBytes, duration >= MediaLimits.videoCircleMinimumSeconds else { setError(Strings.Chat.videoMessageFailed); return nil }
        // The screen may name the upload itself: it already holds the recording under that id and plays it without a download.
        let media = MediaDraft(id: mediaID.flatMap { ChatIDs.isUUID($0) ? $0 : nil } ?? ChatIDs.messageKey(), kind: .videoCircle, name: Strings.Store.videoMessageFile, size: Int64(data.count),
                               metadata: AttachmentMetadata(width: 400, height: 400, duration: duration), bytes: data)
        return sendRecording(media, label: Strings.Composer.videoMessage, using: prepared)
    }
    /// The key is returned so the screen can meet the message it just sent; nil when nothing was queued.
    private func sendRecording(_ media: MediaDraft, label: String, using prepared: PreparedSend) -> String? {
        guard isCurrent(prepared) else { return nil }
        reserved[prepared.id] = nil
        var item = prepared.message(key: ChatIDs.messageKey(), text: "", reply: true)
        item.displayText = label; item.media = media
        // Past its places a voice message is not taken: its recorder keeps the take. A round video has no such place: it stays
        // in the chat, in memory, to be sent again or deleted.
        guard outboxReady, hasRoom(for: item, among: pending + awaitingTurn.filter(\.isRecording)) else {
            setError(Strings.Store.waitSending)
            guard media.kind == .videoCircle else { return nil }
            keepUnsent(item, Strings.Store.waitSending)
            return item.key
        }
        enqueue([item], in: prepared)
        return item.key
    }
    public func attachmentName(for conversation: String) -> String? {
        if let album = albums[conversation] { return AlbumText.label(album) }
        if photos[conversation] != nil { return Strings.Chat.previewPhoto }
        // A video is named as a photo is: its file's name from the library says nothing.
        guard let media = mediaDrafts[conversation] else { return nil }
        return media.kind == .video ? Strings.Chat.previewVideo : media.name
    }

    /// `mentions` maps the text a member was picked as («@ivan», «Иван Петров») to their id; only a group uses it.
    /// `entities`: the text's formatting, offsets in `text` as the composer has it. `typed`: the composer's text when
    /// it differs from `text` (Markdown read on send), so that the draft it was clears once the message is out.
    /// `silent`: «Отправить без звука», where the server has `silent_messages`.
    /// Whether the words were taken. False: nothing goes, the reason is on screen if there is one to say, and they must stay
    /// in the field. True: they are being kept; `persisted` then says, once, whether the device has them (false: the disk
    /// refused, the field gets them back); an edit is kept as it is taken: refused by the server, the store gives its words back.
    @discardableResult
    public func send(_ text: String?, mentions: [String: String] = [:], entities: [TextEntity] = [], typed: String? = nil, silent: Bool = false,
                     persisted: ((Bool) -> Void)? = nil) -> Bool {
        stopTyping()
        if editing != nil { return saveEdit(text, mentions: mentions, entities: entities, done: persisted) }
        if let field = text ?? selected.flatMap({ drafts[$0.id] }), stillTheEdit(field) { return false }
        return sendDraft(text, mentions: mentions, entities: entities, typed: typed, silent: silent && silentSupported, persisted: persisted)
    }

    /// The server keeps formatting (`entities`): only then the composer offers it.
    public var formattingSupported: Bool { client.offers("formatting") || demo != nil }

    @discardableResult
    func sendDraft(_ nativeText: String?, mentions tokens: [String: String] = [:], entities runs: [TextEntity] = [], typed: String? = nil, silent: Bool = false,
                   persisted: ((Bool) -> Void)? = nil) -> Bool {
        guard let selected else { return false }
        let raw = nativeText ?? drafts[selected.id] ?? ""
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let entities = nativeText != nil && formattingSupported ? TextEntity.trimmed(runs, in: raw) : []
        let photo = photos[selected.id], media = mediaDrafts[selected.id], album = albums[selected.id]
        guard !text.isEmpty || photo != nil || media != nil || album != nil, outboxReady else { return false }
        guard text.unicodeScalars.count <= OutboxLimits.textCodePoints else { setError(Strings.Error.messageTooLong); return false }
        // The same words and attachments while they are being kept are the same tap again; others are a message of their own.
        let staged = StagedDraft(conversation: selected.id, thread: threadRoot, text: text, attachments: [photo?.id, media?.id, album?.first?.key].compactMap { $0 })
        guard !stagingDrafts.values.contains(staged) else { return false }
        // Those still being kept take their places in the queue too. Words alone have many more of them.
        if !(staged.attachments.isEmpty ? hasRoomForWords() : hasRoomForFiles()) { setError(Strings.Store.waitSending); return false }
        guard slowModeAllows(selected) else { return false }
        let replyTo = reply?.id, root = threadRoot
        // An album goes by its first item's key: a repeat of the send is a repeat of every item.
        let key = album?.first?.key ?? ChatIDs.messageKey()
        stagingDrafts[key] = staged
        let mentions = selected.isShared ? MentionScan.find(in: text, tokens: tokens) : []
        let draft = typed ?? raw
        var item = PendingMessage(key: key, conversation: selected.id, conversation_name: selected.name, is_saved: selected.is_saved, text: text, reply_to_id: replyTo, status: .sending, photo: photo, media: media,
                                  mentions: mentions.isEmpty ? nil : mentions, entities: entities.isEmpty ? nil : entities)
        if let album { item.album = album; item.displayText = text.isEmpty ? AlbumText.label(album) : nil }
        if silent { item.silent = true }
        item.thread_id = threadRoot
        quoteReply(&item)
        // The card the composer showed goes with a plain text, or the word that the user closed it.
        if photo == nil, media == nil, album == nil {
            let choice = linkChoice()
            item.link_preview = choice.link; item.no_link_preview = choice.off ? true : nil
        }
        resetLink()
        Task { [weak self] in
            guard let self else { return }
            let kept = await self.transmit(item) {
                self.slowModeSent(selected.id)
                self.stagingDrafts[key] = nil
                if self.photos[selected.id]?.id == photo?.id { self.photos[selected.id] = nil }
                if self.mediaDrafts[selected.id]?.id == media?.id { self.mediaDrafts[selected.id] = nil }
                if album != nil, self.albums[selected.id]?.first?.key == key { self.albums[selected.id] = nil }
                if self.reply?.id == replyTo { self.reply = nil }
                // The field's words wait under the chat, or — once its thread was left — under the thread.
                if let root, self.threadRoot != root {
                    if let left = Self.draft(self.threadState.drafts[root] ?? "", without: draft) { self.threadState.drafts[root] = left.isEmpty ? nil : left }
                } else if root == nil, self.threadRoot != nil, self.selected?.id == selected.id {
                    if let left = Self.draft(self.threadState.open?.chatDraft ?? "", without: draft) { self.threadState.open?.chatDraft = left.isEmpty ? nil : left }
                } else if let left = Self.draft(self.drafts[selected.id] ?? "", without: draft) {
                    self.drafts[selected.id] = left
                    self.wordsLeaving[selected.id] = draft
                }
                persisted?(true)
            }
            self.stagingDrafts[key] = nil
            if !kept { persisted?(false); self.notify() }
        }
        return true
    }

    /// What stays in the field once `sent` is kept: nothing, or what was typed after it in the meantime. Nil when the
    /// field holds something else by then, which is left alone.
    nonisolated static func draft(_ now: String, without sent: String) -> String? {
        let words = sent.trimmingCharacters(in: .whitespacesAndNewlines)
        if now.trimmingCharacters(in: .whitespacesAndNewlines) == words { return "" }
        guard !words.isEmpty else { return nil }
        let start = now.drop { $0.isWhitespace }
        guard start.hasPrefix(words) else { return nil }
        return String(start.dropFirst(words.count).drop { $0.isWhitespace })
    }

    /// Without a connection the message goes back to waiting for one.
    public func retryPending(_ key: String) {
        guard pending.contains(where: { $0.key == key }) else { return }
        if let item = pending.first(where: { $0.key == key }) { resendsDue.remove(key); Task { await transmit(item) } }
    }
    /// What waited for the connection goes out by itself once it is back, in the order it was written;
    /// `client_message_id` makes the repeat safe. A message the server refused stays until the user decides.
    func resendQueued() {
        let waiting = pending.filter { $0.status == .uncertain }
        for item in waiting { autoResends[item.key] = nil }
        sendAgain(waiting)
    }
    /// These go now, in the order they were written.
    private func sendAgain(_ waiting: [PendingMessage]) {
        guard outboxReady, !waiting.isEmpty else { return }
        let keys = Set(waiting.map(\.key))
        pending = pending.map { item in
            guard keys.contains(item.key) else { return item }
            var copy = item; copy.status = .sending; copy.error = nil; return copy
        }
        notify()
        // All start at once, so that one written meanwhile cannot slip between them; `awaitTurn` keeps them in the
        // order they were written while their files upload side by side.
        for item in waiting { resendsDue.remove(item.key); Task { [weak self] in await self?.transmit(item) } }
    }

    /// A chat's messages reach the server in the order they were written: a text sent after a video
    /// waits until the video's message has gone (its file still uploads meanwhile). Only messages of this run still
    /// on their way count, and one that goes again in a moment; one left over from before never holds the others. Nor
    /// does a big file: it may go up for an hour.
    func awaitTurn(_ item: PendingMessage) async throws {
        let mine = item.queued_at ?? .greatestFiniteMagnitude
        let earlier = { [weak self] () -> Int in
            guard let self else { return 0 }
            return (self.placedEarlier(than: mine, in: item.conversation) ? 1 : 0) + self.pending.count { other in
                other.key != item.key && other.conversation == item.conversation && !other.hasBigFile && (other.queued_at ?? 0) < mine
                    && (other.status == .sending && self.sending.contains(other.key) || other.status == .uncertain && self.resendsDue.contains(other.key))
            }
        }
        guard earlier() > 0 else { return }
        sendWaiting.insert(item.key)
        defer { sendWaiting.remove(item.key) }
        // The further from its turn, the rarer it looks: a hundred texts may wait here at once.
        while case let ahead = earlier(), ahead > 0 { try await Task.sleep(nanoseconds: UInt64(min(ahead, 10)) * 50_000_000) }
    }

    /// An unconfirmed message tries again after 3, 10 and 30 seconds while connected, then seldom (`waitSlowly`): a server that
    /// was away for longer left it waiting for a reconnect or a tap. Without a connection it waits for one.
    func scheduleResend(_ item: PendingMessage) {
        let key = item.key, attempt = autoResends[key, default: 0]
        autoResends[key] = attempt + 1
        guard attempt < resendPauses.count else { waitSlowly(item, attempt - resendPauses.count); return }
        if attempt == 0 { resendsDue.insert(key) }
        let delay = resendPauses[attempt]
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            // Sent again meanwhile, by a reconnect or a tap, it has another pause by now.
            guard let self, self.autoResends[key] == attempt + 1 else { return }
            // From here it is on its way again, or waits for a connection or a tap and holds nobody.
            self.resendsDue.remove(key)
            guard self.connected, let item = self.pending.first(where: { $0.key == key }), item.status == .uncertain else { return }
            await self.transmit(item)
        }
    }

    // MARK: After a long trouble of the server

    /// The server did not take it for a while, and nobody may tap for hours. Each with a timer of its own, the messages of a chat
    /// went out of their order, and all of them together over the server's limit: one goes to see, and the rest follow it
    /// (`trySlowly`). `tried`: how many slow tries it has had.
    private func waitSlowly(_ item: PendingMessage, _ tried: Int) {
        if item.kind == .words {
            slowWords.insert(item.key)
            if slowAt == nil { slowAt = Date().addingTimeInterval(.random(in: resendEvery)) }
        } else {
            slowFiles[item.key] = Date().addingTimeInterval(min(resendFiles.upperBound, resendFiles.lowerBound * pow(2, Double(min(tried, 10)))))
        }
        armSlow()
    }
    private func armSlow() {
        // The try that goes on looks at the clock itself when it ends.
        guard !slowTrying else { return }
        slowTimer?.cancel(); slowTimer = nil
        guard !ended, let next = (Array(slowFiles.values) + (slowAt.map { [$0] } ?? [])).min() else { return }
        slowTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, next.timeIntervalSinceNow) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.slowTimer = nil
            await self.trySlowly()
        }
    }
    /// The oldest message goes; once the server has answered it, whatever it said but its own trouble, all that waited goes after
    /// it in its order.
    private func trySlowly() async {
        // The next connection takes everything that waits (`resendQueued`).
        guard connected, !ended else { return }
        slowTrying = true
        defer { slowTrying = false; armSlow() }
        let waiting = Set(pending.filter { $0.status == .uncertain }.map(\.key)), now = Date()
        slowWords.formIntersection(waiting)
        slowFiles = slowFiles.filter { waiting.contains($0.key) }
        if slowWords.isEmpty { slowAt = nil }
        // Files go beside: one may take an hour, and nothing here waits for it.
        for file in pending where slowFiles[file.key].map({ $0 <= now }) ?? false {
            // Away from the screen the time is short, and a big one would only begin.
            if file.hasBigFile, offScreen { slowFiles[file.key] = now.addingTimeInterval(resendFiles.lowerBound); continue }
            slowFiles[file.key] = nil
            Task { [weak self] in await self?.transmit(file) }
        }
        guard let at = slowAt, at <= now, let probe = firstSlow() else { return }
        slowAt = nil
        await transmit(probe)
        let after = pending.first { $0.key == probe.key }
        if connected, after == nil || after?.status == .failed { releaseSlow(files: true) }
        // It waits for something else now (its chat, a tap): the others still have to be tried.
        if !slowWords.isEmpty, slowAt == nil { slowAt = Date().addingTimeInterval(.random(in: resendEvery)) }
    }
    /// Put away, though the socket may still linger.
    private var offScreen: Bool { !foreground || lingerTask != nil }
    /// The oldest of those without a file. One the server fails on each time must not hold the other chats for ever: of the
    /// chats' oldest, the one tried least goes.
    private func firstSlow() -> PendingMessage? {
        var chats = Set<String>()
        let first = pending.filter { slowWords.contains($0.key) && chats.insert($0.conversation).inserted }
        return first.min { autoResends[$0.key, default: 0] < autoResends[$1.key, default: 0] }
    }
    /// The server takes messages again. `files`: those with files too, if a big one may go now. The count of tries stays: one
    /// that fails all the same waits as long as before.
    private func releaseSlow(files: Bool) {
        let waiting = pending.filter { item in
            guard item.status == .uncertain else { return false }
            return slowWords.contains(item.key) || files && slowFiles[item.key] != nil && !(offScreen && item.hasBigFile)
        }
        slowWords.removeAll(); slowAt = nil
        for item in waiting { slowFiles[item.key] = nil }
        sendAgain(waiting)
    }

    /// A message of a chat goes now: the texts written before it, which wait for the server to be tried again, go first (`awaitTurn`).
    private func releaseOlder(than item: PendingMessage) {
        let mine = item.queued_at ?? .greatestFiniteMagnitude
        sendAgain(pending.filter {
            $0.key != item.key && $0.conversation == item.conversation && $0.status == .uncertain && slowWords.contains($0.key) && ($0.queued_at ?? 0) < mine
        })
    }

    /// Waits for a place among the uploads (`uploadsAtOnce`); the message's own time does not run meanwhile. `leaveUploads`
    /// gives it up.
    func uploadPlace(_ key: String, big: Bool = false) async throws {
        uploadLine.append(key)
        sendWaiting.insert(key)
        if big { bigUploads.insert(key) }
        defer { uploadLine.removeAll { $0 == key }; sendWaiting.remove(key); if !uploadsGoing.contains(key) { bigUploads.remove(key) } }
        // A second big file waits for the first, and nobody waits behind it.
        let mayGo = { [weak self] () -> Bool in
            guard let self, self.uploadsGoing.count < Self.uploadsAtOnce else { return false }
            let bigGoes = !self.uploadsGoing.isDisjoint(with: self.bigUploads)
            return self.uploadLine.first { !(bigGoes && self.bigUploads.contains($0)) } == key
        }
        while !mayGo() { try await Task.sleep(nanoseconds: 50_000_000) }
        try Task.checkCancellation()
        uploadsGoing.insert(key)
    }
    func leaveUploads(_ key: String) { uploadsGoing.remove(key); bigUploads.remove(key) }

    /// How far a queued message's files are, for its bubble; nil for small ones and for a message that is not on its way.
    public func transfer(_ key: String) -> TransferMeter.Reading? {
        guard pending.contains(where: { $0.key == key && $0.status != .failed }) else { return nil }
        return transferMeters[key]?.reading()
    }

    /// A bubble keeps its place in the queue as its state changes; it went to the end before, and two sends swapped.
    func upsertPending(_ item: PendingMessage) {
        let seen = awaitingTurn.contains { $0.key == item.key }
        awaitingTurn.removeAll { $0.key == item.key }
        if let index = pending.firstIndex(where: { $0.key == item.key }) { pending[index] = item; return }
        // One made ready after its tap stands where it was sent, before what was written since.
        let mine = item.queued_at ?? .greatestFiniteMagnitude
        pending.insert(item, at: pending.firstIndex { ($0.queued_at ?? 0) > mine } ?? pending.endIndex)
        // Seen since its tap, it brought the newest messages then: the reader may be elsewhere by now.
        if !seen { sendingHere(item) }
    }
    /// A message of mine written into the open history is shown after its newest ones: they come back first.
    func sendingHere(_ item: PendingMessage?) {
        if let item, item.conversation == selected?.id, item.thread_id == threadRoot { showNewest() }
    }
    /// Takes a message out of the queue. One on its way is stopped while nothing of it has gone to the chat; after that
    /// only the server knows: it goes once this attempt has ended without success, and stays if the server took it.
    public func removePending(_ key: String) {
        if cancelUpload(key) { return }
        guard pending.contains(where: { $0.key == key }) else { return }
        if sending.contains(key) { removals.insert(key); return }
        forgetEarly(pending.first { $0.key == key }.map(Self.itemKeys) ?? [])
        pending.removeAll { $0.key == key }; uploadsKept[key] = nil; transferMeters[key] = nil; unkept.remove(key); notify()
        Task { [weak self] in
            do {
                try await self?.outbox.remove(key: key)
            } catch { self?.setError(Strings.Store.unqueueFailed) }
        }
    }

    /// Whether nothing of the message has gone to the chat yet — its file is going up, or it waits for the one before it —
    /// so it can be cancelled for certain.
    public func canCancelUpload(_ key: String) -> Bool {
        (uploading[key] != nil && !cancelledUploads.contains(key)) || (!sending.contains(key) && awaitingTurn.contains { $0.key == key })
    }
    /// Stops a message that has not gone yet (`canCancelUpload`) and takes it out of the queue. False once the message itself is on its
    /// way: then only the server knows, and taking it away would hide a message that arrives anyway.
    @discardableResult public func cancelUpload(_ key: String) -> Bool {
        // Its turn has not come: nothing of it has left this device.
        if !sending.contains(key), let item = awaitingTurn.first(where: { $0.key == key }) { awaitingTurn.removeAll { $0.key == key }; stopPreparing(item); notify(); return true }
        guard canCancelUpload(key), let work = uploading[key] else { return false }
        cancelledUploads.insert(key)
        pending.removeAll { $0.key == key }
        notify()
        work.cancel()
        // Off the disk at once as well: an app closed right now must not send it on its next start.
        Task { [weak self] in try? await self?.outbox.remove(key: key) }
        return true
    }

    /// Persists, uploads and sends one queued message. Port of `transmit` in ChatScreen.tsx. False when the device could
    /// not keep it (`outboxError` says why): nothing of it went, and it is in no queue.
    @discardableResult
    func transmit(_ input: PendingMessage, onPersist: (() -> Void)? = nil) async -> Bool {
        let done = await deliver(input, onPersist: onPersist)
        // Who asks for a turn waits for it (`enqueue`); anyone else is told.
        if done == .full { outboxError = input.kind == .file ? Strings.Outbox.fiveLimit : Strings.Store.waitSending; notify() }
        return done == .kept
    }
    /// Whether a message that was not taken goes again by itself: the way or the server failed, a protected group is catching up
    /// (`e2ee_removal_pending`), or too much came at once (429). Not what a repeat cannot mend: a fault of the message itself,
    /// the slow mode of a group, the person's room for files.
    private func goesAgain(_ item: PendingMessage, code: Int, reason: String?) -> Bool {
        if reason == ChatError.lasting { return false }
        if code == 429 {
            guard let reason else { return known(item.conversation).map { !SlowMode.holds($0) } ?? true }
            return !["slow_mode_wait", "media_quota", "media_daily_limit"].contains(reason)
        }
        return code == 0 || code >= 500 || reason == "e2ee_removal_pending"
    }
    /// `full`: the queue on the disk has no room for it, though it seemed to; nothing was said.
    enum Delivery { case kept, refused, full }
    func deliver(_ input: PendingMessage, onPersist: (() -> Void)? = nil) async -> Delivery {
        guard outboxReady else { return .refused }
        guard !sending.contains(input.key) else { return .kept }
        sending.insert(input.key)
        slowWords.remove(input.key); slowFiles[input.key] = nil
        if slowWords.isEmpty { slowAt = nil }
        defer {
            sending.remove(input.key)
            // Deleted while it was on its way, and it did not get there. One that did is no longer in the queue.
            if removals.remove(input.key) != nil { removePending(input.key) }
        }
        // Sent again, it is on its way from now on, not once the disk has answered: what was written after it waits for it.
        if let index = pending.firstIndex(where: { $0.key == input.key }), pending[index].status != .sending { pending[index].status = .sending; pending[index].error = nil; notify() }
        // Before anything is waited for here: they are on their way by the time this one looks for its turn.
        if connected { releaseOlder(than: input) }
        let mount = mountRevision
        let sameAccountMount = { [weak self] in self.map { $0.mountRevision == mount } ?? false }
        var item = input
        // Written into a protected chat, it waits in the device's encrypted archive, not in a plain file.
        // Once it was for one, it is never anything else (`sealing`).
        switch sealing(item.conversation, marked: item.sealed == true, shared: item.shared == true) {
        case .sealed: item.sealed = true
        case .waits where protectedChats.holds(item.conversation): item.sealed = true
        case .open, .waits: break
        }
        if known(item.conversation)?.isShared == true { item.shared = true }
        do { item = try await outbox.put(item, place: awaitingTurn.first { $0.key == input.key }?.queued_at) } catch {
            // The queue's own reason (no room, something in it unreadable) is not the disk's.
            let full = (error as? ChatError)?.reason == Outbox.full
            if sameAccountMount() {
                let reason = (error as? ChatError)?.message ?? Strings.Store.saveFailed
                if !full { outboxError = reason }
                // One sent again from the queue is not on its way, whatever `resendQueued` said.
                pending = pending.map { p in
                    guard p.key == input.key, p.status == .sending else { return p }
                    var copy = p; copy.status = unkept.contains(p.key) ? .failed : .uncertain; copy.error = reason; return copy
                }
                notify()
            }
            return full ? .full : .refused
        }
        guard sameAccountMount() else { return .kept }
        // Deleted while the disk was asked: nothing of it goes, and it leaves the queue as this ends.
        if removals.contains(item.key) { return .kept }
        unkept.remove(item.key)
        // Wherever the person is by now: what it clears is named by the chat and by what was sent, never «the open chat's».
        onPersist?()
        outboxError = ""
        guard connected else {
            var copy = item; copy.status = .uncertain; copy.error = Strings.Store.savedOffline
            upsertPending(copy); notify()
            return .kept
        }
        var sendingItem = item; sendingItem.status = .sending; sendingItem.error = nil
        upsertPending(sendingItem); notify()
        let sendOperation = scope(input.conversation)
        let run = runID
        let upload = UUID()
        let key = item.key
        let pulse = TransferPulse()
        // What making it ready took of the ring stays taken.
        let made = preparedShare[key] ?? 0
        let progress: UploadProgress = { [weak self] fraction in
            pulse.beat()
            Task { @MainActor in
                // Of the attempt that is running: one just given up says nothing more.
                guard let self, self.uploads[upload] != nil else { return }
                self.transferMeters[key]?.moved(to: fraction)
                self.onUploadProgress?(key, made + (1 - made) * fraction)
            }
        }
        let work = TransferPulse.$current.withValue(pulse) { Task { [weak self] () async throws -> [Message] in
            guard let self else { throw ChatError.cancelled }
            let item = try await self.settled(item)
            // A protected chat takes what this device seals itself: the server's
            // album and its forwards are not for it.
            // While nothing says which it is, nothing of it goes anywhere, its files neither.
            let into = try self.sealedInto(item.conversation, marked: item.sealed == true, shared: item.shared == true)
            let protected = into != nil
            // Its files go to the media storage, encrypted; there is nowhere else for them.
            if protected, self.guardsChats, !self.storageOffered, item.photo != nil || item.media != nil || item.album != nil {
                throw ChatError.server(code: 0, message: Strings.Store.attachmentsLater, reason: ChatError.lasting)
            }
            // A poll goes sealed into a protected group (ChatStore+SealedPolls.swift); a personal chat has none.
            // A bot's result the server was to make into a message: a protected chat takes only what this device sealed.
            if protected, item.bot_result != nil, item.via_bot == nil {
                throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required")
            }
            if protected, item.forwards?.contains(where: { $0.content == nil }) == true || item.forward_message_id != nil
                || (item.poll != nil && into?.isGroup != true) || item.app != nil || item.reply_to_story != nil {
                throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required")
            }
            if item.media != nil || item.photo != nil || item.album != nil {
                let ahead = item.album.map(self.settleEarly) ?? false
                try await self.uploadPlace(key, big: item.hasBigFile && !ahead)
                if self.transferMeters[key] == nil { self.transferMeters[key] = TransferMeter(total: item.attachedBytes) }
            }
            defer { self.leaveUploads(key) }
            if let album = item.album { return try await self.sendAlbum(item, album, progress: progress, run: run) }
            if let forwards = item.forwards { return try await self.sendForwards(item, forwards, run: run) }
            // Where the server has the media storage, the file goes there encrypted and the message carries its
            // description (MediaSending); elsewhere it is uploaded to the chat as before.
            var file: [String: Any]?
            // The demonstration has no server to measure a photo.
            var demoSize: (width: Int, height: Int)?
            // Asked after the wait for a place: the chat may have turned protected, and the connection gone.
            if item.media != nil || item.photo != nil, try self.uploadRoute(item) == .storage {
                if let media = item.media {
                    file = try await MediaSending.media(media, poster: media.poster, conversation: item.conversation, kept: await self.keptUpload(item, media.id), request: self.uploadRequest, progress: progress)
                } else if let photo = item.photo {
                    let jpeg = try MediaValidation.photoBytes(base64: photo.image)
                    file = try await MediaSending.photo(jpeg, conversation: item.conversation, kept: await self.keptUpload(item, photo.id, slot: "photo"), request: self.uploadRequest, progress: progress)
                }
            } else {
                if item.media != nil || item.photo != nil { try await self.demoMedia?.pretendUpload(progress) }
                if let media = item.media { try await self.uploadOpen(.media(media), of: item, progress: progress) }
                if let photo = item.photo {
                    let jpeg = try MediaValidation.photoBytes(base64: photo.image)
                    try await self.uploadOpen(.photo(id: photo.id, jpeg: jpeg), of: item, progress: progress)
                    if self.demoMedia != nil { demoSize = MediaSending.pixelSize(jpeg) }
                }
            }
            self.leaveUploads(key)
            await self.keepSent(key)
            try await self.awaitTurn(item)
            guard !Task.isCancelled, self.runID == run else { throw ChatError.server(code: 0, message: Strings.Store.sendInterrupted) }
            self.uploading[key] = nil
            // Sealed at each attempt: the time inside is the time it goes (ChatStore+Sealed.swift).
            if let sealed = try await self.sealedSend(item, file: file) {
                return [try await self.client.request("send", sealed, as: MessageResponse.self).message]
            }
            var params: [String: Any] = ["conversation_id": item.conversation, "text": item.text, "client_message_id": item.key]
            if let reply = item.reply_to_id { params["reply_to_id"] = reply }
            if let root = item.thread_id { params["thread_id"] = root }
            ReplyParams.add(item, to: &params)
            if let forward = item.forward_message_id { params["forward_message_id"] = forward }
            if let mentions = item.mentions, !mentions.isEmpty {
                params["mentions"] = mentions.map(\.wire)
            }
            if let entities = item.entities, !entities.isEmpty { params["entities"] = TextEntity.payload(entities) }
            if let link = item.link_preview { params["link_preview"] = link }
            if item.no_link_preview == true { params["no_link_preview"] = true }
            if item.silent == true { params["silent"] = true }
            if let file { params["file"] = file } else if let photo = item.photo { params["photo_upload_id"] = photo.id }
            if let demoSize { params["size"] = ["width": demoSize.width, "height": demoSize.height] }
            if let poll = item.poll { params["poll"] = poll.payload; params["text"] = "" }
            if let app = item.app {
                var input: [String: Any] = ["id": app.id]
                if let start = app.start { input["start"] = start }
                params["app"] = input; params["text"] = ""
            }
            if let result = item.bot_result { params["via_bot"] = result.payload; params["text"] = "" }
            if let story = item.reply_to_story { params["reply_to_story"] = ["user_id": story.user_id, "story_id": story.story_id] }
            if let sticker = item.sticker { params["sticker"] = ["set": sticker.set, "name": sticker.name]; params["text"] = "" }
            if let media = item.media, file == nil {
                params["media_upload_id"] = media.id
                if self.demo != nil {
                    var preview: [String: Any] = ["id": media.id, "kind": media.kind.rawValue, "name": media.name, "size": media.size]
                    if let duration = media.metadata?.duration { preview["duration"] = duration }
                    if let waveform = media.metadata?.waveform { preview["waveform"] = waveform }
                    if let width = media.metadata?.width, let height = media.metadata?.height { preview["width"] = width; preview["height"] = height }
                    params["media_preview"] = preview
                }
            }
            return [try await self.client.request("send", params, as: MessageResponse.self).message]
        } }
        uploads[upload] = work
        uploading[key] = work
        // Every item of an album has its own upload.
        // It is how long nothing may move: a transfer that goes on is never cut, however slow.
        // A file of the media storage may first wait for the bucket directly (BucketRoute.directPatience) and then go
        // through the relay: that wait is added once.
        let relayAllowance = storageOffered && (item.media != nil || item.photo != nil || item.album != nil) ? 60 : 0
        let seconds = (item.album.map { 60 + 30 * $0.count } ?? (item.media != nil ? 90 : 45)) + relayAllowance
        // The limit counts the message's own work, not the wait for the one written before it (`awaitTurn`).
        let timeout = Task { [weak self] in
            var left = seconds, seen = 0
            while left > 0, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let moved = pulse.count
                if moved != seen { seen = moved; left = seconds } else if self?.sendWaiting.contains(key) != true { left -= 1 }
            }
            if !Task.isCancelled { work.cancel() }
        }
        defer { timeout.cancel(); uploads[upload] = nil; uploading[key] = nil; cancelledUploads.remove(key) }
        do {
            let sent = try await work.value
            try await outbox.remove(key: item.key)
            // The bot's feedback: of a protected chat only this device knows the result went.
            if item.sealed == true, let result = item.bot_result { inlineSent(result, conversation: item.conversation) }
            // Removing this exact persisted item is safe across navigation; only the
            // conversation message merge below requires the captured operation.
            autoResends[item.key] = nil; uploadsKept[item.key] = nil; transferMeters[item.key] = nil
            if sameAccountMount() {
                pending.removeAll { $0.key == item.key }; notify()
                // The server takes messages, and after a file the storage does too: those that waited for that need not wait
                // longer. A try of the timer sees to it itself.
                if item.kind != .words { releaseSlow(files: true) } else if !slowTrying { releaseSlow(files: false) }
            }
            guard isCurrent(sendOperation) else { if sameAccountMount() { sectionSent(sent) }; return .kept }
            if selected?.id == item.conversation { joinNewest(sent); sync?.sent(sent.map(\.id)) }
            if !sent.map(received).allSatisfy({ $0 }) { refresh() }
        } catch {
            // Cancelled by its sender while its file was going up: nothing was sent, nothing waits.
            if cancelledUploads.contains(key) {
                await dropSent(key)
                uploadsKept[key] = nil; transferMeters[key] = nil
                try? await outbox.remove(key: key)
                if sameAccountMount() { pending.removeAll { $0.key == key }; notify() }
                return .kept
            }
            let code = (error as? ChatError)?.code ?? 0
            let message = (error as? ChatError)?.message ?? Strings.Store.sendInterrupted
            let waits = (error as? ChatError)?.reason == Self.waitsForChat
            // A sticker its author has deleted (or its whole set) can never be sent: it leaves the chat, «Недавние» and
            // the panel, and the person is told why, instead of a red message that retries in vain.
            if let sticker = item.sticker, code == 404 || (error as? ChatError)?.reason == "sticker_gone" {
                try? await outbox.remove(key: item.key)
                if sameAccountMount() {
                    pending.removeAll { $0.key == item.key }
                    stickerLibrary.forget(sticker)
                    setError(Strings.Sticker.gone)
                }
                return .kept
            }
            // A protected group is removing someone's devices and nobody committed it yet: the message waits without a word, this device catches up and commits it, and it goes again.
            let removing = (error as? ChatError)?.reason == "e2ee_removal_pending"
            if removing, let chats = sealedChats, let chat = known(item.conversation), let group = sealedGroup(of: chat) {
                Task { await chats.heard(group: group) }
            }
            if sameAccountMount() {
                let uncertain = goesAgain(item, code: code, reason: (error as? ChatError)?.reason)
                // Its file went up past the socket it began with (`uploadsOfTheSystem`), and there is another by now: the message
                // goes over that one at once, and is not said to have stopped.
                let outlived = uncertain && !waits && !removing && !work.isCancelled && runID != run && connected
                // Refused: whatever the reason, nothing more is built on what was uploaded for it.
                if !uncertain { let refused = uploadsKept[item.key]; Task { [weak self] in await self?.dropSent(refused) }; uploadsKept[item.key] = nil; transferMeters[item.key] = nil }
                transferMeters[item.key]?.pause()
                // An attempt that brought the storage a part does not use up the repeats: the next one starts further on.
                if pulse.gained { autoResends[item.key] = nil }
                pending = pending.map { p in
                    guard p.key == item.key else { return p }
                    var copy = p; copy.status = outlived ? .sending : uncertain ? .uncertain : .failed; copy.error = removing || outlived ? nil : message; return copy
                }
                notify()
                // A timeout or a server error with the connection up waited for a reconnect or a tap
                // it goes again by itself, a few times and further apart (`client_message_id` makes a repeat safe).
                // The list that names the chat may have come while the message was on its way here.
                if removals.contains(key) { return .kept }
                if outlived { Task { [weak self] in await self?.transmit(item) } } else if waits { waitingForChat.insert(item.key); resendKnown() } else if uncertain { scheduleResend(item) }
            }
        }
        return .kept
    }
}

// MARK: - One's own media

extension ChatStore {
    /// What went up for a message is kept as if it had been downloaded, before the message is seen in the chat.
    func keepSent(_ key: String) async {
        guard let keeper = sentMedia else { return }
        for kept in uploadsKept[key]?.values.map({ $0 }) ?? [] { for media in kept.takeSent() { await keeper.keep(media, account: account) } }
    }
    func dropSent(_ key: String) async { await dropSent(uploadsKept[key]) }
    private func dropSent(_ kept: [String: MediaSending.Kept]?) async {
        let objects = kept?.values.flatMap(\.handedOver) ?? []
        if !objects.isEmpty { await sentMedia?.drop(objects, account: account) }
    }
}

// MARK: - Albums

extension ChatStore {
    /// Uploads an album's photos and videos one after another, those that are not on their way already (`uploadEarly`), then sends them as one (`send_album`). The upload ring shows the whole album's progress.
    fileprivate func sendAlbum(_ item: PendingMessage, _ album: [AlbumItemDraft], progress: @escaping UploadProgress, run: Int) async throws -> [Message] {
        // Where the server has the media storage, each photo and video goes there encrypted (MediaSending).
        var files: [String: [String: Any]] = [:]
        // The ring goes by the bytes, or a big video among photos would hold it still.
        let ring = AlbumRing(album.map { Double(max(1, $0.media?.byteCount ?? $0.photo?.byteCount ?? 0)) }, report: progress)
        await adoptEarly(item, album)
        // Those on their way go on beside the rest, and are waited for last.
        for index in album.indices.sorted(by: { (earlyUploads[album[$0].key] == nil ? 0 : 1, $0) < (earlyUploads[album[$1].key] == nil ? 0 : 1, $1) }) {
            let entry = album[index]
            let share: UploadProgress = { fraction in ring.moved(index, fraction) }
            try await joinEarly(entry.key, progress: share)
            // Asked for each: the one before took its time.
            if try uploadRoute(item) == .storage {
                if let media = entry.media {
                    files[entry.key] = try await MediaSending.media(media, poster: entry.poster, conversation: item.conversation, kept: await keptUpload(item, entry.key, slot: "album-\(index)-media"), request: uploadRequest, progress: share)
                } else if let photo = entry.photo {
                    let jpeg = try MediaValidation.photoBytes(base64: photo.image)
                    files[entry.key] = try await MediaSending.photo(jpeg, conversation: item.conversation, kept: await keptUpload(item, entry.key, slot: "album-\(index)-photo"), request: uploadRequest, progress: share)
                }
                // One that was up already says nothing of its way.
                share(1)
                continue
            }
            try await demoMedia?.pretendUpload(share)
            if let media = entry.media { try await uploadOpen(.media(media), of: item, progress: share) }
            if let photo = entry.photo { try await uploadOpen(.photo(id: photo.id, jpeg: try MediaValidation.photoBytes(base64: photo.image)), of: item, progress: share) }
        }
        leaveUploads(item.key)
        await keepSent(item.key)
        guard !Task.isCancelled, runID == run else { throw ChatError.server(code: 0, message: Strings.Store.sendInterrupted) }
        // Into a protected chat the album is one sealed message with every file in it (ChatStore+Sealed.swift).
        if try sealedInto(item.conversation, marked: item.sealed == true, shared: item.shared == true) != nil {
            let described = album.compactMap { files[$0.key] }
            guard described.count == album.count else { throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required") }
            try await awaitTurn(item)
            guard !Task.isCancelled else { throw ChatError.cancelled }
            uploading[item.key] = nil
            guard let sealed = try await sealedSend(item, file: nil, album: described) else { throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required") }
            return [try await client.request("send", sealed, as: MessageResponse.self).message]
        }
        let items: [[String: Any]] = album.map { entry in
            var value: [String: Any] = ["client_message_id": entry.key]
            if let file = files[entry.key] { value["file"] = file; return value }
            if let photo = entry.photo { value["photo_upload_id"] = photo.id }
            if let media = entry.media { value["media_upload_id"] = media.id }
            // The demonstration has no files to measure: it takes the picker's sizes.
            if demo != nil {
                if let width = entry.width, let height = entry.height { value["size"] = ["width": width, "height": height] }
                if let media = entry.media { value["media_preview"] = ["id": media.id, "kind": media.kind.rawValue, "name": media.name, "size": media.size, "duration": media.metadata?.duration ?? 0] as [String: Any] }
            }
            return value
        }
        var params: [String: Any] = ["conversation_id": item.conversation, "text": item.text, "items": items]
        if let reply = item.reply_to_id { params["reply_to_id"] = reply }
        ReplyParams.add(item, to: &params)
        if let mentions = item.mentions, !mentions.isEmpty {
            params["mentions"] = mentions.map(\.wire)
        }
        if let entities = item.entities, !entities.isEmpty { params["entities"] = TextEntity.payload(entities) }
        try await awaitTurn(item)
        guard !Task.isCancelled else { throw ChatError.cancelled }
        uploading[item.key] = nil
        return try await client.request("send_album", params, as: AlbumResponse.self).messages
    }

    /// Selected messages forwarded at once (`forward_messages`): in one transaction where
    /// the server has `message_selection`, one by one in their order on an older one.
    fileprivate func sendForwards(_ item: PendingMessage, _ forwards: [ForwardDraft], run: Int) async throws -> [Message] {
        try await awaitTurn(item)
        guard !Task.isCancelled, runID == run else { throw ChatError.server(code: 0, message: Strings.Store.sendInterrupted) }
        uploading[item.key] = nil
        // The device's own copies: sealed into a protected chat, plain words into an open one. One after another, in
        // their order; each has its own key, so a retry sends again only what the server does not have.
        if forwards.contains(where: { $0.content != nil }) {
            let into = try sealedInto(item.conversation, marked: item.sealed == true, shared: item.shared == true)
            var sent: [Message] = []
            for forward in forwards {
                guard let bytes = forward.content, let content = try? SealedContent(decoding: bytes) else { throw ChatError.server(code: 0, message: Strings.Chat.forwardUnavailable, reason: ChatError.lasting) }
                var params: [String: Any]
                if let target = into {
                    params = try await sealedParams(target, key: forward.key, content: content)
                } else {
                    // Out of a protected chat: the server has no message to name as the source, the words go as mine.
                    guard content.files.isEmpty else { throw ChatError.server(code: 0, message: Strings.Chat.forwardUnavailable, reason: ChatError.lasting) }
                    params = ["conversation_id": item.conversation, "text": content.sticker == nil ? content.text : "", "client_message_id": forward.key]
                    if !content.entities.isEmpty { params["entities"] = TextEntity.payload(content.entities) }
                    if let sticker = content.sticker { params["sticker"] = ["set": sticker.set, "name": sticker.name] }
                }
                sent.append(try await client.request("send", params, as: MessageResponse.self).message)
                guard runID == run else { throw ChatError.server(code: 0, message: Strings.Store.sendInterrupted) }
            }
            return sent
        }
        if selectionSupported {
            let items = forwards.map { ["message_id": $0.message_id, "client_message_id": $0.key] }
            return try await client.request("forward_messages", ["conversation_id": item.conversation, "items": items], as: AlbumResponse.self).messages
        }
        var sent: [Message] = []
        for forward in forwards {
            let params: [String: Any] = ["conversation_id": item.conversation, "text": "", "client_message_id": forward.key, "forward_message_id": forward.message_id]
            sent.append(try await client.request("send", params, as: MessageResponse.self).message)
        }
        return sent
    }

    /// The messages of the album `message` is one of, in order; the message alone when it is in none.
    public func album(of message: Message) -> [Message] {
        guard let album = message.album_id else { return [message] }
        let items = messages.filter { $0.album_id == album && $0.conversation_id == message.conversation_id }
        return items.isEmpty ? [message] : items
    }
}

/// The words of a selection (`forward_messages`).
public enum SelectionText {
    public static var tooMany: String { Strings.Store.tooManySelected }
    /// «Выбрано: 3», or what to do when nothing is.
    public static func title(_ count: Int) -> String { count == 0 ? Strings.Store.selectMessages : Strings.Store.selectedCount(count) }
    /// The queued forward of several messages: «3 пересланных сообщения».
    public static func forwarded(_ count: Int) -> String {
        Strings.Store.forwardedCount(count)
    }
}

/// How an album waiting to be sent is named where it has no picture: «3 фото», «2 видео», or «Альбом» of both.
public enum AlbumText {
    public static func label(_ album: [AlbumItemDraft]) -> String {
        let videos = album.filter { $0.media != nil }.count, photos = album.count - videos
        return videos == 0 ? Strings.Store.photosCount(photos) : photos == 0 ? Strings.Store.videosCount(videos) : Strings.Chat.album
    }
}

// MARK: - Message actions

extension ChatStore {
    /// A step of the person sent to the server. `key` names it: the same step tapped again while it is on its way is the
    /// same step, any other one goes. Steps on the same `messages` go one after another, in the order they were made.
    func runAction(_ key: String, messages ids: [String] = [], _ work: @escaping (@escaping () -> Bool) async throws -> Void) {
        guard !actionsGoing.contains(key) else { return }
        guard reachable else { setError(Strings.Store.waitConnection); return }
        let operation = scope(selected?.id)
        let current = { [weak self] in self?.isCurrent(operation) ?? false }
        actionsGoing.insert(key); notify()
        inTurn(ids) { [weak self] in
            guard let self else { return }
            do { try await work(current) }
            catch { if current() { self.error = (error as? ChatError)?.message ?? Strings.Store.actionFailed; self.errorRetry = true; self.refresh() } }
            self.actionsGoing.remove(key); self.notify()
        }
    }
    func visible(_ id: String) -> Message? { messages.first { $0.id == id && $0.conversation_id == selected?.id } }

    /// Any one emoji is a reaction, picked from the whole set (messaging Reactions.kt); otherwise the basic eight.
    public var reactionsAnySupported: Bool { client.supports("reactions_any") || demo != nil }
    /// The reaction shows on the bubble at once, and stays as tapped whatever the network does: it is kept until
    /// the server answers, also over a restart, and laid over whatever comes meanwhile (ChatStore+Wishes.swift). A refusal
    /// brings back the server's reactions.
    public func react(_ messageID: String, emoji: String) {
        guard let message = visible(messageID) else { return }
        let current = message.reactions ?? []
        let active = !current.contains { $0.emoji == emoji && $0.me }
        if active, heldBack() { return }
        // A fourth of mine replaces the oldest on the server, which the client cannot tell: that one waits for the answer.
        if active, current.filter(\.me).count >= 3 {
            // In a protected chat the limit is the app's to keep: three of mine, and a fourth is not put.
            guard !isClosed(message.conversation_id) else { return }
            if reachable, wishes.wish(messageID, .reaction) == nil { send(reaction: emoji, to: message); return }
        }
        wishReaction(message, emoji, active: active)
    }
    /// One tap sent alone, its answer awaited (a fourth of mine); without one it is kept as any other.
    private func send(reaction emoji: String, to message: Message) {
        let operation = scope(selected?.id)
        Task { [weak self] in
            guard let self else { return }
            do { _ = try await self.client.request("react", ["message_id": message.id, "emoji": emoji, "active": true], as: EmptyPayload.self) }
            catch {
                // Not done, it is kept and goes when it can; without an answer the server is only asked whether it has it.
                if let error = error as? ChatError, Self.unanswered(error) { self.wishReaction(message, emoji, active: true, tried: !Self.notDone(error)); return }
                if self.isCurrent(operation) { self.error = (error as? ChatError)?.message ?? Strings.Store.reactionFailed; self.errorRetry = true }
            }
            if self.isCurrent(operation) { self.refresh(ChatChange(event: "reaction", conversation_id: message.conversation_id, message_id: message.id)) }
            self.notify()
        }
    }
    /// The reactions as they will be once the server takes one: mine added or removed. A fourth of mine replaces the
    /// oldest on the server (messaging Reactions.MINE), which the client cannot tell, so that case waits for the answer.
    nonisolated static func reactions(_ current: [Reaction], emoji: String, active: Bool) -> [Reaction] {
        var next = current
        if active {
            guard next.filter(\.me).count < 3 else { return current }
            if let index = next.firstIndex(where: { $0.emoji == emoji }) { next[index].count += 1; next[index].me = true }
            else { next.append(Reaction(emoji: emoji, count: 1, me: true)) }
        } else if let index = next.firstIndex(where: { $0.emoji == emoji && $0.me }) {
            next[index].count -= 1; next[index].me = false
            if next[index].count <= 0 { next.remove(at: index) }
        }
        return next
    }
    public func delete(_ messageID: String, forEveryone: Bool) {
        // Anyone's message only in a group, by those with the right to delete messages.
        // Anyone's message only in a group or a community's channel, by those with the right to delete messages.
        let moderates = selected.map { $0.isShared && GroupRights.has($0.rights, GroupRights.deleteMessages) } ?? false
        guard let message = visible(messageID) else { return }
        // A call's record goes from the reader's history only, as a message deleted for me.
        let record = message.service?.call != nil && !forEveryone
        guard !forEveryone || message.sender_id == selfID || moderates, message.service == nil || moderates || record else { return }
        // An album goes as a whole, as it came.
        remove(album(of: message), forEveryone: forEveryone)
    }
    /// The message shows its new words at once and the composer is free for the next message; a refusal puts the old words
    /// back and gives the new ones back to the composer (ChatStore+Wishes.swift). `done` is called right after this returns,
    /// never inside it: a composer that waits for it has to know first that the edit was taken.
    func saveEdit(_ nativeText: String?, mentions tokens: [String: String] = [:], entities runs: [TextEntity] = [], done: ((Bool) -> Void)? = nil) -> Bool {
        guard let message = editing else { return false }
        let raw = nativeText ?? editText
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // The edit replaces the formatting too: what the composer shows is what stays.
        let shown = nativeText != nil ? runs : raw == message.text ? (message.entities ?? []) : []
        let entities = formattingSupported ? TextEntity.trimmed(shown, in: raw) : []
        guard !value.isEmpty || message.photo_id != nil || message.media != nil else { return false }
        guard value.unicodeScalars.count <= OutboxLimits.textCodePoints else { setError(Strings.Error.messageTooLong); return false }
        let link = linkChoice()
        // The edit replaces the text with its entities: the people it named stay named where their names still are.
        let old = message.text as NSString
        var known = tokens
        for mention in message.mentions ?? [] where mention.offset >= 0 && mention.offset + mention.length <= old.length {
            known[old.substring(with: NSRange(location: mention.offset, length: mention.length))] = mention.user_id
        }
        // A role stays a role: the mention of me the server put at its place is its echo, not a name typed.
        for role in message.role_mentions ?? [] where role.offset >= 0 && role.offset + role.length <= old.length {
            known[old.substring(with: NSRange(location: role.offset, length: role.length))] = Mention.role(role.role_id)
        }
        let mentions = MentionScan.find(in: value, tokens: known)
        // Kept on the device and shown at once; it goes now or when the connection is back (ChatStore+Wishes.swift).
        guard wishEdit(message, text: value, entities: entities, mentions: mentions, link: link.link, noLink: link.off) else { return false }
        resetLink()
        editsKept[message.id] = nil
        editing = nil; editText = ""
        leaveEdit(message.conversation_id, value)
        notify()
        // The caller first hears that the words were taken.
        if let done { Task { done(true) } }
        return true
    }
    /// `target` nil forwards to Saved Messages (created on demand).
    public func forward(_ messageID: String, to target: Conversation?) {
        guard let source = visible(messageID) else { return }
        forward(sources: album(of: source), to: target)
    }
    /// Selected messages forwarded at once, in the chat's order; an album goes whole (`forward_messages`).
    public func forward(_ messageIDs: [String], to target: Conversation?) {
        let sources = selection(messageIDs)
        guard !sources.isEmpty else { return }
        guard sources.count <= OutboxLimits.selected else { setError(SelectionText.tooMany); return }
        forward(sources: sources, to: target)
    }
    /// The server forwards and deletes selected messages at once (`message_selection`); without it they go one by one.
    public var selectionSupported: Bool { client.supports("message_selection") || demo != nil }
    /// The messages of a selection as they will be acted on: visible ones, albums whole, in the chat's order.
    public func selection(_ messageIDs: [String]) -> [Message] {
        var seen = Set<String>(), result: [Message] = []
        for id in messageIDs {
            guard let message = visible(id), message.service == nil else { continue }
            for item in album(of: message) where seen.insert(item.id).inserted { result.append(item) }
        }
        return result.sorted { ChatIDs.before($0.id, $1.id) }
    }
    /// Whether every message of a selection may be deleted for everyone: one's own, or anyone's by a group's moderator.
    public func canDeleteForEveryone(_ messageIDs: [String]) -> Bool {
        // Anyone's message only in a group or a community's channel, by those with the right to delete messages.
        let moderates = selected.map { $0.isShared && GroupRights.has($0.rights, GroupRights.deleteMessages) } ?? false
        let items = selection(messageIDs)
        return !items.isEmpty && items.allSatisfy { $0.sender_id == selfID || moderates } && selected?.is_saved != true
    }
    /// Selected messages deleted at once: all of them or, if the server refuses one, none (`delete_messages`).
    public func delete(_ messageIDs: [String], forEveryone: Bool) {
        let items = selection(messageIDs)
        guard !items.isEmpty, !forEveryone || canDeleteForEveryone(messageIDs) else { return }
        guard items.count <= OutboxLimits.selected else { setError(SelectionText.tooMany); return }
        remove(items, forEveryone: forEveryone)
    }
    /// They leave the screen at once; the server hears of it now or when the connection is back (ChatStore+Wishes.swift).
    private func remove(_ items: [Message], forEveryone: Bool) {
        guard !items.isEmpty else { return }
        wishDeletion(items, forEveryone: forEveryone)
    }
    /// Shared media can refer to a message outside the loaded history window.
    public func forwardMedia(_ messageID: String, to target: Conversation?) {
        guard infoOpen, let source = infoItems.first(where: { $0.id == messageID && $0.conversation_id == selected?.id }) else { return }
        forward(sources: [source], to: target)
    }
    /// An album is forwarded item by item, in its order.
    private func forward(sources: [Message], to target: Conversation?) {
        runAction("forward:\(target?.id ?? ""):" + sources.map(\.id).joined(separator: ",")) { [weak self] current in
            guard let self else { return }
            let destination: Conversation
            if let target { destination = target }
            else if let saved = self.saved { destination = saved }
            else { destination = self.taken(try await self.client.request("create", ["user_id": self.selfID], as: ConversationResponse.self).conversation) }
            guard current() else { return }
            // Into a protected chat, or out of one, the copies are this device's own messages (ChatStore+Sealed.swift):
            // what each says is taken now, while it is at hand.
            if self.forwardsByHand(sources, to: destination) {
                var forwards: [ForwardDraft] = []
                for source in sources {
                    guard var content = self.forwardable(source), let chat = self.conversations.first(where: { $0.id == source.conversation_id }) ?? self.selected,
                          // A file leaves a protected chat only sealed: the server gives it to an open chat's readers by other rules.
                          self.sealsInto(destination) || content.files.isEmpty else { self.setError(Strings.Chat.forwardUnavailable); return }
                    let earlier = source.forward_sender_name.flatMap { $0.isEmpty ? nil : $0 }
                    let safeName: String?
                    if let earlier {
                        safeName = earlier
                    } else if source.sender_id == self.selfID {
                        safeName = nil
                    } else {
                        safeName = self.publicDisplayName(userID: source.sender_id, accountID: source.sender_account_id, fallback: source.sender_name ?? chat.name, in: chat)
                    }
                    content.forward = .init(fromName: safeName)
                    guard let encoded = try? content.encoded() else { self.setError(Strings.Chat.forwardUnavailable); return }
                    forwards.append(ForwardDraft(key: ChatIDs.messageKey(), message_id: source.id, content: encoded))
                }
                // Out of a protected chat the copies wait in the plain queue, whose entry is small: a long selection
                // is forwarded in parts.
                if !self.sealsInto(destination), forwards.reduce(0, { $0 + ($1.content?.count ?? 0) }) > OutboxLimits.manifestBytes / 3 {
                    self.setError(SelectionText.tooMany); return
                }
                self.open(destination)
                var item = PendingMessage(key: forwards[0].key, conversation: destination.id, conversation_name: destination.name, is_saved: destination.is_saved, text: "",
                                          displayText: sources.count == 1 ? messageText(sources[0]) : SelectionText.forwarded(sources.count), status: .sending)
                item.forwards = forwards
                self.deliverForward(item)
                return
            }
            self.open(destination)
            // Several go as one entry of the queue, in their order (`forward_messages`).
            if sources.count == 1, let source = sources.first {
                let key = ChatIDs.messageKey()
                self.keepForwards(key, sources, to: destination)
                self.deliverForward(PendingMessage(key: key, conversation: destination.id, conversation_name: destination.name, is_saved: destination.is_saved, text: "",
                                            forward_message_id: source.id, displayText: messageText(source), status: .sending))
            } else {
                let forwards = sources.map { ForwardDraft(key: ChatIDs.messageKey(), message_id: $0.id) }
                self.keepForwards(forwards[0].key, sources, to: destination)
                var item = PendingMessage(key: forwards[0].key, conversation: destination.id, conversation_name: destination.name, is_saved: destination.is_saved, text: "",
                                          displayText: SelectionText.forwarded(sources.count), status: .sending)
                item.forwards = forwards
                self.deliverForward(item)
            }
        }
    }
    /// The forward is opened and queued; its delivery is the queue's business and holds nothing else up.
    private func deliverForward(_ item: PendingMessage) { Task { [weak self] in await self?.transmitKeepingDraft(item) } }
    /// Blocks or unblocks the open chat's person. Shown at once; a failure puts it back and is said in an alert: nobody may
    /// go on believing that someone is blocked who is not.
    public func block() {
        guard let selected, !selected.is_saved else { return }
        guard connected else { blockFailed(Strings.Store.waitConnection); return }
        let user = selected.peer_id, blocked = !selected.blocked
        Task { [weak self] in
            do { try await self?.setBlocked(user, blocked) }
            catch { if let self, !self.ended { self.blockFailed((error as? ChatError)?.message ?? Strings.Error.checkConnection) } }
        }
    }
    private func blockFailed(_ reason: String) {
        if let onNotice { onNotice(Strings.Store.blockFailed, reason) } else { setError(Strings.Store.blockFailed + " " + reason) }
    }
    public func report(_ target: ReportTarget, reason: ReportReason) {
        guard reportsSupported else { return }
        var target = target
        if !client.supports("report_spaces") {
            // An older server takes a community by its id as a chat, and no member of one.
            if case .member = target { return }
            if case .space(let id) = target { target = .conversation(id) }
        }
        if case .message(let id) = target, let message = visible(id), message.sender_id == selfID { return }
        let what = target.params.map { $0.key + "=\($0.value)" }.sorted().joined(separator: "&")
        runAction("report:" + reason.rawValue + ":" + what) { [weak self] current in
            guard let self else { return }
            var params = target.params; params["reason"] = reason.rawValue
            if case .message(let id) = target {
                let evidence = await self.reportEvidence(id)
                guard current() else { return }
                if !evidence.isEmpty { params["evidence"] = evidence }
            }
            _ = try await self.client.request("report", params, as: EmptyPayload.self)
            guard current() else { return }
            self.onNotice?(Reports.sentTitle, Reports.sentText)
        }
    }
}

// MARK: - People search, in-chat search, list search

extension ChatStore {
    func debounced(_ key: String, _ delay: TimeInterval = 0.3, _ work: @escaping () async -> Void) {
        debounce[key]?.cancel()
        debounce[key] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, self != nil else { return }
            await work()
        }
    }

    public func query(_ text: String) {
        if messageSearch { setSearchQuery(String(text.prefix(128))) }
    }

    func setSearchQuery(_ text: String) {
        searchQuery = text; searchResults = []; searchCursor = ""; searchError = ""; searchPaging = false
        searchGeneration += 1
        let version = searchGeneration
        let term = text.trimmingCharacters(in: .whitespaces)
        // A protected chat is searched on this device (ChatStore+Sealed.swift), with or without a connection; what was sent
        // before it turned protected is still the server's to find.
        let onDevice = selected?.isProtected == true && sealedArchive != nil
        guard let id = selected?.id, messageSearch, !term.isEmpty, reachable || onDevice else { searchBusy = false; notify(); return }
        searchBusy = true; notify()
        debounced("search") { [weak self] in
            guard let self, version == self.searchGeneration else { return }
            // Both at once: what the device finds shows without waiting for the server.
            let asked: Task<MessagePage, Error>? = self.reachable ? Task { try await self.client.request("search_messages", ["conversation_id": id, "query": term], as: MessagePage.self) } : nil
            if onDevice {
                let kept = await self.sealedSearch(term, conversation: id)
                guard version == self.searchGeneration else { return }
                self.searchResults = kept.sorted { ChatIDs.before($1.id, $0.id) }; self.notify()
            }
            do {
                if let page = try await asked?.value, version == self.searchGeneration {
                    let known = Set(self.searchResults.map(\.id)), open = page.messages.filter { !known.contains($0.id) && self.isOpenRow($0) }
                    self.searchResults = (self.searchResults + open).sorted { ChatIDs.before($1.id, $0.id) }; self.searchCursor = page.next_cursor ?? ""
                }
            } catch { if version == self.searchGeneration { self.searchError = (error as? ChatError)?.message ?? Strings.Store.searchUnavailable } }
            if version == self.searchGeneration { self.searchBusy = false; self.notify() }
        }
    }
    /// What the server may still find and list of a chat: in a protected one, what was open before that began.
    func isOpenRow(_ message: Message) -> Bool { message.sealed == nil && !covers(message.conversation_id, message.id) }
    func covers(_ conversation: String, _ message: String) -> Bool { guardsChats && protectedChats.covers(conversation, message) }

    func retrySearch() { if messageSearch { setSearchQuery(searchQuery) } }
    public func searchMore() {
        guard let id = selected?.id, messageSearch, !searchCursor.isEmpty, !searchBusy, !searchPaging, connected else { return }
        let version = searchGeneration, term = searchQuery.trimmingCharacters(in: .whitespaces), page = searchCursor
        searchPaging = true; searchBusy = true; notify()
        Task { [weak self] in
            guard let self else { return }
            do {
                let next = try await self.client.request("search_messages", ["conversation_id": id, "query": term, "cursor": page], as: MessagePage.self)
                if version == self.searchGeneration { self.searchResults = MessageMerge.merge(self.searchResults, next.messages.filter(self.isOpenRow)).reversed(); self.searchCursor = next.next_cursor ?? "" }
            } catch { if version == self.searchGeneration { self.searchError = (error as? ChatError)?.message ?? Strings.Store.searchUnavailable } }
            if version == self.searchGeneration { self.searchPaging = false; self.searchBusy = false; self.notify() }
        }
    }
    public var searchHasMore: Bool { !searchCursor.isEmpty }

    public func setListQuery(_ text: String) {
        let text = String(text.prefix(128))
        listQuery = text; listPeople = []; listHits = []; listCursor = ""; listError = ""; listPaging = false
        listGeneration += 1
        let version = listGeneration
        let term = text.trimmingCharacters(in: .whitespaces)
        // The device looks through its protected chats without a connection too.
        let asks = chatListReady
        listBusy = !term.isEmpty && (asks || sealedArchive != nil)
        notify()
        guard listBusy else { return }
        debounced("list") { [weak self] in
            guard let self, version == self.listGeneration else { return }
            // The people, the server's messages and the device's are looked for at once, and each shows as it comes.
            let people = Task { () -> String? in
                guard asks, term.count >= 2 else { return nil }
                do {
                    let users = try await self.client.request("search", ["query": String(term.prefix(64))], as: UsersResponse.self)
                    if version == self.listGeneration { self.listPeople = self.withPersonalMatches(users.users, term: term); self.notify() }
                    return nil
                } catch { return (error as? ChatError)?.message ?? Strings.Store.searchUnavailable }
            }
            let hits = Task { () -> String? in
                guard asks else { return nil }
                do {
                    let found = try await self.client.request("search_all", ["query": term, "communities": true], as: HitsResponse.self)
                    if version == self.listGeneration {
                        self.showHits(found.messages.filter { !self.covers($0.conversation_id, $0.id) }, onDevice: false); self.listCursor = found.next_cursor ?? ""
                    }
                    return nil
                } catch { return (error as? ChatError)?.message ?? Strings.Store.searchUnavailable }
            }
            let kept = await self.sealedSearch(term, conversation: nil).map { ChatListHit(id: $0.id, conversation_id: $0.conversation_id, sender_id: $0.sender_id, text: listPreview($0), created_at: $0.created_at) }
            if version == self.listGeneration, !kept.isEmpty { self.showHits(kept, onDevice: true) }
            let peopleFailure = await people.value, hitsFailure = await hits.value
            guard version == self.listGeneration else { return }
            let failure = peopleFailure ?? hitsFailure
            if let failure { self.listError = failure }
            self.listBusy = false; self.notify()
        }
    }
    /// Adds what one search found to the other's, the newest first. The device's own line of a message goes before the server's.
    private func showHits(_ found: [ChatListHit], onDevice: Bool) {
        let first = onDevice ? found : listHits, second = onDevice ? listHits : found
        let known = Set(first.map(\.id))
        listHits = (first + second.filter { !known.contains($0.id) }).sorted { $0.created_at == $1.created_at ? ChatIDs.before($1.id, $0.id) : $0.created_at > $1.created_at }
        notify()
    }
    public func listSearchMore() {
        guard chatListReady, !listCursor.isEmpty, !listBusy, !listPaging else { return }
        let version = listGeneration, term = listQuery.trimmingCharacters(in: .whitespaces), page = listCursor
        listPaging = true; listBusy = true; notify()
        Task { [weak self] in
            guard let self else { return }
            do {
                let found = try await self.client.request("search_all", ["query": term, "cursor": page, "communities": true], as: HitsResponse.self)
                if version == self.listGeneration {
                    let known = Set(self.listHits.map(\.id))
                    self.listHits += found.messages.filter { !known.contains($0.id) && !self.covers($0.conversation_id, $0.id) }
                    self.listCursor = found.next_cursor ?? ""
                }
            } catch { if version == self.listGeneration { self.listError = (error as? ChatError)?.message ?? Strings.Store.searchUnavailable } }
            if version == self.listGeneration { self.listPaging = false; self.listBusy = false; self.notify() }
        }
    }
    public var listHasMore: Bool { !listCursor.isEmpty }
}

// MARK: - Folders and list actions

extension ChatStore {
    func loadFolders() {
        folderGeneration += 1
        let version = folderGeneration
        guard chatListReady || (connected && client.supports("chat_list")) else { return }
        Task { [weak self] in
            guard let self else { return }
            if let data = try? await self.client.request("folders", [:], as: FoldersResponse.self), version == self.folderGeneration { self.folders = data.folders; self.foldersKnown = true; self.folderError = ""; self.notify() }
        }
    }
    private func runFolder(_ op: String, _ params: [String: Any]) {
        // As `loadFolders`: folders are set up from the profile too, while the chats stand in another tab.
        guard chatListReady || (connected && client.supports("chat_list")) else { folderError = Strings.Store.waitConnection; notify(); return }
        folderGeneration += 1
        let version = folderGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await self.client.request(op, params, as: FoldersResponse.self)
                if version == self.folderGeneration { self.folders = data.folders; self.foldersKnown = true; self.folderError = "" }
            } catch { if version == self.folderGeneration { self.folderError = (error as? ChatError)?.message ?? Strings.Store.folderFailed } }
            self.notify()
        }
    }
    public func saveFolder(_ draft: FolderDraft) { runFolder("save_folder", draft.params) }
    public func deleteFolder(_ id: String) { guard ChatIDs.isDigits(id) else { return }; runFolder("delete_folder", ["folder_id": id]) }
    public func reorderFolders(_ ids: [String]) { guard ids.allSatisfy({ ChatIDs.isDigits($0) }) else { return }; runFolder("reorder_folders", ["ids": ids]) }

    /// Optimistic; the following list sync restores the server truth on failure.
    public func listAction(_ action: ChatListAction, id: String, text: String) {
        guard let conversation = conversations.first(where: { $0.id == id }), let command = ListCommands.command(action, conversation: conversation, text: text), chatListReady else { return }
        let run = runID, mount = mountRevision
        // The same field changed from the chat's profile a moment ago: this is the newer word on it.
        forgetWish(id, command.op)
        if command.removes { conversations.removeAll { $0.id == id }; drafts[id] = nil; forgetMedia(of: id) }
        else { conversations = conversations.map { c in guard c.id == id else { return c }; var copy = c; command.patch?(&copy); return copy } }
        publishUnread(); notify()
        inTurn([command.op + ":" + id]) { [weak self] in
            guard let self else { return }
            let current = { self.runID == run && self.mountRevision == mount }
            do { _ = try await self.client.request(command.op, command.requestParams, as: EmptyPayload.self) }
            catch { if current() { self.setError((error as? ChatError)?.message ?? Strings.Store.chatChangeFailed) } }
            if current() { self.refresh(); if action == .deleteChat { self.loadFolders() } }
        }
    }
}

// MARK: - Info page (media, pin, mute)

extension ChatStore {
    public func info() { guard selected != nil else { return }; infoOpen = true; reloadInfo(); notify() }
    public func closeInfo() { infoOpen = false; closeInfoState(); notify() }
    func closeInfoState() { infoGuard.invalidate(); infoBusyFlag = false; infoBusy = false; infoItems = []; infoCursor = ""; infoError = ""; infoSealedBefore = nil; infoSealedDone = false }
    public func mediaCategory(_ category: MediaCategory) { guard infoTab != category else { return }; infoTab = category; reloadInfo(); notify() }
    /// «Ссылки» in a chat's profile: the server lists messages with links (`conversation_media`).
    public var linksSupported: Bool { client.supports("media_links") || demo != nil }
    /// «Приложения» in a chat's profile: the server lists the messages with an app (`conversation_media`, `apps`).
    public var appsTabSupported: Bool { client.supports("media_apps") || demo != nil }
    public func mediaRetry() { loadInfo(more: false) }
    public func mediaMore() { loadInfo(more: true) }
    func reloadInfo() { closeInfoState(); if infoOpen, selected != nil, (connected && mediaSupported) || sealedInfo != nil { loadInfo(more: false) } }

    /// The archive and the kind to read from it, when the open chat is protected and this list is kept on the device.
    private var sealedInfo: (archive: SealedArchive, kind: UInt32)? {
        guard let chat = selected, chat.isProtected, let archive = sealedArchive, let kind = SealedArchive.Kind.of(infoTab) else { return nil }
        return (archive, kind)
    }

    private func loadInfo(more: Bool) {
        // What a protected chat holds is listed by this device: the server sees no files or links in it. Its own
        // list follows — of what was sent before protection began.
        if let sealed = sealedInfo, !infoSealedDone, let id = selected?.id, infoOpen, !infoBusyFlag {
            let scope = InfoRequestScope(conversation: id, socket: runID, category: infoTab.rawValue, open: infoOpen)
            let token = infoGuard.begin(scope)
            let before = infoSealedBefore, limit = 60
            infoBusyFlag = true; infoBusy = true; infoError = ""; notify()
            Task { [weak self] in
                let page = await Task.detached { sealed.archive.tagged(conversation: id, kind: sealed.kind, before: before, limit: limit).map(\.message) }.value
                guard let self else { return }
                guard self.infoGuard.current(token, InfoRequestScope(conversation: self.selected?.id ?? "", socket: self.runID, category: self.infoTab.rawValue, open: self.infoOpen)) else { return }
                let known = Set(self.infoItems.map(\.id))
                self.infoItems += page.filter { !known.contains($0.id) }
                self.infoSealedBefore = page.last?.id ?? before
                self.infoSealedDone = page.count < limit
                self.infoBusyFlag = false; self.infoBusy = false
                self.notify()
                // Read through: the server's part begins at once, so a short list does not stop at the archive's end.
                if self.infoSealedDone { self.loadInfo(more: false) }
            }
            return
        }
        guard let id = selected?.id, connected, mediaSupported, infoOpen, !infoBusyFlag, !(more && infoCursor.isEmpty) else { return }
        let scope = InfoRequestScope(conversation: id, socket: runID, category: infoTab.rawValue, open: infoOpen)
        let token = infoGuard.begin(scope)
        let next = more ? infoCursor : ""
        // Opened again: what was there the last time until the server says what is there now.
        let key = selected?.isProtected == true ? nil : Self.mediaKey(id, infoTab)
        if !more, infoItems.isEmpty, let key, let kept = memory.recall(key, as: [Message].self) { infoItems = kept }
        infoBusyFlag = true; infoBusy = true; infoError = ""; notify()
        Task { [weak self] in
            guard let self else { return }
            let current = { self.infoGuard.current(token, InfoRequestScope(conversation: self.selected?.id ?? "", socket: self.runID, category: self.infoTab.rawValue, open: self.infoOpen)) }
            do {
                var params: [String: Any] = ["conversation_id": id, "category": self.infoTab.rawValue]
                if !next.isEmpty { params["cursor"] = next }
                let data = try await self.client.request("media", params, as: MessagePage.self)
                guard current() else { return }
                // After the archive's part of a protected chat the server's is added to it, never in its place; a
                // sealed message is the archive's to list.
                let listed = self.selected?.isProtected == true ? data.messages.filter(self.isOpenRow) : data.messages
                if more || self.infoSealedDone { let known = Set(self.infoItems.map(\.id)); self.infoItems += listed.filter { !known.contains($0.id) } } else { self.infoItems = listed }
                if !more, let key { self.memory.keep(listed, key) }
                self.infoCursor = data.next_cursor ?? ""
            } catch { if current() { self.infoError = (error as? ChatError)?.message ?? Strings.Store.attachmentsFailed } }
            if current() { self.infoBusyFlag = false; self.infoBusy = false }
            self.notify()
        }
    }
    static func mediaKey(_ conversation: String, _ category: MediaCategory) -> String { "media:\(conversation):\(category.rawValue)" }
    /// Something of the chat was deleted: its kept lists of shared media may have it.
    func forgetMedia(of conversation: String) { memory.forget(prefix: "media:\(conversation):") }
    /// The first page of a dialog's attachments as last read, without what is hidden here since.
    public func knownMedia(_ conversation: String, category: MediaCategory) -> [Message] {
        wishes.withoutDeleted(memory.recall(Self.mediaKey(conversation, category), as: [Message].self) ?? []).filter { !covers($0.conversation_id, $0.id) }
    }
    public var infoHasMore: Bool { !infoCursor.isEmpty || (sealedInfo != nil && !infoSealedDone) }
    /// A page of a dialog's attachments without opening it: a profile shown outside the chat must not mark anything read.
    public func conversationMedia(_ conversation: String, category: MediaCategory, cursor: String = "") async throws -> MessagePage {
        guard connected else { throw ChatError.server(code: 0, message: Strings.Store.notConnected) }
        guard mediaSupported else { throw ChatError.server(code: 0, message: Strings.Store.attachmentsLater) }
        var params: [String: Any] = ["conversation_id": conversation, "category": category.rawValue]
        if !cursor.isEmpty { params["cursor"] = cursor }
        var page = try await client.request("media", params, as: MessagePage.self)
        page.messages = page.messages.filter { !covers($0.conversation_id, $0.id) }
        if cursor.isEmpty, known(conversation)?.isProtected != true { memory.keep(page.messages, Self.mediaKey(conversation, category)) }
        page.messages = wishes.withoutDeleted(page.messages)
        return page
    }

    /// Pin or mute the open conversation; `requested` nil toggles.
    public func setConversationPreference(_ op: String, _ requested: Bool?) {
        guard let selected, !selected.is_saved, connected, preferencesSupported, op == "pin" || op == "mute" else { return }
        let value = requested ?? !(op == "pin" ? selected.is_pinned == true : selected.is_muted == true)
        let run = runID, id = selected.id
        infoError = ""
        Task { [weak self] in
            do { try await self?.setPreference(op, conversation: id, value) } catch {
                guard let self, self.runID == run, self.selected?.id == id else { return }
                self.infoError = (error as? ChatError)?.message ?? Strings.Store.settingFailed; self.notify()
            }
        }
    }
    public func mediaJump(_ messageID: String) {
        guard infoOpen, infoItems.contains(where: { $0.id == messageID && $0.conversation_id == selected?.id }) else { return }
        let conversation = selected?.id, intent = intentRevision
        infoOpen = false; closeInfoState(); notify()
        Task { [weak self] in
            guard let self else { return }
            do { try await self.jumpTo(messageID) }
            catch { if self.selected?.id == conversation, self.intentRevision == intent, self.active { self.setError((error as? ChatError)?.message ?? Strings.Store.openMessageFailed) } }
        }
    }
}
