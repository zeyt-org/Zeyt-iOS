import Foundation
import CryptoKit
import os

/// Server operations of calls: `call_*` over the chat socket (`ChatCallService`) or the demo.
@MainActor public protocol CallService: AnyObject {
    /// `{"type":"call"}` frames about calls of this account.
    var onFrame: ((CallFrame) -> Void)? { get set }
    func start(conversation: String, video: Bool, requestID: String) async throws -> CallInfo
    /// `call_get`: how the call stands on the server. Asking for a call that rings here also tells the server it does.
    func get(call: String) async throws -> CallInfo
    func join(call: String) async throws -> CallJoin
    func decline(call: String, busy: Bool) async throws
    func leave(call: String) async throws
    func end(call: String) async throws
    /// `call_mute`: turns someone's microphone off for the rest of the call, or gives it back (`allow`). With `deafen` it is their
    /// sound instead: they hear nobody and say nothing (`call_deafen` in `ready`).
    func mute(call: String, identity: String, allow: Bool, deafen: Bool) async throws
    /// `call_app`: the app of a group's video chat, the message that carries it; nil stops it. The video chat as it is now.
    func setApp(call: CallInfo, app: CallApp?) async throws -> CallInfo
    /// `call_invite`: calls members of the group into its video chat; those who were told.
    func invite(call: String, users: [String]) async throws -> [String]
    /// `call_add`: calls more people into a personal call, which becomes a call of its own list of people.
    func add(call: String, users: [String]) async throws -> CallAdded
    /// `call_group`: a call placed to several people at once; no call comes of it when nobody can be rung.
    func group(users: [String], video: Bool, requestID: String) async throws -> CallAdded
    /// A voice room: `MANAGE_CALLS` takes someone out, or sends them to another room.
    func kick(call: String, user: String) async throws
    func move(call: String, user: String, to: String) async throws
    /// The call's MLS group: this device's key package — whether it is to create the group;
    /// the group of epoch 0 it created; a commit of an epoch (`stale_epoch` when another was taken); an epoch applied.
    func mlsKeyPackage(call: String, generation: UInt32, keyPackage: Data) async throws -> CallMlsCreate
    func mlsGroup(call: String, generation: UInt32, groupInfo: Data) async throws -> UInt64
    func mlsCommit(call: String, generation: UInt32, epoch: UInt64, commit: Data, welcome: Data?) async throws -> UInt64
    func mlsReady(call: String, generation: UInt32, epoch: UInt64) async throws
    /// `call_mls_failed`: the group broke here; the server resets it for everyone.
    func mlsFailed(call: String, generation: UInt32) async throws
    /// `call_mls_part`: a part of a field an event brought without its bytes, from `offset` on.
    func mlsPart(call: String, blob: String, offset: Int) async throws -> Data
}

public extension CallService {
    /// A service that knows no such calls adds nobody.
    func add(call: String, users: [String]) async throws -> CallAdded { throw CallAddError.unavailable }
    func group(users: [String], video: Bool, requestID: String) async throws -> CallAdded { throw CallAddError.unavailable }
    /// A service without MLS calls (the demo, earlier tests): the call keeps the pairwise keys.
    func mlsKeyPackage(call: String, generation: UInt32, keyPackage: Data) async throws -> CallMlsCreate { throw CallMlsError.unavailable }
    func mlsGroup(call: String, generation: UInt32, groupInfo: Data) async throws -> UInt64 { throw CallMlsError.unavailable }
    func mlsCommit(call: String, generation: UInt32, epoch: UInt64, commit: Data, welcome: Data?) async throws -> UInt64 { throw CallMlsError.unavailable }
    func mlsReady(call: String, generation: UInt32, epoch: UInt64) async throws { throw CallMlsError.unavailable }
    func mlsFailed(call: String, generation: UInt32) async throws { throw CallMlsError.unavailable }
    func mlsPart(call: String, blob: String, offset: Int) async throws -> Data { throw CallMlsError.unavailable }
}

/// Why nobody was added (`CallStore.add`): the call, the app or the server does not take it now, or someone in the call
/// did not confirm the newcomers in time.
public enum CallAddError: Error, Equatable, Sendable { case unavailable, unconfirmed }

public enum CallMediaEvent: Equatable, Sendable {
    case reconnecting
    case reconnected
    case disconnected(String?)
    case joined(identity: String, attributes: [String: String])
    case left(identity: String)
    case attributes(identity: String, attributes: [String: String])
    /// `screen`: they show their screen. Rooms that do not tell (the Mac's, which asks its room itself) leave it off.
    case tracks(identity: String, mic: Bool, camera: Bool, screen: Bool = false)
    case speaking(Set<String>)
    case quality(identity: String, CallQuality)
    /// Whether the room lets this device publish a microphone now: a moderator's mute takes it away.
    case microphoneAllowed(Bool)
    /// Whether the room lets this device hear the others: a moderator's «Отключить звук» takes it away.
    case soundAllowed(Bool)
    /// The microphone I turned on is not in the room after every try: refused (`denied`), or the audio would not start. The other
    /// side hears nothing, so the button goes off and the screen says why.
    case microphoneFailed(denied: Bool)
    /// Two cameras became one by themselves (`CallMedia.setDualCamera`); my camera goes on.
    case dualCameraEnded(CallDualProblem)
}

public extension CallMedia {
    func connect(_ join: CallJoin, microphone: Bool, camera: Bool) async throws {
        try await connect(url: join.url, token: join.token, identity: join.identity, microphone: microphone, camera: camera)
    }
}

public extension CallMedia {
    /// A room that shows no screens through the store (the Mac's has its own way).
    func setScreen(_ on: Bool) async {}
    /// Rooms that do not say (the demo, tests): no H.265 shown, the camera's codec not theirs to choose.
    var decodesH265: Bool { false }
    /// Rooms that do not know what is connected (the Mac's, tests) do as they are told.
    @discardableResult func preferSpeaker(_ on: Bool) -> Bool { setSpeaker(on); return on }
    func setCameraCodec(h265: Bool) async {}
    /// Rooms with one camera at a time (the Mac's, tests).
    var dualCameraSupported: Bool { false }
    func setDualCamera(large: CallCameraSide?) async {}
}

/// The media room: LiveKit in the app (`Sources/UI/Calls`), a scripted room in the demo and tests.
@MainActor public protocol CallMedia: AnyObject {
    var onEvent: ((CallMediaEvent) -> Void)? { get set }
    func connect(url: String, token: String, identity: String, microphone: Bool, camera: Bool) async throws
    /// The join as the server gave it, relays included; rooms without relays connect by `connect(url:…)`.
    func connect(_ join: CallJoin, microphone: Bool, camera: Bool) async throws
    func disconnect()
    func setMicrophone(_ on: Bool) async
    func setCamera(_ on: Bool) async
    func switchCamera() async
    /// Shows my screen to the call, or stops. The room says whether it began (`tracks`): on the iPhone the system asks first.
    func setScreen(_ on: Bool) async
    /// The person's choice: the speaker even over a headset, or off it.
    func setSpeaker(_ on: Bool)
    /// The call's own default (video wants the speaker rather than the earpiece): a headset or a car keeps the sound. Whether the
    /// speaker is what plays.
    @discardableResult func preferSpeaker(_ on: Bool) -> Bool
    /// Replaces everything this device publishes about itself: its keys.
    func publish(attributes: [String: String]) async
    /// The key that decrypts `identity`'s frames; for my own identity, the key my frames are encrypted with.
    func setFrameKey(_ key: Data, index: Int, for identity: String)
    /// This device decodes H.265 in hardware: it says so to the room (`CallKeyAttributes.videoH265`).
    var decodesH265: Bool { get }
    /// The camera's codec as the room allows: H.265 if this device codes it in hardware and `h265`,
    /// else H.264. A camera already in the room on the other one goes out again on this one.
    func setCameraCodec(h265: Bool) async
    /// This device can run its front and rear cameras at once.
    var dualCameraSupported: Bool { get }
    /// Both cameras in my one picture, with this one large; nil: one camera again. Turning the camera off ends it too, and a room
    /// come back into after a drop goes on with it.
    func setDualCamera(large: CallCameraSide?) async
}

/// One call on this device, from the first ring to the last status line.
@MainActor public final class CallStore {
    public var onChange: (() -> Void)?
    /// The call is over and its last status has been on screen long enough.
    public var onFinish: (() -> Void)?
    /// Chat user ID → name and photo, with the hidden-name rule the chat already applies.
    public var resolve: (String) -> CallPerson? = { _ in nil }

    /// A personal call becomes `party` once people are added to it, and stays one.
    public private(set) var kind: CallKind
    public private(set) var conversationID: String
    public let selfID: String
    /// The other person of a personal call, when known (whom I call, who calls me): nobody else takes part in it.
    public let peerID: String?
    public private(set) var title: String
    public let avatarURL: String?
    public private(set) var call: CallInfo?
    public private(set) var phase: CallPhase
    /// The call was placed or answered with video, or someone turned a camera on since.
    public private(set) var video: Bool
    public private(set) var local: CallParticipant
    /// Everyone else in the room, in the order they came.
    public private(set) var remotes: [CallParticipant] = []
    public private(set) var speakerOn: Bool
    public private(set) var frontCamera = true
    /// Both my cameras are in my picture, and this one is large («Две камеры»); nil with one camera.
    public private(set) var dualLarge: CallCameraSide?
    public private(set) var connectedAt: Date?
    /// How long the call lasted, once it ended after connecting.
    public private(set) var lasted: TimeInterval?
    /// The four emoji both sides compare; empty until a peer's key is verified.
    public private(set) var emoji: [String] = []
    /// Every peer in the room has a verified key and has sent me its frame key.
    public private(set) var secure = false
    /// A short explanation for the last status line («Не удалось защитить звонок»).
    public private(set) var notice: String?
    /// My microphone could not be turned on (`MicrophoneProblem`); the screen tells me once, then it is cleared.
    public var microphoneProblem: MicrophoneProblem?
    /// Two cameras became one by themselves; the screen tells me once, then it is cleared.
    public var dualProblem: CallDualProblem?
    /// Group: the reader may start, end and moderate video chats (`MANAGE_CALLS`).
    public private(set) var canManage: Bool
    /// The server takes a moderator's «Отключить звук» (`call_deafen` in `ready`); without it the action is not offered.
    public var canDeafen = false
    /// The server takes `call_add` and this app says it takes such calls: the room hears it (`CallKeyAttributes.party`), and
    /// people may be added once everyone in it says the same.
    public var canAddPeople = false {
        didSet {
            guard canAddPeople != oldValue else { return }
            attributes[CallKeyAttributes.party] = canAddPeople ? "1" : nil
            if crypto != nil, !phase.ended { publish() }
        }
    }
    /// Those in the room have this long to confirm the people I add, before the server is asked to ring them.
    public var addTimeout: TimeInterval = 6
    /// The call ended by this device's choice (hang up, decline), not by the peer, the server or the network.
    public private(set) var endedHere = false
    public var minimized = false { didSet { if oldValue != minimized { changed() } } }

