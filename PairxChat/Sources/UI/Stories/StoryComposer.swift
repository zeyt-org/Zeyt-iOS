import AVFoundation
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Starts a new story: the camera, or the draft left unfinished, as Instagram offers it.
@MainActor enum StoryComposer {
    static func start(kit: StoriesKit, session: ChatSession?, from presenter: UIViewController) {
        guard let draft = kit.drafts.load() else { camera(kit: kit, session: session, from: presenter); return }
        let alert = UIAlertController(title: Strings.Story.draftResumeQuestion, message: Strings.Story.draftUnpublished, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.continue, style: .default) { _ in resume(draft, kit: kit, session: session, from: presenter) })
        alert.addAction(UIAlertAction(title: Strings.Story.draftDelete, style: .destructive) { _ in
            kit.drafts.clear()
            camera(kit: kit, session: session, from: presenter)
        })
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        presenter.present(alert, animated: true)
    }

    static func camera(kit: StoriesKit, session: ChatSession?, from presenter: UIViewController) {
        let camera = StoryCameraController(kit: kit, session: session)
        camera.onFinish = { [weak camera] in camera?.presentingViewController?.dismiss(animated: true) }
        presenter.present(camera, animated: true)
    }

    private static func resume(_ draft: StoryEditorDraft, kit: StoriesKit, session: ChatSession?, from presenter: UIViewController) {
        let url = kit.drafts.sourceURL(draft)
        let source: StorySource
        if draft.kind == "video" {
            source = .video(url)
        } else if let image = UIImage(contentsOfFile: url.path) {
            source = .photo(image)
        } else {
            kit.drafts.clear()
            camera(kit: kit, session: session, from: presenter)
            return
        }
        let editor = StoryEditorController(source: source, kit: kit, session: session, restored: draft)
        editor.onFinish = { [weak editor] in editor?.presentingViewController?.dismiss(animated: true) }
        presenter.present(editor, animated: true)
    }
}

@MainActor extension UIViewController {
    /// Takes down the sheet over this screen, which has given its answer, then runs `then`. False, and nothing runs, when it
    /// is already leaving: a button tapped twice in the sheet is one answer, not two stories.
    @discardableResult func takeDownSheet(then: (() -> Void)? = nil) -> Bool {
        guard let sheet = presentedViewController, !sheet.isBeingDismissed else { return false }
        dismiss(animated: true, completion: then)
        return true
    }
}

/// A picked photo or video kept for the editor and the export without a second copy: the picker's own file is moved (the
/// system deletes it once the handler returns), and only across volumes is it copied. The picker itself hands the app one copy —
/// reading the library in place would need access to all of the user's photos.
enum StoryPickedFile {
    static func keep(_ url: URL) -> URL? {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("story-pick-\(UUID().uuidString).\(url.pathExtension.isEmpty ? "mov" : url.pathExtension)")
        if (try? FileManager.default.moveItem(at: url, to: target)) != nil { return target }
        return (try? FileManager.default.copyItem(at: url, to: target)) != nil ? target : nil
    }
}

/// What was picked, as files: a photo is decoded only when its turn comes.
enum StoryPickedItem: Sendable {
    case photo(URL)
    case video(URL)

    var url: URL {
        switch self {
        case .photo(let url), .video(let url): return url
        }
    }
}

/// The files of a batch, for as long as its sheet or its publication holds them: however the batch ends — published,
/// failed, the sheet closed or swiped away — they go with it.
final class StoryPickedFiles: Sendable {
    let items: [StoryPickedItem]
    init(_ items: [StoryPickedItem]) { self.items = items }
    deinit { for item in items { MediaTemporary.removeStorySource(item.url) } }
}

/// Several photos and videos at once: each photo a story, a video one per minute, ten at most,
/// all with what the publication sheet chose, in the order picked; the media fills the 9:16 frame.
@MainActor enum StoryBatch {
    static let limit = 10
    /// A picked photo's long edge, in pixels: enough for the 1080×1920 story with room to zoom in; whole, a 48 MP photo
    /// takes two hundred megabytes.
    static let photoEdge = 2560

