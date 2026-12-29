import Foundation

/// Calls in the demo (`preview`): no network, the peer answers and runs the same key exchange as a real device,
/// so the screen shows real emoji. `pace` 0 makes everything immediate for tests.
@MainActor public final class DemoCallService: CallService {
    public var onFrame: ((CallFrame) -> Void)?
    public var pace: TimeInterval
    /// The demo group whose video chat has people in it.
    public static let groupConversation = "206"
    private let selfID: String
    private var count = 0
    private(set) public var ended: [String] = []
    weak var media: DemoCallMedia?

    public init(selfID: String, pace: TimeInterval = 1) { self.selfID = selfID; self.pace = pace }

    /// How many `call_start` fail as with no network first, and the keys they came with.
    public var failingStarts = 0
    private(set) public var startKeys: [String] = []
    /// What `call_join` answers instead of a ticket, as the server would.
    public var joinRefusal: ChatError?
    /// How the person called does not take the call: `missed`, `declined` and so on, a moment later. Nobody given answers it.
    public var refusal: CallEndReason?

    public func start(conversation: String, video: Bool, requestID: String) async throws -> CallInfo {
        startKeys.append(requestID)
        if failingStarts > 0 { failingStarts -= 1; throw ChatError.server(code: 504, message: "The server did not confirm. Try sending again.") }
        count += 1
        let group = conversation == Self.groupConversation
        var call = CallInfo(id: "demo-call-\(count)", conversation_id: conversation, kind: group ? .group : .direct, video: video,
                            state: group ? "active" : "ringing", created_by: selfID)
        if group { call.started_at = Date().timeIntervalSince1970; return call }
        let answered = call
        if let refusal {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64((refusal == .missed ? 5 : 2) * (self?.pace ?? 0) * 1_000_000_000))
                guard let self, !self.ended.contains(answered.id) else { return }
                var over = answered
                over.state = "ended"; over.end_reason = refusal
                self.onFrame?(CallFrame(event: "ended", call: over))
            }
            return call
        }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(2.5 * (self?.pace ?? 0) * 1_000_000_000))
            guard let self, !self.ended.contains(answered.id) else { return }
            var accepted = answered
            accepted.state = "active"; accepted.started_at = Date().timeIntervalSince1970
            self.onFrame?(CallFrame(event: "accepted", call: accepted))
        }
        return call
    }
    /// How the server answers `call_get`: what tests put here; a call it does not know is not found (the demo has no server).
    public var known: [String: CallInfo] = [:]
    private(set) public var asked: [String] = []
    /// How many hang-ups, declines and leaves fail as with no network before one goes through.
    public var failingSteps = 0
    public func get(call: String) async throws -> CallInfo {
        asked.append(call)
        guard let info = known[call] else { throw ChatError.server(code: 404, message: "Call not found.") }
        return info
    }
    public func join(call: String) async throws -> CallJoin {
        if let joinRefusal { throw joinRefusal }
        return CallJoin(url: "demo://calls", token: "demo:\(call)", identity: "\(selfID):demo")
    }
    public func decline(call: String, busy: Bool) async throws { try step(); ended.append(call) }
    public func leave(call: String) async throws { try step(); ended.append(call) }
    public func end(call: String) async throws { try step(); ended.append(call) }
    private func step() throws {
        guard failingSteps > 0 else { return }
        failingSteps -= 1
        throw ChatError.transport("No connection")
    }
    public func mute(call: String, identity: String, allow: Bool, deafen: Bool) async throws {
        if deafen { media?.deafenRemote(identity, allow: allow) } else { media?.muteRemote(identity, allow: allow) }
    }
    /// The demonstration tells everyone it calls; nobody is there to come.
    public func invite(call: String, users: [String]) async throws -> [String] { try step(); return users }
    /// `call_group` in the demo: everyone is rung, and each comes into the room a moment later; the first makes it a talk.
    public func group(users: [String], video: Bool, requestID: String) async throws -> CallAdded {
        try step()
        count += 1
        let id = "demo-call-\(count)"
        let person = { [name] (user: String) in VoicePerson(id: user, name: user == self.selfID ? "" : name(user)) }
        var info = CallInfo(id: id, conversation_id: "", kind: .party, video: video, state: "ringing", created_by: selfID)
        info.people = [person(selfID)]; info.ringing = users.map(person); info.mine = "joined"
        for (offset, user) in users.enumerated() {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64((2.5 + 1.5 * Double(offset)) * (self?.pace ?? 0) * 1_000_000_000))
                guard let self, !self.ended.contains(id), let media = self.media, media.connected else { return }
                media.admit(.init(userID: user, camera: video), device: "demo")
                info.state = "active"
                info.started_at = info.started_at ?? Date().timeIntervalSince1970
                info.people = (info.people ?? []) + [person(user)]
                info.ringing = info.ringing?.filter { $0.id != user }
                self.onFrame?(CallFrame(event: "updated", call: info))
            }
        }
        return CallAdded(call: info, added: users)
    }
    /// How the demo names a person it adds to a call.
    public var name: (String) -> String = { _ in "" }
    /// `call_add` in the demo: the people are rung, and each comes into the room a moment later.
    public func add(call: String, users: [String]) async throws -> CallAdded {
        try step()
        let here = [selfID] + (media?.identities.map(CallParticipant.user(of:)) ?? [])
        let person = { [name] (user: String) in VoicePerson(id: user, name: user == self.selfID ? "" : name(user)) }
        var info = CallInfo(id: call, conversation_id: "", kind: .party, video: false, state: "active", created_by: selfID,
                            started_at: Date().timeIntervalSince1970)
        info.people = here.map(person); info.ringing = users.map(person); info.mine = "joined"
        for (offset, user) in users.enumerated() {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64((2.5 + Double(offset)) * (self?.pace ?? 0) * 1_000_000_000))
                guard let self, !self.ended.contains(call), let media = self.media, media.connected else { return }
                media.admit(.init(userID: user, camera: false), device: "demo")
                info.people = (info.people ?? []) + [person(user)]
                info.ringing = info.ringing?.filter { $0.id != user }
                self.onFrame?(CallFrame(event: "updated", call: info))
            }
        }
        return CallAdded(call: info, added: users)
    }
    public func kick(call: String, user: String) async throws {}
    public func move(call: String, user: String, to: String) async throws {}
    /// The demo's video chat takes any app of its chat, from this person.
    public func setApp(call: CallInfo, app: CallApp?) async throws -> CallInfo {
        var updated = call
        updated.app = app.map { var app = $0; app.started_by = selfID; app.started_at = Date().timeIntervalSince1970; return app }
        return updated
    }
}

