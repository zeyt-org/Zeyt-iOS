import Foundation

/// The demonstration's bots: @SaveVideoBot answers a link with a video inline and has a
/// personal chat, @Bots shows a token's card. All invented, nothing leaves the phone. A query `timeout` shows what an
/// unanswered bot looks like (`reason: timeout`, «Повторить»).
struct DemoBots {
    static let videoBot = (id: "109", username: "SaveVideoBot")
    static let official = (id: "110", username: "Bots")
    /// A bot this person has not started: its chat shows «Начать» in place of the field.
    static let quizBot = (id: "111", username: "QuizNightBot")
    static let quizChat = "209"
    /// Not 207: that is the message request's chat and the invited group's (DemoChatServer, DemoInvite).
    static let videoChat = "210"
    static let botsChat = "208"
    static let ticket = "demo-token-ticket"
    /// The bot's mini-app is one the demonstration has (DemoAppsCatalog, by its slug): an invented one opened «App not found».
    static let app = "crocodile"
    /// The demonstration's result of a link: the app's own clip.
    static let clipResult = "clip"
    static let textResult = "link"
    /// Thumbnails of the demonstration: the screen draws them from the app's clip, never from the network.
    static let thumbnail = "https://demo.zeyt.invalid/bots/encore.jpg"

    static var people: [Person] {
        [Person(id: videoBot.id, name: "Save Video", username: videoBot.username), Person(id: official.id, name: "Zeyt Bots", username: official.username),
         Person(id: quizBot.id, name: "Quiz Night", username: quizBot.username)]
    }

    static func conversations(now: Double) -> [Conversation] {
        var video = Conversation(id: videoChat, peer_id: videoBot.id, name: "Save Video", is_pinned: false, is_muted: false, is_archived: false, marked_unread: false)
        video.username = videoBot.username; video.peer_is_bot = true; video.read_id = "3872"; video.peer_read_id = "3871"
        var bots = Conversation(id: botsChat, peer_id: official.id, name: "Zeyt Bots", is_pinned: false, is_muted: false, is_archived: false, marked_unread: false)
        bots.username = official.username; bots.peer_is_bot = true; bots.peer_official = true; bots.read_id = "3882"; bots.peer_read_id = "3881"
        var quiz = Conversation(id: quizChat, peer_id: quizBot.id, name: "Quiz Night", is_pinned: false, is_muted: false, is_archived: false, marked_unread: false)
        quiz.username = quizBot.username; quiz.peer_is_bot = true; quiz.last_at = now - 4 * 86_400
        return [video, bots, quiz]
    }

    static func messages(now: Double) -> [Message] {
        let day = 86_400.0
        func say(_ id: Int, _ conversation: String, _ sender: String, _ text: String, _ at: Double) -> Message {
            var m = Message(id: String(id), conversation_id: conversation, sender_id: sender, text: text, created_at: at)
            if sender != demoSelfID { m.sender_is_bot = true }
            return m
        }
        var list = [
            say(3870, videoChat, demoSelfID, "/start", now - 3 * day),
            say(3871, videoChat, videoBot.id, "Send me a link to a video and I will send the video back. In any chat, type @SaveVideoBot and paste the link.", now - 3 * day + 2),
            say(3872, videoChat, videoBot.id, "It works in protected chats too: the video goes under your own key.", now - 3 * day + 4),
            say(3880, botsChat, demoSelfID, "/newbot", now - 2 * day),
            say(3881, botsChat, official.id, "Done! Your bot @SaveVideoBot is ready. Keep its token secret: whoever has it controls the bot.", now - 2 * day + 3),
        ]
        var card = say(3882, botsChat, official.id, "", now - 2 * day + 4)
        card.service = ServiceAction(type: "bot_token")
        card.service?.ticket = ticket; card.service?.bot_username = videoBot.username
        list.append(card)
        return list
    }

