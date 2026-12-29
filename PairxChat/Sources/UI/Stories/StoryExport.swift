import AVFoundation
import CoreImage
import UIKit

/// The story file the server accepts: drawn on the device at 1080×1920, a photo as
/// JPEG, a video as H.264 + AAC at about 3.5 Mbit/s, 30 frames per second, the index first. The server only checks
/// and repacks it.
enum StoryExport {
    static let size = CGSize(width: 1080, height: 1920)
    static let videoBitrate = 3_500_000
    static let maxDuration: Double = 60

    enum Failure: LocalizedError {
        case unreadable, failed(String)
        var errorDescription: String? {
            switch self {
            case .unreadable: return Strings.Story.videoUnreadable
            case .failed(let reason): return reason
            }
        }
    }

    /// A photo: the canvas (media, stickers, text) and the drawing over it, as JPEG.
    @MainActor static func photo(canvas: UIView, drawing: UIImage?) throws -> URL {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let scale = size.width / max(1, canvas.bounds.width)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill(); context.fill(CGRect(origin: .zero, size: size))
            context.cgContext.scaleBy(x: scale, y: scale)
            canvas.layer.render(in: context.cgContext)
            drawing?.draw(in: canvas.bounds)
        }
        guard let data = image.jpegData(compressionQuality: 0.88) else { throw Failure.failed(Strings.Story.photoSaveFailed) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("story-\(UUID().uuidString).jpg")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// A photo of a batch: the picture filling the 9:16 frame, as JPEG.
    static func photo(image: UIImage) throws -> URL {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
        let picture = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.black.setFill(); context.fill(CGRect(origin: .zero, size: size))
            let scale = max(size.width / max(1, image.size.width), size.height / max(1, image.size.height))
            let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2, width: drawn.width, height: drawn.height))
        }
        guard let data = picture.jpegData(compressionQuality: 0.88) else { throw Failure.failed(Strings.Story.photoSaveFailed) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("story-\(UUID().uuidString).jpg")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// What lies over a video: stickers, text and drawing on a transparent 1080×1920 picture.
    @MainActor static func overlay(items: UIView, canvasSize: CGSize, drawing: UIImage?) -> CIImage? {
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
        let scale = size.width / max(1, canvasSize.width)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            context.cgContext.scaleBy(x: scale, y: scale)
            items.layer.render(in: context.cgContext)
            drawing?.draw(in: CGRect(origin: .zero, size: canvasSize))
        }
        return image.cgImage.map { CIImage(cgImage: $0) }
    }

    /// A video: the chosen part (at most 60 s), placed on the canvas as the person arranged it (`placement` maps the
    /// upright video's rectangle into canvas points), the overlay on top, sound kept unless `muted`.
    static func video(source: URL, range: CMTimeRange, placement: CGAffineTransform, canvasSize: CGSize, overlay: CIImage?, muted: Bool,
                      progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.unreadable }
        let (natural, preferred) = try await track.load(.naturalSize, .preferredTransform)
        let audio = muted ? nil : try await asset.loadTracks(withMediaType: .audio).first
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("story-\(UUID().uuidString).mp4")

        // Upright frame → canvas (the person's placement) → 1080×1920; Core Image's origin is at the bottom left.
        let upright = CGRect(origin: .zero, size: natural).applying(preferred)
        let toOrigin = CGAffineTransform(translationX: -upright.minX, y: -upright.minY)
        let scale = size.width / max(1, canvasSize.width)
        let composition = AVMutableVideoComposition(asset: asset) { request in
            var image = request.sourceImage.transformed(by: preferred).transformed(by: toOrigin)
            // Flip into UIKit space, place, then flip back for Core Image.
            let height = upright.height
            image = image.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height))
            image = image.transformed(by: placement.concatenating(CGAffineTransform(scaleX: scale, y: scale)))
            image = image.transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height))
            var frame = image.composited(over: CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: size)))
            if let overlay { frame = overlay.composited(over: frame) }
            request.finish(with: frame.cropped(to: CGRect(origin: .zero, size: size)), context: nil)
        }
        composition.renderSize = size
        composition.frameDuration = CMTime(value: 1, timescale: 30)

        let reader = try AVAssetReader(asset: asset)
        let end = min(range.duration.seconds, maxDuration)
        reader.timeRange = CMTimeRange(start: range.start, duration: CMTime(seconds: end, preferredTimescale: 600))
        let videoOut = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        videoOut.videoComposition = composition
        videoOut.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOut) else { throw Failure.unreadable }
        reader.add(videoOut)
        var audioOut: AVAssetReaderTrackOutput?
        if let audio {
            let out = AVAssetReaderTrackOutput(track: audio, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2])
            if reader.canAdd(out) { reader.add(out); audioOut = out }
        }

        let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: videoBitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoExpectedSourceFrameRateKey: 30,
            ] as [String: Any],
        ])
        videoIn.expectsMediaDataInRealTime = false
        writer.add(videoIn)
        var audioIn: AVAssetWriterInput?
        if audioOut != nil {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000,
            ])
            input.expectsMediaDataInRealTime = false
            if writer.canAdd(input) { writer.add(input); audioIn = input }
        }
        guard reader.startReading(), writer.startWriting() else {
            throw Failure.failed(reader.error?.localizedDescription ?? writer.error?.localizedDescription ?? Strings.Story.videoFailed)
        }
        writer.startSession(atSourceTime: reader.timeRange.start)
        let total = max(0.1, end)
        let start = reader.timeRange.start.seconds

        await withTaskGroup(of: Void.self) { group in
            let pump: @Sendable (AVAssetWriterInput, AVAssetReaderOutput, String, Bool) async -> Void = { input, out, label, report in
                await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                    let queue = DispatchQueue(label: "pairx.story.export.\(label)")
                    input.requestMediaDataWhenReady(on: queue) {
                        while input.isReadyForMoreMediaData {
                            guard reader.status == .reading, let sample = out.copyNextSampleBuffer() else {
                                input.markAsFinished()
                                done.resume()
                                return
                            }
                            if report { progress(min(1, (CMSampleBufferGetPresentationTimeStamp(sample).seconds - start) / total)) }
                            if !input.append(sample) {
                                input.markAsFinished()
                                done.resume()
                                return
                            }
                        }
                    }
                }
            }
            nonisolated(unsafe) let video = (videoIn, videoOut as AVAssetReaderOutput)
            group.addTask { await pump(video.0, video.1, "video", true) }
            if let audioIn, let audioOut {
                nonisolated(unsafe) let sound = (audioIn, audioOut as AVAssetReaderOutput)
                group.addTask { await pump(sound.0, sound.1, "audio", false) }
            }
        }
        await writer.finishWriting()
        if reader.status == .failed || writer.status != .completed {
            try? FileManager.default.removeItem(at: output)
            throw Failure.failed(writer.error?.localizedDescription ?? Strings.Story.videoFailed)
        }
        return output
    }
}
