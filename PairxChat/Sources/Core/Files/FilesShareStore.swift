import Foundation

/// Shared folders on the phone (as the Mac's FilesSharing): the person's shares and
/// invitations, each share's people, the requests a manager should see, the people whose key changed and who left a
/// chat the access came from. It decides nothing itself: the engine does, through the extension. Every action applies
/// at once, as in Google Drive; a failed update keeps what is shown.
@MainActor final class FilesShareStore {
    var onChange: (() -> Void)?
    let preview: Bool
    let backend: FilesShareBackend

    private(set) var rows: [FilesShareRow] = []
    private(set) var invites: [FilesInviteRow] = []
    private(set) var details: [String: FilesShareDetail] = [:]
    private(set) var asks: [String: [FilesAccessAsk]] = [:]
    /// Each share's links for people without Zeyt, read for its managers only.
    private(set) var publicLinks: [String: [FilesPublicLink]] = [:]
    /// Where each mounted share is in «Файлы».
    private(set) var places: [String: String] = [:]
    /// People whose account key in the directory is not the pinned one: nothing new is sealed for them.
    private(set) var keyChanged: Set<String> = []
    private(set) var departures: [FilesShareDeparture] = []
    /// True until the first list has come; `failed` when it could not be read (a list shown before stays).
    private(set) var loading = true
    private(set) var failed = false
    /// A personal entry being made shared: «Готовим папку…».
    private(set) var preparing: String?
    /// People's names as the chats know them, by account. A name that arrives or changes is announced to every reader
    /// (`namesChanged`): «Файлы» redraw through `onChange`, Docs re-read their authors and co-authors.
    private(set) var names: [String: String] = [:] {
        didSet { if names != oldValue { NotificationCenter.default.post(name: Self.namesChanged, object: self) } }
    }
    /// Posted on the main thread by the store whose `names` changed (the notification's object).
    static let namesChanged = Notification.Name("FilesShareStore.namesChanged")

    private var reading = false
    private var detailAt: [String: Date] = [:]
    private var pinnedAt: Date?
    private var pinnedFor: Set<String> = []
    private var departuresAt: Date?
    private var asked: Set<String> = []
    /// Cards in chats (FilesCollaborate): where something inside a share is in «Файлы», each asked once; the shares
    /// whose access this person asked for in this run («Запрос отправлен»).
    var cardPlaces: [String: String] = [:]
    var cardAsked: Set<String> = []
    private(set) var askedAccess: Set<String> = []
    func markAsked(_ share: String) { askedAccess.insert(share) }

    /// What the last action came to when the screen has nothing of its own to say it with: a capsule over «Файлы»
    /// (FilesBanner), as the store of the files does.
    enum Notice: Equatable { case failed, unanswered }
    private(set) var notice: Notice?
    func clearNotice() { guard notice != nil else { return }; notice = nil; onChange?() }
    /// One action, watched for a change that got no answer in time (FilesLate): then «Ответ не пришёл…» instead of
    /// a failure, and the caller reads the state again; a plain failure is said only when `report`.
    private func acting<T>(report: Bool = true, failed: (T) -> Bool, _ work: () async -> T) async -> T {
        let (value, late) = await FilesLate.watch { await work() }
        if late { notice = .unanswered; onChange?() } else if report, failed(value) { notice = .failed; onChange?() }
        return value
    }
    private func acting(report: Bool = true, _ work: () async -> Bool) async -> Bool {
        await acting(report: report, failed: { !$0 }, work)
    }

    init(preview: Bool, backend: FilesShareBackend) {
        self.preview = preview; self.backend = backend
    }

    // MARK: What the screens read

