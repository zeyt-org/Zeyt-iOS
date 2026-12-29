import Foundation
import CryptoKit

/// Sends the parts of one file to its upload link and reports how much the
/// server has; a demo stores the file in memory instead.
public protocol StoryUploading: Sendable {
    /// Continues from what the server already has; returns when the server has processed the file.
    func upload(file: URL, size: Int, ticket: StoryUploadTicket, progress: @escaping @Sendable (Double) -> Void) async throws
}

public enum StoryUploadError: Error, Equatable {
    /// The server refused the file itself (damaged, wrong format): repeating will not help.
    case rejected(String)
    /// The link expired or was lost: a new one is needed.
    case expired
    /// No answer or a broken connection: try again later from where it stopped.
    case transient(String)
}

/// Resumable upload over HTTP, as Google's resumable uploads and tus: parts in order with `Content-Range`; after a
/// broken connection `GET` tells how much arrived and the parts go on from there. No cookies, no cache, no redirects.
public final class StoryHTTPUploader: NSObject, StoryUploading, URLSessionTaskDelegate, @unchecked Sendable {
    private var session: URLSession!
    private let origin: URL

    /// Links outside `origin` (`https://api.zeyt.org`) are refused. Tests pass a configuration with a stand-in server.
    public init(origin: URL, configuration: URLSessionConfiguration = .ephemeral) {
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 60
        configuration.waitsForConnectivity = false
        self.origin = origin
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }

    private struct Status: Decodable { let received: Int; let size: Int; let state: String; let error: String? }

    private func checked(_ link: String) throws -> URL {
        guard let url = URL(string: link), url.scheme == origin.scheme, Brand.sameServer(url.host, origin.host), url.path.hasPrefix("/stories/upload/") else {
            throw StoryUploadError.rejected(Strings.Story.badUploadLink)
        }
        return url
    }

    private func status(_ url: URL) async throws -> Status {
        do {
            let (data, response) = try await ServerRoute.shared.send(URLRequest(url: url)) { try await session.data(for: $0) }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 404 { throw StoryUploadError.expired }
            guard code == 200, let status = try? JSONDecoder().decode(Status.self, from: data) else { throw StoryUploadError.transient(Strings.Story.noServerAnswer) }
            return status
        } catch let error as StoryUploadError { throw error } catch { throw StoryUploadError.transient(Strings.Story.noConnection) }
    }

    public func upload(file: URL, size: Int, ticket: StoryUploadTicket, progress: @escaping @Sendable (Double) -> Void) async throws {
        let url = try checked(ticket.upload_url)
        MediaDispatcher.shared.upload(true)
        defer { MediaDispatcher.shared.upload(false) }
        var position = try await status(url)
        let chunk = max(256 * 1024, min(ticket.chunk, 4 * 1024 * 1024))
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        while true {
            switch position.state {
            case "ready": progress(1); return
            case "failed": throw StoryUploadError.rejected(position.error ?? Strings.Story.fileRejected)
            case "processing":
                try await Task.sleep(nanoseconds: 1_000_000_000)
                position = try await status(url)
                continue
            default: break
            }
            progress(Double(position.received) / Double(max(1, size)))
            try Task.checkCancellation()
            try handle.seek(toOffset: UInt64(position.received))
            guard let part = try handle.read(upToCount: chunk), !part.isEmpty else { throw StoryUploadError.rejected(Strings.Story.fileChanged) }
            var request = URLRequest(url: url)
            request.httpMethod = "PUT"
            request.setValue("bytes \(position.received)-\(position.received + part.count - 1)/\(size)", forHTTPHeaderField: "Content-Range")
            request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            AppLanguage.tell(&request)
            // The last part waits for processing on the server, which may take tens of seconds for a video.
            request.timeoutInterval = position.received + part.count == size ? 120 : 60
            do {
                // The link was checked on its canonical address; the part goes the chosen way (ServerRoute).
                let (data, response) = try await ServerRoute.shared.send(request) { try await session.upload(for: $0, from: part) }
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 404 { throw StoryUploadError.expired }
                if let next = try? JSONDecoder().decode(Status.self, from: data), [200, 409, 422].contains(code) {
                    position = next
                } else {
                    position = try await status(url)
                }
            } catch let error as StoryUploadError { throw error } catch is CancellationError { throw CancellationError() } catch {
                // A broken connection: the server says where to continue.
                try await Task.sleep(nanoseconds: 1_000_000_000)
                position = try await status(url)
            }
        }
    }
}

