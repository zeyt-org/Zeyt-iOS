import SwiftUI

/// The pages of «Файлы» in the profile's stack: `files` the overview,
/// `files:all` the top folder, `files:folder:<path>`, `files:recent`, `files:bin`, `files:settings`.
struct FilesPage: View {
    @ObservedObject var model: FilesPresentation
    let route: String
    let push: (String) -> Void
    /// Room for the tab bar under a page of the profile.
    let bottom: CGFloat

    var body: some View {
        Group {
            switch route {
            case "files": FilesOverview(model: model, push: push, bottom: bottom)
            case "files:all": FilesFolderPage(model: model, folder: "", push: push, bottom: bottom)
            case "files:recent": FilesRecentPage(model: model, bottom: bottom)
            case "files:shared": FilesSharedPage(model: model, push: push, bottom: bottom)
            case "files:bin": FilesBinPage(model: model, bottom: bottom)
            case "files:settings": FilesSettingsPage(model: model, bottom: bottom)
            default:
                if route.hasPrefix("files:folder:") {
                    FilesFolderPage(model: model, folder: String(route.dropFirst("files:folder:".count)), push: push, bottom: bottom)
                }
            }
        }
        .onAppear { model.appear() }
        .onDisappear { model.disappear() }
        .modifier(FilesBanner(model: model))
    }

    static func title(_ route: String) -> String {
        switch route {
        case "files": return Strings.Files.title
        case "files:all": return Strings.Files.all
        case "files:recent": return Strings.Files.recent
        case "files:shared": return Strings.Files.shared
        case "files:bin": return Strings.Files.bin
        case "files:settings": return Strings.Files.settings
        default: return (String(route.dropFirst("files:folder:".count)) as NSString).lastPathComponent
        }
    }
}

/// A list page of «Файлы»: the system list on the app's surface, as «Хранилище» (Dashboard/StoragePage.swift).
extension View {
    /// The pages of «Файлы» open without the tab bar: the room at the end is for «+» (56 pt and its margins), so the last
    /// row is never under it, at any text size.
    func filesList(bottom: CGFloat) -> some View {
        scrollContentBackground(.hidden).background(FilesLook.background).pairxTint()
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: 88) }
            .modifier(FilesSectionSpacing())
    }
}

/// 16 pt between the groups where the system lets it be set (iOS 17); the system's own before.
private struct FilesSectionSpacing: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) { content.listSectionSpacing(16) } else { content }
    }
}

/// A group's header as ProfileGroup draws it: on iOS 26 a title-case headline in the muted tone, before it the capitals
/// of the grouped lists; the same on every page, whichever group is first.
struct FilesHeader: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Group {
            if #available(iOS 26.0, *) { FilesText(title).font(.headline).textCase(nil) }
            else { Text(title.uppercased()).font(.footnote.weight(.semibold)) }
        }.foregroundStyle(FilesLook.muted).accessibilityLabel(title).accessibilityAddTraits(.isHeader)
            // Never larger than the rows under it.
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }
}

// MARK: Обзор (4.2)

struct FilesOverview: View {
    @ObservedObject var model: FilesPresentation
    let push: (String) -> Void
    let bottom: CGFloat
    @StateObject private var actions = FilesActions()
    @State private var search = ""
    @State private var entering = false
    @State private var setup = false
    /// Whether this iPhone was removed from the storage on another device (FilesSetup.removed).
    @ObservedObject private var filesSetup = FilesSetup.shared
    /// The icons' column grows with the text, so a large icon never runs into its words; the sections' icons stop at
    /// 28 pt, so «Недавние» and «Корзина» keep their line at the largest sizes.
    @ScaledMetric(relativeTo: .body) private var iconSide: CGFloat = 30
    @ScaledMetric(relativeTo: .body) private var linkIcon: CGFloat = 24

