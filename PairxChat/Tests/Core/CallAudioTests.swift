import XCTest
@testable import PairxChatCore

final class CallAudioTests: XCTestCase {
    func testVideoTakesTheSpeakerOnlyFromTheEarpiece() {
        var wish = CallSpeakerWish()
        wish.prefer(true)
        XCTAssertTrue(wish.overrides(external: false))
        XCTAssertFalse(wish.overrides(external: true))
        wish.choose(true)
        XCTAssertTrue(wish.overrides(external: true))
        wish.choose(false)
        XCTAssertFalse(wish.overrides(external: false))
    }

    func testAHeadsetPutInTakesTheSoundAndGivesItBack() {
        // A video call on the speaker.
        var wish = CallSpeakerWish()
        wish.prefer(true)
        XCTAssertTrue(wish.follow(.speaker, cause: .deviceCame, external: true))
        XCTAssertFalse(wish.overrides(external: true))
        XCTAssertFalse(wish.follow(.bluetooth, cause: .other, external: true))
        XCTAssertTrue(wish.follow(.earpiece, cause: .deviceGone, external: false))
        XCTAssertTrue(wish.overrides(external: false))
        // A voice call: the headset gone, the talk does not go out loud, though the speaker was on before the headset.
        wish = CallSpeakerWish()
        wish.choose(true)
        XCTAssertFalse(wish.follow(.bluetooth, cause: .deviceCame, external: true))
        XCTAssertFalse(wish.follow(.earpiece, cause: .deviceGone, external: false))
        XCTAssertFalse(wish.overrides(external: false))
    }

    func testTheSystemPanelIsFollowed() {
        var wish = CallSpeakerWish()
        XCTAssertFalse(wish.follow(.speaker, cause: .other, external: true))
        XCTAssertTrue(wish.overrides(external: true), "the next activation keeps the speaker chosen there")
        XCTAssertFalse(wish.follow(.earpiece, cause: .other, external: true))
        XCTAssertFalse(wish.overrides(external: false))
        // Video, the earpiece chosen: it stays.
        wish.prefer(true)
        XCTAssertFalse(wish.follow(.earpiece, cause: .other, external: false))
        XCTAssertFalse(wish.overrides(external: false))
    }

    func testAHeadsetOnTheTableDoesNotLeaveVideoAtTheEar() {
        var wish = CallSpeakerWish()
        wish.prefer(true)
        XCTAssertFalse(wish.overrides(external: true), "left to the headset")
        XCTAssertTrue(wish.follow(.earpiece, cause: .settled, external: true), "which did not take it")
        XCTAssertTrue(wish.overrides(external: true))
        XCTAssertFalse(wish.follow(.speaker, cause: .settled, external: true))
        // Put in after all.
        XCTAssertFalse(wish.follow(.bluetooth, cause: .other, external: true))
        XCTAssertFalse(wish.overrides(external: true))
        // The speaker that could not be set is not tried for ever; the button shows the truth.
        wish.choose(true)
        XCTAssertFalse(wish.follow(.earpiece, cause: .settled, external: false))
        XCTAssertFalse(wish.overrides(external: false))
    }

    func testSymbols() {
        XCTAssertEqual(CallAudioOutput(.bluetooth, name: "AirPods Pro — Anna").symbol, "airpodspro")
        XCTAssertEqual(CallAudioOutput(.bluetooth, name: "Anna’s AirPods").symbol, "airpods")
        XCTAssertEqual(CallAudioOutput(.bluetooth, name: "AirPods Max").symbol, "airpodsmax")
        XCTAssertEqual(CallAudioOutput(.bluetooth, name: "WH-1000XM5").symbol, "headphones")
        XCTAssertFalse(CallAudioOutput(.speaker).external)
        XCTAssertTrue(CallAudioOutput(.car).external)
    }

    private func talk(_ rule: inout CallMutedTalkRule, from: TimeInterval, to: TimeInterval) {
        rule.speech(true, at: from); rule.advance(to: to); rule.speech(false, at: to)
    }

    func testMutedTalkIsSaidForSpeechNotForACough() {
        var rule = CallMutedTalkRule()
        rule.speech(true, at: 0)
        rule.advance(to: 60)
        XCTAssertFalse(rule.shown, "not muted")
        rule.muted(true, at: 100)
        talk(&rule, from: 110, to: 110.5)
        XCTAssertFalse(rule.shown)
        XCTAssertNil(rule.next)
        rule.speech(true, at: 120)
        XCTAssertEqual(rule.next ?? 0, 121.2, accuracy: 0.001)
        rule.advance(to: 121.3)
        XCTAssertTrue(rule.shown)
        rule.speech(false, at: 122)
        XCTAssertTrue(rule.shown, "a pause between words does not take it away")
        rule.advance(to: 126.4)
        XCTAssertFalse(rule.shown)
        XCTAssertNil(rule.next)
    }

    func testMutedTalkHidesOnUnmuteAndRestsBetween() {
        var rule = CallMutedTalkRule()
        rule.muted(true, at: 0)
        rule.speech(true, at: 0)
        rule.advance(to: 2)
        XCTAssertFalse(rule.shown, "the sentence one muted oneself in")
        rule.advance(to: 2.3)
        XCTAssertTrue(rule.shown)
        rule.muted(false, at: 3)
        XCTAssertFalse(rule.shown)
        rule.muted(true, at: 5)
        talk(&rule, from: 10, to: 20)
        XCTAssertFalse(rule.shown, "not twice in half a minute")
        rule.speech(true, at: 28)
        rule.advance(to: 32)
        XCTAssertFalse(rule.shown)
        rule.advance(to: 32.4)
        XCTAssertTrue(rule.shown)
    }
}

/// A room that says whether the speaker went on: with a headset it does not (CallMedia.preferSpeaker).
@MainActor final class CallSpeakerTests: XCTestCase {
    private func store(video: Bool, headset: Bool) -> CallStore {
        let service = DemoCallService(selfID: "101")
        let media = DemoCallMedia(people: [.init(userID: "102", camera: false)], service: service)
        media.headset = headset
        return CallStore(placing: .direct, conversation: "201", title: "A", avatarURL: nil, video: video, selfID: "101", peer: "102", service: service, media: media)
    }

    func testTheCameraDoesNotTakeTheSoundFromAHeadset() {
        let headset = store(video: false, headset: true)
        headset.toggleCamera()
        XCTAssertFalse(headset.speakerOn)
        let phone = store(video: false, headset: false)
        XCTAssertFalse(phone.speakerOn)
        phone.toggleCamera()
        XCTAssertTrue(phone.speakerOn)
        XCTAssertFalse(store(video: true, headset: true).speakerOn)
        XCTAssertTrue(store(video: true, headset: false).speakerOn)
    }

    func testTheStoreFollowsTheRoute() {
        let store = store(video: true, headset: false)
        var changes = 0
        store.onChange = { changes += 1 }
        store.speakerMoved(false)
        XCTAssertFalse(store.speakerOn)
        store.speakerMoved(false)
        XCTAssertEqual(changes, 1)
    }
}
