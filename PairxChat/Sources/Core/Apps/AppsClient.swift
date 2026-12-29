import Foundation

private struct QuickReply: Decodable { let app: AppInfo; let released: Bool; let findings: [AppFinding]?; let review: String? }
private struct AppReply: Decodable { let app: AppInfo; let owner: Bool }
private struct OpenReply: Decodable {
    struct Context: Decodable { let id: String; let kind: String }
    let context: Context
    let app: AppInfo
    let app_user: String?
    let launch_token: String?
    let snapshot: JSONValue?
    let needs_consent: [String]?
}
private struct ChangesReply: Decodable { let seq: Int64; let changes: [JSONValue]; let more: Bool; let too_long: Bool }
private struct GrantReply: Decodable { let permissions: [String] }
private struct PeopleReply: Decodable { let people: [String: String] }
private struct MeReply: Decodable { let opened: [OpenedApp]; let adult: Bool?; let `operator`: Bool?; let chats: [ChatApp]? }
private struct ChatsReply: Decodable { let chats: [ChatApp] }
private struct OfficialReply: Decodable { let apps: [OfficialApp] }
private struct SubmitReply: Decodable { struct Review: Decodable { let version: Int }; let review: Review }
private struct OwnedReply: Decodable { let apps: [OwnedApp] }
private struct VersionsReply: Decodable { let versions: [OwnVersion] }
private struct SourcesReply: Decodable { let sources: [AppSource] }
private struct ConnectReply: Decodable { let url: String }
private struct SourceReply: Decodable { let source: AppSource }
private struct ErrorReply: Decodable { let code: String?; let message: String? }

