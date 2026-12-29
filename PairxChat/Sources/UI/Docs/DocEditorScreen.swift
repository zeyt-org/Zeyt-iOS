import SwiftUI
import UIKit

/// What «Файлы» do for the document (their screens and their storage): each item of «⋯» shows only when its action is
/// given (what the role or the place cannot do is not shown).
struct DocExternalActions {
    var share: (() -> Void)?
    /// «Поделиться» with «Отправить копию» in its sheet (FilesForDocs.share(…copy:)): the editor hands its export —
    /// `word` true gives the .docx, false the PDF. `.missingPhotos`: the sheet asks the design notes's question
    /// (DocExportResult.question) and, on «Сохранить с пустыми рамками», calls again with `allowFrames`. Preferred to
    /// `share` when given.
    var shareWithCopy: ((_ copy: @escaping (_ word: Bool, _ allowFrames: Bool) async -> DocExportResult) -> Void)?
    var versions: (() -> Void)?
    var keepOffline: (() -> Void)?
    var move: (() -> Void)?
    var delete: (() -> Void)?
    /// The node's new name (the storage renames it).
    var rename: ((String) async -> String?)?
    var retry: (() -> Void)?
    /// A mention in a comment («@Вера»): the person's page, as from a chat (the account's id).
    var openPerson: ((String) -> Void)?
}

/// The document's screen on the iPhone: the text from edge to edge with 20 pt margins, a glass header
/// with the name and, only when it is not the norm, the state under it; people here on the right and «⋯». The header
/// shrinks to «‹» and «⋯» while scrolling down and comes back on the way up (Safari, Notes). Pushed by «Файлы» onto
/// their own stack: `DocEditorScreen(request:actions:)`.
struct DocEditorScreen: View {
    @StateObject private var store: DocEditorStore
    var actions = DocExternalActions()
    @State private var compact = false
    @State private var people = false
    @State private var outline = false
    @State private var info = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var slow = false
    @State private var holder = DocEditorHolder()
    @State private var details: DocProblem?
    /// «Прежние версии» (DocVersionsScreen) while open; a copy of a version opened from it.
    @State private var versions: DocVersions?
    @State private var copied: DocEditorStore?
    /// A version's copy just made and written: «Копия сохранена в «Файлы»» with «Открыть»; the copy's editor
    /// is made only when it is opened.
    @State private var savedCopy: SavedCopy?
    @AccessibilityFocusState private var capsuleFocused: Bool
    @State private var capsuleTouched = false
    /// «Сохранить копию» with no network when the copy's file was to be made: what to try again.
    /// The version chosen is kept: «Повторить» copies that one, without the versions' screen.
    @State private var copyOffline: (versions: DocVersions, version: String?, title: String)?
    @State private var exportFailed = false
    /// «Сохранить копию» found no network: the line with «Повторить», never retried by itself.
    @State private var saveCopyOffline = false
    /// «Отправить копию → Word»: the menu is closed, so a capsule at the bottom says a copy is being prepared
    /// (after 1 s) or could not be.
    @State private var exportCapsule: ExportCapsule?
    @State private var exportTask: Task<Void, Never>?
    /// Paper being prepared (pictures read): the header shows it; what is missing is asked about before it goes.
    @State private var preparing = false
    @State private var unprinted: (pages: DocPaper.Pages, go: (DocPaper.Pages) -> Void, missing: [String], print: Bool)?
    @Environment(\.scenePhase) private var scenePhase
    /// The app's theme on this screen: its sheets and covers take it (UIKit presents them with the system's).
    @Environment(\.colorScheme) private var scheme

    /// The way in for «Файлы» (the design notes here): what to open, and what they do for «⋯».
    /// A document already in hand (a version's copy, DocVersionsScreen).
    init(store: DocEditorStore) {
        _store = StateObject(wrappedValue: store)
    }

    init(request: DocOpenRequest, actions: DocExternalActions = DocExternalActions()) {
        // An autoclosure: SwiftUI builds the store once for this screen's life, not on every redraw of its parent (each
        // `open` of an account's document starts its network).
        _store = StateObject(wrappedValue: {
            let store = DocEditorStore.open(request)
            store.onOpenPerson = actions.openPerson
            store.onRename = actions.rename
            return store
        }())
        self.actions = actions
    }

