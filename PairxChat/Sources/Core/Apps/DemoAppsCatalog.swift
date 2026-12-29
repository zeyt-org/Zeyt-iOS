import Foundation

/// The apps of the demonstration (App Review opens them without a server): Pairx's own apps, as they are made. The first
/// ones, a queue and a quiz that only showed the bridge, went by design: what comes here is a
/// real app — the official ones of the repository, with all their files (`official`, DemoOfficialApps), and one-page apps
/// (`entries`). Apps made from pasted code during the demonstration are remembered by name, so that its chat sends them.
public enum DemoAppsCatalog {
    /// One page; with a `slug` it is in the catalog as Pairx's own, with its `summary` and `category`.
    public struct Entry: Sendable {
        public let id: String
        public let name: String
        public let description: String
        public let html: String
        public let stores: [String: String]
        public let slug: String?
        public let summary: String?
        public let category: String
        public init(id: String, name: String, description: String, html: String, stores: [String: String], slug: String? = nil,
                    summary: String? = nil, category: String = "other") {
            self.id = id; self.name = name; self.description = description; self.html = html; self.stores = stores
            self.slug = slug; self.summary = summary; self.category = category
        }
    }

    public static let entries: [Entry] = []

    /// Pairx's official apps as this build bundled them from the server's code.
    public static var official: [DemoOfficialApps.Package] { DemoOfficialApps.packages }

    public static func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }
    public static func name(for id: String) -> String? {
        entry(id)?.name ?? official.first { $0.id == id }?.manifest.name ?? made.name(for: id)
    }

    /// Apps made from pasted code during the demonstration: the demo chat accepts them like the catalog's.
    public static func remember(id: String, name: String) { made.remember(id: id, name: name) }

    private static let made = Made()
    private final class Made: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String: String] = [:]
        func remember(id: String, name: String) { lock.lock(); names[id] = name; lock.unlock() }
        func name(for id: String) -> String? { lock.lock(); defer { lock.unlock() }; return names[id] }
    }
}
