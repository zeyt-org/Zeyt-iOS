import Foundation

/// One's GitHub: the account signed in with and the repositories it let
/// Zeyt read, as of the last pass through GitHub.
public struct GitHubAccount: Codable, Equatable, Sendable {
    public struct Connection: Codable, Equatable, Sendable {
        public var login: String
        public var avatar_url: String?
        public var connected_at: Double
        public init(login: String, avatar_url: String? = nil, connected_at: Double) { self.login = login; self.avatar_url = avatar_url; self.connected_at = connected_at }
    }
    public struct Repository: Codable, Equatable, Hashable, Sendable, Identifiable {
        public var id: Int64
        public var name: String
        public var `private`: Bool
        public var url: String
        public var branch: String
        public var pushed_at: Double?
        /// The source already made from it.
        public var source: String?
        public init(id: Int64, name: String, private: Bool = false, url: String, branch: String = "main", pushed_at: Double? = nil, source: String? = nil) {
            self.id = id; self.name = name; self.private = `private`; self.url = url; self.branch = branch; self.pushed_at = pushed_at; self.source = source
        }
    }
    /// False while the server has no GitHub set up: nothing of it is shown.
    public var available: Bool
    public var connection: Connection?
    public var repositories: [Repository]
    public init(available: Bool, connection: Connection? = nil, repositories: [Repository] = []) {
        self.available = available; self.connection = connection; self.repositories = repositories
    }
}

/// The pass through GitHub: its page opens in the system's sign-in window, which closes on `pairx://github?…`.
public enum GitHubPass {
    public static let scheme = "pairx"
    /// Whether to open this page: GitHub's own over https. The demonstration's address is the callback already.
    public static func opens(_ url: URL) -> Bool { url.scheme?.lowercased() == "https" && url.host?.lowercased() == "github.com" && url.user == nil }
    /// What the window closed with; nil when GitHub reported an error or the address is not the callback.
    public static func reply(_ url: URL) -> (code: String, state: String)? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == "github",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems, !items.contains(where: { $0.name == "error" }),
              let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty,
              let state = items.first(where: { $0.name == "state" })?.value, !state.isEmpty else { return nil }
        return (code, state)
    }
}

/// A repository an app is published from. `branch` nil is the default one, `folder` nil is found by the service; `app`,
/// `commit` and `published_at` are nil until something is published.
public struct AppSource: Codable, Equatable, Hashable, Sendable, Identifiable {
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
    /// The version of the last publication as it stands now, so that the page says it after coming back too.
    public struct Latest: Codable, Equatable, Sendable {
        public var version: Int
        /// `checked`, `review`, `rejected` or `blocked`.
        public var state: String
        /// This very version is the one that opens.
        public var released: Bool
        /// It goes out by itself once an operator approves it.
        public var auto_release: Bool
        /// What it waits for: `signs`, `catalog` or nothing.
        public var review: String?
        /// Why an operator refused it.
        public var note: String?
        public var findings: [AppFinding]
        /// Files left out: hidden ones and types the service does not take (up to 20).
        public var skipped: [String]
        public init(version: Int, state: String = "checked", released: Bool, auto_release: Bool = false, review: String? = nil, note: String? = nil,
                    findings: [AppFinding] = [], skipped: [String] = []) {
            self.version = version; self.state = state; self.released = released; self.auto_release = auto_release
            self.review = review; self.note = note; self.findings = findings; self.skipped = skipped
        }
        /// Ready and not out: the author may release it.
        public var releasable: Bool { !released && state == "checked" && review == nil }
    }
    public var id: String
    public var repository: String
    public var repository_id: Int64
    public var `private`: Bool
    public var url: String
    public var branch: String?
    public var folder: String?
    /// False when Zeyt may not read the repository now: GitHub is disconnected or the access withdrawn.
    public var connected: Bool
    public var app: String?
    public var commit: String?
    public var published_at: Double?
    public var latest: Latest?
    public init(id: String, repository: String, repository_id: Int64, private: Bool = false, url: String, branch: String? = nil, folder: String? = nil,
                connected: Bool = true, app: String? = nil, commit: String? = nil, published_at: Double? = nil, latest: Latest? = nil) {
        self.id = id; self.repository = repository; self.repository_id = repository_id; self.private = `private`; self.url = url; self.branch = branch
        self.folder = folder; self.connected = connected; self.app = app; self.commit = commit; self.published_at = published_at; self.latest = latest
    }
    /// As GitHub shows a commit: its first seven characters.
    public var shortCommit: String? { commit.map { String($0.prefix(7)) } }
}

