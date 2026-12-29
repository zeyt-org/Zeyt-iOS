import Foundation

enum FriendsFailure: LocalizedError {
    case invalid, message(String)
    var errorDescription: String? {
        switch self { case .invalid: return Strings.Friends.invalid; case .message(let text): return text }
    }
}

/// Limits for viewer-private personal names and notes: counted in extended
/// grapheme clusters. Only the devices check them: the server keeps the names sealed and cannot.
public enum ContactsLimits {
    public static let customName = 64
    public static let note = 500
    public static let customNameBytes = 512
    /// So that a sealed record (account, name, note) stays within the 4 KiB step of zeyt-content and the server's 5 KiB.
    public static let noteBytes = 3200

    /// Visible character count (Unicode extended grapheme clusters), as Android and the desktop count them.
    public static func visibleCount(_ value: String) -> Int { value.count }

    /// Normalizes a personal name as every app does: NFC + collapsed whitespace. Nil when empty.
    public static func normalizedCustomName(_ value: String) -> String? {
        let collapsed = value.precomposedStringWithCanonicalMapping
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    /// Normalizes a note as every app does: CRLF -> LF, NFC, outer trim. Nil when empty.
    public static func normalizedNote(_ value: String) -> String? {
        let normalized = value
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }

    public static func validCustomName(_ value: String) -> Bool {
        guard let cleaned = normalizedCustomName(value) else { return true }
        return cleaned.count <= customName && cleaned.utf8.count <= customNameBytes
            && !cleaned.unicodeScalars.contains(where: { isControl($0) || isDisallowedFormat($0) })
    }

    public static func validNote(_ value: String) -> Bool {
        guard let cleaned = normalizedNote(value) else { return true }
        return cleaned.count <= note && cleaned.utf8.count <= noteBytes
            && !cleaned.unicodeScalars.contains(where: { (isControl($0) && $0 != "\n") || isDisallowedFormat($0) })
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control
    }

    private static func isDisallowedFormat(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x200B...0x200C, 0x200E...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF: return true
        default: return false
        }
    }
}

public struct PersonNote: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var customName: String?
    public var note: String?
    public var updatedAt: Double?
    public init(id: String, customName: String? = nil, note: String? = nil, updatedAt: Double? = nil) {
        self.id = id; self.customName = customName; self.note = note; self.updatedAt = updatedAt
    }
    enum CodingKeys: String, CodingKey { case id, customName, custom_name, note, updatedAt, updated_at }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        customName = (try? c.decodeIfPresent(String.self, forKey: .customName)) ?? (try? c.decodeIfPresent(String.self, forKey: .custom_name))
        note = try? c.decodeIfPresent(String.self, forKey: .note)
        updatedAt = (try? c.decodeIfPresent(Double.self, forKey: .updatedAt)) ?? (try? c.decodeIfPresent(Double.self, forKey: .updated_at))
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(customName, forKey: .customName)
        try c.encodeIfPresent(note, forKey: .note)
        try c.encodeIfPresent(updatedAt, forKey: .updatedAt)
    }
}

struct ContactLookupPerson: Decodable, Equatable, Identifiable, Sendable {
    let id, name: String
    var publicName: String?
    var username: String?
    var isContact: Bool
    var customName: String?
    var note: String?
    init(id: String, name: String, publicName: String? = nil, username: String? = nil, isContact: Bool = false, customName: String? = nil, note: String? = nil) {
        self.id = id; self.name = name; self.publicName = publicName; self.username = username
        self.isContact = isContact; self.customName = customName; self.note = note
    }
    enum CodingKeys: String, CodingKey { case id, name, publicName, public_name, username, isContact, is_contact, customName, custom_name, note }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        publicName = (try? c.decodeIfPresent(String.self, forKey: .publicName)) ?? (try? c.decodeIfPresent(String.self, forKey: .public_name))
        username = try? c.decodeIfPresent(String.self, forKey: .username)
        isContact = (try? c.decodeIfPresent(Bool.self, forKey: .isContact)) ?? (try? c.decodeIfPresent(Bool.self, forKey: .is_contact)) ?? false
        customName = (try? c.decodeIfPresent(String.self, forKey: .customName)) ?? (try? c.decodeIfPresent(String.self, forKey: .custom_name))
        note = try? c.decodeIfPresent(String.self, forKey: .note)
    }
    static func decode(_ data: Data) throws -> ContactLookupPerson {
        struct Envelope: Decodable { let person: ContactLookupPerson }
        if let wrapped = try? JSONDecoder().decode(Envelope.self, from: data) { return wrapped.person }
        do { return try JSONDecoder().decode(ContactLookupPerson.self, from: data) } catch { throw FriendsFailure.invalid }
    }
}

