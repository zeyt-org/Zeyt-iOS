import AVFoundation

/// The audio session of a call, and the only code that sets it up.
///
/// With CallKit the session is the system's to activate and release; the app's part is to say, before it answers CallKit's
/// action, what the session is for (Apple's rule for CallKit apps). So the category is set once, to play and record as a voice
/// chat, in the action of placing or answering the call, and never changes while the call runs. The media SDK is told to keep
/// its hands off (`LiveKitCallMedia.init`): left to itself it set the session up by what its engine happened to start with —
/// for playback only when the other side's sound came before my microphone, as it does for whoever answers — and changed the
/// category under the running call a moment later, which takes the system's voice processing down with it. Two calls that
/// connected and began in silence may have been that; it was not proved.
///
/// The speaker is an override of the output on that one category, as the Phone app's speaker button is: no change of
/// category or mode in the middle of a call. A headset or a car is left the sound unless the person chose the speaker over it, and
/// a route changed outside the app — in the system's panel, by AirPods put in — is followed, not undone (`CallSpeakerWish`).
@MainActor enum CallAudio {
    /// The speaker as the call and the person want it; applied whenever the session is the call's.
    private static var wish = CallSpeakerWish()
    /// The session is active for the call: only then does the phone's route say anything about it.
    private(set) static var active = false
    /// A device that played the call and is not among the inputs. iOS lists connected inputs, not outputs, so headphones without
    /// a microphone are only known from having been the route.
    private static var seen: CallAudioOutput?
    /// The route was set here a moment ago: the system may still pass through another one on the way, which is nobody's choice.
    private static var settling: Task<Void, Never>?
    /// The output, or what there is to choose from, may be another now.
    static var onOutput: (() -> Void)?
    /// The session was activated here, not by CallKit (`forced`), so it is released here too.
    private static var ownsActivation = false
    /// The session was set up for a call here, so its category is given back here; nobody else's set-up is undone.
    private static var prepared = false

    /// Before CallKit's action of placing or answering a call is fulfilled: what the session is for. Not activated here.
    static func prepare() {
        prepared = true
        let audio = AVAudioSession.sharedInstance()
        // While the microphone records iOS mutes every tap of the phone, the call's own buttons with it.
        try? audio.setAllowHapticsAndSystemSoundsDuringRecording(true)
        guard audio.category != .playAndRecord || audio.mode != .voiceChat else { return }
        do {
            try audio.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP, .allowBluetoothA2DP])
            // What WebRTC asks for itself when it configures a session (20 ms); a hint the system may round.
            try? audio.setPreferredIOBufferDuration(0.02)
        } catch {
            NSLog("CallAudio: the session could not be set up for a call: \(error)")
        }
    }

    /// CallKit activated the session: it is the call's until `released`.
    static func activated() {
        // A set-up that failed before the activation (the session busy elsewhere) gets its second try now.
        prepare()
        active = true
        applyRoute()
    }

    /// CallKit would not take the answer (it no longer knows the call): the call runs without it, on a session the app
    /// activates itself.
    static func forced() {
        prepare()
        do { try AVAudioSession.sharedInstance().setActive(true); ownsActivation = true } catch {
            NSLog("CallAudio: the session could not be activated without CallKit: \(error)")
        }
        active = true
        applyRoute()
    }

    /// The call's button: the speaker even over a headset, or off it.
    static func route(speaker: Bool) {
        wish.choose(speaker)
        applyRoute()
    }

    /// A new call, or its first camera: the speaker rather than the earpiece, but not rather than a headset. Whether it plays.
    static func prefer(speaker: Bool) -> Bool {
        wish.prefer(speaker)
        if speaker, active, let playing {
            // On a headset now: the session is left as it is. At the ear with a headset connected but not in use, the person has
            // chosen the phone, and with a camera on the phone is no longer at the ear.
            if playing.external { return false }
            if playing.kind == .earpiece { wish.choose(true) }
        }
        applyRoute()
        return wish.overrides(external: external != nil)
    }

    /// The system says the route changed (CallAudioRoutes hears it).
    static func routeChanged(_ reason: AVAudioSession.RouteChangeReason?) {
        guard active else { return }
        if let device = playing, device.external { seen = listed == nil ? device : nil } else if reason == .oldDeviceUnavailable { seen = nil }
        let cause: CallSpeakerWish.Cause = reason == .newDeviceAvailable ? .deviceCame : reason == .oldDeviceUnavailable ? .deviceGone : .other
        // While it settles only a device coming or going is news; the rest is looked at once it has.
        if settling == nil || cause != .other { follow(cause) }
        onOutput?()
    }

    private static func follow(_ cause: CallSpeakerWish.Cause) {
        guard let playing else { return }
        if wish.follow(playing.kind, cause: cause, external: external != nil) { applyRoute() }
    }

    /// Where the call's sound comes out; until the route has settled, where it is on its way to.
    static var output: CallAudioOutput {
        if active, settling == nil, let playing { return playing }
        return wish.overrides(external: external != nil) ? CallAudioOutput(.speaker) : external ?? CallAudioOutput(.earpiece)
    }

    /// The headset or the car the sound can go to besides the phone, whether it goes there now or not.
    static var external: CallAudioOutput? {
        if let playing, playing.external { return playing }
        return listed ?? seen
    }

    /// A connected device among the inputs: only what is surely an output too, which a USB microphone is not.
    private static var listed: CallAudioOutput? {
        (AVAudioSession.sharedInstance().availableInputs ?? []).lazy.compactMap { $0.portType == .usbAudio ? nil : output($0) }.first
    }

    /// The route of now, as iOS has it.
    private static var playing: CallAudioOutput? {
        AVAudioSession.sharedInstance().currentRoute.outputs.lazy.compactMap(output).first
    }

    private static func output(_ port: AVAudioSessionPortDescription) -> CallAudioOutput? {
        switch port.portType {
        case .builtInReceiver: return CallAudioOutput(.earpiece)
        case .builtInSpeaker: return CallAudioOutput(.speaker)
        case .bluetoothHFP, .bluetoothA2DP, .bluetoothLE: return CallAudioOutput(.bluetooth, name: port.portName)
        case .headphones, .headsetMic, .usbAudio, .lineOut: return CallAudioOutput(.headphones, name: port.portName)
        case .carAudio: return CallAudioOutput(.car, name: port.portName)
        case .airPlay, .HDMI: return CallAudioOutput(.airPlay, name: port.portName)
        default: return nil
        }
    }

    /// The session is no longer the call's: CallKit released it, or the call that ran without CallKit ended. The category goes
    /// back to the app's ordinary one; players and recorders set their own when they start (AppAudio).
    static func released() {
        let audio = AVAudioSession.sharedInstance()
        active = false
        seen = nil
        settling?.cancel(); settling = nil
        if ownsActivation {
            ownsActivation = false
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
        }
        guard prepared else { return }
        prepared = false
        if audio.category == .playAndRecord { try? audio.setCategory(.soloAmbient, mode: .default) }
        try? audio.setAllowHapticsAndSystemSoundsDuringRecording(false)
    }

    /// Only a session set up for the call is rerouted; before its activation the override fails and `activated` applies it.
    private static func applyRoute() {
        let audio = AVAudioSession.sharedInstance()
        guard audio.category == .playAndRecord else { return }
        try? audio.overrideOutputAudioPort(wish.overrides(external: external != nil) ? .speaker : .none)
        guard active else { return }
        settling?.cancel()
        settling = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            settling = nil
            follow(.settled)
            onOutput?()
        }
        onOutput?()
    }
}
