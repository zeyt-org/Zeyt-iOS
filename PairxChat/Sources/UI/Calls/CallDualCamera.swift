#if canImport(LiveKit)
import AVFoundation
import LiveKit
import os
import UIKit

/// «Две камеры»: the front and the rear camera in one picture. The call's own camera and its track stay as they are,
/// published and running; the second camera is a capturer nobody publishes, and each frame of the first goes out with the second's
/// latest drawn into it (`CallDualMixer`). So the other side never loses the picture, one encoder works, and every app shows it.
///
/// On a phone that runs several cameras at once the SDK keeps all of its capturers in one shared `AVCaptureMultiCamSession`
/// (LiveKit's WebRTC, `RTCCameraVideoCapturer.createCaptureSession`), the call's camera from its start: the second one joins the
/// running session and leaves it, and the first goes on meanwhile.
@MainActor final class CallDualCamera: ObservableObject {
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Zeyt", category: "CallVideo")

    /// This device runs a front and a rear camera together.
    static let supported: Bool = {
        guard AVCaptureMultiCamSession.isMultiCamSupported else { return false }
        return discovery().supportedMultiCamDeviceSets.contains { set in set.contains { $0.position == .front } && set.contains { $0.position == .back } }
    }()

    /// Two cameras became one without being asked.
    var onEnded: ((CallDualProblem) -> Void)?
    /// My own picture comes from the mixer now (`CallDualSelf`), from before the second camera is seen until after it is gone.
    @Published private(set) var showing = false
    /// The camera wanted large; nil: one camera.
    private(set) var large: CallCameraSide?
    let mixer = CallDualMixer()

    private var second: LocalVideoTrack?
    /// The second cameras of this call, by device and height: a capturer leaves its output in the shared session for good, so one
    /// turned on again is used again.
    private var spare: [String: LocalVideoTrack] = [:]
    private weak var carrier: LocalVideoTrack?
    /// Starts and stops go one after another, each to what is wanted by then.
    private var work: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var pressure: [NSKeyValueObservation] = []
    private var heat = CallDualHeat.none

    /// Both cameras on `track`, the camera the call sends, with `large` large; nil: that camera alone.
    func set(_ large: CallCameraSide?, on track: LocalVideoTrack) async {
        self.large = large
        await enqueue { await self.apply(track) }.value
    }

    /// The call's camera goes off, or its room is left: the second one goes off at once, whatever is on its way.
    func end() {
        large = nil
        enqueue { if self.large == nil { await self.stop(animated: false) } }
    }

    /// The step holds this object until it is done: a capturer let go of while its camera runs brings the app down.
    @discardableResult private func enqueue(_ step: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let before = work
        let task = Task { @MainActor in
            await before?.value
            await step()
        }
        work = task
        return task
    }

    private func apply(_ track: LocalVideoTrack) async {
        guard let large, let capturer = track.capturer as? CameraCapturer else { await stop(animated: true); return }
        if second != nil, carrier === track { mixer.want(.dual(large: large)); return }
        // The camera went out again on another codec (LiveKitCallMedia.setCameraCodec): the same second one goes on beside it.
        if second != nil, mixer.own == Self.side(capturer) {
            carry(track, capturer)
            mixer.want(.dual(large: large))
            return
        }
        await stop(animated: false)
        guard let problem = await start(on: track, capturer) else { return }
        await stop(animated: false)
        // Turned off meanwhile: there is nothing to tell.
        guard self.large != nil else { return }
        self.large = nil
        onEnded?(problem)
    }

    // MARK: - The second camera

