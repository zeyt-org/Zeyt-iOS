import XCTest
@testable import PairxChatCore

final class AppSourcesTests: XCTestCase {
    private actor Log {
        var requests: [URLRequest] = []
        func add(_ request: URLRequest) { requests.append(request) }
    }
    private func code(_ work: () async throws -> Void) async -> String? {
        do { try await work(); return nil } catch { return (error as? AppsError)?.code ?? "\(error)" }
    }

    /// Through the pass as the screen does it, then the repository of the list.
    private func connect(_ backend: any AppsBackend, _ repository: Int64) async throws -> AppSource {
        let page = try await backend.connectGitHub(choose: false)
        let reply = try XCTUnwrap(GitHubPass.reply(page))
        _ = try await backend.completeGitHub(code: reply.code, state: reply.state)
        return try await backend.addSource(repository: repository, branch: nil, folder: nil, terms: 1)
    }

    func testThePassOpensOnlyGitHubAndReadsItsOwnCallback() {
        func opens(_ url: String) -> Bool { GitHubPass.opens(URL(string: url)!) }
        XCTAssertTrue(opens("https://github.com/login/oauth/authorize?client_id=x"))
        for url in ["http://github.com/login", "https://github.com.example.com/login", "https://github.com@example.com/login", "pairx://github?code=a&state=b"] { XCTAssertFalse(opens(url), url) }
        let reply = GitHubPass.reply(URL(string: "pairx://github?code=a%2Bb&state=s")!)
        XCTAssertEqual(reply?.code, "a+b")
        XCTAssertEqual(reply?.state, "s")
        for url in ["pairx://github?error=access_denied", "pairx://github?code=a", "pairx://github?code=&state=s", "pairx://other?code=a&state=s", "https://github?code=a&state=s"] {
            XCTAssertNil(GitHubPass.reply(URL(string: url)!), url)
        }
    }

    func testOnlyHttpsPoliciesAreOpened() {
        XCTAssertNil(AppNetwork(servers: [], privacy_policy: "javascript:alert(1)").policyURL)
        let network = AppNetwork(servers: ["https://api.example.com:8443"], privacy_policy: "https://example.com/privacy")
        XCTAssertEqual(network.hosts, ["api.example.com:8443"])
        XCTAssertEqual(network.policyURL?.host, "example.com")
    }