/// The apps service over HTTP. Every request carries the service's own 15-minute session token, which the `session`
/// closure gets through the app's AuthClient (`POST /session`), so the accounts token never leaves AuthClient. The
/// token is reused until a minute before it expires; a 401 gets one fresh token and one repeat. Tokens are never logged.
public actor AppsClient: AppsBackend {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    /// Lines of an SSE body; throws an `AppsError` when the server answers with an error status.
    public typealias StreamTransport = @Sendable (URLRequest) async throws -> AsyncThrowingStream<String, Error>
    public typealias Session = @Sendable () async throws -> (token: String, expiresAt: Double)

    private let base: URL
    private let developerBase: URL
    private let session: Session
    private let transport: Transport
    private let stream: StreamTransport
    private var token: (value: String, expiresAt: Double)?
    private var fetching: Task<(token: String, expiresAt: Double), Error>?

    /// `base` is `…/api/mobile/v2/apps`, `developerBase` is `…/api/apps/v1`.
    public init(base: URL, developerBase: URL, session: @escaping Session, transport: @escaping Transport = AppsClient.network,
                stream: @escaping StreamTransport = AppsClient.networkStream) {
        self.base = base; self.developerBase = developerBase; self.session = session; self.transport = transport; self.stream = stream
    }

    public static let network: Transport = { request in
        let (data, response) = try await ServerRoute.shared.send(request) { try await URLSession.shared.data(for: $0) }
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    public static let networkStream: StreamTransport = { request in
        let (bytes, response) = try await ServerRoute.shared.send(request) { try await URLSession.shared.bytes(for: $0) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            var body = Data()
            for try await byte in bytes {
                body.append(byte)
                if body.count >= 16 << 10 { break }
            }
            throw failure(body, status)
        }
        let lines = LineSource(bytes.lines)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    while let line = try await lines.next() { continuation.yield(line) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Requests

    /// A failure is left to the request itself, which asks for the token anew.
    public func prepare() async { _ = try? await sessionToken() }

    public func quick(html: String, title: String?, ageRating: String?) async throws -> QuickResult {
        try await quick(["quick"], html: html, title: title, ageRating: ageRating)
    }

    public func quickVersion(app: String, html: String, title: String?, ageRating: String?) async throws -> QuickResult {
        try await quick([app, "quick"], html: html, title: title, ageRating: ageRating)
    }

    private func quick(_ path: [String], html: String, title: String?, ageRating: String?) async throws -> QuickResult {
        var body: [String: JSONValue] = ["html": .string(html)]
        if let title { body["title"] = .string(title) }
        if let ageRating { body["age_rating"] = .string(ageRating) }
        let reply = try decode(QuickReply.self, try await perform("POST", try url(base, path), body: body))
        return QuickResult(app: reply.app, released: reply.released, findings: reply.findings ?? [], review: reply.review)
    }

    public func app(_ id: String) async throws -> (info: AppInfo, owner: Bool) {
        let reply = try decode(AppReply.self, try await perform("GET", try url(base, [id])))
        return (reply.app, reply.owner)
    }

    /// The server always sends `application/octet-stream`; the bytes must hash to the name they were asked by.
    public func file(_ hash: String) async throws -> Data {
        guard AppsHash.isHash(hash) else { throw AppsError.notFound }
        let data = try await perform("GET", try url(base, ["files", hash]), accept: "application/octet-stream")
        guard AppsHash.sha256(data) == hash else {
            throw AppsError(code: "internal", message: Strings.Apps.fileDamagedDownload, status: 0)
        }
        return data
    }

    public func open(app: String, start: String?) async throws -> AppOpened {
        var body: [String: JSONValue] = ["app": .string(app)]
        if let start { body["start"] = .string(start) }
        return try await open(body, start: start)
    }
    public func open(contextToken: String, start: String?) async throws -> AppOpened {
        var body: [String: JSONValue] = ["context_token": .string(contextToken)]
        if let start { body["start"] = .string(start) }
        return try await open(body, start: start)
    }
    public func open(app: String, preview: Int) async throws -> AppOpened {
        try await open(["app": .string(app), "preview": .number(Double(preview))], start: nil)
    }
    private func open(_ body: [String: JSONValue], start: String?) async throws -> AppOpened {
        let reply = try decode(OpenReply.self, try await perform("POST", try url(base, ["open"]), body: body))
        return AppOpened(contextID: reply.context.id, contextKind: reply.context.kind, app: reply.app, appUser: reply.app_user,
                         launchToken: reply.launch_token, snapshot: reply.snapshot.map(Self.stripped), needsConsent: reply.needs_consent ?? [], start: start)
    }

    public func snapshot(context: String, chatToken: String?) async throws -> JSONValue {
        let data = try await perform("GET", try url(base, ["contexts", context, "snapshot"]), chatToken: chatToken)
        return Self.stripped(try decode(JSONValue.self, data))
    }

    public func changes(context: String, after: Int64, chatToken: String?) async throws -> AppChanges {
        let address = try url(base, ["contexts", context, "changes"], query: [URLQueryItem(name: "after", value: String(max(0, after)))])
        let reply = try decode(ChangesReply.self, try await perform("GET", address, chatToken: chatToken))
        return AppChanges(seq: reply.seq, changes: reply.changes, more: reply.more, tooLong: reply.too_long)
    }

    public func write(context: String, body: [String: JSONValue], chatToken: String?) async throws -> JSONValue {
        let data = try await perform("POST", try url(base, ["contexts", context, "write"]), body: body, chatToken: chatToken)
        return Self.stripped(try decode(JSONValue.self, data))
    }

    public func match(context: String, chatToken: String?) async throws -> JSONValue {
        let data = try await perform("GET", try url(base, ["contexts", context, "match"]), chatToken: chatToken)
        return try decode(JSONValue.self, data)["match"] ?? .null
    }

    public func matchAct(context: String, body: [String: JSONValue], chatToken: String?) async throws -> JSONValue {
        let data = try await perform("POST", try url(base, ["contexts", context, "match"]), body: body, chatToken: chatToken)
        return try decode(JSONValue.self, data)["match"] ?? .null
    }

    public func net(context: String, body: [String: JSONValue], chatToken: String?) async throws -> JSONValue {
        // The proxy may wait up to a minute for an API (the server's code `MAX_TIMEOUT`): give up after it, not before.
        let data = try await perform("POST", try url(base, ["contexts", context, "net"]), body: body, chatToken: chatToken, timeout: 75)
        return Self.stripped(try decode(JSONValue.self, data))
    }

    public func eraseMine(context: String, chatToken: String?) async throws {
        _ = try await perform("DELETE", try url(base, ["contexts", context, "mine"]), chatToken: chatToken)
    }

    public func people(context: String, accounts: [String], chatToken: String?) async throws -> [String: String] {
        let body: [String: JSONValue] = ["accounts": .array(accounts.map { .string($0) })]
        return try decode(PeopleReply.self, try await perform("POST", try url(base, ["contexts", context, "people"]), body: body, chatToken: chatToken)).people
    }

    public func grant(app: String, permissions: [String], version: Int?) async throws -> [String] {
        var body: [String: JSONValue] = ["permissions": .array(permissions.map { .string($0) })]
        if permissions.contains("network"), let version { body["version"] = .number(Double(version)) }
        return try decode(GrantReply.self, try await perform("POST", try url(base, [app, "grants"]), body: body)).permissions
    }

    public func revoke(app: String) async throws {
        _ = try await perform("DELETE", try url(base, [app, "grants"]))
    }

    public func addToChats(app: String) async throws -> [ChatApp] {
        try decode(ChatsReply.self, try await perform("PUT", try url(base, [app, "chats"]))).chats
    }

    public func removeFromChats(app: String) async throws -> [ChatApp] {
        try decode(ChatsReply.self, try await perform("DELETE", try url(base, [app, "chats"]))).chats
    }

    public func orderChats(_ apps: [String]) async throws -> [ChatApp] {
        try decode(ChatsReply.self, try await perform("PUT", try url(base, ["chats", "order"]), body: ["apps": .array(apps.map { .string($0) })])).chats
    }

    public func declareAge(adult: Bool) async throws {
        _ = try await perform("POST", try url(base, ["age"]), body: ["adult": .bool(adult)])
    }

    public func report(app: String, reason: String, comment: String?) async throws {
        var body: [String: JSONValue] = ["reason": .string(reason)]
        if let comment { body["comment"] = .string(comment) }
        _ = try await perform("POST", try url(base, [app, "report"]), body: body)
    }

    public func me() async throws -> AppsMe {
        let reply = try decode(MeReply.self, try await perform("GET", try url(base, ["me"])))
        return AppsMe(opened: reply.opened, adult: reply.adult, isOperator: reply.operator == true, chats: reply.chats ?? [])
    }

    public func ownedApps() async throws -> [OwnedApp] {
        try decode(OwnedReply.self, try await perform("GET", try url(developerBase, ["apps"]))).apps
    }

    public func newestVersion(app: String) async throws -> OwnVersion? {
        try decode(VersionsReply.self, try await perform("GET", try url(developerBase, ["apps", app]))).versions.max { $0.number < $1.number }
    }

    public func catalog(query: String?, category: String?, offset: Int) async throws -> CatalogPage {
        var items = [URLQueryItem(name: "offset", value: String(max(0, offset)))]
        if let query = query?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty { items.append(URLQueryItem(name: "q", value: String(query.prefix(64)))) }
        if let category, AppsHash.isSegment(category) { items.append(URLQueryItem(name: "category", value: category)) }
        return try decode(CatalogPage.self, try await perform("GET", try url(base, ["catalog"], query: items)))
    }

    public func submitToCatalog(app: String, submission: CatalogSubmission) async throws -> Int {
        var body: [String: JSONValue] = ["slug": .string(submission.slug), "category": .string(submission.category)]
        if let summary = submission.summary { body["summary"] = .string(summary) }
        if let terms = submission.terms { body["terms"] = .number(Double(terms)) }
        if let version = submission.version { body["version"] = .number(Double(version)) }
        return try decode(SubmitReply.self, try await perform("POST", try url(base, [app, "catalog"]), body: body)).review.version
    }

    public func leaveCatalog(app: String) async throws {
        _ = try await perform("DELETE", try url(base, [app, "catalog"]))
    }

    public func officialApps() async throws -> [OfficialApp] {
        try decode(OfficialReply.self, try await perform("GET", try url(base, ["official"]))).apps
    }

    public func sources() async throws -> [AppSource] {
        try decode(SourcesReply.self, try await perform("GET", try url(base, ["sources"]))).sources
    }

    public func github() async throws -> GitHubAccount {
        try decode(GitHubAccount.self, try await perform("GET", try url(base, ["github"])))
    }

    public func connectGitHub(choose: Bool) async throws -> URL {
        let reply = try decode(ConnectReply.self, try await perform("POST", try url(base, ["github", "connect"]), body: choose ? ["choose": true] : [:]))
        guard let page = URL(string: reply.url), GitHubPass.opens(page) else { throw AppsError.badReply }
        return page
    }

    public func completeGitHub(code: String, state: String) async throws -> GitHubAccount {
        try decode(GitHubAccount.self, try await perform("POST", try url(base, ["github", "complete"]), body: ["code": .string(code), "state": .string(state)], timeout: 60))
    }

    public func disconnectGitHub() async throws {
        _ = try await perform("DELETE", try url(base, ["github"]))
    }

    public func addSource(repository: Int64, branch: String?, folder: String?, terms: Int?) async throws -> AppSource {
        var body: [String: JSONValue] = ["repository_id": .number(Double(repository))]
        if let branch { body["branch"] = .string(branch) }
        if let folder { body["folder"] = .string(folder) }
        if let terms { body["terms"] = .number(Double(terms)) }
        return try decode(SourceReply.self, try await perform("POST", try url(base, ["sources"]), body: body)).source
    }

    /// The service downloads the whole repository (up to 50 MiB) before it answers.
    public func publishSource(_ id: String, release: Bool) async throws -> SourcePublish {
        try decode(SourcePublish.self, try await perform("POST", try url(base, ["sources", id, "publish"]), body: ["release": .bool(release)], timeout: 120))
    }

    public func removeSource(_ id: String) async throws {
        _ = try await perform("DELETE", try url(base, ["sources", id]))
    }

    public func release(app: String, version: Int) async throws {
        _ = try await perform("POST", try url(developerBase, ["apps", app, "release"]), body: ["version": .number(Double(version))])
    }

    public func servers(app: String) async throws -> AuthorServers {
        try decode(AuthorServers.self, try await perform("GET", try url(base, [app, "servers"])))
    }

    public func checkServers(app: String) async throws -> AuthorServers {
        try decode(AuthorServers.self, try await perform("POST", try url(base, [app, "servers", "check"]), timeout: 60))
    }

    public func moderationQueue() async throws -> ModerationQueue {
        try decode(ModerationQueue.self, try await perform("GET", try url(base, ["moderation"])))
    }

    public func moderationApp(_ id: String) async throws -> ModerationApp {
        try decode(ModerationApp.self, try await perform("GET", try url(base, ["moderation", "apps", id])))
    }

    public func decide(review: Int64, approve: Bool, note: String?) async throws {
        var body: [String: JSONValue] = ["approve": .bool(approve)]
        if let note { body["note"] = .string(note) }
        _ = try await perform("POST", try url(base, ["moderation", "reviews", String(review)]), body: body)
    }

    public func moderate(app: String, action: ModerationAction, reason: String?, version: Int?) async throws {
        var body: [String: JSONValue] = ["action": .string(action.rawValue)]
        if let reason { body["reason"] = .string(reason) }
        if let version { body["version"] = .number(Double(version)) }
        _ = try await perform("POST", try url(base, ["moderation", "apps", app, "act"]), body: body)
    }

    /// Opens the SSE stream; a 401 at the start gets one fresh session token, like any request.
    public func live(context: String, chatToken: String?) async throws -> AsyncThrowingStream<AppLive, Error> {
        let address = try url(base, ["contexts", context, "live"])
        var renewed = false
        while true {
            let used = try await sessionToken()
            // The server sends a keep-alive every 15 s, so a minute of silence means the connection is gone.
            let request = Self.request("GET", address, token: used, body: nil, chatToken: chatToken, accept: "text/event-stream", timeout: 60)
            do {
                return Self.parseEvents(try await stream(request))
            } catch let error as AppsError where error.status == 401 && !renewed {
                renewed = true
                forget(used)
            } catch let error as AppsError {
                throw error
            } catch {
                throw Self.transportFailure(error)
            }
        }
    }

    /// The hint of one SSE line: `data: {"seq": n}`, `data: {"match": n}` or `data: {"present": [id…]}`; comments (keep-alives), blank lines,
    /// other fields and what is not a hint are nil.
    public static func event(_ line: String) -> AppLive? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let value = try? JSONValue.parse(Data(payload.utf8)) else { return nil }
        if let seq = value["seq"]?.int64 { return .seq(seq) }
        if let match = value["match"]?.int64 { return .match(match) }
        guard case .array(let items)? = value["present"], items.count <= presentLimit else { return nil }
        var ids: [String] = []
        for item in items {
            guard let id = item.string, !id.isEmpty, id.count <= 64 else { return nil }
            if !ids.contains(id) { ids.append(id) }
        }
        return .present(ids)
    }

    /// The most a `present` hint names (`PRESENT_SHOWN` in the apps service).
    public static let presentLimit = 100

    /// SSE lines → their hints, in order.
    public static func parseEvents(_ lines: AsyncThrowingStream<String, Error>) -> AsyncThrowingStream<AppLive, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in lines {
                        if let hint = event(line) { continuation.yield(hint) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Plumbing

    /// The session token, fetched once for any number of concurrent requests.
    private func sessionToken() async throws -> String {
        if let token, token.expiresAt - 60 > Date().timeIntervalSince1970 { return token.value }
        if let fetching {
            do { return try await fetching.value.token } catch { throw Self.sessionFailure(error) }
        }
        let source = session
        let task = Task { try await source() }
        fetching = task
        do {
            let fresh = try await task.value
            if fetching == task { fetching = nil; token = (fresh.token, fresh.expiresAt) }
            return fresh.token
        } catch {
            if fetching == task { fetching = nil }
            throw Self.sessionFailure(error)
        }
    }

    /// Drops a token the server refused, unless another request already replaced it.
    private func forget(_ used: String) {
        if token?.value == used { token = nil }
    }

    private func perform(_ method: String, _ address: URL, body: [String: JSONValue]? = nil, chatToken: String? = nil,
                         accept: String = "application/json", timeout: TimeInterval = 30) async throws -> Data {
        let payload = body.map { JSONValue.object($0).encoded() }
        var renewed = false
        while true {
            let used = try await sessionToken()
            let request = Self.request(method, address, token: used, body: payload, chatToken: chatToken, accept: accept, timeout: timeout)
            let data: Data, status: Int
            do { (data, status) = try await transport(request) } catch { throw Self.transportFailure(error) }
            if status == 401 && !renewed {
                renewed = true
                forget(used)
                continue
            }
            guard (200..<300).contains(status) else { throw Self.failure(data, status) }
            return data
        }
    }

    private static func request(_ method: String, _ address: URL, token: String, body: Data?, chatToken: String?, accept: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: address, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        AppLanguage.tell(&request)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let chatToken { request.setValue(chatToken, forHTTPHeaderField: "X-Pairx-Context") }
        return request
    }

    /// Path segments are ids and hashes; anything that could change the path is refused before it is sent.
    private func url(_ root: URL, _ segments: [String], query: [URLQueryItem] = []) throws -> URL {
        guard segments.allSatisfy(AppsHash.isSegment) else { throw AppsError.unsupported(Strings.Apps.badAddress) }
        let address = segments.reduce(root) { $0.appendingPathComponent($1) }
        guard !query.isEmpty else { return address }
        guard var parts = URLComponents(url: address, resolvingAgainstBaseURL: false) else { throw AppsError.unsupported(Strings.Apps.badAddress) }
        parts.queryItems = query
        guard let result = parts.url else { throw AppsError.unsupported(Strings.Apps.badAddress) }
        return result
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw AppsError.badReply }
    }

    /// The `success` flag is the transport's, not the app's data.
    private static func stripped(_ value: JSONValue) -> JSONValue {
        guard case .object(var object) = value else { return value }
        object["success"] = nil
        return .object(object)
    }

    /// `{"success": false, "code", "message"}` → AppsError; a body that is not the service's (a proxy's page) is `internal`.
    static func failure(_ data: Data, _ status: Int) -> AppsError {
        if let reply = try? JSONDecoder().decode(ErrorReply.self, from: data), let code = reply.code, !code.isEmpty {
            return AppsError(code: code, message: reply.message ?? Strings.Cli.requestFailed, status: status)
        }
        if status == 429 { return AppsError(code: "rate_limited", message: Strings.Apps.rateLimited, status: status) }
        return AppsError(code: "internal", message: Strings.Apps.serviceUnavailable, status: status)
    }

    private static func transportFailure(_ error: Error) -> Error {
        if error is CancellationError || Task.isCancelled { return CancellationError() }
        return error as? AppsError ?? AppsError.offline
    }

    /// The session closure fails like AuthClient: status 0 is no connection, a 401 is a signed-out account.
    private static func sessionFailure(_ error: Error) -> Error {
        switch error {
        case let error as AppsError: return error
        case is CancellationError: return error
        case let error as ApiError where error.status == 0: return AppsError.offline
        case let error as ApiError: return AppsError(code: error.status == 401 ? "forbidden" : "internal", message: error.message, status: error.status)
        case is URLError: return AppsError.offline
        default: return AppsError(code: "internal", message: Strings.Apps.sessionFailed, status: 0)
        }
    }
}

/// Hands the lines of one response body to the task that reads them; only that task ever calls `next()`.
private final class LineSource: @unchecked Sendable {
    private var iterator: AsyncLineSequence<URLSession.AsyncBytes>.AsyncIterator
    init(_ lines: AsyncLineSequence<URLSession.AsyncBytes>) { iterator = lines.makeAsyncIterator() }
    func next() async throws -> String? { try await iterator.next() }
}
