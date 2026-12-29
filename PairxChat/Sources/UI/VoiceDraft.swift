import AVFoundation
import Foundation

/// A voice message being recorded: a pause closes the piece recorded so far into a file of its own, so
/// the recording can be heard, trimmed and recorded on. The pieces are joined without re-encoding for listening; only
/// the message that goes out is written once more, with its trim (`export`).
@MainActor
final class VoiceDraft {
    /// The recorder's meter is read this often (`PairxChatController.startVoiceSegment`): a level per step.
    static let meterStep: TimeInterval = 0.05

    private(set) var segments: [(url: URL, duration: TimeInterval)] = []
    /// The meter's peaks over the whole recording, one per `meterStep`.
    var levels: [Float] = []

    /// The length of the pieces already closed.
    var duration: TimeInterval { segments.reduce(0) { $0 + $1.duration } }

    func append(_ url: URL, duration: TimeInterval) {
        guard duration > 0 else { try? FileManager.default.removeItem(at: url); return }
        segments.append((url, duration))
    }

    /// The pieces one after the other, to listen to; nil when none of them can be read.
    func composition() async -> AVAsset? {
        if segments.count == 1 { return AVURLAsset(url: segments[0].url) }
        let joined = AVMutableComposition()
        guard let track = joined.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        var at = CMTime.zero
        for segment in segments {
            let asset = AVURLAsset(url: segment.url)
            guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                  let length = try? await asset.load(.duration), length > .zero else { continue }
            try? track.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: source, at: at)
            at = CMTimeAdd(at, length)
        }
        return at > .zero ? joined : nil
    }

    /// The levels the message's bubble shows for the part `range` of the recording (seconds).
    func waveform(_ range: ClosedRange<TimeInterval>?) -> [Int] {
        VoiceWaveform.levels(slice(range))
    }

    /// Keeps only `range`: the pieces become one file, and recording goes on after it.
    func keep(_ range: ClosedRange<TimeInterval>) async throws {
        let url = try await write(range)
        let levels = slice(range)
        discard()
        self.levels = levels
        segments = [(url, range.upperBound - range.lowerBound)]
    }

    /// The file that goes out: the recording as it is when it is one untrimmed piece, otherwise joined and trimmed.
    /// The draft no longer owns the file returned (the sender removes it).
    func export(_ range: ClosedRange<TimeInterval>?) async throws -> (url: URL, duration: TimeInterval) {
        if segments.count == 1, range == nil {
            let only = segments.removeFirst()
            return only
        }
        let full = 0...duration
        let kept = range ?? full
        let url = try await write(kept)
        return (url, kept.upperBound - kept.lowerBound)
    }

    /// Removes every piece's file.
    func discard() {
        for segment in segments { try? FileManager.default.removeItem(at: segment.url) }
        segments = []
        levels = []
    }

    static func segmentURL() -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("pairx-voice-\(UUID().uuidString).m4a")
    }

    private func slice(_ range: ClosedRange<TimeInterval>?) -> [Float] {
        guard let range, !levels.isEmpty else { return levels }
        let total = max(duration, 0.001)
        let from = max(0, min(levels.count - 1, Int(range.lowerBound / total * Double(levels.count))))
        let to = max(from + 1, min(levels.count, Int((range.upperBound / total * Double(levels.count)).rounded(.up))))
        return Array(levels[from..<to])
    }

    private func write(_ range: ClosedRange<TimeInterval>) async throws -> URL {
        guard let asset = await composition(),
              let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else { throw URLError(.cannotCreateFile) }
        let url = Self.segmentURL()
        session.outputURL = url
        session.outputFileType = .m4a
        session.timeRange = CMTimeRange(start: CMTime(seconds: range.lowerBound, preferredTimescale: 1000),
                                        end: CMTime(seconds: range.upperBound, preferredTimescale: 1000))
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { done.resume() }
        }
        guard session.status == .completed else { try? FileManager.default.removeItem(at: url); throw session.error ?? URLError(.cannotCreateFile) }
        return url
    }
}
