import FileProvider
import Foundation
import UIKit

/// Shared folders of the account (FilesShareStore): the shares and their people from the extension's service
/// (Files/Shared/FilesService.swift, as the Mac's FilesSharing asks it), the names, contacts and groups from the
/// chats, the people's keys from the protected chats' pins.
@MainActor final class FilesShareSystem: FilesShareBackend {
    private var chat: ChatStore? { ChatRuntime.shared.session.flatMap { $0.config.preview ? nil : $0.store } }

    var me: String? { AppKeys.shared.store?.filesIdentity?.account }

    func shares() async -> (rows: [FilesShareRow], invites: [FilesInviteRow])? {
        let data: Data? = await FilesConnection.shared.ask(nil, within: FilesConnection.reading) { proxy, done in proxy.shares(reply: done) }
        guard let found = data.flatMap({ try? JSONDecoder().decode(FilesShares.self, from: $0) }) else { return nil }
        return (found.shares.map { FilesShareRow(id: $0.id, name: $0.name, isFolder: $0.isFolder, owner: $0.owner, role: $0.role, mounted: $0.mounted) },
                found.invitations.map { FilesInviteRow(id: $0.id, share: $0.share, name: $0.name, inviter: $0.inviter, role: $0.role, sealed: $0.sealed) })
    }

    func detail(_ share: String) async -> FilesShareDetail? {
        let data: Data? = await FilesConnection.shared.ask(nil, within: FilesConnection.reading) { proxy, done in proxy.shareInfo(share, reply: done) }
        guard let info = data.flatMap({ try? JSONDecoder().decode(FilesShareInfo.self, from: $0) }) else { return nil }
        return FilesShareDetail(owner: info.owner, role: info.role,
                                members: info.members.map { .init(account: $0.account, role: $0.role, source: $0.source) },
                                pending: info.invitations.map { .init(id: $0.id, invitee: $0.invitee, role: $0.role, sealed: $0.sealed) })
    }

    func asks(_ share: String) async -> [FilesAccessAsk]? {
        let data: Data? = await FilesConnection.shared.ask(nil, within: FilesConnection.reading) { proxy, done in proxy.accessRequests(share, reply: done) }
        return data.flatMap { try? JSONDecoder().decode([FilesAccessRequest].self, from: $0) }?.map { FilesAccessAsk(account: $0.account, role: $0.role) }
    }

    func accept(_ invite: String) async -> Bool {
        let item: String? = await FilesConnection.shared.change(nil) { proxy, done in proxy.acceptInvitation(invite, reply: done) }
        FilesSync.nudge()
        return item != nil
    }
    func decline(_ invite: String) async -> Bool { await FilesConnection.shared.change(false) { proxy, done in proxy.declineInvitation(invite, reply: done) } }

    /// the folder stays where it is, its records move into the new share's volume.
    /// FilesDocAnswer.docMoving (6): a Zeyt document is being moved into the entry by another device right now.
    private static let docMoving = 6

    func makeShared(_ entry: String) async -> (share: String?, docMoving: Bool) {
        guard let item = await identifier(of: entry) else { return (nil, false) }
        let (mount, answer): (String?, Int) = await FilesConnection.shared.change((nil, FilesDocAnswer.failed)) { proxy, done in
            proxy.shareItem(item) { mount, answer in done((mount, answer)) }
        }
        guard let share = mount.flatMap(Self.share(ofItem:)) else { return (nil, answer == Self.docMoving) }
        return (share, false)
    }

    // Links for people without Zeyt: the extension's calls the Mac uses, its JSON `[FilesLink]`.

    func bin(_ share: String) async -> [FilesRemovalRow]? {
        let data: Data? = await FilesConnection.shared.ask(nil, within: FilesConnection.reading) { proxy, done in proxy.shareBin(share, reply: done) }
        guard let list = data.flatMap({ try? JSONDecoder().decode([FilesRemoval].self, from: $0) }) else { return nil }
        return list.map {
            FilesRemovalRow(seq: $0.seq, at: Date(timeIntervalSince1970: TimeInterval($0.at)), until: Date(timeIntervalSince1970: TimeInterval($0.until)),
                            name: $0.name, folder: $0.folder, count: $0.count, size: $0.size, account: $0.account)
        }
    }
    func bringBack(share: String, seq: UInt64) async -> Bool {
        let brought: Int = await FilesConnection.shared.change(-1) { proxy, done in proxy.shareRestore(share: share, seq: seq, reply: done) }
        return brought >= 0
    }
    func usage(_ share: String) async -> [FilesUsageRow]? {
        let data: Data? = await FilesConnection.shared.ask(nil, within: FilesConnection.reading) { proxy, done in proxy.shareUsage(share, reply: done) }
        return data.flatMap { try? JSONDecoder().decode([FilesUsage].self, from: $0) }?.map { FilesUsageRow(account: $0.account, bytes: Int64($0.bytes)) }
    }

