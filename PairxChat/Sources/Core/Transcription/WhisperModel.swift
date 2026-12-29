import CryptoKit
import Foundation

/// The speech model of the enhanced transcription (Whisper large-v3-turbo, Argmax's Core ML build): about 650 MB
/// fetched once from our own bucket, never from a third party, and kept for the whole device. Every file is checked
/// against the list below, built into the app, so a file changed in the bucket is never used.
public struct SpeechModelManifest: Equatable, Sendable {
    public struct File: Equatable, Sendable {
        public let path: String
        public let size: Int64
        public let sha256: String
        public init(path: String, size: Int64, sha256: String) { self.path = path; self.size = size; self.sha256 = sha256 }
    }

    /// The folder's name in the bucket and on the device; also WhisperKit's name of the model.
    public let name: String
    public let base: URL
    public let files: [File]
    public var size: Int64 { files.reduce(0) { $0 + $1.size } }

    public init(name: String, base: URL, files: [File]) { self.name = name; self.base = base; self.files = files }

    /// The tokenizer's folder inside the model's (WhisperKit reads `tokenizer.json` there, without the network).
    public static let tokenizerFolder = "tokenizer"

    public static let whisper = SpeechModelManifest(
        name: "openai_whisper-large-v3-v20240930_turbo_632MB",
        // Our own bucket: every file is public, the bucket itself is not listed.
        base: URL(string: "https://zeyt-models.s3.de.io.cloud.ovh.net/whisper/openai_whisper-large-v3-v20240930_turbo_632MB/")!,
        files: whisperFiles)
}

