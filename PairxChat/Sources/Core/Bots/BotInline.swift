import Foundation

/// The inline mode of the composer (7.1–7.2): the text `@имя_бота запрос` asks that bot
/// with `bot_inline` 0.4 s after the last change, and its results stand over the composer until the
/// text changes. A changed text cancels what was asked for the old one and drops its late answer; an answer is kept per
/// query and offset for a while, so typing back to an earlier text shows its results at once. More come by
/// `next_offset`. What failed keeps the results shown and offers «Повторить» where trying again may help.
@MainActor public final class BotInline {
    /// What the composer's text asks: a bot by its username and what follows it.
    public struct Query: Equatable, Hashable, Sendable {
        public var bot: String
        public var text: String
        public init(bot: String, text: String) { self.bot = bot; self.text = text }
    }

    public enum Phase: Equatable, Sendable {
        /// No inline query in the composer.
        case idle
        /// Asked, or about to be: the results shown (if any) are the previous ones.
        case loading
        case results
        /// The bot answered with nothing.
        case empty
        /// The bot does not answer inline queries, or the person declined to ask it: nothing is shown, the text is an
        /// ordinary mention.
        case notInline
        /// The person has not agreed that this bot may be asked: the server refused
        /// the query with `consent`, nothing reached the bot; the consent sheet decides.
        case consent
        /// `reason` as the server gives it (`timeout`, `blocked`, `limit`, `unavailable`), nil for a lost connection.
        case failed(reason: String?, message: String, retry: Bool)
    }

    public private(set) var query: Query?
    public private(set) var phase: Phase = .idle
    public private(set) var items: [BotInlineItem] = []
    /// The first page's `query_id`: the same while more pages come. A result is named by its own page's (`queryID(of:)`).
    public private(set) var queryID: String?
    /// Every page is an answer of its own with its own id, and the server looks for a chosen result only in that answer.
    private var pages: [String: String] = [:]
    public func queryID(of item: String) -> String? { pages[item] ?? queryID }
    public private(set) var button: BotInlineButton?
    public private(set) var nextOffset: String?
    public private(set) var loadingMore = false
    /// The chat the query is for: the bots service learns only its kind, and only of an open chat.
    public private(set) var conversation: String?
    /// Every change of the state above.
    public var onChange: (() -> Void)?

    /// An operation of the chat with its answer as JSON.
    public typealias Request = @MainActor (String, [String: Any]) async throws -> Data
    let request: Request
    let pause: @Sendable (UInt64) async throws -> Void
    let now: () -> Date

    static let debounce: UInt64 = 400_000_000
    /// How long an answer is shown again without asking: the bots service keeps it for the bot's `cache_time` anyway.
    static let kept: TimeInterval = 120
    static let cacheEntries = 32

    private struct Key: Hashable { var conversation: String; var query: Query; var offset: String }
    private var cache: [Key: (result: BotInlineResult, at: Date)] = [:]
    private var work: Task<Void, Never>?
    private var generation = 0
    /// Bots this person declined to ask («Отмена» on the consent sheet): not asked again in this run, however the text
    /// comes back, until they are allowed on the bot's page.
    private var declined: Set<String> = []