/// A scripted media room. Each demo peer has its own `CallCrypto` and follows the protocol of CallStore:
/// commitment on arrival, its key after mine, its frame key sealed for me once it verified mine.
@MainActor public final class DemoCallMedia: CallMedia {
    public var onEvent: ((CallMediaEvent) -> Void)?
    public var pace: TimeInterval
    public struct Person: Sendable {
        public var userID: String; public var camera: Bool
        /// They show a screen from the moment they come in.
        public var screen: Bool
        public init(userID: String, camera: Bool, screen: Bool = false) { self.userID = userID; self.camera = camera; self.screen = screen }
    }
    private let people: [Person]
    /// Delay before a personal call's peer picks up (in units of `pace`).
    private let answerAfter: Double
    private var callID = ""
    private var localIdentity = ""
    private var localAttributes: [String: String] = [:]
    private var peers: [String: DemoPeer] = [:]
    /// The keys of everyone who was in the room: a peer back after my reconnect is the same device with the same keys.
    private var cryptos: [String: CallCrypto] = [:]
    private var tasks: [Task<Void, Never>] = []
    /// The demo's people take others being added to the call (`CallKeyAttributes.party`) and name them back.
    public var takesAdding = false
    private(set) public var connected = false
    private(set) public var frameKeys: [String: (index: Int, key: Data)] = [:]
    public private(set) var microphone = true
    public private(set) var camera = false
    public private(set) var screen = false
    /// The demo offers «Две камеры» on any device: the pictures are drawn (CallDualDemo).
    public var dualCameraSupported = true
    public private(set) var dualLarge: CallCameraSide?

    private final class DemoPeer {
        let identity: String
        var crypto: CallCrypto
        var attributes: [String: String]
        var mic = true, camera: Bool
        var screen = false
        var sawMyKey = false
        /// My list of the call's people this peer answered last.
        var rosterRead: String?
        /// My frame key as the peer opened it: what it would decrypt my media with.
        var myFrameKey: Data?
        init(identity: String, callID: String, camera: Bool, crypto: CallCrypto? = nil) {
            self.identity = identity; self.crypto = crypto ?? CallCrypto(callID: callID, identity: identity); self.camera = camera
            attributes = [CallKeyAttributes.commitment: self.crypto.commitment]
        }
    }

    /// `people` join a group call one by one; a personal call has one peer who joins after `answerAfter`.
    public init(people: [Person], answerAfter: Double = 2.5, pace: TimeInterval = 1, service: DemoCallService? = nil) {
        self.people = people; self.answerAfter = answerAfter; self.pace = pace
        service?.media = self
    }

