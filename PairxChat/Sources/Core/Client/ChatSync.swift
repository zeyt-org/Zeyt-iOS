import Foundation

@MainActor public protocol SyncSocket: AnyObject {
    func request<T: Decodable>(_ op: String, _ params: [String: Any], as type: T.Type) async throws -> T
}
extension ChatClient: SyncSocket {}

/// What the sync engine reads from and writes to the screen that owns it.
@MainActor public protocol SyncHost: AnyObject {
    /// The chat screen is visible; hidden conversations are neither loaded nor marked read.
    func isActive() -> Bool
    func selectedConversation() -> String?
    /// False while message search or a jump holds the history position.
    func canMarkRead() -> Bool
    func conversations(_ items: [Conversation])
    func messages(_ update: ([Message]) -> [Message])
    func cursor(_ value: String)
    /// A changed message was re-read; `replacement` is nil when it is no longer visible.
    func messageChanged(id: String, replacement: Message?)
    /// Every message of `user` up to `upTo` in the conversation was erased by a moderator.
    func purged(conversation: String, user: String, upTo: String)
    /// client_message_id values the server has confirmed in the open conversation.
    func confirm(keys: Set<String>)
    /// A new message arrived in its event. False when it cannot be shown from the event alone and has to be fetched.
    func received(_ message: Message) -> Bool
    /// The open conversation was marked read up to `message`.
    func markedRead(conversation: String, message: String)
    /// The root of the thread open over the conversation: its history and read mark
    /// are the thread's.
    func openThreadRoot() -> String?
    /// The open thread was marked read; the thread as the server now gives it.
    func threadRead(_ thread: ThreadInfo)
    /// My communities from a list; nil from a server without them.
    func spaces(_ items: [SpaceSummary]?)
    func synced()
    func failed(_ message: String)
    /// Whether the open chat's page may be shown before the list that was asked with it. `logged`: the chat has an event log.
    func showsAhead(_ page: MessagePage, logged: Bool) -> Bool
    /// The open chat's history is on screen; the list is still to come.
    func shownAhead()
    /// The opened chat's first page does not reach its first unread message yet: an older page is read before it shows.
    func wantsOlderForUnread(_ loaded: [Message]) -> Bool
    /// The opened chat's unread messages, when it may open with one page around the first of them (`history_around`) instead
    /// of the older pages back to it.
    func unreadToOpenAt() -> Int?
    /// That page, given right after the newest one: the host joins the two when they touch.
    func openedAtUnread(_ page: MessagePage)
    /// The opened chat's newest page is asked for: so is the page around the place it was left at, when that one is needed.
    func askPlace()
    /// Waits a moment for that page, when the place is not among the messages the chat opens with (`loaded`; `more`: there
    /// are older ones).
    func placeComes(besides loaded: [Message], more: Bool) async
    /// The newest page is in: the chat opens at the place, if its page has come. `current`: a page as it would be read now.
    func openAtPlace(_ current: (MessagePage) -> MessagePage)
    /// The server does not give the open history to me (any more). True: the host took it off the screen, and it begins anew.
    func historyRefused() -> Bool
    /// The rows this device has of these chats: the list gave them in a way this version cannot read.
    func keptRows(_ ids: [String]) -> [Conversation]
    /// The open history has no log to tell what was edited or deleted in its older pages while events were missed: they are read
    /// again back to this message, and what is older goes until it is scrolled to. Nil: they stay as they are.
    func rereadsTo() -> String?
}

extension SyncHost {
    public func keptRows(_ ids: [String]) -> [Conversation] { [] }
    public func rereadsTo() -> String? { nil }
    public func historyRefused() -> Bool { false }
    public func spaces(_ items: [SpaceSummary]?) {}
    public func openThreadRoot() -> String? { nil }
    public func threadRead(_ thread: ThreadInfo) {}
    public func wantsOlderForUnread(_ loaded: [Message]) -> Bool { false }
    public func showsAhead(_ page: MessagePage, logged: Bool) -> Bool { false }
    public func shownAhead() {}
    public func unreadToOpenAt() -> Int? { nil }
    public func openedAtUnread(_ page: MessagePage) {}
    public func askPlace() {}
    public func placeComes(besides loaded: [Message], more: Bool) async {}
    public func openAtPlace(_ current: (MessagePage) -> MessagePage) {}
}

private struct ConversationList: Decodable {
    var conversations: [Conversation]
    /// Chats whose row does not read: one of them hid every chat. They are not gone — the row known before stands.
    let unread: [String]
    /// Communities: one that does not read is left out, never the chats with it.
    let spaces: [SpaceSummary]?
    private enum CodingKeys: String, CodingKey { case conversations, spaces }
    private struct Lenient: Decodable { let value: SpaceSummary?; init(from decoder: Decoder) throws { value = try? SpaceSummary(from: decoder) } }
    private struct Row: Decodable {
        let value: Conversation?
        var id: String?
        private enum CodingKeys: String, CodingKey { case id }
        init(from decoder: Decoder) throws {
            value = try? Conversation(from: decoder)
            if value == nil { id = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .id) }
        }
    }
    @MainActor func whole(_ host: SyncHost) -> ConversationList {
        guard !unread.isEmpty else { return self }
        var copy = self; copy.conversations += host.keptRows(unread); return copy
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rows = try c.decode([Row].self, forKey: .conversations)
        conversations = rows.compactMap(\.value)
        unread = rows.compactMap(\.id)
        spaces = (try? c.decodeIfPresent([Lenient].self, forKey: .spaces))?.map { $0.compactMap(\.value) }
    }
}
/// What changed in a chat after a known event.
private struct Difference: Decodable {
    /// What the change was about: `purge` names the author and the last of their messages that went.
    struct Payload: Decodable { let user: String?; let up_to: String? }
    struct Event: Decodable { let kind: String; let message: Message?; let message_ids: [String?]?; let payload: Payload? }
    let pts: String
    let events: [Event]
    let more: Bool
    let too_long: Bool
}

