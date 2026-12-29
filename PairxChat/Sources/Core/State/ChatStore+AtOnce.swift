import Foundation

/// What the person changes shows at once, and the server's answer confirms it or takes it back: the options of a vote, a
/// chat muted, pinned, blocked or accepted, its pins. Each waiting change is laid over whatever the server brings meanwhile
/// (`messages.didSet`, `conversations.didSet`), and what is under it is kept as the server last gave it: that is what a
/// refusal puts back, and what the device's cache gets. A newer change of the same thing has a mark of its own, so an
/// earlier one's answer never touches it. Reactions, edits and deletions are kept over a restart and wait for a connection:
/// they have their own way (ChatStore+Wishes.swift).

/// The words of a message, all an edit may change.
struct MessageWords: Equatable {
    var text: String
    var entities: [TextEntity]?
    var mentions: [Mention]?
    var roles: [RoleMention]?
    var card: LinkPreview?
    var edited: Double?

    init(_ message: Message) {
        text = message.text; entities = message.entities; mentions = message.mentions; roles = message.role_mentions
        card = message.link_preview; edited = message.edited_at
    }
    func lay(on message: inout Message) {
        message.text = text; message.entities = entities; message.mentions = mentions; message.role_mentions = roles
        message.link_preview = card; message.edited_at = edited
    }
}

/// A vote on its way. Only the marks on my options are laid over the poll: the shares, who voted and what a quiz says of
/// the answer come from the server.
struct VoteGoing {
    let token: UUID
    let options: [Int]
    var base: Poll
    func laid(on poll: Poll) -> Poll {
        var out = poll
        for index in out.options.indices { out.options[index].chosen = options.contains(index) }
        return out
    }
}

/// The open chat's pins, newest first, and those for me alone.
struct PinsState { var pins: [Message]; var onlyMe: Set<String> }

/// Changes of a chat's pins on their way, in the order they were made, over the pins the server is known to have.
struct PinsGoing {
    var confirmed: PinsState
    var changes: [(id: UUID, apply: (inout PinsState) -> Void)] = []
    var laid: PinsState {
        var out = confirmed
        for change in changes { change.apply(&out) }
        return out
    }
}

/// Changes of one thing on their way, in the order they were made, over what the server is known to have of it: a refused
/// one goes and leaves those made after it. A change sets its own fields only, so it may be laid twice.
struct ChangesGoing<Value> {
    private(set) var confirmed: Value
    private var changes: [(id: UUID, apply: (inout Value) -> Void)] = []
    init(_ value: Value) { confirmed = value }
    var isEmpty: Bool { changes.isEmpty }
    var shown: Value {
        var out = confirmed
        for change in changes { change.apply(&out) }
        return out
    }
    mutating func lay(_ id: UUID, _ apply: @escaping (inout Value) -> Void) { changes.append((id, apply)) }
    /// What the server has with this change alone: for a request that carries more than its own change.
    func asked(_ id: UUID) -> Value {
        var out = confirmed
        changes.first { $0.id == id }?.apply(&out)
        return out
    }
    mutating func answered(_ id: UUID, taken: Bool) {
        guard let index = changes.firstIndex(where: { $0.id == id }) else { return }
        let change = changes.remove(at: index)
        if taken { change.apply(&confirmed) }
    }
    /// The server says what it has.
    mutating func read(_ value: Value) { confirmed = value }
}

/// A privacy setting changed here: the latest choice, and the value the server is known to have.
struct PrivacyGoing { let token: UUID; var confirmed: String?; let show: (ChatStore, String?) -> Void }

/// One field of a chat's row changed here and not answered for yet.
struct RowWish {
    let token = UUID()
    /// Lays the wished value over a row, remembering what was there; false when the row has it already.
    let lay: (inout Conversation) -> Bool
    /// Puts back what the server has.
    let restore: (inout Conversation) -> Void
    /// The server has the value of `row` now: an earlier change of the field was taken.
    let settle: (Conversation) -> Void

    init<V: Equatable>(_ field: WritableKeyPath<Conversation, V>, _ value: V, over row: Conversation) {
        var under = row[keyPath: field]
        lay = { row in
            guard row[keyPath: field] != value else { return false }
            under = row[keyPath: field]; row[keyPath: field] = value
            return true
        }
        restore = { $0[keyPath: field] = under }
        settle = { under = $0[keyPath: field] }
    }
}

extension ChatStore {
    // MARK: Order

