import Foundation

/// The part of a protected chat's history the device's archive has without a hole, by its first and last message. Kept in
/// the archive itself, beside the messages: only their ids, nothing they say.
struct SealedSpan: Codable, Equatable, Sendable {
    var from: String
    var to: String
    /// The archive has messages, and no run of them is known to be whole: any other span takes the place of this one.
    static let nothing = SealedSpan(from: "1", to: "0")
    func holds(_ id: String) -> Bool { !ChatIDs.before(id, from) && !ChatIDs.before(to, id) }
    /// The two as one when they touch; otherwise the newer.
    func joined(_ other: SealedSpan) -> SealedSpan {
        guard !ChatIDs.before(to, other.from), !ChatIDs.before(other.to, from) else { return ChatIDs.before(to, other.to) ? other : self }
        return SealedSpan(from: ChatIDs.before(from, other.from) ? from : other.from, to: ChatIDs.before(to, other.to) ? other.to : to)
    }
}

/// What is known of the histories of chats that are not open.
struct AheadState {
    /// The newest message of each chat this connection heard of, from its row or its event. A list read before an event may
    /// come after it: the row alone would then say that nothing is missing.
    var tops: [String: String] = [:]
    /// The top each chat was last read for: a chat whose page does not bring it is not read again and again.
    var tried: [String: String] = [:]
    /// The chats being read, with what came, what was deleted and what I changed since they were asked.
    var reading: [String: (came: [Message], gone: Set<String>, changed: [String: Message])] = [:]
    var workers = 0
    /// When the last pages were asked: the gateway closes a connection with more than 180 requests a minute.
    var asked: [Date] = []
    /// What the archive has of protected chats (`SealedSpan`), once read from it; nil inside: nothing known.
    var spans: [String: SealedSpan?] = [:]
    var spanWrite: Task<Void, Never>?
    /// The service lines of protected chats (calls), which the archive does not keep: in memory, so that such a chat opens
    /// with them. The server writes them in the open; nothing a person wrote is here.
    var service: [String: [Message]] = [:]
    mutating func keepService(_ chat: String, _ rows: [Message]) {
        let lines = rows.filter { $0.sealed == nil && $0.service != nil }
        guard !lines.isEmpty else { return }
        let next = Array(MessageMerge.merge(service[chat] ?? [], lines).suffix(50))
        if next != service[chat] { service[chat] = next }
    }

    mutating func connected() { tops = [:]; tried = [:] }
    mutating func heard(_ chat: String, _ message: String) { if tops[chat].map({ ChatIDs.before($0, message) }) ?? true { tops[chat] = message } }
    /// Whether a history that ends at `last` has the newest message of the chat.
    func reached(_ chat: String, _ last: String) -> Bool { tops[chat].map { !ChatIDs.before(last, $0) } ?? false }
}

/// The histories of chats that are not open. The list knew of a new message and the opened chat did not: what came live only
/// moved the chat's row, and its kept history stayed as it was when the chat was last open, until two requests were answered.
/// Now a message that follows what is kept joins it as it comes, and the chats at the top of the list whose history lacks
/// something are read ahead. A history with a hole is never kept: one that cannot be joined is read again.
///
/// A protected chat's messages go only where they went before, into the device's encrypted archive (6.3 and 9),
/// opened with every check of the open chat (`sealedRead`).
///
/// Nothing here marks a message read or tells anyone that a chat is on screen.
extension ChatStore {
    /// Chats read ahead, from the top of the list, so many at a time, with so many pages each and requests a minute.
    static let aheadChats = 10, aheadAtOnce = 3, aheadPages = 6, aheadMinute = 30
    /// How many read messages stand above the first unread one in a chat opened from what is kept.
    static let aheadContext = 30

    // MARK: What is kept

