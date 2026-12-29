import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Making a sticker in steps anyone can follow: «Фото» (take one or pick one) →
/// «Форма» → «Украсить» in the editor → the sticker's mood and its set, one tap to add → «Отправить» or «Сделать ещё».
/// A video (section 10) has one step more, «Отрезок» (at most three seconds), before the editor works on its first
/// frame; then the phone cuts every frame and the server makes the sticker.
@MainActor final class StickerMaker: NSObject, PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private static var current: StickerMaker?
    private let library: StickerLibraryStore
    private var set: String?
    private let newSet: Bool
    private let send: ((StickerRef) -> Void)?
    /// «Импорт по ссылке» under the first step's choices (from the chat's sticker panel), instead of making one.
    private var importSet: (() -> Void)?
    private weak var presenter: UIViewController?
    /// The first step's sheet.
    private weak var choice: UIViewController?
    private var navigation: UINavigationController?
    private var firstStep = 2
    /// The video being made into a sticker, kept on the device until the maker closes.
    private var videoFile: URL?

    /// The set the person added to last: the next sticker goes there unless they choose otherwise.
    private static let lastSetKey = "pairx.stickers.last-set"

    private init(library: StickerLibraryStore, set: String?, newSet: Bool, send: ((StickerRef) -> Void)?, presenter: UIViewController) {
        self.library = library; self.set = set; self.newSet = newSet; self.send = send; self.presenter = presenter
    }

    /// Starts from the choice of a photo, or from `image` (a photo in a chat). `set` preselects one of the person's
    /// sets, `newSet` «Новый набор» (from «Создать набор»); otherwise the set they added to last. `importSet` offers
    /// «Импорт по ссылке» beside the choice of a photo.
    static func start(from presenter: UIViewController, library: StickerLibraryStore, image: UIImage? = nil, set: String? = nil, newSet: Bool = false,
                      send: ((StickerRef) -> Void)? = nil, importSet: (() -> Void)? = nil) {
        guard library.available else { return }
        // A second quick tap: another maker in place of the one whose sheet is up left that sheet's buttons dead.
        if let choice = current?.choice, choice.presentingViewController != nil, !choice.isBeingDismissed { return }
        var presenter = presenter
        while presenter.isBeingDismissed, let under = presenter.presentingViewController { presenter = under }
        presenter.whenFree { [weak presenter] in
            guard let presenter else { return }
            let maker = StickerMaker(library: library, set: set, newSet: newSet, send: send, presenter: presenter)
            maker.importSet = importSet
            Self.current = maker
            if let image { maker.firstStep = 1; maker.edit(image) } else { maker.choosePhoto() }
        }
    }

    // MARK: Step 1: the photo

    private func choosePhoto() {
        let camera = UIImagePickerController.isSourceTypeAvailable(.camera)
        weak var host: UIViewController?
        var chosen = false
        let page = StickerPhotoChoice(camera: camera, importing: importSet != nil) { [weak self] choice in
            guard !chosen else { return }
            chosen = true
            host?.dismiss(animated: true) {
                guard let self else { return }
                switch choice {
                case .camera: self.takePhoto()
                case .library: self.pickPhoto()
                case .importSet: Self.current = nil; self.importSet?()
                case .none: Self.current = nil
                }
            }
        }
        let controller = UIHostingController(rootView: page)
        host = controller
        choice = controller
        controller.overrideUserInterfaceStyle = presenter?.traitCollection.userInterfaceStyle ?? .unspecified
        if let sheet = controller.sheetPresentationController {
            // As tall as the content at the person's text size, never above the screen.
            let height = UIFontMetrics.default.scaledValue(for: importSet == nil ? 318 : 384, compatibleWith: presenter?.traitCollection ?? controller.traitCollection)
            sheet.detents = [.custom { context in min(context.maximumDetentValue, height) }]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 28
        }
        controller.presentationController?.delegate = Dismissal.shared
        presenter?.present(controller, animated: true)
    }

    private func pickPhoto() {
        var configuration = PHPickerConfiguration()
        configuration.filter = .any(of: [.images, .videos])
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        presenter?.present(picker, animated: true)
    }

    private func takePhoto() {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoMaximumDuration = 10
        picker.videoQuality = .typeHigh
        picker.delegate = self
        presenter?.present(picker, animated: true)
    }

    nonisolated func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        let provider = results.first?.itemProvider
        Task { @MainActor in
            guard let provider else { picker.dismiss(animated: true); Self.current = nil; return }
            // The next step opens only once the picker has gone: over a closing one iOS drops it without a word.
            await Self.closed(picker)
            let spinner = self.presenter.map { MediaPickSpinner.show(over: $0.view) }
            defer { spinner?.hide() }
            if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                guard let file = await Self.copyMovie(provider) else { self.unreadable(); return }
                self.trim(file)
                return
            }
            guard provider.canLoadObject(ofClass: UIImage.self) else { self.unreadable(); return }
            let image: UIImage? = await withCheckedContinuation { continuation in
                provider.loadObject(ofClass: UIImage.self) { object, _ in continuation.resume(returning: object as? UIImage) }
            }
            guard let image else { self.unreadable(); return }
            self.edit(image)
        }
    }

    private static func closed(_ picker: UIViewController) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in picker.dismiss(animated: true) { done.resume() } }
    }
    /// The photo or the video could not be had (a file of iCloud that did not come): said, not a tap that did nothing.
    private func unreadable() {
        Self.current = nil
        guard let presenter, presenter.presentedViewController == nil else { return }
        let alert = UIAlertController(title: Strings.Space.failed, message: Strings.Attach.photoPrepareFailed, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .cancel))
        presenter.present(alert, animated: true)
    }

    nonisolated func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        let image = info[.originalImage] as? UIImage
        let movie = info[.mediaURL] as? URL
        Task { @MainActor in
            // The camera's movie is copied first: it goes with the camera.
            let file = movie.flatMap(Self.keep)
            await Self.closed(picker)
            if let file { self.trim(file) } else if let image { self.edit(image) } else { self.unreadable() }
        }
    }

    nonisolated func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        Task { @MainActor in picker.dismiss(animated: true); Self.current = nil }
    }

    // MARK: Steps 2–3: the editor

    private func edit(_ image: UIImage) {
        guard let photo = StickerCutout.prepare(image), let presenter else { unreadable(); return }
        let editor = StickerEditorController(photo: photo, firstStep: firstStep, totalSteps: firstStep + 1)
        let navigation = UINavigationController(rootViewController: editor)
        navigation.setNavigationBarHidden(true, animated: false)
        navigation.modalPresentationStyle = .fullScreen
        navigation.overrideUserInterfaceStyle = .dark
        self.navigation = navigation
        editor.onCancel = { [weak self] in self?.close() }
        editor.onDone = { [weak self] png, preview in self?.save(png, preview) }
        presenter.present(navigation, animated: true)
    }

    // MARK: A video: the part, then the editor on its first frame

    /// The video in a file of the maker's own: the picker's goes away when its callback returns.
    private nonisolated static func copyMovie(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
                continuation.resume(returning: url.flatMap(keep))
            }
        }
    }

    private nonisolated static func keep(_ url: URL) -> URL? {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("sticker-source-\(UUID().uuidString).\(url.pathExtension.isEmpty ? "mov" : url.pathExtension)")
        return (try? FileManager.default.copyItem(at: url, to: copy)).map { copy }
    }

    private func trim(_ file: URL) {
        guard let presenter else { try? FileManager.default.removeItem(at: file); Self.current = nil; return }
        videoFile = file
        let asset = AVURLAsset(url: file)
        let trim = StickerVideoTrimController(asset: asset, step: 2, totalSteps: 4)
        let navigation = UINavigationController(rootViewController: trim)
        navigation.setNavigationBarHidden(true, animated: false)
        navigation.modalPresentationStyle = .fullScreen
        navigation.overrideUserInterfaceStyle = .dark
        self.navigation = navigation
        trim.onCancel = { [weak self] in self?.close() }
        trim.onDone = { [weak self] range in
            Task { @MainActor in
                let frame = await StickerVideoComposer.firstFrame(of: asset, at: range.start)
                // A second tap while the frame was made opened the editor twice.
                guard let self, self.navigation?.topViewController is StickerVideoTrimController else { return }
                guard let frame, let photo = StickerCutout.prepare(frame) else {
                    let alert = UIAlertController(title: Strings.Space.failed, message: Strings.Sticker.videoUnreadable, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .cancel))
                    self.navigation?.present(alert, animated: true)
                    return
                }
                let editor = StickerEditorController(photo: photo, firstStep: 3, totalSteps: 4, video: true)
                editor.onCancel = { [weak self] in if self?.navigation?.topViewController is StickerEditorController { self?.navigation?.popViewController(animated: true) } }
                editor.onVideoDone = { [weak self, weak editor] layout, _ in
                    guard let self, let editor else { return }
                    self.compose(asset: asset, range: range, layout: layout, over: editor)
                }
                self.navigation?.pushViewController(editor, animated: true)
            }
        }
        presenter.present(navigation, animated: true)
    }

    /// «Готовим стикер…» over the editor while every frame is cut; then the last step.
    private func compose(asset: AVAsset, range: CMTimeRange, layout: StickerVideoLayout, over editor: UIViewController) {
        let progress = StickerProgressOverlay(title: Strings.Sticker.preparing)
        progress.frame = editor.view.bounds
        progress.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        editor.view.addSubview(progress)
        UIAccessibility.post(notification: .announcement, argument: Strings.Sticker.preparing)
        Task { @MainActor [weak self] in
            do {
                let made = try await StickerVideoComposer.make(asset: asset, range: range, layout: layout) { value in
                    Task { @MainActor in progress.progress = value }
                }
                progress.removeFromSuperview()
                self?.save(made.still, made.preview, video: made.mp4)
            } catch {
                progress.removeFromSuperview()
                let message = switch error as? StickerVideoComposer.Failure {
                case .empty: Strings.Sticker.empty
                case .tooLarge: Strings.Sticker.videoTooBig
                default: Strings.Sticker.videoUnreadable
                }
                let alert = UIAlertController(title: Strings.Space.failed, message: message, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .cancel))
                editor.present(alert, animated: true)
            }
        }
    }

    // MARK: The last step: mood and set

    private func save(_ png: Data, _ preview: UIImage, video: Data? = nil) {
        guard navigation?.topViewController is StickerEditorController else { return }
        let preselected = set ?? (newSet ? nil : UserDefaults.standard.string(forKey: Self.lastSetKey))
        let page = StickerSaveView(library: library, png: png, preview: preview, video: video, preselected: preselected, startsNewSet: newSet && set == nil,
                                   canSend: send != nil, uploader: StickerImages.uploader) { [weak self] result in
            guard let self else { return }
            switch result {
            case .saved(let set): UserDefaults.standard.set(set, forKey: Self.lastSetKey)
            case .send(let sticker):
                // Closing lets the maker go; the chat's send is taken first.
                let send = self.send
                self.close()
                send?(sticker)
            case .another(let set):
                // The next sticker goes to the same set, from a new photo.
                let presenter = self.presenter, library = self.library, send = self.send
                let navigation = self.navigation
                self.navigation = nil
                navigation?.dismiss(animated: true) {
                    Self.current = nil
                    if let presenter { Self.start(from: presenter, library: library, set: set, send: send) }
                }
            case .done: self.close()
            // A second quick tap took the video's editor away too, with all its work.
            case .back: if !(self.navigation?.topViewController is StickerEditorController) { self.navigation?.popViewController(animated: true) }
            }
        }
        let host = UIHostingController(rootView: page.environment(\.colorScheme, .dark))
        host.overrideUserInterfaceStyle = .dark
        navigation?.pushViewController(host, animated: true)
    }

    private func close() {
        navigation?.dismiss(animated: true)
        navigation = nil
        if let videoFile { try? FileManager.default.removeItem(at: videoFile) }
        videoFile = nil
        Self.current = nil
    }

    /// A photo-choice sheet pulled down lets the maker go.
    private final class Dismissal: NSObject, UIAdaptivePresentationControllerDelegate {
        static let shared = Dismissal()
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            MainActor.assumeIsolated { StickerMaker.current = nil }
        }
    }
}

