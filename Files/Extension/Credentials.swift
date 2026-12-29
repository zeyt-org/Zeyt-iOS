import Foundation

/// The extension's own session (`POST /auth/companion`): an access token in memory,
/// refreshed with the one-use secret kept in the shared keychain. The Rust part asks before each call to the service;
/// nil means nothing is sent this time: the session is over (Zeyt signed out, or «Файлы» was turned off), or the service
/// could not be reached and the token held here has run out — the engine tries again later.
final class FilesCredentials: DriveCredentials, @unchecked Sendable {
    /// `sid` of an access token: its payload is read, not checked (the server checks it).
    static func session(of token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload), let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return object["sid"] as? String
    }

    /// What the refresh touches outside: the keychain and the network (a check gives its own, Files/scripts/credentials-check.sh).
    struct Outside {
        var secret: () -> String? = { FilesShared.refreshSecret() }
        var save: (String) -> Bool = { FilesShared.saveRefresh($0) }
        var named: (String) -> Void = { FilesShared.saveFilesSession($0) }
        var session: URLSession = .shared
        var pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
        var now: () -> Date = Date.init
    }

    /// The session as this process knows it, one for all the credentials it makes: joining, entering the code and the
    /// open storage each made their own, and each refreshed the one-use secret for itself — a waiting device every 2 s,
    /// and two of them at once could rotate it twice. The token belongs to the secret it came with: once the keychain
    /// holds another (turned off and on again, another account) or none, it is never given.
    final class State: @unchecked Sendable {
        static let process = State()
        fileprivate let lock = NSLock()
        fileprivate var token: String?
        fileprivate var expires = Date.distantPast
        /// The refresh secret kept with `token`.
        fileprivate var from: String?
        fileprivate var refreshed = Date.distantPast
        /// A secret the service refused (401): never shown again, so a session that is over does not reach the service
        /// at every call of the engine. Another secret in the keychain (Zeyt turned «Файлы» on again) is tried.
        fileprivate var refused: String?

        /// The service refused the token held here (a 401 of a request, `drive_reach`): the next call refreshes it, not
        /// before a minute after the last refresh — a request still on its way with the earlier token refuses it too.
        func tokenRefused(now: Date = Date()) {
            lock.lock(); defer { lock.unlock() }
            guard token != nil, now.timeIntervalSince(refreshed) >= 60 else { return }
            expires = .distantPast
        }

        /// The session being ended (FileProviderExtension.erase, letGo): `read` runs while no refresh can, and the secret
        /// it gives is never refreshed in this process after — so the one written down for `/auth/logout` is the session's
        /// last, and a refresh cannot rotate it meanwhile. The token held for it goes. Another secret in the keychain (turned
        /// on again) is refreshed as usual. `read` gives nil when there is nothing to end.
        @discardableResult func retire(_ read: () -> String?) -> String? {
            lock.lock(); defer { lock.unlock() }
            guard let secret = read() else { return nil }
            drop()
            refused = secret
            return secret
        }

        /// Under the lock.
        fileprivate func drop() { token = nil; expires = .distantPast; from = nil }
    }

    /// Tries of one refresh when the service does not answer, is busy (429) or fails (5xx), and the pauses between them.
    static let pauses: [TimeInterval] = [1, 3]
    /// The longest a `Retry-After` of a 429 is waited for here; a longer one waits for the engine's next call.
    static let longestPause: TimeInterval = 10

    private let accounts: String
    private let outside: Outside
    private let state: State

    init(accounts: String, outside: Outside = Outside(), state: State = .process) {
        self.accounts = accounts; self.outside = outside; self.state = state
    }

    func accessToken() -> String? {
        // One refresh at a time in the process: a secret is rotated once, and the others wait for its token.
        state.lock.lock(); defer { state.lock.unlock() }
        // The session in the keychain now: none once Zeyt signed out or «Файлы» were turned off.
        guard let secret = outside.secret() else {
            state.drop()
            return nil
        }
        if state.from != secret { state.drop() }
        let now = outside.now()
        if let token = state.token, state.expires > now.addingTimeInterval(60) { return token }
        if secret == state.refused { return nil }
        guard let url = URL(string: accounts + "/auth/refresh") else { return nil }
        for attempt in 0...Self.pauses.count {
            let answer = refresh(secret, url)
            switch answer.status {
            case 200:
                if let object = answer.object, let access = object["access_token"] as? String, let next = object["refresh_token"] as? String {
                    // The new secret is kept before the token is used: a lost write would sign the extension out. Not
                    // kept: the token is not used either, and the same secret goes again as the retry of a lost reply.
                    guard outside.save(next) else { return nil }
                    state.token = access
                    state.from = next
                    state.refreshed = outside.now()
                    // The app names this session when it registers the File Provider push (FilesShared.filesSession).
                    if let session = Self.session(of: access) { outside.named(session) }
                    state.expires = outside.now().addingTimeInterval(TimeInterval((object["expires_in"] as? NSNumber)?.doubleValue ?? 600))
                    return access
                }
            case 401:
                // The session is over: nothing more is sent with it, and this secret is not shown again.
                state.drop()
                state.refused = secret
                return nil
            case 400..<500 where answer.status != 408 && answer.status != 429:
                // Refused for a reason a second try does not change.
                return held()
            default:
                break
            }
            // No answer, a timeout, busy or failing: the same secret again after a pause — `accounts` takes a secret shown
            // again as the retry of a lost reply (sessions::rotate), never as a theft.
            guard attempt < Self.pauses.count else { break }
            var wait = Self.pauses[attempt]
            if answer.status == 429, let after = answer.retryAfter { wait = min(max(wait, after), Self.longestPause) }
            outside.pause(wait)
        }
        return held()
    }

    /// The service could not be reached: the token held here while it still holds, never one that has run out. Under the
    /// lock.
    private func held() -> String? {
        guard let token = state.token, state.expires > outside.now() else { return nil }
        return token
    }

    private func refresh(_ secret: String, _ url: URL) -> (status: Int, object: [String: Any]?, retryAfter: TimeInterval?) {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["refresh_token": secret])
        let done = DispatchSemaphore(value: 0)
        var answer: (status: Int, object: [String: Any]?, retryAfter: TimeInterval?) = (0, nil, nil)
        outside.session.dataTask(with: request) { data, response, _ in
            let http = response as? HTTPURLResponse
            answer = (http?.statusCode ?? 0, data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] },
                      http?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init))
            done.signal()
        }.resume()
        done.wait()
        return answer
    }
}
