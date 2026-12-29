import SwiftUI

// Order in a community: its rules, accepted before the first message, with the roles
// anyone may take; what automoderation keeps out; the log of who changed what. Screens of its settings and its page.

/// «Правила»: what members accept before they write. New rules are accepted anew.
struct RulesEditView: View {
    @ObservedObject var model: CommunityModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var loaded = false
    @State private var asking = false

    var body: some View {
        List { Group {
            Section {
                TextEditor(text: $text).frame(minHeight: 220).accessibilityLabel(Strings.Space.rulesTitle)
            } footer: {
                Text(Strings.Space.rulesNote)
            }
            Section { Text(Strings.Space.rulesCount(text.count)).font(.footnote).foregroundStyle(text.count > 2000 ? Color.red : Color.friendsMuted) }
                .listRowBackground(Color.clear)
        }.pairxRows() }
        .navigationTitle(Strings.Space.rules).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(Strings.Common.save) {
                    save()
                }.disabled(model.busy || text.count > 2000 || !changed)
            }
        }
        // Two thousand letters are not dropped unasked, as the settings beside these.
        .asksToSave(changed && !model.busy, asking: $asking, why: text.count > 2000 ? Strings.Space.rulesCount(text.count) : nil, closable: true, save: save) { dismiss() }
        .onAppear { if !loaded { text = model.space?.rules ?? ""; loaded = true } }
        .failures(model)
    }
    private var changed: Bool { loaded && text.trimmingCharacters(in: .whitespacesAndNewlines) != (model.space?.rules ?? "") }
    private func save() {
        let rules = text
        model.act(Strings.Space.rulesFailed, done: { dismiss() }) { try await $0.setSpaceRules(model.id, rules) }
    }
}

/// «Автомодерация»: messages with these never go, as Discord's AutoMod blocks them; those who keep order are not held.
struct AutomodView: View {
    @ObservedObject var model: CommunityModel
    @Environment(\.dismiss) private var dismiss
    @State private var words = ""
    @State private var links = false
    @State private var invites = false
    @State private var limit = false
    @State private var mentions = 5
    @State private var loaded = false
    @State private var asking = false

    private var current: SpaceAutomod {
        SpaceAutomod(words: words.split(whereSeparator: { $0 == "," || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
                     links: links, invites: invites, max_mentions: limit ? mentions : 0)
    }

    var body: some View {
        List { Group {
            Section {
                TextField(Strings.Space.commaSeparated, text: $words, axis: .vertical).lineLimit(3...8)
            } header: { Text(Strings.Space.bannedWords) } footer: {
                Text(Strings.Space.bannedWordsNote)
            }
            Section {
                Toggle(Strings.Profile.paneLinks, isOn: $links)
                Toggle(Strings.Space.blockInvites, isOn: $invites)
                Toggle(Strings.Space.limitMentions, isOn: $limit)
                if limit { Stepper(Strings.Space.maxMentions(mentions), value: $mentions, in: 1...50) }
            } header: { Text(Strings.Space.block) } footer: {
                Text(Strings.Space.automodNote)
            }
        }.pairxRows() }
        .navigationTitle(Strings.Space.automod).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(Strings.Common.save) { save() }.disabled(model.busy || !changed || current.words.count > 200)
            }
        }
        .asksToSave(changed && !model.busy, asking: $asking, why: current.words.count > 200 ? Strings.Space.bannedWordsNote : nil, closable: true, save: save) { dismiss() }
        .failures(model)
        .onAppear {
            guard !loaded, let a = model.space?.automod else { loaded = true; return }
            words = a.words.joined(separator: ", "); links = a.links; invites = a.invites
            limit = a.max_mentions > 0; mentions = a.max_mentions > 0 ? a.max_mentions : 5; loaded = true
        }
    }
    private var changed: Bool { loaded && current != (model.space?.automod ?? SpaceAutomod()) }
    private func save() {
        let automod = current
        model.act(Strings.Space.automodFailed, done: { dismiss() }) { try await $0.setSpaceAutomod(model.id, automod) }
    }
}

