import XCTest
@testable import PairxChatCore

/// The bots' rough edges of the iPhone pass: a protected chat's result goes once, a one-time keyboard
/// folds instead of going away, a bot's page that could not be had is not asked for on every redraw, `zeyt.me/Bots`.
@MainActor final class BotPolishTests: XCTestCase {
    var store: ChatStore!

    override func tearDown() {
        store?.teardown()
        store = nil
        ChatStore.botPageRetry = 30
    }

    func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 4, _ what: String) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func makeStore(group: Bool = false) async {
        let server = DemoChatServer(empty: false, group: group, calls: true, bots: true)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "bot-polish-\(UUID().uuidString)", demo: .data, dependencies: dependencies, requestTimeout: 4)
        store.setActive(true)
        await store.start()
        await waitUntil({ self.store.connected && !self.store.conversations.isEmpty }, "list")
    }

    func testAResultBeingPreparedForAProtectedChatGoesOnce() async throws {
        await makeStore()
        let protected = try XCTUnwrap(store.conversations.first { $0.isProtected && !$0.isGroup })
        store.open(id: protected.id)
        await waitUntil({ self.store.selected?.id == protected.id && !self.store.loading }, "protected chat open")
        store.draft("@SaveVideoBot https://v.example/clip")
        await waitUntil({ self.store.botInline.phase == .consent || self.store.botInline.phase == .results }, "asked")
        if store.botInline.phase == .consent { store.answerInlineConsent(true) }
        await waitUntil({ self.store.botInline.phase == .results }, "results")
        let video = try XCTUnwrap(store.botInline.items.first)
        XCTAssertNotNil(store.sendInlineResult(video))
        XCTAssertNil(store.sendInlineResult(video), "a second tap while it is prepared is not a second send")
        XCTAssertEqual(store.inlineTakes.count, 1)
        XCTAssertEqual(store.inlineTakes.values.first?.result, video.id)
    }

    /// The protected chat with a result of the bot being prepared; its id.
    private func prepareInProtected() async throws -> String {
        await makeStore()
        let protected = try XCTUnwrap(store.conversations.first { $0.isProtected && !$0.isGroup }).id
        store.open(id: protected)
        await waitUntil({ self.store.selected?.id == protected && !self.store.loading }, "protected chat open")
        store.draft("@SaveVideoBot https://v.example/clip")
        await waitUntil({ self.store.botInline.phase == .consent || self.store.botInline.phase == .results }, "asked")
        if store.botInline.phase == .consent { store.answerInlineConsent(true) }
        await waitUntil({ self.store.botInline.phase == .results }, "results")
        XCTAssertNotNil(store.sendInlineResult(try XCTUnwrap(store.botInline.items.first)))
        XCTAssertEqual(store.inlineTakes.count, 1)
        return protected
    }

    func testAResultSentInOneChatLeavesAQueryBegunInAnother() async throws {
        let protected = try await prepareInProtected()
        store.open(id: "202")
        await waitUntil({ self.store.selected?.id == "202" && !self.store.loading }, "another chat open")
        let text = "@SaveVideoBot https://v.example/other"
        store.draft(text)
        await waitUntil({ self.store.botInline.phase == .results }, "its own results")
        XCTAssertEqual(store.inlineTakes.count, 1, "the first chat's result is still being prepared")
        await waitUntil({ self.store.inlineTakes.isEmpty }, timeout: 8, "the first chat's result went")
        // Here nothing is lost.
        XCTAssertEqual(store.botInline.conversation, "202")
        XCTAssertEqual(store.botInline.query?.text, "https://v.example/other")
        XCTAssertEqual(store.botInline.phase, .results)
        XCTAssertFalse(store.botInline.items.isEmpty)
        XCTAssertEqual(store.drafts["202"], text)
        // There the query is spent.
        XCTAssertEqual(store.drafts[protected], "")
    }

    func testAResultSentInOneChatLeavesALinkWrittenInAnother() async throws {
        let protected = try await prepareInProtected()
        store.open(id: "202")
        await waitUntil({ self.store.selected?.id == "202" && !self.store.loading }, "another chat open")
        store.draft("look https://example.com/page")
        XCTAssertNotNil(store.composerLinkURL)
        await waitUntil({ self.store.inlineTakes.isEmpty }, timeout: 8, "the first chat's result went")
        XCTAssertEqual(store.composerLinkChat, "202"); XCTAssertNotNil(store.composerLinkURL, "its card stays")
        XCTAssertEqual(store.drafts[protected], "")
    }

    func testAResultLeavesANewQueryBegunInItsOwnChat() async throws {
        let protected = try await prepareInProtected()
        let text = "@SaveVideoBot https://v.example/next"
        store.draft(text)
        XCTAssertTrue(store.shownTakes.isEmpty, "the first query's progress is not the new one's")
        await waitUntil({ self.store.botInline.phase == .results }, "the new query's results")
        XCTAssertEqual(store.inlineTakes.count, 1, "the first result is still being prepared")
        await waitUntil({ self.store.inlineTakes.isEmpty }, timeout: 8, "the first result went")
        XCTAssertEqual(store.drafts[protected], text)
        XCTAssertEqual(store.botInline.query?.text, "https://v.example/next"); XCTAssertEqual(store.botInline.phase, .results)
        // A result of the same id can be chosen from it, and spends it.
        XCTAssertNotNil(store.sendInlineResult(try XCTUnwrap(store.botInline.items.first)))
        await waitUntil({ self.store.inlineTakes.isEmpty }, timeout: 8, "the second result went")
        XCTAssertEqual(store.drafts[protected], ""); XCTAssertNil(store.botInline.query)
    }

    func testAResultLeavesWordsWrittenInItsOwnChatMeanwhile() async throws {
        let protected = try await prepareInProtected()
        store.draft("on my way")
        await waitUntil({ self.store.inlineTakes.isEmpty }, timeout: 8, "the result went")
        XCTAssertEqual(store.drafts[protected], "on my way")
    }

    func testAResultSentInTheOpenChatSpendsItsQuery() async throws {
        let protected = try await prepareInProtected()
        await waitUntil({ self.store.inlineTakes.isEmpty }, timeout: 8, "the result went")
        XCTAssertNil(store.botInline.query); XCTAssertEqual(store.botInline.phase, .idle)
        XCTAssertEqual(store.drafts[protected], "")
    }

    func testAOneTimeKeyboardFoldsAfterAPressAndStaysBehindItsButton() async throws {
        await makeStore(group: true)
        store.open(id: DemoBots.quizChat)
        await waitUntil({ self.store.selected?.id == DemoBots.quizChat && !self.store.loading }, "quiz open")
        store.send("/start")
        await waitUntil({ self.store.botKeyboard() != nil }, "the bot's keyboard")
        let (welcome, _) = try XCTUnwrap(store.botKeyboard())
        // The demonstration's keyboard is persistent: made one-time here, as a bot's `one_time_keyboard`.
        let index = try XCTUnwrap(store.messages.firstIndex { $0.id == welcome.id })
        store.messages[index].reply_keyboard = .keyboard(rows: [["Start a game"]], persistent: false, resize: false, oneTime: true, placeholder: nil)
        XCTAssertFalse(store.botKeyboardUsed(welcome.id))
        store.sendKeyboardButton("Start a game", of: welcome)
        let (after, keyboard) = try XCTUnwrap(store.botKeyboard(), "as in Telegram, the keyboard is still there")
        XCTAssertEqual(after.id, welcome.id)
        guard case .keyboard(_, _, _, let oneTime, _) = keyboard else { return XCTFail("a keyboard") }
        XCTAssertTrue(oneTime)
        XCTAssertTrue(store.botKeyboardUsed(welcome.id), "folded: the screen hides it until the button by the field")
    }

    func testABotsPageThatCouldNotBeHadIsAskedForAgainOnlyAfterAWhile() async throws {
        ChatStore.botPageRetry = 0.3
        await makeStore()
        XCTAssertNil(store.knownBot(username: "NoSuchBot"))
        await waitUntil({ self.store.botPagesAsked.contains("@nosuchbot") }, "asked once")
        // While it waits, a redraw does not ask again; a while later it may.
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(store.botPagesAsked.contains("@nosuchbot"), "not asked again on every redraw")
        await waitUntil({ !self.store.botPagesAsked.contains("@nosuchbot") }, timeout: 2, "asked again after a while")
    }

    func testAProtectedChatNeitherTakesNorShowsABotsDraft() async throws {
        await makeStore(group: true)
        let protected = try XCTUnwrap(store.conversations.first { $0.isProtected }).id
        func draft(_ chat: String) -> BotDraft { BotDraft(conversation_id: chat, sender_id: "101", draft_id: "1", text: "The server's own words", updated_at: 1) }
        // Taken: not at all, even from a server that sends one.
        store.receiveBotDraft(draft(protected))
        XCTAssertNil(store.botDrafts[protected], "a bot is never in a protected chat: the frame is the server's")
        // Shown: not either, were it kept from before the chat turned protected; the next frame takes it away.
        store.botDrafts[protected] = draft(protected)
        XCTAssertNil(store.shownBotDraft(protected))
        store.receiveBotDraft(draft(protected))
        XCTAssertNil(store.botDrafts[protected])
        // An open chat has its drafts as before.
        store.receiveBotDraft(draft(DemoBots.videoChat))
        XCTAssertEqual(store.shownBotDraft(DemoBots.videoChat)?.text, "The server's own words")
        // A list of commands is the server's word of bots too.
        store.groupBotCommands[protected] = store.groupBotCommands["206"] ?? [GroupBotCommands(user_id: "111", username: "QuizNightBot", name: "Quiz", commands: [.init(command: "play", description: "")])]
        XCTAssertTrue(store.knownGroupBotCommands(protected).isEmpty)
    }

    /// Whatever of bots the server says openly changes nothing in a protected chat, and no press leaves it.
    func testTheServersWordOfABotDoesNothingInAProtectedChat() async throws {
        await makeStore(group: true)
        let index = try XCTUnwrap(store.conversations.firstIndex { $0.isProtected && !$0.isGroup })
        let id = store.conversations[index].id, peer = store.conversations[index].peer_id
        store.open(id: id)
        await waitUntil({ self.store.selected?.id == id && !self.store.loading && !self.store.messages.isEmpty }, "protected chat open")
        // The other side called a bot, an official one at that, with a link's «Start» waiting.
        store.conversations[index].peer_is_bot = true
        store.conversations[index].peer_official = true
        store.botStarts[peer] = "ref"
        let chat = try XCTUnwrap(store.selected)
        XCTAssertFalse(chat.isBot, "no «Start», no menu, no commands, no page of a bot")
        XCTAssertFalse(chat.isOfficial)
        XCTAssertNil(store.knownBot(chat))
        // A message from before the protection with a bot's buttons and keyboard.
        store.messages[0].sender_is_bot = true
        store.messages[0].reply_markup = InlineKeyboard(rows: [[InlineButton(text: "Pay", action: .callback("pay"))]])
        store.messages[0].reply_keyboard = .keyboard(rows: [["Yes"]], persistent: true, resize: false, oneTime: false, placeholder: "Pick")
        let message = store.messages[0]
        XCTAssertNil(store.shownButtons(message))
        XCTAssertNil(store.botKeyboard())
        // Pressed all the same: nothing goes.
        let before = store.messages.count
        store.startBot()
        store.sendKeyboardButton("Yes", of: message)
        XCTAssertTrue(store.pending.isEmpty); XCTAssertEqual(store.messages.count, before)
        do { _ = try await store.botCallback(message, data: "pay"); XCTFail("a press left a protected chat") }
        catch let error as ChatError { XCTAssertEqual(error.reason, "e2ee_required") }
        do { try await store.sendBotWebAppData(conversationID: id, botUserID: peer, buttonText: "App", data: "x"); XCTFail("an app's data left a protected chat") }
        catch let error as ChatError { XCTAssertEqual(error.reason, "e2ee_required") }
        // The same in an open chat is the bot's own.
        var open = message; open.conversation_id = DemoBots.videoChat
        XCTAssertNotNil(store.shownButtons(open))
    }

    func testAProtectedGroupHasNoBotsAmongItsMembers() async throws {
        await makeStore(group: true)
        let open = try await store.groupMembers("206").members
        XCTAssertEqual(open.filter(\.isBot).count, 2, "an open group's bots say so")
        let index = try XCTUnwrap(store.conversations.firstIndex { $0.id == "206" })
        store.conversations[index].e2ee_since = "1"
        let members = try await store.groupMembers("206").members
        XCTAssertEqual(members.count, open.count)
        XCTAssertFalse(members.contains { $0.isBot || $0.reads_all != nil })
    }

    func testAChatNotKnownYetTakesNoDraft() async {
        await makeStore()
        store.guardsInDemo = true
        store.receiveBotDraft(BotDraft(conversation_id: "999999", sender_id: "101", draft_id: "1", text: "Words", updated_at: 1))
        XCTAssertNil(store.botDrafts["999999"], "whether it is protected is not known: nothing of it is shown")
    }

    func testABotIsToldFromAPersonWhereverItIsListed() async {
        await makeStore()
        XCTAssertTrue(store.isBot(Person(id: "1", name: "A", mobile_account_id: "bot:6f1c1c3e-5a6b-4c0d-9e1f-2a3b4c5d6e7f")), "by its account")
        XCTAssertTrue(store.isBot(Person(id: DemoBots.videoBot.id, name: "Save Video")), "by my chat with it")
        XCTAssertFalse(store.isBot(Person(id: "101", name: "Adam", mobile_account_id: "acc_adam")))
    }

    func testEveryChatOfTheDemonstrationHasItsOwnID() async {
        await makeStore(group: true)
        let ids = store.conversations.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "two chats under one id show each other's messages: \(ids.sorted())")
        XCTAssertFalse([DemoBots.videoChat, DemoBots.botsChat, DemoBots.quizChat].contains(DemoInvite.foreignID), "the invited group is not a bot's chat")
    }

    func testTheOfficialBotsLinkOpensItsChat() {
        XCTAssertEqual(BotLink.parse(URL(string: "https://zeyt.me/Bots?start=token")!), .init(bot: "Bots", start: "token"))
        XCTAssertNil(BotLink.parse(URL(string: "https://zeyt.me/Robots")!))
    }
}
