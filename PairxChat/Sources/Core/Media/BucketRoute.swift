import Foundation

/// Two ways to the media storage's bucket: straight to the storage, as the links say, or through this server's relay, which passes the very same signed request on to the bucket.
///
/// A phone whose network does not reach the storage (a VPN, an operator's filter, a stuck background upload of the system)
/// still reaches the chat, so its files go the chat's way instead: nothing is sent twice in a way that matters (a PUT of
/// the same signed bytes to the same key, a GET), and the relay sees only the ciphertext the bucket would.
///
/// The way is known before a file goes, as ServerRoute knows the chat's: a short check of the bucket in the background when
/// the storage connects (at launch and after every reconnect) and when the network changes; the way that worked is kept
/// between launches. A file waits only for a check already running (a few seconds at most), and the wait at sending
/// (`directPatience`) is the last resort when the check has not told yet. While on the relay the direct way is looked at
/// again every few minutes, without holding anything up.
final class BucketRoute: @unchecked Sendable {
    /// Whether the bucket answered at all at `url` within `timeout` seconds: any HTTP answer, even a refusal, proves the way.
    typealias Probe = @Sendable (URL, TimeInterval) async -> Bool

    /// The way that worked last time, kept between launches. Only the way, nothing about the phone's networks.
    struct Memory: Sendable {
        var load: @Sendable () -> Way?
        var save: @Sendable (Way) -> Void

        static let none = Memory(load: { nil }, save: { _ in })
        static let defaults = Memory(
            load: { UserDefaults.standard.string(forKey: "zeyt.bucket-route.way").flatMap(Way.init(rawValue:)) },
            save: { UserDefaults.standard.set($0.rawValue, forKey: "zeyt.bucket-route.way") })
    }

    static let shared = BucketRoute(memory: .defaults)

    enum Way: String, Equatable, Sendable { case direct, relay }

    /// The direct way did not get anywhere: no answer, no connection, or no byte sent in time.
    struct Unreachable: Error {}

    static let relayPath = "/media-relay"
    /// How long a direct request may wait for the bucket before the relay is tried (also a download's idle timeout). Only
    /// when the background check has not told yet: a bucket in reach starts taking bytes within a second or two.
    var directPatience: TimeInterval = 8
    /// How long the check waits for the bucket.
    var probeTimeout: TimeInterval = 3
    /// While on the relay, how often the direct way is looked at again.
    var recheckInterval: TimeInterval = 300
    /// Pauses before the rounds that follow one where every way failed (a dropped connection, a tunnel): a send gets three
    /// rounds in all, well inside its own deadline and the links' 15 minutes.
    var retryDelays: [TimeInterval] = [2, 5]
    /// After the system's background upload held a PUT back while the bucket was in reach, how long direct PUTs go as plain
    /// requests of the running app instead (MediaUploads).
    var backgroundHoldFor: TimeInterval = 600

    private let lock = NSLock()
    private var preferred: Way
    private var host: String?
    private var checking: Task<Void, Never>?
    private var checkedAt: Date?
    private var backgroundHeldUntil: Date?
    private let move: @Sendable (URL) -> URL
    private let probe: Probe
    private let memory: Memory

    /// `move` puts a request to this server on the chat's chosen way (ServerRoute).
    init(memory: Memory = .none, probe: @escaping Probe = BucketRoute.network,
         move: @escaping @Sendable (URL) -> URL = { ServerRoute.shared.url($0) }) {
        self.memory = memory
        self.probe = probe
        self.move = move
        self.preferred = memory.load() ?? .direct
    }

    var way: Way { lock.withLock { preferred } }

    /// The ways to try, the preferred first.
    func order() -> [Way] { way == .relay ? [.relay, .direct] : [.direct, .relay] }

    func failed(_ way: Way) { if way == .direct { choose(.relay) } }

    func worked(_ way: Way) { if way == .direct { choose(.direct) } }

    private func choose(_ way: Way) {
        let changed: Bool = lock.withLock { defer { preferred = way }; return preferred != way }
        if changed { memory.save(way) }
    }

    /// The system's background upload sent nothing although the bucket may be in reach: direct PUTs skip it for a while.
    func backgroundHeld(now: Date = Date()) { lock.withLock { backgroundHeldUntil = now.addingTimeInterval(backgroundHoldFor) } }

    /// Whether a direct PUT goes as a plain request of the running app, not through the system's background upload.
    func skipsBackground(now: Date = Date()) -> Bool { lock.withLock { backgroundHeldUntil.map { $0 > now } ?? false } }

    /// PUTs go as requests of the running app now, not through the system's background upload: with the app away they stop.
    var runsOnlyWithTheApp: Bool { way == .relay || skipsBackground() }

