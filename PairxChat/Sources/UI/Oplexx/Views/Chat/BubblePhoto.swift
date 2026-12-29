import CoreImage
import ImageIO
import UIKit

/// The photo a bubble shows once its thumbnail is in place. The thumbnail is 320 px on its long side (MediaSending) and
/// a bubble is about a thousand pixels wide, so a photo drawn from it alone looked blurred until it was opened. The
/// photo itself comes from the phone's media cache or the server, as the viewer takes it, and is decoded straight to
/// the bubble's size: whole, a 2560 px photo would take twenty megabytes of memory each.
enum BubblePhoto {
    /// The long side, in pixels: a bubble's width on the largest iPhone at 3x, with room for a tall photo.
    static let side = 1280

    /// Apart from the viewer's whole photo, which the cache holds under the address itself.
    static func key(_ url: URL) -> String { url.absoluteString + "#bubble" }

    static func held(_ url: URL) -> UIImage? { ImageCache.shared.getFromMemory(key(url)) }

    /// Nil when the photo cannot be had now; the thumbnail stays then.
    static func load(_ url: URL) async -> UIImage? {
        if let held = held(url) { return held }
        guard AttachmentURL.canLoad(url), let data = try? await bytes(url), !Task.isCancelled else { return nil }
        // Off the main thread: decoding a photo takes tens of milliseconds.
        let image = await Task.detached(priority: .userInitiated) { fitted(data) }.value
        guard let image else { return nil }
        await ImageCache.shared.set(image, for: key(url))
        return image
    }

    /// The photo on the phone already, or loaded as the rules let it (MediaAutoload); one asked for by a tap, in any case.
    static func bytes(_ url: URL) async throws -> Data {
        if let kept = MediaCache.shared.data(for: url) { return kept }
        if asked.has(url) {
            return try await FetchWant.$current.withValue(.opened) { try await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url)).0 }
        }
        return try await MediaAutoload.shared.whileAllowed(.photo, size: AttachmentURL.declaredSize(url)) {
            try await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url)).0
        }
    }
    /// Whether the photo comes by itself; one that does not waits for a tap behind its thumbnail.
    static func comes(_ url: URL) -> Bool {
        asked.has(url) || MediaAutoload.shared.loads(.photo, size: AttachmentURL.declaredSize(url)) || MediaCache.shared.file(for: url, touch: false) != nil
    }

    /// Photos the person tapped to load, in this run.
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: Set<URL> = []
        func has(_ url: URL) -> Bool { lock.withLock { urls.contains(url.absoluteURL) } }
        func add(_ url: URL) { lock.withLock { _ = urls.insert(url.absoluteURL) } }
    }
    private static let asked = Asked()
    static func ask(_ url: URL) { asked.add(url) }

    private static let drawing = CIContext()
    /// The thumbnail of a photo that waits for a tap, blurred: it tells what is there and is not taken for the photo.
    static func veiled(_ image: UIImage, key: String) -> UIImage {
        let key = key + "#veil"
        if let held = ImageCache.shared.getFromMemory(key) { return held }
        guard let source = CIImage(image: image), max(source.extent.width, source.extent.height) > 0 else { return image }
        // Few pixels are left of it: they are drawn soft over the whole bubble, and cost nothing.
        let scale = min(1, 80 / max(source.extent.width, source.extent.height))
        let small = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let soft = small.clampedToExtent().applyingGaussianBlur(sigma: 2.5).cropped(to: small.extent.integral)
        guard let drawn = drawing.createCGImage(soft, from: small.extent.integral) else { return image }
        let result = UIImage(cgImage: drawn)
        ImageCache.shared.setInMemory(result, for: key)
        return result
    }

    /// Pauses before a photo that did not come is asked for again, while its bubble waits for it: some minutes in all. Given
    /// up at the first failure, on a poor connection it stayed the blurred thumbnail until its chat was opened again.
    private static let pauses: [Double] = [1, 2, 4, 8, 15, 30, 30, 60, 60, 60]

    /// The photo, asked for again while the caller's task lives.
    static func await(_ url: URL) async -> UIImage? {
        for pause in pauses {
            if let image = await load(url) { return image }
            // Asked for again when the rules or the network change (ChatMessageCell.reconsider).
            guard comes(url) else { return nil }
            // There is no such file any more: only a tap asks for it again.
            if let object = MediaURL.fileObject(url)?.object, MediaDispatcher.shared.isGone(object) { return nil }
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            if Task.isCancelled { return nil }
        }
        return await load(url)
    }

    private static func fitted(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }

    /// Over the thumbnail without a blink.
    @MainActor static func sharpen(_ view: UIImageView, with image: UIImage) {
        guard view.image != nil, view.window != nil, !UIAccessibility.isReduceMotionEnabled else { view.image = image; return }
        UIView.transition(with: view, duration: 0.18, options: [.transitionCrossDissolve, .allowUserInteraction]) { view.image = image }
    }
}
