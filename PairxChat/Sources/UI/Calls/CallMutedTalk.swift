import Foundation

/// «Вы говорите, но микрофон выключен»: the person talks while their microphone is off in the call.
///
/// The system tells it, not the app: while the call's microphone is muted its input stays with iOS's voice processing, which holds
/// it silent and only says that speech began or ended (iOS 17+). Nothing is recorded, measured or sent here. A microphone that
/// never went into the call — turned off before it connected, a listener — is not opened for this, and nothing is said.
@MainActor final class CallMutedTalk: ObservableObject {
    static let shared = CallMutedTalk()
    @Published private(set) var mutedTalking = false

    private var rule = CallMutedTalkRule()
    private var muted = false
    private var timer: Task<Void, Never>?
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func update(_ store: CallStore?) {
        let muted = store.map {
            ($0.phase == .active || $0.phase == .reconnecting) && !$0.local.micOn
                // One a moderator keeps silent has nothing to turn on.
                && $0.maySpeak && !$0.local.micLocked && !$0.local.deafened
        } ?? false
        guard muted != self.muted else { return }
        self.muted = muted
        rule.muted(muted, at: now)
        sync()
        #if DEBUG
        if muted, ProcessInfo.processInfo.arguments.contains("-demoCallMutedTalk"), ChatRuntime.shared.session?.config.preview == true { demo() }
        #endif
    }

    func heard(_ began: Bool) {
        rule.speech(began, at: now)
        sync()
    }

    private func sync() {
        rule.advance(to: now)
        if mutedTalking != rule.shown { mutedTalking = rule.shown }
        timer?.cancel(); timer = nil
        guard let next = rule.next else { return }
        let wait = max(0.01, next - now)
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            if !Task.isCancelled { self?.sync() }
        }
    }

    #if DEBUG
    /// The demo launched with `-demoCallMutedTalk`: a moment after the microphone is turned off, one talks on.
    private func demo() {
        Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            heard(true)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            heard(false)
        }
    }
    #endif
}
