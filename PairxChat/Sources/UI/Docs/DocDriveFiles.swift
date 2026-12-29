import Foundation

/// Core's `DocDrive` on the iPhone: the «Файлы» extension's calls for documents over its File Provider service, through
/// the gate (FilesConnection, FilesGateProtocol). The volume's key and this device's seed stay in the extension; only
/// k_e, signatures, public member records, a short token and blobs come here. The same calls as the
/// Mac's DocDriveMac.
///
/// iOS unloads the extension when it is idle: the first call after that finds the connection gone. A call without a side
/// effect (reads, signatures) is then made once more over a new connection (FilesConnection drops the old one); one
/// with a side effect (a new epoch, an upload) is not — its outcome is unknown and the documents decide.
/// A failure is «the extension is away»: the documents treat it as no network and keep their records queued. Every call blocks its caller: it is made
/// from the documents' network queue or the live connection's thread, never the main thread.
final class DocDriveFiles: DocDrive, @unchecked Sendable {
    private let timeout: TimeInterval = 30

    /// The extension knows volumes and blobs by their UUID («4f1c…-…»), documents and nodes by 16 bytes.
    static func uuid(_ id: Data) -> String { UUID(uuid: id.withUnsafeBytes { $0.load(as: uuid_t.self) }).uuidString.lowercased() }

    /// The documents' error of this adapter: a code and what for, nothing of a move or a chain.
    static func error(_ code: DocNetCode, _ detail: String) -> DocNetError {
        DocNetError.Failed(code: code, detail: detail, retryAfter: nil, next: nil, generation: nil, accounts: [], movedTo: nil,
                           moveFrom: nil, moveNode: nil, moveKind: nil, movingSince: nil, movingBy: nil)
    }

    private func away(_ what: String) -> DocNetError {
        Self.error(.offline, "files extension: " + what)
    }

    /// The extension's reason (FilesDocAnswer) as the documents' code, as the Mac's DocDriveMac: a refusal is no access,
    /// no network waits, not this person's volume is not found.
    private func failed(_ what: String, _ answer: Int) -> DocNetError {
        let code: DocNetCode = switch answer {
        case FilesDocAnswer.refused: .forbidden
        case FilesDocAnswer.notYours: .notFound
        case FilesDocAnswer.offline: .offline
        // `FilesDocAnswer.deviceRemoved` (net/README §6а): this device was removed from «Файлы»; only this answer
        // makes it, never a failure of the connection. Spelled as its number until FilesService.swift names it.
        case Self.deviceRemovedAnswer: .deviceRemoved
        default: .server
        }
        return Self.error(code, "files extension: \(what) answered \(answer)")
    }

    /// The extension's answer «this device is removed» (FilesDocAnswer 7, net/README §6а).
    static let deviceRemovedAnswer = 7

    /// What one ask came to: the extension's answer, or the connection broke before it.
    private enum Outcome<T: Sendable>: Sendable { case answer(T), broken }

    /// One call to the extension, waited for here; once more over a new connection when the first one broke and the
    /// call may be repeated.
    private func call<T: Sendable>(_ what: String, repeatable: Bool = true,
                                   _ question: @escaping @Sendable (FilesServiceProtocol, @escaping @Sendable (T) -> Void) -> Void) throws -> T {
        precondition(!Thread.isMainThread, "DocDriveFiles blocks: call it off the main thread")
        for _ in 0..<(repeatable ? 2 : 1) {
            let box = Answer<Outcome<T>>()
            let done = DispatchSemaphore(value: 0)
            Task { @MainActor in
                box.value = await FilesConnection.shared.ask(Outcome<T>.broken) { proxy, reply in question(proxy) { reply(.answer($0)) } }
                done.signal()
            }
            guard done.wait(timeout: .now() + timeout) == .success else { throw away(what + " timed out") }
            if case .answer(let value)? = box.value { return value }
        }
        throw away(what)
    }

    // MARK: DocDrive

    /// The documents' stream wants the drive's address with its prefix (DocNetDocument: «…/drive/v1»); the extension gives
    /// the service's origin, to which its own client adds the prefix (FilesShared, remote's `url`).
    func driveBase() throws -> String {
        let origin = try access().base
        return origin.hasSuffix("/drive/v1") ? origin : origin.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/drive/v1"
    }
    func token() throws -> String { try access().token }
    /// This device as the author of records, as the extension names it.
    func author() throws -> DocAuthor { try access().author }

