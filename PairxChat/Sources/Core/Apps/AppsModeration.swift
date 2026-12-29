import Foundation

/// What waits for an operator («Профиль → Приложения → Проверка»), oldest first (the server's code moderation.rs `queue`).
public struct ModerationQueue: Decodable, Equatable, Sendable {
    public struct Review: Decodable, Equatable, Sendable, Identifiable {
        public var id: Int64
        /// `catalog` (a version of an app in or for the catalog) or `signs` (signs of the residual channels).
        public var kind: String
        public var app: ModerationRef
        public var version: Int
        public var submitted_at: Double
        public var overdue: Bool
        public var listing: CatalogListing?
        /// Findings that held the version.
        public var signs: Int
        public var listed: Bool
    }
    public struct Reports: Decodable, Equatable, Sendable, Identifiable {
        public var app: ModerationRef
        public var count: Int
        public var oldest_at: Double
        public var overdue: Bool
        public var reasons: [String]
        public var blocked: Bool
        public var id: String { app.id }
    }
    public var reviews: [Review]
    public var reports: [Reports]
    public var overdue: Int
    public init(reviews: [Review] = [], reports: [Reports] = [], overdue: Int = 0) { self.reviews = reviews; self.reports = reports; self.overdue = overdue }
}

public struct ModerationRef: Decodable, Equatable, Sendable {
    public var id: String
    public var name: String
}

/// What an author asked the catalog for.
public struct CatalogListing: Decodable, Equatable, Sendable {
    public var slug: String?
    public var category: String?
    public var summary: String?
    public var publisher: String?
}

/// One app as an operator sees it (moderation.rs `inspect`).
public struct ModerationApp: Decodable, Equatable, Sendable {
    public struct Owner: Decodable, Equatable, Sendable {
        public var account: String
        public var apps: Int
        public var blocked: Bool
    }
    public struct Version: Decodable, Equatable, Sendable, Identifiable {
        public var number: Int
        public var state: String
        public var hash: String
        public var size: Int
        public var findings: [AppFinding]
        public var released: Bool
        public var approved: Bool
        public var current: Bool
        public var created_at: Double
        public var name: String
        public var description: String
        public var age_rating: String
        public var permissions: [String]
        public var id: Int { number }
    }
    public struct Review: Decodable, Equatable, Sendable, Identifiable {
        public var id: Int64
        public var kind: String
        public var state: String
        public var version: Int
        public var listing: CatalogListing?
        public var submitted_at: Double
        public var decided_at: Double?
        public var note: String?
    }
    public struct Report: Decodable, Equatable, Sendable, Identifiable {
        public var id: Int64
        public var reason: String
        public var comment: String?
        public var created_at: Double
        public var version: Int?
        public var resolved_at: Double?
        public var resolution: String?
    }
    public struct Event: Decodable, Equatable, Sendable {
        public var at: Double
        public var `operator`: String
        public var action: String
        public var version: Int?
        public var target: String?
        public var note: String?
    }
    public var id: String
    public var name: String
    public var origin: String
    public var official: Bool?
    public var link: String
    public var owner: Owner
    public var publisher: String?
    public var listed: Bool
    public var slug: String?
    public var category: String?
    public var summary: String?
    public var age_override: String?
    public var blocked: Bool
    public var blocked_reason: String?
    public var versions: [Version]
    public var reviews: [Review]
    public var reports: [Report]
    public var history: [Event]
    /// The author's own servers of the last version; nil without them.
    public var servers: AuthorServers?

    public var pending: Review? { reviews.first { $0.state == "pending" } }
    public var openReports: [Report] { reports.filter { $0.resolved_at == nil } }
}

/// An operator's action on an app (moderation.rs `act`); the ones marked need a reason.
public enum ModerationAction: String, CaseIterable, Sendable {
    case block, unblock, unlist, ageAdult = "age_adult", ageClear = "age_clear", blockCode = "block_code", blockOwner = "block_owner"
    case unblockOwner = "unblock_owner", resolveReports = "resolve_reports"
    /// Cuts the app off from its author's servers at once, and back.
    case blockServers = "block_servers", unblockServers = "unblock_servers"

    public var needsReason: Bool { [.block, .unlist, .blockCode, .blockOwner, .blockServers].contains(self) }
}
