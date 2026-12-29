import PhotosUI
import SwiftUI
import UIKit

// Group chats on iOS: the group's page over its conversation, the member picker, creating a group.
// The layout: header, actions, description, then tabs of members and shared media.

enum GroupAvatars {
    /// Avatars arrive as data URLs.
    /// Decoded once per address: member lists and pickers asked again on every pass over each row. The chat's image cache
    /// holds them, so they go with the account (PairxChatMedia.reset).
    static func image(_ url: String?) -> UIImage? {
        guard let url, url.hasPrefix("data:image/") else { return nil }
        if let image = ImageCache.shared.getFromMemory(url) { return image }
        guard let encoded = url.split(separator: ",", maxSplits: 1).last, let data = Data(base64Encoded: String(encoded)),
              let image = UIImage(data: data) else { return nil }
        let ready = image.preparingForDisplay() ?? image
        ImageCache.shared.setInMemory(ready, for: url)
        return ready
    }
    static func role(_ value: String) -> String? { value == "owner" ? Strings.Group.roleOwner : value == "admin" ? Strings.Group.roleAdmin : nil }
}

struct GroupInfoScreen: View {
    @ObservedObject var model: GroupInfoModel
    /// Over the chat the ground is the layer's (ProfileOverChat).
    var overChat = false
    let back: () -> Void
    @State private var adding = false
    @State private var picked: ChatGroupMember?
    @State private var leaving = false
    @State private var deleting = false
    @State private var removing: ChatGroupMember?
    @State private var handing: ChatGroupMember?
    @State private var rightsFor: ChatGroupMember?
    @State private var restrictionFor: ChatGroupMember?
    @State private var purging: ChatGroupMember?
    @State private var inviting = false
    @State private var pickingPhoto = false
    @State private var reporting = false
    @State private var protecting = false
    @State private var namingAdmin = false

    var body: some View {
        memberDialogs(sheets(page))
            .confirmationDialog(Strings.ChatList.leaveGroupNamed(model.title), isPresented: $leaving, titleVisibility: .visible) {
                Button(Strings.ChatList.leave, role: .destructive) { model.leave() }
            } message: { Text(model.isOwner ? Strings.ChatList.ownerNote : Strings.ChatList.rejoinNote) }
            .confirmationDialog(Strings.Group.deleteForAllNamed(model.title), isPresented: $deleting, titleVisibility: .visible) {
                Button(Strings.Group.deleteForAll, role: .destructive) { model.delete() }
            } message: { Text(Strings.Group.deleteNote) }
            .framedPhotoPicker(isPresented: $pickingPhoto, failed: { model.notice = Strings.Group.photoOpenFailed }) { model.setPhoto($0) }
            .confirmationDialog(Strings.Group.report, isPresented: $reporting, titleVisibility: .visible) {
                ForEach(ReportReason.allCases, id: \.self) { reason in Button(reason.title) { model.report(reason) } }
            } message: { Text(Strings.Group.reportNote) }
    }

