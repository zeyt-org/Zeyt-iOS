import Foundation

// MARK: - Bots

extension ChatStore {
    /// The server has bots: inline queries, bots' pages, «через @бот». Without it chats with bots look like personal ones.
    public var botsSupported: Bool { client.supports("bots") || demo != nil }

    func makeBotInline() -> BotInline {
        let inline = BotInline(request: { [weak self] op, params in
            guard let self else { throw ChatError.cancelled }
            return try await self.storageRequest(op, params)
        })
        inline.onChange = { [weak self] in self?.notify() }
        return inline
    }

    /// The composer's text changed (`draft`): an inline query of it, or none.
    func inlineDraft(_ text: String, in conversation: String) {
        guard botsSupported, editing == nil else { botInline.reset(); return }
        botInline.update(text: text, conversation: conversation)
    }

    /// A new connection: `@бот запрос` left in the open chat's field gets its panel back without a key pressed.
    func reaskInline() {
        guard botInline.query == nil, editing == nil, let id = selected?.id, let text = drafts[id], BotInline.parse(text) != nil else { return }
        inlineDraft(text, in: id)
    }

    /// The server waits for the bot 15 s at a button and 60 s for a file: its answer, or its
    /// word that there is none, comes a little after.
    static let botAnswerTimeout: TimeInterval = 20, botFileTimeout: TimeInterval = 70

    // MARK: Consent

