#if canImport(LiveKit)
import AVFoundation
import LiveKit
import UIKit

/// The media room on LiveKit: frames are encrypted on the device with the keys CallStore
/// exchanges; the server only forwards them.
@MainActor final class LiveKitCallMedia: NSObject, CallMedia {
    var onEvent: ((CallMediaEvent) -> Void)?
    /// Video tracks appeared or went away: the screen asks `track(for:)` again.
    var onTracks: (() -> Void)?
    private let keys = BaseKeyProvider(isSharedKey: false)
    private var room: Room?
    private var localIdentity = ""
    private weak var system: CallSystem?
    /// The microphone is meant to be on (CallStore's button); the room may not have it yet.
    private var microphoneWanted = false
    /// The camera is meant to be on. Until the room is connected the buttons only change these two: the room then starts what
    /// they say at that moment, not what they said when the call began.
    private var cameraWanted = false
    /// The codec the room allows the camera (`setCameraCodec`): H.265 until CallStore says otherwise.
    private var cameraH265 = true
    /// While the camera goes out again on another codec: its moment out of the room is not shown as the camera turned off.
    private var switchingCodec = false
    /// Both cameras in one picture (CallDualCamera): which is wanted large, kept over a drop so the room come back into has it too.
    let dual = CallDualCamera()
    private var dualWanted: CallCameraSide?
    /// The camera is on its way into the room (`setCamera`): the second one waits for it.
    private var cameraStarting = 0
    /// The changes of the microphone and the camera still going: until the last is done the button says what is wanted (`tracks`).
    private var microphoneChanges = 0
    private var cameraChanges = 0
    /// Turning the camera round: one at a time, and an even number of taps meanwhile cancels out.
    private var flipping = false
    private var flipDue = false
    private var connected = false
    private var microphoneTask: Task<Void, Never>?
    /// The tries now going on, if any: CallKit's session coming meanwhile is left to them, as cancelling one mid-publish would leave
    /// a started track behind.
    private var microphoneTry: UUID?
    /// Seconds in a row the audio engine was found stopped while the call had sound to carry, and how often it was started again
    /// in this room (`watchAudio`).
    private var audioStalled = 0
    private var audioRestarts = 0
    private var audioObservers: [NSObjectProtocol] = []
    /// The call's video measured: codec, hardware, picture, what holds it back (CallVideoStats).
    private let videoStats = CallVideoStats()
    /// The keys' attributes for the room of now, sent until they go out.
    private var attributesPublisher: CallAttributesPublisher?

    init(system: CallSystem?) {
        self.system = system
        super.init()
        dual.onEnded = { [weak self] problem in
            self?.dualWanted = nil
            self?.onEvent?(.dualCameraEnded(problem))
        }
        // The call's audio session is set up by the app and activated by CallKit (CallAudio): the SDK neither configures nor
        // activates nor releases it, and only runs its engine while `engine(active:)` lets it.
        AudioManager.shared.audioSession.isAutomaticConfigurationEnabled = false
        // Muted, the microphone's input goes on with the system's voice processing holding it silent (the SDK's own way of muting,
        // which this does not change), and the system says when it hears speech: a word, never the sound (CallMutedTalk).
        AudioManager.shared.onMutedSpeechActivity = { _, event in
            Task { @MainActor in CallMutedTalk.shared.heard(event == .started) }
        }
        CallSystemEffects.shared.camera = { [weak self] in
            ((self?.room?.localParticipant.firstCameraVideoTrack as? LocalVideoTrack)?.capturer as? CameraCapturer)?.device
        }
        CallSystemEffects.shared.microphone = { [weak self] in self?.connected == true && self?.room?.localParticipant.firstAudioPublication != nil }
        // CallKit owns the audio session: the engine runs only between its activation and release. A call answered on the lock
        // screen before this room existed finds the session active already.
        if let system {
            engine(active: system.audioActive)
            system.onAudio = { [weak self] active in
                guard let self else { return }
                self.engine(active: active)
                // The session came after a try at the microphone that it was missing for: the microphone goes on now.
                if active, self.microphoneWanted, self.microphoneTry == nil, self.room?.localParticipant.firstAudioPublication == nil { self.startMicrophone() }
            }
        }
    }

