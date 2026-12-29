import FileProvider
import Combine
import Foundation

/// What a person may do in the document. The roles above «Правка» edit the same way.
enum DocRole: Equatable, Sendable {
    case view, edit, manage, owner
    var edits: Bool { self != .view }
}

/// What «Файлы» hand the editor when they open a document (the design notes here). Stable: the storage's screens build it.
struct DocOpenRequest: Equatable {
    /// The volume (personal or a shared folder) and the node of kind `doc` in it.
    var volume: String
    var node: String
    /// The node's `zeyt.doc-id` attribute: the document's stream.
    var docId: String
    /// The node's name, shown until the document says otherwise.
    var name: String
    /// The person's role in the volume, known before opening: «Просмотр» gets no caret and no keyboard.
    var role: DocRole
    /// The demonstration (DEV button, App Review): the demo document, no network.
    var preview: Bool
    /// This device has just made the document (`DocNetDocument.create`): it opens with the creator's first edit.
    var created = false
    /// A copy of a version just made (`DocNetDocument.createCopy`): it opens with the version's content.
    var seed: DocCopySeed? = nil
    /// The File Provider identifier of the node's folder when «Файлы» said it on opening (FilesForDocs.Opened.parent);
    /// nil — ask them (FilesForDocs.parentOf). «Сохранить копию» goes there.
    var parent: String? = nil
}

/// What the document's header says under the name: nothing in the normal state.
enum DocHeaderState: Equatable, Sendable {
    case normal
    /// «Нет сети · изменения на этом iPhone»: editing goes on.
    case offline
    /// «Только просмотр».
    case readOnly
    /// «Нужно решение»: only when the person must decide (save a copy, sign in).
    case attention
    /// «Только просмотр · документ перемещается» / «· готовится к совместной работе»: at the old place.
    case moving
    /// «Не сохраняется» (phrase 6).
    case notSaving
}

/// How the document is, besides its text.
enum DocLoad: Equatable, Sendable {
    /// The skeleton of the header and grey lines; after 2 s «Загружаем документ…».
    case loading
    case ready
    /// Not on this device and no network.
    case offlineNotDownloaded
    /// The document's format is newer than the app.
    case newerFormat
    /// iOS 16: «Файлы» do not hand out a document's keys there (the XPC caller's signature is checked from iOS 17 on), so an account's document does not open (phrase 8a).
    case needsNewerSystem
    /// It cannot be decrypted (a lock).
    case cannotDecrypt
    /// The node is there but its `zeyt.doc-id` not yet (restored from the bin, FORMATS de9ad041): «Документ
    /// открывается…», not an error (`DocBinding.waiting`).
    case opening
    /// Loading failed: without a network, or for another reason (the words differ, «Повторить» is always there).
    case failed(offline: Bool)
    /// «Документ перемещается…» / «готовится к совместной работе…»: opened at the new place before the
    /// move is done there; it opens by itself.
    case moving
    /// «Документ недоступен»: the old address of a moved document, without access to the new place.
    case unavailable
    /// «Нет доступа»: the person is not (or no longer) a member of the document's folder.
    case noAccess
}

/// The iPhone screen's state: the model (Core/Docs, shared with the Mac), who is here, what the header says, and the
/// refusals of the checks in the screen's words. The text itself lives in the model; the editor view reads it.
@MainActor final class DocEditorStore: ObservableObject {
    /// The demonstration's stub, or the account's `DocText` once its document opened (`DocNetDocument`): the editor is
    /// made only when `load` is `.ready`, so it always takes the model that is there then.
    private(set) var model: DocTextModel
    /// What was opened; at the new place after a move its volume is the new one.
    private(set) var request: DocOpenRequest
    var preview: Bool { request.preview }
    @Published var name: String
    @Published private(set) var role: DocRole
    @Published private(set) var load: DocLoad
    @Published private(set) var online = true
    /// Co-authors here now, with their cursors.
    /// Who is here now; none once access is gone (DocRemoved), whatever brings them (the network, the script).
    @Published private(set) var coauthors: [DocCoauthor] = [] {
        didSet {
            let shown = DocRemoved.people(coauthors, removed: removedUnsaved || load == .noAccess)
            if shown != coauthors { coauthors = shown }
        }
    }
    /// Others' text changed: the editor pulls the model's changes.
    @Published private(set) var revision = 0
    @Published var showsCursors = true
    /// «Показать изменения» of a version (DocVersionsScreen): what was added and deleted, drawn over the styles.
    var versionMarks: [DocVersionMark] = []
    /// The document on paper (DocPaper): comments' lines are not drawn.
    var paper = false
    /// The quiet line under the header: what happened, whether the text is safe, what can be done.
    @Published private(set) var problem: DocProblem?
    /// The editor's own short line (a link refused, the role lowered): goes by itself.
    @Published private(set) var notice: DocNoticeText?
    private var problemTask: Task<Void, Never>?
    /// at the old place while the document is being moved — read only, «Только просмотр · документ
    /// перемещается» under the name (DocEditorStore+Move).
    @Published var moving = false
    /// The move's kind as the server says it; an old record without one reads as a move between folders.
    @Published var moveBetween = true
    /// The new place's folder name, for «Закончить перемещение»'s confirmation; nil — not known here.
    var moveTarget: String?
    var moveStandsTimer: Timer?
    var movedWatch: NSObjectProtocol?
    var blockedWatch: NSObjectProtocol?
    /// The move waits for the earlier folder (DocMoves.Blocked): «Он откроется сам…» goes meanwhile.
    @Published var folderBlocked: DocMoves.Blocked?
    /// The copy of this iPhone's edits a move left out: «Открыть копию» opens it.
    var editsCopy: DocOpenRequest?
    /// «# », «- », «1. », «[] » at the start of a paragraph; the editor's settings may turn it off.
    var markdownShortcuts = true
    /// Marked text is being typed (a keyboard's composition): others' edits wait until it ends, or the positions of the
    /// text view and the model would part (the editor sets it). The stream's client holds its records meanwhile.
    var composing = false

