import Foundation

/// A reaction, an edit of a text or a deletion the server has not answered yet:
/// one of each kind for a message, shown at once, kept over a restart and sent once when the connection is up. It is marked as
/// sent before it leaves: with the mark and without an answer it is only looked for on the server, never sent again.
struct ActionWish: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case reaction, edit, delete }
    /// One emoji of mine, wanted on the message or off it. The server takes it as the state wanted, so a repeat does nothing.
    struct Tap: Codable, Equatable, Sendable {
        var emoji: String
        var active: Bool
        /// It left, and nothing says yet whether the server has it.
        var tried = false
        /// The opposite left in the same way before the person changed it to this.
        var after: Bool?
    }
    struct Edit: Codable, Equatable, Sendable {
        var text: String
        var entities: [TextEntity] = []
        var mentions: [Mention] = []
        /// The link whose card the composer showed, or the word that the person closed it.
        var link: String?
        var noLink = false
        /// It left, and nothing says yet whether the server has it.
        var tried = false
        /// What the message said, and when it was last edited, as the person began to change it.
        var original = ""
        var originalEntities: [TextEntity] = []
        var editedAt: Double?
        /// What the message may say without anyone else having changed it: what it said, and the earlier edits of mine that left
        /// and got no answer.
        var known: [String] = []
        /// What the chat's row in the list says while it is the last message there.
        var line: String?

        /// The message as it will be once the server takes the edit.
        func apply(to message: inout Message, at: Double) {
            message.text = text
            message.entities = entities.isEmpty ? nil : entities
            let people = mentions.filter { !$0.user_id.hasPrefix(Mention.rolePrefix) }
            let roles = mentions.filter { $0.user_id.hasPrefix(Mention.rolePrefix) }
                .map { RoleMention(role_id: String($0.user_id.dropFirst(Mention.rolePrefix.count)), offset: $0.offset, length: $0.length) }
            message.mentions = people.isEmpty ? nil : people
            message.role_mentions = roles.isEmpty ? nil : roles
            message.edited_at = at
            // A protected chat's message keeps its card (`sealedReplacing`); an open one's follows the words.
            if message.sealed == nil, let card = message.link_preview {
                let named = link == card.url || text.contains(card.url) || entities.contains { $0.url == card.url }
                if noLink || !named { message.link_preview = nil }
            }
        }
        /// Nobody has edited the message since the person began.
        private func untouched(_ message: Message) -> Bool { abs((message.edited_at ?? 0) - (editedAt ?? 0)) < 0.01 }
        /// The server has it already: the answer was lost. The same words alone do not say so: an edit of the formatting, of who
        /// is named or of the link's card has them too. `entry`: the id its block is sealed for in a protected chat.
        func landed(as message: Message, entry: String) -> Bool {
            if let block = message.sealed, block.entry_id == entry { return true }
            guard message.text == text, (message.entities ?? []) == entities else { return false }
            return tried ? !untouched(message) || original != text || originalEntities != entities : !untouched(message) && link == nil && !noLink
        }
        /// The message was changed by someone else since the person began: another device of theirs.
        func conflicts(with message: Message) -> Bool {
            if tried, message.text == text { return false }
            return !untouched(message) && !known.contains(message.text)
        }
        /// What is shown here is still what the person began to change: it needs no look at the server first.
        func stands(on message: Message) -> Bool { untouched(message) && known.contains(message.text) }
    }

    /// What the chat's row says once its last message is deleted: the message before it.
    struct Before: Codable, Equatable, Sendable {
        /// nil: the chat is left empty.
        var id: String?
        var sender: String?
        var name: String?
        var at: Double?
        /// Of an open chat only: a protected one gives the block, which the archive opens.
        var line = ""
        var service: ServiceAction?
        var sealed: SealedBlock?
    }

    /// Of a protected chat's edit it is also the id its block is sealed for.
    var id = ChatIDs.messageKey()
    var kind: Kind
    var message: String
    var conversation: String
    /// A community's section: it needs no row in the list to be written into (`sealing`).
    var shared = false
    /// Made in a protected chat: it is kept in the device's archive only, and goes sealed or not at all.
    var sealed = false
    var at = Date().timeIntervalSince1970
    var taps: [Tap] = []
    var edit: Edit?
    /// A deletion: for everyone, and of which selection it is one (they go in one request, all of them or none).
    var everyone = false
    var batch: String?
    /// The deleted message was the chat's last one.
    var before: Before?
    /// The root of the thread the message is in: a refused edit's words go back there.
    var thread: String?
    /// A deletion: it left, and nothing says yet whether the server has done it.
    var left: Bool?

    /// Something of it left and got no answer: the server is asked what it has, and it does not go again.
    var uncertain: Bool {
        switch kind {
        case .reaction: return taps.contains(where: \.tried)
        case .edit: return edit?.tried == true
        case .delete: return left == true
        }
    }
    /// As far as what left goes, `other` says the same.
    func marked(as other: ActionWish) -> Bool { taps == other.taps && edit == other.edit && left == other.left }
}

