import Foundation

/// The newest messages of a community's channel, or of a thread over it. Neither is a row of the list, so they are kept apart.
public struct ChannelHistory: Codable, Equatable, Sendable {
    /// As `ReadingMarks.scope` names it.
    public var scope: String
    public var space: String
    public var rows: [Message]
    public init(scope: String, space: String, rows: [Message]) { self.scope = scope; self.space = space; self.rows = rows }
    var conversation: String { String(scope.prefix(while: { $0 != "/" })) }
}

public struct HistorySnapshot: Codable, Equatable, Sendable {
    public var version: Int
    public var account: String
    public var selfID: String
    public var conversations: [Conversation]
    public var histories: [String: [Message]]
    /// Unsent text of the composer per conversation: a draft outlives the app being closed.
    public var drafts: [String: String]?
    /// The communities of the chat list as last listed: at launch they show with the chats at once instead of sliding in when
    /// the server's list comes. Nil in a cache from before, or before the first list.
    public var spaces: [SpaceSummary]? = nil
    /// Chats whose draft the server does not have as it is here, and when each draft last changed there (ChatStore+Drafts.swift):
    /// without them the first list after a launch would put the server's older draft over what was written offline.
    public var draftsDirty: [String]? = nil
    public var draftsAt: [String: Double]? = nil
    /// The chat folders as last listed: their tabs show with the chats at launch. Nil in a cache from before.
    public var folders: [ChatFolder]? = nil
    /// Channels and threads, the one last on screen first. Nil in a cache from before.
    public var channels: [ChannelHistory]? = nil
    /// The communities of the channels whose drafts are among `drafts`: they are no rows of the list. Nil in a cache from before.
    public var draftSpaces: [String: String]? = nil
    enum CodingKeys: String, CodingKey { case version, account, selfID = "self", conversations, histories, drafts, spaces, draftsDirty, draftsAt, folders, channels, draftSpaces }
    public static func empty(_ account: String) -> HistorySnapshot { HistorySnapshot(version: 1, account: account, selfID: "", conversations: [], histories: [:]) }
}

public protocol HistoryStorage: AnyObject {
    func read(key: String) throws -> String?
    func write(key: String, value: String) throws
    func remove(key: String) throws
}

/// Read from the main thread while a queued write goes on in the background, hence the lock.
public final class MemoryHistoryStorage: HistoryStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [String: String] = [:]
    public var rows: [String: String] {
        get { lock.withLock { kept } }
        set { lock.withLock { kept = newValue } }
    }
    public init() {}
    public func read(key: String) throws -> String? { lock.withLock { kept[key] } }
    public func write(key: String, value: String) throws { lock.withLock { kept[key] = value } }
    public func remove(key: String) throws { lock.withLock { kept[key] = nil } }
}

