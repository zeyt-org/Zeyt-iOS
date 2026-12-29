import Foundation

/// One background refresh of the app («files.refresh»): the steps one after another in the time iOS grants — «Файлы»'
/// own first, then what Zeyt Docs registered (FilesForDocs.backgroundWork) — and the task ended exactly once: when the
/// last step is done, or at once when iOS takes the time back (`cancel`), which cancels the step running and skips
/// the rest. A step calls `done` once; a call after the end changes nothing.
@MainActor final class FilesBackgroundRun {
    /// A step: does its work, calls `done` when it ends, and can stop early through `run.onCancel`.
    typealias Step = @MainActor (_ run: FilesBackgroundRun, _ done: @escaping @MainActor () -> Void) -> Void

    private(set) var cancelled = false
    private var finished = false
    private var steps: [Step] = []
    private var next = 0
    private var cancels: [@MainActor () -> Void] = []
    private let complete: @MainActor (_ success: Bool) -> Void

    /// `complete` is called once: true when every step is done, false when cancelled.
    init(complete: @escaping @MainActor (_ success: Bool) -> Void) {
        self.complete = complete
    }

    func start(_ steps: [Step]) {
        self.steps = steps
        advance()
    }

    /// What stops the running step's work when iOS takes the time back; run at once when already cancelled.
    func onCancel(_ stop: @escaping @MainActor () -> Void) {
        if cancelled { stop() } else if !finished { cancels.append(stop) }
    }

    /// iOS took the time back (the task's expirationHandler).
    func cancel() {
        guard !finished else { return }
        cancelled = true
        let stops = cancels
        cancels = []
        stops.forEach { $0() }
        finish(false)
    }

    private func advance() {
        guard !finished else { return }
        guard next < steps.count else { finish(true); return }
        let step = steps[next]
        next += 1
        var called = false
        // The step's own stops end with it: the next step's cancel does not reach a step already done.
        cancels = []
        step(self) { [weak self] in
            guard let self, !called else { return }
            called = true
            self.advance()
        }
    }

    private func finish(_ success: Bool) {
        guard !finished else { return }
        finished = true
        cancels = []
        complete(success)
    }
}
