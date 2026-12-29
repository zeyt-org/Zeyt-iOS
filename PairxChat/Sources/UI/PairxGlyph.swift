import SwiftUI
import UIKit

/// Pairx's own marks, drawn from the owner's SVGs in place of system symbols, and the reader of SVG path
/// data they are kept in. A mark is a template image filling its viewBox, so it takes the colour of its place as a
/// symbol does (the owner's «currentColor» variant).
///
/// Where a screen names its icons by symbol name, the name of a mark («pairx.apps», «pairx.friends», «pairx.groups», «pairx.communities») stands in for one:
/// `uiImage(_:pointSize:)` and `image(_:size:)` return the mark for such a name and the system symbol otherwise.
enum PairxGlyph {
    /// «Приложения»: three stacked layers.
    static let apps = Mark(viewBox: 24, paths: [
        "M11.1 2.3a2 2 0 0 1 1.8 0l8 4a1.2 1.2 0 0 1 0 2.1l-8 4a2 2 0 0 1-1.8 0l-8-4a1.2 1.2 0 0 1 0-2.1l8-4z",
        "M3.1 12.1a1 1 0 0 1 1.3-.4L12 15.5l7.6-3.8a1 1 0 0 1 1.3 1.4 1.2 1.2 0 0 1-.5.4l-7.5 3.8a2 2 0 0 1-1.8 0l-7.5-3.8a1 1 0 0 1-.5-1.4z",
        "M3.1 16.6a1 1 0 0 1 1.3-.4L12 20l7.6-3.8a1 1 0 0 1 1.3 1.4 1.2 1.2 0 0 1-.5.4l-7.5 3.8a2 2 0 0 1-1.8 0l-7.5-3.8a1 1 0 0 1-.5-1.4z",
    ])
    /// «Группа» and a chat's members: a person in front, two half hidden behind on either side.
    static let groups = Mark(viewBox: 24, paths: [
        // The SVG's <circle cx="12" cy="12" r="3.6"/> for the head in front.
        "M8.4 7a3.6 3.6 0 1 0 7.2 0a3.6 3.6 0 1 0-7.2 0z",
        "M6 17.5C6 14.5 8.7 12.2 12 12.2C15.3 12.2 18 14.5 18 17.5C18 18.9 16.9 20 15.5 20H8.5C7.1 20 6 18.9 6 17.5Z",
        "M6.8 5.2A2.8 2.8 0 1 0 6.8 10.2A5 5 0 0 1 6.8 5.2Z",
        "M5.4 12.4C2.9 12.8 1 14.5 1 17C1 18.1 1.9 19 3 19H4.6C4.2 18.4 4 17.7 4 17C4 15.1 4.7 13.5 6 12.4C5.8 12.4 5.6 12.4 5.4 12.4Z",
        "M17.2 5.2A2.8 2.8 0 1 1 17.2 10.2A5 5 0 0 0 17.2 5.2Z",
        "M18.6 12.4C21.1 12.8 23 14.5 23 17C23 18.1 22.1 19 21 19H19.4C19.8 18.4 20 17.7 20 17C20 15.1 19.3 13.5 18 12.4C18.2 12.4 18.4 12.4 18.6 12.4Z",
    ])
    /// «Сообщество»: three people as nodes joined in a ring.
    static let communities = Mark(viewBox: 24, paths: [
        // The SVG's three circles (r = 3.2) at (12, 5), (5.5, 16) and (18.5, 16).
        "M8.8 5a3.2 3.2 0 1 0 6.4 0a3.2 3.2 0 1 0-6.4 0z",
        "M2.3 16a3.2 3.2 0 1 0 6.4 0a3.2 3.2 0 1 0-6.4 0z",
        "M15.3 16a3.2 3.2 0 1 0 6.4 0a3.2 3.2 0 1 0-6.4 0z",
        "M7.3 7.2C5.8 8.6 4.9 10.4 4.7 12.4C4.6 13 5.1 13.6 5.7 13.6C6.3 13.7 6.8 13.2 6.9 12.6C7 11.2 7.7 9.8 8.8 8.8C9.2 8.4 9.3 7.7 8.9 7.3C8.5 6.8 7.8 6.8 7.3 7.2Z",
        "M16.7 7.2C18.2 8.6 19.1 10.4 19.3 12.4C19.4 13 18.9 13.6 18.3 13.6C17.7 13.7 17.2 13.2 17.1 12.6C17 11.2 16.3 9.8 15.2 8.8C14.8 8.4 14.7 7.7 15.1 7.3C15.5 6.8 16.2 6.8 16.7 7.2Z",
        "M9.5 18.8C11.1 19.5 12.9 19.5 14.5 18.8C15.1 18.6 15.3 17.9 15.1 17.4C14.8 16.8 14.2 16.6 13.6 16.8C12.6 17.3 11.4 17.3 10.4 16.8C9.8 16.6 9.2 16.8 8.9 17.4C8.7 17.9 8.9 18.6 9.5 18.8Z",
    ])
    /// «Истории»: a dot in a ring whose arc breaks into dashes, as a story's ring fills.
    static let stories = Mark(viewBox: 24, paths: [
        // The SVG's <circle cx="12" cy="12" r="5.5"/>.
        "M6.5 12a5.5 5.5 0 1 0 11 0a5.5 5.5 0 1 0-11 0z",
    ], strokes: [
        "M12 2.2A9.8 9.8 0 0 1 21.8 12 9.8 9.8 0 0 1 12 21.8",
        "M8.8 21.3a9.8 9.8 0 0 1-5.6-4.5",
        "M2.5 13.5a9.8 9.8 0 0 1 .7-6.3",
        "M5.4 4.5a9.8 9.8 0 0 1 3.4-1.8",
    ], strokeWidth: 2.4)

