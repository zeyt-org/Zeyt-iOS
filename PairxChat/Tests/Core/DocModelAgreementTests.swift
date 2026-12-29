import XCTest
@testable import PairxChatCore

/// The demonstration's stand-in and the real model (ZeytDocs' DocText) answer the same edits the same way: text,
/// kinds, marks, list numbers, the normalisation next to a table and undo. If they part, the demonstration shows a
/// document the app would not.
final class DocModelAgreementTests: XCTestCase {
    private func edits(_ text: DocTextModel) throws {
        try text.replace(from: 0, to: 0, text: "Title\nOne\nTwo\nThree\nplain")
        try text.setBlock(from: 0, to: 0, block: DocBlock(kind: .heading(level: 1), depth: 0))
        try text.setBlock(from: 6, to: 14, block: DocBlock(kind: .numbered, depth: 0))
        try text.setMark(from: 6, to: 9, mark: .bold, on: true)
        try text.restartList(at: 10)
        try text.continueList(at: 10)
        _ = try text.insertTable(at: 20, rows: 2, cols: 2)  // at the start of «plain»
        try text.replace(from: 21, to: 21, text: "x")      // right after the table: a paragraph of its own
        let picture = DocImageRef(blob: "b", mime: "image/png", width: 10, height: 10, alt: "")
        _ = try text.insertImage(at: 3, image: picture)          // inside «Title»: split around it
        _ = try text.insertImage(at: 0, image: picture)          // at a paragraph's start
        _ = try text.insertImage(at: 12, image: picture)         // inside a numbered item: the list's attachment
    }

    private func summary(_ text: DocTextModel) -> String {
        let blocks = text.runs().compactMap { $0.attrs.block.map { "\($0.kind):\($0.depth):\($0.list == nil ? "-" : "L")" } }.joined(separator: ",")
        let bold = text.runs().filter(\.attrs.bold).map(\.text).joined(separator: "|")
        let numbers = text.listNumbers().map { "\($0.at):\($0.number)" }.joined(separator: ",")
        return [text.plainText(), blocks, bold, numbers].joined(separator: " / ")
    }

    func testATableGoesOnlyAtAParagraphStart() throws {
        let model = try DocText.create(peer: docNewPeer()), stub = DocTextStub()
        for text in [model, stub] as [DocTextModel] {
            try text.replace(from: 0, to: 0, text: "abc")
            XCTAssertThrowsError(try text.insertTable(at: 1, rows: 2, cols: 2))
        }
    }

    func testTheStandInAgreesWithTheModel() throws {
        let model = try DocText.create(peer: docNewPeer())
        let stub = DocTextStub()
        try edits(model)
        try edits(stub)
        XCTAssertEqual(summary(stub), summary(model))
        // Undo takes back the last own edit in both.
        model.setUndoGroupingMs(ms: 0)
        stub.undoGroupingMs = 0
        try model.replace(from: 0, to: 0, text: "A")
        try stub.replace(from: 0, to: 0, text: "A")
        XCTAssertTrue(try model.undo())
        XCTAssertTrue(try stub.undo())
        XCTAssertEqual(stub.plainText(), model.plainText())
    }

    /// A paste at the very end (after the text's last «\n», where a caret on the empty last line stands) puts its
    /// marks on the pasted words, as the model puts the words before that «\n» (the iPhone engineer, 03.12).
    func testPasteAtTheVeryEnd() throws {
        for text in [try DocText.create(peer: 7) as DocTextModel, DocTextStub()] {
            var bold = DocPaste.Run(text: "grew")
            bold.bold = true
            let items: [DocPaste.Item] = [.paragraph(DocPaste.Paragraph(runs: [DocPaste.Run(text: "Rev "), bold], block: .paragraph, align: .left))]
            _ = try DocPaste.apply(items, to: text, from: text.lengthUtf16(), to: text.lengthUtf16())
            XCTAssertEqual(text.plainText(), "Rev grew\n", "\(type(of: text))")
            XCTAssertEqual(text.runs().filter(\.attrs.bold).map(\.text).joined(), "grew", "\(type(of: text))")
        }
    }
}
