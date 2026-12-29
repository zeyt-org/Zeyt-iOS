import Foundation

/// «Прежние версии» of an account document (: a version is a snapshot): the server's
/// snapshots, each checked by the session (`knownSnapshot`), with the names the comment stream gave them. A version the
/// model's history still holds opens from it (`openVersion`); an older one comes from its snapshot's blob through the
/// storage extension, downloaded once when it is first chosen. Shared by the iPhone and the Mac.
@MainActor public final class DocNetVersions: DocVersionSource {
    struct Entry {
        var item: DocVersionItem
        var heads: [DocVersion]
        var blob: Data
        var snapshotKey: Data
        var manifestHash: Data
        var snapshotId: Data
    }

    private let document: DocNetDocument
    private let text: DocText
    private let drive: DocDrive
    private var entries: [Entry] = []
    /// Snapshots' states downloaded for versions the history no longer holds.
    private var states: [String: Data] = [:]
    private var fetching: Set<String> = []
    /// Whose edits a peer's are (the session's signed headers) and their names: «Показать изменения» in their colours.
    var authorOfPeer: (UInt64) -> DocCoauthor? = { _ in nil }
    /// A blob arrived: the screen reads the chosen version again (`DocVersions.reload`).
    public var onFetched: () -> Void = {}

    init(document: DocNetDocument, text: DocText, drive: DocDrive, entries: [Entry]) {
        self.document = document
        self.text = text
        self.drive = drive
        self.entries = entries
    }

    /// «Автор снимка» is said only of someone else's snapshot: the signing account, or nil when
    /// it is this device's own account. The newcomer's trusted author and the versions' rows ask the same.
    public nonisolated static func shownAuthor(_ signer: String?, me: String?) -> String? {
        guard let signer, !signer.isEmpty, signer != me else { return nil }
        return signer
    }

    /// Reads the server's snapshots off the main thread and checks each; nil when the document is not open or the
    /// network failed.
    public static func load(_ document: DocNetDocument, drive: DocDrive, names: @escaping @MainActor (String) -> String?) async -> DocNetVersions? {
        guard let text = document.text, let session = document.session, let stream = document.streamForVersions else { return nil }
        let me = document.account
        let carried = Carry(stream: stream, session: session)
        let loaded: [Entry]? = await Task.detached(priority: .userInitiated) { () -> [Entry]? in
            guard let snapshots = try? carried.stream.snapshots() else { return nil }
            var out: [Entry] = []
            for s in snapshots {
                let numbered = DocNumbered(seq: s.seq, bytes: s.manifest, signature: s.signature)
                // A snapshot the session does not believe is not a version.
                guard let known = try? carried.session.knownSnapshot(snapshot: numbered) else { continue }
                let id = known.snapshotId.map { String(format: "%02x", $0) }.joined()
                let named = carried.session.namedVersions().last { $0.snapshotId == known.snapshotId }
                // The names are the main thread's to find (below): the accounts for now. The snapshot's author is the
                // account whose signature the session checked («Автор снимка» always in view).
                out.append(Entry(item: DocVersionItem(id: id, at: Date(timeIntervalSince1970: TimeInterval(s.at)),
                                                      authors: [s.account], name: named?.name,
                                                      snapshotAuthor: DocNetVersions.shownAuthor(known.author, me: me)),
                                 heads: known.heads.map { DocVersion(peer: $0.peer, next: $0.next) }, blob: known.blob,
                                 snapshotKey: known.snapshotKey, manifestHash: known.manifestHash, snapshotId: known.snapshotId))
            }
            return out
        }.value
        guard var loaded else { return nil }
        for i in loaded.indices {
            loaded[i].item.authors = loaded[i].item.authors.compactMap { names($0) }
            loaded[i].item.snapshotAuthor = loaded[i].item.snapshotAuthor.flatMap { names($0) }
        }
        let now = Entry(item: DocVersionItem(id: "now", at: Date(), authors: [], isCurrent: true), heads: [], blob: Data(),
                        snapshotKey: Data(), manifestHash: Data(), snapshotId: Data())
        let versions = DocNetVersions(document: document, text: text, drive: drive, entries: [now] + loaded)
        versions.authorOfPeer = { [weak session = document.session] peer in
            guard let author = session?.authorOf(peer: peer) else { return nil }
            return DocCoauthor(id: author.account, name: names(author.account) ?? "", seed: DocNetDocument.seed(author.account))
        }
        return versions
    }

    private struct Carry: @unchecked Sendable { let stream: DocStream; let session: DocSession }

    // MARK: DocVersionSource