/// «Журнал действий»: who changed what, newest first, 90 days, for those with VIEW_LOG.
struct AuditLogView: View {
    @ObservedObject var model: CommunityModel
    @State private var entries: [SpaceAuditEntry] = []
    @State private var error: String?
    @State private var loading = false
    /// The next page is on its way, not the first anew.
    @State private var further = false
    @State private var more = true
    private var memoryKey: String { "space:\(model.id):audit" }

    var body: some View {
        List { Group {
            if let error, entries.isEmpty {
                Section { ListProblem(text: error) { Task { await load(reset: true) } } }
            } else if entries.isEmpty && !loading {
                Section { Text(Strings.Space.auditEmpty)
                    .font(.subheadline).foregroundStyle(Color.friendsMuted) }
            }
            Section {
                ForEach(entries) { entry in
                    row(entry).onAppear { if entry.id == entries.last?.id, more, error == nil { Task { await load(reset: false) } } }
                }
                if loading, entries.isEmpty || further { HStack { Spacer(); ProgressView(); Spacer() } }
                // The next page did not come: said where it would be, and asked for again from there.
                else if let error, !entries.isEmpty { ListProblem(text: error) { Task { await load(reset: false) } } }
            } footer: { if !entries.isEmpty { Text(Strings.Space.auditKept) } }
        }.pairxRows() }
        .navigationTitle(Strings.Space.auditLog).navigationBarTitleDisplayMode(.inline).pairxListBackground()
        .onAppear { if entries.isEmpty { entries = model.store?.memory.recall(memoryKey) ?? [] } }
        .task { await load(reset: true) }
        .refreshable { await load(reset: true) }
        .failures(model)
    }

    private func load(reset: Bool) async {
        guard let store = model.store, !loading, reset || more else { return }
        loading = true; further = !reset
        do {
            let page = try await store.spaceAudit(model.id, before: reset ? nil : entries.last?.id)
            entries = reset ? page : entries + page
            if reset { store.memory.keep(page, memoryKey) }
            more = page.count == 50; error = nil
        } catch { self.error = (error as? ChatError)?.message ?? Strings.Space.auditFailed }
        loading = false
    }

    private func row(_ e: SpaceAuditEntry) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: AuditText.icon(e)).font(.body).foregroundStyle(e.actor_id == nil ? Color.orange : Color.friendsAccent).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(AuditText.line(e, roles: model.space?.roles ?? [], sections: model.space?.sections ?? [])).font(.subheadline).foregroundStyle(Color.friendsText)
                if let at = e.created_at {
                    Text(Date(timeIntervalSince1970: at).formatted(.dateTime.day().month().hour().minute().locale(AppLanguage.locale)))
                        .font(.caption).foregroundStyle(Color.friendsMuted)
                }
            }
        }
        .padding(.vertical, 2).accessibilityElement(children: .combine)
    }
}

/// The words of a log line: «Анна заблокировала Олега», «Автомодерация остановила сообщение Олега: ссылка».
enum AuditText {
    static func icon(_ e: SpaceAuditEntry) -> String {
        switch e.action {
        case "automod": return "shield.lefthalf.filled"
        case "message_deleted": return "trash"
        case "thread_locked", "thread_unlocked": return "lock"
        case "roles": return "person.2"
        case "structure": return "number"
        case "rights": return "clock.badge.exclamationmark"
        case "members": return "person.crop.circle.badge.xmark"
        default: return "pencil"
        }
    }

