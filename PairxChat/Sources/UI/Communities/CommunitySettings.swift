import PhotosUI
import SwiftUI

// A community's settings, laid out as a group's «Изменить»: what each one may
// change of it — its profile, channels, roles, members, links, bans; its deletion. The server checks every right again. Port of
// CommunitySettingsPages.kt, ChannelsPages.kt and RolesPages.kt.

/// A failure of the community's model as an alert, over the topmost of its pages.
private struct Failure: ViewModifier {
    @ObservedObject var model: CommunityModel
    @State private var page = UUID()
    private var top: Bool { model.pages.last == page }
    func body(content: Content) -> some View {
        content.alert(model.failure?.title ?? "", isPresented: Binding(get: { top && model.failure != nil }, set: { if !$0, top { model.failure = nil } })) {
            Button(Strings.Common.ok, role: .cancel) {}
        } message: { Text(model.failure?.message ?? "") }
        .onAppear { if !model.pages.contains(page) { model.pages.append(page) } }
        .onDisappear { model.pages.removeAll { $0 == page } }
    }
}
extension View {
    func failures(_ model: CommunityModel) -> some View { modifier(Failure(model: model)) }
    /// Leaving a page with changes asks first: «Сохранить изменения?».
    /// `closable`: the first page of a sheet, «Отмена» always there, closing at once when nothing changed.
    func asksToSave(_ changed: Bool, asking: Binding<Bool>, why: String? = nil, closable: Bool = false,
                                save: @escaping () -> Void, discard: @escaping () -> Void) -> some View {
        self.navigationBarBackButtonHidden(changed)
            // The sheet these pages are in: a swipe down does not drop what the back button asks about.
            .interactiveDismissDisabled(changed)
            .toolbar { if changed || closable { ToolbarItem(placement: .cancellationAction) {
                Button(Strings.Common.cancel) { if changed { asking.wrappedValue = true } else { discard() } }
            } } }
            .confirmationDialog(why == nil ? Strings.Folders.saveChanges : Strings.Folders.leaveUnsaved, isPresented: asking, titleVisibility: .visible) {
                if why == nil { Button(Strings.Common.save) { save() } }
                Button(Strings.Folders.discard, role: .destructive) { discard() }
                Button(Strings.Folders.keepEditing, role: .cancel) {}
            } message: { if let why { Text(why) } }
    }
}

/// «Править» / «Готово» of a list in the app's language: the system's `EditButton` speaks the phone's.
struct ListEditButton: View {
    @Binding var mode: EditMode
    var body: some View {
        Button(mode.isEditing ? Strings.Common.done : Strings.Common.editLong) { withAnimation { mode = mode.isEditing ? .inactive : .active } }
    }
}