    private var page: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 20) {
                header
                if model.claimsAdmin { GroupClaimAdminCard(model: model) }
                if model.succession.mayBegin || model.succession.successor != nil { GroupSuccessionCard(model: model) }
                actions
                about
                // The glass capsule of «Заметки» with its sliding pill; five or six sections scroll inside it.
                // The frame is set here: inside the lazy stack SwiftUI gave the capsule its natural width, wider than the page,
                // and taps landed on the wrong section.
                GeometryReader { geometry in
                    GroupSectionTabs(tabs: model.tabs.map { ($0.rawValue, $0.title) }, selected: model.tab.rawValue, dark: model.dark) { id in
                        if let tab = GroupInfoModel.Tab(rawValue: id) { model.tab = tab }
                    }.frame(width: min(PairxProfileTabsView.width(for: model.tabs.map(\.title)), geometry.size.width), height: 44)
                        .frame(maxWidth: .infinity)
                }.frame(height: 44).opacity(model.mediaSupported ? 1 : 0).frame(height: model.mediaSupported ? nil : 0)
                    .allowsHitTesting(model.mediaSupported)
                switch model.tab {
                case .members: members
                case .media: GroupMediaGrid(model: model)
                case .files, .voice, .links, .apps: GroupMediaList(model: model)
                }
                // Leaving and deleting wait for a change on its way; everything else is alive: the changes go one after
                // another (GroupInfoModel.perform), and a photo may be uploading for long.
                danger.allowsHitTesting(!model.busy)
            }.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 32)
        }
        .scrollDismissesKeyboard(.interactively)
        // The system's bar: its back button, and «Редактировать» on the right, which GroupPageController puts
        // there itself before the page comes in, so the chat's button flows into it.
        .safeAreaInset(edge: .bottom, spacing: 0) { GroupNotice(model: model) }
        .background((overChat ? Color.clear : Color.friendsBackground).ignoresSafeArea()).foregroundStyle(Color.friendsText).pairxTint()
        .environment(\.colorScheme, model.dark ? .dark : .light)
        .onAppear { model.load() }
    }
    @ViewBuilder private var about: some View {
        if let about = model.info?.about, !about.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(Strings.Space.description).font(.caption).foregroundStyle(Color.friendsMuted)
                Text(about).font(.body).textSelection(.enabled)
            }.friendsCard()
        }
    }
    private var danger: some View {
        VStack(spacing: 0) {
            if model.mayProtect {
                Button { protecting = true } label: { GroupRow(title: Strings.Group.protectRow, symbol: "lock") }.foregroundStyle(Color(uiColor: .pairxAccent))
                Divider().padding(.leading, 74)
            }
            Button(role: .destructive) {
                Task { if await model.mustNameAdmin() { namingAdmin = true } else { leaving = true } }
            } label: { GroupRow(title: Strings.ChatList.leaveGroup, symbol: "rectangle.portrait.and.arrow.right") }
            if model.isOwner {
                Divider().padding(.leading, 74)
                Button(role: .destructive) { deleting = true } label: { GroupRow(title: Strings.Group.delete, symbol: "trash") }
            } else if model.reportsSupported {
                Divider().padding(.leading, 74)
                Button { reporting = true } label: { GroupRow(title: Strings.Chat.report, symbol: "exclamationmark.bubble") }
            }
        }.foregroundStyle(.red).background(Color.friendsSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
    private func sheets<V: View>(_ content: V) -> some View {
        let scheme: ColorScheme = model.dark ? .dark : .light
        return content
            .sheet(isPresented: $adding) {
                GroupMemberPicker(session: model.session, title: Strings.Group.addMembers, action: Strings.Group.add, excluded: Set(model.members.map(\.id)),
                                  withoutBots: model.isProtected) { people in
                    adding = false
                    model.add(people)
                }.environment(\.colorScheme, scheme)
            }
            // As after a group is made: who is not in it, until it is read.
            .alert(Strings.GroupAdd.title, isPresented: Binding(get: { model.notAdded != nil }, set: { if !$0 { model.notAdded = nil } })) {
                Button(Strings.Common.ok) { model.notAdded = nil }
            } message: { Text((model.notAdded ?? "").replacingOccurrences(of: "\n", with: "\n\n")) }
            .sheet(isPresented: $model.editing) { GroupEditScreen(model: model).environment(\.colorScheme, scheme) }
            .sheet(isPresented: $protecting) { GroupProtectionSheet(model: model) { protecting = false }.environment(\.colorScheme, scheme) }
            .sheet(isPresented: $namingAdmin) {
                // The only admin of a protected group names another before leaving.
                GroupMemberChooser(model: model, title: Strings.Group.nameAdminTitle, empty: Strings.Group.nameAdminText) { member in
                    namingAdmin = false
                    model.setAdmin(member, rights: GroupRights.all)
                }.environment(\.colorScheme, scheme)
            }
            .sheet(isPresented: $inviting) {
                NavigationStack {
                    GroupInviteLinksScreen(model: GroupInvitesModel(session: model.session, id: model.id))
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(Strings.Common.done) { inviting = false } } }
                }.pairxTint().environment(\.colorScheme, scheme)
            }
            .sheet(item: $rightsFor) { member in
                NavigationStack { GroupAdminRightsScreen(model: model, member: member, cancellable: true) }.pairxTint().environment(\.colorScheme, scheme)
            }
            .sheet(item: $restrictionFor) { member in
                NavigationStack { GroupRestrictionScreen(model: model, member: member, cancellable: true) }.pairxTint().environment(\.colorScheme, scheme)
            }
    }
    private func memberDialogs<V: View>(_ content: V) -> some View {
        content
            .confirmationDialog(picked?.name ?? "", isPresented: present($picked), titleVisibility: .visible, presenting: picked) { m in memberActions(m) }
            .confirmationDialog(Strings.Group.removeNamed(removing?.name ?? ""), isPresented: present($removing), titleVisibility: .visible, presenting: removing) { m in
                Button(Strings.Group.remove, role: .destructive) { model.remove(m, ban: false) }
                Button(Strings.Group.removeAndBan, role: .destructive) { model.remove(m, ban: true) }
            } message: { _ in Text(Strings.Group.banNoteList) }
            .confirmationDialog(Strings.Group.purgeNamed(purging?.name ?? ""), isPresented: present($purging), titleVisibility: .visible, presenting: purging) { m in
                Button(Strings.Group.purge, role: .destructive) { model.deleteAll(m) }
            } message: { _ in Text(Strings.Group.purgeNote) }
            .confirmationDialog(Strings.Group.handOverNamed(handing?.name ?? ""), isPresented: present($handing), titleVisibility: .visible, presenting: handing) { m in
                Button(Strings.Group.transfer) { model.handOver(m) }
            } message: { _ in Text(Strings.Group.handOverNote) }
    }
    @ViewBuilder private func memberActions(_ m: ChatGroupMember) -> some View {
        if model.onMember != nil { Button(Strings.Group.openProfile) { model.onMember?(m) } }
        if model.canPromote(m) { Button(Strings.Group.makeAdmin) { rightsFor = m } }
        if model.canEditAdmin(m) {
            Button(Strings.Group.editAdminRights) { rightsFor = m }
            Button(Strings.Group.dismissAdmin) { model.dismissAdmin(m) }
        }
        if model.canRestrict(m) { Button(m.isRestricted ? Strings.Group.editRestrictions : Strings.Group.restrict) { restrictionFor = m } }
        if model.canDeleteAll(m) { Button(Strings.Group.purge, role: .destructive) { purging = m } }
        if model.canHandOver(m) { Button(Strings.Group.handOver) { handing = m } }
        if model.canRemove(m) { Button(Strings.Group.removeFromGroup, role: .destructive) { removing = m } }
    }
    private func present(_ value: Binding<ChatGroupMember?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    private var header: some View {
        VStack(spacing: 10) {
            // A tap opens the photo to look at; it is changed in «Редактировать».
            // Without a photo, whoever may change the group picks one right here.
            Button { if let photo = model.photo { PeerPhotoViewer.present(photo, name: model.title) } else { pickingPhoto = true } } label: {
                FriendsAvatar(name: model.title, image: model.photo, size: 96, id: model.id)
                    .overlay(alignment: .bottomTrailing) {
                        if model.photo == nil, model.canChangePhoto {
                            Image(systemName: "camera.fill").font(.system(size: 13)).padding(8).modifier(AvatarBadgeGlass())
                        }
                    }
            // Not `.disabled`: a disabled button dims its label, and a group without a photo showed its initials faded.
            }.buttonStyle(.plain).allowsHitTesting(model.photo != nil || model.canChangePhoto)
                .accessibilityLabel(Strings.Group.photo)
            Text(model.title).font(.title2.bold()).multilineTextAlignment(.center)
            Text(subtitle).font(.subheadline).foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }
    private var subtitle: String {
        var text = PairxChatController.members(model.count)
        if let online = model.info?.online, online > 0 { text += Strings.Chat.onlineCount(online) }
        return text
    }
    /// The person's page's actions: round system glass with the word under it, not square tiles.
    private var actions: some View {
        ProfileActionRow {
            // The group's video chat: its lobby, to start one or join the running one.
            if CallCenter.shared.available(model.session), let group = model.session.store.conversations.first(where: { $0.id == model.id }) {
                round(Strings.Group.videoChat, symbol: "video.fill") { CallCenter.shared.openVideoChat(group, photo: model.session.groupPhotoURL(group)) }
            }
            // The symbol says what a tap does, as on the person's profile: a crossed bell turns the sound off.
            round(model.muted ? Strings.ChatList.unmuteShort : Strings.ChatList.muteShort, symbol: model.muted ? "bell.fill" : "bell.slash.fill") { model.toggleMute() }
            if model.can(GroupRights.invite) { round(Strings.Group.add, symbol: "person.fill.badge.plus") { ScreenFront.tap { adding = true } } }
            if let search = model.onSearch { round(Strings.ChatList.search, symbol: "magnifyingglass") { search() } }
            // «Покинуть группу» stays at the bottom of the page, in red.
        }
    }
    private func round(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        ProfileCircleAction(title: title, run: action) { Image(systemName: symbol).font(.system(size: 21)) }
    }
    private var members: some View {
        VStack(spacing: 8) {
            // The system field on the page, as over the friends and the grades (inside the card its own capsule sat
            // in a second frame); the server's answer shows its progress beside it.
            HStack(spacing: 4) {
                SystemSearchField(text: $model.query, prompt: Strings.Group.searchMembers).padding(.horizontal, -8)
                if model.loading, model.members.isEmpty || !model.query.isEmpty { ProgressView().padding(.leading, 8) }
            }.frame(minHeight: 52)
            memberList
        }
    }
    private var memberList: some View {
        VStack(spacing: 0) {
            if model.can(GroupRights.invite) && model.query.isEmpty {
                Button { ScreenFront.tap { adding = true } } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "person.badge.plus").font(.title3).frame(width: 44, height: 44)
                        Text(Strings.Group.addMembers)
                        Spacer()
                    }.foregroundStyle(Color.friendsAccent).padding(.horizontal, 16).frame(minHeight: 60).contentShape(Rectangle())
                }.buttonStyle(.plain)
                Divider().padding(.leading, 74)
                // An invite link sits right under adding people.
                Button { ScreenFront.tap { inviting = true } } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "link").font(.title3).frame(width: 44, height: 44)
                        Text(Strings.Group.inviteByLink)
                        Spacer()
                    }.foregroundStyle(Color.friendsAccent).padding(.horizontal, 16).frame(minHeight: 60).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if !model.members.isEmpty { Divider().padding(.leading, 74) }
            }
            if model.members.isEmpty && !model.loading && !model.query.isEmpty {
                Text(Strings.Group.nobodyFound).foregroundStyle(Color.friendsMuted).frame(maxWidth: .infinity, minHeight: 60)
            }
            ForEach(Array(model.members.enumerated()), id: \.element.id) { index, member in
                // A member I manage offers what I may do, anyone else opens their profile.
                Button { ScreenFront.tap { if model.manages(member) { picked = member } else if model.opens(member) { model.onMember?(member) } } } label: { GroupMemberRow(model: model, member: member) }.buttonStyle(.plain)
                    .accessibilityHint(model.manages(member) ? Strings.Group.memberActions : model.opens(member) ? Strings.Group.openProfile : "")
                if index < model.members.count - 1 { Divider().padding(.leading, 74) }
            }
            if model.next != nil {
                Button(Strings.Common.showMore) { model.more() }.frame(maxWidth: .infinity, minHeight: 48)
            }
        }.background(Color.friendsSurface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

/// What a change of the group came to, over the foot of its page and of «Изменить» with the screens it leads to: there it
/// was said on the page underneath, where nobody saw it.
struct GroupNotice: View {
    @ObservedObject var model: GroupInfoModel
    var body: some View {
        if !model.notice.isEmpty {
            Button { model.notice = "" } label: {
                Text(model.notice).font(.subheadline.weight(.medium)).multilineTextAlignment(.center).padding(.horizontal, 18).padding(.vertical, 12)
            }.buttonStyle(.plain).friendsGlass().padding(.horizontal, 20).padding(.bottom, 8)
                .accessibilityAddTraits(.updatesFrequently).accessibilityHint(Strings.Group.hideMessage)
                .task(id: model.notice) {
                    try? await Task.sleep(nanoseconds: 5_000_000_000)
                    if !Task.isCancelled { model.notice = "" }
                }
        }
    }
}

/// A list that did not come: why, and another try.
struct ListProblem: View {
    let text: String
    let retry: () -> Void
    var body: some View {
        Text(text).foregroundStyle(Color.friendsMuted)
        Button(Strings.Common.retry, action: retry)
    }
}

struct GroupRow: View {
    let title: String
    let symbol: String
    var body: some View {
        // The geometry of the members card's rows, so icons and text stand on the same lines in both cards.
        HStack(spacing: 14) {
            Image(systemName: symbol).font(.title3).frame(width: 44, height: 44)
            Text(title).multilineTextAlignment(.leading)
            Spacer()
        }.padding(.horizontal, 16).frame(minHeight: 52).contentShape(Rectangle())
    }
}

struct GroupMemberRow: View {
    let model: GroupInfoModel
    let member: ChatGroupMember
    var body: some View {
        HStack(spacing: 14) {
            FriendsAvatar(name: member.name, image: model.avatar(member.mobile_account_id), size: 44, id: member.id)
            VStack(alignment: .leading, spacing: 2) {
                Text(member.id == model.store.selfID ? Strings.Chat.you : member.name).font(.body).lineLimit(1)
                // A bot says so, and whether it gets every message: its own setting or its admin role, shown, not switched.
                if member.isBot {
                    Text(member.reads_all == true ? Strings.Bots.groupMemberReadsAll : Strings.Bots.groupMember).font(.caption).foregroundStyle(Color.friendsMuted).lineLimit(1)
                } else if let username = member.username { Text("@" + username).font(.caption).foregroundStyle(Color.friendsMuted).lineLimit(1) }
            }
            Spacer(minLength: 8)
            if let role = GroupAvatars.role(member.role) { Text(role).font(.caption).foregroundStyle(Color.friendsMuted) }
        }.padding(.horizontal, 16).frame(minHeight: 60).contentShape(Rectangle())
    }
}

/// Picks people for a group: friends who use the chat and the people of my dialogs
/// first, and anyone found by name or the beginning of the username.
/// The section switch of a group's page: the same glass capsule as on «Заметки» (PairxProfileTabsView), as wide as its
/// titles and no wider than the page.
private struct GroupSectionTabs: UIViewRepresentable {
    let tabs: [(id: String, title: String)]
    let selected: String
    let dark: Bool
    let select: (String) -> Void
    func makeUIView(context: Context) -> PairxProfileTabsView { PairxProfileTabsView() }
    func updateUIView(_ view: PairxProfileTabsView, context: Context) {
        view.onSelect = select
        view.update(tabs: tabs, selected: selected, palette: .resolved(dark: dark))
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PairxProfileTabsView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.intrinsicContentSize.width, height: 44)
    }
}

