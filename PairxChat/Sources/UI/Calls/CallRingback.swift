import AVFoundation

/// The tones of a call, made in memory: 425 Hz, the tone of Russian and European networks.
enum CallTone {
    /// `times` tones of `on` seconds with `off` seconds between them, and after the last one too when `trailing` (a tone that
    /// loops), as a WAV.
    static func wav(on: Double, off: Double, times: Int, trailing: Bool) -> Data {
        let rate = 16_000.0, edge = 0.01
        var samples: [Int16] = []
        for index in 0..<times {
            let count = Int(rate * on)
            for n in 0..<count {
                let t = Double(n) / rate
                // Edges fade over 10 ms: a tone cut at full height clicks.
                let envelope = min(1, t / edge, (on - t) / edge)
                samples.append(Int16(sin(2 * .pi * 425 * t) * envelope * 0.3 * Double(Int16.max)))
            }
            if trailing || index < times - 1 { samples.append(contentsOf: [Int16](repeating: 0, count: Int(rate * off))) }
        }
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); put(36 + bytes); data.append(contentsOf: Array("WAVEfmt ".utf8))
        put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate) * 2); put(UInt16(2)); put(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); put(bytes)
        for sample in samples { put(sample) }
        return data
    }
}

/// The ringback of a personal call I place: a second of tone every five, as a phone line gives it, from the moment the call is
/// placed until it is answered, refused or given up.
///
/// A real call's audio session is CallKit's and is set up by CallAudio alone: the tone only plays into it while it is active,
/// and never configures, activates or releases it — one more owner of the session is how calls went silent. The demo has no
/// CallKit, so there the tone holds a session of its own, as CallBusyTone does.
@MainActor final class CallRingback {
    private var player: AVAudioPlayer?
    private var holdsSession = false

    /// `ownSession`: the demo, where nobody else activates the session. `speaker` matters only then (a video call is held in
    /// front of the face); a real call's route is CallAudio's.
    func play(ownSession: Bool, speaker: Bool) {
        guard player == nil else { return }
        do {
            if ownSession {
                let audio = AVAudioSession.sharedInstance()
                try audio.setCategory(.playAndRecord, mode: .voiceChat, options: speaker ? [.defaultToSpeaker, .allowBluetoothHFP] : [.allowBluetoothHFP])
                try audio.setActive(true)
                holdsSession = true
            }
            let player = try AVAudioPlayer(data: Self.tone, fileTypeHint: AVFileType.wav.rawValue)
            player.numberOfLoops = -1
            self.player = player
            if !player.play() { stop() }
        } catch { stop() }
    }

    func stop() {
        player?.stop(); player = nil
        guard holdsSession else { return }
        holdsSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private static let tone = CallTone.wav(on: 1, off: 4, times: 1, trailing: true)
}
