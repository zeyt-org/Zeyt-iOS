import SwiftUI

/// Shared folders on the iPhone (the plan «Общие папки на iPhone», approved 03.12; the design notes as on
/// the Mac): «Общие», the people's sheet «Поделиться», the block «Доступ» of the details and the card «… вышел из чата».

enum FilesShareText {
    /// Why an invitation was not made, in the person's words (drive-design 0488aedb7); `member` is said quietly beside
    /// the person, the rest as a muted line under the field.
    static func refusal(_ code: String) -> String {
        switch code {
        case "member": Strings.Files.inviteMember
        case "forbidden": Strings.Files.inviteForbidden
        case "bad_invitee": Strings.Files.inviteBadInvitee
        case "rate_limited": Strings.Files.inviteRateLimited
        case "not_member": Strings.Files.inviteNotMember
        case "share_deleted": Strings.Files.inviteShareDeleted
        case "offline": Strings.Files.inviteOffline
        default: Strings.Files.inviteFailed
        }
    }

    static let assignable = ["view", "edit", "manage"]
    static func role(_ role: String) -> String {
        switch role {
        case "owner": Strings.Files.roleOwner
        case "manage": Strings.Files.roleManage
        case "edit": Strings.Files.roleEdit
        default: Strings.Files.roleView
        }
    }
    /// A person as the chats know them: «Вы» for me, «Участник» until the name is known.
    @MainActor static func name(_ store: FilesShareStore, _ account: String) -> String {
        if account == store.me { return Strings.Files.you }
        return store.name(account) ?? Strings.Files.someone
    }
    /// «Правка · 3 человека» of a folder, «Общий · Просмотр · 3 человека» of a file shared alone.
    @MainActor static func line(_ store: FilesShareStore, _ row: FilesShareRow) -> String {
        var parts: [String] = []
        if !row.isFolder { parts.append(Strings.Files.sharedMarkFile) }
        parts.append(row.role == "owner" ? Strings.Files.roleOwner : role(row.role))
        let count = store.count(row.id)
        if count > 0 { parts.append(Strings.Files.people(count)) }
        return parts.joined(separator: " · ")
    }
}

// MARK: «Общие»

struct FilesSharedPage: View {
    @ObservedObject var model: FilesPresentation
    let push: (String) -> Void
    let bottom: CGFloat
    @StateObject private var actions = FilesActions()

    var body: some View {
        let shares = model.shares
        List {
            if !shares.departures.isEmpty {
                Section { ForEach(shares.departures) { FilesDepartureCard(model: model, departure: $0) } }.listRowBackground(FilesLook.surface)
            }
            if !shares.invites.isEmpty {
                Section { ForEach(shares.invites) { FilesInviteRowView(model: model, invite: $0) } }.listRowBackground(FilesLook.surface)
            }
            if !shares.folders.isEmpty {
                Section { ForEach(shares.folders) { row($0) } }.listRowBackground(FilesLook.surface)
            }
            if !shares.files.isEmpty {
                Section { ForEach(shares.files) { row($0) } }.listRowBackground(FilesLook.surface)
            }
            if shares.isEmpty {
                if shares.loading {
                    FilesLoading()
                } else if shares.failed {
                    FilesEmpty(scene: .error, title: Strings.Files.loadFailed, note: Strings.Files.listFailedNote, button: Strings.Files.retry) {
                        shares.refresh()
                    }
                } else {
                    FilesEmpty(scene: .folderFiles, title: Strings.Files.sharedEmptyTitle, note: Strings.Files.sharedEmptyNotePhone)
                }
            }
        }
        .filesList(bottom: bottom)
        .onAppear { shares.refresh() }
        .refreshable { await shares.reloadNow() }
        .modifier(FilesActionSheets(model: model, actions: actions, folder: ""))
    }

    private func row(_ row: FilesShareRow) -> some View {
        let shares = model.shares
        return Button {
            guard let place = shares.places[row.id] else { return }
            if row.isFolder { push("files:folder:" + place) }
            else if let entry = model.store.entry(place) { Task { await FilesOpen.open(entry, model: model, actions: actions) } }
        } label: { FilesShareRowView(model: model, row: row) }
        .buttonStyle(.plain)
        .contextMenu {
            Button { actions.sharing = target(row) } label: { Label(Strings.Files.sharePeople, systemImage: "person.badge.plus") }
        }
        .swipeActions(edge: .trailing) {
            Button { actions.sharing = target(row) } label: { Label(Strings.Files.sharePeople, systemImage: "person.badge.plus") }
        }
    }

