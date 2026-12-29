import Foundation

/// Pasting formatted text from Word, Google Docs, Pages: bold, italic, underline, strikethrough,
/// links, colours, lists, headings, quote and code paragraphs, alignment, tables. The platform reads its pasteboard
/// (RTF, HTML) into these pieces with its own fonts; this applies them to the model with the limits of untrusted input,
/// the same as a `.docx` import: links only http, https, mailto (others become text), at most `maxBytes` of text
/// (`MAX_INSERT` of the model), tables within the model's 1000 × 64, colours to the nearest of the palette.
public enum DocPaste {
    public struct Run: Equatable, Sendable {
        public var text: String
        public var bold = false, italic = false, underline = false, strike = false
        public var link: String?
        /// The colours as the source had them, `0xRRGGBB`; nil — none (black and «auto» come as nil).
        public var color: UInt32?
        public var highlight: UInt32?
        public var mono = false
        public init(text: String) { self.text = text }
    }

    public struct Paragraph: Equatable, Sendable {
        public var runs: [Run]
        public var block: DocBlock
        public var align: DocAlign
        public init(runs: [Run], block: DocBlock = .paragraph, align: DocAlign = .left) { self.runs = runs; self.block = block; self.align = align }
        public var text: String { runs.map(\.text).joined() }
    }

    public enum Item: Equatable, Sendable {
        case paragraph(Paragraph)
        /// Rows of cells' plain text (marks in cells: later).
        case table([[String]])
    }

    /// The model's limit of one insertion (`MAX_INSERT`, 128 KiB of UTF-8).
    public static let maxBytes = 128 * 1024

    public enum Failure: Error, Equatable { case tooLarge }

    /// The pasted text's size as the model counts it.
    public static func bytes(_ items: [Item]) -> Int {
        items.reduce(0) { sum, item in
            switch item {
            case .paragraph(let p): return sum + p.text.utf8.count + 1
            case .table(let rows): return sum + rows.joined().reduce(0) { $0 + $1.utf8.count } + 2
            }
        }
    }