/// Pulls the conversation list and the open conversation's newest page after every (re)connect and change
/// notification. Concurrent triggers coalesce into one more pass; changed messages are re-read individually
/// so edits, deletions and reactions also reach older loaded pages and reply quotes. Port of src/chat/sync.ts.
/// A new message that comes inside its event is shown from it, without a pass, unless an event was missed.
/// A group catches up through its event log instead (`difference`): the open one event by event, without re-reading
/// its history page; any other only through the list.
@MainActor public final class ChatSync {
    private let socket: SyncSocket
    private weak var host: SyncHost?
    private var disposed = false
    private var busy = false
    private var dirty = false
    /// A read mark asked for while a pass was running: the pass may have taken its target before the reader moved on.
    private var markAgain = false
    /// Failed read marks retried in a row; reset by one that goes through.
    private var markRetries = 0
    /// Read marks the server does not have yet, by `scope`: made without a connection, refused by a timeout, or of a chat
    /// left before its pass ended. They go with the next pass or connection, whatever chat is open then.
    private struct Owed { let conversation: String; let root: String?; let message: String }
    private var owed: [String: Owed] = [:]
    private var settling = false
    /// The mark on its way now, by `scope`: its echo may come before its answer.
    private var marking: [String: String] = [:]
    private var connected = false
    private var resetHistory = true
    private var initialCursor = false
    private var read: [String: String] = [:]
    /// The newest message the reader has had on screen in each conversation.
    private var seen: [String: String] = [:]
    private var snapshots: [String: String] = [:]
    /// The newest message up to which the open history has no hole (`snapshots` is the newest shown, for the read mark). One
    /// that comes during a pass, or after a missed event, is shown at once, but what lies before it is still to be read: taken
    /// for the place the history reached, it hid the hole before it for good.
    private var joined: [String: String] = [:]
    /// An event never came, or the connection was away: the next pass reads what it was about.
    private var missed = false
    /// The open history may lack something, for the same reasons or because its chat was hidden: until a pass that read its
    /// page ends, nothing that comes is `joined`. A list read meanwhile for the other chats says nothing of it.
    private var openMissed = false
    /// The open chat has not been shown since it was opened: until its first pass ends it takes nothing from events.
    private var opening = true
    /// What came to the open chat since its page was last asked: newer than the page, it is no deletion that the page lacks it.
    private var arrivals: Set<String> = []
    /// What the log changed or took away since then: the page, and the ones bridging it to the history, may have been read
    /// before, and the log does not say it twice.
    private var amended: [String: Message?] = [:]
    private var purges: [(user: String, upTo: String)] = []
    /// The messages of `arrivals` that came in their own events: a chat still loading did not take them (`showAhead`).
    private var arrived: [Message] = []
    /// The open chat's log went on while its first page was on its way.
    private var logWentOn = false
    /// The first event of the open chat that came while the chat had no place in the log yet: the page on its way may be older than
    /// it, and the list newer. The place starts before it.
    private var unplaced: Int64?
    /// The answer to a person's own step changed the message or took it away (a vote, an invitation answered): the page on its
    /// way, which waits for the list, may have been read before it.
    public func answered(_ id: String, _ replacement: Message?) { if busy || asked != nil { amended[id] = .some(replacement) } }
    /// Messages of mine the server has just taken, shown from its answer: the page on its way may not have them.
    public func sent(_ ids: [String]) { if busy || asked != nil { arrivals.formUnion(ids) } }
    private func upToDate(_ page: MessagePage) -> MessagePage {
        guard !amended.isEmpty || !purges.isEmpty else { return page }
        let rows = page.messages.compactMap { row -> Message? in
            if let change = amended[row.id] { return change }
            return purges.contains { row.sender_id == $0.user && row.service == nil && !ChatIDs.before($0.upTo, row.id) } ? nil : row
        }
        return MessagePage(messages: rows, next_cursor: page.next_cursor, newer_cursor: page.newer_cursor)
    }
    private var changes: [String: ChatChange] = [:]
    private var order: [String] = []
    private var lastSeq: UInt64?
    /// The server keeps an event log for every chat (feature `events`).
    public var eventLog = false
    /// The last event of each group already shown; learnt from the list and advanced by `difference`.
    private var pts: [String: Int64] = [:]
    private var groups: Set<String> = []
    private var catching: Set<String> = []
    private var behind: Set<String> = []
    /// How many times in a row a chat's log could not be read.
    private var logFailures: [String: Int] = [:]
    /// The first pause before the log is asked again (nanoseconds).
    var logPause: UInt64 = 2_000_000_000
    private var listing = false
    private var listAgain = false
    /// The place in each group's log as a list last gave it.
    private var places: [String: Int64] = [:]
    /// The place taken from a list read side by side with the page (the gateway reads up to 32 requests at once, in no order):
    /// the page may be a moment older. An event up to there that comes later is read from the log again, not taken for shown.
    private var beside: [String: Int64] = [:]
    /// A list was read on this connection and no event was missed since it was asked: the rows are what the server has.
    public private(set) var listCurrent = false
    /// Moves with every new connection and missed event: a list asked before that is not `listCurrent`.
    public private(set) var gaps = 0
    /// The message being given to the host now follows everything the rows say of its chat: it may join the kept history.
    public private(set) var follows = false
    /// A page of the open history on its way.
    @MainActor private final class Asked {
        let key: String; let root: String?; let missedBefore: Bool; let task: Task<MessagePage, Error>
        /// The page around the first unread message, asked with it (`unreadToOpenAt`).
        let unread: Task<MessagePage, Error>?
        /// `openings` and `gaps` as it was asked.
        let opening: Int, gap: Int
        /// The list has come: the pass shows the page after it.
        var listed = false
        /// The page is being shown without the list (`showAhead`), and whether that is over.
        var ahead: Task<Bool, Error>?, shown = false
        /// Waits for the page to show it ahead.
        var watch: Task<Void, Never>?
        init(key: String, root: String?, missedBefore: Bool, opening: Int, gap: Int, task: Task<MessagePage, Error>, unread: Task<MessagePage, Error>?) {
            self.key = key; self.root = root; self.missedBefore = missedBefore; self.opening = opening; self.gap = gap; self.task = task; self.unread = unread
        }
    }
    /// Asked as a chat was opened during a pass: that pass, or the next one, takes it instead of asking when it gets there.
    private var asked: Asked?
    /// Lists asked together with the open group's log and still to come: a mark waits for them.
    private var marksWait = 0
    /// Moves when a chat is opened: a page asked for the one before is not this one's, even of the same chat.
    private var openings = 0
    /// The least time between two list fetches for groups that are not open (nanoseconds).
    var listPause: UInt64 = 1_000_000_000
    /// The most older pages an opened chat reads to reach its first unread message.
    static let unreadPages = 20
    /// As many unread messages the newest page cannot reach back over: the page around the first of them is asked with it.
    static let unreadAside = 50

