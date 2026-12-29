import Foundation
import ZeytCrypto

/// Why a person is not brought into a protected group chat: the app names them and says what would help.
public enum GroupRefusal: Sendable, Equatable {
    /// No account key: their app never set end-to-end encryption up.
    case noKey
    /// No confirmed device: they signed in and did not confirm it.
    case noDevice
    /// Their app is of before protected group chats, or has not been opened since it was updated.
    case outdated
    /// The server refused them: their settings, a block, a ban in the group.
    case notAllowed
    /// Not reached: the connection broke.
    case failed
    /// The server refused the commit for someone among them, and there was no time left to find out for whom.
    case undecided

    /// The directory's word (`POST keys/packages/ready`); nil: they are ready. A word of a later service is an update's
    /// to solve.
    init?(state: String) {
        switch state {
        case "ready": return nil
        case "no_key": self = .noKey
        case "no_device": self = .noDevice
        default: self = .outdated
        }
    }
}

/// Protected group chats in the engine: the group of a chat, the people it brings in,
/// their roles, leaving it and its sealed profile. Whoever is in the group is who reads it; only the devices of its
/// owners and admins change that, by commits every member and the server check.
extension SealedChats {
    /// A person of a group chat as the app knows them: their account and their role in the chat.
    public struct GroupPerson: Sendable, Equatable {
        public var account: String
        public var role: RoleValue
        public init(account: String, role: RoleValue) { self.account = account; self.role = role }
    }

    /// Who of these accounts cannot be in a protected group chat yet, and why: no account key, no device that holds keys
    /// or only ones of an earlier build, or — where the server keeps copies of keys — no address for them. Nobody's key packages are used up for it.
    public func notReady(_ accounts: [String]) async throws -> [String: GroupRefusal] {
        let others = accounts.filter { $0 != me.account }
        guard !others.isEmpty else { return [:] }
        var missing: [String: GroupRefusal]
        if let told = try await directory.notReady(others) {
            missing = told
        } else {
            // A directory of before that question: as the apps asked until then, by a package of each.
            let packages = try await directory.packages(of: others)
            missing = [:]
            for account in others {
                if try await directory.accountKey(account) == nil { missing[account] = .noKey }
                else if (packages[account] ?? []).isEmpty { missing[account] = .outdated }
            }
        }
        let waiting = others.filter { missing[$0] == nil }
        if keeps, !waiting.isEmpty {
            let addresses = try await addresses(of: waiting)
            // An app that can keep copies of keys puts its address up the first time it connects.
            for account in waiting where (addresses[account] ?? []).isEmpty { missing[account] = .outdated }
        }
        return missing
    }

    /// Turns the group chat protected (section 10): a new MLS group of exactly its people, with their roles in it, and
    /// its profile — name, description, photo — sealed. Returns the group that seals the chat: this device's, or
    /// another device's that was first. Only its owner's device does it; the server checks the same.
    /// `begins` is told the new group's id before anything of it is sent; given back as `left`, a repeat after a failure or a
    /// restart goes on with that group instead of making a second one.
    public func protectGroup(conversation: String, people: [GroupPerson], profile: Data, left: Data? = nil,
                             begins: (@MainActor @Sendable (Data) -> Void)? = nil) async throws -> Data {
        try await alone(Data(("chat " + conversation).utf8)) {
            guard !still else { throw SealedFailure.unavailable }
            if let id = begun[conversation], here(id) { return id }
            guard let chat = Int64(conversation) else { throw SealedFailure.notThisChat }
            guard (people.first { $0.account == me.account }?.role ?? .owner) == .owner else { throw SealedFailure.notThisChat }
            let others = people.filter { $0.account != me.account }
            var entries: [RosterEntryValue] = []
            for person in others {
                guard let theirs = try await directory.accountKey(person.account) else { throw SealedFailure.noKey }
                entries.append(RosterEntryValue(accountId: person.account, accountKeyVersion: theirs.version, accountKey: theirs.key, role: person.role))
            }
            var whole: Bool?
            if let left { whole = try await resumed(left, entries) }
            var packages: [String: [Data]] = [:]
            if whole != true {
                packages = try await directory.groupPackages(of: others.map(\.account) + [me.account])
                guard others.allSatisfy({ !(packages[$0.account] ?? []).isEmpty }) else { throw SealedFailure.noKey }
            }
            let id: Data
            if let left, whole != nil { id = left } else { id = random(32); await begins?(id) }
            let new = whole == nil, added = entries, given = packages
            return try await alone(id) {
                if new {
                    groups[id] = try mlsGroupCreateGroup(
                        device: device, groupId: id,
                        me: RosterEntryValue(accountId: me.account, accountKeyVersion: me.version, accountKey: me.key, role: .owner)).group
                    _ = try await deliver(id)
                }
                // Everyone at once, each with every device; the account's other devices come in by themselves when theirs
                // are not at hand.
                if !added.isEmpty && !given.isEmpty || !(given[me.account] ?? []).isEmpty {
                    adding[id] = added.map(\.accountId)
                    defer { adding[id] = nil }
                    try await change(id) { try Self.adding(added, given.values.flatMap { $0 }, to: $0) }
                }
                let entry = random(16)
                let sealed = try loaded(id).sealRecord(kind: .profile, conversationId: chat, entryId: entry, content: profile)
                let answer = try await link.start(conversation: conversation, group: id, profile: (sealed.block, entry))
                if answer.group != id { try? forget(id) }
                begun[conversation] = answer.group
                return answer.group
            }
        }
    }