/// All of them, in the order they were made.
struct ActionWishes: Equatable {
    static let limit = 200
    private(set) var items: [ActionWish] = [] { didSet { touched = Set(items.map(\.message)) } }
    /// The messages they are about.
    private(set) var touched: Set<String> = []

    var isEmpty: Bool { items.isEmpty }
    func wish(_ message: String, _ kind: ActionWish.Kind) -> ActionWish? { items.first { $0.message == message && $0.kind == kind } }
    func holds(_ id: String) -> Bool { items.contains { $0.id == id } }
    func deletes(_ message: String) -> Bool { touched.contains(message) && wish(message, .delete) != nil }

    // MARK: Made by the person. False: there is no room for one more.

    /// `new` is the wish to keep it in when the message has none yet. A tap that undoes one still waiting goes nowhere with
    /// it; one that undoes a tap already sent is a tap of its own.
    mutating func tap(_ new: ActionWish, _ emoji: String, active: Bool, tried: Bool = false) -> Bool {
        guard let index = items.firstIndex(where: { $0.message == new.message && $0.kind == .reaction }) else {
            guard items.count < Self.limit else { return false }
            var wish = new
            wish.taps = [ActionWish.Tap(emoji: emoji, active: active, tried: tried)]
            items.append(wish)
            return true
        }
        var taps = items[index].taps
        if let at = taps.firstIndex(where: { $0.emoji == emoji }) {
            if taps[at].active == active { return true }
            let before = taps.remove(at: at)
            // Back to what left and got no answer: it is that one again, and does not go once more.
            let left = tried || (!before.tried && before.after == true)
            if left || before.tried { taps.append(ActionWish.Tap(emoji: emoji, active: active, tried: left, after: before.tried ? true : nil)) }
        } else {
            taps.append(ActionWish.Tap(emoji: emoji, active: active, tried: tried))
        }
        if taps.isEmpty { items.remove(at: index) } else { items[index].taps = taps }
        return true
    }
    /// Takes the place of an earlier edit of the message, and goes after what was made since. The words put back as they were
    /// before any edit left are no wish.
    mutating func edit(_ new: ActionWish) -> Bool {
        guard var edit = new.edit else { return false }
        var wish = new
        if let index = items.firstIndex(where: { $0.message == new.message && $0.kind == .edit }) {
            if let before = items[index].edit {
                edit.original = before.original; edit.originalEntities = before.originalEntities; edit.editedAt = before.editedAt
                edit.known = before.known
                if before.tried, !edit.known.contains(before.text) { edit.known.append(before.text) }
                if edit.known.count > 6 { edit.known = [before.known[0]] + edit.known.suffix(5) }
                if !before.tried, before.known.count <= 1, edit.text == edit.original, edit.entities == edit.originalEntities, edit.link == nil, !edit.noLink {
                    items.remove(at: index)
                    return true
                }
            }
            items.remove(at: index)
        } else if items.count >= Self.limit { return false }
        wish.edit = edit
        items.append(wish)
        return true
    }
    /// Messages deleted together; what else was wanted of them goes.
    mutating func delete(_ new: [ActionWish]) -> Bool {
        let gone = Set(new.map(\.message))
        let left = items.filter { !gone.contains($0.message) }
        guard left.count + new.count <= Self.limit else { return false }
        items = left + new
        return true
    }

