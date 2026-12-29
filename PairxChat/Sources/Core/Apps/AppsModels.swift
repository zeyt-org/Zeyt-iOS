import CryptoKit
import Foundation

/// Any JSON value: the data of apps (stores, snapshots, changes) passes through the client untouched, so it is kept as
/// JSON rather than mapped onto Swift types. Booleans and numbers stay distinct both ways.
public enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([JSONValue].self) { self = .array(value) }
        else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
        else { throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a JSON value.") }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            // Integers are written without a fraction; JSON has no NaN or infinity.
            if let integer = Self.integer(value) { try container.encode(integer) }
            else if value.isFinite { try container.encode(value) }
            else { try container.encodeNil() }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// From `JSONSerialization` or the WebKit bridge: an `NSNumber` that is a CFBoolean becomes `.bool`.
    public init(any value: Any?) {
        guard let value else { self = .null; return }
        switch value {
        case is NSNull: self = .null
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { self = .bool(number.boolValue) }
            else { self = number.doubleValue.isFinite ? .number(number.doubleValue) : .null }
        case let text as String: self = .string(text)
        case let list as [Any]: self = .array(list.map { JSONValue(any: $0) })
        case let map as [String: Any]: self = .object(map.mapValues { JSONValue(any: $0) })
        default: self = .null
        }
    }

    /// For the WebKit bridge and `JSONSerialization`: `NSNull`, `Bool`, `Int` or `Double`, `String`, arrays, dictionaries.
    public var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return value
        case .number(let value): return Self.integer(value).map { Int($0) as Any } ?? value
        case .string(let value): return value
        case .array(let value): return value.map(\.any)
        case .object(let value): return value.mapValues(\.any)
        }
    }

    public static func parse(_ data: Data) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: data) }
    /// Compact JSON; never fails, since every case has a JSON form.
    public func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data("null".utf8) }

    public subscript(key: String) -> JSONValue? {
        if case .object(let value) = self { return value[key] }
        return nil
    }
    public var string: String? { if case .string(let value) = self { return value }; return nil }
    public var double: Double? { if case .number(let value) = self { return value }; return nil }
    public var int: Int? { int64.map { Int($0) } }
    public var int64: Int64? { if case .number(let value) = self { return Self.integer(value) }; return nil }
    public var bool: Bool? { if case .bool(let value) = self { return value }; return nil }
    public var array: [JSONValue]? { if case .array(let value) = self { return value }; return nil }
    public var object: [String: JSONValue]? { if case .object(let value) = self { return value }; return nil }
    public var isNull: Bool { self == .null }

    /// Exact integers only (within ±2^53, where a Double is still exact).
    private static func integer(_ value: Double) -> Int64? {
        guard value.isFinite, value.rounded() == value, abs(value) <= 9_007_199_254_740_992 else { return nil }
        return Int64(value)
    }
}

extension JSONValue: ExpressibleByNilLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral,
                     ExpressibleByStringLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    public init(nilLiteral: ()) { self = .null }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
    public init(floatLiteral value: Double) { self = .number(value) }
    public init(stringLiteral value: String) { self = .string(value) }
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONValue)...) { self = .object(Dictionary(elements, uniquingKeysWith: { $1 })) }
}

/// A file of a version: served by its SHA-256, so it is checked after every download and read from the cache.
public struct AppFile: Codable, Equatable, Sendable {
    public var path: String
    public var hash: String
    public var size: Int
    public var mime: String
    public init(path: String, hash: String, size: Int, mime: String) { self.path = path; self.hash = hash; self.size = size; self.mime = mime }
}

public struct AppColors: Codable, Equatable, Sendable {
    public var light: String
    public var dark: String
    public init(light: String, dark: String) { self.light = light; self.dark = dark }
}

/// A store the manifest declares: `slot`, `log`, `doc` or `counter`; who writes it (`everyone`, `admins`, `author`).
public struct AppStoreSpec: Codable, Equatable, Sendable {
    public var type: String
    public var writers: String?
    public var per_user_limit: Int?
    public init(type: String, writers: String? = nil, per_user_limit: Int? = nil) { self.type = type; self.writers = writers; self.per_user_limit = per_user_limit }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? ""
        writers = (try? container.decodeIfPresent(String.self, forKey: .writers)) ?? nil
        per_user_limit = (try? container.decodeIfPresent(Int.self, forKey: .per_user_limit)) ?? nil
    }
}