    private func start(on track: LocalVideoTrack, _ capturer: CameraCapturer) async -> CallDualProblem? {
        guard let own = capturer.device, let session = capturer.captureSession as? AVCaptureMultiCamSession else { return .unavailable }
        guard Self.heat([own]) < .stop else { return .hot }
        guard let device = Self.partner(of: own) else {
            Self.log.notice("both cameras: no second one beside \(own.deviceType.rawValue, privacy: .public)")
            return .unavailable
        }
        mixer.begin(own: Self.side(capturer))
        for height: Int32 in [1080, 720] {
            guard large != nil else { return nil }
            guard let format = Self.format(of: device, height: height, like: own.activeFormat) else { continue }
            let camera = await make(device, format)
            camera.add(videoRenderer: mixer)
            second = camera
            let started = (try? await camera.start()) != nil
            let seen = started ? await wait(2.5) { self.mixer.ready || self.large == nil } && mixer.ready : false
            Self.log.notice("both cameras: \(height)p, frames \(seen ? "come" : "do not come", privacy: .public), hardware \(session.hardwareCost), pressure \(session.systemPressureCost)")
            guard let large else { return nil }
            // Over 1 the session cannot run what it was given: a smaller picture may still fit.
            if seen, session.hardwareCost <= 1, session.isRunning {
                carry(track, capturer)
                observe(session, [own, device])
                mixer.want(.dual(large: large))
                return nil
            }
            await drop(camera)
            await revive(capturer)
        }
        return .unavailable
    }

    private func make(_ device: AVCaptureDevice, _ format: AVCaptureDevice.Format) async -> LocalVideoTrack {
        let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let key = "\(device.uniqueID) \(size.height) \(CMFormatDescriptionGetMediaSubType(format.formatDescription))"
        if let camera = spare[key] { return camera }
        let options = CameraCaptureOptions(device: device, position: device.position, preferredFormat: format,
                                           dimensions: Dimensions(width: size.width, height: size.height), fps: 30)
        let camera = await LocalVideoTrack.createCameraTrack(name: "second", options: options)
        spare[key] = camera
        return camera
    }

    /// The mixer draws into the frames of `track` from here on; my own picture is its too.
    private func carry(_ track: LocalVideoTrack, _ capturer: CameraCapturer) {
        (carrier?.capturer as? CameraCapturer)?.processor = nil
        carrier = track
        capturer.processor = mixer
        showing = true
    }

    private func stop(animated: Bool) async {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        pressure = []
        let capturer = carrier?.capturer as? CameraCapturer
        if second != nil, carrier != nil {
            mixer.want(.single)
            if animated { _ = await wait(0.8) { self.mixer.alone } }
        }
        capturer?.processor = nil
        carrier = nil
        if let second {
            await drop(second)
            slow(.none, [capturer?.device].compactMap { $0 })
            if let capturer { await revive(capturer) }
        }
        heat = .none
        if showing {
            // The view under mine has the plain camera's frames by then.
            if animated { try? await Task.sleep(nanoseconds: 120_000_000) }
            showing = false
        }
        mixer.end()
    }

    private func drop(_ camera: LocalVideoTrack) async {
        camera.remove(videoRenderer: mixer)
        try? await camera.stop()
        if second === camera { second = nil }
    }

    /// The call's camera must go on whatever the second one did: a session stopped by an error is started again.
    private func revive(_ capturer: CameraCapturer) async {
        let session = capturer.captureSession
        guard capturer.captureState == .started, !session.isRunning, !session.isInterrupted else { return }
        Self.log.notice("both cameras: the call's camera started again")
        await Task.detached { session.startRunning() }.value
    }

