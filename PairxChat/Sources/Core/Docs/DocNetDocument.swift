import Combine
import Foundation

// A document of the account, opened over the network as the design notes says: DocStream → describe
// → DocSession → epoch keys → checkServer → state → DocLive, own edits through the queue (DocOutbox). Shared by the
// iPhone and the Mac; the screens only show `phase`, `connection` and `problem` and draw the model's changes.
//
// The volume's key and the device's signing seed never reach the app (the storage's lead, 03.12): the storage extension
// of this device opens epochs, signs records in batches and moves blobs; its calls (XPC on the Mac and the iPhone, made
// by drive-sharing) come through `DocDrive`. This device's copy of a document lives in the app's own encrypted
// database: `DocLocalStore`.

/// The storage extension's calls for documents. Every call may fail with `DocNetError` (`offline` while the extension
/// is away: the iPhone unloads it); none is made on the main thread.
public protocol DocDrive: DocEpochKeys {
    /// «https://api.zeyt.org/drive/v1», as the storage client's.
    func driveBase() throws -> String
    /// A short access token; the extension refreshes it itself (the refresh token never leaves it).
    func token() throws -> String
    /// This device as the author of records: its account and device id (public).
    func author() throws -> DocAuthor
    /// `openDocId`: the document of a node (a shortcut without `doc_id`); nil when the volume has no such node.
    func docId(volume: Data, node: Data) throws -> Data?
    /// `current_generation` of the volume's key.
    func currentGeneration(volume: Data) throws -> UInt32
    /// `docDevices`: the device records of the document's people with their pinned account keys, removed ones with the
    /// number of their last record in this document (`removedAt`; 0 takes none of theirs). DocSession checks each
    /// record against its account's key.
    func devices(volume: Data, docId: Data) throws -> [DocDevice]
    /// `signDoc` for one volume's records, as the bridge's signer (DocSigner: one signature per record, in order; the
    /// queue signs in batches of at most 64; the extension allows 1200 a minute).
    func signer(volume: Data) -> DocSigner
    /// `get_doc_blob`: a blob's container (a snapshot's), downloaded by the extension.
    func getDocBlob(volume: Data, blob: Data) throws -> Data
    /// `put_doc_blob`: a snapshot's sealed file (`docSnapshotPack`), uploaded by the extension; returns the blob id. The
    /// platform leaves the bytes in the app group's container for it, which removes the file.
    func putDocBlob(volume: Data, contents: Data) throws -> Data
    /// `bindDocNode`: the node's sealed `zeyt.doc-id` names the document (the node's key stays in the extension).
    func bindDocNode(volume: Data, node: Data, docId: Data) throws
    /// «Новый документ» in «Файлы»: a document node and its shortcut in `parent` (a File Provider identifier: the person's
    /// tree or a shared folder). Its volume, node and the shortcut's identifier.
    func createDocNode(parent: String, name: String, kind: DocKind) throws -> (volume: Data, node: Data, item: String)
}

/// What a copy of a version starts from: the version's state saved for the peer that
/// writes all of it as the creator's first edits (`DocText.createFrom`).
public struct DocCopySeed: Equatable, Sendable {
    public var state: Data
    public var peer: UInt64
    public init(state: Data, peer: UInt64) { self.state = state; self.peer = peer }
}

/// What the app itself keeps for documents: the account's queue and this device's copies, both encrypted.
public protocol DocLocalStore: AnyObject, Sendable {
    var outbox: DocOutbox { get }
    func localCopy(volume: Data, docId: Data) throws -> DocLocalCopy?
    func saveLocalCopy(_ copy: DocLocalCopy, volume: Data, docId: Data) throws
    /// A person's name for an account, as the app shows it; nil when unknown.
    func name(account: String) -> String?
}

/// «Изменён»: whose the last edit is and when — the session's `lastEdit` (the last edit it read, or the
/// snapshot's author with none after it), this device's own as it queues them.
public struct DocModified: Equatable, Sendable {
    public var account: String
    public var at: Date
}

/// This device's copy of a document: the model's state and the peer its own edits are written as.
/// Where a document is in the network (the header's words, the design notes, are the screen's).
public enum DocConnection: Equatable, Sendable {
    case connecting
    case live
    /// No network: the next try at this time; own edits wait in the queue.
    case offline(retry: Date)
    case paused
    case closed
}

@MainActor public final class DocNetDocument: ObservableObject {
    public enum Phase: Equatable, Sendable {
        case opening
        case ready
        /// The file is in the trash (show it, don't open).
        case gone
        /// Deleted or never shared with this account.
        case notFound
        case noAccess
        /// The binding does not match the file or the document is newer than the app (phrase 8):
        /// `problem` says which.
        case refused
        /// The network failed before the document opened.
        case failed(offline: Bool)
        /// No network and no copy of it on this device yet: it opens by itself when the network is back.
        case notDownloaded
        /// The extension cannot open the document's keys here (: the lock).
        case locked
        /// Opened at its new place before the move is done (`moving` / `notReady`): «Документ
        /// перемещается…»; asked again every 10 s, it opens by itself.
        case moving
        /// The old address after the move: `to` names the new volume for one who can open it there
        /// (the platform opens it there by its doc_id); nil — «Документ недоступен».
        case moved(to: Data?)
        /// This device was removed from «Файлы» (net/README §6а): the document is closed with nothing
        /// kept — no copy, no queue — and the app wipes the account's documents (`onDeviceRemoved`).
        case deviceRemoved
    }

    /// The app's part of a removed device (net/README §6а, steps 2–5): wipe the account's documents (the queue's base, its
    /// file and its key, the files Docs put outside it) and show «Файлы»' screen of a removed device. Called once per
    /// document that hears it; a repeat is harmless.
    public static var onDeviceRemoved: (@MainActor () -> Void)?

    @Published public private(set) var phase: Phase = .opening
    @Published public private(set) var connection: DocConnection = .connecting
    @Published public private(set) var problem: DocProblem?
    /// The role went down to «Просмотр» (`forbidden`): the editor stops taking edits.
    @Published public private(set) var readOnly = false
    /// The person's role on the open document as the stream says it (after each connection and at each change); nil
    /// until it is said. Spelled with its module: the iPhone app has a `DocRole` of its own screens in the same module.
    @Published public private(set) var role: ZeytDocs.DocRole?
    /// Read only because of the role (said by the stream, or a write refused `forbidden`): a role that may write again
    /// takes it back without reopening.
    private var lowered = false
    /// At the old place while the document is being moved: read only, «Только просмотр · документ
    /// перемещается» in the header.
    @Published public private(set) var moving = false
    /// What the move is, as the server says it (nil for an old record: the screens read it as a move between folders).
    @Published public private(set) var moveKind: DocMoveKind?
    /// Since when it has been moving: after 24 hours «Документ не удалось переместить до конца» with «Вернуть на
    /// место» → «Закончить перемещение» for one who may (`docMoveTakeOver`).
    @Published public private(set) var movingSince: Date?
    /// The volume it is moving from (the old place), for taking the move over.
    private var moveFrom: Data?
    /// Where it is going (its new folder's volume), for the confirmation of «Закончить перемещение».
    @Published public private(set) var moveTo: Data?
    /// Who began the standing move (an account), for «Кто начал: {имя}».
    @Published public private(set) var movingBy: String?
    /// Why finishing the move here failed last (for the logs and the stand's checks).
    public private(set) var lastMoveError: String?
    /// The document's node in the new volume, for finishing the move here.
    private var moveNode: Data?
    /// Own records the server has not taken yet.
    @Published public private(set) var unsent = 0
    /// Own edits are in the model and its local copy, waiting to be signed by the storage extension (it is away, or
    /// the bridge cannot hand records to it yet).
    @Published public private(set) var awaitingSignature = false
    /// A newcomer's snapshot: «Автор снимка: Аня».
    @Published public private(set) var snapshotAuthor: String?
    /// «Сведения»: when the document's stream began and the last edit's account and time, as this device
    /// has read them.
    @Published public private(set) var createdAt: Date?
    @Published public private(set) var lastEdit: DocModified?