    private func access() throws -> (base: String, token: String, author: DocAuthor) {
        let (base, token, account, device) = try call("driveAccess") { proxy, reply in
            proxy.driveAccess { reply(($0, $1, $2, $3)) }
        }
        guard let base, let token, let account, let device else { throw away("driveAccess") }
        return (base, token, DocAuthor(account: account, device: device))
    }

    func docId(volume: Data, node: Data) throws -> Data? {
        let (doc, found) = try call("openDocId") { proxy, reply in
            proxy.openDocId(volume: Self.uuid(volume), node: node) { reply(($0, $1)) }
        }
        guard found else { throw Self.error(.notFound, "no such node") }
        return doc
    }

    func currentGeneration(volume: Data) throws -> UInt32 {
        let generation: Int64 = try call("currentGeneration") { proxy, reply in proxy.currentGeneration(volume: Self.uuid(volume), reply: reply) }
        guard generation >= 0 else { throw away("currentGeneration") }
        return UInt32(generation)
    }

    /// `grantNode`: access to the shared folder the document `node` is in, for `account` with `role`
    /// ("view" or "edit"). Not repeated on its own: an invitation is not asked twice after an unknown outcome.
    /// `why`: "not_set_up" when given but waiting until the person uses «Файлы»; "personal" or "role" when refused.
    func grant(volume: Data, node: Data, account: String, role: String) throws -> (folder: String?, why: String?, answer: Int) {
        try call("grantNode", repeatable: false) { proxy, reply in
            proxy.grantNode(volume: Self.uuid(volume), node: node, account: account, role: role) { reply(($0, $1, $2)) }
        }
    }

    /// `docMembers`: the accounts of the volume's people (its members, for a shared folder; only me, for a personal one).
    func members(volume: Data) throws -> [String] {
        let (data, answer): (Data?, Int) = try call("docMembers") { proxy, reply in
            proxy.docMembers(volume: Self.uuid(volume)) { reply(($0, $1)) }
        }
        guard let data else { throw failed("docMembers", answer) }
        guard let members = try? JSONDecoder().decode([FilesDocMember].self, from: data) else { throw away("docMembers") }
        return members.map(\.account)
    }

    /// `docDevices`: the document's people, removed devices with the number of their last record in it.
    func devices(volume: Data, docId: Data) throws -> [DocDevice] {
        let (data, answer): (Data?, Int) = try call("docDevices") { proxy, reply in
            proxy.docDevices(volume: Self.uuid(volume), docId: docId) { reply(($0, $1)) }
        }
        // One who left the share or was removed is refused (no access) or notYours, never «no network».
        guard let data else { throw failed("docDevices", answer) }
        guard let members = try? JSONDecoder().decode([FilesDocMember].self, from: data) else { throw away("docDevices") }
        return members.flatMap { m in
            m.devices.map { DocDevice(record: $0.record, account: m.account, accountKey: m.accountKey,
                                      removedAt: $0.removed ? ($0.removedAt ?? 0) : nil) }
        }
    }

    func signer(volume: Data) -> DocSigner { Signer(drive: self, volume: volume) }

    /// `signDoc` in batches of 64 (the extension's limit for one call) for one volume.
    fileprivate func sign(volume: Data, batch: [DocToSign]) throws -> [Data] {
        var out: [Data] = []
        for start in stride(from: 0, to: batch.count, by: 64) {
            let part = batch[start..<min(start + 64, batch.count)]
            let asked = try JSONEncoder().encode(part.map { FilesDocSign(label: $0.label, header: $0.header, body: $0.body) })
            let (data, answer) = try call("signDoc") { proxy, reply in
                proxy.signDoc(volume: Self.uuid(volume), records: asked) { reply(($0, $1)) }
            }
            guard let data, let signatures = try? JSONDecoder().decode([Data].self, from: data), signatures.count == part.count else {
                // Whatever the reason, the records wait in the queue: the signer did not sign.
                throw Self.error(.signer, "files extension: signDoc answered \(answer)")
            }
            out += signatures
        }
        return out
    }

