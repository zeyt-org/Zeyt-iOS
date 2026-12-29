import UIKit
import ImageIO

/// Builds the render state the Oplexx-based controllers already understand from the Swift store.
/// The list and the presented conversation get the same structure with different `selected`.
@MainActor enum ChatViewStateBuilder {
    enum Role { case list, conversation }

    static func snapshot(session: ChatSession, role: Role) -> ChatViewState {
        let store = session.store, config = session.current, account = store.account, selfID = store.selfID
        let origin = store.media?.origin
        let inConversation = role == .conversation
        let selected = inConversation ? store.selected : nil
        let typing = store.typingConversations
        let conversations = store.conversations.map { c in
            conversation(c: c, selfID: selfID, avatars: session.avatars, typing: typing.contains(c.id), typingText: typing.contains(c.id) ? typingText(c, store: store) : "",
                         photo: session.groupPhotoURL(c))
        }
        // «… закрепил(а) «текст»» quotes the pinned message when it is on screen.
        let quote: (String) -> String? = { id in store.messages.first { $0.id == id && $0.service == nil }.map(messageText) }
        // A message whose auto-delete timer ran out is gone at once, before the server takes it.
        let now = Date().timeIntervalSince1970
        // An open post's comments: their count as the server last told it, or as many as have come since, whichever is more.
        let openComments: ThreadInfo? = store.openThread.flatMap { open in
            guard open.isComments else { return nil }
            var info = open
            let root = store.messages.first { $0.id == open.root_id }?.thread
            let loaded = store.messages.filter { $0.thread_id == open.root_id }.count
            // Read through to the post (its oldest page): they are counted as they are, a deleted one too, which the
            // server's count keeps (messaging-rs does not take it back).
            let whole = !store.loading && store.window == nil && store.cursor.isEmpty && store.messages.contains { $0.id == open.root_id }
            info.message_count = whole ? loaded : max(open.message_count, root?.message_count ?? 0, loaded)
            return info
        }
        // My own face on reactions.
        let me = ReactionFace(id: selfID, name: config.name, avatar: session.avatars.url(for: account))
        // The server's lines of a protected chat that are not its to word stay out (ProtectedChats.swift).
        var messages = inConversation ? store.messages.filter { !AutoDelete.gone($0.expires_at, now: now) && $0.sealedState != .hidden }.flatMap(SealedAlbum.parts).map { m -> PairxMessage in
            var out = message(m, in: store.selected, selfID: selfID, origin: origin, account: account, demoURL: session.demoAttachment(m), demoPoster: session.demoPoster(m), avatars: session.avatars, quote: quote, inThread: store.openThread != nil,
                              comments: store.commentsOpen, openComments: openComments, me: me, held: store.selected.map { store.sealedKeyHolds[$0.id] != nil } ?? false)
            // Who is in an app now: on its card, never in what is stored.
            if out.app != nil, !store.appPresent.isEmpty { out.app?.present = presentNames(store, store.selected, message: m.id) }
            // The community's photo on an invitation's card (ChatInviteCell).
            if let invite = m.invite { out.invite_photo_url = session.spacePhotoURL(invite.space_id, photo: invite.photo) }
            return out
        } : []
        // Where the chat's protection begins: a line of the feed, as a service message is. Only
        // when that place is on screen — the message before it is loaded, or there is nothing older to load.
        // A protected group chat joined after its protection began has no such place: what came before the reader joined
        // is not theirs to read, and the top of the feed says so.
        if inConversation, store.openThread == nil, let chat = store.selected, chat.isGroup, let since = chat.e2ee_since,
           let from = chat.history_from, ChatIDs.before(since, from) || since == from, store.cursor.isEmpty, !store.loading, let top = messages.first {
            var line = PairxMessage(photo: nil, id: Message.beforeJoinID, conversation_id: chat.id, sender_id: top.sender_id, text: "",
                                    created_at: top.created_at, edited_at: nil, reply_to_id: nil, forward_sender_name: nil, forward_text: nil, reactions: nil,
                                    photo_id: nil, media: nil, reply_preview: nil, attachment_url: nil, attachment_thumb_url: nil, is_read: true)
            line.service_text = Strings.Chat.beforeJoin
            messages.insert(line, at: 0)
        } else if inConversation, store.openThread == nil, let chat = store.selected, let since = chat.e2ee_since,
           let first = messages.firstIndex(where: { ChatIDs.before(since, $0.id) }), first > 0 || (store.cursor.isEmpty && !store.loading) {
            var line = PairxMessage(photo: nil, id: Message.protectedStartID, conversation_id: chat.id, sender_id: messages[first].sender_id, text: "",
                                    created_at: messages[first].created_at, edited_at: nil, reply_to_id: nil, forward_sender_name: nil, forward_text: nil, reactions: nil,
                                    photo_id: nil, media: nil, reply_preview: nil, attachment_url: nil, attachment_thumb_url: nil, is_read: true)
            line.service_text = Strings.Chat.protectedStart + " " + Strings.Chat.protectedMore
            line.service_target = Message.protectedStartID
            messages.insert(line, at: first)
        }
        // «Ключ безопасности … изменился. Сверить код» where this device took the person's newer key:
        // before the first message written after it. Their ids are no message's; a tap opens «Код безопасности».
        if inConversation, store.openThread == nil, let chat = store.selected, let lines = store.sealedKeyLines[chat.id] {
            for (index, at) in lines.enumerated() {
                let place = messages.firstIndex { $0.created_at > at && $0.id != Message.protectedStartID } ?? messages.count
                // Later than all of a part away from the newest messages: its place is not loaded.
                if store.window != nil, place == messages.count { continue }
                guard place > 0 || (store.cursor.isEmpty && !store.loading), let near = messages.indices.contains(place) ? messages[place] : messages.last else { continue }
                var line = PairxMessage(photo: nil, id: Message.keyChangeID(index), conversation_id: chat.id, sender_id: near.sender_id, text: "",
                                        created_at: at, edited_at: nil, reply_to_id: nil, forward_sender_name: nil, forward_text: nil, reactions: nil,
                                        photo_id: nil, media: nil, reply_preview: nil, attachment_url: nil, attachment_thumb_url: nil, is_read: true)
                line.service_text = Strings.Chat.keyChanged(chat.name) + " " + Strings.Chat.keyChangedAction
                line.service_target = line.id
                messages.insert(line, at: place)
            }
        }
        // A protected group chat's lines of who came and went and whose role changed, from its verified commits: where they happened, among the messages on screen.
        if inConversation, store.openThread == nil, let chat = store.selected, let lines = store.sealedGroupLines[chat.id], !messages.isEmpty {
            for (index, line) in lines.enumerated() {
                let place = messages.firstIndex { $0.created_at > line.at } ?? messages.count
                if store.window != nil, place == messages.count { continue }
                guard place > 0 || (store.cursor.isEmpty && !store.loading), let near = messages.indices.contains(place) ? messages[place] : messages.last else { continue }
                var row = PairxMessage(photo: nil, id: Message.groupLineID(index), conversation_id: chat.id, sender_id: near.sender_id, text: "",
                                       created_at: line.at, edited_at: nil, reply_to_id: nil, forward_sender_name: nil, forward_text: nil, reactions: nil,
                                       photo_id: nil, media: nil, reply_preview: nil, attachment_url: nil, attachment_thumb_url: nil, is_read: true)
                row.service_text = line.text
                messages.insert(row, at: place)
            }
        }
        // A bot's chat says at its top who reads it: it is never protected.
        if inConversation, store.openThread == nil, let chat = store.selected, chat.isBot, store.cursor.isEmpty, !store.loading, let top = messages.first {
            var line = PairxMessage(photo: nil, id: botNoticeID, conversation_id: chat.id, sender_id: top.sender_id, text: "",
                                    created_at: top.created_at, edited_at: nil, reply_to_id: nil, forward_sender_name: nil, forward_text: nil, reactions: nil,
                                    photo_id: nil, media: nil, reply_preview: nil, attachment_url: nil, attachment_thumb_url: nil, is_read: true)
            line.service_text = Strings.Bots.chatNotice
            messages.insert(line, at: 0)
        }
        let errors = [store.error, store.outboxError, store.searchError].filter { !$0.isEmpty }.joined(separator: " · ")
        let listSearch = ChatViewState.ListSearch(query: store.listQuery, people: store.listPeople.map { ChatViewState.Person(id: $0.id, name: $0.name, public_name: $0.public_name, username: $0.username, global: $0.global == true) },
                                                  messages: store.listHits.map { ChatViewState.Hit(id: $0.id, conversation_id: $0.conversation_id, sender_id: $0.sender_id, text: $0.text, created_at: $0.created_at,
                                                                                                   space_id: $0.space_id, space_title: $0.space_title, section_name: $0.section_name) },
                                                  busy: store.listBusy, hasMore: store.listHasMore, error: store.listError)
        // In a group the quoted message names its author; in a personal dialog that is the peer. The banner reads
        // «В ответ <name>» (L10n.chat.replyTo), so one's own message is «себе».
        // A message of another chat is named by its author there, or by that chat's name.
        let replyName: String? = store.editing != nil ? nil : store.reply.map {
            if $0.sender_id == selfID { return Strings.Chat.toYourself }
            if let origin = store.replyOrigin { return $0.sender_name ?? origin.conversation_name }
            return store.selected?.isShared == true ? ($0.sender_name ?? Strings.ChatSearch.member) : (store.selected?.name ?? "")
        }
        // A photo without a caption is named («Фото») in the edit banner as in the reply one, not left as an empty line.
        let replyText: String? = store.editing.map { $0.text.isEmpty ? messageText($0) : $0.text } ?? store.reply.map(messageText)
        let draft = store.editing != nil ? store.editText : (store.selected.flatMap { store.drafts[$0.id] } ?? "")
        var state = ChatViewState(
            account: account, selfID: selfID, dark: config.dark, status: store.status, typing: typing,
            presence: selected.flatMap { PresenceState.text(store.presence(of: $0), now: Date()) },
            videoCircles: inConversation && store.videoCirclesSupported, error: errors,
            loading: store.loading || store.nothingLoaded || store.moreBusy || store.jumpBusy, connected: store.connected,
            conversations: conversations, messages: messages, selected: selected.map { chat -> PairxConversation in
                var row = conversation(c: chat, selfID: selfID, avatars: session.avatars, photo: session.groupPhotoURL(chat))
                // Their key changed and they were verified: nothing is written until the code is compared, or the person
                // here goes on without it — KeyHoldBar in place of the field.
                if store.sealedKeyHolds[chat.id] != nil { row.composer_restriction = Strings.Chat.keyChangedCompose; row.key_hold = true }
                return row
            },
            drafts: store.drafts, draftRevision: store.draftRevision, draft: draft, editing: store.editing != nil,
            replyName: replyName, replyText: replyText, hasMore: inConversation && !store.cursor.isEmpty && !store.moreBusy,
            active: config.active, messageSearch: inConversation && store.messageSearch,
            searchQuery: store.searchQuery,
            searchResults: inConversation ? store.searchResults.map { message($0, in: store.selected, selfID: selfID, origin: origin, account: account, demoURL: session.demoAttachment($0), demoPoster: session.demoPoster($0)) } : [],
            searchBusy: store.searchBusy, searchHasMore: store.searchHasMore,
            pending: waiting(store).filter { selected == nil || ($0.conversation == selected?.id && $0.thread_id == store.openThread?.root_id) }.map { item in
                var value = pending(item, connected: store.connected, bubble: inConversation)
                value.cancellable = store.canCancelUpload(item.key)
                return value
            },
            attachmentName: selected.flatMap { store.attachmentName(for: $0.id) },
            canSend: store.outboxReady && !(selected?.blocked ?? false),
            highlight: inConversation ? store.highlight : "", mediaTicket: PairxChatMedia.ticket ?? "", mediaOrigin: origin?.absoluteString ?? "",
            reportsSupported: store.reportsSupported,
            chatList: store.chatListReady, folders: store.folders.map { ChatViewState.Folder(id: $0.id, name: $0.name, conversation_ids: $0.conversation_ids, exclude_muted: $0.exclude_muted, exclude_read: $0.exclude_read, rules: $0.rules ?? FolderRules()) },
            folderError: store.folderError, listSearch: listSearch)
        state.groups = store.groupsSupported
        // A thread open over its chat: its title in the header, its own rights to write.
        if inConversation {
            // A community whose rules I have not accepted: I read, and write once I do (section 10).
            // Muted by its moderators, I only read everywhere in it, threads and comments too.
            let bar = store.sectionBar(), barred = bar.map { ChatStore.words($0) }
            if let barred { state.selected?.composer_restriction = barred }
            state.selected?.rules_pending = bar == .rules
            state.selected?.barred = barred
            state.selected?.may_react = store.mayReact()
            state.selected?.may_vote = store.mayVote()
            state.selected?.thread = openComments ?? store.openThread
            state.selected?.can_start_thread = store.canStartThread()
            state.selected?.threads_supported = store.threadsSupported && store.selected?.sectionKind == "text"
            if let thread = store.openThread {
                state.selected?.thread_manages = store.canEditThread(thread)
                state.selected?.keeps_order = store.keepsOrderInChat && barred == nil
                // A thread is written to by its own right: the chat's (announcements' «only organisers post») does not hold here.
                state.selected?.composer_restriction = store.mayWriteInThread ? barred
                    : thread.locked && !store.managesThread(thread) ? (thread.isComments ? Strings.Chat.commentsClosed : Strings.Chat.threadClosed)
                    : barred ?? (thread.isComments ? Strings.Chat.noComments : Strings.Chat.noThreads)
            }
        }
        if inConversation, let open = store.selected, open.isSection, let spaceID = open.space_id, let space = store.space(spaceID) {
            state.channelStrip = SpaceLayout.groups(space).flatMap(\.sections).map { s in
                ChatChannelStrip.Item(id: s.id, title: s.name, symbol: CommunityKit.icon(s), selected: s.id == open.id,
                                      unread: s.unread && !s.is_muted, mentions: s.unread_mentions, voicePeople: s.call?.participants ?? 0)
            }
        }
        // In a chat too: «Переслать в…» lists them among the chats.
        do {
            state.spaceRead = store.spaceReadSupported
            state.communities = (store.spaces ?? []).map { s in
                ChatViewState.Community(summary: s, photo: session.spacePhotoURL(s.id, photo: s.photo), activity: CommunitiesPresentation.activity(s, selfID: selfID))
            }
        }
        state.highlightRevision = store.highlightRevision
        if inConversation { state.part = store.window?.id; state.newWhileAway = store.newWhileAway }
        state.readingMark = store.selected.flatMap { store.readingMark(conversation: $0.id, thread: store.openThread?.root_id) }
        // A quote shows in place of the reply's text; a message of another chat names it.
        if store.editing == nil, let reply = store.reply {
            state.replyQuote = store.replyQuote?.text
            // A personal chat is named as its author: not twice.
            state.replyChat = store.replyOrigin.flatMap { $0.conversation_name == replyName ? nil : $0.conversation_name }
            let author = reply.sender_id == selfID ? Strings.Chat.you : replyName ?? ""
            state.replyTarget = .init(id: reply.id, sender: author, body: ChatStore.quotable(reply),
                                      entities: (reply.text.isEmpty ? reply.forward_entities : reply.entities) ?? [], quote: store.replyQuote)
        }
        state.quotes = inConversation && store.quotesSupported
        state.chatListShown = Self.chatListShown(store.chatListReady)
        state.attachmentPhoto = selected.flatMap { store.photos[$0.id] }
        state.attachmentVideo = selected.flatMap { store.mediaDrafts[$0.id] }.flatMap { media in
            videoPicture(media).map { ChatViewState.VideoAttachment(id: media.id, image: $0, duration: media.metadata?.duration) }
        }
        state.banner = store.banner
        state.stopped = store.state == .stopped
        state.offline = store.state == .offline
        state.polls = store.pollsSupported
        state.apps = store.appsSupported
        state.mediaPickLimit = store.mediaPickLimit
        state.calls = CallCenter.shared.available(session)
        state.callsOnline = store.connected
        state.reactionsAny = store.reactionsAnySupported
        state.reactorsSupported = store.reactorsSupported
        state.formatting = store.formattingSupported
        state.silentSend = inConversation && store.editing == nil && store.silentSupported
        state.stickers = inConversation && store.editing == nil && store.canSendSticker
        state.scheduleSend = inConversation && store.editing == nil && store.scheduledSupported && store.openThread == nil
        // The chat's scheduled messages are not the comments': their calendar stays with the chat.
        state.scheduledCount = store.openThread == nil ? selected?.scheduled_count ?? 0 : 0
        state.slowModeHint = selected.flatMap(SlowMode.hint)
        state.composerLink = store.shownLink
        let album: [AlbumItemDraft] = selected.flatMap { store.albums[$0.id] } ?? []
        state.composerAlbum = album.map { ChatViewState.AlbumItem(key: $0.key, image: albumPicture($0), video: $0.media != nil) }
        // The pictures of albums no longer waiting anywhere are let go.
        let unsent = waiting(store)
        let items = store.albums.values.flatMap { $0 } + unsent.flatMap { $0.album ?? [] }
        let videos = Array(store.mediaDrafts.values) + unsent.compactMap(\.media)
        ImageCache.shared.keepPinned(Set(items.map { albumPictureURL($0.key) } + videos.filter { $0.kind == .video }.map { albumPictureURL($0.id) }))
        // The composer shows the edited message as it was; a changed text keeps the formatting the composer has.
        state.editEntities = store.editing.flatMap { $0.text == store.editText ? $0.entities : nil } ?? []
        state.errorRetry = (store.errorRetry && !store.error.isEmpty) || !store.searchError.isEmpty
        if inConversation { state.mentionSuggestions = store.mentionResults.map { ChatViewState.Person(id: $0.id, name: $0.name, public_name: $0.public_name, username: $0.username) } }
        if inConversation, let chat = selected, store.botsSupported { bots(&state, chat: chat, store: store) }
        if let selected, selected.isShared {
            state.groupOnline = store.groupOnline[selected.id]
            state.mentionCount = store.mentionQueue.count
        }
        state.typingLabel = selected.flatMap { typing.contains($0.id) ? typingText($0, store: store) : nil }
        state.typingSenders = selected.flatMap { typing.contains($0.id) && $0.isGroup ? store.typists(in: $0.id) : nil } ?? []
        // Those of a community's channel are not of the thread open over it.
        if inConversation, store.openThread == nil { state.pins = store.pins.map { ChatViewState.Pin(id: $0.id, text: messageText($0), onlyMe: store.pinsOnlyMe.contains($0.id)) } }
        return state
    }

