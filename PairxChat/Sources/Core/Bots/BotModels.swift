import Foundation

// What the `bot_*` operations answer, as
// the gateway's JSON has them: unset fields are absent, empty lists too, 64-bit numbers are strings. Everything here is
// a bot's word passed through the bots service: bounded where it is drawn.

/// One result of an inline query. `kind`: video, photo, gif, file or article. `thumb_url`: a picture the bots service
/// re-encoded on Zeyt's own host, never the bot's address. `duration`: seconds, as the bot said.
public struct BotInlineItem: Decodable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var title: String?
    public var description: String?
    public var thumb_url: String?
    public var width: Int?
    public var height: Int?
    public var duration: Int?
    public var text: String?
    /// Whether `bot_inline_preview` can return a short-lived preview URL before sending.
    public var previewable: Bool

    public init(id: String, kind: String, title: String? = nil, description: String? = nil, thumb_url: String? = nil, width: Int? = nil,
                height: Int? = nil, duration: Int? = nil, text: String? = nil, previewable: Bool = false) {
        self.id = id; self.kind = kind; self.title = title; self.description = description; self.thumb_url = thumb_url
        self.width = width; self.height = height; self.duration = duration; self.text = text; self.previewable = previewable
    }
    enum CodingKeys: String, CodingKey { case id, kind, title, description, thumb_url, width, height, duration, text, previewable }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        thumb_url = try c.decodeIfPresent(String.self, forKey: .thumb_url)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        duration = try c.decodeIfPresent(Int.self, forKey: .duration)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        previewable = try c.decodeIfPresent(Bool.self, forKey: .previewable) ?? false
    }

    /// Video, photo and gif go as tiles; files and articles as rows.
    public var isTile: Bool { ["video", "photo", "gif"].contains(kind) }
    /// The picture, only from an address the app may load (https).
    public var thumbnail: URL? { thumb_url.flatMap(URL.init(string:)).flatMap { $0.scheme?.lowercased() == "https" ? $0 : nil } }
}

/// The button over the results: opens the bot's personal chat with `/start <start_parameter>`, or opens `web_app`.
public struct BotInlineButton: Decodable, Equatable, Hashable, Sendable {
    public var text: String
    public var start_parameter: String?
    public var web_app: WebAppAction?
    public init(text: String, start_parameter: String? = nil, web_app: WebAppAction? = nil) {
        self.text = text; self.start_parameter = start_parameter; self.web_app = web_app
    }
    enum CodingKeys: String, CodingKey { case text, start_parameter, web_app }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = String((try c.decodeIfPresent(String.self, forKey: .text) ?? "").prefix(64))
        start_parameter = try c.decodeIfPresent(String.self, forKey: .start_parameter).flatMap { $0.isEmpty ? nil : $0 }
        let app = try c.decodeIfPresent(WebAppAction.self, forKey: .web_app)
        web_app = app?.isValid == true ? app : nil
    }
}

/// `bot_inline`: the bot's answer to one query and offset.
public struct BotInlineResult: Decodable, Equatable, Sendable {
    public var query_id: String
    public var results: [BotInlineItem]
    public var next_offset: String?
    public var button: BotInlineButton?

    public init(query_id: String, results: [BotInlineItem], next_offset: String? = nil, button: BotInlineButton? = nil) {
        self.query_id = query_id; self.results = results; self.next_offset = next_offset; self.button = button
    }
    enum CodingKeys: String, CodingKey { case query_id, results, next_offset, button }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        query_id = try c.decode(String.self, forKey: .query_id)
        // A result the app cannot read is left out, not the whole answer; at most 50, as the bots service checks.
        results = Array((try c.decodeIfPresent([Lenient<BotInlineItem>].self, forKey: .results) ?? []).compactMap(\.value).prefix(50))
        next_offset = try c.decodeIfPresent(String.self, forKey: .next_offset).flatMap { $0.isEmpty ? nil : $0 }
        button = try c.decodeIfPresent(BotInlineButton.self, forKey: .button).flatMap { $0.text.isEmpty ? nil : $0 }
    }
}

/// `bot_inline_take` (a protected chat): the chosen file with its key and a signed link to read it for `expires_in`
/// seconds, or an article's text.
public struct BotInlineFile: Decodable, Equatable, Sendable {
    public var file: MediaFile?
    public var caption: String?
    public var entities: [TextEntity]
    public var text: String?
    public var url: String?
    public var thumbnail_url: String?
    public var expires_in: Int?

