import Foundation

/// Shared folders in the demonstration (the iPhone's plan, «Демо-данные»): «Проекты» of Anna where I edit, a file shared
/// alone that I only view, one invitation, one request, someone who left a chat and someone whose key changed. Nothing
/// leaves the phone.
@MainActor final class FilesShareDemo: FilesShareBackend {
    private static let anna = "demo-anna", boris = "demo-boris", vera = "demo-vera", gleb = "demo-gleb", oleg = "demo-oleg"
    private static let known = [anna: "Anna Smirnova", boris: "Boris Lee", vera: "Vera Kim", gleb: "Gleb Orlov", oleg: "Oleg Park",
                                 ethan: "Ethan", lucas: "Lucas"]
    /// People of the demonstration's group chat (DemoChatServer's 206): one has the access already, one only an
    /// invitation, so «Совместная работа» there shows both lines.
    private static let ethan = "demo-chat-104", lucas = "demo-chat-106"
    private static let chat = "demo-chat-weekend"
    /// Shares are known by UUIDs, as the storage gives them: a chat's link (`…/f/<share>/<node>`) takes nothing else.
    static let project = "0d5e3c1a-0000-4000-8000-000000000001", mine = "0d5e3c1a-0000-4000-8000-000000000002", report = "0d5e3c1a-0000-4000-8000-000000000003", trip = "0d5e3c1a-0000-4000-8000-000000000004", old = "0d5e3c1a-0000-4000-8000-000000000005"

    var me: String? { "demo-me" }
    private var rows: [FilesShareRow]
    private var invites: [FilesInviteRow]
    private var details: [String: FilesShareDetail]
    private var asked: [String: [FilesAccessAsk]]
    private var places: [String: String]

    init() {
        let me = "demo-me"
        rows = [
            FilesShareRow(id: Self.project, name: "Projects", isFolder: true, owner: Self.anna, role: "edit", mounted: true),
            FilesShareRow(id: Self.mine, name: "Documents", isFolder: true, owner: me, role: "owner", mounted: true),
            FilesShareRow(id: Self.report, name: "November Report" + ".pdf", isFolder: false, owner: Self.vera, role: "view", mounted: true),
        ]
        invites = [
            FilesInviteRow(id: "invite-trip", share: Self.trip, name: "Lake Baikal, July", inviter: Self.gleb, role: "edit", sealed: true),
            FilesInviteRow(id: "invite-old", share: Self.old, name: "Old Scans", inviter: Self.oleg, role: "view", sealed: false),
        ]
        details = [
            Self.project: FilesShareDetail(owner: Self.anna, role: "edit", members: [
                .init(account: Self.anna, role: "owner", source: nil), .init(account: me, role: "edit", source: nil),
                .init(account: Self.boris, role: "view", source: nil)], pending: []),
            Self.mine: FilesShareDetail(owner: me, role: "owner", members: [
                .init(account: me, role: "owner", source: nil), .init(account: Self.boris, role: "edit", source: Self.chat),
                .init(account: Self.vera, role: "view", source: nil), .init(account: Self.ethan, role: "view", source: nil)],
                pending: [.init(id: "pending-oleg", invitee: Self.oleg, role: "view", sealed: false),
                          .init(id: "pending-lucas", invitee: Self.lucas, role: "view", sealed: true)]),
            Self.report: FilesShareDetail(owner: Self.vera, role: "view", members: [
                .init(account: Self.vera, role: "owner", source: nil), .init(account: me, role: "view", source: nil)], pending: []),
        ]
        asked = [Self.mine: [FilesAccessAsk(account: Self.gleb, role: "view")]]
        // «Документы»' links: one live with a password, one Gleb made while he managed it (he no longer does), one expired.
        let now = Int64(Date().timeIntervalSince1970), day: Int64 = 86_400
        publicLinks = [Self.mine: [
            FilesPublicLink(id: "k7m2q9xa", url: Self.linkURL("k7m2q9xa"), password: true, expiresAt: now + 6 * day, expired: false,
                            downloads: 3, createdBy: me, createdAt: now - day),
            FilesPublicLink(id: "p4t8w1zc", url: Self.linkURL("p4t8w1zc"), password: false, expiresAt: nil, expired: false,
                            downloads: 12, createdBy: Self.gleb, createdAt: now - 20 * day, exposed: true),
            FilesPublicLink(id: "c3v6b0nd", url: Self.linkURL("c3v6b0nd"), password: false, expiresAt: now - 2 * day, expired: true,
                            downloads: 1, createdBy: me, createdAt: now - 9 * day),
        ]]
        places = [Self.project: "Projects", Self.mine: "Documents"]
    }

