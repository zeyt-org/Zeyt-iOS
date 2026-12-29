import PhotosUI
import SwiftUI
import UIKit

/// One community as its pages show it: the community the store last read, read again
/// whenever its log moves, and gone with it when I leave it or lose it. `act` runs a change and says why it failed.
@MainActor final class CommunityModel: ObservableObject {
    let id: String
    weak var tab: CommunitiesPresentation?
    @Published private(set) var revision = 0
    @Published private(set) var loading = false
    @Published var error: String?
    @Published var busy = false
    /// A failure to show: its title and why.
    @Published var failure: (title: String, message: String)?
    /// The pages of the community on screen, the topmost last: it alone says a failure. One under it presenting the alert closed
    /// the sheet over it.
    @Published var pages: [UUID] = []
    /// Left, removed or deleted: the pages go.
    @Published private(set) var gone = false
    /// Read by this page: what it shows is not only what was known before.
    private(set) var fresh = false
    /// Known to be mine: missing later, it is lost.
    private var known = false
    private var title = ""
    /// The page of its chats is on screen: it follows what is written in them too, not only the community's own changes.
    private var shown = false
    private var reading: Task<Void, Never>?
    /// The read was asked for by the person, who is told why it failed.
    private var asked = false
    /// The last read failed, and the connection was away since it was begun: it goes again with the connection.
    private var missed = false, offline = false
    /// Read last then. Its chats may go on all the time: it is read again no more often than `pause`.
    private var readAt = Date.distantPast
    private var later: Task<Void, Never>?
    private static let pause: TimeInterval = 2
    private var changes: Task<Void, Never>?
    private var waiting = 0
    private var unobserve: (() -> Void)?

    init(id: String, tab: CommunitiesPresentation?) {
        self.id = id
        self.tab = tab
        unobserve = tab?.store?.observe { [weak self] in self?.changed() }
        known = space != nil; title = space?.title ?? ""; offline = !connected
        // What was read before shows at once; what it has now comes over it.
        load()
    }
    deinit { MainActor.assumeIsolated { unobserve?() } }

    var store: ChatStore? { tab?.store }
    var space: Space? { store?.space(id) }
    var summary: SpaceSummary? { store?.spaces?.first { $0.id == id } }
    var connected: Bool { store?.connected == true }
    func photo(_ space: Space) -> String? { tab?.photo(space.id, space.photo) }

    func load(asked: Bool = false) {
        guard let store else { return }
        if asked { self.asked = true }
        guard reading == nil else { return }
        loading = true; missed = false; readAt = Date()
        reading = Task {
            do { try await store.loadSpace(id); error = nil; known = true; fresh = true; offline = !connected } catch {
                missed = true
                // What is shown stays as it is: an error only stands where there is nothing else to show.
                if space == nil { self.error = (error as? ChatError)?.message ?? Strings.Space.loadFailed }
            }
            self.asked = false
            loading = false; reading = nil
            changed()
        }
    }
    /// Pulled down: the spinner stays until it is read.
    func reload() async { load(asked: true); await reading?.value }
    /// The page of its chats came on screen or went.
    func show(_ value: Bool) { shown = value; if value { changed() } }

    private func changed() {
        guard let store else { return }
        if let space { known = true; title = space.title }
        else if known, !gone, store.spaces?.contains(where: { $0.id == id }) == false {
            gone = true
            // Not by my own hand: said over the chats, where its pages lead back to.
            if !store.spacesState.isForgotten(id) { store.setError(Strings.Store.leftCommunity(title)) }
            tab?.left(id)
            return
        }
        if let text = store.takeSectionGone(id) { say(text) }
        if !store.connected { offline = true }
        else if missed, offline { offline = false; load() }
        else if store.awaitsReading(id, shown: shown) { follow() }
        revision += 1
    }
    /// Reads it again, now or once `pause` has passed since the last time; whatever came meanwhile is read with it.
    private func follow() {
        guard reading == nil, later == nil else { return }
        let wait = Self.pause - Date().timeIntervalSince(readAt)
        guard wait > 0 else { load(); return }
        later = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            self?.later = nil
            self?.changed()
        }
    }
    /// A chat of it that was open closed by itself: said over the page once the chat has slid away.
    private func say(_ text: String) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let top = AppsRuntime.topController() else { return }
            PhotoToast.show(text, symbol: "number", in: top.view, above: top.view.safeAreaInsets.bottom + 12)
        }
    }

    /// I deleted the community: its pages go at once, whatever the list says meanwhile.
    func deleted() { gone = true }
    /// A change of the community: busy meanwhile; `done` runs after it went through. One after another, none dropped: a
    /// second switch turned while the first was on its way did nothing, without a word.
    func act(_ failure: String, done: @escaping () -> Void = {}, _ work: @escaping (ChatStore) async throws -> Void) {
        guard let store else { return }
        waiting += 1; busy = true
        let before = changes
        changes = Task {
            await before?.value
            defer { waiting -= 1; busy = waiting > 0 }
            do { try await work(store); done() } catch {
                self.failure = (failure, (error as? ChatError)?.message ?? Strings.Error.checkConnection)
            }
            revision += 1
        }
    }
    /// A change the store shows before its answer (ChatStore+Spaces.swift) and puts in order itself: the pages stay as they
    /// are. `refused` puts back what a page keeps of its own.
    func change(_ failure: String, done: @escaping () -> Void = {}, refused: @escaping () -> Void = {}, _ work: @escaping (ChatStore) async throws -> Void) {
        guard let store else { return }
        Task {
            do { try await work(store); done() } catch {
                refused()
                self.failure = (failure, (error as? ChatError)?.message ?? Strings.Error.checkConnection)
            }
        }
    }
}

/// A community's photo: a rounded square, as Discord draws a server; initials on its colour until the photo is there.
struct CommunityAvatar: View {
    let url: String?
    let title: String
    let id: String
    var size: CGFloat = 52
    /// A circle, where it sits in a capsule (the bar's title); a rounded square everywhere else.
    var round = false
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else {
                let tone = UIAvatarView.tone(forSeed: UIAvatarView.colorSeed(id: id, name: title))
                Text(UIAvatarView.initials(from: title)).font(.system(size: size * 0.36, weight: .semibold)).foregroundStyle(Color(uiColor: tone.ink))
                    .frame(width: size, height: size)
                    .background(Color(uiColor: tone.fill))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: round ? size / 2 : size * 0.3, style: .continuous))
        .accessibilityHidden(true)
        .task(id: url ?? "") { image = await Self.load(url) }
    }
    private static func load(_ value: String?) async -> UIImage? {
        guard let value, !value.isEmpty else { return nil }
        guard let url = value.hasPrefix("http") || value.hasPrefix("file") ? URL(string: value) : URL(string: value, relativeTo: PairxChatMedia.baseURL) else { return nil }
        if url.isFileURL { return (try? Data(contentsOf: url)).flatMap(UIImage.init(data:)) }
        let key = url.absoluteString
        if let cached = await ImageCache.shared.get(key) { return cached }
        guard let (data, _) = try? await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url)), let image = await UIImage.decodedForDisplay(data) else { return nil }
        await ImageCache.shared.set(image, for: key, originalData: data)
        return image
    }
}

