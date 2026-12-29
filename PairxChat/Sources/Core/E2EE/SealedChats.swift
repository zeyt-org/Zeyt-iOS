import Foundation
import ZeytCrypto

/// What the engine asks of the chat connection: the MLS delivery operations and
/// `e2ee_start`. The real one is the chat client; the tests' is a server in memory.
public protocol SealedLink: Sendable {
    /// `create` and `commit` change the group on the server, and it answers the same request again as it did the first
    /// time. They and `put(ring:)` throw `SealedFailure.stale`, `.staleRing`, `.copiesMissing` or `.refused` only when
    /// the server said so and stored nothing; any other error leaves open whether it took the request.
    /// `replaces`: the account's own group the new one takes the place of, for its keys did not all come back here.
    func create(group: Data, purpose: String, groupInfo: Data, ring: Data, copies: [KeyCopyValue], replaces: Data?) async throws
    /// The commit's number in the group's log.
    func commit(group: Data, commit: Data, groupInfo: Data, welcome: Data?, ring: Data?, copies: [KeyCopyValue]) async throws -> UInt64
    func log(group: Data, after: UInt64) async throws -> SealedLog
    /// What is new in all of these groups, where the server has `mls_sync`; `SealedNews.later`: ask about them again.
    func sync(_ places: [SealedGroupPlace]) async throws -> SealedNews
    func welcomes() async throws -> [SealedWelcome]
    func taken(welcomes: [String]) async throws
    func groupInfo(group: Data) async throws -> Data
    func ring(group: Data, epoch: UInt64) async throws -> Data?
    func put(ring: Data, group: Data, epoch: UInt64) async throws
    func ownGroup() async throws -> Data?
    func start(conversation: String, group: Data) async throws -> (group: Data, started: Bool)
    // The copies of content keys, where the server has `mls_copies`.
    func put(address: Data) async throws
    /// Every address each of these accounts (at most 100) has had; libzeyt takes the one whose key the group's roster
    /// pins.
    func addresses(of accounts: [String]) async throws -> [String: [Data]]
    /// Keeps copies of versions the groups already have. Returns the groups whose copies are kept; the rest of them
    /// the server refused.
    func put(copies: [SealedGroupCopies]) async throws -> Set<Data>
    /// The copies sealed to this account, after the copy `after` (its id; "0" from the first).
    func copies(group: Data, after: String) async throws -> SealedCopies
    // Replacing the account key (SealedKeyArchive.swift), where the server has `key_replace`.
    /// The account's groups after the group `after`, in the order of their ids, and whether there are more.
    func groups(after: Data?) async throws -> (groups: [SealedOwnedGroup], more: Bool)
    /// What became of these requests (at most 100) of an earlier device of the account, in their order.
    func outcomes(device: Data, of requests: [SealedUnanswered]) async throws -> [SealedAnswer]
    /// Parts of records sealed to `key`. Returns how much of each part's record the server has now: all of it, once it
    /// is kept; nothing, if it is to be sent from the beginning.
    func put(records: [KeyRecordPart], for key: Data) async throws -> [Int]
    /// All that the account's devices have put for `key`, from this place on.
    func records(for key: Data, from place: KeyArchivePage.Place) async throws -> KeyArchivePage
    // Group chats; a link of a server without them keeps the defaults below.
    func groupInfoAndTree(group: Data) async throws -> (info: Data, tree: Data?)
    func start(conversation: String, group: Data, profile: (block: Data, entry: Data)?) async throws -> (group: Data, started: Bool)
    func send(group: Data, message: Data) async throws -> UInt64
    // A server put back from a copy (SealedRestore.swift), where it has `mls_return`; the defaults know of none.
    /// The changes of a group the server forgot, in their order, and this device's own group info and ring after them.
    /// `SealedFailure.refused`: they are not taken, now or later.
    func giveBack(group: Data, entries: [Data], groupInfo: Data, ring: Data) async throws
    /// `e2ee_start` of a personal chat's next generation in place of `replaces`, whose changes the server forgot.
    func start(conversation: String, group: Data, replaces: Data?) async throws -> (group: Data, started: Bool)
}

/// The defaults of what group chats add to the link: a server without group chats
/// refuses them.
public extension SealedLink {
    /// The group info and, for a group chat, the ratchet tree the server hands apart from it.
    func groupInfoAndTree(group: Data) async throws -> (info: Data, tree: Data?) { (try await groupInfo(group: group), nil) }
    /// `e2ee_start` of a group chat, with its profile sealed (record kind `profile`).
    func start(conversation: String, group: Data, profile: (block: Data, entry: Data)?) async throws -> (group: Data, started: Bool) {
        guard profile == nil else { throw SealedFailure.unavailable }
        return try await start(conversation: conversation, group: group)
    }
    /// A member's proposal (leaving a group chat: removing its own devices); its number in the log.
    func send(group: Data, message: Data) async throws -> UInt64 { throw SealedFailure.unavailable }
    func giveBack(group: Data, entries: [Data], groupInfo: Data, ring: Data) async throws { throw SealedFailure.unavailable }
    func start(conversation: String, group: Data, replaces: Data?) async throws -> (group: Data, started: Bool) {
        try await start(conversation: conversation, group: group)
    }
}

/// What the engine asks of the key directory (`accounts`): a person's account key, and key packages of devices.
public protocol SealedDirectory: Sendable {
    func accountKey(_ account: String) async throws -> (version: UInt32, key: Data)?
    /// One key package of each confirmed device of these accounts, except the device that asks, by account.
    func packages(of accounts: [String]) async throws -> [String: [Data]]
    /// The same, of the devices whose build knows protected group chats: one that does not comes in by itself once it is
    /// updated.
    func groupPackages(of accounts: [String]) async throws -> [String: [Data]]
    /// Who of these accounts cannot be brought into a protected group chat now, and why. It uses up nobody's packages.
    /// nil: the directory is of before this question.
    func notReady(_ accounts: [String]) async throws -> [String: GroupRefusal]?
}

public extension SealedDirectory {
    func groupPackages(of accounts: [String]) async throws -> [String: [Data]] { try await packages(of: accounts) }
    func notReady(_ accounts: [String]) async throws -> [String: GroupRefusal]? { nil }
}

public struct SealedLog: Sendable {
    public struct Entry: Sendable {
        public var seq: UInt64
        public var epoch: UInt64
        public var kind: String
        public var message: Data
        /// When the server took it, seconds Unix: where a group chat's change shows in its feed.
        public var at: Double?
        /// A proposal of the server's: why it removes a device — `revoked`, `account_deleted`, `chat_removed` — and whose.
        public var reason: String?
        public var account: String?
        public init(seq: UInt64, epoch: UInt64, kind: String, message: Data, at: Double? = nil, reason: String? = nil, account: String? = nil) {
            self.seq = seq; self.epoch = epoch; self.kind = kind; self.message = message; self.at = at; self.reason = reason; self.account = account
        }
    }
    public var entries: [Entry]
    public var more: Bool
    public init(entries: [Entry], more: Bool) { self.entries = entries; self.more = more }
}

/// Where this device is in a group: its place in the log and its epoch. `ring`: it lacks the ring of that epoch.
public struct SealedGroupPlace: Sendable, Equatable {
    public var group: Data
    public var after: UInt64
    public var epoch: UInt64
    public var ring: Bool
    public init(group: Data, after: UInt64, epoch: UInt64, ring: Bool) { self.group = group; self.after = after; self.epoch = epoch; self.ring = ring }
}

public struct SealedNews: Sendable {
    /// An entry of a group's log; a commit comes with the ring kept for the epoch it leads to, if there is one.
    public struct Entry: Sendable {
        public var entry: SealedLog.Entry
        public var ring: Data?
        public init(entry: SealedLog.Entry, ring: Data?) { self.entry = entry; self.ring = ring }
    }
    public struct Group: Sendable {
        /// Those after the place asked about that its epoch has not left behind, up to the number `seq` of the log.
        public var entries: [Entry]
        public var seq: UInt64
        /// The ring of the epoch asked about was looked for, and `ring` is what was found.
        public var ringRead: Bool
        public var ring: Data?
        public init(entries: [Entry] = [], seq: UInt64, ringRead: Bool = false, ring: Data? = nil) {
            self.entries = entries; self.seq = seq; self.ringRead = ringRead; self.ring = ring
        }
    }
    /// The groups with something new.
    public var groups: [Data: Group]
    /// Those with more than fits into one answer.
    public var later: Set<Data>
    /// Of a server put back from a copy: the groups this device is ahead of it in, and the server's epoch of each.
    public var behind: [Data: UInt64]
    public init(groups: [Data: Group], later: Set<Data>, behind: [Data: UInt64] = [:]) { self.groups = groups; self.later = later; self.behind = behind }
}

public struct SealedGroupCopies: Sendable {
    public var group: Data
    public var copies: [KeyCopyValue]
    public init(group: Data, copies: [KeyCopyValue]) { self.group = group; self.copies = copies }
}

/// How much the engine asks of the connection by itself. The gateway closes a connection that sends more than 180
/// requests a minute, whatever they are: half of them are left to what the person does.
public struct SealedPace: Sendable {
    /// With this many requests in the last minute, work nobody waits for waits.
    public var most: Int
    /// What someone waits for, but that asks again and again, leaves this much of the gateway's minute to the rest.
    static let room = 150
    /// Seconds that only go forward.
    public var now: @Sendable () -> TimeInterval
    public var pause: @Sendable () async -> Void
    public init(most: Int, now: @escaping @Sendable () -> TimeInterval, pause: @escaping @Sendable () async -> Void) { self.most = most; self.now = now; self.pause = pause }
    public static let app = SealedPace(most: 90, now: { ProcessInfo.processInfo.systemUptime }, pause: { try? await Task.sleep(nanoseconds: 500_000_000) })
    public static let unlimited = SealedPace(most: .max, now: { 0 }, pause: { await Task.yield() })
}

public struct SealedWelcome: Sendable {
    public var id: String
    public var group: Data
    public var welcome: Data
    public var ring: Data?
    /// A group chat's ratchet tree, handed apart from its welcome.
    public var tree: Data?
    public init(id: String, group: Data, welcome: Data, ring: Data?, tree: Data? = nil) {
        self.id = id; self.group = group; self.welcome = welcome; self.ring = ring; self.tree = tree
    }
}

/// A page of the copies sealed to this account, and the number the server gives for the group's last key version.
public struct SealedCopies: Sendable {
    public var copies: [Data]
    /// Where the next page begins; nil after the last one.
    public var next: String?
    public var newest: UInt32
    public init(copies: [Data], next: String?, newest: UInt32) { self.copies = copies; self.next = next; self.newest = newest }
}

