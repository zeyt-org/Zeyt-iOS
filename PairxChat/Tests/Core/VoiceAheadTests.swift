import XCTest
@testable import PairxChatCore

final class VoiceAheadTests: XCTestCase {
    private func voice(_ id: Int, mine: Bool = false, heard: Bool = false, size: Int64 = 100_000) -> VoiceAhead.Voice {
        VoiceAhead.Voice(id: String(id), mine: mine, heard: heard, size: size)
    }

    func testTheNewestUnheardComeFirstThenTheNewestOthers() {
        let chat = [voice(1), voice(2, heard: true), voice(3, heard: true), voice(4, mine: true), voice(5), voice(6, heard: true)]
        XCTAssertEqual(VoiceAhead.opening(chat, unmetered: true), ["5", "1", "6", "3", "2"], "mine are not fetched")
        XCTAssertEqual(VoiceAhead.opening((1...20).map { voice($0) }, unmetered: true), ["20", "19", "18", "17", "16"])
        XCTAssertEqual(VoiceAhead.opening([], unmetered: true), [])
    }

    func testAMobileNetworkTakesOnlySmallUnheardOnes() {
        let chat = [voice(1), voice(2, heard: true), voice(3, size: 300_000), voice(4, size: 0), voice(5, size: 256 * 1024)]
        XCTAssertEqual(VoiceAhead.opening(chat, unmetered: false), ["5", "1"])
    }

    func testALargeOneIsLeftForItsTapAndAnUnknownSizeIsNot() {
        let chat = [voice(1, size: 2 * 1024 * 1024 + 1), voice(2, size: 0), voice(3, size: 2 * 1024 * 1024)]
        XCTAssertEqual(VoiceAhead.opening(chat, unmetered: true), ["3", "2"])
    }

    func testTheNextTwoOfTheQueue() {
        let queue = [voice(1), voice(2), voice(3, size: 3_000_000), voice(4), voice(5)]
        XCTAssertEqual(VoiceAhead.next(queue, after: "1"), ["2"], "the third is too large, and nothing further is fetched in its place")
        XCTAssertEqual(VoiceAhead.next(queue, after: "3"), ["4", "5"])
        XCTAssertEqual(VoiceAhead.next(queue, after: "5"), [])
        XCTAssertEqual(VoiceAhead.next(queue, after: "9"), [])
    }
}
