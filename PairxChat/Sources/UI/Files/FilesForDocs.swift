import FileProvider
import SwiftUI
import UIKit

/// What Zeyt Docs ask of «Файлы» for a document node, wherever the editor was opened from (the Files stack, a chat's
/// card, a debug entry): its place in «Файлы», the storage's sheet «Поделиться», and «Доступно без сети». The node is
/// named as Docs name it — the volume and the node's 16 bytes as a UUID or 32 hex digits (DocOpenRequest).
@MainActor enum FilesForDocs {
    /// «Доступно без сети» changed for something in «Файлы» (object: the store): Docs ask `isKept` again for their
    /// open documents and keep or drop their copy.
    static var keptChanged: Notification.Name { FilesStore.keptChanged }

    /// A node of Zeyt Docs opened from «Файлы» (files-parity F1, as Android's `FilesDocs.openers`): `shortcut` is the
    /// shortcut's bytes (`{v:1, kind, volume, node, doc_id}`), `name` its name in «Файлы», `role` `owner`, `manage`, `edit`
    /// or `view`, `item` its system identifier (`d…` or `s<share>/d…`; the place in «Файлы» in the demonstration),
    /// `parent` the system identifier of its folder, nil at the top («Сохранить копию» puts the copy there).
    struct Opened: Sendable {
        let kind: String
        let shortcut: Data
        let name: String
        let role: String
        let item: String
        let parent: String?
    }

    /// Registered by Zeyt Docs and Tables: opens a node of their kind (`doc`, `sheet`) over what is shown. A document
    /// with no opener opens nowhere and «Файлы» say «Не удалось открыть документ»; a sheet with none is previewed (`takes`).
    static var openers: [String: @MainActor (Opened) -> Void] = [:]

    /// An ordinary file handed to Zeyt Docs' viewer (as Android's `FilesDocs.fileOpeners`): `url` is «Файлы»'
    /// own copy of its content, here on this iPhone — read it, never change, move or delete it; `name` its name, `role`
    /// `owner`, `manage`, `edit` or `view`, `item` its system identifier (its place in «Файлы» in the demonstration),
    /// `parent` its folder's, nil at the top («Редактировать в Zeyt» makes the Zeyt document beside it).
    struct FileOpened: Sendable {
        let url: URL
        let name: String
        let role: String
        let item: String
        let parent: String?
    }

    /// Registered by Zeyt Docs by extension, lowercased (`docx`): they show the file themselves, read only, with
    /// «Редактировать в Zeyt». A file with no opener opens in the preview as before.
    static var fileOpeners: [String: @MainActor (FileOpened) -> Void] = [:]

    /// A tap on a file whose content is here: to Docs' viewer for its extension when they registered one; false when not.
    static func openFile(_ entry: FilesEntry, url: URL, model: FilesPresentation) async -> Bool {
        guard !entry.isFolder, let opener = fileOpeners[entry.ext] else { return false }
        let preview = model.store.preview
        let role = preview ? "owner" : await model.shares.share(ofEntry: entry.id).map { model.shares.role($0) } ?? "owner"
        let (item, parent) = await placeOf(entry, url: url, preview: preview)
        opener(FileOpened(url: url, name: entry.name, role: role, item: item, parent: parent))
        return true
    }

    /// The system identifiers of a file here and of its folder (nil at the top); in the demonstration its place in
    /// «Файлы» and no folder.
    private static func placeOf(_ entry: FilesEntry, url: URL, preview: Bool) async -> (String, String?) {
        guard !preview else { return (entry.id, nil) }
        let item = await identifier(of: url) ?? entry.id
        let folder = url.deletingLastPathComponent()
        guard let root = await FilesConnection.shared.root(), folder.standardizedFileURL.path != root.standardizedFileURL.path else { return (item, nil) }
        return (item, await identifier(of: folder))
    }

    /// Registered by Zeyt Docs (and Tables) by kind (`doc`): «＋ → Документ» in a folder of «Файлы» hands them the
    /// folder — its system identifier, nil at the top; in the demonstration its place in «Файлы», nil at the top — and
    /// they make the node (`createDocNode`), its document and open it. With no creator «＋» has no such item.
    static var creators: [String: @MainActor (_ parent: String?) -> Void] = [:]