    // MARK: On their way

    /// It leaves now: from here on the server may have it. `left` false: it did not leave, or the server said that nothing was done.
    mutating func leaves(_ id: String, _ taps: [ActionWish.Tap] = [], left: Bool = true) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        for tap in taps {
            guard let at = items[index].taps.firstIndex(where: { $0.emoji == tap.emoji }) else { continue }
            if items[index].taps[at].active == tap.active { items[index].taps[at].tried = left }
            // Taken back meanwhile, and there is nothing to take back.
            else if !left, items[index].taps[at].after == true, !items[index].taps[at].tried { items[index].taps.remove(at: at) }
        }
        if items[index].edit != nil { items[index].edit?.tried = left }
        if items[index].kind == .delete { items[index].left = left }
        if items[index].kind == .reaction, items[index].taps.isEmpty { items.remove(at: index) }
    }
    /// The server took these taps; one changed meanwhile stays.
    mutating func took(_ id: String, _ taps: [ActionWish.Tap]) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].taps.removeAll { left in taps.contains { $0.emoji == left.emoji && $0.active == left.active } }
        if items[index].taps.isEmpty { items.remove(at: index) }
    }
    /// Their chat has turned protected.
    mutating func seal(_ ids: Set<String>) {
        guard items.contains(where: { !$0.sealed && ids.contains($0.id) }) else { return }
        var all = items
        for index in all.indices where ids.contains(all[index].id) { all[index].sealed = true }
        items = all
    }
    /// The deletion of this message is done: another one waiting that would give way to it in the chat's row gives way to the one before it.
    mutating func passOver(_ message: String) {
        guard let before = wish(message, .delete)?.before else { return }
        for index in items.indices where items[index].kind == .delete && items[index].before?.id == message { items[index].before = before }
    }
    mutating func remove(_ ids: Set<String>) { items.removeAll { ids.contains($0.id) } }
    /// The message is gone: nothing else is wanted of it. A deletion for everyone still goes.
    mutating func gone(_ message: String) { items.removeAll { $0.message == message && $0.kind != .delete } }
    /// One of a selection is not there any more: each goes by itself.
    mutating func split(_ batch: String) {
        for index in items.indices where items[index].batch == batch { items[index].batch = nil }
    }
    /// What an earlier run kept: what was made since is newer.
    mutating func merge(_ kept: [ActionWish]) {
        var all = items
        for old in kept where !all.contains(where: { $0.id == old.id || ($0.message == old.message && ($0.kind == old.kind || $0.kind == .delete)) }) {
            if old.kind == .delete { all.removeAll { $0.message == old.message } }
            all.append(old)
        }
        guard all.count != items.count || all != items else { return }
        items = all.enumerated().sorted { ($0.element.at, $0.offset) < ($1.element.at, $1.offset) }.map(\.element)
    }

    // MARK: What is shown

    /// A message as the server has it with the wishes laid over; nil for a deleted one.
    func laid(_ message: Message) -> Message? {
        guard touched.contains(message.id) else { return message }
        var out = message
        for wish in items where wish.message == message.id {
            switch wish.kind {
            case .delete: return nil
            case .reaction:
                let before = out.reactions ?? []
                let after = Self.reactions(before, wish.taps)
                if after != before { out.reactions = after }
                out.wishedReactions = true
            case .edit:
                // One not opened yet says so; the words come with it.
                guard let edit = wish.edit, message.sealed == nil || message.sealedState == .opened else { continue }
                edit.apply(to: &out, at: wish.at)
                out.wishedWords = true
            }
        }
        return out
    }
    func withoutDeleted(_ rows: [Message]) -> [Message] {
        items.isEmpty || !rows.contains(where: { deletes($0.id) }) ? rows : rows.filter { !deletes($0.id) }
    }
    /// The chats' rows without the messages being deleted: the last one gives way to the one before it, and the pin goes.
    func rows(_ rows: [Conversation]) -> [Conversation] {
        guard items.contains(where: { $0.kind == .delete }) else { return rows }
        var out = rows
        for index in out.indices {
            if let pin = out[index].pinned, deletes(pin.id) {
                out[index].pinned = nil
                out[index].pinned_count = max(0, (out[index].pinned_count ?? 1) - 1)
            }
            // Deleted one after another, each knows the one before it.
            for _ in 0..<items.count {
                guard let last = out[index].last_id, let deletion = self.wish(last, .delete), deletion.conversation == out[index].id, let before = deletion.before else { break }
                out[index].last_id = before.id
                out[index].last_text = before.line
                out[index].last_service = before.service
                out[index].last_sealed = before.sealed
                out[index].last_sender_id = before.sender
                out[index].last_sender_name = before.name
                if let at = before.at { out[index].last_at = at }
            }
        }
        return out
    }
    /// And with the words of those whose last message is being edited, over what its block says.
    func lines(_ rows: [Conversation]) -> [Conversation] {
        guard items.contains(where: { $0.kind == .edit }) else { return rows }
        var out = rows
        for index in out.indices {
            guard let last = out[index].last_id, let change = self.wish(last, .edit), change.conversation == out[index].id,
                  let line = change.edit?.line, out[index].last_text != line else { continue }
            out[index].last_text = line
        }
        return out
    }
    /// The server's reactions with my taps laid over: mine where I want it, not where I do not; others' counts kept. Laid
    /// over its own result it changes nothing.
    static func reactions(_ current: [Reaction], _ taps: [ActionWish.Tap]) -> [Reaction] {
        var next = current
        for tap in taps {
            if let index = next.firstIndex(where: { $0.emoji == tap.emoji }) {
                guard next[index].me != tap.active else { continue }
                next[index].me = tap.active
                next[index].count += tap.active ? 1 : -1
                if next[index].count <= 0 { next.remove(at: index) }
            } else if tap.active {
                next.append(Reaction(emoji: tap.emoji, count: 1, me: true))
            }
        }
        return next
    }
}

