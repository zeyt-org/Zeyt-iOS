import Foundation
import ZeytCrypto

/// Protected personal chats in the store. The server gives a protected chat's messages as
/// blocks with no words; the store has libzeyt open each one (`SealedChats`) and lays what it says over the message,
/// after which every screen reads it as any other. What is sent into such a chat is sealed first. Nothing of this is
/// written to the plain history cache.
extension ChatStore {
    /// The app gives the engine once this device is confirmed, and takes it back when the account signs out.
    public func useSealed(_ chats: SealedChats?, archive: SealedArchive? = nil) {
        // The archive alone was here (`readKept`), and the chat on the screen has it already.
        let shown = sealedChats == nil && sealedArchive != nil && !messages.isEmpty
        sealedChats = chats
        sealedAbsent = []
        ahead.spans = [:]
        sealedArchive = chats == nil ? nil : archive
        sealedOutbox?.use(sealedArchive)
        sealedFailed = [:]; sealedAccountsAsked = []; sealedKept = []; sealedDraftsOpening = []; sealedKeyChecked = []
        if chats == nil { sealedKeyHolds = [:]; sealedKeyLines = [:]; sealedBackfillDone = []; reserveFound = [:] }
        if chats == nil {
            sealedOpened = [:]; sealedSenders = [:]; sealedOpening = []; sealedReactionSets = [:]; sealedReactionsMine = []; sealedReactionTries = [:]; sealedReactionNewest = [:]; sealedUnsure = [:]
            // What waited to be sent into a protected chat stays in the archive, out of this session's sight.
            pending.removeAll { $0.sealed == true }
            hideSealedWishes()
        } else if sealedArchive != nil {
            sealedRestoreQueue(after: sealedRestoreDrafts())
            restoreSealedWishes()
            restorePersonalNames()
            sealedBackfillKick()
            if let open = selected, open.isProtected, !historyFresh, !shown { sealedShowKept(open.id, before: history.messages(open.id)) }
        }
        overlaySealed(); overlaySealedRows()
        // Personal names are sealed records of the account's own group (ChatStore+PersonalNames.swift).
        if chats == nil { forgetPersonalNames() } else { personalOpened = [:]; openPersonalNotes() }
        sealedLooked = []
        sealedLook()
        if connected { sealedConnected() }
        readAhead()
        notify()
    }

    /// What this device kept of its protected chats, before the server has said that the device still counts: without a
    /// network that answer does not come, and the chats are read all the same. Reading and the queue only: there is no
    /// engine, so nothing is opened anew and nothing goes (`sealing`). `useSealed` follows with the answer.
    public func readKept(_ archive: SealedArchive) {
        guard demo == nil, sealedChats == nil, sealedArchive == nil else { return }
        sealedArchive = archive
        sealedAbsent = []
        ahead.spans = [:]
        sealedOutbox?.use(archive)
        sealedRestoreQueue(after: sealedRestoreDrafts(send: false))
        restoreSealedWishes()
        restorePersonalNames()
        if let open = selected, open.isProtected, !historyFresh { sealedShowKept(open.id, before: history.messages(open.id)) }
        overlaySealed(); overlaySealedRows()
        notify()
    }

    /// The engine learns which chat is on the screen: its groups go before the rest.
    func sealedLook() {
        guard let chats = sealedChats else { return }
        let groups = selected?.generations?.map(\.group_id) ?? []
        guard groups != sealedLooked else { return }
        sealedLooked = groups
        chats.look(at: Set(groups.compactMap { Data(base64Encoded: $0) }))
    }

    /// This device reads protected chats: its keys are confirmed and the engine is here.
    public var sealedReady: Bool { sealedChats != nil }

    /// What is written into the chat goes sealed. In the demonstration nothing leaves the device and it holds no keys:
    /// its protected chat shows the screens, and what is written there goes as in any of its chats.
    func sealsInto(_ conversation: Conversation?) -> Bool {
        conversation?.isProtected == true && (guardsInDemo || !(demo != nil && sealedChats == nil))
    }

    /// How a person's words may go into a chat.
    enum Sealing { case open, sealed(Conversation), waits }

    /// The one decision about that. A chat this device has seen protected, and whatever was queued for one (`marked`),
    /// goes sealed or not at all. Into a personal chat nothing goes until this device has its row and knows that it
    /// never was one; a group's or a channel's (`shared`) need no row.
    func sealing(_ id: String, marked: Bool = false, shared: Bool = false) -> Sealing {
        let row = known(id)
        if sealsInto(row), let row {
            // The keys are still being checked (`readKept`): it waits for them in the queue.
            if guardsChats, sealedChats == nil, sealedArchive != nil { return .waits }
            return .sealed(row)
        }
        guard guardsChats else { return .open }
        if marked || protectedChats.holds(id) { return .waits }
        // A group just made may be protected in a moment (`protectNewGroup`).
        if groupSettles(id) || groupsGone[id] != nil { return .waits }
        // Only community sections/channels are guaranteed non-E2EE; groups may be protected and must wait for ready/row.
        if row?.isSection ?? shared { return .open }
        return row != nil && protectedChats.ready ? .open : .waits
    }

    /// The chat as this device knows it: from the list, on the screen, or as last seen in this run.
    func known(_ id: String) -> Conversation? {
        conversations.first { $0.id == id } ?? (chosen?.id == id ? chosen : nil) ?? seenChats[id]
    }

    /// A chat the server gave outside the list: as this device knows it, and known from now on.
    @discardableResult func taken(_ given: Conversation) -> Conversation {
        guard guardsChats else { return given }
        let chat = protectedChats.taken([given])[0]
        seenChats[chat.id] = chat
        return chat
    }

    /// The chat is protected, or nothing says that it is not.
    func isClosed(_ id: String) -> Bool { if case .open = sealing(id) { return false }; return true }

    /// Not now, and nothing was sent: it goes by itself once the chat is known.
    static var waits: ChatError { .server(code: 0, message: Strings.Store.sendInterrupted, reason: waitsForChat) }
    static let waitsForChat = "e2ee_waits"

    /// The list came, or a message began to wait just after it: what waited for its chat goes.
    func resendKnown() {
        let waiting = pending.filter { item in
            guard item.status == .uncertain, waitingForChat.contains(item.key) else { return false }
            if case .waits = sealing(item.conversation, marked: item.sealed == true, shared: item.shared == true) { return false }
            return true
        }
        // On their way again from this moment (`resendsDue`): one written after them does not go first (`awaitTurn`).
        for item in waiting {
            waitingForChat.remove(item.key); resendsDue.insert(item.key)
            Task { [weak self] in self?.resendsDue.remove(item.key); await self?.transmit(item) }
        }
    }

    /// The last thing before any request leaves: nothing a person wrote goes to a protected chat in the open, whoever
    /// asks for it and whatever was decided before.
    func mayLeave(_ op: String, _ params: [String: Any]) throws {
        guard guardsChats else { return }
        let sealed = params["sealed"] != nil
        let chats: [String]
        switch op {
        case "send": chats = sealed ? [] : [params["conversation_id"] as? String ?? ""]
        case "send_album", "forward_messages": chats = [params["conversation_id"] as? String ?? ""]
        case "save_draft": chats = sealed || (params["text"] as? String ?? "").isEmpty ? [] : [params["conversation_id"] as? String ?? ""]
        case "scheduled_edit": chats = params["text"] == nil ? [] : [params["conversation_id"] as? String ?? ""]
        case "schedule_message":
            let message = params["message"] as? [String: Any] ?? [:]
            chats = message["sealed"] != nil ? [] : [message["conversation_id"] as? String ?? ""]
        case "story_share": chats = params["conversation_ids"] as? [String] ?? []
        case "edit", "react":
            // One this run has not seen was found from the chat on the screen.
            chats = sealed ? [] : (seenMessages[params["message_id"] as? String ?? ""] ?? chosen?.id).map { [$0] } ?? []
        case "vote_poll", "close_poll":
            chats = (seenMessages[params["message_id"] as? String ?? ""] ?? chosen?.id).map { [$0] } ?? []
        case "group_edit":
            let openProfile = params["sealed_profile"] == nil
                && (params["title"] != nil || params["about"] != nil || params["photo_upload_id"] != nil || params["remove_photo"] != nil)
            chats = openProfile ? [params["conversation_id"] as? String ?? ""] : []
        case "link_preview": chats = chosen.map { [$0.id] } ?? []
        // A bot's mini-app answers only into an open chat: a bot is never in a protected one.
        case "bot_web_app_data": chats = [params["conversation_id"] as? String ?? ""]
        default: return
        }
        if op != "group_edit", chats.contains(where: { groupSettles($0) || groupsGone[$0] != nil }) { throw Self.waits }
        for id in chats where protectedChats.holds(id) || sealsInto(known(id)) || (!protectedChats.ready && known(id)?.isSection != true) {
            throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required")
        }
    }

