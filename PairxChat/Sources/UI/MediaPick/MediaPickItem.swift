import AVFoundation
import Photos
import UIKit
import UniformTypeIdentifiers

/// One photo or video picked to be sent, from the gallery panel or the system picker. The original stays as it is (a
/// copy of its own in a folder of the pick, or the library's asset); what the person changes is kept as a MediaEdit and
/// applied only when it is sent (MediaPrepare).
@MainActor final class MediaPickItem {
    enum Source {
        /// A photo file of the pick's own.
        case photo(URL)
        /// A video; `file` when it is a plain file (copied or the library's), nil for a composition (slow motion).
        case video(AVAsset, file: URL?)
    }

    let id = UUID()
    let source: Source
    /// The upright original's size in pixels.
    let pixelSize: CGSize
    let duration: Double
    let name: String?
    /// The photo library's name of it, if it is from there.
    var assetID: String?
    var history = MediaEditHistory()
    var edit: MediaEdit { history.current }
    /// What the video takes now; an estimate for a composition, which is no file.
    let sourceBytes: Int64
    /// The quality the person chose, if they did.
    var chosenQuality: VideoQuality?
    /// The video's size sent (Telegram's 480p…1080p): 720p by default, or the original when it is no larger and no heavier.
    var quality: VideoQuality { chosenQuality ?? VideoQuality.initial(sourceLongEdge: longEdge, originalBytes: sourceBytes, duration: duration) }
    var qualities: [VideoQuality] { VideoQuality.choices(sourceLongEdge: longEdge, originalBytes: sourceBytes, duration: duration) }
    /// «Без сжатия» sends the original, unless a quality was chosen by hand.
    func quality(asFile: Bool) -> VideoQuality { asFile ? chosenQuality ?? .original : quality }
    var longEdge: Int { Int(max(pixelSize.width, pixelSize.height).rounded()) }
    /// The video's cover, seconds of the original; nil is where the trim starts.
    var cover: Double?
    /// Where the cover frame is: inside the part kept.
    var coverTime: Double {
        let start = edit.trim?.lowerBound ?? 0, end = edit.trim?.upperBound ?? duration
        return min(max(cover ?? start, start), max(start, end - 0.05))
    }
    /// The small picture of the strip, as edited.
    var thumbnail: UIImage?
    /// The large picture of the page, as edited; made again after a change.
    var preview: UIImage? { didSet { previewLook = nil } }
    /// The edits and the cover `preview` was made with; nil when that is not known.
    var previewLook: Look?
    struct Look: Equatable { var edit: MediaEdit; var cover: Double? }
    var look: Look { Look(edit: edit, cover: cover) }

    var isVideo: Bool { if case .video = source { return true } else { return false } }
    var asset: AVAsset? { if case .video(let asset, _) = source { return asset } else { return nil } }

    init(source: Source, pixelSize: CGSize, duration: Double = 0, sourceBytes: Int64 = 0, name: String?) {
        self.source = source; self.pixelSize = pixelSize; self.duration = duration; self.sourceBytes = sourceBytes; self.name = name
    }
}

/// Where a pick keeps its copies; removed as a whole once the pick is sent or dropped.
final class MediaPickFolder: @unchecked Sendable {
    let url: URL
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("pairx-pick-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    func file(_ ext: String) -> URL { url.appendingPathComponent(UUID().uuidString.lowercased() + (ext.isEmpty ? "" : "." + ext)) }
    func remove() { try? FileManager.default.removeItem(at: url) }
}

enum MediaPickError: Error { case tooLarge, unreadable }

/// Turns the library's assets and the system picker's results into MediaPickItems, in the order given.
@MainActor enum MediaPickLoader {
    /// A frame to stand for what no picture could be made of.
    static func blank(video: Bool, size: CGSize, duration: Double, key: String) async -> AlbumItemDraft? {
        let scale = min(1, 640 / max(size.width, size.height, 1))
        let small = CGSize(width: max(1, size.width * scale), height: max(1, size.height * scale))
        let format = UIGraphicsImageRendererFormat.default(); format.scale = 1; format.opaque = true
        let grey = UIGraphicsImageRenderer(size: small, format: format).image { context in UIColor.darkGray.setFill(); context.fill(CGRect(origin: .zero, size: small)) }
        guard video else { return await MediaPrepare.placeholder(photo: grey, key: key) }
        return await MediaPrepare.placeholder(video: grey, key: key, name: nil, size: size, duration: duration,
                                              bytes: VideoQuality.usual.estimatedBytes(duration: duration, originalBytes: 0, originalDuration: duration))
    }

