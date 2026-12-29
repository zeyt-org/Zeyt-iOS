import Foundation

/// A stand-in for the model's `DocText` until its bindings are linked into the apps: one replica in plain
/// Swift with the same calls, deltas and undo of own edits only. Enough for the editors and the demonstration; it
/// has no CRDT, no records and no checks. Documents are small (the demonstration), so it keeps one attribute record per
/// UTF-16 unit. `remote { … }` makes edits as a co-author's: origin `.remote`, outside the undo history.
public final class DocTextStub: DocTextModel, @unchecked Sendable {
    /// A cell's text with an attribute record per UTF-16 unit (bold and italic in cells, `cellSetMark`).
    private struct Cell: Equatable { var units: [UInt16] = []; var attrs: [DocAttrs] = [] }
    private struct Table { var rows: [UInt64]; var cols: [UInt64]; var cells: [String: Cell] }
    private struct State { var units: [UInt16]; var attrs: [DocAttrs]; var ids: [UInt64]; var tables: [String: Table]; var images: [String: DocImageRef] }

    private var s: State
    private var next: UInt64 = 1
    private var changes: [DocTextChange] = []
    private var origin: DocOrigin = .local
    /// One step of own history and how to take it back; ids keep it right when co-authors edit around it.
    private enum Step {
        case removeIds([UInt64])
        case reinsert(after: UInt64?, units: [UInt16], attrs: [DocAttrs], ids: [UInt64])
        case attrs([(UInt64, DocAttrs)])
        case table(String, Table?)
        case image(String, DocImageRef?)
    }
    private var undoStack: [[Step]] = []
    private var redoStack: [[Step]] = []
    private var collecting: [Step]?
    private var lastTyping: Date = .distantPast
    public var undoGroupingMs: Int64 = 500

    /// A new document: one empty paragraph.
    public init() {
        s = State(units: [10], attrs: [DocAttrs.with(block: .paragraph)], ids: [0], tables: [:], images: [:])
        s.ids = [fresh()]
    }

    /// A document from runs, as `open(state:)` would give it (the demonstration's content).
    public init(runs: [DocRun]) {
        s = State(units: [], attrs: [], ids: [], tables: [:], images: [:])
        for run in runs {
            let units = Array(run.text.utf16)
            s.units += units
            s.attrs += Array(repeating: run.attrs, count: units.count)
            s.ids += units.map { _ in fresh() }
        }
        if s.units.last != 10 { s.units.append(10); s.attrs.append(DocAttrs.with(block: .paragraph)); s.ids.append(fresh()) }
    }

    private func fresh() -> UInt64 { defer { next += 1 }; return next }

    /// Edits made as another person's (a demonstration co-author's).
    public func remote(_ body: (DocTextStub) throws -> Void) rethrows {
        let before = origin
        origin = .remote
        defer { origin = before }
        try body(self)
    }

    /// Tables and images of the demonstration, before the document is shown.
    public func seedTable(id: String, cells: [[String]]) {
        let rows = cells.map { _ in fresh() }, cols = (cells.first ?? []).map { _ in fresh() }
        var map: [String: Cell] = [:]
        for (r, row) in cells.enumerated() {
            for (c, text) in row.enumerated() where !text.isEmpty {
                let units = Array(text.utf16)
                map["\(rows[r])|\(cols[c])"] = Cell(units: units, attrs: Array(repeating: r == 0 ? DocAttrs.with(bold: true) : .plain, count: units.count))
            }
        }
        s.tables[id] = Table(rows: rows, cols: cols, cells: map)
    }
    public func seedImage(id: String, image: DocImageRef) { s.images[id] = image }

    // MARK: Reading

    public func lengthUtf16() -> UInt32 { UInt32(s.units.count) }

    public func runs() -> [DocRun] { runs(0, s.units.count) }

    public func runsIn(from: UInt32, to: UInt32) throws -> [DocRun] {
        try check(from, to)
        return runs(Int(from), Int(to))
    }