public enum SealedFailure: Error, Equatable {
    /// Another commit came first: the device takes it and tries again.
    case stale
    /// The change's keys do not follow the group's last ones: the device reads the log and the ring and tries again.
    case staleRing
    /// Someone in the group has an address and no copy in the request: the device reads the addresses again.
    case copiesMissing
    /// The server refused the request, and said so.
    case refused(String)
    /// The group's log goes on where this device cannot follow. It stays where it was and skips nothing.
    case cannotFollow
    /// The other person has no account key yet: the chat stays open.
    case noKey
    /// The person's account key is not the one this device saw before: nothing is sent or
    /// trusted until the person here says so (`SealedChats.accept`).
    case keyChanged(account: String, key: Data)
    /// The group is of the key the person had before this device knew them, and none of this account's devices vouches for
    /// its keys (SealedEarlier.swift): nothing the person here could do would open it on this device.
    case earlierKey
    /// The group is of this account's own earlier key, and its history did not come with the new one: only the other
    /// person can let the new key in («Поделиться историей»), and into «Заметки» nobody.
    case ownEarlierKey
    /// The group is not this chat's: other people in its roster, or another purpose.
    case notThisChat
    /// The record is of an earlier generation of the chat, or signed by a key its author no longer had, and comes
    /// after that ended.
    case ended
    /// The group is not on this device and cannot be joined now.
    case unavailable
    /// The archive, as it was read back, does not have all that was put there: nothing that counts on it goes on.
    case notKept
    /// A group chat's record sealed with a ring version older than any this device holds: written before this account
    /// joined, as a scheduled message is (point 7).
    case beforeJoin
}

/// Where the server says a record is. A group seals its chat only until the next generation begins, and what is
/// signed with a key its author has replaced is older than that.
public struct SealedPlace: Sendable {
    public struct Generation: Sendable, Equatable {
        public var group: Data
        /// The group seals the messages after this one.
        public var from: Int64
        public init(group: Data, from: Int64) { self.group = group; self.from = from }
    }
    /// The number of the message, or of the one a reaction is on; nil for what has none.
    public var message: Int64?
    /// The record is the message as it was sent, not an edit of it: its number is of its group's own time.
    public var sent: Bool
    /// The chat's generations, oldest first, as the server lists them.
    public var generations: [Generation]
    public init(message: Int64?, sent: Bool = false, generations: [Generation]) { self.message = message; self.sent = sent; self.generations = generations }
    /// A draft, or a message that waits for its time: no chat holds it yet.
    public static let none = SealedPlace(message: nil, generations: [])
}

/// What the engine keeps between launches besides libzeyt's own database: how far each group's log was read, and the
/// account key first seen for each person (trust on first use).
public struct SealedChatsState: Codable, Equatable, Sendable {
    public var cursors: [String: UInt64] = [:]
    public var pins: [String: Data] = [:]
    /// The keys a person had before, which this device took a newer one after: what they signed then is still theirs.
    public var past: [String: [Data]]?
    /// When this device took each person's newer key (seconds Unix): the chat says so at that place.
    public var changes: [String: [Double]]?
    /// When this device took a newer key in place of each earlier one (seconds Unix, the server's time if that is
    /// later): by account and key. What is signed with it later is not the person's.
    public var retired: [String: [String: Double]]?
    /// The last message each earlier generation's group may have sealed. It only ever moves back: whatever the server
    /// lists later, the group stays closed.
    public var closed: [String: Int64]?
    /// When this device last saw each group's keys refreshed (seconds Unix), or first wrote into it.
    public var refreshed: [String: Double]?
    /// Up to which version of each group's keys this device has put copies on the server, by the account they are
    /// sealed to and its key. Forgetting it only has the device put them again.
    public var copied: [String: [String: UInt32]]?
    /// The epoch of each group whose ring the server was asked for, and answered.
    public var ringed: [String: UInt64]?
    /// The last record of the account's archive this device has taken (SealedPast.swift).
    public var archived: Int64?
    /// People the chat goes on with under a new key nobody compared, though they were verified before («Продолжить без
    /// сверки»): until the code is compared, «Файлы» seal nothing new for them (SealedChats+Files.swift).
    public var unchecked: Set<String>?
    /// When this device got the account's key of now, if the account had another before (seconds Unix, the server's
    /// time if that is later): what an earlier one signed later is not this account's.
    public var keySince: Double?
    /// Every chat of the account's earlier key was gone through: those that could go on, do.
    public var moved: Bool?
    /// What the commits of each group chat changed in its people, by group (base64), oldest first: the chat's service
    /// lines, worded by the app. The newest few hundred of each.
    public var groupLines: [String: [GroupLine]]?
    public init() {}

    /// What this device knows of people, whatever device of the account it becomes: their keys, and where the earlier
    /// generations of their chats ended. Without it the server could name any key for them anew.
    var trust: SealedChatsState {
        var trust = SealedChatsState()
        trust.pins = pins; trust.past = past; trust.changes = changes; trust.retired = retired; trust.closed = closed
        trust.unchecked = unchecked
        return trust
    }
}

/// One commit of a group chat as its service line: who made it (as MLS checked them), who came in, who left — taken out by
/// the server for being removed or deleted, or of their own — and whose role became what (`owner`, `admin`, `member`).
public struct GroupLine: Codable, Equatable, Sendable {
    /// When, seconds Unix: the server's time of the commit, or this device's for its own.
    public var at: Double
    public var author: String?
    public var joined: [String]
    public var left: [String]
    public var removed: [String]
    public var deleted: [String]
    public var roles: [String: String]
    /// Who began to take the group over from an owner without devices, and who was to when that was called off.
    public var successor: String?
    public var successionOff: String?
    public init(at: Double, author: String?, joined: [String] = [], left: [String] = [], removed: [String] = [], deleted: [String] = [], roles: [String: String] = [:]) {
        self.at = at; self.author = author; self.joined = joined; self.left = left; self.removed = removed; self.deleted = deleted; self.roles = roles
    }
}

public protocol SealedChatsStorage: Sendable {
    func load() -> SealedChatsState
    func save(_ state: SealedChatsState)
}

/// The engine's state in a file beside the device's database: how far each group's log was read and the account keys
/// first seen. Nothing in it is secret — public keys and numbers; what it guards against is forgetting them.
public final class FileSealedChatsStorage: SealedChatsStorage, @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    public init(url: URL) { self.url = url }
    public func load() -> SealedChatsState {
        lock.withLock { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SealedChatsState.self, from: $0) } ?? SealedChatsState() }
    }
    public func save(_ state: SealedChatsState) {
        lock.withLock { if let data = try? JSONEncoder().encode(state) { try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) } }
    }
}

public final class MemorySealedChatsStorage: SealedChatsStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var state = SealedChatsState()
    public init() {}
    public func load() -> SealedChatsState { lock.withLock { state } }
    public func save(_ state: SealedChatsState) { lock.withLock { self.state = state } }
}

