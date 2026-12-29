import CryptoKit
import Foundation
import Security

// Sealed chat pushes on iOS: this device gives the chat a key of its
// own with `register_push`; a message, «Ваш ход», a story or «прочитано» then reaches the Notification Service Extension
// (Notifications) as ciphertext Apple cannot read, and the extension draws it as Android's app does. Self-contained:
// the extension's target compiles this file alone. The twin of ChatPushSeal.kt and the server's push_seal.rs.

public enum ChatPushSeal {
    /// Binds the ciphertext to its purpose, as the server seals it.
    static let aad = Data("pairx-push-v1".utf8)

    /// The data of a sealed push (`{type: "sealed", v: "1", sealed: base64(nonce ‖ ciphertext ‖ tag)}`) opened with `key`, as
    /// strings, as FCM's are. Nil for anything else, another key, another version or a changed push: it is dropped.
    public static func open(_ push: [AnyHashable: Any], key: Data) -> [String: String]? {
        guard push["type"] as? String == "sealed", push["v"] as? String == "1", let text = push["sealed"] as? String,
              let bytes = Data(base64Encoded: text), key.count == 32 else { return nil }
        guard let box = try? AES.GCM.SealedBox(combined: bytes),
              let plain = try? AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad),
              let object = try? JSONSerialization.jsonObject(with: plain) as? [String: Any] else { return nil }
        var out: [String: String] = [:]
        for (name, value) in object {
            if let value = value as? String { out[name] = value } else if let value = value as? NSNumber { out[name] = value.stringValue }
        }
        return out
    }

    /// What a test seals as the server would.
    static func seal(_ data: [String: String], key: Data) -> [String: String]? {
        guard let plain = try? JSONSerialization.data(withJSONObject: data),
              let box = try? AES.GCM.seal(plain, using: SymmetricKey(data: key), authenticating: aad), let combined = box.combined else { return nil }
        return ["type": "sealed", "v": "1", "sealed": combined.base64EncodedString()]
    }
}

/// What the app and its Notification Service Extension share in the App Group: whose notifications these are and whether they
/// show the text.
public enum ChatPushShared {
    public static let group = "group.org.example.zeyt"
    private static let accountKey = "push.account.v1", textKey = "push.text.v1", protectedKey = "push.protected.v1"
    public static var defaults: UserDefaults? { UserDefaults(suiteName: group) }

    /// The chat account signed in on this phone: a push of another account is not shown (it was signed out of here).
    public static func account(_ defaults: UserDefaults? = ChatPushShared.defaults) -> String? { defaults?.string(forKey: accountKey) }
    public static func setAccount(_ account: String?, _ defaults: UserDefaults? = ChatPushShared.defaults) { defaults?.set(account, forKey: accountKey) }
    /// «Показывать текст сообщений»: on unless turned off.
    public static func showsText(_ defaults: UserDefaults? = ChatPushShared.defaults) -> Bool { defaults?.object(forKey: textKey) as? Bool ?? true }
    public static func setShowsText(_ value: Bool, _ defaults: UserDefaults? = ChatPushShared.defaults) { defaults?.set(value, forKey: textKey) }
    /// The chats this device has seen protected (`ProtectedChats`): the server words no notification of theirs.
    public static func protectedChats(_ defaults: UserDefaults? = ChatPushShared.defaults) -> Set<String> { Set(defaults?.stringArray(forKey: protectedKey) ?? []) }
    public static func setProtectedChats(_ ids: Set<String>, _ defaults: UserDefaults? = ChatPushShared.defaults) { defaults?.set(ids.sorted(), forKey: protectedKey) }
}

/// The names I gave people, for the notification extension, which
/// cannot open them itself: sealed with a key of its own derived from this phone's push key, so that the shared container
/// keeps no name in the open. Account → name.
public enum ChatPushNames {
    private static let key = "push.names.v1"
    public static func set(_ names: [String: String], _ defaults: UserDefaults? = ChatPushShared.defaults) {
        guard !names.isEmpty, let push = ChatPushKey.current(create: true), let plain = try? JSONEncoder().encode(names),
              let sealed = try? AES.GCM.seal(plain, using: derived(push)).combined else { defaults?.removeObject(forKey: key); return }
        defaults?.set(sealed, forKey: key)
    }
    public static func get(_ defaults: UserDefaults? = ChatPushShared.defaults) -> [String: String] {
        guard let sealed = defaults?.data(forKey: key), let push = ChatPushKey.current(create: false),
              let box = try? AES.GCM.SealedBox(combined: sealed), let plain = try? AES.GCM.open(box, using: derived(push)),
              let names = try? JSONDecoder().decode([String: String].self, from: plain) else { return [:] }
        return names
    }
    private static func derived(_ push: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: push), info: Data("zeyt-push-names-v1".utf8), outputByteCount: 32)
    }
}

