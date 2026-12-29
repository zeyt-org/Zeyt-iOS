import FileProvider
import Foundation
import UniformTypeIdentifiers

/// What this device put in the system's Trash (isomorph/crates/bridge/src/trash.rs). An item moved to the Trash is removed
/// on the server like any other: its removal stays in the storage's bin for 30 days and comes back under the same ids.
/// The Trash shows only what this device removed (as Dropbox and iCloud Drive do); the app's «Корзина» shows the whole
/// bin. Emptying the Trash only takes items out of it: nothing is erased before its time.
///
/// Kept in the extension's folder; the system knows these items in the working set with the Trash as their parent.
final class TrashList {
    static let shared = TrashList()

    struct Entry: Codable, Equatable {
        var id: String
        /// The folder it was in (the bridge's id), for «Вернуть».
        var parent: String
        var name: String
        var folder: Bool
        var size: UInt64?
        var at: Date
        /// Known once the server has taken the removal (the deletion may wait in the queue before).
        var seq: UInt64?
        /// When the server lets it go.
        var until: Date?
    }

    private struct Saved: Codable, Equatable {
        var entries: [String: Entry] = [:]
        /// No longer in the bin (past its time, or brought back and removed elsewhere): the working set reports them
        /// as deleted, once.
        var dropped: Set<String> = []
    }

    private let lock = NSLock()
    private var saved: Saved?
    private var checked = Date.distantPast

    private func file() -> URL? {
        (try? FilesShared.space()).map { URL(fileURLWithPath: $0).appendingPathComponent("trash.json") }
    }

    /// Under the lock.
    private func load() -> Saved {
        if let saved { return saved }
        let read = file().flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        saved = read
        return read
    }

    /// Under the lock.
    private func store(_ value: Saved) {
        saved = value
        guard let file = file(), let data = try? JSONEncoder().encode(value) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Written to the disk only when something changed: the system's every request and every news ask the list.
    private func change<T>(_ body: (inout Saved) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        let before = load()
        var value = before
        let out = body(&value)
        if value != before { store(value) }
        return out
    }

    private func look<T>(_ body: (Saved) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(load())
    }

    func entry(_ id: String) -> Entry? { look { $0.entries[id] } }
    func contains(_ id: String) -> Bool { entry(id) != nil }
    func all() -> [Entry] { look { Array($0.entries.values) } }

    /// The storage here was let go or erased (FileProviderExtension.letGo, erase): its file went with FilesShared.clear,
    /// and what was read of it goes from memory too, so this process never shows the earlier account's Trash.
    func forget() {
        lock.lock()
        defer { lock.unlock() }
        saved = nil
        checked = .distantPast
    }

    func put(_ entry: Entry) { change { $0.entries[entry.id] = entry; $0.dropped.remove(entry.id) } }

    /// Put back, emptied from the Trash, or back in the storage: the system knows already.
    func remove(_ id: String) { change { $0.entries[id] = nil } }

    func takeDropped() -> [String] {
        change { saved in
            defer { saved.dropped = [] }
            return Array(saved.dropped)
        }
    }

    /// Compares the list with the bins (at most every ten minutes unless `now`): a removal the server took gets its
    /// number and time; one past its time, or seen in the bin before and gone from it since, leaves the Trash; one back
    /// in the storage (brought back from the app) leaves it quietly, the working set shows it where it is.
    func refresh(_ drive: Drive, now: Bool = false) {
        let due: Bool = {
            lock.lock()
            defer { lock.unlock() }
            guard now || Date().timeIntervalSince(checked) > 600 else { return false }
            checked = Date()
            return true
        }()
        let entries = all()
        guard due, !entries.isEmpty, let found = try? drive.trashed(ids: entries.map(\.id)) else { return }
        let held = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let back = Set(entries.filter { held[$0.id] == nil && (try? drive.item(of: $0.id)) != nil }.map(\.id))
        change { saved in
            for entry in entries {
                guard var current = saved.entries[entry.id] else { continue }
                if let removal = held[entry.id] {
                    current.seq = removal.seq
                    current.until = Date(timeIntervalSince1970: TimeInterval(removal.until))
                    saved.entries[entry.id] = current
                } else if back.contains(entry.id) {
                    saved.entries[entry.id] = nil
                } else if current.seq != nil || (current.until ?? .distantFuture) < Date()
                            || Date().timeIntervalSince(current.at) > 86_400 {
                    // Taken by the server and gone since, or never taken in a day: not in the bin.
                    saved.entries[entry.id] = nil
                    saved.dropped.insert(entry.id)
                }
            }
        }
    }
}

/// An item of the Trash: what it was, under the id it had. Its content is not read here (it is in the bin, not on this
/// device); it can only be put back or emptied from the Trash.
final class TrashItem: NSObject, NSFileProviderItem {
    private let entry: TrashList.Entry
    private let parent: NSFileProviderItemIdentifier

    init(_ entry: TrashList.Entry, parent: NSFileProviderItemIdentifier = .trashContainer) {
        (self.entry, self.parent) = (entry, parent)
    }

    var itemIdentifier: NSFileProviderItemIdentifier { systemId(entry.id) }
    var parentItemIdentifier: NSFileProviderItemIdentifier { parent }
    var filename: String { entry.name }
    var contentType: UTType {
        entry.folder ? .folder : UTType(filenameExtension: (entry.name as NSString).pathExtension) ?? .data
    }
    var documentSize: NSNumber? { entry.size.map { NSNumber(value: $0) } }
    /// Readable so the system lets it be selected: the iPhone's «Недавно удаленные» restores only what it can select.
    var capabilities: NSFileProviderItemCapabilities {
        [.allowsReading, .allowsWriting, .allowsReparenting, .allowsRenaming, .allowsDeleting, .allowsTrashing]
    }
    var itemVersion: NSFileProviderItemVersion {
        NSFileProviderItemVersion(contentVersion: Data(("trash:" + entry.id).utf8),
                                  metadataVersion: Field.bytes(UInt64(entry.at.timeIntervalSince1970)) + Data(parent.rawValue.utf8))
    }
}

/// The Trash as a container: what this device put there. Its changes come with the working set's.
final class TrashEnumerator: NSObject, NSFileProviderEnumerator {
    /// The engine at each question (FileProviderExtension.enumerator): nothing once the storage is let go.
    private let drive: () -> Drive?
    private let queue: DispatchQueue
    private static let anchor = NSFileProviderSyncAnchor(Data("trash".utf8))

    init(drive: @escaping () -> Drive?, queue: DispatchQueue) {
        (self.drive, self.queue) = (drive, queue)
    }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        queue.async { [self] in
            guard let drive = drive() else {
                observer.finishEnumeratingWithError(NSFileProviderError(.serverUnreachable))
                return
            }
            TrashList.shared.refresh(drive, now: true)
            observer.didEnumerate(TrashList.shared.all().map { TrashItem($0) })
            observer.finishEnumerating(upTo: nil)
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        observer.finishEnumeratingChanges(upTo: Self.anchor, moreComing: false)
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        completionHandler(Self.anchor)
    }
}