/// What `POST /sources/{id}/publish` did. `released` false with `review` nil is a draft for the author's preview;
/// `unchanged` means there was no new commit, so the version is the one from before.
public struct SourcePublish: Decodable, Equatable, Sendable {
    public var source: AppSource
    public var app: AppInfo
    public var version: Int
    public var released: Bool
    public var unchanged: Bool
    /// `signs` or `catalog`: an operator looks first.
    public var review: String?
    public var findings: [AppFinding]
    /// Files left out: hidden ones and types the service does not take (up to 20).
    public var skipped: [String]
    public var servers: AuthorServers?
    public init(source: AppSource, app: AppInfo, version: Int, released: Bool, unchanged: Bool = false, review: String? = nil,
                findings: [AppFinding] = [], skipped: [String] = [], servers: AuthorServers? = nil) {
        self.source = source; self.app = app; self.version = version; self.released = released; self.unchanged = unchanged
        self.review = review; self.findings = findings; self.skipped = skipped; self.servers = servers
    }
}

/// The author's own servers an app talks to, as people see them before consenting.
public struct AppNetwork: Codable, Equatable, Sendable {
    /// `https://host[:port]`.
    public var servers: [String]
    public var privacy_policy: String?
    /// An operator cut the app off from its servers.
    public var blocked: Bool
    public init(servers: [String], privacy_policy: String? = nil, blocked: Bool = false) {
        self.servers = servers; self.privacy_policy = privacy_policy; self.blocked = blocked
    }
    /// The servers without `https://`, as a person reads them.
    public var hosts: [String] { servers.map(WebAddress.host) }
    public var policyURL: URL? { privacy_policy.flatMap(WebAddress.https) }
}

/// The same servers for their author: which of them named the app (`confirmed`), which an operator let through
/// (`approved`), and the file each one has to serve.
public struct AuthorServers: Codable, Equatable, Sendable {
    public struct Server: Codable, Equatable, Sendable, Identifiable {
        public var origin: String
        public var confirmed: Bool
        public var approved: Bool
        public var file_url: String
        public var file_content: String
        /// Why the last check did not confirm it.
        public var problem: String?
        public init(origin: String, confirmed: Bool, approved: Bool, file_url: String, file_content: String, problem: String? = nil) {
            self.origin = origin; self.confirmed = confirmed; self.approved = approved; self.file_url = file_url
            self.file_content = file_content; self.problem = problem
        }
        public var id: String { origin }
        public var host: String { WebAddress.host(origin) }
    }
    public var servers: [Server]
    public var privacy_policy: String?
    public var blocked: Bool
    public init(servers: [Server], privacy_policy: String? = nil, blocked: Bool = false) {
        self.servers = servers; self.privacy_policy = privacy_policy; self.blocked = blocked
    }
    public var policyURL: URL? { privacy_policy.flatMap(WebAddress.https) }
    public var allConfirmed: Bool { servers.allSatisfy(\.confirmed) }
}

extension AppInfo {
    /// The app is given the person's name, and its author's servers get it with the rest.
    public var sharesName: Bool { network != nil && version.manifest.permissions.contains("profile.basic") }

    /// The servers to name in a consent question about `permissions`: asked themselves, or already allowed while the name
    /// that will go to them is asked now. Apps of Zeyt and its partners never ask for `network` and may have no policy.
    public func network(askedWith permissions: [String]) -> AppNetwork? {
        guard let network, !network.servers.isEmpty else { return nil }
        return permissions.contains("network") || permissions.contains("profile.basic") && network.policyURL != nil ? network : nil
    }
}

/// Addresses that come from authors: only `https` ones are ever opened.
enum WebAddress {
    static func https(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", url.host?.isEmpty == false, url.user == nil else { return nil }
        return url
    }
    static func host(_ origin: String) -> String { origin.hasPrefix("https://") ? String(origin.dropFirst(8)) : origin }
}
