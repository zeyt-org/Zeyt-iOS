import Foundation

/// A send that is seen in its chat and still being made ready, as the device keeps it from the tap on: the messages as they are
/// shown and, for each photo and video, what it is made of. The app closed meanwhile makes it anew at its next start. The queue
/// itself takes a message only once it is whole (`Outbox.put`); what has come there leaves the record.
struct PickedRecord: Codable, Sendable {
    /// So many starts in a row that did not get it ready: it is given up, or a video that brings the app down would do so for ever.
    static let limit = 4

    var id: UUID
    var messages: [PendingMessage]
    /// By the items' keys, as the app's own `PickedMedia` wrote it.
    var sources: [String: Data]
    var bigFiles: Bool
    var tries = 0

    /// For a protected chat: it is kept in the device's archive alone, without a copy of the original.
    var sealed: Bool { messages.contains { $0.sealed == true } }
    /// The items still in it, and what they are made of.
    var keys: Set<String> { Set(messages.flatMap { $0.album?.map(\.key) ?? [$0.key] }) }
    /// Only what `messages` still need.
    mutating func trim() { let keys = keys; sources = sources.filter { keys.contains($0.key) } }
}

/// What an item is made of, for the record.
public struct PickedItem: Sendable {
    let source: Data
    /// A file of the pick's own, gone with its folder: the record keeps a clone, which takes no room. nil for what can be
    /// asked of the photo library again.
    let original: URL?
    public init(source: Data, original: URL?) { self.source = source; self.original = original }
}

/// The app's side of a record: it reads the photo library and makes the files.
@MainActor public protocol PickedMedia: AnyObject {
    /// The item's picture, for its bubble, until what is sent is ready.
    func shown(_ key: String, _ source: Data, original: URL?) async -> AlbumItemDraft?
    /// The item made ready; a `ChatError` says why it could not be.
    func make(_ source: Data, original: URL?, big: Bool, turns: MakingTurns, progress: @escaping @Sendable (Double) -> Void) async throws -> AlbumItemDraft
}

/// A queue that keeps such records beside its messages.
protocol PickedKeeping: AnyObject {
    /// Writes the record, or what is left of it; `originals` are taken only the first time.
    func keepPicked(_ record: PickedRecord, originals: [String: URL]) throws
    func removePicked(_ id: UUID)
    /// All of them, with the clones of their originals.
    func picked() -> [(record: PickedRecord, originals: [String: URL])]
}

extension FileOutboxStorage: PickedKeeping {
    private static let prefix = "picked-"
    /// Whose records were erased as the account was left: a write queued a moment before must not bring them back.
    private static let gate = PickedGate()
    private func folder(_ id: UUID) -> URL { root.appendingPathComponent(Self.prefix + id.uuidString.lowercased(), isDirectory: true) }

    func keepPicked(_ record: PickedRecord, originals: [String: URL]) throws {
        try Self.gate.pass(root.path) {
            let files = FileManager.default, place = folder(record.id), body = try JSONEncoder().encode(record)
            let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
            if files.fileExists(atPath: place.path) {
                try body.write(to: place.appendingPathComponent("record.json"), options: options)
                for (key, file) in clones(in: place) where record.sources[key] == nil { try? files.removeItem(at: file) }
                return
            }
            try makeRoot()
            let staging = root.appendingPathComponent(".staging-" + place.lastPathComponent, isDirectory: true)
            try? files.removeItem(at: staging)
            do {
                try files.createDirectory(at: staging, withIntermediateDirectories: false)
                for (key, file) in originals where record.sources[key] != nil {
                    // One that could not be taken is said when it is wanted.
                    try? files.copyItem(at: file, to: staging.appendingPathComponent(key + (file.pathExtension.isEmpty ? "" : "." + file.pathExtension)))
                }
                try body.write(to: staging.appendingPathComponent("record.json"), options: options)
                try files.moveItem(at: staging, to: place)
            } catch { try? files.removeItem(at: staging); throw error }
        }
    }

