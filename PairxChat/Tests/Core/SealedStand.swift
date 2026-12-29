import CryptoKit
import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// The delivery server and the key directory in memory, as much of them as the engine sees:
/// commits in order (the entry of a commit carries the epoch it leads to; a commit of another epoch than the group's is
/// `stale`, as the server reads it from the commit itself), the same commit again answered as before, welcomes for the devices a commit adds, rings by epoch whose
/// versions go up one by one, copies of keys stored with the version they are of, `e2ee_start` where the first device
/// wins. It opens nothing — it cannot. Requests can be lost on the way there or back, or held up (`faults`).
final class SealedStand: @unchecked Sendable {
    struct Space {
        var epoch: UInt64 = 0
        var entries: [SealedLog.Entry] = []
        var info = Data()
        var rings: [UInt64: Data] = [:]
        var members: Set<String> = []
        var accounts: Set<String> = []
        var newest: UInt32 = 0
        var copies: [(id: Int, account: String, version: UInt32, device: String, sealed: Data)] = []
        var purpose = ""
        var maker = ""
        /// Of a server put back from a copy: every number it gave out before.
        var given: UInt64 = 0
        /// The last number of its log.
        var seq: UInt64 { max(UInt64(entries.count), entries.last?.seq ?? 0, given) }
    }
    /// A record on its way: how much of it is here.
    private struct Upload {
        var part: KeyRecordPart
        var bytes = Data()
    }
    /// What happens to a device's request, once, in the order they were added.
    enum Fault {
        /// It never gets there.
        case lostRequest
        /// The server does it, and the answer never comes back.
        case lostAnswer
        /// Before the server sees it, this runs: what others do meanwhile.
        case after(@Sendable () async -> Void)
        /// The server has answered, and this runs while the answer is on its way.
        case meanwhile(@Sendable () async -> Void)
    }
    static let noConnection = ChatError.server(code: 0, message: "interrupted")
    let lock = NSLock()
    var spaces: [Data: Space] = [:]
    var waiting: [String: [SealedWelcome]] = [:]
    var chats: [String: Data] = [:]
    /// The account key versions a chat's current generation began with, summed: a next generation needs a newer key.
    var chatKeys: [String: UInt32] = [:]
    var generations: [String: [Data]] = [:]
    /// The chats in the order their generations began.
    var began: [String] = []
    /// What happens right after a page of the account's groups was given.
    var afterGroups: (() -> Void)?
    var own: [String: Data] = [:]
    var devices: [(name: String, account: String, device: MlsDevice)] = []
    var keys: [String: (version: UInt32, key: Data)] = [:]
    var next = 1
    /// How many times key packages were asked for: the directory gives them 60 times an hour.
    var claims = 0
    /// What the directory says of who cannot be in a group chat (`keys/packages/ready`); nil: it is of before that
    /// question. How many times it was asked.
    var unready: [String: GroupRefusal]?
    var questions = 0
    /// Accounts whose key package no group takes, and those who let nobody here add them to groups.
    var unfit: Set<String> = []
    var unwelcome: Set<String> = []
    /// The server keeps copies of keys (`mls_copies`).
    var keepsCopies = false
    /// Groups of an earlier ciphersuite, as the server sees them: no device can come into them any more. That the app is
    /// refused by them is said with `SealedChats.refused(by:)`, for libzeyt makes no such group now.
    var outdated: Set<Data> = []
    /// Groups no copies are kept of: what the server refuses of one says nothing of the others.
    var refusesCopies: Set<Data> = []
    /// Addresses by account.
    var addresses: [String: [Data]] = [:]
    var faults: [String: [(op: String, fault: Fault)]] = [:]
    /// Every `create` and `commit` as it came: whose, and its bytes.
    var requests: [(name: String, op: String, bytes: Data)] = []
    /// How many times copies were put apart from a change.
    var uploads = 0
    /// Every request of a device, by its name there.
    var asked: [String: [String]] = [:]
    /// The account key version the account's own group is of: a new one needs a newer key.
    var ownVersion: [String: UInt32] = [:]
    /// Devices the service knows to be revoked: it takes nothing more of theirs.
    var revoked: Set<String> = []
    /// Not yet, though their key was replaced: what they sent may still come.
    var late: Set<String> = []
    /// The archives, by account and key, with the records' numbers; what is on its way, by device and digest.
    var archives: [String: [(number: Int64, record: KeyRecord)]] = [:]
    private var arriving: [String: Upload] = [:]
    /// How many bytes of the archive one answer carries: less than most records have, so that every reader pages.
    var archivePage = 400
    /// The next record that is whole is damaged on its way and has to be sent anew, this many times.
    var damages = 0
    /// What the server hides of the archive, by the name of the record.
    var hides: Set<Data> = []
    static func place(_ account: String, _ key: Data) -> String { account + " " + key.base64EncodedString() }
    /// The log says that there is more and gives none of it.
    var withholds = false
    /// Time on the stand, for the gateway's limit: it moves only when the engine waits (`pace`).
    final class Clock: @unchecked Sendable {
        private let lock = NSLock(); private var at: TimeInterval = 1000
        var now: TimeInterval { lock.withLock { at } }
        /// As the app paces itself (`SealedPace.app`), in this time.
        var pace: SealedPace { SealedPace(most: SealedPace.app.most, now: { self.now }, pause: { self.lock.withLock { self.at += 0.5 }; await Task.yield() }) }
    }
    let clock = Clock()
    /// When each device's frames went to the gateway, the parts of a big request one by one, as the app sends them
    /// (`ChatSealedLink`): it closes a connection with more than 180 a minute.
    private var frames: [String: [TimeInterval]] = [:]
    /// The most frames of a device within any minute, and all of them.
    func gateway(_ name: String) -> (minute: Int, all: Int) {
        let sent = lock.withLock { frames[name] ?? [] }
        var most = 0, first = 0
        for last in sent.indices { while sent[last] - sent[first] >= 60 { first += 1 }; most = max(most, last - first + 1) }
        return (most, sent.count)
    }
    /// The accounts in the roster, which a group info has in the clear.
    private func roster(_ groupInfo: Data) -> Set<String> { Set(keys.keys.filter { groupInfo.range(of: Data($0.utf8)) != nil }) }
    /// How many entries one answer about all the groups holds.
    var newsMost = 3
    /// The operator marked the server as restored from a copy. Chats that went on in a new generation since.
    var restored = false
    /// Groups that went on without what their devices would give back.
    var diverged: Set<Data> = []
    /// The server takes no changes for now, as in the first day after a restore.
    var pauses = false
    /// It refuses this many changes as late, as while devices are being revoked.
    var hiccups = 0
    private var goneOn: Set<String> = []
    /// The server has the group as it was in `copy` again.
    func restore(_ group: Data, to copy: Space, marked: Bool = true) {
        lock.withLock {
            let given = spaces[group]?.seq ?? 0
            spaces[group] = copy
            spaces[group]?.given = given
            restored = marked
        }
    }
    func count(_ name: String) -> Int { lock.withLock { asked[name]?.count ?? 0 } }

