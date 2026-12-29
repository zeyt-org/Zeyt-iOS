import Foundation

/// Reactions, edits and deletions the server has not answered yet. Each is kept
/// before it leaves (ActionWishes.swift), laid over whatever the server and the cache give, and sent one after another in the
/// order they were made. What was made without a connection waits for it, and for the list and the log to be up to now.
/// Each leaves once: the mark that it did is on the disk first, and without an answer only the message is
/// read, until the server says whether it has it.
extension ChatStore {
    // MARK: Made by the person

    private func newWish(_ kind: ActionWish.Kind, _ message: Message) -> ActionWish {
        ActionWish(kind: kind, message: message.id, conversation: message.conversation_id,
                   shared: known(message.conversation_id)?.isSection == true, sealed: isClosed(message.conversation_id), thread: message.thread_id)
    }
    /// A protected chat on a device that has neither its keys nor its archive: there is nowhere to keep the words, nor anything
    /// to seal them with.
    private func nowhereToKeep(_ message: Message) -> Bool {
        isClosed(message.conversation_id) && sealedChats == nil && sealedArchive == nil
    }

    /// `tried`: it left already, and no answer came.
    func wishReaction(_ message: Message, _ emoji: String, active: Bool, tried: Bool = false) {
        guard !nowhereToKeep(message) else { setError(Strings.Store.reactionFailed); return }
        let before = wishes.wish(message.id, .reaction)
        guard wishes.tap(newWish(.reaction, message), emoji, active: active, tried: tried) else { setError(Strings.Store.waitSending); return }
        wished([message.id], wishes.wish(message.id, .reaction), after: before, tried: tried)
    }

    /// False: it was not taken, and the reason is on the screen.
    func wishEdit(_ message: Message, text: String, entities: [TextEntity], mentions: [Mention], link: String?, noLink: Bool) -> Bool {
        guard !nowhereToKeep(message) else { setError(Strings.Store.actionFailed); return false }
        // What the server has now; the one being edited was shown a while ago.
        let raw = unwished(visible(message.id) ?? message)
        var wish = newWish(.edit, raw)
        wish.edit = ActionWish.Edit(text: text, entities: entities, mentions: mentions, link: link, noLink: noLink, original: raw.text,
                                    originalEntities: raw.entities ?? [], editedAt: raw.edited_at, known: [raw.text])
        var words = raw
        wish.edit?.apply(to: &words, at: wish.at)
        wish.edit?.line = listPreview(words)
        let before = wishes.wish(raw.id, .edit)
        guard wishes.edit(wish) else { setError(Strings.Store.waitSending); return false }
        wished([raw.id], wishes.wish(raw.id, .edit), after: before)
        return true
    }

    func wishDeletion(_ items: [Message], forEveryone: Bool) {
        let batch = items.count > 1 ? ChatIDs.messageKey() : nil
        let before = lineBefore(Set(items.map(\.id)))
        let made = items.map { item -> ActionWish in
            var wish = newWish(.delete, item)
            if let before, before.last == item.id { wish.before = before.now }
            wish.everyone = forEveryone; wish.batch = batch
            return wish
        }
        guard wishes.delete(made) else { setError(Strings.Store.waitSending); return }
        let ids = Set(items.map(\.id))
        if connected { wishesFresh.formUnion(made.map(\.id)) }
        if let reply, ids.contains(reply.id) { self.reply = nil }
        if let editing, ids.contains(editing.id) { self.editing = nil; editText = "" }
        relayWishes(ids)
        // Nothing is left of a part away from the newest messages: those come instead.
        if messages.isEmpty { showNewest() }
        hideDeleted()
        onDeleted?(ids)
        keepWishes()
        // The post under discussion: its comments close with it.
        if let root = threadRoot, ids.contains(root) { _ = closeThread() }
        notify()
        sendWishes()
    }

    /// The chat's last message, when it is among these, and what its row says without them: by what is loaded of the open chat.
    /// nil: another message is the last, or nothing here says what was before it.
    private func lineBefore(_ ids: Set<String>) -> (last: String, now: ActionWish.Before)? {
        // The newest messages may stand aside.
        let rows = window?.attached ?? messages, start = window?.cursor ?? cursor
        guard threadRoot == nil, let chat = chosen?.id, let row = conversations.first(where: { $0.id == chat }), let last = row.last_id,
              ids.contains(last), rows.contains(where: { $0.id == last }) else { return nil }
        guard let shown = rows.last(where: { !ids.contains($0.id) && $0.conversation_id == chat && $0.thread_id == nil }) else {
            return start.isEmpty && historyFresh && !loading ? (last, ActionWish.Before()) : nil
        }
        let left = withoutPersonalNames(unwished(shown))
        return (last, ActionWish.Before(id: left.id, sender: left.sender_id, name: row.isShared ? left.sender_name : nil, at: left.created_at,
                                        line: isClosed(chat) || left.sealed != nil ? "" : listPreview(left), service: left.service, sealed: left.sealed))
    }
    /// The rows of the list, the pins, what was found and the shared media are laid over anew.
    private func hideDeleted() {
        let rows = conversations, hits = listHits
        conversations = rows
        listHits = hits
        pins = wishes.withoutDeleted(pins)
        searchResults = wishes.withoutDeleted(searchResults)
        infoItems = wishes.withoutDeleted(infoItems)
    }

    /// Made with the connection up it goes at once. One that joins what already waits goes with it, now: the person is here.
    private func wished(_ messages: Set<String>, _ wish: ActionWish?, after before: ActionWish?, tried: Bool = false) {
        var now = false
        if let wish {
            if connected, !tried, before.map({ wishesFresh.contains($0.id) && $0.edit?.tried != true }) ?? true { wishesFresh.insert(wish.id) } else { now = !tried }
        }
        relayWishes(messages)
        keepWishes()
        notify()
        if tried { wishesLater() } else { sendWishes(now: now) }
    }

    // MARK: Shown