/// «Изменить сообщество»: its photo (it changes at once, as a group's), name, description and who may join — by a link, or anyone
/// by its public name. «Готово» saves what changed; leaving with changes asks first.
struct CommunityEditView: View {
    @ObservedObject var model: CommunityModel
    /// Opened in a sheet of its own (CommunityInfoView): «Отмена» closes it.
    var closable = false
    @Environment(\.dismiss) private var dismiss
    @State private var started = false
    @State private var title = ""
    @State private var about = ""
    @State private var open = false
    @State private var name = ""
    @State private var picking = false
    @State private var asking = false
    private var valid: Bool {
        (1...128).contains(title.trimmingCharacters(in: .whitespacesAndNewlines).count) && about.trimmingCharacters(in: .whitespacesAndNewlines).count <= 255
            && (!open || SpaceName.valid(name))
    }
    private var changed: Bool {
        guard let space = model.space, started else { return false }
        return title.trimmingCharacters(in: .whitespacesAndNewlines) != space.title || about.trimmingCharacters(in: .whitespacesAndNewlines) != space.about
            || (open ? name : "") != (space.public_name ?? "")
    }
    var body: some View {
        Form { Group {
            if let space = model.space {
                Section {
                    HStack {
                        Spacer()
                        Menu {
                            Button { picking = true } label: { Label(Strings.Space.choosePhoto, systemImage: "photo") }
                            if space.photo != nil {
                                Button(role: .destructive) { model.act(Strings.Space.photoRemoveFailed) { try await $0.removeSpacePhoto(model.id) } } label: { Label(Strings.Space.removePhoto, systemImage: "trash") }
                            }
                        } label: {
                            CommunityAvatar(url: model.photo(space), title: title.isEmpty ? space.title : title, id: space.id, size: 88)
                                .overlay(alignment: .bottomTrailing) {
                                    Image(systemName: "camera.fill").font(.system(size: 11)).foregroundStyle(Color.friendsOnAccentFill).padding(6).background(Color.friendsAccentFill, in: Circle())
                                }
                        }.accessibilityLabel(Strings.Space.photo)
                        Spacer()
                    }
                }.listRowBackground(Color.clear)
                Section(Strings.Space.nameSection) {
                    TextField(Strings.Space.namePlaceholder, text: $title).onChange(of: title) { value in if value.count > 128 { title = String(value.prefix(128)) } }
                }
                Section { TextField(Strings.Space.aboutPlaceholder, text: $about, axis: .vertical).lineLimit(3...6)
                    .onChange(of: about) { value in if value.count > 255 { about = String(value.prefix(255)) } }
                } header: { Text(Strings.Space.description) } footer: { Text(Strings.Space.descriptionNote) }
                Section {
                    Picker(Strings.Space.whoCanJoin, selection: $open) {
                        Text(Strings.Space.joinByLink).tag(false)
                        Text(Strings.Space.joinByName).tag(true)
                    }.pickerStyle(.inline).labelsHidden()
                } header: { Text(Strings.Space.whoCanJoin) } footer: {
                    Text(open ? Strings.Space.openNote : Strings.Space.closedNote)
                }
                if open {
                    Section {
                        TextField("cyberclub", text: $name).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable)
                            .onChange(of: name) { value in let clean = String(value.lowercased().prefix(32)); if clean != value { name = clean } }
                    } header: { Text(Strings.Space.handle) } footer: { Text(Strings.Space.handleNote) }
                }
            }
        }.pairxRows() }
        .navigationTitle(Strings.Chat.edit).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button(model.busy ? Strings.Space.saving : Strings.Common.done) { save() }.disabled(!valid || !changed || model.busy) }
        }
        .asksToSave(changed && !model.busy, asking: $asking, why: valid ? nil : Strings.Space.needsTitleHandle, closable: closable, save: save) { dismiss() }
        .framedPhotoPicker(isPresented: $picking, failed: { model.failure = (Strings.Space.photoChangeFailed, Strings.Group.photoOpenFailed) }) { jpeg in
            model.act(Strings.Space.photoChangeFailed) { try await $0.setSpacePhoto(model.id, jpeg: jpeg) }
        }
        .onAppear {
            guard !started, let space = model.space else { return }
            started = true; title = space.title; about = space.about; open = space.public_name != nil; name = space.public_name ?? ""
        }
        .failures(model)
    }
    private func save() {
        guard let space = model.space, valid, changed else { return }
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines), newAbout = about.trimmingCharacters(in: .whitespacesAndNewlines)
        let wanted = open ? name : ""
        let change: (ChatStore) async throws -> Void = { [id = model.id] in
            try await $0.editSpace(id, title: newTitle == space.title ? nil : newTitle, about: newAbout == space.about ? nil : newAbout,
                                   publicName: wanted == (space.public_name ?? "") ? nil : wanted)
        }
        // Who may join waits here for the server's answer; a name or a description alone does not.
        if wanted == (space.public_name ?? "") { model.change(Strings.Space.saveFailed, change); dismiss() }
        else { model.act(Strings.Space.saveFailed, done: { dismiss() }, change) }
    }
}

// MARK: - Channels

/// «Каналы»: the community's categories with their channels, as its page shows them. «Править» lets a finger move a channel within
/// its category or into another — dropped above every category it is in none; a category moves from its menu. A channel opens its
/// settings; «Новый канал» and «Новая категория» come first.
struct ChannelsView: View {
    @ObservedObject var model: CommunityModel
    @State private var editMode: EditMode = .inactive
    @State private var deleting: SpaceSection?

    /// The rows as one list: channels outside categories, then each category followed by its own.
    private var rows: [SpaceSection] {
        guard let space = model.space else { return [] }
        return SpaceLayout.groups(space).flatMap { group in (group.category.map { [$0] } ?? []) + group.sections }
    }

