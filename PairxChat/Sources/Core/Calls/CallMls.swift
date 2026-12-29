import Foundation

// One MLS group per call: the post-quantum keys of a call whose devices all take it, beside the
// pairwise exchange (CallCrypto) that rooms with earlier builds keep.

/// Where the frame keys of a call come from now.
public enum CallKeyMode: String, Equatable, Sendable {
    /// X25519 in the room's attributes: someone in the room has an earlier build.
    case pairwise
    /// The call's MLS group: everyone in the room says `call.mls`.
    case mls
}

/// The keys of a call on this device: the pairwise exchange or the call's MLS group. `CallStore` runs the
/// pairwise one always — rooms with earlier builds and the way back to it need it — and the MLS one where the server and the
/// app take MLS calls; which of them keys the media is `CallStore.keyMode`.
@MainActor protocol CallKeying: AnyObject {
    /// The room is joined as `join.identity`: the keys this device comes with.
    func start(join: CallJoin)
    /// What someone in the room published (`CallKeyAttributes`).
    func handle(attributes: [String: String], from identity: String)
    /// An event of the call's MLS group (`mls_*`).
    func handle(frame: CallMlsEvent)
    /// Someone came or went: whoever left must not follow the call, whoever came must not read back.
    func rotate()
    /// The four emoji to compare; empty until there is something to compare.
    var emoji: [String] { get }
}

/// What `call_join` adds for a device that said `call_mls`: the server's key as the group's external
/// sender, whether the group exists already, and its generation.
public struct CallMlsJoin: Codable, Equatable, Sendable {
    public var external_sender: Data
    public var group: Bool?
    /// The group's generation after a reset (3.8); absent — the first.
    public var generation: UInt32?
    public init(external_sender: Data, group: Bool? = nil, generation: UInt32? = nil) {
        self.external_sender = external_sender; self.group = group; self.generation = generation
    }
}

/// An event of a call's MLS group, to the device it is for.
public struct CallMlsEvent: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case proposals = "mls_proposals"
        case commit = "mls_commit"
        case welcome = "mls_welcome"
        case switchEpoch = "mls_switch"
        case reset = "mls_reset"
    }
    public var kind: Kind
    public var callID: String
    public var generation: UInt32
    public var epoch: UInt64
    public var proposals: [Data]
    public var commit: Data?
    public var welcome: Data?
    public var ratchetTree: Data?
    /// Fields that came without their bytes, too big for one event: `commit`, `welcome`,
    /// `ratchet_tree` or `proposals` → where to read them with `call_mls_part`.
    public var blobs: [String: CallMlsBlob]

    public init(kind: Kind, callID: String, generation: UInt32, epoch: UInt64 = 0, proposals: [Data] = [], commit: Data? = nil,
                welcome: Data? = nil, ratchetTree: Data? = nil, blobs: [String: CallMlsBlob] = [:]) {
        self.kind = kind; self.callID = callID; self.generation = generation; self.epoch = epoch; self.proposals = proposals
        self.commit = commit; self.welcome = welcome; self.ratchetTree = ratchetTree; self.blobs = blobs
    }

    static let blobFields = ["commit", "welcome", "ratchet_tree", "proposals"]

    /// The event with a field read in full: `proposals` as «length (4 bytes, big-endian) ‖ proposal», one after another.
    func filling(_ field: String, with data: Data) -> CallMlsEvent? {
        var event = self
        event.blobs[field] = nil
        switch field {
        case "commit": event.commit = data
        case "welcome": event.welcome = data
        case "ratchet_tree": event.ratchetTree = data
        case "proposals":
            var list: [Data] = [], at = data.startIndex
            while at < data.endIndex {
                guard data.endIndex - at >= 4 else { return nil }
                let length = data[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
                at += 4
                guard length > 0, data.endIndex - at >= length else { return nil }
                list.append(Data(data[at..<at + length]))
                at += length
            }
            event.proposals = list
        default: return nil
        }
        return event
    }

    /// The event as the gateway's JSON has it: bytes in base64, 64-bit numbers as strings or numbers.
    public static func parse(_ value: [String: Any]) -> CallMlsEvent? {
        guard let name = value["event"] as? String, let kind = Kind(rawValue: name), let call = value["call_id"] as? String, !call.isEmpty else { return nil }
        func number(_ key: String) -> UInt64? {
            if let text = value[key] as? String { return UInt64(text) }
            return (value[key] as? NSNumber)?.uint64Value
        }
        func bytes(_ key: String) -> Data? { (value[key] as? String).flatMap { $0.isEmpty ? nil : Data(base64Encoded: $0) } }
        let generation = number("generation") ?? 0
        guard generation <= UInt64(UInt32.max) else { return nil }
        let proposals = (value["proposals"] as? [Any])?.compactMap { ($0 as? String).flatMap { Data(base64Encoded: $0) } } ?? []
        var blobs: [String: CallMlsBlob] = [:]
        for field in blobFields {
            guard let blob = value["\(field)_blob"] as? [String: Any] else { continue }
            let size = (blob["size"] as? String).flatMap { Int($0) } ?? (blob["size"] as? NSNumber)?.intValue
            guard let id = blob["id"] as? String, !id.isEmpty, let size, size > 0, size <= 8 << 20 else { return nil }
            blobs[field] = CallMlsBlob(id: id, size: size)
        }
        let event = CallMlsEvent(kind: kind, callID: call, generation: UInt32(generation), epoch: number("epoch") ?? 0, proposals: proposals,
                                 commit: bytes("commit"), welcome: bytes("welcome"), ratchetTree: bytes("ratchet_tree"), blobs: blobs)
        func has(_ field: String, _ value: Bool) -> Bool { value || blobs[field] != nil }
        switch kind {
        case .commit: return has("commit", event.commit != nil) ? event : nil
        case .welcome: return has("welcome", event.welcome != nil) && has("ratchet_tree", event.ratchetTree != nil) ? event : nil
        case .proposals: return has("proposals", !event.proposals.isEmpty) ? event : nil
        case .switchEpoch, .reset: return event
        }
    }
}