    private func runs(_ from: Int, _ to: Int, in state: State? = nil) -> [DocRun] {
        let st = state ?? s
        var out: [DocRun] = []
        var start = from
        while start < to {
            var end = start + 1
            while end < to, st.attrs[end] == st.attrs[start] { end += 1 }
            out.append(DocRun(text: String(utf16CodeUnits: Array(st.units[start..<end]), count: end - start), attrs: st.attrs[start]))
            start = end
        }
        return out
    }

    public func plainText() -> String { String(utf16CodeUnits: s.units, count: s.units.count) }

    public func blockAt(pos: UInt32) throws -> DocBlock {
        try check(pos, pos)
        let end = paragraphEnd(Int(pos))
        return s.attrs[end].block ?? .paragraph
    }

    public func table(id: String) -> DocTable? {
        guard let t = s.tables[id], !t.rows.isEmpty, !t.cols.isEmpty else { return nil }
        var cells: [DocCell] = []
        for (r, row) in t.rows.enumerated() {
            for (c, col) in t.cols.enumerated() {
                let cell = t.cells["\(row)|\(col)"] ?? Cell()
                cells.append(DocCell(row: UInt32(r), col: UInt32(c), rowSpan: 1, colSpan: 1, runs: Self.runs(cell)))
            }
        }
        return DocTable(id: id, rows: UInt32(t.rows.count), cols: UInt32(t.cols.count), cells: cells)
    }

    private static func runs(_ cell: Cell) -> [DocRun] {
        var out: [DocRun] = []
        var start = 0
        while start < cell.units.count {
            var end = start + 1
            while end < cell.units.count, cell.attrs[end] == cell.attrs[start] { end += 1 }
            out.append(DocRun(text: String(utf16CodeUnits: Array(cell.units[start..<end]), count: end - start), attrs: cell.attrs[start]))
            start = end
        }
        return out
    }

    public func image(id: String) -> DocImage? { s.images[id].map { DocImage(id: id, image: $0) } }

    public func anchors() -> [DocAnchor] {
        var ranges: [String: [DocRange]] = [:]
        var order: [String] = []
        for (i, a) in s.attrs.enumerated() {
            for id in a.comments {
                if ranges[id] == nil { order.append(id); ranges[id] = [] }
                if let last = ranges[id]!.last, last.to == UInt32(i) {
                    ranges[id]![ranges[id]!.count - 1].to = UInt32(i + 1)
                } else {
                    ranges[id]!.append(DocRange(from: UInt32(i), to: UInt32(i + 1)))
                }
            }
        }
        return order.map { DocAnchor(id: $0, ranges: ranges[$0]!) }
    }

    public func outline() -> [DocHeading] {
        var out: [DocHeading] = []
        var start = 0
        for (i, u) in s.units.enumerated() where u == 10 {
            if case .heading(let level)? = s.attrs[i].block?.kind {
                let text = String(utf16CodeUnits: Array(s.units[start..<i]), count: i - start).replacingOccurrences(of: "\u{FFFC}", with: "")
                out.append(DocHeading(level: level, text: text, at: UInt32(start)))
            }
            start = i + 1
        }
        return out
    }

    // MARK: Editing

