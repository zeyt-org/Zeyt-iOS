import Foundation
import ZeytCrypto

/// Protected group chats in the store: turning one protected, bringing people in, roles,
/// leaving, and its sealed name and description. Who reads such a chat is who is in its MLS group: the people come in
/// and their roles change by this device's commits, which the server follows; it adds nobody by itself.
extension ChatStore {
    /// The MLS group that seals the protected group chat now; nil for an open one.
    func sealedGroup(of conversation: Conversation) -> Data? {
        guard conversation.isGroup, conversation.isProtected else { return nil }
        return conversation.generations?.last.flatMap { Data(base64Encoded: $0.group_id) }
    }

    /// Protected group chats can be made here: this device reads protected chats and the server offers them.
    public var groupsSealable: Bool { sealedChats != nil && features.contains("e2ee_dm") && demo == nil }

    /// Every member of the group, page by page; their accounts are remembered for checking their records.
    func allGroupMembers(_ id: String) async throws -> [ChatGroupMember] {
        var all: [ChatGroupMember] = [], cursor: String?
        repeat {
            let page = try await serverGroupMembers(id, cursor: cursor)
            all += page.members
            cursor = page.next_cursor
        } while cursor != nil && all.count < 1000
        for member in all {
            if let account = member.mobile_account_id { sealedAccounts[member.id] = account; sealedNames[account] = member.name }
        }
        return all
    }

    private static func role(_ role: String) -> RoleValue {
        switch role { case "owner": .owner; case "admin": .admin; default: .member }
    }

    /// A protected group's people as its MLS group holds them, oldest first, with the roles it gives them (section 3): the
    /// server's list only names them. Someone the server lists who is not in the group is left out; someone in it the
    /// server does not list is named by their page. nil before this device holds the group.
    func rosterMembers(_ id: String, listed: [ChatGroupMember]) async -> [ChatGroupMember]? {
        guard let chats = sealedChats, let chat = known(id), let group = sealedGroup(of: chat), let roster = await chats.roster(of: group) else { return nil }
        var out: [ChatGroupMember] = []
        for entry in roster.accounts.sorted(by: { $0.joined < $1.joined }) {
            let role = switch entry.role { case .owner: "owner"; case .admin: "admin"; default: "member" }
            if var member = listed.first(where: { $0.mobile_account_id == entry.accountId }) {
                if member.role != role { member.role = role; member.admin_rights = role == "member" ? 0 : member.admin_rights }
                out.append(member)
            } else if let found = try? await person(user: nil, account: entry.accountId) {
                out.append(ChatGroupMember(id: found.person.id, name: found.person.name, mobile_account_id: entry.accountId, role: role,
                                           admin_rights: 0, appointed_by_me: false, username: found.person.username))
            }
        }
        return out
    }

    /// The owner's protection page of an open group (section 10): everyone who goes in, with the role they get, and who
    /// of them cannot be in it yet — no Zeyt account with keys, or an app too old to hold them. The page shows the whole
    /// list, and exactly that list is sealed: whoever the server adds later is not in it.
    public struct ProtectionPlan: Sendable, Equatable {
        public var people: [ChatGroupMember]
        public var blockers: [ChatGroupMember]
        /// Why each of them cannot, by their id in the chat.
        public var reasons: [String: GroupRefusal] = [:]
    }

