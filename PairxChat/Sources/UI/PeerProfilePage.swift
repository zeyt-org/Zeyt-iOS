import SwiftUI
import UIKit

/// What the person's page shows: the snapshot from its host, their stories, and a preview of the chat's shared things —
/// the last few photos and the newest of each other kind — read on its own, so the chat's list (`chat.media`, one kind
/// at a time) stays the shared-things page's.
@MainActor final class PeerProfileModel: ObservableObject {
    @Published var snapshot: PairxProfileSnapshot?
    @Published var highlights: [StoryHighlight] = []
    @Published var ring: StoryRing?
    /// The newest photos and videos, newest first.
    @Published private(set) var thumbs: [PairxMessage] = []
    /// The newest file, voice message, link and app, by kind.
    @Published private(set) var latest: [String: PairxMessage] = [:]
    /// Kinds whose preview has come; a kind missing here is still loading or failed (its tile then says nothing).
    @Published private(set) var loaded: Set<String> = []
    @Published var copied = false
    /// Opened from the person's own chat: «Написать» would only go back to it, so the cover has the calls instead.
    @Published var fromChat = false
    /// The day they joined and their description (`account/profile`), under the name; nil while read or for a bot.
    @Published private(set) var details: ProfileDetails?
    @Published private(set) var detailsFailed = false
    private var detailsAccount: String?
    /// Read since the page opened; what it opened with is from the last time.
    private var detailsFresh = false
    private var detailsLoad: Task<Void, Never>?

    var emit: (_ action: String, _ id: String, _ text: String) -> Void = { _, _, _ in }
    var openShared: (String) -> Void = { _ in }
    /// A photo or video of the preview, opened in the viewer over the page.
    var openPhoto: (PairxMessage) -> Void = { _ in }
    /// The ground is the layer's (ProfileOverChat), so the page itself has none.
    var overChat = false
    /// The photo the viewer holds now: its tile stands empty.
    @Published var hiddenPhoto: String?
    /// Where the preview's tiles are and what they show, for the viewer's flight out of one and back.
    private let tiles = NSMapTable<NSString, PeerThumbTile>.strongToWeakObjects()
    func register(_ tile: PeerThumbTile, for id: String) { tiles.setObject(tile, forKey: id as NSString) }
    func tile(_ id: String) -> PeerThumbTile? { tiles.object(forKey: id as NSString).flatMap { $0.id == id ? $0 : nil } }
    var confirmBlock: () -> Void = {}
    var confirmRemove: (String) -> Void = { _ in }
    /// Where the contact button is, in the window: its confirmation sheet points at it.
    var friendAnchor: CGRect = .null
    var chooseAutoDelete: () -> Void = {}
    var openAvatar: () -> Void = {}
    /// The name has scrolled under the system bar (true) or come back out (false).
    var titleShown: (Bool) -> Void = { _ in }

    /// The conversation the preview belongs to; a newer request replaces an older one.
    private var previewFor = ""
    private var generation = 0

    /// Read again when the page opens on another chat, when the chat connects, or when asked (back from the shared page).
    func refreshShared(previous: PairxProfileSnapshot?, force: Bool = false) {
        guard let chat = snapshot?.chat, chat.mediaSupported else { return }
        let reconnected = previous?.chat?.connected == false && chat.connected
        guard force || previewFor != chat.conversation || reconnected else { return }
        let another = previewFor != chat.conversation
        if another { thumbs = []; latest = [:]; loaded = [] }
        previewFor = chat.conversation
        guard let session = ChatRuntime.shared.session, session.store.account == snapshot?.account else { return }
        let store = session.store
        guard let conversation = store.selected?.id == chat.conversation ? store.selected : store.conversations.first(where: { $0.id == chat.conversation }) else { return }
        var kinds: [MediaCategory] = [.media, .files, .voice]
        if chat.links == true { kinds.append(.links) }
        if chat.apps == true { kinds.append(.apps) }
        // The page opens with what was shared when it was last read; a protected chat's is not kept.
        if another, !conversation.isProtected {
            for kind in kinds {
                let known = store.knownMedia(conversation.id, category: kind)
                if !known.isEmpty { show(known, kind, in: conversation, session) }
            }
        }
        generation += 1
        let mine = generation
        guard chat.connected else { return }
        for kind in kinds {
            Task { [weak self] in
                guard let page = try? await store.conversationMedia(conversation.id, category: kind) else { return }
                guard let self, mine == self.generation else { return }
                self.show(page.messages, kind, in: conversation, session)
            }
        }
    }
    private func show(_ messages: [Message], _ kind: MediaCategory, in conversation: Conversation, _ session: ChatSession) {
        let store = session.store
        let items = messages.filter { $0.conversation_id == conversation.id }.prefix(kind == .media ? 6 : 1).map {
            ChatViewStateBuilder.message($0, in: conversation, selfID: store.selfID, origin: store.media?.origin, account: store.account,
                                         demoURL: session.demoAttachment($0), demoPoster: session.demoPoster($0))
        }
        // The same things read again draw nothing anew.
        if kind == .media { if thumbs != items { thumbs = items } } else if latest[kind.rawValue] != items.first { latest[kind.rawValue] = items.first }
        if !loaded.contains(kind.rawValue) { loaded.insert(kind.rawValue) }
    }