/// A chat's icon: a white sign on its own gradient, announcements orange, a voice room with
/// people green, an empty one grey; an emoji at the start of its name stands in for the sign, on the row's surface.
struct ChatIcon: View {
    let id: String
    let kind: String?
    let emoji: String?
    var live = false
    var size: CGFloat = 42

    /// Chats' colours: neither announcements' orange nor voice rooms' green, so that a colour says what a row is.
    private static let chatColors: [(Color, Color)] = [
        (Color(red: 0.36, green: 0.62, blue: 1.0), Color(red: 0.18, green: 0.42, blue: 0.95)),   // blue
        (Color(red: 0.68, green: 0.52, blue: 1.0), Color(red: 0.48, green: 0.32, blue: 0.92)),   // violet
        (Color(red: 0.25, green: 0.78, blue: 0.85), Color(red: 0.10, green: 0.58, blue: 0.72)),  // teal
        (Color(red: 1.0, green: 0.48, blue: 0.62), Color(red: 0.90, green: 0.27, blue: 0.45)),   // pink
        (Color(red: 0.45, green: 0.55, blue: 1.0), Color(red: 0.32, green: 0.36, blue: 0.90)),   // indigo
    ]
    static let feedColors = (Color(red: 1.0, green: 0.66, blue: 0.30), Color(red: 0.96, green: 0.45, blue: 0.16))
    static let liveColors = (Color(red: 0.30, green: 0.85, blue: 0.48), Color(red: 0.13, green: 0.68, blue: 0.33))

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.31, style: .continuous)
        let voice = kind == "voice"
        let pair = voice ? ChatIcon.liveColors : kind == "feed" ? Self.feedColors
            : Self.chatColors[id.unicodeScalars.reduce(0) { $0 &+ Int($1.value) } % Self.chatColors.count]
        let sign = Image(systemName: kind == "feed" ? "megaphone.fill" : voice ? CommunityKit.voiceSymbol : "number")
        Group {
            if let emoji {
                Text(emoji).font(.system(size: size * 0.52)).frame(width: size, height: size).background(Color.friendsMuted.opacity(0.14), in: shape)
            } else if voice && !live {
                sign.font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(Color.friendsMuted)
                    .frame(width: size, height: size).background(Color.friendsMuted.opacity(0.14), in: shape)
            } else if voice {
                // People talking there: the one bright icon of the page, so that it is seen at once.
                sign.font(.system(size: size * 0.43, weight: .bold)).foregroundStyle(.white)
                    .frame(width: size, height: size).background(LinearGradient(colors: [pair.0, pair.1], startPoint: .top, endPoint: .bottom), in: shape)
            } else {
                // The sign in its colour on a pale square of it, as the system's own lists tint theirs: bright
                // gradients on every row fought the photos.
                sign.font(.system(size: size * 0.43, weight: .bold)).foregroundStyle(pair.1)
                    .frame(width: size, height: size).background(pair.0.opacity(0.18), in: shape)
            }
        }
        .accessibilityHidden(true)
    }
}

/// What the community pages share: the icon of a channel's kind, its words for VoiceOver, sharing the community's link.
enum CommunityKit {
    static let voiceSymbol = "speaker.wave.2.fill"
    /// A name that starts with an emoji, as Discord's «👋・приветствия» and Telegram's topics: the emoji as its icon, the rest
    /// as its name, the separators between them dropped.
    static func split(_ name: String) -> (emoji: String?, name: String) {
        guard let first = name.first, first.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x238C) }) else {
            return (nil, name)
        }
        let rest = name.dropFirst().drop { $0.isWhitespace || "・·-|:".contains($0) }
        return rest.isEmpty ? (nil, name) : (String(first), String(rest))
    }
    static func icon(_ section: SpaceSection) -> String {
        switch section.kind { case "feed": return "megaphone.fill"; case "voice": return voiceSymbol; default: return "number" }
    }
    static func kind(_ section: SpaceSection) -> String {
        switch section.kind { case "feed": return Strings.Space.feed; case "voice": return Strings.Space.voiceRoom; default: return Strings.Space.chat }
    }
    /// Sleeps until the nearest of these timeouts ends, then moves `now` past it: the pages stop showing it.
    @MainActor static func wait(_ timeouts: [Double], now: Binding<Double>) async {
        guard let end = timeouts.filter({ $0 > now.wrappedValue }).min() else { return }
        let left = max(0, end - Date().timeIntervalSince1970)
        do { try await Task.sleep(nanoseconds: UInt64((left + 0.5) * 1_000_000_000)) } catch { return }
        now.wrappedValue = Date().timeIntervalSince1970
    }
    /// What of a chat reaches me, in a few words.
    static func level(_ value: String) -> String {
        switch value { case "all": return Strings.Space.notifyAll; case "none": return Strings.Space.notifyNone; default: return Strings.Space.notifyMentionsShort }
    }
    /// «Поделиться ссылкой…»: the community's link, made on first need, goes to the system's share sheet.
    @MainActor static func invite(_ model: CommunityModel, title: String) {
        model.act(Strings.Space.linkFailed) { store in
            guard let link = try await store.primaryInviteLink(model.id) else { throw ChatError.server(code: 0, message: Strings.Space.linkFailedDot) }
            share(Strings.Space.shareText(title, link.url))
        }
    }
    @MainActor static func share(_ text: String) {
        guard let top = AppsRuntime.topController() else { return }
        let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.view
        top.present(sheet, animated: true)
    }
}

/// A community's page (and): its photo, name and who is on in the title,
/// «Пригласить» and «Ещё» beside it; then its chats, what, when, and how many
/// came since — by category, which folds as Discord's; its voice rooms with the people in them under each, as Discord shows them.
struct CommunityPageView: View {
    let tab: CommunitiesPresentation
    @StateObject private var model: CommunityModel
    @State private var asked: String?
    @State private var folded: Set<String> = []
    /// «Позовите друзей» after creating it, until the link was sent or the card closed.
    @State private var inviteCard: Bool
    /// «Пригласить»: people chosen get the invitation in their chats with me (CommunityInviteSheet).
    @State private var inviting = false
    /// A chat's «Изменить», members or my nickname, each in a sheet over the page.
    @State private var sheet: CommunitySheet?
    @State private var voice = false
    /// «Правила сообщества» with the roles to take (CommunityOrder.swift).
    @State private var rules = false

    /// The system bar this page sets its title and buttons on (CommunityBar).
    let bar: CommunityBar