    /// Runs `work` once everything started earlier under any of `keys` is done, however it ended: two changes of one message
    /// or chat reach the server in the order they were made, and those of different ones do not wait for each other.
    @discardableResult
    func inTurn(_ keys: [String], _ work: @escaping () async throws -> Void) -> Task<Void, Error> {
        let before = keys.compactMap { turns[$0]?.task }, id = UUID()
        let task = Task { [weak self] in
            for earlier in before { _ = await earlier.result }
            let result: Result<Void, Error>
            do { try await work(); result = .success(()) } catch { result = .failure(error) }
            if let self { for key in keys where self.turns[key]?.id == id { self.turns[key] = nil } }
            try result.get()
        }
        for key in keys { turns[key] = (id, task) }
        return task
    }

    /// Whether the server may have taken the change all the same: no answer, or a connection lost while it was awaited.
    /// Such a change is never sent again by itself; what the server has is read instead.
    nonisolated static func uncertain(_ error: Error) -> Bool {
        guard let error = error as? ChatError else { return false }
        return error.code == 0 || error.code >= 500
    }

    /// Says why a step was not made. It stays a few seconds, though the pass that reads what the server has instead ends
    /// sooner; away from its chat it names the chat.
    func stepFailed(_ error: Error, in chat: String, or fallback: String) {
        stepFailed((error as? ChatError)?.message ?? fallback, in: chat)
    }
    func stepFailed(_ said: String, in chat: String) {
        let name = selected?.id == chat ? "" : known(chat)?.name ?? ""
        let text = name.isEmpty ? said : name + ": " + said, mark = UUID()
        stepError = (mark, text)
        setError(text)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, self.stepError?.mark == mark else { return }
            self.dropStepError(); self.notify()
        }
    }
    /// Another chat opens, or the time is up: it is not said there.
    func dropStepError() {
        if let held = stepError, error == held.text { error = ""; errorRetry = false }
        stepError = nil
    }

    // MARK: Messages

    /// The message as the server has it now, when nothing else tells whether a change of it was made.
    func readAgain(_ message: Message) async -> Message? {
        let page = try? await client.request("messages", ["conversation_id": message.conversation_id, "message_id": message.id], as: MessagePage.self)
        return page?.messages.first { $0.id == message.id }
    }
    /// The words are those an edit has just taken: the field was not drawn again yet, and a second tap on «Отправить» does
    /// not make a message of them.
    func stillTheEdit(_ text: String) -> Bool {
        guard editing == nil, let left = editLeft, left.conversation == selected?.id else { return false }
        return text.trimmingCharacters(in: .whitespacesAndNewlines) == left.text
    }
    /// The field is drawn again well within a second; after that the same words are a message of their own.
    func leaveEdit(_ conversation: String, _ text: String) {
        guard !text.isEmpty else { editLeft = nil; return }
        let mark = UUID()
        editLeft = (mark, conversation, text)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if let self, self.editLeft?.mark == mark { self.editLeft = nil }
        }
    }
    /// Lays the votes still on their way over the messages.
    func overlayChanges() {
        var changed = messages
        var any = false
        for index in changed.indices {
            let id = changed[index].id
            if let vote = votesGoing[id], let poll = changed[index].poll {
                let laid = vote.laid(on: poll)
                if laid != poll { votesGoing[id]?.base = poll; changed[index].poll = laid; any = true }
            }
        }
        guard any else { return }
        changesOverlaying = true
        messages = changed
        changesOverlaying = false
    }
    /// A message as the server has it, for the cache: a change that is refused leaves no trace there.
    func withoutChanges(_ message: Message) -> Message {
        var out = message
        if let vote = votesGoing[message.id], out.poll != nil { out.poll = vote.base }
        return out
    }

    // MARK: Votes

    /// My options are marked from now on. Returns the vote's mark.
    func layVote(_ message: Message, _ poll: Poll, _ options: [Int]) -> UUID {
        let vote = VoteGoing(token: UUID(), options: options, base: votesGoing[message.id]?.base ?? poll)
        votesGoing[message.id] = vote
        if let index = messages.firstIndex(where: { $0.id == message.id }) { messages[index].poll = vote.laid(on: vote.base) }
        notify()
        return vote.token
    }
    /// The vote is answered for: the poll shows what the server has again, unless another vote waits.
    func voteAnswered(_ id: String, _ token: UUID) {
        guard let vote = votesGoing[id], vote.token == token else { return }
        votesGoing[id] = nil
        changeRow(id) { if $0.poll != nil { $0.poll = vote.base } }
    }

    // MARK: Rows

    /// A row as the server has it, for the cache.
    func withoutChanges(_ row: Conversation) -> Conversation {
        guard let wishes = rowWishes[row.id] else { return row }
        var out = row
        for wish in wishes.values { wish.restore(&out) }
        return out
    }
    /// Sets one field of a row, over what the server has of it. Returns the change's mark.
    @discardableResult
    func layRow<V: Equatable>(_ row: inout Conversation, _ field: WritableKeyPath<Conversation, V>, to value: V, op: String) -> UUID {
        let id = row.id
        // Under an earlier change still on its way is what the server has.
        rowWishes[id]?[op]?.restore(&row)
        let wish = RowWish(field, value, over: row)
        rowWishes[id, default: [:]][op] = wish
        row[keyPath: field] = value
        return wish.token
    }
    /// Lays the fields changed here over the chats' rows.
    func overlayRowWishes() {
        var changed = conversations
        var any = false
        for index in changed.indices {
            guard let wishes = rowWishes[changed[index].id] else { continue }
            for wish in wishes.values { if wish.lay(&changed[index]) { any = true } }
        }
        guard any else { return }
        rowWishesLaying = true
        conversations = changed
        rowWishesLaying = false
    }
    /// Sets one field of a chat's row at once and asks the server for it; throws when it refused, with the row put back.
    /// `op` names the field: a second change of it waits for the first one's answer, and only the last one's is shown.
    func changeRow<V: Equatable>(_ id: String, _ field: WritableKeyPath<Conversation, V>, to value: V, op: String, _ params: [String: Any]) async throws {
        var token: UUID?
        if let index = conversations.firstIndex(where: { $0.id == id }) {
            var row = conversations[index]
            token = layRow(&row, field, to: value, op: op)
            conversations[index] = row
            publishUnread(); notify()
        }
        let request = inTurn([op + ":" + id]) { [weak self] in
            guard let self else { return }
            _ = try await self.client.request(op, params, as: EmptyPayload.self)
        }
        let result = await request.result
        guard !ended else { try result.get(); return }
        let newest = token != nil && rowWishes[id]?[op]?.token == token
        switch result {
        case .success:
            if newest { forgetWish(id, op) }
            else if let wish = rowWishes[id]?[op], var row = conversations.first(where: { $0.id == id }) { row[keyPath: field] = value; wish.settle(row) }
            publishUnread(); notify(); refresh()
        case .failure(let error):
            if newest, let wish = rowWishes[id]?[op] {
                forgetWish(id, op)
                if let index = conversations.firstIndex(where: { $0.id == id }) { wish.restore(&conversations[index]) }
            }
            // Whether it was taken is not always known, and a list that came meanwhile with the wished value left no trace
            // under the wish: the next one says.
            publishUnread(); notify(); refresh()
            throw error
        }
    }
    /// The row is as it stands: the change was answered, or another way of changing the same field took over.
    func forgetWish(_ id: String, _ op: String) {
        rowWishes[id]?[op] = nil
        if rowWishes[id]?.isEmpty == true { rowWishes[id] = nil }
    }
    /// A request accepted here that the server has not answered for: until then it learns nothing of the reader.
    func isRequestStill(_ id: String) -> Bool { rowWishes[id]?["request_accept"] != nil || conversations.first { $0.id == id }?.isRequest == true }

    // MARK: Privacy

    /// Shows a privacy choice at once and sends it; a refusal shows what the server has, not an earlier choice still unanswered.
    /// `now`: the value on screen before it.
    @discardableResult
    func changePrivacy(_ key: String, now: String?, to value: String, op: String, _ params: [String: Any],
                       show: @escaping (ChatStore, String?) -> Void) -> Task<Void, Error> {
        let token = UUID(), run = runID
        let confirmed = privacyGoing[key].map(\.confirmed) ?? now
        privacyGoing[key] = PrivacyGoing(token: token, confirmed: confirmed, show: show)
        show(self, value); notify()
        return inTurn(["privacy:" + key]) { [weak self] in
            // The connection it was made on is gone and took the choice back (`stopRun`): it is not made behind the screen.
            guard let self, run == self.runID, !self.ended else { return }
            let result: Result<Void, Error>
            do { _ = try await self.client.request(op, params, as: EmptyPayload.self); result = .success(()) } catch { result = .failure(error) }
            guard run == self.runID, !self.ended else { return }
            if case .success = result { self.privacyGoing[key]?.confirmed = value }
            if let going = self.privacyGoing[key], going.token == token {
                self.privacyGoing[key] = nil
                show(self, going.confirmed); self.notify()
            }
            try result.get()
        }
    }
    /// The server says what a setting is: shown, unless a newer choice waits for its answer.
    func privacyRead(_ key: String, _ value: String?, show: (ChatStore, String?) -> Void) {
        if privacyGoing[key] != nil { privacyGoing[key]?.confirmed = value } else { show(self, value) }
    }
}
