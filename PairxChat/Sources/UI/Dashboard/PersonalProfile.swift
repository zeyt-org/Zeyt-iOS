import SwiftUI

struct PersonalProfile: View {
    @ObservedObject var model: PersonalPresentation
    /// My avatar without a photo takes the colour I chose (AvatarColors).
    @ObservedObject private var colors = AvatarColors.shared
    @ObservedObject private var chatFolders = ChatFolderSettings.shared
    @ObservedObject private var browser = BrowserRuntime.shared.shell
    @State private var confirmLogout = false
    /// «Сохраните доступ к переписке», from the question about signing out.
    @State private var keepingAccess = false
    /// What signing out would do to the protected chats, looked up as the question is asked.
    @State private var signOutLoss = KeysStore.SignOutLoss.unknown
    @State private var copied = false
    @State private var naming = false
    /// QR, «Изменить» and the name in the bar: the bar is the stack's over the tabs, its buttons put there by the shell
    /// (ProfileToolbar), so what they open is shared with them.
    @ObservedObject var bar: ProfileBarState
    /// One of the profile's pages (settings, friends, files…) in the stack over the tabs (AppShell.RootStack declares
    /// them there: a destination declared inside a tab is not seen by the stack); nil for the profile itself.
    var route: String? = nil
    private var editing: Binding<Bool> { route == nil ? $bar.editing : .constant(false) }
    private var qr: Binding<Bool> { route == nil ? $bar.qr : .constant(false) }
    /// «Файлы» are off here: the row opens their first steps.
    @State private var filesSetup = false
    @State private var choosingDoubleTap = false
    @State private var doubleTap = DoubleTapReaction.emoji()
    /// The bar shows my name once the name has scrolled under it, as the contact card does. Only this flag is state, and
    /// it changes twice a scroll: the name's place as state rebuilt the whole profile each frame.
    /// «Приложения» opens out of its tile (iOS 18's zoom transition; a plain push before).
    @Namespace private var zoom
    /// The profile's stack: «Заметки» open over it, as a chat from a friend's page does (ChatHostController.openChat(in:)).
    @State private var navigation = PageNavigationBox()
    // Every page of the profile opens over the tab bar: settings and the person's things alike
    // (friends, stories, stickers, apps and the games). They are pages of the stack over the tabs
    // (AppShell.RootStack), so the tab bar goes and comes back with this page as the finger moves.
    private var titles: [String: String] { ["settings": Strings.Settings.title, "stories": Strings.Settings.myStories, "account": Strings.Settings.signInSecurity, "notifications": Strings.Settings.notifications, "appearance": Strings.Settings.appearance, "language": Strings.Settings.language, "behavior": Strings.Settings.behavior, "browser": Strings.Browser.title, "privacy": Strings.Settings.privacy, "passcode": Strings.Settings.passcode, "help": Strings.Settings.help, "apps": Strings.ChatList.sectionApps, "stickers": Strings.Composer.stickers, "storage": Strings.Settings.storage] }
    var body: some View {
        Group {
            if let route {
                page(route)
            } else {
                // The system's own bar, as the contact card of iOS 26 has it: its glass buttons and the soft edge
                // the content scrolls under; my name comes into it once the name has gone under it. Inline: a large title
                // grows the scroll view's inset on a pull and drops it after the bounce, so the page jumped when let go.
                PersonalScroll(model: model, topFade: false, pastName: { past in if past != !bar.overCover { bar.overCover = !past } }) {
                    overview
                }
                    .background(PageNavigationReader(box: navigation).frame(width: 0, height: 0))
            }
        }
        .onChange(of: model.path) { _ in if route == nil { model.routeChanged() } }
        .alert(Strings.Settings.logoutQuestion, isPresented: $confirmLogout) {
            Button(Strings.Common.cancel, role: .cancel) {}
            if signOutLoss == .lost { Button(Strings.Settings.logoutKeepAccess) { keepingAccess = true } }
            Button(Strings.Settings.logout, role: .destructive) { model.action("logout", true) }
        } message: {
            switch signOutLoss {
            case .nothing: Text(Strings.Settings.logoutNote)
            case .unknown: Text(Strings.Settings.logoutUnknown)
            case .lost: Text(Strings.Settings.logoutLost)
            }
        }
        .sheet(isPresented: $keepingAccess) {
            if let keys = AppKeys.shared.store { KeysKeepAccessSheet(keys: keys) { keepingAccess = false }.environment(\.colorScheme, scheme) }
        }
        .onChange(of: model.snapshot.visible) { visible in if !visible { confirmLogout = false; naming = false; bar.editing = false; bar.qr = false } }
        .sheet(isPresented: $naming) { model.usernamePage?().environment(\.colorScheme, scheme) }
        .sheet(isPresented: editing) { PersonalProfileEditor(model: model).environment(\.colorScheme, scheme) }
        .sheet(isPresented: qr) { ProfileQRSheet(model: model).environment(\.colorScheme, scheme) }
        .sheet(isPresented: $filesSetup) {
            if let keys = AppKeys.shared.store {
                FilesSetupSheet(model: files, keys: keys, close: { filesSetup = false }) { filesSetup = false; model.push("files") }
                    .environment(\.colorScheme, scheme)
            }
        }
        .onAppear { if route == nil, model.path.isEmpty, let route = FilesSetup.routeForCheck { model.push(route) } }
    }
    private var snapshot: PersonalSnapshot { model.snapshot }
    private var scheme: ColorScheme { snapshot.dashboard.dark ? .dark : .light }
    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var accent: Color { Color(uiColor: .pairxAccent) }
    private var surface: Color { Color(uiColor: .pairxSurface) }
    private var text: Color { Color(uiColor: .pairxText) }
    private func row(_ id: String, _ title: String, _ icon: String, value: String = "") -> some View {
        ProfileRow(icon: icon, tint: accent, title: title, value: value, plain: true) { model.push(id) }
    }
    /// The QR code (sharing is on its sheet) on the left; «Изменить» and the settings on the right, which iOS 26 puts in
    /// one glass capsule, as the contact card's «Править».
    private var files: FilesPresentation { FilesPresentation.shared(preview: snapshot.dashboard.preview) }
    private func openFiles() {
        // Removed on another device: the page says so first, its «Включить снова» turns them on.
        if files.store.isOn || FilesSetup.shared.removed { model.push("files") } else if !snapshot.dashboard.busy { filesSetup = true }
    }
    /// Built as the contact card of iOS 26 and as a person's page is: the photo, the name,
    /// my things as round glass actions, «Актуальное», the description and the day I joined. The settings are behind the
    /// gear. Nothing of study: it all lives in the study tab.
    private var overview: some View {
        Group {
            VStack(alignment: .leading, spacing: 0) {
                cover
                // Stories: «Актуальное» right under the card, once there is any.
                StoriesProfileStrip()
            }.profileBackdrop(margin: 20) { OwnProfileBackdrop(name: snapshot.dashboard.name, dark: snapshot.dashboard.dark) }
            ProfileInfoCard(details: snapshot.details, failed: snapshot.detailsFailed) { model.reloadDetails?() }
            ProfileJoinedNote(details: snapshot.details)
        }
    }
    /// «Настройки», behind the gear: only ways in, then signing out and the version.
    private var settingsPage: some View {
        VStack(alignment: .leading, spacing: 22) {
            settings
            logout
            HStack(spacing: 6) {
                AppBrand.mark.resizable().scaledToFit().frame(width: 24, height: 24).accessibilityHidden(true)
                if !snapshot.dashboard.version.isEmpty { Text("\(Brand.app) \(snapshot.dashboard.version)") } else { Text(Brand.app) }
            }.font(.footnote).foregroundStyle(muted).frame(maxWidth: .infinity)
        }
    }
    /// The person others know, as on a person's page: the photo, the name, what I am found by and my things.
    private var cover: some View {
        VStack(spacing: 6) {
            // A soft shadow keeps the initials' pale circle apart from the backdrop in the light theme.
            PersonalAvatarButton(model: model, size: 120, viewOnly: true)
                .shadow(color: .black.opacity(snapshot.dashboard.dark ? 0.25 : 0.1), radius: 14, y: 4)
                .frame(width: 128, height: 128)
                .modifier(StoryMenu(shown: StoryPresenter.kit?.offered == true) { storyMenu })
                .padding(.bottom, 8)
            Text(snapshot.dashboard.name).font(.largeTitle.bold()).foregroundStyle(text).multilineTextAlignment(.center)
                .lineLimit(2).minimumScaleFactor(0.6).padding(.horizontal, 8)
                .accessibilityAddTraits(.isHeader)
            details
            actions.padding(.top, 16)
        }.frame(maxWidth: .infinity).padding(.top, 8)
    }
    /// A long press on the photo: a new story and my stories, which had a tile of their own before.
    @ViewBuilder private var storyMenu: some View {
        Button { StoryPresenter.camera() } label: { Label(Strings.Story.add, systemImage: "plus.circle") }
        Button { model.push("stories") } label: { Label(Strings.Settings.myStories, systemImage: "rectangle.stack") }
    }
    /// «@name»: a tap copies it, as a contact card does with a number.
    @ViewBuilder private var details: some View {
        let rest = snapshot.dashboard.preview ? Strings.Settings.demoLower : ""
        if let username = snapshot.username {
            HStack(spacing: 0) {
                // In the same small glass capsule as «Задать имя пользователя»; a tap still copies it.
                Button { copy("@" + username) } label: {
                    Text(copied ? Strings.Invite.copied : "@" + username).font(.subheadline.weight(.medium)).contentTransition(.opacity)
                }.dashboardGlass().controlSize(.small).accessibilityHint(Strings.Settings.copiesUsername)
                if !rest.isEmpty { Text(" · " + rest).foregroundStyle(muted) }
            }.font(.subheadline).lineLimit(1).padding(.top, 2)
        } else {
            HStack(spacing: 0) {
                // The same editor as the editor's «Имя пользователя» row, not the friends screen: a small glass button,
                // so it reads as one and not as a line of text.
                Button { editUsername() } label: { Text(Strings.Settings.setUsername).font(.subheadline.weight(.medium)) }
                    .dashboardGlass().controlSize(.small)
                if !rest.isEmpty { Text(" · " + rest).foregroundStyle(muted) }
            }.font(.subheadline).lineLimit(1).padding(.top, 2)
        }
    }
    private func copy(_ value: String) {
        UIPasteboard.general.string = value
        if snapshot.dashboard.haptics { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        withAnimation { copied = true }
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); withAnimation { copied = false } }
    }
    /// «Заметки» over the profile, without a turn through the chat list; the chat tab's way when the stack is not known.
    private func openNotes() {
        guard ChatRuntime.shared.session != nil, let nav = navigation.nav, let open = ChatRuntime.shared.openChatIn else { model.action("saved"); return }
        open(nav) { ChatRuntime.shared.session?.store.openSaved() }
    }
    /// My things as the contact card's round actions: friends (the requests waiting as a badge), notes, files once the
    /// server has the storage, and apps.
    private var actions: some View {
        let incoming = snapshot.incoming ?? 0
        return ProfileActionRow {
            ProfileCircleAction(title: Strings.Settings.friends, badge: incoming) {
                if model.friendsPage != nil { model.push("friends") } else { model.action("friends") }
            } icon: { PairxGlyph.image("pairx.friends", size: 19) }
            ProfileCircleAction(title: Strings.ChatList.notes) { openNotes() } icon: {
                Image(uiImage: NotesGlyph.image(side: 40)).renderingMode(.template)
            }
            ProfileFilesAction(files: files) { openFiles() }
            ProfileCircleAction(title: Strings.ChatList.sectionApps) { model.push("apps") } icon: {
                PairxGlyph.image("pairx.apps", size: 18)
            }.zoomSource("apps", in: zoom)
        }
    }
    @ViewBuilder private var settings: some View {
        ProfileGroup(Strings.Settings.account) {
            row("account", Strings.Settings.signInSecurity, "lock.shield",
                value: snapshot.dashboard.preview ? Strings.Settings.demo : model.accountSummary ?? Strings.Settings.signedIn)
            ProfileDivider()
            row("privacy", Strings.Settings.privacy, "hand.raised")
        }
        // Only ways in, each setting on its page: a new one goes to its page and this list stays short.
        ProfileGroup(Strings.Settings.app) {
            row("notifications", Strings.Settings.notifications, "bell")
            ProfileDivider()
            row("appearance", Strings.Settings.appearance, "circle.lefthalf.filled", value: Self.themes.first { $0.id == snapshot.dashboard.theme }?.title ?? "")
            ProfileDivider()
            row("behavior", Strings.Settings.behavior, "hand.tap")
            ProfileDivider()
            row("browser", Strings.Browser.title, "pairx.browser", value: BrowserSettingsPage.settingsRowValue)
            ProfileDivider()
            // What the app keeps on the phone, its limit and clearing.
            StorageProfileRow { model.push("storage") }
            // The chat list's folders.
            if chatFolders.available {
                ProfileDivider()
                ProfileRow(icon: "folder", tint: accent, title: Strings.Folders.title, value: chatFolders.count > 0 ? "\(chatFolders.count)" : "", plain: true) {
                    chatFolders.open()
                }
            }
            // Sticker sets people make: the person's own and their panel's.
            if StickerSheets.library?.available == true {
                ProfileDivider()
                row("stickers", Strings.Composer.stickers, "pairx.stickers")
            }
        }
        ProfileGroup {
            row("language", Strings.Settings.language, "globe", value: AppLanguage.name(AppLanguage.code, in: AppLanguage.code))
            ProfileDivider()
            row("help", Strings.Settings.help, "questionmark.circle")
        }
    }
    private func editUsername() {
        if model.usernamePage == nil { model.action("friends", as: "overview") } else if !snapshot.dashboard.busy { naming = true }
    }
    /// The last group of «Настройки», red as in the system Settings.
    private var logout: some View {
        ProfileGroup {
            ProfileRow(icon: "rectangle.portrait.and.arrow.right", tint: .red, title: model.snapshot.logoutBusy ? Strings.Settings.signingOut : Strings.Settings.signOut,
                       chevron: false, destructive: true, plain: true) { signOutLoss = AppSession.shared.signOutLoss; confirmLogout = true }
        }.disabled(model.snapshot.logoutBusy || model.snapshot.dashboard.busy)
    }
    /// A page of the profile's stack.
    @ViewBuilder private func page(_ route: String) -> some View {
        if route.hasPrefix("files") {
            FilesPage(model: files, route: route, push: { model.push($0) }, bottom: 110 + model.snapshot.bottom)
                .navigationTitle(FilesPage.title(route)).navigationBarTitleDisplayMode(.inline)
        } else if route == "friends", let page = model.friendsPage {
            page()
        } else if route == "stickers", let library = StickerSheets.library {
            // «Стикеры» is a list of its own: its sets are dragged and swiped.
            StickersSettingsPage(library: library, bottom: 110 + model.snapshot.bottom).navigationTitle(Strings.Composer.stickers).navigationBarTitleDisplayMode(.inline)
        } else if route == "storage" {
            // «Хранилище» is the system's own list, as «Стикеры».
            StoragePage(bottom: 110 + model.snapshot.bottom, openAutoload: { model.path.append(AutoloadModel.route($0)) })
                .navigationTitle(Strings.Settings.storage).navigationBarTitleDisplayMode(.inline)
        } else if let network = AutoloadModel.network(route) {
            AutoloadPage(network: network, bottom: 110 + model.snapshot.bottom).navigationTitle(AutoloadModel.title(network)).navigationBarTitleDisplayMode(.inline)
        } else {
            PersonalScroll(model: model) { destination(route) }
                .zoomDestination(route == "apps" ? "apps" : nil, in: zoom)
                .id(route).navigationTitle(titles[route] ?? Strings.Tabs.profile).navigationBarTitleDisplayMode(.inline)
                .navigationBarBackButtonHidden(model.snapshot.dashboard.busy)
        }
    }
    @ViewBuilder private func destination(_ route: String) -> some View {
        switch route {
        case "notifications", "help": DashboardRoot(model: model.dashboard(route))
        case "appearance": appearance
        case "language": LanguagePage()
        case "behavior": behavior
        case "browser": BrowserSettingsPage()
        case "settings": settingsPage
        case "account": model.accountPage?()
        case "stories": StoriesProfileGroup()
        case "privacy": PersonalPrivacySettings(model: model)
        case "passcode": PasscodeSettings()
        case "apps": AppsListView()
        default: EmptyView()
        }
    }
    private static var themes: [(id: String, title: String, icon: String)] { [("system", Strings.Settings.themeSystem, "circle.lefthalf.filled"), ("light", Strings.Settings.themeLight, "sun.max"), ("dark", Strings.Settings.themeDark, "moon")] }
    /// «Оформление»: how the app looks — its theme and its tabs.
    private var appearance: some View {
        VStack(alignment: .leading, spacing: 22) {
            ProfileGroup(Strings.Settings.theme) {
                ForEach(Array(Self.themes.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { ProfileDivider() }
                    ProfileRow(icon: item.icon, tint: accent, title: item.title, chevron: false, selected: snapshot.dashboard.theme == item.id, plain: true) {
                        model.action("theme", item.id, as: "appearance")
                    }
                }
            }
        }
    }
    /// «Поведение»: how the app answers — touch feedback now; sounds, media downloads and the like go here later.
    private var behavior: some View {
        VStack(alignment: .leading, spacing: 22) {
            ProfileGroup(footer: Strings.Settings.hapticsNote) {
                ProfileCell {
                    Image(systemName: "hand.tap").font(.system(size: 19)).foregroundStyle(accent)
                        .profileIconEffect("hand.tap", value: snapshot.dashboard.haptics).frame(width: 30).padding(.trailing, 2).accessibilityHidden(true)
                    Toggle(Strings.Settings.haptics, isOn: Binding(get: { snapshot.dashboard.haptics }, set: { model.action("haptics", $0, as: "appearance") }))
                }
            }
            // The reaction a double tap puts, ❤️ until chosen: picked from every emoji.
            ProfileGroup(footer: Strings.Settings.doubleTapReactionNote) {
                ProfileRow(icon: "face.smiling", tint: accent, title: Strings.Settings.doubleTapReaction, value: doubleTap, plain: true) { choosingDoubleTap = true }
            }
        }
        .sheet(isPresented: $choosingDoubleTap) {
            EmojiReactionPicker(mine: [doubleTap], title: Strings.Settings.doubleTapReaction, close: { choosingDoubleTap = false }) { emoji in
                DoubleTapReaction.set(emoji)
                doubleTap = emoji
                choosingDoubleTap = false
            }.environment(\.colorScheme, scheme)
        }
    }
}
private struct PersonalPrivacySettings: View {
    @ObservedObject var model: PersonalPresentation
    @State private var confirmDelete = false
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            // «Код-пароль» (AppLock.swift).
            ProfileGroup(Strings.Settings.protection) {
                ProfileRow(icon: "lock", tint: Color(uiColor: .pairxAccent), title: Strings.Settings.passcode, value: AppLock.shared.enabled ? Strings.Settings.on : Strings.Settings.off, plain: true) { model.push("passcode") }
            }
            PresenceVisibilitySetting(preview: model.snapshot.dashboard.preview)
            NameVisibilitySetting(preview: model.snapshot.dashboard.preview)
            GroupPrivacySetting(preview: model.snapshot.dashboard.preview)
            MessagePrivacySetting(preview: model.snapshot.dashboard.preview)
            CallPrivacySetting(preview: model.snapshot.dashboard.preview)
            ProtectedChatsSetting(preview: model.snapshot.dashboard.preview)
            // What is kept and where, under the group that exports and deletes it.
            ProfileGroup(Strings.Settings.yourData, footer: Strings.Settings.yourDataNote) {
                ProfileRow(icon: "square.and.arrow.up", tint: Color(uiColor: .pairxAccent), title: Strings.Settings.export, chevron: false, plain: true) { model.action("export") }
                ProfileDivider()
                ProfileRow(icon: "trash", tint: .red, title: Strings.Settings.deleteAccount, chevron: false, destructive: true, plain: true) { confirmDelete = true }
            }
            if model.snapshot.dashboard.busy { ProgressView(Strings.Settings.working).frame(maxWidth: .infinity) }
        }.disabled(model.snapshot.dashboard.busy)
            .alert(Strings.Settings.deleteAccountQuestion, isPresented: $confirmDelete) {
                Button(Strings.Common.cancel, role: .cancel) {}
                Button(Strings.Settings.deleteForever, role: .destructive) { model.action("delete", "DELETE_MOBILE_ACCOUNT") }
            } message: {
                Text(Strings.Settings.deleteNote + Strings.Settings.deleteNoteFinal)
            }
            .onChange(of: model.snapshot.visible) { visible in if !visible { confirmDelete = false } }
    }
}