    /// The group an earlier try to protect a chat left, whose last request may or may not have been taken: that request is
    /// sent again as it was. True: these people are all in it; false: only this account is; nil: it is not here or is of
    /// other people, and another takes its place.
    private func resumed(_ id: Data, _ entries: [RosterEntryValue]) async throws -> Bool? {
        try await alone(id) { () async throws -> Bool? in
            guard here(id), !stale(id) else { return nil }
            if try loaded(id).unsentKind() == .commit { adding[id] = entries.map(\.accountId) }
            defer { adding[id] = nil }
            // Refused, it is taken back, and made anew it may pass: the key packages in it may have been too old.
            do { try await settle(id) } catch SealedFailure.refused(_) {}
            guard here(id) else { return nil }
            let there = try loaded(id).roster().accounts
            let others = there.filter { $0.accountId != me.account }
            let same = others.count == entries.count && entries.allSatisfy { one in
                others.contains { $0.accountId == one.accountId && $0.accountKey == one.accountKey && $0.role == one.role }
            }
            guard there.contains(where: { $0.accountId == me.account && $0.accountKey == me.key }), same || others.isEmpty else {
                try? forget(id)
                return nil
            }
            // The server begins no chat with a group whose keys it lacks copies of.
            if same, keeps { _ = await follow(id) }
            return same
        }
    }

    /// Brings people into a protected group chat with their devices and a new version of its keys: they read what comes
    /// after, nothing before (section 5). The owner's or an admin's device; the server then puts them into the chat.
    /// One who cannot come in does not keep the others out: whom it did not bring in, and why. It throws only when
    /// nobody came in and the reason is no one's in particular. Whoever was taken out of the chat and still stands in the
    /// group's roster is dropped from it first (`dropGone`): one who stands there with the same key counts as in already.
    @discardableResult
    public func addPeople(group id: Data, accounts: [String]) async throws -> [String: GroupRefusal] {
        _ = try await joined(id)
        var refused: [String: GroupRefusal] = [:], entries: [RosterEntryValue] = []
        for account in accounts {
            guard let theirs = try await directory.accountKey(account) else { refused[account] = .noKey; continue }
            entries.append(RosterEntryValue(accountId: account, accountKeyVersion: theirs.version, accountKey: theirs.key, role: .member))
        }
        guard !entries.isEmpty else { return refused }
        let packages = try await directory.groupPackages(of: entries.map(\.accountId))
        entries.removeAll { entry in
            guard (packages[entry.accountId] ?? []).isEmpty else { return false }
            refused[entry.accountId] = .outdated
            return true
        }
        try await bring(entries, packages, into: id, &refused)
        return refused
    }

    /// Members of a group chat who lost every device and every way back and have a new account key since: none of their
    /// devices is in the group, and the directory names a newer key than the roster. An owner's or an admin's device
    /// brings them back with `addPeople`. Not the owner: their place is not given to a new
    /// key. Nobody is asked about twice within ten minutes: an account may stay without devices for good.
    public func returning(to id: Data) async -> [KeyChange] {
        guard !still, let mine = role(in: id), mine != .member, let group = try? loaded(id),
              let accounts = try? group.roster().accounts, let devices = try? group.devices() else { return [] }
        let present = Set(devices.map(\.accountId))
        var found: [KeyChange] = [], questions = 0
        for entry in accounts where entry.role != .owner && entry.accountId != me.account && !present.contains(entry.accountId) {
            let place = key(id) + " " + entry.accountId
            if let last = returnAsked[place], pace.now() - last < Self.returnAskedEvery { continue }
            guard questions < Self.returnQuestions else { break }
            questions += 1
            returnAsked[place] = pace.now()
            guard let theirs = try? await directory.accountKey(entry.accountId), theirs.version > entry.accountKeyVersion else { continue }
            found.append(KeyChange(account: entry.accountId, key: theirs.key, version: theirs.version))
        }
        return found
    }

