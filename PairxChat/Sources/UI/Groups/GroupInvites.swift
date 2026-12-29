import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

// Invite links and join requests on iOS, laid out: «Пригласительные ссылки»
// with the primary link, more links with a title, a term, a limit or approval, revoked links; a link's own page with
// who joined; «Заявки на вступление»; the sheet that opens a link someone sent. The server checks every right.

/// The links and requests of one group, for the screens below, or of a community (`community`): the same
/// operations by its id.
@MainActor final class GroupInvitesModel: ObservableObject {
    let session: ChatSession
    let id: String
    let community: Bool
    @Published private var lists = InviteLists()
    var primary: InviteLink? { lists.primary }
    var links: [InviteLink] { lists.links }
    var revoked: [InviteLink] { lists.revoked }
    /// Those who wait, without the ones decided here: not decided after all, they are back.
    var requests: [JoinRequestItem]? { asking?.filter { !deciding.contains($0.id) } }
    @Published private var asking: [JoinRequestItem]?
    @Published private var deciding: Set<String> = []
    /// Why the requests did not come, for the list to say with another try.
    @Published private(set) var requestsProblem: String?
    @Published private(set) var loading = false
    @Published private(set) var busy = false
    @Published var notice = ""

    init(session: ChatSession, id: String, community: Bool = false) {
        self.session = session; self.id = id; self.community = community
        if let known = session.store.memory.recall(key("links"), as: InviteLists.self) { lists = known }
    }
    private func key(_ part: String) -> String { "invites:\(id):\(part)" }
    var store: ChatStore { session.store }
    var conversation: Conversation? { store.conversations.first { $0.id == id } }
    private var space: Space? { community ? store.space(id) : nil }
    var title: String { space?.title ?? conversation?.name ?? (community ? Strings.Chat.community : Strings.Share.group) }
    /// Admins and the owner with INVITE make links and decide requests; members with INVITE share the primary link. In a
    /// community: its owner and whoever may change it (the server's `GroupInvites.inviter`).
    var manages: Bool {
        if community { return space.map { $0.canInvite && ($0.isOwner || $0.canEdit) } ?? false }
        return (conversation?.role ?? "member") != "member" && GroupRights.has(conversation?.rights, GroupRights.invite)
    }
    var isOwner: Bool { community ? space?.isOwner == true : conversation?.role == "owner" }
    /// «в группе» or «в сообществе», and so on: the words of the pages.
    var inside: String { community ? Strings.Invite.inCommunity : Strings.Invite.inGroup }
    var into: String { community ? Strings.Invite.intoCommunity : Strings.Invite.intoGroup }
    var of: String { community ? Strings.Invite.ofCommunity : Strings.Invite.ofGroup }
    var dark: Bool { session.current.dark }

