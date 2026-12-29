import XCTest
@testable import PairxChatCore

/// Buttons under a bot's message and its keyboard: read leniently, pressed through
/// `bot_callback`, the keyboard taken from the bot's latest message.
@MainActor final class BotButtonsTests: XCTestCase {
    var store: ChatStore!

    override func tearDown() { store?.teardown(); store = nil }

    func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 4, _ what: String) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func testButtonsAreReadLenientlyAndOnlySafeLinksOpen() throws {
        let json = """
        {"rows":[{"buttons":[{"text":"A","callback_data":"a"},{"text":"Web","url":"https://zeyt.org/x"}]},
                 {"buttons":[{"text":"Plain","url":"http://zeyt.org"},{"text":"Here","switch_inline_query_current_chat":"q"}]},
                 {"buttons":[]}, {"buttons":[{"text":"Copy","copy_text":"c"},{"text":"New"}]}]}
        """
        let keyboard = try JSONDecoder().decode(InlineKeyboard.self, from: Data(json.utf8))
        XCTAssertEqual(keyboard.rows.count, 3, "an empty row is no row")
        XCTAssertEqual(keyboard.rows[0].map(\.action), [.callback("a"), .url(URL(string: "https://zeyt.org/x")!)])
        XCTAssertEqual(keyboard.rows[1].map(\.action), [.unsupported, .switchInline("q", currentChat: true)], "http is not opened")
        XCTAssertEqual(keyboard.rows[2].map(\.action), [.copy("c"), .unsupported])
        let many = "{\"rows\":[" + Array(repeating: "{\"buttons\":[" + Array(repeating: "{\"text\":\"x\",\"callback_data\":\"x\"}", count: 8).joined(separator: ",") + "]}", count: 20).joined(separator: ",") + "]}"
        XCTAssertEqual(try JSONDecoder().decode(InlineKeyboard.self, from: Data(many.utf8)).rows.flatMap { $0 }.count, 100)

        let reply = try JSONDecoder().decode(ReplyKeyboard.self, from: Data(#"{"keyboard":{"rows":[{"buttons":[{"text":"Yes"},{"text":""}]},{"buttons":[]}],"one_time":true,"placeholder":"Pick"}}"#.utf8))
        XCTAssertEqual(reply, .keyboard(rows: [["Yes"]], persistent: false, resize: false, oneTime: true, placeholder: "Pick"))
        XCTAssertEqual(try JSONDecoder().decode(ReplyKeyboard.self, from: Data(#"{"force_reply":{}}"#.utf8)), .forceReply(placeholder: nil))
        XCTAssertEqual(try JSONDecoder().decode(ReplyKeyboard.self, from: Data(#"{"remove":true}"#.utf8)), .remove)
        let answer = try JSONDecoder().decode(BotCallbackAnswer.self, from: Data(#"{"text":"t","url":"http://evil.example"}"#.utf8))
        XCTAssertNil(answer.url, "only https from an answer")
        XCTAssertFalse(answer.show_alert)
    }

    func testABotsLinkIsReadOnTheLinksHostsOnly() {
        func parse(_ s: String) -> BotLink.Target? { BotLink.parse(URL(string: s)!) }
        XCTAssertEqual(parse("https://zeyt.me/QuizNightBot?start=ref-42_a"), .init(bot: "QuizNightBot", start: "ref-42_a"))
        XCTAssertEqual(parse("https://zeyt.org/SaveVideoBot"), .init(bot: "SaveVideoBot", start: nil))
        XCTAssertNil(parse("https://pairx.org/SaveVideoBot"), "pairx.org links no longer open in the app")
        XCTAssertEqual(parse("https://www.zeyt.org/savevideobot?start="), .init(bot: "savevideobot", start: nil), "an empty start: just the chat")
        XCTAssertEqual(parse("https://zeyt.me/QuizNightBot?start=no%20spaces")?.start, nil, "a start out of 1–64 A-Za-z0-9_- is dropped")
        XCTAssertEqual(parse("https://zeyt.me/QuizNightBot?start=" + String(repeating: "a", count: 65))?.start, nil)
        XCTAssertNil(parse("https://zeyt.me/adam"), "not a bot's name")
        XCTAssertNil(parse("https://zeyt.me/c/somebot"), "another kind of link")
        XCTAssertNil(parse("https://example.com/QuizNightBot"))
        XCTAssertNil(parse("https://zeyt.me/bot"), "too short")
        XCTAssertEqual(parse("https://zeyt.me/Bots"), .init(bot: "Bots", start: nil), "the official @Bots (ARCHITECTURE.md 4.1)")
        XCTAssertNil(parse("https://zeyt.me/robots"), "only @Bots itself goes without «bot» at the end")
    }

    func testTheDemoQuizKeepsItsKeyboardAndAnswersAButton() async throws {
        let server = DemoChatServer(empty: false, group: true, bots: true)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "buttons-test-\(UUID().uuidString)", demo: .data, dependencies: dependencies, requestTimeout: 4)
        store.setActive(true)
        await store.start()
        await waitUntil({ self.store.connected && self.store.conversations.contains { $0.id == DemoBots.quizChat } }, "list")
        store.open(id: DemoBots.quizChat)
        await waitUntil({ self.store.selected?.id == DemoBots.quizChat && !self.store.loading }, "quiz open")
        XCTAssertTrue(store.messages.isEmpty, "a bot not started yet: «Start»")
        XCTAssertNil(store.botKeyboard())

        store.send("/start")
        await waitUntil({ self.store.botKeyboard() != nil }, "the bot's keyboard")
        let (welcome, keyboard) = try XCTUnwrap(store.botKeyboard())
        guard case .keyboard(let rows, _, _, _, let placeholder) = keyboard else { return XCTFail("a keyboard") }
        XCTAssertEqual(rows, [["Start a game"], ["Rules", "Score"]])
        XCTAssertEqual(placeholder, "Pick an action")

        store.sendKeyboardButton("Start a game", of: welcome)
        await waitUntil({ self.store.messages.contains { $0.reply_markup != nil } }, "a question with buttons")
        XCTAssertNotNil(store.botKeyboard(), "a persistent keyboard stays after a press")
        let question = try XCTUnwrap(store.messages.last { $0.reply_markup != nil })
        XCTAssertEqual(question.reply_markup?.rows.flatMap { $0 }.count, 4)
        let right = try await store.botCallback(question, data: "a-jupiter")
        XCTAssertEqual(right, BotCallbackAnswer(text: "Right! Jupiter.", show_alert: true))
        let wrong = try await store.botCallback(question, data: "a-mars")
        XCTAssertFalse(wrong.show_alert)

        // A group's bots say so (Member 10, 11), and a «share» button opens another chat with the query in its field.
        let page = try await store.groupMembers("206")
        let bots = page.members.filter(\.isBot)
        XCTAssertEqual(bots.map(\.username), ["QuizNightBot", "SaveVideoBot"])
        XCTAssertEqual(bots.map(\.reads_all), [true, false])
        XCTAssertFalse(page.members.contains { !$0.isBot && $0.reads_all != nil }, "unset for people")
        let botName = await store.botUsername(of: question)
        XCTAssertEqual(botName, "QuizNightBot")
        let adam = try XCTUnwrap(store.conversations.first { $0.id == "201" })
        store.startInline(bot: "SaveVideoBot", query: "", in: adam)
        XCTAssertEqual(store.selected?.id, "201")
        XCTAssertEqual(store.drafts["201"], "@SaveVideoBot ")
        XCTAssertEqual(store.botInline.query?.bot, "SaveVideoBot")

        // A bot's link with `start`: its chat, «Начать» even with messages there, and `/start <param>` once.
        try await store.openBotLink(.init(bot: "QuizNightBot", start: "ref42"))
        await waitUntil({ self.store.selected?.id == DemoBots.quizChat && !self.store.loading }, "the bot's chat")
        XCTAssertEqual(store.botStarts[DemoBots.quizBot.id], "ref42")
        store.startBot()
        await waitUntil({ self.store.messages.contains { $0.text == "/start ref42" } }, "sent with the parameter")
        XCTAssertNil(store.botStarts[DemoBots.quizBot.id])
    }
}