    public func connect(url: String, token: String, identity: String, microphone: Bool, camera: Bool) async throws {
        callID = String(token.dropFirst("demo:".count))
        localIdentity = identity
        self.microphone = microphone; self.camera = camera
        screen = false
        // Back in after a drop: the others arrive again, as a new room shows them.
        peers.removeAll()
        connected = true
        for (offset, person) in people.enumerated() {
            let delay = (people.count == 1 ? answerAfter : 0.4 + Double(offset) * 0.6) * pace
            later(delay) { [weak self] in self?.arrive(person) }
        }
        if people.count > 1, pace > 0 { speakLoop(0) }
    }

    public func disconnect() {
        connected = false
        for task in tasks { task.cancel() }
        tasks.removeAll()
    }

    /// The network goes for a moment (tests): the room lets go of this device as LiveKit would.
    public func drop() { onEvent?(.disconnected("Connection lost")) }

    public func setMicrophone(_ on: Bool) async { microphone = on }
    public func setCamera(_ on: Bool) async { camera = on; if !on { dualLarge = nil } }
    public func setDualCamera(large: CallCameraSide?) async { dualLarge = large }
    /// The phone gives up the second camera (tests).
    public func endDual(_ problem: CallDualProblem) { dualLarge = nil; onEvent?(.dualCameraEnded(problem)) }
    public func switchCamera() async {}
    /// The demo has no system question: my screen is shown at once.
    public func setScreen(_ on: Bool) async {
        guard connected else { return }
        screen = on
        onEvent?(.tracks(identity: localIdentity, mic: microphone, camera: camera, screen: on))
    }
    /// A peer starts or stops showing a screen (tests, the demo).
    public func showRemote(_ identity: String, _ on: Bool) {
        guard let peer = peers[identity] else { return }
        peer.screen = on
        onEvent?(.tracks(identity: identity, mic: peer.mic, camera: peer.camera, screen: on))
    }
    public func setSpeaker(_ on: Bool) {}
    /// AirPods are connected (tests; the demo launched with `-demoCallAirPods`): video leaves the sound to them.
    public var headset = DemoCallMedia.airPods
    @discardableResult public func preferSpeaker(_ on: Bool) -> Bool { on && !headset }
    #if DEBUG
    nonisolated public static let airPods = ProcessInfo.processInfo.arguments.contains("-demoCallAirPods")
    #else
    nonisolated public static let airPods = false
    #endif

    public func publish(attributes: [String: String]) async {
        localAttributes = attributes
        for peer in peers.values { react(peer) }
    }

    public func setFrameKey(_ key: Data, index: Int, for identity: String) { frameKeys[identity] = (index, key) }

    /// The admin muted someone: their microphone goes off, and their app says a moderator keeps it off; or gives it back.
    public func muteRemote(_ identity: String, allow: Bool = false) {
        guard let peer = peers[identity] else { return }
        peer.mic = allow
        peer.attributes[CallKeyAttributes.muted] = allow ? nil : "1"
        onEvent?(.tracks(identity: identity, mic: allow, camera: peer.camera, screen: peer.screen))
        onEvent?(.attributes(identity: identity, attributes: peer.attributes))
    }

    /// The admin took someone's sound: their microphone goes off too, and their app says a moderator did it; or gives it back
    /// (the microphone only where no mute of its own holds it).
    public func deafenRemote(_ identity: String, allow: Bool = false) {
        guard let peer = peers[identity] else { return }
        peer.attributes[CallKeyAttributes.deafened] = allow ? nil : "1"
        peer.mic = allow && peer.attributes[CallKeyAttributes.muted] == nil
        onEvent?(.tracks(identity: identity, mic: peer.mic, camera: peer.camera, screen: peer.screen))
        onEvent?(.attributes(identity: identity, attributes: peer.attributes))
    }

    /// What a demo peer decrypts my media with (tests compare it with my current key).
    public func keySeenBy(_ identity: String) -> Data? { peers[identity]?.myFrameKey }
    public var identities: [String] { peers.keys.sorted() }
    /// What this device published about itself last (tests look for a sealed key).
    public var published: [String: String] { localAttributes }

    /// Someone the server puts in the room on its own, following the protocol as a real device would (tests).
    public func admit(_ person: Person, device: String) { arrive(person, device: device, sameKeys: false) }

    /// A peer leaves the room (tests).
    public func leave(_ userID: String) {
        guard let identity = peers.keys.first(where: { CallParticipant.user(of: $0) == userID }) else { return }
        peers[identity] = nil
        onEvent?(.left(identity: identity))
    }

