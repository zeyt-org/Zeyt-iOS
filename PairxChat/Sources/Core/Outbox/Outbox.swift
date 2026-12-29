import Foundation

/// The device-side send queue. Operations are serialized by the actor;
/// payloads on disk are immutable, including ids and attachment bytes.
public actor Outbox {
    /// The `reason` of a refusal for want of room.
    public static let full = "outbox_full"
    private let storage: OutboxStorage
    var keeper: OutboxStorage { storage }
    private let limit: Int
    /// The moment given to the last message: two written within a millisecond still have their order (`awaitTurn`).
    private var last: Double = 0
    private var refused = 0
    /// What the messages of the queue are, to count them without reading them again. Another queue over the same storage (a
    /// reply from a notification) may have written some: those are looked at once.
    private var kinds: [String: OutboxKind] = [:]
    /// Whether messages were found damaged and set aside since this was last asked: said once.
    public func takeDamaged() -> Bool { defer { refused = 0 }; return storage.takeDamaged() + refused > 0 }
    public init(storage: OutboxStorage, limit: Int = OutboxLimits.items) { self.storage = storage; self.limit = limit }

    public func load() throws -> [PendingMessage] {
        let items = try storage.list()
        // What does not pass the check can never be sent: it does not hold back the rest.
        let sound = items.filter { item in
            if (try? OutboxValidation.validate(item)) != nil { return true }
            storage.setAside(key: item.key); refused += 1
            return false
        }
        last = max(last, sound.compactMap(\.queued_at).max() ?? 0)
        for item in sound { kinds[item.key] = item.kind }
        return sound.sorted { ($0.queued_at ?? 0) < ($1.queued_at ?? 0) }.map { item in
            var copy = item; copy.status = .uncertain; copy.error = Strings.Outbox.savedUncertain; return copy
        }
    }

    /// `place`: the place in the order a message took when it was sent, if it was made ready only later.
    public func put(_ item: PendingMessage, place: Double? = nil, now: Date = Date()) throws -> PendingMessage {
        try OutboxValidation.validate(item)
        // Counting the queue needs only its keys; a repeated one reads (and checks) its own payload alone.
        let keys = try storage.keys()
        if keys.contains(item.key), let previous = try storage.item(key: item.key) {
            try OutboxValidation.validate(previous)
            kinds[previous.key] = previous.kind
            return previous
        }
        guard hasRoom(for: item, among: keys) else {
            throw ChatError.server(code: 0, message: item.kind == .file ? Strings.Outbox.fiveLimit : Strings.Store.waitSending, reason: Self.full)
        }
        var saved = item
        saved.queued_at = place ?? max((now.timeIntervalSince1970 * 1000).rounded(), last + 1)
        saved.status = .uncertain
        saved.error = nil
        try storage.write(saved)
        last = max(last, saved.queued_at ?? last)
        kinds[saved.key] = saved.kind
        return storage.stored(saved)
    }

    /// As the store counts it (`ChatStore.hasRoom`), by what is on the disk.
    private func hasRoom(for item: PendingMessage, among keys: [String]) -> Bool {
        let kind = item.kind, taken = keys.count { self.kind(of: $0) == kind }
        switch kind {
        case .words: return taken < OutboxLimits.texts
        case .file: return taken < limit
        case .recording: return taken < OutboxLimits.recordings
        }
    }
    private func kind(of key: String) -> OutboxKind {
        if let known = kinds[key] { return known }
        // What cannot be told now is taken for a file.
        guard let kind = try? storage.kind(key: key) else { return .file }
        kinds[key] = kind
        return kind
    }

    /// Where the upload of the message's file is kept between attempts, if this queue keeps it.
    func keptUpload(_ item: PendingMessage, slot: String) -> KeptUpload? { (storage as? UploadKeeping)?.keptUpload(item, slot: slot) }

    public func remove(key: String) throws {
        guard ChatIDs.isUUID(key) else { throw ChatError.server(code: 0, message: Strings.Outbox.badKey) }
        try storage.remove(key: key)
        kinds[key] = nil
    }
}