/// «Защищённые чаты»: the cards of links, which this device fetches itself through
/// the relay, and the history it reads in for the search. Shown once this device reads protected chats.
private struct ProtectedChatsSetting: View {
    let preview: Bool
    @State private var cards = true
    @State private var loads = true
    @State private var progress = SealedBackfillProgress(done: 0, total: 0, paused: false, running: false)
    private var store: ChatStore? { preview ? nil : ChatRuntime.shared.session?.store }
    private var shown: Bool { preview || store?.sealedReady == true }
    private let tick = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if shown {
                if preview || store?.sealedLinkCardsAvailable == true {
                    ProfileGroup(Strings.Settings.protectedChats, footer: Strings.Settings.linkCardsNote) {
                        ProfileCell {
                            Toggle(Strings.Settings.linkCards, isOn: Binding(get: { cards }, set: { value in
                                cards = value
                                store?.setSealedLinkCards(value)
                            }))
                        }
                    }
                }
                ProfileGroup(preview || store?.sealedLinkCardsAvailable == true ? "" : Strings.Settings.protectedChats, footer: Strings.Settings.protectedSearchNote) {
                    ProfileCell {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(Strings.Settings.protectedSearch).font(.body).foregroundStyle(Color(uiColor: .pairxText))
                            Text(status).font(.footnote).foregroundStyle(Color(uiColor: .pairxMuted))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                    ProfileDivider()
                    ProfileCell {
                        Toggle(Strings.Settings.protectedSearchLoad, isOn: Binding(get: { loads }, set: { value in
                            loads = value
                            store?.setSealedBackfillPaused(!value)
                            read()
                        }))
                    }
                }
            }
        }
        .onAppear(perform: read)
        .onReceive(tick) { _ in read() }
    }

    private var status: String {
        if progress.total == 0 { return Strings.Settings.protectedSearchNone }
        if progress.done >= progress.total { return Strings.Settings.protectedSearchDone }
        return Strings.Settings.protectedSearchProgress(progress.done, progress.total)
    }

    private func read() {
        // The demonstration holds no keys: it shows the group as it stands part of the way through.
        guard let store else { progress = SealedBackfillProgress(done: 3, total: 5, paused: !loads, running: loads); return }
        cards = store.sealedLinkCardsEnabled
        loads = !store.sealedBackfillPaused
        let now = store.sealedBackfill
        if now != progress { progress = now }
    }
}

