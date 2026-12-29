import Foundation

/// The demonstration's communities, served by `DemoChatServer`: one I own, one I joined, a public
/// one to find by its name or `DemoInvite.community`, the templates of new ones, and a member who answers once in a channel.
/// Their channels' messages live with the server's own; this keeps the communities, their channels and my cursors, and answers
/// as the gateway does. Port of DemoSpaces.kt.
@MainActor final class DemoSpaces {
    /// A community as the demonstration keeps it: what I see of it (my cursors in its channels) and its people.
    private final class Entry {
        var space: Space
        var members: [String] = []
        var muted = false
        /// Its row among my chats.
        var pinned = false, archived = false
        /// Each member's roles, nickname and the end of a timeout (Unix seconds); those banned, with the end of the ban.
        var roles: [String: [String]] = [:]
        var nicknames: [String: String] = [:]
        var timeouts: [String: Int64] = [:]
        var banned: [(user: String, until: Int64?)] = []
        init(_ space: Space) { self.space = space }
    }

    /// «@все» of a community by default.
    static let everyone = SpaceRights.view | SpaceRights.send | SpaceRights.media | SpaceRights.invite | SpaceRights.react | SpaceRights.threadSend
        | SpaceRights.threadCreate | SpaceRights.connect | SpaceRights.speak | SpaceRights.video | SpaceRights.apps
    static let moderators = SpaceRights.pin | SpaceRights.deleteMessages | SpaceRights.ban | SpaceRights.manageCalls | SpaceRights.mentionAll | SpaceRights.viewLog
    private static let readOnly = everyone & ~(SpaceRights.send | SpaceRights.media)

    private unowned let server: DemoChatServer
    private var joined: [(id: String, entry: Entry)] = []
    /// Public communities I am not in, by their name.
    private var foreign: [String: Entry] = [:]
    private var watched: Set<String> = []
    /// Channels where the demonstration's member already answered me.
    private var answered: Set<String> = []
    /// The call of a voice room while anyone is in it, with people in the order they came.
    private final class Voice {
        let id: String, section: String
        var people: [String]
        init(_ id: String, _ section: String, _ people: [String]) { self.id = id; self.section = section; self.people = people }
    }
    /// Voice rooms with a call, by room.
    private var voices: [String: Voice] = [:]
    /// `client_request_id` → the community it made: a repeat returns it.
    private var created: [String: String] = [:]
    private let me = demoSelfID

    init(server: DemoChatServer, now: Double, empty: Bool) {
        self.server = server
        let hour = 3600.0, day = 86400.0
        if !empty {
            let text = "Text channels", voice = "Voice rooms"
            let club = community("401", "Night Raid", "Tournaments, squad search and voice every evening. Rules are in #news.", "cyberclub", "103", 1240,
                                 [category("410", text, 0), section("411", "feed", "news", 0, "410"),
                                  section("413", "text", "general", 1, "410", "Anything but spoilers"),
                                  section("414", "text", "looking-for-group", 2, "410"), section("415", "text", "🎬 clips", 3, "410"),
                                  category("416", voice, 1), section("417", "voice", "Lobby", 0, "416"), section("418", "voice", "Squad 1", 1, "416")],
                                 [SpaceRole(id: "4011", name: "Moderators", color: 1, position: 2, permissions: Self.moderators, hoist: true, mentionable: true),
                                  SpaceRole(id: "4012", name: "Captains", color: 4, position: 1, permissions: 0, hoist: true, mentionable: true)])
            club.members = ["103", me, "102", "104", "105"]
            club.roles["105"] = ["4011"]; club.roles["104"] = ["4012"]
            club.nicknames["104"] = "Ghost"
            joined.append(("401", club))
            voices["417"] = Voice("demo-voice-417", "417", ["104", "102"])
            // Ids grow with time, as snowflakes do: the community's last activity is its newest id.
            say(949, "414", "104", "Looking for two for duo ranked, gold and up", now - 2 * day)
            say(950, "411", "103", "5v5 tournament on Saturday at 6 pm. Squads of five, sign up in #looking-for-group by Friday.", now - day)
            say(951, "413", "102", "Who's in the lobby tonight?", now - 5 * hour)
            say(952, "413", "104", "After eight", now - 4 * hour)
            say(953, "413", me, "Me too", now - 3 * hour)
            say(954, "413", "105", "Daniel, we need a fifth for Saturday — you in?", now - 40 * 60, mentionsMe: true)
            read("401", "411", "950"); read("401", "413", "953"); read("401", "414", "949")
            let games = community("402", "Friday Game Night", "Every Friday at Adam's.", nil, me, 4,
                                  [category("420", text, 0), section("421", "text", "general", 0, "420"), section("422", "text", "memes", 1, "420"),
                                   category("423", voice, 1), section("424", "voice", "Hangout", 0, "423")])
            games.members = [me, "102", "104", "106"]
            joined.append(("402", games))
            say(960, "421", "102", "Strategy or a party game this Friday?", now - 26 * hour)
            say(961, "421", me, "Party game, there'll be six of us", now - 25 * hour)
            read("402", "421", "961")
        }
        let news = community("403", "Zeyt: news and ideas", "What's new in Zeyt and what to build next — share your ideas here.", "pairx_news", "107", 5300,
                             [category("430", "Text channels", 0), section("431", "feed", "news", 0, "430"),
                              section("432", "text", "general", 1, "430"), section("433", "text", "ideas", 2, "430"),
                              category("434", "Voice rooms", 1), section("435", "voice", "General", 0, "434")])
        news.members = ["107", "103"]
        foreign["pairx_news"] = news
        // Someone talks there, so its preview shows a room with people in it.
        voices["435"] = Voice("demo-voice-435", "435", ["107", "103"])
        say(970, "431", "107", "Meet communities: channels for every topic and voice rooms — everything for your people in one place.", now - 7200)
    }

    // MARK: What the server asks