    func fail(_ name: String, _ op: String, _ fault: Fault) { lock.withLock { faults[name, default: []].append((op, fault)) } }

    /// Runs a request of `name` with the fault meant for it, if any.
    private func request<T>(_ name: String, _ op: String, parts: Int = 0, _ given: () throws -> T) async throws -> T {
        func work() throws -> T {
            if revoked.contains(name) { throw ChatError.server(code: 403, message: "revoked", reason: "device_unconfirmed") }
            return try given()
        }
        let fault: Fault? = lock.withLock {
            asked[name, default: []].append(op)
            frames[name, default: []] += Array(repeating: clock.now, count: 1 + parts)
            guard let index = faults[name]?.firstIndex(where: { $0.op == op }) else { return nil }
            return faults[name]?.remove(at: index).fault
        }
        switch fault {
        case .lostRequest: throw Self.noConnection
        case .lostAnswer: _ = try lock.withLock(work); throw Self.noConnection
        case .after(let meanwhile): await meanwhile()
        case .meanwhile(let happens):
            let answer = try lock.withLock(work)
            await happens()
            return answer
        case nil: break
        }
        return try lock.withLock(work)
    }

    /// A ring's newest version, from its header in the clear.
    private static func version(of ring: Data) -> UInt32 { ring.dropFirst(9).prefix(4).reduce(0) { $0 << 8 | UInt32($1) } }