    /// Lays them over the open chat's messages, and remembers what the server has of those.
    func overlayWishes(after old: [Message]? = nil) {
        guard !overlaying else { return }
        // One deleted here is not among the messages any more, and is still a part of what is loaded.
        if wishes.isEmpty { wishEdge = nil; wishEdgeAside = nil; return }
        moveWishEdge(from: old ?? messages)
        guard let shown = overlaid(messages) else { return }
        overlaying = true
        messages = shown
        overlaying = false
    }
    /// Over those that stand aside while a part away from the newest messages is shown (ChatStore+Window.swift).
    func overlayWishesAside() {
        guard !overlaying, !wishes.isEmpty, let aside = window?.attached, let shown = overlaid(aside) else { return }
        overlaying = true
        window?.attached = shown
        overlaying = false
    }
    /// nil: they are as they should be.
    private func overlaid(_ rows: [Message]) -> [Message]? {
        guard rows.contains(where: { wishes.touched.contains($0.id) }) else { return nil }
        var shown: [Message] = []
        shown.reserveCapacity(rows.count)
        for row in rows {
            guard wishes.touched.contains(row.id) else { shown.append(row); continue }
            let raw = unwished(row)
            wishBase[row.id] = raw
            if let laid = wishes.laid(raw) { shown.append(laid) }
        }
        return shown == rows ? nil : shown
    }
    /// The loaded history reaches back to its oldest message, or to an older one that is only hidden here. One that took its
    /// place whole, newer than all of it, or of another chat, begins anew.
    private func moveWishEdge(from old: [Message]) {
        guard let first = messages.first else { wishEdge = nil; return }
        let place = first.conversation_id + "|" + (threadRoot ?? "")
        let replaced = old.last.map { ChatIDs.before($0.id, first.id) } ?? false
        if let edge = wishEdge, edge.place == place, !replaced, !ChatIDs.before(first.id, edge.id) { return }
        wishEdge = (place, first.id)
    }
    /// Two parts of the history became one: it reaches back to the older of their beginnings.
    func wishesReach(_ edge: (place: String, id: String)?) {
        guard let edge, let now = wishEdge, edge.place == now.place, ChatIDs.before(edge.id, now.id) else { return }
        wishEdge = edge
    }
    /// It is no older than what is loaded: put back, it leaves no hole. `aside`: than what stands aside, not what is shown.
    private func withinReach(_ base: Message, of first: String?, aside: Bool = false) -> Bool {
        // A part away from the newest messages ends too.
        if !aside, let part = window {
            let end = ChatIDs.isSnowflake(part.newer) ? part.newer : messages.last?.id
            guard let end, !ChatIDs.before(end, base.id) else { return false }
        }
        if let edge = aside ? wishEdgeAside : wishEdge, edge.place == base.conversation_id + "|" + (threadRoot ?? "") { return !ChatIDs.before(base.id, edge.id) }
        return first.map { !ChatIDs.before(base.id, $0) } ?? true
    }
    /// The message as the server has it.
    func unwished(_ row: Message) -> Message {
        guard row.wishedWords == true || row.wishedReactions == true else { return row }
        var raw = row
        raw.wishedWords = nil; raw.wishedReactions = nil
        guard let base = wishBase[row.id] else { return raw }
        if row.wishedReactions == true { raw.reactions = base.reactions }
        if row.wishedWords == true {
            raw.text = base.text; raw.entities = base.entities; raw.mentions = base.mentions; raw.role_mentions = base.role_mentions
            raw.link_preview = base.link_preview; raw.edited_at = base.edited_at
        }
        return raw
    }
    /// The chat's history as the server has it, for the cache: with those deleted here and not there yet.
    func withoutWishes(_ rows: [Message], of id: String?, aside: Bool = false) -> [Message] {
        guard !wishBase.isEmpty else { return rows }
        let out = rows.map(unwished)
        let first = out.first?.id
        let hidden = wishBase.values.filter { base in
            base.conversation_id == id && base.thread_id == nil && wishes.deletes(base.id) && withinReach(base, of: first, aside: aside)
        }
        return hidden.isEmpty ? out : MessageMerge.merge(out, Array(hidden))
    }
    /// Messages read beside the open chat (ChatStore+Peek.swift).
    func asWished(_ rows: [Message]) -> [Message] { wishes.isEmpty ? rows : rows.compactMap { wishes.laid(unwished($0)) } }

    /// A wish of these messages came, changed or went: what the server has is laid over anew.
    private func relayWishes(_ ids: Set<String>) {
        let raw = { (row: Message) in ids.contains(row.id) ? self.unwished(row) : row }
        var rows = messages.map(raw), aside = window?.attached.map(raw)
        for id in ids where !wishes.deletes(id) {
            guard let base = wishBase[id], base.conversation_id == chosen?.id, base.thread_id == threadRoot || id == threadRoot,
                  !rows.contains(where: { $0.id == id }) else { continue }
            if let newest = aside, newest.contains(where: { $0.id == id }) { continue }
            if let newest = aside, withinReach(base, of: newest.first?.id, aside: true) {
                aside = MessageMerge.merge(newest, [base])
            } else if withinReach(base, of: rows.first?.id) {
                rows = MessageMerge.merge(rows, [base])
            }
        }
        if let aside { window?.attached = aside }
        messages = rows
        relayLines(ids)
        for id in ids where !wishes.touched.contains(id) { wishBase[id] = nil }
    }
    /// The rows of the list whose last message is one of these: worded by it again, with the wishes that are left over that.
    private func relayLines(_ ids: Set<String>) {
        var rows = conversations, any = false
        for index in rows.indices {
            guard let last = rows[index].last_id, ids.contains(last) else { continue }
            any = true
            guard rows[index].last_sealed == nil, rows[index].last_service == nil, !isClosed(rows[index].id),
                  let raw = loadedRows.first(where: { $0.id == last }).map(unwished) ?? wishBase[last], raw.sealed == nil, raw.service == nil else { continue }
            rows[index].last_text = listPreview(raw)
        }
        if any { conversations = rows }
    }
    /// The server took it: what it has now is told by this device until the next reading. `found`: the message as it was just
    /// read, for a chat that is not on screen.
    private func settle(_ wish: ActionWish, found: Message? = nil, _ change: (inout Message) -> Void) {
        let id = wish.message
        if let row = loadedRows.first(where: { $0.id == id }) {
            var raw = unwished(row)
            change(&raw)
            wishBase[id] = raw
            changeRow(id) { $0 = raw }
            // While a part is shown the kept history is not written from the screen.
            if window != nil { keptChanged(withoutChanges(raw)) }
            // A page on its way may have been read before.
            sync?.answered(id, withoutChanges(raw))
        } else if var raw = found ?? history.messages(wish.conversation).first(where: { $0.id == id }) ?? wishBase[id] {
            change(&raw)
            if wishBase[id] != nil { wishBase[id] = raw }
            keptChanged(withoutChanges(raw))
        }
        relayLines([id])
        if !wishes.touched.contains(id) { wishBase[id] = nil }
    }
    /// The message as it was just read from the server: on the screen, or among what is kept of its chat.
    private func takeRead(_ found: Message) {
        let here = loadedRows.contains { $0.id == found.id }
        if here { messageChanged(id: found.id, replacement: found) }
        if !here || window != nil { keptChanged(found) }
        relayLines([found.id])
        if !wishes.touched.contains(found.id) { wishBase[found.id] = nil }
    }
    /// The server says that the message is gone: nothing else is wanted of it.
    func wishGone(_ id: String) {
        guard wishes.touched.contains(id) else { return }
        wishes.gone(id)
        relayWishes([id])
        wishBase[id] = nil
        keepWishes()
    }

