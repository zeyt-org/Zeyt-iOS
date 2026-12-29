import XCTest
@testable import PairxChatCore

/// Shared folders on the phones (the iPhone's plan) over the demonstration.
@MainActor final class FilesShareStoreTests: XCTestCase {
    private func ready() async -> FilesShareStore {
        let store = FilesShareStore(preview: true, backend: FilesShareDemo())
        store.refresh()
        await settle { !store.loading }
        return store
    }
    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<300 { if condition() { return }; await Task.yield(); try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(condition(), "asynchronous state did not settle")
    }

    /// An extension started again has no pinned keys: an invitation read before the pin comes without its folder's
    /// name, and «Общая папка» stood in for «Поездка» (Docs, stand 10).
    func testAnInvitationShowsItsFolderNameWhenTheInviterIsPinnedOnlyAfterTheRead() async {
        let demo = FilesShareDemo()
        demo.namesNeedPins = true
        let store = FilesShareStore(preview: true, backend: demo)
        store.refresh()
        await settle { !store.loading }
        XCTAssertEqual(store.invites.first { $0.id == "invite-trip" }?.name, Strings.Files.demoTrip)
    }

    func testAnEntryIsOwnOnlyWhenItIsInNoShare() async {
        let store = await ready()
        let place = await store.place(ofEntry: "\(Strings.Files.demoProjects)/a.txt")
        XCTAssertEqual(place, .share(FilesShareDemo.project))
        let photos = await store.place(ofEntry: Strings.Files.demoPhotos)
        XCTAssertEqual(photos, .own)
        // A name that only starts like a shared folder's is not in it.
        let other = await store.place(ofEntry: Strings.Files.demoProjects + "2")
        XCTAssertEqual(other, .own)
    }

    func testFoldersThenFilesAndTheNumberCountsInvitesAndRequests() async {
        let store = await ready()
        XCTAssertEqual(store.folders.count, 2)
        XCTAssertEqual(store.files.map(\.isFolder), [false])
        // Two invitations and Gleb's request on «Документы».
        XCTAssertEqual(store.waiting, 3)
        XCTAssertTrue(store.canManage(FilesShareDemo.mine))
        XCTAssertFalse(store.canManage(FilesShareDemo.project))
    }

    func testOwnerFirstAndAKeyChangeIsCaught() async {
        let store = await ready()
        XCTAssertEqual(store.members(FilesShareDemo.project).first?.role, "owner")
        XCTAssertTrue(store.keyChanged.contains("demo-oleg"))
    }

    func testSomeoneWhoLeftTheChatIsShownUntilKept() async {
        let store = await ready()
        XCTAssertEqual(store.departures.map(\.account), ["demo-boris"])
        store.keep(store.departures[0])
        XCTAssertTrue(store.departures.isEmpty)
        UserDefaults.standard.removeObject(forKey: "zeyt.files.kept.\(FilesShareDemo.mine).demo-boris")
    }

    func testAnInviteWithoutAKeyCannotBeAccepted() async {
        let store = await ready()
        let waiting = store.invites.first { !$0.sealed }!
        let refused = await store.accept(waiting)
        XCTAssertFalse(refused)
        let ready = store.invites.first { $0.sealed }!
        let accepted = await store.accept(ready)
        XCTAssertTrue(accepted)
        XCTAssertNotNil(store.row(ready.share))
    }

    func testAPersonalFolderBecomesSharedWithTheFirstInvitationAndAChangedKeyStopsIt() async {
        let store = await ready()
        let target = FilesShareTarget(share: nil, entry: "Notes", name: "Notes", isFolder: true)
        let (done, share) = await store.invite(target, account: "demo-vera", role: "edit")
        XCTAssertEqual(done, .done)
        XCTAssertNotNil(share)
        XCTAssertEqual(store.details[share!]?.pending.first?.invitee, "demo-vera")
        XCTAssertEqual(store.share(containing: "Notes/a.txt"), share)
        let (refused, _) = await store.invite(FilesShareTarget(share: share, entry: nil, name: "Notes", isFolder: true), account: "demo-oleg", role: "view")
        XCTAssertEqual(refused, .keyChanged)
    }

    func testARefusalSaysWhyAndTheClientRepeatsAStaleKeyItself() async {
        // `stale_key` / `not_latest` are asked again, up to three times in all; still so, a plain failure.
        var asked = 0
        let fixed = await FilesShareStore.retrying { asked += 1; return asked < 3 ? "stale_key" : nil }
        XCTAssertNil(fixed)
        XCTAssertEqual(asked, 3)
        asked = 0
        let stuck = await FilesShareStore.retrying { asked += 1; return "not_latest" }
        XCTAssertEqual(asked, 3)
        XCTAssertEqual(FilesShareStore.outcome(stuck), .failed)
        asked = 0
        let once = await FilesShareStore.retrying { asked += 1; return "rate_limited" }
        XCTAssertEqual(asked, 1, "a refusal for the person is not repeated")
        XCTAssertEqual(FilesShareStore.outcome(once), .refused("rate_limited"))
        XCTAssertEqual(FilesShareStore.outcome(nil), .done)
        XCTAssertEqual(FilesShareStore.outcome("failed"), .failed)

        // Someone who has the access already: `member`, not an error.
        let store = await ready()
        let detail = store.details[FilesShareDemo.project]
        let member = try? XCTUnwrap(detail?.members.first { $0.account != "demo-me" })
        guard let member else { return XCTFail("the demonstration's project has people") }
        let target = FilesShareTarget(share: FilesShareDemo.project, entry: nil, name: "", isFolder: true)
        let (again, _) = await store.invite(target, account: member.account, role: "view")
        XCTAssertEqual(again, .refused("member"), member.account)
    }

