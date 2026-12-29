import XCTest
@testable import PairxChatCore

/// The composer's inline mode (7.1–7.2) against a fake chat, and the whole flow through the
/// demonstration server: a link to @SaveVideoBot answered with a video sent «через @бот».
@MainActor final class BotInlineTests: XCTestCase {
    /// The chat's side of `bot_inline`: answers by query, each held until the test lets it go when `held`.
    final class Chat {
        var asked: [[String: Any]] = []
        var answers: [String: Result<[String: Any], ChatError>] = [:]
        var held = false
        private var gates: [CheckedContinuation<Void, Never>] = []
        func release() { let open = gates; gates = []; open.forEach { $0.resume() } }
        var request: BotInline.Request {
            { [unowned self] op, params in
                XCTAssertEqual(op, "bot_inline")
                self.asked.append(params)
                if self.held { await withCheckedContinuation { self.gates.append($0) } }
                let key = "\(params["query"] as? String ?? "")|\(params["offset"] as? String ?? "")"
                switch self.answers[key] ?? .success(["query_id": "q-\(key)", "results": []]) {
                case .success(let data): return try JSONSerialization.data(withJSONObject: data)
                case .failure(let error): throw error
                }
            }
        }
        func page(_ query: String, offset: String = "", ids: [String], next: String? = nil) {
            var data: [String: Any] = ["query_id": "q-\(query)" + (offset.isEmpty ? "" : "-" + offset), "results": ids.map { ["id": $0, "kind": "video", "title": $0, "thumb_url": "https://api.zeyt.org/t/\($0).jpg"] }]
            if let next { data["next_offset"] = next }
            answers["\(query)|\(offset)"] = .success(data)
        }
    }

    var chat: Chat!
    var pauses: [UInt64] = []
    var clock = Date(timeIntervalSince1970: 1_000_000)

    func make() -> BotInline {
        chat = Chat()
        return BotInline(request: chat.request, pause: { [weak self] in let value = $0; await MainActor.run { self?.pauses.append(value) } },
                         now: { [unowned self] in self.clock })
    }

    func settle() async { for _ in 0..<20 { await Task.yield(); try? await Task.sleep(nanoseconds: 1_000_000) } }

    func testOnlyAnAtNameAndASpaceAtTheStartIsAQuery() {
        XCTAssertEqual(BotInline.parse("@SaveVideoBot https://v.example/1"), .init(bot: "SaveVideoBot", text: "https://v.example/1"))
        XCTAssertEqual(BotInline.parse("@gif_bot "), .init(bot: "gif_bot", text: ""), "an empty query is asked too, as in Telegram")
        XCTAssertEqual(BotInline.parse("@abot x")?.bot, "abot", "4 characters, as accounts gives bot names")
        for text in ["@SaveVideoBot", "hi @SaveVideoBot x", "@abc x", "@Бот_видео x", "@" + String(repeating: "a", count: 33) + " x", "SaveVideoBot x",
                     "@gif_bot " + String(repeating: "я", count: 257)] {
            XCTAssertNil(BotInline.parse(text), text)
        }
    }

    func testTypingAsksOnceAfterThePauseAndShowsTheLastText() async {
        let inline = make()
        chat.page("https://v.example/abc", ids: ["a", "b"])
        for text in ["@SaveVideoBot h", "@SaveVideoBot ht", "@SaveVideoBot https://v.example/abc"] { inline.update(text: text, conversation: "42") }
        XCTAssertEqual(inline.phase, .loading)
        await settle()
        XCTAssertEqual(chat.asked.count, 1, "the text changed while waiting: only the last one is asked")
        XCTAssertEqual(chat.asked.first?["query"] as? String, "https://v.example/abc")
        XCTAssertEqual(chat.asked.first?["bot"] as? String, "SaveVideoBot")
        XCTAssertEqual(chat.asked.first?["offset"] as? String, "")
        XCTAssertEqual(chat.asked.first?["conversation_id"] as? String, "42")
        XCTAssertEqual(pauses.last, 400_000_000, "0.4 s after the last character")
        XCTAssertEqual(inline.phase, .results)
        XCTAssertEqual(inline.items.map(\.id), ["a", "b"])
        XCTAssertEqual(inline.queryID, "q-https://v.example/abc")
        XCTAssertEqual(inline.items.first?.thumbnail?.host, "api.zeyt.org")
    }