    /// The connection is back: the groups catch up, and what did not open before is tried again.
    public func sealedConnected() {
        resumeSettling()
        guard let chats = sealedChats else { return }
        let copies = features.contains("mls_copies"), sync = features.contains("mls_sync"), archive = features.contains("key_replace")
        let seen = conversations.compactMap(\.last_at).max()
        Task {
            await chats.connected(copies: copies, sync: sync, archive: archive, seen: seen)
            await MainActor.run {
                if self.sealedChats === chats { self.sealedSettled?() }
                self.sealedRetry(); self.sealedBackfillKick(); self.sealedSettleUnchecked()
                if let open = self.selected { self.checkPeerKey(open.id, again: true) }
                self.sealedBringBack(self.conversations.map(\.id))
                // Those of protected chats may go now: the groups are up to now.
                self.sendWishes(anew: true)
            }
        }
    }

    /// Something was written to a group's log (`mls`).
    func sealedHeard(group: Data) {
        guard let chats = sealedChats else { return }
        Task {
            await chats.heard(group: group)
            await MainActor.run {
                self.sealedRetry()
                // Another member's commit: the group chat's service lines.
                if let chat = self.conversations.first(where: { $0.generations?.contains { Data(base64Encoded: $0.group_id) == group } == true }) {
                    self.refreshGroupLines(chat.id)
                    self.sealedBringBack([chat.id])
                }
            }
        }
    }

    /// What waited to be sent into protected chats when the app closed: the archive has it once the keys are here.
    /// `drafts`: what was being written there is back first; the caption of a send that did not come about joins it.
    private func sealedRestoreQueue(after drafts: Task<Void, Never>?) {
        Task { [weak self] in
            guard let self, let archive = self.sealedArchive, let items = try? await self.outbox.load() else { return }
            if await self.outbox.takeDamaged() { self.outboxError = Strings.Outbox.queueDamaged; self.notify() }
            // The keys were refused meanwhile, or came: that start of them reads the queue itself.
            guard self.sealedArchive === archive else { return }
            let restored = items.filter { item in item.sealed == true && !self.pending.contains { $0.key == item.key } }
            // Restored before the keys came, they waited for them.
            guard !restored.isEmpty else {
                await drafts?.value
                await self.restorePicked()
                self.resendKnown()
                return
            }
            self.pending += restored
            await drafts?.value
            await self.restorePicked()
            guard self.sealedArchive === archive else { return }
            self.notify()
            // The keys come after the connection, which has sent what waited by then (`resendQueued`): these go now.
            if self.connected { self.resendQueued() }
        }
    }

    /// A protected chat opens with what the device kept of it, before the server answers (and without it).
    /// `before`: what the plain cache has of it, said before its protection began. Of all that only the part known to
    /// have no hole is shown (`SealedSpan`). An archive from before spans were kept has none, and is shown as it stands until
    /// the chat's first page writes one; a part of the history shown alone always leaves one (`sealedSpanAside`).
    func sealedShowKept(_ conversation: String, before plain: [Message]) {
        guard let archive = sealedArchive else { return }
        let operation = scope(conversation), limit = openedUnreadCount > 0 || reachTarget != nil ? HistoryCache.maxKept : HistoryCache.maxMessages
        Task { [weak self] in
            let span = await self?.sealedSpan(conversation)
            let kept = await Task.detached { archive.page(conversation: conversation, limit: limit) }.value
            guard let self, self.isCurrent(operation), let chat = self.selected, chat.id == conversation, self.threadRoot == nil, !self.historyFresh else { return }
            var rows = kept.isEmpty ? plain : kept.map(\.message)
            if let span {
                rows = MessageMerge.merge(plain, self.ahead.service[conversation] ?? [], kept.map(\.message)).filter { span.holds($0.id) }
            }
            let whole = span.map { self.sync?.listCurrent == true && self.ahead.reached(conversation, $0.to) } ?? false
            let first = self.openingRows(rows, whole: whole, of: chat, reach: self.reachTarget)
            guard !first.rows.isEmpty else { return }
            for item in kept { if let entry = SealedEntry(item.message) { self.sealedRemember(entry, item.content, from: item.message.sender_id); self.sealedKept.insert(entry) } }
            self.openedWhole = first.whole
            // What came while the archive was read stays.
            let last = first.rows.last?.id ?? ""
            self.messages = first.rows + self.messages.filter { $0.id.isEmpty || ChatIDs.before(last, $0.id) }
            self.loading = false
            self.notify()
        }
    }

    /// The archive takes an opened message once: the words are found by the search and read without the network.
    /// The write under way is returned, for who has to come after it.
    @discardableResult func sealedKeep(_ message: Message, _ content: SealedContent) -> Task<Void, Never>? {
        guard let archive = sealedArchive, let entry = SealedEntry(message), !message.id.isEmpty, !sealedKept.contains(entry) else { return nil }
        sealedKept.insert(entry)
        let write = Task.detached { () -> Void in try? archive.keep(message, content: content) }
        // What this device sent it never opens: the engine hears here that the chat goes on in its group.
        if message.sender_id == selfID, let chats = sealedChats, let conversation = sealedConversation(message.conversation_id), let peer = sealedPeer(conversation),
           (conversation.generations?.count ?? 0) > 1, let group = message.sealed.flatMap({ Data(base64Encoded: $0.group_id) }) {
            let place = sealedPlace(message, in: conversation)
            Task { await chats.sent(group: group, peer: peer, at: place) }
        }
        return write
    }

    private func sealedConversation(_ id: String) -> Conversation? {
        conversations.first { $0.id == id } ?? (selected?.id == id ? selected : nil)
    }

    /// Where the server puts a message's block in its chat (`SealedPlace`).
    func sealedPlace(_ message: Message, in conversation: Conversation) -> SealedPlace {
        SealedPlace(message: Int64(message.id), sent: message.sealed != nil && message.sealed?.entry_id == message.client_message_id,
                    generations: Self.sealedGenerations(conversation))
    }

    private static func sealedGenerations(_ conversation: Conversation) -> [SealedPlace.Generation] {
        (conversation.generations ?? []).compactMap { generation in
            guard let group = Data(base64Encoded: generation.group_id), let from = Int64(generation.from_message_id) else { return nil }
            return .init(group: group, from: from)
        }
    }

    /// Ensures a sealed message or edit block belongs to the exact slot (`client_message_id`) it is displayed in,
    /// preventing same-chat block substitution by a malicious server.
    static func sealedMatchesSlot(_ content: SealedContent, block: SealedBlock, message: Message) -> Bool {
        guard let cid = message.client_message_id, !cid.isEmpty else { return true }
        if let editOf = content.editOf { return editOf == cid }
        return block.entry_id == cid
    }

    /// What an opened block makes of its message. One of a generation that has ended changes nothing this device has
    /// read: it may be a late forgery with the key that generation ended for.
    static func sealedSettled(_ content: SealedContent, ended: Bool, _ message: Message, _ archive: SealedArchive?) async -> (content: SealedContent, kept: Bool) {
        guard ended, let archive, !message.id.isEmpty,
              let read = await Task.detached(operation: { archive.lastRead(conversation: message.conversation_id, id: message.id, sender: message.sender_id) }).value else { return (content, false) }
        return (read, true)
    }

    /// Messages the server says are gone leave the archive too.
    func sealedForget(conversation: String, ids: [String]) {
        guard let archive = sealedArchive, !ids.isEmpty else { return }
        Task.detached { archive.forget(conversation: conversation, ids: ids) }
    }

    func sealedForget(conversation: String) {
        guard let archive = sealedArchive else { return }
        sealedSpanForget(conversation)
        Task.detached { archive.forget(conversation: conversation) }
    }

