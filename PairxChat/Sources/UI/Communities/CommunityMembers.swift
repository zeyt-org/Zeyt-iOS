import SwiftUI

// A community's people: grouped by the roles shown apart, a member's card with
// what I may do to them by the hierarchy — roles, nickname, a timeout, removing or banning them (sections 5 and 10). Port of
// MembersPages.kt.

/// A person of the community in a list: the chat list's photo, the name the community gives them and a line under it.
private struct MemberRow: View {
    let member: SpaceMember
    let subtitle: String?
    var trailing: String? = nil
    var body: some View {
        HStack(spacing: 12) {
            FriendsAvatar(name: member.name, image: nil, size: 40, id: member.id)
            VStack(alignment: .leading, spacing: 2) {
                Text(member.name).lineLimit(1)
                if let subtitle { Text(subtitle).font(.footnote).foregroundStyle(Color.friendsMuted).lineLimit(1) }
            }
            Spacer(minLength: 6)
            if let trailing { Text(trailing).font(.footnote).foregroundStyle(Color.friendsMuted) }
        }.padding(.vertical, 2)
    }
}

/// «Участники» of a community: grouped by the roles shown apart, highest first, then everyone else; a search by name, username or
/// nickname; fifty at a time. A member opens their card.
struct MembersView: View {
    @ObservedObject var model: CommunityModel
    @State private var query = ""
    @State private var members: [SpaceMember] = []
    @State private var next: String?
    @State private var count = 0
    @State private var loading = false
    @State private var error: String?
    @State private var generation = 0
    /// Read since the page opened; what it opened with is from before.
    @State private var asked = false
    /// The search the list answers.
    @State private var shown = ""
    /// Timeouts are over by it; moved on as the nearest one ends.
    @State private var now = Date().timeIntervalSince1970

