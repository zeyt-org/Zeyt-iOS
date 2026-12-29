import AVFoundation
import CoreImage
import UIKit
import Vision

/// How the editor left a video sticker: what of each frame is kept — the
/// subject found on every frame, or the same shape on all — its edge, where a frame goes on the 512 px sticker and the
/// decorations over it.
struct StickerVideoLayout: @unchecked Sendable {
    /// The subject, found again on every frame; otherwise `mask` (the editor's shape) on all of them.
    var object: Bool
    var mask: CGImage?
    var outline: Bool
    /// The edge in the frame's pixels.
    var outlineRadius: CGFloat
    /// A frame's size: the clip's, upright, at most 1024 px (StickerCutout.prepare).
    var photoSize: CGSize
    /// From a frame's pixels (top-left origin) to the sticker's.
    var place: CGAffineTransform
    /// Text, emoji and drawing, 512 px.
    var overlay: CGImage?
}

/// Makes what the server turns into the sticker: an MP4 (H.264) twice as wide as high — each finished frame on the
/// left, its alpha as grey on the right — at 30 fps for at most 3 s; with the first frame as a PNG and small frames for
/// the last step's preview. All on the device, off the main thread; nothing is sent from here.
enum StickerVideoComposer {
    static let side = 512
    static let fps: Int32 = 30
    static let longest: Double = 3

    struct Made {
        let mp4: Data
        let still: Data
        let preview: UIImage
    }

    enum Failure: Error { case unreadable, empty, tooLarge }

