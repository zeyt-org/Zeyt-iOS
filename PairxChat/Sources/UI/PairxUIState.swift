import SwiftUI

@MainActor
final class ChatListStore {
    static let shared = ChatListStore()
    private var drafts: [String: String] = [:]
    /// What did not go out, by chat row id; the row says so until it is sent or removed.
    private var unsent: [String: String] = [:]
    func draftText(for id: String) -> String? { drafts[id] }
    func unsentText(for id: String) -> String? { unsent[id] }
    func setUnsent(_ value: [String: String]) { unsent = value }
    /// «печатает…» / «Анна печатает…» by chat row id, while someone types there: the row says it in the accent colour.
    private var typing: [String: String] = [:]
    func typingText(for id: String) -> String? { typing[id] }
    func setTyping(_ value: [String: String]) { typing = value }
    func setDraft(_ text: String, for id: String) { drafts[id] = text.isEmpty ? nil : text }
    func clear() { drafts.removeAll(); unsent.removeAll(); typing.removeAll() }
}

enum AppTheme {
    case light, dark
    var palette: PairxChatPalette { .resolved(dark: self == .dark) }
    var bg: Color { Color(palette.background) }
    var bgSecondary: Color { Color(palette.secondary) }
    var card: Color { Color(palette.surface) }
    var elevated: Color { Color(palette.surface) }
    var fgPrimary: Color { Color(palette.text) }
    var fgSecondary: Color { Color(palette.muted) }
    var fgTertiary: Color { Color(palette.muted) }
    var fgMuted: Color { Color(palette.muted) }
    var accent: Color { Color(palette.accent) }
    var accentOn: Color { Color(palette.background) }
    var border: Color { Color(palette.line) }
    var error: Color { .red }
    var success: Color { Color(palette.good) }
    var bubbleOutgoing: Color { Color(palette.accentSoft) }
    /// Another's bubble: a step above the chat's background, as Messages' grey one (the surface itself was too close to
    /// the background to see the bubble's edge).
    var bubbleIncoming: Color { Color(palette.secondary) }
    /// A group author's name colour, stable per person: the hue of their avatar (UIAvatarView's palette), deeper on the
    /// light theme and lighter on the dark one.
    func senderColor(for id: Int) -> Color {
        let light: [UInt32] = [0xB0482E, 0xAB710D, 0x5146B4, 0x4C8332, 0x108275, 0x285EC2, 0x853F7A]
        let dark: [UInt32] = [0xF39B81, 0xF0C063, 0xAFA6FF, 0x9FD27F, 0x6FD6C8, 0x8DB2FF, 0xE19BD6]
        let rgb = (self == .dark ? dark : light)[UIAvatarView.paletteIndex(forSeed: id)]
        return Color(red: Double(rgb >> 16 & 0xFF) / 255, green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

extension UIColor {
    static var appBackground: UIColor {
        UIColor { traits in PairxChatPalette.resolved(dark: traits.userInterfaceStyle == .dark).background }
    }
}

extension UIColor {
    static var pairxAccent: UIColor { UIColor { PairxChatPalette.resolved(dark: $0.userInterfaceStyle == .dark).accent } }
    /// The fill of main buttons and of my own bubble: the text colour (near-black on the light theme, near-white on the
    /// dark one). What stands on it takes `pairxOnAccentFill`, never a fixed white.
    static var pairxAccentFill: UIColor { UIColor { PairxChatPalette.resolved(dark: $0.userInterfaceStyle == .dark).accent } }
    /// Words and icons on `pairxAccentFill`: the page's own colour, so the pair reads as one inverted block.
    static var pairxOnAccentFill: UIColor { UIColor { PairxChatPalette.resolved(dark: $0.userInterfaceStyle == .dark).background } }
    static var pairxMuted: UIColor { UIColor { PairxChatPalette.resolved(dark: $0.userInterfaceStyle == .dark).muted } }
    static var pairxText: UIColor { UIColor { PairxChatPalette.resolved(dark: $0.userInterfaceStyle == .dark).text } }
    static var pairxSurface: UIColor { UIColor { PairxChatPalette.resolved(dark: $0.userInterfaceStyle == .dark).surface } }
}