    var body: some View {
        List { Group {
            if let space = model.space {
                if editMode.isEditing {
                    Section { Text(Strings.Space.dragChat).font(.footnote).foregroundStyle(Color.friendsMuted) }
                } else {
                    Section {
                        NavigationLink { ChannelEditView(model: model, sectionID: nil, create: "channel") } label: { Label(Strings.Chat.newChat, systemImage: "plus") }
                        NavigationLink { ChannelEditView(model: model, sectionID: nil, create: "category") } label: { Label(Strings.Space.newSection, systemImage: "folder.badge.plus") }
                    }
                }
                Section {
                    ForEach(rows) { item in
                        if item.isCategory {
                            categoryRow(space, item).moveDisabled(true)
                        } else {
                            NavigationLink { ChannelEditView(model: model, sectionID: item.id) } label: {
                                Label(item.name, systemImage: CommunityKit.icon(item)).padding(.leading, item.category_id == nil ? 0 : 12)
                            }
                            .accessibilityLabel(CommunityKit.kind(item) + " " + item.name + (editMode.isEditing ? Strings.Space.dragSuffix : ""))
                        }
                    }
                    .onMove { from, to in move(from, to) }
                }
                if !space.sections.contains(where: { !$0.isCategory }) { Section { Text(Strings.Space.noChats).foregroundStyle(Color.friendsMuted) } }
            } else {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }.listRowBackground(Color.clear)
            }
        }.pairxRows() }
        .navigationTitle(Strings.Space.chatsAndSections).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .toolbar { ToolbarItem(placement: .primaryAction) { ListEditButton(mode: $editMode).disabled(model.space == nil) } }
        .environment(\.editMode, $editMode)
        .confirmationDialog(deleting.map { Strings.Space.deleteSectionNamed($0.name) } ?? "", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button(Strings.Space.deleteSection, role: .destructive) {
                guard let item = deleting else { return }
                model.act(Strings.Space.deleteFailedShort) { try await $0.deleteSection(model.id, item.id) }
            }
        } message: { Text(Strings.Space.sectionChatsStay) }
        .failures(model)
    }

    private func categoryRow(_ space: Space, _ category: SpaceSection) -> some View {
        let categories = space.sections.filter(\.isCategory)
        let index = categories.firstIndex { $0.id == category.id } ?? 0
        return HStack {
            Text(category.name.uppercased()).font(.footnote.weight(.semibold)).foregroundStyle(Color.friendsMuted)
            Spacer()
            Menu {
                NavigationLink { ChannelEditView(model: model, sectionID: nil, create: "channel", inCategory: category.id) } label: { Label(Strings.Space.addChat, systemImage: "plus") }
                NavigationLink { ChannelEditView(model: model, sectionID: category.id) } label: { Label(Strings.Chat.edit, systemImage: "pencil") }
                Button { moveCategory(space, index, -1) } label: { Label(Strings.Space.moveUp, systemImage: "arrow.up") }.disabled(index == 0)
                Button { moveCategory(space, index, 1) } label: { Label(Strings.Space.moveDown, systemImage: "arrow.down") }.disabled(index >= categories.count - 1)
                Button(role: .destructive) { deleting = category } label: { Label(Strings.Space.deleteSection, systemImage: "trash") }
            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }.accessibilityLabel(Strings.Space.sectionActions(category.name))
        }
    }

    /// A channel dropped somewhere: its category is the nearest one above it, none above every category.
    private func move(_ from: IndexSet, _ to: Int) {
        var list = rows
        list.move(fromOffsets: from, toOffset: to)
        var category: String?
        let order: [(id: String, category: String?)] = list.map { item in
            if item.isCategory { category = item.id; return (item.id, nil) }
            return (item.id, category)
        }
        model.change(Strings.Space.orderFailed) { try await $0.orderSections(model.id, order) }
    }

    private func moveCategory(_ space: Space, _ index: Int, _ delta: Int) {
        var groups = SpaceLayout.groups(space)
        let loose = groups.first { $0.category == nil }
        groups.removeAll { $0.category == nil }
        guard groups.indices.contains(index), groups.indices.contains(index + delta) else { return }
        groups.swapAt(index, index + delta)
        var order: [(id: String, category: String?)] = (loose?.sections ?? []).map { ($0.id, nil) }
        for group in groups {
            guard let category = group.category else { continue }
            order.append((category.id, nil))
            order += group.sections.map { ($0.id, category.id) }
        }
        model.change(Strings.Space.moveSectionFailed) { try await $0.orderSections(model.id, order) }
    }
}

/// A channel's settings, or a category's, or a new one (`create`: `channel` or `category`; `inCategory` places a new channel). A
/// channel: its kind (new only), name, topic, slow mode or a voice channel's limit, whether its permissions follow its category,
/// «Права канала» and its deletion. «Готово» or «Создать» saves; leaving with changes asks first.
struct ChannelEditView: View {
    @ObservedObject var model: CommunityModel
    let sectionID: String?
    var create: String? = nil
    var inCategory: String? = nil
    /// Opened in a sheet of its own (a channel's «Изменить» on the community's page): «Отмена» closes it.
    var closable = false
    @Environment(\.dismiss) private var dismiss
    @State private var started = false
    @State private var kind = "text"
    @State private var name = ""
    @State private var topic = ""
    @State private var category: String?
    @State private var slowMode = 0
    @State private var userLimit = 0
    @State private var synced = false
    @State private var asking = false
    @State private var deleting = false

