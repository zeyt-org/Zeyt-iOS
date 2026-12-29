import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// A bot's file taken into a protected chat: the bot's object is decrypted on the
/// phone, checked against its bytes and handed to the queue as the person's own attachment. The storage's download is
/// a fake here; the encryption and the video are real.
final class BotFileTests: XCTestCase {
    /// A bot's upload: the plain file encrypted as `bots` does (`zeyt-media`), and the description it gives.
    private struct Upload {
        var file: MediaFile
        var ciphertext: URL
    }

    private var made: [URL] = []
    /// The signed link `bot_inline_take` hands out.
    private let link = URL(string: "https://s3.example/zeyt-media/o/1?X-Amz-Signature=1")!

    override func tearDown() {
        made.forEach { try? FileManager.default.removeItem(at: $0) }
        made.removeAll()
        EncryptedFiles.shared.forget()
    }

    private func temporary(_ ext: String = "") -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("bot-test-\(UUID().uuidString)" + (ext.isEmpty ? "" : ".\(ext)"))
        made.append(url)
        return url
    }

    private func upload(_ plain: URL, kind: String, mime: String, name: String? = nil, width: Int? = nil) throws -> Upload {
        let sealed = temporary()
        let encrypted = try mediaEncryptFile(source: plain.path, destination: sealed.path)
        let file = MediaFile(object: UUID().uuidString.lowercased(), key: encrypted.key.base64EncodedString(), sha256: encrypted.sha256.base64EncodedString(),
                             size: Int64(encrypted.size), kind: kind, mime: mime, name: name, width: width)
        return Upload(file: file, ciphertext: sealed)
    }

    /// The storage's download: a fresh copy of the ciphertext each time (the intake removes what it was given), the
    /// objects and links asked for, and progress told.
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var asked: [(object: String, url: URL)] = []
        var source: URL
        var delay: UInt64 = 0
        init(_ source: URL) { self.source = source }
        var intake: BotFileIntake {
            BotFileIntake { [self] object, url, progress in
                lock.withLock { asked.append((object.object, url)) }
                if delay > 0 { try await Task.sleep(nanoseconds: delay) }
                progress(0.5)
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent("bot-test-fetch-\(UUID().uuidString)")
                try FileManager.default.copyItem(at: lock.withLock { source }, to: copy)
                progress(1)
                return copy
            }
        }
    }

    /// Files the intake left where the queue takes them from.
    private func leftovers() -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: MediaDraft.drafts.path)) ?? []).filter { $0.hasPrefix("bot-") })
    }

    /// A second of plain green video, `width`×`height`.
    private func greenVideo(width: Int, height: Int) async throws -> URL {
        let url = temporary("mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            let base = CVPixelBufferGetBaseAddress(buffer!)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buffer!)
            for y in 0..<height { for x in 0..<width { let p = base + y * row + x * 4; p[0] = 0; p[1] = 200; p[2] = 0; p[3] = 255 } }
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    /// A JPEG `width`×`height` with a camera's metadata in it.
    private func jpeg(width: Int, height: Int) throws -> URL {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)!
        let gps: [CFString: Any] = [kCGImagePropertyGPSLatitude: 55.75, kCGImagePropertyGPSLongitude: 37.61]
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let url = temporary("jpg")
        try (output as Data).write(to: url)
        return url
    }

    // MARK: Taking the file

    func testABotsVideoBecomesThePersonsOwnVideoMeasuredHere() async throws {
        let video = try await greenVideo(width: 160, height: 120)
        // The bot says 4000 px wide: the phone measures for itself.
        let bot = try upload(video, kind: "video", mime: "video/mp4", width: 4000)
        let storage = Storage(bot.ciphertext)
        let shares = Shares()
        let draft = try await storage.intake.prepare(BotFileSource(file: bot.file, url: link)) { shares.add($0) }
        guard case .media(let media) = draft else { return XCTFail("a video stays a video") }
        defer { try? FileManager.default.removeItem(at: media.file!) }
        XCTAssertEqual(storage.asked.map(\.object), [bot.file.object])
        XCTAssertEqual(storage.asked.first?.url, link, "the link the chat handed out is the one read")
        XCTAssertEqual(media.kind, .video)
        XCTAssertEqual(media.name, "video.mp4")
        XCTAssertEqual(media.metadata?.width, 160)
        XCTAssertEqual(media.metadata?.height, 120)
        XCTAssertEqual(media.metadata?.duration ?? 0, 1, accuracy: 0.1)
        XCTAssertEqual(media.metadata?.mime, "video/mp4")
        XCTAssertNotNil(media.poster, "the first frame: the queue's thumbnail and placeholder come from it")
        XCTAssertTrue(media.bytes.isEmpty, "a video stays on the disk")
        XCTAssertEqual(media.file?.deletingLastPathComponent().standardizedFileURL.path, MediaDraft.drafts.standardizedFileURL.path,
                       "where the queue takes it by renaming")
        XCTAssertEqual(try Data(contentsOf: media.file!), try Data(contentsOf: video), "the bot's bytes, decrypted")
        XCTAssertEqual(media.byteCount, media.size)
        XCTAssertEqual(shares.values.last, 1)
        // The queue takes it as any picked video.
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: "42", text: "", status: .sending, media: media)
        item.via_bot = ViaBot(id: 7, username: "SaveVideoBot")
        XCTAssertNoThrow(try OutboxValidation.validate(item))
    }

    func testABotsPhotoIsDrawnAgainWithoutItsMetadata() async throws {
        let picture = try jpeg(width: 2400, height: 1800)
        let bot = try upload(picture, kind: "photo", mime: "image/jpeg")
        let before = leftovers()
        let draft = try await Storage(bot.ciphertext).intake.prepare(BotFileSource(file: bot.file, url: link))
        guard case .photo(let photo) = draft else { return XCTFail("a photo stays a photo") }
        let bytes = try XCTUnwrap(Data(base64Encoded: photo.image))
        XCTAssertTrue(MediaValidation.isJPEG(bytes))
        XCTAssertLessThanOrEqual(bytes.count, MediaLimits.photoBytes)
        let size = try XCTUnwrap(MediaSending.pixelSize(bytes))
        XCTAssertEqual(max(size.width, size.height), MediaLimits.photoLongEdge)
        let properties = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(bytes as CFData, nil)!, 0, nil) as? [CFString: Any]
        XCTAssertNil(properties?[kCGImagePropertyGPSDictionary], "the bot's metadata does not travel on")
        XCTAssertEqual(leftovers(), before, "a photo leaves no file behind")
        XCTAssertNoThrow(try MediaValidation.photoBytes(base64: photo.image))
    }

    func testAnyOtherFileGoesUnderASafeName() async throws {
        let plain = temporary()
        try Data("отчёт".utf8).write(to: plain)
        for (given, expected) in [("Отчёт.pdf", "Отчёт.pdf"), ("../../etc/passwd", "file"), ("a\u{202e}fdp.exe", "file")] {
            let bot = try upload(plain, kind: "file", mime: "application/pdf", name: given)
            guard case .media(let media) = try await Storage(bot.ciphertext).intake.prepare(BotFileSource(file: bot.file, url: link)) else { return XCTFail() }
            try? FileManager.default.removeItem(at: media.file!)
            XCTAssertEqual(media.kind, .file)
            XCTAssertEqual(media.name, expected, given)
            XCTAssertEqual(media.metadata?.mime, "application/pdf")
        }
    }

    // MARK: What is refused

    func testWhatTheBotSaysIsCheckedBeforeAnythingIsDownloaded() async throws {
        let plain = temporary()
        try Data(repeating: 1, count: 100).write(to: plain)
        let base = try upload(plain, kind: "video", mime: "video/mp4")
        var wrongType = base.file; wrongType.mime = "video/quicktime"
        var gif = base.file; gif.kind = "photo"; gif.mime = "image/gif"
        var voice = base.file; voice.kind = "voice"; voice.mime = "audio/ogg"
        var huge = base.file; huge.size = BotFileIntake.otherBytes + 1
        var hugePhoto = base.file; hugePhoto.kind = "photo"; hugePhoto.mime = "image/jpeg"; hugePhoto.size = BotFileIntake.photoBytes + 1
        var broken = base.file; broken.key = "short"
        let storage = Storage(base.ciphertext)
        for file in [wrongType, gif, voice, huge, hugePhoto, broken] {
            do { _ = try await storage.intake.prepare(BotFileSource(file: file, url: link)); XCTFail("\(file.kind) \(file.mime) \(file.size)") }
            catch {}
        }
        do { _ = try await storage.intake.prepare(BotFileSource(file: base.file, url: URL(string: "http://s3.example/x")!)); XCTFail("plain HTTP") }
        catch { XCTAssertEqual((error as? ChatError)?.message, Strings.Media.unsafeAddress) }
        XCTAssertTrue(storage.asked.isEmpty, "nothing was downloaded")
    }

    func testBytesThatAreNotWhatTheBotNamedAreRefusedAndLeaveNothing() async throws {
        let before = leftovers()
        // A «video» that is a picture, a «photo» that is a video, a «video» that only starts like one.
        let picture = try jpeg(width: 64, height: 64)
        let video = try await greenVideo(width: 64, height: 48)
        let fake = temporary()
        try (Data([0, 0, 0, 24]) + Data("ftypmp42".utf8) + Data(repeating: 0, count: 200)).write(to: fake)
        for (plain, kind, mime) in [(picture, "video", "video/mp4"), (video, "photo", "image/jpeg"), (fake, "video", "video/mp4")] {
            let bot = try upload(plain, kind: kind, mime: mime)
            do { _ = try await Storage(bot.ciphertext).intake.prepare(BotFileSource(file: bot.file, url: link)); XCTFail(kind) }
            catch { XCTAssertEqual((error as? ChatError)?.message, Strings.Media.badAttachment) }
        }
        XCTAssertEqual(leftovers(), before)
    }

    func testACiphertextThatIsNotTheFileIsNotOpened() async throws {
        let before = leftovers()
        let video = try await greenVideo(width: 64, height: 48)
        let bot = try upload(video, kind: "video", mime: "video/mp4")
        // Another key: what the storage gave is not what the message names.
        var other = bot.file; other.key = Data(repeating: 3, count: 32).base64EncodedString()
        // A byte changed on the way: the SHA-256 the message names no longer matches.
        let changed = temporary()
        var bytes = try Data(contentsOf: bot.ciphertext)
        bytes[bytes.count / 2] ^= 0xff
        try bytes.write(to: changed)
        for (name, file, ciphertext) in [("key", other, bot.ciphertext), ("bytes", bot.file, changed)] {
            do {
                let draft = try await Storage(ciphertext).intake.prepare(BotFileSource(file: file, url: link))
                BotFileIntake.discard(draft)
                XCTFail(name)
            }
            catch { XCTAssertEqual((error as? ChatError)?.message, Strings.Media.incomplete) }
        }
        XCTAssertEqual(leftovers(), before)
    }

    func testCancellingStopsTheDownloadAndLeavesNothing() async throws {
        let before = leftovers()
        let video = try await greenVideo(width: 64, height: 48)
        let bot = try upload(video, kind: "video", mime: "video/mp4")
        let storage = Storage(bot.ciphertext)
        storage.delay = 5_000_000_000
        let intake = storage.intake
        let work = Task { try await intake.prepare(BotFileSource(file: bot.file, url: link)) }
        try await Task.sleep(nanoseconds: 50_000_000)
        work.cancel()
        do { _ = try await work.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(leftovers(), before)
    }

    // MARK: The mark

    func testTheMarkIsABotsAndTravelsInTheQueue() throws {
        XCTAssertTrue(ViaBot(id: 1, username: "SaveVideoBot").valid)
        XCTAssertTrue(ViaBot(id: 1, username: "dl_bot").valid)
        XCTAssertTrue(ViaBot(id: 1, username: "abot").valid, "accounts gives bot names from 4 characters")
        for wrong in [ViaBot(id: 1, username: "ivan"), ViaBot(id: 1, username: "bot"), ViaBot(id: 0, username: "SaveVideoBot"),
                      ViaBot(id: 1, username: "Сохрани_bot"), ViaBot(id: 1, username: String(repeating: "a", count: 31) + "bot")] {
            XCTAssertFalse(wrong.valid, wrong.username)
        }
        // A 64-bit id as the protocol's JSON writes one, and as a number.
        let read = try JSONDecoder().decode(ViaBot.self, from: Data(#"{"id":"9007199254740993","username":"SaveVideoBot"}"#.utf8))
        XCTAssertEqual(read.id, 9_007_199_254_740_993)
        XCTAssertEqual(try JSONDecoder().decode(ViaBot.self, from: Data(#"{"id":5,"username":"a_bot"}"#.utf8)).id, 5)

        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: "42", text: "Смотрите", status: .sending)
        item.via_bot = read
        item.sealed = true
        let again = try JSONDecoder().decode(PendingMessage.self, from: JSONEncoder().encode(item))
        XCTAssertEqual(again.via_bot, read)
        XCTAssertNoThrow(try OutboxValidation.validate(again))
        let older = try JSONDecoder().decode(PendingMessage.self, from: Data(#"{"key":"\#(item.key)","conversation":"42","text":"","status":"sending"}"#.utf8))
        XCTAssertNil(older.via_bot, "queues written before bots")

        var poll = item; poll.poll = PollDraft(question: "?", options: ["a", "b"])
        XCTAssertThrowsError(try OutboxValidation.validate(poll), "a bot's result is a file or a text")
        var forged = item; forged.via_bot = ViaBot(id: 1, username: "ivan")
        XCTAssertThrowsError(try OutboxValidation.validate(forged))
        // Sealed inside the block (ZeytContent.via_bot = 24) and read back; a mark naming no bot draws nothing.
        var content = SealedContent(sentAt: 1, text: "")
        content.viaBot = ViaBot(id: 109, username: "SaveVideoBot")
        let opened = try SealedContent(decoding: content.encoded())
        XCTAssertEqual(opened.viaBot, ViaBot(id: 109, username: "SaveVideoBot"))
        var message = Message(id: "5", conversation_id: "42", sender_id: "2", text: "", created_at: 1)
        opened.apply(to: &message)
        XCTAssertEqual(message.via_bot?.username, "SaveVideoBot")
        var lie = Zeyt_Content_V1_ZeytContent()
        lie.text = "x"; lie.viaBot.botID = 7; lie.viaBot.username = "ivan"
        XCTAssertNil(try SealedContent(decoding: lie.serializedData()).viaBot)
    }
}

/// Progress told from another thread.
private final class Shares: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [Double] = []
    func add(_ value: Double) { lock.withLock { list.append(value) } }
    var values: [Double] { lock.withLock { list } }
}
