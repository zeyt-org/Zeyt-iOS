import Foundation
import Network

/// A ticket for the relay of link cards: the chat's gateway gives it, and it names no
/// person — the relay cannot tell whose it is, the gateway never learns which site it was used for.
public struct LinkRelayTicket: Decodable, Equatable, Sendable {
    public var ticket: String
    /// `host:port` of the relay.
    public var address: String
    public var expires_in: Int?
}

/// Fetches a page and its picture for a link's card through the relay. The app
/// talks TLS to the site inside the relay's tunnel: the site sees the relay's address, not the person's, and the
/// relay sees only the site's name. The tunnel is the system's own (`ProxyConfiguration`), hence iOS 17: on an older
/// system there are no cards in protected chats.
@available(iOS 17.0, macOS 14.0, *)
public final class LinkRelayFetcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    public enum Failure: Error { case refused, tooLarge, notAPage }

    private let ticket: LinkRelayTicket
    /// TLS to the relay itself; off only for a relay on the loopback, in tests.
    private let secure: Bool
    public static let patience: TimeInterval = 5
    private let lock = NSLock()
    /// How many times each task was sent on.
    private var redirected: [Int: Int] = [:]
    private static let redirects = 3

    public init?(ticket: LinkRelayTicket, secure: Bool = true) {
        guard Self.endpoint(ticket.address, secure: secure) != nil else { return nil }
        self.ticket = ticket; self.secure = secure
    }

    /// Only Zeyt's own relay domains over port 443 are accepted in production (`secure == true`); a compromised chat
    /// gateway must not redirect link fetches to an attacker-controlled host. Loopback is allowed only when `secure == false` (tests).
    private static func allowedHost(_ host: String, port: UInt16, secure: Bool) -> Bool {
        let lower = host.lowercased()
        if !secure {
            return lower == "127.0.0.1" || lower == "localhost" || lower == "::1" || lower == "[::1]"
        }
        guard port == 443, !lower.hasPrefix("."), !lower.hasSuffix(".") else { return false }
        return lower == "zeyt.org" || lower.hasSuffix(".zeyt.org") || lower == "pairx.org" || lower.hasSuffix(".pairx.org")
    }

    private static func endpoint(_ address: String, secure: Bool) -> NWEndpoint? {
        guard let colon = address.lastIndex(of: ":"), let portNum = UInt16(address[address.index(after: colon)...]),
              let port = NWEndpoint.Port(rawValue: portNum) else { return nil }
        let host = String(address[..<colon])
        guard !host.isEmpty, allowedHost(host, port: portNum, secure: secure) else { return nil }
        return .hostPort(host: NWEndpoint.Host(host), port: port)
    }

    private func session() -> URLSession? {
        guard let relay = Self.endpoint(ticket.address, secure: secure) else { return nil }
        var proxy = ProxyConfiguration(httpCONNECTProxy: relay, tlsOptions: secure ? NWProtocolTLS.Options() : nil)
        // The relay takes the ticket as the proxy's password; the name is not looked at.
        proxy.applyCredential(username: "zeyt", password: ticket.ticket)
        // Never around the relay: a card is not worth showing the site who asks.
        proxy.allowFailover = false
        let configuration = URLSessionConfiguration.ephemeral
        configuration.proxyConfigurations = [proxy]
        configuration.timeoutIntervalForRequest = Self.patience
        configuration.timeoutIntervalForResource = Self.patience
        configuration.httpCookieStorage = nil; configuration.urlCache = nil; configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = ["Accept-Language": "en", "User-Agent": "Mozilla/5.0 (compatible; ZeytLinkCard/1.0)"]
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    /// Only https goes on, and only a few times: a page that sends the app round is given up.
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        let followed = lock.withLock { () -> Int in redirected[task.taskIdentifier, default: 0] += 1; return redirected[task.taskIdentifier] ?? 0 }
        guard request.url?.scheme?.lowercased() == "https", followed <= Self.redirects else { return nil }
        return request
    }

    private func bytes(_ url: URL, limit: Int, accept: String) async throws -> (Data, HTTPURLResponse) {
        guard url.scheme?.lowercased() == "https", url.host != nil, url.user == nil, let session = session() else { throw Failure.refused }
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw Failure.refused }
        if http.expectedContentLength > Int64(limit) { throw Failure.tooLarge }
        var data = Data()
        data.reserveCapacity(min(limit, 64 * 1024))
        for try await byte in stream {
            data.append(byte)
            if data.count > limit { throw Failure.tooLarge }
        }
        return (data, http)
    }

    /// The page's card and, when it names one, its picture's bytes as the site gave them.
    public func card(of page: URL) async throws -> (card: LinkCardPage.Card, picture: Data?) {
        let (html, response) = try await bytes(page, limit: LinkCardPage.pageBytes, accept: "text/html,application/xhtml+xml")
        guard (response.value(forHTTPHeaderField: "Content-Type") ?? "text/html").lowercased().contains("html") else { throw Failure.notAPage }
        let card = LinkCardPage.card(html: html, page: response.url ?? page)
        guard let image = card.image, let found = try? await bytes(image, limit: LinkCardPage.imageBytes, accept: "image/*"),
              (found.1.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased().hasPrefix("image/") else { return (card, nil) }
        return (card, found.0)
    }
}
