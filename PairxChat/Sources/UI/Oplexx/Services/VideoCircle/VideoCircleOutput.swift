import AVFoundation
import CoreImage
import UIKit

/// Where the camera's frames become a round video message: the frames of the camera in use are made square
/// (`VideoCircleFrames`) and written with the microphone's sound (`VideoCircleWriter`).
///
/// A change of camera never breaks the recording or its sound:
/// - With both cameras live (`dual`), the two live pictures dissolve into each other over a quarter of a second.
/// - With one camera, its input is swapped in the running session (`VideoCircleCamera`): the frames taken before
///   the swap are told from the new ones by their time, the old camera's last picture is held while the new one
///   comes up and settles its exposure for a tenth of a second, then dissolves into it.
/// Times are the frames' own, so the dissolve is even whatever the frame rate.
///
/// Every frame and every sound sample comes on one queue, where the pictures and the file are made.
final class VideoCircleOutput: NSObject {
    private static let fadeSeconds = 0.25
    private static let settle = CMTime(value: 1, timescale: 10)

    let dual: Bool
    /// The camera's frames: the only camera's, or the back camera's when both are live.
    let video = AVCaptureVideoDataOutput()
    /// The front camera's frames when both are live.
    let frontVideo: AVCaptureVideoDataOutput?
    let audio = AVCaptureAudioDataOutput()
    /// False when there is no microphone to wait for (access refused, or the simulator's stand-in feed).
    var recordsAudio = true
    /// The file is complete or could not be made, with the cover the recording began with. Main queue.
    var onFinished: ((VideoCircleWriter.Outcome, UIImage?) -> Void)?

    private let queue = DispatchQueue(label: "VideoCircleOutput", qos: .userInteractive)
    private let frames: VideoCircleFrames
    private let lock = NSLock()
    private var current: VideoCircleWriter?
    private var cover: CGImage?

    // On the queue.
    private struct Change {
        let from: AVCaptureDevice.Position
        /// One camera: frames taken before this time are still the old camera's.
        let after: CMTime
        /// When the dissolve begins, from the new camera's first frame.
        var start: CMTime?
    }
    private var position: AVCaptureDevice.Position = .front
    private var change: Change?
    private var latest: [AVCaptureDevice.Position: CIImage] = [:]

    init(dual: Bool, context: CIContext) {
        self.dual = dual
        frames = VideoCircleFrames(context: context)
        frontVideo = dual ? AVCaptureVideoDataOutput() : nil
        super.init()
        for output in [video, frontVideo].compactMap({ $0 }) {
            // BGRA, as Core Image reads it; the orientation is turned in the picture, not on the connection.
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
        }
        audio.setSampleBufferDelegate(self, queue: queue)
    }

    // MARK: - Recording

    var isRecording: Bool { recording != nil }
    var recordingDuration: Double { recording?.duration ?? 0 }
    private var recording: VideoCircleWriter? { lock.withLock { current } }

    /// Begins a file at `file`; false when it cannot be made.
    func startRecording(file: URL) -> Bool {
        var made: VideoCircleWriter?
        made = VideoCircleWriter(file: file, withSound: recordsAudio) { [weak self] outcome in
            DispatchQueue.main.async {
                guard let self else { return }
                let (mine, cover) = self.lock.withLock { () -> (Bool, CGImage?) in
                    guard self.current === made else { return (false, nil) }
                    self.current = nil
                    return (true, self.cover)
                }
                // Cancelled while its file was being closed: told now, it would end the recording begun since.
                guard mine else { return }
                self.release()
                self.onFinished?(outcome, cover.map { UIImage(cgImage: $0) })
            }
        }
        guard let writer = made else { return false }
        queue.async { [weak self] in self?.change = nil; self?.latest = [:] }
        lock.withLock { current = writer; cover = nil }
        return true
    }

    /// Ends the file at the next frame; if the frames stopped coming, a moment later.
    func stopRecording() {
        queue.async { [weak self] in self?.recording?.stop() }
        queue.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.recording?.finishIfStopping() }
    }

    func cancelRecording(completion: @escaping () -> Void) {
        let writer = lock.withLock { () -> VideoCircleWriter? in let writer = current; current = nil; return writer }
        queue.async {
            writer?.cancel()
            DispatchQueue.main.async(execute: completion)
        }
        release()
    }

    /// The pictures kept for a dissolve hold the camera's buffers: they go with the recording.
    private func release() {
        queue.async { [weak self] in
            guard let self, self.recording == nil else { return }
            self.latest = [:]; self.change = nil
        }
    }

    /// The camera in use changed (`VideoCircleCamera` flipped it). One camera passes the time of the swap: frames
    /// taken before it are the old camera's.
    func cameraChanged(to position: AVCaptureDevice.Position, at time: CMTime = .zero) {
        queue.async { [weak self] in
            guard let self, self.position != position else { return }
            self.change = Change(from: self.position, after: time, start: nil)
            self.position = position
        }
    }

    // MARK: - Frames

    private func add(frame sample: CMSampleBuffer, camera given: AVCaptureDevice.Position, upright: Bool) {
        guard let writer = recording, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        var camera = given
        if !dual, let change, time < change.after { camera = change.from }
        let picture = frames.square(buffer, camera: camera, upright: upright)
        latest[camera] = picture
        // Only the camera in use is written; the other's picture waits for the dissolve.
        guard camera == position else { return }
        var shown = picture
        if var change, let old = latest[change.from] {
            if change.start == nil {
                change.start = dual ? time : time + Self.settle
                self.change = change
            }
            let progress = (time - (change.start ?? time)).seconds / Self.fadeSeconds
            if progress >= 1 {
                self.change = nil
            } else if progress <= 0 {
                shown = old
            } else {
                // Eased at both ends, so neither picture jumps.
                shown = frames.dissolve(from: old, to: picture, progress: progress * progress * (3 - 2 * progress))
            }
        } else {
            change = nil
        }
        guard let square = frames.sample(shown, timedAs: sample) else { return }
        writer.add(video: square)
        if lock.withLock({ cover == nil }), let image = frames.image(shown) { lock.withLock { cover = image } }
    }
}

extension VideoCircleOutput: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard CMSampleBufferDataIsReady(sample) else { return }
        if output === audio { recording?.add(sound: sample); return }
        add(frame: sample, camera: dual ? (output === frontVideo ? .front : .back) : position, upright: false)
    }
}

#if targetEnvironment(simulator)
extension VideoCircleOutput {
    /// Pairx: the simulator has no camera. Its stand-in frames are upright already and go through the same square and file.
    func ingestSimulated(_ sample: CMSampleBuffer) {
        queue.async { [weak self] in
            guard let self else { return }
            self.add(frame: sample, camera: self.position, upright: true)
        }
    }
}
#endif
