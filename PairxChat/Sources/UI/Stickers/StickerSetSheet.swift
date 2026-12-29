import SwiftUI
import UIKit

/// What a set's sheet shows: a set the app carries, or a set people made, by its name.
enum StickerSetSource: Equatable {
    case carried(StickerSet)
    case made(String)
}

/// The sheet of a sticker set, opened from a sticker, a link or the settings: its
/// cover, title and stickers; «Добавить N стикеров» / «Убрать»; the link, a report. One's own set is edited in place, as
/// the Home Screen is: «Изменить» sets the stickers wobbling with «×» on each, they are dragged to a new place, a tap
/// changes a sticker's emoji or makes it the cover; «Добавить стикер» is the first tile.
struct StickerSetSheetView: View {
    let source: StickerSetSource
    @ObservedObject var library: StickerLibraryStore
    /// A tap sends the sticker to the chat on screen; nil where there is no chat (the settings).
    let send: ((StickerRef) -> Void)?
    let close: () -> Void

    @State private var made: MadeStickerSet?
    @State private var missing = false
    /// The set did not come for want of an answer: it may well be there.
    @State private var unread: String?
    @State private var busy = false
    @State private var changes: Task<Void, Never>?
    @State private var waiting = 0
    @State private var editing = false
    @State private var wobble = false
    @State private var problem: String?
    @State private var chosen: MadeSticker?
    @State private var removing: MadeSticker?
    @State private var emojiFor: MadeSticker?
    @State private var emojiText = ""
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var confirmDelete = false
    @State private var reporting = false
    @State private var dragging: MadeSticker?
    @State private var copied = false
    /// A sticker was picked and the sheet closes: a second quick tap sent another.
    @State private var gone = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var background: Color { Color(uiColor: .appBackground) }

    private var title: String {
        switch source {
        case .carried(let set): return set.title
        case .made: return made?.title ?? (missing ? Strings.Sticker.setUnavailable : "")
        }
    }
    private var refs: [StickerRef] {
        switch source {
        case .carried(let set): return set.refs
        case .made: return made?.refs ?? []
        }
    }
    private var cover: StickerRef? {
        switch source {
        case .carried(let set): return set.refs.first
        case .made: return made.flatMap { set in set.refs.first { $0.file == set.coverFile } ?? set.refs.first }
        }
    }
    private var mine: Bool { made?.mine == true }

    var body: some View {
        NavigationStack {
            content
                .background(background.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button { close() } label: { Image(systemName: "xmark").font(.body.weight(.semibold)) }.accessibilityLabel(Strings.Common.close)
                    }
                    if let made {
                        ToolbarItemGroup(placement: .primaryAction) {
                            if mine {
                                if editing { CommitButton(Strings.Common.done) { setEditing(false) } }
                                else { Button(Strings.Common.change) { setEditing(true) } }
                            }
                            if !editing { menu(made) }
                        }
                    }
                }
        }
        .presentationBackground(background)
        .task { await load() }
        // A sticker added from the editor over this sheet, an edit elsewhere: the set as the store has it now.
        .onChange(of: library.revision) { _ in
            if case .made(let name) = source, !busy, !editing, let known = library.known(name) { made = known }
        }
        .alert(Strings.Space.failed, isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
        .alert(Strings.Sticker.emojiTitle, isPresented: Binding(get: { emojiFor != nil }, set: { if !$0 { emojiFor = nil } })) {
            TextField("😂", text: $emojiText)
            Button(Strings.Common.cancel, role: .cancel) {}
            Button(Strings.Common.save) { if let sticker = emojiFor { saveEmoji(sticker) } }
        } message: { Text(Strings.Sticker.emojiRule) }
        .alert(Strings.Sticker.setName, isPresented: $renaming) {
            TextField(Strings.Space.nameSection, text: $newTitle)
            Button(Strings.Common.cancel, role: .cancel) {}
            Button(Strings.Common.save) { rename() }
        }
        .alert(Strings.Sticker.deleteSetQuestion, isPresented: $confirmDelete) {
            Button(Strings.Common.cancel, role: .cancel) {}
            Button(Strings.Common.delete, role: .destructive) { deleteSet() }
        } message: { Text(Strings.Sticker.deleteSetNote) }
        .alert(Strings.Sticker.deleteQuestion, isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { sticker in
            Button(Strings.Common.cancel, role: .cancel) {}
            Button(Strings.Common.delete, role: .destructive) { deleteSticker(sticker) }
        } message: { _ in Text(Strings.Sticker.deleteNote) }
        .confirmationDialog(Strings.Sticker.reportSet, isPresented: $reporting, titleVisibility: .visible) {
            Button(Strings.Chat.reportSpam) { report("spam") }
            Button(Strings.Sticker.reportAbuse) { report("abuse") }
            Button(Strings.Sticker.reportIllegal) { report("illegal") }
            Button(Strings.Chat.reportOther) { report("other") }
        }
        .confirmationDialog(Strings.Chat.sticker, isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), presenting: chosen) { sticker in
            Button(Strings.Sticker.changeEmoji) { emojiText = sticker.emoji.joined(); emojiFor = sticker }
            Button(Strings.Sticker.makeCover) { setCover(sticker) }
            Button(Strings.Sticker.delete, role: .destructive) { removing = sticker }
        }
    }