    /// The chat itself is gone: nothing wanted in it will ever go.
    func forgetWishes(in chat: String) {
        let gone = wishes.items.filter { $0.conversation == chat }
        guard !gone.isEmpty else { return }
        wishes.remove(Set(gone.map(\.id)))
        relayWishes(Set(gone.map(\.message)))
        keepWishes()
    }

    // MARK: Kept

    /// Wanted in a protected chat: neither the words nor the emoji are ever in the plain file.
    private func isSealed(_ wish: ActionWish) -> Bool {
        wish.kind != .delete && (wish.sealed || protectedChats.holds(wish.conversation) || known(wish.conversation)?.isProtected == true)
    }
    /// It may fail once, before the device is unlocked: the next wish and the return to the app read it again.
    func readWishes() {
        guard demo == nil, !wishesRead, let kept = history.wishes.load() else { return }
        wishesRead = true
        guard !kept.isEmpty else { return }
        wishes.merge(kept)
        overlayWishes()
        hideDeleted()
    }
    /// The app is back on the screen.
    func wishesAgain() {
        guard demo == nil, !ended, !wishesRead else { return }
        readWishes()
        guard wishesRead else { return }
        keepWishes()
        notify()
        sendWishes()
    }
    /// The plain file: wishes of open chats and deletions. What it had of a chat that has turned protected leaves it only once the
    /// archive has it, and nothing new of such a chat comes in.
    private func keepOpenWishes() {
        // Not before it was read: what it has would be lost.
        guard wishesRead else { return }
        let stay = history.wishes.saved.filter { isSealed($0) && !wishesArchived.contains($0.id) && (wishes.holds($0.id) || wishesHidden.contains($0.id)) }
        let open = wishes.items.filter { !isSealed($0) }.map { wish -> ActionWish in
            guard wish.before?.line.isEmpty == false, isClosed(wish.conversation) else { return wish }
            var bare = wish
            bare.before?.line = ""
            return bare
        }
        history.wishes.save(stay + open)
    }
    func keepWishes() {
        guard demo == nil, !ended else { return }
        if !wishesRead { readWishes() }
        wishes.seal(Set(wishes.items.filter(isSealed).map(\.id)))
        let sealed = wishes.items.filter(isSealed)
        keepOpenWishes()
        // Not before it was read: what it has would be lost.
        guard let archive = sealedArchive, wishArchive === archive, sealed != wishesNoted else { return }
        wishesNoted = sealed
        let data: Data? = sealed.isEmpty ? nil : try? JSONEncoder().encode(sealed)
        let before = wishWriting, ids = Set(sealed.map(\.id))
        wishWriting = Task.detached { [weak self] in
            await before?.value
            archive.setNote("actions", data)
            guard data != nil else { return }
            let held = archive.note("actions") == data
            await MainActor.run {
                guard let self, !self.ended, self.wishArchive === archive else { return }
                // Not written: the next pass tries again.
                guard held else { self.wishesNoted = []; return }
                self.wishesArchived.formUnion(ids)
                self.keepOpenWishes()
            }
        }
    }
    /// The archive is here: what was wanted in protected chats before the app closed is shown again, and goes once the keys are.
    func restoreSealedWishes() {
        guard demo == nil, let archive = sealedArchive, wishArchive !== archive else { return }
        let before = wishWriting
        Task.detached { [weak self] in
            await before?.value
            let kept = archive.note("actions").flatMap { try? JSONDecoder().decode([ActionWish].self, from: $0) } ?? []
            await MainActor.run {
                guard let self, self.sealedArchive === archive else { return }
                self.wishArchive = archive
                self.wishesNoted = kept
                self.wishesArchived = Set(kept.map(\.id))
                self.wishes.merge(kept)
                // Those the archive had not got when it was taken away are in the plain file still.
                self.wishes.merge(self.history.wishes.saved.filter { self.wishesHidden.contains($0.id) })
                self.wishesHidden = []
                self.overlayWishes()
                self.hideDeleted()
                self.keepWishes()
                self.notify()
                self.sendWishes()
            }
        }
    }
    /// The keys are taken back: what was wanted in protected chats stays in the archive, out of this session's sight.
    func hideSealedWishes() {
        wishArchive = nil
        wishesNoted = []; wishesArchived = []
        editsKept = editsKept.filter { id, _ in seenMessages[id].map { !isClosed($0) } ?? false }
        let hidden = wishes.items.filter(isSealed)
        guard !hidden.isEmpty else { return }
        wishesHidden.formUnion(hidden.map(\.id))
        wishes.remove(Set(hidden.map(\.id)))
        relayWishes(Set(hidden.map(\.message)))
    }