    /// Whose details the page shows: the person's Zeyt account; none for my notes or a bot. The demonstration has its own.
    func refreshDetails(force: Bool = false) {
        let s = snapshot
        guard let session = ChatRuntime.shared.session, session.store.account == s?.account else { return }
        // The demonstration's people have no Zeyt account: their chat id stands in, as on Android.
        let account = s.flatMap { s -> String? in
            if s.saved == true || s.bot != nil { return nil }
            if !s.peer.isEmpty { return s.peer }
            return session.config.preview ? s.user.flatMap { $0.isEmpty ? nil : $0 } : nil
        }
        if account != detailsAccount || force {
            detailsLoad?.cancel(); detailsLoad = nil
            detailsAccount = account
            details = account != nil && session.config.preview ? .demo : account.flatMap { session.store.memory.recall("details:" + $0) }
            detailsFailed = false; detailsFresh = false
        }
        guard let account, !detailsFresh, detailsLoad == nil, let bridge = session.bridge else { return }
        detailsLoad = Task { [weak self] in
            let result: Result<ProfileDetails, Error>
            do { result = .success(try await bridge.profile(account: account)) } catch { result = .failure(error) }
            guard let self, !Task.isCancelled, self.detailsAccount == account else { return }
            self.detailsLoad = nil
            switch result {
            case .success(let value): self.details = value; self.detailsFresh = true; session.store.memory.keep(value, "details:" + account)
            case .failure(let error):
                // No such account (deleted, never joined): nothing to say, and nothing failed.
                if case ChatError.ticket(code: 404, _)? = error as? ChatError { self.detailsFailed = false; self.details = nil; self.detailsFresh = true } else { self.detailsFailed = self.details == nil }
            }
        }
    }

    func copy(_ value: String) {
        UIPasteboard.general.string = value
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation { copied = true }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            withAnimation { self?.copied = false }
        }
    }
}

/// The person as my profile shows me: the photo, the name, how to reach them and the day they joined, then
/// «Актуальное», what they wrote about themselves, what the chat shares, the chat's own settings, and last, in red,
/// what ends or limits it. Nothing is hidden behind a «⋯» menu.
struct PeerProfilePage: View {
    @ObservedObject var model: PeerProfileModel
    /// Their avatar without a photo takes the colour the person chose (AvatarColors).
    @ObservedObject private var colors = AvatarColors.shared
    /// «Код безопасности» (UI/Keys/KeysSafety.swift) is open.
    @State private var safetyOpen = false
    /// Where the card's and the bar's lower edges are on the screen, kept out of the view's state, as on my profile:
    /// only `overCover` is state, and it changes twice a scroll.
    private final class Edges { var cover: CGFloat = .greatestFiniteMagnitude; var header: CGFloat = 0 }
    @State private var edges = Edges()
    @State private var overCover = true

    var body: some View {
        if let s = model.snapshot {
            page(s).environment(\.colorScheme, s.dark ? .dark : .light)
        } else {
            Color(uiColor: .appBackground).ignoresSafeArea()
        }
    }

    private var muted: Color { Color(uiColor: .pairxMuted) }
    private var accent: Color { Color(uiColor: .pairxAccent) }
    private var text: Color { Color(uiColor: .pairxText) }
    private func ready(_ chat: PairxProfileSnapshot.Chat) -> Bool { chat.connected && !chat.busy }

