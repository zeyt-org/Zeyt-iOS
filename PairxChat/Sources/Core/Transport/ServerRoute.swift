import Foundation

/// Two ways to the same server, which is in Europe: the main one through Cloudflare (`api.zeyt.org`) and a way round
/// (`direct.zeyt.org`, a relay that passes everything on to the same server), for networks the main one does not
/// get through.
///
/// The main way is used whenever traffic really goes through it, as on Android (`ServerRoute.kt`). A quick
/// answer does not show that: without a VPN, Russian providers let a connection to Cloudflare open and stall it after about
/// 16 KB. So the check of the main way reads `proofBytes` of an answer (`Hosts.proofPath`): only a way that carried them is taken
/// for working. The way round is used while the main one has not shown that, and left as soon as it has. Requests keep their
/// canonical addresses (Brand.api and the links the server hands out); `url(_:)` moves them to the chosen way when they are sent.
final class ServerRoute: @unchecked Sendable {
    /// `cloudflare` is the main way, `direct` the way round. The names are kept between launches.
    enum Way: String, Sendable { case direct, cloudflare }
    /// What the check of the main way showed.
    enum Proof: Sendable {
        /// The whole answer came: traffic goes through.
        case proven
        /// The server answered but has no such check: the way is there, whether it carries traffic is not known.
        case unknown
        /// No answer, or one that stopped on the way.
        case failed
    }
    /// Whether a full HTTPS answer came back from `url` within `timeout` seconds (a TCP connection alone proves nothing: a VPN
    /// accepts it on the phone itself).
    typealias Probe = @Sendable (_ url: URL, _ timeout: TimeInterval) async -> Bool
    typealias Prove = @Sendable (_ url: URL, _ timeout: TimeInterval) async -> Proof

    struct Hosts: Sendable {
        /// The server's names through Cloudflare: the canonical ones, which requests, tickets and links carry.
        var canonical: Set<String> = Brand.apiHosts
        /// The name Cloudflare is checked on.
        var cloudflare = "api.zeyt.org"
        /// The same server without Cloudflare.
        var direct = "direct.zeyt.org"
        /// The calls' media server; through Cloudflare its signalling goes to `cloudflare` + `mediaPath` (the server forwards it).
        var media: Set<String> = ["rtc.zeyt.org"]
        var mediaPath = "/livekit"
        var probePath = "/ping"
        /// An answer longer than `proofBytes` that no compression shortens.
        var proofPath = "/ping/bulk"
    }

    /// The way that worked last time, kept between launches: the app starts on it at once and checks in the background.
    /// Only the way is kept, never anything about the phone's networks.
    struct Memory: Sendable {
        var load: @Sendable () -> Way?
        var save: @Sendable (Way) -> Void

        static let none = Memory(load: { nil }, save: { _ in })
        static let defaults = Memory(
            load: { UserDefaults.standard.string(forKey: "zeyt.server-route.way").flatMap(Way.init(rawValue:)) },
            save: { UserDefaults.standard.set($0.rawValue, forKey: "zeyt.server-route.way") })
    }

    /// The app's route: requests, sockets and call signalling to the server go through it.
    static let shared = ServerRoute(memory: .defaults)

    /// How much of an answer the main way has to carry: well past the 16 KB a stalled connection gets.
    static let proofBytes = 48 * 1024

    let hosts: Hosts
    /// How long the main way may take to show that traffic goes through it before the way round, if that one answers, is used.
    /// The check opens a connection and reads 64 KB: well under a second on a working network.
    var mainWindow: TimeInterval = 3
    /// How long the checks of either way may run at all.
    var mainTimeout: TimeInterval = 6
    /// With a server that has no check of traffic (`Proof.unknown`), the way round is taken only when it answers this quickly.
    var directWindow: TimeInterval = 1.5
    /// While on the way round, how often to see whether the main way works again.
    var recheckInterval: TimeInterval = 300
    /// A failure checks again only this long after the last check, so a reconnecting socket does not keep probing.
    var failureInterval: TimeInterval = 10
    /// When neither way answered, the check runs again after these pauses: a VPN still starting up must not leave the app on a
    /// way that does not work until something else fails.
    var retryDelays: [TimeInterval] = [3, 10]
    /// After an answer on the current way, a failure within this long is one connection's, not the way's: the ways are checked,
    /// but nothing waits for it.
    var aliveInterval: TimeInterval = 30
    var onChange: (@Sendable (Way) -> Void)?

