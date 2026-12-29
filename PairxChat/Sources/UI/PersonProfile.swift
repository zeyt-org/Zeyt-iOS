import UIKit

/// One person's page, the same wherever it opens — a group's member, the friends list, a people search, a story — as
/// in mature social apps: «Написать» whether or not there is a chat yet, the friendship as it is,
/// and once a chat exists everything its own profile has (calls, what it shares, its settings, report and block). The
/// one exception is someone who takes messages only from friends: then there is no «Написать» until there is a chat.
/// The chat's header keeps its own profile of the open chat (ChatViewStateBuilder.profile); this drives the same page
/// (PeerProfilePage) for every other door. The server says who they are and whether a message reaches them (`person`).
@MainActor final class PersonProfile {
    /// What the door already knows of them: their chat id, their account, or both.
    struct Known: Equatable {
        var user: String?
        var account: String?
        var name: String
        var username: String?
    }

    let session: ChatSession
    private(set) var known: Known
    private(set) var page: PersonPage?
    /// Drawn again after anything here changes.
    var onChange: (() -> Void)?
    /// Leaves the page for the chats and does the rest there.
    var openChat: (@escaping () -> Void) -> Void = { $0() }
    var close: () -> Void = {}
    private var restarting = false
    /// The friends screen keeps its own list (and its demonstration): it runs the friendship and says how it stands.
    /// Elsewhere the app's friends request does it and the chat's copy of the list says how it stands.
    var runFriendship: ((FriendsChange) -> Void)?
    var friendship: ((_ account: String) -> (relation: String, busy: Bool, notice: String))?

    private var loading = false
    /// Asked since the page opened.
    private var asked = false
    private var busy = false
    /// A friendship change or a change to our chat that failed.
    private var notice = ""
    /// One kind of what our chat shares, for its page.
    private var category: MediaCategory = .media
    private var items: [Message] = []
    private var cursor = ""
    private var mediaBusy = false
    private var mediaError = ""
    private var generation = 0
    private var contactsObserver: NSObjectProtocol?