/// One story on its way: the finished file, what the publication says, and how far it got. Kept on disk, so a
/// story survives the app being closed and the connection breaking, and a repeat never publishes it twice.
public struct StoryUploadItem: Codable, Equatable, Sendable, Identifiable {
    public enum Phase: String, Codable, Sendable { case uploading, sending, failed }
    public var id: String
    public var requestID: String
    public var kind: String
    public var file: String
    public var size: Int
    public var sha256: String
    public var coverMs: Int
    public var draft: StoryDraft
    public var ticket: StoryUploadTicket?
    public var phase: Phase
    public var progress: Double
    public var error: String?
    public var createdAt: Double
    /// A small picture for the ring and the bar while it uploads.
    public var preview: String?
    /// The file of the media storage as uploaded (MediaSending.story), JSON: a retry sends it again without uploading.
    public var stored: String?
    /// The server was asked for this story and has not refused it: it may be there even without an answer.
    var asked: Bool?
    /// Cancelled after that: it is no longer in the queue, only what the server may have made of it is to be deleted.
    var recalled: Bool?
}

/// The story a repeated publication asks for was published and has been deleted since.
struct StoryDeleted: Error {}

/// Publications waiting to finish, one after another.
@MainActor public final class StoryUploadQueue {
    public var onChange: (() -> Void)?
    /// A story went out; the store shows it.
    public var onPublished: ((Story) -> Void)?
    public private(set) var items: [StoryUploadItem] = []
    /// Cancelled stories the server may have: found and deleted once it answers, also after the app was closed.
    private var recalled: [StoryUploadItem] = []

    private let directory: URL?
    private let service: StoriesService
    private let uploader: StoryUploading
    private var worker: Task<Void, Never>?
    /// The story being uploaded or published now; cancelled with it.
    private var running: (id: String, work: Task<Outcome, Never>)?
    /// The story whose publication the server is being asked for: that request cannot be taken back.
    private var publishing: String?
    /// The rest between two tries; whatever changes the queue ends it.
    private var pause: Task<Void, Never>?
    /// How many tries in a row of a story came to nothing.
    private var troubles: [String: Int] = [:]
    /// After so many of them the others go first: one story must not hold them for ever, nor a short break change the order.
    private static let patience = 2
    /// The chat's operations when the server has the media storage: stories' files go there, encrypted, instead of to
    /// the stories service's own uploads.
    public var storage: (@MainActor () -> EncryptedMedia.Request?)?
    private var connected = false
    /// The first wait after a failure; it doubles up to a minute. Tests shorten it.
    public var retryDelay: UInt64 = 2_000_000_000
    private lazy var backoff: UInt64 = retryDelay

    /// `directory` nil keeps the queue in memory (demo and tests without disk).
    public init(directory: URL?, service: StoriesService, uploader: StoryUploading) {
        self.directory = directory; self.service = service; self.uploader = uploader
        load()
    }

    private func load() {
        guard let directory, let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names {
            let manifest = directory.appendingPathComponent(name).appendingPathComponent("item.json")
            guard let data = try? Data(contentsOf: manifest), var item = try? JSONDecoder().decode(StoryUploadItem.self, from: data) else { continue }
            if item.phase == .sending { item.phase = .uploading }
            if item.recalled == true { recalled.append(item) } else { items.append(item) }
        }
        items.sort { $0.createdAt < $1.createdAt }
    }

    private func folder(_ item: StoryUploadItem) -> URL? { directory?.appendingPathComponent(item.id, isDirectory: true) }

    public func fileURL(_ item: StoryUploadItem) -> URL {
        folder(item)?.appendingPathComponent(item.file) ?? URL(fileURLWithPath: item.file)
    }

