internal import Accelerate
import CoreGraphics
import Foundation
internal import Libvpx

public enum StickerVideoError: Error, Equatable {
    case decoder
    case format
}

/// One VP9 stream — a sticker's picture, or its alpha — decoded with libvpx (BSD; StickerVideo/scripts).
final class VP9Stream {
    /// Allocated once: libvpx keeps pointers into it.
    private let context = UnsafeMutablePointer<vpx_codec_ctx_t>.allocate(capacity: 1)

    init() throws {
        context.initialize(to: vpx_codec_ctx_t())
        guard pairx_vp9_init(context, 1) == VPX_CODEC_OK else {
            context.deallocate()
            throw StickerVideoError.decoder
        }
    }

    deinit {
        vpx_codec_destroy(context)
        context.deallocate()
    }

    /// The picture this frame shows: valid until the next call.
    func decode(_ data: Data) throws -> UnsafeMutablePointer<vpx_image_t>? {
        let status = data.withUnsafeBytes { raw in
            vpx_codec_decode(context, raw.bindMemory(to: UInt8.self).baseAddress, UInt32(raw.count), nil, 0)
        }
        guard status == VPX_CODEC_OK else { throw StickerVideoError.decoder }
        var iterator: vpx_codec_iter_t?
        return vpx_codec_get_frame(context, &iterator)
    }
}

/// Plays a clip's frames in order, round and round: each `next()` is the next picture with its alpha, premultiplied
/// BGRA as Core Animation draws it without converting. Not thread-safe: one queue at a time drives it.
public final class StickerClipDecoder {
    public let clip: WebMClip
    private let picture: VP9Stream
    private let alpha: VP9Stream
    private var index = 0
    private var conversions: [Int: vImage_YpCbCrToARGB] = [:]

    public init(clip: WebMClip) throws {
        self.clip = clip
        picture = try VP9Stream()
        alpha = try VP9Stream()
    }

    /// The frame that shows next, its place in the clip and how long it shows, in milliseconds. After the last frame
    /// the first comes again (it is a keyframe, so the decoders start over from it).
    public func next() throws -> (image: CGImage, index: Int, length: Int) {
        if index >= clip.frames.count { index = 0 }
        let at = index
        let frame = clip.frames[at]
        index += 1
        guard let shown = try picture.decode(frame.data) else { throw StickerVideoError.decoder }
        let mask = try frame.alpha.flatMap { try alpha.decode($0) }
        return (try image(shown.pointee, mask?.pointee), at, clip.length(of: at))
    }

    /// Back to the first frame.
    public func rewind() { index = 0 }

    private func conversion(_ image: vpx_image_t) -> vImage_YpCbCrToARGB {
        let full = image.range == VPX_CR_FULL_RANGE
        let bt709 = image.cs == VPX_CS_BT_709
        let key = (full ? 1 : 0) | (bt709 ? 2 : 0)
        if let known = conversions[key] { return known }
        var range = full
            ? vImage_YpCbCrPixelRange(Yp_bias: 0, CbCr_bias: 128, YpRangeMax: 255, CbCrRangeMax: 255, YpMax: 255, YpMin: 0, CbCrMax: 255, CbCrMin: 0)
            : vImage_YpCbCrPixelRange(Yp_bias: 16, CbCr_bias: 128, YpRangeMax: 235, CbCrRangeMax: 240, YpMax: 235, YpMin: 16, CbCrMax: 240, CbCrMin: 16)
        var info = vImage_YpCbCrToARGB()
        _ = vImageConvert_YpCbCrToARGB_GenerateConversion(bt709 ? kvImage_YpCbCrToARGBMatrix_ITU_R_709_2 : kvImage_YpCbCrToARGBMatrix_ITU_R_601_4,
                                                          &range, &info, kvImage420Yp8_Cb8_Cr8, kvImageARGB8888, vImage_Flags(kvImageNoFlags))
        conversions[key] = info
        return info
    }

    private func image(_ shown: vpx_image_t, _ mask: vpx_image_t?) throws -> CGImage {
        guard shown.fmt == VPX_IMG_FMT_I420 else { throw StickerVideoError.format }
        let width = Int(shown.d_w), height = Int(shown.d_h)
        let rowBytes = width * 4
        let pixels = UnsafeMutableRawPointer.allocate(byteCount: rowBytes * height, alignment: 64)
        var y = vImage_Buffer(data: shown.planes.0, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: Int(shown.stride.0))
        var cb = vImage_Buffer(data: shown.planes.1, height: vImagePixelCount((height + 1) / 2), width: vImagePixelCount((width + 1) / 2), rowBytes: Int(shown.stride.1))
        var cr = vImage_Buffer(data: shown.planes.2, height: vImagePixelCount((height + 1) / 2), width: vImagePixelCount((width + 1) / 2), rowBytes: Int(shown.stride.2))
        var out = vImage_Buffer(data: pixels, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
        var info = conversion(shown)
        // ARGB in memory as B, G, R, A: what a little-endian 32-bit pixel with alpha first is.
        let order: [UInt8] = [3, 2, 1, 0]
        var status = vImageConvert_420Yp8_Cb8_Cr8ToARGB8888(&y, &cb, &cr, &out, &info, order, 255, vImage_Flags(kvImageNoFlags))
        var hasAlpha = false
        if status == kvImageNoError, let mask, Int(mask.d_w) == width, Int(mask.d_h) == height {
            // The alpha stream's luma is the alpha itself; it goes to the fourth byte, then the colour is premultiplied.
            var plane = vImage_Buffer(data: mask.planes.0, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: Int(mask.stride.0))
            status = vImageOverwriteChannels_ARGB8888(&plane, &out, &out, 0x1, vImage_Flags(kvImageNoFlags))
            if status == kvImageNoError { status = vImagePremultiplyData_RGBA8888(&out, &out, vImage_Flags(kvImageNoFlags)) }
            hasAlpha = true
        }
        guard status == kvImageNoError,
              let provider = CGDataProvider(dataInfo: nil, data: pixels, size: rowBytes * height, releaseData: { _, data, _ in data.deallocate() }) else {
            pixels.deallocate()
            throw StickerVideoError.format
        }
        let alphaInfo = hasAlpha ? CGImageAlphaInfo.premultipliedFirst : CGImageAlphaInfo.noneSkipFirst
        let bitmap = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | alphaInfo.rawValue)
        guard let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: bitmap, provider: provider,
                                  decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw StickerVideoError.format }
        return image
    }
}
