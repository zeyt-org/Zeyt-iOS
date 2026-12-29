import Foundation

/// The apps service of the demonstration (App Review, the DEV button): never touches the network. It holds the apps of
/// `DemoAppsCatalog` and quick artifacts made in this session, and keeps each context's stores by the rules of the
/// server's storage.rs — the same operations, errors, `seq`, change feed and snapshot shapes — so the apps behave as
/// they will with the real service.
///
/// Chat contexts take the tokens the chat demonstration hands out, `demo:<messageID>:<appID>`: one context per message,
/// and every request on it carries the same token.
public actor DemoAppsBackend: AppsBackend {
    /// The demonstration's person, as apps see them.
    public static let appUser = "demo-self"
    /// Stands in for the signed launch token: there is no key to sign with and nobody to check it.
    public static let launchToken = "demo"

    private struct App {
        var info: AppInfo
        let owned: Bool
        let order: Int
        /// From GitHub: a version made for the author's preview while `info` runs, or while nothing does (`released` false).
        var draft: AppInfo?
        var released = true
        var newest: AppInfo { draft ?? info }
        /// The hash of the icon its manifest names, among the version's files, as the service lists it.
        var icon: String? { info.version.manifest.icon.flatMap { path in info.version.files.first { $0.path == path }?.hash } }
    }
    private struct Slot { var value: JSONValue; var seq: Int64 }
    private struct LogEntry { let entry: Int64; let user: String; var value: JSONValue; let at: Int64; var retracted: Bool }
    private struct Doc { var value: JSONValue; var version: Int64 }
    private struct Context {
        let id: String
        let app: String
        let kind: String
        let message: String?
        var seq: Int64 = 0
        var changes: [JSONValue] = []
        var writes: [String: JSONValue] = [:]
        var privateItems: [String: JSONValue] = [:]
        var slots: [String: [String: Slot]] = [:]
        var logs: [String: [LogEntry]] = [:]
        var docs: [String: Doc] = [:]
        /// store → key → user → amount.
        var counters: [String: [String: [String: Int64]]] = [:]
    }

    private static let knownPermissions: Set<String> = ["storage", "profile.basic", "chat.members", "clipboard.write", "network"]
    private static let reasons: Set<String> = ["spam", "abuse", "illegal", "fraud", "age", "other"]
    private static let kinds = ["slot.set": "slot", "slot.clear": "slot", "log.append": "log", "log.retract": "log", "doc.set": "doc", "counter.add": "counter"]
    private static let noAccess = AppsError(code: "forbidden", message: "No access to the app in this chat.", status: 403)
    private static let quota = AppsError.tooLarge("The app's storage is full.")

    private var apps: [String: App]
    private var files: [String: Data]
    private var grants: [String: (permissions: [String], at: Double)] = [:]
    /// The demonstration's chat list of apps, newest first.
    private var chatApps: [String] = []
    private var contexts: [String: Context] = [:]
    /// `personal:<app>` and `chat:<message>` → the context: one instance per message, one personal per app.
    private var contextKeys: [String: String] = [:]
    private var watchers: [String: [UUID: AsyncThrowingStream<AppLive, Error>.Continuation]] = [:]
    private var made = 0
    /// Submissions of the demonstration's own apps: they stay pending, as nobody reviews them here.
    private var submissions: [String: OwnedCatalog] = [:]

    /// Whether GitHub is «connected»; the demonstration never opens it.
    private var githubSince: Double?
    private static let repositories: [GitHubAccount.Repository] = [("quiz", false), ("notes-server", false), ("budget", true)].enumerated().map { at, entry in
        GitHubAccount.Repository(id: Int64(at + 1), name: "demo-author/\(entry.0)", private: entry.1, url: "https://github.com/demo-author/\(entry.0)")
    }
    /// Sources of this session, and how many commits of each were published.
    private var connected: [(source: AppSource, commits: Int)] = []
    /// app → its author's servers.
    private var authorServers: [String: AuthorServers] = [:]

    /// The catalog's short names → their apps: the official packages' and the one-page apps' with a `slug`.
    private let slugs: [String: String]
    private static var categories: [CatalogCategory] {
        [CatalogCategory(id: "study", title: "Study"), CatalogCategory(id: "games", title: "Games"),
         CatalogCategory(id: "polls", title: "Polls and votes"), CatalogCategory(id: "tools", title: "Tools"),
         CatalogCategory(id: "fun", title: "Fun"), CatalogCategory(id: "other", title: "Other")]
    }

    /// `catalog` and `official`: the demonstration's apps (one-page ones and Pairx's official packages); tests give their own.
    public init(catalog: [DemoAppsCatalog.Entry] = DemoAppsCatalog.entries, official: [DemoOfficialApps.Package] = DemoAppsCatalog.official) {
        var apps: [String: App] = [:], files: [String: Data] = [:], slugs: [String: String] = [:]
        // The official packages first, in apps.json's order: the real apps.
        for (order, app) in official.enumerated() {
            apps[app.id] = App(info: Self.packageInfo(app), owned: false, order: order)
            for file in app.files { files[AppsHash.sha256(file.data)] = file.data }
            slugs[app.slug] = app.id
        }
        for (at, entry) in catalog.enumerated() {
            let manifest = AppManifest(name: entry.name, description: entry.description,
                                       stores: entry.stores.mapValues { AppStoreSpec(type: $0, writers: "everyone") })
            let html = Data(entry.html.utf8)
            var info = Self.info(id: entry.id, origin: "developer", number: 1, html: html, manifest: manifest)
            if let slug = entry.slug {
                info.catalog = AppCatalogInfo(slug: slug, link: "https://\(Brand.links)/app/\(slug)", category: entry.category, publisher: Brand.app, summary: entry.summary)
                // The demonstration's apps are Pairx's own, as the official ones of the service are.
                info.official = true
                slugs[slug] = entry.id
            }
            apps[entry.id] = App(info: info, owned: false, order: official.count + at)
            files[AppsHash.sha256(html)] = html
        }
        self.apps = apps
        self.files = files
        self.slugs = slugs
        self.made = apps.count
    }

    /// An official package as the service describes it: each file by its hash, the version's hash over all of them.
    private static func packageInfo(_ app: DemoOfficialApps.Package) -> AppInfo {
        let files = app.files.map { AppFile(path: $0.path, hash: AppsHash.sha256($0.data), size: $0.data.count, mime: DemoOfficialApps.mimeType($0.path)) }
        let hash = AppsHash.sha256(Data(files.sorted { $0.path < $1.path }.map { "\($0.path) \($0.hash)\n" }.joined().utf8))
        let link = "https://\(Brand.links)/app/\(app.slug)"
        var info = AppInfo(id: app.id, name: app.manifest.name, link: link, origin: "developer",
                           version: AppVersionInfo(number: 1, hash: hash, state: "checked", manifest: app.manifest, files: files))
        info.catalog = AppCatalogInfo(slug: app.slug, link: link, category: app.category, publisher: Brand.app, summary: app.manifest.description)
        info.official = true
        return info
    }

    // MARK: Apps

    public func quick(html: String, title: String?, ageRating: String?) throws -> QuickResult {
        let manifest = try Self.quickManifest(html: html, title: title, ageRating: ageRating)
        let id = Self.newID()
        let data = Data(html.utf8)
        made += 1
        apps[id] = App(info: Self.info(id: id, origin: "quick", number: 1, html: data, manifest: manifest), owned: true, order: made)
        files[AppsHash.sha256(data)] = data
        // The demo chat sends only apps it knows by name.
        DemoAppsCatalog.remember(id: id, name: manifest.name)
        return QuickResult(app: apps[id]!.info, released: true, findings: [])
    }

    /// Released at once, as every demonstration version, after the service's rules against the running one.
    public func quickVersion(app id: String, html: String, title: String?, ageRating: String?) throws -> QuickResult {
        guard var app = apps[id], app.owned, app.info.origin == "quick" else { throw AppsError.notFound }
        let manifest = try Self.quickManifest(html: html, title: title, ageRating: ageRating)
        let problems = manifest.upgradeProblems(from: app.info.version.manifest)
        guard problems.isEmpty else { throw AppsError.unsupported(problems.joined(separator: "\n")) }
        let data = Data(html.utf8)
        app.info = Self.info(id: id, origin: "quick", number: app.info.version.number + 1, html: data, manifest: manifest)
        apps[id] = app
        files[AppsHash.sha256(data)] = data
        DemoAppsCatalog.remember(id: id, name: manifest.name)
        return QuickResult(app: app.info, released: true, findings: [])
    }

    public func app(_ id: String) throws -> (info: AppInfo, owner: Bool) {
        guard let app = apps[resolve(id)] else { throw AppsError.notFound }
        return (app.info, app.owned)
    }

    /// An app's id, or the id behind a short name of the catalog.
    private func resolve(_ id: String) -> String {
        slugs[id] ?? id
    }

    // MARK: The catalog

    public func catalog(query: String?, category: String?, offset: Int) -> CatalogPage {
        let term = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let found = apps.values.sorted { $0.order < $1.order }.compactMap { app -> CatalogApp? in
            guard let catalog = app.info.catalog, let slug = catalog.slug else { return nil }
            let entry = CatalogApp(id: app.info.id, slug: slug, link: catalog.link ?? app.info.link, name: app.info.name, summary: catalog.summary,
                                   category: catalog.category, category_title: Self.categories.first { $0.id == catalog.category }?.title,
                                   publisher: catalog.publisher, age_rating: app.info.version.manifest.age_rating, version: app.info.version.number,
                                   icon: app.icon, official: app.info.official)
            if let category, !category.isEmpty, catalog.category != category { return nil }
            if !term.isEmpty, ![entry.name, entry.summary ?? "", slug].contains(where: { $0.lowercased().contains(term) }) { return nil }
            return entry
        }
        return CatalogPage(categories: Self.categories, apps: offset == 0 ? found : [], next: nil)
    }

    public func submitToCatalog(app id: String, submission: CatalogSubmission) throws -> Int {
        guard let app = apps[id], app.owned else { throw AppsError.notFound }
        guard CatalogSubmission.isSlug(submission.slug) else { throw AppsError.unsupported("Short name: 3 to 20 Latin letters, digits and _, starting with a letter.") }
        guard submission.terms == CatalogSubmission.termsVersion else { throw AppsError.forbidden("Accept the developer rules.") }
        if slugs[submission.slug] != nil { throw AppsError(code: "conflict", message: "The short name \"\(submission.slug)\" is taken.", status: 409) }
        let number = submission.version ?? app.info.version.number
        submissions[id] = OwnedCatalog(state: "pending", listed: false, slug: submission.slug, version: number)
        return number
    }

    public func leaveCatalog(app id: String) throws {
        guard apps[id]?.owned == true else { throw AppsError.notFound }
        submissions[id] = nil
    }

    public func officialApps() -> [OfficialApp] {
        apps.values.filter { $0.info.isOfficial }.sorted { $0.order < $1.order }
            .map { OfficialApp(id: $0.info.id, name: $0.info.name, slug: $0.info.catalog?.slug, link: $0.info.catalog?.link ?? $0.info.link, icon: $0.icon) }
    }

    // The demonstration's person is no operator: «Проверка» never shows.
    public func moderationQueue() throws -> ModerationQueue { throw AppsError.notFound }
    public func moderationApp(_ id: String) throws -> ModerationApp { throw AppsError.notFound }
    public func decide(review: Int64, approve: Bool, note: String?) throws { throw AppsError.notFound }
    public func moderate(app: String, action: ModerationAction, reason: String?, version: Int?) throws { throw AppsError.notFound }

    // MARK: Apps from GitHub and authors' servers

    private static let githubRequired = AppsError(code: "github_required", message: "Connect GitHub first.", status: 409)

    public func github() -> GitHubAccount {
        guard let githubSince else { return GitHubAccount(available: true) }
        let list = Self.repositories.map { repository in
            var repository = repository
            repository.source = connected.first { $0.source.repository_id == repository.id }?.source.id
            return repository
        }
        return GitHubAccount(available: true, connection: .init(login: "demo-author", connected_at: githubSince), repositories: list)
    }

    /// The callback at once: there is no page to open.
    public func connectGitHub(choose: Bool) -> URL { URL(string: "\(GitHubPass.scheme)://github?code=demo&state=demo")! }

    public func completeGitHub(code: String, state: String) -> GitHubAccount {
        if githubSince == nil { githubSince = Date().timeIntervalSince1970 }
        return github()
    }

    public func disconnectGitHub() { githubSince = nil }

    public func sources() -> [AppSource] {
        connected.reversed().map { entry in
            var source = entry.source
            source.connected = githubSince != nil
            return source
        }
    }

    public func addSource(repository id: Int64, branch: String?, folder: String?, terms: Int?) throws -> AppSource {
        guard githubSince != nil else { throw Self.githubRequired }
        guard let repository = Self.repositories.first(where: { $0.id == id }) else {
            throw AppsError(code: "repository_not_found", message: "No access to this repository.", status: 404)
        }
        guard terms == CatalogSubmission.termsVersion || !connected.isEmpty else { throw AppsError.forbidden("Accept the developer rules.") }
        if let existing = connected.first(where: { $0.source.repository_id == id && $0.source.folder == folder }) { return existing.source }
        let source = AppSource(id: Self.newID(), repository: repository.name, repository_id: id, private: repository.private, url: repository.url, branch: branch, folder: folder)
        connected.append((source, 0))
        return source
    }

    /// Two commits: the first publication and one update; after them nothing is new. A repository with «server» in its name
    /// gets an app with its author's server, which waits for an operator, as at the service.
    public func publishSource(_ id: String, release: Bool) throws -> SourcePublish {
        let at = try sourceIndex(id)
        var entry = connected[at]
        guard githubSince != nil else { throw Self.githubRequired }
        let appID = entry.source.app ?? Self.newID()
        if entry.commits == 2, let last = entry.source.latest {
            // Nothing new: a draft goes out, or will once approved.
            if release && last.releasable { try self.release(app: appID, version: last.version) }
            else if release && !last.released { connected[at].source.latest?.auto_release = true }
            return try published(at, unchanged: true)
        }
        entry.commits += 1
        let name = String(entry.source.repository.split(separator: "/").last ?? "App"), number = (apps[appID]?.newest.version.number ?? 0) + 1
        let html = Data(Self.repositoryPage(name, number).utf8)
        var manifest = AppManifest(name: name, version: "1.0.\(number - 1)")
        let origin = "https://api.example.com", policy = "https://example.com/privacy", withServer = name.lowercased().contains("server")
        if withServer { manifest.networkAPIs = ["main": origin]; manifest.min_bridge = "1.4"; manifest.permissions = ["profile.basic"] }
        var info = Self.info(id: appID, origin: "github", number: number, html: html, manifest: manifest)
        var findings: [AppFinding] = []
        if withServer {
            info.network = AppNetwork(servers: [origin], privacy_policy: policy)
            info.version.state = "review"
            findings = [AppFinding(code: "server", path: "pairx.app.json", detail: "The app talks to its author's server: api.example.com", review: true)]
            if authorServers[appID] == nil {
                authorServers[appID] = AuthorServers(servers: [.init(origin: origin, confirmed: false, approved: false, file_url: origin + "/.well-known/pairx-app.json",
                                                                     file_content: "{\"apps\": [\"\(appID)\"]}")], privacy_policy: policy)
            }
        }
        files[AppsHash.sha256(html)] = html
        let runs = release && !withServer
        if var app = apps[appID] {
            if runs || !app.released { app.info = info; app.draft = nil; app.released = runs } else { app.draft = info }
            apps[appID] = app
        } else {
            made += 1
            apps[appID] = App(info: info, owned: true, order: made, released: runs)
        }
        DemoAppsCatalog.remember(id: appID, name: name)
        entry.source.app = appID
        entry.source.commit = String(AppsHash.sha256(Data("\(id) \(entry.commits)".utf8)).prefix(40))
        entry.source.published_at = Date().timeIntervalSince1970
        entry.source.latest = .init(version: number, state: info.version.state, released: runs, auto_release: release && withServer,
                                    review: withServer ? "signs" : nil, findings: findings, skipped: [".github/workflows/build.yml", "README.md"])
        connected[at] = entry
        return try published(at, unchanged: false)
    }

    private func published(_ at: Int, unchanged: Bool) throws -> SourcePublish {
        let source = connected[at].source
        guard let id = source.app, let app = apps[id], let latest = source.latest else { throw AppsError.notFound }
        return SourcePublish(source: source, app: app.newest, version: latest.version, released: latest.released, unchanged: unchanged,
                             review: latest.review, findings: latest.findings, skipped: latest.skipped, servers: authorServers[id])
    }

    public func removeSource(_ id: String) throws { connected.remove(at: try sourceIndex(id)) }

    public func release(app id: String, version: Int) throws {
        guard var app = apps[id], app.owned, app.newest.version.number == version else { throw AppsError.notFound }
        guard app.newest.version.state == "checked" else { throw AppsError.forbidden("The version is under review.") }
        app.info = app.newest; app.draft = nil; app.released = true
        apps[id] = app
        for at in connected.indices where connected[at].source.app == id { connected[at].source.latest?.released = true }
    }

    public func servers(app id: String) throws -> AuthorServers {
        guard apps[id]?.owned == true else { throw AppsError.notFound }
        return authorServers[id] ?? AuthorServers(servers: [])
    }

    /// Every server answers with the right file here.
    public func checkServers(app id: String) throws -> AuthorServers {
        var found = try servers(app: id)
        for at in found.servers.indices { found.servers[at].confirmed = true }
        if !found.servers.isEmpty { authorServers[id] = found }
        return found
    }

    private func sourceIndex(_ id: String) throws -> Int {
        guard let at = connected.firstIndex(where: { $0.source.id == id }) else { throw AppsError.notFound }
        return at
    }

    /// The page of a demonstration's repository: its name and the version, so an update is seen.
    private static func repositoryPage(_ name: String, _ number: Int) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>\(name)</title>
        <style>:root { color-scheme: light dark } body { margin: 0; min-height: 100vh; display: grid; place-content: center; text-align: center; font: 17px -apple-system, system-ui }</style></head>
        <body><h1>\(name)</h1><p>1.0.\(number - 1)</p><script>pairx.call('app.ready')</script></body></html>
        """
    }

    public func file(_ hash: String) throws -> Data {
        guard let data = files[hash] else { throw AppsError.notFound }
        return data
    }

    public func ownedApps() -> [OwnedApp] {
        apps.values.filter(\.owned).sorted { $0.order > $1.order }
            .map { OwnedApp(id: $0.info.id, name: $0.info.name, origin: $0.info.origin, released: $0.released ? $0.info.version.number : nil, blocked: false, catalog: submissions[$0.info.id]) }
    }

    public func newestVersion(app: String) throws -> OwnVersion? {
        guard let found = apps[app], found.owned else { throw AppsError.notFound }
        return OwnVersion(number: found.newest.version.number, state: found.newest.version.state)
    }

    // MARK: Opening and consent

    public func open(app ref: String, start: String?) throws -> AppOpened {
        if let start, !AppsHash.isSegment(start) { throw AppsError.unsupported("start: up to 64 Latin letters, digits, _ and -.") }
        let id = resolve(ref)
        // The demonstration has no server: an app that needs its API (Pairx) opens as a preview, with its own fixtures.
        if let app = apps[id], !app.info.version.manifest.networkAPIs.isEmpty {
            var opened = try open(id, kind: "preview", key: nil, message: nil)
            opened.start = start
            return opened
        }
        var opened = try open(id, kind: "personal", key: "personal:" + id, message: nil)
        opened.start = start
        return opened
    }

    /// `demo:<messageID>:<appID>`; any other token is an app that does not exist.
    public func open(contextToken: String, start: String?) throws -> AppOpened {
        if let start, !AppsHash.isSegment(start) { throw AppsError.unsupported("start: up to 64 Latin letters, digits, _ and -.") }
        guard let (message, id) = Self.chatToken(contextToken), apps[id] != nil else { throw AppsError.notFound }
        if let existing = contextKeys["chat:" + message], contexts[existing]?.app != id { throw AppsError.notFound }
        var opened = try open(id, kind: "chat", key: "chat:" + message, message: message)
        opened.start = start
        return opened
    }

    /// Each preview starts with empty data of its own, as the server's previews are erased on closing.
    public func open(app id: String, preview: Int) throws -> AppOpened {
        guard let app = apps[id], (1...app.newest.version.number).contains(preview) else { throw AppsError.notFound }
        return try open(id, kind: "preview", key: nil, message: nil, draft: preview == app.draft?.version.number)
    }

    private func open(_ id: String, kind: String, key: String?, message: String?, draft: Bool = false) throws -> AppOpened {
        guard var app = apps[id], app.released || kind == "preview" else { throw AppsError.notFound }
        if draft { app.info = app.newest }
        let contextID: String
        if let key, let existing = contextKeys[key] {
            contextID = existing
        } else {
            contextID = Self.newID()
            contexts[contextID] = Context(id: contextID, app: id, kind: kind, message: message)
            if let key { contextKeys[key] = contextID }
        }
        let missing = missingConsent(app)
        guard missing.isEmpty, let context = contexts[contextID] else {
            return AppOpened(contextID: contextID, contextKind: kind, app: app.info, appUser: nil, launchToken: nil, snapshot: nil, needsConsent: missing)
        }
        return AppOpened(contextID: contextID, contextKind: kind, app: app.info, appUser: Self.appUser, launchToken: Self.launchToken,
                         snapshot: snapshot(of: context, app.info.version.manifest), needsConsent: [])
    }

    public func grant(app id: String, permissions: [String], version: Int?) throws -> [String] {
        guard let app = apps[id] else { throw AppsError.notFound }
        guard !permissions.isEmpty, permissions.count <= 16, permissions.allSatisfy(Self.knownPermissions.contains) else {
            throw AppsError.unsupported("Unknown permission.")
        }
        if permissions.contains("network") {
            guard let version else { throw AppsError.unsupported("Consent to servers needs the version.") }
            guard version == app.info.version.number || version == app.draft?.version.number else {
                throw AppsError(code: "conflict", message: "The app has changed.", status: 409)
            }
        }
        var granted = grants[id]?.permissions ?? []
        for permission in permissions where !granted.contains(permission) { granted.append(permission) }
        grants[id] = (granted, Date().timeIntervalSince1970)
        return granted
    }

    public func revoke(app id: String) { grants[id] = nil; chatApps.removeAll { $0 == id } }

    private func chatList() -> [ChatApp] {
        chatApps.compactMap { id in apps[id].map { ChatApp(id: id, name: $0.info.version.manifest.name, summary: $0.info.version.manifest.description,
                                                           official: $0.info.official, icon: $0.icon) } }
    }

    public func addToChats(app id: String) throws -> [ChatApp] {
        guard apps[id] != nil else { throw AppsError.notFound }
        guard grants[id] != nil else { throw AppsError(code: "conflict", message: Strings.Apps.openFirst, status: 409) }
        if !chatApps.contains(id) { chatApps.insert(id, at: 0) }
        return chatList()
    }

    public func removeFromChats(app id: String) -> [ChatApp] { chatApps.removeAll { $0 == id }; return chatList() }

    public func orderChats(_ ids: [String]) -> [ChatApp] {
        chatApps = ids.filter { chatApps.contains($0) } + chatApps.filter { !ids.contains($0) }
        return chatList()
    }

    /// Nobody is asked their age any more: the answer of an older screen is taken and forgotten, as the service does.
    public func declareAge(adult: Bool) {}

    public func report(app id: String, reason: String, comment: String?) throws {
        guard Self.reasons.contains(reason) else { throw AppsError.unsupported("Unknown reason.") }
        guard apps[id] != nil else { throw AppsError.notFound }
    }

    public func me() -> AppsMe {
        let opened = grants.compactMap { id, grant in
            apps[id].map { OpenedApp(id: id, name: $0.info.name, permissions: grant.permissions, granted_at: grant.at, icon: $0.icon, official: $0.info.official) }
        }
        return AppsMe(opened: opened.sorted { $0.openedAt > $1.openedAt }, adult: true, chats: chatList())
    }

    private func missingConsent(_ app: App) -> [String] {
        let granted = grants[app.info.id]?.permissions ?? []
        let network = app.info.network == nil ? [] : ["network"]
        return (["storage"] + app.info.version.manifest.permissions + network).filter { !granted.contains($0) }
    }

    // MARK: Storage

    public func snapshot(context id: String, chatToken: String?) throws -> JSONValue {
        let context = try access(id, chatToken)
        return snapshot(of: context, try manifest(of: context))
    }

    public func changes(context id: String, after: Int64, chatToken: String?) throws -> AppChanges {
        let context = try access(id, chatToken)
        let after = max(0, after)
        guard after < context.seq else { return AppChanges(seq: context.seq, changes: [], more: false, tooLong: false) }
        let page = Array(context.changes.lazy.filter { ($0["seq"]?.int64 ?? 0) > after }.prefix(500))
        guard page.first?["seq"]?.int64 == after + 1 else { return AppChanges(seq: context.seq, changes: [], more: false, tooLong: true) }
        let last = page.last?["seq"]?.int64 ?? after
        return AppChanges(seq: context.seq, changes: page, more: last < context.seq, tooLong: false)
    }

    /// One write by the rules of storage.rs: once per `write_id`; the demonstration's person sent every instance, so
    /// any store's writers include them.
    public func write(context id: String, body: [String: JSONValue], chatToken: String?) throws -> JSONValue {
        var context = try access(id, chatToken)
        let manifest = try manifest(of: context)
        guard let app = apps[context.app], missingConsent(app).isEmpty else {
            throw AppsError(code: "consent_required", message: "The app's permissions need your consent.", status: 403)
        }
        guard let writeID = body["write_id"]?.string, Self.isUUID(writeID) else { throw AppsError.unsupported("write_id (UUID) is required.") }
        let key = writeID.lowercased()
        if let done = context.writes[key] { return done }
        let op = body["op"]?.string ?? ""
        let user = Self.appUser

        if op == "private.set" {
            guard let items = body["items"]?.object else { throw AppsError.unsupported("An items object is required.") }
            guard items.values.allSatisfy({ $0.string != nil }) else { throw AppsError.unsupported("localStorage holds strings only.") }
            guard JSONValue.object(items).encoded().count <= 256 << 10 else { throw Self.quota }
            context.privateItems = items
            let result: JSONValue = ["ok": true]
            context.writes[key] = result
            contexts[id] = context
            return result
        }

        guard let kind = Self.kinds[op] else { throw AppsError.unsupported("Unknown operation.") }
        guard let name = body["store"]?.string else { throw AppsError.unsupported("No store given.") }
        guard let store = manifest.stores[name] else { throw AppsError.unsupported("The manifest has no such store.") }
        guard store.type == kind else { throw AppsError.unsupported("The operation doesn't fit the store's type.") }
        func value(limit: Int, _ tooLarge: String) throws -> JSONValue {
            guard let value = body["value"] else { throw AppsError.unsupported("No value given.") }
            guard value.encoded().count <= limit else { throw AppsError.tooLarge(tooLarge) }
            return value
        }

        let next = context.seq + 1
        var change: [String: JSONValue], result: [String: JSONValue] = [:]
        switch op {
        case "slot.set":
            let value = try value(limit: 16 << 10, "The value is over 16 KiB.")
            context.slots[name, default: [:]][user] = Slot(value: value, seq: next)
            change = ["op": "slot", "user": .string(user), "value": value]
        case "slot.clear":
            context.slots[name]?[user] = nil
            change = ["op": "slot", "user": .string(user), "value": .null]
        case "log.append":
            let value = try value(limit: 4 << 10, "The log entry is over 4 KiB.")
            guard (context.logs[name]?.count ?? 0) < 10_000 else { throw Self.quota }
            // The entry number is the context's seq: the server's order, the same for everyone.
            let at = Int64(Date().timeIntervalSince1970)
            context.logs[name, default: []].append(LogEntry(entry: next, user: user, value: value, at: at, retracted: false))
            change = ["op": "log", "entry": Self.number(next), "user": .string(user), "value": value, "at": Self.number(at)]
            result = ["entry": Self.number(next), "at": Self.number(at)]
        case "log.retract":
            guard let entry = body["entry"]?.int64 else { throw AppsError.unsupported("No entry given.") }
            guard let index = context.logs[name]?.firstIndex(where: { $0.entry == entry }) else {
                throw AppsError(code: "not_found", message: "No such entry.", status: 404)
            }
            guard context.logs[name]?[index].user == user else { throw AppsError.forbidden("You can only remove your own entry.") }
            context.logs[name]?[index].retracted = true
            context.logs[name]?[index].value = .null
            change = ["op": "retract", "entry": Self.number(entry)]
        case "doc.set":
            let value = try value(limit: 16 << 10, "The value is over 16 KiB.")
            let version = body["version"]?.int64.flatMap { Int32(exactly: $0) }.map(Int64.init) ?? 0
            let current = context.docs[name]?.version ?? 0
            guard version == current else {
                throw AppsError(code: "conflict", message: "The document has changed: version \(current).", status: 409)
            }
            context.docs[name] = Doc(value: value, version: current + 1)
            change = ["op": "doc", "value": value, "version": Self.number(current + 1), "by": .string(user)]
            result = ["version": Self.number(current + 1)]
        default:
            guard let counter = body["key"]?.string, !counter.isEmpty, counter.count <= 64 else {
                throw AppsError.unsupported("A counter key of up to 64 characters is required.")
            }
            guard let amount = body["amount"]?.int64, amount != 0, abs(amount) <= 1_000_000 else {
                throw AppsError.unsupported("A non-zero number up to a million is required.")
            }
            let mine = context.counters[name]?[counter]?[user]
            if mine == nil, (context.counters[name]?.count ?? 0) >= 1_000 { throw Self.quota }
            let (after, overflow) = (mine ?? 0).addingReportingOverflow(amount)
            if overflow { throw AppsError.unsupported("The number is too large.") }
            if let limit = store.per_user_limit, abs(after) > Int64(limit) {
                throw AppsError.forbidden("No more than \(limit) per person.")
            }
            context.counters[name, default: [:]][counter, default: [:]][user] = after == 0 ? nil : after
            if context.counters[name]?[counter]?.isEmpty == true { context.counters[name]?[counter] = nil }
            let total = context.counters[name]?[counter]?.values.reduce(0, +) ?? 0
            change = ["op": "counter", "key": .string(counter), "total": Self.number(total), "user": .string(user), "mine": Self.number(after)]
            result = ["total": Self.number(total), "mine": Self.number(after)]
        }

        context.seq = next
        change["seq"] = Self.number(next)
        change["store"] = .string(name)
        context.changes.append(.object(change))
        result["seq"] = Self.number(next)
        let answer = JSONValue.object(result)
        context.writes[key] = answer
        contexts[id] = context
        notify(id, next)
        return answer
    }

    /// Everything the person put in the context goes; their log entries are retracted so the others keep their order.
    /// As the service's `people`: in a chat, with chat.members declared and given; the demonstration's IDs are
    /// `demo-<account>` (its own person is `appUser`, which the container puts in by itself).
    public func people(context id: String, accounts: [String], chatToken: String?) throws -> [String: String] {
        let context = try access(id, chatToken)
        guard let app = apps[context.app], context.kind == "chat", app.info.version.manifest.permissions.contains("chat.members") else {
            throw AppsError(code: "forbidden", message: "Chat members are only for apps in a chat with the chat.members permission.", status: 403)
        }
        guard !missingConsent(app).contains("chat.members") else {
            throw AppsError(code: "consent_required", message: "The app's permissions need your consent.", status: 403)
        }
        guard accounts.count <= 500, accounts.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 64 }) else { throw AppsError.unsupported("accounts: up to 500 account IDs.") }
        return Dictionary(accounts.map { ($0, "demo-" + $0.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) }, uniquingKeysWith: { first, _ in first })
    }

    /// The demonstration has no service to play matches: no match, and none starts; the bots still play.
    public func match(context id: String, chatToken: String?) throws -> JSONValue {
        _ = try access(id, chatToken)
        return .null
    }

    public func matchAct(context id: String, body: [String: JSONValue], chatToken: String?) throws -> JSONValue {
        _ = try access(id, chatToken)
        throw AppsError.unsupported("In the demo, games are not played in chats: play against the bots.")
    }

    public func eraseMine(context id: String, chatToken: String?) throws {
        var context = try access(id, chatToken)
        let user = Self.appUser
        context.privateItems = [:]
        for store in context.slots.keys { context.slots[store]?[user] = nil }
        for store in context.counters.keys {
            for counter in context.counters[store]?.keys.map({ $0 }) ?? [] {
                context.counters[store]?[counter]?[user] = nil
                if context.counters[store]?[counter]?.isEmpty == true { context.counters[store]?[counter] = nil }
            }
        }
        for store in context.logs.keys {
            for index in context.logs[store]?.indices.map({ $0 }) ?? [] where context.logs[store]?[index].user == user {
                context.logs[store]?[index].retracted = true
                context.logs[store]?[index].value = .null
            }
        }
        context.seq += 1
        context.changes.append(["op": "reset", "seq": Self.number(context.seq), "store": ""])
        contexts[id] = context
        notify(id, context.seq)
    }

    /// The current `seq` and who is here (only I: the demonstration has no one else) at once, then the `seq` of every write.
    public func live(context id: String, chatToken: String?) throws -> AsyncThrowingStream<AppLive, Error> {
        let context = try access(id, chatToken)
        let (stream, continuation) = AsyncThrowingStream<AppLive, Error>.makeStream()
        let key = UUID()
        watchers[id, default: [:]][key] = continuation
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            Task { await self.unwatch(id, key) }
        }
        continuation.yield(.seq(context.seq))
        continuation.yield(.present([Self.appUser]))
        return stream
    }

    // MARK: Plumbing

    private func access(_ id: String, _ chatToken: String?) throws -> Context {
        guard let context = contexts[id] else { throw AppsError.notFound }
        if context.kind == "chat" {
            guard let token = chatToken, let (message, app) = Self.chatToken(token), message == context.message, app == context.app else { throw Self.noAccess }
        }
        return context
    }

    private func manifest(of context: Context) throws -> AppManifest {
        guard let app = apps[context.app] else { throw AppsError.notFound }
        return app.info.version.manifest
    }

    private func snapshot(of context: Context, _ manifest: AppManifest) -> JSONValue {
        var stores: [String: JSONValue] = [:]
        for (name, store) in manifest.stores {
            switch store.type {
            case "slot":
                stores[name] = ["type": "slot", "slots": .object((context.slots[name] ?? [:]).mapValues(\.value))]
            case "log":
                let entries = (context.logs[name] ?? []).map { entry -> JSONValue in
                    ["entry": Self.number(entry.entry), "user": .string(entry.user), "value": entry.value, "at": Self.number(entry.at), "retracted": .bool(entry.retracted)]
                }
                stores[name] = ["type": "log", "entries": .array(entries)]
            case "doc":
                let doc = context.docs[name]
                stores[name] = ["type": "doc", "value": doc?.value ?? .null, "version": Self.number(doc?.version ?? 0)]
            case "counter":
                let keys = context.counters[name] ?? [:]
                let totals = keys.mapValues { Self.number($0.values.reduce(0, +)) }
                let mine = keys.compactMapValues { $0[Self.appUser].map(Self.number) }
                stores[name] = ["type": "counter", "totals": .object(totals), "mine": .object(mine)]
            default:
                continue
            }
        }
        return ["seq": Self.number(context.seq), "private": .object(context.privateItems), "stores": .object(stores)]
    }

    private func notify(_ id: String, _ seq: Int64) {
        for continuation in watchers[id]?.values ?? [:].values { continuation.yield(.seq(seq)) }
    }

    private func unwatch(_ id: String, _ key: UUID) {
        watchers[id]?[key] = nil
        if watchers[id]?.isEmpty == true { watchers[id] = nil }
    }

    /// `demo:<messageID>:<appID>` → its parts; the app id is after the last colon.
    private static func chatToken(_ token: String) -> (message: String, app: String)? {
        guard token.hasPrefix("demo:"), let colon = token.lastIndex(of: ":") else { return nil }
        let start = token.index(token.startIndex, offsetBy: 5)
        guard colon >= start else { return nil }
        let message = token[start..<colon], app = token[token.index(after: colon)...]
        guard !message.isEmpty, AppsHash.isSegment(String(app)) else { return nil }
        return (String(message), String(app))
    }

    private static func number(_ value: Int64) -> JSONValue { .number(Double(value)) }

    private static func info(id: String, origin: String, number: Int, html: Data, manifest: AppManifest) -> AppInfo {
        let hash = AppsHash.sha256(html)
        let version = AppVersionInfo(number: number, hash: hash, state: "checked", manifest: manifest,
                                     files: [AppFile(path: manifest.entry, hash: hash, size: html.count, mime: "text/html")])
        return AppInfo(id: id, name: manifest.name, link: "https://\(Brand.links)/app/" + id, origin: origin, version: version)
    }

    /// As the server's quick artifact: the given title, else `<title>`, else «Приложение»; stores, permissions,
    /// description and age rating from `<script type="application/pairx+json">`.
    private static func quickManifest(html: String, title: String?, ageRating: String?) throws -> AppManifest {
        guard html.utf8.count <= 512 << 10 else { throw AppsError.tooLarge("HTML is over 512 KiB") }
        var embedded: [String: JSONValue] = [:]
        if let json = firstMatch(#"<script\b[^>]*\btype\s*=\s*["']?application/pairx\+json["']?[^>]*>(.*?)</script\s*>"#, in: html) {
            guard let value = try? JSONValue.parse(Data(json.trimmingCharacters(in: .whitespacesAndNewlines).utf8)), let object = value.object else {
                throw AppsError.unsupported("pairx+json settings: invalid JSON")
            }
            embedded = object
        }
        let rating = ageRating ?? embedded["age_rating"]?.string ?? "all"
        // Every app is for everyone, as the service checks it (the server's code manifest.rs).
        if rating == "18+" { throw AppsError.unsupported("\(Brand.app) has no 18+ apps: an app must suit everyone (\"all\")") }
        guard rating == "all" else { throw AppsError.unsupported("age_rating: only \"all\", not \"\(rating)\"") }
        let given = title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let name = given ?? firstMatch(#"<title\b[^>]*>(.*?)</title\s*>"#, in: html).map(cleanTitle)?.nilIfEmpty ?? "App"
        let stores = embedded["stores"].flatMap { try? JSONDecoder().decode([String: AppStoreSpec].self, from: $0.encoded()) } ?? [:]
        let permissions = embedded["permissions"]?.array?.compactMap(\.string) ?? []
        return AppManifest(name: name, description: embedded["description"]?.string ?? "", permissions: permissions, age_rating: rating,
                           stores: stores.mapValues { AppStoreSpec(type: $0.type, writers: $0.writers ?? "everyone", per_user_limit: $0.per_user_limit) })
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// The five basic entities decoded, whitespace collapsed, at most 64 characters.
    private static func cleanTitle(_ raw: String) -> String {
        var text = raw
        for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"), ("&amp;", "&")] {
            text = text.replacingOccurrences(of: entity, with: character)
        }
        let words = text.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)).filter { !$0.isEmpty }
        return String(words.joined(separator: " ").prefix(64))
    }

    /// 128 random bits in base62, like the service's ids.
    private static func newID() -> String {
        let alphabet = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz")
        return String((0..<22).map { _ in alphabet.randomElement()! })
    }

    private static func isUUID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 36 else { return false }
        return bytes.enumerated().allSatisfy { index, byte in
            [8, 13, 18, 23].contains(index) ? byte == 45 : (48...57).contains(byte) || (65...70).contains(byte) || (97...102).contains(byte)
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
