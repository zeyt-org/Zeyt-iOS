import PhotosUI
import QuickLook
import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

/// The pieces the screens of «Файлы» share.
enum FilesLook {
    static var surface: Color { Color(uiColor: .pairxSurface) }
    static var muted: Color { Color(uiColor: .pairxMuted) }
    static var text: Color { Color(uiColor: .pairxText) }
    static var background: Color { Color(uiColor: .appBackground) }
    static var line: Color { Color(uiColor: UIColor { PairxChatPalette.resolved(dark: $0.userInterfaceStyle == .dark).line }) }
    /// The one green of «Файлы»: «Все изменения сохранены».
    static var good: Color { Color(uiColor: UIColor { PairxChatPalette.resolved(dark: $0.userInterfaceStyle == .dark).good }) }

    /// The one colour a state may have: «Нужно решение», the system's orange on the phones.
    static var warn: Color { Color(uiColor: .systemOrange) }

    /// The kind of a file, as the icons of «Файлы» name them (`type-<kind>`), by the table of.
    static func kind(_ entry: FilesEntry) -> String { FilesEntryKind(entry).rawValue }
    /// The icon of `name` (`type-pdf`, `state-cloud`) from the set, as a template in the text's tone; nil until it is there.
    static func icon(_ name: String) -> Image? { UIImage(named: name).map { Image(uiImage: $0.withRenderingMode(.alwaysTemplate)) } }
    /// An icon the set has: the template image of the catalog.
    static func image(_ name: String) -> Image { Image(name).renderingMode(.template) }
}

/// The file's picture: the kind's own silhouette, 32 pt, no plate; a thumbnail made on this iPhone when the
/// content is here, with soft corners and a hairline. Nothing is downloaded for a thumbnail.
struct FilesIcon: View {
    let entry: FilesEntry
    var url: URL?
    var side: CGFloat = 32
    @State private var thumbnail: UIImage?
    @Environment(\.displayScale) private var scale

    var body: some View {
        Group {
            if let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFill().frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(FilesLook.line, lineWidth: 1))
            } else {
                FilesLook.image("type-" + FilesLook.kind(entry)).resizable().scaledToFit().foregroundStyle(FilesLook.text)
                    .frame(width: side, height: side)
            }
        }
        .accessibilityHidden(true)
        .task(id: "\(entry.id)|\(entry.downloaded)|\(entry.modified?.timeIntervalSince1970 ?? 0)") { await load() }
    }

    private func load() async {
        thumbnail = nil
        let kind = FilesLook.kind(entry)
        guard let url, entry.downloaded, kind == "image" || kind == "video" || kind == "pdf" else { return }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: scale, representationTypes: .thumbnail)
        thumbnail = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
    }
}

/// The state of a file as a mark of its own shape, 14 pt, at the start of the second line: never a colour
/// alone. A file saved and here has none.
struct FilesStateMark: View {
    let state: String
    /// 14 pt in a row's second line, 24 pt as the overview's state.
    var side: CGFloat = 14
    var body: some View {
        Group {
            if state == "saving" {
                // The arrow up in the ring, half its size, as the Mac's FilesSavingRing.
                ZStack {
                    FilesRing(side: side)
                    Image(systemName: "arrow.up").font(.system(size: side * 0.5, weight: .bold)).foregroundStyle(FilesLook.text)
                }
            } else {
                // «Нужно решение» is the one mark in a colour.
                FilesLook.image("state-" + state).resizable().scaledToFit()
                    .foregroundStyle(state == "attention" ? FilesLook.warn : FilesLook.muted)
            }
        }.frame(width: side, height: side).accessibilityHidden(true)
    }
}