/// The wishes of open chats, and every deletion (ids only), on the device for the account: they go with the rest of its local
/// data on signing out (LocalData). What was wanted in a protected chat is in the device's archive instead.
@MainActor final class ActionWishFile {
    nonisolated static func key(_ account: String) -> String { HistoryCache.key(account) + ".actions" }

    private let account: String
    private let storage: HistoryStorage
    private let gate: HistoryGate
    /// What the file has now.
    private(set) var saved: [ActionWish] = []
    private struct File: Codable { var version: Int; var account: String; var wishes: [ActionWish] }

    init(account: String, storage: HistoryStorage, gate: HistoryGate) { self.account = account; self.storage = storage; self.gate = gate }

    /// nil: the file cannot be read now, and must not be written over.
    func load() -> [ActionWish]? {
        let raw: String?
        do { raw = try storage.read(key: Self.key(account)) } catch { return nil }
        guard let raw, let file = try? JSONDecoder().decode(File.self, from: Data(raw.utf8)), file.version == 1, file.account == account else { return [] }
        saved = file.wishes
        return file.wishes
    }
    func save(_ wishes: [ActionWish]) {
        guard wishes != saved, let data = try? JSONEncoder().encode(File(version: 1, account: account, wishes: wishes)) else { return }
        let key = Self.key(account), text = String(decoding: data, as: UTF8.self), empty = wishes.isEmpty
        var written = false
        gate.write { [storage] in
            do { if empty { try storage.remove(key: key) } else { try storage.write(key: key, value: text) }; written = true } catch {}
        }
        if written { saved = wishes }
    }
}
