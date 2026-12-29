import PhotosUI
import SwiftUI

// «Изменить» of a group, laid out: the profile (photo, name, description), history for new members,
// permissions with removed users, and administrators with their rights. Each screen shows only what the reader may
// change; the server checks every change again.

struct GroupEditScreen: View {
    @ObservedObject var model: GroupInfoModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var about = ""
    @State private var started = false
    @State private var pickingPhoto = false
    @State private var removingPhoto = false
    @State private var deleting = false
    @State private var leaving = false

    private var photoFace: some View {
        FriendsAvatar(name: model.title, image: model.photo, size: 64, id: model.id)
            .overlay(alignment: .bottomTrailing) {
                // A solid badge in a list row: glass there casts its shadow in the row's rectangle.
                Image(systemName: "camera.fill").font(.system(size: 11)).foregroundStyle(Color.friendsOnAccentFill).padding(6)
                    .background(Color.friendsAccentFill, in: Circle())
                    .overlay(Circle().strokeBorder(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 2))
            }
    }
    var body: some View {
        NavigationStack {
            List {
                if model.can(GroupRights.changeInfo) {
                    Section {
                        HStack(spacing: 14) {
                            // Without a photo the gallery opens at once; with one, the same menu as on my own profile.
                            Group {
                                if !model.canChangePhoto {
                                    // A protected group's photo needs the media storage, where the server has none.
                                    photoFace
                                } else if model.photo == nil {
                                    Button { pickingPhoto = true } label: { photoFace }
                                } else {
                                    Menu {
                                        Button { pickingPhoto = true } label: { Label(Strings.Space.choosePhoto, systemImage: "photo.on.rectangle") }
                                        Button(role: .destructive) { removingPhoto = true } label: { Label(Strings.Space.removePhoto, systemImage: "trash") }
                                    } label: { photoFace }.menuStyle(.button)
                                }
                            }.buttonStyle(.plain).accessibilityLabel(Strings.Group.changePhoto)
                            TextField(Strings.Group.namePlaceholder, text: $title)
                                .onChange(of: title) { value in if value.count > 128 { title = String(value.prefix(128)) } }
                        }.padding(.vertical, 4)
                        TextField(Strings.Space.description, text: $about, axis: .vertical).lineLimit(1...6)
                            .onChange(of: about) { value in if value.count > 255 { about = String(value.prefix(255)) } }
                        if model.photo != nil {
                            Button(Strings.Space.removePhoto, role: .destructive) { removingPhoto = true }
                        }
                    } footer: { Text(Strings.Group.descriptionNote) }
                    Section {
                        NavigationLink { GroupHistoryScreen(model: model) } label: {
                            LabeledContent(Strings.Group.history, value: model.info?.history_visible == false ? Strings.Group.hidden : Strings.Group.visible)
                        }
                        // The timer for new messages of the group.
                        if model.autoDeleteSupported {
                            NavigationLink { GroupAutoDeleteScreen(model: model) } label: {
                                // «Выкл», as the person's page says it: «Выключить» is the choice on the next page.
                                LabeledContent(Strings.Profile.autoDeleteTitle, value: model.autoDelete > 0 ? AutoDelete.title(model.autoDelete) : Strings.Profile.autoDeleteOff)
                            }
                        }
                    }
                }
                Section {
                    if model.can(GroupRights.changeInfo) || model.can(GroupRights.ban) {
                        NavigationLink { GroupPermissionsScreen(model: model) } label: {
                            LabeledContent { Text("\(permissionCount)/5") } label: { Label(Strings.Group.permissions, systemImage: "key") }
                        }
                    }
                    if model.can(GroupRights.invite) {
                        NavigationLink { GroupInviteLinksScreen(model: GroupInvitesModel(session: model.session, id: model.id)) } label: {
                            Label(Strings.Space.inviteLinks, systemImage: "link")
                        }
                    }
                    if model.role != "member" && model.can(GroupRights.invite) {
                        NavigationLink { GroupJoinRequestsRoot(model: GroupInvitesModel(session: model.session, id: model.id)) } label: {
                            LabeledContent { Text((model.conversation?.pending_requests ?? 0) > 0 ? String(model.conversation?.pending_requests ?? 0) : "") } label: {
                                Label(Strings.Chat.joinRequests, systemImage: "person.badge.clock")
                            }
                        }
                    }
                    if model.role != "member" {
                        NavigationLink { GroupAdminsScreen(model: model) } label: {
                            LabeledContent { Text(model.admins.map { String($0.count) } ?? "") } label: { Label(Strings.Group.admins, systemImage: "star") }
                        }
                    }
                }
                if model.isOwner {
                    Section { Button(Strings.Group.delete, role: .destructive) { deleting = true } }
                }
            }
            .navigationTitle(Strings.Chat.edit).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(Strings.Common.cancel) { if changed { leaving = true } else { dismiss() } }
                        // A typed name or description is not dropped unasked, as the folder editor: «Отмена» asks (from
                        // itself), a swipe down holds.
                        .confirmationDialog(named ? Strings.Folders.saveChanges : Strings.Folders.leaveUnsaved, isPresented: $leaving, titleVisibility: .visible) {
                            if named { Button(Strings.Common.save) { model.saveProfile(title: title, about: about); dismiss() } }
                            Button(Strings.Folders.discard, role: .destructive) { dismiss() }
                            Button(Strings.Folders.keepEditing, role: .cancel) {}
                        } message: { if !named { Text(Strings.Group.needsName) } }
                }
                if model.can(GroupRights.changeInfo) {
                    ToolbarItem(placement: .confirmationAction) {
                        CommitButton(Strings.Common.done) { model.saveProfile(title: title, about: about); dismiss() }.disabled(!named)
                    }
                }
            }
            .onAppear {
                guard !started else { return }
                started = true; title = model.title; about = model.info?.about ?? ""
                if model.admins == nil { model.loadAdmins() }
            }
            .framedPhotoPicker(isPresented: $pickingPhoto, failed: { model.notice = Strings.Group.photoOpenFailed }) { model.setPhoto($0) }
            .confirmationDialog(Strings.Photo.deleteQuestion, isPresented: $removingPhoto, titleVisibility: .visible) {
                Button(Strings.Space.removePhoto, role: .destructive) { model.removePhoto() }
            }
            .confirmationDialog(Strings.Group.deleteForAllNamed(model.title), isPresented: $deleting, titleVisibility: .visible) {
                Button(Strings.Group.deleteForAll, role: .destructive) { dismiss(); model.delete() }
            } message: { Text(Strings.Group.deleteNote) }
            .interactiveDismissDisabled(changed)
        }.pairxTint().safeAreaInset(edge: .bottom, spacing: 0) { GroupNotice(model: model) }
    }
    private var named: Bool { !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var changed: Bool {
        // Trimmed, as saveProfile sends it: a trailing space alone is nothing to lose.
        let trimmed = { (text: String) in text.trimmingCharacters(in: .whitespacesAndNewlines) }
        return started && model.can(GroupRights.changeInfo) && (trimmed(title) != model.title || trimmed(about) != trimmed(model.info?.about ?? ""))
    }
    private var permissionCount: Int {
        let rights = model.info?.member_rights ?? 0
        return [GroupRights.send, GroupRights.media, GroupRights.invite, GroupRights.pin, GroupRights.changeInfo].filter { rights & $0 == $0 }.count
    }
}