    /// Whose place in a group chat's roster may be left over: members with no device in the group. Their devices went with
    /// another change than the one that drops them, or there were none when they were taken out of the chat; or they only
    /// signed out and are to stay. The chat's list of members tells which (`dropGone`). An owner's or an admin's device asks,
    /// a chat at most once in ten minutes unless `anyway`.
    public func deviceless(in id: Data, anyway: Bool = false) -> [String] {
        guard !still, let mine = role(in: id), mine != .member, let group = try? loaded(id),
              let accounts = try? group.roster().accounts, let devices = try? group.devices() else { return [] }
        let present = Set(devices.map(\.accountId))
        let found = accounts.filter { $0.role == .member && $0.accountId != me.account && !present.contains($0.accountId) }.map(\.accountId)
        guard !found.isEmpty else { return [] }
        let place = key(id) + " members"
        if !anyway, let last = returnAsked[place], pace.now() - last < Self.returnAskedEvery { return [] }
        returnAsked[place] = pace.now()
        return found
    }

    /// Takes whoever is no longer in the chat out of its group's roster: `gone`, accounts of
    /// the roster that the chat's list of members lacks. Until then nobody can bring them back. libzeyt drops only those
    /// with no device left. `back`: those the person here is bringing back now; of them an admin goes too, by this owner's
    /// or admin's own word, and comes back as a member. Returns who of `gone` is still in the roster.
    @discardableResult
    public func dropGone(group id: Data, _ gone: [String], back: [String] = []) async throws -> [String] {
        guard !gone.isEmpty else { return [] }
        _ = try await joined(id)
        return try await alone(id) {
            try await settle(id)
            try await readLog(id)
            // Their removal may still wait: it goes with the same commit.
            if try loaded(id).owesCommit() {
                try await change(id) { try $0.commitPendingDropping(gone: gone) }
            }
            try await dropLeft(id, gone)
            let admins = { (group: MlsGroup) throws -> [String] in
                let present = Set(try group.devices().map(\.accountId))
                return try group.roster().accounts.filter { $0.role == .admin && gone.contains($0.accountId) && back.contains($0.accountId) && !present.contains($0.accountId) }.map(\.accountId)
            }
            if let mine = role(in: id), mine != .member, try !admins(loaded(id)).isEmpty {
                try await change(id) { group in
                    let left = try admins(group)
                    guard !left.isEmpty else { throw SealedFailure.stale }
                    return try group.removePeople(accountIds: left)
                }
            }
            let there = Set(try loaded(id).roster().accounts.map(\.accountId))
            return gone.filter(there.contains)
        }
    }

    /// Drops those of `gone` who stand in the roster with no device left, if there are any. Whoever's commit comes first
    /// does it for all: the others make none. Holds the group's turn.
    func dropLeft(_ id: Data, _ gone: [String]) async throws {
        guard try !loaded(id).leftBehind(gone: gone).isEmpty else { return }
        do {
            try await change(id) { group in
                guard try !group.leftBehind(gone: gone).isEmpty else { throw SealedFailure.stale }
                return try group.commitPendingDropping(gone: gone)
            }
        } catch SealedFailure.stale where (try? loaded(id).leftBehind(gone: gone).isEmpty) == true {}
    }

    private static let returnAskedEvery: TimeInterval = 600
    private static let returnQuestions = 20

    /// One commit that brings these people in. Whoever another device brought in meanwhile is in already.
    private func bringTogether(_ people: [RosterEntryValue], _ packages: [String: [Data]], into id: Data) async throws {
        try await alone(id) {
            // An earlier change left without an answer may be of these very people: its copies of keys are theirs too.
            adding[id] = people.map(\.accountId)
            defer { adding[id] = nil }
            try await settle(id)
            let roster = try loaded(id).roster().accounts
            guard let role = roster.first(where: { $0.accountId == me.account })?.role, role != .member else { throw SealedFailure.refused("role") }
            let new = people.filter { entry in !roster.contains { $0.accountId == entry.accountId && $0.accountKey == entry.accountKey } }
            guard !new.isEmpty else { return }
            try await change(id) { try Self.adding(new, new.flatMap { packages[$0.accountId] ?? [] }, to: $0) }
        }
    }
    private static func adding(_ people: [RosterEntryValue], _ packages: [Data], to group: MlsGroup) throws -> OutgoingValue {
        do { return try group.addPeople(people: people, keyPackages: packages) } catch let error as GroupError {
            switch error {
            case .Malformed, .Refused, .Mismatch, .Invalid, .Protocol: throw Unfit()
            default: throw error
            }
        }
    }

