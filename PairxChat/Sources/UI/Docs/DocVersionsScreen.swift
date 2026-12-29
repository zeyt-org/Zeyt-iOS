import SwiftUI
import UIKit

/// «Прежние версии» on the iPhone: the chosen version from edge to edge, read only, in the editor's
/// own view; under it a sheet with the versions by day, named ones on top, «Показать изменения» and, for a version that
/// is not the current one, «Восстановить эту версию», «Сохранить копию», «Назвать версию». The logic is Core's
/// DocVersions, shared with the Mac (DocVersionsPanel); the account's versions are DocNetVersions, the demonstration's
/// DocDemoVersions.
struct DocVersionsScreen: View {
    /// The app's theme here: the list's sheet takes it (UIKit presents it with the system's).
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var versions: DocVersions
    /// The document's name and whether this person may change it (the role «Просмотр» only looks).
    let name: String
    let edits: Bool
    /// Some older versions did not move with the document: the folder that had no room; nil — all moved.
    var leftOut: String? = nil
    /// «Сохранить копию»: the screen makes the copy of the chosen version named so (nil: not offered).
    var copy: ((DocVersions, String) -> Void)?
    /// The document's pictures, as the editor fetches them (its store's `picture`): a version shows them too.
    var picture: ((DocImageRef) async -> Data?)? = nil
    /// The version became the document (`restore`): the editor takes it and the screen closes.
    let restored: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var list = false
    @State private var restoring = false
    @State private var naming = false
    @State private var newName = ""
    @State private var copyFailed = false
    @State private var detent: PresentationDetent = .fraction(0.4)
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(versions.selectedItem.map(title) ?? Strings.DocsVersions.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    // The open version's day and time and, for a version from a snapshot, whose word its text is: always in sight, under the date.
                    ToolbarItem(placement: .principal) {
                        VStack(spacing: 1) {
                            Text(versions.selectedItem.map(title) ?? Strings.DocsVersions.title).font(.headline)
                                .foregroundStyle(Color(uiColor: .pairxText))
                            if let author = versions.selectedItem?.snapshotAuthor {
                                Text(Strings.DocsVersions.snapshotAuthor(author)).font(.caption).foregroundStyle(Color(uiColor: .pairxMuted))
                            }
                        }
                        .lineLimit(1)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                    }
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: { Image(systemName: "chevron.backward") }.accessibilityLabel(Strings.Common.back)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { list = true } label: { Image(systemName: "clock.arrow.circlepath") }
                            .accessibilityLabel(Strings.DocsVersions.title)
                    }
                }
                .background(Color(uiColor: .appBackground).ignoresSafeArea())
        }
        // The list comes up once the screen is there (a sheet asked for while the cover still slides in is lost).
        .onAppear {
            // At the accessibility sizes the list opens whole: a part of the screen holds only the switch.
            if typeSize.isAccessibilitySize { detent = .large }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { list = true }
        }
        .sheet(isPresented: $list) {
            DocVersionsList(versions: versions, edits: edits, leftOut: leftOut, copyOffered: copy != nil,
                            restore: { restoring = true }, copy: copyVersion,
                            name: { newName = versions.selectedItem?.name ?? ""; naming = true })
                .preferredColorScheme(scheme)
                .presentationDetents([.fraction(0.4), .large], selection: $detent)
                .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.4)))
                .presentationDragIndicator(.visible)
                .interactiveDismissDisabled(false)
                .confirmationDialog(Strings.DocsVersions.restoreTitle, isPresented: $restoring, titleVisibility: .visible) {
                    Button(Strings.DocsVersions.restoreConfirm) { restore() }
                    Button(Strings.Common.cancel, role: .cancel) {}
                } message: {
                    if let item = versions.selectedItem { Text(Self.restoreNote(item)) }
                }
                .alert(versions.selectedItem?.name == nil ? Strings.DocsVersions.name : Strings.DocsVersions.rename, isPresented: $naming) {
                    TextField(Strings.DocsVersions.namePlaceholder, text: $newName)
                    Button(Strings.DocsVersions.saveName) { try? versions.name(newName) }
                        .disabled(DocVersions.cleanName(newName) == nil)
                    Button(Strings.Common.cancel, role: .cancel) {}
                }
                .alert(Strings.DocsVersions.failed, isPresented: $copyFailed) { Button(Strings.Common.ok, role: .cancel) {} }
        }
    }

    @ViewBuilder private var content: some View {
        if let reading = versions.reading {
            DocVersionText(reading: reading, changes: versions.changes, picture: picture, key: (versions.selected ?? "") + (versions.showChanges ? "+" : ""))
                .ignoresSafeArea(.container, edges: .bottom)
        } else if versions.failed {
            DocStateView(symbol: "clock.badge.exclamationmark", title: Strings.DocsVersions.failed, message: "",
                         button: (Strings.Docs.retry, { versions.reload() }))
        } else {
            // A version whose snapshot is still on its way (DocNetVersions downloads it once): the editor's skeleton.
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The open version's day and time in the bar («2 дек., 14:20»), «Текущая версия» for the document as it is.
    private func title(_ item: DocVersionItem) -> String {
        if item.isCurrent { return Strings.DocsVersions.current }
        let f = DateFormatter()
        f.locale = AppLanguage.locale
        let thisYear = Calendar.current.isDate(item.at, equalTo: Date(), toGranularity: .year)
        f.setLocalizedDateFormatFromTemplate(thisYear ? "dMMMjmm" : "dMMMyjmm")
        return f.string(from: item.at)
    }

    /// The confirmation names what will happen and, for a version from a snapshot, whose word it is.
    static func restoreNote(_ item: DocVersionItem) -> String {
        let note = DocVersions.restoreNote(item)
        guard let author = item.snapshotAuthor else { return note }
        return note + "\n" + Strings.DocsVersions.snapshotAuthor(author)
    }

    private func restore() {
        do { try versions.restore() } catch { copyFailed = true; return }
        list = false
        restored()
        dismiss()
    }

    private func copyVersion() {
        guard let item = versions.selectedItem, let copy else { copyFailed = true; return }
        let day = DocVersions.copyDay(item)
        list = false
        copy(versions, Strings.DocsVersions.copyTitle(name, day))
    }
}

/// The sheet's list: «Показать изменения», the versions by day, the chosen one's actions.
private struct DocVersionsList: View {
    @ObservedObject var versions: DocVersions
    let edits: Bool
    var leftOut: String?
    let copyOffered: Bool
    let restore: () -> Void
    let copy: () -> Void
    let name: () -> Void

    /// The grey notes without an action: the versions a move left behind, above how long versions stay.
    private var notes: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let leftOut { Text(Strings.DocsMove.versionsLeftOut(leftOut)) }
            Text(Strings.DocsVersions.retention)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(Strings.DocsVersions.showChanges, isOn: $versions.showChanges)
                }
                if versions.items.count <= 1 {
                    Section { notes.font(.footnote).foregroundStyle(Color(uiColor: .pairxMuted)) }
                }
                ForEach(versions.sections()) { section in
                    Section(section.title) {
                        ForEach(section.items) { item in row(item) }
                    }
                }
                if versions.items.count > 1 {
                    Section { } footer: { notes }
                }
            }
            .listStyle(.insetGrouped)
            .modifier(TightTop())
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .appBackground))
            .navigationTitle(Strings.DocsVersions.title)
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private func row(_ item: DocVersionItem) -> some View {
        let chosen = versions.selected == item.id
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    if let title = item.name { Text(title).font(.body.weight(.semibold)) }
                    Text(DocVersions.label(item))
                        .font(item.name == nil ? .body.weight(item.isCurrent ? .semibold : .regular) : .subheadline)
                        .foregroundStyle(Color(uiColor: item.name == nil ? .pairxText : .pairxMuted))
                    if let author = item.snapshotAuthor {
                        Text(Strings.DocsVersions.snapshotAuthor(author)).font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted))
                    }
                }
                Spacer(minLength: 8)
                if chosen { Image(systemName: "checkmark").foregroundStyle(Color(uiColor: .pairxAccent)).accessibilityHidden(true) }
            }
            // The current version has nothing to restore: its row only shows it.
            if chosen, !item.isCurrent, edits {
                HStack(spacing: 10) {
                    Button(Strings.DocsVersions.restore, action: restore)
                        .buttonStyle(.borderedProminent).tint(Color(uiColor: .pairxAccentFill))
                        .foregroundStyle(Color(uiColor: .pairxOnAccentFill))
                    Menu {
                        if copyOffered { Button(Strings.DocsVersions.saveCopy, action: copy) }
                        Button(item.name == nil ? Strings.DocsVersions.name : Strings.DocsVersions.rename, action: name)
                        if item.name != nil { Button(Strings.DocsVersions.unname) { try? versions.name(nil) } }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44).foregroundStyle(Color(uiColor: .pairxText))
                    }
                    .accessibilityLabel(Strings.Docs.more)
                }
                .padding(.top, 4)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { versions.selected = item.id }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(chosen ? [.isSelected, .isButton] : .isButton)
        .accessibilityAction(named: Strings.DocsVersions.restore) { if !item.isCurrent, edits { versions.selected = item.id; restore() } }
    }
}