    var body: some View {
        List {
            if !search.isEmpty { FilesSearchResults(model: model, actions: actions, text: search, push: push) } else { content }
        }
        .filesList(bottom: bottom)
        // A removed iPhone has nothing here to look for: the page is only what happened and «Включить снова».
        .modifier(FilesSearchField(text: $search, shown: !(model.store.phase == .off && filesSetup.removed)))
        .overlay(alignment: .bottomTrailing) {
            // While the storage is empty the scene's «Добавить файлы» is the one main button.
            if model.store.phase == .ready, search.isEmpty, !model.store.entries.isEmpty {
                FilesAddButton(items: FilesAddItems(actions: actions, folder: "", model: model))
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if model.store.isOn {
                    Button { push("files:settings") } label: { Image(systemName: "gearshape") }.accessibilityLabel(Strings.Files.settings)
                }
            }
        }
        .modifier(FilesActionSheets(model: model, actions: actions, folder: ""))
        .sheet(isPresented: $entering) { FilesCodeSheet(model: model) }
        // «Две версии»: on the page itself, as a sheet from a row of the list is lost with the row.
        .sheet(item: $model.twoComparing) { pair in FilesTwoSheet(model: model, pair: pair) }
        .sheet(isPresented: $model.twoListing) { FilesTwoList(model: model) }
        // Turned off here (4.11): the first steps again, as from the profile's row.
        .sheet(isPresented: $setup) {
            if let keys = AppKeys.shared.store { FilesSetupSheet(model: model, keys: keys, again: filesSetup.removed, close: { setup = false }) { setup = false } }
        }
        .refreshable { model.store.refresh() }
        // The iPhone that made the storage and closed before the code's step: asked for it again (FilesBegin).
        .onAppear { askOwedCode() }
        .onChange(of: model.store.phase) { _ in askOwedCode() }
    }

    private func askOwedCode() {
        if model.store.phase == .ready, model.store.codeOwed, !setup { setup = true }
    }

    @ViewBuilder private var content: some View {
        let store = model.store
        // Waiting to be let in is a page of its own, as on the Mac: the scene says it, not the line.
        if case .waiting(let code) = store.phase {
            FilesEmpty(scene: .devices, title: Strings.Files.waitingTitle, note: code ? Strings.Files.waitingOrCode : Strings.Files.waitingOther,
                       button: code ? Strings.Files.enterCode : nil) { entering = true }
        } else if !(store.phase == .ready && store.entries.isEmpty && !store.loading && (store.offline || store.readFailed))
                    && !(store.phase == .off && filesSetup.removed) {
            // When the page's scene says it (no network, a list that failed), the line would say it twice — or, worse,
            // that all is saved while nothing could be read.
            Section {
                status
                    .onAppear { model.lineInView = true }
                    .onDisappear { model.lineInView = false }
            }.listRowBackground(FilesLook.surface)
        }
        if store.phase == .off {
            if filesSetup.removed {
                // Removed on another device: what was here is erased; «Включить снова» turns «Файлы» on as a
                // new device, which then waits to be let in. No copy to save, no access to ask for.
                FilesEmpty(scene: .devices, side: 160, title: Strings.Files.removedHereTitle,
                           note: FilesShared.keepingShortWords(Strings.Files.removedHereNote), button: Strings.Files.removedHereTurnOn,
                           footnote: FilesShared.keepingShortWords(Strings.Files.removedHereNotYou), without: ["check"]) { setup = true }
            } else {
                FilesEmpty(scene: .folderFiles, title: Strings.Files.setupTitle, note: Strings.Files.setupNote, button: Strings.Files.turnOn) { setup = true }
            }
        }
        if store.phase == .ready {
            if store.attention > 0 || !model.shares.keyChanged.isEmpty {
                Section { attention } header: { FilesHeader(Strings.Files.attention) }.listRowBackground(FilesLook.surface)
            }
            Section {
                link("files:all", Strings.Files.all, "folder")
                link("files:recent", Strings.Files.recent, "clock")
                link("files:shared", Strings.Files.shared, "person.2", count: model.shares.waiting)
                link("files:bin", Strings.Files.bin, "trash")
            }.listRowBackground(FilesLook.surface)
            if store.loading {
                FilesLoading(height: 80)
            } else if store.entries.isEmpty {
                // Nothing to show is not always an empty storage: no network, or a first read that failed.
                if store.offline {
                    FilesEmpty(scene: .offline, title: Strings.Files.offline, note: Strings.Files.offlineFilesNote)
                } else if store.readFailed {
                    FilesEmpty(scene: .error, title: Strings.Files.loadFailed, button: Strings.Files.retry) { store.refresh() }
                } else {
                    FilesEmpty(scene: .folderFiles, title: Strings.Files.emptyTitle, note: Strings.Files.emptyNote,
                               button: Strings.Files.addFiles, add: FilesAddItems(actions: actions, folder: "", model: model))
                }
            } else {
                // Only folders so far: no recent files, and no header over nothing.
                if !store.recent.isEmpty {
                    Section {
                        ForEach(store.recent) { entry in
                            FilesEntryRow(model: model, actions: actions, entry: entry, showFolder: true, push: push)
                        }
                    } header: { FilesHeader(Strings.Files.recentChanges) }.listRowBackground(FilesLook.surface)
                }
                Section {
                    space(Strings.Files.spaceCloud, store.size)
                    space(Strings.Files.spaceHere, store.sizeHere)
                } header: { FilesHeader(Strings.Files.space) } footer: { FilesText(Strings.Files.inFilesApp).accessibilityLabel(Strings.Files.inFilesApp) }
                    .listRowBackground(FilesLook.surface)
            }
        }
    }

