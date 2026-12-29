import UIKit

/// Draws what a font and a colour cannot: capsules under inline code, panels of code blocks and quotes,
/// dust over spoilers. It only paints; the layout stays the one of a plain `NSLayoutManager`.
final class ChatTextLayoutManager: NSLayoutManager {
    var accentColor = UIColor(red: 62 / 255, green: 136 / 255, blue: 247 / 255, alpha: 1)
    var textForegroundColor: UIColor = .label
    var isOutgoing = false

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        guard UIGraphicsGetCurrentContext() != nil else { return }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let storage = textStorage, let container = textContainers.first,
              let glyphs = wholeLines(around: glyphsToShow) else { return }
        let characters = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard hasMarks(in: characters, of: storage) else { return }

        drawPanels(MessageTextAttributes.blockQuote, fill: accentColor.withAlphaComponent(0.1), bar: accentColor,
                   characters: characters, storage: storage, container: container, origin: origin)
        drawPanels(MessageTextAttributes.pre, fill: UIColor.black.withAlphaComponent(isOutgoing ? 0.25 : 0.18),
                   bar: isOutgoing ? UIColor.white.withAlphaComponent(0.5) : accentColor,
                   characters: characters, storage: storage, container: container, origin: origin)
        drawCodeCapsules(characters: characters, storage: storage, container: container, origin: origin)
        drawSpoilers(characters: characters, storage: storage, container: container, origin: origin)
    }

    // MARK: What to draw

    /// Shapes are built for whole lines even when a part of one is redrawn, so their ends stay in place.
    private func wholeLines(around glyphs: NSRange) -> NSRange? {
        let end = min(NSMaxRange(glyphs), numberOfGlyphs)
        guard glyphs.location >= 0, glyphs.location < end else { return nil }
        var first = NSRange(), last = NSRange()
        _ = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: &first)
        _ = lineFragmentRect(forGlyphAt: end - 1, effectiveRange: &last)
        return NSUnionRange(first, last)
    }

    /// Most messages have no marks at all; one pass over their attributes is all they cost.
    private func hasMarks(in characters: NSRange, of storage: NSTextStorage) -> Bool {
        var found = false
        storage.enumerateAttributes(in: characters, options: .longestEffectiveRangeNotRequired) { attributes, _, stop in
            guard attributes[MessageTextAttributes.code] != nil || attributes[MessageTextAttributes.pre] != nil
                || attributes[MessageTextAttributes.blockQuote] != nil || attributes[MessageTextAttributes.spoiler] != nil
            else { return }
            found = true
            stop.pointee = true
        }
        return found
    }

    // MARK: Panels

    private func drawPanels(_ key: NSAttributedString.Key, fill: UIColor, bar: UIColor, characters: NSRange,
                            storage: NSTextStorage, container: NSTextContainer, origin: CGPoint) {
        let everything = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(key, in: characters) { value, visible, _ in
            guard value != nil else { return }
            // The block may go on outside the redrawn lines; its panel is always the whole one, cut by the clip.
            var block = NSRange()
            _ = storage.attribute(key, at: visible.location, longestEffectiveRange: &block, in: everything)
            guard let panel = panelRect(of: block, storage: storage, container: container) else { return }
            let rect = panel.offsetBy(dx: origin.x, dy: origin.y)
            fill.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: 4).fill()
            bar.setFill()
            UIBezierPath(roundedRect: CGRect(x: rect.minX, y: rect.minY, width: 3, height: rect.height), cornerRadius: 1.5).fill()
        }
    }

    /// Needs only the first and the last line, so a long block costs no more than a short one.
    private func panelRect(of block: NSRange, storage: NSTextStorage, container: NSTextContainer) -> CGRect? {
        let glyphs = glyphRange(forCharacterRange: block, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        var firstLine = NSRange(), lastLine = NSRange()
        let firstRect = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: &firstLine)
        let lastRect = lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: &lastLine)
        let top = verticalExtent(of: NSIntersectionRange(firstLine, glyphs), lineTop: firstRect.minY, storage: storage).top
        let bottom = verticalExtent(of: NSIntersectionRange(lastLine, glyphs), lineTop: lastRect.minY, storage: storage).bottom

        let left = textLeftEdge(ofLine: firstLine, rect: firstRect, storage: storage, container: container) - 8
        let right = container.size.width - 8
        guard right > left, bottom > top else { return nil }
        return CGRect(x: left, y: top - 2, width: right - left, height: bottom - top + 4)
    }

    private func textLeftEdge(ofLine line: NSRange, rect: CGRect, storage: NSTextStorage, container: NSTextContainer) -> CGFloat {
        let character = characterIndexForGlyph(at: line.location)
        let style = storage.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle
        let indented = container.lineFragmentPadding + min(style?.headIndent ?? 0, style?.firstLineHeadIndent ?? 0)
        let firstLetter = rect.minX + location(forGlyphAt: line.location).x
        // In right-to-left text the first letter is far to the right and the indent is on that side too.
        // Lines there may reach the container's left edge, so the bar has to stay outside of it.
        return abs(firstLetter - indented) < 1 ? indented : container.lineFragmentPadding
    }

    // MARK: Words

    private func drawCodeCapsules(characters: NSRange, storage: NSTextStorage, container: NSTextContainer, origin: CGPoint) {
        textForegroundColor.withAlphaComponent(0.1).setFill()
        storage.enumerateAttribute(MessageTextAttributes.code, in: characters) { value, words, _ in
            guard value != nil else { return }
            storage.enumerateAttribute(MessageTextAttributes.pre, in: words) { block, words, _ in
                guard block == nil else { return }
                forEachLineBox(of: words, storage: storage, container: container) { box in
                    let capsule = box.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -4, dy: -2)
                    UIBezierPath(roundedRect: capsule, cornerRadius: min(capsule.width, capsule.height) / 2).fill()
                }
            }
        }
    }

    private func drawSpoilers(characters: NSRange, storage: NSTextStorage, container: NSTextContainer, origin: CGPoint) {
        storage.enumerateAttribute(MessageTextAttributes.spoiler, in: characters) { value, words, _ in
            guard value != nil else { return }
            forEachLineBox(of: words, storage: storage, container: container) { box in
                SpoilerDust.fill(box.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -1, dy: 1), cornerRadius: 2,
                                 for: textForegroundColor, anchor: origin)
            }
        }
    }

    /// Calls `body` with the box around the words on every line they cover, in container coordinates.
    private func forEachLineBox(of words: NSRange, storage: NSTextStorage, container: NSTextContainer, _ body: (CGRect) -> Void) {
        let glyphs = glyphRange(forCharacterRange: words, actualCharacterRange: nil)
        var next = glyphs.location
        while next < NSMaxRange(glyphs) {
            var line = NSRange()
            let lineRect = lineFragmentRect(forGlyphAt: next, effectiveRange: &line)
            next = max(NSMaxRange(line), next + 1)
            let part = withoutLineTail(NSIntersectionRange(line, glyphs), line: line, storage: storage)
            guard part.length > 0 else { continue }
            let sides = boundingRect(forGlyphRange: part, in: container)
            let extent = verticalExtent(of: part, lineTop: lineRect.minY, storage: storage)
            guard sides.width > 0, extent.bottom > extent.top else { continue }
            body(CGRect(x: sides.minX, y: extent.top, width: sides.width, height: extent.bottom - extent.top))
        }
    }

    /// The space and the line break a line ends with are measured up to the container's edge; they are not words.
    private func withoutLineTail(_ part: NSRange, line: NSRange, storage: NSTextStorage) -> NSRange {
        guard part.length > 0, NSMaxRange(part) == NSMaxRange(line) else { return part }
        let characters = characterRange(forGlyphRange: part, actualGlyphRange: nil)
        let text = storage.mutableString
        var end = NSMaxRange(characters)
        while end > characters.location, let scalar = UnicodeScalar(text.character(at: end - 1)),
              CharacterSet.whitespacesAndNewlines.contains(scalar) {
            end -= 1
        }
        guard end > characters.location else { return NSRange(location: part.location, length: 0) }
        let trimmed = NSRange(location: characters.location, length: end - characters.location)
        return NSIntersectionRange(glyphRange(forCharacterRange: trimmed, actualCharacterRange: nil), part)
    }

    /// Top and bottom of the letters' line box. It is counted from the baseline, because the line fragment
    /// also holds the space before and after a paragraph. The glyphs must be on one line.
    private func verticalExtent(of glyphs: NSRange, lineTop: CGFloat, storage: NSTextStorage) -> (top: CGFloat, bottom: CGFloat) {
        let baseline = lineTop + location(forGlyphAt: glyphs.location).y
        var ascent: CGFloat = 0, descent: CGFloat = 0
        storage.enumerateAttribute(.font, in: characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)) { value, _, _ in
            guard let font = value as? UIFont else { return }
            ascent = max(ascent, font.ascender)
            descent = max(descent, -font.descender)
        }
        return (baseline - ascent, baseline + descent)
    }
}