    init(tab: CommunitiesPresentation, id: String, asked: String? = nil, fresh: Bool = false, bar: CommunityBar) {
        self.tab = tab
        self.bar = bar
        _model = StateObject(wrappedValue: CommunityModel(id: id, tab: tab))
        _asked = State(initialValue: asked)
        _inviteCard = State(initialValue: fresh)
        _folded = State(initialValue: Set(UserDefaults.standard.stringArray(forKey: Self.foldedKey(tab.account, id)) ?? []))
    }
    /// Which categories are folded stays on this device, for this account.
    private static func foldedKey(_ account: String, _ space: String) -> String { "pairx.communities.folded.\(account).\(space)" }
    private func fold(_ category: String) {
        withAnimation(.snappy) { if folded.contains(category) { folded.remove(category) } else { folded.insert(category) } }
        UserDefaults.standard.set(folded.sorted(), forKey: Self.foldedKey(tab.account, model.id))
    }

    var body: some View {
        let space = model.space
        // Ready for the page's push (CommunityBar.prepare): onAppear came only once the page had slid in.
        let _ = { bar.prepare = { updateBar() } }()
        List {
            if let space {
                if inviteCard && space.canInvite { Section { inviteRow(space) } }
                // Before the first message, the rules, as Discord's membership screening.
                if space.mustAcceptRules { Section { rulesRow() } }
                if let live = Self.live(space) { Section { liveCard(space, live, more: space.sections.filter { $0.call != nil }.count - 1) } }
                if let requests = space.pending_requests, requests > 0 { Section { requestsRow(requests) } }
                // Each category a group of its own, as the system's lists group their rows.
                ForEach(Array(SpaceLayout.groups(space).enumerated()), id: \.offset) { _, group in channels(space, group) }
                if !space.sections.contains(where: { !$0.isCategory }) { Section { Text(Strings.Space.noChats).foregroundStyle(Color.friendsMuted) }.pairxRows() }
            } else if let error = model.error {
                Section { Text(error).foregroundStyle(Color.friendsMuted); Button(Strings.Common.retry) { model.load(asked: true) } }.pairxRows()
            } else {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }.listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped).scrollContentBackground(.hidden).compactSections()
        // The community's colour from the top, calmer than on its own page: the same place, a page further in.
        .background(alignment: .top) {
            ZStack(alignment: .top) {
                Color.friendsBackground
                if let space {
                    ProfileBackdrop(seed: UIAvatarView.colorSeed(id: space.id, name: space.title), dark: tab.dark)
                        .frame(height: 320).opacity(0.55)
                }
            }.ignoresSafeArea()
        }
        .refreshable { await model.reload() }
        .onAppear { model.show(true); openAsked(); updateBar() }
        .onDisappear { model.show(false) }
        .onChange(of: model.revision) { _ in openAsked(); updateBar() }
        .onChange(of: model.gone) { gone in if gone { tab.left(model.id) } }
        .sheet(item: $sheet) { CommunitySheetPage(sheet: $0, model: model, tab: tab) }
        .sheet(isPresented: $rules) { RulesSheet(model: model).presentationDetents([.medium, .large]) }
        .sheet(isPresented: $inviting) {
            if let session = tab.session, let space { CommunityInviteSheet(session: session, model: model, title: space.title) { inviting = false } }
        }
        .alert(Strings.Space.voiceSoon, isPresented: $voice) { Button(Strings.Common.ok, role: .cancel) {} } message: { Text(Strings.Space.voiceSoonNote) }
        .failures(model)
    }

    /// The community's own page (CommunityInfo.swift), pushed over this one.
    private func info() { tab.openInfo?(model) }

    /// A channel asked for with the page (a push tapped): it opens once the community is read.
    private func openAsked() {
        guard let id = asked, let space = model.space else { return }
        // Just made, it is not in what was read before: it opens once the community is read anew.
        guard let section = space.section(id) else { if model.fresh { asked = nil }; return }
        asked = nil
        // A voice room asked for (its call's «Чат», a push) opens its chat, not the room again.
        if section.isVoice { tab.open(space, section) } else { open(space, section) }
    }

    private func open(_ space: Space, _ section: SpaceSection) {
        asked = nil
        if section.isVoice {
            if CallCenter.shared.voiceAvailable(CallCenter.shared.chatSession) { CallCenter.shared.openVoice(space, section) } else { voice = true }
            return
        }
        // The chat just left may still slide away, or this one be on its way in (ChatHostController.takesChat).
        guard ChatRuntime.shared.takesChat?(section.id) != false else { return }
        tab.open(space, section)
    }
    /// The chat of a voice room, without entering it.
    private func openChat(_ space: Space, _ section: SpaceSection) {
        asked = nil
        guard ChatRuntime.shared.takesChat?(section.id) != false else { return }
        tab.open(space, section)
    }

