import AVFoundation
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What the phone does with a file before its message goes, where the server has `encrypted_media`: the thumbnail and the blurred placeholder of a photo or a video, the
/// description the message carries, and the encrypted uploads of the file and its thumbnail (EncryptedMedia).
///
/// The photo itself was made by the picker (re-encoded JPEG without the original's metadata); a voice message and a
/// file go as they were recorded or picked, a video without its metadata (MoviePrivacy) and with its index in front (MovieFile).
enum MediaSending {
    /// What of one attachment is in the storage already: the file, its thumbnail. A send that fails later — the connection
    /// went, an answer was lost — goes on from there instead of encrypting and uploading up to 2 GiB again. In memory only; `file` and
    /// `thumbnail` remember the uploads themselves, a big one part by part.
    final class Kept: @unchecked Sendable {
        /// The storage drops what no message holds after a day; well before that it is made anew.
        static let lifetime: TimeInterval = 12 * 3600
        private let lock = NSLock()
        private var parts: [String: UploadedObject] = [:]
        let since = Date()
        /// Where the uploads are kept between attempts, those of the queue's folder between launches too.
        let file: KeptUpload, thumbnail: KeptUpload
        init(file: KeptUpload? = nil, thumbnail: KeptUpload? = nil) { self.file = file ?? MemoryKeptUpload(); self.thumbnail = thumbnail ?? MemoryKeptUpload() }
        /// The bytes of the file as they went.
        let copy = SentCopy()
        private var ready: [SentMedia] = [], objects: [String] = []
        /// What goes to the phone's own media once the message goes (`SentMediaKeeping`), and what went there.
        func sent(_ media: SentMedia) { lock.withLock { ready.append(media) } }
        func takeSent() -> [SentMedia] { lock.withLock { let all = ready; ready = []; objects += all.filter { !$0.preview }.map(\.object); return all } }
        var handedOver: [String] { lock.withLock { objects } }
        deinit { ready.forEach { try? FileManager.default.removeItem(at: $0.file) } }
        func once(_ part: String, _ upload: () async throws -> UploadedObject) async throws -> UploadedObject {
            if let done = lock.withLock({ parts[part] }) { return done }
            let made = try await upload()
            lock.withLock { parts[part] = made }
            return made
        }
    }

    /// Up to 320 px on the long side, as the server bounds a thumbnail.
    static let thumbnailSide = 320
    static let placeholderSide = 24
    static let placeholderBytes = 1024

    /// The `file` of a `send` for a photo.
    static func photo(_ jpeg: Data, conversation: String, kept: Kept = Kept(), request: @escaping EncryptedMedia.Request, progress: UploadProgress?) async throws -> [String: Any] {
        let source = try write(jpeg)
        defer { try? FileManager.default.removeItem(at: source) }
        let size = pixelSize(jpeg)
        return try await describe(source, kind: "photo", mime: "image/jpeg", name: nil, width: size?.width, height: size?.height, duration: nil, waveform: nil,
                                  round: false, picture: jpeg, conversation: conversation, kept: kept, request: request, progress: progress)
    }

    /// The `file` of a `send` for a video, a round video, a voice message or a file. `poster`: a video's first frame
    /// the picker kept, if any.
    static func media(_ draft: MediaDraft, poster: Data?, conversation: String, kept: Kept = Kept(), request: @escaping EncryptedMedia.Request, progress: UploadProgress?) async throws -> [String: Any] {
        // A big file is read from where the queue keeps it; small bytes go through a file of their own.
        let source = try draft.file ?? write(draft.bytes)
        defer { if draft.file == nil { try? FileManager.default.removeItem(at: source) } }
        let kind: String
        switch draft.kind {
        case .video, .videoCircle: kind = "video"
        case .voice: kind = "voice"
        case .file: kind = "file"
        }
        let metadata = draft.metadata
        var picture = poster
        if kind == "video", picture == nil { picture = await frame(of: source, name: draft.name) }
        return try await describe(source, kind: kind, mime: mime(kind: kind, name: draft.name, given: metadata?.mime), name: draft.kind == .file ? draft.name : nil,
                                  width: metadata?.width, height: metadata?.height, duration: metadata?.duration, waveform: draft.kind == .voice ? metadata?.waveform : nil,
                                  round: draft.kind == .videoCircle, picture: picture, conversation: conversation, kept: kept, request: request, progress: progress)
    }