    /// One line of the state, and what it means when it is not plain (4.2).
    @ViewBuilder private var status: some View {
        let store = model.store
        HStack(alignment: .top, spacing: 12) {
            stateIcon.frame(width: min(iconSide, 34), height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                // The answer to «is everything there», large, but never broken into syllables.
                Text(model.lineText).font(.title3.bold()).foregroundStyle(FilesLook.text)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                switch store.shownLine {
                case .hidden:
                    FilesText(Strings.Files.hiddenNote).font(.footnote).foregroundStyle(FilesLook.muted)
                    Button(Strings.Files.openFilesApp) { FilesPresentation.openFilesApp() }.filesButton(prominent: true).padding(.top, 6)
                // «2 изменения только на этом iPhone»; the retry goes by itself.
                case .offline(let n): if n > 0 { FilesText(Strings.Files.onlyHere(n)).font(.footnote).foregroundStyle(FilesLook.muted) }
                case .saving:
                    if let transfer = store.transfer, transfer.total > 0 {
                        FilesText(Strings.Files.savingBytes(FilesPresentation.bytes(transfer.done), FilesPresentation.bytes(transfer.total)))
                            .font(.footnote).foregroundStyle(FilesLook.muted).monospacedDigit()
                    }
                // Step 4: something stays here with the network there. The system retries by itself; with a reason
                // it gave, «Повторить» asks the extension again.
                case .unsaved:
                    if let why = store.unsavedReason {
                        Text(why).font(.footnote).foregroundStyle(FilesLook.muted)
                        Button(Strings.Files.retry) { FilesSync.nudge(); store.refresh() }.filesButton().padding(.top, 6)
                    }
                // The first state, while the first read has not come: never a card without a way on («Включить» is
                // the scene's below once «Файлы» are off for sure).
                case .off where store.phase != .off:
                    Button(Strings.Files.retry) { store.refresh() }.filesButton().padding(.top, 6)
                // The extension has not answered for a while (FilesStore.joiningLong): what to do, and «Повторить» —
                // a new connection, the system asked to start the extension, the phase read again.
                case .joining where store.joiningLong:
                    FilesText(Strings.Files.joiningSlow).font(.footnote).foregroundStyle(FilesLook.muted)
                    Button(Strings.Files.retry) {
                        if !store.preview { FilesConnection.shared.reconnect(); FilesSync.nudge() }
                        store.retryJoining()
                    }.filesButton().padding(.top, 6)
                case .checking: FilesText(Strings.Files.checkingNote).font(.footnote).foregroundStyle(FilesLook.muted)
                case .decide(let n): FilesText(Strings.Files.decideNote(n)).font(.footnote).foregroundStyle(FilesLook.muted)
                default: EmptyView()
                }
                if store.partial { FilesText(Strings.Files.partial).font(.footnote).foregroundStyle(FilesLook.muted) }
            }
            // A new state comes in by its opacity in 0,2 s, never as a jump.
            .id(store.shownLine.step).transition(.opacity)
            Spacer(minLength: 0)
        }.padding(.vertical, 6).accessibilityElement(children: .combine)
        .animation(.easeInOut(duration: 0.2), value: store.shownLine)
    }

    /// The state's sign: the ring of «Сохраняется» as in the rows, the one green tick of «Все изменения сохранены».
    @ViewBuilder private var stateIcon: some View {
        switch model.store.shownLine {
        case .saving: FilesStateMark(state: "saving", side: 24)
        case .saved: Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(FilesLook.good)
        case .decide: FilesStateMark(state: "attention", side: 24)
        case .unsaved: FilesStateMark(state: "waiting", side: 24)
        // «Проверяется» is the set's clock, joining the slow ring.
        case .checking: FilesStateMark(state: "checking", side: 24)
        case .joining: FilesRing(side: 24)
        case .offline: Image(systemName: "icloud.slash").font(.title3).foregroundStyle(FilesLook.muted)
        default: Image(systemName: model.lineIcon).font(.title3).foregroundStyle(FilesLook.text)
        }
    }

