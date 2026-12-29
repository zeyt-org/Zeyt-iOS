import UIKit
import AVFoundation

/// The server the app talks to: production unless the Info.plist names another origin, by the rule of the sign-in client
/// (AppSession.production) — HTTPS, or plain HTTP on this Mac's loopback in a Debug build. Media and stories follow it,
/// so a build pointed elsewhere does not mix servers.
enum PairxServer {
    static let origin: URL = resolve(Bundle.main.object(forInfoDictionaryKey: "PairxAPIURL") as? String)

    static func resolve(_ value: String?) -> URL {
        let production = URL(string: Brand.api)!
        guard let value, let parts = URLComponents(string: value), let scheme = parts.scheme?.lowercased(), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil, parts.path.isEmpty || parts.path == "/" else { return production }
        #if DEBUG
        let loopback = ["127.0.0.1", "localhost", "::1"].contains(host)
        #else
        let loopback = false
        #endif
        guard scheme == "https" || (scheme == "http" && loopback) else { return production }
        var origin = URLComponents()
        origin.scheme = scheme; origin.host = host; origin.port = parts.port
        return origin.url ?? production
    }

    /// Whether `url` is on this server: the same scheme, host and port (a missing port is the scheme's default).
    static func owns(_ url: URL) -> Bool {
        func port(_ url: URL) -> Int? { url.port ?? (url.scheme == "https" ? 443 : url.scheme == "http" ? 80 : nil) }
        return url.scheme == origin.scheme && Brand.sameServer(url.host, origin.host) && port(url) == port(origin)
    }
}

