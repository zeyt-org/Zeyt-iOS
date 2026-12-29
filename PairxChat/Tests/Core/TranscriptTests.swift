import XCTest
@testable import PairxChatCore

private struct FakeSpeech: SpeechRecognizing {
    let run: @Sendable (URL, @escaping @Sendable (String) -> Void) async throws -> String
    func transcribe(file: URL, update: @escaping @Sendable (String) -> Void) async throws -> String { try await run(file, update) }
}

/// Lets a fake recognition go on only when the test says so.
private actor SpeechGate {
    private var open = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async { if open { return }; await withCheckedContinuation { waiters.append($0) } }
    func release() { open = true; waiters.forEach { $0.resume() }; waiters = [] }
}

/// Voice messages recognised on the device (Transcripts.swift): one at a time, kept for the account alone.
@MainActor final class TranscriptTests: XCTestCase {
    private let file: @Sendable () async throws -> URL = { URL(fileURLWithPath: "/tmp/voice.m4a") }

    private func wait(_ condition: @escaping () -> Bool, _ what: String) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), what)
    }

    func testTextGrowsIsKeptAndFolds() async {
        let storage = MemoryHistoryStorage(), gate = SpeechGate()
        let engine = FakeSpeech { _, update in
            update("Привет")
            await gate.wait()
            update("Привет, встретимся")
            return " Привет, встретимся у библиотеки. "
        }
        let transcriber = Transcriber(store: TranscriptStore(account: "a", storage: storage), engine: engine)
        transcriber.updateInterval = 0
        var changes: [String] = []
        transcriber.onChange = { changes.append($0) }
        transcriber.toggle("901", file: file)
        XCTAssertEqual(transcriber.store.transcript("901"), Transcript(text: "", running: true, expanded: true), "the shimmer shows at once")
        await wait({ transcriber.store.transcript("901")?.text == "Привет" }, "the first words")
        await gate.release()
        await wait({ transcriber.store.transcript("901")?.running == false }, "finished")
        XCTAssertEqual(transcriber.store.transcript("901"), Transcript(text: "Привет, встретимся у библиотеки.", running: false, expanded: true))
        XCTAssertTrue(changes.allSatisfy { $0 == "901" } && changes.count >= 3)

        transcriber.toggle("901", file: file)
        XCTAssertEqual(transcriber.store.transcript("901")?.expanded, false, "the button folds it away")
        // Kept for the account, folded as it was; another account does not see it.
        XCTAssertEqual(TranscriptStore(account: "a", storage: storage).transcript("901"), Transcript(text: "Привет, встретимся у библиотеки.", running: false, expanded: false))
        XCTAssertNil(TranscriptStore(account: "b", storage: storage).transcript("901"))
        LocalData.erase(account: "a", documents: FileManager.default.temporaryDirectory, history: storage)
        XCTAssertNil(TranscriptStore(account: "a", storage: storage).transcript("901"), "erased at sign-out")
    }

    func testOneAtATimeAndAFailureLetsItBeAskedAgain() async {
        let gate = SpeechGate()
        final class Order: @unchecked Sendable { var heard: [String] = []; let lock = NSLock() }
        let order = Order()
        let engine = FakeSpeech { url, _ in
            order.lock.withLock { order.heard.append(url.lastPathComponent) }
            if url.lastPathComponent == "1.m4a" { await gate.wait(); throw TranscriptionFailure.unavailable }
            return "второе"
        }
        let transcriber = Transcriber(store: TranscriptStore(account: "a", storage: MemoryHistoryStorage()), engine: engine)
        var failures: [TranscriptionFailure] = []
        transcriber.onFailure = { failures.append($0) }
        transcriber.toggle("901") { URL(fileURLWithPath: "/tmp/1.m4a") }
        transcriber.toggle("902") { URL(fileURLWithPath: "/tmp/2.m4a") }
        await wait({ order.lock.withLock { order.heard } == ["1.m4a"] }, "the first starts")
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(order.lock.withLock { order.heard }, ["1.m4a"], "the second waits")
        XCTAssertEqual(transcriber.store.transcript("902")?.running, true)
        await gate.release()
        await wait({ transcriber.store.transcript("902")?.running == false }, "the second follows")
        XCTAssertNil(transcriber.store.transcript("901"), "a failure leaves nothing to fold")
        XCTAssertEqual(failures, [.unavailable])
        XCTAssertEqual(TranscriptionFailure.unavailable.message, "Transcription isn’t available on this iPhone")
        XCTAssertEqual(transcriber.store.transcript("902")?.text, "второе")
    }

    func testClosingForgetsWhatIsStillHeard() async {
        let gate = SpeechGate()
        let engine = FakeSpeech { _, _ in await gate.wait(); try Task.checkCancellation(); return "поздно" }
        let transcriber = Transcriber(store: TranscriptStore(account: "a", storage: MemoryHistoryStorage()), engine: engine)
        var failures = 0
        transcriber.onFailure = { _ in failures += 1 }
        transcriber.toggle("901", file: file)
        transcriber.toggle("902", file: file)
        transcriber.close()
        await gate.release()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(transcriber.store.transcript("901"))
        XCTAssertNil(transcriber.store.transcript("902"))
        XCTAssertEqual(failures, 0)
        transcriber.toggle("903", file: file)
        XCTAssertNil(transcriber.store.transcript("903"), "closed for good")
    }
}