    private var publicLinks: [String: [FilesPublicLink]] = [:]
    /// The demonstration's addresses, as the Mac's demonstration makes them: the page's host is named at the release.
    private static func linkURL(_ id: String) -> String { "https://drive.zeyt.org/s/\(id)#demo-secret" }

    func links(_ share: String) async -> [FilesPublicLink]? { publicLinks[share] ?? [] }

    /// «Документы»' bin: what Gleb and Vera deleted.
    private lazy var removed: [String: [FilesRemovalRow]] = {
        let now = Date(), day: TimeInterval = 86_400
        return [Self.mine: [
            FilesRemovalRow(seq: 12, at: now.addingTimeInterval(-2 * day), until: now.addingTimeInterval(28 * day),
                            name: "Letter Draft.docx", folder: false, count: 1, size: 48_000, account: Self.gleb),
            FilesRemovalRow(seq: 9, at: now.addingTimeInterval(-9 * day), until: now.addingTimeInterval(21 * day),
                            name: "Old Scans", folder: true, count: 6, size: 9_400_000, account: Self.vera),
        ]]
    }()
    func bin(_ share: String) async -> [FilesRemovalRow]? { removed[share] ?? [] }
    func bringBack(share: String, seq: UInt64) async -> Bool {
        removed[share]?.removeAll { $0.seq == seq }
        return true
    }
    /// «Документы»' storage: mine, Gleb's, Vera's scans in the bin, and old contents without an author.
    func usage(_ share: String) async -> [FilesUsageRow]? {
        guard share == Self.mine else { return [] }
        return [FilesUsageRow(account: "demo-me", bytes: 214_000_000), FilesUsageRow(account: Self.vera, bytes: 61_500_000),
                FilesUsageRow(account: Self.gleb, bytes: 18_300_000), FilesUsageRow(account: nil, bytes: 2_400_000)]
    }
    func createLink(share: String, password: String, expiresAt: Int64) async -> String? {
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        let link = FilesPublicLink(id: id, url: Self.linkURL(id), password: !password.isEmpty, expiresAt: expiresAt == 0 ? nil : expiresAt,
                                   expired: false, downloads: 0, createdBy: me ?? "", createdAt: Int64(Date().timeIntervalSince1970))
        publicLinks[share, default: []].insert(link, at: 0)
        try? await Task.sleep(nanoseconds: 600_000_000)
        return link.url
    }
    func revokeLink(share: String, link: String) async -> Bool { publicLinks[share]?.removeAll { $0.id == link }; return true }
    func reissueLink(share: String, link: String, password: String) async -> String? {
        guard let index = publicLinks[share]?.firstIndex(where: { $0.id == link }), let old = publicLinks[share]?[index] else { return nil }
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        publicLinks[share]?[index] = FilesPublicLink(id: id, url: Self.linkURL(id), password: !password.isEmpty, expiresAt: old.expiresAt,
                                                     expired: false, downloads: 0, createdBy: me ?? "", createdAt: Int64(Date().timeIntervalSince1970))
        try? await Task.sleep(nanoseconds: 600_000_000)
        return publicLinks[share]?[index].url
    }

    func shares() async -> (rows: [FilesShareRow], invites: [FilesInviteRow])? {
        guard namesNeedPins else { return (rows, invites) }
        // As the extension: a sealed invitation's name opens only with its inviter's key pinned.
        return (rows, invites.map { invite in
            guard invite.sealed, !pinned.contains(invite.inviter) else { return invite }
            return FilesInviteRow(id: invite.id, share: invite.share, name: nil, inviter: invite.inviter, role: invite.role, sealed: invite.sealed)
        })
    }
    /// Checks: the extension's keys, empty as after it was started again, so names wait for a pin.
    var namesNeedPins = false
    private var pinned: Set<String> = []
    func detail(_ share: String) async -> FilesShareDetail? { details[share] }
    func asks(_ share: String) async -> [FilesAccessAsk]? { asked[share] ?? [] }

    func accept(_ invite: String) async -> Bool {
        guard let found = invites.first(where: { $0.id == invite }), found.sealed else { return false }
        invites.removeAll { $0.id == invite }
        rows.append(FilesShareRow(id: found.share, name: found.name, isFolder: true, owner: found.inviter, role: found.role, mounted: true))
        details[found.share] = FilesShareDetail(owner: found.inviter, role: found.role, members: [
            .init(account: found.inviter, role: "owner", source: nil), .init(account: me ?? "", role: found.role, source: nil)], pending: [])
        return true
    }
    func decline(_ invite: String) async -> Bool { invites.removeAll { $0.id == invite }; return true }

