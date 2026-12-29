import AVFoundation
import Foundation

/// A video encoded anew at the size promised: H.264 at an average bitrate of our own choosing and AAC. The system's export
/// presets choose the bitrate themselves, and for a 720p picture «highest quality» writes several times what the review
/// screen tells the person (VideoQuality.bitsPerSecond).
enum VideoEncoder {
    /// What the whole file may take a second, sound included, and how many frames a second it keeps.
    struct Target: Equatable, Sendable {
        var bitsPerSecond: Double
        var framesPerSecond: Double
    }

    /// Past this a smaller picture has no use for more frames: they would share the same bits.
    static let smallPictureFrames: Double = 30
    private static let largeSide = 1280

    /// The target of a video made `output` large. `quality`: the bitrate its choice promised; nil keeps the original's
    /// size, and then about its bitrate, within reason for the picture. Never more than the source has.
    static func target(quality promised: Double?, output: CGSize, source bitsPerSecond: Double, frames: Double) -> Target {
        let small = max(output.width, output.height) <= CGFloat(largeSide)
        let kept = promised != nil && small ? min(frames, smallPictureFrames) : min(frames, 60)
        // 10 Mbit/s for 1080p at 30 frames; more for more frames, though not twice as much for twice as many.
        let sensible = 10_000_000 * max(0.1, output.width * output.height / (1920 * 1080)) * (kept > 45 ? 1.5 : 1)
        var rate = promised ?? sensible
        if bitsPerSecond > 0 { rate = min(rate, bitsPerSecond) }
        return Target(bitsPerSecond: rate, framesPerSecond: max(1, kept))
    }

    /// Reads `asset` through `composition` and writes it to `destination`, its index in front. `sound`: the tracks mixed into
    /// the one written. Cancelling the task stops it; nothing is left at `destination` unless it is whole.
    static func write(_ asset: AVAsset, composition: AVVideoComposition, sound: [AVAssetTrack], target: Target, to destination: URL,
                      progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let video = try await asset.loadTracks(withMediaType: .video)
        let duration = try await asset.load(.duration).seconds
        guard !video.isEmpty, let drawn = composition.mutableCopy() as? AVMutableVideoComposition else { throw MediaEditRendering.ExportError.noVideo }
        // An HDR picture is brought into the range every phone shows, rather than read as if it were in it.
        drawn.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        drawn.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        drawn.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        let slowest = CMTime(value: 1, timescale: CMTimeScale(target.framesPerSecond.rounded()))
        if drawn.frameDuration < slowest { drawn.frameDuration = slowest }

        let reader = try AVAssetReader(asset: asset)
        let pictures = AVAssetReaderVideoCompositionOutput(videoTracks: video, videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
        pictures.videoComposition = drawn
        pictures.alwaysCopiesSampleData = false
        guard reader.canAdd(pictures) else { throw MediaEditRendering.ExportError.failed }
        reader.add(pictures)

        var sounds: AVAssetReaderOutput?
        var channels = 0, sampleRate = 44_100.0
        if !sound.isEmpty {
            for track in sound {
                for format in try await track.load(.formatDescriptions) {
                    guard let basic = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { continue }
                    channels = max(channels, Int(basic.mChannelsPerFrame)); sampleRate = max(sampleRate, basic.mSampleRate)
                }
            }
            channels = channels == 1 ? 1 : 2; sampleRate = min(48_000, sampleRate)
            let output = AVAssetReaderAudioMixOutput(audioTracks: sound, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false])
            output.alwaysCopiesSampleData = false
            // The sound goes with the picture or the video is not made: it is never lost without a word.
            guard reader.canAdd(output) else { throw MediaEditRendering.ExportError.failed }
            reader.add(output); sounds = output
        }

        let writer = try AVAssetWriter(outputURL: destination, fileType: destination.pathExtension.lowercased() == "mov" ? .mov : .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let soundBits = channels > 1 ? 128_000 : 64_000, pictureBits = Int(VideoQuality.pictureBits(of: target.bitsPerSecond))
        let pictureIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(drawn.renderSize.width), AVVideoHeightKey: Int(drawn.renderSize.height),
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: pictureBits,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoH264EntropyModeKey: AVVideoH264EntropyModeCABAC,
                AVVideoExpectedSourceFrameRateKey: Int(target.framesPerSecond.rounded()),
                // A seek lands on a whole picture no further than two seconds away.
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
            ] as [String: Any],
        ])
        pictureIn.expectsMediaDataInRealTime = false
        guard writer.canAdd(pictureIn) else { throw MediaEditRendering.ExportError.failed }
        writer.add(pictureIn)
        var soundIn: AVAssetWriterInput?
        if sounds != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: soundBits])
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { throw MediaEditRendering.ExportError.failed }
            writer.add(input); soundIn = input
        }

        let stop = Stop()
        do {
            guard writer.startWriting(), reader.startReading() else { throw writer.error ?? reader.error ?? MediaEditRendering.ExportError.failed }
            writer.startSession(atSourceTime: .zero)
            nonisolated(unsafe) let picture = (pictureIn, pictures as AVAssetReaderOutput), speech = soundIn.flatMap { input in sounds.map { (input, $0) } }
            await withTaskCancellationHandler {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask {
                        await pump(picture.0, picture.1, label: "picture", stop: stop) { time in
                            guard duration > 0, time.isFinite else { return }
                            progress?(min(1, max(0, time / duration)))
                        }
                    }
                    if let speech { group.addTask { await pump(speech.0, speech.1, label: "sound", stop: stop) } }
                }
            } onCancel: { stop.now() }
            try Task.checkCancellation()
            guard reader.status == .completed, writer.status == .writing else { throw reader.error ?? writer.error ?? MediaEditRendering.ExportError.failed }
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? MediaEditRendering.ExportError.failed }
            try Task.checkCancellation()
            progress?(1)
        } catch {
            reader.cancelReading()
            if writer.status == .writing { writer.cancelWriting() }
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private final class Stop: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var isSet: Bool { lock.withLock { stopped } }
        func now() { lock.withLock { stopped = true } }
    }

    /// Moves one track's samples until they end, the writer refuses one, or `stop`.
    private static func pump(_ input: AVAssetWriterInput, _ output: AVAssetReaderOutput, label: String, stop: Stop, at time: (@Sendable (Double) -> Void)? = nil) async {
        nonisolated(unsafe) let input = input, output = output
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            var ended = false
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "org.zeyt.video-encoder." + label, qos: .userInitiated)) {
                while !ended, input.isReadyForMoreMediaData {
                    let went = autoreleasepool { () -> Bool in
                        guard !stop.isSet, let sample = output.copyNextSampleBuffer() else { return false }
                        time?(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                        guard input.append(sample) else { stop.now(); return false }
                        return true
                    }
                    if !went { ended = true; input.markAsFinished(); done.resume() }
                }
            }
        }
    }
}
