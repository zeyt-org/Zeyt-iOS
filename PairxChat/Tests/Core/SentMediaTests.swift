import AVFoundation
import XCTest
@testable import PairxChatCore

/// What was sent is on the phone as if it had been downloaded: opening it asks the network for nothing (SentMedia).
@MainActor final class SentMediaTests: ScriptedChatCase {
    /// The app's MediaCache without its screens: the same files under the same keys.
    private final class Keeper: SentMediaKeeping, @unchecked Sendable {
        let files: AttachmentFiles
        private let lock = NSLock()
        private var events: [String] = []
        var log: [String] { lock.withLock { events } }
        init(_ root: URL) { files = AttachmentFiles(root: root) }
        func keep(_ media: SentMedia, account: String) async {
            lock.withLock { events.append("keep" + (media.preview ? " preview" : "")) }
            _ = try? files.store(media.file, account: account, kind: media.kind, key: AttachmentFiles.key(AttachmentFiles.identity(of: media.address!)), name: media.name ?? "x")
        }
        func drop(_ objects: [String], account: String) async { lock.withLock { events += objects.map { _ in "drop" } } }
        /// As a bubble or the player looks for it: by the message's address, with the account in it.
        func file(_ object: String, preview: Bool = false, account: String) -> URL? {
            var parts = URLComponents(url: MediaURL.file(base: URL(string: "https://api.example")!, object: object, preview: preview)!, resolvingAgainstBaseURL: false)!
            parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "pairx_session", value: account)]
            return files.localFile(account: account, key: AttachmentFiles.key(AttachmentFiles.identity(of: parts.url!)))
        }
    }

    private var stand: MediaStand!, folder: URL!, keeper: Keeper!
    private var refuses = false
    private let picture = Data(base64Encoded: demoPhotoBase64)!

    override func setUp() async throws {
        stand = try await MediaStand.start()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sent-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        keeper = Keeper(folder.appendingPathComponent("kept"))
        BucketRoute.shared.retryDelays = []
        server.features += ["encrypted_media", "albums"]; server.hosts = [stand.host]
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.chat("220"))
            case "messages": return self.page(50...50, params["conversation_id"] as! String)
            case "send": return self.refuses ? ScriptedServer.Refusal(code: 403, reason: nil) : ["message": self.json(self.message(60, "220", "", from: "1", key: params["client_message_id"] as? String))]
            case "send_album": return ["messages": (params["items"] as! [[String: Any]]).enumerated().map { self.json(self.message(60 + $0, "220", "", from: "1", key: $1["client_message_id"] as? String)) }]
            case let op where op.hasPrefix("media_upload_"): return try? self.stand.answer(op, params)
            default: return [String: Any]()
            }
        }
    }
    override func tearDown() async throws {
        try await super.tearDown()
        stand.stop(); BucketRoute.shared.retryDelays = [2, 5]
        EncryptedMedia.shared.forget(); try? FileManager.default.removeItem(at: folder)
    }
    private func chatStore() async throws -> ChatStore {
        let store = await connected(outbox: try FileOutboxStorage(account: "a", documents: folder))
        store.sentMedia = keeper
        return store
    }
    private func sent(_ op: String = "send") -> [String: Any]? { server.log.last { $0.op == op }?.params }
    private func bytes(_ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 ^ ($0 >> 9)) }) }
    private func opened(_ file: [String: Any]) throws -> Data {
        let id = file["object"] as! String, sealed = folder.appendingPathComponent(UUID().uuidString), plain = folder.appendingPathComponent(UUID().uuidString)
        try XCTUnwrap(stand.object(id)).write(to: sealed)
        let object = EncryptedObject(object: id, key: Data(base64Encoded: file["key"] as! String)!, sha256: Data(base64Encoded: file["sha256"] as! String)!, size: Int64(file["size"] as! String)!, mime: "")
        return try Data(contentsOf: EncryptedMedia.decrypt(sealed, object, into: plain))
    }
    private func transmit(_ store: ChatStore, _ media: MediaDraft? = nil, photo: PhotoDraft? = nil) async -> PendingMessage {
        let item = PendingMessage(key: ChatIDs.messageKey(), conversation: "220", text: "", status: .sending, photo: photo, media: media)
        await store.transmit(item)
        return item
    }

    func testAPhotoAndItsThumbnailAreKeptAsTheyWent() async throws {
        let store = try await chatStore()
        _ = await transmit(store, photo: PhotoDraft(id: ChatIDs.messageKey(), image: picture.base64EncodedString()))
        let file = try XCTUnwrap(sent()?["file"] as? [String: Any]), id = file["object"] as! String
        let whole = try XCTUnwrap(keeper.file(id, account: account)), small = try XCTUnwrap(keeper.file(id, preview: true, account: account))
        XCTAssertEqual(try Data(contentsOf: whole), try opened(file)); XCTAssertEqual(try Data(contentsOf: whole), picture)
        XCTAssertEqual(try Data(contentsOf: small), try opened(file["thumbnail"] as! [String: Any]))
        XCTAssertTrue(whole.path.contains("/photos/"))
        XCTAssertTrue(stand.reads.isEmpty, "nothing was asked of the storage")
    }

    func testAVideoIsKeptWithoutThePlaceItWasFilmedAt() async throws {
        let source = folder.appendingPathComponent("camera.mov")
        try await film(source)
        let store = try await chatStore(), size = Int64(try Data(contentsOf: source).count)
        _ = await transmit(store, MediaDraft(id: ChatIDs.messageKey(), kind: .video, name: "camera.mov", size: size, metadata: AttachmentMetadata(width: 320, height: 240, duration: 1), bytes: try Data(contentsOf: source), poster: picture))
        let file = try XCTUnwrap(sent()?["file"] as? [String: Any])
        let kept = try Data(contentsOf: try XCTUnwrap(keeper.file(file["object"] as! String, account: account)))
        XCTAssertEqual(kept, try opened(file), "the bytes a reader gets")
        XCTAssertNotNil(try Data(contentsOf: source).range(of: Data("+55.7558+037.6173".utf8)))
        XCTAssertNil(kept.range(of: Data("+55.7558+037.6173".utf8)), "the place stays with the original")
        XCTAssertNotNil(keeper.file(file["object"] as! String, preview: true, account: account))
        XCTAssertTrue(stand.reads.isEmpty)
        // The thumbnail does not wait for the file.
        XCTAssertGreaterThan(stand.mostAtOnce, 0)
    }

    func testEveryKindGoesWhereItsPlayerLooks() async throws {
        let store = try await chatStore()
        for (kind, name, place) in [(MediaKind.voice, "voice.m4a", "voice"), (.videoCircle, "circle.mp4", "circles"), (.file, "Отчёт.pdf", "files")] {
            _ = await transmit(store, MediaDraft(id: ChatIDs.messageKey(), kind: kind, name: name, size: 5000, metadata: AttachmentMetadata(duration: 3), bytes: bytes(5000)))
            let file = try XCTUnwrap(sent()?["file"] as? [String: Any]), kept = try XCTUnwrap(keeper.file(file["object"] as! String, account: account), name)
            XCTAssertTrue(kept.path.contains("/\(place)/"), kept.path)
            XCTAssertEqual(try Data(contentsOf: kept), bytes(5000))
            if kind == .file { XCTAssertEqual(kept.lastPathComponent, "Отчёт.pdf") }
        }
    }

    func testAnAlbumIsKeptItemByItem() async throws {
        let store = try await chatStore()
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: "220", text: "", status: .sending)
        item.album = (0..<3).map { AlbumItemDraft(key: $0 == 0 ? item.key : ChatIDs.messageKey(), photo: PhotoDraft(id: ChatIDs.messageKey(), image: picture.base64EncodedString()), width: 4, height: 3) }
        await store.transmit(item)
        let files = try XCTUnwrap(sent("send_album")?["items"] as? [[String: Any]]).map { $0["file"] as! [String: Any] }
        XCTAssertEqual(files.count, 3)
        for file in files { XCTAssertNotNil(keeper.file(file["object"] as! String, account: account)); XCTAssertNotNil(keeper.file(file["object"] as! String, preview: true, account: account)) }
    }

    /// The app was closed with the file up and the message not gone: only the ciphertext is left of what was sent.
    func testAfterARestartItIsOpenedFromItsCiphertext() async throws {
        let entry = folder.appendingPathComponent("entry"), content = bytes(300_000), source = folder.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: entry.appendingPathComponent("message.json")); try content.write(to: source)
        let place = FileKeptUpload(folder: entry, slot: "media")
        func media() -> EncryptedMedia { let media = EncryptedMedia(); media.connect(hosts: [stand.host], links: { _ in MediaURLs(urls: [:], expiresIn: 1) }); return media }
        let first = SentCopy(), before = try await media().upload(source, conversation: "1", request: stand.request, kept: place, copy: first)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(first.take())), content)
        let second = SentCopy(), after = try await media().upload(source, conversation: "1", request: stand.request, kept: place, copy: second)
        XCTAssertEqual(before.object, after.object)
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(second.take())), content)
    }

    func testARefusedMessageLeavesNothingBehind() async throws {
        let store = try await chatStore()
        refuses = true
        let item = await transmit(store, MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "a.bin", size: 10, bytes: bytes(10)))
        XCTAssertEqual(store.pending.first { $0.key == item.key }?.status, .failed)
        await wait("dropped") { self.keeper.log == ["keep", "drop"] }
    }

    /// A second of video with a place written in it, as the camera does.
    private func film(_ url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let place = AVMutableMetadataItem()
        place.identifier = .quickTimeMetadataLocationISO6709; place.dataType = kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String
        place.value = "+55.7558+037.6173/" as NSString
        writer.metadata = [place]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240])
        writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished(); await writer.finishWriting()
    }
}
