import Foundation

/// Presentation-only state of the chat list. It never leaves
/// the device; the server owns archive, unread marks and folders.
struct ChatListUIState: Equatable {
    var archive = false
    /// Viewing the «Запросы» (message requests) sub-list.
    var requests = false
    /// nil shows all chats.
    var folder: String?
    var searchActive = false
    var query = ""
    /// Apps of the catalog the search found, and whether it has more of them.
    var apps: [CatalogApp] = []
    var moreApps = false
    /// The archive hidden with a swipe is pulled out over the chats, until the list scrolls it away again.
    var archiveRevealed = false
    /// Pairx (AppPairx.swift): its row at the top of the chats, and whether the search may find it at all.
    var pairx = false
    var pairxSearch = false
    /// Apps the person added to the chats, in their order.
    var chatApps: [ChatApp] = []
    /// Local browser bookmarks & regular history matching `query` (never private tabs).
    var browserMatches: [BrowserLibraryMatch] = []
}

struct ChatArchiveSummary: Equatable {
    let count: Int
    let unread: Int
    let names: String
    let lastAt: Double?
}

enum ChatListRow: Equatable {
    case requests(ChatArchiveSummary)
    case archive(ChatArchiveSummary)
    /// Saved Messages before its first message exists on the server.
    case savedPlaceholder
    case chat(PairxConversation)
    /// A community: one row for all its channels.
    case community(ChatViewState.Community)
    /// A public community by its name, «Найти «имя»» in the search.
    case findCommunity(String)
    case person(ChatViewState.Person)
    /// Its chat, or nil for a community's channel, which is not in the list.
    case hit(ChatViewState.Hit, PairxConversation?)
    case moreHits
    /// An app of the catalog, and «Все приложения» after the first ones.
    case app(CatalogApp)
    case moreApps
    /// Pairx, the built-in app for a university: at the top of the chats, or found by the search.
    case pairx
    /// A mini app the person added to the chats: one tap opens it.
    case chatApp(ChatApp)
    /// A local browser bookmark or history match found by chat list search.
    case browserMatch(BrowserLibraryMatch)
    /// Search the typed text (or open a typed website) in the built-in browser.
    case browserSearch(String)

    var conversation: PairxConversation? {
        if case .chat(let c) = self { return c }
        return nil
    }

    /// Which row it is, whatever it shows now: what the list's animated updates follow from one state to the next.
    var key: String {
        switch self {
        case .requests: return "requests"
        case .archive: return "archive"
        case .savedPlaceholder: return "saved"
        case .chat(let c): return "chat:" + c.id
        case .community(let c): return "space:" + c.summary.id
        case .findCommunity(let name): return "find:" + name
        case .person(let p): return "person:" + p.id
        case .hit(let h, _): return "hit:" + h.id
        case .moreHits: return "moreHits"
        case .app(let a): return "app:" + a.id
        case .moreApps: return "moreApps"
        case .pairx: return "pairx"
        case .chatApp(let a): return "chatApp:" + a.id
        case .browserMatch(let m): return "browserMatch:" + m.id
        case .browserSearch(let q): return "browser:" + q
        }
    }
}

struct ChatListSection: Equatable {
    let title: String?
    let rows: [ChatListRow]
}

enum ChatListModel {
    static func isUnread(_ c: PairxConversation) -> Bool { !c.is_request && (c.unread > 0 || c.marked_unread == true) }
    static func isUnread(_ c: ChatViewState.Community) -> Bool { c.summary.unread || c.summary.unread_mentions > 0 }

    /// Folder counter: unread chats with sound, per tab; a community counts as one chat.
    static func unreadChats(_ s: ChatViewState, folder: ChatViewState.Folder?) -> Int {
        guard let folder else {
            return s.conversations.filter { !$0.is_request && $0.is_archived != true && $0.is_muted != true && !$0.is_saved && isUnread($0) }.count
                + s.communities.filter { !$0.summary.is_archived && !$0.summary.is_muted && isUnread($0) }.count
        }
        return folderRows(folder, s).filter { row in
            switch row {
            case .chat(let c): return !c.is_request && c.is_muted != true && isUnread(c)
            case .community(let c): return !c.summary.is_muted && isUnread(c)
            default: return false
            }
        }.count
    }