    private func page(_ s: PairxProfileSnapshot) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 0) {
                    cover(s)
                    if !model.highlights.isEmpty, let kit = ChatRuntime.shared.session?.stories, let user = s.user {
                        HighlightsStrip(kit: kit, user: user, highlights: model.highlights, own: false, inset: 16).padding(.top, 6)
                    }
                // Their colour behind the photo and the name, as on my profile; not behind «Заметки».
                }.profileBackdrop(margin: 0) {
                    if s.saved != true { ProfileBackdrop(seed: UIAvatarView.colorSeed(id: s.user, name: s.name), dark: s.dark) }
                }
                VStack(alignment: .leading, spacing: 22) {
                    if !s.notice.isEmpty { Text(s.notice).dashboardNote().frame(maxWidth: .infinity).multilineTextAlignment(.center).accessibilityAddTraits(.updatesFrequently) }
                    if let bot = s.bot { botPage(bot, chat: s.chat) }
                    else {
                        if let note = s.note, !note.isEmpty { about(note, title: Strings.Contacts.note) }
                        ProfileInfoCard(details: model.details, failed: model.detailsFailed, bio: s.bio) { model.refreshDetails(force: true) }
                    }
                    if let chat = s.chat, chat.mediaSupported { shared(chat) }
                    if let chat = s.chat, chat.preferences, s.saved != true { settings(chat) }
                    encryption(s)
                    safety(s)
                    if s.bot == nil { ProfileJoinedNote(details: model.details) }
                }.padding(.horizontal, 16)
            }.padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background((model.overChat ? Color.clear : Color(uiColor: .appBackground)).ignoresSafeArea())
        // The system bar's lower edge: the top of the page's safe area.
        .background(GeometryReader { geometry in
            ProfileEdgeReader(value: geometry.frame(in: .global).minY + geometry.safeAreaInsets.top) { edges.header = $0; edgesMoved() }
        }.allowsHitTesting(false).accessibilityHidden(true))
    }

    // MARK: Bar

    /// The name goes into the system bar once the card has scrolled under it.
    private func edgesMoved() {
        let over = edges.cover - 56 > edges.header
        if over != overCover { overCover = over; model.titleShown(!over) }
    }

    // MARK: Cover

    /// As my profile's card, on the page itself (no coloured cover, as on Android): the photo, the name,
    /// @username, the day they joined, their description and how to reach them.
    private func cover(_ s: PairxProfileSnapshot) -> some View {
        let seed = UIAvatarView.colorSeed(id: s.user, name: s.name)
        return VStack(spacing: 4) {
            avatar(s, seed: seed).padding(.bottom, 10)
            HStack(spacing: 4) {
                Text(s.name).font(.largeTitle.bold()).foregroundStyle(text).multilineTextAlignment(.center)
                    .lineLimit(2).minimumScaleFactor(0.6)
                if s.bot?.official == true {
                    Image(uiImage: OfficialMark.image(pointSize: 22) ?? UIImage())
                        .accessibilityLabel(Strings.Bots.officialMark)
                }
            }.padding(.horizontal, 24).accessibilityAddTraits(.isHeader)
            details(s)
            actions(s).padding(.top, 16).padding(.horizontal, 16)
        }.frame(maxWidth: .infinity).padding(.top, 4)
            .background(GeometryReader { geometry in
                ProfileEdgeReader(value: geometry.frame(in: .global).maxY) { edges.cover = $0; edgesMoved() }
            }.allowsHitTesting(false).accessibilityHidden(true))
    }

    private func avatar(_ s: PairxProfileSnapshot, seed: Int) -> some View {
        Button { model.openAvatar() } label: {
            Group {
                if s.saved == true {
                    let tone = UIAvatarView.systemTone
                    Image(uiImage: NotesGlyph.image(side: 56)).renderingMode(.template).foregroundStyle(Color(uiColor: tone.ink))
                        .frame(width: 120, height: 120).background(Color(uiColor: tone.fill)).clipShape(Circle())
                } else {
                    PersonalAvatarImage(value: s.avatar_url, name: s.name, size: 120, seed: seed)
                }
            }
            .shadow(color: .black.opacity(s.dark ? 0.25 : 0.1), radius: 14, y: 4)
            .overlay { if let ring = model.ring { StoryRingCircle(ring: ring).padding(-6) } }
            .frame(width: 128, height: 128)
        // Not `.disabled`: a disabled button is drawn dimmed, and the initials would look faded.
        }.buttonStyle(.plain).allowsHitTesting(s.saved != true && (model.ring != nil || s.avatar_url != nil))
            .accessibilityLabel(Strings.Profile.photo)
    }

    /// Under the large personal name: small «Имя в Zeyt: …» (when a personal name overrides a visible public name) and `@username`.
    @ViewBuilder private func details(_ s: PairxProfileSnapshot) -> some View {
        let relation: String? = s.saved == true ? nil : s.bot.map { $0.official ? Strings.Bots.pageOfficial : Strings.Bots.pageBadge }
        let appName: String? = {
            guard s.saved != true, s.bot == nil, let custom = s.customName, !custom.isEmpty,
                  let pub = s.publicName, !pub.isEmpty, pub != s.name else { return nil }
            return pub
        }()
        // Someone who hides their name from me is already called by the username: it is not said twice.
        let username = s.username.flatMap { "@" + $0 == s.name ? nil : $0 }
        if s.saved == true {
            Text(s.status).font(.subheadline).foregroundStyle(muted).lineLimit(1)
        } else if appName != nil || username != nil || relation != nil {
            VStack(spacing: 4) {
                if let appName {
                    Text(Strings.Contacts.nameInApp(appName))
                        .font(.subheadline)
                        .foregroundStyle(muted)
                        .lineLimit(1)
                        .multilineTextAlignment(.center)
                }
                if username != nil || relation != nil {
                    HStack(spacing: 0) {
                        if let username {
                            Button { model.copy("@" + username) } label: {
                                Text(model.copied ? Strings.Invite.copied : "@" + username).font(.subheadline.weight(.medium)).contentTransition(.opacity)
                            }.dashboardGlass().controlSize(.small).accessibilityHint(Strings.Settings.copiesUsername)
                        }
                        if let relation { Text((username == nil ? "" : " · ") + relation).foregroundStyle(muted) }
                    }.font(.subheadline).lineLimit(1)
                }
            }.padding(.horizontal, 24).padding(.top, 2)
        }
    }

    /// Write and call, as my profile's own actions, and the one-way contact button.
    @ViewBuilder private func actions(_ s: PairxProfileSnapshot) -> some View {
        let message = s.canMessage && s.saved != true && !model.fromChat
        // Nobody answers a bot's phone.
        let call = s.chat?.calls == true && s.bot == nil
        let friend = s.friendActions
        // From the chat: its search, the header having given its button up, as Messages' details.
        let search = model.fromChat
        if message || call || friend || search {
            ProfileActionRow {
                if message { action(Strings.Profile.message, "message.fill") { model.emit("message", "", "") } }
                if call {
                    action(Strings.Profile.callAction, "phone.fill") { model.emit("call", "", "audio") }
                    action(Strings.Profile.videoAction, "video.fill") { model.emit("call", "", "video") }
                }
                if search { action(Strings.ChatList.search, "magnifyingglass") { model.emit("searchChat", "", "") } }
                if friend {
                    friendAction(s).disabled(s.busy).background(GeometryReader { geometry in
                        Color.clear.onAppear { model.friendAnchor = geometry.frame(in: .global) }
                            .onChange(of: geometry.frame(in: .global)) { model.friendAnchor = $0 }
                    })
                }
            }
        }
    }
    private func action(_ title: String, _ icon: String, run: @escaping () -> Void) -> some View {
        ProfileCircleAction(title: title, run: run) { Image(systemName: icon).font(.system(size: 21)) }
    }

    /// One-way contact toggle: adds immediately, removes with confirmation (personal name and note stay).
    private func friendAction(_ s: PairxProfileSnapshot) -> some View {
        if s.friend == "friend" {
            return action(Strings.Profile.friendStateFriends, "person.fill.checkmark") { model.confirmRemove(Strings.Profile.removeFriend) }
        }
        return action(Strings.Profile.addFriend, "person.fill.badge.plus") { model.emit("addFriend", "", "") }
    }

    // MARK: About

    private func about(_ bio: String, title: String = Strings.Profile.bio) -> some View {
        ProfileGroup {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.footnote).foregroundStyle(muted)
                Text(bio).font(.body).foregroundStyle(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Shared in the chat

    /// The kinds after «Медиа», two to a row like my profile's tiles (one at the largest text sizes).
    private func kinds(_ chat: PairxProfileSnapshot.Chat) -> [(id: String, title: String, icon: String)] {
        var all: [(id: String, title: String, icon: String)] = [("files", Strings.Profile.paneFiles, "doc"), ("voice", Strings.Profile.paneVoice, "waveform")]
        if chat.links == true { all.append(("links", Strings.Profile.paneLinks, "link")) }
        if chat.apps == true { all.append(("apps", Strings.ChatList.sectionApps, "pairx.apps")) }
        return all
    }

    /// As the details of a chat in Messages: the latest photos and videos as a 3×2 grid under a title
    /// with «Все», then a row only for each kind that has something, its newest thing as the value. Nothing shared: no
    /// block at all, rather than rows of «Пока нет».
    @ViewBuilder private func shared(_ chat: PairxProfileSnapshot.Chat) -> some View {
        let others = kinds(chat).filter { model.latest[$0.id] != nil }
        let photos = Array(model.thumbs.prefix(6))
        if !photos.isEmpty || !others.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Group {
                        if #available(iOS 26.0, *) { Text(Strings.Profile.sharedTitle).font(.headline) }
                        else { Text(Strings.Profile.sharedTitle.uppercased()).font(.footnote.weight(.semibold)) }
                    }.foregroundStyle(muted).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    Button(Strings.Common.all) { model.openShared("media") }.font(.body).foregroundStyle(accent).buttonStyle(PeerRowPress())
                }.padding(.horizontal, 16)
                if !photos.isEmpty {
                    // One card of photos with hairline gaps, always full to its edges: one wide, two halves, or whole rows
                    // of three; the rest is behind «Все».
                    let shown = photos.count > 3 && photos.count < 6 ? Array(photos.prefix(3)) : photos
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 1), count: min(3, shown.count)), spacing: 1) {
                        ForEach(shown, id: \.id) { photo in
                            Button { model.openPhoto(photo) } label: {
                                Color.clear.aspectRatio(shown.count == 1 ? 1.5 : 1, contentMode: .fit)
                                    .overlay { PeerThumb(message: photo, model: model, radius: shown.count == 1 ? 22 : 0) }.clipped()
                                    .contentShape(Rectangle())
                            }.buttonStyle(PeerRowPress())
                                .opacity(model.hiddenPhoto == photo.id ? 0 : 1)
                                .accessibilityLabel(photo.media?.kind == "video" ? Strings.Media.videoOn(GroupMediaLoader.day(photo.created_at))
                                                    : Strings.Media.photoOn(GroupMediaLoader.day(photo.created_at)))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                if !others.isEmpty {
                    ProfileGroup {
                        ForEach(Array(others.enumerated()), id: \.element.id) { index, kind in
                            if index > 0 { ProfileDivider() }
                            ProfileRow(icon: kind.icon, tint: accent, title: kind.title, value: detail(kind.id), plain: true) { model.openShared(kind.id) }
                        }
                    }
                }
            }
        }
    }

    /// The newest thing of a kind, as a tile of my profile says what waits inside: a file's name, a voice message's
    /// length and day, a link's site, an app's name.
    private func detail(_ kind: String) -> String {
        guard model.loaded.contains(kind) else { return " " }
        guard let m = model.latest[kind] else { return Strings.Profile.nothingYet }
        switch kind {
        case "files": return m.media?.name ?? Strings.Chat.previewFile
        case "voice":
            let day = Date.formatter("d MMM").string(from: Date(timeIntervalSince1970: m.created_at))
            guard let seconds = m.media?.metadata?.duration.map({ Int($0.rounded()) }) else { return day }
            return String(format: "%d:%02d", seconds / 60, seconds % 60) + " · " + day
        case "links": return SharedLink.of(card: m.link_preview, entities: m.entities, text: m.text, forward: m.forward_text)?.shown ?? ""
        case "apps": return m.app?.name ?? ""
        default: return ""
        }
    }

    // MARK: A bot

    /// What a bot's page has instead of a person's: what it does, its commands (a tap
    /// sends one into its chat) and whether it may be asked from other chats.
    @ViewBuilder private func botPage(_ bot: PairxProfileSnapshot.Bot, chat: PairxProfileSnapshot.Chat?) -> some View {
        if let about = bot.about { self.about(about, title: Strings.Bots.pageAbout) }
        if !bot.commands.isEmpty {
            ProfileGroup(Strings.Bots.pageCommands) {
                ForEach(Array(bot.commands.prefix(30).enumerated()), id: \.element.command) { index, command in
                    if index > 0 { ProfileDivider(inset: 16) }
                    Button { model.emit("botCommand", "", command.command) } label: {
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("/" + command.command).font(.body.weight(.medium)).foregroundStyle(accent)
                                if !command.description.isEmpty {
                                    Text(command.description).font(.subheadline).foregroundStyle(muted).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            Spacer(minLength: 8)
                        }.padding(.horizontal, 16).padding(.vertical, 10).frame(minHeight: 52).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(chat?.blocked == true)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        if bot.inline, let allowed = bot.inlineAllowed {
            // What it means that requests are off is said while they are off.
            ProfileGroup(footer: allowed ? "" : Strings.Bots.pageDisallowFooter) {
                ProfileCell {
                    icon("at")
                    Toggle(Strings.Bots.pageAllow, isOn: Binding(get: { allowed }, set: { model.emit("botInline", "", $0 ? "true" : "false") }))
                        .tint(.green)
                }
            }
        }
    }

    // MARK: The chat's settings

    private func settings(_ chat: PairxProfileSnapshot.Chat) -> some View {
        ProfileGroup(Strings.Profile.thisChat) {
            ProfileCell {
                icon("bell")
                Toggle(Strings.Settings.notifications, isOn: Binding(get: { !chat.muted }, set: { model.emit("mute", "", $0 ? "false" : "true") }))
                    .tint(.green)
            }.disabled(!ready(chat))
            ProfileDivider()
            ProfileCell {
                icon("pin")
                Toggle(Strings.Profile.pinChat, isOn: Binding(get: { chat.pinned }, set: { model.emit("pin", "", $0 ? "true" : "false") }))
                    .tint(.green)
            }.disabled(!ready(chat))
            if chat.autoDeleteSupported == true {
                ProfileDivider()
                let timer = chat.autoDelete ?? 0
                ProfileRow(icon: "timer", tint: accent, title: Strings.Profile.autoDelete, value: timer > 0 ? AutoDelete.title(timer) : Strings.Profile.autoDeleteOff, plain: true) {
                    model.chooseAutoDelete()
                }.disabled(!ready(chat))
            }
        }
    }
    private func icon(_ name: String) -> some View {
        PairxGlyph.image(name, size: 19, weight: .regular).foregroundStyle(accent).frame(width: 30, height: 30).accessibilityHidden(true)
    }

    // MARK: End-to-end encryption

    /// «Код безопасности» once this device is confirmed; the person is told by their account id.
    @ViewBuilder private func encryption(_ s: PairxProfileSnapshot) -> some View {
        // The demo's people have no account id: a sample one shows the screen.
        let peer = s.peer.isEmpty && AppKeys.shared.store?.isPreview == true ? "demo:" + (s.user ?? s.name) : s.peer
        let confirmed = AppKeys.shared.store.flatMap { $0.phase == .confirmed ? $0 : nil }
        // A bot has no keys of its own to compare.
        let code = s.saved != true && s.bot == nil && !peer.isEmpty && peer != s.account ? confirmed : nil
        if code != nil || s.protected == true {
            ProfileGroup(footer: code != nil ? Strings.Keys.safetyRowNote : "") {
                // «Защищено с …»: a line that says, not a button.
                if s.protected == true {
                    Text(s.protectedSince.map { Strings.Chat.protectedSince(Date(timeIntervalSince1970: $0).formatted(date: .long, time: .omitted)) } ?? Strings.Chat.protectedLabel)
                        .font(.body).foregroundStyle(text).lineLimit(2).minimumScaleFactor(0.85)
                        .padding(.horizontal, 16).padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    if code != nil { ProfileDivider(inset: 16) }
                }
                if code != nil {
                    PeerTextRow(title: Strings.Keys.safetyTitle, color: accent, chevron: true) { safetyOpen = true }
                }
            }
            .sheet(isPresented: $safetyOpen) {
                if let code { KeysSafetySheet(keys: code, peer: peer, name: s.name) { safetyOpen = false } }
            }
        }
    }

    // MARK: Safety

    /// As the contact card ends its page: each action a line of red text on its own group.
    @ViewBuilder private func safety(_ s: PairxProfileSnapshot) -> some View {
        let chat = s.saved == true ? nil : s.chat
        if let chat, chat.reports {
            ProfileGroup {
                Menu {
                    ForEach([("spam", Strings.Chat.reportSpam), ("abuse", Strings.Chat.reportAbuse), ("illegal", Strings.Chat.reportIllegal), ("other", Strings.Chat.reportOther)], id: \.0) { reason in
                        Button(reason.1) { model.emit("report", "", reason.0) }
                    }
                } label: { PeerTextLabel(title: Strings.Chat.report, color: .red) }
                    .buttonStyle(.plain).disabled(!ready(chat))
            }
        }
        if let chat {
            let stop = s.bot != nil ? (chat.blocked ? Strings.Bots.pageRestart : Strings.Bots.pageStop) : (chat.blocked ? Strings.Chat.unblock : Strings.Chat.block)
            ProfileGroup { PeerTextRow(title: stop, color: chat.blocked ? accent : .red) { model.confirmBlock() } }.disabled(!ready(chat))
        }
    }
}

/// A row of plain text, as the contact card's actions: no icon, the colour says what it does.
struct PeerTextLabel: View {
    let title: String
    let color: Color
    var chevron = false
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.body).foregroundStyle(color).lineLimit(2)
            Spacer(minLength: 8)
            if chevron { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color(uiColor: .pairxMuted).opacity(0.6)) }
        }.padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: 52).contentShape(Rectangle())
    }
}
struct PeerTextRow: View {
    let title: String
    let color: Color
    var chevron = false
    let action: () -> Void
    var body: some View {
        Button { ScreenFront.tap(action) } label: { PeerTextLabel(title: title, color: color, chevron: chevron) }.buttonStyle(PeerRowPress())
    }
}
/// A row dims under the finger, as the system lists' rows do; it does not shrink like a tile.
struct PeerRowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(configuration.isPressed ? 0.55 : 1) }
}