    static func load(assets: [PHAsset], into folder: MediaPickFolder) async -> [MediaPickItem?] {
        var items: [MediaPickItem?] = []
        for asset in assets { items.append(await load(asset, into: folder)) }
        return items
    }

    /// What the library shows of an asset at once, without its original: for the message to be seen while that is fetched.
    static func placeholder(_ asset: PHAsset, key: String) async -> AlbumItemDraft? {
        let video = asset.mediaType == .video
        // The library may have no large picture ready (a video just added): then the one its grid shows, then one it makes now.
        var found = await picture(asset, edge: 1280, .fastFormat)
        if found == nil { found = await picture(asset, edge: 360, .fastFormat) }
        if found == nil { found = await picture(asset, edge: 640, .highQualityFormat) }
        guard let picture = found else { return nil }
        guard video else { return await MediaPrepare.placeholder(photo: picture, key: key) }
        // Its weight is not known yet: that of the usual quality.
        let usual = VideoQuality.usual
        let size = MediaEditRendering.outputSize(CGSize(width: asset.pixelWidth, height: asset.pixelHeight), edit: MediaEdit(), longEdge: usual.longEdge ?? 1280)
        return await MediaPrepare.placeholder(video: picture, key: key, name: nil, size: size, duration: asset.duration,
                                              bytes: usual.estimatedBytes(duration: asset.duration, originalBytes: 0, originalDuration: asset.duration))
    }

