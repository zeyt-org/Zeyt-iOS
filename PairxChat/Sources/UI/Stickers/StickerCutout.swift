import CoreImage
import UIKit
import Vision

/// The picture a sticker is made from: the photo upright and at most 1024 px,
/// and its mask — white keeps a pixel, black erases it. The mask lives in a bitmap the brushes paint into.
@MainActor final class StickerMask {
    let photo: CGImage
    let width: Int
    let height: Int
    private let context: CGContext

    /// `mask` nil keeps the whole photo.
    init?(photo: CGImage, mask: CGImage?) {
        self.photo = photo
        width = photo.width; height = photo.height
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        self.context = context
        let all = CGRect(x: 0, y: 0, width: width, height: height)
        if let mask { context.draw(mask, in: all) } else { context.setFillColor(gray: 1, alpha: 1); context.fill(all) }
        context.setLineCap(.round); context.setLineJoin(.round)
    }

    var snapshot: CGImage? { context.makeImage() }

    func restore(_ image: CGImage) {
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }

    /// The ready shapes of the first step: a circle or a rounded square in the middle of the photo, or all of it.
    enum Shape { case circle, rounded, whole }

    func fill(_ shape: Shape) {
        let all = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(gray: shape == .whole ? 1 : 0, alpha: 1)
        context.fill(all)
        guard shape != .whole else { return }
        let side = CGFloat(min(width, height)) * 0.96
        let square = CGRect(x: (CGFloat(width) - side) / 2, y: (CGFloat(height) - side) / 2, width: side, height: side)
        context.setFillColor(gray: 1, alpha: 1)
        context.addPath(shape == .circle ? CGPath(ellipseIn: square, transform: nil)
                                         : CGPath(roundedRect: square, cornerWidth: side * 0.22, cornerHeight: side * 0.22, transform: nil))
        context.fillPath()
    }

    /// Where something is kept, in the photo's pixels (top-left origin); nil when everything is erased.
    func contentBounds() -> CGRect? {
        guard let data = context.data else { return nil }
        let row = context.bytesPerRow
        let pixels = data.bindMemory(to: UInt8.self, capacity: row * height)
        var minX = width, minY = height, maxX = -1, maxY = -1
        for y in stride(from: 0, to: height, by: 2) {
            let line = pixels + y * row
            for x in stride(from: 0, to: width, by: 2) where line[x] > 32 {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        // The bitmap's memory runs from the picture's top row, as the photo's pixels do.
        return CGRect(x: minX, y: minY, width: maxX - minX + 2, height: maxY - minY + 2)
    }

    /// A stroke of the brush between two points of the photo (top-left origin), `keep` true restoring the photo.
    func paint(from: CGPoint, to: CGPoint, width brush: CGFloat, keep: Bool) {
        context.setStrokeColor(gray: keep ? 1 : 0, alpha: 1)
        context.setLineWidth(brush)
        context.move(to: CGPoint(x: from.x, y: CGFloat(height) - from.y))
        context.addLine(to: CGPoint(x: to.x, y: CGFloat(height) - to.y))
        context.strokePath()
    }

    /// The photo with what the mask erased made transparent.
    func render() -> UIImage? {
        guard let mask = context.makeImage(),
              let out = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: width, height: height)
        out.clip(to: all, mask: mask)
        out.draw(photo, in: all)
        return out.makeImage().map { UIImage(cgImage: $0) }
    }
}

enum StickerCutout {
    static let side = 1024

    /// Upright and at most 1024 px on its longer side.
    static func prepare(_ image: UIImage) -> CGImage? {
        let longer = max(image.size.width, image.size.height)
        guard longer > 0 else { return nil }
        let scale = min(1, CGFloat(side) / longer)
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }.cgImage
    }

    /// The subject cut out by the system (iOS 17): its mask at the photo's size; nil when there is none or on iOS 16,
    /// where the person erases the background themselves.
    static func subject(of photo: CGImage) async -> CGImage? {
        guard #available(iOS 17.0, *) else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> CGImage? in
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: photo)
            guard (try? handler.perform([request])) != nil, let result = request.results?.first,
                  let buffer = try? result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler) else { return nil }
            let mask = CIImage(cvPixelBuffer: buffer)
            return CIContext().createCGImage(mask, from: mask.extent, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
        }.value
    }

    /// The white edge of a sticker: the picture's silhouette grown by `radius` on every side, the picture padded by it.
    static func outline(of image: UIImage, radius: CGFloat) -> UIImage {
        let size = CGSize(width: image.size.width + radius * 2, height: image.size.height + radius * 2)
        let format = UIGraphicsImageRendererFormat(); format.scale = image.scale; format.opaque = false
        let white = image.withTintColor(.white, renderingMode: .alwaysOriginal)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            for ring in [radius, radius * 0.6] {
                for step in 0..<24 {
                    let angle = Double(step) / 24 * 2 * .pi
                    white.draw(at: CGPoint(x: radius + cos(angle) * ring, y: radius + sin(angle) * ring))
                }
            }
        }
    }

    /// The finished sticker as the server takes it: a PNG of 512 px, smaller if it would pass a megabyte.
    static func png(_ render: (CGFloat) -> UIImage) -> Data? {
        for side in [512, 448, 384] as [CGFloat] {
            if let data = render(side).pngData(), data.count <= 1024 * 1024 { return data }
        }
        return nil
    }
}
