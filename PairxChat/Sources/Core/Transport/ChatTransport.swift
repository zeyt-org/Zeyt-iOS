import Foundation

/// One live socket. The client above it owns reconnects, generations and timeouts.
public protocol ChatTransport: AnyObject, Sendable {
    /// Starts the connection; frames arrive on `frames`, which finishes when the socket closes.
    func open(url: URL) async throws
    func send(_ data: Data) async throws
    var frames: AsyncStream<ServerFrame> { get }
    func close()
    /// The socket did not open in time or does not answer: whoever chooses its way to the server looks at the ways again.
    func stalled()
}
public extension ChatTransport {
    func stalled() {}
}

public protocol ChatTransportFactory: AnyObject, Sendable {
    func make() -> ChatTransport
}

/// One connection of a socket: being opened, or open.
protocol SocketConnection: AnyObject, Sendable {
    /// `opened` with whether the server chose binary frames; `ended` when the connection is over, opened or not.
    func open(_ url: URL, opened: @escaping @Sendable (_ binary: Bool) -> Void, ended: @escaping @Sendable (Error?) -> Void)
    func receive(_ done: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void)
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func close()
}

/// `URLSessionWebSocketTask` without cookies, caches or redirects, on a session of its own.
final class URLSessionConnection: NSObject, SocketConnection, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var closed = false
    private var opened: (@Sendable (Bool) -> Void)?
    private var ended: (@Sendable (Error?) -> Void)?

    func open(_ url: URL, opened: @escaping @Sendable (Bool) -> Void, ended: @escaping @Sendable (Error?) -> Void) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 30
        // The socket speaks the app's language for its life: errors, labels and the notifications of the tokens it registers.
        configuration.httpAdditionalHeaders = ["Accept-Language": AppLanguage.code]
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: url, protocols: [ChatWire.subprotocol])
        // Stories answers carry signed links and placeholders; the server keeps them small.
        task.maximumMessageSize = 1024 * 1024
        let late: Bool = lock.withLock {
            if closed { return true }
            self.session = session; self.task = task; self.opened = opened; self.ended = ended
            return false
        }
        // Closed before it began: the session would keep itself and this object for ever.
        if late { session.invalidateAndCancel(); ended(nil) } else { task.resume() }
    }
    func receive(_ done: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void) {
        lock.withLock { task }?.receive(completionHandler: done)
    }
    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        guard let task = lock.withLock({ task }) else { throw ChatError.transport(Strings.Error.connectionClosed) }
        try await task.send(message)
    }
    func close() {
        let (task, session) = lock.withLock { () -> (URLSessionWebSocketTask?, URLSession?) in closed = true; return (self.task, self.session) }
        task?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
    }
    private func end(_ error: Error?) {
        let ended = lock.withLock { () -> (@Sendable (Error?) -> Void)? in defer { self.ended = nil; self.opened = nil }; return self.ended }
        ended?(error)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        lock.withLock { opened }?(`protocol` == ChatWire.subprotocol)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        end(error)
        session.finishTasksAndInvalidate()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// The chat's socket; the protocol `ping` op is the heartbeat. It asks for binary frames (`ChatWire.subprotocol`); a server that
/// does not choose them gets JSON text.
///
/// A connection that has not opened within `hedge` seconds gets a second one beside it, and the first to open is the socket: the
/// first packets of one are easily lost (a radio waking up, a VPN), and it would then sit out the whole handshake time. Nothing
/// has been said on either by then, so nothing is ever sent twice.
public final class WebSocketTransport: ChatTransport, @unchecked Sendable {
    /// How long a connection may take to open before a second one is made beside it.
    static let hedgeAfter: TimeInterval = 2.5

    private let lock = NSLock()
    private let route: ServerRoute
    private let hedge: TimeInterval
    private let connection: @Sendable () -> SocketConnection
    /// The connections being opened and the one that opened.
    private var attempts: [SocketConnection] = []
    /// The one that opened first: the socket.
    private var won: SocketConnection?
    private var second: Task<Void, Never>?
    private var continuation: AsyncStream<ServerFrame>.Continuation?
    public let frames: AsyncStream<ServerFrame>
    private var finished = false
    /// The server chose binary frames.
    private var binary = false
    /// `open` waits for the server's answer to the upgrade: the first frame already needs the format.
    private var opening: CheckedContinuation<Void, Error>?
    /// The socket goes to the server, so ServerRoute decides its way.
    private var routed = false

    public convenience init() { self.init(route: .shared) }
    init(route: ServerRoute, hedge: TimeInterval = WebSocketTransport.hedgeAfter, connection: @escaping @Sendable () -> SocketConnection = { URLSessionConnection() }) {
        var stored: AsyncStream<ServerFrame>.Continuation?
        frames = AsyncStream { stored = $0 }
        self.route = route; self.hedge = hedge; self.connection = connection
        continuation = stored
    }

    public func open(url canonical: URL) async throws {
        // The ticket's address stays as it is (resume keys belong to it); only the connection goes the chosen way (ServerRoute).
        let handled = route.handles(canonical)
        if handled { await route.readyForSocket() }
        lock.withLock { routed = handled }
        // The client's handshake timer closes a socket that never opens; `close` then ends this wait.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let closed: Bool = lock.withLock {
                if finished { return true }
                opening = continuation
                return false
            }
            if closed { continuation.resume(throwing: ChatError.transport(Strings.Error.connectionClosed)); return }
            attempt(canonical)
            guard hedge > 0 else { return }
            let timer = Task { [weak self, hedge] in
                try? await Task.sleep(nanoseconds: UInt64(hedge * 1_000_000_000))
                guard !Task.isCancelled, let self, self.lock.withLock({ !self.finished && self.won == nil }) else { return }
                self.stalled()
                self.attempt(canonical)
            }
            lock.withLock { if finished || won != nil { timer.cancel() } else { second = timer } }
        }
        receive()
    }

    private func attempt(_ canonical: URL) {
        let made = connection()
        guard lock.withLock({ () -> Bool in
            guard !finished, won == nil else { return false }
            attempts.append(made)
            return true
        }) else { return }
        made.open(route.url(canonical), opened: { [weak self, weak made] binary in
            guard let made else { return }
            if let self { self.opened(made, binary: binary) } else { made.close() }
        }, ended: { [weak self, weak made] error in
            if let made { self?.ended(made, error) }
        })
    }

    private func opened(_ made: SocketConnection, binary: Bool) {
        let (waiting, others): (CheckedContinuation<Void, Error>?, [SocketConnection]) = lock.withLock {
            // Overtaken by the other, or closed: it goes before anything was said on it.
            guard !finished, won == nil else { return (nil, [made]) }
            won = made
            self.binary = binary
            second?.cancel(); second = nil
            defer { opening = nil; attempts = [made] }
            return (opening, attempts.filter { $0 !== made })
        }
        others.forEach { $0.close() }
        if let waiting {
            if lock.withLock({ routed }) { route.answered() }
            waiting.resume()
        }
    }

    /// A connection is gone: the socket's end when it was the socket, or the last one still being opened.
    private func ended(_ made: SocketConnection, _ error: Error?) {
        let (over, unopened): (Bool, Bool) = lock.withLock {
            attempts.removeAll { $0 === made }
            return (!finished && (won === made || won == nil && attempts.isEmpty), won == nil)
        }
        guard over else { return }
        if unopened, let error, ServerRoute.isWayFailure(error) { stalled() }
        finish()
    }

    /// Whether the server chose binary frames; known once `open` returned.
    var isBinary: Bool { lock.withLock { binary } }

    private func receive() {
        lock.withLock { won }?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let frame: ServerFrame?
                switch (message, self.isBinary) {
                case (.data(let data), true): frame = try? ChatWire.serverFrame(fromBinary: data)
                case (.string(let value), false): frame = try? ChatProtocol.decode(value)
                case (.data(let data), false): frame = String(data: data, encoding: .utf8).flatMap { try? ChatProtocol.decode($0) }
                default: frame = nil
                }
                if let frame { self.continuation?.yield(frame) }
                else { self.continuation?.yield(.closed(code: nil, message: Strings.Error.badChatResponse)) ; self.finish(); return }
                self.receive()
            case .failure:
                self.finish()
            }
        }
    }

    public func send(_ data: Data) async throws {
        guard let socket = lock.withLock({ finished ? nil : won }) else { throw ChatError.transport(Strings.Error.connectionClosed) }
        if isBinary {
            try await socket.send(.data(try ChatWire.clientFrame(fromJSON: data)))
        } else {
            guard let text = String(data: data, encoding: .utf8) else { throw ChatError.transport(Strings.Error.connectionClosed) }
            try await socket.send(.string(text))
        }
    }

    public func stalled() { if lock.withLock({ routed }) { route.stalled() } }

    /// Closing says nothing of the way: the app may just have been put away while the socket was opening. Taken for a failure of
    /// the way, it made everything wait for a check of the ways on the next return.
    public func close() { finish() }

    private func finish() {
        let (first, waiting, open): (Bool, CheckedContinuation<Void, Error>?, [SocketConnection]) = lock.withLock {
            defer { finished = true; opening = nil; attempts = []; second?.cancel(); second = nil }
            return (!finished, opening, attempts)
        }
        open.forEach { $0.close() }
        waiting?.resume(throwing: ChatError.transport(Strings.Error.connectionClosed))
        if first { continuation?.finish() }
    }
}

public final class WebSocketTransportFactory: ChatTransportFactory, Sendable {
    public init() {}
    public func make() -> ChatTransport { WebSocketTransport() }
}