    /// A folder's rows (FolderMembership): the chats added by hand or of its types, communities among them.
    static func folderRows(_ folder: ChatViewState.Folder, _ s: ChatViewState) -> [ChatListRow] {
        let member = folder.membership
        let chats = s.conversations.filter {
            !$0.is_request && member.contains(id: $0.id, kind: $0.folderKind, muted: $0.is_muted == true, unread: isUnread($0), archived: $0.is_archived == true)
        }
        let communities = s.communities.filter {
            member.contains(id: $0.summary.id, kind: .communities, muted: $0.summary.is_muted, unread: isUnread($0), archived: $0.summary.is_archived)
        }
        return merged(chats, communities)
    }

    /// Communities stand among the chats as the chats stand: pinned first, then by the last activity.
    static func merged(_ chats: [PairxConversation], _ communities: [ChatViewState.Community]) -> [ChatListRow] {
        var rows: [ChatListRow] = []
        var rest = communities[...]
        for c in chats {
            while let next = rest.first, before(next.summary, c) { rows.append(.community(next)); rest = rest.dropFirst() }
            rows.append(.chat(c))
        }
        return rows + rest.map { .community($0) }
    }
    private static func before(_ s: SpaceSummary, _ c: PairxConversation) -> Bool {
        let pinned = c.is_pinned == true
        if s.is_pinned != pinned { return s.is_pinned }
        return (s.last_at ?? 0) > (c.last_at ?? 0)
    }

    /// Rows for the current list state. Conversations keep the snapshot order
    /// (pinned, then most recent activity). `archiveHidden`: the archive row was hidden with a swipe and shows only
    /// while pulled out (`ui.archiveRevealed`).
    static func sections(_ s: ChatViewState, _ ui: ChatListUIState, archiveHidden: Bool = false) -> [ChatListSection] {
        let all = s.conversations
        if ui.searchActive { return search(s, ui) }
        if ui.requests {
            return [ChatListSection(title: nil, rows: all.filter(\.is_request).map { .chat($0) })]
        }
        if ui.archive {
            return [ChatListSection(title: nil, rows: merged(all.filter { !$0.is_request && $0.is_archived == true }, s.communities.filter(\.summary.is_archived)))]
        }
        if let id = ui.folder, let folder = s.folders?.first(where: { $0.id == id }) {
            return [ChatListSection(title: nil, rows: folderRows(folder, s))]
        }
        var rows: [ChatListRow] = []
        let pendingRequests = all.filter(\.is_request)
        if !pendingRequests.isEmpty {
            rows.append(.requests(ChatArchiveSummary(
                count: pendingRequests.count,
                unread: pendingRequests.count,
                names: pendingRequests.prefix(3).map(\.name).joined(separator: ", "),
                lastAt: pendingRequests.compactMap(\.last_at).max())))
        }
        let archived = all.filter { !$0.is_request && $0.is_archived == true }
        let archivedCommunities = s.communities.filter(\.summary.is_archived)
        if !(archived.isEmpty && archivedCommunities.isEmpty) && (!archiveHidden || ui.archiveRevealed) {
            let names = merged(archived, archivedCommunities).prefix(3).compactMap { row -> String? in
                switch row { case .chat(let c): return c.name; case .community(let c): return c.summary.title; default: return nil }
            }
            rows.append(.archive(ChatArchiveSummary(
                count: archived.count + archivedCommunities.count,
                unread: archived.filter { isUnread($0) && $0.is_muted != true }.count + archivedCommunities.filter { isUnread($0) && !$0.summary.is_muted }.count,
                names: names.joined(separator: ", "),
                lastAt: (archived.compactMap(\.last_at) + archivedCommunities.compactMap(\.summary.last_at)).max())))
        }
        // Above the chats, as a pinned bot in Telegram: the scanner in one tap.
        if ui.pairx { rows.append(.pairx) }
        rows += ui.chatApps.map { .chatApp($0) }
        rows += merged(all.filter { !$0.is_request && $0.is_archived != true }, s.communities.filter { !$0.summary.is_archived })
        // Saved Messages without any message yet has no time: it goes last, like an empty chat.
        if !all.contains(where: { $0.is_saved }) { rows.append(.savedPlaceholder) }
        return [ChatListSection(title: nil, rows: rows)]
    }