    var body: some View {
        List { Group {
            if let space = model.space {
                if members.isEmpty {
                    Section {
                        Text(loading ? Strings.Space.loadingMembers : error ?? (query.isEmpty ? Strings.Space.noMembers : Strings.Space.nobodyFound)).foregroundStyle(Color.friendsMuted)
                        if error != nil { Button(Strings.Common.retry) { load(again: true) } }
                    }
                }
                ForEach(groups(space), id: \.title) { group in
                    Section(group.title.uppercased() + (group.count.map { " — \($0)" } ?? "")) {
                        ForEach(group.people) { member in
                            NavigationLink { MemberView(model: model, member: member) { refresh() } } label: {
                                MemberRow(member: member, subtitle: subtitle(member), trailing: member.role == "owner" ? Strings.Group.owner : nil)
                            }
                        }
                    }
                }
                if next != nil {
                    if let error, !members.isEmpty { Section { Text(error).foregroundStyle(Color.friendsMuted) } }
                    Section { Button(loading ? Strings.Space.loading : Strings.Common.showMore) { load(again: false) }.disabled(loading) }
                }
            }
        }.pairxRows() }
        .navigationTitle(count > 0 && query.isEmpty ? CommunitiesPresentation.members(count) : Strings.Space.members).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Strings.Space.nameOrNick)
        .onChange(of: query) { _ in load(again: true) }
        .onAppear {
            guard members.isEmpty, query.isEmpty, let known = model.store?.memory.recall(memoryKey, as: SpaceMembersPage.self) else { return }
            members = known.members; next = known.next_cursor; count = known.count
        }
        .task { if !asked { asked = true; load(again: true) } }
        // Someone came or left, or their roles or timeout changed: the list is read anew under the finger.
        .onChange(of: model.store?.spaceMembersRevision(model.id) ?? 0) { _ in refresh() }
        .task(id: members.compactMap(\.timeout_until).filter { $0 > now }.min()) { await CommunityKit.wait(members.compactMap(\.timeout_until), now: $now) }
        .refreshable { load(again: true) }
        .failures(model)
    }

    /// The roles shown apart, highest first, each with its members; then the rest, as Discord lists them.
    /// While more are to be read, a role says how many have it by the server's count, and the rest do not say.
    private func groups(_ space: Space) -> [(title: String, count: Int?, people: [SpaceMember])] {
        var left = members
        var out: [(String, Int?, [SpaceMember])] = []
        for role in space.roles where role.hoist {
            let people = left.filter { $0.roles.contains(role.id) }
            guard !people.isEmpty else { continue }
            out.append((role.name, next == nil ? people.count : shown.isEmpty ? role.member_count : nil, people))
            left.removeAll { m in people.contains { $0.id == m.id } }
        }
        if !left.isEmpty { out.append((Strings.Space.members, next == nil ? left.count : nil, left)) }
        return out
    }

    private func subtitle(_ member: SpaceMember) -> String? {
        // A bot says so, and whether it gets every message.
        if member.isBot { return member.reads_all == true ? Strings.Bots.groupMemberReadsAll : Strings.Bots.groupMember }
        if let until = member.timeout_until, until > now { return Strings.Space.mutedUntil + RestrictionText.term(Date(timeIntervalSince1970: until)) }
        return member.username.map { "@\($0)" }
    }

    /// The pages shown, read again without a word: what is on screen stays until they are here, and stays if they do not come.
    private func refresh() {
        guard let store = model.store, asked else { return }
        generation += 1
        let version = generation, term = query.trimmingCharacters(in: .whitespacesAndNewlines), wanted = members.count
        Task {
            // Several changes in a row are read once.
            try? await Task.sleep(nanoseconds: 300_000_000)
            var people: [SpaceMember] = [], cursor: String?, total = 0
            repeat {
                guard version == generation else { return }
                do {
                    let page = try await store.spaceMembers(model.id, query: term, cursor: cursor)
                    people = people + page.members.filter { member in !people.contains { $0.id == member.id } }
                    cursor = page.next_cursor; total = page.count
                } catch {
                    guard version == generation else { return }
                    loading = false
                    if members.isEmpty { self.error = (error as? ChatError)?.message ?? Strings.Space.membersFailed }
                    return
                }
            } while cursor != nil && people.count < wanted
            guard version == generation else { return }
            members = people; next = cursor; count = total; shown = term; error = nil; loading = false
        }
    }

    private var memoryKey: String { "space:\(model.id):members" }
    private func load(again: Bool) {
        guard let store = model.store else { return }
        generation += 1
        let version = generation, term = query.trimmingCharacters(in: .whitespacesAndNewlines), cursor = again ? nil : next
        loading = true
        Task {
            do {
                let page = try await store.spaceMembers(model.id, query: term, cursor: cursor)
                guard version == generation else { return }
                shown = term
                if again, term.isEmpty { store.memory.keep(page, memoryKey) }
                members = again ? page.members : members + page.members.filter { member in !members.contains { $0.id == member.id } }
                next = page.next_cursor; count = page.count; error = nil
            } catch {
                guard version == generation else { return }
                self.error = (error as? ChatError)?.message ?? Strings.Space.membersFailed
                // Not the people of the words searched before.
                if again, term != shown { members = []; next = nil }
            }
            loading = false
        }
    }
}

/// A member's card in a community: their name as everyone there sees it, their roles, «Написать», and what I may do to them by
/// the hierarchy.
struct MemberView: View {
    @ObservedObject var model: CommunityModel
    /// As the list has them now; `member` is that with what I changed here.
    let given: SpaceMember
    @State private var member: SpaceMember
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var timeout = false
    @State private var banning = false
    @State private var removing = false
    @State private var now = Date().timeIntervalSince1970
    /// Until when they may not write; nil once it is over.
    private var mutedUntil: Double? { member.timeout_until.flatMap { $0 > now ? $0 : nil } }

    init(model: CommunityModel, member: SpaceMember, changed: @escaping () -> Void) {
        self.model = model
        given = member
        _member = State(initialValue: member)
        self.changed = changed
    }

