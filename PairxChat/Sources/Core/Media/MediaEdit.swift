import CoreGraphics
import Foundation

/// What the person changed in a photo or video before sending it, kept apart from the original: nothing is rendered until the send, every change can be undone, and «Сбросить» returns the original.
///
/// The picture as shown («the frame») is the upright original turned `quarterTurns` times a quarter to the left, flipped
/// left to right when `mirrored`, then straightened by `straighten` and enlarged just enough to fill the same frame, as
/// the Photos app straightens. `crop` is a part of the frame in fractions of its width and height (0…1, top-left origin).
/// The drawing and the text (`overlay`) lie on the frame too, so a later crop keeps them where they were on the picture.
public struct MediaEdit: Equatable, Sendable, Codable {
    public var crop: CGRect
    /// Quarter turns to the left, 0…3.
    public var quarterTurns: Int
    public var mirrored: Bool
    /// The small turn of «выпрямление», radians, counter-clockwise on screen, within ±maxStraighten.
    public var straighten: Double = 0
    /// Light, colour and blur (MediaAdjustments).
    public var adjustments = MediaAdjustments()
    /// The drawing, the text and the stickers.
    public var overlay = MediaOverlay()
    /// The part of a video kept, in seconds of the original; nil keeps all of it.
    public var trim: ClosedRange<Double>?
    /// A video sent without its sound.
    public var muted: Bool

    public static let maxStraighten = Double.pi / 4

    public static let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    public static let identity = MediaEdit()

    public init(crop: CGRect = MediaEdit.full, quarterTurns: Int = 0, mirrored: Bool = false, straighten: Double = 0, adjustments: MediaAdjustments = MediaAdjustments(),
                overlay: MediaOverlay = MediaOverlay(), trim: ClosedRange<Double>? = nil, muted: Bool = false) {
        self.crop = crop; self.quarterTurns = ((quarterTurns % 4) + 4) % 4; self.mirrored = mirrored; self.straighten = straighten
        self.adjustments = adjustments; self.overlay = overlay; self.trim = trim; self.muted = muted
    }

    /// Whether the picture itself changes (crop, turn, flip, light, drawing); a video's trim and sound are apart.
    public var changesPicture: Bool { changesGeometry || !adjustments.isIdentity || !overlay.isEmpty }
    /// Whether the frame or its part differ from the original's.
    public var changesGeometry: Bool { quarterTurns != 0 || mirrored || abs(straighten) > 0.0001 || !MediaEdit.isFull(crop) }

    /// How much a straightened picture is enlarged to fill its frame of `size` with no empty corners.
    public static func straightenScale(_ angle: Double, frame size: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0, angle != 0 else { return 1 }
        let c = CGFloat(abs(cos(angle))), s = CGFloat(abs(sin(angle)))
        return c + max(size.width / size.height, size.height / size.width) * s
    }
    public var isIdentity: Bool { !changesPicture && trim == nil && !muted }

    static func isFull(_ rect: CGRect) -> Bool {
        abs(rect.minX) < 0.0005 && abs(rect.minY) < 0.0005 && abs(rect.width - 1) < 0.0005 && abs(rect.height - 1) < 0.0005
    }

    /// The picture's size as shown, before the crop, for an original of `size` (already upright).
    public func turnedSize(_ size: CGSize) -> CGSize { quarterTurns % 2 == 0 ? size : CGSize(width: size.height, height: size.width) }

    /// The size of the picture sent: the crop of the turned picture, in its pixels.
    public func outputSize(_ size: CGSize) -> CGSize {
        let turned = turnedSize(size)
        return CGSize(width: max(1, (crop.width * turned.width).rounded()), height: max(1, (crop.height * turned.height).rounded()))
    }

    // MARK: Turning and flipping