    /// «＋ → Документ» in `folder` (its place in «Файлы», "" at the top).
    static func create(_ kind: String, in folder: String, model: FilesPresentation) async {
        guard let creator = creators[kind] else { return }
        guard !folder.isEmpty else { creator(nil); return }
        if model.store.preview { creator(folder); return }
        guard let entry = model.store.entry(folder), let url = model.url(entry) else { model.store.tellOpenFailed(); return }
        creator(await identifier(of: url))
    }

    /// Registered by Zeyt Docs by name: work of theirs the app's background refresh («files.refresh») does too —
    /// sending their queues (`DocFlush.run`) — after «Файлы»' own step, in the same time. Each calls `done` once when it
    /// ends and stops through `run.onCancel` when iOS takes the time back. One background task for the app, not one each.
    static var backgroundWork: [String: FilesBackgroundRun.Step] = [:]

    /// The kind of a node of Docs by its name in «Файлы», nil for any other file.
    nonisolated static func kind(of name: String) -> String? {
        switch (name as NSString).pathExtension.lowercased() {
        case "zdoc": "doc"
        case "zsheet": "sheet"
        default: nil
        }
    }

    /// Whether a tap goes to Docs: a document always — with nobody to open it (Docs signed out) «Не удалось открыть»,
    /// never the shortcut as a file; a sheet only while Tables opens sheets, else its preview as before (Tables is
    /// paused: a refusal on every sheet looks broken).
    static func takes(_ name: String) -> Bool {
        guard let kind = kind(of: name) else { return false }
        return kind == "doc" || openers[kind] != nil
    }

    /// A tap on a «.zdoc» / «.zsheet» in «Файлы»: its shortcut, the role here and its folder, then Docs' opener. Docs
    /// register at sign-in, so a missing opener is almost always the start's race: up to 2 s of waiting, the row's ring
    /// turning; false when it never came (the caller says «Не удалось открыть документ»).
    static func open(_ entry: FilesEntry, model: FilesPresentation) async -> Bool {
        guard let kind = kind(of: entry.name) else { return false }
        for _ in 0..<20 where openers[kind] == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        guard let opener = openers[kind] else { return false }
        guard let url = await model.store.open(entry) else { return true }
        guard let shortcut = try? Data(contentsOf: url), !shortcut.isEmpty, shortcut.count <= 4096 else { model.store.tellOpenFailed(); return true }
        let preview = model.store.preview
        let role = preview ? "owner" : await model.shares.share(ofEntry: entry.id).map { model.shares.role($0) } ?? "owner"
        let (item, parent) = await placeOf(entry, url: url, preview: preview)
        opener(Opened(kind: kind, shortcut: shortcut, name: entry.name, role: role, item: item, parent: parent))
        return true
    }

    private static func identifier(of url: URL) async -> String? {
        let item: NSFileProviderItemIdentifier? = await withCheckedContinuation { continuation in
            NSFileProviderManager.getIdentifierForUserVisibleFile(at: url) { item, _, _ in continuation.resume(returning: item) }
        }
        guard let item, item != .rootContainer else { return nil }
        return item.rawValue
    }

    /// The node's place in «Файлы» (its path from the top, as the screens hold it); nil when it is not there (not
    /// synced yet, removed, or «Файлы» are off). In the demonstration, its document.
    static func place(volume: String, node: String, preview: Bool) async -> String? {
        let model = FilesPresentation.shared(preview: preview)
        if preview { return model.store.entries.first { !$0.isFolder && $0.ext == "zdoc" }?.id }
        guard let (url, base) = await located(node: node, model: model) else { return nil }
        return String(url.path.dropFirst(base.count + 1))
    }

    /// The system's identifier of the folder the document lies in, for a copy made beside it («Сохранить копию»,
    /// DocDrive.createDocNode's `parent`); nil when it lies at the top of «Файлы», or is not there. A document at the
    /// top of a shared folder gets the share's folder. Not the demonstration's: its documents have no items.
    static func parentOf(volume: String, node: String, preview: Bool) async -> String? {
        guard !preview, let (url, base) = await located(node: node, model: FilesPresentation.shared(preview: preview)) else { return nil }
        let folder = url.deletingLastPathComponent().standardizedFileURL
        guard folder.path != base else { return nil }
        let item: NSFileProviderItemIdentifier? = await withCheckedContinuation { continuation in
            NSFileProviderManager.getIdentifierForUserVisibleFile(at: folder) { item, _, _ in continuation.resume(returning: item) }
        }
        guard let item, item != .rootContainer else { return nil }
        return item.rawValue
    }

