import Foundation

/// A queue that keeps the uploads of its files too, so that they go on after a break (KeptUpload).
protocol UploadKeeping: AnyObject {
    /// Where the upload of a queued file is kept (`slot`: "media", "photo", "album-<index>-media", "album-<index>-photo", or
    /// one of them with "-thumbnail"); nil where it is not. A protected chat's queue keeps those of big files alone.
    func keptUpload(_ item: PendingMessage, slot: String) -> KeptUpload?
}

public protocol OutboxStorage: AnyObject {
    func list() throws -> [PendingMessage]
    /// The keys of the stored messages, without reading their attachments.
    func keys() throws -> [String]
    func write(_ item: PendingMessage) throws
    func remove(key: String) throws
    /// The item as written: a big file named where the queue keeps it.
    func stored(_ item: PendingMessage) -> PendingMessage
    /// One stored message; nil when there is none, or nothing can be made of it.
    func item(key: String) throws -> PendingMessage?
    /// What a stored message is, without reading its attachments; nil when nothing can be told.
    func kind(key: String) throws -> OutboxKind?
    /// Takes a message nothing can be made of out of the queue.
    func setAside(key: String)
    /// How many `list` has set aside since it was last asked.
    func takeDamaged() -> Int
}

public extension OutboxStorage {
    func keys() throws -> [String] { try list().map(\.key) }
    func stored(_ item: PendingMessage) -> PendingMessage { item }
    func item(key: String) throws -> PendingMessage? { try list().first { $0.key == key } }
    func kind(key: String) throws -> OutboxKind? { try item(key: key)?.kind }
    func setAside(key: String) { try? remove(key: key) }
    func takeDamaged() -> Int { 0 }
}

public final class MemoryOutboxStorage: OutboxStorage {
    private var items: [String: PendingMessage] = [:]
    private var order: [String] = []
    public init() {}
    public func list() throws -> [PendingMessage] { order.compactMap { items[$0] } }
    public func write(_ item: PendingMessage) throws { if items[item.key] == nil { order.append(item.key) }; items[item.key] = item }
    public func remove(key: String) throws { items[key] = nil; order.removeAll { $0 == key } }
}

/// JavaScript's `encodeURIComponent`: the on-disk account directory must match what the TypeScript layer wrote.
public enum JSEncoding {
    static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
    public static func encodeURIComponent(_ value: String) -> String {
        var result = ""
        for scalar in value.unicodeScalars {
            if unreserved.contains(scalar) { result.unicodeScalars.append(scalar); continue }
            for byte in String(scalar).utf8 { result += String(format: "%%%02X", byte) }
        }
        return result
    }
}

/// Documents/chat-outbox-v1/account-<encodeURIComponent(account)>/<key>/{message.json, photo.txt, media.bin},
/// byte-for-byte the layout of src/chat/outboxStorage.ts so queued messages survive the migration in both directions.
/// An album keeps its items beside them as album-<index>.txt and album-<index>.bin.
public final class FileOutboxStorage: OutboxStorage, UploadKeeping {
    public let root: URL
    private let files = FileManager.default
    private var damaged = 0
    func countDamaged() { damaged += 1 }

    public static func root(account: String, documents: URL) -> URL {
        documents.appendingPathComponent("chat-outbox-v1", isDirectory: true).appendingPathComponent("account-" + JSEncoding.encodeURIComponent(account), isDirectory: true)
    }
    public init(account: String, documents: URL) throws {
        guard !account.isEmpty, account.count <= 200 else { throw ChatError.server(code: 0, message: Strings.Outbox.unknownAccount) }
        root = Self.root(account: account, documents: documents)
    }