    /// The `file` of a `story_send`: a story's photo or video of the editor, with
    /// its size and length — the stories service takes nothing without them — and its cover: the video's frame at
    /// `coverMs`, or the photo made small. `kept`: the uploads in the story's folder, so that a repeat goes on with them.
    static func story(_ source: URL, kind: String, coverMs: Int, kept: Kept = Kept(), request: @escaping EncryptedMedia.Request, progress: UploadProgress?) async throws -> [String: Any] {
        var width: Int?, height: Int?, duration: Double?, picture: Data?
        if kind == "video" {
            let asset = AVURLAsset(url: source)
            duration = try? await asset.load(.duration).seconds
            if let track = try? await asset.loadTracks(withMediaType: .video).first, let (natural, transform) = try? await track.load(.naturalSize, .preferredTransform) {
                let shown = natural.applying(transform)
                width = Int(abs(shown.width).rounded()); height = Int(abs(shown.height).rounded())
            }
            picture = await frame(of: source, at: Double(coverMs) / 1000)
        } else {
            picture = try? Data(contentsOf: source)
            if let picture, let size = pixelSize(picture) { width = size.width; height = size.height }
        }
        let mime = kind == "video" ? "video/mp4" : "image/jpeg"
        return try await describe(source, kind: kind == "video" ? "video" : "photo", mime: mime, name: nil, width: width, height: height, duration: duration,
                                  waveform: nil, round: false, picture: picture, conversation: "", kept: kept, request: request, progress: progress, story: true)
    }

    private static func describe(_ source: URL, kind: String, mime: String, name: String?, width: Int?, height: Int?, duration: Double?, waveform: [Int]?,
                                 round: Bool, picture: Data?, conversation: String, kept: Kept = Kept(), request: @escaping EncryptedMedia.Request,
                                 progress: UploadProgress?, story: Bool = false) async throws -> [String: Any] {
        let thumbnail = picture.flatMap { scaled($0, side: thumbnailSide, quality: 0.75) }
        let placeholder = picture.flatMap { scaled($0, side: placeholderSide, quality: 0.4) }.flatMap { $0.count <= placeholderBytes ? $0 : nil }
        // The thumbnail is a small part of the work: the file's bytes are what the ring shows.
        // Both at once: the thumbnail is up long before the file is.
        async let smaller = upload(thumbnail: thumbnail, conversation: conversation, kept: kept, request: request, story: story)
        let uploaded = try await kept.once("file") {
            try await EncryptedMedia.shared.upload(source, conversation: conversation, request: request, progress: { share in progress?(share * 0.97) }, story: story, kept: kept.file,
                                                   copy: story ? nil : kept.copy) {
                kind == "video" ? try await video(source, quickTime: mime == "video/quicktime") : nil
            }
        }
        var file: [String: Any] = ["object": uploaded.object, "key": uploaded.key.base64EncodedString(), "sha256": uploaded.sha256.base64EncodedString(),
                                   "size": String(uploaded.size), "kind": kind, "mime": mime]
        if let name, !name.isEmpty { file["name"] = name }
        if let width, width > 0 { file["width"] = width }
        if let height, height > 0 { file["height"] = height }
        if let duration, duration > 0, kind != "photo" { file["duration_ms"] = Int((duration * 1000).rounded()) }
        if let waveform, !waveform.isEmpty { file["waveform"] = waveform.prefix(64).map { min(max($0, 0), 255) } }
        if round { file["round"] = true }
        if let placeholder { file["placeholder"] = placeholder.base64EncodedString() }
        if !story, let whole = kept.copy.take() {
            kept.sent(SentMedia(object: uploaded.object, preview: false, kind: round ? .circles : kind == "photo" ? .photos : kind == "video" ? .videos : kind == "voice" ? .voice : .files, name: name, file: whole))
            if let thumbnail, let picture = try? write(thumbnail) { kept.sent(SentMedia(object: uploaded.object, preview: true, kind: .photos, name: nil, file: picture)) }
        }
        if let thumbnail, let small = try await smaller {
            var thumb: [String: Any] = ["object": small.object, "key": small.key.base64EncodedString(), "sha256": small.sha256.base64EncodedString(),
                                        "size": String(small.size), "kind": "photo", "mime": "image/jpeg"]
            if let size = pixelSize(thumbnail) { thumb["width"] = size.width; thumb["height"] = size.height }
            file["thumbnail"] = thumb
        }
        progress?(1)
        return file
    }