    private func waits(_ id: String) -> Bool { items.contains { $0.id == id } }

    /// Nothing is written for a story that has left the queue: the work on it may still be ending.
    private func save(_ item: StoryUploadItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
        write(item)
        onChange?()
    }

    private func write(_ item: StoryUploadItem) {
        guard let folder = folder(item), let data = try? JSONEncoder().encode(item) else { return }
        try? data.write(to: folder.appendingPathComponent("item.json"), options: .atomic)
    }

    private func remove(_ item: StoryUploadItem) {
        items.removeAll { $0.id == item.id }
        troubles[item.id] = nil
        if let folder = folder(item) { try? FileManager.default.removeItem(at: folder) }
        onChange?()
    }

    /// Takes a finished story file (the editor's output) and starts sending it.
    @discardableResult public func enqueue(file source: URL, kind: String, coverMs: Int = 0, draft: StoryDraft, preview: Data? = nil) throws -> StoryUploadItem {
        let id = UUID().uuidString.lowercased()
        let name = kind == "video" ? "story.mp4" : "story.jpg"
        // The queue keeps its own copy: the caller may delete the original at once. Without a directory (the demo)
        // the copy lives in the temporary folder for as long as the app runs.
        let folder = directory?.appendingPathComponent(id, isDirectory: true)
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("pairx-story-queue/\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: source, to: target)
        let data = try Data(contentsOf: target, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let item = StoryUploadItem(id: id, requestID: UUID().uuidString.lowercased(), kind: kind, file: directory == nil ? target.path : name,
                                   size: data.count, sha256: digest, coverMs: coverMs, draft: draft, ticket: nil, phase: .uploading,
                                   progress: 0, error: nil, createdAt: Date().timeIntervalSince1970, preview: preview?.base64EncodedString())
        items.append(item)
        save(item)
        kick()
        return item
    }

    /// The socket is up or down: the queue runs only while it is up.
    public func setConnected(_ value: Bool) {
        connected = value
        if value { backoff = retryDelay; kick() }
    }

    public func retry(_ id: String) {
        guard var item = items.first(where: { $0.id == id }), item.phase == .failed else { return }
        // A refused upload starts over with a new ticket: the old one (its link or its file) is what was refused.
        for upload in uploads(item) { upload.forget() }
        item.phase = .uploading; item.error = nil; item.ticket = nil; item.stored = nil
        save(item)
        kick()
    }

    /// The story leaves the queue at once and what is uploading stops. A publication already asked for cannot be taken
    /// back: its story is deleted as soon as the server is known to have it (`recall`).
    public func cancel(_ id: String) {
        guard var item = items.first(where: { $0.id == id }) else { return }
        guard item.asked == true else {
            remove(item)
            if let running, running.id == id { running.work.cancel() }
            return
        }
        items.removeAll { $0.id == id }
        troubles[id] = nil
        item.recalled = true
        recalled.append(item)
        write(item)
        // The story itself is not needed any more.
        for upload in uploads(item) { upload.forget() }
        try? FileManager.default.removeItem(at: fileURL(item))
        if publishing != id, let running, running.id == id { running.work.cancel() }
        onChange?()
        kick()
    }

    private func forget(_ item: StoryUploadItem) {
        recalled.removeAll { $0.id == item.id }
        troubles[item.id] = nil
        if let folder = folder(item) { try? FileManager.default.removeItem(at: folder) }
    }

    /// Deletes what the server made of a cancelled story. A request under the same ID with an upload that does not exist
    /// makes nothing: it is refused as other data when the story is there, and for its file when it is not.
    private func recall(_ item: StoryUploadItem) async -> Outcome {
        do {
            _ = try await service.send(StoryDraft().payload(uploadID: UUID().uuidString.lowercased(), requestID: item.requestID))
            return .later
        } catch let error as ChatError where error.reason == "file_missing" {
            // Looked for twice: the lost request may still be on its way through the server.
            guard (troubles[item.id] ?? 0) > 0 else { return .later }
            forget(item)
            return .done
        } catch let error as ChatError where error.reason == "publish_other_data" {
            do {
                // The very same request answers with the story it made.
                guard let payload = payload(item) else { forget(item); return .failed }
                let story = try await service.send(payload)
                try await service.delete([story.id])
                forget(item)
                return .done
            } catch is StoryDeleted {
                // Deleted before, and only the answer to that was lost.
                forget(item)
                return .done
            } catch let error as ChatError where error.reason == "file_missing" {
                // The storage has let its file go: a story that is there keeps it.
                forget(item)
                return .done
            } catch { return .later }
        } catch { return .later }
    }

    /// The publication as it was asked for; nil before its file was up.
    private func payload(_ item: StoryUploadItem) -> [String: Any]? {
        if let text = item.stored {
            guard let file = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { return nil }
            return item.draft.payload(file: file, requestID: item.requestID)
        }
        return item.ticket.map { item.draft.payload(uploadID: $0.upload_id, requestID: item.requestID) }
    }

    private func kick() {
        guard connected else { return }
        pause?.cancel()
        guard worker == nil else { return }
        worker = Task { [weak self] in
            await self?.drain()
            if !Task.isCancelled { self?.worker = nil }
        }
    }

    /// What was cancelled first, then the oldest story, but those that keep failing after the others.
    private func next() -> StoryUploadItem? {
        func stuck(_ item: StoryUploadItem) -> Int {
            let count = troubles[item.id] ?? 0
            return count < Self.patience ? 0 : count
        }
        return (recalled + items.filter { $0.phase != .failed }).min { stuck($0) < stuck($1) }
    }

    private func drain() async {
        while connected, !Task.isCancelled, let item = next() {
            let work = Task { item.recalled == true ? await self.recall(item) : await self.process(item) }
            running = (item.id, work)
            let outcome = await work.value
            // Signed out meanwhile (`clear`).
            if Task.isCancelled { return }
            running = nil
            guard outcome == .later, waits(item.id) || item.recalled == true else {
                troubles[item.id] = nil; backoff = retryDelay
                continue
            }
            troubles[item.id, default: 0] += 1
            let delay = backoff
            backoff = min(backoff * 2, 60_000_000_000)
            let rest = Task { _ = try? await Task.sleep(nanoseconds: delay) }
            pause = rest
            await rest.value
            if Task.isCancelled { return }
            pause = nil
        }
    }

    private enum Outcome { case done, failed, later }

    /// Where the item's uploads to the media storage are kept, beside the item and gone with it; none without a directory.
    private func uploads(_ item: StoryUploadItem) -> [FileKeptUpload] {
        guard let folder = folder(item) else { return [] }
        return ["file", "thumbnail"].map { FileKeptUpload(folder: folder, slot: $0, owner: "item.json") }
    }

    /// Why the queue's own copy of the file can never go: it is gone, or not what was queued.
    private func damage(_ item: StoryUploadItem) -> String? {
        guard let size = EncryptedMedia.byteCount(fileURL(item)) else { return Strings.Media.attachmentUnreadable }
        return size > 0 && size == Int64(item.size) ? nil : Strings.Story.fileChanged
    }

    /// Asks the server for the story: never for one that was cancelled.
    private func publish(_ item: StoryUploadItem, _ payload: [String: Any]) async throws -> Outcome {
        guard waits(item.id), !Task.isCancelled else { throw CancellationError() }
        publishing = item.id
        defer { publishing = nil }
        // Known on the disk before the server is asked: the answer may never come, the app may be closed.
        var asked = item
        asked.asked = true
        save(asked)
        let story = try await service.send(payload)
        if let gone = recalled.first(where: { $0.id == item.id }) {
            // Not deleted now, it is looked for again.
            if (try? await service.delete([story.id])) != nil { forget(gone) }
            return .done
        }
        remove(item)
        onPublished?(story)
        return .done
    }

    private func process(_ start: StoryUploadItem) async -> Outcome {
        var item = start
        if item.stored == nil, item.phase == .uploading, let message = damage(item) { fail(&item, message); return .failed }
        do {
            if item.stored != nil || (item.phase == .uploading && item.ticket == nil && storage?() != nil) {
                return try await publishStored(&item)
            }
            if item.phase == .uploading {
                if item.ticket == nil || (item.ticket?.expires_at ?? 0) < Date().timeIntervalSince1970 + 60 {
                    item.ticket = try await service.beginUpload(kind: item.kind, size: item.size, sha256: item.sha256, coverMs: item.coverMs)
                    save(item)
                }
                guard let ticket = item.ticket else { return .later }
                let id = item.id
                try await uploader.upload(file: fileURL(item), size: item.size, ticket: ticket) { fraction in
                    Task { @MainActor [weak self] in self?.progressed(id, fraction) }
                }
                item.phase = .sending; item.progress = 1
                save(item)
            }
            guard let ticket = item.ticket else { item.phase = .uploading; save(item); return .later }
            // The same request ID after an unknown result returns the same story.
            return try await publish(item, item.draft.payload(uploadID: ticket.upload_id, requestID: item.requestID))
        } catch is StoryDeleted {
            // It went out, only the answer was lost, and was deleted since.
            remove(item); return .done
        } catch StoryUploadError.rejected(let message) {
            fail(&item, message); return .failed
        } catch StoryUploadError.expired {
            item.ticket = nil; item.phase = .uploading; save(item); return .later
        } catch let error as ChatError where error.reason == ChatError.lasting {
            // The file itself cannot be read or sealed: no repeat will do better.
            fail(&item, error.message); return .failed
        } catch let error as ChatError where (400..<500).contains(error.code) && error.code != 408 && error.code != 429 {
            // The file is gone from the server (24 hours passed) or used: upload again; otherwise a refusal.
            // By the server's reason; a server before the reasons said it in Russian words.
            item.asked = nil
            let again = ["file_missing", "file_uploading"].contains(error.reason ?? "")
                || (error.reason == nil && (error.message.contains("Загрузите") || error.message.contains("загружается")))
            if again { item.ticket = nil; item.phase = .uploading; save(item); return .later }
            fail(&item, error.message); return .failed
        } catch {
            return .later
        }
    }

    /// A story through the media storage: the file encrypted and uploaded once (its description kept with the item),
    /// then published; a file the stories service no longer finds is uploaded again.
    private func publishStored(_ item: inout StoryUploadItem) async throws -> Outcome {
        guard let request = storage?() else { return .later }
        if item.stored == nil {
            let id = item.id, places = uploads(item)
            let kept = MediaSending.Kept(file: places.first, thumbnail: places.last)
            let file = try await MediaSending.story(fileURL(item), kind: item.kind, coverMs: item.coverMs, kept: kept, request: request) { fraction in
                Task { @MainActor [weak self] in self?.progressed(id, fraction) }
            }
            item.stored = String(data: try JSONSerialization.data(withJSONObject: file), encoding: .utf8)
            item.phase = .sending; item.progress = 1
            save(item)
            // The storage has it all: the ciphertext takes no more room, and a file it loses goes up as a new one.
            for place in places { place.forget() }
        }
        guard let text = item.stored, let file = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else {
            item.stored = nil; save(item); return .later
        }
        do {
            return try await publish(item, item.draft.payload(file: file, requestID: item.requestID))
        } catch let error as ChatError where error.reason == "file_missing" {
            // The upload is gone (a day passed): the file goes up again.
            item.stored = nil; item.asked = nil; item.phase = .uploading; save(item); return .later
        }
    }

    private func fail(_ item: inout StoryUploadItem, _ message: String) {
        item.phase = .failed; item.error = message
        save(item)
    }

    private func progressed(_ id: String, _ fraction: Double) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].progress = fraction
        onChange?()
    }

    /// Sign-out: nothing of this account stays on the device.
    public func clear() {
        worker?.cancel(); worker = nil
        running?.work.cancel(); running = nil
        pause?.cancel(); pause = nil
        troubles = [:]
        for item in items + recalled { if let folder = folder(item) { try? FileManager.default.removeItem(at: folder) } }
        items.removeAll(); recalled.removeAll()
        onChange?()
    }
}