    private func target(_ row: FilesShareRow) -> FilesShareTarget {
        FilesShareTarget(share: row.id, entry: nil, name: model.shares.title(row), isFolder: row.isFolder)
    }
}

/// A share in «Общие»: a shared folder's own icon and «Правка · 3 человека»; a file shared alone keeps its kind's icon
/// and wears the mark «Общий» (the designer, 03.12).
struct FilesShareRowView: View {
    @ObservedObject var model: FilesPresentation
    let row: FilesShareRow
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let shares = model.shares
        let name = shares.title(row)
        HStack(spacing: 12) {
            if row.isFolder, let icon = FilesLook.icon("type-folder-shared") {
                icon.resizable().scaledToFit().foregroundStyle(FilesLook.text).frame(width: 32, height: 32).accessibilityHidden(true)
            } else {
                FilesIcon(entry: FilesEntry(id: name, name: name, isFolder: row.isFolder, size: nil, modified: nil, state: .cloud, downloaded: false))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.body).foregroundStyle(FilesLook.text).lineLimit(typeSize.isAccessibilitySize ? 2 : 1).truncationMode(.middle)
                HStack(spacing: 5) {
                    if !row.isFolder { FilesStateMark(state: "shared") }
                    Text(FilesShareText.line(shares, row)).font(.footnote).foregroundStyle(FilesLook.muted).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                }
            }
            Spacer(minLength: 4)
            if row.isFolder { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(FilesLook.muted.opacity(0.6)) }
        }
        .padding(.vertical, 2).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// «Аня приглашает в «Проект» · Правка»: «Принять» the main button, «Отклонить» quiet; one without a key waits for the
/// inviter to open Zeyt.
struct FilesInviteRowView: View {
    @ObservedObject var model: FilesPresentation
    let invite: FilesInviteRow
    @State private var working = false

    var body: some View {
        let shares = model.shares
        let inviter = FilesShareText.name(shares, invite.inviter)
        VStack(alignment: .leading, spacing: 8) {
            FilesText(Strings.Files.invites(inviter, invite.name ?? Strings.Files.sharedFolder)).font(.body).foregroundStyle(FilesLook.text)
            Text(invite.sealed ? FilesShareText.role(invite.role) : Strings.Files.waitsForOpen(inviter))
                .font(.footnote).foregroundStyle(FilesLook.muted)
            FilesButtonRow {
                if working { FilesRing(side: 20) }
                else {
                    if invite.sealed { Button(Strings.Files.accept) { act { await shares.accept(invite) } }.filesButton(prominent: true) }
                    Button(Strings.Files.decline) { act { await shares.decline(invite) } }.filesButton()
                }
            }.font(.subheadline.weight(.medium)).padding(.top, 2)
        }.padding(.vertical, 6)
    }

    private func act(_ work: @escaping () async -> Bool) {
        guard !working else { return }
        working = true
        Task { _ = await work(); working = false }
    }
}

/// «Борис больше не в чате «Курс». Доступ к «Проект» остался.»: «Закрыть доступ» is an ordinary
/// button, the action can be undone by inviting again; «Оставить» is quiet and remembered.
struct FilesDepartureCard: View {
    @ObservedObject var model: FilesPresentation
    let departure: FilesShareDeparture
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let shares = model.shares
        let name = FilesShareText.name(shares, departure.account)
        let share = shares.row(departure.share).map(shares.title) ?? ""
        // As on the Mac and Android: the shared folder's mark, the title, what stays; «Оставить» quiet on the left,
        // «Закрыть доступ» the capsule on the right.
        // The accessibility sizes: the mark above, so a long word of the title has the card's whole width.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            FilesLook.image("type-folder-shared").resizable().scaledToFit().foregroundStyle(FilesLook.text)
                .frame(width: 24, height: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                FilesText(Strings.Files.leftChat(name, departure.chatName)).font(.body.weight(.semibold)).foregroundStyle(FilesLook.text)
                FilesText(Strings.Files.leftChatAccess(share)).font(.footnote).foregroundStyle(FilesLook.muted)
                FilesButtonRow {
                    // 44 pt to touch, inside the label: a frame around the button does not grow it.
                    Button { shares.keep(departure) } label: { Text(Strings.Files.keepAccess).frame(minHeight: 44).contentShape(Rectangle()) }
                        .buttonStyle(.borderless).foregroundStyle(FilesLook.muted)
                    if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                    Button(Strings.Files.closeAccess) { Task { _ = await shares.remove(departure.share, departure.account) } }.filesButton()
                }.font(.subheadline.weight(.medium)).padding(.top, 2)
            }
        }.padding(.vertical, 6)
    }
}

