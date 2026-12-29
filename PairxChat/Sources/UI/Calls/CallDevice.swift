import UIKit

/// What a phone does around a call, as the Phone app and Telegram do:
/// - at the ear the screen goes dark, so a cheek does not mute or hang up the call (the proximity sensor, only while the
///   sound comes from the earpiece);
/// - in a call with a camera the screen stays on: a locked phone stops sending its camera, and the other side's picture
///   would freeze for nothing.
@MainActor final class CallDevice {
    private var store: CallStore?
    /// The idle timer was turned off here, so it is turned back on here only (a round video turns it off too).
    private var keepsScreenOn = false
    /// A call nobody took leaves its choice on screen (`CallStore.offersNext`) with the phone still at the ear: the screen stays
    /// dark until it is taken away, or a cheek would call again.
    private var leavingEar: NSObjectProtocol?

    /// The call now (nil once it is over).
    func update(_ store: CallStore?) {
        let waits = store?.offersNext == true && UIDevice.current.isProximityMonitoringEnabled && UIDevice.current.proximityState
        if waits, leavingEar == nil {
            leavingEar = NotificationCenter.default.addObserver(forName: UIDevice.proximityStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if !UIDevice.current.proximityState { self?.leftEar() } }
            }
        } else if !waits, let observer = leavingEar {
            NotificationCenter.default.removeObserver(observer)
            leavingEar = nil
        }
        self.store = store.flatMap { $0.phase.ended ? nil : $0 }
        // A headset plugged in or a speaker chosen in the system's menu changes the route without the call's button.
        CallAudioRoutes.shared.onChange = { [weak self] in self?.apply() }
        CallAudioRoutes.shared.update(self.store)
        CallMutedTalk.shared.update(self.store)
        CallSystemEffects.shared.update(self.store)
        apply()
    }

    private func leftEar() {
        guard let observer = leavingEar else { return }
        NotificationCenter.default.removeObserver(observer)
        leavingEar = nil
        apply()
    }

    private func apply() {
        let live = store.map { $0.phase != .incoming } ?? false
        let atEar = leavingEar != nil || (live && store.map { !$0.anyCamera } == true && CallAudioRoutes.shared.atEar)
        if UIDevice.current.isProximityMonitoringEnabled != atEar { UIDevice.current.isProximityMonitoringEnabled = atEar }
        let screenOn = live && store?.anyCamera == true && store?.minimized == false
        if screenOn != keepsScreenOn {
            keepsScreenOn = screenOn
            UIApplication.shared.isIdleTimerDisabled = screenOn
        }
    }
}
