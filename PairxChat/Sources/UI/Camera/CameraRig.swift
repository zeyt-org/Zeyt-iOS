import AVFoundation
import UIKit

/// The app's own camera for its photos and videos — the story camera, the chat's camera and the live tile of the
/// attachment panel — without any screen of its own: the session, its outputs, the camera in use, which way a shot
/// stands and its mirroring. Screens put their controls over `preview`. The attendance scanner has a camera of its own
/// and does not use this one.
@MainActor final class CameraRig: NSObject, AVCapturePhotoCaptureDelegate, AVCaptureFileOutputRecordingDelegate {
    let preview: AVCaptureVideoPreviewLayer
    private let capture = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let queue = DispatchQueue(label: "pairx.camera")
    private(set) var input: AVCaptureDeviceInput?
    private(set) var position: AVCaptureDevice.Position = .back
    /// Shots are taken (not only the panel's live tile): the back camera is then the whole set of lenses the phone has.
    private var shots = true
    /// The system's rotation coordinator for the camera in use (iOS 17+), kept as `AnyObject` for iOS 16.
    private var rotation: AnyObject?
    private var photoTaken: ((UIImage?) -> Void)?
    /// The shot `photoTaken` waits for.
    private var photoID: Int64 = 0
    private var recorded: ((URL, Bool) -> Void)?
    /// Stopped before the recording had really begun: it stops as soon as it does.
    private var stopWanted = false

    var device: AVCaptureDevice? { input?.device }
    /// From the start asked for to the file: the output itself says so a moment later, and a quick second tap fell between.
    var isRecording: Bool { recorded != nil }
    var isConfigured: Bool { input != nil }

    /// A device with a camera at all: the simulator has none.
    static var available: Bool { AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil }

    init(preview: AVCaptureVideoPreviewLayer) {
        self.preview = preview
        super.init()
        preview.videoGravity = .resizeAspectFill
    }

    /// Adds the camera (`position`), the microphone when given, and the outputs: a live picture only (`shots` false,
    /// as the panel's tile) or photos and videos too, videos up to `maxDuration` seconds when given.
    func configure(position: AVCaptureDevice.Position = .back, microphone: Bool, shots: Bool = true, maxDuration: Double? = nil) {
        self.position = position
        self.shots = shots
        capture.beginConfiguration()
        capture.sessionPreset = shots ? .high : .medium
        if let device = camera(at: position), let input = try? AVCaptureDeviceInput(device: device), capture.canAddInput(input) {
            capture.addInput(input); self.input = input
        }
        if microphone, let mic = AVCaptureDevice.default(for: .audio), let input = try? AVCaptureDeviceInput(device: mic), capture.canAddInput(input) { capture.addInput(input) }
        if shots {
            if capture.canAddOutput(photoOutput) { capture.addOutput(photoOutput) }
            if capture.canAddOutput(movieOutput) {
                capture.addOutput(movieOutput)
                if let maxDuration { movieOutput.maxRecordedDuration = CMTime(seconds: maxDuration, preferredTimescale: 600) }
            }
        }
        capture.commitConfiguration()
        preview.session = capture
        // The coordinator reads the preview layer's connection: made once the layer has the session.
        if let device = input?.device { followRotation(of: device); standAtOne(device) }
        start()
    }

    /// The camera at `position`: at the back, for shots, the phone's lenses as one (ultra wide, wide, telephoto — the
    /// system switches between them as the zoom changes, as the Camera app does); otherwise the wide one.
    private func camera(at position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        if position == .back, shots {
            for type in [AVCaptureDevice.DeviceType.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera] {
                if let device = AVCaptureDevice.default(type, for: .video, position: .back) { return device }
            }
        }
        return AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
    }

    /// The zoom factor of «1×», the wide lens: past the ultra wide's range on a camera that has one.
    private var base: CGFloat {
        guard let device = input?.device, device.constituentDevices.contains(where: { $0.deviceType == .builtInUltraWideCamera }) else { return 1 }
        return CGFloat(device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 1)
    }

    /// The zoom as the Camera app counts it: 1 is the wide lens, 0.5 the ultra wide.
    var zoom: CGFloat { (input?.device.videoZoomFactor ?? 1) / base }

