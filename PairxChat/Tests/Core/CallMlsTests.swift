import XCTest
import CryptoKit
import ZeytCrypto
@testable import PairxChatCore

// MLS calls on a fake group and a fake server: several real `CallStore`s in one media room in
// memory, the server's ordering of epochs, proposals, welcomes, `ready` and `mls_switch` played by `MlsHub`.

/// A media room in memory, as LiveKit tells each device who comes, goes and what each publishes.
@MainActor private final class MlsRoom {
    private(set) var order: [String] = []
    private var devices: [String: MlsMedia] = [:]
    private(set) var published: [String: [String: String]] = [:]
    /// Identities whose `call.mls` the media server hides from everyone else: a downgrade.
    var hidesMls: Set<String> = []

    private func seen(_ identity: String) -> [String: String] {
        var values = published[identity] ?? [:]
        if hidesMls.contains(identity) { values[CallKeyAttributes.mls] = nil }
        return values
    }

    func enter(_ device: MlsMedia) {
        let identity = device.identity
        for other in order {
            devices[other]?.onEvent?(.joined(identity: identity, attributes: [:]))
            device.onEvent?(.joined(identity: other, attributes: seen(other)))
        }
        order.append(identity)
        devices[identity] = device
        published[identity] = [:]
    }

    func leave(_ identity: String) {
        guard devices.removeValue(forKey: identity) != nil else { return }
        order.removeAll { $0 == identity }
        published[identity] = nil
        for other in order { devices[other]?.onEvent?(.left(identity: identity)) }
    }

    func publish(_ identity: String, _ values: [String: String]) {
        guard devices[identity] != nil else { return }
        var kept = published[identity] ?? [:]
        for (key, value) in values { kept[key] = value.isEmpty ? nil : value }
        published[identity] = kept
        for other in order where other != identity { devices[other]?.onEvent?(.attributes(identity: identity, attributes: seen(identity))) }
    }
}

@MainActor private final class MlsMedia: CallMedia {
    var onEvent: ((CallMediaEvent) -> Void)?
    let room: MlsRoom
    private(set) var identity = ""
    private(set) var keys: [String: Data] = [:]
    init(_ room: MlsRoom) { self.room = room }
    func connect(url: String, token: String, identity: String, microphone: Bool, camera: Bool) async throws {
        self.identity = identity
        room.enter(self)
    }
    func disconnect() { room.leave(identity) }
    func setMicrophone(_ on: Bool) async {}
    func setCamera(_ on: Bool) async {}
    func switchCamera() async {}
    func setSpeaker(_ on: Bool) {}
    func publish(attributes: [String: String]) async { room.publish(identity, attributes) }
    func setFrameKey(_ key: Data, index: Int, for identity: String) { keys[identity] = key }
}

/// The calls server's MLS part for one call (3–4): the first key package creates, the rest are proposed, the
/// first commit of an epoch is taken, `mls_switch` once everyone of the epoch is ready.
@MainActor private final class MlsHub {
    let callID: String
    var generation: UInt32 = 0
    private(set) var epoch: UInt64 = 0
    private(set) var exists = false
    private var creator: String?
    /// The server's view of the group's leaves.
    private(set) var members: [String] = []
    private var pending: [String] = []
    private var waitingAdds: [String] = []
    private var ready: Set<String> = []
    var stores: [String: CallStore] = [:]
    private(set) var taken = 0
    private(set) var stale = 0
    /// Proposals go out this much later; 0 — at once.
    var holdProposals = false
    var secret = Data((0..<32).map { _ in UInt8.random(in: 0...255) })

    init(callID: String) { self.callID = callID }

    func keyPackage(from identity: String) -> Bool {
        if !exists, creator == nil { creator = identity; return true }
        if exists { propose("add:\(identity)") } else { waitingAdds.append("add:\(identity)") }
        return false
    }

    func group(from identity: String) -> UInt64 {
        exists = true
        members = [identity]
        epoch = 0
        let adds = waitingAdds
        waitingAdds = []
        for add in adds { propose(add) }
        return 0
    }

    func left(_ identity: String) {
        guard members.contains(identity) else { return }
        propose("rm:\(identity)")
    }

    func propose(_ proposal: String) {
        pending.append(proposal)
        guard !holdProposals else { return }
        sendProposals()
    }

    func sendProposals() {
        guard !pending.isEmpty else { return }
        let event = CallMlsEvent(kind: .proposals, callID: callID, generation: generation, epoch: epoch, proposals: pending.map { Data($0.utf8) })
        for member in members { deliver(member, event) }
    }

    /// Answers to commits lost on the way back, and `mls_commit` events that never reach anyone.
    var loseAnswers = 0
    var dropCommits = 0

    /// Commits refused once as built before a new proposal of the same epoch (`stale_proposals`).
    var staleProposals = 0
    private(set) var refusedForProposals = 0

    func commit(from identity: String, epoch: UInt64, commit: Data, welcome: Data?) throws -> UInt64 {
        if staleProposals > 0 {
            staleProposals -= 1
            refusedForProposals += 1
            throw ChatError.server(code: 409, message: "stale", reason: "stale_proposals")
        }
        let taken = try take(from: identity, epoch: epoch, commit: commit, welcome: welcome)
        if loseAnswers > 0 { loseAnswers -= 1; throw ChatError.transport("lost") }
        return taken
    }

    /// Updates (commits with nobody added or removed) that lose their epoch to another commit taken just before them.
    var beatUpdates = 0
    private(set) var updatesTaken = 0