// MARK: - Dust

/// A still, even speckle in the colour of the text.
enum SpoilerDust {
    /// Paints the dust like any other colour, for example as `.backgroundColor` in a label. It is made for
    /// the current light or dark appearance.
    static func color(for text: UIColor) -> UIColor {
        tile(for: text)?.pattern ?? text
    }

    /// Lays the tiles from `anchor`. A pattern colour is tied to the corner of the drawing surface instead,
    /// and there the specks would move when a bubble or the composer changes its height.
    fileprivate static func fill(_ rect: CGRect, cornerRadius: CGFloat, for text: UIColor, anchor: CGPoint) {
        guard !rect.isEmpty, let context = UIGraphicsGetCurrentContext(), let image = tile(for: text)?.image else { return }
        context.saveGState()
        defer { context.restoreGState() }
        UIBezierPath(roundedRect: rect, cornerRadius: cornerRadius).addClip()
        // Whole points, or the tiles would be smoothed at their edges and show seams.
        let start = CGPoint(x: anchor.x.rounded(), y: anchor.y.rounded())
        // Only what is really repainted: a long line may be mostly outside the clip.
        let area = rect.intersection(context.boundingBoxOfClipPath)
        guard !area.isEmpty else { return }
        var y = start.y + ((area.minY - start.y) / side).rounded(.down) * side
        while y < area.maxY {
            var x = start.x + ((area.minX - start.x) / side).rounded(.down) * side
            while x < area.maxX {
                image.draw(at: CGPoint(x: x, y: y))
                x += side
            }
            y += side
        }
    }