    /// «Стикеры»: a smiling face whose corner peels off. Its eyes and mouth are holes in the
    /// face (fill-rule evenodd).
    static let stickers = Mark(viewBox: 24, paths: [
        "M 12.0 2.0 C 17.5 2.0 22.0 6.5 22.0 12.0 C 22.0 12.4 22.0 12.7 21.9 13.0 H 16.5 C 14.6 13.0 13.0 14.6 13.0 16.5 V 21.9 C 12.7 22.0 12.4 22.0 12.0 22.0 C 6.5 22.0 2.0 17.5 2.0 12.0 C 2.0 6.5 6.5 2.0 12.0 2.0 Z M 8.8 7.8 A 1.4 1.4 0 1 0 8.8 10.6 A 1.4 1.4 0 1 0 8.8 7.8 Z M 15.2 7.8 A 1.4 1.4 0 1 0 15.2 10.6 A 1.4 1.4 0 1 0 15.2 7.8 Z M 7.9 12.5 C 7.4 12.8 7.2 13.4 7.5 13.9 C 8.4 15.3 10.0 16.2 11.8 16.2 C 12.3 16.2 12.8 15.8 12.8 15.2 C 12.8 14.6 12.3 14.2 11.8 14.2 C 10.7 14.2 9.7 13.7 9.2 12.8 C 8.9 12.3 8.3 12.2 7.9 12.5 Z",
        "M 21.5 15.0 C 20.5 18.2 18.2 20.5 15.0 21.5 V 16.8 C 15.0 15.8 15.8 15.0 16.8 15.0 H 21.5 Z",
    ], evenOdd: true)

    /// «Просмотры»: an eye whose pupil has a glint; the iris is a hole in the eye.
    static let views = Mark(viewBox: 24, paths: [
        "M 12.0 5.0 C 17.2 5.0 21.3 8.2 22.7 11.4 C 22.9 11.8 22.9 12.2 22.7 12.6 C 21.3 15.8 17.2 19.0 12.0 19.0 C 6.8 19.0 2.7 15.8 1.3 12.6 C 1.1 12.2 1.1 11.8 1.3 11.4 C 2.7 8.2 6.8 5.0 12.0 5.0 Z M 12.0 7.5 A 4.5 4.5 0 1 0 12.0 16.5 A 4.5 4.5 0 1 0 12.0 7.5 Z",
        "M 12.0 9.2 C 12.4 9.2 12.8 9.3 13.1 9.5 C 12.6 9.8 12.3 10.3 12.3 10.9 C 12.3 11.8 13.0 12.5 13.9 12.5 C 14.2 12.5 14.5 12.4 14.7 12.2 C 14.6 13.7 13.4 14.8 12.0 14.8 C 10.5 14.8 9.2 13.5 9.2 12.0 C 9.2 10.5 10.5 9.2 12.0 9.2 Z",
    ], evenOdd: true)