    /// The questions themselves come with the engine's cards; until then what is known is said here.
    @ViewBuilder private var attention: some View {
        let store = model.store
        if store.unreachableLong {
            VStack(alignment: .leading, spacing: 4) {
                FilesText(Strings.Files.attentionOfflineTitle).font(.subheadline.weight(.semibold))
                FilesText(Strings.Files.offlineNote).font(.footnote).foregroundStyle(FilesLook.muted)
            }.padding(.vertical, 4)
        }
        // A decision: the orange mark, a short title, the sentence under it.
        if (store.summary?.damaged ?? 0) > 0 {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                FilesStateMark(state: "attention", side: 16).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                VStack(alignment: .leading, spacing: 4) {
                    FilesText(Strings.Files.attentionDamagedTitle).font(.subheadline.weight(.semibold))
                    FilesText(Strings.Files.attentionDamaged).font(.footnote).foregroundStyle(FilesLook.muted)
                }
            }.padding(.vertical, 4)
        }
        // A person in a share whose key changed: nothing new is sealed for them until compared.
        // A decision: the one coloured mark before it, and the way out — the chat, where the code is compared.
        ForEach(Array(model.shares.keyChanged).sorted(), id: \.self) { account in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                FilesStateMark(state: "attention", side: 16).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                VStack(alignment: .leading, spacing: 4) {
                    FilesText(Strings.Files.keyChangedTitle(FilesShareText.name(model.shares, account))).font(.subheadline.weight(.semibold))
                    FilesText(Strings.Files.keyChangedNote).font(.footnote).foregroundStyle(FilesLook.muted)
                    if let open = FilesPresentation.chatAction(account: account) {
                        Button(Strings.Files.compareCode, action: open).filesButton().font(.subheadline.weight(.medium)).padding(.top, 4)
                    }
                }
            }.padding(.vertical, 4)
        }
        // «Две версии»: a card a pair, «Сравнить» opens the comparison.
        FilesTwoCards(model: model)
        // Files an earlier install never sent (FilesUnsent): kept here, put into «Файлы» as a folder of their own.
        if store.showsUnsent {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                FilesStateMark(state: "attention", side: 16).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                VStack(alignment: .leading, spacing: 4) {
                    FilesText(Strings.Files.unsentTitle(store.unsentFiles)).font(.subheadline.weight(.semibold))
                    FilesWholeWords(text: Strings.Files.unsentNote)
                    FilesTwoButtons {
                        Button(Strings.Files.unsentPlace) { Task { await store.placeUnsent() } }
                            .filesButton().font(.subheadline.weight(.medium)).disabled(store.busy)
                        // The 44 pt inside the label: a frame around a borderless button does not grow what is touched.
                        Button { withAnimation { store.laterUnsent() } } label: { Text(Strings.Files.later).frame(minHeight: 44).contentShape(Rectangle()) }
                            .buttonStyle(.borderless).font(.subheadline.weight(.medium)).foregroundStyle(FilesLook.muted)
                            .frame(minHeight: 44).padding(.horizontal, 8)
                    }.padding(.top, 4)
                }
            }.padding(.vertical, 4)
        }
        // The engine's other questions, said until their own cards come.
        if store.questions > 0 {
            FilesText(Strings.Files.decideNote(store.questions)).font(.footnote).foregroundStyle(FilesLook.text).padding(.vertical, 4)
        }
    }

    private func link(_ route: String, _ title: String, _ icon: String, count: Int = 0) -> some View {
        Button { push(route) } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.system(size: min(linkIcon, 28) * 0.8)).foregroundStyle(FilesLook.text)
                    .frame(width: min(linkIcon, 28)).accessibilityHidden(true)
                // One word per section: at the largest sizes it gives a little of its size rather than break into syllables.
                Text(title).foregroundStyle(FilesLook.text).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 4)
                // Invitations to answer and requests to look at, in the text's colour as «Требует внимания» has it.
                if count > 0 { Text("\(count)").foregroundStyle(FilesLook.text).monospacedDigit() }
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(FilesLook.muted.opacity(0.6))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func space(_ title: String, _ bytes: Int64) -> some View {
        HStack {
            Text(title).foregroundStyle(FilesLook.text)
            Spacer()
            Text(FilesPresentation.bytes(bytes)).foregroundStyle(FilesLook.muted).monospacedDigit()
        }.accessibilityElement(children: .combine)
    }
}