/// `call_mls_key_package`'s answer: whether this device is to create the group, and the server's generation.
public struct CallMlsCreate: Decodable, Equatable, Sendable {
    public var create: Bool
    public var generation: UInt32
    /// The request was of a generation gone by: start again with `generation`.
    public var stale: Bool
    public init(create: Bool, generation: UInt32, stale: Bool = false) { self.create = create; self.generation = generation; self.stale = stale }
    enum CodingKeys: CodingKey { case create, generation, stale }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        create = (try? values.decode(Bool.self, forKey: .create)) ?? false
        generation = (try? values.decode(UInt32.self, forKey: .generation)) ?? 0
        stale = (try? values.decode(Bool.self, forKey: .stale)) ?? false
    }
}

/// A field of an event to read in parts (`call_mls_part`).
public struct CallMlsBlob: Equatable, Sendable {
    public var id: String
    public var size: Int
    public init(id: String, size: Int) { self.id = id; self.size = size }
}

/// Who a device lets into the call's group: anyone the server let into the room, or these people.
public enum CallAdmission: Equatable, Sendable {
    case room
    case people([String])
}

public struct CallMlsCommit: Equatable, Sendable {
    public var commit: Data
    public var welcome: Data?
    public init(commit: Data, welcome: Data?) { self.commit = commit; self.welcome = welcome }
}

public struct CallMlsApplied: Equatable, Sendable {
    public var epoch: UInt64
    public var added: [String]
    public var removed: [String]
    public init(epoch: UInt64, added: [String], removed: [String]) { self.epoch = epoch; self.added = added; self.removed = removed }
}

public enum CallMlsError: Error, Equatable, Sendable {
    /// A commit added someone this device does not let in.
    case notAdmitted
    /// The server took another commit for this epoch (`stale_epoch`).
    case staleEpoch
    /// No MLS calls here: the server or the app does not take them.
    case unavailable
    case failed(String)
}

