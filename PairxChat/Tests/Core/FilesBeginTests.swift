import XCTest
@testable import PairxChatCore

/// Turning «Файлы» on without the code: a later device of the person waits to be
/// let in, the recovery code the second way; the device that makes the storage owes the code until it seals the
/// person's key for it — also after the app is closed. As Android's fe7a9c1de.
@MainActor final class FilesBeginTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() async throws { defaults = UserDefaults(suiteName: "FilesBeginTests-\(UUID().uuidString)") }

    /// The extension's answers one by one; the last repeats.
    private func phases(_ list: [FilesPhase]) -> () async -> FilesPhase {
        var left = list
        return { left.count > 1 ? left.removeFirst() : left[0] }
    }
    private func run(_ list: [FilesPhase], tries: Int = 60) async -> FilesEnableResult {
        await FilesBegin.run(defaults: defaults, tries: tries, phase: phases(list), pause: {})
    }

    func testALaterDeviceWaitsAndOwesNoCode() async {
        let result = await run([.joining, .joining, .waiting(code: true)])
        XCTAssertEqual(result, .waiting)
        XCTAssertFalse(FilesBegin.owed(defaults))
    }

    /// A device without a copy for the code still waits: the code is offered, the storage answers «no copy» later.
    func testALaterDeviceWaitsAlsoWithoutACopyForTheCode() async {
        let result = await run([.joining, .waiting(code: false)])
        XCTAssertEqual(result, .waiting)
        XCTAssertFalse(FilesBegin.owed(defaults))
    }

    func testTheFirstDeviceOwesTheCodeUntilItSeals() async {
        let result = await run([.joining, .ready])
        XCTAssertEqual(result, .first)
        // Kept in the app's defaults: the app closed on the code's step is asked again on its next launch.
        XCTAssertTrue(FilesBegin.owed(defaults))
        // A phase read later that says «ready» does not pay it.
        FilesBegin.saw(.ready, defaults: defaults)
        XCTAssertTrue(FilesBegin.owed(defaults))
        FilesBegin.paid(defaults)
        XCTAssertFalse(FilesBegin.owed(defaults))
    }

    /// Not allowed in the Files app yet: on, and nothing known — the debt stays until the iPhone is seen waiting.
    func testAPlaceNotAllowedYetKeepsTheDebtUntilSeenWaiting() async {
        let result = await run([.hidden])
        XCTAssertEqual(result, .hidden)
        XCTAssertTrue(FilesBegin.owed(defaults))
        FilesBegin.saw(.waiting(code: true), defaults: defaults)
        XCTAssertFalse(FilesBegin.owed(defaults))
    }

    /// Phases that each take long (the extension does not answer, every ask waits out its time): turning on gives up
    /// after its limit, not after sixty such asks.
    func testSlowAnswersGiveUpWithinTheLimit() async {
        var clock = Date(timeIntervalSince1970: 0), asked = 0
        let result = await FilesBegin.run(defaults: defaults, tries: 60, limit: 180, now: { clock },
                                          phase: { asked += 1; clock += 35; return .joining }, pause: {})
        XCTAssertEqual(result, .failed)
        XCTAssertEqual(asked, 6)
    }

    func testNoAnswerIsAFailureNotAWait() async {
        var asked = 0
        let result = await FilesBegin.run(defaults: defaults, tries: 5, phase: { asked += 1; return .joining }, pause: {})
        XCTAssertEqual(result, .failed)
        XCTAssertEqual(asked, 5)
        let off = await run([.off])
        XCTAssertEqual(off, .failed)
    }

    /// «Включить снова» after removal: a new device — whatever the earlier turn-on owed, it waits like any later one.
    func testTurnedOnAgainAfterRemovalWaitsAsANewDevice() async {
        _ = await run([.ready])
        XCTAssertTrue(FilesBegin.owed(defaults))
        let result = await run([.joining, .waiting(code: true)])
        XCTAssertEqual(result, .waiting)
        XCTAssertFalse(FilesBegin.owed(defaults))
    }

    /// The store's side, on the demonstration: «Продолжить» makes the storage there, and the code pays the debt.
    func testTheStorePassesTheDebtThrough() async {
        let store = FilesStore(preview: true, backend: FilesDemo())
        XCTAssertFalse(store.codeOwed)
        let begun = await store.begin()
        XCTAssertEqual(begun, .first)
        XCTAssertTrue(store.codeOwed)
        let sealed = await store.enable(code: "ABCD")
        XCTAssertEqual(sealed, .ready)
        XCTAssertFalse(store.codeOwed)
    }
}
