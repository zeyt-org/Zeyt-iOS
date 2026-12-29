import Foundation

/// What this device remembers of a chat it has seen protected.
public struct RememberedChat: Codable, Equatable, Sendable {
    /// The last message before protection began: the earliest place the server ever named.
    public var since: String
    public var at: Double?
    public var generations: [ChatGeneration]?
    /// The other person's account, in a personal chat; «Заметки» have none. Who a chat is with never changes: it is
    /// what was seen first.
    public var peer: String?
    public var saved: Bool?
}

/// A group made on this device while it is not settled whether it is protected (`ChatStore.protectNewGroup`): nothing
/// written into it leaves until it is, through a restart too.
public struct SettlingGroup: Codable, Equatable, Sendable {
    /// Whom its maker chose, by their ids in the chat.
    public var chosen: [String]
    /// The MLS group begun for it: a repeat goes on with that one.
    public var group: Data?
    /// Whom the server did not let in is not known: the group's people are some of `chosen`.
    public var some: Bool?
    /// Listed while the creation of this request ID has no answer: it may be the group that one made.
    public var maker: String?
    /// Held before it was known whether this device does protected chats: if it does not, the group is let go.
    public var early: Bool?
    public init(chosen: [String], group: Data? = nil, some: Bool? = nil, maker: String? = nil, early: Bool? = nil) {
        self.chosen = chosen; self.group = group; self.some = some; self.maker = maker; self.early = early
    }
}

/// A group asked for whose answer has not come (`ChatStore.createGroup`), kept from before the request: it is asked for again
/// under the same request ID, and the server makes it once.
public struct CreatingGroup: Codable, Equatable, Sendable {
    public var title: String
    public var chosen: [String]
    /// The newest chat known before the request: the group's id is a later one.
    public var after: String
    /// When, seconds Unix.
    public var at: Double
    /// Its group is held until it is settled whether it is protected.
    public var seals: Bool
    /// It was not known then whether this device does protected chats (`SettlingGroup.early`).
    public var early: Bool
    /// Later groups of mine that another request made.
    public var others: [String] = []
}

/// A chat once seen protected stays protected on this device, whatever the server lists later (decision 5): otherwise the server could switch encryption off without a word. It is kept in a file of its
/// own — not in the read cache, which may be cleared — until the account signs out. Every chat the server lists goes
/// through `taken`, so that all of the app sees a protected chat as one.
@MainActor public final class ProtectedChats {
    nonisolated public static func key(_ account: String) -> String { "protected-" + JSEncoding.encodeURIComponent(account) }

    private struct File: Codable { var version = 1; var chats: [String: RememberedChat]; var settling: [String: SettlingGroup]?; var creating: [String: CreatingGroup]? }
    private let storage: HistoryStorage
    private let key: String
    private var chats: [String: RememberedChat] = [:]
    private var groups: [String: SettlingGroup] = [:]
    private var made: [String: CreatingGroup] = [:]
    private var read = false
    private var unsaved = false
    /// Told of them now, and whenever one more is remembered: what draws notifications without the app has to know too.
    public var onChange: ((Set<String>) -> Void)? { didSet { onChange?(ids) } }

    public init(account: String, storage: HistoryStorage) {
        self.storage = storage
        key = Self.key(account)
        load()
    }

    /// Whether what was remembered before is here. Until then — the file cannot be read while a phone has not been
    /// unlocked — nothing says that a personal chat is open.
    public var ready: Bool { load(); return read }

    private func load() {
        guard !read else { return }
        let text: String?
        do { text = try storage.read(key: key) } catch { return }
        read = true
        guard let text else { return }
        // A file that is written whole and does not read was damaged here: what can be known again is, from the cache
        // and the list. It is never a reason to take a chat for an open one that is listed as protected.
        guard let file = try? JSONDecoder().decode(File.self, from: Data(text.utf8)) else { unsaved = true; return save() }
        for (id, chat) in file.chats { keep(id, chat) }
        groups.merge(file.settling ?? [:]) { now, _ in now }
        made.merge(file.creating ?? [:]) { now, _ in now }
        save()
    }

