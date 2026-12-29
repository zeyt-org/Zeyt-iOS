import AVFoundation
import CoreMedia
import XCTest
@testable import PairxChatCore

/// A video leaves the phone without what its camera wrote beside the picture and the sound (MoviePrivacy).
final class MoviePrivacyTests: XCTestCase {
    private var made: [URL] = []
    override func tearDown() { made.forEach { try? FileManager.default.removeItem(at: $0) }; made = [] }
    private func temporary(_ ext: String) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("privacy-\(UUID().uuidString).\(ext)")
        made.append(url)
        return url
    }

    private static let place = "+55.7558+037.6173+144.000/", way = "+43.2220+076.8512/", device = "Camera of Alex"
    private func item(_ id: AVMetadataIdentifier, _ value: String) -> AVMutableMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = id; item.value = value as NSString; item.dataType = kCMMetadataBaseDataType_UTF8 as String
        item.extendedLanguageTag = "und"
        return item
    }

    /// A second of video as a camera writes it: with the place and the device, in a `.mov` also with a track of places.
    private func video(_ type: AVFileType, indexFirst: Bool = false) async throws -> URL {
        let url = temporary(type == .mov ? "mov" : "mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: type)
        writer.shouldOptimizeForNetworkUse = indexFirst && type == .mov
        if type == .mov {
            writer.metadata = [item(.quickTimeMetadataLocationISO6709, Self.place), item(.quickTimeMetadataModel, Self.device), item(.quickTimeUserDataLocationISO6709, Self.place)]
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        input.transform = CGAffineTransform(rotationAngle: .pi / 2)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240])
        writer.add(input)
        var places: AVAssetWriterInputMetadataAdaptor?
        if type == .mov {
            let specification = [[kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: AVMetadataIdentifier.quickTimeMetadataLocationISO6709.rawValue,
                                  kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String]]
            var description: CMFormatDescription?
            CMMetadataFormatDescriptionCreateWithMetadataSpecifications(allocator: nil, metadataType: kCMMetadataFormatType_Boxed,
                                                                        metadataSpecifications: specification as CFArray, formatDescriptionOut: &description)
            let track = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
            places = AVAssetWriterInputMetadataAdaptor(assetWriterInput: track)
            track.addTrackAssociation(withTrackOf: input, type: AVAssetTrack.AssociationType.metadataReferent.rawValue)
            writer.add(track)
        }
        XCTAssertTrue(writer.startWriting()); writer.startSession(atSourceTime: .zero)
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            memset(CVPixelBufferGetBaseAddress(buffer!)!, Int32(frame * 8), CVPixelBufferGetDataSize(buffer!))
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
            if let places, frame % 10 == 0 {
                let place = item(.quickTimeMetadataLocationISO6709, Self.way)
                place.extendedLanguageTag = nil
                place.dataType = kCMMetadataDataType_QuickTimeMetadataLocation_ISO6709 as String
                while !places.assetWriterInput.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
                XCTAssertTrue(places.append(AVTimedMetadataGroup(items: [place], timeRange: CMTimeRange(start: CMTime(value: CMTimeValue(frame), timescale: 30), duration: CMTime(value: 10, timescale: 30)))))
            }
        }
        input.markAsFinished(); places?.assetWriterInput.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
        if type == .mp4 { try writePlace(url, indexFirst: indexFirst) }
        return url
    }

    /// The place and the device in an MP4 as Android's cameras write them: `udta` with `©xyz` at the end of the index.
    private func writePlace(_ url: URL, indexFirst: Bool) throws {
        func box(_ type: [UInt8], _ body: Data) -> Data { withUnsafeBytes(of: UInt32(8 + body.count).bigEndian) { Data($0) } + Data(type) + body }
        func text(_ value: String) -> Data { withUnsafeBytes(of: UInt16(value.utf8.count).bigEndian) { Data($0) } + Data([0x15, 0xC7]) + Data(value.utf8) }
        var bytes = try Data(contentsOf: url)
        let at = try XCTUnwrap(bytes.range(of: Data("moov".utf8), options: .backwards)).lowerBound - 4
        let size = bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }
        XCTAssertEqual(at + size, bytes.count, "the index is the last box")
        let more = box(Array("udta".utf8), box([0xA9] + Array("xyz".utf8), text(Self.place)) + box([0xA9] + Array("mod".utf8), text(Self.device)))
        bytes.replaceSubrange(at..<at + 4, with: withUnsafeBytes(of: UInt32(size + more.count).bigEndian) { Data($0) })
        bytes += more
        try bytes.write(to: url)
        guard indexFirst else { return }
        let ordered = try XCTUnwrap(MovieFile.indexedFirst(url))
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: ordered, to: url)
    }

    private func samples(_ url: URL) async throws -> [Data] {
        let asset = AVURLAsset(url: url), track = try await asset.loadTracks(withMediaType: .video).first!
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output); XCTAssertTrue(reader.startReading())
        var all: [Data] = []
        while let sample = output.copyNextSampleBuffer() { if let block = CMSampleBufferGetDataBuffer(sample) { all.append(try block.dataBytes()) } }
        XCTAssertEqual(reader.status, .completed)
        return all
    }
    private func says(_ file: URL, _ text: String) throws -> Bool { try Data(contentsOf: file).range(of: Data(text.utf8)) != nil }

    /// What is sent of `source`, under a name the system can open.
    private func sent(_ source: URL) async throws -> URL {
        let mov = source.pathExtension == "mov"
        let file = try await MediaSending.video(source, quickTime: mov)
        let result = temporary(source.pathExtension)
        try FileManager.default.moveItem(at: try XCTUnwrap(file), to: result)
        return result
    }
    private func assertClean(_ file: URL, frames: [Data]?, line: UInt = #line) async throws {
        for text in [Self.place, Self.way, Self.device] { XCTAssertFalse(try says(file, text), text, line: line) }
        let asset = AVURLAsset(url: file)
        let items = try await asset.load(.metadata), created = try await asset.load(.creationDate)
        XCTAssertTrue(items.isEmpty, "\(items)", line: line)
        XCTAssertNil(created, line: line)
        let tracks = try await asset.load(.tracks)
        XCTAssertEqual(tracks.map(\.mediaType), [.video], line: line)
        let transform = try await tracks[0].load(.preferredTransform)
        XCTAssertEqual(transform.b, 1, accuracy: 0.001, "still upright", line: line)
        if let frames {
            let after = try await samples(file)
            XCTAssertEqual(after, frames, "the same frames", line: line)
        }
        XCTAssertNil(MovieFile.indexOffset(head: try Data(contentsOf: file).prefix(4096), size: Int64(try Data(contentsOf: file).count)), "its index is in front", line: line)
    }

    func testThePlaceTheDeviceAndTheWayAreNotSent() async throws {
        for (type, first) in [(AVFileType.mov, false), (.mov, true), (.mp4, false), (.mp4, true)] {
            let source = try await video(type, indexFirst: first), original = try Data(contentsOf: source)
            XCTAssertTrue(try says(source, Self.place), "the camera wrote the place")
            XCTAssertTrue(try says(source, Self.device), "and the device")
            if type == .mov { XCTAssertTrue(try says(source, Self.way), "and the way, in a track of its own") }
            let frames = try await samples(source)
            XCTAssertEqual(frames.count, 30)
            let file = try await sent(source)
            try await assertClean(file, frames: frames)
            XCTAssertEqual(try Data(contentsOf: file).count, original.count, "nothing moved, nothing lost")
            XCTAssertEqual(try Data(contentsOf: source), original, "the picked file stays as it was")
        }
    }

    /// The upload of a server without the media storage: the bytes that went out.
    @MainActor func testTheOldUploadSendsItCleanToo() async throws {
        for (type, kind) in [(AVFileType.mov, MediaKind.video), (.mp4, .videoCircle)] {
            let source = try await video(type), bytes = try Data(contentsOf: source), id = ChatIDs.messageKey()
            let transport = FakeMediaTransport()
            transport.responder = { _ in (Data("{\"media_id\":\"\(id)\"}".utf8), 200) }
            let media = MediaClient(tickets: TicketCache(provider: FixedSession()), maxConcurrent: 2, transport: transport)
            let draft = MediaDraft(id: id, kind: kind, name: source.lastPathComponent, size: Int64(bytes.count), metadata: nil, bytes: bytes)
            try await media.uploadMedia(draft, conversation: "7", allowed: {})
            let body = try XCTUnwrap(transport.calls.last?.body), file = temporary(source.pathExtension)
            try body.write(to: file)
            let frames = try await samples(source)
            try await assertClean(file, frames: frames)
        }
    }

    /// Boxes of other makers, at the top of the file and in the index.
    func testBoxesOfOtherMakersAreEmptied() async throws {
        let source = try await video(.mp4), secret = Data("GPS 43.2220 76.8512".utf8)
        var bytes = try Data(contentsOf: source)
        for type in ["uuid", "udta", "free", "GPS "] { bytes += withUnsafeBytes(of: UInt32(8 + secret.count).bigEndian) { Data($0) } + Data(type.utf8) + secret }
        try bytes.write(to: source)
        let frames = try await samples(source), file = try await sent(source)
        try await assertClean(file, frames: frames)
        XCTAssertNil(try Data(contentsOf: file).range(of: secret))
    }

    /// A tail that is no box, as some phones write: the system makes the movie anew, with the picture only.
    func testAMovieNotUnderstoodIsWrittenAnew() async throws {
        for type in [AVFileType.mov, .mp4] {
            let source = try await video(type)
            var bytes = try Data(contentsOf: source)
            bytes += Data([0, 0, 0, 3]) + Data("SEFT\(Self.place)".utf8)
            try bytes.write(to: source)
            let frames = try await samples(source), file = try await sent(source)
            try await assertClean(file, frames: frames)
        }
    }

    /// A movie nobody can take apart is not sent with whatever it says; what is no movie goes as it is.
    func testABrokenMovieIsNotSentAndAnotherFileIs() async throws {
        let broken = temporary("mp4")
        try (Data([0, 0, 0, 16] + Array("ftypisom".utf8) + [0, 0, 0, 0, 0, 0, 0, 3]) + Data("moov\(Self.place)".utf8)).write(to: broken)
        do { _ = try await MediaSending.video(broken, quickTime: false); XCTFail("sent") } catch { XCTAssertTrue(error is ChatError, "\(error)") }
        let other = temporary("mp4")
        try Data("%PDF-1.7 ....".utf8).write(to: other)
        let file = try await MediaSending.video(other, quickTime: false)
        XCTAssertNil(file)
    }
}
