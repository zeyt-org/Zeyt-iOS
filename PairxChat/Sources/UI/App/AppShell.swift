import Combine
import SwiftUI

/// Stores and presentations of one signed-in account. They read the API through AuthClient; in the demonstration they never call it.
@MainActor private final class AppScreens: ObservableObject {
    let personal: AppPersonal
    /// Name and sign-in of the account (the accounts service); its sheets are presented by the shell.
    let accountScreen: AccountPresentation
    /// The calls tab.
    let calls: CallsPresentation
    @Published var pending: String?
    @Published var friendsOpen = false
    @Published var unread = 0
    let tabAvatar = AppTabAvatar()
    let tabIcons = AppTabIcons()
    /// Asks for a username after a sign-up, and once an older account without one (AppUsernamePrompt.swift).
    let usernamePrompt: AppUsernamePromptModel
    /// Tells once per App Store version that an update is out (AppUpdatePrompt.swift).
    let updatePrompt = AppUpdatePromptModel()
    /// This device's end-to-end encryption (AppKeys.swift, UI/Keys): it outlives these screens.
    let keys: KeysStore
    /// «Позже» on «Подтвердите этот iPhone»: until the next launch, or the account page's row.
    @Published var keysLater = false
    /// The look at whether «Сохраните доступ к переписке» may come now (`offerAccess`).
    private var accessLook: Task<Void, Never>?
    private var keysLink: AnyCancellable?
    private let account: String
    /// The screens drawn now. A shell drawn anew for the same account (a language chosen, AppLanguage) makes new screens
    /// before the old ones end: those must not take away what the new ones installed.
    private static weak var current: AppScreens?
    init(session: AppSession, user: AuthUser, client: AuthClient?, preview: Bool, dark: Bool) {
        personal = AppPersonal(session: session, user: user, preview: preview, dark: dark)
        account = user.id
        calls = CallsPresentation(account: user.id, dark: dark)
        let accountRequest: @MainActor (String, Data?) async throws -> Data = { path, body in
            guard let client else { throw ApiError(message: Strings.Error.noConnection, status: 0) }
            if let body { return try await client.post(path, body: body) }
            return try await client.get(path)
        }
        keys = AppKeys.shared.store(account: user.id, client: client, preview: preview)
        DocAccount.signedIn(account: user.id, name: user.fullName, preview: preview)
        if !preview { FilesSetup.signedIn(account: user.id) }
        accountScreen = AccountPresentation(store: AccountStore(preview: preview, request: accountRequest),
                                            sessions: SessionsStore(preview: preview, request: accountRequest),
                                            pending: PendingStore(preview: preview, request: accountRequest), keys: keys, preview: preview)
        usernamePrompt = AppUsernamePromptModel(personal: personal, account: user.id, name: user.fullName, preview: preview,
                                                email: { [accountScreen] in accountScreen.store.info?.email },
                                                onNamed: { [personal, preview] name in if preview { personal.previewUsername(name) } })
        // The shell is drawn anew for every language: the account learns each choice here.
        accountScreen.store.tellLanguage(account: user.id)
        personal.profile.accountPage = { [accountScreen] in AnyView(AppAccountPage(model: accountScreen)) }
        accountScreen.onUpdate = { [weak self] in guard let self else { return }; self.personal.profile.accountSummary = self.accountScreen.summary }
        accountScreen.store.onName = { [weak self, weak session] name in self?.personal.renamed(name); session?.renamed(name) }
        personal.profile.rename = { [accountScreen] name in
            await accountScreen.store.rename(name) == .done ? nil : accountScreen.store.notice ?? Strings.Error.nameNotSaved
        }
        if !preview { accountScreen.store.load() }
        accountScreen.openConfirm = { [weak self] in self?.accountScreen.sheet = nil; self?.keysLater = false }
        personal.openFriends = { [weak self] in self?.friendsOpen = true }
        // From the profile the friends screen is a page of its own stack: over the whole screen it slid down across the tab bar
        // when closed, and the bar's glass kept a trace of it for a moment.
        personal.profile.friendsPage = { [weak self, preview] in
            guard let self else { return AnyView(EmptyView()) }
            let profile = self.personal.profile
            let add = profile.addFriend
            profile.addFriend = nil
            return AnyView(AppFriends(personal: self.personal, account: self.account, preview: preview, dark: profile.snapshot.dashboard.dark, embedded: true, add: add,
                                      close: { [weak profile] in profile?.path.removeAll { $0 == "friends" } },
                                      // The chat over the friends, in the stack over the tabs; back leads to them again.
                                      openChat: { [weak self] then in self?.openChatFirst(then) }))
        }
        personal.profile.usernamePage = { [weak self, preview] in
            guard let self else { return AnyView(EmptyView()) }
            return AnyView(AppUsername(personal: self.personal, account: self.account, preview: preview, dark: self.personal.profile.snapshot.dashboard.dark))
        }
        ChatRuntime.shared.sendEvent = { [weak self] name, body in self?.chatEvent(name, body) }
        ChatRuntime.shared.friendAction = { [weak self] owner, change in
            guard let self, owner == self.account else { throw ApiError(message: Strings.Error.sessionChanged, status: 409) }
            _ = try await self.personal.friendsRequest(.change(change))
        }
        // A friend request while the app is open (`friend_request`): the lists learn it at once, and
        // a banner tells it unless the friends screen is in front, where it simply appears.
        ChatRuntime.shared.friendRequested = { [weak self] owner, frame in
            guard let self, owner == self.account else { return }
            self.personal.friendRequested()
            NotificationCenter.default.post(name: .pairxFriendRequest, object: nil)
            guard !self.friendsOpen, !self.personal.profile.path.contains("friends") else { return }
            InAppBanner.shared.showFriendRequest(account: frame.account, user: frame.userID, name: frame.name) { [weak self] in self?.personal.openFriends() }
        }
        // «Написать» in the calls tab opens the chat.
        calls.openChat = { [weak self] id in self?.openChatFirst { ChatRuntime.shared.openConversation(id) } }
        BrowserRuntime.shared.install(account: user.id, preview: preview)
        BrowserRuntime.shared.onReturnToOrigin = { [weak self] origin in
            self?.openChatFirst { ChatRuntime.shared.openConversation(origin.conversationID, messageID: origin.messageID) }
        }
        BrowserRuntime.shared.onInsertDraft = { [weak self] origin, text in
            self?.openChatFirst { ChatRuntime.shared.insertBrowserDraft(text, replyToID: origin.messageID, in: origin.conversationID) }
        }
        ChatRuntime.shared.chatElsewhereChanged = { [weak self] open in if self?.chatElsewhere != open { self?.chatElsewhere = open } }
        // A tapped chat push opens its conversation.
        AppNotifications.shared.install { [weak self] id in self?.openChat?(); ChatRuntime.shared.openConversation(id) }
        // A tapped friend request's push opens the friends screen.
        AppNotifications.shared.openFriends = { [weak self] in self?.personal.openFriends() }
        // An invite link opens the chat with the group's invite.
        AppLinks.shared.install { [weak self] code in self?.openChat?(); ChatRuntime.shared.openInvite(code) }
        // A public community's link opens its preview over the chats.
        AppLinks.shared.openCommunity = { [weak self] name in self?.openChat?(); ChatRuntime.shared.openCommunity(name) }
        AppLinks.shared.openBot = { [weak self] link in self?.openChat?(); ChatRuntime.shared.openBotLink(link) }
        if !preview { AppNotifications.shared.refreshPush() }
        // Opened without a network from what the phone keeps: what failed to load then is asked for once the server answers.
        // The chats have their own connection.
        session.onReconnected = { [weak self] in
            guard let self else { return }
            self.personal.reload()
            self.accountScreen.store.load()
            self.usernamePrompt.store.load()
            AppsRuntime.shared.refreshOfficial(); AppsRuntime.shared.refreshChatApps()
        }
        ChatRuntime.shared.chatsChanged = { [weak self] store in self?.chatsChanged(store) }
        keysLink = keys.objectWillChange.sink { [weak self] in DispatchQueue.main.async { self?.offerAccess() } }
        usernamePrompt.start()
        updatePrompt.check()
        tabIcons.avatar = tabAvatar
        Self.current = self
        // Drawn anew over a chat already running (a language chosen): it tells its unread count only on a change, so ask.
        if let store = ChatRuntime.shared.session?.store, ChatRuntime.shared.session?.config.account == account { store.publishUnread() }
    }
    var openChat: (() -> Void)?
    /// A chat asked for from another tab is being opened before the chats are shown (`openChatFirst`): the chat runs
    /// as if its tab were in front.
    @Published var chatArriving = false
    /// A chat is open in another tab's stack (a friend's page in the profile): the chat runs as if its tab were in front.
    @Published var chatElsewhere = false
    /// «Написать» from another tab: the chat opens while the page that asked is still on screen, and
    /// the chats come with it already open — not the list first and the chat sliding in over it. `open` asks the chat
    /// for it; `leave` takes away an asking page that covers the tabs (the full-screen friends).
    func openChatFirst(_ open: @escaping () -> Void, leave: @escaping () -> Void = {}) {
        // The stack over the tabs (AppShell.RootStack): the chat is pushed over the tab that asked, which stays under it; a page covering the tabs goes once the chat is there.
        if let nav = ChatRuntime.shared.rootNav, let openIn = ChatRuntime.shared.openChatIn {
            openIn(nav, open)
            Task { @MainActor in
                let store = { ChatRuntime.shared.session?.store }
                // The chat open before was left by `openIn`: the same one asked for again is not waited for in vain.
                for _ in 0..<60 where store()?.selected == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
                try? await Task.sleep(nanoseconds: 700_000_000)
                leave()
            }
            return
        }
        chatArriving = true
        Task { @MainActor in
            let store = { ChatRuntime.shared.session?.store }
            for _ in 0..<30 where store()?.active != true { try? await Task.sleep(nanoseconds: 50_000_000) }
            let before = store()?.selected?.id
            open()
            // A chat not yet made with them waits for the server, briefly.
            for _ in 0..<40 where store()?.selected?.id == before { try? await Task.sleep(nanoseconds: 50_000_000) }
            // Its messages first, as a chat opened from the list slides in only with them (ChatHostController.readyToPresent):
            // shown before they came, it filled and scrolled to its end in sight.
            for _ in 0..<12 where store().map({ $0.loading && $0.messages.isEmpty && $0.connected }) == true {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            // One more turn: the chat lays them out before it is seen.
            try? await Task.sleep(nanoseconds: 50_000_000)
            self.openChat?()
            leave()
            self.chatArriving = false
        }
    }
    /// What the chat used to send to JavaScript: session requests are answered from AuthClient, the unread count feeds the tab badge.
    private func chatEvent(_ name: String, _ body: [String: Any]) {
        if name == "onUnread", body["account"] as? String == account {
            // Told with every message and every read: the same count again would redraw the whole shell for nothing.
            let count = body["count"] as? Int ?? 0
            if unread != count { unread = count }
            return
        }
        // A community asked for by a link or a push opens over the chats.
        if name == "onShowChats", body["account"] as? String == account { openChat?(); return }
        if name == "onPushPermissionWanted", body["account"] as? String == account { AppNotifications.shared.requestPush(); return }
        guard name == "onSessionRequest", let id = body["id"] as? Int, let kind = body["kind"] as? String else { return }
        guard body["account"] as? String == account else { ChatRuntime.shared.respond(id: id, ok: false, payload: ["code": 409, "message": Strings.Error.sessionChanged]); return }
        let peer = body["peer"] as? String
        Task { [weak self] in
            guard let self else { return }
            do { ChatRuntime.shared.respond(id: id, ok: true, payload: try await self.personal.chatSession(kind: kind, peer: peer)) }
            catch { ChatRuntime.shared.respond(id: id, ok: false, payload: ["code": (error as? ApiError)?.status ?? 0, "message": (error as? ApiError)?.message ?? Strings.Error.chatUnavailable]) }
        }
    }
    // MARK: «Сохраните доступ к переписке»

    private func chatsChanged(_ store: ChatStore) {
        // An empty list that is still loading, or could not be read, says nothing.
        let has = store.conversations.contains(where: \.hasProtectedMessages)
        if has || (!store.loading && store.chatsKnown) { keys.protects(has) }
        offerAccess()
    }
    /// The sheet, or the rare check of the recovery code, comes by itself over the list of chats, once the chat where
    /// protection began is closed and nothing else is on screen. While one of them is due the screen is looked at every
    /// second: a chat, a sheet, a call ends without telling of it here. It has to be free twice in a row, so that nothing
    /// comes in the middle of a transition.
    func offerAccess() {
        guard accessLook == nil, keys.shouldKeepAccess || keys.shouldCheckCode else { return }
        accessLook = Task { @MainActor [weak self] in
            defer { self?.accessLook = nil }
            var free = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard let self, !Task.isCancelled, self.keys.shouldKeepAccess || self.keys.shouldCheckCode else { return }
                free = self.listInFront ? free + 1 : 0
                guard free == 2 else { continue }
                return self.accountScreen.open(self.keys.shouldKeepAccess ? .keepAccess : .checkCode)
            }
        }
    }
    /// The list of chats and nothing over it: no chat or page in the stack, no sheet, no typing in the search, no call, no
    /// browser, no lock.
    private var listInFront: Bool {
        let runtime = ChatRuntime.shared
        guard runtime.frontTab == "chat", let nav = runtime.rootNav, nav.viewControllers.count == 1, nav.transitionCoordinator == nil,
              let window = nav.view.window, window.rootViewController?.presentedViewController == nil,
              window.keyboardLayoutGuide.layoutFrame.height <= window.safeAreaInsets.bottom + 1,
              UIApplication.shared.applicationState == .active else { return false }
        return accountScreen.sheet == nil && pending == nil && !friendsOpen && !usernamePrompt.shown && !updatePrompt.shown && !updatePrompt.required
            && keys.waitingLink == nil && !calls.inCall && !BrowserRuntime.shared.isPresented && !AppLock.shared.locked
    }
    func teardown() {
        accessLook?.cancel(); accessLook = nil; keysLink = nil
        tabIcons.stop()
        personal.teardown()
        calls.teardown()
        accountScreen.store.teardown()
        accountScreen.sessions.teardown()
        // Replaced by screens of the same account: the chat, the hooks and the links are theirs now.
        if let current = Self.current, current !== self, current.account == account { return }
        ChatRuntime.shared.sendEvent = nil; ChatRuntime.shared.friendAction = nil; ChatRuntime.shared.friendRequested = nil
        ChatRuntime.shared.chatElsewhereChanged = nil; ChatRuntime.shared.chatsChanged = nil
        AppNotifications.shared.uninstall()
        AppLinks.shared.uninstall()
        PairxEntry.shared.uninstall()
        BrowserRuntime.shared.onReturnToOrigin = nil
        BrowserRuntime.shared.onInsertDraft = nil
        BrowserRuntime.shared.uninstall(account: account)
        ChatRuntime.shared.reset(account: account)
    }
}