    public var ringTimeout: TimeInterval = 60
    /// A new frame key reaches the others before my frames use it. The SDK keeps one key per sender, so each receiver loses my
    /// frames from the moment it has the new key until I switch: as short as the key's way through the room.
    public var keyActivationDelay: TimeInterval = 0.3
    /// People who come and go together share one new key: each change of key costs everyone a moment of sound.
    public var rotationDelay: TimeInterval = 0.3
    /// The last one in the room without H.265 left: the camera goes back to H.265 after this long with nobody like them coming in,
    /// so that someone dropping and coming back does not switch it twice.
    public var h265ReturnDelay: TimeInterval = 5
    /// How long this device tries to come back into a room that let go of it (no network), with a new ticket each time.
    public var rejoinWindow: TimeInterval = 30
    public var linger: TimeInterval = 1.6
    /// «Линия занята» stays longer: it is the caller's only word of why nothing rang, and 1.6 s pass before a phone on its way
    /// to the ear is looked at again. The screen has «Закрыть» for those who read it sooner.
    public var busyLinger: TimeInterval = 5
    /// A call of mine that the person did not take (`offersNext`) stays on screen this long, for what to do next to be chosen
    /// there. Set by an app whose screen offers it; without it such a call leaves as any other. Read as the call ends.
    public var choiceLinger: TimeInterval?
    /// The other person of a personal call is gone from the room: this long for their app to come back (the server waits 30 s).
    public var peerLossTimeout: TimeInterval = 40
    /// From `call_join` to a connected room; past it the call fails here instead of waiting on «Соединение…».
    public var connectTimeout: TimeInterval = 25
    /// A room that would not open is tried again within `connectTimeout`, this long after the first failure and twice as long
    /// after the second: one lost handshake (a network changing as the call is answered) must not end the call for both.
    public var connectRetryDelay: TimeInterval = 1
    /// The other person answered and has this long to come into the room. Their own app gives up after `connectTimeout`; one that
    /// died just then says nothing, and the server would notice only in about a minute of «Соединение…» here.
    public var answerTimeout: TimeInterval = 30
    /// The other person of a personal call is in the room and our keys have this long to meet; past it the call fails instead of
    /// staying on «Соединение…» for good (a lost attribute, an app that stopped halfway).
    public var keyTimeout: TimeInterval = 30
    /// While someone in the room has not keyed me, my attributes go out again this often (`resendUntilKeyed`).
    public var resendInterval: TimeInterval = 2
    /// At most this many resends in a row; the call fails on `keyTimeout` before they run out.
    public var maxResends = 20
    /// The room closes the moment the call ends on the server, a little before the frame that says so: this long for the frame,
    /// then the server is asked (`lookupTimeout` at most) before the call counts as lost.
    public var disconnectGrace: TimeInterval = 2
    public var lookupTimeout: TimeInterval = 4
    /// A hang-up or decline the server did not get (no network just then) is sent again after this, then twice as long, and so on.
    public var stepRetryDelay: TimeInterval = 2

    private let service: CallService
    private let media: CallMedia
    /// I placed it to one person, whatever it became since.
    private let placedToOne: Bool
    private var crypto: CallCrypto?
    private var attributes: [String: String] = [:]
    /// Every attribute this device published in the call. The media server keeps one until it is sent empty, so those no longer
    /// in `attributes` go out empty: a key sealed for someone who left would otherwise wait for them in the room, and when they
    /// came back with new keys of their own it would not open.
    private var publishedKeys: Set<String> = []
    private var publishing: Task<Void, Never>?
    private var publishDue = false
    private var peers: [String: Peer] = [:]
    private var revealed = false
    /// Resends since the room was last keyed, and the stamp of the latest one (`CallKeyAttributes.resend`), which only grows.
    private var resends = 0
    private var resendStamp = 0
    /// The commitment the other person of a personal call showed first: another one later, from any device, is someone else.
    private var peerCommitment: String?
    /// The other person of a personal call left the room once: a new commitment from them then is a restarted app, not a stranger.
    private var peerLeft = false
    /// A call people were added to. Who comes into the room is decided here, not by
    /// the server: `roster` are the people I admit — whom I added myself, or whom someone already in the call vouched for
    /// with a list sealed for me. Anyone else in the room is not there for me: no key is sealed for them.
    private var roster: Set<String> = []
    /// My list's number, growing with each change; and the highest one read from each participant, so an old list played
    /// back changes nothing.
    private var rosterVersion = 0
    private var rosterSeen: [String: Int] = [:]
    /// Whom each participant's latest list names: someone I add is rung only once everyone in the room names them.
    private var vouched: [String: Set<String>] = [:]
    /// The key each person came with: another one under the same name, while they are in the call, is someone else.
    private var pins: [String: String] = [:]
    /// In the room and not on my list, with what they published: let in if a list names them later.
    private var waiting: [String: [String: String]] = [:]
    /// In the room under a name whose key I hold another of, or after the server said they left: ignored until they go.
    private var rejected: Set<String> = []
    /// Whom the server's last word had in the call: someone it then drops is off my list (it may take people out, never in).
    private var confirmed: Set<String> = []
    /// Who was on my list and went: they come back by themselves while the call goes on, so the server's
    /// word that they are in it again is enough for them — and for nobody who never was on my list.
    private var former: Set<String> = []
    /// Whom a call placed to several people is for, until the server has it.
    private var invited: [String] = []
    /// I came back into this call by myself (`init(returning:)`): whether anyone in it lets me in is still to be seen.
    private var returning = false
    /// Who called me into this call, until their list of its people reached me. Should they leave before it does (they hung
    /// up while it still rang for me), nobody in the room would be there for me: the people are then taken from the
    /// server's word, as when coming back (`heed`).
    private var invitedBy: String?
    /// Who could not be rung when the call was placed, for the screen to say.
    public private(set) var refusals: [CallAdded.Refusal] = []
    /// Someone who had left is in the call again: the screen says so.
    public var onReturn: ((String) -> Void)?
    /// The room let this device publish a microphone at some point: losing it then is a moderator's mute.
    private var hadMicrophone = false
    /// What the camera was last told (`chooseCodec`): H.265 until someone in the room lacks it.
    private var cameraH265 = true
    private var timers: [String: Task<Void, Never>] = [:]
    /// The pairwise exchange (`CallKeying`): it runs in every call, as rooms with earlier builds need it.
    private lazy var pairwise = PairwiseKeying(store: self)
    /// The call's MLS group where the server and this app take MLS calls.
    private(set) var mls: MlsKeying?
    /// Which keys the media takes now: MLS once everyone in the room says `call.mls`.
    public private(set) var keyMode: CallKeyMode = .pairwise
    /// The server said `call_mls` and this app has the group (`mlsGroupMaker`): the room hears it (`CallKeyAttributes.mls`).
    public var canMls = false
    /// Makes the call's MLS group: `CallGroup` of ZeytCrypto in the apps, a fake in tests.
    public var mlsGroupMaker: CallMlsGroupMaker?
    /// The random wait before committing the server's proposals.
    public var mlsCommitDelay: ClosedRange<TimeInterval> = 0...0.15
    /// How long a commit of mine waits for its epoch's `mls_commit` before the group is given up.
    public var mlsLateWait: TimeInterval = 5
    /// A newcomer to a group of more than this many devices updates its path after a random wait in `mlsUpdateDelay` (4a).
    public var mlsUpdateOver = 8
    public var mlsUpdateDelay: ClosedRange<TimeInterval> = 0...1
    /// The latest pairwise key of each identity (mine: the one my frames go with): what the media takes back once MLS steps aside.
    private var pairwiseKeys: [String: (key: Data, index: Int)] = [:]
    /// What the media holds now for each identity, from either keying.
    private var installed: [String: (key: Data, index: Int)] = [:]
    /// The highest `call.mls.m` number read from each participant, and those that did not open yet.
    private var mlsRosterSeen: [String: Int] = [:]
    private var unreadMlsRosters: [String: String] = [:]

    private struct Peer {
        var commitment: String?
        var publicKey: Data?
        var box: String?
        var keyed = false
        /// Their latest resend stamp: a new one means they still miss something of mine.
        var resend: String?
        /// Whether they show H.265 (`CallKeyAttributes.videoH265`); unknown until their keys come, the attribute travelling with them.
        var h265: Bool?
        /// Whether their app takes people being added (`CallKeyAttributes.party`).
        var party = false
        /// The sealed list of theirs I read last.
        var roster: String?
        /// Whether their app takes MLS calls (`CallKeyAttributes.mls`); unknown until their keys come.
        var mls: Bool?
    }

    /// A personal call I place to `peer`, or the video chat of a group I start or join (`call` when it already runs).
    public init(placing kind: CallKind, conversation: String, title: String, avatarURL: String?, video: Bool, call: CallInfo? = nil,
                selfID: String, peer: String? = nil, canManage: Bool = false, microphone: Bool = true, service: CallService, media: CallMedia) {
        self.kind = kind; conversationID = conversation; self.title = title; self.avatarURL = avatarURL; self.video = video
        self.call = call; self.selfID = selfID; peerID = kind == .direct ? peer : nil; self.canManage = canManage; self.service = service; self.media = media
        placedToOne = kind == .direct
        phase = kind == .direct ? .outgoing : .connecting
        local = CallParticipant(id: "", userID: selfID, name: Strings.Chat.you, isLocal: true, micOn: microphone, cameraOn: video)
        speakerOn = video || kind != .direct
        wire()
    }

    /// A call I place to several people at once (`call_group`): it rings each of them and is a talk from the first answer.
    /// They are the people I admit to it.
    public init(calling users: [String], title: String, video: Bool, selfID: String, service: CallService, media: CallMedia) {
        kind = .party; conversationID = ""; self.title = title; avatarURL = nil; self.video = video
        call = nil; self.selfID = selfID; peerID = nil; canManage = false; self.service = service; self.media = media
        placedToOne = false
        phase = .outgoing
        local = CallParticipant(id: "", userID: selfID, name: Strings.Chat.you, isLocal: true, micOn: true, cameraOn: video)
        speakerOn = true
        invited = users.filter { $0 != selfID }
        roster = Set(invited)
        wire()
    }

    /// A call people were added to that I come back into while it goes on: I had left it, or did not take it when it rang.
    /// Nobody vouches for who is in it now, so its people are taken from the server's word — the price of coming back
    /// without being called.
    public init(returning call: CallInfo, title: String, selfID: String, service: CallService, media: CallMedia) {
        kind = .party; conversationID = call.conversation_id; self.title = title; avatarURL = nil; video = call.video
        self.call = call; self.selfID = selfID; peerID = nil; canManage = false; self.service = service; self.media = media
        placedToOne = false
        phase = .connecting
        local = CallParticipant(id: "", userID: selfID, name: Strings.Chat.you, isLocal: true, micOn: true, cameraOn: false)
        speakerOn = true
        wire()
        comeBack(call)
    }

    /// The same, before the server has said how that call stands: its screen is up and says «Соединение…» while the call is asked
    /// for. Then either `found` and `begin()`, or `lost`; `video` is what the screen knows of the call meanwhile.
    public init(seeking title: String, video: Bool, selfID: String, service: CallService, media: CallMedia) {
        kind = .party; conversationID = ""; self.title = title; avatarURL = nil; self.video = video
        call = nil; self.selfID = selfID; peerID = nil; canManage = false; self.service = service; self.media = media
        placedToOne = false
        phase = .connecting
        local = CallParticipant(id: "", userID: selfID, name: Strings.Chat.you, isLocal: true, micOn: true, cameraOn: false)
        speakerOn = true
        wire()
    }

    /// The call sought (`init(seeking:)`) goes on: I am coming back into it.
    public func found(_ call: CallInfo, title: String) {
        guard self.call == nil, !phase.ended else { return }
        conversationID = call.conversation_id; self.title = title; video = call.video
        self.call = call
        comeBack(call)
        changed()
    }

    /// Nobody could say how the call sought stands: there was no connection in time.
    public func lost(_ error: Error) {
        guard call == nil else { return }
        finish(.failed, notice: (error as? ChatError)?.message)
    }

    private func comeBack(_ call: CallInfo) {
        roster = Set(((call.people ?? []) + (call.ringing ?? [])).map(\.id)).subtracting([selfID])
        confirmed = roster
        returning = true
    }