/// This phone's key for sealed chat pushes: 32 random bytes made once, in the Keychain group the app and its extension share,
/// readable after the first unlock (a push comes while the phone is locked) and never leaving this phone.
public enum ChatPushKey {
    /// The Keychain group of App/Pairx.entitlements and Notifications (`$(AppIdentifierPrefix)` is the team's).
    public static var accessGroup: String? {
        guard let prefix = Bundle.main.object(forInfoDictionaryKey: "PairxKeychainPrefix") as? String, !prefix.isEmpty else { return nil }
        return prefix + "org.example.zeyt.shared"
    }
    private static func query() -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Brand.keychain("org.example.zeyt.push"), kSecAttrAccount as String: "seal.v1"]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    /// The key, made the first time it is asked for by the app; the extension only reads it.
    public static func current(create: Bool) -> Data? {
        var read = query(); read[kSecReturnData as String] = true; read[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        if SecItemCopyMatching(read as CFDictionary, &item) == errSecSuccess, let data = item as? Data, data.count == 32 { return data }
        guard create else { return nil }
        var bytes = Data(count: 32)
        guard bytes.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }) == errSecSuccess else { return nil }
        var add = query(); add[kSecValueData as String] = bytes; add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemDelete(query() as CFDictionary)
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess ? bytes : nil
    }
}

/// A sealed chat push as a notification shows it: who and what, the chat it goes
/// with, and what a tap opens. Nil for one that shows nothing: another account's, a read on another phone, or not the chat's.
public struct ChatPushNotice: Equatable, Sendable {
    public var title: String
    public var subtitle: String
    public var body: String
    /// Notifications of one chat go together.
    public var thread: String
    /// The author, for a communication notification: their name and account (their photo is the app's).
    public var sender: String?
    public var senderID: String?
    public var group: String?
    /// What the app reads on a tap: `type: chat`, the chat, the message, the community.
    public var userInfo: [String: String]
    /// «Ответить» and «Прочитано» for a chat's message.
    public var category: String?
    public var silent: Bool

    public static let replyCategory = "chat.message"