/// A wait of unknown length in «Файлы»: a quarter arc going round slowly, 1,2 s a turn, not the system's
/// wheel; still with Reduce Motion. The ring of «Сохраняется» is the same arc with an arrow.
struct FilesRing: View {
    var side: CGFloat = 24
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var turning = false
    var body: some View {
        let line = max(1.5, side / 10.5)
        ZStack {
            Circle().stroke(FilesLook.text.opacity(0.22), lineWidth: line)
            Circle().trim(from: 0, to: 0.25).stroke(FilesLook.text, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(turning ? 270 : -90))
        }
        .padding(line / 2)
        .frame(width: side, height: side)
        .accessibilityHidden(true)
        .onAppear { if !still { withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { turning = true } } }
    }
}

/// A list's place while it is first read: the ring in the middle, said as «Загрузка» to VoiceOver.
struct FilesLoading: View {
    var height: CGFloat = 120
    var body: some View {
        FilesRing(side: 28).frame(maxWidth: .infinity, minHeight: height)
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
            .accessibilityElement().accessibilityLabel(Strings.Common.loading)
    }
}

/// One file or folder in a list: picture, the name in one line (the middle gives way, so the extension stays), and under
/// it the state's mark, size and date; the state is said in words to VoiceOver.
struct FilesRow: View {
    @ObservedObject var model: FilesPresentation
    let entry: FilesEntry
    var url: URL?
    /// The folder it is in, under the name (search results, recent files).
    var showFolder = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            FilesIcon(entry: entry, url: url)
            VStack(alignment: .leading, spacing: 2) {
                // Two lines at the largest sizes, so a long name stays recognisable («Заме…че.txt» was not).
                (typeSize.isAccessibilitySize ? FilesName(entry.shownName) : Text(entry.shownName)).font(.body).foregroundStyle(FilesLook.text).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    .truncationMode(.middle)
                // The state's mark beside the line's first line, not the middle of three.
                HStack(alignment: typeSize.isAccessibilitySize ? .firstTextBaseline : .center, spacing: 5) {
                    if let mark { FilesStateMark(state: mark) }
                    (typeSize.isAccessibilitySize ? FilesText(detail) : Text(detail)).font(.footnote).foregroundStyle(FilesLook.muted).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                }
            }
            Spacer(minLength: 4)
            if entry.isFolder { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(FilesLook.muted.opacity(0.6)) }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.shownName), \(spoken)")
    }

    private var detail: String {
        if entry.isFolder { return showFolder && !entry.folder.isEmpty ? entry.folder : model.stateText(entry) }
        var parts: [String] = []
        // The copy of «Две версии» says so first.
        if model.two.copies.contains(entry.id) { parts.append(Strings.Files.twoVersions) }
        if showFolder { parts.append(entry.folder.isEmpty ? Strings.Files.top : (entry.folder as NSString).lastPathComponent) }
        // A Zeyt document says what it is: its shortcut's size means nothing to a person.
        if entry.isZeytDoc { parts.append(Strings.Files.zeytDocument) } else if let size = entry.size { parts.append(FilesPresentation.bytes(size)) }
        if let modified = entry.modified { parts.append(FilesPresentation.date(modified)) }
        return parts.joined(separator: " · ")
    }
    /// The state's mark; nil for a file saved and here.
    private var mark: String? {
        // Both versions of a pair wait for a decision.
        if model.two.marked.contains(entry.id) { return "attention" }
        switch entry.state {
        case .cloud: return model.store.isKept(entry) ? "kept" : "cloud"
        case .saving: return "saving"
        case .onlyHere: return "waiting"
        case .checking: return "checking"
        case .decide: return "attention"
        case .saved: return model.store.isKept(entry) ? "kept" : nil
        case .folder: return model.store.kept.contains(entry.id) ? "kept" : nil
        }
    }
    private var spoken: String { entry.isFolder ? model.stateText(entry) : "\(detail), \(model.stateText(entry))" }
}

