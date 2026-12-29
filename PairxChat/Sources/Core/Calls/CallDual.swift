import Foundation

// Both cameras at once in a call («Две камеры»): the pictures of the two are made into one on the sending phone,
// which goes out by the camera's only track. Here is what does not need a camera: which picture is where at a moment, and when
// the phone is too hot for it. The cameras and the pixels are in `Sources/UI/Calls` (CallDualCamera, CallDualPicture).

public enum CallCameraSide: String, Equatable, Sendable {
    case front, rear
    public var other: CallCameraSide { self == .front ? .rear : .front }
}

/// Why two cameras became one without being asked; the call itself goes on.
public enum CallDualProblem: Equatable, Sendable {
    /// The phone is too hot to run both.
    case hot
    /// The second camera did not start, or stopped.
    case unavailable
    public var text: String { self == .hot ? Strings.Calls.dualHot : Strings.Calls.dualUnavailable }
}

/// Where the small picture stands in the big one, in points of the upright picture from its top left.
public enum CallDualLayout {
    /// The small picture of a picture of this size. The other side rarely sees a picture whole: a tall phone cuts about a tenth off
    /// each side of a 9:16 one, a square tile of a video chat all but its middle, and the call's buttons lie over the bottom.
    /// So it stands in from the left edge and ends above them, inside what all of these leave.
    public static func small(in size: CGSize) -> CGRect {
        let short = min(size.width, size.height)
        let tile = CGSize(width: short * 0.28, height: short * 0.28 * 4 / 3)
        return CGRect(x: size.width * 0.13, y: size.height * 0.77 - tile.height, width: tile.width, height: tile.height)
    }
    /// The small picture on its way to the whole (`growth` 1) and back.
    public static func small(in size: CGSize, growth: Double) -> CGRect {
        let from = small(in: size), t = CGFloat(min(max(growth, 0), 1))
        return CGRect(x: from.minX * (1 - t), y: from.minY * (1 - t),
                      width: from.width + (size.width - from.width) * t, height: from.height + (size.height - from.height) * t)
    }
    public static func radius(in size: CGSize, growth: Double) -> CGFloat {
        min(size.width, size.height) * 0.045 * CGFloat(1 - min(max(growth, 0), 1))
    }
    /// The middle of a picture of `size` with the proportions of `shape`: what fills `shape` with nothing stretched.
    public static func crop(_ size: CGSize, to shape: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0, shape.width > 0, shape.height > 0 else { return .zero }
        let scale = min(size.width / shape.width, size.height / shape.height)
        let width = shape.width * scale, height = shape.height * scale
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }
    /// A place in the upright picture, in the camera's own buffer, which is shown turned clockwise by `rotation` degrees.
    /// `buffer` is the buffer's size.
    public static func inBuffer(_ rect: CGRect, buffer: CGSize, rotation: Int) -> CGRect {
        switch rotation {
        case 90: return CGRect(x: rect.minY, y: buffer.height - rect.maxX, width: rect.height, height: rect.width)
        case 180: return CGRect(x: buffer.width - rect.maxX, y: buffer.height - rect.maxY, width: rect.width, height: rect.height)
        case 270: return CGRect(x: buffer.width - rect.maxY, y: rect.minX, width: rect.height, height: rect.width)
        default: return rect
        }
    }
}

/// What the picture shows from moment to moment: one camera, the two, and the way between them. `own` is the camera the call
/// already sends; the other one comes and goes beside it.
public struct CallDualStage: Equatable, Sendable {
    public enum Pose: Equatable, Sendable { case single, dual(large: CallCameraSide) }
    public struct Scene: Equatable, Sendable {
        public var large: CallCameraSide
        /// The camera over the large one, if any: at its place (`growth` 0), or grown up to the whole picture (1).
        public var small: CallCameraSide?
        public var growth: Double
        public var opacity: Double
        public init(large: CallCameraSide, small: CallCameraSide? = nil, growth: Double = 0, opacity: Double = 1) {
            self.large = large; self.small = small; self.growth = growth; self.opacity = opacity
        }
    }
    public static let grow = 0.35, appear = 0.2

    public let own: CallCameraSide
    /// What was asked for last. One change is played to its end before the next begins.
    public var wanted = Pose.single
    private var shown = Pose.single
    private var target = Pose.single
    private var start: Double?

    public init(own: CallCameraSide) { self.own = own }

    /// One camera, with nothing on its way: the second may be stopped.
    public var alone: Bool { shown == .single && start == nil && wanted == .single }

    /// The picture at `now`, in seconds. `ready`: the other camera gives frames; without them the call's own camera is shown whole,
    /// never a stopped picture.
    public mutating func scene(at now: Double, ready: Bool) -> Scene {
        if let begun = start, now - begun >= Self.length(from: shown, to: target) { shown = target; start = nil }
        if start == nil, wanted != shown {
            if ready { target = wanted; start = now } else if wanted == .single { shown = .single }
        }
        guard ready else { return Scene(large: own) }
        guard let start else { return rest(shown) }
        return move(now - start)
    }

    private func rest(_ pose: Pose) -> Scene {
        guard case .dual(let large) = pose else { return Scene(large: own) }
        return Scene(large: large, small: large.other)
    }

    private static func length(from: Pose, to: Pose) -> Double {
        if case .dual = from, case .dual = to { return grow + appear }
        // Never longer than either move: the shorter one stands still for the rest.
        return grow
    }

    private func move(_ time: Double) -> Scene {
        let grown = Self.ease(time / Self.grow), seen = min(max(time / Self.appear, 0), 1)
        switch (shown, target) {
        case (.single, .dual(let large)):
            // The camera shown so far moves into the corner and uncovers the other, or the other appears in the corner.
            return large == own ? Scene(large: own, small: own.other, opacity: seen) : Scene(large: large, small: own, growth: 1 - grown)
        case (.dual(let large), .single):
            return large == own ? Scene(large: own, small: own.other, opacity: 1 - seen) : Scene(large: large, small: own, growth: grown)
        case (.dual(let large), .dual):
            // The small one grows over the large, which then takes the place in the corner.
            if time < Self.grow { return Scene(large: large, small: large.other, growth: grown) }
            return Scene(large: large.other, small: large, opacity: min((time - Self.grow) / Self.appear, 1))
        case (.single, .single): return Scene(large: own)
        }
    }

    private static func ease(_ value: Double) -> Double {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// What the heat of the phone leaves of two cameras: all, fewer frames a second, or one camera.
public enum CallDualHeat: Int, Comparable, Sendable {
    case none, slower, stop
    public static func < (a: CallDualHeat, b: CallDualHeat) -> Bool { a.rawValue < b.rawValue }

    public init(_ thermal: ProcessInfo.ThermalState) {
        switch thermal {
        case .nominal, .fair: self = .none
        case .serious: self = .slower
        case .critical: self = .stop
        @unknown default: self = .slower
        }
    }
    public var framesPerSecond: Int32 { self == .none ? 30 : 20 }
}