/// One JSON file per account under a directory the caller picks (Application Support), written atomically.
public final class FileHistoryStorage: HistoryStorage {
    public let directory: URL
    public init(directory: URL) { self.directory = directory }
    private func file(_ key: String) -> URL { directory.appendingPathComponent(key + ".json") }
    public func read(key: String) throws -> String? {
        let url = file(key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        // Damaged bytes are read as they are, for the reader to find so: an error means that the file cannot be read now.
        return String(decoding: try Data(contentsOf: url), as: UTF8.self)
    }
    public func write(key: String, value: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = file(key)
        try Data(value.utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var copy = url; try? copy.setResourceValues(values)
    }
    public func remove(key: String) throws {
        let url = file(key)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}

/// Whether anything may still be written for an account in one storage: signing out closes it, waiting for a write going on,
/// and what was still queued or comes later writes nothing. Each run of the account opens a gate of its own.
final class HistoryGate: @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var open: [String: [Weak]] = [:]
    private struct Weak { weak var gate: HistoryGate? }

    private let writing = NSLock()
    private var closed = false

    static func make(_ key: String) -> HistoryGate {
        let gate = HistoryGate()
        lock.withLock { open[key] = (open[key] ?? []).filter { $0.gate != nil } + [Weak(gate: gate)] }
        return gate
    }
    static func close(_ key: String) {
        let gates = lock.withLock { open.removeValue(forKey: key) ?? [] }
        for item in gates { if let gate = item.gate { gate.writing.withLock { gate.closed = true } } }
    }
    func write(_ work: () -> Void) { writing.withLock { if !closed { work() } } }
}

/// A disposable read cache so the list and the open conversation appear before the socket connects.
/// Never an authority for permissions or delivery.
@MainActor public final class HistoryCache {
    nonisolated public static let maxChars = 750_000
    nonisolated public static let maxConversations = 100
    nonisolated public static let maxMessages = 80
    /// Of a chat with many unread messages this run keeps so many, to open at the first of them (ChatStore+Ahead.swift);
    /// the file still keeps `maxMessages`, the newest.
    public static let maxKept = 300
    /// Channels and threads kept, and of each as many messages as its first page brings: the page then takes none from the screen.
    nonisolated public static let maxChannels = 30, maxChannelMessages = 50
    /// Their part of a file that does not hold everything.
    nonisolated static let maxChannelChars = 150_000
    nonisolated public static func key(_ account: String) -> String { JSEncoding.encodeURIComponent(account) }

    private let account: String
    private let storage: HistoryStorage
    private let storageKey: String
    private let gate: HistoryGate
    private var snapshot: HistorySnapshot
    /// The conversation last on screen: storage trimming keeps it longest.
    private var open: String?
    private var pending: Task<Void, Never>?
    /// A write is queued and has not read the snapshot yet: later saves ride on it.
    private var queued = false
    /// How long a write waits for further changes (nanoseconds): typing or a burst of events writes the file once.
    public var writeDelay: UInt64 = 300_000_000 { didSet { communities.writeDelay = min(writeDelay, communities.writeDelay) } }
    private static var writers: [String: Task<Void, Never>] = [:]
    /// Where the reader left each chat scrolled up (ReadingMarks), in the same storage.
    public private(set) lazy var marks = ReadingMarks(account: account, storage: storage, gate: gate)
    /// Which chats are opened more often, for the smart reserve, in the same storage.
    private(set) lazy var habits = ChatHabits(account: account, storage: storage, gate: gate)
    /// The communities last read in full, in the same storage.
    private(set) lazy var communities = KeptSpaces(account: account, storage: storage, gate: gate)
    /// Reactions, edits and deletions the server has not answered yet (ActionWishes.swift), in the same storage.
    private(set) lazy var wishes = ActionWishFile(account: account, storage: storage, gate: gate)

    public init(account: String, storage: HistoryStorage) {
        self.account = account; self.storage = storage
        storageKey = Self.key(account)
        gate = HistoryGate.make(storageKey)
        snapshot = .empty(account)
    }

    /// The file is read and decoded off the main thread: on a large account that holds the first screen for long.
    public func load() async -> HistorySnapshot {
        await Self.writers[storageKey]?.value
        let storage = UncheckedStorage(storage), key = storageKey, account = account
        let read = await Task.detached(priority: .userInitiated) { Self.read(storage.value, key: key, account: account) }.value
        // Saved while the file was being read: what is in memory is newer.
        if let read, snapshot == .empty(account) { snapshot = read }
        return snapshot
    }

    nonisolated private static func read(_ storage: HistoryStorage, key: String, account: String) -> HistorySnapshot? {
        guard let raw = try? storage.read(key: key), !raw.isEmpty, raw.utf16.count <= maxChars else { return nil }
        guard let data = try? JSONDecoder().decode(HistorySnapshot.self, from: Data(raw.utf8)), data.version == 1, data.account == account else { return nil }
        var histories: [String: [Message]] = [:]
        let conversations = Array(data.conversations.prefix(maxConversations))
        for c in conversations {
            if let rows = data.histories[c.id], rows.allSatisfy({ $0.conversation_id == c.id }) { histories[c.id] = Array(rows.suffix(maxMessages)) }
        }
        let channels = data.channels?.prefix(maxChannels).filter { kept in kept.rows.allSatisfy { $0.conversation_id == kept.conversation } }
        // Signed out and back in: only the drafts are left, for chats not listed yet (LocalData.signOut).
        let drafts = data.selfID.isEmpty ? data.drafts : Self.drafts(data.drafts ?? [:], in: conversations, channels: data.draftSpaces ?? [:])
        return HistorySnapshot(version: 1, account: account, selfID: data.selfID, conversations: conversations, histories: histories,
                               drafts: drafts, spaces: data.spaces, draftsDirty: data.draftsDirty, draftsAt: data.draftsAt, folders: data.folders,
                               channels: channels, draftSpaces: data.draftSpaces)
    }

    public func messages(_ id: String) -> [Message] { snapshot.histories[id] ?? [] }
    /// Drafts of the listed conversations and of my communities' channels with something written in them.
    nonisolated private static func drafts(_ drafts: [String: String], in conversations: [Conversation], channels: [String: String]) -> [String: String]? {
        let listed = Set(conversations.map(\.id))
        let kept = drafts.filter { (listed.contains($0.key) || channels[$0.key] != nil) && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.value.utf16.count <= 4096 }
        return kept.isEmpty ? nil : kept
    }
    public var conversations: [Conversation] { snapshot.conversations }
    public var selfID: String { snapshot.selfID }

    /// Updates the in-memory snapshot and queues a write; later writes replace earlier ones in order. The store saves
    /// with every change, so nothing is written when nothing changed, and the encoding and the file happen off the main
    /// thread, once per burst of changes.
    /// `spaces` or `folders` nil: not listed yet this run, the cached list stays.
    public func save(self selfID: String, conversations: [Conversation], open: String? = nil, messages: [Message]? = nil, drafts: [String: String] = [:],
                     spaces: [SpaceSummary]? = nil, folders: [ChatFolder]? = nil, draftsDirty: Set<String> = [], draftsAt: [String: Double] = [:],
                     draftSpaces: [String: String] = [:]) {
        guard !selfID.isEmpty else { return }
        var histories: [String: [Message]] = [:]
        let kept = Array(conversations.prefix(Self.maxConversations))
        for c in kept {
            if c.id == open, let messages {
                histories[c.id] = Array(messages.filter { $0.conversation_id == c.id }.suffix(Self.maxMessages))
            } else if let rows = snapshot.histories[c.id] {
                // Kept as it is: `load` and this function put it there already bounded and of this chat only, and the
                // same array compares with the snapshot's at once.
                histories[c.id] = rows
            }
        }
        let known = (spaces ?? snapshot.spaces).map { Set($0.map(\.id)) }
        let channels = draftSpaces.filter { known?.contains($0.value) ?? true }
        let drafts = Self.drafts(drafts, in: kept, channels: channels)
        let places = channels.filter { drafts?[$0.key] != nil }
        let next = HistorySnapshot(version: 1, account: account, selfID: selfID, conversations: kept, histories: histories, drafts: drafts,
                                   spaces: spaces ?? snapshot.spaces, draftsDirty: draftsDirty.isEmpty ? nil : draftsDirty.sorted(),
                                   draftsAt: draftsAt.isEmpty ? nil : draftsAt, folders: folders ?? snapshot.folders,
                                   channels: snapshot.channels, draftSpaces: places.isEmpty ? nil : places)
        if let open { self.open = open }
        guard next != snapshot else { return }
        snapshot = next
        queueWrite()
    }

    /// The history of a listed chat that is not open, put in place of what is kept: no hole in it, oldest first.
    func put(_ id: String, _ rows: [Message]) {
        guard !snapshot.selfID.isEmpty, snapshot.conversations.contains(where: { $0.id == id }) else { return }
        let rows = Array(rows.filter { $0.conversation_id == id }.suffix(Self.maxKept))
        guard rows != snapshot.histories[id] else { return }
        snapshot.histories[id] = rows
        queueWrite()
    }

    // MARK: Channels and threads

    func channel(_ scope: String) -> [Message] { snapshot.channels?.first { $0.scope == scope }?.rows ?? [] }
    /// The newest messages of the channel or thread on screen: no hole in them, oldest first.
    func keepChannel(_ scope: String, space: String, _ rows: [Message]) {
        let next = ChannelHistory(scope: scope, space: space, rows: Array(rows.suffix(Self.maxChannelMessages)))
        guard snapshot.channels?.first != next else { return }
        let others = (snapshot.channels ?? []).filter { $0.scope != scope }
        setChannels(next.rows.isEmpty ? others : Array(([next] + others).prefix(Self.maxChannels)))
    }
    func forgetChannels(where gone: (ChannelHistory) -> Bool) { setChannels((snapshot.channels ?? []).filter { !gone($0) }) }
    /// Changes what is kept of a channel and its threads.
    func amendChannel(_ conversation: String, _ change: ([Message]) -> [Message]) {
        setChannels((snapshot.channels ?? []).map { kept in
            guard kept.conversation == conversation else { return kept }
            var kept = kept; kept.rows = change(kept.rows); return kept
        })
    }
    private func setChannels(_ channels: [ChannelHistory]) {
        guard channels != snapshot.channels ?? [] else { return }
        snapshot.channels = channels.isEmpty ? nil : channels
        queueWrite()
    }

    private func queueWrite() {
        guard !queued else { return }
        queued = true
        let storage = UncheckedStorage(storage), key = storageKey, previous = Self.writers[key], delay = writeDelay, gate = gate
        let task = Task { @MainActor in
            await previous?.value
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            self.queued = false
            let snapshot = self.snapshot, open = self.open
            await Task.detached(priority: .utility) {
                guard let raw = Self.payload(snapshot, open: open) else { return }
                gate.write { try? storage.value.write(key: key, value: raw) }
            }.value
        }
        Self.writers[key] = task
        pending = task
    }

    /// Waits for the queued write (tests and teardown).
    public func flush() async { await pending?.value; await communities.flush() }

    /// What goes to disk: the snapshot, without the histories that do not fit: the chat last on screen is kept longest, then
    /// a part for channels and threads, then the other chats as the list has them. Each history is measured once: writing the
    /// whole out again for every one left out cost seconds of work a minute once many chats had been opened.
    nonisolated static func payload(_ given: HistorySnapshot, open: String?) -> String? {
        var snapshot = given
        for (id, rows) in given.histories where rows.count > maxMessages { snapshot.histories[id] = Array(rows.suffix(maxMessages)) }
        if let raw = encode(snapshot), raw.utf16.count <= maxChars { return raw }
        var next = snapshot
        next.histories = [:]; next.channels = nil
        guard let bare = encode(next) else { return nil }
        var room = maxChars - bare.utf16.count
        guard room >= 0 else { return nil }
        func put(_ id: String) {
            guard next.histories[id] == nil, let rows = snapshot.histories[id], let data = try? JSONEncoder().encode(rows) else { return }
            // With its key, quotes, colon and comma.
            let size = String(decoding: data, as: UTF8.self).utf16.count + id.utf16.count + 4
            guard size <= room else { return }
            next.histories[id] = rows; room -= size
        }
        if let open { put(open) }
        // The key of the list, its brackets and comma.
        var part = min(room, maxChannelChars) - 14, channels: [ChannelHistory] = []
        for kept in snapshot.channels ?? [] {
            guard let data = try? JSONEncoder().encode(kept) else { continue }
            let size = String(decoding: data, as: UTF8.self).utf16.count + 1
            guard size <= part else { continue }
            channels.append(kept); part -= size; room -= size
        }
        if !channels.isEmpty { next.channels = channels; room -= 14 }
        for conversation in snapshot.conversations { put(conversation.id) }
        guard let raw = encode(next), raw.utf16.count <= maxChars else { return bare }
        return raw
    }

    nonisolated static func encode(_ snapshot: HistorySnapshot) -> String? {
        guard let data = try? JSONEncoder().encode(snapshot) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Writes of the history are serialized per account (`HistoryCache.writers`), but the other files of the same storage are
/// read meanwhile on the main thread: a storage must bear use from several threads.
private struct UncheckedStorage: @unchecked Sendable {
    let value: HistoryStorage
    init(_ value: HistoryStorage) { self.value = value }
}