/// A photo or video of the chat in the «Медиа» tile, through the chat's media session like the grid's.
private struct PeerThumb: View {
    let message: PairxMessage
    let model: PeerProfileModel
    let radius: CGFloat
    @State private var image: UIImage?
    private var address: String? { message.attachment_thumb_url ?? (message.photo_id != nil ? message.attachment_url : nil) }
    var body: some View {
        Rectangle().fill(Color(uiColor: .pairxSurface))
            .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
            .overlay(alignment: .bottomTrailing) {
                if message.media?.kind == "video", let seconds = message.media?.metadata?.duration.map({ Int($0.rounded()) }) {
                    Text(String(format: "%d:%02d", seconds / 60, seconds % 60)).font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.6), radius: 2).padding(.trailing, 7).padding(.bottom, 5)
                }
            }
            .clipped()
            .background { PeerThumbAnchor(id: message.id, image: image, radius: radius, model: model) }
            .task(id: address) { image = await GroupMediaLoader.image(address) }
    }
}

/// The place of a preview tile on screen and its picture: the photo viewer flies out of a UIKit view.
final class PeerThumbTile: UIView {
    fileprivate(set) var radius: CGFloat = 0
    fileprivate(set) var id = ""
    fileprivate(set) var image: UIImage?
}
private struct PeerThumbAnchor: UIViewRepresentable {
    let id: String
    let image: UIImage?
    let radius: CGFloat
    let model: PeerProfileModel
    func makeUIView(context: Context) -> PeerThumbTile {
        let view = PeerThumbTile()
        view.isUserInteractionEnabled = false
        return view
    }
    func updateUIView(_ view: PeerThumbTile, context: Context) {
        view.id = id; view.image = image; view.radius = radius
        model.register(view, for: id)
    }
}