    /// The epoch a commit is made in: an MLSMessage begins with its version and format (2 bytes each), the group's id
    /// with its length (one byte for ids this short), and the epoch (RFC 9420, section 6) — a public or a private one.
    private static func epoch(of commit: Data) -> UInt64 {
        let bytes = [UInt8](commit)
        guard bytes.count > 5, bytes[4] < 64 else { return .max }
        return bytes.dropFirst(5 + Int(bytes[4])).prefix(8).reduce(0) { $0 << 8 | UInt64($1) }
    }

    /// What a new version must bring: one copy for each account of the group with an address, and nothing else.
    private func check(_ copies: [KeyCopyValue], _ version: UInt32, _ accounts: Set<String>) throws {
        guard keepsCopies else { return }
        let waiting = accounts.filter { addresses[$0] != nil }
        guard Set(copies.map(\.accountId)) == waiting, copies.count == waiting.count else {
            if Set(copies.map(\.accountId)).isStrictSubset(of: waiting) { throw SealedFailure.copiesMissing }
            throw SealedFailure.refused("bad_request")
        }
        guard copies.allSatisfy({ $0.ringVersion == version }) else { throw SealedFailure.refused("bad_request") }
    }

    private func keep(_ copies: [KeyCopyValue], _ space: inout Space, _ name: String) {
        for copy in copies where !space.copies.contains(where: { $0.account == copy.accountId && $0.version == copy.ringVersion && $0.device == name }) {
            space.copies.append((next, copy.accountId, copy.ringVersion, name, copy.sealed))
            next += 1
        }
    }

    /// The versions of the group's keys some device has kept for an account.
    func kept(_ group: Data, _ account: String, by device: String? = nil) -> [UInt32] {
        lock.withLock { Set((spaces[group]?.copies ?? []).filter { $0.account == account && (device == nil || $0.device == device) }.map(\.version)).sorted() }
    }

    func link(_ name: String, account: String) -> Link { Link(stand: self, name: name, account: account) }

    struct Link: SealedLink, SealedDirectory {
        let stand: SealedStand
        let name: String
        let account: String

        func create(group: Data, purpose: String, groupInfo: Data, ring: Data, copies: [KeyCopyValue], replaces: Data?) async throws {
            try await stand.request(name, "create", parts: ChatSealedLink.parts(groupInfo.count + ring.count, copies)) {
                stand.requests.append((name, "create", groupInfo))
                if let made = stand.spaces[group] {
                    guard made.epoch == 0, made.info == groupInfo, made.rings[0] == ring else { throw SealedFailure.refused("exists") }
                    return
                }
                let version = stand.keys[account]?.version ?? 0
                if purpose == "self", let own = stand.own[account], version <= stand.ownVersion[account] ?? 0, replaces != own, !stand.outdated.contains(own) {
                    throw SealedFailure.refused("exists")
                }
                var space = Space(purpose: purpose, maker: account)
                // The server reads the accounts from the roster; here a chat's are told by who has keys.
                space.accounts = purpose == "self" ? [account] : purpose == "group" ? stand.roster(groupInfo) : Set(stand.keys.keys)
                try stand.check(copies, 1, space.accounts)
                space.info = groupInfo; space.rings[0] = ring; space.members = [name]; space.newest = 1
                stand.keep(copies, &space, name)
                stand.spaces[group] = space
                if purpose == "self" { stand.own[account] = group; stand.ownVersion[account] = version }
            }
        }