    /// The row a bot's chat starts with: no message's id (server ids are far above).
    static let botNoticeID = "2000"

    /// The composer's inline query and its results, the recent inline bots on a lone «@», and a bot chat's commands and
    /// «Начать» (7 and 14).
    static func bots(_ state: inout ChatViewState, chat: Conversation, store: ChatStore) {
        let inline = store.botInline
        if let query = inline.query, inline.conversation == chat.id, inline.phase != .idle, inline.phase != .notInline {
            var takes: [String: ChatViewState.BotInlineView.Take] = [:]
            for (key, take) in store.shownTakes { takes[take.result] = .init(key: key, share: take.share) }
            state.botInline = .init(bot: query.bot, queryID: inline.queryID,
                                    placeholder: query.text.isEmpty ? store.knownBot(username: query.bot)?.inline_placeholder : nil,
                                    phase: inline.phase, items: inline.items, button: inline.button,
                                    more: inline.nextOffset != nil, loadingMore: inline.loadingMore, takes: takes)
        }
        if store.editing == nil, store.drafts[chat.id] == "@" { state.recentBots = store.recentInlineBots.map { name in
            let info = store.knownBot(username: name)
            return .init(username: name, name: info?.name ?? name, user: info?.user_id)
        } }
        if let (message, keyboard) = store.botKeyboard() {
            switch keyboard {
            case .keyboard(let rows, _, let resize, let oneTime, let placeholder):
                state.botKeyboard = .init(messageID: message.id, rows: rows, resize: resize, placeholder: placeholder, forceReply: false,
                                          folded: oneTime && store.botKeyboardUsed(message.id))
            case .forceReply(let placeholder):
                state.botKeyboard = .init(messageID: message.id, rows: [], resize: false, placeholder: placeholder, forceReply: true)
            case .remove: break
            }
        }
        if chat.isBot {
            let info = store.knownBot(chat)
            let empty = store.messages.isEmpty && !store.loading && !store.nothingLoaded && store.cursor.isEmpty && !store.pending.contains { $0.conversation == chat.id }
            // A bot's link with `start` brings «Начать» back even where there are messages.
            state.botChat = .init(userID: info?.user_id ?? chat.peer_id, username: info?.username ?? chat.username ?? "",
                                  commands: info.map(store.botCommands) ?? [],
                                  needsStart: empty || store.botStarts[chat.peer_id] != nil,
                                  about: info?.description ?? info?.about,
                                  menuButton: info?.menu_button)
        } else if chat.isGroup {
            let groupBots = store.knownGroupBotCommands(chat.id).filter { !$0.commands.isEmpty }
            let multiple = groupBots.count > 1
            state.groupBotCommands = groupBots.flatMap { bot in
                bot.commands.map { .init(command: $0, botUsername: bot.username, showUsername: multiple) }
            }
        }
        if let draft = store.shownBotDraft(chat.id) {
            let senderName: String? = chat.isBot ? chat.name : (store.cachedBot(userID: draft.sender_id)?.name ?? store.typistNames[draft.sender_id])
            state.botDraft = .init(senderID: draft.sender_id, senderName: senderName, draftID: draft.draft_id, text: draft.text, entities: draft.entities)
        }
    }