    private func take(from identity: String, epoch: UInt64, commit: Data, welcome: Data?) throws -> UInt64 {
        if beatUpdates > 0, identity != "someone", epoch == self.epoch, let body = FakeGroup.Body.decode(commit), body.add.isEmpty, body.rm.isEmpty {
            beatUpdates -= 1
            let other = FakeGroup.Body(epoch: epoch, add: [], rm: [], proposals: ["someone's"], members: members).encode()
            _ = try take(from: "someone", epoch: epoch, commit: other, welcome: nil)
        }
        if let body = FakeGroup.Body.decode(commit), body.add.isEmpty, body.rm.isEmpty, epoch == self.epoch, identity != "someone" { updatesTaken += 1 }
        guard epoch == self.epoch, let body = FakeGroup.Body.decode(commit) else {
            stale += 1
            throw ChatError.server(code: 409, message: "stale", reason: "stale_epoch")
        }
        taken += 1
        let before = members
        members.removeAll { body.rm.contains($0) }
        members += body.add.filter { !members.contains($0) }
        pending.removeAll { body.proposals.contains($0) }
        self.epoch += 1
        ready = []
        let event = commit.count > blobOver
            ? CallMlsEvent(kind: .commit, callID: callID, generation: generation, epoch: epoch, blobs: ["commit": blob(commit)])
            : CallMlsEvent(kind: .commit, callID: callID, generation: generation, epoch: epoch, commit: commit)
        if dropCommits > 0 { dropCommits -= 1 } else { for member in before { deliver(member, event) } }
        if let welcome {
            for added in body.add { deliver(added, CallMlsEvent(kind: .welcome, callID: callID, generation: generation, epoch: self.epoch, welcome: welcome, ratchetTree: Data("tree".utf8))) }
        }
        if !holdProposals { sendProposals() }
        return self.epoch
    }

    func ready(from identity: String, epoch: UInt64) {
        guard epoch == self.epoch else { return }
        ready.insert(identity)
        guard Set(members).isSubset(of: ready) else { return }
        for member in members { deliver(member, CallMlsEvent(kind: .switchEpoch, callID: callID, generation: generation, epoch: epoch)) }
    }

    private(set) var failures = 0
    /// `call_mls_failed`: the group is reset for everyone.
    func failed(from identity: String) { failures += 1; reset() }
    /// Fields over this size go down as parts (`<field>_blob`); `parts` holds them by id.
    var blobOver = Int.max
    private(set) var parts: [String: Data] = [:]
    private(set) var partReads = 0
    func part(_ blob: String, offset: Int) -> Data {
        partReads += 1
        guard let data = parts[blob], offset < data.count else { return Data() }
        return data[offset..<min(offset + 7, data.count)]
    }
    func blob(_ data: Data) -> CallMlsBlob {
        let id = "b\(parts.count)"
        parts[id] = data
        return CallMlsBlob(id: id, size: data.count)
    }

    /// The server lost the group (3.8): everyone starts again with a new generation.
    func reset() {
        generation += 1
        exists = false; creator = nil; members = []; pending = []; waitingAdds = []; ready = []; epoch = 0
        secret = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        for identity in stores.keys { deliver(identity, CallMlsEvent(kind: .reset, callID: callID, generation: generation)) }
    }

    func deliver(_ identity: String, _ event: CallMlsEvent) {
        Task { @MainActor [weak self] in self?.stores[identity]?.handle(mls: event) }
    }
}

/// A device's view of the call's group: what `CallGroup` of zeyt-calls does, without its cryptography. Keys come from the
/// hub's secret, so devices of one epoch agree on them, as MLS's exporter makes them.
@MainActor private final class FakeGroup: CallMlsGroup {
    struct Body: Codable {
        var epoch: UInt64
        var add: [String]
        var rm: [String]
        var proposals: [String]
        var members: [String]
        func encode() -> Data { try! JSONEncoder().encode(self) }
        static func decode(_ data: Data) -> Body? { try? JSONDecoder().decode(Body.self, from: data) }
    }
    let hub: MlsHub
    let generation: UInt32
    let identity: String
    private(set) var epoch: UInt64 = 0
    private(set) var members: [String] = []
    private var secret: Data
    private(set) var discarded = 0

    init(hub: MlsHub, generation: UInt32, identity: String) {
        self.hub = hub; self.generation = generation; self.identity = identity; secret = hub.secret
    }

    func keyPackage() throws -> Data { Data("kp:\(identity)".utf8) }
    func create() throws -> Data { members = [identity]; epoch = 0; return Data("group-info".utf8) }
    func join(welcome: Data, ratchetTree: Data) throws -> UInt64 {
        guard let body = Body.decode(welcome), body.members.contains(identity) else { throw PairxChatCore.CallMlsError.failed("welcome") }
        members = body.members
        epoch = body.epoch
        return epoch
    }

    private static func admitted(_ identity: String, _ admission: PairxChatCore.CallAdmission) -> Bool {
        guard case .people(let people) = admission else { return true }
        return people.contains(CallParticipant.user(of: identity))
    }

    func commit(epoch: UInt64, proposals: [Data], admission: PairxChatCore.CallAdmission) throws -> CallMlsCommit? {
        guard epoch == self.epoch else { throw PairxChatCore.CallMlsError.staleEpoch }
        let texts = proposals.map { String(decoding: $0, as: UTF8.self) }
        let adds = texts.filter { $0.hasPrefix("add:") }.map { String($0.dropFirst(4)) }.filter { Self.admitted($0, admission) && !members.contains($0) }
        let removes = texts.filter { $0.hasPrefix("rm:") }.map { String($0.dropFirst(3)) }.filter { members.contains($0) && $0 != identity }
        guard !adds.isEmpty || !removes.isEmpty else { return nil }
        let used = adds.map { "add:\($0)" } + removes.map { "rm:\($0)" }
        let after = members.filter { !removes.contains($0) } + adds
        let body = Body(epoch: epoch, add: adds, rm: removes, proposals: used, members: after)
        var welcome = body
        welcome.epoch = epoch + 1
        return CallMlsCommit(commit: body.encode(), welcome: adds.isEmpty ? nil : welcome.encode())
    }

    func discard() { discarded += 1 }
    private(set) var updates = 0
    func update(epoch: UInt64, proposals: [Data], admission: PairxChatCore.CallAdmission) throws -> CallMlsCommit {
        updates += 1
        if let made = try commit(epoch: epoch, proposals: proposals, admission: admission) { return made }
        return CallMlsCommit(commit: Body(epoch: epoch, add: [], rm: [], proposals: [], members: members).encode(), welcome: nil)
    }

    func apply(epoch: UInt64, commit: Data, admission: PairxChatCore.CallAdmission) throws -> CallMlsApplied {
        guard epoch == self.epoch, let body = Body.decode(commit) else { throw PairxChatCore.CallMlsError.failed("epoch") }
        guard body.add.allSatisfy({ Self.admitted($0, admission) }) else { throw PairxChatCore.CallMlsError.notAdmitted }
        members = body.members
        self.epoch += 1
        return CallMlsApplied(epoch: self.epoch, added: body.add, removed: body.rm)
    }