    public init(socket: SyncSocket, host: SyncHost) { self.socket = socket; self.host = host }

    public func setConnected(_ value: Bool) { connected = value; if !value { broken() } }
    private func broken() { listCurrent = false; gaps += 1; asked = nil }
    /// The newest message up to which the shown history of the chat, or of its thread (`scope`), has no hole; nil when nothing is
    /// known of it.
    public func wholeUpTo(_ scope: String) -> String? { joined[scope] }
    /// What an earlier run knew (the app was in the background, the socket closed): this one catches up from there.
    public func inherit(_ other: ChatSync) {
        seen = other.seen; snapshots = other.snapshots; joined = other.joined; pts = other.pts; groups = other.groups
        initialCursor = other.initialCursor; opening = other.opening; resetHistory = other.resetHistory
        changes = other.changes; order = other.order
        owed = other.owed
    }
    /// A (re)connect. What is on screen stays: the list comes once,
    /// and the open chat catches up through its log from its last event, or merges its newest page when it has no log;
    /// a gap the page cannot bridge resets it as during a session. Only a first connection loads it from scratch.
    public func ready() async {
        read = [:]
        lastSeq = nil; missed = true; openMissed = true; broken()
        // The chat that is open behind another tab, too: it keeps what it shows and goes on from there when it is back.
        let open = host?.selectedConversation()
        let known = initialCursor && open.map { snapshots[$0] != nil } == true
        guard known, let open else {
            seen = [:]
            snapshots = [:]; joined = [:]
            resetHistory = true
            host?.cursor("")
            initialCursor = false; opening = true
            pts = [:]; groups = []
            await sync()
            await settleMarks()
            return
        }
        if eventLog, groups.contains(open), pts[open] != nil {
            // The list and the log are asked together: waiting for the list to say that the chat's log went on cost a round
            // trip before the new messages showed. With the two, nothing of the time away is left to read.
            missed = false
            // The list was read before any mark sent now: applied after it, it would bring the old count back.
            marksWait += 1
            let list = Task { await self.syncList(reading: open) }
            await catchUp(open, listing: false)
            await list.value
            marksWait -= 1
            // Something happened between the two readings.
            if let known = pts[open], let place = places[open], known < place { await catchUp(open) }
            // What was read while the connection was away.
            await markRead()
            await settleMarks()
            return
        }
        await sync()
        await settleMarks()
    }
    /// Something of the open chat may have passed this connection by, and no number tells so: its newest page is read again.
    public func passedBy() async { openMissed = true; await sync() }
    /// A conversation was opened; its first page replaces whatever history is shown.
    public func opened() {
        initialCursor = false; opening = true; openings += 1; asked = nil
        // A pass is going on (the list, read as the chat before was closed): the page does not wait for its end.
        if busy, connected, !disposed, let host, host.isActive(), let id = host.selectedConversation() { asked = ask(id) }
    }
    /// Asks for the newest page of the open history. What comes from now on may be newer than it.
    private func ask(_ id: String) -> Asked {
        let root = host?.openThreadRoot(), before = openMissed
        openMissed = false
        arrivals = []; amended = [:]; purges = []; arrived = []; logWentOn = false; unplaced = nil
        let socket = socket
        let page = Asked(key: scope(id), root: root, missedBefore: before, opening: openings, gap: gaps, task: Task {
            var history: [String: Any] = ["conversation_id": id]
            if let root { history["thread_id"] = root }
            return try await socket.request("messages", history, as: MessagePage.self)
        }, unread: root == nil && !initialCursor && (host?.unreadToOpenAt() ?? 0) >= Self.unreadAside ? askUnread(id) : nil)
        if !initialCursor { host?.askPlace() }
        page.watch = Task { [weak self] in
            guard let self else { return }
            await self.showAhead(page, id)
        }
        return page
    }
    /// The page `sent` asked for. Refused for good, the history on the screen goes with it.
    private func given(_ sent: Asked, _ id: String) async throws -> MessagePage {
        do { return try await sent.task.value } catch {
            if let code = (error as? ChatError)?.code, code == 403 || code == 404, isOpen(sent, id), host?.historyRefused() == true { resetHistory = true }
            throw error
        }
    }
    /// The chat, or its thread, is still the one the page was asked for.
    private func isOpen(_ sent: Asked, _ id: String) -> Bool {
        guard !disposed, let host else { return false }
        return host.isActive() && host.selectedConversation() == id && host.openThreadRoot() == sent.root && openings == sent.opening
    }
    /// Whether nothing the page needs has to come from the list.
    ///
    /// A chat being opened: it opens at its first unread message, so its row has to be what the server has (`listCurrent`), and
    /// its log goes on from the place known as the page was asked: the page has everything up to there, the log says the rest,
    /// so neither a deletion nor an edit between the two answers is lost. Without either the page waits for the list.
    ///
    /// A chat already on screen gets its newest page merged. One with a log waits: its news come through the log, and a history
    /// that has to start again needs the list's place.
    private func needsNoList(_ sent: Asked, _ id: String) -> Bool {
        let logged = eventLog && groups.contains(id)
        if initialCursor { return !resetHistory && !logged }
        return listCurrent && gaps == sent.gap && (!logged || pts[id] != nil)
    }
    /// Shows the page as soon as it comes, should the list, which on a slow network takes many times longer, still be on its
    /// way or fail. The rest of the pass (counters, the place in the log, marks) waits for the list as before.
    private func showAhead(_ sent: Asked, _ id: String) async {
        guard let page = try? await given(sent, id), !sent.listed, isOpen(sent, id), needsNoList(sent, id),
              let host, host.showsAhead(page, logged: groups.contains(id)) else { return }
        let work = Task<Bool, Error> { [weak self] in
            guard let self, try await self.show(sent, id, listed: nil, host: host) else { return false }
            sent.shown = true
            self.opening = false
            host.shownAhead()
            // What came while the page was on its way and the chat could not take it yet.
            let newest = MessageMerge.merge(page.messages).last?.id
            let late = self.upToDate(MessagePage(messages: self.arrived)).messages.filter { m in newest.map { ChatIDs.before($0, m.id) } ?? true }
            self.arrived = []
            if !late.isEmpty {
                host.messages { MessageMerge.merge(late, $0) }
                late.forEach { self.raiseTop($0, host: host) }
            }
            return true
        }
        sent.ahead = work
        guard (try? await work.value) == true, isOpen(sent, id) else { return }
        if logWentOn { logWentOn = false; await catchUp(id, listing: false) }
        // The pass may be over, its list having failed.
        if !busy { await markRead() }
    }
    private func askUnread(_ id: String) -> Task<MessagePage, Error> {
        let socket = socket
        return Task { try await socket.request("messages", ["conversation_id": id, "from_unread": true], as: MessagePage.self) }
    }
    private func taken(_ id: String) -> Asked {
        if let asked, asked.key == scope(id) { self.asked = nil; return asked }
        return ask(id)
    }
    /// The page for a pass that begins: one shown already, whose pass did not end, is not the newest any more. Nor is one asked
    /// before something came, unless it is being shown ahead of the list, which sees to that itself.
    private func fresh(_ id: String) -> Asked {
        if let old = asked, old.shown || old.ahead == nil && cameSince {
            asked = nil
            if !old.shown {
                // Not to be shown when it comes, and what it was to bring is still missing.
                old.listed = true
                openMissed = openMissed || old.missedBefore
            }
        }
        return taken(id)
    }
    /// Something came to the open chat since its page was asked.
    private var cameSince: Bool { logWentOn || unplaced != nil || !arrivals.isEmpty || !amended.isEmpty || !purges.isEmpty }
    public func invalidate(_ change: ChatChange? = nil) async {
        // A page read before the deletion does not bring the message back, and nothing it is gone from waits for the list.
        if let change, change.event == "deleted", let id = change.message_id, busy || asked != nil, let host, change.conversation_id == host.selectedConversation() {
            amended[id] = .some(nil)
            host.messageChanged(id: id, replacement: nil)
        }
        if let change, let id = change.message_id {
            if changes[id] == nil { order.append(id) }
            changes[id] = change
        }
        let told = change.map(isTold) ?? false
        if told, let change, let id = change.conversation_id, let number = change.pts {
            _ = inOrder(change)
            if number > beside[id] ?? 0 {
                if missed { await sync() } else { await markRead() }
                return
            }
            // Of the time between the page and the list: the page may not have it. The log is read again from there, below.
        }
        if let change, let number = change.pts, let id = change.conversation_id, id == host?.selectedConversation(), opening || pts[id] == nil {
            unplaced = min(unplaced ?? number, number)
        }
        if let change, !told, shown(change) {
            if let id = change.conversation_id, let number = change.pts, eventLog, groups.contains(id), !takesNothing(id) {
                // Without a place in the log of the open chat there is nothing it could follow: the pass gives one.
                if let known = pts[id] {
                    if number > known + 1 { await catchUp(id) } else { pts[id] = max(known, number); join(change, logged: true) }
                } else if host?.selectedConversation() == id { await sync() } else { pts[id] = number }
            } else { join(change, logged: false) }
            await markRead(); return
        }
        if eventLog, let change, let id = change.conversation_id, change.pts != nil, groups.contains(id) {
            // The log brings the changed message itself: no separate re-read.
            if let message = change.message_id { drop(message) }
            // The page may have been read before this event and the list, which gave the place in the log, after it.
            if let number = change.pts, let known = pts[id], number <= known, let place = beside[id], number <= place, host?.selectedConversation() == id { pts[id] = number - 1 }
            if host?.selectedConversation() == id, opening, host?.isActive() == true {
                logWentOn = true
                await sync()
            } else if let host, host.isActive(), host.selectedConversation() == id {
                // A pass reading this chat's page may have read it before this event: the page would then replace the
                // history without what the log just applied, while `pts` has already moved past it, and the message
                // would be missing until the next full pass. The pass goes once more, as for a chat without a log.
                // It brings the list, too.
                let again = busy
                if again { dirty = true }
                await catchUp(id, listing: !again)
            } else {
                // A change of an older message: its place is passed, for the message after it to follow (`follows`).
                if change.message_id != nil, host?.selectedConversation() != id, let number = change.pts, let known = pts[id], number == known + 1 { pts[id] = number }
                await syncListCoalesced()
            }
            // The log tells of this chat only: an event missed before may have been about the one on screen.
            if missed { await sync() }
            return
        }
        // The chat is on screen and the pass only waits for its list: the changed message is not to wait with it. The pass goes
        // once more all the same.
        if busy, connected, !opening, let change, change.message_id != nil, change.event != "deleted", let host, host.isActive(), let id = change.conversation_id, id == host.selectedConversation() {
            dirty = true
            let opened = openings
            _ = try? await reread([change], in: id) { [weak self] in self?.disposed == false && self?.openings == opened && host.isActive() && host.selectedConversation() == id }
            return
        }
        await sync()
    }
    /// Reads changed messages of the open chat one by one. False: another chat is open by now.
    private func reread(_ targets: [ChatChange], in id: String, while current: () -> Bool) async throws -> Bool {
        for target in targets where target.conversation_id == id {
            // Dropped: read already, or brought by the log.
            guard let message = target.message_id, changes[message] != nil else { continue }
            let result = try await socket.request("messages", ["conversation_id": id, "message_id": message], as: MessagePage.self)
            guard current() else { return false }
            guard let known = changes[message] else { continue }
            if known == target { drop(message) }
            host?.messageChanged(id: message, replacement: result.messages.first)
        }
        return true
    }
    /// The open group's log was read past this message before its own event came. The event has the message as it was written: shown
    /// now, it would undo an edit or bring back a message deleted since, and the log does not tell of either twice.
    private func isTold(_ change: ChatChange) -> Bool {
        guard !disposed, connected, eventLog, change.event == "message", change.message != nil, let id = change.conversation_id,
              id == host?.selectedConversation(), groups.contains(id), let number = change.pts, let known = pts[id] else { return false }
        // No further than the place a list gave, the log has said nothing yet: the message is shown, and its later events follow.
        return number <= known && known > beside[id] ?? 0
    }
    /// The message just shown follows what was shown before it: by its place in the log, or — without one — because no event
    /// was missed.
    private func join(_ change: ChatChange, logged: Bool) {
        guard !busy, let message = change.message, logged || !openMissed, let host, host.isActive(), host.selectedConversation() == message.conversation_id,
              message.thread_id == host.openThreadRoot() || message.id == host.openThreadRoot() else { return }
        let key = scope(message.conversation_id)
        if let top = joined[key], ChatIDs.before(top, message.id) { joined[key] = message.id }
    }