    func isSection(_ id: String) -> Bool { entryOf(id) != nil }
    /// One of my communities: a folder may hold it, as a chat.
    func isCommunity(_ id: String) -> Bool { mine(id) != nil }
    /// A community's title for an invite link made for it (`invite_resolve`); nil when the id is no community of mine.
    func title(_ id: String) -> String? { mine(id)?.space.title }

    /// The communities of `list`, as the gateway words them.
    func summaries() -> [[String: Any]] {
        joined.map { _, entry in
            let s = view(entry)
            let channels = s.sections.filter { !$0.isCategory && !$0.isVoice }
            let ids = Set(channels.map(\.id))
            let last = server.messages.filter { ids.contains($0.conversation_id) }.max { ChatIDs.before($0.id, $1.id) }
            let summary = SpaceSummary(id: s.id, title: s.title, photo: s.photo, pts: s.pts, unread: channels.contains { $0.unread && !$0.is_muted } && !entry.muted,
                                       unread_mentions: channels.reduce(0) { $0 + $1.unread_mentions }, last_at: last?.created_at, last_text: last.map(listPreview),
                                       last_section: channels.first { $0.id == last?.conversation_id }?.name, last_sender_id: last?.sender_id,
                                       last_sender_name: last.map { server.displayName($0.sender_id) }, is_muted: entry.muted, is_pinned: entry.pinned, member_count: s.member_count, rights: s.rights,
                                       voice_people: s.sections.reduce(0) { $0 + ($1.call?.participants ?? 0) }, is_archived: entry.archived)
            return Self.json(summary)
        }
    }

    /// Announcements of a community: their posts have views and comments.
    func isFeed(_ section: String) -> Bool { entryOf(section)?.1.kind == "feed" }

    /// The community and the name of a channel of mine, for what a search of all chats finds there.
    func home(_ section: String) -> (space: String, title: String, section: String)? {
        for (id, entry) in joined { if let found = entry.space.section(section) { return (id, entry.space.title, found.name) } }
        return nil
    }