    /// A personal call ringing on this device, or a call I am added to: `from` is who added me, the one person I admit to it
    /// until their list names the others.
    public init(incoming call: CallInfo, title: String, avatarURL: String?, selfID: String, from: String? = nil, service: CallService, media: CallMedia) {
        kind = call.kind; conversationID = call.conversation_id; self.title = title; self.avatarURL = avatarURL; video = call.video
        self.call = call; self.selfID = selfID; peerID = from ?? call.created_by; canManage = false; self.service = service; self.media = media
        placedToOne = false
        if call.kind == .party { roster = [from ?? call.created_by]; invitedBy = from ?? call.created_by }
        phase = .incoming
        local = CallParticipant(id: "", userID: selfID, name: Strings.Chat.you, isLocal: true, micOn: true, cameraOn: call.video)
        speakerOn = call.video
        wire()
        // The server ends an unanswered call after 45 s and says so; a phone the frame did not reach (a socket dead in the underground)
        // stops ringing on its own all the same. `ringTimeout` is read once whoever made the store had the moment to set it.
        timers["ring"] = Task { @MainActor [weak self] in
            guard let wait = self?.ringTimeout else { return }
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.ringExpired()
        }
    }

    private func wire() {
        service.onFrame = { [weak self] frame in self?.handle(frame) }
        media.onEvent = { [weak self] event in self?.handle(event) }
        speakerOn = media.preferSpeaker(speakerOn)
    }

    // MARK: - What the screen shows

    /// A room people come into, a group's video chat or a voice room: not a call between two.
    public var isGroup: Bool { kind != .direct }
    public var isVoice: Bool { kind == .voice }
    /// A voice room lets one turn on only what `SPEAK` and `VIDEO` allow; the media server holds to the same.
    public var maySpeak = true
    public var mayShow = true
    /// My rights in the voice room changed while I am in it: the buttons follow, and what I may no longer send is turned off.
    public func setRights(manage: Bool, speak: Bool, show: Bool) {
        guard !phase.ended, manage != canManage || speak != maySpeak || show != mayShow else { return }
        canManage = manage; maySpeak = speak; mayShow = show
        if !speak, local.micOn { toggleMicrophone() }
        if !show, local.cameraOn { toggleCamera() }
        if !show, local.screenOn { toggleScreen() }
        changed()
    }
    /// The other person of a personal call.
    public var peer: CallParticipant? { remotes.first }
    public var everyone: [CallParticipant] { [local] + remotes }
    /// What the video chat opened together.
    public var app: CallApp? { !phase.ended ? call?.app : nil }
    /// Nothing runs yet, or what runs is mine, an admin's to change, of a deleted account, or a personal call's, where the
    /// two are equals.
    public var mayChangeApp: Bool { app.map { !isGroup || $0.started_by.isEmpty || $0.started_by == selfID || canManage } ?? true }

    /// Starts, changes or stops (nil) the video chat's app; the error is the caller's to show.
    public func setApp(_ choice: CallApp?) async throws {
        guard let call, !phase.ended else { throw ChatError.server(code: 0, message: isGroup ? Strings.Calls.videoChatAlreadyEnded : Strings.Calls.callAlreadyEnded) }
        guard isGroup || phase == .active else { throw ChatError.server(code: 0, message: Strings.Calls.appAfterAnswer) }
        let updated = try await service.setApp(call: call, app: choice)
        guard self.call?.id == updated.id, !phase.ended else { return }
        self.call = updated
        changed()
    }
    public var anyCamera: Bool { everyone.contains { $0.cameraOn } }
    /// Who shows a screen to me, in the order they came.
    public var presenters: [CallParticipant] { phase.ended ? [] : remotes.filter(\.screenOn) }
    public func elapsed(at now: Date = Date()) -> TimeInterval? { lasted ?? connectedAt.map { now.timeIntervalSince($0) } }
    /// My call to a person who is in another call: the screen says so and offers to write instead. Not a call that rang here
    /// and was answered «занято» by another device of mine.
    public var lineBusy: Bool { phase == .ended(.busy) && notice == nil && call?.created_by == selfID }
    /// My call to one person who did not take it: no answer, declined, busy, or their account takes no calls. The screen offers
    /// what to do instead. Not a call I hung up myself, nor one that broke.
    public var offersNext: Bool {
        guard placedToOne, kind == .direct, !endedHere, notice == nil, lasted == nil, case .ended(let reason) = phase else { return false }
        switch reason {
        case .missed, .declined, .busy, .unavailable: return true
        default: return false
        }
    }
    /// Calling again may reach them. A person whose privacy refuses the call refuses the next one too; the server gives a block
    /// the same word, and so does this.
    public var mayCallAgain: Bool { offersNext && phase != .ended(.unavailable) }
    public func status(at now: Date = Date()) -> String {
        if case .ended = phase, let notice { return notice }
        // A call I am added to says what it is while it rings.
        if kind == .party, phase == .incoming { return Strings.Calls.groupCallIncoming }
        // A call people were added to is still a call, not a video chat.
        return CallText.status(phase, video: video, group: isGroup && kind != .party, connectedFor: elapsed(at: now), voice: isVoice)
    }

    // MARK: - Actions

    /// Places the personal call or starts/joins the video chat.
    public func begin() {
        if kind == .direct || phase == .outgoing { schedule("ring", after: ringTimeout) { [weak self] in self?.ringExpired() } }
        Task { [weak self] in
            guard let self else { return }
            if self.call == nil, self.kind == .party {
                // A call to several people: the same key while the network is away, as a personal call's.
                let requestID = UUID().uuidString
                var attempt = 0
                while self.call == nil {
                    do {
                        let started = try await self.service.group(users: self.invited, video: self.video, requestID: requestID)
                        self.refusals = started.refused ?? []
                        guard let call = started.call else {
                            // Nobody could be rung: busy when that is all it was, otherwise they do not take the call.
                            let busy = !self.refusals.isEmpty && self.refusals.allSatisfy { $0.reason == "busy" }
                            self.finish(busy ? .busy : .unavailable)
                            return
                        }
                        guard !self.phase.ended else { if !call.ended { self.insist { try await $0.leave(call: call.id) } }; return }
                        self.call = call
                        self.roster = Set(started.added ?? self.invited)
                        self.heed(call)
                        self.changed()
                    } catch {
                        guard attempt < 2, !Self.refused(error), !self.phase.ended else { self.finish(.failed, notice: (error as? ChatError)?.message); return }
                        try? await Task.sleep(nanoseconds: UInt64(self.stepRetryDelay * Double(1 << attempt) * 1_000_000_000))
                        attempt += 1
                        if self.phase.ended { return }
                    }
                }
            }
            if self.call == nil {
                // Sent again with the same key while the network is away: the server gives back the call it may have started
                // already, rather than leave it ringing for nobody.
                let requestID = UUID().uuidString
                var attempt = 0
                while self.call == nil {
                    do {
                        let call = try await self.service.start(conversation: self.conversationID, video: self.video, requestID: requestID)
                        // Hung up while the server was starting it: it ends there too.
                        guard !self.phase.ended else { if !call.ended { self.insist { try await $0.end(call: call.id) } }; return }
                        self.call = call
                        if call.ended { self.finish(call.end_reason ?? .failed); return }
                        self.changed()
                    } catch {
                        guard attempt < 2, !Self.refused(error), !self.phase.ended else { self.finish(.failed, notice: (error as? ChatError)?.message); return }
                        try? await Task.sleep(nanoseconds: UInt64(self.stepRetryDelay * Double(1 << attempt) * 1_000_000_000))
                        attempt += 1
                        if self.phase.ended { return }
                    }
                }
            }
            await self.connect()
        }
    }

    public func accept() {
        guard phase == .incoming else { return }
        cancel("ring")
        phase = .connecting
        changed()
        Task { [weak self] in await self?.connect() }
    }

    public func decline() {
        guard phase == .incoming, let call else { return }
        insist { try await $0.decline(call: call.id, busy: false) }
        endedHere = true
        finish(.declined, linger: 0)
    }

    /// Ends a personal call for both, or leaves the video chat.
    public func hangUp() {
        guard !phase.ended else { return }
        if phase == .incoming { decline(); return }
        if let call {
            let group = isGroup
            insist { if group { try await $0.leave(call: call.id) } else { try await $0.end(call: call.id) } }
        }
        endedHere = true
        finish(.hangup, linger: isGroup ? 0 : nil)
    }

