import CryptoKit
import Foundation
import ZeytCrypto

/// What it takes to read the groups of an earlier account key: the groups as libzeyt keeps them, and the copy keys of the earlier keys, which open the copies made after those groups were left.
struct KeyLegacy {
    var groups: [MlsPastGroup] = []
    var copyKeys: [MlsPastCopyKey] = []
    var isEmpty: Bool { groups.isEmpty && copyKeys.isEmpty }
}

/// A device of the newer account key, to which the earlier groups pass: the one made while the key is being replaced,
/// or this device after that.
struct KeyHeir: @unchecked Sendable {
    let device: MlsDevice
    let account: AccountKey
    let accountID: String
    let version: UInt32

    func key() throws -> Data { try account.publicKey() }

    private static func records(_ records: [KeyRecord], _ kind: UInt32, _ name: Data) -> [Data] {
        records.filter { $0.kind == kind && $0.name == name }.map(\.sealed)
    }

    /// What the archive, as it was read back, lacks of this: all the records of a group count together.
    func lacking(_ legacy: KeyLegacy, in records: [KeyRecord]) throws -> KeyLegacy {
        var lacking = KeyLegacy()
        let byName = Dictionary(grouping: records.filter { $0.kind == 1 }, by: \.name)
        for group in legacy.groups {
            let id = group.groupId()
            let kept = try mlsPastGroupFromArchive(device: device, account: account, groupId: id, records: (byName[id] ?? []).map(\.sealed)).group
            if kept.map({ group.isKeptBy(archive: $0) }) != true { lacking.groups.append(group) }
        }
        for key in legacy.copyKeys {
            let version = key.accountKeyVersion(), name = KeyRecord.copyKey(version, Data()).name
            let kept = try mlsPastCopyKeyFromArchive(device: device, account: account, accountKeyVersion: version, records: Self.records(records, 2, name))
            if kept.map({ key.isSame(other: $0) }) != true { lacking.copyKeys.append(key) }
        }
        return lacking
    }

    func sealed(_ legacy: KeyLegacy) throws -> [KeyRecord] {
        let address = try account.copyAddress(accountId: accountID, accountKeyVersion: version)
        return try legacy.copyKeys.map { .copyKey($0.accountKeyVersion(), try $0.seal(device: device, address: address)) }
            + legacy.groups.map { .group($0.groupId(), try $0.seal(device: device, address: address)) }
    }

    /// Into the device's own database. A key it had in the group itself stays whatever the archive says.
    func keep(_ legacy: KeyLegacy) throws {
        for key in legacy.copyKeys { try key.keep(device: device) }
        for group in legacy.groups { _ = try group.keep(device: device) }
    }
}

extension SealedChats {
    // MARK: The archive

    /// This device, as the one its earlier groups pass to.
    private func heir() -> KeyHeir? { account.map { KeyHeir(device: device, account: $0, accountID: me.account, version: me.version) } }

    func putRecords(_ records: [KeyRecord], for key: Data) async throws {
        var upload = KeyRecordUpload(records)
        while true {
            let parts = upload.next()
            guard !parts.isEmpty else { return }
            await paced()
            try upload.received(try await link.put(records: parts, for: key))
        }
    }

    /// All of the archive of `key`, whole, or an error.
    func readRecords(for key: Data) async throws -> [(number: Int64, record: KeyRecord)] {
        var download = KeyRecordDownload(), place: KeyArchivePage.Place? = .init(record: 0, start: 0)
        while let from = place {
            await paced()
            let page = try await link.records(for: key, from: from)
            for part in page.parts { try download.take(part) }
            // The server gets on with every answer, or this would never end.
            if let next = page.next, (next.record, next.start) <= (from.record, from.start) { throw SealedFailure.unavailable }
            place = page.next
        }
        guard download.isWhole else { throw SealedFailure.unavailable }
        return download.records
    }