    /// The search of a protected chat runs on this device: the server has no words to look in.
    func sealedSearch(_ term: String, conversation: String?, offset: Int = 0) async -> [Message] {
        guard let archive = sealedArchive else { return [] }
        return await Task.detached { archive.search(term, conversation: conversation, offset: offset).map(\.message) }.value
    }

    /// What an opened block says, for a row the server gives as `sender`'s — only when that is whose the block was
    /// found to be. Asked for under another sender, the block is opened and checked anew, and refused.
    func sealedKnown(_ entry: SealedEntry, from sender: String) -> SealedContent? {
        sealedSenders[entry] == sender ? sealedOpened[entry] : nil
    }

    /// Keeps what a block says together with the sender it was checked for.
    func sealedRemember(_ entry: SealedEntry, _ content: SealedContent, from sender: String) {
        sealedOpened[entry] = content
        sealedSenders[entry] = sender
    }

    private func sealedRetry() {
        sealedFailed = sealedFailed.filter { $0.value == .unverified }
        sealedReactionTries = [:]
        overlaySealed(); overlaySealedRows()
        notify()
    }

    /// The other person of a personal chat by account, nil for «Заметки»; `.none` when the chat is not one a block
    /// can belong to.
    func sealedPeerOf(_ conversation: Conversation) -> String?? { sealedPeer(conversation) }

    /// Whose a record is: this account's, the personal chat's other person, or in a group chat the sender's account as
    /// the message or the member list names it. An unknown one opens as unverified.
    func sealedAuthor(_ user: String, _ named: String?, _ peer: String?) -> String {
        if user == selfID { return account }
        guard peer == SealedChats.groupChat else { return peer ?? account }
        if let named, !named.isEmpty { sealedAccounts[user] = named; return named }
        return sealedAccounts[user] ?? ""
    }

    private func sealedPeer(_ conversation: Conversation) -> String?? {
        if conversation.is_saved { return .some(nil) }
        // A group chat's records are of many people, each checked against its roster (SealedGroups.swift).
        if conversation.isGroup { return .some(SealedChats.groupChat) }
        guard conversation.kind == nil || conversation.kind == "dm", let account = conversation.mobile_account_id, !account.isEmpty else { return nil }
        return .some(account)
    }

    private func applied(_ content: SealedContent, to message: Message) -> Message {
        var out = message
        content.apply(to: &out)
        // The mark names the bot as this app knows it by its id, not as the sender wrote it.
        if let via = out.via_bot, let known = botInfos.values.first(where: { $0.user_id == String(via.id) }) { out.via_bot?.username = known.username }
        // Overlay viewer's own display name (including private personal name) onto sealed reply preview when target message is known.
        if let replyID = out.reply_to_id, out.reply_preview != nil,
           let target = messages.first(where: { $0.id == replyID }) {
            if target.sender_id == selfID {
                out.reply_preview?.sender_name = Strings.Chat.you
            } else if let name = target.sender_name, !name.isEmpty {
                out.reply_preview?.sender_name = name
            } else if let chat = conversations.first(where: { $0.id == out.conversation_id }), !chat.isShared, !chat.name.isEmpty {
                out.reply_preview?.sender_name = chat.name
            }
        }
        out.sealedState = .opened
        // A block of a kind this version does not show: the notice with «Обновить», as for an open message.
        if out.isUnsupported { out.unsupported = UnsupportedInfo(kind: "sealed") }
        return out
    }

    /// Lays what the opened blocks say over the open chat's messages, and asks for the ones not opened yet.
    func overlaySealed() {
        var changed = messages
        var any = false
        var wanted: [Message] = []
        for index in changed.indices {
            // Who people of group chats are, by account: the service lines' names.
            if let account = changed[index].sender_account_id, let name = changed[index].sender_name, !name.isEmpty, sealedNames[account] != name {
                sealedNames[account] = name
            }
            // The reactions of a protected chat: each person's set is a block of its own, on any message of the chat.
            if let rows = changed[index].sealed_reactions, !rows.isEmpty {
                let counted = sealedReactions(rows, on: changed[index])
                if (changed[index].reactions ?? []) != counted {
                    // My wish is laid over them again after this.
                    changed[index].reactions = counted.isEmpty ? nil : counted; changed[index].wishedReactions = nil; any = true
                }
            }
            guard let entry = SealedEntry(changed[index]), changed[index].sealedState != .opened else { continue }
            if let content = sealedKnown(entry, from: changed[index].sender_id) {
                sealedKeep(changed[index], content)
                changed[index] = applied(content, to: changed[index]); any = true
                continue
            }
            let state: SealedState = sealedFailed[entry] ?? (sealedChats == nil && sealedArchive == nil ? .locked : .waiting)
            if changed[index].sealedState != state { changed[index].sealedState = state; any = true }
            if state == .waiting { wanted.append(changed[index]) }
        }
        // A poll of a protected group: its votes are the people's reaction sets, counted here (ChatStore+SealedPolls.swift).
        for index in changed.indices where changed[index].poll != nil && changed[index].sealedState == .opened {
            if let counted = sealedPoll(changed[index]), counted != changed[index].poll { changed[index].poll = counted; any = true }
        }
        if any {
            sealedOverlaying = true
            messages = changed
            sealedOverlaying = false
        }
        for message in wanted { openSealed(message) }
    }

    /// The same for the chats' rows: the last message of a protected chat is a block, and its line is what it says.
    func overlaySealedRows() {
        var changed = conversations
        var any = false
        for index in changed.indices {
            guard let block = changed[index].last_sealed else { continue }
            let row = changed[index]
            var last = Message(id: row.last_id ?? "", conversation_id: row.id, sender_id: row.last_sender_id ?? "", text: "", created_at: row.last_at ?? 0)
            last.sealed = block
            let entry = SealedEntry(chat: row.id, id: block.entry_id)
            let content = sealedKnown(entry, from: last.sender_id)
            // Until it is opened the app says that there is one, and the server nothing.
            let line = content.map { listPreview(applied($0, to: last)) } ?? Strings.Push.newMessage
            if row.last_text != line { changed[index].last_text = line; any = true }
            if content == nil, sealedFailed[entry] == nil { openSealed(last) }
        }
        if any {
            sealedOverlaying = true
            conversations = changed
            sealedOverlaying = false
        }
    }

    /// Without the engine only what the archive has is read, once each.
    private func openKept(_ message: Message) {
        guard let archive = sealedArchive, !message.id.isEmpty, let entry = SealedEntry(message), sealedAbsent.insert(entry).inserted else { return }
        Task { [weak self] in
            let kept = await Task.detached { archive.content(conversation: message.conversation_id, id: message.id, entry: entry.id, sender: message.sender_id) }.value
            guard let self, let kept, self.sealedArchive === archive else { return }
            self.sealedKept.insert(entry)
            self.sealedRemember(entry, kept, from: message.sender_id)
            self.overlaySealed(); self.overlaySealedRows(); self.notify()
        }
    }

