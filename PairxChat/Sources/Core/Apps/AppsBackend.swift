import Foundation

/// Everything the app's screens ask of the apps service. The real client and the
/// demonstration both implement it, so the screens never know which one they talk to.
///
/// `chatToken` is the chat's five-minute context token of a chat context (sent as `X-Pairx-Context`); nil for personal
/// contexts and previews.
public protocol AppsBackend: Sendable {
    /// Gets ready for a request that is about to come (the service's session token), while something else is waited for.
    func prepare() async
    /// A quick artifact from pasted HTML: a new app with its first version.
    func quick(html: String, title: String?, ageRating: String?) async throws -> QuickResult
    /// A new version of one's own quick artifact; its data stays. The service checks it against the released version
    /// (`AppManifest.upgradeProblems`); `title` and `ageRating` as for a new one, so the app keeps its name and «18+».
    func quickVersion(app: String, html: String, title: String?, ageRating: String?) async throws -> QuickResult
    /// The app and the files of the version to run; the owner also sees a version under review.
    func app(_ id: String) async throws -> (info: AppInfo, owner: Bool)
    /// The bytes of a file, checked against its SHA-256.
    func file(_ hash: String) async throws -> Data
    /// The personal context of an app (a link, «Мои приложения»); `start` is the link's `start_param`.
    func open(app: String, start: String?) async throws -> AppOpened
    /// The shared instance of an app in a chat message, by the chat's context token; `start` is the message's start_param.
    func open(contextToken: String, start: String?) async throws -> AppOpened
    /// The author's preview of one version, with data of its own.
    func open(app: String, preview: Int) async throws -> AppOpened
    func snapshot(context: String, chatToken: String?) async throws -> JSONValue
    func changes(context: String, after: Int64, chatToken: String?) async throws -> AppChanges
    /// One write of the bridge; `body` carries `op`, `write_id` and the operation's fields.
    func write(context: String, body: [String: JSONValue], chatToken: String?) async throws -> JSONValue
    /// The instance's match: the one in play or the last ended one, as this person sees it; `.null` — none.
    func match(context: String, chatToken: String?) async throws -> JSONValue
    /// One operation of a match: `body` carries `op` (sit, stand, start, move, leave, again), `op_id` and its fields; the match after it.
    func matchAct(context: String, body: [String: JSONValue], chatToken: String?) async throws -> JSONValue
    /// «Удалить мои данные».
    func eraseMine(context: String, chatToken: String?) async throws
    /// Bridge 1.4 `net.request`: `body` carries `api`, `method`, `path` and
    /// maybe `body`; the service sends it to the API the app declares and answers `{status, body}`.
    func net(context: String, body: [String: JSONValue], chatToken: String?) async throws -> JSONValue
    /// chat.members: the IDs in the app of the chat members with these Pairx accounts (`POST /contexts/{id}/people`, up to
    /// 500); names never go to the service.
    func people(context: String, accounts: [String], chatToken: String?) async throws -> [String: String]
    /// Consent to `storage` and the manifest's permissions; returns everything granted to the app so far.
    /// `version` is the one whose servers the person saw: needed with `network`. `conflict` (409) means the app that opens now
    /// has other servers or another policy: open it again and ask again.
    func grant(app: String, permissions: [String], version: Int?) async throws -> [String]
    func revoke(app: String) async throws
    /// Apps in the chat list: each call answers with the whole list, in order.
    func addToChats(app: String) async throws -> [ChatApp]
    func removeFromChats(app: String) async throws -> [ChatApp]
    func orderChats(_ apps: [String]) async throws -> [ChatApp]
    func declareAge(adult: Bool) async throws
    /// `reason`: spam, abuse, illegal, fraud, age or other.
    func report(app: String, reason: String, comment: String?) async throws
    func me() async throws -> AppsMe
    func ownedApps() async throws -> [OwnedApp]
    /// The newest version of one's own app; nil while it has none.
    func newestVersion(app: String) async throws -> OwnVersion?
    /// Hints of a new `seq` while the app is open, and who is in it; the first are the current ones. The stream ends now
    /// and then (the server closes it every five minutes) and the caller reconnects.
    func live(context: String, chatToken: String?) async throws -> AsyncThrowingStream<AppLive, Error>

    // MARK: The catalog (stage 7)

