import CoreGraphics
import Foundation

/// A colour of the editor: components 0…1 in sRGB.
public struct MediaColor: Codable, Equatable, Sendable, Hashable {
    public var r: Double, g: Double, b: Double, a: Double
    public init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    public static let white = MediaColor(r: 1, g: 1, b: 1)
    public static let black = MediaColor(r: 0, g: 0, b: 0)
    /// The drawing's and the text's colours, in Telegram's order: white, black, then the rainbow.
    public static let palette: [MediaColor] = [
        .white, .black,
        MediaColor(r: 1, g: 0.23, b: 0.19), MediaColor(r: 1, g: 0.58, b: 0), MediaColor(r: 1, g: 0.8, b: 0),
        MediaColor(r: 0.2, g: 0.78, b: 0.35), MediaColor(r: 0.19, g: 0.68, b: 0.96), MediaColor(r: 0.0, g: 0.48, b: 1),
        MediaColor(r: 0.69, g: 0.32, b: 0.87), MediaColor(r: 1, g: 0.18, b: 0.55),
    ]
    /// Whether white text reads on it (the filled text style picks its ink by this).
    public var isLight: Bool { 0.299 * r + 0.587 * g + 0.114 * b > 0.6 }
}

/// Light and colour: each value 0 leaves the picture as it is. Two-sided values run −1…1,
/// one-sided 0…1 (MediaAdjustments.Key.range).
public struct MediaAdjustments: Codable, Equatable, Sendable {
    public var enhance = 0.0
    public var exposure = 0.0
    public var brightness = 0.0
    public var contrast = 0.0
    public var saturation = 0.0
    public var warmth = 0.0
    public var fade = 0.0
    public var highlights = 0.0
    public var shadows = 0.0
    public var vignette = 0.0
    public var grain = 0.0
    public var sharpen = 0.0
    /// A colour laid over the dark and the light parts, with its strength 0…1 in `a`.
    public var shadowsTint: MediaColor?
    public var highlightsTint: MediaColor?
    /// The tone curve: brightness out at brightness in 0, ¼, ½, ¾ and 1.
    public var curve: [Double] = MediaAdjustments.straightCurve
    public var blur = MediaBlur()

    public static let straightCurve: [Double] = [0, 0.25, 0.5, 0.75, 1]

    public init() {}

    /// The tools of the panel, in Telegram's order.
    public enum Key: String, CaseIterable, Sendable {
        case enhance, exposure, brightness, contrast, saturation, warmth, fade, highlights, shadows, vignette, grain, sharpen

        /// Two-sided tools run −1…1 around the original; the others add from 0 to 1.
        public var twoSided: Bool {
            switch self {
            case .enhance, .fade, .vignette, .grain, .sharpen: return false
            default: return true
            }
        }
        public var keyPath: WritableKeyPath<MediaAdjustments, Double> {
            switch self {
            case .enhance: return \.enhance
            case .exposure: return \.exposure
            case .brightness: return \.brightness
            case .contrast: return \.contrast
            case .saturation: return \.saturation
            case .warmth: return \.warmth
            case .fade: return \.fade
            case .highlights: return \.highlights
            case .shadows: return \.shadows
            case .vignette: return \.vignette
            case .grain: return \.grain
            case .sharpen: return \.sharpen
            }
        }
    }

    public subscript(key: Key) -> Double {
        get { self[keyPath: key.keyPath] }
        set { self[keyPath: key.keyPath] = min(1, max(key.twoSided ? -1 : 0, newValue)) }
    }

    public var curveIsStraight: Bool { zip(curve, MediaAdjustments.straightCurve).allSatisfy { abs($0 - $1) < 0.001 } }

    public var isIdentity: Bool {
        Key.allCases.allSatisfy { abs(self[$0]) < 0.001 } && (shadowsTint?.a ?? 0) < 0.001 && (highlightsTint?.a ?? 0) < 0.001
            && curveIsStraight && blur.mode == .off
    }

    /// The curve the picture is drawn with: the tone curve with the light and the dark parts lifted or lowered, each
    /// output kept rising and within 0…1.
    public var effectiveCurve: [Double] {
        var points = curve.count == 5 ? curve : MediaAdjustments.straightCurve
        points[1] += shadows * 0.12
        points[3] += highlights * 0.12
        var last = 0.0
        for index in points.indices {
            points[index] = min(1, max(index == 0 ? 0 : last, points[index]))
            last = points[index]
        }
        return points
    }
}

/// «Размытие»: the picture blurred except a circle (radial) or a band (linear) that stays sharp.
public struct MediaBlur: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable { case off, radial, linear }
    public var mode: Mode = .off
    /// The sharp part's middle, in fractions of the frame.
    public var center = CGPoint(x: 0.5, y: 0.5)
    /// The sharp part's radius (radial) or half height (linear), in fractions of the frame's shorter side.
    public var size: Double = 0.24
    /// The band's turn, radians clockwise on screen (linear only).
    public var angle: Double = 0
    /// How strong the blur around is, 0…1.
    public var strength: Double = 0.6

    public init() {}

    func rotatedLeft() -> MediaBlur {
        var next = self
        next.center = CGPoint(x: center.y, y: 1 - center.x)
        next.angle = angle - .pi / 2
        return next
    }
    func mirrored() -> MediaBlur {
        var next = self
        next.center = CGPoint(x: 1 - center.x, y: center.y)
        next.angle = -angle
        return next
    }
}