    private func openSealed(_ message: Message) {
        if sealedChats == nil { openKept(message); return }
        guard let chats = sealedChats, let block = message.sealed, let opening = SealedEntry(message), !sealedOpening.contains(opening),
              let conversation = sealedConversation(message.conversation_id),
              let peer = sealedPeer(conversation), let chat = Int64(message.conversation_id),
              let group = Data(base64Encoded: block.group_id), let bytes = Data(base64Encoded: block.block) else {
            if let entry = SealedEntry(message), sealedChats != nil, !sealedOpening.contains(entry) { sealedFailed[entry] = .unverified }
            return
        }
        let entry = block.entry_id
        let author = sealedAuthor(message.sender_id, message.sender_account_id, peer)
        let at = UInt64(max(0, message.created_at))
        sealedOpening.insert(opening)
        let archive = sealedArchive
        let id = message.id
        let place = sealedPlace(message, in: conversation)
        Task { [weak self] in
            let outcome: SealedOutcome
            do {
                // Opened before by this device: the archive has what it said, and the author was checked then.
                if let archive, !id.isEmpty, let kept = await Task.detached(operation: { archive.content(conversation: message.conversation_id, id: id, entry: entry, sender: message.sender_id) }).value {
                    await MainActor.run {
                        guard let self, self.sealedChats != nil else { return }
                        self.sealedOpening.remove(opening); self.sealedKept.insert(opening)
                        self.sealedRemember(opening, kept, from: message.sender_id)
                        self.overlaySealed(); self.overlaySealedRows(); self.notify()
                    }
                    return
                }
                let opened = try await chats.open(.message, conversation: chat, group: group, peer: peer, entry: Data(entry.utf8), author: author, recordedAt: at,
                                                  block: bytes, at: place)
                let decoded = try SealedContent(decoding: opened.content)
                guard Self.sealedMatchesSlot(decoded, block: block, message: message) else { throw SealedContent.Failure.malformed }
                let settled = await Self.sealedSettled(decoded, ended: opened.ended, message, archive)
                if settled.kept { await MainActor.run { _ = self?.sealedKept.insert(opening) } }
                outcome = .opened(settled.content)
            } catch SealedFailure.keyChanged {
                outcome = .refused(.keyChanged)
                await MainActor.run { self?.checkPeerKey(message.conversation_id, again: true) }
            } catch SealedFailure.earlierKey {
                outcome = .refused(.earlierKey)
            } catch SealedFailure.ownEarlierKey {
                outcome = .refused(peer == nil ? .ownEarlierNote : .ownEarlierKey)
            } catch SealedFailure.beforeJoin {
                outcome = .refused(.beforeJoin)
            } catch SealedFailure.notThisChat, SealedFailure.ended {
                outcome = .refused(.unverified)
            } catch let error as GroupError {
                let without = await chats.hasNoKeys(of: group, notes: peer == nil)
                switch error {
                case .Undecryptable where without, .Refused where without, .Mismatch where without: outcome = .refused(.noKeys)
                case .Unverified, .Undecryptable, .Malformed, .Refused: outcome = .refused(.unverified)
                default: outcome = .refused(.failed)
                }
            } catch is SealedContent.Failure {
                outcome = .refused(.unverified)
            } catch {
                outcome = .refused(.failed)
            }
            await MainActor.run {
                guard let self, self.sealedChats != nil else { return }
                self.sealedOpening.remove(opening)
                switch outcome {
                case .opened(let content): self.sealedRemember(opening, content, from: message.sender_id)
                case .refused(let state): self.sealedFailed[opening] = state
                }
                self.overlaySealed(); self.overlaySealedRows()
                self.notify()
            }
        }
    }

    /// Messages of a protected chat read outside the open chat — the look into a chat from the list
    /// (ChatStore+Peek.swift): each block laid over with what it says, from what this device already opened, from its
    /// archive, or opened now. One that cannot be read says so, as it does in the chat; nothing here touches the
    /// chat on screen.
    func sealedRead(_ given: [Message]) async -> [Message] {
        let messages = guardsChats ? given.map(protectedChats.taken) : given
        var out = messages
        for index in out.indices {
            guard let block = out[index].sealed, out[index].sealedState != .opened else { continue }
            let message = out[index]
            let entry = block.entry_id, known = SealedEntry(chat: message.conversation_id, id: entry)
            if let content = sealedKnown(known, from: message.sender_id) { out[index] = applied(content, to: message); continue }
            if let archive = sealedArchive, !message.id.isEmpty,
               let kept = await Task.detached(operation: { archive.content(conversation: message.conversation_id, id: message.id, entry: entry, sender: message.sender_id) }).value {
                sealedRemember(known, kept, from: message.sender_id); sealedKept.insert(known)
                out[index] = applied(kept, to: message)
                continue
            }
            guard let chats = sealedChats else { out[index].sealedState = sealedArchive == nil ? .locked : .waiting; continue }
            guard let conversation = conversations.first(where: { $0.id == message.conversation_id }), let peer = sealedPeer(conversation),
                  let chat = Int64(message.conversation_id), let group = Data(base64Encoded: block.group_id), let bytes = Data(base64Encoded: block.block) else {
                out[index].sealedState = .unverified
                continue
            }
            let author = sealedAuthor(message.sender_id, message.sender_account_id, peer)
            do {
                let opened = try await chats.open(.message, conversation: chat, group: group, peer: peer, entry: Data(entry.utf8), author: author,
                                                  recordedAt: UInt64(max(0, message.created_at)), block: bytes, at: sealedPlace(message, in: conversation))
                let decoded = try SealedContent(decoding: opened.content)
                guard Self.sealedMatchesSlot(decoded, block: block, message: message) else { throw SealedContent.Failure.malformed }
                let (content, kept) = await Self.sealedSettled(decoded, ended: opened.ended, message, sealedArchive)
                guard sealedChats != nil else { out[index].sealedState = .locked; continue }
                if kept { sealedKept.insert(known) }
                sealedRemember(known, content, from: message.sender_id)
                sealedKeep(message, content)
                out[index] = applied(content, to: message)
            } catch SealedFailure.keyChanged {
                out[index].sealedState = .keyChanged
            } catch SealedFailure.earlierKey {
                out[index].sealedState = .earlierKey
            } catch SealedFailure.ownEarlierKey {
                out[index].sealedState = peer == nil ? .ownEarlierNote : .ownEarlierKey
            } catch SealedFailure.beforeJoin {
                out[index].sealedState = .beforeJoin
            } catch SealedFailure.notThisChat, SealedFailure.ended {
                out[index].sealedState = .unverified
            } catch let error as GroupError {
                let without = await chats.hasNoKeys(of: group, notes: peer == nil)
                switch error {
                case .Undecryptable where without, .Refused where without, .Mismatch where without: out[index].sealedState = .noKeys
                case .Unverified, .Undecryptable, .Malformed, .Refused: out[index].sealedState = .unverified
                default: out[index].sealedState = .waiting
                }
            } catch is SealedContent.Failure {
                out[index].sealedState = .unverified
            } catch {
                out[index].sealedState = .waiting
            }
        }
        return out
    }

    /// What a block that did not open is: `unverified` stands, anything else is tried again (`sealedRetry`).
    static func sealedRefusal(_ error: Error, _ chats: SealedChats, _ group: Data, notes: Bool) async -> SealedState {
        switch error {
        case SealedFailure.keyChanged: return .keyChanged
        case SealedFailure.earlierKey: return .earlierKey
        case SealedFailure.ownEarlierKey: return notes ? .ownEarlierNote : .ownEarlierKey
        case SealedFailure.beforeJoin: return .beforeJoin
        case SealedFailure.notThisChat, SealedFailure.ended: return .unverified
        case is SealedContent.Failure: return .unverified
        case let error as GroupError:
            let without = await chats.hasNoKeys(of: group, notes: notes)
            switch error {
            case .Undecryptable where without, .Refused where without, .Mismatch where without: return .noKeys
            case .Unverified, .Undecryptable, .Malformed, .Refused: return .unverified
            default: return .failed
            }
        default: return .failed
        }
    }

    // MARK: Reactions

    /// The reactions of a message as its people's opened sets count them; a set not opened yet is asked for. A set that
    /// names another message, or an older revision than one already seen of that person, is not counted.
    @discardableResult func sealedReactions(_ rows: [SealedReactionRow], on message: Message) -> [Reaction] {
        var counts: [String: (count: Int, me: Bool)] = [:]
        var order: [String] = []
        for row in rows {
            let who = message.id + "|" + row.user_id
            guard let set = sealedReactionSets[row.entry_id] else {
                openSealedReactions(row, on: message)
                continue
            }
            sealedFound(who, row.entry_id)
            guard set.clientMessageID == (message.client_message_id ?? ""), sealedReactionNewest[who]?.entry == row.entry_id else { continue }
            for emoji in set.emoji {
                if counts[emoji] == nil { order.append(emoji) }
                counts[emoji] = ((counts[emoji]?.count ?? 0) + 1, (counts[emoji]?.me ?? false) || row.user_id == selfID)
            }
        }
        return order.sorted().map { Reaction(emoji: $0, count: counts[$0]?.count ?? 0, me: counts[$0]?.me ?? false) }
    }

    /// The server shows a set of mine it never answered for: it is my newest one after all.
    func sealedFound(_ who: String, _ entry: String) {
        guard let unsure = sealedUnsure[who], unsure.entry == entry else { return }
        sealedUnsure[who] = nil
        if unsure.revision >= (sealedReactionNewest[who]?.revision ?? 0) { sealedReactionNewest[who] = unsure }
    }

