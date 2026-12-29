import XCTest
@testable import PairxChatCore

/// The choice of the way to the server: the main way (Europe, through Cloudflare) whenever traffic goes through it, the way
/// round only otherwise. The checks run in real time with short windows.
final class ServerRouteTests: XCTestCase {
    private let direct = "direct.zeyt.org", cloudflare = "api.zeyt.org"

    /// How each way answers its check, after so many seconds: the way round a plain yes or no, the main way what its read of a long
    /// answer showed. A check that outlives its timeout counts as no answer.
    private final class Network: @unchecked Sendable {
        private let lock = NSLock()
        private var _main: (TimeInterval, ServerRoute.Proof), _round: (TimeInterval, Bool)
        private var log: [String] = []
        var main: (TimeInterval, ServerRoute.Proof) { get { lock.withLock { _main } } set { lock.withLock { _main = newValue } } }
        var round: (TimeInterval, Bool) { get { lock.withLock { _round } } set { lock.withLock { _round = newValue } } }
        var asked: [URL] { lock.withLock { log.compactMap(URL.init(string:)) } }
        /// The connection opens and never carries the whole answer.
        static let stalls: (TimeInterval, ServerRoute.Proof) = (10, .proven)
        init(main: (TimeInterval, ServerRoute.Proof) = (0, .failed), round: (TimeInterval, Bool) = (0, false)) { _main = main; _round = round }
        private func wait(_ delay: TimeInterval, _ timeout: TimeInterval) async -> Bool {
            try? await Task.sleep(nanoseconds: UInt64(min(delay, timeout) * 1_000_000_000))
            return delay < timeout
        }
        func probe(_ url: URL, _ timeout: TimeInterval) async -> Bool {
            let answer = round; lock.withLock { log.append(url.absoluteString) }
            return await wait(answer.0, timeout) && answer.1
        }
        func prove(_ url: URL, _ timeout: TimeInterval) async -> ServerRoute.Proof {
            let answer = main; lock.withLock { log.append(url.absoluteString) }
            return await wait(answer.0, timeout) ? answer.1 : .failed
        }
    }
    private final class Ways: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [ServerRoute.Way] = []
        init(_ kept: ServerRoute.Way? = nil) { list = kept.map { [$0] } ?? [] }
        var all: [ServerRoute.Way] { lock.withLock { list } }
        func add(_ way: ServerRoute.Way) { lock.withLock { list.append(way) } }
        var memory: ServerRoute.Memory { ServerRoute.Memory(load: { self.all.last }, save: { self.add($0) }) }
    }
    private func route(_ network: Network, kept: ServerRoute.Way? = nil) -> (ServerRoute, Ways) {
        let route = ServerRoute(memory: Ways(kept).memory, probe: { await network.probe($0, $1) }, prove: { await network.prove($0, $1) })
        route.mainWindow = 0.3; route.mainTimeout = 0.6; route.directWindow = 0.15; route.retryDelays = []
        let seen = Ways()
        route.onChange = { seen.add($0) }
        return (route, seen)
    }
    private func pause(_ seconds: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private func host(_ route: ServerRoute) async throws -> String { try await route.send(URLRequest(url: URL(string: "https://api.zeyt.org/x")!)) { $0.url!.host! } }

    func testTheMainWayWinsWhenTrafficGoesThroughItEvenIfTheWayRoundIsFaster() async {
        let network = Network(main: (0.05, .proven), round: (0, true)), (route, seen) = route(network)
        let way = await route.check()
        XCTAssertEqual(way, .cloudflare)
        XCTAssertEqual(seen.all, [], "it started on the main way")
        func moved(_ url: String) -> String { route.url(URL(string: url)!).absoluteString }
        XCTAssertEqual(moved("https://api.zeyt.org/api/mobile/v2/me?x=1"), "https://api.zeyt.org/api/mobile/v2/me?x=1")
        XCTAssertEqual(moved("wss://api.zeyt.org/ws/chat"), "wss://api.zeyt.org/ws/chat")
        XCTAssertEqual(moved("https://direct.zeyt.org/x"), "https://api.zeyt.org/x")
        XCTAssertEqual(moved("wss://rtc.zeyt.org"), "wss://api.zeyt.org/livekit")
        XCTAssertEqual(moved("https://zeyt.me/join/abc"), "https://zeyt.me/join/abc")
        XCTAssertEqual(Set(network.asked.map(\.path)), ["/ping", "/ping/bulk"], "the main way is asked for the long answer")
    }
    func testAMainWayThatStallsGivesWayToTheWayRound() async {
        let (route, seen) = route(Network(main: Network.stalls, round: (0.02, true)))
        let way = await route.check()
        XCTAssertEqual(way, .direct); XCTAssertEqual(seen.all, [.direct])
        func moved(_ url: String) -> String { route.url(URL(string: url)!).absoluteString }
        XCTAssertEqual(moved("https://api.zeyt.org/chat/photos/1.jpg?a=1"), "https://direct.zeyt.org/chat/photos/1.jpg?a=1")
        XCTAssertEqual(moved("wss://api.zeyt.org/livekit"), "wss://direct.zeyt.org/livekit")
        XCTAssertEqual(moved("wss://rtc.zeyt.org/rtc?access_token=x"), "wss://rtc.zeyt.org/rtc?access_token=x")
        XCTAssertEqual(moved("https://media.storage.example/o"), "https://media.storage.example/o")
        var request = URLRequest(url: URL(string: "https://api.zeyt.org/x")!)
        request.setValue("Bearer t", forHTTPHeaderField: "Authorization")
        XCTAssertEqual(route.request(request).value(forHTTPHeaderField: "Authorization"), "Bearer t")
    }
    func testAMainWayThatFailsOutrightDoesNotUseUpItsWindow() async {
        let (route, _) = route(Network(main: (0, .failed), round: (0.02, true)))
        let began = Date(), way = await route.check()
        XCTAssertEqual(way, .direct); XCTAssertLessThan(Date().timeIntervalSince(began), 0.25)
    }
    func testNoNetworkKeepsTheWayItHad() async {
        for kept in [ServerRoute.Way.direct, .cloudflare] {
            let way = await route(Network(), kept: kept).0.check()
            XCTAssertEqual(way, kept)
        }
    }
    func testWhenNeitherAnswersItIsCheckedAgainShortly() async {
        let network = Network(), (route, _) = route(network)
        route.retryDelays = [0.1]
        await route.check()
        network.main = Network.stalls; network.round = (0, true)
        await pause(0.8)
        XCTAssertEqual(route.way, .direct)
    }
    func testOnTheWayRoundTheMainWayIsTriedAgainLaterAndTakesOver() async {
        let network = Network(main: Network.stalls, round: (0, true)), (route, seen) = route(network)
        let start = Date()
        await route.check(now: start)
        network.main = (0.03, .proven)
        await route.recheckIfDue(now: start.addingTimeInterval(60)); await pause(0.15)
        XCTAssertEqual(route.way, .direct, "not due yet")
        await route.recheckIfDue(now: start.addingTimeInterval(301)); await pause(0.2)
        XCTAssertEqual(route.way, .cloudflare)
        XCTAssertEqual(seen.all, [.direct, .cloudflare], "the app was told each time, and moves its socket")
        let asked = network.asked.count
        await route.recheckIfDue(now: start.addingTimeInterval(1000))
        XCTAssertEqual(network.asked.count, asked, "on the main way there is nothing to look for")
    }
    /// Every iPhone that had the app before this keeps «direct» from its last launch.
    func testAPhoneKeptOnTheWayRoundMovesToTheMainOneWithoutWaiting() async throws {
        let (route, seen) = route(Network(main: (0.15, .proven), round: (0.05, true)), kept: .direct)
        let launching = Task { await route.launch() }
        await pause(0.02)
        let began = Date(), first = try await host(route)
        XCTAssertEqual(first, direct, "left at once on the kept way")
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.1)
        _ = await launching.value; await pause(0.3)
        XCTAssertEqual(route.way, .cloudflare); XCTAssertEqual(seen.all, [.cloudflare])
    }
    func testAMainWayThatShowsItselfTooLateDoesNotTakeOver() async {
        let (route, _) = route(Network(main: (0.45, .proven), round: (0, true)), kept: .direct)
        await route.check(); await pause(0.6)
        XCTAssertEqual(route.way, .direct)
    }
    func testAServerWithoutTheCheckOfTraffic() async {
        let quick = await route(Network(main: (0, .unknown), round: (0.03, true))).0.check()
        XCTAssertEqual(quick, .direct)
        let slow = await route(Network(main: (0, .unknown), round: (0.4, true)), kept: .direct).0.check()
        XCTAssertEqual(slow, .cloudflare)
        let closed = await route(Network(main: (0, .unknown), round: (0, false)), kept: .direct).0.check()
        XCTAssertEqual(closed, .cloudflare)
    }
    func testFailuresShareACheckAndDoNotProbeAgainRightAfterIt() async {
        let network = Network(main: (0.05, .proven), round: (0.05, true)), (route, _) = route(network)
        async let a: Void = route.failed()
        async let b: Void = route.failed()
        _ = await (a, b)
        XCTAssertEqual(network.asked.count, 2)
        await route.failed(now: Date().addingTimeInterval(3))
        XCTAssertEqual(network.asked.count, 2)
        await route.failed(now: Date().addingTimeInterval(11))
        XCTAssertEqual(network.asked.count, 4)
    }
    func testSendHandsBackErrorsWithoutResending() async {
        let (route, _) = route(Network(main: (0, .proven)))
        var tries = 0
        do {
            _ = try await route.send(URLRequest(url: URL(string: "https://api.zeyt.org/x")!)) { _ -> String in tries += 1; throw URLError(.timedOut) }
            XCTFail("the error goes back")
        } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
        XCTAssertEqual(tries, 1, "sent once, never again")
    }
    func testTheFirstLaunchWaitsForTheCheckAndTheSocketToo() async throws {
        let (route, _) = route(Network(main: Network.stalls, round: (0.02, true)))
        let launching = Task { await route.launch() }
        await pause(0.02)
        await route.readyForSocket()
        XCTAssertEqual(route.way, .direct)
        let sent = try await host(route)
        XCTAssertEqual(sent, direct)
        _ = await launching.value
    }
    /// The old reconnect after a change of network: the check first, then the socket.
    func testASocketDoesNotWaitForTheCheckOfANewNetwork() async throws {
        let (route, _) = route(Network(main: (0.2, .proven), round: (0, true)), kept: .cloudflare)
        let checking = Task { await route.check() }
        await pause(0.02)
        var began = Date()
        await route.readyForSocket()
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.05)
        began = Date()
        _ = try await host(route)
        XCTAssertGreaterThan(Date().timeIntervalSince(began), 0.1, "a request does: it would hang on a way that stalls")
        _ = await checking.value
    }
    func testAStalledSocketOrAFailureAfterAnAnswerHoldsNothingUp() async throws {
        let (route, _) = route(Network(main: (0.25, .proven)), kept: .cloudflare)
        await route.launch(now: Date().addingTimeInterval(-60))
        route.answered()
        Task { await route.failed() }
        await pause(0.02)
        var began = Date()
        await route.ready()
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.1)
        await pause(0.4)
        route.stalled(now: Date().addingTimeInterval(20)); await pause(0.02)
        began = Date()
        await route.ready()
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.1)
    }
    func testOtherHostsNeverWait() async throws {
        let (route, _) = route(Network(main: Network.stalls, round: (10, true)))
        let checking = Task { await route.check() }
        await pause(0.02)
        let began = Date()
        _ = try await route.send(URLRequest(url: URL(string: "https://media.storage.example/o")!)) { $0.url!.host! }
        XCTAssertLessThan(Date().timeIntervalSince(began), 0.1)
        _ = await checking.value
    }
}