/// The groups of protected chats on this device: joining them, keeping up with their logs and
/// rings, turning a chat protected, and sealing and opening its records. All the cryptography is libzeyt's; this only
/// moves its bytes between the device's database and the server, in the order the protocol asks.
public actor SealedChats {
    public struct Me: Sendable {
        public var account: String
        public var key: Data
        public var version: UInt32
        public init(account: String, key: Data, version: UInt32) { self.account = account; self.key = key; self.version = version }
    }

    let device: MlsDevice
    let me: Me
    /// Opens the copies of keys sealed to this account, and makes its address; nil: this device keeps none.
    let account: AccountKey?
    /// The connection now (`use`): the engine outlives the chat store it works for. Every request takes `link` once.
    let connection: Connection
    var link: SealedLink { connection.ask() }
    let directory: SealedDirectory
    let storage: SealedChatsStorage
    /// The latest entries of the groups' logs, for a server that has forgotten them; nil: this device keeps none.
    let changes: SealedChanges?
    /// Where the notification extension reads the notice keys (SealedNotices.swift); nil where there is none.
    let notices: SealedNoticeStore?
    var noticed: [Data: SealedNoticeGroup?] = [:]
    var state: SealedChatsState
    var groups: [Data: MlsGroup] = [:]
    let random: @Sendable (Int) -> Data
    private let clock: @Sendable () -> Date
    private var refreshing: Set<Data> = []
    let pace: SealedPace
    /// Work nobody waits for goes on now.
    private var quiet = false
    /// Counts the connections: what went on for the one before ends.
    var pass = 0
    /// How many times each group has caught up.
    var followed: [Data: Int] = [:]
    /// The server keeps copies of keys, and so does this device.
    var keeps = false
    /// Since the connection opened: whether this account's address is there, and whose copies were looked into.
    private var addressed = false
    private var asked: Set<String> = []
    /// Groups whose state from an earlier build was looked at.
    private var checked: Set<Data> = []
    /// What the account's copies gave the groups this device came into without their keys.
    var found: [Data: RestoredValue] = [:]
    /// Groups of the account's earlier keys (SealedPast.swift): those read in this run, and the ids of all this device
    /// keeps, once they were looked up.
    var pasts: [Data: MlsPastGroup] = [:]
    var pastIDs: Set<Data>?
    /// The versions of each group's keys another device of this account vouches for, of the ring `ring` and as the
    /// copies were in the connection `pass` (SealedEarlier.swift).
    var vouched: [Data: (pass: Int, ring: UInt32, versions: Set<UInt32>)] = [:]
    /// Groups this device cannot be in, and why, since the connection opened: of an earlier key, as a rule.
    var foreign: [Data: GroupError] = [:]
    /// New own groups on their way to the server, with the one each takes the place of.
    private var replacing: [Data: Data] = [:]
    /// Personal chats whose group refuses this device while the server holds on to it, with the person's key then: no
    /// other is made until the connection opens anew, for each takes key packages of both people.
    private var held: [String: (group: Data, key: Data)] = [:]
    /// The server has the archive (`key_replace`); since the connection opened, this device has read what is new there.
    var archives = false
    var archiveRead = false
    /// The account key is being replaced: until it is known how that ended, this device changes no group. A version
    /// made now would be in no archive.
    var still = false
    /// Addresses read for many chats at once, until one turns out to be out of date.
    var addressesRead: [String: [Data]] = [:]
    /// Groups whose changes a server put back from a copy forgot, and nobody here can give back (SealedRestore.swift),
    /// since the connection opened.
    var lost: Set<Data> = []
    /// When the server refused a change of each group though nothing came before it: it takes none for now, and nobody's device tries again and again meanwhile.
    private var paused: [Data: TimeInterval] = [:]
    private func aSecond() async { for _ in 0..<2 { await pace.pause() } }
    private func isPaused(_ id: Data) -> Bool { paused[id].map { pace.now() - $0 < 600 } ?? false }
    /// The group each chat went on in, by this device, since the connection opened.
    var begun: [String: Data] = [:]
    /// In a group chat: accounts the server took out (removed, or deleted), whose devices it proposed removing. The
    /// commit that takes the proposals makes them formers.
    var leaving: [Data: [String: String]] = [:]
    /// In a group chat: the accounts the change waiting for its answer brings in. The copies of its version are theirs
    /// too, and the roster as it is now does not name them yet.
    var adding: [Data: [String]] = [:]
    /// When the directory, or the chat's list of members, was last asked about whoever has no device left in a group chat
    /// (SealedGroups.swift).
    var returnAsked: [String: TimeInterval] = [:]

    /// A chat's keys are refreshed after this long of it being written into: a ring stolen once
    /// stops opening what is new.
    public static let refreshEvery: TimeInterval = 7 * 24 * 60 * 60

    /// `verified`: the keys the person here compared, by account. A mark may be here before this device has met its person:
    /// it came with the recovery code or a passkey, or the app's files are gone and the keychain is not. The key compared
    /// is then the one this device knows them by, or the first key the server names would be taken for it.
    public init(device: MlsDevice, me: Me, account: AccountKey? = nil, link: SealedLink, directory: SealedDirectory, storage: SealedChatsStorage, changes: SealedChanges? = nil, notices: SealedNoticeStore? = nil,
                verified: [String: Data] = [:],
                pace: SealedPace = .app, random: @escaping @Sendable (Int) -> Data = SealedChats.systemRandom, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.device = device; self.me = me; self.account = account; self.connection = Connection(link, pace.now); self.pace = pace; self.directory = directory; self.storage = storage; self.changes = changes; self.notices = notices
        var state = storage.load()
        let met = state.pins
        state.pins.merge(verified.filter { $0.key != me.account }) { known, _ in known }
        if state.pins != met { storage.save(state) }
        self.state = state; self.random = random; self.clock = clock
    }

    final class Connection: @unchecked Sendable {
        private let lock = NSLock()
        private let now: @Sendable () -> TimeInterval
        private var link: SealedLink
        private var looked: Set<Data> = []
        private var asked: [TimeInterval] = []
        private var all = 0
        init(_ link: SealedLink, _ now: @escaping @Sendable () -> TimeInterval) { self.link = link; self.now = now }
        func use(_ link: SealedLink) { lock.withLock { self.link = link } }
        func look(at groups: Set<Data>) { lock.withLock { looked = groups } }
        func looks(at group: Data) -> Bool { lock.withLock { looked.contains(group) } }
        func ask() -> SealedLink {
            let at = now()
            return lock.withLock { asked.append(at); all += 1; return link }
        }
        /// A request that goes in parts is that many more (`ChatSealedLink.parts`).
        func asks(more count: Int) {
            let at = now()
            lock.withLock { asked += Array(repeating: at, count: count); all += count }
        }
        /// How many there were since the engine began.
        var total: Int { lock.withLock { all } }
        /// How many requests there were in the last minute.
        func recent() -> Int {
            let since = now() - 60
            return lock.withLock { asked.removeAll { $0 <= since }; return asked.count }
        }
    }

    /// The account's chat was made anew: the engine goes on over its connection. A second engine over the same device
    /// would know nothing of this one's turns and of what it waits for.
    public nonisolated func use(_ link: SealedLink) { connection.use(link) }

    /// The groups of the chat on the screen, if there is one: what they need waits for nothing.
    public nonisolated func look(at groups: Set<Data>) { connection.look(at: groups) }

    /// Work nobody waits for: one piece at a time, and none while the connection has asked much in the last minute.
    /// Of a group on the screen, or once it is `needless`, it goes on at once. Never called from within such work.
    func quietly<T>(_ id: Data? = nil, unless needless: () -> Bool = { false }, _ work: () async throws -> T) async rethrows -> T {
        while !needless(), id.map(connection.looks) != true, !Task.isCancelled {
            if !quiet, connection.recent() < pace.most {
                quiet = true
                defer { quiet = false }
                return try await work()
            }
            await pace.pause()
        }
        return try await work()
    }

    /// Waits while the connection has asked much in the last minute. Unlike `quietly` it keeps nobody else out, so it
    /// may be used within such work.
    func paced() async {
        while connection.recent() >= pace.most, !Task.isCancelled { await pace.pause() }
    }

    /// Waits until the gateway's minute has room for `count` more requests; false: not by `deadline`.
    func room(for count: Int, until deadline: TimeInterval) async -> Bool {
        guard pace.most < .max else { return true }
        while connection.recent() > 0, connection.recent() + count > SealedPace.room {
            guard pace.now() < deadline, !Task.isCancelled else { return false }
            await pace.pause()
        }
        return true
    }

    /// A message was just written into the group: when its keys were last refreshed a week ago or more, this device
    /// refreshes them — after the message, never holding it back. Whoever writes first does it; the other one's turn
    /// starts counting when it reads that commit.
    private func refreshIfDue(_ id: Data) {
        let now = clock().timeIntervalSince1970
        guard let last = state.refreshed?[key(id)] else { noteRefreshed(id, now); return }
        guard now - last >= Self.refreshEvery, !refreshing.contains(id), !isPaused(id) else { return }
        refreshing.insert(id)
        Task {
            if (try? await self.rotate(group: id)) != nil { self.noteRefreshed(id, self.clock().timeIntervalSince1970) }
            self.refreshing.remove(id)
        }
    }

    private func noteRefreshed(_ id: Data, _ at: Double) {
        var refreshed = state.refreshed ?? [:]
        refreshed[key(id)] = at.rounded()
        state.refreshed = refreshed
        storage.save(state)
    }

    /// For tests: the refresh a written message set off has ended.
    func refreshSettled() async { while !refreshing.isEmpty { try? await Task.sleep(nanoseconds: 2_000_000) } }

    /// Leaves the notice keys of a personal chat's group for the notification extension, when they changed: only of a
    /// chat whose other person's key is the one this device pinned.
    private func publish(_ id: Data, _ group: MlsGroup) {
        guard let notices, let roster = try? group.roster(), roster.purpose == .conversation, roster.accounts.count == 2,
              let theirs = roster.accounts.first(where: { $0.accountId != me.account }), let keys = try? group.noticeKeys() else { return }
        // No key a new message may come with (the ring after a removal is not here yet), a person whose key is not the
        // pinned one, or a generation that has ended: nothing is left for the extension to open with.
        let revoked = (try? group.revokedDevices(accountId: theirs.accountId)) ?? []
        let value: SealedNoticeGroup? = keys.isEmpty || state.pins[theirs.accountId] != theirs.accountKey || state.closed?[key(id)] != nil ? nil
            : SealedNoticeGroup(author: theirs.accountId, authorKeys: [theirs.accountKey], keys: keys.map { .init(version: $0.ringVersion, key: $0.key) },
                                revoked: revoked.map { .init(deviceId: $0.deviceId, revokedAt: $0.revokedAt) })
        if let known = noticed[id], known == value { return }
        noticed[id] = .some(value)
        if let value { notices.save(group: id, value) } else { notices.remove(group: id) }
    }

    public static let systemRandom: @Sendable (Int) -> Data = { count in
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "the system's random source failed")
        return Data(bytes)
    }

    // MARK: One thing at a time

    /// The actor lets other work in at every `await`, and a group is in no state for that while its change waits for
    /// an answer. So everything that changes a group, reads its log or joins it holds the group's turn; the functions
    /// below that say so are called with it held, and take no other group's.
    private var turns: [Data: [CheckedContinuation<Void, Never>]] = [:]

    func alone<T>(_ id: Data, _ work: () async throws -> T) async rethrows -> T {
        if turns[id] == nil { turns[id] = [] } else { await withCheckedContinuation { turns[id]?.append($0) } }
        defer {
            // The turn goes straight to whoever waited first: nobody else gets in between.
            if turns[id]?.isEmpty == false { turns[id]?.removeFirst().resume() } else { turns[id] = nil }
        }
        return try await work()
    }

    /// The turn of finding or making the account's own group, whose id is not known yet, that of going through all the
    /// groups, that of reading the archive and that of moving the chats. No group's id is this short.
    private static let ownTurn = Data("own".utf8), passTurn = Data("pass".utf8)
    static let archiveTurn = Data("archive".utf8), moveTurn = Data("move".utf8)

    func here(_ id: Data) -> Bool { (try? device.groups().contains(id)) == true }

    func loaded(_ id: Data) throws -> MlsGroup {
        if let group = groups[id] { return group }
        let group = try mlsGroupLoad(device: device, groupId: id)
        groups[id] = group
        return group
    }

    func forget(_ id: Data) throws {
        let group = try loaded(id)
        groups[id] = nil
        try group.forget()
        changes?.forget(id)
    }

    /// The device holds the group, but a commit took this device out of it: what is here is only history. Only a welcome
    /// back starts the group anew, never this device by itself: a device taken out for good (a stolen one) would walk
    /// back in.
    func stale(_ id: Data) -> Bool {
        guard here(id), let group = try? loaded(id), let active = try? group.isActive() else { return false }
        return !active
    }

    /// Forgets a group this device was taken out of, so that it can come back into it.
    func dropStale(_ id: Data) { if stale(id) { try? forget(id) } }

    func key(_ id: Data) -> String { id.base64EncodedString() }

    private func moved(_ id: Data, to seq: UInt64) {
        guard seq > (state.cursors[key(id)] ?? 0) else { return }
        state.cursors[key(id)] = seq
        storage.save(state)
    }

    // MARK: Changes and their answers

    /// Sends what the group waits for an answer to (libzeyt `unsent`) — for the first time, or again after a lost
    /// answer or a restart: it is the same request, and the server answers it the same. The change ends only with an
    /// answer. Returns its number in the log once accepted; nil when it could not be as it was: the change is taken
    /// back, the group has caught up, and whoever wanted it makes it anew. Holds the group's turn.
    func deliver(_ id: Data) async throws -> UInt64? {
        for attempt in 1... {
            let group = try loaded(id)
            guard let unsent = try group.unsent() else { return nil }
            let out = unsent.outgoing
            do {
                let copies = try await madeCopies(group, unsent.kind)
                connection.asks(more: ChatSealedLink.parts(out.commit.count + out.groupInfo.count + (out.welcome?.count ?? 0) + (out.ring?.count ?? 0), copies))
                var seq: UInt64 = 0
                if unsent.kind == .create {
                    let purpose = switch try group.roster().purpose { case .own: "self"; case .group: "group"; default: "conversation" }
                    try await link.create(group: id, purpose: purpose, groupInfo: out.groupInfo, ring: out.ring ?? Data(), copies: copies, replaces: replacing[id])
                } else {
                    seq = try await link.commit(group: id, commit: out.commit, groupInfo: out.groupInfo, welcome: out.welcome, ring: out.ring, copies: copies)
                }
                // Before the group has it: a launch that ends here sends the same again, and gets the same number.
                if unsent.kind != .create {
                    changes?.keep(.init(seq: seq, epoch: try group.epoch() + (unsent.kind == .commit ? 1 : 0), commit: true, message: out.commit), of: id, at: clock())
                }
                if unsent.kind == .commit {
                    try group.confirm()
                    noteChange(id, group, at: clock().timeIntervalSince1970)
                } else { try group.sent() }
                if out.ring != nil { noteRinged(id, try group.epoch()) }
                moved(id, to: seq)
                noteCopied(id, group, copies)
                return seq
            } catch SealedFailure.copiesMissing where account != nil && attempt < 4 {
                // An address came since they were read, or this server asks for copies and has not said so yet.
                keeps = true
                addressesRead = [:]
            } catch let refusal as SealedFailure {
                if unsent.kind == .commit { try group.discard() } else { try forget(id) }
                guard refusal == .stale || refusal == .staleRing else { throw refusal }
                if unsent.kind == .commit { try await readLog(id) }
                return nil
            }
        }
        return nil
    }

    /// Ends a change that was left without an answer, if there is one: nothing else happens in the group before that.
    /// Holds the group's turn.
    func settle(_ id: Data) async throws {
        let group = try loaded(id)
        if try group.unsentKind() != nil {
            _ = try await deliver(id)
        } else if checked.insert(id).inserted {
            // Earlier builds kept no request with a change, and took the change back whenever there was no answer.
            try group.discard()
        }
    }

    /// A change of the group by this device. When another commit came first, the device reads it and makes its change
    /// again on top of it. Holds the group's turn.
    @discardableResult
    func change(_ id: Data, _ make: (MlsGroup) throws -> OutgoingValue) async throws -> UInt64 {
        var again = false
        for _ in 0..<4 {
            try await settle(id)
            guard !still else { throw SealedFailure.unavailable }
            // A new version of the keys goes on top of the last one, never in its place.
            try await takeRing(id, try loaded(id))
            let group = try loaded(id), epoch = try group.epoch(), version = try group.ringVersion()
            _ = try make(group)
            if let seq = try await deliver(id) { paused[id] = nil; return seq }
            // Refused as late, and nothing came before it. So is a change made while devices of its people are being revoked,
            // which is over in a moment: only the second time in a row the server takes none for now.
            if try loaded(id).epoch() == epoch, try loaded(id).ringVersion() == version {
                guard !again else {
                    paused[id] = pace.now()
                    throw SealedFailure.stale
                }
                again = true
                await aSecond()
            } else { again = false }
        }
        throw SealedFailure.stale
    }

    // MARK: Keeping up

    /// After the connection opens: the groups this device was added to while away, what is new in every group, and
    /// then the copies of their keys. `copies`: the server keeps them (`mls_copies`). `sync`: it tells of all the
    /// groups at once (`mls_sync`); without it each is asked about by itself.
    /// `archive`: it keeps the archive of earlier keys (`key_replace`). `seen`: the server's time of the newest message
    /// this device knows of (seconds Unix).
    public func connected(copies: Bool = false, sync: Bool = false, archive: Bool = false, seen: Double? = nil) async {
        keeps = copies && account != nil
        archives = archive && account != nil
        addressed = false; asked = []
        archiveRead = false; foreign = [:]; addressesRead = [:]; begun = [:]; held = [:]; lost = []; paused = [:]
        // Another device may have made the own group anew meanwhile.
        own = nil
        if me.version > 1, state.keySince == nil {
            state.keySince = max(clock().timeIntervalSince1970, seen ?? 0).rounded()
            storage.save(state)
        }
        changes?.trim(at: clock())
        pass += 1
        let pass = pass
        await alone(Self.passTurn) {
            guard self.pass == pass else { return }
            if keeps { try? await publishAddress() }
            try? await takeArchive()
            await takeWelcomes()
            let here = (try? device.groups()) ?? []
            let ids = here.filter(connection.looks) + here.filter { !connection.looks(at: $0) }
            var read: [Data] = []
            if sync {
                read = await syncAll(ids, pass)
            } else {
                for id in ids where self.pass == pass {
                    if await quietly(id, { await alone(id) { await follow(id, copies: false) } }) { read.append(id) }
                }
            }
            if self.pass == pass { try? await keepCopies(read, quietly: true) }
        }
    }

    /// How many groups one request asks about: it is to fit into 32 KB, as JSON too.
    static let syncedAtOnce = 150

    /// Brings every group up to now, the news of all of them asked for together. Returns those that are.
    private func syncAll(_ ids: [Data], _ pass: Int) async -> [Data] {
        var waiting = ids, read: [Data] = []
        while !waiting.isEmpty {
            var known: [Data: UInt64] = [:]
            let places: [SealedGroupPlace] = waiting.prefix(Self.syncedAtOnce).compactMap { id in
                guard let group = try? loaded(id), let epoch = try? group.epoch() else { return nil }
                known[id] = try? group.catchingUp()
                return SealedGroupPlace(group: id, after: state.cursors[key(id)] ?? 0, epoch: epoch, ring: state.ringed?[key(id)] != epoch)
            }
            waiting.removeFirst(min(waiting.count, Self.syncedAtOnce))
            guard !places.isEmpty else { continue }
            guard let news = try? await quietly(nil, { try await link.sync(places) }), self.pass == pass, !news.groups.isEmpty || !news.behind.isEmpty || news.later.isEmpty else { return read }
            for place in places where self.pass == pass {
                let id = place.group, more = news.later.contains(id)
                // The server has nothing new of it, and would refuse a change of this device that waits.
                if let epoch = news.behind[id] {
                    if await quietly(id, { await alone(id) { await giveBack(id, after: epoch) } }) { read.append(id) }
                    continue
                }
                if more, news.groups[id] == nil { waiting.append(id); continue }
                let found = News(of: news.groups[id] ?? .init(seq: place.after), epoch: place.epoch, more: more, known: known[id])
                let upToDate = await quietly(id) { await alone(id) { await follow(id, found, copies: false) } }
                // One that has not moved would be answered the same again.
                if !more { if upToDate { read.append(id) } } else if state.cursors[key(id)] ?? 0 > place.after { waiting.append(id) }
            }
        }
        return read
    }

    /// What the server told of a group: asked about in `epoch`, all that is new unless there is `more`.
    struct News {
        var of: SealedNews.Group
        var epoch: UInt64
        var more: Bool
        /// What was known when the server was asked (libzeyt `catchingUp`).
        var known: UInt64?
    }

    /// An `mls` frame: something was written to the group's log.
    public func heard(group id: Data) async {
        foreign[id] = nil
        if !here(id) { await takeWelcomes() }
        if here(id) { await catchUp(id) }
    }

    /// The server gives them a hundred at a time.
    private func takeWelcomes() async { while await takeSomeWelcomes() {} }

    /// Whether there may be more of them.
    private func takeSomeWelcomes() async -> Bool {
        guard let waiting = try? await link.welcomes(), !waiting.isEmpty else { return false }
        var taken: [String] = []
        for welcome in waiting {
            // Someone taken out and brought back gets a welcome to a group this device still holds as it was.
            dropStale(welcome.group)
            if !here(welcome.group) {
                do {
                    // A group chat's welcome comes without its tree, which the server hands apart.
                    if let tree = welcome.tree {
                        groups[welcome.group] = try mlsGroupJoinWelcomeWithTree(device: device, welcome: welcome.welcome, ring: welcome.ring, ratchetTree: tree)
                    } else {
                        groups[welcome.group] = try mlsGroupJoinWelcome(device: device, welcome: welcome.welcome, ring: welcome.ring)
                    }
                } catch GroupError.Storage {
                    // Nothing is wrong with the welcome: it waits until the database can be written.
                    continue
                } catch {
                    // One that breaks the rules leaves nothing behind (libzeyt): it is taken off all the same.
                }
            }
            taken.append(welcome.id)
        }
        guard !taken.isEmpty, (try? await link.taken(welcomes: taken)) != nil else { return false }
        return waiting.count >= 100
    }

    private func catchUp(_ id: Data) async { await alone(id) { _ = await follow(id) } }

    /// The same after a record of the group did not open — once for all that did not: whoever waited while the group
    /// caught up has no need of it again. `since`: how many times it had when the record was tried.
    private func catchUp(_ id: Data, since: Int) async {
        await quietly(id, unless: { followed[id, default: 0] != since }) {
            await alone(id) { if followed[id, default: 0] == since { _ = await follow(id) } }
        }
    }

    /// Brings the group up to now: its unanswered change, its log (from `news`, if that was read), its keys, the commit
    /// it waits for, the copies of its keys. What fails is left for the next time; whether nothing did up to its log.
    /// Holds the group's turn.
    func follow(_ id: Data, _ news: News? = nil, copies: Bool = true) async -> Bool {
        guard here(id) else { return false }
        defer { followed[id, default: 0] += 1 }
        do {
            try await settle(id)
            guard here(id) else { return false }
            if let news { try await readLog(id, news) } else { try await readLog(id) }
        } catch { return false }
        guard news?.more != true, let group = try? loaded(id) else { return false }
        if (try? group.ringVersion()) == 0 { try? await restore(id, group) }
        // Removals the server proposed, this account's revoked devices, the new version a restored ring needs: whoever
        // is here commits it (the first one wins).
        if (try? group.owesCommit()) == true, !isPaused(id), await knowsPeople(of: id) {
            // In a group chat whoever the server took out becomes a former with the same commit; libzeyt drops only
            // those whose every device leaves.
            if (try? group.roster().purpose) == .group, let gone = leaving[id], !gone.isEmpty {
                if (try? await change(id, { try $0.commitPendingDropping(gone: Array(gone.keys)) })) != nil { leaving[id] = nil }
            } else {
                _ = try? await change(id) { try $0.commitPending() }
            }
        } else if let gone = leaving[id], !gone.isEmpty, await knowsPeople(of: id) {
            // Their devices went with someone's other change, made without this: the roster still has them.
            try? await dropLeft(id, Array(gone.keys))
        }
        if copies { try? await keepCopies([id]) }
        publish(id, group)
        return true
    }

    /// The same as `readLog` with what the server told when it was asked about all the groups. The group may have gone
    /// on since. Holds the group's turn.
    private func readLog(_ id: Data, _ news: News) async throws {
        let group = try loaded(id)
        try await takeRing(id, group, news.of.ringRead && (try group.epoch()) == news.epoch ? .read(news.of.ring) : .ask)
        for item in news.of.entries where item.entry.seq > state.cursors[key(id)] ?? 0 {
            try apply(item.entry, id, group)
            try await takeRing(id, group, item.entry.kind == "commit" && (try group.epoch()) == item.entry.epoch ? .read(item.ring) : .ask)
            moved(id, to: item.entry.seq)
        }
        moved(id, to: news.of.seq)
        if !news.more { try await readToTheEnd(id, group, news.known) }
    }

    /// The group's log was read to its end, and asked for when `known` was. After a revocation of one of this account's
    /// devices libzeyt seals nothing and hands nothing on until then: a device revoked since may have come in with the
    /// part not read yet. Asks for the ring again where this device may hand it on only now, or has none: it joined by
    /// itself, and nobody had handed the keys out yet when it asked.
    private func readToTheEnd(_ id: Data, _ group: MlsGroup, _ known: UInt64?) async throws {
        let opened = try known.map { try group.caughtUp(known: $0) } ?? false
        if opened || (try? group.sealRing()) == nil { try await takeRing(id, group, .again) }
    }

    /// Reads the group's log on from where this device stopped. The place moves past an entry only when the group has
    /// it: just applied, or of an epoch it has left behind — its own commit, or what its welcome or its own way in
    /// brought it past. A commit it cannot apply stops it here, and it skips nothing. Holds the group's turn.
    func readLog(_ id: Data) async throws {
        let group = try loaded(id)
        try await takeRing(id, group)
        // Of the last page: what came before it the server gave earlier.
        var known: UInt64?
        while true {
            known = try group.catchingUp()
            let page = try await link.log(group: id, after: state.cursors[key(id)] ?? 0)
            for entry in page.entries {
                try apply(entry, id, group)
                try await takeRing(id, group)
                moved(id, to: entry.seq)
            }
            if !page.more { break }
            // There is more, and none of it came: this is not the end.
            if page.entries.isEmpty { known = nil; break }
        }
        try await readToTheEnd(id, group, known)
    }

    /// `read`: the server's answer came with something else.
    private enum RingAnswer { case ask, again, read(Data?) }

    /// A commit's `epoch` in the log is the one it leads to, a proposal's the one it is for.
    private func apply(_ entry: SealedLog.Entry, _ id: Data, _ group: MlsGroup) throws {
        let epoch = try group.epoch(), now = clock()
        // When the server took it: a device that was away for long keeps none of what is old already.
        let taken = min(now, entry.at.map { Date(timeIntervalSince1970: $0) } ?? now)
        switch entry.kind {
        case "commit":
            guard entry.epoch > epoch else { return }
            guard entry.epoch == epoch + 1 else { throw SealedFailure.cannotFollow }
            // Before the group has it: the server does not give an epoch that is behind again.
            let kept = changes?.keep(.init(seq: entry.seq, epoch: entry.epoch, commit: true, message: entry.message), of: id, at: taken) ?? false
            do {
                guard case .commit = try group.process(message: entry.message) else { throw SealedFailure.cannotFollow }
            } catch {
                if kept { changes?.drop(entry.seq, of: id) }
                throw error
            }
            noteChange(id, group, at: entry.at ?? clock().timeIntervalSince1970)
            // Another device changed the group: its keys are fresh, the week starts over.
            noteRefreshed(id, clock().timeIntervalSince1970)
        case "proposal":
            guard entry.epoch == epoch else { return }
            // Also one the group will not take: the server makes the same one again.
            changes?.keep(.init(seq: entry.seq, epoch: entry.epoch, commit: false, message: entry.message), of: id, at: taken)
            if let account = entry.account, let reason = entry.reason, ["chat_removed", "account_deleted"].contains(reason) { leaving[id, default: [:]][account] = reason }
            do { _ = try group.process(message: entry.message) } catch let error as GroupError {
                // A proposal that breaks the rules goes into no commit, and nothing is lost with it. Any other failure
                // is this device's, and it reads the proposal again.
                switch error {
                case .Refused, .Malformed, .Protocol: break
                default: throw error
                }
            }
        default: break
        }
    }

    /// The ring of the group's epoch: the one the server keeps, or — when it keeps none and this device's own is
    /// current (libzeyt `sealRing`) — its own, sealed for the epoch so that others find it. Asked for once an epoch, or
    /// `again`, and until the server answers the group neither leaves the epoch nor changes by this device: a ring
    /// opens in its own epoch only, and the next one may come without any. Holds the group's turn.
    private func takeRing(_ id: Data, _ group: MlsGroup, _ answer: RingAnswer = .ask) async throws {
        let epoch = try group.epoch()
        let kept: Data?
        switch answer {
        case .ask where state.ringed?[key(id)] == epoch, .read where state.ringed?[key(id)] == epoch: return
        case .ask, .again: kept = try await link.ring(group: id, epoch: epoch)
        case .read(let ring): kept = ring
        }
        if let sealed = kept {
            do { try group.installRing(sealed: sealed) } catch let error as GroupError {
                // One that breaks the rules is passed over; a database that cannot be written is asked again.
                if case .Storage = error { throw error }
            }
        } else if let own = try? group.sealRing() {
            do { try await link.put(ring: own, group: id, epoch: epoch) } catch is SealedFailure {}
        }
        noteRinged(id, epoch)
    }

    func noteRinged(_ id: Data, _ epoch: UInt64) {
        guard state.ringed?[key(id)] != epoch else { return }
        var ringed = state.ringed ?? [:]
        ringed[key(id)] = epoch
        state.ringed = ringed
        storage.save(state)
    }

    /// The group on this device: already here, waiting as a welcome, or joined by this device itself (a new device of
    /// an account that is in the group's roster). What is written goes after the group's
    /// unanswered change, which may have removed a device; `reading` does not wait for it.
    func joined(_ id: Data, reading: Bool = false) async throws -> MlsGroup {
        if here(id), let group = try? loaded(id), (try? group.isActive()) == true, let kind = try? group.unsentKind() as UnsentKindValue?? {
            if kind == nil || (reading && kind == .commit) { return group }
        }
        // A list of chats on a new device is many groups to come into at once, each in several requests.
        if reading { return try await quietly(id, unless: { here(id) }) { try await alone(id) { try await join(id) } } }
        return try await alone(id) { try await join(id) }
    }

    /// Holds the group's turn.
    private func join(_ id: Data) async throws -> MlsGroup {
        // Taken out of the group: only a member's welcome brings this device back, never the device by itself.
        if stale(id) {
            await takeWelcomes()
            guard here(id), !stale(id) else { throw SealedFailure.unavailable }
            return try loaded(id)
        }
        if here(id) { try await settle(id) } else { await takeWelcomes() }
        if here(id) { return try loaded(id) }
        if let why = foreign[id] { throw why }
        var last: Data?, again = false
        for _ in 0..<3 {
            let (info, tree) = try await link.groupInfoAndTree(group: id)
            // Refused as late though the group is where it was: once more a second later (as `change`), and then the server
            // lets nobody in for now.
            if info == last {
                guard !again else { break }
                again = true
                await aSecond()
            }
            last = info
            let start: GroupStart
            do {
                if let tree { start = try mlsGroupJoinExternalWithTree(device: device, groupInfo: info, ratchetTree: tree) } else {
                    start = try mlsGroupJoinExternal(device: device, groupInfo: info)
                }
            } catch let error as GroupError {
                switch error {
                case .Refused, .Mismatch: foreign[id] = error
                default: break
                }
                throw error
            }
            groups[id] = start.group
            if try await deliver(id) != nil {
                // Its keys: from a member that is there to hand them out, or from the account's copies.
                _ = await follow(id)
                return try loaded(id)
            }
        }
        throw SealedFailure.unavailable
    }

    // MARK: Copies of the keys

    private func publishAddress() async throws {
        guard let account, !addressed else { return }
        try await link.put(address: try account.copyAddress(accountId: me.account, accountKeyVersion: me.version))
        addressed = true
    }

    /// The copies that go with a request: of the version it makes, for everyone in the group who has an address. This account has one before its device makes any.
    private func madeCopies(_ group: MlsGroup, _ kind: UnsentKindValue) async throws -> [KeyCopyValue] {
        guard keeps, kind != .join else { return [] }
        // Not a refusal of the server's: a change that waits for its answer stays as it is.
        guard await knowsPeople(of: try group.groupId()) else { throw GroupError.NotNow(reason: "the person's key is not known") }
        try await publishAddress()
        // Someone who comes back with a new key is in the roster already: once is enough.
        let accounts = Array(Set(try group.roster().accounts.map(\.accountId) + (adding[try group.groupId()] ?? []))).sorted()
        let read = addressesRead
        let found = accounts.allSatisfy { read[$0] != nil } ? read : try await addresses(of: accounts)
        let addresses = accounts.flatMap { found[$0] ?? [] }
        return try group.keyCopies(addresses: addresses, after: kind == .create ? 0 : try group.ringVersion())
    }

    /// The addresses of any number of accounts; one without any is in the answer with none.
    func addresses(of accounts: [String]) async throws -> [String: [Data]] {
        var found = Dictionary(accounts.map { ($0, [Data]()) }) { $1 }
        for start in stride(from: 0, to: accounts.count, by: Self.addressesAtOnce) {
            found.merge(try await link.addresses(of: Array(accounts[start..<min(start + Self.addressesAtOnce, accounts.count)]))) { $1 }
        }
        return found
    }

    /// Whom a copy is sealed to: an account with the key the roster pins for it. Another key is another address.
    private func recipient(_ entry: RosterEntryValue) -> String { "\(entry.accountId) \(entry.accountKey.base64EncodedString())" }

    private func copied(_ id: Data, _ recipient: String) -> UInt32 { state.copied?[key(id)]?[recipient] ?? 0 }

    private func setCopied(_ id: Data, _ recipient: String, _ version: UInt32) {
        guard version > copied(id, recipient) else { return }
        var copied = state.copied ?? [:]
        copied[key(id), default: [:]][recipient] = version
        state.copied = copied
        storage.save(state)
    }

    /// What went with an accepted request does not go again — unless something before it is still missing.
    private func noteCopied(_ id: Data, _ group: MlsGroup, _ copies: [KeyCopyValue]) {
        guard let roster = try? group.roster() else { return }
        for copy in copies {
            guard let entry = roster.accounts.first(where: { $0.accountId == copy.accountId }), copied(id, recipient(entry)) + 1 == copy.ringVersion else { continue }
            setCopied(id, recipient(entry), copy.ringVersion)
        }
    }

    /// How many copies one request carries: it is to fit into 32 KB, as JSON too, and a copy
    /// on X-Wing with what goes around it is some 2.1 KB there; the server takes 12.
    static let copiesAtOnce = 12
    /// And at most this many bytes of sealed copies, so that the JSON around them stays well within the frame.
    static let copyBytesAtOnce = 20_000
    /// Whose addresses one request asks: the server answers up to 4 of each account (≈1.35 KB on X-Wing), and an answer is
    /// to stay well within what a phone takes.
    static let addressesAtOnce = 25

    /// How many of these copies, from the first, go in one request: at least one, then while their base64 fits `copyBytesAtOnce`.
    static func fitting(_ copies: [KeyCopyValue]) -> Int {
        var bytes = 0, count = 0
        for copy in copies {
            bytes += (copy.sealed.count + 2) / 3 * 4
            if count > 0, bytes > copyBytesAtOnce { break }
            count += 1
        }
        return max(count, min(1, copies.count))
    }

    /// Whose copies of the group's keys the server may lack, and after which version: this account's of every version
    /// this device has, so that one its own device vouches for is always there; another's, once, of the versions from
    /// before their address — later ones come with their commits.
    private func lacking(_ id: Data, _ group: MlsGroup) throws -> [(recipient: String, account: String, after: UInt32)] {
        let newest = try group.ringVersion()
        // Restored keys, and those of before a removal, are nobody's to vouch for yet. A version that still waits for
        // the server's answer may never be the group's, and its number another key's.
        guard newest > 0, try group.unsentKind() == nil, (try? group.sealRing()) != nil else { return [] }
        return try group.roster().accounts.compactMap { entry in
            let recipient = recipient(entry), done = copied(id, recipient)
            guard entry.accountId == me.account ? done < newest : (done == 0 && !asked.contains(key(id) + recipient)) else { return nil }
            return (recipient, entry.accountId, done)
        }
    }

    /// Puts on the server what it may lack of these groups' keys, many groups' together. The groups' turns need not be
    /// held: a version the group has stays what it is, and what no longer fits it the server refuses.
    private func keepCopies(_ ids: [Data], quietly: Bool = false) async throws {
        guard keeps else { return }
        func ask<T>(_ work: () async throws -> T) async throws -> T { quietly ? try await self.quietly(nil, work) : try await work() }
        var accounts: Set<String> = [], known: [Data] = []
        for id in ids where here(id) {
            guard let lacking = try? lacking(id, try loaded(id)), !lacking.isEmpty, await knowsPeople(of: id) else { continue }
            known.append(id)
            accounts.formUnion(lacking.map(\.account))
        }
        guard !accounts.isEmpty else { return }
        try await publishAddress()
        var addresses: [String: [Data]] = [:]
        let sorted = accounts.sorted()
        for start in stride(from: 0, to: sorted.count, by: Self.addressesAtOnce) {
            addresses.merge(try await ask { try await link.addresses(of: Array(sorted[start..<min(start + Self.addressesAtOnce, sorted.count)])) }) { $1 }
        }

        /// What one recipient lacks of one group, and how much of it has still to be kept.
        var jobs: [(id: Data, recipient: String, upTo: UInt32, left: Int)] = []
        var waiting: [(job: Int, copy: KeyCopyValue)] = []
        // Whoever's did not all get through is looked into again.
        defer { for job in jobs where job.left > 0 { asked.remove(key(job.id) + job.recipient) } }
        func send(atLeast least: Int) async throws {
            while waiting.count >= least {
                let part = waiting.prefix(Self.copiesAtOnce).prefix(Self.fitting(waiting.prefix(Self.copiesAtOnce).map(\.copy)))
                let groups = Dictionary(grouping: part) { jobs[$0.job].id }
                let stored = try await ask { try await link.put(copies: groups.map { SealedGroupCopies(group: $0.key, copies: $0.value.map(\.copy)) }) }
                waiting.removeFirst(part.count)
                for item in part where stored.contains(jobs[item.job].id) {
                    jobs[item.job].left -= 1
                    let job = jobs[item.job]
                    if job.left == 0 { setCopied(job.id, job.recipient, job.upTo) }
                }
            }
        }
        for id in known where here(id) {
            guard let group = try? loaded(id), let lacking = try? lacking(id, group), let newest = try? group.ringVersion() else { continue }
            for one in lacking {
                // An address that does not read is its account's trouble only.
                guard let copies = try? group.keyCopies(addresses: addresses[one.account] ?? [], after: one.after) else { continue }
                asked.insert(key(id) + one.recipient)
                guard !copies.isEmpty else { continue }
                jobs.append((id, one.recipient, newest, copies.count))
                waiting += copies.map { (jobs.count - 1, $0) }
            }
            try await send(atLeast: Self.copiesAtOnce)
        }
        try await send(atLeast: 1)
    }

    /// This device came in and nobody was there to hand it the keys: they come from the account's copies. With all of
    /// them it writes after a new version (`owesCommit`), without some it reads what it can. Holds the group's turn.
    private func restore(_ id: Data, _ group: MlsGroup) async throws {
        guard keeps, let account else { return }
        let (copies, newest) = try await allCopies(id)
        found[id] = try group.restoreRing(account: account, copies: copies, newest: newest)
    }

    /// Every copy of the group's keys sealed to this account, whatever its key was, and the group's last version.
    func allCopies(_ id: Data) async throws -> (copies: [Data], newest: UInt32) {
        var copies: [Data] = [], after = "0", newest: UInt32 = 0
        while true {
            let page = try await link.copies(group: id, after: after)
            copies += page.copies
            newest = page.newest
            guard let next = page.next, next != after else { return (copies, newest) }
            after = next
        }
    }

    /// What the account's copies gave a group this device came into without its keys; nil when it did not need them.
    public func restored(group id: Data) -> RestoredValue? { found[id] }

    /// Whether what the group sealed does not open here for want of keys, which is another thing than a record that is not
    /// its author's: the group refuses this device, or it is of «Заметки» (`notes`) and the copies did not give all of its
    /// keys, and there is nobody to give them.
    func hasNoKeys(of id: Data, notes: Bool) -> Bool { foreign[id] != nil || (notes && found[id]?.whole == false) }

    // MARK: Trust

    /// The person's account key as this device first saw it; a later, different one is not taken silently. `past`:
    /// a key the person had before is theirs too — for reading what was written under it, never for writing.
    private func pinned(_ account: String, _ key: Data, past: Bool = false) throws {
        if let known = state.pins[account] {
            if known == key || (past && state.past?[account]?.contains(key) == true) { return }
            throw SealedFailure.keyChanged(account: account, key: key)
        } else {
            state.pins[account] = key
            storage.save(state)
        }
    }

    /// The person here compared the safety code, or chose to go on: this is the person's key from now on. What they
    /// wrote under the one before stays theirs, and nothing new is. A key they had before is never taken back.
    /// `seen`: the server's time of the newest message this device knows in their chat (seconds Unix).
    public func accept(account: String, key: Data, now: Date = Date(), seen: Double? = nil) {
        guard state.pins[account] != key, state.past?[account]?.contains(key) != true else { return }
        if let before = state.pins[account] {
            var past = state.past ?? [:]
            if past[account]?.contains(before) != true { past[account, default: []].append(before) }
            state.past = past
            var retired = state.retired ?? [:]
            // This device's clock may be behind: what was honestly written before stays readable.
            retired[account, default: [:]][before.base64EncodedString()] = max(now.timeIntervalSince1970, seen ?? 0).rounded()
            state.retired = retired
            var changes = state.changes ?? [:]
            changes[account, default: []].append(now.timeIntervalSince1970.rounded())
            state.changes = changes
        }
        state.pins[account] = key
        storage.save(state)
        // The notifications stop being opened with what the earlier key could seal.
        if notices != nil { for id in (try? device.groups()) ?? [] { if let group = try? loaded(id) { publish(id, group) } } }
    }

    /// A person's account key in the directory that is not the one this device holds for them.
    public struct KeyChange: Sendable, Equatable {
        public var account: String
        public var key: Data
        public var version: UInt32
    }

    /// Asks the directory for the person's key: nil when it is the one this device pinned, or nothing is pinned yet.
    /// Versions only grow: a key the person had before is an old answer, not a new key.
    public func changedKey(of peer: String) async -> KeyChange? {
        guard let known = state.pins[peer], let now = try? await directory.accountKey(peer), now.key != known,
              state.past?[peer]?.contains(now.key) != true else { return nil }
        return KeyChange(account: peer, key: now.key, version: now.version)
    }

    /// Whether the chat still has a group with a key of the person's that this device took a newer one after, or with
    /// an earlier key of this account's: its next generation did not begin then, and until it does nothing is written
    /// into the chat. `peer`: nil for «Заметки».
    public func isBehind(group id: Data, peer: String?) async -> Bool {
        if !here(id) { return await isEarlier(id) }
        guard let peer, let theirs = try? loaded(id).roster().accounts.first(where: { $0.accountId == peer })?.accountKey else { return false }
        return state.pins[peer] != theirs && state.past?[peer]?.contains(theirs) == true
    }

    /// The person here compared `key`: if this device has not met its owner yet, it knows them by it from now on. One it
    /// knows by another key is another matter (`accept`).
    func compared(_ key: Data, of account: String) {
        guard state.pins[account] == nil, account != me.account else { return }
        state.pins[account] = key
        storage.save(state)
    }

    /// The person here goes on in the chat without comparing the code: that is said of the chat, not of shared folders.
    /// Kept before the chat goes on, so that nothing in between lets the new key into them.
    func goesOnUnchecked(_ account: String) {
        state.unchecked = (state.unchecked ?? []).union([account])
        storage.save(state)
    }

    /// Whose code is still to be compared, and that it was for one of them.
    var unchecked: Set<String> { state.unchecked ?? [] }
    func compared(_ account: String) {
        guard state.unchecked?.remove(account) != nil else { return }
        if state.unchecked?.isEmpty == true { state.unchecked = nil }
        storage.save(state)
    }

    /// Whether `key` is the one this device holds for the person now.
    public func isTaken(_ key: Data, of account: String) -> Bool { state.pins[account] == key }

    /// When this device took the person's newer keys, oldest first.
    public func keyChanges(of account: String) -> [Double] { state.changes?[account] ?? [] }

    /// «Поделиться историей», after the two compared their code for real: the earlier group of
    /// the chat takes the person's new key in place of the old one and lets its devices in, so they read what was
    /// written before the key changed. Only the key this device has already taken for them.
    public func shareHistory(group id: Data, peer: String) async throws {
        guard let theirs = try await directory.accountKey(peer) else { throw SealedFailure.noKey }
        guard state.pins[peer] == theirs.key else { throw SealedFailure.keyChanged(account: peer, key: theirs.key) }
        _ = try await joined(id)
        try await alone(id) {
            // Already shared, maybe just now by the change that waited for its answer: the group holds the new key.
            try await settle(id)
            guard let entry = try loaded(id).roster().accounts.first(where: { $0.accountId == peer }) else { throw SealedFailure.notThisChat }
            if entry.accountKey == theirs.key { return }
            // Only a device that was in the chat then lets anyone into it (SealedEarlier.swift).
            guard await knowsPeople(of: id) else { throw SealedFailure.earlierKey }
            let packages = try await directory.packages(of: [peer])[peer] ?? []
            guard !packages.isEmpty else { throw SealedFailure.noKey }
            try await change(id) { try $0.replacePeerKey(accountId: peer, accountKeyVersion: theirs.version, accountKey: theirs.key, keyPackages: packages) }
        }
    }

    /// Whether this device could let the person's new key into the group: it was in the chat then, and knows them by the
    /// key they had.
    public func mayShare(group id: Data) async -> Bool { here(id) ? await knowsPeople(of: id) : false }

    /// The group is this chat's: a personal chat of exactly this account and `peer`, with the account key this device
    /// pinned for them; or, without a peer («Заметки»), the account's own group.
    private func trusted(_ group: MlsGroup, peer: String?, reading: Bool = false) throws {
        try trusted(try group.roster(), peer: peer, reading: reading)
    }

    func trusted(_ roster: RosterValue, peer: String?, reading: Bool) throws {
        // A group chat: this account in it with its own key. Who else is in it its owners
        // and admins decide by commits every device checks; whose key changed the app shows, the group goes on.
        if roster.purpose == .group || peer == Self.groupChat {
            guard roster.purpose == .group, roster.accounts.contains(where: { $0.accountId == me.account && $0.accountKey == me.key }) || reading
            else { throw SealedFailure.notThisChat }
            // Never auto-populate global TOFU `state.pins` from an arbitrary group's roster: a malicious admin in one
            // group must not poison personal-chat key pins for other accounts.
            return
        }
        if let theirs = try people(of: roster, peer: peer) { try pinned(theirs.accountId, theirs.accountKey, past: reading) }
    }

    /// What the app passes as `peer` for a group chat: its records are of many people, each checked against the roster.
    public static let groupChat = ""

    /// The other person of the chat's group, which is of exactly these two; nil in «Заметки».
    private func people(of roster: RosterValue, peer: String?) throws -> RosterEntryValue? {
        let accounts = roster.accounts.map(\.accountId).sorted()
        guard let peer else {
            guard roster.purpose == .own, accounts == [me.account] else { throw SealedFailure.notThisChat }
            return nil
        }
        guard roster.purpose == .conversation, accounts == [me.account, peer].sorted(),
              let theirs = roster.accounts.first(where: { $0.accountId == peer }) else { throw SealedFailure.notThisChat }
        return theirs
    }

    /// Whether what `signer` signed in a past group counts. Who is in it was told by this account's devices, and one
    /// that held the account's key of now may have added a key to the other person's. Theirs are the newest one this
    /// device knows and those before it: what they signed reads, whatever was added after.
    func trustedPast(_ roster: RosterValue, peer: String?, signer: Data) throws {
        guard roster.purpose != .group, let theirs = try people(of: roster, peer: peer) else { return }
        let peer = theirs.accountId
        if state.pins[peer] == nil { try pinned(peer, theirs.accountKey) }
        let before = roster.previousKeys.filter { $0.accountId == peer }.sorted { $0.accountKeyVersion < $1.accountKeyVersion }
        let keys = before.map(\.accountKey) + [theirs.accountKey]
        guard let known = keys.lastIndex(where: { (try? pinned(peer, $0, past: true)) != nil }) else {
            throw SealedFailure.keyChanged(account: peer, key: theirs.accountKey)
        }
        if let index = keys.firstIndex(of: signer), index > known { throw SealedFailure.keyChanged(account: peer, key: signer) }
    }

    // MARK: Where a generation ends

    /// How far a record's time may be from the moment its author's key was replaced: the clocks of the server and of
    /// this device are not one.
    static let clockSlack: Double = 300

    /// The last message the group may have sealed; nil while the chat goes on in it. What the server lists now can
    /// only bring the end this device remembers closer.
    func end(_ id: Data, _ generations: [SealedPlace.Generation]) -> Int64? {
        let listed = generations.firstIndex { $0.group == id }.map { generations[($0 + 1)...].map(\.from) } ?? []
        return (listed + (state.closed?[key(id)].map { [$0] } ?? [])).min()
    }

    /// The chat goes on in `id`, which this device trusts with the keys its people have now: the groups before it end
    /// where each next one began, and before the first message this device has seen of it, whatever the server says of
    /// that place. Kept for good.
    private func goesOn(in id: Data, _ group: MlsGroup, peer: String?, _ place: SealedPlace) {
        guard let index = place.generations.firstIndex(where: { $0.group == id }), index > 0, state.closed?[key(id)] == nil else { return }
        var closed = state.closed ?? [:], last = place.generations[index].from
        if place.sent, let message = place.message { last = min(last, message - 1) }
        for earlier in stride(from: index - 1, through: 0, by: -1) {
            let id = key(place.generations[earlier].group)
            if last < closed[id] ?? .max { closed[id] = last }
            last = min(last, place.generations[earlier].from)
        }
        guard closed != state.closed ?? [:], (try? trusted(group, peer: peer)) != nil,
              (try? group.roster())?.accounts.first(where: { $0.accountId == me.account })?.accountKey == me.key else { return }
        state.closed = closed
        storage.save(state)
        guard notices != nil else { return }
        for earlier in place.generations[..<index] where here(earlier.group) { if let group = try? loaded(earlier.group) { publish(earlier.group, group) } }
    }

    /// A message this device sent came back with its number: the chat goes on in its group.
    public func sent(group id: Data, peer: String?, at place: SealedPlace) {
        guard place.generations.count > 1, here(id), let group = try? loaded(id) else { return }
        goesOn(in: id, group, peer: peer, place)
    }

    // MARK: Protecting a chat

    var own: Data?

    /// The account's own group, which seals «Заметки» and the drafts of protected chats: found or made once.
    public func ownGroupID() async throws -> Data {
        if let own { return own }
        let id = try await ownGroup()
        own = id
        return id
    }

    /// The own group's keys did not all come back from the copies: this device reads what it can, and could write only
    /// once another device of the account handed it the rest, which may never be.
    func lacksKeys(_ id: Data) async -> Bool {
        func without() -> Bool { here(id) && (try? loaded(id).ringVersion()) == 0 }
        guard without() else { return false }
        // Read anew, and twice: another device may have been making a new version while the copies were read. Copies a
        // later build wrote are keys this one cannot read, not keys that are gone: then the app is to be updated.
        for turn in 0..<2 {
            if turn > 0 { try? await Task.sleep(nanoseconds: 500_000_000) }
            let before = found.removeValue(forKey: id)
            await catchUp(id)
            guard let now = found[id] else { found[id] = before; return false }
            guard !now.whole, now.later == 0, without() else { return false }
        }
        return true
    }

    /// The account's own group of its devices: made by the first device that needs it, joined by the others.
    /// `forgotten`: the one a restored server cannot be given the changes of.
    private func ownGroup(inPlaceOf forgotten: Data? = nil) async throws -> Data {
        try await alone(Self.ownTurn) {
            // It may be the one made here whose answer was lost: that answer is asked for again (`join`). One the server
            // never got is refused when it is sent again, and goes (`follow`).
            try await takeArchive()
            // After the account key was replaced, the one there is may be of the earlier key: then a new one is made,
            // and the server takes it in its place.
            // So it is with one this device cannot write into, now or later: in «Заметки» there is
            // nobody else to let it in. One that refuses this device gives way only when the server sees that no device can come in: it
            // may as well be of a later build than this one, and then the app is to be updated.
            var lacking: Data?
            if let id = try await link.ownGroup(), await !isEarlier(id) {
                _ = try await joined(id)
                if id != forgotten, lost.remove(id) == nil { guard await lacksKeys(id) else { return id } }
                lacking = id
            }
            guard !still else { throw SealedFailure.unavailable }
            let id = random(32)
            replacing[id] = lacking
            defer { replacing[id] = nil }
            do {
                try await alone(id) {
                    groups[id] = try mlsGroupCreateOwn(
                        device: device, groupId: id,
                        me: RosterEntryValue(accountId: me.account, accountKeyVersion: me.version, accountKey: me.key, role: .owner)).group
                    _ = try await deliver(id)
                }
            } catch SealedFailure.refused(let why) {
                // Another device of the account was first: this one joins its group.
                guard let theirs = try await link.ownGroup() else { throw SealedFailure.refused(why) }
                _ = try await joined(theirs)
                return theirs
            }
            // The account's other devices; one that is missed joins by itself.
            if let others = try? await directory.packages(of: [me.account])[me.account], !others.isEmpty {
                _ = try? await alone(id) { try await change(id) { try $0.addDevices(keyPackages: others) } }
            }
            return id
        }
    }

    /// Turns the chat protected and returns the group that seals it — this
    /// device's, or another device's that was first. `peer`: the other person's account; nil for «Заметки».
    public func protect(conversation: String, peer: String?) async throws -> Data {
        // One at a time: the chat on the screen may be the one the background has come to.
        try await alone(Data(("chat " + conversation).utf8)) { try await begin(conversation, peer, packages: nil) }
    }

    /// `packages`: of the person's devices, when they were asked for with others'. `forgotten`: the chat's group of now,
    /// if a restored server cannot be given its changes. Holds the chat's turn.
    func begin(_ conversation: String, _ peer: String?, packages given: [Data]?, inPlaceOf forgotten: Data? = nil) async throws -> Data {
        guard !still else { throw SealedFailure.unavailable }
        guard let peer else {
            let own = try await ownGroup(inPlaceOf: forgotten)
            // It may be another than the drafts were sealed with until now.
            self.own = own
            // The server wants every version's copy before «Заметки» are protected.
            try await alone(own) { try await keepCopies([own]) }
            let answer = try await link.start(conversation: conversation, group: own)
            try trusted(try await joined(answer.group), peer: nil)
            return answer.group
        }
        guard let theirs = try await directory.accountKey(peer) else { throw SealedFailure.noKey }
        try pinned(peer, theirs.key)
        if let id = begun[conversation], here(id), let group = try? loaded(id), (try? trusted(group, peer: peer)) != nil { return id }
        if let held = held[conversation], held.key == theirs.key, let why = foreign[held.group] { throw why }
        // Without a device of theirs that holds keys there is nobody to read: the chat stays open. This account's other
        // devices come in by themselves when their packages are not at hand.
        let packages: [Data]
        if let given { packages = given } else { packages = try await directory.packages(of: [peer, me.account]).values.flatMap { $0 } }
        guard !packages.isEmpty else { throw SealedFailure.noKey }
        let id = random(32)
        let chosen = try await alone(id) {
            let group = try mlsGroupCreateConversation(
                device: device, groupId: id,
                me: RosterEntryValue(accountId: me.account, accountKeyVersion: me.version, accountKey: me.key, role: .member),
                peer: RosterEntryValue(accountId: peer, accountKeyVersion: theirs.version, accountKey: theirs.key, role: .member)).group
            groups[id] = group
            // Nor without their address: the keys could not be kept for them.
            do {
                if keeps, try await madeCopies(group, .create).contains(where: { $0.accountId == peer }) == false { throw SealedFailure.noKey }
            } catch {
                try? forget(id)
                throw error
            }
            _ = try await deliver(id)
            try await change(id) { try $0.addDevices(keyPackages: packages) }
            let answer = try await link.start(conversation: conversation, group: id, replaces: forgotten)
            // Another device started the chat a moment earlier: its group is the chat's, this one is dropped.
            if answer.group != id { try? forget(id) }
            return answer.group
        }
        do {
            try trusted(try await joined(chosen), peer: peer)
        } catch {
            if foreign[chosen] != nil { held[conversation] = (chosen, theirs.key) }
            throw error
        }
        begun[conversation] = chosen
        return chosen
    }

    /// Changes nothing by this device until it is told otherwise (`still`).
    public func hold(_ still: Bool) { self.still = still }

    // MARK: Records

    public struct Sealed: Sendable, Equatable {
        public var ringVersion: UInt32
        public var block: Data
    }

    public struct Opened: Sendable, Equatable {
        public var content: Data
        public var ringVersion: UInt32
        public var deviceID: Data
        public var cert: Data
        public var signature: Data
        /// Its generation has ended: what this device read before stays as it was, whatever such a record says.
        public var ended = false
    }

    /// Seals a record of the chat with the group of its current generation. `entry`: the bytes of the message's
    /// `client_message_id` exactly as the server will keep it, or 16 random bytes for a reaction set or a draft.
    public func seal(_ kind: RecordKindValue, conversation: Int64, group id: Data, peer: String?, entry: Data, content: Data) async throws -> Sealed {
        let group = try await joined(id)
        try trusted(group, peer: peer)
        func sealed() throws -> Sealed {
            let record = try group.sealRecord(kind: kind, conversationId: conversation, entryId: entry, content: content)
            return Sealed(ringVersion: record.ringVersion, block: record.block)
        }
        defer { publish(id, group); if kind == .message, peer != nil { refreshIfDue(id) } }
        // A group chat's records wait while the server holds a removal nobody committed yet (`e2ee_removal_pending`):
        // the commit comes with the next catching up.
        do { return try sealed() } catch GroupError.NotNow {
            // Waiting for the ring after a removal, or after joining by itself: the server may have it by now.
            await catchUp(id)
            return try sealed()
        }
    }

    /// Opens a record the server gave as written by `author` at `recordedAt` (Unix seconds), and checks its author
    /// (libzeyt), and that it is of the time of its group and its author's key (`at`). `GroupError.Unverified` and
    /// `SealedFailure.ended`: the app shows «Не удалось проверить сообщение».
    public func open(_ kind: RecordKindValue, conversation: Int64, group id: Data, peer: String?, entry: Data, author: String, recordedAt: UInt64,
                     block: Data, at place: SealedPlace) async throws -> Opened {
        if !here(id) { try await takeArchive() }
        if isPast(id) {
            do {
                return try await readPast(id, peer: peer, at: place, kind == .message ? (author, recordedAt) : nil) { group, device in
                    try group.openRecord(device: device, kind: kind, conversationId: conversation, entryId: entry, author: author, recordedAt: recordedAt, block: block)
                }
            } catch SealedFailure.keyChanged(let account, let key) {
                switch await standing(of: key, version: pastVersion(of: key, in: id) ?? .max, account, place) {
                case .newer: throw SealedFailure.keyChanged(account: account, key: key)
                case .another: throw SealedFailure.notThisChat
                case .earlier, .passed: throw SealedFailure.earlierKey
                }
            }
        }
        let group: MlsGroup
        do { group = try await joined(id, reading: true) } catch let error as GroupError {
            // It names another key as this account's: one it had before, whose history did not come along.
            if me.version > 1, peer != Self.groupChat, await isEarlier(id) { throw SealedFailure.ownEarlierKey }
            // A group chat that does not take this device now may take it later: an admin's device brings back whoever has a
            // new key. That is not a message that failed the check, and it is tried again.
            if peer == Self.groupChat, case .Refused = error { throw SealedFailure.unavailable }
            if peer == Self.groupChat, case .Mismatch = error { throw SealedFailure.unavailable }
            throw error
        }
        // Whom this device meets first in an earlier generation it knows by their key of now, not by the one of then.
        if let peer, peer != Self.groupChat, let newest = place.generations.last?.group, newest != id { try await meet(peer) }
        /// The person's key in this group, when it is from before this device knew them (SealedEarlier.swift).
        var earlier: Data?
        do { try trusted(group, peer: peer, reading: true) } catch SealedFailure.keyChanged(let account, let key) {
            let version = try group.roster().accounts.first { $0.accountId == account }?.accountKeyVersion
            switch await standing(of: key, version: version ?? .max, account, place) {
            case .newer: throw SealedFailure.keyChanged(account: account, key: key)
            case .another: throw SealedFailure.notThisChat
            case .passed: throw SealedFailure.earlierKey
            case .earlier: earlier = key
            }
        }
        func opened() throws -> Opened {
            let record = try group.openRecord(kind: kind, conversationId: conversation, entryId: entry, author: author, recordedAt: recordedAt, block: block)
            let opened = try checked(record, id, at: place, kind == .message ? (author, recordedAt) : nil)
            if earlier == nil { goesOn(in: id, group, peer: peer, place) }
            return opened
        }
        defer { publish(id, group) }
        let since = followed[id, default: 0], record: Opened
        do { record = try opened() } catch let error as GroupError {
            // The ring version is one this device has not taken yet, or it has no ring at all.
            switch error {
            case .Mismatch, .NotNow: break
            default: throw error
            }
            await catchUp(id, since: since)
            do { record = try opened() } catch GroupError.Mismatch(let reason) {
                // A group chat's version older than those this device was given is of before it came in.
                if peer == Self.groupChat, let version = Self.ringVersion(of: block), let held = try? group.ringVersion(), version < held {
                    throw SealedFailure.beforeJoin
                }
                throw GroupError.Mismatch(reason: reason)
            }
        }
        guard let earlier else { return record }
        // Nothing of it is shown on the server's word: another device of this account vouches for the key it opened with.
        guard try deviceCertRead(cert: record.cert).accountKey == (author == me.account ? me.key : earlier),
              try await isVouched(record.ringVersion, in: id) else { throw SealedFailure.earlierKey }
        return record
    }

    /// The ring version written in a block's header (libzeyt content, `ring_version_of`); nil for bytes too short.
    static func ringVersion(of block: Data) -> UInt32? {
        guard block.count > 5 else { return nil }
        return block.dropFirst().prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    /// Whether the record is of the time of its group and of its author's key. `said`: who wrote the message and when;
    /// nil for what the server keeps no time of, a reaction. A message that waits for its time has no place and no
    /// time yet, and is only its author's to see: it goes nowhere before it is sealed anew with the key of now.
    func checked(_ record: OpenedRecordValue, _ id: Data, at place: SealedPlace, _ said: (author: String, at: UInt64)?) throws -> Opened {
        let end = end(id, place.generations)
        if let end, let message = place.message, message > end { throw SealedFailure.ended }
        if let said, place.message != nil {
            let signer = try deviceCertRead(cert: record.cert).accountKey
            let replaced = said.author == me.account && signer != me.key ? state.keySince : state.retired?[said.author]?[signer.base64EncodedString()]
            if let replaced, Double(said.at) > replaced + Self.clockSlack { throw SealedFailure.ended }
        }
        return Opened(content: record.content, ringVersion: record.ringVersion, deviceID: record.deviceId, cert: record.cert, signature: record.signature,
                      ended: end != nil)
    }

    /// What the commit just merged changed in a group chat's people, kept as its service line. Who left is told apart by
    /// why the server proposed their removal; one it did not propose left of their own.
    func noteChange(_ id: Data, _ group: MlsGroup, at: Double) {
        guard let change = try? group.lastChange() else { return }
        let reasons = leaving[id] ?? [:]
        var line = GroupLine(at: at, author: change.author, joined: change.joined)
        for account in change.left {
            switch reasons[account] {
            case "chat_removed": line.removed.append(account)
            case "account_deleted": line.deleted.append(account)
            default: line.left.append(account)
            }
            leaving[id]?[account] = nil
        }
        // Back in it: why they were taken out before says nothing of a device they lose later.
        for account in change.joined { leaving[id]?[account] = nil }
        for role in change.roles { line.roles[role.accountId] = switch role.role { case .owner: "owner"; case .admin: "admin"; default: "member" } }
        line.successor = change.successionBegun; line.successionOff = change.successionOff
        var lines = state.groupLines ?? [:]
        lines[id.base64EncodedString(), default: []].append(line)
        lines[id.base64EncodedString()] = Array(lines[id.base64EncodedString()]!.suffix(300))
        state.groupLines = lines
        storage.save(state)
    }

    /// The service lines of a group chat's groups, oldest first.
    public func groupLines(of ids: [Data]) -> [GroupLine] {
        ids.flatMap { state.groupLines?[$0.base64EncodedString()] ?? [] }.sorted { $0.at < $1.at }
    }

    /// A planned refresh of the group's keys with a new ring version.
    public func rotate(group id: Data) async throws {
        _ = try await joined(id)
        _ = try await alone(id) { try await change(id) { try $0.rotate() } }
    }
}