    private var stale = false
    /// Changed here while they were read: what comes may not have it.
    private var outdated = false
    func load() {
        // A list asked for before a change does not have it: it is read once more after.
        guard !loading else { stale = true; return }
        loading = true; stale = false; outdated = false
        Task {
            do {
                // Asked together: neither needs the other's answer.
                async let working = store.inviteLinks(id)
                async let gone = revokedLinks()
                let (all, old) = try await (working, gone)
                if !outdated {
                    lists = InviteLists(primary: all.first { $0.primary }, links: all.filter { !$0.primary }, revoked: old)
                    store.memory.keep(lists, key("links"))
                }
            } catch { notice = Self.message(error) }
            loading = false
            if stale || outdated { load() }
        }
    }
    private func revokedLinks() async throws -> [InviteLink] {
        guard manages else { return [] }
        return try await store.inviteLinks(id, revoked: true)
    }
    /// Whose requests the list holds: one link's, or all; a late answer of the other does not take its place.
    private var asked: (invite: String?, run: Int)?
    func loadRequests(invite: String? = nil) {
        if let asked, asked.invite != invite { asking = nil }
        let run = (asked?.run ?? 0) + 1
        asked = (invite, run); requestsProblem = nil
        let key = key("requests:" + (invite ?? ""))
        if asking == nil { asking = store.memory.recall(key) }
        Task {
            do {
                let found = try await store.joinRequests(id, invite: invite)
                store.memory.keep(found, key)
                if run == asked?.run { asking = found }
            } catch {
                guard run == asked?.run else { return }
                if asking == nil { requestsProblem = Self.message(error) } else { notice = Self.message(error) }
            }
        }
    }
    /// One after another, none dropped. `holds`: the pages wait for it, as a link that dies does not come back.
    private var changes: Task<Void, Never>?
    private var holding = 0
    private func perform(holds: Bool = true, then done: @escaping () -> Void = {}, _ work: @escaping () async throws -> String?) {
        notice = ""
        if holds { holding += 1; busy = true }
        let before = changes
        changes = Task {
            await before?.value
            do { if let said = try await work() { notice = said }; done() } catch {
                notice = Self.message(error)
                if ChatStore.uncertain(error) { load() }
            }
            if holds { holding -= 1; busy = holding > 0 }
        }
    }
    /// The server's answer says what the lists are now.
    private func took(_ change: (inout InviteLists) -> Void) {
        change(&lists)
        store.memory.keep(lists, key("links"))
        outdated = loading
    }
    private func act(_ action: String, _ link: InviteLink? = nil, said: String? = nil) {
        perform { [store, id, weak self] in
            let reply = try await store.inviteAction(id, invite: link?.id, action)
            self?.took { $0.took(action, link, reply: reply) }
            return said
        }
    }
    func reset() { act("reset", said: Strings.Invite.oldLinkDead) }
    func revoke(_ link: InviteLink) { act("revoke", link) }
    func delete(_ link: InviteLink) { act("delete", link) }
    func deleteRevoked() { act("delete_revoked") }
    /// `done` once the server has it: until then the editor stays, with what was typed and the same request id.
    func save(_ link: InviteLink?, title: String, expires: Date?, limit: Int?, approval: Bool, requestID: String, done: @escaping () -> Void) {
        perform(then: done) { [store, id, weak self] in
            let saved = try await store.saveInviteLink(id, invite: link?.id, title: title, expires: expires, limit: limit, approval: approval, requestID: requestID)
            if let saved { self?.took { $0.saved(saved) } } else { self?.load() }
            return nil
        }
    }
    /// One person after another as fast as they are tapped, nobody twice.
    func decide(_ users: [String], all: Bool = false, approve: Bool) {
        guard !users.contains(where: deciding.contains) else { return }
        let people = all ? Set((requests ?? []).map(\.id)) : Set(users)
        deciding.formUnion(people)
        perform(holds: false) { [store, id, weak self] in
            defer { self?.deciding.subtract(people) }
            let result = try await store.decideJoinRequests(id, users: users, all: all, approve: approve)
            if let self {
                self.asking?.removeAll { people.contains($0.id) }
                self.store.memory.forget(prefix: self.key("requests:"))
                // Those not taken may wait still, and one may have come since the list; how many wait and joined by a link shows on the links' page.
                if all || !result.refused.isEmpty { self.loadRequests(invite: self.asked?.invite) }
                if self.primary != nil { self.load() }
            }
            guard approve else { return nil }
            if let notice = result.notice { return Strings.GroupAdd.title + ":\n" + notice }
            return result.refused.isEmpty ? nil : (self?.community == true ? Strings.Invite.notAllCommunity : Strings.Invite.notAllGroup)
        }
    }
    func avatar(_ account: String?) -> UIImage? { GroupAvatars.image(session.avatars.url(for: account)) }
    static func message(_ error: Error) -> String { (error as? ChatError)?.message ?? Strings.Invite.failed }

