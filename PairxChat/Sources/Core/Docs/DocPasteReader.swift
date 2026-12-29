import Foundation

/// Formatted text from Word, Google Docs and Pages, read into DocPaste's pieces — the same reading
/// on the iPhone and the Mac. The pasteboard and the platform's fonts, colours and paragraph styles stay with the
/// platform: it hands them over through `DocPastePlatform` (a few lines over UIFont/NSFont, UIColor/NSColor and
/// NSParagraphStyle), so Core stays Foundation only.
public enum DocPasteReader {
    /// What the platform reads of one font.
    public struct Font: Equatable, Sendable {
        public var bold: Bool, italic: Bool, mono: Bool, size: Double
        public init(bold: Bool, italic: Bool, mono: Bool, size: Double) { self.bold = bold; self.italic = italic; self.mono = mono; self.size = size }
    }

    /// What the platform reads of one paragraph style.
    public struct Paragraph: Equatable, Sendable {
        /// The text lists the paragraph is in, outermost first: their marker formats («{disc}», «{decimal}», «{box}»…).
        public var lists: [String]
        /// A cell of a text table: the table's identity, the cell's row and column.
        public var cell: (table: ObjectIdentifier, row: Int, col: Int)?
        public var headIndent: Double
        public var firstLineHeadIndent: Double
        public var align: DocAlign
        public init(lists: [String] = [], cell: (table: ObjectIdentifier, row: Int, col: Int)? = nil, headIndent: Double = 0,
                    firstLineHeadIndent: Double = 0, align: DocAlign = .left) {
            self.lists = lists; self.cell = cell; self.headIndent = headIndent; self.firstLineHeadIndent = firstLineHeadIndent; self.align = align
        }
        public static func == (a: Paragraph, b: Paragraph) -> Bool {
            a.lists == b.lists && a.cell?.table == b.cell?.table && a.cell?.row == b.cell?.row && a.cell?.col == b.cell?.col
                && a.headIndent == b.headIndent && a.firstLineHeadIndent == b.firstLineHeadIndent && a.align == b.align
        }
    }

    /// The platform's half: its attribute values to plain facts.
    public struct Platform {
        public var font: (Any) -> Font?
        /// A colour as 0xRRGGBB in sRGB; nil for none or nearly transparent.
        public var rgb: (Any) -> UInt32?
        public var paragraph: (Any) -> Paragraph?
        public init(font: @escaping (Any) -> Font?, rgb: @escaping (Any) -> UInt32?, paragraph: @escaping (Any) -> Paragraph?) {
            self.font = font; self.rgb = rgb; self.paragraph = paragraph
        }
    }

    // The attribute names as the system writes them (the same on iOS and macOS).
    private static let fontKey = NSAttributedString.Key("NSFont")
    private static let colorKey = NSAttributedString.Key("NSColor")
    private static let backgroundKey = NSAttributedString.Key("NSBackgroundColor")
    private static let paragraphKey = NSAttributedString.Key("NSParagraphStyle")
    private static let linkKey = NSAttributedString.Key("NSLink")
    private static let underlineKey = NSAttributedString.Key("NSUnderline")
    private static let strikeKey = NSAttributedString.Key("NSStrikethrough")

