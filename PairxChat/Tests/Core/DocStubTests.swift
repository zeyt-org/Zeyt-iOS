import XCTest
@testable import PairxChatCore

/// The Docs editors' shared half: the model stand-in and deltas applied to a text storage. An editor that
/// lives only by `takeChanges` must end with the model's text and attributes.
final class DocStubTests: XCTestCase {
    private func check(_ text: DocTextStub, _ storage: NSMutableAttributedString, file: StaticString = #filePath, line: UInt = #line) {
        // As the editors do: every delta of the batch first, the model's attributes at its end (DocStorage.Restyle).
        var pending = DocStorage.Restyle()
        for change in text.takeChanges() {
            if case .text(_, let ops) = change { pending.add(DocStorage.apply(ops, to: storage)) }
        }
        pending.apply(to: storage) { (try? text.runsIn(from: UInt32($0.location), to: UInt32(NSMaxRange($0)))) ?? [] }
        XCTAssertEqual(storage.string, text.plainText(), file: file, line: line)
        XCTAssertEqual(DocStorage.attributed(text.runs()), storage, file: file, line: line)
    }

    func testEditsMarksBlocksAndUndoAreDeltas() throws {
        let text = DocTextStub()
        text.undoGroupingMs = 0
        let storage = DocStorage.attributed(text.runs())
        try text.replace(from: 0, to: 0, text: "Привет, мир 👋")
        check(text, storage)
        try text.setMark(from: 0, to: 6, mark: .bold, on: true)
        check(text, storage)
        try text.replace(from: 6, to: 6, text: "!")       // grows bold
        XCTAssertTrue(text.runs()[0].attrs.bold)
        XCTAssertEqual(text.runs()[0].text, "Привет!")
        check(text, storage)
        try text.replace(from: 8, to: 8, text: "\n")
        try text.setBlock(from: 0, to: 1, block: DocBlock(kind: .heading(level: 1), depth: 0))
        check(text, storage)
        XCTAssertEqual(text.outline().first?.text, "Привет!,")
        XCTAssertThrowsError(try text.replace(from: 15, to: 15, text: "x")) // inside 👋
        XCTAssertThrowsError(try text.setMark(from: 0, to: 2, mark: .link(url: "javascript:alert(1)"), on: true))
        while try text.undo() { check(text, storage) }
        XCTAssertEqual(text.plainText(), "\n")
        XCTAssertTrue(try text.redo())
        check(text, storage)
    }

    func testRemoteEditsAreNotUndoneAndCursorsFollow() throws {
        let text = DocTextStub(runs: [DocRun(text: "abc\n", attrs: .plain)])
        text.undoGroupingMs = 0
        let storage = DocStorage.attributed(text.runs())
        let caret = try text.cursor(at: 2, before: true)      // after «b»
        try text.replace(from: 3, to: 3, text: "X")          // mine
        text.remote { try? $0.replace(from: 0, to: 0, text: "__") }
        XCTAssertEqual(text.resolve(cursor: caret), 4)
        var origins: [DocOrigin] = []
        for change in text.takeChanges() { if case .text(let origin, let ops) = change { origins.append(origin); DocStorage.apply(ops, to: storage) { _ in [] } } }
        XCTAssertEqual(origins, [.local, .remote])
        XCTAssertEqual(storage.string, "__abcX\n")
        XCTAssertTrue(try text.undo())
        check(text, storage)
        XCTAssertEqual(text.plainText(), "__abc\n")
        try text.replace(from: 1, to: 4, text: "")
        XCTAssertNil(text.resolve(cursor: caret))
    }

    func testTablesImagesAnchorsAndDemo() throws {
        let (text, threads) = DocDemo.make()
        let storage = DocStorage.attributed(text.runs())
        XCTAssertEqual(text.table(id: "t-months")?.rows, 3)
        XCTAssertNotNil(text.image(id: "i-desk"))
        XCTAssertEqual(Set(text.anchors().map(\.id)), Set(threads.map(\.id)))
        let id = try text.insertTable(at: 0, rows: 3, cols: 3)
        try text.cellReplace(id: id, row: 0, col: 0, from: 0, to: 0, text: "A")
        XCTAssertEqual(text.table(id: id)?.cells.first?.runs.first?.text, "A")
        try text.tableEdit(id: id, edit: .insertRow(at: 1))
        XCTAssertEqual(text.table(id: id)?.rows, 4)
        check(text, storage)
        let script = DocDemo.Script(text: text)
        for _ in 0..<400 { script.step(); check(text, storage) }
    }

