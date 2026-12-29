#if canImport(LiveKit)
import AVFoundation
import LiveKit

/// The sound of the others as LiveKit decoded it, handed to their ears (`CallCaptionEar`) beside its way to the speaker. It only looks at the
/// sound: neither the audio session nor the engine is touched, and what is heard does not change.
@available(iOS 26.0, *)
@MainActor final class CallCaptionTaps {
    private final class Tap: NSObject, AudioRenderer, @unchecked Sendable {
        let ear: CallCaptionEar
        init(ear: CallCaptionEar) { self.ear = ear }
        func render(pcmBuffer: AVAudioPCMBuffer) { ear.feed(pcmBuffer) }
    }
    private var taps: [String: (track: RemoteAudioTrack, tap: Tap)] = [:]

    /// A person who came back after a reconnect is on another track: the ear moves to it.
    func listen(_ ear: CallCaptionEar, to track: RemoteAudioTrack, of identity: String) {
        if let old = taps[identity] {
            if old.track === track, old.tap.ear === ear { return }
            old.track.remove(audioRenderer: old.tap)
        }
        let tap = Tap(ear: ear)
        track.add(audioRenderer: tap)
        taps[identity] = (track, tap)
    }
    func leave(_ identity: String) {
        guard let old = taps.removeValue(forKey: identity) else { return }
        old.track.remove(audioRenderer: old.tap)
    }
    func leaveAll() { for identity in Array(taps.keys) { leave(identity) } }
}
#endif
