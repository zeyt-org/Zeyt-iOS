import Foundation

/// Why the reader may only read a community's chat for now.
public enum SectionBar: Equatable, Sendable {
    /// Timed out until then (Unix seconds).
    case timeout(until: Double)
    /// The community's rules are not accepted yet.
    case rules
}

/// Timed out, or before accepting the rules, one reads: no reactions, votes or threads, as no messages. The server refuses the
/// same; here it is said before asking. A reaction of one's own comes off whatever happens.
extension ChatStore {
    /// What holds the reader back in the open chat (or the one given); nil: nothing, or it is no community's chat.
    public func sectionBar(_ conversation: Conversation? = nil) -> SectionBar? {
        guard let chat = conversation ?? selected, chat.isSection else { return nil }
        let space = chat.space_id.flatMap { self.space($0) }, now = Date().timeIntervalSince1970
        if let until = space.map({ $0.timeout(at: now) }) ?? (chat.restricted == true ? chat.restricted_until : nil), until > now { return .timeout(until: until) }
        return space?.mustAcceptRules == true ? .rules : nil
    }
    /// A new reaction may be put; taking one's own off needs no right.
    public func mayReact(_ conversation: Conversation? = nil) -> Bool {
        guard let chat = conversation ?? selected, chat.isSection else { return true }
        return sectionBar(chat) == nil && SpaceRights.has(chat.rights, SpaceRights.react)
    }
    public func mayVote(_ conversation: Conversation? = nil) -> Bool { sectionBar(conversation) == nil }
    /// My own nickname waits for the end of a timeout.
    public func mayEditNickname(_ space: Space) -> Bool { space.timeout(at: Date().timeIntervalSince1970) == nil }

    /// Said where a step is refused.
    static func words(_ bar: SectionBar) -> String {
        switch bar {
        case .timeout(let until): return Strings.Restrict.modsBannedUntil + RestrictionText.term(Date(timeIntervalSince1970: until))
        case .rules: return Strings.Chat.acceptRules
        }
    }
    /// True when the step is held back, and it is said why.
    func heldBack() -> Bool {
        guard let bar = sectionBar() else { return false }
        setError(Self.words(bar))
        return true
    }
}
