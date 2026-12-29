import SwiftUI

/// What a page of «Файлы» can open over itself: the preview, the share sheet, the info sheet, the pickers and the
/// dialogs. One per page.
@MainActor final class FilesActions: ObservableObject {
    struct Share: Identifiable { let id = UUID(); let urls: [URL] }
    @Published var share: Share?
    @Published var info: FilesEntry?
    @Published var moving: FilesEntry?
    @Published var renaming: FilesEntry?
    @Published var deleting: [FilesEntry] = []
    /// The people's sheet «Поделиться» (FilesSharePages).
    @Published var sharing: FilesShareTarget?
    @Published var photos = false
    @Published var documents = false
    @Published var newFolder = false
    @Published var name = ""
    /// A file being downloaded to be opened or shared: its row shows a spinner.
    @Published var fetching: String?
    /// A Zeyt document whose opener never came (FilesForDocs.open): «Не удалось открыть документ. Попробуйте ещё раз.»
    @Published var docNoOpener: FilesEntry?
}

/// The long press on a file or folder (4.3): the system's menu.
struct FilesMenu: View {
    @ObservedObject var model: FilesPresentation
    @ObservedObject var actions: FilesActions
    let entry: FilesEntry
    var body: some View {
        let store = model.store
        if !entry.isFolder {
            Button { Task { await FilesOpen.open(entry, model: model, actions: actions) } } label: { Label(Strings.Files.open, systemImage: "eye") }
            // The system's share sheet sends a copy; «Поделиться…» gives people access.
            Button { Task { await FilesOpen.share(entry, model: model, actions: actions) } } label: { Label(Strings.Files.sendCopy, systemImage: "square.and.arrow.up") }
        }
        Button { Task { actions.sharing = await target(entry) } } label: { Label(Strings.Files.sharePeople, systemImage: "person.badge.plus") }
        // «Совместная работа»: the chat's people get access to it, the chat gets its link.
        Button { Task { FilesCollaborate.start(await target(entry), place: entry.id, preview: model.store.preview) } } label: {
            Label(Strings.Files.collaborate, systemImage: "bubble.left.and.text.bubble.right")
        }
        // One switch with a tick on every platform (team lead, 03.12); a file kept through its folder is switched there.
        Toggle(isOn: Binding(get: { store.isKept(entry) }, set: { store.setKept(entry, $0) })) {
            Label(Strings.Files.keep, image: "state-kept")
        }.disabled(store.isKept(entry) && !store.kept.contains(entry.id))
        if store.canFree(entry) {
            // The file stays in the cloud only: the cloud's own mark, not an upload's.
            Button { Task { await store.free(entry) } } label: { Label(Strings.Files.free, image: "state-cloud") }
        }
        Divider()
        Button { actions.name = entry.name; actions.renaming = entry } label: { Label(Strings.Files.rename, systemImage: "pencil") }
        Button { actions.moving = entry } label: { Label(Strings.Files.move, systemImage: "folder") }
        // A folder has no versions: its sheet says what is in it and who has access (files-parity A11, C10).
        if entry.isFolder {
            Button { actions.info = entry } label: { Label(Strings.Files.folderInfo, systemImage: "info.circle") }
        } else {
            Button { actions.info = entry } label: { Label(Strings.Files.info, systemImage: "clock.arrow.circlepath") }
        }
        Divider()
        Button(role: .destructive) { actions.deleting = [entry] } label: { Label(Strings.Files.delete, systemImage: "trash") }
    }

    /// Something inside a share opens the share's people: a share has no shares inside it.
    private func target(_ entry: FilesEntry) async -> FilesShareTarget {
        let shares = model.shares
        if let share = await shares.share(ofEntry: entry.id) {
            let row = shares.row(share)
            return FilesShareTarget(share: share, entry: nil, name: row.map(shares.title) ?? entry.name, isFolder: row?.isFolder ?? entry.isFolder)
        }
        return FilesShareTarget(share: nil, entry: entry.id, name: entry.name, isFolder: entry.isFolder)
    }
}