    /// Where the node is on this iPhone — in the person's own files first, then in each mounted share — and the top of
    /// «Файлы» it is under, both standardized.
    private static func located(node: String, model: FilesPresentation) async -> (URL, String)? {
        guard let manager = NSFileProviderManager(for: FilesShared.domain), let root = await FilesConnection.shared.root() else { return nil }
        let base = root.standardizedFileURL.path
        let shares = model.shares.rows.filter(\.mounted).map(\.id)
        for item in FilesDocItem.items(node: node, shares: shares) {
            guard let url = try? await manager.getUserVisibleURL(for: NSFileProviderItemIdentifier(item)) else { continue }
            let standard = url.standardizedFileURL
            if standard.path.hasPrefix(base + "/") { return (standard, base) }
        }
        return nil
    }

    /// The document's shortcut named by its title: `name` without «.zdoc»; the name it has after, for the
    /// header — numbered «План (2)» when another file in its folder has the name. nil for an empty title (keep the name
    /// shown), a node not in «Файлы», or a rename that failed.
    static func rename(volume: String, node: String, preview: Bool, to name: String) async -> String? {
        guard let place = await place(volume: volume, node: node, preview: preview) else { return nil }
        let store = FilesPresentation.shared(preview: preview).store
        guard let entry = store.entry(place) else { return nil }
        return await store.renameDocument(entry, to: name)
    }

    /// «Доступно без сети» for the document: its own mark or its folder's.
    static func isKept(volume: String, node: String, preview: Bool) async -> Bool {
        guard let place = await place(volume: volume, node: node, preview: preview) else { return false }
        return FilesPresentation.shared(preview: preview).store.isKept(id: place)
    }

    /// Turns «Доступно без сети» on or off for the document; false when its node is not in «Файлы». A document kept
    /// through its folder is switched there, as in the Files menu: turning it off here is refused.
    @discardableResult
    static func setKept(volume: String, node: String, preview: Bool, _ on: Bool) async -> Bool {
        guard let place = await place(volume: volume, node: node, preview: preview) else { return false }
        let store = FilesPresentation.shared(preview: preview).store
        if !on, store.isKept(id: place), !store.kept.contains(place) { return false }
        store.setKept(id: place, on)
        return true
    }

    /// A copy Docs made to send, in words of «Файлы» (they do not know Docs' types): the file; a question Docs word
    /// before it can be made (photos not downloaded) whose yes asks again with `allowFrames`; or a failure.
    enum Copy {
        case file(URL)
        case ask(title: String, note: String, goOn: String)
        case failed
    }

    /// The storage's sheet «Поделиться» for the document over the screen in front: «Совместная работа» (a chat's people
    /// get access, the chat its link), «Управлять доступом…» (people and roles of the document, or of the shared folder it
    /// is in) and, when Docs give one, «Отправить копию» as PDF or Word — `copy(word)` makes the file to send (an export), the system's share
    /// sheet sends it. False when the node is not in «Файлы».
    @discardableResult
    static func share(volume: String, node: String, name: String, preview: Bool, copy: ((_ word: Bool, _ allowFrames: Bool) async -> Copy)? = nil) async -> Bool {
        guard let place = await place(volume: volume, node: node, preview: preview) else { return false }
        let model = FilesPresentation.shared(preview: preview)
        let target = await FilesShareTarget.forEntry(place, name: name, isFolder: false, shares: model.shares)
        let host = UIHostingController(rootView: FilesDocShareSheet(model: model, target: target, place: place, name: name, preview: preview, copy: copy))
        host.modalPresentationStyle = .pageSheet
        ScreenFront.present(host)
        return true
    }
}