    /// The storage connected with these hosts (launch, reconnect): the bucket is checked in the background.
    func connected(hosts: [String], now: Date = Date()) {
        let name = hosts.map { $0.lowercased() }.first { !$0.isEmpty && !["127.0.0.1", "localhost", "::1"].contains($0.split(separator: ":").first.map(String.init) ?? $0) }
        lock.withLock { host = name }
        if name != nil { check(now: now) }
    }

    /// Checks the bucket in the background (one check at a time); the network changed, or the storage connected.
    @discardableResult
    func check(now: Date = Date()) -> Task<Void, Never>? {
        lock.withLock { () -> Task<Void, Never>? in
            if let running = checking { return running }
            guard let host, let url = URL(string: "https://\(host)/") else { return nil }
            let probe = self.probe, timeout = probeTimeout
            let task = Task { [weak self] in
                let reachable = await probe(url, timeout)
                guard let self else { return }
                self.lock.withLock { self.checking = nil; self.checkedAt = now }
                self.choose(reachable ? .direct : .relay)
            }
            checking = task
            return task
        }
    }

    /// While on the relay, looks at the direct way again once `recheckInterval` has passed; nothing waits for it.
    func recheckIfDue(now: Date = Date()) {
        let due: Bool = lock.withLock { preferred == .relay && checking == nil && (checkedAt.map { now.timeIntervalSince($0) >= recheckInterval } ?? true) }
        if due { check(now: now) }
    }

