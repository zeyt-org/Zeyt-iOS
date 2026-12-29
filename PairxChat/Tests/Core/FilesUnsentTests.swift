import XCTest
@testable import PairxChatCore

/// An earlier install's state that no longer opens («Файлы» after a reinstall): the unsent files are
/// kept for the person and put into «Файлы» as a folder of their own; the old state is set aside, never erased.
@MainActor final class FilesUnsentTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("FilesUnsentTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func write(_ path: String, in root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(path.utf8).write(to: url)
    }

    func testOnlyTheUnsentFilesAreKeptWithTheirPaths() throws {
        let place = dir.appendingPathComponent("place")
        try write("Отчёт.docx", in: place)
        try write("Проекты/план.txt", in: place)
        try write("Проекты/старое.txt", in: place)
        let unsent = FilesUnsent(folder: dir.appendingPathComponent("kept"))
        let copied = unsent.rescue(from: place) { !$0.lastPathComponent.hasPrefix("старое") }
        XCTAssertEqual(copied, 2)
        XCTAssertEqual(unsent.count, 2)
        XCTAssertEqual(unsent.items.map(\.lastPathComponent).sorted(), ["Отчёт.docx", "Проекты"])
        let plan = unsent.rescues[0].appendingPathComponent("Проекты/план.txt")
        XCTAssertEqual(try String(contentsOf: plan, encoding: .utf8), "Проекты/план.txt")
        // The place itself is left as it was: copied, not moved.
        XCTAssertTrue(FileManager.default.fileExists(atPath: place.appendingPathComponent("Проекты/план.txt").path))
        // Nothing unsent: nothing kept, no empty folder.
        XCTAssertEqual(FilesUnsent(folder: dir.appendingPathComponent("none")).rescue(from: place) { _ in false }, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("none").path))
    }

    func testTheOldStateIsMovedAsideDatedNotErasedAndOnlyTheLastIsKept() throws {
        let space = dir.appendingPathComponent("Files")
        try write("work/provider.db", in: space)
        let first = try XCTUnwrap(FilesUnsent.setAside(space: space, now: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: space.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.appendingPathComponent("work/provider.db").path))
        XCTAssertTrue(first.lastPathComponent.hasPrefix("Files set aside "))
        // Nothing there: nothing to move.
        XCTAssertNil(try FilesUnsent.setAside(space: space))
        try write("work/provider.db", in: space)
        let second = try XCTUnwrap(FilesUnsent.setAside(space: space, now: Date(timeIntervalSince1970: 1_800_000_100)))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path), "an older set-aside goes: one is kept")
    }

    /// The Mac: what the system handed over at removing the place with `.preserveDirtyUserData` is kept with its paths,
    /// and the old state is moved aside, both in one step; a second set-aside keeps the files of the first.
    func testTheMacKeepsWhatTheSystemPreservedAndSetsTheStateAside() throws {
        let preserved = dir.appendingPathComponent("preserved")
        try write("Отчёт.docx", in: preserved)
        try write("Проекты/план.txt", in: preserved)
        let space = dir.appendingPathComponent("Files")
        try write("work/provider.db", in: space)
        let unsent = FilesUnsent(folder: dir.appendingPathComponent("kept"))
        let kept = try unsent.setAsideEarlier(preserved: preserved, space: space, now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(kept, 2)
        XCTAssertEqual(unsent.count, 2)
        XCTAssertEqual(try String(contentsOf: unsent.rescues[0].appendingPathComponent("Проекты/план.txt"), encoding: .utf8), "Проекты/план.txt")
        XCTAssertFalse(FileManager.default.fileExists(atPath: preserved.path), "moved, and the system's folder emptied away")
        XCTAssertFalse(FileManager.default.fileExists(atPath: space.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("Files set aside 2027-01-15 08.00.00/work/provider.db").path))
        // Nothing preserved the next time: the state still goes aside, the files kept before stay.
        try write("work/provider.db", in: space)
        XCTAssertEqual(try unsent.setAsideEarlier(preserved: nil, space: space, now: Date(timeIntervalSince1970: 1_800_000_100)), 0)
        XCTAssertEqual(unsent.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: space.path))
        // An empty folder from the system keeps nothing and leaves no empty rescue.
        let empty = dir.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertEqual(unsent.keep(preserved: empty), 0)
        XCTAssertEqual(unsent.rescues.count, 1)
    }

    func testTheKeptFilesGoIntoAFolderOfTheirOwnThenTheCopiesGo() async throws {
        let place = dir.appendingPathComponent("place")
        try write("Отчёт.docx", in: place)
        let unsent = FilesUnsent(folder: dir.appendingPathComponent("kept"))
        unsent.rescue(from: place) { _ in true }
        let store = FilesStore(preview: true, backend: FilesDemo(), unsent: unsent)
        store.refresh()
        for _ in 0..<300 where store.loading { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertEqual(store.unsentFiles, 1)
        XCTAssertTrue(store.showsUnsent)
        let before = store.attention
        // A card, not a question: the line does not ask for a decision.
        if case .decide = store.line { XCTFail("the unsent card is not a decision") }
        let placed = await store.placeUnsent()
        XCTAssertTrue(placed)
        XCTAssertEqual(store.unsentFiles, 0)
        XCTAssertFalse(store.showsUnsent)
        XCTAssertEqual(store.attention, before - 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: unsent.folder.path))
        for _ in 0..<300 where store.entry("\(Strings.Files.unsentFolder)/Отчёт.docx") == nil { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertNotNil(store.entry("\(Strings.Files.unsentFolder)/Отчёт.docx"))
    }

    func testLaterHidesTheCardAndNothingIsPutBeforeThisIPhoneIsIn() async throws {
        let place = dir.appendingPathComponent("place")
        try write("a.txt", in: place)
        let unsent = FilesUnsent(folder: dir.appendingPathComponent("kept"))
        unsent.rescue(from: place) { _ in true }
        let store = FilesStore(preview: true, backend: FilesDemo(), unsent: unsent)
        let early = await store.placeUnsent()
        XCTAssertFalse(early, "not ready yet: nothing is put")
        XCTAssertEqual(unsent.count, 1)
        store.refresh()
        for _ in 0..<300 where store.loading { try await Task.sleep(nanoseconds: 1_000_000) }
        store.laterUnsent()
        XCTAssertFalse(store.showsUnsent)
        XCTAssertEqual(unsent.count, 1, "«Позже» keeps the files")
    }
}
