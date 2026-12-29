import CoreGraphics
import ImageIO
import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// Files of the media storage: the description a message carries, how the bubbles see
/// it, the addresses EncryptedMedia opens, and the core's format the phone encrypts and decrypts with.
final class EncryptedMediaTests: XCTestCase {
    private let object = "0f8fad5b-d9cb-469f-a165-70867728950e"
    private let thumb = "7c9e6679-7425-40de-944b-e07fc1f90ae7"
    private var key: String { Data(repeating: 7, count: 32).base64EncodedString() }
    private var sha: String { Data(repeating: 9, count: 32).base64EncodedString() }

    private func message(_ file: [String: Any]) throws -> Message {
        let json: [String: Any] = ["id": "10", "conversation_id": "1", "sender_id": "2", "text": "Доска", "created_at": 1, "file": file]
        return try JSONDecoder().decode(Message.self, from: JSONSerialization.data(withJSONObject: json))
    }

    override func tearDown() { EncryptedFiles.shared.forget() }

    func testAPhotoIsDrawnAsAPhotoAndItsKeysAreKept() throws {
        let m = try message(["object": object, "key": key, "sha256": sha, "size": "300000", "kind": "photo", "mime": "image/jpeg", "width": 1280, "height": 960,
                             "name": "", "duration_ms": 0, "waveform": [],
                             "thumbnail": ["object": thumb, "key": key, "sha256": sha, "size": "9000", "kind": "photo", "mime": "image/jpeg", "width": 320, "height": 240]])
        XCTAssertEqual(m.photo_id, object)
        XCTAssertEqual(m.photo?.width, 1280)
        XCTAssertEqual(m.photo?.preview, true)
        XCTAssertNil(m.media)
        XCTAssertNil(m.file?.name, "protobuf's empty defaults are no values")
        XCTAssertEqual(EncryptedFiles.shared.object(object)?.size, 300_000)
        XCTAssertEqual(EncryptedFiles.shared.thumbnail(of: object)?.object, thumb)
        // Kept on the phone and read back (HistoryCache): the same message, the photo still derived from the file.
        let again = try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(m))
        XCTAssertEqual(again, m)
        XCTAssertEqual(again.photo_id, object)
        let base = URL(string: "https://api.zeyt.org")!
        XCTAssertEqual(MediaURL.attachment(base: base, message: m)?.absoluteString, "https://api.zeyt.org/chat/files/\(object)")
        XCTAssertEqual(MediaURL.thumbnail(base: base, message: m)?.absoluteString, "https://api.zeyt.org/chat/files/\(object)?preview=1")
        XCTAssertEqual(MediaURL.fileObject(URL(string: "https://api.zeyt.org/chat/files/\(object)?preview=1&pairx_session=a")!)?.preview, true)
        XCTAssertNil(MediaURL.fileObject(URL(string: "https://api.zeyt.org/chat/files/../../etc")!))
    }

    func testVoiceVideoAndFilesAreAttachmentsOfTheirKinds() throws {
        let voice = try message(["object": object, "key": key, "sha256": sha, "size": 5000, "kind": "voice", "mime": "audio/mp4", "duration_ms": 3200,
                                 "waveform": Array(0..<64)])
        XCTAssertEqual(voice.media?.kind, .voice)
        XCTAssertEqual(voice.media?.metadata?.duration, 3.2)
        XCTAssertEqual(voice.media?.metadata?.waveform?.count, 64)
        XCTAssertNil(voice.photo_id)
        let round = try message(["object": object, "key": key, "sha256": sha, "size": 5000, "kind": "video", "mime": "video/mp4", "round": true])
        XCTAssertEqual(round.media?.isVideoCircle, true)
        let file = try message(["object": object, "key": key, "sha256": sha, "size": 3, "kind": "file", "mime": "application/pdf", "name": "Лекция.pdf"])
        XCTAssertEqual(file.media?.name, "Лекция.pdf")
        XCTAssertEqual(file.media?.size, 3)
    }

    func testADescriptionOutOfBoundsDrawsNoFileButKeepsItsMessage() throws {
        for broken: [String: Any] in [
            ["object": "../x", "key": key, "sha256": sha, "size": 1, "kind": "photo", "mime": "image/jpeg"],
            ["object": object, "key": "short", "sha256": sha, "size": 1, "kind": "photo", "mime": "image/jpeg"],
            ["object": object, "key": key, "sha256": sha, "size": "3000000000", "kind": "file", "mime": "x/y"],
            ["object": object, "key": key, "sha256": sha, "size": 1, "kind": "sticker", "mime": "image/png"],
        ] {
            let m = try message(broken)
            XCTAssertEqual(m.text, "Доска")
            XCTAssertNil(m.photo_id); XCTAssertNil(m.media)
            XCTAssertNil(MediaURL.attachment(base: URL(string: "https://api.zeyt.org")!, message: m))
        }
        XCTAssertNil(EncryptedFiles.shared.object(object), "no key is kept for a file not drawn")
    }

    func testOnlyTheStorageHostsAreTalkedTo() {
        let media = EncryptedMedia()
        media.connect(hosts: ["media.storage.example", "127.0.0.1:9000"], links: { _ in MediaURLs(urls: [:], expiresIn: 0) })
        XCTAssertTrue(media.available)
        XCTAssertTrue(media.allowed(URL(string: "https://media.storage.example/zeyt-media/o/ab/cd?X-Amz-Signature=1")!))
        XCTAssertFalse(media.allowed(URL(string: "http://media.storage.example/zeyt-media")!), "TLS only")
        XCTAssertFalse(media.allowed(URL(string: "https://evil.example/zeyt-media")!))
        XCTAssertFalse(media.allowed(URL(string: "https://user:pass@media.storage.example/x")!))
        #if DEBUG
        XCTAssertTrue(media.allowed(URL(string: "http://127.0.0.1:9000/zeyt-media/x")!), "the stand's storage in a Debug build")
        #endif
        media.disconnect()
        XCTAssertFalse(media.available)
    }

    func testLinksAreAskedTogetherAndKeptUntilTheirEnd() async throws {
        let media = EncryptedMedia()
        let asked = Asked()
        media.connect(hosts: ["s3.example"], links: { objects in
            await asked.add(objects)
            return MediaURLs(urls: Dictionary(uniqueKeysWithValues: objects.map { ($0, URL(string: "https://s3.example/\($0)")!) }), expiresIn: 900)
        })
        async let first = media.link(object)
        async let second = media.link(thumb)
        let (a, b) = try await (first, second)
        XCTAssertEqual(a.lastPathComponent, object); XCTAssertEqual(b.lastPathComponent, thumb)
        _ = try await media.link(object)
        let calls = await asked.calls
        XCTAssertEqual(calls.count, 1, "one media_urls for both, none for the kept link")
        XCTAssertEqual(Set(calls[0]), [object, thumb])
    }

    func testThePictureAndTheTypesSent() throws {
        // A 40×30 JPEG made by ImageIO itself.
        let context = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil); XCTAssertTrue(CGImageDestinationFinalize(destination))
        let jpeg = output as Data
        XCTAssertEqual(MediaSending.pixelSize(jpeg)?.width, 40)
        let small = try XCTUnwrap(MediaSending.scaled(jpeg, side: 24, quality: 0.4))
        XCTAssertEqual(MediaSending.pixelSize(small)?.width, 24)
        XCTAssertLessThanOrEqual(small.count, MediaSending.placeholderBytes)
        XCTAssertEqual(MediaSending.mime(kind: "video", name: "пара.mov", given: nil), "video/quicktime")
        XCTAssertEqual(MediaSending.mime(kind: "voice", name: "voice.m4a", given: nil), "audio/mp4")
        XCTAssertEqual(MediaSending.mime(kind: "file", name: "Лекция.pdf", given: nil), "application/pdf")
        XCTAssertEqual(MediaSending.mime(kind: "file", name: "без расширения", given: nil), "application/octet-stream")
    }

    /// What the phone uploads is the core's format, opened by the key and hash the message carries; a changed byte or
    /// another key opens nothing.
    func testTheCoreSealsAndOpensFiles() throws {
        let plain = EncryptedMedia.temporary("test-plain"), sealed = EncryptedMedia.temporary("test-sealed"), opened = EncryptedMedia.temporary("test-opened")
        defer { [plain, sealed, opened].forEach { try? FileManager.default.removeItem(at: $0) } }
        let content = Data((0..<200_000).map { UInt8($0 % 251) })
        try content.write(to: plain)
        let encrypted = try mediaEncryptFile(source: plain.path, destination: sealed.path)
        XCTAssertEqual(encrypted.size, 200_000)
        XCTAssertEqual(encrypted.key.count, 32)
        XCTAssertEqual(Int64(encrypted.ciphertextSize), Int64((try FileManager.default.attributesOfItem(atPath: sealed.path)[.size] as? Int) ?? 0))
        try mediaDecryptFile(key: encrypted.key, sha256: encrypted.sha256, size: encrypted.size, source: sealed.path, destination: opened.path)
        XCTAssertEqual(try Data(contentsOf: opened), content)
        try FileManager.default.removeItem(at: opened)
        XCTAssertThrowsError(try mediaDecryptFile(key: Data(repeating: 1, count: 32), sha256: encrypted.sha256, size: encrypted.size, source: sealed.path, destination: opened.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: opened.path), "nothing is written when the bytes are not the file")
        var changed = try Data(contentsOf: sealed); changed[100] ^= 1; try changed.write(to: sealed)
        XCTAssertThrowsError(try mediaDecryptFile(key: encrypted.key, sha256: encrypted.sha256, size: encrypted.size, source: sealed.path, destination: opened.path))
    }
}

private actor Asked {
    var calls: [[String]] = []
    func add(_ objects: [String]) { calls.append(objects) }
}