/// «История чата для новых участников»: whether those who join see what was written before them.
struct GroupHistoryScreen: View {
    @ObservedObject var model: GroupInfoModel
    var body: some View {
        let visible = model.info?.history_visible ?? true
        List {
            Section {
                choice(Strings.Group.visible, selected: visible) { model.setHistory(true) }
                choice(Strings.Group.hidden, selected: !visible) { model.setHistory(false) }
            } header: { Text(Strings.Group.history) } footer: {
                Text(visible ? Strings.Group.historyVisibleNote : Strings.Group.historyHiddenNote)
            }
        }.navigationTitle(Strings.Group.chatHistory).navigationBarTitleDisplayMode(.inline)
    }
    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack { Text(title).foregroundStyle(Color.friendsText); Spacer(); if selected { Image(systemName: "checkmark").foregroundStyle(Color.friendsAccent) } }
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// «Автоудаление сообщений»: new messages of the group go after the chosen time,
/// for everyone.
struct GroupAutoDeleteScreen: View {
    @ObservedObject var model: GroupInfoModel
    var body: some View {
        let current = model.autoDelete
        List {
            Section {
                ForEach(AutoDelete.options, id: \.seconds) { option in
                    GroupChoiceRow(title: option.title, selected: option.seconds == current) { model.setAutoDelete(option.seconds) }
                }
            } header: { Text(Strings.Group.deleteNew) } footer: {
                Text(current == 0 ? Strings.Group.autoDeleteOffNote
                     : Strings.Group.autoDeleteOnNote(AutoDelete.span(current)))
            }
        }.navigationTitle(Strings.Profile.autoDelete).navigationBarTitleDisplayMode(.inline)
    }
}

/// One choice of a list, checked when it is the current one.
struct GroupChoiceRow: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack { Text(title).foregroundStyle(Color.friendsText); Spacer(); if selected { Image(systemName: "checkmark").foregroundStyle(Color.friendsAccent) } }
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// «Разрешения»: what members may do, and the people removed from the group.
struct GroupPermissionsScreen: View {
    @ObservedObject var model: GroupInfoModel
    var body: some View {
        List {
            Section {
                toggle(Strings.Rights.send, GroupRights.send)
                toggle(Strings.Rights.media, GroupRights.media)
                toggle(Strings.Rights.invite, GroupRights.invite)
                toggle(Strings.Rights.pin, GroupRights.pin)
                toggle(Strings.Rights.changeInfo, GroupRights.changeInfo)
            } header: { Text(Strings.Group.membersCan) } footer: { Text(Strings.Group.adminsAlways) }
            // Right under what members may: how often each of them may write.
            if model.slowModeSupported && model.can(GroupRights.changeInfo) {
                let slow = model.slowMode
                Section {
                    ForEach(SlowMode.options, id: \.seconds) { option in
                        GroupChoiceRow(title: option.title, selected: option.seconds == slow) { model.setSlowMode(option.seconds) }
                    }
                } header: { Text(Strings.Group.slowMode) } footer: {
                    Text(slow == 0 ? Strings.Group.slowModeOffNote
                         : Strings.Group.slowModeOnNote(SlowMode.span(slow)))
                }
            }
            if model.can(GroupRights.ban) {
                Section {
                    NavigationLink { GroupRemovedScreen(model: model) } label: {
                        LabeledContent { Text(model.removed.map { $0.isEmpty ? "" : String($0.count) } ?? "") } label: { Label(Strings.Group.removedUsers, systemImage: "person.crop.circle.badge.xmark") }
                    }
                }
                // Exceptions: members with rights of their own, for a time or for good.
                Section {
                    Button { choosing = true } label: { Label(Strings.Group.addException, systemImage: "person.badge.minus") }
                    ForEach(model.restricted ?? []) { r in
                        NavigationLink { GroupRestrictionScreen(model: model, member: Self.member(r, allowed: model.allowed)) } label: {
                            HStack(spacing: 14) {
                                FriendsAvatar(name: r.name, image: model.avatar(r.mobile_account_id), size: 40, id: r.id)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(r.name).foregroundStyle(Color.friendsText).lineLimit(1)
                                    Text(RestrictionText.summary(keeps: r.rights, allowed: model.allowed, until: r.until)).font(.caption).foregroundStyle(Color.friendsMuted).lineLimit(2)
                                }
                            }
                        }
                        .swipeActions { Button(Strings.Group.lift) { model.restrict(Self.member(r, allowed: model.allowed), keep: model.allowed, until: nil) }.pairxTint() }
                    }
                } header: { Text(Strings.Group.exceptions) } footer: { Text(Strings.Group.exceptionsNote) }
            }
        }
        .navigationTitle(Strings.Group.permissions).navigationBarTitleDisplayMode(.inline)
        .onAppear { if model.can(GroupRights.ban) { model.loadRemoved(); model.loadRestricted() } }
        .navigationDestination(isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } })) {
            if let chosen { GroupRestrictionScreen(model: model, member: chosen) }
        }
        .sheet(isPresented: $choosing) {
            GroupMemberChooser(model: model, title: Strings.Group.newException, empty: Strings.Group.noNonAdmins) { member in choosing = false; chosen = member }
                .environment(\.colorScheme, model.dark ? .dark : .light)
        }
    }
    @State private var choosing = false
    @State private var chosen: ChatGroupMember?
    /// A restricted member as the restriction screen takes them.
    static func member(_ r: GroupRestriction, allowed: Int) -> ChatGroupMember {
        ChatGroupMember(id: r.id, name: r.name, mobile_account_id: r.mobile_account_id, role: "member", admin_rights: 0, appointed_by_me: false,
                        username: nil, restricted_rights: allowed & ~r.rights & GroupRights.memberMask, restricted_until: r.until)
    }
    private func toggle(_ label: String, _ right: Int) -> some View {
        let rights = model.info?.member_rights ?? 0
        return Toggle(label, isOn: Binding(get: { rights & right == right }, set: { model.setMemberRight(right, $0) }))
            .disabled(!model.can(GroupRights.changeInfo))
    }
}

