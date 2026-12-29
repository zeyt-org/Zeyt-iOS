import SwiftUI

/// One-way contacts list: online first, then alphabetical; add by @username, code or QR; edit personal names and notes.
struct FriendsRoot: View {
    @ObservedObject var model: FriendsPresentation
    /// A page pushed in the profile's stack: the system back button instead of «Закрыть», and no stack of its own.
    var embedded = false
    @State private var query = ""
    @State private var adding = false
    @State private var removing: FriendsFriend?
    @State private var editingNote: FriendsFriend?
    /// Who of them is on, as the chats know it.
    @StateObject private var presence = FriendsPresenceWatch()
    /// The stack this page is in: «Написать» pushes the chat into it, as from a contact's page.
    @State private var navigation = PageNavigationBox()
    private var store: FriendsStore { model.store }
    private var friends: [FriendsFriend] { store.document?.friends ?? [] }
    /// Who is on first; then by name.
    private var visible: [FriendsFriend] {
        let found = FriendsSearch.apply(friends, query)
        let online = Set(found.filter { presence.online($0.id) }.map(\.id))
        return found.sorted { a, b in
            let (ao, bo) = (online.contains(a.id), online.contains(b.id))
            if ao != bo { return ao }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }
    /// While a name is typed only the matching contacts stay on the screen.
    private var searching: Bool { !friends.isEmpty && !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var body: some View {
        Group { if embedded { page } else { NavigationStack { page } } }
            .foregroundStyle(Color.friendsText).pairxTint()
            .environment(\.colorScheme, model.dark ? .dark : .light)
    }
    /// The system's grouped list: sections, swipe actions and search, rows of the chat list's height.
    private var page: some View {
        List {
            if let error = store.error {
                Section { FriendsErrorView(message: error) { store.load() } }.listRowBackground(Color.clear).listRowInsets(EdgeInsets())
            }
            if store.loading && store.document == nil {
                Section { ProgressView(Strings.Friends.loading).frame(maxWidth: .infinity).padding(24) }.listRowBackground(Color.clear)
            }
            if store.document != nil {
                people
            }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .background(PageNavigationReader(box: navigation).frame(width: 0, height: 0))
            .refreshable { store.load(); while store.loading && !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) } }
            .modifier(FriendsSearchable(enabled: !friends.isEmpty, query: $query))
            .safeAreaInset(edge: .bottom, spacing: 0) { message }
            .background(Color.friendsBackground.ignoresSafeArea())
            .navigationTitle(Strings.Contacts.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .sheet(isPresented: $adding) { FriendsAddSheet(model: model).environment(\.colorScheme, model.dark ? .dark : .light) }
            .sheet(item: $editingNote) { contact in
                let savedNote = store.note(for: contact.id)
                ContactNoteEditorSheet(
                    account: contact.id,
                    publicName: contact.publicName,
                    initialCustomName: savedNote?.customName ?? contact.customName ?? "",
                    initialNote: savedNote?.note ?? contact.note ?? "",
                    save: { customName, note in
                        if let run = ChatRuntime.shared.friendAction {
                            try await run(model.account, .note(account: contact.id, customName: customName, note: note))
                            store.load()
                        } else {
                            store.saveNote(account: contact.id, customName: customName, note: note)
                        }
                    }
                ).environment(\.colorScheme, model.dark ? .dark : .light)
            }
            // A contact's QR link: the add sheet opens once the page has finished sliding in.
            .task {
                guard model.pendingAdd != nil else { return }
                try? await Task.sleep(nanoseconds: 450_000_000)
                adding = true
            }
            // The profile has the system's bar and back button here too; it and the edge swipe close it.
            .navigationDestination(isPresented: Binding(get: { store.selected != nil },
                                                        set: { if !$0 { store.close() } })) {
                if let person = store.selected {
                    FriendsProfileScreen(model: model, id: person.id, name: person.name) { store.close() }
                        .ignoresSafeArea().toolbarBackground(.hidden, for: .navigationBar)
                        .toolbar {
                            ToolbarItem(placement: .primaryAction) {
                                Button(Strings.Contacts.editAction) { editingNote = person }
                                    .tint(Color.friendsText)
                            }
                        }
                }
            }
            .confirmationDialog(Strings.Friends.removeQuestion, isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible, presenting: removing) { friend in
                Button(Strings.Common.delete, role: .destructive) { store.remove(friend.id) }
                Button(Strings.Common.cancel, role: .cancel) {}
            } message: { friend in Text(Strings.Profile.removeFriendNote(friend.name)) }
    }
    /// System bar buttons (glass on iOS 26), their symbols in the text colour as the app's other glass buttons.
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !embedded {
            ToolbarItem(placement: .cancellationAction) {
                Button { model.close() } label: { Image(systemName: "xmark") }.tint(Color.friendsText).accessibilityLabel(Strings.Common.close)
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if store.busy { ProgressView().accessibilityLabel(Strings.Group.saving) }
            Button { adding = true } label: { Image(systemName: "person.badge.plus") }.tint(Color.friendsText).accessibilityLabel(Strings.Friends.add)
        }
    }
    /// The last result stays above the list for a few seconds; the sheet and the profile show it themselves.
    @ViewBuilder private var message: some View {
        if !store.notice.isEmpty && !adding && store.selected == nil {
            Button { store.clearNotice() } label: {
                Text(store.notice).font(.subheadline.weight(.medium)).multilineTextAlignment(.center).padding(.horizontal, 18).padding(.vertical, 12)
            }.buttonStyle(.plain).friendsGlass().padding(.horizontal, 20).padding(.bottom, 8)
                .accessibilityAddTraits(.updatesFrequently).accessibilityHint(Strings.Group.hideMessage)
                .task(id: store.notice) {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    if !Task.isCancelled { store.clearNotice() }
                }
        }
    }
    /// A section's title as the system's grouped lists draw it on iOS 26: a headline in the muted colour, as it is written.
    private func header(_ title: String) -> some View {
        Text(title).font(.headline).foregroundStyle(Color.friendsMuted).textCase(nil).accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var people: some View {
        if visible.isEmpty {
            Section { empty }.listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(visible) { row($0) }
            } header: { header(searching ? Strings.Friends.foundCount(visible.count) : Strings.Friends.mineCount(visible.count)) }
        }
    }
    private var empty: some View {
        VStack(spacing: 10) {
            PairxAnimationImage(animation: searching ? .notFound : .friends).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
            Text(searching ? Strings.Group.nobodyFound : Strings.Friends.firstFriend).font(.headline)
            Text(searching ? Strings.Friends.tryOtherName : Strings.Friends.addByName).font(.subheadline).foregroundStyle(Color.friendsMuted)
            if !searching {
                Button { adding = true } label: {
                    Label(Strings.Friends.add, systemImage: "person.badge.plus").font(.subheadline.weight(.semibold))
                }.glassButton(prominent: true).controlSize(.large).padding(.top, 6)
            }
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 28)
    }
    /// A contact: photo, personal or Zeyt name, presence or Zeyt name/handle; leading swipe messages, trailing swipe removes.
    private func row(_ friend: FriendsFriend) -> some View {
        let state = presence.text(friend.id)
        let secondary: String = {
            if let state, !state.isEmpty { return state }
            if let custom = friend.customName, !custom.isEmpty, let pub = friend.publicName, !pub.isEmpty, pub != friend.name {
                return Strings.Contacts.nameInApp(pub)
            }
            if let username = friend.username, !username.isEmpty, "@" + username != friend.name {
                return "@" + username
            }
            return ""
        }()
        return Button { store.open(friend.id) } label: {
            FriendsRowLabel(name: friend.name, note: secondary, image: model.image(for: friend.id), account: friend.id, online: presence.online(friend.id))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityHint(Strings.Friends.opensProfile)
        .friendsListRow()
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button { message(friend) } label: { Label(Strings.Profile.message, systemImage: "message.fill") }.tint(Color.friendsAccentFill)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            // One change at a time (FriendsStore.change); opening a person or a chat does not wait for it.
            Button(role: .destructive) { removing = friend } label: { Label(Strings.Common.delete, systemImage: "person.badge.minus") }
                .disabled(store.busy).tint(.red).accessibilityLabel(Strings.Profile.removeFriend)
        }
        .contextMenu {
            Button { message(friend) } label: { Label(Strings.Profile.message, systemImage: "message") }
            Button { editingNote = friend } label: { Label(Strings.Contacts.editTitle, systemImage: "pencil") }
            Button(role: .destructive) { removing = friend } label: { Label(Strings.Profile.removeFriend, systemImage: "person.badge.minus") }
                .disabled(store.busy)
        }
    }
    /// The chat with them over this page, as from their own page (ChatHostController.openChat(in:)); without one yet,
    /// their page, where «Написать» starts it.
    private func message(_ friend: FriendsFriend) {
        guard let session = ChatRuntime.shared.session, session.store.account == model.account,
              let chat = session.store.conversations.first(where: { !$0.isGroup && !$0.is_saved && $0.mobile_account_id == friend.id }) else {
            store.open(friend.id); return
        }
        let store = session.store
        if let nav = navigation.nav, let open = ChatRuntime.shared.openChatIn { open(nav) { store.open(id: chat.id) } }
        else { model.openChat { store.open(id: chat.id) } }
    }
}

/// A row of the list: the photo, the name and a line under it — «в сети» in the accent when they are on.
private struct FriendsRowLabel: View {
    let name, note: String
    var image: UIImage?
    var account: String? = nil
    var online = false
    var body: some View {
        HStack(spacing: 12) {
            FriendsAvatar(name: name, image: image, size: 44, id: account.flatMap(FriendsAvatar.chatID(account:)))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body.weight(.semibold)).lineLimit(1)
                if !note.isEmpty {
                    Text(note).font(.subheadline).foregroundStyle(online ? Color.friendsAccent : Color.friendsMuted).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Who of the contacts is on and since when, from the chats' presence; told of the chat's changes, it publishes only when that changes.
@MainActor final class FriendsPresenceWatch: ObservableObject {
    @Published private var lines: [String: String] = [:]
    @Published private var on: Set<String> = []
    private var unobserve: (() -> Void)?
    private var observers: [NSObjectProtocol] = []
    init() {
        attach()
        observers = [NotificationCenter.default.addObserver(forName: .pairxChatSession, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.attach() }
        }]
    }
    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        MainActor.assumeIsolated { unobserve?() }
    }
    private func attach() {
        unobserve?()
        unobserve = ChatRuntime.shared.session?.store.observe { [weak self] in self?.refresh() }
        refresh()
    }
    private func refresh() {
        guard let store = ChatRuntime.shared.session?.store else { return }
        var next: [String: String] = [:], online: Set<String> = []
        let now = Date()
        for chat in store.conversations where !chat.isGroup && !chat.is_saved && !chat.isRequest {
            guard let account = chat.mobile_account_id, let presence = store.presence(of: chat),
                  let text = PresenceState.text(presence, now: now) else { continue }
            next[account] = text
            if presence.online { online.insert(account) }
        }
        if next != lines { lines = next }
        if online != on { on = online }
    }
    func text(_ account: String) -> String? { lines[account] }
    func online(_ account: String) -> Bool { on.contains(account) }
}

/// The navigation controller of the page it is put in: a chat opened from a page goes over it (the contacts list, my
/// profile's «Заметки»).
final class PageNavigationBox { weak var nav: UINavigationController? }
struct PageNavigationReader: UIViewControllerRepresentable {
    let box: PageNavigationBox
    func makeUIViewController(context: Context) -> Reader { Reader(box: box) }
    func updateUIViewController(_ controller: Reader, context: Context) {}
    final class Reader: UIViewController {
        let box: PageNavigationBox
        init(box: PageNavigationBox) { self.box = box; super.init(nibName: nil, bundle: nil) }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        override func viewWillAppear(_ animated: Bool) { super.viewWillAppear(animated); box.nav = navigationController }
        override func didMove(toParent parent: UIViewController?) { super.didMove(toParent: parent); box.nav = navigationController }
    }
}

/// The system search under the large title once there is someone to search for.
private struct FriendsSearchable: ViewModifier {
    let enabled: Bool
    @Binding var query: String
    func body(content: Content) -> some View {
        if enabled { content.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: Strings.Friends.search) } else { content }
    }
}

private extension View {
    /// A row on the app's surface, at the chat list's height.
    func friendsListRow() -> some View {
        listRowBackground(Color.friendsSurface).listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 12))
            .alignmentGuide(.listRowSeparatorLeading) { _ in 16 + 44 + 12 }
    }
}

/// A screen pushed with the system bar hidden keeps the swipe from the left edge back: SwiftUI turns the navigation
/// controller's pop gesture off with the bar. While this screen is shown the gesture answers to it; its own delegate
/// comes back when it goes.
struct EdgeSwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var previous: UIGestureRecognizerDelegate?
        private weak var gesture: UIGestureRecognizer?
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let pop = navigationController?.interactivePopGestureRecognizer, pop.delegate !== self else { return }
            previous = pop.delegate; gesture = pop
            pop.delegate = self; pop.isEnabled = true
        }
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if let gesture, gesture.delegate === self { gesture.delegate = previous }
        }
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1 && navigationController?.transitionCoordinator == nil
        }
    }
}