    /// The people editing now, from their checked presence: their carets and selections as the model's cursors.
    @Published public private(set) var coauthors: [DocCoauthor] = []

    public let volume: Data
    public let docId: Data
    public private(set) var text: DocText?
    public private(set) var session: DocSession?
    /// After a record changed the text: the editor applies `text.takeChanges()`.
    public var onRemoteChange: () -> Void = {}
    /// After a comment record: threads and named versions are new (`session.threads()`, `session.namedVersions()`).
    public var onComments: () -> Void = {}
    /// The document moved to another node (a binding record): the screen closes it and opens the new shortcut.
    public var onMoved: () -> Void = {}

    private let drive: DocDrive
    private let store: DocLocalStore
    private let device: DocProblem.Device
    private var stream: DocStream?
    private var live: DocLive?
    private var listener: Listener?
    /// Records applied up to; kept with the mark.
    private var applied: UInt64 = 0
    /// The first record refused here: the kept mark stays before it, so the next opening reads it again (net/README §2).
    private var firstRefused: UInt64?
    /// Records of a device the session did not know, waiting for the document's devices fetched again.
    private var waitingForDevices: [(DocStreamRecord, Data?)] = []
    private var serverTrouble: Date?
    private var rateTries = 0
    private var reopened = false
    private var author: DocAuthor?
    /// This device's account: «Автор снимка» is said only of someone else's snapshot.
    var account: String? { author?.account }
    private var signer: DocSigner?
    /// What the device had read when its oldest queued record was made; 0 when unknown.
    private var queuedAfter: UInt64?
    /// A record could not be taken for a reason of this device (the extension away): later records wait for reopening,
    /// so the mark never passes over what was not applied.
    private var stalled = false
    private var saveTimer: Timer?
    private var flushTimer: Timer?
    /// Network calls in order, off the main thread.
    private let work = DispatchQueue(label: "org.zeyt.docs.net", qos: .userInitiated)

    /// A network call on `work`, its result on the main thread while the document is still there.
    private func background<T>(_ job: @escaping @Sendable () throws -> T, then done: @escaping @Sendable @MainActor (DocNetDocument, Result<T, Error>) -> Void) {
        let me = WeakDocument(document: self)
        work.async {
            let result = Carried(value: Result(catching: job))
            DispatchQueue.main.async { if let document = me.document { done(document, result.value) } }
        }
    }

    public init(drive: DocDrive, store: DocLocalStore, volume: Data, docId: Data, device: DocProblem.Device) {
        self.drive = drive
        self.store = store
        self.volume = volume
        self.docId = docId
        self.device = device
    }

    // MARK: Opening

    /// A new document for a node of «Файлы» that has none: its id, its binding to the node signed by this
    /// device, its first epoch sealed by the extension, the node's `zeyt.doc-id`; then it opens with the creator's first
    /// edit (one empty paragraph) waiting to be sent. Returns the doc_id; the shortcut then names it.
    public nonisolated static func create(drive: DocDrive, volume: Data, node: Data, kind: DocKind = .doc) throws -> Data {
        var docId = Data(count: 16)
        for i in 0..<16 { docId[i] = UInt8.random(in: 0...255) }
        let author = try drive.author()
        let stream = try DocStream(base: try drive.driveBase(), token: try drive.token(), volume: volume, docId: docId)
        let binding = try docBindingSeal(author: author, volume: volume, docId: docId, node: node, kind: kind, b: 0, prev: Data())
        guard let signature = try drive.signer(volume: volume).sign(batch: [binding.toSign]).first else {
            throw DocNetError.Failed(code: .signer, detail: "binding", retryAfter: nil, next: nil, generation: nil, accounts: [], movedTo: nil, moveFrom: nil, moveNode: nil, moveKind: nil, movingSince: nil, movingBy: nil)
        }
        _ = try stream.postBinding(record: binding.bytes, signature: signature)
        let epoch = try drive.sealDocEpoch(volume: volume, docId: docId, epoch: 1)
        _ = try stream.postEpoch(record: epoch.record, signature: epoch.signature)
        try drive.bindDocNode(volume: volume, node: node, docId: docId)
        return docId
    }

    /// «Сохранить копию» of a version: a new document node named `name` in `parent`, its document made as
    /// `create` does; it then opens with `openCreated(from:)`, the version's content as its creator's first edits. Not on
    /// the main thread.
    public nonisolated static func createCopy(drive: DocDrive, parent: String, name: String) throws -> (volume: Data, node: Data, docId: Data) {
        let node = try drive.createDocNode(parent: parent, name: name, kind: .doc)
        let docId = try create(drive: drive, volume: node.volume, node: node.node)
        return (node.volume, node.node, docId)
    }

    /// The creator opens what it has just made: the model starts from `DocText.create`, its first edit to be sent.
    private var creating = false
    /// A copy's content (`createCopy`): the model starts from it instead.
    private var seed: DocCopySeed?

    public func openCreated() {
        creating = true
        open()
    }

    /// A copy just made (`createCopy`) opens with the version's content: all of it is the creator's first edits.
    public func openCreated(from seed: DocCopySeed) {
        creating = true
        self.seed = seed
        open()
    }

    /// How a copy's content ended up (`writeCopy`).
    public enum CopyWritten: Equatable, Sendable {
        /// The server has all of it.
        case sent
        /// In this device's queue (DocOutbox, kept across a closed app): no network now; it goes with the next
        /// DocFileStore.flushAll or the copy's next opening.
        case queued
        /// It did not open: nothing of it is anywhere.
        case failed
    }

    /// «Сохранить копию»: the new document's content written before anyone is told the copy is there — opened
    /// here without a screen, its first edits queued at opening, sent, the copy and mark saved, closed. Without a network
    /// it does not wait: once the edits are queued it says so (`queued`, UX: «Копия на этом iPhone — сохранится в облаке…»).
    public static func writeCopy(drive: DocDrive, store: DocLocalStore, volume: Data, docId: Data, seed: DocCopySeed,
                                 device: DocProblem.Device, picturesFrom: Data? = nil, timeout: TimeInterval = 20) async -> CopyWritten {
        let copy = DocNetDocument(drive: drive, store: store, volume: volume, docId: docId, device: device)
        copy.openCreated(from: seed)
        let deadline = Date().addingTimeInterval(timeout)
        var result: CopyWritten?
        var resealed = picturesFrom == nil
        while result == nil {
            // The copy's pictures sealed again for it, once it is open; it is written when they are in.
            if !resealed, copy.phase == .ready, let from = picturesFrom { copy.resealPictures(from: from); resealed = true }
            switch copy.phase {
            case .opening: if Date() >= deadline { result = .failed }
            case .ready where copy.unsent == 0 && !copy.awaitingSignature && copy.picturesInFlight == 0: result = .sent
            case .ready where Date() >= deadline: result = .queued
            case .ready where { if case .offline = copy.connection { return true } else { return false } }(): result = .queued
            case .ready: break
            default: result = .failed
            }
            if result == nil { try? await Task.sleep(nanoseconds: 200_000_000) }
        }
        copy.close(saving: copy.phase == .ready)
        return result ?? .failed
    }

    public func open() {
        phase = .opening
        let drive = self.drive, store = self.store, volume = self.volume, docId = self.docId, creating = self.creating, seed = self.seed
        background({ try Self.opened(drive: drive, store: store, volume: volume, docId: docId, creating: creating, seed: seed) }) { $0.finishOpening($1) }
    }