/// A short result for a few seconds (errors of an update never wipe what is shown): a glass capsule over the
/// bottom edge, left of «+», as Dropbox's and Google Drive's; after a deletion with «Вернуть», one tap to undo.
struct FilesBanner: ViewModifier {
    @ObservedObject var model: FilesPresentation
    /// «Сохраняется: …» belongs to the list's screen; over a sheet it only covers the sheet: a sheet
    /// shows the notices of what it did, the list behind it the saving, as the Files app and Dropbox do.
    var capsule = true
    @Environment(\.accessibilityReduceMotion) private var still
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottomLeading) {
            if let notice = model.two.notice {
                // After a choice of «Две версии»: which was kept, and «Вернуть» while it can be undone.
                HStack(spacing: 12) {
                    Text(notice.text).font(.subheadline.weight(.medium)).foregroundStyle(FilesLook.text)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    if let undo = notice.undo {
                        Button(Strings.Files.bringBack) { Task { await model.two.undo(undo) } }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(FilesLook.text).frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 8).frame(minHeight: 48)
                .modifier(FilesCapsule())
                .padding(.leading, 16).padding(.trailing, 92).padding(.bottom, 16)
                .transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .task(id: notice.id) {
                    UIAccessibility.post(notification: .announcement, argument: notice.text)
                    // A task cancelled (the view drawn anew) is not the end of the 4 s: only a full wait closes it.
                    guard (try? await Task.sleep(nanoseconds: 4_000_000_000)) != nil else { return }
                    if model.two.notice?.id == notice.id { withAnimation { model.two.clearNotice() } }
                }
            } else if let notice = model.shares.notice {
                // A shared folder's action said nothing on its own screen: failed, or no answer in time.
                let text = notice == .unanswered ? Strings.Files.unanswered : Strings.Files.actionFailed
                Text(text).font(.subheadline.weight(.medium)).foregroundStyle(FilesLook.text)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18).padding(.vertical, 8).frame(minHeight: 48)
                    .modifier(FilesCapsule())
                    .padding(.leading, 16).padding(.trailing, 92).padding(.bottom, 16)
                    .transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    .task(id: notice) {
                        UIAccessibility.post(notification: .announcement, argument: text)
                        guard (try? await Task.sleep(nanoseconds: 4_000_000_000)) != nil else { return }
                        withAnimation { model.shares.clearNotice() }
                    }
            } else if let notice = model.store.lastNotice {
                HStack(spacing: 12) {
                    // «Ответ не пришёл…» is long: it wraps, as the notice of «Две версии», instead of shrinking away.
                    Text(model.noticeText(notice)).font(.subheadline.weight(.medium)).foregroundStyle(FilesLook.text)
                        .lineLimit(notice == .unanswered ? 3 : 1).minimumScaleFactor(0.8)
                        .fixedSize(horizontal: false, vertical: notice == .unanswered)
                    if model.store.canUndo {
                        Button(Strings.Files.bringBack) { Task { await model.store.undoDelete() } }
                            .font(.subheadline.weight(.semibold)).foregroundStyle(FilesLook.text).frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 6).frame(minHeight: 48)
                .modifier(FilesCapsule())
                // Clear of «+» (56 pt and its margin) on the right.
                .padding(.leading, 16).padding(.trailing, 92).padding(.bottom, 16)
                // With Reduce Motion it only fades.
                .transition(still ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .task(id: notice) {
                    UIAccessibility.post(notification: .announcement, argument: model.noticeText(notice))
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    withAnimation { model.store.clearNotice() }
                }
            } else if capsule, let transfer = model.store.capsule, !model.lineInView {
                // While something goes up: «Сохраняется: 3 · 40 %», gone 2 s after the end.
                HStack(spacing: 10) {
                    FilesStateMark(state: "saving", side: 16)
                    Text(Self.words(transfer)).font(.subheadline.weight(.medium)).foregroundStyle(FilesLook.text)
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 18).padding(.vertical, 6).frame(minHeight: 48)
                .modifier(FilesCapsule())
                .padding(.leading, 16).padding(.trailing, 92).padding(.bottom, 16)
                .transition(.opacity)
                .accessibilityElement(children: .combine)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: model.store.lastNotice)
        .animation(.easeInOut(duration: 0.25), value: model.shares.notice)
        .animation(.easeInOut(duration: 0.25), value: model.two.notice)
        .animation(.easeInOut(duration: 0.2), value: model.store.capsule == nil)
    }

    static func words(_ transfer: FilesTransfer) -> String {
        let saving = Strings.Files.saving(transfer.files)
        guard let fraction = transfer.fraction else { return saving }
        return saving + " · " + fraction.formatted(.percent.precision(.fractionLength(0)).locale(AppLanguage.locale))
    }
}

/// Glass on iOS 26, the surface before it: it floats over the list.
struct FilesCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.glassEffect(.regular, in: Capsule()) }
        else { content.background(FilesLook.surface, in: Capsule()).shadow(color: .black.opacity(0.12), radius: 8, y: 2) }
    }
}

