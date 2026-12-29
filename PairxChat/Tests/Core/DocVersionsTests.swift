import XCTest
@testable import PairxChatCore

/// «Прежние версии» shared by both editors: days and named ones, labels, changes with their authors,
/// restore as one step of undo, names on one line.
@MainActor final class DocVersionsTests: XCTestCase {
    func testListChangesRestoreAndNames() throws {
        let (text, _) = DocDemo.make()
        text.undoGroupingMs = 0
        let now = Date()
        let versions = DocVersions(source: DocDemoVersions(text: text, now: now))
        let sections = versions.sections(now: now)
        XCTAssertTrue(sections.first?.items.allSatisfy { $0.name != nil } ?? false)     // named first
        XCTAssertTrue(versions.items.first?.isCurrent ?? false)
        XCTAssertNotNil(versions.items.first { $0.snapshotAuthor != nil })
        // The chosen one (the newest earlier version): its changes are Boris's words, nothing else.
        versions.showChanges = true
        let changed = versions.changes.filter { $0.mark != .kept }
        XCTAssertFalse(changed.isEmpty)
        XCTAssertTrue(changed.allSatisfy { $0.author == DocDemo.boris })
        // a sentence deleted from its paragraph stays there, struck through, whole — not among the next one's words.
        let deleted = changed.filter { $0.mark == .deleted }.map(\.text)
        let board = DocDemo.boardPhrase.trimmingCharacters(in: .whitespaces)
        XCTAssertTrue(deleted.contains { $0.contains(board) && !$0.contains("\n") }, "\(deleted)")
        // Added: the goal's paragraph, the heading's word and the list's number, each in its own place.
        XCTAssertGreaterThanOrEqual(changed.filter { $0.mark == .inserted }.count, 3)
        // Restore: the document becomes that version; one undo brings the present back.
        let before = text.plainText()
        try versions.restore()
        XCTAssertNotEqual(text.plainText(), before)
        XCTAssertTrue(try text.undo())
        XCTAssertEqual(text.plainText(), before)
        // Names: one line, 1–128 characters.
        XCTAssertEqual(DocVersions.cleanName("  До\ncовета "), "До cовета")
        XCTAssertNil(DocVersions.cleanName("   "))
        XCTAssertNil(DocVersions.cleanName(String(repeating: "я", count: 129)))
        try versions.name("Итог")
        XCTAssertEqual(versions.selectedItem?.name, "Итог")
        try versions.name(nil)
        XCTAssertNil(versions.selectedItem?.name)
    }
}
