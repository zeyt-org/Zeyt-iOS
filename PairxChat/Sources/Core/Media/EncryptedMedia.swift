import CryptoKit
import Foundation
import ZeytCrypto

/// Files of the media storage (proto/client/media.proto), where the server
/// has `encrypted_media`. The phone encrypts a file in the core and puts the ciphertext straight into the bucket by the
/// links the chat signs; a reader asks the chat for a link (`media_urls`), fetches the ciphertext and decrypts it with
/// the message's key, checked against its SHA-256.
///
/// The bucket is talked to by a session of its own: no chat ticket, no `Authorization`, no cookies, no redirects, only
/// the hosts `ready` named (`media_hosts`), over HTTPS (plain HTTP only to this Mac's loopback in a Debug build, for the
/// stand). Not end-to-end encryption: the key is in the message on the server.
public final class EncryptedMedia: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public static let shared = EncryptedMedia(dispatcher: .shared)

    /// Links to read objects: what `media_urls` answered, by object, and for how many seconds.
    public typealias Links = @MainActor @Sendable ([String]) async throws -> MediaURLs
    /// One operation of the chat with its answer as JSON.
    public typealias Request = @MainActor @Sendable (String, [String: Any]) async throws -> Data

    private let lock = NSLock()
    private var hosts: Set<String> = []
    private var links: Links?
    /// Links to stories' files, from the stories service (`story_media_urls`), which checks who sees the story.
    private var storyLinks: Links?
    private var known: [String: (url: URL, until: Date)] = [:]
    private var waiting: [String: [CheckedContinuation<URL, Error>]] = [:]
    private var batch: Task<Void, Never>?
    private var session: URLSession!
    /// Objects whose kept part is being added to (`ciphertext`).
    private var fetching: Set<String> = []
    var pace = PartPace()
    /// Those of them whose part goes once they have stopped (`discard`).
    private var unwanted: Set<String> = []
    /// Decides when a file is fetched, and fetches it once for all who ask for it (`open`).
    let dispatcher: MediaDispatcher

    init(dispatcher: MediaDispatcher = MediaDispatcher()) {
        self.dispatcher = dispatcher
        super.init()
        session = Self.makeSession(delegate: self)
        Self.sweep()
    }

    private static func makeSession(delegate: URLSessionTaskDelegate) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false; configuration.httpCookieStorage = nil; configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        // What the dispatcher lets go at once, and the requests of a video that plays beside them.
        configuration.httpMaximumConnectionsPerHost = MediaDispatcher.bigPlaces + MediaDispatcher.smallPlaces + 3
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }

    /// The socket is ready on a server with the storage: its hosts and how to ask for links.
    public func connect(hosts: [String], links: @escaping Links, storyLinks: Links? = nil) {
        lock.withLock { self.hosts = Set(hosts.map { $0.lowercased() }); self.links = links; self.storyLinks = storyLinks }
        // The way to the bucket is checked now, before a file needs it (BucketRoute).
        BucketRoute.shared.connected(hosts: hosts)
    }

    /// No storage on this server, or the socket is gone: no new links.
    public func disconnect() { lock.withLock { links = nil; storyLinks = nil } }

    /// How long a file waits for a connected chat to ask it for a link: a video tapped while the chat reconnects starts
    /// when it is back, and does not fail at once.
    var linksPatience: TimeInterval = 10
    /// How long a video that plays waits for a lost network before the player is told, and the step of the pauses between its tries.
    var streamPatience: TimeInterval = 60
    var streamPause: TimeInterval = 1

    private func connected(until end: Date) async {
        while Date() < end, !Task.isCancelled, lock.withLock({ links == nil && !waiting.isEmpty }) { try? await Task.sleep(nanoseconds: 100_000_000) }
    }

    /// Another account: nothing asked for the last one is answered.
    private func dropAsked() {
        let failed: [CheckedContinuation<URL, Error>] = lock.withLock {
            links = nil; storyLinks = nil
            let all = waiting.values.flatMap { $0 }
            waiting.removeAll()
            return all
        }
        failed.forEach { $0.resume(throwing: ChatError.server(code: 0, message: Strings.Media.attachmentUnavailable)) }
    }

    /// Another account is in, or none: its links and keys go, and what was downloading stops.
    public func forget() {
        dropAsked()
        dispatcher.stop()
        let previous: URLSession = lock.withLock {
            known.removeAll(); hosts.removeAll()
            let old = session!; session = Self.makeSession(delegate: self); return old
        }
        previous.invalidateAndCancel()
        EncryptedFiles.shared.forget()
        EncryptedStreams.shared.forget()
    }

    public var available: Bool { lock.withLock { links != nil && !hosts.isEmpty } }

    var currentSession: URLSession { lock.withLock { session } }
    /// A link the bucket refused (it ended): the next read asks for a new one.
    func forgetLink(_ object: String) { lock.withLock { _ = known.removeValue(forKey: object) } }

    /// Whether the phone may talk to this address of the storage at all.
    func allowed(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased(), url.user == nil, url.password == nil else { return false }
        let name = url.port.map { "\(host):\($0)" } ?? host
        guard lock.withLock({ hosts.contains(name) || hosts.contains(host) }) else { return false }
        if url.scheme == "https" { return true }
        #if DEBUG
        return url.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(host)
        #else
        return false
        #endif
    }

    /// A request for the bucket's `url` on `way`: the link itself, waiting `directPatience` at most for an answer (a
    /// download's idle time), or the same link through the relay.
    func bucketRequest(_ url: URL, way: BucketRoute.Way) throws -> URLRequest {
        switch way {
        case .direct:
            return URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: BucketRoute.shared.directPatience)
        case .relay:
            guard let relayed = BucketRoute.shared.relayed(url) else { throw BucketRoute.Unreachable() }
            return URLRequest(url: relayed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        }
    }

    /// The same for a read: a connection that says nothing for a while is given up, and the read goes on where it stopped.
    func readRequest(_ url: URL, way: BucketRoute.Way) throws -> URLRequest {
        var request = try bucketRequest(url, way: way)
        if way == .relay { request.timeoutInterval = 20 }
        request.httpShouldHandleCookies = false
        return request
    }

    // MARK: Reading

    /// A link to read the object, from those already given or in one `media_urls` with others asked meanwhile.
    func link(_ object: String) async throws -> URL {
        let now = Date()
        if let cached = lock.withLock({ known[object] }), cached.until > now { return cached.url }
        return try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                waiting[object, default: []].append(continuation)
                if batch == nil { batch = Task { [weak self] in await self?.ask() } }
            }
        }
    }

    /// Asks for every object waiting, up to 100 a time, a moment after the first: a chat opening asks for its photos
    /// in one go.
    private func ask() async {
        try? await Task.sleep(nanoseconds: 15_000_000)
        let end = Date().addingTimeInterval(linksPatience)
        while true {
            await connected(until: end)
            // The chats' objects and the stories' go to their own services: one kind a round.
            let (objects, links): ([String], Links?) = lock.withLock {
                let pending = Array(waiting.keys)
                let story = pending.first.map { EncryptedFiles.shared.isStory($0) } ?? false
                let objects = Array(pending.filter { EncryptedFiles.shared.isStory($0) == story }.prefix(100))
                if objects.isEmpty { batch = nil }
                return (objects, story ? self.storyLinks : self.links)
            }
            guard !objects.isEmpty else { return }
            var answer: Result<MediaURLs, Error>
            if let links {
                do { answer = .success(try await links(objects)) } catch {
                    // The chat is reconnecting (code 0): asked again when it is back.
                    if Date() < end, case ChatError.server(code: 0, _, _) = error, !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        continue
                    }
                    answer = .failure(error)
                }
            } else {
                answer = .failure(ChatError.server(code: 0, message: Strings.Media.attachmentUnavailable))
            }
            let resumed: [(CheckedContinuation<URL, Error>, Result<URL, Error>)] = lock.withLock {
                var out: [(CheckedContinuation<URL, Error>, Result<URL, Error>)] = []
                for object in objects {
                    let continuations = waiting.removeValue(forKey: object) ?? []
                    let result: Result<URL, Error>
                    switch answer {
                    case .success(let urls):
                        if let url = urls.urls[object] {
                            // A minute before it ends, a link is asked again.
                            known[object] = (url, Date().addingTimeInterval(max(0, urls.expiresIn - 60)))
                            result = .success(url)
                        } else {
                            result = .failure(ChatError.server(code: 404, message: Strings.Media.attachmentUnavailable))
                        }
                    case .failure(let error): result = .failure(error)
                    }
                    out += continuations.map { ($0, result) }
                }
                return out
            }
            for (continuation, result) in resumed { continuation.resume(with: result) }
        }
    }

    /// The object's ciphertext in a temporary file, with its share done told to `progress`. `given`: a link the chat
    /// already handed out with the object (a bot's file, `bot_inline_take`); one that ended is not asked for again.
    ///
    /// Both ways to the bucket are asked when the first is slow to answer (BucketRoute.read), and a download that broke off
    /// goes on from the byte it reached, for as long as the tries still bring something; what had come when they ended waits
    /// for the next call, in the next launch too, unless the file is small. So it does when those who waited have left.
    func ciphertext(_ object: EncryptedObject, url given: URL? = nil, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        // It is kept where the next try, and the next launch, finds it. One download at a time adds to that file; another of
        // the same object goes by itself.
        let big = object.size > Self.bigFrom, kept = object.size > Self.keptFrom && lock.withLock { fetching.insert(object.object).inserted }
        // Once: after that the mark may be another download's of the same object.
        var marked = kept
        func unmark() {
            guard marked else { return }
            marked = false
            lock.withLock {
                fetching.remove(object.object)
                // Under the lock: the next download makes its own file once it has the mark.
                if unwanted.remove(object.object) != nil { try? FileManager.default.removeItem(at: Self.partial(object.object)) }
            }
        }
        defer { unmark() }
        let place = kept ? Self.partial(object.object) : Self.temporary("sealed")
        // The ciphertext and then the file decrypted from it lie side by side.
        if big { try Self.room(for: 2 * object.size - (Self.byteCount(place) ?? 0), at: place) }
        let target = try DownloadFile(place, whole: big ? object.size : nil, progress: progress)
        // Content padded by a twentieth, and a tag for every segment: more than that is not what the message declared.
        let most = object.size + object.size / 15 + 4096
        do {
            var refused = given != nil, idle = 0
            while true {
                let current = currentSession, before = target.size
                let status: Int
                do {
                    let url: URL
                    if let given { url = given } else { url = try await link(object.object) }
                    guard allowed(url) else { throw ChatError.server(code: 400, message: Strings.Media.unsafeAddress) }
                    status = try await BucketRoute.shared.read({ way, lead -> Int in
                        var request = try self.readRequest(url, way: way)
                        let have = target.size, attempt = UUID()
                        if have > 0 { request.setValue(MediaRange.header(offset: have, length: nil), forHTTPHeaderField: "Range") }
                        return try await BodyFetch(lead: lead) { body, data in
                            guard max(body.total ?? 0, body.start + Int64(data.count)) <= most, target.size <= most else {
                                throw ChatError.server(code: 413, message: Strings.Media.incomplete)
                            }
                            try target.write(data, at: body.start, total: body.total, attempt: attempt)
                            return true
                        }.run(request, session: current)
                    }, status: { $0 })
                } catch let error where !Task.isCancelled && Self.passes(error, started: target.size > 0) {
                    idle = target.size > before ? 0 : idle + 1
                    // Much is here already: it is not given up for a tunnel.
                    let far = target.size >= Self.bigFrom
                    if idle > (far ? Self.idleTriesFar : 1) { throw error }
                    // The next try waits for its turn like any other download.
                    try await FetchLine.pause(far ? TimeInterval(min(idle, 10)) : 0)
                    continue
                }
                // Nothing after what is here: an earlier run was closed as it had just brought the last byte.
                let whole = status == 416 && before > 0 && Self.digest(target.url) == object.sha256
                switch status {
                case _ where whole, 200, 206:
                    target.close()
                    guard kept else { return target.url }
                    let place = Self.temporary("sealed")
                    try FileManager.default.moveItem(at: target.url, to: place)
                    return place
                case 403 where !refused:
                    // An ended link (the phone's clock, a long pause) is asked again once.
                    refused = true
                    forgetLink(object.object)
                case 416 where before > 0:
                    // The bucket has no such range: what is here is not this object's start.
                    try target.restart()
                default:
                    throw ChatError.server(code: status, message: status == 404 ? Strings.Media.attachmentUnavailable : Strings.Media.attachmentUploadFailed)
                }
            }
        } catch {
            let stopped = Task.isCancelled && FetchLine.current?.left != true
            // The storage has no such file for us, or it is another one.
            let gone = [403, 404, 413].contains((error as? ChatError)?.code ?? 0)
            guard kept, !stopped, !gone, target.size > 0 else { target.discard(); throw error }
            target.close()
            // Asked for again at once, it goes on from here: tidying the folder takes a while.
            unmark()
            trimPartials(besides: object.object)
            throw error
        }
    }

    // MARK: Big files

    /// From this size on a file is a big one: it needs room, shows its bytes and is not given up soon.
    private static let bigFrom: Int64 = 16 << 20
    /// From this size on what has come of a file is kept between tries and launches: a photo on a poor link began anew each
    /// time. A thumbnail comes in one go.
    static let keptFrom: Int64 = 256 << 10
    /// How many tries in a row may bring nothing once that much is here.
    private static let idleTriesFar = 30

    /// What has come of an object so far: its ciphertext, useless without the message.
    static func partial(_ object: String) -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-partial-" + object) }

    /// All the parts kept together take no more than this: they are only a head start.
    static let partialsLimit: Int64 = 200 << 20
    /// The oldest go. Not `newest`, whatever its size: a big video on a poor link must get to its end.
    func trimPartials(besides newest: String, limit: Int64 = EncryptedMedia.partialsLimit) {
        let folder = FileManager.default.temporaryDirectory
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        // By name first: the folder may hold tens of thousands of other files.
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(Self.partialPrefix) }
        var parts = names.compactMap { name -> (file: URL, date: Date, size: Int64)? in
            let file = folder.appendingPathComponent(name)
            guard let values = try? file.resourceValues(forKeys: keys) else { return nil }
            return (file, values.contentModificationDate ?? .distantPast, Int64(values.fileSize ?? 0))
        }
        parts.sort { $0.date < $1.date }
        var total = parts.reduce(0) { $0 + $1.size }
        for part in parts where total > limit {
            let object = String(part.file.lastPathComponent.dropFirst(Self.partialPrefix.count))
            // One stopped for something more urgent waits for its turn with what it has.
            guard object != newest, !dispatcher.waits(for: object) else { continue }
            // Looked at one by one: a download may have begun meanwhile.
            let gone = lock.withLock { () -> Bool in
                guard !fetching.contains(object) else { return false }
                try? FileManager.default.removeItem(at: part.file)
                return true
            }
            if gone { total -= part.size }
        }
    }
    private static let partialPrefix = "zeyt-partial-"

    /// The person stopped the download: what has come of it goes, unless the file is waited for elsewhere.
    public func discard(_ id: String) {
        let object = id.lowercased()
        guard !dispatcher.waits(for: object) else { return }
        // One that is just stopping removes its part itself.
        let stopping = lock.withLock { () -> Bool in
            guard fetching.contains(object) else { return false }
            unwanted.insert(object)
            return true
        }
        if stopping { return }
        try? FileManager.default.removeItem(at: Self.partial(object))
    }
    /// «Хранилище» was cleared: every part goes, but of the files being waited for right now.
    public func discardAll() {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)) ?? [] where name.hasPrefix(Self.partialPrefix) {
            discard(String(name.dropFirst(Self.partialPrefix.count)))
        }
    }

    private static let streamPrefix = "zeyt-stream-"
    private static func temporaries(_ prefix: String) -> [URL] {
        let folder = FileManager.default.temporaryDirectory
        return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix(prefix) }.map { folder.appendingPathComponent($0) }
    }
    /// What «Хранилище» counts besides the kept media: files half downloaded, and the copies of videos being watched.
    static func temporarySizes() -> (partials: Int64, streams: Int64) {
        func size(_ prefix: String) -> Int64 { temporaries(prefix).reduce(0) { $0 + (byteCount($1) ?? 0) } }
        return (size(partialPrefix), size(streamPrefix))
    }
    /// The copies of videos nobody watches any more; one being read or written stays (SegmentFile).
    static func eraseStreams() {
        EncryptedStreams.shared.letGo()
        for file in temporaries(streamPrefix) where !SegmentFile.isLive(file.lastPathComponent) { try? FileManager.default.removeItem(at: file) }
    }

    /// Whether another try may do better: the way broke off, or, with something of the file here, the phone or the chat has
    /// no connection for a while.
    private static func passes(_ error: Error, started: Bool) -> Bool {
        if BucketRoute.isWayFailure(error) { return true }
        guard started else { return false }
        if let code = (error as? URLError)?.code { return code == .notConnectedToInternet || code == .dataNotAllowed }
        return [0, 504].contains((error as? ChatError)?.code)
    }

    /// Temporary files that nobody will remove: a killed app leaves its own, up to 2 GiB each. A half-downloaded file
    /// waits three days for its download to go on.
    static func sweep(_ folder: URL = FileManager.default.temporaryDirectory, now: Date = Date()) {
        DispatchQueue.global(qos: .utility).async {
            let names = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for file in names {
                let name = file.lastPathComponent
                let left = ["zeyt-sealed-", "zeyt-part-", "zeyt-plain-", "zeyt-source-", "zeyt-stream-"].contains(where: name.hasPrefix), half = name.hasPrefix("zeyt-partial-")
                guard left || half, let changed = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { continue }
                // Those of this run are younger than it: `now` is its start.
                if changed < now.addingTimeInterval(half ? -3 * 86_400 : -60) { try? FileManager.default.removeItem(at: file) }
            }
        }
    }
    /// Signed out: what was half downloaded goes too, and the copies of videos watched.
    public static func erasePartials() {
        let folder = FileManager.default.temporaryDirectory
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(partialPrefix) || name.hasPrefix(streamPrefix) { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    }

    /// The object's content in a new temporary file: downloaded, checked against its SHA-256 and decrypted. Nothing is
    /// written when the bytes are not the file. Asked for from several places at once it is downloaded once.
    public func open(_ id: String, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        let object = try known(id)
        return try await dispatcher.file(object.object, small: object.size <= MediaDispatcher.smallBytes, progress: progress) { try await self.opened(object, $0) }
    }

    /// The same for one who keeps the file: `place` moves it or reads it, and `here` is where it is kept, so that it does not come
    /// again for whoever asks meanwhile (MediaDispatcher.file).
    public func open<T: Sendable>(_ id: String, progress: (@Sendable (Double) -> Void)? = nil, here: @escaping @Sendable () -> URL?,
                        place: @Sendable (URL) async throws -> T) async throws -> T {
        let object = try known(id)
        return try await dispatcher.file(object.object, small: object.size <= MediaDispatcher.smallBytes, progress: progress,
                                         fetch: { try await self.opened(object, $0) }, here: here, place: place)
    }

    private func known(_ id: String) throws -> EncryptedObject {
        guard let object = EncryptedFiles.shared.object(id) else { throw ChatError.server(code: 404, message: Strings.Media.attachmentUnavailable) }
        return object
    }
    private func opened(_ object: EncryptedObject, _ told: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let sealed = try await ciphertext(object, progress: told)
        defer { try? FileManager.default.removeItem(at: sealed) }
        try Task.checkCancellation()
        return try Self.decrypt(sealed, object, into: Self.temporary("plain"))
    }

    /// The ciphertext's content written to `plain`: checked against the object's SHA-256 and size first. Nothing is left
    /// there when the bytes are not the file.
    static func decrypt(_ sealed: URL, _ object: EncryptedObject, into plain: URL) throws -> URL {
        do {
            try mediaDecryptFile(key: object.key, sha256: object.sha256, size: UInt64(object.size), source: sealed.path, destination: plain.path)
        } catch {
            try? FileManager.default.removeItem(at: plain)
            throw ChatError.server(code: 0, message: Strings.Media.incomplete)
        }
        return plain
    }

    static func temporary(_ kind: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-\(kind)-\(UUID().uuidString)")
    }

    // MARK: Writing

    /// Encrypts the file and uploads it for the chat; the object is then ready to be sent. `progress` counts the bytes
    /// put into the bucket. `kept`: the ciphertext and its upload outlive the attempt, a big file's the app too, and the next
    /// attempt puts only what the storage has not got; they go with the queued message. `copy` gets the bytes that were sent. `prepared`: what goes in the place of
    /// the file (a video without its metadata), a temporary file of its own, made only when there is something to encrypt.
    func upload(_ plain: URL, conversation: String, request: @escaping Request, progress: UploadProgress? = nil, story: Bool = false, kept: KeptUpload? = nil,
                copy: SentCopy? = nil, prepared: () async throws -> URL? = { nil }) async throws -> UploadedObject {
        dispatcher.upload(true)
        defer { dispatcher.upload(false) }
        let temporary = Self.temporary("sealed")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let pulse = TransferPulse.current
        let told: UploadProgress = { share in pulse?.beat(); progress?(share) }
        var keeper = kept, sealed = temporary
        var record: UploadRecord
        if let kept, let left = Self.again(kept, pulse: pulse) {
            record = left; sealed = kept.sealed
        } else {
            if kept?.replaceable == false { keeper = nil }
            if let keeper { sealed = keeper.sealed }
            // Putting a big video in order tells nothing of its way: it goes on for ten minutes at most.
            let working = Task { for _ in 0..<120 { try await Task.sleep(nanoseconds: 5_000_000_000); pulse?.beat() } }
            defer { working.cancel() }
            let made = try await prepared()
            defer { if let made { try? FileManager.default.removeItem(at: made) } }
            record = try Self.seal(made ?? plain, into: sealed)
            copy?.hold(made ?? plain, moving: made != nil)
        }
        var anew = false
        while true {
            do {
                let sent = try await send(record, sealed: sealed, kept: keeper, conversation: conversation, story: story, request: request, progress: told)
                // Begun before the app was closed, only its ciphertext is left. Without room for it, it is downloaded when opened.
                if let copy, copy.isEmpty, (try? Self.room(for: record.size, at: sealed)) != nil {
                    let object = EncryptedObject(object: sent.object, key: record.key, sha256: record.sha256, size: record.size, mime: "")
                    if let plain = try? Self.decrypt(sealed, object, into: Self.temporary("plain")) { copy.hold(plain, moving: true) }
                }
                return sent
            } catch let error as ChatError where keeper != nil && !anew && Self.gone.contains(error.reason ?? "") {
                anew = true
                record = record.anew()
            }
        }
    }

    /// The storage knows this upload no longer (it lives a day), or gave its id to another file.
    private static let gone: Set<String> = ["media_upload_gone", "request_id_used"]
    /// Ciphertexts of the queue this process made or read through: one kept from an earlier process is checked once.
    private static let checked = Checked()
    private final class Checked: @unchecked Sendable {
        private let lock = NSLock()
        private var hashes: Set<Data> = []
        func has(_ hash: Data) -> Bool { lock.withLock { hashes.contains(hash) } }
        func add(_ hash: Data) { lock.withLock { _ = hashes.insert(hash) } }
    }

    /// The upload an earlier attempt left, its ciphertext still the one the record speaks of; nil means to begin anew.
    private static func again(_ kept: KeptUpload, pulse: TransferPulse?) -> UploadRecord? {
        guard let record = kept.read(), record.total > 0, byteCount(kept.sealed) == record.total else { return nil }
        if checked.has(record.sha256) { return record }
        guard digest(kept.sealed, beat: { pulse?.beat() }) == record.sha256 else { return nil }
        checked.add(record.sha256)
        return record
    }

    private static func digest(_ file: URL, beat: () -> Void = {}) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var hash = SHA256(), ended = false
        while !ended {
            let read = autoreleasepool { () -> Bool in
                guard let bytes = try? handle.read(upToCount: 1 << 20), !bytes.isEmpty else { return false }
                hash.update(data: bytes)
                return true
            }
            ended = !read
            beat()
        }
        return Data(hash.finalize())
    }

    private static func seal(_ plain: URL, into sealed: URL) throws -> UploadRecord {
        try room(for: byteCount(plain) ?? 0, at: sealed)
        let made: EncryptedFile
        do { made = try mediaEncryptFile(source: plain.path, destination: sealed.path) }
        catch { throw ChatError.server(code: 0, message: Strings.Media.attachmentUnreadable, reason: ChatError.lasting) }
        checked.add(made.sha256)
        return UploadRecord(request: UUID().uuidString.lowercased(), upload: nil, key: made.key, sha256: made.sha256, size: Int64(made.size), total: Int64(made.ciphertextSize))
    }

    static func byteCount(_ file: URL) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value
    }
    /// Refuses a big file the phone has no room for, at once and by its reason: no other attempt would help.
    private static func room(for bytes: Int64, at file: URL) throws {
        guard bytes > 16 << 20 else { return }
        let free = (try? file.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        if let free, free > 0, free < bytes + 16 << 20 { throw noRoom }
    }
    private static var noRoom: ChatError { .server(code: 400, message: Strings.Share.saveFailed, reason: "no_space") }

    private func send(_ record: UploadRecord, sealed: URL, kept: KeptUpload?, conversation: String, story: Bool, request: @escaping Request, progress: @escaping UploadProgress) async throws -> UploadedObject {
        // Kept before the storage hears of it: were its answer lost, the next attempt asks for the same upload.
        if record.upload == nil { kept?.write(record) }
        var begin: [String: Any] = ["size": String(record.total), "sha256": record.sha256.base64EncodedString(), "client_request_id": record.request]
        // A story's file is for no chat; it can only become a story.
        if story { begin["purpose"] = "story" } else { begin["conversation_id"] = conversation }
        let started = try JSONDecoder().decode(MediaUploadResult.self, from: try await request("media_upload_begin", begin))
        let id = started.upload_id
        if record.upload != id { var named = record; named.upload = id; kept?.write(named) }
        var parts: UploadParts?
        switch started.mode {
        case "stored": break
        case "single":
            guard let link = started.single else { throw ChatError.server(code: 502, message: Strings.Media.badUploadResponse) }
            let status = try await put(link, file: sealed, range: 0..<record.total, progress: progress)
            guard status == 200 else { throw ChatError.server(code: 0, message: Strings.Media.attachmentUploadFailed) }
        case "parts":
            let all = try UploadParts(started, total: record.total, request: request)
            // An earlier attempt may have brought some: the storage says which.
            if record.upload == id { try await all.askReceived() }
            try await put(all, file: sealed, progress: progress)
            parts = all
        default:
            throw ChatError.server(code: 502, message: Strings.Media.badUploadResponse)
        }
        var rounds = 0
        while true {
            do {
                let finished = try JSONDecoder().decode(MediaUploadFinished.self, from: try await request("media_upload_finish", ["upload_id": id]))
                guard finished.object == id else { throw ChatError.server(code: 502, message: Strings.Media.badUploadResponse) }
                return UploadedObject(object: finished.object, key: record.key, sha256: record.sha256, size: record.size)
            } catch let error as ChatError where parts != nil && error.reason == "media_incomplete" && rounds < 2 {
                // The storage misses a part after all: it says which, and those go again.
                rounds += 1
                if let parts { try await parts.askReceived(); try await put(parts, file: sealed, progress: progress) }
            }
        }
    }

    /// With the app away the system goes on alone with what it was given, and wakes the app only when all of it is done.
    /// Each lies in a file of its own meanwhile: 256 MiB with the storage's parts of 8.
    private static let partsWhileAway = 32
    /// As many as fit into half of the free space: copies made only to be ahead must not fail the message for want of room.
    private static func ahead(_ part: Int64, at file: URL) -> Int {
        guard let free = try? file.deletingLastPathComponent().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free > 0 else { return partsWhileAway }
        return max(1, min(partsWhileAway, Int(free / 2 / max(1, part))))
    }

    /// Puts the parts the storage has not got, as many at once as the network takes (PartPace).
    private func put(_ parts: UploadParts, file: URL, progress: @escaping UploadProgress) async throws {
        let missing = await parts.missing
        let shares = PartShares(total: parts.total, done: await parts.receivedBytes, report: progress)
        // From where the last attempt got to, before the first new byte.
        shares.begin()
        let uploads = MediaUploads.shared, route = BucketRoute.shared, pulse = TransferPulse.current
        try await withThrowingTaskGroup(of: TimeInterval?.self) { group in
            var next = missing.makeIterator()
            var flying = 0, left = missing.count, watching = false
            // With the app away one part's failure (no socket to ask a link by) does not take back those the system has.
            var failure: Error?
            let ahead = Self.ahead(Int64(missing.first.map { parts.range($0).count } ?? 1), at: file)
            while left > 0 {
                if let failure, flying == 0 { throw failure }
                while failure == nil, flying < (route.runsOnlyWithTheApp ? min(3, pace.width) : uploads.away ? ahead : pace.width), let number = next.next() {
                    flying += 1
                    group.addTask {
                        let began = Date()
                        try await self.put(part: number, of: parts, file: file, shares: shares)
                        pulse?.gain()
                        return Date().timeIntervalSince(began)
                    }
                }
                if !watching, !uploads.away {
                    watching = true
                    group.addTask { await uploads.untilAway(); return nil }
                }
                let step: TimeInterval?
                do {
                    guard let next = try await group.next() else { break }
                    step = next
                } catch {
                    if !Task.isCancelled { pace.failed() }
                    guard uploads.away, !Task.isCancelled else { throw error }
                    failure = failure ?? error
                    flying -= 1
                    continue
                }
                if let took = step {
                    flying -= 1; left -= 1
                    // With the app away parts wait for one another in the system's hands: that says nothing of the network.
                    if !uploads.away { pace.took(took) }
                } else { watching = false }
            }
            group.cancelAll()
        }
    }

    private func put(part number: Int, of parts: UploadParts, file: URL, shares: PartShares) async throws {
        let range = parts.range(number)
        let progress: UploadProgress = { shares.moved(number, Int64($0 * Double(range.count))) }
        var status = try await put(try await parts.link(number), file: file, range: range, progress: progress)
        // An old link (they live an hour): another one is asked for, once.
        if status == 403 { status = try await put(try await parts.link(number, anew: true), file: file, range: range, progress: progress) }
        // The bucket knows no such upload: what it had is gone, and a new one begins.
        if status == 404 { throw ChatError.server(code: 404, message: Strings.Media.attachmentUploadFailed, reason: "media_upload_gone") }
        guard status == 200 else { throw ChatError.server(code: 0, message: Strings.Media.attachmentUploadFailed) }
        shares.finished(number, Int64(range.count))
    }

    /// One PUT of a part of the file, with exactly the signed headers, to an allowed host — from a file of its own
    /// (the whole object, or one part), as the background session takes it (MediaUploads). The bucket's status.
    private func put(_ link: MediaLink, file: URL, range: Range<Int64>, progress: @escaping @Sendable (Double) -> Void) async throws -> Int {
        guard let url = URL(string: link.url), allowed(url) else { throw ChatError.server(code: 0, message: Strings.Media.unsafeAddress) }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.httpShouldHandleCookies = false
        for (name, value) in link.headers { request.setValue(value, forHTTPHeaderField: name) }
        let total = ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value
        let whole = range.lowerBound == 0 && total == range.upperBound
        var part = file
        if !whole {
            part = Self.temporary("part")
        }
        defer { if !whole { try? FileManager.default.removeItem(at: part) } }
        if !whole { try Self.copy(file, range, to: part) }
        let route = BucketRoute.shared
        return try await route.run({ way -> Int in
            switch way {
            case .direct:
                // The system's background upload, so a big file goes on while the app is away. One that sends nothing is
                // either the bucket out of reach or the system holding uploads back: the same PUT as a plain request of the
                // running app tells which, and only if that does not get through either, the relay goes next.
                if !route.skipsBackground() {
                    do {
                        return try await MediaUploads.shared.put(request, file: part, progress: progress, patience: route.directPatience)
                    } catch is BucketRoute.Unreachable {
                        route.backgroundHeld()
                    }
                }
                var plain = request
                plain.timeoutInterval = route.directPatience
                let watcher = TransferWatcher(progress)
                defer { watcher.stop() }
                let (_, response) = try await currentSession.upload(for: plain, fromFile: part, delegate: watcher)
                return (response as? HTTPURLResponse)?.statusCode ?? 0
            case .relay:
                // The relay while the app runs: the same signed request through this server (BucketRoute).
                guard let relayed = route.relayed(url) else { throw BucketRoute.Unreachable() }
                var moved = request
                moved.url = relayed
                moved.timeoutInterval = 60
                let watcher = TransferWatcher(progress)
                defer { watcher.stop() }
                let (_, response) = try await currentSession.upload(for: moved, fromFile: part, delegate: watcher)
                return (response as? HTTPURLResponse)?.statusCode ?? 0
            }
        }, status: { $0 })
    }

    /// A range of `file` in a file of its own, a megabyte in memory at a time.
    private static func copy(_ file: URL, _ range: Range<Int64>, to part: URL) throws {
        let source = try FileHandle(forReadingFrom: file)
        defer { try? source.close() }
        try source.seek(toOffset: UInt64(range.lowerBound))
        guard FileManager.default.createFile(atPath: part.path, contents: nil, attributes: protection) else { throw noRoom }
        let target = try FileHandle(forWritingTo: part)
        defer { try? target.close() }
        try append(source, to: target, bytes: Int64(range.count))
    }
    #if os(iOS)
    private static let protection: [FileAttributeKey: Any]? = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    #else
    private static let protection: [FileAttributeKey: Any]? = nil
    #endif
    private static func append(_ source: FileHandle, to target: FileHandle, bytes: Int64) throws {
        var left = bytes
        while left > 0 {
            let count = try autoreleasepool { () -> Int in
                guard let bytes = try source.read(upToCount: Int(min(left, 1 << 20))), !bytes.isEmpty else { throw ChatError.server(code: 0, message: Strings.Media.attachmentUnreadable, reason: ChatError.lasting) }
                do { try target.write(contentsOf: bytes) } catch { throw noRoom }
                return bytes.count
            }
            left -= Int64(count)
        }
    }
}