    /// While the peer types, the row says so instead of the last message. A group's row names the author of the
    /// last message («Вы: …», «Анна: …») and words a service message.
    static func conversation(c: Conversation, selfID: String, avatars: AvatarCache, typing: Bool = false, typingText: String = Strings.Chat.typing, photo: String? = nil) -> PairxConversation {
        let service = c.last_service.map { ServiceText.describe($0, actor: c.last_sender_name, actorID: c.last_sender_id ?? "", selfID: selfID) }
        let author = !c.isShared || typing || service != nil || c.last_sender_id == nil ? nil : c.last_sender_id == selfID ? Strings.Chat.you : c.last_sender_name
        // A link of «Файлы» alone is never shown as its bare address: what it is, or «Файл в Zeyt».
        let text = FilesShareLink.previewLine(c.last_text) { link in
            let files = FilesPresentation.shared(preview: ChatDriveCell.preview)
            return files.shares.knownName(link, files: files.store)
        } ?? c.last_text
        var row = PairxConversation(id: c.id, peer_id: c.peer_id, name: c.name, last_text: typing ? typingText : service ?? text, last_at: c.last_at, unread: c.unread,
                                    blocked: c.blocked, is_saved: c.is_saved, is_pinned: c.is_pinned, is_muted: c.is_muted, is_archived: c.is_archived, marked_unread: c.marked_unread,
                                    last_sender_id: typing || service != nil ? nil : c.last_sender_id, last_read: ReadState.lastMessageRead(c, selfID: selfID),
                                    avatar_url: c.isShared ? photo : avatars.url(for: c.mobile_account_id), username: c.username)
        row.protected = c.isProtected; row.peer_account = c.mobile_account_id
        row.kind = c.kind; row.is_friend = c.isContact; row.is_request = c.isRequest; row.public_name = c.public_name
        row.is_bot = c.isBot; row.is_official = c.isOfficial; row.member_count = c.member_count; row.role = c.role; row.rights = c.rights
        row.unread_mentions = c.unread_mentions; row.last_sender_name = author; row.read_id = c.read_id
        row.pinned_id = c.pinned?.id; row.pinned_text = c.pinned?.text; row.can_pin = GroupRights.canPin(c)
        row.composer_restriction = RestrictionText.composer(c)
        row.pending_requests = c.pending_requests
        row.typing_text = typing ? typingText : nil
        row.space_id = c.space_id; row.space_title = c.spaceTitle; row.section_kind = c.sectionKind
        return row
    }

