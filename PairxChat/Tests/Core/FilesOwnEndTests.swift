import XCTest
@testable import PairxChatCore

/// «Отключить» or signing out here, then the extension's late mark of a removal (Mac): not a removal by
/// another device — nothing is said, the files kept for the person are not erased; once on again, a mark is one.
final class FilesOwnEndTests: XCTestCase {
    func testAMarkAfterThisIPhonesOwnEndingIsNotARemoval() {
        let defaults = UserDefaults(suiteName: "FilesOwnEndTests-\(UUID().uuidString)")!
        XCTAssertTrue(FilesOwnEnd.isRemoval(marked: true, defaults: defaults), "removed by another device")
        XCTAssertFalse(FilesOwnEnd.isRemoval(marked: false, defaults: defaults))
        FilesOwnEnd.began(defaults)
        XCTAssertFalse(FilesOwnEnd.isRemoval(marked: true, defaults: defaults), "the person's own «Отключить»")
        FilesOwnEnd.cleared(defaults)
        XCTAssertTrue(FilesOwnEnd.isRemoval(marked: true, defaults: defaults), "on again: a removal is another device's")
    }

    /// The app killed between the note and the keys going: «Файлы» are still on here, so a removal by another device
    /// is one (a stolen phone is erased); while the ending runs in this process, the mark is its own.
    func testTheNoteCountsOnlyOnceTheKeysAreGoneOrWhileTheEndingRuns() {
        let defaults = UserDefaults(suiteName: "FilesOwnEndTests-\(UUID().uuidString)")!
        FilesOwnEnd.began(defaults)
        XCTAssertTrue(FilesOwnEnd.isRemoval(marked: true, defaults: defaults, keys: true), "keys still here, no ending running")
        XCTAssertFalse(FilesOwnEnd.isRemoval(marked: true, defaults: defaults, keys: true, ending: true))
        XCTAssertFalse(FilesOwnEnd.isRemoval(marked: true, defaults: defaults, keys: false))
    }
}