    func removePicked(_ id: UUID) { try? FileManager.default.removeItem(at: folder(id)) }

    func picked() -> [(record: PickedRecord, originals: [String: URL])] {
        Self.gate.open(root.path)
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasPrefix(Self.prefix) }.sorted()
        return names.compactMap { name in
            let place = root.appendingPathComponent(name, isDirectory: true), file = place.appendingPathComponent("record.json")
            // There, but not to be read now (a phone not unlocked yet): it stays for the next start.
            guard let body = try? Data(contentsOf: file) else { return nil }
            guard let record = try? JSONDecoder().decode(PickedRecord.self, from: body), name == Self.prefix + record.id.uuidString.lowercased() else {
                try? FileManager.default.removeItem(at: place)
                countDamaged()
                return nil
            }
            return (record, clones(in: place))
        }
    }

    /// The account was left: what was picked goes with it.
    func erasePicked() {
        Self.gate.close(root.path) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix(Self.prefix) || name.hasPrefix(".staging-" + Self.prefix) {
                try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
            }
        }
    }

    private func clones(in place: URL) -> [String: URL] {
        var found: [String: URL] = [:]
        for file in (try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? [] where file.lastPathComponent != "record.json" {
            found[file.deletingPathExtension().lastPathComponent] = file
        }
        return found
    }
}

private final class PickedGate: @unchecked Sendable {
    private let lock = NSLock()
    private var closed: Set<String> = []
    func pass(_ root: String, _ work: () throws -> Void) throws { try lock.withLock { if !closed.contains(root) { try work() } } }
    func open(_ root: String) { lock.withLock { _ = closed.remove(root) } }
    func close(_ root: String, _ work: () -> Void) { lock.withLock { closed.insert(root); work() } }
}

extension SealedOutboxStorage: PickedKeeping {
    private var open: PickedKeeping? { plain as? PickedKeeping }
    func keepPicked(_ record: PickedRecord, originals: [String: URL]) throws {
        guard record.sealed else { try open?.keepPicked(record, originals: originals); return }
        // Its chat turned protected meanwhile: nothing of it stays in the open.
        open?.removePicked(record.id)
        guard let archive else { throw ChatError.server(code: 0, message: Strings.Outbox.saveFailed) }
        archive.keepPicked(record)
    }
    func removePicked(_ id: UUID) { open?.removePicked(id); archive?.removePicked(id) }
    func picked() -> [(record: PickedRecord, originals: [String: URL])] { (open?.picked() ?? []) + (archive?.picked() ?? []).map { ($0, [:]) } }
}

extension SealedArchive {
    private static let pickedNote = "picked"
    func keepPicked(_ record: PickedRecord) { changePicked { all in all.removeAll { $0.id == record.id }; all.append(record) } }
    func removePicked(_ id: UUID) { changePicked { $0.removeAll { $0.id == id } } }
    func picked() -> [PickedRecord] { note(Self.pickedNote).flatMap { try? JSONDecoder().decode([PickedRecord].self, from: $0) } ?? [] }
    private func changePicked(_ change: (inout [PickedRecord]) -> Void) {
        pickedLock.withLock {
            let before = picked()
            var all = before; change(&all)
            guard !(before.isEmpty && all.isEmpty) else { return }
            setNote(Self.pickedNote, all.isEmpty ? nil : try? JSONEncoder().encode(all))
        }
    }
}

extension Outbox {
    func keepPicked(_ record: PickedRecord, originals: [String: URL]) { try? (keeper as? PickedKeeping)?.keepPicked(record, originals: originals) }
    func removePicked(_ id: UUID) { (keeper as? PickedKeeping)?.removePicked(id) }
    func picked() -> [(record: PickedRecord, originals: [String: URL])] { (keeper as? PickedKeeping)?.picked() ?? [] }
}
