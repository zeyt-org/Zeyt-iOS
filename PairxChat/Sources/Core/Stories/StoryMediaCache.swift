import Foundation

/// Story files on the device: kept by the file's key, not by the signed
/// link (which changes every hour), trimmed oldest-first beyond a size limit. Loads go through an ephemeral session
/// without cookies or redirects, and only to the stories origin; a demo gives local files and never loads.
public actor StoryMediaCache {
    public static let limitBytes: Int64 = 300 * 1024 * 1024

    private let directory: URL
    private let origin: URL?
    private let session: URLSession
    private let media: EncryptedMedia
    private let autoload: MediaAutoload
    /// Moves with every sign-out: what was on its way for the last account is not kept.
    private var account = 0
    private var written: Int64 = 0
    /// What is loaded ahead, the last asked for at the end. The dispatcher decides when each goes.
    private var ahead: [(key: String, wish: FetchWish, task: Task<Void, Never>)] = []
    private static let aheadAtMost = 10

    /// `origin` nil accepts only local files (the demo).
    public init(directory: URL, origin: URL?) { self.init(directory: directory, origin: origin, media: .shared) }
    init(directory: URL, origin: URL?, media: EncryptedMedia, autoload: MediaAutoload = .shared) {
        self.directory = directory
        self.origin = origin
        self.media = media
        self.autoload = autoload
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func path(_ key: String) -> URL {
        var safe = key.filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" }
        while safe.hasPrefix(".") { safe.removeFirst() }
        return directory.appendingPathComponent(safe.isEmpty || safe == "." || safe == ".." ? "file" : safe)
    }

    /// The file if it is already here.
    public func cached(key: String) -> URL? {
        let file = path(key)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return file
    }

    /// The kept file for one whose turn to load it has come: another may have brought it meanwhile.
    private func here(_ key: String) -> @Sendable () -> URL? {
        let file = path(key)
        return { FileManager.default.fileExists(atPath: file.path) ? file : nil }
    }

    /// Whether the file is here, without opening it.
    public func has(url link: String, key: String) -> Bool {
        URL(string: link)?.isFileURL == true || FileManager.default.fileExists(atPath: path(key).path)
    }

    /// The file, loaded once however many ask for it at the same time.
    public func file(url link: String, key: String) async throws -> URL {
        if link.hasPrefix("zeyt-story:") { return try await storageFile(link, key: key) }
        guard let url = URL(string: link) else { throw ChatError.transport(Strings.Story.badLink) }
        if url.isFileURL { return url }
        if let file = cached(key: key) { return file }
        guard let origin, url.scheme == origin.scheme, Brand.sameServer(url.host, origin.host), url.path.hasPrefix("/stories/media/") else {
            throw ChatError.transport(Strings.Story.badLink)
        }
        let session = session, account = account
        return try await media.dispatcher.file("story:" + key, fetch: { _ in
            // Checked on its canonical address above; loaded the chosen way (ServerRoute).
            let (temporary, response) = try await ServerRoute.shared.send(URLRequest(url: url)) { try await session.download(for: $0) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                try? FileManager.default.removeItem(at: temporary)
                throw ChatError.server(code: (response as? HTTPURLResponse)?.statusCode ?? 0, message: Strings.Story.unavailableDot)
            }
            return temporary
        }, here: here(key)) { try await self.keep($0, key: key, account: account) }
    }

    /// A file just loaded put in its place. Asked for by several at once it is kept once.
    private func keep(_ file: URL, key: String, account: Int) throws -> URL {
        guard account == self.account else { try? FileManager.default.removeItem(at: file); throw CancellationError() }
        let target = path(key)
        if cached(key: key) != nil { try? FileManager.default.removeItem(at: file); return target }
        do { try FileManager.default.moveItem(at: file, to: target) } catch { try? FileManager.default.removeItem(at: file); throw error }
        count(target)
        return target
    }

    /// A file just loaded, by either way: every 20 MB of them the cache is trimmed.
    func count(_ file: URL) {
        written += (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
        if written > 20 * 1024 * 1024 { written = 0; trim() }
    }

    /// A file of the media storage (StoryMedia.file): downloaded by a link of the stories service, checked and
    /// decrypted by EncryptedMedia, and kept here decrypted, as the other story files are.
    private func storageFile(_ link: String, key: String) async throws -> URL {
        if let file = cached(key: key) { return file }
        let object = String(key.split(separator: ".").first ?? "")
        guard ChatIDs.isUUID(object) else { throw ChatError.transport(Strings.Story.badLink) }
        let account = account
        return try await media.open(object, here: here(key)) { try await self.keep($0, key: key, account: account) }
    }

    /// Loads ahead without waiting; failures are ignored (the viewer loads again when it gets there). The latest asked for go
    /// first; the oldest still waiting are dropped. Each comes only while the rules let it as what it is (MediaAutoload); one that
    /// is on its way already becomes as urgent as it is wanted now.
    public func prefetch(_ files: [Ahead], want: FetchWant = .next) {
        for file in files { if let known = ahead.first(where: { $0.key == file.key }), known.wish.want < want { known.wish.want = want } }
        // The first of them is needed soonest: it is asked for last.
        for file in files.reversed() where !file.key.isEmpty && !has(url: file.url, key: file.key) && !ahead.contains(where: { $0.key == file.key }) {
            let wish = FetchWish(want)
            let task = FetchWish.$current.withValue(wish) { Task { await self.loadAhead(file) } }
            ahead.append((key: file.key, wish: wish, task: task))
        }
        while ahead.count > Self.aheadAtMost { ahead.removeFirst().task.cancel() }
    }
    private func loadAhead(_ asked: Ahead) async {
        _ = try? await autoload.whileAllowed(asked.what, size: asked.size) { try await self.file(url: asked.url, key: asked.key) }
        // One dropped for later ones may have been asked for again.
        ahead.removeAll { $0.key == asked.key && $0.wish === FetchWish.current }
    }

    /// A file to load before its story is opened: what it is for the rules, and its bytes when they are known.
    public struct Ahead: Equatable, Sendable {
        public let url: String, key: String
        public let what: MediaWhat
        public let size: Int64?
        public init(url: String, key: String, what: MediaWhat, size: Int64?) { self.url = url; self.key = key; self.what = what; self.size = size }
    }

    /// Oldest files go until the cache fits its limit.
    public func trim(limit: Int64 = StoryMediaCache.limitBytes) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { file -> (URL, Date, Int64)? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return (file, values.contentModificationDate ?? .distantPast, Int64(values.fileSize ?? 0))
        }
        var total = entries.reduce(0) { $0 + $1.2 }
        entries.sort { $0.1 < $1.1 }
        for (file, _, size) in entries where total > limit {
            try? FileManager.default.removeItem(at: file)
            total -= size
        }
    }

    /// Sign-out: the files of this account go.
    public func clear() {
        account += 1
        ahead.forEach { $0.task.cancel() }
        ahead = []
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
}