/// Whether chat users who are not friends see the name or only the username. Like the «в сети» switch below,
/// it belongs to the chat session and is shown only while the chat is connected.
private struct NameVisibilitySetting: View {
    let preview: Bool
    @State private var hidden: Bool?
    // Read when the screen is built: with nothing to show the group never appears, so `onAppear` would not run.
    init(preview: Bool) {
        self.preview = preview
        _hidden = State(initialValue: preview ? false : ChatRuntime.shared.session.flatMap { $0.store.connected ? $0.store.nameHidden : nil })
    }

    var body: some View {
        Group {
            if let hidden {
                ProfileGroup(footer: Strings.Settings.hideNameNote) {
                    ProfileCell {
                        Toggle(Strings.Settings.hideName, isOn: Binding(get: { hidden }, set: { value in
                            self.hidden = value
                            if !preview { ChatRuntime.shared.session?.store.setNameHidden(value) }
                        }))
                    }
                }
            }
        }
    }
}

/// The messenger's «в сети» switch. It belongs to the chat session, so it can be changed only while the chat is connected.
private struct PresenceVisibilitySetting: View {
    let preview: Bool
    @State private var visible: Bool?
    @State private var showsApp = AppsRuntime.shared.showsActivity

    var body: some View {
        Group {
            if let visible {
                ProfileGroup(Strings.Settings.messenger, footer: Strings.Settings.lastSeenNote) {
                    ProfileCell {
                        Toggle(Strings.Settings.showLastSeen, isOn: Binding(get: { visible }, set: { value in
                            self.visible = value
                            if !preview { ChatRuntime.shared.session?.store.setPresenceVisible(value) }
                        }))
                    }
                }
                // «В приложении «…»»: kept on this device; the server learns nothing while it is off.
                if visible, preview || ChatRuntime.shared.session?.store.client.supports("app_activity") == true {
                    ProfileGroup(footer: Strings.Settings.showAppNote) {
                        ProfileCell {
                            Toggle(Strings.Settings.showApp, isOn: Binding(get: { showsApp }, set: { value in
                                showsApp = value
                                AppsRuntime.shared.showsActivity = value
                            }))
                        }
                    }
                }
            } else {
                ProfileGroup(Strings.Settings.messenger, footer: Strings.Settings.connectFirst) {
                    ProfileCell { Text(Strings.Settings.lastSeen); Spacer(); Text(Strings.Settings.unavailable).foregroundStyle(Color(uiColor: .pairxMuted)) }
                }
            }
        }
            .onAppear { visible = preview ? true : ChatRuntime.shared.session.flatMap { $0.store.connected ? $0.store.presenceVisible : nil } }
    }
}

