import AVFoundation
@preconcurrency import CallKit
import PushKit
import UIKit

/// CallKit and PushKit for real calls: the system rings, shows the call on the lock screen
/// and owns the audio session. The demo never touches them.
@MainActor final class CallSystem: NSObject {
    private unowned let center: CallCenter
    private var provider: CXProvider?
    private let controller = CXCallController()
    private var registry: PKPushRegistry?
    private var current: (store: CallStore, uuid: UUID, outgoing: Bool)?
    /// A call reported from a VoIP push before the chat socket knew about it.
    private var pushed: (call: CallInfo, uuid: UUID)?
    /// The pushed call was answered on the lock screen before the chat session was there to take it: it is taken as soon as it is.
    private var answeredEarly: UUID?
    /// A second call ringing while `current` goes on (CallCenter.waiting), and how it was answered: on the system's banner
    /// (CallKit has answered it already) or on the call's strip (it is answered through CallKit once its screen is up).
    private enum WaitingAnswer { case none, inApp, system }
    private var waiting: (call: CallInfo, uuid: UUID, answered: WaitingAnswer)?
    private var connectedReported = false
    /// The mute state CallKit has from us (nil: nothing said yet, CallKit takes a call as unmuted).
    private var reportedMuted: Bool?
    /// The mute actions asked for by the app itself (`update`): CallKit hands each back a moment later.
    private var ownMutes: Set<UUID> = []
    /// The user ended the call from the system's own screen: CallKit already knows.
    private var endingFromSystem = false
    private var preview = true
    private var voipToken: String?
    /// The VoIP token the server took for this chat session: until it has, every new socket offers it again (a network blip at
    /// launch left the phone without call pushes until the next launch).
    private var registered: String?
    private var registering = false
    /// CallKit activated or released the audio session; the media room may play and record only in between.
    var onAudio: ((Bool) -> Void)?
    /// Whether CallKit's audio session is active now: a media room made after the activation starts with it.
    private(set) var audioActive = false
    /// `audioActive` was set here, not by CallKit (`answer` refused): CallKit will not take it back, so the call's end does.
    private var audioForced = false
    /// CallKit knows a call of ours, or its audio session is ours now.
    var engaged: Bool { audioActive || current != nil || pushed != nil || waiting != nil }

    init(center: CallCenter) { self.center = center; super.init() }

    func attach(preview: Bool) {
        self.preview = preview
        guard !preview else { return }
        launch()
        if let pushed { center.ring(pushed.call) }
        // A new chat session (another account, or the same one signed in again) registers the token for itself.
        registered = nil
        registerToken()
    }

    /// A socket came up: the token goes to the server if it has not taken it yet.
    func registerIfNeeded() {
        guard voipToken != nil, registered != voipToken else { return }
        registerToken()
    }

    /// At app launch, before any chat session: a VoIP push that woke the app must find CallKit ready.
    func launch() {
        if provider == nil {
            let config = CXProviderConfiguration()
            config.supportsVideo = true
            // Two: the call going on and one waiting, which the system offers to answer by ending the first («Завершить и
            // ответить»), with its own waiting tone; holding a call is not offered (`supportsHolding`).
            config.maximumCallGroups = 2
            config.maximumCallsPerCallGroup = 1
            config.supportedHandleTypes = [.generic]
            // Calls stay out of the Phone app's recents unless the user asks.
            config.includesCallsInRecents = false
            let provider = CXProvider(configuration: config)
            provider.setDelegate(self, queue: nil)
            self.provider = provider
        }
        if registry == nil {
            let registry = PKPushRegistry(queue: .main)
            registry.delegate = self
            registry.desiredPushTypes = [.voIP]
            self.registry = registry
        }
    }

    // MARK: - Calls

    func placed(_ store: CallStore) {
        guard !preview, provider != nil else { return }
        let uuid = UUID()
        current = (store, uuid, true)
        connectedReported = false
        reportedMuted = false
        // A call to several people is of no chat: the system still wants something to name it by.
        let handle = store.conversationID.isEmpty ? "group-call" : store.conversationID
        let action = CXStartCallAction(call: uuid, handle: CXHandle(type: .generic, value: handle))
        action.isVideo = store.video
        action.contactIdentifier = store.title
        controller.request(CXTransaction(action: action)) { error in
            Task { @MainActor [weak self] in
                if error != nil { store.hangUp(); return }
                // The system names a call by its handle, here the chat's number, until it is told the name: folded, the call
                // showed digits in the status bar and the Dynamic Island.
                guard let self, let provider = self.provider, self.current?.uuid == uuid else { return }
                provider.reportCall(with: uuid, updated: Self.update(title: store.title, conversation: handle, video: store.video))
            }
        }
    }