    /// What opening built, before the screen takes it.
    private struct Opened: @unchecked Sendable {
        var stream: DocStream
        var session: DocSession
        var text: DocText
        var after: UInt64
        var snapshotAuthor: String?
        var author: DocAuthor
        var createdAt: Date?
        var lastEdit: DocModified?
    }

    private enum OpenStop: Error { case gone, locked }

    nonisolated private static func opened(drive: DocDrive, store: DocLocalStore, volume: Data, docId: Data, creating: Bool,
                                           seed: DocCopySeed? = nil) throws -> Opened {
        var opened = try openedState(drive: drive, store: store, volume: volume, docId: docId, creating: creating, seed: seed)
        let seen = try readComments(opened.stream, opened.session, upTo: opened.after)
        opened.createdAt = seen.created
        opened.lastEdit = seen.lastEdit
        return opened
    }

    /// The threads and versions' names are the fold of every comment record, not part of the model's state: the records
    /// before the point the live connection starts from are read here (comments only; the text is in the state).
    nonisolated private static func readComments(_ stream: DocStream, _ session: DocSession, upTo end: UInt64) throws -> (created: Date?, lastEdit: DocModified?) {
        var created: Date?
        var after: UInt64 = 0
        while after < end {
            let page = try stream.records(after: after, limit: 500)
            guard let last = page.records.last?.seq, last > after else { break }
            for record in page.records where record.seq <= end {
                if created == nil { created = Date(timeIntervalSince1970: TimeInterval(record.at)) }
                // The server's time of edits and snapshots, for the session's lastEdit().
                if record.kind == .update || record.kind == .snapshot { session.noteTime(seq: record.seq, at: record.at) }
                guard record.kind == .comment else { continue }
                do { _ = try session.acceptCommentAt(seq: record.seq, at: record.at, header: record.header, body: record.body, signature: record.signature) }
                catch { NSLog("docs: comment %llu on opening: %@", record.seq, String(describing: error)) }
            }
            after = last
        }
        return (created, modified(session))
    }

    nonisolated private static func modified(_ session: DocSession) -> DocModified? {
        guard let last = session.lastEdit(), let at = last.at else { return nil }
        return DocModified(account: last.account, at: Date(timeIntervalSince1970: TimeInterval(at)))
    }

    nonisolated private static func openedState(drive: DocDrive, store: DocLocalStore, volume: Data, docId: Data, creating: Bool,
                                                seed: DocCopySeed? = nil) throws -> Opened {
        let stream = try DocStream(base: try drive.driveBase(), token: try drive.token(), volume: volume, docId: docId)
        let author = try drive.author()
        let d = try stream.describe()
        if d.gone { throw OpenStop.gone }
        // A mark without this device's copy (the local database lost) is no use: the records it covers would be
        // repeats and never reach the model. Then the document opens as if for the first time.
        let local = try store.localCopy(volume: volume, docId: docId)
        let kept = local == nil ? nil : try store.outbox.mark(volume: volume, docId: docId)
        let node = DocNode(volume: volume, node: d.node, kind: d.kind == "sheet" ? .sheet : .doc, docId: docId)
        let devices = try drive.devices(volume: volume, docId: docId)
        let session = try DocSession.open(node: node, bindings: d.bindings.map(numbered), devices: devices,
                                          mark: kept?.mark ?? Data(), engine: 1)
        // A member who joins while the document is open (net/README §2): the session asks its source again. Records are
        // taken on the main thread, where the extension is not asked: the source gives what is known, and a record of an
        // unknown device has the devices fetched in the background (`unknownDevice` below).
        session.setDevicesSource(source: DocKnownDevices(devices))
        // The extension opens each epoch with the volume's key and hands back only its k_e.
        for epoch in d.epochs {
            // The extension refusing an epoch's key, or the key not checking, is the lock — not a network failure.
            let key: Data
            do { key = try drive.openDocEpoch(volume: volume, record: epoch.record, signature: epoch.signature) }
            catch DocNetError.Failed(.forbidden, _, _, _, _, _, _, _, _, _, _, _) { throw OpenStop.locked }
            catch DocNetError.Failed(.server, _, _, _, _, _, _, _, _, _, _, _) { throw OpenStop.locked }
            do { try session.addEpochKey(epoch: numbered(epoch), epochKey: key) }
            catch is DocError { throw OpenStop.locked }
        }
        try session.checkServer(last: d.head, bindings: UInt32(d.bindings.count), epoch: UInt32(d.epochs.count))
        if let local, let kept {
            return Opened(stream: stream, session: session, text: try DocText.open(state: local.state, peer: local.peer),
                          after: kept.after, snapshotAuthor: nil, author: author)
        }
        if let s = d.snapshot {
            let checked = try session.checkSnapshot(snapshot: DocNumbered(seq: s.seq, bytes: s.manifest, signature: s.signature), newcomer: true)
            let container = try drive.getDocBlob(volume: volume, blob: checked.blob)
            let plain = try docSnapshotUnpack(container: container, snapshotKey: checked.snapshotKey).state
            do {
                // The blob's plaintext is its head and the engine's state after it: the model opens the state alone.
                let text = try DocText.open(state: try docSnapshotModelState(statePlain: plain), peer: docNewPeer())
                try text.checkSnapshotState(session: session, snapshotId: checked.snapshotId, statePlain: plain)
                try session.takeSnapshot(snapshotId: checked.snapshotId)
                return Opened(stream: stream, session: session, text: text, after: checked.covered,
                              snapshotAuthor: DocNetVersions.shownAuthor(checked.trustedAuthor, me: author.account).map { store.name(account: $0) ?? $0 },
                              author: author)
            } catch DocError.Refused(_, .snapshotNotUsed, _) {
                // the summary did not match its edits — every record from the start instead.
            }
        }
        let text: DocText
        if creating && d.head <= UInt64(d.bindings.count + d.epochs.count), let seed {
            // A copy of a version: its content, written by the peer it was saved for, all of it the first edits.
            text = try DocText.createFrom(state: seed.state, peer: seed.peer)
        } else if creating && d.head <= UInt64(d.bindings.count + d.epochs.count) {
            // a new document starts with its title line («Название»), the creator's first edit.
            text = try DocText.create(peer: docNewPeer())
            try text.setBlock(from: 0, to: 0, block: DocBlock(kind: .heading(level: 1), depth: 0))
        } else {
            text = try DocText.join(peer: docNewPeer())
        }
        return Opened(stream: stream, session: session, text: text, after: 0, snapshotAuthor: nil, author: author)
    }

    nonisolated private static func numbered(_ listed: DocListed) -> DocNumbered {
        DocNumbered(seq: listed.seq, bytes: listed.record, signature: listed.signature)
    }

    private func finishOpening(_ result: Result<Opened, Error>) {
        switch result {
        case .success(let o):
            stream = o.stream
            session = o.session
            text = o.text
            applied = o.after
            firstRefused = nil
            waitingForDevices = []
            createdAt = o.createdAt
            lastEdit = o.lastEdit
            author = o.author
            signer = drive.signer(volume: volume)
            snapshotAuthor = o.snapshotAuthor
            phase = .ready
            let listener = Listener(self, drive: drive, volume: volume)
            self.listener = listener
            live = DocLive.start(stream: o.stream, after: o.after, listener: listener)
            countUnsent()
            // A document made here (create, a copy, an import) puts its first edits in the queue at once: an app closed
            // before the first pause of typing keeps them, and they go as any edits do.
            if creating { _ = queueOwnEdits() }
            flush()
        case .failure(OpenStop.gone):
            phase = .gone
        case .failure(OpenStop.locked):
            phase = .locked
        case .failure(let error):
            fail(opening: error)
        }
    }