    /// As the model: the last `\n` stays, typing next to a table keeps it a paragraph of its own, a table
    /// is one undo step, cells take bold and italic.
    func testModelRulesOfReplaceAndTables() throws {
        let text = DocTextStub(runs: [DocRun(text: "ab\n", attrs: .plain)])
        text.undoGroupingMs = 0            // a step per call, to count them
        let storage = DocStorage.attributed(text.runs())
        try text.replace(from: 0, to: 3, text: "")
        XCTAssertEqual(text.plainText(), "\n")
        check(text, storage)
        try text.replace(from: 0, to: 0, text: "x")
        let id = try text.insertTable(at: 0, rows: 2, cols: 2)
        XCTAssertEqual(text.plainText(), "\u{FFFC}\nx\n")
        try text.replace(from: 1, to: 1, text: "y")        // right after the table
        XCTAssertEqual(text.plainText(), "\u{FFFC}\ny\nx\n")
        try text.replace(from: 0, to: 0, text: "z")        // right before it
        XCTAssertEqual(text.plainText(), "z\n\u{FFFC}\ny\nx\n")
        check(text, storage)
        try text.cellReplace(id: id, row: 1, col: 1, from: 0, to: 0, text: "42")
        try text.cellSetMark(id: id, row: 1, col: 1, from: 0, to: 2, mark: .bold, on: true)
        XCTAssertEqual(text.table(id: id)?.cells.last?.runs.first?.attrs.bold, true)
        XCTAssertTrue(try text.undo())                     // the mark
        XCTAssertTrue(try text.undo())                     // the cell's text
        XCTAssertTrue(try text.undo())                     // «z»
        XCTAssertTrue(try text.undo())                     // «y»
        XCTAssertTrue(try text.undo())                     // the table: one step
        XCTAssertEqual(text.plainText(), "x\n")
        XCTAssertNil(text.table(id: id))
        check(text, storage)
    }

    /// Several deltas in one batch: a restyle followed by typing before it reads the model at the right place.
    func testRestyleOfABatchFollowsLaterDeltas() throws {
        let text = DocTextStub(runs: [DocRun(text: "hello world\n", attrs: .plain)])
        let storage = DocStorage.attributed(text.runs())
        try text.setMark(from: 6, to: 11, mark: .bold, on: true)
        try text.replace(from: 0, to: 0, text: "Oh, ")
        text.remote { try? $0.replace(from: 0, to: 0, text: ">> ") }
        check(text, storage)
    }

    /// text marks grow, Enter carries the kind and the alignment, a divider is a paragraph of its own, an
    /// anchor's id is its thread's hex.
    func testFullFormatting() throws {
        let text = DocTextStub(runs: [DocRun(text: "ab", attrs: DocAttrs.with(underline: true, font: .serif, highlight: .yellow)),
                                      DocRun(text: "\n", attrs: DocAttrs.with(block: DocBlock(kind: .quote, depth: 0), align: .center))])
        text.undoGroupingMs = 0
        let storage = DocStorage.attributed(text.runs())
        try text.replace(from: 2, to: 2, text: "c")
        XCTAssertEqual(text.runs().first?.text, "abc")
        try text.replace(from: 3, to: 3, text: "\n")
        XCTAssertEqual(try text.blockAt(pos: 4).kind, .quote)
        XCTAssertEqual(DocStorage.align(DocStorage.attributed(text.runs()), at: 4), .center)
        try text.setMark(from: 0, to: 1, mark: .color(color: .red), on: true)
        try text.setAlign(from: 0, to: 0, align: .left)
        try text.insertDivider(at: 0)
        XCTAssertEqual(text.runs().first?.attrs.object, .divider)
        let thread = Data((0..<16).map { UInt8($0) })
        let id = try text.addAnchor(from: 2, to: 3, thread: thread)
        XCTAssertEqual(id, "000102030405060708090a0b0c0d0e0f")
        check(text, storage)
        XCTAssertTrue(try text.undo())                     // the divider
        XCTAssertEqual(text.runs().first?.attrs.color, .red)
        check(text, storage)
    }