struct GroupMemberPicker: View {
    let session: ChatSession
    let title: String
    let action: String
    var excluded: Set<String> = []
    /// People of a protected group: a bot is never in one, so none is offered to be refused afterwards.
    var withoutBots = false
    /// Opened from «Новый чат»: «Назад» returns there instead of closing.
    var back: (() -> Void)? = nil
    /// Inside a navigation stack of the caller (a new group pushes its next step), not in one of its own.
    var embedded = false
    /// A first row besides the people, as «Поделиться ссылкой…» of a community's invitation (CommunityInviteSheet).
    var extra: (title: String, symbol: String, run: () -> Void)? = nil
    let done: ([Person]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var found: [Person] = []
    @State private var contacts: [Person] = []
    @State private var searching = false
    @State private var error = ""
    @State private var chosen: [Person] = []

    private var known: [Person] { KnownPeople.list(session, contacts: contacts) }
    private var shown: [Person] {
        let term = query.trimmingCharacters(in: .whitespaces).lowercased()
        let people = term.count >= 2 ? found + known.filter { person in !found.contains { $0.id == person.id } && person.name.lowercased().contains(term) } : known
        return people.filter { !excluded.contains($0.id) && $0.id != session.store.selfID && !(withoutBots && session.store.isBot($0)) }
    }
    var body: some View {
        if embedded { list } else { NavigationStack { list }.pairxTint() }
    }
    private var list: some View {
        List {
                if let extra, chosen.isEmpty, query.isEmpty {
                    Section {
                        Button(action: extra.run) {
                            Label(extra.title, systemImage: extra.symbol).foregroundStyle(Color.friendsAccent)
                        }
                    }
                }
                if !chosen.isEmpty {
                    Section {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(chosen, id: \.id) { person in
                                    Button { toggle(person) } label: {
                                        HStack(spacing: 6) { Text(person.name).lineLimit(1); Image(systemName: "xmark").font(.caption2.weight(.bold)) }
                                            .font(.subheadline).padding(.horizontal, 12).padding(.vertical, 8)
                                            .background(Color.friendsAccent.opacity(0.14), in: Capsule())
                                    }.buttonStyle(.plain).accessibilityLabel(Strings.Group.removePerson(person.name))
                                }
                            }
                        }
                    }
                }
                Section {
                    ForEach(shown, id: \.id) { person in
                        Button { toggle(person) } label: {
                            HStack(spacing: 14) {
                                FriendsAvatar(name: person.name, image: GroupAvatars.image(session.avatars.url(for: person.mobile_account_id)), size: 40, id: person.id)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(person.name).lineLimit(1)
                                    if let username = person.username, "@" + username != person.name {
                                        Text("@" + username).font(.caption).foregroundStyle(Color.friendsMuted)
                                    }
                                }
                                Spacer()
                                Image(systemName: picked(person) ? "checkmark.circle.fill" : "circle").font(.title3)
                                    .foregroundStyle(picked(person) ? Color.friendsAccent : Color.friendsMuted)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(picked(person) ? .isSelected : [])
                    }
                } header: {
                    if query.trimmingCharacters(in: .whitespaces).count < 2, !shown.isEmpty { Text(Strings.NewChat.known) }
                } footer: {
                    if searching { ProgressView().frame(maxWidth: .infinity) }
                    else if !error.isEmpty { Text(error) }
                    else if shown.isEmpty { Text(query.count < 2 ? Strings.Group.findHint : Strings.NewChat.nobody) }
                }
            }.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Strings.NewChat.prompt)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .task(id: query) { await search() }
                .onAppear { if contacts.isEmpty { contacts = session.store.knownContacts } }
                .task { if let fresh = try? await session.store.contacts() { contacts = fresh } }
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if let back { Button(Strings.Common.back, action: back) } else { Button(Strings.Common.cancel) { dismiss() } }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        CommitButton(chosen.isEmpty ? action : "\(action) (\(chosen.count))") { done(chosen) }.disabled(chosen.isEmpty)
                    }
                }
    }
    private func picked(_ person: Person) -> Bool { chosen.contains { $0.id == person.id } }
    private func toggle(_ person: Person) {
        if picked(person) { chosen.removeAll { $0.id == person.id } } else { chosen.append(person) }
    }
    private func search() async {
        let term = query.trimmingCharacters(in: .whitespaces)
        error = ""
        guard term.count >= 2 else { found = []; searching = false; return }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        searching = true
        do { let people = try await session.store.findPeople(term); if !Task.isCancelled { found = people } }
        catch { if !Task.isCancelled { self.error = GroupInfoModel.message(error) } }
        if !Task.isCancelled { searching = false }
    }
}