    /// The request that carried `made`, my new set on the message, failed. What was there `before` is mine again at once: the
    /// next set is made from it. When the server may have taken it all the same, the message is read; true when it did.
    func sealedTaken(_ made: (revision: UInt64, entry: String), before: (revision: UInt64, entry: String)?, on message: Message, _ error: Error) async -> Bool {
        let who = message.id + "|" + selfID
        if sealedReactionNewest[who]?.entry == made.entry { sealedReactionNewest[who] = before }
        guard Self.uncertain(error), sealedChats != nil, !ended else { return false }
        // It may still come later: then it counts once the server shows it.
        sealedUnsure[who] = made
        let mine = await readAgain(message)?.sealed_reactions?.first { $0.user_id == selfID && $0.entry_id == made.entry }
        guard !ended else { return false }
        if let mine { sealedFound(who, mine.entry_id); sealedCount(mine, on: message.id); return true }
        // The pass may have found it before the message was read.
        return sealedReactionNewest[who]?.entry == made.entry
    }
    /// The set the server has just taken with `params` of `react` counts at once, before the message is read again.
    func sealedCount(_ params: [String: Any], on id: String) {
        guard sealedChats != nil, let sealed = params["sealed"] as? [String: String],
              let block = sealed["block"], let entry = sealed["entry_id"], let group = sealed["group_id"] else { return }
        sealedCount(SealedReactionRow(user_id: selfID, block: block, entry_id: entry, group_id: group), on: id)
    }
    /// My set on the message, as the server has it, takes the place of the one before it.
    func sealedCount(_ row: SealedReactionRow, on id: String) {
        changeRow(id) { $0.sealed_reactions = ($0.sealed_reactions ?? []).filter { $0.user_id != selfID } + [row] }
    }

    /// Whose a reaction is is not known yet: the page names the account beside a message of theirs, if there is one, and the
    /// members do.
    private func askAccount(of user: String, for entry: SealedEntry) {
        guard sealedAccountsAsked.insert(entry.chat + "|" + user).inserted else { return }
        Task { [weak self] in
            var lost = false
            do { _ = try await self?.account(of: user, in: entry.chat) } catch { lost = true }
            guard let self, self.sealedChats != nil else { return }
            if self.sealedAccounts[user] == nil {
                // Asked again with the next retry; someone who is no longer a member is not.
                if lost { self.sealedAccountsAsked.remove(entry.chat + "|" + user); self.sealedFailed[entry] = .failed }
                return
            }
            self.overlaySealed()
            self.notify()
        }
    }

    private func openSealedReactions(_ row: SealedReactionRow, on message: Message) {
        let cacheKey = SealedEntry(chat: message.conversation_id, id: "r|" + row.entry_id)
        guard let chats = sealedChats, !sealedOpening.contains(cacheKey), sealedFailed[cacheKey] == nil,
              let conversation = sealedConversation(message.conversation_id),
              let peer = sealedPeer(conversation), let chat = Int64(message.conversation_id), let group = Data(base64Encoded: row.group_id),
              let entry = Data(base64Encoded: row.entry_id), let bytes = Data(base64Encoded: row.block) else { return }
        let author = sealedAuthor(row.user_id, nil, peer)
        guard !author.isEmpty else { return askAccount(of: row.user_id, for: cacheKey) }
        let who = message.id + "|" + row.user_id
        let place = SealedPlace(message: Int64(message.id), generations: Self.sealedGenerations(conversation))
        sealedOpening.insert(cacheKey)
        Task { [weak self] in
            var set: SealedContent.Reactions?, failed = SealedState.unverified
            do {
                let opened = try await chats.open(.reaction, conversation: chat, group: group, peer: peer, entry: entry, author: author,
                                                  recordedAt: UInt64(max(0, Date().timeIntervalSince1970)), block: bytes, at: place)
                set = SealedContent.reactions(opened.content)
            } catch { failed = await Self.sealedRefusal(error, chats, group, notes: peer == nil) }
            await MainActor.run {
                guard let self, self.sealedChats != nil else { return }
                self.sealedOpening.remove(cacheKey)
                // Only one that is not its author's is never tried again: the others wait for the connection or the group.
                guard let set else { self.sealedFailed[cacheKey] = failed; return }
                self.sealedReactionSets[row.entry_id] = set
                if row.user_id == self.selfID { self.sealedReactionsMine.insert(row.entry_id) }
                // The newest revision of this person on this message is the one that counts; one made on another is none.
                if set.clientMessageID == (message.client_message_id ?? ""), set.revision >= (self.sealedReactionNewest[who]?.revision ?? 0) { self.sealedReactionNewest[who] = (set.revision, row.entry_id) }
                self.overlaySealed()
                self.notify()
            }
        }
    }

    /// What `react` carries in a protected chat: my whole set on the message as one block. nil for an open chat.
    /// On a poll the set carries my vote too: `choices` nil keeps the one I cast, `mine` nil keeps my emoji.
    func sealedReaction(_ message: Message, mine: [String]?, choices: [Int]? = nil) async throws -> [String: Any]? {
        guard let conversation = try sealedInto(message.conversation_id) else { return nil }
        guard let chats = sealedChats, let peer = sealedPeer(conversation), let chat = Int64(conversation.id),
              let current = conversation.generations?.last.flatMap({ Data(base64Encoded: $0.group_id) }), let target = message.client_message_id else {
            throw ChatError.server(code: 412, message: Strings.Store.reactionFailed, reason: "e2ee_required")
        }
        let group = try await sealedGroup(current, conversation, peer, chats)
        let entry = SealedChats.systemRandom(16)
        let before = sealedReactionNewest[message.id + "|" + selfID].flatMap { sealedReactionSets[$0.entry] }
        let emoji = mine ?? before?.emoji ?? (message.reactions ?? []).filter(\.me).map(\.emoji)
        // Never older than a set of mine already seen, whatever this device's clock says.
        let seen = max(before?.revision ?? 0, sealedUnsure[message.id + "|" + selfID]?.revision ?? 0)
        let revision = max(UInt64(max(0, Date().timeIntervalSince1970 * 1000)), seen + 1)
        // A vote keeps the time it was cast when only the emoji change.
        let voted: (choices: [Int], at: UInt64?) = choices.map { ($0, $0.isEmpty ? nil : revision) } ?? (before?.choices ?? [], before?.castAt)
        let set = SealedContent.Reactions(clientMessageID: target, emoji: Array(emoji.sorted().prefix(3)), choices: voted.choices, votedAt: voted.at,
                                          revision: revision)
        let sealed = try await chats.seal(.reaction, conversation: chat, group: group, peer: peer, entry: entry,
                                          content: try SealedContent.reactions(on: target, emoji: set.emoji, choices: set.choices, votedAt: set.votedAt,
                                                                               revision: set.revision))
        sealedReactionSets[entry.base64EncodedString()] = set
        sealedReactionsMine.insert(entry.base64EncodedString())
        sealedReactionNewest[message.id + "|" + selfID] = (set.revision, entry.base64EncodedString())
        return ["message_id": message.id, "emoji": "", "active": true,
                "sealed": ["block": sealed.block.base64EncodedString(), "entry_id": entry.base64EncodedString(), "group_id": group.base64EncodedString()]]
    }

    // MARK: A changed key

    /// Asks once a session, when the chat opens, whether its person's account key is still the one this device holds; `again` when a message has just said it is not, or the connection is back.
    /// When this device took the new one, but the next generation did not begin, it is tried again.
    func checkPeerKey(_ id: String, again: Bool = false) {
        guard let chats = sealedChats, let conversation = conversations.first(where: { $0.id == id }) ?? (selected?.id == id ? selected : nil),
              conversation.isProtected, !conversation.isGroup, let peer = sealedPeer(conversation), again || !sealedKeyChecked.contains(id) else { return }
        sealedKeyChecked.insert(id)
        let group = conversation.generations?.last.flatMap { Data(base64Encoded: $0.group_id) }
        Task { [weak self] in
            // «Заметки» have no other person: only this account's own key may have been replaced.
            let lines = if let peer { await chats.keyChanges(of: peer) } else { [Double]() }
            let change: SealedChats.KeyChange? = if let peer { await chats.changedKey(of: peer) } else { nil }
            let behind = if change == nil, let group { await chats.isBehind(group: group, peer: peer) } else { false }
            await MainActor.run {
                guard let self, self.sealedChats != nil else { return }
                if self.sealedKeyLines[id] != lines, !lines.isEmpty { self.sealedKeyLines[id] = lines; self.notify() }
                if let change { self.keyChanged(id, change) } else if behind { self.nextGeneration(id, peer, taking: nil) }
            }
        }
    }