    /// Puts into the archive what it lacks of `legacy`, reads it back and compares (steps 4
    /// and 9). Only once this returns may what was kept elsewhere go.
    func archive(_ legacy: KeyLegacy, for heir: KeyHeir) async throws {
        let key = try heir.key()
        let lacking = try heir.lacking(legacy, in: try await readRecords(for: key).map(\.record))
        if !lacking.isEmpty {
            try await putRecords(try heir.sealed(lacking), for: key)
            guard try heir.lacking(legacy, in: try await readRecords(for: key).map(\.record)).isEmpty else { throw SealedFailure.notKept }
        }
        try heir.keep(legacy)
    }

    /// Takes what is new in the archive, once a connection. What is new of a group counts only together with the rest
    /// of it, so all of the archive is read then.
    func takeArchive() async throws {
        guard archives, !archiveRead, me.version > 1, let account else { return }
        try await alone(Self.archiveTurn) {
            guard !archiveRead else { return }
            let pass = pass
            if try await !link.records(for: me.key, from: .init(record: (state.archived ?? 0) + 1, start: 0)).parts.isEmpty {
                let records = try await readRecords(for: me.key)
                for (name, all) in Dictionary(grouping: records.map(\.record).filter { $0.kind == 1 }, by: \.name) {
                    guard let found = try mlsPastGroupFromArchive(device: device, account: account, groupId: name, records: all.map(\.sealed)).group else { continue }
                    try take(found)
                }
                for (name, all) in Dictionary(grouping: records.map(\.record).filter { $0.kind == 2 && $0.name.count == 4 }, by: \.name) {
                    let version = name.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                    // Records that name different keys: there is no telling which one is right.
                    guard version > 0, version < me.version else { continue }
                    do {
                        try mlsPastCopyKeyFromArchive(device: device, account: account, accountKeyVersion: version, records: all.map(\.sealed))?.keep(device: device)
                    } catch GroupError.Mismatch { continue }
                }
                state.archived = max(state.archived ?? 0, records.last?.number ?? 0)
                storage.save(state)
            }
            if self.pass == pass { archiveRead = true }
        }
    }

    /// Adds to what this device keeps of a past group.
    private func take(_ group: MlsPastGroup) throws {
        let id = group.groupId()
        do { pasts[id] = try group.keep(device: device).group } catch GroupError.Mismatch { return }
        pastIDs = nil
        // A notification is opened with the keys of now only.
        noticed[id] = nil
        notices?.remove(group: id)
    }

    // MARK: Reading past groups

    func isPast(_ id: Data) -> Bool {
        if pastIDs == nil { pastIDs = (try? device.pastGroups()).map(Set.init) }
        return pastIDs?.contains(id) == true
    }

    /// Whether the group is of before this device's time: of an earlier account key, or, with the same key, one libzeyt
    /// lets this device into no more, as those of the ciphersuite before. This device
    /// reads it, if at all, and is not in it.
    func isEarlier(_ id: Data) async -> Bool {
        if here(id) { return false }
        if isPast(id) { return true }
        if me.version > 1 {
            try? await takeArchive()
            if isPast(id) { return true }
        }
        _ = try? await joined(id, reading: true)
        return foreign[id] != nil
    }

    private func past(_ id: Data) throws -> MlsPastGroup {
        if let group = pasts[id] { return group }
        let group = try mlsPastGroupLoad(device: device, groupId: id)
        pasts[id] = group
        return group
    }

    /// The version of a key a past group names as someone's, now or before.
    func pastVersion(of key: Data, in id: Data) -> UInt32? {
        guard let roster = try? past(id).roster() else { return nil }
        return roster.accounts.first { $0.accountKey == key }?.accountKeyVersion ?? roster.previousKeys.first { $0.accountKey == key }?.accountKeyVersion
    }