    /// What can stop the engine under a running call without the call or CallKit knowing.
    private func observeAudio() {
        guard audioObservers.isEmpty, system != nil else { return }
        // The system's audio services restarted (rare, but every engine is dead after it), or an interruption ended (an alarm,
        // Siri): the engine is started again if the session is still the call's.
        for name in [AVAudioSession.mediaServicesWereResetNotification, AVAudioSession.interruptionNotification] {
            audioObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let ended = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).map { $0 == AVAudioSession.InterruptionType.ended.rawValue }
                MainActor.assumeIsolated {
                    guard let self, self.connected, self.system?.audioActive == true else { return }
                    // A reset restarts the engine from nothing; after an interruption it is only let run again.
                    if ended == nil { self.restartEngine() } else if ended == true { self.engine(active: true) }
                }
            })
        }
    }

    private func restartEngine() {
        engine(active: false)
        engine(active: true)
    }

    /// Once a second: the call has sound to carry (my microphone is on, or someone's audio comes in), CallKit's session is ours,
    /// and yet the audio engine does not run. Then the connection is up, the screen shows a call, and nobody hears anything —
    /// as when something else deactivated the audio session. Three seconds of it and the engine is started
    /// again, a few times at most per room, so that a phone that cannot run audio at all is not restarted for ever.
    private func watchAudio(_ room: Room) {
        guard connected, system?.audioActive == true, audioRestarts < 3 else { audioStalled = 0; return }
        let sending = room.localParticipant.firstAudioPublication.map { !$0.isMuted } ?? false
        let receiving = room.remoteParticipants.values.contains { $0.firstAudioPublication.map { !$0.isMuted } ?? false }
        guard sending || receiving, !AudioManager.shared.isEngineRunning else { audioStalled = 0; return }
        audioStalled += 1
        guard audioStalled >= 3 else { return }
        audioStalled = 0
        audioRestarts += 1
        restartEngine()
    }

    /// Lets the audio engine run while CallKit's session is active. With the microphone not allowed yet the SDK refuses the input
    /// (`deviceAccessDenied`), and with it everything: the output alone is let run then, so the other side is heard at least, and
    /// `startMicrophone` asks for the microphone and comes back here.
    private func engine(active: Bool) {
        guard active else { try? AudioManager.shared.setEngineAvailability(.none); return }
        do { try AudioManager.shared.setEngineAvailability(.default) } catch {
            try? AudioManager.shared.setEngineAvailability(AudioEngineAvailability(isInputAvailable: false, isOutputAvailable: true))
        }
    }

    func connect(url: String, token: String, identity: String, microphone: Bool, camera: Bool) async throws {
        try await open(url: url, token: token, identity: identity, relays: [], microphone: microphone, camera: camera)
    }

    func connect(_ join: CallJoin, microphone: Bool, camera: Bool) async throws {
        try await open(url: join.url, token: join.token, identity: join.identity, relays: join.ice_servers ?? [], microphone: microphone, camera: camera)
    }

    private func open(url: String, token: String, identity: String, relays: [CallRelay], microphone: Bool, camera: Bool) async throws {
        localIdentity = identity
        // Turned off while «Соединение…» was on screen, the microphone stays off: it is never live behind a button that says off.
        microphoneWanted = microphone
        cameraWanted = camera
        connected = false
        audioStalled = 0; audioRestarts = 0
        observeAudio()
        // Back into a room after a drop: `disconnect` stopped the engine, and CallKit's session is still ours.
        if let system { engine(active: system.audioActive) }
        let options = RoomOptions(defaultCameraCaptureOptions: CameraCaptureOptions(position: .front, dimensions: .h1080_169),
                                  // H.264, which the phone codes in hardware (VideoToolbox), for a shown screen; the camera publishes H.265 with its
                                  // own options (CallVideoStats.cameraOptions). Unset, the phones agreed on VP8 coded in software.
                                  defaultVideoPublishOptions: VideoPublishOptions(simulcastLayers: CallVideoStats.fallbackLayers, preferredCodec: .h264),
                                  adaptiveStream: true, dynacast: true,
                                  // The camera goes on in the background, for the call's picture in picture (`allowCameraInBackground`);
                                  // where iOS does not let it, the system itself pauses the camera and brings it back.
                                  suspendLocalVideoTracksInBackground: false,
                                  encryptionOptions: EncryptionOptions(keyProvider: keys),
                                  // The tracks' WebRTC statistics, once a second, for CallVideoStats (mine too, despite the name).
                                  reportRemoteTrackStatistics: true)
        let room = Room(delegate: self, roomOptions: options)
        self.room = room
        attributesPublisher = CallAttributesPublisher(room: room)
        // Behind a VPN abroad the media server may be out of reach directly: its signalling then goes through Cloudflare (ServerRoute).
        await ServerRoute.shared.ready()
        let routed = URL(string: url).map { ServerRoute.shared.url($0).absoluteString } ?? url
        // On that way the media may not reach the server directly either: voice and video may relay through Cloudflare's TURN
        // (the server's join gives it). Directly, LiveKit's own servers stay as they are.
        if ServerRoute.shared.way == .cloudflare, !relays.isEmpty {
            let servers = relays.map { IceServer(urls: $0.urls, username: $0.username, credential: $0.credential) }
            try await room.connect(url: routed, token: token, connectOptions: ConnectOptions(iceServers: servers))
        } else {
            try await room.connect(url: routed, token: token)
        }
        // Let go of while connecting (the call ended): nothing starts in a room nobody is in.
        guard self.room === room else { await room.disconnect(); return }
        connected = true
        if microphoneWanted { startMicrophone() }
        // Who is in the room first: their keys are met while the camera starts. Waiting for it kept the call without sound for as
        // long as the camera took, and a camera that hung ran the whole connect timeout out.
        CallAttributesPublisher.trace("LiveKit: комната подключена, уже в ней: \(room.remoteParticipants.count)")
        for participant in room.remoteParticipants.values { arrived(participant) }
        permissions(room.localParticipant.permissions)
        startLevels()
        if cameraWanted {
            Task { @MainActor [weak self] in
                guard let self, self.room === room, self.connected, self.cameraWanted else { return }
                await self.setCamera(true)
            }
        }
    }

    /// Whether the room lets me publish a microphone: a moderator's mute takes it away.
    private func permissions(_ permissions: ParticipantPermissions) {
        onEvent?(.microphoneAllowed(Self.mayPublishMicrophone(permissions)))
        // The room keeps `canUpdateMetadata` for everyone (the keys travel by it): without it these are no real permissions yet,
        // and nobody is to be told a moderator took their sound.
        onEvent?(.soundAllowed(permissions.canSubscribe || !permissions.canUpdateMetadata))
    }
    private static func mayPublishMicrophone(_ permissions: ParticipantPermissions) -> Bool {
        let sources = permissions.canPublishSources
        return permissions.canPublish && (sources.isEmpty || sources.contains(Track.Source.microphone.rawValue))
    }

    /// How loud each person is now, a dozen times a second, for the speaking rings (CallVoiceLevels).
    private var levelTimer: Timer?
    private var levelTicks = 0
    private func startLevels() {
        levelTimer?.invalidate()
        levelTicks = 0
        levelTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 12, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                // Gone without a disconnect: the timer goes with it.
                guard let self, let room = self.room else { timer.invalidate(); return }
                self.levelTicks += 1
                if self.levelTicks % 12 == 0 { self.watchAudio(room) }
                if self.levelTicks % 60 == 0 { self.videoStats.sample(room) }
                var levels: [String: CGFloat] = [:]
                for participant in [room.localParticipant as Participant] + Array(room.remoteParticipants.values) {
                    if let id = participant.identity?.stringValue { levels[id] = CGFloat(participant.audioLevel) }
                }
                CallVoiceLevels.shared.update(levels)
            }
        }
    }

    func disconnect() {
        microphoneTask?.cancel(); microphoneTask = nil; microphoneTry = nil
        connected = false
        levelTimer?.invalidate(); levelTimer = nil
        for observer in audioObservers { NotificationCenter.default.removeObserver(observer) }
        audioObservers = []
        CallVoiceLevels.shared.update([:])
        videoStats.finish()
        dual.end()
        // My shown screen ends with the call: the system's broadcast is told to stop, or it would go on recording into nothing.
        BroadcastManager.shared.requestStop()
        guard let room else { return }
        self.room = nil
        Task { await CallVideoStats.close(room) }
        if system != nil { try? AudioManager.shared.setEngineAvailability(.none) }
    }

    /// A microphone that failed to start (taken by a moderator, the audio session lost) reports itself off again, so the button
    /// shows the truth.
    func setMicrophone(_ on: Bool) async {
        microphoneWanted = on
        // Not in the room yet: `connect` starts what the button says once it is.
        guard connected else { return }
        if on { startMicrophone(); return }
        microphoneTask?.cancel(); microphoneTask = nil; microphoneTry = nil
        guard let room else { return }
        microphoneChanges += 1
        _ = try? await room.localParticipant.setMicrophone(enabled: false)
        microphoneChanges -= 1
        tracks(room.localParticipant)
    }

    /// Turns the microphone on and makes sure the room has it. A first try fails without a sound when the permission is not given
    /// yet and the app is not in front to ask (a call answered on the lock screen, the system's call screen over the app), or when
    /// CallKit's audio session is not there yet: the other side then heard nothing for the whole call (two iPhones, 04–,
    /// no audio track from one of them in 4 calls of 6). So: the permission first, waiting for the app to come to the front; then
    /// tries a little longer apart each time; and, if all fail, the button goes off and the screen says why.
    private func startMicrophone() {
        microphoneTask?.cancel()
        let attempt = UUID()
        microphoneTry = attempt
        microphoneTask = Task { @MainActor [weak self] in
            defer { if self?.microphoneTry == attempt { self?.microphoneTry = nil } }
            var delay: UInt64 = 500_000_000
            for _ in 0..<6 {
                guard let self, self.connected, let room = self.room, self.microphoneWanted, !Task.isCancelled else { return }
                if MicrophoneAccess.now == .undetermined {
                    // iOS shows the question only to an app in front: in the background it would wait for nothing.
                    if UIApplication.shared.applicationState != .active {
                        for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) { break }
                    }
                    guard !Task.isCancelled else { return }
                    _ = await MicrophoneAccess.ask()
                }
                guard self.room === room, self.microphoneWanted, !Task.isCancelled else { return }
                // A listener, or muted by a moderator: no microphone is due, and `microphoneAllowed` tells the store.
                guard Self.mayPublishMicrophone(room.localParticipant.permissions) else { return }
                if MicrophoneAccess.now == .denied { self.microphoneWanted = false; self.onEvent?(.microphoneFailed(denied: true)); return }
                // Allowed only now: the input CallKit's session could not have before.
                if let system = self.system { self.engine(active: system.audioActive) }
                _ = try? await room.localParticipant.setMicrophone(enabled: true)
                guard self.room === room, !Task.isCancelled else { return }
                if let publication = room.localParticipant.firstAudioPublication, !publication.isMuted { self.tracks(room.localParticipant); return }
                try? await Task.sleep(nanoseconds: delay)
                delay *= 2
            }
            guard let self, self.microphoneWanted, !Task.isCancelled, let room = self.room else { return }
            self.microphoneWanted = false
            self.tracks(room.localParticipant)
            self.onEvent?(.microphoneFailed(denied: false))
        }
    }
    /// A camera that failed to start (refused, busy in another app) reports itself off again, so the button shows the truth.
    func setCamera(_ on: Bool) async {
        cameraWanted = on
        // Both go off: none runs on behind a button that says off.
        if !on { dualWanted = nil; dual.end() }
        guard connected, let room else { return }
        if on { cameraStarting += 1 }
        // H.265 for the camera while the room shows it, else H.264 (CallVideoStats.cameraOptions).
        cameraChanges += 1
        await CallVideoStats.setCamera(on, in: room, h265: cameraH265)
        cameraChanges -= 1
        if on { cameraStarting -= 1; allowCameraInBackground() }
        tracks(room.localParticipant)
        if on, self.room === room { await showDual() }
    }
    var dualCameraSupported: Bool { CallDualCamera.supported }
    /// the track stays as it is, only what its frames show changes.
    func setDualCamera(large: CallCameraSide?) async {
        dualWanted = large
        await showDual()
    }
    private func showDual() async {
        // The camera is on its way, for the first time or out of the room and back on another codec: this is called again after it.
        guard connected, cameraStarting == 0, !switchingCodec, let room, dualWanted != nil || dual.large != nil else { return }
        let publication = room.localParticipant.firstCameraPublication
        guard let track = publication?.track as? LocalVideoTrack, publication?.isMuted == false else {
            dual.end()
            // The camera itself did not come on.
            if dualWanted != nil { dualWanted = nil; onEvent?(.dualCameraEnded(.unavailable)) }
            return
        }
        await dual.set(dualWanted, on: track)
    }
    /// The camera keeps recording with the app left while the call is in the system's picture in picture (CallMiniWindow.swift):
    /// iOS lets a calling app do so (multitasking camera access). Asked again with every new camera track and once picture in
    /// picture is set up, as iOS may only say it is supported then.
    func allowCameraInBackground() {
        guard let track = room?.localParticipant.firstCameraVideoTrack as? LocalVideoTrack, let capturer = track.capturer as? CameraCapturer else { return }
        let session = capturer.captureSession
        guard session.isMultitaskingCameraAccessSupported, !session.isMultitaskingCameraAccessEnabled else { return }
        session.beginConfiguration()
        session.isMultitaskingCameraAccessEnabled = true
        session.commitConfiguration()
    }
    var decodesH265: Bool { CallVideoStats.decodesH265 }
    /// someone in the room shows no H.265, or nobody any more.
    func setCameraCodec(h265: Bool) async {
        guard cameraH265 != h265 else { return }
        cameraH265 = h265
        guard connected, let room else { return }
        switchingCodec = true
        await CallVideoStats.switchCodec(h265: h265, in: room) { [weak self] in self?.cameraWanted == true }
        switchingCodec = false
        if self.room === room { allowCameraInBackground(); tracks(room.localParticipant); await showDual() }
    }
    /// «Показать экран»: the whole phone's screen, taken by the broadcast extension (Broadcast) and encrypted here as the
    /// camera is. iOS asks first with its own sheet, so turning it on only brings that sheet up: the SDK publishes the screen
    /// once the broadcast runs, and `tracks` then says it is on. Stopped from the system's red pill, it is unpublished the same way.
    func setScreen(_ on: Bool) async {
        guard connected, let room else { return }
        _ = try? await room.localParticipant.setScreenShare(enabled: on)
        if !on { BroadcastManager.shared.requestStop() }
        tracks(room.localParticipant)
    }
    /// Whether this build can show the screen: the broadcast extension is in the app, and this is a real phone (the Simulator
    /// has no broadcasts).
    static var canShowScreen: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return ScreenShareCaptureOptions.defaultToBroadcastExtension
        #endif
    }
    func switchCamera() async {
        flipDue.toggle()
        // Two at once would both turn to the same side.
        guard !flipping else { return }
        flipping = true
        defer { flipping = false }
        while flipDue {
            flipDue = false
            guard dualWanted == nil, let track = room?.localParticipant.firstCameraVideoTrack as? LocalVideoTrack, let capturer = track.capturer as? CameraCapturer else { return }
            _ = try? await capturer.switchCameraPosition()
        }
    }
    /// The SDK's own preference means nothing once it no longer configures the session: the route is CallAudio's.
    func setSpeaker(_ on: Bool) { CallAudio.route(speaker: on) }
    @discardableResult func preferSpeaker(_ on: Bool) -> Bool { CallAudio.prefer(speaker: on) }
    /// The keys travel by these (CallStore): one that did not go out — the signalling stumbled for a moment — is sent again, or the
    /// call would wait on «Соединение…» for keys nobody sent until its timeout ended it.
    func publish(attributes: [String: String]) async {
        guard let room, let publisher = attributesPublisher else { return }
        // Until the room has them, however long its connection takes to settle (CallAttributesPublisher).
        publisher.publish(attributes) { [weak self] in self?.room === room }
    }

    /// The Swift SDK's senders always encrypt with key slot 0, so a rotated key replaces slot 0 for everyone
    /// (CallStore sends it to peers first; frames in flight may drop for a moment).
    func setFrameKey(_ key: Data, index: Int, for identity: String) {
        keys.setKey(keyData: key, participantId: identity, index: 0)
    }

    /// The camera of someone in the room, for the call screen.
    func track(for identity: String) -> VideoTrack? {
        guard let room else { return nil }
        if identity == localIdentity { return room.localParticipant.firstCameraVideoTrack }
        return room.remoteParticipants.values.first { $0.identity?.stringValue == identity }?.firstCameraVideoTrack
    }

    /// The screen someone shows, for the call screen; nil until its picture is subscribed to.
    func screen(for identity: String) -> VideoTrack? {
        guard let room, identity != localIdentity else { return nil }
        let participant = room.remoteParticipants.values.first { $0.identity?.stringValue == identity }
        return participant?.trackPublications.values.first { $0.source == .screenShareVideo }?.track as? VideoTrack
    }

    /// The microphones of the others by identity, for the call's captions (CallCaptionsModel); a shown screen's sound is not speech of theirs.
    func voices() -> [String: RemoteAudioTrack] {
        var voices: [String: RemoteAudioTrack] = [:]
        for participant in room?.remoteParticipants.values.map({ $0 }) ?? [] {
            guard let identity = participant.identity?.stringValue else { continue }
            voices[identity] = participant.trackPublications.values.first { $0.source == .microphone }?.track as? RemoteAudioTrack
        }
        return voices
    }

    private func arrived(_ participant: RemoteParticipant) {
        guard let identity = participant.identity?.stringValue else { return }
        onEvent?(.joined(identity: identity, attributes: participant.attributes))
        tracks(participant)
    }

    private func tracks(_ participant: Participant) {
        guard let identity = participant.identity?.stringValue else { return }
        var mic = participant.firstAudioPublication.map { !$0.isMuted } ?? false
        // My microphone on its way into the room (`startMicrophone`) is on for the button: «выкл» for the second it takes would
        // also tell CallKit the call is muted. On its way out it is off: pressed quickly, the button must not go back.
        if participant is LocalParticipant, microphoneTry != nil || microphoneChanges > 0 { mic = microphoneWanted }
        var camera = participant.firstCameraPublication.map { !$0.isMuted } ?? false
        // My camera going out again on another codec (`setCameraCodec`) stays on for the button.
        if participant is LocalParticipant, switchingCodec, cameraWanted { camera = true }
        // Between quick presses the room still tells of the ones before.
        if participant is LocalParticipant, cameraChanges > 0 { camera = cameraWanted }
        // Turned off by the room, not by my button: the second one goes with it.
        if participant is LocalParticipant, !camera, dual.large != nil { Task { await showDual() } }
        let screen = participant.trackPublications.values.contains { $0.source == .screenShareVideo && !$0.isMuted }
        onEvent?(.tracks(identity: identity, mic: mic, camera: camera, screen: screen))
        onTracks?()
    }
}