    /// The title: its photo, name and who is on; its chats start right under it.
    private func title(_ space: Space) -> some View {
        HStack(spacing: 8) {
            CommunityAvatar(url: model.photo(space), title: space.title, id: space.id, size: 36, round: true)
            VStack(alignment: .leading, spacing: 0) {
                Text(space.title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.friendsText).lineLimit(1)
                // «5 в сети из 1240»: short enough to fit beside the buttons, 5 в сети» is not.
                HStack(spacing: 4) {
                    // Who is on counts only beside more members than that: «1 в сети из 1» says nothing.
                    if let online = space.online, online > 0, online < space.member_count {
                        Circle().fill(Color.green).frame(width: 6, height: 6)
                        Text(Strings.Space.onlineOf(CommunitiesPresentation.number(online), CommunitiesPresentation.number(space.member_count)))
                    } else {
                        Text(CommunitiesPresentation.members(space.member_count))
                    }
                }.font(.system(size: 12, weight: .medium)).foregroundStyle(Color.friendsMuted).lineLimit(1).minimumScaleFactor(0.85)
            }
        }
        // A button of the bar (CommunityBar.title): the bar's glass is round it, measured as a chat's (ChatNavTitleView).
        .padding(.trailing, 14).frame(height: 44)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    /// The bar: the community's photo, name and who is on as its title, opening its own page; «Пригласить» and «⋯».
    private func updateBar() {
        guard let space = model.space else { return }
        bar.title(title(space).environment(\.colorScheme, tab.dark ? .dark : .light)) { info() }
        var items = [CommunityBar.menu(label: Strings.Chat.moreActions) { moreMenu() }]
        if space.canInvite {
            items.append(CommunityBar.button("person.badge.plus", label: Strings.Space.invite) { inviting = true; inviteCard = false })
        }
        bar.right(items)
    }

    /// What is used often; the rest — members, reporting, leaving — is on the community's own page.
    private func moreMenu() -> [UIMenuElement] {
        guard let space = model.space else { return [] }
        var items: [UIMenuElement] = [
            UIAction(title: Strings.Space.settings, image: UIImage(systemName: "info.circle")) { _ in info() },
            notifyMenu(space),
            nickname(space),
        ]
        if let store = model.store, store.spaceReadSupported, store.spaceHasUnread(space.id) {
            items.insert(UIAction(title: Strings.Space.markRead, image: UIImage(systemName: "checkmark.message")) { _ in store.markSpaceRead(space.id) }, at: 1)
        }
        if space.rules != nil || !space.rolesToTake.isEmpty {
            items.append(UIAction(title: space.rules == nil ? Strings.Space.myRoles : Strings.Space.rulesAndRoles,
                                  image: UIImage(systemName: space.rules == nil ? "person.2" : "list.bullet.clipboard")) { _ in rules = true })
        }
        if let name = space.public_name {
            items.append(UIAction(title: Strings.Chat.linkCopy, image: UIImage(systemName: "link")) { _ in UIPasteboard.general.string = SpaceName.url(name) })
        }
        return items
    }

    /// «Мой ник»; muted by a moderator, it cannot be changed, and the row says so.
    private func nickname(_ space: Space) -> UIAction {
        let allowed = model.store?.mayEditNickname(space) != false
        return UIAction(title: Strings.Space.myNickname, subtitle: allowed ? nil : Strings.Space.nicknameTimeout,
                        image: UIImage(systemName: "person.text.rectangle"), attributes: allowed ? [] : .disabled) { _ in sheet = .nickname }
    }

    /// How I hear the community: what of it, its sound, and whether @все and roles call me.
    private func notifyMenu(_ space: Space) -> UIMenu {
        let id = model.id, model = model
        let level = UIMenu(options: .displayInline, children: [("all", Strings.Space.notifyAll), ("mentions", Strings.Space.notifyMentions), ("none", Strings.Space.notifyNone)].map { value, title in
            UIAction(title: title, state: space.notifyLevel == value ? .on : .off) { _ in
                model.change(Strings.Thread.notificationsFailed2) { try await $0.setSpaceNotify(id, value) }
            }
        })
        let switches = UIMenu(options: .displayInline, children: [
            UIAction(title: Strings.ChatList.muteShort, state: space.is_muted ? .on : .off) { _ in
                model.change(Strings.Space.soundFailed) { try await $0.muteSpace(id, muted: !space.is_muted) }
            },
            UIAction(title: Strings.Space.suppressEveryone, state: space.suppress_all ? .on : .off) { _ in
                model.change(Strings.Thread.notificationsFailed2) { try await $0.setSpaceSuppress(id, all: !space.suppress_all) }
            },
            UIAction(title: Strings.Space.suppressRoles, state: space.suppress_roles ? .on : .off) { _ in
                model.change(Strings.Thread.notificationsFailed2) { try await $0.setSpaceSuppress(id, roles: !space.suppress_roles) }
            },
        ])
        return UIMenu(title: Strings.Space.notifications, image: UIImage(systemName: space.is_muted || space.notifyLevel == "none" ? "bell.slash" : "bell"),
                      children: [level, switches])
    }

    /// One category: a group of its rows, its title over it folding it; folded, only its unread channels stay, as in Discord.
    @ViewBuilder private func channels(_ space: Space, _ group: SpaceGroup) -> some View {
        let closed = group.category.map { folded.contains($0.id) } ?? false
        let visible = closed ? group.sections.filter { $0.unread || $0.unread_mentions > 0 } : group.sections
        Section {
            ForEach(visible) { section in
                Group {
                    if section.isVoice { voiceRow(space, section) } else { channelRow(space, section) }
                }.listRowBackground(Color.friendsSurface)
            }
        } header: {
            if let category = group.category {
                Button {
                    fold(category.id)
                } label: {
                    // The system list's own header (iOS 26 headline), the fold's chevron after it.
                    HStack(spacing: 6) {
                        Text(category.name)
                        // Folded, it says how much it keeps: a header alone over nothing looks like an empty community.
                        if closed, group.sections.count > visible.count { Text("\(group.sections.count - visible.count)").foregroundStyle(Color.friendsMuted.opacity(0.7)) }
                        Image(systemName: "chevron.down").font(.caption.weight(.bold)).rotationEffect(.degrees(closed ? -90 : 0))
                        Spacer()
                    }
                    .font(.headline).foregroundStyle(Color.friendsMuted).textCase(nil)
                    .frame(minHeight: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(closed ? Strings.Space.categoryCollapsed(category.name) : Strings.Space.categoryExpanded(category.name)).accessibilityAddTraits(.isHeader)
            }
        }
    }

    /// The line under a channel: its topic, or what one does there, for those who have not met channels before.
    static func note(_ section: SpaceSection, withAuthor: Bool = true) -> String {
        if section.isVoice {
            guard let voice = section.call else { return Strings.Space.voiceEmpty }
            return Strings.Space.voiceInside + (CallCenter.names(voice, selfID: CallCenter.shared.chatSession?.store.selfID ?? "") ?? PairxChatController.members(voice.participants))
        }
        // What goes on there, as Discord does not show and people new to it asked for: the last message, by whom.
        if let text = section.last_text {
            guard withAuthor else { return text }
            let me = CallCenter.shared.chatSession?.store.selfID
            let author = section.last_sender_id == me ? Strings.Chat.you : section.last_sender_name
            return author.map { "\($0): \(text)" } ?? text
        }
        if let topic = section.topic, !topic.isEmpty { return topic }
        if section.isFeed { return SpaceRights.has(section.rights, SpaceRights.send) ? Strings.Space.feedYouWrite : Strings.Space.feedRead }
        return Strings.Space.emptyWriteFirst
    }

    /// «Правила сообщества» to accept before the first message, a card over the chats.
    private func rulesRow() -> some View {
        noticeRow("list.bullet.clipboard", Strings.Space.rulesTitle, Strings.Space.rulesAccept) { rules = true }
    }
    /// Who asks to join, for those who may answer, as a group's chat says it over its messages.
    private func requestsRow(_ count: Int) -> some View {
        noticeRow("person.badge.clock", Strings.Chat.joinRequests, Strings.Chat.joinRequestsCount(count)) { sheet = .requests }
    }
    private func noticeRow(_ icon: String, _ title: String, _ note: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(Color.friendsAccent)
                    .frame(width: 42, height: 42).background(Color.friendsAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(Color.friendsText)
                    Text(note).font(.subheadline).foregroundStyle(Color.friendsMuted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color.friendsMuted)
            }.padding(14).modifier(CommunityCard()).contentShape(Rectangle())
        }
        .buttonStyle(.plain).cardRow()
    }

    /// «Позовите друзей» right after creating it, a card as «Сейчас говорят» is: an empty community needs its people first.
    private func inviteRow(_ space: Space) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "person.2.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.friendsOnAccentFill)
                .frame(width: 42, height: 42).background(Color.friendsAccentFill, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(Strings.Space.inviteFriends).font(.headline).foregroundStyle(Color.friendsText)
                Text(Strings.Space.inviteFriendsNote).font(.subheadline).foregroundStyle(Color.friendsMuted)
                    .fixedSize(horizontal: false, vertical: true)
                Button { inviting = true; inviteCard = false } label: {
                    Text(Strings.Space.invite).font(.subheadline.weight(.semibold)).foregroundStyle(Color.friendsOnAccentFill).padding(.horizontal, 6)
                }.modifier(CommunityProminent(tint: Color.friendsAccentFill)).padding(.top, 6)
            }
            Spacer(minLength: 0)
            Button { inviteCard = false } label: { Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(Color.friendsMuted).frame(width: 32, height: 32) }
                .buttonStyle(.plain).accessibilityLabel(Strings.ChatList.hide)
        }
        .padding(14)
        .modifier(CommunityCard())
        .cardRow()
    }