    func frameKey(identity: String) throws -> Data {
        guard members.contains(identity) else { throw PairxChatCore.CallMlsError.failed("no such member") }
        return Data(SHA256.hash(data: secret + Data("\(generation)|\(epoch)|\(identity)".utf8)))
    }
    var keyIndex: UInt32 { 8 + UInt32(epoch % 8) }
    struct Roster: Codable { var sender: String; var v: UInt32; var u: [String]; var epoch: UInt64; var secret: Data }
    func sealRoster(version: UInt32, users: [String]) throws -> Data {
        try JSONEncoder().encode(Roster(sender: identity, v: version, u: users, epoch: epoch, secret: secret))
    }
    func openRoster(_ message: Data) throws -> (sender: String, version: UInt32, users: [String]) {
        guard let roster = try? JSONDecoder().decode(Roster.self, from: message), roster.secret == secret,
              roster.epoch <= epoch, roster.epoch + 2 >= epoch, members.contains(roster.sender) else { throw PairxChatCore.CallMlsError.failed("roster") }
        return (roster.sender, roster.v, roster.u)
    }
    var emoji: [String] {
        let digest = Array(SHA256.hash(data: secret + Data("emoji|\(generation)|\(epoch)".utf8)))
        return digest.prefix(4).map { CallCrypto.emojiSet[Int($0) % 64] }
    }
}

/// The calls service as one device sees it: the call, and the MLS operations to the hub.
@MainActor private final class MlsService: CallService {
    var onFrame: ((CallFrame) -> Void)?
    let user: String
    var call: CallInfo
    let hub: MlsHub
    /// The server answers `call_join` with the group's part: the device said `call_mls`.
    var offersMls: Bool
    private(set) var left = 0
    var identity: String { "\(user):d" }
    init(user: String, call: CallInfo, hub: MlsHub, offersMls: Bool = true) { self.user = user; self.call = call; self.hub = hub; self.offersMls = offersMls }
    func start(conversation: String, video: Bool, requestID: String) async throws -> CallInfo { call }
    func get(call: String) async throws -> CallInfo { self.call }
    func join(call: String) async throws -> CallJoin {
        CallJoin(url: "wss://room", token: "t", identity: identity, mls: offersMls ? CallMlsJoin(external_sender: Data([7]), group: hub.exists) : nil)
    }
    func decline(call: String, busy: Bool) async throws {}
    func leave(call: String) async throws { left += 1; hub.left(identity) }
    func end(call: String) async throws { left += 1; hub.left(identity) }
    func mute(call: String, identity: String, allow: Bool, deafen: Bool) async throws {}
    func setApp(call: CallInfo, app: CallApp?) async throws -> CallInfo { call }
    func invite(call: String, users: [String]) async throws -> [String] { [] }
    func kick(call: String, user: String) async throws {}
    func move(call: String, user: String, to: String) async throws {}
    func mlsKeyPackage(call: String, generation: UInt32, keyPackage: Data) async throws -> CallMlsCreate {
        CallMlsCreate(create: hub.keyPackage(from: identity), generation: hub.generation)
    }
    func mlsGroup(call: String, generation: UInt32, groupInfo: Data) async throws -> UInt64 { hub.group(from: identity) }
    func mlsCommit(call: String, generation: UInt32, epoch: UInt64, commit: Data, welcome: Data?) async throws -> UInt64 {
        try hub.commit(from: identity, epoch: epoch, commit: commit, welcome: welcome)
    }
    func mlsReady(call: String, generation: UInt32, epoch: UInt64) async throws { hub.ready(from: identity, epoch: epoch) }
    func mlsFailed(call: String, generation: UInt32) async throws { hub.failed(from: identity) }
    func add(call: String, users: [String]) async throws -> CallAdded {
        CallAdded(call: PartyTests.party(self.call, people: ["101", "102"], ringing: users, mine: "joined"), added: users)
    }
    func mlsPart(call: String, blob: String, offset: Int) async throws -> Data { hub.part(blob, offset: offset) }
}