    private func wait(_ seconds: Double, _ done: @escaping () -> Bool) async -> Bool {
        let end = CACurrentMediaTime() + seconds
        while !done() {
            guard CACurrentMediaTime() < end else { return false }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return true
    }

    // MARK: - Heat and interruptions

    private func observe(_ session: AVCaptureSession, _ devices: [AVCaptureDevice]) {
        let center = NotificationCenter.default
        // Another app taking the camera, or the app left where iOS lets no camera run, stops both and brings both back, as with one.
        // Only heat leaves nothing to wait for.
        observers.append(center.addObserver(forName: AVCaptureSession.wasInterruptedNotification, object: session, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int).flatMap(AVCaptureSession.InterruptionReason.init)
            MainActor.assumeIsolated { if reason == .videoDeviceNotAvailableDueToSystemPressure { self?.give(up: .hot) } }
        })
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: session, queue: .main) { [weak self] note in
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            MainActor.assumeIsolated {
                Self.log.notice("both cameras: camera error \(error?.code ?? 0)")
                self?.give(up: .unavailable)
            }
        })
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.cool(devices) }
        })
        pressure = devices.map { $0.observe(\.systemPressureState) { [weak self] _, _ in Task { @MainActor in self?.cool(devices) } } }
        cool(devices)
    }

    private func cool(_ devices: [AVCaptureDevice]) {
        let now = Self.heat(devices)
        guard second != nil, now != heat else { return }
        heat = now
        Self.log.notice("both cameras: heat \(now.rawValue)")
        if now == .stop { give(up: .hot) } else { slow(now, devices) }
    }

    private func give(up problem: CallDualProblem) {
        guard large != nil else { return }
        large = nil
        onEnded?(problem)
        enqueue { if self.large == nil { await self.stop(animated: true) } }
    }

    private func slow(_ heat: CallDualHeat, _ devices: [AVCaptureDevice]) {
        for device in devices {
            let duration = CMTime(value: 1, timescale: heat.framesPerSecond)
            guard device.activeVideoMinFrameDuration != duration,
                  device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameDuration <= duration && duration <= $0.maxFrameDuration }),
                  (try? device.lockForConfiguration()) != nil else { continue }
            device.activeVideoMinFrameDuration = duration
            device.unlockForConfiguration()
        }
    }

    private static func heat(_ devices: [AVCaptureDevice]) -> CallDualHeat {
        devices.reduce(CallDualHeat(ProcessInfo.processInfo.thermalState)) { most, device in
            switch device.systemPressureState.level {
            case .serious: return max(most, .slower)
            case .critical, .shutdown: return .stop
            default: return most
            }
        }
    }

    // MARK: - Which camera and format

    private static func side(_ capturer: CameraCapturer) -> CallCameraSide { capturer.position == .back ? .rear : .front }

    private static func discovery() -> AVCaptureDevice.DiscoverySession {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTripleCamera, .builtInDualCamera, .builtInDualWideCamera],
                                         mediaType: .video, position: .unspecified)
    }

    /// The camera on the other side that runs together with `own`, a plain wide one before others: the least for the phone to do.
    private static func partner(of own: AVCaptureDevice) -> AVCaptureDevice? {
        let session = discovery(), side: AVCaptureDevice.Position = own.position == .front ? .back : .front
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .builtInUltraWideCamera]
        let together = session.supportedMultiCamDeviceSets.filter { $0.contains(own) }
        return types.lazy.compactMap { type in session.devices.first { device in
            device.position == side && device.deviceType == type && together.contains { $0.contains(device) }
        } }.first
    }

    /// A 16:9 format of this height that may run beside another camera and has the same kind of pixels as the call's camera; of
    /// several, the lightest: no more frames a second than needed, binned.
    private static func format(of device: AVCaptureDevice, height: Int32, like own: AVCaptureDevice.Format) -> AVCaptureDevice.Format? {
        let plain = [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        // Anything else (10 bits a colour) the capturer turns into the first of these.
        let given = CMFormatDescriptionGetMediaSubType(own.formatDescription), pixels = plain.contains(given) ? given : plain[0]
        func fastest(_ format: AVCaptureDevice.Format) -> Double { format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0 }
        return device.formats.filter { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription), type = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            return format.isMultiCamSupported && size.height == height && size.width * 9 == size.height * 16 && fastest(format) >= 30 && type == pixels
        }.min { (fastest($0), $0.isVideoBinned ? 0 : 1) < (fastest($1), $1.isVideoBinned ? 0 : 1) }
    }
}