    var body: some View {
        content
            .background(Color(uiColor: .appBackground).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // One place in every state (UX review 1, п. 5): beside «‹». The system keeps a title in the middle only
                // while it fits between equal sides, and with people here it does not — so it would jump.
                if #available(iOS 26.0, *) {
                    ToolbarItem(placement: .topBarLeading) { title }.sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .topBarLeading) { title }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    // Paper being prepared: its pictures are being read (printing and PDF wait for them).
                    if preparing { ProgressView().accessibilityLabel(Strings.Docs.paperPreparing) }
                    if !compact, !store.coauthors.isEmpty, store.load != .noAccess { presence }
                    // Nothing to find or outline until the document is open.
                    if store.load == .ready { menu }
                }
            }
            // The quiet line under the header: the document moves down by its height, nothing lies over it.
            .safeAreaInset(edge: .top, spacing: 0) { lines }
            .sheet(item: $details) { problem in DocProblemSheet(problem: problem).preferredColorScheme(scheme) }
            .alert(Strings.Docs.exportFailed, isPresented: $exportFailed) { Button(Strings.Common.ok, role: .cancel) {} }
            .alert(unprinted.map { missingNote($0.missing) } ?? "", isPresented: Binding(get: { unprinted != nil }, set: { if !$0 { unprinted = nil } })) {
                Button(unprinted?.print == false ? Strings.Docs.paperSaveEmpty : Strings.Docs.paperPrintEmpty) {
                    if let u = unprinted { unprinted = nil; u.go(u.pages) }
                }
                Button(Strings.Common.cancel, role: .cancel) { if let u = unprinted { DocPaper.discard(u.pages); unprinted = nil } }
            } message: {
                Text((unprinted?.missing.count ?? 0) > 1 ? Strings.Docs.paperMissingNoteMany : Strings.Docs.paperMissingNote)
            }
            .fullScreenCover(isPresented: Binding(get: { versions != nil }, set: { if !$0 { versions = nil } })) {
                if let versions {
                    DocVersionsScreen(versions: versions, name: store.name, edits: store.role.edits, leftOut: store.versionsLeftOutFolder,
                                      copy: { versions, title in copyVersion(versions, title) },
                                      picture: { [weak store] ref in await store?.picture(ref) },
                                      restored: { holder.editor?.reload() })
                    .preferredColorScheme(scheme)
                }
            }
            .overlay(alignment: .bottom) { savedCopyCapsule }
            .animation(.easeInOut(duration: 0.25), value: savedCopy == nil)
            .overlay(alignment: .bottom) { exportCapsuleView }
            .overlay(alignment: .bottom) { movedCapsule }
            .animation(.easeInOut(duration: 0.25), value: store.notice)
            .onAppear { store.noteTaskLists() }
            .animation(.easeInOut(duration: 0.25), value: exportCapsule)
            .fullScreenCover(isPresented: Binding(get: { copied != nil }, set: { if !$0 { copied = nil } })) {
                if let copied {
                    NavigationStack {
                        DocEditorScreen(store: copied).toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button { self.copied = nil } label: { Image(systemName: "chevron.backward") }.accessibilityLabel(Strings.Common.back)
                            }
                        }
                    }
                    .preferredColorScheme(scheme)
                }
            }
            .sheet(isPresented: $people) { DocPeopleSheet(store: store, go: go).preferredColorScheme(scheme) }
            .sheet(isPresented: $outline) { DocOutlineSheet(model: store.model) { holder.editor?.show(offset: $0) }.preferredColorScheme(scheme) }
            .sheet(isPresented: $info) { DocInfoSheet(store: store).preferredColorScheme(scheme) }
            .sheet(item: $store.commentRoute) { route in
                DocCommentsSheet(comments: store.comments, store: store, route: route) { holder.editor?.reveal(thread: $0) }
                    .preferredColorScheme(scheme)
            }
            .alert(Strings.Docs.rename, isPresented: $renaming) {
                TextField(Strings.Docs.documentName, text: $newName)
                Button(Strings.Common.cancel, role: .cancel) {}
                Button(Strings.Docs.rename) {
                    let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !name.isEmpty else { return }
                    store.renamedByHand(name)
                    // «Файлы» may add a number («План (2)»): the header shows the name the node got.
                    if let rename = actions.rename { Task { if let got = await rename(name) { store.renamedByHand(got) } } }
                }
            }
            .onAppear { store.appear(); store.onSendCopy = { word in send(word: word) } }
            #if DEBUG
            // `-docPaperPDF`: the document's PDF goes to the app's caches (docs-paper.pdf), for looking at the pages.
            .task {
                guard ProcessInfo.processInfo.arguments.contains("-docPaperPDF"), store.load == .ready else { return }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                // `-docPaperLongTable`: the demonstration's table gets 40 more rows, to see it go on over pages.
                if ProcessInfo.processInfo.arguments.contains("-docPaperLongTable"),
                   let runs = try? store.model.runsIn(from: 0, to: store.model.lengthUtf16()),
                   case .table(let id)? = runs.lazy.compactMap({ $0.attrs.object }).first(where: { if case .table = $0 { return true } else { return false } }) {
                    for n in 0..<40 {
                        let row = UInt32((store.model.table(id: id)?.rows ?? 1))
                        try? store.model.tableEdit(id: id, edit: .insertRow(at: row))
                        try? store.model.cellReplace(id: id, row: row, col: 0, from: 0, to: 0, text: "Row \(n + 1)")
                    }
                }
                let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("docs-paper.pdf")
                let (pdf, missing) = await DocPaper.pdf(store.model)
                try? pdf.write(to: file)
                NSLog("docs paper: %@ missing %@", file.path, missing.joined(separator: ", "))
            }
            // `-demoDocVersions[=changes]`: «Прежние версии» open at once, for the screenshots of a check (the design notes here).
            .task {
                guard store.preview, store.request.docId == "demo-doc", let arg = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("-demoDocVersions") }) else { return }
                try? await Task.sleep(nanoseconds: 500_000_000)
                let opened = await store.versions()
                opened?.showChanges = arg.hasSuffix("=changes")
                versions = opened
            }
            #endif
            .onDisappear { store.disappear(); store.close() }
            .onChange(of: scenePhase) { phase in
                // in the background the socket closes and the queue stays; back — catch up and send.
                if phase == .background { store.background(true) } else if phase == .active { store.background(false) }
            }
            .task(id: store.load) {
                slow = false
                guard store.load == .loading else { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                slow = true
            }
    }

    // MARK: - Content by state

    @ViewBuilder private var content: some View {
        switch store.load {
        case .ready:
            DocEditorRepresentable(store: store, holder: holder) { offset, down in
                let next = offset > 24 && down
                if next != compact && (offset < 24 || abs(offset) > 4) {
                    withAnimation(UIAccessibility.isReduceMotionEnabled ? nil : .easeInOut(duration: 0.2)) { compact = next }
                }
            }
            .ignoresSafeArea(.container, edges: .bottom)
        case .loading:
            DocSkeleton(slow: slow, words: Strings.Docs.loading)
        case .offlineNotDownloaded:
            DocStateView(animation: .offline, title: Strings.Docs.noNetwork, message: Strings.Docs.notDownloaded)
        case .needsNewerSystem:
            // No button, only «‹» (phrase 8a).
            DocStateView(symbol: "iphone", title: Strings.Docs.needsIos17Title, message: Strings.Docs.needsIos17Message)
        case .newerFormat:
            DocStateView(symbol: "arrow.down.app", title: Strings.Docs.newerTitle, message: Strings.Docs.newerMessage)
        case .cannotDecrypt:
            DocStateView(symbol: "lock", title: Strings.Docs.lockedTitle, message: Strings.Docs.lockedMessage)
        case .opening:
            // The node is there, its document not yet (FORMATS de9ad041): the same skeleton as loading, only the words
            // differ (UX review 2, п. 2).
            DocSkeleton(slow: true, words: Strings.Docs.opening)
        case .moving:
            // the loading skeleton, its words, and that it opens by itself.
            DocSkeleton(slow: true, words: store.moveBetween ? Strings.DocsMove.movingTitle : Strings.DocsMove.sharingTitle,
                        note: store.folderBlocked == nil ? Strings.DocsMove.opensItself : nil)
        case .noAccess:
            // as the Mac and Android: the bird of «not found» (the lock is for keys only) and
            // «Запросить доступ» — who manages the folder gives it.
            DocStateView(animation: .notFound, title: Strings.Docs.noAccessTitleScreen,
                         message: store.accessAsked ? Strings.Docs.accessRequested : Strings.Docs.noAccessMessage,
                         button: requestAccessButton)
        case .unavailable:
            // the server does not say where it went; no buttons.
            DocStateView(animation: .notFound, title: Strings.DocsMove.unavailableTitle, message: Strings.DocsMove.unavailableText)
        case .failed(let offline):
            // «Повторить» always, the bird of errors, the reason in words (UX review 1, п. 4).
            DocStateView(animation: offline ? .offline : .error, title: offline ? Strings.Docs.noNetwork : Strings.Docs.failedTitle,
                         message: offline ? Strings.Docs.failedOffline : Strings.Docs.failedMessage,
                         button: (Strings.Docs.retry, { (actions.retry ?? store.retry)() }))
        }
    }

    /// «Запросить доступ» until the request went (then «Запрос отправлен» is the message).
    private var requestAccessButton: (String, () -> Void)? {
        if store.accessAsked { return nil }
        let store = store
        return (Strings.Docs.requestAccess, { Task { await store.askAccess() } })
    }

    // MARK: - Header

    private var title: some View {
        Button {
            guard store.role.edits, actions.rename != nil || store.preview else { return }
            newName = store.name
            renaming = true
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(store.name)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(Color(uiColor: .pairxText))
                if let state = stateLine {
                    Label(state.text, systemImage: state.symbol)
                        .labelStyle(DocStateLabelStyle())
                        .font(.caption)
                        .lineLimit(1)
                        .foregroundStyle(Color(uiColor: .pairxMuted))
                }
            }
            .frame(width: titleWidth, alignment: .leading)
        }
        .buttonStyle(.plain)
        .opacity(compact ? 0 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .accessibilityHint(store.role.edits ? Strings.Docs.renameHint : "")
    }

    /// The name stays in the middle in every state (UX review 1, п. 5): as wide as the space between «‹» and the right
    /// capsule leaves on both sides, so the bar never moves it aside; long names shorten in the middle.
    private var titleWidth: CGFloat {
        let screen = UIScreen.main.bounds.width
        // «‹» on the left, the right capsule: «⋯» and, with people here, their faces (measured on iOS 26).
        let right: CGFloat = (compact || store.coauthors.isEmpty || store.load == .noAccess ? 60 : 150) + 16
        return max(110, screen - 76 - right - 12)
    }

    /// The word under the name, only when it is not the norm.
    private var stateLine: (text: String, symbol: String)? {
        switch store.header {
        case .normal: return nil
        case .offline: return (DocProblem.offline(.iPhone), "wifi.slash")
        case .notSaving: return (store.problem?.header ?? "", "exclamationmark.icloud")
        case .readOnly: return (Strings.Docs.readOnlyState, "eye")
        case .attention: return (Strings.Docs.attentionState, "exclamationmark.circle")
        // On a phone the header says «Только просмотр» only; the move's own line is under it.
        case .moving: return (Strings.Docs.readOnlyState, "eye")
        }
    }

    /// Up to three faces and «+2»; a tap opens «Сейчас в документе».
    private var presence: some View {
        Button { store.refreshNames(); people = true } label: {
            // Small and close together: the right capsule stays narrow enough for the system to keep the name in the
            // middle (UX review 1, п. 5).
            // A quarter of a face at most, each face ringed by the page's colour (UX review 2, п. 1).
            HStack(spacing: -5) {
                ForEach(store.coauthors.prefix(3)) { p in
                    DocFace(person: p, size: 22)
                }
                if store.coauthors.count > 3 {
                    Text("+\(store.coauthors.count - 3)").font(.caption.weight(.semibold)).padding(.leading, 12)
                        .foregroundStyle(Color(uiColor: .pairxText))
                }
            }
        }
        .accessibilityLabel(Strings.Docs.peopleHere(store.coauthors.map(\.name).joined(separator: ", ")))
    }

    /// The document's pages, once every picture is read; a picture that is not here is said before anything
    /// is printed or sent, and the person decides.
    private func onPaper(print: Bool, _ go: @escaping (DocPaper.Pages) -> Void) {
        guard !preparing else { return }
        preparing = true
        Task {
            let pages = await DocPaper.prepare(store.model)
            preparing = false
            if pages.missing.isEmpty { go(pages) } else { unprinted = (pages, go, pages.missing, print) }
        }
    }

    /// «Отправить копию → PDF»: the pages are read in the capsule's time; pictures not here are asked about
    /// first, then the file is made — in the capsule again. The header's «Готовим…» is printing's only.
    private func sendPDF() {
        let name = store.name
        export(word: false) { [store] in
            let pages = await DocPaper.prepare(store.model)
            if !pages.missing.isEmpty { return .ask(pages) }
            return DocPaper.pdfFile(DocPaper.pdf(pages), name: name).map { .file($0) } ?? .failed
        }
    }

    /// «Сохранить с пустыми рамками» of §14.3: the pages already read become the file.
    private func sendPDF(_ pages: DocPaper.Pages) {
        let name = store.name
        export(word: false) { DocPaper.pdfFile(DocPaper.pdf(pages), name: name).map { .file($0) } ?? .failed }
    }

    private func share(_ file: URL) {
        let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        // Sent, saved or cancelled: the decrypted copy does not stay in tmp.
        sheet.completionWithItemsHandler = { _, _, _, _ in DocExportFiles.remove(file) }
        guard ScreenFront.controller != nil else { DocExportFiles.remove(file); return }
        ScreenFront.whenFree { front in
            sheet.popoverPresentationController?.sourceView = front.view
            front.present(sheet, animated: true)
        }
    }

    /// «Закончить перемещение» / «Закончить подготовку»: a question first — who finishes it («этот
    /// iPhone») and where the document will be; «Закончить» is the default. The system's alert, its tint the app's
    /// monochrome accent (a SwiftUI alert keeps the system blue on iOS 26).
    private func confirmFinish(_ action: DocProblem.Action) {
        let device = Strings.DocsMove.deviceNominativeIphone
        let sharing = action == .finishSharing
        let note = sharing ? Strings.DocsMove.finishSharingNote(device)
            : store.moveTarget.map { Strings.DocsMove.finishMovingNote(device, $0) } ?? Strings.DocsMove.finishMovingNoteShort(device)
        let alert = UIAlertController(title: sharing ? Strings.DocsMove.finishSharingTitle : Strings.DocsMove.finishMovingTitle,
                                      message: note, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        let finish = UIAlertAction(title: Strings.DocsMove.finish, style: .default) { [store] _ in store.finishMove() }
        alert.addAction(finish)
        // Not `preferredAction`: on iOS 26 it fills the button with the tint and keeps a white title, unreadable on the
        // dark theme's light accent. The tint alone keeps the alert monochrome.
        alert.view.tintColor = .pairxAccentFill
        ScreenFront.present(alert)
    }

    /// What the question about missing pictures says: the one picture by name, or that some are missing.
    private func missingNote(_ missing: [String]) -> String { DocExportResult.question(missing).title }

    /// «Отправить копию → PDF / Word»: the file, then the system's share sheet (v1).
    private func send(word: Bool) {
        guard word else { sendPDF(); return }
        export(word: true) { [store] in
            switch await store.exportFile(word: true, allowFrames: true) {
            case .file(let file): return .file(file)
            case .pictureUnreadable: return .pictureUnreadable
            default: return .failed
            }
        }
    }

    /// What making a copy came to: the file, the pictures not here to ask about (PDF), or nothing.
    enum ExportStep {
        case file(URL)
        case ask(DocPaper.Pages)
        /// Word: a picture cannot be read — an information capsule, 3 s, no «Повторить».
        case pictureUnreadable
        case failed
    }

    /// One way for both formats: longer than 1 s — «Готовим копию…» with «Отмена» in the capsule; a failure —
    /// the capsule with «Повторить»; the file — the system's share sheet.
    private func export(word: Bool, _ work: @escaping @MainActor () async -> ExportStep) {
        exportTask?.cancel()
        exportCapsule = nil
        let run = UUID()
        exportTask = Task {
            // Longer than 1 s: «Готовим копию…» with «Отмена»; the document under it can be read and edited.
            let slow = Task {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if !Task.isCancelled { exportCapsule = .preparing(run) }
            }
            var result = await work()
            #if DEBUG
            // `-docExportSlow`: 10 s more, to see «Готовим копию…»; `-docExportFail`: the failure capsule.
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-docExportSlow") { try? await Task.sleep(nanoseconds: 10_000_000_000) }
            if arguments.contains("-docExportFail") {
                if case .file(let file) = result { DocExportFiles.remove(file) }
                result = .failed
            }
            // `-docExportUnreadable`: Word's capsule for a picture that cannot be read.
            if word, arguments.contains("-docExportUnreadable") {
                if case .file(let file) = result { DocExportFiles.remove(file) }
                result = .pictureUnreadable
            }
            #endif
            slow.cancel()
            if exportCapsule == .preparing(run) { exportCapsule = nil }
            if Task.isCancelled {
                switch result {
                case .file(let file): DocExportFiles.remove(file)
                case .ask(let pages): DocPaper.discard(pages)
                case .failed, .pictureUnreadable: break
                }
                return
            }
            switch result {
            case .file(let file): share(file)
            case .ask(let pages): unprinted = (pages, { pages in sendPDF(pages) }, pages.missing, false)
            case .failed: exportCapsule = .failed(word: word, run)
            case .pictureUnreadable: exportCapsule = .unreadable(run)
            }
        }
    }

    enum ExportCapsule: Equatable {
        case preparing(UUID)
        case failed(word: Bool, UUID)
        /// Word with a picture that cannot be read: says so for 3 s, nothing to repeat.
        case unreadable(UUID)
    }

    /// The §7 capsule of «Отправить копию»: «Готовим копию…» and «Отмена» while it is made (it gives way to the share
    /// sheet), «Не получилось подготовить копию» and «Повторить» for 6 s (held under VoiceOver focus or a finger).
    @ViewBuilder private var exportCapsuleView: some View {
        if let capsule = exportCapsule {
            let failed: Bool = { if case .failed = capsule { return true }; return false }()
            let unreadable: Bool = { if case .unreadable = capsule { return true }; return false }()
            let text = unreadable ? Strings.DocsExport.pictureUnreadable : failed ? Strings.DocsExport.prepareFailed : Strings.DocsExport.preparing
            HStack(spacing: 12) {
                if !failed, !unreadable { ProgressView() }
                Text(text).font(.subheadline.weight(.medium)).foregroundStyle(Color(uiColor: .pairxText))
                    .lineLimit(4).fixedSize(horizontal: false, vertical: true)
                if !unreadable {
                    Button(failed ? Strings.Docs.retry : Strings.Common.cancel) {
                        switch capsule {
                        case .preparing: exportTask?.cancel(); exportTask = nil; exportCapsule = nil
                        case .failed(let word, _): send(word: word)
                        case .unreadable: break
                        }
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxText)).frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 6).frame(minHeight: 48)
            .modifier(FilesCapsule())
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in capsuleTouched = true }
                .onEnded { _ in capsuleTouched = false })
            .padding(.horizontal, 16).padding(.bottom, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .accessibilityFocused($capsuleFocused)
            .onAppear { UIAccessibility.post(notification: .announcement, argument: text) }
            .task(id: "\(String(describing: capsule))-\(capsuleFocused)-\(capsuleTouched)") {
                guard failed || unreadable, !capsuleFocused, !capsuleTouched else { return }
                try? await Task.sleep(nanoseconds: (unreadable ? 3 : capsuleSeconds) * 1_000_000_000)
                if !Task.isCancelled, exportCapsule == capsule { exportCapsule = nil }
            }
        }
    }

    /// «Сохранить копию» of a version: the copy opens as a document of its own — in the demonstration a model in memory,
    /// for an account's document a new document in «Файлы» (DocEditorStore.copyVersion).
    private func copyVersion(_ chosen: DocVersions, _ title: String) {
        if store.preview {
            guard let model = try? chosen.copy() else { exportFailed = true; return }
            versions = nil
            let request = DocOpenRequest(volume: "demo", node: "copy", docId: "copy-\(UUID().uuidString)", name: title, role: .edit, preview: true)
            savedCopy = SavedCopy { DocEditorStore(request: request, model: model) }
            return
        }
        Task {
            // The copy is written and sent first (DocEditorStore.copyVersion): the header shows the wait.
            preparing = true
            defer { preparing = false }
            copyOffline = nil
            let request: DocOpenRequest, onDevice: Bool
            switch await store.copyVersion(chosen, title: title) {
            case .made(let r, let device): request = r; onDevice = device
            case .offline:
                // a line under the header, «Повторить» by the person, never by itself.
                versions = nil
                copyOffline = (chosen, chosen.selected, title)
                return
            case .failed: exportFailed = true; return
            }
            versions = nil
            savedCopy = SavedCopy(onDevice: onDevice) { DocEditorStore.open(request) }
        }
    }

    /// A copy made (its content already on the server) and how to open it.
    struct SavedCopy: Equatable {
        let id = UUID()
        /// No network: the copy is queued on this device.
        var onDevice = false
        let open: @MainActor () -> DocEditorStore
        static func == (a: SavedCopy, b: SavedCopy) -> Bool { a.id == b.id }
    }

    /// The capsule with an action stays 6 s: long enough to read and reach; never
    /// while VoiceOver is on it or a finger rests on it — the 6 s start again after. DEBUG `-docCapsuleLong`: a minute,
    /// for checking «Открыть» on the Simulator.
    private var capsuleSeconds: UInt64 {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-docCapsuleLong") { return 60 }
        #endif
        return 6
    }

    /// The copy stays where it was made and this document stays open: a glass capsule over the bottom edge says
    /// so, and «Открыть» opens the copy.
    @ViewBuilder private var savedCopyCapsule: some View {
        if let saved = savedCopy {
            HStack(spacing: 12) {
                Text(saved.onDevice ? Strings.DocsProblem.copyOnDevice(Strings.DocsProblem.onIphone) : Strings.DocsProblem.copySaved).font(.subheadline.weight(.medium)).foregroundStyle(Color(uiColor: .pairxText))
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Button(Strings.DocsProblem.open) {
                    // The capsule goes with an animation: a second tap on it would open the copy once more.
                    guard savedCopy == saved else { return }
                    savedCopy = nil; copied = saved.open()
                }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxText)).frame(minHeight: 44)
            }
            .padding(.horizontal, 18).padding(.vertical, 6).frame(minHeight: 48)
            .modifier(FilesCapsule())
            .simultaneousGesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in capsuleTouched = true }
                .onEnded { _ in capsuleTouched = false })
            .padding(.horizontal, 16).padding(.bottom, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .contain)
            .accessibilityFocused($capsuleFocused)
            .onAppear {
                UIAccessibility.post(notification: .announcement,
                                     argument: saved.onDevice ? Strings.DocsProblem.copyOnDevice(Strings.DocsProblem.onIphone) : Strings.DocsProblem.copySaved)
            }
            .task(id: "\(saved.id)-\(capsuleFocused)-\(capsuleTouched)") {
                guard !capsuleFocused, !capsuleTouched else { return }
                try? await Task.sleep(nanoseconds: capsuleSeconds * 1_000_000_000)
                if !Task.isCancelled, savedCopy == saved { savedCopy = nil }
            }
        }
    }

    private var menu: some View {
        Menu {
            // Removed from the document: nothing to share from here any more.
            if DocRemoved.offersShare(removed: store.removedUnsaved) {
                if let share = actions.shareWithCopy {
                    Button { share { [store] word, frames in await store.exportFile(word: word, allowFrames: frames) } } label: { Label(Strings.Docs.share, systemImage: "square.and.arrow.up") }
                } else if let share = actions.share {
                    Button { share() } label: { Label(Strings.Docs.share, systemImage: "square.and.arrow.up") }
                }
            }
            Button { holder.editor?.find() } label: { Label(Strings.Docs.find, systemImage: "magnifyingglass") }
            Button { outline = true } label: { Label(Strings.Docs.outline, systemImage: "list.bullet.indent") }
            Button { store.commentRoute = .all } label: { Label(Strings.Docs.comments, systemImage: "text.bubble") }
            if store.canShowVersions {
                Button { Task { versions = await store.versions() } } label: { Label(Strings.Docs.versions, systemImage: "clock.arrow.circlepath") }
            }
            Button { info = true } label: { Label(Strings.Docs.info, systemImage: "info.circle") }
            #if DEBUG
            if !store.preview { Button { store.snapshotNow() } label: { Label("Snapshot (debug)", systemImage: "camera") } }
            #endif
            Menu {
                Button(Strings.Docs.exportPdf) { sendPDF() }
                if store.canExportWord {
                    // the one grey line — only when checklists become ☐/☑ lists; nothing else is lost in Word.
                    Button { send(word: true) } label: {
                        Text(Strings.Docs.exportDocx)
                        if store.hasTaskLists { Text(Strings.DocsExport.wordTasks) }
                    }
                }
            } label: { Label(Strings.Files.sendCopy, systemImage: "square.and.arrow.up.on.square") }
            Button { onPaper(print: true) { pages in DocPaper.print(DocPaper.pdf(pages), name: store.name) } } label: { Label(Strings.Docs.print, systemImage: "printer") }
            if let keep = actions.keepOffline { Button { keep() } label: { Label(Strings.Docs.keepOffline, systemImage: "arrow.down.circle") } }
            if store.role.edits, actions.rename != nil || store.preview {
                Button { newName = store.name; renaming = true } label: { Label(Strings.Docs.rename, systemImage: "pencil") }
            }
            if store.role.edits, let move = actions.move { Button { move() } label: { Label(Strings.Docs.move, systemImage: "folder") } }
            if store.role.edits, let delete = actions.delete {
                Button(role: .destructive) { delete() } label: { Label(Strings.Docs.delete, systemImage: "trash") }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel(Strings.Docs.more)
    }

    // MARK: - The line under the header

    /// The line as shown.
    private var shownProblem: DocProblem? { store.problem }

    /// «Сохранить копию»: what this iPhone shows, a document of its own beside this one; it opens once its
    /// content is on the server (or queued with no network after the copy's file was made).
    private func saveCopy() {
        guard !preparing else { return }
        if store.preview {
            let title = Strings.Docs.copyTitle(store.name)
            let request = DocOpenRequest(volume: "demo", node: "copy", docId: "copy-\(UUID().uuidString)", name: title, role: .edit, preview: true)
            let model = DocTextStub(runs: store.model.runs())
            store.dismissProblem()
            savedCopy = SavedCopy { DocEditorStore(request: request, model: model) }
            return
        }
        Task {
            preparing = true
            defer { preparing = false }
            saveCopyOffline = false
            switch await store.saveCurrentCopy() {
            case .made(let request, let onDevice):
                store.dismissProblem()
                savedCopy = SavedCopy(onDevice: onDevice) { DocEditorStore.open(request) }
            case .offline: saveCopyOffline = true
            case .failed: exportFailed = true
            }
        }
    }

    /// «Документ перемещён в папку «X»»: the capsule over the bottom edge for 3 s, no action — the
    /// document does not move under it.
    @ViewBuilder private var movedCapsule: some View {
        if let notice = store.notice, notice.floats { DocNoticeCapsule(notice: notice, retry: { store.retryGrant() }) }
    }

    @ViewBuilder private var lines: some View {
        VStack(spacing: 8) {
            if let problem = shownProblem {
                DocProblemLine(problem: problem, details: { details = problem }, act: { action in
                    switch action {
                    // a confirmation first; p. 4: the copy opens as a document of its own.
                    case .finishMoving, .finishSharing: confirmFinish(action)
                    case .openCopy: if let copy = store.editsCopy { copied = DocEditorStore.open(copy) }
                    case .saveCopy: saveCopy()
                    case .restoreFolder, .addFolderBack: store.bringFolderBack()
                    default:
                        if action == .retry { store.dismissProblem() }
                        store.onProblemAction?(action)
                    }
                }, close: problem.needsDecision || !problem.closes ? nil : { store.dismissProblem() })
            }
            if let retry = copyOffline {
                DocRetryLine(text: Strings.DocsProblem.copyOffline, retry: {
                    // Taken off at once: a second tap would make a second copy.
                    guard copyOffline != nil else { return }
                    copyOffline = nil
                    if retry.versions.selected != retry.version { retry.versions.selected = retry.version }
                    copyVersion(retry.versions, retry.title)
                },
                             close: { copyOffline = nil })
            }
            if saveCopyOffline {
                DocRetryLine(text: Strings.DocsProblem.copyOffline, retry: saveCopy, close: { saveCopyOffline = false })
            }
            // on a phone the reason the old place reads only is a quiet line without ✕; after a
            // day the line of the standing move takes its place.
            if store.moving, store.problem?.phrase != 11 {
                DocQuietLine(icon: "info.circle", text: store.moveBetween ? Strings.DocsMove.movingLine : Strings.DocsMove.sharingLine)
            }
            if let notice = store.notice, !notice.floats {
                DocQuietLine(icon: "info.circle", text: notice.text)
                    .onAppear { UIAccessibility.post(notification: .announcement, argument: notice.text) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, store.problem == nil && store.notice.map(\.floats) != false && copyOffline == nil && !store.moving ? 0 : 6)
        .padding(.bottom, store.problem == nil && store.notice.map(\.floats) != false && copyOffline == nil && !store.moving ? 0 : 6)
        .animation(UIAccessibility.isReduceMotionEnabled ? nil : .easeInOut(duration: 0.2), value: store.problem)
        .animation(UIAccessibility.isReduceMotionEnabled ? nil : .easeInOut(duration: 0.2), value: store.notice)
    }

    private func go(_ person: DocCoauthor) {
        people = false
        guard let presence = store.coauthors.first(where: { $0.id == person.id }), let caret = presence.caret,
              let at = store.model.resolve(cursor: caret) else { return }
        holder.editor?.show(offset: Int(at))
    }
}

/// The editor view, for the screen's menu actions.
@MainActor final class DocEditorHolder {
    weak var editor: DocEditorView?
}

struct DocEditorRepresentable: UIViewRepresentable {
    @ObservedObject var store: DocEditorStore
    let holder: DocEditorHolder
    let onScroll: (CGFloat, Bool) -> Void

    func makeUIView(context: Context) -> DocEditorView {
        let view = DocEditorView(store: store)
        view.onScroll = onScroll
        view.present = { ScreenFront.present($0) }
        holder.editor = view
        return view
    }

    func updateUIView(_ view: DocEditorView, context: Context) {
        view.onScroll = onScroll
        view.roleChanged()
        // Others' edits that came meanwhile (the stream, the demonstration's people).
        view.pull()
        view.cursors.refresh()
    }
}

// MARK: - Pieces

/// A line of the editor's own over the bottom edge, the same in the editor and over the comments' sheet.
struct DocNoticeCapsule: View {
    let notice: DocNoticeText
    /// The capsule's one action: «Повторить» after access that did not come.
    var retry: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            // As wide as its words, centred (UX: «Копия сохранена в «Файлы»», Mac, Android); a long one wraps.
            Text(notice.text).font(.subheadline.weight(.medium)).foregroundStyle(Color(uiColor: .pairxText))
                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            if let retry, case .grantFailed = notice.kind {
                Button(Strings.Docs.retry, action: retry).font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .pairxAccent)).frame(minHeight: 44)
            }
        }
            .padding(.horizontal, 18).padding(.vertical, 12).frame(minHeight: 48)
            .modifier(FilesCapsule())
            .padding(.horizontal, 16).padding(.bottom, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .onAppear { UIAccessibility.post(notification: .announcement, argument: notice.text) }
    }
}

