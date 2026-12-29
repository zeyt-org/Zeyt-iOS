import XCTest
@testable import PairxChatCore

final class CallCryptoTests: XCTestCase {
    func testFrameKeyOpensOnlyForItsRecipient() throws {
        let alice = CallCrypto(callID: "c1", identity: "1:a"), bob = CallCrypto(callID: "c1", identity: "2:b"), eve = CallCrypto(callID: "c1", identity: "3:e")
        let box = try alice.seal(for: "2:b", publicKey: bob.publicKey)
        XCTAssertEqual(try bob.open(box, from: "1:a", publicKey: alice.publicKey, index: alice.keyIndex), alice.frameKey)
        XCTAssertThrowsError(try eve.open(box, from: "1:a", publicKey: alice.publicKey, index: alice.keyIndex))
        // Bound to the index and the call: a replayed or moved box does not open.
        XCTAssertThrowsError(try bob.open(box, from: "1:a", publicKey: alice.publicKey, index: alice.keyIndex + 1))
        let other = CallCrypto(callID: "c2", identity: "2:b")
        XCTAssertThrowsError(try other.open(box, from: "1:a", publicKey: alice.publicKey, index: alice.keyIndex))
    }

    func testRotationMovesToTheNextSlotWithANewKey() {
        var crypto = CallCrypto(callID: "c", identity: "1:a")
        let first = crypto.frameKey
        // Slots 0–7 in this build: 8–15 are the call's MLS keys.
        for expected in 1...CallCrypto.pairwiseSlots { crypto.rotate(); XCTAssertEqual(crypto.keyIndex, expected % CallCrypto.pairwiseSlots) }
        XCTAssertNotEqual(crypto.frameKey, first)
        XCTAssertEqual(crypto.frameKey.count, 32)
    }

    func testEmojiAgreeOnBothSidesAndDependOnTheKeys() {
        let a = CallCrypto(callID: "c", identity: "1:a"), b = CallCrypto(callID: "c", identity: "2:b"), m = CallCrypto(callID: "c", identity: "9:m")
        let mine = CallCrypto.emoji(callID: "c", keys: [a.publicKey, b.publicKey])
        XCTAssertEqual(mine, CallCrypto.emoji(callID: "c", keys: [b.publicKey, a.publicKey]))
        XCTAssertEqual(mine.count, 4)
        XCTAssertNotEqual(mine, CallCrypto.emoji(callID: "c", keys: [a.publicKey, m.publicKey]))
        XCTAssertEqual(Set(CallCrypto.emojiSet).count, 64)
    }

    func testBoxAttributeRoundTripRejectsOutOfRingIndexes() {
        let box = Data([1, 2, 3])
        XCTAssertEqual(CallKeyAttributes.decodeBox(CallKeyAttributes.encodeBox(index: 3, box))?.index, 3)
        XCTAssertNil(CallKeyAttributes.decodeBox("99:AQID"))
        XCTAssertNil(CallKeyAttributes.decodeBox("garbage"))
    }