    /// The chat that is open, but not on screen: another tab is in front, or the app is away with its socket still up. Its
    /// history takes nothing meanwhile, so its place in the log stays too: from there it catches up when it is back.
    private func isHidden(_ id: String) -> Bool { host?.isActive() == false && host?.selectedConversation() == id }
    /// Its history takes nothing from events now: hidden, or not shown yet.
    private func takesNothing(_ id: String) -> Bool { host?.selectedConversation() == id && (opening || host?.isActive() == false) }

    /// An event the store has taken whole by itself (someone's read mark, my own one's echo, a poll's results): only its
    /// place among the events counts. Without it the next message looked as if one had been missed before it, and the
    /// list and the page were read again for nothing.
    public func heard(_ change: ChatChange) async {
        guard inOrder(change) else { await sync(); return }
        guard eventLog, let id = change.conversation_id, let number = change.pts, groups.contains(id), !takesNothing(id) else { return }
        guard let known = pts[id] else { if host?.selectedConversation() != id { pts[id] = number }; return }
        guard number > known + 1 else { pts[id] = max(known, number); return }
        if host?.selectedConversation() == id { await catchUp(id) } else { await syncListCoalesced() }
    }
    /// Whether my read mark up to `message` is this device's own, sent or on its way.
    public func isOwnMark(_ conversation: String, _ message: String) -> Bool {
        [read[conversation], marking[conversation]].contains { $0.map { !ChatIDs.before($0, message) } ?? false }
    }
    /// Notes the event's number; false when one before it was missed.
    private func inOrder(_ change: ChatChange) -> Bool {
        guard let seq = change.seq else { return true }
        defer { lastSeq = seq }
        let next = lastSeq.map { seq == $0 + 1 } ?? true
        if !next { missed = true; openMissed = true; broken() }
        return next
    }