    /// «Расшифровка» of a voice message: four bars of a voice and the spark that reads them. The button draws it from its Lottie file (`TranscribeMark`); this is the same mark at rest.
    static let transcribe = Mark(viewBox: 24, paths: [
        // The SVG's four <rect>s, 2.4 wide with fully rounded ends.
        "M2.5 10.7a1.2 1.2 0 0 1 2.4 0v3.6a1.2 1.2 0 0 1-2.4 0z",
        "M6.5 6.2a1.2 1.2 0 0 1 2.4 0v12.6a1.2 1.2 0 0 1-2.4 0z",
        "M10.5 8.7a1.2 1.2 0 0 1 2.4 0v7.6a1.2 1.2 0 0 1-2.4 0z",
        "M14.5 11.7a1.2 1.2 0 0 1 2.4 0v1.6a1.2 1.2 0 0 1-2.4 0z",
        "M 18.5 3.0 C 18.7 3.0 18.9 3.2 19.0 3.5 L 19.7 5.5 C 19.8 5.8 20.0 6.0 20.3 6.1 L 22.3 6.8 C 22.6 6.9 22.7 7.1 22.7 7.3 C 22.7 7.5 22.6 7.7 22.3 7.8 L 20.3 8.5 C 20.0 8.6 19.8 8.8 19.7 9.1 L 19.0 11.1 C 18.9 11.4 18.7 11.5 18.5 11.5 C 18.3 11.5 18.1 11.4 18.0 11.1 L 17.3 9.1 C 17.2 8.8 17.0 8.6 16.7 8.5 L 14.7 7.8 C 14.4 7.7 14.3 7.5 14.3 7.3 C 14.3 7.1 14.4 6.9 14.7 6.8 L 16.7 6.1 C 17.0 6.0 17.2 5.8 17.3 5.5 L 18.0 3.5 C 18.1 3.2 18.3 3.0 18.5 3.0 Z",
    ])

    /// «Браузер»: globe grid with the official Zeyt bird (`assets/branding/zeyt-bird.svg`) soaring across a clean knockout halo.
    static let browser = BrowserMark()

    final class BrowserMark {
        private static let birdPathData = """
        M290 184 C283 173 277 175 273 196 C252 300 304 435 389 522 C439 573 504 614 566 647 \
        C574 651 575 654 567 658 L541 671 C529 677 528 682 538 689 C557 702 581 711 602 719 \
        C611 722 613 727 608 736 C558 837 431 929 309 968 C274 980 245 989 222 996 \
        C207 1001 207 1009 222 1012 C321 1030 444 1022 546 992 C662 958 783 884 856 789 \
        C900 732 914 656 946 595 C967 555 994 526 1038 515 C1047 513 1047 510 1038 507 \
        C1021 501 1003 493 986 482 C969 471 955 467 937 468 C868 470 820 501 779 570 \
        C775 577 771 576 765 569 C718 513 653 497 600 474 C468 416 372 320 290 184 Z
        """
        private var cache: [CGFloat: UIImage] = [:]

