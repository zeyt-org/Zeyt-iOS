import XCTest
@testable import PairxChatCore

final class BucketRouteTests: XCTestCase {
    private let object = "https://media.storage.example/o/ab/0123456789abcdef0123456789abcdef"
    private let query = "X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=key%2F20261121%2Fru-1%2Fs3%2Faws4_request&X-Amz-Signature=ab%2Bcd"

    private func route(way host: String = "direct.zeyt.org", memory: BucketRoute.Memory = .none,
                       probe: @escaping BucketRoute.Probe = { _, _ in true }) -> BucketRoute {
        let route = BucketRoute(memory: memory, probe: probe, move: { url in
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            parts.host = host
            return parts.url!
        })
        route.retryDelays = []
        return route
    }

    /// A kept way, as UserDefaults would keep it.
    private final class Kept: @unchecked Sendable {
        private let lock = NSLock()
        private var value: BucketRoute.Way?
        init(_ value: BucketRoute.Way? = nil) { self.value = value }
        var way: BucketRoute.Way? { lock.withLock { value } }
        var memory: BucketRoute.Memory {
            BucketRoute.Memory(load: { [self] in way }, save: { [self] way in lock.withLock { value = way } })
        }
    }

    /// The bucket's answer to the check, and which URLs were checked.
    private final class Bucket: @unchecked Sendable {
        private let lock = NSLock()
        private var answers: [Bool]
        private var log: [URL] = []
        let delay: TimeInterval
        init(_ answers: [Bool], delay: TimeInterval = 0) { self.answers = answers; self.delay = delay }
        var asked: [URL] { lock.withLock { log } }
        var probe: BucketRoute.Probe {
            { [self] url, _ in
                if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                return lock.withLock { log.append(url); return answers.count > 1 ? answers.removeFirst() : answers.first ?? false }
            }
        }
    }

    func testRelayKeepsPathAndSignedQueryByteForByte() throws {
        let link = URL(string: "\(object)?\(query)")!
        let relayed = try XCTUnwrap(route().relayed(link))
        XCTAssertEqual(relayed.absoluteString, "https://direct.zeyt.org/media-relay/o/ab/0123456789abcdef0123456789abcdef?\(query)")
    }

    func testRelayTakesTheChatsWay() throws {
        let relayed = try XCTUnwrap(route(way: "api.zeyt.org").relayed(URL(string: "\(object)?\(query)")!))
        XCTAssertEqual(relayed.host, "api.zeyt.org")
    }

    func testOnlyObjectLinksOverHTTPSAreRelayed() {
        let r = route()
        XCTAssertNil(r.relayed(URL(string: "http://127.0.0.1:9000/o/ab/0123456789abcdef0123456789abcdef?x=1")!))
        XCTAssertNil(r.relayed(URL(string: "https://media.storage.example/zeyt-media/o/ab/0123456789abcdef0123456789abcdef")!))
        XCTAssertNil(r.relayed(URL(string: "https://media.storage.example/o/ab/../../etc")!))
        XCTAssertNil(r.relayed(URL(string: "https://media.storage.example/other")!))
    }

    func testDirectFirstUntilItFailsThenRelayUntilACheckSaysOtherwise() async {
        let kept = Kept()
        let r = route(memory: kept.memory, probe: Bucket([true]).probe)
        XCTAssertEqual(r.order(), [.direct, .relay])
        r.failed(.direct)
        XCTAssertEqual(r.order(), [.relay, .direct])
        XCTAssertEqual(kept.way, .relay, "kept between launches")
        r.failed(.relay)
        XCTAssertEqual(r.order(), [.relay, .direct], "a failed relay changes nothing")
        r.connected(hosts: ["media.storage.example"])
        await r.check()?.value
        XCTAssertEqual(r.order(), [.direct, .relay])
        XCTAssertEqual(kept.way, .direct)
    }

    func testTheKeptWayIsUsedFromLaunch() {
        XCTAssertEqual(route(memory: Kept(.relay).memory).order(), [.relay, .direct])
        XCTAssertEqual(route(memory: Kept(nil).memory).order(), [.direct, .relay])
    }

