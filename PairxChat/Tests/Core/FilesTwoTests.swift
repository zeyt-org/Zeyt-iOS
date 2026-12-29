import XCTest
@testable import PairxChatCore

/// «Две версии»: the cards, «Позже», the words of devices and people, the choice.
@MainActor final class FilesTwoTests: XCTestCase {
    private func ready() async -> (FilesTwoStore, FilesStore, UserDefaults) {
        let defaults = UserDefaults(suiteName: "files-two-\(UUID().uuidString)")!
        let shares = FilesShareStore(preview: true, backend: FilesShareDemo())
        shares.refresh()
        await settle { !shares.loading }
        let files = FilesStore(preview: true, backend: FilesDemo(two: true))
        let two = FilesTwoStore(backend: FilesTwoDemo(), files: files, shares: shares, defaults: defaults)
        await two.refresh()
        return (two, files, defaults)
    }
    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<300 { if condition() { return }; await Task.yield(); try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(condition(), "asynchronous state did not settle")
    }

    func testOwnFilesSpeakOfDevicesAndASharedFolderOfPeople() async {
        let (two, _, _) = await ready()
        XCTAssertEqual(two.pairs.count, 2)
        let notes = two.pairs[0], budget = two.pairs[1]
        XCTAssertFalse(two.isShared(notes))
        XCTAssertEqual(two.copyDevice(notes), Strings.Files.demoTwoDevice)
        XCTAssertEqual(two.source(notes.copy, notes), Strings.Files.demoTwoDevice)
        XCTAssertEqual(two.source(notes.original, notes), Strings.Files.thisIphoneTitle)
        XCTAssertEqual(two.note(notes), Strings.Files.twoNoteDevices(Strings.Files.twoOnThisIphone, Strings.Files.demoTwoDevice))
        XCTAssertTrue(two.isShared(budget))
        XCTAssertEqual(two.source(budget.copy, budget), Strings.Files.you)
        XCTAssertEqual(two.sides(budget).map(\.item), [budget.original.item, budget.copy.item], "the earlier change first")
        XCTAssertTrue(two.canChoose(budget), "«Проекты» is «Правка»")
        XCTAssertEqual(two.marked.count, 4)
        XCTAssertEqual(two.copies, Set([notes.copy.entry!, budget.copy.entry!]))
    }

    func testLaterHidesTheCardUntilAVersionChangesAndAttentionCountsTheShown() async {
        let (two, files, defaults) = await ready()
        XCTAssertEqual(files.attention, 2)
        two.hide(two.pairs[0])
        XCTAssertEqual(two.shown.map(\.id), [two.pairs[1].id])
        XCTAssertEqual(files.attention, 1)
        // Kept across launches.
        let again = FilesTwoStore(backend: FilesTwoDemo(), files: files, shares: FilesShareStore(preview: true, backend: FilesShareDemo()), defaults: defaults)
        await again.refresh()
        XCTAssertEqual(again.shown.count, 1)
    }

    func testKeepingOneRemovesThePairAndSaysWhichWasKept() async {
        let (two, files, _) = await ready()
        let notes = two.pairs[0]
        let answer = await two.keep(notes, notes.copy)
        XCTAssertEqual(answer, .done)
        XCTAssertEqual(two.pairs.map(\.id), ["demo-two-2c"])
        XCTAssertEqual(two.notice?.text, Strings.Files.twoKeptCopy(Strings.Files.demoTwoDevice))
        XCTAssertEqual(two.notice?.undo, .previousVersion(entry: notes.original.entry!))
        XCTAssertEqual(files.attention, 1)
        let budget = two.pairs[0]
        _ = await two.keep(budget, nil)
        XCTAssertNil(two.notice.flatMap { $0.text == Strings.Files.twoKeptCopy(Strings.Files.demoTwoDevice) ? nil : $0 }, "«Оставить обе» tells nothing new")
        XCTAssertTrue(two.pairs.isEmpty)
    }

    /// A choice without an answer in time: the pair is not taken as decided, the capsule says the result is not known.
    func testAChoiceWithoutAnAnswerSaysTheResultIsNotKnown() async {
        let defaults = UserDefaults(suiteName: "files-two-\(UUID().uuidString)")!
        let shares = FilesShareStore(preview: true, backend: FilesShareDemo())
        let files = FilesStore(preview: true, backend: FilesDemo(two: true))
        let demo = FilesTwoDemo()
        let two = FilesTwoStore(backend: demo, files: files, shares: shares, defaults: defaults)
        await two.refresh()
        demo.unanswered = true
        let notes = two.pairs[0]
        let answer = await two.keep(notes, notes.copy)
        XCTAssertEqual(answer, .unanswered)
        XCTAssertEqual(two.notice?.text, Strings.Files.unanswered)
        XCTAssertNil(two.notice?.undo)
        XCTAssertEqual(two.pairs.count, 2, "the pairs as the engine has them, read again")
    }
}
