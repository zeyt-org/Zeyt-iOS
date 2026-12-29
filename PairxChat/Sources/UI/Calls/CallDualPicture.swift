import Accelerate
import CoreMedia
import CoreVideo
import Foundation

/// Two cameras' pictures made into one, on the processor. The GPU (Metal, Core Image) is closed to an app in the background, and
/// there a call goes on in the system's picture in picture, camera included: the same picture has to be made there too. What there
/// is to do is little, a copy of one picture and a smaller one scaled onto it. Everything stays in the camera's own YCbCr planes
/// and its own turn, so the encoder sees the same size and rotation as from one camera and does not start over.
///
/// Used from one queue at a time (the camera's frames).
final class CallDualPicture {
    /// A camera's frame, shown turned clockwise by `rotation` degrees.
    struct Source {
        var buffer: CVPixelBuffer
        var rotation: Int
    }

    private var pool: CVPixelBufferPool?
    private var poolKey: [Int] = []
    private var scratch: [UnsafeMutableRawPointer?] = [nil, nil]
    private var scratchSize = [0, 0]

    deinit { for memory in scratch { free(memory) } }

    /// The two planes this can work with, as the cameras give them.
    static func takes(_ buffer: CVPixelBuffer) -> Bool {
        let format = CVPixelBufferGetPixelFormatType(buffer)
        return format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
    }

    /// The scene in a new buffer of `size`, to be shown turned as `own` is; nil when it cannot be made (the two do not fit together,
    /// no memory): the camera's own frame then goes out as it is. `mirrored`: the front camera as I see myself, for my own screen.
    func render(_ scene: CallDualStage.Scene, own: Source, other: Source?, side: CallCameraSide, size: CGSize, mirrored: Bool = false) -> CVPixelBuffer? {
        guard Self.takes(own.buffer), Int(size.width) % 2 == 0, Int(size.height) % 2 == 0, let out = make(size, like: own.buffer) else { return nil }
        func source(_ which: CallCameraSide) -> Source? { which == side ? own : other }
        guard let large = source(scene.large), CVPixelBufferLockBaseAddress(out, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(out, []) }
        let whole = CGRect(origin: .zero, size: size)
        let covered = scene.small != nil && scene.growth >= 1 && scene.opacity >= 1
        if !covered {
            guard draw(large, into: out, at: whole, rotation: own.rotation, mirrored: mirrored && scene.large == .front, radius: 0, opacity: 1) else { return nil }
        }
        if let small = scene.small {
            guard let source = source(small) else { return nil }
            let upright = own.rotation % 180 == 0 ? size : CGSize(width: size.height, height: size.width)
            let place = CallDualLayout.inBuffer(CallDualLayout.small(in: upright, growth: scene.growth), buffer: size, rotation: own.rotation)
            guard draw(source, into: out, at: place, rotation: own.rotation, mirrored: mirrored && small == .front,
                       radius: CallDualLayout.radius(in: upright, growth: scene.growth), opacity: scene.opacity) else { return nil }
        }
        return out
    }

