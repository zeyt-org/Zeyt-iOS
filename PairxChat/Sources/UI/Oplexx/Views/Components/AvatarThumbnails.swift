import UIKit

/// People's and groups' photos as small as the circles they are drawn in, apart from the chat's photos (ImageCache): at
/// their full size the two pushed each other out, and a face scrolled back into view was decoded again. Gone with the
/// account and on a memory warning.
enum AvatarThumbnails {
    private static let cache: NSCache<TextCacheKey, UIImage> = {
        let cache = NSCache<TextCacheKey, UIImage>()
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()
    /// The same person's photo in many rows at once is decoded once.
    @MainActor private static var decoding: [TextCacheKey: Task<UIImage?, Never>] = [:]

    static func clear() { cache.removeAllObjects() }

    @MainActor private static func step(_ side: CGFloat) -> Int { AvatarThumbnail.step(Int((side * UIScreen.main.scale).rounded(.up))) }
    private static func key(_ address: String, _ pixels: Int) -> TextCacheKey { TextCacheKey(address, [pixels]) }

    /// The photo for a circle of `side` points: decoded for it, or for a larger one.
    @MainActor static func held(_ address: String, side: CGFloat) -> UIImage? {
        let pixels = step(side)
        for size in [pixels] + AvatarThumbnail.steps.filter({ $0 > pixels }) {
            if let image = cache.object(forKey: key(address, size)) { return image }
        }
        return nil
    }
    /// The photo from a smaller circle, to show while it is decoded for this one.
    @MainActor static func smaller(_ address: String, side: CGFloat) -> UIImage? {
        let pixels = step(side)
        for size in AvatarThumbnail.steps.reversed() where size < pixels {
            if let image = cache.object(forKey: key(address, size)) { return image }
        }
        return nil
    }

    /// Decoded off the main thread and kept. `data`: the photo's file; nil when the address itself holds it (a data URL).
    @MainActor static func decode(_ address: String, side: CGFloat, data: Data?) async -> UIImage? {
        let pixels = step(side), place = key(address, pixels), account = PairxChatMedia.account
        if let running = decoding[place] { return await running.value }
        let task = Task.detached(priority: .userInitiated) { picture(address, pixels, data) }
        decoding[place] = task
        let image = await task.value
        decoding[place] = nil
        // Not kept when the account changed meanwhile: the cache is the next one's.
        if let image, account == PairxChatMedia.account { keep(image, place) }
        return image
    }
    /// The photo a data URL holds, decoded at once: for the first show of a screen, which must not start with initials.
    @MainActor static func now(_ address: String, side: CGFloat) -> UIImage? {
        let pixels = step(side)
        guard let image = picture(address, pixels, nil) else { return nil }
        keep(image, key(address, pixels))
        return image
    }

    private static func picture(_ address: String, _ pixels: Int, _ data: Data?) -> UIImage? {
        guard let bytes = data ?? AvatarThumbnail.bytes(of: address), let picture = AvatarThumbnail.image(bytes, side: pixels) else { return nil }
        let image = UIImage(cgImage: picture)
        return image.preparingForDisplay() ?? image
    }
    private static func keep(_ image: UIImage, _ place: TextCacheKey) {
        cache.setObject(image, forKey: place, cost: Int(image.size.width * image.size.height * 4))
    }
}