    static func line(_ e: SpaceAuditEntry, roles: [SpaceRole], sections: [SpaceSection]) -> String {
        let who = e.actor_name ?? Strings.ChatSearch.member
        let whom = e.target_name ?? Strings.Service.aMember
        func has(_ key: String) -> Bool { e.payload?[key] != nil }
        func text(_ key: String) -> String? { if case .text(let t) = e.payload?[key] { return t }; return nil }
        func role(_ key: String) -> String { text(key).flatMap { id in roles.first { $0.id == id }?.name }.map { "«\($0)»" } ?? "" }
        func section(_ key: String) -> String { text(key).flatMap { id in sections.first { $0.id == id }?.name }.map { "«\($0)»" } ?? "" }
        switch e.action {
        case "automod" where e.actor_id != nil: return Strings.Audit.automod(who)
        case "automod":
            let reason = ["words": Strings.Audit.word, "links": Strings.Audit.link, "invites": Strings.Audit.invite, "mentions": Strings.Audit.mentions][text("reason") ?? ""] ?? Strings.Audit.rules
            return Strings.Audit.stopped(whom, reason)
        case "message_deleted": return Strings.Audit.deleted(who, whom) + (section("section").isEmpty ? "" : Strings.Audit.in(section("section")))
        case "thread_locked": return Strings.Audit.locked(who)
        case "thread_unlocked": return Strings.Audit.unlocked(who)
        case "members":
            if has("banned") { return Strings.Audit.banned(who, whom) }
            if has("unbanned") { return Strings.Audit.unbanned(who, whom) }
            return Strings.Audit.removed(who, whom)
        case "rights":
            guard case .number(let until) = e.payload?["until"] else { return Strings.Audit.timeout(who, whom) }
            return until > 0 ? Strings.Audit.timeoutUntil(who, whom, RestrictionText.term(Date(timeIntervalSince1970: Double(until)))) : Strings.Audit.timeoutLifted(who, whom)
        case "member":
            if has("roles") { return Strings.Audit.roles(who, whom) }
            if has("admin") { return Strings.Audit.admin(who, whom) }
            return Strings.Audit.nick(who, whom)
        case "roles":
            if has("added") { return Strings.Audit.roleAdded(who, role("added")) }
            if has("removed") { return Strings.Audit.roleRemoved(who) }
            if has("changed") { return Strings.Audit.roleChanged(who, role("changed")) }
            return Strings.Audit.roleOrder(who)
        case "structure":
            if has("added") { return Strings.Audit.sectionAdded(who, section("added").isEmpty ? Strings.Audit.aChat : section("added")) }
            if has("removed") { return Strings.Audit.chatRemoved(who) }
            if has("permissions") { return Strings.Audit.permissions(who, section("permissions")) }
            if has("changed") { return Strings.Audit.sectionChanged(who, section("changed").isEmpty ? Strings.Audit.aChat : section("changed")) }
            return Strings.Audit.chatOrder(who)
        case "info":
            if has("owner") { return Strings.Audit.owner(whom) }
            if has("rules") { return Strings.Audit.rulesChanged(who) }
            return Strings.Audit.info(who)
        default: return "\(who): \(e.action)"
        }
    }
}

/// «Правила сообщества»: read, the roles anyone may take picked, accepted. Opened from the page while they are not.
struct RulesSheet: View {
    @ObservedObject var model: CommunityModel
    @Environment(\.dismiss) private var dismiss
    @State private var taken: Set<String> = []
    @State private var loaded = false

    var body: some View {
        NavigationStack {
            List {
                if let space = model.space {
                    if let rules = space.rules {
                        Section { Text(rules).font(.body).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) } header: { Text(Strings.Space.rules) }
                    }
                    if !space.rolesToTake.isEmpty {
                        Section {
                            ForEach(space.rolesToTake) { role in
                                Toggle(role.name, isOn: Binding(get: { taken.contains(role.id) }, set: { on in if on { taken.insert(role.id) } else { taken.remove(role.id) } }))
                            }
                        } header: { Text(Strings.Space.roles) } footer: { Text(Strings.Space.rolesSelfNote) }
                    }
                }
            }
            .navigationTitle(model.space?.mustAcceptRules == true ? Strings.Space.beforeWriting : Strings.Space.rulesTitle).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.close) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(model.space?.mustAcceptRules == true ? Strings.Space.accept : Strings.Common.done) { save() }.disabled(model.busy)
                }
            }
            .onAppear { if !loaded { taken = Set(model.space?.my_roles ?? []); loaded = true } }
            .failures(model)
        }
    }

    private func save() {
        guard let space = model.space else { return }
        let roles = taken, accept = space.mustAcceptRules
        let mine = Set(space.my_roles).intersection(space.rolesToTake.map(\.id))
        model.act(Strings.Space.saveFailed, done: { dismiss() }) { store in
            if accept { try await store.acceptSpaceRules(space.id) }
            if roles != mine { try await store.takeRoles(space.id, roles) }
        }
    }
}
