import XCTest
@testable import PairxChatCore

final class DocumentKindTests: XCTestCase {
    func testKindByName() {
        XCTAssertEqual(DocumentKind.of(name: "Line-up.PDF"), .pdf)
        XCTAssertEqual(DocumentKind.of(name: "notes.txt"), .text(monospaced: false))
        XCTAssertEqual(DocumentKind.of(name: "server.log"), .text(monospaced: true))
        XCTAssertEqual(DocumentKind.of(name: "Отчёт.docx"), .office)
        XCTAssertEqual(DocumentKind.of(name: "table.xlsx"), .office)
        XCTAssertEqual(DocumentKind.of(name: "scan.jpeg"), .image)
        XCTAssertEqual(DocumentKind.of(name: "archive.zip"), .other)
        XCTAssertEqual(DocumentKind.of(name: "page.html"), .other)
        XCTAssertEqual(DocumentKind.of(name: "no extension"), .other)
    }

    func testLargeFilesAreLeftToTheSystem() {
        XCTAssertEqual(DocumentKind.of(name: "big.log", size: DocumentKind.textLimit + 1), .other)
        XCTAssertEqual(DocumentKind.of(name: "big.png", size: DocumentKind.imageLimit + 1), .other)
        XCTAssertEqual(DocumentKind.of(name: "big.png", size: DocumentKind.imageLimit), .image)
        XCTAssertEqual(DocumentKind.of(name: "big.pdf", size: 900_000_000), .pdf)
    }

    func testDecodesUTF8WithAndWithoutMark() {
        XCTAssertEqual(DocumentText.decode(Data("Привет".utf8)), "Привет")
        XCTAssertEqual(DocumentText.decode(Data([0xEF, 0xBB, 0xBF]) + Data("Привет".utf8)), "Привет")
        XCTAssertNil(DocumentText.decode(Data()))
    }

    func testDecodesWindowsCyrillicAndUTF16() {
        let text = "Расписание занятий на неделю: понедельник, вторник, среда."
        XCTAssertEqual(DocumentText.decode(text.data(using: .windowsCP1251)!), text)
        XCTAssertEqual(DocumentText.decode(text.data(using: .utf16)!), text)
    }

    func testPageEscapesTheText() {
        let page = DocumentText.page("<script>alert(1)</script> & co", monospaced: true, size: 120, background: "#fff", ink: "#000")
        XCTAssertTrue(page.contains("&lt;script&gt;alert(1)&lt;/script&gt; &amp; co"))
        XCTAssertFalse(page.contains("<script>"))
        XCTAssertTrue(page.contains("font-size: 120%"))
        XCTAssertTrue(page.contains("ui-monospace"))
    }
}