    /// The first frame of `range`, upright, for the editor.
    static func firstFrame(of asset: AVAsset, at time: CMTime) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
        generator.maximumSize = CGSize(width: 1024, height: 1024)
        return await Task.detached(priority: .userInitiated) { () -> UIImage? in
            (try? generator.copyCGImage(at: time, actualTime: nil)).map { UIImage(cgImage: $0) }
        }.value
    }

    static func make(asset: AVAsset, range: CMTimeRange, layout: StickerVideoLayout, progress: @escaping @Sendable (Double) -> Void) async throws -> Made {
        try await Task.detached(priority: .userInitiated) {
            try await compose(asset: asset, range: range, layout: layout, progress: progress)
        }.value
    }

    private static func compose(asset: AVAsset, range: CMTimeRange, layout: StickerVideoLayout, progress: @escaping @Sendable (Double) -> Void) async throws -> Made {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Failure.unreadable }
        let (natural, turn) = try await track.load(.naturalSize, .preferredTransform)
        let size = layout.photoSize
        // Upright (the track's own turn), then scaled to the size the editor worked at.
        let turned = CGRect(origin: .zero, size: natural).applying(turn)
        let scale = size.width / max(1, abs(turned.width))
        let transform = turn.concatenating(CGAffineTransform(translationX: -turned.minX, y: -turned.minY)).concatenating(CGAffineTransform(scaleX: scale, y: scale))
        let instruction = AVMutableVideoCompositionInstruction()
        let duration = CMTimeMinimum(range.duration, CMTime(seconds: longest, preferredTimescale: 600))
        instruction.timeRange = CMTimeRange(start: range.start, duration: duration)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(transform, at: range.start)
        instruction.layerInstructions = [layer]
        let composition = AVMutableVideoComposition()
        composition.instructions = [instruction]
        composition.renderSize = size
        composition.frameDuration = CMTime(value: 1, timescale: fps)
        // HDR from an iPhone's camera comes out as ordinary colour, as the sticker is.
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2

        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = instruction.timeRange
        let output = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.videoComposition = composition
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw Failure.unreadable }
        reader.add(output)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sticker-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: side * 2,
            AVVideoHeightKey: side,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 6_000_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                                              AVVideoExpectedSourceFrameRateKey: fps, AVVideoMaxKeyFrameIntervalKey: fps],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: side * 2, kCVPixelBufferHeightKey as String: side,
        ])
        guard writer.canAdd(input) else { throw Failure.unreadable }
        writer.add(input)
        guard reader.startReading(), writer.startWriting() else { throw Failure.unreadable }
        writer.startSession(atSourceTime: .zero)

        let total = max(1, Int(duration.seconds * Double(fps)))
        let cutter = Cutter(layout: layout)
        var index = 0
        var still: Data?
        var frames: [UIImage] = []
        while let sample = output.copyNextSampleBuffer(), let buffer = CMSampleBufferGetImageBuffer(sample), index < Int(longest) * Int(fps) {
            let finished = try cutter.frame(buffer)
            if index == 0 {
                still = UIImage(cgImage: finished).pngData()
                if isEmpty(finished) { reader.cancelReading(); writer.cancelWriting(); throw Failure.empty }
            }
            if index % 2 == 0, let small = UIImage(cgImage: finished).preparingThumbnail(of: CGSize(width: 220, height: 220)) { frames.append(small) }
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
            guard let pool = adaptor.pixelBufferPool else { throw Failure.unreadable }
            var packed: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &packed)
            guard let packed, pack(finished, into: packed) else { throw Failure.unreadable }
            adaptor.append(packed, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: fps))
            index += 1
            progress(min(1, Double(index) / Double(total)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed, index > 0, let still else { throw Failure.unreadable }
        let mp4 = try Data(contentsOf: file)
        guard mp4.count <= 4 * 1024 * 1024 else { throw Failure.tooLarge }
        let preview = UIImage.animatedImage(with: frames, duration: Double(index) / Double(fps)) ?? frames.first ?? UIImage()
        return Made(mp4: mp4, still: still, preview: preview)
    }

    /// One frame through the layout: cut, edged, placed on 512 and decorated. Remembers the last mask, so the subject's
    /// edge moves smoothly and a frame where it was not found keeps the previous one.
    private final class Cutter {
        let layout: StickerVideoLayout
        private let context = CIContext(options: [.cacheIntermediates: false])
        private var previous: CIImage?

        init(layout: StickerVideoLayout) { self.layout = layout }

        func frame(_ buffer: CVPixelBuffer) throws -> CGImage {
            let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
            let picture = CIImage(cvPixelBuffer: buffer)
            guard let photo = context.createCGImage(picture, from: picture.extent) else { throw Failure.unreadable }
            let maskImage: CGImage?
            if layout.object {
                maskImage = subject(buffer, width: width, height: height)
            } else {
                maskImage = layout.mask
            }
            let all = CGRect(x: 0, y: 0, width: width, height: height)
            guard let cut = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Failure.unreadable }
            if let maskImage { cut.clip(to: all, mask: maskImage) } else if layout.object { return blank() }
            cut.draw(photo, in: all)
            guard let kept = cut.makeImage() else { throw Failure.unreadable }
            let edge = layout.outline ? StickerCutout.outline(of: UIImage(cgImage: kept), radius: layout.outlineRadius).cgImage : nil
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
            let size = CGFloat(StickerVideoComposer.side)
            let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { context in
                let g = context.cgContext
                g.saveGState()
                g.concatenate(layout.place)
                let r = layout.outlineRadius
                if let edge { UIImage(cgImage: edge).draw(in: CGRect(x: -r, y: -r, width: CGFloat(width) + r * 2, height: CGFloat(height) + r * 2)) }
                UIImage(cgImage: kept).draw(in: all)
                g.restoreGState()
                if let overlay = layout.overlay { UIImage(cgImage: overlay).draw(in: CGRect(x: 0, y: 0, width: size, height: size)) }
            }
            guard let finished = image.cgImage else { throw Failure.unreadable }
            return finished
        }

        private func blank() -> CGImage {
            let size = StickerVideoComposer.side
            let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            return context.makeImage()!
        }

        /// The subject's mask on this frame: everything in the foreground (iOS 17), else people (iOS 16); softened with
        /// the last frame's so it does not flicker.
        private func subject(_ buffer: CVPixelBuffer, width: Int, height: Int) -> CGImage? {
            var found: CIImage?
            let handler = VNImageRequestHandler(cvPixelBuffer: buffer)
            if #available(iOS 17.0, *) {
                let request = VNGenerateForegroundInstanceMaskRequest()
                if (try? handler.perform([request])) != nil, let result = request.results?.first,
                   let mask = try? result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler) {
                    found = CIImage(cvPixelBuffer: mask)
                }
            } else {
                let request = VNGeneratePersonSegmentationRequest()
                request.qualityLevel = .balanced
                if (try? handler.perform([request])) != nil, let mask = request.results?.first?.pixelBuffer {
                    let small = CIImage(cvPixelBuffer: mask)
                    found = small.transformed(by: CGAffineTransform(scaleX: CGFloat(width) / small.extent.width, y: CGFloat(height) / small.extent.height))
                }
            }
            let current: CIImage? = switch (found, previous) {
            case let (found?, previous?): found.applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": previous, "inputTime": 0.3])
            case let (found?, nil): found
            case let (nil, previous): previous
            }
            previous = current
            guard let current else { return nil }
            return context.createCGImage(current, from: CGRect(x: 0, y: 0, width: width, height: height), format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
        }
    }

    /// The finished frame on the left, without premultiplying (the server takes colour and alpha apart), and its alpha
    /// as grey on the right.
    private static func pack(_ image: CGImage, into buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        // The frame as BGRA, premultiplied, then straight.
        guard let frame = CGContext(data: base, width: side, height: side, bitsPerComponent: 8, bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { return false }
        frame.clear(CGRect(x: 0, y: 0, width: side, height: side))
        frame.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        // Accelerate is not imported here: in the app module its operators leak into every file and make arithmetic
        // ambiguous in a Release build. The loop below takes the colour back from premultiplied (B, G, R, A in memory).
        let right = base + side * 4
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let mask = right.assumingMemoryBound(to: UInt8.self)
        for y in 0..<side {
            let row = pixels + y * rowBytes
            let out = mask + y * rowBytes
            for x in 0..<side {
                let alpha = row[x * 4 + 3]
                out[x * 4] = alpha; out[x * 4 + 1] = alpha; out[x * 4 + 2] = alpha; out[x * 4 + 3] = 255
                if alpha > 0 && alpha < 255 {
                    let a = UInt32(alpha)
                    for c in 0..<3 { row[x * 4 + c] = UInt8(min(255, (UInt32(row[x * 4 + c]) * 255 + a / 2) / a)) }
                }
                row[x * 4 + 3] = 255
            }
        }
        return true
    }

    /// Nothing to see: the subject was not found and no shape kept anything.
    private static func isEmpty(_ image: CGImage) -> Bool {
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return !stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] > 8 }
    }
}
