// Adapted from Oplexx Services/ImageKernel.swift
import UIKit

/// Pure Swift image processing — bilinear resize + circular mask.
/// Replaces C++ ImageKernelCore.
enum ImageKernel {
    fileprivate static let bytesPerPixel = 4

    static func downsample(image: UIImage, maxDimension: CGFloat) -> UIImage? {
        guard maxDimension.isFinite, maxDimension > 0 else { return nil }
        guard let source = RGBAImage.make(from: image) else { return nil }
        guard let target = aspectFitSize(
            sourceWidth: source.width,
            sourceHeight: source.height,
            maxDimension: maxDimension
        ) else { return nil }

        if target.width == source.width && target.height == source.height {
            return image
        }

        return transform(source: source, targetWidth: target.width, targetHeight: target.height, circularMask: false)
    }

    static func resize(image: UIImage, targetWidth: Int, targetHeight: Int, circularMask: Bool = false) -> UIImage? {
        guard targetWidth > 0, targetHeight > 0 else { return nil }
        guard let source = RGBAImage.make(from: image) else { return nil }
        return transform(source: source, targetWidth: targetWidth, targetHeight: targetHeight, circularMask: circularMask)
    }

    private static func transform(
        source: RGBAImage,
        targetWidth: Int,
        targetHeight: Int,
        circularMask: Bool
    ) -> UIImage? {
        guard targetWidth > 0, targetHeight > 0 else { return nil }

        var outputBytes: [UInt8]
        if source.width == targetWidth && source.height == targetHeight {
            outputBytes = [UInt8](source.data)
        } else {
            outputBytes = resizeRGBA(
                source: [UInt8](source.data),
                sourceWidth: source.width,
                sourceHeight: source.height,
                targetWidth: targetWidth,
                targetHeight: targetHeight
            )
            guard outputBytes.count == targetWidth * targetHeight * bytesPerPixel else { return nil }
        }

        if circularMask {
            applyCircularMask(&outputBytes, width: targetWidth, height: targetHeight)
        }

        return RGBAImage.makeUIImage(data: Data(outputBytes), width: targetWidth, height: targetHeight)
    }

    // MARK: - Bilinear Resize (replaces C++ ResizeRGBA)

    private static func resizeRGBA(
        source: [UInt8],
        sourceWidth: Int,
        sourceHeight: Int,
        targetWidth: Int,
        targetHeight: Int
    ) -> [UInt8] {
        let srcW = sourceWidth, srcH = sourceHeight
        let dstW = targetWidth, dstH = targetHeight
        let bpp = bytesPerPixel

        guard source.count == srcW * srcH * bpp else { return [] }

        // Build axis sample tables (bilinear interpolation weights)
        struct AxisSample { let low: Int; let high: Int; let weight: Float }

        func buildSamples(sourceCount: Int, targetCount: Int) -> [AxisSample] {
            let scale = Float(sourceCount) / Float(targetCount)
            return (0 ..< targetCount).map { t in
                let pos = max(0, min((Float(t) + 0.5) * scale - 0.5, Float(sourceCount - 1)))
                let low = min(Int(pos), sourceCount - 1)
                let high = min(low + 1, sourceCount - 1)
                return AxisSample(low: low, high: high, weight: pos - Float(low))
            }
        }

        let xSamples = buildSamples(sourceCount: srcW, targetCount: dstW)
        let ySamples = buildSamples(sourceCount: srcH, targetCount: dstH)

        var output = [UInt8](repeating: 0, count: dstW * dstH * bpp)

        for ty in 0 ..< dstH {
            let ys = ySamples[ty]
            let srcRowLow = ys.low * srcW * bpp
            let srcRowHigh = ys.high * srcW * bpp

            for tx in 0 ..< dstW {
                let xs = xSamples[tx]
                let s00 = srcRowLow + xs.low * bpp
                let s01 = srcRowLow + xs.high * bpp
                let s10 = srcRowHigh + xs.low * bpp
                let s11 = srcRowHigh + xs.high * bpp
                let dstBase = (ty * dstW + tx) * bpp

                for ch in 0 ..< bpp {
                    let top = Float(source[s00 + ch]) + (Float(source[s01 + ch]) - Float(source[s00 + ch])) * xs.weight
                    let bot = Float(source[s10 + ch]) + (Float(source[s11 + ch]) - Float(source[s10 + ch])) * xs.weight
                    let val = top + (bot - top) * ys.weight
                    output[dstBase + ch] = UInt8(max(0, min(255, Int(val + 0.5))))
                }
            }
        }

        return output
    }