    /// A picked item kept out of the provider's temporary file.
    static func load(_ provider: NSItemProvider) async -> StoryPickedItem? {
        if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
            return await withCheckedContinuation { (done: CheckedContinuation<StoryPickedItem?, Never>) in
                provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
                    guard let url else { done.resume(returning: nil); return }
                    done.resume(returning: StoryPickedFile.keep(url).map { .video($0) })
                }
            }
        }
        guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return nil }
        let file = await withCheckedContinuation { (done: CheckedContinuation<URL?, Never>) in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                done.resume(returning: url.flatMap { StoryPickedFile.keep($0) })
            }
        }
        guard let file else { return nil }
        // Only its header is read here: a file that is no picture is left out before the sheet counts the stories.
        guard MediaPickLoader.photo(file, name: nil) != nil else { MediaTemporary.removeStorySource(file); return nil }
        return .photo(file)
    }

    /// The upright photo of a file, decoded off the main thread with its long edge at most `edge` pixels.
    static func picture(_ file: URL, edge: Int = photoEdge) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            MediaEditRendering.decode(file, maxEdge: edge).map { UIImage(cgImage: $0) }
        }.value
    }

    /// One picked item for the editor: a photo decoded, its file no longer needed; a video's file is the editor's to remove.
    static func source(_ item: StoryPickedItem) async -> StorySource? {
        switch item {
        case .video(let url): return .video(url)
        case .photo(let url):
            let image = await picture(url)
            MediaTemporary.removeStorySource(url)
            return image.map { .photo($0) }
        }
    }

    /// How many stories the picked items make (a photo one, a video one per started minute), at most `limit`, and whether
    /// the limit leaves something out: then the end of a long video is not published.
    static func plan(_ sources: [StoryPickedItem]) async -> (stories: Int, cut: Bool) {
        var needed = 0
        for source in sources {
            switch source {
            case .photo: needed += 1
            case .video(let url):
                let duration = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
                needed += max(1, Int(ceil((duration - 0.5) / StoryExport.maxDuration)))
            }
        }
        return (min(needed, limit), needed > limit)
    }

    static func publish(_ sources: [StoryPickedItem], draft: StoryDraft, kit: StoriesKit, progress: @escaping (String) -> Void) async throws {
        var made = 0
        for source in sources where made < limit {
            switch source {
            case .photo(let url):
                progress(Strings.Story.preparingNumber(made + 1))
                guard let image = await picture(url) else { continue }
                let file = try StoryExport.photo(image: image)
                try kit.queue.enqueue(file: file, kind: "photo", draft: draft, preview: image.preparingThumbnail(of: CGSize(width: 90, height: 160))?.jpegData(compressionQuality: 0.6))
                try? FileManager.default.removeItem(at: file)
                made += 1
            case .video(let url):
                let asset = AVURLAsset(url: url)
                guard let track = try await asset.loadTracks(withMediaType: .video).first else { continue }
                let (natural, preferred) = try await track.load(.naturalSize, .preferredTransform)
                let duration = try await asset.load(.duration).seconds
                let upright = CGRect(origin: .zero, size: natural).applying(preferred)
                let size = CGSize(width: max(1, abs(upright.width)), height: max(1, abs(upright.height)))
                let frame = StoryExport.size
                let scale = max(frame.width / size.width, frame.height / size.height)
                let placement = CGAffineTransform(scaleX: scale, y: scale)
                    .concatenating(CGAffineTransform(translationX: (frame.width - size.width * scale) / 2, y: (frame.height - size.height * scale) / 2))
                // A longer video goes as several stories in a row, a minute each, as Instagram cuts it.
                var start = 0.0
                while start < duration - 0.5 && made < limit {
                    let end = min(duration, start + StoryExport.maxDuration)
                    let number = made + 1
                    let file = try await StoryExport.video(source: url, range: CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), end: CMTime(seconds: end, preferredTimescale: 600)),
                                                           placement: placement, canvasSize: frame, overlay: nil, muted: false) { fraction in
                        Task { @MainActor in progress(Strings.Story.processingVideo(number, Int(fraction * 100))) }
                    }
                    try kit.queue.enqueue(file: file, kind: "video", draft: draft)
                    try? FileManager.default.removeItem(at: file)
                    made += 1
                    start = end
                }
            }
        }
    }
}
