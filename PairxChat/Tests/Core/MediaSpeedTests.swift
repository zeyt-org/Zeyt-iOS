import AVFoundation
import Network
import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// How soon a video and a photo come: what is asked of the bucket before the first frame, what happens on a slow or
/// broken way, and the order a video's bytes are sent in.
final class MediaSpeedTests: XCTestCase {
    private var files: [URL] = []
    override func tearDown() { files.forEach { try? FileManager.default.removeItem(at: $0) }; files = [] }

    private func temporary(_ ext: String = "bin") -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("speed-\(UUID().uuidString).\(ext)")
        files.append(url)
        return url
    }

    /// A sealed file on a bucket of this Mac, and the storage that reads it.
    private func storage(_ content: Data, mime: String = "video/mp4") async throws -> (object: EncryptedObject, bucket: Bucket, media: EncryptedMedia) {
        let plain = temporary(), sealed = temporary()
        try content.write(to: plain)
        let file = try mediaEncryptFile(source: plain.path, destination: sealed.path)
        let bucket = try await Bucket.start(try Data(contentsOf: sealed))
        let media = EncryptedMedia()
        let port = bucket.port
        media.connect(hosts: ["127.0.0.1:\(port)"], links: { objects in
            MediaURLs(urls: Dictionary(uniqueKeysWithValues: objects.map { ($0, URL(string: "http://127.0.0.1:\(port)/\($0)")!) }), expiresIn: 900)
        })
        return (EncryptedObject(object: UUID().uuidString.lowercased(), key: file.key, sha256: file.sha256, size: Int64(file.size), mime: mime), bucket, media)
    }
    private func noise(_ count: Int) -> Data { var seed: UInt32 = 7; return Data((0..<count).map { _ in seed = seed &* 1_664_525 &+ 1_013_904_223; return UInt8(seed >> 24) }) }

    // MARK: One file asked for from several places

    /// A photo in the chat and in the viewer: it comes once, and each has a file of its own.
    func testAFileAskedForTwiceAtOnceIsDownloadedOnce() async throws {
        let content = noise(600_000), (object, bucket, media) = try await storage(content, mime: "image/jpeg")
        EncryptedFiles.shared.remember(MediaFile(object: object.object, key: object.key.base64EncodedString(), sha256: object.sha256.base64EncodedString(),
                                                 size: object.size, kind: "photo", mime: object.mime))
        async let one = media.open(object.object)
        async let two = media.open(object.object)
        let files = try await [one, two]
        defer { files.forEach { try? FileManager.default.removeItem(at: $0) } }
        XCTAssertEqual(bucket.asked.count, 1)
        XCTAssertNotEqual(files[0], files[1])
        try FileManager.default.removeItem(at: files[0])
        XCTAssertEqual(try Data(contentsOf: files[1]), content)
    }

    /// A story asked for again and again while it comes: one who looked for it a moment before it was kept does not bring it anew.
    func testAStoryAskedForAsItComesIsDownloadedOnce() async throws {
        let content = noise(2_000), (object, bucket, media) = try await storage(content, mime: "image/jpeg"), key = object.object + ".jpg"
        EncryptedFiles.shared.remember(MediaFile(object: object.object, key: object.key.base64EncodedString(), sha256: object.sha256.base64EncodedString(),
                                                 size: object.size, kind: "photo", mime: object.mime))
        for round in 1...150 {
            let folder = temporary("stories"), cache = StoryMediaCache(directory: folder, origin: nil, media: media)
            try await withThrowingTaskGroup(of: URL.self) { group in
                let first = Task { try await cache.file(url: "zeyt-story:" + object.object, key: key) }
                group.addTask { try await first.value }
                // Until it is kept, one after another.
                while await cache.cached(key: key) == nil {
                    group.addTask { try await cache.file(url: "zeyt-story:" + object.object, key: key) }
                    await Task.yield()
                }
                for try await file in group { XCTAssertEqual(try Data(contentsOf: file), content) }
            }
            XCTAssertEqual(bucket.asked.count, round, "it came again")
            if bucket.asked.count != round { return }
        }
    }

    func testASharedDownloadStopsOnlyWithTheLastWhoWaits() async throws {
        let shared = MediaDispatcher(), begun = Tries(), stopped = Tries(), gate = FileGate(), told = Tries()
        let made = temporary()
        try Data([7]).write(to: made)
        let fetch: @Sendable (@escaping MediaDispatcher.Progress) async throws -> URL = { progress in
            _ = begun.next(); progress(0.5)
            while !gate.isOpen {
                do { try await Task.sleep(nanoseconds: 2_000_000) } catch { _ = stopped.next(); throw error }
            }
            return made
        }
        let first = Task { try await shared.file("a", progress: nil, fetch: fetch) }
        try await until { begun.count == 1 }
        let second = Task { try await shared.file("a", progress: { _ in _ = told.next() }, fetch: fetch) }
        try await until { told.count == 1 }
        first.cancel()
        do { _ = try await first.value; XCTFail("it has left") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(stopped.count, 0, "the other still waits")
        gate.open()
        let file = try await second.value
        XCTAssertEqual(try Data(contentsOf: file), Data([7])); XCTAssertEqual(begun.count, 1)

        // Nobody waits any more: it stops, and the next one begins anew.
        gate.close()
        let alone = Task { try await shared.file("a", progress: nil, fetch: fetch) }
        try await until { begun.count == 2 }
        alone.cancel(); _ = try? await alone.value
        try await until { stopped.count == 1 }
        // Another account: everybody is let go.
        let last = Task { try await shared.file("a", progress: nil, fetch: fetch) }
        try await until { begun.count == 3 }
        shared.stop()
        do { _ = try await last.value; XCTFail("it was stopped") } catch { XCTAssertTrue(error is CancellationError) }
        try await until { stopped.count == 2 }
    }

    /// Read ahead, then opened: its requests go before the others from then on, those made later too.
    func testAFileOpenedWhileReadAheadGoesFirst() {
        let line = FetchLine(.next), session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: URL(string: "http://127.0.0.1:9/")!)
        let before = session.dataTask(with: request), after = session.dataTask(with: request)
        line.add(before); XCTAssertEqual(before.priority, FetchWant.next.priority)
        line.want = .opened
        line.add(after)
        XCTAssertEqual(before.priority, FetchWant.opened.priority); XCTAssertEqual(after.priority, FetchWant.opened.priority)
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { try await Task.sleep(nanoseconds: 3_000_000) }
        XCTAssertTrue(condition())
    }

    // MARK: A video as it plays

    func testTheHeaderAndTheBeginningComeInOneRequest() async throws {
        let content = noise(3_000_000), (object, bucket, media) = try await storage(content)
        let stream = EncryptedStream(object, media: media)
        let first = try await stream.read(offset: 0, length: 2)
        XCTAssertEqual(first, content.prefix(2))
        XCTAssertEqual(bucket.asked, ["bytes=0-262143"], "no request of its own for the header")
        let all = try await stream.read(offset: 0, length: content.count)
        XCTAssertEqual(all, content)
        let middle = try await stream.read(offset: 1_234_567, length: 100_000)
        XCTAssertEqual(middle, content[1_234_567..<1_334_567])
        let count = bucket.asked.count
        _ = try await stream.read(offset: 0, length: content.count)
        XCTAssertEqual(bucket.asked.count, count, "sought back, nothing is fetched again")
        XCTAssertEqual(bucket.asked.count, Set(bucket.asked).count)
    }

    func testTheIndexAtTheEndIsFetchedWithTheBeginning() async throws {
        // ftyp, 4 MB of picture data, then the index.
        var content = Data([0, 0, 0, 16] + Array("ftypqt  ".utf8) + [0, 0, 0, 0])
        content += withUnsafeBytes(of: UInt32(4_000_008).bigEndian) { Data($0) } + Data("mdat".utf8) + noise(4_000_000)
        content += withUnsafeBytes(of: UInt32(50_008).bigEndian) { Data($0) } + Data("moov".utf8) + noise(50_000)
        let (object, bucket, media) = try await storage(content), stream = EncryptedStream(object, media: media)
        _ = try await stream.read(offset: 0, length: 2)
        for _ in 0..<100 where bucket.asked.count < 2 { try await Task.sleep(nanoseconds: 20_000_000) }
        let reader = 4_000_024 / 65_520
        XCTAssertTrue(bucket.asked.contains { $0?.hasPrefix("bytes=\(reader * 65_536)-") == true }, "\(bucket.asked)")
    }

    func testAChangedByteNeverReachesThePlayer() async throws {
        let content = noise(1_000_000), (object, bucket, media) = try await storage(content)
        bucket.change(at: 300_000)
        let stream = EncryptedStream(object, media: media), got = Got()
        do {
            try await stream.deliver(from: 0, to: Int64(content.count)) { got.add($0) }
            XCTFail("a changed segment is not handed on")
        } catch {}
        XCTAssertLessThanOrEqual(got.data.count, 4 * 65_520, "only the segments before it")
        XCTAssertEqual(got.data, content.prefix(got.data.count))
        // One cut short is not the file either.
        let (short, cut, other) = try await storage(content)
        cut.cut(to: 400_000)
        do { _ = try await EncryptedStream(short, media: other).read(offset: 0, length: 10); XCTFail("a shorter object is refused") } catch {}
    }

    func testAPlayedVideoIsKeptWhole() async throws {
        let content = noise(2_000_000), (object, bucket, media) = try await storage(content), stream = EncryptedStream(object, media: media)
        defer { withExtendedLifetime(bucket) {} }
        let kept = expectation(description: "kept"), target = temporary()
        await stream.whenWhole { file in try? FileManager.default.moveItem(at: file, to: target); kept.fulfill() }
        // As a player reads: the end, then the rest in pieces.
        _ = try await stream.read(offset: 1_500_000, length: 500_000)
        _ = try await stream.read(offset: 0, length: 700_000)
        _ = try await stream.read(offset: 700_000, length: 800_000)
        await fulfillment(of: [kept], timeout: 5)
        XCTAssertEqual(try Data(contentsOf: target), content)
        let again = try await stream.read(offset: 10, length: 20)
        XCTAssertEqual(again, content[10..<30])
    }

    func testAReadGivenUpEndsAtOnce() async throws {
        let (object, bucket, media) = try await storage(noise(3_000_000)), stream = EncryptedStream(object, media: media)
        _ = try await stream.read(offset: 0, length: 2)
        bucket.silent = true
        let start = Date(), read = Task { try await stream.read(offset: 2_000_000, length: 500_000) }
        try await Task.sleep(nanoseconds: 100_000_000)
        read.cancel()
        do { _ = try await read.value; XCTFail("cancelled") } catch {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        await stream.close()
    }

    // MARK: A video without a network

    /// The way is lost before the first byte and again in the middle: the player waits, and what has come is not asked for again.
    func testAVideoWaitsForTheNetworkAndGoesOn() async throws {
        BucketRoute.shared.retryDelays = []
        defer { BucketRoute.shared.retryDelays = [2, 5] }
        let content = noise(1_000_000), (object, bucket, media) = try await storage(content), tries = Tries(), port = bucket.port
        media.linksPatience = 0; media.streamPause = 0.01
        media.connect(hosts: ["127.0.0.1:\(port)"], links: { objects in
            if tries.next() <= 3 { throw ChatError.server(code: 0, message: "") }
            return MediaURLs(urls: Dictionary(uniqueKeysWithValues: objects.map { ($0, URL(string: "http://127.0.0.1:\(port)/\($0)")!) }), expiresIn: 900)
        })
        bucket.breakOnce(after: 100_000)
        let stream = EncryptedStream(object, media: media)
        let all = try await stream.read(offset: 0, length: content.count)
        XCTAssertEqual(all, content)
        XCTAssertGreaterThan(tries.count, 3)
        XCTAssertEqual(bucket.asked.filter { $0 == "bytes=0-262143" }.count, 1, "\(bucket.asked)")
    }

    func testAVideoDoesNotWaitForEver() async throws {
        let (object, _, media) = try await storage(noise(100_000)), tries = Tries()
        media.linksPatience = 0; media.streamPatience = 0
        media.connect(hosts: ["127.0.0.1"], links: { _ in _ = tries.next(); throw ChatError.server(code: 0, message: "gone") })
        do { _ = try await EncryptedStream(object, media: media).read(offset: 0, length: 10); XCTFail("no network") } catch {
            XCTAssertEqual((error as? ChatError)?.message, "gone")
        }
        XCTAssertEqual(tries.count, 1)
    }

    /// The player says nothing of a video that broke off after it began: its loader does, until the player asks again.
    func testTheLoaderTellsOfABrokenVideo() async throws {
        let (object, bucket, media) = try await storage(noise(100_000)), told = Tries()
        defer { withExtendedLifetime(bucket) {} }
        media.linksPatience = 0; media.streamPatience = 0
        media.connect(hosts: ["127.0.0.1"], links: { _ in throw ChatError.server(code: 0, message: "gone") })
        let loader = EncryptedVideoLoader(object, stream: EncryptedStream(object, media: media))
        loader.onFailure = { _ = told.next() }
        XCTAssertFalse(loader.failed)
        _ = try? await loader.asset().load(.isPlayable, .duration)
        try await until { told.count > 0 }
        XCTAssertTrue(loader.failed)
    }

    /// The player closed while the network is away: nobody goes on asking, and the next one who opens the video begins anew.
    func testWaitingForTheNetworkEndsWithTheReader() async throws {
        let content = noise(100_000), (object, bucket, media) = try await storage(content), tries = Tries(), network = FileGate(), port = bucket.port
        media.linksPatience = 0; media.streamPause = 0.01
        media.connect(hosts: ["127.0.0.1:\(port)"], links: { objects in
            _ = tries.next()
            guard network.isOpen else { throw ChatError.server(code: 0, message: "") }
            return MediaURLs(urls: Dictionary(uniqueKeysWithValues: objects.map { ($0, URL(string: "http://127.0.0.1:\(port)/\($0)")!) }), expiresIn: 900)
        })
        let stream = EncryptedStream(object, media: media)
        let read = Task { try await stream.read(offset: 0, length: 10) }
        try await until { tries.count >= 2 }
        read.cancel()
        do { _ = try await read.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError) }
        // The try under way ends; no other follows it.
        try await Task.sleep(nanoseconds: 300_000_000)
        let count = tries.count
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(tries.count, count)
        network.open()
        let again = try await stream.read(offset: 0, length: 10)
        XCTAssertEqual(again, content.prefix(10))
    }

    /// While a video waits for the network its place is free: four files opened meanwhile go at once, it asks for nothing until its
    /// turn, and the time it waited for them is not taken for the network's.
    func testAVideoWaitingForTheNetworkLeavesItsPlace() async throws {
        let content = noise(1_000_000), (object, bucket, media) = try await storage(content), port = bucket.port
        let tries = Tries(), late = Tries(), network = FileGate(), begun = Tries(), files = FileGate()
        media.linksPatience = 0; media.streamPause = 0.01; media.streamPatience = 2
        media.connect(hosts: ["127.0.0.1:\(port)"], links: { objects in
            _ = tries.next()
            // Gone for one more try after its turn has come: it must have patience left for that.
            guard network.isOpen, late.next() > 1 else { throw ChatError.server(code: 0, message: "") }
            return MediaURLs(urls: Dictionary(uniqueKeysWithValues: objects.map { ($0, URL(string: "http://127.0.0.1:\(port)/\($0)")!) }), expiresIn: 900)
        })
        let stream = EncryptedStream(object, media: media), read = Task { try await stream.read(offset: 0, length: content.count) }
        try await until { tries.count >= 2 }
        let opened = (0..<4).map { _ in
            Task {
                try await FetchWant.$current.withValue(.opened) {
                    try await media.dispatcher.run {
                        _ = begun.next()
                        while !files.isOpen { try await Task.sleep(nanoseconds: 2_000_000) }
                    }
                }
            }
        }
        try await until { begun.count == 4 }
        // The try under way ends; no other follows it.
        try await Task.sleep(nanoseconds: 200_000_000)
        let count = tries.count
        network.open()
        try await Task.sleep(nanoseconds: 2_300_000_000)
        XCTAssertEqual(tries.count, count, "it waits for its turn")
        XCTAssertEqual(begun.count, 4, "none of them was stopped")
        XCTAssertEqual(bucket.asked, [])
        files.open()
        for file in opened { try await file.value }
        let all = try await read.value
        XCTAssertEqual(all, content)
        XCTAssertGreaterThanOrEqual(tries.count, count + 2)
        XCTAssertEqual(bucket.asked.count, Set(bucket.asked).count, "\(bucket.asked)")
    }

    /// «Хранилище» takes what a killed app left and nothing of a video being watched.
    func testClearingLeavesTheVideoBeingWatched() async throws {
        let content = noise(500_000), (object, bucket, media) = try await storage(content), stream = EncryptedStream(object, media: media)
        defer { withExtendedLifetime((bucket, stream)) {} }
        _ = try await stream.read(offset: 0, length: content.count)
        let left = EncryptedMedia.temporary("stream")
        files.append(left)
        try Data(count: 1000).write(to: left)
        XCTAssertGreaterThan(EncryptedMedia.temporarySizes().streams, 1000)
        EncryptedMedia.eraseStreams()
        XCTAssertFalse(FileManager.default.fileExists(atPath: left.path))
        XCTAssertGreaterThan(EncryptedMedia.temporarySizes().streams, 0, "the one being read stays")
    }

    // MARK: A download that broke off

    func testADownloadGoesOnFromWhereItBrokeOff() async throws {
        let content = noise(1_500_000), (object, bucket, media) = try await storage(content)
        bucket.breakOnce(after: 600_000)
        let sealed = try await media.ciphertext(object)
        files.append(sealed)
        XCTAssertEqual(bucket.asked.count, 2)
        XCTAssertNil(bucket.asked.first ?? "none")
        XCTAssertTrue(bucket.asked.last??.hasPrefix("bytes=") == true && bucket.asked.last != "bytes=0-", "\(bucket.asked)")
        let plain = temporary()
        _ = try EncryptedMedia.decrypt(sealed, object, into: plain)
        XCTAssertEqual(try Data(contentsOf: plain), content)
    }

    func testAFileAskedWhileTheChatReconnectsWaitsForIt() async throws {
        let media = EncryptedMedia(), tries = Tries()
        media.connect(hosts: ["s3.example"], links: { objects in
            if tries.next() < 3 { throw ChatError.server(code: 0, message: "") }
            return MediaURLs(urls: [objects[0]: URL(string: "https://s3.example/x")!], expiresIn: 900)
        })
        let link = try await media.link("a")
        XCTAssertEqual(link.absoluteString, "https://s3.example/x")
        let refused = EncryptedMedia()
        refused.connect(hosts: ["s3.example"], links: { _ in throw ChatError.server(code: 403, message: "") })
        do { _ = try await refused.link("a"); XCTFail("a refusal goes back at once") } catch { XCTAssertEqual((error as? ChatError)?.code, 403) }
    }

    // MARK: Two ways to the bucket

    private func route() -> BucketRoute {
        let route = BucketRoute(probe: { _, _ in true })
        route.retryDelays = []; route.hedgeDelay = 0.1
        return route
    }

    func testASilentWayIsOvertakenByTheOther() async throws {
        let route = route(), start = Date()
        let way = try await route.read({ way, lead -> BucketRoute.Way in
            if way == .direct { try await Task.sleep(nanoseconds: 5_000_000_000) }
            guard lead() else { throw CancellationError() }
            return way
        }, status: { _ in 200 })
        XCTAssertEqual(way, .relay)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertEqual(route.way, .relay, "asked first next time")
    }

    func testAnAnswerInTimeAsksOneWayOnly() async throws {
        let route = route(), tries = Tries()
        let way = try await route.read({ way, lead -> BucketRoute.Way in
            _ = tries.next()
            XCTAssertTrue(lead())
            // The body takes longer than the wait for the other way.
            try await Task.sleep(nanoseconds: 300_000_000)
            return way
        }, status: { _ in 200 })
        XCTAssertEqual(way, .direct)
        XCTAssertEqual(tries.count, 1)
    }

    func testAFailedWayGoesToTheOtherAtOnceAndARefusalBack() async throws {
        let failing = route()
        failing.hedgeDelay = 10
        let status = try await failing.read({ way, lead -> Int in
            if way == .direct { throw URLError(.cannotConnectToHost) }
            _ = lead()
            return 206
        }, status: { $0 })
        XCTAssertEqual(status, 206)
        let refusing = route(), tries = Tries()
        let refused = try await refusing.read({ _, _ -> Int in _ = tries.next(); return 403 }, status: { $0 })
        XCTAssertEqual(refused, 403)
        XCTAssertEqual(tries.count, 1)
    }

    func testAReadDoesNotWaitForTheCheck() async throws {
        let route = BucketRoute(probe: { _, _ in try? await Task.sleep(nanoseconds: 3_000_000_000); return true })
        route.connected(hosts: ["s3.example"])
        let start = Date()
        _ = try await route.read({ _, lead -> Int in _ = lead(); return 200 }, status: { $0 })
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }

    // MARK: The order a video is sent in

    /// Two seconds of moving noise, as the camera writes it: the index after the picture data.
    private func video(_ type: AVFileType) async throws -> URL {
        let url = temporary(type == .mov ? "mov" : "mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240])
        writer.add(input); writer.startWriting(); writer.startSession(atSourceTime: .zero)
        for frame in 0..<60 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            memset(CVPixelBufferGetBaseAddress(buffer!)!, Int32(frame * 4), CVPixelBufferGetDataSize(buffer!))
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    private func samples(_ url: URL) async throws -> [Data] {
        let asset = AVURLAsset(url: url), track = try await asset.loadTracks(withMediaType: .video).first!
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output); XCTAssertTrue(reader.startReading())
        var all: [Data] = []
        while let sample = output.copyNextSampleBuffer() {
            if let block = CMSampleBufferGetDataBuffer(sample) { all.append(try block.dataBytes()) }
        }
        XCTAssertEqual(reader.status, .completed)
        return all
    }

    func testAVideoIsSentWithItsIndexInFrontAndTheSameFrames() async throws {
        for type in [AVFileType.mov, .mp4] {
            let source = try await video(type), size = Int64(try Data(contentsOf: source).count)
            XCTAssertNotNil(MovieFile.indexOffset(head: try Data(contentsOf: source).prefix(4096), size: size), "the camera's order")
            let ordered = try XCTUnwrap(MovieFile.indexedFirst(source))
            let named = temporary(type == .mov ? "mov" : "mp4")
            try FileManager.default.moveItem(at: ordered, to: named)
            let bytes = try Data(contentsOf: named)
            XCTAssertEqual(Int64(bytes.count), size, "nothing added, nothing lost")
            XCTAssertNil(MovieFile.indexOffset(head: bytes.prefix(4096), size: size))
            XCTAssertNil(MovieFile.indexedFirst(named), "in order already: it goes as it is")
            let before = try await samples(source), after = try await samples(named)
            XCTAssertEqual(before.count, 60)
            XCTAssertEqual(before, after)
        }
    }

    func testWhatIsNoMovieGoesAsItIs() throws {
        for content in [Data(), noise(5000), Data("%PDF-1.7 ....".utf8), Data([0, 0, 0, 8] + Array("mdat".utf8)),
                        Data([0, 0, 0, 9] + Array("mdat".utf8) + [1, 0, 0, 0, 16] + Array("moov".utf8) + [0, 0, 0, 8] + Array("cmov".utf8))] {
            let url = temporary()
            try content.write(to: url)
            XCTAssertNil(MovieFile.indexedFirst(url))
        }
    }

    func testTheStartOfAnAnswer() {
        XCTAssertEqual(MediaRange.start(contentRange: "bytes 100-199/5000"), 100)
        XCTAssertNil(MediaRange.start(contentRange: "bytes */5000"))
        XCTAssertNil(MediaRange.start(contentRange: nil))
    }
}

