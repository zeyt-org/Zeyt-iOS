import Foundation

extension ChatStore {
    /// A page of the open history read outside the sync: what was edited or deleted while it was on its way stays so.
    func historyPage(_ params: [String: Any]) async throws -> MessagePage {
        if pagesOut == 0 { amended = [:]; purgedOut = [] }
        pagesOut += 1
        defer { pagesOut -= 1 }
        return current(try await client.request("messages", params, as: MessagePage.self))
    }
    /// The page as it would be read now, for pages gathered over several requests.
    func current(_ page: MessagePage) -> MessagePage {
        guard !amended.isEmpty || !purgedOut.isEmpty else { return page }
        let rows = page.messages.compactMap { row -> Message? in
            if let change = amended[row.id] { return change }
            return purgedOut.contains { row.sender_id == $0.user && row.service == nil && !ChatIDs.before($0.upTo, row.id) } ? nil : row
        }
        return MessagePage(messages: rows, next_cursor: page.next_cursor, newer_cursor: page.newer_cursor)
    }
    /// Keeps what changes meanwhile over a whole run of pages.
    func gathering(_ work: () async throws -> MessagePage) async throws -> MessagePage {
        if pagesOut == 0 { amended = [:]; purgedOut = [] }
        pagesOut += 1
        defer { pagesOut -= 1 }
        return current(try await work())
    }
}

public enum HistoryPaging {
    /// Whether two runs of messages overlap: each is without a hole, so together they have none either. One wholly newer
    /// than the other does not: what lies between them is not known.
    static func touches(_ rows: [Message], _ other: [Message]) -> Bool {
        guard let first = rows.first?.id, let last = rows.last?.id, let from = other.first?.id, let to = other.last?.id else { return false }
        return !ChatIDs.before(last, from) && !ChatIDs.before(to, first)
    }

    /// Adds what `historyThroughMessage` read besides `loaded` to what is shown now. Messages edited or deleted while the
    /// pages were on their way stay so: of `loaded` the page has them as they were when it began.
    public static func add(_ page: MessagePage, besides loaded: [Message], to shown: [Message]) -> [Message] {
        let known = Set(loaded.map(\.id))
        return MessageMerge.merge(page.messages.filter { !known.contains($0.id) }, shown)
    }

    /// Loads every intervening page so a distant search hit is never spliced into recent history with a gap.
    /// `check` throws when the operation is no longer current.
    public static func historyThroughMessage(target: String, loaded: [Message], cursor: String,
                                             fetchPage: (String) async throws -> MessagePage, check: () throws -> Void) async throws -> MessagePage {
        var messages = MessageMerge.merge(loaded)
        var next = cursor
        var visited = Set<String>()
        while !messages.contains(where: { $0.id == target }) {
            try check()
            if next.isEmpty || visited.contains(next) || (messages.first.map { !ChatIDs.before(target, $0.id) } ?? false) {
                throw ChatError.server(code: 0, message: Strings.Store.messageUnavailable)
            }
            visited.insert(next)
            let page = try await fetchPage(next)
            try check()
            messages = MessageMerge.merge(messages, page.messages)
            next = page.next_cursor ?? ""
        }
        try check()
        return MessagePage(messages: messages, next_cursor: next)
    }
}