    /// The comment threads: the logic is Core/Docs' `DocComments`, the same as the Mac's panel.
    private(set) var comments: DocComments
    /// Which comments the sheet shows; nil — no sheet.
    @Published var commentRoute: DocCommentRoute? { didSet { if commentRoute != nil, oldValue == nil { refreshNames() } } }
    /// People «@» suggests: with access first, then contacts (the storage's members and the account's contacts; the
    /// demonstration's three).
    @Published private(set) var mentionable: [DocMentionCandidate] = []

    private var script: DocDemo.Script?
    private var timer: Timer?
    /// An account's document over the network (Core/Docs, the same as the Mac's): nil in the demonstration.
    private(set) var net: DocNetDocument?
    var netWatch: [AnyCancellable] = []
    private var sendTimer: Timer?
    private var namesWatch: NSObjectProtocol?

    // The name from the first line (DocEditorStore+Name).
    /// The node's name in «Файлы» as it is now (`name` is what the header shows).
    var nodeName: String
    /// The document names itself from its first line: its node still has the default name or the last name given so.
    var autoNaming = false
    var renameTimer: Timer?
    /// The document has a checklist: «Word (.docx)» says they become ☐/☑ lists. Looked at 0.5 s after the text
    /// stops changing, not per keystroke.
    @Published private(set) var hasTaskLists = false
    private var taskListsTimer: Timer?
    /// The storage renames the node (DocExternalActions.rename).
    /// «Файлы» rename the node and say the name it got («План (2)» when «План» is taken), nil when it did not happen.
    var onRename: ((String) async -> String?)?
    /// The first line last asked of «Файлы»: the same line is not asked again, and the header shows the name it got.
    var askedName: String?
    /// What the account's documents keep of their last names given from the first line (DocAccount).
    static var autoNames: (() -> DocAutoNames?)?

    init(request: DocOpenRequest, model: DocTextModel, threads: [DocCommentThread] = [], load: DocLoad = .ready) {
        self.request = request
        self.model = model
        comments = DocComments(text: model, threads: threads, me: DocDemo.me)
        name = request.name
        nodeName = request.name
        role = request.role
        self.load = load
    }

    /// The screen for a request. Until the stream's client (the core engineer's, in Rust) reaches the app, only the
    /// demonstration has a document; an account's document says it could not load.
    #if DEBUG
    /// How many stores `open` has made (`-docRerender=`, DocDemoCover).
    static var opens = 0
    #endif