    public static func from(_ data: [String: String], account: String?, showsText: Bool, notices: SealedNoticeStore? = nil,
                            protected: Set<String> = [], names: [String: String] = [:]) -> ChatPushNotice? {
        guard let account, data["account"] == account, let chat = data["conversation_id"], chat.allSatisfy(\.isNumber) else { return nil }
        var info = ["type": "chat", "conversation_id": chat]
        if let message = data["message_id"] { info["message_id"] = message }
        if let space = data["space_id"] { info["space_id"] = space }
        // A thread's message, or a comment: a tap opens the thread, which is a notification group of its own.
        let root = data["thread_id"].flatMap { $0.isEmpty || !$0.allSatisfy(\.isNumber) ? nil : $0 }
        if let root { info["thread_id"] = root }
        let place = "chat-" + chat + (root.map { "-" + $0 } ?? "")
        // A protected chat, as this device knows it whatever the server says: a reply from the notification waits in the
        // device's encrypted archive, not in a plain file, and only what was sealed is shown of it.
        let sealed = data["e2ee_group"] != nil || protected.contains(chat)
        if sealed { info["e2ee"] = "1" }
        switch data["type"] {
        case "chat":
            // The name I gave the author, which the server never knows (ChatPushNames).
            let sender = data["sender_account"].flatMap { names[$0] } ?? data["sender_name"] ?? Brand.app
            // A protected chat's message: its words come sealed for this device's keys (SealedNotices.swift); what the
            // server could write is only «Новое сообщение».
            let opened = showsText && data["e2ee_notice"] != nil ? notices.flatMap { SealedNotices.text(data, store: $0) } : nil
            let text = opened ?? (sealed ? Strings.Push.newMessage : data["text"] ?? "")
            // A group's title leads; its author is the subtitle.
            let title = data["title"] ?? sender
            let subtitle = data["title"] != nil && data["service"] != "1" ? sender : ""
            return ChatPushNotice(title: title, subtitle: subtitle, body: showsText ? text : Strings.Push.newMessage, thread: place,
                                  sender: data["service"] == "1" ? nil : sender, senderID: data["sender_account"], group: data["title"],
                                  // Of the community itself (a request to join) there is nothing to answer or to read.
                                  userInfo: info, category: data["space_id"] == chat ? nil : replyCategory, silent: data["silent"] == "1")
        case "app_turn":
            return ChatPushNotice(title: data["title"] ?? Brand.app, subtitle: "", body: sealed ? Strings.Push.newMessage : data["body"] ?? Strings.Push.yourTurn, thread: "chat-" + chat, sender: nil, senderID: nil,
                                  group: nil, userInfo: info, category: nil, silent: false)
        // Someone calls me into the group's video chat: a tap opens the group and its
        // video chat. Shown in a muted group too, as a mention is.
        case "call_invite":
            guard let call = data["call_id"], !call.isEmpty, call.count <= 64 else { return nil }
            info["call_id"] = call
            return ChatPushNotice(title: data["title"] ?? Brand.app, subtitle: "", body: sealed ? Strings.Push.newMessage : data["body"] ?? Strings.Push.newMessage, thread: "chat-" + chat, sender: nil, senderID: nil,
                                  group: nil, userInfo: info, category: nil, silent: false)
        default:
            return nil
        }
    }

    /// A story of someone I follow (`type: story`): their stories open on a tap.
    public static func story(_ data: [String: String], account: String?) -> ChatPushNotice? {
        guard let account, data["account"] == account, data["type"] == "story", let user = data["user_id"] else { return nil }
        return ChatPushNotice(title: data["title"] ?? Brand.app, subtitle: "", body: data["body"] ?? Strings.Push.newStory, thread: "story-" + user, sender: nil, senderID: nil,
                              group: nil, userInfo: ["type": "story", "user_id": user], category: nil, silent: false)
    }

    /// Someone asks to be friends (`type: friend_request`): the friends screen opens on a tap.
    public static func friendRequest(_ data: [String: String], account: String?) -> ChatPushNotice? {
        guard let account, data["account"] == account, data["type"] == "friend_request", let from = data["from"], (1...64).contains(from.utf8.count) else { return nil }
        return ChatPushNotice(title: data["title"] ?? Strings.Push.friendRequestTitle, subtitle: "", body: data["body"] ?? Strings.Push.friendRequest, thread: "friends",
                              sender: nil, senderID: nil, group: nil, userInfo: ["type": "friend_request", "from": from], category: nil, silent: false)
    }

    /// Someone signs in to the account and waits for an approval (`type: sign_in`): a tap opens «Новый вход», where «Одобрить» scans the new device's QR.
    public static func signIn(_ data: [String: String], account: String?) -> ChatPushNotice? {
        guard let account, data["account"] == account, data["type"] == "sign_in", let link = data["link"], link.count == 32,
              link.allSatisfy(\.isHexDigit) else { return nil }
        return ChatPushNotice(title: data["title"] ?? Strings.Push.signInTitle, subtitle: "", body: data["body"] ?? Strings.Push.signIn, thread: "sign-in",
                              sender: nil, senderID: nil, group: nil, userInfo: ["type": "sign_in", "link": link], category: nil, silent: false)
    }

    /// A chat (`type: chat_read`) or one thread of it (`thread_read`) read on another phone: its notifications leave this
    /// one, up to `read_id` when given.
    public static func read(_ data: [String: String], account: String?) -> (chat: String, thread: String?, upTo: String?)? {
        guard let account, data["account"] == account, let chat = data["conversation_id"] else { return nil }
        switch data["type"] {
        case "chat_read": return (chat, nil, data["read_id"])
        case "thread_read":
            guard let thread = data["thread_id"] else { return nil }
            return (chat, thread, data["read_id"])
        default: return nil
        }
    }
}
