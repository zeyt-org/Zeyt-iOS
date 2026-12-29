import Foundation

// Buttons of bots (proto/client/messages.proto `InlineKeyboard`, `ReplyKeyboard`), as
// the gateway's JSON has them. A bot's word: bounded where it is drawn, and a kind this version does not know is a
// button that says so instead of one that does nothing.

/// Buttons under a bot's message, row by row (Bot API `InlineKeyboardMarkup`).
public struct InlineKeyboard: Codable, Equatable, Sendable {
    public var rows: [[InlineButton]]
    public init(rows: [[InlineButton]]) { self.rows = rows }

    private struct Row: Codable { var buttons: [InlineButton]? }
    enum CodingKeys: String, CodingKey { case rows }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Up to 100 buttons, as the server takes them; a row without buttons is no row.
        var left = 100
        rows = (try c.decodeIfPresent([Row].self, forKey: .rows) ?? []).compactMap { row in
            let buttons = Array((row.buttons ?? []).prefix(max(0, left)))
            left -= buttons.count
            return buttons.isEmpty ? nil : buttons
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(rows.map { Row(buttons: $0) }, forKey: .rows)
    }
    public var isEmpty: Bool { rows.isEmpty }
}

/// Opens a mini-app (`app_id`) with an optional `start_param` or external `url` (Bot API v1.2 `WebAppAction`).
public struct WebAppAction: Codable, Equatable, Hashable, Sendable {
    public var app_id: String
    public var start_param: String?
    public var url: String?

    public init(app_id: String, start_param: String? = nil, url: String? = nil) {
        self.app_id = app_id; self.start_param = start_param; self.url = url
    }
    enum CodingKeys: String, CodingKey { case app_id, start_param, url }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app_id = try c.decodeIfPresent(String.self, forKey: .app_id) ?? ""
        start_param = try c.decodeIfPresent(String.self, forKey: .start_param).flatMap { $0.isEmpty ? nil : $0 }
        url = try c.decodeIfPresent(String.self, forKey: .url).flatMap { $0.isEmpty ? nil : $0 }
    }
    /// External address when valid `https`.
    public var httpsURL: URL? {
        url.flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" && $0.host != nil ? $0 : nil }
    }
    /// Either an app id or a safe https URL is present.
    public var isValid: Bool { !app_id.isEmpty || httpsURL != nil }
}

/// Starts an inline query to the bot in a chat of one of the allowed kinds (Bot API `SwitchInlineQueryChosenChat`).
public struct SwitchInlineChosenChat: Codable, Equatable, Hashable, Sendable {
    public var query: String
    public var allow_user_chats: Bool
    public var allow_bot_chats: Bool
    public var allow_group_chats: Bool
    public var allow_channel_chats: Bool

    public init(query: String = "", allow_user_chats: Bool = false, allow_bot_chats: Bool = false,
                allow_group_chats: Bool = false, allow_channel_chats: Bool = false) {
        self.query = query
        self.allow_user_chats = allow_user_chats
        self.allow_bot_chats = allow_bot_chats
        self.allow_group_chats = allow_group_chats
        self.allow_channel_chats = allow_channel_chats
    }
    enum CodingKeys: String, CodingKey { case query, allow_user_chats, allow_bot_chats, allow_group_chats, allow_channel_chats }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        query = try c.decodeIfPresent(String.self, forKey: .query) ?? ""
        allow_user_chats = try c.decodeIfPresent(Bool.self, forKey: .allow_user_chats) ?? false
        allow_bot_chats = try c.decodeIfPresent(Bool.self, forKey: .allow_bot_chats) ?? false
        allow_group_chats = try c.decodeIfPresent(Bool.self, forKey: .allow_group_chats) ?? false
        allow_channel_chats = try c.decodeIfPresent(Bool.self, forKey: .allow_channel_chats) ?? false
    }

    /// Whether no filter flag is restricted (all four false → any chat is offered).
    public var allowsAny: Bool { !allow_user_chats && !allow_bot_chats && !allow_group_chats && !allow_channel_chats }

    /// Whether a conversation matches the allowed chat kinds.
    public func allows(_ conversation: Conversation) -> Bool {
        if allowsAny { return true }
        if conversation.isSection { return allow_channel_chats }
        if conversation.isGroup { return allow_group_chats }
        if conversation.isBot { return allow_bot_chats }
        return allow_user_chats
    }
}

/// One button under a message and what pressing it does.
public struct InlineButton: Codable, Equatable, Hashable, Sendable {
    public enum Action: Equatable, Hashable, Sendable {
        /// Goes to the bot (`bot_callback`); its answer may show a line, an alert or open a link.
        case callback(String)
        /// Opens an `https` address after the person sees it.
        case url(URL)
        /// Starts an inline query to this bot: here, or in a chat the person picks.
        case switchInline(String, currentChat: Bool)
        /// Starts an inline query to this bot in a chat filtered by kind.
        case switchInlineChosenChat(SwitchInlineChosenChat)
        /// Opens a bot mini-app (`bot_web_app_open`).
        case webApp(WebAppAction)
        case copy(String)
        /// A kind of a newer server.
        case unsupported
    }
    public var text: String
    public var action: Action
    public init(text: String, action: Action) { self.text = text; self.action = action }

