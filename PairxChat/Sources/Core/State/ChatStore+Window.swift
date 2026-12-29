import Foundation

/// A part of the open history that does not end at its newest message: where a far jump, a chat with hundreds of unread
/// messages or a place left long ago opens, by one request (`history_around`).
///
/// A history with a hole is never shown. So such a part does not join the history that goes up to the newest messages: that
/// one stands aside, whole (`attached`), and goes on taking everything that comes; `ChatStore.messages` and `cursor` are the
/// part's meanwhile. The two never overlap: the moment they touch they are one history again, and there is no window.
/// Nothing of a window is written to the kept history, and the sync knows nothing of it.
public struct HistoryWindow {
    public let id: Int
    /// What `after` takes for the page below.
    var newer: String
    /// The chat opened with it: it holds the first unread message, and all below it is still to be read in order.
    var fromUnread: Bool
    /// The history up to the newest message, and its own `cursor`.
    var attached: [Message]
    var cursor: String
}

/// The page around the place a chat was left at, on its way or here.
@MainActor final class PlaceAsked {
    let target: String, run: Int
    let task: Task<MessagePage, Error>
    private(set) var page: MessagePage?, over = false
    private var taken: Task<Void, Never>?
    init(target: String, run: Int, task: Task<MessagePage, Error>) {
        self.target = target; self.run = run; self.task = task
        taken = Task { page = try? await task.value; over = true }
    }
    /// Until the page is here, but no longer than `seconds`.
    func comes(within seconds: Double) async {
        guard !over, let taken else { return }
        let (end, ended) = AsyncStream.makeStream(of: Void.self)
        Task { await taken.value; ended.finish() }
        let limit = Task { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); ended.finish() }
        for await _ in end {}
        limit.cancel()
    }
}

extension ChatStore {
    /// The server gives a page around a message, and the screen can show one.
    var historyAround: Bool { showsWindows && client.supports("history_around") }
    /// What is loaded of the open history, shown or aside.
    var loadedRows: [Message] { window.map { messages + $0.attached } ?? messages }

    // MARK: In and out