    func links(_ share: String) async -> [FilesPublicLink]? {
        let data: Data? = await FilesConnection.shared.ask(nil, within: FilesConnection.reading) { proxy, done in proxy.links(share, reply: done) }
        return data.flatMap { try? JSONDecoder().decode([FilesPublicLink].self, from: $0) }
    }
    func createLink(share: String, password: String, expiresAt: Int64) async -> String? {
        await FilesConnection.shared.change(nil) { proxy, done in proxy.createLink(share: share, password: password, expiresAt: expiresAt, reply: done) }
    }
    func revokeLink(share: String, link: String) async -> Bool {
        await FilesConnection.shared.change(false) { proxy, done in proxy.revokeLink(share: share, link: link, reply: done) }
    }
    func reissueLink(share: String, link: String, password: String) async -> String? {
        await FilesConnection.shared.change(nil) { proxy, done in proxy.reissueLink(share: share, link: link, password: password, reply: done) }
    }

    func inviteWhy(share: String, account: String, role: String, source: String) async -> String? {
        await FilesConnection.shared.change("offline") { proxy, done in proxy.inviteWhy(share: share, account: account, role: role, source: source, reply: done) }
    }
    func setRole(share: String, account: String, role: String) async -> Bool {
        await FilesConnection.shared.change(false) { proxy, done in proxy.setRole(share: share, account: account, role: role, reply: done) }
    }
    func remove(share: String, account: String) async -> Bool {
        await FilesConnection.shared.change(false) { proxy, done in proxy.removeMember(share: share, account: account, reply: done) }
    }
    func leave(_ share: String) async -> Bool {
        let done = await FilesConnection.shared.change(false) { proxy, done in proxy.leaveShare(share, reply: done) }
        FilesSync.nudge()
        return done
    }
    func revoke(share: String, invitation: String) async -> Bool {
        await FilesConnection.shared.change(false) { proxy, done in proxy.revokeInvitation(share: share, invitation: invitation, reply: done) }
    }
    func dismiss(share: String, account: String) async -> Bool {
        await FilesConnection.shared.change(false) { proxy, done in proxy.dismissRequest(share: share, account: account, reply: done) }
    }

    /// The protected chats pin the person's key on first use; a pinned one goes to the extension, a changed one does not.
    func pin(_ accounts: [String]) async -> [String: FilesShareKey] {
        guard let sealed = chat?.sealedChats else { return [:] }
        var out: [String: FilesShareKey] = [:], hex: [String: String] = [:]
        for (account, key) in await sealed.filesKeys(of: accounts) {
            switch key {
            case .pinned(let data):
                let text = data.map { String(format: "%02x", $0) }.joined()
                hex[account] = text; out[account] = .pinned(text)
            case .changed: out[account] = .changed
            case .unknown: out[account] = .unknown
            }
        }
        if !hex.isEmpty { _ = await FilesConnection.shared.ask(false, within: FilesConnection.changing) { proxy, done in proxy.pinAccountKeys(hex, reply: done) } }
        return out
    }

    func name(_ account: String) async -> String? {
        guard let chat else { return nil }
        return try? await chat.person(user: nil, account: account).person.name
    }

    /// The chats' contacts and friends, by name or username.
    func people(_ query: String) async -> [FilesSharePerson] {
        guard let chat, let contacts = try? await chat.contacts() else { return [] }
        let term = query.trimmingCharacters(in: .whitespaces).lowercased().trimmingCharacters(in: ["@"])
        return contacts.compactMap { person in
            guard let account = person.mobile_account_id, account != me else { return nil }
            guard term.isEmpty || person.name.lowercased().contains(term) || (person.username?.lowercased().hasPrefix(term) ?? false) else { return nil }
            return FilesSharePerson(account: account, name: person.name, username: person.username)
        }
    }

