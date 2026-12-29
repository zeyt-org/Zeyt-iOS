import FileProvider
import QuickLook
import QuickLookThumbnailing
import SwiftUI
import UIKit

/// «Две версии» through the extension (`twoVersions`, `keepVersion`), the sides placed in «Файлы» by their items.
@MainActor final class FilesTwoSystem: FilesTwoBackend {
    func twoVersions() async -> [FilesTwoPair]? {
        let data: Data? = await FilesConnection.shared.ask(nil, within: FilesConnection.reading) { proxy, done in proxy.twoVersions(reply: done) }
        guard let found = data.flatMap({ try? JSONDecoder().decode([FilesTwoVersions].self, from: $0) }) else { return nil }
        let manager = NSFileProviderManager(for: FilesShared.domain)
        let base = await FilesConnection.shared.root()?.standardizedFileURL.path
        func side(_ side: FilesVersionSide) async -> FilesTwoSide {
            var entry: String?
            if let manager, let base, let url = try? await manager.getUserVisibleURL(for: NSFileProviderItemIdentifier(side.item)) {
                let path = url.standardizedFileURL.path
                if path.hasPrefix(base + "/") { entry = String(path.dropFirst(base.count + 1)) }
            }
            return FilesTwoSide(item: side.item, name: side.name, size: side.size, at: side.at, account: side.account, mine: side.mine, entry: entry)
        }
        var pairs: [FilesTwoPair] = []
        for pair in found.prefix(200) {
            pairs.append(FilesTwoPair(original: await side(pair.original), copy: await side(pair.copy), since: pair.since))
        }
        return pairs
    }

    func keepVersion(copy: String, keep: String) async -> FilesTwoReply {
        let answer: Int = await FilesConnection.shared.change(FilesDocAnswer.failed) { proxy, done in proxy.keepVersion(copy: copy, keep: keep, reply: done) }
        switch answer {
        case FilesDocAnswer.done: return .done
        case FilesDocAnswer.refused: return .refused
        case FilesDocAnswer.notYours: return .gone
        default: return .offline
        }
    }
}

// MARK: - «Требует внимания»

/// One card a pair — the warning's mark, «Две версии «Имя»», who changed it, «Сравнить» and a quiet «Позже» — or one for
/// all when there are more than three, whose «Посмотреть» lists them.
struct FilesTwoCards: View {
    @ObservedObject var model: FilesPresentation

    var body: some View {
        let two = model.two, shown = two.shown
        Group {
            if shown.count > 3 {
                card(Strings.Files.twoMany(shown.count), nil) {
                    Button(Strings.Files.twoView) { model.twoListing = true }.filesButton().font(.subheadline.weight(.medium))
                }
            } else {
                ForEach(shown) { pair in
                    card(two.title(pair), two.note(pair)) {
                        // Side by side while they fit, one under the other on the largest text: a word is never split.
                        FilesTwoButtons {
                            Button(Strings.Files.twoCompare) { model.twoComparing = pair }.filesButton().font(.subheadline.weight(.medium))
                            // The 44 pt inside the label: a frame around a borderless button does not grow what is touched.
                            Button { withAnimation { two.hide(pair) } } label: { Text(Strings.Files.twoLater).frame(minHeight: 44).contentShape(Rectangle()) }
                                .buttonStyle(.borderless).font(.subheadline.weight(.medium)).foregroundStyle(FilesLook.muted)
                                .frame(minHeight: 44).padding(.horizontal, 8)
                        }
                    }
                }
            }
        }
    }

    /// A decision: the orange mark, the title in the text's colour, the sentence under it.
    private func card<Actions: View>(_ title: String, _ note: String?, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            FilesStateMark(state: "attention", side: 16).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(FilesLook.text).fixedSize(horizontal: false, vertical: true)
                if let note { FilesWholeWords(text: note) }
                actions().padding(.top, 4)
            }
        }
        .padding(.vertical, 4)
    }
}