    func ringing(_ store: CallStore) {
        guard !preview, let provider else { return }
        connectedReported = false
        reportedMuted = false
        // The waiting call, now on its own screen: CallKit knows it under its own UUID already.
        if let waiting, waiting.call.id == store.call?.id {
            current = (store, waiting.uuid, false)
            self.waiting = nil
            switch waiting.answered {
            case .system: CallAudio.prepare(); store.accept(); center.expand()
            case .inApp: answer(store)
            case .none: break
            }
            return
        }
        if let pushed, pushed.call.id == store.call?.id {
            current = (store, pushed.uuid, false)
            self.pushed = nil
            if answeredEarly == pushed.uuid {
                answeredEarly = nil
                store.accept()
                center.expand()
            }
            return
        }
        let uuid = UUID()
        current = (store, uuid, false)
        let title = store.kind == .party ? Strings.Calls.groupCallFrom(store.title) : store.title
        provider.reportNewIncomingCall(with: uuid, update: Self.update(title: title, conversation: store.conversationID, video: store.video)) { error in
            if error != nil { Task { @MainActor in store.decline() } }
        }
    }

    /// «Принять» on the call screen: the answer goes through CallKit, as from the lock screen. Only then does the system stop
    /// ringing and hand over the audio session, without which the call has no sound.
    func answer(_ store: CallStore) {
        guard !preview, let current, current.store === store, !current.outgoing else { store.accept(); return }
        controller.request(CXTransaction(action: CXAnswerCallAction(call: current.uuid))) { error in
            // CallKit refused (it no longer knows the call): answered without it, the media room runs the audio itself. The room
            // made on `accept` reads `audioActive`, so it is set too, or the room would start with the audio engine off.
            if error != nil {
                Task { @MainActor [weak self] in
                    // A second «Принять», or the call is over: refused for that, and the audio stays CallKit's.
                    guard store.phase == .incoming, self?.current?.store === store else { return }
                    CallAudio.forced(); self?.audioForced = true; self?.audioActive = true; self?.onAudio?(true); store.accept()
                }
            }
        }
    }

    // MARK: - Call waiting