/// One device in one call's MLS group: `CallGroup` of `zeyt-calls::mls` through ZeytCrypto, or a fake in tests.
/// State is in memory only; one object per call and generation.
@MainActor public protocol CallMlsGroup: AnyObject {
    /// The one key package of this device for the call; the same each time.
    func keyPackage() throws -> Data
    /// Epoch 0 with this device as the only leaf; its GroupInfo for the server.
    func create() throws -> Data
    func join(welcome: Data, ratchetTree: Data) throws -> UInt64
    /// A commit of every proposal of the epoch this device lets through; nil when none is left.
    func commit(epoch: UInt64, proposals: [Data], admission: CallAdmission) throws -> CallMlsCommit?
    /// A newcomer's update of its own path, with the epoch's waiting proposals (4a).
    func update(epoch: UInt64, proposals: [Data], admission: CallAdmission) throws -> CallMlsCommit
    /// My commit was not taken (`stale_epoch`).
    func discard()
    /// A commit the server took, mine or someone else's. Throws `CallMlsError.notAdmitted` without moving the epoch.
    func apply(epoch: UInt64, commit: Data, admission: CallAdmission) throws -> CallMlsApplied
    var epoch: UInt64 { get }
    /// Identities of every leaf.
    var members: [String] { get }
    /// The key of `identity`'s frames in the current epoch.
    func frameKey(identity: String) throws -> Data
    /// epoch % 16.
    var keyIndex: UInt32 { get }
    var emoji: [String] { get }
    /// The list of a call people were added to as the group's message (`call.mls.m`).
    func sealRoster(version: UInt32, users: [String]) throws -> Data
    /// A member's list: who sent it, its number, its people. Opens for the current epoch and the two before it.
    func openRoster(_ message: Data) throws -> (sender: String, version: UInt32, users: [String])
}

/// Makes the group object of a call: call, generation, this device's identity, the server's external sender key.
public typealias CallMlsGroupMaker = @MainActor (_ callID: String, _ generation: UInt32, _ identity: String, _ externalSender: Data) throws -> CallMlsGroup

/// What the MLS keys need of the call they are for (`CallStore`).
@MainActor protocol CallMlsHost: AnyObject {
    var mlsService: CallService { get }
    /// Who is let into the group now, for commits.
    var mlsAdmission: CallAdmission { get }
    /// Who a welcome may show in the group: a newcomer to a call people were added to takes the group as it is (5).
    var mlsWelcomeAdmission: CallAdmission { get }
    /// Membership or keys changed: the media takes the keys of now.
    func mlsChanged()
    /// The group took someone this device does not let in: the call cannot stay protected.
    func mlsRefused()
    /// A new epoch of mine (welcomed, created, applied): what I publish sealed for it goes out again (5).
    func mlsEpoch()
    /// Welcomed into the group: in a call people were added to, its people are mine to admit as they are (5).
    func mlsWelcomed(_ members: [String])
    func mlsTrace(_ line: String)
}

/// The call's MLS group on this device: key package, creation or welcome, commits of the server's proposals,
/// moving to a new epoch (receiving at once, sending on `mls_switch`), reset. Events are taken one at a time, in the order they
/// came: one whose fields come in parts waits for them, and those after it wait for it.
@MainActor final class MlsKeying: CallKeying {
    private unowned let host: CallMlsHost
    private let make: CallMlsGroupMaker
    let callID: String
    private(set) var identity = ""
    private var externalSender = Data()
    private(set) var generation: UInt32 = 0
    private(set) var group: CallMlsGroup?
    /// In the group: created it or was welcomed, and not removed since.
    private(set) var member = false
    /// The key my own frames go with: of the epoch I was told to send with, not yet of a newer one (3.7).
    private(set) var sending: (key: Data, index: Int, epoch: UInt64)?
    /// Others' keys the media takes now (3.7): a newcomer's at once, those of who was there already only on `mls_switch`,
    /// together with my own — the Swift SDK's receiver replaces the one key of a sender, so earlier would lose their frames.
    private var receiving: [String: (key: Data, index: Int)] = [:]
    /// My commit of an epoch, kept until the epoch's `mls_commit` says whose was taken (3.9).
    private var pending: (epoch: UInt64, commit: Data)?
    /// The latest proposals of an epoch: a newcomer's update carries them (4a).
    private var proposals: (epoch: UInt64, list: [Data])?
    private var updating: Task<Void, Never>?
    /// A newcomer to a group of more than this many devices updates its path (4a), after a random wait in `updateDelay`.
    var updateOver = 8
    var updateDelay: ClosedRange<TimeInterval> = 0...1
    /// An update that lost its epoch to someone else's commit is made again in the next one after a wait in `updateRetry`,
    /// until `updateWindow` after the welcome (the server takes it for 30 s).
    var updateRetry: ClosedRange<TimeInterval> = 0...0.3
    var updateWindow: TimeInterval = 25
    /// Until when my path still waits for its update, and the update of mine in flight.
    private var updateDue: Date?
    private var updateSent: Data?
    private var joining: Task<Void, Never>?
    private var committing: Task<Void, Never>?
    private var stopped = false
    private var queue: [CallMlsEvent] = []
    private var draining: Task<Void, Never>?
    /// The epoch whose commit of mine came back `stale_epoch`: the taken one must come within `staleWait` (3.8).
    private var lateFor: UInt64?
    private var lateTimer: Task<Void, Never>?
    private var lastFailed: Date?
    /// A random wait before committing proposals, so that usually one device commits (3.4).
    var commitDelay: ClosedRange<TimeInterval> = 0...0.15
    var staleWait: TimeInterval = 5
    /// `call_mls_failed` at most this often (4).
    var failedInterval: TimeInterval = 5