    /// Who of the others is in the app of `message` now, by first name, as typing names them; the peer by the chat's name.
    static func presentNames(_ store: ChatStore, _ c: Conversation?, message: String) -> [String] {
        guard let c, let ids = store.appPresent[message]?.filter({ $0 != store.selfID }), !ids.isEmpty else { return [] }
        var names: [String: String] = [:]
        for m in store.messages { if let name = m.sender_name { names[m.sender_id] = name } }
        if !c.isGroup { names[c.peer_id] = c.name }
        return ids.map { id in names[id].flatMap { $0.split(separator: " ").first.map(String.init) } ?? Strings.ChatSearch.member }
    }

    /// «печатает…» in a personal dialog; in a group, who, by first name: «Анна печатает…»,
    /// «Анна и Пётр печатают…», «3 человека печатают…».
    static func typingText(_ c: Conversation, store: ChatStore) -> String {
        guard c.isGroup else { return Strings.Chat.typing }
        let ids = store.typists(in: c.id)
        var names = store.typistNames
        if let id = c.last_sender_id, let name = c.last_sender_name { names[id] = name }
        if store.selected?.id == c.id { for m in store.messages { if let name = m.sender_name { names[m.sender_id] = name } } }
        func first(_ id: String) -> String { names[id].flatMap { $0.split(separator: " ").first.map(String.init) } ?? Strings.ChatSearch.member }
        switch ids.count {
        case 0: return Strings.Chat.typing
        case 1: return Strings.Chat.typingOne(first(ids[0]))
        case 2: return Strings.Chat.typingTwo(first(ids[0]), first(ids[1]))
        default: return Strings.Chat.typingMany(ids.count)
        }
    }