/// A photo (a person's, mine, a group's) over the page, as a contact's photo opens: black around it, it zooms with
/// a pinch or a double tap and moves while zoomed; the cross or a pull down closes it. A single tap does nothing.
struct PeerPhotoViewer: View {
    let image: UIImage
    let name: String
    let close: () -> Void
    @State private var pull: CGFloat = 0
    var body: some View {
        ZStack {
            Color.black.opacity(1 - min(0.6, abs(pull) / 400)).ignoresSafeArea()
            ZoomablePhoto(image: image, pull: $pull, close: close).ignoresSafeArea()
                .accessibilityLabel(Strings.Profile.photo)
        }
        .overlay(alignment: .topLeading) {
            Button(action: close) { Image(systemName: "xmark").font(.body.weight(.semibold)).frame(width: 24, height: 30) }
                .dashboardGlass(circle: true).environment(\.colorScheme, .dark).padding(.horizontal, 16).padding(.top, 8)
                .accessibilityLabel(Strings.Common.close)
        }
    }
    /// Shows the photo over whatever is on screen, fading in.
    @MainActor static func present(_ image: UIImage, name: String, from source: UIViewController? = nil) {
        guard let presenter = source ?? ScreenFront.controller else { return }
        presenter.whenFree { [weak presenter] in if let presenter { show(image, name: name, over: presenter) } }
    }
    @MainActor private static func show(_ image: UIImage, name: String, over presenter: UIViewController) {
        // Two quick taps read the photo twice: the second one is not put over the first.
        guard !(presenter is UIHostingController<PeerPhotoViewer>) else { return }
        let viewer = UIHostingController(rootView: PeerPhotoViewer(image: image, name: name) { [weak presenter] in presenter?.dismiss(animated: true) })
        viewer.modalPresentationStyle = .overFullScreen
        viewer.modalTransitionStyle = .crossDissolve
        viewer.view.backgroundColor = .clear
        presenter.present(viewer, animated: true)
    }
    /// The photo as the page has it: inline (`data:`) or by its address.
    static func load(_ value: String) async -> UIImage? {
        var data: Data?
        if value.hasPrefix("data:") { data = Data(base64Encoded: String(value.split(separator: ",", maxSplits: 1).last ?? "")) }
        else if let url = URL(string: value), url.scheme == "https" { data = try? await ServerRoute.shared.send(URLRequest(url: url), { try await URLSession.shared.data(for: $0) }).0 }
        guard let data else { return nil }
        return await UIImage.decodedForDisplay(data)
    }
}