    public init(request: @escaping Request,
                pause: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) },
                now: @escaping () -> Date = Date.init) {
        self.request = request; self.pause = pause; self.now = now
    }

    /// `@имя_бота ` at the very start of the text, then a space, then
    /// the query (possibly empty). Anything else is no inline query.
    public static func parse(_ text: String) -> Query? {
        guard text.hasPrefix("@"), let space = text.firstIndex(where: { $0 == " " || $0 == "\n" }) else { return nil }
        let name = text[text.index(after: text.startIndex)..<space]
        guard (4...32).contains(name.count), name.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_") }) else { return nil }
        let rest = String(text[text.index(after: space)...])
        // Limit for an inline query.
        guard rest.utf16.count <= 256 else { return nil }
        return Query(bot: String(name), text: rest)
    }

    /// The composer's text changed.
    public func update(text: String, conversation: String) {
        let next = Self.parse(text)
        guard next != query || conversation != self.conversation else { return }
        let sameBot = next?.bot.lowercased() == query?.bot.lowercased() && conversation == self.conversation
        let wasNotInline = phase == .notInline
        cancel()
        query = next; self.conversation = conversation
        guard let next else { clear(); return }
        // A bot that said it has no inline mode is not asked again for every letter.
        if sameBot, wasNotInline { phase = .notInline; changed(); return }
        if declined.contains(next.bot.lowercased()) { phase = .notInline; changed(); return }
        if let kept = cached(Key(conversation: conversation, query: next, offset: "")) { show(kept, append: false); return }
        phase = .loading
        changed()
        ask(next, offset: "", append: false, wait: true)
    }

    /// The end of the results was reached: the next page, if the bot has one.
    public func loadMore() {
        guard let query, let conversation, let offset = nextOffset, !loadingMore, work == nil, phase == .results else { return }
        if let kept = cached(Key(conversation: conversation, query: query, offset: offset)) { show(kept, append: true); return }
        loadingMore = true
        changed()
        ask(query, offset: offset, append: true, wait: false)
    }

    /// The consent sheet's answer, once the server has it: the query goes again at once, or the panel stays closed for
    /// this bot while its text stays.
    public func answerConsent(_ allowed: Bool) {
        guard let query, phase == .consent else { return }
        cancel()
        guard allowed else { declined.insert(query.bot.lowercased()); phase = .notInline; changed(); return }
        phase = .loading
        changed()
        ask(query, offset: "", append: false, wait: false)
    }

    /// «Повторить» after a failure: the same query at once.
    public func retry() {
        guard let query, case .failed = phase else { return }
        cancel()
        phase = .loading
        changed()
        ask(query, offset: "", append: false, wait: false)
    }

    /// The composer was cleared, sent, or another chat opened.
    public func reset() {
        cancel()
        query = nil; conversation = nil
        clear()
    }

    /// Another account, or none: nothing of the last one's answers stays.
    public func forget() { reset(); cache.removeAll(); declined.removeAll() }

    /// «Разрешить запросы» on the bot's page: a declined bot is asked again.
    public func allowAgain(_ bot: String) {
        declined.remove(bot.lowercased())
        // The text for it still in the field is asked at once.
        guard let query, query.bot.lowercased() == bot.lowercased(), phase == .notInline else { return }
        cancel()
        phase = .loading
        changed()
        ask(query, offset: "", append: false, wait: false)
    }

    private func cancel() {
        generation += 1
        work?.cancel(); work = nil
        loadingMore = false
    }

    private func clear() {
        let had = phase != .idle || !items.isEmpty
        phase = .idle; items = []; queryID = nil; pages = [:]; button = nil; nextOffset = nil
        if had { changed() }
    }

    private func cached(_ key: Key) -> BotInlineResult? {
        guard let entry = cache[key], now().timeIntervalSince(entry.at) < Self.kept else { return nil }
        return entry.result
    }

    private func ask(_ query: Query, offset: String, append: Bool, wait: Bool) {
        guard let conversation else { return }
        let mark = generation
        work = Task { [weak self] in
            do {
                if wait, let pause = self?.pause { try await pause(Self.debounce) }
                guard let self, self.generation == mark else { return }
                let params: [String: Any] = ["bot": query.bot, "query": query.text, "offset": offset, "conversation_id": conversation]
                let data = try await self.request("bot_inline", params)
                guard self.generation == mark else { return }
                let result = try JSONDecoder().decode(BotInlineResult.self, from: data)
                self.store(Key(conversation: conversation, query: query, offset: offset), result)
                self.work = nil
                self.show(result, append: append)
            } catch {
                guard let self, self.generation == mark, !(error is CancellationError) else { return }
                self.work = nil
                self.loadingMore = false
                // A page more that failed leaves what is shown as it is.
                if append { self.changed(); return }
                self.fail(error)
            }
        }
    }

    private func store(_ key: Key, _ result: BotInlineResult) {
        if cache.count >= Self.cacheEntries, let oldest = cache.min(by: { $0.value.at < $1.value.at })?.key { cache[oldest] = nil }
        cache[key] = (result, now())
    }

    private func show(_ result: BotInlineResult, append: Bool) {
        loadingMore = false
        if append {
            let known = Set(items.map(\.id))
            let fresh = result.results.filter { !known.contains($0.id) }
            for item in fresh { pages[item.id] = result.query_id }
            items += fresh
        } else {
            queryID = result.query_id
            pages = [:]
            items = result.results
            button = result.button
        }
        nextOffset = result.next_offset
        phase = items.isEmpty ? .empty : .results
        changed()
    }

    private func fail(_ error: Error) {
        let chat = error as? ChatError
        var reason: String?
        var message = Strings.Store.sendInterrupted
        if case .server(_, let text, let why)? = chat { reason = why; message = text }
        if case .transport(let text)? = chat { message = text }
        switch reason {
        case "consent":
            items = []; queryID = nil; button = nil; nextOffset = nil
            phase = .consent
        case "no_inline":
            items = []; queryID = nil; button = nil; nextOffset = nil
            phase = .notInline
        case "blocked":
            phase = .failed(reason: reason, message: message, retry: false)
        default:
            // A timeout, a limit, the bots service away or the connection lost: trying again may help.
            phase = .failed(reason: reason, message: message, retry: true)
        }
        changed()
    }

    private func changed() { onChange?() }
}