        func commit(group: Data, commit: Data, groupInfo: Data, welcome: Data?, ring: Data?, copies: [KeyCopyValue]) async throws -> UInt64 {
            let parts = ChatSealedLink.parts(commit.count + groupInfo.count + (welcome?.count ?? 0) + (ring?.count ?? 0), copies)
            return try await stand.request(name, "commit", parts: parts) {
                stand.requests.append((name, "commit", commit))
                guard var space = stand.spaces[group] else { throw SealedFailure.refused("not_found") }
                if let again = space.entries.first(where: { $0.message == commit }) { return again.seq }
                guard SealedStand.epoch(of: commit) == space.epoch, !stand.pauses else { throw SealedFailure.stale }
                guard stand.hiccups == 0 else { stand.hiccups -= 1; throw SealedFailure.stale }
                // Whom a commit brings in is read from the roster, which the group info has in the clear.
                if space.purpose == "group" {
                    space.accounts = stand.roster(groupInfo)
                    if !stand.unwelcome.isDisjoint(with: space.accounts) { throw SealedFailure.refused("refused") }
                }
                if let ring {
                    let version = SealedStand.version(of: ring)
                    guard version == space.newest || version == space.newest + 1 else { throw SealedFailure.staleRing }
                    if version > space.newest { try stand.check(copies, version, space.accounts) } else if !copies.isEmpty { throw SealedFailure.staleRing }
                    space.newest = version
                }
                let seq = space.seq + 1
                space.epoch += 1
                space.entries.append(.init(seq: seq, epoch: space.epoch, kind: "commit", message: commit))
                space.info = groupInfo
                if let ring { space.rings[space.epoch] = ring }
                stand.keep(copies, &space, name)
                space.members.insert(name)
                if let welcome {
                    for other in stand.devices where !space.members.contains(other.name) {
                        stand.waiting[other.name, default: []].append(SealedWelcome(id: String(stand.next), group: group, welcome: welcome, ring: ring))
                        stand.next += 1
                        space.members.insert(other.name)
                    }
                }
                stand.spaces[group] = space
                return seq
            }
        }

        func log(group: Data, after: UInt64) async throws -> SealedLog {
            try await stand.request(name, "log") {
                stand.withholds ? SealedLog(entries: [], more: true) : SealedLog(entries: stand.spaces[group]?.entries.filter { $0.seq > after } ?? [], more: false)
            }
        }

        /// As the server: the entries its epoch has not left behind, a commit with its epoch's ring, no more than fit
        /// (the first group always gets one), and nothing of a group with nothing new.
        func sync(_ places: [SealedGroupPlace]) async throws -> SealedNews {
            try await stand.request(name, "sync") {
                guard places.count <= 150 else { throw SealedFailure.refused("bad_request") }
                var news = SealedNews(groups: [:], later: []), left = stand.newsMost
                for place in places {
                    if stand.restored, let epoch = stand.spaces[place.group]?.epoch, epoch < place.epoch { news.behind[place.group] = epoch }
                    guard let space = stand.spaces[place.group], space.seq > place.after || place.ring else { continue }
                    let new = space.entries.filter { $0.seq > place.after && ($0.epoch > place.epoch || ($0.epoch == place.epoch && $0.kind != "commit")) }
                    guard left > 0 || new.isEmpty || news.groups.isEmpty else { news.later.insert(place.group); continue }
                    let part = new.prefix(max(left, 1))
                    left -= part.count
                    if part.count < new.count { news.later.insert(place.group) }
                    news.groups[place.group] = .init(entries: part.map { .init(entry: $0, ring: $0.kind == "commit" ? space.rings[$0.epoch] : nil) },
                                                     seq: part.count < new.count ? part.last?.seq ?? place.after : space.seq,
                                                     ringRead: place.ring, ring: place.ring ? space.rings[place.epoch] : nil)
                }
                return news
            }
        }

        func welcomes() async throws -> [SealedWelcome] { try await stand.request(name, "welcomes") { Array((stand.waiting[name] ?? []).prefix(100)) } }
        func taken(welcomes ids: [String]) async throws { try await stand.request(name, "taken") { stand.waiting[name]?.removeAll { ids.contains($0.id) } } }

        func groupInfo(group: Data) async throws -> Data {
            try await stand.request(name, "info") {
                guard let space = stand.spaces[group] else { throw SealedFailure.unavailable }
                return space.info
            }
        }