/// A row that opens what it is: a folder its page, a file the preview; the long press is the menu (4.3).
struct FilesEntryRow: View {
    @ObservedObject var model: FilesPresentation
    @ObservedObject var actions: FilesActions
    let entry: FilesEntry
    var showFolder = false
    let push: (String) -> Void

    var body: some View {
        Button {
            if entry.isFolder { push("files:folder:" + entry.id) }
            else { Task { await FilesOpen.open(entry, model: model, actions: actions) } }
        } label: {
            HStack {
                FilesRow(model: model, entry: entry, url: model.url(entry), showFolder: showFolder)
                if actions.fetching == entry.id { FilesRing(side: 20).padding(.leading, 4) }
            }
        }
        .buttonStyle(.plain)
        .contextMenu { FilesMenu(model: model, actions: actions, entry: entry) }
        .swipeActions(edge: .trailing) {
            // The list's accent tint would paint it white on white in the dark theme: the system's red of deleting.
            Button(role: .destructive) { actions.deleting = [entry] } label: { Label(Strings.Files.delete, systemImage: "trash") }
                .tint(.red)
        }
    }
}

/// Search by names and folders on this iPhone (4.3): the server knows no names.
struct FilesSearchResults: View {
    @ObservedObject var model: FilesPresentation
    @ObservedObject var actions: FilesActions
    let text: String
    let push: (String) -> Void
    var body: some View {
        let found = model.store.search(text)
        Section {
            ForEach(found) { entry in FilesEntryRow(model: model, actions: actions, entry: entry, showFolder: true, push: push) }
        } footer: { if !found.isEmpty { FilesText(Strings.Files.searchNote).accessibilityLabel(Strings.Files.searchNote) } }
            .listRowBackground(FilesLook.surface)
        if found.isEmpty { FilesEmpty(scene: .notFound, side: 96, title: Strings.Files.searchNone, note: Strings.Files.searchNoneNote) }
    }
}

// MARK: Все файлы: a folder (4.3)

struct FilesFolderPage: View {
    @ObservedObject var model: FilesPresentation
    let folder: String
    let push: (String) -> Void
    let bottom: CGFloat
    @StateObject private var actions = FilesActions()
    @AppStorage("zeyt.files.order") private var order = FilesOrder.name.rawValue
    @State private var search = ""
    @State private var selecting = false
    @State private var selection = Set<String>()

    var body: some View {
        let children = model.store.children(of: folder, order: FilesOrder(rawValue: order) ?? .name)
        List(selection: selecting ? $selection : nil) {
            if search.isEmpty, let share = model.shares.share(containing: folder), !model.shares.departures(of: share).isEmpty {
                Section { ForEach(model.shares.departures(of: share)) { FilesDepartureCard(model: model, departure: $0) } }
                    .listRowBackground(FilesLook.surface)
            }
            if !search.isEmpty {
                FilesSearchResults(model: model, actions: actions, text: search, push: push)
            } else if model.store.loading {
                FilesLoading()
            } else if children.isEmpty {
                FilesEmpty(scene: .folderFiles, side: 110, title: Strings.Files.emptyFolder, button: Strings.Files.add,
                           add: FilesAddItems(actions: actions, folder: folder, model: model))
            } else {
                Section {
                    ForEach(children) { entry in
                        FilesEntryRow(model: model, actions: actions, entry: entry, push: push).tag(entry.id)
                    }
                } footer: { if model.store.partial { FilesText(Strings.Files.partial).accessibilityLabel(Strings.Files.partial) } }
                    .listRowBackground(FilesLook.surface)
            }
        }
        .filesList(bottom: bottom)
        .environment(\.editMode, .constant(selecting ? .active : .inactive))
        .searchable(text: $search, prompt: Strings.Files.search)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if selecting {
                    Button(Strings.Common.done) { selecting = false; selection = [] }
                } else {
                    Menu {
                        Button { selecting = true } label: { Label(Strings.Files.select, systemImage: "checkmark.circle") }
                        Picker(Strings.Files.sort, selection: $order) {
                            FilesText(Strings.Files.sortName).tag(FilesOrder.name.rawValue)
                            FilesText(Strings.Files.sortDate).tag(FilesOrder.date.rawValue)
                            FilesText(Strings.Files.sortSize).tag(FilesOrder.size.rawValue)
                        }
                    } label: { Image(systemName: "ellipsis") }.accessibilityLabel(Strings.Files.more)
                }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                if selecting {
                    Button { if let entry = selectedEntries.first, selectedEntries.count == 1 { actions.moving = entry } } label: {
                        Label(Strings.Files.move, systemImage: "folder")
                    }.disabled(selectedEntries.count != 1)
                    Spacer()
                    Button(role: .destructive) { actions.deleting = selectedEntries } label: { Label(Strings.Files.delete, systemImage: "trash") }
                        .disabled(selectedEntries.isEmpty)
                }
            }
        }
        .toolbar(selecting ? .visible : .hidden, for: .bottomBar)
        .overlay(alignment: .bottomTrailing) {
            // An empty folder's «Добавить» is the one main button.
            if !selecting, search.isEmpty, !model.store.children(of: folder).isEmpty {
                FilesAddButton(items: FilesAddItems(actions: actions, folder: folder, model: model))
            }
        }
        .modifier(FilesActionSheets(model: model, actions: actions, folder: folder))
        .onChange(of: actions.deleting.isEmpty) { empty in if empty { selection = [] } }
        .refreshable { model.store.refresh() }
    }

    private var selectedEntries: [FilesEntry] { selection.compactMap { model.store.entry($0) } }
}

