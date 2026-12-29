import Foundation

// «Поделиться в чат» → «Совместная работа», as the Mac's
// the chat's people get access to the file or folder itself, and the chat gets a
// link with no key, name or picture. Each Zeyt draws the card itself with its own key.

/// A link to a file or folder of a share: `https://zeyt.org/f/<share>/<node>`, a share's root is `0-0`.
struct FilesShareLink: Equatable, Hashable, Sendable {
    var share: String
    var node: String

    var url: String { "https://\(Brand.site)/f/\(share)/\(node)" }
    /// The File Provider identifier of what it points to.
    var item: String { "s\(share)/\(node)" }
    var isRoot: Bool { node == "0-0" }

    /// A message that is the link and nothing else (the Mac's FilesChatLink.parse).
    static func parse(_ text: String) -> FilesShareLink? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed), url.scheme == "https" || url.scheme == "http",
              Brand.isLinkHost(url.host) else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count == 3, parts[0] == "f", UUID(uuidString: parts[1]) != nil,
              parts[2].range(of: #"^d?[0-9a-f]+-[0-9a-f]+$"#, options: .regularExpression) != nil else { return nil }
        return FilesShareLink(share: parts[1].lowercased(), node: parts[2])
    }

    /// A chat's line for a message that is a link alone: «Файл: Проект» when this device knows what it is, «Файл в Zeyt»
    /// otherwise — never the bare address. Nil for any other text.
    static func previewLine(_ text: String, name: (FilesShareLink) -> String?) -> String? {
        guard let link = parse(text) else { return nil }
        return name(link).map { Strings.Files.linkPreviewNamed($0) } ?? Strings.Files.cardNoAccessTitle
    }

    /// For something of a share: its share and its node there; nil for what is not in one.
    static func of(item: String) -> FilesShareLink? {
        guard item.hasPrefix("s"), let slash = item.firstIndex(of: "/") else { return nil }
        let share = String(item[item.index(after: item.startIndex)..<slash])
        let node = String(item[item.index(after: slash)...])
        guard UUID(uuidString: share) != nil, !node.isEmpty else { return nil }
        return FilesShareLink(share: share.lowercased(), node: node)
    }
}

/// What the card in a chat's bubble says.
enum FilesChatCard: Equatable, Sendable {
    /// I have access: «Проект» / «Папка · 12 файлов · Правка»; `place` is where it is in «Файлы» when known.
    case open(name: String, line: String, folder: Bool, place: String?)
    /// An invitation I have not answered yet: opening the card takes it (Apple Collaborate).
    case invited(FilesInviteRow)
    /// No access: «Файл в Zeyt» / «Нет доступа · Вера» and «Запросить доступ».
    case none
}

/// One of a chat's people, as the chat knows them.
struct FilesChatPerson: Equatable, Hashable, Sendable {
    let account: String
    let name: String
}

/// «Дать доступ участникам чата» before it is pressed: who gets the key, who has access already, who is only invited
/// (an invitation is not access yet). The person sees whom the key goes to: the chat's server cannot add anyone unseen.
struct FilesGrantPlan: Equatable, Sendable {
    let without: [FilesChatPerson]
    let members: [FilesChatPerson]
    let invited: [FilesChatPerson]

    init(people: [FilesChatPerson], detail: FilesShareDetail?) {
        let joined = Set(detail?.members.map(\.account) ?? []), asked = Set(detail?.pending.map(\.invitee) ?? [])
        without = people.filter { !joined.contains($0.account) && !asked.contains($0.account) }
        members = people.filter { joined.contains($0.account) }
        invited = people.filter { asked.contains($0.account) && !joined.contains($0.account) }
    }

    /// Three names, then «и ещё N».
    static func list(_ people: [FilesChatPerson]) -> String {
        people.prefix(3).map(\.name).joined(separator: ", ") + (people.count > 3 ? " " + Strings.Files.andMore(people.count - 3) : "")
    }
}

/// What «Дать доступ» came to. Nothing goes into the chat unless everyone without access was invited.
enum FilesCollaboration: Equatable, Sendable {
    /// Everyone is in or invited: this link goes into the chat.
    case send(FilesShareLink)
    /// Someone's key in the directory changed: compare the security code first.
    case keyChanged(String)
    /// These were not invited; nothing was sent.
    case notInvited([String])
    /// A Zeyt document is being moved into it right now: nothing was sent, try again soon.
    case docMoving
    /// An invitation got no answer in time (FilesLate): it may be made; nothing was sent.
    case unanswered
    case failed
}

extension FilesShareStore {
    /// The name of what a link points to, when this device knows it (a chat list's line): an invitation's, or what the
    /// card would say with access.
    func knownName(_ link: FilesShareLink, files: FilesStore?) -> String? {
        switch card(link, files: files) {
        case .open(let name, _, _, _): return name.isEmpty ? nil : name
        case .invited(let invite): return invite.name
        case .none: return nil
        }
    }