    /// Apps shown among the results; «Все приложения» opens the catalog with the same words.
    static let appsShown = 3

    private static func search(_ s: ChatViewState, _ ui: ChatListUIState) -> [ChatListSection] {
        let all = s.conversations
        let term = ui.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !term.isEmpty else {
            return [ChatListSection(title: nil, rows: merged(all.filter { !$0.is_request && $0.is_archived != true }, s.communities.filter { !$0.summary.is_archived }))]
        }
        var sections: [ChatListSection] = []
        let handle = String(term.drop { $0 == "@" })
        let chats = all.filter {
            $0.name.lowercased().contains(term)
                || ($0.public_name ?? "").lowercased().contains(term)
                || (!handle.isEmpty && ($0.username ?? "").lowercased().contains(handle))
        }
        if !chats.isEmpty { sections.append(ChatListSection(title: Strings.ChatList.sectionChats, rows: chats.map { .chat($0) })) }
        // My communities by name, and a public one by its name (zeyt.me/c/<имя>).
        let communities = s.communities.filter { $0.summary.title.lowercased().contains(term) }
        let typed = ui.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let lookup = SpaceName.parse(typed).flatMap { name in communities.contains { $0.summary.title.caseInsensitiveCompare(typed) == .orderedSame } ? nil : name }
        if !communities.isEmpty || lookup != nil {
            sections.append(ChatListSection(title: Strings.ChatList.sectionCommunities, rows: communities.map { .community($0) } + (lookup.map { [.findCommunity($0)] } ?? [])))
        }
        let known = Set(all.map(\.peer_id))
        let people = (s.listSearch?.people ?? []).filter { !known.contains($0.id) && $0.id != s.selfID }
        // Split: people one already knows, then strangers found by their username.
        let mine = people.filter { !$0.global }, strangers = people.filter(\.global)
        if !mine.isEmpty { sections.append(ChatListSection(title: Strings.ChatList.sectionPeople, rows: mine.map { .person($0) })) }
        if !strangers.isEmpty { sections.append(ChatListSection(title: Strings.ChatList.sectionGlobal, rows: strangers.map { .person($0) })) }
        // Pairx is found by its name and what it does; it stands before the catalog's apps.
        let pairx: [ChatListRow] = ui.pairxSearch && PairxSearch.matches(term) ? [.pairx] : []
        if !ui.apps.isEmpty || !pairx.isEmpty {
            let more = ui.apps.count > appsShown || ui.moreApps
            sections.append(ChatListSection(title: Strings.ChatList.sectionApps, rows: pairx + ui.apps.prefix(appsShown).map { .app($0) } + (more ? [.moreApps] : [])))
        }
        var byID: [String: PairxConversation] = [:]
        for c in all where byID[c.id] == nil { byID[c.id] = c }
        var hits: [ChatListRow] = (s.listSearch?.messages ?? []).compactMap { hit in
            let chat = byID[hit.conversation_id]
            return chat != nil || hit.space_id != nil ? .hit(hit, chat) : nil
        }
        if s.listSearch?.hasMore == true { hits.append(.moreHits) }
        if !hits.isEmpty { sections.append(ChatListSection(title: Strings.ChatList.sectionMessages, rows: hits)) }
        if !typed.isEmpty {
            let browserRows = ui.browserMatches.map { ChatListRow.browserMatch($0) } + [.browserSearch(typed)]
            sections.append(ChatListSection(title: Strings.Browser.title, rows: browserRows))
        }
        return sections
    }
}
