import Foundation

/// One making of something at a time, per key (FilesConnection's way through the gate, per account): questions asked
/// while it is being made wait for the same one instead of making their own. `reset` gives the one under way up — its
/// result is not kept (`current` turns false), and the next question makes a new one at once instead of waiting for
/// it: «Повторить» under a long «Подключаем этот iPhone» used to wait out the very attempt it was meant to replace.
@MainActor final class FilesOpening<Value> {
    private var running: Task<Value?, Never>?
    private var key: String?
    private var attempt = 0

    /// The value being made for `key`, or a new making. `make` gets `current`: false once this attempt was given up or
    /// replaced (another key, `reset`) — what it made then must not be kept.
    func value(for key: String, make: @escaping @MainActor (_ current: @escaping @MainActor () -> Bool) async -> Value?) async -> Value? {
        if let running, self.key == key { return await running.value }
        attempt += 1
        let mine = attempt
        let task = Task { @MainActor in await make { [weak self] in self?.attempt == mine } }
        running = task; self.key = key
        let value = await task.value
        if attempt == mine { running = nil; self.key = nil }
        return value
    }

    /// The making under way is given up: the next `value` starts anew.
    func reset() {
        attempt += 1
        running = nil; key = nil
    }
}