    private let probe: Probe
    private let prove: Prove
    private let memory: Memory
    private let lock = NSLock()
    private var current: Way = .cloudflare
    private var checking: Task<Way, Never>?
    /// Grows with every check: a late answer of an older one changes nothing (`adopt`).
    private var checks = 0
    private var checkedAt: Date?
    /// The way is known for the network the phone is on now; false from launch and after a network change or failure until a
    /// check ends.
    private var confirmed = false
    /// A way was kept from an earlier launch or chosen by a check.
    private var remembered = false
    /// Checks in a row that neither way answered.
    private var unanswered = 0
    /// When the server last answered on the current way; nil after a change of way or of network.
    private var answeredAt: Date?

    init(hosts: Hosts = Hosts(), memory: Memory = .none, probe: @escaping Probe = ServerRoute.network, prove: @escaping Prove = ServerRoute.bulk) {
        self.hosts = hosts; self.memory = memory; self.probe = probe; self.prove = prove
        if let kept = memory.load() { current = kept; remembered = true }
    }

    var way: Way { lock.withLock { current } }

    /// Checks both ways (one check at a time: callers during a check share its result) and returns the chosen one. Until it
    /// ends, new requests wait for it (`ready()`).
    @discardableResult
    func check(now: Date = Date()) async -> Way {
        // A check that began before the network changed tells of the network before: another follows it.
        let running = lock.withLock { checking != nil }
        let way = await run(now: now, unsettle: true)
        return running ? await look(now: now) : way
    }

    /// The same without holding anything up: the network may be another one, but nothing says that the way stopped working.
    @discardableResult
    func look(now: Date = Date()) async -> Way { await run(now: now, unsettle: false) }

    /// The check at launch: with a way kept from last time nothing waits for it (requests leave on that way and move if the
    /// check chooses the other); on the very first launch it decides the way as `check` does.
    @discardableResult
    func launch(now: Date = Date()) async -> Way {
        let kept = lock.withLock { () -> Bool in if remembered { confirmed = true }; return remembered }
        return await run(now: now, unsettle: !kept)
    }

    private func run(now: Date, unsettle: Bool) async -> Way {
        let task: Task<Way, Never> = lock.withLock {
            if unsettle { confirmed = false; answeredAt = nil }
            if let checking { return checking }
            checks += 1
            let id = checks
            // On the way round nothing waits for the main way's check: it takes over a moment later if it works.
            let quick = current == .direct
            let task = Task { self.settle(await self.choose(quick: quick), id: id, now: now) }
            checking = task
            return task
        }
        return await task.value
    }

    /// What a check ended with: the way (nil: neither answered), and the main way's check when it still runs.
    private struct Outcome { var way: Way?; var late: Task<Proof, Never>?; var within: TimeInterval = 0 }