extension DocNoticeText {
    /// A capsule over the bottom edge, not a line under the header.
    var floats: Bool {
        switch kind {
        case .viewOnlyNow, .movedTo, .folderRestored, .grantWaits, .grantFailed: return true
        default: return false
        }
    }

    var text: String {
        switch kind {
        case .viewOnlyNow: return Strings.Docs.viewOnlyNow
        case .badLink: return Strings.Docs.badLink
        case .movedTo(let place): return place.map(Strings.DocsMove.movedTo) ?? Strings.DocsMove.newLink
        case .folderRestored(let name): return Strings.DocsTrashed.folderRestored(name)
        case .grantWaits(let names): return Strings.Files.inviteNotSetUp(names)
        case .grantFailed(let names): return Strings.DocsMention.grantFailed(names)
        }
    }
}

extension DocProblem: Identifiable {
    public var id: Int { phrase }
}

/// A refusal's line: the lock where signatures are the matter, the phrase, «Подробнее», its one action;
/// on the surface, not glass — it is part of the page, under the header.
struct DocProblemLine: View {
    let problem: DocProblem
    let details: () -> Void
    let act: (DocProblem.Action) -> Void
    let close: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: problem.lock ? "lock" : problem.needsDecision ? "exclamationmark.circle" : "info.circle").foregroundStyle(Color(uiColor: .pairxMuted)).accessibilityHidden(true)
                Text(problem.title).font(.subheadline).foregroundStyle(Color(uiColor: .pairxText)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let close {
                    Button(action: close) { Image(systemName: "xmark").font(.footnote.weight(.semibold)) }
                        .foregroundStyle(Color(uiColor: .pairxMuted))
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel(Strings.Common.close)
                }
            }
            HStack(spacing: 16) {
                Button(Strings.Docs.details, action: details)
                if let action = problem.action { Button(action.title) { act(action) }.fontWeight(.semibold) }
            }
            .font(.subheadline)
            .foregroundStyle(Color(uiColor: .pairxText))
            .padding(.leading, 26)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, close == nil ? 10 : 0)
        .padding(.bottom, close == nil ? 0 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .onAppear { UIAccessibility.post(notification: .announcement, argument: problem.title) }
    }
}

