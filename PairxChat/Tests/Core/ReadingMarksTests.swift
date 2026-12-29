import XCTest
@testable import PairxChatCore

@MainActor final class ReadingMarksTests: XCTestCase {
    func testAPlaceSurvivesARelaunchAndIsForgottenAtTheBottom() {
        let storage = MemoryHistoryStorage()
        let marks = ReadingMarks(account: "a", storage: storage)
        let scope = ReadingMarks.scope(conversation: "201", thread: nil)
        marks.set(scope, ReadingMark(message: "901", offset: 42))
        marks.set(ReadingMarks.scope(conversation: "201", thread: "905"), ReadingMark(message: "906", offset: 0))
        let again = ReadingMarks(account: "a", storage: storage)
        XCTAssertEqual(again.mark(scope)?.message, "901")
        XCTAssertEqual(again.mark(scope)?.offset, 42)
        XCTAssertEqual(again.mark("201/905")?.message, "906", "a thread keeps its own place")
        XCTAssertNil(ReadingMarks(account: "b", storage: storage).mark(scope), "another account sees none")
        again.set(scope, nil)
        XCTAssertNil(ReadingMarks(account: "a", storage: storage).mark(scope))
    }
    func testOnlyTheNewestPlacesAreKept() {
        let marks = ReadingMarks(account: "a", storage: MemoryHistoryStorage())
        for i in 0...ReadingMarks.maxItems { marks.set("\(i)", ReadingMark(message: "9\(i)", offset: 0, at: Double(i))) }
        XCTAssertNil(marks.mark("0"), "the oldest goes")
        XCTAssertNotNil(marks.mark("\(ReadingMarks.maxItems)"))
    }
    func testSigningOutErasesThePlaces() {
        let storage = MemoryHistoryStorage()
        ReadingMarks(account: "a", storage: storage).set("201", ReadingMark(message: "901", offset: 0))
        LocalData.erase(account: "a", documents: FileManager.default.temporaryDirectory, history: storage)
        XCTAssertNil(ReadingMarks(account: "a", storage: storage).mark("201"))
    }
}