    /// «истекает 21 октября», «истекла», «2 из 10 вступили», as a link's row says it.
    static func status(_ link: InviteLink, now: Date = Date()) -> String {
        if link.revoked { return Strings.Invite.revoked }
        if link.expired(now: now) { return Strings.Invite.expired }
        if link.usedUp { return Strings.Invite.usedUp }
        var parts: [String] = []
        let joined = link.usage_count == 0 ? Strings.Invite.nobodyJoined
            : Strings.Invite.joinedCount(link.usage_count)
        parts.append(link.usage_limit.map { Strings.Invite.joinedOf(link.usage_count, $0) } ?? joined)
        if link.pending > 0 { parts.append(Strings.Invite.pendingCount(link.pending)) }
        if let expires = link.expires_at { parts.append(RestrictionText.term(Date(timeIntervalSince1970: expires)).replacingOccurrences(of: Strings.Restrict.until, with: Strings.Invite.validUntil)) }
        return parts.joined(separator: " · ")
    }
}

/// The link with its actions: copy, share, a QR picture to show from the phone.
private struct InviteLinkCard: View {
    /// «в группу» or «в сообщество».
    var into = Strings.Invite.intoGroup
    let link: InviteLink
    let title: String
    @State private var qr = false
    @State private var copied = false
    private func action(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 4) {
            // One height for every symbol, so the words below sit on one line whatever the symbol's shape («QR-код» rode high).
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).frame(height: 24)
            Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.6)
                // Three buttons in a row: past this size their words became «К…».
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }.frame(maxWidth: .infinity, minHeight: 48)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(link.url.replacingOccurrences(of: "https://", with: "")).font(.body.monospaced()).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.friendsMuted.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityLabel(Strings.Invite.link)
            // The symbol over a short word, three equal buttons.
            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string = link.url; copied = true
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                } label: {
                    action(copied ? Strings.Invite.copied : Strings.Chat.copy, copied ? "checkmark" : "doc.on.doc")
                }
                if let url = URL(string: link.url) {
                    ShareLink(item: url, subject: Text(Strings.Invite.subject(into, title)), message: Text(Strings.Invite.message(into, title))) {
                        action(Strings.Chat.linkShare, "square.and.arrow.up")
                    }
                }
                Button { qr = true } label: { action(Strings.Invite.qr, "qrcode") }
            }
            .rowButton(shape: .roundedRectangle(radius: 14))
        }
        .padding(.vertical, 6)
        // The separator under the card runs from the card's own edge, as under «Сбросить ссылку».
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        .sheet(isPresented: $qr) { InviteQRSheet(link: link, title: title, community: into == Strings.Invite.intoCommunity) }
        // «Скопировано» goes back to «Копировать» after a moment, as the profile's friend code does.
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if !Task.isCancelled { copied = false }
        }
    }
}

/// The link as a QR picture: others point the iPhone camera at the screen. It is drawn here
/// only; the app's attendance scanner is not involved.
struct InviteQRSheet: View {
    let link: InviteLink
    let title: String
    var community = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Spacer(minLength: 8)
                if let image = Self.image(link.url) {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit().frame(maxWidth: 280)
                        .padding(18).background(Color.white, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                        .accessibilityLabel((community ? Strings.Invite.qrLabelCommunity(title) : Strings.Invite.qrLabelGroup(title)))
                }
                Text(title).font(.title3.bold()).multilineTextAlignment(.center)
                Text(Strings.Invite.qrHint).font(.subheadline).foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center)
                if let url = URL(string: link.url), let image = Self.image(link.url) {
                    ShareLink(item: Image(uiImage: image), preview: SharePreview((community ? Strings.Invite.qrTitleCommunity(title) : Strings.Invite.qrTitleGroup(title)), image: Image(uiImage: image))) {
                        Label(Strings.Invite.shareCode, systemImage: "square.and.arrow.up")
                    }.glassButton().controlSize(.large).accessibilityHint(url.absoluteString)
                }
                Spacer()
            }.padding(24).dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .navigationTitle(Strings.Invite.qr).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(Strings.Common.done) { dismiss() } } }
        }.pairxTint()
    }
    /// A sharp QR picture of the address, error correction M, as the camera reads it from a screen.
    static func image(_ text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8); filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// «Пригласительные ссылки»: the primary link, more links for admins, revoked links.