/// `pairx.app.json` as the server describes it. Decoded leniently: the server validated it, and a field this client
/// does not know yet, or one it reads differently, must not stop the app from opening.
public struct AppManifest: Codable, Equatable, Sendable {
    public var name: String
    public var description: String
    public var icon: String?
    public var version: String
    public var entry: String
    public var contexts: [String]
    public var permissions: [String]
    public var age_rating: String
    public var background_color: AppColors?
    public var stores: [String: AppStoreSpec]
    /// The bridge the app needs at least; an older Pairx does not open it.
    public var min_bridge: String
    /// The APIs the app reaches through Zeyt's proxy (`network.apis`, bridge 1.4): name → base address. The demonstration
    /// has no server, so such an app opens there as a preview, with its own fixtures (DemoAppsBackend).
    public var networkAPIs: [String: String] = [:]

    /// The bridge this Pairx speaks (the server's code `version`).
    public static let bridgeVersion = "1.5"

    public init(name: String, description: String = "", icon: String? = nil, version: String = "1.0.0", entry: String = "index.html",
                contexts: [String] = ["chat", "personal"], permissions: [String] = [], age_rating: String = "all",
                background_color: AppColors? = nil, stores: [String: AppStoreSpec] = [:], min_bridge: String = "1.0") {
        self.name = name; self.description = description; self.icon = icon; self.version = version; self.entry = entry
        self.contexts = contexts; self.permissions = permissions; self.age_rating = age_rating
        self.background_color = background_color; self.stores = stores; self.min_bridge = min_bridge
    }

    /// Whether this Pairx's bridge is at least the one the app asks for.
    public var bridgeSupported: Bool { Self.bridgeAtLeast(min_bridge) }

    /// `major.minor` against `bridgeVersion`; what is not of that form asks for nothing the bridge lacks.
    public static func bridgeAtLeast(_ wanted: String) -> Bool {
        let parts = wanted.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 2, let major = parts[0], let minor = parts[1] else { return true }
        let have = bridgeVersion.split(separator: ".").compactMap { Int($0) }
        return have[0] > major || (have[0] == major && have[1] >= minor)
    }

    private enum CodingKeys: String, CodingKey {
        case name, description, icon, version, entry, contexts, permissions, age_rating, background_color, stores, min_bridge, network
    }
    private struct Network: Codable, Equatable { var apis: [String: String]? }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func field<T: Decodable>(_ key: CodingKeys) -> T? { (try? container.decodeIfPresent(T.self, forKey: key)) ?? nil }
        name = field(.name) ?? ""
        description = field(.description) ?? ""
        icon = field(.icon)
        version = field(.version) ?? "1.0.0"
        entry = field(.entry) ?? "index.html"
        contexts = field(.contexts) ?? ["chat", "personal"]
        permissions = field(.permissions) ?? []
        age_rating = field(.age_rating) ?? "all"
        background_color = field(.background_color)
        stores = field(.stores) ?? [:]
        min_bridge = field(.min_bridge) ?? "1.0"
        networkAPIs = (field(.network) as Network?)?.apis ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name); try container.encode(description, forKey: .description)
        try container.encodeIfPresent(icon, forKey: .icon); try container.encode(version, forKey: .version)
        try container.encode(entry, forKey: .entry); try container.encode(contexts, forKey: .contexts)
        try container.encode(permissions, forKey: .permissions); try container.encode(age_rating, forKey: .age_rating)
        try container.encodeIfPresent(background_color, forKey: .background_color); try container.encode(stores, forKey: .stores)
        try container.encode(min_bridge, forKey: .min_bridge)
        if !networkAPIs.isEmpty { try container.encode(Network(apis: networkAPIs), forKey: .network) }
    }

    /// The service's rules for a new version against the released one (manifest.rs `check_upgrade`), so the data of
    /// the app's contexts outlives the update: a store may be added, never removed; it keeps its type; `writers` and a
    /// counter's `per_user_limit` may only get stricter. Empty when the version may follow `previous`.
    public func upgradeProblems(from previous: AppManifest) -> [String] {
        var problems: [String] = []
        for (name, old) in previous.stores.sorted(by: { $0.key < $1.key }) {
            guard let new = stores[name] else {
                problems.append(Strings.Apps.storeRemoved(name))
                continue
            }
            if new.type != old.type { problems.append(Strings.Apps.storeType(name)) }
            if AppStoreSpec.strictness(new.writers) < AppStoreSpec.strictness(old.writers) {
                problems.append(Strings.Apps.storeWrite(name))
            }
            let looserLimit: Bool
            switch (old.per_user_limit, new.per_user_limit) {
            case let (old?, new?): looserLimit = new > old
            case (.some, nil): looserLimit = true
            case (nil, _): looserLimit = false
            }
            if new.type == old.type && looserLimit {
                problems.append(Strings.Apps.storeLimit(name))
            }
        }
        return problems
    }
}