    static func info(_ json: [String: Any]) -> [String: Any]? {
        let name = (json["username"] as? String)?.lowercased(), user = json["user_id"] as? String
        if name == videoBot.username.lowercased() || user == videoBot.id {
            return ["user_id": videoBot.id, "username": videoBot.username, "name": "Save Video",
                    "description": "Sends videos by their links: in this chat or in any other through @SaveVideoBot.",
                    "about": "Videos by links",
                    "commands": [["command": "start", "description": "Start"],
                                 ["command": "help", "description": "How to use"],
                                 ["command": "quality", "description": "Video quality"]],
                    "inline_placeholder": "Link to a video",
                    "official": false,
                    "menu_button": ["kind": "web_app", "text": "Play",
                                    "web_app": ["app_id": app, "start_param": "menu"]]]
        }
        if name == quizBot.username.lowercased() || user == quizBot.id {
            return ["user_id": quizBot.id, "username": quizBot.username, "name": "Quiz Night",
                    "description": "A quiz for the evening: ten questions, four answers each, and a score at the end.",
                    "commands": [["command": "start", "description": "Start"], ["command": "play", "description": "Play"]],
                    "official": false,
                    "menu_button": ["kind": "commands"]]
        }
        if name == official.username.lowercased() || user == official.id {
            return ["user_id": official.id, "username": official.username, "name": "Zeyt Bots",
                    "description": "Creates and manages your bots.",
                    "commands": [["command": "newbot", "description": "Create a bot"],
                                 ["command": "mybots", "description": "My bots"],
                                 ["command": "token", "description": "Show a bot's token"],
                                 ["command": "revoke", "description": "Replace a bot's token"]],
                    "official": true]
        }
        return nil
    }