    func testTheBucketIsCheckedWhenTheStorageConnects() async {
        let bucket = Bucket([false])
        let kept = Kept()
        let r = route(memory: kept.memory, probe: bucket.probe)
        r.connected(hosts: ["media.storage.example"])
        await r.ready()
        XCTAssertEqual(bucket.asked.map(\.absoluteString), ["https://media.storage.example/"])
        XCTAssertEqual(r.order(), [.relay, .direct])
        XCTAssertEqual(kept.way, .relay)
    }

    func testTheStandsLoopbackIsNotChecked() async {
        let bucket = Bucket([false])
        let r = route(probe: bucket.probe)
        r.connected(hosts: ["127.0.0.1:9000", "localhost"])
        await r.ready()
        XCTAssertTrue(bucket.asked.isEmpty)
        XCTAssertEqual(r.order(), [.direct, .relay])
    }

    func testASendWaitsForACheckAlreadyRunning() async throws {
        let bucket = Bucket([false], delay: 0.3)
        let r = route(probe: bucket.probe)
        r.connected(hosts: ["media.storage.example"])
        var tried: [BucketRoute.Way] = []
        _ = try await r.run({ way -> Int in tried.append(way); return 200 }, status: { $0 })
        XCTAssertEqual(tried, [.relay], "the file left on the way the check found, without waiting at the bucket")
    }

    func testAHangingCheckHoldsASendOnlyBriefly() async throws {
        let r = route(probe: Bucket([true], delay: 30).probe)
        r.probeTimeout = 0.2
        r.connected(hosts: ["media.storage.example"])
        let start = Date()
        _ = try await r.run({ _ -> Int in 200 }, status: { $0 })
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }

    func testOnTheRelayTheDirectWayIsLookedAtAgainEveryFewMinutes() async {
        let bucket = Bucket([false, true])
        let r = route(probe: bucket.probe)
        let start = Date()
        r.connected(hosts: ["media.storage.example"], now: start)
        await r.ready()
        XCTAssertEqual(r.way, .relay)
        r.recheckIfDue(now: start.addingTimeInterval(60))
        await r.ready()
        XCTAssertEqual(bucket.asked.count, 1, "not yet")
        r.recheckIfDue(now: start.addingTimeInterval(r.recheckInterval + 1))
        await r.ready()
        XCTAssertEqual(bucket.asked.count, 2)
        XCTAssertEqual(r.way, .direct)
    }

    func testOnTheDirectWayNothingIsRechecked() async {
        let bucket = Bucket([true])
        let r = route(probe: bucket.probe)
        let start = Date()
        r.connected(hosts: ["media.storage.example"], now: start)
        await r.ready()
        r.recheckIfDue(now: start.addingTimeInterval(3600))
        await r.ready()
        XCTAssertEqual(bucket.asked.count, 1)
    }

    func testUnreachableDirectGoesThroughTheRelay() async throws {
        let r = route()
        var tried: [BucketRoute.Way] = []
        let status = try await r.run({ way -> Int in
            tried.append(way)
            if way == .direct { throw BucketRoute.Unreachable() }
            return 200
        }, status: { $0 })
        XCTAssertEqual(status, 200)
        XCTAssertEqual(tried, [.direct, .relay])
        XCTAssertEqual(r.order(), [.relay, .direct])
    }

    func testNetworkErrorsOfTheDirectWayGoThroughTheRelay() async throws {
        for code in [URLError.Code.timedOut, .cannotConnectToHost, .networkConnectionLost, .secureConnectionFailed, .cannotFindHost] {
            let r = route()
            var tried: [BucketRoute.Way] = []
            _ = try await r.run({ way -> Int in
                tried.append(way)
                if way == .direct { throw URLError(code) }
                return 200
            }, status: { $0 })
            XCTAssertEqual(tried, [.direct, .relay], "\(code)")
        }
    }