        func ring(group: Data, epoch: UInt64) async throws -> Data? { try await stand.request(name, "ring") { stand.spaces[group]?.rings[epoch] } }
        func put(address: Data) async throws {
            try await stand.request(name, "address") {
                if stand.addresses[account]?.contains(address) != true { stand.addresses[account, default: []].append(address) }
            }
        }
        func addresses(of accounts: [String]) async throws -> [String: [Data]] {
            try await stand.request(name, "addresses") {
                guard accounts.count <= 100 else { throw SealedFailure.refused("bad_request") }
                return stand.addresses.filter { accounts.contains($0.key) }
            }
        }
        func put(copies: [SealedGroupCopies]) async throws -> Set<Data> {
            try await stand.request(name, "copies") {
                // A request is to fit into 32 KB, as JSON too.
                let size = copies.reduce(0) { $0 + 100 + $1.copies.reduce(0) { $0 + 80 + $1.accountId.count + $1.sealed.count * 4 / 3 } }
                guard copies.count <= 100, size < 32 * 1024 else { throw SealedStand.noConnection }
                stand.uploads += 1
                var stored: Set<Data> = []
                for one in copies {
                    guard !stand.refusesCopies.contains(one.group), var space = stand.spaces[one.group], !one.copies.isEmpty, one.copies.allSatisfy({ $0.ringVersion <= space.newest }) else { continue }
                    stand.keep(one.copies, &space, name)
                    stand.spaces[one.group] = space
                    stored.insert(one.group)
                }
                return stored
            }
        }
        /// One at a time, so that every reader pages.
        func copies(group: Data, after: String) async throws -> SealedCopies {
            try await stand.request(name, "copies-read") {
                let space = stand.spaces[group]
                let mine = (space?.copies ?? []).filter { $0.account == account && $0.id > Int(after) ?? 0 }
                return SealedCopies(copies: mine.prefix(1).map(\.sealed), next: mine.count > 1 ? mine.first.map { String($0.id) } : nil, newest: space?.newest ?? 0)
            }
        }
        func put(ring: Data, group: Data, epoch: UInt64) async throws {
            try await stand.request(name, "ring-put") { if stand.spaces[group]?.rings[epoch] == nil { stand.spaces[group]?.rings[epoch] = ring } }
        }
        func ownGroup() async throws -> Data? { try await stand.request(name, "own") { stand.own[account] } }
        func start(conversation: String, group: Data, profile: (block: Data, entry: Data)?) async throws -> (group: Data, started: Bool) {
            try await start(conversation: conversation, group: group)
        }
        func start(conversation: String, group: Data) async throws -> (group: Data, started: Bool) {
            try await start(conversation: conversation, group: group, replaces: nil)
        }
        /// As far as the stand can tell: the changes in their order, and as many versions of the keys at least.
        func giveBack(group: Data, entries: [Data], groupInfo: Data, ring: Data) async throws {
            try await stand.request(name, "return") {
                guard stand.restored else { throw ChatError.server(code: 412, message: "not restored", reason: "not_restored") }
                guard var space = stand.spaces[group], !entries.isEmpty else { throw SealedFailure.refused("bad_request") }
                guard !stand.diverged.contains(group) else { throw SealedFailure.refused("diverged") }
                var taken = false
                for entry in entries where !space.entries.contains(where: { $0.message == entry }) {
                    let epoch = SealedStand.epoch(of: entry)
                    guard epoch == space.epoch else { throw SealedFailure.refused(epoch < space.epoch ? "diverged" : "bad_request") }
                    space.epoch += 1
                    space.entries.append(.init(seq: space.seq + 1, epoch: space.epoch, kind: "commit", message: entry))
                    taken = true
                }
                guard taken else { return }
                let version = SealedStand.version(of: ring)
                guard version >= space.newest else { throw SealedFailure.staleRing }
                space.info = groupInfo; space.rings[space.epoch] = ring; space.newest = version
                stand.spaces[group] = space
            }
        }
        func start(conversation: String, group: Data, replaces: Data?) async throws -> (group: Data, started: Bool) {
            try await stand.request(name, "start") {
                // Not before everyone in it can get all of its keys back.
                if stand.keepsCopies, let space = stand.spaces[group] {
                    for account in space.accounts {
                        let versions = Set(space.copies.filter { $0.account == account }.map(\.version))
                        // In a group chat an account has the versions since it came in.
                        let whole = space.purpose == "group" ? versions.contains(space.newest) : versions == Set(1...space.newest)
                        guard stand.addresses[account] != nil, whole else {
                            throw ChatError.server(code: 409, message: "no copies", reason: "copies_missing")
                        }
                    }
                }
                // As the server: the first group wins, and a next generation begins only when an account key moved on.
                let versions = stand.keys.values.reduce(UInt32(0)) { $0 + $1.version }
                // So it does when no device can come into the group there is, and «Заметки» follow the account's own group.
                if let first = stand.chats[conversation], versions <= (stand.chatKeys[conversation] ?? 0), !stand.outdated.contains(first) || first == group,
                   stand.own[account] != group || first == group,
                   // After a restore, once: in place of the group whose changes nobody gives back.
                   !stand.restored || replaces != first || !stand.goneOn.insert(conversation).inserted { return (first, false) }
                stand.chats[conversation] = group; stand.chatKeys[conversation] = versions
                stand.generations[conversation, default: []].append(group)
                stand.began.append(conversation)
                return (group, true)
            }
        }

