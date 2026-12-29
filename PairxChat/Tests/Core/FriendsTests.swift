import XCTest
@testable import PairxChatCore

@MainActor final class FriendsTests: XCTestCase {
    private func contact(_ id: String, _ name: String, publicName: String? = nil, username: String? = nil, customName: String? = nil, note: String? = nil) -> [String: Any] {
        var row: [String: Any] = ["id": id, "name": name]
        if let publicName { row["public_name"] = publicName }
        if let username { row["username"] = username }
        if let customName { row["custom_name"] = customName }
        if let note { row["note"] = note }
        return row
    }
    private func payload(contacts: [[String: Any]]? = nil, notes: [[String: Any]] = []) -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "code": "0a1b2c3d4e5f",
            "contacts": contacts ?? [
                contact("pulse:1", "Саша (Работа)", publicName: "Александр Иванов", username: "alex_iv", customName: "Саша (Работа)", note: "Коллега"),
                contact("pulse:2", "Мария", publicName: "Мария", username: "masha"),
                contact("pulse:3", "Даниил", publicName: "Даниил"),
            ],
            "notes": notes,
        ])
    }
    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<300 { if condition() { return }; await Task.yield(); try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(condition(), "asynchronous state did not settle")
    }
    func testTheFirstOpeningStartsFromWhatTheShellHasRead() async {
        let memory = ScreenMemory()
        FriendsStore.seed(Data("{}".utf8), in: memory)
        FriendsStore.seed(payload(), in: memory)
        let store = FriendsStore(preview: false, scenario: "data") { _ in throw FriendsFailure.message("no network") }
        store.memory = memory
        XCTAssertEqual(store.document?.friends.map(\.id), ["pulse:1", "pulse:2", "pulse:3"], "before anything is asked")
        store.setActive(true)
        await settle { store.error != nil }
        XCTAssertEqual(store.document?.friends.count, 3, "a failed refresh keeps the list")
        store.setActive(false)
    }
    func testDocumentDecodesContactsAndNotesAndRejectsGarbage() throws {
        let value = try FriendsDocument.decode(payload(notes: [["id": "pulse:9", "custom_name": "Гость", "note": "Не контакт"]]))
        XCTAssertEqual(value.friends.map(\.id), ["pulse:1", "pulse:2", "pulse:3"])
        XCTAssertEqual(value.friends[0].publicName, "Александр Иванов")
        XCTAssertEqual(value.friends[0].customName, "Саша (Работа)")
        XCTAssertEqual(value.friends[0].note, "Коллега")
        XCTAssertEqual(value.notes.count, 1)
        XCTAssertEqual(value.notes[0].id, "pulse:9")
        XCTAssertEqual(value.notes[0].customName, "Гость")
        XCTAssertEqual(value.notes[0].note, "Не контакт")
        XCTAssertTrue(value.incoming.isEmpty)
        XCTAssertTrue(value.outgoing.isEmpty)
        XCTAssertEqual(value.code, "0a1b2c3d4e5f")
        XCTAssertThrowsError(try FriendsDocument.decode(Data("[]".utf8)))
        XCTAssertThrowsError(try FriendsDocument.decode(Data("{}".utf8)))
    }
    func testCallsUseContactsAndNotesEndpoints() {
        XCTAssertEqual(FriendsCall.list.path, "/account/contacts"); XCTAssertNil(FriendsCall.list.body)
        XCTAssertEqual(FriendsCall.lookup("@alex").path, "/account/contacts/lookup")
        XCTAssertEqual(FriendsCall.lookup("@alex").body as? NSDictionary, ["code": "@alex"])
        XCTAssertEqual(FriendsCall.avatar("pulse:1&x").path, "/profile/avatar?account=pulse:1%26x"); XCTAssertNil(FriendsCall.avatar("a").body)
        XCTAssertEqual(FriendsCall.change(.add("code", customName: "Алиса", note: "Заметка")).path, "/account/contacts/add")
        // A personal name never travels plain: the host seals it (ChatStore+PersonalNames.swift).
        XCTAssertEqual(FriendsChange.add("code", customName: "Алиса", note: "Заметка").body as NSDictionary, ["code": "code"])
        XCTAssertEqual(FriendsChange.add("code", customName: "Алиса", note: "Заметка").personal?.name, "Алиса")
        XCTAssertEqual(FriendsChange.addAccount("acc").body as NSDictionary, ["account": "acc"])
        XCTAssertEqual(FriendsCall.change(.remove("pulse:2")).path, "/account/contacts/remove")
        XCTAssertEqual(FriendsChange.remove("pulse:2").body as NSDictionary, ["id": "pulse:2"])
        XCTAssertEqual(FriendsCall.change(.note(account: "pulse:9", customName: "Ник", note: nil)).path, "/account/notes")
        XCTAssertEqual(FriendsChange.note(account: "pulse:9", customName: "Ник", note: nil).body as NSDictionary, ["account": "pulse:9"])
        XCTAssertEqual(FriendsCall.change(.username("hans_01")).path, "/account/username")
        XCTAssertEqual(FriendsChange.username("hans_01").body as NSDictionary, ["username": "hans_01"])
    }
    func testSearchMatchesPersonalNamePublicNameAndUsername() throws {
        let friends = try FriendsDocument.decode(payload()).friends
        // Matches personal name
        XCTAssertEqual(FriendsSearch.apply(friends, "саша").map(\.id), ["pulse:1"])
        // Matches public Zeyt name even when personal name overrides it
        XCTAssertEqual(FriendsSearch.apply(friends, "  иВАн ").map(\.id), ["pulse:1"])
        // Matches @username
        XCTAssertEqual(FriendsSearch.apply(friends, "@alex_iv").map(\.id), ["pulse:1"])
        XCTAssertEqual(FriendsSearch.apply(friends, "masha").map(\.id), ["pulse:2"])
        XCTAssertEqual(FriendsSearch.apply(friends, "андрив"), [])
        XCTAssertEqual(FriendsSearch.apply(friends, "\n"), friends)
    }
    func testCodeIsTrimmedAndBoundedLikeTheServerField() {
        XCTAssertEqual(FriendsCode.normalized("  0a1b2c3d4e5f\n"), "0a1b2c3d4e5f"); XCTAssertEqual(FriendsCode.normalized("ABCdef"), "ABCdef")
        XCTAssertEqual(FriendsCode.normalized(String(repeating: "a", count: 64)), String(repeating: "a", count: 64))
        XCTAssertEqual(FriendsCode.normalized(" @Hans_01 "), "@Hans_01")
        for invalid in ["", "   ", "@", " @@ ", String(repeating: "a", count: 65), String(repeating: "😀", count: 33)] { XCTAssertNil(FriendsCode.normalized(invalid)) }
    }
    func testUsernameFormFollowsTheServerRules() {
        XCTAssertEqual(FriendsUsername.normalize("  @Hans_01 "), "hans_01"); XCTAssertEqual(FriendsUsername.normalize("@@name"), "name")
        for good in ["hans", "ivan_23", "a123", String(repeating: "x", count: 20), "@Hans"] { XCTAssertNil(FriendsUsername.problem(good), good) }
        for bad in ["abc", String(repeating: "x", count: 21), "1name", "имя", "two__under", "ends_", "with space", "na-me"] { XCTAssertEqual(FriendsUsername.problem(bad)?.contains("4–20 characters"), true, bad) }
        for taken in ["admin", "Pairx_Team", "support1", "moderator", "root", "abcdef012345"] { XCTAssertEqual(FriendsUsername.problem(taken)?.contains("unavailable"), true, taken) }
    }
    func testUsernameIsCheckedBeforeSendingAndRemovalIsAlwaysSent() async {
        var sent: [FriendsChange] = []
        let named = try! JSONSerialization.data(withJSONObject: ["code": "0a1b2c3d4e5f", "username": "hans_01", "username_change_at": 1_800_000_000, "contacts": [], "notes": []])
        let store = FriendsStore(preview: false, scenario: "data") { [self] call in
            guard case .change(let value) = call else { return payload() }
            sent.append(value); if value == .username("") { return payload() }; return named
        }
        store.setActive(true); await settle { !store.loading }
        XCTAssertNil(store.document?.username); XCTAssertNil(store.document?.usernameChangeAt)
        store.rename("ab"); XCTAssertEqual(store.notice.contains("4–20 characters"), true); XCTAssertFalse(store.busy)
        store.rename("admin1"); XCTAssertEqual(store.notice.contains("unavailable"), true); XCTAssertTrue(sent.isEmpty)
        store.rename(" @Hans_01 "); await settle { !store.busy }
        XCTAssertEqual(sent, [.username("hans_01")]); XCTAssertEqual(store.document?.username, "hans_01")
        XCTAssertEqual(store.document?.usernameChangeAt, 1_800_000_000); XCTAssertEqual(store.named, 1)
        store.rename(""); await settle { !store.busy }
        XCTAssertEqual(sent.last, .username("")); XCTAssertNil(store.document?.username); XCTAssertEqual(store.named, 2)
        store.setActive(false)
    }
    func testRefreshFailureRetainsTheListAndHiddenRepliesAreDiscarded() async {
        var fail = false; let data = payload()
        var requests: [CheckedContinuation<Data, Error>] = []; var hold = false
        let store = FriendsStore(preview: false, scenario: "data") { call in
            XCTAssertEqual(call, .list)
            if hold { return try await withCheckedThrowingContinuation { requests.append($0) } }
            if fail { throw FriendsFailure.message("offline") }; return data
        }
        store.setActive(true); await settle { !store.loading }
        XCTAssertEqual(store.document?.friends.count, 3); XCTAssertNil(store.error)
        fail = true; store.load(); await settle { !store.loading }
        XCTAssertEqual(store.document?.friends.count, 3); XCTAssertEqual(store.error, "offline")
        hold = true; store.load(); await settle { requests.count == 1 }
        store.setActive(false); XCTAssertFalse(store.loading)
        requests[0].resume(returning: payload(contacts: [])); await Task.yield()
        XCTAssertEqual(store.document?.friends.count, 3)
    }
    func testChangeReplacesTheListAndOutranksAnOlderListReply() async {
        var lists: [CheckedContinuation<Data, Error>] = []; var changes: [(FriendsChange, CheckedContinuation<Data, Error>)] = []
        let store = FriendsStore(preview: false, scenario: "data") { call in
            try await withCheckedThrowingContinuation { continuation in
                if case .change(let value) = call { changes.append((value, continuation)) } else { lists.append(continuation) }
            }
        }
        store.setActive(true); await settle { lists.count == 1 }
        lists[0].resume(returning: payload()); await settle { !store.loading }
        store.load(); await settle { lists.count == 2 }
        store.remove("pulse:1"); XCTAssertTrue(store.busy)
        // A second change waits for the first: nothing is queued or repeated.
        store.remove("pulse:3"); await settle { changes.count == 1 }
        XCTAssertEqual(changes[0].0, .remove("pulse:1"))
        changes[0].1.resume(returning: payload(contacts: [contact("pulse:2", "Мария")])); await settle { !store.busy }
        XCTAssertEqual(store.document?.friends.map(\.id), ["pulse:2"])
        XCTAssertEqual(store.notice, Strings.Contacts.removed); XCTAssertFalse(store.loading); XCTAssertEqual(store.added, 0)
        lists[1].resume(returning: payload()); await Task.yield()
        XCTAssertEqual(store.document?.friends.count, 1); XCTAssertEqual(changes.count, 1)
        store.setActive(false)
    }
    func testFailedChangeKeepsTheListShowsTheReasonAndReadsItAgain() async {
        var lists = 0; var fail = true; let data = payload()
        let store = FriendsStore(preview: false, scenario: "data") { call in
            if case .change = call { if fail { throw FriendsFailure.message("Пользователь не найден.") }; return data }
            lists += 1; return data
        }
        store.setActive(true); await settle { !store.loading }
        store.add("   "); store.add(String(repeating: "a", count: 65)); XCTAssertFalse(store.busy)
        store.add(" missing "); await settle { !store.busy && !store.loading }
        XCTAssertEqual(store.notice, "Пользователь не найден."); XCTAssertEqual(store.added, 0)
        XCTAssertEqual(store.document?.friends.count, 3); XCTAssertEqual(lists, 2)
        fail = false; store.add("0a1b2c3d4e5f"); XCTAssertEqual(store.notice, ""); await settle { !store.busy }
        XCTAssertEqual(store.added, 1); XCTAssertEqual(store.notice, Strings.Contacts.added); XCTAssertEqual(lists, 2)
        store.setActive(false)
    }
    func testProfileFollowsTheListAndPhotosAreRequestedOnce() async {
        var avatars: [String] = []; var removed = false
        let store = FriendsStore(preview: false, scenario: "data") { [self] call in
            switch call {
            case .avatar(let id): avatars.append(id); if id == "pulse:2" { throw FriendsFailure.invalid }; return Data("{\"avatar\":\"data:image/jpeg;base64,AA==\"}".utf8)
            case .change: removed = true; return payload(contacts: [contact("pulse:2", "Мария")])
            case .list: return removed ? payload(contacts: [contact("pulse:2", "Мария")]) : payload()
            case .lookup: return Data("{\"person\":{\"id\":\"pulse:2\",\"name\":\"Мария\",\"is_contact\":true}}".utf8)
            case .checkUsername: return Data("{\"status\":\"available\"}".utf8)
            }
        }
        XCTAssertNil(store.avatar(for: "pulse:1")); XCTAssertTrue(avatars.isEmpty)
        store.setActive(true); await settle { !store.loading }
        store.open("pulse:9"); XCTAssertNil(store.selected)
        store.open("pulse:1"); XCTAssertEqual(store.selected?.name, "Саша (Работа)")
        XCTAssertNil(store.avatar(for: "pulse:1")); XCTAssertNil(store.avatar(for: "pulse:1")); XCTAssertNil(store.avatar(for: "pulse:2"))
        await settle { store.avatar(for: "pulse:1") != nil }
        XCTAssertEqual(store.avatar(for: "pulse:1"), "data:image/jpeg;base64,AA==")
        await settle { avatars.count == 2 }; await Task.yield()
        XCTAssertNil(store.avatar(for: "pulse:2")); XCTAssertEqual(avatars, ["pulse:1", "pulse:2"])
        store.remove("pulse:1"); await settle { !store.busy }
        XCTAssertNil(store.selected); XCTAssertNil(store.selectedID)
        store.setActive(false)
    }
    func testDemoHasNoTransportAndSupportsOneWayContactsAndNotes() async throws {
        var count = 0
        let store = FriendsStore(preview: true, scenario: "data") { _ in count += 1; throw FriendsFailure.invalid }
        store.setActive(true)
        XCTAssertEqual(store.document?.friends.map(\.id), ["demo-1", "demo-2", "demo-3"])
        XCTAssertTrue(store.document?.incoming.isEmpty == true)
        XCTAssertTrue(store.document?.outgoing.isEmpty == true)
        // Lookup finds a non-contact by username and adds them one-way with personal name & note
        let looked = try await store.lookup("@rdev")
        XCTAssertEqual(looked.id, "demo-4"); XCTAssertFalse(looked.isContact)
        store.addAccount("demo-4", customName: "Ryan · Dev", note: "Backend lead")
        XCTAssertEqual(store.added, 1)
        XCTAssertEqual(store.document?.friends.first(where: { $0.id == "demo-4" })?.name, "Ryan · Dev")
        // Removing contact keeps personal name & note intact
        store.open("demo-4"); store.remove("demo-4")
        XCTAssertNil(store.selected)
        XCTAssertFalse(store.document?.friends.contains(where: { $0.id == "demo-4" }) == true)
        XCTAssertEqual(store.note(for: "demo-4")?.customName, "Ryan · Dev")
        XCTAssertEqual(store.note(for: "demo-4")?.note, "Backend lead")
        store.rename("demo_name"); XCTAssertEqual(store.document?.username, "demo_name"); XCTAssertEqual(store.notice, FriendsDemo.nameNotice)
        store.rename(""); XCTAssertNil(store.document?.username); XCTAssertEqual(store.named, 2)
        store.setScenario("empty"); XCTAssertTrue(store.document?.friends.isEmpty == true)
        store.setScenario("error"); XCTAssertNil(store.document); XCTAssertNotNil(store.error)
        store.setScenario("data"); XCTAssertEqual(store.document?.friends.count, 3)
        XCTAssertEqual(count, 0)
    }
}
