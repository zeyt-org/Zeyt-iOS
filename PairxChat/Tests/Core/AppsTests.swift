import XCTest
@testable import PairxChatCore

final class AppsTests: XCTestCase {
    /// The demonstration's apps go out like any app: their ids must pass the same check (22 base62 characters).
    func testDemoCatalogIdsAreAppIds() {
        for entry in TestApps.entries { XCTAssertTrue(AppRef.isID(entry.id), entry.id) }
    }

    // MARK: Helpers

    private actor Log {
        var requests: [URLRequest] = []
        var sessions = 0
        var flag = false
        func add(_ request: URLRequest) { requests.append(request) }
        func session() -> (token: String, expiresAt: Double) {
            sessions += 1
            return ("s\(sessions)", Date().timeIntervalSince1970 + 900)
        }
        func set(_ value: Bool) { flag = value }
    }
    private struct Offline: Error {}

    private static let base = URL(string: "https://api.example.invalid/api/mobile/v2/apps")!
    private static let developer = URL(string: "https://api.example.invalid/api/apps/v1")!
    private static let appID = "App0000000000000000001"
    private static let contextID = "Ctx0000000000000000001"
    private static let html = "<title>Очередь</title>"
    private static var appJSON: [String: Any] {
        let hash = AppsHash.sha256(Data(html.utf8))
        return ["id": appID, "name": "Очередь", "link": "https://zeyt.me/app/\(appID)", "origin": "quick",
                "version": ["number": 1, "hash": hash, "state": "checked",
                            "manifest": ["manifest_version": 1, "name": "Очередь", "min_bridge": "1.0",
                                         "stores": ["queue": ["type": "log", "writers": "everyone", "per_user_limit": NSNull()]]],
                            "files": [["path": "index.html", "hash": hash, "size": html.utf8.count, "mime": "text/html"]]]]
    }
    private static func reply(_ value: [String: Any], _ status: Int = 200) -> (Data, Int) { (try! JSONSerialization.data(withJSONObject: value), status) }
    private func client(_ log: Log, transport: @escaping AppsClient.Transport,
                        stream: @escaping AppsClient.StreamTransport = { _ in throw Offline() }) -> AppsClient {
        AppsClient(base: Self.base, developerBase: Self.developer, session: { await log.session() }, transport: transport, stream: stream)
    }
    private func failure(_ work: () async throws -> Void) async -> AppsError? {
        do { try await work(); return nil } catch { return error as? AppsError ?? AppsError(code: "other", message: "\(error)", status: -1) }
    }
    private static func lines(_ values: [String]) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            for value in values { continuation.yield(value) }
            continuation.finish()
        }
    }
    private static func collect(_ stream: AsyncThrowingStream<AppLive, Error>) async throws -> [AppLive] {
        var values: [AppLive] = []
        for try await value in stream { values.append(value) }
        return values
    }
    private static func writeID() -> JSONValue { .string(UUID().uuidString.lowercased()) }

    // MARK: JSONValue and the manifest

    func testJSONValueKeepsBoolsAndNumbersApart() throws {
        let text = #"{"yes":true,"one":1,"zero":0,"half":1.5,"none":null,"text":"x","list":[false,2,"3"],"big":9007199254740991}"#
        let value = try JSONValue.parse(Data(text.utf8))
        XCTAssertEqual(value["yes"], .bool(true))
        XCTAssertEqual(value["one"], .number(1))
        XCTAssertEqual(value["zero"]?.bool, nil)
        XCTAssertEqual(value["zero"]?.int, 0)
        XCTAssertEqual(value["half"]?.double, 1.5)
        XCTAssertNil(value["half"]?.int)
        XCTAssertEqual(value["none"], .null)
        XCTAssertEqual(value["list"], [false, 2, "3"])
        XCTAssertEqual(value["big"]?.int64, 9_007_199_254_740_991)
        XCTAssertEqual(try JSONValue.parse(value.encoded()), value)
        // Integers are written without a fraction.
        XCTAssertEqual(String(data: JSONValue.array([1, 2.5]).encoded(), encoding: .utf8), "[1,2.5]")

        let foundation = try JSONSerialization.jsonObject(with: Data(text.utf8))
        let bridged = JSONValue(any: foundation)
        XCTAssertEqual(bridged, value)
        let back = try JSONSerialization.data(withJSONObject: bridged.any)
        XCTAssertEqual(try JSONValue.parse(back), value)
        XCTAssertEqual(JSONValue(any: true), .bool(true))
        XCTAssertEqual(JSONValue(any: 1), .number(1))
        XCTAssertEqual(JSONValue(any: NSNumber(value: 0)), .number(0))
        XCTAssertEqual(JSONValue(any: nil), .null)
        XCTAssertTrue(JSONValue.bool(false).any as? Bool == false)
    }

    func testManifestDecodesLenientlyWithDefaults() throws {
        let text = #"{"manifest_version":1,"name":"Голосование","permissions":"не список","locales":{"en":{"name":"Vote"}},"#
            + #""stores":{"votes":{"type":"counter","per_user_limit":1},"queue":{"type":"log","writers":"admins"}},"unknown":[1]}"#
        let manifest = try JSONDecoder().decode(AppManifest.self, from: Data(text.utf8))
        XCTAssertEqual(manifest.name, "Голосование")
        XCTAssertEqual(manifest.description, "")
        XCTAssertNil(manifest.icon)
        XCTAssertEqual(manifest.version, "1.0.0")
        XCTAssertEqual(manifest.entry, "index.html")
        XCTAssertEqual(manifest.contexts, ["chat", "personal"])
        XCTAssertEqual(manifest.permissions, [])
        XCTAssertEqual(manifest.age_rating, "all")
        XCTAssertNil(manifest.background_color)
        XCTAssertEqual(manifest.stores["votes"], AppStoreSpec(type: "counter", writers: nil, per_user_limit: 1))
        XCTAssertEqual(manifest.stores["queue"]?.writers, "admins")
        let empty = try JSONDecoder().decode(AppManifest.self, from: Data("{}".utf8))
        XCTAssertEqual(empty, AppManifest(name: ""))
        let info = try JSONDecoder().decode(AppInfo.self, from: JSONSerialization.data(withJSONObject: Self.appJSON))
        XCTAssertEqual(info.version.manifest.stores["queue"]?.type, "log")
        XCTAssertEqual(info.version.files.first?.path, "index.html")
    }

    /// The same rules and texts as the service's `check_upgrade`, one problem per store rule, by store name.
    func testManifestUpgradeRulesFollowTheService() {
        let released = AppManifest(name: "Опрос", stores: [
            "votes": AppStoreSpec(type: "counter", writers: "everyone", per_user_limit: 2),
            "notes": AppStoreSpec(type: "doc", writers: "admins"),
            "queue": AppStoreSpec(type: "log"),
        ])
        var next = released
        next.stores["extra"] = AppStoreSpec(type: "slot")
        next.stores["votes"]?.per_user_limit = 1
        next.stores["notes"]?.writers = "author"
        XCTAssertEqual(next.upgradeProblems(from: released), [])

        let looser = AppManifest(name: "Опрос", stores: [
            "votes": AppStoreSpec(type: "counter", writers: "everyone", per_user_limit: nil),
            "notes": AppStoreSpec(type: "slot", writers: "everyone"),
        ])
        XCTAssertEqual(looser.upgradeProblems(from: released), [
            "The type of the storage “notes” can’t change: a new storage is needed",
            "The write rule of “notes” can only get narrower: a wider one needs a new storage",
            "The storage “queue” can’t be removed: storages are only added",
            "per_user_limit of “votes” can only decrease: a larger one needs a new storage",
        ])
        let error = AppsError.unsupported(looser.upgradeProblems(from: released).joined(separator: "\n"))
        XCTAssertEqual(error.problems.count, 4)
        XCTAssertEqual(AppsError.offline.problems, ["No connection. Check the internet."])
    }

    // MARK: AppsClient

    func testClientSendsANewQuickVersionWithItsNameAndAge() async throws {
        let log = Log()
        let client = client(log) { request in
            await log.add(request)
            if request.url?.path == "/api/mobile/v2/apps/\(Self.appID)/quick", await log.flag {
                return Self.reply(["success": false, "code": "unsupported", "message": "Хранилище «queue» нельзя убрать: хранилища только добавляются\nОшибка два"], 400)
            }
            var app = Self.appJSON
            app["version"] = (app["version"] as? [String: Any] ?? [:]).merging(["number": 2, "state": "review"]) { $1 }
            return Self.reply(["success": true, "app": app, "released": false,
                               "findings": [["code": "webrtc", "path": "index.html", "detail": "RTCPeerConnection", "review": true]]])
        }
        let result = try await client.quickVersion(app: Self.appID, html: Self.html, title: "Очередь", ageRating: "18+")
        XCTAssertFalse(result.released)
        XCTAssertEqual(result.app.version.number, 2)
        XCTAssertEqual(result.findings, [AppFinding(code: "webrtc", path: "index.html", detail: "RTCPeerConnection", review: true)])
        let plain = try await client.quickVersion(app: Self.appID, html: Self.html, title: nil, ageRating: nil)
        XCTAssertEqual(plain.app.id, Self.appID)

        await log.set(true)
        let refused = await failure { _ = try await client.quickVersion(app: Self.appID, html: Self.html, title: nil, ageRating: nil) }
        XCTAssertEqual(refused?.code, "unsupported")
        XCTAssertEqual(refused?.problems, ["Хранилище «queue» нельзя убрать: хранилища только добавляются", "Ошибка два"])
        let notAnID = await failure { _ = try await client.quickVersion(app: "../quick", html: Self.html, title: nil, ageRating: nil) }
        XCTAssertEqual(notAnID?.code, "unsupported")

        let requests = await log.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests.map(\.httpMethod), ["POST", "POST", "POST"])
        XCTAssertEqual(requests[0].url?.path, "/api/mobile/v2/apps/\(Self.appID)/quick")
        XCTAssertEqual(try JSONValue.parse(requests[0].httpBody ?? Data()), ["html": .string(Self.html), "title": "Очередь", "age_rating": "18+"])
        XCTAssertEqual(try JSONValue.parse(requests[1].httpBody ?? Data()), ["html": .string(Self.html)])
    }

    func testClientReadsTheCatalogAndSendsSubmissionsAndVerdicts() async throws {
        let log = Log()
        let client = client(log) { request in
            await log.add(request)
            switch request.url?.path {
            case "/api/mobile/v2/apps/catalog":
                return Self.reply(["success": true, "categories": [["id": "study", "title": "Учёба"]], "next": 30,
                                   "apps": [["id": Self.appID, "slug": "lab_queue", "link": "https://zeyt.me/app/lab_queue", "name": "Очередь",
                                             "summary": "На защиту", "category": "study", "category_title": "Учёба", "publisher": "Анна",
                                             "age_rating": "18+", "version": 3, "icon": NSNull()]]])
            case "/api/mobile/v2/apps/\(Self.appID)/catalog":
                return Self.reply(["success": true, "review": ["id": 7, "state": "pending", "version": 3, "slug": "lab_queue"]])
            case "/api/mobile/v2/apps/official":
                return Self.reply(["success": true, "apps": [["id": Self.appID, "name": "Очередь", "slug": "queue", "link": "https://zeyt.me/app/queue"]]])
            case "/api/mobile/v2/apps/me":
                return Self.reply(["success": true, "opened": [], "adult": NSNull(), "operator": true])
            case "/api/mobile/v2/apps/moderation":
                return Self.reply(["success": true, "overdue": 1, "reports": [],
                                   "reviews": [["id": 7, "kind": "catalog", "app": ["id": Self.appID, "name": "Очередь"], "version": 3, "submitted_at": 1,
                                                "overdue": true, "listing": ["slug": "lab_queue", "category": "study", "summary": NSNull(), "publisher": "Анна"],
                                                "signs": 0, "listed": false]]])
            default:
                return Self.reply(["success": true])
            }
        }
        let page = try await client.catalog(query: "  очередь ", category: "study", offset: 30)
        XCTAssertEqual(page.categories, [CatalogCategory(id: "study", title: "Учёба")])
        XCTAssertEqual(page.next, 30)
        XCTAssertEqual(page.apps.first?.slug, "lab_queue")
        XCTAssertTrue(page.apps.first?.adult == true)
        let version = try await client.submitToCatalog(app: Self.appID, submission: CatalogSubmission(slug: "lab_queue", category: "study", summary: nil, terms: 1))
        XCTAssertEqual(version, 3)
        try await client.leaveCatalog(app: Self.appID)
        let official = try await client.officialApps()
        XCTAssertEqual(official, [OfficialApp(id: Self.appID, name: "Очередь", slug: "queue", link: "https://zeyt.me/app/queue")])
        let me = try await client.me()
        XCTAssertTrue(me.isOperator)
        let queue = try await client.moderationQueue()
        XCTAssertEqual(queue.reviews.first?.listing?.slug, "lab_queue")
        try await client.decide(review: 7, approve: false, note: "Кнопка не работает")
        try await client.moderate(app: Self.appID, action: .blockCode, reason: "вред", version: 2)

        let requests = await log.requests
        let catalog = URLComponents(url: requests[0].url!, resolvingAgainstBaseURL: false)!
        XCTAssertEqual(Set(catalog.queryItems ?? []), [URLQueryItem(name: "offset", value: "30"), URLQueryItem(name: "q", value: "очередь"), URLQueryItem(name: "category", value: "study")])
        XCTAssertEqual(try JSONValue.parse(requests[1].httpBody ?? Data()), ["slug": "lab_queue", "category": "study", "terms": 1])
        XCTAssertEqual(requests[2].httpMethod, "DELETE")
        XCTAssertEqual(requests[6].url?.path, "/api/mobile/v2/apps/moderation/reviews/7")
        XCTAssertEqual(try JSONValue.parse(requests[6].httpBody ?? Data()), ["approve": false, "note": "Кнопка не работает"])
        XCTAssertEqual(requests[7].url?.path, "/api/mobile/v2/apps/moderation/apps/\(Self.appID)/act")
        XCTAssertEqual(try JSONValue.parse(requests[7].httpBody ?? Data()), ["action": "block_code", "reason": "вред", "version": 2])
    }

    func testShortNamesFollowTheService() {
        for slug in ["lab_queue", "abc", "a1_", "q23456789012345678901".dropLast().description] { XCTAssertTrue(CatalogSubmission.isSlug(slug), slug) }
        for slug in ["ab", "1abc", "Lab", "lab-queue", "лаба", "", String(repeating: "a", count: 21), "App0000000000000000001"] {
            XCTAssertFalse(CatalogSubmission.isSlug(slug), slug)
        }
    }

    func testClientReusesTheSessionTokenAndRenewsItOnceAfter401() async throws {
        let log = Log()
        let client = client(log) { request in
            await log.add(request)
            let refused = await log.flag
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer s1" && refused { return Self.reply(["success": false, "code": "forbidden", "message": "Войдите в аккаунт."], 401) }
            return Self.reply(["success": true, "opened": [["id": Self.appID, "name": "Очередь", "permissions": ["storage"], "granted_at": 1_760_000_000]], "adult": NSNull()])
        }
        let first = try await client.me()
        _ = try await client.me()
        XCTAssertEqual(first, AppsMe(opened: [OpenedApp(id: Self.appID, name: "Очередь", permissions: ["storage"], granted_at: 1_760_000_000)], adult: nil))
        var sessions = await log.sessions
        XCTAssertEqual(sessions, 1)

        await log.set(true)
        _ = try await client.me()
        sessions = await log.sessions
        XCTAssertEqual(sessions, 2)
        let headers = await log.requests.map { $0.value(forHTTPHeaderField: "Authorization") }
        XCTAssertEqual(headers, ["Bearer s1", "Bearer s1", "Bearer s1", "Bearer s2"])

        // s2 is reused; once it is refused too, one renewal (s3) and no loop.
        await log.set(false)
        let client2 = self.client(log) { request in
            await log.add(request)
            return Self.reply(["success": false, "code": "forbidden", "message": "Войдите в аккаунт."], 401)
        }
        let error = await failure { _ = try await client2.me() }
        XCTAssertEqual(error, AppsError(code: "forbidden", message: "Войдите в аккаунт.", status: 401))
        sessions = await log.sessions
        XCTAssertEqual(sessions, 4)
    }

    func testPreparingGetsTheSessionTokenForTheRequestThatFollows() async throws {
        let log = Log()
        let client = client(log) { request in
            await log.add(request)
            return Self.reply(["success": true, "apps": []])
        }
        await client.prepare()
        await client.prepare()
        var requests = await log.requests.count
        XCTAssertEqual(requests, 0)
        _ = try await client.officialApps()
        requests = await log.requests.count
        XCTAssertEqual(requests, 1)
        let sessions = await log.sessions
        XCTAssertEqual(sessions, 1)
    }

    func testClientRoutesHeadersAndBodies() async throws {
        let log = Log()
        let client = client(log) { request in
            await log.add(request)
            switch request.url?.path ?? "" {
            case "/api/mobile/v2/apps/contexts/\(Self.contextID)/snapshot":
                return Self.reply(["success": true, "seq": 4, "private": [:], "stores": [:]])
            case "/api/mobile/v2/apps/contexts/\(Self.contextID)/changes":
                return Self.reply(["success": true, "seq": 6, "changes": [["op": "log", "entry": 5, "seq": 5, "store": "queue"]], "more": true, "too_long": false])
            case "/api/mobile/v2/apps/contexts/\(Self.contextID)/write":
                return Self.reply(["success": true, "entry": 7, "at": 1_760_000_000, "seq": 7])
            case "/api/apps/v1/apps":
                return Self.reply(["success": true, "apps": [["id": Self.appID, "name": "Очередь", "origin": "quick", "released": 2, "blocked": false]]])
            case "/api/mobile/v2/apps/\(Self.appID)/grants" where request.httpMethod == "POST":
                return Self.reply(["success": true, "permissions": ["storage", "profile.basic"]])
            default:
                return Self.reply(["success": true])
            }
        }
        let snapshot = try await client.snapshot(context: Self.contextID, chatToken: "chat-token")
        XCTAssertEqual(snapshot, ["seq": 4, "private": [:], "stores": [:]])
        let changes = try await client.changes(context: Self.contextID, after: 4, chatToken: nil)
        XCTAssertEqual(changes, AppChanges(seq: 6, changes: [["op": "log", "entry": 5, "seq": 5, "store": "queue"]], more: true, tooLong: false))
        let written = try await client.write(context: Self.contextID, body: ["op": "log.append", "store": "queue", "value": "join"], chatToken: "chat-token")
        XCTAssertEqual(written, ["entry": 7, "at": 1_760_000_000, "seq": 7])
        try await client.eraseMine(context: Self.contextID, chatToken: "chat-token")
        let granted = try await client.grant(app: Self.appID, permissions: ["storage", "profile.basic"], version: nil)
        XCTAssertEqual(granted, ["storage", "profile.basic"])
        try await client.revoke(app: Self.appID)
        let owned = try await client.ownedApps()
        XCTAssertEqual(owned, [OwnedApp(id: Self.appID, name: "Очередь", origin: "quick", released: 2, blocked: false)])

        let requests = await log.requests
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "X-Pairx-Context") }, ["chat-token", nil, "chat-token", "chat-token", nil, nil, nil])
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "POST", "DELETE", "POST", "DELETE", "GET"])
        XCTAssertEqual(requests[1].url?.query, "after=4")
        XCTAssertEqual(requests[3].url?.path, "/api/mobile/v2/apps/contexts/\(Self.contextID)/mine")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(try JSONValue.parse(requests[2].httpBody ?? Data()), ["op": "log.append", "store": "queue", "value": "join"])
        XCTAssertEqual(try JSONValue.parse(requests[4].httpBody ?? Data()), ["permissions": ["storage", "profile.basic"]])

        // A path segment that is not an id never reaches the network.
        let refused = await failure { _ = try await client.snapshot(context: "../me", chatToken: nil) }
        XCTAssertEqual(refused?.code, "unsupported")
        let count = await log.requests.count
        XCTAssertEqual(count, 7)
    }

    func testClientParsesOpenReplies() async throws {
        let log = Log()
        let client = client(log) { request in
            await log.add(request)
            let body = try JSONValue.parse(request.httpBody ?? Data())
            if body["context_token"] != nil {
                return Self.reply(["success": true, "context": ["id": Self.contextID, "kind": "chat"], "app": Self.appJSON, "needs_consent": ["storage"]])
            }
            return Self.reply(["success": true, "context": ["id": Self.contextID, "kind": "personal"], "app": Self.appJSON, "app_user": "user-1",
                               "launch_token": "launch", "snapshot": ["seq": 3, "private": [:], "stores": ["queue": ["type": "log", "entries": []]]]])
        }
        let consent = try await client.open(contextToken: "chat-jwt")
        XCTAssertEqual(consent.needsConsent, ["storage"])
        XCTAssertNil(consent.launchToken)
        XCTAssertNil(consent.snapshot)
        XCTAssertEqual(consent.contextKind, "chat")
        let opened = try await client.open(app: Self.appID, start: "topic-7")
        XCTAssertEqual(opened.contextID, Self.contextID)
        XCTAssertEqual(opened.appUser, "user-1")
        XCTAssertEqual(opened.launchToken, "launch")
        XCTAssertEqual(opened.needsConsent, [])
        XCTAssertEqual(opened.snapshot?["seq"], 3)
        XCTAssertEqual(opened.app.version.manifest.stores["queue"]?.type, "log")
        let preview = try await client.open(app: Self.appID, preview: 2)
        XCTAssertEqual(preview.contextKind, "personal")
        let bodies = try await log.requests.map { try JSONValue.parse($0.httpBody ?? Data()) }
        XCTAssertEqual(bodies, [["context_token": "chat-jwt"], ["app": .string(Self.appID), "start": "topic-7"], ["app": .string(Self.appID), "preview": 2]])
    }

    func testClientMapsErrorsAndLostConnections() async throws {
        let log = Log()
        let conflict = client(log) { _ in Self.reply(["success": false, "code": "conflict", "message": "Документ уже изменён: версия 2."], 409) }
        let error = await failure { _ = try await conflict.write(context: Self.contextID, body: ["op": "doc.set"], chatToken: nil) }
        XCTAssertEqual(error, AppsError(code: "conflict", message: "Документ уже изменён: версия 2.", status: 409))
        XCTAssertEqual(error?.isNetwork, false)

        let consent = client(log) { _ in Self.reply(["success": false, "code": "consent_required", "message": "Нужно согласие."], 403) }
        let needsConsent = await failure { _ = try await consent.snapshot(context: Self.contextID, chatToken: nil) }
        XCTAssertEqual(needsConsent?.consentRequired, true)
        let age = client(log) { _ in Self.reply(["success": false, "code": "age_required", "message": "Только для взрослых."], 403) }
        let ageError = await failure { _ = try await age.open(app: Self.appID, start: nil) }
        XCTAssertEqual(ageError?.ageRequired, true)

        let proxy = client(log) { _ in (Data("<html>Bad Gateway</html>".utf8), 502) }
        let gateway = await failure { _ = try await proxy.me() }
        XCTAssertEqual(gateway?.code, "internal")
        XCTAssertEqual(gateway?.status, 502)

        let offline = client(log) { _ in throw URLError(.notConnectedToInternet) }
        let lost = await failure { _ = try await offline.me() }
        XCTAssertEqual(lost, AppsError(code: "offline", message: "No connection. Check the internet.", status: 0))
        XCTAssertEqual(lost?.isNetwork, true)

        // The session closure fails like AuthClient: status 0 is no connection.
        let signedOut = AppsClient(base: Self.base, developerBase: Self.developer, session: { throw ApiError(message: "Нет ответа от сервера.", status: 0) },
                                   transport: { _ in Self.reply(["success": true]) })
        let noSession = await failure { _ = try await signedOut.me() }
        XCTAssertEqual(noSession?.isNetwork, true)
    }

    func testClientChecksTheHashOfEveryFile() async throws {
        let log = Log()
        let bytes = Data("<p>hello</p>".utf8)
        let hash = AppsHash.sha256(bytes)
        let good = client(log) { request in
            await log.add(request)
            return (bytes, 200)
        }
        let file = try await good.file(hash)
        XCTAssertEqual(file, bytes)
        let request = await log.requests.first
        XCTAssertEqual(request?.url?.path, "/api/mobile/v2/apps/files/\(hash)")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Accept"), "application/octet-stream")

        let tampered = client(log) { _ in (Data("<p>swapped</p>".utf8), 200) }
        let mismatch = await failure { _ = try await tampered.file(hash) }
        XCTAssertNotNil(mismatch)
        let malformed = await failure { _ = try await good.file("../../etc/passwd") }
        XCTAssertEqual(malformed?.code, "not_found")
        let count = await log.requests.count
        XCTAssertEqual(count, 1)
    }

    func testEventParserReadsOnlySeqData() async throws {
        let lines = Self.lines([": keep-alive", "", "data: {\"seq\":3}", "event: message", "data:{\"seq\":4}", "data: not json", "id: 9", "data: {\"other\":1}", "", "data: {\"seq\": 12}"])
        let values = try await Self.collect(AppsClient.parseEvents(lines))
        XCTAssertEqual(values, [.seq(3), .seq(4), .seq(12)])
    }

    /// Bridge 1.2: who is in the app comes on the same stream.
    func testEventParserReadsWhoIsPresent() async throws {
        let lines = Self.lines(["data: {\"present\":[\"u1\",\"u2\",\"u1\"]}", "data: {\"present\":[]}", "data: {\"present\":[1]}", "data: {\"present\":\"u1\"}"])
        let values = try await Self.collect(AppsClient.parseEvents(lines))
        XCTAssertEqual(values, [.present(["u1", "u2"]), .present([])])
        let many = "data: {\"present\":[" + (0...AppsClient.presentLimit).map { "\"u\($0)\"" }.joined(separator: ",") + "]}"
        XCTAssertNil(AppsClient.event(many))
    }

    func testClientLiveRenewsTheSessionAndParsesTheStream() async throws {
        let log = Log()
        let client = client(log, transport: { _ in Self.reply(["success": true]) }, stream: { request in
            await log.add(request)
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer s1" {
                throw AppsError(code: "forbidden", message: "Войдите в аккаунт.", status: 401)
            }
            return Self.lines([": ping", "data: {\"seq\":5}", "", "data: {\"seq\":6}"])
        })
        let values = try await Self.collect(try await client.live(context: Self.contextID, chatToken: "chat-token"))
        XCTAssertEqual(values, [.seq(5), .seq(6)])
        let requests = await log.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "Accept"), "text/event-stream")
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "X-Pairx-Context"), "chat-token")
        XCTAssertEqual(requests.last?.url?.path, "/api/mobile/v2/apps/contexts/\(Self.contextID)/live")

        let offline = self.client(log, transport: { _ in Self.reply(["success": true]) }, stream: { _ in throw URLError(.networkConnectionLost) })
        let lost = await failure { _ = try await offline.live(context: Self.contextID, chatToken: nil) }
        XCTAssertEqual(lost?.isNetwork, true)
    }

    // MARK: AppFileCache

    func testFileCacheVerifiesWhatItStoresAndReads() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pairx-apps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = AppFileCache(directory: directory)
        let bytes = Data("index".utf8), hash = AppsHash.sha256(bytes)

        do { try await cache.store(bytes, hash: String(repeating: "0", count: 64)); XCTFail("a wrong hash was stored") } catch {}
        do { try await cache.store(bytes, hash: "../escape"); XCTFail("a path was stored") } catch {}
        let invalid = await cache.data("../escape")
        XCTAssertNil(invalid)
        let uppercase = await cache.data(hash.uppercased())
        XCTAssertNil(uppercase)

        try await cache.store(bytes, hash: hash)
        let stored = await cache.data(hash)
        XCTAssertEqual(stored, bytes)
        // A file damaged on disk is not returned, and it is removed.
        let location = directory.appendingPathComponent(hash)
        try Data("damaged".utf8).write(to: location)
        let damaged = await cache.data(hash)
        XCTAssertNil(damaged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: location.path))

        try await cache.store(bytes, hash: hash)
        await cache.clear()
        let cleared = await cache.data(hash)
        XCTAssertNil(cleared)
    }

    func testFileCacheFetchesOnlyMissingFiles() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pairx-apps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = AppFileCache(directory: directory)
        let contents = ["index.html": Data("<p>".utf8), "app.js": Data("run()".utf8), "style.css": Data("p{}".utf8), "copy.css": Data("p{}".utf8)]
        let files = contents.map { AppFile(path: $0.key, hash: AppsHash.sha256($0.value), size: $0.value.count, mime: "text/plain") }
        let byHash = Dictionary(contents.values.map { (AppsHash.sha256($0), $0) }, uniquingKeysWith: { first, _ in first })
        let version = AppVersionInfo(number: 1, hash: String(repeating: "a", count: 64), state: "checked", manifest: AppManifest(name: "Тест"), files: files)
        try await cache.store(contents["index.html"]!, hash: AppsHash.sha256(contents["index.html"]!))

        let fetched = Log()
        let result = try await cache.files(for: version) { hash in
            await fetched.add(URLRequest(url: URL(string: "https://files.invalid/\(hash)")!))
            return byHash[hash]!
        }
        XCTAssertEqual(result, contents)
        let asked = await fetched.requests.compactMap { $0.url?.lastPathComponent }
        XCTAssertEqual(Set(asked), [AppsHash.sha256(contents["app.js"]!), AppsHash.sha256(contents["style.css"]!)])
        XCTAssertEqual(asked.count, 2)

        // Everything is cached now: nothing is fetched.
        let again = try await cache.files(for: version) { _ in XCTFail("fetched a cached file"); return Data() }
        XCTAssertEqual(again, contents)

        // A wrong download is refused; a version over 10 MiB is refused before any download.
        let other = AppFile(path: "new.js", hash: AppsHash.sha256(Data("new".utf8)), size: 3, mime: "text/javascript")
        let wrong = AppVersionInfo(number: 2, hash: version.hash, state: "checked", manifest: version.manifest, files: [other])
        do { _ = try await cache.files(for: wrong) { _ in Data("old".utf8) }; XCTFail("a wrong file was accepted") } catch {}
        let huge = AppVersionInfo(number: 3, hash: version.hash, state: "checked", manifest: version.manifest,
                                  files: [AppFile(path: "big.bin", hash: other.hash, size: AppFileCache.maxBytes + 1, mime: "application/octet-stream")])
        do {
            _ = try await cache.files(for: huge) { _ in XCTFail("fetched a file of a version too large"); return Data() }
            XCTFail("a version over 10 MiB was accepted")
        } catch { XCTAssertEqual((error as? AppsError)?.code, "too_large") }
    }

    func testFilesComeAheadOfTheConsentForTheirVersionOnly() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pairx-apps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = AppFileCache(directory: directory)
        func version(_ names: [String]) -> AppVersionInfo {
            AppVersionInfo(number: 1, hash: String(repeating: "a", count: 64), state: "checked", manifest: AppManifest(name: "Тест"),
                           files: names.map { AppFile(path: $0 + ".js", hash: AppsHash.sha256(Data($0.utf8)), size: $0.utf8.count, mime: "text/javascript") })
        }
        let one = Data("one".utf8), six = Data("six".utf8)
        let ahead = AppFilesAhead(version(["one"]), cache: cache) { _ in one }
        let files = await ahead.files()
        XCTAssertEqual(files, ["one.js": one])
        XCTAssertTrue(ahead.isOf(version(["one"])))
        XCTAssertFalse(ahead.isOf(version(["one", "six"])))
        // What failed ahead is nil, and the opening downloads for itself: only what is still missing.
        let failed = await AppFilesAhead(version(["one", "six"]), cache: cache) { _ in throw AppsError.offline }.files()
        XCTAssertNil(failed)
        let sixHash = AppsHash.sha256(six)
        let whole = try await cache.files(for: version(["one", "six"])) { hash in
            XCTAssertEqual(hash, sixHash)
            return six
        }
        XCTAssertEqual(whole, ["one.js": one, "six.js": six])
    }

    // MARK: AppOpening

    private actor Scripted: AppsBackend {
        var writes: [[String: JSONValue]] = []
        var writeTokens: [String?] = []
        var offlineWrites = 0
        var writeResult: JSONValue = [:]
        var pages: [AppChanges] = []
        var asked: [Int64] = []
        var changesError: AppsError?
        var snapshotValue: JSONValue = ["seq": 0, "private": [:], "stores": [:]]
        var snapshots = 0
        var hints: AsyncThrowingStream<AppLive, Error>.Continuation?
        var connections = 0
        /// Matches: what match.get answers, the operations sent, how many lose their answer.
        var matchValue: JSONValue = .null
        var matchOps: [[String: JSONValue]] = []
        var offlineOps = 0

        func script(offlineWrites: Int = 0, writeResult: JSONValue = [:], pages: [AppChanges] = [], snapshot: JSONValue? = nil, changesError: AppsError? = nil) {
            self.offlineWrites = offlineWrites; self.writeResult = writeResult; self.pages = pages; self.changesError = changesError
            if let snapshot { snapshotValue = snapshot }
        }
        func hint(_ seq: Int64) { hints?.yield(.seq(seq)) }
        func matchHint(_ seq: Int64) { hints?.yield(.match(seq)) }
        func setMatch(_ value: JSONValue, offline: Int = 0) { matchValue = value; offlineOps = offline }
        func match(context: String, chatToken: String?) -> JSONValue { matchValue }
        func matchAct(context: String, body: [String: JSONValue], chatToken: String?) throws -> JSONValue {
            matchOps.append(body)
            if offlineOps > 0 { offlineOps -= 1; throw AppsError.offline }
            return matchValue
        }
        func present(_ ids: [String]) { hints?.yield(.present(ids)) }

        func write(context: String, body: [String: JSONValue], chatToken: String?) throws -> JSONValue {
            writes.append(body); writeTokens.append(chatToken)
            if offlineWrites > 0 { offlineWrites -= 1; throw AppsError.offline }
            return writeResult
        }
        func changes(context: String, after: Int64, chatToken: String?) throws -> AppChanges {
            asked.append(after)
            if let changesError { throw changesError }
            return pages.isEmpty ? AppChanges(seq: after, changes: [], more: false, tooLong: false) : pages.removeFirst()
        }
        func snapshot(context: String, chatToken: String?) -> JSONValue { snapshots += 1; return snapshotValue }
        func live(context: String, chatToken: String?) -> AsyncThrowingStream<AppLive, Error> {
            connections += 1
            let (stream, continuation) = AsyncThrowingStream<AppLive, Error>.makeStream()
            hints = continuation
            return stream
        }
        private static let unused = AppsError.unsupported("not in this test")
        func quick(html: String, title: String?, ageRating: String?) throws -> QuickResult { throw Self.unused }
        func quickVersion(app: String, html: String, title: String?, ageRating: String?) throws -> QuickResult { throw Self.unused }
        func app(_ id: String) throws -> (info: AppInfo, owner: Bool) { throw Self.unused }
        func file(_ hash: String) throws -> Data { throw Self.unused }
        func open(app: String, start: String?) throws -> AppOpened { throw Self.unused }
        func open(contextToken: String, start: String?) throws -> AppOpened { throw Self.unused }
        func open(app: String, preview: Int) throws -> AppOpened { throw Self.unused }
        func eraseMine(context: String, chatToken: String?) throws { throw Self.unused }
        func people(context: String, accounts: [String], chatToken: String?) throws -> [String: String] { throw Self.unused }
        func grant(app: String, permissions: [String], version: Int?) throws -> [String] { throw Self.unused }
        func revoke(app: String) throws { throw Self.unused }
        func declareAge(adult: Bool) throws { throw Self.unused }
        func report(app: String, reason: String, comment: String?) throws { throw Self.unused }
        func me() throws -> AppsMe { throw Self.unused }
        func ownedApps() throws -> [OwnedApp] { throw Self.unused }
        func catalog(query: String?, category: String?, offset: Int) throws -> CatalogPage { throw Self.unused }
        func submitToCatalog(app: String, submission: CatalogSubmission) throws -> Int { throw Self.unused }
        func leaveCatalog(app: String) throws { throw Self.unused }
        func officialApps() throws -> [OfficialApp] { throw Self.unused }
        func moderationQueue() throws -> ModerationQueue { throw Self.unused }
        func moderationApp(_ id: String) throws -> ModerationApp { throw Self.unused }
        func decide(review: Int64, approve: Bool, note: String?) throws { throw Self.unused }
        func moderate(app: String, action: ModerationAction, reason: String?, version: Int?) throws { throw Self.unused }
    }

    private static func opened(seq: Int64, kind: String = "personal") throws -> AppOpened {
        let info = try JSONDecoder().decode(AppInfo.self, from: JSONSerialization.data(withJSONObject: appJSON))
        return AppOpened(contextID: contextID, contextKind: kind, app: info, appUser: "user-1", launchToken: "launch",
                         snapshot: ["seq": .number(Double(seq)), "private": [:], "stores": [:]], needsConsent: [])
    }
    private static func change(_ seq: Int64) -> JSONValue {
        ["op": "log", "entry": .number(Double(seq)), "user": "u", "value": "join", "at": 0, "seq": .number(Double(seq)), "store": "queue"]
    }

    @MainActor
    func testOpeningWriteAddsAWriteIDAndRepeatsTheSameBodyOnce() async throws {
        let backend = Scripted()
        await backend.script(offlineWrites: 1, writeResult: ["entry": 1, "at": 0, "seq": 1],
                             pages: [AppChanges(seq: 1, changes: [Self.change(1)], more: false, tooLong: false)])
        let tokens = Log()
        let opening = AppOpening(backend: backend, opened: try Self.opened(seq: 0, kind: "chat")) {
            _ = await tokens.session()
            return ("chat-token", Date().timeIntervalSince1970 + 300)
        }
        var delivered: [[JSONValue]] = []
        opening.onChanges = { delivered.append($0) }

        let result = try await opening.write(["op": "log.append", "store": "queue", "value": "join"])
        XCTAssertEqual(result["seq"], 1)
        let writes = await backend.writes
        XCTAssertEqual(writes.count, 2)
        XCTAssertEqual(writes[0], writes[1])
        let id = try XCTUnwrap(writes[0]["write_id"]?.string)
        XCTAssertEqual(id, id.lowercased())
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertEqual(writes[0]["op"], "log.append")
        // The app gets its own change from the feed, in order, and the seq moves with it.
        XCTAssertEqual(delivered, [[Self.change(1)]])
        XCTAssertEqual(opening.seq, 1)
        // The chat token is fetched once and sent with every request.
        let writeTokens = await backend.writeTokens
        XCTAssertEqual(writeTokens, ["chat-token", "chat-token"])
        let fetches = await tokens.sessions
        XCTAssertEqual(fetches, 1)

        // Another kind of failure is not repeated.
        let failing = Scripted()
        await failing.script(offlineWrites: 2)
        let other = AppOpening(backend: failing, opened: try Self.opened(seq: 0), chatToken: nil)
        do { _ = try await other.write(["op": "slot.set", "store": "s", "value": 1]); XCTFail("a lost write was reported as done") }
        catch { XCTAssertEqual((error as? AppsError)?.isNetwork, true) }
        let attempts = await failing.writes.count
        XCTAssertEqual(attempts, 2)
        let personalTokens = await failing.writeTokens
        XCTAssertEqual(personalTokens, [nil, nil])
    }

    @MainActor
    func testAChatTokenServesTheOpeningAndWhatFollowsUntilItIsRefusedOrOld() async throws {
        let backend = Scripted()
        let log = Log()
        // The third token is given with half a minute left.
        let tokens = AppChatTokens {
            let count = await log.session().token
            return (count, Date().timeIntervalSince1970 + (count == "s3" ? 30 : 300))
        }
        // `/open`, its repeat after the consent, then the app's own request.
        var used = try await tokens.use { $0 }
        XCTAssertEqual(used, "s1")
        used = try await tokens.use { $0 }
        XCTAssertEqual(used, "s1")
        let opening = AppOpening(backend: backend, opened: try Self.opened(seq: 0, kind: "chat"), chatTokens: tokens)
        _ = try await opening.write(["op": "slot.set", "store": "s", "value": 1])
        let sent = await backend.writeTokens
        XCTAssertEqual(sent, ["s1"])
        // A failure that says nothing of the token keeps it; a refusal does not.
        do { try await tokens.use { _ in throw AppsError.offline } } catch {}
        used = try await tokens.use { $0 }
        XCTAssertEqual(used, "s1")
        do { try await tokens.use { _ in throw AppsError(code: "forbidden", message: "", status: 403) } } catch {}
        used = try await tokens.use { $0 }
        XCTAssertEqual(used, "s2")
        // Started again, the chat is asked again; a token with less than a minute left serves one request.
        tokens.forget()
        used = try await tokens.use { $0 }
        XCTAssertEqual(used, "s3")
        used = try await tokens.use { $0 }
        XCTAssertEqual(used, "s4")
    }

    @MainActor
    func testOpeningRefreshHandsOverPagesAndResetsWhenTheFeedIsTooLong() async throws {
        let backend = Scripted()
        await backend.script(pages: [AppChanges(seq: 3, changes: [Self.change(1), Self.change(2)], more: true, tooLong: false),
                                     AppChanges(seq: 3, changes: [Self.change(3)], more: false, tooLong: false)])
        let opening = AppOpening(backend: backend, opened: try Self.opened(seq: 0), chatToken: nil)
        var delivered: [[JSONValue]] = []
        var resets = 0
        opening.onChanges = { delivered.append($0) }
        opening.onReset = { resets += 1 }

        await opening.refresh()
        XCTAssertEqual(delivered, [[Self.change(1), Self.change(2)], [Self.change(3)]])
        XCTAssertEqual(opening.seq, 3)
        let asked = await backend.asked
        XCTAssertEqual(asked, [0, 2])

        let fresh: JSONValue = ["seq": 900, "private": [:], "stores": ["queue": ["type": "log", "entries": []]]]
        await backend.script(pages: [AppChanges(seq: 900, changes: [], more: false, tooLong: true)], snapshot: fresh)
        await opening.refresh()
        XCTAssertEqual(resets, 1)
        XCTAssertEqual(opening.seq, 900)
        XCTAssertEqual(opening.snapshot, fresh)
        XCTAssertEqual(delivered.count, 2)

        // An erasure in the feed resets too.
        await backend.script(pages: [AppChanges(seq: 901, changes: [["op": "reset", "seq": 901, "store": ""]], more: false, tooLong: false)],
                             snapshot: ["seq": 901, "private": [:], "stores": [:]])
        await opening.refresh()
        XCTAssertEqual(resets, 2)
        XCTAssertEqual(opening.seq, 901)
    }

    @MainActor
    func testOpeningIsGoneWhenTheContextIsDeleted() async throws {
        let backend = Scripted()
        await backend.script(changesError: AppsError.notFound)
        let opening = AppOpening(backend: backend, opened: try Self.opened(seq: 0), chatToken: nil)
        var gone = 0
        opening.onGone = { gone += 1 }
        await opening.refresh()
        await opening.refresh()
        XCTAssertTrue(opening.gone)
        XCTAssertEqual(gone, 1)
    }

    @MainActor
    func testOpeningFollowsLiveHints() async throws {
        let backend = Scripted()
        await backend.script(pages: [AppChanges(seq: 2, changes: [Self.change(1), Self.change(2)], more: false, tooLong: false)])
        let opening = AppOpening(backend: backend, opened: try Self.opened(seq: 0), chatToken: nil)
        let received = expectation(description: "changes")
        opening.onChanges = { _ in received.fulfill() }
        opening.start()
        var waited = 0
        while await backend.connections == 0, waited < 500 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
        await backend.hint(0)
        await backend.hint(2)
        await fulfillment(of: [received], timeout: 5)
        XCTAssertEqual(opening.seq, 2)
        opening.stop()
    }

    /// Bridge 1.3: an operation goes once with its op_id; a hint brings the new view, once per seq,
    /// never an older one.
    @MainActor
    func testOpeningPlaysAMatchOperationOnceAndFollowsItsHints() async throws {
        func match(_ id: String, _ seq: Int) -> JSONValue { .object(["id": .string(id), "seq": .number(Double(seq)), "phase": .string("playing")]) }
        let backend = Scripted()
        await backend.setMatch(match("m1", 3), offline: 1)
        let opening = AppOpening(backend: backend, opened: try Self.opened(seq: 0), chatToken: nil)
        var seen: [JSONValue] = []
        opening.onMatch = { seen.append($0) }

        let played = try await opening.matchAct(["op": "move", "move": ["card": 37]])
        XCTAssertEqual(played["seq"]?.int64, 3)
        let ops = await backend.matchOps
        XCTAssertEqual(ops.count, 2)
        XCTAssertEqual(ops[0], ops[1], "the same op_id after a lost answer")
        XCTAssertNotNil(UUID(uuidString: ops[0]["op_id"]?.string ?? ""))
        _ = try await opening.matchAct(["op": "sit", "op_id": "0b4c1f9a-2f6e-4d3a-9b1e-5c7d8e9f0a1b"])
        let last = await backend.matchOps.last
        XCTAssertEqual(last?["op_id"]?.string, "0b4c1f9a-2f6e-4d3a-9b1e-5c7d8e9f0a1b")

        opening.start()
        var waited = 0
        while await backend.connections == 0, waited < 500 { try await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
        func settle() async throws { try await Task.sleep(nanoseconds: 100_000_000) }
        await backend.matchHint(3)
        try await settle()
        XCTAssertEqual(seen.count, 0, "the view of seq 3 is the app's already")
        await backend.setMatch(match("m1", 5))
        await backend.matchHint(5)
        try await settle()
        XCTAssertEqual(seen.count, 1)
        // An answer older than what the app has does not take its table back; another match does.
        await backend.setMatch(match("m1", 4))
        await backend.matchHint(6)
        try await settle()
        XCTAssertEqual(seen.count, 1)
        await backend.setMatch(match("m2", 1))
        await backend.matchHint(1)
        try await settle()
        XCTAssertEqual(seen.count, 2)
        XCTAssertEqual(seen.last?["id"]?.string, "m2")
        opening.stop()
    }

    func testEventParserReadsTheMatchHint() {
        XCTAssertEqual(AppsClient.event("data: {\"match\":7}"), .match(7))
    }

    func testManifestNamesTheBridgeItNeeds() throws {
        func manifest(_ json: String) throws -> AppManifest { try JSONDecoder().decode(AppManifest.self, from: Data(json.utf8)) }
        XCTAssertEqual(try manifest("{\"min_bridge\":\"1.3\"}").min_bridge, "1.3")
        XCTAssertTrue(try manifest("{\"min_bridge\":\"1.4\"}").bridgeSupported)
        XCTAssertTrue(try manifest("{\"min_bridge\":\"1.5\"}").bridgeSupported)
        XCTAssertFalse(try manifest("{\"min_bridge\":\"1.6\"}").bridgeSupported)
        XCTAssertFalse(try manifest("{\"min_bridge\":\"2.0\"}").bridgeSupported)
        XCTAssertTrue(try manifest("{}").bridgeSupported)
        XCTAssertEqual(try manifest("{}").min_bridge, "1.0")
    }

    // MARK: DemoAppsBackend

    func testDemoCatalogListsItsAppsAndOpensThemByShortName() async throws {
        let demo = TestApps.backend()
        let page = try await demo.catalog(query: nil, category: nil, offset: 0)
        XCTAssertEqual(page.apps.map(\.id), TestApps.entries.map(\.id))
        XCTAssertEqual(page.apps.first?.link, "https://zeyt.me/app/lab_queue")
        let found = try await demo.catalog(query: "ЭКЗАМЕН", category: nil, offset: 0)
        XCTAssertEqual(found.apps.map(\.id), [TestApps.quizID])
        let games = try await demo.catalog(query: nil, category: "games", offset: 0)
        XCTAssertEqual(games.apps, [])
        let opened = try await demo.open(app: "lab_queue", start: nil)
        XCTAssertEqual(opened.app.id, TestApps.queueID)
        XCTAssertEqual(opened.app.catalog?.slug, "lab_queue")
        // The demonstration's own apps are Pairx's: marked as official, listed for the check in chats.
        XCTAssertTrue(opened.app.isOfficial)
        XCTAssertTrue(page.apps.allSatisfy(\.isOfficial))
        let official = await demo.officialApps()
        XCTAssertEqual(official.map(\.id), TestApps.entries.map(\.id))
        // One's own app goes for review and stays there: nobody reviews the demonstration.
        let made = try await demo.quick(html: "<title>Опрос</title>", title: nil, ageRating: nil)
        let refused = await failure { _ = try await demo.submitToCatalog(app: made.app.id, submission: CatalogSubmission(slug: "poll", category: "polls", summary: "x", terms: nil)) }
        XCTAssertEqual(refused?.code, "forbidden")
        _ = try await demo.submitToCatalog(app: made.app.id, submission: CatalogSubmission(slug: "poll", category: "polls", summary: "x", terms: 1))
        let pending = await demo.ownedApps()
        XCTAssertEqual(pending.first?.catalog?.state, "pending")
        try await demo.leaveCatalog(app: made.app.id)
        let left = await demo.ownedApps()
        XCTAssertNil(left.first?.catalog)
    }

    func testDemoAsksForConsentThenOpensWithAStandInLaunchToken() async throws {
        let demo = TestApps.backend()
        let first = try await demo.open(app: TestApps.queueID, start: nil)
        XCTAssertEqual(first.needsConsent, ["storage"])
        XCTAssertNil(first.launchToken)
        XCTAssertNil(first.appUser)
        XCTAssertNil(first.snapshot)
        let refused = await failure { _ = try await demo.write(context: first.contextID, body: ["op": "log.append", "store": "queue", "value": "join", "write_id": Self.writeID()], chatToken: nil) }
        XCTAssertEqual(refused?.consentRequired, true)

        let granted = try await demo.grant(app: TestApps.queueID, permissions: ["storage"], version: nil)
        XCTAssertEqual(granted, ["storage"])
        let opened = try await demo.open(app: TestApps.queueID, start: nil)
        XCTAssertEqual(opened.contextID, first.contextID)
        XCTAssertEqual(opened.contextKind, "personal")
        XCTAssertEqual(opened.launchToken, "demo")
        XCTAssertEqual(opened.appUser, "demo-self")
        XCTAssertEqual(opened.needsConsent, [])
        XCTAssertEqual(opened.snapshot, ["seq": 0, "private": [:], "stores": ["queue": ["type": "log", "entries": []]]])
        XCTAssertEqual(opened.app.name, "Очередь на сдачу")
        let html = try await demo.file(opened.app.version.files[0].hash)
        XCTAssertEqual(String(data: html, encoding: .utf8), TestApps.entry(TestApps.queueID)?.html)
        let me = await demo.me()
        XCTAssertEqual(me.opened.map(\.id), [TestApps.queueID])

        await demo.revoke(app: TestApps.queueID)
        let again = try await demo.open(app: TestApps.queueID, start: nil)
        XCTAssertEqual(again.needsConsent, ["storage"])
    }

    func testDemoLogKeepsTheServersOrderAndChangeShapes() async throws {
        let demo = TestApps.backend()
        _ = try await demo.grant(app: TestApps.queueID, permissions: ["storage"], version: nil)
        let context = try await demo.open(app: TestApps.queueID, start: nil).contextID
        let repeated = Self.writeID()
        let first = try await demo.write(context: context, body: ["op": "log.append", "store": "queue", "value": "join", "write_id": repeated], chatToken: nil)
        let second = try await demo.write(context: context, body: ["op": "log.append", "store": "queue", "value": "late", "write_id": Self.writeID()], chatToken: nil)
        // A repeat of a write returns its result and writes nothing.
        let replay = try await demo.write(context: context, body: ["op": "log.append", "store": "queue", "value": "join", "write_id": repeated], chatToken: nil)
        XCTAssertEqual(replay, first)
        XCTAssertEqual(first["entry"], 1)
        XCTAssertEqual(first["seq"], 1)
        XCTAssertEqual(second["entry"], 2)
        let retract = try await demo.write(context: context, body: ["op": "log.retract", "store": "queue", "entry": 1, "write_id": Self.writeID()], chatToken: nil)
        XCTAssertEqual(retract, ["seq": 3])
        let at1 = try XCTUnwrap(first["at"]), at2 = try XCTUnwrap(second["at"])

        let changes = try await demo.changes(context: context, after: 0, chatToken: nil)
        XCTAssertEqual(changes, AppChanges(seq: 3, changes: [
            ["op": "log", "entry": 1, "user": "demo-self", "value": "join", "at": at1, "seq": 1, "store": "queue"],
            ["op": "log", "entry": 2, "user": "demo-self", "value": "late", "at": at2, "seq": 2, "store": "queue"],
            ["op": "retract", "entry": 1, "seq": 3, "store": "queue"],
        ], more: false, tooLong: false))
        let tail = try await demo.changes(context: context, after: 2, chatToken: nil)
        XCTAssertEqual(tail.changes.count, 1)
        let none = try await demo.changes(context: context, after: 3, chatToken: nil)
        XCTAssertEqual(none, AppChanges(seq: 3, changes: [], more: false, tooLong: false))

        let snapshot = try await demo.snapshot(context: context, chatToken: nil)
        XCTAssertEqual(snapshot["stores"]?["queue"]?["entries"], [
            ["entry": 1, "user": "demo-self", "value": nil, "at": at1, "retracted": true],
            ["entry": 2, "user": "demo-self", "value": "late", "at": at2, "retracted": false],
        ])
        XCTAssertEqual(snapshot["seq"], 3)

        let missing = await failure { _ = try await demo.write(context: context, body: ["op": "log.retract", "store": "queue", "entry": 99, "write_id": Self.writeID()], chatToken: nil) }
        XCTAssertEqual(missing?.code, "not_found")
        let wrongStore = await failure { _ = try await demo.write(context: context, body: ["op": "slot.set", "store": "queue", "value": 1, "write_id": Self.writeID()], chatToken: nil) }
        XCTAssertEqual(wrongStore?.code, "unsupported")
        let noID = await failure { _ = try await demo.write(context: context, body: ["op": "log.append", "store": "queue", "value": 1], chatToken: nil) }
        XCTAssertEqual(noID?.message, "write_id (UUID) is required.")
        let privateResult = try await demo.write(context: context, body: ["op": "private.set", "items": ["best": "4"], "write_id": Self.writeID()], chatToken: nil)
        XCTAssertEqual(privateResult, ["ok": true])
        let afterPrivate = try await demo.snapshot(context: context, chatToken: nil)
        XCTAssertEqual(afterPrivate["private"], ["best": "4"])
        XCTAssertEqual(afterPrivate["seq"], 3)

        try await demo.eraseMine(context: context, chatToken: nil)
        let erased = try await demo.changes(context: context, after: 3, chatToken: nil)
        XCTAssertEqual(erased.changes, [["op": "reset", "seq": 4, "store": ""]])
        let afterErase = try await demo.snapshot(context: context, chatToken: nil)
        XCTAssertEqual(afterErase["private"], [:])
        XCTAssertEqual(afterErase["stores"]?["queue"]?["entries"]?.array?.compactMap { $0["retracted"]?.bool }, [true, true])
    }

    func testDemoQuickAppDocConflictAndCounters() async throws {
        let demo = TestApps.backend()
        let html = """
        <title>  Голосование &amp;
          темы </title>
        <script type="application/pairx+json">{"stores": {"notes": {"type": "doc"}, "votes": {"type": "counter", "per_user_limit": 1}},
          "description": "Выбор темы"}</script>
        """
        let quick = try await demo.quick(html: html, title: nil, ageRating: nil)
        let id = quick.app.id
        XCTAssertTrue(AppRef.isID(id))
        XCTAssertTrue(quick.released)
        XCTAssertEqual(quick.app.name, "Голосование & темы")
        XCTAssertEqual(quick.app.origin, "quick")
        XCTAssertEqual(quick.app.version.manifest.description, "Выбор темы")
        XCTAssertEqual(quick.app.version.manifest.stores["notes"]?.type, "doc")
        // The demo chat may send it now.
        XCTAssertEqual(DemoAppsCatalog.name(for: id), "Голосование & темы")
        let owned = await demo.ownedApps()
        XCTAssertEqual(owned, [OwnedApp(id: id, name: "Голосование & темы", origin: "quick", released: 1, blocked: false)])
        let titled = try await demo.quick(html: html, title: "Своё", ageRating: nil)
        XCTAssertEqual(titled.app.name, "Своё")
        let untitled = try await demo.quick(html: "<p>hi</p>", title: nil, ageRating: nil)
        XCTAssertEqual(untitled.app.name, "App")
        let owner = try await demo.app(id)
        XCTAssertTrue(owner.owner)
        let catalog = try await demo.app(TestApps.quizID)
        XCTAssertFalse(catalog.owner)

        _ = try await demo.grant(app: id, permissions: ["storage"], version: nil)
        let context = try await demo.open(app: id, start: "topic-7").contextID
        let first = try await demo.write(context: context, body: ["op": "doc.set", "store": "notes", "value": ["topics": [1]], "version": 0, "write_id": Self.writeID()], chatToken: nil)
        XCTAssertEqual(first, ["version": 1, "seq": 1])
        let stale = await failure { _ = try await demo.write(context: context, body: ["op": "doc.set", "store": "notes", "value": ["topics": [2]], "version": 0, "write_id": Self.writeID()], chatToken: nil) }
        XCTAssertEqual(stale, AppsError(code: "conflict", message: "The document has changed: version 1.", status: 409))
        let second = try await demo.write(context: context, body: ["op": "doc.set", "store": "notes", "value": ["topics": [2]], "version": 1, "write_id": Self.writeID()], chatToken: nil)
        XCTAssertEqual(second, ["version": 2, "seq": 2])

        let vote = try await demo.write(context: context, body: ["op": "counter.add", "store": "votes", "key": "t7", "amount": 1, "write_id": Self.writeID()], chatToken: nil)
        XCTAssertEqual(vote, ["total": 1, "mine": 1, "seq": 3])
        let overLimit = await failure { _ = try await demo.write(context: context, body: ["op": "counter.add", "store": "votes", "key": "t7", "amount": 1, "write_id": Self.writeID()], chatToken: nil) }
        XCTAssertEqual(overLimit?.code, "forbidden")
        let changes = try await demo.changes(context: context, after: 1, chatToken: nil)
        XCTAssertEqual(changes.changes, [
            ["op": "doc", "value": ["topics": [2]], "version": 2, "by": "demo-self", "seq": 2, "store": "notes"],
            ["op": "counter", "key": "t7", "total": 1, "user": "demo-self", "mine": 1, "seq": 3, "store": "votes"],
        ])
        let snapshot = try await demo.snapshot(context: context, chatToken: nil)
        XCTAssertEqual(snapshot["stores"], [
            "notes": ["type": "doc", "value": ["topics": [2]], "version": 2],
            "votes": ["type": "counter", "totals": ["t7": 1], "mine": ["t7": 1]],
        ])

        // A new version must keep the stores: without them it is refused with every reason, and nothing changes.
        let dropped = await failure { _ = try await demo.quickVersion(app: id, html: "<title>Новое</title>", title: nil, ageRating: nil) }
        XCTAssertEqual(dropped?.code, "unsupported")
        XCTAssertEqual(dropped?.problems, ["The storage “notes” can’t be removed: storages are only added",
                                           "The storage “votes” can’t be removed: storages are only added"])
        let looser = """
        <script type="application/pairx+json">{"stores": {"notes": {"type": "slot"}, "votes": {"type": "counter", "per_user_limit": 5}}}</script>
        """
        let rules = await failure { _ = try await demo.quickVersion(app: id, html: looser, title: nil, ageRating: nil) }
        XCTAssertEqual(rules?.problems, ["The type of the storage “notes” can’t change: a new storage is needed",
                                         "per_user_limit of “votes” can only decrease: a larger one needs a new storage"])
        let unchanged = try await demo.app(id)
        XCTAssertEqual(unchanged.info.version.number, 1)

        let next = """
        <title>Новое</title>
        <script type="application/pairx+json">{"stores": {"notes": {"type": "doc", "writers": "admins"}, "votes": {"type": "counter", "per_user_limit": 1},
          "topics": {"type": "log"}}}</script>
        """
        // Pairx has no apps for adults: «18+» is refused, as the service refuses it.
        do {
            _ = try await demo.quickVersion(app: id, html: next, title: "Голосование", ageRating: "18+")
            XCTFail("an app for adults")
        } catch {}
        let updated = try await demo.quickVersion(app: id, html: next, title: "Голосование", ageRating: nil)
        XCTAssertTrue(updated.released)
        XCTAssertEqual(updated.app.version.number, 2)
        XCTAssertEqual(updated.app.name, "Голосование")
        XCTAssertEqual(updated.app.version.manifest.age_rating, "all")
        XCTAssertEqual(DemoAppsCatalog.name(for: id), "Голосование")
        let ownedNow = await demo.ownedApps()
        XCTAssertEqual(ownedNow.first { $0.id == id }?.released, 2)
        // The data of the context outlives the update.
        let kept = try await demo.snapshot(context: context, chatToken: nil)
        XCTAssertEqual(kept["stores"]?["notes"], ["type": "doc", "value": ["topics": [2]], "version": 2])
        XCTAssertEqual(kept["stores"]?["topics"], ["type": "log", "entries": []])
        let notMine = await failure { _ = try await demo.quickVersion(app: TestApps.queueID, html: "<p>", title: nil, ageRating: nil) }
        XCTAssertEqual(notMine?.code, "not_found")
    }

    func testDemoChatContextsUseTheChatDemoTokens() async throws {
        let demo = TestApps.backend()
        let token = "demo:message-1:\(TestApps.queueID)"
        let first = try await demo.open(contextToken: token)
        XCTAssertEqual(first.contextKind, "chat")
        XCTAssertEqual(first.needsConsent, ["storage"])
        _ = try await demo.grant(app: TestApps.queueID, permissions: ["storage"], version: nil)
        let opened = try await demo.open(contextToken: token)
        XCTAssertEqual(opened.contextID, first.contextID)
        XCTAssertEqual(opened.launchToken, "demo")
        // Another message is another instance; the personal context is separate from both.
        let other = try await demo.open(contextToken: "demo:message-2:\(TestApps.queueID)")
        XCTAssertNotEqual(other.contextID, opened.contextID)
        let personal = try await demo.open(app: TestApps.queueID, start: nil)
        XCTAssertNotEqual(personal.contextID, opened.contextID)

        for bad in ["demo:message-1", "demo::\(TestApps.queueID)", "message-1:\(TestApps.queueID)", "demo:message-1:Unknown000000000000000", "eyJhbGciOi"] {
            let error = await failure { _ = try await demo.open(contextToken: bad) }
            XCTAssertEqual(error, AppsError(code: "not_found", message: "App not found.", status: 404), bad)
        }
        // A message's instance belongs to its app.
        let mismatch = await failure { _ = try await demo.open(contextToken: "demo:message-1:\(TestApps.quizID)") }
        XCTAssertEqual(mismatch?.code, "not_found")

        let live = try await demo.live(context: opened.contextID, chatToken: token)
        var hints = live.makeAsyncIterator()
        let current = try await hints.next()
        XCTAssertEqual(current, .seq(0))
        // Who is here: only I, the demonstration has no one else.
        let present = try await hints.next()
        XCTAssertEqual(present, .present([DemoAppsBackend.appUser]))
        let written = try await demo.write(context: opened.contextID, body: ["op": "log.append", "store": "queue", "value": "join", "write_id": Self.writeID()], chatToken: token)
        XCTAssertEqual(written["seq"], 1)
        let hint = try await hints.next()
        XCTAssertEqual(hint, .seq(1))
        let snapshot = try await demo.snapshot(context: opened.contextID, chatToken: token)
        XCTAssertEqual(snapshot["seq"], 1)
        try await demo.eraseMine(context: opened.contextID, chatToken: token)
        let afterErase = try await hints.next()
        XCTAssertEqual(afterErase, .seq(2))

        for wrong: String? in [nil, "demo:message-2:\(TestApps.queueID)"] {
            let error = await failure { _ = try await demo.changes(context: opened.contextID, after: 0, chatToken: wrong) }
            XCTAssertEqual(error?.code, "forbidden")
        }
    }

    // MARK: Bridge 1.1

    func testClientSendsTheStartOfAChatInstanceAndAsksForPeople() async throws {
        let log = Log()
        let client = client(log) { request in
            await log.add(request)
            if request.url?.path.hasSuffix("/people") == true { return Self.reply(["success": true, "people": ["acc-2": "u2"]]) }
            return Self.reply(["success": true, "context": ["id": Self.contextID, "kind": "chat"], "app": Self.appJSON, "app_user": "u1", "launch_token": "t",
                               "snapshot": ["seq": 0, "private": [:], "stores": [:]]])
        }
        let opened = try await client.open(contextToken: "chat-jwt", start: "quiz-7")
        XCTAssertEqual(opened.start, "quiz-7")
        let plain = try await client.open(contextToken: "chat-jwt")
        XCTAssertNil(plain.start)
        let people = try await client.people(context: Self.contextID, accounts: ["acc-2"], chatToken: "chat-token")
        XCTAssertEqual(people, ["acc-2": "u2"])
        let requests = await log.requests
        let bodies = try requests.map { try JSONValue.parse($0.httpBody ?? Data()) }
        XCTAssertEqual(bodies, [["context_token": "chat-jwt", "start": "quiz-7"], ["context_token": "chat-jwt"], ["accounts": ["acc-2"]]])
        XCTAssertEqual(requests[2].url?.path, "/api/mobile/v2/apps/contexts/\(Self.contextID)/people")
        XCTAssertEqual(requests[2].httpMethod, "POST")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "X-Pairx-Context"), "chat-token")
    }

    func testDemoGivesChatMembersOnlyWithThePermissionInAChat() async throws {
        let demo = TestApps.backend()
        let made = try await demo.quick(html: #"<title>Кто где</title><script type="application/pairx+json">{"permissions": ["chat.members"]}</script>"#, title: nil, ageRating: nil)
        let token = "demo:message-9:\(made.app.id)"
        let first = try await demo.open(contextToken: token, start: "lab-3")
        XCTAssertEqual(first.needsConsent, ["storage", "chat.members"])
        let early = await failure { _ = try await demo.people(context: first.contextID, accounts: ["acc"], chatToken: token) }
        XCTAssertEqual(early?.code, "consent_required")
        _ = try await demo.grant(app: made.app.id, permissions: first.needsConsent, version: nil)
        let opened = try await demo.open(contextToken: token, start: "lab-3")
        XCTAssertEqual(opened.start, "lab-3")
        let people = try await demo.people(context: opened.contextID, accounts: ["acc-1", "acc-2"], chatToken: token)
        XCTAssertEqual(people, ["acc-1": "demo-acc-1", "acc-2": "demo-acc-2"])
        let tooMany = await failure { _ = try await demo.people(context: opened.contextID, accounts: Array(repeating: "a", count: 501), chatToken: token) }
        XCTAssertEqual(tooMany?.code, "unsupported")
        let personal = try await demo.open(app: made.app.id, start: nil)
        let alone = await failure { _ = try await demo.people(context: personal.contextID, accounts: ["acc"], chatToken: nil) }
        XCTAssertEqual(alone?.code, "forbidden")
        let bad = await failure { _ = try await demo.open(contextToken: token, start: "a b") }
        XCTAssertEqual(bad?.code, "unsupported")
        // An app without the permission gets nothing.
        let queueToken = "demo:message-10:\(TestApps.queueID)"
        _ = try await demo.grant(app: TestApps.queueID, permissions: ["storage"], version: nil)
        let queue = try await demo.open(contextToken: queueToken)
        let none = await failure { _ = try await demo.people(context: queue.contextID, accounts: ["acc"], chatToken: queueToken) }
        XCTAssertEqual(none?.code, "forbidden")
    }

    func testLaunchTokenNameIsReadFromThePayload() {
        func part(_ json: String) -> String {
            Data(json.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        XCTAssertEqual(AppLaunchToken.name("\(part(#"{"alg":"EdDSA"}"#)).\(part(#"{"sub":"u","name":"Ханс Ш."}"#)).sig"), "Ханс Ш.")
        XCTAssertNil(AppLaunchToken.name("h.\(part(#"{"sub":"u"}"#)).s"), "no name without profile.basic")
        XCTAssertNil(AppLaunchToken.name("demo"))
        XCTAssertNil(AppLaunchToken.name(nil))
    }
}