/// Only a chat ticket enters this module; university and refresh credentials stay in Pairx.
enum PairxChatMedia {
    static let baseURL = PairxServer.origin
    private static let lock = NSLock()
    private static var storedTicket: String?
    private static var storedAccount = ""
    private static var storedDemoDirectory: URL?
    static var demoDirectory: URL? {
        get { lock.withLock { storedDemoDirectory } }
        set { lock.withLock { storedDemoDirectory = newValue } }
    }
    static var ticket: String? {
        get { lock.withLock { storedTicket } }
        set { lock.withLock { storedTicket = newValue } }
    }
    static var account: String {
        get { lock.withLock { storedAccount } }
        set { lock.withLock { storedAccount = newValue } }
    }
    static let session = PairxMediaTransport()
    static func configure(account: String, ticket: String) {
        if self.account != account {
            demoDirectory = nil
            // The keys and links of the last account's files of the media storage go with it.
            EncryptedMedia.shared.forget()
            // So does what was half downloaded; at a launch there is no last account, and the downloads go on.
            if !self.account.isEmpty { EncryptedMedia.erasePartials() }
            session.cancel(); self.account = account
            AvatarThumbnails.clear()
            Task { await ImageCache.shared.clear() }
            Task { @MainActor in AttachmentStore.shared.switched(to: account) }
            // The network is known by the time the first chat opens (MediaAutoload).
            _ = UnmeteredNetwork.shared
            // An account in (at launch, too): media past «Хранить медиа» or the size limit go.
            MediaCache.shared.trimSoon()
        }
        self.ticket = ticket.isEmpty ? nil : ticket
    }
    static func reset(account: String) {
        guard self.account == account else { return }
        session.cancel(); self.account = ""; ticket = nil
        EncryptedMedia.shared.forget()
        EncryptedMedia.erasePartials()
        ChatStore.forgetRecentInlineBots(account: account)
        demoDirectory = nil
        AvatarThumbnails.clear()
        Task { await ImageCache.shared.clear() }
        // Files and videos downloaded for this account go with it, as its other pictures do.
        Task { @MainActor in
            AttachmentStore.shared.erase(account: account)
            VideoCircleLibrary.shared.erase(account: account)
        }
        ChatMessageCell.eraseImageSizes()
        ChatMessageCell.eraseBodies()
    }
}
final class PairxMediaTransport: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var underlying: URLSession!
    override init() { super.init(); underlying = makeSession() }
    private var currentSession: URLSession { lock.withLock { underlying } }
    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false; config.httpCookieStorage = nil; config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }
    func cancel() {
        let previous: URLSession = lock.withLock { let old = underlying!; underlying = makeSession(); return old }
        previous.invalidateAndCancel()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    /// Chat media bytes: from the phone when they were downloaded before (MediaCache), else from the server, and then
    /// kept. Photos and previews are always kept; other media when the caller says as what (`keep`: a voice message, a
    /// round video). Everything else (an export of a photo the viewer holds) is only fetched.
    func data(for request: URLRequest, keep: AttachmentFiles.Kind? = nil) async throws -> (Data, URLResponse) {
        if let url = request.url, AttachmentURL.isEncrypted(url) { return try await encryptedData(url, keep: keep) }
        if let url = request.url, AttachmentURL.isDemo(url) {
            let data = try Data(contentsOf: url)
            return (data, URLResponse(url: url, mimeType: nil, expectedContentLength: data.count, textEncodingName: nil))
        }
        guard let url = request.url, AttachmentURL.isPrivate(url),
              URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "pairx_session" })?.value == PairxChatMedia.account,
              request.value(forHTTPHeaderField: "Authorization") != nil else { throw URLError(.userAuthenticationRequired) }
        let picture = url.path.hasPrefix("/chat/photos/") || url.path.hasSuffix("/preview")
            || URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "preview" && $0.value == "1" }) == true
        let kind = keep ?? (picture ? .photos : nil)
        if kind != nil, let kept = MediaCache.shared.data(for: url) {
            return (kept, URLResponse(url: url, mimeType: picture ? "image/jpeg" : nil, expectedContentLength: kept.count, textEncodingName: nil))
        }
        let account = PairxChatMedia.account
        // Checked on its canonical address above; sent the chosen way (ServerRoute).
        let session = currentSession
        let fetch: @Sendable () async throws -> (Data, URLResponse) = { try await ServerRoute.shared.send(request) { try await session.data(for: $0) } }
        // A message's own attachments take their turn; a group's photo or a link's picture is not the dispatcher's matter.
        let (data, response) = try await (MediaURL.isAttachment(url) ? MediaDispatcher.shared.run(small: MediaURL.isPreview(url), fetch) : fetch())
        guard account == PairxChatMedia.account, !Task.isCancelled else { throw CancellationError() }
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 10 * 1024 * 1024 else { throw URLError(.badServerResponse) }
        if url.path.hasPrefix("/chat/photos/") || url.path.hasSuffix("/preview") {
            let maximum = url.path.hasSuffix("/preview") || URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "preview" && $0.value == "1" }) == true ? 131072 : 2 * 1024 * 1024
            guard (response as? HTTPURLResponse)?.mimeType == "image/jpeg", data.count <= maximum,
                  data.starts(with: [0xff, 0xd8, 0xff]) else { throw URLError(.cannotDecodeContentData) }
        }
        if let kind { MediaCache.shared.store(data, for: url, kind: kind, account: account) }
        return (data, response)
    }

    /// A chat file or video written to disk as it comes, with its share done (0…1) told to `progress` — under the same
    /// rules as `data(for:)`: this account's private media with the ticket, no redirect, 200 and at most 10 MiB. `place`
    /// gets a temporary file and moves it into the cache (AttachmentStore).
    func download(for request: URLRequest, progress: @escaping @Sendable (Double) -> Void, place: @Sendable (URL) throws -> URL) async throws -> URL {
        if let url = request.url, AttachmentURL.isEncrypted(url) {
            let (object, _) = try AttachmentURL.encryptedObject(url)
            return try await EncryptedMedia.shared.open(object.object, progress: progress, here: MediaCache.shared.here(url, account: PairxChatMedia.account)) { try place($0) }
        }
        if let url = request.url, AttachmentURL.isDemo(url) {
            // The demonstration downloads as the real chat does, in about a second, so its ring can be seen.
            for step in 1...8 {
                try await Task.sleep(nanoseconds: 120_000_000)
                progress(Double(step) / 8)
            }
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("pairx-demo-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: url, to: copy)
            return try place(copy)
        }
        guard let url = request.url, url.path.hasPrefix("/chat/media/"), AttachmentURL.isPrivate(url),
              URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "pairx_session" })?.value == PairxChatMedia.account,
              request.value(forHTTPHeaderField: "Authorization") != nil else { throw URLError(.userAuthenticationRequired) }
        let account = PairxChatMedia.account
        let watcher = DownloadWatcher(progress)
        let session = currentSession
        let (file, response) = try await MediaDispatcher.shared.run {
            try await ServerRoute.shared.send(request) { try await session.download(for: $0, delegate: watcher) }
        }
        watcher.stop()
        func discard() { try? FileManager.default.removeItem(at: file) }
        guard account == PairxChatMedia.account, !Task.isCancelled else { discard(); throw CancellationError() }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? .max
        guard (response as? HTTPURLResponse)?.statusCode == 200, size > 0, size <= 10 * 1024 * 1024 else { discard(); throw URLError(.badServerResponse) }
        return try place(file)
    }
}