private final class Got: @unchecked Sendable {
    private let lock = NSLock()
    private var all = Data()
    var data: Data { lock.withLock { all } }
    func add(_ piece: Data) { lock.withLock { all.append(piece) } }
}
private final class Tries: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func next() -> Int { lock.withLock { value += 1; return value } }
}
private final class FileGate: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isOpen: Bool { lock.withLock { value } }
    func open() { lock.withLock { value = true } }
    func close() { lock.withLock { value = false } }
}

/// One object served over HTTP with ranges, as the bucket does, from this process.
private final class Bucket: @unchecked Sendable {
    private let lock = NSLock()
    private var content: Data
    private var log: [String?] = []
    private var breaks: Int?
    private var quiet = false
    private let listener: NWListener
    private let queue = DispatchQueue(label: "bucket")
    private(set) var port: UInt16 = 0

    /// The `Range` of every request, in order.
    var asked: [String?] { lock.withLock { log } }
    var silent: Bool { get { lock.withLock { quiet } } set { lock.withLock { quiet = newValue } } }
    func change(at place: Int) { lock.withLock { content[place] ^= 1 } }
    func cut(to length: Int) { lock.withLock { content = content.prefix(length) } }
    /// The next answer's connection is closed after so many bytes of its body.
    func breakOnce(after bytes: Int) { lock.withLock { breaks = bytes } }

