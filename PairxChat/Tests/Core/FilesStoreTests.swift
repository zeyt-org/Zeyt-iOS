import XCTest
@testable import PairxChatCore

/// «Файлы» on the iPhone over the demonstration's files.
@MainActor final class FilesStoreTests: XCTestCase {
    private func ready() async -> FilesStore {
        let store = FilesStore(preview: true, backend: FilesDemo())
        store.refresh()
        await settle { !store.loading }
        return store
    }
    private var docs: String { Strings.Files.demoDocuments }
    private var photos: String { Strings.Files.demoPhotos }
    private var projects: String { Strings.Files.demoProjects }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<300 { if condition() { return }; await Task.yield(); try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(condition(), "asynchronous state did not settle")
    }

    func testFoldersFirstThenNamesAndTheTopHoldsWhatIsThere() async {
        let store = await ready()
        XCTAssertEqual(store.phase, .ready)
        let folders = [docs, projects, photos].sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        XCTAssertEqual(store.children(of: "").map(\.name), folders + ["\(Strings.Files.demoNotes).txt"])
        XCTAssertEqual(store.children(of: photos).first?.name, Strings.Files.demoTrip)
        XCTAssertEqual(store.children(of: docs, order: .size).first?.name, "\(Strings.Files.demoPassport).pdf")
    }

    func testTheLineSaysWhatIsInFlightAndRecentIsNewestFirst() async {
        let store = await ready()
        XCTAssertEqual(store.line, .saving(1))
        XCTAssertEqual(store.recent.first?.name, "\(Strings.Files.demoNotes).txt")
        XCTAssertLessThanOrEqual(store.recent.count, 10)
        XCTAssertEqual(store.onlyHere.map(\.name), ["\(Strings.Files.demoBudget).xlsx"])
    }

    /// the order of the steps, no «saved» without the network, and a new state only after it held.
    func testTheStateLineKeepsItsOrderAndWaitsOutShortChanges() async {
        let demo = FilesDemo()
        let store = FilesStore(preview: true, backend: demo)
        store.refresh()
        await settle { !store.loading }
        // The first state comes at once, with the capsule's count and bytes.
        XCTAssertEqual(store.shownLine, .saving(1))
        XCTAssertEqual(store.capsule?.fraction ?? 0, 0.4, accuracy: 0.01)

        demo.offline = true
        store.refresh()
        await settle { store.line == .offline(2) }
        XCTAssertEqual(store.shownLine, .saving(1), "a new state waits out the hold")

        store.hold = 0.05
        demo.offline = false
        demo.set("\(docs)/\(Strings.Files.demoReport).docx", .saved)
        store.refresh()
        await settle { store.shownLine == .unsaved(1) }
        XCTAssertNil(store.unsavedReason)
        // The capsule stays a moment after the end, then goes.
        await settle { store.capsule == nil }

        demo.offline = true
        demo.set("\(projects)/\(Strings.Files.demoBudget).xlsx", .saved)
        store.refresh()
        await settle { store.shownLine == .offline(0) }
        XCTAssertNotEqual(store.line, .saved, "without the network nothing is said to be saved")
    }

    /// the engine's marks go over the system's state; a file still checked cannot be freed.
    func testTheEnginesMarksGoOnTheRows() async {
        let store = await ready()
        let lease = store.entry("\(docs)/\(Strings.Files.demoLease).pdf")
        XCTAssertEqual(lease?.state, .checking)
        XCTAssertFalse(lease.map(store.canFree) ?? true)
    }

    /// A read held between the list and the marks until the test lets it go on.
    @MainActor private final class Hold {
        var entered = false
        private var waiting: CheckedContinuation<Void, Never>?
        func wait() async { entered = true; await withCheckedContinuation { waiting = $0 } }
        func go() { waiting?.resume(); waiting = nil }
    }