/// More than three pairs: their list, each row opens its comparison.
struct FilesTwoList: View {
    @ObservedObject var model: FilesPresentation
    @Environment(\.dismiss) private var dismiss
    @State private var comparing: FilesTwoPair?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.two.shown) { pair in
                        Button { comparing = pair } label: {
                            HStack(spacing: 12) {
                                FilesLook.image("type-" + FilesEntryKind(name: pair.original.name).rawValue).resizable().scaledToFit()
                                    .frame(width: 28, height: 28).foregroundStyle(FilesLook.text).accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(pair.original.name).foregroundStyle(FilesLook.text).lineLimit(1).truncationMode(.middle)
                                    Text(model.two.note(pair)).font(.footnote).foregroundStyle(FilesLook.muted).lineLimit(2)
                                }
                                Spacer(minLength: 4)
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(FilesLook.muted.opacity(0.6))
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listRowBackground(FilesLook.surface)
            }
            .scrollContentBackground(.hidden)
            .background(FilesLook.background.ignoresSafeArea())
            .navigationTitle(Strings.Files.twoMany(model.two.shown.count))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(Strings.Common.done) { dismiss() } } }
        }
        .sheet(item: $comparing) { pair in FilesTwoSheet(model: model, pair: pair) }
        .onChange(of: model.two.shown.isEmpty) { empty in if empty { dismiss() } }
    }
}

// MARK: - The comparison

/// «Какую версию оставить?» on the system's large sheet: the two versions one under the other, older first, each with
/// «Оставить эту»; «Оставить обе» below. Choosing keeps the file the same file — chat cards, links and Docs stay. One who
/// only looks at a shared folder compares and is told who may choose.
struct FilesTwoSheet: View {
    @ObservedObject var model: FilesPresentation
    let pair: FilesTwoPair
    @Environment(\.dismiss) private var dismiss
    @State private var busy: String?
    /// The choice that did not go through: its button says «Повторить».
    @State private var failedChoice: String?
    @State private var looking: URL?
    /// A choice was made on this sheet: the pair going away is its answer, not another device's.
    @State private var choosing = false
    /// On the accessibility sizes a 160 pt preview takes half the screen and pushes the choice down: the kind's icon,
    /// 40 pt, beside who made it instead (the designer, 05.12).
    @Environment(\.dynamicTypeSize) private var typeSize

    private var two: FilesTwoStore { model.two }

    var body: some View {
        let choose = two.canChoose(pair)
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        FilesText(Strings.Files.twoQuestion).font(.title3.weight(.semibold)).foregroundStyle(FilesLook.text)
                            .accessibilityAddTraits(.isHeader)
                        FilesWholeWords(text: Strings.Files.twoQuestionNote)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
                }
                ForEach(two.sides(pair), id: \.item) { side in
                    Section { card(side, choose) }.listRowBackground(FilesLook.surface)
                }
                Section {
                    if choose {
                        Button { pick(nil) } label: {
                            HStack {
                                Spacer()
                                if busy == "both" { FilesRing(side: 18) }
                                Text(failedChoice == "both" ? Strings.Common.retry : Strings.Files.twoKeepBoth).font(.body.weight(.medium)).multilineTextAlignment(.center)
                                Spacer()
                            }
                        }
                        .foregroundStyle(FilesLook.text).disabled(busy != nil).listRowBackground(FilesLook.surface)
                    }
                } footer: {
                    if !choose {
                        FilesText(Strings.Files.twoViewOnly).accessibilityLabel(Strings.Files.twoViewOnly)
                    } else if failedChoice != nil {
                        FilesText(Strings.Files.twoFailed).accessibilityLabel(Strings.Files.twoFailed)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(FilesLook.background.ignoresSafeArea())
            .navigationTitle(two.title(pair))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.tint(.primary)
                        .accessibilityLabel(Strings.Common.cancel).disabled(busy != nil)
                }
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(busy != nil)
        .quickLookPreview($looking)
        // Decided on another device while the sheet was open: it closes and says so.
        .onChange(of: two.pairs.contains { $0.id == pair.id }) { alive in
            if !alive, !choosing { two.tellGone(); dismiss() }
        }
    }