        func image(side: CGFloat) -> UIImage {
            if let cached = cache[side] { return cached }
            let bird = PairxGlyph.path(Self.birdPathData)
            let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
                let cg = context.cgContext
                cg.scaleBy(x: side / 24, y: side / 24)
                UIColor.black.setStroke()
                UIColor.black.setFill()

                // Globe outer ring, central meridian, and equator.
                let outer = UIBezierPath(ovalIn: CGRect(x: 11.2 - 8.6, y: 12.4 - 8.6, width: 17.2, height: 17.2))
                outer.lineWidth = 1.95
                outer.stroke()

                let meridian = UIBezierPath(ovalIn: CGRect(x: 11.2 - 4.2, y: 12.4 - 8.6, width: 8.4, height: 17.2))
                meridian.lineWidth = 1.7
                meridian.stroke()

                let equator = UIBezierPath()
                equator.move(to: CGPoint(x: 3.0, y: 12.4))
                equator.addLine(to: CGPoint(x: 19.4, y: 12.4))
                equator.lineWidth = 1.7
                equator.lineCapStyle = .round
                equator.stroke()

                // Punch out a crisp halo behind the bird, then fill the bird silhouette.
                cg.saveGState()
                cg.translateBy(x: 6.6, y: 3.6)
                cg.scaleBy(x: 0.0145, y: 0.0145)
                cg.setBlendMode(.clear)
                bird.lineWidth = 155
                bird.lineJoinStyle = .round
                bird.lineCapStyle = .round
                bird.stroke()
                bird.fill()
                cg.setBlendMode(.normal)
                UIColor.black.setFill()
                bird.fill()
                cg.restoreGState()
            }.withRenderingMode(.alwaysTemplate)
            cache[side] = image
            return image
        }
    }

    /// A mark's image for a symbol of `pointSize` (a symbol is about a fifth wider than its point size), or the system
    /// symbol of that name.
    static func uiImage(_ name: String, pointSize: CGFloat, weight: UIImage.SymbolWeight = .regular) -> UIImage? {
        let side = (pointSize * 1.2).rounded()
        switch name {
        case "pairx.apps": return apps.image(side: side)
        case "pairx.stickers": return stickers.image(side: side)
        case "pairx.stories": return stories.image(side: side)
        case "pairx.groups": return groups.image(side: side)
        case "pairx.communities": return communities.image(side: side)
        case "pairx.friends": return FriendsGlyph.image(side: side)
        case "pairx.views": return views.image(side: side)
        case "pairx.transcribe": return transcribe.image(side: side)
        case "pairx.browser": return browser.image(side: side)
        default: return UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight))
        }
    }

    /// For SwiftUI: the mark `size` points wide, or the system symbol of that name at that font size. Either takes its
    /// colour from `foregroundStyle`.
    @ViewBuilder static func image(_ name: String, size: CGFloat, weight: Font.Weight = .regular) -> some View {
        let side = (size * 1.2).rounded()
        switch name {
        case "pairx.apps": Image(uiImage: apps.image(side: side)).renderingMode(.template).resizable().frame(width: side, height: side)
        case "pairx.stickers": Image(uiImage: stickers.image(side: side)).renderingMode(.template).resizable().frame(width: side, height: side)
        case "pairx.stories": Image(uiImage: stories.image(side: side)).renderingMode(.template).resizable().frame(width: side, height: side)
        case "pairx.groups": Image(uiImage: groups.image(side: side)).renderingMode(.template).resizable().frame(width: side, height: side)
        case "pairx.communities": Image(uiImage: communities.image(side: side)).renderingMode(.template).resizable().frame(width: side, height: side)
        case "pairx.friends": Image(uiImage: FriendsGlyph.image(side: side)).renderingMode(.template).resizable().frame(width: side, height: side)
        case "pairx.views": Image(uiImage: views.image(side: side)).renderingMode(.template).resizable().frame(width: side, height: side)
        case "pairx.transcribe": Image(uiImage: transcribe.image(side: side)).renderingMode(.template).resizable().frame(width: side, height: side)
        case "pairx.browser": Image(uiImage: browser.image(side: side)).renderingMode(.template).resizable().frame(width: side, height: side)
        default: Image(systemName: name).font(.system(size: size, weight: weight))
        }
    }

    /// A mark kept as SVG path data in a square viewBox: filled shapes, and lines stroked with round caps and joins.
    final class Mark {
        let viewBox: CGFloat
        let paths: [String]
        let strokes: [String]
        let strokeWidth: CGFloat
        /// SVG fill-rule evenodd: inner subpaths cut holes whatever their direction.
        let evenOdd: Bool
        private var cache: [CGFloat: UIImage] = [:]
        init(viewBox: CGFloat, paths: [String], strokes: [String] = [], strokeWidth: CGFloat = 0, evenOdd: Bool = false) {
            self.viewBox = viewBox; self.paths = paths; self.strokes = strokes; self.strokeWidth = strokeWidth; self.evenOdd = evenOdd
        }

        /// The mark filling a square `side` points wide, as a template image.
        func image(side: CGFloat) -> UIImage {
            if let image = cache[side] { return image }
            let shapes = paths.map(PairxGlyph.path), lines = strokes.map(PairxGlyph.path)
            let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
                context.cgContext.scaleBy(x: side / viewBox, y: side / viewBox)
                UIColor.black.setFill()
                UIColor.black.setStroke()
                for shape in shapes { shape.usesEvenOddFillRule = evenOdd; shape.fill() }
                for line in lines {
                    line.lineWidth = strokeWidth; line.lineCapStyle = .round; line.lineJoinStyle = .round
                    line.stroke()
                }
            }.withRenderingMode(.alwaysTemplate)
            cache[side] = image
            return image
        }
    }

    /// SVG path data as a path: M, L, H, V, C, S, Q, A and Z in both cases. Arcs are circular, as in the owner's
    /// marks (an ellipse is drawn with the mean of its radii, its rotation ignored).
    static func path(_ data: String) -> UIBezierPath {
        let path = UIBezierPath()
        var scanner = Tokens(data)
        var current = CGPoint.zero, start = CGPoint.zero, lastControl: CGPoint?
        var command: Character = "M"
        while let next = scanner.command() ?? (scanner.hasNumber ? command : nil) {
            let relative = next.isLowercase
            let origin = relative ? current : .zero
            func point() -> CGPoint { CGPoint(x: origin.x + scanner.number(), y: origin.y + scanner.number()) }
            switch next.uppercased().first! {
            case "M":
                current = point(); start = current; path.move(to: current)
                // Pairs after the first are lines.
                command = relative ? "l" : "L"; lastControl = nil; continue
            case "L": current = point(); path.addLine(to: current); lastControl = nil
            case "H": current.x = (relative ? current.x : 0) + scanner.number(); path.addLine(to: current); lastControl = nil
            case "V": current.y = (relative ? current.y : 0) + scanner.number(); path.addLine(to: current); lastControl = nil
            case "C":
                let c1 = point(), c2 = point(), end = point()
                path.addCurve(to: end, controlPoint1: c1, controlPoint2: c2); current = end; lastControl = c2
            case "S":
                let c1 = lastControl.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                let c2 = point(), end = point()
                path.addCurve(to: end, controlPoint1: c1, controlPoint2: c2); current = end; lastControl = c2
            case "Q":
                let c = point(), end = point()
                path.addQuadCurve(to: end, controlPoint: c); current = end; lastControl = nil
            case "A":
                let rx = abs(scanner.number()), ry = abs(scanner.number())
                _ = scanner.number()
                let large = scanner.flag(), sweep = scanner.flag()
                let end = point()
                arc(path, from: current, to: end, radius: (rx + ry) / 2, large: large, sweep: sweep)
                current = end; lastControl = nil
            case "Z":
                path.close(); current = start; lastControl = nil
            default:
                return path
            }
            command = next
        }
        return path
    }

    /// The endpoint arc of SVG (its implementation notes, F.6.5) for a circle: the centre from the two ends, the
    /// radius (grown when too short) and the flags; `sweep` turns the way angles grow, which on screen is clockwise.
    private static func arc(_ path: UIBezierPath, from a: CGPoint, to b: CGPoint, radius: CGFloat, large: Bool, sweep: Bool) {
        guard radius > 0, a != b else { path.addLine(to: b); return }
        let half = CGPoint(x: (a.x - b.x) / 2, y: (a.y - b.y) / 2)
        let squared = half.x * half.x + half.y * half.y
        let r = max(radius, squared.squareRoot())
        let factor = (large == sweep ? -1 : 1) * max(0, (r * r - squared) / squared).squareRoot()
        let center = CGPoint(x: factor * half.y + (a.x + b.x) / 2, y: -factor * half.x + (a.y + b.y) / 2)
        path.addArc(withCenter: center, radius: r, startAngle: atan2(a.y - center.y, a.x - center.x),
                    endAngle: atan2(b.y - center.y, b.x - center.x), clockwise: sweep)
    }

    /// Commands and numbers of path data: «1.3-.4» is two numbers, and an arc's flags may stand without spaces.
    private struct Tokens {
        private let chars: [Character]
        private var index = 0
        init(_ text: String) { chars = Array(text) }
        private mutating func skip() { while index < chars.count, chars[index] == " " || chars[index] == "," || chars[index].isNewline { index += 1 } }
        var hasNumber: Bool {
            var copy = self; copy.skip()
            guard copy.index < copy.chars.count else { return false }
            let c = copy.chars[copy.index]
            return c.isNumber || c == "-" || c == "+" || c == "."
        }
        mutating func command() -> Character? {
            skip()
            guard index < chars.count, chars[index].isLetter, chars[index] != "e", chars[index] != "E" else { return nil }
            defer { index += 1 }
            return chars[index]
        }
        mutating func flag() -> Bool {
            skip()
            guard index < chars.count else { return false }
            defer { index += 1 }
            return chars[index] == "1"
        }
        mutating func number() -> CGFloat {
            skip()
            var text = ""
            if index < chars.count, chars[index] == "-" || chars[index] == "+" { text.append(chars[index]); index += 1 }
            var dot = false, exponent = false
            while index < chars.count {
                let c = chars[index]
                if c.isNumber { text.append(c) }
                else if c == ".", !dot, !exponent { dot = true; text.append(c) }
                else if c == "e" || c == "E", !exponent {
                    exponent = true; text.append(c)
                    if index + 1 < chars.count, chars[index + 1] == "-" || chars[index + 1] == "+" { index += 1; text.append(chars[index]) }
                } else { break }
                index += 1
            }
            return CGFloat(Double(text) ?? 0)
        }
    }
}
