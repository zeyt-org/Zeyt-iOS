import Foundation

/// One personal call of the calls tab: a record of the reader's personal chats.
public struct CallHistoryItem: Codable, Equatable, Sendable, Identifiable {
    /// The record's message in the chat.
    public var message_id: String
    public var conversation_id: String
    public var peer_id: String
    /// The other person, by the name the reader may see.
    public var peer_name: String
    public var peer_public_name: String?
    public var peer_account_id: String?
    /// The reader called.
    public var outgoing: Bool
    public var call: CallRecord
    /// Seconds since 1970.
    public var created_at: Double
    /// The record is of a call people were added to: the row is that call, named by its people.
    public var party: CallParty?

    public init(message_id: String, conversation_id: String, peer_id: String, peer_name: String, peer_public_name: String? = nil, peer_account_id: String? = nil, outgoing: Bool,
                call: CallRecord, created_at: Double, party: CallParty? = nil) {
        self.message_id = message_id; self.conversation_id = conversation_id; self.peer_id = peer_id; self.peer_name = peer_name
        self.peer_public_name = peer_public_name; self.peer_account_id = peer_account_id; self.outgoing = outgoing; self.call = call; self.created_at = created_at; self.party = party
    }
    public var id: String { message_id }
    /// Every message this row stands for: its own, and my other records of the same call.
    public var messages: [String] { [message_id] + (party?.records ?? []) }
    public var missed: Bool { call.missed(outgoing: outgoing) }
}

/// `call_history`: a page, newest first.
public struct CallHistoryPage: Codable, Equatable, Sendable {
    public var calls: [CallHistoryItem]
    public var next_cursor: String?
    public init(calls: [CallHistoryItem], next_cursor: String? = nil) { self.calls = calls; self.next_cursor = next_cursor }
}

/// A row of the calls tab: calls in a row with one person, newest first.
public struct CallHistoryRow: Equatable, Sendable, Identifiable {
    public var items: [CallHistoryItem]
    public init(items: [CallHistoryItem]) { self.items = items }
    public var id: String { items[0].message_id }
    public var newest: CallHistoryItem { items[0] }
}

/// As Signal folds its calls list: one row for calls with the same person in the same direction, all missed or none,
/// each within four hours of the row's newest.
public enum CallHistoryFold {
    public static let window: TimeInterval = 4 * 3600
    /// A row never grows past this, however many calls there were.
    public static let limit = 50

    public static func rows(_ items: [CallHistoryItem]) -> [CallHistoryRow] {
        var rows: [CallHistoryRow] = []
        // A call people were added to is listed once, however many records of it the pages brought.
        var parties: [String: (row: Int, item: Int)] = [:]
        for item in items {
            if let party = item.party?.call_id {
                // A record of the same call from a later page: not a row of its own, but deleted with the row.
                if let known = parties[party] {
                    var kept = rows[known.row].items[known.item]
                    let more = item.messages.filter { !kept.messages.contains($0) }
                    let records = (kept.party?.records ?? []) + more
                    kept.party?.records = records
                    rows[known.row].items[known.item] = kept
                    continue
                }
                parties[party] = (rows.count, 0)
            }
            if let last = rows.last, last.items.count < limit, joins(item, last.newest) {
                rows[rows.count - 1].items.append(item)
            } else {
                rows.append(CallHistoryRow(items: [item]))
            }
        }
        return rows
    }

    static func joins(_ item: CallHistoryItem, _ anchor: CallHistoryItem) -> Bool {
        // Each such call is a row of its own: its people differ from call to call.
        item.party == nil && anchor.party == nil && item.conversation_id == anchor.conversation_id && item.outgoing == anchor.outgoing && item.missed == anchor.missed
            && anchor.created_at - item.created_at < window
    }
}

extension CallRecordText {
    /// The row's kind, under the name: «Исходящий», «Входящий», «Пропущенный», «Отменённый», «Отклонённый».
    public static func kind(_ record: CallRecord, outgoing: Bool) -> String {
        switch (outgoing, record.reason) {
        case (true, "hangup"), (true, nil): return Strings.Calls.kindOutgoing
        case (true, "busy"): return Strings.Calls.kindBusy
        case (true, _): return Strings.Calls.kindCancelled
        case (false, "declined"): return Strings.Calls.kindDeclined
        case (false, "hangup"), (false, nil): return Strings.Calls.kindIncoming
        case (false, _): return Strings.Calls.kindMissed
        }
    }
}