    /// The person's key is another one. Someone never verified: the chat goes on under the new key and says so in the
    /// feed, as Signal does. Someone verified: nothing is sent until the code is compared again.
    private func keyChanged(_ id: String, _ change: SealedChats.KeyChange) {
        if let verified = sealedTrust?(change.account), verified != change.key {
            if sealedKeyHolds[id] != change { sealedKeyHolds[id] = change; notify() }
            return
        }
        nextGeneration(id, change.account, taking: change)
    }

    /// The chat goes on in a new group under the person's key of now, which this device takes first if it has not.
    private func nextGeneration(_ id: String, _ account: String?, taking change: SealedChats.KeyChange?) {
        guard let chats = sealedChats, !sealedStarting.contains(id) else { return }
        sealedStarting.insert(id)
        sealedKeyHolds[id] = nil
        let seen = sealedConversation(id)?.last_at
        Task { [weak self] in
            if let change { await chats.accept(account: change.account, key: change.key, seen: seen) }
            // The chat's next generation: a group with the new key, this device's or the other side's that was first.
            let started = (try? await chats.protect(conversation: id, peer: account)) != nil
            let lines = if let account { await chats.keyChanges(of: account) } else { [Double]() }
            await MainActor.run {
                guard let self else { return }
                self.sealedStarting.remove(id)
                // It could not begin now: it is tried again when the chat is opened, when the connection is back, and
                // in a while if the chat stays open.
                if !started { self.sealedKeyChecked.remove(id); self.sealedCheckLater(id, chats) }
                self.sealedKeyLines[id] = lines
                self.sealedFailed = self.sealedFailed.filter { $0.value == .unverified }
                self.overlaySealed(); self.overlaySealedRows()
                if started { self.refresh() }
                self.notify()
            }
        }
    }

    private func sealedCheckLater(_ id: String, _ chats: SealedChats) {
        sealedAgain?.cancel()
        sealedAgain = Task { [weak self, sealedAgainAfter] in
            try? await Task.sleep(nanoseconds: UInt64(sealedAgainAfter * 1_000_000_000))
            guard !Task.isCancelled, let self, self.sealedChats === chats, self.selected?.id == id else { return }
            self.checkPeerKey(id)
        }
    }

    /// The person here compared the code again («Код безопасности»), or chose to go on without it and the mark is gone
    /// (`KeysStore.goOnUnverified`): a chat that waited for that goes on.
    public func sealedTrustChanged() {
        sealedSettleUnchecked()
        sealedBringBack(conversations.map(\.id))
        for (id, change) in sealedKeyHolds where sealedTrust?(change.account) == change.key || sealedTrust?(change.account) == nil { nextGeneration(id, change.account, taking: change) }
    }

    /// Those the chat went on with unchecked and whose code has been compared since: «Файлы» take their key again.
    private func sealedSettleUnchecked() {
        guard let chats = sealedChats else { return }
        Task { @MainActor [weak self] in
            for account in await chats.unchecked {
                guard let self, let key = self.sealedTrust?(account), !self.sealedKeyHolds.values.contains(where: { $0.account == account && $0.key != key }) else { continue }
                await chats.compared(account)
            }
        }
    }

    /// «Продолжить без сверки»: the person here goes on in this chat under the new key
    /// without comparing the code. The mark «Проверено» goes, and the chat with it (`sealedTrustChanged`); the history and
    /// the shared folders stay closed to the new key until the code is compared. False: it was not kept, the chat waits.
    public func goOnUnverified(_ id: String) async -> Bool {
        if demo != nil, sealedChats == nil { return demoGoesOn(id) }
        guard let chats = sealedChats, let change = sealedKeyHolds[id] else { return sealedKeyHolds[id] == nil }
        await chats.goesOnUnchecked(change.account)
        // The key may have changed once more meanwhile: what the person agreed to is the one the question was about.
        guard sealedChats === chats, sealedKeyHolds[id] == change, sealedUnmark?(change.account, change.key) == true else { return false }
        sealedTrustChanged()
        return true
    }

    /// The demonstration holds no keys: its protected chats show where a person's key once changed, an hour ago, and
    /// one waits for the code to be compared, with a message nobody here has read yet (DemoChatServer).
    func demoKeys(_ conversation: Conversation) {
        guard demo != nil, sealedChats == nil, conversation.isProtected, !conversation.is_saved, sealedKeyLines[conversation.id] == nil else { return }
        let held = DemoChatServer.held
        guard held.conversation == conversation.id, let account = conversation.mobile_account_id else {
            sealedKeyLines[conversation.id] = [(Date().timeIntervalSince1970 - 3600).rounded()]
            return
        }
        sealedKeyHolds[held.conversation] = .init(account: account, key: Data(), version: 2)
        sealedFailed[SealedEntry(chat: held.conversation, id: held.entry)] = .keyChanged
    }
    private func demoGoesOn(_ id: String) -> Bool {
        let held = DemoChatServer.held
        guard held.conversation == id, sealedKeyHolds[id] != nil else { return true }
        sealedKeyHolds[id] = nil
        sealedKeyLines[id] = [(Date().timeIntervalSince1970 - 3600).rounded()]
        let entry = SealedEntry(chat: id, id: held.entry)
        sealedFailed[entry] = nil
        sealedRemember(entry, SealedContent(sentAt: 0, text: held.text), from: held.sender)
        overlaySealed(); overlaySealedRows()
        notify()
        return true
    }

