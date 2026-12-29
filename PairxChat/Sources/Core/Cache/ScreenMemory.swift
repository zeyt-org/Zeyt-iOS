import Foundation

/// What the app's screens were last answered, for this run of one account: a screen opened again shows it at once and asks
/// the server behind it, instead of spinning over what it showed a moment ago. Never an authority: every
/// screen still asks. In memory only; it goes with the account's session (ChatStore.teardown).
@MainActor public final class ScreenMemory {
    /// The least recently used go past this many: lists of chats long closed.
    let limit: Int
    private var values: [String: Any] = [:]
    /// From the least recently used to the latest.
    private var order: [String] = []
    private var running: [String: Any] = [:]
    private var closed = false

    public init(limit: Int = 300) { self.limit = limit }

    public func recall<T>(_ key: String, as type: T.Type = T.self) -> T? {
        guard let value = values[key] as? T else { return nil }
        touch(key)
        return value
    }
    public func keep<T>(_ value: T, _ key: String) {
        guard !closed else { return }
        values[key] = value
        touch(key)
        while order.count > limit { values[order.removeFirst()] = nil }
    }
    public func forget(prefix: String) {
        values = values.filter { !$0.key.hasPrefix(prefix) }
        order.removeAll { $0.hasPrefix(prefix) }
    }
    /// The account's session ended: nothing is kept, and an answer still on its way is not either.
    func close() { closed = true; values = [:]; order = []; running = [:] }

    /// Asks once at a time: whoever asks while an answer is on its way waits for that one. The answer is kept.
    func ask<T: Sendable>(_ key: String, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        if let task = running[key] as? Task<T, Error> { return try await task.value }
        let task = Task { try await work() }
        running[key] = task
        defer { running[key] = nil }
        let value = try await task.value
        keep(value, key)
        return value
    }

    private func touch(_ key: String) {
        if let index = order.lastIndex(of: key) { order.remove(at: index) }
        order.append(key)
    }
}