    init(session: ChatSession, known: Known) {
        self.session = session
        self.known = known
        // Opened again: their page as last answered (ScreenMemory), asked for anew by `load`.
        page = session.store.knownPerson(user: known.user, account: known.account)
        contactsObserver = NotificationCenter.default.addObserver(forName: .pairxContactsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    deinit {
        if let contactsObserver { NotificationCenter.default.removeObserver(contactsObserver) }
    }

    private var store: ChatStore { session.store }

    /// Their account: what the server said, else what the door knew, else our chat's.
    var account: String? {
        if let account = page?.person.mobile_account_id ?? known.account, !account.isEmpty { return account }
        return dialogByUser?.mobile_account_id
    }
    var user: String? { page?.person.id ?? known.user ?? dialogByAccount?.peer_id }
    private var dialogs: [Conversation] { store.conversations.filter { !$0.isGroup && !$0.is_saved } }
    private var dialogByUser: Conversation? {
        guard let user = page?.person.id ?? known.user, !user.isEmpty else { return nil }
        return dialogs.first { $0.peer_id == user }
    }
    private var dialogByAccount: Conversation? {
        guard let account = page?.person.mobile_account_id ?? known.account, !account.isEmpty else { return nil }
        return dialogs.first { $0.mobile_account_id == account }
    }
    /// Our personal chat, once there is one: a protected one before any other the server names (ChatStore+Person.swift).
    var conversation: Conversation? { store.personChat(user: known.user, account: known.account, page: page) }

    // MARK: Loading

    /// Asks the server who they are; an older server leaves the page to what the door and the chats know.
    func load() {
        guard !loading, !asked else { return }
        asked = true
        fetchPerson()
        loadMedia(more: false)
    }

    func reload() {
        guard !loading else { return }
        fetchPerson()
    }

    private func fetchPerson() {
        let known = known
        guard store.personSupported else { resolveWithoutServer(); return }
        loading = true
        Task { [weak self] in
            let found = try? await self?.store.person(user: known.user, account: known.account)
            guard let self, self.known == known else { return }
            self.loading = false
            if let found { self.page = found }
            self.loadMedia(more: false)
            self.onChange?()
        }
    }

    /// Without `person`: a friend known only by account is found among the chat's contacts.
    private func resolveWithoutServer() {
        guard user == nil, let account = known.account, !account.isEmpty else { loadMedia(more: false); return }
        loading = true
        Task { [weak self] in
            let found = (try? await self?.store.contacts())?.first { $0.mobile_account_id == account }
            guard let self else { return }
            self.loading = false
            if let found { self.known.user = found.id; if self.known.username == nil { self.known.username = found.username } }
            self.loadMedia(more: false)
            self.onChange?()
        }
    }

    /// A newer request replaces an older one: switching kinds quickly never shows the wrong kind's items.
    private func loadMedia(more: Bool) {
        guard let conversation, store.mediaSupported, !(more && (mediaBusy || cursor.isEmpty)) else { return }
        generation += 1
        let mine = generation, category = category, page = more ? cursor : ""
        if !more { items = store.knownMedia(conversation.id, category: category); cursor = "" }
        mediaBusy = true; mediaError = ""
        onChange?()
        Task { [weak self] in
            do {
                guard let data = try await self?.store.conversationMedia(conversation.id, category: category, cursor: page) else { return }
                guard let self, mine == self.generation else { return }
                if !more { self.items = [] }
                let have = Set(self.items.map(\.id))
                self.items += data.messages.filter { !have.contains($0.id) && $0.conversation_id == conversation.id }
                self.cursor = data.next_cursor ?? ""
            } catch {
                guard let self, mine == self.generation else { return }
                self.mediaError = (error as? ChatError)?.message ?? Strings.Store.attachmentsFailed
            }
            guard let self, mine == self.generation else { return }
            self.mediaBusy = false
            self.onChange?()
        }
    }

    // MARK: The page

    func snapshot() -> PairxProfileSnapshot {
        let config = session.current, conversation = conversation, account = account ?? ""
        var state: (relation: String, busy: Bool, notice: String)
        if let friendship, !account.isEmpty {
            state = friendship(account)
            if state.notice.isEmpty { state.notice = notice }
        } else {
            let inContacts = !account.isEmpty && (config.friends.contains { $0.id == account } || page?.is_contact == true || conversation?.isContact == true)
            state = (inContacts ? "friend" : "none", busy, notice)
        }
        let savedNote = account.isEmpty ? nil : store.notes[account]
        let customName = savedNote?.customName ?? page?.custom_name
        let note = savedNote?.note ?? page?.note
        let publicName = page?.person.public_name ?? conversation?.public_name
        let baseName = page?.person.name ?? conversation?.name ?? known.name
        let name = customName ?? baseName
        let username = page?.person.username ?? conversation?.username ?? known.username
        let handle = username.map { "@" + $0 }.flatMap { $0 == name ? nil : $0 }
        let chat = conversation.map {
            ChatViewStateBuilder.profileChat(session: session, conversation: $0, media: items, category: category, hasMore: !cursor.isEmpty,
                                             busy: mediaBusy, error: mediaError)
        }
        let reachable = page?.can_message ?? (user != nil)
        let mine = (page?.person.id ?? known.user) == store.selfID
        var profile = PairxProfileSnapshot(account: store.account, peer: account, dark: config.dark, name: name, avatar_url: session.avatars.url(for: account.isEmpty ? nil : account),
                                           status: [handle, state.relation == "friend" ? Strings.Profile.isFriend : nil].compactMap { $0 }.joined(separator: " · "),
                                           online: false, bio: "", group: "", friend: state.relation,
                                           friendActions: askable(account: account, mine: mine),
                                           canMessage: !mine && (conversation != nil || reachable), busy: state.busy, notice: state.notice,
                                           chat: chat, mediaTicket: chat != nil ? PairxChatMedia.ticket ?? "" : "")
        profile.user = user
        profile.username = username
        profile.publicName = publicName
        profile.customName = customName
        profile.note = note
        profile.canEditNote = !account.isEmpty && !mine
        // A bot: no contacts or personal notes.
        let person = store.isProtectedPerson(user: known.user, account: known.account, page: page)
        if !person, botInfo != nil || conversation?.isBot == true {
            profile.bot = ChatViewStateBuilder.botPage(botInfo, username: botInfo?.username ?? username ?? name)
            profile.friendActions = false
            profile.canEditNote = false
            profile.status = username.map { "@" + $0 } ?? ""
        }
        return profile
    }

    /// One-way contact actions are available for any non-self person with an account ID.
    private func askable(account: String, mine: Bool) -> Bool {
        !account.isEmpty && !mine
    }

    /// The page of a bot. The person of a protected chat has none: the server may not turn them, and the security code with
    /// them, into a bot's.
    private var botInfo: BotInfo? { store.personBot(user: known.user, account: known.account, page: page) }

    /// Nothing to write to: the page says why instead of a button that would only fail.
    var closedToMessages: Bool { conversation == nil && page?.can_message == false }

    // MARK: Actions

    func handle(_ action: String, _ messageID: String, _ text: String) {
        switch action {
        case "back": close()
        case "message": message()
        case "mediaJump", "voiceMessage":
            guard let conversation else { return }
            let store = store
            openChat { store.openMessage(messageID, in: conversation.id) }
        case "invite": if let code = InviteCode.parse(text) { store.openInvite(code) }
        case "call":
            if let conversation { CallCenter.shared.call(conversation, video: text == "video") }
        case "mute", "pin":
            guard let conversation else { return }
            let value = text == "true" ? true : text == "false" ? false : !(action == "pin" ? conversation.is_pinned == true : conversation.is_muted == true)
            run(Strings.Store.settingFailed) { try await $0.setPreference(action, conversation: conversation.id, value) }
        case "block":
            guard let conversation else { return }
            let blocked = text == "true" ? true : text == "false" ? false : !conversation.blocked
            run(Strings.Store.blockFailed) { try await $0.setBlocked(conversation.peer_id, blocked) }
        case "report":
            if let conversation, let reason = ReportReason(rawValue: text) { store.report(.conversation(conversation.id), reason: reason) }
        case "autoDelete":
            guard let conversation, let seconds = Int(text), AutoDelete.seconds.contains(seconds) else { return }
            run(Strings.AutoDelete.failed) { try await $0.setAutoDelete(conversation.id, seconds: seconds) }
        case "addFriend", "removeFriend": befriend(action)
        case "noteSaved": reload(); onChange?()
        case "botCommand":
            guard let info = botInfo, let command = info.commands.first(where: { $0.command == text }) else { return }
            guard let conversation else { message(); return }
            let store = store
            openChat { store.open(id: conversation.id); store.sendBotCommand(command, of: info) }
        case "botInline":
            guard let info = botInfo else { return }
            run(Strings.Store.settingFailed) { try await $0.setInlineAllowed(text == "true", username: info.username) }
        case "botRestart":
            // Its answer sends /start: a second tap before it would send another.
            guard let conversation, !restarting else { return }
            let store = store
            notice = ""; restarting = true
            Task { [weak self] in
                defer { self?.restarting = false }
                do {
                    try await store.setBlocked(conversation.peer_id, false)
                    self?.openChat { store.open(id: conversation.id); store.send("/start") }
                } catch {
                    self?.notice = (error as? ChatError)?.message ?? Strings.Store.blockFailed
                    self?.onChange?()
                }
            }
        case "mediaCategory":
            guard let next = MediaCategory(rawValue: text), next != category else { return }
            category = next; loadMedia(more: false)
        case "mediaMore": loadMedia(more: true)
        case "mediaRetry": loadMedia(more: false)
        default: break
        }
    }

    /// Our chat, or a new one with them, as «Новый чат» starts it.
    private func message() {
        let store = store
        if let conversation {
            openChat { store.open(id: conversation.id) }
            return
        }
        guard !closedToMessages, let user else { return }
        let person = Person(id: user, name: page?.person.name ?? known.name, mobile_account_id: account, username: page?.person.username ?? known.username)
        openChat { store.create(person: person) }
    }

    private func befriend(_ action: String) {
        guard let account, !account.isEmpty else { return }
        let change: FriendsChange = action == "addFriend" ? .addAccount(account) : .remove(account)
        if let runFriendship { runFriendship(change); return }
        guard let run = ChatRuntime.shared.friendAction, !busy else { return }
        let owner = session.config.account
        busy = true; notice = ""; onChange?()
        Task { [weak self] in
            do {
                try await run(owner, change)
                self?.reload()
            } catch {
                self?.notice = (error as? ApiError)?.message ?? Strings.Friends.changeFailed
            }
            self?.busy = false; self?.onChange?()
        }
    }

    /// A change to our chat from its page; a failure is said on the page.
    private func run(_ failure: String, _ work: @escaping (ChatStore) async throws -> Void) {
        guard store.connected else { notice = Strings.Store.waitConnection; onChange?(); return }
        let store = store
        notice = ""
        Task { [weak self] in
            do { try await work(store) } catch {
                self?.notice = (error as? ChatError)?.message ?? failure
            }
            self?.onChange?()
        }
    }
}
