import Foundation
import SwiftUI
import UIKit

/// Routes the intents the Oplexx-based controllers emit to the store.
/// Every event is checked against the account and the open conversation it was produced for.
@MainActor struct ChatActionDispatcher {
    let session: ChatSession
    unowned let host: ChatHostController

    func handle(_ event: [String: String]) {
        let store = session.store
        guard event["account"] == store.account, let action = event["action"] else { return }
        // A tile of a protected chat's album is no message: what is done to it is done to the album's (SealedAlbum).
        // Only a selection carries a list of messages in `id`; a recorded voice message brings its levels there.
        var id = event["id"] ?? ""
        let text = event["text"] ?? ""
        if !id.contains(",") { id = SealedAlbum.host(id) }
        else if ["forward", "deleteMany", "forwardSpace"].contains(event["action"] ?? "") { id = SealedAlbum.hosts(id.split(separator: ",").map(String.init)).joined(separator: ",") }
        let conversation = event["conversation"] ?? ""
        guard conversation == (store.selected?.id ?? "") else { return }
        // The words being written name no message: none is looked for among the loaded ones with every key.
        let message = action == "draft" ? nil : store.messages.first { $0.id == id && $0.conversation_id == store.selected?.id }
        // Selected messages at once (`forward_messages`): their ids, comma-separated.
        // Only these two take a list: a recorded voice message brings its levels in `id`, comma-separated too.
        if id.contains(","), action == "forward" || action == "deleteMany" {
            let ids = id.split(separator: ",").map(String.init)
            if action == "deleteMany" { store.delete(ids, forEveryone: text == "all") }
            else if text.isEmpty { store.forward(ids, to: nil) } else if let target = store.conversations.first(where: { $0.id == text }) { store.forward(ids, to: target) }
            return
        }
        switch action {
        case "nativeError": host.fallback(reason: "controller")
        case "open": store.open(id: id)
        case "openSaved": store.openSaved()
        case "requestAccept":
            let target = id.isEmpty ? (store.selected?.id ?? "") : id
            guard !target.isEmpty else { return }
            Task { @MainActor [store] in
                do { try await store.acceptRequest(target) }
                catch { store.onNotice?(Strings.Chat.requestActionFailed, (error as? ChatError)?.message ?? Strings.Error.checkConnection) }
            }
        case "requestDecline":
            let target = id.isEmpty ? (store.selected?.id ?? "") : id
            guard !target.isEmpty else { return }
            let block = text == "block"
            Task { @MainActor [store] in
                do { try await store.declineRequest(target, block: block) }
                catch { store.onNotice?(Strings.Chat.requestActionFailed, (error as? ChatError)?.message ?? Strings.Error.checkConnection) }
            }
        // «Продолжить без сверки», after its question (KeyHoldBar.swift).
        case "goOnUnverified":
            Task { @MainActor [store] in
                if await !store.goOnUnverified(id) { store.onNotice?(Strings.Chat.keyHoldFailed, Strings.Common.tryAgain) }
            }
        // Communities among the chats.
        // As Discord, a community opens on a chat with its messages; its page with every chat and room lies under it.
        case "openSpace": host.enterCommunity(id)
        // An invitation to a community answered on its card: joined, it opens.
        case "inviteAnswer":
            Task { @MainActor [store, host] in
                do {
                    if let joined = try await store.answerInvite(id, join: text == "join") { host.enterCommunity(joined) }
                } catch {
                    ChatInviteCell.answerFailed(id)
                    store.onNotice?(Strings.SpaceInvite.answerFailed, (error as? ChatError)?.message ?? Strings.Error.checkConnection)
                }
            }
        // «Переслать в…» a community: its chats to pick from (ForwardChannelsSheet); `id` holds the messages, comma-separated.
        case "forwardSpace": host.forwardToCommunity(text, messages: id.split(separator: ",").map(String.init))
        // Another chat of the community from the strip over its chat; a voice room opens its lobby.
        case "openSection":
            if let open = store.selected, let spaceID = open.space_id, let space = store.space(spaceID), let section = space.section(id), section.id != open.id {
                if section.isVoice { CallCenter.shared.openVoice(space, section) } else { store.openSection(space, section) }
            }
        case "findSpace": host.showCommunity(.preview(text))
        case "newCommunity": host.showCommunity(.create)
        case "pinSpace", "muteSpace", "archiveSpace", "leaveSpace": arrangeSpace(action, id: id, flag: flag(text) ?? false)
        case "readSpace": store.markSpaceRead(id)
        case "communityRules": host.showCommunityRules()
        case "back": if !host.popProfile() && !host.popGroupPage() { store.back() }
        case "refresh": store.retryConnection()
        case "refreshMedia": session.refreshMediaTicket()
        case "info":
            // Saved Messages open the same profile page, with the bookmark and the media.
            // A community's channel has no page of its own: its community's is in «Сообщества».
            if store.selected?.isSection == true { break }
            if store.selected?.isGroup == true { host.showGroupInfo() } else { host.showProfile() }
        case "call": if let selected = store.selected { CallCenter.shared.call(selected, video: text == "video") }
        case "videoChat": if let selected = store.selected, selected.isGroup { CallCenter.shared.openVideoChat(selected, photo: session.groupPhotoURL(selected)) }
        case "nextMention": store.nextMention()
        // Threads of a community's chat.
        case "threadOpen":
            if let thread = message?.thread { store.openThread(thread) } else if let message, store.commentsOpen { store.openComments(message) }
        case "threadCreate": if message != nil, message?.thread == nil { store.startThread(root: id, title: text) }
        case "threadEdit": if let thread = store.openThread ?? message?.thread, thread.root_id == id { store.changeThread(thread, text, value: event["value"] ?? "") }
        case "threads": host.showThreads()
        case "readers": if message != nil { host.showReaders(id) }
        case "reactors": if message != nil { host.showReactors(id, emoji: text.isEmpty ? nil : text) }
        case "moderate": if message != nil { host.showModeration(id) }
        case "invite": if let code = InviteCode.parse(text) { store.openInvite(code) }
        case "joinRequests": host.showJoinRequests()
        case "pinnedList": host.showPinnedList()
        // Polls.
        case "newPoll": host.showPollComposer()
        case "vote": if message != nil { store.vote(id, options: text.split(separator: ",").compactMap { Int($0) }) }
        case "unvote": if message != nil { store.vote(id, options: []) }
        case "closePoll": if message != nil { store.closePoll(id) }
        case "pollResults": if message != nil { host.showPollResults(id) }
        // Apps.
        case "newApp": host.showAppPicker()
        case "openApp":
            if let message, message.app != nil {
                let author = message.sender_id == store.selfID ? Strings.Chat.youLower : message.sender_name ?? store.selected?.name
                host.showApp(id, author: author)
            }
        case "memberProfile": host.showMemberProfile(id)
        case "closeInfo": host.popProfile(); store.closeInfo()
        case "mediaCategory": if let category = MediaCategory(rawValue: text) { store.mediaCategory(category) }
        case "mediaMore": store.mediaMore()
        case "mediaRetry": store.mediaRetry()
        case "pinConversation": store.setConversationPreference("pin", flag(text))
        case "muteConversation": store.setConversationPreference("mute", flag(text))
        case "mediaJump": store.mediaJump(id)
        case "newChat": host.showNewChat()
        case "search": store.openSearch()
        case "query": store.query(text)
        case "searchMore": store.searchMore()
        // A person found by the search: their page, as from anywhere else (PersonProfile), with «Написать» on it.
        case "createPerson":
            if let person = store.listPeople.first(where: { $0.id == id }) {
                host.showPerson(.init(user: person.id, account: person.mobile_account_id, name: person.name, username: person.username))
            }
        case "listQuery": store.setListQuery(text)
        case "listSearchMore": store.listSearchMore()
        case "openMessage":
            // What the search found may be in a community's channel, which its answer names.
            if let hit = store.listHits.first(where: { $0.id == id && $0.conversation_id == text }) { store.openFound(hit) } else { store.openMessage(id, in: text) }
        case "saveFolder": if let draft = FolderDraft.parse(text) { store.folderError = ""; store.saveFolder(draft) }
        case "deleteFolder": store.folderError = ""; store.deleteFolder(id)
        case "reorderFolders":
            store.folderError = ""
            if let ids = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String] { store.reorderFolders(ids) }
        // A token's card in @Bots is a line that opens its sheet, not a jump.
        case "jump" where message?.service?.type == "bot_token":
            if let ticket = message?.service?.ticket, let bot = message?.service?.bot_username { host.showBotToken(ticket: ticket, bot: bot) }
        case "jump": store.jump(to: id)
        // Bots (8 and 14).
        case "inlinePick": if let item = store.botInline.items.first(where: { $0.id == id }) { store.sendInlineResult(item) }
        case "inlinePreview":
            if let item = store.botInline.items.first(where: { $0.id == id }), item.previewable, let queryID = store.botInline.queryID(of: id) {
                host.showBotInlinePreview(item: item, queryID: queryID)
            }
        case "inlineButton":
            guard let button = store.botInline.button, let botName = store.botInline.query?.bot else { break }
            let chatID = store.selected?.id
            Task { @MainActor [store, host] in
                if let app = button.web_app {
                    guard let info = try? await store.botInfo(username: botName, conversationID: chatID) else { return }
                    host.openBotWebApp(botUserID: info.user_id, conversationID: chatID, action: app, mode: "inline", buttonText: button.text)
                } else if let start = button.start_parameter {
                    try? await store.openBotLink(.init(bot: botName, start: start))
                }
            }
        case "inlineCancel": store.cancelBotFile(id)
        case "inlineRetry": store.botInline.retry()
        case "inlineMore": store.botInline.loadMore()
        case "inlineConsent": store.answerInlineConsent(text == "yes")
        case "botStart": store.startBot()
        case "loadGroupBotCommands":
            if let chat = store.selected, chat.isGroup {
                Task { @MainActor [store] in await store.loadGroupBotCommands(conversationID: chat.id, force: false) }
            }
        case "botCommand":
            if let chat = store.selected, chat.isBot, let bot = store.knownBot(chat), let command = bot.commands.first(where: { $0.command == text }) {
                store.sendBotCommand(command, of: bot)
            } else if let chat = store.selected, chat.isGroup {
                let botName = event["bot"] ?? ""
                let target = event["target"] == "1"
                let groupBots = store.knownGroupBotCommands(chat.id)
                let match = groupBots.first { botName.isEmpty || $0.username.lowercased() == botName.lowercased() }
                    .flatMap { bot in bot.commands.first(where: { $0.command == text }).map { (bot.username, $0) } }
                if let (username, command) = match {
                    store.sendGroupBotCommand(command, username: username, targetUsername: target)
                } else {
                    store.send("/" + text + (target && !botName.isEmpty ? "@" + botName : ""))
                }
            }
        case "openBot": host.showBot(username: text)
        case "botMenuWebApp":
            if let chat = store.selected, chat.isBot, let info = store.knownBot(chat), let app = info.menu_button?.web_app {
                host.openBotWebApp(botUserID: info.user_id, conversationID: chat.id, action: app, mode: "menu", buttonText: info.menu_button?.text)
            }
        case "botKeyboardButton": if let (keyboard, _) = store.botKeyboard() { store.sendKeyboardButton(text, of: keyboard) }
        case "botReplyWebApp":
            if let chat = store.selected, let (keyboardMessage, reply) = store.botKeyboard(),
               case .keyboard(let rows, _, _, _, _) = reply,
               let button = rows.flatMap({ $0 }).first(where: { $0.text == text && $0.web_app != nil }),
               let app = button.web_app {
                host.openBotWebApp(botUserID: keyboardMessage.sender_id, conversationID: chat.id, action: app, mode: "keyboard", buttonText: button.text)
            }
        case "botWebApp":
            guard let message, let row = event["row"].flatMap(Int.init), let col = event["col"].flatMap(Int.init),
                  let rows = store.shownButtons(message)?.rows, rows.indices.contains(row), rows[row].indices.contains(col),
                  case .webApp(let app) = rows[row][col].action else { break }
            let buttonText = rows[row][col].text
            let botUserID = message.via_bot.map { String($0.id) } ?? message.sender_id
            host.openBotWebApp(botUserID: botUserID, conversationID: store.selected?.id, action: app, mode: "inline_button", buttonText: buttonText)
        case "botCallback":
            guard let message else { break }
            Task { @MainActor [store, host] in
                var answer: BotCallbackAnswer?, problem: String?
                do { answer = try await store.botCallback(message, data: text) } catch { problem = (error as? ChatError)?.message ?? Strings.Bots.inlineNoAnswer }
                // Its alert or link is of that chat: in another one, opened meanwhile, it would speak for nobody there.
                let here = store.selected?.id == message.conversation_id
                host.conversation?.botAnswered(Int(message.id) ?? 0, here ? answer : nil)
                if here, let problem { store.setError(problem) }
            }
        case "botSwitchHere", "botSwitchPick":
            guard let message, store.shownButtons(message) != nil else { break }
            Task { @MainActor [store, host] in
                guard let bot = await store.botUsername(of: message), store.selected?.id == message.conversation_id else { return }
                if action == "botSwitchHere" { host.conversation?.insertComposer("@" + bot + " " + text) }
                else { host.pickChatForInline(bot: bot, query: text) }
            }
        case "botSwitchChosen":
            guard let message, let row = event["row"].flatMap(Int.init), let col = event["col"].flatMap(Int.init),
                  let rows = store.shownButtons(message)?.rows, rows.indices.contains(row), rows[row].indices.contains(col),
                  case .switchInlineChosenChat(let chosen) = rows[row][col].action else { break }
            Task { @MainActor [store, host] in
                guard let bot = await store.botUsername(of: message) else { return }
                host.pickChatForInline(bot: bot, query: chosen.query, filter: chosen)
            }
        // Quotes and replies to another chat.
        case "quote":
            guard let offset = event["quote_offset"].flatMap({ Int($0) }) else { return }
            // The reply being written may answer a message of another chat, which this one does not have.
            if store.reply?.id == id { store.quote(QuoteDraft(text: text, offset: offset)) }
            else if let message { store.reply(to: message, quoting: QuoteDraft(text: text, offset: offset)) }
        case "unquote": store.quote(nil)
        case "replyElsewhere":
            let chat = event["chat"] ?? ""
            let quote = event["quote"].flatMap { words in event["quote_offset"].flatMap { Int($0) }.map { QuoteDraft(text: words, offset: $0) } }
            if chat.isEmpty { store.replyElsewhere(id, quote: quote, to: nil) }
            else if let target = store.conversations.first(where: { $0.id == chat }) { store.replyElsewhere(id, quote: quote, to: target) }
        case "openElsewhere":
            if store.knowsChat(text) { store.openMessage(id, in: text) }
            else { store.setError(Strings.Chat.unavailable) }
        case "nearBottom": store.nearBottom(text == "1")
        case "seen": store.seen(upTo: id)
        case "presenceVisible": store.setPresenceVisible(text == "1")
        case "searchJump": store.jump(to: id, keepSearch: true)
        case "draft": store.draftRevision = Int(id) ?? 0; store.draft(text)
        case "send":
            // A link for people without Zeyt carries its secret after #: a chat without end-to-end encryption hands it
            // to the chats' server (files-parity D4), so ask first and offer «Совместная работа».
            if event["link_checked"] == nil, let chat = store.selected, !chat.isProtected,
               let link = FilesPresentation.shared(preview: ChatDriveCell.preview).shares.secretLink(in: text) {
                let dispatcher = self
                let shares = FilesPresentation.shared(preview: ChatDriveCell.preview).shares
                Task { @MainActor in
                    // Which folder it is of, its links read if need be: «Совместная работа…» when I can give access.
                    let share = await shares.findSecretLink(in: text)?.share ?? link.share
                    dispatcher.warnLink(share, chat: chat, text: text) {
                        var again = event; again["link_checked"] = "1"
                        dispatcher.handle(again)
                    }
                }
                return
            }
            let mentions = (event["mentions"].flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: String]) ?? [:]
            let entities = event["entities"].flatMap { try? JSONDecoder().decode([TextEntity].self, from: Data($0.utf8)) } ?? []
            // Held «Отправить»: `send_at` in seconds schedules it.
            let silent = event["silent"] == "1"
            if let at = event["send_at"].flatMap(Double.init) {
                store.schedule(text, at: Date(timeIntervalSince1970: at), mentions: mentions, entities: entities, typed: event["typed"], silent: silent)
            } else if !store.send(text, mentions: mentions, entities: entities, typed: event["typed"], silent: silent) { host.sendRefused() }
        // The chat's scheduled messages (ChatStore+Scheduled.swift).
        case "scheduledList": host.showScheduledList()
        // The open chat's auto-delete timer, from its profile.
        case "autoDelete": if let seconds = Int(text) { store.changeAutoDelete(seconds) }
        case "mentionQuery": store.findMentions(id == "off" ? nil : text)
        case "closeLink": store.closeLink()
        case "removeAlbumItem": store.removeAlbumItem(id)
        case "reply": if let message { store.replyTo(message) }
        case "edit": if let message { store.edit(message) }
        case "react": if message != nil { store.react(id, emoji: text) }
        // A sticker from the panel, a suggestion or a set's sheet: its set and name; a made
        // set's sticker brings its emoji and file too (the server checks them before it is sent).
        case "sticker":
            if let sticker = StickerCatalog.sets.first(where: { $0.set == id })?.refs.first(where: { $0.name == text }) { store.sendSticker(sticker) }
            else { store.sendSticker(StickerRef(set: id, name: text, emoji: event["emoji"] ?? "", file: event["file"], video: event["video"] == "1")) }
        case "pin": if message != nil { store.pin(id, silent: text == "silent", onlyMe: text == "only_me") }
        case "unpin": store.unpin(id)
        case "unpinAll": store.unpin(nil)
        case "deleteSelf": if message != nil { store.delete(id, forEveryone: false) }
        case "deleteAll": if message != nil { store.delete(id, forEveryone: true) }
        case "deleteMany": store.delete([id], forEveryone: text == "all")
        case "forward":
            guard message != nil else { return }
            if text.isEmpty { store.forward(id, to: nil) } else if let target = store.conversations.first(where: { $0.id == text }) { store.forward(id, to: target) }
        case "cancelComposer": store.cancelComposer()
        case "more": store.more()
        case "newer": store.moreNewer()
        case "newest": store.showNewest()
        case "stopReaching": store.stopReaching()
        case "block": store.block()
        case "report": if let message, message.sender_id != store.selfID, let reason = ReportReason(rawValue: text) { store.report(.message(message.id), reason: reason) }
        case "reportUser": if let selected = store.selected, !selected.is_saved, let reason = ReportReason(rawValue: text) { store.report(.conversation(selected.id), reason: reason) }
        case "photoData":
            guard let selected = store.selected, let data = Data(base64Encoded: text) else { return }
            store.attach(photo: data, to: selected.id)
        // Picked in the gallery panel: library ids in the order picked, `id` "review" to look at them first.
        case "recentMedia": host.pickers.chooseAssets(text.split(separator: "\n").map(String.init), review: id == "review")
        case "photo": host.pickers.pickPhoto()
        case "camera": host.pickers.takePhoto()
        case "video": host.pickers.pickVideo()
        case "file": host.pickers.pickDocument(kind: .file)
        case "filesSend":
            guard let chat = store.selected else { return }
            FilesChatSend.start(in: chat, preview: ChatDriveCell.preview) { [weak host] url in host?.pickers.send(file: url, to: chat.id) }
        case "videoCircleReady":
            // The recording stays where the player keeps round videos; its file name is the upload id.
            guard let url = URL(string: text), VideoCircleLibrary.shared.owns(url), let duration = Double(id), let data = try? Data(contentsOf: url) else { store.setError(Strings.Chat.videoMessageFailed); return }
            store.sendVideoCircle(data, duration: duration, mediaID: url.deletingPathExtension().lastPathComponent)
        case "retryPending": store.retryPending(id)
        case "removePending": store.removePending(id)
        default:
            if let listAction = ChatListAction(rawValue: action) { store.listAction(listAction, id: id, text: text) }
        }
    }

    private func flag(_ text: String) -> Bool? { text == "true" ? true : text == "false" ? false : nil }

    /// A community's row, as a chat's: the change shows at once, a refusal puts it back and says why.
    private func arrangeSpace(_ action: String, id: String, flag: Bool) {
        let store = session.store
        let failure = ["pinSpace": Strings.Space.pinFailed, "muteSpace": Strings.Space.muteFailed, "archiveSpace": Strings.Space.archiveFailed,
                       "leaveSpace": Strings.Space.leaveFailed][action] ?? Strings.Space.failed
        Task { @MainActor in
            do {
                switch action {
                case "pinSpace": try await store.pinSpace(id, pinned: flag)
                case "muteSpace": try await store.muteSpace(id, muted: flag)
                case "archiveSpace": try await store.archiveSpace(id, archived: flag)
                default: try await store.leaveSpace(id)
                }
            } catch {
                store.onNotice?(failure, (error as? ChatError)?.message ?? Strings.Error.checkConnection)
            }
        }
    }
}

