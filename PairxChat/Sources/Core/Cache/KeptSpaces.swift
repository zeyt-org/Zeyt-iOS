import Foundation

/// The communities last read in full, for their pages to open without a connection: beside the history, in a file of their own,
/// as a large community alone would take a good part of the history's. Never an authority: the server's answer goes over it.
@MainActor final class KeptSpaces {
    /// The last read first; the oldest go when there are more, or when they do not fit.
    nonisolated static let maxSpaces = 20, maxChars = 1_500_000
    nonisolated static func key(_ account: String) -> String { HistoryCache.key(account) + ".spaces" }

    private struct File: Codable, Sendable { var version: Int; var account: String; var spaces: [Space] }
    private struct Storage: @unchecked Sendable { let value: HistoryStorage }

    private let account: String
    private let storage: Storage
    private let gate: HistoryGate
    private var given: [Space] = []
    private var writing: Task<Void, Never>?
    /// A write is queued and has not taken `given` yet.
    private var queued = false
    /// How long a write waits for further changes (nanoseconds): a busy community writes the file once in a while.
    var writeDelay: UInt64 = 1_000_000_000

    init(account: String, storage: HistoryStorage, gate: HistoryGate) { self.account = account; self.storage = Storage(value: storage); self.gate = gate }

    /// As they were left. Who was in a voice room or online is true only at the moment the server said it.
    func load() async -> [Space] {
        let storage = storage, account = account
        return await Task.detached(priority: .userInitiated) {
            guard let raw = try? storage.value.read(key: Self.key(account)), raw.utf16.count <= Self.maxChars,
                  let file = try? JSONDecoder().decode(File.self, from: Data(raw.utf8)), file.version == 1, file.account == account else { return [] }
            return file.spaces.prefix(Self.maxSpaces).map { space in
                var space = space
                space.online = nil
                for index in space.sections.indices { space.sections[index].call = nil }
                return space
            }
        }.value
    }

    /// `spaces`: the last read first.
    func save(_ spaces: [Space]) {
        given = Array(spaces.prefix(Self.maxSpaces))
        guard !queued else { return }
        queued = true
        let previous = writing, delay = writeDelay, storage = storage, gate = gate, account = account
        writing = Task { @MainActor in
            await previous?.value
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            self.queued = false
            let spaces = self.given
            await Task.detached(priority: .utility) {
                guard let raw = Self.payload(spaces, account: account) else { return }
                gate.write { try? storage.value.write(key: Self.key(account), value: raw) }
            }.value
        }
    }
    func flush() async { await writing?.value }

    nonisolated private static func payload(_ spaces: [Space], account: String) -> String? {
        var spaces = spaces
        while true {
            guard let data = try? JSONEncoder().encode(File(version: 1, account: account, spaces: spaces)) else { return nil }
            let raw = String(decoding: data, as: UTF8.self)
            if raw.utf16.count <= maxChars || spaces.isEmpty { return raw }
            spaces.removeLast(max(1, spaces.count / 4))
        }
    }
}