    var body: some View {
        List { Group {
            if let space = model.space {
                let me = member.id == model.store?.selfID
                let roles = space.roles.filter { member.roles.contains($0.id) }
                let canRoles = space.canManageRoles && (me || space.outranks(member))
                let nickClosed = me && model.store?.mayEditNickname(space) == false
                let canNick = me || (SpaceRights.has(space.rights, SpaceRights.ban) && space.outranks(member))
                Section {
                    // Who they are opens their page, the same as from anywhere else; this one is the community's part.
                    Button { openProfile() } label: {
                        VStack(spacing: 6) {
                            FriendsAvatar(name: member.name, image: nil, size: 88, id: member.id)
                            Text(member.name).font(.title2.weight(.semibold)).multilineTextAlignment(.center)
                            let under = [member.username.map { "@\($0)" }, member.isBot ? Strings.Bots.groupMember : nil,
                                         member.role == "owner" ? Strings.Group.roleOwner : nil].compactMap { $0 }.joined(separator: " · ")
                            if !under.isEmpty { Text(under).font(.subheadline).foregroundStyle(Color.friendsMuted) }
                        }.frame(maxWidth: .infinity).padding(.vertical, 8).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(me).accessibilityHint(me ? "" : Strings.Friends.opensProfile)
                }.listRowBackground(Color.clear)
                // What a bot reads here follows its own setting or its admin role: said, not switched.
                if member.isBot {
                    Section {
                        let reads = member.reads_all == true
                        LabeledContent(Strings.Bots.groupReadsAll) {
                            Image(systemName: reads ? "checkmark" : "xmark").font(.body.weight(.semibold)).foregroundStyle(Color.friendsMuted)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityValue(reads ? Strings.Common.on : Strings.Common.off)
                    } footer: { if member.reads_all != true { Text(Strings.Bots.groupReadsAllFooter) } }
                }
                if let until = mutedUntil {
                    Section { Text(Strings.Space.cantWrite + RestrictionText.term(Date(timeIntervalSince1970: until)) + Strings.Space.readsOnly).foregroundStyle(Color.friendsMuted) }
                }
                if !roles.isEmpty || canRoles {
                    Section(Strings.Space.roles) {
                        if !roles.isEmpty { Text(roles.map(\.name).joined(separator: ", ")) }
                        if canRoles {
                            NavigationLink { MemberRolesView(model: model, member: member) { next in member = next; changed() } } label: { Text(Strings.Space.editRoles) }
                        }
                    }
                }
                if !me {
                    Section {
                        Button { write() } label: { Label(Strings.Profile.message, systemImage: "bubble.left.and.bubble.right") }
                    }
                }
                if canNick {
                    Section {
                        NavigationLink {
                            NicknameView(model: model, userID: member.id, before: member.nickname ?? "", answered: changed) { nick in
                                member.nickname = nick.isEmpty ? nil : nick
                            }
                        } label: { LabeledContent(Strings.Space.nickname, value: member.nickname ?? Strings.Space.no) }.disabled(nickClosed)
                    } footer: { Text(nickClosed ? Strings.Space.nicknameTimeout : me ? Strings.Space.nicknameNoteMe : Strings.Space.nicknameNote) }
                }
                if !me && SpaceRights.has(space.rights, SpaceRights.ban) && space.outranks(member) {
                    Section(Strings.Space.order) {
                        if mutedUntil != nil { Button(Strings.Space.unmute) { setTimeout(0) }.disabled(model.busy) }
                        else if !space.isAdmin(member) { Button(Strings.Space.timeout) { timeout = true }.disabled(model.busy) }
                        Button(Strings.Group.remove, role: .destructive) { removing = true }.disabled(model.busy)
                        Button(Strings.Chat.block, role: .destructive) { banning = true }.disabled(model.busy)
                    }
                }
                if !me, let store = model.store, store.spaceReportsSupported {
                    Section { CommunityReportMenu(store: store, target: .member(space: space.id, user: member.id), row: false) }
                }
            }
        }.pairxRows() }
        .navigationTitle(Strings.ChatSearch.member).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .onChange(of: given) { member = $0 }
        .task(id: mutedUntil) { await CommunityKit.wait([member.timeout_until].compactMap { $0 }, now: $now) }
        .confirmationDialog(Strings.Space.timeoutNamed(member.name), isPresented: $timeout, titleVisibility: .visible) {
            ForEach([(Strings.Space.t1m, 60), (Strings.Space.t10m, 600), (Strings.Invite.hour, 3600), (Strings.Restrict.day, 86_400), (Strings.Restrict.week, 7 * 86_400), (Strings.Space.t28d, 28 * 86_400)], id: \.1) { option in
                Button(option.0) { setTimeout(option.1) }
            }
        } message: { Text(Strings.Space.timeoutNote) }
        .confirmationDialog(Strings.Group.removeNamed(member.name), isPresented: $removing, titleVisibility: .visible) {
            Button(Strings.Group.remove, role: .destructive) {
                model.act(Strings.Space.removeFailed, done: { changed(); dismiss() }) { try await $0.removeSpaceMember(model.id, member.id, ban: false) }
            }
        } message: { Text((model.space?.public_name != nil ? Strings.Space.rejoinLinkOrName : Strings.Space.rejoinLink)) }
        .confirmationDialog(Strings.Chat.blockQuestion(member.name), isPresented: $banning, titleVisibility: .visible) {
            ForEach([(Strings.Space.banDay, Optional(86_400)), (Strings.Space.banWeek, Optional(7 * 86_400)), (Strings.Restrict.forever, nil)], id: \.0) { option in
                Button(option.0, role: .destructive) {
                    let until = option.1.map { Int64(Date().timeIntervalSince1970) + Int64($0) }
                    model.act(Strings.Space.banFailed, done: { changed(); dismiss() }) { try await $0.removeSpaceMember(model.id, member.id, ban: true, until: until) }
                }
            }
        } message: { Text(Strings.Space.banNote) }
        .failures(model)
    }

    /// For so many seconds from now by the server's clock; 0 lifts it.
    private func setTimeout(_ seconds: Int) {
        model.act(seconds == 0 ? Strings.Space.unmuteFailed : Strings.Space.timeoutFailed, done: {
            now = Date().timeIntervalSince1970
            member.timeout_until = seconds == 0 ? nil : now + Double(seconds); changed()
        }) { try await $0.timeoutMember(model.id, member.id, for: seconds) }
    }

    private func openProfile() {
        let known = PersonProfile.Known(user: member.id, account: member.mobile_account_id, name: member.name, username: member.username)
        // A bot's page is its own: asked first, so the page opens with its description and commands.
        guard member.isBot, let store = model.store else { model.tab?.openPerson?(known); return }
        Task { @MainActor in
            _ = try? await store.botInfo(userID: known.user ?? "")
            model.tab?.openPerson?(known)
        }
    }

    /// «Написать»: their personal chat, made on demand, over the community's pages: back leads to them again.
    private func write() {
        guard let store = model.store else { return }
        // This card is in a sheet over the community: the chat opened under it, out of sight.
        ChatRuntime.shared.uncover?()
        store.create(person: Person(id: member.id, name: member.name, mobile_account_id: member.mobile_account_id, username: member.username))
    }
}

/// A member's roles: those below my highest switch; the rest are shown as they are. «Готово» sends what was switched here, so
/// that roles given by someone else meanwhile stay.
struct MemberRolesView: View {
    @ObservedObject var model: CommunityModel
    let member: SpaceMember
    let saved: (SpaceMember) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var roles: [String] = []
    /// The roles the page opened with.
    @State private var was: [String] = []
    @State private var started = false
    var body: some View {
        List { Group {
            if let space = model.space {
                if space.roles.isEmpty { Section { Text(Strings.Space.noRoles).foregroundStyle(Color.friendsMuted) } }
                else {
                    Section {
                        ForEach(space.roles) { role in
                            Toggle(role.name, isOn: Binding(get: { roles.contains(role.id) }, set: { on in
                                if on { roles.append(role.id) } else { roles.removeAll { $0 == role.id } }
                            })).disabled(!space.canEdit(role) || model.busy)
                        }
                    } footer: { Text(Strings.Space.rolesBelowNote) }
                }
            }
        }.pairxRows() }
        .navigationTitle(Strings.Space.roles).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(model.busy ? Strings.Space.saving : Strings.Common.done) {
                    var next = member
                    next.roles = member.roles.filter { roles.contains($0) || !was.contains($0) } + roles.filter { !was.contains($0) && !member.roles.contains($0) }
                    model.act(Strings.Space.rolesFailed, done: { saved(next); dismiss() }) { try await $0.changeMemberRoles(model.id, member.id, from: was, to: roles) }
                }.disabled(model.busy || Set(roles) == Set(was))
            }
        }
        .onAppear { if !started { started = true; roles = member.roles; was = roles } }
        .failures(model)
    }
}