/// «Удалённые пользователи»: removed with a ban; nobody brings them back until the ban is lifted.
struct GroupRemovedScreen: View {
    @ObservedObject var model: GroupInfoModel
    @State private var lifting: GroupBan?
    var body: some View {
        List {
            Section {
                if let removed = model.removed {
                    if removed.isEmpty { Text(Strings.Group.nobodyRemoved).foregroundStyle(Color.friendsMuted) }
                    ForEach(removed, id: \.id) { person in
                        Button { lifting = person } label: {
                            HStack(spacing: 14) {
                                FriendsAvatar(name: person.name, image: model.avatar(person.mobile_account_id), size: 40, id: person.id)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(person.name).foregroundStyle(Color.friendsText).lineLimit(1)
                                    if let until = person.until {
                                        Text(Strings.Group.blockedPrefix + RestrictionText.term(Date(timeIntervalSince1970: until))).font(.caption).foregroundStyle(Color.friendsMuted)
                                    }
                                }
                            }
                        }
                        .swipeActions { Button(Strings.Group.restore) { model.unban(person) }.pairxTint() }
                    }
                } else if let problem = model.removedProblem { ListProblem(text: problem) { model.loadRemoved() } }
                else { ProgressView().frame(maxWidth: .infinity) }
            } header: { Text(Strings.Group.removedUsers) } footer: {
                Text(Strings.Group.removedNote)
            }
        }
        .navigationTitle(Strings.Group.removed).navigationBarTitleDisplayMode(.inline)
        .onAppear { model.loadRemoved() }
        .confirmationDialog(lifting?.name ?? "", isPresented: Binding(get: { lifting != nil }, set: { if !$0 { lifting = nil } }), titleVisibility: .visible, presenting: lifting) { person in
            Button(Strings.Group.unremove) { model.unban(person) }
        } message: { _ in Text(Strings.Group.unremoveNote) }
    }
}

