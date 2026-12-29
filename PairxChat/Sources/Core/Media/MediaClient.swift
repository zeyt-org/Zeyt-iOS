import Foundation

/// Limits parallel attachment traffic: the server allows one request per second with a burst of ten on the attachment paths.
actor AsyncSemaphore {
    private let limit: Int
    private var count = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    init(limit: Int) { self.limit = limit }
    func acquire() async {
        if count < limit { count += 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func release() {
        if waiters.isEmpty { count = max(0, count - 1) } else { waiters.removeFirst().resume() }
    }
}

public enum DownloadKind: Equatable, Sendable {
    /// JPEG with the given byte limit (previews 128 KiB, photos 2 MiB).
    case jpeg(max: Int)
    /// Raw bytes; `exact` must equal the attachment metadata size.
    case bytes(max: Int, exact: Int64?)
}

/// The share (0…1) of an upload's body sent so far, reported in whole per cent steps from the transport's queue.
public typealias UploadProgress = @Sendable (Double) -> Void

/// Uploads and downloads with the chat ticket, pinned to the socket host, without redirects or cookies.
/// Port of src/chat/photos.ts and media.ts plus PairxMediaTransport's response checks.
@MainActor public final class MediaClient {
    public let tickets: TicketCache
    private let transport: MediaTransport
    private let dispatcher: MediaDispatcher
    /// For what is no attachment (a group's photo, a link's picture): the dispatcher does not count those.
    private let semaphore: AsyncSemaphore
    private var inFlight: [URL: Task<Data, Error>] = [:]
    private var base: URL?

    public init(tickets: TicketCache, maxConcurrent: Int = 4, transport: MediaTransport = URLSessionMediaTransport(), dispatcher: MediaDispatcher = .shared) {
        self.tickets = tickets; self.transport = transport; self.dispatcher = dispatcher; semaphore = AsyncSemaphore(limit: maxConcurrent)
    }

    /// The HTTP origin for attachments, known once a ticket has been issued.
    public var origin: URL? { base }

    /// Establish the attachment origin before the first upload or download.
    public func prepare() async throws -> ChatTicket { try await auth().ticket }

    private func auth() async throws -> (ticket: ChatTicket, base: URL) {
        let ticket = try await tickets.cached()
        let base = try MediaURL.base(from: ticket.url)
        self.base = base
        return (ticket, base)
    }

    /// `allowed` is asked last, once nothing is waited for any more: what it throws keeps the bytes here. The file goes as it is,
    /// for the server to read (ChatStore+Uploads.swift).
    public func uploadPhoto(id: String, conversation: String, jpeg: Data, progress: UploadProgress? = nil, allowed: @MainActor () throws -> Void) async throws {
        guard MediaValidation.isJPEG(jpeg), jpeg.count <= MediaLimits.photoBytes else { throw ChatError.server(code: 0, message: Strings.Media.badPhoto, reason: ChatError.lasting) }
        let (ticket, base) = try await auth()
        var components = URLComponents(url: try MediaURL.photo(base: base, id: id), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "conversation_id", value: conversation)]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "PUT"
        request.setValue("Bearer " + ticket.ticket, forHTTPHeaderField: "Authorization")
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        AppLanguage.tell(&request)
        request.timeoutInterval = 45
        try allowed()
        dispatcher.upload(true)
        defer { dispatcher.upload(false) }
        let (data, status) = try await transport.perform(request, body: jpeg, progress: progress)
        guard status == 200 else { throw uploadError(status, photo: true) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["photo_id"] as? String == id else { throw ChatError.server(code: 502, message: Strings.Media.badUploadResponse) }
    }

    public func uploadMedia(_ media: MediaDraft, conversation: String, progress: UploadProgress? = nil, allowed: @MainActor () throws -> Void) async throws {
        // A big file only goes to the media storage (EncryptedMedia).
        if media.file != nil { throw ChatError.server(code: 413, message: Strings.Media.attachmentTooBigLimit) }
        if media.kind == .voice && media.bytes.count > MediaLimits.voiceBytes { throw ChatError.server(code: 0, message: Strings.Media.voiceTooBig, reason: ChatError.lasting) }
        if media.bytes.isEmpty || media.bytes.count > MediaLimits.mediaBytes { throw ChatError.server(code: 0, message: Strings.Media.maxSize, reason: ChatError.lasting) }
        let name = try MediaValidation.safeMediaName(media.name)
        var body = media.bytes
        if media.kind == .video || media.kind == .videoCircle {
            let source = try MediaSending.write(media.bytes)
            defer { try? FileManager.default.removeItem(at: source) }
            if let made = try await MediaSending.video(source, quickTime: name.lowercased().hasSuffix(".mov")) {
                defer { try? FileManager.default.removeItem(at: made) }
                body = try Data(contentsOf: made)
            }
        }
        let (ticket, base) = try await auth()
        var components = URLComponents(url: try MediaURL.media(base: base, id: media.id), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "conversation_id", value: conversation), URLQueryItem(name: "name", value: name), URLQueryItem(name: "kind", value: media.kind.rawValue)]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "PUT"
        request.setValue("Bearer " + ticket.ticket, forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        AppLanguage.tell(&request)
        request.timeoutInterval = 90
        try allowed()
        dispatcher.upload(true)
        defer { dispatcher.upload(false) }
        let (data, status) = try await transport.perform(request, body: body, progress: progress)
        guard status == 200 else { throw uploadError(status, photo: false) }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["media_id"] as? String == media.id else { throw ChatError.server(code: 502, message: Strings.Media.badUploadResponse) }
    }

    private func uploadError(_ status: Int, photo: Bool) -> ChatError {
        switch status {
        case 413: return .server(code: 413, message: photo ? Strings.Media.photoTooBig : Strings.Media.attachmentTooBigLimit)
        case 400: return .server(code: 400, message: photo ? Strings.Media.photoUploadFailed : Strings.Media.attachmentUnreadable)
        case 404: return .server(code: 404, message: photo ? Strings.Media.photoUnavailable : Strings.Media.attachmentUnavailable)
        case 429: return .server(code: 429, message: Strings.Media.busy)
        default: return .server(code: status, message: photo ? Strings.Media.photoUploadFailed : Strings.Media.attachmentUploadFailed)
        }
    }

    /// Downloads an attachment in its turn (MediaDispatcher); identical URLs share one request. At most `maxConcurrent`
    /// other pictures of the server come at a time.
    public func download(_ url: URL, kind: DownloadKind) async throws -> Data {
        if let task = inFlight[url] { return try await task.value }
        let task = Task { [weak self] () throws -> Data in
            guard let self else { throw ChatError.cancelled }
            if MediaURL.isAttachment(url) {
                return try await self.dispatcher.run(small: MediaURL.isPreview(url)) { try await self.fetch(url, kind: kind) }
            }
            await self.semaphore.acquire()
            defer { Task { await self.semaphore.release() } }
            return try await self.fetch(url, kind: kind)
        }
        inFlight[url] = task
        defer { inFlight[url] = nil }
        return try await task.value
    }

    private func fetch(_ url: URL, kind: DownloadKind) async throws -> Data {
        var attempt = 0
        while true {
            let (ticket, base) = try await auth()
            guard MediaURL.isPrivate(url, base: base) else { throw ChatError.server(code: 0, message: Strings.Media.badUploadAddress) }
            var request = URLRequest(url: url)
            request.setValue("Bearer " + ticket.ticket, forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 30
            let (data, status) = try await transport.perform(request, body: nil)
            if status == 429 && attempt < 3 {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(pow(2, Double(attempt - 1)) * 1_000_000_000))
                continue
            }
            if status == 401 { tickets.invalidate() }
            guard status == 200 else { throw ChatError.server(code: status, message: status == 404 ? Strings.Media.attachmentUnavailable : Strings.Media.attachmentUploadFailed) }
            switch kind {
            case .jpeg(let max):
                guard MediaValidation.isJPEG(data), data.count <= max else { throw ChatError.server(code: 502, message: Strings.Media.badUploadResponse) }
            case .bytes(let max, let exact):
                guard !data.isEmpty, data.count <= max, exact.map({ Int64(data.count) == $0 }) ?? true else { throw ChatError.server(code: 502, message: Strings.Media.incomplete) }
            }
            return data
        }
    }

    public func cancelAll() { inFlight.values.forEach { $0.cancel() }; inFlight.removeAll(); transport.cancelAll() }
}

public protocol MediaTransport: AnyObject, Sendable {
    func perform(_ request: URLRequest, body: Data?) async throws -> (Data, Int)
    /// An upload that reports how much of its body has been sent.
    func perform(_ request: URLRequest, body: Data?, progress: UploadProgress?) async throws -> (Data, Int)
    func cancelAll()
}
public extension MediaTransport {
    func perform(_ request: URLRequest, body: Data?, progress: UploadProgress?) async throws -> (Data, Int) { try await perform(request, body: body) }
}

/// A task's own delegate that only counts the bytes sent: redirects and the rest stay with the session's delegate,
/// which refuses them.
private final class UploadProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: UploadProgress
    private var last = -1.0
    init(_ report: @escaping UploadProgress) { self.report = report }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let fraction = min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend))
        // A 10 MB file goes out in hundreds of chunks: whole per cent steps are enough for a ring.
        guard fraction - last >= 0.01 || (fraction == 1 && last < 1) else { return }
        last = fraction
        report(fraction)
    }
}

