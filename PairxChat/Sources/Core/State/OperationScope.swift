import Foundation

/// Captured before an `await`, compared after: a result belonging to an old account,
/// chat, transport or action is dropped instead of applied. Port of src/chat/scopedOperation.ts.
public struct OperationScope: Equatable, Sendable {
    public var account: String
    public var mount: Int
    public var socket: Int
    public var conversation: String?
    public var intent: Int
    public var active: Bool
    public var foreground: Bool
    public init(account: String, mount: Int, socket: Int, conversation: String?, intent: Int, active: Bool, foreground: Bool) {
        self.account = account; self.mount = mount; self.socket = socket; self.conversation = conversation; self.intent = intent; self.active = active; self.foreground = foreground
    }
    /// Native pickers change the app state and can outlive a reconnect; their result is local UI state.
    public func matchesPicker(_ other: OperationScope) -> Bool {
        account == other.account && mount == other.mount && conversation == other.conversation && intent == other.intent
    }
}

/// Rejects responses from an old tab, conversation, socket, or closed page (src/chat/infoController.ts).
public struct InfoRequestScope: Equatable, Sendable {
    public var conversation: String
    public var socket: Int
    public var category: String
    public var open: Bool
    public init(conversation: String, socket: Int, category: String, open: Bool) { self.conversation = conversation; self.socket = socket; self.category = category; self.open = open }
}
public struct InfoRequestToken: Sendable { public let generation: Int; public let scope: InfoRequestScope }
public final class InfoRequestGuard {
    private var generation = 0
    public init() {}
    public func invalidate() { generation += 1 }
    public func begin(_ scope: InfoRequestScope) -> InfoRequestToken { generation += 1; return InfoRequestToken(generation: generation, scope: scope) }
    public func current(_ token: InfoRequestToken, _ scope: InfoRequestScope) -> Bool {
        token.generation == generation && token.scope.socket == scope.socket && token.scope.conversation == scope.conversation && token.scope.category == scope.category && scope.open
    }
}
