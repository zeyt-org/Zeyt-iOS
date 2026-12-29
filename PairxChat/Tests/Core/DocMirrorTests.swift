import XCTest
@testable import PairxChatCore

/// The editor lives only by the model's deltas: a mirror fed by `takeChanges` must stay equal to the
/// model, its own edits applied by the text view and the rest from the deltas.
final class DocMirrorTests: XCTestCase {
    /// What the text view holds: text and attributes per unit, as the editor's bridge keeps them.
    private struct Mirror {
        var units: [UInt16]
        var attrs: [DocAttrs]
        init(_ doc: DocTextStub) {
            units = []; attrs = []
            for run in doc.runs() { for u in run.text.utf16 { units.append(u); attrs.append(run.attrs) } }
        }
        /// Restyled ranges are re-read after the whole batch, moved through the deltas that came after them.
        mutating func apply(_ changes: [DocTextChange], doc: DocTextStub) {
            var restyle: [Range<Int>] = []
            for change in changes {
                guard case .text(_, let ops) = change else { continue }
                var at = 0
                for op in ops {
                    switch op {
                    case .retain(let n, let restyled):
                        if restyled { restyle.append(at..<(at + Int(n))) }
                        at += Int(n)
                    case .delete(let n):
                        let gone = at..<(at + Int(n))
                        units.removeSubrange(gone); attrs.removeSubrange(gone)
                        restyle = restyle.map { r in
                            func move(_ x: Int) -> Int { x <= gone.lowerBound ? x : max(gone.lowerBound, x - gone.count) }
                            return move(r.lowerBound)..<move(r.upperBound)
                        }
                    case .insert(let text, let a):
                        let u = Array(text.utf16)
                        units.insert(contentsOf: u, at: at); attrs.insert(contentsOf: Array(repeating: a, count: u.count), at: at)
                        restyle = restyle.map { r in
                            (r.lowerBound >= at ? r.lowerBound + u.count : r.lowerBound)..<(r.upperBound > at ? r.upperBound + u.count : r.upperBound)
                        }
                        at += u.count
                    }
                }
            }
            for r in restyle where !r.isEmpty {
                let runs = (try? doc.runsIn(from: UInt32(r.lowerBound), to: UInt32(r.upperBound))) ?? []
                var i = r.lowerBound
                for run in runs { for _ in run.text.utf16 { attrs[i] = run.attrs; i += 1 } }
            }
        }
        func same(as doc: DocTextStub) -> Bool { units == Array(doc.plainText().utf16) && attrs == Mirror(doc).attrs }
    }

    func testTypingUndoAndRemoteKeepTheMirror() throws {
        // Every kind of change in one batch, then undo and redo across a co-author's text.
        let doc = DocTextStub()
        doc.undoGroupingMs = 0
        var mirror = Mirror(doc)
        try doc.replace(from: 0, to: 0, text: "Hello")
        try doc.setBlock(from: 0, to: 0, block: DocBlock(kind: .heading(level: 1), depth: 0))
        try doc.replace(from: 5, to: 5, text: "\nworld")
        try doc.setMark(from: 6, to: 11, mark: .bold, on: true)
        try doc.remote { try $0.replace(from: 0, to: 0, text: "Anna: ") }
        mirror.apply(doc.takeChanges(), doc: doc)
        XCTAssertTrue(mirror.same(as: doc))
        XCTAssertEqual(doc.plainText(), "Anna: Hello\nworld\n")

        // Undo takes back own edits only: Anna's words stay.
        while try doc.undo() {}
        mirror.apply(doc.takeChanges(), doc: doc)
        XCTAssertEqual(doc.plainText(), "Anna: \n")
        XCTAssertTrue(mirror.same(as: doc))
        while try doc.redo() {}
        mirror.apply(doc.takeChanges(), doc: doc)
        XCTAssertEqual(doc.plainText(), "Anna: Hello\nworld\n")
        XCTAssertTrue(mirror.same(as: doc))

        // A table and its normalisation reach the mirror by deltas too.
        let id = try doc.insertTable(at: 0, rows: 2, cols: 2)
        try doc.replace(from: 1, to: 1, text: "x")
        try doc.cellReplace(id: id, row: 0, col: 0, from: 0, to: 0, text: "Sum")
        mirror.apply(doc.takeChanges(), doc: doc)
        XCTAssertTrue(mirror.same(as: doc))
    }
}