    /// Who put a reaction, me first: a group or a community's chat names the latest of them (`recent`); in a personal
    /// chat it can only be me and the peer. Nil when they don't add up to its count (an older server, a change on its way).
    static func faces(_ reaction: Reaction, in conversation: Conversation, me: ReactionFace, avatars: AvatarCache?) -> [ReactionFace]? {
        var people: [ReactionFace]
        if conversation.isShared {
            // Before the server names anyone (my reaction just put, or a server without `reactors`) the list is empty: a
            // reaction only I put still shows my face, others' wait for their names.
            people = (reaction.recent ?? []).filter { $0.id != me.id }.map { ReactionFace(id: $0.id, name: $0.name, avatar: avatars?.url(for: $0.mobile_account_id)) }
        } else {
            let peer = ReactionFace(id: conversation.peer_id, name: conversation.name, avatar: avatars?.url(for: conversation.mobile_account_id))
            people = reaction.count > (reaction.me ? 1 : 0) ? [peer] : []
        }
        if reaction.me { people.insert(me, at: 0) }
        return people.count == reaction.count ? people : nil
    }

    static func message(_ m: Message, in conversation: Conversation?, selfID: String, origin: URL?, account: String, demoURL: String? = nil, demoPoster: String? = nil, avatars: AvatarCache? = nil,
                        quote: ((String) -> String?)? = nil, inThread: Bool = false, comments: Bool = false,
                        openComments: ThreadInfo? = nil, me: ReactionFace? = nil, held: Bool = false) -> PairxMessage {
        let metadata = m.photo.map(metadata) ?? m.media?.metadata.map(metadata)
        // The cells tell a round video message by its kind, however the server spelled it.
        let media = m.media.map { PairxMessage.Media(id: $0.id, kind: ($0.isVideoCircle ? MediaKind.videoCircle : $0.kind).rawValue, name: $0.name, size: $0.size, metadata: $0.metadata.map(self.metadata)) }
        let reply = m.reply_preview.map { PairxMessage.Reply(id: $0.id, sender_name: $0.sender_name, text: $0.text, entities: $0.entities, quote: $0.quote, quote_offset: $0.quote_offset,
                                                             conversation_id: $0.conversation_id, conversation_name: $0.conversation_name) }
        // While a message has three reactions or fewer in all, each shows who put it, not a number.
        let few = (m.reactions ?? []).reduce(0) { $0 + $1.count } <= 3
        let reactions = m.reactions?.map { reaction in
            var summary = ReactionSummary(emoji: reaction.emoji, count: reaction.count, me: reaction.me)
            if few, let me, let conversation, !conversation.is_saved { summary.faces = faces(reaction, in: conversation, me: me, avatars: avatars) }
            summary.recent = reaction.recent?.map { $0.id == me?.id ? me! : ReactionFace(id: $0.id, name: $0.name, avatar: avatars?.url(for: $0.mobile_account_id)) }
            return summary
        }
        // A kind this version does not show is a text bubble saying so, with a link to update.
        // A sealed message this device has not read yet says where it stands instead (ChatStore+Sealed.swift).
        let notice = m.isUnsupported ? Message.unsupportedNotice : m.sealedNotice(held: held)
        var value = PairxMessage(photo: m.photo_id != nil ? metadata : nil, id: m.id, conversation_id: m.conversation_id, sender_id: m.sender_id, text: notice?.text ?? m.text, created_at: m.created_at,
                            edited_at: m.edited_at, reply_to_id: m.reply_to_id, forward_sender_name: m.forward_sender_name, forward_text: m.forward_text, reactions: reactions,
                            photo_id: m.photo_id, media: media, reply_preview: reply,
                            attachment_url: demoURL ?? scoped(origin.flatMap { MediaURL.attachment(base: $0, message: m) }, account),
                            attachment_thumb_url: (m.photo_id != nil ? demoURL : demoPoster) ?? scoped(origin.flatMap { MediaURL.thumbnail(base: $0, message: m) }, account),
                            is_read: ReadState.messageRead(SealedAlbum.asHost(m), in: conversation, selfID: selfID))
        if m.sender_id == selfID { takeOver(m.client_message_id, to: value.attachment_thumb_url) }
        if conversation?.isShared == true, m.sender_id != selfID {
            value.sender_name = m.sender_name
            value.sender_avatar_url = avatars?.url(for: m.sender_account_id)
        }
        value.mentions = m.mentions
        value.role_mentions = m.role_mentions
        value.delayed = m.delayed
        // A root shows its thread in its chat; the thread open over it starts with it plainly.
        if !inThread { value.thread = m.thread }
        // In its comments sheet the post keeps them under it, as the line between it and them (ChatThreadCell's divider).
        else if let openComments, m.id == openComments.root_id { value.thread = openComments }
        // A post of announcements shows its views and its comments, before the first one too.
        if !inThread, m.service == nil, m.thread_id == nil, let views = m.views {
            value.views = views
            if comments, value.thread == nil {
                value.thread = ThreadInfo(conversation_id: m.conversation_id, root_id: m.id, title: ThreadInfo.comments, created_by: m.sender_id,
                                          archive_after: 604800, following: false)
            }
        }
        value.entities = notice?.entities ?? m.entities
        value.forward_entities = m.forward_entities
        value.link_preview = notice == nil ? m.link_preview : nil
        if notice != nil { value.mentions = nil; value.role_mentions = nil }
        if notice == nil, let card = m.link_preview, card.photo != nil {
            // A protected chat's card has its picture as a file of the media storage, inside the block.
            let picture = m.link_photo.map { file in origin.flatMap { MediaURL.file(base: $0, object: file.object) } } ?? origin.flatMap { MediaURL.linkPhoto(base: $0, id: card.id) }
            value.link_photo_url = scoped(picture, account)
        }
        value.poll = m.poll
        value.app = m.app
        value.sticker = m.sticker
        value.invite = m.invite
        value.story = m.story
        value.album_id = m.album_id
        value.listened = m.listened
        value.service_text = m.service.map { ServiceText.describe($0, actor: m.sender_name, actorID: m.sender_id, selfID: selfID, quote: $0.message_id.flatMap { quote?($0) }) }
        value.service_target = m.service?.message_id
        // A token's card in @Bots: a line that opens the token's sheet.
        if m.service?.type == "bot_token", conversation?.isProtected != true, let bot = m.service?.bot_username {
            value.service_text = Strings.Bots.tokenTitle(bot) + "\n" + Strings.Bots.tokenHint
            value.service_target = m.id
        }
        value.via_bot = m.via_bot?.username
        value.reply_markup = conversation?.isProtected == true ? nil : m.reply_markup
        // A personal chat's call record is a bubble on the caller's side; a group's video chat stays a line.
        if m.service?.type == "call", let call = m.service?.call {
            value.service_text = nil
            value.call = call
            value.call_title = CallRecordText.title(call, outgoing: m.sender_id == selfID)
        }
        return value
    }
    /// Everything of mine not sent yet, in its order: the queue, and what waits for its turn to enter it (the rest of photos
    /// sent one by one, a recording while the queue is full), which was not seen until then.
    private static func waiting(_ store: ChatStore) -> [PendingMessage] {
        let queued = Set(store.pending.map(\.key))
        var all = store.pending
        for item in store.awaitingTurn where !queued.contains(item.key) {
            // One sent and still being made ready stands where it was sent, before what was written since.
            let mine = item.queued_at ?? .greatestFiniteMagnitude
            all.insert(item, at: all.firstIndex { ($0.queued_at ?? 0) > mine } ?? all.endIndex)
        }
        return all
    }
    /// `bubble` also prepares what the conversation needs to draw the message; the list only labels it.
    static func pending(_ p: PendingMessage, connected: Bool, bubble: Bool) -> ChatViewState.Pending {
        let attachment = p.media.map { $0.kind == .video ? Strings.Chat.previewVideo : $0.name } ?? Strings.Chat.previewPhoto
        let label = p.displayText ?? (p.text.isEmpty ? attachment : TextEntity.hidingSpoilers(p.text, p.entities))
        var value = ChatViewState.Pending(key: p.key, text: label, status: p.status.rawValue, error: p.error, conversation: p.conversation)
        value.waiting = p.status == .uncertain && !connected
        guard bubble else { return value }
        // A forward carries no text of its own: its bubble shows what is being forwarded.
        let forward = p.text.isEmpty && (p.forward_message_id != nil || p.forwards != nil)
        value.body = forward ? (p.displayText.flatMap { $0.isEmpty ? nil : $0 } ?? Strings.Chat.previewForwarded) : p.text
        if !forward { value.entities = p.entities ?? [] }
        value.queuedAt = p.queued_at.map { $0 / 1000 }
        value.replyTo = p.reply_to_id
        value.replyQuote = p.quote?.text
        value.photoURL = p.photo.flatMap { queuedPhoto(key: p.key, base64: $0.image) }
        value.media = p.media.map { PairxMessage.Media(id: $0.id, kind: $0.kind.rawValue, name: $0.name, size: $0.size, metadata: $0.metadata.map(metadata)) }
        value.mediaURL = p.media.flatMap { $0.kind == .videoCircle ? VideoCircleLibrary.shared.recording(id: $0.id)?.absoluteString : nil }
        // A queued video is drawn as a video at once, by the frame the picker took of it.
        value.posterURL = p.media.flatMap(videoPicture)
        hand(value.photoURL ?? value.posterURL, of: p.key)
        value.app = p.app
        value.sticker = p.sticker
        // An album's items: a photo from the queue, a video by the frame the picker took of it.
        value.album = (p.album ?? []).map { item in
            let image = albumPicture(item)
            hand(image, of: item.key)
            return AlbumTile(id: ChatViewState.Pending.bubbleID(key: item.key), url: image, thumbURL: image, width: item.width, height: item.height,
                             video: item.media != nil, duration: item.media?.metadata?.duration.map(Float.init))
        }
        return value
    }
    /// What a queued message shows, by its key: the sent one has an address of its own, and until the picture came from there
    /// the bubble was empty for a moment.
    private static let shownPictures: NSCache<NSString, UIImage> = { let cache = NSCache<NSString, UIImage>(); cache.countLimit = 20; return cache }()
    private static func hand(_ url: String?, of key: String) {
        guard let image = url.flatMap({ ImageCache.shared.getFromMemory($0) }) else { return }
        shownPictures.setObject(image, forKey: key as NSString)
    }
    /// The message has arrived: its bubble goes on with the picture it had.
    private static func takeOver(_ key: String?, to url: String?) {
        guard let key = key as NSString?, let image = shownPictures.object(forKey: key), let url else { return }
        shownPictures.removeObject(forKey: key)
        if ImageCache.shared.getFromMemory(url) == nil { ImageCache.shared.setInMemory(image, for: url) }
    }
    /// An album's item on this device as a picture of at most 640 px, pinned in the image cache while it waits; a video
    /// whose frame is gone (the app was restarted) has none.
    private static func albumPicture(_ item: AlbumItemDraft) -> String {
        let url = albumPictureURL(item.key)
        guard ImageCache.shared.getFromMemory(url) == nil else { return url }
        pin(item.photo.flatMap { Data(base64Encoded: $0.image) } ?? item.poster, at: url)
        return url
    }
    /// A video waiting alone, in the composer or in the queue, by its first frame; nil when the frame is gone (the app
    /// was restarted) or the system could not read the video.
    static func videoPicture(_ media: MediaDraft) -> String? {
        guard media.kind == .video else { return nil }
        let url = albumPictureURL(media.id)
        if ImageCache.shared.getFromMemory(url) == nil { pin(media.poster, at: url) }
        return ImageCache.shared.getFromMemory(url) == nil ? nil : url
    }
    private static func pin(_ data: Data?, at url: String) {
        if let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                       kCGImageSourceThumbnailMaxPixelSize: 640] as CFDictionary) {
            ImageCache.shared.pin(UIImage(cgImage: image), for: url)
        }
    }
    private static func albumPictureURL(_ key: String) -> String { "pairx-queued://album/" + key }
    /// A queued photo is only on the device: it is put into the image cache under an address of its own,
    /// where the message cell looks first. Decoded once per key.
    private static func queuedPhoto(key: String, base64: String) -> String? {
        guard let url = URL(string: "pairx-queued://photo/" + key)?.absoluteString else { return nil }
        if ImageCache.shared.getFromMemory(url) == nil {
            guard let data = Data(base64Encoded: base64), let image = UIImage(data: data) else { return nil }
            ImageCache.shared.setInMemory(image, for: url)
        }
        return url
    }
    private static func metadata(_ value: AttachmentMetadata) -> PairxMessage.Metadata {
        PairxMessage.Metadata(width: value.width, height: value.height, duration: value.duration.map(Float.init), waveform: value.waveform?.map { UInt8(clamping: $0) })
    }
    /// The Oplexx media transport accepts only URLs tagged with the account it was configured for.
    private static func scoped(_ url: URL?, _ account: String) -> String? {
        guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.queryItems = (components.queryItems ?? []) + [URLQueryItem(name: "pairx_session", value: account)]
        return components.url?.absoluteString
    }

    /// The dialog part of a peer profile; `media` is one category's attachments. Settings and reports act on the open
    /// conversation, so a profile shown outside it leaves them out.
    static func profileChat(session: ChatSession, conversation c: Conversation, media: [Message], category: MediaCategory, hasMore: Bool, busy: Bool, error: String,
                            settings: Bool = true) -> PairxProfileSnapshot.Chat {
        let store = session.store, origin = store.media?.origin
        // A protected chat's album is one message: its files stand in the lists one by one (SealedAlbum).
        let items = media.flatMap(SealedAlbum.parts).map { message($0, in: c, selfID: store.selfID, origin: origin, account: store.account, demoURL: session.demoAttachment($0), demoPoster: session.demoPoster($0)) }
        var chat = PairxProfileSnapshot.Chat(conversation: c.id, connected: store.connected, blocked: c.blocked, muted: c.is_muted == true, pinned: c.is_pinned == true,
                                             preferences: settings && store.preferencesSupported, reports: settings && store.reportsSupported,
                                             busy: false, mediaSupported: store.mediaSupported, category: category.rawValue,
                                             media: items, hasMore: hasMore, mediaBusy: busy, mediaError: error, selfID: store.selfID)
        chat.links = store.linksSupported
        chat.apps = store.appsTabSupported
        chat.autoDelete = c.auto_delete
        chat.autoDeleteSupported = !c.isGroup && !c.is_saved && store.autoDeleteSupported
        // A bot is not called.
        chat.calls = settings && store.connected && !c.isGroup && !c.is_saved && !c.isBot && !c.blocked && CallCenter.shared.available(session)
        return chat
    }
    /// Whether the server has ever offered the list on this device (ChatViewState.chatListShown).
    private static let chatListSeenKey = "pairx.chat.listChrome.v1"
    static func chatListShown(_ ready: Bool) -> Bool {
        let defaults = UserDefaults.standard
        if ready, !defaults.bool(forKey: chatListSeenKey) { defaults.set(true, forKey: chatListSeenKey) }
        return ready || defaults.bool(forKey: chatListSeenKey)
    }

    /// Peer profile model for the push over a conversation. `busy` and `notice` belong to a friendship change in flight.
    static func profile(session: ChatSession, conversation c: Conversation, busy: Bool = false, notice: String = "") -> PairxProfileSnapshot {
        let store = session.store, config = session.current
        if c.is_saved {
            // Saved Messages: who they are and the shared media; no settings of a dialog.
            let chat = profileChat(session: session, conversation: c, media: store.infoItems, category: store.infoTab, hasMore: store.infoHasMore,
                                   busy: store.infoBusy, error: store.infoError, settings: false)
            var saved = PairxProfileSnapshot(account: store.account, peer: "", dark: config.dark, name: Strings.ChatList.notes, avatar_url: nil, status: Strings.Chat.notesSubtitle,
                                             online: false, bio: "", group: "", friend: "none", friendActions: false, canMessage: false, busy: false,
                                             notice: "", chat: chat, mediaTicket: PairxChatMedia.ticket ?? "")
            saved.saved = true
            return saved
        }
        let contact = config.friends.first { $0.id == c.mobile_account_id }
        let account = c.mobile_account_id ?? ""
        let isContact = contact != nil || c.isContact == true
        let relation = isContact ? "friend" : "none"
        let savedNote = account.isEmpty ? nil : store.notes[account]
        let chat = profileChat(session: session, conversation: c, media: store.infoItems, category: store.infoTab, hasMore: store.infoHasMore,
                               busy: store.infoBusy, error: store.infoError)
        // The username is part of who the person is; the name may be standing in for it already.
        let handle = c.username.map { "@" + $0 }.flatMap { $0 == c.name ? nil : $0 }
        var profile = PairxProfileSnapshot(account: store.account, peer: account, dark: config.dark, name: c.name, avatar_url: session.avatars.url(for: c.mobile_account_id),
                                    status: [handle, isContact ? Strings.Profile.isFriend : nil].compactMap { $0 }.joined(separator: " · "), online: false, bio: "", group: "", friend: relation,
                                    friendActions: !c.is_saved && !account.isEmpty, canMessage: true, busy: busy, notice: notice,
                                    chat: chat, mediaTicket: PairxChatMedia.ticket ?? "")
        profile.user = c.peer_id.isEmpty ? nil : c.peer_id
        profile.username = c.username
        profile.publicName = c.public_name
        profile.customName = savedNote?.customName
        profile.note = savedNote?.note
        profile.canEditNote = !c.is_saved && !c.isBot && !account.isEmpty
        profile.protected = c.isProtected; profile.protectedSince = c.e2ee_at
        if c.isBot {
            profile.bot = botPage(store.knownBot(c), username: c.username ?? c.name)
            profile.friendActions = false
            profile.canEditNote = false
        }
        return profile
    }

    /// A bot's part of its page; before its `bot_info` comes, the mark alone.
    static func botPage(_ info: BotInfo?, username: String) -> PairxProfileSnapshot.Bot {
        guard let info else { return .init(username: username) }
        return .init(username: info.username, about: info.description ?? info.about, commands: info.commands, official: info.official,
                     inline: info.inline, inlineAllowed: info.inline_allowed)
    }
}