    init(host: CallMlsHost, callID: String, make: @escaping CallMlsGroupMaker) {
        self.host = host; self.callID = callID; self.make = make
    }

    var emoji: [String] { member ? group?.emoji ?? [] : [] }
    var epoch: UInt64? { member ? group?.epoch : nil }

    func start(join: CallJoin) {
        guard let info = join.mls, !stopped else { return }
        identity = join.identity
        externalSender = info.external_sender
        generation = info.generation ?? 0
        restart()
    }

    /// The server drives the group's changes: a room that changed brings its proposals.
    func rotate() {}

    func handle(attributes: [String: String], from identity: String) {}

    func stop() {
        stopped = true
        joining?.cancel(); committing?.cancel(); draining?.cancel(); lateTimer?.cancel(); updating?.cancel()
        queue.removeAll()
        group = nil; member = false; sending = nil; receiving = [:]; pending = nil
    }

    /// The key of `identity`'s frames from the group now: mine as I was told to send, others' of the current epoch.
    func key(for identity: String) -> (key: Data, index: Int)? {
        guard member, let group else { return nil }
        if identity == self.identity { return sending.map { ($0.key, $0.index) } }
        guard group.members.contains(identity) else { return nil }
        return receiving[identity]
    }

    /// Every member's key of the current epoch.
    private func receiveAll(_ group: CallMlsGroup) {
        receiving = [:]
        receiveNew(group)
    }

    /// Keys of members I hold none of yet; those who left are dropped.
    private func receiveNew(_ group: CallMlsGroup) {
        let members = Set(group.members)
        receiving = receiving.filter { members.contains($0.key) }
        for member in members where member != identity && receiving[member] == nil {
            if let key = try? group.frameKey(identity: member) { receiving[member] = (key, Int(group.keyIndex)) }
        }
    }

    /// Everyone of `identities` is a member of the group, no invisible phantom leaves exist outside the visible room,
    /// and my frames go with its key.
    func covers(_ identities: [String]) -> Bool {
        guard member, sending != nil, let group else { return false }
        let visible = Set(identities).union([identity])
        let members = group.members
        guard members.allSatisfy({ visible.contains($0) }) else { return false }
        return identities.allSatisfy { receiving[$0] != nil }
    }

    func sealRoster(version: Int, users: [String]) -> Data? {
        guard member, let group, version > 0, version <= Int(UInt32.max) else { return nil }
        return try? group.sealRoster(version: UInt32(version), users: users)
    }

    func openRoster(_ message: Data) -> (sender: String, version: Int, users: [String])? {
        guard member, let group, let opened = try? group.openRoster(message) else { return nil }
        return (opened.sender, Int(opened.version), opened.users)
    }

    func handle(frame event: CallMlsEvent) {
        guard event.callID == callID, !stopped, !identity.isEmpty else { return }
        if queue.isEmpty, draining == nil, event.blobs.isEmpty { take(event); return }
        queue.append(event)
        drain()
    }