    func testClientRoutesAndReplies() async throws {
        let log = Log()
        let source = #"{"id":"Src0000000000000000001","repository":"octo/quiz","repository_id":7,"private":true,"url":"https://github.com/octo/quiz","branch":null,"folder":"dist","connected":true,"app":"App1","commit":"0123456789abcdef","published_at":5,"latest":{"version":3,"state":"rejected","released":false,"auto_release":false,"review":null,"note":"No","findings":[],"skipped":["a.exe"]}}"#
        let app = #"{"id":"App1","name":"Quiz","link":"https://zeyt.me/app/App1","origin":"github","network":{"servers":["https://api.example.com"],"privacy_policy":null,"blocked":true},"version":{"number":3,"hash":"h","state":"review","manifest":{"name":"Quiz"},"files":[]}}"#
        let servers = #"{"servers":[{"origin":"https://api.example.com","confirmed":false,"approved":false,"file_url":"https://api.example.com/.well-known/pairx-app.json","file_content":"{}","problem":"404"}],"privacy_policy":null,"blocked":false}"#
        let client = AppsClient(base: URL(string: "https://api.example.invalid/m")!, developerBase: URL(string: "https://api.example.invalid/d")!,
                                session: { ("s", Date().timeIntervalSince1970 + 900) }, transport: { request in
            await log.add(request)
            let path = request.url?.path ?? ""
            let body: String
            if path.hasSuffix("/publish") {
                body = #"{"source":\#(source),"app":\#(app),"version":3,"released":false,"unchanged":false,"review":"signs","findings":[{"code":"server","path":"p","detail":"d","review":true}],"skipped":[],"servers":\#(servers)}"#
            } else if path.contains("servers") { body = servers }
            else if path == "/m/github/connect" { body = #"{"url":"https://github.com/login/oauth/authorize?state=s"}"# }
            else if path.hasPrefix("/m/github") {
                body = #"{"available":true,"connection":{"login":"octo","avatar_url":"https://a.example/1","connected_at":1},"repositories":[{"id":7,"name":"octo/quiz","private":true,"url":"https://github.com/octo/quiz","branch":"main","pushed_at":2,"source":null}]}"#
            }
            else if path == "/m/sources" && request.httpMethod == "GET" { body = #"{"sources":[\#(source)]}"# }
            else { body = #"{"source":\#(source)}"# }
            return (Data(body.utf8), 200)
        })
        let id = "Src0000000000000000001"
        let account = try await client.github()
        XCTAssertEqual(account.repositories, [.init(id: 7, name: "octo/quiz", private: true, url: "https://github.com/octo/quiz", pushed_at: 2)])
        let page = try await client.connectGitHub(choose: true)
        XCTAssertEqual(page.host, "github.com")
        _ = try await client.completeGitHub(code: "c", state: "s")
        try await client.disconnectGitHub()
        let list = try await client.sources()
        XCTAssertEqual(list.first?.shortCommit, "0123456")
        XCTAssertEqual(list.first?.latest, .init(version: 3, state: "rejected", released: false, note: "No", skipped: ["a.exe"]))
        XCTAssertEqual(list.first?.latest?.releasable, false)
        _ = try await client.addSource(repository: 7, branch: nil, folder: "dist", terms: 1)
        let result = try await client.publishSource(id, release: false)
        XCTAssertEqual(result.review, "signs")
        XCTAssertEqual(result.app.network, AppNetwork(servers: ["https://api.example.com"], blocked: true))
        XCTAssertEqual(result.servers?.servers.first?.problem, "404")
        try await client.release(app: "App1", version: 3)
        _ = try await client.servers(app: "App1")
        _ = try await client.checkServers(app: "App1")
        try await client.removeSource(id)
        let requests = await log.requests
        XCTAssertEqual(requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" },
                       ["GET /m/github", "POST /m/github/connect", "POST /m/github/complete", "DELETE /m/github", "GET /m/sources", "POST /m/sources", "POST /m/sources/\(id)/publish", "POST /d/apps/App1/release",
                        "GET /m/App1/servers", "POST /m/App1/servers/check", "DELETE /m/sources/\(id)"])
        XCTAssertEqual(try JSONValue.parse(requests[1].httpBody ?? Data()), ["choose": true])
        XCTAssertEqual(try JSONValue.parse(requests[2].httpBody ?? Data()), ["code": "c", "state": "s"])
        XCTAssertEqual(try JSONValue.parse(requests[5].httpBody ?? Data()), ["repository_id": 7, "folder": "dist", "terms": 1])
        XCTAssertEqual(try JSONValue.parse(requests[6].httpBody ?? Data()), ["release": false])
        XCTAssertEqual(try JSONValue.parse(requests[7].httpBody ?? Data()), ["version": 3])
    }

    func testDemoPublishesUpdatesAndKeepsTheAppAfterDisconnecting() async throws {
        let backend: any AppsBackend = DemoAppsBackend(catalog: [], official: [])
        let early = await code { _ = try await backend.addSource(repository: 1, branch: nil, folder: nil, terms: 1) }
        XCTAssertEqual(early, "github_required")
        let source = try await connect(backend, 1)
        let again = try await backend.addSource(repository: 1, branch: nil, folder: nil, terms: nil)
        XCTAssertEqual(again, source)
        let listed = try await backend.github().repositories.first?.source
        XCTAssertEqual(listed, source.id)

        // A draft opens only as a preview until it is released.
        let draft = try await backend.publishSource(source.id, release: false)
        XCTAssertEqual(draft.source.latest?.releasable, true)
        let unreleased = await code { _ = try await backend.open(app: draft.app.id, start: nil) }
        XCTAssertEqual(unreleased, "not_found")
        _ = try await backend.open(app: draft.app.id, preview: 1)
        var owned = try await backend.ownedApps()
        XCTAssertNil(owned.first?.released)
        try await backend.release(app: draft.app.id, version: 1)
        owned = try await backend.ownedApps()
        XCTAssertEqual(owned.first?.released, 1)
        XCTAssertEqual(owned.first?.origin, "github")

        // The draft of an update leaves the running version alone; publishing without new commits releases it.
        _ = try await backend.publishSource(source.id, release: false)
        let running = try await backend.app(draft.app.id).info.version.number
        XCTAssertEqual(running, 1)
        let preview = try await backend.open(app: draft.app.id, preview: 2)
        XCTAssertEqual(preview.app.version.number, 2)
        let out = try await backend.publishSource(source.id, release: true)
        XCTAssertTrue(out.unchanged)
        XCTAssertTrue(out.released)
        XCTAssertEqual(out.version, 2)

        try await backend.disconnectGitHub()
        let withdrawn = try await backend.sources().first?.connected
        XCTAssertEqual(withdrawn, false)
        let refused = await code { _ = try await backend.publishSource(source.id, release: true) }
        XCTAssertEqual(refused, "github_required")
        try await backend.removeSource(source.id)
        let left = try await backend.sources()
        XCTAssertEqual(left, [])
        owned = try await backend.ownedApps()
        XCTAssertEqual(owned.first?.released, 2)
    }

    func testDemoAppWithAServerWaitsForAnOperatorAndAsksForTheNetwork() async throws {
        let backend: any AppsBackend = DemoAppsBackend(catalog: [], official: [])
        let source = try await connect(backend, 2)
        let result = try await backend.publishSource(source.id, release: true)
        XCTAssertFalse(result.released)
        XCTAssertEqual(result.review, "signs")
        XCTAssertEqual(result.source.latest?.auto_release, true)
        XCTAssertEqual(result.findings.first?.code, "server")
        XCTAssertEqual(result.servers?.allConfirmed, false)
        let checked = try await backend.checkServers(app: result.app.id)
        XCTAssertTrue(checked.allConfirmed)
        let refused = await code { try await backend.release(app: result.app.id, version: 1) }
        XCTAssertEqual(refused, "forbidden")
        let opened = try await backend.open(app: result.app.id, preview: 1)
        XCTAssertEqual(opened.needsConsent, ["storage", "profile.basic", "network"])
        XCTAssertEqual(opened.app.network?.hosts, ["api.example.com"])
        XCTAssertTrue(opened.app.sharesName)

        // The consent is to the servers of the version that was shown.
        let unsaid = await code { _ = try await backend.grant(app: result.app.id, permissions: opened.needsConsent, version: nil) }
        XCTAssertEqual(unsaid, "unsupported")
        let other = await code { _ = try await backend.grant(app: result.app.id, permissions: opened.needsConsent, version: 7) }
        XCTAssertEqual(other, "conflict")
        _ = try await backend.grant(app: result.app.id, permissions: opened.needsConsent, version: 1)
        let allowed = try await backend.open(app: result.app.id, preview: 1)
        XCTAssertEqual(allowed.needsConsent, [])
    }

    func testConsentToServersCarriesTheVersion() async throws {
        let log = Log()
        let client = AppsClient(base: URL(string: "https://api.example.invalid/m")!, developerBase: URL(string: "https://api.example.invalid/d")!,
                                session: { ("s", Date().timeIntervalSince1970 + 900) }, transport: { request in
            await log.add(request)
            return (Data(#"{"permissions":["storage"]}"#.utf8), 200)
        })
        _ = try await client.grant(app: "App1", permissions: ["storage", "network"], version: 3)
        _ = try await client.grant(app: "App1", permissions: ["storage"], version: 3)
        let requests = await log.requests
        XCTAssertEqual(try JSONValue.parse(requests[0].httpBody ?? Data()), ["permissions": ["storage", "network"], "version": 3])
        XCTAssertEqual(try JSONValue.parse(requests[1].httpBody ?? Data()), ["permissions": ["storage"]])
    }

    func testAnUnreleasedAppIsKnownByItsNewestVersion() async throws {
        let client = AppsClient(base: URL(string: "https://api.example.invalid/m")!, developerBase: URL(string: "https://api.example.invalid/d")!,
                                session: { ("s", Date().timeIntervalSince1970 + 900) }, transport: { request in
            let body = request.url?.path == "/d/apps/App1" ? #"{"id":"App1","versions":[{"number":1,"state":"rejected"},{"number":2,"state":"checked"}]}"# : #"{"id":"App2","versions":[]}"#
            return (Data(body.utf8), 200)
        })
        let newest = try await client.newestVersion(app: "App1")
        XCTAssertEqual(newest, OwnVersion(number: 2, state: "checked"))
        let none = try await client.newestVersion(app: "App2")
        XCTAssertNil(none)

        let backend: any AppsBackend = DemoAppsBackend(catalog: [], official: [])
        let draft = try await backend.publishSource(connect(backend, 1).id, release: false).app.id
        let version = try await backend.newestVersion(app: draft)
        XCTAssertEqual(version, OwnVersion(number: 1, state: "checked"))
        let plain = await code { _ = try await backend.open(app: draft, start: nil) }
        XCTAssertEqual(plain, "not_found")
        let preview = try await backend.open(app: draft, preview: try XCTUnwrap(version).number)
        XCTAssertEqual(preview.app.id, draft)
        // What the preview was allowed puts the draft among the opened ones, still unreleased.
        _ = try await backend.grant(app: draft, permissions: ["storage"], version: 1)
        let opened = try await backend.me().opened
        XCTAssertEqual(opened.map(\.id), [draft])
        let released = try await backend.ownedApps().first { $0.id == draft }?.released
        XCTAssertNil(released)
        let source = try await backend.addSource(repository: 2, branch: nil, folder: nil, terms: 1)
        let waiting = try await backend.publishSource(source.id, release: true).app.id
        let state = try await backend.newestVersion(app: waiting)?.state
        XCTAssertEqual(state, "review")
    }

    func testServersAreNamedWhenTheNameWillGoToThem() async throws {
        let backend: any AppsBackend = DemoAppsBackend(catalog: [], official: [])
        let source = try await connect(backend, 2)
        var app = try await backend.publishSource(source.id, release: false).app
        XCTAssertNotNil(app.network(askedWith: ["network"]))
        XCTAssertNotNil(app.network(askedWith: ["profile.basic"]))
        XCTAssertNil(app.network(askedWith: ["chat.members"]))
        // Apps of Zeyt and its partners have no policy and are never asked about servers.
        app.network?.privacy_policy = nil
        XCTAssertNil(app.network(askedWith: ["profile.basic"]))
        app.network = nil
        XCTAssertFalse(app.sharesName)
    }

    func testOperatorsNeedAReasonToCutServersOff() {
        XCTAssertTrue(ModerationAction.blockServers.needsReason)
        XCTAssertFalse(ModerationAction.unblockServers.needsReason)
    }
}