    /// What one person's keys do to a commit: MLS refuses the whole of it, before the server sees anything.
    struct Unfit: Error {}
    /// The server says that it refused a commit, not for whom: those it would bring in are divided in two, and again,
    /// until only whoever cannot come in is left. That is this many commits at most, over this many seconds: a commit
    /// of a hundred people goes in some thirty requests, and the gateway closes a connection with more than 180 a minute.
    private static let bringsMost = 24
    private static let bringsFor: TimeInterval = 180

    /// People who go into one commit: `left`: the first half of some who could not go together; `failing`: the first
    /// half went in, so whoever was refused is among these; `cost`: how many requests the commit they were divided from
    /// took, theirs takes no more.
    private struct Part { var people: [RosterEntryValue], left = false, failing = false, cost = 0 }

    /// The group's turn is taken for each commit and not for the waiting between them: what others change comes in.
    private func bring(_ people: [RosterEntryValue], _ packages: [String: [Data]], into id: Data, _ refused: inout [String: GroupRefusal]) async throws {
        guard !people.isEmpty else { return }
        // Whom the copies of keys go to is asked once for all the tries.
        if keeps { addressesRead = try await addresses(of: try loaded(id).roster().accounts.map(\.accountId) + people.map(\.accountId)) }
        defer { addressesRead = [:] }
        var left = [Part(people: people)], tries = 0, brought = false, deadline: TimeInterval?
        while var part = left.popLast() {
            let why: GroupRefusal
            if part.failing, part.people.count > 1 {
                divide(part, into: &left)
                continue
            }
            var out = false
            if let deadline {
                let fits = await room(for: part.cost, until: deadline)
                out = !fits || tries >= Self.bringsMost
            }
            guard !out else {
                for entry in (left + [part]).flatMap(\.people) { refused[entry.accountId] = .undecided }
                return
            }
            let before = connection.total
            do {
                try await bringTogether(part.people, packages, into: id)
                brought = true
                if part.left, !left.isEmpty { left[left.count - 1].failing = true }
                continue
            } catch is Unfit {
                why = .outdated
            } catch SealedFailure.refused("refused") {
                part.cost = connection.total - before
                tries += 1
                if deadline == nil {
                    deadline = pace.now() + Self.bringsFor
                    // The group may have moved on without this device: a removal the server waits for goes with the next
                    // commit. Nothing new there: the refusal is for someone among these.
                    let read = state.cursors[key(id)]
                    try? await alone(id) { try await readLog(id) }
                    if state.cursors[key(id)] != read { left.append(part); continue }
                }
                why = .notAllowed
            } catch {
                // Those who are in are in: the rest are named, not lost with an error.
                guard brought else { throw error }
                for entry in (left + [part]).flatMap(\.people) { refused[entry.accountId] = .failed }
                return
            }
            if part.people.count == 1 { refused[part.people[0].accountId] = why } else { divide(part, into: &left) }
        }
    }

    /// The first half is tried first.
    private func divide(_ part: Part, into left: inout [Part]) {
        let half = part.people.count / 2
        left.append(Part(people: Array(part.people[half...]), cost: part.cost))
        left.append(Part(people: Array(part.people[..<half]), left: true, cost: part.cost))
    }

    /// Makes a person an owner, an admin or a member (section 3.3): the chat follows the group's roles. Handing
    /// ownership on makes this account an admin.
    public func setRole(group id: Data, account: String, role: RoleValue) async throws {
        _ = try await joined(id)
        try await alone(id) { try await change(id) { try $0.setRole(accountId: account, role: role) } }
    }

    /// Whether this account may make itself an admin of a group chat nobody manages (section 3.4).
    public func mayClaimAdmin(group id: Data) async -> Bool {
        guard here(id), let group = try? loaded(id) else { return false }
        return (try? group.mayClaimAdmin()) == true
    }

    public func claimAdmin(group id: Data) async throws {
        _ = try await joined(id)
        try await alone(id) { try await change(id) { try $0.claimAdmin() } }
    }