/// Opening and sharing need the content here: a file only in the cloud comes down first, its row shows it.
@MainActor enum FilesOpen {
    static func open(_ entry: FilesEntry, model: FilesPresentation, actions: FilesActions) async {
        guard actions.fetching == nil else { return }
        actions.fetching = entry.id
        defer { actions.fetching = nil }
        // A Zeyt document is a shortcut: Docs open it, never the preview as a file.
        if FilesForDocs.takes(entry.name) { if await !FilesForDocs.open(entry, model: model) { actions.docNoOpener = entry }; return }
        guard let url = await model.store.open(entry) else { return }
        // A .docx Zeyt Docs show themselves (fileOpeners["docx"]); without their viewer, the preview as before.
        if await FilesForDocs.openFile(entry, url: url, model: model) { return }
        // The files beside it that are already here, to leaf through as in the Files app.
        let siblings = model.store.children(of: entry.folder).filter { !$0.isFolder && ($0.downloaded || $0.id == entry.id) }
        let urls = siblings.compactMap { $0.id == entry.id ? url : model.url($0) }
        let start = siblings.firstIndex { $0.id == entry.id } ?? 0
        if urls.count == siblings.count { FilesPreview.show(urls, start: start) } else { FilesPreview.show([url], start: 0) }
    }
    static func share(_ entry: FilesEntry, model: FilesPresentation, actions: FilesActions) async {
        guard actions.fetching == nil else { return }
        actions.fetching = entry.id
        defer { actions.fetching = nil }
        guard let url = await model.store.open(entry) else { return }
        actions.share = .init(urls: [url])
    }
}

/// Everything a page opens over itself, once for the page.
struct FilesActionSheets: ViewModifier {
    @ObservedObject var model: FilesPresentation
    @ObservedObject var actions: FilesActions
    /// Where «+» puts new things: the page's folder.
    let folder: String

    func body(content: Content) -> some View {
        content
            .sheet(item: $actions.sharing) { FilesPeopleSheet(model: model, target: $0).presentationDetents([.large]) }
            .sheet(item: $actions.share) { FilesShareSheet(urls: $0.urls).presentationDetents([.medium, .large]) }
            .sheet(item: $actions.info) { entry in FilesInfoSheet(model: model, entry: entry) }
            .sheet(item: $actions.moving) { entry in FilesMoveSheet(model: model, entry: entry) }
            .sheet(isPresented: $actions.photos) { FilesPhotoPicker { urls in add(urls) }.ignoresSafeArea() }
            .sheet(isPresented: $actions.documents) { FilesDocumentPicker { urls in add(urls) }.ignoresSafeArea() }
            // «Попробуйте ещё раз» with a way to: «Повторить» waits for the opener again.
            .alert(Strings.Files.docNoOpener, isPresented: Binding(get: { actions.docNoOpener != nil }, set: { if !$0 { actions.docNoOpener = nil } }),
                   presenting: actions.docNoOpener) { entry in
                Button(Strings.Common.retry) { Task { await FilesOpen.open(entry, model: model, actions: actions) } }.keyboardShortcut(.defaultAction)
                Button(Strings.Common.cancel, role: .cancel) {}
            }
            .alert(Strings.Files.newFolder, isPresented: $actions.newFolder) {
                TextField(Strings.Files.folderName, text: $actions.name)
                Button(Strings.Common.cancel, role: .cancel) {}
                Button(Strings.Files.create) {
                    let name = actions.name
                    Task { _ = await model.store.createFolder(name, in: folder) }
                }.disabled(model.store.nameProblem(actions.name, in: folder))
            } message: { if model.store.nameProblem(actions.name, in: folder), !actions.name.trimmingCharacters(in: .whitespaces).isEmpty { FilesText(Strings.Files.nameTaken) } }
            .alert(Strings.Files.rename, isPresented: Binding(get: { actions.renaming != nil }, set: { if !$0 { actions.renaming = nil } })) {
                TextField(Strings.Files.folderName, text: $actions.name)
                Button(Strings.Common.cancel, role: .cancel) {}
                if let entry = actions.renaming {
                    Button(Strings.Files.rename) {
                        let name = actions.name
                        Task { _ = await model.store.rename(entry, to: name) }
                    }.disabled(model.store.nameProblem(actions.name, in: entry.folder, except: entry.id))
                }
            }
            .alert(actions.deleting.count == 1 ? Strings.Files.deleteNamed(actions.deleting[0].name)
                                                : Strings.Files.deleteQuestion(actions.deleting.count),
                   isPresented: Binding(get: { !actions.deleting.isEmpty }, set: { if !$0 { actions.deleting = [] } })) {
                let entries = actions.deleting
                Button(Strings.Common.cancel, role: .cancel) {}
                Button(Strings.Files.delete, role: .destructive) { Task { _ = await model.store.delete(entries) } }
            } message: { FilesText(Strings.Files.deleteNote) }
    }

    private func add(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task {
            _ = await model.store.add(urls, to: folder)
            // The copies the pickers made are not needed any more: the photos' folder, or the document picker's file.
            for url in urls {
                let folder = url.deletingLastPathComponent()
                if folder.lastPathComponent.hasPrefix("zeyt-files-add-") { try? FileManager.default.removeItem(at: folder) }
                else if url.path.hasPrefix(FileManager.default.temporaryDirectory.path) { try? FileManager.default.removeItem(at: url) }
            }
        }
    }
}