    /// A version: its look, who made it, when and how large, «Открыть» and «Оставить эту». One element to VoiceOver
    /// with the two as its actions.
    private func card(_ side: FilesTwoSide, _ choose: Bool) -> some View {
        let line = [side.at > 0 ? FilesPresentation.date(Date(timeIntervalSince1970: TimeInterval(side.at))) : nil,
                    side.size.map { FilesPresentation.bytes(Int64($0)) }].compactMap { $0 }.joined(separator: " · ")
        let source = two.source(side, pair)
        let who = VStack(alignment: .leading, spacing: 2) {
            Text(source).font(.subheadline.weight(.semibold)).foregroundStyle(FilesLook.text)
            Text(line).font(.footnote).foregroundStyle(FilesLook.muted)
        }
        return VStack(alignment: .leading, spacing: 10) {
            if typeSize.isAccessibilitySize {
                HStack(alignment: .top, spacing: 12) {
                    FilesLook.image("type-" + FilesEntryKind(name: side.name).rawValue).resizable().scaledToFit()
                        .frame(width: 40, height: 40).foregroundStyle(FilesLook.text).accessibilityHidden(true)
                    who
                }
            } else {
                FilesTwoPreview(model: model, side: side)
                who
            }
            FilesTwoButtons {
                if choose {
                    Button { pick(side) } label: {
                        HStack(spacing: 6) {
                            if busy == side.item { FilesRing(side: 16) }
                            Text(failedChoice == side.item ? Strings.Common.retry : Strings.Files.twoKeepThis)
                        }
                        // The accessibility sizes: the card's whole width, and a rounded rectangle — a capsule of two lines
                        // looks broken.
                        .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil)
                    }
                    .rowButton(shape: typeSize.isAccessibilitySize ? .roundedRectangle(radius: 14) : .capsule)
                    .font(.subheadline.weight(.medium)).disabled(busy != nil)
                }
                if side.entry != nil {
                    Button { open(side) } label: { Text(Strings.Common.open).frame(minHeight: 44).contentShape(Rectangle()) }
                        .buttonStyle(.borderless).font(.subheadline.weight(.medium)).foregroundStyle(FilesLook.muted).frame(minHeight: 44)
                }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([source, line].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAction(named: Strings.Common.open) { open(side) }
        .modifier(KeepAction(enabled: choose, title: Strings.Files.twoKeepThis) { pick(side) })
    }

    private struct KeepAction: ViewModifier {
        let enabled: Bool
        let title: String
        let action: () -> Void
        func body(content: Content) -> some View {
            if enabled { content.accessibilityAction(named: title, action) } else { content }
        }
    }

    /// The system's preview, without choosing.
    private func open(_ side: FilesTwoSide) {
        guard let id = side.entry, let entry = model.store.entry(id) else { return }
        Task { if let url = await model.store.open(entry) { looking = url } }
    }

    private func pick(_ side: FilesTwoSide?) {
        guard busy == nil else { return }
        let key = side?.item ?? "both"
        busy = key; failedChoice = nil; choosing = true
        Task {
            let answer = await two.keep(pair, side)
            busy = nil
            switch answer {
            case .done, .unanswered: dismiss()
            case .gone: two.tellGone(); dismiss()
            case .failed, .viewOnly: failedChoice = key; choosing = false
            }
        }
    }
}

/// A version's look on the surface, 160 pt high: a picture's or a PDF's first page, else its kind's icon.
struct FilesTwoPreview: View {
    @ObservedObject var model: FilesPresentation
    let side: FilesTwoSide
    @State private var image: UIImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(FilesLook.background)
            if let image {
                Image(uiImage: image).resizable().scaledToFit().padding(8)
            } else {
                FilesLook.image("type-" + FilesEntryKind(name: side.name).rawValue).resizable().scaledToFit()
                    .frame(width: 56, height: 56).foregroundStyle(FilesLook.text)
            }
        }
        .frame(maxWidth: .infinity).frame(height: 160)
        .accessibilityHidden(true)
        .task(id: side.item) {
            // Only what is here already: the comparison does not download two files to draw them.
            guard !model.store.preview, let id = side.entry, let entry = model.store.entry(id), entry.downloaded,
                  let url = model.url(entry) else { return }
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 320, height: 150), scale: scale, representationTypes: .thumbnail)
            if let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { image = made.uiImage }
        }
    }
}

/// A row of buttons that never breaks a word: side by side while they fit, else one under the other.
struct FilesTwoButtons<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { content().fixedSize() }
            VStack(alignment: .leading, spacing: 8) { content().fixedSize(horizontal: false, vertical: true) }
        }
    }
}
