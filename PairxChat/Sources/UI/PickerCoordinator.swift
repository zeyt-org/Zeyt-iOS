import UIKit
import PhotosUI
import UniformTypeIdentifiers
import ImageIO
import AVFoundation

/// What was sent is made ready (a video exported, a voice message trimmed) for a while after the app is left, too.
/// `expired`, if there is one, winds the work up when iOS takes the time back, and what is left of it (telling the person) has two
/// seconds more.
@MainActor final class BackgroundTime {
    private var task = UIBackgroundTaskIdentifier.invalid
    init(_ name: String, expired: (@MainActor () -> Void)? = nil) {
        task = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                guard let expired else { self?.end(); return }
                expired()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.end() }
            }
        }
    }
    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

/// Photo, video and file pickers for the composer. A result is applied only if the user is still in the
/// conversation it was requested for; the app state changes the pickers cause must not drop it.
@MainActor final class PickerCoordinator: NSObject, PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UIImagePickerControllerDelegate,
    UINavigationControllerDelegate {
    enum DocumentKind { case video, file }
    unowned let host: ChatHostController
    let session: ChatSession
    private var scope: OperationScope?
    private var documentKind: DocumentKind = .file
    private var presenter: UIViewController {
        var controller = host.attachmentPresenter
        // A sheet on its way out (the system picker just closed) can present nothing: what is under it presents.
        while let presented = controller.presentedViewController, !presented.isBeingDismissed { controller = presented }
        return (controller as? UINavigationController)?.topViewController ?? controller
    }
    /// Opens what a tap asked for; while the last screen is still closing, as soon as it has gone (iOS drops it otherwise).
    private func show(_ screen: UIViewController) {
        let presenter = presenter
        presenter.whenFree { [weak presenter] in presenter?.present(screen, animated: true) }
    }

    init(host: ChatHostController, session: ChatSession) { self.host = host; self.session = session }

    private func begin() -> Bool {
        guard let conversation = session.store.selected?.id else { return false }
        scope = session.store.scope(conversation)
        return true
    }
    private func stillCurrent() -> OperationScope? {
        guard let scope, session.store.scope(session.store.selected?.id).matchesPicker(scope) else { return nil }
        return scope
    }

    /// «Фото»: the system gallery, photos and videos in the order picked, as many as one send takes here; what is
    /// picked opens on the review screen, as the gallery panel's picks do.
    func pickPhoto() {
        guard begin() else { return }
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .any(of: [.images, .videos])
        configuration.selectionLimit = session.store.mediaPickLimit
        configuration.selection = .ordered
        // The original file as it is, not a re-encoded copy: the size limit is checked on the bytes sent.
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        show(picker)
    }
    /// «Видео» opens the photo library on its videos, as the system apps and Telegram do; «Файл» opens Files.
    func pickVideo() {
        guard begin() else { return }
        var configuration = PHPickerConfiguration(photoLibrary: .shared())
        configuration.filter = .videos
        configuration.selectionLimit = 1
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        show(picker)
    }
    /// What a screen opened over goes back to once it is done: past the «+» sheet, which closes with it.
    private static func under(_ screen: UIViewController?) -> UIViewController? {
        let below = screen?.presentingViewController
        if #available(iOS 26.0, *), let sheet = below as? AttachSheetController { return sheet.presentingViewController }
        return below
    }
    /// The system's choice of a file inside the «+» sheet: `back` for its «Отменить», `done` once a file is taken.
    func documentPage(back: @escaping () -> Void, done: @escaping () -> Void) -> UIViewController? {
        guard begin() else { return nil }
        documentKind = .file
        documentBack = back; documentDone = done
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        return picker
    }
    private var documentBack: (() -> Void)?
    private var documentDone: (() -> Void)?

    func pickDocument(kind: DocumentKind) {
        documentBack = nil; documentDone = nil
        guard begin() else { return }
        documentKind = kind
        let types: [UTType] = kind == .video ? [.mpeg4Movie, .quickTimeMovie] : [.item]
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.delegate = self
        picker.allowsMultipleSelection = false
        show(picker)
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        guard !results.isEmpty else { picker.dismiss(animated: true); scope = nil; return }
        let folder = MediaPickFolder()
        let providers = results.map(\.itemProvider), assets = results.map(\.assetIdentifier)
        Task { @MainActor [weak self] in
            // The files load while the picker closes; the review screen opens only once it is gone: presented over a
            // closing sheet, iOS drops it without a word (a photo loads that fast on a phone).
            async let loading = MediaPickLoader.load(providers: providers, assets: assets, into: folder, videoLimit: MediaFile.maxSize)
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in picker.dismiss(animated: true) { done.resume() } }
            let spinner = self.map { MediaPickSpinner.show(over: $0.presenter.view) }
            let loaded = await loading
            spinner?.hide()
            guard let self, self.stillCurrent() != nil else { folder.remove(); return }
            if loaded.tooLarge { self.session.store.setError(Strings.Attach.tooLarge) }
            else if loaded.failed { self.session.store.setError(results.count == 1 ? Strings.Attach.photoPrepareFailed : Strings.Attach.someFailed) }
            guard !loaded.items.isEmpty else { self.scope = nil; folder.remove(); return }
            self.review(loaded.items, folder: folder)
        }
    }

    /// Items picked in the gallery panel, by their library ids in the order picked: sent at once as an album
    /// («Отправить»), or opened on the review screen («Изменить», a tap on one).
    /// False when nothing may be sent now (the reason is on screen).
    @discardableResult
    func chooseAssets(_ ids: [String], review: Bool, caption: String = "") -> Bool {
        guard !ids.isEmpty else { return false }
        // A second quick tap on a photo, its review screen already coming up.
        if review, presenter is MediaReviewController { return false }
        guard begin() else { return false }
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var byID: [String: PHAsset] = [:]
        fetched.enumerateObjects { asset, _, _ in byID[asset.localIdentifier] = asset }
        let assets = ids.compactMap { byID[$0] }
        guard !assets.isEmpty else { scope = nil; session.store.setError(Strings.Attach.photoPrepareFailed); return false }
        // «Отправить» was the tap: the chat is taken now, however long the library takes to give the files.
        var taken: PreparedSend?
        if !review {
            guard let prepared = Self.takeAll(assets.map { SendItem($0.mediaType == .video ? .video : .photo) }, grouped: true, caption: caption, in: session.store) else { scope = nil; return false }
            taken = prepared
        }
        let folder = MediaPickFolder()
        let store = session.store
        if let taken {
            scope = nil
            Self.send(assets.map { asset in
                Pick(source: PickedFiles.picked(asset), placeholder: { key in
                    if let shown = await MediaPickLoader.placeholder(asset, key: key) { return shown }
                    return await MediaPickLoader.blank(video: asset.mediaType == .video, size: CGSize(width: asset.pixelWidth, height: asset.pixelHeight), duration: asset.duration, key: key)
                }, make: { turns, progress in
                    try await PickedFiles.make(video: asset.mediaType == .video, turns: turns, load: { await MediaPickLoader.load(asset, into: folder) }) { item in
                        try await MediaPrepare.draft(item, options: MediaSendOptions(), big: taken.bigFiles, folder: folder, progress: progress)
                    }
                })
            }, caption: caption, grouped: true, folder: folder, store: store, prepared: taken)
            return true
        }
        reviewAsked += 1
        let asked = reviewAsked, opener = presenter
        let spinner = MediaPickSpinner.show(over: opener.view)
        Task { @MainActor [weak self] in
            let loaded = await MediaPickLoader.load(assets: assets, into: folder)
            spinner.hide()
            let items = loaded.compactMap { $0 }
            // Tapped again meanwhile, only the last tap opens a review; the «+» sheet closed meanwhile, none does.
            guard let self, self.reviewAsked == asked, !Self.closed(opener), self.stillCurrent() != nil else { folder.remove(); return }
            if items.count < ids.count { store.setError(ids.count == 1 ? Strings.Attach.photoPrepareFailed : Strings.Attach.someFailed) }
            guard !items.isEmpty else { self.scope = nil; folder.remove(); return }
            self.review(items, caption: caption, folder: folder)
        }
        return true
    }

    /// Counts the reviews asked for from the gallery: their photos may take a while to come.
    private var reviewAsked = 0
    /// The «+» sheet a photo was tapped in, closed since.
    private static func closed(_ opener: UIViewController) -> Bool {
        guard #available(iOS 26.0, *), opener is AttachSheetController else { return false }
        return opener.isBeingDismissed || opener.presentingViewController == nil
    }

    /// «Камера», the live tile of the gallery panel: the system camera, as the Camera app has it (photo and video, its
    /// own controls). A shot opens on the review screen over it; «Отменить» there comes back to the camera for another,
    /// «Отправить» closes both and sends to the chat it was taken for. Nothing is saved to Photos; the shots live in the
    /// camera's own folder, gone once it is closed or what was taken is sent.
    func takePhoto() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { session.store.setError(Strings.Attach.cameraUnavailable); return }
        // Asked once by the camera itself; refused before, it would open on a black screen.
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted: session.store.setError(Strings.Attach.cameraDenied); return
        default: break
        }
        // A second quick tap on the tile: the camera is coming up already.
        if let camera, camera.presentingViewController != nil, !camera.isBeingDismissed { return }
        guard begin() else { return }
        cameraFolder?.remove()
        cameraFolder = MediaPickFolder()
        // Closed and tapped again at once: it opens as the last one has gone.
        presenter.whenFree { [weak self] in
            guard let self, self.stillCurrent() != nil, self.cameraFolder != nil else { return }
            self.presentCamera(animated: true)
        }
    }

    private func presentCamera(animated: Bool) {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        camera.videoQuality = .typeHigh
        camera.delegate = self
        camera.modalPresentationStyle = .fullScreen
        self.camera = camera
        presenter.present(camera, animated: animated)
    }

    /// Closes the camera without sending anything, as its own «Отменить» does.
    private func closeCamera(_ picker: UIImagePickerController) {
        picker.presentingViewController?.dismiss(animated: true)
        scope = nil
        cameraFolder?.remove(); cameraFolder = nil
    }

    /// The camera last opened.
    private weak var camera: UIImagePickerController?
    /// The folder of the shots taken with the camera now open.
    private var cameraFolder: MediaPickFolder?

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { closeCamera(picker) }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        guard let folder = cameraFolder else { picker.dismiss(animated: true); return }
        let image = info[.originalImage] as? UIImage
        let movie = info[.mediaURL] as? URL
        Task { @MainActor [weak self, weak picker] in
            var item: MediaPickItem?
            if let movie {
                // The camera's own file goes with its picker: the shot is moved into the folder first.
                let file = folder.file(movie.pathExtension.isEmpty ? "mov" : movie.pathExtension)
                if (try? FileManager.default.moveItem(at: movie, to: file)) != nil || (try? FileManager.default.copyItem(at: movie, to: file)) != nil {
                    item = await MediaPickLoader.video(AVURLAsset(url: file), file: file, name: nil)
                }
            } else if let data = image?.jpegData(compressionQuality: 0.92) {
                let file = folder.file("jpg")
                if (try? data.write(to: file)) != nil { item = MediaPickLoader.photo(file, name: nil) }
            }
            guard let self, let picker else { return }
            // After «Использовать фото» the system camera stays frozen on the shot: left open, it covers the chat with
            // buttons that no longer answer.
            guard self.stillCurrent() != nil else { picker.presentingViewController?.dismiss(animated: true); return }
            guard let item else { self.closeCamera(picker); self.session.store.setError(Strings.Attach.photoPrepareFailed); return }
            self.reviewShot(item, over: picker, folder: folder)
        }
    }

    private func reviewShot(_ item: MediaPickItem, over camera: UIImagePickerController, folder: MediaPickFolder) {
        let store = session.store
        let screen = MediaReviewController(items: [item], limit: store.mediaPickLimit, groupable: store.albumsSupported, separable: store.separateMediaAllowed,
                                           hdAllowed: store.hdPhotosSupported)
        takeChat(screen) { [weak self, weak camera] items, caption, grouped, options, prepared in
            // The camera and the review over it go down together, back to the chat.
            Self.under(camera)?.dismiss(animated: true)
            self?.cameraFolder = nil
            Self.send(items, caption: caption, grouped: grouped, options: options, folder: folder, store: store, prepared: prepared)
        }
        screen.onCancel = { [weak self, weak camera] in
            // Back to the camera for another shot. The one under the review is frozen on the shot it handed over and
            // never takes another, so a fresh camera takes its place, without animation, as if it were the same one.
            guard let self else { return }
            guard let camera, let base = camera.presentingViewController, self.stillCurrent() != nil else {
                camera?.presentingViewController?.dismiss(animated: true)
                self.scope = nil
                self.cameraFolder?.remove(); self.cameraFolder = nil
                return
            }
            base.dismiss(animated: false) { [weak self] in
                guard let self, self.stillCurrent() != nil else { return }
                self.presentCamera(animated: false)
            }
        }
        camera.present(screen, animated: true)
    }

    /// The review screen over the chat: the items in order, their edits, the caption and how they go.
    private func review(_ items: [MediaPickItem], caption: String = "", folder: MediaPickFolder) {
        let store = session.store
        let screen = MediaReviewController(items: items, limit: store.mediaPickLimit, groupable: store.albumsSupported, separable: store.separateMediaAllowed,
                                           hdAllowed: store.hdPhotosSupported)
        screen.startCaption = caption
        takeChat(screen) { items, caption, grouped, options, prepared in
            Self.send(items, caption: caption, grouped: grouped, options: options, folder: folder, store: store, prepared: prepared)
        }
        screen.onCancel = { [weak self] in self?.scope = nil; folder.remove() }
        if #available(iOS 26.0, *), presenter is AttachSheetController { screen.closeAll = { [weak screen] in Self.under(screen)?.dismiss(animated: true) } }
        show(screen)
    }

    /// Takes the chat for all of `items` or for none: what would be left behind has its ticks, edits and caption on the
    /// screen it is sent from, so that screen stays open with the reason (the store's error).
    private static func takeAll(_ items: [SendItem], grouped: Bool, caption: String = "", to place: (chat: Conversation, thread: String?)? = nil, in store: ChatStore) -> PreparedSend? {
        guard let prepared = store.prepareSend(items: items, grouped: grouped, caption: caption, to: place) else { return nil }
        guard !prepared.left.isEmpty else { return prepared }
        store.cancelSend(prepared)
        store.setError(prepared.leftReason ?? Strings.Store.waitSending)
        return nil
    }
    /// What is known of a pick before it is made ready: the size only of a file that goes as it is.
    private static func sendItem(_ item: MediaPickItem, asFiles: Bool) -> SendItem {
        switch item.source {
        case .photo(let url): return asFiles ? SendItem(.file, bytes: item.edit.changesPicture ? nil : MediaPrepare.fileSize(url)) : SendItem(.photo)
        case .video(_, let file):
            let untouched = item.edit.trim == nil && !item.edit.muted && !item.edit.changesPicture && item.quality(asFile: asFiles) == .original
            return SendItem(asFiles ? .file : .video, bytes: untouched ? file.map { MediaPrepare.fileSize($0) } : nil)
        }
    }

    /// The review's «Отправить»: the chat, the reply and the rest are taken at that tap (`prepareSend`). When nothing may go
    /// the review stays open and says why.
    private func takeChat(_ screen: MediaReviewController, then send: @escaping ([MediaPickItem], String, Bool, MediaSendOptions, PreparedSend) -> Void) {
        let store = session.store
        let chat = store.selected, thread = store.threadRoot, account = store.account, mount = store.mountRevision
        var taken: PreparedSend?
        screen.refusal = { items, caption, grouped, options in
            guard store.account == account, store.mountRevision == mount else { return Strings.Store.waitConnection }
            // Another chat opened under the review meanwhile (a banner tapped): what was picked still goes where it was
            // picked, not into the chat that happens to be open now. The reply stayed with that chat's composer.
            let moved = chat.flatMap { store.selected?.id != $0.id || store.threadRoot != thread ? (chat: $0, thread: thread) : nil }
            taken = Self.takeAll(items.map { Self.sendItem($0, asFiles: options.asFiles) }, grouped: grouped && !options.asFiles, caption: caption, to: moved, in: store)
            guard taken == nil else { return nil }
            // Said here, so it does not wait in the chat as well.
            defer { store.setError("") }
            return store.error.isEmpty ? Strings.Store.waitSending : store.error
        }
        screen.onSend = { [weak self] items, caption, grouped, options in
            self?.scope = nil
            if let taken { send(items, caption, grouped, options, taken) }
        }
    }

    private static func send(_ items: [MediaPickItem], caption: String, grouped: Bool, options: MediaSendOptions = MediaSendOptions(), folder: MediaPickFolder,
                             store: ChatStore, prepared: PreparedSend) {
        send(items.map { item in
            Pick(source: PickedFiles.picked(item, options: options), placeholder: { key in
                if let shown = await MediaPrepare.placeholder(item, options: options, key: key) { return shown }
                return await MediaPickLoader.blank(video: item.isVideo, size: item.pixelSize, duration: item.duration, key: key)
            }, make: { turns, progress in
                try await PickedFiles.make(video: item.isVideo, turns: turns, load: { item }) { item in
                    try await MediaPrepare.draft(item, options: options, big: prepared.bigFiles, folder: folder, progress: progress)
                }
            })
        }, caption: caption, grouped: grouped && !options.asFiles, folder: folder, store: store, prepared: prepared)
    }

    /// One item of a send: what it is made of, how it is shown at once, and how it is made ready.
    private struct Pick {
        let source: PickedItem
        let placeholder: @MainActor (_ key: String) async -> AlbumItemDraft?
        let make: @MainActor (_ turns: MakingTurns, _ progress: @escaping @Sendable (Double) -> Void) async throws -> AlbumItemDraft
    }

    /// The message is in the chat at the tap, with its picture, caption and reply (`ChatStore.placeMedia`); the items are then
    /// made ready (edits applied, videos made smaller; `MakingTurns`) and take its place, whatever is on screen by then: a video
    /// may take long, and the person may have left the chat, sent something else or closed the app (`PickedFiles`).
    private static func send(_ picks: [Pick], caption: String, grouped: Bool, folder: MediaPickFolder, store: ChatStore, prepared: PreparedSend) {
        let time = BackgroundTime("media-send")
        Task { @MainActor in
            defer { time.end(); folder.remove() }
            let keys = picks.map { _ in ChatIDs.messageKey() }
            let showing = zip(picks, keys).map { pick, key in Task { @MainActor in await pick.placeholder(key) } }
            var shown: [AlbumItemDraft] = []
            for task in showing { if let item = await task.value { shown.append(item) } }
            if shown.count < picks.count { store.setError(picks.count == 1 ? Strings.Attach.photoPrepareFailed : Strings.Attach.someFailed) }
            guard store.placeMedia(shown, caption: caption, grouped: grouped, picked: Dictionary(uniqueKeysWithValues: zip(keys, picks.map(\.source))), using: prepared) else {
                store.cancelSend(prepared); store.giveBack(caption, to: prepared); return
            }
            await store.makePlaced(zip(picks, keys).map { pick, key in PlacedWork(key: key, make: pick.make) }, using: prepared)
        }
    }

    /// The system takes the encoder away from an app that is not on screen: what stopped for that begins again once it is back.
    static func untilMade(_ make: @MainActor () async throws -> AlbumItemDraft) async throws -> AlbumItemDraft {
        for _ in 0..<5 {
            let away = AwayWatch()
            do { return try await make() } catch {
                try Task.checkCancellation()
                guard away.happened, (error as? MediaPickError) != .tooLarge else { throw error }
                while UIApplication.shared.applicationState == .background { try await Task.sleep(nanoseconds: 300_000_000) }
            }
        }
        return try await make()
    }

    /// Whether the app has been off the screen since this was made.
    @MainActor private final class AwayWatch {
        private(set) var happened = UIApplication.shared.applicationState == .background
        private var token: NSObjectProtocol?
        init() {
            token = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.happened = true }
            }
        }
        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
    }

    /// A big file the media storage takes, copied (or moved, `move`) into the drafts' folder for the queue.
    nonisolated static func draft(copying url: URL, move: Bool = false) -> URL? {
        let folder = MediaDraft.drafts
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(UUID().uuidString.lowercased() + (url.pathExtension.isEmpty ? "" : "." + url.pathExtension))
        do {
            if move { try FileManager.default.moveItem(at: url, to: destination) } else { try FileManager.default.copyItem(at: url, to: destination) }
            return destination
        } catch { return nil }
    }

    /// A video file of a pick made ready to send: measured, with its first frame for the bubble; a small one read into
    /// the message, a big one moved to the queue's folder for the media storage. `file` is the pick's own copy.
    /// `coverAt`: the cover frame, seconds of the file.
    nonisolated static func videoItem(file: URL, name: String, coverAt: Double = 0) async throws -> AlbumItemDraft {
        let size = MediaPrepare.fileSize(file)
        guard size > 0 else { throw MediaPickError.unreadable }
        let bytes = size <= Int64(MediaLimits.mediaBytes) ? (try? Data(contentsOf: file)) ?? Data() : Data()
        let asset = AVURLAsset(url: file)
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        var width: Int?, height: Int?
        if let track = try? await asset.loadTracks(withMediaType: .video).first, let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let shown = natural.applying(transform)
            width = Int(abs(shown.width)); height = Int(abs(shown.height))
        }
        // The first frame stands for the video in its bubble until the server has a preview.
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.05, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.05, preferredTimescale: 600)
        let poster = (try? await generator.image(at: CMTime(seconds: min(coverAt, max(0, duration - 0.05)), preferredTimescale: 600)).image)
            .flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.8) }
        let safe = (try? MediaValidation.safeMediaName(name)) ?? "video." + (file.pathExtension.isEmpty ? "mov" : file.pathExtension)
        var draftFile: URL?
        if bytes.isEmpty {
            guard let moved = draft(copying: file, move: true) else { throw MediaPickError.unreadable }
            draftFile = moved
        }
        let media = MediaDraft(id: ChatIDs.messageKey(), kind: .video, name: safe, size: size,
                               metadata: AttachmentMetadata(width: width, height: height, duration: duration > 0 ? duration : nil), bytes: bytes, file: draftFile)
        return AlbumItemDraft(key: ChatIDs.messageKey(), media: media, width: width, height: height, poster: poster)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        documentDone?(); documentBack = nil; documentDone = nil
        guard let url = urls.first, let scope = stillCurrent(), let conversation = scope.conversation else { scope = nil; return }
        self.scope = nil
        send(file: url, to: conversation)
    }

    /// A file of this iPhone goes to the chat as an attachment: the document picker's copy, or one of «Файлы» sent as a copy
    /// from the paperclip (FilesChatSend). The copy is removed once the file is taken, or the person gives it up.
    func send(file url: URL, to conversation: String) {
        guard session.store.hasAttachment(in: conversation) else { attach(file: url, to: conversation); return }
        ask(Strings.Attach.replaceQuestion, Strings.Attach.replace, about: url) { [weak self] in self?.attach(file: url, to: conversation) }
    }
    private func attach(file url: URL, to conversation: String) {
        let store = session.store
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? .max
        func refuse(_ reason: String) { try? FileManager.default.removeItem(at: url); store.setError(reason) }
        func again(_ reason: String) { ask(reason, Strings.Common.retry, about: url) { [weak self] in self?.attach(file: url, to: conversation) } }
        guard let name = try? MediaValidation.safeMediaName(url.lastPathComponent) else { refuse(Strings.Attach.badName); return }
        let kind: MediaKind = documentKind == .video ? .video : .file
        // A big file, where the media storage takes it, goes to the queue as a file (the picker's copy is moved).
        if size > Int64(MediaLimits.mediaBytes), size <= MediaFile.maxSize {
            // The storage is known only once connected: the file waits for another try.
            guard store.bigFilesSupported else { store.connected ? refuse(Strings.Attach.tooLarge) : again(Strings.Store.waitConnection); return }
            guard let file = Self.draft(copying: url, move: true) else { again(Strings.Media.attachmentUnreadable); return }
            if store.attach(media: MediaDraft(id: ChatIDs.messageKey(), kind: kind, name: name, size: size, bytes: Data(), file: file), to: conversation) { return }
            guard (try? FileManager.default.moveItem(at: file, to: url)) != nil else { return }
            again(store.error.isEmpty ? Strings.Store.waitConnection : store.error)
            return
        }
        guard size > 0, size <= Int64(MediaLimits.mediaBytes), let data = try? Data(contentsOf: url) else { refuse(Strings.Attach.tooLarge); return }
        if store.attach(media: MediaDraft(id: ChatIDs.messageKey(), kind: kind, name: name, size: Int64(data.count), bytes: data), to: conversation) {
            try? FileManager.default.removeItem(at: url)
        } else { again(store.error.isEmpty ? Strings.Store.waitConnection : store.error) }
    }
    /// Asks about a picked file before going on with it; given up, its copy is removed.
    private func ask(_ title: String, _ action: String, about url: URL, then go: @escaping () -> Void) {
        let store = session.store, account = store.account, mount = store.mountRevision
        let alert = UIAlertController(title: title, message: url.lastPathComponent, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel) { _ in try? FileManager.default.removeItem(at: url) })
        alert.addAction(UIAlertAction(title: action, style: .default) { _ in
            guard store.account == account, store.mountRevision == mount else { try? FileManager.default.removeItem(at: url); return }
            go()
        })
        Task { @MainActor [weak self] in
            // Over the picker still closing iOS drops it without a word.
            for _ in 0..<40 where self?.host.attachmentPresenter.presentedViewController != nil { try? await Task.sleep(nanoseconds: 50_000_000) }
            self?.presenter.present(alert, animated: true)
        }
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        scope = nil
        documentBack?(); documentBack = nil; documentDone = nil
    }
}

/// Picker photos become JPEG with the long edge at most 1600 px at quality 0.8.
enum PhotoPreparer {
    /// The image of a file at most the photo's long edge, upright, decoded at that size.
    static func downsampled(_ url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: MediaLimits.photoLongEdge,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
    static func jpeg(_ image: UIImage) -> Data? {
        let longest = max(image.size.width, image.size.height) * image.scale
        let scale = min(1, CGFloat(MediaLimits.photoLongEdge) / max(longest, 1))
        let size = CGSize(width: (image.size.width * image.scale * scale).rounded(), height: (image.size.height * image.scale * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let data = rendered.jpegData(compressionQuality: 0.8), MediaValidation.isJPEG(data), data.count <= MediaLimits.photoBytes else { return nil }
        return data
    }
}