    /// What this iPhone has of the asset, asking iCloud nothing.
    private static func picture(_ asset: PHAsset, edge: CGFloat, _ mode: PHImageRequestOptionsDeliveryMode) async -> UIImage? {
        let options = PHImageRequestOptions()
        options.deliveryMode = mode
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        return await withCheckedContinuation { done in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: edge, height: edge), contentMode: .aspectFit, options: options) { image, _ in done.resume(returning: image) }
        }
    }

    static func load(_ asset: PHAsset, into folder: MediaPickFolder) async -> MediaPickItem? {
        let name = PHAssetResource.assetResources(for: asset).first?.originalFilename
        if asset.mediaType == .video {
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current
            let loaded: AVAsset? = await withCheckedContinuation { done in
                PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in done.resume(returning: avAsset) }
            }
            guard let loaded else { return nil }
            let item = await video(loaded, file: (loaded as? AVURLAsset)?.url, name: name)
            item?.assetID = asset.localIdentifier
            return item
        }
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        options.deliveryMode = .highQualityFormat
        options.version = .current
        let data: (Data, String?)? = await withCheckedContinuation { done in
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, type, _, _ in
                done.resume(returning: data.map { ($0, type) })
            }
        }
        guard let (bytes, type) = data else { return nil }
        let ext = type.flatMap { UTType($0)?.preferredFilenameExtension } ?? "jpg"
        let file = folder.file(ext)
        guard (try? bytes.write(to: file)) != nil else { return nil }
        let item = photo(file, name: name)
        item?.assetID = asset.localIdentifier
        return item
    }

    /// The system picker's results; a file the picker hands over is gone once its callback returns, so it is copied.
    static func load(providers: [NSItemProvider], assets: [String?], into folder: MediaPickFolder, videoLimit: Int64) async -> (items: [MediaPickItem], tooLarge: Bool, failed: Bool) {
        var items: [MediaPickItem] = [], tooLarge = false, failed = false
        for (provider, asset) in zip(providers, assets) {
            let movie = [UTType.mpeg4Movie, .quickTimeMovie, .movie].first { provider.hasItemConformingToTypeIdentifier($0.identifier) }
            let type = movie ?? (provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) ? UTType.image : nil)
            guard let type else { failed = true; continue }
            do {
                let file = try await copy(provider, type: type, folder: folder, limit: movie != nil ? videoLimit : .max)
                let name = provider.suggestedName.map { $0 + "." + (file.pathExtension.isEmpty ? "jpg" : file.pathExtension) }
                if movie != nil {
                    if let item = await video(AVURLAsset(url: file), file: file, name: name) { item.assetID = asset; items.append(item) } else { failed = true }
                } else if let item = photo(file, name: name) { item.assetID = asset; items.append(item) } else { failed = true }
            } catch MediaPickError.tooLarge { tooLarge = true } catch { failed = true }
        }
        return (items, tooLarge, failed)
    }

    private static func copy(_ provider: NSItemProvider, type: UTType, folder: MediaPickFolder, limit: Int64) async throws -> URL {
        try await withCheckedThrowingContinuation { done in
            provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                guard let url else { done.resume(throwing: MediaPickError.unreadable); return }
                let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? .max
                guard size > 0 else { done.resume(throwing: MediaPickError.unreadable); return }
                guard size <= limit else { done.resume(throwing: MediaPickError.tooLarge); return }
                let copy = folder.file(url.pathExtension)
                do { try FileManager.default.copyItem(at: url, to: copy); done.resume(returning: copy) } catch { done.resume(throwing: MediaPickError.unreadable) }
            }
        }
    }

    static func photo(_ file: URL, name: String?) -> MediaPickItem? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat, let height = properties[kCGImagePropertyPixelHeight] as? CGFloat else { return nil }
        // EXIF orientations 5–8 lie on their side: the upright picture is the other way round.
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let size = orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        return MediaPickItem(source: .photo(file), pixelSize: size, name: name)
    }

    static func video(_ asset: AVAsset, file: URL?, name: String?) async -> MediaPickItem? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return nil }
        let shown = natural.applying(transform)
        let duration = (try? await asset.load(.duration).seconds) ?? 0
        var bytes = file.map { MediaPrepare.fileSize($0) } ?? 0
        if bytes == 0 {
            var rate = 0.0
            for track in (try? await asset.load(.tracks)) ?? [] { rate += Double((try? await track.load(.estimatedDataRate)) ?? 0) }
            bytes = Int64(rate * duration / 8)
        }
        return MediaPickItem(source: .video(asset, file: file), pixelSize: CGSize(width: abs(shown.width), height: abs(shown.height)), duration: duration, sourceBytes: bytes, name: name)
    }
}

/// Pictures of an item as edited: for the strip, for the page and for a video's first frame.
@MainActor enum MediaPickPictures {
    /// The picture as edited with its long edge at most `edge` pixels, the drawing on it; made off the main thread.
    static func picture(_ item: MediaPickItem, edge: Int) async -> UIImage? {
        let edit = item.edit
        switch item.source {
        case .photo(let url):
            return await Task.detached(priority: .userInitiated) { () -> UIImage? in
                MediaPickRender.photo(url, edit: edit, longEdge: edge, bound: 3072).map { UIImage(cgImage: $0) }
            }.value
        case .video(let asset, _):
            guard let frame = await frame(asset, at: item.coverTime, edge: edge * 2)?.cgImage else { return nil }
            guard edit.changesPicture else { return UIImage(cgImage: frame) }
            return await Task.detached(priority: .userInitiated) { MediaPickRender.picture(frame, edit: edit, longEdge: edge).map { UIImage(cgImage: $0) } }.value
        }
    }