struct GroupInviteLinksScreen: View {
    @StateObject var model: GroupInvitesModel
    @State private var editing: InviteLink?
    @State private var creating = false
    @State private var resetting = false
    @State private var clearing = false
    /// A link revoked by a swipe asks first, as «Отозвать ссылку» on its own page does.
    @State private var revoking: InviteLink?
    var body: some View {
        List {
            Section {
                if let primary = model.primary { InviteLinkCard(into: model.into, link: primary, title: model.title) }
                else if model.loading { ProgressView().frame(maxWidth: .infinity) }
                if model.manages, model.primary != nil {
                    Button(Strings.Invite.reset, role: .destructive) { resetting = true }
                }
            } header: { Text(Strings.Invite.mainLink) } footer: {
                Text(Strings.Invite.mainLinkNote(model.into))
            }
            if model.manages {
                Section {
                    Button { creating = true } label: { Label(Strings.Invite.createNew, systemImage: "link.badge.plus") }
                    ForEach(model.links) { link in
                        NavigationLink { GroupInviteLinkScreen(model: model, link: link) } label: { row(link) }
                            .swipeActions { Button(Strings.Invite.revoke, role: .destructive) { revoking = link } }
                    }
                } header: { Text(Strings.Invite.moreLinks) } footer: {
                    Text((model.community ? Strings.Invite.moreLinksNoteCommunity : Strings.Invite.moreLinksNoteGroup))
                }
                if !model.revoked.isEmpty {
                    Section {
                        ForEach(model.revoked) { link in
                            row(link).swipeActions { Button(Strings.Common.delete, role: .destructive) { model.delete(link) } }
                        }
                        Button(Strings.Invite.deleteRevoked, role: .destructive) { clearing = true }
                    } header: { Text(Strings.Invite.revokedLinks) }
                }
            }
            if !model.notice.isEmpty { Section { Text(model.notice).foregroundStyle(Color.friendsMuted) } }
        }
        .navigationTitle(Strings.Space.inviteLinks).navigationBarTitleDisplayMode(.inline)
        .disabled(model.busy)
        .onAppear { model.load() }
        .refreshable { model.load() }
        .sheet(isPresented: $creating) { NavigationStack { GroupInviteEditor(model: model, link: nil) }.pairxTint().environment(\.colorScheme, model.dark ? .dark : .light) }
        .confirmationDialog(Strings.Invite.resetQuestion, isPresented: $resetting, titleVisibility: .visible) {
            Button(Strings.Invite.resetShort, role: .destructive) { model.reset() }
        } message: { Text(Strings.Invite.resetNote) }
        .confirmationDialog(Strings.Invite.deleteRevokedQuestion, isPresented: $clearing, titleVisibility: .visible) {
            Button(Strings.Common.delete, role: .destructive) { model.deleteRevoked() }
        }
        .confirmationDialog(Strings.Invite.revokeQuestion, isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } }), titleVisibility: .visible, presenting: revoking) { link in
            Button(Strings.Invite.revoke, role: .destructive) { model.revoke(link) }
        } message: { _ in Text(Strings.Invite.revokeNote(model.inside)) }
    }
    private func row(_ link: InviteLink) -> some View {
        HStack(spacing: 14) {
            Image(systemName: link.requires_approval ? "person.badge.clock" : "link").foregroundStyle(link.working() ? Color.friendsAccent : Color.friendsMuted)
                .frame(width: 32, height: 32).background((link.working() ? Color.friendsAccent : Color.friendsMuted).opacity(0.12), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(link.title ?? link.url.replacingOccurrences(of: "https://", with: "")).lineLimit(1).truncationMode(.middle)
                Text([GroupInvitesModel.status(link), model.isOwner && link.created_by != model.store.selfID ? link.creator_name : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(Color.friendsMuted).lineLimit(2)
            }
        }
    }
}

/// A link's own page: the link, who joined through it, its requests, changing or revoking it.
struct GroupInviteLinkScreen: View {
    @ObservedObject var model: GroupInvitesModel
    let link: InviteLink
    @Environment(\.dismiss) private var dismiss
    @State private var joined: [GroupReader]?
    @State private var joinedProblem: String?
    @State private var editing = false
    @State private var revoking = false
    var body: some View {
        List {
            Section { InviteLinkCard(into: model.into, link: link, title: model.title) } footer: { Text(GroupInvitesModel.status(link)) }
            if link.requires_approval {
                Section { NavigationLink { GroupJoinRequestsScreen(model: model, invite: link.id) } label: {
                    LabeledContent(Strings.Chat.joinRequests, value: link.pending > 0 ? String(link.pending) : "")
                } }
            }
            Section {
                if let joinedProblem {
                    Text(joinedProblem).foregroundStyle(Color.friendsMuted)
                } else if let joined {
                    if joined.isEmpty { Text(Strings.Invite.noOneByLink).foregroundStyle(Color.friendsMuted) }
                    ForEach(joined) { person in
                        HStack(spacing: 14) {
                            FriendsAvatar(name: person.name, image: model.avatar(person.mobile_account_id), size: 40, id: person.id)
                            Text(person.name).lineLimit(1)
                        }
                    }
                } else { ProgressView().frame(maxWidth: .infinity) }
            } header: { Text(Strings.Invite.joinedByLink) }
            if !link.revoked {
                Section {
                    Button(Strings.Invite.edit) { editing = true }
                    Button(Strings.Invite.revokeLink, role: .destructive) { revoking = true }
                }
            }
        }
        .navigationTitle(link.title ?? Strings.Chat.fmtLinkTitle).navigationBarTitleDisplayMode(.inline)
        .task {
            // A failed request is said as such, not as «nobody joined».
            let memory = model.store.memory, key = "joined:" + link.id
            if joined == nil { joined = memory.recall(key) }
            do { let found = try await model.store.inviteJoined(link.id); joined = found; memory.keep(found, key) }
            catch { if joined == nil { joinedProblem = GroupInvitesModel.message(error) } }
        }
        .sheet(isPresented: $editing) { NavigationStack { GroupInviteEditor(model: model, link: link) }.pairxTint().environment(\.colorScheme, model.dark ? .dark : .light) }
        .confirmationDialog(Strings.Invite.revokeQuestion, isPresented: $revoking, titleVisibility: .visible) {
            Button(Strings.Invite.revoke, role: .destructive) { model.revoke(link); dismiss() }
        } message: { Text(Strings.Invite.revokeNote(model.inside)) }
    }
}

/// A new link or a change to one: title, requests, term, limit of joins.
struct GroupInviteEditor: View {
    @ObservedObject var model: GroupInvitesModel
    let link: InviteLink?
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var approval: Bool
    /// The term: an offered one by index, or a date of one's own (nil).
    @State private var term: Int?
    @State private var custom: Date
    @State private var limit: Int?
    @State private var ownLimit = ""
    /// The same creation repeated after a lost answer returns the same link.
    @State private var requestID = ChatIDs.messageKey()

    static var terms: [(title: String, seconds: TimeInterval?)] { [(Strings.Invite.hour, 3600), (Strings.Restrict.day, 86_400), (Strings.Restrict.week, 7 * 86_400), (Strings.Invite.noLimitTerm, nil)] }
    static let limits: [Int?] = [1, 10, 50, 100, nil]

    init(model: GroupInvitesModel, link: InviteLink?) {
        self.model = model; self.link = link
        _title = State(initialValue: link?.title ?? "")
        _approval = State(initialValue: link?.requires_approval ?? false)
        let unlimited = Self.terms.firstIndex { $0.seconds == nil }
        _term = State(initialValue: link?.expires_at == nil ? unlimited : nil)
        _custom = State(initialValue: link?.expires_at.map { Date(timeIntervalSince1970: $0) } ?? Date().addingTimeInterval(86_400))
        _limit = State(initialValue: link?.usage_limit)
        _ownLimit = State(initialValue: link?.usage_limit.map { Self.limits.contains($0) ? "" : String($0) } ?? "")
    }
    private var expires: Date? {
        if let term { return Self.terms[term].seconds.map { Date().addingTimeInterval($0) } }
        return custom
    }
    private var chosenLimit: Int? { approval ? nil : (Int(ownLimit).flatMap { (1...99_999).contains($0) ? $0 : nil } ?? limit) }

    var body: some View {
        List {
            Section {
                TextField(Strings.Invite.nameOptional, text: $title).onChange(of: title) { value in if value.count > 32 { title = String(value.prefix(32)) } }
            } footer: { Text(Strings.Invite.nameNote) }
            Section {
                Toggle(Strings.Chat.joinRequests, isOn: $approval)
            } footer: {
                Text(approval ? Strings.Invite.approvalNote(model.inside) : Strings.Invite.noApprovalNote)
            }
            Section {
                ForEach(Self.terms.indices, id: \.self) { index in choice(Self.terms[index].title, selected: term == index) { term = index } }
                choice(Strings.Invite.chooseDate, selected: term == nil) { term = nil }
                if term == nil {
                    DatePicker(Strings.Invite.until, selection: $custom, in: Date().addingTimeInterval(120)...Date().addingTimeInterval(365 * 86_400))
                        .environment(\.locale, AppLanguage.locale)
                }
            } header: { Text(Strings.Invite.expiry) } footer: {
                Text(expires.map { Strings.Invite.works + RestrictionText.term($0) + "." } ?? Strings.Invite.worksForever)
            }
            if !approval {
                Section {
                    ForEach(Self.limits.indices, id: \.self) { index in
                        let value = Self.limits[index]
                        choice(value.map { Strings.Invite.joinsCount($0) } ?? Strings.Invite.noLimit,
                               selected: ownLimit.isEmpty && limit == value) { limit = value; ownLimit = "" }
                    }
                    TextField(Strings.Invite.ownNumber, text: $ownLimit).keyboardType(.numberPad)
                } header: { Text(Strings.Invite.joinCount) } footer: { Text(Strings.Invite.joinCountNote) }
            }
            if !model.notice.isEmpty { Section { Text(model.notice).foregroundStyle(.red) } }
        }
        .navigationTitle(link == nil ? Strings.Invite.new : Strings.Invite.edit).navigationBarTitleDisplayMode(.inline)
        .disabled(model.busy).interactiveDismissDisabled(model.busy || title != (link?.title ?? ""))
        .onAppear { model.notice = "" }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.cancel) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                CommitButton(link == nil ? Strings.Chat.create : Strings.Common.done) {
                    model.save(link, title: title, expires: expires, limit: chosenLimit, approval: approval, requestID: requestID) { dismiss() }
                }.disabled(model.busy)
            }
        }
    }
    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack { Text(title).foregroundStyle(Color.friendsText); Spacer(); if selected { Image(systemName: "checkmark").foregroundStyle(Color.friendsAccent) } }
        }.accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// «Заявки на вступление»: who asked, when; accept or dismiss one by one or all at once.
