import Foundation

/// The kind mark a preview line starts with: «🧩 Очередь», «📊 Когда?», «📖 История», «📞 Звонок». The server and
/// older clients still write these, so the mark stays in the data; the screens draw an icon in its place
/// (`UI/PreviewMarkIcons.swift`), and a line that can only hold text gets a word instead of the emoji.
public enum PreviewMark: String, CaseIterable, Sendable {
    case app = "🧩", poll = "📊", story = "📖", call = "📞"

    /// The mark and the text after it, or nil when the line has no mark.
    public static func split(_ text: String) -> (mark: PreviewMark, rest: String)? {
        for mark in allCases where text.hasPrefix(mark.rawValue) {
            let rest = text.dropFirst(mark.rawValue.count).drop { $0 == " " || $0 == "\u{FE0F}" }
            return (mark, String(rest))
        }
        return nil
    }

    /// The line in words: «Приложение «Очередь»», «Опрос: Когда?». A story or a call already names itself.
    public static func plain(_ text: String) -> String {
        guard let (mark, rest) = split(text) else { return text }
        switch mark {
        case .app: return rest.isEmpty ? Strings.ChatList.app : Strings.Preview.appNamed(rest)
        case .poll: return rest.isEmpty ? Strings.Attach.poll : Strings.Preview.pollNamed(rest)
        case .story: return rest.isEmpty ? Strings.StoryCard.story : rest
        case .call: return rest.isEmpty ? Strings.Chat.call : rest
        }
    }

    /// The SF Symbol drawn in place of the mark.
    public var symbol: String {
        switch self {
        // The owner's apps mark (UI/PairxGlyph.swift), as the «Приложения» row and the attachment menu draw it.
        case .app: return "pairx.apps"
        case .poll: return "chart.bar.xaxis"
        case .story: return "play.circle"
        case .call: return "phone"
        }
    }
}