        func groups(after: Data?) async throws -> (groups: [SealedOwnedGroup], more: Bool) {
            try await stand.request(name, "groups") {
                let all = stand.spaces.filter { $0.value.accounts.contains(account) }.keys.sorted { $0.lexicographicallyPrecedes($1) }
                let rest = all.filter { id in after.map { $0.lexicographicallyPrecedes(id) } ?? true }
                let page = rest.prefix(2).map { id in
                    let chat = stand.generations.first { $0.value.contains(id) }
                    return SealedOwnedGroup(group: id, purpose: stand.spaces[id]?.purpose ?? "", conversation: chat?.key, newest: chat?.value.last == id)
                }
                stand.afterGroups?()
                return (page, rest.count > page.count)
            }
        }
        /// As the server: what is not here may still come until the device is known to be revoked.
        func outcomes(device: Data, of requests: [SealedUnanswered]) async throws -> [SealedAnswer] {
            try await stand.request(name, "outcomes") {
                guard requests.count <= 100 else { throw SealedFailure.refused("bad_request") }
                let undecided: SealedAnswer = stand.revoked.contains("\(account)-\(device.first ?? 0)") ? .refused : .unknown
                return requests.map { asked in
                    let space = stand.spaces[asked.group]
                    guard let digest = asked.commit else { return space.map { $0.maker == account ? .accepted : .refused } ?? undecided }
                    guard let space, space.accounts.contains(account) else { return .gone }
                    guard let taken = space.entries.first(where: { $0.kind == "commit" && $0.epoch == asked.epoch + 1 }) else { return undecided }
                    return Data(SHA256.hash(data: taken.message)) == digest ? .accepted : .refused
                }
            }
        }
        func put(records: [KeyRecordPart], for key: Data) async throws -> [Int] {
            try await stand.request(name, "archive-put") {
                let size = records.reduce(0) { $0 + 300 + $1.bytes.count * 4 / 3 }
                guard !records.isEmpty, records.count <= 100, size < 32 * 1024 else { throw SealedStand.noConnection }
                let place = SealedStand.place(account, key)
                return try records.map { part in
                    let whole = part.start + part.bytes.count == part.size
                    guard (1...2).contains(part.kind), !part.bytes.isEmpty, part.start + part.bytes.count <= part.size, whole || part.bytes.count >= 4096 else {
                        throw SealedFailure.refused("bad_request")
                    }
                    if stand.archives[place]?.contains(where: { $0.record.digest == part.digest }) == true { return part.size }
                    let name = "\(name) \(place) \(part.digest.base64EncodedString())"
                    var upload = stand.arriving[name] ?? Upload(part: part)
                    guard part.start == upload.bytes.count else { return upload.bytes.count }
                    upload.bytes += part.bytes
                    stand.arriving[name] = upload
                    guard whole else { return upload.bytes.count }
                    stand.arriving[name] = nil
                    if stand.damages > 0 { stand.damages -= 1; return 0 }
                    let record = KeyRecord(kind: part.kind, name: part.name, sealed: upload.bytes)
                    guard record.digest == part.digest else { return 0 }
                    stand.archives[place, default: []].append((Int64(stand.next), record))
                    stand.next += 1
                    return part.size
                }
            }
        }
        func records(for key: Data, from place: KeyArchivePage.Place) async throws -> KeyArchivePage {
            try await stand.request(name, "archive") {
                var left = stand.archivePage, parts: [KeyRecordPart] = []
                for (number, record) in stand.archives[SealedStand.place(account, key)] ?? [] where number >= place.record && !stand.hides.contains(record.name) {
                    var start = number == place.record ? place.start : 0
                    guard start < record.sealed.count else { continue }
                    guard left > 0 else { return KeyArchivePage(parts: parts, next: .init(record: number, start: start)) }
                    let bytes = record.sealed.dropFirst(start).prefix(left)
                    parts.append(KeyRecordPart(record: number, kind: record.kind, name: record.name, digest: record.digest, size: record.sealed.count, start: start, bytes: Data(bytes)))
                    left -= bytes.count; start += bytes.count
                    if start < record.sealed.count { return KeyArchivePage(parts: parts, next: .init(record: number, start: start)) }
                }
                return KeyArchivePage(parts: parts, next: nil)
            }
        }