    static func open(_ request: DocOpenRequest) -> DocEditorStore {
        #if DEBUG
        opens += 1
        #endif
        if !request.preview, #unavailable(iOS 17) {
            return DocEditorStore(request: request, model: DocTextStub(), load: .needsNewerSystem)
        }
        guard request.preview else {
            let store = DocEditorStore(request: request, model: DocTextStub(), load: .loading)
            store.openAccountDocument()
            return store
        }
        #if DEBUG
        DocPasteSamples.put()
        // `-docReal`: the core's own model (ZeytDocs `DocText`), empty, on this iPhone only — the screen against the real
        // model before the stream's client brings documents (as the Mac's `--doc-real`).
        if ProcessInfo.processInfo.arguments.contains("-docReal"), let text = try? DocText.create(peer: docNewPeer()) {
            // `-docRealTasks`: one checklist line, for «Word (.docx)»'s ☐/☑ line.
            if ProcessInfo.processInfo.arguments.contains("-docRealTasks") {
                let line = "Сверить цифры с бухгалтерией"
                try? text.replace(from: 0, to: 0, text: line)
                try? text.setBlock(from: 0, to: UInt32(line.utf16.count), block: DocBlock(kind: .task(done: false), depth: 0))
            }
            return DocEditorStore(request: request, model: text)
        }
        if let pages = DocBench.pages {
            return DocEditorStore(request: request, model: DocTextStub(runs: DocBench.runs(pages: pages)))
        }
        #endif
        let demo = DocDemo.make()
        let store = DocEditorStore(request: request, model: demo.text, threads: demo.threads)
        store.script = DocDemo.Script(text: demo.text)
        store.mentionable = DocDemo.mentionable
        #if DEBUG
        store.demoState(ProcessInfo.processInfo.arguments.first { $0.hasPrefix("-demoDocState=") }.map { String($0.dropFirst(14)) })
        // The demonstration has no storage: `-docGrantFails failed|waits` shows the capsules after giving access here too.
        if let forced = UserDefaults.standard.string(forKey: "docGrantFails") {
            store.onGiveAccess = { _, _ in forced == "failed" ? .failed : .waits }
        }
        switch ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("-demoDocComments=") })?.dropFirst(17) {
        case "all"?: store.commentRoute = .all
        case "thread"?: store.commentRoute = .thread(DocDemo.growthThread)
        default: break
        }
        #endif
        return store
    }

    // MARK: - An account's document (the design notes through Core's DocNetDocument)

    /// What the app hands the documents: the account's queue and this device's copies (`DocLocalStore`), set when
    /// «Файлы» are on for the account; nil — documents cannot open yet.
    static var localStore: (() -> DocLocalStore?)?
    /// This account as the author of comments (DocAccount): its id and name.
    static var me: (() -> DocCoauthor)?

    // MARK: «Отправить копию»

    /// Word is the model's own export (DocText.docxExport): the demonstration's stand-in has none.
    var canExportWord: Bool { model is DocText }

    func noteTaskLists() {
        taskListsTimer?.invalidate()
        taskListsTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let has = self.model.runs().contains { if case .task? = $0.attrs.block?.kind { return true }; return false }
                if has != self.hasTaskLists { self.hasTaskLists = has }
            }
        }
    }

    /// The document as a file for a share sheet: a PDF of its pages (DocPaper) or a Word file (the model's export, off the
    /// main thread; comments go as Word's comments, pictures as the document has them here). A PDF with pictures that are
    /// not here is not made unless `allowFrames` (the person is asked first — by this screen, or by the sheet of
    /// «Файлы» with the same words, DocExportResult.question).
    func exportFile(word: Bool, allowFrames: Bool = false) async -> DocExportResult {
        if !word {
            let pages = await DocPaper.prepare(model)
            if !pages.missing.isEmpty, !allowFrames { DocPaper.discard(pages); return .missingPhotos(pages.missing) }
            return DocPaper.pdfFile(DocPaper.pdf(pages), name: name).map { .file($0) } ?? .failed
        }
        return await wordFile()
    }

    private func wordFile() async -> DocExportResult {
        guard let text = model as? DocText else { return .failed }
        let notes = comments.threads.compactMap { thread in
            thread.entries.first.map { DocExportComment(anchor: thread.id, author: $0.author, text: $0.text) }
        }
        let images = await pictureBytes(text.images().map(\.image))
        let carried = Carried(text)
        let made = await Task.detached { Result { try carried.value.docxExport(images: images, comments: notes).bytes } }.value
        switch made {
        case .success(let bytes): return DocExportFiles.write(bytes, name: name, ext: "docx").map { .file($0) } ?? .failed
        case .failure(DocModelError.DocxPictureUnreadable): return .pictureUnreadable
        case .failure: return .failed
        }
    }
    private struct Carried: @unchecked Sendable { let value: DocText; init(_ v: DocText) { value = v } }

    /// The pictures of a copy (Word): each storage file once, opened as the editor shows it (`picture`); the
    /// demonstration's photos from the app. One that is not here (no network) is left out of the copy.
    private func pictureBytes(_ refs: [DocImageRef]) async -> [String: Data] {
        var out: [String: Data] = [:]
        for ref in refs where out[ref.blob] == nil {
            if ref.blob.hasPrefix("demo:"), let photo = DemoPhoto(rawValue: String(ref.blob.dropFirst(5))), let data = photo.data {
                out[ref.blob] = data
            } else if let data = await picture(ref) {
                out[ref.blob] = data
            } else {
                NSLog("docs: copy: a picture is not here (%@)", docImageBlobId(image: ref) == nil ? "no storage file" : "not read")
            }
        }
        return out
    }

    /// «Сохранить копию» of a version of an account's document: a new document beside it in «Файлы» named
    /// «{имя} (версия от …)», its content the version's — the copier's first edits. nil when it could not be made.
    /// What «Сохранить копию» of a version came to.
    enum CopyOutcome {
        /// The copy's file is made and its content written: on the server, or queued here with no network (`onDevice`).
        case made(DocOpenRequest, onDevice: Bool)
        /// No network when the copy's file was to be made: nothing was made («Копию не удалось сохранить: нет сети»).
        case offline
        case failed
    }

    func copyVersion(_ versions: DocVersions, title: String) async -> CopyOutcome {
        guard let source = versions.source as? DocNetVersions, let id = versions.selected, let seed = try? source.copySeed(id) else { return .failed }
        return await writeCopy(seed, title: title)
    }

    /// «Сохранить копию»: what this iPhone shows now, from a saved version for a new peer (never the
    /// state with the co-authors' edits), beside the document; its pictures sealed again for it.
    func saveCurrentCopy() async -> CopyOutcome {
        guard let seed = net?.currentSeed() else { return .failed }
        return await writeCopy(seed, title: Strings.Docs.copyTitle(name))
    }

    private func writeCopy(_ seed: DocCopySeed, title: String) async -> CopyOutcome {
        guard let from = net?.volume else { return .failed }
        // Beside the document: its folder as «Файлы» know it; the top when it is there or not known.
        // Removed from the folder: the copy goes to the person's own «Файлы», not beside the document.
        var parent = removedUnsaved ? nil : request.parent
        if parent == nil, !removedUnsaved { parent = await FilesForDocs.parentOf(volume: request.volume, node: request.node, preview: preview) }
        let folder = parent ?? NSFileProviderItemIdentifier.rootContainer.rawValue
        let result = await Task.detached { Result { try DocNetDocument.createCopy(drive: DocDriveFiles(), parent: folder, name: title) } }.value
        let made: (volume: Data, node: Data, docId: Data)
        switch result {
        case .success(let m): made = m
        case .failure(DocNetError.Failed(.offline, _, _, _, _, _, _, _, _, _, _, _)),
             .failure(DocNetError.Failed(.unknownOutcome, _, _, _, _, _, _, _, _, _, _, _)): return .offline
        case .failure: return .failed
        }
        guard let store = Self.localStore?() else { return .failed }
        // The copy's content is written and sent before the capsule says it is saved: a screen closed or an app killed
        // right after never leaves an empty copy (DocNetDocument.writeCopy). It then opens as any document does.
        let written = await DocNetDocument.writeCopy(drive: DocDriveFiles(), store: store, volume: made.volume, docId: made.docId,
                                                     seed: seed, device: .iPhone, picturesFrom: from)
        guard written != .failed else { return .failed }
        func hex(_ id: Data) -> String { UUID(uuid: id.withUnsafeBytes { $0.load(as: uuid_t.self) }).uuidString.lowercased() }
        return .made(DocOpenRequest(volume: hex(made.volume), node: hex(made.node), docId: hex(made.docId), name: title, role: .edit,
                                    preview: false), onDevice: written == .queued)
    }

    // MARK: - Pictures

    /// A picture of this document from the storage, opened (net/README §5); nil in the demonstration or not here.
    func picture(_ ref: DocImageRef) async -> Data? {
        guard let net, let blob = docImageBlobId(image: ref) else { return nil }
        let volume = net.volume, drive = DocDriveFiles()
        return await Task.detached(priority: .userInitiated) { () -> Data? in
            guard let container = try? drive.getDocBlob(volume: volume, blob: blob) else { return nil }
            return try? docImageUnpack(container: container, image: ref)
        }.value
    }

    /// A picture put in here: sealed, sent through the extension, named as this document's, then in
    /// place of `ref` (Core's placePicture). `done` — the sealed reference, nil when it did not go (it stays this
    /// iPhone's, shown from memory, until it is put in again).
    func upload(_ ref: DocImageRef, data: Data, done: @escaping @MainActor (DocImageRef?) -> Void) {
        guard let net else { done(nil); return }
        net.placePicture(key: ref.blob, bytes: data, alt: ref.alt, done: done)
    }

    #if DEBUG
    /// A snapshot now (a check on the stand: versions are snapshots, made on their own every so many edits).
    func snapshotNow() { net?.sendEdits(); net?.snapshot(force: true) }
    #endif

    /// «Прежние версии» are there for a document that is open: the demonstration's report, or an account's document.
    var canShowVersions: Bool { load == .ready && (preview ? model is DocTextStub && request.docId == "demo-doc" : net != nil) }

    /// The versions: the demonstration's history (Core's DocDemoVersions) or the server's snapshots checked by
    /// the session (DocNetVersions; nil when the network failed — the screen is not opened then).
    func versions() async -> DocVersions? {
        if preview, let stub = model as? DocTextStub { return DocVersions(source: DocDemoVersions(text: stub)) }
        guard let net else { return nil }
        guard let source = await DocNetVersions.load(net, drive: DocDriveFiles(), names: { DocAccount.name(of: $0) }) else {
            network(failed: .offline)
            return nil
        }
        let versions = DocVersions(source: source)
        source.onFetched = { [weak versions] in versions?.reload() }
        return versions
    }

    /// Names that came after they were first shown (the app's people answer later): read again when the comments' sheet
    /// or the co-authors' panel opens — until «Файлы»' share store tells more than one listener of new names (drive-ios).
    func refreshNames() {
        guard let net, let store = Self.localStore?() else { return }
        comments.replace(threads: net.threads())
        let renamed = coauthors.map { person -> DocCoauthor in
            var p = person
            if let name = store.name(account: p.id), !name.isEmpty { p.name = name }
            return p
        }
        if renamed.map(\.name) != coauthors.map(\.name) { coauthors = renamed }
        peopleChanged()
    }

    /// Others' or own comment records arrived: the threads again, the people «@» suggests with them.
    private func commentsArrived() {
        guard let net else { return }
        comments.replace(threads: net.threads())
        peopleChanged()
    }

    /// The folder's people and the contacts (DocPeople), asked once the document is open.
    private var folderPeople: [DocMentionCandidate] = []

    /// Who «@» suggests in an account's document: those here now and those who wrote in it, then the people of its
    /// shared folder (with access) and the person's contacts (without), as on the Mac and Android.
    private func peopleChanged() {
        guard !preview else { return }
        let me = Self.me?().id
        var seen = Set<String>(), people: [DocMentionCandidate] = []
        let authors = comments.threads.flatMap(\.entries).map { ($0.account, $0.author, $0.authorSeed) }
        for (account, name, seed) in coauthors.map({ ($0.id, $0.name, $0.seed) }) + authors.compactMap({ a in a.0.map { ($0, a.1, a.2) } }) {
            guard account != me, !account.isEmpty, seen.insert(account).inserted else { continue }
            people.append(DocMentionCandidate(id: account, name: name.isEmpty ? Strings.Files.someone : name, seed: seed, hasAccess: true))
        }
        for person in folderPeople where person.id != me && seen.insert(person.id).inserted { people.append(person) }
        if mentionable != people { mentionable = people }
    }

    private func openAccountDocument() {
        guard let volume = Self.bytes(request.volume), let docId = Self.bytes(request.docId), let store = Self.localStore?() else {
            load = .failed(offline: false)
            return
        }
        #if DEBUG
        // `-docHoldSending`: own edits wait in the queue, as on a bad network (the stand's check of).
        if ProcessInfo.processInfo.arguments.contains("-docHoldSending") { DocNetDocument.holdsSending = true }
        #endif
        let net = DocNetDocument(drive: DocDriveFiles(), store: store, volume: volume, docId: docId, device: .iPhone)
        self.net = net
        net.onRemoteChange = { [weak self] in self?.revision += 1 }
        net.$phase.sink { [weak self] in self?.netPhase($0) }.store(in: &netWatch)
        net.$connection.sink { [weak self] connection in
            switch connection {
            case .offline: self?.online = false
            case .live, .connecting: self?.online = true
            case .paused, .closed: break
            }
        }.store(in: &netWatch)
        net.$problem.sink { [weak self] in self?.problem = $0 }.store(in: &netWatch)
        // Co-authors here now from their presence (Core: checked, own device left out, gone 45 s after the last one, on Core's own 5 s clock).
        net.$coauthors.sink { [weak self] people in
            // A name not known yet is «Участник», never an id.
            self?.coauthors = people.map { var p = $0; if p.name.isEmpty { p.name = Strings.Files.someone }; return p }
            self?.peopleChanged()
        }.store(in: &netWatch)
        // The role the stream says and a write refused `forbidden`: after Core has set both.
        Publishers.CombineLatest(net.$role, net.$readOnly).sink { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.followRole() }
        }.store(in: &netWatch)
        watchMove(net)
        // A person's name that arrives later (the app's people answer after the document showed «Участник»): «Файлы»
        // announce it to every reader (drive-ios: FilesShareStore.namesChanged, by its name until the branches meet).
        namesWatch = NotificationCenter.default.addObserver(forName: Notification.Name("FilesShareStore.namesChanged"), object: nil,
                                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshNames() }
        }
        if let seed = request.seed { net.openCreated(from: seed) } else if request.created { net.openCreated() } else { net.open() }
    }

    /// A Word file's pictures and comments for a copy just made from it (DocOpener.editInZeyt), by doc_id: placed once its
    /// first state is in.
    static var pendingImports: [String: (images: [DocImportedImage], comments: [DocImportedComment])] = [:]

    private func netPhase(_ phase: DocNetDocument.Phase) {
        switch phase {
        case .opening:
            load = .loading
        case .ready:
            guard let net, let text = net.text else { load = .failed(offline: false); return }
            // A new document's first line is already «Название» (Core's DocNetDocument.create).
            model = text
            startNaming()
            // Comments are records of the document (Core: DocCommentSink sends them, `threads()` folds them with the
            // server's times); the names are the app's people (DocAccount.name).
            comments = DocComments(text: text, threads: net.threads(), me: Self.me?() ?? DocDemo.me)
            comments.sink = net
            net.onComments = { [weak self] in self?.commentsArrived() }
            peopleChanged()
            askFolderPeople()
            if let found = Self.pendingImports.removeValue(forKey: request.docId) {
                net.sendEdits()
                net.placeImported(found.images, comments: found.comments)
            }
            load = .ready
            // Own edits leave on the platform's 100–300 ms beat: sealed into the queue, then signed and sent.
            sendTimer?.invalidate()
            sendTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { if let self, !self.composing { self.net?.sendEdits() } }
            }
        case .noAccess:
            // removed while some edits were not sent (Core queues what was typed first) — the text stays,
            // read only, with «Сохранить копию»; after the copy or ✕, «Нет доступа».
            // Also when it was removed while the app was closed: Core then opens this device's own copy (case A).
            if let net, net.unsent > 0, let text = net.text {
                if load != .ready { model = text; load = .ready }
                removedUnsaved = true
                role = .view
                // No live faces or carets of the others once out (UX): the text and comments already here stay.
                coauthors = []
                report(.accessRemovedUnsaved)
            } else {
                load = .noAccess
            }
        case .gone, .notFound:
            load = .failed(offline: false)
        case .refused:
            load = net?.problem == .updateApp ? .newerFormat : .failed(offline: false)
        case .failed(let offline):
            load = .failed(offline: offline)
        case .notDownloaded:
            load = .offlineNotDownloaded
        case .locked:
            load = .cannotDecrypt
        case .moving:
            // «Документ перемещается…»: it opens by itself (Core asks every 10 s).
            load = .moving
        case .moved(let to):
            // The old address: at the new place at once when it can be opened there, else «недоступен».
            if let to { openMoved(to: to) } else { load = .unavailable }
        case .deviceRemoved:
            // nothing of the text stays on the screen; DocAccount closes the editor and wipes.
            model = DocTextStub()
            comments = DocComments(text: model, threads: [], me: Self.me?() ?? DocDemo.me)
            load = .unavailable
        }
    }

    /// the document opens at its new place at once (by its doc_id), with «Документ перемещён в папку «X»»
    /// for 3 s, or «открыт по новой ссылке» when the folder has no name here. Edits that waited at the old place go into
    /// a copy beside it first (p. 4).
    func openMoved(to volume: Data) {
        guard let old = net else { return }
        let hex = volume.map { String(format: "%02x", $0) }.joined()
        if let seed = old.offlineSeed() { makeEditsCopy(seed, of: old, at: hex) }
        old.close()
        netWatch = []
        if let movedWatch { NotificationCenter.default.removeObserver(movedWatch); self.movedWatch = nil }
        if let blockedWatch { NotificationCenter.default.removeObserver(blockedWatch); self.blockedWatch = nil }
        moveStandsTimer?.invalidate()
        if problem?.phrase == 11 { dismissProblem() }
        net = nil
        moving = false
        role = request.role
        request.volume = hex
        request.node = ""
        load = .loading
        openAccountDocument()
        say(.movedTo(Self.placeName?(hex)), seconds: 3)
    }

    /// This device's selection for co-authors (UTF-16): Core seals, signs and sends at most a few a second, the last
    /// one wins; in the background nothing goes.
    func selectionChanged(_ range: NSRange) {
        net?.setSelection(from: range.location, to: NSMaxRange(range))
    }

    /// The app went to the background and came back: the socket closes, the queue stays.
    func background(_ away: Bool) {
        guard let net, away != wentAway else { return }
        wentAway = away
        if away { net.sendEdits(); net.pause() } else { net.resume() }
    }
    private var wentAway = false

    /// The screen closes: what was typed goes to the queue, the copy is saved.
    func close() {
        if let namesWatch { NotificationCenter.default.removeObserver(namesWatch); self.namesWatch = nil }
        if let movedWatch { NotificationCenter.default.removeObserver(movedWatch); self.movedWatch = nil }
        if let blockedWatch { NotificationCenter.default.removeObserver(blockedWatch); self.blockedWatch = nil }
        moveStandsTimer?.invalidate()
        commitName()
        sendTimer?.invalidate()
        sendTimer = nil
        net?.sendEdits()
        net?.close()
    }

    /// A volume's or document's id as the storage writes it: a UUID («4f1c…-…») or 32 hex digits, 16 bytes either way.
    static func bytes(_ id: String) -> Data? {
        if let uuid = UUID(uuidString: id) { return withUnsafeBytes(of: uuid.uuid) { Data($0) } }
        let hex = Array(id.utf8)
        guard hex.count == 32 else { return nil }
        var out = Data()
        for i in stride(from: 0, to: 32, by: 2) {
            guard let byte = UInt8(String(decoding: hex[i..<i + 2], as: UTF8.self), radix: 16) else { return nil }
            out.append(byte)
        }
        return out
    }

    /// The share id «Файлы» know a volume by: a lowercase UUID («4f1c…-…»), however the request wrote it.
    static func shareID(_ id: String) -> String {
        guard let data = bytes(id), data.count == 16 else { return id.lowercased() }
        return UUID(uuid: data.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }).uuidString.lowercased()
    }

    static var demoRequest: DocOpenRequest {
        DocOpenRequest(volume: "demo", node: "demo-doc", docId: "demo-doc", name: DocDemo.title, role: .edit, preview: true)
    }

    var header: DocHeaderState {
        // «Нет доступа» says it all: no word under the name.
        if load == .noAccess { return .normal }
        if moving { return .moving }
        if !role.edits { return .readOnly }
        if problem?.needsDecision == true { return .attention }
        if problem?.header != nil { return .notSaving }
        if !online { return .offline }
        return .normal
    }

    /// The screen is shown: the demonstration's people move every 150 ms.
    func appear() {
        guard let script, timer == nil, load == .ready, online else { return }
        coauthors = script.coauthors
        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.composing, let script = self.script else { return }
                if script.step() {
                    self.coauthors = script.coauthors
                    self.revision += 1
                }
            }
        }
    }

    func disappear() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - What the stream reports

    /// A record the checks refused (the core's `DocNotice`): the document is unchanged; the line says what happened after
    /// the phrase's delay (nothing flashes), phrase 5 goes by itself. `author`: the account's name when its
    /// signature checked, nil otherwise — then nobody is named.
    func refused(_ notice: DocNotice, author: String?, snapshotDate: Date? = nil) {
        show(DocProblem.from(notice, author: author, serverTime: Date(), snapshotDate: snapshotDate, device: .iPhone))
    }

    /// The stream's client failed: nil for what it handles silently.
    func network(failed: DocProblem.Network, lasting: TimeInterval = 0) {
        show(DocProblem.from(failed, lasting: lasting, device: .iPhone))
    }

    private func show(_ next: DocProblem?) {
        guard let next else { return }
        problemTask?.cancel()
        problemTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(next.delay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.problem = next
            guard next.fades else { return }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if !Task.isCancelled, self.problem == next { self.problem = nil }
        }
    }

    func dismissProblem() {
        problemTask?.cancel()
        problem = nil
        leaveIfRemoved()
    }

    /// Removed from the document with edits not sent: the line with «Сохранить копию» stands until the copy
    /// or ✕, then «Нет доступа».
    @Published private(set) var removedUnsaved = false
    /// «Запросить доступ» on «Нет доступа» was sent: the button becomes «Запрос отправлен».
    @Published private(set) var accessAsked = false
    func askAccess() async {
        guard !preview else { accessAsked = true; return }
        let shares = FilesPresentation.shared(preview: false).shares
        if await shares.requestAccess(Self.shareID(request.volume)) { accessAsked = true }
    }

    func leaveIfRemoved() {
        guard removedUnsaved else { return }
        removedUnsaved = false
        load = .noAccess
    }

    /// A line that stands at once, without the phrase's delay (the move standing, the copy of left-out edits).
    func report(_ next: DocProblem) {
        problemTask?.cancel()
        problem = next
    }

    /// The line's action: what the screen cannot do itself goes to «Файлы» or the app (`DocExternalActions`).
    var onProblemAction: ((DocProblem.Action) -> Void)?

    /// A line of the editor's own: a link refused, the role lowered.
    func say(_ kind: DocNoticeText.Kind, seconds: UInt64 = 4) {
        notice = DocNoticeText(kind: kind)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            if self?.notice?.kind == kind { self?.notice = nil }
        }
    }

    func dismissNotice() { notice = nil }

    /// «Дать доступ к папке «X»»: an invitation to the shared folder through «Файлы» (DocPeople).
    /// The demonstration has none and only notes that these people now have it.
    var onGiveAccess: ((Set<String>, DocRole) async -> DocGrantOutcome)?
    /// Where the document lies, for the sheet «нет доступа к документу»; nil until «Файлы» say it, and in
    /// the demonstration — the sheet then has its general words.
    @Published private(set) var accessPlace: DocAccessPlace?
    /// «Отправить копию» from that sheet for a document in the person's own «Файлы»: the editor's PDF or Word copy.
    var onSendCopy: ((_ word: Bool) -> Void)?
    /// A mention's tap: the person's page (`DocExternalActions.openPerson`); nil — mentions are not links.
    var onOpenPerson: ((String) -> Void)?
    /// The folder's people and the contacts for «@», and «Дать доступ и упомянуть» through the storage (DocPeople).
    private func askFolderPeople() {
        guard !preview, let net else { return }
        let volume = net.volume, local = Self.localStore?(), me = Self.me?().id, request = request
        onGiveAccess = { [weak self] people, role in
            #if DEBUG
            // `-docGrantFails failed|waits`: the capsules after giving access, for checking them by eye.
            switch UserDefaults.standard.string(forKey: "docGrantFails") {
            case "failed": return .failed
            case "waits", "noFiles": return .waits
            default: break
            }
            #endif
            guard let self, case .folder? = accessPlace, let node = Self.bytes(request.node) else { return .failed }
            return await DocPeople.grant(volume: volume, node: node, accounts: people, role: role)
        }
        Task { [weak self] in
            let place = await DocPeople.place(volume: request.volume, node: request.node)
            self?.accessPlace = place
            let found = await DocPeople.candidates(volume: volume, me: me, names: { local?.name(account: $0) })
            guard let self else { return }
            folderPeople = found
            peopleChanged()
        }
    }

    /// The mention goes either way. One who does not use «Файлы» yet is given access too, and a capsule says
    /// it reaches them later (3 s, no action); access that did not come: «Повторить» gives it again, no new comment, 6 s.
    func gaveAccess(to people: Set<String>, role: DocRole) {
        markAccess(people, true)
        guard let give = onGiveAccess else { return }
        let names = mentionable.filter { people.contains($0.id) }.map(\.name).joined(separator: ", ")
        Task { [weak self] in
            let outcome = await give(people, role)
            guard outcome != .done, let self else { return }
            if outcome == .waits {
                // Given; it reaches them once they use «Файлы»: information, not a failure, nothing undone.
                say(.grantWaits(names), seconds: 3)
            } else {
                markAccess(people, false)
                grantAgain = (people, role)
                say(.grantFailed(names), seconds: 6)
            }
        }
    }

    /// The people and role of the last access that did not come, for «Повторить».
    private var grantAgain: (people: Set<String>, role: DocRole)?

    /// «Повторить» in the capsule: the same access again, no comment.
    func retryGrant() {
        guard let again = grantAgain else { return }
        grantAgain = nil
        dismissNotice()
        gaveAccess(to: again.people, role: again.role)
    }

    private func markAccess(_ people: Set<String>, _ has: Bool) {
        for i in folderPeople.indices where people.contains(folderPeople[i].id) { folderPeople[i].hasAccess = has }
        for i in mentionable.indices where people.contains(mentionable[i].id) { mentionable[i].hasAccess = has }
    }

    /// «Повторить» after a failed load: the demonstration opens again; an account's document opens anew.
    func retry() {
        if preview { load = .ready; appear() } else if let net { net.reopen() } else { openAccountDocument() }
    }

    func network(_ up: Bool) {
        online = up
        if up { appear() } else { disappear(); coauthors = [] }
    }

    /// The role changed while the document is open: the keyboard closes, a capsule says so — unless
    /// `quiet`: edits are left unsent and Core's line «Изменения не сохраняются…» with «Сохранить копию» says it.
    func roleChanged(_ next: DocRole, quiet: Bool = false) {
        let lost = role.edits && !next.edits
        role = next
        // A move makes the old place read only: its own words are under the name, not «Вам оставили только просмотр».
        // A capsule without an action: 3 s.
        if lost, !quiet, !moving, net?.moving != true { say(.viewOnlyNow, seconds: 3) }
    }

    /// The document's read-only state and the role its stream says: down — read only; up again — editing
    /// comes back without reopening (Core takes its line away and sends what waited). A move has its own words.
    private func followRole() {
        guard let net, !moving, !net.moving else { return }
        if net.readOnly {
            if role.edits { roleChanged(.view, quiet: net.unsent > 0 || removedUnsaved) }
        } else if let said = net.role, docRoleMayWrite(role: said), !role.edits {
            roleChanged(Self.role(said))
        }
    }

    /// The stream's role as the screens' own.
    static func role(_ said: ZeytDocs.DocRole) -> DocRole {
        switch said {
        case .view: .view
        case .edit: .edit
        case .manage: .manage
        case .owner: .owner
        }
    }

    func loaded(_ next: DocLoad) { load = next }

    #if DEBUG
    /// `-demoDocState=…`: one state of the screen in the demonstration, for checking it by eye.
    private func demoState(_ state: String?) {
        switch state {
        case "offline": online = false
        case "readOnly": role = .view
        case "removedUnsaved": role = .view; removedUnsaved = true; coauthors = []; report(.accessRemovedUnsaved)
        case "noAccessAsked": load = .noAccess; accessAsked = true
        case "noAccess": load = .noAccess
        case "refused": refused(.twoEditsHidden, author: DocDemo.boris.name)
        case "failedEdit": refused(.editsFailedCheck, author: DocDemo.anna.name)
        case "notSaving": network(failed: .forbidden)
        case "loading": load = .loading
        case "opening": load = .opening
        case "failed": load = .failed(offline: false)
        case "failedOffline": load = .failed(offline: true)
        case "newer": load = .newerFormat
        case "oldSystem": load = .needsNewerSystem
        case "notDownloaded": load = .offlineNotDownloaded
        case "locked": load = .cannotDecrypt
        // the new place before the move is done, the old address without access, the old place while it goes,
        // the move standing a day (with «Закончить перемещение»), and the copy of the edits a move left out.
        case "moving": load = .moving
        case "sharing": moveBetween = false; load = .moving
        // the move waits for the earlier folder — in the bin, taken out, gone.
        case "folderBin", "folderLeft", "folderRemoved":
            let gone: DocMoves.Blocked.Gone = state == "folderBin" ? .bin : state == "folderLeft" ? .left : .removed
            let named = !ProcessInfo.processInfo.arguments.contains("-docFolderUnnamed")
            folderBlocked = DocMoves.Blocked(gone: gone, name: named ? "Проекты" : nil, seq: 1, share: gone == .left ? "demo" : nil,
                                             fromVolume: "demo", fromNode: Data())
            load = .moving
            report(folderBlocked!.problem)
        case "unavailable": load = .unavailable
        case "oldPlace": moving = true; role = .view
        case "stuck":
            moving = true; role = .view; moveTarget = "Команда"
            report(DocProblem.moveStuck(between: true, by: DocDemo.boris.name, canFinish: true))
        case "editsCopy": report(DocProblem.offlineCopy(copy: Strings.DocsMove.editsCopyName(DocDemo.title), between: true))
        case "movedTo": say(.movedTo("Команда"), seconds: 30)
        case "viewOnlyNow": role = .view; say(.viewOnlyNow, seconds: 30)
        case "carried":
            // and §3.3 p. 5: a comment carried by a move, and one of an imported Word file; the sheet opens.
            var threads = comments.threads
            if threads.count > 0, !threads[0].entries.isEmpty { threads[0].entries[0].carriedBy = DocDemo.boris.name }
            if threads.count > 1, !threads[1].entries.isEmpty {
                threads[1].entries[0].fileAuthor = "Мария Иванова"
                threads[1].entries[0].fileDate = Date(timeIntervalSince1970: 1_764_000_000)
            }
            comments.replace(threads: threads)
            commentRoute = .all
        default: break
        }
    }
    #endif
}

/// A short line of the editor's own (not a refusal): which words.
struct DocNoticeText: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// «Вам оставили только просмотр».
        case viewOnlyNow
        /// «Адрес ссылки должен начинаться с http://, https:// или mailto:».
        case badLink
        /// «Документ перемещён в папку «X»» or, its name not known here, «Документ открыт по новой ссылке».
        case movedTo(String?)
        /// «Папка «X» возвращена», after «Вернуть папку» from the bin.
        case folderRestored(String)
        /// «{имя} пока не пользуется «Файлами». Приглашение дойдёт само…» (`not_set_up`): given, no action, 3 s.
        case grantWaits(String)
        /// «{имя}: не удалось дать доступ. Упоминание отправлено.» with «Повторить», 6 s.
        case grantFailed(String)
    }
    let kind: Kind
}