    /// A second call rings while `current` goes on: the system shows it over the call, with its waiting tone.
    func waitingRang(_ call: CallInfo, title: String) {
        guard !preview, let provider, waiting == nil else { return }
        // Pushed before the socket said it: reported then, under the push's UUID.
        if let pushed, pushed.call.id == call.id { waiting = (call, pushed.uuid, .none); self.pushed = nil; return }
        let uuid = UUID()
        waiting = (call, uuid, .none)
        provider.reportNewIncomingCall(with: uuid, update: Self.update(title: title, conversation: call.conversation_id, video: call.video)) { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in if self?.waiting?.uuid == uuid { self?.waiting = nil; self?.center.declineWaiting() } }
        }
    }

    /// «Завершить и ответить» on the call's strip: the waiting call is answered through CallKit once its screen is up.
    func answeringWaiting(_ id: String) {
        guard var waiting, waiting.call.id == id, waiting.answered == .none else { return }
        waiting.answered = .inApp
        self.waiting = waiting
    }

    /// The waiting call is over without being answered: declined here (`reason` nil, the system is asked to end it) or
    /// ended by the caller, the ring's time or another device.
    func waitingEnded(_ id: String, reason: CXCallEndedReason?) {
        guard let waiting, waiting.call.id == id else { return }
        self.waiting = nil
        if let reason { provider?.reportCall(with: waiting.uuid, endedAt: nil, reason: reason) }
        else { controller.request(CXTransaction(action: CXEndCallAction(call: waiting.uuid))) { _ in } }
    }

    func update(_ store: CallStore) {
        guard let current, current.store === store, let provider else { return }
        // The microphone button of the system's call screen (lock screen, Control Centre) shows what the app's button shows.
        let muted = !store.local.micOn
        if reportedMuted != muted, !store.phase.ended, store.phase != .incoming {
            reportedMuted = muted
            let action = CXSetMutedCallAction(call: current.uuid, muted: muted)
            let id = action.uuid
            ownMutes.insert(id)
            controller.request(CXTransaction(action: action)) { error in
                if error != nil { Task { @MainActor [weak self] in self?.ownMutes.remove(id) } }
            }
        }
        guard current.outgoing else { return }
        if store.phase == .connecting { provider.reportOutgoingCall(with: current.uuid, startedConnectingAt: nil) }
        if store.phase == .active, !connectedReported {
            connectedReported = true
            provider.reportOutgoingCall(with: current.uuid, connectedAt: nil)
        }
    }

    func ended(_ store: CallStore) {
        guard let current, current.store === store, let provider else { return }
        self.current = nil
        // The next call starts at the earpiece until its own screen says otherwise (one answered on the lock screen has none yet).
        CallAudio.route(speaker: false)
        // Left on, it would start the next call's audio before CallKit hands the session over, and that call could stay silent.
        if audioForced { audioForced = false; audioActive = false; onAudio?(false); CallAudio.released() }
        defer { endingFromSystem = false }
        if endingFromSystem { return }
        if store.endedHere {
            controller.request(CXTransaction(action: CXEndCallAction(call: current.uuid))) { _ in }
            return
        }
        let reason: CXCallEndedReason
        switch store.phase {
        case .ended(.missed): reason = .unanswered
        case .ended(.answeredElsewhere): reason = .answeredElsewhere
        case .ended(.failed): reason = .failed
        default: reason = .remoteEnded
        }
        provider.reportCall(with: current.uuid, endedAt: nil, reason: reason)
    }

    private static func update(title: String, conversation: String, video: Bool) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: conversation)
        update.localizedCallerName = title
        update.hasVideo = video
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        return update
    }

    // MARK: - VoIP push token

    private func registerToken() {
        guard let token = voipToken, !registering, let session = ChatRuntime.shared.session, !session.config.preview else { return }
        let client = session.store.client
        registering = true
        Task { [weak self] in
            defer { self?.registering = false }
            // The socket may still be connecting at launch; give it a moment.
            for _ in 0..<60 where !client.isConnected { try? await Task.sleep(nanoseconds: 500_000_000) }
            guard client.supports("push_apns_voip") else { return }
            #if DEBUG
            let environment = "sandbox"
            #else
            let environment = "production"
            #endif
            guard (try? await client.request("register_push", ["platform": "apns_voip", "token": token, "environment": environment], as: EmptyPayload.self)) != nil,
                  ChatRuntime.shared.session === session else { return }
            self?.registered = token
        }
    }

    fileprivate func pushArrived(_ payload: [AnyHashable: Any], completion: @escaping () -> Void) {
        let text = { (key: String) -> String? in (payload[key] as? String) ?? (payload[key] as? NSNumber)?.stringValue }
        // Apple's rule: every VoIP push is reported to CallKit at once, even one that turns out stale.
        let uuid = UUID()
        // A call I am added to (`kind` = `party`) names who added me as its caller, and says what it is.
        let party = text("kind") == "party"
        // The name I gave the caller, if this device has opened it (ChatStore+PersonalNames.swift); else the server's.
        let name = ChatRuntime.shared.session?.store.personalName(user: text("created_by")) ?? text("caller_name") ?? Brand.app
        let title = party ? Strings.Calls.groupCallFrom(name) : name
        let video = text("video") == "1" || payload["video"] as? Bool == true
        launch()
        guard let provider else { completion(); return }
        guard let id = text("call_id"), let conversation = text("conversation_id"), let caller = text("created_by") else {
            provider.reportNewIncomingCall(with: uuid, update: Self.update(title: title, conversation: "", video: false)) { _ in
                provider.reportCall(with: uuid, endedAt: nil, reason: .failed)
                completion()
            }
            return
        }
        var call = CallInfo(id: id, conversation_id: conversation, kind: party ? .party : .direct, video: video, state: party ? "active" : "ringing", created_by: caller)
        if party { call.mine = "ringing" }
        // The same call, already ringing from the socket (its confirmation did not reach the server in time) or from an earlier
        // push: reported under its own UUID, which CallKit refuses as known — that counts as reported, and nothing rings twice.
        if let known = current.flatMap({ $0.store.call?.id == id ? $0.uuid : nil }) ?? pushed.flatMap({ $0.call.id == id ? $0.uuid : nil })
            ?? waiting.flatMap({ $0.call.id == id ? $0.uuid : nil }) {
            provider.reportNewIncomingCall(with: known, update: Self.update(title: title, conversation: conversation, video: video)) { _ in completion() }
            return
        }
        // The call before has ended and only its last line is on screen: it is no reason for «занято».
        // (CallKit has heard of its end already, so `current` no longer holds it: the centre knows whether one lingers.)
        center.closeEnded()
        // A call while I talk waits over this one (call waiting); a third while one waits finds the line busy.
        if waiting == nil, center.takesWaiting {
            waiting = (call, uuid, .none)
            provider.reportNewIncomingCall(with: uuid, update: Self.update(title: title, conversation: conversation, video: video)) { [weak self] error in
                Task { @MainActor in
                    if error != nil { if self?.waiting?.uuid == uuid { self?.waiting = nil }; self?.center.declineBusy(call) }
                    else { self?.center.waitingPushed(call, fromName: name) }
                    completion()
                }
            }
            return
        }
        if current != nil || center.store != nil {
            provider.reportNewIncomingCall(with: uuid, update: Self.update(title: title, conversation: conversation, video: video)) { _ in
                provider.reportCall(with: uuid, endedAt: nil, reason: .unanswered)
                completion()
            }
            center.declineBusy(call)
            return
        }
        pushed = (call, uuid)
        // Closed for good, the app has no chat session to answer, decline or hear a cancel with: it signs in and starts one.
        center.wake()
        provider.reportNewIncomingCall(with: uuid, update: Self.update(title: title, conversation: conversation, video: video)) { [weak self] error in
            Task { @MainActor in
                if error != nil { self?.pushed = nil } else { self?.center.ring(call) }
                completion()
            }
        }
        // Without a chat session the call cannot be answered; it stops ringing like an unanswered one, or, answered on the
        // lock screen already, ends as a call that did not connect.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard let self, self.pushed?.uuid == uuid else { return }
            self.pushed = nil
            let answered = self.answeredEarly == uuid
            if answered { self.answeredEarly = nil }
            provider.reportCall(with: uuid, endedAt: nil, reason: answered ? .failed : .unanswered)
        }
    }
}