    private func fail(opening error: Error) {
        NSLog("docs: opening: %@", String(describing: error))
        switch error {
        case DocNetError.Failed(let code, _, _, _, _, _, let movedTo, let from, let node, let kind, let since, let by):
            noteMove(kind: kind, since: since, from: from, to: code == .moved ? nil : movedTo, by: by, node: node)
            switch code {
            case .movePending:
                // Nobody moves it (the storage's event never reached a device): this one does, then opens it here.
                phase = .moving
                movePendingHere()
            case .moving, .notReady, .movingIn:
                phase = .moving
                retryMoving()
            case .moved: phase = .moved(to: movedTo)
            case .gone: phase = .gone
            case .notFound: phase = .notFound
            case .deviceRemoved: removedHere()
            case .forbidden:
                // removed while writing — what was typed is counted as unsent first, so the screen keeps the
                // text with «Сохранить копию» instead of «Нет доступа» at once.
                _ = queueOwnEdits()
                countUnsent()
                // Removed while the app was closed: this device's edits still in its queue are read from its own copy,
                // read only, so the screen offers «Сохранить копию» before «Нет доступа» too (case A; a removed device is not this case).
                if text == nil, let kept = Self.textKeptAfterRemoval(unsent: unsent, local: try? store.localCopy(volume: volume, docId: docId)) {
                    text = kept
                    readOnly = true
                }
                phase = .noAccess
            case .unsupported: problem = .updateApp; phase = .refused
            case .offline, .unknownOutcome:
                // Nothing of it here yet: «Нет сети» with «Сделать доступным без сети»; tried again until it opens.
                let local = try? store.localCopy(volume: volume, docId: docId)
                phase = local == nil ? .notDownloaded : .failed(offline: true)
                retryWhenOnline()
            default: phase = .failed(offline: false)
            }
        case DocError.Refused(_, let notice, _):
            problem = DocProblem.from(notice, author: nil, serverTime: nil, snapshotDate: nil, device: device) ?? .notFile(device)
            phase = .refused
        default:
            phase = .failed(offline: false)
        }
    }

    /// The text of this device's own copy when edits of it are still unsent at a removal: nil when nothing
    /// waits or there is no copy here — then the screen is «Нет доступа» at once.
    nonisolated static func textKeptAfterRemoval(unsent: Int, local: DocLocalCopy?) -> DocText? {
        guard unsent > 0, let local else { return nil }
        return try? DocText.open(state: local.state, peer: local.peer)
    }

    private var onlineRetry: Timer?
    private var movingRetry: Timer?

    private func noteMove(kind: DocMoveKind?, since: Int64?, from: Data?, to: Data?, by: String?, node: Data?) {
        if let kind { moveKind = kind }
        if let node { moveNode = node }
        if let by { movingBy = by }
        if let to { moveTo = to }
        if let since { movingSince = Date(timeIntervalSince1970: TimeInterval(since)) }
        if let from { moveFrom = from }
    }

    /// The move stands longer than a day: «Закончить перемещение» / «Закончить подготовку».
    public var moveStands: Bool { movingSince.map { Date().timeIntervalSince($0) > Self.moveStandsAfter } ?? false }
    /// A day; a Debug build may make it shorter for a stand check (never a Release build).
    nonisolated(unsafe) public static var moveStandsAfter: TimeInterval = 86_400

    /// The name of who began the standing move, as the app knows people; nil when unknown.
    public var movingByName: String? { movingBy.flatMap { store.name(account: $0) }.flatMap { $0.isEmpty ? nil : $0 } }