    /// Pasting from Word or Docs: marks, lists, a table, an unsafe link as text, one step of undo, the size limit.
    func testPasteFormattedText() throws {
        let text = DocTextStub(runs: [DocRun(text: "Start end\n", attrs: .plain)])
        let storage = DocStorage.attributed(text.runs())
        var bold = DocPaste.Run(text: "Bold"); bold.bold = true
        var link = DocPaste.Run(text: "site"); link.link = "https://zeyt.org"
        var bad = DocPaste.Run(text: "bad"); bad.link = "javascript:alert(1)"
        var red = DocPaste.Run(text: "red"); red.color = 0xFF0000
        let items: [DocPaste.Item] = [
            .paragraph(.init(runs: [bold, DocPaste.Run(text: " and "), link, DocPaste.Run(text: " "), bad, DocPaste.Run(text: " "), red])),
            .paragraph(.init(runs: [DocPaste.Run(text: "One")], block: DocBlock(kind: .bullet, depth: 0))),
            .table([["A", "B"], ["1", "2"]]),
            .paragraph(.init(runs: [DocPaste.Run(text: "After")])),
        ]
        let caret = try DocPaste.apply(items, to: text, from: 6, to: 6)
        check(text, storage)
        let plain = text.plainText()
        XCTAssertTrue(plain.hasPrefix("Start Bold and site bad red\nOne\n\u{FFFC}\nAfterend\n"), plain)
        let runs = text.runs()
        XCTAssertEqual(runs.first { $0.text == "Bold" }?.attrs.bold, true)
        XCTAssertEqual(runs.first { $0.text == "site" }?.attrs.link, "https://zeyt.org")
        XCTAssertEqual(runs.first { $0.text.contains("bad") }?.attrs.link, nil)
        XCTAssertEqual(runs.first { $0.text == "red" }?.attrs.color, .red)
        XCTAssertEqual(try text.blockAt(pos: 28).kind, .bullet)
        XCTAssertEqual(text.table(id: text.runs().compactMap { if case .table(let id)? = $0.attrs.object { return id } else { return nil } }.first ?? "")?.rows, 2)
        XCTAssertEqual(caret, UInt32(("Start Bold and site bad red\nOne\n\u{FFFC}\nAfter" as NSString).length))
        XCTAssertTrue(try text.undo())
        XCTAssertEqual(text.plainText(), "Start end\n")
        check(text, storage)
        let huge = [DocPaste.Item.paragraph(.init(runs: [DocPaste.Run(text: String(repeating: "x", count: DocPaste.maxBytes + 1))]))]
        XCTAssertThrowsError(try DocPaste.apply(huge, to: text, from: 0, to: 0))
        XCTAssertEqual(text.plainText(), "Start end\n")
    }

    /// lists: items join the list right above, levels count on their own, numbers come from the model,
    /// «Начать заново с 1» and «Продолжить нумерацию».
    func testListsByIdAndNumbers() throws {
        let text = DocTextStub(runs: [DocRun(text: "a\nb\nc\nnote\nd\n", attrs: .plain)])
        text.undoGroupingMs = 0
        let numbered = DocBlock(kind: .numbered, depth: 0)
        try text.setBlock(from: 0, to: 4, block: numbered)                  // a, b, c: one list
        XCTAssertEqual(text.listNumbers().map(\.number), [1, 2, 3])
        let list = try text.blockAt(pos: 0).list
        XCTAssertNotNil(list)
        XCTAssertEqual(try text.blockAt(pos: 4).list, list)
        try text.setBlock(from: 11, to: 11, block: numbered)                // d after a plain paragraph: a new list
        XCTAssertNotEqual(try text.blockAt(pos: 11).list, list)
        XCTAssertEqual(text.listNumbers().map(\.number), [1, 2, 3, 1])
        try text.continueList(at: 11)                                       // d continues a, b, c
        XCTAssertEqual(text.listNumbers().map(\.number), [1, 2, 3, 4])
        try text.restartList(at: 2)                                         // b and c start again; d, after «note», stays with a
        XCTAssertEqual(text.listNumbers().map(\.number), [1, 1, 2, 2])
        try text.setBlock(from: 4, to: 4, block: DocBlock(kind: .numbered, depth: 1))   // c one level down
        XCTAssertEqual(text.listNumbers().map(\.number), [1, 1, 1, 2])
        XCTAssertEqual(try text.blockAt(pos: 4).list, try text.blockAt(pos: 2).list)    // a level keeps the list
    }
}