/// A new group: its members first, then its photo and name on one screen.
struct NewGroupFlow: View {
    let session: ChatSession
    /// Opened from «Новый чат»: the member picker's «Назад» returns there.
    var back: (() -> Void)? = nil
    let close: () -> Void
    @State private var members: [Person]?
    @State private var title = ""
    @State private var photo: Data?
    @State private var pickingPhoto = false
    @State private var busy = false
    /// The same group asked for again after a failure is the same request.
    @State private var request: (title: String, people: [String], id: String)?
    @State private var error = ""
    /// Created without these people: their privacy or a block did not let them in.
    @State private var refused: [String] = []
    @FocusState private var typing: Bool

    /// The name step is pushed over the member picker: «Назад» and the edge swipe return to the people as they were picked.
    @State private var naming = false

    var body: some View {
        NavigationStack {
            GroupMemberPicker(session: session, title: Strings.Group.new, action: Strings.Common.next, back: back, embedded: true) { members = $0; naming = true }
                .navigationDestination(isPresented: $naming) { nameStep(members ?? []) }
        }.pairxTint()
    }
    private func nameStep(_ members: [Person]) -> some View {
        List {
            Section {
                HStack(spacing: 14) {
                    Button { pickingPhoto = true } label: {
                        Group {
                            if let photo, let image = UIImage(data: photo) { Image(uiImage: image).resizable().scaledToFill() }
                            else { Image(systemName: "camera.fill").font(.title2).foregroundStyle(Color.friendsAccent).frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.friendsAccent.opacity(0.14)) }
                        }.frame(width: 64, height: 64).clipShape(Circle()).contentShape(Circle())
                    }.buttonStyle(.plain).accessibilityLabel(photo == nil ? Strings.Group.choosePhoto : Strings.Group.changePhoto)
                    TextField(Strings.Group.namePlaceholder, text: $title).focused($typing).submitLabel(.done).onSubmit(create)
                        .onChange(of: title) { value in if value.count > 128 { title = String(value.prefix(128)) } }
                }.padding(.vertical, 4)
            } footer: { Text(Strings.Group.createNote) }
            // The count is of the people listed: the creator is in the group too, but not in this list.
            Section("\(PairxChatController.members(members.count))") {
                ForEach(members, id: \.id) { person in
                    HStack(spacing: 14) {
                        FriendsAvatar(name: person.name, image: GroupAvatars.image(session.avatars.url(for: person.mobile_account_id)), size: 40, id: person.id)
                        Text(person.name).lineLimit(1)
                    }
                }
            }
            if !error.isEmpty { Section { Text(error).foregroundStyle(.red) } }
        }.navigationTitle(Strings.Group.new).navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(busy)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    if busy { ProgressView() } else { CommitButton(Strings.Chat.create, action: create).disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                }
            }
            .onAppear { typing = true }
            .framedPhotoPicker(isPresented: $pickingPhoto, failed: { error = Strings.Group.photoOpenFailed }) { photo = $0 }
            // A typed name, or a group being made, does not go with a swipe down.
            .interactiveDismissDisabled(busy || !title.isEmpty)
            .alert(Strings.Group.created, isPresented: Binding(get: { !refused.isEmpty }, set: { if !$0 { refused = []; close() } })) {
                Button(Strings.Common.ok) { refused = []; close() }
            } message: { Text(Strings.Group.addRefused(refused.joined(separator: ", "))) }
    }
    private func create() {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let members, !name.isEmpty, !busy else { return }
        busy = true; error = ""
        let people = members.map(\.id)
        let id = request.flatMap { $0.title == name && $0.people == people ? $0.id : nil } ?? ChatIDs.messageKey()
        request = (name, people, id)
        Task {
            do {
                let refused = try await session.store.createGroup(title: name, members: people, requestID: id)
                // The group is open now; its photo follows behind the closed sheet, and a failure there leaves the group as it is.
                if let photo, let group = session.store.selected, group.isGroup { Self.setPhoto(photo, of: group.id, in: session.store) }
                let names = members.filter { refused.contains($0.id) }.map(\.name)
                if names.isEmpty { close() } else { self.refused = names }
            } catch { self.error = GroupInfoModel.message(error); busy = false }
        }
    }
    private static func setPhoto(_ photo: Data, of group: String, in store: ChatStore) {
        Task { @MainActor in
            do { try await store.setGroupPhoto(group, jpeg: photo) } catch {
                // The new group turned protected meanwhile (createGroup) and refused an open photo: it goes once more, sealed.
                if case .server(412, _, _)? = error as? ChatError, store.known(group)?.isProtected == true,
                   (try? await store.setGroupPhoto(group, jpeg: photo)) != nil { return }
                // An answer lost on its way may still have set it: the list is read again.
                store.refresh()
                store.setError(Strings.Media.photoUploadFailed)
            }
        }
    }
}

