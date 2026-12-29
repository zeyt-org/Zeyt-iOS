import Foundation

/// A change asked of the «Файлы» extension that got no answer in time (60 s, FilesConnection): it
/// may still be made, so the person is told the result is not known — never «не получилось» — the state is read again,
/// and nothing is repeated by itself. The stores watch one action at a time; the connection marks the
/// action's watcher when a change in it ran out of time. A task-local, so two actions at once never mark each other.
final class FilesLate: @unchecked Sendable {
    @TaskLocal static var watching: FilesLate?

    private let lock = NSLock()
    private var late = false

    /// A change under this watcher got no answer in time.
    func mark() { lock.lock(); late = true; lock.unlock() }
    var happened: Bool { lock.lock(); defer { lock.unlock() }; return late }

    /// Runs one action, on the caller's actor; `late` when a change in it got no answer in time.
    static func watch<T>(isolation: isolated (any Actor)? = #isolation, _ work: () async -> T) async -> (value: T, late: Bool) {
        let watcher = FilesLate()
        let value = await $watching.withValue(watcher) { await work() }
        return (value, watcher.happened)
    }
}
