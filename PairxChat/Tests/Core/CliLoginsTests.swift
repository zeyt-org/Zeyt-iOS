import XCTest
@testable import PairxChatCore

@MainActor final class CliLoginsTests: XCTestCase {
    private var calls: [(String, [String: Any]?)] = []
    private var replies: [String: Result<[String: Any], ApiError>] = [:]

    private func logins() -> CliLogins {
        CliLogins { [unowned self] path, body in
            self.calls.append((path, body.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }))
            switch self.replies[path] {
            case .success(let value): return try JSONSerialization.data(withJSONObject: value)
            case .failure(let error): throw error
            case nil: throw ApiError(message: "unexpected \(path)", status: 500)
            }
        }
    }
    private static let sessions: [String: Any] = ["success": true, "sessions": [
        ["id": "phone", "current": true, "login_method": "email", "platform": "ios", "created_at": 1_600_000_000, "last_used_at": 1_700_000_100, "scope": "app"],
        ["id": "cli", "current": false, "login_method": "device", "platform": "cli", "app_version": "0.2.0", "device_name": "MacBook Ани",
         "created_at": 1_600_000_000, "last_used_at": 1_700_000_000, "scope": "apps.dev"],
    ]]

    func testTheCodeIsReadAsTheServiceReadsIt() {
        XCTAssertEqual(CliCode.normalize("bcdf-ghjk"), "BCDFGHJK")
        XCTAssertEqual(CliCode.normalize(" BCDF GHJK "), "BCDFGHJK")
        XCTAssertEqual(CliCode.normalize("снкм–ртхв"), "CHKMPTXB", "a Russian keyboard's look-alikes")
        for bad in ["", "BCDF-GHJ", "ABCD-EFGH", "BCDF-GHJ1", "BCDF-GHJKL", "BCDF-GHJЖ"] { XCTAssertNil(CliCode.normalize(bad), bad) }
        XCTAssertEqual(CliCode.format("bcd"), "BCD")
        XCTAssertEqual(CliCode.format("bcdfg"), "BCDF-G")
        XCTAssertEqual(CliCode.format("BCDF-GHJK-LMN"), "BCDF-GHJK")
        XCTAssertEqual(CliCode.format("bа1с-dfgh"), "BCDF-GH", "vowels and digits are dropped as typed")
    }

    func testLookupDecideAndTheSessions() async throws {
        replies["/auth/cli/lookup"] = .success(["success": true, "device": ["name": "MacBook Ани", "platform": "macOS", "app_version": "0.2.0"],
                                                "network": "10.0.0.0/24", "created_at": 1_700_000_000, "expires_at": 1_700_000_600])
        replies["/auth/cli/confirm"] = .success(["success": true])
        replies["/account/sessions"] = .success(Self.sessions)
        replies["/account/sessions/revoke"] = .success(["success": true, "sessions": [(Self.sessions["sessions"] as! [[String: Any]])[0]]])
        let logins = logins()
        let asked = try await logins.lookup("bcdf ghjk")
        XCTAssertEqual(asked, CliRequest(computer: "MacBook Ани", system: "macOS", version: "0.2.0", network: "10.0.0.0/24", requested: Date(timeIntervalSince1970: 1_700_000_000)))
        try await logins.decide("BCDF-GHJK", allow: true)
        XCTAssertEqual(calls.map(\.0), ["/auth/cli/lookup", "/auth/cli/confirm"])
        XCTAssertEqual(calls[0].1?["code"] as? String, "BCDFGHJK")
        XCTAssertEqual(calls[1].1?["allow"] as? Bool, true)
        // Only the CLI's sessions, not the phones.
        let listed = try await logins.sessions()
        XCTAssertEqual(listed.map(\.id), ["cli"])
        XCTAssertEqual(listed[0].title, "MacBook Ани")
        let remaining = try await logins.end("cli")
        XCTAssertEqual(remaining, [])
        XCTAssertEqual(calls.last?.1?["session_id"] as? String, "cli")
    }

    func testAWrongCodeNeverLeavesTheDevice() async {
        let logins = logins()
        do { _ = try await logins.lookup("ABCD-EFGH"); XCTFail("accepted") } catch { XCTAssertEqual((error as? ApiError)?.message, CliLogins.badCode) }
        replies["/auth/cli/lookup"] = .failure(ApiError(message: "Код не найден или истёк.", status: 400))
        do { _ = try await logins.lookup("BCDF-GHJK"); XCTFail("accepted") } catch { XCTAssertEqual((error as? ApiError)?.message, "Код не найден или истёк.") }
        XCTAssertEqual(calls.count, 1)
    }

    func testTheDemonstrationSendsNothing() async throws {
        let demo = CliLogins(request: nil)
        XCTAssertTrue(demo.demonstration)
        let asked = try await demo.lookup("BCDF-GHJK")
        XCTAssertEqual(asked.computer, "MacBook")
        try await demo.decide("BCDF-GHJK", allow: true)
        let listed = try await demo.sessions()
        XCTAssertEqual(listed.count, 1)
        let remaining = try await demo.end(listed[0].id)
        XCTAssertEqual(remaining, [])
    }

    func testDevicesNameTheCli() throws {
        let devices = try SessionsReply.decode(try JSONSerialization.data(withJSONObject: Self.sessions)).sessions
        XCTAssertEqual(devices[1].title, "MacBook Ани")
        XCTAssertEqual(devices[1].versionLine, "Zeyt CLI 0.2.0 · apps only")
        XCTAssertEqual(devices[1].scope, "apps.dev")
    }
}
