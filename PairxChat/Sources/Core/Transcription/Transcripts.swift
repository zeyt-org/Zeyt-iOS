import Foundation

/// What the device heard in a voice message. Recognised on the device only: neither the sound nor
/// the text leaves it, and the text is kept for the account alone (`TranscriptStore`).
public struct Transcript: Equatable, Sendable {
    /// What is recognised so far; empty when nothing is yet, or when the message holds no speech.
    public var text: String
    /// Still being recognised: the text grows.
    public var running: Bool
    /// Shown under the message; the button folds it away and back.
    public var expanded: Bool
    public init(text: String, running: Bool, expanded: Bool) { self.text = text; self.running = running; self.expanded = expanded }
}

/// Why the device could not recognise a message.
public enum TranscriptionFailure: Error, Equatable, Sendable {
    /// No recognition of Russian on this device that runs without a server.
    case unavailable
    /// Speech recognition is not allowed for Pairx in the Settings.
    case denied
    /// The sound could not be read, or the recognition broke off.
    case failed

    public var message: String {
        switch self {
        case .unavailable: return Strings.Transcript.unavailable
        case .denied: return Strings.Transcript.denied
        case .failed: return Strings.Transcript.failed
        }
    }
}

/// The device's own speech recognition; `update` receives everything recognised so far as it grows.
public protocol SpeechRecognizing: Sendable {
    func transcribe(file: URL, update: @escaping @Sendable (String) -> Void) async throws -> String
}

private struct TranscriptFile: Codable {
    struct Item: Codable { var id: String; var text: String; var collapsed: Bool? }
    var version: Int
    var account: String
    var items: [Item]
}

/// The transcripts of one account, oldest first. Finished ones are kept in a file of the account beside its cached
/// history (`HistoryStorage`), erased with it at sign-out (`LocalData`); those being recognised live in memory.
@MainActor public final class TranscriptStore {
    public static let maxItems = 500
    /// A transcript longer than this is cut: a voice message is at most a few minutes long.
    public static let maxChars = 20_000
    nonisolated public static func key(_ account: String) -> String { HistoryCache.key(account) + ".transcripts" }

    public let account: String
    private let storage: HistoryStorage
    private var items: [String: Transcript] = [:]
    private var order: [String] = []

    public init(account: String, storage: HistoryStorage) {
        self.account = account; self.storage = storage
        guard let json = try? storage.read(key: Self.key(account)), let file = try? JSONDecoder().decode(TranscriptFile.self, from: Data(json.utf8)),
              file.version == 1, file.account == account else { return }
        for item in file.items.suffix(Self.maxItems) where ChatIDs.isSnowflake(item.id) && items[item.id] == nil {
            items[item.id] = Transcript(text: String(item.text.prefix(Self.maxChars)), running: false, expanded: item.collapsed != true)
            order.append(item.id)
        }
    }

    public func transcript(_ id: String) -> Transcript? { items[id] }

    /// Starts recognising a message; false when it is already recognised or being recognised.
    public func begin(_ id: String) -> Bool {
        guard items[id] == nil else { return false }
        items[id] = Transcript(text: "", running: true, expanded: true)
        return true
    }

    public func update(_ id: String, text: String) {
        guard items[id]?.running == true else { return }
        items[id]?.text = String(text.prefix(Self.maxChars))
    }

    public func finish(_ id: String, text: String) {
        guard items[id]?.running == true else { return }
        items[id]?.text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxChars))
        items[id]?.running = false
        order.append(id)
        if order.count > Self.maxItems { order.prefix(order.count - Self.maxItems).forEach { items[$0] = nil }; order.removeFirst(order.count - Self.maxItems) }
        save()
    }

    /// Forgets a recognition that failed or was stopped, so that the button starts it again.
    public func drop(_ id: String) {
        guard items[id]?.running == true else { return }
        items[id] = nil
    }

    /// Folds a transcript away or shows it again; false when there is none.
    @discardableResult public func toggle(_ id: String) -> Bool {
        guard let item = items[id] else { return false }
        items[id]?.expanded = !item.expanded
        if !item.running { save() }
        return true
    }

    private func save() {
        let file = TranscriptFile(version: 1, account: account, items: order.compactMap { id in
            items[id].map { TranscriptFile.Item(id: id, text: $0.text, collapsed: $0.expanded ? nil : true) }
        })
        guard let data = try? JSONEncoder().encode(file), let json = String(data: data, encoding: .utf8) else { return }
        try? storage.write(key: Self.key(account), value: json)
    }
}

/// Recognises the messages asked for one at a time, in the order asked, and keeps what it hears in the store.
/// `onChange` names the message whose transcript changed, at most a few times a second while it grows.
@MainActor public final class Transcriber {
    public let store: TranscriptStore
    private let engine: SpeechRecognizing
    public var onChange: ((String) -> Void)?
    public var onFailure: ((TranscriptionFailure) -> Void)?
    /// How often a growing transcript is shown again (seconds).
    public var updateInterval: TimeInterval = 0.25
    private var waiting: [(id: String, file: @Sendable () async throws -> URL)] = []
    private var current: (id: String, task: Task<Void, Never>)?
    private var shown: [String: Date] = [:]
    private var closed = false

    public init(store: TranscriptStore, engine: SpeechRecognizing) { self.store = store; self.engine = engine }

    /// The button beside a message: recognises it the first time, then folds the text away and shows it again.
    /// `file` fetches the message's sound to a file on the device.
    public func toggle(_ id: String, file: @escaping @Sendable () async throws -> URL) {
        guard !closed, ChatIDs.isSnowflake(id) else { return }
        if store.toggle(id) { onChange?(id); return }
        guard store.begin(id) else { return }
        waiting.append((id, file))
        onChange?(id)
        next()
    }

    /// Stops for good: the account signed out or switched. What is still being recognised is forgotten.
    public func close() {
        closed = true
        if let current { current.task.cancel(); store.drop(current.id) }
        current = nil
        for item in waiting { store.drop(item.id) }
        waiting = []
    }

    private func next() {
        guard current == nil, !closed, !waiting.isEmpty else { return }
        let (id, file) = waiting.removeFirst()
        let engine = self.engine
        let update: @Sendable (String) -> Void = { [weak self] partial in
            guard let self else { return }
            Task { @MainActor in self.grow(id, partial) }
        }
        let task = Task { [weak self] in
            do {
                let url = try await file()
                try Task.checkCancellation()
                let text = try await engine.transcribe(file: url, update: update)
                try Task.checkCancellation()
                self?.done(id, .text(text))
            } catch is CancellationError {
                self?.done(id, .stopped)
            } catch {
                self?.done(id, .failed(error as? TranscriptionFailure ?? .failed))
            }
        }
        current = (id, task)
    }

    private func grow(_ id: String, _ text: String) {
        guard current?.id == id, store.transcript(id)?.running == true else { return }
        store.update(id, text: text)
        let now = Date()
        if let last = shown[id], now.timeIntervalSince(last) < updateInterval { return }
        shown[id] = now
        onChange?(id)
    }

    private enum Outcome { case text(String), stopped, failed(TranscriptionFailure) }

    private func done(_ id: String, _ outcome: Outcome) {
        guard current?.id == id else { return }
        current = nil; shown[id] = nil
        switch outcome {
        case .text(let text): store.finish(id, text: text)
        case .stopped: store.drop(id)
        case .failed(let failure):
            store.drop(id)
            if !closed { onFailure?(failure) }
        }
        onChange?(id)
        next()
    }
}
