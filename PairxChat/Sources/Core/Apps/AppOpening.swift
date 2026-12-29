import Foundation

/// The chat's context token of one opening: asked of the chat once for all its requests, `/open` included, and kept until a
/// minute before its five minutes end. One the service refused is not used again.
@MainActor public final class AppChatTokens {
    public typealias Source = @Sendable () async throws -> (token: String, expiresAt: Double)
    private let source: Source
    private var kept: (token: String, expiresAt: Double)?
    private var asking: Task<(token: String, expiresAt: Double), Error>?

    public init(_ source: @escaping Source) { self.source = source }

    public func use<T: Sendable>(_ work: (String) async throws -> T) async throws -> T {
        let token = try await current()
        do {
            return try await work(token)
        } catch let error as AppsError where error.status == 401 || error.status == 403 {
            if kept?.token == token { kept = nil }
            throw error
        }
    }

    /// The next request asks the chat again: what the person may do there may have changed.
    public func forget() { kept = nil }

    private func current() async throws -> String {
        if let kept, kept.expiresAt - 60 > Date().timeIntervalSince1970 { return kept.token }
        if let asking { return try await asking.value.token }
        let source = source
        let task = Task { try await source() }
        asking = task
        defer { if asking == task { asking = nil } }
        let fresh = try await task.value
        kept = fresh
        return fresh.token
    }
}

/// One opened context while its app is on screen: keeps the app's view of the stores current. The data is not merged
/// here — the app merges the changes itself (as the bridge's `storage.changed`); this side only keeps the order: it
/// reads the change feed after its `seq`, page by page, and falls back to a snapshot when the feed no longer reaches.
///
/// A chat context sends the chat's context token with every request and renews it when less than a minute of its
/// five minutes is left; personal contexts and previews have none. The UI calls `stop()` when the app closes.
@MainActor public final class AppOpening {
    public typealias ChatTokenSource = AppChatTokens.Source

    public let backend: any AppsBackend
    public let opened: AppOpened
    public var contextID: String { opened.contextID }
    /// The last `seq` whose changes were handed to the app.
    public private(set) var seq: Int64
    /// The last full snapshot (from opening, `takeSnapshot()` or a reset); later changes are not applied to it.
    public private(set) var snapshot: JSONValue
    /// The context was deleted (its message removed, the app blocked): the UI closes the app.
    public private(set) var gone = false

    /// Shared changes in order, each with its `seq` and `store`, as the server sent them.
    public var onChanges: (([JSONValue]) -> Void)?
    /// The data must be read again from `snapshot` (the feed was too long, or someone erased their data).
    public var onReset: (() -> Void)?
    public var onGone: (() -> Void)?
    /// Who is in the app now, by their IDs in it, in the order they came (the stream's `present`); empty until it says.
    public private(set) var present: [String] = []
    /// Who is in the app changed.
    public var onPresent: (([String]) -> Void)?
    /// The instance's match changed: this person's new view of it, or `.null`.
    public var onMatch: ((JSONValue) -> Void)?
    /// The match last handed to the app (its id and `seq`): a hint of the same one is not read twice, an older answer not taken.
    private var matchID: String?
    private var matchSeq: Int64 = -1

    private let chatTokens: AppChatTokens?
    private var refreshing = false
    private var refreshAgain = false
    private var liveTask: Task<Void, Never>?

    public convenience init(backend: any AppsBackend, opened: AppOpened, chatToken: ChatTokenSource?) {
        self.init(backend: backend, opened: opened, chatTokens: chatToken.map { AppChatTokens($0) })
    }

    /// With the tokens `/open` was asked with: the one it took serves the app's requests too.
    public init(backend: any AppsBackend, opened: AppOpened, chatTokens: AppChatTokens?) {
        self.backend = backend
        self.opened = opened
        self.chatTokens = chatTokens
        self.snapshot = opened.snapshot ?? .null
        self.seq = opened.snapshot?["seq"]?.int64 ?? 0
    }

    /// One write of the bridge. A `write_id` is added here; when the answer is lost the same body is sent once more —
    /// the server recognises the `write_id` and never applies a write twice. The change itself reaches the app through
    /// the feed, in its place in the order, before this returns.
    public func write(_ body: [String: JSONValue]) async throws -> JSONValue {
        var body = body
        body["write_id"] = .string(UUID().uuidString.lowercased())
        let backend = backend, context = contextID, sent = body
        let result: JSONValue
        do {
            result = try await withChatToken { token in try await backend.write(context: context, body: sent, chatToken: token) }
        } catch let error as AppsError where error.isNetwork {
            result = try await withChatToken { token in try await backend.write(context: context, body: sent, chatToken: token) }
        }
        // Jumping `seq` to the result would skip the writes of others before it, and this one; the feed fills the gap.
        if let written = result["seq"]?.int64, written > seq { await refresh() }
        return result
    }

    /// The instance's match as this person sees it (`match.get`), or `.null`.
    public func match() async throws -> JSONValue {
        let backend = backend, context = contextID
        let match = try await read { token in try await backend.match(context: context, chatToken: token) }
        remember(match)
        return match
    }