extension CallSystem: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) {
        MainActor.assumeIsolated {
            let waited = waiting != nil
            ownMutes = []
            current?.store.hangUp(); current = nil; pushed = nil; waiting = nil; answeredEarly = nil; audioActive = false; audioForced = false; CallAudio.released()
            // The system dropped its calls: a waiting one leaves the call's screen too, and its caller stops ringing.
            if waited { center.declineWaiting() }
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        MainActor.assumeIsolated {
            // Of a call hung up at once, with the next one placed already, nothing is said.
            if let current, current.uuid == action.callUUID { provider.reportOutgoingCall(with: current.uuid, startedConnectingAt: nil) }
            // What the session is for, before the action is fulfilled; the system activates it after (CallAudio).
            CallAudio.prepare()
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        MainActor.assumeIsolated {
            // «Завершить и ответить» on the system's banner: CallKit has ended the call going on (its own end action came
            // first) and answers the waiting one, whose screen now takes the call's place.
            if var waiting, waiting.uuid == action.callUUID {
                if waiting.answered == .inApp { CallAudio.prepare(); action.fulfill(); return }
                waiting.answered = .system
                self.waiting = waiting
                CallAudio.prepare()
                center.acceptWaiting(fromSystem: true)
                action.fulfill()
                return
            }
            guard let store = current?.store, current?.uuid == action.callUUID else {
                // Answered on the lock screen of a phone the push just woke, before the chat session is up: the call is taken
                // as soon as it is (`ringing`). Fulfilled now, so the system shows the call connecting and hands over the audio.
                if pushed?.uuid == action.callUUID { answeredEarly = action.callUUID; CallAudio.prepare(); action.fulfill() } else { action.fail() }
                return
            }
            CallAudio.prepare()
            store.accept()
            center.expand()
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated {
            // «Отклонить» on the system's banner of a waiting call: the call going on stays.
            if let waiting, waiting.uuid == action.callUUID {
                self.waiting = nil
                center.declineWaiting()
                action.fulfill()
                return
            }
            guard let store = current?.store, current?.uuid == action.callUUID else {
                // Declined before the chat session took the pushed call: the server hears it once a socket is up, so the caller
                // stops ringing instead of waiting out the ring.
                if let pushed, pushed.uuid == action.callUUID { center.declineLater(pushed.call); self.pushed = nil }
                if answeredEarly == action.callUUID { answeredEarly = nil }
                action.fulfill()
                return
            }
            endingFromSystem = true
            store.hangUp()
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        MainActor.assumeIsolated {
            // The app's own word come back: the button may have been pressed again since, and the last press holds.
            if ownMutes.remove(action.uuid) != nil { action.fulfill(); return }
            if let store = current?.store, store.local.micOn == action.isMuted {
                reportedMuted = action.isMuted
                store.toggleMicrophone()
            }
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated { audioForced = false; audioActive = true; CallAudio.activated(); onAudio?(true); center.audioChanged() }
    }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated { audioForced = false; audioActive = false; onAudio?(false); CallAudio.released(); center.audioChanged() }
    }
}

extension CallSystem: PKPushRegistryDelegate {
    nonisolated func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
        let token = credentials.token.map { String(format: "%02x", $0) }.joined()
        MainActor.assumeIsolated {
            voipToken = token
            registerToken()
        }
    }

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload, for type: PKPushType, completion: @escaping () -> Void) {
        let body = payload.dictionaryPayload
        MainActor.assumeIsolated { pushArrived(body, completion: completion) }
    }
}