/// The «+» over the list: glass, at the bottom right, as the Files app's and Dropbox's.
/// What «＋» adds to a folder — photos, files, a folder and, while Zeyt Docs register a creator, a document — in the
/// round button over a list and in an empty folder's «Добавить» alike (as the Mac's menu).
struct FilesAddItems: View {
    let photos: () -> Void
    let files: () -> Void
    let folder: () -> Void
    /// «Документ»: only while Zeyt Docs register a creator (FilesForDocs.creators["doc"]).
    var document: (() -> Void)?

    /// The actions of a folder's page, for `folder` ("" — the top).
    @MainActor init(actions: FilesActions, folder id: String, model: FilesPresentation) {
        photos = { actions.photos = true }
        files = { actions.documents = true }
        folder = { actions.name = ""; actions.newFolder = true }
        document = FilesForDocs.creators["doc"] == nil ? nil : { Task { await FilesForDocs.create("doc", in: id, model: model) } }
    }

    var body: some View {
        Button(action: photos) { Label(Strings.Files.addPhotos, systemImage: "photo.on.rectangle") }
        Button(action: files) { Label(Strings.Files.chooseFiles, systemImage: "folder") }
        Button(action: folder) { Label(Strings.Files.newFolder, systemImage: "folder.badge.plus") }
        if let document { Button(action: document) { Label(Strings.Files.newDocument, systemImage: "doc.badge.plus") } }
    }
}

struct FilesAddButton: View {
    let items: FilesAddItems
    /// 56 pt in all with the glass's own padding, at every text size: larger, it would cover the list; its label says
    /// what it is to VoiceOver and the large content viewer.
    private let side: CGFloat = 42

    var body: some View {
        Menu {
            items
        } label: {
            Image(systemName: "plus").font(.title2.weight(.semibold)).frame(width: side, height: side)
        }
        .modifier(Round())
        .dynamicTypeSize(...DynamicTypeSize.large)
        .accessibilityLabel(Strings.Files.add)
        .accessibilityShowsLargeContentViewer { Label(Strings.Files.add, systemImage: "plus") }
        .padding(.trailing, 20).padding(.bottom, 12)
    }
}

/// A round button where the system draws one (iOS 17), a capsule before it.
private struct Round: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) { content.glassButton(prominent: true, shape: .circle) }
        else { content.glassButton(prominent: true, shape: .capsule) }
    }
}

/// The system's preview (Quick Look) of a file and the files beside it that are already here, shown by UIKit over the
/// screen in front, so it has its own «Готово», swipe to close and share.
@MainActor enum FilesPreview {
    private static var source: Source?
    static func show(_ urls: [URL], start: Int) {
        guard !urls.isEmpty else { return }
        let made = Source(urls: urls)
        source = made
        let preview = QLPreviewController()
        preview.dataSource = made
        preview.currentPreviewItemIndex = min(start, urls.count - 1)
        ScreenFront.present(preview)
    }
    final class Source: NSObject, QLPreviewControllerDataSource {
        let urls: [URL]
        init(urls: [URL]) { self.urls = urls }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { urls.count }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { urls[index] as NSURL }
    }
}