    /// Every page is an answer of its own: the server finds a chosen result only by the id of the page it came in.
    func testAResultIsNamedByTheAnswerOfItsOwnPage() async {
        let inline = make()
        chat.page("cats", ids: ["1", "2"], next: "p2"); chat.page("cats", offset: "p2", ids: ["2", "3"], next: "p3"); chat.page("cats", offset: "p3", ids: ["1"], next: "p3")
        inline.update(text: "@SaveVideoBot cats", conversation: "42"); await settle()
        inline.loadMore(); await settle()
        XCTAssertEqual(inline.items.map(\.id), ["1", "2", "3"])
        XCTAssertEqual(inline.queryID(of: "1"), "q-cats"); XCTAssertEqual(inline.queryID(of: "2"), "q-cats", "shown from the first page")
        XCTAssertEqual(inline.queryID(of: "3"), "q-cats-p2")
        inline.loadMore(); await settle()
        XCTAssertEqual(inline.items.count, 3, "a page with nothing new")
        XCTAssertEqual(inline.queryID, "q-cats", "the same query still: the panel does not take it for another and ask without end")
        chat.page("dogs", ids: ["3"])
        inline.update(text: "@SaveVideoBot dogs", conversation: "42"); await settle()
        XCTAssertEqual(inline.queryID(of: "3"), "q-dogs", "nothing of the last query's pages stays")
    }

    func testAnAnswerForAnOlderTextIsDropped() async {
        let inline = make()
        chat.page("old", ids: ["stale"]); chat.page("new", ids: ["fresh"])
        chat.held = true
        inline.update(text: "@SaveVideoBot old", conversation: "42")
        await settle()
        XCTAssertEqual(chat.asked.count, 1)
        inline.update(text: "@SaveVideoBot new", conversation: "42")
        chat.held = false
        chat.release()
        await settle()
        XCTAssertEqual(inline.items.map(\.id), ["fresh"], "the old query's late answer never shows")
        XCTAssertEqual(inline.query?.text, "new")
    }

    func testTypingBackShowsTheKeptAnswerAtOnceUntilItIsOld() async {
        let inline = make()
        chat.page("one", ids: ["1"]); chat.page("two", ids: ["2"])
        inline.update(text: "@SaveVideoBot one", conversation: "42"); await settle()
        inline.update(text: "@SaveVideoBot two", conversation: "42"); await settle()
        inline.update(text: "@SaveVideoBot one", conversation: "42")
        XCTAssertEqual(inline.phase, .results, "kept: no wait, no request")
        XCTAssertEqual(inline.items.map(\.id), ["1"])
        XCTAssertEqual(chat.asked.count, 2)
        // Another chat asks for itself: the kind of chat the bot learns may differ.
        inline.update(text: "@SaveVideoBot one", conversation: "43"); await settle()
        XCTAssertEqual(chat.asked.count, 3)
        clock += 121
        inline.update(text: "@SaveVideoBot two", conversation: "43"); await settle()
        inline.update(text: "@SaveVideoBot one", conversation: "43"); await settle()
        XCTAssertEqual(chat.asked.count, 5, "an answer older than two minutes is asked again")
    }

    func testMoreResultsComeByTheNextOffset() async {
        let inline = make()
        chat.page("cats", ids: ["1", "2"], next: "p2")
        chat.page("cats", offset: "p2", ids: ["2", "3"])
        inline.update(text: "@gif_bot cats", conversation: "42"); await settle()
        XCTAssertEqual(inline.nextOffset, "p2")
        inline.loadMore()
        XCTAssertTrue(inline.loadingMore)
        inline.loadMore()
        await settle()
        XCTAssertEqual(chat.asked.count, 2, "one page at a time")
        XCTAssertEqual(chat.asked.last?["offset"] as? String, "p2")
        XCTAssertEqual(inline.items.map(\.id), ["1", "2", "3"], "a result given twice is shown once")
        XCTAssertNil(inline.nextOffset)
        inline.loadMore(); await settle()
        XCTAssertEqual(chat.asked.count, 2, "no more pages")
    }

    func testAnUnansweredBotOffersRetryAndKeepsTheText() async {
        let inline = make()
        chat.answers["x|"] = .failure(.server(code: 504, message: "Бот не ответил.", reason: "timeout"))
        inline.update(text: "@SaveVideoBot x", conversation: "42"); await settle()
        XCTAssertEqual(inline.phase, .failed(reason: "timeout", message: "Бот не ответил.", retry: true))
        XCTAssertEqual(inline.query?.text, "x")
        chat.page("x", ids: ["v"])
        inline.retry(); await settle()
        XCTAssertEqual(inline.phase, .results)
        XCTAssertEqual(inline.items.map(\.id), ["v"])
        XCTAssertEqual(pauses.count, 1, "«Повторить» asks at once")
    }

