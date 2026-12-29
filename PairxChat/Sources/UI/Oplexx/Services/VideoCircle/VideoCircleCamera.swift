// Adapted from Oplexx Services/VideoCircle/VideoCircleCamera.swift; upstream provenance: native/PairxChat/Upstream/manifest.json
import Foundation
import AVFoundation
import UIKit

/// High-level camera session for the round-video recorder.
///
/// - On iPhone XS+ (A12 and newer, non-iPad) uses `AVCaptureMultiCamSession`
///   so the front and back cameras are BOTH live simultaneously. A camera
///   flip is then just a flag change + UI cross-fade, and the recorder keeps
///   writing without any AV file break.
/// - On older devices and iPad, falls back to a plain `AVCaptureSession`
///   whose camera input is swapped on flip while it keeps running: the sound
///   goes on without a break, and the video holds its last picture for the
///   ~100–300 ms the other camera takes to start (`VideoCircleOutput`).
///
/// Every start, stop and swap runs on one serial queue, so they never overlap.
final class VideoCircleCamera {

    // MARK: - Capabilities

    static var isMultiCamSupported: Bool {
        if UIDevice.current.userInterfaceIdiom == .pad { return false }
        return AVCaptureMultiCamSession.isMultiCamSupported
    }

    // MARK: - Public

    let session: AVCaptureSession
    let hasMultiCam: Bool
    let output: VideoCircleOutput

    /// Always present. Wired to the currently-active camera in single-cam mode,
    /// or to the back camera in dual-cam mode.
    let mainPreviewLayer: AVCaptureVideoPreviewLayer
    /// Only present in dual-cam mode — wired to the front camera.
    let additionalPreviewLayer: AVCaptureVideoPreviewLayer?

    private(set) var currentPosition: AVCaptureDevice.Position = .front

    /// Called on main thread whenever `currentPosition` changes.
    var onPositionChange: ((AVCaptureDevice.Position) -> Void)?

    private let sessionQueue = DispatchQueue(label: "VideoCircleCamera.session", qos: .userInitiated)

    /// Per preview layer, what keeps its picture upright for the camera feeding it (`orientPreview`).
    private var previewRotations: [ObjectIdentifier: Any] = [:]

    // MARK: - Init

    init() {
        let ctx = CIContext(options: [.workingColorSpace: CGColorSpaceCreateDeviceRGB()])
        if Self.isMultiCamSupported {
            self.hasMultiCam = true
            let s = AVCaptureMultiCamSession()
            s.sessionPreset = .inputPriority
            self.session = s
            self.output = VideoCircleOutput(dual: true, context: ctx)
        } else {
            self.hasMultiCam = false
            let s = AVCaptureSession()
            s.sessionPreset = .medium
            self.session = s
            self.output = VideoCircleOutput(dual: false, context: ctx)
        }

        // For MultiCam, preview layers MUST be constructed with
        // `sessionWithNoConnection:` so that the manual `AVCaptureConnection`
        // we create later actually feeds frames to them. A plain
        // `AVCaptureVideoPreviewLayer()` without a session stays black.
        // For single-cam we'll assign `.session` later so a plain init works.
        if hasMultiCam {
            self.mainPreviewLayer = AVCaptureVideoPreviewLayer(sessionWithNoConnection: self.session)
        } else {
            self.mainPreviewLayer = AVCaptureVideoPreviewLayer()
        }
        self.mainPreviewLayer.videoGravity = .resizeAspectFill
        self.mainPreviewLayer.masksToBounds = true

        if hasMultiCam {
            let add = AVCaptureVideoPreviewLayer(sessionWithNoConnection: self.session)
            add.videoGravity = .resizeAspectFill
            add.masksToBounds = true
            self.additionalPreviewLayer = add
        } else {
            self.additionalPreviewLayer = nil
        }

        // Pairx: the simulator has no camera, and opening its only device, the Mac's microphone, would ask for access.
        #if !targetEnvironment(simulator)
        configure()
        #endif
    }

    // MARK: - Session lifecycle