    /// «Отключить» while a list is being read: the read that ends after it brings no file back to the screen.
    func testTurningOffWhileAListIsReadBringsNothingBack() async {
        let demo = FilesDemo()
        let store = FilesStore(preview: true, backend: demo)
        store.refresh()
        await settle { !store.loading }
        let hold = Hold()
        demo.beforeMarks = { await hold.wait() }
        store.refresh()
        await settle { hold.entered }
        await store.disable()
        demo.beforeMarks = nil
        hold.go()
        for _ in 0..<20 { await Task.yield() }
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(store.phase, .off)
        XCTAssertTrue(store.entries.isEmpty, "a read begun before turning off showed the files again")
        XCTAssertNil(store.summary)
    }

    /// A refresh asked while another reads (after an action) runs once it ends: the change is shown now.
    func testARefreshAskedDuringAReadRunsAfterIt() async {
        let demo = FilesDemo()
        let store = FilesStore(preview: true, backend: demo)
        store.refresh()
        await settle { !store.loading }
        let budget = "\(projects)/\(Strings.Files.demoBudget).xlsx"
        XCTAssertNotEqual(store.entry(budget)?.state, .saved)
        let hold = Hold()
        demo.beforeMarks = { await hold.wait() }
        store.refresh()
        await settle { hold.entered }
        demo.beforeMarks = nil
        demo.set(budget, .saved)
        store.refresh()
        hold.go()
        await settle { store.entry(budget)?.state == .saved }
    }

    func testSearchIsByNameAndFolderOnThisPhone() async {
        let store = await ready()
        XCTAssertEqual(store.search("\(Strings.Files.demoTrip.lowercased()) mov").map(\.name), ["IMG_1052.mov"])
        XCTAssertTrue(store.search("  ").isEmpty)
    }

    func testOnlyWhatIsSavedCanBeFreedAndMarksFollowAMove() async {
        let store = await ready()
        let unsaved = store.entry("\(projects)/\(Strings.Files.demoBudget).xlsx")!
        XCTAssertFalse(store.canFree(unsaved))
        let plan = store.entry("\(projects)/\(Strings.Files.demoLaunch).key")!
        XCTAssertTrue(store.canFree(plan))
        store.setKept(store.entry(projects)!, true)
        XCTAssertTrue(store.isKept(plan))
        XCTAssertEqual(store.sizeKept, 12_400_000 + 96_000)
        let moved = await store.rename(store.entry(projects)!, to: "Работа")
        XCTAssertTrue(moved)
        XCTAssertEqual(store.kept, ["Работа"])
    }

    func testAFolderCountsItsFilesAtEveryDepthAndTheNewestDate() async {
        let store = await ready()
        let files = store.entries.filter { !$0.isFolder && $0.id.hasPrefix(docs + "/") }
        XCTAssertFalse(files.isEmpty)
        let contents = store.contents(of: docs)
        XCTAssertEqual(contents.files, files.count)
        XCTAssertEqual(contents.bytes, files.reduce(0) { $0 + ($1.size ?? 0) })
        XCTAssertEqual(contents.modified, files.compactMap(\.modified).max())
        // A name that only starts like the folder's is another folder.
        XCTAssertEqual(store.contents(of: String(docs.dropLast())).files, 0)
        XCTAssertEqual(store.contents(of: "\(docs)/nothing"), FilesStore.Contents())
    }

    func testADocumentTakesItsTitleOnceAndAnEmptyOneKeepsTheName() async {
        let store = await ready()
        let minutes = "\(docs)/\(Strings.Files.demoMinutes).zdoc"
        let doc = store.entry(minutes)!
        // The same name does nothing.
        let same = await store.renameDocument(doc, to: Strings.Files.demoMinutes)
        XCTAssertEqual(same, Strings.Files.demoMinutes)
        XCTAssertNotNil(store.entry(minutes))
        let empty = await store.renameDocument(doc, to: "  \n")
        XCTAssertNil(empty)
        // The first line, «/» made «-».
        let renamed = await store.renameDocument(doc, to: "План 1/2\nвторая строка")
        XCTAssertEqual(renamed, "План 1-2")
        await settle { store.entry("\(docs)/План 1-2.zdoc") != nil }
        XCTAssertNil(store.entry(minutes))
        let cased = await store.renameDocument(store.entry("\(docs)/План 1-2.zdoc")!, to: "план 1-2")
        XCTAssertEqual(cased, "план 1-2", "only the case changed: its own name, not another's")
        XCTAssertNil(FilesStore.documentName(" ... "))
        XCTAssertEqual(FilesStore.documentName(String(repeating: "а", count: 300))?.count, 200)
    }