private let whisperFiles: [SpeechModelManifest.File] = [
    // argmaxinc/whisperkit-coreml@0f63a7800b00, openai/whisper-large-v3@06f233fe06e7
    .init(path: "AudioEncoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "0dd9f529c744ed3c6be67f699588f7aadc4f366b5b7301dc31bd3f199944fbcc"),
    .init(path: "AudioEncoder.mlmodelc/coremldata.bin", size: 348, sha256: "ffa9eb76e8e9d9be75a4d527e5249e61d67fd43081c5aa110fd24efa6c8c5ea3"),
    .init(path: "AudioEncoder.mlmodelc/metadata.json", size: 1974, sha256: "2cd0538f90a012de3f07d38669026d527490eff1dcfd2479a81c48206a90f0a2"),
    .init(path: "AudioEncoder.mlmodelc/model.mil", size: 7589739, sha256: "ef5a252831e61bb91d6547fe1add3d0658895b518d47d70004322b40a2192668"),
    .init(path: "AudioEncoder.mlmodelc/weights/weight.bin", size: 421968768, sha256: "e4740fa28ed65907af754af893dfce98473fafb84dd8d718ad346985fe7678c1"),
    .init(path: "MelSpectrogram.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "c5be419f8622083ac7046306400643539f0e7577c843448c36defc090d41e7ce"),
    .init(path: "MelSpectrogram.mlmodelc/coremldata.bin", size: 329, sha256: "98efa1e351b759e078c4044668926d32bee886caf7596ae897e08e21da45565a"),
    .init(path: "MelSpectrogram.mlmodelc/metadata.json", size: 1850, sha256: "2bc552e09a6f124d9e6c178dd1a6979e010206acb26308b2224887c9dcbeb35f"),
    .init(path: "MelSpectrogram.mlmodelc/model.mil", size: 10143, sha256: "c270b95b5f81d7f7d0b8a3e8f991d4e5812a37cad29349868a35b91f3a6a4463"),
    .init(path: "MelSpectrogram.mlmodelc/weights/weight.bin", size: 373376, sha256: "009d9fb8f6b589accfa08cebf1c712ef07c3405229ce3cfb3a57ee033c9d8a49"),
    .init(path: "TextDecoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "4b5119bdc621c3c494f63846dc3ed43852e88826fc3b6345d42272d4b7e67724"),
    .init(path: "TextDecoder.mlmodelc/coremldata.bin", size: 633, sha256: "605dad4099a82cf2c7afe93e6d8e322f1c16d4160ab27bd017ec2517b81c1bdd"),
    .init(path: "TextDecoder.mlmodelc/metadata.json", size: 4924, sha256: "e3ce6d83884552ffcc2c34799e8e1211dcda59f1aaea5a79bf988c6cd16abbf0"),
    .init(path: "TextDecoder.mlmodelc/model.mil", size: 217177, sha256: "ebaf8566f367b6465276c3ed57bb99063888fa955b67828585bf19db24c85f56"),
    .init(path: "TextDecoder.mlmodelc/weights/weight.bin", size: 203199860, sha256: "d69700903d518ada33170ab77faaaf464496fb9ff65752c6d5a6109aa2fb02db"),
    .init(path: "TextDecoderContextPrefill.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "97639d36c7b137ea51c3c39b175911788f4d4a601ab03cd67a4b14164c3145e1"),
    .init(path: "TextDecoderContextPrefill.mlmodelc/coremldata.bin", size: 380, sha256: "2c159f5c862ec187092ea58e755d8c0b298952e22f3d75da023d7693c1c7389e"),
    .init(path: "TextDecoderContextPrefill.mlmodelc/metadata.json", size: 2240, sha256: "eb88dc350fa6748a8bc3fa5fb10958152c138752ebbbac1824d2f99b4c9fc068"),
    .init(path: "TextDecoderContextPrefill.mlmodelc/model.mil", size: 4092, sha256: "990ff5052fd817e28ba7c34d9d06d324c69c7c0630b6eaac9cfdf08329dbcb34"),
    .init(path: "TextDecoderContextPrefill.mlmodelc/weights/weight.bin", size: 12288192, sha256: "1310070082639173e9d81508c5f220692d489e85655aa6883cc1c7506da7fcfd"),
    .init(path: "config.json", size: 1149, sha256: "f01d83dd891791d6f12421c05d3ed8ebbe70866f10d6c9a7a7e80b558ce5a0f1"),
    .init(path: "generation_config.json", size: 2767, sha256: "7fbb053a023be11fbeccd8421811610308143daa93d9617c52aab4a0fa1491c6"),
    .init(path: "tokenizer/tokenizer.json", size: 2480617, sha256: "6d8cbd7cd0d8d5815e478dac67b85a26bbe77c1f5e0c6d76d1ce2abc0e5f21ca"),
    .init(path: "tokenizer/tokenizer_config.json", size: 282843, sha256: "844b642c73a91359722f47b35705f7174686df33d252695d8572cf9ac03a6389"),
]

/// Which transcription the person chose: asked once, at the first voice message transcribed.
public enum SpeechModelChoice: String, Sendable {
    /// Not asked yet: the next transcription offers the model.
    case undecided
    /// The phone's own recognition (OnDeviceSpeech); the model may still be fetched later in «Хранилище».
    case builtIn
    /// The model: fetched, or being fetched; until it is ready the phone's own recognition is used.
    case enhanced
}

/// Why the model could not be fetched.
public enum SpeechModelFailure: Error, Equatable, Sendable {
    /// Less free room on the device than the rest of the model needs.
    case noSpace
    /// The connection broke or the bucket did not answer as expected; what was fetched is kept for the next try.
    case network
    /// A file did not match the list built into the app; it is removed.
    case corrupt
}

/// One file of the model fetched from `offset` to its end and appended to `file`. `progress` receives the bytes
/// appended so far in this call. Thrown errors other than `SpeechModelFailure` and cancellation count as `.network`.
public protocol SpeechModelFetching: Sendable {
    func fetch(_ url: URL, from offset: Int64, appendingTo file: URL, progress: @escaping @Sendable (Int64) -> Void) async throws
}

/// The model on the device: `<root>/<name>/` once complete, `<root>/<name>.partial/` while it is being fetched (each
/// file growing as `<path>.part` until it is checked). Excluded from backups: it can always be fetched again.
public final class SpeechModelInstaller: Sendable {
    public let manifest: SpeechModelManifest
    public let root: URL
    private let fetcher: SpeechModelFetching
    /// Room left free beside the model, so the phone is never filled to the last byte.
    public static let reserve: Int64 = 200_000_000
    private static let complete = ".complete"

    public init(manifest: SpeechModelManifest = .whisper, root: URL, fetcher: SpeechModelFetching) {
        self.manifest = manifest; self.root = root; self.fetcher = fetcher
    }

    /// The app's own folder for models, beside its other data.
    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SpeechModels", isDirectory: true)
    }

    public var folder: URL { root.appendingPathComponent(manifest.name, isDirectory: true) }
    private var partial: URL { root.appendingPathComponent(manifest.name + ".partial", isDirectory: true) }

    /// The complete model's folder, or nil while it is not on the device.
    public var installed: URL? {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(Self.complete).path) ? folder : nil
    }

    /// Whether a fetch was started and not finished: the next `install` continues it.
    public var started: Bool { FileManager.default.fileExists(atPath: partial.path) }

    /// Bytes of the model already on the device, complete or not.
    public func fetchedBytes() -> Int64 {
        if installed != nil { return manifest.size }
        return manifest.files.reduce(0) { sum, file in
            let done = partial.appendingPathComponent(file.path)
            if let size = Self.size(done), size == file.size { return sum + size }
            return sum + min(Self.size(partial.appendingPathComponent(file.path + ".part")) ?? 0, file.size)
        }
    }

    /// Fetches what is missing, checks every file and moves the model into place. `progress` receives the bytes on the
    /// device out of `manifest.size`. Cancelling keeps what was fetched for the next call.
    public func install(available: Int64? = nil, progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        if let installed { progress(manifest.size); return installed }
        let manager = FileManager.default
        try manager.createDirectory(at: partial, withIntermediateDirectories: true)
        Self.excludeFromBackup(root)
        removeOthers()
        var done = fetchedBytes()
        let free = available ?? Self.freeSpace(at: root)
        if let free, manifest.size - done + Self.reserve > free { throw SpeechModelFailure.noSpace }
        progress(done)

        for file in manifest.files {
            try Task.checkCancellation()
            let target = partial.appendingPathComponent(file.path)
            if Self.size(target) == file.size { continue }
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let part = target.appendingPathExtension("part")
            var offset = Self.size(part) ?? 0
            if offset > file.size { try? manager.removeItem(at: part); offset = 0; done = fetchedBytes() }
            if !manager.fileExists(atPath: part.path) { manager.createFile(atPath: part.path, contents: nil) }
            if offset < file.size {
                let before = done
                do {
                    try await fetcher.fetch(manifest.base.appendingPathComponent(file.path), from: offset, appendingTo: part) { added in
                        progress(before + added)
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch let failure as SpeechModelFailure {
                    throw failure
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    throw SpeechModelFailure.network
                }
            }
            let size = Self.size(part) ?? 0
            guard size == file.size, try Self.sha256(of: part) == file.sha256 else {
                // A wrong or damaged file: gone, so that the next try fetches it whole.
                try? manager.removeItem(at: part)
                throw SpeechModelFailure.corrupt
            }
            try manager.moveItem(at: part, to: target)
            done = fetchedBytes()
            progress(done)
        }
        try Data().write(to: partial.appendingPathComponent(Self.complete))
        if manager.fileExists(atPath: folder.path) { try manager.removeItem(at: folder) }
        try manager.moveItem(at: partial, to: folder)
        progress(manifest.size)
        return folder
    }

    /// Removes the model, complete or not, and anything left by earlier models.
    public func remove() {
        try? FileManager.default.removeItem(at: root)
    }

    /// Earlier models (another name) are never used again: their room is given back.
    private func removeOthers() {
        let keep: Set<String> = [manifest.name, manifest.name + ".partial"]
        let items = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for item in items where !keep.contains(item) { try? FileManager.default.removeItem(at: root.appendingPathComponent(item)) }
    }

    static func size(_ url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while true {
            let chunk = try autoreleasepool { try handle.read(upToCount: 1 << 20) } ?? Data()
            if chunk.isEmpty { break }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func freeSpace(at url: URL) -> Int64? {
        var probe = url
        while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 { probe.deleteLastPathComponent() }
        return (try? probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    static func excludeFromBackup(_ url: URL) {
        var url = url
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

/// Fetches a model file with a byte range from where an earlier try stopped, writing it as it arrives: a 420 MB file
/// is never held in memory, and a broken connection loses only what was in flight.
public final class SpeechModelDownloader: NSObject, SpeechModelFetching, URLSessionDataDelegate, @unchecked Sendable {
    private final class Transfer {
        let handle: FileHandle
        let progress: @Sendable (Int64) -> Void
        let offset: Int64
        var added: Int64 = 0
        var continuation: CheckedContinuation<Void, Error>?
        init(handle: FileHandle, offset: Int64, progress: @escaping @Sendable (Int64) -> Void) { self.handle = handle; self.offset = offset; self.progress = progress }
    }

    private let lock = NSLock()
    private var transfers: [Int: Transfer] = [:]
    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 60
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }()

    public override init() { super.init() }

    public func fetch(_ url: URL, from offset: Int64, appendingTo file: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(offset))
        try handle.seekToEnd()
        var request = URLRequest(url: url)
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        let transfer = Transfer(handle: handle, offset: offset, progress: progress)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock { transfer.continuation = continuation; transfers[task.taskIdentifier] = transfer }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let transfer = lock.withLock({ transfers[dataTask.taskIdentifier] }), let http = response as? HTTPURLResponse else {
            return completionHandler(.cancel)
        }
        switch http.statusCode {
        case 206 where transfer.offset > 0: completionHandler(.allow)
        case 200:
            // The whole file despite the range: start it over.
            if transfer.offset > 0 { try? transfer.handle.truncate(atOffset: 0) }
            completionHandler(.allow)
        default:
            finish(dataTask.taskIdentifier, SpeechModelFailure.network)
            completionHandler(.cancel)
        }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let transfer = lock.withLock({ transfers[dataTask.taskIdentifier] }) else { return }
        do {
            try transfer.handle.write(contentsOf: data)
            transfer.added += Int64(data.count)
            transfer.progress(transfer.added)
        } catch {
            dataTask.cancel()
            finish(dataTask.taskIdentifier, SpeechModelFailure.noSpace)
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error as? URLError, error.code == .cancelled { return finish(task.taskIdentifier, CancellationError()) }
        finish(task.taskIdentifier, error.map { _ in SpeechModelFailure.network })
    }

    private func finish(_ id: Int, _ error: Error?) {
        guard let transfer = lock.withLock({ transfers.removeValue(forKey: id) }) else { return }
        try? transfer.handle.synchronize()
        if let error { transfer.continuation?.resume(throwing: error) } else { transfer.continuation?.resume() }
    }
}

/// The person's answer to the offer of the model, kept for the device (not the account): the model is the device's too.
public struct SpeechModelPreference: @unchecked Sendable {
    public static let key = "zeyt.transcription.model.v1"
    private let defaults: UserDefaults
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public var choice: SpeechModelChoice {
        get { defaults.string(forKey: Self.key).flatMap(SpeechModelChoice.init(rawValue:)) ?? .undecided }
        nonmutating set { defaults.set(newValue.rawValue, forKey: Self.key) }
    }
}
