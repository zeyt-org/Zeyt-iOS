import XCTest
@testable import PairxChatCore

/// The name editor answers while a name is typed.
@MainActor final class UsernameCheckTests: XCTestCase {
    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<500 { if condition() { return }; await Task.yield(); try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(condition(), "asynchronous state did not settle")
    }
    private func store(answers: [String: String], asked: @escaping (String) -> Void = { _ in }) async -> FriendsStore {
        let list = try! JSONSerialization.data(withJSONObject: ["code": "0a1b2c3d4e5f", "username": "mine_now", "friends": [], "incoming": [], "outgoing": []])
        let store = FriendsStore(preview: false, scenario: "data") { call in
            switch call {
            case .checkUsername(let name):
                asked(name)
                guard let status = answers[name] else { throw FriendsFailure.message("offline") }
                return try JSONSerialization.data(withJSONObject: ["status": status, "message": status == "invalid" ? "Это имя недоступно. Выберите другое." : ""])
            default: return list
            }
        }
        store.checkDelay = 5_000_000
        store.setActive(true); await settle { store.document != nil }
        return store
    }

    func testFreeAndTakenNamesAreToldWhileTyping() async {
        var asked: [String] = []
        let store = await store(answers: ["ivan_23": "available", "maria_k": "taken"]) { asked.append($0) }
        store.checkUsername("@Ivan_23 ")
        XCTAssertEqual(store.usernameCheck, .checking("ivan_23"))
        XCTAssertEqual(store.usernameCheck.text, "Checking…")
        await settle { store.usernameCheck == .available("ivan_23") }
        XCTAssertEqual(store.usernameCheck.text, "@ivan_23 is available.")
        XCTAssertTrue(store.usernameCheck.allowsSaving)
        store.checkUsername("maria_k")
        await settle { store.usernameCheck == .taken("maria_k") }
        XCTAssertEqual(store.usernameCheck.text, "This name is already taken.")
        XCTAssertFalse(store.usernameCheck.allowsSaving)
        XCTAssertEqual(asked, ["ivan_23", "maria_k"])
    }

    func testOnlyTheLastKeystrokeIsAskedAbout() async {
        var asked: [String] = []
        let store = await store(answers: ["ivan_2": "available", "ivan_23": "taken"]) { asked.append($0) }
        store.checkDelay = 50_000_000
        store.checkUsername("ivan_2"); store.checkUsername("ivan_23")
        await settle { store.usernameCheck == .taken("ivan_23") }
        XCTAssertEqual(asked, ["ivan_23"], "a pause after the last character, one request")
    }

    func testRulesAreToldAtOnceWithoutAsking() async {
        var asked: [String] = []
        let store = await store(answers: [:]) { asked.append($0) }
        store.checkUsername("iv")
        XCTAssertEqual(store.usernameCheck, .invalid("iv", "Name: 4–20 characters, Latin letters, digits and “_”, starting with a letter."))
        store.checkUsername("admin_x")
        XCTAssertEqual(store.usernameCheck.text, "This name is unavailable. Choose another.")
        store.checkUsername("mine_now")
        XCTAssertEqual(store.usernameCheck, .idle, "the own name needs no answer")
        store.checkUsername("")
        XCTAssertEqual(store.usernameCheck, .idle)
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(asked, [])
    }

    func testAnUnansweredCheckLeavesSavingToTheServer() async {
        let store = await store(answers: [:])
        store.checkUsername("free_name")
        await settle { store.usernameCheck == .unknown("free_name") }
        XCTAssertNil(store.usernameCheck.text)
        XCTAssertTrue(store.usernameCheck.allowsSaving, "saving checks the name anyway")
    }

    func testTheDemonstrationAnswersToo() {
        let store = FriendsStore(preview: true, scenario: "data") { _ in Data() }
        store.setActive(true)
        store.checkUsername("maria"); XCTAssertEqual(store.usernameCheck, .taken("maria"))
        store.checkUsername("someone_new"); XCTAssertEqual(store.usernameCheck, .available("someone_new"))
    }

    func testTheRequestPath() {
        XCTAssertEqual(FriendsCall.checkUsername("ivan_23").path, "/username/check?name=ivan_23")
        XCTAssertNil(FriendsCall.checkUsername("x").body)
    }
}