/// «Администраторы»: the owner and admins; the owner and whoever appointed an admin change their rights.
struct GroupAdminsScreen: View {
    @ObservedObject var model: GroupInfoModel
    @State private var choosing = false
    @State private var chosen: ChatGroupMember?
    var body: some View {
        List {
            if model.can(GroupRights.addAdmins) {
                Section {
                    Button { choosing = true } label: { Label(Strings.Group.addAdmin, systemImage: "person.badge.plus") }
                }
            }
            Section {
                if let admins = model.admins {
                    ForEach(admins) { admin in
                        if model.canEditAdmin(admin) {
                            NavigationLink { GroupAdminRightsScreen(model: model, member: admin) } label: { row(admin) }
                        } else { row(admin) }
                    }
                } else if let problem = model.adminsProblem { ListProblem(text: problem) { model.loadAdmins() } }
                else { ProgressView().frame(maxWidth: .infinity) }
            } footer: { Text(Strings.Group.adminsNote) }
        }
        .navigationTitle(Strings.Group.admins).navigationBarTitleDisplayMode(.inline)
        .onAppear { model.loadAdmins() }
        .navigationDestination(isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } })) {
            if let chosen { GroupAdminRightsScreen(model: model, member: chosen) }
        }
        .sheet(isPresented: $choosing) {
            GroupMemberChooser(model: model, title: Strings.Group.newAdmin) { member in choosing = false; chosen = member }
                .environment(\.colorScheme, model.dark ? .dark : .light)
        }
    }
    private func row(_ admin: ChatGroupMember) -> some View {
        HStack(spacing: 14) {
            FriendsAvatar(name: admin.name, image: model.avatar(admin.mobile_account_id), size: 40, id: admin.id)
            VStack(alignment: .leading, spacing: 2) {
                Text(admin.id == model.store.selfID ? Strings.Chat.you : admin.name).lineLimit(1)
                Text(admin.role == "owner" ? Strings.Group.owner : admin.appointed_by_me ? Strings.Group.adminByYou : Strings.Space.admin)
                    .font(.caption).foregroundStyle(Color.friendsMuted)
            }
        }
    }
}