extension PairxMediaTransport {
    /// A file of the media storage (EncryptedMedia) as `data(for:)` gives one: kept bytes, or downloaded, checked and
    /// decrypted once and kept — a photo and a thumbnail always, the rest as the caller says.
    fileprivate func encryptedData(_ url: URL, keep: AttachmentFiles.Kind?) async throws -> (Data, URLResponse) {
        let (object, picture) = try AttachmentURL.encryptedObject(url)
        let kind = keep ?? (picture ? .photos : nil)
        let mime = picture ? "image/jpeg" : object.mime
        if kind != nil, let kept = MediaCache.shared.data(for: url) {
            return (kept, URLResponse(url: url, mimeType: mime, expectedContentLength: kept.count, textEncodingName: nil))
        }
        let account = PairxChatMedia.account
        let data = try await EncryptedMedia.shared.open(object.object, here: MediaCache.shared.here(url, account: account)) { file in
            defer { try? FileManager.default.removeItem(at: file) }
            guard account == PairxChatMedia.account, !Task.isCancelled else { throw CancellationError() }
            // The bytes are the sender's file (its SHA-256 and every segment's tag were checked); what a picture is, the
            // decoder says.
            let data = try Data(contentsOf: file)
            if let kind { MediaCache.shared.store(data, for: url, kind: kind, account: account) }
            return data
        }
        return (data, URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
    }

    /// A range of a chat video as its bytes come, for the player (VideoStream): this account's private media with the
    /// ticket, 200 or 206, a file of at most 10 MiB. Also returns the whole file's length and its type.
    func stream(for request: URLRequest) async throws -> (bytes: URLSession.AsyncBytes, total: Int64, mime: String?) {
        guard let url = request.url, url.path.hasPrefix("/chat/media/"), AttachmentURL.isPrivate(url),
              URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "pairx_session" })?.value == PairxChatMedia.account,
              request.value(forHTTPHeaderField: "Authorization") != nil else { throw URLError(.userAuthenticationRequired) }
        let session = currentSession
        let (bytes, response) = try await ServerRoute.shared.send(request) { try await session.bytes(for: $0) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 || http.statusCode == 206 else { throw URLError(.badServerResponse) }
        let total = MediaRange.total(contentRange: http.value(forHTTPHeaderField: "Content-Range"))
            ?? (http.statusCode == 200 && http.expectedContentLength > 0 ? http.expectedContentLength : nil)
        guard let total, total <= 10 * 1024 * 1024 else { throw URLError(.badServerResponse) }
        return (bytes, total, http.mimeType)
    }
}