/// Step 1: where the photo comes from, as two big buttons.
struct StickerPhotoChoice: View {
    enum Choice { case camera, library, importSet, none }
    let camera: Bool
    /// «Импорт по ссылке» under the choices: a whole set instead of one sticker.
    var importing = false
    let choose: (Choice) -> Void

    var body: some View {
        VStack(spacing: 0) {
            // «Шаг 1» without a total: a photo has three steps, a video four.
            VStack(spacing: 1) {
                Text(Strings.Sticker.firstStep).font(.caption.weight(.medium)).foregroundStyle(Color(uiColor: .pairxMuted))
                Text(Strings.Sticker.photoOrVideo).font(.headline)
            }.accessibilityElement(children: .combine).padding(.top, 22)
            Text(Strings.Sticker.whichMedia).font(.title3.weight(.semibold)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 18).padding(.horizontal, StickerStyle.gutter)
            Text(Strings.Sticker.mediaTip).font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted))
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6).padding(.horizontal, StickerStyle.gutter)
            HStack(spacing: 12) {
                if camera { option(Strings.Sticker.shoot, symbol: "camera.fill") { choose(.camera) } }
                option(Strings.Sticker.fromGallery, symbol: "photo.on.rectangle.angled") { choose(.library) }
            }
            .padding(.horizontal, StickerStyle.gutter).padding(.top, 24)
            if importing {
                StickerSecondaryButton(title: Strings.Sticker.importLink, symbol: "link") { choose(.importSet) }
                    .padding(.horizontal, StickerStyle.gutter).padding(.top, 12)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .appBackground).ignoresSafeArea())
    }

    private func option(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 12) {
                Image(systemName: symbol).font(.system(size: 30, weight: .medium)).foregroundStyle(Color.friendsAccentFill)
                    .frame(width: 64, height: 64).background(Color.friendsAccentFill.opacity(0.14), in: Circle())
                Text(title).font(.body.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxText))
                    .multilineTextAlignment(.center).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 22)
            .background(Color(uiColor: .pairxSurface), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }.buttonStyle(StickerPressStyle())
    }
}