    /// A quarter turn to the left of the picture as shown; the crop turns with it.
    public func rotatedLeft() -> MediaEdit {
        var next = self
        // Flipped, a turn to the left of what is shown is a turn to the right of the original (R·M = M·R⁻¹).
        next.quarterTurns = ((quarterTurns + (mirrored ? 3 : 1)) % 4 + 4) % 4
        // A point (u, v) of the shown picture goes to (v, 1 − u). The straightening turns with the frame and stays.
        next.crop = CGRect(x: crop.minY, y: 1 - crop.maxX, width: crop.height, height: crop.width)
        next.overlay = overlay.rotatedLeft()
        next.adjustments.blur = adjustments.blur.rotatedLeft()
        return next
    }

    /// The picture as shown flipped left to right; the crop keeps its place in it.
    public func mirroredHorizontally() -> MediaEdit {
        var next = self
        next.mirrored.toggle()
        next.crop = CGRect(x: 1 - crop.maxX, y: crop.minY, width: crop.width, height: crop.height)
        // A mirror turns the other way round: M·S(θ) = S(−θ)·M.
        next.straighten = -straighten
        next.overlay = overlay.mirrored()
        next.adjustments.blur = adjustments.blur.mirrored()
        return next
    }

    /// The crop, the turn, the flip and the straightening back to the original; light, drawing, trim and sound stay
    /// (the drawing goes back to the original frame with the turn undone).
    public func resetGeometry() -> MediaEdit {
        var next = self
        while next.quarterTurns != 0 || next.mirrored {
            next = next.mirrored ? next.mirroredHorizontally() : next.rotatedLeft()
        }
        next.crop = MediaEdit.full
        next.straighten = 0
        return next
    }
    /// Everything of the picture back to the original; a video's trim and sound stay.
    public func resetPicture() -> MediaEdit { MediaEdit(trim: trim, muted: muted) }

    /// The straightening, kept within its range.
    public func straightened(_ angle: Double) -> MediaEdit {
        var next = self
        next.straighten = min(MediaEdit.maxStraighten, max(-MediaEdit.maxStraighten, angle))
        return next
    }

    // MARK: Crop

    /// The smallest side of a crop, as a fraction of the picture's side: a sliver is not a photo.
    public static let minimumCropSide: CGFloat = 0.08

    /// `rect` kept inside the picture and not smaller than the minimum.
    public static func clamped(_ rect: CGRect) -> CGRect {
        var r = rect.standardized
        r.size.width = min(1, max(minimumCropSide, r.width))
        r.size.height = min(1, max(minimumCropSide, r.height))
        r.origin.x = min(max(0, r.minX), 1 - r.width)
        r.origin.y = min(max(0, r.minY), 1 - r.height)
        return r
    }

    /// The largest crop of the proportion `ratio` (width / height, in pixels) that fits the picture of `size` as shown,
    /// centred on the current crop's centre as far as the picture allows.
    public func cropped(toRatio ratio: CGFloat, pictureSize size: CGSize) -> MediaEdit {
        let turned = turnedSize(size)
        guard ratio > 0, turned.width > 0, turned.height > 0 else { return self }
        // In fractions, a width w and a height h have pixel proportion (w·W)/(h·H).
        let pictureRatio = turned.width / turned.height
        var width: CGFloat = 1, height: CGFloat = 1
        if ratio > pictureRatio { height = pictureRatio / ratio } else { width = ratio / pictureRatio }
        let centre = CGPoint(x: crop.midX, y: crop.midY)
        var next = self
        next.crop = MediaEdit.clamped(CGRect(x: centre.x - width / 2, y: centre.y - height / 2, width: width, height: height))
        // A ratio below the minimum side keeps its proportion at the cost of the minimum.
        if width < MediaEdit.minimumCropSide || height < MediaEdit.minimumCropSide {
            next.crop = CGRect(x: max(0, min(centre.x - width / 2, 1 - width)), y: max(0, min(centre.y - height / 2, 1 - height)), width: width, height: height)
        }
        return next
    }

