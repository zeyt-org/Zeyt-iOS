import Foundation

/// Who is typing to me and when I last said that I am typing. Nothing here is stored or sent on its own: time comes from the caller.
public struct TypingState: Equatable, Sendable {
    /// A peer's "typing" is shown this long after the last signal; the sender repeats it more often than that.
    public static let shownFor: TimeInterval = 6, resendAfter: TimeInterval = 4
    /// Conversation → who types there → until when. A personal dialog has one peer; a group, any number.
    private var peers: [String: [String: Date]] = [:]
    private var sentConversation: String?
    private var sentAt = Date.distantPast
    public init() {}

    public mutating func received(conversation: String, user: String = "", typing: Bool, now: Date) {
        var typists = peers[conversation] ?? [:]
        typists[user] = typing ? now.addingTimeInterval(Self.shownFor) : nil
        peers[conversation] = typists.isEmpty ? nil : typists
    }
    /// Conversations where someone is typing right now.
    public func active(now: Date) -> Set<String> { Set(peers.filter { $0.value.values.contains { $0 > now } }.keys) }
    /// Who is typing in the conversation, the one who started first first.
    public func typists(in conversation: String, now: Date) -> [String] {
        (peers[conversation] ?? [:]).filter { $0.value > now }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value < $1.value }.map(\.key)
    }
    /// Drops signals that ran out; true when something visible changed.
    public mutating func expire(now: Date) -> Bool {
        let before = peers.values.reduce(0) { $0 + $1.count }
        peers = peers.compactMapValues { typists in
            let left = typists.filter { $0.value > now }
            return left.isEmpty ? nil : left
        }
        return peers.values.reduce(0) { $0 + $1.count } != before
    }
    public var nextExpiry: Date? { peers.values.flatMap(\.values).min() }
    public mutating func reset() { self = TypingState() }

    /// The composer's text changed. Returns what to tell the peer: true (typing, at most once per `resendAfter`), false (stopped), or nil (nothing).
    public mutating func composing(conversation: String, hasText: Bool, now: Date) -> Bool? {
        if !hasText {
            guard sentConversation == conversation else { return nil }
            sentConversation = nil
            return false
        }
        if sentConversation == conversation, now.timeIntervalSince(sentAt) < Self.resendAfter { return nil }
        sentConversation = conversation; sentAt = now
        return true
    }
    /// The message was sent or the conversation left: the conversation to say "stopped" for, if one was announced and is still fresh.
    public mutating func stopped(now: Date) -> String? {
        defer { sentConversation = nil }
        guard let sentConversation, now.timeIntervalSince(sentAt) < Self.shownFor else { return nil }
        return sentConversation
    }
}