    /// A name that comes later reaches every reader, not only «Файлы»' own `onChange` (Docs' authors, co-authors).
    func testANameThatArrivesLaterIsAnnouncedToEveryReader() async {
        let store = FilesShareStore(preview: true, backend: FilesShareDemo())
        var announced = 0
        let observer = NotificationCenter.default.addObserver(forName: FilesShareStore.namesChanged, object: store, queue: nil) { _ in announced += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        XCTAssertNil(store.name("demo-vera"))
        await settle { store.name("demo-vera") != nil }
        XCTAssertEqual(store.name("demo-vera"), "Vera Kim")
        XCTAssertEqual(announced, 1)
        // The same name again announces nothing.
        _ = await store.people("Vera")
        XCTAssertEqual(announced, 1)
    }

    func testASecretLinkInATextIsFoundWithItsShareAndAnAddressWithoutSecretIsNot() async {
        let store = await ready()
        guard let mine = store.folders.first(where: { $0.role == "owner" })?.id else { return XCTFail("the demonstration's own share") }
        await store.loadLinks(mine)
        let found = store.secretLink(in: "Смотри: https://drive.zeyt.org/s/k7m2q9xa#demo-secret — там всё")
        XCTAssertEqual(found?.url, "https://drive.zeyt.org/s/k7m2q9xa#demo-secret")
        XCTAssertEqual(found?.share, mine)
        XCTAssertNil(store.secretLink(in: "https://drive.zeyt.org/s/k7m2q9xa"), "no secret, nothing to warn of")
        XCTAssertEqual(store.secretLink(in: "https://other.host/s/zzz#s")?.share, nil as String?)
    }

    func testStorageIsTheOwnersAloneLargestFirstWithTheSum() async {
        let store = await ready()
        guard let mine = store.folders.first(where: { $0.role == "owner" })?.id,
              let theirs = store.folders.first(where: { $0.role != "owner" })?.id else { return XCTFail("the demonstration's shares") }
        let usage = await store.usage(mine)
        XCTAssertEqual(usage?.map(\.bytes), usage?.map(\.bytes).sorted(by: >))
        XCTAssertEqual(usage?.last?.account, nil as String?, "contents without an author have a row of their own")
        XCTAssertEqual(FilesShareStore.usageTotal(usage ?? []), 296_200_000)
        let other = await store.usage(theirs)
        XCTAssertNil(other, "a member does not see the owner's storage")
    }

    func testASecretLinkFindsItsFolderWithoutTheLinksReadBefore() async {
        let store = await ready()
        guard let mine = store.folders.first(where: { $0.role == "owner" })?.id else { return XCTFail("the demonstration's own share") }
        XCTAssertNil(store.publicLinks[mine])
        let found = await store.findSecretLink(in: "https://drive.zeyt.org/s/k7m2q9xa#demo-secret")
        XCTAssertEqual(found?.share, mine, "«Совместная работа…» is offered at once")
    }

    /// A change of a shared folder without an answer in time: said as not known, on the screen's own line for an
    /// invitation and in the capsule for a role; nothing repeated by itself.
    func testAShareChangeWithoutAnAnswerSaysTheResultIsNotKnown() async {
        let demo = FilesShareDemo()
        let store = FilesShareStore(preview: true, backend: demo)
        store.refresh()
        await settle { !store.loading }
        demo.unanswered = true
        let target = FilesShareTarget(share: FilesShareDemo.mine, entry: nil, name: "Mine", isFolder: true)
        let (outcome, _) = await store.invite(target, account: "demo-vera", role: "edit")
        XCTAssertEqual(outcome, .unanswered)
        XCTAssertNil(store.notice, "the sheet says it on its own line")
        let member = store.members(FilesShareDemo.mine).first { $0.role != "owner" }!
        let done = await store.setRole(FilesShareDemo.mine, member.account, "view")
        XCTAssertFalse(done)
        XCTAssertEqual(store.notice, .unanswered)
        // A plain failure the screen did not say is said too.
        demo.unanswered = false
        store.clearNotice()
        let missing = await store.setRole(FilesShareDemo.mine, "nobody", "view")
        XCTAssertFalse(missing)
        XCTAssertEqual(store.notice, .failed)
    }
}