    /// The upright original at screen size, for the editor to work on: the photo, or the video's frame where its trim starts.
    static func editorBase(_ item: MediaPickItem) async -> CGImage? {
        switch item.source {
        case .photo(let url):
            return await Task.detached(priority: .userInitiated) { MediaEditRendering.decode(url, maxEdge: 2048) }.value
        case .video(let asset, _):
            return await frame(asset, at: item.edit.trim?.lowerBound ?? 0, edge: 2048)?.cgImage
        }
    }

    static func frame(_ asset: AVAsset, at seconds: Double, edge: Int) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: edge, height: edge)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)
        guard let image = try? await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image else { return nil }
        return UIImage(cgImage: image)
    }
}

/// Makes picked items ready to send: a photo becomes the chat's JPEG (cut and turned as edited), a video is trimmed
/// and silenced as edited and checked against the size the chat takes.
@MainActor enum MediaPrepare {
    /// What is known of an item before it is made ready, for its message to be seen at once: a picture of it as edited, the
    /// size and the length it will have, about how much it will weigh. nil when no picture can be made of it.
    static func placeholder(_ item: MediaPickItem, options: MediaSendOptions, key: String) async -> AlbumItemDraft? {
        let ready = item.previewLook == item.look ? item.preview : nil
        var picture = ready
        if picture == nil { picture = await MediaPickPictures.picture(item, edge: MediaLimits.photoLongEdge) }
        let quality = item.quality(asFile: options.asFiles), edit = item.edit
        if options.asFiles {
            let name = item.name ?? (item.isVideo ? "video.mov" : "photo.jpg")
            var bytes = item.sourceBytes
            if case .photo(let url) = item.source { bytes = fileSize(url) }
            return AlbumItemDraft(key: key, media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: (try? MediaValidation.safeMediaName(name)) ?? name, size: bytes, bytes: Data()))
        }
        guard let picture else { return nil }
        if !item.isVideo { return await placeholder(photo: picture, key: key) }
        let size = MediaEditRendering.outputSize(item.pixelSize, edit: edit, longEdge: quality.longEdge ?? item.longEdge)
        let length = edit.trim.map { $0.upperBound - $0.lowerBound } ?? item.duration
        return await placeholder(video: picture, key: key, name: item.name, size: size, duration: length,
                                 bytes: quality.estimatedBytes(duration: length, originalBytes: item.sourceBytes, originalDuration: item.duration))
    }

    static func placeholder(photo picture: UIImage, key: String) async -> AlbumItemDraft? {
        let made = await Task.detached(priority: .userInitiated) { PhotoPreparer.jpeg(picture) }.value
        return made.map { AlbumItemDraft(key: key, photo: PhotoDraft(id: ChatIDs.messageKey(), image: $0.base64EncodedString()), width: Int(picture.size.width * picture.scale), height: Int(picture.size.height * picture.scale)) }
    }

    static func placeholder(video picture: UIImage, key: String, name: String?, size: CGSize, duration: Double, bytes: Int64) async -> AlbumItemDraft {
        let poster = await Task.detached(priority: .userInitiated) { () -> Data? in
            let scale = min(1, 640 / max(picture.size.width, picture.size.height, 1))
            let small = CGSize(width: (picture.size.width * scale).rounded(), height: (picture.size.height * scale).rounded())
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1; format.opaque = true
            return UIGraphicsImageRenderer(size: small, format: format).image { _ in picture.draw(in: CGRect(origin: .zero, size: small)) }.jpegData(compressionQuality: 0.8)
        }.value
        let safe = name.flatMap { try? MediaValidation.safeMediaName($0) } ?? "video.mp4"
        let media = MediaDraft(id: ChatIDs.messageKey(), kind: .video, name: safe, size: bytes,
                               metadata: AttachmentMetadata(width: Int(size.width), height: Int(size.height), duration: duration > 0 ? duration : nil), bytes: Data())
        return AlbumItemDraft(key: key, media: media, width: Int(size.width), height: Int(size.height), poster: poster)
    }

    static func draft(_ item: MediaPickItem, options: MediaSendOptions, big: Bool, folder: MediaPickFolder,
                      progress: (@Sendable (Double) -> Void)? = nil) async throws -> AlbumItemDraft {
        let edit = item.edit
        switch item.source {
        case .photo(let url):
            if options.asFiles { return try await photoFile(item, url: url, big: big, folder: folder) }
            // The review screen offers HD only where it can go (ChatStore.hdPhotosSupported).
            let hd = options.hd
            let prepared = await Task.detached(priority: .userInitiated) { () -> (Data, CGSize)? in
                if hd {
                    let edge = MediaLimits.photoHDLongEdge
                    let image = edit.changesPicture ? MediaPickRender.photo(url, edit: edit, longEdge: edge) : MediaEditRendering.decode(url, maxEdge: edge)
                    return image.flatMap { image in
                        MediaEditRendering.jpeg(image, maxBytes: MediaLimits.photoBytes).map { ($0, CGSize(width: image.width, height: image.height)) }
                    }
                }
                let image: UIImage?
                if edit.changesPicture {
                    image = MediaPickRender.photo(url, edit: edit, longEdge: MediaLimits.photoLongEdge).map { UIImage(cgImage: $0) }
                } else {
                    image = PhotoPreparer.downsampled(url)
                }
                return image.flatMap { image in PhotoPreparer.jpeg(image).map { ($0, CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)) } }
            }.value
            guard let (jpeg, size) = prepared else { throw MediaPickError.unreadable }
            return AlbumItemDraft(key: ChatIDs.messageKey(), photo: PhotoDraft(id: ChatIDs.messageKey(), image: jpeg.base64EncodedString()),
                                  width: Int(size.width), height: Int(size.height))
        case .video(let asset, let file):
            let limit = big ? MediaFile.maxSize : Int64(MediaLimits.mediaBytes)
            let output: URL
            let quality = item.quality(asFile: options.asFiles), longEdge = quality.longEdge
            // Smaller, or as large but lighter.
            let smaller = longEdge.map { $0 < item.longEdge } ?? false || quality.isExceeded(bytes: item.sourceBytes, duration: item.duration)
            let untouched = edit.trim == nil && !edit.muted && !edit.changesPicture
            func asItIs(_ file: URL) async throws -> URL {
                let size = fileSize(file)
                guard size > 0 else { throw MediaPickError.unreadable }
                guard size <= limit else { throw MediaPickError.tooLarge }
                let copy = folder.file(file.pathExtension.isEmpty ? "mov" : file.pathExtension)
                let copied = await Task.detached(priority: .userInitiated) { (try? FileManager.default.copyItem(at: file, to: copy)) != nil }.value
                guard copied else { throw MediaPickError.unreadable }
                return copy
            }
            if untouched, !smaller, let file {
                // Untouched: the original file as it is, as «Видео» always sent it.
                output = try await asItIs(file)
            } else {
                let made = folder.file(file?.pathExtension.lowercased() == "mov" ? "mov" : "mp4")
                let overlay = MediaPickRender.videoOverlay(edit, size: item.pixelSize, longEdge: longEdge ?? 1920)
                do { try await MediaEditRendering.export(asset, edit: edit, overlay: overlay, longEdge: longEdge, bitsPerSecond: smaller ? quality.bitsPerSecond : nil, to: made, progress: progress) } catch { throw MediaPickError.unreadable }
                // Made smaller in size but not in bytes: the original is better, and there is nothing to win.
                if untouched, let file, fileSize(made) >= fileSize(file) { output = try await asItIs(file) } else { output = made }
                guard fileSize(output) <= limit else { throw MediaPickError.tooLarge }
            }
            let named = item.name.map { ($0 as NSString).deletingPathExtension + "." + output.pathExtension } ?? output.lastPathComponent
            if options.asFiles { return try fileDraft(output, name: named, big: big) }
            // The cover counts from where the video sent starts.
            let cover = max(0, item.coverTime - (edit.trim?.lowerBound ?? 0))
            return try await PickerCoordinator.videoItem(file: output, name: named, coverAt: cover)
        }
    }

    /// A photo «без сжатия»: the original file, or, edited, the picture made at the original's size as a JPEG.
    private static func photoFile(_ item: MediaPickItem, url: URL, big: Bool, folder: MediaPickFolder) async throws -> AlbumItemDraft {
        let edit = item.edit
        let base = item.name.map { ($0 as NSString).deletingPathExtension } ?? "photo"
        if !edit.changesPicture {
            let ext = url.pathExtension.isEmpty ? "jpg" : url.pathExtension
            return try fileDraft(url, name: base + "." + ext, big: big, copy: folder.file(ext))
        }
        let edge = Int(max(item.pixelSize.width, item.pixelSize.height).rounded())
        let data = await Task.detached(priority: .userInitiated) { () -> Data? in
            MediaPickRender.photo(url, edit: edit, longEdge: min(edge, 8192), bound: 8192)
                .flatMap { MediaEditRendering.jpeg($0, maxBytes: .max, qualities: [0.92]) }
        }.value
        guard let data else { throw MediaPickError.unreadable }
        let file = folder.file("jpg")
        do { try data.write(to: file) } catch { throw MediaPickError.unreadable }
        return try fileDraft(file, name: base + ".jpg", big: big)
    }

    /// A file of the pick sent as a document: read into the message when small, moved to the queue's folder when big.
    private static func fileDraft(_ source: URL, name: String, big: Bool, copy: URL? = nil) throws -> AlbumItemDraft {
        let size = fileSize(source)
        guard size > 0 else { throw MediaPickError.unreadable }
        let safe = (try? MediaValidation.safeMediaName(name)) ?? "file." + source.pathExtension
        if size <= Int64(MediaLimits.mediaBytes) {
            guard let bytes = try? Data(contentsOf: source) else { throw MediaPickError.unreadable }
            return AlbumItemDraft(key: ChatIDs.messageKey(), media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: safe, size: size, bytes: bytes))
        }
        guard big, size <= MediaFile.maxSize else { throw MediaPickError.tooLarge }
        // The pick's own copy is moved; the library's file is copied.
        var from = source
        if let copy {
            do { try FileManager.default.copyItem(at: source, to: copy) } catch { throw MediaPickError.unreadable }
            from = copy
        }
        guard let moved = PickerCoordinator.draft(copying: from, move: true) else { throw MediaPickError.unreadable }
        return AlbumItemDraft(key: ChatIDs.messageKey(), media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: safe, size: size, bytes: Data(), file: moved))
    }

    nonisolated static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
}