    /// The busiest voice room with people in it: the page starts with it, the liveliest thing a community has.
    static func live(_ space: Space) -> SpaceSection? {
        space.sections.filter { $0.isVoice && ($0.call?.participants ?? 0) > 0 }.max { ($0.call?.participants ?? 0) < ($1.call?.participants ?? 0) }
    }

    /// «Сейчас говорят»: the room, its people by face and name, and «Войти», over the chats, as Discord shows who talks.
    private func liveCard(_ space: Space, _ section: SpaceSection, more: Int) -> some View {
        let people = section.call?.people ?? []
        let names = CallCenter.names(section.call!, selfID: CallCenter.shared.chatSession?.store.selfID ?? "") ?? PairxChatController.members(section.call?.participants ?? 0)
        return Button { open(space, section) } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: "waveform").font(.caption.weight(.bold))
                        Text(more > 0 ? Strings.Space.talkingMore(more) : Strings.Space.talkingNow)
                    }.font(.caption.weight(.semibold)).foregroundStyle(ChatIcon.liveColors.1)
                    Text(CommunityKit.split(section.name).name).font(.headline).foregroundStyle(Color.friendsText).lineLimit(1)
                    HStack(spacing: 6) {
                        faces(people, size: 26)
                        Text(names).font(.subheadline).foregroundStyle(Color.friendsMuted).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                // The system's prominent glass, green; the whole card goes in, the capsule says how.
                Text(section.isFull ? Strings.Space.full : Strings.Space.joinVoice).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                    .lineLimit(1).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .padding(.horizontal, 18).frame(minHeight: 36)
                    .modifier(CommunityCapsule(tint: section.isFull ? Color.friendsMuted : ChatIcon.liveColors.1))
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .modifier(CommunityCard(tint: ChatIcon.liveColors.1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .cardRow()
        .accessibilityLabel(Strings.Space.talkingIn(section.name, names)).accessibilityHint(Strings.Space.tapToJoin)
    }

    /// Up to three faces, overlapping, as Discord stacks who is in a room.
    private func faces(_ people: [VoicePerson], size: CGFloat) -> some View {
        HStack(spacing: -size * 0.3) {
            ForEach(people.prefix(3)) { person in
                FriendsAvatar(name: person.name, image: GroupAvatars.image(CallCenter.shared.chatSession?.avatars.url(for: person.mobile_account_id)), size: size, id: person.id)
                    .overlay(Circle().strokeBorder(Color.friendsSurface, lineWidth: 2))
            }
        }.accessibilityHidden(true)
    }

    private func icon(_ section: SpaceSection, emoji: String?, live: Bool = false) -> some View {
        ChatIcon(id: section.id, kind: section.kind, emoji: emoji, live: live)
    }

    /// A chat, in two lines: its icon, name and time; «Автор: текст» and how many came since,
    /// blue, grey when it is muted, with «@» when someone called me.
    private func channelRow(_ space: Space, _ section: SpaceSection) -> some View {
        let unread = section.unread
        let (emoji, name) = CommunityKit.split(section.name)
        let me = CallCenter.shared.chatSession?.store.selfID
        // Mine still on its way stands in the row as if it were there.
        let waiting = model.store?.sectionWaiting(section)
        let author = waiting != nil ? Strings.Chat.you : section.last_text == nil ? nil : section.last_sender_id == me ? Strings.Chat.you : section.last_sender_name
        let note = waiting.map { ChatViewStateBuilder.pending($0, connected: model.connected, bubble: false).text } ?? Self.note(section, withAuthor: false)
        let at = waiting?.queued_at.map { $0 / 1000 } ?? section.last_at
        var line = AttributedString(author.map { "\($0): " } ?? "")
        line.foregroundColor = Color.friendsText
        var rest = AttributedString(note)
        rest.foregroundColor = author == nil && section.last_text == nil ? Color.friendsMuted.opacity(0.8) : Color.friendsMuted
        line.append(rest)
        return Button { open(space, section) } label: {
            HStack(spacing: 12) {
                icon(section, emoji: emoji)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(name).font(.callout.weight(.semibold)).foregroundStyle(Color.friendsText).lineLimit(1)
                        if section.is_muted { Image(systemName: "speaker.slash.fill").font(.caption2).foregroundStyle(Color.friendsMuted) }
                        Spacer(minLength: 6)
                        if let at {
                            Text(ChatListCell.stamp(for: Date(timeIntervalSince1970: at))).font(.footnote.monospacedDigit())
                                .foregroundStyle(unread && !section.is_muted ? Color.friendsAccent : Color.friendsMuted)
                        }
                    }
                    HStack(spacing: 6) {
                        Text(line).font(.subheadline).lineLimit(1)
                        Spacer(minLength: 4)
                        badges(section)
                    }
                }
            }.padding(.vertical, 3).contentShape(Rectangle()).dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .alignmentGuide(.listRowSeparatorLeading) { _ in 54 }
        .accessibilityLabel([CommunityKit.kind(section) + " " + section.name,
                             section.unread_count > 0 ? Strings.Space.unreadCount(section.unread_count) : unread ? Strings.Thread.hasNew : nil,
                             section.unread_mentions > 0 ? Strings.Space.mentionsCount(section.unread_mentions) : nil,
                             author.map { "\($0): \(note)" } ?? note, section.is_muted ? Strings.ChatList.muted : nil].compactMap { $0 }.joined(separator: ", "))
        .contextMenu {
            Button { model.store?.markSectionRead(space.id, section.id) } label: { Label(Strings.Space.markRead, systemImage: "checkmark.message") }.disabled(!section.unread)
            // Muted, only mentions of me and replies to me reach me from it.
            Button {
                model.change(Strings.Space.soundFailed) { try await $0.muteSection(space.id, section.id, muted: !section.is_muted) }
            } label: { Label(section.is_muted ? Strings.ChatList.unmute : Strings.ChatList.muteShort, systemImage: section.is_muted ? "bell" : "bell.slash") }
            // This chat heard otherwise than the community, as Discord's channel notifications.
            if model.store?.sectionNotifySupported == true {
                Picker(selection: Binding(get: { section.notify ?? "" }, set: { value in
                    model.store?.setSectionNotify(space: space.id, section: section.id, value.isEmpty ? nil : value)
                })) {
                    Text(Strings.Space.asCommunity + " · " + CommunityKit.level(space.inheritedNotify(section))).tag("")
                    Text(Strings.Space.notifyAll).tag("all")
                    Text(Strings.Space.notifyMentionsShort).tag("mentions")
                    Text(Strings.Space.notifyNone).tag("none")
                } label: { Label(Strings.Space.notifications, systemImage: "bell.badge") }
                .pickerStyle(.menu)
            }
            if Self.mayEdit(section) { Button { sheet = .channel(section.id) } label: { Label(Strings.Chat.edit, systemImage: "pencil") } }
        }
    }

    /// I may change this very chat: its own permissions may give that or take it away (the server's rule).
    static func mayEdit(_ section: SpaceSection) -> Bool { SpaceRights.has(section.rights, SpaceRights.changeInfo) }

    /// «@» when someone called me there, then the count of what came since; a dot when it is new but not counted.
    @ViewBuilder private func badges(_ section: SpaceSection) -> some View {
        HStack(spacing: 4) {
            if section.unread_mentions > 0 {
                Image(systemName: "at").font(.caption.weight(.bold)).foregroundStyle(Color.friendsOnAccentFill)
                    .frame(width: 20, height: 20).background(Color.friendsAccentFill, in: Circle())
            }
            let fill = section.is_muted ? Color.friendsMuted.opacity(0.55) : Color.friendsAccentFill
            if section.unread_count > 0 {
                Text(section.unread_count >= 1000 ? "999+" : String(section.unread_count)).font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(section.is_muted ? Color.white : Color.friendsOnAccentFill).padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20).background(fill, in: Capsule())
            } else if section.unread && section.unread_mentions == 0 {
                Circle().fill(fill).frame(width: 9, height: 9)
            }
        }.dynamicTypeSize(...DynamicTypeSize.xxxLarge).accessibilityHidden(true)
    }

    /// A voice room in the chats' grid, as Discord lists one: green with the names of those inside and their faces, grey when
    /// nobody is there. A tap goes in.
    private func voiceRow(_ space: Space, _ section: SpaceSection) -> some View {
        let people = section.call?.people ?? []
        let count = section.call?.participants ?? 0
        let (emoji, name) = CommunityKit.split(section.name)
        let names = section.call.flatMap { CallCenter.names($0, selfID: CallCenter.shared.chatSession?.store.selfID ?? "") } ?? PairxChatController.members(count)
        return Button { open(space, section) } label: {
            HStack(spacing: 12) {
                icon(section, emoji: emoji, live: count > 0)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.callout.weight(.semibold)).foregroundStyle(Color.friendsText).lineLimit(1)
                    Text(section.isFull ? Strings.Space.fullWith(names) : count > 0 ? names : Strings.Space.emptyJoinFirst).font(.subheadline)
                        .foregroundStyle(count > 0 ? ChatIcon.liveColors.1 : Color.friendsMuted.opacity(0.8)).lineLimit(1)
                }
                Spacer(minLength: 6)
                if count > 0 { faces(people, size: 24) }
                // Someone called me in its chat, which a long press opens.
                badges(section)
            }.padding(.vertical, 3).contentShape(Rectangle()).dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .alignmentGuide(.listRowSeparatorLeading) { _ in 54 }
        .accessibilityLabel([Strings.Space.voiceRoomPrefix + section.name, Self.note(section), section.isFull ? Strings.Space.fullLower : nil,
                             section.unread_mentions > 0 ? Strings.Space.mentionsCount(section.unread_mentions) : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(Strings.Space.tapToJoin)
        .contextMenu {
            Button { openChat(space, section) } label: { Label(Strings.Space.openChat, systemImage: "bubble.left.and.bubble.right") }
            if Self.mayEdit(section) { Button { sheet = .channel(section.id) } label: { Label(Strings.Chat.edit, systemImage: "pencil") } }
        }
        .accessibilityActions {
            Button(Strings.Space.openChat) { openChat(space, section) }
            if Self.mayEdit(section) { Button(Strings.Chat.edit) { sheet = .channel(section.id) } }
        }
    }
}