/// The last step: what mood the sticker shows and which set it goes to; one button adds it. Then the sticker, ready,
/// with «Отправить в чат» and «Сделать ещё».
struct StickerSaveView: View {
    enum Result { case back, saved(String), send(StickerRef), another(String), done }
    @ObservedObject var library: StickerLibraryStore
    let png: Data
    let preview: UIImage
    /// A video sticker's packed MP4 (StickerVideoComposer); `png` is then its first frame and `preview` plays.
    var video: Data? = nil
    let preselected: String?
    let startsNewSet: Bool
    let canSend: Bool
    let uploader: StickerUploading
    let finish: (Result) -> Void

    @State private var chosen: [String] = ["😊"]
    @State private var mine: [MadeStickerSet] = []
    @State private var loaded = false
    @State private var target: String = Self.newSet
    @State private var title = ""
    @State private var editingTitle = false
    @State private var busy = false
    @State private var problem: String?
    @State private var saved: (sticker: StickerRef, set: String, title: String)?
    @State private var moreEmoji = false
    @State private var pop = false
    /// Set cards grow with the person's text size, so their names stay whole.
    @ScaledMetric(relativeTo: .subheadline) private var cardWidth: CGFloat = 124
    @ScaledMetric(relativeTo: .subheadline) private var cardHeight: CGFloat = 140

