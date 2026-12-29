import Foundation

/// The screen-facing connection. The legacy socket and the shared-core adapter both provide it; synchronisation and
/// durable state are deliberately not part of this boundary.
@MainActor public protocol ChatClientProtocol: SyncSocket, AnyObject {
    var onState: ((ConnectionState, String) -> Void)? { get set }
    var onReady: ((String, Set<String>) -> Void)? { get set }
    var onChanged: ((ChatChange) -> Void)? { get set }
    var onPresence: ((_ user: String, _ online: Bool, _ seenAt: Double?, _ activity: AppActivity?) -> Void)? { get set }
    var onAppPresent: ((_ conversation: String, _ message: String, _ users: [String]) -> Void)? { get set }
    var onTyping: ((_ conversation: String, _ user: String, _ typing: Bool) -> Void)? { get set }
    var onCall: ((CallFrame) -> Void)? { get set }
    /// Events of a call's MLS group to this device (`call_mls`).
    var onCallMls: ((CallMlsEvent) -> Void)? { get set }
    var onStories: ((StoryFrame) -> Void)? { get set }
    var onFriendRequest: ((FriendRequestFrame) -> Void)? { get set }
    var onKeyLink: ((Data) -> Void)? { get set }
    /// An MLS group's log moved on (`mls`): the engine of protected chats reads it.
    var onMls: ((Data) -> Void)? { get set }
    /// Live streaming draft from a bot (`bot_draft`, capability `bot_drafts`).
    var onBotDraft: ((BotDraft) -> Void)? { get set }
    var presenceVisible: Bool? { get }
    var nameHidden: Bool? { get }
    var groupPrivacy: String? { get }
    var messagePrivacy: String? { get }
    var movingSince: Date? { get }
    var isConnected: Bool { get }
    var socketID: Int { get }

    /// The hosts of the media storage's links the server named (`encrypted_media`); none elsewhere.
    var mediaHosts: [String] { get }
    /// `media_rules` of the last `ready` as JSON; nil when the server sets none (MediaAutoload).
    var mediaRules: Data? { get }
    func supports(_ feature: String) -> Bool
    /// What the server offered on its last `ready`, kept through a lost connection: what a screen shows (a profile's
    /// stories) stays put while the chat reconnects. Anything sent still waits for `supports`.
    func offers(_ feature: String) -> Bool
    func setAppActive(_ active: Bool)
    func start()
    func stop()
    func networkChanged(probeTimeout: TimeInterval)
    func routeChanged()
    /// Whether the device has a network at all.
    func setNetwork(available: Bool)
    /// The connection for the sync, whose requests never wait for a reconnect: it begins again by itself.
    var line: SyncSocket { get }
    func request<T: Decodable>(_ op: String, _ params: [String: Any], as type: T.Type) async throws -> T
    /// One the server answers only after waiting for someone else (a bot), with a time of its own: never less than any request's.
    func request<T: Decodable>(_ op: String, _ params: [String: Any], timeout: TimeInterval, as type: T.Type) async throws -> T
}

extension ChatClient: ChatClientProtocol {}

public extension ChatClientProtocol {
    func request<T: Decodable>(_ op: String, _ params: [String: Any], timeout: TimeInterval, as type: T.Type) async throws -> T {
        try await request(op, params, as: type)
    }
    /// A client without MLS calls (test doubles) drops their events.
    var onCallMls: ((CallMlsEvent) -> Void)? { get { nil } set {} }
    var mediaHosts: [String] { [] }
    var mediaRules: Data? { nil }
    /// Clients without end-to-end encryption never hear «Новый вход».
    var onKeyLink: ((Data) -> Void)? { get { nil } set {} }
    /// Clients that do not say `drive_shares` never hear a shared folder's events.
    var onDriveShares: ((_ share: String, _ kind: String) -> Void)? { get { nil } set {} }
    var onMls: ((Data) -> Void)? { get { nil } set {} }
    var onBotDraft: ((BotDraft) -> Void)? { get { nil } set {} }
    func offers(_ feature: String) -> Bool { supports(feature) }
    /// Clients that do not choose the way themselves (the shared core reconnects on its own) need nothing here.
    func routeChanged() {}
    func setNetwork(available: Bool) {}
    var line: SyncSocket { self }
}