    enum CodingKeys: String, CodingKey {
        case text, callback_data, url, switch_inline_query, switch_inline_query_current_chat, copy_text, web_app, switch_inline_query_chosen_chat
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = String((try c.decodeIfPresent(String.self, forKey: .text) ?? "").prefix(64))
        if let data = try c.decodeIfPresent(String.self, forKey: .callback_data), (1...64).contains(data.utf8.count) {
            action = .callback(data)
        } else if let link = try c.decodeIfPresent(String.self, forKey: .url), let url = URL(string: link), url.scheme?.lowercased() == "https", url.host != nil {
            action = .url(url)
        } else if let query = try c.decodeIfPresent(String.self, forKey: .switch_inline_query_current_chat) {
            action = .switchInline(query, currentChat: true)
        } else if let query = try c.decodeIfPresent(String.self, forKey: .switch_inline_query) {
            action = .switchInline(query, currentChat: false)
        } else if let chosen = try c.decodeIfPresent(SwitchInlineChosenChat.self, forKey: .switch_inline_query_chosen_chat) {
            action = .switchInlineChosenChat(chosen)
        } else if let app = try c.decodeIfPresent(WebAppAction.self, forKey: .web_app), app.isValid {
            action = .webApp(app)
        } else if let copy = try c.decodeIfPresent(String.self, forKey: .copy_text) {
            action = .copy(String(copy.prefix(256)))
        } else {
            action = .unsupported
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(text, forKey: .text)
        switch action {
        case .callback(let data): try c.encode(data, forKey: .callback_data)
        case .url(let url): try c.encode(url.absoluteString, forKey: .url)
        case .switchInline(let query, let current): try c.encode(query, forKey: current ? .switch_inline_query_current_chat : .switch_inline_query)
        case .switchInlineChosenChat(let chosen): try c.encode(chosen, forKey: .switch_inline_query_chosen_chat)
        case .webApp(let app): try c.encode(app, forKey: .web_app)
        case .copy(let text): try c.encode(text, forKey: .copy_text)
        case .unsupported: break
        }
    }
}

/// One button of a reply keyboard: sends `text`, or opens `web_app` when set (Bot API v1.2 `KeyboardButton`).
public struct ReplyKeyboardButton: Codable, Equatable, Hashable, Sendable, ExpressibleByStringLiteral {
    public var text: String
    public var web_app: WebAppAction?

    public init(text: String, web_app: WebAppAction? = nil) {
        self.text = text
        self.web_app = web_app
    }
    public init(stringLiteral value: String) {
        self.text = value
        self.web_app = nil
    }
    enum CodingKeys: String, CodingKey { case text, web_app }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = String((try c.decodeIfPresent(String.self, forKey: .text) ?? "").prefix(64))
        let app = try c.decodeIfPresent(WebAppAction.self, forKey: .web_app)
        web_app = app?.isValid == true ? app : nil
    }
}

/// A bot's keyboard in place of the reader's (Bot API `ReplyKeyboardMarkup`), its removal, or a reply it asks for.
public enum ReplyKeyboard: Codable, Equatable, Sendable {
    case keyboard(rows: [[ReplyKeyboardButton]], persistent: Bool, resize: Bool, oneTime: Bool, placeholder: String?)
    case remove
    case forceReply(placeholder: String?)

    private struct Markup: Codable {
        struct Row: Codable { var buttons: [ReplyKeyboardButton]? }
        var rows: [Row]?
        var is_persistent: Bool?
        var resize: Bool?
        var one_time: Bool?
        var placeholder: String?
    }
    private struct Force: Codable { var placeholder: String? }
    enum CodingKeys: String, CodingKey { case keyboard, remove, force_reply }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let markup = try c.decodeIfPresent(Markup.self, forKey: .keyboard) {
            let rows: [[ReplyKeyboardButton]] = (markup.rows ?? []).map { row in
                (row.buttons ?? []).compactMap { button in
                    guard !button.text.isEmpty else { return nil }
                    return ReplyKeyboardButton(text: String(button.text.prefix(64)), web_app: button.web_app)
                }
            }.filter { !$0.isEmpty }
            self = .keyboard(rows: Array(rows.prefix(20)), persistent: markup.is_persistent ?? false, resize: markup.resize ?? false,
                             oneTime: markup.one_time ?? false, placeholder: markup.placeholder.flatMap { $0.isEmpty ? nil : String($0.prefix(64)) })
        } else if let force = try c.decodeIfPresent(Force.self, forKey: .force_reply) {
            self = .forceReply(placeholder: force.placeholder.flatMap { $0.isEmpty ? nil : String($0.prefix(64)) })
        } else {
            self = .remove
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .keyboard(let rows, let persistent, let resize, let oneTime, let placeholder):
            try c.encode(Markup(rows: rows.map { Markup.Row(buttons: $0) }, is_persistent: persistent, resize: resize,
                                one_time: oneTime, placeholder: placeholder), forKey: .keyboard)
        case .remove: try c.encode(true, forKey: .remove)
        case .forceReply(let placeholder): try c.encode(Force(placeholder: placeholder), forKey: .force_reply)
        }
    }
}

/// `bot_callback`: the bot's answer to a pressed button — a line, an alert, or a link to open. Empty when the bot did not
/// answer within 15 s: the spinner simply stops.
public struct BotCallbackAnswer: Decodable, Equatable, Sendable {
    public var text: String?
    public var show_alert: Bool
    public var url: URL?
    public init(text: String? = nil, show_alert: Bool = false, url: URL? = nil) { self.text = text; self.show_alert = show_alert; self.url = url }
    enum CodingKeys: String, CodingKey { case text, show_alert, url }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decodeIfPresent(String.self, forKey: .text).flatMap { $0.isEmpty ? nil : String($0.prefix(200)) }
        show_alert = try c.decodeIfPresent(Bool.self, forKey: .show_alert) ?? false
        url = try c.decodeIfPresent(String.self, forKey: .url).flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" && $0.host != nil ? $0 : nil }
    }
}