    private func make(_ size: CGSize, like buffer: CVPixelBuffer) -> CVPixelBuffer? {
        let key = [Int(size.width), Int(size.height), Int(CVPixelBufferGetPixelFormatType(buffer))]
        if pool == nil || key != poolKey {
            let attributes: [CFString: Any] = [kCVPixelBufferWidthKey: key[0], kCVPixelBufferHeightKey: key[1], kCVPixelBufferPixelFormatTypeKey: key[2],
                                               kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true]
            pool = nil
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
            poolKey = key
        }
        guard let pool else { return nil }
        var out: CVPixelBuffer?
        // An encoder that fell behind holds its frames: a frame is left out rather than the memory filled.
        let limit = [kCVPixelBufferPoolAllocationThresholdKey: 12] as CFDictionary
        guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &out) == kCVReturnSuccess, let out else { return nil }
        // The colours' matrix and primaries are the camera's.
        CVBufferPropagateAttachments(buffer, out)
        return out
    }

    /// Fills `place` (in the buffer's own points) with the middle of the picture, nothing stretched.
    private func draw(_ source: Source, into out: CVPixelBuffer, at place: CGRect, rotation: Int, mirrored: Bool, radius: CGFloat, opacity: Double) -> Bool {
        let turn = ((source.rotation - rotation) % 360 + 360) % 360
        // Held sideways the two cameras are half a turn apart; a quarter is a moment of the phone being turned.
        guard turn % 180 == 0, CVPixelBufferGetPixelFormatType(source.buffer) == CVPixelBufferGetPixelFormatType(out) else { return false }
        let mirrorRows = rotation % 180 != 0
        let flipX = (turn == 180) != (mirrored && !mirrorRows), flipY = (turn == 180) != (mirrored && mirrorRows)
        let to = Self.even(place, in: CGSize(width: CVPixelBufferGetWidth(out), height: CVPixelBufferGetHeight(out)))
        let full = CGSize(width: CVPixelBufferGetWidth(source.buffer), height: CVPixelBufferGetHeight(source.buffer))
        let from = Self.even(CallDualLayout.crop(full, to: to.size), in: full)
        guard to.width >= 4, to.height >= 4, from.width >= 4, from.height >= 4,
              CVPixelBufferLockBaseAddress(source.buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(source.buffer, .readOnly) }
        for plane in 0..<2 {
            guard var piece = Self.plane(plane, of: source.buffer, from), let target = Self.plane(plane, of: out, to) else { return false }
            if piece.width != target.width || piece.height != target.height {
                guard var scaled = memory(0, like: target, plane: plane) else { return false }
                let flags = vImage_Flags(kvImageDoNotTile)
                guard (plane == 0 ? vImageScale_Planar8(&piece, &scaled, nil, flags) : vImageScale_CbCr8(&piece, &scaled, nil, flags)) == kvImageNoError else { return false }
                piece = scaled
            }
            if flipX {
                guard var turned = memory(1, like: target, plane: plane) else { return false }
                let flags = vImage_Flags(kvImageDoNotTile)
                guard (plane == 0 ? vImageHorizontalReflect_Planar8(&piece, &turned, flags) : vImageHorizontalReflect_Planar16U(&piece, &turned, flags)) == kvImageNoError else { return false }
                piece = turned
            }
            Self.lay(piece, on: target, pixel: plane + 1, flipY: flipY, radius: radius / CGFloat(plane + 1), opacity: opacity)
        }
        return true
    }

    /// Whole chroma points only: even places and sizes, inside the picture.
    private static func even(_ rect: CGRect, in size: CGSize) -> CGRect {
        let x = max(0, (rect.minX / 2).rounded() * 2), y = max(0, (rect.minY / 2).rounded() * 2)
        return CGRect(x: x, y: y, width: min((rect.width / 2).rounded() * 2, size.width - x), height: min((rect.height / 2).rounded() * 2, size.height - y))
    }

    private static func plane(_ index: Int, of buffer: CVPixelBuffer, _ rect: CGRect) -> vImage_Buffer? {
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, index) else { return nil }
        let row = CVPixelBufferGetBytesPerRowOfPlane(buffer, index), part = index + 1
        // The chroma plane has half the points each way and two bytes in each: across, the offset in bytes is the same.
        return vImage_Buffer(data: base + Int(rect.minY) / part * row + Int(rect.minX), height: vImagePixelCount(Int(rect.height) / part),
                             width: vImagePixelCount(Int(rect.width) / part), rowBytes: row)
    }

    private func memory(_ index: Int, like target: vImage_Buffer, plane: Int) -> vImage_Buffer? {
        let row = (Int(target.width) * (plane + 1) + 63) & ~63, bytes = row * Int(target.height)
        if scratchSize[index] < bytes {
            free(scratch[index])
            scratch[index] = malloc(bytes)
            scratchSize[index] = scratch[index] == nil ? 0 : bytes
        }
        guard let data = scratch[index] else { return nil }
        return vImage_Buffer(data: data, height: target.height, width: target.width, rowBytes: row)
    }

    /// Copies a piece onto its place: whole rows where nothing shows through, and the rounded corners' edges blended.
    private static func lay(_ piece: vImage_Buffer, on target: vImage_Buffer, pixel: Int, flipY: Bool, radius: CGFloat, opacity: Double) {
        let width = Int(target.width), height = Int(target.height), bytes = width * pixel
        let corner = min(Int(radius.rounded(.up)), min(width, height) / 2)
        let strength = Int32((min(max(opacity, 0), 1) * 256).rounded())
        guard strength > 0 else { return }
        func blend(_ from: UnsafePointer<UInt8>, _ to: UnsafeMutablePointer<UInt8>, _ range: Range<Int>, _ share: Int32) {
            for index in range { to[index] = UInt8(truncatingIfNeeded: (Int32(from[index]) * share + Int32(to[index]) * (256 - share) + 128) >> 8) }
        }
        for row in 0..<height {
            let from = (piece.data + (flipY ? height - 1 - row : row) * piece.rowBytes).assumingMemoryBound(to: UInt8.self)
            let to = (target.data + row * target.rowBytes).assumingMemoryBound(to: UInt8.self)
            let edge = min(row, height - 1 - row)
            let side = edge < corner ? corner : 0
            if side > 0 {
                let down = Float(radius) - Float(edge) - 0.5
                for x in 0..<side {
                    let across = Float(radius) - Float(x) - 0.5
                    let inside = min(max(Float(radius) - (across * across + down * down).squareRoot() + 0.5, 0), 1)
                    let share = Int32((inside * Float(strength)).rounded())
                    guard share > 0 else { continue }
                    blend(from, to, x * pixel..<(x + 1) * pixel, share)
                    blend(from, to, (width - 1 - x) * pixel..<(width - x) * pixel, share)
                }
            }
            if strength == 256 {
                memcpy(to + side * pixel, from + side * pixel, bytes - 2 * side * pixel)
            } else {
                blend(from, to, side * pixel..<bytes - side * pixel, strength)
            }
        }
    }
}