    /// Shows a page around some place. `joins`: nothing replaced the history up to the newest since the page was asked, so a
    /// page that reaches the newest message has no hole before it. False when there is nothing to show, or it is `beyond`.
    @discardableResult
    func show(_ page: MessagePage, fromUnread: Bool = false, joins: Bool) -> Bool {
        let rows = MessageMerge.merge(page.messages), given = page.newer_cursor ?? ""
        let attached = window?.attached ?? messages, bottom = window?.cursor ?? cursor
        // How far back that history reaches with what is only hidden here (ChatStore+Wishes.swift).
        let edge = window == nil ? wishEdge : wishEdgeAside
        guard let first = rows.first?.id, let last = rows.last?.id, !beyond(page, asOpened: fromUnread) else { return false }
        if HistoryPaging.touches(rows, attached) || given.isEmpty && joins {
            let older = attached.first.map { ChatIDs.before(first, $0.id) } ?? true
            freePages(); window = nil
            messages = MessageMerge.merge(rows, attached); cursor = older ? page.next_cursor ?? "" : bottom
            wishesReach(edge)
            return true
        }
        guard !attached.isEmpty else { return false }
        freePages()
        if window == nil { newWhileAway = 0 }
        windowsMade += 1
        wishEdgeAside = edge; wishEdge = nil
        window = HistoryWindow(id: windowsMade, newer: given.isEmpty ? last : given, fromUnread: fromUnread, attached: attached, cursor: bottom)
        messages = rows; cursor = page.next_cursor ?? ""
        return true
    }
    /// The page is newer than all that is loaded without a hole: after a reconnect the history up to the newest messages is
    /// not caught up yet, and what lies between the two is missing. `asOpened`: that history has just come whole.
    func beyond(_ page: MessagePage, asOpened: Bool = false) -> Bool {
        let attached = window?.attached ?? messages
        guard !attached.isEmpty, let first = MessageMerge.merge(page.messages).first?.id else { return false }
        let whole = asOpened ? attached : wholePart(attached, of: threadRoot == nil ? selected?.id : nil)
        return whole.last.map { ChatIDs.before($0.id, first) } ?? true
    }
    /// The page below a window: the window grows, or is one with the newest messages again.
    private func grow(_ page: MessagePage) {
        guard var part = window else { return }
        let rows = MessageMerge.merge(page.messages, messages), newer = page.newer_cursor ?? ""
        if newer.isEmpty || HistoryPaging.touches(rows, part.attached) {
            // `cursor` stays: it is where this history begins.
            let edge = wishEdge
            window = nil
            if part.fromUnread { unreadAway = false }
            messages = MessageMerge.merge(rows, part.attached)
            wishesReach(edge)
        } else {
            // A page that moves nothing is not asked for at once again.
            if newer == part.newer { newerFailedAt = Date() }
            part.newer = newer; window = part
            messages = rows
        }
    }
    /// The newest messages at once, from what stands aside: «к последним», a message of mine, a history that began again.
    public func showNewest() {
        guard let part = window else { return }
        leaveWindow(part)
        notify()
        Task { [weak self] in await self?.sync?.markRead() }
    }
    func leaveWindow(_ part: HistoryWindow) {
        let edge = wishEdgeAside
        freePages(); window = nil; newWhileAway = 0
        messages = part.attached; cursor = part.cursor
        wishesReach(edge)
    }
    /// The page the chat opens with, around its first unread message (ChatSync); the newest one is loaded already. To who has read
    /// nothing in a group the server gives the newest page here too: the older unread messages are then above it.
    public func openedAtUnread(_ page: MessagePage) {
        show(page, fromUnread: true, joins: false)
        unreadAway = window != nil || !Self.reachesUnread(messages, unread: openedUnreadCount, readMark: openedReadMark, selfID: selfID)
        notify()
    }
    /// Of a channel, which has no log: at its bottom a screenful is read again and the rest goes, scrolled up all that is loaded.
    /// Not for a part away from the newest messages.
    public func rereadsTo() -> String? {
        guard selected?.isSection == true, window == nil else { return nil }
        return (readingBottom ? messages.suffix(30).first : messages.first)?.id
    }
    /// How many unread messages the chat opens with, when it may open with a page around the first of them. Not one already
    /// shown from what is kept: the page would take messages in view away.
    public func unreadToOpenAt() -> Int? {
        guard historyAround, window == nil, threadRoot == nil, openedUnreadCount > 0, !openedWhole else { return nil }
        if !historyFresh, let target = reachTarget, messages.contains(where: { $0.id == target }) { return nil }
        return openedUnreadCount
    }

    // MARK: The place a chat was left at

    func pageAround(_ target: String, of id: String, root: String?) async throws -> MessagePage {
        var params: [String: Any] = ["conversation_id": id, "around_message_id": target]
        if let root { params["thread_id"] = root }
        return try await historyPage(params)
    }
    /// Not for a place that is shown from what is kept. A channel or thread asks all the same: its newest page is not read back to
    /// the place (`wantsOlderForUnread`), and would take it off the screen.
    public func askPlace() {
        placeAsked = nil
        guard historyAround, let id = selected?.id, let target = reachTarget,
              selected?.isSection == true || !messages.contains(where: { $0.id == target }) else { return }
        let root = threadRoot
        placeAsked = PlaceAsked(target: target, run: runID, task: Task { [weak self] in
            guard let self else { throw ChatError.cancelled }
            return try await self.pageAround(target, of: id, root: root)
        })
    }
    /// On a slow network the newest messages are shown without it, and the chat goes to the place when it comes (`reachBack`).
    public func placeComes(besides loaded: [Message], more: Bool) async {
        guard more, let asked = placeAsked, reachTarget == asked.target, !loaded.contains(where: { $0.id == asked.target }),
              loaded.allSatisfy({ ChatIDs.before(asked.target, $0.id) }) else { return }
        await asked.comes(within: placeWait)
    }
    public func openAtPlace(_ current: (MessagePage) -> MessagePage) {
        guard let asked = placeAsked, asked.run == runID, reachTarget == asked.target, let page = asked.page.map(current), !cursor.isEmpty,
              let first = messages.first, ChatIDs.before(asked.target, first.id) else { return }
        placeAsked = nil; reachTarget = nil
        if page.messages.contains(where: { $0.id == asked.target }) { show(page, joins: false) }
        notify()
    }
    /// Pages on their way belong to the part shown before.
    private func freePages() {
        moreRequest += 1; moreBusy = false; moreFailedAt = nil
        newerRequest += 1; newerBusy = false; newerFailedAt = nil
    }
    /// The open history starts again (`restartHistory`): nothing stands aside any more.
    func forgetWindow() {
        freePages()
        window = nil; wishEdgeAside = nil; unreadAway = false; newWhileAway = 0
    }

