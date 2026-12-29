import AVFoundation

/// The app's one audio session, as players and recorders outside calls take and give it back.
///
/// During a call the session is CallKit's: the call's engine captures and plays through it. Anything else that sets its
/// category or deactivates it stops the microphone and the sound of the call at once, while the connection stays up —
/// both sides go silent and have to call again (two iPhones: the chat list, not on screen, stopped the voice
/// player on each of its updates, and the player gave the session back). So, while a call is on, nobody else touches it:
/// what plays then plays through the call's session as it is.
@MainActor enum AppAudio {
    /// A call rings, connects or runs on this phone: from CallKit's first word of it (a push on the lock screen, before the app
    /// has the call itself) until its audio session is given back.
    static var inCall: Bool { CallCenter.shared.holdsAudio }

    /// Sets the session up for playing or recording and activates it; left alone during a call.
    static func take(_ category: AVAudioSession.Category, mode: AVAudioSession.Mode = .default, options: AVAudioSession.CategoryOptions = []) throws {
        guard !inCall else { return }
        let audio = AVAudioSession.sharedInstance()
        try audio.setCategory(category, mode: mode, options: options)
        try audio.setActive(true)
    }

    /// Activates the session as it is set up (a paused player going on); left alone during a call.
    static func resume() {
        guard !inCall else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    /// Gives the session back so other apps' audio may go on; left alone during a call.
    static func release() {
        guard !inCall else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// The session calls block until the audio hardware answers (giving the session back waits for playback to stop):
    /// a tenth of a second or more on the main thread stops whatever moves on screen. The media viewer makes them here,
    /// one after another in the order asked, so a video paged away from gives the session back before the next takes it.
    private static let queue = DispatchQueue(label: "org.pairx.app-audio", qos: .userInitiated)

    /// `take`, off the main thread.
    static func takeLater(_ category: AVAudioSession.Category, mode: AVAudioSession.Mode = .default, options: AVAudioSession.CategoryOptions = []) {
        guard !inCall else { return }
        queue.async {
            let audio = AVAudioSession.sharedInstance()
            try? audio.setCategory(category, mode: mode, options: options)
            try? audio.setActive(true)
        }
    }

    /// `release`, off the main thread.
    static func releaseLater() {
        guard !inCall else { return }
        queue.async { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }
}
