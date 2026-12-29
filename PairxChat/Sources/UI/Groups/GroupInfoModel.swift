import SwiftUI
import UIKit

/// A group's page and its settings, laid out: the page with members and shared
/// media, and «Изменить» with the profile, history, permissions, removed users and administrators. The server
/// checks every right; the screens only hide what the reader may not do.
@MainActor final class GroupInfoModel: ObservableObject {
    enum Tab: String, CaseIterable, Identifiable {
        case members, media, files, voice, links, apps
        var id: String { rawValue }
        var title: String {
            switch self {
            case .members: return Strings.Space.members
            case .media: return Strings.Profile.paneMedia
            case .files: return Strings.Profile.paneFiles
            case .voice: return Strings.Profile.paneVoice
            case .links: return Strings.Profile.paneLinks
            case .apps: return Strings.ChatList.sectionApps
            }
        }
    }

    let session: ChatSession
    let id: String
    @Published private(set) var info: GroupInfo?
    @Published private(set) var members: [ChatGroupMember] = []
    @Published private(set) var next: String?
    @Published private(set) var loading = false
    /// Something is on its way that the page waits for: people added or removed, the group left or handed over.
    @Published private(set) var busy = false
    /// Any change is on its way: the bar's spinner says so (GroupPageController).
    @Published private(set) var saving = false
    /// «Редактировать» was tapped (GroupPageController's button in the bar): the editing sheet is up.
    @Published var editing = false
    @Published var notice = ""
    /// Whom a protected group did not take, a line for each reason: more than the notice at the foot has room or time for.
    @Published var notAdded: String?
    /// The group's photo as the page shows it.
    @Published private(set) var photo: UIImage?
    /// Searching the members by name or username; the server does it, for groups of any size.
    @Published var query = "" { didSet { if query != oldValue { searchMembers() } } }
    @Published var tab: Tab = .members { didSet { if tab != oldValue { showTab() } } }
    /// The administrators (owner first) and the removed users, read when their screens open.
    @Published private(set) var admins: [ChatGroupMember]?
    @Published private(set) var removed: [GroupBan]?
    /// Why a list did not come, for its screen to say with another try: without it the screen spun for good.
    @Published private(set) var adminsProblem: String?
    @Published private(set) var removedProblem: String?
    /// Members restricted now: the exceptions of «Разрешения», for those who may ban.
    @Published private(set) var restricted: [GroupRestriction]?
    /// Who has to update before the owner may turn the group protected; nil while being found out.
    @Published private(set) var protectionBlockers: [ChatGroupMember]?
    /// What keeps each of them out, by their id in the chat.
    private(set) var protectionReasons: [String: GroupRefusal] = [:]
    /// Everyone who goes into the protected group, as the owner's sheet shows them: exactly they are sealed.
    @Published private(set) var protectionPeople: [ChatGroupMember]?
    /// Nobody manages the protected group, and this account joined first.
    @Published private(set) var claimsAdmin = false
    @Published private(set) var succession = GroupSuccession()
    @Published private(set) var successorName = ""
    private var photoID: String?
    private var generation = 0
    private var loaded = false
    private var signature = ""
    /// Leaving or deleting the group closes its conversation, and this page with it.
    var onClose: (() -> Void)?
    /// «Показать в чате» on a shared item: the conversation shows its message.
    var onJump: ((String) -> Void)?
    /// «Поиск»: back to the chat with its search open (the header gave its search button up).
    var onSearch: (() -> Void)?
    /// A member's profile, as a tap on them opens it in Telegram.
    var onMember: ((ChatGroupMember) -> Void)?
    /// Whether a member's row leads anywhere: everyone but me.
    func opens(_ m: ChatGroupMember) -> Bool { m.id != store.selfID }