/// The photo's long-press menu, only where stories are offered: an empty menu would still lift the photo.
private struct StoryMenu<Menu: View>: ViewModifier {
    let shown: Bool
    @ViewBuilder let menu: () -> Menu
    func body(content: Content) -> some View {
        if shown { content.contextMenu { menu() } } else { content }
    }
}
/// A tile gives a little under the finger, as the system's cards do.
struct ProfileTilePress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.97 : 1).opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

/// «Изменить»: everything others see of me in one sheet, as the system's contact card and Apple ID edit it — the photo,
/// the name, the description, the username and the code for friends; «Готово» saves the name and the description.
struct PersonalProfileEditor: View {
    @ObservedObject var model: PersonalPresentation
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saving = false
    @State private var failure = ""
    @State private var copied = false
    @State private var naming = false
    @FocusState private var focused: Bool
    /// My description (`account/profile`): editable once it has been read, so a failed read never saves an empty one.
    @State private var about = ""
    @State private var aboutLoaded = false
    private var aboutTrimmed: String { about.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var aboutChanged: Bool { aboutLoaded && model.saveDescription != nil && aboutTrimmed != snapshot.details?.description }
    private var snapshot: PersonalSnapshot { model.snapshot }
    private var accent: Color { Color(uiColor: .pairxAccent) }
    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var trimmed: String { name.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    private var changed: Bool { model.rename != nil && trimmed != snapshot.dashboard.name }
    /// My chat id, whose colour this is; nil before the chat has connected.
    private var me: Int? { ChatRuntime.shared.session.flatMap { Int($0.store.selfID) } }
    /// The colour picked here (nil: counted from the id), sent with «Готово».
    @State private var color: Int?
    @State private var colorLoaded = false
    private var colorChanged: Bool { colorLoaded && me.flatMap { AvatarColors.shared.index($0) } != color }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    PersonalAvatarButton(model: model, size: 112, caption: Strings.Space.changePhoto).frame(maxWidth: .infinity).padding(.top, 8)
                    VStack(alignment: .leading, spacing: 8) {
                        ProfileGroup(footer: failure.isEmpty ? Strings.Settings.nameNote : "") {
                            ProfileCell {
                                if model.rename != nil {
                                    TextField(Strings.Auth.namePlaceholder, text: $name).textContentType(.name).submitLabel(.done).focused($focused)
                                        .onSubmit(save).disabled(saving)
                                } else {
                                    Text(snapshot.dashboard.name)
                                    Spacer()
                                }
                            }
                        }
                        if !failure.isEmpty { Text(failure).font(.footnote).foregroundStyle(.red).padding(.horizontal, 16).accessibilityAddTraits(.updatesFrequently) }
                    }
                    if aboutLoaded && model.saveDescription != nil {
                        ProfileGroup(footer: Strings.Profile.descriptionNote) {
                            ProfileCell {
                                TextField(Strings.Profile.bio, text: $about, axis: .vertical).lineLimit(2...6)
                                    .textInputAutocapitalization(.sentences).disabled(saving).accessibilityLabel(Strings.Profile.bio)
                            }
                        }
                    }
                    if let me { colors(me) }
                    ProfileGroup(footer: Strings.Settings.shareNote) {
                        ProfileRow(icon: "at", tint: accent, title: Strings.Settings.username, value: snapshot.username.map { "@" + $0 } ?? Strings.Settings.set, plain: true) { editUsername() }
                        if let code = snapshot.friendCode {
                            ProfileDivider()
                            ProfileRow(icon: "number", tint: accent, title: Strings.Settings.friendCode, value: copied ? Strings.Invite.copied : code, chevron: false, plain: true) {
                                UIPasteboard.general.string = code
                                copied = true
                                Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
                            }.accessibilityHint(Strings.Settings.copiesCode)
                        }
                    }
                }.padding(.horizontal, 20).padding(.bottom, 32)
            }.scrollDismissesKeyboard(.interactively)
                .background(Color(uiColor: .appBackground).ignoresSafeArea())
                .navigationTitle(Strings.Tabs.profile).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() }.disabled(saving) }
                    ToolbarItem(placement: .confirmationAction) {
                        if saving { ProgressView() } else {
                            Button(Strings.Common.done) { save() }.fontWeight(.semibold).disabled(changed && trimmed.isEmpty)
                        }
                    }
                }
        }
        .tint(accent)
        .environment(\.locale, AppLanguage.locale)
        // A changed name is not dropped by a swipe down: «Отмена» says so.
        .interactiveDismissDisabled(changed || colorChanged || aboutChanged || saving)
        .onAppear {
            name = snapshot.dashboard.name
            if !colorLoaded { color = me.flatMap { AvatarColors.shared.index($0) }; colorLoaded = true }
            loadAbout()
        }
        .onChange(of: snapshot.details) { _ in loadAbout() }
        .onChange(of: snapshot.visible) { visible in if !visible { naming = false; dismiss() } }
        .sheet(isPresented: $naming) { model.usernamePage?().environment(\.colorScheme, snapshot.dashboard.dark ? .dark : .light) }
    }
    private func editUsername() {
        guard model.usernamePage != nil else { dismiss(); model.action("friends", as: "overview"); return }
        if !snapshot.dashboard.busy { naming = true }
    }
    /// The description comes in once, when it has been read; what is typed after that is not overwritten.
    private func loadAbout() {
        guard !aboutLoaded, let details = snapshot.details else { return }
        about = details.description; aboutLoaded = true
    }
    private func save() {
        guard changed || colorChanged || aboutChanged else { dismiss(); return }
        if changed && trimmed.isEmpty { failure = Strings.Settings.enterName; return }
        let newAbout = aboutTrimmed, savingAbout = aboutChanged
        if savingAbout && !ProfileDetails.fits(newAbout) { withAnimation { failure = Strings.Profile.descriptionTooLong(ProfileDetails.maxDescriptionLength) }; return }
        let newName = changed ? trimmed : nil, savingColor = colorChanged
        focused = false; failure = ""; saving = true
        Task { @MainActor in
            // Each is a change of its own on the server: together they take the time of one. What was saved is no longer
            // changed, so «Готово» after a failure sends only the rest.
            async let named = saveName(newName)
            async let described = saveAbout(savingAbout ? newAbout : nil)
            async let coloured = saveColor(savingColor)
            let problems = await [named, described, coloured].compactMap { $0 }
            saving = false
            if problems.isEmpty { dismiss() } else { withAnimation { failure = problems.joined(separator: "\n") } }
        }
    }
    /// Each says what was not saved, nil when it was (or there was nothing to save).
    @MainActor private func saveName(_ value: String?) async -> String? {
        guard let value, let rename = model.rename, let problem = await rename(value) else { return nil }
        return Strings.Auth.namePlaceholder + ": " + problem
    }
    @MainActor private func saveAbout(_ value: String?) async -> String? {
        guard let value, let saveDescription = model.saveDescription else { return nil }
        if let problem = await saveDescription(value) { return Strings.Space.description + ": " + problem }
        about = snapshot.details?.description ?? value
        return nil
    }
    @MainActor private func saveColor(_ changed: Bool) async -> String? {
        guard changed, !(await AvatarColors.shared.setMine(color)) else { return nil }
        return Strings.Settings.colorFailed
    }
    private static var colorNames: [String] { [Strings.Color.red, Strings.Color.orange, Strings.Color.purple, Strings.Color.green, Strings.Color.teal, Strings.Color.sky, Strings.Color.pink] }
    /// The seven colours of avatars, and «Авто», the one counted from my id: the cover and my avatar without a photo
    /// take it, and others see it too (`profile_color`).
    private func colors(_ me: Int) -> some View {
        ProfileGroup(Strings.Settings.profileColor, footer: Strings.Settings.profileColorNote) {
            HStack(spacing: 0) {
                swatch(nil, UIAvatarView.countedIndex(forSeed: me))
                ForEach(0..<UIAvatarView.paletteCount, id: \.self) { swatch($0, $0) }
            }.padding(.horizontal, 8).padding(.vertical, 12)
        }
    }
    private func swatch(_ value: Int?, _ shown: Int) -> some View {
        let pair = UIAvatarView.paletteGradient(index: shown)
        let picked = color == value
        return Button {
            if snapshot.dashboard.haptics { UISelectionFeedbackGenerator().selectionChanged() }
            withAnimation(.easeOut(duration: 0.15)) { color = value }
        } label: {
            Circle().fill(LinearGradient(colors: [Color(uiColor: pair.top), Color(uiColor: pair.bottom)], startPoint: .top, endPoint: .bottom))
                .frame(width: 30, height: 30)
                .overlay { if value == nil { Image(systemName: "wand.and.stars").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white) } }
                .padding(3)
                .overlay { Circle().strokeBorder(picked ? Color(uiColor: pair.bottom) : .clear, lineWidth: 2) }
                .frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(saving)
            .accessibilityLabel(value.map { Self.colorNames[min($0, Self.colorNames.count - 1)] } ?? Strings.Settings.automatic)
            .accessibilityAddTraits(picked ? .isSelected : [])
    }

}