struct GroupJoinRequestsScreen: View {
    @ObservedObject var model: GroupInvitesModel
    /// Only the requests of one link, from its page.
    var invite: String?
    @State private var everyone = false
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        List {
            if let requests = model.requests {
                if requests.isEmpty {
                    VStack(spacing: 8) {
                        PairxAnimationImage(animation: .mailbox).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                        Text(Strings.Invite.noRequests).foregroundStyle(Color.friendsMuted)
                    }.frame(maxWidth: .infinity).padding(.vertical, 16).listRowBackground(Color.clear)
                }
                ForEach(requests) { request in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 14) {
                            FriendsAvatar(name: request.name, image: model.avatar(request.mobile_account_id), size: 44, id: request.id)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(request.name).font(.headline).lineLimit(1)
                                if let at = request.requested_at {
                                    Text(Strings.Invite.requestPrefix + Date(timeIntervalSince1970: at).formatted(.relative(presentation: .named).locale(AppLanguage.locale)))
                                        .font(.caption).foregroundStyle(Color.friendsMuted)
                                }
                            }
                        }
                        // Side by side at the accessibility sizes «Отклонить» was cut: there they stand one under the other.
                        (typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))) {
                            Button { model.decide([request.id], approve: true) } label: { Text(Strings.Profile.accept).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity) }.rowButton(prominent: true)
                            Button { model.decide([request.id], approve: false) } label: { Text(Strings.Invite.decline).lineLimit(1).minimumScaleFactor(0.6).frame(maxWidth: .infinity) }.rowButton()
                        }.controlSize(.regular).dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    }.padding(.vertical, 4)
                }
            } else if let problem = model.requestsProblem { ListProblem(text: problem) { model.loadRequests(invite: invite) } }
            else { ProgressView().frame(maxWidth: .infinity) }
            if !model.notice.isEmpty { Section { Text(model.notice).foregroundStyle(Color.friendsMuted) } }
        }
        .navigationTitle(Strings.Chat.joinRequests).navigationBarTitleDisplayMode(.inline)
        .disabled(model.busy)
        .toolbar {
            if invite == nil, (model.requests?.count ?? 0) > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(Strings.Invite.acceptAll) { model.decide([], all: true, approve: true) }
                        Button(Strings.Invite.declineAll, role: .destructive) { everyone = true }
                    } label: { Image(systemName: "ellipsis") }.accessibilityLabel(Strings.Invite.allRequests)
                }
            }
        }
        .confirmationDialog(Strings.Invite.declineAllQuestion, isPresented: $everyone, titleVisibility: .visible) {
            Button(Strings.Invite.declineAll, role: .destructive) { model.decide([], all: true, approve: false) }
        }
        .onAppear { model.loadRequests(invite: invite) }
        .refreshable { model.loadRequests(invite: invite) }
    }
}