    /// Opens a record of a past group. Its author is checked by libzeyt as in any group, and here that it is of its
    /// group's time (`checked`).
    func readPast(_ id: Data, peer: String?, at place: SealedPlace, _ said: (author: String, at: UInt64)?,
                  _ open: (MlsPastGroup, MlsDevice) throws -> OpenedRecordValue) async throws -> Opened {
        func opened() throws -> Opened {
            let group = try past(id)
            let roster = try group.roster()
            // The chat first: a record of another one is not opened at all.
            try trustedPast(roster, peer: peer, signer: Data())
            let record = try open(group, device)
            try trustedPast(roster, peer: peer, signer: try deviceCertRead(cert: record.cert).accountKey)
            return try checked(record, id, at: place, said)
        }
        let since = followed[id, default: 0]
        do { return try opened() } catch GroupError.Mismatch {
            // A version made after this device's snapshot: from the person's copies, or from another device of this
            // account that brought its own.
            await quietly(id, unless: { followed[id, default: 0] != since }) {
                await alone(id) {
                    guard followed[id, default: 0] == since else { return }
                    defer { followed[id, default: 0] += 1 }
                    try? await readOn(id)
                }
            }
            return try opened()
        }
    }

    /// The versions made after the group was left, from the copies and then from the archive. Holds the group's turn.
    private func readOn(_ id: Data) async throws {
        try await readCopies(id)
        archiveRead = false
        try await takeArchive()
    }

    private func readCopies(_ id: Data) async throws {
        let keys = try device.pastCopyKeys()
        guard keeps, !keys.isEmpty else { return }
        let copies = try await allCopies(id).copies
        let before = try past(id)
        let group = keys.reduce(before) { group, key in group.withCopies(key: key, copies: copies).group ?? group }
        guard group.versions() != before.versions() else { return }
        try take(group)
        // For the account's other devices; without it they take it from the copies themselves.
        if let heir = heir() { try? await putRecords(try heir.sealed(KeyLegacy(groups: [try past(id)])), for: me.key) }
    }

    // MARK: Replacing the key

    /// Every group the account is in. One made meanwhile may be of an id already passed, so the list is read until
    /// nothing in it is new.
    func allGroups() async throws -> [SealedOwnedGroup] {
        var found: [Data: SealedOwnedGroup] = [:]
        for _ in 0..<10 {
            let before = found.count
            var after: Data?
            while true {
                await paced()
                let page = try await link.groups(after: after)
                for group in page.groups { found[group.group] = group }
                guard page.more, let last = page.groups.last?.group, last != after else { break }
                after = last
            }
            if found.count == before { return found.values.sorted { $0.group.lexicographicallyPrecedes($1.group) } }
        }
        throw SealedFailure.unavailable
    }

    /// How far something done for every chat or group has got.
    public struct Progress: Sendable, Equatable {
        public var done: Int
        public var total: Int
        /// Those of them that could not be done now.
        public var waiting: Int
        public init(done: Int, total: Int, waiting: Int = 0) { self.done = done; self.total = total; self.waiting = waiting }
    }

    /// Step 3: every group of the account is on this device and up to now. Throws what stopped it; what is done stays.
    /// Keys lost long ago stop nothing: they are not there now either.
    func gather(_ tell: @Sendable (Progress) -> Void = { _ in }) async throws {
        guard archives else { throw SealedFailure.unavailable }
        try await takeArchive()
        var ready: Set<Data> = []
        while true {
            let listed = try await allGroups().map(\.group)
            let left = listed.filter { !ready.contains($0) }
            tell(Progress(done: listed.count - left.count, total: listed.count))
            if left.isEmpty { return }
            for id in left {
                try Task.checkCancellation()
                await paced()
                try await bringUp(id)
                ready.insert(id)
                tell(Progress(done: ready.count, total: listed.count))
            }
        }
    }

    private func bringUp(_ id: Data) async throws {
        if await isEarlier(id) { return }
        _ = try await joined(id)
        try await alone(id) {
            let current = await follow(id)
            let group = try loaded(id)
            guard try current && group.unsentKind() == nil else { throw SealedFailure.unavailable }
            // This device came in by itself, and what the copies have was not read: this is no time to go on without it.
            if try group.ringVersion() == 0, found[id] == nil, keeps { throw SealedFailure.unavailable }
        }
    }

