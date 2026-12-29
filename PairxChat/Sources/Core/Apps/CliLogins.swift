import Foundation

/// The code `pairx login` shows: eight letters without vowels and
/// look-alikes, shown as `BCDF-GHJK`. Read the way the accounts service reads it (`src/cli.rs`).
enum CliCode {
    static let alphabet = Set("BCDFGHJKLMNPQRSTVWXZ")
    /// Cyrillic letters that look like Latin ones: the code is often typed on a Russian keyboard.
    private static let lookAlike: [Character: Character] = ["В": "B", "С": "C", "Н": "H", "К": "K", "М": "M", "Р": "P", "Т": "T", "Х": "X"]

    private static func letters(_ typed: String) -> [Character] {
        typed.uppercased().compactMap { character -> Character? in
            let latin = lookAlike[character] ?? character
            return alphabet.contains(latin) ? latin : nil
        }
    }
    /// The eight letters to send; nil until the code is complete.
    static func normalize(_ typed: String) -> String? {
        let ascii = typed.uppercased().filter { !"- \u{2010}\u{2011}\u{2012}\u{2013}\u{2014}\u{2015}".contains($0) }.map { lookAlike[$0] ?? $0 }
        return ascii.count == 8 && ascii.allSatisfy(alphabet.contains) ? String(ascii) : nil
    }
    /// What the field shows while typing: the code's letters only, upper case, a dash after the fourth.
    static func format(_ typed: String) -> String {
        let kept = letters(typed).prefix(8)
        return kept.count > 4 ? String(kept.prefix(4)) + "-" + String(kept.dropFirst(4)) : String(kept)
    }
}

/// A computer that asks to sign the CLI in, as `auth/cli/lookup` describes it.
struct CliRequest: Equatable, Sendable {
    let computer: String?
    let system: String?
    let version: String?
    /// The network it asked from, cut to /24 (/48).
    let network: String?
    let requested: Date

    static func decode(_ data: Data) throws -> CliRequest {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let device = object["device"] as? [String: Any], let created = (object["created_at"] as? NSNumber)?.doubleValue else {
            throw ApiError(message: Strings.Apps.badResponse, status: 502)
        }
        return CliRequest(computer: device["name"] as? String, system: device["platform"] as? String, version: device["app_version"] as? String,
                          network: object["network"] as? String, requested: Date(timeIntervalSince1970: created))
    }
}

/// A signed-in CLI: a session of scope `apps.dev` in `account/sessions`.
struct CliSession: Identifiable, Equatable, Sendable {
    let id: String
    let computer: String?
    let version: String?
    let lastUsed: Date

    var title: String { computer.flatMap { $0.isEmpty ? nil : $0 } ?? Strings.Cli.computer }

    static func decode(_ data: Data) throws -> [CliSession] {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard let rows = object["sessions"] as? [[String: Any]] else { throw ApiError(message: Strings.Apps.badResponse, status: 502) }
        return rows.compactMap { row in
            guard row["scope"] as? String == "apps.dev", let id = row["id"] as? String, let used = (row["last_used_at"] as? NSNumber)?.doubleValue else { return nil }
            return CliSession(id: id, computer: row["device_name"] as? String, version: row["app_version"] as? String, lastUsed: Date(timeIntervalSince1970: used))
        }
    }
}

/// Signing the apps CLI in from «Профиль → Приложения → Вход в CLI», and its sessions there. Requests go to the accounts
/// service through the account's AuthClient (`body == nil` is a GET); the demonstration answers by itself and sends
/// nothing.
@MainActor final class CliLogins {
    typealias Request = @MainActor (String, Data?) async throws -> Data
    static var badCode: String { Strings.Cli.badCode }
    private let request: Request?
    private var demoSessions: [CliSession] = []

    /// Without `request` — the demonstration.
    init(request: Request?) { self.request = request }

    var demonstration: Bool { request == nil }

    /// Which computer asks with this code.
    func lookup(_ typed: String) async throws -> CliRequest {
        guard let code = CliCode.normalize(typed) else { throw ApiError(message: Self.badCode, status: 400) }
        guard let request else {
            return CliRequest(computer: "MacBook", system: "macOS", version: "0.2.0", network: nil, requested: Date().addingTimeInterval(-40))
        }
        return try CliRequest.decode(try await request("/auth/cli/lookup", try JSONSerialization.data(withJSONObject: ["code": code])))
    }

    /// Allows or refuses the sign-in; the CLI learns it on its next question.
    func decide(_ typed: String, allow: Bool) async throws {
        guard let code = CliCode.normalize(typed) else { throw ApiError(message: Self.badCode, status: 400) }
        guard let request else {
            if allow { demoSessions.insert(CliSession(id: "demo-\(code)", computer: "MacBook", version: "0.2.0", lastUsed: Date()), at: 0) }
            return
        }
        _ = try await request("/auth/cli/confirm", try JSONSerialization.data(withJSONObject: ["code": code, "allow": allow]))
    }

    func sessions() async throws -> [CliSession] {
        guard let request else { return demoSessions }
        return try CliSession.decode(try await request("/account/sessions", nil))
    }

    /// Ends one CLI session; the remaining ones.
    func end(_ id: String) async throws -> [CliSession] {
        guard let request else { demoSessions.removeAll { $0.id == id }; return demoSessions }
        return try CliSession.decode(try await request("/account/sessions/revoke", try JSONSerialization.data(withJSONObject: ["session_id": id])))
    }
}