/// How many parts of a big file go up at once. One connection to a storage far away carries only a part of what the network
/// has (54–61 of 252 Mbit/s, measured), and each more adds as much again. On a slow network one part alone fills
/// it, and a break then costs one part, not four half ones. Remembered from one upload to the next.
final class PartPace: @unchecked Sendable {
    /// No more connections than that are opened to the storage (MediaUploads).
    static let most = 4
    private let lock = NSLock()
    private let limit: Int
    private var now: Int
    init(start: Int = 3, most: Int = PartPace.most) { now = start; limit = most }
    var width: Int { lock.withLock { now } }
    func took(_ seconds: TimeInterval) { lock.withLock { now = seconds < 8 ? min(limit, now + 1) : seconds > 20 ? 1 : max(1, min(now, 2)) } }
    func failed() { lock.withLock { now = 1 } }
}

/// An object in the bucket, ready to be sent: what its message says of it.
public struct UploadedObject: Equatable, Sendable {
    public let object: String
    public let key: Data
    public let sha256: Data
    /// The content's own size.
    public let size: Int64
}

/// `media_urls`: links by object and how many seconds they work.
public struct MediaURLs: Sendable {
    public var urls: [String: URL]
    public var expiresIn: Double
    public init(urls: [String: URL], expiresIn: Double) { self.urls = urls; self.expiresIn = expiresIn }
}