extension LiveKitCallMedia: RoomDelegate {
    // Every event checks that it comes from the room of now. One let go of (`disconnect` before a rejoin) still reports as it closes —
    // its people leaving above all — and a late «left» of the old room would take the same person, back in the new one, off the screen,
    // and end a personal call 40 s later.
    nonisolated func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
        CallAttributesPublisher.trace("LiveKit: пришёл \(String(participant.identity?.stringValue.suffix(6) ?? "?")), атрибуты: \(participant.attributes.keys.sorted().joined(separator: ", "))")
        Task { @MainActor in if self.room === room { self.arrived(participant) } }
    }
    nonisolated func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) {
        guard let identity = participant.identity?.stringValue else { return }
        Task { @MainActor in
            guard self.room === room else { return }
            self.onEvent?(.left(identity: identity)); self.onTracks?()
        }
    }
    nonisolated func room(_ room: Room, participant: Participant, didUpdateAttributes attributes: [String: String]) {
        guard let identity = participant.identity?.stringValue else { return }
        CallAttributesPublisher.trace("LiveKit: атрибуты \(String(identity.suffix(6))) изменились: \(attributes.keys.sorted().joined(separator: ", "))")
        Task { @MainActor in
            guard self.room === room, identity != self.localIdentity else { return }
            self.onEvent?(.attributes(identity: identity, attributes: participant.attributes))
        }
    }
    nonisolated func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
        Task { @MainActor in if self.room === room { self.tracks(participant) } }
    }
    nonisolated func room(_ room: Room, participant: RemoteParticipant, didUnsubscribeTrack publication: RemoteTrackPublication) {
        Task { @MainActor in if self.room === room { self.tracks(participant) } }
    }
    nonisolated func room(_ room: Room, participant: Participant, trackPublication: TrackPublication, didUpdateIsMuted isMuted: Bool) {
        Task { @MainActor in if self.room === room { self.tracks(participant) } }
    }
    nonisolated func room(_ room: Room, participant: LocalParticipant, didPublishTrack publication: LocalTrackPublication) {
        Task { @MainActor in if self.room === room { self.tracks(participant) } }
    }
    // A shown screen comes and goes as a publication: a camera only mutes, a screen is unpublished.
    nonisolated func room(_ room: Room, participant: LocalParticipant, didUnpublishTrack publication: LocalTrackPublication) {
        Task { @MainActor in if self.room === room { self.tracks(participant) } }
    }
    nonisolated func room(_ room: Room, participant: RemoteParticipant, didPublishTrack publication: RemoteTrackPublication) {
        Task { @MainActor in if self.room === room { self.tracks(participant) } }
    }
    nonisolated func room(_ room: Room, participant: RemoteParticipant, didUnpublishTrack publication: RemoteTrackPublication) {
        Task { @MainActor in if self.room === room { self.tracks(participant) } }
    }
    nonisolated func room(_ room: Room, didUpdateSpeakingParticipants participants: [Participant]) {
        let identities = Set(participants.compactMap { $0.identity?.stringValue })
        Task { @MainActor in if self.room === room { self.onEvent?(.speaking(identities)) } }
    }
    nonisolated func room(_ room: Room, participant: Participant, didUpdateConnectionQuality quality: ConnectionQuality) {
        guard let identity = participant.identity?.stringValue else { return }
        let value: CallQuality = quality == .lost ? .lost : quality == .poor ? .poor : .good
        Task { @MainActor in if self.room === room { self.onEvent?(.quality(identity: identity, value)) } }
    }
    nonisolated func room(_ room: Room, didStartReconnectWithMode reconnectMode: ReconnectMode) {
        Task { @MainActor in if self.room === room { self.onEvent?(.reconnecting) } }
    }
    nonisolated func room(_ room: Room, didCompleteReconnectWithMode reconnectMode: ReconnectMode) {
        Task { @MainActor in if self.room === room { self.onEvent?(.reconnected) } }
    }
    nonisolated func room(_ room: Room, participant: Participant, didUpdatePermissions permissions: ParticipantPermissions) {
        guard participant is LocalParticipant else { return }
        Task { @MainActor in if self.room === room { self.permissions(permissions) } }
    }
    nonisolated func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
        // The server let go of me (a moderator took me out, I came in elsewhere, the call's room closed): no network to wait for.
        let removed = error.map { [LiveKitErrorType.participantRemoved, .duplicateIdentity, .roomDeleted].contains($0.type) } ?? true
        Task { @MainActor in
            // Our own disconnect clears `room` first; anything else is the network or the server.
            guard self.room === room else { return }
            self.onEvent?(.disconnected(removed ? nil : Strings.Calls.connectionLost))
        }
    }
}
#endif
