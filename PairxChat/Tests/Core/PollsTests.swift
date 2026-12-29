import XCTest
@testable import PairxChatCore

/// Polls in the client core.
@MainActor final class PollsTests: XCTestCase {
    var store: ChatStore!

    func make() async {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false, group: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
        await waitUntil({ self.store.connected && self.store.conversations.count == 6 }, "connected")
    }
    override func tearDown() { store?.teardown(); store = nil }
    func waitUntil(_ condition: @escaping () -> Bool, _ what: String) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func testPercentsSumToAHundred() {
        func percents(_ votes: [Int]) -> [Int] { Poll(id: "p", question: "?", options: votes.map { Poll.Option(text: "\($0)", voters: $0) }).percents }
        XCTAssertEqual(percents([1, 1, 1]), [34, 33, 33])
        XCTAssertEqual(percents([2, 1]), [67, 33])
        XCTAssertEqual(percents([0, 0]), [0, 0])
        XCTAssertEqual(percents([3, 0, 0]), [100, 0, 0], "an option nobody chose never gets a remainder")
        XCTAssertEqual(percents([1, 1, 1, 1, 1, 1, 1]).reduce(0, +), 100)
    }

    func testTitlesAndCounts() {
        var poll = Poll(id: "p", question: "?", options: [Poll.Option(text: "a"), Poll.Option(text: "b")])
        XCTAssertEqual(poll.kindTitle, "Anonymous poll")
        XCTAssertEqual(poll.votersText, "No one has voted yet")
        poll.total_voters = 3; XCTAssertEqual(poll.votersText, "3 votes")
        poll.quiz = true; poll.anonymous = false; poll.total_voters = 5
        XCTAssertEqual(poll.kindTitle, "Quiz"); XCTAssertEqual(poll.votersText, "5 answers")
        poll.closed = true; XCTAssertEqual(poll.kindTitle, "Quiz closed")
    }

    func testADraftIsCheckedAsTheServerChecksIt() {
        XCTAssertEqual(PollDraft(question: " ", options: ["a", "b"]).problem, "Ask a question")
        XCTAssertEqual(PollDraft(question: "Когда?", options: ["a", " "]).problem, "Add at least two options")
        XCTAssertEqual(PollDraft(question: "Когда?", options: ["Пн", "пн"]).problem, "The options repeat")
        XCTAssertEqual(PollDraft(question: "Когда?", options: ["Пн", "Вт"], quiz: true, correct_option: -1).problem, "Mark the correct answer")
        XCTAssertNil(PollDraft(question: "Когда?", options: ["Пн", "Вт"]).problem)
        // Empty options drop out and the right answer is counted among those left; a quiz never takes several answers.
        let payload = PollDraft(question: " Когда? ", options: ["Пн", "", "Вт"], multiple: true, quiz: true, correct_option: 2, explanation: " Во вторник ").payload
        XCTAssertEqual(payload["question"] as? String, "Когда?")
        XCTAssertEqual(payload["options"] as? [String], ["Пн", "Вт"])
        XCTAssertEqual(payload["correct_option"] as? Int, 1)
        XCTAssertEqual(payload["multiple"] as? Bool, false)
        XCTAssertEqual(payload["public_voters"] as? Bool, false, "anonymous unless asked")
        XCTAssertEqual(payload["explanation"] as? String, "Во вторник")
        XCTAssertNil(PollDraft(question: "Когда?", options: ["Пн", "Вт"], correct_option: 1, explanation: "x").payload["correct_option"], "only a quiz has a right answer")
    }

    func testAPollIsSentVotedAndClosed() async {
        await make()
        store.open(id: "206")
        await waitUntil({ self.store.selected?.id == "206" && !self.store.messages.isEmpty }, "the group")
        XCTAssertTrue(store.pollsSupported)
        store.sendPoll(PollDraft(question: "Когда созвон?", options: ["Пн", "Вт", "Ср"], multiple: true))
        await waitUntil({ self.store.messages.contains { $0.poll?.question == "Когда созвон?" } }, "the poll in the chat")
        let id = store.messages.last { $0.poll != nil }!.id
        var poll: Poll { store.messages.first { $0.id == id }!.poll! }
        XCTAssertFalse(poll.results_visible, "results only after voting")
        XCTAssertEqual(poll.can_close, true)

        store.vote(id, options: [0, 1])
        await waitUntil({ poll.voted }, "the vote")
        XCTAssertTrue(poll.results_visible)
        XCTAssertEqual(poll.options.map(\.chosen), [true, true, false])
        XCTAssertEqual(poll.total_voters, 3)
        XCTAssertEqual(poll.percents.reduce(0, +), 100)
        let voters = try? await store.pollVoters(id, option: 0)
        XCTAssertEqual(voters?.users.count, 2)

        store.vote(id, options: [])
        await waitUntil({ !poll.voted }, "the vote taken back")
        XCTAssertFalse(poll.results_visible)

        store.closePoll(id)
        await waitUntil({ poll.closed }, "closed")
        XCTAssertTrue(poll.results_visible, "everyone sees the results of a closed poll")
        XCTAssertEqual(poll.kindTitle, "Poll closed")
        store.vote(id, options: [2])
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(poll.options[2].chosen, "a closed poll takes no votes")
    }

    func testAQuizIsAnsweredOnce() async {
        await make()
        store.open(id: "206")
        await waitUntil({ self.store.selected?.id == "206" && !self.store.messages.isEmpty }, "the group")
        store.sendPoll(PollDraft(question: "2 + 2?", options: ["3", "4"], quiz: true, correct_option: 1, explanation: "Арифметика"))
        await waitUntil({ self.store.messages.contains { $0.poll?.quiz == true } }, "the quiz")
        let id = store.messages.last { $0.poll != nil }!.id
        var poll: Poll { store.messages.first { $0.id == id }!.poll! }
        XCTAssertFalse(poll.options.contains { $0.correct }, "the right answer stays hidden until answered")
        XCTAssertNil(poll.explanation)
        store.vote(id, options: [0])
        await waitUntil({ poll.voted }, "answered")
        XCTAssertEqual(poll.options.map(\.correct), [false, true])
        XCTAssertEqual(poll.explanation, "Арифметика")
        store.vote(id, options: [1])
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(poll.options.map(\.chosen), [true, false], "a quiz is answered once")
    }
}