    private var item: SpaceSection? { sectionID.flatMap { model.space?.item($0) } }
    private var isCategory: Bool { create == "category" || item?.isCategory == true }
    private var valid: Bool { (1...100).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).count) }
    private var changed: Bool {
        guard started else { return false }
        guard let item else { return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !topic.isEmpty }
        return name.trimmingCharacters(in: .whitespacesAndNewlines) != item.name || (!item.isCategory && (topic.trimmingCharacters(in: .whitespacesAndNewlines) != (item.topic ?? "")
            || slowMode != item.slow_mode || userLimit != item.user_limit || synced != item.synced))
    }
    private var title: String {
        if create == "category" { return Strings.Space.newSection }
        if create != nil { return Strings.Chat.newChat }
        return isCategory ? Strings.Space.section : Strings.Space.chat
    }

    var body: some View {
        Form { Group {
            if let space = model.space {
                if create == "channel" {
                    Section(Strings.Space.kind) {
                        Picker(Strings.Space.kind, selection: $kind) {
                            Text(Strings.Space.kindText).tag("text")
                            Text(Strings.Space.kindFeed).tag("feed")
                            Text(Strings.Space.kindVoice).tag("voice")
                        }.pickerStyle(.inline).labelsHidden()
                    }
                }
                Section(Strings.Space.nameSection) {
                    TextField(isCategory ? Strings.Space.sectionExample : Strings.Space.chatExample, text: $name)
                        .onChange(of: name) { value in if value.count > 100 { name = String(value.prefix(100)) } }
                }
                if !isCategory && kind != "voice" {
                    Section { TextField(Strings.Space.topicPlaceholder, text: $topic, axis: .vertical).lineLimit(2...5)
                        .onChange(of: topic) { value in if value.count > 1024 { topic = String(value.prefix(1024)) } }
                    } header: { Text(Strings.Space.topic) } footer: { Text(Strings.Space.topicNote) }
                }
                if create == "channel" {
                    Section(Strings.Space.section) {
                        Picker(Strings.Space.section, selection: $category) {
                            Text(Strings.Space.noSection).tag(String?.none)
                            ForEach(space.sections.filter(\.isCategory)) { Text($0.name).tag(String?.some($0.id)) }
                        }.pickerStyle(.inline).labelsHidden()
                    }
                }
                if !isCategory && kind != "voice" {
                    Section { Picker(Strings.Space.slowMode, selection: $slowMode) { ForEach(SlowMode.options, id: \.seconds) { Text($0.title).tag($0.seconds) } } } footer: {
                        Text(Strings.Space.slowModeNote)
                    }
                }
                if kind == "voice" && !isCategory {
                    Section { Picker(Strings.Space.userLimit, selection: $userLimit) { ForEach([0, 2, 5, 10, 25, 50, 99], id: \.self) { Text($0 == 0 ? Strings.Space.no : "\($0)").tag($0) } } } footer: {
                        Text(Strings.Space.userLimitNote)
                    }
                }
                if let item, !item.isCategory, let categoryID = item.category_id {
                    Section { Toggle(Strings.Space.synced, isOn: $synced) } footer: {
                        Text(synced ? Strings.Space.syncedNote(space.category(categoryID)?.name ?? "") : Strings.Space.ownNote)
                    }
                }
                if let item, space.canEditPermissions {
                    Section {
                        NavigationLink { PermissionsView(model: model, sectionID: item.id) } label: { Text(item.isCategory ? Strings.Space.sectionPermissions : Strings.Space.whoCan) }
                    }
                }
                // Deleting takes the right in the community, and in the chat itself where it was taken away.
                if let item, space.canManageSections, item.isCategory || CommunityPageView.mayEdit(item) {
                    Section { Button(item.isCategory ? Strings.Space.deleteSection : Strings.Space.deleteChat, role: .destructive) { deleting = true }.disabled(model.busy) }
                }
            }
        }.pairxRows() }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(model.busy ? Strings.Space.saving : sectionID == nil ? Strings.Chat.create : Strings.Common.done) { save() }.disabled(!valid || model.busy || (sectionID != nil && !changed))
            }
        }
        .asksToSave(changed && !model.busy, asking: $asking, why: valid ? nil : Strings.Space.needsName, closable: closable, save: save) { dismiss() }
        .confirmationDialog(deletingTitle, isPresented: $deleting, titleVisibility: .visible) {
            Button(item?.isCategory == true ? Strings.Space.deleteSection : Strings.Space.deleteChat, role: .destructive) {
                guard let item else { return }
                model.act(Strings.Space.deleteFailedShort, done: { dismiss() }) { try await $0.deleteSection(model.id, item.id) }
            }
        } message: {
            Text(item?.isCategory == true ? Strings.Space.sectionChatsStay : Strings.Space.chatDeleteNote)
        }
        .onAppear {
            guard !started else { return }
            started = true
            category = inCategory
            if let item {
                kind = item.kind ?? "text"; name = item.name; topic = item.topic ?? ""; category = item.category_id
                slowMode = item.slow_mode; userLimit = item.user_limit; synced = item.synced
            }
        }
        .failures(model)
    }
    private var deletingTitle: String {
        guard let item else { return "" }
        return item.isCategory ? Strings.Space.deleteSectionNamed(item.name) : Strings.Space.deleteChatNamed(item.name)
    }
    private func save() {
        guard valid else { return }
        let kindToSave = create == "category" ? "category" : kind
        let item = self.item, name = self.name, topic = self.topic, category = self.category
        let slowMode = self.slowMode, userLimit = self.userLimit, synced = self.synced
        let change: (ChatStore) async throws -> Void = { [id = model.id] store in
            try await store.saveSection(id, section: item, kind: item == nil ? kindToSave : nil, name: name, topic: topic,
                                        categoryID: item == nil ? category : nil, synced: item?.isCategory == true ? item?.synced : (item == nil ? category != nil : synced),
                                        slowMode: slowMode, userLimit: userLimit)
        }
        // A new channel, and whose permissions one follows, wait here for the server's answer.
        if let item, item.isCategory || synced == item.synced { model.change(Strings.Space.saveFailed, change); dismiss() }
        else { model.act(item == nil ? Strings.Space.createFailed : Strings.Space.saveFailed, done: { dismiss() }, change) }
    }
}