/// What the calls tab asks the server: `call_history` and, to take calls out of it, `delete_messages` for the reader.
@MainActor public protocol CallHistoryService: AnyObject {
    func page(cursor: String?, missed: Bool) async throws -> CallHistoryPage
    func delete(messages: [String]) async throws
}

/// The calls tab over the chat socket; the demonstration's server answers from its own chats.
@MainActor public final class ChatCallHistoryService: CallHistoryService {
    private let client: ChatClientProtocol
    public init(client: ChatClientProtocol) { self.client = client }
    public func page(cursor: String?, missed: Bool) async throws -> CallHistoryPage {
        var params: [String: Any] = ["missed": missed]
        if let cursor { params["cursor"] = cursor }
        return try await client.request("call_history", params, as: CallHistoryPage.self)
    }
    public func delete(messages: [String]) async throws {
        _ = try await client.request("delete_messages", ["message_ids": messages, "for_everyone": false], as: EmptyPayload.self)
    }
}

/// The calls tab: all calls or the missed ones, page by page, folded into rows, and
/// the missed calls not yet seen on this device — the tab's badge, which goes when the tab is opened.
@MainActor public final class CallHistoryStore {
    public enum Filter: String, CaseIterable, Sendable { case all, missed }

    public private(set) var rows: [CallHistoryRow] = []
    public private(set) var loading = false
    /// Nothing listed yet: the first answer has not come.
    public private(set) var loaded = false
    public private(set) var error: String?
    public private(set) var unseenMissed = 0
    /// «Очистить все» is at work: the list stays empty until every call has gone (`clearAll`).
    public private(set) var clearing = false
    /// What one `delete_messages` takes: a hundred messages.
    static let deleteBatch = 100
    /// How many newest pages `clearAll` takes before it stops: fifty calls each, far past any history.
    static let clearPasses = 400
    public var filter: Filter = .all {
        didSet {
            guard filter != oldValue else { return }
            // What is known of the other list stands at once; the server's answer takes its place.
            if loaded { kept[oldValue] = items }
            items = known(filter); rows = CallHistoryFold.rows(items); loaded = !items.isEmpty; next = nil
            load()
        }
    }
    /// Each list as it was last shown. Never an authority: a switch asks the server again.
    private var kept: [Filter: [CallHistoryItem]] = [:]
    /// The missed calls are found among all of them too; past the oldest of those only the missed list knows more.
    private func known(_ filter: Filter) -> [CallHistoryItem] {
        let own = kept[filter] ?? []
        guard filter == .missed, let all = kept[.all], let oldest = all.last?.message_id else { return own }
        return all.filter(\.missed) + own.filter { ChatIDs.before($0.message_id, oldest) }
    }
    public var onChange: (() -> Void)?

    private var items: [CallHistoryItem] = []
    private var next: String?
    private var generation = UUID()
    /// Why the last `clearAll` stopped short, until the list of what is left has come.
    private var clearFailure: String?
    private let service: CallHistoryService
    private let defaults: UserDefaults
    private let seenKey: String

    public init(service: CallHistoryService, account: String, defaults: UserDefaults = .standard) {
        self.service = service
        self.defaults = defaults
        seenKey = "pairx.calls.seen.\(account)"
    }

    /// The newest page again: at the start, after a new record, when the tab is opened or pulled down.
    public func load() {
        // The calls still on their way out are not listed again.
        guard !clearing else { return }
        let token = UUID()
        generation = token
        loading = true
        changed()
        let missed = filter == .missed
        Task { [weak self, service] in
            let result: Result<CallHistoryPage, Error>
            do { result = .success(try await service.page(cursor: nil, missed: missed)) } catch { result = .failure(error) }
            guard let self, self.generation == token else { return }
            self.loading = false
            switch result {
            case .success(let page):
                self.items = page.calls; self.next = page.next_cursor.flatMap { $0.isEmpty ? nil : $0 }; self.loaded = true
                // Why «Очистить все» stopped stays said over the list of what is left.
                self.error = self.clearFailure; self.clearFailure = nil
                self.rows = CallHistoryFold.rows(self.items)
                self.count()
            case .failure(let error):
                // What was listed stays: a failed refresh never empties the screen.
                self.error = (error as? ChatError)?.message ?? Strings.Calls.loadFailed
            }
            self.changed()
        }
    }