    // MARK: Tiles by colour

    private struct Tile {
        let image: UIImage
        let pattern: UIColor
    }

    private struct TileKey: Hashable {
        let red, green, blue, alpha: Int
        let scale: CGFloat
    }

    private static let side: CGFloat = 36
    private static var tiles: [TileKey: Tile] = [:]

    private static func tile(for text: UIColor) -> Tile? {
        let traits = UITraitCollection.current
        let visible = text.resolvedColor(with: traits)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard visible.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        func level(_ component: CGFloat) -> Int { Int((min(max(component, 0), 1) * 255).rounded()) }
        let key = TileKey(red: level(red), green: level(green), blue: level(blue), alpha: level(alpha),
                          scale: traits.displayScale > 0 ? traits.displayScale : 3)
        if let known = tiles[key] { return known }
        // An app has a handful of text colours; the limit only guards against an animated one.
        if tiles.count >= 32 { tiles.removeAll() }
        let image = draw(visible, alpha: alpha, scale: key.scale)
        let tile = Tile(image: image, pattern: UIColor(patternImage: image))
        tiles[key] = tile
        return tile
    }

    private static func draw(_ color: UIColor, alpha: CGFloat, scale: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            for speck in specks {
                color.withAlphaComponent(alpha * speck.opacity).setFill()
                // A speck over an edge comes back in on the other side, which is what hides the seams.
                for dx in [-side, 0, side] {
                    for dy in [-side, 0, side] {
                        let circle = CGRect(x: speck.center.x + dx - speck.size / 2, y: speck.center.y + dy - speck.size / 2,
                                            width: speck.size, height: speck.size)
                        guard circle.maxX > 0, circle.maxY > 0, circle.minX < side, circle.minY < side else { continue }
                        UIBezierPath(ovalIn: circle).fill()
                    }
                }
            }
        }
    }

    // MARK: Specks

    private struct Speck {
        let center: CGPoint
        let size: CGFloat
        let opacity: CGFloat
    }

    /// Each speck takes the emptiest of several random places, which spreads them evenly but not in rows.
    /// The random numbers start from a constant, so the picture is the same at every launch.
    private static let specks: [Speck] = {
        let side = SpoilerDust.side
        var state: UInt64 = 0x5A45_5954
        func random(_ range: ClosedRange<CGFloat>) -> CGFloat {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + CGFloat(state >> 40) / CGFloat(1 << 24) * (range.upperBound - range.lowerBound)
        }
        // Distance across the edges too, as the tile repeats.
        func gap(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
            let dx = abs(a.x - b.x), dy = abs(a.y - b.y)
            let nearX = min(dx, side - dx), nearY = min(dy, side - dy)
            return nearX * nearX + nearY * nearY
        }
        var placed: [Speck] = []
        for _ in 0..<150 {
            var best = CGPoint.zero
            var bestGap: CGFloat = -1
            for _ in 0..<6 {
                let candidate = CGPoint(x: random(0...side), y: random(0...side))
                let nearest = placed.map { gap($0.center, candidate) }.min() ?? .greatestFiniteMagnitude
                if nearest > bestGap { (best, bestGap) = (candidate, nearest) }
            }
            placed.append(Speck(center: best, size: random(0.8...1.9), opacity: random(0.25...0.9)))
        }
        return placed
    }()
}
