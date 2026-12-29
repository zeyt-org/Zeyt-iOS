import SwiftUI
import UIKit

// How the model's attributes look on screen: system text styles and Dynamic Type,
// three typefaces, the palette's tokens and the document palette (`DocPalette`) for the author's colours, headings 1–3,
// lists with markers drawn beside the text (not in it), tasks with a round check, a quote with a bar, code on its own
// background, and the people's colours. The same look as the Mac's `DocStyler`; the model never sees any of this.

extension NSAttributedString.Key {
    /// The paragraph's kind, on every character of it (the model keeps it on the `\n` only).
    static let docBlock = NSAttributedString.Key("zeyt.doc.block")
    /// What the list marker says: «•», «◦», «3.»; nil for a task (a check is drawn) and outside lists.
    static let docMarker = NSAttributedString.Key("zeyt.doc.marker")
    /// On a U+FFFC: the object's id («divider» for a divider).
    static let docObject = NSAttributedString.Key("zeyt.doc.object")
    /// The open comment thread over these characters (the first one): a tap opens it.
    static let docComment = NSAttributedString.Key("zeyt.doc.comment")
}

/// Boxed for the attributed string.
final class DocBlockBox: NSObject {
    let block: DocBlock
    init(_ block: DocBlock) { self.block = block }
    override func isEqual(_ object: Any?) -> Bool { (object as? DocBlockBox)?.block == block }
    override var hash: Int { block.hashValue }
}

enum DocTextStyle {
    /// Text runs by the screen's width; the margins of the screen.
    static let margin: CGFloat = 20
    /// One list level, scaled with the text.
    static var indentStep: CGFloat { UIFontMetrics(forTextStyle: .body).scaledValue(for: 26) }
    /// A quote's indent (its bar is drawn in it) and the inner margin of code's background.
    static var quoteIndent: CGFloat { UIFontMetrics(forTextStyle: .body).scaledValue(for: 18) }
    static var codeInset: CGFloat { UIFontMetrics(forTextStyle: .body).scaledValue(for: 12) }
    static var paragraphGap: CGFloat { UIFont.preferredFont(forTextStyle: .body).pointSize * 0.6 }

    static func font(_ block: DocBlock, attrs: DocAttrs) -> UIFont {
        let style: UIFont.TextStyle
        var weight: UIFont.Weight = .regular
        switch block.kind {
        case .heading(let level):
            switch level {
            case 1: style = .title1; weight = .bold
            case 2: style = .title2; weight = .semibold
            default: style = .title3; weight = .semibold
            }
        case .code: style = .callout
        default: style = .body
        }
        let size = UIFont.preferredFont(forTextStyle: style).pointSize
        // Three typefaces (the design notes в. 10): the system's, New York, SF Mono; code is always monospaced.
        let typeface: DocFont = block.kind == .code ? .mono : attrs.font
        var font: UIFont
        switch typeface {
        case .system: font = .systemFont(ofSize: size, weight: weight)
        case .mono: font = .monospacedSystemFont(ofSize: size, weight: weight)
        case .serif:
            let system = UIFont.systemFont(ofSize: size, weight: weight)
            font = system.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? system
        }
        var symbolic = font.fontDescriptor.symbolicTraits
        if attrs.bold { symbolic.insert(.traitBold) }
        if attrs.italic { symbolic.insert(.traitItalic) }
        if let descriptor = font.fontDescriptor.withSymbolicTraits(symbolic) { font = UIFont(descriptor: descriptor, size: size) }
        return font
    }