    /// A check ended: its way becomes the current one. Runs once per check, whoever waits for it.
    private func settle(_ outcome: Outcome, id: Int, now: Date) -> Way {
        var retry: TimeInterval?
        let (chosen, changed): (Way, Bool) = lock.withLock {
            if checks == id { checking = nil }
            checkedAt = now
            confirmed = true
            // Neither answered (no network, or both too slow): the way it had, and another look shortly.
            let chosen = outcome.way ?? current
            if outcome.way == nil {
                if unanswered < retryDelays.count { retry = retryDelays[unanswered] }
                unanswered += 1
            } else { unanswered = 0; remembered = true }
            let changed = current != chosen
            current = chosen
            if changed { answeredAt = nil }
            return (chosen, changed)
        }
        if outcome.way != nil { memory.save(chosen) }
        if changed { onChange?(chosen) }
        if let retry {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(retry * 1_000_000_000))
                await self?.look()
            }
        }
        if let late = outcome.late {
            let within = outcome.within
            Task { [weak self] in
                // The check of the main way ends by itself; past its window it no longer counts.
                let began = Date()
                if await late.value == .proven, Date().timeIntervalSince(began) <= within { self?.adopt(.cloudflare, id: id) }
            }
        }
        return chosen
    }

    /// The main way showed that it works after its check had settled on the way round: it takes over, unless a newer check began.
    private func adopt(_ way: Way, id: Int) {
        let changed: Bool = lock.withLock {
            guard checks == id, current != way else { return false }
            current = way
            answeredAt = nil
            return true
        }
        if changed { memory.save(way); onChange?(way) }
    }

    /// Waits for a check that decides the way for this network (at launch, after a change or a failure), so that no request
    /// leaves on a way that may hang until its timeout. The check ends within `mainTimeout`; a routine one holds nothing up.
    func ready() async {
        guard let task: Task<Way, Never> = lock.withLock({ confirmed ? nil : checking }) else { return }
        _ = await task.value
    }

    /// The chat's socket waits only on the very first launch, when no way is known at all. Otherwise it opens at once on the way
    /// there is, beside the check: should the check choose the other way, `onChange` moves it. Waiting for the check first made
    /// every reconnect after a change of network that much longer.
    func readyForSocket() async {
        if lock.withLock({ remembered }) { return }
        await ready()
    }

    /// A request on the current way did not work: check again, unless a check ran moments ago.
    func failed(now: Date = Date()) async {
        let (recent, alive): (Bool, Bool) = lock.withLock {
            (checking == nil && checkedAt.map { now.timeIntervalSince($0) < failureInterval } == true,
             answeredAt.map { now.timeIntervalSince($0) < aliveInterval } == true)
        }
        if recent { return }
        // The way answered moments ago: this connection failed, not the way. Look again without holding anything up.
        await run(now: now, unsettle: !alive)
    }

    /// The server answered on the current way.
    func answered(now: Date = Date()) { lock.withLock { answeredAt = now } }

    /// A socket on the current way went silent or never opened. The ways are checked as after a failure, but nothing waits for
    /// it: a single socket often dies while its way works, and the next one should open at once.
    func stalled(now: Date = Date()) {
        let recent: Bool = lock.withLock { checking != nil || checkedAt.map { now.timeIntervalSince($0) < failureInterval } == true }
        if !recent { Task { await self.look(now: now) } }
    }

    /// Errors that say the way itself did not work, not the server's answer.
    static func isWayFailure(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        switch error.code {
        case .timedOut, .cannotConnectToHost, .networkConnectionLost, .secureConnectionFailed, .cannotFindHost, .dnsLookupFailed: return true
        default: return false
        }
    }

    /// Sends `request` on the chosen way; a failure of the way itself has the ways checked again in the background. The error
    /// still goes back to the caller: nothing is resent here (a request with an unknown outcome must not be repeated on its own).
    func send<T>(_ request: URLRequest, _ perform: (URLRequest) async throws -> T) async throws -> T {
        guard handles(request.url) else { return try await perform(request) }
        await ready()
        do {
            let answer = try await perform(self.request(request))
            answered()
            return answer
        } catch {
            if Self.isWayFailure(error) { Task { await self.failed() } }
            throw error
        }
    }

    /// While on the way round, checks again once `recheckInterval` has passed since the last check; the app calls it from a timer.
    func recheckIfDue(now: Date = Date()) async {
        let due: Bool = lock.withLock { current == .direct && (checkedAt.map { now.timeIntervalSince($0) >= recheckInterval } ?? true) }
        if due { await look(now: now) }
    }

    private enum Step: Sendable { case main(Proof), round(Bool), time }

    /// Checks both ways at once. The main way wins when it shows within `mainWindow` that traffic goes through it. Until then
    /// the way round is used if it answers: at once with `quick` (the app is on it already, so nothing waits and the main way's
    /// check goes on, `Outcome.late`), otherwise once `mainWindow` has passed.
    private func choose(quick: Bool) async -> Outcome {
        let probe = self.probe, prove = self.prove, timeout = mainTimeout
        let mainURL = probeURL(hosts.cloudflare, hosts.proofPath), roundURL = probeURL(hosts.direct, hosts.probePath)
        let (steps, out) = AsyncStream<Step>.makeStream()
        let began = Date()
        let main = Task { await prove(mainURL, timeout) }
        let round = Task { await probe(roundURL, timeout) }
        let watchers = [Task { out.yield(.main(await main.value)) }, Task { out.yield(.round(await round.value)) }]
        var timers: [Task<Void, Never>] = []
        func wake(at limit: TimeInterval) {
            let left = max(0, limit - Date().timeIntervalSince(began))
            timers.append(Task { try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)); if !Task.isCancelled { out.yield(.time) } })
        }
        var late = false
        defer {
            timers.forEach { $0.cancel() }; watchers.forEach { $0.cancel() }; out.finish()
            round.cancel()
            if !late { main.cancel() }
        }
        wake(at: mainWindow); wake(at: directWindow)
        var shown: Proof?, around: Bool?, aroundAt: TimeInterval = 0
        for await step in steps {
            let spent = Date().timeIntervalSince(began)
            switch step {
            case .main(let value): shown = value
            case .round(let value): around = value; aroundAt = spent
            case .time: break
            }
            switch (shown, around) {
            case (.proven, _): return Outcome(way: .cloudflare)
            case (.failed, let answered?): return Outcome(way: answered ? .direct : nil)
            case (.unknown, let answered?): return Outcome(way: answered && aroundAt <= directWindow ? .direct : .cloudflare)
            case (.unknown, nil) where spent >= directWindow: return Outcome(way: .cloudflare)
            case (nil, true) where quick || spent >= mainWindow:
                let within = mainWindow - spent
                late = quick && within > 0
                return Outcome(way: .direct, late: late ? main : nil, within: within)
            default: break
            }
        }
        return Outcome(way: nil)
    }

    private func probeURL(_ host: String, _ path: String) -> URL { URL(string: "https://\(host)\(path)")! }

    /// Whether `url` goes to this server, so that the route decides its way.
    func handles(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        return hosts.canonical.contains(host) || host == hosts.direct || hosts.media.contains(host)
    }

    /// `url` on the chosen way. Directly: the server's Cloudflare names become `direct`. Through Cloudflare: `direct` becomes
    /// the Cloudflare name and the media server's signalling goes through `mediaPath`. Anything else is left as it is.
    func url(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true), let host = parts.host?.lowercased() else { return url }
        switch way {
        case .direct:
            guard hosts.canonical.contains(host) else { return url }
            parts.host = hosts.direct
        case .cloudflare:
            if host == hosts.direct {
                parts.host = hosts.cloudflare
            } else if hosts.media.contains(host) {
                parts.host = hosts.cloudflare
                parts.port = nil
                parts.path = hosts.mediaPath + parts.path
            } else {
                return url
            }
        }
        return parts.url ?? url
    }

    func request(_ request: URLRequest) -> URLRequest {
        guard let original = request.url else { return request }
        var moved = request
        moved.url = url(original)
        return moved
    }

    /// Whether a plain GET came back whole in time.
    static let network: Probe = { url, timeout in
        guard let (_, status) = await fetch(url, timeout) else { return false }
        return (200..<300).contains(status)
    }

    /// Reads the whole answer at `url`: `proven` when `proofBytes` or more came in time, `unknown` when the server answered
    /// without them, `failed` when nothing came, the answer stopped on the way, or Cloudflare could not reach the server (5xx).
    static let bulk: Prove = { url, timeout in
        guard let (length, status) = await fetch(url, timeout), status < 500 else { return .failed }
        return status == 200 && length >= proofBytes ? .proven : .unknown
    }

    /// One GET on a session of its own: no cookies, no cache and no connection shared with the app's requests.
    private static func fetch(_ url: URL, _ timeout: TimeInterval) async -> (length: Int, status: Int)? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        guard let (data, response) = try? await session.data(for: request), let status = (response as? HTTPURLResponse)?.statusCode else { return nil }
        return (data.count, status)
    }
}
