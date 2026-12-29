import XCTest
@testable import PairxChatCore

/// What a call offers once nobody took it.
@MainActor final class CallAfterTests: XCTestCase {
    private func wait(_ timeout: TimeInterval = 2, until condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 2_000_000) }
    }

    private func placed(_ refusal: CallEndReason? = nil) -> (store: CallStore, service: DemoCallService) {
        let service = DemoCallService(selfID: "101", pace: refusal == nil ? 1000 : 0)
        service.refusal = refusal
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", peer: "102",
                              service: service, media: DemoCallMedia(people: [], pace: 0, service: service))
        store.linger = 0; store.busyLinger = 0; store.choiceLinger = 30
        return (store, service)
    }

    func testCallNobodyTookStaysAndOffersWhatIsNext() async {
        for reason in [CallEndReason.missed, .declined, .busy, .unavailable] {
            let (store, service) = placed(reason)
            var finished = false
            store.onFinish = { finished = true }
            store.begin()
            await wait { store.phase.ended }
            XCTAssertEqual(store.phase, .ended(reason))
            XCTAssertTrue(store.offersNext, "\(reason)")
            XCTAssertEqual(store.mayCallAgain, reason != .unavailable, "\(reason)")
            try? await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertFalse(finished, "the screen waits for the person: \(reason)")
            XCTAssertEqual(service.ended, [], "the server ended it itself")
        }
    }

    /// The ring's own time ran out here, with no word from the server.
    func testUnansweredByTheRingsTimeOffersToo() async {
        let (store, _) = placed()
        store.ringTimeout = 0.03
        store.begin()
        await wait { store.phase.ended }
        XCTAssertEqual(store.phase, .ended(.missed))
        XCTAssertTrue(store.offersNext)
    }

    /// An app that offers nothing (no `choiceLinger`) sees the screen go as before.
    func testWithoutAChoiceTheScreenGoesAsBefore() async {
        let (store, _) = placed(.declined)
        store.choiceLinger = nil
        var finished = false
        store.onFinish = { finished = true }
        store.begin()
        await wait { finished }
        XCTAssertTrue(finished)
    }

    func testHangingUpWhileItRingsClosesAsToday() async {
        let (store, _) = placed()
        var finished = false
        store.onFinish = { finished = true }
        store.begin()
        await wait { store.call != nil }
        store.hangUp()
        XCTAssertFalse(store.offersNext)
        await wait { finished }
        XCTAssertTrue(finished)
    }

    func testAnsweredBrokenAndIncomingCallsOfferNothing() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let talked = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        talked.linger = 0; talked.choiceLinger = 30
        talked.begin()
        await wait { talked.phase == .active }
        var over = talked.call!; over.state = "ended"; over.end_reason = .hangup
        service.onFrame?(CallFrame(event: "ended", call: over))
        XCTAssertTrue(talked.phase.ended)
        XCTAssertFalse(talked.offersNext)

        let (broken, refusing) = placed()
        refusing.joinRefusal = .server(code: 403, message: "No access.")
        broken.begin()
        XCTAssertFalse(broken.offersNext, "nothing is offered while it rings")
        await wait { broken.phase.ended }
        XCTAssertEqual(broken.phase, .ended(.failed))
        XCTAssertFalse(broken.offersNext)

        let call = CallInfo(id: "9", conversation_id: "201", kind: .direct, video: false, state: "ringing", created_by: "102")
        let quiet = DemoCallService(selfID: "101", pace: 0)
        let incoming = CallStore(incoming: call, title: "Elliot", avatarURL: nil, selfID: "101", service: quiet, media: DemoCallMedia(people: [], pace: 0, service: quiet))
        incoming.choiceLinger = 30
        var missed = call; missed.state = "ended"; missed.end_reason = .missed
        quiet.onFrame?(CallFrame(event: "ended", call: missed))
        XCTAssertEqual(incoming.phase, .ended(.missed))
        XCTAssertFalse(incoming.offersNext)
    }
}