// MARK: «Поделиться»

/// The people of a share (§1.2 of the Mac's, as a system sheet): add people with a role, the people with access and
/// their roles, the invitations waiting and the requests. Everything applies at once; «Готово» only closes.
struct FilesPeopleSheet: View {
    @ObservedObject var model: FilesPresentation
    let target: FilesShareTarget
    @Environment(\.dismiss) private var dismiss
    @State private var share: String?
    @State private var query = ""
    @State private var found: [FilesSharePerson] = []
    @State private var chosen: FilesSharePerson?
    @State private var role = "view"
    @State private var inviting = false
    @State private var notice: String?
    /// The person the server said already has the access: «Уже есть доступ» beside them, no warning.
    @State private var hasAccess: String?
    @State private var closing: FilesShareDetail.Member?
    @State private var leaving = false
    /// «Место»: the owner's alone, as the Mac's details; nil until read, for anyone else and when it did not answer.
    @State private var usage: [FilesUsageRow]?
    @StateObject private var links = FilesLinksUI()
    @FocusState private var searching: Bool

    var body: some View {
        let shares = model.shares
        NavigationStack {
            List {
                if shares.preparing == target.id {
                    Section {
                        HStack(spacing: 12) {
                            FilesStateMark(state: "saving", side: 24)
                            FilesText(Strings.Files.preparing).foregroundStyle(FilesLook.text)
                        }.padding(.vertical, 4)
                    }.listRowBackground(FilesLook.surface)
                }
                if let share, shares.canManage(share), let asks = shares.asks[share], !asks.isEmpty {
                    Section { ForEach(asks) { askRow(share, $0) } }.listRowBackground(FilesLook.surface)
                }
                if share == nil || shares.canManage(share!) { addSection }
                if let share { peopleSection(share) }
                // Links for people without Zeyt: a share's managers alone see and make them.
                if let share, shares.canManage(share) { FilesLinksSection(model: model, share: share, ui: links) }
                if let usage, !usage.isEmpty { usageSection(usage) }
                // The folder's bin, as the Mac's «Корзина папки…»: what its members deleted, and who.
                if let share, shares.row(share)?.isFolder == true {
                    Section {
                        NavigationLink {
                            FilesBinPage(model: model, bottom: 0, share: share)
                                .navigationTitle(Strings.Files.shareBinTitle(shares.row(share).map(shares.title) ?? target.name))
                                .navigationBarTitleDisplayMode(.inline)
                        } label: {
                            Label(Strings.Files.shareBin, systemImage: "trash").foregroundStyle(FilesLook.text)
                        }
                    }.listRowBackground(FilesLook.surface)
                }
                if let share, !shares.isOwner(share), shares.row(share) != nil {
                    Section {
                        Button(leaveTitle, role: .destructive) { leaving = true }
                    }.listRowBackground(FilesLook.surface)
                }
            }
            .scrollContentBackground(.hidden).background(FilesLook.background)
            // Only who may share it is offered «Поделиться»; «Правка» and «Просмотр» see the access.
            .navigationTitle(share.map { shares.canManage($0) } ?? true ? Strings.Files.shareTitle(target.name) : Strings.Files.accessTo(target.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(Strings.Common.done) { dismiss() } } }
            .task(id: query) {
                try? await Task.sleep(nanoseconds: 250_000_000)
                found = await shares.people(query)
            }
            .alert(Strings.Files.closeAccessQuestion(target.name), isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } })) {
                Button(Strings.Common.cancel, role: .cancel) {}
                if let member = closing, let share {
                    Button(Strings.Files.closeAccess, role: .destructive) { Task { _ = await shares.remove(share, member.account) } }
                }
            } message: {
                if let member = closing { FilesText(Strings.Files.closeAccessNote(FilesShareText.name(shares, member.account))) }
            }
            .alert(leaveTitle, isPresented: $leaving) {
                Button(Strings.Common.cancel, role: .cancel) {}
                if let share { Button(leaveTitle, role: .destructive) { Task { if await shares.leave(share) { dismiss() } } } }
            }
            .filesLinkSheets(links, shares: shares, share: share)
            .task(id: share) { usage = nil; if let share { usage = await shares.usage(share) } }
        }
        .onAppear { share = target.share }
        // What a role, «Закрыть доступ» or «Отозвать» came to when it did not go through (the list shows it when it did):
        // the sheet covers the page's own capsule.
        .modifier(FilesBanner(model: model, capsule: false))
    }

    // «Добавить людей»: a person from the contacts, a role, «Пригласить» — the only main button, off until someone is chosen.
    private var addSection: some View {
        Section {
            TextField(Strings.Files.addPeople, text: $query).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($searching)
            // The people appear while one looks for them, without those who already have access or an invitation.
            ForEach(searching || !query.isEmpty ? Array(candidates.prefix(5)) : (chosen.map { [$0] } ?? [])) { person in
                Button { chosen = chosen == person ? nil : person } label: {
                    HStack(spacing: 12) {
                        FriendsAvatar(name: person.name, image: nil, size: 32, id: FriendsAvatar.chatID(account: person.account))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(person.name).foregroundStyle(FilesLook.text)
                            if let username = person.username { Text("@" + username).font(.footnote).foregroundStyle(FilesLook.muted) }
                        }
                        Spacer()
                        if hasAccess == person.account { FilesText(Strings.Files.inviteMember).font(.footnote).foregroundStyle(FilesLook.muted) }
                        else if chosen == person { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(FilesLook.text) }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(chosen == person ? .isSelected : [])
            }
            FilesPersonLine {
                Menu {
                    Picker(Strings.Files.role, selection: $role) { ForEach(FilesShareText.assignable, id: \.self) { Text(FilesShareText.role($0)).tag($0) } }
                } label: {
                    HStack(spacing: 4) { Text(FilesShareText.role(role)); Image(systemName: "chevron.up.chevron.down").font(.caption) }
                        .foregroundStyle(FilesLook.text)
                }
            } end: {
                if inviting { FilesRing(side: 20) }
                else { Button(Strings.Files.invite) { invite() }.filesButton(prominent: true).disabled(chosen == nil) }
            }
            if let notice { FilesText(notice).font(.footnote).foregroundStyle(FilesLook.muted) }
        }
            .listRowBackground(FilesLook.surface)
    }

    /// A file shared alone is left as a file, not as a folder (the Mac's wording).
    private var leaveTitle: String { target.isFolder ? Strings.Files.leaveShare : Strings.Files.leaveFile }

    private var candidates: [FilesSharePerson] {
        guard let share else { return found }
        let detail = model.shares.details[share]
        let taken = Set((detail?.members.map(\.account) ?? []) + (detail?.pending.map(\.invitee) ?? []))
        return found.filter { !taken.contains($0.account) }
    }

    private func peopleSection(_ share: String) -> some View {
        let shares = model.shares
        let manage = shares.canManage(share)
        return Section {
            ForEach(shares.members(share)) { member in
                FilesPersonLine {
                    HStack(spacing: 12) {
                        avatar(member.account)
                        Text(FilesShareText.name(shares, member.account)).foregroundStyle(FilesLook.text).lineLimit(2)
                    }
                } end: {
                    if member.role == "owner" || member.account == shares.me || !manage {
                        Text(FilesShareText.role(member.role)).font(.subheadline).foregroundStyle(FilesLook.muted)
                    } else {
                        Menu {
                            ForEach(FilesShareText.assignable, id: \.self) { next in
                                Button { Task { _ = await shares.setRole(share, member.account, next) } } label: {
                                    if next == member.role { Label(FilesShareText.role(next), systemImage: "checkmark") } else { Text(FilesShareText.role(next)) }
                                }
                            }
                            Divider()
                            Button(Strings.Files.closeAccess, role: .destructive) { closing = member }
                        } label: { roleLabel(member.role) }
                    }
                }.accessibilityElement(children: .combine)
            }
            ForEach(shares.details[share]?.pending ?? []) { pending in
                FilesPersonLine {
                    HStack(spacing: 12) {
                        avatar(pending.invitee).opacity(0.5)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(FilesShareText.name(shares, pending.invitee)).foregroundStyle(FilesLook.muted).lineLimit(2)
                            Text(pending.sealed ? Strings.Files.pending(FilesShareText.role(pending.role)) : Strings.Files.pendingNoFiles)
                                .font(.footnote).foregroundStyle(FilesLook.muted)
                        }
                    }
                } end: {
                    if manage {
                        // «Отозвать» in the menu too: a swipe alone is not found without a hint (the designer, 03.12).
                        Menu {
                            Button(Strings.Files.revoke, role: .destructive) { Task { _ = await shares.revoke(share, pending.id) } }
                        } label: { roleLabel(pending.role) }
                    }
                }
                .swipeActions(edge: .trailing) {
                    if manage { Button(Strings.Files.revoke, role: .destructive) { Task { _ = await shares.revoke(share, pending.id) } }.tint(.red) }
                }
            }
        } header: { FilesHeader(Strings.Files.whoHasAccess.trimmingCharacters(in: ["…"])) }
            .listRowBackground(FilesLook.surface)
    }

    private func askRow(_ share: String, _ ask: FilesAccessAsk) -> some View {
        let shares = model.shares
        return VStack(alignment: .leading, spacing: 8) {
            FilesText(Strings.Files.asksAccess(FilesShareText.name(shares, ask.account)) + " · " + FilesShareText.role(ask.role))
                .foregroundStyle(FilesLook.text)
            FilesButtonRow {
                Button(Strings.Files.grantAccess) {
                    Task {
                        switch await shares.grant(share, ask) {
                        case .done: notice = nil
                        case .keyChanged: notice = Strings.Files.keyChangedInvite(FilesShareText.name(shares, ask.account))
                        case .failed: notice = Strings.Files.inviteFailed
                        case .docMoving: notice = Strings.Files.docMoving
                        case .unanswered: notice = Strings.Files.unanswered
                        // Has the access already: the ask is answered.
                        case .refused("member"): notice = nil; _ = await shares.dismiss(share, ask)
                        case .refused(let code): notice = FilesShareText.refusal(code)
                        }
                    }
                }.filesButton()
                Button { Task { _ = await shares.dismiss(share, ask) } } label: { Text(Strings.Files.decline).frame(minHeight: 44).contentShape(Rectangle()) }
                    .buttonStyle(.borderless).foregroundStyle(FilesLook.text)
            }.font(.subheadline.weight(.medium))
        }.padding(.vertical, 4)
    }

    private func roleLabel(_ role: String) -> some View {
        HStack(spacing: 3) { Text(FilesShareText.role(role)); Image(systemName: "chevron.up.chevron.down").font(.caption2) }
            .font(.subheadline).foregroundStyle(FilesLook.muted)
    }

    /// «Место»: who takes how much of my storage here, largest first; the sum in the heading, the bin and earlier
    /// versions counted too (the note under it).
    private func usageSection(_ usage: [FilesUsageRow]) -> some View {
        Section {
            ForEach(Array(usage.enumerated()), id: \.offset) { _, part in
                FilesPersonLine {
                    HStack(spacing: 12) {
                        if let account = part.account {
                            avatar(account)
                            Text(FilesShareText.name(model.shares, account)).foregroundStyle(FilesLook.text).lineLimit(2)
                        } else {
                            Image(systemName: "questionmark.circle").font(.title3).foregroundStyle(FilesLook.muted)
                                .frame(width: 32, height: 32).accessibilityHidden(true)
                            FilesText(Strings.Files.usageNobody).foregroundStyle(FilesLook.muted).lineLimit(2)
                        }
                    }
                } end: {
                    Text(ByteCountFormatter.string(fromByteCount: part.bytes, countStyle: .file))
                        .foregroundStyle(FilesLook.muted).monospacedDigit()
                }
                .accessibilityElement(children: .combine)
            }
        } header: {
            FilesHeader(Strings.Files.usageTitleTotal(ByteCountFormatter.string(fromByteCount: FilesShareStore.usageTotal(usage), countStyle: .file)))
        } footer: {
            FilesText(Strings.Files.usageNote).foregroundStyle(FilesLook.muted).accessibilityLabel(Strings.Files.usageNote)
        }
        .listRowBackground(FilesLook.surface)
    }

    private func avatar(_ account: String) -> some View {
        FriendsAvatar(name: FilesShareText.name(model.shares, account), image: nil, size: 32, id: FriendsAvatar.chatID(account: account))
    }

    private func invite() {
        guard let person = chosen, !inviting else { return }
        inviting = true; notice = nil; hasAccess = nil
        Task {
            var current = target
            current.share = share
            let (done, made) = await model.shares.invite(current, account: person.account, role: role)
            if let made { share = made }
            switch done {
            case .done: chosen = nil; query = ""
            case .keyChanged: notice = Strings.Files.keyChangedInvite(person.name)
            case .docMoving: notice = Strings.Files.docMoving
            case .failed: notice = Strings.Files.inviteFailed
            case .unanswered: notice = Strings.Files.unanswered
            case .refused("member"): hasAccess = person.account
            case .refused(let code): notice = FilesShareText.refusal(code)
            }
            inviting = false
        }
    }
}