/// A public community found by its name, before joining it, as Discord previews a public server: its photo, name, who is on,
/// what it is about, then the chats and voice rooms a newcomer will find, by category, and «Вступить в сообщество» at the
/// bottom, where a thumb finds it.
struct SpacePreviewView: View {
    /// Observed: a link may open the page before the chat has connected; it asks once it has.
    @ObservedObject var tab: CommunitiesPresentation
    let name: String
    @State private var preview: SpacePreview?
    @State private var error = ""
    @State private var busy = false
    @State private var attempt = 0
    var body: some View {
        Group {
            if let found = preview, found.kind != "channel" { page(found) }
            else {
                VStack {
                    if let found = preview, found.kind == "channel" { Text(Strings.Space.linkNotSupported) }
                    else if !error.isEmpty {
                        Text(error)
                        Button(Strings.Common.retry) { error = ""; attempt += 1 }.glassButton().padding(.top, 8)
                    } else { ProgressView() }
                }
                .foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center).padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(uiColor: .appBackground).ignoresSafeArea())
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let found = preview, found.kind != "channel" {
                // The one thing to do here, where a thumb finds it: the system's prominent glass.
                Button { if found.member { tab.replace(with: .page(found.space_id)) } else { join() } } label: {
                    Text(found.member ? Strings.Space.open : busy ? Strings.Space.joining : Strings.Space.join).font(.headline)
                        .foregroundStyle(Color.friendsOnAccentFill).frame(maxWidth: .infinity, minHeight: 34)
                }
                .modifier(PreviewJoinStyle()).disabled(busy)
                .padding(.horizontal, 20).padding(.vertical, 8)
            }
        }
        .task(id: "\(tab.store?.connected == true)|\(attempt)") {
            guard preview == nil, let store = tab.store, store.connected else { return }
            error = ""
            do { preview = try await store.resolveSpace(name) } catch {
                // Cut by a reconnect: it is asked again then, and «not found» would not be true.
                guard !Task.isCancelled else { return }
                self.error = (error as? ChatError)?.message ?? Strings.Space.notFound
            }
        }
    }

    /// As the community's own page heads it, and a person's page: its colour from the top, its photo and name large, then what
    /// it is about and what a newcomer will find inside.
    private func page(_ found: SpacePreview) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header(found).profileBackdrop(margin: 0) {
                    ProfileBackdrop(seed: UIAvatarView.colorSeed(id: found.space_id, name: found.title), dark: tab.dark)
                }
                VStack(alignment: .leading, spacing: 22) {
                    if !error.isEmpty { Text(error).dashboardNote().frame(maxWidth: .infinity).multilineTextAlignment(.center) }
                    ProfileGroup {
                        if !found.about.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(Strings.Space.description).font(.footnote).foregroundStyle(Color.friendsMuted)
                                Text(found.about).font(.body).foregroundStyle(Color.friendsText).fixedSize(horizontal: false, vertical: true)
                            }.padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                            ProfileDivider(inset: 16)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(Strings.Share.link).font(.footnote).foregroundStyle(Color.friendsMuted)
                            Text(Brand.links + "/c/" + found.public_name).font(.body).foregroundStyle(Color.friendsText).lineLimit(1).textSelection(.enabled)
                        }.padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !found.sections.isEmpty {
                        ProfileGroup(found.member ? Strings.Space.inside : Strings.Space.whatsInside) {
                            ForEach(found.sections) { section in
                                if section.id != found.sections.first?.id { ProfileDivider(inset: 64) }
                                row(section)
                            }
                        }
                    }
                    if !found.member, let store = tab.store, store.spaceReportsSupported {
                        ProfileGroup { CommunityReportMenu(store: store, target: .space(found.space_id)) }
                    }
                }.padding(.horizontal, 16)
            }.padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background(Color(uiColor: .appBackground).ignoresSafeArea())
    }

    /// The community's photo, name and who is on: someone deciding to join reads who they are joining.
    private func header(_ found: SpacePreview) -> some View {
        VStack(spacing: 4) {
            CommunityAvatar(url: tab.photo(found.space_id, found.photo), title: found.title, id: found.space_id, size: 120)
                .shadow(color: .black.opacity(tab.dark ? 0.25 : 0.1), radius: 14, y: 4).padding(.bottom, 10)
            Text(found.title).font(.largeTitle.bold()).foregroundStyle(Color.friendsText).multilineTextAlignment(.center)
                .lineLimit(2).minimumScaleFactor(0.6).padding(.horizontal, 24)
            HStack(spacing: 5) {
                if let online = found.online, online > 0, online < found.member_count {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text(Strings.Space.onlineMembers(CommunitiesPresentation.number(online), CommunitiesPresentation.members(found.member_count)))
                } else {
                    Text(CommunitiesPresentation.members(found.member_count))
                }
            }.font(.subheadline).foregroundStyle(Color.friendsMuted)
        }
        .frame(maxWidth: .infinity).padding(.top, 4)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    /// The categories community templates make (the server's code `category_chats`, `category_voice`), in every
    /// language the server writes them.
    private static let templateCategories: Set<String> = ["Чаты", "Голосовые комнаты", "Chats", "Voice rooms"]

    /// A chat or a room as the page lists it, without its messages: they open once one has joined.
    private func row(_ section: SpacePreviewSection) -> some View {
        let (emoji, name) = CommunityKit.split(section.name)
        let note = section.isVoice ? (section.voice_people > 0 ? Strings.Space.thereNow(PairxChatController.members(section.voice_people)) : Strings.Space.voiceRoom)
            : section.kind == "feed" ? Strings.Space.feed
            // A category says something only beyond the templates' own («Чаты», «Voice rooms»): the server names them in
            // the language of the community's creator.
            : section.category.flatMap { Self.templateCategories.contains($0) ? nil : Strings.Space.chatIn($0) } ?? Strings.Space.chat
        return HStack(spacing: 12) {
            ChatIcon(id: section.id, kind: section.kind, emoji: emoji, live: section.voice_people > 0, size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.body.weight(.medium)).foregroundStyle(Color.friendsText).lineLimit(1)
                Text(note).font(.footnote).foregroundStyle(section.isVoice && section.voice_people > 0 ? ChatIcon.liveColors.1 : Color.friendsMuted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52)
        .accessibilityElement(children: .combine)
    }
    private func join() {
        guard let store = tab.store else { return }
        busy = true; error = ""
        Task {
            do { let space = try await store.joinSpace(name); busy = false; tab.replace(with: .page(space.id)) }
            catch { busy = false; self.error = (error as? ChatError)?.message ?? Strings.Space.joinFailed }
        }
    }
}

/// «Пожаловаться» on a community or one of its members: the same reasons as for a chat, in the system's menu.
struct CommunityReportMenu: View {
    let store: ChatStore
    let target: ReportTarget
    /// A row of a profile's group; in a system list the list draws the row.
    var row = true
    var body: some View {
        if row { menu.buttonStyle(PeerRowPress()) } else { menu }
    }
    private var menu: some View {
        Menu {
            ForEach(PairxChatController.reportReasons, id: \.id) { reason in
                Button(reason.title) { if let r = ReportReason(rawValue: reason.id) { store.report(target, reason: r) } }
            }
        } label: {
            if row { PeerTextLabel(title: Strings.Chat.report, color: .red) }
            else { Text(Strings.Chat.report).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }
        }
    }
}

/// A card over a community's chats: the system's glass on iOS 26, tinted when it says something (people talking); the
/// app's surface before it.
private struct CommunityCard: ViewModifier {
    var tint: Color? = nil
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        if #available(iOS 26.0, *) {
            content.glassEffect(tint.map { .regular.tint($0.opacity(0.22)) } ?? .regular, in: shape)
        } else {
            content.background(tint.map { AnyShapeStyle($0.opacity(0.14)) } ?? AnyShapeStyle(Color.friendsSurface), in: shape)
        }
    }
}

