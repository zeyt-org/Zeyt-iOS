import XCTest
@testable import PairxChatCore

/// A recorded voice message: sent on release, drawn with the waveform the recorder measured.
@MainActor final class VoiceMessageTests: XCTestCase {
    var store: ChatStore!

    func make() async {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
    }
    override func tearDown() { store?.teardown(); store = nil }

    func waitUntil(_ condition: @escaping () -> Bool, _ what: String) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func testARecordedVoiceGoesOutAtOnceAndLeavesTheComposerAlone() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading && self.store.messages.count == 4 }, "history")
        store.draft("Недописанный текст")
        let file = MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "Конспект.pdf", size: 3, bytes: Data([7, 8, 9]))
        store.attach(media: file, to: "201")
        let bytes = Data([0, 1, 2, 3]), levels = VoiceWaveform.levels([0.25, 1])
        let key = store.sendVoice(bytes, duration: 4.2, waveform: levels)
        XCTAssertNotNil(key)
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.count == 5 }, "sent")
        let sent = try XCTUnwrap(store.messages.last)
        XCTAssertEqual(sent.client_message_id, key); XCTAssertEqual(sent.text, "")
        XCTAssertEqual(sent.media?.kind, .voice); XCTAssertEqual(sent.media?.metadata?.duration, 4.2)
        XCTAssertEqual(sent.media?.metadata?.waveform, levels); XCTAssertNil(sent.media?.metadata?.width)
        XCTAssertEqual(store.demoMedia?.media[sent.media!.id]?.bytes, bytes)
        XCTAssertEqual(store.drafts["201"], "Недописанный текст")
        XCTAssertEqual(store.mediaDrafts["201"]?.name, "Конспект.pdf", "what waited in the composer still waits")
    }

    func testEmptyOrOversizedRecordingsAreNotSent() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        XCTAssertNil(store.sendVoice(Data([1]), duration: 2), "no conversation is open")
        store.open(id: "201")
        await waitUntil({ !self.store.loading }, "history")
        XCTAssertNil(store.sendVoice(Data(), duration: 2))
        XCTAssertNil(store.sendVoice(Data(count: MediaLimits.voiceBytes + 1), duration: 2))
        XCTAssertTrue(store.pending.isEmpty)
    }

    func testTheWaveformIsTheServersSixtyFourLevels() {
        XCTAssertEqual(VoiceWaveform.levels([]), [])
        XCTAssertEqual(VoiceWaveform.levels([Float](repeating: 0, count: 400)), [Int](repeating: 0, count: 64))
        XCTAssertEqual(VoiceWaveform.levels([Float](repeating: 1, count: 64)), [Int](repeating: 255, count: 64))
        XCTAssertEqual(VoiceWaveform.levels([.nan, 7]), [Int](repeating: 0, count: 32) + [Int](repeating: 255, count: 32), "bounded; a short recording repeats its samples")
        // The peak of each stretch, drawn as its square root.
        let loudAtTheEnd = VoiceWaveform.levels([Float](repeating: 0, count: 126) + [0.25, 0.04])
        XCTAssertEqual(loudAtTheEnd.count, 64); XCTAssertEqual(loudAtTheEnd.last, 128); XCTAssertEqual(loudAtTheEnd.dropLast().max(), 0)
        XCTAssertEqual(VoiceWaveform.amplitude(decibels: 0), 1); XCTAssertEqual(VoiceWaveform.amplitude(decibels: -20), 0.1, accuracy: 0.0001)
        XCTAssertEqual(VoiceWaveform.amplitude(decibels: -160), 0, accuracy: 0.0001); XCTAssertEqual(VoiceWaveform.amplitude(decibels: 6), 1)
        XCTAssertEqual(VoiceWaveform.amplitude(decibels: -.infinity), 0)
    }
}
