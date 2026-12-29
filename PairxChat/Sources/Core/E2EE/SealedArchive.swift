import Foundation
import ZeytCrypto

/// What this device keeps of its protected chats: the messages it has
/// opened, the messages that wait to be sent and the words the search runs on. All of it lives in libzeyt's vault — one
/// SQLCipher file opened by the device's storage key from the Keychain — and the queue's attachments beside it, each
/// encrypted as a file of the media storage is, its key in the vault. Nothing here is written in the clear.
///
/// Every call reads or writes the disk: the store makes them off the main thread.
public final class SealedArchive: @unchecked Sendable {
    private let vault: any VaultProtocol
    /// The queue's attachments, encrypted: <key>/<slot>.
    private let attachments: URL
    private let files = FileManager.default
    private let lock = NSLock()
    /// One change at a time of what a queued message's record says of its uploads.
    private let marks = NSLock()
    /// One change at a time of the sends being made ready (`keepPicked`).
    let pickedLock = NSLock()
    private var damaged = 0
    func takeDamaged() -> Int { lock.withLock { defer { damaged = 0 }; return damaged } }

    init(vault: any VaultProtocol, attachments: URL) { self.vault = vault; self.attachments = attachments }

    /// The archive in `folder` (the device's own, beside its keys' database). A file another key wrote — the device's
    /// keys were made anew — can be read by nobody: it is removed and the archive starts empty, the server gives the
    /// history again. A damaged one is set aside, and the archive starts empty as well: without it nothing could be sent
    /// into the protected chats. nil when the disk refuses: a file that cannot be read now stays.
    public static func open(folder: URL, key: Data) -> SealedArchive? {
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        let aside = folder.appendingPathComponent("vault-damaged", isDirectory: true)
        if let since = (try? files.attributesOfItem(atPath: aside.path))?[.modificationDate] as? Date, Date().timeIntervalSince(since) > damagedKept {
            try? files.removeItem(at: aside)
        }
        let file = folder.appendingPathComponent("vault.db")
        let attachments = folder.appendingPathComponent("vault-queue", isDirectory: true)
        do {
            return SealedArchive(vault: try whole(file, key), attachments: attachments)
        } catch VaultError.Damaged {
            return setting.withLock { () -> SealedArchive? in
                // Whoever opened it at the same time may have begun the new one already.
                if let vault = try? whole(file, key) { return SealedArchive(vault: vault, attachments: attachments) }
                do {
                    try? files.removeItem(at: aside)
                    try files.createDirectory(at: aside, withIntermediateDirectories: true)
                    // The database goes last: what is left of it alone would still be damaged, and not taken for a new one's.
                    for name in ["vault.db-wal", "vault.db-shm", "vault-queue"] {
                        try? files.moveItem(at: folder.appendingPathComponent(name), to: aside.appendingPathComponent(name))
                    }
                    try files.moveItem(at: file, to: aside.appendingPathComponent("vault.db"))
                    return SealedArchive(vault: try Vault.open(path: file.path, key: key), attachments: attachments)
                } catch { return nil }
            }
        } catch VaultError.WrongKey {
            for suffix in ["", "-wal", "-shm"] { try? files.removeItem(atPath: file.path + suffix) }
            try? files.removeItem(at: attachments)
            guard let vault = try? Vault.open(path: file.path, key: key) else { return nil }
            return SealedArchive(vault: vault, attachments: attachments)
        } catch {
            return nil
        }
    }

    /// How long a damaged archive is kept: it holds messages the person may have deleted since.
    static let damagedKept: TimeInterval = 7 * 86_400
    /// One at a time sets a damaged archive aside.
    private static let setting = NSLock()
    /// The vault, if its queue can be read too: nothing is sent without it. Another failure of the queue says nothing of the
    /// file.
    private static func whole(_ file: URL, _ key: Data) throws -> Vault {
        let vault = try Vault.open(path: file.path, key: key)
        do { _ = try vault.pending() } catch VaultError.Damaged(let reason) { throw VaultError.Damaged(reason: reason) } catch {}
        return vault
    }

    // MARK: Messages

    /// A message as the server gave it, and what its block said.
    private struct Kept: Codable {
        var message: Message
        var content: Data
    }

    /// A message with what it says laid over it, as the screens read it.
    public struct Opened: Equatable, Sendable {
        public var message: Message
        public var content: SealedContent
    }