/// A line of §12 for something of this screen's own that failed and can be tried again by the person (no «Подробнее»):
/// the phrase, «Повторить», a close.
struct DocRetryLine: View {
    let text: String
    let retry: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(Color(uiColor: .pairxMuted)).accessibilityHidden(true)
            Text(text).font(.subheadline).foregroundStyle(Color(uiColor: .pairxText)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(Strings.Docs.retry, action: retry).font(.subheadline.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxText))
                .frame(minHeight: 44)
            Button(action: close) { Image(systemName: "xmark").font(.footnote.weight(.semibold)) }
                .foregroundStyle(Color(uiColor: .pairxMuted))
                .frame(minWidth: 44, minHeight: 44)
                .accessibilityLabel(Strings.Common.close)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .contain)
        .onAppear { UIAccessibility.post(notification: .announcement, argument: text) }
    }
}

/// A short line of the editor's own, on the surface under the header.
struct DocQuietLine: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(Color(uiColor: .pairxMuted)).accessibilityHidden(true)
            Text(text).font(.subheadline).foregroundStyle(Color(uiColor: .pairxText)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// «Подробнее»: the phrase's detail.
struct DocProblemSheet: View {
    let problem: DocProblem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(problem.detail).font(.body).foregroundStyle(Color(uiColor: .pairxText))
                    .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
            .navigationTitle(problem.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(Strings.Common.close).tint(.primary)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

extension View {
    /// System glass for what floats over the document; a material before iOS 26.
    @ViewBuilder func docGlassCapsule() -> some View {
        if #available(iOS 26.0, *) {
            glassEffect(.regular, in: Capsule())
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }
}

struct DocStateLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon.imageScale(.small); configuration.title }
    }
}