/// The answer of `media_urls` as it comes.
public struct MediaURLsResult: Decodable, Sendable {
    public struct Item: Decodable, Sendable { public var object: String; public var url: String }
    public var urls: [Item]
    public var expires_in: Double?
    public var links: MediaURLs {
        MediaURLs(urls: Dictionary(urls.compactMap { item in URL(string: item.url).map { (item.object.lowercased(), $0) } }, uniquingKeysWith: { a, _ in a }),
                  expiresIn: expires_in ?? 0)
    }
}

struct MediaLink: Decodable, Sendable {
    var url: String
    var headers: [String: String]
    enum CodingKeys: String, CodingKey { case url, headers }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        headers = try c.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
    }
}

struct MediaUploadResult: Decodable, Sendable {
    struct Part: Decodable, Sendable { var number: Int; var link: MediaLink }
    struct Received: Decodable, Sendable {
        var number: Int
        var size: Int64?
        enum CodingKeys: String, CodingKey { case number, size }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            number = try c.decode(Int.self, forKey: .number)
            size = try? MediaFile.long(c, .size)
        }
    }
    var upload_id: String
    var mode: String
    var single: MediaLink?
    var part_size: Int64?
    var part_count: Int?
    var parts: [Part]?
    var received: [Received]?
    var expires_in: Double?
    enum CodingKeys: String, CodingKey { case upload_id, mode, single, part_size, part_count, parts, received, expires_in }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        upload_id = try c.decode(String.self, forKey: .upload_id)
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? ""
        single = try c.decodeIfPresent(MediaLink.self, forKey: .single)
        part_size = try? MediaFile.long(c, .part_size)
        part_count = try c.decodeIfPresent(Int.self, forKey: .part_count)
        parts = try c.decodeIfPresent([Part].self, forKey: .parts)
        received = try c.decodeIfPresent([Received].self, forKey: .received)
        expires_in = (try? MediaFile.long(c, .expires_in)).map(Double.init)
    }
}