extension FilesShareTarget {
    /// Something by its path: the share it is in when it is in one (a share has no shares inside it),
    /// else the entry itself.
    @MainActor static func forEntry(_ id: String, name: String, isFolder: Bool, shares: FilesShareStore) async -> FilesShareTarget {
        if let share = await shares.share(ofEntry: id) {
            let row = shares.row(share)
            return FilesShareTarget(share: share, entry: nil, name: row.map(shares.title) ?? name, isFolder: row?.isFolder ?? isFolder)
        }
        return FilesShareTarget(share: nil, entry: id, name: name, isFolder: isFolder)
    }
}

/// «Поделиться «Имя»» for a document: the ways to share it, each one row that leads on at once (as Apple Messages'
/// «Совместная работа» / «Отправить копию»), and its people.
struct FilesDocShareSheet: View {
    @ObservedObject var model: FilesPresentation
    let target: FilesShareTarget
    /// The document's place in «Файлы»: the chat's link points at it, not at the shared folder it is in.
    let place: String
    let name: String
    let preview: Bool
    /// The export Docs make: PDF (false) or Word .docx (true); with frames for photos not downloaded once asked.
    let copy: ((_ word: Bool, _ allowFrames: Bool) async -> FilesForDocs.Copy)?
    @Environment(\.dismiss) private var dismiss
    @State private var people = false
    @State private var sending: FilesActions.Share?
    @State private var making = false
    /// Docs' question before the copy, and the format it was for.
    @State private var question: (word: Bool, title: String, note: String, goOn: String)?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        dismiss()
                        // After this sheet is gone: the chat's picker comes over the editor.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { FilesCollaborate.start(target, place: place, preview: preview) }
                    } label: { Label(Strings.Files.collaborate, systemImage: "bubble.left.and.text.bubble.right") }
                    Button { people = true } label: { Label(Strings.Files.manageAccess, systemImage: "person.2") }
                    if let copy {
                        // Which file goes is chosen first: PDF to read, Word to edit elsewhere.
                        Menu {
                            Button(Strings.Files.copyPdf) { send(copy, word: false) }
                            Button(Strings.Files.copyWord) { send(copy, word: true) }
                        } label: {
                            HStack {
                                Label(Strings.Files.sendCopy, systemImage: "square.and.arrow.up")
                                Spacer()
                                if making { FilesRing(side: 20) }
                            }
                        }
                        .disabled(making)
                    }
                }
                .listRowBackground(FilesLook.surface)
                if failed {
                    FilesText(Strings.Files.actionFailed).font(.footnote).foregroundStyle(FilesLook.muted)
                        .listRowBackground(Color.clear)
                }
            }
            .scrollContentBackground(.hidden)
            .background(FilesLook.background.ignoresSafeArea())
            .foregroundStyle(FilesLook.text)
            .navigationTitle(Strings.Files.shareTitle(name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(Strings.Common.done) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .sheet(isPresented: $people) { FilesPeopleSheet(model: model, target: target).presentationDetents([.large]) }
        .sheet(item: $sending) { share in
            // A document's copy is decrypted: its folder (tmp/doc-export-<uuid>, Docs') goes as soon as the sheet is done.
            FilesShareSheet(urls: share.urls) { share.urls.forEach(Self.dropExport) }.presentationDetents([.medium, .large])
        }
        .alert(question?.title ?? "", isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }), presenting: question) { asked in
            Button(asked.goOn) { if let copy { send(copy, word: asked.word, allowFrames: true) } }
            Button(Strings.Common.cancel, role: .cancel) {}
        } message: { asked in Text(asked.note) }
    }

    /// Removes the export folder of Docs' copy — only a `doc-export-…` folder in the temporary directory, nothing else.
    private static func dropExport(_ url: URL) {
        let folder = url.deletingLastPathComponent().standardizedFileURL
        let tmp = FileManager.default.temporaryDirectory.standardizedFileURL.path
        guard folder.lastPathComponent.hasPrefix("doc-export-"), folder.path.hasPrefix(tmp) else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    private func send(_ copy: @escaping (_ word: Bool, _ allowFrames: Bool) async -> FilesForDocs.Copy, word: Bool, allowFrames: Bool = false) {
        guard !making else { return }
        making = true; failed = false
        Task {
            switch await copy(word, allowFrames) {
            case .file(let url): sending = .init(urls: [url])
            case .ask(let title, let note, let goOn): question = (word, title, note, goOn)
            case .failed: failed = true
            }
            making = false
        }
    }
}
