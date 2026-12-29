import Foundation

struct ProfileCropGeometry: Equatable {
    let dx, dy, shownWidth, shownHeight: Double
    let x, y, side: Double
    init(width: Double, height: Double, viewport: Double, zoom: Double, x: Double, y: Double) {
        let scale = viewport / min(width, height) * max(1, min(4, zoom))
        shownWidth = width * scale; shownHeight = height * scale
        dx = max(-(shownWidth - viewport) / 2, min((shownWidth - viewport) / 2, x))
        dy = max(-(shownHeight - viewport) / 2, min((shownHeight - viewport) / 2, y))
        side = max(1, min(width, height, (viewport / scale).rounded()))
        self.x = max(0, min(width - side, ((shownWidth - viewport) / 2 / scale - dx / scale).rounded()))
        self.y = max(0, min(height - side, ((shownHeight - viewport) / 2 / scale - dy / scale).rounded()))
    }
}

/// How a photo moves under the round avatar window, as in messengers: it always covers the window,
/// and a gesture past a limit meets resistance, so the photo can overshoot a little and spring back.
enum ProfileCropMotion {
    static let zoom = 1.0...4.0
    /// How far the photo's centre may move from the window's centre at `zoom` before the window shows its edge.
    static func limit(width: Double, height: Double, viewport: Double, zoom: Double) -> (x: Double, y: Double) {
        let scale = viewport / min(width, height) * zoom
        return (max(0, (width * scale - viewport) / 2), max(0, (height * scale - viewport) / 2))
    }
    /// Unchanged inside `range`; beyond it only `give` of the excess shows.
    static func elastic(_ value: Double, _ range: ClosedRange<Double>, give: Double) -> Double {
        if value < range.lowerBound { return range.lowerBound - (range.lowerBound - value) * give }
        if value > range.upperBound { return range.upperBound + (value - range.upperBound) * give }
        return value
    }
    static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double { min(range.upperBound, max(range.lowerBound, value)) }
}