/// Ephemeral session: no cookies, no cache, no redirects, four connections per host.
public final class URLSessionMediaTransport: NSObject, MediaTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession!
    public override init() { super.init(); session = makeSession() }
    private func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false; configuration.httpCookieStorage = nil; configuration.urlCache = nil
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.timeoutIntervalForRequest = 90
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    public func perform(_ request: URLRequest, body: Data?) async throws -> (Data, Int) { try await perform(request, body: body, progress: nil) }
    public func perform(_ request: URLRequest, body: Data?, progress: UploadProgress?) async throws -> (Data, Int) {
        let current: URLSession = lock.withLock { session }
        let (data, response): (Data, URLResponse) = try await ServerRoute.shared.send(request) { request in
            if let body { return try await current.upload(for: request, from: body, delegate: progress.map(UploadProgressDelegate.init)) }
            return try await current.data(for: request)
        }
        guard let http = response as? HTTPURLResponse else { throw ChatError.transport(Strings.Media.badUploadResponse) }
        guard data.count <= MediaLimits.mediaBytes else { throw ChatError.server(code: 502, message: Strings.Media.attachmentTooBig) }
        return (data, http.statusCode)
    }
    public func cancelAll() {
        let previous: URLSession = lock.withLock { let old = session!; session = makeSession(); return old }
        previous.invalidateAndCancel()
    }
}
