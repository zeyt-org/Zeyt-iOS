import Foundation

/// The photos of one conversation in paging order (oldest first) and the one on screen.
struct PhotoGallery: Equatable {
    private(set) var ids: [String]
    private(set) var current: String

    init?(ids: [String], current: String) {
        guard ids.contains(current) else { return nil }
        self.ids = ids; self.current = current
    }

    var index: Int { ids.firstIndex(of: current) ?? 0 }
    var count: Int { ids.count }
    /// Gallery title; a single photo has none.
    var title: String { count > 1 ? Strings.Photo.index(index + 1, count) : "" }

    mutating func select(_ id: String) { if ids.contains(id) { current = id } }

    /// A refreshed list keeps the photo on screen. When that photo is gone the nearest
    /// surviving neighbour takes over, the newer one first. False when nothing is left.
    mutating func update(ids next: [String]) -> Bool {
        if next.contains(current) { ids = next; return true }
        let position = index, survivors = Set(next)
        guard let replacement = ids[(position + 1)...].first(where: survivors.contains)
                ?? ids[..<position].last(where: survivors.contains) else { return false }
        ids = next; current = replacement
        return true
    }
}

/// Numbers of the full-screen photo viewer; the gestures follow Telegram's gallery.
enum PhotoViewerGeometry {
    /// Blank strip on each side of a page, so neighbours are twice this apart.
    static let pageGap: CGFloat = 20

    /// Where a photo sits when it fits the screen; an unknown size takes the whole page.
    static func fitted(_ content: CGSize, in bounds: CGSize) -> CGRect {
        let origin = CGPoint(x: 0, y: 0)
        guard content.width > 0, content.height > 0, bounds.width > 0, bounds.height > 0 else { return CGRect(origin: origin, size: bounds) }
        let scale: CGFloat = min(bounds.width / content.width, bounds.height / content.height)
        let width: CGFloat = content.width * scale, height: CGFloat = content.height * scale
        let x: CGFloat = (bounds.width - width) / 2, y: CGFloat = (bounds.height - height) / 2
        return CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: width, height: height))
    }

    /// Scale, relative to the fitted photo, at which it covers the screen.
    static func fillZoom(content: CGSize, bounds: CGSize) -> CGFloat {
        let fit = fitted(content, in: bounds).size
        guard fit.width > 0, fit.height > 0 else { return 1 }
        let horizontal: CGFloat = bounds.width / fit.width, vertical: CGFloat = bounds.height / fit.height
        return max(horizontal, vertical)
    }
    /// A pinch may go past filling the screen, to at least four times the fitted size.
    static func maximumZoom(content: CGSize, bounds: CGSize) -> CGFloat { max(4, fillZoom(content: content, bounds: bounds)) }
    /// A double tap fills the screen, and magnifies at least twice so a photo of the screen's shape still reacts.
    static func doubleTapZoom(content: CGSize, bounds: CGSize) -> CGFloat { max(2, fillZoom(content: content, bounds: bounds)) }

    /// The part of the fitted photo shown after zooming to `scale` around `point`.
    static func zoomRect(around point: CGPoint, scale: CGFloat, bounds: CGSize) -> CGRect {
        let factor: CGFloat = max(1, scale)
        let width: CGFloat = bounds.width / factor, height: CGFloat = bounds.height / factor
        let x: CGFloat = point.x - width / 2, y: CGFloat = point.y - height / 2
        return CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: width, height: height))
    }

    /// As in the system's Photos, a photo pulled away gets smaller under the finger (0.825 after 200 pt) and never less
    /// than `smallest` of itself, however far it goes.
    static let smallest: CGFloat = 0.65
    static func dragScale(_ drag: CGFloat) -> CGFloat { 1 - (1 - smallest) * abs(drag) / (abs(drag) + 200) }
    /// The black behind the photo thins out as it shrinks: half gone after 200 pt of a drag.
    static func backdropAlpha(scale: CGFloat) -> CGFloat { min(1, max(0, 1 - (1 - scale) / (1 - smallest))) }
    /// The controls leave first, within 50 pt of a drag.
    static func chromeAlpha(scale: CGFloat) -> CGFloat { min(1, max(0, 1 - (1 - scale) / (1 - dragScale(50)))) }

    /// Where the page moves for the point `grip` (from its middle) to stay under the finger that went `moved`, the page
    /// having shrunk to `scale` of what it was.
    static func follow(moved: CGPoint, grip: CGPoint, scale: CGFloat) -> CGPoint {
        CGPoint(x: moved.x + grip.x * (1 - scale), y: moved.y + grip.y * (1 - scale))
    }
    /// A pinch closes the viewer when it has brought the photo well under its size, or is quickly on the way there.
    static func dismisses(pinch scale: CGFloat, velocity: CGFloat) -> Bool { scale < 1 && scale + velocity * 0.1 < 0.8 }

    /// A release closes the viewer after a real drag or a flick along it, by where the photo would get to on its own in a
    /// tenth of a second; a flick back cancels.
    static func dismisses(drag: CGFloat, velocity: CGFloat) -> Bool {
        let reached = drag + velocity * 0.1
        return abs(reached) > 80 && (drag == 0 || (drag > 0) == (reached > 0))
    }
}