    /// Bridge 1.4 `net.request`. Never sent twice: whether a lost request reached the API is unknown, and the API may not
    /// take a repeat as harmless.
    public func net(_ body: [String: JSONValue]) async throws -> JSONValue {
        let backend = backend, context = contextID, sent = body
        return try await withChatToken { token in try await backend.net(context: context, body: sent, chatToken: token) }
    }

    /// One operation of a match (`match.sit` … `match.again`). An `op_id` is added unless the app gave one; when the answer
    /// is lost the same body goes once more — the service does an operation once however many arrive.
    public func matchAct(_ body: [String: JSONValue]) async throws -> JSONValue {
        var body = body
        if body["op_id"]?.string?.isEmpty ?? true { body["op_id"] = .string(UUID().uuidString.lowercased()) }
        let backend = backend, context = contextID, sent = body
        let match: JSONValue
        do {
            match = try await withChatToken { token in try await backend.matchAct(context: context, body: sent, chatToken: token) }
        } catch let error as AppsError where error.isNetwork {
            match = try await withChatToken { token in try await backend.matchAct(context: context, body: sent, chatToken: token) }
        }
        remember(match)
        return match
    }

    /// Whether `match` is not older than the one the app has: another match is newer only when it was gathered later.
    private func newer(_ match: JSONValue) -> Bool {
        guard let seq = match["seq"]?.int64 else { return true }
        return match["id"]?.string != matchID || seq >= matchSeq
    }

    private func remember(_ match: JSONValue) {
        guard newer(match) else { return }
        matchID = match["id"]?.string
        matchSeq = match["seq"]?.int64 ?? -1
    }

    /// A hint that the match changed: its new view goes to the app, once per `seq`, never an older one.
    private func matchChanged(_ hint: Int64) async {
        let backend = backend, context = contextID
        guard let match = try? await read({ token in try await backend.match(context: context, chatToken: token) }) else { return }
        if match["id"]?.string == matchID, match["seq"]?.int64 == matchSeq, hint <= matchSeq { return }
        guard newer(match) else { return }
        remember(match)
        onMatch?(match)
    }

    /// Hands the app every change after `seq`. One refresh runs at a time; a call during one makes it read once more.
    public func refresh() async {
        if refreshing { refreshAgain = true; return }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            await pull()
        } while refreshAgain && !gone
    }

    /// A fresh snapshot of the context; it becomes `snapshot` and its `seq` the current one.
    @discardableResult
    public func takeSnapshot() async throws -> JSONValue {
        let backend = backend, context = contextID
        let fresh = try await read { token in try await backend.snapshot(context: context, chatToken: token) }
        snapshot = fresh
        if let at = fresh["seq"]?.int64 { seq = at }
        return fresh
    }

    /// Follows the live hints while the app is open. The server closes the stream every five minutes, so an end is
    /// normal: reconnects after 1 s, 2 s, 4 s … up to 30 s, back to 1 s after a stream that delivered.
    public func start() {
        guard liveTask == nil, !gone else { return }
        liveTask = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                var delivered = false
                do {
                    guard let hints = try await self?.connect() else { return }
                    for try await hint in hints {
                        delivered = true
                        guard let self else { return }
                        await self.received(hint)
                    }
                } catch {}
                guard !Task.isCancelled, let gone = self?.gone, !gone else { return }
                if delivered { failures = 0 }
                let seconds = min(30, 1 << min(failures, 5))
                failures += 1
                try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            }
        }
    }

    public func stop() {
        liveTask?.cancel()
        liveTask = nil
    }

    // MARK: Plumbing

    private func connect() async throws -> AsyncThrowingStream<AppLive, Error>? {
        guard !gone else { return nil }
        let backend = backend, context = contextID
        return try await read { token in try await backend.live(context: context, chatToken: token) }
    }

    private func received(_ hint: AppLive) async {
        switch hint {
        case .seq(let value): if value > seq { await refresh() }
        case .present(let ids):
            guard ids != present else { return }
            present = ids
            onPresent?(ids)
        case .match(let value): await matchChanged(value)
        }
    }

    private func pull() async {
        let backend = backend, context = contextID
        do {
            while !gone {
                let after = seq
                let page = try await read { token in try await backend.changes(context: context, after: after, chatToken: token) }
                guard after == seq else { continue }
                // An erasure in the feed means the same as a feed too long: read everything again.
                if page.tooLong || page.changes.contains(where: { $0["op"]?.string == "reset" }) {
                    try await takeSnapshot()
                    onReset?()
                    return
                }
                guard !page.changes.isEmpty else { return }
                let last = page.changes.last?["seq"]?.int64 ?? page.seq
                guard last > seq else { return }
                seq = last
                onChanges?(page.changes)
                if !page.more { return }
            }
        } catch {
            // Kept as it is: the next hint or reconnect reads again.
        }
    }

    /// A read of the context: a 404 means the context is gone for good.
    private func read<T: Sendable>(_ work: (String?) async throws -> T) async throws -> T {
        do {
            return try await withChatToken(work)
        } catch let error as AppsError where error.status == 404 && error.code == "not_found" {
            markGone()
            throw error
        }
    }

    private func withChatToken<T: Sendable>(_ work: (String?) async throws -> T) async throws -> T {
        guard let chatTokens else { return try await work(nil) }
        return try await chatTokens.use { token in try await work(token) }
    }

    private func markGone() {
        guard !gone else { return }
        gone = true
        stop()
        onGone?()
    }
}
