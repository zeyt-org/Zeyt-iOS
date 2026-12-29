import XCTest
@testable import PairxChatCore

/// The connection is told in the title only when a state lasts, and a pass that failed is retried, not shown.
@MainActor final class ConnectionBannerTests: XCTestCase {
    var store: ChatStore!

    func make() async {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false, group: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.bannerGrace = 0.15
        store.setActive(true)
        await store.start()
        await waitUntil({ self.store.connected && !self.store.loading }, "connected")
    }
    override func tearDown() { store?.teardown(); store = nil }
    func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 3, _ what: String) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }
    func pause(_ seconds: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    func testAWorkingChatSaysNothing() async {
        await make()
        await pause(0.3)
        XCTAssertEqual(store.banner, .none)
        XCTAssertEqual(store.error, "")
    }

    func testAFailedPassIsNotAnErrorAndShowsOnlyIfItLasts() async {
        await make()
        store.failed("Соединение прервано. Подтверждение не получено.")
        XCTAssertEqual(store.error, "", "no «нажми, чтобы повторить» for a pass")
        await pause(0.05)
        XCTAssertEqual(store.banner, .none, "inside the grace period nothing is shown")
        await waitUntil({ self.store.banner == .updating }, "«Обновление…» once it lasts")
        store.synced()
        await waitUntil({ self.store.banner == .none }, "hidden at once when it is done")
    }

    func testAFailedPassIsRetriedByItself() async {
        await make()
        store.failed("x")
        // The retry runs a full pass a second later and that pass succeeds against the demo server.
        await waitUntil({ self.store.banner == .none && self.store.syncFailures == 0 }, timeout: 4, "retried and done")
    }

    func testTheBackgroundShowsNothing() async {
        await make()
        store.setForeground(false)
        await pause(0.3)
        XCTAssertEqual(store.banner, .none)
        store.setForeground(true)
        await waitUntil({ self.store.connected }, "back")
        await pause(0.3)
        XCTAssertEqual(store.banner, .none, "a quick reconnect is not shown")
    }

    func testWithoutANetworkTheTitleWaitsForOne() async {
        await make()
        store.setNetwork(available: false)
        store.setForeground(false); store.setForeground(true)
        XCTAssertEqual(store.wantedBanner == .waitingForNetwork || store.connected, true)
        store.setNetwork(available: true)
        await waitUntil({ self.store.connected }, "reconnected when the network is back")
    }

    func testTitles() {
        XCTAssertNil(ConnectionBanner.none.title)
        XCTAssertEqual(ConnectionBanner.connecting.title, "Connecting…")
        XCTAssertEqual(ConnectionBanner.waitingForNetwork.title, "Waiting for network…")
        XCTAssertEqual(ConnectionBanner.updating.title, "Updating…")
    }
}