    /// What this device has of every group, its earlier ones too, and the account's copy keys up to the one of now.
    func legacy() async throws -> KeyLegacy {
        guard let account else { throw SealedFailure.unavailable }
        var legacy = KeyLegacy(copyKeys: try device.pastCopyKeys())
        legacy.copyKeys.append(try MlsPastCopyKey.of(account: account, accountId: me.account, accountKeyVersion: me.version))
        for id in try device.groups() {
            try await alone(id) {
                guard here(id) else { return }
                // Not while a change waits for its answer: whether its keys are the group's is not known.
                try await settle(id)
                if here(id) { legacy.groups.append(try loaded(id).past()) }
            }
        }
        for id in try device.pastGroups() { legacy.groups.append(try past(id)) }
        return legacy
    }

    /// Steps 3 and 4, and again right before the switch: all there is to read passes to `heir`, whose key need not be
    /// the account's yet.
    func pass(to heir: KeyHeir, _ tell: @Sendable (Progress) -> Void = { _ in }) async throws {
        try await gather(tell)
        try await archive(try await legacy(), for: heir)
    }

    /// Step 8, and the end of step 9 on the device that replaced the key: what an earlier device of this one had is in
    /// the archive, as it was read back, and in this device's database. False: not all of it yet, and nothing of the
    /// earlier device may go. What became of its unanswered requests is asked first: its session is this one's now, so
    /// it cannot repeat them.
    func inherit(from old: MlsDevice, id: Data, account earlier: AccountKey, version: UInt32) async throws -> Bool {
        guard archives, let heir = heir(), version < me.version else { throw SealedFailure.unavailable }
        try await takeArchive()
        var groups: [Data: MlsGroup] = [:], waiting: [(group: MlsGroup, kind: UnsentKindValue, request: SealedUnanswered)] = []
        for id in try old.groups() {
            let group = try mlsGroupLoad(device: old, groupId: id)
            groups[id] = group
            guard let unsent = try group.unsent() else { continue }
            let epoch = try group.epoch()
            let request = switch unsent.kind {
            case .create: SealedUnanswered(group: id, epoch: 0, commit: nil)
            // Its own way in has taken the group on to the epoch it leads to.
            case .join: SealedUnanswered(group: id, epoch: epoch - 1, commit: Data(SHA256.hash(data: unsent.outgoing.commit)))
            case .commit: SealedUnanswered(group: id, epoch: epoch, commit: Data(SHA256.hash(data: unsent.outgoing.commit)))
            }
            waiting.append((group, unsent.kind, request))
        }
        var decided = true
        for start in stride(from: 0, to: waiting.count, by: 100) {
            let part = waiting[start..<min(start + 100, waiting.count)]
            await paced()
            let outcomes = try await link.outcomes(device: id, of: part.map(\.request))
            guard outcomes.count == part.count else { throw SealedFailure.unavailable }
            for ((group, kind, request), outcome) in zip(part, outcomes) {
                switch (outcome, kind) {
                case (.accepted, .commit): try group.confirm()
                case (.accepted, _): try group.sent()
                case (.refused, .commit): try group.discard()
                case (.refused, _): try group.forget(); groups[request.group] = nil
                // Neither the group nor anything that was sealed in it is on the server: there is nothing to read.
                case (.gone, _): groups[request.group] = nil
                case (.unknown, _): groups[request.group] = nil; decided = false
                }
            }
        }
        var legacy = KeyLegacy(groups: try groups.values.map { try $0.past() }, copyKeys: try old.pastCopyKeys())
        for id in try old.pastGroups() { legacy.groups.append(try mlsPastGroupLoad(device: old, groupId: id)) }
        legacy.copyKeys.append(try MlsPastCopyKey.of(account: earlier, accountId: me.account, accountKeyVersion: version))
        try await archive(legacy, for: heir)
        pasts = [:]; pastIDs = nil
        for group in legacy.groups { noticed[group.groupId()] = nil; notices?.remove(group: group.groupId()) }
        return decided
    }

    // MARK: Moving the chats

    /// How many chats' people are asked about at once.
    private static let movedAtOnce = 50