    private func drain() {
        guard draining == nil else { return }
        let service = host.mlsService, callID = callID
        draining = Task { [weak self] in
            while let self, !Task.isCancelled, !self.queue.isEmpty {
                var event = self.queue.removeFirst()
                // Parts are read only while the event is still of this generation: a reset makes them worthless.
                for (field, blob) in event.blobs.sorted(by: { $0.key < $1.key }) {
                    guard event.generation == self.generation else { break }
                    do {
                        var data = Data()
                        while data.count < blob.size {
                            let part = try await service.mlsPart(call: callID, blob: blob.id, offset: data.count)
                            guard !part.isEmpty, data.count + part.count <= blob.size else { throw CallMlsError.failed("part") }
                            data.append(part)
                        }
                        guard let filled = event.filling(field, with: data) else { throw CallMlsError.failed("parts") }
                        event = filled
                    } catch {
                        self.host.mlsTrace("MLS: part of \(field) not read: \(error)")
                        break
                    }
                }
                guard !Task.isCancelled, !self.stopped else { return }
                if event.blobs.isEmpty { self.take(event) } else if event.kind != .proposals { self.failed() }
            }
            self?.draining = nil
        }
    }

    private func take(_ event: CallMlsEvent) {
        if event.kind == .reset {
            guard event.generation != generation || group != nil else { return }
            host.mlsTrace("MLS: reset, generation \(event.generation)")
            generation = event.generation
            restart()
            host.mlsChanged()
            return
        }
        guard event.generation == generation, let group else { return }
        switch event.kind {
        case .welcome:
            guard !member, let welcome = event.welcome, let tree = event.ratchetTree else { return }
            do {
                let epoch = try group.join(welcome: welcome, ratchetTree: tree)
                // The group I came into holds only those I let in, and at most one leaf per person in personal/party calls.
                if case .people(let people) = host.mlsWelcomeAdmission {
                    let users = group.members.map(CallParticipant.user(of:))
                    if users.contains(where: { !people.contains($0) }) || Set(users).count != users.count {
                        host.mlsTrace("MLS: the group holds someone not let in or a duplicate user leaf")
                        host.mlsRefused()
                        return
                    }
                }
                member = true
                host.mlsWelcomed(group.members)
                // A newcomer has no earlier epoch: it sends and receives with this one at once.
                setSending(group)
                receiveAll(group)
                host.mlsTrace("MLS: welcomed, epoch \(epoch)")
                host.mlsEpoch()
                host.mlsChanged()
                ready(epoch)
                if group.members.count > updateOver {
                    updateDue = Date().addingTimeInterval(updateWindow)
                    updateSoon(group, epoch: epoch, wait: updateDelay)
                }
            } catch {
                host.mlsTrace("MLS: welcome did not open: \(error)")
                failed()
            }
        case .proposals:
            // The latest event of an epoch has every proposal of the ones before it.
            guard member, event.epoch == group.epoch else { return }
            proposals = (event.epoch, event.proposals)
            commitSoon(group, epoch: event.epoch, proposals: event.proposals)
        case .commit:
            guard member, event.epoch == group.epoch, let commit = event.commit else { return }
            // Mine is kept until now: taken — applying it merges it; someone else's — mine goes first (3.9).
            if let mine = pending, mine.epoch == event.epoch, mine.commit != commit { group.discard() }
            // My update taken: my path is fresh.
            if let sent = updateSent, sent == commit { updateDue = nil }
            updateSent = nil
            pending = nil
            if lateFor == event.epoch { lateFor = nil; lateTimer?.cancel() }
            do {
                let applied = try group.apply(epoch: event.epoch, commit: commit, admission: host.mlsAdmission)
                committing?.cancel()
                committing = nil
                // An update made for the epoch gone is of no use: it is made again for the new one below, while it is due.
                updating?.cancel()
                updating = nil
                host.mlsTrace("MLS: epoch \(applied.epoch), +\(applied.added.count) −\(applied.removed.count)")
                if !group.members.contains(identity) {
                    // Removed: no key of the new epoch is mine.
                    member = false
                    sending = nil
                    receiving = [:]
                    host.mlsTrace("MLS: removed from the group")
                    host.mlsChanged()
                    // Still in the room: the server takes a new key package and adds this device again (4).
                    restart()
                    return
                }
                // A newcomer's key is taken at once; the others' and mine wait for `mls_switch` (3.7).
                receiveNew(group)
                host.mlsEpoch()
                host.mlsChanged()
                ready(applied.epoch)
                // 4a: someone else's commit took the epoch my update was for — again in this one, while the server takes it.
                if let due = updateDue {
                    if Date() < due { updateSoon(group, epoch: applied.epoch, wait: updateRetry) } else { updateDue = nil }
                }
            } catch CallMlsError.notAdmitted {
                host.mlsTrace("MLS: a commit added someone not let in")
                host.mlsRefused()
            } catch {
                // The server resets a group a device cannot follow (3.8).
                host.mlsTrace("MLS: commit not applied: \(error)")
                failed()
            }
        case .switchEpoch:
            guard member, event.epoch == group.epoch, sending?.epoch != event.epoch else { return }
            setSending(group)
            receiveAll(group)
            host.mlsTrace("MLS: sending with epoch \(event.epoch)")
            host.mlsChanged()
        case .reset:
            break
        }
    }