    func startRunning(completion: (() -> Void)? = nil) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            DispatchQueue.main.async { completion?() }
        }
    }

    func stopRunning() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning { self.session.stopRunning() }
        }
    }

    // MARK: - Flip

    /// Toggle between front and back camera. In dual-cam mode this is a cheap
    /// flag change; in single-cam mode the session is reconfigured, which
    /// blocks the thread briefly.
    func togglePosition() {
        let newPosition: AVCaptureDevice.Position = currentPosition == .back ? .front : .back
        if hasMultiCam {
            currentPosition = newPosition
            output.cameraChanged(to: newPosition)
            DispatchQueue.main.async { [weak self] in self?.onPositionChange?(newPosition) }
            postPositionNotification(newPosition)
        } else {
            reconfigureSingleCam(to: newPosition)
        }
    }

    /// Reset to front camera — called before each new recording so the
    /// previous flip doesn't leak across sessions.
    func resetToFront() {
        guard currentPosition != .front else {
            DispatchQueue.main.async { [weak self] in self?.onPositionChange?(.front) }
            postPositionNotification(.front)
            return
        }
        if hasMultiCam {
            currentPosition = .front
            output.cameraChanged(to: .front)
            DispatchQueue.main.async { [weak self] in self?.onPositionChange?(.front) }
            postPositionNotification(.front)
        } else {
            reconfigureSingleCam(to: .front)
        }
    }

    // MARK: - Permissions

    func requestCameraPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    // MARK: - Private configuration

    private func configure() {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if hasMultiCam {
            configureMultiCam()
        } else {
            configureSingleCam(position: .front)
        }
    }

    private func configureMultiCam() {
        guard let multiSession = session as? AVCaptureMultiCamSession else { return }

        // --- Back camera input (main) ---
        if let backCamera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
           let backInput = try? AVCaptureDeviceInput(device: backCamera),
           multiSession.canAddInput(backInput) {
            multiSession.addInputWithNoConnections(backInput)
            addMultiCamOutputs(forInput: backInput, device: backCamera, dataOutput: output.video, previewLayer: mainPreviewLayer)
        }

        // --- Front camera input (additional) ---
        if let frontCamera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
           let frontInput = try? AVCaptureDeviceInput(device: frontCamera),
           multiSession.canAddInput(frontInput),
           let addOutput = output.frontVideo,
           let addPreview = additionalPreviewLayer {
            multiSession.addInputWithNoConnections(frontInput)
            addMultiCamOutputs(forInput: frontInput, device: frontCamera, dataOutput: addOutput, previewLayer: addPreview)
        }

        // --- Audio ---
        if let mic = AVCaptureDevice.default(for: .audio),
           let audioInput = try? AVCaptureDeviceInput(device: mic),
           multiSession.canAddInput(audioInput) {
            multiSession.addInput(audioInput)
            if multiSession.canAddOutput(output.audio) {
                multiSession.addOutput(output.audio)
            }
        }
    }

    private func addMultiCamOutputs(
        forInput input: AVCaptureDeviceInput,
        device: AVCaptureDevice,
        dataOutput: AVCaptureVideoDataOutput,
        previewLayer: AVCaptureVideoPreviewLayer
    ) {
        guard let multiSession = session as? AVCaptureMultiCamSession else { return }
        guard multiSession.canAddOutput(dataOutput) else { return }
        multiSession.addOutputWithNoConnections(dataOutput)
        // The format first: the stabilization modes on offer depend on it.
        Self.useRoundVideoFormat(device: device, dual: true)

        let ports = input.ports(for: .video, sourceDeviceType: device.deviceType, sourceDevicePosition: device.position)
        guard !ports.isEmpty else { return }

        // IMPORTANT: do NOT set orientation/mirror on the *video data output*
        // connection. The round video's picture (`VideoCircleFrames.square`)
        // turns and mirrors the raw frames itself; touching the connection here
        // would turn or mirror them twice.
        let videoConnection = AVCaptureConnection(inputPorts: ports, output: dataOutput)
        if multiSession.canAddConnection(videoConnection) {
            multiSession.addConnection(videoConnection)
            Self.stabilize(videoConnection)
        }

        // Preview connection IS where we apply orientation + mirror, so the
        // user sees the feed correctly regardless of what we do under the
        // hood for encoding.
        let previewConnection = AVCaptureConnection(inputPort: ports[0], videoPreviewLayer: previewLayer)
        if multiSession.canAddConnection(previewConnection) {
            multiSession.addConnection(previewConnection)
            orientPreview(previewConnection, of: previewLayer, device: device)
            Self.stabilize(previewConnection)
            if previewConnection.isVideoMirroringSupported {
                previewConnection.automaticallyAdjustsVideoMirroring = false
                previewConnection.isVideoMirrored = (device.position == .front)
            }
        }
    }

    private func configureSingleCam(position: AVCaptureDevice.Position) {
        currentPosition = position

        // Clean existing inputs/outputs.
        for input in session.inputs { session.removeInput(input) }
        for out in session.outputs { session.removeOutput(out) }

        if let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position),
           let input = try? AVCaptureDeviceInput(device: camera),
           session.canAddInput(input) {
            session.addInput(input)
            // The format first: the stabilization modes on offer depend on it.
            Self.useRoundVideoFormat(device: camera, dual: false)
        }

        if let mic = AVCaptureDevice.default(for: .audio),
           let audioInput = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(audioInput) {
            session.addInput(audioInput)
        }

        // Add the video data output WITHOUT touching its connection's
        // orientation/mirror — the round video's picture turns the raw frames itself.
        if session.canAddOutput(output.video) {
            session.addOutput(output.video)
        }
        if let connection = output.video.connection(with: .video) { Self.stabilize(connection) }

        if session.canAddOutput(output.audio) {
            session.addOutput(output.audio)
        }

        // Preview layer uses the session directly.
        if mainPreviewLayer.session !== session {
            mainPreviewLayer.session = session
        }
        if let conn = mainPreviewLayer.connection {
            if let device = videoInput?.device { orientPreview(conn, of: mainPreviewLayer, device: device) } else { Self.applyPortraitOrientation(connection: conn) }
            Self.stabilize(conn)
            if conn.isVideoMirroringSupported {
                conn.automaticallyAdjustsVideoMirroring = false
                conn.isVideoMirrored = (position == .front)
            }
        }
    }

    private var videoInput: AVCaptureDeviceInput? {
        session.inputs.compactMap { $0 as? AVCaptureDeviceInput }.first { $0.device.hasMediaType(.video) }
    }

    private func reconfigureSingleCam(to newPosition: AVCaptureDevice.Position) {
        // The session keeps running and only the camera's input changes: the
        // sound goes on without a break, and the recording holds its last
        // picture until the other camera's first frames (`VideoCircleOutput`).
        currentPosition = newPosition
        #if targetEnvironment(simulator)
        // Pairx: no cameras to swap; the stand-in feed draws the other one (`VideoCircleSimulatorFeed`).
        output.cameraChanged(to: newPosition, at: CMClockGetTime(CMClockGetHostTimeClock()))
        DispatchQueue.main.async { [weak self] in
            self?.onPositionChange?(newPosition)
            self?.postPositionNotification(newPosition)
        }
        #else
        sessionQueue.async { [weak self] in
            guard let self else { return }
            let old = self.videoInput
            guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: newPosition),
                  let input = try? AVCaptureDeviceInput(device: camera) else { return }
            self.session.beginConfiguration()
            if let old { self.session.removeInput(old) }
            if self.session.canAddInput(input) {
                self.session.addInput(input)
                Self.useRoundVideoFormat(device: camera, dual: false)
            } else if let old, self.session.canAddInput(old) {
                self.session.addInput(old)
            }
            if let connection = self.output.video.connection(with: .video) { Self.stabilize(connection) }
            if let preview = self.mainPreviewLayer.connection {
                self.orientPreview(preview, of: self.mainPreviewLayer, device: self.videoInput?.device ?? camera)
                Self.stabilize(preview)
                if preview.isVideoMirroringSupported {
                    preview.automaticallyAdjustsVideoMirroring = false
                    preview.isVideoMirrored = newPosition == .front
                }
            }
            self.session.commitConfiguration()
            // Frames taken from now on are the new camera's.
            self.output.cameraChanged(to: newPosition, at: CMClockGetTime(self.session.synchronizationClock ?? CMClockGetHostTimeClock()))

            DispatchQueue.main.async { [weak self] in
                self?.onPositionChange?(newPosition)
                self?.postPositionNotification(newPosition)
            }
        }
        #endif
    }

    // MARK: - Helpers

    /// The camera's format for a 400×400 square. The square is cut from the frame's shorter side, so:
    /// - the frame's shorter side is at least 600 px, a margin that keeps the square sharp after scaling, and no
    ///   larger than needed, which saves power and heat;
    /// - 4:3 formats come first: they use the sensor's full height, so the square sees more;
    /// - 8-bit 4:2:0 at 30 fps, full range first; with both cameras live, only formats that may run together.
    /// Without a format that large, the largest there is. Dim light lifts the exposure where the camera can.
    private static func useRoundVideoFormat(device: AVCaptureDevice, dual: Bool) {
        let fps: Double = 30
        let usable = device.formats.filter { format in
            let subtype = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            return format.mediaType == .video
                && (subtype == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || subtype == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
                && format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= fps && $0.maxFrameRate >= fps }
                && (!dual || format.isMultiCamSupported)
        }
        func size(_ format: AVCaptureDevice.Format) -> (short: Int32, long: Int32) {
            let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return (min(dimensions.width, dimensions.height), max(dimensions.width, dimensions.height))
        }
        func fourByThree(_ format: AVCaptureDevice.Format) -> Bool { let s = size(format); return s.long * 3 == s.short * 4 }
        func fullRange(_ format: AVCaptureDevice.Format) -> Bool {
            CMFormatDescriptionGetMediaSubType(format.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
        let roomy = usable.filter { size($0).short >= 600 }
        let chosen = roomy.min { a, b in
            if fourByThree(a) != fourByThree(b) { return fourByThree(a) }
            if size(a).short != size(b).short { return size(a).short < size(b).short }
            if size(a).long != size(b).long { return size(a).long < size(b).long }
            return fullRange(a) && !fullRange(b)
        } ?? usable.max { size($0).short < size($1).short }
        guard let chosen, (try? device.lockForConfiguration()) != nil else { return }
        defer { device.unlockForConfiguration() }
        device.activeFormat = chosen
        let frame = CMTime(value: 1, timescale: CMTimeScale(fps))
        device.activeVideoMinFrameDuration = frame
        device.activeVideoMaxFrameDuration = frame
        if device.isLowLightBoostSupported { device.automaticallyEnablesLowLightBoostWhenAvailable = true }
    }

    /// Steadies the picture of a hand-held camera where the connection allows it. The preview is steadied too, so
    /// the circle on screen frames what the file gets; from iOS 17 with the mode made for previews where the camera
    /// has it, which keeps the picture's delay low.
    private static func stabilize(_ connection: AVCaptureConnection) {
        guard connection.isVideoStabilizationSupported else { return }
        if #available(iOS 17.0, *), connection.videoPreviewLayer != nil,
           let format = connection.inputPorts.compactMap({ ($0.input as? AVCaptureDeviceInput)?.device.activeFormat }).first,
           format.isVideoStabilizationModeSupported(.previewOptimized) {
            connection.preferredVideoStabilizationMode = .previewOptimized
        } else {
            connection.preferredVideoStabilizationMode = .standard
        }
    }

    /// Turns a preview upright for `device`. Front cameras are not all mounted alike: the Center Stage one of the
    /// iPhone 17 family sits turned against earlier iPhones, and a fixed 90° showed its preview upside down while
    /// the file, cut from the data output's frames (`VideoCircleFrames`), came out right. From iOS 17 the system's
    /// rotation coordinator gives the angle for this camera and this layer's screen and keeps it current; the
    /// iPhones that stop at iOS 16 have the earlier mounting and take portrait.
    private func orientPreview(_ connection: AVCaptureConnection, of layer: AVCaptureVideoPreviewLayer, device: AVCaptureDevice) {
        if #available(iOS 17.0, *) {
            let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: layer)
            let observation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak connection] coordinator, _ in
                let angle = coordinator.videoRotationAngleForHorizonLevelPreview
                guard let connection, connection.isVideoRotationAngleSupported(angle) else { return }
                connection.videoRotationAngle = angle
            }
            previewRotations[ObjectIdentifier(layer)] = (coordinator, observation)
        } else {
            Self.applyPortraitOrientation(connection: connection)
        }
    }

    private static func applyPortraitOrientation(connection: AVCaptureConnection) {
        if #available(iOS 17.0, *) {
            if connection.isVideoRotationAngleSupported(90) {
                connection.videoRotationAngle = 90
            }
        } else if connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
    }

    private func postPositionNotification(_ position: AVCaptureDevice.Position) {
        NotificationCenter.default.post(
            name: .videoCircleCameraDidChange,
            object: nil,
            userInfo: ["position": position.rawValue]
        )
    }
}