// MARK: «Доступ» in the details

/// A row's buttons side by side; on the accessibility text sizes one under the other, so no word breaks (the designer's
/// AX5 check, 03.12).
struct FilesButtonRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: () -> Content

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        layout { content() }
    }
}

/// A person's name and what stands at the end of their row; on the accessibility text sizes the end goes under the name.
struct FilesPersonLine<Name: View, End: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let name: () -> Name
    @ViewBuilder let end: () -> End

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) { name(); end() }
        } else {
            HStack(spacing: 12) { name(); Spacer(minLength: 8); end() }
        }
    }
}

/// Up to five faces, «и ещё 3», my role and «Управлять доступом»; a personal file: «Доступ только у вас» and «Поделиться…»,
/// both quiet capsules.
struct FilesAccessBlock: View {
    @ObservedObject var model: FilesPresentation
    let entry: FilesEntry
    let open: (FilesShareTarget) -> Void
    /// Whose it is: nil until asked; `.own` alone says «только у вас» — not knowing is not «only you» (Windows, 728064c7a).
    @State private var place: FilesEntryPlace?
    @State private var looked = false

    var body: some View {
        let shares = model.shares
        Group {
            if case .share(let share) = place {
                let members = shares.members(share)
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: -6) {
                        ForEach(members.prefix(5)) { member in
                            FriendsAvatar(name: FilesShareText.name(shares, member.account), image: nil, size: 30, id: FriendsAvatar.chatID(account: member.account))
                                .overlay(Circle().stroke(FilesLook.surface, lineWidth: 2))
                        }
                        if members.count > 5 { FilesText(Strings.Files.andMore(members.count - 5)).font(.footnote).foregroundStyle(FilesLook.muted).padding(.leading, 12) }
                    }.accessibilityHidden(true)
                    // Someone else's: whose it is, beside one's own role (as Windows, 728064c7a).
                    if shares.role(share) != "owner", let owner = shares.row(share)?.owner {
                        FilesText(Strings.Files.ownerIs(FilesShareText.name(shares, owner))).font(.subheadline).foregroundStyle(FilesLook.text)
                    }
                    FilesText(Strings.Files.yourRole(FilesShareText.role(shares.role(share)))).font(.subheadline).foregroundStyle(FilesLook.muted)
                    // Only «Управление» and the owner manage it; the rest see who has it, as the Mac's block says.
                    Button(shares.canManage(share) ? Strings.Files.manageAccess : Strings.Files.whoHasAccess) { open(target(share)) }
                        .filesButton().font(.subheadline.weight(.medium))
                }.padding(.vertical, 4)
            } else if place == .own {
                VStack(alignment: .leading, spacing: 10) {
                    FilesText(Strings.Files.accessOnlyYou).font(.subheadline).foregroundStyle(FilesLook.muted)
                    Button(Strings.Files.sharePeople) { open(FilesShareTarget(share: nil, entry: entry.id, name: entry.name, isFolder: entry.isFolder)) }
                        .filesButton().font(.subheadline.weight(.medium))
                }.padding(.vertical, 4)
            } else if looked {
                // The system could not say whose it is: an error with a retry, never a guess.
                VStack(alignment: .leading, spacing: 10) {
                    FilesText(Strings.Files.failed).font(.subheadline).foregroundStyle(FilesLook.muted)
                    Button(Strings.Files.retry) { Task { await look() } }.filesButton().font(.subheadline.weight(.medium))
                }.padding(.vertical, 4)
            } else {
                FilesRing(side: 24).frame(maxWidth: .infinity)
            }
        }
        .task(id: entry.id) { await look() }
    }

    private func look() async {
        looked = false
        place = await model.shares.place(ofEntry: entry.id)
        looked = true
    }

    private func target(_ share: String) -> FilesShareTarget {
        let row = model.shares.row(share)
        return FilesShareTarget(share: share, entry: nil, name: row.map(model.shares.title) ?? entry.name, isFolder: row?.isFolder ?? entry.isFolder)
    }
}
