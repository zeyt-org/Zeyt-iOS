import Foundation

/// Which chats are opened more often, and how much the smart reserve has downloaded today. For the phone alone: chat ids and numbers, nothing anybody wrote. Kept beside the account's cached history, out
/// of the backup, and gone with it on signing out (LocalData).
@MainActor public final class ChatHabits {
    /// An opening counts half as much a week later.
    nonisolated public static let halfLife: TimeInterval = 7 * 86_400
    static let maxItems = 200
    private static let day: TimeInterval = 86_400
    nonisolated public static func key(_ account: String) -> String { HistoryCache.key(account) + ".habits" }

    private struct Habit: Codable {
        var score: Double
        var at: Double
        func score(_ now: Double) -> Double { score * pow(0.5, max(0, now - at) / ChatHabits.halfLife) }
    }
    private struct File: Codable {
        var version = 1
        var account: String
        var chats: [String: Habit] = [:]
        /// What the reserve took in the 24 hours since `since`.
        var since: Double?
        var bytes: Int64?
    }

    private let storage: HistoryStorage
    private let gate: HistoryGate?
    private var file: File

    public convenience init(account: String, storage: HistoryStorage) { self.init(account: account, storage: storage, gate: nil) }
    init(account: String, storage: HistoryStorage, gate: HistoryGate?) {
        self.storage = storage; self.gate = gate
        file = File(account: account)
        guard let raw = try? storage.read(key: Self.key(account)), let kept = try? JSONDecoder().decode(File.self, from: Data(raw.utf8)),
              kept.version == 1, kept.account == account else { return }
        file = kept
        file.chats = kept.chats.filter { $0.value.score.isFinite && $0.value.score > 0 && $0.value.at.isFinite }
    }

    /// The person opened the chat.
    public func opened(_ chat: String, now: Date = Date()) {
        let now = now.timeIntervalSince1970
        file.chats[chat] = Habit(score: (file.chats[chat]?.score(now) ?? 0) + 1, at: now)
        if file.chats.count > Self.maxItems {
            for id in order(now).dropFirst(Self.maxItems) { file.chats[id] = nil }
        }
        save()
    }
    /// The chats opened most, those first.
    public func first(_ count: Int, now: Date = Date()) -> [String] { Array(order(now.timeIntervalSince1970).prefix(max(0, count))) }
    private func order(_ now: Double) -> [String] {
        file.chats.map { (id: $0.key, score: $0.value.score(now)) }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.id < $1.id }.map(\.id)
    }

    /// The bytes the reserve has taken in these 24 hours.
    public func spent(now: Date = Date()) -> Int64 {
        guard let since = file.since, now.timeIntervalSince1970 - since < Self.day else { return 0 }
        return file.bytes ?? 0
    }
    public func spend(_ bytes: Int64, now: Date = Date()) {
        let before = spent(now: now)
        // The clock put back does not begin a new day.
        if before == 0 { file.since = now.timeIntervalSince1970 }
        file.bytes = before + bytes
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(file) else { return }
        let write = { [storage, key = Self.key(file.account)] in _ = try? storage.write(key: key, value: String(decoding: data, as: UTF8.self)) }
        if let gate { gate.write(write) } else { write() }
    }
}
