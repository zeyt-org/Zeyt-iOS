import Foundation

/// A short-lived chat ticket from `POST /chat/session`: the same value identifies the socket and authorizes attachment HTTP requests.
public struct ChatTicket: Equatable, Sendable {
    public let ticket: String
    public let url: URL
    public let issuedAt: Date
    public init(ticket: String, url: URL, issuedAt: Date = Date()) { self.ticket = ticket; self.url = url; self.issuedAt = issuedAt }
}

/// The only seam towards the mobile session. Today JS answers through the bridge; a native session replaces it here.
public protocol SessionProvider: AnyObject, Sendable {
    /// Throws `ChatError.ticket(code:)`: 401/403/404/503 end the chat for this session, anything else retries with backoff.
    func ticket() async throws -> ChatTicket
    /// Avatar as a data URL string (`data:image/...;base64,...`) or nil when the account has none.
    func avatar(account: String) async throws -> String?
}

/// Attachment requests reuse one ticket for a while (tickets live 60 s); one fetch in flight at a time.
@MainActor public final class TicketCache {
    private let provider: SessionProvider
    private let maxAge: TimeInterval
    private var cached: ChatTicket?
    private var inFlight: Task<ChatTicket, Error>?
    public init(provider: SessionProvider, maxAge: TimeInterval = 45) { self.provider = provider; self.maxAge = maxAge }

    public func fresh() async throws -> ChatTicket {
        let ticket = try await provider.ticket()
        cached = ticket
        return ticket
    }
    public func cached(now: Date = Date()) async throws -> ChatTicket {
        if let cached, now.timeIntervalSince(cached.issuedAt) < maxAge { return cached }
        if let inFlight { return try await inFlight.value }
        let task = Task { [provider] in try await provider.ticket() }
        inFlight = task
        defer { inFlight = nil }
        let ticket = try await task.value
        cached = ticket
        return ticket
    }
    public func invalidate() { cached = nil }
}