// MARK: Недавние (4.3)

struct FilesRecentPage: View {
    @ObservedObject var model: FilesPresentation
    let bottom: CGFloat
    @StateObject private var actions = FilesActions()
    var body: some View {
        List {
            // While the list is first read: the ring, not an empty page.
            if model.store.loading {
                FilesLoading()
            } else if model.store.recentAll.isEmpty {
                FilesEmpty(scene: .scheduled, title: Strings.Files.recentEmpty, note: Strings.Files.recentEmptyNote)
            }
            Section {
                ForEach(model.store.recentAll.prefix(100)) { entry in
                    FilesEntryRow(model: model, actions: actions, entry: entry, showFolder: true, push: { _ in })
                }
            }.listRowBackground(FilesLook.surface)
        }
        .filesList(bottom: bottom)
        .modifier(FilesActionSheets(model: model, actions: actions, folder: ""))
        .refreshable { model.store.refresh() }
    }
}

// MARK: Корзина (4.5)

struct FilesBinPage: View {
    @ObservedObject var model: FilesPresentation
    let bottom: CGFloat
    /// A shared folder's bin (opened from its «Доступ»), as the Mac's: who deleted what, «Вернуть» for «Правка» and above.
    var share: String? = nil
    @State private var removals: [FilesRemovalRow]?
    @State private var failed = false
    @State private var working: UInt64?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        List {
            if let removals {
                if removals.isEmpty {
                    if share == nil {
                        FilesEmpty(scene: .archive, title: Strings.Files.binEmpty, note: Strings.Files.binEmptyNote)
                    } else {
                        FilesEmpty(scene: .archive, title: Strings.Files.shareBinEmpty)
                    }
                } else {
                    // Whole words: on the largest sizes iOS hyphenates Russian («вер-нуть»).
                    Section { ForEach(removals) { row($0) } } footer: { FilesText(note).accessibilityLabel(note) }
                        .listRowBackground(FilesLook.surface)
                }
            } else if failed {
                FilesEmpty(scene: .error, title: Strings.Files.loadFailed, note: Strings.Files.listFailedNote, button: Strings.Files.retry) {
                    Task { await load() }
                }
            } else {
                FilesLoading()
            }
        }
        .filesList(bottom: bottom)
        .task { await load() }
        .refreshable { await load() }
    }

    private func row(_ removal: FilesRemovalRow) -> some View {
        let large = typeSize.isAccessibilitySize
        let what = HStack(alignment: large ? .top : .center, spacing: 12) {
            FilesIcon(entry: FilesEntry(id: removal.name ?? "", name: removal.name ?? "", isFolder: removal.folder, size: nil, modified: nil,
                                        state: removal.folder ? .folder : .cloud, downloaded: false))
            VStack(alignment: .leading, spacing: 2) {
                // The name is what one looks for in the bin: two lines (more on the largest sizes), the middle gives way.
                // Whole words on the largest sizes: iOS hyphenates Russian otherwise («пись-ма»).
                let name = removal.name ?? Strings.Files.binUnnamed
                (large ? FilesName(name) : Text(name)).foregroundStyle(FilesLook.text).lineLimit(large ? 4 : 2).truncationMode(.middle)
                    .accessibilityLabel(name)
                Text(detail(removal)).font(.footnote).foregroundStyle(FilesLook.muted)
            }
        }
        // A folder comes back whole, as the Mac's says: «Вернуть папку».
        let title = removal.folder ? Strings.Files.bringBackFolder : Strings.Files.bringBack
        return Group {
            if large {
                // The accessibility sizes: the button under the name, the card's whole width — beside it the name was
                // squeezed to a column of letters.
                VStack(alignment: .leading, spacing: 10) {
                    what
                    if working == removal.seq { FilesRing(side: 24) }
                    else if mayBringBack {
                        Button { Task { await bringBack(removal) } } label: { Text(title).frame(maxWidth: .infinity) }
                            .rowButton(shape: .roundedRectangle(radius: 14)).font(.subheadline.weight(.medium))
                    }
                }
            } else {
                HStack(spacing: 12) {
                    what
                    Spacer(minLength: 8)
                    if working == removal.seq { FilesRing(side: 20) }
                    else if mayBringBack {
                        Button(title) { Task { await bringBack(removal) } }.filesButton().font(.subheadline.weight(.medium)).fixedSize()
                    }
                }
            }
        }.padding(.vertical, 2)
    }

    private var mayBringBack: Bool { share.map { model.shares.canEdit($0) } ?? true }
    private var note: String {
        guard let share else { return Strings.Files.binNote }
        return model.shares.canEdit(share) ? Strings.Files.shareBinNote : Strings.Files.shareBinNoteView
    }

    private func detail(_ removal: FilesRemovalRow) -> String {
        var parts: [String] = []
        // In a shared folder, who deleted it and when first (as the Mac's).
        if share != nil {
            let day = FilesPresentation.day(removal.at)
            parts.append(removal.account.map { FilesShareText.name(model.shares, $0) + " · " + day } ?? Strings.Files.deletedOn(day))
        }
        parts.append(removal.folder ? Strings.Files.folderItems(Int(removal.count)) : FilesPresentation.bytes(Int64(removal.size)))
        parts.append(Strings.Files.until(FilesPresentation.day(removal.until)))
        // A number never wraps away from its word («48 КБ», «6 объектов»): the line breaks only between its parts.
        return parts.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }.joined(separator: " · ")
    }

    private func load() async {
        failed = false
        let read = share == nil ? await model.store.bin() : await model.shares.bin(share!)
        if let read { removals = read } else if removals == nil { failed = true }
    }
    private func bringBack(_ removal: FilesRemovalRow) async {
        guard working != removal.seq else { return }
        working = removal.seq
        defer { if working == removal.seq { working = nil } }
        let brought = share == nil ? await model.store.bringBack(removal) : await model.shares.bringBack(share!, removal)
        if brought { removals?.removeAll { $0.seq == removal.seq }; if share != nil { model.store.refresh() } }
        // Failed or not known (no answer in time, said in the capsule): the bin as it is now.
        else { await load() }
    }
}