    /// A share's role as the card and the grant window say it.
    static func roleTitle(_ role: String) -> String {
        switch role {
        case "owner": Strings.Files.roleOwner
        case "manage": Strings.Files.roleManage
        case "edit": Strings.Files.roleEdit
        default: Strings.Files.roleView
        }
    }

    /// The card for a link. Something inside a share is found in «Файлы» on its own (`locate`); its name shows once
    /// it is there, the share's name until then.
    func card(_ link: FilesShareLink, files: FilesStore?) -> FilesChatCard {
        if let invite = invites.first(where: { $0.share == link.share }) { return .invited(invite) }
        guard let row = row(link.share) else { return .none }
        let role = Self.roleTitle(details[link.share]?.role ?? row.role)
        let place = link.isRoot ? places[link.share] : cardPlaces[link.item]
        if !link.isRoot, place == nil { Task { await locate(link) } }
        if let place, let entry = files?.entry(place) {
            if entry.isFolder {
                let count = files?.entries.filter { !$0.isFolder && $0.id.hasPrefix(place + "/") }.count ?? 0
                return .open(name: entry.name, line: [Strings.Files.kindFolder, Strings.Files.fileCount(count), role].joined(separator: " · "),
                             folder: true, place: place)
            }
            let kind = entry.ext.isEmpty ? Strings.Files.kindFile : entry.ext.uppercased()
            let size = entry.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            return .open(name: entry.name,
                         line: [kind, size, role].compactMap { $0 }.joined(separator: " · "), folder: false, place: place)
        }
        if link.isRoot {
            let kind = row.isFolder ? Strings.Files.kindFolder : Strings.Files.kindFile
            return .open(name: title(row), line: [kind, role].joined(separator: " · "), folder: row.isFolder, place: place)
        }
        return .open(name: title(row), line: role, folder: row.isFolder, place: place)
    }

    /// Where something inside a share is in «Файлы», asked of the system once per link.
    func locate(_ link: FilesShareLink) async {
        guard cardPlaces[link.item] == nil, !cardAsked.contains(link.item) else { return }
        cardAsked.insert(link.item)
        guard let place = await backend.entry(ofItem: link.item) else { return }
        cardPlaces[link.item] = place
        onChange?()
    }

    /// A tap on the card: an invitation is taken first; then its place in «Файлы» to open, nil when there is none.
    func openCard(_ link: FilesShareLink, files: FilesStore?) async -> String? {
        if case .invited(let invite) = card(link, files: files) {
            guard await accept(invite) else { return nil }
            await reloadNow()
        }
        if link.isRoot { return places[link.share] }
        if cardPlaces[link.item] == nil { await locate(link) }
        return cardPlaces[link.item]
    }

    /// «Запросить доступ» on a card: the share's managers get a request with «Просмотр».
    func requestAccess(_ share: String) async -> Bool {
        guard !askedAccess.contains(share) else { return true }
        let done = await backend.requestAccess(share)
        if done { markAsked(share); onChange?() }
        return done
    }

    /// The link for a target, once it is a share: its root, or its node inside the share (`place`, what was chosen in
    /// «Файлы» when the target is the share it is in).
    func link(for target: FilesShareTarget, share: String, place: String? = nil) async -> FilesShareLink {
        if let entry = place ?? target.entry, places[share] != entry, let item = await backend.item(ofEntry: entry),
           let link = FilesShareLink.of(item: item), link.share == share {
            return link
        }
        return FilesShareLink(share: share, node: "0-0")
    }

    /// «Дать доступ участникам чата»: each one without access gets an invitation with their own copy of the key, from
    /// this chat (`source` «chat:<id>»); then the link goes into the chat — never the key. One who
    /// cannot manage the share sends the link only: the others ask for access on the card.
    func collaborate(_ target: FilesShareTarget, place: String? = nil, people: [FilesChatPerson], role: String, chat: String) async -> FilesCollaboration {
        var target = target
        let manages = target.share.map(canManage) ?? true
        if manages {
            if let share = target.share { await loadDetail(share) }
            let plan = FilesGrantPlan(people: people, detail: target.share.flatMap { details[$0] })
            var failed: [String] = []
            for person in plan.without {
                let (done, share) = await invite(target, account: person.account, role: role, source: "chat:" + chat)
                if let share { target.share = share }
                switch done {
                case .done: break
                case .keyChanged: return .keyChanged(person.name)
                case .docMoving: return .docMoving
                case .unanswered: return .unanswered
                // Has the access already: what «Совместная работа» wanted.
                case .refused("member"): break
                case .failed, .refused: failed.append(person.name)
                }
            }
            if !failed.isEmpty { return .notInvited(failed) }
        }
        guard let share = target.share else {
            // Nobody to invite and not a share yet: it becomes one, so the link has somewhere to point.
            guard let entry = target.entry else { return .failed }
            let shared = await backend.makeShared(entry)
            if shared.docMoving { return .docMoving }
            guard let made = shared.share else { return .failed }
            await reloadNow()
            return .send(await link(for: FilesShareTarget(share: made, entry: entry, name: target.name, isFolder: target.isFolder), share: made))
        }
        return .send(await link(for: target, share: share, place: place))
    }
}