    /// The replacement of a group chat's owner who has no device left in it (section 3.4), as the signed roster has it.
    public func succession(in id: Data) -> GroupSuccession {
        guard here(id), let group = try? loaded(id), let roster = try? group.roster() else { return GroupSuccession() }
        guard let successor = roster.successor else { return GroupSuccession(mayBegin: (try? group.mayBeginSuccession()) == true) }
        let owner = roster.accounts.first { $0.role == .owner }?.accountId
        let role = roster.accounts.first { $0.accountId == me.account }?.role
        let present = (try? group.devices())?.contains { $0.accountId == owner } ?? true
        return GroupSuccession(successor: successor, mine: successor == me.account,
                               mayCancel: successor == me.account || role == .owner || role == .admin, ownerIsBack: present)
    }

    /// Begins it with this account as the one who takes over: everyone in the group sees it.
    public func beginSuccession(group id: Data) async throws {
        _ = try await joined(id)
        try await alone(id) { try await change(id) { try $0.beginSuccession() } }
    }

    public func cancelSuccession(group id: Data) async throws {
        _ = try await joined(id)
        try await alone(id) { try await change(id) { try $0.cancelSuccession() } }
    }

    /// This account becomes the owner. The server lets it once the wait is over.
    public func finishSuccession(group id: Data) async throws {
        _ = try await joined(id)
        try await alone(id) { try await change(id) { try $0.finishSuccession() } }
    }

    /// The owner is back: their device calls the replacement off by itself. True if there was one.
    public func keepOwnership(of id: Data) async -> Bool {
        guard !still, role(in: id) == .owner, succession(in: id).successor != nil else { return false }
        return (try? await cancelSuccession(group: id)) != nil
    }

    /// This account's role in the group, as its roster says.
    public func role(in id: Data) -> RoleValue? {
        guard here(id), let roster = try? loaded(id).roster() else { return nil }
        return roster.accounts.first { $0.accountId == me.account }?.role
    }

    /// Leaves a group chat: the proposals to remove this account's devices go to the server, and another member's next
    /// commit makes it a former. The last owner or admin names another first (libzeyt refuses).
    /// `forGood`: the account is being deleted — the only owner or admin leaves too, and once their account is out of the
    /// roster the member who joined first may become an admin (section 3.4).
    public func leaveGroup(_ id: Data, forGood: Bool = false) async throws {
        guard here(id) else { return }
        try await alone(id) {
            try await settle(id)
            let group = try loaded(id)
            for proposal in try (forGood ? group.leaveForGood() : group.leave()) { _ = try await link.send(group: id, message: proposal) }
        }
    }

    /// The group chat's profile sealed anew (record kind `profile`): after a change of its name or photo, and after
    /// someone joined, so they read it too. What `group_edit` carries.
    public func sealProfile(conversation: Int64, group id: Data, content: Data) async throws -> (block: Data, entry: Data) {
        let group = try await joined(id)
        let entry = random(16)
        do {
            return (try group.sealRecord(kind: .profile, conversationId: conversation, entryId: entry, content: content).block, entry)
        } catch GroupError.NotNow {
            _ = await alone(id) { await follow(id) }
            return (try loaded(id).sealRecord(kind: .profile, conversationId: conversation, entryId: entry, content: content).block, entry)
        }
    }

    /// Opens the group chat's profile; `author`: the account that sealed it.
    public func openProfile(conversation: Int64, group id: Data, entry: Data, author: String, block: Data) async throws -> Data {
        let group = try await joined(id, reading: true)
        do {
            return try group.openRecord(kind: .profile, conversationId: conversation, entryId: entry, author: author, recordedAt: 0, block: block).content
        } catch GroupError.Mismatch {
            _ = await alone(id) { await follow(id) }
            return try loaded(id).openRecord(kind: .profile, conversationId: conversation, entryId: entry, author: author, recordedAt: 0, block: block).content
        }
    }

    /// The people of the group as its roster has them: the app compares them with the chat's.
    public func roster(of id: Data) -> RosterValue? {
        guard here(id) else { return nil }
        return try? loaded(id).roster()
    }
}

/// Where the replacement of a protected group chat's owner stands for this account.
public struct GroupSuccession: Equatable, Sendable {
    /// This account may begin it: the owner has no device in the group, and it is an admin's to do, or that of the member
    /// who joined first where there is no admin.
    public var mayBegin = false
    /// The account that takes over; nil while nothing is under way.
    public var successor: String?
    public var mine = false
    public var mayCancel = false
    /// The owner has a device in the group again: it will not take place.
    public var ownerIsBack = false
    public init(mayBegin: Bool = false, successor: String? = nil, mine: Bool = false, mayCancel: Bool = false, ownerIsBack: Bool = false) {
        self.mayBegin = mayBegin; self.successor = successor; self.mine = mine; self.mayCancel = mayCancel; self.ownerIsBack = ownerIsBack
    }
}
