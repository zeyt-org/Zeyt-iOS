import XCTest
@testable import PairxChatCore

final class CallCaptionsTests: XCTestCase {
    func testAPhraseGrowsInPlaceAndEnds() {
        var log = CallCaptionLog()
        XCTAssertNil(log.hear("Hello", final: false, from: "a"))
        XCTAssertNil(log.hear(" Hello there", final: false, from: "a"))
        XCTAssertEqual(log.captions.map(\.text), ["Hello there"])
        let ended = log.hear("Hello there you", final: true, from: "a")
        XCTAssertEqual(ended?.text, "Hello there you")
        log.hear("Next", final: false, from: "a")
        XCTAssertEqual(log.captions.map(\.text), ["Hello there you", "Next"])
        XCTAssertEqual(log.captions.map(\.open), [false, true])
    }

    func testTwoSpeakersAtOnceKeepTheirOwnPhrases() {
        var log = CallCaptionLog()
        log.hear("one", final: false, from: "a")
        log.hear("two", final: false, from: "b")
        log.hear("one more", final: true, from: "a")
        log.hear("two more", final: false, from: "b")
        XCTAssertEqual(log.captions.map(\.text), ["one more", "two more"])
        XCTAssertEqual(log.captions.map(\.speaker), ["a", "b"])
        log.close("b")
        XCTAssertFalse(log.captions[1].open)
    }

    func testNothingHeardLeavesNoEmptyLine() {
        var log = CallCaptionLog()
        XCTAssertNil(log.hear("  ", final: true, from: "a"))
        log.hear("uh", final: false, from: "a")
        log.hear("", final: true, from: "a")
        XCTAssertTrue(log.captions.isEmpty)
    }

    func testALongCallKeepsTheLastPhrasesOnly() {
        var log = CallCaptionLog()
        for index in 0..<500 { log.hear("phrase \(index)", final: true, from: "a") }
        XCTAssertEqual(log.captions.count, CallCaptionLog.limit)
        XCTAssertEqual(log.captions.last?.text, "phrase 499")
        log.hear(String(repeating: "x", count: 5000) + "end", final: false, from: "a")
        XCTAssertEqual(log.captions.last?.text.count, CallCaptionLog.textLimit)
        XCTAssertEqual(log.captions.last?.text.hasSuffix("end"), true)
    }

    func testATranslationFindsItsPhraseOrIsLetGo() {
        var log = CallCaptionLog()
        let first = log.hear("Привет", final: true, from: "a")!
        log.translated(first.id, "Hello")
        XCTAssertEqual(log.captions[0].translation, "Hello")
        for index in 0..<20 { log.hear("\(index)", final: true, from: "a") }
        log.translated(first.id, "Hello again")
        XCTAssertFalse(log.captions.contains { $0.translation != nil })
    }

    private func steps(_ gate: inout CallCaptionGate, _ level: Float, _ seconds: Double) -> [CallCaptionGate.Step] {
        (0..<Int((seconds * 10).rounded())).map { _ in gate.step(level: level, seconds: 0.1) }
    }

    func testSilenceIsNotRecognised() {
        var gate = CallCaptionGate()
        XCTAssertEqual(Set(steps(&gate, 0.0005, 60)), [.idle])
    }

    func testAPauseEndsThePhraseOnce() {
        var gate = CallCaptionGate()
        _ = steps(&gate, 0.001, 1)
        XCTAssertEqual(Set(steps(&gate, 0.1, 2)), [.hear])
        let after = steps(&gate, 0.001, 3)
        XCTAssertEqual(after.filter { $0 == .pause }.count, 1)
        XCTAssertEqual(after.firstIndex(of: .pause), 6)
        XCTAssertEqual(after.last, .idle)
    }

    func testALongPhraseEndsAtABreath() {
        var gate = CallCaptionGate()
        _ = steps(&gate, 0.001, 1)
        XCTAssertEqual(Set(steps(&gate, 0.1, 9)), [.hear])
        XCTAssertEqual(steps(&gate, 0.001, 0.3), [.hear, .cut, .hear])
        XCTAssertTrue(gate.talking)
        XCTAssertEqual(steps(&gate, 0.1, 30).filter { $0 == .cut }.count, 1)
    }

    func testSpeechOverSteadyNoise() {
        var gate = CallCaptionGate()
        _ = steps(&gate, 0.006, 40)
        XCTAssertEqual(steps(&gate, 0.006, 5).last, .idle)
        XCTAssertEqual(steps(&gate, 0.1, 1).last, .hear)
        XCTAssertTrue(steps(&gate, 0.006, 1).contains(.pause))
    }

    func testOneLocaleForEachLanguage() {
        let supported = ["en-AU", "en-GB", "en-US", "ru-RU", "zh-CN", "zh-TW", "uk-UA", "de-AT", "de-DE"]
        XCTAssertEqual(CallCaptionLanguages.offered(supported, preferred: ["ru-KZ", "en-KZ"]), ["de_DE", "en_US", "ru_RU", "uk_UA", "zh_CN", "zh_TW"])
        XCTAssertEqual(CallCaptionLanguages.offered(supported, preferred: ["en-GB"]).first { $0.hasPrefix("en") }, "en_GB")
    }

    func testTheLanguageToStartWith() {
        let offered = ["de_DE", "en_US", "ru_RU", "uk_UA"]
        XCTAssertEqual(CallCaptionLanguages.near(offered, preferred: ["uk-UA"], interface: "ru"), ["ru_RU", "uk_UA", "en_US"])
        XCTAssertEqual(CallCaptionLanguages.start(offered, chosen: nil, preferred: [], interface: "ru"), "ru_RU")
        XCTAssertEqual(CallCaptionLanguages.start(offered, chosen: "de_DE", preferred: [], interface: "ru"), "de_DE")
        XCTAssertEqual(CallCaptionLanguages.start(offered, chosen: "xx_XX", preferred: [], interface: "ka"), "en_US")
        XCTAssertNil(CallCaptionLanguages.start([], chosen: nil, preferred: [], interface: "ru"))
    }
}
