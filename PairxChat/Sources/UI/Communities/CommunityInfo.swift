import SwiftUI

/// What a community's info page opens over itself: its management pages, each in a sheet with its own stack, as the system's
/// contact card opens «Изменить» (the community's screens in the iOS 26 design).
enum CommunitySheet: Hashable, Identifiable {
    case edit, channels, roles, members, links, requests, banned, bot, rules, automod, log, nickname
    /// One chat's «Изменить», from its row on the community's page.
    case channel(String)
    var id: Self { self }
    /// The pages with their own «Отмена», asking before changes are lost.
    var savesItself: Bool { if case .channel = self { return true }; return self == .edit || self == .rules || self == .automod }
}

/// A community's own page, laid out as the contact card and a person's page are: its colour from the
/// top, its photo and name large, round glass actions under them, what it is about, then what my rights let me change — each
/// in a sheet — and leaving it, in red, at the end. Pushed from the chats' page by its title or «Настройки».
struct CommunityInfoView: View {
    @ObservedObject var model: CommunityModel
    let tab: CommunitiesPresentation
    /// The system bar: the name once the card has scrolled under it (CommunityBar).
    let bar: CommunityBar
    @State private var sheet: CommunitySheet?
    @State private var inviting = false
    @State private var rules = false
    @State private var leaving = false
    @State private var deleting = false
    @State private var copied = false
    /// The card's and the bar's lower edges, out of the view's state: only `titled` is, and it changes twice a scroll.
    private final class Edges { var cover: CGFloat = .greatestFiniteMagnitude; var header: CGFloat = 0 }
    @State private var edges = Edges()
    @State private var titled = false

    private var text: Color { Color(uiColor: .pairxText) }
    private var muted: Color { Color(uiColor: .pairxMuted) }

