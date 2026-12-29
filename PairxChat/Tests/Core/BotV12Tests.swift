import XCTest
@testable import PairxChatCore

/// Bot API v1.2 models, streaming drafts (`ServerFrame.bot_draft`), group slash commands (`bot_group_commands`),
/// mini-app actions (`web_app`, `bot_web_app_open`, `bot_web_app_data`), inline previews (`bot_inline_preview`),
/// `switch_inline_query_chosen_chat` and `menu_button`.
@MainActor final class BotV12Tests: XCTestCase {
    var store: ChatStore!

    override func tearDown() {
        store?.teardown()
        store = nil
    }

    func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 4, _ what: String) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func makeStore() async {
        let server = DemoChatServer(empty: false, group: true, bots: true)
        let dependencies = ChatStore.Dependencies(
            session: DemoSessionProvider(scenario: .data),
            transports: DemoTransportFactory(server: server),
            outbox: Outbox(storage: MemoryOutboxStorage()),
            history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
            media: nil,
            demoMedia: DemoMediaStore()
        )
        store = ChatStore(account: "bots-v12-\(UUID().uuidString)", demo: .data, dependencies: dependencies, requestTimeout: 4)
        store.setActive(true)
        await store.start()
        await waitUntil({ self.store.connected && self.store.conversations.contains { $0.id == DemoBots.videoChat } }, "connected")
    }

    // MARK: - Models & Decoding

    func testWebAppAndSwitchInlineChosenChatButtonsDecodeAndEncode() throws {
        let json = """
        {
          "rows": [
            {
              "buttons": [
                {"text": "Launch", "web_app": {"app_id": "shop_app", "start_param": "promo42"}},
                {"text": "External", "web_app": {"app_id": "", "url": "https://mini.zeyt.org/start"}},
                {"text": "BadWebApp", "web_app": {"app_id": "", "url": "http://insecure.example"}}
              ]
            },
            {
              "buttons": [
                {
                  "text": "Pick Group",
                  "switch_inline_query_chosen_chat": {
                    "query": "cats",
                    "allow_user_chats": false,
                    "allow_bot_chats": false,
                    "allow_group_chats": true,
                    "allow_channel_chats": true
                  }
                }
              ]
            }
          ]
        }
        """
        let keyboard = try JSONDecoder().decode(InlineKeyboard.self, from: Data(json.utf8))
        XCTAssertEqual(keyboard.rows.count, 2)
        XCTAssertEqual(keyboard.rows[0][0].action, .webApp(.init(app_id: "shop_app", start_param: "promo42")))
        XCTAssertEqual(keyboard.rows[0][1].action, .webApp(.init(app_id: "", url: "https://mini.zeyt.org/start")))
        XCTAssertEqual(keyboard.rows[0][2].action, .unsupported, "http web_app without app_id is refused")

        let chosen = SwitchInlineChosenChat(query: "cats", allow_user_chats: false, allow_bot_chats: false, allow_group_chats: true, allow_channel_chats: true)
        XCTAssertEqual(keyboard.rows[1][0].action, .switchInlineChosenChat(chosen))

        // Roundtrip encoding preserves v1.2 button actions.
        let encoded = try JSONEncoder().encode(keyboard)
        let decoded = try JSONDecoder().decode(InlineKeyboard.self, from: encoded)
        XCTAssertEqual(decoded, keyboard)
    }

    func testSwitchInlineChosenChatFiltersConversationsByKind() {
        var userChat = Conversation(id: "1", peer_id: "10", name: "Alice")
        userChat.peer_is_bot = false
        var botChat = Conversation(id: "2", peer_id: "11", name: "HelperBot")
        botChat.peer_is_bot = true
        var groupChat = Conversation(id: "3", peer_id: "", name: "Weekend")
        groupChat.kind = "group"
        var channelChat = Conversation(id: "4", peer_id: "", name: "Announcements")
        channelChat.kind = "section"
        let savedChat = Conversation(id: "5", peer_id: "1", name: "Saved", is_saved: true)

        let groupsOnly = SwitchInlineChosenChat(query: "q", allow_group_chats: true)
        XCTAssertFalse(groupsOnly.allows(userChat))
        XCTAssertFalse(groupsOnly.allows(botChat))
        XCTAssertTrue(groupsOnly.allows(groupChat))
        XCTAssertFalse(groupsOnly.allows(channelChat))
        XCTAssertFalse(groupsOnly.allows(savedChat))

        let botsAndChannels = SwitchInlineChosenChat(query: "", allow_bot_chats: true, allow_channel_chats: true)
        XCTAssertFalse(botsAndChannels.allows(userChat))
        XCTAssertTrue(botsAndChannels.allows(botChat))
        XCTAssertFalse(botsAndChannels.allows(groupChat))
        XCTAssertTrue(botsAndChannels.allows(channelChat))

        let unrestricted = SwitchInlineChosenChat(query: "any")
        XCTAssertTrue(unrestricted.allowsAny)
        XCTAssertTrue(unrestricted.allows(userChat))
        XCTAssertTrue(unrestricted.allows(botChat))
        XCTAssertTrue(unrestricted.allows(groupChat))
        XCTAssertTrue(unrestricted.allows(channelChat))
    }

    func testReplyKeyboardButtonWithWebAppRoundtrips() throws {
        let json = """
        {
          "keyboard": {
            "rows": [
              {"buttons": [{"text": "Open Shop", "web_app": {"app_id": "shop", "start_param": "cart"}}, {"text": "Help"}]}
            ],
            "is_persistent": true,
            "resize": true,
            "one_time": false,
            "placeholder": "Choose an option"
          }
        }
        """
        let reply = try JSONDecoder().decode(ReplyKeyboard.self, from: Data(json.utf8))
        guard case .keyboard(let rows, let persistent, let resize, let oneTime, let placeholder) = reply else {
            return XCTFail("expected .keyboard")
        }
        XCTAssertTrue(persistent)
        XCTAssertTrue(resize)
        XCTAssertFalse(oneTime)
        XCTAssertEqual(placeholder, "Choose an option")
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0][0], ReplyKeyboardButton(text: "Open Shop", web_app: .init(app_id: "shop", start_param: "cart")))
        XCTAssertEqual(rows[0][1], ReplyKeyboardButton(text: "Help", web_app: nil))

        let roundtrip = try JSONDecoder().decode(ReplyKeyboard.self, from: try JSONEncoder().encode(reply))
        XCTAssertEqual(roundtrip, reply)
    }

    func testV12BotModelsDecodeCorrectly() throws {
        let infoJSON = """
        {
          "user_id": "9001",
          "username": "HelperBot",
          "name": "Helper",
          "description": "An assistant",
          "commands": [{"command": "start", "description": "Begin"}],
          "official": false,
          "menu_button": {"kind": "web_app", "text": "Dashboard", "web_app": {"app_id": "dash", "start_param": "home"}}
        }
        """
        let info = try JSONDecoder().decode(BotInfo.self, from: Data(infoJSON.utf8))
        XCTAssertEqual(info.user_id, "9001")
        XCTAssertEqual(info.menu_button?.kind, "web_app")
        XCTAssertEqual(info.menu_button?.text, "Dashboard")
        XCTAssertEqual(info.menu_button?.web_app, WebAppAction(app_id: "dash", start_param: "home"))
        XCTAssertTrue(info.menu_button?.isWebApp == true)

        let inlineJSON = """
        {
          "query_id": "q-123",
          "results": [
            {"id": "v1", "kind": "video", "title": "Demo", "previewable": true},
            {"id": "a1", "kind": "article", "title": "Note", "text": "Hello"}
          ],
          "button": {"text": "Configure", "web_app": {"app_id": "cfg", "start_param": "s1"}}
        }
        """
        let inline = try JSONDecoder().decode(BotInlineResult.self, from: Data(inlineJSON.utf8))
        XCTAssertEqual(inline.results.map(\.previewable), [true, false])
        XCTAssertEqual(inline.button?.text, "Configure")
        XCTAssertEqual(inline.button?.web_app, WebAppAction(app_id: "cfg", start_param: "s1"))

        let previewJSON = """
        {"url": "https://api.zeyt.org/preview/123", "mime": "video/mp4", "width": 720, "height": 1280, "duration": 12, "expires_in": 300}
        """
        let preview = try JSONDecoder().decode(BotInlinePreview.self, from: Data(previewJSON.utf8))
        XCTAssertEqual(preview.httpsURL?.absoluteString, "https://api.zeyt.org/preview/123")
        XCTAssertEqual(preview.mime, "video/mp4")
        XCTAssertEqual(preview.duration, 12)
        XCTAssertEqual(preview.expires_in, 300)

        let groupCmdsJSON = """
        {"bots": [{"user_id": "109", "username": "SaveVideoBot", "name": "Save Video", "commands": [{"command": "help", "description": "Help"}]}]}
        """
        let groupCmds = try JSONDecoder().decode(BotGroupCommandsResult.self, from: Data(groupCmdsJSON.utf8))
        XCTAssertEqual(groupCmds.bots.count, 1)
        XCTAssertEqual(groupCmds.bots[0].user_id, "109")
        XCTAssertEqual(groupCmds.bots[0].commands.map(\.command), ["help"])

        let launchJSON = """
        {"app_id": "dash", "start_param": "p1", "context_token": "tok", "query_id": "qid", "expires_at": 1799999999}
        """
        let launch = try JSONDecoder().decode(BotWebAppLaunch.self, from: Data(launchJSON.utf8))
        XCTAssertEqual(launch.app_id, "dash")
        XCTAssertEqual(launch.start_param, "p1")
        XCTAssertEqual(launch.context_token, "tok")
        XCTAssertEqual(launch.query_id, "qid")
        XCTAssertEqual(launch.expires_at, 1799999999)
    }

    func testBotDraftDecodesFromGatewayJSONAndBinaryServerFrame() throws {
        let json = """
        {"type": "bot_draft", "conversation_id": "207", "sender_id": "109", "draft_id": "55", "text": "Streaming…", "entities": [], "updated_at": "1733856000"}
        """
        let frame = try ChatProtocol.decode(json)
        let expected = BotDraft(conversation_id: "207", sender_id: "109", draft_id: "55", text: "Streaming…", entities: [], updated_at: 1733856000)
        XCTAssertEqual(frame, .botDraft(expected))

        var protoDraft = Pairx_Chat_V1_BotDraft()
        protoDraft.conversationID = 207
        protoDraft.senderID = 109
        protoDraft.draftID = 55
        protoDraft.text = "Streaming…"
        protoDraft.updatedAt = 1733856000
        var protoFrame = Pairx_Chat_V1_ServerFrame()
        protoFrame.botDraft = protoDraft
        let binary = try protoFrame.serializedData()
        let decoded = try ChatWire.serverFrame(fromBinary: binary)
        XCTAssertEqual(decoded, .botDraft(expected))
    }

    // MARK: - Store & Demo Server Integration

    func testBotDraftAutoResetsAfterSilenceAndClearsOnFinalMessage() async throws {
        await makeStore()
        store.botDraftTimeout = 0.12

        let d1 = BotDraft(conversation_id: DemoBots.videoChat, sender_id: DemoBots.videoBot.id, draft_id: "1", text: "Part 1", updated_at: 100)
        store.receiveBotDraft(d1)
        XCTAssertEqual(store.botDrafts[DemoBots.videoChat], d1)

        // Updating before timeout resets the silence timer.
        try? await Task.sleep(nanoseconds: 70_000_000)
        let d2 = BotDraft(conversation_id: DemoBots.videoChat, sender_id: DemoBots.videoBot.id, draft_id: "1", text: "Part 1 + Part 2", updated_at: 101)
        store.receiveBotDraft(d2)
        XCTAssertEqual(store.botDrafts[DemoBots.videoChat]?.text, "Part 1 + Part 2")

        // After silence elapses, the draft clears automatically.
        await waitUntil({ self.store.botDrafts[DemoBots.videoChat] == nil }, timeout: 1.5, "draft auto-reset")

        // Live demo `/stream` sends `ServerFrame.bot_draft` chunks and clears once the final message arrives.
        store.botDraftTimeout = 10
        store.open(id: DemoBots.videoChat)
        await waitUntil({ self.store.selected?.id == DemoBots.videoChat && !self.store.loading }, "video bot open")
        store.send("/stream")
        await waitUntil({ self.store.botDrafts[DemoBots.videoChat] != nil }, timeout: 2.5, "streaming draft received")
        XCTAssertEqual(store.botDrafts[DemoBots.videoChat]?.sender_id, DemoBots.videoBot.id)
        await waitUntil({ self.store.messages.contains { $0.text.contains("Summary ready:") } }, timeout: 3.0, "final message arrived")
        XCTAssertNil(store.botDrafts[DemoBots.videoChat], "draft cleared when final message from sender arrived")
    }

    func testGroupBotCommandsPreviewAndWebAppInDemo() async throws {
        await makeStore()

        // 1. `bot_info`: menu_button on SaveVideoBot, the commands' menu on QuizNightBot.
        let videoInfo = try await store.botInfo(username: DemoBots.videoBot.username, conversationID: DemoBots.videoChat)
        XCTAssertTrue(videoInfo.menu_button?.isWebApp == true)
        XCTAssertEqual(videoInfo.menu_button?.web_app?.app_id, DemoBots.app)

        let quizInfo = try await store.botInfo(username: DemoBots.quizBot.username, conversationID: DemoBots.quizChat)
        XCTAssertEqual(quizInfo.menu_button?.kind, "commands")

        // 2. `bot_group_commands` caches commands for group 206.
        await store.loadGroupBotCommands(conversationID: "206")
        let groupBots = store.groupBotCommands["206"] ?? []
        XCTAssertEqual(groupBots.map(\.username), ["QuizNightBot", "SaveVideoBot"])
        XCTAssertFalse(groupBots[0].commands.isEmpty)

        // Sending a targeted group command appends `@username`.
        store.open(id: "206")
        await waitUntil({ self.store.selected?.id == "206" && !self.store.loading }, "group open")
        store.sendGroupBotCommand(BotCommand(command: "play", description: "Next question"), username: "QuizNightBot", targetUsername: true)
        await waitUntil({ self.store.messages.contains { $0.text == "/play@QuizNightBot" } }, "targeted group command sent")

        // 3. `bot_inline_preview` for previewable clip.
        let preview = try await store.botInlinePreview(queryID: "q-demo", resultID: DemoBots.clipResult)
        XCTAssertEqual(preview.mime, "video/mp4")
        XCTAssertEqual(preview.expires_in, 300)

        // 4. `bot_web_app_open` and `bot_web_app_data` (including 4096-byte guard).
        let launch = try await store.openBotWebApp(botUserID: DemoBots.videoBot.id, conversationID: DemoBots.videoChat,
                                                   appID: DemoBots.app, startParam: "menu", mode: "menu")
        XCTAssertEqual(launch.app_id, DemoBots.app)
        XCTAssertEqual(launch.start_param, "menu")
        XCTAssertNotNil(launch.context_token)

        try await store.sendBotWebAppData(conversationID: DemoBots.videoChat, botUserID: DemoBots.videoBot.id, buttonText: "Open App", data: "{\"ok\":true}")
        do {
            try await store.sendBotWebAppData(conversationID: DemoBots.videoChat, botUserID: DemoBots.videoBot.id, buttonText: "Open App", data: String(repeating: "x", count: 4097))
            XCTFail("data > 4096 bytes must be rejected")
        } catch ChatError.server(let code, _, _) {
            XCTAssertEqual(code, 400)
        }
    }
}