    /// Replaces `[from, to)` with the pieces; returns where the caret goes. One moment of input: the model makes it one
    /// step of undo (its grouping of 500 ms).
    @discardableResult
    public static func apply(_ items: [Item], to text: DocTextModel, from: UInt32, to: UInt32) throws -> UInt32 {
        guard bytes(items) <= maxBytes else { throw Failure.tooLarge }
        // The text always ends with its own «\n»: the model inserts before it, so marks and kinds count from there too.
        let last = UInt32(max(0, Int(text.lengthUtf16()) - 1))
        let from = min(from, last), to = min(max(to, from), last)
        let items = items.filter {
            if case .table(let rows) = $0 { return !rows.isEmpty && !(rows.first ?? []).isEmpty }
            return true
        }
        // Text without objects: one replacement, then marks and kinds over it.
        var plain = ""
        var marks: [(Int, Int, DocMark)] = []           // UTF-16 offsets within `plain`
        var blocks: [(Int, DocBlock, DocAlign)] = []    // a paragraph's start offset
        var tables: [(Int, [[String]])] = []            // a table goes before the paragraph starting at the offset
        func length(_ s: String) -> Int { (s as NSString).length }
        for (index, item) in items.enumerated() {
            switch item {
            case .paragraph(let p):
                let start = length(plain)
                for run in p.runs {
                    let clean = run.text.replacingOccurrences(of: "\u{FFFC}", with: "").replacingOccurrences(of: "\r", with: "")
                    let a = length(plain)
                    plain += clean
                    let b = length(plain)
                    guard b > a else { continue }
                    if run.bold { marks.append((a, b, .bold)) }
                    if run.italic { marks.append((a, b, .italic)) }
                    if run.underline { marks.append((a, b, .underline)) }
                    if run.strike { marks.append((a, b, .strike)) }
                    if run.mono, p.block.kind != .code { marks.append((a, b, .font(font: .mono))) }
                    if let link = run.link, DocTextStub.linkAllowed(link) { marks.append((a, b, .link(url: link))) }
                    if let color = run.color.flatMap({ nearest($0, highlight: false) }) { marks.append((a, b, .color(color: color))) }
                    if let color = run.highlight.flatMap({ nearest($0, highlight: true) }) { marks.append((a, b, .highlight(color: color))) }
                }
                blocks.append((start, p.block, p.align))
                if index < items.count - 1 { plain += "\n" }
            case .table(let rows):
                // A table is a paragraph of its own: it goes at the start of the paragraph that follows it.
                if !plain.isEmpty && !plain.hasSuffix("\n") { plain += "\n" }
                tables.append((length(plain), rows))
            }
        }
        // Pasted into an empty paragraph (or over a whole one): the first pasted paragraph takes the source's look too.
        let startsParagraph = from == 0 || ((try? text.runsIn(from: from - 1, to: from))?.first?.text == "\n")
        let endsParagraph = (try? text.runsIn(from: to, to: min(to + 1, text.lengthUtf16())))?.first?.text.hasPrefix("\n") ?? true
        let wholeParagraph = startsParagraph && endsParagraph
        try text.replace(from: from, to: to, text: plain)
        for (a, b, mark) in marks { try? text.setMark(from: from + UInt32(a), to: from + UInt32(b), mark: mark, on: true) }
        // Every pasted paragraph gets the source's kind and alignment (a new `\n` would carry the kind of the paragraph
        // pasted into: a heading would make every pasted line a heading). The first merges into that paragraph, which
        // keeps its own unless the source said more than plain text.
        for (index, (start, block, align)) in blocks.enumerated() {
            let at = from + UInt32(start)
            let own = index > 0 || wholeParagraph
            if own || block != .paragraph { try? text.setBlock(from: at, to: at, block: block) }
            if own || align != .left { try? text.setAlign(from: at, to: at, align: align) }
        }
        var caret = from + UInt32(length(plain))
        // Tables from the end, so the earlier offsets stay right.
        for (offset, rows) in tables.reversed() {
            let at = from + UInt32(offset)
            let rowCount = UInt32(min(rows.count, 1000)), colCount = UInt32(min(rows.map(\.count).max() ?? 0, 64))
            guard rowCount > 0, colCount > 0, let id = try? text.insertTable(at: at, rows: rowCount, cols: colCount) else { continue }
            for (r, row) in rows.prefix(Int(rowCount)).enumerated() {
                for (c, cell) in row.prefix(Int(colCount)).enumerated() where !cell.isEmpty {
                    try? text.cellReplace(id: id, row: UInt32(r), col: UInt32(c), from: 0, to: 0, text: cell)
                }
            }
            caret += 2
        }
        return caret
    }

    /// The palette's nearest colour (squared RGB distance against the light values, as the `.docx` import does).
    public static func nearest(_ rgb: UInt32, highlight: Bool) -> DocColor? {
        let r = Int(rgb >> 16 & 0xFF), g = Int(rgb >> 8 & 0xFF), b = Int(rgb & 0xFF)
        // Black, near-black and white are «no colour» for text; white is none for a highlight.
        if !highlight && r < 0x30 && g < 0x30 && b < 0x30 { return nil }
        if r > 0xF5 && g > 0xF5 && b > 0xF5 { return nil }
        return DocColor.allCases.min { first, second in
            func distance(_ c: DocColor) -> Int {
                let v = highlight ? DocPalette.highlight(c).light : DocPalette.text(c).light
                let dr = Int(v >> 16 & 0xFF) - r, dg = Int(v >> 8 & 0xFF) - g, db = Int(v & 0xFF) - b
                return dr * dr + dg * dg + db * db
            }
            return distance(first) < distance(second)
        }
    }
}
