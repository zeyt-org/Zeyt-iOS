import UIKit

/// «Голосовое сообщение» after a call nobody took (CallCenter.voiceMessageInstead): the chat's own recorder, started with no
/// finger on its button, once the chat is on screen and the call's audio session has been given back.
@MainActor final class CallVoiceMessage {
    private var waiting: Task<Void, Never>?

    /// Asked for by a tap only. `free`: no call has the microphone. Given up after a few seconds, with the app left, or
    /// with another chat opened instead: a microphone never comes on late.
    func start(in conversation: String, free: @escaping @MainActor () -> Bool) {
        cancel()
        waiting = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.waiting = nil } }
            let deadline = Date().addingTimeInterval(6)
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
                guard free(), let scene = CallCenter.scene(), let chat = CallSurroundings.chat(in: scene) else { continue }
                guard chat.snapshot?.active == true, chat.snapshot?.selected?.id == conversation, chat.transitionCoordinator == nil else { continue }
                chat.composer.startLockedVoiceRecording()
                return
            }
        }
    }

    func cancel() { waiting?.cancel(); waiting = nil }
}
