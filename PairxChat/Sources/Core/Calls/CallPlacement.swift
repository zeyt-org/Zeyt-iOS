import Foundation

/// Where a minimized call stands over the app, its capsule and its small picture alike (UI/Calls/CallCenter.swift): in a
/// corner of the room the app leaves it, between the bars at the top and the bar, the composer or the keyboard at the
/// bottom. The corner is what is kept, not a point: the same corner holds as the bars come and go and the screen changes size.
public enum CallPlacement {
    public enum Corner: CaseIterable, Sendable {
        case topLeft, topRight, bottomLeft, bottomRight
        public var isTop: Bool { self == .topLeft || self == .topRight }
        public var isLeft: Bool { self == .topLeft || self == .bottomLeft }
        public init(top: Bool, left: Bool) { self = top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight) }
    }

    /// What the app's own bars take of each edge, the safe area included.
    public struct Edges: Equatable, Sendable {
        public var top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat
        public init(top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0) {
            self.top = top; self.left = left; self.bottom = bottom; self.right = right
        }
    }

    /// From the side of the screen, and from the bar above or below.
    public static let side: CGFloat = 12
    public static let gap: CGFloat = 8
    /// How much larger the small picture's second size is.
    public static let zoom: CGFloat = 1.4

    /// Between the bars, with the margins taken off.
    static func room(_ bounds: CGRect, taken: Edges) -> CGRect {
        let left = bounds.minX + taken.left + side, top = bounds.minY + taken.top + gap
        return CGRect(x: left, y: top, width: max(0, bounds.maxX - taken.right - side - left), height: max(0, bounds.maxY - taken.bottom - gap - top))
    }

    public static func frame(_ size: CGSize, at corner: Corner, in bounds: CGRect, taken: Edges) -> CGRect {
        let room = room(bounds, taken: taken)
        let x = corner.isLeft ? room.minX : max(room.minX, room.maxX - size.width)
        // Too little room (a low window with the keyboard up): it stands clear of what is being written.
        let y = corner.isTop ? min(room.minY, max(bounds.minY, room.maxY - size.height)) : max(bounds.minY, room.maxY - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// The corner a dragged call goes to: the one it was thrown at, by where it would come to rest on its own.
    /// `velocity` in points a second.
    public static func corner(from center: CGPoint, velocity: CGPoint, in bounds: CGRect, taken: Edges) -> Corner {
        let room = room(bounds, taken: taken)
        return Corner(top: center.y + coast(velocity.y) < room.midY, left: center.x + coast(velocity.x) < room.midX)
    }

    /// How far a throw goes with a scroll view's ordinary deceleration (0.998 each millisecond).
    static func coast(_ velocity: CGFloat) -> CGFloat { velocity / 1000 * 0.998 / (1 - 0.998) }

    /// The throw as a spring takes it, in lengths of the way a second; an axis with no way to go has none.
    public static func springVelocity(_ velocity: CGPoint, from: CGPoint, to: CGPoint) -> CGVector {
        let axis = { (speed: CGFloat, way: CGFloat) -> CGFloat in abs(way) < 1 ? 0 : max(-30, min(30, speed / way)) }
        return CGVector(dx: axis(velocity.x, to.x - from.x), dy: axis(velocity.y, to.y - from.y))
    }

    /// The scale of the small picture under a pinch, from the size it had: it gives way a little past either size.
    public static func pinched(_ pinch: CGFloat, large: Bool) -> CGFloat {
        let scale = max(0.01, pinch) * (large ? zoom : 1)
        if scale < 1 { return 1 - (1 - scale) * 0.3 }
        if scale > zoom { return min(zoom + (scale - zoom) * 0.3, zoom * 1.25) }
        return scale
    }

    /// The size a pinch leaves: the nearer one by where the fingers were going. `velocity` is the pinch's, in scale a second.
    public static func large(after scale: CGFloat, velocity: CGFloat) -> Bool { scale + velocity * 0.15 > (1 + zoom) / 2 }

    /// The capsule's name in `width`, cut with «…»; nothing where not even three letters of it stay: the time is what the
    /// capsule keeps.
    public static func name(_ name: String, in width: CGFloat, measure: (String) -> CGFloat) -> String? {
        guard !name.isEmpty else { return nil }
        if measure(name) <= width { return name }
        let letters = Array(name)
        let cut = { (count: Int) -> String in String(letters.prefix(count)).trimmingCharacters(in: .whitespaces) + "…" }
        var fits = 0, fails = letters.count
        while fails - fits > 1 {
            let middle = (fits + fails) / 2
            if measure(cut(middle)) <= width { fits = middle } else { fails = middle }
        }
        return fits >= 3 ? cut(fits) : nil
    }
}