/// Where to move a file or folder: every folder, by its place from the top.
struct FilesMoveSheet: View {
    @ObservedObject var model: FilesPresentation
    let entry: FilesEntry
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: String?
    /// The move is on its way: a second tap would ask for it again.
    @State private var moving = false

    var body: some View {
        NavigationStack {
            List(model.store.folders(except: entry.isFolder ? entry.id : nil), id: \.self) { folder in
                Button { chosen = folder } label: {
                    HStack(spacing: 12) {
                        // The set's folder, 24 pt, in the text's colour.
                        FilesLook.image("type-folder").resizable().scaledToFit().foregroundStyle(FilesLook.text).frame(width: 24, height: 24)
                            .padding(.leading, CGFloat(folder.split(separator: "/").count) * 16)
                        Text(folder.isEmpty ? Strings.Files.top : (folder as NSString).lastPathComponent).foregroundStyle(FilesLook.text)
                        Spacer()
                        if chosen == folder { Image(systemName: "checkmark").foregroundStyle(Color(uiColor: .pairxAccent)) }
                    }
                }
                .disabled(folder == entry.folder)
                .listRowBackground(FilesLook.surface)
                .accessibilityAddTraits(chosen == folder ? .isSelected : [])
            }
            .scrollContentBackground(.hidden).background(FilesLook.background)
            .navigationTitle(Strings.Files.moveTitle(entry.name)).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    CommitButton(Strings.Files.moveHere) {
                        guard let chosen, !moving else { return }
                        moving = true
                        Task {
                            if await model.store.move(entry, to: chosen) { dismiss() }
                            moving = false
                        }
                    }.disabled(chosen == nil || model.store.nameProblem(entry.name, in: chosen ?? entry.folder))
                }
            }
        }
    }
}

