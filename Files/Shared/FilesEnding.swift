import Foundation
import os

/// A session of the extension to end at the server (FilesShared.endSession): written down before «Файлы» here are let
/// go for another account, and sent to `/auth/logout` until the server has ended it. It holds the session's refresh
/// secret, so it lives in the team's keychain group only (this device, never synced, FilesShared.write), goes as soon
/// as the server answers 2xx or 401, and goes after `keptFor` whatever happens: the refresh secret is dead by then.
/// Nothing of the secret is written to the log, only that a try was made and how it ended.
struct FilesEnding: Codable, Equatable {
    var secret: String
    /// The mobile API root (`…/api/mobile/v2`), FilesShared.Config.accounts.
    var base: String
    /// When it was written down.
    var at: Date

    /// Longer than any refresh secret lives (accounts: 30 days).
    static let keptFor: TimeInterval = 30 * 86_400
    private static let log = Logger(subsystem: "org.zeyt.mac.files", category: "ending")

    /// What is left after a try: nothing (ended, unknown to the server, or too old) or the same, for the next chance.
    enum Next: Equatable { case done, keep }

    /// One try: too old — given up without asking; else sent with `send` (the HTTP status, or nil without an answer).
    static func attempt(_ ending: FilesEnding, now: Date, send: (URLRequest) async -> Int?) async -> Next {
        if now.timeIntervalSince(ending.at) >= keptFor {
            log.info("a session to end is older than its refresh secret: given up")
            return .done
        }
        guard let request = request(ending) else { return .done }
        let status = await send(request)
        switch status {
        case let status? where (200..<300).contains(status) || status == 401:
            log.info("a session ended at the server (\(status, privacy: .public))")
            return .done
        case let status?:
            log.info("a session to end is kept for the next chance (\(status, privacy: .public))")
            return .keep
        case nil:
            log.info("a session to end is kept for the next chance (no answer)")
            return .keep
        }
    }

    /// `POST /auth/logout` with the refresh secret, as «Отключить файлы» sends it.
    static func request(_ ending: FilesEnding) -> URLRequest? {
        guard let url = URL(string: ending.base + "/auth/logout"),
              let body = try? JSONSerialization.data(withJSONObject: ["refresh_token": ending.secret]) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }
}