struct AppShell: View {
    @ObservedObject var session: AppSession
    let user: AuthUser
    let preview: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    // A hosting controller installed by hand does not get scenePhase; the application's own notifications say when it is in front.
    @State private var live = UIApplication.shared.applicationState != .background
    @StateObject private var holder = Holder()
    /// Only what is drawn here: the runtime itself changes with every step of a page's loading.
    @ObservedObject private var browser = BrowserRuntime.shared.shell
    /// The chat opens first, by design.
    @State private var tab = "chat"
    /// Built on first appearance: the colour scheme is not known in init.
    @MainActor private final class Holder: ObservableObject {
        private var links: [AnyCancellable] = []
        // The shell draws from the screens' state (covers, badge, chosen tabs), so their changes are its changes.
        @Published var screens: AppScreens? {
            didSet {
                guard let screens else { links = []; return }
                links = [screens.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }, screens.personal.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                         // My avatar's colour (AvatarColors) redraws the profile tab's icon.
                         AvatarColors.shared.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                         screens.accountScreen.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                         screens.calls.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                         screens.usernamePrompt.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                         screens.updatePrompt.objectWillChange.sink { [weak self] in self?.objectWillChange.send() },
                         screens.keys.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }]
            }
        }
    }
    var body: some View {
        Group {
            if let screens = holder.screens { tabs(screens) } else { Color.clear }
        }.onAppear {
            guard holder.screens == nil else { return }
            let screens = AppScreens(session: session, user: user, client: preview ? nil : session.client, preview: preview, dark: scheme == .dark)
            holder.screens = screens
            // Drawn anew for a language just chosen: back on the language page, not on the chats (AppLanguage).
            if AppLanguage.reopenLanguagePage {
                AppLanguage.reopenLanguagePage = false
                tab = "profile"
                screens.personal.profile.path = ["settings", "language"]
            }
            // `--files=<route>` (FilesCheck, a Dev build): the profile's page of «Файлы» opens without a tap.
            if FilesSetup.routeForCheck != nil { tab = "profile" }
        }
            .onChange(of: scheme) { next in
                holder.screens?.calls.dark = next == .dark
                if let screens = holder.screens { activate(screens, live, dark: next == .dark) }
            }
            // Zeyt Docs closed a document of a removed device: its screen is «Файлы»' own.
            .onReceive(NotificationCenter.default.publisher(for: FilesSetup.docsDeviceRemoved)) { _ in openRemovedFiles() }
    }
    /// «Устройство удалено из «Файлов»»: the profile's page of «Файлы», the app's side forgotten (FilesSetup.noticeRemoved).
    private func openRemovedFiles() {
        Task { await FilesSetup.shared.noticeRemoved() }
        guard let screens = holder.screens else { return }
        tab = "profile"
        screens.personal.profile.path = ["files"]
    }
    private func avatarIcon(_ screens: AppScreens) -> UIImage {
        let me = screens.personal.profile.snapshot
        return screens.tabAvatar.image(avatar: me.avatar, name: me.dashboard.name, selected: tab == "profile", dark: scheme == .dark, scale: displayScale)
    }
    private func tabs(_ screens: AppScreens) -> some View {
        // Three fixed tabs: calls sit left of the chats. Everything from the university is the mini app Pairx
        // (AppPairx.swift), so people who do not study there see nothing of it.
        // Communities are rows among the chats.
        // A tap on the tab already chosen sets the same value: its icon plays again (a new choice plays from onChange).
        // One stack over the tabs: every page and chat is pushed over the tab bar, which
        // goes and comes back with the root screen as a finger moves, never shown or hidden on its own.
        GeometryReader { proxy in
            ZStack {
                VStack(spacing: 0) {
                    if browser.isSplitMode {
                        BrowserSplitPane(runtime: BrowserRuntime.shared, totalHeight: proxy.size.height)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    RootStack(profile: screens.personal.profile) {
        TabView(selection: Binding(get: { tab }, set: { next in
            if next == tab { playIcon(screens, next) }
            ChatRuntime.shared.frontTab = next
            tab = next
        })) {
            // The badge counts missed calls not yet seen on this device; opening the tab sees them.
            CallsTabView(model: screens.calls).ignoresSafeArea().tabItem { Label { Text(Strings.Tabs.calls) } icon: { Image(uiImage: screens.tabIcons.image(.calls)) } }.badge(screens.calls.store?.unseenMissed ?? 0).tag("calls")
            AppChat(config: ChatHostConfig(account: user.id, dark: scheme == .dark, haptics: screens.personal.haptics, active: live && (tab == "chat" || screens.chatArriving || screens.chatElsewhere), preview: preview, scenario: .data,
                                           friends: screens.personal.chatFriends, notes: screens.personal.chatNotes, sealedNotes: screens.personal.sealedNotes, requests: screens.personal.friendRequests, name: user.fullName))
                .ignoresSafeArea()
                .tabItem { Label { Text(Strings.Tabs.chats) } icon: { Image(uiImage: screens.tabIcons.image(.chats)) } }.badge(screens.unread).tag("chat")
            PersonalRoot(model: screens.personal.profile)
                .tabItem {
                Label { Text(Strings.Tabs.profile) } icon: {
                    Image(uiImage: screens.tabIcons.playingAvatar() ?? avatarIcon(screens))
                }
            }.tag("profile")
        }.modifier(NoBottomScrollEdge())
            // The chats and the profile put their buttons into the stack's bar (ChatHostController.claimRootBar,
            // ProfileBarHook), so they flow into a pushed page's; the calls draw a bar of their own (CallsListController).
            .toolbar(tab == "calls" ? .hidden : .visible, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            // The profile's buttons as UIKit's own items of the stack's first screen: they flow into a page's back button
            // and back as a finger moves, which SwiftUI's toolbar on the tabs did not (it swapped them at the end).
            .background(ProfileBarHook(model: screens.personal.profile, bar: screens.personal.profile.bar, active: tab == "profile")
                .frame(width: 0, height: 0).accessibilityHidden(true))
        }.onChange(of: tab) { next in ChatRuntime.shared.frontTab = next; activate(screens, live); playIcon(screens, next); screens.offerAccess() }
            .background(AppTabIconsHook(icons: screens.tabIcons, avatar: avatarIcon(screens)).allowsHitTesting(false).accessibilityHidden(true))
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                live = true; activate(screens, true); screens.updatePrompt.check()
                // The ways back as they are now: another device may have made a code, or not be in use any more.
                screens.keys.refreshWaysBack(); screens.offerAccess()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in live = false; activate(screens, false) }
            .onAppear {
                activate(screens, live)
                screens.usernamePrompt.appeared()
                screens.updatePrompt.appeared()
                // The theme's reveal starts where the finger was (ThemeReveal).
                for window in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows) { ThemeReveal.track(window) }
            }.onDisappear { activate(screens, false) }
            .sheet(item: Binding(get: { screens.accountScreen.sheet }, set: { screens.accountScreen.sheet = $0 })) { sheet in
                AppAccountSheet(model: screens.accountScreen, sheet: sheet).preferredColorScheme(session.scheme)
            }
            // The screens end when their tabs leave the view tree: on sign-out or for another account. `onDisappear` is not
            // that moment, it also fires while a full-screen UIKit presentation, such as an open conversation, covers the shell.
            .background(Removal { screens.teardown() }.allowsHitTesting(false).accessibilityHidden(true))
            .alert(screens.pending ?? "", isPresented: Binding(get: { screens.pending != nil }, set: { if !$0 { screens.pending = nil } })) { Button(Strings.Common.ok, role: .cancel) {} }
            .fullScreenCover(isPresented: Binding(get: { screens.friendsOpen }, set: { screens.friendsOpen = $0 })) {
                AppFriends(personal: screens.personal, account: user.id, preview: preview, dark: scheme == .dark, close: { screens.friendsOpen = false },
                           openChat: { then in screens.openChatFirst(then) { screens.friendsOpen = false } })
            }
            // Over the tabs when nothing else covers them; it closes itself once a name is saved or «Позже» is tapped.
            // A Dev check that opens a page of «Файлы» (`--files=`, FilesCheck) goes straight there.
            .fullScreenCover(isPresented: Binding(get: { usernamePromptShown(screens) },
                                                  set: { _ in })) {
                AppUsernamePromptView(model: screens.usernamePrompt).preferredColorScheme(session.scheme)
            }
            // «Подтвердите этот iPhone» (UI/Keys/KeysConfirmStep.swift): after the username step, when nothing else covers the tabs.
            .fullScreenCover(isPresented: Binding(get: { keysStepShown(screens) }, set: { _ in })) {
                KeysConfirmStep(keys: screens.keys) { screens.keysLater = true }.preferredColorScheme(session.scheme)
            }
            // «Новый вход»: a new device of the account waits (the chat's `key_link`); its QR is scanned here or it is denied.
            .sheet(isPresented: newSignInShown(screens)) { newSignIn(screens) }
            // After the username step, when nothing else covers the tabs; shown once for each App Store version.
            .sheet(isPresented: Binding(get: { screens.updatePrompt.shown && !screens.usernamePrompt.shown && !screens.friendsOpen
                                                && screens.accountScreen.sheet == nil && !keysStepShown(screens) },
                                        set: { if !$0 { screens.updatePrompt.close() } })) {
                AppUpdatePromptView(model: screens.updatePrompt).preferredColorScheme(session.scheme)
            }
            // The mandatory update: over everything, with no way to close it (RequiredUpdate.swift).
            .fullScreenCover(isPresented: Binding(get: { screens.updatePrompt.required }, set: { _ in })) {
                RequiredUpdateView(model: screens.updatePrompt).preferredColorScheme(session.scheme)
            }
            // Built-in browser: compact pill when minimized, seamless full-screen ZStack overlay (no WKWebView teardown),
            // and 1x1 offscreen host to keep native iOS PiP and Watch audio alive while minimized.
            .overlay(alignment: .bottom) {
                BrowserMinimizedPill(runtime: BrowserRuntime.shared)
                    .padding(.bottom, 62)
                    .allowsHitTesting(browser.isMinimized)
                    .animation(.spring(response: 0.3, dampingFraction: 0.85), value: browser.isMinimized)
            }
            .overlay(alignment: .topLeading) {
                if browser.needsBackgroundWebHost { BrowserBackgroundHost(runtime: BrowserRuntime.shared) }
            }
                }
                .animation(.spring(response: 0.34, dampingFraction: 0.88), value: browser.isSplitMode)

                if browser.isPresented {
                    BrowserSheet(runtime: BrowserRuntime.shared)
                        .preferredColorScheme(session.scheme)
                        .environment(\.locale, AppLanguage.locale)
                        .transition(.move(edge: .bottom))
                        .zIndex(50)
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.90), value: browser.isPresented)
        }
            // «Подтвердить» in a protected chat: the step that was put off comes back.
            .onReceive(NotificationCenter.default.publisher(for: .zeytConfirmDevice).receive(on: DispatchQueue.main)) { _ in
                screens.keysLater = false
                // Not confirmed by the owner after the app was installed again, or no network then: asked once more.
                if case .failed = screens.keys.phase { screens.keys.retry() }
            }
            .onReceive(NotificationCenter.default.publisher(for: RequiredUpdate.required).receive(on: DispatchQueue.main)) { _ in screens.updatePrompt.requireUpdate() }
            .onReceive(NotificationCenter.default.publisher(for: RequiredUpdate.warned).receive(on: DispatchQueue.main)) { note in
                if let warning = note.userInfo?["warning"] as? RequiredUpdate.Warning { screens.updatePrompt.warn(warning) }
            }
    }
    /// «Новый вход»: a new device of the account waits (the chat's `key_link`), as a sheet from the bottom.
    private func newSignInShown(_ screens: AppScreens) -> Binding<Bool> {
        Binding(get: { screens.keys.waitingLink != nil && screens.accountScreen.sheet == nil && !keysStepShown(screens) },
                set: { if !$0 { screens.keys.dismissWaiting() } })
    }
    /// «Одобрить» shows 6 digits for a new device that types them, or opens the camera for one of an
    /// older build: either way its key reaches this phone past the server.
    private func newSignIn(_ screens: AppScreens) -> some View {
        NewSignInSheet(keys: screens.keys, approve: {
            if screens.keys.waitingCode, let id = screens.keys.waitingLink {
                screens.keys.approveSignIn(link: id)
                screens.accountScreen.open(.approveSignIn)
            } else {
                screens.keys.dismissWaiting(); screens.accountScreen.open(.approveScan)
            }
        }, deny: {
            if let id = screens.keys.waitingLink { screens.keys.deny(link: id); screens.accountScreen.open(.approveScan) }
        }).preferredColorScheme(session.scheme)
    }
    private func usernamePromptShown(_ screens: AppScreens) -> Bool {
        screens.usernamePrompt.shown && !screens.friendsOpen && FilesSetup.routeForCheck == nil
    }
    private func keysStepShown(_ screens: AppScreens) -> Bool {
        guard case .unconfirmed = screens.keys.phase else { return false }
        return !screens.keysLater && !screens.usernamePrompt.shown && !screens.friendsOpen
    }
    /// The chosen tab's icon plays once.
    private func playIcon(_ screens: AppScreens, _ tab: String) {
        switch tab {
        case "calls": screens.tabIcons.play(.calls)
        case "chat": screens.tabIcons.play(.chats)
        case "profile": screens.tabIcons.play(.profile)
        default: screens.tabIcons.stop()
        }
    }
    /// Only the tab on screen loads; the others keep what they have.
    /// `dark` is given when the scheme has just changed: inside `onChange` this view still holds the previous one.
    private func activate(_ screens: AppScreens, _ live: Bool, dark: Bool? = nil) {
        screens.personal.go = { id in
            switch id {
            case "schedule", "grades": PairxMiniApp.open(start: id)
            default: tab = id
            }
        }
        screens.openChat = { tab = "chat" }
        // Pairx is the mini app (AppPairx.swift): the `pairx://` links and the row open it where they should.
        AppLinks.shared.openSchedule = { PairxMiniApp.open(start: "schedule") }
        AppLinks.shared.openScanner = { PairxMiniApp.open(start: "scan") }
        PairxEntry.shared.install(account: user.id, demo: preview) { start in PairxMiniApp.open(start: start) }
        // A friend's QR code: the profile's friends page with its add sheet, the code typed in.
        AppLinks.shared.openFriend = { code in
            let profile = screens.personal.profile
            profile.addFriend = code
            tab = "profile"
            profile.path.removeAll()
            DispatchQueue.main.async { profile.path = ["friends"] }
        }
        screens.personal.setActive(tab: tab == "profile" ? "profile" : "", live: live, dark: dark ?? (scheme == .dark))
        if live { screens.personal.preload() }
        screens.calls.visible = live && tab == "calls"
    }
}
/// Calls `end` once SwiftUI has taken the view out of the tree for good. It belongs on a single view:
/// on a `Group` it is rebuilt, and so ends, whenever the group switches to another branch.
private struct Removal: UIViewRepresentable {
    let end: () -> Void
    final class Coordinator { var end: () -> Void = {} }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIView { context.coordinator.end = end; return UIView() }
    func updateUIView(_ view: UIView, context: Context) { context.coordinator.end = end }
    /// `end` runs on the next turn of the main loop, not inside the dismantling: SwiftUI is taking its graph apart then,
    /// and a screen's `@Published` change during it (the shell's `Holder` passes them on) is a simultaneous access the
    /// Swift runtime stops the app for. iOS tears every view down this way when the app is closed from the switcher,
    /// which TestFlight reported as a crash (1.0.0 (41), (42)); a process that is ending never runs `end`, nor needs to.
    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        let end = coordinator.end
        DispatchQueue.main.async { end() }
    }
}