    /// Waits for a check already running, `probeTimeout` and a little at most: a file leaves on a known way.
    func ready() async {
        guard let task: Task<Void, Never> = lock.withLock({ checking }) else { return }
        let limit = probeTimeout + 0.5
        // Not a task group: it would wait for the check to end anyway, however long it hangs.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = Once(continuation)
            Task { await task.value; once.resume() }
            Task { try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000)); once.resume() }
        }
    }

    /// A continuation resumed by whichever comes first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        init(_ continuation: CheckedContinuation<Void, Never>) { self.continuation = continuation }
        func resume() { lock.withLock { () -> CheckedContinuation<Void, Never>? in defer { continuation = nil }; return continuation }?.resume() }
    }

    /// One plain GET on a session of its own: whether any HTTPS answer came back in time.
    static let network: Probe = { url, timeout in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        configuration.httpShouldSetCookies = false; configuration.httpCookieStorage = nil; configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = "GET"
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await session.data(for: request))?.1 is HTTPURLResponse }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    /// The bucket's link on the relay: the same path and query (the signature covers them) under `/media-relay` on this
    /// server, on the chat's way. Only an object's link of a host the server named (`allowed` checked it before) moves.
    func relayed(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), url.scheme == "https",
              parts.percentEncodedPath.range(of: "^/o/[0-9a-f]{2}/[0-9a-f]{32}$", options: .regularExpression) != nil,
              let server = URL(string: Brand.api)?.host else { return nil }
        parts.host = server
        parts.port = nil
        parts.percentEncodedPath = Self.relayPath + parts.percentEncodedPath
        return parts.url.map(move)
    }

    /// Whether a failure of a request was the way's, so the other way may do better. A refusal of the bucket itself (an
    /// answer) is not: the same signed request gets the same answer either way.
    static func isWayFailure(_ error: Error) -> Bool {
        if error is Unreachable { return true }
        guard let error = error as? URLError else { return false }
        switch error.code {
        case .timedOut, .cannotConnectToHost, .networkConnectionLost, .secureConnectionFailed, .cannotFindHost, .dnsLookupFailed,
             .cannotLoadFromNetwork, .backgroundSessionWasDisconnected, .serverCertificateUntrusted, .serverCertificateHasBadDate,
             .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected, .resourceUnavailable,
             .badServerResponse:
            return true
        default:
            return false
        }
    }

    /// Statuses that say the way, not the bucket, failed: the relay's own (502–504, 429) or the bucket's outage.
    static func isWayStatus(_ status: Int) -> Bool { status == 429 || (500...599).contains(status) }

    /// Runs `attempt` on the preferred way and, when that way failed, on the other (which is then preferred, until a check
    /// says otherwise). When both failed on the network, the round is tried again after `retryDelays`. The last way's error or
    /// status goes back. A cancelled task tries nothing more.
    func run<T>(_ attempt: (Way) async throws -> T, status: (T) -> Int) async throws -> T {
        await ready()
        recheckIfDue()
        let delays = retryDelays
        var round = 0
        while true {
            let isLastRound = round >= delays.count
            do {
                return try await once(attempt, status: status, retryLater: !isLastRound)
            } catch is RetryLater {
                // Every way failed on the network this round: a pause, then the ways again (the preferred one first).
                try await Task.sleep(nanoseconds: UInt64(delays[round] * 1_000_000_000))
                round += 1
            }
        }
    }

    /// How long the preferred way may take to answer a read before the other way is asked as well. Behind a VPN a new
    /// connection often takes seconds or never opens, whichever way it goes: the second is then usually there first.
    var hedgeDelay: TimeInterval = 2

    /// A read (a GET, which may be asked twice): `attempt` on the preferred way and, when that way has not answered within
    /// `hedgeDelay` or failed, on the other as well. An attempt calls `lead` once the bucket's answer is there and reads on
    /// only when it returns true: the first to ask leads, the other is cancelled. The leader's result goes back. Rounds where
    /// every way failed on the network are tried again as in `run`, the first at once.
    ///
    /// Unlike a send, a read does not wait for a check still running: the wrong way costs it `hedgeDelay` at most.
    func read<T: Sendable>(_ attempt: @escaping @Sendable (Way, @escaping @Sendable () -> Bool) async throws -> T, status: (T) -> Int) async throws -> T {
        recheckIfDue()
        let delays = retryDelays.isEmpty ? [] : [0.3] + retryDelays
        var round = 0
        while true {
            do { return try await hedged(attempt, status: status, retryLater: round < delays.count) } catch is RetryLater {
                try await Task.sleep(nanoseconds: UInt64(delays[round] * 1_000_000_000))
                round += 1
            }
        }
    }

    private enum ReadEvent<T: Sendable>: Sendable { case done(Way, Result<T, Error>), led(Way), hedge }

    /// Which way answered first.
    private final class Leader: @unchecked Sendable {
        private let lock = NSLock()
        private var way: Way?
        var current: Way? { lock.withLock { way } }
        func take(_ way: Way) -> Bool { lock.withLock { if self.way == nil { self.way = way }; return self.way == way } }
    }

    private func hedged<T: Sendable>(_ attempt: @escaping @Sendable (Way, @escaping @Sendable () -> Bool) async throws -> T,
                                     status: (T) -> Int, retryLater: Bool) async throws -> T {
        let ways = order(), leader = Leader()
        let (events, sender) = AsyncStream<ReadEvent<T>>.makeStream()
        var tasks: [Way: Task<Void, Never>] = [:]
        func start(_ way: Way) {
            guard tasks[way] == nil else { return }
            tasks[way] = Task {
                do {
                    let value = try await attempt(way) {
                        guard leader.take(way) else { return false }
                        sender.yield(.led(way))
                        return true
                    }
                    sender.yield(.done(way, .success(value)))
                } catch { sender.yield(.done(way, .failure(error))) }
            }
        }
        let delay = hedgeDelay
        let timer = Task { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)); sender.yield(.hedge) }
        defer { timer.cancel(); tasks.values.forEach { $0.cancel() } }
        start(ways[0])
        var over: Set<Way> = [], refused: T?, last: Error?
        return try await withTaskCancellationHandler {
            for await event in events {
                switch event {
                case .hedge:
                    if leader.current == nil { ways.forEach(start) }
                case .led(let way):
                    for (other, task) in tasks where other != way { task.cancel() }
                case .done(let way, let result):
                    over.insert(way)
                    if let leading = leader.current, leading != way {
                        // The other way answered first: whatever this one brought, it was not a failure of the way. Only when
                        // the leader has failed since is the round over with this one's end.
                        if !over.contains(leading) { continue }
                    } else {
                        switch result {
                        case .success(let value):
                            guard Self.isWayStatus(status(value)) else {
                                // The way that answered is the one to ask first next time.
                                choose(way)
                                return value
                            }
                            failed(way)
                            refused = value
                        case .failure(let error):
                            try Task.checkCancellation()
                            guard Self.isWayFailure(error) else { throw error }
                            // One that broke off in the middle had answered: the next round goes on over the same way.
                            if leader.current != way { failed(way) }
                            last = error
                        }
                    }
                    if let next = ways.first(where: { !over.contains($0) }) {
                        if tasks[next] != nil, leader.current == nil { continue }
                        if leader.current == nil { start(next); continue }
                    }
                    if retryLater { throw RetryLater() }
                    if let refused { return refused }
                    throw last ?? Unreachable()
                }
            }
            throw CancellationError()
        } onCancel: { sender.finish() }
    }

    /// Every way failed on the network; another round may do better.
    private struct RetryLater: Error {}

    private func once<T>(_ attempt: (Way) async throws -> T, status: (T) -> Int, retryLater: Bool) async throws -> T {
        let ways = order()
        var lastError: Error?
        for (index, way) in ways.enumerated() {
            try Task.checkCancellation()
            let isLast = index == ways.count - 1
            do {
                let result = try await attempt(way)
                if Self.isWayStatus(status(result)) {
                    failed(way)
                    if !isLast { continue }
                    if retryLater { throw RetryLater() }
                    return result
                }
                worked(way)
                return result
            } catch let error where !(error is RetryLater) {
                if Task.isCancelled || !Self.isWayFailure(error) { throw error }
                failed(way)
                lastError = error
                if isLast {
                    if retryLater { throw RetryLater() }
                    throw error
                }
            }
        }
        throw lastError ?? Unreachable()
    }
}