extension AppStoreSpec {
    /// `everyone` < `admins` < `author`; a store without `writers` is everyone's.
    static func strictness(_ writers: String?) -> Int {
        switch writers {
        case "admins": return 1
        case "author": return 2
        default: return 0
        }
    }
}

/// One version of an app; `state` is `checked` (may run), `review` or `blocked`.
public struct AppVersionInfo: Codable, Equatable, Sendable {
    public var number: Int
    public var hash: String
    public var state: String
    public var manifest: AppManifest
    public var files: [AppFile]
    public init(number: Int, hash: String, state: String, manifest: AppManifest, files: [AppFile]) {
        self.number = number; self.hash = hash; self.state = state; self.manifest = manifest; self.files = files
    }
}

/// The server's description of an app: what it is and which version to run. `origin` is `quick`, `developer` or `github`.
/// `age_rating` is the one that counts (an operator may make it stricter than the manifest's); `catalog` is there for an
/// app in the catalog.
public struct AppInfo: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var link: String
    public var origin: String
    public var version: AppVersionInfo
    public var age_rating: String?
    public var catalog: AppCatalogInfo?
    /// An official app of Pairx: drawn with Pairx's check instead of «Код пользователя». Only the server says so.
    public var official: Bool?
    /// The author's own servers the app talks to; nil for an app without them.
    public var network: AppNetwork?
    public init(id: String, name: String, link: String, origin: String, version: AppVersionInfo, age_rating: String? = nil, catalog: AppCatalogInfo? = nil,
                official: Bool? = nil, network: AppNetwork? = nil) {
        self.id = id; self.name = name; self.link = link; self.origin = origin; self.version = version; self.age_rating = age_rating; self.catalog = catalog
        self.official = official; self.network = network
    }
    public var isOfficial: Bool { official == true }
    /// «18+» from the manifest or an operator.
    public var adult: Bool { (age_rating ?? version.manifest.age_rating) == "18+" }
}

/// What the catalog adds to an app in it: the short link, category, the author's name and the line about it.
public struct AppCatalogInfo: Codable, Equatable, Sendable {
    public var slug: String?
    public var link: String?
    public var category: String?
    public var publisher: String?
    public var summary: String?
    public init(slug: String? = nil, link: String? = nil, category: String? = nil, publisher: String? = nil, summary: String? = nil) {
        self.slug = slug; self.link = link; self.category = category; self.publisher = publisher; self.summary = summary
    }
}

/// An app of the catalog as a list shows it; `icon` is the hash of its icon file, if it has one.
public struct CatalogApp: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var slug: String?
    public var link: String
    public var name: String
    public var summary: String?
    public var category: String?
    public var category_title: String?
    public var publisher: String?
    public var age_rating: String?
    public var version: Int
    public var icon: String?
    public var official: Bool?
    public init(id: String, slug: String? = nil, link: String, name: String, summary: String? = nil, category: String? = nil, category_title: String? = nil,
                publisher: String? = nil, age_rating: String? = nil, version: Int = 1, icon: String? = nil, official: Bool? = nil) {
        self.id = id; self.slug = slug; self.link = link; self.name = name; self.summary = summary; self.category = category
        self.category_title = category_title; self.publisher = publisher; self.age_rating = age_rating; self.version = version; self.icon = icon
        self.official = official
    }
    public var adult: Bool { age_rating == "18+" }
    public var isOfficial: Bool { official == true }
}

/// An official app of Pairx (`GET /official`): the client keeps the list per account and marks their cards in chats.
public struct OfficialApp: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var slug: String?
    public var link: String
    /// The hash of its icon file, for the apps' screen; an older service sends none.
    public var icon: String?
    public init(id: String, name: String, slug: String?, link: String, icon: String? = nil) { self.id = id; self.name = name; self.slug = slug; self.link = link; self.icon = icon }
}

public struct CatalogCategory: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public init(id: String, title: String) { self.id = id; self.title = title }
}

/// A page of the catalog; `next` is the offset of the following page.
public struct CatalogPage: Codable, Equatable, Sendable {
    public var categories: [CatalogCategory]
    public var apps: [CatalogApp]
    public var next: Int?
    public init(categories: [CatalogCategory], apps: [CatalogApp], next: Int?) { self.categories = categories; self.apps = apps; self.next = next }
}