    var body: some View {
        // Ready for the page's push (CommunityBar.prepare), as a community's page is.
        let _ = { bar.prepare = { updateBar() } }()
        Group {
            if let space = model.space { page(space) }
            else {
                VStack {
                    if let error = model.error {
                        Text(error)
                        Button(Strings.Common.retry) { model.load(asked: true) }.glassButton().padding(.top, 8)
                    } else { ProgressView() }
                }
                .foregroundStyle(muted).multilineTextAlignment(.center).padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(uiColor: .appBackground).ignoresSafeArea())
            }
        }
        .onAppear { updateBar() }
        .onChange(of: model.revision) { _ in updateBar() }
        .onChange(of: titled) { _ in updateBar() }
        // SwiftUI's own button, not CommunityBar.right: on iOS 27 SwiftUI writes its empty set over the bar's buttons as this
        // page comes in, and the button showed only once the page was scrolled.
        .toolbar {
            if model.space?.canEdit == true {
                ToolbarItem(placement: .navigationBarTrailing) { Button(Strings.Chat.edit) { sheet = .edit } }
            }
        }
        .sheet(item: $sheet) { CommunitySheetPage(sheet: $0, model: model, tab: tab) }
        .sheet(isPresented: $rules) { RulesSheet(model: model).presentationDetents([.medium, .large]) }
        .sheet(isPresented: $inviting) {
            if let session = tab.session, let space = model.space { CommunityInviteSheet(session: session, model: model, title: space.title) { inviting = false } }
        }
        .confirmationDialog(model.space.map { Strings.ChatList.leaveNamed($0.title) } ?? "", isPresented: $leaving, titleVisibility: .visible) {
            Button(Strings.ChatList.leaveCommunity, role: .destructive) { model.act(Strings.Space.leaveFailed, done: { tab.left(model.id) }) { try await $0.leaveSpace(model.id) } }
        } message: {
            if let space = model.space {
                Text(space.leaveNote)
            }
        }
        .confirmationDialog(model.space.map { Strings.Space.deleteNamed($0.title) } ?? "", isPresented: $deleting, titleVisibility: .visible) {
            Button(Strings.Space.delete, role: .destructive) { model.act(Strings.Space.deleteFailed, done: { model.deleted() }) { try await $0.deleteSpace(model.id) } }
        } message: { Text(Strings.Space.deleteNoteFinal) }
        .failures(model)
        .environment(\.colorScheme, tab.dark ? .dark : .light)
        .pairxTint()
    }

    private func page(_ space: Space) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                cover(space).profileBackdrop(margin: 0) {
                    ProfileBackdrop(seed: UIAvatarView.colorSeed(id: space.id, name: space.title), dark: tab.dark)
                }
                VStack(alignment: .leading, spacing: 22) {
                    about(space)
                    manage(space)
                    order(space)
                    danger(space)
                }.padding(.horizontal, 16)
            }.padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background(Color(uiColor: .appBackground).ignoresSafeArea())
        .background(GeometryReader { geometry in
            ProfileEdgeReader(value: geometry.frame(in: .global).minY + geometry.safeAreaInsets.top) { edges.header = $0; edgesMoved() }
        }.allowsHitTesting(false).accessibilityHidden(true))
    }

    private func updateBar() {
        bar.title(titled ? model.space?.title : nil)
    }

    /// The name goes into the bar once the card has scrolled under it.
    private func edgesMoved() {
        let over = edges.cover - 56 > edges.header
        if over == titled { withAnimation(.easeOut(duration: 0.2)) { titled = !over } }
    }

    // MARK: Cover

    private func cover(_ space: Space) -> some View {
        VStack(spacing: 4) {
            CommunityAvatar(url: model.photo(space), title: space.title, id: space.id, size: 120)
                .shadow(color: .black.opacity(tab.dark ? 0.25 : 0.1), radius: 14, y: 4)
                .padding(.bottom, 10)
            Text(space.title).font(.largeTitle.bold()).foregroundStyle(text).multilineTextAlignment(.center)
                .lineLimit(2).minimumScaleFactor(0.6).padding(.horizontal, 24).accessibilityAddTraits(.isHeader)
            HStack(spacing: 5) {
                if let online = space.online, online > 0, online < space.member_count {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text(Strings.Space.onlineMembers(CommunitiesPresentation.number(online), CommunitiesPresentation.members(space.member_count)))
                } else {
                    Text(CommunitiesPresentation.members(space.member_count))
                }
            }.font(.subheadline).foregroundStyle(muted).lineLimit(1).accessibilityElement(children: .combine)
            actions(space).padding(.top, 16).padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity).padding(.top, 4)
        .background(GeometryReader { geometry in
            ProfileEdgeReader(value: geometry.frame(in: .global).maxY) { edges.cover = $0; edgesMoved() }
        }.allowsHitTesting(false).accessibilityHidden(true))
    }

    private func actions(_ space: Space) -> some View {
        ProfileActionRow {
            if space.canInvite {
                ProfileCircleAction(title: Strings.Space.invite) { inviting = true } icon: {
                    Image(systemName: "person.badge.plus").font(.system(size: 21, weight: .medium))
                }
            }
            ProfileCircleMenu(title: space.is_muted || space.notifyLevel == "none" ? Strings.ChatList.unmuteShort : Strings.Space.notifications) {
                notifyMenu(space)
            } icon: {
                Image(systemName: space.is_muted || space.notifyLevel == "none" ? "bell.slash.fill" : "bell.fill").font(.system(size: 21, weight: .medium))
            }
            ProfileCircleAction(title: Strings.Space.members) { sheet = .members } icon: { PairxGlyph.image("pairx.groups", size: 23) }
            ProfileCircleAction(title: Strings.Space.nick) { sheet = .nickname } icon: {
                Image(systemName: "person.text.rectangle").font(.system(size: 21, weight: .medium))
            }
            .disabled(model.store?.mayEditNickname(space) == false).opacity(model.store?.mayEditNickname(space) == false ? 0.4 : 1)
            .accessibilityHint(model.store?.mayEditNickname(space) == false ? Strings.Space.nicknameTimeout : "")
        }
    }

    /// How I hear the community: what of it, its sound, and whether @все and roles call me.
    @ViewBuilder private func notifyMenu(_ space: Space) -> some View {
        Picker(Strings.Space.notifications, selection: Binding(get: { space.notifyLevel }, set: { value in
            model.change(Strings.Thread.notificationsFailed2) { try await $0.setSpaceNotify(model.id, value) }
        })) {
            Text(Strings.Space.notifyAll).tag("all")
            Text(Strings.Space.notifyMentions).tag("mentions")
            Text(Strings.Space.notifyNone).tag("none")
        }
        Toggle(Strings.ChatList.muteShort, isOn: Binding(get: { space.is_muted }, set: { muted in
            model.change(Strings.Space.soundFailed) { try await $0.muteSpace(model.id, muted: muted) }
        }))
        Toggle(Strings.Space.suppressEveryone, isOn: Binding(get: { space.suppress_all }, set: { on in
            model.change(Strings.Thread.notificationsFailed2) { try await $0.setSpaceSuppress(model.id, all: on) }
        }))
        Toggle(Strings.Space.suppressRoles, isOn: Binding(get: { space.suppress_roles }, set: { on in
            model.change(Strings.Thread.notificationsFailed2) { try await $0.setSpaceSuppress(model.id, roles: on) }
        }))
    }

    // MARK: Groups

    /// What it is about and its public address, when it has them; the rules and roles anyone may read.
    @ViewBuilder private func about(_ space: Space) -> some View {
        let readable = space.rules != nil || !space.rolesToTake.isEmpty
        if !space.about.isEmpty || space.public_name != nil || readable {
            ProfileGroup {
                if !space.about.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Strings.Space.description).font(.footnote).foregroundStyle(muted)
                        Text(space.about).font(.body).foregroundStyle(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }.padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let name = space.public_name {
                    if !space.about.isEmpty { ProfileDivider(inset: 16) }
                    Button {
                        UIPasteboard.general.string = SpaceName.url(name)
                        withAnimation { copied = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation { copied = false } }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(Strings.Share.link).font(.footnote).foregroundStyle(muted)
                            Text(copied ? Strings.Invite.copied : SpaceName.url(name)).font(.body).foregroundStyle(Color(uiColor: .pairxAccent))
                                .lineLimit(1).contentTransition(.opacity)
                        }.padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(PeerRowPress()).accessibilityHint(Strings.Chat.linkCopy)
                }
                if readable {
                    if !space.about.isEmpty || space.public_name != nil { ProfileDivider(inset: 16) }
                    PeerTextRow(title: space.rules == nil ? Strings.Space.myRoles : Strings.Space.rulesAndRoles, color: text, chevron: true) { rules = true }
                }
            }
        }
    }

    /// What my rights let me change of it (the server checks every one again).
    @ViewBuilder private func manage(_ space: Space) -> some View {
        let invites = tab.session.map { GroupInvitesModel(session: $0, id: model.id, community: true) }
        let links = invites?.manages == true
        let ban = SpaceRights.has(space.rights, SpaceRights.ban)
        let bots = space.canEdit && model.store?.botsSupported == true
        if space.canManageSections || space.canManageRoles || links || ban || bots {
            ProfileGroup(Strings.SpaceRights.manage) {
                rows([
                    space.canManageSections ? row("number", Strings.Space.chatsAndSections, "\(space.sections.filter { !$0.isCategory }.count)", .channels) : nil,
                    space.canManageRoles ? row("person.2", Strings.Space.roles, space.roles.isEmpty ? "" : "\(space.roles.count)", .roles) : nil,
                    links ? row("link", Strings.Space.inviteLinks, "", .links) : nil,
                    links ? row("person.badge.clock", Strings.Chat.joinRequests, space.pending_requests.map { $0 > 0 ? "\($0)" : "" } ?? "", .requests) : nil,
                    ban ? row("hand.raised", Strings.Space.banned, "", .banned) : nil,
                    bots ? row("at.badge.plus", Strings.Bots.spaceAdd, "", .bot) : nil,
                ].compactMap { $0 })
            }
        }
    }

    /// Order: rules before the first message, automoderation, the log.
    @ViewBuilder private func order(_ space: Space) -> some View {
        let log = SpaceRights.has(space.rights, SpaceRights.viewLog)
        if space.canEdit || log {
            ProfileGroup(Strings.Space.order) {
                rows([
                    space.canEdit ? row("list.bullet.clipboard", Strings.Space.rules, space.rules == nil ? Strings.Space.no : Strings.Space.yes, .rules) : nil,
                    space.canEdit ? row("shield.lefthalf.filled", Strings.Space.automod, "", .automod) : nil,
                    log ? row("list.bullet.rectangle", Strings.Space.auditLog, "", .log) : nil,
                ].compactMap { $0 })
            }
        }
    }

    /// Reporting it, leaving it and, for its owner, deleting it: words in colour, as the contact card's own actions.
    private func danger(_ space: Space) -> some View {
        ProfileGroup(footer: space.isOwner ? Strings.Space.deleteNote : "") {
            if !space.isOwner, let store = model.store {
                CommunityReportMenu(store: store, target: store.spaceReportsSupported ? .space(space.id) : .conversation(space.id))
                ProfileDivider(inset: 16)
            }
            PeerTextRow(title: Strings.ChatList.leaveCommunity, color: .red) { leaving = true }
            if space.isOwner {
                ProfileDivider(inset: 16)
                PeerTextRow(title: Strings.Space.delete, color: .red) { deleting = true }.disabled(model.busy)
            }
        }
    }

    private struct Row: Identifiable { let icon, title, value: String; let sheet: CommunitySheet; var id: CommunitySheet { sheet } }
    private func row(_ icon: String, _ title: String, _ value: String, _ sheet: CommunitySheet) -> Row { Row(icon: icon, title: title, value: value, sheet: sheet) }
    @ViewBuilder private func rows(_ list: [Row]) -> some View {
        ForEach(list) { row in
            if row.id != list.first?.id { ProfileDivider() }
            ProfileRow(icon: row.icon, tint: Color(uiColor: .pairxAccent), title: row.title, value: row.value, plain: true) { sheet = row.sheet }
        }
    }
}