    init(session: ChatSession, id: String) {
        self.session = session; self.id = id
        // Opened again: the page as it was, read anew behind that (ScreenMemory).
        let memory = session.store.memory
        if let known = memory.recall(key("page"), as: Known.self) {
            info = known.info; members = known.members; next = known.next
            loadPhoto(known.info.photo)
        }
    }
    private struct Known { let info: GroupInfo, members: [ChatGroupMember], next: String? }
    private func key(_ part: String) -> String { "group:\(id):\(part)" }
    var store: ChatStore { session.store }
    var conversation: Conversation? { store.conversations.first { $0.id == id } }
    var title: String { info?.title ?? conversation?.name ?? Strings.Share.group }
    var rights: Int { info?.rights ?? conversation?.rights ?? 0 }
    var role: String { info?.role ?? conversation?.role ?? "member" }
    var count: Int { info?.member_count ?? conversation?.member_count ?? members.count }
    var muted: Bool { conversation?.is_muted == true }
    var dark: Bool { session.current.dark }
    var isOwner: Bool { role == "owner" }
    /// A protected group's name, description and photo are sealed by its owner and admins only.
    func can(_ right: Int) -> Bool {
        if right == GroupRights.changeInfo, isProtected, role == "member" { return false }
        return GroupRights.has(rights, right)
    }
    /// Who sees «Изменить»: administrators, and members the group lets change its profile.
    var edits: Bool { role != "member" || can(GroupRights.changeInfo) }
    /// A protected group's photo is encrypted by the phone into the media storage, which the server must have.
    var canChangePhoto: Bool { can(GroupRights.changeInfo) && (!isProtected || store.storageReady) }
    /// A protected group.
    var isProtected: Bool { conversation?.isProtected == true }
    /// The owner of an open group may turn it protected.
    var mayProtect: Bool { (isOwner && !isProtected && store.groupsSealable) || Self.demoE2EE }
    /// A debug build's demonstration of these screens (`-demoGroupE2EE`): nothing leaves the device.
    static var demoE2EE: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-demoGroupE2EE")
        #else
        false
        #endif
    }

    // MARK: Reading

    func load() {
        generation += 1
        let run = generation, search = query.trimmingCharacters(in: .whitespaces)
        loading = true; loaded = true
        Task {
            do {
                // Asked together: neither needs the other's answer.
                async let asked = store.groupInfo(id)
                async let listed = store.groupMembers(id, query: search.isEmpty ? nil : search)
                let (info, page) = try await (asked, listed)
                guard run == generation else { return }
                read(info); members = page.members; next = page.next_cursor
                if search.isEmpty { store.memory.keep(Known(info: info, members: page.members, next: page.next_cursor), key("page")) }
                loadPhoto(info.photo)
                if admins != nil { loadAdmins() }
                if removed != nil { loadRemoved() }
                if restricted != nil { loadRestricted() }
                if isProtected {
                    claimsAdmin = await store.mayClaimAdmin(id)
                    succession = await store.groupSuccession(id)
                    if let successor = succession.successor { successorName = store.sealedName(of: successor) }
                }
                if Self.demoE2EE {
                    claimsAdmin = true
                    succession = GroupSuccession(successor: "demo", mine: true, mayCancel: true)
                    self.info?.owner_change_at = Date().timeIntervalSince1970 + 6 * 86_400
                }
            } catch { if run == generation { notice = Self.message(error) } }
            if run == generation { loading = false }
        }
    }
    /// What the server says of the group, under my changes it has not answered for.
    private func read(_ said: GroupInfo) {
        going?.read(said)
        info = going?.shown ?? said
    }
    /// The store changed. Someone else may have renamed the group, changed its members or its settings while the
    /// page is open: it reads them again then.
    func storeChanged() {
        objectWillChange.send()
        guard let c = conversation else { return }
        let now = [c.name, String(c.member_count ?? 0), c.photo ?? "", c.role ?? "", String(c.rights ?? 0),
                   c.last_service != nil ? c.last_id ?? "" : "", String(store.groupRevisions[id] ?? 0)].joined(separator: "|")
        // What the conversation's media list, pin and sound say of a failure is said here too: the page covers the chat.
        if store.infoError != infoProblem {
            infoProblem = store.infoError
            if tab == .members, !infoProblem.isEmpty { notice = infoProblem }
        }
        if let before = reporting, !store.error.isEmpty, store.error != before { reporting = nil; notice = store.error }
        guard now != signature else { return }
        let first = signature.isEmpty; signature = now
        guard loaded, !first else { return }
        // Read once after my last change on its way, not after each of them.
        if waiting == 0 { load() } else { missed = true }
    }
    private var infoProblem = ""
    private func searchMembers() {
        generation += 1
        let run = generation, search = query.trimmingCharacters(in: .whitespaces)
        loading = true
        Task {
            if !search.isEmpty { try? await Task.sleep(nanoseconds: 250_000_000) }
            guard run == generation else { return }
            // Typed before the page itself had loaded: this run took its place, so it reads the group too.
            if info == nil { load(); return }
            do {
                let page = try await store.groupMembers(id, query: search.isEmpty ? nil : search)
                guard run == generation else { return }
                members = page.members; next = page.next_cursor
            } catch { if run == generation { notice = Self.message(error) } }
            if run == generation { loading = false }
        }
    }
    func more() {
        guard let cursor = next, !loading else { return }
        let run = generation, search = query.trimmingCharacters(in: .whitespaces)
        loading = true
        Task {
            do {
                let page = try await store.groupMembers(id, cursor: cursor, query: search.isEmpty ? nil : search)
                guard run == generation else { return }
                members += page.members.filter { member in !members.contains { $0.id == member.id } }
                next = page.next_cursor
            } catch { if run == generation { notice = Self.message(error) } }
            if run == generation { loading = false }
        }
    }
    private func loadPhoto(_ id: String?) {
        guard id != photoID else { return }
        photoID = id
        guard let id, var group = conversation else { photo = nil; return }
        group.photo = id
        guard let address = session.groupPhotoURL(group) else { return }
        if let ready = ImageCache.shared.getFromMemory(address) { photo = ready; return }
        // The row's small one stands in until the photo itself is read.
        if let small = AvatarThumbnails.held(address, side: 60) { photo = small }
        Task {
            guard let image = await GroupMediaLoader.image(address), photoID == id else { return }
            photo = image
        }
    }
    /// Owners and admins come first in the member list: pages are read until the first ordinary member.
    func loadAdmins() {
        adminsProblem = nil
        if admins == nil { admins = store.memory.recall(key("admins")) }
        Task {
            var found: [ChatGroupMember] = [], cursor: String?
            do {
                repeat {
                    let page = try await store.groupMembers(id, cursor: cursor)
                    found += page.members.filter { $0.role != "member" }
                    cursor = page.members.contains { $0.role == "member" } ? nil : page.next_cursor
                } while cursor != nil
                admins = found
                store.memory.keep(found, key("admins"))
            } catch { if admins == nil { adminsProblem = Self.message(error) } else { notice = Self.message(error) } }
        }
    }
    func loadRemoved() {
        removedProblem = nil
        if removed == nil { removed = store.memory.recall(key("removed")) }
        Task {
            do { let found = try await store.bannedMembers(id); removed = found; store.memory.keep(found, key("removed")) }
            catch { if removed == nil { removedProblem = Self.message(error) } else { notice = Self.message(error) } }
        }
    }
    func loadRestricted() {
        if restricted == nil { restricted = store.memory.recall(key("restricted")) }
        Task {
            do { let found = try await store.restrictedMembers(id); restricted = found; store.memory.keep(found, key("restricted")) } catch { notice = Self.message(error) }
        }
    }
    /// What the group lets ordinary members do: a restriction can take only that.
    var allowed: Int { info?.member_rights ?? 0 }

    // MARK: Shared media: the conversation's own media list, as on a personal profile

    private var category: MediaCategory? {
        switch tab {
        case .members: return nil
        case .media: return .media
        case .files: return .files
        case .voice: return .voice
        case .links: return .links
        case .apps: return .apps
        }
    }
    /// «Ссылки» where the server lists them (`conversation_media`).
    /// «Приложения» likewise: the apps sent into the group.
    var tabs: [Tab] { Tab.allCases.filter { ($0 != .links || store.linksSupported) && ($0 != .apps || store.appsTabSupported) } }
    /// A row of «Приложения» was tapped: the app of that message opens as from its card in the chat.
    func openApp(_ message: Message) {
        guard let app = message.app, let presenter = AppsRuntime.topController() else { return }
        AppsRuntime.shared.openInChat(messageID: message.id, author: message.sender_name, dark: dark, from: presenter, conversation: id, appID: app.id)
    }
    /// A row of «Ссылки» was tapped: the link opens as one in the chat does — an invite inside Pairx, a web address in the browser.
    func openLink(_ value: String) {
        if let code = InviteCode.parse(value) { store.openInvite(code); return }
        if let name = SpaceName.link(value) { ChatRuntime.shared.openCommunity(name); return }
        guard let url = URL(string: value), ["https", "http", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") else { return }
        AppLinks.follow(url)
    }
    private func showTab() {
        guard let category else { return }
        if !store.infoOpen { store.info() }
        store.mediaCategory(category)
        if store.infoItems.isEmpty, !store.infoBusy { store.mediaRetry() }
    }
    var mediaItems: [Message] { store.infoOpen && store.infoTab == category ? store.infoItems : [] }
    var mediaBusy: Bool { store.infoBusy }
    var mediaHasMore: Bool { store.infoHasMore }
    var mediaError: String { store.infoError }
    var mediaSupported: Bool { store.mediaSupported }
    func mediaMore() { store.mediaMore() }
    /// The address of a shared item's picture: its thumbnail, or the photo itself.
    func thumbnail(_ m: Message) -> String? {
        let value = ChatViewStateBuilder.message(m, in: conversation, selfID: store.selfID, origin: store.media?.origin, account: store.account,
                                                 demoURL: session.demoAttachment(m), demoPoster: session.demoPoster(m))
        return value.attachment_thumb_url ?? (m.photo_id != nil ? value.attachment_url : nil)
    }
    func jump(_ messageID: String) { onJump?(messageID) }

    // MARK: Opening shared things in place: the chat only from «Показать в чате»

    /// What is done with a shared file: opened, shared, or saved to Files.
    enum MediaAction { case open, share, save }
    /// A photo or a video of the page opens in the gallery over it, paging through the page's photos and videos.
    var onOpenPhoto: ((String) -> Bool)?
    /// A file (or any attachment, to share or save) downloaded and handed over; the host presents it.
    var onMedia: ((String, MediaAction) -> Void)?
    /// «Переслать» on a shared item.
    var onForward: ((String) -> Void)?

    /// The message as the conversation draws it: with the addresses of its attachment.
    func presentation(_ m: Message) -> PairxMessage {
        ChatViewStateBuilder.message(m, in: conversation, selfID: store.selfID, origin: store.media?.origin, account: store.account,
                                     demoURL: session.demoAttachment(m), demoPoster: session.demoPoster(m))
    }
    /// The attachment's address, when it is one the chat may load.
    func attachment(_ m: Message) -> URL? {
        presentation(m).attachment_url.flatMap(URL.init(string:)).flatMap { AttachmentURL.canLoad($0) ? $0 : nil }
    }
    func isVisual(_ m: Message) -> Bool { m.photo_id != nil || m.media?.kind == .video }
    func isVoice(_ m: Message) -> Bool { m.media?.kind == .voice }

    /// A tap on a shared thing: a photo or video in the gallery, a voice message plays or pauses here, a file opens —
    /// downloaded first, with its progress on the row, a second tap stopping the download.
    func open(_ m: Message) {
        if isVisual(m) {
            if onOpenPhoto?(m.id) != true { notice = Strings.Profile.attachmentOpenFailed }
            return
        }
        if isVoice(m) { playVoice(m); return }
        guard let url = attachment(m) else { notice = Strings.Profile.attachmentOpenFailed; return }
        if case .loading = AttachmentStore.shared.state(for: url) { stopped.insert(m.id); AttachmentStore.shared.cancel(url); return }
        stopped.remove(m.id)
        onMedia?(m.id, .open)
    }
    /// Downloads stopped by a second tap: their end is no failure to report.
    var stopped: Set<String> = []
    func playVoice(_ m: Message) {
        let player = AudioPlayerManager.shared
        player.prepare(mediaItems.map(presentation), chatTitle: title, selfID: store.selfID)
        player.playVoice(id: m.id, conversation: id)
    }
    func share(_ m: Message) { onMedia?(m.id, .share) }
    func save(_ m: Message) { onMedia?(m.id, .save) }
    var forwards: Bool { onForward != nil && store.connected }
    func forward(_ m: Message) { onForward?(m.id) }
    func caption(_ m: Message) -> String { m.text.isEmpty ? m.forward_text ?? "" : m.text }

    // MARK: Who may do what to whom (the server's rules)

    func canPromote(_ m: ChatGroupMember) -> Bool { m.id != store.selfID && m.role == "member" && can(GroupRights.addAdmins) }
    /// An admin's rights are changed by the owner or by the admin who appointed them.
    func canEditAdmin(_ m: ChatGroupMember) -> Bool {
        m.id != store.selfID && m.role == "admin" && can(GroupRights.addAdmins) && (isOwner || m.appointed_by_me)
    }
    func canRemove(_ m: ChatGroupMember) -> Bool {
        m.id != store.selfID && m.role != "owner" && can(GroupRights.ban) && (m.role == "member" || isOwner || m.appointed_by_me)
    }
    func canHandOver(_ m: ChatGroupMember) -> Bool { isOwner && m.id != store.selfID }
    /// Everything a member wrote can be erased by a moderator who could also act on them.
    func canDeleteAll(_ m: ChatGroupMember) -> Bool {
        m.id != store.selfID && m.role != "owner" && can(GroupRights.deleteMessages) && (m.role == "member" || isOwner || m.appointed_by_me)
    }
    func deleteAll(_ m: ChatGroupMember) {
        perform(reload: false) { [store, id] in
            let count = try await store.moderate(id, user: m.id, message: nil, deleteAll: true, action: .none, until: nil, report: false)
            return count == 0 ? Strings.Group.noMessagesFrom(m.name) : Strings.Group.deletedCount(count)
        }
    }
    /// Admins are dismissed before they can be restricted.
    func canRestrict(_ m: ChatGroupMember) -> Bool { m.id != store.selfID && m.role == "member" && can(GroupRights.ban) }
    func manages(_ m: ChatGroupMember) -> Bool { canPromote(m) || canEditAdmin(m) || canRemove(m) || canHandOver(m) || canRestrict(m) || canDeleteAll(m) }

    /// What a new admin may do: everything but appointing admins, and never more than I may.
    var newAdminRights: Int { GroupRights.adminDefaults & grantable }
    /// Nobody grants a right they do not have.
    var grantable: Int { isOwner ? GroupRights.all : rights & GroupRights.all }

    // MARK: Changes

    /// One after another, none dropped: a name saved while the new photo still uploaded was lost without a word.
    private var changes: Task<Void, Never>?
    private var waiting = 0, holding = 0
    /// The page has to be read once what is on its way is over: something of the group changed, or may have.
    private var missed = false
    /// `holds`: the page waits for it. `reload`: only the server knows what it leads to.
    private func perform(reload: Bool = true, holds: Bool = true, _ work: @escaping () async throws -> String?) {
        if waiting == 0 { notice = "" }
        waiting += 1; saving = true
        if holds { holding += 1; busy = true }
        let before = changes
        changes = Task {
            await before?.value
            do { if let done = try await work() { notice = done } } catch {
                notice = Self.message(error)
                if ChatStore.uncertain(error) { missed = true }
            }
            waiting -= 1; saving = waiting > 0
            if holds { holding -= 1; busy = holding > 0 }
            if reload { missed = true }
            if missed, waiting == 0 { missed = false; load() }
        }
    }
    /// My changes of the group's settings the server has not answered for, over what it said; `info` is the two together.
    private var going: ChangesGoing<GroupInfo>?
    /// A setting shows at once and the page goes on. The server's answer confirms it, or takes only this change back.
    /// `request` gets the group as the server has it with this change alone.
    private func change(_ apply: @escaping (inout GroupInfo) -> Void, _ request: @escaping (GroupInfo) async throws -> Void) {
        guard let info else { return }
        let token = UUID()
        var now = going ?? ChangesGoing(info)
        now.lay(token, apply)
        going = now; self.info = now.shown
        let laid = now.asked(token)
        perform(reload: false, holds: false) { [weak self] in
            do { try await request(self?.going?.asked(token) ?? laid) } catch { self?.answered(token, taken: false); throw error }
            self?.answered(token, taken: true)
            return nil
        }
    }
    private func answered(_ token: UUID, taken: Bool) {
        going?.answered(token, taken: taken)
        if let going { info = going.shown; if going.isEmpty { self.going = nil } }
        // A page asked for before this answer may not have it: it is read anew instead.
        if loading { generation += 1; missed = true }
    }
    func add(_ people: [Person]) {
        if Self.demoE2EE {
            let reasons: [GroupRefusal] = [.outdated, .noKey, .noDevice, .notAllowed, .undecided]
            notAdded = ChatStore.refusedNotice(people.enumerated().map { ($1.name, reasons[$0 % reasons.count]) })
            return
        }
        perform { [store, id, weak self] in
            let result = try await store.addMembers(id, people: people)
            let refused = people.filter { result.refused.contains($0.id) }
            guard !refused.isEmpty else { return nil }
            if let why = result.notice, let self { self.notAdded = why; return nil }
            return Strings.Group.addRefusedFull(refused.map(\.name).joined(separator: ", "))
        }
    }
    /// Who has to update first, for the owner's sheet.
    func checkProtection() {
        protectionBlockers = nil
        protectionPeople = nil
        if Self.demoE2EE {
            let some = Array(members.filter { $0.id != store.selfID && !$0.isBot }.prefix(3))
            protectionPeople = members
            protectionReasons = Dictionary(uniqueKeysWithValues: zip(some.map(\.id), [.outdated, .noKey, .noDevice]))
            protectionBlockers = some
            return
        }
        Task { [store, id] in
            do {
                let plan = try await store.groupProtectionPlan(id)
                protectionPeople = plan.people
                protectionReasons = plan.reasons
                protectionBlockers = plan.blockers
            } catch { protectionBlockers = []; protectionPeople = []; notice = Self.message(error) }
        }
    }
    func protect(then done: @escaping () -> Void) {
        // Its open photo, whole, to be sealed again: the server erases the open one.
        var whole: URL?
        if let photoID, var group = conversation {
            group.photo = photoID
            if let address = session.groupPhotoURL(group), var components = URLComponents(string: address) {
                components.queryItems = components.queryItems?.filter { $0.name != "preview" }
                whole = components.url
            }
        }
        let people = protectionPeople ?? []
        perform { [store, id] in
            var photo: Data?
            if let whole { photo = try? await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(whole)).0 }
            try await store.protectGroup(id, people: people, photo: photo)
            done()
            return nil
        }
    }
    func claimAdmin() {
        guard !busy else { return }
        perform { [store, id, weak self] in
            try await store.claimAdmin(id)
            self?.claimsAdmin = false
            return nil
        }
    }
    /// When the owner's replacement under way may take effect; nil if the server does not say, or it will not.
    var successionDue: Date? { succession.ownerIsBack ? nil : info?.owner_change_at.map { Date(timeIntervalSince1970: $0) } }
    func changeOwner(_ step: ChatStore.SuccessionStep) {
        perform { [store, id] in try await store.groupSuccession(id, step); return nil }
    }
    /// The last owner or admin of a protected group names another before leaving (section 3.4).
    func mustNameAdmin() async -> Bool { isProtected ? await store.mustNameAdmin(id) : false }
    private var removingNow: Set<String> = []
    func remove(_ m: ChatGroupMember, ban: Bool, until: Date? = nil) {
        // The row stays until the group is read again: asked twice, the second answer would be an error.
        guard removingNow.insert(m.id).inserted else { return }
        perform { [store, id, weak self] in
            defer { self?.removingNow.remove(m.id) }
            try await store.removeMember(id, user: m.id, ban: ban, until: until)
            return nil
        }
    }
    /// Restricts a member: `keep` is what they keep of what the group allows; keeping everything lifts it.
    func restrict(_ m: ChatGroupMember, keep: Int, until: Date?) {
        perform(holds: false) { [store, id, weak self] in
            try await store.restrictMember(id, user: m.id, keep: keep, until: until)
            // The page's own reading takes the list along once it is open (`load`).
            if self?.restricted == nil { self?.loadRestricted() }
            return keep & (self?.allowed ?? 0) == (self?.allowed ?? 0) ? Strings.Group.restrictionsLifted : nil
        }
    }
    /// Appoints an admin or changes an admin's rights.
    func setAdmin(_ m: ChatGroupMember, rights: Int) {
        perform(holds: false) { [store, id] in try await store.setGroupRole(id, user: m.id, role: "admin", rights: rights); return nil }
    }
    func dismissAdmin(_ m: ChatGroupMember) { perform(holds: false) { [store, id] in try await store.setGroupRole(id, user: m.id, role: "member"); return nil } }
    func handOver(_ m: ChatGroupMember) { perform { [store, id] in try await store.setGroupRole(id, user: m.id, role: "owner"); return nil } }
    func unban(_ person: GroupBan) {
        // Off the list once the server has lifted it: a refusal left a person who is still banned out of sight.
        perform(reload: false, holds: false) { [store, id, weak self] in try await store.unban(id, user: person.id); self?.removed?.removeAll { $0.id == person.id }; return Strings.Group.canRejoin(person.name) }
    }
    func saveProfile(title: String, about: String) {
        guard let info else { return }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines), about = about.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title != info.title || about != info.about else { return }
        change({ $0.title = title; $0.about = about }) { [store, id] _ in
            try await store.editGroup(id, title: title == info.title ? nil : title, about: about == info.about ? nil : about)
        }
    }
    /// One right of the ordinary members. The request carries them all: this one over those the server has by then, so that one it
    /// refused a moment ago does not go again with the next.
    func setMemberRight(_ right: Int, _ on: Bool) {
        guard let rights = info?.member_rights else { return }
        guard (rights & right == right) != on else { return }
        change({ $0.member_rights = on ? $0.member_rights | right : $0.member_rights & ~right }) { [store, id] in
            try await store.editGroup(id, memberRights: $0.member_rights)
        }
    }
    func setHistory(_ visible: Bool) {
        guard let info, visible != info.history_visible else { return }
        change({ $0.history_visible = visible }) { [store, id] _ in try await store.editGroup(id, historyVisible: visible) }
    }
    /// The group's auto-delete timer, changed by those who may change its profile.
    var autoDeleteSupported: Bool { store.autoDeleteSupported }
    var autoDelete: Int { conversation?.auto_delete ?? 0 }
    func setAutoDelete(_ seconds: Int) {
        guard seconds != autoDelete else { return }
        alone { [store, id] in try await store.setAutoDelete(id, seconds: seconds) }
    }
    /// The group's slow mode, set by those who may change it.
    var slowModeSupported: Bool { store.slowModeSupported }
    var slowMode: Int { conversation?.slow_mode ?? 0 }
    func setSlowMode(_ seconds: Int) {
        guard seconds != slowMode else { return }
        alone { [store, id] in try await store.setSlowMode(id, seconds: seconds) }
    }
    /// A field of the chat's row: the store shows it at once and keeps its changes in order (`changeRow`).
    private func alone(_ work: @escaping () async throws -> Void) {
        notice = ""
        Task { do { try await work() } catch { notice = Self.message(error) } }
    }
    /// A picture framed on the framing screen (a square JPEG) becomes the group's photo.
    func setPhoto(_ jpeg: Data) {
        changePhoto(UIImage(data: jpeg)) { [store, id] in try await store.setGroupPhoto(id, jpeg: jpeg) }
    }
    func removePhoto() { changePhoto(nil) { [store, id] in try await store.removeGroupPhoto(id) } }
    /// The page shows the change at once; one that did not go through gives the group's own photo back.
    private func changePhoto(_ image: UIImage?, _ work: @escaping () async throws -> Void) {
        let before = photo
        photo = image
        perform(reload: false, holds: false) { [weak self] in
            do { try await work() } catch { if let self, self.photo === image { self.photo = before }; throw error }
            return nil
        }
    }
    /// The store says when it is sent, or why it is not.
    func report(_ reason: ReportReason) { reporting = store.error; store.report(.conversation(id), reason: reason) }
    /// What the store said before a report went: anything new is why it did not go.
    private var reporting: String?
    var reportsSupported: Bool { store.reportsSupported }
    func leave() { perform(reload: false) { [store, id, weak self] in try await store.leaveGroup(id); self?.missed = false; self?.onClose?(); return nil } }
    func delete() { perform(reload: false) { [store, id, weak self] in try await store.deleteGroup(id); self?.missed = false; self?.onClose?(); return nil } }
    func toggleMute() {
        guard store.connected else { notice = Strings.Store.waitConnection; return }
        store.setConversationPreference("mute", !muted)
    }

    func avatar(_ account: String?) -> UIImage? { GroupAvatars.image(session.avatars.url(for: account)) }
    static func message(_ error: Error) -> String { (error as? ChatError)?.message ?? Strings.Invite.failed }
}