    // MARK: Sent

    private enum WishOutcome {
        /// The server has it, or it is no longer wanted.
        case done
        /// A part of it is done, or it goes another way.
        case again
        /// It waits. `stop`: the server itself is in trouble, and the others wait too.
        case stays(stop: Bool)
        /// The server does not have it, but may be at it still: it is asked once more a little later.
        case looks
        case refused
    }

    /// The connection went: the next one begins anew.
    func restWishes() {
        wishTimer?.cancel(); wishTimer = nil
        wishRounds = 0
        wishesFresh.removeAll()
    }

    /// `anew`: the connection is back and the list is read, so nothing is waited for any longer. `now`: the person has just asked.
    func sendWishes(anew: Bool = false, now: Bool = false) {
        guard connected, !ended, !wishes.isEmpty else { return }
        if anew { wishRounds = 0; wishFailures = [:] }
        if anew || now { wishTimer?.cancel(); wishTimer = nil }
        let beside = wishesGoing
        guard !beside || wishLanes < 3 && onlyDeletionsOut, nextWish([], beside: beside) != nil else { return }
        wishLanes += 1
        let run = runID
        Task { [weak self] in await self?.carryWishes(run, beside: beside) }
    }
    private var onlyDeletionsOut: Bool { wishesOut.values.allSatisfy { $0 == .delete } }

    /// One at a time: the order holds, and a slow connection is not flooded. Only a deletion the person has just made does not
    /// wait for the answer to another one (`beside`): whichever is first, the same is left.
    private func carryWishes(_ run: Int, beside: Bool) async {
        var passed = Set<String>(), stale = false, plain = true, failed = false, stopped = false, answered = false, paused = false
        while !stopped, connected, !ended, run == runID, !beside || onlyDeletionsOut, let wish = nextWish(passed, beside: beside) {
            let fresh = wishesFresh.contains(wish.id)
            // Many of them after a long absence: the rest of the connection's limit is for reading.
            if !fresh, let pause = wishPause() { paused = true; wishesLater(after: pause); break }
            let out = wish.batch == nil ? [wish.message] : wishes.items.filter { $0.batch == wish.batch }.map(\.message)
            for id in out { wishesOut[id] = wish.kind }
            let outcome = await carry(wish, fresh: fresh)
            for id in out { wishesOut[id] = nil }
            if wish.kind != .reaction { plain = false }
            switch outcome {
            case .done:
                // The server answers again: the pauses begin from the short ones.
                wishRounds = 0; answered = true
                if !fresh { stale = true }
            case .again: break
            case .looks:
                passed.insert(wish.id); wishesFresh.remove(wish.id)
                lookAgain(wish.id)
            case .refused: stale = true
            case .stays(let stop):
                failed = true; stopped = stop
                passed.insert(wish.id)
                // The message may have changed by the next try.
                wishesFresh.remove(wish.id)
                wishFailures[wish.id, default: 0] += 1
            }
        }
        wishLanes -= 1
        guard !ended else { return }
        wishesFresh = wishesFresh.filter(wishes.holds)
        wishFailures = wishFailures.filter { wishes.holds($0.key) }
        wishLooks = wishLooks.filter { wishes.holds($0.key) }
        if stale { refresh() }
        // One waiting for its turn after failures does not wait out the long pause.
        let waited = answered && !paused && wishTimer != nil
        if waited { wishTimer?.cancel(); wishTimer = nil }
        if failed || waited { wishesLater() } else if wishTimer == nil, !wishesGoing { wishRounds = 0 }
        // Reactions the server took are on their messages already.
        if plain, !stale, !failed, passed.isEmpty { notifyIfShown() } else { notify() }
        // Made while the last one was going.
        sendWishes()
    }