    /// Entries a Zeyt document is being moved into right now: the extension refuses them for a moment (FilesDocAnswer 6).
    var moving: Set<String> = []

    func makeShared(_ entry: String) async -> (share: String?, docMoving: Bool) {
        if moving.contains(entry) { return (nil, true) }
        let id = UUID().uuidString.lowercased()
        rows.append(FilesShareRow(id: id, name: (entry as NSString).lastPathComponent, isFolder: true, owner: me ?? "", role: "owner", mounted: true))
        details[id] = FilesShareDetail(owner: me ?? "", role: "owner", members: [.init(account: me ?? "", role: "owner", source: nil)], pending: [])
        places[id] = entry
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        return (id, false)
    }

    /// Tests only: every change gets no answer in time, as the extension's after 60 s (FilesLate).
    var unanswered = false
    private func late() -> Bool { if unanswered { FilesLate.watching?.mark() }; return unanswered }
    func inviteWhy(share: String, account: String, role: String, source: String) async -> String? {
        if late() { return "offline" }
        guard let detail = details[share] else { return "share_deleted" }
        if detail.members.contains(where: { $0.account == account }) { return "member" }
        details[share]?.pending.append(.init(id: UUID().uuidString, invitee: account, role: role, sealed: true))
        return nil
    }
    func setRole(share: String, account: String, role: String) async -> Bool {
        if late() { return false }
        guard let index = details[share]?.members.firstIndex(where: { $0.account == account }) else {
            if let pending = details[share]?.pending.firstIndex(where: { $0.invitee == account }) { details[share]?.pending[pending].role = role; return true }
            return false
        }
        details[share]?.members[index].role = role
        return true
    }
    func remove(share: String, account: String) async -> Bool { details[share]?.members.removeAll { $0.account == account }; return true }
    func leave(_ share: String) async -> Bool { rows.removeAll { $0.id == share }; details[share] = nil; return true }
    func revoke(share: String, invitation: String) async -> Bool { details[share]?.pending.removeAll { $0.id == invitation }; return true }
    func dismiss(share: String, account: String) async -> Bool { asked[share]?.removeAll { $0.account == account }; return true }

    /// Oleg's key changed: the screens show it in «Требует внимания».
    func pin(_ accounts: [String]) async -> [String: FilesShareKey] {
        pinned.formUnion(accounts.filter { $0 != Self.oleg })
        return Dictionary(uniqueKeysWithValues: accounts.map { ($0, $0 == Self.oleg ? FilesShareKey.changed : .pinned("00")) })
    }
    func name(_ account: String) async -> String? { Self.known[account] }
    func people(_ query: String) async -> [FilesSharePerson] {
        let term = query.trimmingCharacters(in: .whitespaces).lowercased()
        return Self.known.map { FilesSharePerson(account: $0.key, name: $0.value, username: $0.value.split(separator: " ").first.map { $0.lowercased() }) }
            .filter { term.isEmpty || $0.name.lowercased().contains(term) }
            .sorted { $0.name < $1.name }
    }
    func share(ofEntry entry: String) async -> String? { places.first { entry == $0.value || entry.hasPrefix($0.value + "/") }?.key }
    func place(ofEntry entry: String) async -> FilesEntryPlace? { await share(ofEntry: entry).map(FilesEntryPlace.share) ?? .own }
    func entry(ofShare share: String) async -> String? { places[share] }
    /// Boris got «Документы» from the weekend chat and is no longer in it.
    func group(_ chat: String) async -> (name: String, members: Set<String>)? {
        chat == Self.chat ? ("Weekend Crew", [Self.vera, me ?? ""]) : nil
    }
    func requestAccess(_ share: String) async -> Bool { true }
    /// A share's place is its root; what is inside one is a made-up node of it.
    func item(ofEntry entry: String) async -> String? {
        guard let (share, place) = places.first(where: { entry == $0.value || entry.hasPrefix($0.value + "/") }) else { return nil }
        return entry == place ? "s\(share)/0-0" : "s\(share)/\(Self.node(entry))"
    }
    func entry(ofItem item: String) async -> String? {
        guard let link = FilesShareLink.of(item: item), let place = places[link.share] else { return nil }
        if link.isRoot { return place }
        return Self.nodes[link.node]
    }
    /// The demonstration's nodes inside shares, by the entries they were made for.
    private static var nodes: [String: String] = [:]
    private static func node(_ entry: String) -> String {
        if let known = nodes.first(where: { $0.value == entry })?.key { return known }
        let node = "\(nodes.count + 1)-\(abs(entry.hashValue) % 1000 + 1)"
        nodes[node] = entry
        return node
    }
}
