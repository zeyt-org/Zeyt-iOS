import AVFoundation

/// The system's own panels of a call: «Видеоэффекты» (portrait, studio light, reactions) and «Режим микрофона» (voice isolation,
/// wide spectrum), the ones of Control Center. The app may only open them; what is chosen there iOS applies to the camera and the
/// microphone itself, before the call encrypts them.
///
/// They need nothing in Info.plist: iOS offers the effects to an app with `voip` among its background modes (AVCaptureDevice.h).
@MainActor final class CallSystemEffects: ObservableObject {
    static let shared = CallSystemEffects()
    /// My camera is on, and in a format iOS has an effect for.
    @Published private(set) var videoEffects = false
    /// My microphone is in the call: its input goes through the system's voice processing, which the modes belong to.
    @Published private(set) var microphoneModes = false

    /// The camera now capturing and whether the microphone is in the room (LiveKitCallMedia).
    var camera: (() -> AVCaptureDevice?)?
    var microphone: (() -> Bool)?
    private weak var store: CallStore?

    func update(_ store: CallStore?) { self.store = store; refresh() }

    /// Asked with every change of the call; a menu that shows the two asks again as it opens, as a flipped camera changes no more
    /// than the picture.
    func refresh() {
        var video = store?.local.cameraOn == true, voice = store != nil
        if ChatRuntime.shared.session?.config.preview == true {
            // The demo has neither: the two are there to be seen in a build of ours only.
            #if !DEBUG
            video = false; voice = false
            #endif
        } else {
            video = video && camera?().map { Self.hasEffects($0.activeFormat) } == true
            voice = voice && CallAudio.active && microphone?() == true
        }
        if videoEffects != video { videoEffects = video }
        if microphoneModes != voice { microphoneModes = voice }
    }

    func openVideoEffects() { AVCaptureDevice.showSystemUserInterface(.videoEffects) }
    func openMicrophoneModes() { AVCaptureDevice.showSystemUserInterface(.microphoneModes) }

    private static func hasEffects(_ format: AVCaptureDevice.Format) -> Bool {
        if format.isPortraitEffectSupported || format.isStudioLightSupported || format.isCenterStageSupported { return true }
        if #available(iOS 17.0, *), format.reactionEffectsSupported { return true }
        if #available(iOS 18.0, *), format.isBackgroundReplacementSupported { return true }
        if #available(iOS 26.2, *), format.isEdgeLightSupported { return true }
        return false
    }
}