    /// The app quits: the call is left (or ended) on the server before the process goes, waiting at most `timeout`. Without
    /// it the server keeps me in a voice room or video chat until its check notices the device gone (20–35 s), and an app
    /// started again at once shows me still inside. An incoming call is not answered here: it goes on ringing elsewhere.
    public func hangUpBeforeQuit(timeout: TimeInterval) async {
        guard !phase.ended, phase != .incoming else { return }
        let call = self.call
        let group = isGroup
        endedHere = true
        finish(.hangup, linger: 0)
        guard let call else { return }
        await withTaskGroup(of: Void.self) { tasks in
            tasks.addTask { @MainActor [service] in
                if group { try? await service.leave(call: call.id) } else { try? await service.end(call: call.id) }
            }
            tasks.addTask { try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)) }
            await tasks.next()
            tasks.cancelAll()
        }
    }

    /// Takes someone out of the voice room, all their devices; they may come back if they still may (`MANAGE_CALLS`).
    public func kick(_ participant: CallParticipant) {
        guard isVoice, canManage, let call, !participant.isLocal else { return }
        Task { [service] in try? await service.kick(call: call.id, user: participant.userID) }
    }
    /// Sends someone to another voice room of the community; their app goes there. The error is the caller's to show.
    public func move(_ participant: CallParticipant, to room: String) async throws {
        guard isVoice, canManage, let call, !participant.isLocal else { return }
        try await service.move(call: call.id, user: participant.userID, to: room)
    }

    /// Ends the video chat for everyone (`MANAGE_CALLS`).
    public func endForAll() {
        guard isGroup, canManage, let call, !phase.ended else { return }
        insist { try await $0.end(call: call.id) }
        endedHere = true
        finish(.endedByAdmin, linger: 0)
    }

    public func toggleMicrophone() {
        // A moderator's mute holds until a moderator gives the microphone back.
        if (!maySpeak || local.micLocked || local.deafened) && !local.micOn { return }
        local.micOn.toggle()
        let on = local.micOn
        changed()
        Task { [media] in await media.setMicrophone(on) }
    }

    public func toggleCamera() {
        if !mayShow && !local.cameraOn { return }
        local.cameraOn.toggle()
        let on = local.cameraOn
        if !on { dualLarge = nil }
        if on && !video { video = true; if !speakerOn { speakerOn = media.preferSpeaker(true) } }
        changed()
        Task { [media] in await media.setCamera(on) }
    }

    /// «Показать экран». Nothing changes here yet: the system asks the person first, and the room reports the screen once it
    /// is shown (`tracks`), or never if they chose not to.
    public func toggleScreen() {
        guard phase == .active || phase == .reconnecting else { return }
        if !mayShow && !local.screenOn { return }
        let on = !local.screenOn
        Task { [media] in await media.setScreen(on) }
    }

    public var dualOn: Bool { dualLarge != nil }
    /// «Две камеры» may be turned on, or is on: a phone that runs both, in a call that goes on, with my camera on and nobody's
    /// screen shown (mine is a second picture to code, and beside another's the cameras are small).
    public var dualOffered: Bool {
        dualOn || (media.dualCameraSupported && phase == .active && mayShow && local.cameraOn && !local.screenOn && presenters.isEmpty)
    }

    /// Both cameras in my picture, the rear one large, or one camera again.
    public func toggleDual() {
        guard dualOffered else { return }
        setDual(dualOn ? nil : .rear)
    }

    /// The large picture and the small one change places.
    public func swapDual() {
        guard let large = dualLarge else { return }
        setDual(large.other)
    }

    private func setDual(_ large: CallCameraSide?) {
        dualLarge = large
        changed()
        // What is wanted by the time it runs: quick taps end on the last of them.
        Task { [weak self, media] in if let self { await media.setDualCamera(large: self.dualLarge) } }
    }

    public func flipCamera() {
        guard local.cameraOn else { return }
        // With both on there is no other camera to go to: the other one becomes the large.
        if dualOn { swapDual(); return }
        frontCamera.toggle()
        changed()
        Task { [media] in await media.switchCamera() }
    }

    public func toggleSpeaker() {
        speakerOn.toggle()
        media.setSpeaker(speakerOn)
        changed()
    }

    /// The sound moved to the speaker or off it by itself (the system's panel, AirPods put in): only the button follows.
    public func speakerMoved(_ on: Bool) {
        guard speakerOn != on, !phase.ended else { return }
        speakerOn = on
        changed()
    }

    /// Calls members of the group into this video chat: how many were told. Nobody
    /// who is here already is asked: the server cannot tell who is in the room.
    public func invite(_ users: [String]) async throws -> Int {
        guard isGroup, kind != .party, let call else { return 0 }
        let here = Set(everyone.map(\.userID))
        let asked = users.filter { !here.contains($0) && $0 != selfID }
        guard !asked.isEmpty else { return 0 }
        return try await service.invite(call: call.id, users: asked).count
    }

    /// Whom the call rings now (a call people were added to).
    public var ringing: [VoicePerson] { phase.ended ? [] : call?.ringing ?? [] }

    /// People may be added now: a personal call that is going, protected, with nothing opened in it, or a call people were
    /// added to already — when the server and everyone in the room take such calls.
    public var mayAdd: Bool {
        guard canAddPeople, crypto != nil, phase == .active, secure, app == nil else { return false }
        guard remotes.allSatisfy({ peers[$0.id]?.party == true }) else { return false }
        return kind == .party || (kind == .direct && !remotes.isEmpty)
    }

    /// Calls more people into this call. They go on my list first, sealed for
    /// everyone in the room; the server is asked to ring them only once each of those names them back — so nobody is in the
    /// room before those in it know to let them in, and the server alone can put nobody there. Who could not be called is in
    /// the answer; the error is the caller's to show.
    public func add(_ users: [String]) async throws -> CallAdded {
        guard mayAdd, let call else { throw CallAddError.unavailable }
        let here = Set(remotes.map(\.userID))
        var asked: [String] = []
        for user in users where user != selfID && !here.contains(user) && !asked.contains(user) { asked.append(user) }
        guard !asked.isEmpty else { return CallAdded(call: call) }
        becomeParty()
        let fresh = asked.filter { !roster.contains($0) }
        roster.formUnion(asked)
        former.subtract(asked)
        publishRosters()
        let deadline = Date().addingTimeInterval(addTimeout)
        while !remotes.allSatisfy({ vouched[$0.id]?.isSuperset(of: asked) == true }) {
            guard !phase.ended, Date() < deadline else { withdraw(fresh); throw CallAddError.unconfirmed }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        do {
            let result = try await service.add(call: call.id, users: asked)
            let rung = Set(result.added ?? [])
            withdraw(fresh.filter { !rung.contains($0) })
            if !phase.ended, let fresh = result.call, self.call?.id == fresh.id {
                self.call = fresh
                heed(fresh)
                changed()
            }
            return result
        } catch {
            withdraw(fresh)
            throw error
        }
    }

    /// Mutes someone in the video chat (`MANAGE_CALLS`): the server turns their microphone off and it stays off until a
    /// moderator gives it back, which the same action does for someone muted already.
    public func mute(_ participant: CallParticipant) {
        guard isGroup, canManage, let call, !participant.isLocal else { return }
        let allow = participant.micLocked
        Task { [service] in try? await service.mute(call: call.id, identity: participant.id, allow: allow, deafen: false) }
    }

    /// Takes someone's sound in the video chat or voice room (`MANAGE_CALLS`, Discord's server deafen): they hear nobody and say
    /// nothing until a moderator gives it back, which the same action does for someone deafened already.
    public func deafen(_ participant: CallParticipant) {
        guard isGroup, canManage, canDeafen, let call, !participant.isLocal else { return }
        let allow = participant.deafened
        Task { [service] in try? await service.mute(call: call.id, identity: participant.id, allow: allow, deafen: true) }
    }

    // MARK: - Server events

    /// Asks the server how the call stands: a call that rings here is confirmed to it (else a push rings the phone too), and one
    /// that ended while no frame could reach this device (a phone a push woke, a socket that was down) ends here as well.
    public func check() {
        guard let call, !phase.ended else { return }
        Task { [weak self, service] in
            guard let fresh = try? await service.get(call: call.id) else { return }
            self?.settle(with: fresh)
        }
    }

    /// The call as the server has it now.
    private func settle(with fresh: CallInfo) {
        guard let call, fresh.id == call.id, !phase.ended else { return }
        self.call = fresh
        if fresh.ended { finish(fresh.end_reason ?? .hangup, linger: phase == .incoming ? 0 : nil); return }
        if kind == .direct, phase == .incoming, fresh.state == "active" { finish(.answeredElsewhere, linger: 0); return }
        // A call people were added to: how I stand in it. Taken on another device of mine, or no longer mine at all.
        if fresh.kind == .party, let mine = fresh.mine {
            if phase == .incoming, mine != "ringing" { finish(mine == "joined" || mine == "lost" ? .answeredElsewhere : .missed, linger: 0); return }
            if !["ringing", "joined", "lost"].contains(mine) { finish(.hangup, linger: 0); return }
        }
        heed(fresh)
        changed()
    }

    public func handle(_ frame: CallFrame) {
        guard let call, frame.call.id == call.id, !phase.ended else { return }
        self.call = frame.call
        switch frame.event {
        case "accepted" where kind == .direct:
            if phase == .incoming { finish(.answeredElsewhere, linger: 0); return }
            if phase == .outgoing {
                cancel("ring"); phase = .connecting
                if remotes.isEmpty { schedule("answer", after: answerTimeout) { [weak self] in self?.finish(.failed) } }
            }
        case "accepted" where frame.call.kind == .party:
            // Sent to my devices only: the call I am added to was answered on another one.
            if phase == .incoming { finish(.answeredElsewhere, linger: 0); return }
        case "dismissed":
            // I am out of the call people were added to: unanswered or declined elsewhere while it rang here; or the server let
            // go of me while this device was away from the room for too long.
            if phase == .incoming { finish(frame.reason == "missed" ? .missed : .declined, linger: 0) } else { finish(.hangup) }
            return
        case "ended":
            // A call that only rang here leaves at once: its last line is for a call that was on screen as mine.
            finish(frame.call.end_reason ?? .hangup, linger: phase == .incoming ? 0 : nil)
            return
        default:
            break
        }
        heed(frame.call)
        changed()
    }

    // MARK: - A call people were added to

    /// From a call of two to one of its own list of people: whoever is in it stays on the list with the key they showed.
    private func becomeParty() {
        guard kind == .direct else { return }
        kind = .party
        if let peerID { roster.insert(peerID) }
        if let peerID, let peerCommitment { pins[peerID] = peerCommitment }
        for remote in remotes {
            roster.insert(remote.userID)
            if let commitment = peers[remote.id]?.commitment { pins[remote.userID] = commitment }
        }
        // Whether the other one comes back is no longer what the call hangs on.
        cancel("lost"); cancel("keys"); cancel("answer")
        if phase == .reconnecting, timers["lost-room"] == nil, timers["rejoin"] == nil, crypto != nil { phase = .active }
        trace("звонок стал групповым")
        watchAlone()
    }

    /// What the server says of the call. It may make it a `party` (someone was added while this device was away) and take
    /// people out of it; it puts nobody in: a name appears on my list only from a sealed list or by my own hand.
    private func heed(_ fresh: CallInfo) {
        guard fresh.kind == .party, !phase.ended else { return }
        becomeParty()
        guard let people = fresh.people, let ringing = fresh.ringing else { return }
        // A call I placed to several people is a talk from the first answer, by the server's word: their device shows in the
        // room a moment later, and my own ring must not run out and end the call in between.
        if phase == .outgoing, people.contains(where: { $0.id != selfID }) {
            cancel("ring")
            phase = .active
            connectedAt = connectedAt ?? Date()
        }
        let now = Set((people + ringing).map(\.id))
        if let inviter = invitedBy, phase != .incoming {
            if !rosterSeen.isEmpty {
                invitedBy = nil
            } else if !people.contains(where: { $0.id == inviter }) {
                // Whoever called me in is out of the call and never told me who is in it: the server's word stands in for
                // their list, the price of answering a call its caller has left.
                invitedBy = nil
                roster.remove(inviter)
                roster.formUnion(now.subtracting([selfID]))
                trace("позвавший вышел: состав со слов сервера")
                publishRosters()
                letInWaiting()
            }
        }
        let gone = confirmed.subtracting(now).subtracting([selfID])
        confirmed = now
        // Back by themselves: only whoever was on my list before they went.
        let back = now.filter { former.contains($0) && !roster.contains($0) && $0 != selfID }
        if !back.isEmpty {
            former.subtract(back)
            roster.formUnion(back)
            // Their device may be in the room under the name it had: what it was turned away for is over.
            rejected = rejected.filter { !back.contains(CallParticipant.user(of: $0)) }
            trace("вернулись: \(back.count)")
            publishRosters()
            letInWaiting()
            for user in back.sorted() { onReturn?(user) }
        }
        if !gone.isEmpty {
            former.formUnion(gone.intersection(roster))
            roster.subtract(gone)
            for user in gone { pins[user] = nil }
            // Still in the room after leaving the call: no further key of mine is theirs.
            let lingering = remotes.filter { gone.contains($0.userID) }.map(\.id)
            for identity in lingering { reject(identity) }
            if !lingering.isEmpty { rotateSoon() }
            publishRosters()
        }
        watchAlone()
    }

    /// My list, sealed anew for everyone in the room whose key I hold.
    private func publishRosters() {
        guard kind == .party, crypto != nil else { return }
        rosterVersion += 1
        for remote in remotes { sealRoster(for: remote.id) }
        publishMlsRoster()
        publish()
    }

    private func sealRoster(for identity: String) {
        guard kind == .party, let crypto, let key = peers[identity]?.publicKey else { return }
        if rosterVersion == 0 { rosterVersion = 1 }
        let user = CallParticipant.user(of: identity)
        guard let box = try? crypto.sealRoster(roster.filter { $0 != user }.sorted(), version: rosterVersion, for: identity, publicKey: key) else { return }
        attributes[CallKeyAttributes.roster(for: identity)] = box.base64EncodedString()
    }

    /// People I added whom the server did not ring after all are off my list again.
    private func withdraw(_ users: [String]) {
        guard !users.isEmpty, !phase.ended else { return }
        roster.subtract(users)
        publishRosters()
    }

    /// Names from a participant's list: on mine now, and whoever of them waits in the room comes in.
    private func admit(_ users: [String]) {
        becomeParty()
        let fresh = users.filter { $0 != selfID && !roster.contains($0) }
        guard !fresh.isEmpty else { return }
        roster.formUnion(fresh)
        former.subtract(fresh)
        trace("в составе новые: \(fresh.count)")
        publishRosters()
        letInWaiting()
    }

    /// Whoever waits in the room and is on my list now comes in.
    private func letInWaiting() {
        for (identity, attributes) in waiting where admitsToParty(identity) {
            waiting[identity] = nil
            handle(.joined(identity: identity, attributes: attributes))
        }
    }

    /// Who may be in a call people were added to: someone on my list, one device of theirs at a time.
    private func admitsToParty(_ identity: String) -> Bool {
        let user = CallParticipant.user(of: identity)
        return roster.contains(user) && !remotes.contains { $0.userID == user && $0.id != identity }
    }

    /// Not let in, or no longer: nothing of mine is sealed for them, and what they publish is not read.
    private func reject(_ identity: String) {
        trace("не впускаю \(Self.short(identity))")
        rejected.insert(identity)
        waiting[identity] = nil
        remotes.removeAll { $0.id == identity }
        peers[identity] = nil
        vouched[identity] = nil
        rosterSeen[identity] = nil
        attributes[CallKeyAttributes.box(for: identity)] = nil
        attributes[CallKeyAttributes.roster(for: identity)] = nil
        attributes[CallKeyAttributes.mode(for: identity)] = nil
        mlsRosterSeen[identity] = nil
        unreadMlsRosters[identity] = nil
        publish()
        chooseMode()
        updateSecurity()
        chooseCodec()
    }

    /// Alone in the room of a call people were added to, with nobody still being rung: the server ends such a call, and a
    /// device that did not hear it (its socket was away) leaves on its own after the same wait as for a personal call's peer.
    private func watchAlone() {
        guard kind == .party, !phase.ended, phase != .incoming, phase != .outgoing else { return }
        guard remotes.isEmpty else { cancel("alone"); return }
        guard timers["alone"] == nil else { return }
        schedule("alone", after: peerLossTimeout) { [weak self] in
            guard let self else { return }
            self.timers["alone"] = nil
            guard self.kind == .party, self.remotes.isEmpty, !self.phase.ended else { return }
            if !self.ringing.isEmpty { self.watchAlone(); return }
            self.hangUp()
        }
    }

    // MARK: - Media

    private func connect() async {
        guard let call, !phase.ended else { return }
        schedule("connect", after: connectTimeout) { [weak self] in self?.finish(.failed) }
        var attempt = 0
        while true {
            do {
                let join = try await service.join(call: call.id)
                guard !phase.ended else {
                    let group = isGroup
                    Task { [service] in if group { try? await service.leave(call: call.id) } }
                    return
                }
                local.id = join.identity
                pairwise.start(join: join)
                startMls(join)
                // With the first key, so that whoever sees my keys knows at once what my screen shows.
                if media.decodesH265 { attributes[CallKeyAttributes.videoH265] = "1" }
                try await media.connect(join, microphone: local.micOn, camera: local.cameraOn)
                break
            } catch {
                guard !phase.ended else { return }
                // «Принять» here after the call was taken on another of my devices: it is theirs, not a failure.
                if let error = error as? ChatError, Self.answeredElsewhere(error) { finish(.answeredElsewhere, linger: 0); return }
                // Still within `connectTimeout` (its timer ends the call otherwise): the room is tried again with a new ticket.
                guard attempt < 2, Self.passing(error), timers["connect"] != nil else { finish(.failed, notice: (error as? ChatError)?.message); return }
                media.disconnect()
                attempt += 1
                try? await Task.sleep(nanoseconds: UInt64(connectRetryDelay * Double(attempt) * 1_000_000_000))
                guard !phase.ended else { return }
            }
        }
        cancel("connect")
        guard !phase.ended else { media.disconnect(); return }
        // A call I placed to several people rings until the first of them is in the room.
        if isGroup, phase != .outgoing { phase = .active; connectedAt = connectedAt ?? Date() }
        publish()
        updateSecurity()
        watchReturn()
        changed()
    }

    /// Back in a call by myself, I am let in only by those who knew me in it before I went. When all of them have left
    /// since, the people in it now never heard of me: they would see nobody and I would hear nothing, for as long as I
    /// stayed. So if nobody in the room has given me their key in `keyTimeout`, I leave and say why. An empty room is not
    /// this: `watchAlone` waits for its people.
    private func watchReturn() {
        guard returning, timers["return"] == nil else { return }
        schedule("return", after: keyTimeout) { [weak self] in
            guard let self else { return }
            self.timers["return"] = nil
            guard self.returning, !self.phase.ended else { return }
            if self.remotes.contains(where: { self.peers[$0.id]?.keyed == true }) { self.returning = false; return }
            if self.remotes.isEmpty, self.waiting.isEmpty { self.watchReturn(); return }
            self.trace("никто не впустил обратно")
            self.finish(.failed, notice: Strings.Calls.returnFailed)
        }
    }

    /// The names came after the people did (a video chat's lobby passed before it had its members): `resolve` knows more now.
    public func namesCame() {
        guard !phase.ended else { return }
        var found = false
        for index in remotes.indices {
            guard let person = resolve(remotes[index].userID), person.name != remotes[index].name || person.avatarURL != remotes[index].avatarURL else { continue }
            remotes[index].name = person.name; remotes[index].avatarURL = person.avatarURL
            found = true
        }
        if found { changed() }
    }

    private func handle(_ event: CallMediaEvent) {
        guard !phase.ended else { return }
        switch event {
        case .reconnecting:
            if phase == .active { phase = .reconnecting }
        case .reconnected:
            // Back in a personal call the other person left meanwhile: it waits for them as from their own drop.
            // Someone who came back meanwhile is keyed anew first: `updateSecurity` makes the call active then.
            if phase == .reconnecting, isGroup || (!remotes.isEmpty && secure) { phase = .active }
            // A room rejoined from scratch may have forgotten what this device published: the keys go out again.
            publish()
        case .disconnected(let message):
            // Without a failure the room itself let go of me: a moderator took me out, I lost the right, or I came in elsewhere.
            if isVoice, message == nil { finish(.hangup, notice: Strings.Calls.noLongerInRoom) } else { lost(message) }
            return
        case .microphoneAllowed(let allowed):
            if allowed {
                hadMicrophone = true
                if local.micLocked { local.micLocked = false; attributes[CallKeyAttributes.muted] = nil; publish() }
            } else if hadMicrophone, !local.micLocked {
                // Others see that a moderator did it, and a moderator sees whom to give it back to.
                local.micLocked = true
                local.micOn = false
                attributes[CallKeyAttributes.muted] = "1"
                publish()
                Task { [media] in await media.setMicrophone(false) }
            }
        case .soundAllowed(let allowed):
            // Nobody else is ever kept from hearing: a room that takes it away is a moderator's «Отключить звук».
            guard allowed == local.deafened else { break }
            local.deafened = !allowed
            attributes[CallKeyAttributes.deafened] = allowed ? nil : "1"
            if !allowed && local.micOn {
                local.micOn = false
                Task { [media] in await media.setMicrophone(false) }
            }
            publish()
        case .microphoneFailed(let denied):
            local.micOn = false
            microphoneProblem = denied ? .denied : .failed
        case .dualCameraEnded(let problem):
            guard dualOn else { break }
            dualLarge = nil
            dualProblem = problem
        case .joined(let identity, let attributes):
            guard identity != local.id else { break }
            trace("в комнате: \(Self.short(identity)) с атрибутами: \(Self.names(attributes))")
            // A personal call is the two of us: anyone else the server puts in the room
            // would be handed my key, and the emoji, taken over every key, would still match on both sides.
            if kind == .party {
                // A call people were added to: only those on my list are there for me. Anyone else waits unseen and unkeyed,
                // and comes in if a list names them later (theirs may simply be on its way).
                if rejected.contains(identity) { break }
                guard admitsToParty(identity) else {
                    trace("не в составе: \(Self.short(identity)) ждёт")
                    waiting[identity] = attributes
                    break
                }
            } else if kind == .direct, !admits(identity) { fail(); return }
            cancel("lost")
            cancel("alone")
            cancel("answer")
            if !remotes.contains(where: { $0.id == identity }) {
                let user = CallParticipant.user(of: identity)
                let person = resolve(user)
                remotes.append(CallParticipant(id: identity, userID: user, name: person?.name ?? Strings.Calls.participant, avatarURL: person?.avatarURL))
            }
            if kind == .direct, phase == .outgoing { cancel("ring"); phase = .connecting }
            // The first to answer a call I placed to several people: it is a talk now.
            if kind == .party, phase == .outgoing { cancel("ring"); phase = .active; connectedAt = connectedAt ?? Date() }
            // Back after a drop of theirs, they are keyed anew before the call counts as going again (`updateSecurity`).
            // The newcomer must not read what was said before: everyone moves to a new key.
            if isGroup { rotateKeys() }
            pairwise.handle(attributes: attributes, from: identity)
            resendUntilKeyed()
            if kind == .direct, phase != .active, !phase.ended, timers["keys"] == nil {
                schedule("keys", after: keyTimeout) { [weak self] in self?.finish(.failed) }
            }
        case .left(let identity):
            // Someone who was never there for me.
            if waiting.removeValue(forKey: identity) != nil || rejected.remove(identity) != nil { break }
            vouched[identity] = nil
            // Whoever comes under this name next has keys and a list of their own, numbered from the start: held to the
            // number read before, their list would not count, and nobody could be added until it caught up.
            rosterSeen[identity] = nil
            mlsRosterSeen[identity] = nil
            unreadMlsRosters[identity] = nil
            attributes[CallKeyAttributes.roster(for: identity)] = nil
            attributes[CallKeyAttributes.mode(for: identity)] = nil
            remotes.removeAll { $0.id == identity }
            peers[identity] = nil
            attributes[CallKeyAttributes.box(for: identity)] = nil
            chooseCodec()
            // Whether they come back is the wait below, not the keys'.
            cancel("keys")
            installed[identity] = nil
            pairwiseKeys[identity] = nil
            if isGroup {
                rotateKeys()
            } else if phase == .active || phase == .connecting || phase == .reconnecting {
                // Gone while my own network was coming back too: the same wait, or the call would stay on «Переподключение…».
                peerLeft = true
                phase = .reconnecting
                schedule("lost", after: peerLossTimeout) { [weak self] in self?.hangUp() }
            }
            chooseMode()
            updateSecurity()
            watchAlone()
        case .attributes(let identity, let attributes):
            if rejected.contains(identity) { break }
            if waiting[identity] != nil { waiting[identity] = attributes; break }
            // Someone whose coming the room did not show me (a device back under the name it left with, turned away then):
            // what they publish is their coming.
            if kind == .party, identity != local.id, !remotes.contains(where: { $0.id == identity }) {
                handle(.joined(identity: identity, attributes: attributes))
                return
            }
            trace("атрибуты от \(Self.short(identity)): \(Self.names(attributes))")
            pairwise.handle(attributes: attributes, from: identity)
        case .tracks(let identity, let mic, let camera, let screen):
            update(identity) { $0.micOn = mic; $0.cameraOn = camera; $0.screenOn = screen }
            if identity == local.id {
                local.micOn = mic; local.cameraOn = camera; local.screenOn = screen
                if screen, dualOn { setDual(nil) }
            }
            if camera { video = true }
        case .speaking(let identities):
            local.speaking = identities.contains(local.id)
            for index in remotes.indices { remotes[index].speaking = identities.contains(remotes[index].id) }
        case .quality(let identity, let quality):
            update(identity) { $0.quality = quality }
        }
        changed()
    }

    /// Keys and the moderator's mark a participant publishes (CallKeyAttributes).
    private func apply(_ values: [String: String], from identity: String) {
        guard identity != local.id, let crypto, remotes.contains(where: { $0.id == identity }) else {
            trace("атрибуты \(Self.short(identity)) пропущены: \(identity == local.id ? "мои" : crypto == nil ? "нет ключей" : "нет в комнате")")
            return
        }
        update(identity) {
            $0.micLocked = values[CallKeyAttributes.muted] == "1"
            $0.deafened = values[CallKeyAttributes.deafened] == "1"
        }
        var peer = peers[identity] ?? Peer()
        if let commitment = values[CallKeyAttributes.commitment] {
            if kind == .direct, let pinned = peerCommitment, pinned != commitment {
                // Their app restarted and lost its keys, or someone else is let in under their name: either way the call cannot
                // stay protected. Only the first is likely after they left, and it is no attack to warn of.
                if peerLeft { finish(.failed, notice: Strings.Calls.newKeys); return }
                fail(); return
            }
            if kind == .party {
                // The key a person came with is theirs while they are in the call: another one under their name is not let in.
                let user = CallParticipant.user(of: identity)
                if let pinned = pins[user], pinned != commitment { reject(identity); return }
                pins[user] = commitment
            }
            if peer.commitment == nil { peer.commitment = commitment }
            else if peer.commitment != commitment {
                guard isGroup else { fail(); return }
                // The same device back in the room with the keys of a new coming, before the room showed it leaving (the media
                // server swaps the connection under one identity): keyed anew, as anyone who comes in.
                peer = Peer(commitment: commitment)
                peers[identity] = peer
                vouched[identity] = nil
                rosterSeen[identity] = nil
                attributes[CallKeyAttributes.box(for: identity)] = nil
                rotateSoon()
            }
            if kind == .direct { peerCommitment = commitment }
            // An app that sends its keys without the attribute shows no H.265 (Windows, iPhone 1.0.0, earlier Android).
            peer.h265 = values[CallKeyAttributes.videoH265] == "1"
            peer.party = values[CallKeyAttributes.party] == "1"
            peer.mls = values[CallKeyAttributes.mls] == "1"
        }
        if peer.publicKey == nil, let encoded = values[CallKeyAttributes.publicKey] {
            guard let key = Data(base64Encoded: encoded), let commitment = peer.commitment, CallCrypto.commitment(of: key) == commitment else { fail(); return }
            peer.publicKey = key
            peers[identity] = peer
            trace("открытый ключ \(Self.short(identity)) получен")
            // A newcomer gets the key that comes with it, not the one before it.
            if timers["rotate"] == nil { seal(for: identity) }
            // And my list of who is in the call, if it is one people were added to.
            if kind == .party { sealRoster(for: identity); publish() }
            if mls != nil { sealModeFlag(for: identity); publish() }
        }
        // They sent everything again: something of mine did not reach them, so mine goes out again too (unchanged — the media
        // server passes it on only if it lost it). Never with a new stamp of my own, or two phones would answer each other for good.
        if let stamp = values[CallKeyAttributes.resend], stamp != peer.resend {
            peer.resend = stamp
            publish()
        }
        if let value = values[CallKeyAttributes.box(for: local.id)], value != peer.box, let key = peer.publicKey,
           let (index, box) = CallKeyAttributes.decodeBox(value) {
            if let frameKey = try? crypto.open(box, from: identity, publicKey: key, index: index) {
                setKey(frameKey, index: index, for: identity)
                peer.box = value
                peer.keyed = true
                trace("ключ кадров от \(Self.short(identity)) №\(index) открыт")
            } else if isGroup {
                // Sealed for an earlier coming of mine into this room and still published (an app before `publishedKeys`): not
                // a reason to leave. The one for the keys I have now follows as soon as they see them.
                peer.box = value
            } else { fail(); return }
        }
        peers[identity] = peer
        // Their list of who is in the call, sealed for me with the key I verified: the names on it are on mine now. Only a
        // newer one than I read from them before counts.
        if let value = values[CallKeyAttributes.roster(for: local.id)], !value.isEmpty, value != peer.roster, let key = peer.publicKey,
           let box = Data(base64Encoded: value), let list = try? crypto.openRoster(box, from: identity, publicKey: key) {
            peer.roster = value
            peers[identity] = peer
            if list.version > (rosterSeen[identity] ?? 0) {
                rosterSeen[identity] = list.version
                vouched[identity] = Set(list.users)
                trace("состав от \(Self.short(identity)) №\(list.version)")
                admit(list.users)
                // `admit` may have let others in and changed what I hold of this one.
                peer = peers[identity] ?? peer
            }
        }
        peers[identity] = peer
        // Their device takes MLS calls, sealed for me, while the room's attributes say it does not: the server hid it, to keep
        // the call on X25519.
        if let value = values[CallKeyAttributes.mode(for: local.id)], values[CallKeyAttributes.mls] != "1", let key = peer.publicKey,
           let box = Data(base64Encoded: value), crypto.openMode(box, from: identity, publicKey: key) {
            trace("MLS hidden from \(Self.short(identity))")
            fail(); return
        }
        readMlsRoster(values[CallKeyAttributes.mlsRoster], from: identity)
        peer = peers[identity] ?? peer
        // Reveal my key only after a commitment came from the other side.
        if !revealed, peer.commitment != nil {
            revealed = true
            trace("показываю свой открытый ключ")
            attributes[CallKeyAttributes.publicKey] = crypto.publicKey.base64EncodedString()
            publish()
        }
        chooseMode()
        updateSecurity()
        chooseCodec()
    }

    /// The camera's codec: H.264 the moment someone in the room is known not to show H.265, H.265
    /// again `h265ReturnDelay` after the last of them left. Someone whose keys have not come yet counts for neither: until then
    /// their picture could not be decrypted anyway. `CallStore.kt` does the same.
    private func chooseCodec() {
        guard !phase.ended else { return }
        let lacking = remotes.filter { peers[$0.id]?.h265 == false }
        if !lacking.isEmpty {
            cancel("h265")
            guard cameraH265 else { return }
            cameraH265 = false
            trace("видео: \(lacking.map { Self.short($0.id) }.joined(separator: ", ")) без H.265 — камера на H.264")
            Task { [media] in await media.setCameraCodec(h265: false) }
        } else if !cameraH265, timers["h265"] == nil {
            schedule("h265", after: h265ReturnDelay) { [weak self] in
                guard let self else { return }
                self.timers["h265"] = nil
                guard !self.phase.ended, !self.remotes.contains(where: { self.peers[$0.id]?.h265 == false }) else { return }
                self.cameraH265 = true
                self.trace("видео: все в комнате показывают H.265 — камера на H.265")
                Task { [media = self.media] in await media.setCameraCodec(h265: true) }
            }
        }
    }

    /// Who may be in a personal call with me: the expected person, and one device of theirs at a time.
    private func admits(_ identity: String) -> Bool {
        if let peerID, CallParticipant.user(of: identity) != peerID { return false }
        return remotes.allSatisfy { $0.id == identity }
    }

    private func seal(for identity: String) {
        guard let crypto, let key = peers[identity]?.publicKey, let box = try? crypto.seal(for: identity, publicKey: key) else { return }
        attributes[CallKeyAttributes.box(for: identity)] = CallKeyAttributes.encodeBox(index: crypto.keyIndex, box)
        publish()
    }

    /// A new key soon: whoever else comes or goes meanwhile shares it.
    private func rotateSoon() {
        guard timers["rotate"] == nil else { return }
        schedule("rotate", after: rotationDelay) { [weak self] in
            self?.timers["rotate"] = nil
            self?.rotateKey()
        }
    }

    /// A new frame key for the new room: peers get it first, my frames switch a moment later.
    private func rotateKey() {
        guard var crypto else { return }
        crypto.rotate()
        self.crypto = crypto
        for (identity, peer) in peers where peer.publicKey != nil { seal(for: identity) }
        publish()
        let key = crypto.frameKey, index = crypto.keyIndex, identity = local.id
        schedule("key", after: keyActivationDelay) { [weak self] in self?.setKey(key, index: index, for: identity) }
    }

    private func updateSecurity() {
        guard crypto != nil else { return }
        if keyMode == .mls, let mls {
            // Everyone in the room is in the group and my frames go with its key.
            secure = mls.covers(remotes.map(\.id))
            emoji = mls.member ? mls.emoji : []
        } else {
            secure = remotes.allSatisfy { peers[$0.id]?.keyed == true }
            emoji = pairwise.emoji
        }
        if secure { resends = 0; cancel("resend") } else { resendUntilKeyed() }
        if kind == .direct, secure, !remotes.isEmpty, [.outgoing, .connecting, .reconnecting].contains(phase) {
            cancel("ring")
            cancel("keys")
            phase = .active
            connectedAt = connectedAt ?? Date()
        }
    }

    private func fail() { trace("ключи не сошлись: отказ"); finish(.failed, notice: Strings.Calls.secureFailed) }

    /// The key exchange in the system log (category `CallKeys`, notice: kept on the device), as Android's call journal: who
    /// published which attributes and what came of them. Names of attributes and identity tails only, never key material.
    private static let keyLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Zeyt", category: "CallKeys")
    private func trace(_ line: String) { Self.keyLog.notice("\(line, privacy: .public)") }
    private static func short(_ identity: String) -> String { String(identity.suffix(6)) }
    private static func names(_ values: [String: String]) -> String {
        values.keys.sorted().map { $0.hasPrefix(CallKeyAttributes.boxPrefix) ? "ящик для \(short(String($0.dropFirst(CallKeyAttributes.boxPrefix.count))))" + (values[$0]?.isEmpty == true ? " (снят)" : "") : $0 }
            .joined(separator: ", ")
    }

    /// LiveKit's SDKs count an attribute set as sent once it is handed to their socket queue, and a set lost on the way (a socket
    /// replaced while the room settles) is never sent again: an iPhone waited for a Samsung's key and the Samsung for
    /// the iPhone's for the whole call, each sure it had published. So while someone in the room has not keyed me, everything I
    /// publish goes out again every `resendInterval` with a new stamp, which makes the media server pass it on; a peer seeing a new
    /// stamp sends its own set again (`apply`). Stops once every peer is keyed, the call ends, or after `maxResends`.
    private func resendUntilKeyed() {
        guard timers["resend"] == nil, crypto != nil, !phase.ended, !remotes.isEmpty, !secure, resends < maxResends else { return }
        schedule("resend", after: resendInterval) { [weak self] in
            guard let self else { return }
            self.timers["resend"] = nil
            guard self.crypto != nil, !self.phase.ended, !self.remotes.isEmpty, !self.secure, self.resends < self.maxResends else { return }
            self.resends += 1
            self.resendStamp += 1
            self.attributes[CallKeyAttributes.resend] = String(self.resendStamp)
            self.trace("шлю всё заново (\(self.resendStamp))")
            self.publish()
            self.resendUntilKeyed()
        }
    }

    /// The room let go of me: the call may have ended on the server (the frame saying so comes a moment after), or the network is
    /// gone. A network that went (`message`) is waited for: the device comes back into the room with a new ticket for
    /// `rejoinWindow`, as the server keeps the call for it. «Связь потеряна» only once neither worked.
    private func lost(_ message: String?) {
        guard let call else { finish(.failed, notice: message); return }
        guard timers["lost-room"] == nil, timers["rejoin"] == nil else { return }
        if phase == .active { phase = .reconnecting; changed() }
        schedule("lost-room", after: disconnectGrace) { [weak self] in
            guard let self else { return }
            if message != nil { self.recover(call.id, message: message); return }
            let service = self.service
            let lookup = Task { try? await service.get(call: call.id) }
            self.schedule("lookup", after: self.lookupTimeout) { [weak self] in lookup.cancel(); self?.finish(.failed, notice: message) }
            Task { [weak self] in
                let fresh = await lookup.value
                guard let self, !self.phase.ended else { return }
                if let fresh, fresh.ended { self.settle(with: fresh) } else { self.finish(.failed, notice: message) }
            }
        }
    }

    /// Back into the room after the network went: asks the server how the call stands, then joins again; again and again, a little
    /// longer apart each time, until `rejoinWindow` is out.
    private func recover(_ id: String, message: String?) {
        schedule("rejoin-window", after: rejoinWindow) { [weak self] in self?.finish(.failed, notice: message) }
        timers["rejoin"] = Task { @MainActor [weak self] in
            var attempt = 0
            while !Task.isCancelled {
                guard let service = self?.service else { return }
                var fresh: CallInfo?
                do { fresh = try await service.get(call: id) } catch {
                    // The server answered that there is no such call for me: nothing to come back to.
                    if Self.refused(error) { self?.finish(.failed, notice: message); return }
                }
                guard let self, !self.phase.ended, !Task.isCancelled else { return }
                if let fresh, fresh.ended { self.settle(with: fresh); return }
                // People were added while this device was away: it comes back to a call of its own list of people.
                if let fresh, fresh.kind == .party {
                    self.settle(with: fresh)
                    guard !self.phase.ended else { return }
                }
                if fresh != nil, await self.rejoin(id, message: message) { return }
                guard !self.phase.ended, !Task.isCancelled else { return }
                attempt += 1
                try? await Task.sleep(nanoseconds: UInt64(1 << min(attempt - 1, 3)) * 1_000_000_000)
            }
        }
    }

    /// One try at the room again with a new ticket and the same keys. Who is there comes anew and is keyed anew; the other person of
    /// a personal call must show the commitment they showed first. True when it is settled one way or the other.
    private func rejoin(_ id: String, message: String?) async -> Bool {
        guard let crypto else { return true }
        do {
            let join = try await service.join(call: id)
            guard !phase.ended else { return true }
            media.disconnect()
            remotes.removeAll()
            peers.removeAll()
            for key in attributes.keys where key.hasPrefix(CallKeyAttributes.boxPrefix) || key.hasPrefix(CallKeyAttributes.rosterPrefix)
                || key.hasPrefix(CallKeyAttributes.modePrefix) || key == CallKeyAttributes.mlsRoster { attributes[key] = nil }
            mlsRosterSeen.removeAll()
            unreadMlsRosters.removeAll()
            waiting.removeAll()
            rejected.removeAll()
            vouched.removeAll()
            local.id = join.identity
            // The room left behind took my shown screen with it: the new one says so if it is shown again.
            local.screenOn = false
            pairwiseKeys.removeAll()
            installed.removeAll()
            setKey(crypto.frameKey, index: crypto.keyIndex, for: join.identity)
            // A new identity is a new leaf: the group is entered anew.
            startMls(join)
            try await media.connect(join, microphone: local.micOn, camera: local.cameraOn)
            guard !phase.ended else { media.disconnect(); return true }
            cancel("rejoin-window")
            cancel("lost-room")
            timers["rejoin"] = nil
            if isGroup {
                phase = .active
            } else if remotes.isEmpty {
                // The other one is not in the room either: they have as long to come back as from a drop of theirs.
                schedule("lost", after: peerLossTimeout) { [weak self] in self?.hangUp() }
            }
            publish()
            updateSecurity()
            watchAlone()
            changed()
            return true
        } catch {
            if let error = error as? ChatError, Self.answeredElsewhere(error) { finish(.answeredElsewhere, linger: 0); return true }
            if Self.refused(error) { finish(.failed, notice: (error as? ChatError)?.message ?? message); return true }
            media.disconnect()
            return false
        }
    }

    /// A step the server must hear (hang up, decline, leave), sent again while the network is away; the server takes it more than
    /// once without harm, and its refusal (the call is over already) ends the tries.
    private func insist(_ step: @escaping @MainActor (CallService) async throws -> Void) {
        let delay = stepRetryDelay
        Task { [service] in
            for attempt in 0..<4 {
                do { try await step(service); return } catch { if Self.refused(error) { return } }
                try? await Task.sleep(nanoseconds: UInt64(delay * Double(1 << attempt) * 1_000_000_000))
            }
        }
    }

    /// What the server says when the call was answered on another of the person's devices.
    /// The call was answered on another of this person's devices: by the server's reason, or by its Russian words from a
    /// server before the reasons.
    static func answeredElsewhere(_ error: ChatError) -> Bool {
        error.reason == "answered_elsewhere" || (error.reason == nil && error.message == "Звонок принят на другом устройстве.")
    }

    /// A failure that may pass on another try: the network, or a server that could not answer. What the server refused, and what
    /// this device cannot do at all (a client-side failure, code 0), stays as it is.
    private static func passing(_ error: Error) -> Bool {
        if case .server(let code, _, _) = error as? ChatError { return code >= 500 }
        return true
    }

    /// The server answered and refused: asking again changes nothing.
    public static func refused(_ error: Error) -> Bool {
        if case .server(let code, _, _) = error as? ChatError { return (400..<500).contains(code) }
        return false
    }

    /// One at a time and always the latest: two sent at once may reach the media server the other way round, and the older one
    /// would put back a key sealed before a rotation — its receiver then decrypts my sound with a key I no longer use.
    private func publish() {
        publishDue = true
        guard publishing == nil else { return }
        publishing = Task { @MainActor [weak self] in
            while let self, self.publishDue {
                self.publishDue = false
                var values = self.attributes
                for key in self.publishedKeys where values[key] == nil { values[key] = "" }
                self.publishedKeys.formUnion(self.attributes.keys)
                self.trace("публикую: \(Self.names(values))")
                await self.media.publish(attributes: values)
            }
            self?.publishing = nil
        }
    }

    private func ringExpired() {
        if phase == .outgoing { if let call { insist { try await $0.end(call: call.id) } }; finish(.missed) }
        else if phase == .incoming { finish(.missed, linger: 0) }
    }

    private func update(_ identity: String, _ change: (inout CallParticipant) -> Void) {
        guard let index = remotes.firstIndex(where: { $0.id == identity }) else { return }
        change(&remotes[index])
    }

    private func finish(_ reason: CallEndReason, notice: String? = nil, linger: TimeInterval? = nil) {
        guard !phase.ended else { return }
        // A call that broke here still rings or runs on the server: end it there too, or the other side keeps ringing
        // until the server's own timeout (a direct call) and sees a participant who is gone (a group).
        if reason == .failed, !endedHere, let call, !call.ended {
            let group = isGroup
            insist { if group { try await $0.leave(call: call.id) } else { try await $0.end(call: call.id) } }
        }
        lasted = connectedAt.map { Date().timeIntervalSince($0) }
        phase = .ended(reason)
        dualLarge = nil
        self.notice = notice
        for timer in timers.values { timer.cancel() }
        timers.removeAll()
        crypto = nil
        mls?.stop()
        mls = nil
        media.disconnect()
        changed()
        let wait = linger ?? (offersNext ? choiceLinger : nil) ?? (lineBusy ? busyLinger : self.linger)
        Task { [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            self?.onFinish?()
        }
    }

    private func schedule(_ name: String, after seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        timers[name]?.cancel()
        timers[name] = Task { @MainActor in
            if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            work()
        }
    }

    private func cancel(_ name: String) { timers.removeValue(forKey: name)?.cancel() }

    private func changed() { onChange?() }
}

// MARK: - Keys of the call (CallKeying)

extension CallStore {
    /// The pairwise exchange of the design notes as a `CallKeying`. Its state is the store's own (`crypto`,
    /// `peers`): the list of a call people were added to travels sealed with the same pairwise keys, and who is let in hangs on it.
    @MainActor final class PairwiseKeying: CallKeying {
        private unowned let store: CallStore
        init(store: CallStore) { self.store = store }
        func start(join: CallJoin) { store.startPairwise(join) }
        func handle(attributes: [String: String], from identity: String) { store.apply(attributes, from: identity) }
        func handle(frame: CallMlsEvent) {}
        func rotate() { store.rotateSoon() }
        var emoji: [String] { store.pairwiseEmoji }
    }

    /// An event of the call's MLS group from the server (`mls_*`).
    public func handle(mls event: CallMlsEvent) {
        guard !phase.ended, call?.id == event.callID else { return }
        mls?.handle(frame: event)
    }

    /// My keys for the call: the same for every try at the room, which has seen none of them yet.
    fileprivate func startPairwise(_ join: CallJoin) {
        guard let call else { return }
        let crypto = self.crypto ?? CallCrypto(callID: call.id, identity: join.identity)
        self.crypto = crypto
        setKey(crypto.frameKey, index: crypto.keyIndex, for: join.identity)
        attributes[CallKeyAttributes.commitment] = crypto.commitment
    }

    /// The emoji of the pairwise keys: of the call and every revealed key, as earlier builds count them (the
    /// mode is guarded by `e2ee.v.*` instead).
    fileprivate var pairwiseEmoji: [String] {
        guard let crypto else { return [] }
        let verified = remotes.compactMap { peers[$0.id]?.publicKey }
        return verified.isEmpty ? [] : CallCrypto.emoji(callID: crypto.callID, keys: [crypto.publicKey] + verified)
    }

    /// A device that takes MLS calls publishes `e2ee.v.<identity>` whenever a peer's pairwise key is known so an
    /// asymmetric strip of `call.mls` by a hostile LiveKit server is detected even if this side stayed in `.mls` (B15).
    fileprivate func sealModeFlag(for identity: String) {
        guard let crypto else { return }
        let name = CallKeyAttributes.mode(for: identity)
        guard mls != nil, let key = peers[identity]?.publicKey, let box = try? crypto.sealMode(for: identity, publicKey: key) else {
            attributes[name] = nil
            return
        }
        if attributes[name] == nil { attributes[name] = box.base64EncodedString() }
    }

    fileprivate func sealModeFlags() {
        for remote in remotes { sealModeFlag(for: remote.id) }
        for key in attributes.keys where key.hasPrefix(CallKeyAttributes.modePrefix) {
            let identity = String(key.dropFirst(CallKeyAttributes.modePrefix.count))
            if !remotes.contains(where: { $0.id == identity }) { attributes[key] = nil }
        }
    }

    /// The list of a call people were added to as the group's message (`call.mls.m`), one for everyone; sealed anew for each
    /// epoch of mine, as a newcomer opens no message of an epoch before theirs.
    fileprivate func publishMlsRoster() {
        guard kind == .party, let mls, mls.member else {
            if attributes[CallKeyAttributes.mlsRoster] != nil { attributes[CallKeyAttributes.mlsRoster] = nil }
            return
        }
        if rosterVersion == 0 { rosterVersion = 1 }
        guard let message = mls.sealRoster(version: rosterVersion, users: roster.sorted()) else { return }
        attributes[CallKeyAttributes.mlsRoster] = message.base64EncodedString()
    }

    /// A participant's `call.mls.m`: their list, if it opens now; one that does not (an epoch I have not reached) is tried again
    /// with my next epoch.
    fileprivate func readMlsRoster(_ value: String?, from identity: String) {
        guard let value, !value.isEmpty, kind == .party, let mls else { return }
        guard let message = Data(base64Encoded: value), let list = mls.openRoster(message) else {
            unreadMlsRosters[identity] = value
            return
        }
        unreadMlsRosters[identity] = nil
        guard list.sender == identity, list.version > (mlsRosterSeen[identity] ?? 0) else { return }
        mlsRosterSeen[identity] = list.version
        vouched[identity] = Set(list.users)
        trace("MLS roster from \(Self.short(identity)) #\(list.version)")
        admit(list.users)
    }

    /// The room changed: every keying takes it in.
    fileprivate func rotateKeys() {
        pairwise.rotate()
        mls?.rotate()
    }

    /// The call's MLS group for this ticket, where the server and the app take MLS calls; otherwise none, and nothing said.
    fileprivate func startMls(_ join: CallJoin) {
        mls?.stop()
        mls = nil
        guard canMls, join.mls != nil, let make = mlsGroupMaker, let call else {
            attributes[CallKeyAttributes.mls] = nil
            if keyMode != .pairwise { keyMode = .pairwise }
            return
        }
        let keying = MlsKeying(host: self, callID: call.id, make: make)
        keying.commitDelay = mlsCommitDelay
        keying.staleWait = mlsLateWait
        keying.updateOver = mlsUpdateOver
        keying.updateDelay = mlsUpdateDelay
        mls = keying
        attributes[CallKeyAttributes.mls] = "1"
        trace("MLS: joining the call's group")
        keying.start(join: join)
        chooseMode()
    }

    /// A pairwise key: kept, and given to the media unless the group keys this identity now.
    fileprivate func setKey(_ key: Data, index: Int, for identity: String) {
        pairwiseKeys[identity] = (key, index)
        if mlsKey(for: identity) != nil { return }
        installed[identity] = (key, index)
        media.setFrameKey(key, index: index, for: identity)
    }

    /// The group's key for `identity` while the call keys with MLS: others' of the current epoch, mine as I was told to send.
    private func mlsKey(for identity: String) -> (key: Data, index: Int)? {
        guard keyMode == .mls, let mls else { return nil }
        return mls.key(for: identity)
    }

    /// Gives the media the key each identity goes with now. Others' keys are taken at once; mine follows `ownDelay` later, so the
    /// others hold my new key before my frames use it (3.7 and 6).
    private func refreshKeys(ownDelay: TimeInterval) {
        guard mls != nil, !local.id.isEmpty, !phase.ended else { return }
        for identity in remotes.map(\.id) {
            guard let wanted = mlsKey(for: identity) ?? pairwiseKeys[identity] else { continue }
            if let have = installed[identity], have == wanted { continue }
            installed[identity] = wanted
            media.setFrameKey(wanted.key, index: wanted.index, for: identity)
        }
        let own = { [weak self] () -> Void in
            guard let self, !self.local.id.isEmpty, let wanted = self.mlsKey(for: self.local.id) ?? self.pairwiseKeys[self.local.id] else { return }
            if let have = self.installed[self.local.id], have == wanted { return }
            self.installed[self.local.id] = wanted
            self.media.setFrameKey(wanted.key, index: wanted.index, for: self.local.id)
        }
        if ownDelay > 0 {
            schedule("own-key", after: ownDelay) { [weak self] in self?.timers["own-key"] = nil; own() }
        } else {
            cancel("own-key")
            own()
        }
    }

    /// MLS when the server and this app take it and nobody in the room is known to have an earlier build; someone whose keys
    /// have not come yet counts for neither. Others' keys change at once, mine `keyActivationDelay` later.
    fileprivate func chooseMode() {
        guard mls != nil, !phase.ended else { return }
        let mode: CallKeyMode = remotes.contains { peers[$0.id]?.mls == false } ? .pairwise : .mls
        guard mode != keyMode else { return }
        keyMode = mode
        trace("call keys: \(mode.rawValue)")
        refreshKeys(ownDelay: keyActivationDelay)
        sealModeFlags()
        publish()
    }

    /// Who the group may take in: in a personal call the two of us; in a call people were added to, those on
    /// my list; in a video chat or voice room, anyone the server let into the room.
    var mlsAdmission: CallAdmission {
        switch kind {
        case .direct: return peerID.map { .people([selfID, $0]) } ?? .people([selfID])
        case .party: return .people(([selfID] + roster).sorted())
        case .group, .voice: return .room
        }
    }
}

extension CallStore: CallMlsHost {
    var mlsService: CallService { service }
    // On a mid-call `mls_reset` of an active `party` (roster already established), strictly enforce `mlsAdmission`
    // rather than letting a hostile server smuggle strangers via `.room` and poison our signed roster (B14).
    var mlsWelcomeAdmission: CallAdmission {
        if kind == .party, (mls?.generation ?? 0) == 0, roster.count <= 2 { return .room }
        return mlsAdmission
    }
    func mlsEpoch() {
        guard !phase.ended else { return }
        publishMlsRoster()
        publish()
        for (identity, value) in unreadMlsRosters { readMlsRoster(value, from: identity) }
    }
    func mlsWelcomed(_ members: [String]) {
        guard kind == .party, (mls?.generation ?? 0) == 0, roster.count <= 2 else { return }
        // Only adopt members on initial join when the person who invited us is actually in the group.
        if let inviter = peerID, !members.map(CallParticipant.user(of:)).contains(inviter) {
            fail()
            return
        }
        admit(members.map(CallParticipant.user(of:)))
    }
    func mlsChanged() {
        guard !phase.ended else { return }
        refreshKeys(ownDelay: 0)
        updateSecurity()
        changed()
    }
    func mlsRefused() { fail() }
    func mlsTrace(_ line: String) { trace(line) }
}

/// Why my microphone is not in the call.
public enum MicrophoneProblem: Equatable, Sendable {
    /// No access in Settings (or it could not be asked for).
    case denied
    /// Allowed, but the audio would not start.
    case failed
}

/// `call_*` operations over the chat socket.
@MainActor public final class ChatCallService: CallService {
    public var onFrame: ((CallFrame) -> Void)?
    private let client: ChatClientProtocol
    /// How long an operation waits for the chat socket before it fails.
    private let patience: TimeInterval
    public init(client: ChatClientProtocol, patience: TimeInterval = 15) { self.client = client; self.patience = patience }

    private struct Started: Decodable { let call: CallInfo }

    /// A call's step waits for the chat socket instead of failing at once: a phone a VoIP push woke, or a call going on while
    /// the app is in the background, is connecting just now.
    private func request<T: Decodable>(_ op: String, _ params: [String: Any], as type: T.Type) async throws -> T {
        let deadline = Date().addingTimeInterval(patience)
        while !client.isConnected, Date() < deadline { try await Task.sleep(nanoseconds: 200_000_000) }
        return try await client.request(op, params, as: type)
    }

    public func start(conversation: String, video: Bool, requestID: String) async throws -> CallInfo {
        try await request("call_start", ["conversation_id": conversation, "video": video, "client_request_id": requestID], as: Started.self).call
    }
    public func get(call: String) async throws -> CallInfo { try await request("call_get", ["call_id": call], as: Started.self).call }
    public func join(call: String) async throws -> CallJoin { try await request("call_join", ["call_id": call], as: CallJoin.self) }
    public func decline(call: String, busy: Bool) async throws { _ = try await request("call_decline", ["call_id": call, "busy": busy], as: EmptyPayload.self) }
    public func leave(call: String) async throws { _ = try await request("call_leave", ["call_id": call], as: EmptyPayload.self) }
    public func end(call: String) async throws { _ = try await request("call_end", ["call_id": call], as: EmptyPayload.self) }
    public func mute(call: String, identity: String, allow: Bool, deafen: Bool) async throws {
        var params: [String: Any] = ["call_id": call, "identity": identity, "allow": allow]
        if deafen { params["deafen"] = true }
        _ = try await request("call_mute", params, as: EmptyPayload.self)
    }
    private struct Invited: Decodable { let invited: [String]? }
    public func invite(call: String, users: [String]) async throws -> [String] {
        try await request("call_invite", ["call_id": call, "user_ids": users], as: Invited.self).invited ?? []
    }
    public func add(call: String, users: [String]) async throws -> CallAdded {
        try await request("call_add", ["call_id": call, "user_ids": users], as: CallAdded.self)
    }
    public func group(users: [String], video: Bool, requestID: String) async throws -> CallAdded {
        try await request("call_group", ["user_ids": users, "video": video, "client_request_id": requestID], as: CallAdded.self)
    }
    public func kick(call: String, user: String) async throws { _ = try await request("call_kick", ["call_id": call, "user_id": user], as: EmptyPayload.self) }
    public func move(call: String, user: String, to: String) async throws {
        _ = try await request("call_move", ["call_id": call, "user_id": user, "conversation_id": to], as: EmptyPayload.self)
    }
    public func setApp(call: CallInfo, app: CallApp?) async throws -> CallInfo {
        var params: [String: Any] = ["call_id": call.id]
        if let app { params["message_id"] = app.message_id }
        return try await request("call_app", params, as: Started.self).call
    }

    /// An epoch as the gateway's JSON writes a 64-bit number: a string, or a number from a server that writes it so.
    private struct MlsEpoch: Decodable {
        let epoch: UInt64
        enum CodingKeys: CodingKey { case epoch }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            if let text = try? values.decode(String.self, forKey: .epoch), let number = UInt64(text) { epoch = number }
            else { epoch = (try? values.decode(UInt64.self, forKey: .epoch)) ?? 0 }
        }
    }
    public func mlsKeyPackage(call: String, generation: UInt32, keyPackage: Data) async throws -> CallMlsCreate {
        try await request("call_mls_key_package", ["call_id": call, "generation": generation, "key_package": keyPackage.base64EncodedString()],
                          as: CallMlsCreate.self)
    }
    public func mlsGroup(call: String, generation: UInt32, groupInfo: Data) async throws -> UInt64 {
        try await request("call_mls_group", ["call_id": call, "generation": generation, "group_info": groupInfo.base64EncodedString()], as: MlsEpoch.self).epoch
    }
    /// Commits and welcomes over 16 KiB (individually or combined, to stay under the gateway's 32 KiB frame limit) go
    /// up in parts first, and the commit names the upload.
    public func mlsCommit(call: String, generation: UInt32, epoch: UInt64, commit: Data, welcome: Data?) async throws -> UInt64 {
        var params: [String: Any] = ["call_id": call, "generation": generation, "epoch": epoch]
        let combined = commit.count + (welcome?.count ?? 0)
        if commit.count > Self.uploadPart || combined > Self.uploadPart {
            params["commit_upload"] = try await upload(call: call, commit)
        } else {
            params["commit"] = commit.base64EncodedString()
        }
        if let welcome {
            if welcome.count > Self.uploadPart || combined > Self.uploadPart {
                params["welcome_upload"] = try await upload(call: call, welcome)
            } else {
                params["welcome"] = welcome.base64EncodedString()
            }
        }
        return try await request("call_mls_commit", params, as: MlsEpoch.self).epoch
    }
    public func mlsReady(call: String, generation: UInt32, epoch: UInt64) async throws {
        _ = try await request("call_mls_ready", ["call_id": call, "generation": generation, "epoch": epoch], as: EmptyPayload.self)
    }
    public func mlsFailed(call: String, generation: UInt32) async throws {
        _ = try await request("call_mls_failed", ["call_id": call, "generation": generation], as: EmptyPayload.self)
    }
    private struct MlsPart: Decodable { let part: Data? }
    public func mlsPart(call: String, blob: String, offset: Int) async throws -> Data {
        try await request("call_mls_part", ["call_id": call, "blob": blob, "offset": offset], as: MlsPart.self).part ?? Data()
    }

    static let uploadPart = 16 << 10
    private struct MlsUpload: Decodable { let upload: String }
    /// `call_mls_upload`: the bytes in 16 KiB parts, in order; the first names the size and SHA-256 of the whole.
    private func upload(call: String, _ data: Data) async throws -> String {
        var id: String?
        var offset = 0
        while offset < data.count {
            let part = data[data.startIndex + offset..<data.startIndex + min(offset + Self.uploadPart, data.count)]
            var params: [String: Any] = ["call_id": call, "offset": offset, "part": Data(part).base64EncodedString()]
            if let id { params["upload"] = id } else {
                params["size"] = data.count
                params["sha256"] = Data(SHA256.hash(data: data)).base64EncodedString()
            }
            id = try await request("call_mls_upload", params, as: MlsUpload.self).upload
            offset += part.count
        }
        guard let id else { throw CallMlsError.failed("empty upload") }
        return id
    }

    private struct Active: Decodable { let calls: [CallInfo] }
    /// Video chats running in the reader's groups, for the bars over those chats.
    public func activeGroupCalls() async throws -> [CallInfo] { try await client.request("call_active", [:], as: Active.self).calls }
}