    /// «Поделиться историей»: the chat's earlier generations take the person's new key, so that their new devices
    /// read what was written before it changed. The caller has compared the code for real (a scanned QR), which leaves the
    /// new key verified: without that — the chat went on unverified — nothing is shared, whoever asks.
    public func shareHistory(with account: String) async throws {
        guard let verified = sealedTrust?(account), let chats = sealedChats, await chats.isTaken(verified, of: account) else {
            throw ChatError.server(code: 412, message: Strings.Keys.shareHistoryNote, reason: "e2ee_not_compared")
        }
        guard let conversation = conversations.first(where: { $0.mobile_account_id == account && !$0.is_saved && $0.isProtected }),
              let generations = conversation.generations, generations.count > 1 else { throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required") }
        // What this device was there for goes; the rest only a device that was can share.
        var elsewhere = false
        for generation in generations.dropLast() {
            guard let group = Data(base64Encoded: generation.group_id) else { continue }
            do { try await chats.shareHistory(group: group, peer: account) } catch SealedFailure.earlierKey { elsewhere = true }
        }
        if elsewhere { throw ChatError.server(code: 412, message: Strings.Keys.shareHistoryElsewhere, reason: "e2ee_not_here") }
    }

    /// Whether the history with this person can be shared only from another device: this one was not in the chat before
    /// their key changed.
    public func historyIsElsewhere(with account: String) async -> Bool {
        guard let chats = sealedChats, let conversation = conversations.first(where: { $0.mobile_account_id == account && !$0.is_saved && $0.isProtected }),
              let generations = conversation.generations, generations.count > 1 else { return false }
        for generation in generations.dropLast() {
            if let group = Data(base64Encoded: generation.group_id), await chats.mayShare(group: group) { return false }
        }
        return true
    }

    /// Whether there is earlier history to share with this person: the chat has had a generation before the current one.
    public func hasHistoryToShare(with account: String) -> Bool {
        conversations.contains { $0.mobile_account_id == account && !$0.is_saved && ($0.generations?.count ?? 0) > 1 }
    }

    // MARK: Drafts

    /// What `save_draft` carries in a protected chat: the words sealed by the account's own group — only this account's devices read them — or nothing, which clears the draft. nil for an open chat.
    func sealedDraft(_ id: String, _ text: String) async throws -> [String: Any]? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard words.isEmpty ? isClosed(id) : try sealedInto(id) != nil else { return nil }
        if words.isEmpty { return ["conversation_id": id, "text": ""] }
        guard let chats = sealedChats, let chat = Int64(id) else { throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required") }
        let own = try await chats.ownGroupID()
        let entry = SealedChats.systemRandom(16)
        let revision = max(UInt64(max(0, Date().timeIntervalSince1970 * 1000)), (sealedDraftRevisions[id] ?? 0) + 1)
        let sealed = try await chats.seal(.draft, conversation: chat, group: own, peer: nil, entry: entry, content: try SealedContent.draft(text, revision: revision))
        sealedDraftRevisions[id] = revision
        return ["conversation_id": id, "text": "",
                "sealed": ["block": sealed.block.base64EncodedString(), "entry_id": entry.base64EncodedString(), "group_id": own.base64EncodedString()]]
    }

    /// A draft another device of mine left in a protected chat: opened, then taken by the rule of every draft — never
    /// over edits of this device not yet sent, never over words in the open chat's field — and never an older revision.
    func openSealedDraft(_ conversation: Conversation, _ block: SealedDraft) {
        let id = conversation.id
        guard let chats = sealedChats, let at = conversation.draft_at, !draftsDirty.contains(id), at > (draftsAt[id] ?? 0), !sealedDraftsOpening.contains(block.entry_id),
              let chat = Int64(id), let group = Data(base64Encoded: block.group_id), let entry = Data(base64Encoded: block.entry_id),
              let bytes = Data(base64Encoded: block.block) else { return }
        sealedDraftsOpening.insert(block.entry_id)
        Task { [weak self] in
            let opened = try? await chats.open(.draft, conversation: chat, group: group, peer: nil, entry: entry, author: self?.account ?? "",
                                               recordedAt: UInt64(max(0, at)), block: bytes, at: .none)
            let draft = opened.flatMap { SealedContent.draft($0.content) }
            await MainActor.run {
                guard let self, self.sealedChats != nil else { return }
                self.sealedDraftsOpening.remove(block.entry_id)
                guard let draft, draft.revision >= (self.sealedDraftRevisions[id] ?? 0), !self.draftsDirty.contains(id), self.draftsHeld[id] == nil, at > (self.draftsAt[id] ?? 0) else { return }
                self.sealedDraftRevisions[id] = draft.revision
                self.draftsAt[id] = at
                let mine = self.drafts[id] ?? ""
                if mine == draft.text || (self.selected?.id == id && !mine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) { return }
                self.drafts[id] = draft.text
                self.notify()
            }
        }
    }

    /// What is being written into protected chats waits in the archive, not in the plain cache.
    func sealedKeepDrafts(_ drafts: [String: String]) {
        guard let archive = sealedArchive, drafts != sealedDraftsSaved else { return }
        sealedDraftsSaved = drafts
        Task.detached { archive.setNote("drafts", drafts.isEmpty ? nil : try? JSONEncoder().encode(drafts)) }
    }

    /// `send`: the keys are here, and what waited for them goes.
    private func sealedRestoreDrafts(send: Bool = true) -> Task<Void, Never>? {
        guard let archive = sealedArchive else { return nil }
        return Task.detached { [weak self] in
            let kept = archive.note("drafts").flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
            await MainActor.run {
                guard let self, self.sealedArchive === archive else { return }
                if !kept.isEmpty { self.sealedDraftsSaved = kept }
                var any = false
                for (id, text) in kept where (self.drafts[id] ?? "").isEmpty && (!self.draftsDirty.contains(id) || self.draftsSealedAway.contains(id)) { self.drafts[id] = text; any = true }
                // What was written offline before the app closed goes to the server now that it is here.
                if send {
                    let waited = self.draftsSealedAway
                    self.draftsSealedAway = []
                    waited.forEach(self.flushDraft)
                }
                if any { self.notify() }
            }
        }
    }

    // MARK: Edits

    /// What `edit` carries in a protected chat: the message's new content, sealed for an id of its own. A text sent
    /// before protection is edited the same way and is a sealed message from then on. nil for an open chat.
    /// `entry`: the same at every try of one edit, so that one which landed is known by it.
    func sealedEdit(_ message: Message, text: String, entities: [TextEntity], mentions: [Mention], entry: String? = nil) async throws -> [String: Any]? {
        try await sealedReplacing(message, entry: entry) { content in
            content.text = text; content.entities = entities; content.mentions = mentions
        }
    }

    /// What `edit` carries for a message of mine in a protected chat: what it said with `change` made, sealed for an
    /// id of its own. nil for an open chat.
    func sealedReplacing(_ message: Message, entry named: String? = nil, _ change: (inout SealedContent) -> Void) async throws -> [String: Any]? {
        guard let conversation = try sealedInto(message.conversation_id) else { return nil }
        guard let chats = sealedChats, let peer = sealedPeer(conversation), let chat = Int64(conversation.id),
              let current = conversation.generations?.last.flatMap({ Data(base64Encoded: $0.group_id) }) else {
            throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required")
        }
        let group = try await sealedGroup(current, conversation, peer, chats)
        // Everything the message carried stays; only its words change.
        var content = SealedEntry(message).flatMap { sealedKnown($0, from: message.sender_id) } ?? SealedContent(sentAt: 0)
        content.sentAt = UInt64(max(0, Date().timeIntervalSince1970 * 1000))
        change(&content)
        content.editOf = message.client_message_id
        let entry = named ?? ChatIDs.messageKey()
        let sealed = try await chats.seal(.message, conversation: chat, group: group, peer: peer, entry: Data(entry.utf8), content: try content.encoded())
        sealedRemember(SealedEntry(chat: conversation.id, id: entry), content, from: selfID)
        return ["message_id": message.id, "text": "",
                "sealed": ["block": sealed.block.base64EncodedString(), "group_id": group.base64EncodedString(), "entry_id": entry]]
    }

    // MARK: Turning a chat protected

    /// A personal chat opened on a confirmed device where the server offers protection: this device turns it
    /// protected. Nothing changes for the person: the chat stays as it is until the server
    /// lists it protected. Without a key on the other side, or where protection is not offered, the chat stays open.
    /// The person's key is not the one this device knows them by: as in a protected chat (`keyChanged`).
    func protectIfOffered(_ conversation: Conversation) {
        // A group chat turns protected by its owner (ChatStore+SealedGroups.swift), never by itself on being opened.
        guard let chats = sealedChats, features.contains("e2ee_dm"), demo == nil, !conversation.isProtected, !conversation.isGroup,
              !sealedStarting.contains(conversation.id), let peer = sealedPeer(conversation) else { return }
        // A bot's chat is never protected: the server refuses it
        // (`bots_present`), so it is not asked on every opening.
        if conversation.isBot { return }
        let id = conversation.id
        sealedStarting.insert(id)
        Task { [weak self] in
            var started = false, change: SealedChats.KeyChange?
            do { _ = try await chats.protect(conversation: id, peer: peer); started = true }
            catch SealedFailure.keyChanged { if let peer { change = await chats.changedKey(of: peer) } }
            catch {}
            await MainActor.run { [started, change] in
                guard let self else { return }
                self.sealedStarting.remove(id)
                if started { self.refresh() } else if let change, self.sealedChats === chats { self.keyChanged(id, change) }
            }
        }
    }

    // MARK: Sending

    /// The chat to seal for; nil for an open one. Throws while neither is known (`sealing`).
    func sealedInto(_ id: String, marked: Bool = false, shared: Bool = false) throws -> Conversation? {
        switch sealing(id, marked: marked, shared: shared) {
        case .open: nil
        case .sealed(let conversation): conversation
        case .waits: throw Self.waits
        }
    }

    /// What `send` carries into a protected chat: the message sealed for its `client_message_id` by the chat's
    /// current generation, and the text of its notification sealed apart. nil for an open chat. `at`: when a
    /// scheduled message is due — the time signed inside is then that one.
    func sealedSend(_ item: PendingMessage, file: [String: Any]?, at: Date? = nil, album: [[String: Any]] = []) async throws -> [String: Any]? {
        guard let conversation = try sealedInto(item.conversation, marked: item.sealed == true, shared: item.shared == true) else { return nil }
        // The chat turned protected while its files went up for an open one: they go again, encrypted, and it does not go
        // without them.
        if guardsChats, file == nil, album.isEmpty, item.photo != nil || item.media != nil || item.album != nil {
            throw ChatError.server(code: 0, message: Strings.Store.sendInterrupted)
        }
        var content = SealedContent(sentAt: 0, text: item.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                    entities: item.entities ?? [], mentions: item.mentions ?? [], sticker: item.sticker)
        if let sticker = item.sticker { content.text = sticker.emoji }
        // A bot's result taken as the person's own (ChatStore+Bots.swift): «через @бот» inside the block.
        content.viaBot = item.via_bot
        // An invitation to a community: its card, sealed with the link as words (ChatStore+SpaceInvites.swift).
        if let invite = item.space_invite {
            content.invite = SealedContent.Invite(spaceID: invite.space_id, code: invite.code, title: invite.title, photo: invite.photo)
        }
        // A poll of a group: its question and options sealed, never anonymous — a signed vote shows who cast it, so one
        // composed as anonymous before the chat turned protected does not go.
        if let poll = item.poll {
            guard conversation.isGroup, poll.public_voters, poll.problem == nil else {
                throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required")
            }
            content.text = ""; content.entities = []; content.mentions = []
            content.poll = SealedContent.SealedPoll(poll)
        }
        // An album is this one message with all of its files, in their order: it arrives whole
        // or not at all, and a reply or a reaction is to the album.
        for file in (file.map { [$0] } ?? []) + album {
            content.files.append(try JSONDecoder().decode(MediaFile.self, from: try JSONSerialization.data(withJSONObject: file)))
        }
        if let reply = item.reply_to_id {
            let source = messages.first { $0.id == reply }
            // Never seal a viewer-private personal name into E2EE reply metadata.
            let author: String? = source.map { msg in
                if msg.sender_id == selfID { return Strings.Chat.you }
                return publicDisplayName(userID: msg.sender_id, accountID: msg.sender_account_id, fallback: msg.sender_name ?? conversation.name, in: conversation)
                    ?? conversation.public_name ?? ""
            }
            let quoted = item.quote
            content.reply = .init(messageID: reply, clientMessageID: source?.client_message_id, authorName: author,
                                  preview: quoted?.text ?? source.map { String(listPreview($0).prefix(200)) },
                                  quote: quoted != nil, quoteOffset: quoted?.offset)
        }
        // The card the composer showed for the message's link, with its picture as a file of its own. A message that waited in the queue across a launch goes without one: the page is not read again.
        if content.files.isEmpty, content.sticker == nil, item.no_link_preview != true, let link = item.link_preview, let kept = sealedLinkCards[link] {
            content.linkPreview = kept.card
            if let picture = kept.picture, storageReady,
               let file = try? await MediaSending.photo(picture, conversation: conversation.id, request: storageRequest, progress: nil) {
                content.linkPhoto = try? JSONDecoder().decode(MediaFile.self, from: try JSONSerialization.data(withJSONObject: file))
            }
            if content.linkPhoto == nil { content.linkPreview?.photo = nil }
        }
        return try await sealedParams(conversation, key: item.key, content: content, silent: item.silent == true, at: at)
    }

    /// The group to write into the chat with: the one it has, or — when that is of this account's earlier key — its
    /// next one, which begins now. The list names it a moment later.
    func sealedGroup(_ current: Data, _ conversation: Conversation, _ peer: String?, _ chats: SealedChats) async throws -> Data {
        let group = try await chats.writable(current, conversation: conversation.id, peer: peer)
        if group != current { refresh() }
        return group
    }

    /// Seals `content` as the chat's message `key` now (or as due `at`), with its notification's text.
    func sealedParams(_ conversation: Conversation, key: String, content: SealedContent, silent: Bool = false, at: Date? = nil) async throws -> [String: Any] {
        // The person's key changed and they were verified: nothing goes until the code is compared again.
        if sealedKeyHolds[conversation.id] != nil { throw ChatError.server(code: 412, message: Strings.Chat.keyChangedCompose, reason: "e2ee_key_changed") }
        guard let chats = sealedChats, let peer = sealedPeer(conversation), let chat = Int64(conversation.id),
              let current = conversation.generations?.last.flatMap({ Data(base64Encoded: $0.group_id) }) else {
            throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required")
        }
        var content = content
        content.sentAt = UInt64(max(0, (at ?? Date()).timeIntervalSince1970 * 1000))
        let entry = Data(key.utf8)
        let sealed: SealedChats.Sealed, group: Data
        do {
            group = try await sealedGroup(current, conversation, peer, chats)
            sealed = try await chats.seal(.message, conversation: chat, group: group, peer: peer, entry: entry, content: try content.encoded())
        } catch {
            if case SealedFailure.keyChanged = error { checkPeerKey(conversation.id, again: true) }
            throw error
        }
        var message = Message(id: "", conversation_id: conversation.id, sender_id: selfID, text: "", created_at: 0)
        content.apply(to: &message)
        let notice = try await chats.seal(.notice, conversation: chat, group: group, peer: peer, entry: entry,
                                          content: try SealedContent.notice(String(listPreview(message).prefix(160))))
        // What this device just wrote it already knows: the message shows its words as soon as the server names it.
        sealedRemember(SealedEntry(chat: conversation.id, id: key), content, from: selfID)
        var block: [String: Any] = ["block": sealed.block.base64EncodedString(), "group_id": group.base64EncodedString(), "notice": notice.block.base64EncodedString()]
        let objects = (content.files + (content.linkPhoto.map { [$0] } ?? [])).flatMap { [$0.object] + ($0.thumbnail.map { [$0.object] } ?? []) }
        if !objects.isEmpty { block["media"] = objects }
        var params: [String: Any] = ["conversation_id": conversation.id, "text": "", "client_message_id": key, "sealed": block]
        if silent { params["silent"] = true }
        return params
    }

    // MARK: Scheduled

    /// A scheduled message of a protected chat with what its block says: this account wrote it, on this device or
    /// another. One that does not open keeps no words and cannot be moved or sent from here.
    func openedScheduled(_ item: ScheduledMessage) async -> ScheduledMessage {
        var out = item
        guard let sealed = item.sealed, let key = item.client_message_id else { return out }
        let entry = SealedEntry(chat: item.conversation_id, id: key)
        if let known = sealedKnown(entry, from: selfID) { out.text = known.text; out.entities = known.entities.isEmpty ? nil : known.entities; return out }
        guard let chats = sealedChats, let conversation = conversations.first(where: { $0.id == item.conversation_id }), let peer = sealedPeer(conversation),
              let chat = Int64(item.conversation_id), let group = Data(base64Encoded: sealed.group_id), let block = Data(base64Encoded: sealed.block),
              let opened = try? await chats.open(.message, conversation: chat, group: group, peer: peer, entry: Data(key.utf8), author: account,
                                                 recordedAt: UInt64(max(0, Date().timeIntervalSince1970)), block: block, at: .none),
              let content = try? SealedContent(decoding: opened.content) else { return out }
        sealedRemember(entry, content, from: selfID)
        out.text = content.text; out.entities = content.entities.isEmpty ? nil : content.entities
        return out
    }

    // MARK: Forwarding

    /// What a message says, for forwarding it as a new one: its words and formatting, its file
    /// as the media storage describes it, its sticker. nil for what cannot be carried so — a poll, an app, an
    /// invitation, an attachment from before the media storage — and for a message this device has not opened.
    func forwardable(_ source: Message) -> SealedContent? {
        if let state = source.sealedState ?? (source.sealed == nil ? nil : .waiting), state != .opened { return nil }
        guard source.service == nil, source.poll == nil, source.app == nil, source.invite == nil, source.relic == nil, source.story == nil,
              source.photo_id == nil, source.media == nil else { return nil }
        let words = source.forward_text.flatMap { $0.isEmpty ? nil : $0 } ?? source.text
        let entities = (source.forward_text.flatMap { $0.isEmpty ? nil : $0 } != nil ? source.forward_entities : source.entities) ?? []
        var content = SealedContent(sentAt: 0, text: words, entities: entities, sticker: source.sticker)
        if let file = source.file { content.files = [file] }
        guard !content.text.isEmpty || !content.files.isEmpty || content.sticker != nil else { return nil }
        return content
    }

    /// Whether forwarding `sources` to `target` is the device's own work: into a protected chat everything is sealed
    /// here, and out of one the server has nothing to copy.
    func forwardsByHand(_ sources: [Message], to target: Conversation) -> Bool {
        sealsInto(target) || sources.contains { $0.sealed != nil || ($0.sealedState ?? .opened) != .opened || covers($0.conversation_id, $0.id) }
    }
}

/// How opening a block ended.
private enum SealedOutcome: Sendable {
    case opened(SealedContent)
    case refused(SealedState)
}
