import XCTest
@testable import PairxChatCore

/// Core's reading of formatted text, with a platform half made of plain values: lists and their marker text,
/// headings by size, a table's cells, links without their blue, and HTML stripped of everything that loads.
final class DocPasteReaderTests: XCTestCase {
    private struct FakeFont { var bold = false, mono = false, size = 12.0 }
    private final class FakeTable {}
    private struct FakeStyle { var lists: [String] = []; var cell: (FakeTable, Int, Int)? = nil; var center = false }

    private let platform = DocPasteReader.Platform(
        font: { ($0 as? FakeFont).map { DocPasteReader.Font(bold: $0.bold, italic: false, mono: $0.mono, size: $0.size) } },
        rgb: { $0 as? UInt32 },
        paragraph: { value in
            guard let s = value as? FakeStyle else { return nil }
            return DocPasteReader.Paragraph(lists: s.lists, cell: s.cell.map { (ObjectIdentifier($0.0), $0.1, $0.2) }, align: s.center ? .center : .left)
        })

    func testReading() {
        let font = NSAttributedString.Key("NSFont"), style = NSAttributedString.Key("NSParagraphStyle")
        let link = NSAttributedString.Key("NSLink"), color = NSAttributedString.Key("NSColor")
        let text = NSMutableAttributedString()
        func add(_ s: String, _ a: [NSAttributedString.Key: Any]) { text.append(NSAttributedString(string: s, attributes: a)) }
        add("Title\n", [font: FakeFont(bold: true, size: 24)])
        add("Body ", [font: FakeFont()])
        add("bold", [font: FakeFont(bold: true)])
        add(" site", [font: FakeFont(), link: URL(string: "https://zeyt.org")!, color: UInt32(0x0563C1)])
        add("\n", [font: FakeFont()])
        add("\t•\tItem\n", [font: FakeFont(), style: FakeStyle(lists: ["{disc}"])])
        add("\t1.\tOne\n", [font: FakeFont(), style: FakeStyle(lists: ["{decimal}"])])
        let table = FakeTable()
        add("A\n", [font: FakeFont(), style: FakeStyle(cell: (table, 0, 0))])
        add("B\n", [font: FakeFont(), style: FakeStyle(cell: (table, 0, 1))])
        add("Centre\n", [font: FakeFont(), style: FakeStyle(center: true)])
        let items = DocPasteReader.items(text, platform: platform)
        guard items.count == 6 else { return XCTFail("\(items)") }
        if case .paragraph(let p) = items[0] { XCTAssertEqual(p.block.kind, .heading(level: 1)); XCTAssertFalse(p.runs[0].bold) } else { XCTFail() }
        if case .paragraph(let p) = items[1] {
            XCTAssertTrue(p.runs.first { $0.text == "bold" }?.bold ?? false)
            let site = p.runs.first { $0.text == " site" }
            XCTAssertEqual(site?.link, "https://zeyt.org")
            XCTAssertNil(site?.color)                                   // the link's own blue
        } else { XCTFail() }
        if case .paragraph(let p) = items[2] { XCTAssertEqual(p.block.kind, .bullet); XCTAssertEqual(p.text, "Item") } else { XCTFail() }
        if case .paragraph(let p) = items[3] { XCTAssertEqual(p.block.kind, .numbered); XCTAssertEqual(p.text, "One") } else { XCTFail() }
        XCTAssertEqual(items[4], .table([["A", "B"]]))
        if case .paragraph(let p) = items[5] { XCTAssertEqual(p.align, .center) } else { XCTFail() }
    }

    func testHTMLThatLoadsIsStripped() {
        let html = #"<p style="background:url(https://x.example/a.png)">Hi<img src="https://x.example/t.png"><link rel=stylesheet href="https://x.example/s.css"><script>fetch('https://x.example')</script><a href="https://zeyt.org">ok</a></p>"#
        let clean = DocPasteReader.sanitized(html)
        XCTAssertFalse(clean.contains("x.example"))
        XCTAssertTrue(clean.contains(#"href="https://zeyt.org""#))
    }
}