    func testCallFrameDecodes() throws {
        let frame = try ChatProtocol.decode(#"{"type":"call","event":"ended","call":{"id":"7","conversation_id":"201","kind":"direct","video":true,"state":"ended","created_by":"101","end_reason":"busy"}}"#)
        guard case .call(let call) = frame else { return XCTFail("\(frame)") }
        XCTAssertEqual(call.event, "ended")
        XCTAssertEqual(call.call.end_reason, .busy)
        XCTAssertEqual(try ChatProtocol.decode(#"{"type":"call","event":"x"}"#), .unknown)
    }

    func testStatusLines() {
        XCTAssertEqual(CallText.duration(192), "3:12")
        XCTAssertEqual(CallText.duration(3792), "1:03:12")
        XCTAssertEqual(CallText.status(.outgoing, video: true, group: false, connectedFor: nil), "Video calling…")
        XCTAssertEqual(CallText.status(.ended(.hangup), video: false, group: false, connectedFor: 75), "Call ended · 1:15")
        XCTAssertEqual(CallText.status(.ended(.busy), video: false, group: false, connectedFor: nil), "Line busy")
    }
}

@MainActor final class CallStoreTests: XCTestCase {
    private func wait(_ timeout: TimeInterval = 2, until condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 2_000_000) }
    }

    func testOutgoingCallConnectsWithVerifiedKeysAndMatchingEmoji() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: true)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: true, selfID: "101", service: service, media: media)
        store.linger = 0
        store.resolve = { $0 == "102" ? CallPerson(name: "Elliot Alderson") : nil }
        store.begin()
        await wait { store.phase == .active }
        XCTAssertEqual(store.phase, .active)
        XCTAssertTrue(store.secure)
        XCTAssertEqual(store.peer?.name, "Elliot Alderson")
        XCTAssertEqual(store.peer?.cameraOn, true)
        XCTAssertNotNil(store.connectedAt)
        // The peer decrypts my media with exactly the key my frames use, and I hold the peer's.
        await wait { media.keySeenBy("102:demo") != nil }
        XCTAssertEqual(media.keySeenBy("102:demo"), media.frameKeys["101:demo"]?.key)
        XCTAssertNotNil(media.frameKeys["102:demo"])
        XCTAssertEqual(store.emoji.count, 4)
    }

    /// The media failing to connect (no route to the call server) ends the call on the server too: the
    /// other side must not keep ringing for the server's own timeout.
    func testMediaFailureEndsTheCallOnTheServer() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = FailingCallMedia()
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.linger = 0
        store.connectRetryDelay = 0.01
        store.begin()
        await wait { store.phase == .ended(.failed) && service.ended.contains("demo-call-1") }
        XCTAssertEqual(store.phase, .ended(.failed))
        XCTAssertEqual(service.ended, ["demo-call-1"])
        XCTAssertFalse(store.endedHere)
    }

    func testHangUpEndsForBothAndFinishes() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.linger = 0
        var finished = false
        store.onFinish = { finished = true }
        store.begin()
        await wait { store.phase == .active }
        store.hangUp()
        XCTAssertEqual(store.phase, .ended(.hangup))
        XCTAssertFalse(media.connected)
        await wait { finished && service.ended.contains("demo-call-1") }
        XCTAssertTrue(finished)
        XCTAssertEqual(service.ended, ["demo-call-1"])
    }

    func testInvitingSkipsWhoIsHereAlready() async throws {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .group, conversation: DemoCallService.groupConversation, title: "Друзья", avatarURL: nil, video: false,
                              selfID: "101", service: service, media: media)
        store.begin()
        await wait { store.phase == .active && store.remotes.contains { $0.userID == "102" } }
        let told = try await store.invite(["102", "101", "104", "106"])
        XCTAssertEqual(told, 2, "102 is in the video chat and 101 is me: only 104 and 106 are called")
        let none = try await store.invite(["102"])
        XCTAssertEqual(none, 0, "nobody is asked for")
    }

    func testIncomingAnsweredOnAnotherDeviceStopsRinging() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [], pace: 0, service: service)
        let call = CallInfo(id: "9", conversation_id: "201", kind: .direct, video: false, state: "ringing", created_by: "102")
        let store = CallStore(incoming: call, title: "Elliot", avatarURL: nil, selfID: "101", service: service, media: media)
        XCTAssertEqual(store.phase, .incoming)
        var accepted = call; accepted.state = "active"
        service.onFrame?(CallFrame(event: "accepted", call: accepted, session: "other"))
        XCTAssertEqual(store.phase, .ended(.answeredElsewhere))
        XCTAssertFalse(media.connected)
    }

    func testPeerSwappingItsCommitmentFailsTheCall() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.linger = 0
        store.begin()
        await wait { store.phase == .active }
        // A server in the middle replaces the peer's key after the fact.
        let forged = CallCrypto(callID: "demo-call-1", identity: "102:demo")
        media.onEvent?(.attributes(identity: "102:demo", attributes: [CallKeyAttributes.commitment: forged.commitment]))
        XCTAssertEqual(store.phase, .ended(.failed))
        XCTAssertEqual(store.status(), "Couldn’t secure the call")
    }

    /// The server adds a listener to a personal call: it follows the protocol and both sides would compute the same emoji
    /// over the three keys. The call fails instead, and the listener never gets my key.
    func testThirdDeviceInAPersonalCallFailsItWithoutAKey() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", peer: "102",
                              service: service, media: media)
        store.linger = 0
        store.begin()
        await wait { store.phase == .active }
        media.admit(.init(userID: "102", camera: false), device: "listener")
        XCTAssertEqual(store.phase, .ended(.failed))
        XCTAssertEqual(store.status(), "Couldn’t secure the call")
        XCTAssertNil(media.published[CallKeyAttributes.box(for: "102:listener")])
        XCTAssertNil(media.keySeenBy("102:listener"))
    }

    func testOnlyTheCallerTakesPartInACallIAnswer() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [], pace: 0, service: service)
        let call = CallInfo(id: "9", conversation_id: "201", kind: .direct, video: false, state: "ringing", created_by: "102")
        let store = CallStore(incoming: call, title: "Elliot", avatarURL: nil, selfID: "101", service: service, media: media)
        store.linger = 0
        store.accept()
        await wait { media.connected }
        // Someone who is not the caller is in the room first.
        media.admit(.init(userID: "103", camera: false), device: "x")
        XCTAssertEqual(store.phase, .ended(.failed))
        XCTAssertTrue(store.remotes.isEmpty)
    }

    /// The peer drops and «comes back» with another key: whoever it is, it is not the person whose key I verified.
    func testPeerReturningWithAnotherKeyFailsTheCall() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", peer: "102",
                              service: service, media: media)
        store.linger = 0
        store.begin()
        await wait { store.phase == .active }
        media.leave("102")
        XCTAssertEqual(store.phase, .reconnecting)
        media.admit(.init(userID: "102", camera: false), device: "demo")
        XCTAssertEqual(store.phase, .ended(.failed))
        XCTAssertEqual(store.status(), "The other person reconnected with new keys. Call again.")
        XCTAssertNil(media.keySeenBy("102:demo"))
    }

    /// The network went for a moment: the app comes back into the room with a new ticket and the same keys, and the call goes on
    /// with the same emoji.
    func testCallComesBackAfterTheNetworkDrops() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", peer: "102",
                              service: service, media: media)
        store.linger = 0
        store.disconnectGrace = 0.01
        store.begin()
        await wait { store.phase == .active }
        let emoji = store.emoji
        var running = store.call!; running.state = "active"
        service.known["demo-call-1"] = running
        media.drop()
        XCTAssertEqual(store.phase, .reconnecting)
        await wait { store.phase == .active }
        XCTAssertEqual(store.phase, .active)
        XCTAssertTrue(store.secure)
        XCTAssertEqual(store.emoji, emoji, "the same keys on both sides")
        XCTAssertEqual(service.ended, [], "nothing was hung up")
    }

    /// The other person dropped and their app is coming back: the call is not «going» again until they are keyed anew, even though
    /// for a moment nobody unkeyed is in the room.
    func testPeerBackAfterADropIsNotActiveBeforeTheKeys() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", peer: "102",
                              service: service, media: media)
        store.linger = 0
        store.begin()
        await wait { store.phase == .active }
        media.leave("102")
        XCTAssertEqual(store.phase, .reconnecting)
        // Back in the room, nothing published yet.
        media.onEvent?(.joined(identity: "102:demo", attributes: [:]))
        XCTAssertEqual(store.phase, .reconnecting)
        XCTAssertFalse(store.secure)
    }

    /// My network came back after the other person had left: the call waits for them as from their own drop, then ends, instead
    /// of showing «going» with nobody in it.
    func testPeerGoneWhileIWasReconnectingIsWaitedFor() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", peer: "102",
                              service: service, media: media)
        store.linger = 0
        store.peerLossTimeout = 0.05
        store.begin()
        await wait { store.phase == .active }
        media.onEvent?(.reconnecting)
        XCTAssertEqual(store.phase, .reconnecting)
        media.leave("102")
        media.onEvent?(.reconnected)
        XCTAssertEqual(store.phase, .reconnecting)
        await wait { store.phase.ended }
        XCTAssertEqual(store.phase, .ended(.hangup))
    }

    /// A moderator turned my microphone off: it stays off until a moderator gives it back, and the others are told who did it.
    func testModeratorsMuteHoldsUntilGivenBack() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [], pace: 0, service: service)
        let store = CallStore(placing: .group, conversation: "206", title: "Группа", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.begin()
        await wait { store.phase == .active }
        media.onEvent?(.microphoneAllowed(true))
        media.onEvent?(.microphoneAllowed(false))
        XCTAssertTrue(store.local.micLocked)
        XCTAssertFalse(store.local.micOn)
        store.toggleMicrophone()
        XCTAssertFalse(store.local.micOn, "only a moderator gives it back")
        await wait { media.published[CallKeyAttributes.muted] == "1" }
        XCTAssertEqual(media.published[CallKeyAttributes.muted], "1")
        media.onEvent?(.microphoneAllowed(true))
        XCTAssertFalse(store.local.micLocked)
        store.toggleMicrophone()
        XCTAssertTrue(store.local.micOn)
    }

    /// A moderator took my sound («Отключить звук»): the room no longer lets me hear, my microphone goes off and stays off, and the
    /// others are told; given back, the mark goes and the microphone may come on again.
    func testModeratorsDeafenHoldsUntilGivenBack() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [], pace: 0, service: service)
        let store = CallStore(placing: .group, conversation: "206", title: "Группа", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.begin()
        await wait { store.phase == .active }
        XCTAssertTrue(store.local.micOn)
        media.onEvent?(.soundAllowed(true))
        XCTAssertFalse(store.local.deafened, "hearing is the usual state, nothing to say")
        media.onEvent?(.soundAllowed(false))
        XCTAssertTrue(store.local.deafened)
        XCTAssertFalse(store.local.micOn)
        store.toggleMicrophone()
        XCTAssertFalse(store.local.micOn, "only a moderator gives it back")
        await wait { media.published[CallKeyAttributes.deafened] == "1" }
        XCTAssertEqual(media.published[CallKeyAttributes.deafened], "1")
        media.onEvent?(.soundAllowed(true))
        XCTAssertFalse(store.local.deafened)
        // A mark taken away goes out empty: that is how the room drops it.
        await wait { media.published[CallKeyAttributes.deafened] == "" }
        XCTAssertEqual(media.published[CallKeyAttributes.deafened], "")
        store.toggleMicrophone()
        XCTAssertTrue(store.local.micOn)
    }

    /// A moderator takes someone's sound and gives it back; where the server does not take it, nothing is sent.
    func testAModeratorDeafensSomeoneAndGivesTheSoundBack() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false), .init(userID: "103", camera: false)], pace: 0, service: service)
        let store = CallStore(placing: .group, conversation: "206", title: "Группа", avatarURL: nil, video: false, selfID: "101", canManage: true,
                              service: service, media: media)
        store.begin()
        await wait { store.remotes.count == 2 }
        guard let person = store.remotes.first(where: { $0.userID == "102" }) else { return XCTFail("nobody came") }
        store.deafen(person)
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(store.remotes.contains { $0.deafened }, "the server does not say call_deafen")
        store.canDeafen = true
        store.deafen(person)
        await wait { store.remotes.first { $0.id == person.id }?.deafened == true }
        let deafened = store.remotes.first { $0.id == person.id }
        XCTAssertEqual(deafened?.deafened, true)
        XCTAssertEqual(deafened?.micOn, false)
        store.deafen(deafened!)
        await wait { store.remotes.first { $0.id == person.id }?.deafened == false }
        XCTAssertEqual(store.remotes.first { $0.id == person.id }?.micOn, true)
    }

    /// My microphone never reached the room (refused, or the audio would not start): the button goes off, the screen is told once,
    /// and the call goes on, so I can still hear and try again.
    func testMicrophoneThatFailedShowsOffAndIsReportedOnce() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Анна", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.begin()
        await wait { store.phase == .active }
        XCTAssertTrue(store.local.micOn)
        media.onEvent?(.microphoneFailed(denied: false))
        XCTAssertFalse(store.local.micOn)
        XCTAssertEqual(store.microphoneProblem, .failed)
        XCTAssertEqual(store.phase, .active, "the call goes on")
        store.microphoneProblem = nil
        store.toggleMicrophone()
        XCTAssertTrue(store.local.micOn, "tried again")
        media.onEvent?(.microphoneFailed(denied: true))
        XCTAssertEqual(store.microphoneProblem, .denied)
    }

    /// Someone shows a screen: they are a presenter while they do, the camera aside; mine is on only once the room says so.
    func testShownScreensAreToldApartFromCameras() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: true, screen: true), .init(userID: "103", camera: false)], pace: 0, service: service)
        let store = CallStore(placing: .group, conversation: "206", title: "Группа", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.linger = 0
        store.begin()
        await wait { store.remotes.count == 2 && store.phase == .active }
        XCTAssertEqual(store.presenters.map(\.userID), ["102"])
        XCTAssertEqual(store.presenters.first?.cameraOn, true, "the camera stays beside the screen")
        // A moderator's mute changes the microphone alone.
        media.muteRemote("102:demo")
        XCTAssertEqual(store.presenters.map(\.userID), ["102"])
        media.showRemote("103:demo", true)
        XCTAssertEqual(store.presenters.map(\.userID), ["102", "103"])
        media.showRemote("102:demo", false)
        XCTAssertEqual(store.presenters.map(\.userID), ["103"])

        XCTAssertFalse(store.local.screenOn)
        store.toggleScreen()
        await wait { store.local.screenOn }
        XCTAssertTrue(store.local.screenOn)
        XCTAssertTrue(store.local.micOn, "showing the screen leaves the microphone as it was")
        XCTAssertFalse(store.presenters.contains { $0.isLocal }, "my own screen is not shown to me")
        store.toggleScreen()
        await wait { !store.local.screenOn }
        XCTAssertFalse(store.local.screenOn)

        // A voice room without «Видео» shows no screen either.
        store.mayShow = false
        store.toggleScreen()
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertFalse(store.local.screenOn)

        store.hangUp()
        await wait { store.phase.ended }
        XCTAssertTrue(store.presenters.isEmpty)
    }

    func testRevealedKeyNotMatchingTheCommitmentIsRefused() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [], pace: 0, service: service)
        let store = CallStore(placing: .group, conversation: "206", title: "Группа", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.linger = 0
        store.begin()
        await wait { store.phase == .active }
        let honest = CallCrypto(callID: "demo-call-1", identity: "103:x"), other = CallCrypto(callID: "demo-call-1", identity: "103:x")
        media.onEvent?(.joined(identity: "103:x", attributes: [CallKeyAttributes.commitment: honest.commitment]))
        media.onEvent?(.attributes(identity: "103:x", attributes: [CallKeyAttributes.commitment: honest.commitment,
                                                                   CallKeyAttributes.publicKey: other.publicKey.base64EncodedString()]))
        XCTAssertEqual(store.phase, .ended(.failed))
    }

    /// H.265 while everyone shows it, H.264 at once for one who does not, back after they left.
    func testCameraCodecFollowsWhoIsInTheRoom() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = CodecCallMedia(DemoCallMedia(people: [], pace: 0, service: service))
        let store = CallStore(placing: .group, conversation: "206", title: "Группа", avatarURL: nil, video: true, selfID: "101", service: service, media: media)
        store.keyActivationDelay = 0
        store.h265ReturnDelay = 0.3
        store.begin()
        await wait { store.phase == .active && !media.attributes.isEmpty }
        XCTAssertEqual(media.attributes[CallKeyAttributes.videoH265], "1", "said with the first key")
        // Someone who shows H.265 changes nothing; someone whose keys have not come yet neither.
        let phone = CallCrypto(callID: "demo-call-1", identity: "103:x")
        media.onEvent?(.joined(identity: "103:x", attributes: [CallKeyAttributes.commitment: phone.commitment, CallKeyAttributes.videoH265: "1"]))
        media.onEvent?(.joined(identity: "105:y", attributes: [:]))
        await wait(0.1) { false }
        XCTAssertEqual(media.codecs, [])
        // Keys without the attribute: an app that shows no H.265 (Windows, iPhone 1.0.0).
        let windows = CallCrypto(callID: "demo-call-1", identity: "104:w")
        media.onEvent?(.joined(identity: "104:w", attributes: [CallKeyAttributes.commitment: windows.commitment]))
        await wait { media.codecs == [false] }
        XCTAssertEqual(media.codecs, [false])
        // Gone and back within the delay: no switch at all.
        media.onEvent?(.left(identity: "104:w"))
        media.onEvent?(.joined(identity: "104:w", attributes: [CallKeyAttributes.commitment: windows.commitment]))
        await wait(0.6) { false }
        XCTAssertEqual(media.codecs, [false])
        // Gone for good: H.265 again after the delay.
        media.onEvent?(.left(identity: "104:w"))
        await wait { media.codecs == [false, true] }
        XCTAssertEqual(media.codecs, [false, true])
        store.hangUp()
    }

    /// The lobby's names may come after the call has begun: the people already there take them.
    func testNamesThatComeAfterThePeopleReachTheCall() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false), .init(userID: "103", camera: false)], pace: 0, service: service)
        let store = CallStore(placing: .group, conversation: "206", title: "ГР-01", avatarURL: nil, video: false, selfID: "101",
                              canManage: true, service: service, media: media)
        store.keyActivationDelay = 0
        store.begin()
        await wait { store.remotes.count == 2 }
        XCTAssertEqual(Set(store.remotes.map(\.name)), [Strings.Calls.participant])
        store.resolve = { $0 == "102" ? CallPerson(name: "Elliot Alderson", avatarURL: "data:image/jpeg;base64,AA") : nil }
        var told = 0
        store.onChange = { told += 1 }
        store.namesCame()
        XCTAssertEqual(store.remotes.first { $0.userID == "102" }?.name, "Elliot Alderson")
        XCTAssertEqual(store.remotes.first { $0.userID == "102" }?.avatarURL, "data:image/jpeg;base64,AA")
        XCTAssertEqual(store.remotes.first { $0.userID == "103" }?.name, Strings.Calls.participant)
        XCTAssertEqual(told, 1)
        store.namesCame()
        XCTAssertEqual(told, 1, "nothing new, nothing redrawn")
    }

    func testGroupRotatesTheKeyWhenSomeoneLeaves() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let people: [DemoCallMedia.Person] = [.init(userID: "102", camera: true), .init(userID: "103", camera: false), .init(userID: "104", camera: true)]
        let media = DemoCallMedia(people: people, pace: 0, service: service)
        let store = CallStore(placing: .group, conversation: "206", title: "ГР-01", avatarURL: nil, video: false, selfID: "101",
                              canManage: true, service: service, media: media)
        store.keyActivationDelay = 0
        store.begin()
        await wait { store.remotes.count == 3 && store.secure }
        XCTAssertEqual(store.phase, .active)
        XCTAssertTrue(store.secure)
        await wait { media.identities.allSatisfy { media.keySeenBy($0) == media.frameKeys["101:demo"]?.key } }
        let before = media.frameKeys["101:demo"]
        media.leave("103")
        await wait { media.frameKeys["101:demo"]?.index != before?.index }
        XCTAssertEqual(store.remotes.map(\.userID), ["102", "104"])
        XCTAssertNotEqual(media.frameKeys["101:demo"]?.key, before?.key)
        // The ones who stayed get the new key; the one who left never sees it.
        await wait { ["102:demo", "104:demo"].allSatisfy { media.keySeenBy($0) == media.frameKeys["101:demo"]?.key } }
        XCTAssertEqual(media.keySeenBy("102:demo"), media.frameKeys["101:demo"]?.key)
        XCTAssertEqual(media.keySeenBy("104:demo"), media.frameKeys["101:demo"]?.key)
        // An admin mutes a participant; leaving the video chat does not end it for others.
        store.mute(store.remotes[0])
        await wait { store.remotes[0].micOn == false }
        XCTAssertFalse(store.remotes[0].micOn)
        store.hangUp()
        XCTAssertEqual(store.phase, .ended(.hangup))
    }

    /// A group room with nobody else in it yet, and my identity there.
    private func emptyGroup() async -> (CallStore, DemoCallMedia, String) {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [], pace: 0, service: service)
        let store = CallStore(placing: .group, conversation: "206", title: "Группа", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.linger = 0; store.rotationDelay = 0; store.keyActivationDelay = 0
        store.begin()
        await wait { store.phase == .active }
        return (store, media, store.call?.id ?? "")
    }

    func testKeySealedForMyEarlierComingDoesNotEndTheGroupCall() async throws {
        let (store, media, callID) = await emptyGroup()
        let me = store.local.id
        // Someone who stayed in the room still publishes the key they sealed for me before I left and came back.
        let stayer = CallCrypto(callID: callID, identity: "103:x"), earlierMe = CallCrypto(callID: callID, identity: me)
        let stale = CallKeyAttributes.encodeBox(index: 0, try stayer.seal(for: me, publicKey: earlierMe.publicKey))
        var theirs = [CallKeyAttributes.commitment: stayer.commitment, CallKeyAttributes.publicKey: stayer.publicKey.base64EncodedString(),
                      CallKeyAttributes.box(for: me): stale]
        media.onEvent?(.joined(identity: "103:x", attributes: theirs))
        XCTAssertEqual(store.phase, .active)
        XCTAssertFalse(store.secure)
        // They see the key I have now and seal theirs for it.
        await wait { media.published[CallKeyAttributes.publicKey] != nil }
        let mine = try XCTUnwrap(Data(base64Encoded: media.published[CallKeyAttributes.publicKey] ?? ""))
        theirs[CallKeyAttributes.box(for: me)] = CallKeyAttributes.encodeBox(index: 0, try stayer.seal(for: me, publicKey: mine))
        media.onEvent?(.attributes(identity: "103:x", attributes: theirs))
        XCTAssertEqual(store.phase, .active)
        XCTAssertTrue(store.secure)
        XCTAssertEqual(media.frameKeys["103:x"]?.key, stayer.frameKey)
    }

    func testKeySealedForSomeoneWhoLeftIsTakenBack() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false), .init(userID: "103", camera: false)], pace: 0, service: service)
        let store = CallStore(placing: .group, conversation: "206", title: "Группа", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.keyActivationDelay = 0
        store.begin()
        await wait { store.remotes.count == 2 && store.secure }
        await wait { media.published[CallKeyAttributes.box(for: "103:demo")]?.isEmpty == false }
        media.leave("103")
        // Sent empty, which is how the media server forgets an attribute; left out, it would stay there for their next coming.
        await wait { media.published[CallKeyAttributes.box(for: "103:demo")] == "" }
        XCTAssertEqual(media.published[CallKeyAttributes.box(for: "103:demo")], "")
        XCTAssertEqual(media.published[CallKeyAttributes.box(for: "102:demo")]?.isEmpty, false)
    }

    func testDeviceBackInTheGroupWithNewKeysIsKeyedAnew() async throws {
        let (store, media, callID) = await emptyGroup()
        let me = store.local.id
        let first = CallCrypto(callID: callID, identity: "103:x"), second = CallCrypto(callID: callID, identity: "103:x")
        media.onEvent?(.joined(identity: "103:x", attributes: [CallKeyAttributes.commitment: first.commitment,
                                                               CallKeyAttributes.publicKey: first.publicKey.base64EncodedString()]))
        await wait { media.published[CallKeyAttributes.box(for: "103:x")]?.isEmpty == false }
        // The same device came in again and the room never showed it leaving.
        media.onEvent?(.attributes(identity: "103:x", attributes: [CallKeyAttributes.commitment: second.commitment,
                                                                   CallKeyAttributes.publicKey: second.publicKey.base64EncodedString()]))
        XCTAssertEqual(store.phase, .active)
        let mine = try XCTUnwrap(Data(base64Encoded: media.published[CallKeyAttributes.publicKey] ?? ""))
        func opened() -> Data? {
            guard let (index, box) = CallKeyAttributes.decodeBox(media.published[CallKeyAttributes.box(for: "103:x")] ?? "") else { return nil }
            return try? second.open(box, from: me, publicKey: mine, index: index)
        }
        await wait { opened() != nil && opened() == media.frameKeys[me]?.key }
        XCTAssertNotNil(opened())
        XCTAssertEqual(opened(), media.frameKeys[me]?.key)
    }

    func testOutgoingRingExpiresAsMissed() async {
        let service = DemoCallService(selfID: "101", pace: 100)
        let media = DemoCallMedia(people: [], pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.ringTimeout = 0.05
        store.begin()
        await wait { store.phase.ended }
        XCTAssertEqual(store.phase, .ended(.missed))
        XCTAssertEqual(store.status(), "No answer")
    }

    /// The caller gave up and the frame saying so never reached this phone (a dead socket): it stops ringing on its own.
    func testIncomingStopsRingingWhenNoEndArrives() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [], pace: 0, service: service)
        let call = CallInfo(id: "9", conversation_id: "201", kind: .direct, video: false, state: "ringing", created_by: "102")
        let store = CallStore(incoming: call, title: "Elliot", avatarURL: nil, selfID: "101", service: service, media: media)
        store.ringTimeout = 0.05
        await wait { store.phase.ended }
        XCTAssertEqual(store.phase, .ended(.missed))
        XCTAssertFalse(store.endedHere)
    }

    /// Answered in time, it does not stop ringing late.
    func testAnsweredIncomingIsNotMissedLater() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let call = CallInfo(id: "9", conversation_id: "201", kind: .direct, video: false, state: "ringing", created_by: "102")
        let store = CallStore(incoming: call, title: "Elliot", avatarURL: nil, selfID: "101", service: service, media: media)
        store.ringTimeout = 0.1
        store.accept()
        await wait { store.phase == .active }
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(store.phase, .active)
    }

    /// The other person is in the room but our keys never meet (an attribute lost on the way, an app stuck halfway): the call fails
    /// instead of staying on «Соединение…» for good, and the server hears it.
    func testKeysThatNeverMeetFailTheCall() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [], pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", peer: "102",
                              service: service, media: media)
        store.linger = 0
        store.keyTimeout = 0.05
        store.begin()
        await wait { media.connected }
        media.onEvent?(.joined(identity: "102:demo", attributes: [:]))
        XCTAssertEqual(store.phase, .connecting)
        await wait { store.phase.ended && service.ended.contains("demo-call-1") }
        XCTAssertEqual(store.phase, .ended(.failed))
        XCTAssertEqual(service.ended, ["demo-call-1"])
    }

    /// Keys that meet in time leave the call alone.
    func testKeysThatMeetCancelTheirTimeout() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", peer: "102",
                              service: service, media: media)
        store.linger = 0
        store.keyTimeout = 0.1
        store.begin()
        await wait { store.phase == .active }
        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(store.phase, .active)
    }

    /// My revealed key lost on its way to the media server, the SDK none the wiser: it goes out again until the peer
    /// has keyed me, and the call connects instead of failing on `keyTimeout`.
    func testKeyLostOnTheWayIsSentAgain() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let room = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let media = LossyCallMedia(room)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", peer: "102",
                              service: service, media: media)
        store.linger = 0
        store.resendInterval = 0.05
        store.begin()
        await wait { store.phase == .active }
        XCTAssertEqual(store.phase, .active)
        XCTAssertEqual(media.lost, 1)
        XCTAssertEqual(room.published[CallKeyAttributes.resend], "1")
        // Keyed: no more resends.
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(room.published[CallKeyAttributes.resend], "1")
    }

    /// The caller gave up before the push woke this phone: the frame saying so went nowhere, so the server is asked.
    func testCallCancelledBeforeThePushWokeThePhoneStopsRinging() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let call = CallInfo(id: "9", conversation_id: "201", kind: .direct, video: false, state: "ringing", created_by: "102")
        var over = call; over.state = "ended"; over.end_reason = .missed
        service.known["9"] = over
        let store = CallStore(incoming: call, title: "Elliot", avatarURL: nil, selfID: "101", service: service, media: DemoCallMedia(people: [], pace: 0, service: service))
        store.check()
        await wait { store.phase.ended }
        XCTAssertEqual(store.phase, .ended(.missed))
        XCTAssertEqual(service.asked, ["9"], "asking also tells the server the call rings here")

        // Still ringing on the server: it goes on ringing here.
        let ringing = CallStore(incoming: call, title: "Elliot", avatarURL: nil, selfID: "101", service: service, media: DemoCallMedia(people: [], pace: 0, service: service))
        service.known["9"] = call
        ringing.check()
        await wait { service.asked.count == 2 }
        XCTAssertEqual(ringing.phase, .incoming)
    }

    func testHangUpIsSentAgainWhileTheNetworkIsAway() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.linger = 0
        store.stepRetryDelay = 0.01
        store.begin()
        await wait { store.phase == .active }
        service.failingSteps = 2
        store.hangUp()
        await wait { service.ended.contains("demo-call-1") }
        XCTAssertEqual(service.ended, ["demo-call-1"])
        XCTAssertEqual(service.failingSteps, 0)
    }

    /// The server closes the room as the call ends, a moment before the frame: that is the other side hanging up, not lost network.
    func testRoomClosedAsThePeerHungUpIsNoFailure() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.linger = 0
        store.disconnectGrace = 0.01
        store.begin()
        await wait { store.phase == .active }
        var over = store.call!; over.state = "ended"; over.end_reason = .hangup
        service.known["demo-call-1"] = over
        media.onEvent?(.disconnected("Связь потеряна"))
        XCTAssertEqual(store.phase, .reconnecting)
        await wait { store.phase.ended }
        XCTAssertEqual(store.phase, .ended(.hangup))
        XCTAssertNil(store.notice)
        XCTAssertEqual(service.ended, [], "the call is over on the server already")

        // The server does not know it ended: the network is gone.
        let room = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let lost = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", service: service, media: room)
        lost.linger = 0
        lost.disconnectGrace = 0.01
        lost.begin()
        await wait { lost.phase == .active }
        room.onEvent?(.disconnected("Связь потеряна"))
        await wait { lost.phase.ended }
        XCTAssertEqual(lost.phase, .ended(.failed))
        XCTAssertEqual(lost.status(), "Связь потеряна")
    }

    /// The first `call_start` got no answer: sent again with the same key, so the server gives back one call, never two.
    func testStartSentAgainKeepsItsKey() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        service.failingStarts = 2
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", service: service, media: media)
        store.stepRetryDelay = 0.01
        store.begin()
        await wait { store.phase == .active }
        XCTAssertEqual(store.phase, .active)
        XCTAssertEqual(service.startKeys.count, 3)
        XCTAssertEqual(Set(service.startKeys).count, 1)
    }

    /// «Принять» on this phone after the call was taken on another device of mine: the call is that device's, not a failure here.
    func testCallTakenOnAnotherDeviceIsNoFailure() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        service.joinRefusal = .server(code: 409, message: "The call was answered on another device.", reason: "answered_elsewhere")
        let call = CallInfo(id: "9", conversation_id: "201", kind: .direct, video: false, state: "ringing", created_by: "102")
        let store = CallStore(incoming: call, title: "Elliot", avatarURL: nil, selfID: "101", service: service, media: DemoCallMedia(people: [], pace: 0, service: service))
        store.accept()
        await wait { store.phase.ended }
        XCTAssertEqual(store.phase, .ended(.answeredElsewhere))
        XCTAssertEqual(service.ended, [], "nothing to end on the server: the call goes on there")
    }

    /// One handshake lost as the call is answered (the network changing) is no reason to end it for both: the room is tried again.
    func testRoomThatFailedOnceIsTriedAgain() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = FlakyCallMedia(DemoCallMedia(people: [.init(userID: "102", camera: false)], answerAfter: 0, pace: 0, service: service))
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", peer: "102",
                              service: service, media: media)
        store.linger = 0
        store.connectRetryDelay = 0.01
        store.begin()
        await wait { store.phase == .active }
        XCTAssertEqual(store.phase, .active)
        XCTAssertEqual(media.tries, 2)
        XCTAssertTrue(store.secure)
        XCTAssertEqual(service.ended, [], "nothing was hung up")
    }

    /// The caller cancelled while it rang here: the call is gone at once, not after its last line (the system kept ringing meanwhile).
    func testCancelledIncomingLeavesAtOnce() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let call = CallInfo(id: "9", conversation_id: "201", kind: .direct, video: false, state: "ringing", created_by: "102")
        let store = CallStore(incoming: call, title: "Elliot", avatarURL: nil, selfID: "101", service: service, media: DemoCallMedia(people: [], pace: 0, service: service))
        store.linger = 30
        var finished = false
        store.onFinish = { finished = true }
        var ended = call; ended.state = "ended"; ended.end_reason = .missed
        service.onFrame?(CallFrame(event: "ended", call: ended, session: nil))
        XCTAssertEqual(store.phase, .ended(.missed))
        await wait { finished }
        XCTAssertTrue(finished)
    }

    /// They answered and their app died before it came into the room: the call fails here in time, and the server hears it.
    func testAnswerThatNeverComesIntoTheRoomFailsInTime() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let media = DemoCallMedia(people: [], pace: 0, service: service)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", peer: "102",
                              service: service, media: media)
        store.linger = 0
        store.answerTimeout = 0.05
        store.begin()
        await wait { media.connected }
        var accepted = store.call!; accepted.state = "active"
        service.onFrame?(CallFrame(event: "accepted", call: accepted, session: "other"))
        XCTAssertEqual(store.phase, .connecting)
        await wait { store.phase.ended && service.ended.contains("demo-call-1") }
        XCTAssertEqual(store.phase, .ended(.failed))
    }

    func testRoomThatNeverConnectsFailsInTime() async {
        let service = DemoCallService(selfID: "101", pace: 0)
        let store = CallStore(placing: .direct, conversation: "201", title: "Elliot", avatarURL: nil, video: false, selfID: "101", service: service, media: HangingCallMedia())
        store.linger = 0
        store.connectTimeout = 0.05
        store.begin()
        await wait { store.phase.ended && service.ended.contains("demo-call-1") }
        XCTAssertEqual(store.phase, .ended(.failed))
        XCTAssertEqual(service.ended, ["demo-call-1"], "the other side stops ringing")
    }
}

