import AVFoundation
import UniformTypeIdentifiers

/// A chat video for the player that starts at once: a file already kept on the phone (AttachmentStore) or a demo file
/// plays from disk; otherwise the player's requests for ranges of the file go to the server with the chat ticket and
/// their bytes are handed on as they come, so the video starts before it has all come.
///
/// The player asks through a scheme of its own (`pairx-stream`), the documented way to sign its requests
/// (AVAssetResourceLoaderDelegate), rather than an undocumented header option of AVURLAsset.
///
/// A request that reads the whole file from its start (the player's usual one for a chat video) is also written to a
/// file as it goes; when all of it has come, the file is kept (MediaCache), so the video plays from the phone next time
/// without being downloaded again.
///
/// A video of the media storage (EncryptedMedia) plays through EncryptedVideoLoader, segment by segment, and is kept the
/// same way once every segment has come.
final class VideoStream: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private static let scheme = "pairx-stream"
    private let source: URL
    private let queue = DispatchQueue(label: "org.pairx.video-stream")
    /// The player's requests are one download to the dispatcher.
    private let group = FetchGroup()
    /// Requests being served, by request; touched on `queue` only.
    private var serving: [ObjectIdentifier: Task<Void, Never>] = [:]

    /// The asset to play, and the loader that must live as long as it (nil for a file on disk).
    @MainActor static func asset(for url: URL) -> (asset: AVURLAsset, stream: AnyObject?) {
        if let file = AttachmentStore.shared.localFile(for: url) { return (AVURLAsset(url: file), nil) }
        if url.isFileURL { return (AVURLAsset(url: url), nil) }
        if AttachmentURL.isEncrypted(url), let (object, _) = try? AttachmentURL.encryptedObject(url) {
            let loader = EncryptedVideoLoader(object, stream: EncryptedStreams.shared.stream(object))
            let account = PairxChatMedia.account, stream = loader.stream
            Task { await keep(stream, url, account) }
            return (loader.asset(), loader)
        }
        let stream = VideoStream(source: url)
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.scheme = scheme
        let asset = AVURLAsset(url: components?.url ?? url)
        asset.resourceLoader.setDelegate(stream, queue: stream.queue)
        return (asset, stream)
    }

    /// Once all of the video has come, played or fetched ahead, it is kept.
    private static func keep(_ stream: EncryptedStream, _ url: URL, _ account: String) async {
        await stream.whenWhole { file in
            if (try? MediaCache.shared.store(file: file, for: url, kind: .videos, name: Strings.Profile.videoFileName, account: account)) == nil {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Fetches a video seen but not yet asked for (a bubble on screen, the viewer's next page) as far as the rules let it
    /// (MediaAutoload): all of it, or the beginning, so that a tap starts it at once. After a moment, so that nothing is fetched
    /// for what is only scrolled past; the task is cancelled when it goes. Nil when there is nothing to fetch: the video is not of
    /// the media storage.
    @MainActor static func warm(_ url: URL, after delay: TimeInterval = 0.4) -> Task<Void, Never>? {
        guard AttachmentURL.isEncrypted(url), let (object, _) = try? AttachmentURL.encryptedObject(url), object.mime.hasPrefix("video/") else { return nil }
        let account = PairxChatMedia.account
        return Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled, account == PairxChatMedia.account, MediaCache.shared.file(for: url, touch: false) == nil else { return }
            let rules = MediaAutoload.shared, whole = rules.loads(.video, size: object.size)
            guard whole || rules.loads(.videoStart, size: object.size) else { return }
            let stream = EncryptedStreams.shared.stream(object)
            if whole { await keep(stream, url, account) }
            try? await rules.whileAllowed(whole ? .video : .videoStart, size: object.size) { () async throws -> Void in
                if whole { try await stream.load() } else { await stream.warm() }
            }
        }
    }

    /// Fetches all of a video of the storage for the reserve and keeps it. Opened meanwhile, it plays from the same segments:
    /// nothing is fetched twice.
    static func reserve(_ url: URL, account: String) async throws {
        let (object, _) = try AttachmentURL.encryptedObject(url), stream = EncryptedStreams.shared.stream(object)
        await keep(stream, url, account)
        try await stream.load(want: .reserve)
        guard MediaCache.shared.file(for: url, touch: false) != nil else { throw URLError(.cannotCreateFile) }
    }

    private init(source: URL) { self.source = source }

    deinit { serving.values.forEach { $0.cancel() } }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        let key = ObjectIdentifier(loadingRequest)
        let source = source, group = group
        serving[key] = Task { [weak self] in
            // What a player asks for goes at once, and what is only read ahead waits for it.
            _ = try? await FetchWant.$current.withValue(.opened) { try await MediaDispatcher.shared.run(in: group) { await Self.serve(loadingRequest, source: source) } }
            self?.queue.async { self?.serving[key] = nil }
        }
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        serving.removeValue(forKey: ObjectIdentifier(loadingRequest))?.cancel()
    }

    private static func serve(_ loading: AVAssetResourceLoadingRequest, source: URL) async {
        var request = AttachmentURL.authorizedRequest(source)
        if let data = loading.dataRequest {
            let offset = data.currentOffset != 0 ? data.currentOffset : data.requestedOffset
            let length = data.requestsAllDataToEndOfResource ? nil : Int64(data.requestedLength) - (offset - data.requestedOffset)
            request.setValue(MediaRange.header(offset: offset, length: length), forHTTPHeaderField: "Range")
        }
        let account = PairxChatMedia.account
        // Only a read of the whole file from its first byte can become the kept copy.
        let whole = loading.dataRequest.map { ($0.currentOffset != 0 ? $0.currentOffset : $0.requestedOffset) == 0 && $0.requestsAllDataToEndOfResource } ?? false
        var copy: FileHandle?
        var copyURL: URL?
        if whole {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("pairx-stream-\(UUID().uuidString).mp4")
            if FileManager.default.createFile(atPath: file.path, contents: nil) { copy = try? FileHandle(forWritingTo: file); copyURL = file }
        }
        defer {
            try? copy?.close()
            if let copyURL { try? FileManager.default.removeItem(at: copyURL) }
        }
        do {
            let (bytes, total, mime) = try await PairxChatMedia.session.stream(for: request)
            if let info = loading.contentInformationRequest {
                info.contentType = mime.flatMap { UTType(mimeType: $0)?.identifier } ?? AVFileType.mp4.rawValue
                info.contentLength = total
                info.isByteRangeAccessSupported = true
            }
            guard let data = loading.dataRequest else { loading.finishLoading(); return }
            // Handed on in pieces, so the player can begin with the first ones.
            var piece = Data()
            piece.reserveCapacity(64 * 1024)
            var received: Int64 = 0
            for try await byte in bytes {
                piece.append(byte)
                if piece.count >= 64 * 1024 {
                    try Task.checkCancellation()
                    data.respond(with: piece)
                    try? copy?.write(contentsOf: piece)
                    received += Int64(piece.count)
                    piece.removeAll(keepingCapacity: true)
                }
            }
            if !piece.isEmpty {
                data.respond(with: piece)
                try? copy?.write(contentsOf: piece)
                received += Int64(piece.count)
            }
            loading.finishLoading()
            // All of it came: the copy is the file, kept for the next time.
            if let handle = copy, let file = copyURL, received == total {
                try? handle.close(); copy = nil
                if (try? MediaCache.shared.store(file: file, for: source, kind: .videos, name: Strings.Profile.videoFileName, account: account)) != nil { copyURL = nil }
            }
        } catch {
            if !Task.isCancelled, !loading.isCancelled { loading.finishLoading(with: error) }
        }
    }
}