    private func save() {
        guard unsaved else { return }
        onChange?(Set(chats.keys))
        guard read, let data = try? JSONEncoder().encode(File(chats: chats, settling: groups.isEmpty ? nil : groups, creating: made.isEmpty ? nil : made)) else { return }
        // Tried again with the next chat that comes: until it is written, this run remembers.
        do { try storage.write(key: key, value: String(decoding: data, as: UTF8.self)); unsaved = false } catch {}
    }

    /// Two things known of a chat: the earlier start, and the newer generations.
    private func keep(_ id: String, _ chat: RememberedChat) {
        guard var known = chats[id] else { chats[id] = chat; unsaved = true; return }
        let before = known
        if ChatIDs.before(chat.since, known.since) { known.since = chat.since }
        if let generations = chat.generations, !generations.isEmpty { known.generations = generations }
        known.at = known.at ?? chat.at
        if known.peer == nil, known.saved == nil { known.peer = chat.peer; known.saved = chat.saved }
        if known != before { chats[id] = known; unsaved = true }
    }

    /// The new groups not settled yet, in the same file: it is read before anything can be sent and goes with the account.
    public var settling: [String: SettlingGroup] { load(); return groups }
    /// nil: it is settled.
    public func settle(_ id: String, _ group: SettlingGroup?) {
        load()
        guard groups[id] != group else { return }
        groups[id] = group; unsaved = true
        save()
    }
    /// The creations without an answer, by their request ID.
    public var creating: [String: CreatingGroup] { load(); return made }
    /// nil: it is answered.
    public func create(_ key: String, _ group: CreatingGroup?) {
        load()
        guard made[key] != group else { return }
        made[key] = group; unsaved = true
        save()
    }

    /// What stays over «Выйти» (LocalData.signOut): which groups are held and whom each maker chose. What was written into
    /// them stays in the queue and must not leave open after the next sign-in. nil: nothing is held.
    static func heldAtSignOut(_ account: String, _ storage: HistoryStorage) -> String? {
        guard let text = try? storage.read(key: key(account)), let file = try? JSONDecoder().decode(File.self, from: Data(text.utf8)),
              let held = file.settling, !held.isEmpty else { return nil }
        let bare = held.mapValues { SettlingGroup(chosen: $0.chosen, some: $0.some) }
        return (try? JSONEncoder().encode(File(chats: [:], settling: bare))).map { String(decoding: $0, as: UTF8.self) }
    }

    public func holds(_ id: String) -> Bool { load(); return chats[id] != nil }
    /// Whether one of them is with this account, listed by the server now or not.
    public func holds(peer account: String) -> Bool { load(); return !account.isEmpty && chats.values.contains { $0.peer == account } }

    /// Whether the message was written after the chat's protection began: in the open, the server has none such.
    public func covers(_ conversation: String, _ message: String) -> Bool {
        chats[conversation].map { !message.isEmpty && ChatIDs.before($0.since, message) } ?? false
    }
    public var ids: Set<String> { load(); return Set(chats.keys) }

    /// The chats as this device knows them: one it remembers as protected is, from where that began. Two people have
    /// one chat, and so do «Заметки»: another beside a protected one is protected too, and cannot be written into.
    public func taken(_ listed: [Conversation]) -> [Conversation] {
        load()
        // Nothing remembered and nothing listed as protected: every row is as it came, and the same array says so at once.
        if chats.isEmpty, !listed.contains(where: { $0.e2ee_since != nil }) { save(); return listed }
        for chat in listed {
            guard let since = chat.e2ee_since else { continue }
            keep(chat.id, RememberedChat(since: since, at: chat.e2ee_at, generations: chat.generations,
                                        peer: chat.isShared || chat.is_saved ? nil : chat.mobile_account_id, saved: chat.is_saved ? true : nil))
        }
        let peers = Set(chats.values.compactMap(\.peer)), notes = chats.values.contains { $0.saved == true }
        let out = listed.map { chat -> Conversation in
            if chats[chat.id] == nil, !chat.isShared, chat.is_saved ? notes : chat.mobile_account_id.map(peers.contains) == true {
                // With whom it is as well: later the server cannot say that it is with someone else.
                keep(chat.id, RememberedChat(since: "0", peer: chat.is_saved ? nil : chat.mobile_account_id, saved: chat.is_saved ? true : nil))
            }
            return chats[chat.id].map { Self.bare(chat, $0) } ?? chat
        }
        save()
        return out
    }