    /// Step 7: every chat that still has a group of an earlier account key goes on in a new one, and only then this
    /// device reads the last versions of the earlier one: once the generation has begun, the server takes nothing more
    /// into it. The chat on the screen goes first. What the connection stopped goes on with the next one; a chat that
    /// cannot go on now (`waiting`) is tried again when it is opened.
    public func moveChats(_ tell: @escaping @Sendable (Progress) -> Void = { _ in }) async {
        guard archives, me.version > 1, state.moved != true else { return }
        let pass = pass
        try? await alone(Self.moveTurn) {
            guard self.pass == pass, state.moved != true else { return }
            try await takeArchive()
            let chats = try await allGroups().filter { $0.newest && $0.conversation != nil }
            var left = chats.filter { isPast($0.group) }, waiting = 0
            // «Заметки» first: the drafts of all the other chats are sealed with their group.
            left.sort { $0.purpose == "self" && $1.purpose != "self" }
            tell(Progress(done: chats.count - left.count, total: chats.count))
            while !left.isEmpty {
                if let seen = left.firstIndex(where: { connection.looks(at: $0.group) }) { left.insert(left.remove(at: seen), at: 0) }
                let batch = Array(left.prefix(Self.movedAtOnce))
                left.removeFirst(batch.count)
                let people = Set(batch.compactMap { try? self.other(in: $0.group) }).sorted()
                let packages = people.isEmpty ? [:] : try await directory.packages(of: people)
                if keeps { await paced(); addressesRead = try await link.addresses(of: people + [me.account]) }
                defer { addressesRead = [:] }
                var todo = batch
                while !todo.isEmpty {
                    let next = todo.remove(at: todo.firstIndex { connection.looks(at: $0.group) } ?? 0)
                    guard self.pass == pass else { return }
                    if !connection.looks(at: next.group) { await paced() }
                    do { try await move(next, packages) } catch let error where Self.passes(error) { throw error } catch { waiting += 1 }
                    tell(Progress(done: chats.count - left.count - todo.count - waiting, total: chats.count, waiting: waiting))
                }
            }
            guard self.pass == pass else { return }
            state.moved = true
            storage.save(state)
        }
    }

    /// Every chat of the account's earlier keys was gone through (`moveChats`).
    var hasMoved: Bool { state.moved == true }

    /// The other person of a past personal chat; nil in «Заметки».
    private func other(in id: Data) throws -> String? {
        let roster = try past(id).roster()
        return roster.purpose == .own ? nil : roster.accounts.first { $0.accountId != me.account }?.accountId
    }

    private func move(_ chat: SealedOwnedGroup, _ packages: [String: [Data]]) async throws {
        guard let conversation = chat.conversation else { return }
        let peer = try other(in: chat.group)
        _ = try await alone(Data(("chat " + conversation).utf8)) { try await begin(conversation, peer, packages: peer.map { packages[$0] ?? [] }) }
        // The chat goes on already; what this fails to read is read with the first record that needs it.
        try? await alone(chat.group) { try await readCopies(chat.group) }
    }

    /// Whether the connection or the server failed, which says nothing of the chat.
    private static func passes(_ error: Error) -> Bool {
        switch error {
        case is SealedFailure, is GroupError: return error as? SealedFailure == .unavailable
        case let error as ChatError: return !(400..<500).contains(error.code) || error.code == 429 || error.reason == "device_unconfirmed"
        case let error as ApiError: return !(400..<500).contains(error.status) || error.status == 429
        default: return true
        }
    }

    /// The group to write a record of the chat into: its next one, if this device cannot come into the one the app
    /// knows (`isEarlier`), or has «Заметки» without all of their keys and nobody else to get them from (`lacksKeys`).
    /// The server then names it too. In a protected group chat only its people let a device in.
    public func writable(_ id: Data, conversation: String, peer: String?) async throws -> Data {
        // Another device of the account began the notes anew: the drafts and names go with them.
        if peer == nil, own != id { own = nil }
        if let next = await goOn(from: id, conversation, peer) { return next }
        if here(id) {
            guard peer == nil, await lacksKeys(id) else { return id }
        } else {
            guard me.version > 1 || peer != Self.groupChat, await isEarlier(id) else { return id }
        }
        return try await protect(conversation: conversation, peer: peer)
    }
}
