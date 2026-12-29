import CoreGraphics
import Foundation

/// What is drawn and written over the picture: strokes in the order drawn, then
/// text and stickers above them. Every position is a fraction of the frame (MediaEdit), so the crop keeps them on the
/// picture; sizes are fractions of the frame's shorter side, so a quarter turn keeps their shape.
public struct MediaOverlay: Codable, Equatable, Sendable {
    public var strokes: [MediaStroke] = []
    public var entities: [MediaEntity] = []

    public init(strokes: [MediaStroke] = [], entities: [MediaEntity] = []) { self.strokes = strokes; self.entities = entities }

    /// Nothing is drawn: an eraser alone leaves nothing to show.
    public var isEmpty: Bool { entities.isEmpty && !strokes.contains { $0.tool != .eraser } }

    func rotatedLeft() -> MediaOverlay {
        MediaOverlay(strokes: strokes.map { stroke in
            var copy = stroke; copy.points = stroke.points.map { CGPoint(x: $0.y, y: 1 - $0.x) }; return copy
        }, entities: entities.map { entity in
            var copy = entity; copy.center = CGPoint(x: entity.center.y, y: 1 - entity.center.x); copy.rotation -= .pi / 2; return copy
        })
    }
    func mirrored() -> MediaOverlay {
        MediaOverlay(strokes: strokes.map { stroke in
            var copy = stroke; copy.points = stroke.points.map { CGPoint(x: 1 - $0.x, y: $0.y) }; return copy
        }, entities: entities.map { entity in
            var copy = entity; copy.center = CGPoint(x: 1 - entity.center.x, y: entity.center.y); copy.rotation = -entity.rotation; return copy
        })
    }

    /// The entity with `id` replaced (or removed with nil), the others as they are.
    public func replacing(_ id: UUID, with entity: MediaEntity?) -> MediaOverlay {
        var next = self
        if let index = entities.firstIndex(where: { $0.id == id }) {
            if let entity { next.entities[index] = entity } else { next.entities.remove(at: index) }
        } else if let entity { next.entities.append(entity) }
        return next
    }
}

/// One line drawn with a finger.
public struct MediaStroke: Codable, Equatable, Sendable {
    /// Brushes: a pen, a translucent marker, a glowing neon line, a line ending in an arrow, and the eraser
    /// that wipes what was drawn under it.
    public enum Tool: String, Codable, Sendable, CaseIterable { case pen, marker, neon, arrow, eraser }
    public var tool: Tool
    public var color: MediaColor
    /// The line's width, a fraction of the frame's shorter side.
    public var width: Double
    /// Where the finger went, in fractions of the frame.
    public var points: [CGPoint]

    public init(tool: Tool, color: MediaColor, width: Double, points: [CGPoint] = []) {
        self.tool = tool; self.color = color; self.width = width; self.points = points
    }

    /// Points closer than `spacing` (fraction of the frame) to the last kept one add nothing but weight.
    public static func thinned(_ points: [CGPoint], spacing: Double) -> [CGPoint] {
        guard var last = points.first else { return [] }
        var kept = [last]
        for point in points.dropFirst() where hypot(point.x - last.x, point.y - last.y) >= spacing {
            kept.append(point); last = point
        }
        if let end = points.last, end != kept.last { kept.append(end) }
        return kept
    }

    /// The two short lines of an arrow's head at the stroke's end, pointing the way the finger went over its last part.
    public func arrowHead(frame size: CGSize) -> (CGPoint, CGPoint, CGPoint)? {
        guard tool == .arrow, points.count >= 2, let tip = points.last else { return nil }
        let scale = CGPoint(x: size.width, y: size.height)
        let end = CGPoint(x: tip.x * scale.x, y: tip.y * scale.y)
        let side = Double(min(size.width, size.height))
        // The direction over the last stretch about four line widths long, so a wobble at the end does not turn it.
        let reach = max(width * side * 4, 8)
        var from = end
        for point in points.reversed().dropFirst() {
            from = CGPoint(x: point.x * scale.x, y: point.y * scale.y)
            if hypot(Double(end.x - from.x), Double(end.y - from.y)) >= reach { break }
        }
        let angle = atan2(Double(end.y - from.y), Double(end.x - from.x))
        guard end != from else { return nil }
        let length = max(width * side * 5, 16)
        let left = CGPoint(x: end.x - CGFloat(length * cos(angle - .pi / 6)), y: end.y - CGFloat(length * sin(angle - .pi / 6)))
        let right = CGPoint(x: end.x - CGFloat(length * cos(angle + .pi / 6)), y: end.y - CGFloat(length * sin(angle + .pi / 6)))
        return (left, end, right)
    }
}

/// A text or a sticker laid over the picture, moved, turned and resized with two fingers.
public struct MediaEntity: Codable, Equatable, Sendable, Identifiable {
    public enum Style: String, Codable, Sendable, CaseIterable {
        /// Coloured letters with a soft shadow.
        case plain
        /// Letters on a rounded plate of the colour.
        case filled
        /// White letters outlined in the colour.
        case outlined
    }
    public enum Kind: Codable, Equatable, Sendable {
        case text(String, Style)
        /// An emoji.
        case emoji(String)
        /// One of the app's stickers, by its set and name.
        case sticker(set: String, name: String)
    }

    public var id: UUID
    public var kind: Kind
    public var color: MediaColor
    /// The middle, in fractions of the frame.
    public var center: CGPoint
    /// The text's line height (or a sticker's side), a fraction of the frame's shorter side.
    public var size: Double
    /// Radians, clockwise on screen.
    public var rotation: Double

    public init(id: UUID = UUID(), kind: Kind, color: MediaColor = .white, center: CGPoint = CGPoint(x: 0.5, y: 0.5), size: Double = 0.09, rotation: Double = 0) {
        self.id = id; self.kind = kind; self.color = color; self.center = center; self.size = size; self.rotation = rotation
    }

    /// Smallest and largest sizes a pinch reaches.
    public static let sizes: ClosedRange<Double> = 0.03...0.6

    public var text: String? { if case .text(let text, _) = kind { return text } else { return nil } }
}