    private func setSending(_ group: CallMlsGroup) {
        guard let key = try? group.frameKey(identity: identity) else { return }
        sending = (key, Int(group.keyIndex), group.epoch)
    }

    /// Steps 1–2 of: a key package, and the group made here if the server has none yet.
    private func restart() {
        joining?.cancel(); committing?.cancel(); lateTimer?.cancel(); updating?.cancel()
        lateFor = nil
        proposals = nil
        updateDue = nil
        updateSent = nil
        group = nil; member = false; sending = nil; receiving = [:]; pending = nil
        let made: CallMlsGroup
        let keyPackage: Data
        do {
            made = try make(callID, generation, identity, externalSender)
            keyPackage = try made.keyPackage()
        } catch {
            host.mlsTrace("MLS: no group: \(error)")
            return
        }
        group = made
        let callID = callID, generation = generation, service = host.mlsService
        joining = Task { [weak self] in
            do {
                let answer = try await service.mlsKeyPackage(call: callID, generation: generation, keyPackage: keyPackage)
                guard let self, !Task.isCancelled, self.group === made else { return }
                // The server is in another generation (a reset this device missed): the group is made for that one.
                if answer.stale || answer.generation > generation {
                    self.host.mlsTrace("MLS: generation \(answer.generation) on the server")
                    self.generation = answer.generation
                    self.restart()
                    return
                }
                guard answer.create else { self.host.mlsTrace("MLS: waiting for a welcome"); return }
                let info = try made.create()
                self.member = true
                self.setSending(made)
                self.receiveAll(made)
                self.host.mlsTrace("MLS: group created here")
                _ = try await service.mlsGroup(call: callID, generation: generation, groupInfo: info)
                guard !Task.isCancelled, self.group === made else { return }
                self.host.mlsEpoch()
                self.host.mlsChanged()
            } catch {
                guard let self, self.group === made else { return }
                self.host.mlsTrace("MLS: joining failed: \(error)")
                if Self.reason(error) == "too_many_resets" { self.host.mlsRefused(); return }
                if self.member, made.epoch == 0 { self.member = false; self.sending = nil; self.host.mlsChanged() }
            }
        }
    }