    func testATakenNameGetsTheNextFreeNumberAndKeepsIt() async {
        let store = await ready()
        let doc = store.entry("\(docs)/\(Strings.Files.demoMinutes).zdoc")!
        // «План» in another case and «План (2)» are other files of the folder.
        let others = store.children(of: docs).filter { !$0.isFolder && !$0.isZeytDoc }
        _ = await store.rename(others[0], to: "ПЛАН.zdoc")
        _ = await store.rename(others[1], to: "План (2).zdoc")
        await settle { store.entry("\(docs)/ПЛАН.zdoc") != nil && store.entry("\(docs)/План (2).zdoc") != nil }
        let named = await store.renameDocument(doc, to: "План")
        XCTAssertEqual(named, "План (3)")
        await settle { store.entry("\(docs)/План (3).zdoc") != nil }
        // The editor asks again with the same title: the number stays, nothing is renamed.
        let again = await store.renameDocument(store.entry("\(docs)/План (3).zdoc")!, to: "План")
        XCTAssertEqual(again, "План (3)")
        XCTAssertTrue(FilesStore.isNumbered("План (2)", as: "План"))
        XCTAssertFalse(FilesStore.isNumbered("План (1)", as: "План") || FilesStore.isNumbered("План (x)", as: "План") || FilesStore.isNumbered("Планы", as: "План"))
    }