    /// The kept history of an open (not protected) chat ends with the chat's newest message.
    func keptWhole(_ id: String) -> Bool {
        guard demo == nil, sync?.listCurrent == true, let last = history.messages(id).last?.id else { return false }
        return ahead.reached(id, last)
    }
    /// What an opened chat shows at once of what is kept: from a little above its first unread message, or the place it was
    /// left at. `whole`: all of it is there. A history that has the newest messages but not the first unread one is not
    /// shown while the server can be asked: the chat would open at its bottom and then jump.
    func openingRows(_ kept: [Message], whole: Bool, of chat: Conversation, reach: String?) -> (rows: [Message], whole: Bool) {
        let unread = Self.opensAtUnread(chat)
        if whole, unread, !Self.reachesUnread(kept, unread: chat.unread, readMark: chat.read_id, selfID: selfID) { return connected ? ([], false) : (kept, false) }
        var start = max(0, kept.count - HistoryCache.maxMessages)
        if unread {
            // Without the mark, as many of the others' messages as are unread.
            var left = chat.unread
            let first = chat.read_id.map { mark in kept.firstIndex { ChatIDs.before(mark, $0.id) } }
                ?? kept.lastIndex { row in if row.sender_id != selfID { left -= 1 }; return left == 0 }
            if let first { start = min(start, max(0, first - Self.aheadContext)) }
        }
        if let reach, let place = kept.firstIndex(where: { $0.id == reach }) { start = min(start, max(0, place - Self.aheadContext)) }
        return (Array(kept.dropFirst(start)), whole && !kept.isEmpty)
    }
    /// Of the open chat's history, what has no hole: a message shown after a missed event waits for what was before it.
    func wholePart(_ shown: [Message], of id: String?) -> [Message] {
        guard let id, let top = (sync ?? retiredSync)?.wholeUpTo(id), let last = shown.last?.id, ChatIDs.before(top, last) else { return shown }
        return shown.filter { !ChatIDs.before(top, $0.id) }
    }

    /// A list came: what it names as each chat's newest message may be missing here.
    func keptListed(_ rows: [Conversation]) {
        guard demo == nil else { return }
        for row in rows { if let last = row.last_id, !last.isEmpty { ahead.heard(row.id, last) } }
        readAhead()
    }

    /// A live message of a listed chat, before it moves the chat's row.
    func keptArrived(_ message: Message) {
        let id = message.conversation_id
        guard demo == nil, message.thread_id == nil, !message.id.isEmpty else { return }
        let before = ahead.tops[id], follows = sync?.follows == true
        ahead.heard(id, message.id)
        ahead.reading[id]?.came.append(message)
        guard protectedChats.ready else { return }
        if isClosed(id) {
            guard message.sealed != nil || message.service != nil, sealedArchive != nil else { return }
            Task { [weak self] in await self?.sealedArrived(message, after: follows ? before : nil) }
            return
        }
        let kept = history.messages(id)
        guard let last = kept.last?.id else { readAhead(); return }
        guard ChatIDs.before(last, message.id) else { return }
        // Nothing may lie between the two: the kept history had the chat's newest message, and no event was missed since.
        if follows, let before, !ChatIDs.before(last, before) { history.put(id, kept + [message]) } else { readAhead() }
    }

    func keptDeleted(_ message: String, in id: String) {
        ahead.reading[id]?.gone.insert(message)
        ahead.service[id]?.removeAll { $0.id == message }
        guard demo == nil else { return }
        history.amendChannel(id) { MessageMerge.applyChange($0, id: message, replacement: nil) }
        let kept = history.messages(id)
        guard kept.contains(where: { $0.id == message }) else { return }
        let left = kept.filter { $0.id != message }
        // It was the newest: the one before it is now, and what comes next follows that.
        if ahead.tops[id] == message { ahead.tops[id] = left.last?.id }
        history.put(id, left)
    }

    /// A message of a chat that is not on screen, as the server has it now: my reaction or edit went after the chat was closed.
    func keptChanged(_ message: Message) {
        let id = message.conversation_id
        ahead.reading[id]?.changed[message.id] = message
        guard demo == nil else { return }
        history.amendChannel(id) { MessageMerge.applyChange($0, id: message.id, replacement: message) }
        guard isClosed(id) else {
            var kept = history.messages(id)
            guard let index = kept.firstIndex(where: { $0.id == message.id }) else { return }
            kept[index] = message
            history.put(id, kept)
            return
        }
        guard let archive = sealedArchive, let entry = SealedEntry(message) else { return }
        // The same block may be there already, with the reactions of before.
        if let content = sealedKnown(entry, from: message.sender_id) { sealedKept.remove(entry); sealedKeep(message, content); return }
        Task { [weak self] in
            guard let self else { return }
            _ = await self.sealedRead([message])
            guard self.sealedArchive === archive, let content = self.sealedKnown(entry, from: message.sender_id) else { return }
            self.sealedKept.remove(entry)
            self.sealedKeep(message, content)
        }
    }

    // MARK: Reading ahead

    /// Reads the chats that need it, the top of the list first; a chat being opened goes before them.
    func readAhead() {
        guard demo == nil, connected, foreground else { return }
        while ahead.workers < Self.aheadAtOnce, let id = nextAhead() {
            ahead.workers += 1
            ahead.reading[id] = ([], [], [:])
            ahead.tried[id] = ahead.tops[id]
            Task { [weak self] in
                await self?.readAhead(id)
                guard let self else { return }
                self.ahead.reading[id] = nil
                self.ahead.workers -= 1
                self.readAhead()
            }
        }
    }

