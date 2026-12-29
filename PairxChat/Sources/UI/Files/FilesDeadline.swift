import Foundation

/// Work on the system's place that may never end — a place the Files app does not serve (not allowed yet, a reinstall's
/// leftover) makes reading its folder wait in the kernel for ever (getattrlistbulk). Given up after `seconds`: the caller
/// goes on with nil, the thread ends when it can (a blocked read cannot be cancelled).
enum FilesDeadline {
    static func within<T: Sendable>(_ seconds: TimeInterval, _ work: @escaping @Sendable () -> T) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let once = Once()
            DispatchQueue.global(qos: .utility).async {
                let value = work()
                if once.take() { continuation.resume(returning: value) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
                if once.take() { continuation.resume(returning: nil) }
            }
        }
    }

    /// The same for a question to the system or the extension that may never be answered (XPC without a reply).
    static func within<T: Sendable>(_ seconds: TimeInterval, async work: @escaping @Sendable () async -> T) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let once = Once()
            Task {
                let value = await work()
                if once.take() { continuation.resume(returning: value) }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
                if once.take() { continuation.resume(returning: nil) }
            }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func take() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }
}