    // MARK: Down

    /// The next messages below a window; the list asks before its end is in view. One request at a time.
    public func moreNewer() {
        guard let id = selected?.id, let part = window, connected, !newerBusy, !jumpLock else { return }
        if let failed = newerFailedAt, Date().timeIntervalSince(failed) < 3 { return }
        newerRequest += 1
        let run = runID, ticket = newerRequest
        var params: [String: Any] = ["conversation_id": id, "after": part.newer]
        if let root = threadRoot { params["thread_id"] = root }
        newerBusy = true
        Task { [weak self] in
            guard let self else { return }
            let current = { self.runID == run && self.selected?.id == id && self.newerRequest == ticket && self.window?.id == part.id }
            do {
                let page = try await self.historyPage(params)
                if current() { self.grow(page) }
            } catch {
                if current() {
                    self.newerFailedAt = Date()
                    self.error = (error as? ChatError)?.message ?? Strings.Store.historyFailed; self.errorRetry = true
                    // As for older history: a list that stands still at its end does not ask again by itself.
                    Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 3_200_000_000)
                        guard let self, current(), !self.newerBusy, self.connected else { return }
                        self.onMoreRetry?()
                    }
                }
            }
            guard self.newerRequest == ticket else { return }
            self.newerBusy = false; self.notify()
        }
    }

    // MARK: What comes meanwhile

    /// New messages of the open history go after its newest one, on screen or aside.
    func joinNewest(_ rows: [Message]) {
        guard let part = window else { messages = MessageMerge.merge(messages, rows); return }
        // One older than what stands aside would say that nothing lies between them.
        let new = rows.filter { row in part.attached.first.map { !ChatIDs.before(row.id, $0.id) } ?? true }
        let known = Set(part.attached.map(\.id))
        newWhileAway += new.filter { $0.sender_id != selfID && !known.contains($0.id) }.count
        window?.attached = MessageMerge.merge(part.attached, new)
    }
    /// Changes loaded messages where they are.
    func changeRows(_ change: (Message) -> Message) {
        messages = messages.map(change)
        if let part = window { window?.attached = part.attached.map(change) }
    }
    func changeRow(_ id: String, _ change: (inout Message) -> Void) {
        if let index = messages.firstIndex(where: { $0.id == id }) { change(&messages[index]) }
        else if let index = window?.attached.firstIndex(where: { $0.id == id }) { change(&window!.attached[index]) }
    }

    // MARK: Read marks

    /// The mark says «read up to here», everything above it included. What is seen in a part that begins below the first
    /// unread message moves it nowhere: between the two are messages nobody has seen. Reaching the bottom does, as ever.
    var readsInOrder: Bool {
        guard window != nil || unreadAway else { return true }
        if window?.fromUnread == true || cursor.isEmpty { return true }
        guard let mark = threadRoot == nil ? selected?.read_id : openThread?.read_message_id, let first = messages.first?.id else { return false }
        return !ChatIDs.before(mark, first)
    }
}