/// A capsule of prominent glass in `tint` (a label inside a card's own button).
private struct CommunityCapsule: ViewModifier {
    let tint: Color
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.glassEffect(.regular.tint(tint), in: Capsule()) }
        else { content.background(tint, in: Capsule()) }
    }
}

/// A button of the system's prominent glass in `tint`.
private struct CommunityProminent: ViewModifier {
    let tint: Color
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.buttonStyle(.glassProminent).tint(tint) }
        else { content.buttonStyle(.borderedProminent).tint(tint).buttonBorderShape(.capsule) }
    }
}

extension View {
    /// A card's row of the list: no background or line of the list's own, the card's margins.
    fileprivate func cardRow() -> some View {
        listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
    }
}

/// «Вступить» on the system's prominent glass (iOS 26), a filled capsule before it.
private struct PreviewJoinStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) { content.buttonStyle(.glassProminent).tint(Color.friendsAccentFill).controlSize(.large) }
        else { content.buttonStyle(.borderedProminent).tint(Color.friendsAccentFill).buttonBorderShape(.capsule).controlSize(.large) }
    }
}

/// «Новое сообщество» in one page: its photo, name, a few words about it, and who may join — by an invite link only, or anyone by
/// its public name `zeyt.me/c/<имя>`. No template to pick first: it starts with one general chat, the rest is
/// added on its page. «Создать» waits for a name; leaving with something typed asks first.
struct CreateCommunityView: View {
    let tab: CommunitiesPresentation
    @State private var title = ""
    @State private var about = ""
    @State private var open = false
    @State private var name = ""
    @State private var busy = false
    @State private var error = ""
    @State private var discarding = false
    /// The photo chosen here, sent once the community exists, as a group's is.
    @State private var photo: Data?
    @State private var picking = false
    /// One request id for this page: «Создать» pressed again after a lost answer makes one community, not two.
    @State private var requestID = ChatIDs.messageKey()
    @FocusState private var focused: Bool
    private var valid: Bool { (1...128).contains(title.trimmingCharacters(in: .whitespacesAndNewlines).count) && (!open || SpaceName.valid(name)) }
    private var typed: Bool { !busy && (photo != nil || !(title + about + name).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }

    var body: some View {
        Form { Group {
            // Its photo first, optional, then the name beside it in the mind.
            Section {
                HStack {
                    Spacer()
                    Button { picking = true } label: {
                        VStack(spacing: 8) {
                            Group {
                                if let photo, let image = UIImage(data: photo) {
                                    Image(uiImage: image).resizable().scaledToFill()
                                } else {
                                    Image(systemName: "camera.fill").font(.system(size: 30, weight: .semibold)).foregroundStyle(Color.friendsAccent)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.friendsAccent.opacity(0.12))
                                }
                            }
                            .frame(width: 88, height: 88).clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                            Text(photo == nil ? Strings.Space.addPhoto : Strings.Space.changePhoto).font(.subheadline.weight(.medium)).multilineTextAlignment(.center).foregroundStyle(Color.friendsAccent)
                        }
                    }
                    .buttonStyle(.plain).accessibilityLabel(photo == nil ? Strings.Space.addPhotoLabel : Strings.Space.changePhotoLabel)
                    Spacer()
                }
            }.listRowBackground(Color.clear)
            Section {
                TextField(Strings.Space.titleExample, text: $title).focused($focused)
                    .onChange(of: title) { value in if value.count > 128 { title = String(value.prefix(128)) } }
            } header: { Text(Strings.Space.nameSection) } footer: { Text(Strings.Space.oneChatNote) }
            Section { TextField(Strings.Space.aboutPlaceholder, text: $about, axis: .vertical).lineLimit(3...6)
                .onChange(of: about) { value in if value.count > 255 { about = String(value.prefix(255)) } }
            } header: { Text(Strings.Space.description) } footer: { Text(Strings.Space.descriptionOptional) }
            Section {
                choice(false, Strings.Space.private, Strings.Space.privateNote, "lock.fill")
                choice(true, Strings.Space.public, Strings.Space.publicNote, "globe")
            } header: { Text(Strings.Space.whoCanJoin) }
            if open {
                Section {
                    TextField("cyberclub", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable)
                        .onChange(of: name) { value in let clean = String(value.lowercased().prefix(32)); if clean != value { name = clean } }
                } header: { Text(Strings.Space.searchName) } footer: {
                    Text(name.isEmpty || SpaceName.valid(name) ? Strings.Space.handleAddress(name.isEmpty ? Strings.Space.handlePlaceholder : name)
                         : Strings.Space.handleRule)
                }
            }
            if !error.isEmpty { Section { Text(error).foregroundStyle(Color.friendsMuted) } }
        }.pairxRows() }
        // The one thing to do here, where a thumb finds it, as on Apple's own setup screens.
        // On the page's own background: the form scrolls under it, never shows through it; until a name is typed it is a pale
        // blue, not the system's see-through grey over the text.
        .safeAreaInset(edge: .bottom) {
            Button { create() } label: {
                Text(busy ? Strings.Space.creating : Strings.Empty.createCommunity).font(.headline).foregroundStyle(Color.friendsOnAccentFill).multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Color.friendsAccentFill.opacity(valid ? 1 : 0.4), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!valid || busy)
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
            .background(Color.friendsBackground.ignoresSafeArea(edges: .bottom))
        }
        .navigationTitle(Strings.Space.new).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .toolbar {
            // A sheet over the chats: «Отмена» closes it, asking first when something is typed.
            ToolbarItem(placement: .cancellationAction) {
                Button(Strings.Common.cancel) { if typed { discarding = true } else { tab.closeCreate?() } }
            }
        }
        .framedPhotoPicker(isPresented: $picking, failed: { error = Strings.Group.photoOpenFailed }) { photo = $0 }
        .confirmationDialog(Strings.Space.discardQuestion, isPresented: $discarding, titleVisibility: .visible) {
            Button(Strings.Space.discard, role: .destructive) { tab.closeCreate?() }
        } message: { Text(Strings.Space.discardNote) }
        .onAppear { if title.isEmpty { focused = true } }
        .interactiveDismissDisabled(typed)
    }

