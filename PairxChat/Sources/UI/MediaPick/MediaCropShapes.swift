import UIKit

extension CropRatio {
    /// The same proportion on a picture turned a quarter.
    var turned: CropRatio {
        switch self {
        case .fourThree: return .threeFour
        case .threeFour: return .fourThree
        case .sixteenNine: return .nineSixteen
        case .nineSixteen: return .sixteenNine
        default: return self
        }
    }
}

/// What a finger took hold of: a corner, an edge or the whole frame.
struct CropHandle: Equatable {
    var left = false, right = false, top = false, bottom = false
    var move: Bool { !left && !right && !top && !bottom }

    static func at(_ point: CGPoint, frame: CGRect) -> CropHandle? {
        let reach: CGFloat = 28
        guard frame.insetBy(dx: -reach, dy: -reach).contains(point) else { return nil }
        var handle = CropHandle()
        handle.left = abs(point.x - frame.minX) < reach
        handle.right = !handle.left && abs(point.x - frame.maxX) < reach
        handle.top = abs(point.y - frame.minY) < reach
        handle.bottom = !handle.top && abs(point.y - frame.maxY) < reach
        // Outside the frame only its edges answer.
        if handle.move && !frame.contains(point) { return nil }
        return handle
    }

    /// `start` dragged by `delta` (fractions of the picture), within the picture; `ratio` keeps width / height in fractions.
    func apply(_ delta: CGPoint, to start: CGRect, ratio: CGFloat?) -> CGRect {
        let minSide = MediaEdit.minimumCropSide
        if move {
            return CGRect(x: min(max(0, start.minX + delta.x), 1 - start.width), y: min(max(0, start.minY + delta.y), 1 - start.height),
                          width: start.width, height: start.height)
        }
        var minX = start.minX, maxX = start.maxX, minY = start.minY, maxY = start.maxY
        if left { minX = min(max(0, minX + delta.x), maxX - minSide) }
        if right { maxX = max(min(1, maxX + delta.x), minX + minSide) }
        if top { minY = min(max(0, minY + delta.y), maxY - minSide) }
        if bottom { maxY = max(min(1, maxY + delta.y), minY + minSide) }
        guard let ratio, ratio > 0 else { return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY) }
        let horizontal = left || right, vertical = top || bottom
        if horizontal && vertical {
            // A corner: the opposite corner stays; the side that moved more leads, the other follows the proportion.
            let anchorX = left ? start.maxX : start.minX, anchorY = top ? start.maxY : start.minY
            let roomX = left ? anchorX : 1 - anchorX, roomY = top ? anchorY : 1 - anchorY
            var width = maxX - minX, height = maxY - minY
            if width / ratio > height { height = width / ratio } else { width = height * ratio }
            if width > roomX { width = roomX; height = width / ratio }
            if height > roomY { height = roomY; width = height * ratio }
            return CGRect(x: left ? anchorX - width : anchorX, y: top ? anchorY - height : anchorY, width: width, height: height)
        }
        if horizontal {
            // A side edge: the height follows, around the frame's middle.
            var width = maxX - minX, height = width / ratio
            let mid = start.midY, room = 2 * min(mid, 1 - mid)
            if height > room { height = room; width = height * ratio }
            let x = left ? start.maxX - width : start.minX
            return CGRect(x: x, y: mid - height / 2, width: width, height: height)
        }
        var height = maxY - minY, width = height * ratio
        let mid = start.midX, room = 2 * min(mid, 1 - mid)
        if width > room { width = room; height = width / ratio }
        let y = top ? start.maxY - height : start.minY
        return CGRect(x: mid - width / 2, y: y, width: width, height: height)
    }
}

/// The dimmed picture around the crop, its frame, corners and, while it is dragged, the thirds.
final class CropOverlayView: UIView {
    var picture: CGRect = .zero { didSet { setNeedsDisplay() } }
    var crop: CGRect = MediaEdit.full { didSet { setNeedsDisplay() } }
    var showsGrid = false { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        isUserInteractionEnabled = false
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), picture.width > 0 else { return }
        let frame = CGRect(x: picture.minX + crop.minX * picture.width, y: picture.minY + crop.minY * picture.height,
                           width: crop.width * picture.width, height: crop.height * picture.height)
        context.setFillColor(UIColor.black.withAlphaComponent(0.6).cgColor)
        let dim = UIBezierPath(rect: picture.insetBy(dx: -1, dy: -1))
        dim.append(UIBezierPath(rect: frame))
        dim.usesEvenOddFillRule = true
        dim.fill()
        context.setStrokeColor(UIColor.white.withAlphaComponent(0.9).cgColor)
        context.setLineWidth(1)
        context.stroke(frame.insetBy(dx: 0.5, dy: 0.5))
        if showsGrid {
            context.setStrokeColor(UIColor.white.withAlphaComponent(0.5).cgColor)
            for third in [1.0 / 3, 2.0 / 3] {
                context.move(to: CGPoint(x: frame.minX + frame.width * third, y: frame.minY)); context.addLine(to: CGPoint(x: frame.minX + frame.width * third, y: frame.maxY))
                context.move(to: CGPoint(x: frame.minX, y: frame.minY + frame.height * third)); context.addLine(to: CGPoint(x: frame.maxX, y: frame.minY + frame.height * third))
            }
            context.strokePath()
        }
        // The corners, thick and outside the frame, as the Photos app draws them.
        let length: CGFloat = 20, width: CGFloat = 3
        context.setStrokeColor(UIColor.white.cgColor)
        context.setLineWidth(width)
        context.setLineCap(.square)
        let out = frame.insetBy(dx: -width / 2, dy: -width / 2)
        for (corner, dx, dy) in [(CGPoint(x: out.minX, y: out.minY), 1.0, 1.0), (CGPoint(x: out.maxX, y: out.minY), -1.0, 1.0),
                                 (CGPoint(x: out.minX, y: out.maxY), 1.0, -1.0), (CGPoint(x: out.maxX, y: out.maxY), -1.0, -1.0)] {
            context.move(to: CGPoint(x: corner.x + dx * length, y: corner.y)); context.addLine(to: corner); context.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * length))
        }
        context.strokePath()
    }
}