/// A person's face: initials «тон в тон».
struct DocFace: View {
    let person: DocCoauthor
    var size: CGFloat = 28

    var body: some View {
        let tone = UIAvatarView.tone(forSeed: person.seed)
        Text(String(person.name.prefix(1)))
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(Color(uiColor: tone.ink))
            .frame(width: size, height: size)
            .background(Circle().fill(Color(uiColor: tone.fill)))
            .overlay(Circle().stroke(Color(uiColor: .appBackground), lineWidth: 2))
            .accessibilityHidden(true)
    }
}

/// Loading: the header's frame and grey lines, no spinner over the page; after 2 s, the words and a spinner.
struct DocSkeleton: View {
    let slow: Bool
    var words: String
    /// A second line under the words.
    var note: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            RoundedRectangle(cornerRadius: 6).frame(width: 220, height: 28)
            ForEach(0..<7, id: \.self) { i in
                RoundedRectangle(cornerRadius: 5).frame(height: 14).frame(maxWidth: i % 3 == 2 ? 200 : .infinity, alignment: .leading)
            }
            if slow {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(words).font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted))
                }
                .padding(.top, 12)
                .transition(.opacity)
                if let note {
                    Text(note).font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
        }
        .foregroundStyle(Color(uiColor: .pairxSurface))
        .padding(.horizontal, DocTextStyle.margin)
        .padding(.top, 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(note.map { "\(words) \($0)" } ?? words)
    }
}