    /// «Закончить перемещение»: this device takes the standing move over and finishes it (`docMoveTakeOver`); the
    /// document then opens at its new place (`phase = .moved(to:)`). False — refused (no right yet, no network): the
    /// line comes back. `confirm` tells the storage the move is done (the platform's `docMoveDone`), after the commit.
    public nonisolated static let canFinishMoves = true
    public func finishMove(confirm: @escaping @Sendable (Data) -> Void = { _ in }) async -> Bool {
        guard let to = moveTo else { return false }
        let event = DocMoveEvent(docId: docId, fromVolume: moveFrom ?? volume, toVolume: to, node: moveNode ?? Data())
        let drive = self.drive, outbox = store.outbox
        let done: Bool = await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            work.async {
                do {
                    _ = try DocNetMove.takeOver(event, drive: drive, outbox: outbox, confirm: confirm)
                    cont.resume(returning: true)
                } catch {
                    NSLog("docs: finishing a standing move: %@", String(describing: error))
                    Task { @MainActor [weak self] in self?.lastMoveError = String(describing: error) }
                    cont.resume(returning: false)
                }
            }
        }
        if done {
            moving = false
            phase = .moved(to: to)
        }
        return done
    }

    /// «Документ перемещается…»: asked again every 10 s until the move is done here.
    /// The platform's confirmation of a move this device finished (the storage takes the document off «документы
    /// перенесены»): set by the app; nil — nothing to tell.
    nonisolated(unsafe) public static var onMoveConfirmed: (@Sendable (Data) -> Void)?
    private var pendingMoving = false

    /// `movePending` on opening (605b403d7): the move made here, then the document opens at this place; a move another
    /// device runs, or one that failed, is asked again as any standing move.
    private func movePendingHere() {
        guard !pendingMoving else { return }
        pendingMoving = true
        let drive = self.drive, outbox = store.outbox, volume = self.volume, docId = self.docId
        background({ try DocNetMove.openPending(volume: volume, docId: docId, drive: drive, outbox: outbox,
                                                confirm: { DocNetDocument.onMoveConfirmed?($0) }) }) { document, result in
            document.pendingMoving = false
            switch result {
            case .success: document.open()
            case .failure(let error):
                NSLog("docs: moving on opening: %@", String(describing: error))
                document.retryMoving()
            }
        }
    }

    private func retryMoving() {
        movingRetry?.invalidate()
        movingRetry = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.phase == .moving else { return }
                self.open()
            }
        }
    }

    /// While there is no network the document is asked for again every 15 s; it opens when the network is back.
    private func retryWhenOnline() {
        onlineRetry?.invalidate()
        onlineRetry = Timer.scheduledTimer(withTimeInterval: 15, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.phase == .notDownloaded || self.phase == .failed(offline: true) else { return }
                self.open()
            }
        }
    }

    /// «Сделать доступным без сети»: the document is kept on this device; asked here, it downloads once the
    /// network is back (the open retries) and the store remembers it for keeping it fresh.
    public func keepOffline() {
        (store as? DocFileStore)?.setKeptOffline(true, volume: volume, docId: docId)
    }

    /// «Редактировать в Zeyt» (net/README §5): the imported file's pictures, each sealed (`docImagePack`), sent
    /// by the extension and put in place of its key (`setImageBlob`); after the copy opened. One that does not go stays
    /// a grey frame (the importer's «Часть картинок не открылась» covers the unreadable ones).
    public func placeImported(_ images: [DocImportedImage], comments: [DocImportedComment] = []) {
        placeImportedComments(comments)
        for image in images { placePicture(key: image.key, bytes: image.bytes, alt: "") }
    }

    /// A picture of this document (net/README §5): sealed here (`docImagePack`), sent by the extension
    /// (`putDocBlob`), named as this document's (`nameImage`), then put in place of `key` (`setImageBlob`). Inserting,
    /// importing and copying all go this way; a picture is never reused from another document's blob. `done` — the new
    /// reference, nil when it did not go (the picture stays as it was: a grey frame for one not sent).
    /// Pictures being opened, sealed or sent (`placePicture`, `resealPictures`): a copy is written when none is left.
    public private(set) var picturesInFlight = 0

    public func placePicture(key: String, bytes: Data, alt: String, done: (@MainActor (DocImageRef?) -> Void)? = nil) {
        guard let stream else { done?(nil); return }
        let drive = self.drive, volume = self.volume
        picturesInFlight += 1
        background({ () -> DocPackedImage in
            let packed = try docImagePack(bytes: bytes, alt: alt)
            let blob = try drive.putDocBlob(volume: volume, contents: packed.container)
            _ = try stream.nameImage(blob: blob)
            return packed
        }) { me, result in
            me.picturesInFlight -= 1
            guard case .success(let packed) = result, let text = me.text else {
                if case .failure(let error) = result { NSLog("docs: a picture was not sent: %@", String(describing: error)) }
                done?(nil)
                return
            }
            _ = try? text.setImageBlob(old: key, image: packed.image)
            me.onRemoteChange()
            me.sendEdits()
            done?(packed.image)
        }
    }

    /// A copy's pictures: each of the document it came from — fetched from `volume`, opened —
    /// sealed again for this one and put in place; never the earlier blob, in any volume.
    public func resealPictures(from volume: Data) {
        guard let text else { return }
        let refs = text.runs().compactMap { run -> DocImageRef? in
            guard case .image(let id)? = run.attrs.object else { return nil }
            return text.image(id: id)?.image
        }
        let drive = self.drive
        for ref in refs {
            guard let blob = docImageBlobId(image: ref) else { continue }
            picturesInFlight += 1
            background({ () -> Data in
                let container = try drive.getDocBlob(volume: volume, blob: blob)
                return try docImageUnpack(container: container, image: ref)
            }) { me, result in
                me.picturesInFlight -= 1
                guard case .success(let bytes) = result else { NSLog("docs: a copy's picture did not open"); return }
                me.placePicture(key: ref.blob, bytes: bytes, alt: ref.alt)
            }
        }
    }

    /// «Размер с версиями» in «Сведения»: the document and its pictures now, and with its kept versions.
    public func size() async -> DocSize? {
        guard let stream, let text else { return nil }
        let refs = text.runs().compactMap { run -> DocImageRef? in
            guard case .image(let id)? = run.attrs.object else { return nil }
            return text.image(id: id)?.image
        }
        return await withCheckedContinuation { (cont: CheckedContinuation<DocSize?, Never>) in
            work.async { cont.resume(returning: try? stream.size(images: refs)) }
        }
    }

    /// The imported file's comments (event 14 `fromFile`): each written by this device, under its thread
    /// (Word's replies share it, in order), with the name and date the file gives — shown as «Автор в файле», never as
    /// an account. Queued and sent with the copy's next flush.
    private func placeImportedComments(_ comments: [DocImportedComment]) {
        guard !comments.isEmpty, let session, let author else { return }
        for comment in comments {
            let event = DocCommentEvent(thread: comment.thread, event: .fromFile, target: Data(), text: comment.text, mentions: [],
                                        fromFile: DocFromFile(author: comment.fileAuthor, at: comment.fileDate))
            do {
                let queued = try store.outbox.queueComment(session: session, event: event, author: author)
                seen[queued.hash] = Date()
            } catch {
                NSLog("docs: an imported comment: %@", String(describing: error))
            }
        }
        countUnsent()
        flush()
        onComments()
    }

    /// what this device shows now, edits not sent included, as a copy's content — when the document was
    /// moved while they waited (the old stream takes nothing more). Nil with nothing unsent.
    public func offlineSeed() -> DocCopySeed? {
        guard unsent > 0 else { return nil }
        return currentSeed()
    }

    /// What this device shows now as a new document's content: always a version's
    /// saved copy for a new peer — never `state`, whose co-authors' edits the core refuses in a new document.
    public func currentSeed() -> DocCopySeed? {
        guard let text else { return nil }
        let peer = docNewPeer()
        guard let state = try? text.openVersion(version: text.version()).saveCopy(peer: peer) else { return nil }
        return DocCopySeed(state: state, peer: peer)
    }

    /// The queue at this place goes once its edits are in a copy: the old stream will never take them.
    public func dropQueue() {
        try? store.outbox.forget(volume: volume, docId: docId)
        unsent = 0
    }

    /// «Повторить» on the failed screen and «Открыть заново» (`gap`, `conflict`).
    public func reopen() {
        close(saving: true)
        stalled = false
        problem = nil
        readOnly = false
        moving = false
        movingSince = nil
        open()
    }

    // MARK: Records

    /// `epochKey`: an epoch record's k_e, opened by the extension on the connection's thread before the record came here.
    fileprivate func received(_ record: DocStreamRecord, epochKey: Data?) {
        guard let session, let text, !stalled else { return }
        do {
            switch record.kind {
            case .update:
                session.noteTime(seq: record.seq, at: record.at)
                let accepted = try text.acceptUpdate(session: session, seq: record.seq, header: record.header, body: record.body,
                                                     signature: record.signature)
                if let seen = Self.modified(session) { lastEdit = seen }
                if createdAt == nil, record.seq <= 3 { createdAt = Date(timeIntervalSince1970: TimeInterval(record.at)) }
                if !accepted.`repeat` { onRemoteChange() }
            case .comment:
                let accepted = try session.acceptCommentAt(seq: record.seq, at: record.at, header: record.header, body: record.body, signature: record.signature)
                if !accepted.`repeat` { onComments() }
            case .epoch:
                guard let epochKey else { throw DocNetError.Failed(code: .offline, detail: "epoch key", retryAfter: nil, next: nil, generation: nil, accounts: [], movedTo: nil, moveFrom: nil, moveNode: nil, moveKind: nil, movingSince: nil, movingBy: nil) }
                try session.addEpochKey(epoch: DocNumbered(seq: record.seq, bytes: record.body, signature: record.signature), epochKey: epochKey)
            case .snapshot:
                // The chain of snapshots goes on; its version shows in `namedVersions()`. Nothing to download.
                let checked = try session.checkSnapshot(snapshot: DocNumbered(seq: record.seq, bytes: record.body, signature: record.signature), newcomer: false)
                try session.takeSnapshot(snapshotId: checked.snapshotId)
                session.noteTime(seq: record.seq, at: record.at)
                if let seen = Self.modified(session) { lastEdit = seen }
            case .binding:
                onMoved()
                return
            }
        } catch DocError.Refused(.unknownDevice, _, _) where !waitingForDevices.contains(where: { $0.0.seq == record.seq }) {
            // Someone who joined while it was open: their devices fetched, then the record checked again.
            waitingForDevices.append((record, epochKey))
            firstRefused = min(firstRefused ?? record.seq, record.seq)
            if waitingForDevices.count == 1 { fetchDevicesAgain() }
            applied = max(applied, record.seq)
            return
        } catch DocError.Refused(let code, let notice, let detail) {
            NSLog("docs: record %llu refused: %@ (%@)", record.seq, String(describing: code), detail)
            firstRefused = min(firstRefused ?? record.seq, record.seq)
            // A newer format than this app reads: nothing more is written here until it is updated.
            if notice == .updateApp { readOnly = true }
            let named = Self.signatureChecked(code) ? store.name(account: record.account) : nil
            report(DocProblem.from(notice, author: named, serverTime: Date(timeIntervalSince1970: TimeInterval(record.at)),
                                   snapshotDate: nil, comment: record.kind == .comment, device: device))
        } catch {
            NSLog("docs: record %llu: %@", record.seq, String(describing: error))
            stall()
            return
        }
        applied = max(applied, record.seq)
        saveSoon()
    }

    private func stall() {
        stalled = true
        live?.pause()
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, self.stalled else { return }
            self.reopen()
        }
    }

    /// The document's devices asked of the extension again (off the main thread), given to the session, and the records
    /// that waited for them checked again in their order; one still unknown is refused as any other.
    private func fetchDevicesAgain() {
        let drive = self.drive, volume = self.volume, docId = self.docId
        background({ try drive.devices(volume: volume, docId: docId) }) { me, result in
            let waiting = me.waitingForDevices
            if case .success(let devices) = result, let session = me.session {
                _ = try? session.addDevices(devices: devices)
            }
            // Taken unless refused again (the check below sets the mark's limit anew then).
            if !waiting.isEmpty, me.firstRefused == waiting.map(\.0.seq).min() { me.firstRefused = nil }
            for (record, key) in waiting { me.received(record, epochKey: key) }
            me.waitingForDevices.removeAll { item in waiting.contains { $0.0.seq == item.0.seq } }
        }
    }

    /// the author is named only when the signature checked.
    nonisolated static func signatureChecked(_ code: DocRefusalCode) -> Bool {
        switch code {
        case .malformed, .unknownDevice, .badSignature, .deviceConflict: return false
        default: return true
        }
    }

    /// The stream's word on the role: down to «Просмотр» — read only, with edits unsent the line «Изменения
    /// не сохраняются…» and «Сохранить копию» (the platform shows the capsule «Вам оставили только просмотр» when nothing
    /// is unsent); up again — writing comes back and the queue goes. A lost access stays `closed(forbidden)`.
    fileprivate func roleSaid(_ next: ZeytDocs.DocRole) {
        role = next
        if docRoleMayWrite(role: next) {
            guard lowered else { return }
            lowered = false
            if !moving { readOnly = false }
            if problem?.action == .saveCopy, problem?.phrase == 6 { problem = nil }
            flush()
        } else {
            _ = queueOwnEdits()
            guard !readOnly || !lowered else { return }
            lowered = true
            readOnly = true
            if unsent > 0 { report(DocProblem.from(.forbidden, device: device)) }
        }
    }

    fileprivate func presence(_ p: DocPresenceIn) {
        guard let session, let seen = try? session.checkPresence(header: p.header, body: p.body, signature: p.signature) else { return }
        // This device's own presence comes back too: not a co-author.
        if let author, seen.account == author.account, seen.device == author.device { return }
        let key = seen.account + ":" + seen.device.map { String(format: "%02x", $0) }.joined()
        let (caret, anchor) = Self.selection(from: seen.selection)
        let person = DocCoauthor(id: key, name: store.name(account: seen.account) ?? "", seed: Self.seed(seen.account),
                                 caret: caret, anchor: anchor, moved: Date())
        if let i = coauthors.firstIndex(where: { $0.id == key }) { coauthors[i] = person } else { coauthors.append(person) }
        pruneCoauthors()
        // Those who stop sending leave on time, not at the next event (the platforms' clocks differ): looked at every
        // 5 s while anyone is here.
        if pruneTimer == nil {
            pruneTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.pruneCoauthors()
                    if self.coauthors.isEmpty { self.pruneTimer?.invalidate(); self.pruneTimer = nil }
                }
            }
        }
    }

    private var pruneTimer: Timer?

    /// Co-authors whose presence stopped coming (they closed the document, lost the network) leave 45 s after their
    /// last one (net/README §3): an open document repeats its presence every 15 s even while nobody moves.
    nonisolated static let coauthorFor: TimeInterval = 45
    private func pruneCoauthors() {
        let gone = coauthors.filter { Date().timeIntervalSince($0.moved) > Self.coauthorFor }
        if !gone.isEmpty { coauthors.removeAll { Date().timeIntervalSince($0.moved) > Self.coauthorFor } }
    }

    /// The bytes of a selection in presence (the same on every platform): the caret's and the anchor's cursors of the
    /// model (`DocTextModel.cursor(at:before:)`), each after its length as two bytes big-endian. The anchor is empty for a
    /// caret alone.
    public nonisolated static func selection(caret: Data, anchor: Data?) -> Data {
        var out = Data()
        for part in [caret, anchor ?? Data()] {
            let n = UInt16(min(part.count, Int(UInt16.max)))
            out.append(UInt8(n >> 8)); out.append(UInt8(n & 0xff))
            out.append(part.prefix(Int(n)))
        }
        return out
    }

    public nonisolated static func selection(from bytes: Data) -> (caret: Data?, anchor: Data?) {
        var parts: [Data] = []
        var i = bytes.startIndex
        while parts.count < 2, i + 2 <= bytes.endIndex {
            let n = Int(bytes[i]) << 8 | Int(bytes[i + 1])
            i += 2
            guard i + n <= bytes.endIndex else { return (nil, nil) }
            parts.append(bytes.subdata(in: i..<(i + n)))
            i += n
        }
        let caret = parts.first.flatMap { $0.isEmpty ? nil : $0 }
        let anchor = parts.count > 1 ? (parts[1].isEmpty ? nil : parts[1]) : nil
        return (caret, anchor)
    }

    /// An account's avatar colour, steady across launches and platforms (FNV-1a of the account, eight tones).
    public nonisolated static func seed(_ account: String) -> Int {
        Int(account.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 } % 8)
    }

    fileprivate func state(_ s: DocLiveState) {
        switch s {
        case .connecting: connection = .connecting
        case .live:
            connection = .live
            flush()
        case .waiting(let ms): connection = .offline(retry: Date().addingTimeInterval(TimeInterval(ms) / 1000))
        case .needsToken:
            refreshToken()
        case .paused: connection = .paused
        case .closed(let code):
            connection = .closed
            if let code { fail(opening: DocNetError.Failed(code: code, detail: "live", retryAfter: nil, next: nil, generation: nil, accounts: [], movedTo: nil, moveFrom: nil, moveNode: nil, moveKind: nil, movingSince: nil, movingBy: nil)) }
        }
    }

    // MARK: Own edits

    /// After typing (the platform's 100–300 ms timer): this device's new edits go to the queue sealed but unsigned —
    /// an app that closes keeps them — then out. The storage extension signs them in batches as they are sent.
    public func sendEdits() {
        if !coauthors.isEmpty { pruneCoauthors() }
        guard queueOwnEdits() else { return }
        flush()
        if session?.snapshotDue() == true { snapshot() }
    }

    /// This device's new edits sealed into the queue (SQLCipher) and the copy saved soon; true when there were some.
    private func queueOwnEdits() -> Bool {
        guard let text, let session, let author, !readOnly else { return false }
        do {
            let outgoing = try text.takeOutgoing()
            guard !outgoing.isEmpty else { return false }
            if unsent == 0 { queuedAfter = applied }
            _ = try store.outbox.queueEdits(session: session, outgoing: outgoing, author: author)
            lastEdit = DocModified(account: author.account, at: Date())
            countUnsent()
            saveSoon()
            return true
        } catch {
            NSLog("docs: queueing edits: %@", String(describing: error))
            report(DocProblem.from(.refusedRecord(staleKeyOrRotate: false), device: device))
            return false
        }
    }

    // MARK: Comments

    /// When this device first saw an entry the session gave no server time for (its own, before the record comes back).
    private var seen: [Data: Date] = [:]

    /// The threads as the session folds the comment events, for the screens' DocComments.
    public func threads() -> [DocCommentThread] {
        guard let session else { return [] }
        return session.threads().map { thread in
            DocCommentThread(id: Self.hex(thread.id), entries: thread.entries.filter { !$0.deleted }.map { entry in
                // The server's time of the entry's last change; this device's first sight only for an entry without one.
                let at = entry.at.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? seen[entry.hash] ?? Date()
                seen[entry.hash] = at
                return DocCommentThread.Entry(id: Self.hex(entry.hash), author: store.name(account: entry.author) ?? "",
                                              authorSeed: Self.seed(entry.author), text: entry.text, at: at, edited: entry.edited,
                                              account: entry.author,
                                              carriedBy: entry.carriedBy.map { store.name(account: $0) ?? "" },
                                              fileAuthor: entry.fromFile.map(\.author).flatMap { $0.isEmpty ? nil : $0 },
                                              fileDate: entry.fromFile?.at.map { Date(timeIntervalSince1970: TimeInterval($0)) })
            }, resolved: thread.resolved)
        }.filter { !$0.entries.isEmpty }
    }

    /// The document's name from its text: the first line that is not empty, without line breaks, at most 80
    /// characters; nil for an empty document. (The model's `titleCandidate` takes this place when it comes.)
    public static func titleCandidate(_ text: String) -> String? {
        let line = text.replacingOccurrences(of: "\u{FFFC}", with: "").split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        return line.map { String($0.prefix(80)) }
    }

    nonisolated static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    nonisolated static func bytes(hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var out = Data(capacity: hex.count / 2)
        var i = hex.startIndex
        while i < hex.endIndex {
            let next = hex.index(i, offsetBy: 2)
            guard let byte = UInt8(hex[i..<next], radix: 16) else { return nil }
            out.append(byte); i = next
        }
        return out
    }

    // MARK: Snapshots

    private var snapshotting = false

    /// A snapshot of the document as this device has it, when the session says one is due (500 edits or 1 MiB since the
    /// last) or when asked (`force`: a version is being named). Only with «Правка». Sealed here, its blob sent by the
    /// extension, its manifest signed by it; another device's newer snapshot first (`snapshotBehind`) is fine — it comes
    /// as a record.
    public func snapshot(force: Bool = false, then done: (@MainActor (Bool) -> Void)? = nil) {
        guard let text, let session, let author, let stream, let signer, !readOnly, !snapshotting,
              force || session.snapshotDue() else { done?(false); return }
        func random() -> Data { Data((0..<16).map { _ in UInt8.random(in: 0...255) }) }
        let blobId = random()
        let sealed: DocUnsignedSnapshot
        do {
            sealed = try session.sealSnapshot(author: author, snapshotId: random(), blob: blobId, prev: session.lastSnapshot(), state: try text.snapshotState(session: session))
        } catch {
            NSLog("docs: sealing a snapshot: %@", String(describing: error))
            done?(false); return
        }
        snapshotting = true
        let drive = self.drive, volume = self.volume
        background({ () -> Bool in
            let file = try docSnapshotPack(blobId: blobId, snapshotKey: sealed.snapshotKey, state: sealed.statePlain)
            _ = try drive.putDocBlob(volume: volume, contents: file)
            guard let signature = try signer.sign(batch: [sealed.manifest.toSign]).first else { return false }
            do {
                let posted = try stream.postSnapshot(manifest: sealed.manifest.bytes, signature: signature)
                // Taken now, not at its echo: the next snapshot names it as `prev` (the echo then checks as a repeat).
                try session.takeOwnSnapshot(seq: posted.seq, manifest: sealed.manifest.bytes, signature: signature)
            } catch DocNetError.Failed(.snapshotBehind, _, _, _, _, _, _, _, _, _, _, _) {
                return false
            }
            return true
        }) { me, result in
            me.snapshotting = false
            if case .failure(let error) = result { NSLog("docs: snapshot: %@", String(describing: error)) }
            done?((try? result.get()) ?? false)
        }
    }

    /// This device's cursor or selection (the model's selection bytes) for co-authors: the connection seals, signs and
    /// sends at most 10 a second; without the extension nothing goes.
    public func setSelection(_ selection: Data) {
        guard let live, let session, let signer, let author, !readOnly else { return }
        live.setPresence(session: session, signer: signer, author: author, selection: selection)
    }

    /// The open stream, for «Прежние версии» (DocNetVersions reads the server's snapshots through it).
    var streamForVersions: DocStream? { stream }

    /// «Назвать версию» / taking the name off: comment event 10 or 11 on the snapshot, queued and
    /// signed at the next flush, and the snapshot's «хранить» mark so the server keeps it while it has a name.
    func nameVersion(snapshotId: Data, manifestHash: Data, name: String?) throws {
        guard let session, let author, let stream, !readOnly else { throw CocoaError(.fileWriteNoPermission) }
        let event = DocCommentEvent(thread: snapshotId, event: name == nil ? .unnameVersion : .nameVersion, target: manifestHash,
                                    text: name ?? "", mentions: [], fromFile: nil)
        _ = try store.outbox.queueComment(session: session, event: event, author: author)
        countUnsent()
        let keep = name != nil
        background({ try stream.keepSnapshot(snapshotId: snapshotId, keep: keep) }) { me, result in
            if case .failure(let error) = result { NSLog("docs: keep mark: %@", String(describing: error)) }
            me.flush()
        }
    }

    /// This device's selection in the text (UTF-16), as co-authors see it: called when it changes (the connection sends
    /// at most 10 a second).
    public func setSelection(from: Int, to: Int) {
        guard let text, let caret = try? text.cursor(at: UInt32(max(0, to)), before: false) else { return }
        let anchor = from == to ? nil : try? text.cursor(at: UInt32(max(0, from)), before: false)
        setSelection(Self.selection(caret: caret, anchor: anchor))
    }

    /// Sends the queue, signed first. Nothing is repeated by itself: a lost answer leaves the record queued for the next
    /// call.
    /// Stand checks only: edits wait in the queue (as with a bad network) while this is set.
    nonisolated(unsafe) public static var holdsSending = false

    public func flush() {
        guard let stream, let signer, phase == .ready, !Self.holdsSending else { return }
        let outbox = store.outbox
        background({ try stream.flush(outbox: outbox, signer: signer) }) { $0.flushed($1) }
    }

    private func flushed(_ result: Result<DocFlushed, Error>) {
        switch result {
        case .success(let f):
            unsent = Int(f.left)
            if f.left == 0 { queuedAfter = nil }
            awaitingSignature = false
            serverTrouble = nil
            rateTries = 0
            if problem?.phrase == 6, !readOnly { problem = nil }
        case .failure(DocNetError.Failed(let code, let detail, let retryAfter, _, _, _, let movedTo, let from, let node, let kind, let since, let by)):
            NSLog("docs: flush stopped: %@ (%@)", String(describing: code), detail)
            noteMove(kind: kind, since: since, from: from, to: code == .moved ? nil : movedTo, by: by, node: node)
            countUnsent()
            handle(code, detail: detail, retryAfter: retryAfter, movedTo: movedTo)
        case .failure(let error):
            NSLog("docs: flush: %@", String(describing: error))
            countUnsent()
        }
    }

    private func handle(_ code: DocNetCode, detail: String, retryAfter: UInt32?, movedTo: Data? = nil) {
        switch code {
        case .deviceRemoved:
            removedHere()
        case .offline, .unknownOutcome:
            retryFlush(after: 5)
        case .noComment:
            // A mention of a comment the server does not have yet: the comment goes first; tried again shortly.
            retryFlush(after: 2)
        case .noAccess:
            // The server refused a mention of people without access (the sheet of the design notes asks before sending):
            // phrase 6 with «Сохранить копию», as for a refused record.
            report(DocProblem.from(.refusedRecord(staleKeyOrRotate: false), device: device))
        case .auth:
            refreshToken()
            if !reopened { reopened = true; retryFlush(after: 1) } else { report(DocProblem.from(.auth, device: device)) }
        case .forbidden:
            readOnly = true
            lowered = true
            report(DocProblem.from(.forbidden, device: device))
        case .notFound: phase = .notFound
        case .gone: phase = .gone
        case .signer:
            // The extension did not sign (away, or over its rate): the records wait in the queue.
            awaitingSignature = true
            retryFlush(after: 10)
        case .epochChanged:
            changeEpoch()
        case .refusedRecord where detail.contains("stale_key") || detail.contains("rotate"):
            changeEpoch()
        case .gap, .conflict:
            if !reopened { reopened = true; reopen() } else { report(DocProblem.from(.refusedRecord(staleKeyOrRotate: false), device: device)) }
        case .snapshotBehind:
            break
        case .rateLimited:
            rateTries += 1
            if rateTries <= 3 { retryFlush(after: TimeInterval(retryAfter ?? 5)) } else { serverFailing() }
        case .server:
            serverFailing()
        case .tooLarge:
            report(DocProblem.from(.tooLarge, device: device))
        case .quota, .refusedRecord:
            report(DocProblem.from(.refusedRecord(staleKeyOrRotate: false), device: device))
        case .unsupported:
            report(DocProblem.updateApp)
        case .moving, .notReady, .movingIn, .movePending:
            // Being moved: read only here, the queue kept and tried again later.
            readOnly = true
            moving = true
            retryFlush(after: 30)
        case .moved:
            // Moved while open: the platform opens it at its new place, or says it is not available.
            readOnly = true
            moving = false
            phase = .moved(to: movedTo)
        }
    }

    /// `server`: silent for its first minute, then phrase 6; tries again meanwhile.
    private func serverFailing() {
        let since = serverTrouble ?? Date()
        serverTrouble = since
        if let p = DocProblem.from(.server, lasting: Date().timeIntervalSince(since), device: device) { report(p) }
        retryFlush(after: 15)
    }

    private func retryFlush(after seconds: TimeInterval) {
        flushTimer?.invalidate()
        flushTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.flush() }
        }
    }

    /// a new epoch through the extension (or another device's, written first), the queue checked against the
    /// stream and sealed again under it, then sent — one call; an error leaves the queue whole, to try again.
    private func changeEpoch() {
        guard let stream, let session, let signer, let author else { return }
        let outbox = store.outbox, keys: DocEpochKeys = drive, after = queuedAfter ?? 0
        background({ try stream.changeEpoch(session: session, outbox: outbox, keys: keys, signer: signer, after: after, author: author) }) { me, result in
            switch result {
            case .success: me.countUnsent(); me.flush()
            case .failure(let error): NSLog("docs: epoch change: %@", String(describing: error)); me.retryFlush(after: 10)
            }
        }
    }

    /// The extension's token is short: a new one before the next call (off the main thread: it is a call to it).
    private func refreshToken() {
        guard let stream else { return }
        let drive = self.drive
        background({ try drive.token() }) { me, result in
            guard case .success(let token) = result else { me.retryFlush(after: 5); return }
            stream.setToken(token: token)
            me.live?.resume()
            me.flush()
        }
    }

    /// The app refreshed its token.
    public func setToken(_ token: String) {
        stream?.setToken(token: token)
        live?.resume()
    }

    private func countUnsent() {
        unsent = (try? store.outbox.pending(volume: volume, docId: docId).count) ?? unsent
    }

    private func report(_ p: DocProblem?) {
        guard let p, p != problem else { return }
        problem = p
    }

    /// The person closed the line or acted on it.
    public func dismissProblem() { problem = nil }

    // MARK: Keeping (after applying, now and then and on closing)

    private func saveSoon() {
        guard saveTimer == nil else { return }
        saveTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.saveTimer = nil; self?.save() }
        }
    }

    /// The copy first, then the mark: a copy newer than its mark only takes some records again (the model ignores
    /// what it has); a mark newer than the copy would lose them.
    public func save() {
        guard phase != .deviceRemoved, let text, let session else { return }
        do {
            try store.saveLocalCopy(DocLocalCopy(state: try text.state(), peer: text.peer()), volume: volume, docId: docId)
            try store.outbox.saveMark(volume: volume, docId: docId, mark: try session.mark(), after: firstRefused.map { min(applied, $0 - 1) } ?? applied)
        } catch {
            NSLog("docs: keeping the document: %@", String(describing: error))
        }
    }

    // MARK: Background and closing

    public func pause() { save(); live?.pause() }
    public func resume() { live?.resume(); flush() }

    /// This device is removed: closed at once, nothing saved or queued, the text gone from the screen;
    /// then the app wipes (`onDeviceRemoved`). Never from anything but the explicit word (the bridge's `deviceRemoved`).
    private func removedHere() {
        guard phase != .deviceRemoved else { return }
        movingRetry?.invalidate(); movingRetry = nil
        phase = .deviceRemoved
        close(saving: false)
        unsent = 0
        readOnly = true
        Self.onDeviceRemoved?()
    }

    public func close(saving: Bool = true) {
        pruneTimer?.invalidate()
        pruneTimer = nil
        onlineRetry?.invalidate(); onlineRetry = nil
        saveTimer?.invalidate(); saveTimer = nil
        flushTimer?.invalidate(); flushTimer = nil
        if saving { save() }
        live?.stop()
        live = nil
        listener = nil
        stream = nil
        session = nil
        text = nil
        connection = .closed
    }
}