    /// What a kept message is, for the lists of the chat's profile («Медиа», «Файлы», «Голосовые», «Ссылки»), as the
    /// server sorts the messages of an open chat: bits of the vault's `tags`.
    public enum Kind {
        public static let media: UInt32 = 1, files: UInt32 = 2, voice: UInt32 = 4, links: UInt32 = 8
        public static func of(_ category: MediaCategory) -> UInt32? {
            switch category {
            case .media: return media
            case .files: return files
            case .voice: return voice
            case .links: return links
            // Apps are not sent into protected chats.
            case .apps: return nil
            }
        }
    }

    static func tags(_ content: SealedContent) -> UInt32 {
        var tags: UInt32 = 0
        for file in content.files where file.valid {
            if file.isPhoto { tags |= Kind.media }
            else if file.kind == "video" { tags |= file.round == true ? Kind.voice : Kind.media }
            else if file.kind == "voice" { tags |= Kind.voice }
            else { tags |= Kind.files }
        }
        if content.sticker == nil, content.entities.contains(where: { $0.type == "text_link" || $0.type == "url" }) || LinkPreview.firstLink(in: content.text) != nil { tags |= Kind.links }
        return tags
    }

    /// The kept messages of a chat that are of `kind`, before `before` (or the newest), the newest first.
    public func tagged(conversation: String, kind: UInt32, before: String? = nil, limit: Int = 60) -> [Opened] {
        guard let chat = Int64(conversation), let bodies = try? vault.tagged(conversation: chat, mask: kind, before: before.flatMap(Int64.init), limit: UInt32(max(1, limit))) else { return [] }
        return bodies.compactMap(Self.opened)
    }

    /// The oldest message of the chat this device keeps.
    public func oldest(conversation: String) -> String? {
        guard let chat = Int64(conversation), let id = try? vault.oldest(conversation: chat) else { return nil }
        return String(id)
    }

