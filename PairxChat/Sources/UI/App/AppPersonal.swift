import SwiftUI

/// The state behind the profile screen, owned by Swift: preferences, friends, the avatar and the profile's settings. Pairx's
/// study screens (home, scanner, schedule, passes, history) moved into the mini app Pairx.
@MainActor final class AppPersonal: ObservableObject {
    private struct Loadable<T> { var data: T?; var loading = false; var fetching = false; var error = "" }
    let profile: PersonalPresentation
    var openFriends: () -> Void = {}
    var go: (String) -> Void = { _ in }
    @Published private(set) var preferences: AppPreferences
    private let session: AppSession
    private var user: AuthUser
    private let preview: Bool
    private var client: AuthClient? { preview ? nil : session.client }
    private var friends: [AppFriend]
    /// The demonstration's personal names; the real ones are opened by the chat (ChatStore+PersonalNames.swift).
    private var demoNotes: [String: PersonNote] = [:]
    private var notes: [String: PersonNote] {
        get { preview ? demoNotes : ChatRuntime.shared.session?.store.notes ?? [:] }
        set { if preview { demoNotes = newValue } }
    }
    /// The sealed records the server keeps: the chat opens them.
    private(set) var sealedNotes: [SealedNoteRow] = []
    private var namesObserver: NSObjectProtocol?
    private var friendCode = "", username: String?, incoming = 0
    /// The contacts as last read, for the contacts screen to open with; nil before the first answer.
    private(set) var contactsDocument: Data?
    /// Pending friend requests are removed in one-way contacts (kept empty for config compatibility).
    private(set) var friendRequests: [String: String] = [:]
    private var contactsObserver: NSObjectProtocol?
    private var privacy = Loadable<PersonalPrivacy>()
    private var avatar: String?, avatarError = "", avatarRevision = 0
    /// My photo as the device kept it (one folder per account, erased on sign-out): shown until the server answers.
    private let avatarFiles: AvatarFiles?
    /// The day I joined and my description (`account/profile`); the demonstration has its own.
    private var details: ProfileDetails?, detailsFailed = false
    private var detailsLoad: Task<Void, Never>?
    private var detailsSaving = false
    /// Which read of them is the latest: one cancelled (by a save) does not clear the next one's task.
    private var detailsRead = 0
    private var page = 1, notice = "", busy = false
    private var live = false, tab = "", dark = false
    private var scroll = ["profile": 0]
    private var generation = 0
    private var storageKey: String { "pairx.preferences.v1.\(user.id)" }