/// Picks one ordinary member of the group, with the server's search.
struct GroupMemberChooser: View {
    @ObservedObject var model: GroupInfoModel
    let title: String
    /// What an empty list means for this choice, before any search.
    var empty = Strings.Group.allAdmins
    let picked: (ChatGroupMember) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var found: [ChatGroupMember] = []
    @State private var loaded = false
    @State private var problem: String?
    @State private var attempt = 0
    var body: some View {
        NavigationStack {
            List(found.filter { $0.role == "member" && $0.id != model.store.selfID }) { member in
                Button { picked(member) } label: { GroupMemberRow(model: model, member: member) }.buttonStyle(.plain).listRowInsets(EdgeInsets())
            }
            .overlay {
                if !loaded { ProgressView() }
                else if let problem {
                    // The list did not come: not «nobody», but why, and another try.
                    VStack(spacing: 10) {
                        Text(problem).foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center)
                        Button(Strings.Common.retry) { loaded = false; attempt += 1 }.glassButton()
                    }.padding()
                } else if !found.contains(where: { $0.role == "member" && $0.id != model.store.selfID }) {
                    Text(query.isEmpty ? empty : Strings.Group.nobodyFound).foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center).padding()
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Strings.Group.searchMembers)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .task(id: "\(query)|\(attempt)") {
                if !query.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
                guard !Task.isCancelled else { return }
                do {
                    found = try await model.store.groupMembers(model.id, query: query.isEmpty ? nil : query).members
                    problem = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    found = []; problem = GroupInfoModel.message(error)
                }
                loaded = true
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() } } }
        }.pairxTint()
    }
}

/// «Права администратора»: what this admin may do; nobody grants a right they do not have.
struct GroupAdminRightsScreen: View {
    @ObservedObject var model: GroupInfoModel
    let member: ChatGroupMember
    /// Opened as a sheet from the member list rather than pushed: it offers «Отмена».
    var cancellable = false
    @Environment(\.dismiss) private var dismiss
    @State private var rights: Int
    @State private var handing = false
    @State private var dismissing = false

    init(model: GroupInfoModel, member: ChatGroupMember, cancellable: Bool = false) {
        self.model = model; self.member = member; self.cancellable = cancellable
        _rights = State(initialValue: member.role == "admin" ? member.admin_rights & GroupRights.all : model.newAdminRights)
    }
    private var appointing: Bool { member.role != "admin" }
    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    FriendsAvatar(name: member.name, image: model.avatar(member.mobile_account_id), size: 56, id: member.id)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(member.name).font(.headline)
                        Text(appointing ? Strings.ChatSearch.member : Strings.Space.admin).font(.subheadline).foregroundStyle(Color.friendsMuted)
                    }
                }.padding(.vertical, 4)
            }
            Section {
                toggle(Strings.Rights.changeInfo, GroupRights.changeInfo)
                toggle(Strings.Group.rightDelete, GroupRights.deleteMessages)
                toggle(Strings.Group.rightBan, GroupRights.ban)
                toggle(Strings.Rights.invite, GroupRights.invite)
                toggle(Strings.Rights.pin, GroupRights.pin)
                toggle(Strings.Group.rightAddAdmins, GroupRights.addAdmins)
            } header: { Text(Strings.Group.adminCan) } footer: {
                Text(rights & GroupRights.addAdmins != 0 ? Strings.Group.addAdminsNote
                     : Strings.Group.adminNote)
            }
            if model.canHandOver(member) {
                Section { Button(Strings.Group.handOver) { handing = true } }
            }
            if !appointing {
                Section { Button(Strings.Group.dismissAdmin, role: .destructive) { dismissing = true } }
            }
        }
        .navigationTitle(appointing ? Strings.Group.newAdmin : Strings.Group.adminRights).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if cancellable { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() } } }
            ToolbarItem(placement: .confirmationAction) {
                CommitButton(Strings.Common.done) { model.setAdmin(member, rights: rights); dismiss() }.disabled(rights & GroupRights.all == 0)
            }
        }
        .confirmationDialog(Strings.Group.handOverNamed(member.name), isPresented: $handing, titleVisibility: .visible) {
            Button(Strings.Group.transfer) { model.handOver(member); dismiss() }
        } message: { Text(Strings.Group.handOverNote) }
        .confirmationDialog(Strings.Group.dismissNamed(member.name), isPresented: $dismissing, titleVisibility: .visible) {
            Button(Strings.Group.dismiss, role: .destructive) { model.dismissAdmin(member); dismiss() }
        }
    }
    private func toggle(_ label: String, _ right: Int) -> some View {
        Toggle(label, isOn: Binding(get: { rights & right == right }, set: { rights = $0 ? rights | right : rights & ~right }))
            .disabled(model.grantable & right == 0)
    }
}

