import BackgroundTasks
import FileProvider
import UIKit

/// Changes of «Файлы» from the person's other devices while the extension is not running. iOS starts the extension for what is done here — opening, saving, the Files app — and keeps it only as long;
/// what changed elsewhere reaches this iPhone when the system next asks the extension for news. The app asks the system
/// for that when it comes forward and in the background refreshes iOS grants it. Uploads need nothing of the app: the
/// system hands every change to the extension until the server has it. Where the server sends File Provider pushes
/// (FilesPush), they come at once; this stays the way for the rest.
@MainActor enum FilesSync {
    static let refresh = "org.example.zeyt.files.refresh"
    private static var observers: [NSObjectProtocol] = []

    /// At launch, before it ends: iOS only accepts the handler of a background task then.
    static func start() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refresh, using: .main) { task in
            MainActor.assumeIsolated { run(task) }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { nudge(); admitWhileActive() }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { admitting?.cancel(); admitting = nil; schedule() }
            },
        ]
    }

    private static var admitting: Task<Void, Never>?

    /// While the app is in front with «Файлы» on: the person's waiting devices are let in at once and every half minute. A Mac or another phone confirmed for the chats — by this iPhone's camera or otherwise — comes into
    /// «Файлы» without the recovery code as soon as Zeyt is open here; the extension alone runs only when iOS starts it.
    static func admitWhileActive() {
        admitting?.cancel()
        admitting = Task { @MainActor in
            while !Task.isCancelled, UIApplication.shared.applicationState == .active, FilesShared.config() != nil {
                _ = await FilesConnection.shared.admitWaiting()
                try? await Task.sleep(nanoseconds: 30_000_000_000)
            }
        }
    }

    /// The system asks the extension what changed (its working set), starting it if it has to.
    static func nudge(done: (() -> Void)? = nil) {
        guard FilesShared.config() != nil, let manager = NSFileProviderManager(for: FilesShared.domain) else { done?(); return }
        manager.signalEnumerator(for: .workingSet) { _ in done?() }
    }

    /// The next background refresh, only while «Файлы» are on here. iOS decides when, by how the app is used.
    private static func schedule() {
        guard FilesShared.config() != nil else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refresh)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: refresh)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func run(_ task: BGTask) {
        schedule()
        // «Файлы»' own step, then Docs' (by name, so the order is the same every time), in the one time iOS grants; the
        // task ends exactly once — all done, or iOS takes the time back and every step is stopped (FilesBackgroundRun).
        let run = FilesBackgroundRun { success in task.setTaskCompleted(success: success) }
        task.expirationHandler = { DispatchQueue.main.async { MainActor.assumeIsolated { run.cancel() } } }
        // The waiting devices are let in too: a Mac turned on while this iPhone was put away comes in at the next refresh.
        let files: FilesBackgroundRun.Step = { _, done in
            nudge { Task { @MainActor in _ = await FilesConnection.shared.admitWaiting(); done() } }
        }
        let docs = FilesForDocs.backgroundWork.sorted { $0.key < $1.key }.map(\.value)
        run.start([files] + docs)
    }
}