/// Who of the group has read my message, and who put its reactions, in one sheet: «5 просмотров | 3 реакции» when it has
/// both. The names already known come with it (`readers`), so the list opens at once; it asks again behind that.
struct MessageSeenSheet: View {
    let session: ChatSession
    let messageID: String
    let open: (String) -> Void
    @State private var readers: [GroupReader]?
    @State private var error = ""
    @State private var showsReactions = false

    init(session: ChatSession, messageID: String, readers: [GroupReader]?, open: @escaping (String) -> Void) {
        self.session = session; self.messageID = messageID; self.open = open
        _readers = State(initialValue: readers)
    }

    private var reactionTotal: Int {
        guard session.store.reactorsSupported else { return 0 }
        return (session.store.messages.first { $0.id == messageID }?.reactions ?? []).reduce(0) { $0 + $1.count }
    }
    private var seenTitle: String { readers.map { $0.isEmpty ? Strings.Chat.seen : Strings.Chat.seenCount($0.count) } ?? Strings.Chat.seen }

    var body: some View {
        NavigationStack {
            // Both lists stay as they are under the switch: built anew on every switch, the reactions loaded again and
            // the bar laid its switch out anew, so that it jumped.
            ZStack {
                readersList.opacity(showsReactions ? 0 : 1).allowsHitTesting(!showsReactions)
                    .accessibilityHidden(showsReactions)
                if reactionTotal > 0 {
                    ReactorsSheet(session: session, messageID: messageID, emoji: nil, embedded: true, open: open)
                        .opacity(showsReactions ? 1 : 0).allowsHitTesting(showsReactions)
                        .accessibilityHidden(!showsReactions)
                }
            }
            .transaction { $0.animation = nil }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if reactionTotal > 0 {
                        Picker(Strings.Chat.seen, selection: $showsReactions) {
                            Text(seenTitle).tag(false)
                            Text(Strings.Chat.reactionsCount(reactionTotal)).tag(true)
                        }.pickerStyle(.segmented)
                            // A width of its own: sized to its titles, the switch grew with the bolder chosen one and
                            // moved under the finger at every switch.
                            .frame(width: 260)
                    } else {
                        Text(seenTitle).font(.headline)
                    }
                }
            }
        }.pairxTint()
            .task { await load() }
    }

    @ViewBuilder private var readersList: some View {
        if let readers, readers.isEmpty {
            VStack(spacing: 8) {
                PairxAnimationImage(animation: .reads).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                Text(Strings.Group.nobodyRead).foregroundStyle(Color.friendsMuted)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let readers {
            List(readers) { reader in
                // A person opens their page, as in the reactions' list.
                Button { open(reader.id) } label: {
                    HStack(spacing: 14) {
                        FriendsAvatar(name: reader.name, image: GroupAvatars.image(session.avatars.url(for: reader.mobile_account_id)), size: 40, id: reader.id)
                        Text(reader.name).lineLimit(1)
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.listStyle(.plain)
        } else if !error.isEmpty {
            VStack(spacing: 8) {
                PairxAnimationImage(animation: .error).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                Text(error).foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center)
                Button(Strings.Common.retry) { error = ""; Task { await load() } }.glassButton()
            }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func load() async {
        // The names known stay when the server does not answer.
        do { readers = try await session.store.readers(messageID) } catch { self.error = GroupInfoModel.message(error) }
    }
}