    public func replace(from: UInt32, to: UInt32, text: String) throws {
        // As the model (doc-model replace): the document's last `\n` always stays.
        let to = min(to, UInt32(s.units.count - 1)), from = min(from, to)
        try check(from, to)
        let f = Int(from), t = Int(to)
        var units = Array(text.utf16)
        // A table is a paragraph of its own: typing right after one starts a new paragraph, typing right
        // before one ends its own.
        if !units.isEmpty && f == t {
            if f > 0, case .table? = s.attrs[f - 1].object, units.first != 10 { units.insert(10, at: 0) }
            if case .table? = s.attrs[f].object, units.last != 10 { units.append(10) }
        }
        let typing = t == f && units.count <= 2 && !units.contains(10)
        // Text marks grow from the character before; links, anchors and the paragraph's own do not.
        let before = f > 0 && s.units[f - 1] != 10 ? s.attrs[f - 1] : DocAttrs.with()
        let grown = before.grown
        // A new `\n` ends the first half of a split paragraph with the paragraph's own kind and alignment.
        let end = s.attrs[paragraphEnd(min(t, s.units.count - 1))]
        let attrs = units.map { $0 == 10 ? DocAttrs.with(block: end.block ?? .paragraph, align: end.align) : grown }
        let newIds = units.map { _ in fresh() }
        var steps: [Step] = []
        if t > f { steps.append(.reinsert(after: f > 0 ? s.ids[f - 1] : nil, units: Array(s.units[f..<t]), attrs: Array(s.attrs[f..<t]), ids: Array(s.ids[f..<t]))) }
        if !newIds.isEmpty { steps.append(.removeIds(newIds)) }
        remember(steps, typing: typing)
        s.units.replaceSubrange(f..<t, with: units)
        s.attrs.replaceSubrange(f..<t, with: attrs)
        s.ids.replaceSubrange(f..<t, with: newIds)
        var ops: [DocDeltaOp] = []
        if f > 0 { ops.append(.retain(len: UInt32(f), restyled: false)) }
        if t > f { ops.append(.delete(len: UInt32(t - f))) }
        ops += runs(f, f + units.count).map { .insert(text: $0.text, attrs: $0.attrs) }
        emit(ops)
    }

    /// The whole document becomes `runs` (a restored version, as the model's restoreSnapshotVersion): one edit, one
    /// step of undo, an ordinary local change for the editor.
    public func replaceAll(with runs: [DocRun]) throws {
        var units: [UInt16] = [], attrs: [DocAttrs] = []
        for run in runs { let u = Array(run.text.utf16); units += u; attrs += Array(repeating: run.attrs, count: u.count) }
        if units.last != 10 { units.append(10); attrs.append(DocAttrs.with(block: .paragraph)) }
        let newIds = units.map { _ in fresh() }
        let oldCount = s.units.count
        remember([.reinsert(after: nil, units: s.units, attrs: s.attrs, ids: s.ids), .removeIds(newIds)])
        s.units = units; s.attrs = attrs; s.ids = newIds
        var ops: [DocDeltaOp] = [.delete(len: UInt32(oldCount))]
        ops += self.runs(0, units.count).map { .insert(text: $0.text, attrs: $0.attrs) }
        emit(ops)
    }

    public func setMark(from: UInt32, to: UInt32, mark: DocMark, on: Bool) throws {
        try check(from, to)
        if case .link(let url) = mark, on, !Self.linkAllowed(url) { throw DocModelError.Invalid(why: "link") }
        remember([.attrs((Int(from)..<Int(to)).map { (s.ids[$0], s.attrs[$0]) })])
        for i in Int(from)..<Int(to) where s.units[i] != 10 {
            switch mark {
            case .bold: s.attrs[i].bold = on
            case .italic: s.attrs[i].italic = on
            case .underline: s.attrs[i].underline = on
            case .strike: s.attrs[i].strike = on
            case .link(let url): s.attrs[i].link = on ? url : nil
            case .font(let font): s.attrs[i].font = on ? font : .system
            case .color(let color): s.attrs[i].color = on ? color : nil
            case .highlight(let color): s.attrs[i].highlight = on ? color : nil
            }
        }
        restyled(Int(from), Int(to))
    }

    public func setBlock(from: UInt32, to: UInt32, block: DocBlock) throws {
        try check(from, to)
        let first = paragraphStart(Int(from))
        let last = paragraphEnd(Int(to) == s.units.count ? Int(to) - 1 : Int(to))
        remember([.attrs((first...last).map { (s.ids[$0], s.attrs[$0]) })])
        // a list item joins the list of the paragraph right before it (an item of the same
        // kind or something attached in a list); otherwise a new list. All paragraphs of one call share one id.
        var block = block
        let current = s.attrs[paragraphEnd(first)].block
        if block.isListItem {
            let before = first > 0 ? s.attrs[first - 1].block : nil
            if let current, let list = current.list, Self.sameKind(current.kind, block.kind) {
                block.list = list          // the same list stays (a level, a task's box)
            } else if let before, let list = before.list, Self.sameKind(before.kind, block.kind) || !before.isListItem {
                block.list = list
            } else {
                block.list = Self.newListId()
            }
        } else {
            block.list = nil
        }
        for i in first...last where s.units[i] == 10 { s.attrs[i].block = block }
        restyled(first, last + 1)
    }