    /// The next page, when the list nears its end.
    public func more() {
        guard !loading, !clearing, let cursor = next else { return }
        let token = generation
        loading = true
        changed()
        let missed = filter == .missed
        Task { [weak self, service] in
            let page = try? await service.page(cursor: cursor, missed: missed)
            guard let self, self.generation == token else { return }
            self.loading = false
            if let page {
                let known = Set(self.items.map(\.message_id))
                self.items += page.calls.filter { !known.contains($0.message_id) }
                self.next = page.next_cursor.flatMap { $0.isEmpty ? nil : $0 }
                self.rows = CallHistoryFold.rows(self.items)
            }
            self.changed()
        }
    }

    /// The row's calls leave the reader's history and their chat, as «Удалить у меня» there.
    public func delete(_ row: CallHistoryRow) {
        let ids = Set(row.items.flatMap(\.messages))
        items.removeAll { ids.contains($0.message_id) }
        for list in kept.keys { kept[list]?.removeAll { ids.contains($0.message_id) } }
        rows = CallHistoryFold.rows(items)
        count()
        changed()
        Task { [weak self, service] in
            do { try await service.delete(messages: Array(ids)) } catch {
                guard let self else { return }
                self.error = (error as? ChatError)?.message ?? Strings.Calls.deleteFailed
                self.load()
            }
        }
    }

    /// «Очистить все»: every call leaves the reader's history and its chat, as «Удалить у меня» there — the ones not
    /// listed yet too. The list empties at once; the calls go page by page, newest first (the server lists fifty and
    /// deletes a hundred at a time), and whatever could not go is listed again with the reason.
    public func clearAll() {
        guard !clearing else { return }
        clearing = true
        // Answers to what was asked before no longer apply.
        generation = UUID()
        items = []; rows = []; kept = [:]; next = nil; loading = false; loaded = true; error = nil
        count()
        changed()
        Task { [weak self, service] in
            var failure: Error?
            var asked = Set<String>()
            do {
                for _ in 0..<Self.clearPasses {
                    let ids = try await service.page(cursor: nil, missed: false).calls.flatMap(\.messages)
                    // A call that a pass did not take away is not asked for again: the passes must end.
                    let fresh = ids.filter { !asked.contains($0) }
                    if fresh.isEmpty { break }
                    asked.formUnion(fresh)
                    for start in stride(from: 0, to: fresh.count, by: Self.deleteBatch) {
                        try await service.delete(messages: Array(fresh[start..<min(start + Self.deleteBatch, fresh.count)]))
                    }
                }
            } catch { failure = error }
            guard let self else { return }
            self.clearing = false
            self.clearFailure = failure.map { ($0 as? ChatError)?.message ?? Strings.Calls.deleteFailed }
            self.load()
        }
    }

    /// The tab is on screen: the missed calls it lists are seen.
    public func markSeen() {
        guard let newest = items.first(where: \.missed)?.message_id else { return }
        if let seen = defaults.string(forKey: seenKey), !ChatIDs.before(seen, newest) { return }
        defaults.set(newest, forKey: seenKey)
        count()
        changed()
    }

    public func clearError() { error = nil; changed() }

    /// Missed calls newer than the last one seen here, among those listed (the first page holds the recent ones). On a
    /// device that never kept a mark the calls so far count as seen: an old history is no news.
    private func count() {
        guard let seen = defaults.string(forKey: seenKey) else {
            // «0» precedes every message id: with no missed call yet, the first one counts.
            defaults.set(items.first(where: \.missed)?.message_id ?? "0", forKey: seenKey)
            unseenMissed = 0
            return
        }
        unseenMissed = items.filter { $0.missed && ChatIDs.before(seen, $0.message_id) }.count
    }

    private func changed() { onChange?() }
}
