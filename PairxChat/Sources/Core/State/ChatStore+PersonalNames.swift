import Foundation
import ZeytCrypto

extension Notification.Name {
    /// The personal names this device knows changed: screens that show them read them again.
    public static let pairxPersonalNamesChanged = Notification.Name("pairxPersonalNamesChanged")
}

/// Personal names and notes: sealed on this device as records of
/// kind `contact` with the account's own group, as drafts are, so that only my devices read them. The server keeps the
/// blocks and shows its own names; this store lays mine over them wherever a person is named — the chats' rows, the
/// messages' authors, forwards and quotes, the people found — and keeps the server's to put back.
extension ChatStore {
    /// The longest content of a record: the 4 KiB step of zeyt-content, less its length, with room to spare.
    static let personalContentMost = 4000

    // MARK: Records

    /// The records the server keeps (`GET /account/contacts`, `notes`): opened here, plain ones of an earlier build
    /// sealed and sent back. A record gone from the list is a name removed on another device.
    public func setSealedNotes(_ rows: [SealedNoteRow]) {
        guard rows != personalRows else { return }
        personalRows = rows
        let kept = Set(rows.map(\.id))
        var removed = false
        for id in notes.keys where !kept.contains(id) {
            notes[id] = nil; personalOpened[id] = nil; removed = true
        }
        if removed { personalChanged() }
        openPersonalNotes()
    }

    /// Opens what is not opened yet; waits for the engine of protected chats, which `useSealed` brings.
    func openPersonalNotes() {
        guard let chats = sealedChats else { return }
        let author = account
        for row in personalRows {
            // Only what my own devices sealed: a plain record is no part of `rows` (SealedNoteRow.swift).
            if let sealed = row.sealed {
                guard personalOpened[row.id] != sealed.entryID, !personalOpening.contains(sealed.entryID),
                      let group = Data(base64Encoded: sealed.groupID), let entry = Data(base64Encoded: sealed.entryID),
                      let bytes = Data(base64Encoded: sealed.block) else { continue }
                personalOpening.insert(sealed.entryID)
                let id = row.id, at = UInt64(max(0, row.updatedAt))
                Task { [weak self] in
                    let opened = try? await chats.open(.contact, conversation: 0, group: group, peer: nil, entry: entry, author: author,
                                                       recordedAt: at, block: bytes, at: .none)
                    let content = opened.flatMap { SealedContent.contact($0.content) }
                    await MainActor.run { self?.tookPersonalNote(id, entry: sealed.entryID, content) }
                }
            }
        }
    }

    private func tookPersonalNote(_ id: String, entry: String, _ content: (account: String, name: String?, note: String?, revision: UInt64)?) {
        personalOpening.remove(entry)
        // A record about someone else than the one the server filed it under is not taken: it would put a name I gave one
        // person over another. Nor an older revision than one seen, which the server could bring back.
        guard sealedChats != nil, personalRows.contains(where: { $0.id == id && $0.sealed?.entryID == entry }),
              let content, content.account == id, content.revision >= (personalRevisions[id] ?? 0) else { return }
        personalOpened[id] = entry
        tookPersonalNote(account: id, name: content.name, note: content.note, revision: content.revision)
    }

    /// A name sealed here and kept by the server, or opened: shown from now on.
    public func tookPersonalNote(account id: String, name: String?, note: String?, revision: UInt64) {
        guard revision >= (personalRevisions[id] ?? 0) else { return }
        personalRevisions[id] = revision
        let name = name.flatMap(ContactsLimits.normalizedCustomName), note = note.flatMap(ContactsLimits.normalizedNote)
        let next = name == nil && note == nil ? nil : PersonNote(id: id, customName: name, note: note, updatedAt: Double(revision) / 1000)
        guard notes[id] != next else { return }
        notes[id] = next
        personalChanged()
    }