    /// The oldest that may go now; of those the server failed on, the one it failed on least, so that none holds the others.
    /// `beside`: a deletion just made, to go beside others.
    private func nextWish(_ passed: Set<String>, beside: Bool) -> ActionWish? {
        let all = !beside && wishTimer == nil && !catchingUp
        var next: ActionWish?, fewest = Int.max
        for wish in wishes.items where !passed.contains(wish.id) && wishesOut[wish.message] == nil && wishLooks[wish.id] != false && (all || wishesFresh.contains(wish.id)) && mayGo(wish) {
            if beside, wish.kind != .delete { continue }
            let failures = wishFailures[wish.id] ?? 0
            if failures < fewest { next = wish; fewest = failures }
        }
        return next
    }
    /// A deletion says nothing of the chat. Anything else waits until it is known how it may go, and for the keys.
    private func mayGo(_ wish: ActionWish) -> Bool {
        if wish.kind == .delete { return true }
        // The archive is read in a moment: nothing can be marked in it before.
        if isSealed(wish), let archive = sealedArchive, wishArchive !== archive, demo == nil { return false }
        switch sealing(wish.conversation, marked: wish.sealed, shared: wish.shared) {
        case .open: return true
        case .sealed: return sealedChats != nil
        case .waits: return false
        }
    }
    private func wishPause() -> TimeInterval? {
        let now = Date()
        wishTimes.removeAll { now.timeIntervalSince($0) >= 60 }
        guard wishTimes.count >= wishPace, let oldest = wishTimes.first else { return nil }
        return max(0.05, 60 - now.timeIntervalSince(oldest))
    }
    /// The pauses of an unconfirmed message (`scheduleResend`): 3, 10 and 30 seconds, then a minute or two for as long as it takes.
    /// Without a connection there is nothing to wait for but the connection.
    private func wishesLater(after pause: TimeInterval? = nil) {
        guard connected, !ended, wishTimer == nil else { return }
        let delay = pause ?? (wishRounds < resendPauses.count ? resendPauses[wishRounds] : Double.random(in: resendEvery))
        if pause == nil { wishRounds += 1 }
        wishTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.wishTimer = nil
            self.sendWishes()
        }
    }

    private func lookAgain(_ id: String) {
        wishLooks[id] = false
        Task { [weak self, pause = wishLookPause] in
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            guard let self, self.wishLooks[id] == false else { return }
            self.wishLooks[id] = true
            self.sendWishes(now: true)
        }
    }

    private func carry(_ wish: ActionWish, fresh: Bool) async -> WishOutcome {
        // The guard of protected chats asks which chat the message is in (`mayLeave`).
        if seenMessages[wish.message] == nil { seenMessages[wish.message] = wish.conversation }
        do {
            if wish.uncertain { return try await lookFor(wish) }
            switch wish.kind {
            case .reaction: return try await carryReaction(wish, fresh: fresh)
            case .edit: return try await carryEdit(wish, fresh: fresh)
            case .delete: return try await carryDeletion(wish, fresh: fresh)
            }
        } catch let error as ChatError {
            if let reason = error.reason, Self.sealingWaits.contains(reason) {
                // The chat's keys have moved on, or the chat has turned protected: the list says so.
                if error.code != 0 { refresh() }
                return .stays(stop: false)
            }
            if Self.unanswered(error) { return .stays(stop: true) }
            if error.code == 404 { return await missing(wish, error.message) }
            return refuse([wish], error.message)
        } catch {
            // The engine cannot seal it now.
            return .stays(stop: false)
        }
    }
    /// Refusals that end once the chat's keys are in order.
    private static let sealingWaits: Set<String> = [waitsForChat, "e2ee_required", "e2ee_not_started", "e2ee_generation", "e2ee_removal_pending", "e2ee_key_changed"]
    /// No answer, or the server's own trouble.
    static func unanswered(_ error: ChatError) -> Bool { error.code == 0 || error.code == 401 || error.code == 408 || error.code == 429 || error.code >= 500 }
    /// Nothing was done, for certain, and it may go later: it never left the device, the server had no room for it (429), or the
    /// chat's keys are not in order. Any other failure without a clear refusal leaves it unknown.
    static func notDone(_ error: ChatError) -> Bool {
        error.reason == ChatError.unsent || error.code == 429 || error.reason.map(sealingWaits.contains) == true
    }

    /// Sends a change, once: that it leaves is on the disk before it does. False: it was changed or taken back in that moment, and
    /// did not go. What it throws leaves the mark, unless nothing was done for certain.
    private func ask(_ op: String, _ params: [String: Any], for all: [ActionWish], _ taps: [ActionWish.Tap] = []) async throws -> Bool {
        for wish in all { wishes.leaves(wish.id, taps) }
        keepWishes()
        let kept = await marksKept(all)
        let goes = all.allSatisfy { wish in
            guard let now = wishes.items.first(where: { $0.id == wish.id }) else { return false }
            return taps.allSatisfy { tap in now.taps.contains { $0.emoji == tap.emoji && $0.active == tap.active } }
        }
        do {
            guard goes, kept else {
                if goes { throw ChatError.server(code: 0, message: Strings.Store.saveFailedShort, reason: ChatError.unsent) }
                didNotLeave(all, taps)
                return false
            }
            wishTimes.append(Date())
            _ = try await client.request(op, params, as: EmptyPayload.self)
            return true
        } catch let error as ChatError where Self.notDone(error) {
            didNotLeave(all, taps)
            throw error
        }
    }
    private func didNotLeave(_ all: [ActionWish], _ taps: [ActionWish.Tap]) {
        for wish in all { wishes.leaves(wish.id, taps, left: false) }
        let gone = Set(all.map(\.message)).subtracting(wishes.touched)
        if !gone.isEmpty { relayWishes(gone) }
        keepWishes()
    }
    /// Neither the plain file nor the archive has any of them without its mark.
    private func marksKept(_ all: [ActionWish]) async -> Bool {
        guard demo == nil else { return true }
        let archived = sealedArchive != nil && all.contains(where: isSealed)
        if archived { await wishWriting?.value }
        return all.allSatisfy { wish in
            guard let now = wishes.items.first(where: { $0.id == wish.id }) else { return true }
            if archived, isSealed(now), wishesNoted.first(where: { $0.id == now.id })?.marked(as: now) != true { return false }
            return history.wishes.saved.first { $0.id == now.id }?.marked(as: now) ?? true
        }
    }
    /// The message as the server has it now; nil: it is gone.
    private func readForWish(_ wish: ActionWish) async throws -> Message? {
        wishTimes.append(Date())
        return try await client.request("messages", ["conversation_id": wish.conversation, "message_id": wish.message], as: MessagePage.self)
            .messages.first { $0.id == wish.message }
    }

    /// The server calls a message missing also when one of the two people has blocked the other: it is looked at first.
    private func missing(_ wish: ActionWish, _ text: String) async -> WishOutcome {
        do {
            guard try await readForWish(wish) != nil else { return drop(wish) }
        } catch let error as ChatError {
            if Self.unanswered(error) { return .stays(stop: true) }
            // The chat itself is closed to me: a message that is gone comes as an empty page.
            return refuse([wish], error.message)
        } catch {
            return .stays(stop: false)
        }
        return refuse([wish], text)
    }
    /// Nobody is told: the message is not there to be changed. The refresh takes it off the screen.
    private func drop(_ wish: ActionWish) -> WishOutcome {
        wishes.remove([wish.id])
        relayWishes([wish.message])
        keepWishes()
        refresh(ChatChange(event: "edited", conversation_id: wish.conversation, message_id: wish.message))
        return .done
    }
    /// The server's last word: the messages are as it has them again. `found`: the message as it was just read.
    private func refuse(_ all: [ActionWish], _ text: String, found: Message? = nil) -> WishOutcome {
        let refused = all.filter { wishes.holds($0.id) }
        // Another came in its place meanwhile, and will hear for itself.
        guard !refused.isEmpty else { return .again }
        wishes.remove(Set(refused.map(\.id)))
        relayWishes(Set(refused.map(\.message)))
        // The list says again which messages are pinned.
        if refused.contains(where: { $0.kind == .delete }) { pinsSignature = "" }
        if let found { takeRead(found) }
        keepWishes()
        refused.forEach(giveBack)
        stepFailed(text, in: refused[0].conversation)
        return .refused
    }
    /// A refused edit's words are not lost: the edit opens again where nothing is being written, else they become the draft of
    /// that place when it has none. Whichever it is, they are there when the edit of this message is opened again (`edit`).
    private func giveBack(_ wish: ActionWish) {
        func empty(_ text: String?) -> Bool { (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let words = wish.edit, !empty(words.text) else { return }
        let chat = wish.conversation, here = chosen?.id == chat && threadRoot == wish.thread
        var kept = loadedRows.first { $0.id == wish.message }.map(unwished)
            ?? Message(id: wish.message, conversation_id: chat, sender_id: selfID, text: "", created_at: wish.at)
        let edited = kept.edited_at
        words.apply(to: &kept, at: 0)
        kept.edited_at = edited
        editsKept[wish.message] = MessageWords(kept)
        // A protected chat's words go only where they are kept as such.
        guard !isSealed(wish) || isClosed(chat) else { return }
        if here, editing == nil, reply == nil, attachmentName(for: chat) == nil, empty(drafts[chat]),
           let row = messages.first(where: { $0.id == wish.message }), row.sender_id == selfID, row.editable {
            edit(unwished(row))
            draftRevision += 1
        } else if let root = wish.thread {
            // The open place's words are in the field; those of a closed thread wait beside it.
            guard empty(here ? drafts[chat] : threadState.drafts[root]) else { return }
            if here { drafts[chat] = words.text; draftRevision += 1 } else { threadState.drafts[root] = words.text }
        } else {
            guard empty(chatDraft(chat)) else { return }
            setChatDraft(chat, words.text)
            draftChanged(chat, inChat: true)
            if here { draftRevision += 1 }
        }
    }
    private func done(_ wish: ActionWish, fresh: Bool, event: String) -> WishOutcome {
        keepWishes()
        // My reaction is on the message since the tap. The end of an edit or a deletion is always told.
        if event == "reaction" { notifyIfShown() } else { notify() }
        if fresh { refresh(ChatChange(event: event, conversation_id: wish.conversation, message_id: wish.message)) }
        return .done
    }

    // MARK: One that left and got no answer

    /// Only the message is read, as often as it takes to get an answer. The server has the change: it is done. It does not: it is
    /// asked once more a few seconds later, for it may have been at it still, and then the change is given up and that is said.
    private func lookFor(_ wish: ActionWish) async throws -> WishOutcome {
        guard var found = try await readForWish(wish) else {
            // Gone is what a deletion wanted; anything else is wanted of nothing.
            guard wish.kind == .delete else { return drop(wish) }
            return deleted([wish], fresh: false)
        }
        switch wish.kind {
        case .delete:
            // Each of a selection is looked for by itself.
            if let batch = wish.batch { wishes.split(batch); keepWishes() }
            return notThere(wish, Strings.Store.actionFailed, found)
        case .edit:
            if found.sealed != nil || isClosed(wish.conversation) { found = await sealedRead([found]).first ?? found }
            guard let edit = wishes.items.first(where: { $0.id == wish.id })?.edit else { return .again }
            if edit.landed(as: found, entry: wish.id) {
                wishes.remove([wish.id])
                takeRead(found)
                return done(wish, fresh: false, event: "edited")
            }
            guard found.sealed == nil || found.sealedState == .opened else { throw Self.waits }
            if edit.conflicts(with: found) { return refuse([wish], Strings.Store.editConflict, found: found) }
            return notThere(wish, Strings.Store.actionFailed, found)
        case .reaction:
            guard found.sealed_reactions != nil || isClosed(wish.conversation) else { return tapsFound(wish, found, mine: Set((found.reactions ?? []).filter(\.me).map(\.emoji))) }
            guard sealedChats != nil else { throw Self.waits }
            // In turn with a vote, as it went (`carryReaction`).
            var outcome = WishOutcome.again
            let row = found
            try await inTurn(["vote:" + wish.message]) { [weak self] in
                guard let self else { return }
                try await self.openOwnReactions(on: row)
                let mine = self.sealedReactionNewest[row.id + "|" + self.selfID].flatMap { self.sealedReactionSets[$0.entry]?.emoji } ?? []
                outcome = self.tapsFound(wish, row, mine: Set(mine))
            }.value
            return outcome
        }
    }
    /// The taps that left, against what is mine on the message now. The others go afterwards.
    private func tapsFound(_ wish: ActionWish, _ found: Message, mine: Set<String>) -> WishOutcome {
        guard let left = wishes.items.first(where: { $0.id == wish.id })?.taps.filter(\.tried), !left.isEmpty else { return .again }
        let there = left.filter { mine.contains($0.emoji) == $0.active }
        wishes.took(wish.id, there)
        let missing = left.count > there.count
        if missing, wishLooks[wish.id] != true {
            takeRead(found); keepWishes()
            return .looks
        }
        wishes.took(wish.id, left)
        wishLooks[wish.id] = nil
        relayWishes([wish.message])
        takeRead(found)
        if missing { stepFailed(Strings.Store.reactionFailed, in: wish.conversation) }
        keepWishes(); notify()
        if wishes.holds(wish.id) { return .again }
        return missing ? .refused : .done
    }
    /// The server does not have it. Said at once it could be wrong: the request may have been still on its way through.
    private func notThere(_ wish: ActionWish, _ text: String, _ found: Message) -> WishOutcome {
        guard wishLooks[wish.id] == true else { return .looks }
        return refuse([wish], text, found: found)
    }

    // MARK: A reaction

    /// The server takes the state wanted, not a toggle.
    private func carryReaction(_ wish: ActionWish, fresh: Bool) async throws -> WishOutcome {
        switch sealing(wish.conversation, marked: wish.sealed, shared: wish.shared) {
        case .waits: throw Self.waits
        case .sealed:
            // My vote on a poll is in the same set (`sealedVote`): one starts from what the other left there.
            var outcome = WishOutcome.again
            try await inTurn(["vote:" + wish.message]) { [weak self] in
                guard let self else { return }
                // The connection may have gone while the vote was awaited.
                outcome = try await self.carrySealedReaction(wish, fresh: fresh && self.wishesFresh.contains(wish.id))
            }.value
            return outcome
        case .open: break
        }
        guard let tap = wish.taps.first else { return drop(wish) }
        guard try await ask("react", ["message_id": wish.message, "emoji": tap.emoji, "active": tap.active], for: [wish], [tap]) else { return .again }
        wishes.took(wish.id, [tap])
        settle(wish) { $0.reactions = ActionWishes.reactions($0.reactions ?? [], [tap]) }
        guard !wishes.holds(wish.id) else { keepWishes(); return .again }
        return done(wish, fresh: fresh, event: "reaction")
    }
    /// In a protected chat my whole set goes as one block: the taps are laid over the set I have there now, whose vote on a poll
    /// stays with it.
    private func carrySealedReaction(_ wish: ActionWish, fresh: Bool) async throws -> WishOutcome {
        let key = wish.message + "|" + selfID
        var shown = loadedRows.first { $0.id == wish.message }.map(unwished)
        let read = !fresh || shown == nil
        if read {
            guard let found = try await readForWish(wish) else { return drop(wish) }
            shown = found
            try await openOwnReactions(on: found)
        } else if let shown { try await openMissingReactions(on: shown) }
        // Without the id its author gave it a block cannot name the message.
        guard let row = shown, row.client_message_id != nil else { return refuse([wish], Strings.Store.reactionFailed) }
        // Changed while the set was being opened: as it is now.
        guard let taps = wishes.items.first(where: { $0.id == wish.id })?.taps, !taps.isEmpty else { return .again }
        let before = sealedReactionNewest[key]
        let mine = before.flatMap { sealedReactionSets[$0.entry]?.emoji } ?? []
        // It is there already, from another device.
        if read, taps.allSatisfy({ mine.contains($0.emoji) == $0.active }) {
            wishes.took(wish.id, taps)
            settle(wish, found: row) { $0.sealed_reactions = row.sealed_reactions }
            return done(wish, fresh: false, event: "reaction")
        }
        let kept = mine.filter { emoji in !taps.contains { $0.emoji == emoji } }
        let wanted = taps.filter(\.active).map(\.emoji)
        guard let params = try await sealedReaction(row, mine: Array((wanted + kept).prefix(3))) else { throw Self.waits }
        // Changed or taken back while it was being sealed: this set never leaves.
        guard wishes.items.first(where: { $0.id == wish.id })?.taps == taps else { sealedReactionNewest[key] = before; return .again }
        do {
            guard try await ask("react", params, for: [wish], taps) else { sealedReactionNewest[key] = before; return .again }
        } catch {
            // The set the server is known to have is the newest again. One it may have taken all the same counts once the server
            // shows it (`sealedFound`).
            let made = sealedReactionNewest[key]
            sealedReactionNewest[key] = before
            if Self.uncertain(error), (error as? ChatError).map(Self.notDone) != true { sealedUnsure[key] = made }
            throw error
        }
        wishes.took(wish.id, taps)
        let block = params["sealed"] as? [String: Any] ?? [:]
        let mineNow = SealedReactionRow(user_id: selfID, block: block["block"] as? String ?? "", entry_id: block["entry_id"] as? String ?? "",
                                        group_id: block["group_id"] as? String ?? "")
        let me = selfID
        settle(wish, found: row) { message in
            message.sealed_reactions = (message.sealed_reactions ?? []).filter { $0.user_id != me } + [mineNow]
        }
        guard !wishes.holds(wish.id) else { keepWishes(); return .again }
        return done(wish, fresh: fresh, event: "reaction")
    }
    /// Before my next set is made from the last one: the one the message shows is opened first when this device has not, as
    /// one of another device of mine. Its emoji and vote would be lost otherwise.
    func openMissingReactions(on message: Message) async throws {
        let key = message.id + "|" + selfID, known = sealedReactionNewest[key]
        let shown = message.sealed_reactions?.last { $0.user_id == selfID }
        guard known == nil || shown.map({ sealedReactionSets[$0.entry_id] == nil }) == true else { return }
        try await openOwnReactions(on: message)
        // The message on screen may be of before the one known here.
        if let known, known.revision > (sealedReactionNewest[key]?.revision ?? 0) { sealedReactionNewest[key] = known }
    }
    /// A set of mine did not open with the connection up. After three such tries, ten seconds apart or more, with nothing heard
    /// of its group and no new connection between them, it is not waited for any longer.
    func neverOpens(_ entry: String, at now: Date) -> Bool {
        let before = sealedReactionTries[entry]
        if let before, now.timeIntervalSince(before.last) < 10 { return before.count >= 3 }
        let count = (before?.count ?? 0) + 1
        sealedReactionTries[entry] = (count, now)
        return count >= 3
    }
    /// My set as the server has it on the message is the newest: one of mine that left and never got there is not.
    func openOwnReactions(on message: Message) async throws {
        let key = message.id + "|" + selfID
        guard let mine = message.sealed_reactions?.last(where: { $0.user_id == selfID }) else { sealedReactionNewest[key] = nil; return }
        let failure = SealedEntry(chat: message.conversation_id, id: "r|" + mine.entry_id), end = Date().addingTimeInterval(5)
        if sealedFailed[failure] != .unverified { sealedFailed[failure] = nil }
        while sealedReactionSets[mine.entry_id] == nil {
            // Not now, and it may open later: a set made without it would take away what it says. Its key may also never
            // come, and what I do now does not wait for that for ever.
            if sealedFailed[failure] == .failed {
                if connected, neverOpens(mine.entry_id, at: Date()) { sealedReactionNewest[key] = nil; return }
                throw Self.waits
            }
            // It does not open on this device: there is nothing to keep of it.
            if sealedFailed[failure] != nil { sealedReactionNewest[key] = nil; return }
            guard sealedChats != nil, connected, Date() < end else { throw Self.waits }
            sealedReactions([mine], on: message)
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        // Only my own set made on this very message is gone on from: the server may show another one in its place.
        if let set = sealedReactionSets[mine.entry_id], sealedReactionsMine.contains(mine.entry_id),
           set.clientMessageID == (message.client_message_id ?? "") {
            sealedReactionNewest[key] = (set.revision, mine.entry_id)
        } else { sealedReactionNewest[key] = nil }
    }

    // MARK: An edit

    /// The words go over whatever another device wrote since the person began: anything but one made with the connection up looks
    /// at the message first.
    private func carryEdit(_ wish: ActionWish, fresh: Bool) async throws -> WishOutcome {
        guard var edit = wish.edit else { return drop(wish) }
        let row: Message
        let shown = loadedRows.first { $0.id == wish.message }.map(unwished)
        // Another device may have changed it since the person began, connection or not.
        if fresh, let shown, isRead(shown), edit.stands(on: shown) {
            row = shown
        } else {
            guard var found = try await readForWish(wish) else { return drop(wish) }
            if found.sealed != nil || isClosed(wish.conversation) { found = await sealedRead([found]).first ?? found }
            guard found.sealed == nil || found.sealedState == .opened else { throw Self.waits }
            // Taken back or replaced while the message was being read.
            guard let now = wishes.items.first(where: { $0.id == wish.id })?.edit else { return .again }
            edit = now
            if edit.landed(as: found, entry: wish.id) {
                wishes.remove([wish.id])
                takeRead(found)
                return done(wish, fresh: false, event: "edited")
            }
            if edit.conflicts(with: found) { return refuse([wish], Strings.Store.editConflict, found: found) }
            row = found
        }
        var params: [String: Any] = ["message_id": wish.message, "text": edit.text]
        var block: SealedBlock?
        switch sealing(wish.conversation, marked: wish.sealed, shared: wish.shared) {
        case .waits: throw Self.waits
        case .open:
            if !edit.mentions.isEmpty { params["mentions"] = edit.mentions.map(\.wire) }
            if !edit.entities.isEmpty { params["entities"] = TextEntity.payload(edit.entities) }
            if let url = edit.link { params["link_preview"] = url }
            if edit.noLink { params["no_link_preview"] = true }
        case .sealed:
            // A new block in place of what was there (ChatStore+Sealed.swift).
            guard let sealed = try await sealedEdit(row, text: edit.text, entities: edit.entities, mentions: edit.mentions, entry: wish.id),
                  let body = sealed["sealed"] as? [String: Any] else { throw Self.waits }
            // Changed or taken back while it was being sealed: these words never leave.
            guard wishes.items.first(where: { $0.id == wish.id })?.edit == edit else { return .again }
            params = sealed
            block = SealedBlock(block: body["block"] as? String ?? "", group_id: body["group_id"] as? String ?? "", entry_id: wish.id)
        }
        guard try await ask("edit", params, for: [wish]) else { return .again }
        wishes.remove([wish.id])
        let words = edit, at = wish.at
        settle(wish, found: row) { message in
            words.apply(to: &message, at: at)
            if let block { message.sealed = block; message.sealedState = .opened }
        }
        // The chat's row is worded by the new block, until the list brings it.
        if let block, let index = conversations.firstIndex(where: { $0.id == wish.conversation && $0.last_id == wish.message }) { conversations[index].last_sealed = block }
        return done(wish, fresh: fresh, event: "edited")
    }
    /// All the message carries is known here: a sealed edit takes the files and the rest of it along.
    private func isRead(_ message: Message) -> Bool {
        guard message.sealed != nil else { return true }
        return SealedEntry(message).flatMap { sealedKnown($0, from: message.sender_id) } != nil
    }

    // MARK: A deletion

    /// A selection goes at once, all of it or none.
    private func carryDeletion(_ wish: ActionWish, fresh: Bool) async throws -> WishOutcome {
        let selection = wish.batch.map { batch in wishes.items.filter { $0.batch == batch } } ?? [wish]
        let going = selection.count > 1 && selectionSupported ? selection : [wish]
        do {
            if going.count > 1 {
                guard try await ask("delete_messages", ["message_ids": going.map(\.message), "for_everyone": wish.everyone], for: going) else { return .again }
            } else {
                guard try await ask("delete", ["message_id": wish.message, "for_everyone": wish.everyone], for: [wish]) else { return .again }
            }
        } catch let error as ChatError where !Self.unanswered(error) && !Self.notDone(error) {
            // One of them is gone already, and none was deleted: the others go by themselves. Gone alone, it is as wanted.
            if error.code == 404 {
                if going.count > 1, let batch = wish.batch {
                    for one in going { wishes.leaves(one.id, left: false) }
                    wishes.split(batch); keepWishes()
                    return .again
                }
            } else { return refuse(going, error.message) }
        }
        return deleted(going, fresh: fresh)
    }
    /// They are gone from the server: nothing here has them any more.
    private func deleted(_ going: [ActionWish], fresh: Bool) -> WishOutcome {
        guard let wish = going.first else { return .done }
        let gone = Set(going.map(\.message))
        gone.forEach { wishes.passOver($0) }
        wishes.remove(Set(going.map(\.id)))
        var rows = messages, aside = window?.attached
        for id in gone {
            wishBase[id] = nil; editsKept[id] = nil
            if pagesOut > 0 { amended[id] = .some(Message?.none) }
            sync?.answered(id, nil)
            keptDeleted(id, in: wish.conversation)
            // The quotes of it go too.
            rows = MessageMerge.applyChange(rows, id: id, replacement: nil)
            aside = aside.map { MessageMerge.applyChange($0, id: id, replacement: nil) }
        }
        if let aside { window?.attached = aside }
        messages = rows
        if isClosed(wish.conversation) { sealedForget(conversation: wish.conversation, ids: Array(gone)) }
        forgetMedia(of: wish.conversation)
        return done(wish, fresh: fresh, event: "deleted")
    }
}
