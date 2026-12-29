import XCTest
@testable import PairxChatCore

@MainActor final class AccountStoreTests: XCTestCase {
    private var calls: [(String, [String: Any]?)] = []
    private var replies: [String: Result<[String: Any], ApiError>] = [:]

    private static func account(email: Any = NSNull(), password: Bool = true, name: String = "Аня") -> [String: Any] {
        ["success": true, "user": ["id": "a", "full_name": name], "email": email, "has_password": password, "email_available": true]
    }
    private func store(preview: Bool = false) -> AccountStore {
        AccountStore(preview: preview) { [unowned self] path, body in
            self.calls.append((path, body.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }))
            switch self.replies[path] {
            case .success(let value): return try JSONSerialization.data(withJSONObject: value)
            case .failure(let error): throw error
            case nil: throw ApiError(message: "unexpected \(path)", status: 500)
            }
        }
    }
    private func loaded(_ store: AccountStore) async {
        store.load()
        for _ in 0..<100 where store.loading { await Task.yield() }
    }

    func testLoadDescribesTheAccount() async {
        replies["/account"] = .success(Self.account(email: "a@example.org"))
        let store = store()
        XCTAssertNil(store.info)
        await loaded(store)
        XCTAssertEqual(store.info, AccountInfo(name: "Аня", email: "a@example.org", hasPassword: true, emailAvailable: true))
    }
    func testRenameReportsTheNewName() async {
        replies["/account"] = .success(Self.account())
        replies["/account/name"] = .success(Self.account(name: "Анна Иванова"))
        let store = store()
        await loaded(store)
        var named: String?
        store.onName = { named = $0 }
        let step = await store.rename("  Анна   Иванова ")
        XCTAssertEqual(step, .done)
        XCTAssertEqual(calls.last?.1?["name"] as? String, "Анна Иванова")
        XCTAssertEqual(named, "Анна Иванова")
    }
    func testAddingAnAddressAsksForTheCodeFromTheLetter() async {
        replies["/account"] = .success(Self.account(password: false))
        replies["/account/email"] = .success(["success": true, "state": "letter"])
        replies["/account/email/confirm"] = .success(Self.account(email: "me@example.org"))
        let store = store()
        await loaded(store)
        let short = await store.setEmail("me@example.org", password: "1234")
        XCTAssertEqual(short, .failed)
        XCTAssertEqual(store.notice, "The password must be 8 to 128 characters.")
        let started = await store.setEmail(" Me@Example.org ", password: "12345678")
        XCTAssertEqual(started, .code)
        XCTAssertEqual(store.emailCode, AccountStore.Pending(state: "letter", detail: "me@example.org"))
        let wrong = await store.confirmEmail("12")
        XCTAssertEqual(wrong, .failed)
        let done = await store.confirmEmail("123 456")
        XCTAssertEqual(done, .done)
        XCTAssertEqual(calls.last?.1?["code"] as? String, "123456")
        XCTAssertNil(store.emailCode)
        XCTAssertEqual(store.info?.email, "me@example.org")
    }
    /// Decision 13.4: a second code goes to the old address. Both codes change it at once; without the old one it waits.
    func testChangingTheAddressAsksForBothCodesOrWaits() async {
        replies["/account"] = .success(Self.account(email: "old@example.org"))
        replies["/account/email"] = .success(["success": true, "state": "new", "old_state": "old"])
        replies["/account/email/confirm"] = .success(Self.account(email: "new@example.org"))
        let store = store()
        await loaded(store)
        let started = await store.setEmail("new@example.org", password: "secret")
        XCTAssertEqual(started, .code)
        XCTAssertEqual(store.emailCode?.oldDetail, "old@example.org")
        let first = await store.confirmEmail("111111")
        XCTAssertEqual(first, .code, "the old address's code is asked for next")
        XCTAssertTrue(store.emailCode?.askingOld == true)
        XCTAssertEqual(calls.last?.0, "/account/email", "nothing is sent until both are in")
        let done = await store.confirmEmail("222222")
        XCTAssertEqual(done, .done)
        XCTAssertEqual(calls.last?.1?["code"] as? String, "111111")
        XCTAssertEqual(calls.last?.1?["old_code"] as? String, "222222")
        XCTAssertEqual(calls.last?.1?["old_state"] as? String, "old")

        // No access to the old address: the change waits.
        var waiting = Self.account(email: "old@example.org")
        waiting["pending"] = ["id": "w1", "kind": "email", "ends_at": 1_900_000_000]
        replies["/account/email/confirm"] = .success(waiting)
        _ = await store.setEmail("other@example.org", password: "secret")
        _ = await store.confirmEmail("333333")
        let step = await store.confirmEmailWithoutOld()
        XCTAssertEqual(step, .waiting)
        XCTAssertNil(calls.last?.1?["old_code"])
        XCTAssertEqual(store.emailWait?.email, "other@example.org")
        XCTAssertEqual(store.emailWait?.endsAt, Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertEqual(store.info?.email, "old@example.org")
    }
    func testTheDemonstrationNeverCallsTheServer() async {
        let store = store(preview: true)
        let step = await store.rename("Другое имя")
        XCTAssertEqual(step, .failed)
        XCTAssertEqual(store.notice, "Demo. The data wasn’t changed.")
        XCTAssertTrue(calls.isEmpty)
    }
    func testRepliesAfterTeardownAreDropped() async {
        replies["/account"] = .success(Self.account())
        let store = store()
        store.load()
        store.teardown()
        for _ in 0..<50 { await Task.yield() }
        XCTAssertNil(store.info)
    }
}