@MainActor final class CallMlsTests: XCTestCase {
    private func wait(_ timeout: TimeInterval = 3, until condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 2_000_000) }
    }

    private let groupCall = CallInfo(id: "g1", conversation_id: "206", kind: .group, video: false, state: "active", created_by: "101")
    private let direct = CallInfo(id: "c1", conversation_id: "201", kind: .direct, video: false, state: "ringing", created_by: "101")

    @MainActor private struct Device {
        let store: CallStore
        let service: MlsService
        let media: MlsMedia
        var identity: String { service.identity }
    }

    private func quick(_ store: CallStore) {
        store.linger = 0; store.rotationDelay = 0.01; store.keyActivationDelay = 0.01; store.resendInterval = 0.05
        store.mlsCommitDelay = 0...0
    }

    /// One device in the group's video chat; `mls` false is an earlier build: it neither says `call.mls` nor makes a group.
    private func device(_ user: String, _ room: MlsRoom, _ hub: MlsHub, mls: Bool = true, call: CallInfo? = nil, start: Bool = true) -> Device {
        let info = call ?? groupCall
        let service = MlsService(user: user, call: info, hub: hub, offersMls: mls)
        let media = MlsMedia(room)
        let store = CallStore(placing: .group, conversation: info.conversation_id, title: "G", avatarURL: nil, video: false, call: info,
                              selfID: user, service: service, media: media)
        quick(store)
        if mls {
            store.canMls = true
            store.mlsGroupMaker = { [unowned hub] _, generation, identity, _ in FakeGroup(hub: hub, generation: generation, identity: identity) }
        }
        hub.stores[service.identity] = store
        if start { store.begin() }
        return Device(store: store, service: service, media: media)
    }

    /// Every device decrypts every other with the key that one's frames go with now.
    private func keyedAlike(_ devices: [Device]) -> Bool {
        for a in devices { for b in devices where a.identity != b.identity {
            guard let theirs = b.media.keys[b.identity], a.media.keys[b.identity] == theirs else { return false }
        } }
        return true
    }

    private func settled(_ devices: [Device], _ hub: MlsHub, mode: CallKeyMode = .mls) -> Bool {
        devices.allSatisfy { $0.store.keyMode == mode && $0.store.secure && $0.store.remotes.count == devices.count - 1 } && keyedAlike(devices)
    }

    func testMlsEventsDecodeFromTheGatewaysJSON() throws {
        let frame = try ChatProtocol.decode(#"{"type":"call","event":"mls_welcome","call_id":"g1","generation":2,"epoch":5,"welcome":"AQI=","ratchet_tree":"Aw==","call":null,"commit_blob":null}"#)
        guard case .callMls(let event) = frame else { return XCTFail("\(frame)") }
        XCTAssertEqual(event.kind, .welcome)
        XCTAssertEqual(event.generation, 2)
        XCTAssertEqual(event.epoch, 5)
        XCTAssertEqual(event.welcome, Data([1, 2]))
        XCTAssertEqual(event.ratchetTree, Data([3]))
        XCTAssertNil(CallMlsEvent.parse(["event": "mls_commit", "call_id": "g1", "epoch": "1"]), "a commit without its bytes")
        XCTAssertNil(CallMlsEvent.parse(["event": "mls_other", "call_id": "g1"]))
        let proposals = CallMlsEvent.parse(["event": "mls_proposals", "call_id": "g1", "epoch": 3, "proposals": ["AQ==", "Ag=="]])
        XCTAssertEqual(proposals?.proposals, [Data([1]), Data([2])])
        let join = try JSONDecoder().decode(CallJoin.self, from: Data(#"{"url":"u","token":"t","identity":"1:a","mls":{"external_sender":"Bw==","group":true}}"#.utf8))
        XCTAssertEqual(join.mls, CallMlsJoin(external_sender: Data([7]), group: true))
    }

    /// Three devices: the first creates the group, the others are proposed, committed and welcomed. Everyone keys everyone with
    /// the group's keys of one epoch, the emoji are the group's and the same on all three.
    func testThreeComeIntoOneGroup() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        let a = device("101", room, hub)
        await wait { hub.exists }
        let b = device("102", room, hub)
        await wait { settled([a, b], hub) }
        let c = device("103", room, hub)
        await wait { settled([a, b, c], hub) }
        XCTAssertTrue(settled([a, b, c], hub))
        XCTAssertEqual(hub.epoch, 2)
        XCTAssertEqual(Set(hub.members), [a.identity, b.identity, c.identity])
        for device in [a, b, c] {
            XCTAssertEqual(device.store.keyMode, .mls)
            XCTAssertEqual(room.published[device.identity]?[CallKeyAttributes.mls], "1")
        }
        XCTAssertEqual(a.store.emoji.count, 4)
        XCTAssertEqual(a.store.emoji, b.store.emoji)
        XCTAssertEqual(a.store.emoji, c.store.emoji)
        // The group's keys of the epoch, not the pairwise ones.
        let group = FakeGroup(hub: hub, generation: 0, identity: a.identity)
        _ = try? group.join(welcome: FakeGroup.Body(epoch: 2, add: [], rm: [], proposals: [], members: hub.members).encode(), ratchetTree: Data())
        XCTAssertEqual(a.media.keys[b.identity], try? group.frameKey(identity: b.identity))
    }

    /// Two devices commit the same epoch at once: the server takes one, the other's comes back `stale_epoch`; it drops its
    /// commit and applies the taken one. All end in the same epoch with the same keys.
    func testRacingCommitsEndInOneEpoch() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        let a = device("101", room, hub)
        await wait { hub.exists }
        let b = device("102", room, hub)
        await wait { settled([a, b], hub) }
        // 103 comes while the proposals wait: then both of the group get them at once and both commit.
        hub.holdProposals = true
        let c = device("103", room, hub)
        await wait { room.order.count == 3 }
        try? await Task.sleep(nanoseconds: 50_000_000)
        hub.holdProposals = false
        hub.sendProposals()
        await wait { settled([a, b, c], hub) }
        XCTAssertTrue(settled([a, b, c], hub))
        XCTAssertEqual(hub.taken, 2, "one for 102, one for 103")
        XCTAssertEqual(hub.stale, 1, "the second commit of the same epoch")
        XCTAssertEqual(hub.epoch, 2)
        XCTAssertEqual(a.store.emoji, c.store.emoji)
    }

    /// An event of an epoch the device has left behind changes nothing (`stale_epoch` from the other side).
    func testOldEpochEventsAreIgnored() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        let a = device("101", room, hub)
        await wait { hub.exists }
        let b = device("102", room, hub)
        await wait { settled([a, b], hub) }
        let keys = a.media.keys
        let emoji = a.store.emoji
        // A commit of epoch 0 played back, and a switch to it.
        let replay = FakeGroup.Body(epoch: 0, add: ["666:x"], rm: [], proposals: ["add:666:x"], members: [a.identity, b.identity, "666:x"]).encode()
        a.store.handle(mls: CallMlsEvent(kind: .commit, callID: groupCall.id, generation: 0, epoch: 0, commit: replay))
        a.store.handle(mls: CallMlsEvent(kind: .switchEpoch, callID: groupCall.id, generation: 0, epoch: 0))
        // Another generation's events, and another call's.
        a.store.handle(mls: CallMlsEvent(kind: .commit, callID: groupCall.id, generation: 9, epoch: 1, commit: replay))
        a.store.handle(mls: CallMlsEvent(kind: .commit, callID: "other", generation: 0, epoch: 1, commit: replay))
        XCTAssertEqual(a.media.keys, keys)
        XCTAssertEqual(a.store.emoji, emoji)
        XCTAssertFalse(a.store.phase.ended)
    }

    /// Someone leaves: they are removed in a new epoch, whose keys they do not have; the others go on keyed alike.
    func testLeavingMovesTheOthersToANewEpoch() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        let a = device("101", room, hub)
        await wait { hub.exists }
        let b = device("102", room, hub)
        let c = device("103", room, hub)
        await wait { settled([a, b, c], hub) }
        let before = hub.epoch
        let cKey = c.media.keys[c.identity]
        c.store.hangUp()
        await wait { hub.epoch == before + 1 && settled([a, b], hub) }
        XCTAssertEqual(hub.epoch, before + 1)
        XCTAssertEqual(Set(hub.members), [a.identity, b.identity])
        XCTAssertTrue(settled([a, b], hub))
        XCTAssertNotEqual(a.media.keys[a.identity], cKey)
        XCTAssertNotEqual(a.media.keys[b.identity], c.media.keys[b.identity], "the one who left has no key of the new epoch")
    }

    /// After a commit everyone takes the others' new keys at once, but sends with the old one until `mls_switch`.
    func testOwnSendingMovesOnlyOnTheSwitch() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        let a = device("101", room, hub)
        await wait { hub.exists }
        let b = device("102", room, hub)
        await wait { settled([a, b], hub) }
        let sending = a.media.keys[a.identity]
        // The server's commit of epoch 1 → 2 (someone not in the room proposed and taken), with no switch yet.
        let body = FakeGroup.Body(epoch: 1, add: [], rm: [], proposals: [], members: [a.identity, b.identity]).encode()
        a.store.handle(mls: CallMlsEvent(kind: .commit, callID: groupCall.id, generation: 0, epoch: 1, commit: body))
        b.store.handle(mls: CallMlsEvent(kind: .commit, callID: groupCall.id, generation: 0, epoch: 1, commit: body))
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(a.media.keys[a.identity], sending, "mine waits for the switch")
        XCTAssertTrue(keyedAlike([a, b]), "theirs too: they still send with the old one, and the SDK holds one key per sender")
        a.store.handle(mls: CallMlsEvent(kind: .switchEpoch, callID: groupCall.id, generation: 0, epoch: 2))
        b.store.handle(mls: CallMlsEvent(kind: .switchEpoch, callID: groupCall.id, generation: 0, epoch: 2))
        await wait { self.keyedAlike([a, b]) && a.media.keys[a.identity] != sending }
        XCTAssertNotEqual(a.media.keys[a.identity], sending)
        XCTAssertTrue(keyedAlike([a, b]))
    }

    /// The server lost the group: everyone starts again in a new generation, and keys anew.
    func testResetMakesANewGroup() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        let a = device("101", room, hub)
        await wait { hub.exists }
        let b = device("102", room, hub)
        let c = device("103", room, hub)
        await wait { settled([a, b, c], hub) }
        let emoji = a.store.emoji
        hub.reset()
        await wait { hub.generation == 1 && hub.members.count == 3 && settled([a, b, c], hub) && a.store.emoji != emoji }
        XCTAssertEqual(hub.members.count, 3)
        XCTAssertTrue(settled([a, b, c], hub))
        XCTAssertNotEqual(a.store.emoji, emoji)
        XCTAssertEqual(a.store.emoji, b.store.emoji)
    }

    /// A personal call: the server's commit puts a third device into the group. Neither of the two commits it, and applying
    /// someone else's commit of it ends the call «Не удалось защитить звонок».
    func testStrangerInAPersonalCallEndsIt() async {
        let room = MlsRoom(), hub = MlsHub(callID: direct.id)
        let sa = MlsService(user: "101", call: direct, hub: hub), sb = MlsService(user: "102", call: direct, hub: hub)
        let (ma, mb) = (MlsMedia(room), MlsMedia(room))
        let a = CallStore(placing: .direct, conversation: "201", title: "B", avatarURL: nil, video: false, selfID: "101", peer: "102", service: sa, media: ma)
        let b = CallStore(incoming: direct, title: "A", avatarURL: nil, selfID: "102", service: sb, media: mb)
        for (store, service) in [(a, sa), (b, sb)] {
            quick(store)
            store.canMls = true
            store.mlsGroupMaker = { [unowned hub] _, generation, identity, _ in FakeGroup(hub: hub, generation: generation, identity: identity) }
            hub.stores[service.identity] = store
        }
        a.begin()
        b.accept()
        let da = Device(store: a, service: sa, media: ma), db = Device(store: b, service: sb, media: mb)
        await wait { a.phase == .active && b.phase == .active && settled([da, db], hub) }
        XCTAssertEqual(a.keyMode, .mls)
        XCTAssertEqual(a.emoji, b.emoji)
        // The server proposes a third device: the two leave it out of their commits.
        hub.propose("add:666:x")
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(hub.epoch, 1, "nobody committed the stranger")
        XCTAssertFalse(a.phase.ended)
        // A changed client commits it anyway: the call ends.
        let body = FakeGroup.Body(epoch: 1, add: ["666:x"], rm: [], proposals: ["add:666:x"], members: [sa.identity, sb.identity, "666:x"]).encode()
        a.handle(mls: CallMlsEvent(kind: .commit, callID: direct.id, generation: 0, epoch: 1, commit: body))
        XCTAssertEqual(a.phase, .ended(.failed))
        XCTAssertEqual(a.notice, Strings.Calls.secureFailed)
    }

    /// A call people were added to: a device on nobody's list proposed by the server is not committed, and a commit that adds
    /// them anyway makes the device leave.
    func testStrangerInAPartyEndsIt() async {
        let room = MlsRoom(), hub = MlsHub(callID: direct.id)
        let party = PartyTests.party(direct, people: ["101", "102"], ringing: [], mine: "joined")
        let a = device("101", room, hub, call: party, start: false)
        let b = device("102", room, hub, call: party, start: false)
        // Both come back into a call people were added to: each has the other on the list by the server's word.
        let pa = CallStore(returning: party, title: "P", selfID: "101", service: a.service, media: a.media)
        let pb = CallStore(returning: party, title: "P", selfID: "102", service: b.service, media: b.media)
        for store in [pa, pb] {
            quick(store)
            store.canMls = true
            store.mlsGroupMaker = { [unowned hub] _, generation, identity, _ in FakeGroup(hub: hub, generation: generation, identity: identity) }
        }
        hub.stores[a.identity] = pa
        hub.stores[b.identity] = pb
        pa.begin()
        await wait { hub.exists }
        pb.begin()
        let da = Device(store: pa, service: a.service, media: a.media), db = Device(store: pb, service: b.service, media: b.media)
        await wait { settled([da, db], hub) }
        XCTAssertEqual(pa.keyMode, .mls)
        hub.propose("add:666:x")
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(hub.epoch, 1, "nobody committed the stranger")
        let body = FakeGroup.Body(epoch: 1, add: ["666:x"], rm: [], proposals: ["add:666:x"], members: [a.identity, b.identity, "666:x"]).encode()
        pb.handle(mls: CallMlsEvent(kind: .commit, callID: direct.id, generation: 0, epoch: 1, commit: body))
        XCTAssertEqual(pb.phase, .ended(.failed))
        XCTAssertEqual(pb.notice, Strings.Calls.secureFailed)
    }

    /// An earlier build comes into an MLS room: everyone goes back to the pairwise keys and hears it; once it leaves, the room
    /// keys with the group again.
    func testMixedRoomGoesPairwiseAndBack() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        let a = device("101", room, hub)
        await wait { hub.exists }
        let b = device("102", room, hub)
        await wait { settled([a, b], hub) }
        let mlsKey = a.media.keys[a.identity]
        let old = device("109", room, hub, mls: false)
        await wait { settled([a, b, old], hub, mode: .pairwise) }
        XCTAssertTrue(settled([a, b, old], hub, mode: .pairwise))
        XCTAssertEqual(a.store.keyMode, .pairwise)
        XCTAssertNil(room.published[old.identity]?[CallKeyAttributes.mls])
        XCTAssertNotEqual(a.media.keys[a.identity], mlsKey)
        XCTAssertEqual(old.store.emoji.count, 4)
        XCTAssertEqual(a.store.emoji, old.store.emoji, "pairwise emoji as the earlier build counts them")
        XCTAssertEqual(a.store.emoji, b.store.emoji)
        // The two that take MLS tell each other so, sealed; the earlier build gets no such flag.
        XCTAssertNotNil(room.published[a.identity]?[CallKeyAttributes.mode(for: b.identity)])
        old.store.hangUp()
        await wait { settled([a, b], hub) }
        XCTAssertTrue(settled([a, b], hub))
        XCTAssertEqual(a.store.keyMode, .mls)
    }

    /// A personal call with an earlier build: pairwise, and its emoji are what the earlier build shows.
    func testPersonalCallWithAnEarlierBuildKeepsItsEmoji() async {
        let room = MlsRoom(), hub = MlsHub(callID: direct.id)
        let sa = MlsService(user: "101", call: direct, hub: hub), sb = MlsService(user: "102", call: direct, hub: hub, offersMls: false)
        let (ma, mb) = (MlsMedia(room), MlsMedia(room))
        let a = CallStore(placing: .direct, conversation: "201", title: "B", avatarURL: nil, video: false, selfID: "101", peer: "102", service: sa, media: ma)
        let b = CallStore(incoming: direct, title: "A", avatarURL: nil, selfID: "102", service: sb, media: mb)
        quick(a); quick(b)
        a.canMls = true
        a.mlsGroupMaker = { [unowned hub] _, generation, identity, _ in FakeGroup(hub: hub, generation: generation, identity: identity) }
        hub.stores[sa.identity] = a
        a.begin()
        b.accept()
        let da = Device(store: a, service: sa, media: ma), db = Device(store: b, service: sb, media: mb)
        await wait { a.phase == .active && b.phase == .active && settled([da, db], hub, mode: .pairwise) }
        XCTAssertEqual(a.keyMode, .pairwise)
        XCTAssertEqual(a.emoji, b.emoji)
        XCTAssertEqual(a.emoji.count, 4)
    }

    /// The media server hides `call.mls` of both devices from each other to keep the call on X25519: each opens the other's
    /// sealed flag, sees the open attribute missing and leaves.
    func testHiddenMlsIsSeenByTheSealedFlag() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        room.hidesMls = ["101:d", "102:d"]
        let a = device("101", room, hub)
        await wait { hub.exists }
        let b = device("102", room, hub)
        // Whoever opens the other's flag first leaves; the other is then alone and keeps no key of theirs.
        await wait { (a.store.phase.ended || b.store.phase.ended) && (a.store.remotes.isEmpty || a.store.phase.ended) }
        let gone = [a, b].filter { $0.store.phase.ended }
        XCTAssertFalse(gone.isEmpty)
        for device in gone {
            XCTAssertEqual(device.store.phase, .ended(.failed))
            XCTAssertEqual(device.store.notice, Strings.Calls.secureFailed)
        }
        XCTAssertTrue([a, b].allSatisfy { $0.store.phase.ended || $0.store.remotes.isEmpty })
    }

    /// In MLS, the slots are 8 + epoch % 8: a pairwise key (0–7 in this build) and the group's never share a slot.
    func testPairwiseSlotsStayBelowTheGroups() {
        var crypto = CallCrypto(callID: "c", identity: "1:a")
        for _ in 0..<20 { crypto.rotate(); XCTAssertLessThan(crypto.keyIndex, CallCrypto.pairwiseSlots) }
        XCTAssertNotNil(CallKeyAttributes.decodeBox(CallKeyAttributes.encodeBox(index: 15, Data([1]))), "earlier builds' boxes still open")
    }

    /// The mode flag: sealed with fixed keys and nonce as the vector for Android and zeyt-calls (the roster vector's inputs:
    /// private keys bytes i and 255 − i, call «c1», «1:a» → «2:b», nonce bytes i + 100).
    func testModeFlagVector() throws {
        let aKey = Data((0..<32).map { UInt8($0) }), bKey = Data((0..<32).map { UInt8(255 - $0) })
        let a = try CallCrypto(callID: "c1", identity: "1:a", privateKey: aKey, frameKey: Data(count: 32))
        let b = try CallCrypto(callID: "c1", identity: "2:b", privateKey: bKey, frameKey: Data(count: 32))
        let nonce = try AES.GCM.Nonce(data: Data((0..<12).map { UInt8($0 + 100) }))
        let sealed = try a.sealMode(for: "2:b", publicKey: b.publicKey, nonce: nonce)
        XCTAssertEqual(sealed.map { String(format: "%02x", $0) }.joined(), Self.modeVector)
        XCTAssertTrue(b.openMode(sealed, from: "1:a", publicKey: a.publicKey))
        XCTAssertFalse(b.openMode(sealed, from: "3:e", publicKey: a.publicKey), "not from them")
        XCTAssertFalse(a.openMode(sealed, from: "2:b", publicKey: b.publicKey), "not for them")
        // A roster box is no mode flag.
        let roster = try a.sealRoster(["2"], version: 1, for: "2:b", publicKey: b.publicKey)
        XCTAssertFalse(b.openMode(roster, from: "1:a", publicKey: a.publicKey))
        XCTAssertTrue(b.openMode(try a.sealMode(for: "2:b", publicKey: b.publicKey), from: "1:a", publicKey: a.publicKey))
    }
    static let modeVector = "6465666768696a6b6c6d6e6f9409b8d0e5fff25a703851d11a954234fcbd74"

    /// A commit too big for one event comes as a blob and is read in parts before it is applied.
    func testBigCommitIsReadInParts() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        hub.blobOver = 10
        let a = device("101", room, hub)
        await wait { hub.exists }
        let b = device("102", room, hub)
        let c = device("103", room, hub)
        await wait { settled([a, b, c], hub) }
        XCTAssertTrue(settled([a, b, c], hub))
        XCTAssertGreaterThan(hub.partReads, 2)
        let list = Data([0, 0, 0, 2, 9, 8, 0, 0, 0, 1, 7])
        let event = CallMlsEvent(kind: .proposals, callID: "g1", generation: 0, blobs: ["proposals": CallMlsBlob(id: "x", size: list.count)])
        XCTAssertEqual(event.filling("proposals", with: list)?.proposals, [Data([9, 8]), Data([7])])
        XCTAssertNil(event.filling("proposals", with: Data([0, 0, 0, 5, 1])))
        XCTAssertNotNil(CallMlsEvent.parse(["event": "mls_commit", "call_id": "g1", "epoch": "1", "commit_blob": ["id": "b1", "size": "70000"]]))
    }

    /// A commit that does not apply here: `call_mls_failed`, the server resets, and the group comes back in a new generation.
    func testBrokenCommitAsksForAReset() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        let a = device("101", room, hub)
        await wait { hub.exists }
        let b = device("102", room, hub)
        await wait { settled([a, b], hub) }
        a.store.handle(mls: CallMlsEvent(kind: .commit, callID: groupCall.id, generation: 0, epoch: 1, commit: Data("garbage".utf8)))
        await wait { hub.failures == 1 && hub.generation == 1 && hub.members.count == 2 && settled([a, b], hub) }
        XCTAssertEqual(hub.failures, 1)
        XCTAssertTrue(settled([a, b], hub))
        XCTAssertFalse(a.store.phase.ended)
    }

    /// A call people were added to on MLS: the list goes as the group's message in `call.mls.m`, one for everyone, and a
    /// newcomer the group welcomed takes its people as they are.
    func testPartyListTravelsInTheGroup() async throws {
        let room = MlsRoom(), hub = MlsHub(callID: direct.id)
        let party = PartyTests.party(direct, people: ["101", "102"], ringing: [], mine: "joined")
        func mlsStore(_ store: CallStore, _ service: MlsService) {
            quick(store)
            store.canMls = true
            store.canAddPeople = true
            store.mlsGroupMaker = { [unowned hub] _, generation, identity, _ in FakeGroup(hub: hub, generation: generation, identity: identity) }
            hub.stores[service.identity] = store
        }
        let sa = MlsService(user: "101", call: party, hub: hub), sb = MlsService(user: "102", call: party, hub: hub)
        let (ma, mb) = (MlsMedia(room), MlsMedia(room))
        let a = CallStore(returning: party, title: "P", selfID: "101", service: sa, media: ma)
        let b = CallStore(returning: party, title: "P", selfID: "102", service: sb, media: mb)
        mlsStore(a, sa); mlsStore(b, sb)
        a.begin()
        await wait { hub.exists }
        b.begin()
        let da = Device(store: a, service: sa, media: ma), db = Device(store: b, service: sb, media: mb)
        await wait { settled([da, db], hub) && room.published[sa.identity]?[CallKeyAttributes.mlsRoster] != nil }
        let message = try XCTUnwrap(room.published[sa.identity]?[CallKeyAttributes.mlsRoster].flatMap { Data(base64Encoded: $0) })
        let opened = try FakeGroup(hub: hub, generation: 0, identity: "x").openRosterAs(members: hub.members, epoch: hub.epoch, message)
        XCTAssertEqual(opened.sender, sa.identity)
        XCTAssertEqual(opened.users, ["102"])
        // 103 is rung by 101 and comes in: welcomed into the group, it admits 102 as the group has them.
        let ringing = PartyTests.party(direct, people: ["101", "102"], ringing: ["103"], mine: "ringing")
        let sc = MlsService(user: "103", call: ringing, hub: hub), mc = MlsMedia(room)
        let c = CallStore(incoming: ringing, title: "A", avatarURL: nil, selfID: "103", from: "101", service: sc, media: mc)
        mlsStore(c, sc)
        // Those in the call let 103 in first, as `add` does before the server rings.
        _ = try? await a.add(["103"])
        c.accept()
        let dc = Device(store: c, service: sc, media: mc)
        await wait { settled([da, db, dc], hub) }
        XCTAssertTrue(settled([da, db, dc], hub))
        XCTAssertEqual(Set(c.remotes.map(\.userID)), ["101", "102"])
    }

    /// The group of ZeytCrypto behind `CallMlsGroup`: created here, a server's Add (signed by the stand-in) committed and
    /// applied; keys and emoji as the store reads them.
    func testTheRealGroupThroughItsWrapper() throws {
        let server = try CallMlsStandIn(seed: Data(repeating: 7, count: 32))
        let a = try ZeytCallGroup(callID: "c9", generation: 0, identity: "101:a", externalSender: server.publicKey())
        let b = try ZeytCallGroup(callID: "c9", generation: 0, identity: "102:b", externalSender: server.publicKey())
        XCTAssertEqual(try a.keyPackage(), try a.keyPackage(), "one key package per call")
        _ = try a.create()
        XCTAssertEqual(a.members, ["101:a"])
        XCTAssertEqual(a.epoch, 0)
        XCTAssertEqual(try a.frameKey(identity: "101:a").count, 32)
        XCTAssertEqual(a.emoji.count, 4)
        let raw = try XCTUnwrap(a.rawGroup)
        let add = try server.proposeAdd(group: raw, keyPackage: try b.keyPackage())
        XCTAssertNil(try a.commit(epoch: 0, proposals: [add], admission: .people(["101"])), "102 is not let in")
        let commit = try XCTUnwrap(try a.commit(epoch: 0, proposals: [add], admission: .room))
        XCTAssertNotNil(commit.welcome)
        let applied = try a.apply(epoch: 0, commit: commit.commit, admission: .room)
        XCTAssertEqual(applied.epoch, 1)
        XCTAssertEqual(applied.added, ["102:b"])
        XCTAssertEqual(Set(a.members), ["101:a", "102:b"])
        XCTAssertEqual(try a.frameKey(identity: "102:b").count, 32)
        XCTAssertEqual(a.keyIndex, 9, "8 + epoch % 8")
        // 102 comes in with the welcome and the tree the server gives: the same keys and emoji on both.
        let tree = try server.ratchetTree(group: raw)
        XCTAssertEqual(try b.join(welcome: try XCTUnwrap(commit.welcome), ratchetTree: tree), 1)
        XCTAssertEqual(try b.frameKey(identity: "101:a"), try a.frameKey(identity: "101:a"))
        XCTAssertEqual(try b.frameKey(identity: "102:b"), try a.frameKey(identity: "102:b"))
        XCTAssertEqual(b.emoji, a.emoji)
        // A list of the party as the group's message: sealed by 101, opened by 102.
        let list = try b.openRoster(try a.sealRoster(version: 3, users: ["102", "103"]))
        XCTAssertEqual(list.sender, "101:a")
        XCTAssertEqual(list.version, 3)
        XCTAssertEqual(list.users, ["102", "103"])
    }

    /// The answer to my commit is lost: the commit stays mine until the epoch's `mls_commit`, which is mine and is applied.
    func testLostAnswerKeepsMyCommit() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        let a = device("101", room, hub)
        await wait { hub.exists }
        hub.loseAnswers = 1
        let b = device("102", room, hub)
        await wait { settled([a, b], hub) }
        XCTAssertTrue(settled([a, b], hub))
        XCTAssertEqual(hub.loseAnswers, 0)
        XCTAssertEqual(hub.failures, 0)
    }

    /// Neither the answer nor the epoch's commit comes: after the wait the device asks for a reset, and the group comes back.
    func testNoWordOfMyCommitAsksForAReset() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        let a = device("101", room, hub)
        a.store.mlsLateWait = 0.1
        await wait { hub.exists }
        hub.dropCommits = 1
        hub.loseAnswers = 1
        let b = device("102", room, hub)
        await wait { hub.failures > 0 }
        XCTAssertEqual(hub.failures, 1)
        await wait { hub.generation == 1 && settled([a, b], hub) }
        XCTAssertTrue(settled([a, b], hub))
    }

    /// 4a: a newcomer to a group bigger than `mlsUpdateOver` commits an update of its path; the group moves on one epoch with
    /// nobody added or removed, and everyone is keyed alike.
    func testANewcomerToABigGroupUpdatesItsPath() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        let a = device("101", room, hub)
        await wait { hub.exists }
        let b = device("102", room, hub)
        await wait { settled([a, b], hub) }
        let c = device("103", room, hub, start: false)
        c.store.mlsUpdateOver = 2
        c.store.mlsUpdateDelay = 0...0
        c.store.begin()
        await wait { hub.epoch == 3 && settled([a, b, c], hub) }
        XCTAssertEqual(hub.epoch, 3, "the add, then the newcomer's update")
        XCTAssertEqual(hub.members.count, 3)
        XCTAssertTrue(settled([a, b, c], hub))
    }

    /// The app says `call_mls` and publishes `call.mls` only where its frames carry the operations.
    func testMlsIsOfferedOnlyWhereTheWireCarriesIt() {
        let store = CallStore(placing: .group, conversation: "206", title: "G", avatarURL: nil, video: false, call: groupCall, selfID: "101",
                              service: DemoCallService(selfID: "101", pace: 0), media: DemoCallMedia(people: [], pace: 0, service: DemoCallService(selfID: "101", pace: 0)))
        CallMlsSupport.configure(store, serverTakesIt: true)
        XCTAssertEqual(store.canMls, CallMlsSupport.wireReady)
        CallMlsSupport.configure(store, serverTakesIt: false)
        XCTAssertFalse(store.canMls)
    }

    /// `stale_proposals`: my commit came before a new proposal of the same epoch; it is dropped and the epoch's latest
    /// proposals are committed again.
    func testCommitBeforeANewProposalIsMadeAgain() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        let a = device("101", room, hub)
        await wait { hub.exists }
        hub.staleProposals = 1
        let b = device("102", room, hub)
        await wait { settled([a, b], hub) }
        XCTAssertTrue(settled([a, b], hub))
        XCTAssertEqual(hub.refusedForProposals, 1)
        XCTAssertEqual(hub.failures, 0)
    }

    /// The server's binary frames carry the MLS operations in this build: the app says `call_mls`.
    func testTheWireCarriesMls() { XCTAssertTrue(CallMlsSupport.wireReady) }

    /// 4a: another commit takes the epoch of the newcomer's update (`stale_epoch`); the newcomer applies it and updates again in
    /// the next epoch, which is taken.
    func testAnUpdateThatLostItsEpochIsMadeAgain() async {
        let room = MlsRoom(), hub = MlsHub(callID: groupCall.id)
        let a = device("101", room, hub)
        await wait { hub.exists }
        let b = device("102", room, hub)
        await wait { settled([a, b], hub) }
        hub.beatUpdates = 2
        let c = device("103", room, hub, start: false)
        c.store.mlsUpdateOver = 2
        c.store.mlsUpdateDelay = 0...0
        c.store.begin()
        await wait { hub.updatesTaken == 1 && settled([a, b, c], hub) }
        XCTAssertEqual(hub.beatUpdates, 0, "two tries lost their epoch")
        XCTAssertEqual(hub.updatesTaken, 1, "the third was taken")
        XCTAssertEqual(hub.epoch, 2 + 2 + 1, "the add, two others' commits, the update")
        XCTAssertTrue(settled([a, b, c], hub))
        XCTAssertEqual(hub.failures, 0)
    }
}

private extension FakeGroup {
    func openRosterAs(members: [String], epoch: UInt64, _ message: Data) throws -> (sender: String, version: UInt32, users: [String]) {
        let roster = try JSONDecoder().decode(Roster.self, from: message)
        return (roster.sender, roster.v, roster.u)
    }
}
