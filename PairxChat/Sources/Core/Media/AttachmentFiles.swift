import Foundation
import CryptoKit

/// Where chat media downloaded to the phone are kept (the app's MediaCache, AttachmentStore and their callers):
/// `<root>/<account hash>/<kind>/<attachment hash>/<file name>`, one folder per attachment so the file keeps its own
/// name, one folder per kind so «Хранилище» can tell what takes the room. Past the limit the attachments opened longest
/// ago go first, whatever their kind.
public struct AttachmentFiles: Sendable {
    /// What a kept attachment is, as «Хранилище» lists them.
    public enum Kind: String, CaseIterable, Sendable {
        case photos, videos, files, voice, circles
    }

    public let root: URL
    public init(root: URL) { self.root = root }

    /// The attachment's folder name: a hash of what identifies it — the server file's path and the query that picks a
    /// version of it (a preview), without the account query its address carries — so it never shows as an address.
    public static func key(_ identity: String) -> String { hash(identity) }
    /// What identifies an attachment by its address: a local file by its path, a server file by its path and its query
    /// without `pairx_session` (the account, which already names the folder).
    public static func identity(of url: URL) -> String {
        if url.isFileURL { return url.standardizedFileURL.path }
        let items = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .filter { $0.name != "pairx_session" }
            .sorted { $0.name < $1.name }
            .map { "\($0.name)=\($0.value ?? "")" }
        return items.isEmpty ? url.path : url.path + "?" + items.joined(separator: "&")
    }
    private static func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// A name that stays inside its folder: no path, no hidden or empty name.
    public static func safeName(_ name: String) -> String {
        // The text after the last slash, not URL's idea of it: an empty name or ".." would name the current or the
        // parent folder.
        let last = name.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        return last.isEmpty || last.hasPrefix(".") ? "file" : last
    }

    public func folder(account: String) -> URL { root.appendingPathComponent(Self.hash("account:" + account), isDirectory: true) }
    public func folder(account: String, kind: Kind) -> URL { folder(account: account).appendingPathComponent(kind.rawValue, isDirectory: true) }
    public func folder(account: String, kind: Kind, key: String) -> URL { folder(account: account, kind: kind).appendingPathComponent(key, isDirectory: true) }

    /// The kept file, whatever kind it was kept as.
    public func localFile(account: String, key: String) -> URL? {
        for kind in Kind.allCases {
            let folder = folder(account: account, kind: kind, key: key)
            if let name = try? FileManager.default.contentsOfDirectory(atPath: folder.path).first(where: { !$0.hasPrefix(".") }) {
                return folder.appendingPathComponent(name)
            }
        }
        return nil
    }

    /// Moves a finished download in, replacing an older copy, and marks it as just opened.
    @discardableResult
    public func store(_ temporary: URL, account: String, kind: Kind, key: String, name: String) throws -> URL {
        let manager = FileManager.default
        let file = try prepare(account: account, kind: kind, key: key, name: name)
        try manager.moveItem(at: temporary, to: file)
        finish(file)
        return file
    }

    /// Writes downloaded bytes in (a photo, a voice message), replacing an older copy.
    @discardableResult
    public func store(_ data: Data, account: String, kind: Kind, key: String, name: String) throws -> URL {
        let file = try prepare(account: account, kind: kind, key: key, name: name)
        try data.write(to: file, options: .atomic)
        finish(file)
        return file
    }

    private func prepare(account: String, kind: Kind, key: String, name: String) throws -> URL {
        let manager = FileManager.default
        // One copy whatever kind it was kept as before.
        for other in Kind.allCases { try? manager.removeItem(at: folder(account: account, kind: other, key: key)) }
        let folder = folder(account: account, kind: kind, key: key)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(Self.safeName(name))
    }
    private func finish(_ file: URL) {
        #if os(iOS)
        try? (file as NSURL).setResourceValue(URLFileProtection.completeUntilFirstUserAuthentication, forKey: .fileProtectionKey)
        #endif
        touch(file)
    }

    /// Marks a file as just opened, so the trim keeps it longest.
    public func touch(_ file: URL, at date: Date = Date()) {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }

    private struct Entry { let folder: URL; let kind: Kind; let size: Int64; let date: Date }
    private func entries(account: String, kinds: [Kind] = Kind.allCases) -> [Entry] {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        return kinds.flatMap { kind -> [Entry] in
            guard let folders = try? manager.contentsOfDirectory(at: folder(account: account, kind: kind), includingPropertiesForKeys: nil) else { return [] }
            return folders.compactMap { folder in
                guard let file = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys).first(where: { !$0.lastPathComponent.hasPrefix(".") }),
                      let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
                return Entry(folder: folder, kind: kind, size: Int64(values.fileSize ?? 0), date: values.contentModificationDate ?? .distantPast)
            }
        }
    }

    /// How much each kind takes for an account.
    public func usage(account: String) -> [Kind: Int64] {
        var sizes = Dictionary(uniqueKeysWithValues: Kind.allCases.map { ($0, Int64(0)) })
        for entry in entries(account: account) { sizes[entry.kind, default: 0] += entry.size }
        return sizes
    }

    /// Keeps the account's media at `limit` bytes or less, removing the attachments opened longest ago; a limit of 0
    /// or less keeps everything. The newest stays even when it alone is over the limit: it has just been downloaded to be
    /// opened. Returns how many attachments went.
    @discardableResult
    public func trim(account: String, limit: Int64) -> Int {
        guard limit > 0 else { return 0 }
        var all = entries(account: account)
        var total = all.reduce(0) { $0 + $1.size }
        guard total > limit else { return 0 }
        all.sort { $0.date < $1.date }
        var removed = 0
        for entry in all.dropLast() where total > limit {
            try? FileManager.default.removeItem(at: entry.folder)
            total -= entry.size
            removed += 1
        }
        return removed
    }

    /// Removes the attachments not opened since `cutoff` («Хранить медиа»: three days, a week, a month). Returns how
    /// many went.
    @discardableResult
    public func trim(account: String, olderThan cutoff: Date) -> Int {
        var removed = 0
        for entry in entries(account: account) where entry.date < cutoff {
            try? FileManager.default.removeItem(at: entry.folder)
            removed += 1
        }
        return removed
    }

    /// Removes what is in the account's folder but not under a kind (the layout of a build before the kinds): nothing
    /// would ever find, count or trim it. Returns how many items went.
    @discardableResult
    public func tidy(account: String) -> Int {
        let manager = FileManager.default
        let kinds = Set(Kind.allCases.map(\.rawValue))
        let items = (try? manager.contentsOfDirectory(atPath: folder(account: account).path)) ?? []
        var removed = 0
        for item in items where !kinds.contains(item) && !item.hasPrefix(".") {
            try? manager.removeItem(at: folder(account: account).appendingPathComponent(item))
            removed += 1
        }
        return removed
    }

    /// Everything of a kind kept for an account («Хранилище» → «Очистить»).
    public func erase(account: String, kind: Kind) {
        try? FileManager.default.removeItem(at: folder(account: account, kind: kind))
    }

    /// Everything kept for an account (it signed out, or «Очистить весь кэш»).
    public func erase(account: String) {
        try? FileManager.default.removeItem(at: folder(account: account))
    }
}

// MARK: - Kept by message (the Mac's store)

extension AttachmentFiles {
    /// Where a message's attachment is kept when there is no address to go by: the storage object, the server's media id or
    /// the photo's; `preview`: a video's poster.
    public static func key(object: String, preview: Bool) -> String { key((preview ? "poster:" : "attachment:") + object) }

    /// What was just sent is kept as if it had been fetched: opened, it is here already. A video's poster counts with the
    /// rest of the pictures. The file given is gone either way.
    @discardableResult
    public func keep(_ media: SentMedia, account: String) -> URL? {
        defer { try? FileManager.default.removeItem(at: media.file) }
        guard !account.isEmpty else { return nil }
        let name = media.preview ? "poster.jpg" : media.name ?? Self.plainNames[media.kind] ?? "file"
        return try? store(media.file, account: account, kind: media.kind, key: Self.key(object: media.object, preview: media.preview), name: name)
    }
    /// The message was refused: nobody will open these.
    public func drop(_ objects: [String], account: String) {
        for object in objects {
            for preview in [false, true] {
                for kind in Kind.allCases { try? FileManager.default.removeItem(at: folder(account: account, kind: kind, key: Self.key(object: object, preview: preview))) }
            }
        }
    }
    /// The kind is told by the name when the file is opened or played.
    private static let plainNames: [Kind: String] = [.photos: "photo.jpg", .videos: "video.mp4", .circles: "video.mp4", .voice: "voice.m4a"]
}