    /// What `POST /account/notes` carries: the name and note sealed by the account's own group, or a removal. Checked
    /// here: the server cannot read them, so it cannot check them.
    public func sealPersonalNote(account target: String, name: String?, note: String?) async throws -> (body: [String: Any], revision: UInt64) {
        let name = name.flatMap(ContactsLimits.normalizedCustomName), note = note.flatMap(ContactsLimits.normalizedNote)
        guard ContactsLimits.validCustomName(name ?? ""), ContactsLimits.validNote(note ?? "") else {
            throw ChatError.server(code: 400, message: Strings.Contacts.tooLong, reason: "bad_note")
        }
        let revision = max(UInt64(max(0, Date().timeIntervalSince1970 * 1000)), (personalRevisions[target] ?? 0) + 1)
        if name == nil && note == nil { return (["account": target, "clear": true], revision) }
        guard let chats = sealedChats else {
            throw ChatError.server(code: 412, message: Strings.Contacts.namesNeedProtection, reason: "e2ee_required")
        }
        let content = try SealedContent.contact(account: target, name: name, note: note, revision: revision)
        guard content.count <= Self.personalContentMost else {
            throw ChatError.server(code: 400, message: Strings.Contacts.tooLong, reason: "bad_note")
        }
        let own = try await chats.ownGroupID()
        let entry = SealedChats.systemRandom(16)
        let sealed = try await chats.seal(.contact, conversation: 0, group: own, peer: nil, entry: entry, content: content)
        let body: [String: Any] = ["account": target, "sealed": ["block": sealed.block.base64EncodedString(),
                                                                  "entry_id": entry.base64EncodedString(), "group_id": own.base64EncodedString()]]
        return (body, revision)
    }

    /// The demonstration's names, which it keeps in the open: it has no protected chats.
    public func setNotes(_ value: [String: PersonNote]) {
        guard notes != value else { return }
        notes = value
        personalChanged()
    }

    func personalChanged() {
        overlayPersonalRows(); overlayPersonalMessages()
        keepPersonalNames()
        // The notification extension names authors so too (ChatPushNames, sealed with this phone's push key).
        if demo == nil { ChatPushNames.set(notes.compactMapValues { $0.customName }) }
        NotificationCenter.default.post(name: .pairxPersonalNamesChanged, object: self)
        notify()
    }

    // MARK: The device's archive

    private struct KeptNames: Codable { var notes: [String: PersonNote]; var revisions: [String: UInt64] }

    /// Kept in the archive of protected chats (encrypted on this device), so that the names show before the server answers.
    func keepPersonalNames() {
        guard let archive = sealedArchive, demo == nil else { return }
        let kept = KeptNames(notes: notes, revisions: personalRevisions)
        Task.detached { archive.setNote("personal-names", kept.notes.isEmpty ? nil : try? JSONEncoder().encode(kept)) }
    }

    func restorePersonalNames() {
        guard let archive = sealedArchive, demo == nil else { return }
        Task.detached { [weak self] in
            let kept = archive.note("personal-names").flatMap { try? JSONDecoder().decode(KeptNames.self, from: $0) }
            await MainActor.run {
                guard let self, self.sealedArchive != nil, let kept else { return }
                var any = false
                for (id, note) in kept.notes where self.notes[id] == nil && (kept.revisions[id] ?? 0) >= (self.personalRevisions[id] ?? 0) {
                    self.notes[id] = note; self.personalRevisions[id] = kept.revisions[id] ?? 0; any = true
                }
                if any { self.personalChanged() }
            }
        }
    }

    /// Signed out or locked: nothing of the names stays in memory.
    func forgetPersonalNames() {
        personalOpening = []; personalOpened = [:]; personalRevisions = [:]
        if !notes.isEmpty, demo == nil { notes = [:]; personalChanged() }
    }

    // MARK: Showing them

    /// The name I gave this account, if any.
    public func personalName(account: String?) -> String? {
        guard let account, let name = notes[account]?.customName, !name.isEmpty else { return nil }
        return name
    }

    /// The name I gave a chat user, when I know whose account they are.
    public func personalName(user: String?) -> String? {
        guard let user, !user.isEmpty else { return nil }
        let account = userAccounts[user] ?? conversations.first { !$0.isShared && !$0.is_saved && $0.peer_id == user }?.mobile_account_id
        return personalName(account: account)
    }

    /// A person as I call them: the server's name when I gave them none.
    public func personallyNamed(_ person: Person) -> Person {
        guard let name = personalName(account: person.mobile_account_id), name != person.name else { return person }
        var out = person
        if out.public_name == nil, !person.name.hasPrefix("@") { out.public_name = person.name }
        out.name = name
        return out
    }

    /// A group's people as I call them; for `@` the app inserts their own name (`public_name`), never mine.
    public func personallyNamed(_ page: GroupMembersPage) -> GroupMembersPage {
        guard !notes.isEmpty else { return page }
        var out = page
        for index in out.members.indices {
            let member = out.members[index]
            if let account = member.mobile_account_id { userAccounts[member.id] = account }
            guard member.id != selfID, let name = personalName(account: member.mobile_account_id), name != member.name else { continue }
            if out.members[index].public_name == nil, !member.name.hasPrefix("@") { out.members[index].public_name = member.name }
            out.members[index].name = name
        }
        return out
    }