    /// A message I sent to a channel: my cursor follows it, and once a channel someone answers, as a living community would.
    func sent(_ message: Message) {
        guard let (entry, _) = entryOf(message.conversation_id) else { return }
        read(entry.space.id, message.conversation_id, message.id)
        guard answered.insert(message.conversation_id).inserted, let other = entry.members.first(where: { $0 != me }) else { return }
        let channel = message.conversation_id, spaceID = entry.space.id
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, self.entryOf(channel) != nil else { return }
            var reply = Message(id: self.server.nextID(), conversation_id: channel, sender_id: other, text: "Got it 👍", created_at: Date().timeIntervalSince1970)
            reply.sender_name = self.server.displayName(other)
            self.server.messages.append(reply)
            self.delivered(spaceID, reply, mention: false)
        }
    }

    /// One space operation, or nil when it is not one. An error is `{error, code}`, as the server's invite answers are.
    func handle(_ op: String, _ json: [String: Any]) -> [String: Any]? {
        func text(_ key: String) -> String {
            if let s = json[key] as? String { return s }
            if let n = json[key] as? NSNumber { return n.stringValue }
            return ""
        }
        func bool(_ key: String) -> Bool { (json[key] as? Bool) ?? (json[key] as? NSNumber)?.boolValue ?? false }
        func has(_ key: String) -> Bool { json[key] != nil && !(json[key] is NSNull) }
        if op.hasPrefix("call_"), let result = call(op, json) { return result }
        let spaceID = text("space_id")
        let unavailable = Self.error("The channel or community is unavailable.", 404)
        switch op {
        // A community's admin adds a bot: the demonstration's bots join, anyone else is unknown.
        case "space_add_bot":
            guard server.bots, let entry = mine(spaceID) else { return unavailable }
            guard entry.space.canEdit else { return Self.error("Not enough rights.", 403) }
            let name = text("bot").trimmingCharacters(in: ["@"]).lowercased()
            guard let bot = [DemoBots.videoBot, DemoBots.quizBot].first(where: { $0.username.lowercased() == name || $0.id == name }) else {
                return Self.error("The bot is unavailable.", 404)
            }
            if !entry.members.contains(bot.id) { entry.members.append(bot.id); entry.space.member_count += 1 }
            return [:]
        case "space_get":
            return mine(spaceID).map { Self.json(view($0)) } ?? unavailable
        case "space_create":
            let title = text("title").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, title.count <= 128 else { return Self.error("The name must be 1 to 128 characters.") }
            guard text("kind") == "community" else { return Self.error("Channels are coming later.") }
            let name = text("public_name").isEmpty ? nil : text("public_name")
            if let name, !SpaceName.valid(name) || taken(name) { return Self.error("This name is taken or doesn't fit.", 409) }
            if let made = created[text("client_request_id")], let entry = mine(made) { return Self.json(view(entry)) }
            let id = server.nextID()
            let template = text("template").isEmpty ? "empty" : text("template")
            let roles = template == "community" || template == "games"
                ? [SpaceRole(id: server.nextID(), name: "Moderators", color: 1, position: 1, permissions: Self.moderators, hoist: true, mentionable: true)] : []
            let entry = community(id, title, text("about").trimmingCharacters(in: .whitespacesAndNewlines), name, me, 1, layout(template), roles)
            entry.members = [me]
            joined.insert((id, entry), at: 0)
            created[text("client_request_id")] = id
            return Self.json(view(entry))
        case "space_read":
            // Everything I see in it.
            guard let entry = mine(spaceID) else { return unavailable }
            for section in entry.space.sections where !section.isCategory {
                if let last = server.messages.filter({ $0.conversation_id == section.id }).max(by: { ChatIDs.before($0.id, $1.id) }) { read(spaceID, section.id, last.id) }
            }
            return [:]
        case "section_notify":
            // One chat heard otherwise than the community.
            let section = text("conversation_id")
            guard let (entry, _) = entryOf(section), mine(entry.space.id) != nil else { return Self.error("The chat is unavailable.", 404) }
            let value = text("notify")
            entry.space.sections = entry.space.sections.map { s in
                guard s.id == section else { return s }
                var copy = s; copy.notify = ["all", "mentions", "none"].contains(value) ? value : nil; return copy
            }
            return [:]
        case "space_edit":
            guard let entry = mine(spaceID) else { return unavailable }
            var s = entry.space
            let changesInfo = ["title", "about", "public_name", "photo_upload_id", "remove_photo", "rules"].contains(where: has)
            if changesInfo, !SpaceRights.has(s.rights, SpaceRights.manageSpace) { return Self.error("Not enough rights.", 403) }
            if has("title") {
                let title = text("title").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return Self.error("The name must be 1 to 128 characters.") }
                s.title = title
            }
            if has("about") { s.about = text("about").trimmingCharacters(in: .whitespacesAndNewlines) }
            if has("public_name") {
                let name = text("public_name").isEmpty ? nil : text("public_name")
                if let name, name != s.public_name, !SpaceName.valid(name) || taken(name) { return Self.error("This name is taken or doesn't fit.", 409) }
                s.public_name = name
            }
            if has("photo_upload_id") { s.photo = text("photo_upload_id") }
            if bool("remove_photo") { s.photo = nil }
            // New rules are accepted anew, by everyone but the owner.
            if has("rules") {
                let rules = text("rules").trimmingCharacters(in: .whitespacesAndNewlines)
                s.rules = rules.isEmpty ? nil : rules
                s.rules_accepted = s.owner_id == me
            }
            if has("notify") { s.notify = ["all", "mentions", "none"].contains(text("notify")) ? text("notify") : nil }
            if has("nickname") { let nick = text("nickname").trimmingCharacters(in: .whitespacesAndNewlines); s.nickname = nick.isEmpty ? nil : nick }
            if has("suppress_all") { s.suppress_all = bool("suppress_all") }
            if has("suppress_roles") { s.suppress_roles = bool("suppress_roles") }
            if changesInfo { s.pts = String((Int64(s.pts) ?? 0) + 1) }
            entry.space = s
            return [:]
        case "space_accept_rules":
            guard let entry = mine(spaceID) else { return unavailable }
            entry.space.rules_accepted = true
            return [:]
        case "space_automod":
            guard let entry = mine(spaceID) else { return unavailable }
            guard SpaceRights.has(entry.space.rights, SpaceRights.manageSpace) else { return Self.error("Not enough rights.", 403) }
            entry.space.automod = SpaceAutomod(words: (json["words"] as? [String]) ?? [], links: bool("links"), invites: bool("invites"),
                                               max_mentions: (json["max_mentions"] as? Int) ?? 0)
            return [:]
        case "space_audit":
            // The log as a moderator of the demonstration's community sees it.
            guard let entry = mine(spaceID) else { return unavailable }
            guard SpaceRights.has(entry.space.rights, SpaceRights.viewLog) else { return Self.error("Not enough rights.", 403) }
            if text("before_id").isEmpty == false { return ["entries": []] }
            let now = Date().timeIntervalSince1970
            let entries = [
                SpaceAuditEntry(id: "4", actor_name: nil, action: "automod", target_id: "105", target_name: server.displayName("105"),
                                payload: ["reason": .text("links")], created_at: now - 600),
                SpaceAuditEntry(id: "3", actor_id: "104", actor_name: shown(entry, "104"), action: "rights", target_id: "105",
                                target_name: server.displayName("105"), payload: ["until": .number(floor(now) + 3000)], created_at: now - 1800),
                SpaceAuditEntry(id: "2", actor_id: "104", actor_name: shown(entry, "104"), action: "message_deleted", target_id: "105",
                                target_name: server.displayName("105"), payload: ["section": .text("413")], created_at: now - 3600),
                SpaceAuditEntry(id: "1", actor_id: me, actor_name: "You", action: "roles", payload: ["added": .text("4012")], created_at: now - 86400),
            ]
            return ["entries": entries.map { e -> [String: Any] in
                var row: [String: Any] = ["id": e.id, "action": e.action, "created_at": e.created_at ?? now]
                if let v = e.actor_id { row["actor_id"] = v }; if let v = e.actor_name { row["actor_name"] = v }
                if let v = e.target_id { row["target_id"] = v }; if let v = e.target_name { row["target_name"] = v }
                row["payload"] = (e.payload ?? [:]).compactMapValues { value -> Any? in
                    switch value {
                    case .text(let t): return t
                    case .number(let n): return n
                    default: return nil
                    }
                }
                return row
            }]
        case "space_delete":
            guard let entry = mine(spaceID) else { return unavailable }
            guard entry.space.isOwner else { return Self.error("Only the owner can delete it.", 403) }
            joined.removeAll { $0.id == spaceID }
            return [:]
        case "space_leave":
            guard let entry = mine(spaceID) else { return unavailable }
            joined.removeAll { $0.id == spaceID }
            entry.members.removeAll { $0 == me }
            if let name = entry.space.public_name, !entry.space.isOwner { foreign[name] = entry }
            return [:]
        case "space_resolve", "space_join":
            guard let name = SpaceName.parse(text("public_name")) else { return unavailable }
            let mine = joined.first { $0.entry.space.public_name == name }?.entry
            if op == "space_join", mine == nil, foreign[name]?.banned.contains(where: { $0.user == me }) == true { return Self.error("You were banned from this community.", 403) }
            if op == "space_resolve" {
                guard let entry = mine ?? foreign[name] else { return unavailable }
                return preview(entry, member: mine != nil)
            }
            if let mine { return Self.json(view(mine)) }
            guard let entry = foreign.removeValue(forKey: name) else { return unavailable }
            join(entry)
            return Self.json(view(entry))
        case "space_members":
            guard let entry = mine(spaceID) else { return unavailable }
            let query = text("query").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let now = Int64(Date().timeIntervalSince1970)
            // As the server orders them: the owner, the highest roles; and finds them: by the name, or by the nickname there.
            let people = entry.members.filter { query.isEmpty || shown(entry, $0).lowercased().contains(query) || server.displayName($0).lowercased().contains(query) }
                .sorted { a, b in
                    let ownerA = a == entry.space.owner_id, ownerB = b == entry.space.owner_id
                    return ownerA != ownerB ? ownerA : top(entry, a) > top(entry, b)
                }
            let members = people.map { user -> [String: Any] in
                let roles = (entry.roles[user] ?? []).sorted { r1, r2 in
                    (entry.space.roles.first { $0.id == r1 }?.position ?? 0) > (entry.space.roles.first { $0.id == r2 }?.position ?? 0)
                }
                var member = SpaceMember(id: user, name: shown(entry, user), role: user == entry.space.owner_id ? "owner" : "member", roles: roles,
                                         nickname: entry.nicknames[user], timeout_until: entry.timeouts[user].flatMap { $0 > now ? Double($0) : nil })
                // The demonstration's bots: Quiz Night reads every message, Save Video only what is meant for it.
                if user == DemoBots.quizBot.id || user == DemoBots.videoBot.id {
                    member.is_bot = true; member.reads_all = user == DemoBots.quizBot.id
                    member.username = user == DemoBots.quizBot.id ? DemoBots.quizBot.username : DemoBots.videoBot.username
                }
                return Self.json(member)
            }
            return ["members": members, "count": max(entry.space.member_count, entry.members.count)]
        case "space_member":
            guard let entry = mine(spaceID) else { return unavailable }
            let user = text("user_id")
            guard entry.members.contains(user) else { return Self.error("Member not found.", 404) }
            let mine = user == me
            let outranks = user != entry.space.owner_id && (entry.space.isOwner || top(entry, user) < entry.space.myTop)
            if bool("set_roles") || bool("role_changes") {
                guard SpaceRights.has(entry.space.rights, SpaceRights.addAdmins), mine || outranks else { return Self.error("Not enough rights.", 403) }
                func ids(_ key: String) -> [String] { (json[key] as? [Any] ?? []).map { "\($0)" } }
                // What changed goes before the whole list, as on the server.
                let gone = ids("remove_roles")
                let list = bool("role_changes") ? (entry.roles[user] ?? []).filter { !gone.contains($0) } + ids("add_roles") : ids("roles")
                var roles: [String] = []
                for id in list where entry.space.roles.contains(where: { $0.id == id }) && !roles.contains(id) { roles.append(id) }
                entry.roles[user] = roles
                if mine { entry.space.my_roles = roles }
            }
            if has("nickname") {
                guard mine || (SpaceRights.has(entry.space.rights, SpaceRights.ban) && outranks) else { return Self.error("Not enough rights.", 403) }
                let nick = text("nickname").trimmingCharacters(in: .whitespacesAndNewlines)
                guard nick.count <= 32 else { return Self.error("A nickname is up to 32 characters.") }
                entry.nicknames[user] = nick.isEmpty ? nil : nick
                if mine { entry.space.nickname = nick.isEmpty ? nil : nick }
            }
            if has("timeout_for") || has("timeout_until") {
                guard !mine, SpaceRights.has(entry.space.rights, SpaceRights.ban), outranks else { return Self.error("Not enough rights.", 403) }
                let now = Int64(Date().timeIntervalSince1970)
                // So long from now, by the server's clock, goes before a time of the phone's.
                let until = has("timeout_for") ? Int64(text("timeout_for")).map { $0 == 0 ? 0 : now + $0 } ?? 0 : Int64(text("timeout_until")) ?? 0
                if until == 0 { entry.timeouts[user] = nil }
                else if until < now + 30 || until > now + 28 * 86400 + 60 { return Self.error("A mute lasts from one minute to 28 days.") }
                else { entry.timeouts[user] = until }
            }
            bump(entry)
            return [:]
        case "space_remove":
            guard let entry = mine(spaceID) else { return unavailable }
            guard SpaceRights.has(entry.space.rights, SpaceRights.ban) else { return Self.error("Not enough rights.", 403) }
            let user = text("user_id")
            guard user != me else { return Self.error("To go, leave the community.") }
            if entry.members.contains(user) {
                guard user != entry.space.owner_id, entry.space.isOwner || top(entry, user) < entry.space.myTop else { return Self.error("The member's roles are above yours.", 403) }
                entry.members.removeAll { $0 == user }; entry.roles[user] = nil; entry.timeouts[user] = nil
                entry.space.member_count = max(entry.members.count, entry.space.member_count - 1)
            } else if !bool("ban") { return Self.error("Member not found.", 404) }
            if bool("ban") {
                entry.banned.removeAll { $0.user == user }
                entry.banned.append((user, Int64(text("until")).flatMap { $0 > 0 ? $0 : nil }))
            }
            bump(entry)
            return [:]
        case "space_unban":
            guard let entry = mine(spaceID) else { return unavailable }
            guard SpaceRights.has(entry.space.rights, SpaceRights.ban) else { return Self.error("Not enough rights.", 403) }
            entry.banned.removeAll { $0.user == text("user_id") }
            return [:]
        case "space_banned":
            guard let entry = mine(spaceID) else { return unavailable }
            guard SpaceRights.has(entry.space.rights, SpaceRights.ban) else { return Self.error("Not enough rights.", 403) }
            return ["users": entry.banned.reversed().map { ban -> [String: Any] in
                var person: [String: Any] = ["id": ban.user, "name": server.displayName(ban.user)]
                if let until = ban.until { person["until"] = until }
                return person
            }]
        case "mute":
            // A community's or a channel's sound; any other chat's is the server's own.
            let id = text("conversation_id")
            if let entry = mine(id) { entry.muted = bool("muted"); return [:] }
            guard let (entry, _) = entryOf(id) else { return nil }
            entry.space.sections = entry.space.sections.map { var s = $0; if s.id == id { s.is_muted = bool("muted") }; return s }
            return [:]
        case "pin", "archive":
            // A community's row is pinned and archived as a chat's; any other chat's is the server's own.
            guard let entry = mine(text("conversation_id")) else { return nil }
            if op == "pin" { entry.pinned = bool("pinned") } else { entry.archived = bool("archived"); if entry.archived { entry.pinned = false } }
            return [:]
        case "section_watch":
            if bool("watching") { watched.insert(text("conversation_id")) } else { watched.remove(text("conversation_id")) }
            return [:]
        case "read":
            let channel = text("conversation_id")
            guard let (entry, _) = entryOf(channel) else { return nil }
            let target = text("message_id").isEmpty ? server.messages.filter { $0.conversation_id == channel }.max { ChatIDs.before($0.id, $1.id) }?.id : text("message_id")
            if let target { read(entry.space.id, channel, target) }
            return [:]
        case "invite_resolve", "invite_join":
            guard InviteCode.parse(text("code")) == DemoInvite.community else { return nil }
            guard let entry = foreign["pairx_news"] ?? mine("403") else {
                return Self.error("The link is invalid: it was revoked, expired or ran out of places.", 404)
            }
            let member = mine(entry.space.id) != nil
            if op == "invite_join" {
                if !member { foreign["pairx_news"] = nil; join(entry) }
                return ["conversation_id": entry.space.id, "state": member ? "member" : "joined"]
            }
            return ["conversation_id": entry.space.id, "code": DemoInvite.community, "title": entry.space.title, "about": entry.space.about,
                    "member_count": entry.space.member_count, "requires_approval": false, "member": member, "requested": false, "kind": "community"]
        case "section_save", "section_delete", "sections_order", "section_permissions":
            guard let entry = mine(spaceID) else { return unavailable }
            guard SpaceRights.has(entry.space.rights, SpaceRights.changeInfo) else { return Self.error("Not enough rights.", 403) }
            return structure(op, entry, json)
        case "role_save", "role_delete", "roles_order":
            guard let entry = mine(spaceID) else { return unavailable }
            guard SpaceRights.has(entry.space.rights, SpaceRights.addAdmins) else { return Self.error("Not enough rights.", 403) }
            return roles(op, entry, json)
        default:
            return nil
        }
    }

    // MARK: The structure and the roles, as messaging's Spaces checks them

    private static func error(_ message: String, _ code: Int = 400) -> [String: Any] { ["error": message, "code": code] }
    private static func str(_ json: [String: Any], _ key: String) -> String {
        if let s = json[key] as? String { return s }
        if let n = json[key] as? NSNumber { return n.stringValue }
        return ""
    }
    private static func int(_ json: [String: Any], _ key: String) -> Int { (json[key] as? NSNumber)?.intValue ?? Int(str(json, key)) ?? 0 }

    /// The log of the community moved: its pages read it again.
    private func bump(_ entry: Entry) { entry.space.pts = String((Int64(entry.space.pts) ?? 0) + 1) }

    /// Channels outside any category first, then each category followed by its own, as `space_get` gives them; places counted again.
    private func arranged(_ items: [SpaceSection]) -> [SpaceSection] {
        let categories = items.filter(\.isCategory).sorted { $0.position < $1.position }.enumerated().map { i, c -> SpaceSection in var c = c; c.position = i; return c }
        let known = Set(categories.map(\.id))
        func inside(_ category: String?) -> [SpaceSection] {
            items.filter { s in !s.isCategory && (category == nil ? s.category_id.map { !known.contains($0) } ?? true : s.category_id == category) }
                .sorted { $0.position < $1.position }
                .enumerated().map { i, s -> SpaceSection in var s = s; s.position = i; s.category_id = category; s.synced = s.synced && category != nil; return s }
        }
        return inside(nil) + categories.flatMap { [$0] + inside($0.id) }
    }

    private func structure(_ op: String, _ entry: Entry, _ json: [String: Any]) -> [String: Any] {
        let s = entry.space
        switch op {
        case "section_save":
            let name = Self.str(json, "name").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 100 else { return Self.error("The name must be 1 to 100 characters.") }
            let slow = Self.int(json, "slow_mode")
            guard [0, 10, 30, 60, 300, 900, 3600].contains(slow) else { return Self.error("No such slow mode.") }
            let limit = Self.int(json, "user_limit")
            guard (0...99).contains(limit) else { return Self.error("The limit is up to 99 people.") }
            let rawTopic = Self.str(json, "topic").trimmingCharacters(in: .whitespacesAndNewlines)
            let topic = rawTopic.isEmpty ? nil : rawTopic
            let synced = (json["synced"] as? Bool) ?? false
            let sectionID = Self.str(json, "section_id")
            var saved: SpaceSection
            if sectionID.isEmpty {
                let kind = Self.str(json, "kind")
                let rawCategory = Self.str(json, "category_id")
                let category = rawCategory.isEmpty ? nil : rawCategory
                if let category, s.category(category) == nil { return Self.error("No such category.") }
                switch kind {
                case "category":
                    saved = self.category(server.nextID(), name, s.sections.filter(\.isCategory).count)
                case "text", "feed", "voice":
                    saved = SpaceSection(id: server.nextID(), type: "section", kind: kind, name: name, topic: topic,
                                         position: s.sections.filter { !$0.isCategory && $0.category_id == category }.count, category_id: category,
                                         synced: synced && category != nil, slow_mode: slow, user_limit: kind == "voice" ? limit : 0,
                                         rights: s.isOwner ? SpaceRights.all : kind == "feed" ? Self.readOnly : Self.everyone)
                default:
                    return Self.error("No such channel type.")
                }
                entry.space.sections = arranged(s.sections + [saved])
            } else {
                guard let old = s.item(sectionID) else { return Self.error("Channel not found.", 404) }
                saved = old
                saved.name = name
                if !old.isCategory {
                    saved.topic = topic; saved.slow_mode = slow; saved.user_limit = old.isVoice ? limit : 0; saved.synced = synced && old.category_id != nil
                }
                entry.space.sections = s.sections.map { $0.id == sectionID ? saved : $0 }
            }
            bump(entry)
            return Self.json(saved)
        case "section_delete":
            let id = Self.str(json, "section_id")
            guard let old = s.item(id) else { return Self.error("Channel not found.", 404) }
            let rest = s.sections.filter { $0.id != id }.map { item -> SpaceSection in
                var item = item
                if old.isCategory, item.category_id == id { item.category_id = nil; item.synced = false }
                return item
            }
            if !old.isCategory { server.messages.removeAll { $0.conversation_id == id } }
            entry.space.sections = arranged(rest)
        case "sections_order":
            let places = (json["places"] as? [[String: Any]] ?? []).map { (id: Self.str($0, "id"), category: Self.str($0, "category_id").isEmpty ? nil : Self.str($0, "category_id")) }
            guard Set(places.map(\.id)) == Set(s.sections.map(\.id)), places.count == s.sections.count else { return Self.error("Name each channel and category once.") }
            var next: [String?: Int] = [:]
            var categories = 0
            var placed: [SpaceSection] = []
            for place in places {
                guard var item = s.item(place.id) else { continue }
                if item.isCategory { item.position = categories; categories += 1 }
                else {
                    if let category = place.category, s.category(category) == nil { return Self.error("No such category.") }
                    let position = next[place.category, default: 0]
                    next[place.category] = position + 1
                    item.synced = item.synced && place.category != nil && place.category == item.category_id
                    item.category_id = place.category; item.position = position
                }
                placed.append(item)
            }
            entry.space.sections = arranged(placed)
        case "section_permissions":
            let id = Self.str(json, "section_id")
            guard let old = s.item(id) else { return Self.error("Channel not found.", 404) }
            let overrides = (json["overrides"] as? [[String: Any]] ?? []).map {
                SpaceOverride(target_kind: Self.str($0, "target_kind"), target_id: Self.str($0, "target_id"), allow: Self.int($0, "allow"), deny: Self.int($0, "deny"))
            }.filter { $0.allow != 0 || $0.deny != 0 }
            if overrides.contains(where: { ($0.allow | $0.deny) & ~SpaceRights.section != 0 || $0.allow & $0.deny != 0 }) { return Self.error("These rights can't be set on a channel.") }
            entry.space.sections = s.sections.map { item in
                guard item.id == id else { return item }
                var copy = old; copy.overrides = overrides; copy.synced = old.isCategory && old.synced; return copy
            }
        default: break
        }
        bump(entry)
        return [:]
    }

    private func roles(_ op: String, _ entry: Entry, _ json: [String: Any]) -> [String: Any] {
        let s = entry.space
        switch op {
        case "role_save":
            let permissions = Self.int(json, "permissions")
            let color = (json["color"] as? NSNumber)?.intValue
            if let color, !(0...6).contains(color) { return Self.error("No such colour.") }
            let roleID = Self.str(json, "role_id")
            let name = Self.str(json, "name").trimmingCharacters(in: .whitespacesAndNewlines)
            if roleID != s.id, name.isEmpty || name.count > 64 { return Self.error("A role name is 1 to 64 characters.") }
            let hoist = (json["hoist"] as? Bool) ?? false, mentionable = (json["mentionable"] as? Bool) ?? false
            let own = (json["self_assignable"] as? Bool) ?? false
            var saved: SpaceRole
            if roleID.isEmpty {
                saved = SpaceRole(id: server.nextID(), name: name, color: color, position: 1, permissions: permissions, hoist: hoist, mentionable: mentionable, self_assignable: own)
                entry.space.roles = ([saved] + s.roles.map { var r = $0; r.position += 1; return r }).sorted { $0.position > $1.position }
            } else if roleID == s.id {
                guard var everyone = s.everyone else { return Self.error("Role not found.", 404) }
                everyone.permissions = permissions
                saved = everyone
                entry.space.everyone = saved
            } else {
                guard var old = s.roles.first(where: { $0.id == roleID }) else { return Self.error("Role not found.", 404) }
                old.name = name; old.color = color; old.permissions = permissions; old.hoist = hoist; old.mentionable = mentionable; old.self_assignable = own
                saved = old
                entry.space.roles = s.roles.map { $0.id == roleID ? saved : $0 }
            }
            bump(entry)
            return Self.json(saved)
        case "role_delete":
            let id = Self.str(json, "role_id")
            guard id != s.id else { return Self.error("@everyone stays.") }
            guard let old = s.roles.first(where: { $0.id == id }) else { return Self.error("Role not found.", 404) }
            entry.space.roles = s.roles.filter { $0.id != id }.map { var r = $0; if r.position > old.position { r.position -= 1 }; return r }
            entry.space.my_roles = s.my_roles.filter { $0 != id }
            entry.space.sections = s.sections.map { var sec = $0; sec.overrides = sec.overrides.filter { !($0.target_kind == "role" && $0.target_id == id) }; return sec }
            for (user, roles) in entry.roles { entry.roles[user] = roles.filter { $0 != id } }
        case "roles_order":
            let ids = (json["role_ids"] as? [Any] ?? []).map { "\($0)" }
            guard ids.count == s.roles.count, Set(ids) == Set(s.roles.map(\.id)) else { return Self.error("Name each role once.") }
            entry.space.roles = ids.enumerated().compactMap { i, id in s.roles.first { $0.id == id }.map { var r = $0; r.position = ids.count - i; return r } }
        default: break
        }
        bump(entry)
        return [:]
    }

    // MARK: Inside

    private func mine(_ id: String) -> Entry? { joined.first { $0.id == id }?.entry }
    /// A community's name and people, mine or public, for an invitation sent to a chat (DemoChatServer).
    func invited(_ id: String) -> (title: String, members: [String])? {
        guard let entry = mine(id) ?? foreign.values.first(where: { $0.space.id == id }) else { return nil }
        return (entry.space.title, entry.members + (mine(id) != nil ? [me] : []))
    }
    /// How everyone in the community names someone: the nickname there, else the name.
    private func shown(_ entry: Entry, _ user: String) -> String { entry.nicknames[user] ?? server.displayName(user) }

    // MARK: - Voice rooms

    private func voiceState(_ entry: Entry, _ v: Voice) -> VoiceState {
        VoiceState(id: v.id, participants: v.people.count, people: v.people.map { VoicePerson(id: $0, name: shown(entry, $0)) })
    }
    /// The call as the gateway says it: to the page, in replies and frames.
    private func voiceJSON(_ entry: Entry, _ v: Voice, ended: Bool = false) -> [String: Any] {
        ["id": v.id, "conversation_id": v.section, "kind": "voice", "video": false, "state": ended ? "ended" : "active", "created_by": v.people.first ?? me,
         "participants": v.people.count, "people": v.people.map { ["id": $0, "name": shown(entry, $0)] }, "space_id": entry.space.id]
    }
    /// Everyone who sees the room hears of it; the last one out closes it.
    private func voiceChanged(_ entry: Entry, _ v: Voice) {
        let ended = v.people.isEmpty
        if ended { voices[v.section] = nil }
        server.push(["type": "call", "event": ended ? "ended" : "updated", "call": voiceJSON(entry, v, ended: ended)])
    }
    /// The `call_*` of a voice room; nil for the demo's other calls.
    private func call(_ op: String, _ json: [String: Any]) -> [String: Any]? {
        func text(_ key: String) -> String { (json[key] as? String) ?? (json[key] as? NSNumber)?.stringValue ?? "" }
        let voice = voices.values.first { $0.id == text("call_id") }
        let target = text("conversation_id").isEmpty ? (voice?.section ?? "") : text("conversation_id")
        guard let (entry, section) = entryOf(op == "call_move" ? (voice?.section ?? "") : target), section.isVoice else {
            return op == "call_kick" || op == "call_move" ? Self.error("Call not found.", 404) : nil
        }
        let manages = SpaceRights.has(section.rights, SpaceRights.manageCalls)
        switch op {
        case "call_start":
            guard SpaceRights.has(section.rights, SpaceRights.connect) else { return Self.error("You may not join this room.", 403) }
            let v = voices[section.id] ?? Voice("demo-voice-\(section.id)", section.id, [])
            voices[section.id] = v
            return ["call": voiceJSON(entry, v)]
        case "call_join":
            guard let v = voice else { return Self.error("The call has already ended.", 409) }
            if section.user_limit > 0, v.people.count >= section.user_limit, !v.people.contains(me), !manages { return Self.error("This room is full.", 409) }
            for other in voices.values where other !== v && other.people.contains(me) {
                other.people.removeAll { $0 == me }
                if let (place, _) = entryOf(other.section) { voiceChanged(place, other) }
            }
            if !v.people.contains(me) { v.people.append(me) }
            voiceChanged(entry, v)
            return ["url": "demo://calls", "token": "demo:\(v.id)", "identity": "\(me):demo"]
        case "call_get":
            // How the room stands, for an app coming back into it after a drop.
            guard let v = voice else { return Self.error("Call not found.", 404) }
            return ["call": voiceJSON(entry, v)]
        case "call_leave":
            if let v = voice, v.people.contains(me) { v.people.removeAll { $0 == me }; voiceChanged(entry, v) }
            return [:]
        case "call_mute":
            return manages ? [:] : Self.error("No access to this call.", 403)
        case "call_kick", "call_move":
            guard manages else { return Self.error("Not enough rights.", 403) }
            guard let v = voice else { return Self.error("The call has already ended.", 409) }
            let person = text("user_id")
            guard v.people.contains(person) else { return Self.error("Call not found.", 404) }
            if op == "call_move" {
                guard let there = entry.space.section(text("conversation_id")), there.isVoice else { return Self.error("Not enough rights.", 403) }
                let room = voices[there.id] ?? Voice("demo-voice-\(there.id)", there.id, [])
                if there.user_limit > 0, room.people.count >= there.user_limit { return Self.error("This room is full.", 409) }
                voices[there.id] = room
                room.people.append(person)
                voiceChanged(entry, room)
            }
            v.people.removeAll { $0 == person }
            voiceChanged(entry, v)
            return [:]
        case "call_app":
            guard let v = voice else { return Self.error("The call has already ended.", 409) }
            return ["call": voiceJSON(entry, v)]
        default:
            return Self.error("Unknown operation.")
        }
    }
    private func top(_ entry: Entry, _ user: String) -> Int {
        user == entry.space.owner_id ? Int.max : (entry.roles[user] ?? []).compactMap { r in entry.space.roles.first { $0.id == r }?.position }.max() ?? 0
    }
    private func taken(_ name: String) -> Bool { joined.contains { $0.entry.space.public_name == name } || foreign[name] != nil }

    private func join(_ entry: Entry) {
        entry.members.append(me)
        entry.space.member_count += 1
        joined.insert((entry.space.id, entry), at: 0)
        // As a new member: everything before is read, as Discord opens a server.
        for section in entry.space.sections where !section.isCategory {
            if let last = server.messages.filter({ $0.conversation_id == section.id }).max(by: { ChatIDs.before($0.id, $1.id) }) { read(entry.space.id, section.id, last.id) }
        }
    }

    private func preview(_ entry: Entry, member: Bool) -> [String: Any] {
        // As the gateway tells a newcomer: the chats and rooms by category, how many are on, how many are in each room.
        let shown = view(entry)
        let sections = SpaceLayout.groups(shown).flatMap { group in
            group.sections.map { SpacePreviewSection(id: $0.id, kind: $0.kind ?? "text", name: $0.name, category: group.category?.name, voice_people: $0.call?.participants ?? 0) }
        }
        return Self.json(SpacePreview(space_id: entry.space.id, kind: entry.space.kind, title: entry.space.title, about: entry.space.about, photo: entry.space.photo,
                                      public_name: entry.space.public_name ?? "", member_count: entry.space.member_count, member: member,
                                      sections: sections, online: shown.online))
    }

    /// A new message of a channel: whole to a socket that shows it, else a hint, as the gateway delivers.
    private func delivered(_ space: String, _ message: Message, mention: Bool) {
        if watched.contains(message.conversation_id) {
            server.push(["type": "changed", "event": "message", "conversation_id": message.conversation_id, "message": Self.json(message)])
        } else {
            server.push(["type": "changed", "event": "space", "space_id": space, "conversation_id": message.conversation_id, "message_id": message.id, "mention": mention])
        }
    }

    private func entryOf(_ section: String) -> (Entry, SpaceSection)? {
        for entry in joined.map(\.entry) + Array(foreign.values) { if let s = entry.space.section(section) { return (entry, s) } }
        return nil
    }

    /// The community as I see it: each channel's last message and my unread mentions in it, counted from the messages.
    private func view(_ entry: Entry) -> Space {
        var s = entry.space
        s.is_muted = entry.muted
        s.member_count = max(s.member_count, entry.members.count)
        s.roles = s.roles.map { role in var role = role; role.member_count = entry.roles.values.filter { $0.contains(role.id) }.count; return role }
        s.default_notify = s.member_count <= 100 ? "all" : "mentions"
        s.sections = s.sections.map { section in
            guard !section.isCategory else { return section }
            var copy = section
            let own = server.messages.filter { $0.conversation_id == section.id }
            // A member's name stays with the right given to them, whoever of the people is loaded.
            copy.overrides = section.overrides.map { rule in
                var rule = rule
                if rule.target_kind != "role" { rule.name = shown(entry, rule.target_id) }
                return rule
            }
            copy.last_id = own.max { ChatIDs.before($0.id, $1.id) }?.id
            let cursor = section.read_id
            copy.unread_mentions = own.filter { m in (m.mentions ?? []).contains { $0.user_id == me } && (cursor.map { ChatIDs.before($0, m.id) } ?? true) }.count
            copy.unread_count = copy.isVoice ? 0 : min(1000, own.filter { m in m.sender_id != me && m.service == nil && (cursor.map { ChatIDs.before($0, m.id) } ?? true) }.count)
            copy.call = voices[section.id].flatMap { $0.people.isEmpty ? nil : voiceState(entry, $0) }
            // Its last message for the page, as the gateway words it.
            if let last = own.max(by: { ChatIDs.before($0.id, $1.id) }), last.service == nil {
                copy.last_text = listPreview(last); copy.last_sender_id = last.sender_id
                copy.last_sender_name = shown(entry, last.sender_id); copy.last_at = last.created_at
            }
            return copy
        }
        // The demonstration's people are always somewhere: a hundredth of a large community, a few of a small one.
        s.online = max(1, min(entry.members.count, s.member_count / 100))
        return s
    }

    private func read(_ space: String, _ section: String, _ upTo: String) {
        guard let entry = mine(space) ?? foreign.values.first(where: { $0.space.id == space }) else { return }
        entry.space.sections = entry.space.sections.map { item in
            guard item.id == section else { return item }
            var copy = item
            if item.read_id.map({ ChatIDs.before($0, upTo) }) ?? true { copy.read_id = upTo }
            return copy
        }
    }

    private func say(_ id: Int, _ section: String, _ sender: String, _ text: String, _ at: Double, mentionsMe: Bool = false) {
        var message = Message(id: String(id), conversation_id: section, sender_id: sender, text: text, created_at: at)
        if mentionsMe { message.mentions = [Mention(user_id: me, offset: 0, length: 6)] }
        server.messages.append(message)
    }

    private func category(_ id: String, _ title: String, _ position: Int) -> SpaceSection {
        SpaceSection(id: id, type: "category", kind: nil, name: title, position: position)
    }
    private func section(_ id: String, _ kind: String, _ title: String, _ position: Int, _ category: String, _ topic: String? = nil) -> SpaceSection {
        SpaceSection(id: id, type: "section", kind: kind, name: title, topic: topic, position: position, category_id: category, synced: true)
    }

    /// A community seen by its owner (all rights) or by a member (the default «@все», announcements read-only).
    private func community(_ id: String, _ title: String, _ about: String, _ publicName: String?, _ owner: String, _ count: Int, _ sections: [SpaceSection],
                           _ roles: [SpaceRole] = []) -> Entry {
        let mine = owner == me
        let placed = sections.map { s -> SpaceSection in
            guard !s.isCategory else { return s }
            var s = s; s.rights = mine ? SpaceRights.all : s.isFeed ? Self.readOnly : Self.everyone; return s
        }
        return Entry(Space(id: id, title: title, about: about, public_name: publicName, owner_id: owner, member_count: count, pts: "1", role: mine ? "owner" : "member",
                           rights: mine ? SpaceRights.all : Self.everyone, roles: roles,
                           everyone: SpaceRole(id: id, name: "@everyone", color: nil, position: 0, permissions: Self.everyone), sections: placed))
    }

    /// A template's categories and channels, as the server makes them (messaging `Spaces.TEMPLATES`).
    private func layout(_ template: String) -> [SpaceSection] {
        let text: [(String, String)]
        switch template {
        case "community": text = [("feed", "news"), ("text", "general"), ("text", "introductions")]
        case "games": text = [("feed", "news"), ("text", "general"), ("text", "looking-for-group"), ("text", "clips")]
        case "friends": text = [("text", "general"), ("text", "memes")]
        default: text = [("text", "general")]
        }
        let voice: [(String, String)]
        switch template {
        case "community": voice = [("voice", "General")]
        case "games": voice = [("voice", "Lobby"), ("voice", "Squad 1"), ("voice", "Squad 2")]
        case "friends": voice = [("voice", "Hangout")]
        default: voice = []
        }
        var groups = [("Text channels", text)]
        if !voice.isEmpty { groups.append(("Voice rooms", voice)) }
        var out: [SpaceSection] = []
        for (i, group) in groups.enumerated() {
            let categoryID = server.nextID()
            out.append(category(categoryID, group.0, i))
            for (j, item) in group.1.enumerated() { out.append(section(server.nextID(), item.0, item.1, j, categoryID)) }
        }
        return out
    }

    /// The JSON the gateway would send: the model's own encoding.
    static func json<T: Encodable>(_ value: T) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(value))) as? [String: Any] ?? [:]
    }
}