    func testANameMustBeNewInItsFolder() async {
        let store = await ready()
        XCTAssertTrue(store.nameProblem(docs.lowercased(), in: ""))
        XCTAssertTrue(store.nameProblem("a/b", in: ""))
        XCTAssertTrue(store.nameProblem("   ", in: ""))
        XCTAssertFalse(store.nameProblem("Архив", in: ""))
        XCTAssertFalse(store.nameProblem(docs, in: "", except: docs))
        XCTAssertEqual(store.folders(except: photos), [""] + [docs, projects].sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    func testDeletedGoesToTheBinAndComesBackWhole() async {
        let store = await ready()
        let folder = store.entry(photos)!
        let deleted = await store.delete([folder])
        XCTAssertTrue(deleted)
        await settle { store.entry("\(photos)/IMG_2187.heic") == nil }
        XCTAssertEqual(store.lastNotice, .deleted(1))
        let removal = await store.bin()?.first
        XCTAssertEqual(removal?.name, photos)
        XCTAssertEqual(removal?.folder, true)
    }

    func testBringBackRightAfterDeletingUndoesOnlyThatDeletion() async {
        let store = await ready()
        let notes = store.entry("\(Strings.Files.demoNotes).txt")!
        _ = await store.delete([notes])
        XCTAssertTrue(store.canUndo)
        let older = await store.bin()?.count ?? 0
        let undone = await store.undoDelete()
        XCTAssertTrue(undone)
        XCTAssertFalse(store.canUndo)
        XCTAssertEqual(store.lastNotice, .broughtBack)
        // The older removals stay in the bin.
        let after = await store.bin()?.count
        XCTAssertEqual(after, older - 1)
        await settle { store.entry("\(Strings.Files.demoNotes).txt") != nil }
    }

    /// A reinstall's place not allowed in the Files app: reading it never ends. The store does not read it, so the screen
    /// leaves its first state («Включите…») for the page of the hidden place (Docs, stand 12, simulator B).
    func testAHiddenPlaceIsNotReadAndTheScreenSaysSo() async {
        let demo = FilesDemo()
        demo.hidden = true
        let store = FilesStore(preview: true, backend: demo)
        store.refresh()
        await settle { !store.loading }
        XCTAssertEqual(store.phase, .hidden)
        XCTAssertEqual(store.shownLine, .hidden)
    }

    func testTheWayInShowsOnlyWhenTheServerHasTheStorage() {
        let store = FilesStore(preview: false, backend: FilesDemo(on: false))
        XCTAssertFalse(store.offered)
        store.serves(["mls"])
        XCTAssertFalse(store.offered)
        store.serves(["mls", "drive"])
        XCTAssertTrue(store.offered)
        XCTAssertEqual(store.line, .off)
    }

    /// «Подключаем этот iPhone» with no step on: after 20 s the overview says what to do and offers «Повторить», which
    /// starts the wait again; the note goes once the iPhone is in.
    func testALongJoiningOffersARetry() async {
        let demo = FilesDemo()
        demo.joining = true
        let store = FilesStore(preview: true, backend: demo)
        var clock = Date(timeIntervalSince1970: 1_000)
        store.now = { clock }
        store.refresh()
        await settle { !store.loading }
        XCTAssertEqual(store.phase, .joining)
        XCTAssertFalse(store.joiningLong)
        clock += 19
        XCTAssertFalse(store.joiningLong)
        clock += 2
        XCTAssertTrue(store.joiningLong)
        // A refresh that still says «joining» keeps counting from the first one.
        store.refresh()
        await settle { !store.isReading }
        XCTAssertTrue(store.joiningLong)
        store.retryJoining()
        XCTAssertFalse(store.joiningLong, "«Повторить» starts the wait again")
        demo.joining = false
        await settle { !store.isReading }
        store.refresh()
        await settle { store.phase == .ready }
        clock += 60
        XCTAssertFalse(store.joiningLong)
    }

    /// A change that got no answer in time (FilesLate): «Ответ не пришёл…», never «не получилось», and nothing is
    /// asked a second time.
    func testAChangeWithoutAnAnswerSaysTheResultIsNotKnown() async {
        let demo = FilesDemo()
        let store = FilesStore(preview: true, backend: demo)
        store.refresh()
        await settle { !store.loading }
        demo.unanswered = true
        let removal = await store.bin()!.first!
        let brought = await store.bringBack(removal)
        XCTAssertFalse(brought)
        XCTAssertEqual(store.lastNotice, .unanswered)
        store.clearNotice()
        let lease = store.entry("\(docs)/\(Strings.Files.demoLease).pdf")!
        let version = await store.versions(of: lease)!.first!
        _ = await store.restore(version, of: lease)
        XCTAssertEqual(store.lastNotice, .unanswered)
        store.clearNotice()
        let other = await store.devices()!.first { !$0.me }!
        _ = await store.remove(other)
        XCTAssertEqual(store.lastNotice, .unanswered)
        let code = await store.enterCode("X")
        XCTAssertEqual(code, .unanswered)
        // An answer that comes is said as before.
        demo.unanswered = false
        store.clearNotice()
        _ = await store.bringBack(removal)
        XCTAssertEqual(store.lastNotice, .broughtBack)
    }

    /// Two actions at once never mark each other: the watcher is the action's own (a task-local).
    func testALateMarkStaysWithItsOwnAction() async {
        async let late = FilesLate.watch { () async -> Int in
            try? await Task.sleep(nanoseconds: 5_000_000)
            FilesLate.watching?.mark()
            return 1
        }
        async let quiet = FilesLate.watch { () async -> Int in
            try? await Task.sleep(nanoseconds: 10_000_000)
            return 2
        }
        let (a, b) = await (late, quiet)
        XCTAssertTrue(a.late)
        XCTAssertFalse(b.late)
        XCTAssertNil(FilesLate.watching)
    }
}