    private static func sameKind(_ a: DocBlockKind, _ b: DocBlockKind) -> Bool {
        switch (a, b) {
        case (.bullet, .bullet), (.numbered, .numbered), (.task, .task): return true
        default: return false
        }
    }

    static func newListId() -> String { (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined() }

    /// The ends (`\n`) of the paragraphs from the one at `at` on while they carry `list`.
    private func run(of list: String, from at: Int) -> [Int] {
        var ends: [Int] = []
        var i = paragraphEnd(at)
        while i < s.units.count, s.attrs[i].block?.list == list {
            ends.append(i)
            i = paragraphEnd(i + 1)
            if ends.last == i { break }
        }
        return ends
    }

    public func restartList(at: UInt32) throws {
        try check(at, at)
        let end = paragraphEnd(Int(at))
        guard let list = s.attrs[end].block?.list else { return }
        let ends = run(of: list, from: Int(at))
        remember([.attrs(ends.map { (s.ids[$0], s.attrs[$0]) })])
        let fresh = Self.newListId()
        for i in ends { s.attrs[i].block?.list = fresh }
        restyled(paragraphStart(Int(at)), (ends.last ?? end) + 1)
    }

    public func continueList(at: UInt32) throws {
        try check(at, at)
        let end = paragraphEnd(Int(at))
        guard let block = s.attrs[end].block, let own = block.list else { return }
        // The nearest list of the same kind above.
        var i = paragraphStart(Int(at)) - 1
        var target: String?
        while i >= 0 {
            if s.units[i] == 10, let b = s.attrs[i].block, let l = b.list, l != own, Self.sameKind(b.kind, block.kind) { target = l; break }
            i -= 1
        }
        guard let target else { return }
        let ends = run(of: own, from: Int(at))
        remember([.attrs(ends.map { (s.ids[$0], s.attrs[$0]) })])
        for e in ends { s.attrs[e].block?.list = target }
        restyled(paragraphStart(Int(at)), (ends.last ?? end) + 1)
    }

    /// paragraphs in order; a numbered item of list L at level d is counter[L][d] + 1, and every deeper
    /// counter of L goes back to 0. Pictures, tables and other paragraphs between items do not break the count.
    public func listNumbers() -> [DocListNumber] {
        var counters: [String: [Int]] = [:]
        var out: [DocListNumber] = []
        var start = 0
        for (i, u) in s.units.enumerated() where u == 10 {
            defer { start = i + 1 }
            guard let b = s.attrs[i].block, case .numbered = b.kind, let list = b.list else { continue }
            var c = counters[list] ?? Array(repeating: 0, count: 9)
            let d = Int(min(b.depth, 8))
            c[d] += 1
            for e in (d + 1)..<9 { c[e] = 0 }
            counters[list] = c
            out.append(DocListNumber(at: UInt32(start), number: UInt32(c[d])))
        }
        return out
    }

    public func insertTable(at: UInt32, rows: UInt32, cols: UInt32) throws -> String {
        try check(at, at)
        guard rows > 0, cols > 0, rows <= 1000, cols <= 64 else { throw DocModelError.TooLarge }
        // As the model (table.rs): a table goes only at the start of a paragraph.
        guard Int(at) == paragraphStart(min(Int(at), s.units.count - 1)) else { throw DocModelError.Invalid(why: "a table starts a paragraph") }
        let id = "t\(fresh())"
        s.tables[id] = Table(rows: (0..<rows).map { _ in fresh() }, cols: (0..<cols).map { _ in fresh() }, cells: [:])
        try insertObject(at: Int(at), .table(id: id), undo: [.table(id, nil)])
        return id
    }

    public func tableEdit(id: String, edit: DocTableEdit) throws {
        guard var t = s.tables[id] else { throw DocModelError.NoSuchObject(id: id) }
        remember([.table(id, t)])
        switch edit {
        case .insertRow(let at): t.rows.insert(fresh(), at: min(Int(at), t.rows.count))
        case .insertCol(let at): t.cols.insert(fresh(), at: min(Int(at), t.cols.count))
        case .deleteRow(let at): if Int(at) < t.rows.count { t.rows.remove(at: Int(at)) }
        case .deleteCol(let at): if Int(at) < t.cols.count { t.cols.remove(at: Int(at)) }
        case .merge, .split: break // the stub draws no merges
        }
        s.tables[id] = t
        changes.append(.table(origin: origin, id: id))
    }

    public func cellReplace(id: String, row: UInt32, col: UInt32, from: UInt32, to: UInt32, text: String) throws {
        guard var t = s.tables[id], Int(row) < t.rows.count, Int(col) < t.cols.count else { throw DocModelError.NoSuchObject(id: id) }
        let key = "\(t.rows[Int(row)])|\(t.cols[Int(col)])"
        var cell = t.cells[key] ?? Cell()
        guard from <= to, Int(to) <= cell.units.count else { throw DocModelError.OutOfRange(pos: to) }
        remember([.table(id, t)], typing: to == from && text.utf16.count <= 2)
        let units = Array(text.utf16)
        let before = from > 0 ? cell.attrs[Int(from) - 1] : DocAttrs.with()
        cell.units.replaceSubrange(Int(from)..<Int(to), with: units)
        cell.attrs.replaceSubrange(Int(from)..<Int(to), with: units.map { _ in before.grown })
        t.cells[key] = cell
        s.tables[id] = t
        changes.append(.table(origin: origin, id: id))
    }

    public func cellSetMark(id: String, row: UInt32, col: UInt32, from: UInt32, to: UInt32, mark: DocMark, on: Bool) throws {
        guard var t = s.tables[id], Int(row) < t.rows.count, Int(col) < t.cols.count else { throw DocModelError.NoSuchObject(id: id) }
        if case .link(let url) = mark, on, !Self.linkAllowed(url) { throw DocModelError.Invalid(why: "link") }
        let key = "\(t.rows[Int(row)])|\(t.cols[Int(col)])"
        var cell = t.cells[key] ?? Cell()
        guard from <= to, Int(to) <= cell.units.count else { throw DocModelError.OutOfRange(pos: to) }
        remember([.table(id, t)])
        for i in Int(from)..<Int(to) {
            switch mark {
            case .bold: cell.attrs[i].bold = on
            case .italic: cell.attrs[i].italic = on
            case .underline: cell.attrs[i].underline = on
            case .strike: cell.attrs[i].strike = on
            case .link(let url): cell.attrs[i].link = on ? url : nil
            case .font(let font): cell.attrs[i].font = on ? font : .system
            case .color(let color): cell.attrs[i].color = on ? color : nil
            case .highlight(let color): cell.attrs[i].highlight = on ? color : nil
            }
        }
        t.cells[key] = cell
        s.tables[id] = t
        changes.append(.table(origin: origin, id: id))
    }

    /// As the model (insert_image, c21cf59d8): a picture is a paragraph of its own. An empty paragraph takes it; inside
    /// a paragraph it is split around the picture, the text before keeping its paragraph's kind, level, alignment and
    /// list; in a list the picture is an attachment (a plain paragraph keeping the list and level, no number).
    public func insertImage(at: UInt32, image: DocImageRef) throws -> String {
        let at = Int(min(at, UInt32(s.units.count - 1)))
        try check(UInt32(at), UInt32(at))
        let id = "i\(fresh())"
        let start = paragraphStart(at), end = paragraphEnd(at)
        let marks = s.attrs[end]
        let inList = marks.block?.list != nil && (marks.block?.isListItem ?? false)
        var own = DocAttrs.with(block: DocBlock(kind: .paragraph, depth: inList ? marks.block?.depth ?? 0 : 0, list: inList ? marks.block?.list : nil))
        own.align = nil
        let before = DocAttrs.with(block: marks.block, align: marks.align)
        let picture = DocAttrs.with(object: .image(id: id))
        // What goes in at `at`, and whether the paragraph's own end becomes the picture's.
        var piece: [(UInt16, DocAttrs)]
        let endIsOwn: Bool
        if start == end { piece = [(0xFFFC, picture)]; endIsOwn = true }
        else if at == start { piece = [(0xFFFC, picture), (10, own)]; endIsOwn = false }
        else if at == end { piece = [(10, before), (0xFFFC, picture)]; endIsOwn = true }
        else { piece = [(10, before), (0xFFFC, picture), (10, own)]; endIsOwn = false }
        // Inside marked text the new characters carry the marks that grow (bold, italic…), as the model's do.
        if at > 0, s.units[at - 1] != 10 {
            let g = s.attrs[at - 1].grown
            piece = piece.map { unit, a in
                var m = a
                m.bold = g.bold; m.italic = g.italic; m.underline = g.underline; m.strike = g.strike
                m.font = g.font; m.color = g.color; m.highlight = g.highlight
                return (unit, m)
            }
        }
        let newIds = piece.map { _ in fresh() }
        var steps: [Step] = [.image(id, nil), .removeIds(newIds)]
        if endIsOwn { steps.append(.attrs([(s.ids[end], s.attrs[end])])) }
        remember(steps)
        s.images[id] = image
        s.units.insert(contentsOf: piece.map(\.0), at: at)
        s.attrs.insert(contentsOf: piece.map(\.1), at: at)
        s.ids.insert(contentsOf: newIds, at: at)
        if endIsOwn { s.attrs[end + piece.count] = own }
        var ops: [DocDeltaOp] = []
        if at > 0 { ops.append(.retain(len: UInt32(at), restyled: false)) }
        ops += runs(at, at + piece.count).map { .insert(text: $0.text, attrs: $0.attrs) }
        if endIsOwn {
            let gap = end - at
            if gap > 0 { ops.append(.retain(len: UInt32(gap), restyled: false)) }
            ops.append(.retain(len: 1, restyled: true))
        }
        emit(ops)
        return id
    }

    public func setImageAlt(id: String, alt: String) throws {
        guard let old = s.images[id] else { throw DocModelError.NoSuchObject(id: id) }
        remember([.image(id, old)])
        s.images[id]?.alt = alt
        changes.append(.image(origin: origin, id: id))
    }

    public func addAnchor(from: UInt32, to: UInt32, thread: Data) throws -> String {
        try check(from, to)
        guard to > from else { throw DocModelError.Invalid(why: "empty anchor") }
        guard thread.count == 16 else { throw DocModelError.Invalid(why: "a thread id is 16 bytes") }
        let id = Self.anchorId(thread)
        for i in Int(from)..<Int(to) { s.attrs[i].comments = (s.attrs[i].comments + [id]).sorted() }
        restyled(Int(from), Int(to))
        return id
    }

    /// The anchor's id: the thread's 16 bytes as 32 lower-case hex digits.
    public static func anchorId(_ thread: Data) -> String { thread.map { String(format: "%02x", $0) }.joined() }

    public func setAlign(from: UInt32, to: UInt32, align: DocAlign) throws {
        try check(from, to)
        let first = paragraphStart(Int(from))
        let last = paragraphEnd(Int(to) == s.units.count ? Int(to) - 1 : Int(to))
        remember([.attrs((first...last).map { (s.ids[$0], s.attrs[$0]) })])
        for i in first...last where s.units[i] == 10 { s.attrs[i].align = align == .left ? nil : align }
        restyled(first, last + 1)
    }

    public func insertDivider(at: UInt32) throws {
        try check(at, at)
        try insertObject(at: Int(at), .divider, undo: [])
    }

    public func removeAnchor(id: String) throws {
        var touched: [Int] = []
        for i in s.attrs.indices where s.attrs[i].comments.contains(id) { s.attrs[i].comments.removeAll { $0 == id }; touched.append(i) }
        guard let first = touched.first, let last = touched.last else { throw DocModelError.NoSuchObject(id: id) }
        restyled(first, last + 1)
    }

    /// An object takes a paragraph of its own: U+FFFC and `\n` at the start of a paragraph.
    /// One unit of input with the object's own record (`undo`): one step back takes both. As the model: a table right
    /// after an item of a list is the list's attachment (its plain paragraph keeps the list).
    private func insertObject(at: Int, _ object: DocObject, undo: [Step]) throws {
        let start = paragraphStart(min(at, s.units.count - 1))
        let units: [UInt16] = [0xFFFC, 10]
        let ids = [fresh(), fresh()]
        remember(undo + [.removeIds(ids)])
        var list: String?
        if case .table = object, start > 0 { list = s.attrs[start - 1].block?.list }
        s.units.insert(contentsOf: units, at: start)
        s.attrs.insert(contentsOf: [DocAttrs.with(object: object), DocAttrs.with(block: DocBlock(kind: .paragraph, depth: 0, list: list))], at: start)
        s.ids.insert(contentsOf: ids, at: start)
        var ops: [DocDeltaOp] = []
        if start > 0 { ops.append(.retain(len: UInt32(start), restyled: false)) }
        ops += runs(start, start + 2).map { .insert(text: $0.text, attrs: $0.attrs) }
        emit(ops)
    }

    // MARK: Undo (own edits only)

    public func undo() throws -> Bool {
        guard let entry = undoStack.popLast() else { return false }
        redoStack.append(take(entry))
        return true
    }

    public func redo() throws -> Bool {
        guard let entry = redoStack.popLast() else { return false }
        undoStack.append(take(entry))
        return true
    }

    public func canUndo() -> Bool { !undoStack.isEmpty }
    public func canRedo() -> Bool { !redoStack.isEmpty }

    /// Own edits go into the history; edits closer than `undoGroupingMs` join the last step, as the model's
    /// UndoManager does (one moment of input — a paste, a shortcut — is one step).
    private func remember(_ steps: [Step], typing: Bool = false) {
        guard origin == .local else { return }
        let now = Date()
        defer { lastTyping = now }
        redoStack.removeAll()
        if now.timeIntervalSince(lastTyping) * 1000 < Double(undoGroupingMs), !undoStack.isEmpty {
            undoStack[undoStack.count - 1] += steps
        } else {
            undoStack.append(steps)
        }
    }

    /// Takes the steps back (last first) and returns what takes them forward again; the change goes out as an undo delta.
    private func take(_ steps: [Step]) -> [Step] {
        let before = s
        var inverse: [Step] = []
        for step in steps.reversed() {
            switch step {
            case .removeIds(let ids):
                let wanted = Set(ids)
                let indices = s.ids.indices.filter { wanted.contains(s.ids[$0]) }
                guard let first = indices.first else { continue }
                let after: UInt64? = first > 0 ? s.ids[first - 1] : nil
                inverse.append(.reinsert(after: after, units: indices.map { s.units[$0] }, attrs: indices.map { s.attrs[$0] }, ids: indices.map { s.ids[$0] }))
                for i in indices.reversed() { s.units.remove(at: i); s.attrs.remove(at: i); s.ids.remove(at: i) }
            case .reinsert(let after, let units, let attrs, let ids):
                let at = after.flatMap { s.ids.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
                s.units.insert(contentsOf: units, at: at); s.attrs.insert(contentsOf: attrs, at: at); s.ids.insert(contentsOf: ids, at: at)
                inverse.append(.removeIds(ids))
            case .attrs(let list):
                var back: [(UInt64, DocAttrs)] = []
                for (id, attrs) in list {
                    guard let i = s.ids.firstIndex(of: id) else { continue }
                    back.append((id, s.attrs[i]))
                    // Comment anchors are not the history's: they stay as they are now.
                    var back = attrs
                    back.comments = s.attrs[i].comments
                    s.attrs[i] = back
                }
                inverse.append(.attrs(back))
            case .table(let id, let table):
                inverse.append(.table(id, s.tables[id])); s.tables[id] = table
            case .image(let id, let image):
                inverse.append(.image(id, s.images[id])); s.images[id] = image
            }
        }
        restore(from: before)
        return inverse  // taken last-first again: the forward steps in their own order
    }

    /// The change from `old` to the present, as a delta (common start and end kept) and table/image events.
    private func restore(from old: State) {
        var prefix = 0
        while prefix < old.units.count, prefix < s.units.count, old.units[prefix] == s.units[prefix], old.attrs[prefix] == s.attrs[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.units.count - prefix, suffix < s.units.count - prefix,
              old.units[old.units.count - 1 - suffix] == s.units[s.units.count - 1 - suffix],
              old.attrs[old.units.count - 1 - suffix] == s.attrs[s.units.count - 1 - suffix] { suffix += 1 }
        var ops: [DocDeltaOp] = []
        if prefix > 0 { ops.append(.retain(len: UInt32(prefix), restyled: false)) }
        let removed = old.units.count - prefix - suffix
        if removed > 0 { ops.append(.delete(len: UInt32(removed))) }
        ops += runs(prefix, s.units.count - suffix).map { .insert(text: $0.text, attrs: $0.attrs) }
        if !ops.isEmpty { changes.append(.text(origin: .undo, ops: ops)) }
        for id in Set(old.tables.keys).union(s.tables.keys) {
            let a = old.tables[id], b = s.tables[id]
            if a?.rows != b?.rows || a?.cols != b?.cols || a?.cells != b?.cells { changes.append(.table(origin: .undo, id: id)) }
        }
        for id in Set(old.images.keys).union(s.images.keys) where old.images[id] != s.images[id] { changes.append(.image(origin: .undo, id: id)) }
    }

    // MARK: Events

    public func takeChanges() -> [DocTextChange] { defer { changes = [] }; return changes }

    private func emit(_ ops: [DocDeltaOp]) { if !ops.isEmpty { changes.append(.text(origin: origin, ops: ops)) } }

    private func restyled(_ from: Int, _ to: Int) {
        var ops: [DocDeltaOp] = []
        if from > 0 { ops.append(.retain(len: UInt32(from), restyled: false)) }
        if to > from { ops.append(.retain(len: UInt32(to - from), restyled: true)) }
        emit(ops)
    }

    // MARK: Co-authors' cursors

    /// The id of the unit the cursor sticks to and which side: nine bytes (the model's are tens of bytes).
    public func cursor(at: UInt32, before: Bool) throws -> Data {
        try check(at, at)
        let index = Int(at)
        let (id, side): (UInt64, UInt8) = before || index == s.units.count ? (index > 0 ? s.ids[index - 1] : 0, 1) : (s.ids[index], 0)
        var data = Data([side])
        withUnsafeBytes(of: id.bigEndian) { data.append(contentsOf: $0) }
        return data
    }

    public func resolve(cursor: Data) -> UInt32? {
        guard cursor.count == 9 else { return nil }
        let side = cursor[cursor.startIndex]
        let id = cursor.dropFirst().reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        if side == 1 && id == 0 { return 0 }
        guard let index = s.ids.firstIndex(of: id) else { return nil }
        return UInt32(side == 1 ? index + 1 : index)
    }

    // MARK: Helpers

    private func check(_ from: UInt32, _ to: UInt32) throws {
        guard from <= to else { throw DocModelError.OutOfRange(pos: from) }
        guard Int(to) <= s.units.count else { throw DocModelError.OutOfRange(pos: to) }
        for p in [Int(from), Int(to)] where p > 0 && p < s.units.count {
            if UTF16.isTrailSurrogate(s.units[p]) && UTF16.isLeadSurrogate(s.units[p - 1]) { throw DocModelError.InsideCharacter(pos: UInt32(p)) }
        }
    }

    private func paragraphStart(_ pos: Int) -> Int {
        var i = min(pos, s.units.count)
        while i > 0, s.units[i - 1] != 10 { i -= 1 }
        return i
    }

    private func paragraphEnd(_ pos: Int) -> Int {
        var i = max(0, min(pos, s.units.count - 1))
        while i < s.units.count - 1, s.units[i] != 10 { i += 1 }
        return i
    }

    /// http, https, mailto; ≤ 2048 bytes; no spaces or control characters.
    public static func linkAllowed(_ url: String) -> Bool {
        guard url.utf8.count <= 2048, !url.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.value < 0x20 || $0.value == 0x7F }) else { return false }
        let lower = url.lowercased()
        return lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("mailto:")
    }
}
