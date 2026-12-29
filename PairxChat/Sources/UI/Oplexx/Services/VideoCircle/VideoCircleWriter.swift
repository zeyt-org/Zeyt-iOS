import AVFoundation

/// Writes a round video message to an MP4 file: the 400×400 squares of `VideoCircleFrames` as H.264 and, when the
/// microphone is used, its sound as AAC at the microphone's own rate.
///
/// - Video: 1 Mbit/s, so that a minute with its sound (about 8 MB) stays under the 10 MB limit of an attachment; a key
///   frame every second, so that the player seeks at once; frames in their order (no B-frames), as a live recording
///   is made; BT.709 colours declared. The index goes at the start of the file, so playback starts before the
///   download ends.
/// - Sound: 64 kbit/s, less where the microphone's rate cannot carry it (a Bluetooth headset's 8 or 16 kHz); sound
///   the encoder will not take is left out rather than the recording.
///
/// - The sound's input is set up from its first sample, and the file begins with the first frame after that, so
///   the two tracks start together; without sound, with the first frame. Sound that has not come a second into the
///   frames is given up rather than the video.
/// - A stop ends the file at the next frame, but not before the video is `MediaLimits.videoCircleMinimumSeconds`
///   long: a recording held long enough is never refused for a frame or two it lacked. Sound after the last frame
///   is left out.
/// - Frames and sound come on the output's queue, and everything but `duration` is used there only.
final class VideoCircleWriter {
    enum Outcome { case written(duration: Double), failed }

    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private var sound: AVAssetWriterInput?
    private var withSound: Bool
    private var waitingSince: CMTime?
    private let done: (Outcome) -> Void
    private var start: CMTime?
    /// The last frame's time, and when it ends (its time and its length).
    private var lastFrame = CMTime.invalid
    private var videoEnd = CMTime.invalid
    private var stopping = false
    private var over = false
    private let lock = NSLock()
    private var written: Double = 0

    /// Seconds of video in the file so far; read from any thread.
    var duration: Double { lock.withLock { written } }

    /// `done` is called once, on any queue, when the file is complete or could not be made.
    init?(file: URL, withSound: Bool, done: @escaping (Outcome) -> Void) {
        try? FileManager.default.removeItem(at: file)
        guard let writer = try? AVAssetWriter(outputURL: file, fileType: .mp4) else { return nil }
        writer.shouldOptimizeForNetworkUse = true
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: VideoCircleFrames.side,
            AVVideoHeightKey: VideoCircleFrames.side,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 1_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoH264EntropyModeKey: AVVideoH264EntropyModeCABAC,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 30,
                AVVideoAllowFrameReorderingKey: false,
            ],
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        // An input made with settings the writer cannot apply raises an exception: they are checked first.
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { return nil }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { return nil }
        writer.add(video)
        self.writer = writer; self.video = video; self.withSound = withSound; self.done = done
    }

    func add(video sample: CMSampleBuffer) {
        guard !over else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        if start == nil, withSound, sound == nil {
            guard let waiting = waitingSince, (time - waiting).seconds > 1 else { waitingSince = waitingSince ?? time; return }
            withSound = false
        }
        if start == nil {
            guard writer.startWriting() else { fail(); return }
            writer.startSession(atSourceTime: time)
            start = time
        }
        guard writer.status == .writing, let start else { fail(); return }
        // A frame no later than the last one is left out: the file's frames only go forward. Not compared with the
        // last frame's end: frames come a little early as often as late, and each of those would be lost.
        if lastFrame.isValid, time <= lastFrame { return }
        if video.isReadyForMoreMediaData, video.append(sample) {
            lastFrame = time
            let length = CMSampleBufferGetDuration(sample)
            videoEnd = time + (length.isValid && length > .zero ? length : CMTime(value: 1, timescale: 30))
            let seconds = (videoEnd - start).seconds
            lock.withLock { written = seconds }
        }
        if stopping, duration >= MediaLimits.videoCircleMinimumSeconds { finish() }
    }

    func add(sound sample: CMSampleBuffer) {
        guard !over, withSound else { return }
        guard let sound else {
            // The first sample tells the microphone's rate and channels; the file has not begun yet.
            guard start == nil, let format = CMSampleBufferGetFormatDescription(sample),
                  let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee, stream.mSampleRate > 0 else { return }
            let channels = max(1, min(2, Int(stream.mChannelsPerFrame)))
            let base: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: stream.mSampleRate, AVNumberOfChannelsKey: channels]
            // AAC carries about three bits a sample per channel at most: 64 kbit/s at 48 kHz, 24 at 8 kHz.
            let rate = min(64_000, Int(stream.mSampleRate) * 3) * channels
            let settings = [base.merging([AVEncoderBitRateKey: rate]) { $1 }, base].first { writer.canApply(outputSettings: $0, forMediaType: .audio) }
            guard let settings else { withSound = false; return }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) { writer.add(input); self.sound = input } else { withSound = false }
            return
        }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        guard let start, writer.status == .writing, time >= start, sound.isReadyForMoreMediaData else { return }
        if stopping, videoEnd.isValid, time >= videoEnd { return }
        sound.append(sample)
    }

    /// The recording is to end: at the next frame once it is long enough (`finishIfStopping` if frames stop coming).
    func stop() { stopping = true }

    /// Ends a stopped recording whose frames stopped coming.
    func finishIfStopping() { if stopping { finish() } }

    /// Drops the recording and its file.
    func cancel() {
        guard !over else { return }
        over = true
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: writer.outputURL)
    }

    private func finish() {
        guard !over else { return }
        over = true
        guard writer.status == .writing, videoEnd.isValid else { if writer.status == .writing { writer.cancelWriting() }; done(.failed); return }
        video.markAsFinished()
        sound?.markAsFinished()
        // The file ends with its last frame; sound recorded past it is cut.
        writer.endSession(atSourceTime: videoEnd)
        let seconds = duration
        writer.finishWriting { [writer, done] in done(writer.status == .completed ? .written(duration: seconds) : .failed) }
    }

    private func fail() {
        guard !over else { return }
        over = true
        if writer.status == .writing { writer.cancelWriting() }
        done(.failed)
    }
}