    /// A page of the catalog: found by `query`, in `category`, from `offset`.
    func catalog(query: String?, category: String?, offset: Int) async throws -> CatalogPage
    /// «В каталог…» on one's own app; returns the number of the version under review.
    func submitToCatalog(app: String, submission: CatalogSubmission) async throws -> Int
    /// «Убрать из каталога»: the app leaves it and a pending submission is taken back.
    func leaveCatalog(app: String) async throws
    /// The official apps of Pairx, whose cards get Pairx's check.
    func officialApps() async throws -> [OfficialApp]

    // MARK: Apps from GitHub and authors' servers

    func github() async throws -> GitHubAccount
    /// GitHub's page for the sign-in window; `choose` opens the choice of repositories.
    func connectGitHub(choose: Bool) async throws -> URL
    /// Ends the pass the same account began (`GitHubPass.reply`).
    func completeGitHub(code: String, state: String) async throws -> GitHubAccount
    /// Apps stay; they cannot be updated until GitHub is connected again.
    func disconnectGitHub() async throws
    /// One's sources, newest first.
    func sources() async throws -> [AppSource]
    /// Takes a repository of the list; a repeat gives the same source back. `terms` accepts the rules for developers.
    func addSource(repository: Int64, branch: String?, folder: String?, terms: Int?) async throws -> AppSource
    /// A version of the last commit: released, or with `release` false a draft for `open(app:preview:)`.
    func publishSource(_ id: String, release: Bool) async throws -> SourcePublish
    /// Disconnects the repository; the app stays.
    func removeSource(_ id: String) async throws
    /// Releases a version of one's own app that is ready: a draft, or an earlier one.
    func release(app: String, version: Int) async throws
    func servers(app: String) async throws -> AuthorServers
    /// Checks the files on the servers now.
    func checkServers(app: String) async throws -> AuthorServers

    // MARK: Operators

    func moderationQueue() async throws -> ModerationQueue
    func moderationApp(_ id: String) async throws -> ModerationApp
    /// A verdict on a review; a refusal of a catalog submission needs `note`, which the author reads.
    func decide(review: Int64, approve: Bool, note: String?) async throws
    func moderate(app: String, action: ModerationAction, reason: String?, version: Int?) async throws
}

public extension AppsBackend {
    /// The demonstration and test stand-ins are always ready.
    func prepare() async {}
    /// A chat instance sent without a start_param.
    func open(contextToken: String) async throws -> AppOpened { try await open(contextToken: contextToken, start: nil) }
}

/// One hint of a context's live stream: its `seq` now, or who is in the app.
public enum AppLive: Equatable, Sendable {
    case seq(Int64)
    /// Their IDs in the app, in the order they came.
    case present([String])
    /// The instance's match changed: its `seq` now.
    case match(Int64)
}

public extension AppsBackend {
    /// Only the real service has the network of apps; the demonstration and test stand-ins do not.
    func net(context: String, body: [String: JSONValue], chatToken: String?) async throws -> JSONValue {
        throw AppsError.unsupported(Strings.Apps.noNetworkInDemo)
    }
}

public extension AppsBackend {
    /// Test stand-ins have no chat list of apps.
    func addToChats(app: String) async throws -> [ChatApp] { throw AppsError.unsupported(Strings.Apps.noNetworkInDemo) }
    func removeFromChats(app: String) async throws -> [ChatApp] { [] }
    func orderChats(_ apps: [String]) async throws -> [ChatApp] { [] }
}

public extension AppsBackend {
    /// Test stand-ins know no versions.
    func newestVersion(app: String) async throws -> OwnVersion? { nil }
}

public extension AppsBackend {
    /// Test stand-ins have no repositories.
    func sources() async throws -> [AppSource] { [] }
    func github() async throws -> GitHubAccount { GitHubAccount(available: false) }
    func connectGitHub(choose: Bool) async throws -> URL { throw AppsError.notFound }
    func completeGitHub(code: String, state: String) async throws -> GitHubAccount { throw AppsError.notFound }
    func disconnectGitHub() async throws { throw AppsError.notFound }
    func addSource(repository: Int64, branch: String?, folder: String?, terms: Int?) async throws -> AppSource { throw AppsError.notFound }
    func publishSource(_ id: String, release: Bool) async throws -> SourcePublish { throw AppsError.notFound }
    func removeSource(_ id: String) async throws { throw AppsError.notFound }
    func release(app: String, version: Int) async throws { throw AppsError.notFound }
    func servers(app: String) async throws -> AuthorServers { throw AppsError.notFound }
    func checkServers(app: String) async throws -> AuthorServers { throw AppsError.notFound }
}
