import SwiftUI

/// «Стикеры»: the person's own sets; the sets
/// of the panel in its order — dragged to reorder, swiped to remove or to the archive; the archive. A set opens its sheet.
struct StickersSettingsPage: View {
    @ObservedObject var library: StickerLibraryStore
    /// Room for the tab bar under a page of the profile.
    let bottom: CGFloat
    @State private var mine: [MadeStickerSet] = []
    @State private var loadedMine = false
    /// Why my sets did not come: not «you have none yet».
    @State private var mineProblem: String?
    @State private var editMode: EditMode = .inactive
    @State private var opened: StickerSetSource?
    @State private var problem: String?
    /// An import from a link: its sheet, and the one running now for the row in «Мои наборы».
    @State private var importing = false
    /// The set an import made, opened as its sheet goes.
    @State private var importedSet: String?
    @State private var running: StickerImport?

    private var muted: Color { Color(uiColor: .pairxMuted) }

    var body: some View {
        List { Group {
            Section {
                if mine.isEmpty {
                    if let mineProblem { ListProblem(text: mineProblem) { self.mineProblem = nil; loadedMine = false; Task { await loadMine() } } }
                    else if loadedMine { empty } else { HStack { Spacer(); ProgressView(); Spacer() }.frame(minHeight: 60) }
                } else {
                    if let running { importRow(running) }
                    ForEach(mine) { set in row(set) { opened = .made(set.set) } }
                    Button { create(nil) } label: {
                        Label(Strings.Chat.makeSticker, systemImage: "plus.circle.fill").font(.body.weight(.semibold)).foregroundStyle(Color.friendsAccentFill)
                    }.frame(minHeight: 44)
                    importButton
                }
            } header: { Text(Strings.Sticker.mySets) } footer: {
                Text(Strings.Sticker.mySetsNote)
            }
            Section {
                ForEach(panel) { entry in
                    switch entry {
                    case .carried(let set):
                        Button { opened = .carried(set) } label: {
                            SetRow(title: set.title, count: set.stickers.count, cover: set.refs.first, note: Strings.Sticker.builtin)
                        }.buttonStyle(.plain).deleteDisabled(true)
                    case .made(let set):
                        row(set) { opened = .made(set.set) }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { change { try await library.remove(set.set) } } label: { Label(Strings.Study.remove, systemImage: "trash") }.tint(.red)
                                Button { change { try await library.archive(set.set, true) } } label: { Label(Strings.Sticker.archive, systemImage: "archivebox") }.tint(.orange)
                            }
                    }
                }
                .onMove(perform: move)
            } header: { Text(Strings.Sticker.panelSets) } footer: {
                Text(Strings.Sticker.panelNote)
            }
            if !library.library.archived.isEmpty {
                Section {
                    NavigationLink {
                        ArchivedStickerSets(library: library, open: { opened = .made($0) })
                    } label: {
                        HStack { Text(Strings.ChatList.archive); Spacer(); Text("\(library.library.archived.count)").foregroundStyle(muted) }
                    }
                } footer: { Text(Strings.Sticker.archiveNote) }
            }
            Color.clear.frame(height: bottom).listRowBackground(Color.clear)
        }.pairxRows() }
        .scrollContentBackground(.hidden)
        .background(Color(uiColor: .appBackground))
        .toolbar { if !library.library.sets.isEmpty { ListEditButton(mode: $editMode) } }
        .environment(\.editMode, $editMode)
        .task {
            library.refresh()
            await loadMine()
        }
        .task(id: running?.id) { await followImport() }
        .refreshable { library.refresh(); await loadMine() }
        .sheet(item: Binding(get: { opened.map(Opened.init) }, set: { opened = $0?.source })) { item in
            StickerSetSheetView(source: item.source, library: library, send: nil) { opened = nil }
                .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
                .onDisappear { Task { await loadMine() } }
        }
        .sheet(isPresented: $importing, onDismiss: {
            // The set's sheet once this one has gone.
            if let name = importedSet { importedSet = nil; opened = .made(name) }
            Task { await loadImport(); await loadMine() }
        }) {
            StickerImportSheet(library: library, resume: running, open: { name in importedSet = name }) { importing = false }
            .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .alert(Strings.Space.failed, isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    private func row(_ set: MadeStickerSet, open: @escaping () -> Void) -> some View {
        Button(action: open) { SetRow(title: set.title, count: set.stickers.count, cover: set.refs.first { $0.file == set.coverFile } ?? set.refs.first) }
            .buttonStyle(.plain)
    }

    /// No set of one's own yet: the bird, a line of what it is, the button.
    private var empty: some View {
        VStack(spacing: 10) {
            PairxAnimationImage(animation: .hello).frame(width: 120, height: 120)
            Text(Strings.Sticker.first).font(.headline).multilineTextAlignment(.center)
            Text(Strings.Sticker.firstNote).font(.subheadline).foregroundStyle(muted)
                .multilineTextAlignment(.center)
            StickerPrimaryButton(title: Strings.Chat.makeSticker, symbol: "plus") { create(nil) }.padding(.top, 6)
            StickerSecondaryButton(title: Strings.Sticker.importLink, symbol: "link") { importing = true }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 14)
    }

    private var importButton: some View {
        Button { importing = true } label: {
            Label(Strings.Sticker.importLink, systemImage: "link.circle.fill").font(.body.weight(.semibold)).foregroundStyle(Color.friendsAccentFill)
        }.frame(minHeight: 44)
    }

    /// The import running now: its title and how far it is; a tap opens its sheet.
    private func importRow(_ state: StickerImport) -> some View {
        Button { importing = true } label: {
            HStack(spacing: 14) {
                ProgressView(value: state.fraction).progressViewStyle(.circular).frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.title).font(.body).lineLimit(1)
                    Text(Strings.Sticker.importing + " " + state.fraction.formatted(.percent.precision(.fractionLength(0))))
                        .font(.footnote.monospacedDigit()).foregroundStyle(muted)
                }
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityElement(children: .combine)
    }

    private func loadImport() async {
        let state = try? await library.importStatus()
        running = state?.running == true ? state : nil
    }

    /// While an import runs and its sheet is closed: its row every two seconds; once done, the new set in the list.
    private func followImport() async {
        guard let id = running?.id else { return }
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled, !importing else { continue }
            guard let state = try? await library.importStatus(id) else { continue }
            if state.running { running = state } else { running = nil; await loadMine(); return }
        }
    }

    /// A new sticker — into `set`, or a new set — from a photo the person picks.
    private func create(_ set: String?) {
        guard let top = StoryPresenter.top() else { return }
        StickerMaker.start(from: top, library: library, set: set, newSet: set == nil)
    }

    private func loadMine() async {
        let memory = ChatRuntime.shared.session?.store.memory
        if mine.isEmpty, let known = memory?.recall("stickers:mine", as: [MadeStickerSet].self) { mine = known }
        do { mine = try await library.mine(); mineProblem = nil; memory?.keep(mine, "stickers:mine") } catch { mineProblem = (error as? ChatError)?.message ?? Strings.Common.tryAgain }
        if !loadedMine { await loadImport() }
        loadedMine = true
    }

    /// A set of the panel: one the app carries (its place kept on the device) or one of the library.
    private enum Entry: Identifiable {
        case carried(StickerSet), made(MadeStickerSet)
        var id: String { switch self { case .carried(let set): return "app:" + set.set; case .made(let set): return set.set } }
    }

    @State private var carriedIndex = StickerCarriedPlace.index()

    private var panel: [Entry] {
        var all = library.library.sets.map(Entry.made)
        all.insert(contentsOf: StickerCatalog.sets.map(Entry.carried), at: min(carriedIndex, all.count))
        return all
    }

    private func move(_ from: IndexSet, _ to: Int) {
        var entries = panel
        entries.move(fromOffsets: from, toOffset: to)
        if let index = entries.firstIndex(where: { if case .carried = $0 { return true }; return false }) {
            carriedIndex = index
            StickerCarriedPlace.set(index)
            StickerSheets.library?.onChange?()
        }
        let names = entries.compactMap { entry -> String? in if case .made(let set) = entry { return set.set }; return nil }
        if names != library.library.sets.map(\.set) { change { try await library.order(names) } }
    }

    private func change(_ work: @escaping () async throws -> Void) {
        Task { do { try await work() } catch { problem = (error as? ChatError)?.message ?? Strings.Common.tryAgain } }
    }

    private struct Opened: Identifiable {
        let source: StickerSetSource
        var id: String {
            switch source { case .carried(let set): return "app:" + set.set; case .made(let name): return name }
        }
    }
}

/// A set in a list: its cover, title and count.
private struct SetRow: View {
    let title: String
    let count: Int
    let cover: StickerRef?
    var note = ""
    var body: some View {
        HStack(spacing: 14) {
            Group { if let cover { StickerCellView(sticker: cover) } else { Color.clear } }.frame(width: 40, height: 40).allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body).lineLimit(2)
                Text(Strings.Sticker.count(count) + (note.isEmpty ? "" : " · " + note))
                    .font(.footnote).foregroundStyle(Color(uiColor: .pairxMuted))
            }
            Spacer(minLength: 0)
        }.contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

private struct ArchivedStickerSets: View {
    @ObservedObject var library: StickerLibraryStore
    let open: (String) -> Void
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List { Group {
            if library.library.archived.isEmpty {
                Text(Strings.Sticker.archiveEmpty).foregroundStyle(Color(uiColor: .pairxMuted)).frame(maxWidth: .infinity).listRowBackground(Color.clear)
            }
            ForEach(library.library.archived) { set in
                HStack {
                    Button { open(set.set) } label: { SetRow(title: set.title, count: set.stickers.count, cover: set.refs.first) }.buttonStyle(.plain)
                    Button(Strings.Sticker.restore) { change { try await library.archive(set.set, false) } }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
                .swipeActions { Button(role: .destructive) { change { try await library.remove(set.set) } } label: { Label(Strings.Study.remove, systemImage: "trash") }.tint(.red) }
            }
        }.pairxRows() }
        .scrollContentBackground(.hidden).background(Color(uiColor: .appBackground))
        .navigationTitle(Strings.ChatList.archive).navigationBarTitleDisplayMode(.inline)
        // The last set brought back: the page has nothing left to show.
        .onChange(of: library.library.archived.isEmpty) { empty in if empty { dismiss() } }
        .alert(Strings.Space.failed, isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }
    private func change(_ work: @escaping () async throws -> Void) {
        Task { do { try await work() } catch { problem = (error as? ChatError)?.message ?? Strings.Common.tryAgain } }
    }
}

/// The same page over a chat, from the panel's gear.
struct StickersSettingsSheet: View {
    @ObservedObject var library: StickerLibraryStore
    let close: () -> Void
    var body: some View {
        NavigationStack {
            StickersSettingsPage(library: library, bottom: 0)
                .navigationTitle(Strings.Composer.stickers).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.close, action: close) } }
        }
    }
}