    /// The zooms worth a button, as the Camera app shows them: 0.5 with an ultra wide, 1, and the telephoto's (or 2,
    /// the wide lens cropped, without one). Only 1 at the front.
    var zoomStops: [CGFloat] {
        guard let device = input?.device, position == .back else { return [1] }
        let lenses = device.constituentDevices.map(\.deviceType)
        var stops: [CGFloat] = lenses.contains(.builtInUltraWideCamera) ? [0.5, 1] : [1]
        if lenses.contains(.builtInTelephotoCamera), let last = device.virtualDeviceSwitchOverVideoZoomFactors.last?.doubleValue {
            stops.append((CGFloat(last) / base).rounded())
        } else if device.activeFormat.videoMaxZoomFactor >= 2 * base {
            stops.append(2)
        }
        return stops
    }

    private func standAtOne(_ device: AVCaptureDevice) {
        let one = base
        guard device.videoZoomFactor != one, (try? device.lockForConfiguration()) != nil else { return }
        device.videoZoomFactor = max(device.minAvailableVideoZoomFactor, min(device.activeFormat.videoMaxZoomFactor, one))
        device.unlockForConfiguration()
    }

    func start() {
        let capture = self.capture
        queue.async { if !capture.inputs.isEmpty && !capture.isRunning { capture.startRunning() } }
    }

    func stop() {
        let capture = self.capture
        queue.async { if capture.isRunning { capture.stopRunning() } }
    }

    /// The other camera; false when it cannot be had and the current one stays.
    @discardableResult func flip() -> Bool {
        guard let current = input else { return false }
        let wanted: AVCaptureDevice.Position = position == .back ? .front : .back
        guard let device = camera(at: wanted), let next = try? AVCaptureDeviceInput(device: device) else { return false }
        capture.beginConfiguration()
        capture.removeInput(current)
        let switched = capture.canAddInput(next)
        if switched { capture.addInput(next); input = next; position = wanted } else { capture.addInput(current) }
        capture.commitConfiguration()
        followRotation(of: input?.device ?? device)
        if let current = input?.device { standAtOne(current) }
        return switched
    }

    /// A photo, upright and as the world is, as the system Camera saves selfies: the front camera's shot is not
    /// mirrored at all (the preview is), so nothing is turned back afterwards. `flash` lights the back camera's flash; the front one has none (screens light the face themselves).
    func capturePhoto(flash: Bool, completion: @escaping (UIImage?) -> Void) {
        // Without a live connection (the camera taken by something else) the output throws an exception.
        guard input != nil, photoTaken == nil, let connection = photoOutput.connection(with: .video), connection.isActive, connection.isEnabled else { return }
        stand(connection, mirrored: false)
        let settings = AVCapturePhotoSettings()
        if photoOutput.supportedFlashModes.contains(.on) { settings.flashMode = flash ? .on : .off }
        photoTaken = completion
        photoID = settings.uniqueID
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let image = photo.fileDataRepresentation().flatMap { UIImage(data: $0) }
        Task { @MainActor in
            let done = self.photoTaken
            self.photoTaken = nil
            guard let image else { done?(nil); return }
            done?(image.normalized())
        }
    }

