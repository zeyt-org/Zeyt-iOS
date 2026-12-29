import XCTest
@testable import PairxChatCore

/// The way through the gate of «Файлы», one at a time (FilesConnection): «Повторить» gives up the attempt under way.
@MainActor final class FilesOpeningTests: XCTestCase {
    /// An attempt held until the test lets it end.
    @MainActor private final class Held {
        var made = 0
        var current: [@MainActor () -> Bool] = []
        private var waiting: [CheckedContinuation<Void, Never>] = []
        func make(_ current: @escaping @MainActor () -> Bool) async -> Int? {
            made += 1
            let number = made
            self.current.append(current)
            await withCheckedContinuation { waiting.append($0) }
            return current() ? number : nil
        }
        func endAll() { let all = waiting; waiting = []; all.forEach { $0.resume() } }
    }

    private func settle(_ condition: () -> Bool) async {
        for _ in 0..<300 { if condition() { return }; await Task.yield(); try? await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(condition(), "asynchronous state did not settle")
    }

    func testQuestionsAskedTogetherShareOneAttempt() async {
        let opening = FilesOpening<Int>(), held = Held()
        async let a = opening.value(for: "me") { await held.make($0) }
        async let b = opening.value(for: "me") { await held.make($0) }
        await settle { held.made == 1 }
        for _ in 0..<5 { await Task.yield() }
        held.endAll()
        let (first, second) = await (a, b)
        XCTAssertEqual(held.made, 1)
        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 1)
    }

    /// «Повторить»: the attempt under way is given up — what it makes is not kept — and the next question makes a new
    /// one at once, not after the old one ends.
    func testResetStartsANewAttemptAtOnceAndTheOldOneIsNotKept() async {
        let opening = FilesOpening<Int>(), held = Held()
        async let old = opening.value(for: "me") { await held.make($0) }
        await settle { held.made == 1 }
        opening.reset()
        XCTAssertFalse(held.current[0](), "the attempt given up knows it")
        async let fresh = opening.value(for: "me") { await held.make($0) }
        await settle { held.made == 2 }
        XCTAssertTrue(held.current[1]())
        held.endAll()
        let (was, now) = await (old, fresh)
        XCTAssertNil(was, "what the given-up attempt made is not handed on")
        XCTAssertEqual(now, 2)
    }

    /// Another account: its own attempt, and the earlier account's is not kept.
    func testAnotherKeyReplacesTheAttempt() async {
        let opening = FilesOpening<Int>(), held = Held()
        async let first = opening.value(for: "a") { await held.make($0) }
        await settle { held.made == 1 }
        async let second = opening.value(for: "b") { await held.make($0) }
        await settle { held.made == 2 }
        XCTAssertFalse(held.current[0]())
        held.endAll()
        let (a, b) = await (first, second)
        XCTAssertNil(a)
        XCTAssertEqual(b, 2)
    }
}