extension ChatActionDispatcher {
    /// The warning before a link for people without Zeyt goes to a chat without end-to-end encryption, as the Mac's:
    /// «Совместная работа…» first when the link's folder is known here, then «Отправить всё равно»; «Отмена» puts the text
    /// back in the composer.
    func warnLink(_ share: String?, chat: Conversation, text: String, send: @escaping () -> Void) {
        let preview = ChatDriveCell.preview
        let shares = FilesPresentation.shared(preview: preview).shares
        let host: ChatHostController? = self.host
        var collaborate: (() -> Void)?
        if let share, shares.canManage(share), let row = shares.row(share) {
            let target = FilesShareTarget(share: share, entry: nil, name: shares.title(row), isFolder: row.isFolder)
            collaborate = {
                host?.conversation?.insertComposer(text)
                FilesCollaborate.grant(target, place: shares.places[share], in: chat, preview: preview)
            }
        }
        let cancel: () -> Void = { host?.conversation?.insertComposer(text) }
        guard var top: UIViewController = host else { return }
        // Not over the last question still going away: this one would not show, and the text taken from the field was gone.
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let presenter = top
        // The accessibility sizes: a sheet that scrolls, the system alert breaks its buttons there (FilesLinkWarningSheet).
        if top.traitCollection.preferredContentSizeCategory.isAccessibilityCategory {
            weak var shown: UIViewController?
            let close: (@escaping () -> Void) -> () -> Void = { action in { shown?.dismiss(animated: true, completion: action) } }
            let sheet = UIHostingController(rootView: FilesLinkWarningSheet(collaborate: collaborate.map { close($0) },
                                                                            sendAnyway: close(send), cancel: close(cancel)))
            sheet.isModalInPresentation = true
            sheet.sheetPresentationController?.detents = [UISheetPresentationController.Detent.large()]
            shown = sheet
            presenter.whenFree { presenter.present(sheet, animated: true) }
            return
        }
        let alert = UIAlertController(title: Strings.Files.linkInChatTitle, message: Strings.Files.linkInChatNote, preferredStyle: .alert)
        if let collaborate {
            let action = UIAlertAction(title: Strings.Files.collaborateInstead, style: .default) { _ in collaborate() }
            alert.addAction(action)
            alert.preferredAction = action
        }
        alert.addAction(UIAlertAction(title: Strings.Files.sendAnyway, style: .default) { _ in send() })
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel) { _ in cancel() })
        presenter.whenFree { presenter.present(alert, animated: true) }
    }
}