    public func versions() -> [DocVersionItem] { entries.map(\.item) }

    public func open(_ id: String) throws -> DocVersionReading {
        guard let i = entries.firstIndex(where: { $0.item.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        let entry = entries[i]
        let before = entries.dropFirst(i + 1).first { !$0.item.isCurrent }?.heads ?? []
        if entry.item.isCurrent { return Reading(author: authorOfPeer, view: try text.openVersion(version: text.version()), since: before) }
        if let view = try? text.openVersion(version: entry.heads) { return Reading(author: authorOfPeer, view: view, since: before) }
        if let state = states[id] { return Reading(author: authorOfPeer, view: try text.openSnapshotVersion(state: state), since: before) }
        fetch(entry)
        throw CocoaError(.fileReadNoPermission)
    }

    /// The blob of a version the history no longer holds, downloaded through the extension and opened with k_s.
    private func fetch(_ entry: Entry) {
        let id = entry.item.id
        guard !fetching.contains(id) else { return }
        fetching.insert(id)
        let drive = self.drive, volume = document.volume, blob = entry.blob, key = entry.snapshotKey
        Task { @MainActor [weak self] in
            let state = await Task.detached { () -> Data? in
                guard let container = try? drive.getDocBlob(volume: volume, blob: blob) else { return nil }
                // The engine's state after the blob's head: what the model's snapshot versions read.
                guard let plain = try? docSnapshotUnpack(container: container, snapshotKey: key).state else { return nil }
                return try? docSnapshotModelState(statePlain: plain)
            }.value
            guard let self else { return }
            self.fetching.remove(id)
            if let state { self.states[id] = state; self.onFetched() }
        }
    }

    public func restore(_ id: String) throws {
        guard let entry = entries.first(where: { $0.item.id == id }), !entry.item.isCurrent else { return }
        // A restore is a new edit by the person restoring: the history is not rewritten.
        if (try? text.openVersion(version: entry.heads)) != nil {
            try text.restoreVersion(version: entry.heads)
        } else if let state = states[id] {
            try text.restoreSnapshotVersion(state: state)
        } else {
            throw CocoaError(.fileReadNoPermission)
        }
        document.sendEdits()
    }

    /// «Сохранить копию» of an account's document: the version's state for a new document (`DocNetDocument.createCopy`,
    /// `openCreated(from:)`), saved for the peer that will write it.
    public func copySeed(_ id: String) throws -> DocCopySeed {
        guard let reading = try open(id) as? Reading else { throw CocoaError(.fileNoSuchFile) }
        let peer = docNewPeer()
        return DocCopySeed(state: try reading.view.saveCopy(peer: peer), peer: peer)
    }

    public func copy(_ id: String) throws -> DocTextModel {
        let reading = try open(id)
        guard let reading = reading as? Reading else { throw CocoaError(.fileNoSuchFile) }
        let peer = docNewPeer()
        return try DocText.open(state: try reading.view.saveCopy(peer: peer), peer: peer)
    }

    /// «Назвать версию»: comment event 10 on the snapshot (thread = its id, target = H(manifest)) and the «хранить» mark;
    /// taking the name off is event 11 and the mark off.
    public func name(_ id: String, _ name: String?) throws {
        guard let i = entries.firstIndex(where: { $0.item.id == id }), !entries[i].item.isCurrent else { return }
        let entry = entries[i]
        try document.nameVersion(snapshotId: entry.snapshotId, manifestHash: entry.manifestHash, name: name)
        entries[i].item.name = name
    }

    /// The version's text and «Показать изменения» from the version before it.
    final class Reading: DocVersionReading {
        let view: DocVersionView
        let since: [DocVersion]
        let author: (UInt64) -> DocCoauthor?
        init(author: @escaping (UInt64) -> DocCoauthor?, view: DocVersionView, since: [DocVersion]) { self.author = author; self.view = view; self.since = since }
        func runs() -> [DocRun] { view.runs() }
        func table(id: String) -> DocTable? { view.table(id: id) }
        func image(id: String) -> DocImage? { view.image(id: id) }
        func changes() throws -> [DocRedlinePiece] {
            try view.changes(since: since).text.map { piece in
                switch piece {
                case .kept(let text): return DocRedlinePiece(text: text, mark: .kept, author: nil)
                // A peer the session knows only from a snapshot (a newcomer's history) stays in a neutral colour.
                case .inserted(let text, let peer): return DocRedlinePiece(text: text, mark: .inserted, author: author(peer))
                case .deleted(let text, let peer): return DocRedlinePiece(text: text, mark: .deleted, author: peer.flatMap(author))
                }
            }
        }
    }
}