/// «Сведения и версии»: what the file is, and the contents it had in the last 30 days. Restoring makes
/// a new version; the current one stays in the list. A folder's «Сведения»: where it is, what is in it, who has access.
struct FilesInfoSheet: View {
    @ObservedObject var model: FilesPresentation
    let entry: FilesEntry
    @Environment(\.dismiss) private var dismiss
    @State private var versions: [FilesVersionRow]?
    @State private var failed = false
    @State private var restoring: FilesVersionRow?
    @State private var share: FilesActions.Share?
    @State private var working: UInt64?
    @State private var sharing: FilesShareTarget?
    /// The shared folder the file is in: its versions are named by their authors, and «Просмотр» does not restore.
    @State private var inShare: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            List {
                Section {
                    // On the accessibility sizes the icon goes above: the name keeps the card's width, in whole words.
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 14))
                    layout {
                        FilesIcon(entry: current, url: model.url(current), side: typeSize.isAccessibilitySize ? 44 : 56)
                        VStack(alignment: .leading, spacing: 2) {
                            FilesName(current.name).font(.headline).foregroundStyle(FilesLook.text).lineLimit(typeSize.isAccessibilitySize ? nil : 3)
                            FilesText(model.stateText(current)).font(.subheadline).foregroundStyle(FilesLook.muted)
                        }
                    }.padding(.vertical, 6).accessibilityElement(children: .combine)
                }.listRowBackground(FilesLook.surface)
                Section {
                    row(Strings.Files.folderLabel, current.folder.isEmpty ? Strings.Files.top : current.folder)
                    if current.isFolder {
                        let contents = model.store.contents(of: current.id)
                        // A number keeps its word: never «4,5 / МБ» or «4 / файла» on the accessibility sizes.
                        let glued = { (text: String) in text.replacingOccurrences(of: " ", with: "\u{00A0}") }
                        row(Strings.Files.contents, contents.files == 0 ? Strings.Files.emptyFolder
                            : "\(glued(Strings.Files.fileCount(contents.files))) · \(glued(FilesPresentation.bytes(contents.bytes)))")
                        if let modified = contents.modified { row(Strings.Files.folderModified, FilesPresentation.long(modified)) }
                    } else {
                        if let size = current.size { row(Strings.Files.size, FilesPresentation.bytes(size)) }
                        if let modified = current.modified { row(Strings.Files.modified, FilesPresentation.long(modified)) }
                    }
                }.listRowBackground(FilesLook.surface)
                Section { FilesAccessBlock(model: model, entry: current) { sharing = $0 } } header: { FilesHeader(Strings.Files.access) }
                    .listRowBackground(FilesLook.surface)
                if !current.isFolder {
                    Section { versionRows } header: { FilesHeader(Strings.Files.versions) }.listRowBackground(FilesLook.surface)
                }
            }
            .scrollContentBackground(.hidden).background(FilesLook.background)
            .navigationTitle(current.isFolder ? Strings.Files.folderInfo : Strings.Files.info).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.tint(.primary).accessibilityLabel(Strings.Common.close)
                }
            }
            .task { if !current.isFolder { await load() } }
            .alert(Strings.Files.restoreQuestion, isPresented: Binding(get: { restoring != nil }, set: { if !$0 { restoring = nil } })) {
                Button(Strings.Common.cancel, role: .cancel) {}
                if let version = restoring {
                    Button(Strings.Files.restore) { Task { _ = await model.store.restore(version, of: current); await load() } }
                }
            } message: { FilesText(Strings.Files.restoreNote) }
            .sheet(item: $share) { FilesShareSheet(urls: $0.urls).presentationDetents([.medium, .large]) }
            .sheet(item: $sharing) { FilesPeopleSheet(model: model, target: $0).presentationDetents([.large]) }
            .modifier(FilesBanner(model: model, capsule: false))
        }
    }

    /// The entry as it is now: the list is read again while the sheet is open.
    private var current: FilesEntry { model.store.entry(entry.id) ?? entry }

    /// A title and its value side by side; on the accessibility sizes the value goes under its title, in whole words
    /// (two narrow columns broke «Содер-жимое» and «4 / файла»).
    @ViewBuilder private func row(_ title: String, _ value: String) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                FilesText(title).foregroundStyle(FilesLook.muted)
                FilesText(value).foregroundStyle(FilesLook.text)
            }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
        } else {
            HStack(alignment: .firstTextBaseline) {
                Text(title).foregroundStyle(FilesLook.muted)
                Spacer(minLength: 12)
                Text(value).foregroundStyle(FilesLook.text).multilineTextAlignment(.trailing)
            }.font(.subheadline).accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var versionRows: some View {
        if let versions {
            if versions.filter({ !$0.current }).isEmpty { FilesText(Strings.Files.noVersions).font(.subheadline).foregroundStyle(FilesLook.muted) }
            ForEach(versions) { version in versionRow(version) }
        } else if failed {
            VStack(alignment: .leading, spacing: 8) {
                FilesText(Strings.Files.versionsFailed).font(.subheadline).foregroundStyle(FilesLook.muted)
                Button(Strings.Files.retry) { Task { await load() } }.filesButton()
            }
        } else {
            FilesRing(side: 24).frame(maxWidth: .infinity)
        }
    }

    private func versionRow(_ version: FilesVersionRow) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(version.current ? Strings.Files.now : FilesPresentation.long(version.at)).foregroundStyle(FilesLook.text)
                Text(detail(version)).font(.footnote).foregroundStyle(FilesLook.muted)
            }
            Spacer()
            if working == version.seq { FilesRing(side: 20) }
            else if !version.current, version.available {
                Menu {
                    Button { Task { await look(version) } } label: { Label(Strings.Files.look, systemImage: "eye") }
                    Button { Task { await copy(version) } } label: { Label(Strings.Files.saveCopy, systemImage: "square.and.arrow.up") }
                    // One who only looks at a shared folder looks and copies, but does not put an old version back.
                    if mayRestore {
                        Button { restoring = version } label: { Label(Strings.Files.restore, systemImage: "clock.arrow.circlepath") }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).frame(width: 44, height: 44)
                }.accessibilityLabel(Strings.Files.more).foregroundStyle(FilesLook.text)
            }
        }.accessibilityElement(children: .combine)
    }

    private func detail(_ version: FilesVersionRow) -> String {
        var parts: [String] = []
        if let size = version.size { parts.append(FilesPresentation.bytes(Int64(size))) }
        // In a shared folder, who made it (as the Mac's «Версии»); in one's own files, which device.
        if inShare != nil, let account = version.account {
            parts.append(FilesShareText.name(model.shares, account))
        } else {
            parts.append(version.mine ? Strings.Files.thisIphone : Strings.Files.otherDevice)
        }
        if !version.available { parts.append(Strings.Files.versionGone) }
        return parts.joined(separator: " · ")
    }

    private var mayRestore: Bool { inShare.map { model.shares.role($0) != "view" } ?? true }

    private func load() async {
        failed = false
        inShare = await model.shares.share(ofEntry: current.id)
        let read = await model.store.versions(of: current)
        if let read { versions = read } else if versions == nil { failed = true }
    }
    private func look(_ version: FilesVersionRow) async {
        working = version.seq
        defer { if working == version.seq { working = nil } }
        if let url = await model.store.copy(version, of: current) { FilesPreview.show([url], start: 0) }
    }
    private func copy(_ version: FilesVersionRow) async {
        working = version.seq
        defer { if working == version.seq { working = nil } }
        if let url = await model.store.copy(version, of: current) { share = .init(urls: [url]) }
    }
}