private struct WeakDocument: @unchecked Sendable { weak var document: DocNetDocument? }
/// A result handed from the network queue to the main thread, once.
private struct Carried<T>: @unchecked Sendable { let value: T }

extension DocNetDocument: DocCommentSink {
    /// A comment, reply, edit, resolve or delete: a signed event of the thread, queued and sent with the next flush.
    public func comment(_ event: DocEvent, thread: String, target: String?, text: String, mentions: [String]) {
        guard let session, let author, !readOnly, let id = Self.bytes(hex: thread) else { return }
        let event = DocCommentEvent(thread: id, event: event, target: target.flatMap { Self.bytes(hex: $0) } ?? Data(),
                                    text: text, mentions: mentions, fromFile: nil)
        do {
            let queued = try store.outbox.queueComment(session: session, event: event, author: author)
            seen[queued.hash] = Date()
            countUnsent()
            flush()
        } catch {
            NSLog("docs: queueing a comment: %@", String(describing: error))
            report(DocProblem.from(.refusedRecord(staleKeyOrRotate: false), device: device))
        }
    }
}

/// The live connection calls on its own thread, in order; everything goes to the main thread in the same order.
private final class Listener: DocLiveListener, @unchecked Sendable {
    weak var document: DocNetDocument?
    let drive: DocDrive
    let volume: Data
    init(_ document: DocNetDocument, drive: DocDrive, volume: Data) { self.document = document; self.drive = drive; self.volume = volume }
    func onRecord(record: DocStreamRecord) {
        // An epoch's key comes from the extension here, in the records' order, so the edits after it find it.
        var key: Data?
        if record.kind == .epoch {
            do { key = try drive.openDocEpoch(volume: volume, record: record.body, signature: record.signature) }
            catch { NSLog("docs: opening epoch %llu: %@", record.seq, String(describing: error)) }
        }
        let epochKey = key
        DispatchQueue.main.async { [weak self] in self?.document?.received(record, epochKey: epochKey) }
    }
    func onPresence(presence: DocPresenceIn) { DispatchQueue.main.async { [weak self] in self?.document?.presence(presence) } }
    func onState(state: DocLiveState) { DispatchQueue.main.async { [weak self] in self?.document?.state(state) } }
    func onRole(role: ZeytDocs.DocRole) { DispatchQueue.main.async { [weak self] in self?.document?.roleSaid(role) } }
}

/// The devices a session knows (DocDevicesSource): the list it opened with, and what was fetched since — never a call to
/// the extension from inside a record's check (that runs on the main thread).
final class DocKnownDevices: DocDevicesSource, @unchecked Sendable {
    private let list: [DocDevice]
    init(_ list: [DocDevice]) { self.list = list }
    func devices() throws -> [DocDevice] { list }
}
