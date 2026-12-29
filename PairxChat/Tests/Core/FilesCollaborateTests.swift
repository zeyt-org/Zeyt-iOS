import XCTest
@testable import PairxChatCore

/// «Совместная работа» in a chat over the demonstration's shares.
@MainActor final class FilesCollaborateTests: XCTestCase {
    private func ready() async -> FilesShareStore {
        let store = FilesShareStore(preview: true, backend: FilesShareDemo())
        store.refresh()
        for _ in 0..<300 where store.loading { await Task.yield(); try? await Task.sleep(nanoseconds: 1_000_000) }
        return store
    }

    func testOnlyAMessageThatIsTheLinkAloneIsACard() {
        let share = FilesShareDemo.project
        XCTAssertEqual(FilesShareLink.parse("https://zeyt.org/f/\(share)/0-0"), FilesShareLink(share: share, node: "0-0"))
        XCTAssertEqual(FilesShareLink.parse("  https://zeyt.org/f/\(share.uppercased())/d7-9\n")?.share, share)
        XCTAssertNil(FilesShareLink.parse("see https://zeyt.org/f/\(share)/0-0"))
        XCTAssertNil(FilesShareLink.parse("https://evil.example/f/\(share)/0-0"))
        XCTAssertNil(FilesShareLink.parse("https://zeyt.org/f/not-a-share/0-0"))
        XCTAssertNil(FilesShareLink.parse("https://zeyt.org/f/\(share)/../x"))
        XCTAssertEqual(FilesShareLink(share: share, node: "7-9").url, "https://\(Brand.site)/f/\(share)/7-9")
        XCTAssertEqual(FilesShareLink.of(item: "s\(share)/d7-9"), FilesShareLink(share: share, node: "d7-9"))
        XCTAssertNil(FilesShareLink.of(item: "7-9"))
    }

    func testLinksForPeopleWithoutZeytAreAManagersAlone() async {
        let store = await ready()
        await store.loadDetail(FilesShareDemo.mine)
        await store.loadLinks(FilesShareDemo.project)
        XCTAssertNil(store.publicLinks[FilesShareDemo.project], "«Правка» does not read the addresses")
        let mine = FilesShareDemo.mine
        await store.loadLinks(mine)
        XCTAssertEqual(store.publicLinks[mine]?.count, 3)
        XCTAssertEqual(store.exposedBy(mine), ["demo-gleb"], "who made an exposed link and manages no more is named")
        guard let made = await store.createLink(mine, password: "", days: 7) else { return XCTFail("a link is made") }
        XCTAssertFalse(made.password)
        XCTAssertNotNil(made.expiresAt)
        XCTAssertEqual(store.publicLinks[mine]?.first?.id, made.id)
        guard let exposed = store.publicLinks[mine]?.first(where: \.isExposed),
              let again = await store.reissueLink(mine, exposed, password: "pw") else { return XCTFail("an exposed link is reissued") }
        XCTAssertTrue(again.password)
        XCTAssertEqual(again.expiresAt, exposed.expiresAt, "a reissue keeps the term")
        XCTAssertTrue(store.exposedBy(mine).isEmpty)
        let revoked = await store.revokeLink(mine, made)
        XCTAssertTrue(revoked)
        XCTAssertFalse(store.publicLinks[mine]?.contains { $0.id == made.id } ?? true)
    }

    func testAFolderADocumentIsBeingMovedIntoIsNotMadeSharedForNowAndNothingIsSent() async {
        let demo = FilesShareDemo()
        demo.moving = ["Docs"]
        let store = FilesShareStore(preview: true, backend: demo)
        store.refresh()
        for _ in 0..<300 where store.loading { await Task.yield(); try? await Task.sleep(nanoseconds: 1_000_000) }
        let target = FilesShareTarget(share: nil, entry: "Docs", name: "Docs", isFolder: true)
        let count = store.rows.count
        let invited = await store.invite(target, account: "demo-vera", role: "view")
        XCTAssertEqual(invited.0, .docMoving)
        XCTAssertNil(invited.share)
        let people = [FilesChatPerson(account: "demo-vera", name: "Vera Kim")]
        let together = await store.collaborate(target, people: people, role: "view", chat: "c")
        XCTAssertEqual(together, .docMoving)
        let alone = await store.collaborate(target, people: [], role: "view", chat: "c")
        XCTAssertEqual(alone, .docMoving)
        XCTAssertEqual(store.rows.count, count)
    }

