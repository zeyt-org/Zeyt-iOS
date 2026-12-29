import Foundation

/// Where the reader left a chat scrolled up: the topmost message in sight and how far below the list's top it stood.
public struct ReadingMark: Codable, Equatable, Sendable {
    public let message: String
    public let offset: Double
    /// When it was left (seconds since 1970): the oldest marks go first when there are too many.
    public var at: Double
    public init(message: String, offset: Double, at: Double = Date().timeIntervalSince1970) {
        self.message = message; self.offset = offset; self.at = at
    }
}

/// The places to come back to, kept on the device for the account. They go
/// with the rest of the account's local data on signing out (LocalData).
@MainActor public final class ReadingMarks {
    public static let maxItems = 300
    nonisolated public static func key(_ account: String) -> String { HistoryCache.key(account) + ".positions" }

    private let account: String
    private let storage: HistoryStorage
    private let gate: HistoryGate?
    private var marks: [String: ReadingMark] = [:]

    private struct File: Codable { var version: Int; var account: String; var marks: [String: ReadingMark] }

    public convenience init(account: String, storage: HistoryStorage) { self.init(account: account, storage: storage, gate: nil) }
    init(account: String, storage: HistoryStorage, gate: HistoryGate?) {
        self.account = account; self.storage = storage; self.gate = gate
        guard let raw = try? storage.read(key: Self.key(account)), let file = try? JSONDecoder().decode(File.self, from: Data(raw.utf8)),
              file.version == 1, file.account == account else { return }
        marks = file.marks.filter { ChatIDs.isSnowflake($0.value.message) && $0.value.offset.isFinite }
    }

    /// `scope` is the chat, or the chat and its open thread.
    public static func scope(conversation: String, thread: String?) -> String { thread.map { "\(conversation)/\($0)" } ?? conversation }

    public func mark(_ scope: String) -> ReadingMark? { marks[scope] }

    /// nil forgets the place: the chat was left at its bottom, where it opens anyway.
    public func set(_ scope: String, _ mark: ReadingMark?) {
        guard marks[scope]?.message != mark?.message || marks[scope]?.offset != mark?.offset else { return }
        marks[scope] = mark
        if marks.count > Self.maxItems {
            for key in marks.sorted(by: { $0.value.at < $1.value.at }).prefix(marks.count - Self.maxItems).map(\.key) { marks[key] = nil }
        }
        guard let data = try? JSONEncoder().encode(File(version: 1, account: account, marks: marks)) else { return }
        let write = { [storage, account] in _ = try? storage.write(key: Self.key(account), value: String(decoding: data, as: UTF8.self)) }
        if let gate { gate.write(write) } else { write() }
    }
}
