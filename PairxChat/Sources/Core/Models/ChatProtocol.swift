import Foundation

public enum ChatError: Error, Equatable, Sendable {
    /// `{ok:false, code, message, reason}` from the server, or a client-side failure with the same shape (code 0).
    /// `message` is for people, in the app's language; `reason` is the stable key code compares, nil from older servers and the client's own failures.
    case server(code: Int, message: String, reason: String? = nil)
    /// The session bridge or ticket endpoint failed; 401/403/404/503 end the connection for good.
    case ticket(code: Int, message: String)
    case transport(String)
    case cancelled

    /// The `reason` of a failure of the message itself, found on this device: no repeat will do better.
    static let lasting = "cannot_be_sent"
    /// The `reason` of a request that never left the device: there was no connection for it. The server knows nothing of it.
    static let unsent = "never_left"

    public var code: Int {
        switch self {
        case .server(let code, _, _), .ticket(let code, _): return code
        case .transport, .cancelled: return 0
        }
    }
    public var message: String {
        switch self {
        case .server(_, let message, _), .ticket(_, let message), .transport(let message): return message
        case .cancelled: return Strings.Error.cancelled
        }
    }
    /// The server's key for why it refused (`answered_elsewhere`, `file_missing`…); nil when it gave none.
    public var reason: String? {
        if case .server(_, _, let reason) = self { return reason }
        return nil
    }
}

/// One frame from the server, decoded from JSON text.
public enum ServerFrame: Equatable, Sendable {
    /// `resume`: the key the next connection identifies with instead of a ticket.
    /// `mediaHosts`: the hosts of the media storage's links (`encrypted_media`, EncryptedMedia), the only ones the phone fetches from.
    /// `mediaRules`: `media_rules` as JSON (MediaRules).
    case ready(userID: String, features: Set<String>, presenceVisible: Bool?, nameHidden: Bool? = nil, groupPrivacy: String? = nil, resume: String? = nil, messagePrivacy: String? = nil,
               mediaHosts: [String] = [], mediaRules: Data? = nil)
    /// A release: the server asks this client to reconnect after `after` seconds, to the next instance.
    case reconnect(after: Double)
    case changed(ChatChange)
    /// The peer of a personal conversation started or stopped typing; never stored, nothing to refetch.
    case typing(conversation: String, user: String, typing: Bool)
    /// A dialog peer came, left or hid their presence (`seenAt` nil while online or hidden); `activity`: the app they have
    /// open.
    case presence(user: String, online: Bool, seenAt: Double?, activity: AppActivity? = nil)
    /// Who is in the app of a chat's message now, in the order they came; none — nobody.
    case appPresent(conversation: String, message: String, users: [String])
    /// A call of this account rang, was answered, changed or ended.
    case call(CallFrame)
    /// An event of a call's MLS group, to this device (`call_mls`).
    case callMls(CallMlsEvent)
    /// Stories of someone I may see changed: fetch what changed.
    case stories(StoryFrame)
    /// Someone asks to be friends (`friend_request`): their account, chat user and name, as the request shows them.
    case friendRequest(FriendRequestFrame)
    /// A shared folder's event for this person (`drive_shares`, to a client that says it):
    /// `invitation` — an invitation can be accepted now, `request` — someone asks a folder this person manages. Only
    /// the share's id: names come from the storage.
    case driveShares(share: String, kind: String)
    /// «Новый вход»: a new device of this account waits for confirmation; its link id.
    case keyLink(Data)
    /// An MLS group's log moved on (`mls`, to a client that says `mls`); the engine of protected chats listens.
    case mls(group: Data)
    /// Live streaming draft from a bot (`bot_draft`, to a client that says `bot_drafts`).
    case botDraft(BotDraft)
    case closed(code: Int?, message: String?)
    case response(id: Int, ok: Bool, data: Data?, code: Int?, message: String?, reason: String? = nil)
    case unknown
}

/// A new friend request told while the app is open (`friend_request`).
public struct FriendRequestFrame: Equatable, Sendable {
    public let account: String
    public let userID: String?
    public let name: String?
    public init(account: String, userID: String?, name: String?) { self.account = account; self.userID = userID; self.name = name }
}

public enum ChatProtocol {
    public static let maxFrameBytes = 32 * 1024