    @ViewBuilder private var content: some View {
        if case .made = source, made == nil {
            VStack(spacing: 12) {
                if missing {
                    Image(systemName: "face.dashed").font(.system(size: 44)).foregroundStyle(muted)
                    Text(Strings.Sticker.setGone).foregroundStyle(muted).multilineTextAlignment(.center)
                } else if let unread {
                    Text(unread).foregroundStyle(muted).multilineTextAlignment(.center).padding(.horizontal, 24)
                    Button(Strings.Common.retry) { self.unread = nil; Task { await load() } }.glassButton()
                } else { ProgressView() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                header
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    if mine, let made, made.stickers.count < 120 { addTile(made.set) }
                    ForEach(refs, id: \.self) { ref in cell(ref) }
                }
                .padding(.horizontal, 12).padding(.bottom, 24)
            }
            .safeAreaInset(edge: .bottom) { bottomButton }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            if let cover { StickerCellView(sticker: cover).frame(width: 64, height: 64).allowsHitTesting(false) }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title3.weight(.bold)).lineLimit(2)
                Text(meta).font(.subheadline).foregroundStyle(muted).lineLimit(1)
                if made?.imported == true {
                    Text(Strings.Sticker.fromTelegram).font(.footnote).foregroundStyle(muted).lineLimit(1)
                } else if case .made(let name) = source {
                    Text(Brand.links + "/stickers/" + name).font(.footnote).foregroundStyle(Color.friendsAccentFill).lineLimit(1).truncationMode(.middle)
                }
                if let note { Text(note).font(.footnote).foregroundStyle(muted).padding(.top, 2) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, StickerStyle.gutter).padding(.top, 4).padding(.bottom, 14)
        .accessibilityElement(children: .combine)
    }

    private var meta: String {
        let count = Strings.Sticker.count(refs.count)
        switch source {
        case .carried: return count + Strings.Sticker.builtinSuffix
        case .made: return mine ? count + Strings.Sticker.mineSuffix : count
        }
    }

    private var note: String? {
        if editing { return Strings.Sticker.editHint }
        return send != nil ? Strings.Sticker.tapToSend : nil
    }

    private func addTile(_ set: String) -> some View {
        Button { addSticker(to: set) } label: {
            Color.clear.aspectRatio(1, contentMode: .fit)
                .overlay {
                    VStack(spacing: 6) {
                        Image(systemName: "plus").font(.system(size: 26, weight: .semibold))
                        Text(Strings.Group.add).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.6).dynamicTypeSize(...DynamicTypeSize.xLarge)
                    }
                    .foregroundStyle(Color.friendsAccentFill)
                }
                .background(Color.friendsAccentFill.opacity(0.1), in: RoundedRectangle(cornerRadius: StickerStyle.tileRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: StickerStyle.tileRadius, style: .continuous)
                    .strokeBorder(Color.friendsAccentFill.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
                .padding(6)
                .contentShape(Rectangle())
        }
        .buttonStyle(StickerPressStyle())
        .accessibilityLabel(Strings.Sticker.add)
    }

    private func cell(_ ref: StickerRef) -> some View {
        let sticker = made?.stickers.first { $0.id == ref.name }
        let phase = Double(abs(ref.name.hashValue % 7)) / 7
        return StickerCellView(sticker: ref)
            .aspectRatio(1, contentMode: .fit).padding(6)
            .opacity(dragging != nil && dragging == sticker ? 0.3 : 1)
            .rotationEffect(.degrees(editing && !reduceMotion ? (wobble ? 2 : -2) : 0))
            .animation(editing ? .easeInOut(duration: 0.13 + phase * 0.04).repeatForever(autoreverses: true) : .default, value: wobble)
            .overlay(alignment: .topLeading) {
                if editing, let sticker, (made?.stickers.count ?? 0) > 1 {
                    Button { removing = sticker } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.black)
                            .frame(width: 24, height: 24).background(Color.white, in: Circle()).shadow(color: .black.opacity(0.25), radius: 3)
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain).offset(x: -10, y: -10)
                    .accessibilityLabel(Strings.Sticker.delete)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                if editing, let sticker { chosen = sticker; return }
                guard let send, !gone else { return }
                gone = true
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                send(ref)
                close()
            }
            .contextMenu {
                if !editing, sticker != nil {
                    let favorite = library.isFavorite(ref)
                    Button { toggleFavorite(ref) } label: { Label(favorite ? Strings.Sticker.unfavorite : Strings.Sticker.favorite, systemImage: favorite ? "star.slash" : "star") }
                }
            }
            .onDrag {
                if editing, let sticker { dragging = sticker }
                return NSItemProvider(object: ref.name as NSString)
            }
            .onDrop(of: [.text], delegate: StickerDrop(target: sticker, editing: editing, made: $made, dragging: $dragging) { moved, position in
                move(moved, to: position)
            })
            .accessibilityLabel(Strings.Sticker.named(ref.emoji))
            .accessibilityAddTraits(.isButton)
    }