    private static func upload(thumbnail: Data?, conversation: String, kept: Kept, request: @escaping EncryptedMedia.Request, story: Bool) async throws -> UploadedObject? {
        guard let thumbnail else { return nil }
        return try await kept.once("thumbnail") {
            let picture = try write(thumbnail)
            defer { try? FileManager.default.removeItem(at: picture) }
            return try await EncryptedMedia.shared.upload(picture, conversation: conversation, request: request, story: story, kept: kept.thumbnail)
        }
    }

    /// What is sent of a video: without the place, the device and the dates its camera wrote in it (MoviePrivacy), and with its
    /// index in front, so that it plays from its first bytes (MovieFile). A new temporary file; nil: it goes as it is.
    static func video(_ source: URL, quickTime: Bool) async throws -> URL? {
        guard let clean = try await MoviePrivacy.cleaned(source, quickTime: quickTime) else { return nil }
        guard let ordered = MovieFile.indexedFirst(clean) else { return clean }
        try? FileManager.default.removeItem(at: clean)
        return ordered
    }

    /// The bytes in a file of their own, readable only while the phone is unlocked once.
    static func write(_ data: Data) throws -> URL {
        let file = EncryptedMedia.temporary("source")
        do { try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        catch { throw ChatError.server(code: 0, message: Strings.Media.attachmentUnreadable) }
        return file
    }

    static func pixelSize(_ image: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let rotated = (properties[kCGImagePropertyOrientation] as? Int).map { (5...8).contains($0) } ?? false
        return rotated ? (height, width) : (width, height)
    }

    /// A page's picture for a link's card in a protected chat (ChatStore+Links.swift): whatever the site gave, as a
    /// JPEG of this app's own making. nil when it is no picture.
    static func linkPicture(_ image: Data) -> Data? { scaled(image, side: 1280, quality: 0.82) }

    /// A JPEG of the picture no longer than `side` on its long side, upright, without its metadata.
    static func scaled(_ image: Data, side: Int, quality: Double) -> Data? {
        guard let source = CGImageSourceCreateWithData(image as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceShouldCacheImmediately: true]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, thumbnail, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// A video's first frame as JPEG, when the system can read the video.
    static func frame(of file: URL, name: String) async -> Data? {
        // The player tells the format by the extension.
        let ext = URL(fileURLWithPath: name).pathExtension.isEmpty ? "mp4" : URL(fileURLWithPath: name).pathExtension
        let named = file.appendingPathExtension(ext)
        guard (try? FileManager.default.linkItem(at: file, to: named)) != nil || (try? FileManager.default.copyItem(at: file, to: named)) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: named) }
        return await frame(of: named, at: 0)
    }

    /// The video's frame at `seconds` as JPEG, when the system can read the video (a file with its extension).
    static func frame(of named: URL, at seconds: Double) async -> Data? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: named))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: thumbnailSide * 2, height: thumbnailSide * 2)
        guard let image = try? await generator.image(at: CMTime(seconds: max(0, seconds), preferredTimescale: 600)).image else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// The MIME type of what is sent: a video as MP4 or QuickTime, a voice message as M4A or WebM, a file by its name.
    static func mime(kind: String, name: String, given: String?) -> String {
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        switch kind {
        case "video": return ext == "mov" ? "video/quicktime" : "video/mp4"
        case "voice": return ext == "webm" ? "audio/webm" : ext == "ogg" || ext == "opus" ? "audio/ogg" : "audio/mp4"
        default:
            if let given, given.contains("/"), given.count <= 127 { return given.lowercased() }
            return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
    }
}
