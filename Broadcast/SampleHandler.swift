import LiveKit
import ReplayKit

/// «Показать экран» in a call (Sources/UI/Calls/CallScreenShare.swift): iOS runs this extension while the phone's screen is
/// broadcast, in any app. It only hands the frames to the app over a socket in the App Group (LiveKit's LKSampleHandler);
/// the app encodes them, encrypts them with the call's keys and sends them, so no key and no network is here.
final class SampleHandler: LKSampleHandler, @unchecked Sendable {
    /// The app is not listening: the broadcast was started from Control Center outside a call, or the call is over. iOS shows
    /// the words to the person.
    override func connectionDidClose(error: Error?) {
        guard error != nil else { super.connectionDidClose(error: nil); return }
        finishBroadcastWithError(NSError(domain: RPRecordingErrorDomain, code: 10001,
                                         userInfo: [NSLocalizedDescriptionKey: Strings.Calls.broadcastNoCall]))
    }
}