    /// The crop in pixels of the turned picture of `size`, whole pixels inside it.
    public func cropPixels(_ size: CGSize) -> CGRect {
        let turned = turnedSize(size)
        let rect = CGRect(x: crop.minX * turned.width, y: crop.minY * turned.height, width: crop.width * turned.width, height: crop.height * turned.height).integral
        return rect.intersection(CGRect(origin: .zero, size: turned))
    }

    /// The transform that draws the upright original of `size` as shown (turned, then flipped) into a context of
    /// `turnedSize(size)` with its origin at the bottom left, as Core Graphics draws.
    public func drawingTransform(_ size: CGSize) -> CGAffineTransform {
        let turned = turnedSize(size)
        // A quarter turn to the left on screen is a positive angle in Core Graphics' upward y.
        let angle = CGFloat(quarterTurns) * .pi / 2
        var t = CGAffineTransform(rotationAngle: angle)
        t = CGAffineTransform(a: t.a.rounded(), b: t.b.rounded(), c: t.c.rounded(), d: t.d.rounded(), tx: 0, ty: 0)
        let box = CGRect(origin: .zero, size: size).applying(t)
        t = t.concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))
        if mirrored { t = t.concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: turned.width, ty: 0)) }
        return t
    }

    // MARK: Trim

    /// The shortest video a trim keeps, as Signal's editor.
    public static let minimumTrim: Double = 1

    /// A trim of a video of `duration`, kept inside it and not shorter than the minimum; nil when it keeps it all.
    public static func clampedTrim(_ range: ClosedRange<Double>, duration: Double) -> ClosedRange<Double>? {
        guard duration > 0 else { return nil }
        let shortest = min(minimumTrim, duration)
        var start = min(max(0, range.lowerBound), duration - shortest)
        var end = min(duration, max(range.upperBound, start + shortest))
        if end - start < shortest { start = max(0, end - shortest); end = start + shortest }
        if start < 0.05 && end > duration - 0.05 { return nil }
        return start...end
    }

    /// How long the video sent is.
    public func duration(of original: Double) -> Double {
        guard let trim else { return original }
        return max(0, min(trim.upperBound, original) - max(0, trim.lowerBound))
    }

    /// About how many bytes a video of `bytes` and `duration` becomes once trimmed (the bitrate kept).
    public func estimatedBytes(_ bytes: Int64, duration: Double) -> Int64 {
        guard trim != nil, duration > 0 else { return bytes }
        return Int64((Double(bytes) * self.duration(of: duration) / duration).rounded(.up))
    }
}

/// The edits of one item with their history, for «Отменить» and «Повторить».
public struct MediaEditHistory: Equatable, Sendable {
    public private(set) var current: MediaEdit
    private var undone: [MediaEdit] = []
    private var done: [MediaEdit] = []

    public init(_ edit: MediaEdit = .identity) { current = edit }

    public var canUndo: Bool { !done.isEmpty }
    public var canRedo: Bool { !undone.isEmpty }

    /// A new state; a repeat of the current one is no step.
    public mutating func apply(_ edit: MediaEdit) {
        guard edit != current else { return }
        done.append(current)
        current = edit
        undone.removeAll()
    }
    public mutating func undo() {
        guard let last = done.popLast() else { return }
        undone.append(current)
        current = last
    }
    public mutating func redo() {
        guard let next = undone.popLast() else { return }
        done.append(current)
        current = next
    }
}

/// The proportions the crop offers.
public enum CropRatio: Equatable, Sendable, CaseIterable {
    case free, original, square, fourThree, threeFour, sixteenNine, nineSixteen

    /// width / height in pixels; nil for a free crop. `original` is the picture's own as shown.
    public func value(pictureSize: CGSize) -> CGFloat? {
        switch self {
        case .free: return nil
        case .original: return pictureSize.height > 0 ? pictureSize.width / pictureSize.height : nil
        case .square: return 1
        case .fourThree: return 4.0 / 3
        case .threeFour: return 3.0 / 4
        case .sixteenNine: return 16.0 / 9
        case .nineSixteen: return 9.0 / 16
        }
    }
}