/// «В каталог…»: the short name (zeyt.me/app/<slug>), the category, the line about the app, the rules accepted.
public struct CatalogSubmission: Equatable, Sendable {
    public var slug: String
    public var category: String
    public var summary: String?
    public var terms: Int?
    public var version: Int?
    public init(slug: String, category: String, summary: String?, terms: Int?, version: Int? = nil) {
        self.slug = slug; self.category = category; self.summary = summary; self.terms = terms; self.version = version
    }
    /// The edition of the rules for developers (catalog.rs `TERMS_VERSION`).
    public static let termsVersion = 1
    /// A short name: 3–20 of `a-z0-9_`, starting with a letter (catalog.rs `is_slug`).
    public static func isSlug(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard (3...20).contains(bytes.count), (97...122).contains(bytes[0]) else { return false }
        return bytes.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
    }
}

/// A result of the automatic checks; `review` holds the version for an operator.
public struct AppFinding: Codable, Equatable, Sendable {
    public var code: String
    public var path: String
    public var detail: String
    public var review: Bool
    public init(code: String, path: String, detail: String, review: Bool) { self.code = code; self.path = path; self.detail = detail; self.review = review }
}

/// A quick artifact made from pasted HTML: released at once unless an operator looks first — `review` is `signs` (a
/// finding asks for it) or `catalog` (every version of an app in the catalog).
public struct QuickResult: Equatable, Sendable {
    public var app: AppInfo
    public var released: Bool
    public var findings: [AppFinding]
    public var review: String?
    public init(app: AppInfo, released: Bool, findings: [AppFinding], review: String? = nil) {
        self.app = app; self.released = released; self.findings = findings; self.review = review
    }
}

/// An opened context. Without consent only `needsConsent` is filled; with it, the launch token and the data.
public struct AppOpened: Equatable, Sendable {
    public var contextID: String
    /// `chat`, `personal` or `preview`.
    public var contextKind: String
    public var app: AppInfo
    public var appUser: String?
    public var launchToken: String?
    public var snapshot: JSONValue?
    public var needsConsent: [String]
    /// The start_param it was opened with: a link's, `links.openApp`'s, or the chat instance's (`pairx.share.toChat`).
    public var start: String?
    public init(contextID: String, contextKind: String, app: AppInfo, appUser: String?, launchToken: String?, snapshot: JSONValue?, needsConsent: [String],
                start: String? = nil) {
        self.contextID = contextID; self.contextKind = contextKind; self.app = app; self.appUser = appUser
        self.launchToken = launchToken; self.snapshot = snapshot; self.needsConsent = needsConsent; self.start = start
    }
}

/// A page of the change feed after some `seq`; `tooLong` means the feed no longer reaches back: take a snapshot.
public struct AppChanges: Equatable, Sendable {
    public var seq: Int64
    public var changes: [JSONValue]
    public var more: Bool
    public var tooLong: Bool
    public init(seq: Int64, changes: [JSONValue], more: Bool, tooLong: Bool) { self.seq = seq; self.changes = changes; self.more = more; self.tooLong = tooLong }
}

/// An app of the developer («Профиль → Для разработчиков»): `released` is the number of the running version.
public struct OwnedApp: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var origin: String
    public var released: Int?
    public var blocked: Bool
    public var catalog: OwnedCatalog?
    public init(id: String, name: String, origin: String, released: Int?, blocked: Bool, catalog: OwnedCatalog? = nil) {
        self.id = id; self.name = name; self.origin = origin; self.released = released; self.blocked = blocked; self.catalog = catalog
    }
}

/// A version of one's own app, released or not: its number and `checked`, `review`, `rejected` or `blocked`.
public struct OwnVersion: Codable, Equatable, Sendable {
    public var number: Int
    public var state: String
    public init(number: Int, state: String) { self.number = number; self.state = state }
}

/// Where one's app stands with the catalog: `state` is `pending`, `listed`, `rejected` (`note` says why), `removed` (an
/// operator took it out, `note` says why) or `withdrawn`; `listed` may be true with a newer version pending or refused.
public struct OwnedCatalog: Codable, Equatable, Sendable {
    public var state: String
    public var listed: Bool
    public var slug: String?
    public var version: Int?
    public var note: String?
    public init(state: String, listed: Bool, slug: String? = nil, version: Int? = nil, note: String? = nil) {
        self.state = state; self.listed = listed; self.slug = slug; self.version = version; self.note = note
    }
}