/// Draws the second camera's latest frame into the call camera's each frame. The SDK calls it on its frames' queues.
final class CallDualMixer: NSObject, VideoProcessor, VideoRenderer, @unchecked Sendable {
    /// A second camera silent for this long is not shown: a stopped picture would look like a frozen call.
    private static let stale = 0.5

    private let lock = NSLock()
    private var stage = CallDualStage(own: .front)
    private var other: (source: CallDualPicture.Source, at: Double)?
    /// The last frame with me as I see myself, for a view that comes just now.
    private var last: (sample: CMSampleBuffer, rotation: Int)?
    private let views = NSHashTable<CallDualScreen>.weakObjects()
    /// Used only by `process`, one frame at a time.
    private let picture = CallDualPicture(), mine = CallDualPicture()

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    var own: CallCameraSide { locked { stage.own } }
    var ready: Bool { locked { fresh(CACurrentMediaTime()) != nil } }
    var alone: Bool { locked { stage.alone } }
    func begin(own: CallCameraSide) { locked { stage = CallDualStage(own: own); other = nil; last = nil } }
    func want(_ pose: CallDualStage.Pose) { locked { stage.wanted = pose } }
    func end() { locked { stage = CallDualStage(own: stage.own); other = nil; last = nil } }

    func add(_ view: CallDualScreen) {
        let now = locked { views.add(view); return last }
        if let now { view.show(now.sample, rotation: now.rotation) }
    }

    private func fresh(_ now: Double) -> CallDualPicture.Source? { other.flatMap { now - $0.at < Self.stale ? $0.source : nil } }

    // The call's camera.
    func process(frame: VideoFrame) -> VideoFrame? {
        guard let buffer = (frame.buffer as? CVPixelVideoBuffer)?.pixelBuffer else { return frame }
        let now = CACurrentMediaTime()
        let (scene, beside, side, watched, kept) = locked {
            let beside = fresh(now)
            return (stage.scene(at: now, ready: beside != nil), beside, stage.own, views.allObjects, last != nil)
        }
        let source = CallDualPicture.Source(buffer: buffer, rotation: frame.rotation.rawValue)
        let size = CGSize(width: Int(frame.dimensions.width), height: Int(frame.dimensions.height))
        if !watched.isEmpty || !kept, let mirrored = mine.render(scene, own: source, other: beside, side: side, size: size, mirrored: true),
           let sample = Self.sample(mirrored) {
            locked { last = (sample, source.rotation) }
            for view in watched { view.show(sample, rotation: source.rotation) }
        }
        guard scene.small != nil || scene.large != side, let mixed = picture.render(scene, own: source, other: beside, side: side, size: size) else { return frame }
        return VideoFrame(dimensions: frame.dimensions, rotation: frame.rotation, timeStampNs: frame.timeStampNs, buffer: CVPixelVideoBuffer(pixelBuffer: mixed))
    }

    // The second camera.
    @MainActor var isAdaptiveStreamEnabled: Bool { false }
    @MainActor var adaptiveStreamSize: CGSize { .zero }
    nonisolated func render(frame: VideoFrame) {
        guard let buffer = (frame.buffer as? CVPixelVideoBuffer)?.pixelBuffer, CallDualPicture.takes(buffer) else { return }
        let source = CallDualPicture.Source(buffer: buffer, rotation: frame.rotation.rawValue)
        locked { other = (source, CACurrentMediaTime()) }
    }

    /// For a sample buffer layer, shown the moment it comes.
    private static func sample(_ buffer: CVPixelBuffer) -> CMSampleBuffer? {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        guard let format else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample, let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(all) > 0 else { return sample }
        let first = unsafeBitCast(CFArrayGetValueAtIndex(all, 0), to: CFMutableDictionary.self)
        CFDictionarySetValue(first, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        return sample
    }
}
#endif
