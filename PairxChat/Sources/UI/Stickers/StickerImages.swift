import UIKit

/// The pictures of stickers people make: `/stickers/file/{file}.png` from the
/// Pairx origin, kept on the device by the file's id — a file never changes, so it is loaded once. Loads go through an
/// ephemeral session without cookies; the demonstration draws each picture from the sticker's emoji instead.
@MainActor enum StickerImages {
    /// The demonstration: nothing is loaded.
    static var demo = false
    private static let memory: NSCache<NSString, UIImage> = { let c = NSCache<NSString, UIImage>(); c.countLimit = 300; c.totalCostLimit = 48 * 1024 * 1024; return c }()
    private static var running: [String: Task<UIImage?, Never>] = [:]
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()
    private static let directory: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let directory = caches.appendingPathComponent("pairx-stickers/files-v1", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    /// Counted by the memory the decoded picture takes.
    private static func hold(_ image: UIImage, _ file: String) {
        memory.setObject(image, forKey: file as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
    }

    /// The picture if it is in memory already, for a cell to show without a flash.
    static func cached(_ sticker: StickerRef) -> UIImage? {
        guard let file = sticker.file else { return nil }
        return memory.object(forKey: file as NSString)
    }

    static func image(_ sticker: StickerRef) async -> UIImage? {
        guard StickerCatalog.isMade(sticker), let file = sticker.file else { return nil }
        if let image = memory.object(forKey: file as NSString) { return image }
        if demo {
            let image = kept[file] ?? bundled(file) ?? drawn(sticker.emoji)
            hold(image, file)
            return image
        }
        if let task = running[file] { return await task.value }
        let task = Task<UIImage?, Never> {
            let path = directory.appendingPathComponent(file + ".png")
            if let data = try? Data(contentsOf: path), let image = await decoded(data) { return image }
            guard let url = URL(string: "/stickers/file/\(file).png", relativeTo: PairxServer.origin),
                  let (data, response) = try? await ServerRoute.shared.send(URLRequest(url: url), { try await session.data(for: $0) }), (response as? HTTPURLResponse)?.statusCode == 200,
                  let image = await decoded(data) else { return nil }
            try? data.write(to: path, options: .atomic)
            return image
        }
        running[file] = task
        let image = await task.value
        running[file] = nil
        if let image { hold(image, file) }
        return image
    }

    /// Where a made sticker's PNG goes: the server, or nowhere in the demonstration.
    static var uploader: StickerUploading { demo ? DemoStickerUploader() : StickerHTTPUploader(origin: PairxServer.origin) }

    /// A sticker just made: shown at once from the PNG it was made of, without loading it back.
    static func remember(file: String, png: Data) {
        guard let image = UIImage(data: png) else { return }
        hold(image, file)
        if demo { kept[file] = image } else { try? png.write(to: directory.appendingPathComponent(file + ".png"), options: .atomic) }
    }
    /// The demonstration's made stickers stay for the session (the cache may let go of them).
    private static var kept: [String: UIImage] = [:]

    /// The demonstration's video stickers' first frames (DemoStickerSets.videos).
    private static func bundled(_ file: String) -> UIImage? {
        guard let name = DemoStickerSets.videos[file],
              let url = Bundle.main.url(forResource: "sticker-\(name)", withExtension: "png", subdirectory: "PairxDemo") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    /// Decoded off the main thread, so a scrolled grid stays smooth.
    private nonisolated static func decoded(_ data: Data) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { UIImage(data: data)?.preparingForDisplay() }.value
    }

    /// Files on the device: «Очистить кэш» and sign-out remove them with the rest.
    static func clear() {
        memory.removeAllObjects()
        kept.removeAll()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    /// The demonstration's sticker: the emoji large, cut out with a white outline, as a made sticker looks.
    private static func drawn(_ emoji: String) -> UIImage {
        let side: CGFloat = 256
        let format = UIGraphicsImageRendererFormat(); format.scale = 2
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            let font = UIFont.systemFont(ofSize: side * 0.62)
            let text = NSAttributedString(string: emoji, attributes: [.font: font])
            let size = text.size()
            let origin = CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2)
            let glyph = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in text.draw(at: origin) }
            // The outline: the glyph's silhouette in white, drawn around it.
            let white = glyph.withTintColor(.white, renderingMode: .alwaysOriginal)
            context.cgContext.setShadow(offset: CGSize(width: 0, height: 3), blur: 8, color: UIColor.black.withAlphaComponent(0.18).cgColor)
            for angle in stride(from: 0.0, to: 2 * Double.pi, by: Double.pi / 8) {
                white.draw(at: CGPoint(x: cos(angle) * 7, y: sin(angle) * 7))
            }
            context.cgContext.setShadow(offset: .zero, blur: 0)
            glyph.draw(at: .zero)
        }
    }
}

/// The demonstration keeps a made sticker on the device under a new file id.
struct DemoStickerUploader: StickerUploading {
    func put(_ body: Data, ticket: StickerUploadTicket) async throws -> String {
        try await Task.sleep(nanoseconds: ticket.isVideo ? 1_200_000_000 : 400_000_000)
        let file = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        if ticket.isVideo { await MainActor.run { _ = DemoStickerSets.madeVideos.insert(file) } }
        return file
    }
}