/// The requests screen on its own (from «Изменить» or the bar over the chat), owning its model.
struct GroupJoinRequestsRoot: View {
    @StateObject var model: GroupInvitesModel
    var body: some View { GroupJoinRequestsScreen(model: model) }
}

/// What an invite link someone sent opens to: the group, how many are in it, and joining or asking.
struct GroupInviteSheet: View {
    let session: ChatSession
    let code: String
    @Environment(\.dismiss) private var dismiss
    @State private var preview: InvitePreview?
    @State private var photo: UIImage?
    @State private var error = ""
    @State private var busy = false
    @State private var asked = false
    /// The preview failed for want of an answer, not because the link is dead: the sheet offers to try again.
    @State private var retryable = false
    var body: some View {
        VStack(spacing: 14) {
            if let preview {
                FriendsAvatar(name: preview.shownTitle, image: photo, size: 92).padding(.top, 28)
                HStack(spacing: 6) {
                    if preview.protected == true { Image(systemName: "lock.fill").foregroundStyle(Color(uiColor: .pairxAccent)).accessibilityHidden(true) }
                    Text(preview.shownTitle).font(.title2.bold()).multilineTextAlignment(.center)
                }
                Text(PairxChatController.members(preview.member_count)).font(.subheadline).foregroundStyle(.secondary)
                if !preview.about.isEmpty {
                    Text(preview.about).font(.body).multilineTextAlignment(.center).foregroundStyle(Color.friendsText).padding(.horizontal, 8)
                }
                Spacer(minLength: 12)
                if !error.isEmpty { Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
                action(preview)
            } else if !error.isEmpty {
                Spacer()
                PairxAnimationImage(animation: .link).frame(width: PairxAnimation.side, height: PairxAnimation.side).accessibilityHidden(true)
                Text(error).multilineTextAlignment(.center).foregroundStyle(Color.friendsMuted)
                Spacer()
                if retryable {
                    Button { Task { await load() } } label: { Text(Strings.Common.retry).frame(maxWidth: .infinity) }
                        .glassButton(prominent: true).controlSize(.large)
                }
                Button(Strings.Common.close) { dismiss() }.glassButton().controlSize(.large)
            } else {
                Spacer(); ProgressView(); Spacer()
            }
        }
        .padding(24).frame(maxWidth: .infinity)
        // Nothing scrolls here: the name and the button fit half a screen up to this size.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .task { await load() }
    }
    @ViewBuilder private func action(_ preview: InvitePreview) -> some View {
        if preview.member {
            Button { open(preview) } label: { Text(preview.kind == "community" ? Strings.Space.open : Strings.Invite.openGroup).frame(maxWidth: .infinity) }.glassButton(prominent: true).controlSize(.large)
        } else if preview.requested || asked {
            Text(Strings.Invite.requestSent).font(.subheadline).foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center)
            Button(Strings.Profile.cancelRequest, role: .destructive) { cancel(preview) }.disabled(busy)
        } else {
            Button { join(preview) } label: {
                HStack { if busy { ProgressView() }; Text(preview.requires_approval ? Strings.Invite.request : preview.kind == "community" ? Strings.Space.join : Strings.Invite.joinGroup) }.frame(maxWidth: .infinity)
            }.glassButton(prominent: true).controlSize(.large).disabled(busy)
            if preview.requires_approval {
                Text(Strings.Invite.adminsReview).font(.footnote).foregroundStyle(Color.friendsMuted)
            }
        }
    }
    /// A link usually opens the app from another one (Telegram, Safari), right as the chat reconnects and catches up, often
    /// on a weak mobile network. Asking once and giving up left people with nothing but «Закрыть», so the preview (a read,
    /// safe to repeat) waits for the connection and quietly asks again a few times before it says so.
    private func load() async {
        error = ""; retryable = false
        var attempt = 0
        while !Task.isCancelled {
            await waitForConnection(timeout: 20)
            do {
                let found = try await session.store.resolveInvite(code)
                preview = found
                if let id = found.photo, let address = session.invitePhotoURL(conversation: found.conversation_id, photo: id, code: code) {
                    photo = await GroupMediaLoader.image(address)
                }
                return
            } catch {
                guard !Task.isCancelled else { return }
                let transient = Self.unanswered(error)
                if transient, attempt < 2 {
                    attempt += 1
                    try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000)
                    continue
                }
                retryable = transient
                self.error = transient ? Strings.Invite.loadFailed : (error as? ChatError)?.message ?? Strings.Invite.openFailed
                return
            }
        }
    }
    /// Until the chat is connected (or `timeout` passes, and the request then says why).
    private func waitForConnection(timeout: TimeInterval) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !session.store.connected, Date() < deadline, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
    }
    /// No answer rather than a refusal: the request timed out (504), was cut by a reconnect or waited for one (code 0).
    private static func unanswered(_ error: Error) -> Bool {
        switch error as? ChatError {
        case .server(let code, _, _): return code == 0 || code == 504
        case .transport: return true
        default: return false
        }
    }
    private func join(_ preview: InvitePreview) {
        // Joining counts against the link's limit: never twice.
        guard !busy else { return }
        busy = true; error = ""
        Task {
            do {
                // A link to a community opens it in «Сообщества».
                let result = try await session.store.joinInvite(code, community: preview.kind == "community")
                if result.state == "requested" { asked = true } else { dismiss() }
            } catch {
                // Joining counts against the link's limit, so it is never repeated by itself; the button stays to try again.
                self.error = Self.unanswered(error) ? Strings.Invite.joinUnconfirmed : (error as? ChatError)?.message ?? Strings.Space.joinFailed
            }
            busy = false
        }
    }
    private func cancel(_ preview: InvitePreview) {
        guard !busy else { return }
        busy = true; error = ""
        Task {
            do {
                try await session.store.cancelJoinRequest(preview.conversation_id)
                asked = false; self.preview?.requested = false
            } catch { self.error = (error as? ChatError)?.message ?? Strings.Invite.cancelFailed }
            busy = false
        }
    }
    private func open(_ preview: InvitePreview) {
        if preview.kind == "community" { session.store.requestOpenSpace(preview.conversation_id) } else { session.store.openConversation(id: preview.conversation_id) }
        dismiss()
    }
}
