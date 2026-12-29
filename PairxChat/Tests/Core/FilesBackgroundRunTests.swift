import XCTest
@testable import PairxChatCore

/// The app's one background refresh: «Файлы»' step, then Docs', in one time; the task ends exactly once.
@MainActor final class FilesBackgroundRunTests: XCTestCase {
    func testStepsRunInOrderEachAfterThePreviousIsDoneAndTheTaskEndsOnce() {
        var log: [String] = []
        var ends: [Bool] = []
        var finishFiles: (() -> Void)?
        let run = FilesBackgroundRun { ends.append($0) }
        run.start([
            { _, done in log.append("files"); finishFiles = done },
            { _, done in log.append("docs"); done() },
        ])
        XCTAssertEqual(log, ["files"], "Docs wait for «Файлы»' own step")
        XCTAssertTrue(ends.isEmpty)
        finishFiles?()
        XCTAssertEqual(log, ["files", "docs"])
        XCTAssertEqual(ends, [true])
        // A late or second `done` changes nothing.
        finishFiles?()
        run.cancel()
        XCTAssertEqual(log, ["files", "docs"])
        XCTAssertEqual(ends, [true])
    }

    func testTimeTakenBackStopsTheRunningStepSkipsTheRestAndEndsOnce() {
        var log: [String] = []
        var ends: [Bool] = []
        var finishDocs: (() -> Void)?
        let run = FilesBackgroundRun { ends.append($0) }
        run.start([
            { _, done in log.append("files"); done() },
            { run, done in log.append("docs"); run.onCancel { log.append("docs stopped") }; finishDocs = done },
            { _, done in log.append("tables"); done() },
        ])
        XCTAssertEqual(log, ["files", "docs"])
        run.cancel()
        XCTAssertTrue(run.cancelled)
        XCTAssertEqual(log, ["files", "docs", "docs stopped"])
        XCTAssertEqual(ends, [false])
        // Docs ending after the time was taken back neither starts the next step nor ends the task again.
        finishDocs?()
        run.cancel()
        XCTAssertEqual(log, ["files", "docs", "docs stopped"])
        XCTAssertEqual(ends, [false])
    }

    func testAStepDoneIsNotStoppedByALaterCancel() {
        var log: [String] = []
        var ends: [Bool] = []
        let run = FilesBackgroundRun { ends.append($0) }
        run.start([
            { run, done in run.onCancel { log.append("files stopped") }; done() },
            { _, _ in log.append("docs") },
        ])
        run.cancel()
        XCTAssertEqual(log, ["docs"])
        XCTAssertEqual(ends, [false])
    }

    func testNoStepsEndsAtOnce() {
        var ends: [Bool] = []
        FilesBackgroundRun { ends.append($0) }.start([])
        XCTAssertEqual(ends, [true])
    }
}