private extension View {
    /// Where a zoom transition opens from (iOS 18); nothing for a nil id or before iOS 18.
    @ViewBuilder func zoomSource(_ id: String?, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *), let id { matchedTransitionSource(id: id, in: namespace) } else { self }
    }
    /// The page that opens out of `zoomSource` with the same id (iOS 18); a plain push otherwise.
    @ViewBuilder func zoomDestination(_ id: String?, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *), let id { navigationTransition(.zoom(sourceID: id, in: namespace)) } else { self }
    }
}

/// «Язык»: the phone's language or one of the app's, each named in itself and in the language spoken now. A choice draws the app anew in it at once and comes back here (AppLanguage, AppRoot).
private struct LanguagePage: View {
    @State private var chosen = AppLanguage.chosen
    private var accent: Color { Color(uiColor: .pairxAccent) }
    var body: some View {
        ProfileGroup(footer: Strings.Settings.languageNote) {
            option(nil, title: Strings.Settings.languageSystem, detail: AppLanguage.name(AppLanguage.system, in: AppLanguage.code))
            ForEach(AppLanguage.available, id: \.self) { code in
                ProfileDivider(inset: 16)
                option(code, title: AppLanguage.name(code, in: code), detail: AppLanguage.name(code, in: AppLanguage.code))
            }
        }
    }
    private func option(_ code: String?, title: String, detail: String) -> some View {
        let selected = chosen == code
        return Button {
            guard !selected else { return }
            chosen = code
            AppLanguage.choose(code)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color(uiColor: .pairxText))
                    if detail != title { Text(detail).font(.subheadline).foregroundStyle(Color(uiColor: .pairxMuted)) }
                }
                Spacer(minLength: 8)
                if selected { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(accent) }
            }
            .padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 52).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// What the profile's bar opens and shows: shared by the page and its buttons (ProfileToolbar).