/// The viewer's photo in a scroll view: the system's own zoom and pan, and a vertical pull at rest that closes.
/// The image view is exactly the photo's size and is centred with insets, so no black margin zooms along with it.
private struct ZoomablePhoto: UIViewRepresentable {
    let image: UIImage
    @Binding var pull: CGFloat
    let close: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIScrollView {
        let scroll = Stage()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1; scroll.maximumZoomScale = 4
        scroll.showsVerticalScrollIndicator = false; scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.alwaysBounceVertical = true
        scroll.backgroundColor = .clear
        let view = context.coordinator.photo
        view.image = image; view.contentMode = .scaleAspectFill; view.clipsToBounds = true
        scroll.addSubview(view)
        scroll.laidOut = { [weak coordinator = context.coordinator, weak scroll] in if let scroll { coordinator?.fit(scroll) } }
        let twice = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.twice(_:)))
        twice.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(twice)
        return scroll
    }
    func updateUIView(_ scroll: UIScrollView, context: Context) { context.coordinator.parent = self }
    private final class Stage: UIScrollView {
        var laidOut: () -> Void = {}
        private var size = CGSize.zero
        override func layoutSubviews() {
            super.layoutSubviews()
            if size != bounds.size { size = bounds.size; laidOut() }
        }
    }
    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ZoomablePhoto
        let photo = UIImageView()
        init(_ parent: ZoomablePhoto) { self.parent = parent }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
        /// The photo fitted into the screen at rest; called when the screen's size is known or changes.
        func fit(_ scroll: UIScrollView) {
            let image = parent.image.size, box = scroll.bounds.size
            guard image.width > 0, image.height > 0, box.width > 0, box.height > 0 else { return }
            let scale = min(box.width / image.width, box.height / image.height)
            scroll.zoomScale = 1
            photo.frame = CGRect(x: 0, y: 0, width: image.width * scale, height: image.height * scale)
            scroll.contentSize = photo.frame.size
            centre(scroll)
            scroll.contentOffset = CGPoint(x: -scroll.contentInset.left, y: -scroll.contentInset.top)
        }
        private func centre(_ scroll: UIScrollView) {
            let x = max(0, (scroll.bounds.width - scroll.contentSize.width) / 2), y = max(0, (scroll.bounds.height - scroll.contentSize.height) / 2)
            scroll.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        }
        func scrollViewDidZoom(_ scroll: UIScrollView) { centre(scroll) }
        func scrollViewDidScroll(_ scroll: UIScrollView) {
            let pull = scroll.zoomScale == 1 && !scroll.isZooming ? scroll.contentOffset.y + scroll.contentInset.top : 0
            if parent.pull != pull { parent.pull = pull }
        }
        func scrollViewDidEndDragging(_ scroll: UIScrollView, willDecelerate decelerate: Bool) {
            if scroll.zoomScale == 1, abs(scroll.contentOffset.y + scroll.contentInset.top) > 110 { parent.close() }
        }
        @objc func twice(_ tap: UITapGestureRecognizer) {
            guard let scroll = tap.view as? UIScrollView else { return }
            if scroll.zoomScale > 1.01 { scroll.setZoomScale(1, animated: true); return }
            let point = tap.location(in: photo), side = scroll.bounds.size
            scroll.zoom(to: CGRect(x: point.x - side.width / 5, y: point.y - side.height / 5, width: side.width / 2.5, height: side.height / 2.5), animated: true)
        }
    }
}