    public func groupProtectionPlan(_ id: String) async throws -> ProtectionPlan {
        guard let chats = sealedChats else { throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_no_keys") }
        let members = try await allGroupMembers(id)
        let accounts = members.compactMap(\.mobile_account_id)
        let missing = try await chats.notReady(accounts)
        var plan = ProtectionPlan(people: members, blockers: [])
        for member in members {
            guard let why = member.mobile_account_id.map({ missing[$0] }) ?? .noKey else { continue }
            plan.blockers.append(member)
            plan.reasons[member.id] = why
        }
        return plan
    }

    /// Who of the group cannot be in its protected group yet. Empty: the owner may turn protection on.
    public func groupProtectionBlockers(_ id: String) async throws -> [ChatGroupMember] {
        try await groupProtectionPlan(id).blockers
    }

    /// The owner turns the group chat protected (section 10): exactly `people`, as the owner's page showed them, with
    /// their roles, go into a new MLS group; its name and description are sealed and the open ones gone. Refused while
    /// someone cannot be in it. `photo`: the group's open photo, which the server erases — sealed again as the
    /// protected group's.
    public func protectGroup(_ id: String, people members: [ChatGroupMember], photo: Data? = nil) async throws {
        guard let chats = sealedChats, groupsSealable else { throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_no_keys") }
        let info = try await groupInfo(id)
        let people = members.compactMap { member in member.mobile_account_id.map { SealedChats.GroupPerson(account: $0, role: Self.role(member.role)) } }
        guard !members.isEmpty, people.count == members.count else { throw ChatError.server(code: 412, message: Strings.Group.protectNotReady, reason: "e2ee_not_ready") }
        let profile = try SealedContent.profile(.init(title: info.title, about: info.about))
        // Of a new group not settled yet the MLS group is remembered before anything of it is sent: a repeat, after a restart
        // too, goes on with it.
        let group = try await chats.protectGroup(conversation: id, people: people, profile: profile, left: protectedChats.settling[id]?.group) { [weak self] made in
            guard let self, !self.ended, var held = self.protectedChats.settling[id] else { return }
            held.group = made
            self.protectedChats.settle(id, held)
        }
        laySealedProfile(id, SealedContent.Profile(title: info.title, about: info.about))
        refresh()
        // Its open photo, which the server erased, comes back sealed: this device's chat list does not say yet that the
        // chat is protected, so the group it is sealed with is named here.
        if let photo, storageReady {
            var chat = known(id) ?? Conversation(id: id, peer_id: "", name: info.title)
            chat.kind = "group"
            chat.e2ee_since = chat.e2ee_since ?? "0"
            chat.generations = [ChatGeneration(group_id: group.base64EncodedString(), from_message_id: "0")]
            try? await sealedGroupPhoto(chat, jpeg: photo)
        }
    }

    /// A group this account just made is protected at once when everyone in it can be: like a personal chat, without a
    /// question. Exactly the people its maker chose go in, all of them members and the
    /// maker its owner; if the server's list of the chat says anything else, it stays open. Otherwise it stays open too,
    /// and its profile says who must update. What is written there meanwhile waits in the queue until one or the other is
    /// certain, however long that takes: a lost connection, a failure or an unknown outcome only has it tried again.
    private func protectNewGroup(_ id: String, _ group: SettlingGroup) {
        guard known(id)?.isProtected != true else { return }
        protectedChats.settle(id, group)
        if settlingRuns[id] != nil { settleSooner(id) } else { runSettling(id, SettlingRun()) }
    }

    /// Whether this device protects the groups it makes, or it is still being found out whether it does.
    private var groupsMayBeSealed: Bool {
        groupsSealable || (sealedChats == nil && demo == nil && features.contains("e2ee_dm") && sealedMayCome?() == true)
    }

    // MARK: A group asked for

    /// Before the request: from here on a new group of mine in the list may be this one.
    func expectGroup(_ key: String, title: String, members: [String]) {
        let again = protectedChats.creating[key] != nil
        if !again {
            let newest = conversations.map(\.id).max(by: ChatIDs.before) ?? "0"
            protectedChats.create(key, CreatingGroup(title: title, chosen: members, after: newest, at: Date().timeIntervalSince1970, seals: groupsMayBeSealed, early: !groupsSealable))
        }
        if settlingRuns[key] == nil { settlingRuns[key] = SettlingRun(tried: again) }
    }
    func askForGroup(_ key: String, title: String, members: [String]) async throws -> GroupCreated {
        try await client.request("group_create", ["title": title, "user_ids": members, "client_request_id": key], as: GroupCreated.self)
    }
    func groupMade(_ created: GroupCreated, by key: String) {
        // Answered already, to the repeat of this request.
        guard !ended, let made = protectedChats.creating[key] else { return }
        let id = created.conversation.id
        for (other, one) in protectedChats.creating where other != key {
            var one = one; one.others.append(id)
            protectedChats.create(other, one)
        }
        // Those the server refused are not in it; the others are exactly whom this account chose.
        if made.seals { protectNewGroup(id, SettlingGroup(chosen: made.chosen.filter { !created.refused.contains($0) }, early: made.early ? true : nil)) }
        endCreation(key)
    }
    /// The first try had no answer, or was refused. Whether the server made the group is known only in the second case.
    func groupUnanswered(_ key: String, _ error: Error) {
        guard !ended, protectedChats.creating[key] != nil, let run = settlingRuns[key] else { return }
        if !run.tried, Self.refusesGroup(error) { return endCreation(key) }
        settlingRuns[key]?.tried = true
        if !run.repeats { repeatCreation(key) }
    }
    private static func refusesGroup(_ error: Error) -> Bool {
        guard let code = (error as? ChatError)?.code else { return false }
        return (400..<500).contains(code) && ![401, 408, 409].contains(code)
    }
    private func repeatCreation(_ key: String) {
        settlingRuns[key] = SettlingRun(tried: true, repeats: true)
        Task { [weak self] in
            while let self, !self.ended, self.settlingRuns[key] != nil, let made = self.protectedChats.creating[key] {
                if self.connected, await self.repeated(key, made) { return }
                await self.pauseSettling(key)
            }
        }
    }
    /// True: it is known what came of the request.
    private func repeated(_ key: String, _ made: CreatingGroup) async -> Bool {
        // The server knows a request again for thirty days; after that the same one would make another group.
        if Date().timeIntervalSince1970 - made.at < 25 * 24 * 60 * 60 {
            do {
                groupMade(try await askForGroup(key, title: made.title, members: made.chosen), by: key)
                refresh()
                return true
            } catch {
                // The ID is taken: the group is there, and those who let themselves be added are others now. Refused, an earlier
                // try may have made it all the same.
                guard (error as? ChatError)?.code == 409 || Self.refusesGroup(error) else { return false }
            }
        }
        // Whichever new group it is, it is held already (`noticeMade`) and settled by its people.
        guard await listRead(), !ended else { return false }
        for (id, held) in protectedChats.settling where held.maker == key {
            var held = held; held.maker = nil
            protectedChats.settle(id, held)
            settleSooner(id)
        }
        endCreation(key)
        return true
    }
    private func endCreation(_ key: String) {
        protectedChats.create(key, nil)
        settlingRuns[key]?.pause?.cancel()
        settlingRuns[key] = nil
        let others = protectedChats.settling.filter { $0.value.maker == key }.map(\.key)
        for id in others { protectedChats.settle(id, nil); settlingRuns[id]?.pause?.cancel(); settlingRuns[id] = nil }
        // One of them may be another request's.
        noticeMade()
        guard !others.isEmpty else { return }
        resendKnown()
        for id in others { flushDraft(id) }
        notify()
    }
    /// A group of mine that came after a creation without an answer may be the one it made: held as that one until it is known.
    private func noticeMade() {
        for (key, made) in protectedChats.creating where made.seals {
            for row in conversations where row.isGroup && !row.isProtected && (row.role ?? "owner") == "owner" && ChatIDs.before(made.after, row.id)
                && !made.others.contains(row.id) && protectedChats.settling[row.id] == nil {
                protectNewGroup(row.id, SettlingGroup(chosen: made.chosen, some: true, maker: key, early: made.early ? true : nil))
            }
        }
    }

    /// One group's tries, one after another.
    struct SettlingRun {
        /// One was made, here or before a restart: the server may have taken it, and the list is asked first.
        var tried = false
        /// The server took the group: only the list naming it is waited for.
        var took = false
        /// It was in the chat list.
        var listed = false
        /// Refused once, it was made again with new key packages.
        var remade = false
        /// Of a creation (`repeatCreation`): it is asked for again by itself.
        var repeats = false
        var attempt = 0
        var pause: Task<Void, Never>?
    }
    enum SettlingEnd { case sealed, open, gone }
    /// Between the tries, in seconds; the last goes on. A connection that comes back ends a pause.
    static var settlingPauses: [TimeInterval] = [1, 3, 10, 30, 60]

    /// Whether what is written into the chat waits until it is known if it is protected.
    func groupSettles(_ id: String) -> Bool { guardsChats && protectedChats.settling[id] != nil }

    /// The connection or the keys are here: the groups not settled yet, those of before a restart too, are tried again.
    func resumeSettling() {
        guard !ended, demo == nil else { return }
        for key in protectedChats.creating.keys {
            if settlingRuns[key] != nil { settleSooner(key) } else { repeatCreation(key) }
        }
        for id in protectedChats.settling.keys {
            if settlingRuns[id] != nil { settleSooner(id) } else { runSettling(id, SettlingRun(tried: true)) }
        }
    }
    private func settleSooner(_ id: String) {
        settlingRuns[id]?.attempt = 0
        settlingRuns[id]?.pause?.cancel()
    }
    private func runSettling(_ id: String, _ run: SettlingRun) {
        settlingRuns[id] = run
        Task { [weak self] in
            while let self, !self.ended, self.settlingRuns[id] != nil, self.groupSettles(id) {
                if let end = await self.trySettling(id) { self.endSettling(id, end); return }
                await self.pauseSettling(id)
            }
        }
    }
    private func pauseSettling(_ id: String) async {
        guard let attempt = settlingRuns[id]?.attempt, !ended else { return }
        let seconds = Self.settlingPauses[min(attempt, Self.settlingPauses.count - 1)]
        let pause = Task { () -> Void in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        settlingRuns[id]?.attempt = attempt + 1
        settlingRuns[id]?.pause = pause
        await pause.value
        settlingRuns[id]?.pause = nil
    }

    /// One try; nil: nothing is certain yet.
    private func trySettling(_ id: String) async -> SettlingEnd? {
        guard connected, var held = protectedChats.settling[id], let run = settlingRuns[id] else { return nil }
        // Whose it is comes with the answer to the creation.
        if let maker = held.maker, protectedChats.creating[maker] != nil { return nil }
        guard groupsSealable else {
            // Held only until it was known whether this device does protected chats: it does not.
            return held.early == true && sealedChats == nil && sealedMayCome?() == false ? .open : nil
        }
        if held.early == true { held.early = nil; protectedChats.settle(id, held) }
        if run.tried {
            guard await listRead() else { return nil }
            if known(id)?.isProtected == true { return .sealed }
            if run.took, conversations.contains(where: { $0.id == id }) { return nil }
        }
        let plan: ProtectionPlan
        do { plan = try await groupProtectionPlan(id) } catch {
            // Left or deleted, from another device or before a restart: the server knows no such group of mine, nor does the list.
            guard (error as? ChatError)?.code == 404, await listRead(), !conversations.contains(where: { $0.id == id }) else { return nil }
            return .gone
        }
        if run.took { return nil }
        let me = selfID
        let people = Set(plan.people.map(\.id)), chosen = Set(held.chosen + [me])
        guard plan.blockers.isEmpty, held.some == true ? people.contains(me) && people.isSubset(of: chosen) : people == chosen,
              plan.people.allSatisfy({ $0.role == ($0.id == me ? "owner" : "member") }) else { return .open }
        settlingRuns[id]?.tried = true
        do {
            try await protectGroup(id, people: plan.people)
            settlingRuns[id]?.took = true
        } catch {
            // Of a commit, or of keys this device cannot take in: the key packages may be the reason, and new ones pass.
            if error is SealedFailure || error is SealedChats.Unfit, Self.refusesProtection(error), !run.remade {
                settlingRuns[id]?.remade = true
                return await trySettling(id)
            }
            guard Self.refusesProtection(error), await listRead(), let row = conversations.first(where: { $0.id == id }) else { return nil }
            return row.isProtected ? .sealed : .open
        }
        // What waits is sealed by what the row says: it goes once the list names the group.
        _ = await listRead()
        return known(id)?.isProtected == true ? .sealed : nil
    }
    /// Reads the list; false: it did not come.
    private func listRead() async -> Bool {
        let lists = listsRead
        await sync?.syncList()
        return listsRead > lists
    }
    /// The server refused to protect the group, and said so. Not what says nothing of it: people who changed meanwhile, copies
    /// of keys still to come, a limit, a failure.
    private static func refusesProtection(_ error: Error) -> Bool {
        // Someone's key package is none: they cannot be in it, whatever the directory says.
        if error is SealedChats.Unfit { return true }
        let reason: String?
        if case .refused(let why)? = error as? SealedFailure { reason = why } else { reason = (error as? ChatError)?.reason }
        return reason.map { ["refused", "bad_request", "bots_present", "e2ee_not_offered", "e2ee_not_started", "e2ee_group_full"].contains($0) } ?? false
    }

    /// A list came: a group it names protected is settled, and one gone from it is asked about at once.
    func settleListed() {
        for (id, absent) in groupsGone {
            // One asked for before the group was left still names it.
            if !conversations.contains(where: { $0.id == id }) { groupsGone[id] = true } else if absent { groupsGone[id] = nil }
        }
        noticeMade()
        for id in protectedChats.settling.keys {
            if let row = conversations.first(where: { $0.id == id }) {
                settlingRuns[id]?.listed = true
                if row.isProtected { endSettling(id, .sealed) }
            } else if settlingRuns[id]?.listed == true {
                settlingRuns[id]?.listed = false
                settleSooner(id)
            }
        }
    }
    func endSettling(_ id: String, _ end: SettlingEnd) {
        guard !ended, protectedChats.settling[id] != nil else { return }
        protectedChats.settle(id, nil)
        settlingRuns[id]?.pause?.cancel()
        settlingRuns[id] = nil
        if end == .gone {
            groupsGone[id] = false
            if !chatDraft(id).isEmpty { setChatDraft(id, "") }
            draftsDirty.remove(id)
            forgetWishes(in: id)
            // Those on their way fail by themselves (`settled`). Off the disk too, or the next start would send them.
            let keys = pending.filter { $0.conversation == id }.map(\.key)
            pending = pending.map { item in
                guard item.conversation == id, !sending.contains(item.key) else { return item }
                var copy = item; copy.status = .failed; copy.error = Strings.Error.chatUnavailable; return copy
            }
            Task { [weak self] in for key in keys { try? await self?.outbox.remove(key: key) } }
        } else {
            resendKnown()
            flushDraft(id)
            // Reactions and edits made in it meanwhile (`mayGo`).
            sendWishes()
        }
        notify()
    }
    /// Waits until it is settled whether a group just made is protected; at once for any other chat.
    func groupSettled(_ id: String) async {
        var polls = 0
        while groupSettles(id), !ended, !Task.isCancelled {
            polls += 1
            // Most are settled in a moment; one that waits for a connection is not asked about so often.
            try? await Task.sleep(nanoseconds: polls < 200 ? 50_000_000 : 300_000_000)
        }
    }
    /// The queue's message as it goes once its chat is settled. Its own time does not run while it waits.
    func settled(_ given: PendingMessage) async throws -> PendingMessage {
        var item = given
        if groupSettles(item.conversation) {
            sendWaiting.insert(item.key)
            defer { sendWaiting.remove(item.key) }
            await groupSettled(item.conversation)
            try Task.checkCancellation()
            // Its files' keys are kept from here on where a protected chat's are.
            if sealsInto(known(item.conversation)) { item.sealed = true }
        }
        if groupsGone[item.conversation] != nil {
            try? await outbox.remove(key: item.key)
            throw ChatError.server(code: 403, message: Strings.Error.chatUnavailable)
        }
        guard let contents = forwardsEither[item.key] else { return item }
        guard sealsInto(known(item.conversation)) else { forwardsEither[item.key] = nil; return item }
        // The server forwards nothing into a protected group: they go as this device's own copies.
        let forwards = item.forwards ?? item.forward_message_id.map { [ForwardDraft(key: item.key, message_id: $0)] } ?? []
        item.forward_message_id = nil
        item.forwards = forwards.map { ForwardDraft(key: $0.key, message_id: $0.message_id, content: $0.content ?? contents[$0.message_id]) }
        return item
    }

    /// People come into a protected group chat by this device's commit, all their devices with them; they read what
    /// comes after. Those who cannot be in it yet are refused, as the server refuses some of an open group's, and the
    /// others come in all the same; `notice` names whom it did not bring in and what would help.
    func sealedAdd(_ conversation: Conversation, _ people: [Person]) async throws -> (added: [String], refused: [String], notice: String?) {
        guard let chats = sealedChats, let group = sealedGroup(of: conversation) else { return ([], people.map(\.id), nil) }
        // A bot is never in a protected chat: it is refused, never added.
        let humans = people.filter { !isBot($0) }
        var missing = try await chats.notReady(humans.compactMap(\.mobile_account_id))
        var ready = humans.filter { person in person.mobile_account_id.map { missing[$0] == nil } ?? false }
        for person in ready { if let account = person.mobile_account_id { sealedAccounts[person.id] = account } }
        for account in try await sealedStillHeld(conversation, ready.compactMap(\.mobile_account_id)) { missing[account] = .failed }
        ready.removeAll { person in person.mobile_account_id.map { missing[$0] != nil } ?? true }
        if !ready.isEmpty {
            missing.merge(try await chats.addPeople(group: group, accounts: ready.compactMap(\.mobile_account_id))) { $1 }
            ready.removeAll { person in person.mobile_account_id.map { missing[$0] != nil } ?? true }
        }
        if !ready.isEmpty { await resealProfile(conversation) }
        refresh()
        refreshGroupLines(conversation.id)
        let added = Set(ready.map(\.id))
        let why = humans.filter { !added.contains($0.id) }.map { person in (person.name, person.mobile_account_id.map { missing[$0] ?? .failed } ?? .noKey) }
        return (ready.map(\.id), people.map(\.id).filter { !added.contains($0) }, Self.refusedNotice(why, bots: people.filter { isBot($0) }.map(\.name)))
    }

    /// Before these accounts are brought in: those the chat no longer has leave its group's roster, where they may still
    /// stand, so that they come in anew. Returns whom that did not work out for.
    private func sealedStillHeld(_ conversation: Conversation, _ accounts: [String]) async throws -> [String] {
        guard let chats = sealedChats, let group = sealedGroup(of: conversation), let roster = await chats.roster(of: group) else { return [] }
        let held = roster.accounts.filter { $0.role != .owner && accounts.contains($0.accountId) }.map(\.accountId)
        guard !held.isEmpty else { return [] }
        let gone = try await goneFrom(conversation.id, held)
        return try await chats.dropGone(group: group, gone, back: gone)
    }

    /// Who of `accounts` the chat's list of members lacks. Nobody, when the list is not whole or does not say whose
    /// account each member is.
    private func goneFrom(_ id: String, _ accounts: [String]) async throws -> [String] {
        let members = try await allGroupMembers(id)
        let listed = Set(members.compactMap(\.mobile_account_id))
        guard members.count < 1000, members.allSatisfy({ $0.mobile_account_id != nil }), listed.contains(account) else { return [] }
        return accounts.filter { !listed.contains($0) }
    }

    /// Whoever was taken out of the protected group chat and still stands in its group's roster with no device leaves it by
    /// this owner's or admin's device. `anyway`: someone was taken out just now.
    func sealedDropGone(_ conversation: Conversation, anyway: Bool = false) async {
        guard let chats = sealedChats, let group = sealedGroup(of: conversation) else { return }
        let alone = await chats.deviceless(in: group, anyway: anyway)
        guard !alone.isEmpty, let gone = try? await goneFrom(conversation.id, alone), !gone.isEmpty,
              (try? await chats.dropGone(group: group, gone)) != nil else { return }
        refreshGroupLines(conversation.id)
    }

    /// The name and description sealed anew with the version someone came in with: they read it too (section 7).
    private func resealProfile(_ conversation: Conversation) async {
        var profile = sealedProfiles[conversation.id]
        if profile == nil { profile = await sealedProfile(conversation) }
        guard let profile, let sealed = try? await sealedProfileEdit(conversation, profile) else { return }
        _ = try? await client.request("group_edit", ["conversation_id": conversation.id, "sealed_profile": sealed], as: EmptyPayload.self)
    }

    /// People of these protected group chats who lost their account key and made a new one come back by themselves, by an
    /// owner's or an admin's device: they read what comes after, and the feed says that they
    /// came in. Someone whose code the person here compared waits until it is compared again, as in a personal chat.
    func sealedBringBack(_ ids: [String]) {
        guard sealedChats != nil else { return }
        let chosen = ids.compactMap { known($0) }.filter { $0.isGroup && $0.isProtected && !sealedReturning.contains($0.id) }
        guard !chosen.isEmpty else { return }
        sealedReturning.formUnion(chosen.map(\.id))
        Task { @MainActor [weak self] in
            for conversation in chosen {
                guard let self else { return }
                defer { self.sealedReturning.remove(conversation.id) }
                guard let chats = self.sealedChats, let group = self.sealedGroup(of: conversation) else { continue }
                if await chats.keepOwnership(of: group) { self.refreshGroupLines(conversation.id) }
                await self.sealedDropGone(conversation)
                let back = await chats.returning(to: group).filter { change in
                    guard let verified = self.sealedTrust?(change.account) else { return true }
                    return verified == change.key
                }
                guard !back.isEmpty, let refused = try? await chats.addPeople(group: group, accounts: back.map(\.account)),
                      back.contains(where: { refused[$0.account] == nil }) else { continue }
                await self.resealProfile(conversation)
                self.refreshGroupLines(conversation.id)
            }
        }
    }

    /// Who was not brought into a protected group chat, by what would help them, a line for each reason, to go under
    /// `Strings.GroupAdd.title`; nil when all were.
    public static func refusedNotice(_ people: [(name: String, why: GroupRefusal)], bots: [String] = []) -> String? {
        let reasons: [(GroupRefusal, (String) -> String)] = [
            (.outdated, { Strings.GroupAdd.outdated($0) }), (.noKey, { Strings.GroupAdd.noKey($0) }), (.noDevice, { Strings.GroupAdd.noDevice($0) }),
            (.notAllowed, { Strings.GroupAdd.notAllowed($0) }), (.undecided, { Strings.GroupAdd.undecided($0) }), (.failed, { Strings.GroupAdd.failed($0) }),
        ]
        // A notice names a few; the group's own list shows who is in.
        func few(_ names: [String]) -> String {
            names.count > 6 ? Strings.GroupAdd.more(names.prefix(5).joined(separator: ", "), names.count - 5) : names.joined(separator: ", ")
        }
        var lines = reasons.compactMap { why, words -> String? in
            let names = people.filter { $0.why == why }.map(\.name)
            return names.isEmpty ? nil : words(few(names))
        }
        if !bots.isEmpty { lines.append(Strings.GroupAdd.bots(few(bots))) }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// A role changes by this device's commit; the chat follows it.
    func sealedRole(_ conversation: Conversation, user: String, role: String) async throws {
        guard let chats = sealedChats, let group = sealedGroup(of: conversation) else { return }
        guard let account = try await account(of: user, in: conversation.id) else { throw ChatError.server(code: 404, message: Strings.Group.memberGone) }
        try await chats.setRole(group: group, account: account, role: Self.role(role))
        refresh()
        refreshGroupLines(conversation.id)
    }

    func account(of user: String, in id: String) async throws -> String? {
        if let known = sealedAccounts[user] { return known }
        let member = try await groupMember(id, user: user)
        if let account = member?.mobile_account_id { sealedAccounts[user] = account }
        return member?.mobile_account_id
    }

    /// Leaving a protected group chat: the proposals to remove this account's devices, then the chat itself.
    func sealedLeave(_ conversation: Conversation) async throws {
        guard let chats = sealedChats, let group = sealedGroup(of: conversation) else { return }
        try await chats.leaveGroup(group)
    }

    /// Whether this account is the only owner or admin of the protected group chat who would leave it without anyone to
    /// manage it: it names another first (section 3.4).
    public func mustNameAdmin(_ id: String) async -> Bool {
        guard let chats = sealedChats, let conversation = known(id), let group = sealedGroup(of: conversation),
              let roster = await chats.roster(of: group) else { return false }
        let managers = roster.accounts.filter { $0.role == .owner || $0.role == .admin }
        return managers.count == 1 && managers[0].accountId == account && roster.accounts.count > 1
    }

    /// Nobody manages the protected group chat any more, and this account joined first of those left (section 3.4).
    public func mayClaimAdmin(_ id: String) async -> Bool {
        guard let chats = sealedChats, let conversation = known(id), let group = sealedGroup(of: conversation) else { return false }
        return await chats.mayClaimAdmin(group: group)
    }

    public func claimAdmin(_ id: String) async throws {
        guard let chats = sealedChats, let conversation = known(id), let group = sealedGroup(of: conversation) else { return }
        try await chats.claimAdmin(group: group)
        refresh()
        refreshGroupLines(id)
    }

    /// The replacement of the protected group chat's owner who has no device left in it, for this account (section 3.4).
    public func groupSuccession(_ id: String) async -> GroupSuccession {
        guard let chats = sealedChats, let conversation = known(id), let group = sealedGroup(of: conversation) else { return GroupSuccession() }
        return await chats.succession(in: group)
    }

    public enum SuccessionStep: Sendable { case begin, cancel, finish }

    public func groupSuccession(_ id: String, _ step: SuccessionStep) async throws {
        guard let chats = sealedChats, let conversation = known(id), let group = sealedGroup(of: conversation) else { return }
        switch step {
        case .begin: try await chats.beginSuccession(group: group)
        case .cancel: try await chats.cancelSuccession(group: group)
        case .finish: try await chats.finishSuccession(group: group)
        }
        refresh()
        refreshGroupLines(id)
    }

    /// The name of an account of the group, as its service lines have it.
    public func sealedName(of account: String) -> String { sealedNames[account] ?? Strings.Group.lineSomeone }

    /// A protected group chat's name, description and photo, sealed, never open: what `group_edit` carries as
    /// `sealed_profile`, with the media storage's objects of the photo, which the server holds while the profile shows them.
    func sealedProfileEdit(_ conversation: Conversation, _ profile: SealedContent.Profile) async throws -> [String: Any] {
        guard let chats = sealedChats, let group = sealedGroup(of: conversation), let chat = Int64(conversation.id) else {
            throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required")
        }
        let floor = (sealedProfileSentAt[conversation.id] ?? 0) + 1
        let stamped = max(UInt64(max(0, Date().timeIntervalSince1970 * 1000)), floor)
        let sealed = try await chats.sealProfile(conversation: chat, group: group, content: try SealedContent.profile(profile, sentAt: stamped))
        sealedProfileSentAt[conversation.id] = stamped
        var params: [String: Any] = ["block": sealed.block.base64EncodedString(), "entry_id": sealed.entry.base64EncodedString(), "group_id": group.base64EncodedString()]
        if let photo = profile.photo { params["media"] = [photo.object] + (photo.thumbnail.map { [$0.object] } ?? []) }
        return params
    }

    /// Before the account is deleted: this device leaves every protected group chat for good, so that a member's next
    /// commit makes the account a former. Where it was the only owner or admin, the member who joined first may then
    /// become an admin (section 3.4); the server's word alone never brings that about. Waits at most `seconds`: what
    /// does not go in time stays, and the group keeps the account as its owner or admin without devices.
    public func leaveProtectedGroupsForGood(within seconds: Double = 15) async {
        guard let chats = sealedChats else { return }
        let groups = conversations.filter { $0.isGroup && $0.isProtected }.compactMap { sealedGroup(of: $0) }
        guard !groups.isEmpty else { return }
        let work = Task { for group in groups where !Task.isCancelled { try? await chats.leaveGroup(group, forGood: true) } }
        let timer = Task { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); work.cancel() }
        await work.value
        timer.cancel()
    }

    /// The protected group chat's photo as its opened profile has it; nil before it opens or without one.
    public func sealedPhoto(_ id: String) -> MediaFile? { sealedProfiles[id]?.photo }

    /// This device's own change of a protected group's profile, or its return after a refusal; nil forgets it. The screens
    /// hear of it here: a pass of the sync does not compare profiles (ChatStore+Shown.swift).
    func laySealedProfile(_ id: String, _ profile: SealedContent.Profile?) {
        sealedProfiles[id] = profile
        conversations = withSealedNames(conversations)
        notify()
    }

    /// The protected group chat's photo: encrypted by this phone into the chat's media storage, its key in the sealed
    /// profile (section 7). nil `jpeg` takes it away.
    func sealedGroupPhoto(_ conversation: Conversation, jpeg: Data?) async throws {
        var profile = sealedProfiles[conversation.id]
        if profile == nil { profile = await sealedProfile(conversation) }
        guard var profile else { throw ChatError.server(code: 412, message: Strings.Store.sendInterrupted, reason: "e2ee_required") }
        if let jpeg {
            guard storageReady else { throw ChatError.server(code: 503, message: Strings.Store.photoUploadUnavailable) }
            let file = try await MediaSending.photo(jpeg, conversation: conversation.id, request: storageRequest, progress: nil)
            let photo = try JSONDecoder().decode(MediaFile.self, from: try JSONSerialization.data(withJSONObject: file))
            guard photo.valid, photo.isPhoto else { throw ChatError.server(code: 0, message: Strings.Store.photoUploadUnavailable) }
            EncryptedFiles.shared.remember(photo)
            profile.photo = photo
        } else {
            profile.photo = nil
        }
        let params: [String: Any] = ["conversation_id": conversation.id, "sealed_profile": try await sealedProfileEdit(conversation, profile)]
        _ = try await client.request("group_edit", params, as: EmptyPayload.self)
        laySealedProfile(conversation.id, profile)
        refresh()
    }

    /// The protected group chat's sealed name and description together with its signed `sent_at` (ms Unix), opened; nil while they do not open here yet.
    func sealedProfileWithTime(_ conversation: Conversation) async -> (profile: SealedContent.Profile, sentAt: UInt64)? {
        guard let chats = sealedChats, let sealed = conversation.profile_sealed, let chat = Int64(conversation.id),
              let group = Data(base64Encoded: sealed.group_id), let entry = Data(base64Encoded: sealed.entry_id), let block = Data(base64Encoded: sealed.block)
        else { return nil }
        guard let user = conversation.profile_sealed_by else { return nil }
        // Whose account sealed it: this one, one already known, or the member list's.
        let author = user == selfID ? account : (try? await account(of: user, in: conversation.id)) ?? nil
        guard let author else { return nil }
        guard let content = try? await chats.openProfile(conversation: chat, group: group, entry: entry, author: author, block: block),
              var decoded = SealedContent.profileWithTime(content) else { return nil }
        // Its photo opens as a message's file does: this device keeps the key for the download.
        if let photo = decoded.profile.photo {
            if photo.valid, photo.isPhoto { EncryptedFiles.shared.remember(photo) } else { decoded.profile.photo = nil }
        }
        return decoded
    }

    /// The protected group chat's sealed name and description, opened; nil while they do not open here yet.
    public func sealedProfile(_ conversation: Conversation) async -> SealedContent.Profile? {
        await sealedProfileWithTime(conversation)?.profile
    }
}

extension ChatStore {
    /// Protected group chats in the list by the names their sealed profiles say; «Защищённая группа» until one opens.
    func withSealedNames(_ items: [Conversation]) -> [Conversation] {
        var waiting: [Conversation] = []
        let named = items.map { chat -> Conversation in
            // That it is protected is this device's own knowledge (ProtectedChats): a row the server sent without its
            // profile is named by none of the server's words either.
            guard chat.isGroup, chat.isProtected else { return chat }
            var copy = chat
            if let profile = sealedProfiles[chat.id] { copy.name = profile.title } else { copy.name = Strings.Group.protectedName }
            guard chat.profile_sealed != nil else { return copy }
            let current = sealedProfileBlocks[chat.id] == chat.profile_sealed?.block
            if !current { waiting.append(chat) }
            return copy
        }
        for chat in waiting where !sealedProfilesOpening.contains(chat.id) {
            sealedProfilesOpening.insert(chat.id)
            Task { [weak self] in
                // A newcomer's keys come a moment after the chat lists them: a profile that does not open yet is tried
                // again a few times, as the chat then has it.
                var opened: (profile: SealedContent.Profile, sentAt: UInt64, block: String?)?
                for pause: UInt64 in [0, 1, 3, 9, 27] {
                    if pause > 0 { try? await Task.sleep(nanoseconds: pause * 1_000_000_000) }
                    guard let self, let latest = self.conversations.first(where: { $0.id == chat.id }), latest.profile_sealed != nil else { break }
                    if let decoded = await self.sealedProfileWithTime(latest) { opened = (decoded.profile, decoded.sentAt, latest.profile_sealed?.block); break }
                }
                guard let self else { return }
                self.sealedProfilesOpening.remove(chat.id)
                guard let (profile, sentAt, block) = opened else { return }
                // Prevent server rollback to an older historical profile block.
                if let existingAt = self.sealedProfileSentAt[chat.id], existingAt > 0, sentAt < existingAt {
                    self.sealedProfileBlocks[chat.id] = block
                    return
                }
                self.sealedProfiles[chat.id] = profile
                self.sealedProfileSentAt[chat.id] = sentAt
                self.sealedProfileBlocks[chat.id] = block
                self.conversations = self.conversations.map { c in var copy = c; if c.id == chat.id { copy.name = profile.title }; return copy }
                self.notify()
            }
        }
        return named
    }
}

/// A service line of a protected group chat: when, and what it says.
public struct SealedLine: Equatable, Sendable {
    public var at: Double
    public var text: String
}

extension ChatStore {
    /// Reads the protected group chat's service lines from its verified commits, and words them with the people's names:
    /// the server's own lines of who came and went are not shown there (ProtectedChats.swift).
    func refreshGroupLines(_ id: String) {
        guard let chats = sealedChats, let chat = known(id), chat.isGroup, chat.isProtected else { return }
        let groups = (chat.generations ?? []).compactMap { Data(base64Encoded: $0.group_id) }
        Task { [weak self] in
            let lines = await chats.groupLines(of: groups)
            guard let self, self.sealedChats != nil else { return }
            var accounts = Set<String>()
            for line in lines {
                if let author = line.author { accounts.insert(author) }
                accounts.formUnion(line.joined); accounts.formUnion(line.left); accounts.formUnion(line.removed)
                accounts.formUnion(line.deleted); accounts.formUnion(line.roles.keys)
                accounts.formUnion([line.successor, line.successionOff].compactMap { $0 })
            }
            if accounts.contains(where: { $0 != self.account && self.sealedNames[$0] == nil }), !self.sealedNamesRead.contains(id) {
                self.sealedNamesRead.insert(id)
                _ = try? await self.allGroupMembers(id)
            }
            // Who is no longer in the group: their name as the server shows it to anyone (names are not sealed).
            for account in accounts.filter({ $0 != self.account && self.sealedNames[$0] == nil }).sorted().prefix(20) {
                if let found = try? await self.person(user: nil, account: account) { self.sealedNames[account] = found.person.name }
            }
            let words = lines.flatMap(self.words)
            if self.sealedGroupLines[id] != words { self.sealedGroupLines[id] = words; self.notify() }
        }
    }

    /// One commit's lines.
    private func words(_ line: GroupLine) -> [SealedLine] {
        let name = { (account: String) in self.sealedNames[account] ?? Strings.Group.lineSomeone }
        let mine = line.author == account
        var out: [String] = []
        for person in line.joined {
            if line.author == nil || line.author == person { out.append(Strings.Group.lineJoined(name(person))) }
            else if mine { out.append(Strings.Group.lineYouAdded(name(person))) }
            else { out.append(Strings.Group.lineAdded(name(line.author!), name(person))) }
        }
        out += line.left.map { Strings.Group.lineLeft(name($0)) }
        // Why someone is out — removed, deleted their account — is only the server's word: the line does not repeat it.
        out += (line.removed + line.deleted).map { Strings.Group.lineLeft(name($0)) }
        // Handing ownership on makes its owner an admin in the same commit: one line says it.
        let handed = line.roles.contains { $0.value == "owner" && $0.key != line.author }
        for (person, role) in line.roles.sorted(by: { $0.key < $1.key }) {
            guard let author = line.author, !(handed && person == author) else { continue }
            // Whoever takes over from an owner without devices: the owner before becomes a member in the same commit.
            if line.roles[author] == "owner", person != author { continue }
            switch role {
            case "owner" where person == author: out.append(mine ? Strings.Group.lineYouTookOver : Strings.Group.lineTookOver(name(person)))
            case "owner": out.append(mine ? Strings.Group.lineYouOwner(name(person)) : Strings.Group.lineOwner(name(author), name(person)))
            case "admin" where person == author: out.append(mine ? Strings.Group.lineYouClaimed : Strings.Group.lineClaimed(name(person)))
            case "admin": out.append(mine ? Strings.Group.lineYouAdmin(name(person)) : Strings.Group.lineAdmin(name(author), name(person)))
            default:
                guard person != author else { continue }
                out.append(mine ? Strings.Group.lineYouMember(name(person)) : Strings.Group.lineMember(name(author), name(person)))
            }
        }
        if let successor = line.successor {
            out.append(successor == account ? Strings.Group.lineYouSuccession : Strings.Group.lineSuccession(name(successor)))
        }
        if line.successionOff != nil { out.append(Strings.Group.lineSuccessionOff) }
        return out.map { SealedLine(at: line.at, text: $0) }
    }
}
