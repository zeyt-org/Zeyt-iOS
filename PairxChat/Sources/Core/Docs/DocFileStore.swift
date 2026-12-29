import Foundation

/// The app's own keeping for the account's documents, the same on the Mac and the iPhone: the
/// queue of unsent records and this device's copy of each document, both in the queue's SQLCipher base (DocOutbox) in
/// the app's container — never a file of the text, UserDefaults, iCloud or a cache. The base's 32-byte key comes from the
/// platform's Keychain (the app's own items); Core never stores a key.
///
/// One per account. Signing out: `close` the open documents, then `DocFileStore.wipe(folder:)` and forget the keys.
public final class DocFileStore: DocLocalStore, @unchecked Sendable {
    public let outbox: DocOutbox
    private let copies: URL
    private let names: @Sendable (String) -> String?

    /// `folder`: the account's own folder in the app's container (not the «Файлы» extension's group).
    public init(folder: URL, outboxKey: Data, names: @escaping @Sendable (String) -> String?) throws {
        guard outboxKey.count == 32 else { throw CocoaError(.coderInvalidValue) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        copies = folder.appendingPathComponent("copies", isDirectory: true)
        try FileManager.default.createDirectory(at: copies, withIntermediateDirectories: true)
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var marked = folder
        try? marked.setResourceValues(excluded)
        outbox = try DocOutbox.open(path: folder.appendingPathComponent("outbox.db").path, key: outboxKey)
        self.names = names
        // Copies an earlier build kept as sealed files: gone; the documents open from their streams once (net/README §5а).
        for file in (try? FileManager.default.contentsOfDirectory(at: copies, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "zcopy" {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// A removed device (net/README §6а step 2): everything of Docs in the base erased with `secure_delete` and `VACUUM`;
    /// this store refuses everything after it. Then the app lets the store go, `wipe(folder:)` and removes the key.
    public func wipeAll() {
        do { try outbox.wipeAll() } catch { NSLog("docs: wipeAll: %@", String(describing: error)) }
    }

    /// Everything of the account's documents on this device: the queue's file and the copies.
    public static func wipe(folder: URL) {
        try? docOutboxWipe(path: folder.appendingPathComponent("outbox.db").path)
        try? FileManager.default.removeItem(at: folder)
    }

    private func file(volume: Data, docId: Data) -> URL {
        copies.appendingPathComponent(Self.hex(volume) + "-" + Self.hex(docId) + ".zcopy")
    }

    /// This device's copy of a document — the model's state and its CRDT peer — lives in the queue's encrypted base
    /// (`DocOutbox.localCopy`, net/README §5а): nothing of a document's text in a file of its own.
    public func localCopy(volume: Data, docId: Data) throws -> DocLocalCopy? {
        try outbox.localCopy(volume: volume, docId: docId)
    }

    public func saveLocalCopy(_ copy: DocLocalCopy, volume: Data, docId: Data) throws {
        try outbox.saveLocalCopy(volume: volume, docId: docId, copy: copy)
    }

    /// «Доступно без сети»: a mark beside the copy; the app keeps such documents fresh in the background.
    public func setKeptOffline(_ on: Bool, volume: Data, docId: Data) {
        let mark = file(volume: volume, docId: docId).deletingPathExtension().appendingPathExtension("keep")
        if on { FileManager.default.createFile(atPath: mark.path, contents: Data()) } else { try? FileManager.default.removeItem(at: mark) }
    }

    public func isKeptOffline(volume: Data, docId: Data) -> Bool {
        FileManager.default.fileExists(atPath: file(volume: volume, docId: docId).deletingPathExtension().appendingPathExtension("keep").path)
    }

    /// The document is gone (deleted, or the person left it): its copy and its queue (both in the base).
    public func forget(volume: Data, docId: Data) {
        try? outbox.forget(volume: volume, docId: docId)
    }

    public func name(account: String) -> String? { names(account) }

    /// Every document's queue sent without opening it (isomorph/crates/docs/src/net/all.rs): at launch, when the app comes
    /// back and when the network does, so an edit made offline reaches the co-authors even if this document is never
    /// opened here again. Blocking: not on the main thread. A document refused for a reason that needs it open
    /// (`epochChanged`, `forbidden`, `gone`, a newer format) keeps its queue until it is opened; nothing is repeated here.
    /// `pending`: the storage has not sent the document's node yet (its own queue) — its records wait.
    public func flushAll(drive: DocDrive, pending: @escaping @Sendable (Data, Data) -> Bool = { _, _ in false }) throws -> [DocFlushedOne] {
        try docFlushAll(base: drive.driveBase(), token: drive.token(), outbox: outbox,
                        signer: DocVolumesSigner(drive: drive), nodes: DocPendingNodes(pending: pending))
    }

    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}

/// One signer for records of any volume (`DocToSign.volume`): the batch is split by volume, each part signed by that
/// volume's signer (the extension's `signDoc`), and the signatures put back in the batch's order.
final class DocVolumesSigner: DocSigner, @unchecked Sendable {
    private let drive: DocDrive
    init(drive: DocDrive) { self.drive = drive }

    func sign(batch: [DocToSign]) throws -> [Data] {
        var out = [Data](repeating: Data(), count: batch.count)
        var order: [Data] = []
        var parts: [Data: [Int]] = [:]
        for (i, record) in batch.enumerated() {
            if parts[record.volume] == nil { order.append(record.volume) }
            parts[record.volume, default: []].append(i)
        }
        for volume in order {
            let indices = parts[volume] ?? []
            let signed = try drive.signer(volume: volume).sign(batch: indices.map { batch[$0] })
            guard signed.count == indices.count else { throw DocNetError.Failed(code: .signer, detail: "signatures for \(signed.count) of \(indices.count)", retryAfter: nil, next: nil, generation: nil, accounts: [], movedTo: nil, moveFrom: nil, moveNode: nil, moveKind: nil, movingSince: nil, movingBy: nil) }
            for (k, i) in indices.enumerated() { out[i] = signed[k] }
        }
        return out
    }
}

private final class DocPendingNodes: DocNodes, @unchecked Sendable {
    let pending: @Sendable (Data, Data) -> Bool
    init(pending: @escaping @Sendable (Data, Data) -> Bool) { self.pending = pending }
    func nodePending(volume: Data, docId: Data) -> Bool { pending(volume, docId) }
}