    static func paragraph(_ block: DocBlock, align: DocAlign) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        let body = UIFont.preferredFont(forTextStyle: .body).pointSize
        p.lineHeightMultiple = 1.08
        switch align {
        case .left: p.alignment = .natural
        case .center: p.alignment = .center
        case .right: p.alignment = .right
        case .justify: p.alignment = .justified
        }
        switch block.kind {
        case .heading(let level):
            p.paragraphSpacingBefore = level == 1 ? body * 0.5 : body * 0.9
            p.paragraphSpacing = body * 0.3
        case .bullet, .numbered, .task:
            let indent = indentStep * CGFloat(Int(block.depth) + 1)
            p.firstLineHeadIndent = indent
            p.headIndent = indent
            p.paragraphSpacing = body * 0.25
        case .quote:
            p.firstLineHeadIndent = quoteIndent
            p.headIndent = quoteIndent
            p.paragraphSpacing = paragraphGap
        case .code:
            // Lines of code sit together on one background (DocParagraphFragment).
            p.firstLineHeadIndent = codeInset
            p.headIndent = codeInset
            p.tailIndent = -codeInset
            p.lineHeightMultiple = 1.0
            p.paragraphSpacing = 0
        case .paragraph:
            p.paragraphSpacing = paragraphGap
        }
        return p
    }

    /// The screen's attributes of one run. The model's own stay under `.zeytDoc` (Core/Docs, as on the Mac).
    static func attributes(_ attrs: DocAttrs, block: DocBlock, align: DocAlign, marker: String?) -> [NSAttributedString.Key: Any] {
        var out: [NSAttributedString.Key: Any] = [
            .zeytDoc: DocAttrsBox(attrs),
            .font: font(block, attrs: attrs),
            .foregroundColor: attrs.color.map { color($0, highlight: false) } ?? (block.kind == .quote ? UIColor.pairxMuted : UIColor.pairxText),
            .paragraphStyle: paragraph(block, align: align),
            .docBlock: DocBlockBox(block),
        ]
        if let marker { out[.docMarker] = marker }
        if let highlight = attrs.highlight { out[.backgroundColor] = color(highlight, highlight: true) }
        if attrs.underline { out[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if attrs.strike { out[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if case .task(true) = block.kind {
            out[.foregroundColor] = UIColor.pairxMuted
            out[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            out[.strikethroughColor] = UIColor.pairxMuted
        }
        // A link from the model is already checked (http, https, mailto); the text view draws it underlined.
        if let link = attrs.link, let url = URL(string: link) { out[.link] = url }
        if !attrs.comments.isEmpty {
            // Text with a comment: a dotted underline, not a highlight.
            out[.underlineStyle] = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
            out[.underlineColor] = UIColor.pairxMuted
        }
        switch attrs.object {
        case .table(let id)?: out[.docObject] = id
        case .image(let id)?: out[.docObject] = id
        case .divider?: out[.docObject] = "divider"
        case nil: break
        }
        return out
    }

    /// An author's palette colour as this theme's token: DocPalette's values, light
    /// and dark resolved by the trait collection that draws them.
    static func color(_ color: DocColor, highlight: Bool) -> UIColor {
        let pair = highlight ? DocPalette.highlight(color) : DocPalette.text(color)
        return UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? pair.dark : pair.light
            return UIColor(red: CGFloat(rgb >> 16 & 0xFF) / 255, green: CGFloat(rgb >> 8 & 0xFF) / 255, blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
        }
    }

    /// The colour of a co-author: the hue of their avatar, deeper on the light theme and lighter on the dark
    /// one, so a caret has at least 3:1 on the page.
    static func personColor(_ seed: Int) -> UIColor {
        UIColor { traits in UIColor((traits.userInterfaceStyle == .dark ? AppTheme.dark : .light).senderColor(for: seed)) }
    }
}

// MARK: - Markers, checks, the quote's bar, code's background

/// A paragraph drawn with something beside its text: a list's marker or a task's round check in the indent (Notes,
/// Pages), a quote's bar, code's rounded background.
final class DocParagraphFragment: NSTextLayoutFragment {
    enum Decoration { case marker(String), task(Bool), quote, code }
    var decoration: Decoration = .quote
    var depth = 0

    override var renderingSurfaceBounds: CGRect {
        // The marker and the bar stand left of the text, code's background reaches the column's end: draw there too.
        let reach = DocTextStyle.indentStep * CGFloat(depth + 1) + 8
        let width = textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width
        return super.renderingSurfaceBounds.union(CGRect(x: -reach, y: 0, width: reach + width, height: layoutFragmentFrame.height))
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        UIGraphicsPushContext(context)
        defer { UIGraphicsPopContext() }
        if case .code = decoration {
            // Behind the text: the surface, rounded, across the column; consecutive code paragraphs join.
            let padding = textLayoutManager?.textContainer?.lineFragmentPadding ?? 0
            // As wide as a table or a picture (their attachments take the line less 4 pt).
            let width = (textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width) - 2 * padding - 4
            // To the last line with text: at the document's end TextKit adds an empty line that is not code.
            let height = textLineFragments.last(where: { $0.characterRange.length > 0 })?.typographicBounds.maxY ?? layoutFragmentFrame.height
            let rect = CGRect(x: point.x - layoutFragmentFrame.minX + padding, y: point.y, width: width, height: height)
            UIColor.pairxSurface.setFill()
            UIBezierPath(rect: rect).fill()
        }
        super.draw(at: point, in: context)
        guard let line = textLineFragments.first else { return }
        let lineBounds = line.typographicBounds
        // Where the first line's text starts in the fragment: the marker ends 8 pt before it.
        let indent = lineBounds.minX
        let font = UIFont.preferredFont(forTextStyle: .body)
        let baseline = point.y + lineBounds.minY + line.glyphOrigin.y
        switch decoration {
        case .task(let done):
            let side = min(font.pointSize * 1.05, 26)
            let rect = CGRect(x: point.x + indent - side - 8, y: baseline - font.capHeight / 2 - side / 2, width: side, height: side)
            let config = UIImage.SymbolConfiguration(pointSize: side * 0.82, weight: .regular)
            let name = done ? "checkmark.circle.fill" : "circle"
            let tint: UIColor = done ? .pairxText : .pairxMuted
            UIImage(systemName: name, withConfiguration: config)?.withTintColor(tint, renderingMode: .alwaysOriginal).draw(in: rect)
        case .marker(let marker):
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.pairxMuted]
            let size = (marker as NSString).size(withAttributes: attributes)
            let origin = CGPoint(x: point.x + indent - size.width - 8, y: baseline - font.ascender)
            (marker as NSString).draw(at: origin, withAttributes: attributes)
        case .quote:
            let height = max(4, layoutFragmentFrame.height - DocTextStyle.paragraphGap - 4)
            let bar = CGRect(x: point.x + indent - DocTextStyle.quoteIndent, y: point.y + 2, width: 3, height: height)
            UIColor.pairxMuted.setFill()
            UIBezierPath(roundedRect: bar, cornerRadius: 1.5).fill()
        case .code:
            break
        }
    }

    /// The check's or the number's touch area, in the fragment's coordinates: 44 pt around it.
    func checkRect() -> CGRect? {
        switch decoration {
        case .task, .marker: break
        case .quote, .code: return nil
        }
        guard let line = textLineFragments.first else { return nil }
        let indent = line.typographicBounds.minX
        let mid = line.typographicBounds.midY
        return CGRect(x: indent - 44, y: mid - 22, width: 44, height: 44)
    }
}

extension DocBlock {
    /// The marker of a bullet at this depth, the number of a numbered item.
    func marker(number: Int) -> String? {
        switch kind {
        case .bullet: return ["•", "◦", "▪︎"][Int(depth) % 3]
        case .numbered:
            switch depth % 3 {
            case 1: return Self.letters(number) + "."
            case 2: return Self.roman(number) + "."
            default: return "\(number)."
            }
        case .paragraph, .heading, .task, .quote, .code: return nil
        }
    }

    /// Drawn by DocParagraphFragment: lists, tasks, quotes and code.
    var decorated: Bool {
        switch kind {
        case .bullet, .numbered, .task, .quote, .code: return true
        case .paragraph, .heading: return false
        }
    }

    var isList: Bool { kind.isListKind }
    var headingLevel: Int? { if case .heading(let level) = kind { return Int(level) } else { return nil } }

    private static func letters(_ n: Int) -> String {
        var n = n, out = ""
        while n > 0 { n -= 1; out = String(UnicodeScalar(UInt8(97 + n % 26))) + out; n /= 26 }
        return out
    }

    private static func roman(_ n: Int) -> String {
        let table: [(Int, String)] = [(1000, "m"), (900, "cm"), (500, "d"), (400, "cd"), (100, "c"), (90, "xc"), (50, "l"),
                                      (40, "xl"), (10, "x"), (9, "ix"), (5, "v"), (4, "iv"), (1, "i")]
        var n = max(n, 1), out = ""
        for (value, digits) in table { while n >= value { out += digits; n -= value } }
        return out
    }
}