    /// The open group applies what happened after its last known event: messages, edits, reactions and deletions
    /// one by one; members, settings and read marks come with the list. A log that no longer reaches that far,
    /// or a failure, falls back to a full pass.
    /// `listing`: the list is read after it, unless the caller reads one.
    func catchUp(_ id: String, listing: Bool = true) async {
        guard !disposed, connected, let host else { return }
        guard let from = pts[id] else { await sync(); return }
        if catching.contains(id) { behind.insert(id); return }
        let open = host.selectedConversation() == id
        // The history takes nothing now: its place in the log waits with it.
        if takesNothing(id) { return }
        catching.insert(id)
        // Only while the log is read: what comes during the list and the marks after it reads the log again itself.
        var held = true
        func release() { if held { held = false; catching.remove(id) } }
        defer { release() }
        var cursor = from
        do {
            repeat {
                behind.remove(id)
                var more = true
                while more {
                    let diff = try await socket.request("difference", ["conversation_id": id, "pts": String(cursor)], as: Difference.self)
                    guard !disposed, !open || host.selectedConversation() == id && !takesNothing(id) else { return }
                    logFailures[id] = nil
                    // The log no longer reaches that far: the chat is read whole again.
                    if diff.too_long {
                        pts[id] = nil
                        if host.selectedConversation() == id { resetHistory = true }
                        release()
                        await sync(); return
                    }
                    for event in diff.events {
                        switch event.kind {
                        // Shown from the log, it is the newest to be marked read, as one from its own event.
                        case "message": if let message = event.message, host.received(message) { raiseTop(message, host: host) }
                        case "edit", "reaction":
                            if let message = event.message { if busy { amended[message.id] = .some(message) }; host.messageChanged(id: message.id, replacement: message) }
                        case "delete":
                            for message in (event.message_ids ?? []).compactMap({ $0 }) { if busy { amended[message] = .some(nil) }; host.messageChanged(id: message, replacement: nil) }
                        // A moderator erased everything a member wrote up to `up_to`.
                        case "purge": if let user = event.payload?.user, let upTo = event.payload?.up_to { if busy { purges.append((user, upTo)) }; host.purged(conversation: id, user: user, upTo: upTo) }
                        default: break
                        }
                    }
                    // The place was taken back meanwhile, for an event the page may not have (`beside`): it goes on from there.
                    if let place = pts[id], place < cursor { cursor = place; more = true } else { cursor = Int64(diff.pts) ?? cursor; more = diff.more }
                    pts[id] = cursor
                }
            } while behind.contains(id)
            // Read through, the log leaves no hole before what it brought.
            if !busy, host.selectedConversation() == id, host.openThreadRoot() == nil, let top = snapshots[id] { joined[id] = top }
            release()
            if listing { await syncList() }
            await markRead()
        } catch {
            // Without a connection the next one catches up from the same place.
            guard !disposed, connected else { return }
            release()
            // The newest page shows what is new meanwhile; what the log says of older pages is asked again a little later.
            // A log that keeps failing is given up: the list's place is taken as if all of it had been read.
            let failures = (logFailures[id] ?? 0) + 1
            logFailures[id] = failures
            if failures > 3 { logFailures[id] = nil; pts[id] = nil }
            await sync()
            guard failures <= 3 else { return }
            let pause = logPause << UInt64(failures - 1)
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: pause)
                guard let self, self.logFailures[id] != nil, self.host?.selectedConversation() == id, self.host?.isActive() == true else { return }
                await self.catchUp(id)
            }
        }
    }
    /// A busy group sends an event per message to each member: the list is fetched one pass at a time, and once more
    /// after it for whatever came meanwhile, not sooner than `listPause` after the previous one.
    func syncListCoalesced() async {
        if listing { listAgain = true; return }
        listing = true
        defer { listing = false }
        await syncList()
        while listAgain, !disposed {
            listAgain = false
            try? await Task.sleep(nanoseconds: listPause)
            await syncList()
        }
    }
    /// Only the list: counters, titles, members and read marks, without touching the open history.
    /// `reading`: the open chat's log is being read by the caller.
    func syncList(reading: String? = nil) async {
        guard !disposed, connected, let host else { return }
        do {
            let gap = gaps
            let data = try await socket.request("list", [:], as: ConversationList.self).whole(host)
            guard !disposed else { return }
            if gap == gaps { listCurrent = true }
            learn(data.conversations, reading: reading)
            host.conversations(ConversationOrder.sorted(data.conversations))
            host.spaces(data.spaces)
            // While a pass reads the open chat's page, or its first page is still to come, the chat is not synced: said by
            // a list read for another group, it showed an empty chat and forgot the place it was to open at.
            if tellsOfOpenChat { host.synced() }
        } catch {
            if !disposed, tellsOfOpenChat { host.failed((error as? ChatError)?.message ?? error.localizedDescription) }
        }
    }
    private var tellsOfOpenChat: Bool { !busy && (initialCursor || host?.isActive() != true || host?.selectedConversation() == nil) }
    /// Which chats are groups and how far each one's log goes. The open group keeps its own position: it catches
    /// up through the log, now or — with a pass reading it (`reading`) — after that; hidden, when it is back.
    private func learn(_ conversations: [Conversation], reading: String? = nil) {
        groups = Set(conversations.filter(\.isGroup).map(\.id))
        let open = host?.selectedConversation()
        for c in conversations where c.isGroup {
            guard let number = c.pts.flatMap({ Int64($0) }) else { continue }
            places[c.id] = number
            if c.id == open, eventLog {
                // Without a place yet, the pass that reads its history gives it one (`pass`): the list's alone would say that
                // all up to there is shown.
                if let known = pts[c.id], number > known, c.id != reading, !isHidden(c.id) { Task { await self.catchUp(c.id) } }
            } else {
                pts[c.id] = number
            }
        }
    }
    /// Shows a delivered message from its event. False asks for a pass: nothing was delivered, an event before it was
    /// missed, a pass is already reading an older state, or the open history has no synced page to append to.
    private func shown(_ change: ChatChange) -> Bool {
        let inOrder = inOrder(change)
        // One that came without its message: until the next list nothing says what the chat's newest is.
        if change.event == "message", change.message == nil { broken() }
        guard !disposed, connected, let host, change.event == "message", let message = change.message else { return false }
        // A group's message also follows by its place in the log.
        let next = change.pts.flatMap { number in pts[message.conversation_id].map { number <= $0 + 1 } } ?? true
        follows = inOrder && listCurrent && next
        defer { follows = false }
        guard host.received(message) else { return false }
        let id = message.conversation_id
        // The page on its way may not have it, or the hidden chat did not take it.
        if busy || takesNothing(id) { openMissed = true }
        // Only a message of what is shown — the chat itself, or its open thread — moves what is shown and read.
        if host.isActive(), host.selectedConversation() == id, message.thread_id == host.openThreadRoot() || message.id == host.openThreadRoot() {
            if opening, busy || asked != nil { arrivals.insert(message.id); arrived.append(message) }
            guard snapshots[scope(id)] != nil else { return false }
        }
        raiseTop(message, host: host)
        // A pass that is still owed for an event missed before reads this one's surroundings too.
        return inOrder && !busy && (!missed || eventLog && groups.contains(id) && change.pts != nil)
    }
    private func raiseTop(_ message: Message, host: SyncHost) {
        if busy { arrivals.insert(message.id) }
        let id = message.conversation_id, key = scope(id)
        guard host.isActive(), host.selectedConversation() == id, message.thread_id == host.openThreadRoot() || message.id == host.openThreadRoot(),
              let top = snapshots[key], ChatIDs.before(top, message.id) else { return }
        snapshots[key] = message.id
    }
    public func dispose() { disposed = true }
    /// The reader came back to the newest messages, or scrolled further through the new ones: mark the open
    /// conversation read as far as it was seen, without reloading it.
    public func markRead() async {
        // During a pass the mark waits for its end: it was dropped before, and the chat kept its unread badge although
        // the reader had reached the bottom.
        guard !disposed, let host, host.isActive(), let id = host.selectedConversation(), let latest = snapshots[scope(id)],
              let target = readTarget(id, latest: latest, host: host) else { if busy { markAgain = true }; return }
        owe(id, target)
        if busy || marksWait > 0 { markAgain = true; return }
        guard connected else { return }
        do {
            try await mark(id, target, host: host)
            markRetries = 0
        } catch {
            // Nothing else sends it again until the next event: a few tries, a little apart.
            guard markRetries < 3, !disposed else { return }
            markRetries += 1
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                await self?.markRead()
            }
        }
    }
    /// The mark is the server's to have from now on, whether or not it goes now.
    private func owe(_ id: String, _ target: String) {
        let key = scope(id)
        if owed[key].map({ ChatIDs.before($0.message, target) }) ?? true { owed[key] = Owed(conversation: id, root: host?.openThreadRoot(), message: target) }
    }
    private func paid(_ key: String, _ message: String) {
        if let item = owed[key], !ChatIDs.before(message, item.message) { owed[key] = nil }
    }
    /// Sends the marks of chats no longer open that did not go in their time. The list then has their counts.
    private func settleMarks() async {
        guard !disposed, connected, !busy, !settling, let host else { return }
        settling = true
        defer { settling = false }
        let open = host.selectedConversation().map(scope)
        var any = false
        for (key, item) in owed where key != open {
            do {
                if let root = item.root {
                    _ = try await socket.request("thread_edit", ["conversation_id": item.conversation, "root_id": root, "read_message_id": item.message], as: ThreadInfo.self)
                    if read[key].map({ ChatIDs.before($0, item.message) }) ?? true { read[key] = item.message }
                } else {
                    marking[key] = item.message
                    defer { marking[key] = nil }
                    _ = try await socket.request("read", ["conversation_id": item.conversation, "message_id": item.message], as: EmptyPayload.self)
                    any = true
                }
                guard !disposed else { return }
                paid(key, item.message)
            } catch {
                guard !disposed, connected else { return }
                // Not mine to read any more (left, removed): nothing is owed. Anything else waits for the next time.
                if let code = (error as? ChatError)?.code, (400..<500).contains(code), code != 429 { owed[key] = nil }
            }
        }
        if any { await syncListCoalesced() }
    }
    /// The read mark of the chat, or of its open thread, which moves its own (`thread_edit`) and not the chat's.
    private func mark(_ id: String, _ target: String, host: SyncHost) async throws {
        let key = scope(id), root = host.openThreadRoot()
        owe(id, target)
        marking[key] = target
        defer { if marking[key] == target { marking[key] = nil } }
        if let root {
            let thread = try await socket.request("thread_edit", ["conversation_id": id, "root_id": root, "read_message_id": target], as: ThreadInfo.self)
            paid(key, target)
            guard !disposed else { return }
            if read[key].map({ ChatIDs.before($0, target) }) ?? true { read[key] = target }
            // Left meanwhile, its counter stands on its root in the chat.
            if id == host.selectedConversation() { host.threadRead(thread) }
            return
        }
        _ = try await socket.request("read", ["conversation_id": id, "message_id": target], as: EmptyPayload.self)
        paid(key, target)
        guard !disposed, id == host.selectedConversation(), key == scope(id) else { return }
        if read[key].map({ ChatIDs.before($0, target) }) ?? true { read[key] = target }
        host.markedRead(conversation: id, message: target)
    }
    /// What a history position is kept by: the chat, or a thread of it.
    private func scope(_ id: String) -> String { host?.openThreadRoot().map { "\(id)/\($0)" } ?? id }
    /// A message is read once it was on screen: `message` is the newest one the reader has seen.
    public func seen(upTo message: String) async {
        guard let id = host?.selectedConversation(), ChatIDs.isDigits(message) else { return }
        let key = scope(id)
        if let known = seen[key], !ChatIDs.before(known, message) { return }
        seen[key] = message
        await markRead()
    }
    /// How far the thread was read here, also when the server has not answered yet.
    func readHere(_ id: String, thread root: String) -> String? {
        let key = "\(id)/\(root)"
        return [read[key], marking[key], owed[key]?.message].compactMap { $0 }.max { ChatIDs.before($0, $1) }
    }
    /// The newest message at the bottom when the reader is there, otherwise the newest one seen; nil when that is
    /// already marked. The server never moves the mark back.
    private func readTarget(_ id: String, latest: String, host: SyncHost) -> String? {
        let target: String
        let key = scope(id)
        if host.canMarkRead() { target = latest }
        else if let seen = seen[key] { target = ChatIDs.before(latest, seen) ? latest : seen }
        else { return nil }
        if let done = read[key], !ChatIDs.before(done, target) { return nil }
        return target
    }

    private func targets() -> [ChatChange] { order.compactMap { changes[$0] } }
    private func drop(_ id: String) { changes[id] = nil; order.removeAll { $0 == id } }

    public func sync() async {
        guard !disposed, connected else { return }
        dirty = true
        if busy { return }
        await pass()
        // The marks go once the pass is over: one that cannot go now is no failure of the pass, nor does it hold another chat's.
        if markAgain, !disposed { markAgain = false; await markRead() }
        if !owed.isEmpty { await settleMarks() }
    }
    private func pass() async {
        guard let host else { return }
        busy = true
        defer { busy = false }
        do {
            while dirty && !disposed {
                dirty = false
                let missedBefore = missed
                missed = false
                // Should the pass not end, what was missed still is.
                var ended = false
                defer { if !ended { missed = missed || missedBefore } }
                let targets = targets()
                // The open chat's page is asked with the list, not after its answer: that was a round trip more before
                // the chat showed anything new. They are read in any order (`beside`).
                var sent: Asked?, owing = false
                defer { if !ended { openMissed = openMissed || owing } }
                if host.isActive(), let open = host.selectedConversation() { let page = fresh(open); sent = page; owing = page.missedBefore }
                let gap = gaps
                let data: ConversationList
                do { data = try await socket.request("list", [:], as: ConversationList.self).whole(host) } catch {
                    // The page may do without it: it is shown before the pass counts as failed.
                    if let sent, let open = host.selectedConversation(), isOpen(sent, open), sent.ahead != nil || needsNoList(sent, open) { await sent.watch?.value }
                    throw error
                }
                if disposed { break }
                if gap == gaps { listCurrent = true }
                let id = host.isActive() ? host.selectedConversation() : nil
                // A history read whole has everything the log says up to the list; otherwise the log goes on after the pass
                // from where it stood: the page alone says nothing of edits and deletions in the older ones shown.
                // A page shown ahead of the list goes on from the place it was asked at.
                let own = id.map(scope), page = asked?.key == own ? asked : sent?.key == own ? sent : nil
                page?.listed = true
                if let id, page?.ahead == nil, resetHistory || !initialCursor { pts[id] = nil; logFailures[id] = nil }
                learn(data.conversations, reading: id)
                let listed = id.flatMap { id in data.conversations.first { $0.id == id }?.pts }.flatMap { Int64($0) }
                host.conversations(ConversationOrder.sorted(data.conversations))
                host.spaces(data.spaces)
                for target in targets where target.conversation_id != host.selectedConversation() { if let message = target.message_id { drop(message) } }
                // The list may have closed the open chat (it is gone): its history is not read any more.
                guard let id, host.selectedConversation() == id else { ended = true; host.synced(); continue }
                let current = { [weak self] in !(self?.disposed ?? true) && host.isActive() && id == host.selectedConversation() }
                let key = scope(id)
                // Another chat was opened while the list was on its way, or this one again: the page asked then is the one.
                if sent?.key != key || sent?.opening != openings || asked?.key == key { let page = taken(id); sent = page; owing = owing || page.missedBefore }
                guard let sent else { continue }
                sent.listed = true
                let ahead = sent.ahead
                let shown: Bool
                if let ahead { shown = try await ahead.value } else { shown = try await show(sent, id, listed: listed, host: host) }
                guard shown, current() else { continue }
                // Its page is there, whether or not the rest of the pass comes through.
                opening = false
                guard try await reread(targets, in: id, while: current), current() else { continue }
                ended = true
                host.synced()
                // Not at once after the log itself failed: it is asked again by `catchUp`.
                if eventLog, let listed, let known = pts[id], known < listed, logFailures[id] == nil { Task { [weak self] in await self?.catchUp(id, listing: ahead == nil) } }
            }
        } catch {
            if !disposed { host.failed((error as? ChatError)?.message ?? error.localizedDescription) }
        }
    }
    /// Gives the screen the page `sent` asked for, with the older ones it needs: up to the first unread message, or back to what
    /// is shown. `listed`: the chat's place in its log by the list; nil before the list, when the place known stands.
    /// False: the screen shows something else by now.
    private func show(_ sent: Asked, _ id: String, listed: Int64?, host: SyncHost) async throws -> Bool {
        // An open thread reads its own history; the chat's is the chat's without its threads.
        let root = sent.root, key = sent.key
        var history: [String: Any] = ["conversation_id": id]
        if let root { history["thread_id"] = root }
        var page = try await given(sent, id)
        guard isOpen(sent, id) else { return false }
        // Opened with more unread messages than a page holds: older pages come first, up to the first unread one
        // (at most `unreadPages`, the server counting at most 1000), so the chat opens there and not lower.
        var aside: MessagePage?
        if !initialCursor {
            var loaded = MessageMerge.merge(page.messages), next = page.next_cursor ?? "", pages = 0
            // Where the server gives it, one page around the first unread message in their place. Refused, they are read.
            if !next.isEmpty, host.wantsOlderForUnread(loaded), host.unreadToOpenAt() != nil, let found = try? await (sent.unread ?? askUnread(id)).value {
                guard isOpen(sent, id) else { return false }
                // Shown from what is kept meanwhile, it opens as before.
                if !found.messages.isEmpty, host.unreadToOpenAt() != nil { aside = found }
            }
            while aside == nil, pages < Self.unreadPages, !next.isEmpty, host.wantsOlderForUnread(loaded) {
                var before = history; before["cursor"] = next
                let older = try await socket.request("messages", before, as: MessagePage.self)
                guard isOpen(sent, id) else { return false }
                loaded = MessageMerge.merge(loaded, older.messages); next = older.next_cursor ?? ""; pages += 1
            }
            guard isOpen(sent, id) else { return false }
            if pages > 0 { page = MessagePage(messages: loaded, next_cursor: next) }
        }
        if !initialCursor {
            await host.placeComes(besides: page.messages + (aside?.messages ?? []), more: !(page.next_cursor ?? "").isEmpty)
            guard isOpen(sent, id) else { return false }
        }
        let previousTop = joined[key]
        // More came than one page while the app was away (a busy group): the pages between are read back to the
        // newest message already shown, instead of starting the history again
        // from the newest page and losing the reader's place. A longer gap still starts again.
        // It may have been deleted meanwhile: the place it had is what has to be reached.
        let reaches = { (rows: [Message]) in previousTop.map { top in rows.first.map { !ChatIDs.before(top, $0.id) } ?? false } ?? true }
        if previousTop != nil, !(resetHistory || !initialCursor), !page.messages.isEmpty, !reaches(MessageMerge.merge(page.messages)) {
            var bridged = MessageMerge.merge(page.messages), next = page.next_cursor ?? "", read = 0
            while !reaches(bridged), !next.isEmpty, read < 5 {
                var older = history; older["cursor"] = next
                let more = try await socket.request("messages", older, as: MessagePage.self)
                read += 1
                bridged = MessageMerge.merge(bridged, more.messages); next = more.next_cursor ?? ""
            }
            guard isOpen(sent, id) else { return false }
            if reaches(bridged) { page = MessagePage(messages: bridged, next_cursor: next) }
        }
        var again = false
        if sent.missedBefore, !(resetHistory || !initialCursor), host.rereadsTo() != nil, reaches(MessageMerge.merge(page.messages)) {
            var rows = MessageMerge.merge(page.messages), next = page.next_cursor ?? "", read = 0
            // Asked each time: the reader may load older ones meanwhile.
            let covers = { next.isEmpty || (host.rereadsTo().map { place in rows.first.map { !ChatIDs.before(place, $0.id) } ?? false } ?? false) }
            while !covers(), host.rereadsTo() != nil, read < 5 {
                var older = history; older["cursor"] = next
                // A failure leaves the older ones as they are.
                guard let more = try? await socket.request("messages", older, as: MessagePage.self) else { break }
                guard isOpen(sent, id) else { return false }
                read += 1
                rows = MessageMerge.merge(rows, more.messages); next = more.next_cursor ?? ""
            }
            if host.rereadsTo() != nil, covers() { page = MessagePage(messages: rows, next_cursor: next); again = true }
        }
        page = upToDate(page)
        let reset = MessageMerge.reconcile(existing: [], page: page.messages, previousTop: previousTop).reset
        let replaceHistory = resetHistory || !initialCursor || again
        resetHistory = false
        let complete = (page.next_cursor ?? "").isEmpty
        let newest = MessageMerge.merge(page.messages).last?.id, since = arrivals
        host.messages { old in
            let came = old.filter { m in since.contains(m.id) && m.conversation_id == id && newest.map { ChatIDs.before($0, m.id) } ?? true }
            return MessageMerge.merge(replaceHistory ? page.messages
                : MessageMerge.reconcile(existing: old.filter { $0.conversation_id == id }, page: page.messages, previousTop: previousTop, complete: complete).messages, came)
        }
        if let listed, groups.contains(id), replaceHistory || reset || pts[id] == nil {
            pts[id] = unplaced.map { min(listed, $0 - 1) } ?? listed; beside[id] = listed
        }
        if replaceHistory || reset { host.cursor(page.next_cursor ?? ""); initialCursor = true }
        if let aside { host.openedAtUnread(upToDate(aside)) }
        host.confirm(keys: Set(page.messages.compactMap(\.client_message_id)))
        if let latest = newest {
            snapshots[key] = snapshots[key].flatMap { since.contains($0) && ChatIDs.before(latest, $0) ? $0 : nil } ?? latest
            joined[key] = latest
            // Before the list is drawn: it does not stand at the newest messages first and then jump.
            host.openAtPlace(upToDate)
            if readTarget(id, latest: latest, host: host) != nil { markAgain = true }
        }
        return true
    }
}