    public init(file: MediaFile? = nil, caption: String? = nil, entities: [TextEntity] = [], text: String? = nil, url: String? = nil,
                thumbnail_url: String? = nil, expires_in: Int? = nil) {
        self.file = file; self.caption = caption; self.entities = entities; self.text = text; self.url = url
        self.thumbnail_url = thumbnail_url; self.expires_in = expires_in
    }
    enum CodingKeys: String, CodingKey { case file, caption, entities, text, url, thumbnail_url, expires_in }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        file = try c.decodeIfPresent(MediaFile.self, forKey: .file)
        caption = try c.decodeIfPresent(String.self, forKey: .caption).flatMap { $0.isEmpty ? nil : $0 }
        entities = try c.decodeIfPresent([TextEntity].self, forKey: .entities) ?? []
        text = try c.decodeIfPresent(String.self, forKey: .text).flatMap { $0.isEmpty ? nil : $0 }
        url = try c.decodeIfPresent(String.self, forKey: .url).flatMap { $0.isEmpty ? nil : $0 }
        thumbnail_url = try c.decodeIfPresent(String.self, forKey: .thumbnail_url).flatMap { $0.isEmpty ? nil : $0 }
        expires_in = try c.decodeIfPresent(Int.self, forKey: .expires_in)
    }

    /// The file and its link, when the answer is a file the phone can take.
    public var source: BotFileSource? {
        guard let file, let url = url.flatMap(URL.init(string:)), url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return BotFileSource(file: file, url: url)
    }
}

/// A command of a bot's «/» menu.
public struct BotCommand: Decodable, Equatable, Hashable, Sendable {
    public var command: String
    public var description: String
    public init(command: String, description: String) { self.command = command; self.description = description }
}

/// A bot's menu button next to the composer (Bot API `MenuButton`): `default`, `commands` or `web_app`.
public struct BotMenuButton: Codable, Equatable, Hashable, Sendable {
    public var kind: String
    public var text: String?
    public var web_app: WebAppAction?

    public init(kind: String, text: String? = nil, web_app: WebAppAction? = nil) {
        self.kind = kind; self.text = text; self.web_app = web_app
    }
    enum CodingKeys: String, CodingKey { case kind, text, web_app }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "default"
        text = try c.decodeIfPresent(String.self, forKey: .text).flatMap { $0.isEmpty ? nil : String($0.prefix(64)) }
        let app = try c.decodeIfPresent(WebAppAction.self, forKey: .web_app)
        web_app = app?.isValid == true ? app : nil
    }
    public var isWebApp: Bool { kind == "web_app" && web_app != nil }
}

/// `bot_info`: a bot's page. `official`: a bot of Zeyt itself (@Bots).
public struct BotInfo: Decodable, Equatable, Sendable {
    public var user_id: String
    public var username: String
    public var name: String
    public var description: String?
    public var about: String?
    public var commands: [BotCommand]
    public var inline_placeholder: String?
    public var official: Bool
    /// Whether this person let the bot be asked inline: «Запретить запросы» on its page. nil from
    /// a server that does not say.
    public var inline_allowed: Bool?
    /// Custom menu button beside the composer (`setChatMenuButton`).
    public var menu_button: BotMenuButton?

    public init(user_id: String, username: String, name: String, description: String? = nil, about: String? = nil, commands: [BotCommand] = [],
                inline_placeholder: String? = nil, official: Bool = false, inline_allowed: Bool? = nil,
                menu_button: BotMenuButton? = nil) {
        self.user_id = user_id; self.username = username; self.name = name; self.description = description; self.about = about
        self.commands = commands; self.inline_placeholder = inline_placeholder; self.official = official; self.inline_allowed = inline_allowed
        self.menu_button = menu_button
    }
    enum CodingKeys: String, CodingKey {
        case user_id, username, name, description, about, commands, inline_placeholder, official, inline_allowed, menu_button
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        user_id = String(try MediaFile.long(c, .user_id))
        username = try c.decode(String.self, forKey: .username)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? username
        description = try c.decodeIfPresent(String.self, forKey: .description).flatMap { $0.isEmpty ? nil : $0 }
        about = try c.decodeIfPresent(String.self, forKey: .about).flatMap { $0.isEmpty ? nil : $0 }
        commands = try c.decodeIfPresent([BotCommand].self, forKey: .commands) ?? []
        inline_placeholder = try c.decodeIfPresent(String.self, forKey: .inline_placeholder).flatMap { $0.isEmpty ? nil : $0 }
        official = try c.decodeIfPresent(Bool.self, forKey: .official) ?? false
        inline_allowed = try c.decodeIfPresent(Bool.self, forKey: .inline_allowed)
        menu_button = try c.decodeIfPresent(BotMenuButton.self, forKey: .menu_button)
    }
    /// The bot answers inline queries (it set a placeholder).
    public var inline: Bool { inline_placeholder != nil }
}

/// `bot_inline_preview`: a short-lived signed preview URL for a previewable inline media result.
public struct BotInlinePreview: Decodable, Equatable, Sendable {
    public var url: String
    public var mime: String
    public var width: Int?
    public var height: Int?
    public var duration: Int?
    public var expires_in: Int

    public init(url: String, mime: String, width: Int? = nil, height: Int? = nil, duration: Int? = nil, expires_in: Int = 0) {
        self.url = url; self.mime = mime; self.width = width; self.height = height; self.duration = duration; self.expires_in = expires_in
    }
    enum CodingKeys: String, CodingKey { case url, mime, width, height, duration, expires_in }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        mime = try c.decodeIfPresent(String.self, forKey: .mime) ?? ""
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        duration = try c.decodeIfPresent(Int.self, forKey: .duration)
        expires_in = try c.decodeIfPresent(Int.self, forKey: .expires_in) ?? 0
    }
    /// Safe https URL for the preview media.
    public var httpsURL: URL? {
        URL(string: url).flatMap { $0.scheme?.lowercased() == "https" && $0.host != nil ? $0 : nil }
    }
}