    var me: String? { backend.me }
    var folders: [FilesShareRow] { rows.filter(\.isFolder).sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending } }
    var files: [FilesShareRow] { rows.filter { !$0.isFolder }.sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending } }
    /// The number beside «Общие»: invitations to answer and requests to look at.
    var waiting: Int { invites.count + asks.values.reduce(0) { $0 + $1.count } }
    var isEmpty: Bool { rows.isEmpty && invites.isEmpty }

    func row(_ share: String) -> FilesShareRow? { rows.first { $0.id == share } }
    func title(_ row: FilesShareRow) -> String { row.name ?? "" }
    func role(_ share: String) -> String { details[share]?.role ?? row(share)?.role ?? "view" }
    func canManage(_ share: String) -> Bool { ["manage", "owner"].contains(role(share)) }
    /// The first link for people without Zeyt in a text — `…/s/<id>#<secret>` — and the share it is
    /// of, when it is one this iPhone knows (a manager's): the warning before it goes to a chat offers «Совместная работа»
    /// for that folder.
    func secretLink(in text: String) -> (url: String, share: String?)? {
        guard let range = text.range(of: #"https?://[^\s/]+/s/[A-Za-z0-9_-]+#[^\s]+"#, options: .regularExpression) else { return nil }
        let url = String(text[range])
        // By the link's id, not the whole address: the page's host may change, old messages stay.
        let id = Self.linkID(url)
        let share = publicLinks.first { $0.value.contains { Self.linkID($0.url) == id } }?.key
        return (url, share)
    }
    /// `secretLink(in:)` that first reads the links of the shares I manage when the address is not among those read:
    /// «Совместная работа…» in the warning should not depend on whether «Доступ» was opened before. Only a manager's
    /// share comes back — the others cannot give access (the Mac's rule).
    func findSecretLink(in text: String) async -> (url: String, share: String?)? {
        guard let found = secretLink(in: text) else { return nil }
        if let share = found.share { return canManage(share) ? found : (found.url, nil) }
        if rows.isEmpty { await reloadNow() }
        for row in rows where canManage(row.id) && publicLinks[row.id] == nil { await loadLinks(row.id) }
        guard let again = secretLink(in: text) else { return found }
        return (again.url, again.share.flatMap { canManage($0) ? $0 : nil })
    }
    static func linkID(_ url: String) -> String? {
        guard let path = URLComponents(string: url)?.path, path.hasPrefix("/s/") else { return nil }
        return String(path.dropFirst(3))
    }

    /// «Правка» and above change what is inside: bring back from its bin, put a version back, choose of «Две версии».
    func canEdit(_ share: String) -> Bool { role(share) != "view" }

    /// The shared folder's bin (the design notes in a share): what its members deleted, and who.
    func bin(_ share: String) async -> [FilesRemovalRow]? { await backend.bin(share) }
    /// The bin's page says nothing of its own: a failure, or no answer in time, is said in the capsule.
    func bringBack(_ share: String, _ removal: FilesRemovalRow) async -> Bool {
        await acting { await backend.bringBack(share: share, seq: removal.seq) }
    }
    func isOwner(_ share: String) -> Bool { role(share) == "owner" }
    /// «Место» of a share, its owner's alone (the Mac's details): nil for anyone else and when it did not answer.
    func usage(_ share: String) async -> [FilesUsageRow]? {
        guard isOwner(share) else { return nil }
        return await backend.usage(share)?.sorted { $0.bytes > $1.bytes }
    }
    /// The sum of «Место»: in the heading, nobody adds the rows up in their head.
    static func usageTotal(_ usage: [FilesUsageRow]) -> Int64 { usage.reduce(0) { $0 + $1.bytes } }
    /// The people with access, the owner first, then by name.
    func members(_ share: String) -> [FilesShareDetail.Member] {
        (details[share]?.members ?? []).sorted { a, b in
            if (a.role == "owner") != (b.role == "owner") { return a.role == "owner" }
            return (names[a.account] ?? a.account).localizedStandardCompare(names[b.account] ?? b.account) == .orderedAscending
        }
    }
    /// How many people have access, me included.
    func count(_ share: String) -> Int { details[share]?.members.count ?? 0 }
    /// The share whose folder holds an entry of «Файлы» (its place or inside it).
    func share(containing entry: String) -> String? {
        places.first { entry == $0.value || entry.hasPrefix($0.value + "/") }?.key
    }
    func departures(of share: String) -> [FilesShareDeparture] { departures.filter { $0.share == share } }
    /// A person's name as the chats know it; nil until known.
    func name(_ account: String) -> String? {
        if let known = names[account] { return known }
        if !asked.contains(account) {
            asked.insert(account)
            Task { if let found = await backend.name(account) { names[account] = found; onChange?() } }
        }
        return nil
    }

    // MARK: Reading

    /// With every refresh of «Файлы»: the list each time, each share's people every half a minute, the keys and the
    /// chats' members more rarely.
    /// When unnamed invitations last had their inviters pinned again (refresh).
    private var namesTriedAt: Date?

    func refresh() {
        guard !reading else { return }
        reading = true
        Task {
            defer { reading = false; loading = false; onChange?() }
            guard let found = await backend.shares() else { failed = true; return }
            failed = false
            rows = found.rows; invites = found.invites
            for row in rows where detailAt[row.id].map({ Date().timeIntervalSince($0) > 30 }) ?? true {
                await loadDetail(row.id)
            }
            for row in rows where row.mounted && places[row.id] == nil {
                if let entry = await backend.entry(ofShare: row.id) { places[row.id] = entry }
            }
            let people = Set(details.values.flatMap { [$0.owner] + $0.members.map(\.account) + $0.pending.map(\.invitee) }
                + invites.map(\.inviter) + rows.map(\.owner))
            // An invitation's folder name opens only with the inviter's key pinned in the extension: read
            // before the pin, or by an extension the system started again (iOS stops idle ones, and the keys live in its
            // memory), it comes without a name. Pinned again then, and the list read once more — at most every 30 s.
            let unnamed = invites.contains { $0.sealed && $0.name == nil }
            let retry = unnamed && (namesTriedAt.map { Date().timeIntervalSince($0) > 30 } ?? true)
            if retry || people != pinnedFor || (pinnedAt.map { Date().timeIntervalSince($0) > 300 } ?? true) { _ = await pin(Array(people)) }
            if retry {
                namesTriedAt = Date()
                if let again = await backend.shares() { rows = again.rows; invites = again.invites }
            }
            if departuresAt.map({ Date().timeIntervalSince($0) > 120 }) ?? true { await checkDepartures() }
            for account in people { _ = name(account) }
        }
    }

    func loadDetail(_ share: String) async {
        if let detail = await backend.detail(share) { details[share] = detail; detailAt[share] = Date() }
        if canManage(share), let list = await backend.asks(share) { asks[share] = list }
    }

    // MARK: Links for people without Zeyt

    /// Only managers read the links' addresses: nobody else asks for them.
    func loadLinks(_ share: String) async {
        guard canManage(share), let list = await backend.links(share) else { return }
        if publicLinks[share] != list { publicLinks[share] = list; onChange?() }
    }

    /// «Получить ссылку», by a manager: the writers' keys are pinned first — the link's copy carries them for the page to
    /// check who wrote what. `days` nil: no term. The new link, or nil.
    func createLink(_ share: String, password: String, days: Int?) async -> FilesPublicLink? {
        guard canManage(share) else { return nil }
        let expires = days.map { Int64(Date().addingTimeInterval(TimeInterval($0) * 86_400).timeIntervalSince1970) } ?? 0
        await pin(details[share]?.members.map(\.account) ?? [])
        // The sheet says a failure itself; no answer in time is said here.
        let url = await acting(report: false, failed: { $0 == nil }) { await backend.createLink(share: share, password: password, expiresAt: expires) }
        await loadLinks(share)
        guard let url else { return nil }
        return publicLinks[share]?.first { $0.url == url } ?? FilesPublicLink(id: "", url: url, password: !password.isEmpty,
            expiresAt: expires == 0 ? nil : expires, expired: false, downloads: 0, createdBy: me ?? "", createdAt: Int64(Date().timeIntervalSince1970))
    }

    /// «Перевыпустить» a link a former manager could read: the old address stops, a new one keeps the term; the password
    /// is set anew (empty: none). The new link, or nil.
    func reissueLink(_ share: String, _ link: FilesPublicLink, password: String) async -> FilesPublicLink? {
        let url = await acting(report: false, failed: { $0 == nil }) { await backend.reissueLink(share: share, link: link.id, password: password) }
        await loadLinks(share)
        guard let url else { return nil }
        return publicLinks[share]?.first { $0.url == url }
    }

    /// «Отозвать ссылку» (a live one) or «Удалить ссылку» (an expired one): it stops opening at once.
    func revokeLink(_ share: String, _ link: FilesPublicLink) async -> Bool {
        let done = await acting(report: false) { await backend.revokeLink(share: share, link: link.id) }
        if done { publicLinks[share]?.removeAll { $0.id == link.id }; onChange?() }
        await loadLinks(share)
        return done
    }

    /// Who knows an exposed address and no longer manages: those who made such links and manage no more surely do. Empty:
    /// «бывший управляющий».
    func exposedBy(_ share: String) -> [String] {
        let managers = Set((details[share]?.members ?? []).filter { ["manage", "owner"].contains($0.role) }.map(\.account))
        var gone: [String] = []
        for link in publicLinks[share] ?? [] where link.isExposed && !managers.contains(link.createdBy) && !gone.contains(link.createdBy) {
            gone.append(link.createdBy)
        }
        return gone
    }

    // MARK: Account keys

    /// The people's keys go to the extension; a person whose key changed is left out and shown in «Требует внимания».
    /// True when each of `required` has a pinned, unchanged key or none at all.
    @discardableResult private func pin(_ accounts: [String], required: [String] = []) async -> Bool {
        // Each once: one invited who is a member already (the list here older than the server's) would come twice.
        var seen = Set<String>()
        let found = await backend.pin(accounts.filter { $0 != me && seen.insert($0).inserted })
        for (account, key) in found {
            switch key {
            case .changed: keyChanged.insert(account)
            case .pinned: keyChanged.remove(account)
            case .unknown: break
            }
        }
        pinnedFor = Set(accounts); pinnedAt = Date()
        return required.allSatisfy { !keyChanged.contains($0) }
    }

    // MARK: Actions

    func accept(_ invite: FilesInviteRow) async -> Bool {
        await pin([invite.inviter])
        let done = await acting { await backend.accept(invite.id) }
        await reload()
        return done
    }

    func decline(_ invite: FilesInviteRow) async -> Bool {
        let done = await acting { await backend.decline(invite.id) }
        if done { invites.removeAll { $0.id == invite.id }; onChange?() }
        else if notice == .unanswered { await reload() }
        return done
    }

    /// The first invitation makes a personal entry shared; `source` is the chat the access comes from.
    func invite(_ target: FilesShareTarget, account: String, role: String, source: String = "") async -> (FilesShareOutcome, share: String?) {
        var share = target.share
        if share == nil, let entry = target.entry {
            preparing = target.id; onChange?()
            let (made, late) = await FilesLate.watch { await backend.makeShared(entry) }
            preparing = nil
            // The screen says it (its own line): the folder may be shared already — the list is read again.
            if late { await reload(); return (.unanswered, nil) }
            if made.docMoving { onChange?(); return (.docMoving, nil) }
            share = made.share
            if share != nil { await reload() }
        }
        guard let share else { onChange?(); return (.failed, nil) }
        let everyone = [account] + (details[share]?.members.map(\.account) ?? [])
        guard await pin(everyone, required: [account]) else { onChange?(); return (.keyChanged, share) }
        let (why, late) = await FilesLate.watch { await Self.retrying { await backend.inviteWhy(share: share, account: account, role: role, source: source) } }
        await loadDetail(share)
        onChange?()
        return (late ? .unanswered : Self.outcome(why), share)
    }

    /// `stale_key` and `not_latest` are the client's to repeat, not the person's to read (drive-design): asked again,
    /// up to three times in all; still so, a plain failure.
    static func retrying(_ ask: () async -> String?) async -> String? {
        var why = await ask()
        for _ in 0..<2 where why == "stale_key" || why == "not_latest" { why = await ask() }
        return why
    }
    static func outcome(_ why: String?) -> FilesShareOutcome {
        switch why {
        case nil: .done
        case "stale_key", "not_latest", "failed": .failed
        case let code?: .refused(code)
        }
    }

    func setRole(_ share: String, _ account: String, _ role: String) async -> Bool {
        let done = await acting { await backend.setRole(share: share, account: account, role: role) }
        await loadDetail(share); onChange?()
        return done
    }

    /// «Закрыть доступ»: the server refuses them at once, the key moves on before the next write.
    func remove(_ share: String, _ account: String) async -> Bool {
        departures.removeAll { $0.share == share && $0.account == account }
        await pin(details[share]?.members.map(\.account) ?? [])
        let done = await acting { await backend.remove(share: share, account: account) }
        await loadDetail(share); onChange?()
        return done
    }

    func leave(_ share: String) async -> Bool {
        let done = await acting { await backend.leave(share) }
        if done { rows.removeAll { $0.id == share }; details[share] = nil; places[share] = nil }
        await reload()
        return done
    }

    func revoke(_ share: String, _ invitation: String) async -> Bool {
        let done = await acting { await backend.revoke(share: share, invitation: invitation) }
        await loadDetail(share); onChange?()
        return done
    }

    /// «Дать доступ» to a request: an invitation, taken at once.
    func grant(_ share: String, _ ask: FilesAccessAsk) async -> FilesShareOutcome {
        let row = self.row(share)
        let target = FilesShareTarget(share: share, entry: nil, name: row.map(title) ?? "", isFolder: row?.isFolder ?? true)
        let (done, _) = await invite(target, account: ask.account, role: ask.role)
        if done == .done { _ = await dismiss(share, ask) }
        return done
    }

    func dismiss(_ share: String, _ ask: FilesAccessAsk) async -> Bool {
        asks[share]?.removeAll { $0.account == ask.account }; onChange?()
        let done = await acting { await backend.dismiss(share: share, account: ask.account) }
        // Not dismissed, or not known: the requests as the extension has them, the card back if it is still there.
        if !done, canManage(share), let list = await backend.asks(share) { asks[share] = list; onChange?() }
        return done
    }

    /// «Оставить» on «… вышел из чата»: remembered for this pair, the card does not come back.
    func keep(_ departure: FilesShareDeparture) {
        UserDefaults.standard.set(true, forKey: "zeyt.files.kept.\(departure.share).\(departure.account)")
        departures.removeAll { $0 == departure }; onChange?()
    }

    func people(_ query: String) async -> [FilesSharePerson] {
        let found = await backend.people(query)
        for person in found { names[person.account] = person.name }
        return found
    }

    /// The share an entry is in, asked of the system when the places do not say it yet.
    func share(ofEntry entry: String) async -> String? {
        if let known = share(containing: entry) { return known }
        return await backend.share(ofEntry: entry)
    }

    /// Whose an entry is: a known share first, then the system; nil when it could not say.
    func place(ofEntry entry: String) async -> FilesEntryPlace? {
        if let known = share(containing: entry) { return .share(known) }
        return await backend.place(ofEntry: entry)
    }

    func reloadNow() async { await reload() }

    /// `drive_shares` from the chat: an invitation to answer now, or someone asking a folder this person manages.
    func heard(share: String, kind: String) async {
        await reload()
        if kind == "request", canManage(share), let list = await backend.asks(share) { asks[share] = list; onChange?() }
    }

    private func reload() async {
        if let found = await backend.shares() { rows = found.rows; invites = found.invites }
        for row in rows where row.mounted && places[row.id] == nil {
            if let entry = await backend.entry(ofShare: row.id) { places[row.id] = entry }
        }
        onChange?()
    }

    // MARK: Who left a chat

    /// A manager sees at once that someone who got the access from a group chat is no longer in it.
    private func checkDepartures() async {
        departuresAt = Date()
        var found: [FilesShareDeparture] = []
        var groups: [String: (name: String, members: Set<String>)?] = [:]
        for (share, detail) in details where ["manage", "owner"].contains(detail.role) {
            for member in detail.members where member.role != "owner" && member.account != me {
                guard let source = member.source, !source.isEmpty,
                      !UserDefaults.standard.bool(forKey: "zeyt.files.kept.\(share).\(member.account)") else { continue }
                if groups[source] == nil { groups[source] = await backend.group(source) }
                guard let group = groups[source] ?? nil, !group.members.contains(member.account) else { continue }
                found.append(FilesShareDeparture(share: share, account: member.account, chat: source, chatName: group.name))
            }
        }
        departures = found
    }
}