/// Empty and error states: the bird of the situation, what happened in one line, one main button at most.
struct DocStateView: View {
    var animation: PairxAnimation?
    var symbol: String?
    let title: String
    let message: String
    var button: (String, () -> Void)?

    init(animation: PairxAnimation, title: String, message: String, button: (String, () -> Void)? = nil) {
        self.animation = animation; self.title = title; self.message = message; self.button = button
    }

    init(symbol: String, title: String, message: String, button: (String, () -> Void)? = nil) {
        self.symbol = symbol; self.title = title; self.message = message; self.button = button
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if let animation {
                    PairxAnimationImage(animation: animation).frame(width: PairxAnimation.side, height: PairxAnimation.side)
                        .accessibilityHidden(true)
                } else if let symbol {
                    Image(systemName: symbol).font(.system(size: 40, weight: .regular)).foregroundStyle(Color(uiColor: .pairxMuted))
                        .accessibilityHidden(true)
                }
                Text(title).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(message).font(.body).foregroundStyle(Color(uiColor: .pairxMuted)).multilineTextAlignment(.center)
                if let button {
                    Button(button.0, action: button.1).appButton(prominent: true).padding(.top, 8)
                }
            }
            .foregroundStyle(Color(uiColor: .pairxText))
            .padding(32)
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
        }
    }
}

#if DEBUG
/// The demonstration's way in (`-demoDocument`), with a way out, until «Файлы» push the editor themselves.
struct DocDemoCover: View {
    @Environment(\.dismiss) private var dismiss
    /// `-docRerender=N`: the parent redraws N times (every 50 ms); the log then says how many times the screen opened
    /// its document (`docs opens: 1`) — the check that `open` runs once per screen.
    @State private var redraws = 0

    var body: some View {
        NavigationStack {
            DocEditorScreen(request: DocEditorStore.demoRequest)
                .overlay { Color.clear.opacity(Double(redraws % 2)) }
                .task {
                    let n = Int(ProcessInfo.processInfo.arguments.first { $0.hasPrefix("-docRerender=") }?.dropFirst(13) ?? "") ?? 0
                    guard n > 0 else { return }
                    for _ in 0..<n { redraws += 1; try? await Task.sleep(nanoseconds: 50_000_000) }
                    NSLog("docs opens: %d after %d redraws", DocEditorStore.opens, n)
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: { Image(systemName: "chevron.backward") }.accessibilityLabel(Strings.Common.back)
                    }
                }
        }
    }
}
#endif