/// The system's share sheet for files that are here.
struct FilesShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    /// When the sheet is done — sent, saved or cancelled.
    var done: (() -> Void)? = nil
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        if let done { controller.completionWithItemsHandler = { _, _, _, _ in done() } }
        return controller
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Photos and videos, chosen in the system's picker without access to the whole library; the originals as they are
/// (HEIC stays HEIC, a video is not re-encoded), copied to a temporary folder for «Файлы» to take (4.7).
struct FilesPhotoPicker: UIViewControllerRepresentable {
    let done: ([URL]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(done: done) }
    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .any(of: [.images, .videos, .livePhotos])
        config.selectionLimit = 0
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let done: ([URL]) -> Void
        init(done: @escaping ([URL]) -> Void) { self.done = done }
        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard !results.isEmpty else { return }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-files-add-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let group = DispatchGroup()
            let lock = NSLock()
            var copied: [(Int, URL)] = []
            for (index, result) in results.enumerated() {
                let provider = result.itemProvider
                // The asset's own file first: the original, not a converted copy.
                guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .movie) == true || UTType($0)?.conforms(to: .image) == true })
                    ?? provider.registeredTypeIdentifiers.first else { continue }
                group.enter()
                provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                    defer { group.leave() }
                    guard let url else { return }
                    let name = provider.suggestedName.map { name in
                        (name as NSString).pathExtension.isEmpty ? name + "." + url.pathExtension : name
                    } ?? url.lastPathComponent
                    let target = FilesSystemBackend.free(name: name, in: folder)
                    if (try? FileManager.default.copyItem(at: url, to: target)) != nil { lock.lock(); copied.append((index, target)); lock.unlock() }
                }
            }
            group.notify(queue: .main) { [done] in done(copied.sorted { $0.0 < $1.0 }.map(\.1)) }
        }
    }
}

/// Files from the Files app or another storage, copied in (4.7).
struct FilesDocumentPicker: UIViewControllerRepresentable {
    let done: ([URL]) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(done: done) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let done: ([URL]) -> Void
        init(done: @escaping ([URL]) -> Void) { self.done = done }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done(urls) }
    }
}

/// An empty or failed list: the bird's scene, a title in one line, one phrase, at most one
/// main button. At the largest text sizes the bird gives way to the words.
struct FilesEmpty: View {
    let scene: PairxAnimation
    var side: CGFloat = PairxAnimation.side
    let title: String
    var note = ""
    var button: String?
    /// The button opens these instead of `action`: an empty folder's «Добавить» offers what «＋» does.
    var add: FilesAddItems?
    /// A muted line under the button (a removed device's «Не удаляли его?»).
    var footnote = ""
    /// Layers of the scene left out (a removed device's screen has no confirmation's check).
    var without: [String] = []
    var action: () -> Void = {}
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 10) {
            if !typeSize.isAccessibilitySize {
                PairxAnimationImage(animation: scene, without: without).frame(width: side, height: side).accessibilityHidden(true)
            }
            FilesText(title).font(.headline).foregroundStyle(FilesLook.text).multilineTextAlignment(.center).accessibilityLabel(title)
            // Large, but never a word broken in two («несохранённы-е»): as the profile's row of «Файлы».
            if !note.isEmpty {
                FilesText(note).font(.subheadline).foregroundStyle(FilesLook.muted).multilineTextAlignment(.center).accessibilityLabel(note)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
            if let button, let add {
                Menu { add } label: { Text(button) }.menuStyle(.button).filesButton(prominent: true).padding(.top, 6)
            } else if let button { Button(button, action: action).filesButton(prominent: true).padding(.top, 6) }
            if !footnote.isEmpty {
                FilesText(footnote).font(.footnote).foregroundStyle(FilesLook.muted).multilineTextAlignment(.center).padding(.top, 4)
                    .accessibilityLabel(footnote).dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 20)
        .listRowBackground(Color.clear).listRowSeparator(.hidden)
        .accessibilityElement(children: .contain)
    }
}