    /// `bot_inline`: a link gets the clip (previewable) and the link as text plus an inline web app button; `timeout` gets no answer; anything else nothing.
    static func inline(_ json: [String: Any]) -> (data: [String: Any]?, reason: String?) {
        let bot = (json["bot"] as? String)?.lowercased(), query = (json["query"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard bot == videoBot.username.lowercased() else { return (nil, "no_inline") }
        if query == "timeout" { return (nil, "timeout") }
        let id = "demo-\(abs(query.hashValue))"
        let button: [String: Any] = ["text": "Play while you wait",
                                     "web_app": ["app_id": app, "start_param": "inline"]]
        guard query.lowercased().hasPrefix("http") else { return (["query_id": id, "results": [], "button": button], nil) }
        let clip: [String: Any] = ["id": clipResult, "kind": "video", "title": DemoClip.name, "description": "5 s · 540×720",
                                   "thumb_url": thumbnail, "width": 540, "height": 720, "duration": 5, "previewable": true]
        let text: [String: Any] = ["id": textResult, "kind": "article", "title": "Send the link", "description": query, "text": query, "previewable": false]
        return (["query_id": id, "results": [clip, text], "button": button], nil)
    }

    /// `bot_inline_preview`: signed preview URL for a previewable inline result in the demonstration.
    static func inlinePreview(_ json: [String: Any]) -> [String: Any]? {
        guard (json["result_id"] as? String) == clipResult else { return nil }
        return ["url": thumbnail, "mime": "video/mp4", "width": 540, "height": 720, "duration": 5, "expires_in": 300]
    }

    /// `bot_group_commands`: slash commands of all bots in the weekend group (`206`).
    static func groupCommands(conversationID: String) -> [String: Any] {
        guard conversationID == "206" else { return ["bots": []] }
        return ["bots": [
            ["user_id": quizBot.id, "username": quizBot.username, "name": "Quiz Night",
             "commands": [["command": "start", "description": "Start a quiz"],
                          ["command": "play", "description": "Next question"]]],
            ["user_id": videoBot.id, "username": videoBot.username, "name": "Save Video",
             "commands": [["command": "help", "description": "How to use"],
                          ["command": "quality", "description": "Video quality"]]]
        ]]
    }

    /// `bot_web_app_open`: demo launch parameters for a bot mini-app.
    static func webAppOpen(_ json: [String: Any]) -> [String: Any] {
        let appID = (json["app_id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? app
        var out: [String: Any] = ["app_id": appID, "context_token": "demo-bot-webapp-token",
                                  "query_id": "demo-webapp-query", "expires_at": Int(Date().timeIntervalSince1970) + 3600]
        if let start = json["start_param"] as? String, !start.isEmpty { out["start_param"] = start }
        return out
    }

    /// Streaming draft chunks (`ServerFrame.bot_draft`) for `/stream` in demo bot chats.
    static func streamChunks(for text: String, in chat: String) -> (senderID: String, chunks: [String])? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == "/stream" else { return nil }
        let sender = chat == videoChat ? videoBot.id : chat == quizChat ? quizBot.id : nil
        guard let sender else { return nil }
        return (sender, [
            "Thinking through your request…",
            "Thinking through your request… Preparing a summary of available video formats.",
            "Thinking through your request… Preparing a summary of available video formats. Ready!"
        ])
    }

    static let token = "7000000001:DEMO-not-a-real-token-Zeyt"

    /// The bots of the weekend group (`group_members`): what a bot member looks like, with and without every message.
    static var groupMembers: [[String: Any]] {
        [["id": quizBot.id, "name": "Quiz Night", "username": quizBot.username, "role": "admin", "admin_rights": 1, "appointed_by_me": false,
          "is_bot": true, "reads_all": true],
         ["id": videoBot.id, "name": "Save Video", "username": videoBot.username, "role": "member", "admin_rights": 0, "appointed_by_me": false,
          "is_bot": true, "reads_all": false]]
    }

    /// A demonstration bot's answer to what the person wrote in its chat: buttons under it, or its keyboard.
    static func reply(to text: String, in chat: String, id: String, at: Double) -> Message? {
        let bot = chat == videoChat ? videoBot.id : chat == quizChat ? quizBot.id : nil
        guard let bot else { return nil }
        var m = Message(id: id, conversation_id: chat, sender_id: bot, text: "", created_at: at)
        m.sender_is_bot = true
        // `/start <param>` of a bot's link is a /start as well (BotLink).
        let typed = text.trimmingCharacters(in: .whitespaces)
        let words = typed.hasPrefix("/start ") ? "/start" : typed
        func callback(_ title: String, _ data: String) -> InlineButton { InlineButton(text: title, action: .callback(data)) }
        switch (chat, words) {
        case (videoChat, "/quality"):
            m.text = "Choose the quality of the videos I send."
            m.reply_markup = InlineKeyboard(rows: [[callback("720p", "q720"), callback("1080p", "q1080")],
                                                   [InlineButton(text: "How it works", action: .url(URL(string: "https://zeyt.org")!)),
                                                    InlineButton(text: "Try inline", action: .switchInline("https://", currentChat: true))]])
        case (videoChat, "/help"):
            m.text = "Type @SaveVideoBot and a link in any chat. /quality — video quality."
            m.reply_markup = InlineKeyboard(rows: [
                [InlineButton(text: "Share to a group", action: .switchInlineChosenChat(.init(query: "https://", allow_group_chats: true, allow_channel_chats: true))),
                 InlineButton(text: "Play Crocodile", action: .webApp(.init(app_id: app, start_param: "help")))]
            ])
        case (_, "/stream"):
            m.text = "Summary ready: 720p and 1080p MP4 are available for inline sharing."
        case (quizChat, "/start"):
            m.text = "Welcome to Quiz Night! Pick what to do."
            m.reply_keyboard = .keyboard(rows: [["Start a game"], ["Rules", "Score"]],
                                         persistent: true, resize: true, oneTime: false, placeholder: "Pick an action")
        case (quizChat, "Start a game"):
            m.text = "Question 1. Which planet is the largest?"
            m.reply_markup = InlineKeyboard(rows: [[callback("Earth", "a-earth"), callback("Jupiter", "a-jupiter")],
                                                   [callback("Mars", "a-mars"), callback("Venus", "a-venus")]])
        default:
            m.text = "I know /start and the buttons below."
        }
        return m
    }

    /// `bot_callback` of the demonstration's buttons.
    static func callback(_ data: String) -> [String: Any] {
        switch data {
        case "q720", "q1080": return ["text": "Quality: " + (data == "q720" ? "720p" : "1080p")]
        case "a-jupiter": return ["text": "Right! Jupiter.", "show_alert": true]
        case let other where other.hasPrefix("a-"): return ["text": "Not quite. Try again."]
        default: return [:]
        }
    }
}