    private func nextAhead() -> String? {
        guard sync?.listCurrent == true, !loading, !reaching, protectedChats.ready else { return nil }
        ahead.asked.removeAll { Date().timeIntervalSince($0) > 60 }
        guard ahead.asked.count < Self.aheadMinute else { return nil }
        return conversations.lazy.filter { $0.is_archived != true && !$0.isSection }.prefix(Self.aheadChats).first { chat in
            // More unread messages than are read ahead: it opens with the page around the first of them instead.
            if tooMany(chat), !(isClosed(chat.id) && (ahead.spans[chat.id].map { spanHolds($0, chat.read_id) } ?? true)) { return false }
            guard chat.id != chosen?.id, ahead.reading[chat.id] == nil, let top = ahead.tops[chat.id], ahead.tried[chat.id] != top else { return false }
            if isClosed(chat.id) {
                guard chat.isProtected, sealedChats != nil, sealedArchive != nil else { return false }
                // Not read from the archive yet: then it is, before anything is asked.
                guard let known = ahead.spans[chat.id] else { return true }
                return !spanServes(known, chat)
            }
            let kept = history.messages(chat.id)
            return !(kept.last.map { ahead.reached(chat.id, $0.id) } ?? false) || !Self.reachesUnread(kept, unread: chat.unread, readMark: chat.read_id, selfID: selfID)
        }?.id
    }

    /// More than the pages read ahead reach, unless what is kept already begins before the first of them.
    private func tooMany(_ chat: Conversation) -> Bool { historyAround && chat.unread > Self.aheadPages * 50 }

    private func readAhead(_ id: String) async {
        let run = runID, closed = isClosed(id)
        guard let chat = conversations.first(where: { $0.id == id }) else { return }
        let span = closed ? await sealedSpan(id) : nil
        if closed, spanServes(span, chat) || tooMany(chat) && !spanHolds(span, chat.read_id) { return }
        let kept = closed ? [] : history.messages(id)
        let last = closed ? span?.to : kept.last?.id, gap = sync?.gaps
        var rows: [Message] = [], next = "", pages = 0, enough = false
        repeat {
            // The chat was opened meanwhile, or the connection is another one: what is on screen is read by the sync.
            guard run == runID, connected, chosen?.id != id, pages < Self.aheadPages else { return }
            var params: [String: Any] = ["conversation_id": id]
            if pages > 0 { params["cursor"] = next }
            ahead.asked.append(Date())
            guard let page = try? await client.request("messages", params, as: MessagePage.self) else { return }
            rows = MessageMerge.merge(rows, page.messages); next = page.next_cursor ?? ""; pages += 1
            let touches = last.flatMap { last in rows.first.map { !ChatIDs.before(last, $0.id) } } ?? false
            // Up to the first unread message, with what is kept when the two touch.
            enough = next.isEmpty || Self.reachesUnread(rows, unread: chat.unread, readMark: chat.read_id, selfID: selfID)
                || touches && (closed ? spanHolds(span, chat.read_id) : Self.reachesUnread(kept, unread: chat.unread, readMark: chat.read_id, selfID: selfID)
                               || Self.reachesUnread(MessageMerge.merge(kept, rows), unread: chat.unread, readMark: chat.read_id, selfID: selfID))
        } while !enough
        guard run == runID, chosen?.id != id, closed == isClosed(id), conversations.contains(where: { $0.id == id }), !rows.isEmpty else { return }
        // What came since the first page was asked is newer than it, or in it; events missed meanwhile leave it as it is.
        let since = ahead.reading[id] ?? ([], [], [:])
        let came = gap != nil && sync?.gaps == gap ? since.came : []
        rows = MessageMerge.merge(came, rows).filter { !since.gone.contains($0.id) }.map { since.changed[$0.id] ?? $0 }
        if closed {
            await sealedKeepRead(rows, in: id)
        } else {
            // Read after the page was asked for, in which case it is already there.
            let now = history.messages(id)
            history.put(id, MessageMerge.reconcile(existing: now, page: rows, previousTop: now.last?.id, complete: next.isEmpty).messages)
        }
    }

    // MARK: Protected chats

    private func spanHolds(_ span: SealedSpan?, _ mark: String?) -> Bool { span.flatMap { span in mark.map(span.holds) } ?? false }
    /// What the archive has of the chat is enough to open it with.
    private func spanServes(_ span: SealedSpan?, _ chat: Conversation) -> Bool {
        guard let span, ahead.reached(chat.id, span.to) else { return false }
        return !Self.opensAtUnread(chat) || spanHolds(span, chat.read_id)
    }

