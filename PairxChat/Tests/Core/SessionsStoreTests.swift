import XCTest
@testable import PairxChatCore

@MainActor final class SessionsStoreTests: XCTestCase {
    private var calls: [(String, [String: Any]?)] = []
    private var replies: [String: Result<Data, ApiError>] = [:]

    private func store(preview: Bool = false) -> SessionsStore {
        SessionsStore(preview: preview) { [unowned self] path, body in
            calls.append((path, body.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }))
            switch replies[path] {
            case .success(let data): return data
            case .failure(let error): throw error
            case nil: throw ApiError(message: "unexpected \(path)", status: 500)
            }
        }
    }
    private func row(_ id: String, current: Bool = false, used: Double = 1_700_000_000) -> [String: Any] {
        ["id": id, "current": current, "login_method": "email", "platform": current ? "ios" : "android",
         "app_version": "1.0.0", "os_version": current ? "iOS 26.0" : "Android 16", "device_name": current ? "iPhone" : "Pixel 10",
         "created_at": 1_600_000_000, "last_used_at": used,
         "location_city": "Москва", "location_country_code": "RU", "location_observed_at": used]
    }
    private func reply(_ rows: [[String: Any]], revoked: Int? = nil) -> Data {
        var object: [String: Any] = ["success": true, "sessions": rows]
        if let revoked { object["revoked_count"] = revoked }
        return try! JSONSerialization.data(withJSONObject: object)
    }
    private func settle() async { for _ in 0..<12 { await Task.yield() } }
    private func load(_ store: SessionsStore) async { store.load(); await settle() }

    /// Only a confirmed device can lose anything, and one whose app is not known to keep its data would.
    func testAnAppThatWouldEraseItsDataWhenTheKeyIsReplaced() {
        func session(_ platform: String?, _ version: String?, device: String? = "0a", current: Bool = false) -> AccountSession {
            AccountSession(id: "1", current: current, method: "email", platform: platform, appVersion: version, osVersion: nil, name: nil,
                           createdAt: Date(), lastUsed: Date(), locationCity: nil, locationCountryCode: nil, locationObservedAt: nil,
                           keyDevice: device)
        }
        func loses(_ platform: String?, _ version: String?, device: String? = "0a", current: Bool = false) -> Bool {
            session(platform, version, device: device, current: current).losesDataOnReplacement(keeping: ["ios": "1.0.7", "macos": "1.1.1"])
        }
        for version in ["1.0.7", "1.0.10", "1.1", "2", "1.0.7.1"] { XCTAssertFalse(loses("ios", version), version) }
        for version in ["1.0.6", "1.0", "0.9.9", "", "1.0.7b", "1..7", "-1", "1.0."] { XCTAssertTrue(loses("ios", version), version) }
        XCTAssertFalse(loses("macos", "1.1.1"))
        XCTAssertTrue(loses("macos", "1.1.0"))
        XCTAssertTrue(loses("ios", nil))
        for platform in ["android", "windows", "web", nil] { XCTAssertTrue(loses(platform, "9.9.9")) }
        XCTAssertFalse(loses("android", "1.0.0", device: nil))
        XCTAssertFalse(loses("ios", "1.0.0", current: true))
        // The iPhone's 1.0.7 is the first release that has it; the others have none yet.
        XCTAssertEqual(AccountSession.keepsDataSince, ["ios": "1.0.7"], "added by the release that has it, with that release's own number")
        XCTAssertFalse(session("ios", "1.0.7").losesDataOnReplacement)
        XCTAssertTrue(session("ios", "1.0.6").losesDataOnReplacement)
        for platform in ["macos", "android", "windows"] { XCTAssertTrue(session(platform, "99.0").losesDataOnReplacement, platform) }
    }

    func testListIsStrictAndCurrentDeviceComesFirst() async {
        replies["/account/sessions"] = .success(reply([row("other"), row("current", current: true)]))
        let store = store()
        await load(store)
        XCTAssertEqual(store.sessions?.map(\.id), ["current", "other"])
        XCTAssertEqual(store.current?.versionLine, "Zeyt 1.0.0 · iOS 26.0")
        XCTAssertEqual(store.others.first?.locationTitle, "Москва, Россия")
        XCTAssertEqual(store.others.first?.locationObservedAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertNil(store.error)
    }

    func testMalformedListDoesNotBecomeAnIncompleteSecurityView() async {
        replies["/account/sessions"] = .success(reply([row("current", current: true), ["id": "broken"]]))
        let store = store()
        await load(store)
        XCTAssertNil(store.sessions)
        XCTAssertEqual(store.error, "Invalid server response.")
        XCTAssertFalse(store.loading)
    }

    func testOlderSessionsMayHaveNoLocation() async {
        var older = row("current", current: true)
        for key in ["location_city", "location_country_code", "location_observed_at"] { older[key] = NSNull() }
        replies["/account/sessions"] = .success(reply([older]))
        let store = store()
        await load(store)
        XCTAssertNil(store.current?.locationTitle)
        XCTAssertNil(store.current?.locationObservedAt)
        XCTAssertNil(store.error)
    }

    func testMalformedLocationRejectsTheWholeSecurityList() async {
        var invalid = row("current", current: true)
        invalid["location_observed_at"] = "today"
        replies["/account/sessions"] = .success(reply([invalid]))
        let store = store()
        await load(store)
        XCTAssertNil(store.sessions)
        XCTAssertEqual(store.error, "Invalid server response.")
    }

    func testRevocationUsesTheAuthoritativeReply() async {
        replies["/account/sessions"] = .success(reply([row("current", current: true), row("other")]))
        replies["/account/sessions/revoke"] = .success(reply([row("current", current: true)], revoked: 1))
        let store = store()
        await load(store)
        let step = await store.endSession("other")
        XCTAssertEqual(step, .done)
        XCTAssertEqual(calls.last?.1?["session_id"] as? String, "other")
        XCTAssertEqual(store.sessions?.map(\.id), ["current"])
        XCTAssertEqual(store.notice, "Session ended.")
    }

    func testEndingOthersAndAnAlreadyEndedSessionAreDifferent() async {
        replies["/account/sessions"] = .success(reply([row("current", current: true), row("other")]))
        replies["/account/sessions/revoke"] = .success(reply([row("current", current: true), row("other")], revoked: 0))
        let store = store()
        await load(store)
        let step = await store.endOtherSessions()
        XCTAssertEqual(step, .done)
        XCTAssertEqual(calls.last?.1?["others"] as? Bool, true)
        XCTAssertEqual(store.others.count, 1)
        XCTAssertEqual(store.notice, "The other sessions were already ended.")
    }

    func testFailureKeepsTheVisibleList() async {
        replies["/account/sessions"] = .success(reply([row("current", current: true), row("other")]))
        replies["/account/sessions/revoke"] = .failure(ApiError(message: "Нет ответа от сервера.", status: 0))
        let store = store()
        await load(store)
        let step = await store.endSession("other")
        XCTAssertEqual(step, .failed)
        XCTAssertEqual(store.sessions?.count, 2)
        XCTAssertTrue(store.notice?.contains("Refresh the list") == true)
        XCTAssertNil(store.pending)
    }

    func testNewestListResponseWins() async {
        var requests: [CheckedContinuation<Data, Error>] = []
        let store = SessionsStore(preview: false) { _, _ in
            try await withCheckedThrowingContinuation { requests.append($0) }
        }
        store.load(); await settle()
        store.load(); await settle()
        XCTAssertEqual(requests.count, 2)
        requests[1].resume(returning: reply([row("current", current: true), row("new")]))
        await settle()
        requests[0].resume(returning: reply([row("current", current: true), row("old")]))
        await settle()
        XCTAssertEqual(store.sessions?.map(\.id), ["current", "new"])
    }

    func testDuplicateRevocationIsRefused() async {
        var requests: [CheckedContinuation<Data, Error>] = []
        let store = SessionsStore(preview: false) { _, _ in
            try await withCheckedThrowingContinuation { requests.append($0) }
        }
        store.load(); await settle()
        requests[0].resume(returning: reply([row("current", current: true), row("other")]))
        await settle()
        let first = Task { await store.endSession("other") }
        await settle()
        let duplicate = await store.endSession("other")
        XCTAssertEqual(duplicate, .failed)
        XCTAssertEqual(requests.count, 2)
        requests[1].resume(returning: reply([row("current", current: true)], revoked: 1))
        let result = await first.value
        XCTAssertEqual(result, .done)
    }

    func testMutationInvalidatesAnOlderListRequest() async {
        var requests: [CheckedContinuation<Data, Error>] = []
        let store = SessionsStore(preview: false) { _, _ in
            try await withCheckedThrowingContinuation { requests.append($0) }
        }
        store.load(); await settle()
        requests[0].resume(returning: reply([row("current", current: true), row("other")]))
        await settle()
        store.load(); await settle()
        let mutation = Task { await store.endSession("other") }
        await settle()
        XCTAssertEqual(requests.count, 3)
        requests[2].resume(returning: reply([row("current", current: true)], revoked: 1))
        let result = await mutation.value
        XCTAssertEqual(result, .done)
        requests[1].resume(returning: reply([row("current", current: true), row("stale")]))
        await settle()
        XCTAssertEqual(store.sessions?.map(\.id), ["current"])
    }

    func testTeardownClearsDataAndDropsLateReplies() async {
        var continuation: CheckedContinuation<Data, Error>?
        let store = SessionsStore(preview: false) { _, _ in
            try await withCheckedThrowingContinuation { continuation = $0 }
        }
        store.load(); await settle()
        store.teardown()
        continuation?.resume(returning: reply([row("current", current: true)]))
        await settle()
        XCTAssertNil(store.sessions)
        XCTAssertNil(store.error)
    }

    func testDemonstrationNeverCallsTheServer() async {
        let store = store(preview: true)
        store.load()
        XCTAssertEqual(store.sessions?.count, 4)
        let step = await store.endSession("demo-android")
        XCTAssertEqual(step, .failed)
        XCTAssertTrue(calls.isEmpty)
    }
}