struct MediaUploadFinished: Decodable, Sendable { var object: String }

/// A download on its way to a temporary file. Only the attempt that leads writes (BodyFetch), one at a time.
final class DownloadFile: @unchecked Sendable {
    let url: URL
    private let lock = NSLock()
    private let handle: FileHandle
    private var written: Int64 = 0
    private var current: UUID?
    private var told = -1
    /// Whole per cent steps are enough for a ring; the words of a big file's bubble count its bytes.
    private let steps: Double
    private var closed = false
    private let progress: (@Sendable (Double) -> Void)?

    /// Goes on with what is at `url`. `whole`: a big file's size.
    init(_ url: URL = EncryptedMedia.temporary("sealed"), whole: Int64? = nil, progress: (@Sendable (Double) -> Void)?) throws {
        self.url = url; self.progress = progress; steps = whole == nil ? 100 : 10_000
        #if os(iOS)
        let attributes: [FileAttributeKey: Any]? = [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        #else
        let attributes: [FileAttributeKey: Any]? = nil
        #endif
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: attributes) else { throw CocoaError(.fileWriteUnknown) }
        }
        handle = try FileHandle(forWritingTo: url)
        written = Int64(try handle.seekToEnd())
        if let whole, whole > 0, written > 0 { progress?(min(1, Double(written) / Double(whole))) }
    }

    var size: Int64 { lock.withLock { written } }

    /// The next bytes of the answer to `attempt`, which starts at the object's byte `start`: where the file ends, or at the
    /// beginning again, when the bucket ignored the range.
    func write(_ data: Data, at start: Int64, total: Int64?, attempt: UUID) throws {
        let share: Double? = try lock.withLock {
            guard !closed else { throw CancellationError() }
            if current != attempt {
                current = attempt
                guard start == 0 || start == written else { throw URLError(.badServerResponse) }
                if start == 0, written > 0 { try handle.truncate(atOffset: 0); written = 0 }
                try handle.seek(toOffset: UInt64(written))
            }
            try handle.write(contentsOf: data)
            written += Int64(data.count)
            guard let total, total > 0 else { return nil }
            let share = min(1, Double(written) / Double(total)), step = Int(share * steps)
            guard step > told else { return nil }
            told = step
            return share
        }
        if let share { progress?(share) }
    }

    func restart() throws { try lock.withLock { try handle.truncate(atOffset: 0); written = 0; current = nil } }
    func close() { lock.withLock { if !closed { closed = true; try? handle.close() } } }
    func discard() { close(); try? FileManager.default.removeItem(at: url) }
}

/// Follows a download's progress (the task's `Progress`, iOS 16).
final class TransferWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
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