    /// A shot that failed before there was a photo ends only here: without this the shutter stayed dead.
    nonisolated func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        guard error != nil else { return }
        let id = resolvedSettings.uniqueID
        Task { @MainActor in
            guard self.photoID == id, let done = self.photoTaken else { return }
            self.photoTaken = nil
            done(nil)
        }
    }

    /// Records to `url` until `stopRecording` (or the longest allowed); `finished` gets the file and whether it is usable.
    /// False when it cannot start: one is running, a photo is being taken, or the camera gives no picture.
    func startRecording(to url: URL, torch: Bool, finished: @escaping (URL, Bool) -> Void) -> Bool {
        guard input != nil, !isRecording, !movieOutput.isRecording, photoTaken == nil,
              let connection = movieOutput.connection(with: .video), connection.isActive, connection.isEnabled else { return false }
        if torch, let device = input?.device, device.hasTorch { try? device.lockForConfiguration(); device.torchMode = .on; device.unlockForConfiguration() }
        stand(connection, mirrored: position == .front)
        recorded = finished
        stopWanted = false
        movieOutput.startRecording(to: url, recordingDelegate: self)
        return true
    }

    func stopRecording() {
        guard isRecording else { return }
        if movieOutput.isRecording { movieOutput.stopRecording() } else { stopWanted = true }
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
        Task { @MainActor in
            guard self.stopWanted else { return }
            self.stopWanted = false
            self.movieOutput.stopRecording()
        }
    }

    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection], error: Error?) {
        let reachedLimit = (error as NSError?)?.code == AVError.maximumDurationReached.rawValue
        let usable = error == nil || reachedLimit
        Task { @MainActor in
            if let device = self.input?.device, device.hasTorch, device.torchMode == .on { try? device.lockForConfiguration(); device.torchMode = .off; device.unlockForConfiguration() }
            let done = self.recorded
            self.recorded = nil
            self.stopWanted = false
            done?(outputFileURL, usable)
        }
    }

    /// Sets the zoom (as `zoom` counts it) within what the camera takes, at most 10×, at once or `smoothly` as a lens
    /// button does; the zoom set, nil without a camera.
    @discardableResult func setZoom(_ wanted: CGFloat, smoothly: Bool = false) -> CGFloat? {
        guard let device = input?.device else { return nil }
        let one = base
        let factor = max(device.minAvailableVideoZoomFactor, min(device.activeFormat.videoMaxZoomFactor, min(10, wanted) * one))
        guard (try? device.lockForConfiguration()) != nil else { return nil }
        if smoothly { device.ramp(toVideoZoomFactor: factor, withRate: 8) } else { device.videoZoomFactor = factor }
        device.unlockForConfiguration()
        return factor / one
    }

    /// Focus and exposure at a point of the preview layer.
    func focus(atLayerPoint point: CGPoint) {
        guard let device = input?.device else { return }
        let target = preview.captureDevicePointConverted(fromLayerPoint: point)
        guard (try? device.lockForConfiguration()) != nil else { return }
        if device.isFocusPointOfInterestSupported, device.isFocusModeSupported(.autoFocus) { device.focusPointOfInterest = target; device.focusMode = .autoFocus }
        if device.isExposurePointOfInterestSupported, device.isExposureModeSupported(.autoExpose) { device.exposurePointOfInterest = target; device.exposureMode = .autoExpose }
        device.unlockForConfiguration()
    }

    /// The shot stands upright (the app is portrait only): left to its default, a connection may hand the picture over
    /// lying on its side, and a flip of the camera makes new connections, so this is set before every shot.
    /// Front cameras are not all mounted alike (the Center Stage one of the iPhone 17 family sits turned against
    /// earlier iPhones), so from iOS 17 the angle comes from the system's rotation coordinator; the iPhones that stop
    /// at iOS 16 have the earlier mounting and take portrait.
    /// Which of its angles depends on the mirroring. A mirrored front shot (the video, as the person saw themselves)
    /// takes the preview's angle, worked out for the preview's mirrored picture. An unmirrored one (the photo) takes
    /// the capture angle, as Apple's AVCam does: the preview's angle on an unmirrored connection, or a mirrored photo
    /// turned back afterwards through its EXIF orientation, gave front photos upside down on the iPhone 17.
    /// The back camera is never mirrored, and both angles agree there while the phone is held upright.
    private func stand(_ connection: AVCaptureConnection, mirrored: Bool) {
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
        if #available(iOS 17.0, *) {
            let coordinator = rotation as? AVCaptureDevice.RotationCoordinator
            let fromPreview = mirrored || position == .back
            let angle = (fromPreview ? coordinator?.videoRotationAngleForHorizonLevelPreview : coordinator?.videoRotationAngleForHorizonLevelCapture) ?? 90
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
        } else if connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
    }

    private func followRotation(of device: AVCaptureDevice) {
        if #available(iOS 17.0, *) { rotation = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: preview) }
    }
}

/// A view whose layer is the camera's live picture.
final class CameraPreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var layerPreview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}
