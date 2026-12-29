import UIKit

/// Links that open the app: `zeyt.me/join/<code>` through Universal Links or another app.
/// A link that arrives before the signed-in shell is ready waits for it; the chat shows the invite when it can.
@MainActor final class AppLinks {
    static let shared = AppLinks()
    private var pending: String?
    private var handler: ((String) -> Void)?

    /// `pairx://schedule`: the schedule of the mini app Pairx, once the shell is there.
    var openSchedule: (() -> Void)? { didSet { if openSchedule != nil, wantsSchedule { wantsSchedule = false; DispatchQueue.main.async { [weak self] in self?.openSchedule?() } } } }
    private var wantsSchedule = false

    /// `pairx://scan`: Pairx's scanner with the camera on, once the shell is there.
    var openScanner: (() -> Void)? { didSet { if openScanner != nil, wantsScanner { wantsScanner = false; DispatchQueue.main.async { [weak self] in self?.openScanner?() } } } }
    private var wantsScanner = false

    /// `zeyt.me/add/<code>` (the profile's QR code): the friends screen with the code typed in, once the shell is there.
    var openFriend: ((String) -> Void)? { didSet { if let openFriend, let code = wantsFriend { wantsFriend = nil; DispatchQueue.main.async { openFriend(code) } } } }
    private var wantsFriend: String?

    /// `zeyt.me/c/<имя>`: the public community's preview over the chats, once
    /// the shell is there.
    var openCommunity: ((String) -> Void)? { didSet { if let openCommunity, let name = wantsCommunity { wantsCommunity = nil; DispatchQueue.main.async { openCommunity(name) } } } }
    private var wantsCommunity: String?

    /// `zeyt.me/<bot>?start=…` (BotLink): the chats come forward and the bot's chat opens there.
    var openBot: ((BotLink.Target) -> Void)?

    /// Anything not an invite, a community, an app of ours, a friend's code or the schedule is left alone.
    func open(_ url: URL) {
        if url.scheme == "pairx", url.host == "schedule" {
            if let openSchedule { openSchedule() } else { wantsSchedule = true }
            return
        }
        if url.scheme == "pairx", url.host == "scan" {
            if let openScanner { openScanner() } else { wantsScanner = true }
            return
        }
        let url = Self.web(url)
        if let code = FriendLink.parse(url) {
            if let openFriend { openFriend(code) } else { wantsFriend = code }
            return
        }
        if let name = SpaceName.link(url.absoluteString) {
            if let openCommunity { openCommunity(name) } else { wantsCommunity = name }
            return
        }
        if AppLinkPath.appID(url) != nil { AppsRuntime.shared.openLink(url); return }
        if let watchConvID = WatchLink.parse(url) {
            let title = ChatRuntime.shared.session?.store.conversations.first(where: { $0.id == watchConvID })?.name ?? ""
            BrowserRuntime.shared.joinWatchRoomFromLink(conversationID: watchConvID, conversationTitle: title)
            return
        }
        if let set = StickerLink.parse(url) { ChatRuntime.shared.openStickerSet(set); return }
        if let bot = BotLink.parse(url) { openBot?(bot) ?? ChatRuntime.shared.openBotLink(bot); return }
        guard let code = InviteCode.parse(url.absoluteString) else { return }
        if let handler { handler(code) } else { pending = code }
    }
    /// The shell takes links from now on; one that came earlier is handed over once the shell has finished appearing.
    func install(_ handler: @escaping (String) -> Void) {
        self.handler = handler
        guard let code = pending else { return }
        pending = nil
        DispatchQueue.main.async { [weak self] in self?.handler?(code) }
    }
    /// `pairx://join/<code>`, `pairx://c/<имя>`, `pairx://app/<id>` and `pairx://stickers/<set>`: what «Открыть в Zeyt» on a
    /// link's page leads to in a browser that follows no Universal Links (zeyt-site/src/scripts/open.ts). The same address on
    /// the links' host; anything else is returned as it came.
    static func web(_ url: URL) -> URL {
        guard url.scheme?.lowercased() == "pairx", let kind = url.host?.lowercased(), ["join", "c", "app", "stickers", "watch"].contains(kind) else { return url }
        var parts = URLComponents()
        parts.scheme = "https"; parts.host = Brand.links; parts.path = "/" + kind + url.path
        parts.percentEncodedQuery = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery
        return parts.url ?? url
    }
    /// Whether the app itself shows what the address leads to: an invite, a community, an app, a friend's code, a sticker set.
    static func shows(_ url: URL) -> Bool {
        let url = web(url)
        return FriendLink.parse(url) != nil || SpaceName.link(url.absoluteString) != nil || AppLinkPath.appID(url) != nil
            || WatchLink.parse(url) != nil || StickerLink.parse(url) != nil || InviteCode.parse(url.absoluteString) != nil || BotLink.parse(url) != nil
    }
    /// A link tapped inside the app. iOS never hands an app its own Universal Link back — `UIApplication.open` shows it in
    /// the browser — so the app's own links are opened here, web links open in the built-in browser when enabled, and the
    /// rest go to the system.
    static func follow(_ url: URL, origin: BrowserOrigin? = nil) {
        if shows(url) { shared.open(url) }
        else if BrowserAddress.isWebURL(url), BrowserRuntime.shared.shouldOpenInApp { BrowserRuntime.shared.open(url: url, origin: origin) }
        else { UIApplication.shared.open(url) }
    }
    func clearPending() {
        pending = nil
        wantsSchedule = false
        wantsScanner = false
        wantsFriend = nil
        wantsCommunity = nil
    }
    func uninstall() { clearPending(); handler = nil; openSchedule = nil; openScanner = nil; openFriend = nil; openCommunity = nil; openBot = nil }
}

/// The profile's QR code and link: `https://zeyt.me/add/<code>`, the friend code (or a username) others type in the
/// friends screen. The app opens that screen with it; the request is still sent by the person.
enum FriendLink {
    static func url(_ code: String) -> URL? {
        guard let value = FriendsCode.normalized(code), let path = value.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else { return nil }
        return URL(string: "https://\(InviteCode.host)/add/" + path)
    }
    static func parse(_ url: URL) -> String? {
        let scheme = url.scheme?.lowercased(), host = url.host?.lowercased()
        let parts = url.pathComponents.filter { $0 != "/" }
        let code: String
        if scheme == "pairx", host == "add", parts.count == 1 { code = parts[0] }
        else if scheme == "https" || scheme == "http", Brand.isLinkHost(host), parts.count == 2, parts[0] == "add" { code = parts[1] }
        else { return nil }
        return FriendsCode.normalized(code)
    }
}

/// A sticker set's link, `https://zeyt.me/stickers/<set>`: the set's sheet.
enum StickerLink {
    static func parse(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", Brand.isLinkHost(url.host) else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2, parts[0] == "stickers" else { return nil }
        let set = String(parts[1])
        return StickerCatalog.isName(set) ? set : nil
    }
}

/// 1-tap Watch Together invite link inside a chat/group (`https://zeyt.me/watch/<conversation_id>`).
/// Carries only the conversation ID — server enforces chat membership and never exposes the watched URL.
enum WatchLink {
    static func url(conversationID: String) -> URL? {
        guard !conversationID.isEmpty,
              let encoded = conversationID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { return nil }
        return URL(string: "https://\(Brand.links)/watch/\(encoded)")
    }

    static func parse(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", Brand.isLinkHost(url.host) else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2, parts[0] == "watch" else { return nil }
        let convID = String(parts[1])
        guard !convID.isEmpty, convID.count <= 64 else { return nil }
        return convID
    }
}