    /// `sameKeys`: a peer back in the room after my reconnect is the same device; one the server admits on its own is not.
    private func arrive(_ person: Person, device: String = "demo", sameKeys: Bool = true) {
        guard connected else { return }
        let identity = "\(person.userID):\(device)"
        let peer = DemoPeer(identity: identity, callID: callID, camera: person.camera, crypto: sameKeys ? cryptos[identity] : nil)
        cryptos[identity] = peer.crypto
        peer.screen = person.screen
        if takesAdding { peer.attributes[CallKeyAttributes.party] = "1" }
        peers[peer.identity] = peer
        onEvent?(.joined(identity: peer.identity, attributes: peer.attributes))
        onEvent?(.tracks(identity: peer.identity, mic: true, camera: person.camera, screen: person.screen))
        react(peer)
    }

    /// The peer's side of the key exchange, run whenever my attributes change.
    private func react(_ peer: DemoPeer) {
        guard connected else { return }
        var changed = false
        if peer.attributes[CallKeyAttributes.publicKey] == nil, localAttributes[CallKeyAttributes.commitment] != nil {
            peer.attributes[CallKeyAttributes.publicKey] = peer.crypto.publicKey.base64EncodedString()
            changed = true
        }
        if let encoded = localAttributes[CallKeyAttributes.publicKey], let key = Data(base64Encoded: encoded),
           CallCrypto.commitment(of: key) == localAttributes[CallKeyAttributes.commitment] {
            if !peer.sawMyKey, let box = try? peer.crypto.seal(for: localIdentity, publicKey: key) {
                peer.sawMyKey = true
                peer.attributes[CallKeyAttributes.box(for: localIdentity)] = CallKeyAttributes.encodeBox(index: peer.crypto.keyIndex, box)
                changed = true
            }
            if let value = localAttributes[CallKeyAttributes.box(for: peer.identity)], let (index, box) = CallKeyAttributes.decodeBox(value) {
                peer.myFrameKey = try? peer.crypto.open(box, from: localIdentity, publicKey: key, index: index)
            }
            // My list of who is in the call: the peer names the same people back, as a real device does before the server
            // is asked to ring them.
            if takesAdding, let value = localAttributes[CallKeyAttributes.roster(for: peer.identity)], value != peer.rosterRead,
               let box = Data(base64Encoded: value), let list = try? peer.crypto.openRoster(box, from: localIdentity, publicKey: key),
               let back = try? peer.crypto.sealRoster(list.users, version: list.version, for: localIdentity, publicKey: key) {
                peer.rosterRead = value
                peer.attributes[CallKeyAttributes.roster(for: localIdentity)] = back.base64EncodedString()
                changed = true
            }
        }
        if changed { onEvent?(.attributes(identity: peer.identity, attributes: peer.attributes)) }
    }

    private func speakLoop(_ step: Int) {
        later(2.5 * pace) { [weak self] in
            guard let self, self.connected else { return }
            let talking = self.peers.keys.sorted()
            if !talking.isEmpty { self.onEvent?(.speaking([talking[step % talking.count]])) }
            self.speakLoop(step + 1)
        }
    }

    private func later(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        tasks.append(Task { @MainActor in
            if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            work()
        })
    }
}

/// A voice room in the demo: the demo's chat server keeps it through the same `call_*` as the real one (`DemoSpaces`); only the room
/// is scripted, and what a moderator does to someone shows in it.
@MainActor public final class DemoVoiceService: CallService {
    private let chat: CallService
    public weak var media: DemoCallMedia?
    public init(chat: CallService) { self.chat = chat }
    public var onFrame: ((CallFrame) -> Void)? { get { chat.onFrame } set { chat.onFrame = newValue } }
    public func start(conversation: String, video: Bool, requestID: String) async throws -> CallInfo { try await chat.start(conversation: conversation, video: video, requestID: requestID) }
    public func get(call: String) async throws -> CallInfo { try await chat.get(call: call) }
    public func join(call: String) async throws -> CallJoin { try await chat.join(call: call) }
    public func decline(call: String, busy: Bool) async throws { try await chat.decline(call: call, busy: busy) }
    public func leave(call: String) async throws { try await chat.leave(call: call) }
    public func end(call: String) async throws { try await chat.end(call: call) }
    public func mute(call: String, identity: String, allow: Bool, deafen: Bool) async throws {
        try await chat.mute(call: call, identity: identity, allow: allow, deafen: deafen)
        if deafen { media?.deafenRemote(identity, allow: allow) } else { media?.muteRemote(identity, allow: allow) }
    }
    public func setApp(call: CallInfo, app: CallApp?) async throws -> CallInfo { try await chat.setApp(call: call, app: app) }
    public func invite(call: String, users: [String]) async throws -> [String] { try await chat.invite(call: call, users: users) }
    public func kick(call: String, user: String) async throws { try await chat.kick(call: call, user: user); media?.leave(user) }
    public func move(call: String, user: String, to: String) async throws { try await chat.move(call: call, user: user, to: to); media?.leave(user) }
}