@MainActor final class ChatCallServiceTests: XCTestCase {
    private func until(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(2)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 2_000_000) }
    }
    private func client(_ transports: FakeTransports) -> ChatClient {
        let client = ChatClient(ticket: { ChatTicket(ticket: "t", url: URL(string: "wss://example.invalid/ws/chat")!) }, transports: transports,
                                requestTimeout: 2, handshakeTimeout: 5)
        client.delay = { _ in 0.01 }
        return client
    }

    /// A VoIP push woke the phone and the person answers while the chat socket is still connecting: the step waits for it.
    func testCallStepWaitsForTheSocket() async throws {
        let transports = FakeTransports()
        let client = client(transports)
        let service = ChatCallService(client: client, patience: 3)
        let joined = Task { try await service.join(call: "7") }
        try await Task.sleep(nanoseconds: 50_000_000)
        client.start()
        await until { transports.made.first?.sent.count == 1 }
        transports.made[0].receive(#"{"type":"ready","user_id":"101"}"#)
        await until { transports.made[0].sent.count == 2 }
        XCTAssertEqual(transports.made[0].sent[1]["op"] as? String, "call_join")
        let id = transports.made[0].sent[1]["id"] as! Int
        transports.made[0].receive(#"{"id":\#(id),"ok":true,"data":{"url":"wss://rtc.example","token":"t","identity":"101:d"}}"#)
        let join = try await joined.value
        XCTAssertEqual(join.identity, "101:d")
        client.stop()
    }

    func testCallStepGivesUpWithoutASocket() async {
        let service = ChatCallService(client: client(FakeTransports()), patience: 0.1)
        do {
            _ = try await service.join(call: "7")
            XCTFail("joined without a socket")
        } catch {
            XCTAssertEqual((error as? ChatError)?.message, "Wait for the chat to connect.")
        }
    }
}

/// Media that never connects, as a phone that cannot reach the call server.
/// A room whose connection never answers (a VPN that swallows the handshake).
@MainActor private final class HangingCallMedia: CallMedia {
    var onEvent: ((CallMediaEvent) -> Void)?
    func connect(url: String, token: String, identity: String, microphone: Bool, camera: Bool) async throws { try await Task.sleep(nanoseconds: 60_000_000_000) }
    func disconnect() {}
    func setMicrophone(_ on: Bool) async {}
    func setCamera(_ on: Bool) async {}
    func switchCamera() async {}
    func setSpeaker(_ on: Bool) {}
    func publish(attributes: [String: String]) async {}
    func setFrameKey(_ key: Data, index: Int, for identity: String) {}
}

/// A room where my first set with the public key never arrives, though `publish` returns as if it had.
@MainActor private final class LossyCallMedia: CallMedia {
    private let room: DemoCallMedia
    private(set) var lost = 0
    init(_ room: DemoCallMedia) { self.room = room }
    var onEvent: ((CallMediaEvent) -> Void)? { get { room.onEvent } set { room.onEvent = newValue } }
    func connect(url: String, token: String, identity: String, microphone: Bool, camera: Bool) async throws {
        try await room.connect(url: url, token: token, identity: identity, microphone: microphone, camera: camera)
    }
    func disconnect() { room.disconnect() }
    func setMicrophone(_ on: Bool) async { await room.setMicrophone(on) }
    func setCamera(_ on: Bool) async { await room.setCamera(on) }
    func switchCamera() async { await room.switchCamera() }
    func setSpeaker(_ on: Bool) { room.setSpeaker(on) }
    func publish(attributes: [String: String]) async {
        if lost == 0, attributes[CallKeyAttributes.publicKey] != nil { lost += 1; return }
        await room.publish(attributes: attributes)
    }
    func setFrameKey(_ key: Data, index: Int, for identity: String) { room.setFrameKey(key, index: index, for: identity) }
}

/// A room that decodes H.265 and remembers what the camera was told.
@MainActor private final class CodecCallMedia: CallMedia {
    private let room: DemoCallMedia
    private(set) var codecs: [Bool] = []
    private(set) var attributes: [String: String] = [:]
    init(_ room: DemoCallMedia) { self.room = room }
    var onEvent: ((CallMediaEvent) -> Void)? { get { room.onEvent } set { room.onEvent = newValue } }
    var decodesH265: Bool { true }
    func setCameraCodec(h265: Bool) async { codecs.append(h265) }
    func connect(url: String, token: String, identity: String, microphone: Bool, camera: Bool) async throws {
        try await room.connect(url: url, token: token, identity: identity, microphone: microphone, camera: camera)
    }
    func disconnect() { room.disconnect() }
    func setMicrophone(_ on: Bool) async { await room.setMicrophone(on) }
    func setCamera(_ on: Bool) async { await room.setCamera(on) }
    func switchCamera() async { await room.switchCamera() }
    func setSpeaker(_ on: Bool) { room.setSpeaker(on) }
    func publish(attributes: [String: String]) async { self.attributes = attributes; await room.publish(attributes: attributes) }
    func setFrameKey(_ key: Data, index: Int, for identity: String) { room.setFrameKey(key, index: index, for: identity) }
}

/// A room whose first connection fails and the next one opens.
@MainActor private final class FlakyCallMedia: CallMedia {
    private let room: DemoCallMedia
    private(set) var tries = 0
    init(_ room: DemoCallMedia) { self.room = room }
    var onEvent: ((CallMediaEvent) -> Void)? { get { room.onEvent } set { room.onEvent = newValue } }
    func connect(url: String, token: String, identity: String, microphone: Bool, camera: Bool) async throws {
        tries += 1
        if tries == 1 { throw URLError(.networkConnectionLost) }
        try await room.connect(url: url, token: token, identity: identity, microphone: microphone, camera: camera)
    }
    func disconnect() { room.disconnect() }
    func setMicrophone(_ on: Bool) async { await room.setMicrophone(on) }
    func setCamera(_ on: Bool) async { await room.setCamera(on) }
    func switchCamera() async { await room.switchCamera() }
    func setSpeaker(_ on: Bool) { room.setSpeaker(on) }
    func publish(attributes: [String: String]) async { await room.publish(attributes: attributes) }
    func setFrameKey(_ key: Data, index: Int, for identity: String) { room.setFrameKey(key, index: index, for: identity) }
}

@MainActor private final class FailingCallMedia: CallMedia {
    var onEvent: ((CallMediaEvent) -> Void)?
    func connect(url: String, token: String, identity: String, microphone: Bool, camera: Bool) async throws { throw URLError(.cannotFindHost) }
    func disconnect() {}
    func setMicrophone(_ on: Bool) async {}
    func setCamera(_ on: Bool) async {}
    func switchCamera() async {}
    func setSpeaker(_ on: Bool) {}
    func publish(attributes: [String: String]) async {}
    func setFrameKey(_ key: Data, index: Int, for identity: String) {}
}