    func testAQueryWithoutConsentWaitsForTheSheet() async {
        let inline = make()
        chat.answers["x|"] = .failure(.server(code: 403, message: "consent", reason: "consent"))
        inline.update(text: "@SaveVideoBot x", conversation: "42"); await settle()
        XCTAssertEqual(inline.phase, .consent)
        chat.page("x", ids: ["v"])
        inline.answerConsent(true); await settle()
        XCTAssertEqual(inline.phase, .results)
        XCTAssertEqual(chat.asked.count, 2, "asked again once the server has the consent")
        chat.answers["y|"] = .failure(.server(code: 403, message: "consent", reason: "consent"))
        inline.update(text: "@SaveVideoBot y", conversation: "42"); await settle()
        inline.answerConsent(false)
        XCTAssertEqual(inline.phase, .notInline)
        XCTAssertEqual(inline.query?.text, "y", "the text stays")
        // Declined stays declined in this run: the text sent away and typed again asks nothing.
        let asked = chat.asked.count
        inline.reset()
        inline.update(text: "@SaveVideoBot z", conversation: "42"); await settle()
        XCTAssertEqual(inline.phase, .notInline)
        XCTAssertEqual(chat.asked.count, asked)
        // Until the bot is allowed on its page.
        inline.allowAgain("savevideobot")
        chat.page("w", ids: ["v"])
        inline.update(text: "@SaveVideoBot w", conversation: "42"); await settle()
        XCTAssertEqual(inline.phase, .results)
    }

    func testABotWithoutInlineModeIsNotAskedForEveryLetter() async {
        let inline = make()
        chat.answers["a|"] = .failure(.server(code: 400, message: "no", reason: "no_inline"))
        inline.update(text: "@adam_bot a", conversation: "42"); await settle()
        XCTAssertEqual(inline.phase, .notInline)
        inline.update(text: "@adam_bot ab", conversation: "42"); await settle()
        XCTAssertEqual(chat.asked.count, 1)
        XCTAssertEqual(inline.phase, .notInline)
        chat.answers["blocked|"] = .failure(.server(code: 403, message: "Вы заблокировали бота.", reason: "blocked"))
        inline.update(text: "@other_bot blocked", conversation: "42"); await settle()
        XCTAssertEqual(inline.phase, .failed(reason: "blocked", message: "Вы заблокировали бота.", retry: false))
    }

    func testClearingTheTextCancelsAndHidesEverything() async {
        let inline = make()
        chat.page("x", ids: ["v"])
        chat.held = true
        inline.update(text: "@SaveVideoBot x", conversation: "42"); await settle()
        inline.update(text: "", conversation: "42")
        chat.held = false; chat.release(); await settle()
        XCTAssertEqual(inline.phase, .idle)
        XCTAssertTrue(inline.items.isEmpty)
        XCTAssertNil(inline.query)
    }