/// «Права канала» (or of a category): what «@все», each role and some people may do in it beyond the community's own. A target opens its switches; one more is added from the roles or the community's people. A channel following its
/// category shows the category's.
struct PermissionsView: View {
    @ObservedObject var model: CommunityModel
    let sectionID: String
    @State private var names: [String: String] = [:]
    @State private var adding = false
    @State private var picking = false
    @State private var target: (kind: String, id: String, name: String)?

    var body: some View {
        List { Group {
            if let space = model.space, let item = space.item(sectionID) {
                let source = item.synced ? space.category(item.category_id) ?? item : item
                if source.id != item.id {
                    Section { Text(Strings.Space.inheritedNote(source.name)).foregroundStyle(Color.friendsMuted) }
                }
                Section(Strings.Space.rolesAndMembers) {
                    row(Strings.Mention.everyone, source.overrides.first { $0.target_kind == "role" && $0.target_id == space.id }) { target = ("role", space.id, Strings.Mention.everyone) }
                    ForEach(space.roles) { role in
                        if let o = source.overrides.first(where: { $0.target_kind == "role" && $0.target_id == role.id }) {
                            row(role.name, o) { target = ("role", role.id, role.name) }
                        }
                    }
                    ForEach(source.overrides.filter { $0.target_kind == "member" }, id: \.target_id) { o in
                        let name = names[o.target_id] ?? o.name ?? Strings.ChatSearch.member
                        row(name, o) { target = ("member", o.target_id, name) }
                    }
                }
                Section {
                    Button(Strings.Space.addOverride) { adding = true }.disabled(model.busy)
                } footer: { Text(Strings.Space.overrideNote) }
                    .confirmationDialog(Strings.Space.whose, isPresented: $adding, titleVisibility: .visible) {
                        let taken = Set(source.overrides.filter { $0.target_kind == "role" }.map(\.target_id))
                        ForEach(space.roles.filter { !taken.contains($0.id) }) { role in Button(role.name) { target = ("role", role.id, role.name) } }
                        Button(Strings.Space.memberEllipsis) { picking = true }
                    }
            }
        }.pairxRows() }
        .navigationTitle(model.space?.item(sectionID)?.isCategory == true ? Strings.Space.sectionPermissions : Strings.Space.whoCan).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .navigationDestination(isPresented: Binding(get: { target != nil }, set: { if !$0 { target = nil } })) {
            if let target { PermissionTargetView(model: model, sectionID: sectionID, kind: target.kind, target: target.id, name: target.name) }
        }
        .navigationDestination(isPresented: $picking) {
            MemberPickView(model: model) { member in names[member.id] = member.name; picking = false; target = ("member", member.id, member.name) }
        }
        .task {
            // The people with their own permissions here come with their names; an older server leaves them out.
            guard let space = model.space, let item = space.item(sectionID),
                  (item.synced ? space.category(item.category_id) ?? item : item).overrides.contains(where: { $0.target_kind == "member" && $0.name == nil }) else { return }
            guard let store = model.store, let page = try? await store.spaceMembers(model.id) else { return }
            for member in page.members { names[member.id] = member.name }
        }
        .failures(model)
    }
    private func row(_ title: String, _ o: SpaceOverride?, open: @escaping () -> Void) -> some View {
        Button(action: open) { LabeledContent(title, value: Self.summary(o)) }.foregroundStyle(Color.friendsText)
    }
    static func summary(_ o: SpaceOverride?) -> String {
        guard let o, o.allow != 0 || o.deny != 0 else { return Strings.Space.asCommunity }
        var parts: [String] = []
        if o.allow.nonzeroBitCount > 0 { parts.append(Strings.Space.allowedCount(o.allow.nonzeroBitCount)) }
        if o.deny.nonzeroBitCount > 0 { parts.append(Strings.Space.deniedCount(o.deny.nonzeroBitCount)) }
        let line = parts.joined(separator: ", ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }
}

/// One role's or person's switches in a channel: each right denied, as the community gives it, or allowed — Discord's three
/// positions. Rights I do not have are shown, not changed. «Готово» replaces the channel's permissions with this one changed.
struct PermissionTargetView: View {
    @ObservedObject var model: CommunityModel
    let sectionID: String
    let kind: String
    let target: String
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var started = false
    @State private var allow = 0
    @State private var deny = 0
    @State private var asking = false
    private var before: SpaceOverride? {
        guard let space = model.space, let item = space.item(sectionID) else { return nil }
        let source = item.synced ? space.category(item.category_id) ?? item : item
        return source.overrides.first { $0.target_kind == kind && $0.target_id == target }
    }
    private var changed: Bool { started && (allow != (before?.allow ?? 0) || deny != (before?.deny ?? 0)) }

    var body: some View {
        Form { Group {
            if let space = model.space, let item = space.item(sectionID) {
                ForEach(SpaceRightsText.section(item.isCategory ? nil : item.kind), id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.rights, id: \.bit) { right in
                            let state = allow & right.bit != 0 ? 1 : deny & right.bit != 0 ? -1 : 0
                            VStack(alignment: .leading, spacing: 6) {
                                Text(right.label)
                                Picker(right.label, selection: Binding(get: { state }, set: { value in
                                    allow &= ~right.bit; deny &= ~right.bit
                                    if value == 1 { allow |= right.bit } else if value == -1 { deny |= right.bit }
                                })) {
                                    // Symbols, not typed marks.
                                    Image(systemName: "xmark").tag(-1).accessibilityLabel(Strings.Space.denied)
                                    Image(systemName: "minus").tag(0).accessibilityLabel(Strings.Space.asCommunityLower)
                                    Image(systemName: "checkmark").tag(1).accessibilityLabel(Strings.Space.allowed)
                                }.pickerStyle(.segmented).disabled(model.busy || !space.mayGrant(right.bit))
                            }.padding(.vertical, 2)
                        }
                    }
                }
                if kind == "member" || target != space.id {
                    Section { Button(Strings.Space.removeOverride, role: .destructive) { allow = 0; deny = 0; save() }.disabled(model.busy) }
                }
            }
        }.pairxRows() }
        .navigationTitle(name).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(model.busy ? Strings.Space.saving : Strings.Common.done) { save() }.disabled(model.busy || !changed) } }
        .asksToSave(changed && !model.busy, asking: $asking, save: save) { dismiss() }
        .onAppear {
            guard !started else { return }
            started = true; allow = before?.allow ?? 0; deny = before?.deny ?? 0
        }
        .failures(model)
    }
    private func save() {
        guard let space = model.space, let item = space.item(sectionID) else { return }
        let source = item.synced ? space.category(item.category_id) ?? item : item
        var next = source.overrides.filter { !($0.target_kind == kind && $0.target_id == target) }
        if allow != 0 || deny != 0 { next.append(SpaceOverride(target_kind: kind, target_id: target, allow: allow, deny: deny, name: kind == "member" ? name : nil)) }
        model.act(Strings.Space.permissionsFailed, done: { dismiss() }) { try await $0.setSectionPermissions(model.id, sectionID, next) }
    }
}