// MARK: Настройки «Файлов» (4.11)

struct FilesSettingsPage: View {
    @ObservedObject var model: FilesPresentation
    let bottom: CGFloat
    @State private var devices: [FilesDeviceRow]?
    /// The devices could not be read: a quiet line with «Повторить», never an empty section.
    @State private var devicesFailed = false
    @State private var removing: FilesDeviceRow?
    @State private var turningOff = false
    @State private var freeing = false
    @State private var recovery = false
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .body) private var iconSide: CGFloat = 30

    var body: some View {
        let store = model.store
        List {
            Section {
                value(Strings.Files.spaceHere, FilesPresentation.bytes(store.sizeHere))
                value(Strings.Files.spaceKept, FilesPresentation.bytes(store.sizeKept))
                Button {
                    freeing = true
                    Task { await store.freeAll(); freeing = false }
                } label: {
                    HStack { FilesText(Strings.Files.freeAll); if freeing { Spacer(); FilesRing(side: 20) } }
                }.disabled(freeing || !store.files.contains { store.canFree($0) && !store.isKept($0) })
            } header: { FilesHeader(Strings.Files.thisIphoneTitle) } footer: { FilesText(Strings.Files.freeAllNote).accessibilityLabel(Strings.Files.freeAllNote) }
                .listRowBackground(FilesLook.surface)
            Section {
                if devicesFailed {
                    HStack {
                        FilesText(Strings.Files.loadFailed).foregroundStyle(FilesLook.muted)
                        Spacer(minLength: 8)
                        Button(Strings.Files.retry) { Task { await loadDevices() } }.filesButton()
                    }
                } else if let devices {
                    ForEach(devices) { device in deviceRow(device) }
                } else {
                    FilesRing(side: 24).frame(maxWidth: .infinity)
                }
            } header: { FilesHeader(Strings.Files.devices) } footer: { FilesText(Strings.Files.devicesNote).accessibilityLabel(Strings.Files.devicesNote) }
                .listRowBackground(FilesLook.surface)
            if AppKeys.shared.store != nil || store.preview {
                Section {
                    // It leads on, so it has the chevron of a row that does.
                    Button { recovery = true } label: {
                        HStack {
                            FilesText(Strings.Files.recoveryCode).foregroundStyle(FilesLook.text)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(FilesLook.muted.opacity(0.6))
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.listRowBackground(FilesLook.surface)
            }
            Section {
                Button(Strings.Files.turnOff, role: .destructive) { turningOff = true }
                    .confirmationDialog(Strings.Files.turnOffQuestion, isPresented: $turningOff, titleVisibility: .visible) {
                        Button(store.onlyHere.isEmpty ? Strings.Files.turnOff : Strings.Files.turnOffAnyway, role: .destructive) {
                            Task { await store.disable(); dismiss() }
                        }
                    } message: {
                        // What is only here is said before anything goes (4.11).
                        Text(store.onlyHere.isEmpty ? Strings.Files.turnOffText : Strings.Files.turnOffUnsaved(store.onlyHere.count) + "\n\n" + Strings.Files.turnOffText)
                    }
            }.listRowBackground(FilesLook.surface)
        }
        .filesList(bottom: bottom)
        .task { await loadDevices() }
        .alert(Strings.Files.removeDeviceQuestion, isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(Strings.Common.cancel, role: .cancel) {}
            if let device = removing {
                Button(Strings.Files.removeDevice, role: .destructive) { Task { await remove(device) } }
            }
        } message: { FilesText(Strings.Files.devicesNote) }
        .sheet(isPresented: $recovery) {
            if let keys = AppKeys.shared.store { KeysRecoverySheet(keys: keys) { recovery = false } }
        }
    }

    private func value(_ title: String, _ text: String) -> some View {
        HStack { Text(title).foregroundStyle(FilesLook.text); Spacer(); Text(text).foregroundStyle(FilesLook.muted).monospacedDigit() }
            .accessibilityElement(children: .combine)
    }

    private func deviceRow(_ device: FilesDeviceRow) -> some View {
        HStack(spacing: 12) {
            Image(systemName: device.name?.lowercased().contains("mac") == true ? "laptopcomputer" : "iphone").foregroundStyle(FilesLook.text)
                .frame(width: iconSide).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(device.me ? Strings.Files.thisIphoneTitle : device.name ?? Strings.Files.deviceUnknown).foregroundStyle(FilesLook.text)
                FilesText(Strings.Files.deviceSince(FilesPresentation.day(device.since)))
                    .font(.footnote).foregroundStyle(FilesLook.muted)
            }
            Spacer()
            if !device.me {
                Button(Strings.Files.removeDevice, role: .destructive) { removing = device }.filesButton().font(.subheadline.weight(.medium))
            }
        }.padding(.vertical, 2)
    }

    /// Face ID or the passcode first, as removing a Mac asks Touch ID.
    private func remove(_ device: FilesDeviceRow) async {
        if !model.store.preview { guard await OwnerCheck.confirm(Strings.Files.removeDeviceOwner) else { return } }
        if await model.store.remove(device) { devices?.removeAll { $0.id == device.id } }
        // Failed or not known (the capsule says which): the devices as the storage has them now.
        else { await loadDevices() }
    }

    private func loadDevices() async {
        devicesFailed = false
        if let found = await model.store.devices() { devices = found } else if devices == nil { devicesFailed = true }
    }
}

/// The page's search field, left out where there is nothing to look for.
private struct FilesSearchField: ViewModifier {
    @Binding var text: String
    let shown: Bool
    func body(content: Content) -> some View {
        if shown { content.searchable(text: $text, prompt: Strings.Files.search) } else { content }
    }
}
