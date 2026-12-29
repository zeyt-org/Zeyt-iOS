import AVFoundation
import CoreImage
import CoreMedia

/// The picture of a round video message: a 400×400 square from the middle of a camera frame, turned upright for a
/// phone held upright, the front camera mirrored as people see themselves. The file holds the square; the apps draw
/// it as a circle. Colours are read as the camera tagged them and written as BT.709, which the file declares too
/// (`VideoCircleWriter`), so every player shows them alike. Used on the output's queue only.
final class VideoCircleFrames {
    static let side = 400
    static let colorSpace = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
    private let context: CIContext
    private var pool: CVPixelBufferPool?

    init(context: CIContext) { self.context = context }

    /// The square of one camera frame. `upright` frames (the simulator's stand-in) are taken as they are.
    func square(_ buffer: CVPixelBuffer, camera: AVCaptureDevice.Position, upright: Bool) -> CIImage {
        var image = CIImage(cvPixelBuffer: buffer)
        // The sensors deliver landscape frames: the back camera's top is to the right, the front one's to the left,
        // and the front one is shown mirrored.
        if !upright { image = image.oriented(camera == .front ? .leftMirrored : .right) }
        let side = CGFloat(Self.side)
        let scale = side / min(image.extent.width, image.extent.height)
        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
        let crop = CGRect(x: image.extent.midX - side / 2, y: image.extent.midY - side / 2, width: side, height: side)
        return image.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
    }

    /// One camera's picture fading into the other's; `progress` 0…1.
    func dissolve(from previous: CIImage, to current: CIImage, progress: Double) -> CIImage {
        guard let filter = CIFilter(name: "CIDissolveTransition") else { return current }
        filter.setValue(previous, forKey: kCIInputImageKey)
        filter.setValue(current, forKey: kCIInputTargetImageKey)
        filter.setValue(max(0, min(1, progress)), forKey: kCIInputTimeKey)
        return filter.outputImage?.cropped(to: current.extent) ?? current
    }

    /// The square drawn into a buffer of its own, as a sample at the camera frame's time.
    func sample(_ image: CIImage, timedAs source: CMSampleBuffer) -> CMSampleBuffer? {
        if pool == nil { pool = Self.makePool() }
        var buffer: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return nil }
        context.render(image, to: buffer, bounds: CGRect(x: 0, y: 0, width: Self.side, height: Self.side), colorSpace: Self.colorSpace)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        var format: CMFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format) == noErr, let format else { return nil }
        var timing = CMSampleTimingInfo()
        guard CMSampleBufferGetSampleTimingInfo(source, at: 0, timingInfoOut: &timing) == noErr else { return nil }
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample)
        return sample
    }

    /// The square as a still picture: the cover of the message until its preview comes from the server.
    func image(_ square: CIImage) -> CGImage? {
        context.createCGImage(square, from: CGRect(x: 0, y: 0, width: Self.side, height: Self.side), format: .BGRA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }

    private static func makePool() -> CVPixelBufferPool? {
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: side,
            kCVPixelBufferHeightKey as String: side,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
        return pool
    }
}