/// No empty band between the sheet's title and the switch (iOS 17's content margins; iOS 16 keeps the system's).
private struct TightTop: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) { content.contentMargins(.top, 4, for: .scrollContent) } else { content }
    }
}

/// The chosen version in the editor's own view, read only: its runs as a model of their own (headings, lists, numbers,
/// quotes styled as in the document), and with «Показать изменения» the deleted text put back in place, struck through
/// in its author's colour, and the added text on a wash of its author's colour — no underline, which reads as a link. Inline marks are kept as the version has them.
private struct DocVersionText: UIViewRepresentable {
    let reading: DocVersionReading
    let changes: [DocRedlinePiece]
    /// The open document's pictures: the version's store is a stand-in with no network of its own.
    let picture: ((DocImageRef) async -> Data?)?
    /// Which version and whether its changes show: a new one builds the view anew.
    let key: String

    func makeUIView(context: Context) -> UIView { UIView() }

    func updateUIView(_ host: UIView, context: Context) {
        guard context.coordinator.key != key else { return }
        context.coordinator.key = key
        host.subviews.forEach { $0.removeFromSuperview() }
        let (model, marks) = Self.model(reading, changes: changes)
        let store = DocEditorStore(request: DocOpenRequest(volume: "version", node: "", docId: "", name: "", role: .view, preview: true),
                                   model: model)
        store.versionMarks = marks
        store.showsCursors = false
        let editor = DocEditorView(store: store)
        if let picture { editor.attachments.loadBlob = picture }
        editor.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(editor)
        NSLayoutConstraint.activate([
            editor.leadingAnchor.constraint(equalTo: host.leadingAnchor), editor.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            editor.topAnchor.constraint(equalTo: host.topAnchor), editor.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        context.coordinator.store = store
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var key: String?; var store: DocEditorStore? }

    /// The version as a model to show, and where its changes lie in it.
    static func model(_ reading: DocVersionReading, changes: [DocRedlinePiece]) -> (DocTextModel, [DocVersionMark]) {
        let runs = reading.runs()
        let model = DocTextStub(runs: runs)
        // The version's pictures: the stand-in knows only the text, so each picture its runs name comes from the version.
        for run in runs {
            if case .image(let id)? = run.attrs.object, let image = reading.image(id: id) { model.seedImage(id: id, image: image.image) }
        }
        var marks: [DocVersionMark] = []
        var at = 0
        for piece in changes {
            let text = piece.text.replacingOccurrences(of: "\u{FFFC}", with: "")
            let length = (piece.text as NSString).length
            let seed = piece.author?.seed
            switch piece.mark {
            case .kept:
                at += length
            case .inserted:
                marks.append(DocVersionMark(range: NSRange(location: at, length: length), kind: .inserted, seed: seed))
                at += length
            case .deleted:
                let inserted = (text as NSString).length
                guard inserted > 0, (try? model.replace(from: UInt32(at), to: UInt32(at), text: text)) != nil else { continue }
                marks.append(DocVersionMark(range: NSRange(location: at, length: inserted), kind: .deleted, seed: seed))
                at += inserted
            }
        }
        _ = model.takeChanges()
        return (model, marks)
    }
}

/// A change of a version drawn over the editor's styles (DocEditorView.markVersionChanges).
struct DocVersionMark: Equatable {
    enum Kind: Equatable { case inserted, deleted }
    var range: NSRange
    var kind: Kind
    /// The author's avatar seed; nil — unknown (a newcomer's history), drawn in a neutral colour.
    var seed: Int?
}

extension DocEditorView {
    /// «Показать изменения»: added text on a wash of its author's colour, deleted text struck through in it.
    func markVersionChanges(_ range: NSRange) {
        for mark in store.versionMarks {
            let r = NSIntersectionRange(mark.range, NSRange(location: 0, length: storage.length))
            guard r.length > 0, NSIntersectionRange(r, range).length > 0 || range.length == 0 else { continue }
            let tone = mark.seed.map { UIAvatarView.tone(forSeed: $0) }
            switch mark.kind {
            case .inserted:
                // The author's ink as a wash: seen in both themes, never mistaken for a link (no underline).
                storage.addAttribute(.backgroundColor, value: (tone?.ink ?? UIColor.pairxMuted).withAlphaComponent(textView.traitCollection.userInterfaceStyle == .dark ? 0.4 : 0.3), range: r)
            case .deleted:
                storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue,
                                       .strikethroughColor: tone?.ink ?? UIColor.pairxMuted,
                                       .foregroundColor: tone?.ink ?? UIColor.pairxMuted], range: r)
            }
        }
    }
}