    private static let newSet = "\u{0}new"
    private static let moods = ["😊", "😂", "❤️", "👍", "😍", "😎", "😢", "🔥", "🙏", "😡", "🥳"]
    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var ready: Bool { !chosen.isEmpty && (target != Self.newSet || !cleanTitle.isEmpty) }
    private var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            if let saved { done(saved) } else { form }
        }
        .background(Color.black.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .task { await load() }
        .sheet(isPresented: $moreEmoji) {
            EmojiReactionPicker(mine: Set(chosen), title: Strings.Story.emoji, close: { moreEmoji = false }) { emoji in
                moreEmoji = false
                if !chosen.contains(emoji) { chosen = Array((chosen + [emoji]).suffix(3)) }
            }
            .environment(\.colorScheme, .dark)
            .presentationDetents([.medium, .large])
        }
        .alert(Strings.Space.failed, isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    // MARK: The form

    private var form: some View {
        VStack(spacing: 0) {
            // The editor's bar: back to it, and where the person is.
            ZStack {
                Text(Strings.Sticker.almostDone).font(.headline).foregroundStyle(.white).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                HStack {
                    Button { finish(.back) } label: {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 44, height: 44).background(Color.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(StickerPressStyle()).disabled(busy).accessibilityLabel(Strings.Common.back)
                    Spacer()
                }
            }
            .padding(.horizontal, StickerStyle.gutter).padding(.top, 4).padding(.bottom, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    StickerPreviewImage(image: preview).frame(height: 168).frame(maxWidth: .infinity)
                        .shadow(color: .black.opacity(0.35), radius: 16, y: 8).accessibilityLabel(Strings.Sticker.yourSticker)
                        .padding(.top, 8)
                    moods
                    sets
                }
                .padding(.horizontal, StickerStyle.gutter).padding(.bottom, 24)
            }
            StickerPrimaryButton(title: Strings.Sticker.add, symbol: "plus", busy: busy) { save() }
                .disabled(!ready)
                .padding(.horizontal, StickerStyle.gutter).padding(.vertical, 12)
        }
    }

    private var moods: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(Strings.Sticker.moodQuestion, note: Strings.Sticker.moodNote)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 6), spacing: 8) {
                ForEach(Self.moods + chosen.filter { !Self.moods.contains($0) }, id: \.self) { emoji in
                    let on = chosen.contains(emoji)
                    Button { toggle(emoji) } label: {
                        Text(emoji).font(.system(size: 30)).frame(maxWidth: .infinity, minHeight: 54)
                            .background(on ? Color.friendsAccentFill.opacity(0.3) : Color.white.opacity(0.07),
                                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(on ? Color.friendsAccentFill : .clear, lineWidth: 2))
                    }
                    .buttonStyle(StickerPressStyle())
                    .accessibilityLabel(emoji).accessibilityAddTraits(on ? .isSelected : [])
                }
                Button { moreEmoji = true } label: {
                    Image(systemName: "ellipsis").font(.title3.weight(.semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }.buttonStyle(StickerPressStyle()).accessibilityLabel(Strings.Sticker.otherEmoji)
            }
        }
    }

    private var sets: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading(Strings.Sticker.whichSet, note: nil)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    card(id: Self.newSet, title: cleanTitle.isEmpty ? Strings.Sticker.newSet : cleanTitle, note: Strings.Sticker.newNote) {
                        Image(systemName: "plus").font(.system(size: 26, weight: .semibold)).foregroundStyle(Color.friendsAccentFill)
                    }
                    ForEach(mine) { set in
                        card(id: set.set, title: set.title, note: Strings.Sticker.count(set.stickers.count)) {
                            if let cover = set.refs.first(where: { $0.file == set.coverFile }) ?? set.refs.first { StickerCellView(sticker: cover).frame(width: 52, height: 52) }
                        }
                    }
                }.padding(.vertical, 2)
            }
            if target == Self.newSet {
                HStack(spacing: 10) {
                    Image(systemName: "pencil").foregroundStyle(muted)
                    TextField(Strings.Sticker.setName, text: $title).font(.body).submitLabel(.done)
                }
                .padding(.horizontal, 16).frame(minHeight: 50)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: target)
    }

    private func card<Icon: View>(id: String, title: String, note: String, @ViewBuilder icon: () -> Icon) -> some View {
        let on = target == id
        return Button { target = id; UISelectionFeedbackGenerator().selectionChanged() } label: {
            VStack(spacing: 8) {
                icon().frame(width: 56, height: 56)
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.center)
                    .minimumScaleFactor(0.7)
                Text(note).font(.caption).foregroundStyle(muted).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 8)
            .frame(width: cardWidth, height: cardHeight)
            .background(on ? Color.friendsAccentFill.opacity(0.22) : Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(on ? Color.friendsAccentFill : .clear, lineWidth: 2))
            .overlay(alignment: .topTrailing) {
                if on { Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(Color.friendsOnAccentFill, Color.friendsAccentFill).padding(8) }
            }
        }
        .buttonStyle(StickerPressStyle())
        .accessibilityElement(children: .combine).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func heading(_ text: String, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).font(.title3.weight(.semibold)).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
            if let note { Text(note).font(.subheadline).foregroundStyle(muted) }
        }
    }

    // MARK: Done

    private func done(_ saved: (sticker: StickerRef, set: String, title: String)) -> some View {
        VStack(spacing: 14) {
            Spacer()
            StickerPreviewImage(image: preview).frame(width: 200, height: 200)
                .scaleEffect(pop ? 1 : 0.6).rotationEffect(.degrees(pop ? 0 : -8))
                .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                .onAppear { withAnimation(.spring(response: 0.45, dampingFraction: 0.55)) { pop = true } }
            Text(Strings.Sticker.ready).font(.title.weight(.bold)).foregroundStyle(.white).padding(.top, 10)
            Text(Strings.Sticker.readyNote(saved.title)).font(.body).foregroundStyle(muted)
                .multilineTextAlignment(.center).padding(.horizontal, 24)
            Spacer()
            VStack(spacing: 10) {
                if canSend { StickerPrimaryButton(title: Strings.Sticker.sendToChat, symbol: "paperplane.fill") { finish(.send(saved.sticker)) } }
                StickerSecondaryButton(title: Strings.Sticker.makeAnother, symbol: "plus") { finish(.another(saved.set)) }
                Button(Strings.Common.done) { finish(.done) }.font(.body.weight(.semibold)).foregroundStyle(muted).frame(minHeight: 44)
            }
            .padding(.horizontal, StickerStyle.gutter).padding(.bottom, 8)
        }
    }

    // MARK: Work

    private func load() async {
        guard !loaded else { return }
        loaded = true
        let sets = (try? await library.mine()) ?? []
        mine = sets.filter { $0.stickers.count < 120 }
        // A new set's name is ready: «Мои стикеры», numbered when the person has one already.
        let titles = Set(sets.map(\.title))
        title = titles.contains(Strings.Sticker.defaultSet) ? (2...99).map { Strings.Sticker.defaultSetNumber($0) }.first { !titles.contains($0) } ?? Strings.Sticker.defaultSet : Strings.Sticker.defaultSet
        if !startsNewSet, let preselected, mine.contains(where: { $0.set == preselected }) { target = preselected }
        else if !startsNewSet, let first = mine.first { target = first.set }
    }

    private func toggle(_ emoji: String) {
        if let index = chosen.firstIndex(of: emoji) { chosen.remove(at: index) }
        else if chosen.count < 3 { chosen.append(emoji) }
        else { chosen = Array(chosen.dropFirst()) + [emoji] }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func save() {
        guard ready, !busy else { return }
        busy = true
        let emoji = chosen
        Task {
            do {
                let file = try await library.upload(video ?? png, video: video != nil, with: uploader)
                StickerImages.remember(file: file, png: png)
                let set: MadeStickerSet = target == Self.newSet
                    ? try await library.create(title: cleanTitle, shortName: nil, file: file, emoji: emoji)
                    : try await library.addSticker(to: target, file: file, emoji: emoji)
                guard let sticker = set.stickers.last(where: { $0.file == file }) else { throw ChatError.server(code: 0, message: Strings.Sticker.notSaved) }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                finish(.saved(set.set))
                withAnimation { saved = (set.ref(sticker), set.set, set.title) }
            } catch {
                problem = (error as? ChatError)?.message ?? Strings.Sticker.saveFailed
            }
            busy = false
        }
    }
}

