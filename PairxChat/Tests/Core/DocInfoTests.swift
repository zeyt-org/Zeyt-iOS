import XCTest
@testable import PairxChatCore

/// words, characters, without spaces and paragraphs, objects left out.
final class DocInfoTests: XCTestCase {
    func testCounts() {
        let info = DocInfo("Квартальный отчёт\nВыручка выросла на 12 %.\n\u{FFFC}\n\n")
        XCTAssertEqual(info.words, 6)
        XCTAssertEqual(info.paragraphs, 2)
        XCTAssertEqual(info.characters, "Квартальный отчёт".count + "Выручка выросла на 12 %.".count)
        XCTAssertEqual(info.withoutSpaces, info.characters - 5)
    }
}