    func share(ofEntry entry: String) async -> String? { await identifier(of: entry).flatMap(Self.share(ofItem:)) }
    /// nil when the system gave no identifier: not «own» (Windows said «только у вас» then, 728064c7a).
    func place(ofEntry entry: String) async -> FilesEntryPlace? {
        guard let item = await identifier(of: entry) else { return nil }
        return Self.share(ofItem: item).map(FilesEntryPlace.share) ?? .own
    }

    func entry(ofShare share: String) async -> String? {
        guard let manager = NSFileProviderManager(for: FilesShared.domain),
              let root = await FilesConnection.shared.root(),
              let url = try? await manager.getUserVisibleURL(for: NSFileProviderItemIdentifier("s\(share)/0-0")) else { return nil }
        let base = root.standardizedFileURL.path, path = url.standardizedFileURL.path
        guard path.hasPrefix(base + "/") else { return nil }
        return String(path.dropFirst(base.count + 1))
    }

    func group(_ id: String) async -> (name: String, members: Set<String>)? {
        guard let chat, let conversation = chat.conversations.first(where: { $0.id == id }), conversation.isGroup else { return nil }
        // A protected group: who its MLS roster has, not the server's list. An empty roster is this device
        // not in the group yet — unknown, not «everyone left»: nothing is offered this time.
        if let sealed = await chat.protectedGroupAccounts(id) { return sealed.isEmpty ? nil : (conversation.name, Set(sealed)) }
        var accounts: Set<String> = [], cursor: String?
        for _ in 0..<20 {
            guard let page = try? await chat.groupMembers(id, cursor: cursor) else { return nil }
            accounts.formUnion(page.members.compactMap(\.mobile_account_id))
            guard let next = page.next_cursor, next != cursor else { return (conversation.name, accounts) }
            cursor = next
        }
        return (conversation.name, accounts)
    }

    // MARK: The mark on copies

    /// The label the extension took last; until it takes one, it is offered again (its Drive may open later).
    private static var copyLabelGiven: String?

    /// «копия с iPhone»: conflicted copies and edits a share refused carry it (the bridge's
    /// `set_copy_label`). The extension has no catalog and does not know the app's language, so the app words it, as
    /// the Mac does (macos FilesSharing.giveCopyLabel). A character a file's name cannot hold becomes a space.
    static func giveCopyLabel() async {
        let name = UIDevice.current.name.map { "/:\\\n\r".contains($0) ? " " : $0 }
        let label = String(Strings.Files.copyLabel(String(name).trimmingCharacters(in: .whitespaces)).prefix(80))
        guard label != copyLabelGiven else { return }
        if await FilesConnection.shared.ask(false, within: FilesConnection.changing, { proxy, done in proxy.setCopyLabel(label, reply: done) }) { copyLabelGiven = label }
    }

    // MARK: The system's identifiers

    func requestAccess(_ share: String) async -> Bool {
        await FilesConnection.shared.change(false) { proxy, done in proxy.requestAccess(share: share, role: "view", reply: done) }
    }

    func item(ofEntry entry: String) async -> String? { await identifier(of: entry) }

    func entry(ofItem item: String) async -> String? {
        guard let manager = NSFileProviderManager(for: FilesShared.domain), let root = await FilesConnection.shared.root(),
              let url = try? await manager.getUserVisibleURL(for: NSFileProviderItemIdentifier(item)) else { return nil }
        let base = root.standardizedFileURL.path, path = url.standardizedFileURL.path
        return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : nil
    }

    private func identifier(of entry: String) async -> String? {
        guard let root = await FilesConnection.shared.root() else { return nil }
        let url = entry.isEmpty ? root : root.appendingPathComponent(entry)
        return try? await NSFileProviderManager.identifierForUserVisibleFile(at: url).0.rawValue
    }

    /// The share an identifier of the tree is in (`s<share>/…`); nil for a personal one.
    nonisolated static func share(ofItem item: String) -> String? {
        guard item.hasPrefix("s"), let slash = item.firstIndex(of: "/") else { return nil }
        return String(item[item.index(after: item.startIndex)..<slash])
    }
}