    /// «Закрытое» or «Открытое», each said in a sentence: a picker of two bare words explains nothing.
    private func choice(_ value: Bool, _ title: String, _ text: String, _ icon: String) -> some View {
        Button { withAnimation { open = value } } label: {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.body.weight(.semibold)).foregroundStyle(Color.friendsAccent).frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color.friendsText)
                    Text(text).font(.footnote).foregroundStyle(Color.friendsMuted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: open == value ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(open == value ? Color.friendsAccent : Color.friendsMuted)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title). \(text)").accessibilityAddTraits(open == value ? [.isButton, .isSelected] : .isButton)
    }

    private func create() {
        guard valid, !busy, let store = tab.store else { return }
        busy = true; error = ""
        Task {
            do {
                let space = try await store.createSpace(template: "empty", title: title.trimmingCharacters(in: .whitespacesAndNewlines), about: about,
                                                        publicName: open ? name : nil, photo: photo, requestID: requestID)
                busy = false
                tab.replace(with: .page(space.id, fresh: true))
            } catch {
                busy = false
                self.error = (error as? ChatError)?.message ?? Strings.Space.createFailedCheck
            }
        }
    }
}

/// «Пригласить»: nobody is added to a community; the people chosen get its invitation
/// in their personal chats with me, a card they join or close. People already in it are skipped by the server. The link
/// itself still goes anywhere through «Поделиться ссылкой…».
struct CommunityInviteSheet: View {
    let session: ChatSession
    @ObservedObject var model: CommunityModel
    let title: String
    let close: () -> Void

    var body: some View {
        GroupMemberPicker(session: session, title: Strings.Space.invite, action: Strings.SpaceInvite.send,
                          extra: (Strings.SpaceInvite.shareLink, "link", { CommunityKit.invite(model, title: title) })) { people in
            close()
            let space = model.id
            model.act(Strings.SpaceInvite.sendFailed) { store in
                let result = try await store.inviteToSpace(space, people: people.map(\.id))
                // After the sheet has gone: the notice belongs to the page under it.
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard let top = AppsRuntime.topController() else { return }
                // Sent to everyone chosen; to some (others take no messages from me); to nobody new (all in or invited).
                let notice = !result.refused.isEmpty ? Strings.SpaceInvite.someRefused : result.sent.isEmpty ? Strings.SpaceInvite.nobodyNew : Strings.SpaceInvite.sent
                PhotoToast.show(notice, symbol: result.sent.isEmpty && result.refused.isEmpty ? "checkmark.circle" : "paperplane.fill",
                                in: top.view, above: top.view.safeAreaInsets.bottom + 12)
            }
        }
        // «Поделиться ссылкой…» that failed: said over this sheet, not on the page under it.
        .failures(model)
    }
}