/// «Ограничения участника»: what this member may do of what the group allows, and
/// until when. Also the place to block and remove them for a time.
struct GroupRestrictionScreen: View {
    @ObservedObject var model: GroupInfoModel
    let member: ChatGroupMember
    /// Opened as a sheet from the member list rather than pushed: it offers «Отмена».
    var cancellable = false
    @Environment(\.dismiss) private var dismiss
    @State private var keeps: Int
    /// The term: one of `RestrictionText.terms` by index, or a date of one's own.
    @State private var preset: Int?
    @State private var custom: Date
    @State private var banning = false

    init(model: GroupInfoModel, member: ChatGroupMember, cancellable: Bool = false) {
        self.model = model; self.member = member; self.cancellable = cancellable
        let allowed = model.allowed
        _keeps = State(initialValue: member.isRestricted ? allowed & ~(member.restricted_rights ?? 0) : allowed & ~GroupRights.send)
        _preset = State(initialValue: member.restricted_until == nil ? RestrictionTermPicker.forever : nil)
        _custom = State(initialValue: member.restricted_until.map { Date(timeIntervalSince1970: $0) } ?? Date().addingTimeInterval(86_400))
    }
    /// When the restriction ends; nil is for good.
    private var until: Date? { RestrictionTermPicker.until(preset: preset, custom: custom) }
    private var takesNothing: Bool { keeps & model.allowed == model.allowed }

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    FriendsAvatar(name: member.name, image: model.avatar(member.mobile_account_id), size: 56, id: member.id)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(member.name).font(.headline)
                        Text(member.isRestricted ? RestrictionText.summary(keeps: model.allowed & ~(member.restricted_rights ?? 0), allowed: model.allowed, until: member.restricted_until)
                             : Strings.ChatSearch.member).font(.subheadline).foregroundStyle(Color.friendsMuted)
                    }
                }.padding(.vertical, 4).accessibilityElement(children: .combine)
            }
            Section {
                ForEach(RestrictionText.rights, id: \.right) { item in
                    Toggle(item.title, isOn: Binding(get: { keeps & item.right != 0 }, set: { keeps = $0 ? keeps | item.right : keeps & ~item.right }))
                        .disabled(model.allowed & item.right == 0)
                }
            } header: { Text(Strings.Group.memberCan) } footer: {
                Text(Strings.Group.memberCanNote)
            }
            Section { RestrictionTermPicker(preset: $preset, custom: $custom) } header: { Text(Strings.Group.term) } footer: {
                Text(until.map { Strings.Group.restrictionsApply + RestrictionText.term($0) + Strings.Group.thenLifted } ?? Strings.Group.restrictionsUntilLifted)
            }
            if member.isRestricted {
                Section { Button(Strings.Group.liftRestrictions) { model.restrict(member, keep: model.allowed, until: nil); dismiss() } }
            }
            if model.canRemove(member) {
                Section {
                    Button(Strings.Group.banAndRemove, role: .destructive) { banning = true }
                } footer: { Text(Strings.Group.banNote + (until.map { RestrictionText.term($0) } ?? Strings.Group.untilUnblocked) + ".") }
            }
        }
        .navigationTitle(member.isRestricted ? Strings.Group.restrictions : Strings.Group.restrict).navigationBarTitleDisplayMode(.inline)
        .disabled(model.busy)
        .toolbar {
            if cancellable { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() } } }
            ToolbarItem(placement: .confirmationAction) {
                CommitButton(Strings.Common.done) { model.restrict(member, keep: keeps & model.allowed, until: until); dismiss() }
                    .disabled(takesNothing && !member.isRestricted)
            }
        }
        .confirmationDialog(Strings.Chat.blockQuestion(member.name), isPresented: $banning, titleVisibility: .visible) {
            Button(Strings.Group.banAndRemove, role: .destructive) { model.remove(member, ban: true, until: until); dismiss() }
        } message: { Text(until.map { Strings.Group.canReturn + RestrictionText.term($0).replacingOccurrences(of: Strings.Restrict.until, with: Strings.Restrict.after) + "." } ?? Strings.Group.canReturnAfterUnblock) }
    }
}