        func accountKey(_ account: String) async throws -> (version: UInt32, key: Data)? { stand.lock.withLock { stand.keys[account] } }
        func packages(of accounts: [String]) async throws -> [String: [Data]] {
            let others = stand.lock.withLock {
                stand.claims += 1
                return stand.devices.filter { accounts.contains($0.account) && $0.name != name }
            }
            let unfit = stand.lock.withLock { stand.unfit }
            return try Dictionary(grouping: others, by: \.account).mapValues { try $0.map { unfit.contains($0.account) ? Data([0]) : try $0.device.keyPackage(lastResort: false) } }
        }
        func notReady(_ accounts: [String]) async throws -> [String: GroupRefusal]? {
            stand.lock.withLock {
                stand.questions += 1
                return stand.unready?.filter { accounts.contains($0.key) }
            }
        }
    }
}


extension SealedStand {
    /// A person's device with its engine, registered with the stand's directory.
    func engine(_ account: String, _ number: UInt8, in dir: URL, keys: inout [String: AccountKey], storage: SealedChatsStorage = MemorySealedChatsStorage(),
                changes: SealedChanges? = nil, notices: SealedNoticeStore? = nil, version: UInt32 = 1, pace: SealedPace = .unlimited,
                clock: @escaping @Sendable () -> Date = { Date() }) throws -> SealedChats {
        // A later version: the person lost every device and made the account key anew — the old devices are gone.
        if version > 1 {
            keys[account] = nil
            lock.withLock { devices.removeAll { $0.account == account } }
        }
        let key = try keys[account] ?? AccountKey.generate()
        keys[account] = key
        let signer = try MlsSigner.generate()
        let cert = try key.issueCert(accountId: account, accountKeyVersion: version, deviceId: Data(repeating: number, count: 16),
                                     signatureKey: try signer.publicKey(), kind: .full, createdAt: 0)
        let made = try MlsDevice.create(path: dir.appendingPathComponent("\(account)-\(number).db").path, storageKey: Data(repeating: 0x5a, count: 32),
                                        signer: signer, cert: cert, serverKey: Data(repeating: 0x42, count: 32))
        let name = "\(account)-\(number)"
        let publicKey = try key.publicKey()
        lock.withLock {
            devices.append((name, account, made))
            self.keys[account] = (version, publicKey)
        }
        let link = link(name, account: account)
        return SealedChats(device: made, me: .init(account: account, key: publicKey, version: version), account: key, link: link, directory: link,
                           storage: storage, changes: changes, notices: notices, pace: pace, clock: clock)
    }

