import Foundation

/// A page the person may start a Watch Together room with.
public struct WatchStartPage: Equatable, Sendable {
    public let url: URL
    public let title: String
    /// The open tab that shows it: the room takes that tab instead of loading the page again.
    public let tabID: UUID?

    public init(url: URL, title: String = "", tabID: UUID? = nil) {
        self.url = url
        self.title = title
        self.tabID = tabID
    }
}

/// What the start sheet's button would open now.
public enum WatchStartChoice: Equatable, Sendable {
    case nothing
    case page(WatchStartPage)
    /// A search, and no search engine has been chosen yet: asked before anything starts.
    case searchWithoutEngine
    /// A page of this device or of the local network: the others could not open it, and the server refuses it.
    case unsupported

    /// What is typed counts before a picked row: the sheet clears one when the other is used.
    public static func of(text: String, picked: WatchStartPage?, engine: BrowserSearchEngine?) -> WatchStartChoice {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return picked.map(WatchStartChoice.page) ?? .nothing }
        if let direct = BrowserAddress.directURL(from: typed) {
            let url = BrowserAddress.secured(direct)
            return WatchStart.canShare(url) ? .page(WatchStartPage(url: url)) : .unsupported
        }
        guard let engine else { return .searchWithoutEngine }
        return BrowserAddress.resolve(typed, engine: engine).map { .page(WatchStartPage(url: $0)) } ?? .nothing
    }
}

/// What the start sheet offers.
public enum WatchStart {
    private static let localSuffixes = [".local", ".internal", ".home.arpa", ".localdomain", ".lan", ".home", ".corp", ".intranet", ".private", ".localhost"]

    /// The open page, only to be offered. Never a private one.
    public static func current(_ tab: BrowserTab?) -> WatchStartPage? {
        guard let tab = WatchRoomEntry.page(tab, onScreen: true), let url = tab.url, canShare(url) else { return nil }
        return WatchStartPage(url: url, title: tab.displayTitle, tabID: tab.id)
    }

    /// The last visited pages, each once and without the one already offered as open.
    public static func recent(_ history: [BrowserHistoryEntry], without current: WatchStartPage?, limit: Int = 6) -> [WatchStartPage] {
        var seen: Set<String> = current.map { [BrowserAddress.pageKey($0.url)] } ?? []
        var pages: [WatchStartPage] = []
        for entry in history where pages.count < limit {
            guard canShare(entry.url), seen.insert(BrowserAddress.pageKey(entry.url)).inserted else { continue }
            pages.append(WatchStartPage(url: entry.url, title: entry.displayTitle))
        }
        return pages
    }

    /// The server's rules as far as an address alone tells: said in the sheet, before a
    /// room starts, rather than by a closed connection after it. The server still has the last word.
    public static func canShare(_ url: URL) -> Bool {
        guard BrowserAddress.isWebURL(url), url.user == nil, url.password == nil,
              url.absoluteString.utf8.count <= 2_048, let host = url.host?.lowercased() else { return false }
        if host.contains(":") {
            let address = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            return !(address == "::1" || address == "::" || ["fc", "fd", "fe8", "fe9", "fea", "feb"].contains { address.hasPrefix($0) })
        }
        if BrowserAddress.isIPv4(host) {
            let parts = host.split(separator: ".").compactMap { Int($0) }
            switch (parts[0], parts[1]) {
            case (0, _), (10, _), (127, _), (169, 254), (192, 168), (172, 16...31), (100, 64...127): return false
            default: return true
            }
        }
        return host.contains(".") && !localSuffixes.contains { host.hasSuffix($0) }
    }
}

/// What the start sheet shows, by the server's answer about the chat's room.
public enum WatchStartStage: Equatable, Sendable {
    case asking
    /// No room: choose a page and start one.
    case start
    /// A room is running: join it, without a page and without an invite.
    case running
    /// Not known whether there is a room. A page is not shared on a guess: ask again.
    case unreachable

    public static func after(_ answer: WatchRoomAnswer) -> WatchStartStage {
        switch answer {
        case .active: return .running
        case .none: return .start
        case .unknown: return .unreachable
        }
    }
}

/// The one invite of a room started from the sheet: sent when the room has really opened with this person as its host,
/// and forgotten in every other outcome. Kept only until it says `send` or `drop`.
public struct WatchStartInvite: Equatable, Sendable {
    public enum Step: Equatable, Sendable { case wait, send, drop }
    public let conversationID: String

    public init(conversationID: String) { self.conversationID = conversationID }

    public func step(phase: WatchRoomPhase, room: WatchRoomSnapshot?, myUserID: String) -> Step {
        switch phase {
        case .connecting, .reconnecting: return .wait
        // Left, refused, or never reached.
        case .idle, .failed: return .drop
        case .connected:
            // Another host: somebody opened the room a moment earlier, and the chat has their invite.
            guard let room, room.conversationID == conversationID, !myUserID.isEmpty, room.hostID == myUserID,
                  room.participants.contains(where: { $0.userID == myUserID }) else { return .drop }
            return .send
        }
    }
}