    /// Takes away what makes the system's HTML reader fetch anything (pictures, style sheets, frames, scripts,
    /// `url(…)`, `@import`): only text, inline formatting, lists and tables stay. Untrusted input, as a `.docx`.
    public static func sanitized(_ html: String) -> String {
        var s = html
        let patterns = [
            "(?is)<(script|style|iframe|object|embed|video|audio|svg|math|template|noscript)\\b.*?</\\1\\s*>",
            "(?is)<(img|link|meta|base|source|track|input|iframe|embed|object|frame|frameset|picture)\\b[^>]*>",
            "(?i)\\s(src|srcset|background|poster|data|action|formaction|xlink:href)\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)",
            "(?i)url\\s*\\([^)]*\\)",
            "(?i)@import[^;]*;?",
        ]
        for pattern in patterns {
            s = s.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        return s
    }

    /// The pieces of a formatted text (as the system reads RTF or HTML into an attributed string).
    public static func items(_ text: NSAttributedString, platform: Platform) -> [DocPaste.Item] {
        let string = text.string as NSString
        let body = bodySize(text, platform: platform)
        var out: [DocPaste.Item] = []
        var table: (id: ObjectIdentifier, cells: [Int: [Int: String]])?
        func closeTable() {
            guard let t = table else { return }
            let rows = (t.cells.keys.max() ?? -1) + 1, cols = (t.cells.values.flatMap(\.keys).max() ?? -1) + 1
            out.append(.table((0..<rows).map { r in (0..<cols).map { c in t.cells[r]?[c] ?? "" } }))
            table = nil
        }
        var location = 0
        while location < string.length {
            let range = string.paragraphRange(for: NSRange(location: location, length: 0))
            location = NSMaxRange(range)
            var content = range
            while content.length > 0, [10, 13, 0x2029, 0x2028].contains(string.character(at: NSMaxRange(content) - 1)) { content.length -= 1 }
            let style = text.attribute(paragraphKey, at: range.location, effectiveRange: nil).flatMap(platform.paragraph)
            // Table cells: each cell is a paragraph whose text block is a cell of a text table.
            if let cell = style?.cell {
                if table?.id != cell.table { closeTable(); table = (cell.table, [:]) }
                let value = string.substring(with: content).trimmingCharacters(in: .whitespaces)
                let previous = table?.cells[cell.row]?[cell.col]
                table?.cells[cell.row, default: [:]][cell.col] = previous.map { $0 + "\n" + value } ?? value
                continue
            }
            closeTable()
            out.append(.paragraph(paragraph(text, content, style: style, body: body, platform: platform)))
        }
        closeTable()
        // A paste that ends with its own line break leaves no empty paragraph behind.
        if case .paragraph(let last)? = out.last, last.text.isEmpty, out.count > 1 { out.removeLast() }
        return out
    }

    private static func paragraph(_ text: NSAttributedString, _ content: NSRange, style: Paragraph?, body: Double, platform: Platform) -> DocPaste.Paragraph {
        var range = content
        var block = DocBlock.paragraph
        if let lists = style?.lists, let format = lists.last {
            let kind: DocBlockKind = format.contains("decimal") || format.contains("roman") || format.contains("alpha") ? .numbered
                : format.contains("box") || format.contains("check") ? .task(done: false) : .bullet
            block = DocBlock(kind: kind, depth: UInt8(min(8, max(0, lists.count - 1))))
            // The reader writes the marker into the text («\t•\t», «1.\t»): it goes, the model draws its own.
            let head = (text.string as NSString).substring(with: range)
            if let marker = head.range(of: "^\\t?[^\\t\\n]{0,12}\\t", options: .regularExpression) {
                let cut = (String(head[marker]) as NSString).length
                range = NSRange(location: range.location + cut, length: max(0, range.length - cut))
            }
        }
        var runs: [DocPaste.Run] = []
        var maxSize = 0.0, allBold = true, allMono = range.length > 0
        text.enumerateAttributes(in: range) { attrs, part, _ in
            let piece = (text.string as NSString).substring(with: part).replacingOccurrences(of: "\u{FFFC}", with: "")
            guard !piece.isEmpty else { return }
            var run = DocPaste.Run(text: piece)
            let font = attrs[fontKey].flatMap(platform.font)
            run.bold = font?.bold ?? false
            run.italic = font?.italic ?? false
            run.mono = font?.mono ?? false
            run.underline = ((attrs[underlineKey] as? Int) ?? 0) != 0
            run.strike = ((attrs[strikeKey] as? Int) ?? 0) != 0
            if let url = attrs[linkKey] as? URL { run.link = url.absoluteString } else if let link = attrs[linkKey] as? String { run.link = link }
            run.color = attrs[colorKey].flatMap(platform.rgb)
            run.highlight = attrs[backgroundKey].flatMap(platform.rgb)
            // A link's own blue and underline are how the source draws links, not the author's formatting.
            if run.link != nil { run.underline = false; if run.color == 0x0000EE || run.color == 0x0563C1 || run.color == 0x1155CC { run.color = nil } }
            maxSize = max(maxSize, font?.size ?? body)
            allBold = allBold && run.bold
            allMono = allMono && run.mono
            runs.append(run)
        }
        if block == .paragraph {
            // Headings by size against the text's own size (Word's and Docs' heading styles, HTML h1–h3).
            let ratio = body > 0 ? maxSize / body : 1
            if ratio >= 1.6 { block = DocBlock(kind: .heading(level: 1), depth: 0) }
            else if ratio >= 1.3 { block = DocBlock(kind: .heading(level: 2), depth: 0) }
            else if ratio >= 1.12 && allBold { block = DocBlock(kind: .heading(level: 3), depth: 0) }
            else if allMono { block = DocBlock(kind: .code, depth: 0) }
            else if let style, style.headIndent >= 28, style.firstLineHeadIndent >= 28 { block = DocBlock(kind: .quote, depth: 0) }
            if case .heading = block.kind { for i in runs.indices { runs[i].bold = false } }   // a heading's weight is its own
        }
        return DocPaste.Paragraph(runs: runs, block: block, align: style?.align ?? .left)
    }

    /// The most common font size: the source's body text.
    private static func bodySize(_ text: NSAttributedString, platform: Platform) -> Double {
        var counts: [Double: Int] = [:]
        text.enumerateAttribute(fontKey, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let size = value.flatMap(platform.font)?.size { counts[size, default: 0] += range.length }
        }
        return counts.max { $0.value < $1.value }?.key ?? 12
    }
}
