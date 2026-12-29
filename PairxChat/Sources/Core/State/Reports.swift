import Foundation

/// Reasons the server accepts for a report (`chat_reports.reason`).
public enum ReportReason: String, CaseIterable, Sendable {
    case spam, abuse, illegal, other
    public var title: String {
        switch self {
        case .spam: return Strings.Chat.reportSpam
        case .abuse: return Strings.Chat.reportAbuse
        case .illegal: return Strings.Chat.reportIllegal
        case .other: return Strings.Chat.reportOther
        }
    }
}

/// A report targets one message, the other participant of a personal dialog, a community or channel, or a member of one.
public enum ReportTarget: Equatable, Sendable {
    case message(String)
    case conversation(String)
    case space(String)
    case member(space: String, user: String)
    public var params: [String: Any] {
        switch self {
        case .message(let id): return ["message_id": id]
        case .conversation(let id): return ["conversation_id": id]
        case .space(let id): return ["space_id": id]
        case .member(let space, let user): return ["space_id": space, "user_id": user]
        }
    }
}

public enum Reports {
    public static var sentTitle: String { Strings.Report.sentTitle }
    public static var sentText: String { Strings.Report.sentText }
}