    @ViewBuilder private var bottomButton: some View {
        // One's own set in the panel needs no button here: it is edited, and taken out in «Стикеры». Another person's
        // import is added like any set.
        if let made, !editing, !(made.mine && made.added && !made.archived) {
            let adding = !made.added || made.archived
            Group {
                if adding {
                    StickerPrimaryButton(title: Strings.Sticker.addCount(made.stickers.count),
                                         symbol: "plus", busy: busy) { toggleAdded(made) }
                } else {
                    StickerSecondaryButton(title: Strings.Sticker.removeMine, destructive: true) { toggleAdded(made) }.disabled(busy)
                }
            }
            .padding(.horizontal, StickerStyle.gutter).padding(.top, 10).padding(.bottom, 8)
            .background(LinearGradient(colors: [background.opacity(0), background, background], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
        }
    }

    private func menu(_ made: MadeStickerSet) -> some View {
        Menu {
            // An imported set has no link of its own: only its original's.
            if made.imported {
                if let original = made.source?.link {
                    Link(destination: original) { Label(Strings.Sticker.openOriginal, systemImage: "arrow.up.right.square") }
                }
            } else {
                ShareLink(item: made.link) { Label(Strings.Chat.linkShare, systemImage: "square.and.arrow.up") }
                Button {
                    UIPasteboard.general.url = made.link
                    copied = true
                } label: { Label(copied ? Strings.Common.linkCopied : Strings.Common.copyLink, systemImage: "link") }
            }
            if mine {
                Button { newTitle = made.title; renaming = true } label: { Label(Strings.ChatSearch.rename, systemImage: "pencil") }
                Button(role: .destructive) { confirmDelete = true } label: { Label(Strings.Sticker.deleteSet, systemImage: "trash") }
            } else {
                Button(role: .destructive) { reporting = true } label: { Label(Strings.Chat.report, systemImage: "exclamationmark.bubble") }
            }
        } label: { Image(systemName: "ellipsis").font(.body.weight(.semibold)) }.accessibilityLabel(Strings.Chat.more)
    }

    // MARK: Actions

    private func setEditing(_ on: Bool) {
        UISelectionFeedbackGenerator().selectionChanged()
        editing = on
        wobble = false
        dragging = nil
        // A drag whose drop the system lost still moved the grid: the order on screen is sent before editing ends.
        if !on { saveOrder() }
        // With Reduce Motion the stickers stay still; the «×» says enough.
        if on, !reduceMotion { DispatchQueue.main.async { wobble = true } }
    }

    private func load() async {
        guard case .made(let name) = source else { return }
        made = library.known(name)
        do { made = try await library.set(named: name) }
        catch {
            guard made == nil else { return }
            // Only the server's own «no such set» says it is gone.
            if case .server(404, _, _)? = error as? ChatError { missing = true } else { unread = (error as? ChatError)?.message ?? Strings.Common.tryAgain }
        }
    }

    /// One after another, none dropped: a second sticker moved while the first was being saved went back by itself.
    private func run(_ work: @escaping () async throws -> Void) {
        let before = changes
        waiting += 1; busy = true
        changes = Task {
            await before?.value
            do { try await work() } catch { problem = (error as? ChatError)?.message ?? Strings.Common.tryAgain }
            waiting -= 1
            busy = waiting > 0
        }
    }

    private func toggleAdded(_ set: MadeStickerSet) {
        let adding = !set.added || set.archived
        run {
            if adding {
                made = try await library.add(set.set)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } else {
                try await library.remove(set.set)
                made?.added = false; made?.archived = false
            }
        }
    }

    private func addSticker(to set: String) {
        guard let top = StoryPresenter.top() else { return }
        StickerMaker.start(from: top, library: library, set: set, send: send)
    }

    private func toggleFavorite(_ ref: StickerRef) {
        let on = !library.isFavorite(ref)
        run { try await library.favorite(ref, on) }
    }

    private func report(_ reason: String) {
        guard let made else { return }
        run {
            try await library.report(made.set, reason: reason)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }

    private func rename() {
        guard let made else { return }
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != made.title else { return }
        run { self.made = try await library.edit(made.set, title: title) }
    }

    private func deleteSet() {
        guard let made else { return }
        run {
            try await library.delete(made.set)
            close()
        }
    }

    private func saveEmoji(_ sticker: MadeSticker) {
        guard let emoji = StickerEmoji.parse(emojiText) else { problem = Strings.Sticker.emojiNeeded; return }
        run { made = try await library.editSticker(sticker.id, emoji: emoji) }
    }

    private func setCover(_ sticker: MadeSticker) {
        guard let made else { return }
        run { self.made = try await library.edit(made.set, cover: sticker.id) }
    }

    private func deleteSticker(_ sticker: MadeSticker) {
        run { made = try await library.deleteSticker(sticker.id) }
    }

    private func move(_ sticker: MadeSticker, to position: Int) {
        run { made = try await library.editSticker(sticker.id, position: position) }
    }

    /// The order on screen, sticker by sticker, where the server's differs.
    private func saveOrder() {
        guard case .made(let name) = source, let shown = made?.stickers.map(\.id), let server = library.known(name)?.stickers.map(\.id),
              shown != server, Set(shown) == Set(server) else { return }
        run {
            var current = server
            for (index, id) in shown.enumerated() where current[index] != id {
                made = try await library.editSticker(id, position: index)
                current = made?.stickers.map(\.id) ?? current
            }
        }
    }
}

/// Dragging a sticker of one's own set: the grid follows the finger; on drop the server is told the new place.
private struct StickerDrop: DropDelegate {
    let target: MadeSticker?
    let editing: Bool
    @Binding var made: MadeStickerSet?
    @Binding var dragging: MadeSticker?
    let moved: (MadeSticker, Int) -> Void

    func validateDrop(info: DropInfo) -> Bool { editing && dragging != nil }

    func dropEntered(info: DropInfo) {
        guard editing, let dragging, let target, dragging != target, var set = made,
              let from = set.stickers.firstIndex(of: dragging), let to = set.stickers.firstIndex(of: target) else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            set.stickers.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
            made = set
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func dropExited(info: DropInfo) {}

    func performDrop(info: DropInfo) -> Bool {
        defer { dragging = nil }
        guard let dragging, let position = made?.stickers.firstIndex(of: dragging) else { return false }
        moved(dragging, position)
        return true
    }
}

/// A sticker in SwiftUI: the same view as in chats, played while on screen.
struct StickerCellView: UIViewRepresentable {
    let sticker: StickerRef
    func makeUIView(context: Context) -> StickerView {
        let view = StickerView()
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        return view
    }
    func updateUIView(_ view: StickerView, context: Context) { view.show(sticker) }
}

@MainActor enum StickerSheets {
    /// The library of the signed-in chat.
    static var library: StickerLibraryStore? { ChatRuntime.shared.session?.store.stickerLibrary }

    /// The set of a sticker: the app's own, or one people made. A sticker of a set this app version does not carry
    /// and that is not a made one gets a notice instead.
    static func source(of sticker: StickerRef) -> StickerSetSource? {
        if let set = StickerCatalog.sets.first(where: { $0.set == sticker.set }) { return .carried(set) }
        return StickerCatalog.isCarriedSet(sticker.set) ? nil : .made(sticker.set)
    }

    static func sheet(_ source: StickerSetSource, library: StickerLibraryStore, dark: Bool?, send: ((StickerRef) -> Void)?) -> UIViewController {
        weak var host: UIViewController?
        let view = StickerSetSheetView(source: source, library: library, send: send) { host?.dismiss(animated: true) }
        let controller = UIHostingController(rootView: view)
        host = controller
        if let dark { controller.overrideUserInterfaceStyle = dark ? .dark : .light }
        controller.view.backgroundColor = .appBackground
        controller.modalPresentationStyle = .pageSheet
        if let sheet = controller.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 28
        }
        return controller
    }
}
