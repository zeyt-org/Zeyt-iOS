import Foundation

public struct PushToken: Equatable, Sendable {
    public enum Platform: String, Sendable { case apns, fcm }
    public enum Environment: String, Sendable { case production, sandbox }
    public var platform: Platform
    public var token: String
    public var environment: Environment
    /// This phone's key for sealed pushes (ChatPushKey), base64: the server seals what it tells this token with it.
    public var key: String?
    public init(platform: Platform, token: String, environment: Environment, key: String? = nil) {
        self.platform = platform; self.token = token; self.environment = environment; self.key = key
    }
    public var params: [String: Any] {
        var params: [String: Any] = ["platform": platform.rawValue, "token": token, "environment": environment.rawValue]
        if let key { params["key"] = key }
        return params
    }
}

public enum PushTarget {
    /// Conversation to open from a chat push payload, or nil for anything else (`type: 'chat'`, `conversation_id` digits).
    public static func conversation(in userInfo: [AnyHashable: Any]) -> String? {
        guard userInfo["type"] as? String == "chat" else { return nil }
        let raw = userInfo["conversation_id"]
        let id: String? = (raw as? String) ?? (raw as? NSNumber).map { String($0.int64Value) }
        guard let id, ChatIDs.isDigits(id) else { return nil }
        return id
    }
    /// Whether the server accepts tokens of this platform (`push_apns` / `push_fcm` in `ready.features`).
    public static func enabled(_ features: Set<String>, platform: PushToken.Platform) -> Bool {
        features.contains("push") && features.contains("push_" + platform.rawValue)
    }
}

/// Registration is sent once per token per socket; a failure forgets it so the next connect retries.
public struct PushRegistrar: Equatable, Sendable {
    public var token: PushToken?
    private var registered: (socket: Int, token: String)?
    public init() {}
    public static func == (lhs: PushRegistrar, rhs: PushRegistrar) -> Bool { lhs.token == rhs.token && lhs.registered?.socket == rhs.registered?.socket && lhs.registered?.token == rhs.registered?.token }
    public func due(socket: Int, features: Set<String>) -> PushToken? {
        guard let token, PushTarget.enabled(features, platform: token.platform) else { return nil }
        if let registered, registered.socket == socket, registered.token == token.token { return nil }
        return token
    }
    public mutating func markSent(socket: Int, token: PushToken) { registered = (socket, token.token) }
    public mutating func forget(socket: Int) { if registered?.socket == socket { registered = nil } }
}

/// A File Provider push token of «Файлы»: the system signals the
/// extension's working set when the person's storage changes elsewhere. `bundle` is the app's, `domain` the File
/// Provider domain's identifier, `filesSession` the extension's own session, so that its own changes do not wake it.
public struct FilesPushToken: Equatable, Sendable {
    public var token: String
    public var environment: PushToken.Environment
    public var bundle: String
    public var domain: String
    public var filesSession: String?
    public init(token: String, environment: PushToken.Environment, bundle: String, domain: String, filesSession: String?) {
        self.token = token; self.environment = environment; self.bundle = bundle; self.domain = domain; self.filesSession = filesSession
    }
    public var params: [String: Any] {
        var params: [String: Any] = ["platform": "apns_fileprovider", "token": token, "environment": environment.rawValue,
                                     "bundle": bundle, "domain": domain]
        if let filesSession { params["files_session"] = filesSession }
        return params
    }
    /// Whether the server takes such tokens (`push_apns_fileprovider` in `ready.features`).
    public static func enabled(_ features: Set<String>) -> Bool {
        features.contains("push") && features.contains("push_apns_fileprovider")
    }
}

/// Once per token per socket, as PushRegistrar; a failure forgets it so the next connect retries.
public struct FilesPushRegistrar: Equatable, Sendable {
    public var token: FilesPushToken?
    private var registered: (socket: Int, token: FilesPushToken)?
    public init() {}
    public static func == (lhs: FilesPushRegistrar, rhs: FilesPushRegistrar) -> Bool {
        lhs.token == rhs.token && lhs.registered?.socket == rhs.registered?.socket && lhs.registered?.token == rhs.registered?.token
    }
    public func due(socket: Int, features: Set<String>) -> FilesPushToken? {
        guard let token, FilesPushToken.enabled(features) else { return nil }
        if let registered, registered.socket == socket, registered.token == token { return nil }
        return token
    }
    public mutating func markSent(socket: Int, token: FilesPushToken) { registered = (socket, token) }
    public mutating func forget(socket: Int) { if registered?.socket == socket { registered = nil } }
}