/// One management page in its sheet: its own stack, so the pages it leads to push inside it; «Закрыть» on the pages that save
/// nothing themselves.
struct CommunitySheetPage: View {
    let sheet: CommunitySheet
    @ObservedObject var model: CommunityModel
    let tab: CommunitiesPresentation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            page.toolbar {
                if !sheet.savesItself {
                    ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.close) { dismiss() } }
                }
            }
        }
        .environment(\.colorScheme, tab.dark ? .dark : .light)
        .pairxTint()
    }

    @ViewBuilder private var page: some View {
        switch sheet {
        case .edit: CommunityEditView(model: model, closable: true)
        case .channels: ChannelsView(model: model)
        case .roles: RolesView(model: model)
        case .members: MembersView(model: model)
        case .links, .requests:
            if let session = tab.session {
                let invites = GroupInvitesModel(session: session, id: model.id, community: true)
                if sheet == .links { GroupInviteLinksScreen(model: invites) } else { GroupJoinRequestsRoot(model: invites) }
            }
        case .banned: BannedView(model: model)
        case .bot: CommunityAddBotView(model: model)
        case .rules: RulesEditView(model: model)
        case .automod: AutomodView(model: model)
        case .log: AuditLogView(model: model)
        case .channel(let id): ChannelEditView(model: model, sectionID: id, closable: true)
        case .nickname: NicknameView(model: model, userID: model.store?.selfID ?? "", before: model.space?.nickname ?? "") { _ in }
        }
    }
}