    /// People the server found, as I call them, and before them those I named so who match: the server cannot find
    /// anyone by a name it never sees. Only people I have a chat with: a person is named here by their chat user.
    public func withPersonalMatches(_ found: [Person], term: String) -> [Person] {
        let named = found.map(personallyNamed)
        let text = term.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !notes.isEmpty else { return named }
        let have = Set(named.map(\.id))
        let mine = conversations.compactMap { row -> Person? in
            guard !row.isShared, !row.is_saved, !row.peer_id.isEmpty, !have.contains(row.peer_id), let account = row.mobile_account_id,
                  let name = personalName(account: account), name.localizedCaseInsensitiveContains(text) else { return nil }
            return Person(id: row.peer_id, name: name, mobile_account_id: account, username: row.username, public_name: row.public_name)
        }
        return mine + named
    }

    /// One field: the server's name under it is kept, so that a removed personal name gives it back.
    private func personalLay(_ key: String, _ current: String, _ account: String?) -> String {
        let original = personalKept[key].flatMap { $0.shown == current ? $0.original : nil } ?? current
        let shown = personalName(account: account) ?? original
        personalKept[key] = shown == original ? nil : (original, shown)
        return shown
    }

    private func personalOriginal(_ key: String, _ current: String) -> String {
        personalKept[key].flatMap { $0.shown == current ? $0.original : nil } ?? current
    }

    func overlayPersonalRows() {
        var changed = conversations
        var any = false
        for index in changed.indices {
            let row = changed[index]
            if !row.isShared, !row.is_saved, let account = row.mobile_account_id, !row.peer_id.isEmpty { userAccounts[row.peer_id] = account }
            guard !notes.isEmpty || !personalKept.isEmpty else { continue }
            if !row.isShared, !row.is_saved, let account = row.mobile_account_id {
                let name = personalLay("c:" + row.id, row.name, account)
                if name != row.name { changed[index].name = name; any = true }
            }
            if let sender = row.last_sender_id, sender != selfID, let last = row.last_sender_name {
                let name = personalLay("l:" + row.id, last, userAccounts[sender])
                if name != last { changed[index].last_sender_name = name; any = true }
            }
        }
        guard any else { return }
        personalOverlaying = true
        conversations = changed
        personalOverlaying = false
    }

    func overlayPersonalMessages() {
        var changed = messages
        var any = false
        for index in changed.indices {
            let message = changed[index]
            if let account = message.sender_account_id, !message.sender_id.isEmpty { userAccounts[message.sender_id] = account }
            guard !notes.isEmpty || !personalKept.isEmpty else { continue }
            if message.sender_id != selfID, let sender = message.sender_name, !sender.isEmpty {
                let name = personalLay("s:" + message.id, sender, message.sender_account_id ?? userAccounts[message.sender_id])
                if name != sender { changed[index].sender_name = name; any = true }
            }
            if let author = message.forward_sender_id, author != selfID, let forwarded = message.forward_sender_name {
                let name = personalLay("f:" + message.id, forwarded, userAccounts[author])
                if name != forwarded { changed[index].forward_sender_name = name; any = true }
            }
            if let quote = message.reply_preview, let author = quote.sender_id, author != selfID {
                let name = personalLay("r:" + message.id, quote.sender_name, userAccounts[author])
                if name != quote.sender_name { changed[index].reply_preview?.sender_name = name; any = true }
            }
        }
        // What was kept for messages no longer here goes, but for the rows': a chat opened again is laid over afresh.
        if personalKept.count > 4000 {
            let here = Set(changed.map(\.id))
            personalKept = personalKept.filter { key, _ in key.hasPrefix("c:") || key.hasPrefix("l:") || here.contains(String(key.dropFirst(2))) }
        }
        guard any else { return }
        personalOverlaying = true
        messages = changed
        personalOverlaying = false
    }

    /// A row as the server gave it, for the plain cache: what I call people stays out of it.
    func withoutPersonalNames(_ row: Conversation) -> Conversation {
        guard !personalKept.isEmpty else { return row }
        var out = row
        out.name = personalOriginal("c:" + row.id, row.name)
        if let last = row.last_sender_name { out.last_sender_name = personalOriginal("l:" + row.id, last) }
        return out
    }

    func withoutPersonalNames(_ message: Message) -> Message {
        guard !personalKept.isEmpty else { return message }
        var out = message
        if let sender = message.sender_name { out.sender_name = personalOriginal("s:" + message.id, sender) }
        if let forwarded = message.forward_sender_name { out.forward_sender_name = personalOriginal("f:" + message.id, forwarded) }
        if let quote = message.reply_preview { out.reply_preview?.sender_name = personalOriginal("r:" + message.id, quote.sender_name) }
        return out
    }
}
