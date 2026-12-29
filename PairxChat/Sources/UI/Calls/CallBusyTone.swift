import AVFoundation
import UIKit

/// «Занято», as a phone says it: three short tones of 425 Hz in the ear, and a tap of the phone itself. The caller holds the
/// phone to the ear by the time the answer comes, and the line on the screen alone goes unread.
///
/// The tones play after CallKit has heard the call is over and given its audio session back: until then the session is the
/// call's (AppAudio), and one more owner of it is how calls went silent. If the session does not come back in time, the tones
/// are left out; the screen and the tap still say it.
@MainActor final class CallBusyTone: NSObject, AVAudioPlayerDelegate {
    /// CallKit still rings, runs or holds the audio of a call (CallSystem.engaged).
    private let engaged: () -> Bool
    private var player: AVAudioPlayer?
    private var waiting: Task<Void, Never>?
    private var holdsSession = false

    init(engaged: @escaping () -> Bool) { self.engaged = engaged }

    /// `speaker`: a video call is held in front of the face, so its tones come from the loudspeaker; a voice call's from the earpiece.
    func play(speaker: Bool) {
        stop()
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        waiting = Task { [weak self] in
            // CallKit gives the session back a moment after the call is reported over.
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, !Task.isCancelled else { return }
                if !self.engaged() { self.start(speaker: speaker); return }
            }
        }
    }

    /// The screen closed, or another call came: silence, and the session goes back unless a call has it now.
    func stop() {
        waiting?.cancel(); waiting = nil
        player?.stop(); player = nil
        release()
    }

    private func start(speaker: Bool) {
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.playAndRecord, mode: .voiceChat, options: speaker ? [.defaultToSpeaker, .allowBluetooth] : [.allowBluetooth])
            try audio.setActive(true)
            holdsSession = true
            let player = try AVAudioPlayer(data: Self.tones, fileTypeHint: AVFileType.wav.rawValue)
            player.delegate = self
            self.player = player
            if !player.play() { stop() }
        } catch { stop() }
    }

    private func release() {
        guard holdsSession else { return }
        holdsSession = false
        if !engaged() { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in if self?.player === player { self?.stop() } }
    }

    /// Three tones of 0.35 s with 0.35 s between, 425 Hz (the busy tone of Russian and European networks), as a WAV in memory.
    private static let tones = CallTone.wav(on: 0.35, off: 0.35, times: 3, trailing: false)
}