/// An app the person consented to («Профиль → Приложения»).
/// An app the person consented to («Профиль → Приложения», «Недавние» of the apps' screen): the one opened last first, its
/// icon's hash and whether it is Pairx's own. An older service sends neither, nor `opened_at`.
public struct OpenedApp: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var permissions: [String]
    public var granted_at: Double
    public var icon: String?
    public var official: Bool?
    public var opened_at: Double?
    public init(id: String, name: String, permissions: [String], granted_at: Double, icon: String? = nil, official: Bool? = nil, opened_at: Double? = nil) {
        self.id = id; self.name = name; self.permissions = permissions; self.granted_at = granted_at; self.icon = icon; self.official = official; self.opened_at = opened_at
    }
    /// When it was opened last, the consent's time from an older service.
    public var openedAt: Double { opened_at ?? granted_at }
}

/// An app the person added to their chat list: what its row shows.
public struct ChatApp: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String?
    /// The catalog's line, or the description of the running version.
    public var summary: String?
    public var publisher: String?
    public var official: Bool?
    /// The hash of its icon file (`GET /files/{hash}`).
    public var icon: String?
    public init(id: String, name: String?, summary: String? = nil, publisher: String? = nil, official: Bool? = nil, icon: String? = nil) {
        self.id = id; self.name = name; self.summary = summary; self.publisher = publisher; self.official = official; self.icon = icon
    }
    public var title: String { name ?? Strings.ChatList.app }
    public var isOfficial: Bool { official == true }
}

/// The person's apps and declared age; `adult` is nil until asked. An operator sees «Проверка». `chats`: the apps in their
/// chat list, in their order (an older service sends none).
public struct AppsMe: Equatable, Sendable {
    public var opened: [OpenedApp]
    public var adult: Bool?
    public var isOperator: Bool
    public var chats: [ChatApp]
    public init(opened: [OpenedApp], adult: Bool?, isOperator: Bool = false, chats: [ChatApp] = []) {
        self.opened = opened; self.adult = adult; self.isOperator = isOperator; self.chats = chats
    }
}

/// An error of the apps service, with its machine code that the bridge hands to the app.
public struct AppsError: Error, LocalizedError, Equatable, Sendable {
    public let code: String
    public let message: String
    /// HTTP status; 0 when the request never got an answer.
    public let status: Int
    public init(code: String, message: String, status: Int) { self.code = code; self.message = message; self.status = status }
    public var errorDescription: String? { message }
    /// No answer: the outcome of a write is unknown and may be repeated only with the same `write_id`.
    public var isNetwork: Bool { code == "offline" }
    public var consentRequired: Bool { code == "consent_required" }
    public var ageRequired: Bool { code == "age_required" }
    /// The service reports everything wrong with an upload at once, one problem a line.
    public var problems: [String] {
        message.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    public static var offline: AppsError { AppsError(code: "offline", message: Strings.Apps.offline, status: 0) }
    static var notFound: AppsError { AppsError(code: "not_found", message: Strings.Apps.notFound, status: 404) }
    static var badReply: AppsError { AppsError(code: "internal", message: Strings.Apps.badResponse, status: 502) }
    static func unsupported(_ message: String) -> AppsError { AppsError(code: "unsupported", message: message, status: 400) }
    static func forbidden(_ message: String) -> AppsError { AppsError(code: "forbidden", message: message, status: 403) }
    static func tooLarge(_ message: String) -> AppsError { AppsError(code: "too_large", message: message, status: 413) }
}

/// Content addresses: a file is named by its SHA-256, so a path built from one can never leave its directory.
enum AppsHash {
    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    /// 64 lowercase hex characters.
    static func isHash(_ value: String) -> Bool { value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }
    /// Ids of apps and contexts (22 base62 characters) and similar path segments: nothing that could change the path.
    static func isSegment(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 64 && value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95 }
    }
}

/// What the launch token says of the person: the service signed it, and it came over TLS, so the client reads its payload
/// without checking the signature (that is for servers of mini-apps).
public enum AppLaunchToken {
    /// The name in the token: only with profile.basic, the account's name as the service knows it.
    public static func name(_ token: String?) -> String? {
        let parts = token?.split(separator: ".", omittingEmptySubsequences: false) ?? []
        guard parts.count == 3 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = object["name"] as? String, !name.isEmpty else { return nil }
        return name
    }
}
