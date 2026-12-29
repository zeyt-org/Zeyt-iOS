import Foundation
import Network
import UIKit

/// Every document's queue sent without opening it (Core's DocFileStore.flushAll over the core's docFlushAll): an edit
/// made offline — or a copy written just before the app was killed — reaches the server even if that document is never
/// opened here again. When: the account's documents come (sign-in), the app comes back, the network comes back, and the
/// storage's background refresh (FilesSync calls `run`). One at a time; nothing is repeated by itself beyond that.
@MainActor enum DocFlush {
    private static var running = false
    private static var again = false
    private static var watching: [NSObjectProtocol] = []
    private static var path: NWPathMonitor?

    /// Starts the triggers for the signed-in account (DocAccount.signedIn); `stop` at sign-out.
    static func start() {
        stop()
        watching.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                                               queue: .main) { _ in MainActor.assumeIsolated { run() } })
        let monitor = NWPathMonitor()
        var wasOnline = true
        monitor.pathUpdateHandler = { update in
            let online = update.status == .satisfied
            defer { wasOnline = online }
            guard online, !wasOnline else { return }
            Task { @MainActor in run() }
        }
        monitor.start(queue: DispatchQueue(label: "docs.flush.path"))
        path = monitor
        run()
    }

    static func stop() {
        watching.forEach { NotificationCenter.default.removeObserver($0) }
        watching = []
        path?.cancel()
        path = nil
    }

    /// The storage's moved documents first (DocMoves), then what is queued now.
    static func run(done: (@MainActor () -> Void)? = nil) {
        DocMoves.run { flush(done: done) }
    }

    /// Sends what is queued now; a call while one runs makes it go once more after.
    private static func flush(done: (@MainActor () -> Void)? = nil) {
        guard let store = DocAccount.current() as? DocFileStore else { done?(); return }
        guard !running else { again = true; done?(); return }
        running = true
        let carried = Carried(store: store)
        Task.detached(priority: .utility) {
            let sent = Result { try carried.store.flushAll(drive: DocDriveFiles()) }
            await MainActor.run {
                if case .failure(let error) = sent {
                    NSLog("docs: flushAll: %@", String(describing: error))
                    // The bridge stops on a removed device (net/README §6а): the account's documents are wiped.
                    if case DocNetError.Failed(.deviceRemoved, _, _, _, _, _, _, _, _, _, _, _) = error { DocNetDocument.onDeviceRemoved?() }
                }
                running = false
                if again { again = false; flush() }
                done?()
            }
        }
    }

    private struct Carried: @unchecked Sendable { let store: DocFileStore }
}
