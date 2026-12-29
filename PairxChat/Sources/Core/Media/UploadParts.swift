import Foundation

/// A file going up in parts: what the storage has of it, and the links to put the rest by. Links live an hour, and on a
/// slow network the later ones ended before their turn: an old one is asked for again.
actor UploadParts {
    let id: String
    nonisolated let total: Int64
    private nonisolated let partSize: Int64
    private nonisolated let count: Int
    private let request: EncryptedMedia.Request
    private var received: Set<Int> = []
    private var links: [Int: (link: MediaLink, until: Date)] = [:]
    private var asking = false
    /// A link with less than this left is not begun with.
    private static let spare: TimeInterval = 300

    init(_ started: MediaUploadResult, total: Int64, request: @escaping EncryptedMedia.Request) throws {
        guard let size = started.part_size, size > 0, let count = started.part_count, count > 0, Int64(count) == (total + size - 1) / size else {
            throw ChatError.server(code: 502, message: Strings.Media.badUploadResponse)
        }
        id = started.upload_id; self.total = total; partSize = size; self.count = count; self.request = request
        links = Self.links(of: started)
    }

    private static func links(of answer: MediaUploadResult) -> [Int: (link: MediaLink, until: Date)] {
        let until = Date().addingTimeInterval(max(spare / 5, (answer.expires_in ?? 3600) - spare))
        return Dictionary((answer.parts ?? []).map { ($0.number, ($0.link, until)) }, uniquingKeysWith: { a, _ in a })
    }

    nonisolated func range(_ number: Int) -> Range<Int64> {
        let start = Int64(number - 1) * partSize
        return start..<min(total, start + partSize)
    }
    var missing: [Int] { (1...count).filter { !received.contains($0) } }
    var receivedBytes: Int64 { received.reduce(0) { $0 + Int64(range($1).count) } }

    /// Asks which parts the storage has; one of another size than it should be counts as missing.
    func askReceived() async throws {
        let answer = try await status([])
        received = Set((answer.received ?? []).filter { (1...count).contains($0.number) && ($0.size ?? 0) == Int64(range($0.number).count) }.map(\.number))
    }

    func link(_ number: Int, anew: Bool = false) async throws -> MediaLink {
        if !anew, let known = links[number], known.until > Date() { return known.link }
        // Many parts begin at once with the app away (EncryptedMedia.partsWhileAway): one asks for all of them.
        while asking {
            try await Task.sleep(nanoseconds: 20_000_000)
            if !anew, let known = links[number], known.until > Date() { return known.link }
        }
        asking = true
        defer { asking = false }
        // Those that have none yet, 64 at a time: the parts of one go do not ask in their order. Else this one and those after it.
        let without = Array((1...count).lazy.filter { !self.received.contains($0) && self.links[$0] == nil }.prefix(64))
        let numbers = without.contains(number) ? without : Array((number...count).lazy.filter { !self.received.contains($0) || $0 == number }.prefix(64))
        for (number, link) in Self.links(of: try await status(numbers)) { links[number] = link }
        guard let link = links[number]?.link else { throw ChatError.server(code: 502, message: Strings.Media.badUploadResponse) }
        return link
    }

    private func status(_ numbers: [Int]) async throws -> MediaUploadResult {
        try JSONDecoder().decode(MediaUploadResult.self, from: try await request("media_upload_status", ["upload_id": id, "numbers": numbers]))
    }
}

/// The bytes of the parts on their way, as one share of the file, told a few times a second.
final class PartShares: @unchecked Sendable {
    private let lock = NSLock()
    private let total: Int64
    private let report: UploadProgress
    private var done: Int64
    private var flying: [Int: Int64] = [:]
    private var told = Date.distantPast

    init(total: Int64, done: Int64, report: @escaping UploadProgress) { self.total = max(1, total); self.done = done; self.report = report }

    func begin() { if done > 0 { tell(always: true) {} } }
    func moved(_ part: Int, _ bytes: Int64) { tell(always: false) { flying[part] = bytes } }
    func finished(_ part: Int, _ bytes: Int64) { tell(always: true) { flying[part] = nil; done += bytes } }

    private func tell(always: Bool, _ change: () -> Void) {
        let share: Double? = lock.withLock {
            change()
            let now = Date()
            guard always || now.timeIntervalSince(told) >= 0.2 else { return nil }
            told = now
            return min(1, Double(done + flying.values.reduce(0, +)) / Double(total))
        }
        if let share { report(share) }
    }
}

/// The movement of one attempt to send, for its time limit (`ChatStore.deliver`): bytes that went put the limit off, an
/// attempt where nothing moves is given up. In the task's context, so the transfer tells it from wherever it runs.
final class TransferPulse: @unchecked Sendable {
    @TaskLocal static var current: TransferPulse?
    private let lock = NSLock()
    private var beats = 0
    private var brought = false
    func beat() { lock.withLock { beats += 1 } }
    /// The storage took a part in this attempt: the next one starts further on.
    func gain() { lock.withLock { brought = true } }
    var count: Int { lock.withLock { beats } }
    var gained: Bool { lock.withLock { brought } }
}
