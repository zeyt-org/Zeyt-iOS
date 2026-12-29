import Foundation

enum AppJSON {
    /// JSON booleans only: NSNumber 0/1 is not a boolean.
    static func bool(_ value: Any?) -> Bool? { (value as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? $0.boolValue : nil } }
    static func number(_ value: Any?) -> Double? { (value as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() || !$0.doubleValue.isFinite ? nil : $0.doubleValue } }
    static func int(_ value: Any?) -> Int? { number(value).flatMap { $0 == $0.rounded() && abs($0) < 1e15 ? Int($0) : nil } }
    static func object(_ data: Data) throws -> [String: Any] {
        guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ApiError(message: Strings.Apps.badResponse, status: 502) }
        return value
    }
    static func rows(_ value: Any?) throws -> [[String: Any]] {
        guard let list = value as? [Any], let rows = list as? [[String: Any]], rows.count == list.count else { throw ApiError(message: Strings.Apps.badResponse, status: 502) }
        return rows
    }
    static func text(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let number = number(value) { return number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number) }
        return ""
    }
}
struct AppFriend: Equatable, Sendable {
    let id, name: String
    var publicName: String? = nil
    var username: String? = nil
    var customName: String? = nil
    var note: String? = nil
    var createdAt: Double? = nil
    var authorized: Bool = false
}
/// The profile's own preferences on this device. The study tab's (tabs, reminders, who marks together) went with the study
/// screens; their keys in old saved data are ignored.
struct AppPreferences: Equatable, Sendable {
    var haptics = true
    var group = ""
    static func read(_ raw: Any?) -> AppPreferences {
        let input = raw as? [String: Any] ?? [:]
        return AppPreferences(haptics: AppJSON.bool(input["haptics"]) ?? true,
                              group: String(decoding: Array((input["group"] as? String ?? "").utf16.prefix(40)), as: UTF16.self))
    }
    var json: [String: Any] { ["haptics": haptics, "group": group] }
}
struct AppPerson: Equatable, Sendable { let id, name: String }
struct AppFriendsData: Equatable, Sendable {
    var code = ""
    var username: String?
    var usernameChangeAt: Double?
    let allowMarking: Bool
    let friends: [AppFriend]
    /// Opened personal names, for the document the contacts screen reads (demonstration); the server's are `sealedNotes`.
    var notes: [PersonNote] = []
    /// The records the server keeps sealed.
    var sealedNotes: [SealedNoteRow] = []
    /// Whom `contacts/add` just added.
    var added: String?
    var incoming: [AppPerson] = [], outgoing: [AppPerson] = []
    /// Decodes `/account/contacts` (and legacy `/friends` payloads).
    static func decode(_ data: Data) throws -> AppFriendsData {
        let value = try AppJSON.object(data)
        let people = { (raw: Any?) throws -> [AppPerson] in
            guard let raw else { return [] }
            return try AppJSON.rows(raw).map { AppPerson(id: AppJSON.text($0["id"]), name: AppJSON.text($0["name"])) }
        }
        let contactRows = try AppJSON.rows(value["contacts"] ?? value["friends"])
        let contacts = contactRows.map { row in
            AppFriend(
                id: AppJSON.text(row["id"]),
                name: AppJSON.text(row["name"]),
                publicName: (row["public_name"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                username: (row["username"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                createdAt: AppJSON.number(row["created_at"]),
                authorized: AppJSON.bool(row["authorized"]) == true
            )
        }
        return AppFriendsData(
            code: value["code"] as? String ?? "",
            username: (value["username"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            usernameChangeAt: AppJSON.number(value["username_change_at"]),
            allowMarking: AppJSON.bool(value["allow_marking"]) == true,
            friends: contacts,
            sealedNotes: SealedNoteRow.rows(value["notes"]),
            added: (value["added_id"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            incoming: try people(value["incoming"]),
            outgoing: try people(value["outgoing"])
        )
    }
    /// The document the contacts screen reads.
    var document: Data {
        let contactRows: [[String: Any]] = friends.map { item in
            var row: [String: Any] = ["id": item.id, "name": item.name, "authorized": item.authorized]
            if let pub = item.publicName { row["publicName"] = pub }
            if let user = item.username { row["username"] = user }
            if let custom = item.customName { row["customName"] = custom }
            if let note = item.note { row["note"] = note }
            if let at = item.createdAt { row["createdAt"] = at }
            return row
        }
        let noteRows: [[String: Any]] = notes.map { item in
            var row: [String: Any] = ["id": item.id]
            if let custom = item.customName { row["customName"] = custom }
            if let note = item.note { row["note"] = note }
            if let at = item.updatedAt { row["updatedAt"] = at }
            return row
        }
        let body: [String: Any] = [
            "code": code,
            "username": username ?? NSNull(),
            "usernameChangeAt": usernameChangeAt ?? NSNull(),
            "contacts": contactRows,
            "notes": noteRows,
            "incoming": [[String: Any]](),
            "outgoing": [[String: Any]](),
        ]
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }
}
/// Conversation to open from a chat push payload, or nil for anything else (chatPushTarget).
enum AppPushTarget {
    static func conversation(_ data: [AnyHashable: Any]) -> String? {
        guard data["type"] as? String == "chat", let id = data["conversation_id"] as? String, (1...19).contains(id.utf8.count), id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return id
    }
    /// The message a chat push opens at: the app's card of a «Ваш ход» push. A message's push names its message too: the caller leaves it out (AppNotifications). Nil for anything else.
    static func turn(_ data: [AnyHashable: Any]) -> String? {
        guard conversation(data) != nil, let id = data["message_id"] as? String, ChatIDs.isSnowflake(id) else { return nil }
        return id
    }
    /// The video chat an invitation into it opens, or nil for any other push.
    static func videoChat(_ data: [AnyHashable: Any]) -> String? {
        guard conversation(data) != nil, let id = data["call_id"] as? String, !id.isEmpty, id.count <= 64 else { return nil }
        return id
    }
    /// The community of a chat push from one of its channels, or nil for any other chat.
    static func space(_ data: [AnyHashable: Any]) -> String? {
        guard conversation(data) != nil, let id = data["space_id"] as? String, ChatIDs.isDigits(id) else { return nil }
        return id
    }
    /// The root of the thread, or of the post's comments, whose message a channel's push tells of; nil for the channel's own.
    static func thread(_ data: [AnyHashable: Any]) -> String? {
        guard space(data) != nil, let id = data["thread_id"] as? String, ChatIDs.isDigits(id) else { return nil }
        return id
    }
    /// A push of the community itself (a request to join waits): its page opens. Nil for one of its channels.
    static func community(_ data: [AnyHashable: Any]) -> String? { space(data).flatMap { $0 == conversation(data) ? $0 : nil } }
    /// Whether a notification goes with what was read: a chat («chat»), a thread over it («chat/root»), or both and all («chat/*»).
    static func isRead(_ data: [AnyHashable: Any], _ read: Set<String>) -> Bool {
        guard let chat = conversation(data) else { return false }
        return read.contains(chat + "/*") || read.contains(thread(data).map { chat + "/" + $0 } ?? chat)
    }
    /// A friend request's push: it opens the friends screen.
    static func friendRequest(_ data: [AnyHashable: Any]) -> Bool { data["type"] as? String == "friend_request" }
    /// The link of a sign-in waiting for an approval.
    static func signIn(_ data: [AnyHashable: Any]) -> Data? {
        guard data["type"] as? String == "sign_in", let link = data["link"] as? String, link.count == 32 else { return nil }
        var bytes = [UInt8]()
        var index = link.startIndex
        while index < link.endIndex {
            let next = link.index(index, offsetBy: 2)
            guard let byte = UInt8(link[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes)
    }
    /// The author whose stories a story push opens, or nil for anything else.
    static func story(_ data: [AnyHashable: Any]) -> String? {
        guard data["type"] as? String == "story", let id = data["user_id"] as? String, (1...19).contains(id.utf8.count), id.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return id
    }
}
