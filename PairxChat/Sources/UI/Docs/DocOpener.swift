import FileProvider
import SwiftUI
import UIKit

/// A document tapped in «Файлы» (a `.zdoc` shortcut there or in the system's Files): «Файлы» hand it over through
/// FilesForDocs.openers["doc"], registered when the account's documents come (DocAccount.signedIn). The shortcut says
/// which document (FilesDocLink), «Файлы» say the role and the folder; the editor opens over what is shown, with «‹» back.
/// Spreadsheets have no opener while Tables wait: «Файлы» then say «Не удалось открыть».
@MainActor enum DocOpener {
    static func register(preview: Bool) {
        FilesForDocs.openers["doc"] = { opened in open(opened, preview: preview) }
        // «＋ → Документ» in «Файлы» (FilesMakers): an account's new document, from iOS 17 (iOS 16 cannot hand out a
        // document's keys, the design notes 8а) and not in the demonstration.
        if #available(iOS 17.0, *), !preview {
            FilesForDocs.creators["doc"] = { parent in create(in: parent) }
        } else {
            FilesForDocs.creators["doc"] = nil
        }
        // The storage's background refresh sends Docs' queues too (DocFlush), after its own step.
        if preview {
            FilesForDocs.backgroundWork["docs"] = nil
        } else {
            // flushAll is one blocking call of the core: it cannot stop midway, so no onCancel — the task still ends once,
            // and what did not go goes next time (nothing is lost: it stays queued).
            FilesForDocs.backgroundWork["docs"] = { _, done in DocFlush.run { done() } }
        }
        // a Word file in «Файлы» opens in the app's file reader, «Word · только просмотр», with «Редактировать в
        // Zeyt» for one who may add a file beside it (from iOS 17, an account's; not in the demonstration).
        let copies: Bool
        if #available(iOS 17.0, *) { copies = !preview } else { copies = false }
        FilesForDocs.fileOpeners["docx"] = { opened in openWord(opened, copies: copies) }
        // a shared folder's name by its volume, and where a moved document's shortcut lies at its new place.
        DocEditorStore.placeName = { (hex: String) -> String? in FilesPresentation.shared(preview: preview).shares.row(hex)?.name }
        if preview {
            DocEditorStore.parentAtNewPlace = nil
        } else {
            DocEditorStore.parentAtNewPlace = { (hex: String, docId: Data) async -> String? in await folderOf(volume: hex, docId: docId) }
        }
    }

    /// The folder (the system's identifier) of a document's shortcut in a volume, from the storage's `itemOf`; nil — not
    /// there yet, or at the top.
    private static func folderOf(volume: String, docId: Data) async -> String? {
        let (item, _): (String?, Int) = await FilesConnection.shared.ask((nil, -1)) { proxy, done in
            proxy.itemOf(volume: volume, docId: docId) { done(($0, $1)) }
        }
        guard let item, let manager = NSFileProviderManager(for: FilesShared.domain),
              let url = try? await manager.getUserVisibleURL(for: NSFileProviderItemIdentifier(item)) else { return nil }
        let folder: NSFileProviderItemIdentifier? = await withCheckedContinuation { continuation in
            NSFileProviderManager.getIdentifierForUserVisibleFile(at: url.deletingLastPathComponent()) { id, _, _ in continuation.resume(returning: id) }
        }
        guard let folder, folder != .rootContainer else { return nil }
        return folder.rawValue
    }

    static func unregister() {
        FilesForDocs.openers["doc"] = nil
        FilesForDocs.creators["doc"] = nil
        FilesForDocs.fileOpeners["docx"] = nil
        FilesForDocs.backgroundWork["docs"] = nil
    }

    // MARK: Word

    private static func openWord(_ opened: FilesForDocs.FileOpened, copies: Bool) {
        guard let presenter = topPresenter() else { return }
        presenter.whenFree { showWord(opened, copies: copies, over: presenter) }
    }

    private static func showWord(_ opened: FilesForDocs.FileOpened, copies: Bool, over presenter: UIViewController) {
        var actions = DocumentReaderController.Actions()
        actions.themedAround = true
        if copies, opened.role != "view" { actions.editInZeyt = { reader in editInZeyt(opened, from: reader) } }
        let dark = presenter.traitCollection.userInterfaceStyle == .dark
        DocumentReaderController(file: opened.url, name: opened.name, author: Strings.DocsWord.viewState, dark: dark, actions: actions)
            .show(from: presenter)
    }

    /// «Редактировать в Zeyt»: the file read by the core's importer («Создаём копию…» in the button meanwhile); what
    /// changes on the way asked first («Часть оформления изменится»); a file that is not a document says why. The copy
    /// is a new Zeyt document beside the file (DocWordImport → createCopy → openCreated(from:) → placeImported); the
    /// file itself is never changed.
    private static func editInZeyt(_ opened: FilesForDocs.FileOpened, from reader: DocumentReaderController) {
        let url = opened.url
        var job: Task<Void, Never>?
        let cancel = { job?.cancel(); reader.setMakingCopy(false) }
        reader.setMakingCopy(true, cancel: cancel)
        job = Task { @MainActor in
            let read = await Task.detached(priority: .userInitiated) { () -> Result<DocWordImport.Read, DocWordImport.ImportError> in
                guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .failure(.damaged) }
                return DocWordImport.read(bytes)
            }.value
            guard !Task.isCancelled else { return }
            switch read {
            case .failure(let error):
                reader.setMakingCopy(false)
                let alert = UIAlertController(title: Strings.DocsWord.failedTitle, message: error.line, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: Strings.DocsWord.gotIt, style: .cancel))
                alert.view.tintColor = .pairxAccentFill
                reader.present(alert, animated: true)
            case .success(let found) where found.lines.isEmpty:
                await makeCopy(found, of: opened, reader: reader)
            case .success(let found):
                reader.setMakingCopy(false)
                let sheet = UIAlertController(title: Strings.DocsWord.simplifiedTitle,
                                              message: found.lines.map { "• " + $0 }.joined(separator: "\n"), preferredStyle: .alert)
                sheet.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
                sheet.addAction(UIAlertAction(title: Strings.DocsWord.makeCopy, style: .default) { _ in
                    var copying: Task<Void, Never>?
                    reader.setMakingCopy(true, cancel: { copying?.cancel(); reader.setMakingCopy(false) })
                    copying = Task { @MainActor in await makeCopy(found, of: opened, reader: reader) }
                })
                sheet.view.tintColor = .pairxAccentFill
                reader.present(sheet, animated: true)
            }
        }
    }

    /// The copy beside the file. «Отмена» before its node is made stops here; after, the node goes to the bin as
    /// «Удалить» in «Файлы» puts it there, and nothing of the copy stays.
    private static func makeCopy(_ found: DocWordImport.Read, of opened: FilesForDocs.FileOpened, reader: DocumentReaderController) async {
        let name = (opened.name as NSString).deletingPathExtension
        let folder = opened.parent ?? NSFileProviderItemIdentifier.rootContainer.rawValue
        guard !Task.isCancelled else { return }
        let made = await Task.detached { try? DocNetDocument.createCopy(drive: DocDriveFiles(), parent: folder, name: name) }.value
        func hex(_ id: Data) -> String { UUID(uuid: id.withUnsafeBytes { $0.load(as: uuid_t.self) }).uuidString.lowercased() }
        #if DEBUG
        // `-docWordSlow`: 15 s after the node is made, to check «Отмена» taking it to the bin.
        if ProcessInfo.processInfo.arguments.contains("-docWordSlow") { try? await Task.sleep(nanoseconds: 15_000_000_000) }
        if let made { NSLog("docs debug: word copy node %@", hex(made.node)) }
        #endif
        if Task.isCancelled {
            if let made { await trash(volume: hex(made.volume), node: hex(made.node)) }
            return
        }
        reader.setMakingCopy(false)
        guard let made else { FilesPresentation.shared(preview: false).store.tellOpenFailed(); return }
        var request = DocOpenRequest(volume: hex(made.volume), node: hex(made.node), docId: hex(made.docId), name: name,
                                     role: .owner, preview: false, seed: found.seed)
        request.parent = opened.parent
        // The pictures and the file's comments once the copy is open (its first state goes first).
        DocEditorStore.pendingImports[request.docId] = (found.images, found.comments)
        present(request)
    }

    /// A node just made into the bin, as «Удалить» in «Файлы» does (the file removed through the system, the extension
    /// takes it to Zeyt's bin); its place in «Файлы» may take a moment to appear.
    private static func trash(volume: String, node: String) async {
        for _ in 0..<10 {
            if let place = await FilesForDocs.place(volume: volume, node: node, preview: false), let root = await FilesConnection.shared.root() {
                let target = root.appendingPathComponent(place)
                let removed: Bool = await Task.detached {
                    var ok = false
                    var error: NSError?
                    NSFileCoordinator().coordinate(writingItemAt: target, options: .forDeleting, error: &error) { url in
                        ok = (try? FileManager.default.removeItem(at: url)) != nil
                    }
                    return ok
                }.value
                if removed { return }
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        NSLog("docs: the copy given up was not put in the bin")
    }

    #if DEBUG
    /// `-docWordFile=<path>`: a Word file opened as «Файлы» would hand it over (the top of «Файлы» for its copy), for
    /// checking «Редактировать в Zeyt» on the stand. Once per launch, a few seconds after sign-in.
    private static var debugWordOpened = false
    static func debugOpenWord() {
        guard !debugWordOpened, let path = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("-docWordFile=") })?.dropFirst(13) else { return }
        debugWordOpened = true
        let url = URL(fileURLWithPath: String(path))
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            FilesForDocs.fileOpeners["docx"]?(FilesForDocs.FileOpened(url: url, name: url.lastPathComponent, role: "owner", item: "", parent: nil))
        }
    }
    #endif

    /// The screen on top; one on its way out does not count (`whenFree` waits for it to go), and nil while one is still
    /// coming: that was the second tap of two, and the file is opening already.
    private static func topPresenter() -> UIViewController? {
        guard let top = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else { return nil }
        var presenter = top
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        return presenter.isBeingPresented ? nil : presenter
    }

    /// A new document in `parent` (nil: the top of «Файлы»): its node, its stream, then the editor over what is shown —
    /// it opens with its title line and the keyboard. Nothing made: «Не удалось открыть».
    private static func create(in parent: String?) {
        let folder = parent ?? NSFileProviderItemIdentifier.rootContainer.rawValue
        let name = Strings.Docs.newDocument
        Task {
            let made = await Task.detached { () -> (volume: Data, node: Data, docId: Data)? in
                let drive = DocDriveFiles()
                guard let node = try? drive.createDocNode(parent: folder, name: name, kind: .doc),
                      let docId = try? DocNetDocument.create(drive: drive, volume: node.volume, node: node.node) else { return nil }
                return (node.volume, node.node, docId)
            }.value
            guard let made else { FilesPresentation.shared(preview: false).store.tellOpenFailed(); return }
            func hex(_ id: Data) -> String { UUID(uuid: id.withUnsafeBytes { $0.load(as: uuid_t.self) }).uuidString.lowercased() }
            var request = DocOpenRequest(volume: hex(made.volume), node: hex(made.node), docId: hex(made.docId), name: name,
                                         role: .owner, preview: false, created: true)
            request.parent = parent
            present(request)
        }
    }

    /// A shortcut's document, read strictly (as the Mac's DocLink): JSON `{v: 1, kind, volume,
    /// doc_id}` (`node` beside it), nothing else, at most 4 KiB; nil for anything else (a newer version, a sheet, a node
    /// with no document yet).
    struct Link: Equatable { let volume: String; let node: String; let docId: String }

    static func link(_ data: Data) -> Link? {
        guard data.count <= 4096, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              json["v"] as? Int == 1, Set(json.keys).isSubset(of: ["v", "kind", "volume", "doc_id", "node"]),
              json["kind"] as? String == "doc",
              let volume = json["volume"] as? String, !volume.isEmpty, volume.count <= 128,
              let docId = json["doc_id"] as? String, !docId.isEmpty, docId.count <= 128 else { return nil }
        let node = json["node"] as? String ?? ""
        guard node.count <= 256 else { return nil }
        return Link(volume: volume, node: node, docId: docId)
    }

    /// The request for a shortcut, or nil when it says no document.
    static func request(_ opened: FilesForDocs.Opened, preview: Bool) -> DocOpenRequest? {
        guard opened.kind == "doc", let link = link(opened.shortcut) else { return nil }
        let role: DocRole = switch opened.role {
        case "owner": .owner
        case "manage": .manage
        case "edit": .edit
        default: .view
        }
        var request = DocOpenRequest(volume: link.volume, node: link.node, docId: link.docId,
                                     name: (opened.name as NSString).deletingPathExtension, role: role, preview: preview)
        request.parent = opened.parent
        return request
    }

    /// What «Файлы» do for the document from wherever it opened (FilesForDocs): «Поделиться» with «Отправить копию»
    /// (PDF / Word, the design notes's question in Docs' words) and «Доступно без сети».
    static func actions(_ request: DocOpenRequest) -> DocExternalActions {
        var actions = DocExternalActions()
        actions.shareWithCopy = { copy in
            Task {
                _ = await FilesForDocs.share(volume: request.volume, node: request.node, name: request.name, preview: request.preview) { word, frames in
                    switch await copy(word, frames) {
                    case .file(let url): return .file(url)
                    case .missingPhotos(let missing):
                        let q = DocExportResult.question(missing)
                        return .ask(title: q.title, note: q.note, goOn: q.goOn)
                    case .failed, .pictureUnreadable: return .failed
                    }
                }
            }
        }
        // The shortcut's name follows the document's first line (DocEditorStore+Name): «Файлы» rename it; a name
        // another file of the folder has gets a number, as the Mac does («План 2»).
        // «Файлы» name it, a number added when the folder has the name; a node just made may not be in their list yet
        // (still going up): asked again a few times, 3 s apart.
        actions.rename = { name in
            for round in 0..<10 {
                if round > 0 { try? await Task.sleep(nanoseconds: 3_000_000_000) }
                if let got = await FilesForDocs.rename(volume: request.volume, node: request.node, preview: request.preview, to: name) { return got }
            }
            return nil
        }
        actions.keepOffline = {
            Task {
                let kept = await FilesForDocs.isKept(volume: request.volume, node: request.node, preview: request.preview)
                _ = await FilesForDocs.setKept(volume: request.volume, node: request.node, preview: request.preview, !kept)
            }
        }
        return actions
    }

    private static func open(_ opened: FilesForDocs.Opened, preview: Bool) {
        guard let request = request(opened, preview: preview) else {
            FilesPresentation.shared(preview: preview).store.tellOpenFailed()
            return
        }
        present(request)
    }

    private static func present(_ request: DocOpenRequest) {
        guard let top = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else { return }
        var presenter = top
        while let next = presenter.presentedViewController, !next.isBeingDismissed { presenter = next }
        // The same document tapped twice is one editor, not two.
        if let shown = presenter as? DocCoverHost, shown.isBeingPresented, shown.rootView.request.docId == request.docId { return }
        presenter.whenFree { cover(request, over: presenter) }
    }

    private static func cover(_ request: DocOpenRequest, over presenter: UIViewController) {
        let host = DocCoverHost(rootView: DocOpenedCover(request: request))
        host.modalPresentationStyle = .fullScreen
        // The app's theme, not the system's: a full-screen cover takes the window's, and the theme chosen in the
        // profile is set on the screens, not on the window (a light app over a dark system opened a dark editor).
        host.overrideUserInterfaceStyle = presenter.traitCollection.userInterfaceStyle
        presenter.present(host, animated: true)
    }
}

/// The editor's full-screen cover, told apart from other screens so a removed device closes every open document.
final class DocCoverHost: UIHostingController<DocOpenedCover> {}

extension DocOpener {
    /// A removed device (net/README §6а step 1): every open document's cover goes, with whatever is over it.
    static func closeAll() {
        for scene in UIApplication.shared.connectedScenes {
            guard var screen = (scene as? UIWindowScene)?.keyWindow?.rootViewController else { continue }
            while let next = screen.presentedViewController {
                if next is DocCoverHost { screen.dismiss(animated: true); break }
                screen = next
            }
        }
    }
}

/// The editor over what is shown, as «Файлы» push it on their own stack, with a way back.
struct DocOpenedCover: View {
    let request: DocOpenRequest
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            DocEditorScreen(request: request, actions: DocOpener.actions(request))
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: { Image(systemName: "chevron.backward") }.accessibilityLabel(Strings.Common.back)
                    }
                }
        }
    }
}