    // MARK: - Circular Mask (replaces C++ ApplyCircularMaskRGBA)

    private static func applyCircularMask(_ pixels: inout [UInt8], width: Int, height: Int) {
        let cx = Float(width - 1) * 0.5
        let cy = Float(height - 1) * 0.5
        let r = Float(min(width, height)) * 0.5
        let r2 = r * r

        for y in 0 ..< height {
            let dy = Float(y) - cy
            for x in 0 ..< width {
                let dx = Float(x) - cx
                if dx * dx + dy * dy > r2 {
                    pixels[(y * width + x) * bytesPerPixel + 3] = 0 // zero alpha
                }
            }
        }
    }

    // MARK: - Aspect Fit

    private static func aspectFitSize(sourceWidth: Int, sourceHeight: Int, maxDimension: CGFloat) -> (width: Int, height: Int)? {
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }
        let limit = Int(maxDimension.rounded(.down))
        guard limit > 0 else { return nil }
        let sourceMax = max(sourceWidth, sourceHeight)
        if sourceMax <= limit { return (sourceWidth, sourceHeight) }
        let scale = Double(limit) / Double(sourceMax)
        return (max(1, min(limit, Int((Double(sourceWidth) * scale).rounded(.toNearestOrAwayFromZero)))),
                max(1, min(limit, Int((Double(sourceHeight) * scale).rounded(.toNearestOrAwayFromZero)))))
    }
}

// MARK: - RGBA Image Helper

private struct RGBAImage {
    let width: Int
    let height: Int
    let data: Data

    static func make(from image: UIImage) -> RGBAImage? {
        guard let pixelSize = pixelSize(for: image) else { return nil }
        let width = pixelSize.width, height = pixelSize.height
        guard width > 0, height > 0 else { return nil }

        let pixelCount = width.multipliedReportingOverflow(by: height)
        guard !pixelCount.overflow else { return nil }
        let byteCount = pixelCount.partialValue.multipliedReportingOverflow(by: ImageKernel.bytesPerPixel)
        guard !byteCount.overflow else { return nil }
        let bytesPerRow = width * ImageKernel.bytesPerPixel

        var bytes = Data(count: byteCount.partialValue)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))

        let ok = bytes.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress,
                  let ctx = CGContext(data: base, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: colorSpace, bitmapInfo: bitmapInfo.rawValue)
            else { return false }
            ctx.interpolationQuality = .high
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            if let cg = image.cgImage, image.imageOrientation == .up {
                ctx.draw(cg, in: rect)
            } else {
                UIGraphicsPushContext(ctx); image.draw(in: rect); UIGraphicsPopContext()
            }
            return true
        }
        guard ok else { return nil }
        return RGBAImage(width: width, height: height, data: bytes)
    }

    static func makeUIImage(data: Data, width: Int, height: Int) -> UIImage? {
        guard width > 0, height > 0 else { return nil }
        let byteCount = width * height * ImageKernel.bytesPerPixel
        guard data.count == byteCount else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
        guard let provider = CGDataProvider(data: data as CFData),
              let cgImage = CGImage(width: width, height: height,
                                    bitsPerComponent: 8, bitsPerPixel: 32,
                                    bytesPerRow: width * ImageKernel.bytesPerPixel,
                                    space: colorSpace, bitmapInfo: bitmapInfo,
                                    provider: provider, decode: nil,
                                    shouldInterpolate: true, intent: .defaultIntent)
        else { return nil }
        return UIImage(cgImage: cgImage, scale: UIScreen.main.scale, orientation: .up)
    }

    private static func pixelSize(for image: UIImage) -> (width: Int, height: Int)? {
        if let cg = image.cgImage { return (cg.width, cg.height) }
        let scale = image.scale > 0 ? image.scale : UIScreen.main.scale
        let w = Int((image.size.width * scale).rounded(.toNearestOrAwayFromZero))
        let h = Int((image.size.height * scale).rounded(.toNearestOrAwayFromZero))
        guard w > 0, h > 0 else { return nil }
        return (w, h)
    }
}
