// Adapted from Oplexx Services/VideoCircleRecorderService.swift; upstream provenance: native/PairxChat/Upstream/manifest.json
import AVFoundation
import UIKit

/// Facade over the VideoCircle stack (`VideoCircleCamera` + `VideoCircleOutput`
/// + `VideoCircleFrames` + `VideoCircleWriter`).
///
/// Produces a 400×400 square H.264 MP4 that the apps draw as a circle.
/// Supports seamless camera flip during recording via
/// `AVCaptureMultiCamSession` on supported devices.
///
/// Public API mirrors the previous `AVCaptureMovieFileOutput`-based version
/// so callers (`ChatViewController`, `VideoMessageRecordingView`) don't need
/// to change.
@MainActor final class VideoCircleRecorderService {
    static let shared = VideoCircleRecorderService()

    // MARK: - Observable state

    private(set) var isRecording = false
    private(set) var recordingDuration: TimeInterval = 0

    // MARK: - Exposed for preview layers

    let camera = VideoCircleCamera()
    /// For legacy callers that still reference `captureSession` directly.
    var captureSession: AVCaptureSession { camera.session }

    var currentPosition: AVCaptureDevice.Position { camera.currentPosition }

    // MARK: - Private

    /// Pairx: the minute is over; the screen leaves hands-free mode as if send was pressed.
    var onLimitReached: (() -> Void)?
    private var durationTimer: Timer?
    private var pendingCompletion: ((data: Data, thumbnail: UIImage, duration: Float)?) -> Void = { _ in }
    private var outputURL: URL?

    private init() {
        // `VideoCircleCamera.postPositionNotification` already fires the
        // `videoCircleCameraDidChange` notification itself, so don't duplicate
        // it here. Leave `onPositionChange` unset unless a local observer
        // genuinely needs it.
        camera.output.onFinished = { [weak self] outcome, cover in
            self?.handleRecordingDidFinish(outcome, cover: cover)
        }
    }

    // MARK: - Session

    /// Kept for API compatibility — session is configured in init now, so this
    /// is a no-op.
    func configureSession() { /* configured in init() */ }

    func startSession(completion: (() -> Void)? = nil) {
        // Ensure every new recording starts with front camera.
        camera.resetToFront()
        #if targetEnvironment(simulator)
        // No capture session there: it would hold nothing but the Mac's microphone.
        simulatorFeed.start(output: camera.output)
        completion?()
        #else
        camera.startRunning(completion: completion)
        #endif
    }

    func stopSession() {
        #if targetEnvironment(simulator)
        simulatorFeed.stop()
        #else
        camera.stopRunning()
        #endif
    }

    #if targetEnvironment(simulator)
    /// Pairx: the simulator has no camera; a moving test picture stands in for it.
    lazy var simulatorFeed: VideoCircleSimulatorFeed = {
        let feed = VideoCircleSimulatorFeed()
        feed.position = { [weak camera] in camera?.currentPosition ?? .front }
        return feed
    }()
    #endif

    // MARK: - Flip

    func flipCamera() {
        camera.togglePosition()
    }

    func resetToFrontCamera() {
        guard !isRecording else { return }
        camera.resetToFront()
    }

    // MARK: - Permissions

    func requestCameraPermission() async -> Bool {
        await camera.requestCameraPermission()
    }

    func requestMicrophonePermission() async -> Bool {
        await camera.requestMicrophonePermission()
    }

    // MARK: - Recording

    func startRecording(completion: @escaping ((data: Data, thumbnail: UIImage, duration: Float)?) -> Void) {
        guard !isRecording, !camera.output.isRecording else {
            completion(nil)
            return
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mp4")

        outputURL = url
        pendingCompletion = completion
        isRecording = true
        recordingDuration = 0
        #if targetEnvironment(simulator)
        camera.output.recordsAudio = false
        #else
        camera.output.recordsAudio = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized && AVCaptureDevice.default(for: .audio) != nil
        #endif

        if !camera.output.startRecording(file: url) {
            isRecording = false
            pendingCompletion = { _ in }
            outputURL = nil
            completion(nil)
            return
        }

        startDurationTimer()
    }

    func stopRecording() {
        guard isRecording else { return }
        // We keep isRecording=true until the writer finishes (so the final
        // frames from the camera are still accepted); but stop the timer.
        stopDurationTimer()
        camera.output.stopRecording()
    }

    func cancelRecording() {
        guard isRecording || camera.output.isRecording else { return }
        isRecording = false
        stopDurationTimer()
        recordingDuration = 0
        let url = outputURL
        outputURL = nil
        pendingCompletion = { _ in }
        camera.output.cancelRecording { [url] in
            if let url { try? FileManager.default.removeItem(at: url) }
        }
    }

    // MARK: - Duration timer

    private func startDurationTimer() {
        durationTimer?.invalidate()
        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, self.isRecording else { return }
            // Pull actual written duration from the recorder — it's always
            // accurate (wall-clock based) even during crossfades.
            let d = self.camera.output.recordingDuration
            self.recordingDuration = d
            if d >= MediaLimits.videoCircleSeconds {
                self.onLimitReached?()
                self.stopRecording()
            }
        }
    }

    private func stopDurationTimer() {
        durationTimer?.invalidate()
        durationTimer = nil
    }

    // MARK: - Finalisation

    private func handleRecordingDidFinish(_ outcome: VideoCircleWriter.Outcome, cover: UIImage?) {
        stopDurationTimer()
        let completion = pendingCompletion
        let url = outputURL
        let finalDuration = Float(recordingDuration)
        pendingCompletion = { _ in }
        outputURL = nil
        isRecording = false
        recordingDuration = 0

        switch outcome {
        case .written(let duration):
            guard let url,
                  let data = try? Data(contentsOf: url) else {
                if let url { try? FileManager.default.removeItem(at: url) }
                completion(nil)
                return
            }
            // The recording's first picture; the file's own frame only if there was none.
            let thumbImage = cover ?? generateThumbnail(from: url) ?? UIImage()
            try? FileManager.default.removeItem(at: url)
            let realDuration = Float(duration > 0 ? duration : Double(finalDuration))
            completion((data: data, thumbnail: thumbImage, duration: realDuration))

        case .failed:
            if let url { try? FileManager.default.removeItem(at: url) }
            completion(nil)
        }
    }

    private func generateThumbnail(from url: URL) -> UIImage? {
        let asset = AVAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let time = CMTime(seconds: 0.1, preferredTimescale: 600)
        guard let cg = try? generator.copyCGImage(at: time, actualTime: nil) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - Notifications

extension Notification.Name {
    /// Posted when the capture session swaps between front and back cameras.
    /// `userInfo["position"]` carries the new `AVCaptureDevice.Position.rawValue`.
    static let videoCircleCameraDidChange = Notification.Name("videoCircleCameraDidChange")
}