struct FriendsPerson: Decodable, Equatable, Identifiable { let id, name: String }
struct FriendsFriend: Decodable, Equatable, Identifiable {
    let id, name: String
    var publicName: String? = nil
    var username: String? = nil
    var customName: String? = nil
    var note: String? = nil
    var createdAt: Double? = nil
    var authorized: Bool = false
    init(id: String, name: String, publicName: String? = nil, username: String? = nil, customName: String? = nil, note: String? = nil, createdAt: Double? = nil, authorized: Bool = false) {
        self.id = id; self.name = name; self.publicName = publicName; self.username = username
        self.customName = customName; self.note = note; self.createdAt = createdAt; self.authorized = authorized
    }
    enum CodingKeys: String, CodingKey { case id, name, publicName, public_name, username, customName, custom_name, note, createdAt, created_at, authorized }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        publicName = (try? c.decodeIfPresent(String.self, forKey: .publicName)) ?? (try? c.decodeIfPresent(String.self, forKey: .public_name))
        username = try? c.decodeIfPresent(String.self, forKey: .username)
        customName = (try? c.decodeIfPresent(String.self, forKey: .customName)) ?? (try? c.decodeIfPresent(String.self, forKey: .custom_name))
        note = try? c.decodeIfPresent(String.self, forKey: .note)
        createdAt = (try? c.decodeIfPresent(Double.self, forKey: .createdAt)) ?? (try? c.decodeIfPresent(Double.self, forKey: .created_at))
        authorized = (try? c.decodeIfPresent(Bool.self, forKey: .authorized)) ?? false
    }
}
/// The host sends the contacts list and personal notes it has already validated and stored for the shell.
struct FriendsDocument: Decodable, Equatable {
    let code: String
    /// Optional name people may type instead of the code; `usernameChangeAt` is when it may be changed again.
    var username: String? = nil
    var usernameChangeAt: Double? = nil
    var friends: [FriendsFriend]
    var notes: [PersonNote] = []
    var incoming: [FriendsPerson] = []
    var outgoing: [FriendsPerson] = []
    init(code: String, username: String? = nil, usernameChangeAt: Double? = nil, friends: [FriendsFriend], notes: [PersonNote] = [], incoming: [FriendsPerson] = [], outgoing: [FriendsPerson] = []) {
        self.code = code; self.username = username; self.usernameChangeAt = usernameChangeAt
        self.friends = friends; self.notes = notes; self.incoming = incoming; self.outgoing = outgoing
    }
    enum CodingKeys: String, CodingKey { case code, username, usernameChangeAt, username_change_at, contacts, friends, notes, incoming, outgoing }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        username = try c.decodeIfPresent(String.self, forKey: .username).flatMap { $0.isEmpty ? nil : $0 }
        usernameChangeAt = (try? c.decodeIfPresent(Double.self, forKey: .usernameChangeAt)) ?? (try? c.decodeIfPresent(Double.self, forKey: .username_change_at))
        if let list = try c.decodeIfPresent([FriendsFriend].self, forKey: .contacts) { friends = list }
        else if let list = try c.decodeIfPresent([FriendsFriend].self, forKey: .friends) { friends = list }
        else { throw FriendsFailure.invalid }
        // The server's records are sealed (ChatStore+PersonalNames.swift): only opened ones, which the host puts in, are notes.
        notes = ((try? c.decodeIfPresent([PersonNote].self, forKey: .notes)) ?? nil)?.filter { $0.customName != nil || $0.note != nil } ?? []
        incoming = try c.decodeIfPresent([FriendsPerson].self, forKey: .incoming) ?? []
        outgoing = try c.decodeIfPresent([FriendsPerson].self, forKey: .outgoing) ?? []
    }
    static func decode(_ data: Data) throws -> FriendsDocument {
        do { return try JSONDecoder().decode(FriendsDocument.self, from: data) } catch { throw FriendsFailure.invalid }
    }
    /// The personal names this device opened, laid over the document: the server sends none of them.
    func named(_ opened: [String: PersonNote]) -> FriendsDocument {
        var out = self
        out.notes = opened.values.sorted { $0.id < $1.id }
        out.friends = friends.map { friend in
            let note = opened[friend.id]
            let base = friend.publicName ?? (friend.customName == nil ? friend.name : friend.username.map { "@" + $0 } ?? friend.name)
            return FriendsFriend(id: friend.id, name: note?.customName ?? base, publicName: friend.publicName, username: friend.username,
                                 customName: note?.customName, note: note?.note, createdAt: friend.createdAt)
        }
        return out
    }
}
/// Everything contacts and personal notes may change.
enum FriendsChange: Equatable {
    case add(String, customName: String? = nil, note: String? = nil)
    case addAccount(String, customName: String? = nil, note: String? = nil)
    case remove(String)
    case note(account: String, customName: String?, note: String?)
    case username(String)
    var path: String {
        switch self {
        case .add, .addAccount: return "/account/contacts/add"
        case .remove: return "/account/contacts/remove"
        case .note: return "/account/notes"
        case .username: return "/account/username"
        }
    }
    /// Never a personal name or note: they go sealed, which only the host can do (AppPersonal, ChatStore+PersonalNames.swift).
    var body: [String: Any] {
        switch self {
        case .add(let code, _, _): return ["code": code]
        case .addAccount(let id, _, _): return ["account": id]
        case .remove(let id): return ["id": id]
        case .note(let account, _, _): return ["account": account]
        case .username(let name): return ["username": name]
        }
    }
    /// The personal name and note this change sets, if it sets any.
    var personal: (account: String?, name: String?, note: String?)? {
        switch self {
        case .add(_, let name, let note) where name != nil || note != nil: return (nil, name, note)
        case .addAccount(let id, let name, let note) where name != nil || note != nil: return (id, name, note)
        case .note(let account, let name, let note): return (account, name, note)
        default: return nil
        }
    }
}
enum FriendsCall: Equatable {
    /// `checkUsername`: whether a name is free while it is typed.
    case list, lookup(String), avatar(String), change(FriendsChange), checkUsername(String)
    var path: String {
        var components = URLComponents()
        switch self {
        case .avatar(let account): components.path = "/profile/avatar"; components.queryItems = [URLQueryItem(name: "account", value: account)]
        case .checkUsername(let name): components.path = "/username/check"; components.queryItems = [URLQueryItem(name: "name", value: name)]
        case .lookup: return "/account/contacts/lookup"
        case .list: return "/account/contacts"
        case .change(let value): return value.path
        }
        return components.string!
    }
    var body: [String: Any]? {
        switch self {
        case .lookup(let code): return ["code": code]
        case .change(let value): return value.body
        case .list, .avatar, .checkUsername: return nil
        }
    }
}
enum FriendsSearch {
    /// Keeps the server order: the screen never reorders people on its own. Matches personal name, Zeyt name and @username.
    static func apply(_ friends: [FriendsFriend], _ query: String) -> [FriendsFriend] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return friends }
        let handle = FriendsUsername.normalize(text)
        return friends.filter { friend in
            if friend.name.range(of: text, options: .caseInsensitive, locale: AppLanguage.locale) != nil { return true }
            if let pub = friend.publicName, pub.range(of: text, options: .caseInsensitive, locale: AppLanguage.locale) != nil { return true }
            if !handle.isEmpty, let username = friend.username, username.range(of: handle, options: .caseInsensitive) != nil { return true }
            return false
        }
    }
}
enum FriendsCode {
    /// A person is found by code or by username; the server takes at most 64 characters and reads `@Name ` as `name`.
    static let limit = 64
    static func normalized(_ value: String) -> String? {
        let code = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return FriendsUsername.normalize(code).isEmpty || code.utf16.count > limit ? nil : code
    }
}
/// What the name editor says while a name is typed: nothing for an empty or unchanged field, the
/// rule it breaks at once, «Проверяем…» for a moment, then whether it is free.
enum UsernameCheck: Equatable {
    case idle, checking(String), available(String), taken(String), invalid(String, String), unknown(String)
    /// The name this state is about.
    var name: String? {
        switch self {
        case .idle: return nil
        case .checking(let n), .available(let n), .taken(let n), .invalid(let n, _), .unknown(let n): return n
        }
    }
    var text: String? {
        switch self {
        case .idle: return nil
        case .checking: return Strings.Username.checking
        case .available(let n): return Strings.Username.available(n)
        case .taken: return Strings.Username.taken
        case .invalid(_, let message): return message
        // The server did not answer: saving checks the name anyway.
        case .unknown: return nil
        }
    }
    /// «Сохранить» is offered only for a name known to be free, or one the check could not reach.
    var allowsSaving: Bool { if case .available = self { return true }; if case .unknown = self { return true }; return false }
}

enum FriendsUsername {
    static let reserved: Set<String> = ["help", "info", "null", "official", "root", "security", "staff", "system", "team", "undefined", "user", "username"]
    static let reservedPrefixes = ["admin", "moder", "pairx", "support"]
    /// What a person typed for a username or a contact code: `@Name ` and `name` are the same.
    static func normalize(_ value: String) -> String {
        String(value.trimmingCharacters(in: .whitespacesAndNewlines).drop(while: { $0 == "@" })).lowercased()
    }
    /// Why a username cannot be taken, or nil when its form is fine. The server applies the same rules and knows whether the name is free.
    static func problem(_ value: String) -> String? {
        let name = normalize(value)
        if name.range(of: "^[a-z][a-z0-9_]{3,19}$", options: .regularExpression) == nil || name.hasSuffix("_") || name.contains("__") {
            return Strings.Username.ruleShort
        }
        if name.range(of: "^[0-9a-f]{12}$", options: .regularExpression) != nil || reserved.contains(name) || reservedPrefixes.contains(where: name.hasPrefix) {
            return Strings.Username.unavailable
        }
        return nil
    }
}