final class CallPlacementTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 402, height: 874)
    private let bars = CallPlacement.Edges(top: 116, bottom: 83)
    private let small = CGSize(width: 116, height: 164)

    func testEveryCornerIsClearOfTheBars() {
        for corner in CallPlacement.Corner.allCases {
            let frame = CallPlacement.frame(small, at: corner, in: screen, taken: bars)
            XCTAssertGreaterThanOrEqual(frame.minY, 116); XCTAssertLessThanOrEqual(frame.maxY, 874 - 83)
            XCTAssertEqual(corner.isLeft ? frame.minX : screen.maxX - frame.maxX, CallPlacement.side)
            XCTAssertEqual(corner.isTop ? frame.minY - 116 : 874 - 83 - frame.maxY, CallPlacement.gap)
        }
    }

    /// The keyboard and a low window leave less room than the picture: it stays on screen and off what is written.
    func testTooLittleRoomStaysOnScreen() {
        let low = CGRect(x: 0, y: 0, width: 874, height: 402)
        for corner in CallPlacement.Corner.allCases {
            let frame = CallPlacement.frame(small, at: corner, in: low, taken: .init(top: 60, bottom: 260))
            XCTAssertGreaterThanOrEqual(frame.minY, 0)
            XCTAssertEqual(frame.maxY, max(402 - 260 - CallPlacement.gap, small.height))
        }
    }

    func testAThrowGoesToTheCornerItWasThrownAt() {
        let corner = { (x: CGFloat, y: CGFloat, vx: CGFloat, vy: CGFloat) in
            CallPlacement.corner(from: CGPoint(x: x, y: y), velocity: CGPoint(x: vx, y: vy), in: self.screen, taken: self.bars)
        }
        XCTAssertEqual(corner(300, 700, 0, 0), .bottomRight)
        XCTAssertEqual(corner(100, 200, 0, 0), .topLeft)
        XCTAssertEqual(corner(300, 700, -900, 0), .bottomLeft)
        XCTAssertEqual(corner(300, 700, 0, -1500), .topRight)
        XCTAssertEqual(corner(300, 700, -20, -30), .bottomRight, "a slow let-go stays")
    }

    func testSpringTakesTheSpeedAlongItsWay() {
        let velocity = CallPlacement.springVelocity(CGPoint(x: 500, y: -200), from: .zero, to: CGPoint(x: 100, y: 0))
        XCTAssertEqual(velocity.dx, 5); XCTAssertEqual(velocity.dy, 0)
        XCTAssertEqual(CallPlacement.springVelocity(CGPoint(x: 90000, y: 0), from: .zero, to: CGPoint(x: 10, y: 0)).dx, 30)
    }

    func testPinchTakesEitherSizeAndGivesWayPastThem() {
        XCTAssertEqual(CallPlacement.pinched(1, large: false), 1)
        XCTAssertEqual(CallPlacement.pinched(1, large: true), CallPlacement.zoom)
        XCTAssertGreaterThan(CallPlacement.pinched(0.5, large: false), 0.8)
        XCTAssertLessThanOrEqual(CallPlacement.pinched(10, large: true), CallPlacement.zoom * 1.25)
        XCTAssertTrue(CallPlacement.large(after: 1.3, velocity: 0))
        XCTAssertFalse(CallPlacement.large(after: 1.1, velocity: 0))
        XCTAssertTrue(CallPlacement.large(after: 1.1, velocity: 2))
    }

    /// The name gives way to the time: cut first, then gone.
    func testNameGivesWay() {
        let measure = { (text: String) in CGFloat(text.count) * 10 }
        XCTAssertEqual(CallPlacement.name("Anna", in: 40, measure: measure), "Anna")
        XCTAssertEqual(CallPlacement.name("Group call", in: 80, measure: measure), "Group c…")
        XCTAssertEqual(CallPlacement.name("Group call", in: 70, measure: measure), "Group…", "no space before the dots")
        XCTAssertNil(CallPlacement.name("Group call", in: 30, measure: measure))
        XCTAssertNil(CallPlacement.name("Group call", in: -5, measure: measure))
    }
}