    /// The consent sheet's answer for the bot of the composer's query. «Продолжить» tells the server (`bot_consent`),
    /// which keeps it for this account, and asks again; «Отмена» keeps the text and sends nothing.
    public func answerInlineConsent(_ allowed: Bool) {
        guard let bot = botInline.query?.bot, botInline.phase == .consent else { return }
        guard allowed else { botInline.answerConsent(false); return }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.setInlineAllowed(true, username: bot)
                self.botInline.answerConsent(true)
            } catch {
                self.setError((error as? ChatError)?.message ?? Strings.Store.sendInterrupted)
            }
        }
    }

    /// «Запретить запросы» (false) on a bot's page, or the consent given (true): kept by the server per person and bot.
    public func setInlineAllowed(_ allowed: Bool, username: String) async throws {
        let info = try await botInfo(username: username)
        _ = try await client.request("bot_consent", ["bot_user_id": info.user_id, "allowed": allowed], as: JSONValue.self)
        botInfos[info.username.lowercased()]?.inline_allowed = allowed
        if allowed { botInline.allowAgain(info.username) }
        notify()
    }

    // MARK: Choosing a result

    /// A result tapped (point 3): it goes from the person «через @бот», and the composer is empty
    /// again. An open chat names the result to the server, which makes the message of the bot's object; a protected one
    /// takes the file (`bot_inline_take`), downloads it, and sends it sealed as the person's own (`sendBotFile`).
    /// Returns the message's key for the tile's progress and «Отмена»; nil when nothing was started.
    @discardableResult
    public func sendInlineResult(_ item: BotInlineItem) -> String? {
        guard botsSupported, outboxReady, let query = botInline.query, let queryID = botInline.queryID(of: item.id), let conversation = botInline.conversation,
              botInline.items.contains(where: { $0.id == item.id }) else { return nil }
        let result = BotResultRef(query_id: queryID, result_id: item.id)
        guard result.valid else { return nil }
        // A protected chat's result already being prepared goes once: a second tap on its row or tile is not another send.
        if shownTakes.values.contains(where: { $0.result == item.id }) { return nil }
        // An open chat's result is the server's to make; a protected one's is a file this device takes.
        guard isClosed(conversation) || known(conversation)?.isProtected == true ? hasRoomForFiles(botFiles.count + 1) : hasRoomForWords() else {
            setError(Strings.Store.waitSending); return nil
        }
        let key = ChatIDs.messageKey()
        // The demonstration's protected chat has no media storage: it shows the tile's progress and «Отмена» as a
        // protected chat's download would, then sends as an open chat does.
        if demo != nil, let chat = known(conversation), chat.isProtected {
            demoTake(key: key, item: item, result: result, chat: chat, query: query)
            return key
        }
        switch sealing(conversation, marked: false, shared: false) {
        case .waits:
            setError(Strings.Store.sendInterrupted); return nil
        case .open:
            guard let chat = known(conversation) ?? selected.flatMap({ $0.id == conversation ? $0 : nil }) else { return nil }
            var message = PendingMessage(key: key, conversation: chat.id, conversation_name: chat.name, is_saved: chat.is_saved, text: "",
                                         displayText: item.title ?? Self.inlineLabel(item), status: .sending)
            message.bot_result = result
            if chat.isShared { message.shared = true }
            Task { [weak self] in await self?.transmit(message) }
        case .sealed(let chat):
            // The result stays in the panel with its progress until the file is ready (point 3).
            let run = runID
            inlineTakes[key] = InlineTake(result: item.id, share: 0, conversation: chat.id, query: query)
            botFiles[key] = Task { [weak self] in
                await self?.takeSealed(key: key, chat: chat, query: query, result: result, title: item.title, run: run)
                self?.inlineTakes[key] = nil
                self?.notify()
            }
            usedInlineBot(query.bot)
            notify()
            return key
        }
        usedInlineBot(query.bot)
        clearInlineText(conversation, query)
        notify()
        return key
    }

    /// A protected chat's result: the file or text of it, and the bot's id for the sealed mark.
    private func takeSealed(key: String, chat: Conversation, query: BotInline.Query, result: BotResultRef, title: String?, run: Int) async {
        await runBotTask(key: key, run: run) { [weak self] in
            guard let self else { throw ChatError.cancelled }
            let taken = try await self.client.request("bot_inline_take", result.payload, timeout: Self.botFileTimeout, as: BotInlineFile.self)
            let info = try await self.botInfo(username: query.bot)
            guard let id = Int64(info.user_id) else { throw ChatError.server(code: 502, message: Strings.Store.sendInterrupted) }
            let via = ViaBot(id: id, username: info.username)
            if let source = taken.source {
                let message = try await self.botFileMessage(key: key, chat: chat, source: source, caption: taken.caption ?? "", entities: taken.entities,
                                                            via: via, result: result)
                if self.botFiles[key] != nil { self.clearInlineText(chat.id, query) }
                return message
            }
            // An article: its text, sealed with the mark.
            let text = (taken.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.unicodeScalars.count <= OutboxLimits.textCodePoints else { throw BotFileIntake.bad }
            var message = PendingMessage(key: key, conversation: chat.id, conversation_name: chat.name, is_saved: chat.is_saved, text: text,
                                         displayText: title, status: .sending)
            let runs = TextEntity.trimmed(taken.entities, in: taken.text ?? "")
            message.entities = runs.isEmpty ? nil : runs
            message.via_bot = via; message.bot_result = result; message.sealed = true
            if chat.isShared { message.shared = true }
            self.clearInlineText(chat.id, query)
            return message
        }
    }

    /// A protected chat's result being taken, by the key its message will have: the tile shows its share and «Отмена».
    /// It belongs to the query it was chosen from: another query's results may have the same ids.
    public struct InlineTake: Equatable, Sendable {
        public var result: String
        public var share: Double
        public var conversation: String
        public var query: BotInline.Query
    }

    /// The results being taken of the query the panel shows now.
    public var shownTakes: [String: InlineTake] {
        inlineTakes.filter { $0.value.conversation == botInline.conversation && $0.value.query == botInline.query }
    }

    private func demoTake(key: String, item: BotInlineItem, result: BotResultRef, chat: Conversation, query: BotInline.Query) {
        inlineTakes[key] = InlineTake(result: item.id, share: 0, conversation: chat.id, query: query)
        botFiles[key] = Task { [weak self] in
            for step in 1...25 {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard let self, !Task.isCancelled, self.botFiles[key] != nil else { return }
                self.inlineTakes[key]?.share = Double(step) / 25
                self.notify()
            }
            guard let self, self.botFiles.removeValue(forKey: key) != nil else { return }
            self.inlineTakes[key] = nil
            var message = PendingMessage(key: key, conversation: chat.id, conversation_name: chat.name, is_saved: chat.is_saved, text: "",
                                         displayText: item.title ?? Self.inlineLabel(item), status: .sending)
            message.bot_result = result
            self.usedInlineBot(query.bot)
            self.clearInlineText(chat.id, query)
            await self.transmit(message)
        }
        notify()
    }

    /// The bot's answer goes out: the `@бот запрос` it was chosen from is spent, and nothing else. A protected chat's result
    /// is prepared for seconds, and by then the person may be writing something new, in this chat or another.
    private func clearInlineText(_ conversation: String, _ query: BotInline.Query) {
        if botInline.conversation == conversation, botInline.query == query { botInline.reset() }
        guard let text = drafts[conversation], BotInline.parse(text) == query else { return }
        drafts[conversation] = ""; draftChanged(conversation)
        if composerLinkChat == conversation { resetLink() }
    }

    /// The bots service hears that a protected chat's result went (for the bot's `chosen_inline_result`), and to which
    /// chat: only for a protected chat, the server refuses it for an open one.
    func inlineSent(_ result: BotResultRef, conversation: String) {
        Task { [weak self] in _ = try? await self?.client.request("bot_inline_sent", result.sentPayload(conversation: conversation), as: JSONValue.self) }
    }

    static func inlineLabel(_ item: BotInlineItem) -> String {
        switch item.kind {
        case "video", "gif": Strings.Chat.previewVideo
        case "photo": Strings.Chat.previewPhoto
        default: item.description ?? item.text ?? ""
        }
    }

    // MARK: A bot's file into a protected chat

    /// Sends a bot's file into a protected chat as the person's own attachment, marked «через @бот»: downloaded and
    /// checked here (BotFileIntake), then queued as any picked photo, video or file — the queue makes its thumbnail,
    /// encrypts it under a new key, uploads it and seals the message with `via_bot`. Returns the message's key: the
    /// download reports to `onBotFileProgress` under it, the upload to `onUploadProgress`, and `cancelBotFile` stops
    /// either. nil when nothing was started; why is in the error.
    ///
    /// An open chat takes the bot's object as it is (`send` with `via_bot {query_id, result_id}`): this is not for it.
    @discardableResult
    public func sendBotFile(_ source: BotFileSource, caption: String = "", entities: [TextEntity] = [], via: ViaBot, to conversation: String,
                            result: BotResultRef? = nil, intake: BotFileIntake = BotFileIntake()) -> String? {
        guard outboxReady, via.valid else { return nil }
        guard case .sealed(let chat) = sealing(conversation, marked: false, shared: false) else {
            setError(Strings.Store.sendInterrupted); return nil
        }
        if !hasRoomForFiles(botFiles.count + 1) { setError(Strings.Store.waitSending); return nil }
        let key = ChatIDs.messageKey()
        let run = runID
        botFiles[key] = Task { [weak self] in
            await self?.runBotTask(key: key, run: run) { [weak self] in
                guard let self else { throw ChatError.cancelled }
                return try await self.botFileMessage(key: key, chat: chat, source: source, caption: caption, entities: entities, via: via,
                                                     result: result, intake: intake)
            }
        }
        notify()
        return key
    }

    /// The message of a bot's file: downloaded, checked and made the person's own.
    private func botFileMessage(key: String, chat: Conversation, source: BotFileSource, caption: String, entities: [TextEntity], via: ViaBot,
                                result: BotResultRef?, intake: BotFileIntake = BotFileIntake()) async throws -> PendingMessage {
        guard storageReady else { throw ChatError.server(code: 0, message: Strings.Store.attachmentsLater) }
        let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.unicodeScalars.count <= OutboxLimits.textCodePoints else { throw BotFileIntake.bad }
        let runs = TextEntity.trimmed(entities, in: caption)
        let draft = try await intake.prepare(source) { [weak self] share in
            Task { @MainActor in
                guard let self else { return }
                self.onBotFileProgress?(key, share)
                if self.inlineTakes[key] != nil, Int(share * 100) != Int((self.inlineTakes[key]?.share ?? 0) * 100) {
                    self.inlineTakes[key]?.share = share
                    self.notify()
                }
            }
        }
        var message = PendingMessage(key: key, conversation: chat.id, conversation_name: chat.name, is_saved: chat.is_saved, text: text,
                                     status: .sending, entities: runs.isEmpty ? nil : runs)
        switch draft {
        case .photo(let photo): message.photo = photo
        case .media(let media):
            message.media = media
            if media.kind == .video, text.isEmpty { message.displayText = Strings.Chat.previewVideo }
        }
        message.via_bot = via
        message.bot_result = result
        message.sealed = true
        if chat.isShared { message.shared = true }
        return message
    }

    /// Runs what makes a bot's message, then queues it — unless it was cancelled meanwhile, when its file is dropped.
    private func runBotTask(key: String, run: Int, make: @escaping @MainActor () async throws -> PendingMessage) async {
        do {
            let message = try await make()
            guard !Task.isCancelled, runID == run, botFiles.removeValue(forKey: key) != nil else {
                if let file = message.media?.file { try? FileManager.default.removeItem(at: file) }
                return
            }
            await transmit(message)
        } catch {
            guard botFiles.removeValue(forKey: key) != nil else { return }
            if !(error is CancellationError), (error as? ChatError) != .cancelled, runID == run {
                setError((error as? ChatError)?.message ?? Strings.Store.sendInterrupted)
            }
            notify()
        }
    }

    /// Whether a bot's result is still being taken, downloaded and checked: its message is not in the queue yet.
    public func preparingBotFile(_ key: String) -> Bool { botFiles[key] != nil }

    /// «Отмена» on a bot's result: stops the download, or the upload once it is queued. False once the message itself is
    /// on its way (`cancelUpload`).
    @discardableResult public func cancelBotFile(_ key: String) -> Bool {
        if let work = botFiles.removeValue(forKey: key) { work.cancel(); inlineTakes[key] = nil; notify(); return true }
        return cancelUpload(key)
    }

    // MARK: Buttons

    /// A button with `callback_data` pressed under a bot's message: the bot's answer, or an empty one when it did not
    /// answer within 15 s. The screen shows a spinner on the button meanwhile.
    public func botCallback(_ message: Message, data: String) async throws -> BotCallbackAnswer {
        guard openToBots(message.conversation_id) else { throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required") }
        var params: [String: Any] = ["data": data]
        if let inline = message.inline_id { params["inline_id"] = inline } else { params["message_id"] = message.id }
        return try await client.request("bot_callback", params, timeout: Self.botAnswerTimeout, as: BotCallbackAnswer.self)
    }

    /// The bot's keyboard of the open chat (Bot API `ReplyKeyboardMarkup`), from its latest message that set one;
    /// none once a later message removed it. A one-time keyboard that was used stays, folded (`botKeyboardUsed`): the button by the field brings it back. A forced reply too.
    public func botKeyboard() -> (message: Message, keyboard: ReplyKeyboard)? {
        guard botsSupported, let chat = selected, chat.isBot || chat.isGroup, !knownProtected(chat.id) else { return nil }
        let rows = window?.attached ?? messages
        guard let latest = rows.last(where: { $0.sender_is_bot == true && $0.reply_keyboard != nil }), let keyboard = latest.reply_keyboard else { return nil }
        switch keyboard {
        case .remove: return nil
        case .forceReply where rows.contains(where: { $0.reply_to_id == latest.id && $0.sender_id == selfID }): return nil
        default: return (latest, keyboard)
        }
    }

    /// A one-time keyboard of this message was used: it shows folded until the person opens it again.
    public func botKeyboardUsed(_ messageID: String) -> Bool { usedKeyboards.contains(messageID) }

    /// A button of the bot's keyboard: its words go as a message; a one-time keyboard folds.
    public func sendKeyboardButton(_ text: String, of message: Message) {
        guard !knownProtected(message.conversation_id) else { return }
        usedKeyboards.insert(message.id)
        send(text)
    }

    // MARK: Bot API v1.2

    /// The chat is protected as this device knows it, by its row or by what it remembers of it.
    func knownProtected(_ conversationID: String) -> Bool {
        known(conversationID)?.isProtected == true || (guardsChats && protectedChats.holds(conversationID))
    }

    /// The buttons a message shows. In a protected chat none, not even under what was written before it turned so: open
    /// messages are the server's to give, and a press would go to whoever it names.
    public func shownButtons(_ message: Message) -> InlineKeyboard? {
        knownProtected(message.conversation_id) ? nil : message.reply_markup
    }

    /// Whether a bot can be in the chat at all: never in a protected one. What the server
    /// says of bots there — a draft, a list of commands — is not a bot's, and is neither taken nor shown: a replaced
    /// server would put its own words into a protected chat that way. A chat not yet known for an open one waits.
    public func openToBots(_ conversationID: String) -> Bool {
        guard known(conversationID)?.isProtected != true, case .open = sealing(conversationID) else { return false }
        return true
    }

    /// The draft the chat shows. A chat may have turned protected since it came.
    public func shownBotDraft(_ conversationID: String) -> BotDraft? {
        guard let draft = botDrafts[conversationID], !draft.text.isEmpty, openToBots(conversationID) else { return nil }
        return draft
    }

    /// Receives a live streaming draft frame (`ServerFrame.bot_draft`) for a conversation; of a protected one, never.
    /// Keeps the ephemeral draft until a final message from the same sender arrives or `botDraftTimeout` (10 s) of silence elapses.
    public func receiveBotDraft(_ draft: BotDraft) {
        let id = draft.conversation_id
        guard !id.isEmpty else { return }
        guard openToBots(id) else { clearBotDraft(conversationID: id); return }
        botDraftTimers.removeValue(forKey: id)?.cancel()
        if draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if botDrafts.removeValue(forKey: id) != nil { notify() }
            return
        }
        botDrafts[id] = draft
        let timeout = max(0.05, botDraftTimeout)
        let draftID = draft.draft_id
        let updatedAt = draft.updated_at
        let text = draft.text
        botDraftTimers[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            guard let current = self.botDrafts[id], current.draft_id == draftID, current.updated_at == updatedAt, current.text == text else { return }
            self.botDraftTimers[id] = nil
            self.botDrafts[id] = nil
            self.notify()
        }
        notify()
    }

    /// Clears an active streaming bot draft for a conversation (optionally only when matching `senderID`).
    public func clearBotDraft(conversationID: String, senderID: String? = nil) {
        guard let current = botDrafts[conversationID] else { return }
        if let senderID, current.sender_id != senderID { return }
        botDraftTimers.removeValue(forKey: conversationID)?.cancel()
        botDrafts[conversationID] = nil
        notify()
    }

    /// `bot_inline_preview`: fetches a short-lived signed preview URL for a previewable inline item.
    public func botInlinePreview(queryID: String, resultID: String) async throws -> BotInlinePreview {
        let ref = BotResultRef(query_id: queryID, result_id: resultID)
        guard ref.valid else { throw ChatError.server(code: 400, message: Strings.Bots.inlinePreviewFailed) }
        return try await client.request("bot_inline_preview", ref.payload, as: BotInlinePreview.self)
    }

    /// `bot_group_commands`: loads slash commands of all bots in a group or community section and caches by `conversationID`.
    public func loadGroupBotCommands(conversationID: String, force: Bool = false) async {
        guard botsSupported, !conversationID.isEmpty, openToBots(conversationID) else { return }
        if !force, groupBotCommands[conversationID] != nil { return }
        // Once at a time; a failed ask waits a while (below) before the next.
        guard groupBotCommandsAsked.insert(conversationID).inserted || force else { return }
        do {
            let result = try await client.request("bot_group_commands", ["conversation_id": conversationID], as: BotGroupCommandsResult.self)
            groupBotCommands[conversationID] = result.bots
            notify()
        } catch {
            // Asked again a while later, not on every redraw of the group's screen.
            let run = runID
            try? await Task.sleep(nanoseconds: UInt64(Self.botPageRetry * 1_000_000_000))
            if run == runID { groupBotCommandsAsked.remove(conversationID) }
        }
    }

    /// Cached group bot commands for a group or community section; fetches once in the background if not yet cached.
    public func knownGroupBotCommands(_ conversationID: String) -> [GroupBotCommands] {
        guard botsSupported, !conversationID.isEmpty, openToBots(conversationID) else { return [] }
        if let cached = groupBotCommands[conversationID] { return cached }
        if !groupBotCommandsAsked.contains(conversationID) {
            Task { [weak self] in await self?.loadGroupBotCommands(conversationID: conversationID) }
        }
        return []
    }

    /// `bot_web_app_open`: obtains launch parameters for opening a bot's mini-app.
    public func openBotWebApp(botUserID: String, conversationID: String? = nil, appID: String, startParam: String? = nil, mode: String = "compact") async throws -> BotWebAppLaunch {
        var params: [String: Any] = ["bot_user_id": botUserID, "app_id": appID, "mode": mode]
        // From the inline results over a protected chat the app opens for the person alone: the bot is not told of the chat.
        if let conversationID, !conversationID.isEmpty, !knownProtected(conversationID) { params["conversation_id"] = conversationID }
        if let startParam, !startParam.isEmpty { params["start_param"] = startParam }
        return try await client.request("bot_web_app_open", params, as: BotWebAppLaunch.self)
    }

    /// `bot_web_app_data`: sends data from a `KeyboardButton.web_app` mini-app back to the bot
    /// (≤ 4096 bytes). Only into an open chat: a bot is never in a protected one, and `guardsChats` refuses it there.
    public func sendBotWebAppData(conversationID: String, botUserID: String, buttonText: String, data: String) async throws {
        guard openToBots(conversationID) else { throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required") }
        guard data.utf8.count <= 4096 else { throw ChatError.server(code: 400, message: Strings.Error.messageTooLong) }
        let params: [String: Any] = ["conversation_id": conversationID, "bot_user_id": botUserID, "button_text": buttonText, "data": data]
        _ = try await client.request("bot_web_app_data", params, as: EmptyPayload.self)
    }

    /// A bot's account, as a person or member row names it: `bot:<uuid>`.
    public nonisolated static func isBotAccount(_ account: String?) -> Bool { account?.hasPrefix("bot:") == true }

    /// Whether a person of a list of people is a bot: by the account, by my chat with it, or by its page. Someone I have a
    /// protected chat with is a person, whenever and from wherever a bot's page under their id came — else they could not
    /// be added to a protected group. A bot's account alone decides before that: it is what would be added.
    public func isBot(_ person: Person) -> Bool {
        if Self.isBotAccount(person.mobile_account_id) { return true }
        guard !isProtectedPerson(user: person.id, account: person.mobile_account_id) else { return false }
        return conversations.contains { $0.isBot && $0.peer_id == person.id } || cachedBot(userID: person.id) != nil
    }

    // MARK: Bots' pages and @Bots

    /// A bot's page (`bot_info`): its name, description, commands, menu button and inline placeholder.
    public func botInfo(username: String, conversationID: String? = nil) async throws -> BotInfo {
        let name = username.lowercased()
        if conversationID == nil, let known = botInfos[name] { return known }
        var params: [String: Any] = ["username": username]
        if let conversationID, !conversationID.isEmpty, !knownProtected(conversationID) { params["conversation_id"] = conversationID }
        let info = try await client.request("bot_info", params, as: BotInfo.self)
        return try keep(info, asked: info.username.lowercased() == name)
    }

    /// Keeps a bot's page only if it is the one asked for, and not under the id of a person I have a protected chat with:
    /// a replaced server would put a bot in someone else's place.
    private func keep(_ info: BotInfo, asked: Bool) throws -> BotInfo {
        guard asked, !isProtectedPerson(user: info.user_id, account: nil) else { throw ChatError.server(code: 502, message: Strings.Error.badResponse) }
        botInfos[info.username.lowercased()] = info
        return info
    }

    /// A bot's page by its account, as a chat row names its peer.
    public func botInfo(userID: String, conversationID: String? = nil) async throws -> BotInfo {
        if conversationID == nil, let known = botInfos.values.first(where: { $0.user_id == userID }) { return known }
        var params: [String: Any] = ["user_id": userID]
        if let conversationID, !conversationID.isEmpty, !knownProtected(conversationID) { params["conversation_id"] = conversationID }
        let info = try await client.request("bot_info", params, as: BotInfo.self)
        return try keep(info, asked: info.user_id == userID)
    }

    /// «Показать» on a token's card in @Bots: the token of its one-time ticket. Never kept here.
    public func revealBotToken(ticket: String) async throws -> String {
        try await client.request("bot_token_reveal", ["ticket": ticket], as: BotToken.self).token
    }

    /// The page of an open chat's bot, when it is known; asked for once otherwise, and the screen hears when it comes.
    public func knownBot(_ chat: Conversation) -> BotInfo? {
        guard chat.isBot, botsSupported, !isProtectedPerson(user: chat.peer_id, account: chat.mobile_account_id) else { return nil }
        if let known = botInfos.values.first(where: { $0.user_id == chat.peer_id }) { return known }
        if botPagesAsked.insert(chat.peer_id).inserted {
            Task { [weak self] in
                guard let self else { return }
                if (try? await self.botInfo(userID: chat.peer_id, conversationID: chat.id)) != nil { self.notify() } else { await self.askBotPageLater(chat.peer_id) }
            }
        }
        return nil
    }

    /// A bot's page that could not be had is asked for again a while later, not on every redraw of the screen.
    private func askBotPageLater(_ key: String) async {
        let run = runID
        try? await Task.sleep(nanoseconds: UInt64(Self.botPageRetry * 1_000_000_000))
        guard run == runID else { return }
        botPagesAsked.remove(key)
    }
    static var botPageRetry: TimeInterval = 30

    /// A bot's page by its username, when it is known; asked for once otherwise (the inline placeholder).
    public func knownBot(username: String) -> BotInfo? {
        guard botsSupported else { return nil }
        let name = username.lowercased()
        if let known = botInfos[name] { return known }
        if botPagesAsked.insert("@" + name).inserted {
            Task { [weak self] in
                guard let self else { return }
                if (try? await self.botInfo(username: username)) != nil { self.notify() } else { await self.askBotPageLater("@" + name) }
            }
        }
        return nil
    }

    /// A bot's commands for the «/» menu: the ones used last first, then the bot's order.
    public func botCommands(_ bot: BotInfo) -> [BotCommand] {
        let used = UserDefaults.standard.stringArray(forKey: commandsKey(bot.username)) ?? []
        let rank = Dictionary(used.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return bot.commands.enumerated().sorted { a, b in
            switch (rank[a.element.command], rank[b.element.command]) {
            case let (x?, y?): x < y
            case (_?, nil): true
            case (nil, _?): false
            default: a.offset < b.offset
            }
        }.map(\.element)
    }

    /// The bot a message's buttons belong to: the one it came through, else its sender.
    public func botUsername(of message: Message) async -> String? {
        if let via = message.via_bot { return via.username }
        return try? await botInfo(userID: message.sender_id).username
    }

    /// A bot's button `switch_inline_query`: the chosen chat opens with `@bot query` in its field.
    public func startInline(bot: String, query: String, in chat: Conversation) {
        open(chat)
        draft("@" + bot + " " + query)
    }

    /// `zeyt.me/<bot>?start=<param>` (BotLink): the bot's chat, made if there is none; with a parameter, «Начать» there sends
    /// `/start <param>` (even in a chat that has messages).
    public func openBotLink(_ link: BotLink.Target) async throws {
        let info = try await botInfo(username: link.bot)
        if let start = link.start { botStarts[info.user_id] = start } else { botStarts[info.user_id] = nil }
        if let chat = conversations.first(where: { !$0.isGroup && !$0.is_saved && $0.peer_id == info.user_id }) { open(chat) }
        else { create(person: Person(id: info.user_id, name: info.name, username: info.username)) }
        notify()
    }

    /// «Начать» of a bot's chat: `/start`, with the parameter its link brought.
    public func startBot() {
        guard let chat = selected, chat.isBot else { return }
        let start = botStarts.removeValue(forKey: chat.peer_id)
        send("/start" + (start.map { " " + $0 } ?? ""))
    }

    /// A bot already asked for, by its chat id: what a page shows without asking again.
    public func cachedBot(userID: String) -> BotInfo? { botInfos.values.first { $0.user_id == userID } }

    /// «Перезапустить бота» on a stopped bot's page: unblocked, then /start in its chat when that chat is open.
    public func restartBot(_ chat: Conversation) async throws {
        try await setBlocked(chat.peer_id, false)
        if selected?.id == chat.id { send("/start") }
    }

    /// A command picked from the menu goes as a message, and moves to the top of it.
    public func sendBotCommand(_ command: BotCommand, of bot: BotInfo) {
        sendGroupBotCommand(command, username: bot.username, targetUsername: false)
    }

    /// A command picked from a group or 1:1 bot menu: appends `@username` when multiple bots share the chat.
    public func sendGroupBotCommand(_ command: BotCommand, username: String, targetUsername: Bool) {
        var used = (UserDefaults.standard.stringArray(forKey: commandsKey(username)) ?? []).filter { $0 != command.command }
        used.insert(command.command, at: 0)
        UserDefaults.standard.set(Array(used.prefix(20)), forKey: commandsKey(username))
        let suffix = targetUsername && !username.isEmpty ? "@" + username : ""
        send("/" + command.command + suffix)
    }

    private func commandsKey(_ bot: String) -> String { "bots.commands.\(account).\(bot.lowercased())" }

    // MARK: Recent inline bots

    private var recentInlineKey: String { Self.recentInlineKey(account) }
    static func recentInlineKey(_ account: String) -> String { "bots.recent-inline.\(account)" }
    static let recentInlineCount = 8

    /// The inline bots this account used, the last first: shown when the composer holds only `@`.
    public var recentInlineBots: [String] {
        (UserDefaults.standard.stringArray(forKey: recentInlineKey) ?? []).filter { BotInline.parse("@\($0) ") != nil }
    }

    func usedInlineBot(_ username: String) {
        var list = recentInlineBots.filter { $0.lowercased() != username.lowercased() }
        list.insert(username, at: 0)
        UserDefaults.standard.set(Array(list.prefix(Self.recentInlineCount)), forKey: recentInlineKey)
    }

    /// Signing out takes them away with the rest of the account's traces on the phone.
    /// With the recent bots goes the order of commands this account left on the phone.
    public nonisolated static func forgetRecentInlineBots(account: String) {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: "bots.recent-inline.\(account)")
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("bots.commands.\(account).") { defaults.removeObject(forKey: key) }
    }
}