@MainActor final class ProfileBarState: ObservableObject {
    @Published var qr = false
    @Published var editing = false
    /// My name is still on screen, under the cover: the bar's title stays empty.
    @Published var overCover = true
}

/// The profile's buttons, as the contact card of iOS 26 has them: QR on the left, «Изменить» and the gear on the right, my
/// name in the middle once it has scrolled under the bar. Items of the stack's first screen while the profile is chosen
/// (AppShell), set as UIKit's own so the system moves them with a swipe back, as CommunityBar does for a community.
struct ProfileBarHook: UIViewControllerRepresentable {
    @ObservedObject var model: PersonalPresentation
    @ObservedObject var bar: ProfileBarState
    let active: Bool
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        let model = model, bar = bar
        controller.state = .init(active: active, name: model.snapshot.dashboard.name, nameShown: !bar.overCover,
                                 qr: { bar.qr = true },
                                 edit: { if !model.snapshot.dashboard.busy { bar.editing = true } },
                                 settings: { model.push("settings") })
    }

    @MainActor final class Controller: UIViewController {
        struct State {
            var active: Bool
            var name: String
            var nameShown: Bool
            var qr: () -> Void
            var edit: () -> Void
            var settings: () -> Void
        }
        var state: State? { didSet { apply() } }
        private let titleLabel: UILabel = {
            let label = UILabel()
            label.font = .preferredFont(forTextStyle: .headline)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = .pairxText
            label.textAlignment = .center
            label.lineBreakMode = .byTruncatingTail
            label.alpha = 0
            return label
        }()
        /// The bar sizes and places a title view by its frame, and sets its own alpha: the name sits in a holder of a fixed
        /// width, centred, and fades inside it.
        private lazy var titleHolder: UIView = {
            let holder = UIView(frame: CGRect(x: 0, y: 0, width: 180, height: 44))
            titleLabel.frame = holder.bounds
            titleLabel.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            holder.addSubview(titleLabel)
            return holder
        }()
        private lazy var qrItem: UIBarButtonItem = {
            let item = UIBarButtonItem(image: UIImage(systemName: "qrcode"), primaryAction: UIAction { [weak self] _ in self?.state?.qr() })
            item.accessibilityLabel = Strings.Settings.profileQr
            return item
        }()
        private lazy var editItem: UIBarButtonItem = {
            let item = UIBarButtonItem(title: Strings.Common.change, primaryAction: UIAction { [weak self] _ in self?.state?.edit() })
            // One capsule with the gear, as the contact card has «Изменить» beside its other button.
            if #available(iOS 26.0, *) { item.sharesBackground = true }
            return item
        }()
        private lazy var gearItem: UIBarButtonItem = {
            let item = UIBarButtonItem(image: UIImage(systemName: "gearshape"), primaryAction: UIAction { [weak self] _ in self?.state?.settings() })
            item.accessibilityLabel = Strings.Settings.title
            if #available(iOS 26.0, *) { item.sharesBackground = true }
            return item
        }()
        override func didMove(toParent parent: UIViewController?) { super.didMove(toParent: parent); apply() }
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); apply() }
        /// The first screen of the stack over the tabs: the tabs themselves.
        private var root: UIViewController? { navigationController?.viewControllers.first }
        private func apply() {
            guard let state, let item = root?.navigationItem else { return }
            if state.active {
                if item.leftBarButtonItems?.first !== qrItem { item.leftBarButtonItems = [qrItem] }
                // One group: the bar draws it as one capsule, as SwiftUI's ToolbarItemGroup did.
                if item.trailingItemGroups.first?.barButtonItems.first !== editItem {
                    item.trailingItemGroups = [UIBarButtonItemGroup(barButtonItems: [editItem, gearItem], representativeItem: nil)]
                }
                if titleLabel.text != state.name { titleLabel.text = state.name }
                if item.titleView !== titleHolder { item.titleView = titleHolder }
                let alpha: CGFloat = state.nameShown ? 1 : 0
                if titleLabel.alpha != alpha { UIView.animate(withDuration: 0.2) { self.titleLabel.alpha = alpha } }
                item.backButtonDisplayMode = .minimal
            } else {
                if item.leftBarButtonItems?.first === qrItem { item.leftBarButtonItems = nil }
                if item.trailingItemGroups.first?.barButtonItems.first === editItem { item.trailingItemGroups = [] }
                if item.titleView === titleHolder { item.titleView = nil }
            }
        }
    }
}

/// «Файлы» among the profile's round buttons, once the server has the storage or it is on. It watches the store itself:
/// the chat's `ready` that offers the storage may come after the profile was drawn, and nothing else of the profile changes
/// then — the button would stay missing.
private struct ProfileFilesAction: View {
    @ObservedObject var files: FilesPresentation
    let open: () -> Void

    var body: some View {
        if files.store.offered || files.store.isOn {
            ProfileCircleAction(title: Strings.Files.title, badge: files.store.attention) { open() } icon: {
                Image(systemName: "folder").font(.system(size: 21))
            }.onAppear { files.peek() }
        }
    }
}