/// A nickname in the community, up to 32 characters; empty removes it.
struct NicknameView: View {
    @ObservedObject var model: CommunityModel
    let userID: String
    let before: String
    /// The server has it: lists with its names may be read again.
    var answered: () -> Void = {}
    let saved: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var nickname = ""
    @State private var started = false
    var body: some View {
        Form { Group {
            Section { TextField(Strings.Space.nickname, text: $nickname).onChange(of: nickname) { value in if value.count > 32 { nickname = String(value.prefix(32)) } } } footer: {
                Text(Strings.Space.nicknameEmptyNote)
            }
        }.pairxRows() }
        .navigationTitle(Strings.Space.nick).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(Strings.Common.done) {
                    let value = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
                    // Shown at once; refused, the page before this one gets the old one back.
                    saved(value); dismiss()
                    model.change(Strings.Space.nicknameFailed, done: answered, refused: { [saved, before] in saved(before) }) { [id = model.id, userID] in
                        try await $0.setMemberNickname(id, userID, value)
                    }
                }.disabled(nickname.trimmingCharacters(in: .whitespacesAndNewlines) == before)
            }
        }
        .onAppear { if !started { started = true; nickname = before } }
        .failures(model)
    }
}

/// «Заблокированные»: who may not come back, newest first; a tap lifts it.
struct BannedView: View {
    @ObservedObject var model: CommunityModel
    @State private var people: [GroupBan]?
    @State private var error: String?
    @State private var lifting: GroupBan?
    var body: some View {
        List { Group {
            if let people {
                if people.isEmpty {
                    Section {
                        VStack(spacing: 8) {
                            PairxAnimationImage(animation: .unlocked).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                            Text(Strings.Space.nobodyBanned).foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity).padding(.vertical, 16)
                    }.listRowBackground(Color.clear)
                }
                else {
                    Section {
                        ForEach(people) { person in
                            Button { lifting = person } label: {
                                LabeledContent(person.name, value: person.until.map { RestrictionText.term(Date(timeIntervalSince1970: $0)) } ?? Strings.Restrict.foreverLower)
                            }.foregroundStyle(Color.friendsText)
                        }
                    } footer: { Text(Strings.Space.bannedNote) }
                }
            } else if let error {
                Section {
                    VStack(spacing: 8) {
                        PairxAnimationImage(animation: .error).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                        Text(error).foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center)
                        Button(Strings.Common.retry) { Task { await load() } }
                    }.frame(maxWidth: .infinity).padding(.vertical, 16)
                }.listRowBackground(Color.clear)
            } else {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }.listRowBackground(Color.clear)
            }
        }.pairxRows() }
        .navigationTitle(Strings.Space.banned).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .task { await load() }
        .confirmationDialog(lifting.map { Strings.Chat.unblockQuestion($0.name) } ?? "", isPresented: Binding(get: { lifting != nil }, set: { if !$0 { lifting = nil } }), titleVisibility: .visible) {
            Button(Strings.Chat.unblock) {
                guard let person = lifting else { return }
                model.act(Strings.Space.unbanFailed, done: { people = people?.filter { $0.id != person.id } }) { try await $0.unbanSpaceMember(model.id, person.id) }
            }
        } message: { Text(Strings.Space.unbanNote) }
        .failures(model)
    }
    private func load() async {
        guard let store = model.store else { return }
        do { people = try await store.spaceBanned(model.id); error = nil } catch { self.error = (error as? ChatError)?.message ?? Strings.Space.listFailed }
    }
}