    private static func words(_ content: SealedContent) -> String {
        ([content.text] + content.files.compactMap(\.name) + [content.linkPreview?.title ?? ""]).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func opened(_ body: Data) -> Opened? {
        guard let kept = try? JSONDecoder().decode(Kept.self, from: body), let content = try? SealedContent(decoding: kept.content) else { return nil }
        var message = kept.message
        content.apply(to: &message)
        message.sealedState = .opened
        return Opened(message: message, content: content)
    }

    /// Keeps an opened message; one kept before by this id is replaced (an edit).
    public func keep(_ message: Message, content: SealedContent) throws {
        guard let chat = Int64(message.conversation_id), let id = Int64(message.id), message.sealed != nil else { return }
        // As the server gave it: the block stays, the words are only in `content`.
        var bare = message
        bare.text = ""; bare.entities = nil; bare.mentions = nil; bare.sealedState = nil; bare.reactions = nil
        let body = try JSONEncoder().encode(Kept(message: bare, content: try content.encoded()))
        try vault.put(conversation: chat, records: [VaultRecord(id: id, sort: id, body: body, text: Self.words(content), tags: Self.tags(content))])
    }

    /// What the block `entry` of a kept message said, if this device has opened it before.
    public func content(conversation: String, id: String, entry: String, sender: String) -> SealedContent? {
        // Kept for the sender it was checked for: the same message given as another person's is not this one.
        guard let chat = Int64(conversation), let id = Int64(id), let body = try? vault.get(conversation: chat, id: id),
              let kept = try? JSONDecoder().decode(Kept.self, from: body), kept.message.sealed?.entry_id == entry, kept.message.sender_id == sender else { return nil }
        return try? SealedContent(decoding: kept.content)
    }

    /// What this device last read of the message, whichever block said it.
    public func lastRead(conversation: String, id: String, sender: String) -> SealedContent? {
        guard let chat = Int64(conversation), let id = Int64(id), let body = try? vault.get(conversation: chat, id: id),
              let kept = try? JSONDecoder().decode(Kept.self, from: body), kept.message.sender_id == sender else { return nil }
        return try? SealedContent(decoding: kept.content)
    }

    /// The kept messages of a chat before `before` (or its newest), oldest first.
    public func page(conversation: String, before: String? = nil, limit: Int = 50) -> [Opened] {
        guard let chat = Int64(conversation), let bodies = try? vault.page(conversation: chat, before: before.flatMap(Int64.init), limit: UInt32(max(1, limit))) else { return [] }
        return bodies.reversed().compactMap(Self.opened)
    }

    /// The kept messages that hold every word of `query`, the newest first; in one chat or in all the protected ones.
    public func search(_ query: String, conversation: String? = nil, limit: Int = 50, offset: Int = 0) -> [Opened] {
        let hits = (try? vault.search(query: query, conversation: conversation.flatMap(Int64.init), limit: UInt32(max(1, limit)), offset: UInt32(max(0, offset)))) ?? []
        return hits.compactMap { Self.opened($0.body) }
    }

    public func forget(conversation: String, ids: [String]) {
        guard let chat = Int64(conversation) else { return }
        try? vault.remove(conversation: chat, ids: ids.compactMap(Int64.init))
    }

    public func forget(conversation: String) {
        guard let chat = Int64(conversation) else { return }
        try? vault.removeConversation(conversation: chat)
    }

    public func count(conversation: String) -> Int {
        guard let chat = Int64(conversation) else { return 0 }
        return Int((try? vault.count(conversation: chat)) ?? 0)
    }

    // MARK: The queue

    /// An attachment of a queued message as its file is kept: encrypted, with what opens it.
    private struct Slot: Codable {
        var key: Data
        var sha256: Data
        var size: UInt64
        /// A big file, given back as a file (`MediaDraft.file`), not as bytes.
        var asFile: Bool
    }

    private struct Queued: Codable {
        var item: PendingMessage
        var slots: [String: Slot]
        /// The storage's uploads of the big ones, by slot; absent from older queues.
        var uploads: [String: Mark]?
    }
    /// What an upload goes on by, besides the slot's own key and hash. `sent`: of a ciphertext of its own (`ArchiveKeptUpload`).
    private struct Mark: Codable {
        var request: String
        var upload: String?
        var sent: Slot?
    }

    /// The upload of a big file queued into a protected chat. The queue's encrypted copy is what goes up: the same format,
    /// under a key of its own, so nothing is encrypted twice; its record stays in the vault. A video is not sent as it was
    /// picked (MediaSending.video takes the place it was filmed at out of it): what goes of it is encrypted beside the
    /// queue's copy (`own`).
    private struct ArchiveKeptUpload: KeptUpload, @unchecked Sendable {
        let archive: SealedArchive
        let key: String
        let slot: String
        let own: Bool
        var sealed: URL { archive.entry(key).appendingPathComponent(own ? slot + "-sent" : slot) }
        var replaceable: Bool { own }
        func read() -> UploadRecord? { archive.record(key, slot, own: own, sealed: sealed) }
        func write(_ record: UploadRecord) { archive.mark(key, slot, record, own: own) }
    }
    func keptUpload(_ item: PendingMessage, slot: String) -> KeptUpload? {
        let album = (item.album ?? []).indices.first { slot == "album-\($0)-media" }.flatMap { item.album?[$0].media }
        guard let media = slot == "media" ? item.media : album else { return nil }
        return ArchiveKeptUpload(archive: self, key: item.key, slot: slot, own: media.kind == .video || media.kind == .videoCircle)
    }

    private func queuedBody(_ key: String) -> Queued? {
        ((try? vault.pending()) ?? []).lazy.compactMap { try? JSONDecoder().decode(Queued.self, from: $0) }.first { $0.item.key == key }
    }
    private func record(_ key: String, _ name: String, own: Bool, sealed: URL) -> UploadRecord? {
        guard let queued = queuedBody(key), let total = EncryptedMedia.byteCount(sealed) else { return nil }
        let mark = queued.uploads?[name]
        guard let slot = own ? mark?.sent : queued.slots[name], slot.asFile else { return nil }
        return UploadRecord(request: mark?.request ?? UUID().uuidString.lowercased(), upload: mark?.upload, key: slot.key, sha256: slot.sha256, size: Int64(slot.size), total: total)
    }
    private func mark(_ key: String, _ name: String, _ record: UploadRecord, own: Bool) {
        marks.withLock {
            guard var queued = queuedBody(key) else { return }
            let sent = own ? Slot(key: record.key, sha256: record.sha256, size: UInt64(record.size), asFile: true) : nil
            queued.uploads = (queued.uploads ?? [:]).merging([name: Mark(request: record.request, upload: record.upload, sent: sent)]) { $1 }
            if let body = try? JSONEncoder().encode(queued) { try? vault.putPending(key: key, body: body) }
        }
    }

    private func entry(_ key: String) -> URL { attachments.appendingPathComponent(key, isDirectory: true) }
    /// Where a big file of a queued message is opened for its upload: the picker's own place for such files.
    private func working(_ key: String, _ slot: String) -> URL { MediaDraft.drafts.appendingPathComponent("sealed-\(key)-\(slot).bin") }

    private func seal(_ source: URL, key: String, slot: String, asFile: Bool) throws -> Slot {
        let sealed = try mediaEncryptFile(source: source.path, destination: entry(key).appendingPathComponent(slot).path)
        return Slot(key: sealed.key, sha256: sealed.sha256, size: sealed.size, asFile: asFile)
    }

    private func seal(_ bytes: Data, key: String, slot: String) throws -> Slot {
        // The media format encrypts file to file: the bytes pass through a file of this folder that lives for the call.
        // It is opened again after it is written: with «unless open» that is refused while the screen is locked, and a photo
        // or a voice message sent as the phone was put away was not queued.
        let plain = entry(key).appendingPathComponent(".plain-" + slot)
        defer { try? files.removeItem(at: plain) }
        try bytes.write(to: plain, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return try seal(plain, key: key, slot: slot, asFile: false)
    }

    private func unseal(_ slot: Slot, key: String, name: String, to destination: URL) throws {
        try? files.removeItem(at: destination)
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try mediaDecryptFile(key: slot.key, sha256: slot.sha256, size: slot.size, source: entry(key).appendingPathComponent(name).path, destination: destination.path)
    }

    private func bytes(_ slot: Slot, key: String, name: String) throws -> Data {
        let plain = entry(key).appendingPathComponent(".plain-" + name)
        defer { try? files.removeItem(at: plain) }
        try unseal(slot, key: key, name: name, to: plain)
        return try Data(contentsOf: plain)
    }

    private func seal(photo: PhotoDraft?, media: MediaDraft?, key: String, prefix: String, into slots: inout [String: Slot]) throws {
        if let photo { slots[prefix + "photo"] = try seal(Data(photo.image.utf8), key: key, slot: prefix + "photo") }
        guard let media else { return }
        if let file = media.file {
            slots[prefix + "media"] = try seal(file, key: key, slot: prefix + "media", asFile: true)
            // The file is the queue's now, under the name `stored` gives; the picker's copy does not stay behind.
            let kept = working(key, prefix + "media")
            if file.standardizedFileURL != kept.standardizedFileURL {
                try? files.removeItem(at: kept)
                try files.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
                if file.deletingLastPathComponent().standardizedFileURL.path == MediaDraft.drafts.standardizedFileURL.path { try files.moveItem(at: file, to: kept) }
                else { try files.copyItem(at: file, to: kept) }
            }
        } else {
            slots[prefix + "media"] = try seal(media.bytes, key: key, slot: prefix + "media")
        }
    }

    private func restore(photo: inout PhotoDraft?, media: inout MediaDraft?, key: String, prefix: String, slots: [String: Slot]) throws {
        if photo != nil {
            guard let slot = slots[prefix + "photo"], let text = String(data: try bytes(slot, key: key, name: prefix + "photo"), encoding: .utf8) else {
                throw ChatError.server(code: 0, message: Strings.Outbox.queuePhotoDamaged)
            }
            photo?.image = text
        }
        if media != nil {
            guard let slot = slots[prefix + "media"] else { throw ChatError.server(code: 0, message: Strings.Outbox.attachmentDamaged) }
            if slot.asFile {
                let kept = working(key, prefix + "media")
                // The system clears temporary files as it likes: the queue's own copy opens it again.
                if !files.fileExists(atPath: kept.path) { try unseal(slot, key: key, name: prefix + "media", to: kept) }
                media?.file = kept
            } else {
                media?.bytes = try bytes(slot, key: key, name: prefix + "media")
            }
        }
    }

    /// Queues a message: its words and descriptions into the vault, its attachments encrypted beside it.
    public func queue(_ item: PendingMessage) throws {
        let folder = entry(item.key)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var root = attachments; try? root.setResourceValues(values)
        do {
            var slots: [String: Slot] = [:]
            try seal(photo: item.photo, media: item.media, key: item.key, prefix: "", into: &slots)
            for (index, part) in (item.album ?? []).enumerated() {
                try seal(photo: part.photo, media: part.media, key: item.key, prefix: "album-\(index)-", into: &slots)
            }
            try vault.putPending(key: item.key, body: try JSONEncoder().encode(Queued(item: item, slots: slots)))
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }

    public func queuedKeys() throws -> [String] {
        try vault.pending().compactMap { (try? JSONDecoder().decode(Queued.self, from: $0))?.item.key }
    }

    func queuedKind(_ key: String) -> OutboxKind? { queuedBody(key)?.item.kind }

    /// The queued messages, in the order they were written, with their attachments opened.
    public func queued() throws -> [PendingMessage] { try queued(only: nil) }
    public func queuedItem(_ key: String) throws -> PendingMessage? { try queued(only: key).first }
    private func queued(only key: String?) throws -> [PendingMessage] {
        try vault.pending().compactMap { body in
            // One nothing can be made of does not hold back the others: unreadable, or its attachment is gone.
            guard let queued = try? JSONDecoder().decode(Queued.self, from: body), key == nil || queued.item.key == key else { return nil }
            guard queued.slots.keys.allSatisfy({ files.fileExists(atPath: entry(queued.item.key).appendingPathComponent($0).path) }) else {
                try? unqueue(queued.item.key)
                lock.withLock { damaged += 1 }
                return nil
            }
            var item = queued.item
            try restore(photo: &item.photo, media: &item.media, key: item.key, prefix: "", slots: queued.slots)
            for index in (item.album ?? []).indices {
                var photo = item.album?[index].photo, media = item.album?[index].media
                try restore(photo: &photo, media: &media, key: item.key, prefix: "album-\(index)-", slots: queued.slots)
                item.album?[index].photo = photo; item.album?[index].media = media
            }
            return item
        }
    }

    /// The item as queued: a big file named where the queue left it.
    public func stored(_ item: PendingMessage) -> PendingMessage {
        var copy = item
        if copy.media?.file != nil { copy.media?.file = working(item.key, "media") }
        for index in (copy.album ?? []).indices where copy.album?[index].media?.file != nil {
            copy.album?[index].media?.file = working(item.key, "album-\(index)-media")
        }
        return copy
    }

    public func unqueue(_ key: String) throws {
        // Not between the reading and the writing of `mark`: that would put it back.
        try marks.withLock { try vault.removePending(key: key) }
        try? files.removeItem(at: entry(key))
        let prefix = "sealed-\(key)-"
        for name in (try? files.contentsOfDirectory(atPath: MediaDraft.drafts.path)) ?? [] where name.hasPrefix(prefix) {
            try? files.removeItem(at: MediaDraft.drafts.appendingPathComponent(name))
        }
    }

    // MARK: Small values

    public func note(_ name: String) -> Data? { (try? vault.note(name: name)) ?? nil }
    public func setNote(_ name: String, _ value: Data?) { try? vault.setNote(name: name, value: value ?? Data()) }
}

/// The send queue of an account with protected chats: what is written into one (`PendingMessage.sealed`) is kept by
/// the device's archive, everything else by the plain queue as before. The archive comes once this device's keys are
/// confirmed; until then a protected chat's message cannot be queued — nor could it be sealed.
public final class SealedOutboxStorage: OutboxStorage, UploadKeeping, @unchecked Sendable {
    let plain: OutboxStorage
    private let lock = NSLock()
    private var held: SealedArchive?

    public init(plain: OutboxStorage) { self.plain = plain }

    public func use(_ archive: SealedArchive?) { lock.withLock { held = archive } }
    var archive: SealedArchive? { lock.withLock { held } }

    public func list() throws -> [PendingMessage] { try plain.list() + (archive?.queued() ?? []) }
    public func keys() throws -> [String] { try plain.keys() + (archive?.queuedKeys() ?? []) }
    public func write(_ item: PendingMessage) throws {
        guard item.sealed == true else { try plain.write(item); return }
        guard let archive else { throw ChatError.server(code: 0, message: Strings.Outbox.saveFailed) }
        try archive.queue(item)
    }
    public func remove(key: String) throws {
        try plain.remove(key: key)
        try archive?.unqueue(key)
    }
    public func item(key: String) throws -> PendingMessage? { try plain.item(key: key) ?? archive?.queuedItem(key) }
    public func kind(key: String) throws -> OutboxKind? { try archive?.queuedKind(key) ?? plain.kind(key: key) }
    public func setAside(key: String) {
        plain.setAside(key: key)
        try? archive?.unqueue(key)
    }
    func keptUpload(_ item: PendingMessage, slot: String) -> KeptUpload? {
        item.sealed == true ? archive?.keptUpload(item, slot: slot) : (plain as? UploadKeeping)?.keptUpload(item, slot: slot)
    }
    public func takeDamaged() -> Int { plain.takeDamaged() + (archive?.takeDamaged() ?? 0) }
    public func stored(_ item: PendingMessage) -> PendingMessage {
        item.sealed == true ? (archive?.stored(item) ?? item) : plain.stored(item)
    }
}
