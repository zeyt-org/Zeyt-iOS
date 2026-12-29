import Foundation
import StickerVideo

/// Video stickers' clips: `/stickers/file/{file}.webm` from the Pairx origin,
/// kept on the device beside the pictures by the file's id — a file never changes, so it is loaded once — and parsed off
/// the main thread. The demonstration reads its few clips from the app (assets/demo/stickers) and loads nothing.
@MainActor enum StickerVideos {
    /// The demonstration: clips come from the app's bundle.
    static var demo = false
    private static let memory: NSCache<NSString, Box> = { let c = NSCache<NSString, Box>(); c.countLimit = 40; return c }()
    private static var running: [String: Task<WebMClip?, Never>] = [:]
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

    final class Box {
        let clip: WebMClip
        init(_ clip: WebMClip) { self.clip = clip }
    }

    static func cached(_ sticker: StickerRef) -> WebMClip? {
        guard sticker.video, let file = sticker.file else { return nil }
        return memory.object(forKey: file as NSString)?.clip
    }

    static func clip(_ sticker: StickerRef) async -> WebMClip? {
        guard sticker.video, StickerCatalog.isMade(sticker), let file = sticker.file else { return nil }
        if let box = memory.object(forKey: file as NSString) { return box.clip }
        if let task = running[file] { return await task.value }
        let task = Task<WebMClip?, Never> {
            let path = directory.appendingPathComponent(file + ".webm")
            if demo {
                if let clip = kept[file] { return clip }
                guard let name = DemoStickerSets.videos[file],
                      let url = Bundle.main.url(forResource: "sticker-\(name)", withExtension: "webm", subdirectory: "PairxDemo"),
                      let data = try? Data(contentsOf: url) else { return nil }
                return await parsed(data)
            }
            if let data = try? Data(contentsOf: path), let clip = await parsed(data) { return clip }
            guard let url = URL(string: "/stickers/file/\(file).webm", relativeTo: PairxServer.origin),
                  let (data, response) = try? await ServerRoute.shared.send(URLRequest(url: url), { try await session.data(for: $0) }),
                  (response as? HTTPURLResponse)?.statusCode == 200, let clip = await parsed(data) else { return nil }
            try? data.write(to: path, options: .atomic)
            return clip
        }
        running[file] = task
        let clip = await task.value
        running[file] = nil
        if let clip { memory.setObject(Box(clip), forKey: file as NSString) }
        return clip
    }

    /// A sticker just made: its clip at once, without loading it back.
    static func remember(file: String, webm: Data) {
        guard let clip = try? WebMClip(webm) else { return }
        memory.setObject(Box(clip), forKey: file as NSString)
        if demo { kept[file] = clip }
        if !demo { try? webm.write(to: directory.appendingPathComponent(file + ".webm"), options: .atomic) }
    }

    /// «Очистить кэш» and sign-out: the files go with the pictures' (StickerImages.clear removes the directory).
    static func clear() {
        memory.removeAllObjects()
        kept.removeAll()
    }
    /// The demonstration's made stickers stay for the session (the cache may let go of them).
    private static var kept: [String: WebMClip] = [:]

    private nonisolated static func parsed(_ data: Data) async -> WebMClip? {
        await Task.detached(priority: .userInitiated) { try? WebMClip(data) }.value
    }
}