    func testAnswersAreReadLeniently() throws {
        let json = #"{"query_id":"q","results":[{"id":"a","kind":"video","thumb_url":"http://bot.example/a.jpg"},{"kind":"broken"},{"id":"b","kind":"article","text":"t"}],"next_offset":"","button":{"text":""}}"#
        let result = try JSONDecoder().decode(BotInlineResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.results.map(\.id), ["a", "b"], "a result the app cannot read is left out, not the answer")
        XCTAssertNil(result.results[0].thumbnail, "only https pictures")
        XCTAssertNil(result.next_offset)
        XCTAssertNil(result.button)
        XCTAssertTrue(result.results[0].isTile)
        XCTAssertFalse(result.results[1].isTile)
        let info = try JSONDecoder().decode(BotInfo.self, from: Data(#"{"user_id":"9007199254740993","username":"SaveVideoBot","name":"Save Video","inline_placeholder":"Ссылка"}"#.utf8))
        XCTAssertEqual(info.user_id, "9007199254740993")
        XCTAssertTrue(info.inline)
        XCTAssertEqual(info.commands, [])
        XCTAssertFalse(info.official)
        let file = try JSONDecoder().decode(BotInlineFile.self, from: Data(#"{"text":"https://v.example","url":""}"#.utf8))
        XCTAssertNil(file.source)
        XCTAssertEqual(file.text, "https://v.example")
    }

    // MARK: Through the demonstration

    var store: ChatStore!
    override func tearDown() { store?.teardown(); store = nil }

    func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 4, _ what: String) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func makeStore(calls: Bool = false) async {
        let server = DemoChatServer(empty: false, calls: calls, bots: true)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "bots-test-\(UUID().uuidString)", demo: .data, dependencies: dependencies, requestTimeout: 4)
        store.setActive(true)
        await store.start()
        // With calls the demonstration also has a message request (DemoChatServer, «Запросы»).
        let count = calls ? 9 : 8
        await waitUntil({ self.store.connected && self.store.conversations.count == count }, "list with the bots' chats")
    }

    func testTheDemoBotAnswersALinkAndItsResultGoesViaTheBot() async throws {
        await makeStore()
        XCTAssertTrue(store.botsSupported)
        let botChat = try XCTUnwrap(store.conversations.first { $0.id == DemoBots.videoChat })
        XCTAssertTrue(botChat.isBot)
        store.open(id: "202")
        await waitUntil({ self.store.selected?.id == "202" && !self.store.loading }, "chat open")
        store.draft("@SaveVideoBot https://v.example/clip")
        await waitUntil({ self.store.botInline.phase == .consent }, "the server asks for consent first")
        XCTAssertTrue(store.botInline.items.isEmpty)
        store.answerInlineConsent(true)
        await waitUntil({ self.store.botInline.phase == .results }, "results")
        let allowed = try await store.botInfo(username: "SaveVideoBot")
        XCTAssertEqual(allowed.inline_allowed, true)
        XCTAssertEqual(store.botInline.items.map(\.kind), ["video", "article"])
        let video = try XCTUnwrap(store.botInline.items.first)
        let key = try XCTUnwrap(store.sendInlineResult(video))
        XCTAssertEqual(store.botInline.phase, .idle, "the composer is empty again")
        XCTAssertEqual(store.drafts["202"], "")
        XCTAssertEqual(store.recentInlineBots.first, "SaveVideoBot")
        await waitUntil({ self.store.messages.contains { $0.client_message_id == key } }, "sent")
        let sent = try XCTUnwrap(store.messages.first { $0.client_message_id == key })
        XCTAssertEqual(sent.via_bot, ViaBot(id: 109, username: "SaveVideoBot"))
        XCTAssertEqual(sent.sender_id, demoSelfID, "from the person, through the bot")
        ChatStore.forgetRecentInlineBots(account: store.account)
        XCTAssertTrue(store.recentInlineBots.isEmpty)
        // «Запретить запросы»: the next query asks again, and «Отмена» sends nothing more.
        try await store.setInlineAllowed(false, username: "SaveVideoBot")
        store.draft("@SaveVideoBot https://v.example/other")
        await waitUntil({ self.store.botInline.phase == .consent }, "asked again")
        store.answerInlineConsent(false)
        XCTAssertEqual(store.botInline.phase, .notInline)
        store.draft("@SaveVideoBot https://v.example/other2")
        XCTAssertEqual(store.botInline.phase, .notInline, "declined: not asked for every letter")
    }

    func testAProtectedChatsSentResultNamesItsChatAndAnOpenOneIsNeverTold() async throws {
        let ref = BotResultRef(query_id: "q1", result_id: "clip")
        let payload = ref.sentPayload(conversation: "201")
        XCTAssertEqual(payload["query_id"] as? String, "q1")
        XCTAssertEqual(payload["result_id"] as? String, "clip")
        XCTAssertEqual(payload["conversation_id"] as? String, "201", "CONTRACT.md 4, 250")
        await makeStore(calls: true)
        // The demonstration answers as the server: a protected chat is told, an open one refused.
        let protected = try XCTUnwrap(store.conversations.first { $0.isProtected })
        _ = try await store.client.request("bot_inline_sent", ref.sentPayload(conversation: protected.id), as: JSONValue.self)
        let open = try XCTUnwrap(store.conversations.first { !$0.isProtected && !$0.isGroup && !$0.is_saved })
        do {
            _ = try await store.client.request("bot_inline_sent", ref.sentPayload(conversation: open.id), as: JSONValue.self)
            XCTFail("an open chat is never told")
        } catch ChatError.server(let code, _, _) { XCTAssertEqual(code, 400) }
    }

    func testAnUnansweredDemoBotAndItsPageAndTokenCard() async throws {
        await makeStore()
        store.open(id: "202")
        await waitUntil({ self.store.selected?.id == "202" && !self.store.loading }, "chat open")
        store.draft("@SaveVideoBot timeout")
        await waitUntil({ self.store.botInline.phase == .consent }, "consent")
        store.answerInlineConsent(true)
        await waitUntil({ if case .failed = self.store.botInline.phase { true } else { false } }, "no answer")
        XCTAssertEqual(store.botInline.phase, .failed(reason: "timeout", message: "The bot did not answer.", retry: true))
        let info = try await store.botInfo(username: "savevideobot")
        XCTAssertEqual(info.commands.map(\.command), ["start", "help", "quality"])
        XCTAssertTrue(info.inline)
        let official = try await store.botInfo(userID: DemoBots.official.id)
        XCTAssertTrue(official.official)
        store.open(id: DemoBots.botsChat)
        await waitUntil({ self.store.selected?.id == DemoBots.botsChat && !self.store.loading }, "@Bots open")
        let card = try XCTUnwrap(store.messages.first { $0.service?.type == "bot_token" }?.service)
        XCTAssertEqual(card.bot_username, "SaveVideoBot")
        let token = try await store.revealBotToken(ticket: try XCTUnwrap(card.ticket))
        XCTAssertEqual(token, DemoBots.token)
        do { _ = try await store.revealBotToken(ticket: "other"); XCTFail("an old card") } catch {}
    }
}