/// A small spinner over the chat while picked photos and videos load (an iCloud original or a long video takes a
/// while): it shows only after a moment, so a quick load shows nothing.
@MainActor final class MediaPickSpinner {
    private let view: UIVisualEffectView
    private var shown = true

    static func show(over host: UIView) -> MediaPickSpinner { MediaPickSpinner(host) }

    private init(_ host: UIView) {
        view = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterialDark))
        view.frame = CGRect(x: host.bounds.midX - 32, y: host.bounds.midY - 32, width: 64, height: 64)
        view.autoresizingMask = [.flexibleLeftMargin, .flexibleRightMargin, .flexibleTopMargin, .flexibleBottomMargin]
        view.layer.cornerRadius = 18
        view.clipsToBounds = true
        view.alpha = 0
        let indicator = UIActivityIndicatorView(style: .medium)
        indicator.color = .white
        indicator.center = CGPoint(x: 32, y: 32)
        indicator.startAnimating()
        view.contentView.addSubview(indicator)
        view.isAccessibilityElement = true
        view.accessibilityLabel = Strings.Common.loading
        host.addSubview(view)
        UIView.animate(withDuration: 0.2, delay: 0.3, options: []) { [weak self] in
            guard let self, self.shown else { return }
            self.view.alpha = 1
        }
    }

    func hide() {
        shown = false
        view.layer.removeAllAnimations()
        UIView.animate(withDuration: 0.15, animations: { self.view.alpha = 0 }) { _ in self.view.removeFromSuperview() }
    }
}