    public static func decode(_ text: String) throws -> ServerFrame {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)), let value = object as? [String: Any] else {
            throw ChatError.transport(Strings.Error.badChatResponse)
        }
        let string = { (key: String) -> String? in value[key] as? String }
        if let type = string("type") {
            switch type {
            case "ready":
                guard let user = string("user_id") else { throw ChatError.transport(Strings.Error.badChatResponse) }
                let features = (value["features"] as? [Any])?.compactMap { $0 as? String } ?? []
                return .ready(userID: user, features: Set(features), presenceVisible: AppJSON.bool(value["presence_visible"]), nameHidden: AppJSON.bool(value["name_hidden"]),
                              groupPrivacy: string("group_privacy"), resume: string("resume"), messagePrivacy: string("message_privacy"),
                              mediaHosts: (value["media_hosts"] as? [Any])?.compactMap { $0 as? String } ?? [],
                              mediaRules: (value["media_rules"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0, options: .sortedKeys) })
            case "reconnect":
                let after = (value["after_ms"] as? NSNumber)?.doubleValue ?? 0
                return .reconnect(after: min(10, max(0, after / 1000)))
            case "changed":
                // A message that does not decode is simply fetched, like any other change.
                let message = (value["message"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
                    .flatMap { try? JSONDecoder().decode(Message.self, from: $0) }
                return .changed(ChatChange(event: string("event"), conversation_id: string("conversation_id"), message_id: string("message_id"),
                                           reader_id: string("reader_id"), read_id: string("read_id"),
                                           seq: string("seq").flatMap { UInt64($0) }.flatMap { $0 > 0 ? $0 : nil }, message: message,
                                           pts: string("pts").flatMap { Int64($0) }, space_id: string("space_id"), mention: AppJSON.bool(value["mention"]) == true,
                                           thread_id: string("thread_id")))
            case "typing":
                guard let conversation = string("conversation_id"), let user = string("user_id"), let typing = AppJSON.bool(value["typing"]) else { return .unknown }
                return .typing(conversation: conversation, user: user, typing: typing)
            case "presence":
                guard let user = string("user_id"), let online = AppJSON.bool(value["online"]) else { return .unknown }
                return .presence(user: user, online: online, seenAt: (value["seen_at"] as? NSNumber)?.doubleValue, activity: AppActivity.parse(value["activity"]))
            case "app_present":
                guard let conversation = string("conversation_id"), let message = string("message_id"), let users = value["users"] as? [Any] else { return .unknown }
                var ids: [String] = []
                for case let id as String in users where ChatIDs.isDigits(id) && !ids.contains(id) { ids.append(id) }
                return .appPresent(conversation: conversation, message: message, users: ids)
            case "call" where string("event")?.hasPrefix("mls_") == true:
                // An event of a call's MLS group: the `call` frame without its call.
                return CallMlsEvent.parse(value).map { .callMls($0) } ?? .unknown
            case "call":
                guard let event = string("event"), let body = value["call"] as? [String: Any],
                      let data = try? JSONSerialization.data(withJSONObject: body), let call = try? JSONDecoder().decode(CallInfo.self, from: data) else { return .unknown }
                return .call(CallFrame(event: event, call: call, session: string("session"), to: string("to"), from: string("from"), fromName: string("from_name"), reason: string("reason")))
            case "stories":
                guard let event = string("event"), let user = string("user_id") else { return .unknown }
                return .stories(StoryFrame(event: event, userID: user, storyID: string("story_id"),
                                           storyIDs: (value["story_ids"] as? [Any])?.compactMap { $0 as? String } ?? [],
                                           maxID: string("max_id"), viewer: string("viewer"), reaction: string("reaction")))
            case "friend_request":
                guard let account = string("account"), (1...64).contains(account.utf8.count) else { return .unknown }
                let user = string("user_id").flatMap { ChatIDs.isDigits($0) ? $0 : nil }
                let name = string("name").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : String($0.prefix(128)) }
                return .friendRequest(FriendRequestFrame(account: account, userID: user, name: name))
            case "drive_shares":
                guard let share = string("share"), (1...64).contains(share.utf8.count), let kind = string("kind"), ["invitation", "request"].contains(kind) else { return .unknown }
                return .driveShares(share: share, kind: kind)
            case "key_link":
                guard let text = string("link_id"), text.utf8.count == 32, let id = KeysAPI.hex(text) else { return .unknown }
                return .keyLink(id)
            case "mls":
                // Something was written to a group's log: the device reads on from where it stopped.
                guard let group = string("group_id").flatMap({ Data(base64Encoded: $0) }), (1...64).contains(group.count) else { return .unknown }
                return .mls(group: group)
            case "bot_draft":
                guard let data = try? JSONSerialization.data(withJSONObject: value),
                      let draft = try? JSONDecoder().decode(BotDraft.self, from: data),
                      !draft.conversation_id.isEmpty, draft.conversation_id != "0" else { return .unknown }
                return .botDraft(draft)
            case "closed":
                return .closed(code: (value["code"] as? NSNumber)?.intValue, message: string("message"))
            default:
                return .unknown
            }
        }
        if let id = (value["id"] as? NSNumber)?.intValue {
            let ok = value["ok"] as? Bool ?? false
            var data: Data? = nil
            if let payload = value["data"], JSONSerialization.isValidJSONObject(payload) {
                data = try? JSONSerialization.data(withJSONObject: payload)
            } else if value["data"] != nil, let payload = value["data"], !(payload is NSNull) {
                data = try? JSONSerialization.data(withJSONObject: [payload], options: .fragmentsAllowed)
            }
            return .response(id: id, ok: ok, data: data, code: (value["code"] as? NSNumber)?.intValue, message: string("message"), reason: string("reason"))
        }
        return .unknown
    }

    public static func encode(op: String, id: Int, params: [String: Any]) throws -> Data {
        var body = params
        body["op"] = op
        body["id"] = id
        guard JSONSerialization.isValidJSONObject(body) else { throw ChatError.transport(Strings.Error.badRequest) }
        let data = try JSONSerialization.data(withJSONObject: body)
        guard data.count <= maxFrameBytes else { throw ChatError.server(code: 0, message: Strings.Error.messageTooLong, reason: ChatError.lasting) }
        return data
    }

    /// Decodes a response payload; an empty `{}` or missing payload decodes into types with only optional fields.
    public static func decodePayload<T: Decodable>(_ type: T.Type, from data: Data?) throws -> T {
        let decoder = JSONDecoder()
        return try decoder.decode(type, from: data ?? Data("{}".utf8))
    }
}

public struct EmptyPayload: Decodable, Sendable { public init() {} }