    /// The app of a device starts anew: the engine is gone with all it held in memory, its database and state are not.
    /// Whoever calls this has let go of the engine before.
    func restarted(_ account: String, _ number: UInt8, in dir: URL, keys: [String: AccountKey], storage: SealedChatsStorage, pace: SealedPace = .unlimited) throws -> SealedChats {
        let name = "\(account)-\(number)", key = try XCTUnwrap(keys[account])
        let device = try MlsDevice.open(path: dir.appendingPathComponent("\(name).db").path, storageKey: Data(repeating: 0x5a, count: 32))
        lock.withLock { if let index = devices.firstIndex(where: { $0.name == name }) { devices[index].device = device } }
        let link = link(name, account: account)
        return SealedChats(device: device, me: .init(account: account, key: try key.publicKey(), version: 1), account: key, link: link, directory: link, storage: storage, pace: pace)
    }

    /// A device of the account's next key, made beside the ones of now: the server knows nothing of it yet.
    func heir(_ account: String, _ number: UInt8, in dir: URL) throws -> KeyHeir {
        let key = try AccountKey.generate(), version = lock.withLock { (keys[account]?.version ?? 0) + 1 }
        return KeyHeir(device: try device(account, number, key, version, in: dir), account: key, accountID: account, version: version)
    }

    private func device(_ account: String, _ number: UInt8, _ key: AccountKey, _ version: UInt32, in dir: URL) throws -> MlsDevice {
        let signer = try MlsSigner.generate()
        let cert = try key.issueCert(accountId: account, accountKeyVersion: version, deviceId: Data(repeating: number, count: 16),
                                     signatureKey: try signer.publicKey(), kind: .full, createdAt: 0)
        return try MlsDevice.create(path: dir.appendingPathComponent("\(account)-\(number).db").path, storageKey: Data(repeating: 0x5a, count: 32),
                                    signer: signer, cert: cert, serverKey: Data(repeating: 0x42, count: 32))
    }

    /// The account's key is replaced: its earlier devices count no more, and `heir` is its only one.
    func replace(_ heir: KeyHeir, _ number: UInt8) throws {
        let key = try heir.key()
        lock.withLock {
            let earlier = devices.filter { $0.account == heir.accountID }.map(\.name)
            revoked.formUnion(earlier.filter { !late.contains($0) })
            devices.removeAll { $0.account == heir.accountID }
            devices.append(("\(heir.accountID)-\(number)", heir.accountID, heir.device))
            keys[heir.accountID] = (heir.version, key)
        }
    }

    /// Another device of the key `heir` has, confirmed by it.
    func confirmed(by heir: KeyHeir, _ number: UInt8, in dir: URL) throws -> KeyHeir {
        let made = KeyHeir(device: try device(heir.accountID, number, heir.account, heir.version, in: dir), account: heir.account, accountID: heir.accountID, version: heir.version)
        lock.withLock { devices.append(("\(heir.accountID)-\(number)", heir.accountID, made.device)) }
        return made
    }

    func engine(_ heir: KeyHeir, _ number: UInt8, storage: SealedChatsStorage = MemorySealedChatsStorage(), notices: SealedNoticeStore? = nil,
                pace: SealedPace = .unlimited, clock: @escaping @Sendable () -> Date = { Date() }) throws -> SealedChats {
        let link = link("\(heir.accountID)-\(number)", account: heir.accountID)
        return SealedChats(device: heir.device, me: .init(account: heir.accountID, key: try heir.key(), version: heir.version), account: heir.account, link: link,
                           directory: link, storage: storage, notices: notices, pace: pace, clock: clock)
    }

    /// Every device of the account is lost: the directory has none to add, and no one hands out keys for it.
    func lose(_ account: String) { lock.withLock { devices.removeAll { $0.account == account } } }
}


extension SealedChats {
    /// Opens a record as if the chat had never had another generation.
    func open(_ kind: RecordKindValue, conversation: Int64, group id: Data, peer: String?, entry: Data, author: String, recordedAt: UInt64, block: Data) async throws -> Opened {
        try await open(kind, conversation: conversation, group: id, peer: peer, entry: entry, author: author, recordedAt: recordedAt, block: block, at: .none)
    }
}

extension SealedChats {
    /// What libzeyt says of a group of an earlier ciphersuite to a device that comes into it anew.
    func refused(by id: Data) { foreign[id] = .Refused(reason: "a group info with an external key of the wrong length") }
}