    func testTheBucketsRefusalIsNotRetriedElsewhere() async throws {
        let r = route()
        var tried: [BucketRoute.Way] = []
        let status = try await r.run({ way -> Int in tried.append(way); return 403 }, status: { $0 })
        XCTAssertEqual(status, 403)
        XCTAssertEqual(tried, [.direct])
        XCTAssertEqual(r.order(), [.direct, .relay])
    }

    func testAWayStatusTriesTheOtherWay() async throws {
        let r = route()
        var tried: [BucketRoute.Way] = []
        let status = try await r.run({ way -> Int in tried.append(way); return way == .direct ? 503 : 200 }, status: { $0 })
        XCTAssertEqual(status, 200)
        XCTAssertEqual(tried, [.direct, .relay])
    }

    func testWhenBothFailTheLastErrorGoesBack() async {
        let r = route()
        do {
            _ = try await r.run({ way -> Int in throw way == .direct ? BucketRoute.Unreachable() : URLError(.cannotConnectToHost) }, status: { $0 })
            XCTFail("both ways failed")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cannotConnectToHost)
        }
    }

    func testOtherErrorsAreNotRetried() async {
        let r = route()
        var tried: [BucketRoute.Way] = []
        do {
            _ = try await r.run({ way -> Int in tried.append(way); throw ChatError.server(code: 0, message: "x") }, status: { $0 })
            XCTFail("thrown")
        } catch {}
        XCTAssertEqual(tried, [.direct])
    }

    func testACancelledSendTriesNothingMore() async {
        let r = route()
        let tried = Tried()
        let task = Task {
            try await r.run({ way -> Int in
                await tried.add(way)
                withUnsafeCurrentTask { $0?.cancel() }
                throw URLError(.timedOut)
            }, status: { $0 })
        }
        _ = try? await task.value
        let ways = await tried.ways
        XCTAssertEqual(ways, [.direct])
    }

    func testANetworkDropOnBothWaysIsTriedAgainAfterAPause() async throws {
        let r = route()
        r.retryDelays = [0.01, 0.01]
        var tried: [BucketRoute.Way] = []
        let status = try await r.run({ way -> Int in
            tried.append(way)
            if tried.count <= 2 { throw URLError(.networkConnectionLost) }
            return 200
        }, status: { $0 })
        XCTAssertEqual(status, 200)
        XCTAssertEqual(tried, [.direct, .relay, .relay], "the second round starts on the way now preferred")
    }

    func testRetriesEndWithTheLastError() async {
        let r = route()
        r.retryDelays = [0.01, 0.01]
        var tries = 0
        do {
            _ = try await r.run({ _ -> Int in tries += 1; throw URLError(.timedOut) }, status: { $0 })
            XCTFail("every round failed")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
        XCTAssertEqual(tries, 6, "three rounds of two ways")
    }

    func testAWayStatusOnBothWaysIsTriedAgainThenGoesBack() async throws {
        let r = route()
        r.retryDelays = [0.01]
        var tries = 0
        let status = try await r.run({ _ -> Int in tries += 1; return 502 }, status: { $0 })
        XCTAssertEqual(status, 502)
        XCTAssertEqual(tries, 4)
    }

    func testTheBucketsRefusalIsNeverRetried() async throws {
        let r = route()
        r.retryDelays = [0.01, 0.01]
        var tries = 0
        let status = try await r.run({ _ -> Int in tries += 1; return 403 }, status: { $0 })
        XCTAssertEqual(status, 403)
        XCTAssertEqual(tries, 1)
    }

    func testAHeldBackgroundUploadIsSkippedForAWhile() {
        let r = route()
        let now = Date()
        XCTAssertFalse(r.skipsBackground(now: now))
        r.backgroundHeld(now: now)
        XCTAssertTrue(r.skipsBackground(now: now.addingTimeInterval(60)))
        XCTAssertFalse(r.skipsBackground(now: now.addingTimeInterval(r.backgroundHoldFor + 1)))
    }

    private actor Tried {
        var ways: [BucketRoute.Way] = []
        func add(_ way: BucketRoute.Way) { ways.append(way) }
    }
}