    /// Commits the epoch's proposals after a random wait, unless someone else's commit came first (3.4).
    private func commitSoon(_ group: CallMlsGroup, epoch: UInt64, proposals: [Data]) {
        committing?.cancel()
        let wait = commitDelay.upperBound > 0 ? Double.random(in: commitDelay) : 0
        let callID = callID, generation = generation, service = host.mlsService
        committing = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard let self, !Task.isCancelled, self.group === group, self.member, group.epoch == epoch,
                  self.pending?.epoch != epoch else { return }
            let commit: CallMlsCommit?
            do { commit = try group.commit(epoch: epoch, proposals: proposals, admission: self.host.mlsAdmission) } catch {
                self.host.mlsTrace("MLS: no commit made: \(error)")
                return
            }
            guard let commit else { return }
            // Whatever the answer, the epoch's `mls_commit` says whose commit was taken; it must come within `staleWait` (3.9).
            self.pending = (epoch, commit.commit)
            self.awaitTaken(epoch)
            do {
                _ = try await service.mlsCommit(call: callID, generation: generation, epoch: epoch, commit: commit.commit, welcome: commit.welcome)
            } catch {
                self.refusedCommit(error, group: group, epoch: epoch)
            }
        }
    }

    /// 4a: a newcomer to a big group commits an update of its path after a random wait, with the epoch's proposals; then as any
    /// commit of mine (3.9).
    private func updateSoon(_ group: CallMlsGroup, epoch: UInt64, wait range: ClosedRange<TimeInterval>) {
        updating?.cancel()
        let wait = range.upperBound > 0 ? Double.random(in: range) : 0
        let callID = callID, generation = generation, service = host.mlsService
        updating = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            // A commit of mine still without answer or event: nothing new until it settles (3.9); the next epoch tries again.
            guard let self, !Task.isCancelled, self.group === group, self.member, group.epoch == epoch, self.pending == nil,
                  let due = self.updateDue, Date() < due else { return }
            self.committing?.cancel()
            let waiting = self.proposals?.epoch == epoch ? self.proposals?.list ?? [] : []
            let commit: CallMlsCommit
            do { commit = try group.update(epoch: epoch, proposals: waiting, admission: self.host.mlsAdmission) } catch {
                self.host.mlsTrace("MLS: no update made: \(error)")
                return
            }
            self.pending = (epoch, commit.commit)
            self.updateSent = commit.commit
            self.awaitTaken(epoch)
            self.host.mlsTrace("MLS: updating my path")
            do {
                _ = try await service.mlsCommit(call: callID, generation: generation, epoch: epoch, commit: commit.commit, welcome: commit.welcome)
            } catch {
                self.refusedCommit(error, group: group, epoch: epoch)
            }
        }
    }

    /// What a commit of mine was refused with. `stale_proposals`: built before a new Remove of the same epoch — mine is dropped and
    /// the epoch's latest proposals are committed. `stale_epoch` or no answer: mine stays until the epoch's `mls_commit` (3.9).
    private func refusedCommit(_ error: Error, group: CallMlsGroup, epoch: UInt64) {
        switch Self.reason(error) {
        case "stale_proposals":
            guard self.group === group, group.epoch == epoch, pending?.epoch == epoch else { return }
            host.mlsTrace("MLS: commit before a new proposal (stale_proposals)")
            group.discard()
            pending = nil
            lateFor = nil
            lateTimer?.cancel()
            if let latest = proposals, latest.epoch == epoch { commitSoon(group, epoch: epoch, proposals: latest.list) }
        case "too_many_resets":
            host.mlsRefused()
        default:
            host.mlsTrace(Self.stale(error) ? "MLS: commit late (stale_epoch)" : "MLS: commit not answered: \(error)")
        }
    }

    private func awaitTaken(_ epoch: UInt64) {
        lateFor = epoch
        lateTimer?.cancel()
        let wait = staleWait
        lateTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard let self, !Task.isCancelled, self.lateFor == epoch, self.group?.epoch == epoch else { return }
            self.lateFor = nil
            self.host.mlsTrace("MLS: no commit of epoch \(epoch) came")
            self.failed()
        }
    }

    /// The group here cannot go on: the server resets it for everyone (3.8), at most once per `failedInterval`.
    private func failed() {
        if let last = lastFailed, Date().timeIntervalSince(last) < failedInterval { return }
        lastFailed = Date()
        let callID = callID, generation = generation, service = host.mlsService
        Task { [weak self] in
            do { try await service.mlsFailed(call: callID, generation: generation) } catch {
                // The server reset this call too often: it cannot be kept protected (4).
                if Self.reason(error) == "too_many_resets" { self?.host.mlsRefused() }
            }
        }
    }

    private func ready(_ epoch: UInt64) {
        let callID = callID, generation = generation, service = host.mlsService
        Task { try? await service.mlsReady(call: callID, generation: generation, epoch: epoch) }
    }

    static func reason(_ error: Error) -> String? {
        if case .server(_, _, let reason) = error as? ChatError { return reason }
        return nil
    }

    static func stale(_ error: Error) -> Bool {
        if let error = error as? CallMlsError { return error == .staleEpoch }
        if let error = error as? ChatError, case .server(_, _, let reason) = error { return reason == "stale_epoch" }
        return false
    }
}