/// One bot's slash commands in a group or community chat.
public struct GroupBotCommands: Decodable, Equatable, Hashable, Sendable {
    public var user_id: String
    public var username: String
    public var name: String
    public var commands: [BotCommand]

    public init(user_id: String, username: String, name: String, commands: [BotCommand] = []) {
        self.user_id = user_id; self.username = username; self.name = name; self.commands = commands
    }
    enum CodingKeys: String, CodingKey { case user_id, username, name, commands }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        user_id = String(try MediaFile.long(c, .user_id))
        username = try c.decode(String.self, forKey: .username)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? username
        commands = try c.decodeIfPresent([BotCommand].self, forKey: .commands) ?? []
    }
}

/// `bot_group_commands`: slash commands of every bot in a group or community chat.
public struct BotGroupCommandsResult: Decodable, Equatable, Sendable {
    public var bots: [GroupBotCommands]
    public init(bots: [GroupBotCommands] = []) { self.bots = bots }
    enum CodingKeys: String, CodingKey { case bots }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bots = try c.decodeIfPresent([GroupBotCommands].self, forKey: .bots) ?? []
    }
}

/// `bot_web_app_open`: launch parameters for opening a bot's mini-app.
public struct BotWebAppLaunch: Decodable, Equatable, Sendable {
    public var app_id: String
    public var start_param: String?
    public var context_token: String?
    public var query_id: String?
    public var expires_at: Int

    public init(app_id: String, start_param: String? = nil, context_token: String? = nil, query_id: String? = nil, expires_at: Int = 0) {
        self.app_id = app_id; self.start_param = start_param; self.context_token = context_token
        self.query_id = query_id; self.expires_at = expires_at
    }
    enum CodingKeys: String, CodingKey { case app_id, start_param, context_token, query_id, expires_at }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app_id = try c.decode(String.self, forKey: .app_id)
        start_param = try c.decodeIfPresent(String.self, forKey: .start_param).flatMap { $0.isEmpty ? nil : $0 }
        context_token = try c.decodeIfPresent(String.self, forKey: .context_token).flatMap { $0.isEmpty ? nil : $0 }
        query_id = try c.decodeIfPresent(String.self, forKey: .query_id).flatMap { $0.isEmpty ? nil : $0 }
        expires_at = try c.decodeIfPresent(Int.self, forKey: .expires_at) ?? 0
    }
}

/// Live streaming draft from a bot (`ServerFrame.bot_draft`, Bot API `sendMessageDraft`).
public struct BotDraft: Decodable, Equatable, Sendable {
    public var conversation_id: String
    public var sender_id: String
    public var draft_id: String
    public var text: String
    public var entities: [TextEntity]
    public var updated_at: UInt64

    public init(conversation_id: String, sender_id: String, draft_id: String, text: String, entities: [TextEntity] = [], updated_at: UInt64 = 0) {
        self.conversation_id = conversation_id; self.sender_id = sender_id; self.draft_id = draft_id
        self.text = text; self.entities = entities; self.updated_at = updated_at
    }
    enum CodingKeys: String, CodingKey { case conversation_id, sender_id, draft_id, text, entities, updated_at }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        conversation_id = String(try MediaFile.long(c, .conversation_id))
        sender_id = String(try MediaFile.long(c, .sender_id))
        draft_id = String(try MediaFile.long(c, .draft_id))
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        entities = try c.decodeIfPresent([TextEntity].self, forKey: .entities) ?? []
        if let value = try? c.decode(UInt64.self, forKey: .updated_at) {
            updated_at = value
        } else if let text = try? c.decode(String.self, forKey: .updated_at), let value = UInt64(text) {
            updated_at = value
        } else {
            updated_at = 0
        }
    }
}

/// `bot_token_reveal`: the token of a card's one-time ticket. Shown, copied, never kept.
public struct BotToken: Decodable, Equatable, Sendable { public var token: String }

/// Which result of which query a message came from: what `send.via_bot`, `bot_inline_take` and `bot_inline_sent` name.
public struct BotResultRef: Codable, Equatable, Hashable, Sendable {
    public var query_id: String
    public var result_id: String
    public init(query_id: String, result_id: String) { self.query_id = query_id; self.result_id = result_id }
    var payload: [String: Any] { ["query_id": query_id, "result_id": result_id] }
    /// `bot_inline_sent`: the protected chat it went to as well; an open chat is never told this way.
    func sentPayload(conversation: String) -> [String: Any] { payload.merging(["conversation_id": conversation]) { $1 } }
    /// As the bots service gives them: a result's id is 1–64 bytes.
    var valid: Bool { !query_id.isEmpty && query_id.utf8.count <= 128 && (1...64).contains(result_id.utf8.count) }
}

/// An element of a list that is dropped, not fatal, when it cannot be read.
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}