// MARK: - Roles

/// «Роли»: the community's roles, highest first — the order is the hierarchy, a role manages those below it. «Править» lets a finger
/// move the roles below my highest; those above stay put. «@все» is last: the rights of everyone.
struct RolesView: View {
    @ObservedObject var model: CommunityModel
    @State private var editMode: EditMode = .inactive
    var body: some View {
        List { Group {
            if let space = model.space {
                if !editMode.isEditing && space.canAddRole {
                    Section { NavigationLink { RoleEditView(model: model, roleID: nil) } label: { Label(Strings.Space.newRole, systemImage: "plus") } }
                }
                Section {
                    ForEach(space.roles) { role in
                        NavigationLink { RoleEditView(model: model, roleID: role.id) } label: { roleLabel(role, editable: space.canEdit(role)) }
                            .moveDisabled(!space.canEdit(role))
                    }
                    .onMove { from, to in
                        var ids = space.roles.map(\.id)
                        ids.move(fromOffsets: from, toOffset: to)
                        // Roles above mine stay where they were.
                        let fixed = space.roles.enumerated().filter { !space.canEdit($0.element) }
                        guard fixed.allSatisfy({ ids[$0.offset] == $0.element.id }) else { return }
                        model.change(Strings.Space.orderFailed) { try await $0.orderRoles(model.id, ids) }
                    }
                } footer: {
                    Text(editMode.isEditing ? Strings.Space.dragRole
                         : Strings.Space.rolesNote)
                }
                if let everyone = space.everyone {
                    Section {
                        NavigationLink { RoleEditView(model: model, roleID: everyone.id) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(Strings.Mention.everyone)
                                Text(Strings.Space.everyonePermissions).font(.footnote).foregroundStyle(Color.friendsMuted)
                            }
                        }
                    }
                }
            }
        }.pairxRows() }
        .navigationTitle(Strings.Space.roles).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .toolbar { if model.space?.roles.contains(where: { model.space?.canEdit($0) == true }) == true { ToolbarItem(placement: .primaryAction) { ListEditButton(mode: $editMode) } } }
        .environment(\.editMode, $editMode)
        .failures(model)
    }
    private func roleLabel(_ role: SpaceRole, editable: Bool) -> some View {
        HStack(spacing: 12) {
            Circle().fill(role.color.map { Color(uiColor: UIAvatarView.paletteGradient(forSeed: $0).bottom) } ?? Color.friendsMuted).frame(width: 14, height: 14)
            Text(role.name)
            Spacer(minLength: 6)
            if let count = role.member_count { Text(CommunitiesPresentation.members(count)).font(.footnote).foregroundStyle(Color.friendsMuted) }
            if !editable { Image(systemName: "lock.fill").font(.caption).foregroundStyle(Color.friendsMuted) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(role.name + (role.member_count.map { ", " + CommunitiesPresentation.members($0) } ?? "") + (editable ? "" : Strings.Space.aboveYours))
    }
}

/// A role, new (`roleID` nil) or as it is: its name, colour, whether its members show apart and may be mentioned, and its rights by
/// group. «@все» has only rights. A role at or above mine, or a right I lack, is shown and not changed.
struct RoleEditView: View {
    @ObservedObject var model: CommunityModel
    let roleID: String?
    @Environment(\.dismiss) private var dismiss
    @State private var started = false
    @State private var name = ""
    @State private var color: Int?
    @State private var hoist = false
    @State private var mentionable = false
    @State private var selfAssignable = false
    @State private var permissions = 0
    @State private var asking = false
    @State private var deleting = false
    private var role: SpaceRole? { roleID.flatMap { model.space?.role($0) } }
    private var everyone: Bool { roleID != nil && roleID == model.space?.id }
    private var editable: Bool { roleID == nil || role.map { model.space?.canEdit($0) == true } == true }
    private var valid: Bool { everyone || (1...64).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).count) }
    private var changed: Bool {
        guard started else { return false }
        guard let role else { return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return name.trimmingCharacters(in: .whitespacesAndNewlines) != role.name || color != role.color || hoist != role.hoist || mentionable != role.mentionable
            || selfAssignable != role.self_assignable || permissions != role.permissions
    }

    var body: some View {
        Form { Group {
            if let space = model.space {
                if !editable { Section { Text(Strings.Space.roleNotEditable).foregroundStyle(Color.friendsMuted) } }
                if !everyone {
                    Section(Strings.Space.nameSection) {
                        TextField(Strings.Space.roleExample, text: $name).disabled(!editable)
                            .onChange(of: name) { value in if value.count > 64 { name = String(value.prefix(64)) } }
                    }
                    Section { colors } header: { Text(Strings.Space.color) } footer: { Text(Strings.Space.colorNote) }
                    Section {
                        Toggle(Strings.Space.hoist, isOn: $hoist).disabled(!editable)
                        Toggle(Strings.Space.mentionable, isOn: $mentionable).disabled(!editable)
                    } footer: {
                        Text(Strings.Space.hoistNote)
                    }
                    Section {
                        // Not with rights I do not have: the server refuses to give them out for me.
                        Toggle(Strings.Space.selfAssignable, isOn: $selfAssignable).disabled(!editable || (!selfAssignable && !space.mayGrant(permissions)))
                    } footer: { Text(Strings.Space.selfAssignableNote) }
                } else {
                    Section { Text(Strings.Space.everyoneNote).foregroundStyle(Color.friendsMuted) }
                }
                ForEach(SpaceRightsText.role, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.rights, id: \.bit) { right in
                            Toggle(right.label, isOn: Binding(get: { permissions & right.bit != 0 }, set: { on in
                                if on { permissions |= right.bit } else { permissions &= ~right.bit }
                            })).disabled(!editable || model.busy || !space.mayGrant(right.bit))
                        }
                    }
                }
                if !everyone {
                    Section {
                        Toggle(Strings.Space.admin, isOn: Binding(get: { permissions & SpaceRights.admin != 0 }, set: { on in
                            if on { permissions |= SpaceRights.admin } else { permissions &= ~SpaceRights.admin }
                        })).disabled(!editable || model.busy || !space.mayGrant(SpaceRights.admin))
                    } header: { Text(Strings.Space.special) } footer: {
                        Text(Strings.Space.adminNote)
                    }
                }
                if let role, !everyone, editable {
                    Section { Button(Strings.Space.deleteRole, role: .destructive) { deleting = true }.disabled(model.busy) }
                        .confirmationDialog(Strings.Space.deleteRoleNamed(role.name), isPresented: $deleting, titleVisibility: .visible) {
                            Button(Strings.Space.deleteRole, role: .destructive) { model.act(Strings.Space.deleteRoleFailed, done: { dismiss() }) { try await $0.deleteRole(model.id, role.id) } }
                        } message: { Text(Strings.Space.deleteRoleNote) }
                }
            }
        }.pairxRows() }
        .navigationTitle(roleID == nil ? Strings.Space.newRole : everyone ? Strings.Mention.everyone : Strings.Space.role).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .toolbar {
            if editable {
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.busy ? Strings.Space.saving : roleID == nil ? Strings.Chat.create : Strings.Common.done) { save() }.disabled(!valid || model.busy || (roleID != nil && !changed))
                }
            }
        }
        .asksToSave(changed && editable && !model.busy, asking: $asking, why: valid ? nil : Strings.Space.needsRoleName, save: save) { dismiss() }
        .onAppear {
            guard !started else { return }
            started = true
            if let role { name = role.name; color = role.color; hoist = role.hoist; mentionable = role.mentionable; selfAssignable = role.self_assignable; permissions = role.permissions }
            else { permissions = model.space?.everyone?.permissions ?? 0 }
        }
        .failures(model)
    }

    private var colors: some View {
        // Eight share the row: with a width of their own they ran past its edges.
        HStack(spacing: 0) {
            ForEach([Int?.none] + (0...6).map { Optional($0) }, id: \.self) { choice in
                let on = color == choice
                Button { color = choice } label: {
                    Circle().fill(choice.map { Color(uiColor: UIAvatarView.paletteGradient(forSeed: $0).bottom) } ?? Color.friendsMuted.opacity(0.4))
                        .frame(width: 28, height: 28)
                        .overlay(Circle().strokeBorder(Color.friendsText, lineWidth: on ? 2 : 0).padding(-4))
                        .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(!editable)
                .accessibilityLabel((choice.map { SpaceRoleColors.names[$0] } ?? Strings.Space.noColor) + (on ? Strings.Space.selectedSuffix : ""))
            }
        }
    }

    private func save() {
        guard valid else { return }
        let role = self.role, name = everyone ? "" : self.name, color = self.color, permissions = self.permissions, hoist = self.hoist, mentionable = self.mentionable
        let selfAssignable = everyone ? nil : self.selfAssignable
        let change: (ChatStore) async throws -> Void = { [id = model.id] in
            try await $0.saveRole(id, role: role, name: name, color: color, permissions: permissions, hoist: hoist, mentionable: mentionable, selfAssignable: selfAssignable)
        }
        // What a role may do waits here for the server's answer; its name and look do not.
        if let role, role.permissions == permissions, selfAssignable == nil || selfAssignable == role.self_assignable { model.change(Strings.Space.saveRoleFailed, change); dismiss() }
        else { model.act(roleID == nil ? Strings.Space.createRoleFailed : Strings.Space.saveRoleFailed, done: { dismiss() }, change) }
    }
}