/// A person of the community, found by name: a channel's permissions for them alone.
struct MemberPickView: View {
    @ObservedObject var model: CommunityModel
    let picked: (SpaceMember) -> Void
    @State private var query = ""
    @State private var found: [SpaceMember] = []
    @State private var loaded = false
    @State private var problem: String?
    @State private var attempt = 0
    var body: some View {
        List { Group {
            if let problem { ListProblem(text: problem) { self.problem = nil; loaded = false; attempt += 1 } }
            else if found.isEmpty { Text(loaded ? Strings.Space.nobodyFound : Strings.Space.loadingMembers).foregroundStyle(Color.friendsMuted) }
            ForEach(found) { member in
                Button { picked(member) } label: { MemberRow(member: member, subtitle: member.username.map { "@\($0)" }) }.foregroundStyle(Color.friendsText)
            }
        }.pairxRows() }
        .navigationTitle(Strings.ChatSearch.member).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Strings.Space.memberName)
        .task(id: "\(query)|\(attempt)") {
            guard let store = model.store else { return }
            try? await Task.sleep(nanoseconds: 200_000_000)
            guard !Task.isCancelled else { return }
            do {
                let people = try await store.spaceMembers(model.id, query: query).members
                guard !Task.isCancelled else { return }
                found = people; problem = nil
            } catch {
                // The list did not come: not «nobody found».
                guard !Task.isCancelled else { return }
                found = []; problem = (error as? ChatError)?.message ?? Strings.Space.membersFailed
            }
            loaded = true
        }
    }
}