/// A sticker's preview in the last step: still, or a video sticker's frames playing round (UIImageView animates them;
/// with Reduce Motion the first stays).
struct StickerPreviewImage: UIViewRepresentable {
    let image: UIImage
    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }
    func updateUIView(_ view: UIImageView, context: Context) {
        guard view.image !== image else { return }
        view.image = UIAccessibility.isReduceMotionEnabled ? image.images?.first ?? image : image
    }
}

/// Over the editor while a video sticker's frames are made: how far along, and nothing else to tap.
final class StickerProgressOverlay: UIView {
    private let bar = UIProgressView(progressViewStyle: .default)
    private let label = UILabel()
    private let card = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterialDark))
    var progress: Double = 0 { didSet { bar.setProgress(Float(progress), animated: true) } }

    init(title: String) {
        super.init(frame: .zero)
        backgroundColor = UIColor.black.withAlphaComponent(0.45)
        card.layer.cornerRadius = 22; card.layer.cornerCurve = .continuous; card.clipsToBounds = true
        label.text = title
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 2
        bar.progressTintColor = StickerKit.accent
        bar.trackTintColor = UIColor.white.withAlphaComponent(0.15)
        card.contentView.addSubview(label)
        card.contentView.addSubview(bar)
        addSubview(card)
        isAccessibilityElement = true
        accessibilityLabel = title
        accessibilityTraits = .updatesFrequently
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = min(bounds.width - 64, 300)
        let labelHeight = ceil(label.sizeThatFits(CGSize(width: width - 40, height: .greatestFiniteMagnitude)).height)
        let height = 24 + labelHeight + 18 + 4 + 26
        card.frame = CGRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2, width: width, height: height)
        label.frame = CGRect(x: 20, y: 24, width: width - 40, height: labelHeight)
        bar.frame = CGRect(x: 24, y: label.frame.maxY + 18, width: width - 48, height: 4)
    }
}