    private init(_ content: Data) throws {
        self.content = content
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }
    deinit { listener.cancel() }

    static func start(_ content: Data) async throws -> Bucket {
        let bucket = try Bucket(content)
        bucket.listener.newConnectionHandler = { [weak bucket] connection in
            guard let bucket else { return }
            connection.start(queue: bucket.queue)
            bucket.serve(connection, Data())
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            bucket.listener.stateUpdateHandler = { if case .ready = $0 { bucket.listener.stateUpdateHandler = nil; done.resume() } }
            bucket.listener.start(queue: bucket.queue)
        }
        bucket.port = bucket.listener.port!.rawValue
        return bucket
    }

    private func serve(_ connection: NWConnection, _ held: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, ended, error in
            guard let self, error == nil, let data else { connection.cancel(); return }
            var held = held + data
            while let end = held.range(of: Data("\r\n\r\n".utf8)) {
                self.answer(String(decoding: held[held.startIndex..<end.lowerBound], as: UTF8.self), connection)
                held = Data(held[end.upperBound...])
            }
            if ended { connection.cancel() } else { self.serve(connection, held) }
        }
    }

    private func answer(_ head: String, _ connection: NWConnection) {
        let range = head.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix("range:") }.map { $0.dropFirst(6).trimmingCharacters(in: .whitespaces) }
        let (content, breaks, quiet): (Data, Int?, Bool) = lock.withLock { log.append(range); defer { self.breaks = nil }; return (self.content, self.breaks, self.quiet) }
        if quiet { return }
        let parts = range?.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        let from = parts?.first.flatMap { $0 } ?? 0, to = min(content.count - 1, parts?.last.flatMap { $0 } ?? content.count - 1)
        var answer = "HTTP/1.1 \(range == nil ? "200 OK" : "206 Partial Content")\r\nContent-Length: \(to - from + 1)\r\n"
        if range != nil { answer += "Content-Range: bytes \(from)-\(to)/\(content.count)\r\n" }
        let body = content.subdata(in: content.startIndex + from..<content.startIndex + to + 1)
        connection.send(content: Data((answer + "\r\n").utf8) + body.prefix(breaks ?? .max), completion: .contentProcessed { _ in
            if breaks != nil { self.queue.asyncAfter(deadline: .now() + 0.2) { connection.cancel() } }
        })
    }
}