    public func list() throws -> [PendingMessage] {
        var isDirectory: ObjCBool = false
        guard files.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { return [] }
        var result: [PendingMessage] = []
        for name in try files.contentsOfDirectory(atPath: root.path).sorted() {
            let entry = root.appendingPathComponent(name, isDirectory: true)
            guard files.fileExists(atPath: entry.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            // Only this app's interrupted, unpublished entries; calls are serialized per account.
            if name.hasPrefix(".staging-") { try? files.removeItem(at: entry); continue }
            guard ChatIDs.isUUID(name) else { continue }
            // One damaged entry is set aside: it hid all the others, which then never went, and kept its place among the five.
            do { result.append(try read(name, at: entry)) } catch is Damaged { setAside(key: name) }
        }
        return result
    }

    /// Read alone: a message sent again does not read what the others carry.
    public func item(key: String) throws -> PendingMessage? {
        let entry = root.appendingPathComponent(key, isDirectory: true)
        guard ChatIDs.isUUID(key), files.fileExists(atPath: entry.path) else { return nil }
        do { return try read(key, at: entry) } catch is Damaged { setAside(key: key); return nil }
    }

    public func kind(key: String) throws -> OutboxKind? {
        let manifest = root.appendingPathComponent(key, isDirectory: true).appendingPathComponent("message.json")
        guard ChatIDs.isUUID(key), size(of: manifest) <= OutboxLimits.manifestBytes else { return nil }
        return try JSONDecoder().decode(PendingMessage.self, from: Data(contentsOf: manifest)).kind
    }

    /// Nothing can be made of the entry: something of it is missing or is not what was written. A file that is there but cannot
    /// be read now (a phone not unlocked yet) is another error, and the entry stays.
    private struct Damaged: Error {}

    private func read(_ name: String, at entry: URL) throws -> PendingMessage {
        func bytes(_ file: URL, limit: Int) throws -> Data {
            guard size(of: file) <= limit else { throw Damaged() }
            return try Data(contentsOf: file)
        }
        func photo(_ draft: inout PhotoDraft?, _ file: String) throws {
            guard draft != nil else { return }
            guard let text = String(data: try bytes(entry.appendingPathComponent(file), limit: OutboxLimits.photoBase64Chars), encoding: .utf8) else { throw Damaged() }
            draft?.image = text
        }
        func media(_ draft: inout MediaDraft?, _ file: String) throws {
            guard draft != nil else { return }
            let file = entry.appendingPathComponent(file)
            if size(of: file) > OutboxLimits.mediaBytes {
                // A big file stays where it is (MediaDraft.file).
                guard Int64(size(of: file)) <= MediaFile.maxSize else { throw Damaged() }
                draft?.file = file
            } else { draft?.bytes = try bytes(file, limit: OutboxLimits.mediaBytes) }
        }
        let manifest = try bytes(entry.appendingPathComponent("message.json"), limit: OutboxLimits.manifestBytes)
        guard var item = try? JSONDecoder().decode(PendingMessage.self, from: manifest), item.key == name else { throw Damaged() }
        try photo(&item.photo, "photo.txt")
        try media(&item.media, "media.bin")
        if var album = item.album {
            guard album.count <= OutboxLimits.albumItems else { throw Damaged() }
            for index in album.indices {
                try photo(&album[index].photo, "album-\(index).txt")
                try media(&album[index].media, "album-\(index).bin")
            }
            item.album = album
        }
        return item
    }

    /// Kept beside the queue under another name until the next one takes its place: out of the count, still on the device.
    public func setAside(key: String) {
        damaged += 1
        for name in (try? files.contentsOfDirectory(atPath: root.path)) ?? [] where name.hasPrefix(".damaged-") { try? files.removeItem(at: root.appendingPathComponent(name)) }
        let entry = root.appendingPathComponent(key, isDirectory: true)
        if (try? files.moveItem(at: entry, to: root.appendingPathComponent(".damaged-" + key, isDirectory: true))) == nil { try? files.removeItem(at: entry) }
    }
    public func takeDamaged() -> Int { defer { damaged = 0 }; return damaged }

    /// The published entries by their directory names: a new message is queued without reading up to five attachments
    /// of 10 MB to count them. `list()` still reads and checks every entry when the queue is restored.
    public func keys() throws -> [String] {
        var isDirectory: ObjCBool = false
        guard files.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { return [] }
        return try files.contentsOfDirectory(atPath: root.path).sorted().filter { name in
            guard ChatIDs.isUUID(name) else { return false }
            var entry: ObjCBool = false
            return files.fileExists(atPath: root.appendingPathComponent(name, isDirectory: true).path, isDirectory: &entry) && entry.boolValue
        }
    }

    /// Queued messages and their attachments stay on this device, as the history cache does: not in iCloud backups.
    func makeRoot() throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var directory = root; try? directory.setResourceValues(values)
    }

    public func write(_ item: PendingMessage) throws {
        try makeRoot()
        let staging = root.appendingPathComponent(".staging-" + item.key, isDirectory: true)
        let final = root.appendingPathComponent(item.key, isDirectory: true)
        do {
            try files.createDirectory(at: staging, withIntermediateDirectories: false)
            if let photo = item.photo { try Data(photo.image.utf8).write(to: staging.appendingPathComponent("photo.txt")) }
            if let media = item.media { try place(media, at: staging.appendingPathComponent("media.bin")) }
            for (index, entry) in (item.album ?? []).enumerated() {
                if let photo = entry.photo { try Data(photo.image.utf8).write(to: staging.appendingPathComponent("album-\(index).txt")) }
                if let media = entry.media { try place(media, at: staging.appendingPathComponent("album-\(index).bin")) }
            }
            try JSONEncoder().encode(item).write(to: staging.appendingPathComponent("message.json"))
            // Publish a whole immutable entry at a new path; never replace an existing entry.
            guard !files.fileExists(atPath: final.path) else { throw ChatError.server(code: 0, message: Strings.Outbox.alreadySaved) }
            try files.moveItem(at: staging, to: final)
        } catch {
            try? files.removeItem(at: staging)
            throw error
        }
    }

    /// An attachment's bytes, or its big file: taken from the picker's drafts (a rename, not a copy of 2 GiB), copied
    /// from anywhere else.
    private func place(_ media: MediaDraft, at destination: URL) throws {
        guard let file = media.file else { try media.bytes.write(to: destination); return }
        if file.deletingLastPathComponent().standardizedFileURL.path == MediaDraft.drafts.standardizedFileURL.path {
            try files.moveItem(at: file, to: destination)
        } else {
            try files.copyItem(at: file, to: destination)
        }
    }

    public func stored(_ item: PendingMessage) -> PendingMessage {
        var copy = item
        let entry = root.appendingPathComponent(item.key, isDirectory: true)
        if copy.media?.file != nil { copy.media?.file = entry.appendingPathComponent("media.bin") }
        for index in (copy.album ?? []).indices where copy.album?[index].media?.file != nil {
            copy.album?[index].media?.file = entry.appendingPathComponent("album-\(index).bin")
        }
        return copy
    }

    public func remove(key: String) throws {
        let entry = root.appendingPathComponent(key, isDirectory: true)
        if files.fileExists(atPath: entry.path) { try files.removeItem(at: entry) }
    }

    func keptUpload(_ item: PendingMessage, slot: String) -> KeptUpload? {
        let folder = root.appendingPathComponent(item.key, isDirectory: true)
        guard ChatIDs.isUUID(item.key), files.fileExists(atPath: folder.appendingPathComponent("message.json").path) else { return nil }
        return FileKeptUpload(folder: folder, slot: slot)
    }

    public func removeAll() throws { erasePicked(); if files.fileExists(atPath: root.path) { try files.removeItem(at: root) } }

    private func size(of file: URL) -> Int {
        ((try? files.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? Int.max
    }
}
