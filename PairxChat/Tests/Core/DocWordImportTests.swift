import XCTest
@testable import PairxChatCore

/// «Редактировать в Zeyt»: the sheet's lines in the table's order, the importer's failures as one line each,
/// and a Word file of the core's own export read back.
final class DocWordImportTests: XCTestCase {
    func testLinesWhereTextIsLostComeFirst() {
        let lines = DocWordImport.lines([.textFormatting, .footnotes, .trackedChanges, .taskLists, .nestedTables, .formFields])
        XCTAssertEqual(lines, [Strings.DocsImport.simplifiedTrackedChanges, Strings.DocsImport.simplifiedFormFields,
                               Strings.DocsImport.simplifiedNestedTables, Strings.DocsImport.simplifiedFootnotes,
                               Strings.DocsImport.simplifiedTextFormatting, Strings.DocsImport.simplifiedTaskLists])
        XCTAssertTrue(DocWordImport.lines([]).isEmpty)
    }

    func testNotAWordFileIsOneLine() {
        guard case .failure(let error) = DocWordImport.read(Data("not a zip at all".utf8)) else { return XCTFail("read") }
        XCTAssertFalse(error.line.isEmpty)
    }

    func testOwnExportReadsBack() throws {
        let text = try DocText.create(peer: 7)
        try text.replace(from: 0, to: 0, text: "Квартальный отчёт\nВыручка выросла на 12 %.")
        let exported = try text.docxExport(images: [:], comments: [])
        guard case .success(let read) = DocWordImport.read(exported.bytes) else { return XCTFail("read back") }
        let copy = try DocText.createFrom(state: read.seed.state, peer: read.seed.peer)
        XCTAssertTrue(copy.plainText().contains("Выручка выросла на 12 %."))
    }
}