    /// Nothing in its row is the server's to word: not its last message, unless that is one of the server's own
    /// records (the line of a sealed one is `overlaySealedRows`' to say), nor my draft in it, nor what is pinned. Nor is
    /// it the server's to say who it is with: what is written there would be sealed for whomever it named.
    private static func bare(_ listed: Conversation, _ known: RememberedChat) -> Conversation {
        var chat = listed
        chat.e2ee_since = known.since
        chat.e2ee_at = known.at
        chat.generations = known.generations
        if let peer = known.peer { chat.mobile_account_id = peer; chat.is_saved = false } else if known.saved == true { chat.is_saved = true }
        let after = { (id: String) in ChatIDs.before(known.since, id) }
        if chat.last_sealed != nil {
            chat.last_service = nil
        } else if chat.last_id.map(after) == true {
            let words = !chat.last_text.isEmpty || chat.last_service != nil
            chat.last_service = chat.last_service.flatMap(record)
            chat.last_text = chat.last_service == nil && words ? Strings.Push.newMessage : ""
        }
        if chat.draft?.isEmpty == false { chat.draft = nil; if chat.draft_sealed == nil { chat.draft_at = nil } }
        if let pinned = chat.pinned, after(pinned.id) { chat.pinned = PinnedMessage(id: pinned.id, text: "") }
        return chat
    }

    /// A record the server makes in a personal chat, with what this app words it from and no words of the server's.
    private static func record(_ service: ServiceAction) -> ServiceAction? {
        switch service.type {
        case "call": ServiceAction(type: service.type, call: service.call)
        case "auto_delete": ServiceAction(type: service.type, seconds: service.seconds)
        case "pin": ServiceAction(type: service.type, message_id: service.message_id)
        default: nil
        }
    }

    /// Whether `taken` gives the message back as it is: asked of a whole history before it is copied to be compared.
    public func leaves(_ message: Message) -> Bool {
        message.sealedState == .opened || (message.sealed == nil && !covers(message.conversation_id, message.id))
    }

    /// A message as it may be shown. In a protected chat an open row is never the other person's: only the server's own
    /// records are shown, worded by this app. And to a message that is sealed the server adds nothing: what it says is
    /// what its author sealed.
    public func taken(_ message: Message) -> Message {
        // One this device has opened, and what it kept of it, has nothing of the server's any more.
        guard message.sealedState != .opened else { return message }
        let late = covers(message.conversation_id, message.id)
        guard late || message.sealed != nil else { return message }
        var out = Message(id: message.id, conversation_id: message.conversation_id, sender_id: message.sender_id, text: "", created_at: message.created_at,
                          client_message_id: message.client_message_id, edited_at: message.edited_at, sender_name: message.sender_name)
        out.sender_account_id = message.sender_account_id
        out.expires_at = message.expires_at
        out.listened = message.listened
        out.sealed_reactions = message.sealed_reactions
        // Before protection began, reactions were open; after it they are counted from what each person sealed.
        if !late { out.reactions = message.reactions }
        guard message.sealed == nil else {
            out.sealed = message.sealed
            out.sealedState = message.sealedState
            return out
        }
        out.service = message.service.flatMap(Self.record)
        out.relic = message.relic
        guard out.service == nil, out.relic == nil else { return out }
        // A line of the server's it is not its to word (a group's members): not shown at all.
        if message.service != nil { out.sealedState = .hidden; return out }
        // To a build without protected chats the server gives a sealed message as this mark: the app's own «Обновите
        // приложение», with nothing of what came beside it.
        if message.unsupported?.kind == "sealed" { out.unsupported = message.unsupported } else { out.sealedState = .unverified }
        return out
    }
}