    private nonisolated static func note(_ chat: String) -> String { "whole:" + chat }
    func sealedSpan(_ chat: String) async -> SealedSpan? {
        if let known = ahead.spans[chat] { return known }
        guard let archive = sealedArchive else { return nil }
        await ahead.spanWrite?.value
        let read = await Task.detached { archive.note(Self.note(chat)).flatMap { try? JSONDecoder().decode(SealedSpan.self, from: $0) } }.value
        guard sealedArchive === archive else { return nil }
        if let known = ahead.spans[chat] { return known }
        ahead.spans[chat] = .some(read)
        return read
    }
    private func sealedSpan(_ chat: String, is span: SealedSpan?) {
        guard let archive = sealedArchive, ahead.spans[chat] != .some(span) else { return }
        ahead.spans[chat] = .some(span)
        let before = ahead.spanWrite
        ahead.spanWrite = Task.detached { await before?.value; archive.setNote(Self.note(chat), span.flatMap { try? JSONEncoder().encode($0) }) }
    }
    func sealedSpanForget(_ chat: String) { ahead.service[chat] = nil; sealedSpan(chat, is: nil) }

    /// The newest messages in a row that the archive can give again: one that did not open is not in it.
    private static func readable(_ rows: [Message]) -> SealedSpan? {
        let start = rows.lastIndex { $0.sealed != nil && $0.sealedState != .opened }.map { $0 + 1 } ?? 0
        guard start < rows.count, let last = rows.last?.id else { return nil }
        return SealedSpan(from: rows[start].id, to: last)
    }

    /// The open protected chat's history: what of it the archive has without a hole.
    func sealedSpanShown(_ chat: String, _ rows: [Message]) {
        // Read first: what was known from an earlier run is joined, not lost.
        guard let known = ahead.spans[chat] else {
            Task { [weak self] in
                _ = await self?.sealedSpan(chat)
                if self?.ahead.spans[chat] != nil { self?.notify() }
            }
            return
        }
        ahead.keepService(chat, rows)
        guard let shown = Self.readable(rows) else { return }
        sealedSpan(chat, is: known?.joined(shown) ?? shown)
    }

    /// A part of the open protected chat is shown (ChatStore+Window.swift): the archive takes its messages, so of the chat's
    /// history only the run up to the newest, which stands aside, is given again as whole. That run was opened as it came;
    /// it goes to the archive here, for only what is on screen does so by itself.
    func sealedSpanAside(_ chat: String, _ rows: [Message]) {
        let known = rows.map { row -> Message in
            guard let entry = SealedEntry(row), let content = sealedKnown(entry, from: row.sender_id) else { return row }
            if row.sealedState != .opened { sealedKeep(row, content) }
            var row = row; row.sealedState = .opened
            return row
        }
        sealedSpanShown(chat, known)
        if ahead.spans[chat] == .some(nil) { sealedSpan(chat, is: SealedSpan.nothing) }
    }

    /// Opens the messages as the open chat does and gives the archive those that open.
    private func sealedKeepRead(_ rows: [Message], in chat: String) async {
        guard let archive = sealedArchive else { return }
        ahead.keepService(chat, rows)
        let read = await sealedRead(rows)
        for (raw, row) in zip(rows, read) where row.sealedState == .opened {
            if let entry = SealedEntry(raw), let content = sealedKnown(entry, from: raw.sender_id) { await sealedKeep(raw, content)?.value }
        }
        guard sealedArchive === archive, isClosed(chat), let span = Self.readable(read) else { return }
        let known = await sealedSpan(chat)
        guard sealedArchive === archive else { return }
        sealedSpan(chat, is: known?.joined(span) ?? span)
    }

    /// A live message of a protected chat, open or not. `after`: the newest message known before it, when it follows that one.
    private func sealedArrived(_ message: Message, after: String?) async {
        guard let archive = sealedArchive else { return }
        // Its row is having the same block opened: that work is not done twice.
        if let entry = SealedEntry(message) {
            for _ in 0..<100 where sealedOpening.contains(entry) { try? await Task.sleep(nanoseconds: 20_000_000) }
        }
        ahead.keepService(message.conversation_id, [message])
        let read = await sealedRead([message])
        guard sealedArchive === archive, let row = read.first, row.sealed == nil || row.sealedState == .opened else { return }
        if let entry = SealedEntry(message), let content = sealedKnown(entry, from: message.sender_id) { await sealedKeep(message, content)?.value }
        let known = await sealedSpan(message.conversation_id)
        guard sealedArchive === archive else { return }
        if let after, let known, !ChatIDs.before(known.to, after) { sealedSpan(message.conversation_id, is: known.joined(SealedSpan(from: after, to: message.id))) } else { readAhead() }
    }
}
