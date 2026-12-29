import XCTest
@testable import PairxChatCore

/// «Две камеры»: the call's state, the moves between one picture and two, and the places in them.
@MainActor final class CallDualTests: XCTestCase {
    private func wait(_ timeout: TimeInterval = 5, until condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 2_000_000) }
    }

    private func call(video: Bool = true, screen: Bool = false) async -> (CallStore, DemoCallMedia) {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: true, screen: screen)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: video, selfID: "101", service: service, media: media)
        store.linger = 0
        XCTAssertFalse(store.dualOffered, "not before the call is answered")
        store.begin()
        await wait { store.phase == .active }
        return (store, media)
    }

    func testTurnsOnSwapsAndOff() async {
        let (store, media) = await call()
        XCTAssertTrue(store.dualOffered)
        store.swapDual()
        XCTAssertFalse(store.dualOn, "nothing to swap")
        store.toggleDual()
        XCTAssertEqual(store.dualLarge, .rear)
        await wait { media.dualLarge == .rear }
        XCTAssertEqual(media.dualLarge, .rear)
        store.swapDual()
        await wait { media.dualLarge == .front }
        XCTAssertEqual(media.dualLarge, .front)
        // The camera's switch does the same: there is no other camera to go to.
        store.flipCamera()
        XCTAssertEqual(store.dualLarge, .rear)
        XCTAssertTrue(store.frontCamera)
        store.toggleDual()
        await wait { media.dualLarge == nil }
        XCTAssertFalse(store.dualOn)
        XCTAssertNil(media.dualLarge)
        XCTAssertTrue(store.local.cameraOn)
    }

    func testQuickTapsEndOnTheLast() async {
        let (store, media) = await call()
        store.toggleDual(); store.swapDual(); store.toggleDual(); store.toggleDual(); store.swapDual()
        await wait { media.dualLarge == .front }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(store.dualLarge, .front)
        XCTAssertEqual(media.dualLarge, .front)
    }

    func testNotOfferedWithoutCameraOrDeviceOrUnderAScreen() async {
        let (voice, _) = await call(video: false)
        XCTAssertFalse(voice.dualOffered)
        voice.toggleDual()
        XCTAssertFalse(voice.dualOn)
        let (store, media) = await call()
        media.dualCameraSupported = false
        XCTAssertFalse(store.dualOffered)
        let (shown, _) = await call(screen: true)
        XCTAssertFalse(shown.dualOffered)
    }

    func testCameraOffAndMyScreenEndIt() async {
        let (store, media) = await call()
        store.toggleDual()
        await wait { media.dualLarge == .rear }
        store.toggleCamera()
        XCTAssertFalse(store.dualOn)
        await wait { media.dualLarge == nil }
        XCTAssertNil(media.dualLarge)
        store.toggleCamera()
        XCTAssertFalse(store.dualOn, "the camera comes back alone")
        store.toggleDual()
        await wait { media.dualLarge == .rear }
        store.toggleScreen()
        await wait { store.local.screenOn && media.dualLarge == nil }
        XCTAssertFalse(store.dualOn)
        XCTAssertNil(media.dualLarge)
        XCTAssertFalse(store.dualOffered)
        XCTAssertTrue(store.local.cameraOn)
    }

    func testThePhoneGivesItUp() async {
        let (store, media) = await call()
        store.toggleDual()
        await wait { media.dualLarge == .rear }
        media.endDual(.hot)
        XCTAssertFalse(store.dualOn)
        XCTAssertEqual(store.dualProblem, .hot)
        XCTAssertTrue(store.local.cameraOn)
        XCTAssertEqual(store.phase, .active)
        // A word that comes after it was turned off says nothing.
        store.dualProblem = nil
        media.endDual(.unavailable)
        XCTAssertNil(store.dualProblem)
        store.toggleDual()
        store.hangUp()
        XCTAssertFalse(store.dualOn)
        XCTAssertFalse(store.dualOffered)
    }

    // MARK: - The moves

    func testStageUncoversTheRearCamera() {
        var stage = CallDualStage(own: .front)
        XCTAssertTrue(stage.alone)
        XCTAssertEqual(stage.scene(at: 0, ready: false), .init(large: .front))
        stage.wanted = .dual(large: .rear)
        XCTAssertEqual(stage.scene(at: 1, ready: false), .init(large: .front), "waits for the second camera")
        // It begins with exactly the picture there was.
        XCTAssertEqual(stage.scene(at: 2, ready: true), .init(large: .rear, small: .front, growth: 1))
        let middle = stage.scene(at: 2 + CallDualStage.grow / 2, ready: true)
        XCTAssertEqual(middle.growth, 0.5, accuracy: 0.001)
        XCTAssertEqual(stage.scene(at: 3, ready: true), .init(large: .rear, small: .front))
        // A silent second camera is not shown stopped.
        XCTAssertEqual(stage.scene(at: 4, ready: false), .init(large: .front))
        XCTAssertEqual(stage.scene(at: 5, ready: true), .init(large: .rear, small: .front))
        stage.wanted = .single
        XCTAssertEqual(stage.scene(at: 6, ready: true).growth, 0)
        XCTAssertFalse(stage.alone)
        XCTAssertEqual(stage.scene(at: 7, ready: true), .init(large: .front))
        XCTAssertTrue(stage.alone)
    }

    func testStageSwapsAndPlaysAskedForChangesInTurn() {
        var stage = CallDualStage(own: .rear)
        stage.wanted = .dual(large: .rear)
        XCTAssertEqual(stage.scene(at: 0, ready: true), .init(large: .rear, small: .front, opacity: 0))
        // Asked for in the middle of the first move: it waits for its end.
        stage.wanted = .dual(large: .front)
        XCTAssertEqual(stage.scene(at: 0.1, ready: true).large, .rear)
        XCTAssertEqual(stage.scene(at: 1, ready: true), .init(large: .rear, small: .front, growth: 0))
        let grown = stage.scene(at: 1 + CallDualStage.grow * 0.999, ready: true)
        XCTAssertEqual(grown.growth, 1, accuracy: 0.001)
        let after = stage.scene(at: 1 + CallDualStage.grow + 0.0001, ready: true)
        XCTAssertEqual(after.large, .front)
        XCTAssertEqual(after.opacity, 0, accuracy: 0.01)
        XCTAssertEqual(stage.scene(at: 2, ready: true), .init(large: .front, small: .rear))
        // The second camera gone while asked to stop: over at once.
        stage.wanted = .single
        XCTAssertEqual(stage.scene(at: 3, ready: false), .init(large: .rear))
        XCTAssertTrue(stage.alone)
    }

    // MARK: - The places

    func testSmallPictureIsSeenWhereverThePictureIsCut() {
        let size = CGSize(width: 1080, height: 1920), small = CallDualLayout.small(in: size)
        XCTAssertEqual(small.width / small.height, 0.75, accuracy: 0.001)
        // A tall phone, whole height; a square tile; a 4:3 tile lying down would cut it, and no place avoids that.
        for shape in [CGSize(width: 402, height: 874), CGSize(width: 1, height: 1), CGSize(width: 108, height: 156)] {
            XCTAssertTrue(CallDualLayout.crop(size, to: shape).contains(small), "\(shape)")
        }
        XCTAssertEqual(CallDualLayout.small(in: size, growth: 0), small)
        XCTAssertEqual(CallDualLayout.small(in: size, growth: 1), CGRect(origin: .zero, size: size))
        XCTAssertEqual(CallDualLayout.radius(in: size, growth: 1), 0)
    }

    func testPlacesTurnIntoTheCamerasBuffer() {
        let upright = CGRect(x: 100, y: 200, width: 300, height: 400)
        let lying = CGSize(width: 1920, height: 1080)
        XCTAssertEqual(CallDualLayout.inBuffer(upright, buffer: lying, rotation: 90), CGRect(x: 200, y: 680, width: 400, height: 300))
        XCTAssertEqual(CallDualLayout.inBuffer(upright, buffer: lying, rotation: 270), CGRect(x: 1320, y: 100, width: 400, height: 300))
        XCTAssertEqual(CallDualLayout.inBuffer(upright, buffer: lying, rotation: 180), CGRect(x: 1520, y: 480, width: 300, height: 400))
        XCTAssertEqual(CallDualLayout.inBuffer(upright, buffer: lying, rotation: 0), upright)
        let whole = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        for rotation in [90, 270] { XCTAssertEqual(CallDualLayout.inBuffer(whole, buffer: lying, rotation: rotation), CGRect(origin: .zero, size: lying)) }
    }

    func testHeat() {
        XCTAssertEqual(CallDualHeat(.fair), .none)
        XCTAssertEqual(CallDualHeat(.serious), .slower)
        XCTAssertEqual(CallDualHeat(.critical), .stop)
        XCTAssertEqual(CallDualHeat.slower.framesPerSecond, 20)
    }
}
