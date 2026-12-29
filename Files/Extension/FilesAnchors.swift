import CryptoKit
import FileProvider
import Foundation

/// The system keeps a sync anchor of at most 500 bytes: FileProvider asserts it and the extension dies
/// (-[FPXObserver verifyVendorToken:], «page and sync anchor length shouldn't exceed 500 bytes!»). The drive's anchor is
/// JSON with every share's state, its mount and its marks of Docs, so a few shares take it past that. One that fits goes
/// to the system as it is; a longer one is kept in the space under its SHA-256 and the system gets that name. The newest
/// `kept` stay: an older name the system brings back is answered with «anchor expired», and it enumerates again.
enum Anchors {
    static let limit = 500
    static let kept = 64
    private static let prefix = Data("zeyt-anchor:".utf8)
    private static let lock = NSLock()

    static func folder() -> URL? {
        guard let space = try? FilesShared.space() else { return nil }
        return URL(fileURLWithPath: space).appendingPathComponent("anchors", isDirectory: true)
    }

    static func short(_ full: Data) -> NSFileProviderSyncAnchor {
        guard full.count > limit, !full.starts(with: prefix), let folder = folder() else { return NSFileProviderSyncAnchor(full) }
        let name = SHA256.hash(data: full).map { String(format: "%02x", $0) }.joined()
        lock.lock(); defer { lock.unlock() }
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        if fm.fileExists(atPath: file.path) {
            // Kept again: the newest stay.
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        } else {
            try? full.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        let files = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (old, _) in files.dropFirst(kept) where old != file { try? fm.removeItem(at: old) }
        return NSFileProviderSyncAnchor(prefix + Data(name.utf8))
    }

    /// The drive's anchor behind what the system gave; nil when its name is no longer kept.
    static func full(_ anchor: NSFileProviderSyncAnchor) -> Data? {
        let given = anchor.rawValue
        guard given.starts(with: prefix) else { return given }
        let name = String(decoding: given.dropFirst(prefix.count), as: UTF8.self)
        guard name.count == 64, name.allSatisfy(\.isHexDigit), let folder = folder() else { return nil }
        lock.lock(); defer { lock.unlock() }
        return try? Data(contentsOf: folder.appendingPathComponent(name))
    }
}