    /// The blob files handed to or taken from the extension that are still in the app group's container (a removed
    /// device, net/README §6а step 5): `doc-blob-…` and `doc-snapshot-…`.
    static func sweepBlobs() {
        guard let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: FilesShared.group),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for file in files where file.lastPathComponent.hasPrefix("doc-blob-") || file.lastPathComponent.hasPrefix("doc-snapshot-") {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func getDocBlob(volume: Data, blob: Data) throws -> Data {
        guard let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: FilesShared.group) else { throw away("no app group") }
        let file = folder.appendingPathComponent("doc-blob-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let ok: Bool = try call("getDocBlob") { proxy, reply in
            proxy.getDocBlob(volume: Self.uuid(volume), blob: Self.uuid(blob), to: file.path, reply: reply)
        }
        guard ok else { throw away("getDocBlob") }
        // The core's limit before reading (docBlobMost, the release check): a larger file is never read into memory.
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.uint64Value ?? 0
        guard size <= docBlobMost() else { throw Self.error(.tooLarge, "files extension: blob of \(size) bytes") }
        guard let data = try? Data(contentsOf: file) else { throw away("getDocBlob") }
        return data
    }

    /// A snapshot's sealed bytes (Core's docSnapshotPack): left as a file in the app group's container for the extension,
    /// which sends it and removes the file; removed here when the call fails. A side effect: not repeated.
    func putDocBlob(volume: Data, contents: Data) throws -> Data {
        guard let folder = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: FilesShared.group) else { throw away("no app group") }
        let file = folder.appendingPathComponent("doc-snapshot-\(UUID().uuidString)")
        do { try contents.write(to: file, options: .atomic) } catch { throw away("putDocBlob: write") }
        let (id, answer) = try call("putDocBlob", repeatable: false) { proxy, reply in
            proxy.putDocBlob(volume: Self.uuid(volume), path: file.path) { reply(($0, $1)) }
        }
        guard let id, let uuid = UUID(uuidString: id) else { try? FileManager.default.removeItem(at: file); throw failed("putDocBlob", answer) }
        return withUnsafeBytes(of: uuid.uuid) { Data($0) }
    }

    /// `bindDocNode`: a new document's node gets its sealed `zeyt.doc-id` (the node's key stays in the extension). A side
    /// effect: not repeated after a broken connection.
    func bindDocNode(volume: Data, node: Data, docId: Data) throws {
        let answer: Int = try call("bindDocNode", repeatable: false) { proxy, reply in
            proxy.bindDocNode(volume: Self.uuid(volume), node: node, docId: docId, reply: reply)
        }
        guard answer == FilesDocAnswer.done else { throw failed("bindDocNode", answer) }
    }

    /// «Новый документ» in «Файлы»: a document node and its shortcut in `parent` (a File Provider identifier: the person's
    /// tree or a shared folder, where it needs «Правка»), as the Mac's DocDriveMac. Its volume, node and the shortcut's
    /// identifier. A side effect: not repeated after a broken connection.
    func createDocNode(parent: String, name: String, kind: DocKind) throws -> (volume: Data, node: Data, item: String) {
        let (volume, node, item, answer) = try call("createDocNode", repeatable: false) { proxy, reply in
            proxy.createDocNode(parent: parent, name: name, kind: kind == .sheet ? "sheet" : "doc") { reply(($0, $1, $2, $3)) }
        }
        guard let volume, let id = UUID(uuidString: volume), let node, let item else { throw failed("createDocNode", answer) }
        return (withUnsafeBytes(of: id.uuid) { Data($0) }, node, item)
    }

    // MARK: DocEpochKeys

    func sealDocEpoch(volume: Data, docId: Data, epoch: UInt32) throws -> DocSealedEpoch {
        let (record, signature, key, answer) = try call("sealDocEpoch", repeatable: false) { proxy, reply in
            proxy.sealDocEpoch(volume: Self.uuid(volume), docId: docId, epoch: epoch) { reply(($0, $1, $2, $3)) }
        }
        guard let record, let signature, let key else { throw failed("sealDocEpoch", answer) }
        return DocSealedEpoch(record: record, signature: signature, epochKey: key)
    }

    func openDocEpoch(volume: Data, record: Data, signature: Data) throws -> Data {
        let (key, answer) = try call("openDocEpoch") { proxy, reply in
            proxy.openDocEpoch(volume: Self.uuid(volume), record: record, signature: signature) { reply(($0, $1)) }
        }
        guard let key else { throw failed("openDocEpoch", answer) }
        return key
    }
}

/// The bridge's signer for one volume's records.
private final class Signer: DocSigner, @unchecked Sendable {
    let drive: DocDriveFiles
    let volume: Data
    init(drive: DocDriveFiles, volume: Data) { self.drive = drive; self.volume = volume }
    func sign(batch: [DocToSign]) throws -> [Data] { try drive.sign(volume: volume, batch: batch) }
}

private final class Answer<T>: @unchecked Sendable { var value: T? }