    init(session: AppSession, user: AuthUser, preview: Bool, dark: Bool) {
        self.session = session; self.user = user; self.preview = preview; self.dark = dark
        let stored = preview ? nil : UserDefaults.standard.data(forKey: "pairx.preferences.v1.\(user.id)").flatMap { try? JSONSerialization.jsonObject(with: $0) }
        var preferences = AppPreferences.read(stored)
        if preview { preferences.group = "ГР-01" }
        self.preferences = preferences
        let demoDoc = preview ? FriendsDemo.document() : nil
        friends = demoDoc?.friends.map {
            AppFriend(id: $0.id, name: $0.name, publicName: $0.publicName, username: $0.username, customName: $0.customName, note: $0.note, createdAt: $0.createdAt)
        } ?? []
        if let demoDoc {
            demoNotes = Dictionary(uniqueKeysWithValues: demoDoc.notes.map { ($0.id, $0) })
            friendCode = demoDoc.code
            details = .demo
        }
        let photos = preview ? nil : AvatarFiles(account: user.id)
        avatarFiles = photos
        avatar = photos?.photo(of: user.id)
        profile = PersonalPresentation(Self.placeholder(user, "profile"))
        profile.send = { [weak self] section, action, value in self?.handle("profile", section, action, value) }
        // nil is success here: `self?.saveDescription(text) ?? …` would turn it into the failure.
        profile.saveDescription = { [weak self] text in
            guard let self else { return Strings.Store.actionFailed }
            return await self.saveDescription(text)
        }
        profile.reloadDetails = { [weak self] in self?.loadDetails() }
        contactsObserver = NotificationCenter.default.addObserver(forName: .pairxContactsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self, !self.preview else { return }; self.loadFriends() }
        }
        namesObserver = NotificationCenter.default.addObserver(forName: .pairxPersonalNamesChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { guard let self, !self.preview else { return }; self.publish() }
        }
        publish()
    }
    /// Which tab is on screen and whether the app is in front; hidden screens load nothing.
    func setActive(tab: String, live: Bool, dark: Bool) {
        let changed = self.tab != tab || self.live != live
        self.tab = tab; self.live = live; self.dark = dark
        if changed, live { refresh(force: false) }
        publish()
    }
    var haptics: Bool { preferences.haptics }
    var chatFriends: [FriendRef] { friends.map { FriendRef(id: $0.id, name: $0.name) } }
    var chatNotes: [String: PersonNote] { preview ? demoNotes : [:] }
    /// Contacts & personal notes requests. Also supports preview mode locally.
    func friendsRequest(_ call: FriendsCall) async throws -> Data {
        if preview { return try handlePreviewFriends(call) }
        guard let client else { throw ApiError(message: Strings.Personal.friendsUnavailable, status: 0) }
        if case .avatar = call { return try await client.get(call.path) }
        if case .checkUsername = call { return try await client.get(call.path) }
        if case .lookup = call {
            let body = try JSONSerialization.data(withJSONObject: call.body ?? [:])
            return try await client.post(call.path, body: body)
        }
        let token = generation
        if case .change(.note(let account, let customName, let note)) = call {
            let reply = try await saveNote(client: client, account: account, name: customName, note: note)
            if generation == token {
                publish()
                ChatRuntime.shared.session?.store.refresh()
            }
            return reply
        }
        let reply: Data
        if let body = call.body { reply = try await client.post(call.path, body: try JSONSerialization.data(withJSONObject: body)) }
        else { reply = try await client.get(call.path) }
        let data = try AppFriendsData.decode(reply)
        // A name typed while adding someone goes sealed once they are added, as any other.
        if case .change(let change) = call, let personal = change.personal, let account = personal.account ?? data.added {
            _ = try? await saveNote(client: client, account: account, name: personal.name, note: personal.note)
        }
        if generation == token {
            accept(data)
            if case .change = call {
                NotificationCenter.default.post(name: .pairxContactsChanged, object: nil)
                ChatRuntime.shared.session?.store.refresh()
            }
        }
        return data.document
    }

    private func handlePreviewFriends(_ call: FriendsCall) throws -> Data {
        var doc = FriendsDocument(
            code: friendCode,
            username: username,
            friends: friends.map { FriendsFriend(id: $0.id, name: $0.name, publicName: $0.publicName, username: $0.username, customName: $0.customName, note: $0.note, createdAt: $0.createdAt) },
            notes: Array(notes.values)
        )
        switch call {
        case .avatar, .checkUsername: return Data("{}".utf8)
        case .lookup(let code):
            guard let person = FriendsDemo.lookup(code, in: doc) else {
                throw ApiError(message: Strings.Contacts.lookupNotFound, status: 404)
            }
            var obj: [String: Any] = ["id": person.id, "name": person.name, "is_contact": person.isContact]
            if let pub = person.publicName { obj["public_name"] = pub }
            if let un = person.username { obj["username"] = un }
            if let cn = person.customName { obj["custom_name"] = cn }
            if let nt = person.note { obj["note"] = nt }
            return try JSONSerialization.data(withJSONObject: ["success": true, "person": obj])
        case .list:
            return AppFriendsData(code: friendCode, username: username, allowMarking: false, friends: friends, notes: Array(notes.values)).document
        case .change(let change):
            doc = FriendsDemo.apply(change, to: doc)
            friends = doc.friends.map {
                AppFriend(id: $0.id, name: $0.name, publicName: $0.publicName, username: $0.username, customName: $0.customName, note: $0.note, createdAt: $0.createdAt)
            }
            notes = Dictionary(uniqueKeysWithValues: doc.notes.map { ($0.id, $0) })
            username = doc.username
            publish()
            syncDemoChatConversations(after: change)
            if case .note(let account, let customName, let note) = change {
                let obj: [String: Any] = ["success": true, "account": account, "custom_name": customName ?? NSNull(), "note": note ?? NSNull()]
                return try JSONSerialization.data(withJSONObject: obj)
            }
            return AppFriendsData(code: friendCode, username: username, allowMarking: false, friends: friends, notes: Array(notes.values)).document
        }
    }

    private func syncDemoChatConversations(after change: FriendsChange) {
        guard let store = ChatRuntime.shared.session?.store else { return }
        switch change {
        case .addAccount(_, _, _), .add(_, _, _):
            let updated = store.conversations.map { c -> Conversation in
                guard let acc = c.mobile_account_id, friends.contains(where: { $0.id == acc }) else { return c }
                var copy = c
                copy.is_contact = true; copy.is_friend = true
                if copy.isRequest { copy.is_request = false }
                if let custom = notes[acc]?.customName, !custom.isEmpty { copy.name = custom }
                return copy
            }
            store.conversations(updated)
        case .remove(let account):
            let updated = store.conversations.map { c -> Conversation in
                guard c.mobile_account_id == account else { return c }
                var copy = c; copy.is_contact = false; copy.is_friend = false; return copy
            }
            store.conversations(updated)
        case .note(let account, let customName, _):
            let cleaned = customName.flatMap(ContactsLimits.normalizedCustomName)
            let updated = store.conversations.map { c -> Conversation in
                guard c.mobile_account_id == account else { return c }
                var copy = c
                copy.name = cleaned ?? copy.public_name ?? (copy.username.map { "@" + $0 } ?? copy.name)
                return copy
            }
            store.conversations(updated)
        case .username: break
        }
    }

    /// Seals a personal name and note on this device (only my devices read them) and gives the server the block.
    private func saveNote(client: AuthClient, account: String, name: String?, note: String?) async throws -> Data {
        guard let store = ChatRuntime.shared.session?.store else { throw ApiError(message: Strings.Contacts.namesNeedProtection, status: 0) }
        let sealed: (body: [String: Any], revision: UInt64)
        do { sealed = try await store.sealPersonalNote(account: account, name: name, note: note) }
        catch let ChatError.server(_, message, _) { throw ApiError(message: message, status: 400) }
        let reply = try await client.post(FriendsChange.note(account: account, customName: nil, note: nil).path,
                                          body: try JSONSerialization.data(withJSONObject: sealed.body))
        store.tookPersonalNote(account: account, name: name, note: note, revision: sealed.revision)
        return reply
    }

    /// The chat's ticket and avatars: the same two requests JavaScript used to answer.
    func chatSession(kind: String, peer: String?) async throws -> [String: Any] {
        guard let client else { throw ApiError(message: Strings.Error.signInRequired, status: 401) }
        return try await Self.chatSession(client: client, kind: kind, peer: peer)
    }
    /// The chat's ticket or a person's avatar: for the screens, and for a call's push before any screen exists (CallCenter.wake).
    static func chatSession(client: AuthClient, kind: String, peer: String?) async throws -> [String: Any] {
        if kind == "ticket" {
            let data: [String: Any]
            do { data = try AppJSON.object(try await client.post("/chat/session", body: Data("{}".utf8))) }
            catch let error as ApiError where error.status == RequiredUpdate.status {
                // This version no longer gets chats: the screen that says so cannot be closed (AppUpdatePrompt.swift).
                NotificationCenter.default.post(name: RequiredUpdate.required, object: nil)
                throw error
            }
            if let warning = RequiredUpdate.warning(data) { NotificationCenter.default.post(name: RequiredUpdate.warned, object: nil, userInfo: ["warning": warning]) }
            guard let ticket = data["ticket"] as? String, let url = data["url"] as? String else { throw ApiError(message: Strings.Error.badResponse, status: 502) }
            return ["ticket": ticket, "url": url]
        }
        // A person's public details for their page (PeerProfilePage): the reply as it came, decoded on the chat's side.
        if kind == "profile" { return ["profile": String(decoding: try await client.get(ProfileDetails.path(account: peer ?? "")), as: UTF8.self)] }
        var components = URLComponents(); components.path = "/profile/avatar"; components.queryItems = [URLQueryItem(name: "account", value: peer ?? "")]
        return ["avatar": try AppJSON.object(try await client.get(components.string ?? "/profile/avatar"))["avatar"] as? String ?? NSNull()]
    }
    /// What the profile needs at launch, now that the chat opens first: the friends (the chat shows them too) and my
    /// avatar, which the profile tab shows. Once per session.
    func preload() {
        guard !preloaded, client != nil else { return }
        preloaded = true
        loadFriends()
        loadAvatar()
        loadDetails()
    }
    private var preloaded = false
    /// The same again after a launch without a network (AppSession.onReconnected).
    func reload() { preloaded = false; preload() }
    func scrollToTop(_ screen: String) { scroll[screen, default: 0] += 1; publish() }
    /// The account was renamed on its page; the header shows the new name at once.
    func renamed(_ name: String) { user = AuthUser(id: user.id, fullName: name); publish() }
    /// The demonstration's username, which has no server reply to come with (AppUsername).
    func previewUsername(_ name: String?) { guard preview else { return }; username = name; publish() }
    func teardown() {
        generation += 1; live = false; detailsLoad?.cancel()
        if let contactsObserver { NotificationCenter.default.removeObserver(contactsObserver); self.contactsObserver = nil }
    }

    // MARK: Loading
    private func refresh(force: Bool) {
        guard live, client != nil else { return }
        if tab == "profile" { loadFriends(); loadSection(profile.section); loadAvatar(); loadDetails() }
    }
    private func fetch(_ path: String) async throws -> Data {
        guard let client else { throw ApiError(message: Strings.Error.signInRequired, status: 401) }
        return try await client.get(path)
    }
    /// Runs a request for the session that started it; a reply after logout or account change is dropped.
    private func load<T>(_ path: KeyPath<AppPersonal, Loadable<T>>, set: @escaping (inout Loadable<T>) -> Void, _ work: @escaping () async throws -> T, write: @escaping (AppPersonal, Loadable<T>) -> Void) {
        var state = self[keyPath: path]
        guard !state.fetching else { return }
        state.fetching = true; state.loading = state.data == nil; state.error = ""; set(&state)
        write(self, state); publish()
        let token = generation
        Task { [weak self] in
            var next = state
            do { next.data = try await work() } catch { next.error = (error as? ApiError)?.message ?? Strings.Personal.loadFailed }
            guard let self, self.generation == token else { return }
            next.fetching = false; next.loading = false
            write(self, next); self.publish()
        }
    }
    /// Reloads one-way contacts and personal notes from `/account/contacts`.
    func friendRequested() { if !preview { loadFriends() } }
    private func loadFriends() {
        let token = generation
        Task { [weak self] in
            guard let self, let data = try? AppFriendsData.decode(try await self.fetch("/account/contacts")), self.generation == token else { return }
            self.accept(data)
        }
    }
    private func accept(_ data: AppFriendsData) {
        friends = data.friends
        contactsDocument = data.document
        sealedNotes = data.sealedNotes
        if let store = ChatRuntime.shared.session?.store, let client {
            store.setSealedNotes(data.sealedNotes)
        }
        friendCode = data.code; username = data.username; incoming = 0
        friendRequests = [:]
        privacy.data = PersonalPrivacy(allow_marking: false)
        publish()
    }
    private func loadSection(_ section: String) {
        guard live, client != nil else { return }
        switch section {
        case "privacy": load(\.privacy, set: { _ in }, {
            PersonalPrivacy(allow_marking: false)
        }, write: { $0.privacy = $1 })
        default: break
        }
    }
    private func loadAvatar() {
        let token = generation, account = user.id
        Task { [weak self] in
            guard let self else { return }
            do {
                let path = "/profile/avatar?account=" + (account.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")
                let value = try AppJSON.object(try await self.fetch(path))["avatar"] as? String
                guard self.generation == token else { return }
                if value != self.avatar { self.avatarFiles?.save(value, of: account) }
                self.avatar = value; self.avatarError = ""
            } catch { guard self.generation == token else { return }; self.avatarError = (error as? ApiError)?.message ?? Strings.Personal.avatarFailed }
            self.publish()
        }
    }
    /// My details under my name. A failure shows only while there is nothing to show; 404 (no such account yet) is no failure.
    private func loadDetails() {
        guard client != nil, !detailsSaving, detailsLoad == nil else { return }
        let token = generation
        detailsRead += 1
        let read = detailsRead
        detailsLoad = Task { [weak self] in
            guard let self else { return }
            let result: Result<ProfileDetails, Error>
            do { result = .success(try ProfileDetails.decode(try await self.fetch(ProfileDetails.path))) } catch { result = .failure(error) }
            // Cancelled by a save or a sign-out: whatever came is not this read's to show.
            guard self.detailsRead == read else { return }
            self.detailsLoad = nil
            guard self.generation == token, !Task.isCancelled else { return }
            switch result {
            case .success(let value): self.details = value; self.detailsFailed = false
            case .failure(let error): self.detailsFailed = (error as? ApiError)?.status != 404 && self.details == nil
            }
            self.publish()
        }
    }
    /// Saves my description from the profile's editor; nil when it is saved, else what went wrong.
    private func saveDescription(_ text: String) async -> String? {
        guard details != nil else { return Strings.Profile.detailsFailed }
        let token = generation
        detailsLoad?.cancel(); detailsLoad = nil; detailsRead += 1
        detailsSaving = true
        defer { detailsSaving = false }
        do {
            let value: ProfileDetails
            if preview { value = ProfileDetails(registrationDay: details?.registrationDay ?? ProfileDetails.demo.registrationDay, description: text) }
            else {
                guard let client else { return Strings.Error.signInRequired }
                value = try ProfileDetails.decode(try await client.post(ProfileDetails.path, body: try JSONSerialization.data(withJSONObject: ["description": text])))
            }
            guard generation == token else { return nil }
            details = value; detailsFailed = false; publish()
            return nil
        } catch {
            if let message = (error as? ApiError)?.message, !message.isEmpty { return message }
            return Strings.Store.actionFailed
        }
    }

    // MARK: Actions
    private func save(_ change: (inout AppPreferences) -> Void) {
        var next = preferences; change(&next)
        next = AppPreferences.read(next.json)
        preferences = next
        if !preview, let data = try? JSONSerialization.data(withJSONObject: next.json) { UserDefaults.standard.set(data, forKey: storageKey) }
        publish()
    }
    /// One at a time: a second one while it runs is not taken.
    private func operation(_ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true; notice = ""; publish()
        let token = generation
        Task { [weak self] in
            var message: String?
            do { try await work() } catch { message = (error as? ApiError)?.message ?? Strings.Store.actionFailed }
            guard let self, self.generation == token else { return }
            if let message { self.notice = message }
            self.busy = false; self.publish()
        }
    }
    private func handle(_ screen: String, _ section: String, _ action: String, _ value: Any?) {
        if action == "section" { notice = ""; loadSection(section); publish(); return }
        guard live else { return }
        switch (section, action) {
        case ("overview", "friends"): openFriends()
        case ("overview", "chat"): go("chat")
        case ("overview", "saved"):
            go("chat")
            // The chat tab connects and becomes active a moment after it is shown; until then it opens nothing.
            Task { @MainActor in
                for _ in 0..<30 {
                    if let store = ChatRuntime.shared.session?.store, store.active, store.connected { store.openSaved(); return }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
            }
        case ("settings", "logout"):
            guard value as? Bool == true, !busy else { return }
            Task { [weak self] in
                guard let self else { return }
                await self.session.logout()
                // Still signed in: the server did not end the session, and the profile says why (the welcome screen is not shown).
                if case .shell = self.session.phase, !self.session.notice.isEmpty { self.notice = self.session.notice; self.publish() }
            }
        case ("appearance", "theme"):
            guard let theme = value as? String, ["system", "light", "dark"].contains(theme) else { break }
            // The new theme spreads from the finger (ThemeReveal).
            let style: UIUserInterfaceStyle = theme == "dark" ? .dark : theme == "light" ? .light : UIScreen.main.traitCollection.userInterfaceStyle
            ThemeReveal.run(to: style) { session.theme = theme; publish() }
        case ("appearance", "haptics"): if let on = value as? Bool { save { $0.haptics = on } }
        case ("help", "website"): if let url = URL(string: "https://\(Brand.site)") { UIApplication.shared.open(url) }
        case (_, "refresh"): if section == "privacy" { loadSection(section) } else if section == "avatar" { loadAvatar() } else { refresh(force: true) }
        case ("privacy", "consent"), ("privacy", "export"), ("privacy", "delete"): privacyAction(action, value)
        case ("avatar", "avatar"): avatarAction(value)
        default: break
        }
    }
    private func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
        guard let client else { throw ApiError(message: Strings.Error.signInRequired, status: 401) }
        return try AppJSON.object(try await client.post(path, body: try JSONSerialization.data(withJSONObject: body)))
    }
    private func privacyAction(_ action: String, _ value: Any?) {
        if action == "consent", !(value is Bool) { return }
        if action == "delete", value as? String != "DELETE_MOBILE_ACCOUNT" { return }
        operation { [weak self] in
            guard let self else { return }
            if self.preview { self.notice = Strings.Personal.demoUnchanged; return }
            guard let client = self.client else { return }
            switch action {
            case "consent":
                let data = try await client.post("/friends", body: try JSONSerialization.data(withJSONObject: ["action": "consent", "allow_marking": value as? Bool ?? false]))
                self.accept(try AppFriendsData.decode(data))
            case "export":
                let exported = try AppJSON.object(try await client.get("/profile/export"))["data"] ?? [String: Any]()
                let text = String(decoding: (try? JSONSerialization.data(withJSONObject: exported, options: [.prettyPrinted, .sortedKeys])) ?? Data(), as: UTF8.self)
                guard self.live, self.tab == "profile" else { return }
                self.share(text)
            default:
                guard await OwnerCheck.confirm(Strings.Owner.delete) else { self.notice = Strings.Owner.cancelled; return }
                // Leaving the groups is not taken back, so the proof the service wants is asked for before it.
                try await client.proveOwnerAhead()
                // Out of the protected group chats first: only this device can say it leaves them.
                await ChatRuntime.shared.leaveProtectedGroupsForGood()
                _ = try await self.post("/profile/delete", ["confirm": "DELETE_MOBILE_ACCOUNT"])
                ChatRuntime.shared.erase(account: self.user.id)
                UserDefaults.standard.removeObject(forKey: self.storageKey)
                try await client.forget()
                await self.session.forgotten()
            }
        }
    }
    private func avatarAction(_ value: Any?) {
        let image = value as? String
        if value != nil, !(value is NSNull) {
            guard let image, image.utf8.count <= 4_000_000, image.range(of: "^[A-Za-z0-9+/]+={0,2}$", options: .regularExpression) != nil else { return }
        }
        operation { [weak self] in
            guard let self else { return }
            let next: String?
            if self.preview { next = image.map { "data:image/jpeg;base64," + $0 } }
            else { next = try await self.post("/profile/avatar", ["image": image ?? NSNull()])["avatar"] as? String }
            self.avatar = next; self.avatarRevision += 1
            self.avatarFiles?.save(next, of: self.user.id)
        }
    }
    private func share(_ text: String) {
        ScreenFront.whenFree { front in
            let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = front.view
            front.present(sheet, animated: true)
        }
    }

    // MARK: Snapshot
    private func resource<T: Decodable>(_ value: Loadable<T>) -> PersonalResource<T> { PersonalResource(data: value.data, loading: value.loading, fetching: value.fetching, error: value.error) }
    private func snapshot(_ screen: String, section: String) -> PersonalSnapshot {
        let visible = tab == screen
        let dashboard = DashboardSnapshot(account: user.id, name: user.fullName, theme: session.theme, version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                                          error: "", section: section, notice: notice, dark: dark, active: live && visible, preview: preview, haptics: preferences.haptics, busy: busy)
        var value = PersonalSnapshot(dashboard: dashboard, screen: screen, scenario: "data", group: preferences.group, visible: visible, logoutBusy: session.busy,
                                refreshing: false, bottom: -90, scrollRequest: scroll[screen] ?? 0, page: page, avatarRevision: avatarRevision,
                                friends: friends.map { PersonalFriend(id: $0.id, name: $0.name, authorized: $0.authorized) },
                                avatar: avatar, avatarError: avatarError, privacy: resource(privacy))
        value.username = username; value.friendCode = friendCode.isEmpty ? nil : friendCode; value.incoming = incoming
        value.details = details; value.detailsFailed = detailsFailed
        return value
    }
    private func publish() {
        profile.apply(snapshot("profile", section: profile.section))
        objectWillChange.send()
    }
    private static func placeholder(_ user: AuthUser, _ screen: String) -> PersonalSnapshot {
        let empty = DashboardSnapshot(account: user.id, name: user.fullName, theme: "system", version: "", error: "", section: "overview", notice: "", dark: false, active: false, preview: false, haptics: false, busy: false)
        return PersonalSnapshot(dashboard: empty, screen: screen, scenario: "data", group: "", visible: false, logoutBusy: false, refreshing: false, bottom: 0, scrollRequest: 0, page: 1, avatarRevision: 0,
                                friends: [], avatar: nil, avatarError: "", privacy: PersonalResource(data: nil, loading: false, fetching: false, error: ""))
    }

}
