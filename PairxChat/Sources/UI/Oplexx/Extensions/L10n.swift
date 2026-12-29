// Adapted from Oplexx Extensions/L10n.swift; upstream provenance: ../../../Upstream/manifest.json
import Foundation

/// The names the adapted chat screens use, now read from the catalog. Only what is used stays;
/// new code writes `Strings.…` directly.
enum L10n {
    enum auth {
        static var signIn: String { Strings.Welcome.signIn }
    }

    enum chat {
        static var cancel: String { Strings.Common.cancel }
        static var deletedMessage: String { Strings.Chat.deletedMessage }
        static var editedShort: String { Strings.Chat.editedShort }
        static func forwardedFrom(_ name: String) -> String { Strings.Chat.forwardedFrom(name) }
        static var more: String { Strings.Chat.more }
        static var collapse: String { Strings.Chat.collapse }
        static var editing: String { Strings.Chat.editing }
        static var messagePlaceholder: String { Strings.Chat.messagePlaceholder }
        static func replyTo(_ name: String) -> String { Strings.Chat.replyTo(name) }
        static var unreadMessages: String { Strings.Chat.unreadMessages }
        static var document: String { Strings.Chat.document }
        static var linkOpen: String { Strings.Chat.linkOpen }
        static var linkCopy: String { Strings.Chat.linkCopy }
        static var linkShare: String { Strings.Chat.linkShare }
        static var fmtFormat: String { Strings.Chat.fmtFormat }
        static var fmtBold: String { Strings.Chat.fmtBold }
        static var fmtItalic: String { Strings.Chat.fmtItalic }
        static var fmtUnderline: String { Strings.Chat.fmtUnderline }
        static var fmtStrikethrough: String { Strings.Chat.fmtStrikethrough }
        static var fmtMonospace: String { Strings.Chat.fmtMonospace }
        static var fmtSpoiler: String { Strings.Chat.fmtSpoiler }
        static var fmtQuote: String { Strings.Chat.fmtQuote }
        static var fmtLink: String { Strings.Chat.fmtLink }
        static var fmtCode: String { Strings.Chat.fmtCode }
        static var fmtLinkTitle: String { Strings.Chat.fmtLinkTitle }
        static var fmtLinkMessage: String { Strings.Chat.fmtLinkMessage }
        static var fmtLinkApply: String { Strings.Common.done }
        static var fmtLinkInvalid: String { Strings.Chat.fmtLinkInvalid }
        static var fmtLinkRemove: String { Strings.Common.delete }
        static var concealedLinkTitle: String { Strings.Chat.concealedLinkTitle }
        static func concealedLinkMessage(_ display: String, _ url: String) -> String { Strings.Chat.concealedLinkMessage(display, url) }
    }

    enum attachment {
        static var photos: String { Strings.Chat.previewPhotos }
        static var file: String { Strings.Chat.previewFile }
    }

    enum date {
        static var now: String { Strings.Date.now }
        static func minutesAgo(_ n: Int) -> String { Strings.Date.minutesAgo(n) }
        static func hoursAgo(_ n: Int) -> String { Strings.Date.hoursAgo(n) }
        static func daysAgo(_ n: Int) -> String { Strings.Date.daysAgo(n) }
        static var today: String { Strings.Date.today }
        static var yesterday: String { Strings.Date.yesterday }
    }

    enum chatPreview {
        static var forwarded: String { Strings.Chat.previewForwarded }
        static var video: String { Strings.Chat.previewVideo }
        static var videoCircle: String { Strings.Chat.previewVideoCircle }
        static var photo: String { Strings.Chat.previewPhoto }
        static var voice: String { Strings.Chat.previewVoice }
        static var file: String { Strings.Chat.previewFile }
        static var gif: String { Strings.Chat.previewGif }
        static var draft: String { Strings.Chat.previewDraft }
    }
}