    func testTheCardSaysWhatThisPersonHas() async {
        let store = await ready()
        guard case .open(let name, let line, true, _) = store.card(FilesShareLink(share: FilesShareDemo.project, node: "0-0"), files: nil) else {
            return XCTFail("a share I am in opens")
        }
        XCTAssertEqual(name, Strings.Files.demoProjects)
        XCTAssertTrue(line.hasSuffix(Strings.Files.roleEdit))
        guard case .invited(let invite) = store.card(FilesShareLink(share: FilesShareDemo.trip, node: "0-0"), files: nil) else {
            return XCTFail("an invitation is taken by opening the card")
        }
        XCTAssertEqual(invite.share, FilesShareDemo.trip)
        XCTAssertEqual(store.card(FilesShareLink(share: UUID().uuidString.lowercased(), node: "0-0"), files: nil), .none)
    }

    func testOpeningAnInvitedCardTakesTheInvitation() async {
        let store = await ready()
        let link = FilesShareLink(share: FilesShareDemo.trip, node: "0-0")
        _ = await store.openCard(link, files: nil)
        guard case .open = store.card(link, files: nil) else { return XCTFail("accepted on opening") }
    }

    func testAskingForAccessIsRememberedForTheCard() async {
        let store = await ready()
        let share = UUID().uuidString.lowercased()
        XCTAssertFalse(store.askedAccess.contains(share))
        let asked = await store.requestAccess(share)
        XCTAssertTrue(asked)
        XCTAssertTrue(store.askedAccess.contains(share))
    }

    func testTheGrantWindowShowsWhoGetsTheKeyAndWhoHasItAlready() async {
        let store = await ready()
        let share = FilesShareDemo.mine
        let people = [FilesChatPerson(account: "demo-boris", name: "Boris Lee"), FilesChatPerson(account: "demo-oleg", name: "Oleg Park"),
                      FilesChatPerson(account: "demo-gleb", name: "Gleb Orlov")]
        await store.loadDetail(share)
        let plan = FilesGrantPlan(people: people, detail: store.details[share])
        XCTAssertEqual(plan.members.map(\.name), ["Boris Lee"])
        XCTAssertEqual(plan.invited.map(\.name), ["Oleg Park"])
        XCTAssertEqual(plan.without.map(\.name), ["Gleb Orlov"])
        XCTAssertEqual(FilesGrantPlan.list(people + people), "Boris Lee, Oleg Park, Gleb Orlov " + Strings.Files.andMore(3))
    }

    func testGrantingInvitesThoseWithoutAccessThenGivesTheLink() async {
        let store = await ready()
        let share = FilesShareDemo.mine
        let target = FilesShareTarget(share: share, entry: nil, name: Strings.Files.demoDocuments, isFolder: true)
        let done = await store.collaborate(target, people: [FilesChatPerson(account: "demo-gleb", name: "Gleb Orlov")], role: "view", chat: "demo-chat")
        XCTAssertEqual(done, .send(FilesShareLink(share: share, node: "0-0")))
        XCTAssertTrue(store.details[share]?.pending.contains { $0.invitee == "demo-gleb" } ?? false
                      || store.details[share]?.members.contains { $0.account == "demo-gleb" } ?? false)
    }

    func testOneWhoCannotManageSendsTheLinkOnlyAndOthersAskOnTheCard() async {
        let store = await ready()
        let share = FilesShareDemo.project
        let target = FilesShareTarget(share: share, entry: nil, name: Strings.Files.demoProjects, isFolder: true)
        let done = await store.collaborate(target, people: [FilesChatPerson(account: "demo-gleb", name: "Gleb Orlov")], role: "edit", chat: "c")
        XCTAssertEqual(done, .send(FilesShareLink(share: share, node: "0-0")))
        XCTAssertFalse(store.details[share]?.pending.contains { $0.invitee == "demo-gleb" } ?? false, "no invitation from an editor")
    }

    func testAChatsLineNeverShowsTheBareAddress() async {
        let store = await ready()
        let known = "https://zeyt.org/f/\(FilesShareDemo.project)/0-0"
        XCTAssertEqual(FilesShareLink.previewLine(known) { store.knownName($0, files: nil) }, Strings.Files.linkPreviewNamed(Strings.Files.demoProjects))
        let unknown = "https://zeyt.org/f/\(UUID().uuidString.lowercased())/0-0"
        XCTAssertEqual(FilesShareLink.previewLine(unknown) { store.knownName($0, files: nil) }, Strings.Files.cardNoAccessTitle)
        XCTAssertNil(FilesShareLink.previewLine("hello") { _ in "x" })
    }
}