/// No soft edge where the tabs' scrolling content runs under the tab bar: iOS 26 lays one by itself.
private struct NoBottomScrollEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.scrollEdgeEffectHidden(true, for: .bottom) } else { content }
    }
}

/// The stack over the tabs: the profile's pages by their names (`PersonalPresentation.path`), the chats and the
/// community pages pushed into its navigation controller (ChatRuntime.rootNav) by the chat's host.
private struct RootStack<Content: View>: View {
    @ObservedObject var profile: PersonalPresentation
    @ViewBuilder let content: () -> Content
    var body: some View {
        NavigationStack(path: $profile.path) {
            content().background(RootNavigationReader().frame(width: 0, height: 0).accessibilityHidden(true))
                // The profile's pages by name, each its own view of the profile (PersonalProfile.route), with the profile's
                // look: out of the tab, PersonalRoot does not set it for them.
                .navigationDestination(for: String.self) { route in
                    PersonalProfile(model: profile, bar: profile.bar, route: route)
                        .pairxTint().background(Color(uiColor: .appBackground))
                        .environment(\.colorScheme, profile.snapshot.dashboard.dark ? .dark : .light).environment(\.locale, AppLanguage.locale)
                }
        }
    }
}
/// Tells the chat's host the stack's navigation controller.
private struct RootNavigationReader: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Reader { Reader() }
    func updateUIViewController(_ controller: Reader, context: Context) {}
    final class Reader: UIViewController {
        override func didMove(toParent parent: UIViewController?) { super.didMove(toParent: parent); tell() }
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); tell() }
        private func tell() { if let nav = navigationController { ChatRuntime.shared.rootNav = nav } }
    }
}