/// Follows one download's progress: the task is handed over when it is made (iOS 16), and its `Progress` is watched.
private final class DownloadWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Double) -> Void
    private var observation: NSKeyValueObservation?
    private let lock = NSLock()
    init(_ report: @escaping @Sendable (Double) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        let observation = task.progress.observe(\.fractionCompleted, options: [.new]) { [report] progress, _ in report(progress.fractionCompleted) }
        lock.withLock { self.observation = observation }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    func stop() { lock.withLock { observation?.invalidate(); observation = nil } }
}
enum AttachmentURL {
    static func isDemo(_ url: URL) -> Bool {
        guard url.isFileURL, let directory = PairxChatMedia.demoDirectory else { return false }
        return url.resolvingSymlinksInPath().deletingLastPathComponent().path == directory.resolvingSymlinksInPath().path
    }
    static func canLoad(_ url: URL) -> Bool { isPrivate(url) || isDemo(url) || isEncrypted(url) }
    /// A file of the media storage of this account (`/chat/files/<object>`): opened by EncryptedMedia, never asked of
    /// the chat server, and never with the ticket.
    static func isEncrypted(_ url: URL) -> Bool {
        PairxServer.owns(url) && MediaURL.fileObject(url) != nil && url.user == nil && url.password == nil
            && URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "pairx_session" })?.value == PairxChatMedia.account
    }
    /// What an address of the storage opens: the file, or its thumbnail for `preview=1`; and whether that is a picture.
    static func encryptedObject(_ url: URL) throws -> (object: EncryptedObject, picture: Bool) {
        guard isEncrypted(url), let (id, preview) = MediaURL.fileObject(url) else { throw URLError(.userAuthenticationRequired) }
        let object = preview ? EncryptedFiles.shared.thumbnail(of: id) : EncryptedFiles.shared.object(id)
        guard let object else { throw URLError(.fileDoesNotExist) }
        return (object, preview || object.mime.hasPrefix("image/"))
    }
    static func isPrivate(_ url: URL) -> Bool {
        PairxServer.owns(url)
        && (url.path.hasPrefix("/chat/photos/") || url.path.hasPrefix("/chat/media/"))
        && url.user == nil && url.password == nil
    }
    static func authorizedRequest(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url)
        if isPrivate(url), let ticket = PairxChatMedia.ticket {
            request.setValue("Bearer " + ticket, forHTTPHeaderField: "Authorization")
        }
        return request
    }
    /// The size its message declares, for the rules of loading by itself (MediaRules); nil when it does not say. A former photo of
    /// the chat's own server is told by none, but takes no more than the server let it.
    static func declaredSize(_ url: URL) -> Int64? {
        if isDemo(url) { return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) }
        if isEncrypted(url) { return try? encryptedObject(url).object.size }
        return isPrivate(url) && url.path.hasPrefix("/chat/photos/") ? Int64(MediaLimits.photoBytes) : nil
    }
    static func avAssetOptions(for url: URL) -> [String: Any] {
        guard let headers = authorizedRequest(url).allHTTPHeaderFields, !headers.isEmpty else { return [:] }
        return ["AVURLAssetHTTPHeaderFieldsKey": headers]
    }
}

extension UIImage {
    /// A downloaded picture decoded off the main thread before its first draw. Made lazily, an avatar or a preview was
    /// decoded on the main thread at its first draw, in the middle of a scroll, and the shared cache handed it on so.
    static func decodedForDisplay(_ data: Data) async -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        return await image.byPreparingForDisplay() ?? image
    }
}

actor ImageCache {
    static let shared = ImageCache()
    private final class Memory: @unchecked Sendable {
        let cache = NSCache<NSString, UIImage>()
        init() { cache.totalCostLimit = 32 * 1024 * 1024 }
    }
    private nonisolated let storage = Memory()
    private nonisolated var memory: NSCache<NSString, UIImage> { storage.cache }
    nonisolated func getFromMemory(_ key: String) -> UIImage? { pinned.image(key) ?? memory.object(forKey: key as NSString) }
    func get(_ key: String) -> UIImage? { getFromMemory(key) }
    func set(_ image: UIImage, for key: String, originalData: Data? = nil) {
        memory.totalCostLimit = 32 * 1024 * 1024
        memory.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
    }
    /// Puts a picture the device already holds where the cells look, without a hop to the actor.
    nonisolated func setInMemory(_ image: UIImage, for key: String) {
        memory.setObject(image, forKey: key as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
    }
    func clear() { memory.removeAllObjects() }

    /// Pictures only this device has, an album's waiting to be sent: out of the cache's reach until it goes
    /// (`keepPinned`), so that the composer and the bubble never lose them to other photos.
    private final class Pinned: @unchecked Sendable {
        private let lock = NSLock()
        private var images: [String: UIImage] = [:]
        func image(_ key: String) -> UIImage? { lock.withLock { images[key] } }
        func set(_ image: UIImage, _ key: String) { lock.withLock { images[key] = image } }
        func keep(_ keys: Set<String>) { lock.withLock { images = images.filter { keys.contains($0.key) } } }
    }
    private nonisolated let pinned = Pinned()
    nonisolated func pin(_ image: UIImage, for key: String) { pinned.set(image, key) }
    nonisolated func keepPinned(_ keys: Set<String>) { pinned.keep(keys) }
}

