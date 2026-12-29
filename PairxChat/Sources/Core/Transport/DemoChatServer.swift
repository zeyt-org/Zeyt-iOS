import Foundation

public enum DemoScenario: String, Sendable { case data, empty, error }

/// A real tiny JPEG keeps the demo gallery previewable without a dangling media id.
public let demoPhotoBase64 = "/9j/4AAQSkZJRgABAgAAAQABAAD//gAQTGF2YzYyLjExLjEwMAD/2wBDAAgEBAQEBAUFBQUFBQYGBgYGBgYGBgYGBgYHBwcICAgHBwcGBgcHCAgICAkJCQgICAgJCQoKCgwMCwsODg4RERT/xABNAAEBAAAAAAAAAAAAAAAAAAAABAEBAQEAAAAAAAAAAAAAAAAAAAUGEAEAAAAAAAAAAAAAAAAAAAAAEQEAAAAAAAAAAAAAAAAAAAAA/8AAEQgAIAAgAwEiAAIRAAMRAP/aAAwDAQACEQMRAD8AlAaZHAAAAAAf/9k="
public let demoPhotoID = "00000000-0000-4000-8000-000000000904"
public let demoSelfID = "101"

/// The demonstration's in-memory server (port of src/chat/preview.ts): fixtures for the App Review login and the
/// DEV preview, every op the client uses, replies after 30 ms, the peer reads a sent message after 1.5 s.
/// Nothing here touches the network or the disk.
@MainActor public final class DemoChatServer {
    public struct Frame: Equatable { public let delay: TimeInterval; public let json: [String: Any]
        public static func == (l: Frame, r: Frame) -> Bool { l.delay == r.delay && NSDictionary(dictionary: l.json).isEqual(to: r.json) } }
    public let empty: Bool
    public private(set) var people: [Person]
    public private(set) var conversations: [Conversation]
    public internal(set) var messages: [Message]
    public private(set) var folders: [ChatFolder]
    private var sent: [String: Message] = [:]
    private var next = 1000
    /// Group chats of the demonstration: members and their roles, the owner first.
    private var groupMembers: [String: [(id: String, role: String)]] = [:]
    /// A group's photo: the id of the demo photo it was set from.
    private var groupPhotos: [String: String] = [:]
    /// What the demo groups keep besides members: bans, admins' rights, description, members' rights, history.
    private var groupBans: [String: [String]] = [:]
    /// Invite links and join requests. The demonstration group has two requests waiting, and
    /// `DemoInvite.foreign` opens a group the reader is not in.
    private var invites: [String: [InviteLink]] = [:]
    private var joinRequests: [String: [JoinRequestItem]] = [:]
    /// Polls with their right answer, author and votes; messages carry them as the reader sees them.
    private var demoPolls: [String: (poll: Poll, correct: Int?, author: String, votes: [String: Set<Int>])] = [:]
    /// Threads of the communities' chats, by their root.
    private var demoThreads: [String: ThreadInfo] = [:]
    /// Pinned messages per chat, newest first; `onlyMe` pins in a personal dialog.
    private var demoPins: [String: [(id: String, onlyMe: Bool)]] = [:]
    /// Personal restrictions: what each member keeps, and until when (Unix seconds).
    private var restrictions: [String: [String: (keeps: Int, until: Int?)]] = [:]
    private var adminRights: [String: [String: Int]] = [:]
    private var appointedByMe: Set<String> = []
    private var groupAbout: [String: String] = [:]
    private var groupMemberRights: [String: Int] = [:]
    private var groupHistory: [String: Bool] = [:]
    /// «Кто может мне звонить».
    private var callPrivacy = "everyone"
    /// Scheduled messages of the demonstration, as the server keeps them, by their `client_message_id`.
    private var demoScheduled: [(key: String, item: ScheduledMessage)] = []
    /// The message of the chat that waits for the code, and what it says once the person goes on (ChatStore.demoKeys).
    static let held = (conversation: "203", entry: "demo-held", sender: "104", text: "New phone, finally! Same number 📱")
    public var emit: ((Frame) -> Void)?
    /// Communities: theirs are the channels' cursors; the channels' messages are kept here.
    private var spaces: DemoSpaces!
    private var stickerSets: DemoStickerSets!
    /// The demonstration's bots (DemoBots.swift): their inline answers by query, for `send.via_bot`.
    let bots: Bool
    private var inlineAnswers: [String: [[String: Any]]] = [:]
    /// The bots this person let be asked inline (`bot_consent`), as the server keeps them.
    private var botConsents: Set<String> = []

    /// `group`: also a study group; the tests of personal dialogs keep the five dialogs they know.
    /// `calls`: the chats also hold records of calls, as the app's demonstration shows.
    /// `keyHold`: Ethan was verified and his key changed: his chat waits for the code.
    public init(empty: Bool, now: Date = Date(), group: Bool = false, calls: Bool = false, bots: Bool = false, keyHold: Bool = false) {
        self.empty = empty
        self.bots = bots && !empty
        // New messages come after the bots' chats' own (DemoBots, 3870–3882): a chat is ordered by id.
        if self.bots { next = 4000 }
        let now = floor(now.timeIntervalSince1970), minute = 60.0, hour = 3600.0, day = 86400.0
        // The last two have no dialog yet: only the username search finds them, and Mark hides his name.
        let people = [Person(id: "102", name: "Adam", username: "adam"), Person(id: "103", name: "John", username: "john"),
                      Person(id: "104", name: "Ethan", username: "ethan"), Person(id: "105", name: "Noah", username: "noah"),
                      Person(id: "106", name: "Lucas"), Person(id: "107", name: "Ryan", username: "rdev"),
                      Person(id: "108", name: "@mark", username: "mark")]
        self.people = people + (bots && !empty ? DemoBots.people : [])
        func chat(_ id: String, _ peer: Int, _ configure: (inout Conversation) -> Void = { _ in }) -> Conversation {
            var c = Conversation(id: id, peer_id: people[peer].id, name: people[peer].name, is_pinned: false, is_muted: false, is_archived: false, marked_unread: false)
            c.username = people[peer].username
            // The demonstration's one-way contacts: Adam, John, Ethan.
            let contact = ["102", "103", "104"].contains(people[peer].id)
            c.is_contact = contact
            c.is_friend = contact
            c.public_name = people[peer].name
            // Their accounts, as the contacts list (FriendsDemo) and `person` know them.
            c.mobile_account_id = ["102": "demo-1", "103": "demo-2", "104": "demo-3", "105": "demo-5", "107": "demo-4"][people[peer].id]
            configure(&c); return c
        }
        // Every state the list can show: pinned, muted, archived and marked unread.
        // Read cursors match the unread counts; in 202 the peer lags behind, so the newest own messages keep a single check.
        // Adam has an app open: «в приложении «…»» where «в сети» is shown — the first official app of the build, when it has one.
        let adamApp = DemoAppsCatalog.official.first.map { AppActivity(app_id: $0.id, name: $0.manifest.name, since: now - 5 * minute) }
        conversations = empty ? [] : [chat("201", 0) { $0.unread = 2; $0.is_pinned = true; $0.read_id = "902"; $0.peer_read_id = "904"; $0.peer_online = true; $0.peer_activity = adamApp },
                                      chat("202", 1) { $0.read_id = "739"; $0.peer_read_id = "735"; $0.peer_online = false; $0.peer_seen_at = (Date().timeIntervalSince1970 - 3 * 3600).rounded() },
                                      chat("203", 2) { $0.unread = 3; $0.is_muted = true; $0.read_id = "801"; $0.peer_read_id = "804" },
                                      chat("204", 3) { $0.unread = 1; $0.is_archived = true; $0.read_id = "820"; $0.peer_read_id = "821" },
                                      chat("205", 4) { $0.marked_unread = true; $0.read_id = "841"; $0.peer_read_id = "841" }]
        // The app's demonstration shows a protected chat: Adam's, since today's first
        // message — the lock in the header, the line where protection begins, «Защищено с …» in his profile. The demo
        // holds no keys: its messages are the demo's own.
        if !empty && calls, let adam = conversations.firstIndex(where: { $0.id == "201" }) {
            conversations[adam].e2ee_since = "900"; conversations[adam].e2ee_at = now - 3 * hour
            conversations[adam].name = "Adam (Design)"; conversations[adam].public_name = "Adam"
        }
        if !empty && keyHold, let ethan = conversations.firstIndex(where: { $0.id == Self.held.conversation }) {
            conversations[ethan].e2ee_since = "800"; conversations[ethan].e2ee_at = now - 3 * hour
        }
        if !empty && calls {
            // A pending incoming message request from someone not in contacts (shown in «Запросы» at the top of the chat list).
            var req = chat("207", 6) {
                $0.is_request = true
                $0.is_contact = false
                $0.is_friend = false
                $0.unread = 2
                $0.public_name = nil
            }
            req.mobile_account_id = "demo-6"
            conversations.append(req)
        }
        // A group of friends: I am an admin there, John its owner.
        if !empty && group {
            var group = Conversation(id: "206", peer_id: "", name: Self.groupTitle, unread: 2, is_pinned: false, is_muted: false, is_archived: false, marked_unread: false)
            group.kind = "group"; group.role = "admin"; group.rights = GroupRights.memberMask | GroupRights.deleteMessages | GroupRights.ban | GroupRights.manageCalls
            group.read_id = "862"; group.peer_read_id = "863"
            conversations.append(group)
            groupMembers["206"] = [("103", "owner"), (demoSelfID, "admin"), ("102", "member"), ("104", "member"), ("106", "member")]
            let asked = Date().timeIntervalSince1970
            joinRequests["206"] = [JoinRequestItem(id: "107", name: "Ryan", requested_at: asked - 600),
                                   JoinRequestItem(id: "105", name: "Noah", requested_at: asked - 3600)]
        }
        var messages: [Message] = []
        func say(_ id: Int, _ conversation: String, _ sender: String, _ text: String, _ at: Double) {
            messages.append(Message(id: String(id), conversation_id: conversation, sender_id: sender, text: text, created_at: at))
        }
        func photo(_ id: Int, _ conversation: String, _ sender: String, _ picture: DemoPhoto, _ caption: String, _ at: Double) {
            messages.append(Message(id: String(id), conversation_id: conversation, sender_id: sender, text: caption, created_at: at, photo_id: picture.id, photo: picture.metadata))
        }
        // The records of calls: a service message from whoever called.
        func call(_ id: Int, _ conversation: String, _ caller: String, _ at: Double, video: Bool = false, reason: String, duration: Int? = nil, group: Bool? = nil) {
            guard calls else { return }
            messages.append(Message(id: String(id), conversation_id: conversation, sender_id: caller, text: "", created_at: at,
                                    service: ServiceAction(type: "call", call: CallRecord(id: "demo-record-\(id)", video: video, reason: reason, duration: duration, group: group))))
        }
        if !empty {
            // A weekend in the mountains, with the photo of where they go.
            // A call more people were added to: one row of the calls tab, named by its people.
            call(898, "201", "101", now - 26 * hour, reason: "hangup", duration: 754, group: true)
            call(899, "201", "102", now - 6.5 * hour, video: true, reason: "missed")
            call(900, "201", "101", now - 5.5 * hour, reason: "hangup", duration: 312)
            say(901, "201", "102", "Are we still on for Saturday? 🏔", now - 2 * hour)
            say(902, "201", "101", "Yes! Leaving at 8, I'll drive 👌", now - 2 * hour + 2 * minute)
            say(903, "201", "102", "Perfect. Look where we're going", now - 25 * minute)
            photo(904, "201", "102", .lake, "", now - 20 * minute)
            // A long history with repeated words for in-chat and global search.
            let work = ["Did you build the release yet?", "Not yet, the release notes aren't ready", "When is the design review?", "At 3 pm, in the big room",
               "Can you send me the mockups?", "Here you go, the new onboarding is in there", "Thanks! Is QA in today?", "Only until lunch",
               "Then we ship the release tomorrow", "Deal 👍"]
            for i in 0..<40 { say(700 + i, "202", i % 2 == 1 ? "101" : "103", work[i % work.count], now - 3 * day + Double(i) * 1700) }
            // Two missed calls in a row: one row «(2)» in the calls tab.
            call(741, "202", "103", now - 5 * hour, reason: "missed")
            call(742, "202", "103", now - 4.5 * hour, reason: "missed")
            let split = ["Who takes the API docs?", "I can, but someone has to do the tests", "I'll take the tests", "Great, then we sync on Friday"]
            for (i, text) in split.enumerated() {
                say(801 + i, "203", i == 1 ? "101" : "104", text, now - 3 * hour + Double(i) * 5 * minute)
            }
            call(805, "203", "101", now - 2 * hour, video: true, reason: "missed")
            say(820, "204", "105", "Friday's concert tickets are on me 🎟", now - 2 * day)
            say(821, "204", "105", "Still on for 7 pm?", now - 2 * day + hour)
            // Formatting (`entities`), as the composer's «Форматирование» sends it.
            let time = "6:45", door = "at the entrance", site = "on the website"
            say(822, "204", "101", "Still on! Meet at \(time) \(door), door code 4815. The venue's rules are \(site).", now - 2 * day + 2 * hour)
            messages[messages.count - 1].entities = Self.runs(in: messages[messages.count - 1].text, [
                ("bold", time, nil), ("italic", door, nil), ("spoiler", "4815", nil), ("text_link", site, "https://zeyt.org"),
            ])
            // A link with its card (`link_preview`).
            say(823, "204", "105", "Here's the line-up: https://zeyt.org/events", now - 2 * day + 3 * hour)
            messages[messages.count - 1].link_preview = Self.card("https://zeyt.org/events")
            photo(824, "204", "105", .concert, "Last year was 🔥", now - 2 * day + 4 * hour)
            // A document to download and open (DemoFile): the evening's programme.
            messages.append(Message(id: "825", conversation_id: "204", sender_id: "105", text: "", created_at: now - 2 * day + 5 * hour))
            messages[messages.count - 1].media = MediaAttachment(id: DemoFile.id, kind: .file, name: DemoFile.name, size: Int64(DemoFile.pdf.count))
            // A video to play in the gallery beside the photo (DemoClip), where the app carries it.
            if let video = DemoClip.data {
                messages.append(Message(id: "826", conversation_id: "204", sender_id: "105", text: "The encore last year", created_at: now - 2 * day + 6 * hour))
                messages[messages.count - 1].media = MediaAttachment(id: DemoClip.id, kind: .video, name: DemoClip.name, size: Int64(video.count), metadata: DemoClip.metadata)
            }
            // An invite to a group the reader is not in: tapping it shows the group and «Вступить».
            say(839, "205", "106", "Here's the invite to our photo club: \(InviteCode.url(DemoInvite.foreign))", now - day - 3 * hour)
            say(840, "205", "101", "Will you send the photos from the trip?", now - day - 2 * hour)
            say(841, "205", "106", "Sure, tonight", now - day - hour)
            call(842, "205", "106", now - 20 * hour, reason: "declined")
            // A game on two with its live card: the friend gave me the first
            // move, in the first of the official apps this build bundles (DemoOfficialApps), when it has one.
            if let game = DemoAppsCatalog.official.first {
                say(843, "205", "106", game.manifest.name, now - 19 * hour)
                messages[messages.count - 1].app = AppRef(id: game.id, name: game.manifest.name,
                                                          card: AppCard(text: "New game", your_turn: true, updated_at: (now - 19 * hour).rounded()))
            }
            if group { messages.append(Message(id: "860", conversation_id: "206", sender_id: "103", text: "", created_at: now - 2 * day, service: ServiceAction(type: "create", title: Self.groupTitle, users: ["101", "102", "104", "106"])))
            say(861, "206", "102", "Who's bringing the speaker on Saturday?", now - 5 * hour)
            say(862, "206", "104", "Me, I'll be there by 3", now - 4 * hour)
            say(863, "206", "101", "Me too", now - 3 * hour)
            photo(864, "206", "106", .pizza, "Daniel, can you book a table? This place is great", now - 2 * hour)
            messages[messages.count - 1].mentions = [Mention(user_id: demoSelfID, offset: 0, length: 6)]
            say(865, "206", "103", "Adam, you had their number, right?", now - hour)
            // «Совместная работа»: links of «Файлы» alone, drawn as cards — a folder I own,
            // an invitation not answered yet, and a share this person has no access to.
            say(877, "206", demoSelfID, "https://\(Brand.site)/f/\(FilesShareDemo.mine)/0-0", now - 50 * minute)
            say(878, "206", "102", "https://\(Brand.site)/f/\(FilesShareDemo.trip)/0-0", now - 40 * minute)
            say(879, "206", "104", "https://\(Brand.site)/f/0d5e3c1a-0000-4000-8000-0000000000ff/0-0", now - 30 * minute)
            // The video chat that is going on (CallCenter's demo): its start in the group's history.
            if calls { messages.append(Message(id: "866", conversation_id: "206", sender_id: "103", text: "", created_at: now - 10 * minute,
                                    service: ServiceAction(type: "video_chat", call: CallRecord(id: "demo-group-call", video: true)))) } }
            if calls {
                say(890, "207", "108", "Hi! Found your profile via the design meetup.", now - 40 * minute)
                say(891, "207", "108", "Mind if I send over the slides?", now - 38 * minute)
            }
        }
        // Reactions in the group: a few with their people's faces, and one too many for them.
        if group {
            for (id, reactions) in [("862", [Reaction(emoji: "👍", count: 2, me: true), Reaction(emoji: "🔥", count: 1, me: false)]),
                                    ("864", [Reaction(emoji: "❤️", count: 4, me: false)])] {
                if let index = messages.firstIndex(where: { $0.id == id }) { messages[index].reactions = reactions }
            }
        }
        self.messages = messages + (self.bots ? DemoBots.messages(now: now) : [])
        if self.bots { conversations += DemoBots.conversations(now: now) }
        folders = empty ? [] : [ChatFolder(id: "301", name: "Work", conversation_ids: ["202", "203"], exclude_muted: false, exclude_read: false)]
        spaces = DemoSpaces(server: self, now: now, empty: empty)
        stickerSets = DemoStickerSets(empty: empty)
        // An invitation from Ethan to the public community I am not in: «Вступить» or «Закрыть».
        if !empty, let news = spaces.invited("403") {
            var invitation = Message(id: "806", conversation_id: "203", sender_id: "104", text: Self.inviteText(news.title, InviteCode.url(DemoInvite.community)),
                                     created_at: now - 90 * minute)
            invitation.invite = SpaceInviteInfo(space_id: "403", code: DemoInvite.community, title: news.title, recipient_id: demoSelfID)
            self.messages.append(invitation)
        }
        // His newest one waits for the code to be compared: the server gives it as a block, with no words.
        if !empty && keyHold {
            var held = Message(id: "807", conversation_id: Self.held.conversation, sender_id: Self.held.sender, text: "", created_at: now - 80 * minute)
            held.sealed = SealedBlock(block: "", group_id: "", entry_id: Self.held.entry)
            self.messages.append(held)
        }
        // Someone's sticker from a set I have not added: a tap opens its sheet.
        if group, let cat = stickerSets.catSticker {
            var sticker = Message(id: "867", conversation_id: "206", sender_id: "104", text: cat.emoji, created_at: now - 5 * minute)
            sticker.sticker = cat
            self.messages.append(sticker)
        }
        previews()
    }

    /// The words of an invitation to a community, as the gateway writes them (`invite_message`).
    static func inviteText(_ title: String, _ url: String) -> String { "Join the community «\(title)» on Zeyt: \(url)" }

    /// The friends' group of the demonstration.
    static var groupTitle: String { "Weekend crew" }

    /// A new id, as the server's snowflakes grow.
    func nextID() -> String { next += 1; return String(next) }
    /// How the demonstration names someone.
    func displayName(_ id: String) -> String { name(id) }
    /// A frame of the server's own (an event), after the usual delay.
    func push(_ json: [String: Any]) { send(json) }

    /// The demo's people of a reaction, newest first: me when it is mine, then members of the chat, the same ones each time.
    private func reactors(of m: Message, _ reaction: Reaction) -> [String] {
        let members = (groupMembers[m.conversation_id]?.map(\.id) ?? people.map(\.id)).filter { $0 != demoSelfID }
        guard !members.isEmpty else { return reaction.me ? [demoSelfID] : [] }
        let start = abs(reaction.emoji.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }) % members.count
        let others = (0..<max(0, reaction.count - (reaction.me ? 1 : 0))).map { members[(start + $0) % members.count] }
        return (reaction.me ? [demoSelfID] : []) + others
    }
    private func name(_ id: String) -> String { id == demoSelfID ? "You" : people.first { $0.id == id }?.name ?? "User" }
    /// What a forward copies of its source, as the server does (messaging `send_once`): the author and the words, and the
    /// photo, file, sticker, app, poll, link card and shared story. One `send` or a selection (`forward_messages`) alike.
    private func forwardCopy(_ copy: inout Message, of source: Message) {
        copy.forward_sender_name = source.forward_sender_name ?? name(source.sender_id)
        copy.forward_text = source.forward_text ?? source.text
        copy.forward_entities = source.forward_text != nil ? source.forward_entities : source.entities
        copy.photo_id = source.photo_id; copy.photo = source.photo; copy.media = source.media
        copy.app = source.app; copy.poll = source.poll; copy.link_preview = source.link_preview
        if source.story?.kind == "share" { copy.story = source.story }
        if let sticker = source.sticker { copy.sticker = sticker; copy.text = sticker.emoji; copy.forward_text = nil }
    }
    /// The server's refusals of a forward (messaging `poll_forwardable`): a poll goes to a group, and only an anonymous one.
    private func forwardRefusal(_ source: Message, to conversation: String) -> String? {
        guard let poll = source.poll else { return nil }
        if groupMembers[conversation] == nil { return "Polls can only be sent to groups." }
        if !poll.anonymous { return "A poll that shows who voted can’t be forwarded." }
        return nil
    }
    private func enriched(_ m: Message) -> Message {
        var m = m
        m.thread = m.thread_id == nil ? demoThreads[m.id] : nil
        // A post of announcements: views, as if a few hundred read it.
        if m.thread_id == nil, m.service == nil, spaces.isFeed(m.conversation_id) { m.views = 120 + (Int(m.id.suffix(3)) ?? 0) % 900 }
        // A poll as this reader sees it: votes once they voted or it closed.
        if let pollID = m.poll?.id, let state = demoPolls[pollID] {
            var poll = state.poll
            let mine = state.votes[demoSelfID] ?? []
            poll.voted = !mine.isEmpty
            poll.results_visible = poll.voted || poll.closed
            poll.total_voters = state.votes.count
            poll.can_close = !poll.closed && state.author == demoSelfID
            poll.options = poll.options.enumerated().map { index, option in
                Poll.Option(text: option.text, voters: poll.results_visible ? state.votes.values.filter { $0.contains(index) }.count : 0,
                            chosen: mine.contains(index), correct: poll.results_visible && state.correct == index)
            }
            if !poll.results_visible { poll.explanation = nil }
            m.poll = poll
        }
        var copy = m
        if groupMembers[m.conversation_id] != nil || spaces.isSection(m.conversation_id) {
            if m.sender_id != demoSelfID { copy.sender_name = name(m.sender_id) }
            copy.service = named(m.service)
            // Who put each reaction, as the server names the latest three.
            copy.reactions = m.reactions?.map { reaction in
                var named = reaction
                named.recent = Array(reactors(of: m, reaction).prefix(3)).map { ReactionPerson(id: $0, name: name($0)) }
                return named
            }
        }
        // A reply to another chat shows what its sender saw; a quote, while the message is there.
        if let kept = m.reply_preview, kept.conversation_id != nil { copy.reply_preview = kept }
        else if let reply = messages.first(where: { $0.id == m.reply_to_id }) {
            copy.reply_preview = m.reply_preview?.quote == true ? m.reply_preview : QuotePreview(id: reply.id, sender_name: name(reply.sender_id), text: messageText(reply))
        }
        else { copy.reply_preview = nil }
        return copy
    }
    /// What a reply keeps, as the server: the quote, found in the message's text with
    /// its formatting, and for a message of another chat the author, the chat's name and the quote or the beginning.
    private func keepReply(_ created: inout Message, _ json: [String: Any]) -> String? {
        let elsewhere = text(json["reply_to_conversation_id"]), quote = json["quote"] as? [String: Any]
        guard let replyID = created.reply_to_id else { return quote == nil && elsewhere.isEmpty ? nil : "A quote and the reply's chat come with a reply." }
        guard let source = messages.first(where: { $0.id == replyID }), source.conversation_id == (elsewhere.isEmpty ? created.conversation_id : elsewhere) else {
            return "The message is unavailable."
        }
        guard quote != nil || !elsewhere.isEmpty else { return nil }
        let body = source.text.isEmpty ? (source.forward_text ?? "") : source.text
        let units = Array(body.utf16)
        var words: String?, offset = 0
        if let quote {
            let wanted = Array(text(quote["text"]).utf16), at = (quote["offset"] as? Int) ?? -1
            func matches(_ i: Int) -> Bool { i >= 0 && i + wanted.count <= units.count && Array(units[i..<(i + wanted.count)]) == wanted }
            guard (1...1024).contains(wanted.count), let found = matches(at) ? at : (0...max(0, units.count - wanted.count)).first(where: matches) else {
                return "The quote is not in the message."
            }
            words = text(quote["text"]); offset = found
        }
        let shown = words ?? String(decoding: units.prefix(200), as: UTF16.self)
        let runs = ((source.text.isEmpty ? source.forward_entities : source.entities) ?? []).compactMap { run -> TextEntity? in
            let start = max(run.offset, offset), end = min(run.offset + run.length, offset + shown.utf16.count)
            return end > start ? TextEntity(type: run.type, offset: start - offset, length: end - start, url: run.url, language: run.language) : nil
        }
        let chat = conversations.first { $0.id == source.conversation_id }
        created.reply_preview = QuotePreview(id: source.id, sender_name: name(source.sender_id), text: shown.isEmpty ? messageText(source) : shown,
                                             entities: runs.isEmpty ? nil : runs, quote: words != nil ? true : nil, quote_offset: words != nil ? offset : nil,
                                             conversation_id: elsewhere.isEmpty ? nil : elsewhere,
                                             conversation_name: elsewhere.isEmpty ? nil : chat?.is_saved == true ? "Notes" : chat?.name)
        return nil
    }
    /// Mentions of me after my read cursor, as the server counts them.
    private func unreadMentions(_ conversation: String) -> Int {
        let cursor = conversations.first { $0.id == conversation }?.read_id
        return messages.filter { m in
            m.conversation_id == conversation && (m.mentions ?? []).contains { $0.user_id == demoSelfID } && (cursor.map { ChatIDs.before($0, m.id) } ?? true)
        }.count
    }
    /// The server names the people a service message is about.
    private func named(_ service: ServiceAction?) -> ServiceAction? {
        guard var service else { return nil }
        let ids = (service.users ?? []) + [service.user].compactMap { $0 }
        service.names = Dictionary(ids.filter { $0 != demoSelfID }.map { ($0, name($0)) }, uniquingKeysWith: { a, _ in a })
        return service
    }
    /// A moment after my first message in another chat, John names me in the group: the demonstration's in-app banner
    /// (InAppNotice.swift), which a real server's chats give whenever someone writes.
    private var mentioned = false
    private func mentionLater(after conversation: String) {
        guard !mentioned, conversation != "206", conversations.contains(where: { $0.id == "206" }) else { return }
        mentioned = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, let index = self.conversations.firstIndex(where: { $0.id == "206" }) else { return }
            let handle = "@" + DemoText.selfName
            var message = Message(id: self.nextID(), conversation_id: "206", sender_id: "103", text: handle + ", are you coming tonight?",
                                  created_at: Date().timeIntervalSince1970.rounded())
            message.sender_name = self.name("103")
            message.mentions = [Mention(user_id: demoSelfID, offset: 0, length: handle.utf16.count)]
            self.messages.append(message)
            self.conversations[index].unread += 1
            self.previews()
            self.changed(["event": "message", "conversation_id": "206", "message_id": message.id, "message": self.encode(self.enriched(message))])
            // A moment later John calls me into the group's video chat.
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            let call: [String: Any] = ["id": "demo-group-call", "conversation_id": "206", "kind": "group", "video": true, "state": "active", "created_by": "103",
                                       "participants": 3, "started_at": Date().timeIntervalSince1970 - 600]
            self.send(["type": "call", "event": "invited", "call": call, "from": "103", "from_name": self.name("103")])
        }
    }
    /// The rows' lines and pinned bars worded again from their messages.
    private func reword() {
        previews()
        for index in conversations.indices {
            guard let pinned = conversations[index].pinned, let message = messages.first(where: { $0.id == pinned.id }) else { continue }
            conversations[index].pinned?.text = messageText(message)
        }
    }
    private func previews() {
        for index in conversations.indices {
            let c = conversations[index]
            let last = messages.last { $0.conversation_id == c.id }
            conversations[index].last_text = last.map { $0.service == nil ? messageText($0) : "" } ?? ""
            conversations[index].last_sealed = last?.sealed
            conversations[index].last_service = named(last?.service)
            conversations[index].last_sender_name = last.flatMap { groupMembers[c.id] != nil && $0.sender_id != demoSelfID ? name($0.sender_id) : nil }
            conversations[index].member_count = groupMembers[c.id]?.count
            conversations[index].photo = groupPhotos[c.id]
            conversations[index].unread_mentions = groupMembers[c.id] != nil ? unreadMentions(c.id) : nil
            conversations[index].pending_requests = c.role != nil && c.role != "member" ? joinRequests[c.id]?.count : nil
            conversations[index].last_at = last?.created_at
            conversations[index].last_sender_id = last?.sender_id
            conversations[index].last_id = last?.id
            conversations[index].last_read = ReadState.lastMessageRead(conversations[index], selfID: demoSelfID)
        }
    }
    private func encode<T: Encodable>(_ value: T) -> Any { (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(value))) ?? [:] }
    private func send(_ json: [String: Any], after delay: TimeInterval = 0.03) { emit?(Frame(delay: delay, json: json)) }
    /// Who would type an answer in the demonstration: a personal chat's peer, a group's latest other author; nobody in
    /// «Заметки» or a bot's chat.
    private func typist(in conversationID: String) -> String? {
        guard let chat = conversations.first(where: { $0.id == conversationID }) else { return nil }
        if chat.kind != "group" {
            let bots = [DemoBots.videoBot.id, DemoBots.official.id, DemoBots.quizBot.id]
            return chat.peer_id == demoSelfID || bots.contains(chat.peer_id) ? nil : chat.peer_id
        }
        return messages.last { $0.conversation_id == conversationID && $0.sender_id != demoSelfID }?.sender_id
    }
    private func reply(_ id: Int, _ data: Any) { send(["id": id, "ok": true, "data": data]) }
    /// Who is in the apps of the demonstration's chats: Lucas in the game of chat 205.
    static let present: [(chat: String, message: String, users: [String])] = [("205", "843", ["106"])]

    private func fail(_ id: Int, _ message: String, code: Int = 400) { send(["id": id, "ok": false, "code": code, "message": message]) }
    private func changed(_ extra: [String: Any] = [:]) { var json: [String: Any] = ["type": "changed"]; json.merge(extra) { $1 }; send(json) }
    private func text(_ value: Any?) -> String { (value as? String) ?? "" }
    /// A request's formatting, as the server keeps it.
    private func entities(_ value: Any?) -> [TextEntity]? {
        guard let list = value as? [[String: Any]] else { return nil }
        let runs = list.compactMap { run -> TextEntity? in
            guard let type = run["type"] as? String, let offset = run["offset"] as? Int, let length = run["length"] as? Int else { return nil }
            return TextEntity(type: type, offset: offset, length: length, url: run["url"] as? String, language: run["language"] as? String)
        }
        return runs.isEmpty ? nil : runs
    }
    /// A link's card as the server would give it, without going to the network: the demonstration knows its pages.
    static func card(_ raw: String) -> LinkPreview? {
        let url = raw.lowercased().hasPrefix("http") ? raw : "https://" + raw
        guard let host = URLComponents(string: url)?.host?.lowercased() else { return nil }
        let site = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let id = String(repeating: "0", count: 32)
        if site.hasSuffix("zeyt.org") || site.hasSuffix("zeyt.me") {
            return LinkPreview(id: id, url: url, site_name: Brand.app, title: "\(Brand.app) — chats, calls and communities",
                               description: "Messages, voice rooms and communities in one app.")
        }
        return LinkPreview(id: id, url: url, site_name: site, title: "A page on " + site)
    }
    private func card(for text: String, chosen: String?, off: Bool) -> LinkPreview? {
        guard !off, let link = chosen ?? LinkPreview.firstLink(in: text) else { return nil }
        return Self.card(link)
    }
    /// Runs over the first occurrence of each piece of `text`, for the demonstration's own messages.
    private static func runs(in text: String, _ pieces: [(String, String, String?)]) -> [TextEntity] {
        pieces.compactMap { type, piece, url in
            let range = (text as NSString).range(of: piece)
            return range.location == NSNotFound ? nil : TextEntity(type: type, offset: range.location, length: range.length, url: url)
        }
    }
    private func pageOlder(_ cursor: String, _ m: Message) -> Bool { cursor.isEmpty || ChatIDs.before(m.id, cursor) }

    /// Handles one client frame. The reply and any events are delivered through `emit` with their delays.
    public func handle(_ json: [String: Any]) {
        guard let op = json["op"] as? String else { return }
        if op == "identify" { send(["type": "ready", "user_id": demoSelfID, "features": ["conversation_media", "conversation_preferences", "chat_list", "reports", "presence", "video_circle", "usernames", "groups", "formatting", "link_previews", "albums", "message_selection", "quotes", "cloud_drafts", "voice_listened", "mention_all", "media_links", "media_apps", "silent_messages", "scheduled_messages", "auto_delete", "slow_mode", "message_privacy", "contacts", "message_requests", "app_cards", "app_present", "channels", "voice_channels", "role_mentions", "threads", "space_read", "report_spaces"] + (bots ? ["bots", "bot_drafts"] : []), "name_hidden": false, "group_privacy": "everyone", "message_privacy": "everyone"]); return }
        let id = (json["id"] as? NSNumber)?.intValue ?? 0
        let conversationID = text(json["conversation_id"])
        var data: Any = [String: Any]()
        // Communities (DemoSpaces.swift): their operations, my cursors in their channels, an invite to the public one.
        if let result = spaces.handle(op, json) {
            if let message = result["error"] as? String { fail(id, message, code: (result["code"] as? Int) ?? 400); return }
            reply(id, result)
            if ["space_create", "space_edit", "space_delete", "space_leave", "space_join", "invite_join"].contains(op) { changed() }
            return
        }
        if let result = stickerSets.handle(op, json) {
            if let message = result["error"] as? String { fail(id, message, code: (result["code"] as? Int) ?? 400); return }
            reply(id, result)
            return
        }
        switch op {
        case "bot_info":
            guard bots, var info = DemoBots.info(json) else { fail(id, "No such bot.", code: 404); return }
            info["inline_allowed"] = botConsents.contains(text(info["user_id"]))
            data = info
        case "bot_consent":
            guard bots, DemoBots.info(["user_id": text(json["bot_user_id"])]) != nil else { fail(id, "No such bot.", code: 404); return }
            if json["allowed"] as? Bool == true { botConsents.insert(text(json["bot_user_id"])) } else { botConsents.remove(text(json["bot_user_id"])) }
        case "bot_inline":
            guard bots else { fail(id, "No such bot.", code: 404); return }
            // Nothing reaches a bot the person has not let be asked.
            if let bot = DemoBots.info(["username": text(json["bot"])]), !botConsents.contains(text(bot["user_id"])) {
                send(["id": id, "ok": false, "code": 403, "message": "Allow the bot to be asked first.", "reason": "consent"])
                return
            }
            let answer = DemoBots.inline(json)
            if let reason = answer.reason {
                let message = reason == "timeout" ? "The bot did not answer." : "The bot has no inline mode."
                // The bots service waits up to 10 s for a bot; the demonstration a moment.
                send(["id": id, "ok": false, "code": reason == "timeout" ? 504 : 400, "message": message, "reason": reason], after: reason == "timeout" ? 1.5 : 0.03)
                return
            }
            if let data = answer.data, let query = data["query_id"] as? String { inlineAnswers[query] = data["results"] as? [[String: Any]] ?? [] }
            send(["id": id, "ok": true, "data": answer.data ?? [:]], after: 0.6)
            return
        case "bot_inline_take":
            // Only a protected chat takes a file; the demonstration has no storage to give one.
            fail(id, "Not in the demonstration.", code: 400); return
        case "bot_inline_sent":
            // As the server: only a protected chat's result is told this way, with its chat.
            guard bots, let chat = conversations.first(where: { $0.id == text(json["conversation_id"]) }), chat.isProtected else {
                fail(id, "Only for protected chats.", code: 400); return
            }
            data = [String: Any]()
        case "bot_callback":
            // The bots service waits for the bot's answer; the demonstration a moment.
            send(["id": id, "ok": true, "data": DemoBots.callback(text(json["data"]))], after: 0.7)
            return
        case "bot_token_reveal":
            guard bots, text(json["ticket"]) == DemoBots.ticket else { fail(id, "The card has expired.", code: 410); return }
            data = ["token": DemoBots.token]
        case "bot_inline_preview":
            guard bots, let preview = DemoBots.inlinePreview(json) else { fail(id, "Preview unavailable.", code: 404); return }
            data = preview
        case "bot_group_commands":
            guard bots else { fail(id, "Bots unavailable.", code: 503); return }
            data = DemoBots.groupCommands(conversationID: conversationID)
        case "bot_web_app_open":
            guard bots else { fail(id, "Bots unavailable.", code: 503); return }
            data = DemoBots.webAppOpen(json)
        case "bot_web_app_data":
            guard bots, text(json["data"]).utf8.count <= 4096 else { fail(id, "Data too large.", code: 400); return }
            data = [String: Any]()
        case "thread_create":
            let root = text(json["message_id"])
            guard messages.contains(where: { $0.id == root && $0.conversation_id == conversationID && $0.thread_id == nil }) else { fail(id, "The message is unavailable.", code: 404); return }
            guard demoThreads[root] == nil else { fail(id, "This message already has a thread.", code: 409); return }
            let thread = ThreadInfo(conversation_id: conversationID, root_id: root, title: text(json["title"]), created_by: demoSelfID,
                                    archive_after: (json["archive_after"] as? Int) ?? ThreadInfo.day)
            demoThreads[root] = thread
            data = encode(thread)
        case "thread_edit":
            let root = text(json["root_id"])
            if demoThreads[root] == nil, spaces.isFeed(conversationID), let post = messages.first(where: { $0.id == root }) {
                demoThreads[root] = ThreadInfo(conversation_id: conversationID, root_id: root, title: ThreadInfo.comments, created_by: post.sender_id,
                                               archive_after: 604800, following: false)
            }
            guard var thread = demoThreads[root] else { fail(id, "The thread is unavailable.", code: 404); return }
            if let title = json["title"] as? String { thread.title = title }
            if let archived = json["archived"] as? Bool { thread.archived = archived }
            if let locked = json["locked"] as? Bool { thread.locked = locked }
            if let following = json["following"] as? Bool { thread.following = following }
            if let after = json["archive_after"] as? Int { thread.archive_after = after }
            if let read = json["read_message_id"] as? String {
                thread.read_message_id = read
                thread.unread_count = messages.filter { $0.thread_id == thread.root_id && $0.sender_id != demoSelfID && ChatIDs.before(read, $0.id) }.count
            }
            demoThreads[thread.root_id] = thread
            data = encode(thread)
        case "threads":
            let archived = json["archived"] as? Bool ?? false
            let found = demoThreads.values.filter { $0.conversation_id == conversationID && $0.archived == archived }
                .sorted { ($0.last_at ?? 0) > ($1.last_at ?? 0) }
            data = ["threads": found.map(encode), "messages": found.compactMap { t in messages.first { $0.id == t.root_id } }.map { encode(enriched($0)) }]
        case "list":
            // Worded now, in the language the app speaks at this request, as the gateway words every list: a label kept
            // from the last event would stay in the language chosen before (AppLanguage.choose reconnects for this).
            reword()
            data = ["conversations": conversations.map(encode), "spaces": spaces.summaries()]
        case "search":
            // As the server: by name among dialog peers, anyone else by the beginning of the username.
            let query = text(json["query"]).trimmingCharacters(in: .whitespaces).lowercased(), handle = String(query.drop { $0 == "@" })
            let peers = Set(conversations.map(\.peer_id))
            let known = people.filter { peers.contains($0.id) && ($0.name.lowercased().contains(query) || !handle.isEmpty && ($0.username ?? "").contains(handle)) }
            let global = handle.count < 4 ? [] : people.filter { !peers.contains($0.id) && ($0.username ?? "").hasPrefix(handle) }.map { p -> Person in var p = p; p.global = true; return p }
            data = ["users": (known + global).map(encode)]
        case "messages", "search_messages":
            let term = text(json["query"]).trimmingCharacters(in: .whitespaces).lowercased()
            let message = text(json["message_id"]), cursor = text(json["cursor"])
            // A thread's messages from its root on, or the chat's own without them, as the server pages them.
            let root = text(json["thread_id"])
            let scoped = { (m: Message) in !message.isEmpty || op == "search_messages" || (root.isEmpty ? m.thread_id == nil : m.thread_id == root || m.id == root) }
            let visible = messages.filter { m in
                m.conversation_id == conversationID && (message.isEmpty || m.id == message) && pageOlder(cursor, m) && scoped(m)
                    && (op != "search_messages" || [m.text, m.forward_text ?? "", m.media?.name ?? ""].contains { $0.lowercased().contains(term) })
            }.reversed()
            let page = Array(visible.prefix(50))
            data = ["messages": page.map { encode(enriched($0)) }, "next_cursor": message.isEmpty && page.count == 50 ? page.last!.id : ""]
        case "create":
            let user = text(json["user_id"])
            let saved = user == demoSelfID
            guard saved || people.contains(where: { $0.id == user }) else { fail(id, "The chat is unavailable.", code: 404); return }
            let peer = saved ? Person(id: demoSelfID, name: "Notes") : people.first { $0.id == user }!
            var conversation = conversations.first { $0.peer_id == peer.id }
            if conversation == nil {
                next += 1
                conversation = Conversation(id: String(next), peer_id: peer.id, name: peer.name, is_saved: saved)
                conversation?.username = peer.username
                conversations.insert(conversation!, at: 0)
            }
            data = ["conversation": encode(conversation!)]
        case "send":
            let key = text(json["client_message_id"])
            var message = sent[key]
            if let existing = message, !messages.contains(where: { $0.id == existing.id }) { fail(id, "The message was already deleted.", code: 404); return }
            if message == nil {
                // A message sent clears the chat's draft, as the server does.
                if let index = conversations.firstIndex(where: { $0.id == conversationID }), conversations[index].draft != nil {
                    conversations[index].draft = nil; conversations[index].draft_at = Date().timeIntervalSince1970
                }
                let source = messages.first { $0.id == text(json["forward_message_id"]) }
                next += 1
                var created = Message(id: String(next), conversation_id: conversationID, sender_id: demoSelfID, text: text(json["text"]), created_at: Date().timeIntervalSince1970, client_message_id: key)
                created.reply_to_id = (json["reply_to_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                if let failure = keepReply(&created, json) { fail(id, failure, code: 400); return }
                created.mentions = (json["mentions"] as? [[String: Any]]).map { list in
                    list.compactMap { m in (m["user_id"] as? String).map { Mention(user_id: $0, offset: (m["offset"] as? Int) ?? 0, length: (m["length"] as? Int) ?? 0) } }
                }
                // A community's role, as the gateway gives it back.
                let roles = (json["mentions"] as? [[String: Any]] ?? []).compactMap { m in
                    (m["role_id"] as? String).map { RoleMention(role_id: $0, offset: (m["offset"] as? Int) ?? 0, length: (m["length"] as? Int) ?? 0) }
                }
                if !roles.isEmpty { created.role_mentions = roles }
                created.entities = entities(json["entities"])
                created.link_preview = card(for: created.text, chosen: json["link_preview"] as? String, off: json["no_link_preview"] as? Bool == true)
                if let source {
                    if let refusal = forwardRefusal(source, to: conversationID) { fail(id, refusal, code: 400); return }
                    forwardCopy(&created, of: source)
                }
                // An inline result: the server makes the message of the bot's own.
                if let via = json["via_bot"] as? [String: Any] {
                    guard bots, let result = inlineAnswers[text(via["query_id"])]?.first(where: { text($0["id"]) == text(via["result_id"]) }) else {
                        fail(id, "The result has expired.", code: 410); return
                    }
                    created.via_bot = ViaBot(id: Int64(DemoBots.videoBot.id) ?? 0, username: DemoBots.videoBot.username)
                    if text(result["kind"]) == "video", let video = DemoClip.data {
                        created.media = MediaAttachment(id: DemoClip.id, kind: .video, name: DemoClip.name, size: Int64(video.count), metadata: DemoClip.metadata)
                    } else {
                        created.text = text(result["text"])
                    }
                }
                created.photo_id = (json["photo_upload_id"] as? String) ?? source?.photo_id
                if created.photo_id != nil, created.photo == nil {
                    let size = json["size"] as? [String: Any]
                    created.photo = AttachmentMetadata(width: size?["width"] as? Int ?? 1, height: size?["height"] as? Int ?? 1)
                }
                if let preview = json["media_preview"] as? [String: Any], let mediaID = preview["id"] as? String, let kind = MediaKind(rawValue: text(preview["kind"])) {
                    // Like the real server: a round video comes back as a video marked `round`.
                    created.media = MediaAttachment(id: mediaID, kind: kind == .videoCircle ? .video : kind, name: text(preview["name"]), size: (preview["size"] as? NSNumber)?.int64Value ?? 0,
                                                    metadata: (preview["duration"] as? NSNumber).map { AttachmentMetadata(width: kind == .voice ? nil : preview["width"] as? Int ?? 400, height: kind == .voice ? nil : preview["height"] as? Int ?? 400, duration: $0.doubleValue, waveform: preview["waveform"] as? [Int]) }, round: kind == .videoCircle ? true : nil)
                } else if created.via_bot == nil { created.media = source?.media }
                // As the server: a voice or round video message of mine keeps its dot until someone plays it.
                if source == nil, created.media?.kind == .voice || created.media?.round == true { created.listened = false }
                // A reply to a story: a reference, as the server keeps it, and only in the
                // personal chat with the story's author.
                if let target = json["reply_to_story"] as? [String: Any] {
                    let author = text(target["user_id"]), story = text(target["story_id"])
                    guard !story.isEmpty, groupMembers[conversationID] == nil, conversations.first(where: { $0.id == conversationID })?.peer_id == author else {
                        fail(id, "A reply to a story goes to its author.", code: 400); return
                    }
                    created.story = StoryRef(user_id: author, story_id: story, kind: "reply")
                }
                // A poll: kept here with its votes; the text is its question.
                if let input = json["poll"] as? [String: Any] {
                    guard groupMembers[conversationID] != nil else { fail(id, "Polls are for groups only.", code: 400); return }
                    let options = (input["options"] as? [String] ?? []).map { Poll.Option(text: $0) }
                    let poll = Poll(id: "poll-" + String(next), question: text(input["question"]), options: options, anonymous: !(input["public_voters"] as? Bool ?? false),
                                    multiple: input["multiple"] as? Bool ?? false, quiz: input["quiz"] as? Bool ?? false, explanation: input["explanation"] as? String,
                                    closes_at: (input["closes_at"] as? NSNumber)?.doubleValue)
                    demoPolls[poll.id] = (poll, input["correct_option"] as? Int, demoSelfID, [:])
                    created.text = poll.question; created.poll = poll
                }
                // An app: the demonstration's own; a forward is a new instance.
                if let input = json["app"] as? [String: Any], let appID = input["id"] as? String {
                    guard let name = DemoAppsCatalog.name(for: appID) else { fail(id, "The app doesn't open.", code: 404); return }
                    let start = input["start"] as? String
                    if let start, !AppsHash.isSegment(start) { fail(id, "start_param: up to 64 Latin letters, digits, _ and -.", code: 400); return }
                    created.app = AppRef(id: appID, name: name, start: start); created.text = name
                }
                // A sticker of the set the app carries: its emoji is the text, as the server writes it.
                if let input = json["sticker"] as? [String: Any] {
                    guard let sticker = StickerCatalog.sets.first(where: { $0.set == text(input["set"]) })?.refs.first(where: { $0.name == text(input["name"]) })
                            ?? stickerSets.check(set: text(input["set"]), name: text(input["name"])) else {
                        fail(id, "No such sticker.", code: 400); return
                    }
                    created.sticker = sticker; created.text = sticker.emoji
                }
                // A chat's auto-delete timer gives the message its end, as the server does.
                if let seconds = conversations.first(where: { $0.id == conversationID })?.auto_delete { created.expires_at = created.created_at + Double(seconds) }
                // Into a thread: its count and last message, and I follow it, read.
                // A post's first comment makes its comments.
                if let root = json["thread_id"] as? String, demoThreads[root] == nil, spaces.isFeed(conversationID),
                   let post = messages.first(where: { $0.id == root && $0.conversation_id == conversationID }) {
                    demoThreads[root] = ThreadInfo(conversation_id: conversationID, root_id: root, title: ThreadInfo.comments, created_by: post.sender_id,
                                                   archive_after: 604800, following: false)
                }
                if let root = json["thread_id"] as? String, var thread = demoThreads[root] {
                    if thread.locked { fail(id, "The thread is closed.", code: 403); return }
                    created.thread_id = root
                    thread.message_count += 1; thread.last_message_id = created.id; thread.last_at = created.created_at; thread.archived = false
                    thread.following = true; thread.read_message_id = created.id
                    demoThreads[root] = thread
                }
                messages.append(created); sent[key] = created; message = created
                // A demonstration bot answers in its chat (DemoBots.reply), streaming drafts first when requested (`/stream`).
                if bots, let reply = DemoBots.reply(to: created.text, in: conversationID, id: nextID(), at: created.created_at + 1) {
                    let stream = DemoBots.streamChunks(for: created.text, in: conversationID)
                    Task { @MainActor [weak self] in
                        if let stream {
                            let draftID = String(Int(Date().timeIntervalSince1970 * 1000))
                            for (index, chunk) in stream.chunks.enumerated() {
                                try? await Task.sleep(nanoseconds: 250_000_000)
                                guard let self else { return }
                                self.send(["type": "bot_draft", "conversation_id": conversationID, "sender_id": stream.senderID,
                                           "draft_id": draftID, "text": chunk, "entities": [], "updated_at": UInt64(Date().timeIntervalSince1970 * 1000) + UInt64(index)])
                            }
                            try? await Task.sleep(nanoseconds: 300_000_000)
                        } else {
                            try? await Task.sleep(nanoseconds: 700_000_000)
                        }
                        guard let self else { return }
                        self.messages.append(reply)
                        self.previews()
                        self.changed(["event": "message", "conversation_id": conversationID, "message_id": reply.id, "message": self.encode(self.enriched(reply))])
                    }
                }
                if created.thread_id == nil { spaces.sent(created) }
                previews()
                if created.thread_id == nil { mentionLater(after: conversationID) }
                // The demo peer reads the message shortly after: the check doubles like on a real server.
                if let index = conversations.firstIndex(where: { $0.id == conversationID }), conversations[index].peer_id != demoSelfID {
                    let peer = conversations[index].peer_id, messageID = created.id
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        guard let self, let index = self.conversations.firstIndex(where: { $0.id == conversationID }) else { return }
                        self.conversations[index] = ReadState.withCursor(self.conversations[index], .peer, messageID); self.previews()
                        self.changed(["event": "read", "conversation_id": conversationID, "reader_id": peer, "read_id": messageID])
                    }
                }
                // Then someone starts an answer and thinks better of it, so the typing shows (ChatTypingCell): the peer of a
                // personal chat, a group's latest other author.
                if created.thread_id == nil, let typist = typist(in: conversationID) {
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 2_200_000_000)
                        self?.send(["type": "typing", "conversation_id": conversationID, "user_id": typist, "typing": true])
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        self?.send(["type": "typing", "conversation_id": conversationID, "user_id": typist, "typing": false])
                    }
                }
            }
            data = ["message": encode(enriched(message!))]
            changed()
        case "send_album":
            // As the server: every item a message of its own with the album's id, the caption and the reply with the
            // first; a repeat of the first key returns the album as it was.
            let items = json["items"] as? [[String: Any]] ?? []
            guard (2...10).contains(items.count), items.allSatisfy({ ($0["photo_upload_id"] == nil) != ($0["media_upload_id"] == nil) }) else {
                fail(id, "An album holds 2 to 10 photos and videos.", code: 400); return
            }
            let first = text(items[0]["client_message_id"])
            if let existing = sent[first], let album = existing.album_id {
                data = ["messages": messages.filter { $0.album_id == album }.map { encode(enriched($0)) }]
                break
            }
            var created: [Message] = []
            for (index, input) in items.enumerated() {
                next += 1
                let key = text(input["client_message_id"])
                var item = Message(id: String(next), conversation_id: conversationID, sender_id: demoSelfID, text: index == 0 ? text(json["text"]).trimmingCharacters(in: .whitespacesAndNewlines) : "",
                                   created_at: Date().timeIntervalSince1970, client_message_id: key)
                item.album_id = created.first?.id ?? item.id
                if index == 0 {
                    item.entities = entities(json["entities"])
                    item.reply_to_id = (json["reply_to_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                }
                let size = input["size"] as? [String: Any]
                let metadata = AttachmentMetadata(width: (size?["width"] as? NSNumber)?.intValue ?? 1, height: (size?["height"] as? NSNumber)?.intValue ?? 1)
                if let photo = input["photo_upload_id"] as? String { item.photo_id = photo; item.photo = metadata }
                if let preview = input["media_preview"] as? [String: Any], let mediaID = input["media_upload_id"] as? String {
                    var video = metadata; video.duration = (preview["duration"] as? NSNumber)?.doubleValue
                    item.media = MediaAttachment(id: mediaID, kind: .video, name: text(preview["name"]), size: (preview["size"] as? NSNumber)?.int64Value ?? 0, metadata: video)
                }
                messages.append(item); sent[key] = item; created.append(item)
            }
            previews()
            data = ["messages": created.map { encode(enriched($0)) }]
            changed()
        case "forward_messages":
            // As the server: in their order, all or none, two or more items of an album stay an album, a repeat of the
            // keys returns the same copies.
            let items = json["items"] as? [[String: Any]] ?? []
            let sources = items.compactMap { item in messages.first { $0.id == text(item["message_id"]) } }
            guard (1...100).contains(items.count), sources.count == items.count, conversations.contains(where: { $0.id == conversationID }) else {
                fail(id, "The message is unavailable.", code: 404); return
            }
            // All or none, as the server: one refused stops the selection.
            if let refusal = sources.lazy.compactMap({ self.forwardRefusal($0, to: conversationID) }).first { fail(id, refusal, code: 400); return }
            let albums = Dictionary(grouping: sources.compactMap(\.album_id), by: { $0 }).filter { $0.value.count >= 2 }
            var copies: [String: String] = [:], created: [Message] = []
            for (input, source) in zip(items, sources) {
                let key = text(input["client_message_id"])
                if let existing = sent[key] { created.append(existing); continue }
                next += 1
                var copy = Message(id: String(next), conversation_id: conversationID, sender_id: demoSelfID, text: "", created_at: Date().timeIntervalSince1970, client_message_id: key)
                forwardCopy(&copy, of: source)
                if let album = source.album_id, albums[album] != nil {
                    copy.album_id = copies[album] ?? copy.id
                    copies[album] = copy.album_id
                }
                messages.append(copy); sent[key] = copy; created.append(copy)
            }
            previews()
            data = ["messages": created.map { encode(enriched($0)) }]
            changed()
        case "call_history":
            // As the server: the records of personal chats, newest first, 50 a page; `missed` — calls to me I did not take.
            let missed = json["missed"] as? Bool == true, cursor = text(json["cursor"])
            let chats = Dictionary(conversations.filter { !$0.isGroup && !$0.is_saved }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            // The demonstration's ids are not in time order across chats, as the server's are: it sorts by time.
            let records = messages.filter { m in
                guard m.service?.type == "call", let call = m.service?.call, chats[m.conversation_id] != nil, pageOlder(cursor, m) else { return false }
                return !missed || call.missed(outgoing: m.sender_id == demoSelfID)
            }.sorted { $0.created_at > $1.created_at }
            let page = Array(records.prefix(50))
            data = ["calls": page.compactMap { m -> Any? in
                guard let chat = chats[m.conversation_id], let call = m.service?.call else { return nil }
                // A call people were added to comes with its people, as the server names them: the chat's person and two more.
                let others = chats.values.filter { $0.id != chat.id }.sorted { $0.name < $1.name }.prefix(2)
                let party = call.group == true ? CallParty(call_id: call.id, people: ([chat] + others).map { VoicePerson(id: $0.peer_id, name: $0.name, mobile_account_id: $0.mobile_account_id) }) : nil
                return encode(CallHistoryItem(message_id: m.id, conversation_id: chat.id, peer_id: chat.peer_id, peer_name: chat.name, peer_account_id: chat.mobile_account_id,
                                              outgoing: m.sender_id == demoSelfID, call: call, created_at: m.created_at, party: party))
            }, "next_cursor": page.count == 50 ? page.last!.id : ""]
        case "delete_messages":
            // All of them or none, as the server.
            let ids = (json["message_ids"] as? [String]) ?? []
            let everyone = json["for_everyone"] as? Bool == true
            let doomed = messages.filter { ids.contains($0.id) }
            let moderates = { [conversations] (m: Message) in conversations.first { $0.id == m.conversation_id }.map { GroupRights.has($0.rights, GroupRights.deleteMessages) } ?? false }
            guard !doomed.isEmpty, doomed.count == Set(ids).count, !everyone || doomed.allSatisfy({ $0.sender_id == demoSelfID || moderates($0) }) else {
                fail(id, "The message is unavailable.", code: 404); return
            }
            messages.removeAll { ids.contains($0.id) }
            for m in doomed where everyone {
                if let chat = conversations.firstIndex(where: { $0.id == m.conversation_id && $0.pinned?.id == m.id }) { conversations[chat].pinned = nil }
            }
            previews()
            for m in doomed { changed(["event": "deleted", "conversation_id": m.conversation_id, "message_id": m.id]) }
        case "edit", "delete", "react":
            let messageID = text(json["message_id"])
            guard let index = messages.firstIndex(where: { $0.id == messageID }) else { fail(id, "The message is unavailable.", code: 404); return }
            var m = messages[index]
            if (op == "edit" && (m.sender_id != demoSelfID || m.forward_sender_name != nil)) || (op == "delete" && json["for_everyone"] as? Bool == true && m.sender_id != demoSelfID
                && !(conversations.first { $0.id == m.conversation_id }.map { GroupRights.has($0.rights, GroupRights.deleteMessages) } ?? false)) {
                fail(id, "The message is unavailable.", code: 404); return
            }
            if op == "edit" { m.text = text(json["text"]).trimmingCharacters(in: .whitespacesAndNewlines); m.entities = entities(json["entities"]); m.link_preview = m.photo_id == nil && m.media == nil ? card(for: m.text, chosen: json["link_preview"] as? String, off: json["no_link_preview"] as? Bool == true) : nil; m.edited_at = Date().timeIntervalSince1970; messages[index] = m }
            if op == "delete" {
                messages.remove(at: index)
                // A message gone for everyone is no longer pinned.
                if json["for_everyone"] as? Bool == true, let chat = conversations.firstIndex(where: { $0.id == m.conversation_id && $0.pinned?.id == m.id }) { conversations[chat].pinned = nil }
            }
            if op == "react" {
                let emoji = text(json["emoji"]), active = json["active"] as? Bool ?? false
                var reactions = m.reactions ?? []
                // As the server: a fourth reaction of mine takes the place of my oldest (the earliest in the list here).
                if active, reactions.first(where: { $0.emoji == emoji })?.me != true, reactions.filter(\.me).count >= 3,
                   let oldest = reactions.firstIndex(where: \.me) {
                    reactions[oldest].count -= 1; reactions[oldest].me = false
                    if reactions[oldest].count == 0 { reactions.remove(at: oldest) }
                }
                let previous = reactions.first { $0.emoji == emoji }
                let count = (previous?.count ?? 0) + (active ? 1 : 0) - (previous?.me == true ? 1 : 0)
                reactions.removeAll { $0.emoji == emoji }
                if count > 0 { reactions.append(Reaction(emoji: emoji, count: count, me: active)) }
                m.reactions = reactions; messages[index] = m
            }
            previews()
            changed(["event": op == "edit" ? "edited" : op == "delete" ? "deleted" : "reaction", "conversation_id": m.conversation_id, "message_id": m.id])
        case "read", "read_all":
            if let index = conversations.firstIndex(where: { $0.id == conversationID }) {
                conversations[index].unread = 0; conversations[index].marked_unread = false
                let target = (json["message_id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? messages.last { $0.conversation_id == conversationID }?.id
                // Like the server, my own cursor is announced to every device, this one included.
                if let target {
                    // Like the server: the cursor only moves forward, and what came after it stays unread.
                    conversations[index] = ReadState.withCursor(conversations[index], .mine, target)
                    let cursor = conversations[index].read_id ?? target
                    conversations[index].unread = messages.filter { $0.conversation_id == conversationID && $0.sender_id != demoSelfID && ChatIDs.before(cursor, $0.id) }.count
                    if groupMembers[conversationID] != nil { conversations[index].unread_mentions = unreadMentions(conversationID) }
                    changed(["event": "read", "conversation_id": conversationID, "reader_id": demoSelfID, "read_id": target])
                }
            }
        case "archive", "mark_unread", "delete_conversation":
            guard let index = conversations.firstIndex(where: { $0.id == conversationID }), !conversations[index].is_saved else {
                fail(id, conversations.contains { $0.id == conversationID } ? "This isn't available for Notes." : "The chat is unavailable.", code: conversations.contains { $0.id == conversationID } ? 400 : 404); return
            }
            if op == "archive" { let flag = json["archived"] as? Bool ?? false; conversations[index].is_archived = flag; if flag { conversations[index].is_pinned = false }; data = ["archived": flag] }
            if op == "mark_unread" { let flag = json["unread"] as? Bool ?? false; conversations[index].marked_unread = flag; data = ["marked_unread": flag] }
            if op == "delete_conversation" {
                conversations.remove(at: index)
                messages.removeAll { $0.conversation_id == conversationID }
                for i in folders.indices { folders[i].conversation_ids.removeAll { $0 == conversationID }; folders[i].rules?.exclude_ids.removeAll { $0 == conversationID } }
                changed()
            }
        case "folders", "save_folder", "delete_folder", "reorder_folders":
            if op == "save_folder" {
                let folderName = text(json["name"]).trimmingCharacters(in: .whitespacesAndNewlines)
                var ids: [String] = []
                for value in json["conversation_ids"] as? [Any] ?? [] { if let v = value as? String, !ids.contains(v) { ids.append(v) } }
                let folderID = text(json["folder_id"])
                let existing = folders.firstIndex { $0.id == folderID }
                // As the server: without rules (an app before folder types) a folder keeps its own.
                var rules = existing.flatMap { folders[$0].rules } ?? FolderRules()
                if let raw = json["rules"] as? [String: Any] {
                    rules = FolderRules(include_kinds: raw["include_kinds"] as? [String] ?? [], exclude_archived: raw["exclude_archived"] as? Bool ?? false,
                                        exclude_ids: (raw["exclude_ids"] as? [String] ?? []).reduce(into: []) { if !$0.contains($1) { $0.append($1) } })
                    if !rules.include_kinds.allSatisfy({ FolderKind(rawValue: $0) != nil }) { fail(id, "Invalid request."); return }
                }
                rules.exclude_ids.removeAll { ids.contains($0) }
                if folderName.isEmpty || folderName.count > 12 { fail(id, "A folder name is 1 to 12 characters."); return }
                if ids.isEmpty && rules.include_kinds.isEmpty { fail(id, "Choose chats or chat types for the folder."); return }
                if ids.count > 100 || rules.exclude_ids.count > 100 { fail(id, "A folder can include up to 100 chats and exclude up to 100."); return }
                if !(ids + rules.exclude_ids).allSatisfy({ v in conversations.contains { $0.id == v } || spaces.isCommunity(v) }) { fail(id, "The chat is unavailable.", code: 404); return }
                if !folderID.isEmpty && existing == nil { fail(id, "Folder not found.", code: 404); return }
                if existing == nil && folders.count >= 10 { fail(id, "You can create up to 10 folders."); return }
                let value = ChatFolder(id: existing.map { folders[$0].id } ?? { next += 1; return String(next) }(), name: folderName, conversation_ids: ids,
                                       exclude_muted: json["exclude_muted"] as? Bool ?? false, exclude_read: json["exclude_read"] as? Bool ?? false, rules: rules)
                if let existing { folders[existing] = value } else { folders.append(value) }
            }
            if op == "delete_folder" { folders.removeAll { $0.id == text(json["folder_id"]) } }
            if op == "reorder_folders" {
                let ids = (json["ids"] as? [Any])?.compactMap { $0 as? String } ?? []
                guard ids.count == folders.count, folders.allSatisfy({ f in ids.contains(f.id) }) else { fail(id, "The folder list has changed. Refresh it.", code: 409); return }
                folders.sort { ids.firstIndex(of: $0.id)! < ids.firstIndex(of: $1.id)! }
            }
            data = ["folders": folders.map { folder -> Any in var f = folder; f.conversation_ids = f.conversation_ids.filter { v in conversations.contains { $0.id == v } || spaces.isCommunity(v) }; return encode(f) }]
        case "search_all":
            let term = text(json["query"]).trimmingCharacters(in: .whitespaces).lowercased()
            if term.isEmpty { fail(id, "The search must be 1 to 128 characters."); return }
            // The communities' channels, for who asks for them, and without their threads.
            let channels = json["communities"] as? Bool ?? false
            let found = messages.filter { m in (conversations.contains { $0.id == m.conversation_id } || channels && m.thread_id == nil && spaces.home(m.conversation_id) != nil) && [m.text, m.forward_text ?? "", m.media?.name ?? ""].contains { $0.lowercased().contains(term) } }
                .sorted { $0.created_at > $1.created_at }
            let cursor = text(json["cursor"])
            let start = cursor.isEmpty ? 0 : (found.firstIndex { $0.id == cursor } ?? -1) + 1
            let page = Array(found.dropFirst(start).prefix(30))
            data = ["messages": page.map { m in
                        let home = spaces.home(m.conversation_id)
                        return encode(ChatListHit(id: m.id, conversation_id: m.conversation_id, sender_id: m.sender_id, text: messageText(m), created_at: m.created_at,
                                                  space_id: home?.space, space_title: home?.title, section_name: home?.section))
                    },
                    "next_cursor": start + 30 < found.count ? (page.last?.id ?? "") : NSNull()]
        case "report": data = ["reported": true]
        case "block":
            if let index = conversations.firstIndex(where: { $0.peer_id == text(json["user_id"]) }) { conversations[index].blocked = json["blocked"] as? Bool ?? false }
        case "pin", "mute":
            if let index = conversations.firstIndex(where: { $0.id == conversationID }) {
                if op == "pin" { conversations[index].is_pinned = json["pinned"] as? Bool ?? false } else { conversations[index].is_muted = json["muted"] as? Bool ?? false }
                data = ["conversation": encode(conversations[index])]
            }
        case "group_info":
            guard let members = groupMembers[conversationID], let c = conversations.first(where: { $0.id == conversationID }) else { fail(id, "The group is unavailable.", code: 404); return }
            var info: [String: Any] = ["id": c.id, "title": c.name, "about": groupAbout[conversationID] ?? (conversationID == "206" ? "Weekend plans and photos" : ""), "member_count": members.count,
                                       "role": c.role ?? "member", "rights": c.rights ?? GroupRights.send, "member_rights": groupMemberRights[conversationID] ?? 7,
                                       "history_visible": groupHistory[conversationID] ?? true, "online": 2]
            if let photo = groupPhotos[conversationID] { info["photo"] = photo }
            data = info
        case "link_preview":
            data = ["preview": Self.card(text(json["url"])).map { encode($0) } ?? NSNull()]
        case "group_mentions":
            data = ["message_ids": messages.filter { m in m.conversation_id == conversationID && m.sender_id != demoSelfID && (m.mentions ?? []).contains { $0.user_id == demoSelfID } }
                .filter { m in conversations.first { $0.id == conversationID }?.read_id.map { ChatIDs.before($0, m.id) } ?? true }.map(\.id)]
        case "readers":
            guard let message = messages.first(where: { $0.id == text(json["message_id"]) }), let members = groupMembers[message.conversation_id] else { fail(id, "The message is unavailable.", code: 404); return }
            guard message.sender_id == demoSelfID else { fail(id, "Only the author sees who read it.", code: 403); return }
            // The demo members read everything but the newest minute.
            let read = Date().timeIntervalSince1970 - message.created_at > 60
            data = ["readers": read ? members.filter { $0.id != demoSelfID }.prefix(3).map { ["id": $0.id, "name": name($0.id)] } : []]
        case "group_members":
            guard let members = groupMembers[conversationID] else { fail(id, "The group is unavailable.", code: 404); return }
            let query = text(json["query"]).lowercased()
            // The weekend group has two bots: one reads only what is meant for it, the admin one every message.
            let bots: [[String: Any]] = self.bots && conversationID == "206" ? DemoBots.groupMembers : []
            let rows: [[String: Any]] = bots + members.map { m in
                let person = people.first { $0.id == m.id }
                let rights = m.role == "owner" ? 255 : m.role == "admin" ? adminRights[conversationID]?[m.id] ?? 96 : 0
                var row: [String: Any] = ["id": m.id, "name": m.id == demoSelfID ? DemoText.selfName : name(m.id), "role": m.role, "admin_rights": rights,
                                          "appointed_by_me": appointedByMe.contains(conversationID + ":" + m.id)]
                if let r = restrictions[conversationID]?[m.id] {
                    row["restricted_rights"] = (groupMemberRights[conversationID] ?? 7) & ~r.keeps & 31
                    if let until = r.until { row["restricted_until"] = until }
                }
                if let username = person?.username { row["username"] = username }
                // Their Zeyt accounts, as the server gives them: «Совместная работа» invites people by account.
                row["mobile_account_id"] = m.id == demoSelfID ? "demo-me" : "demo-chat-\(m.id)"
                return row
            }.filter { query.isEmpty || text($0["name"]).lowercased().contains(query) || text($0["username"]).contains(query.trimmingCharacters(in: ["@"])) }
                .filter { json["user_id"] == nil || text($0["id"]) == text(json["user_id"]) }
            data = ["members": rows, "count": members.count + bots.count]
        case "group_banned":
            data = ["users": (groupBans[conversationID] ?? []).map { ["id": $0, "name": name($0)] }]
        case "moderate_member":
            let user = text(json["user_id"]), message = json["message_id"] as? String
            guard let members = groupMembers[conversationID], members.contains(where: { $0.id == user && $0.role != "owner" }) || message != nil else {
                fail(id, "The message or member is unavailable.", code: 404); return
            }
            let before = messages.count
            if json["delete_all"] as? Bool == true { messages.removeAll { $0.conversation_id == conversationID && $0.sender_id == user && $0.service == nil } }
            else if let message { messages.removeAll { $0.id == message && $0.sender_id == user } }
            let until = (json["until"] as? Int).flatMap { $0 > 0 ? $0 : nil }
            switch json["action"] as? String {
            case "ban":
                groupMembers[conversationID]?.removeAll { $0.id == user }
                groupBans[conversationID, default: []].insert(user, at: 0)
            case "restrict":
                let allowed = groupMemberRights[conversationID] ?? 7
                restrictions[conversationID, default: [:]][user] = ((json["rights"] as? Int ?? 0) & allowed, until)
            default: break
            }
            data = ["deleted": before - messages.count, "reported": json["report"] as? Bool ?? false]
            previews(); changed(["event": "message", "conversation_id": conversationID])
        case "invite_action", "invite_save", "invite_links", "invite_joined", "invite_resolve", "invite_join", "join_requests", "join_request_decide", "join_request_cancel":
            let result = invite(op, json, conversationID)
            if result["error"] != nil { fail(id, text(result["error"]), code: result["code"] as? Int ?? 400); return }
            data = result
            previews(); changed(["event": "message", "conversation_id": conversationID])
        case "group_restricted":
            data = ["users": (restrictions[conversationID] ?? [:]).sorted { $0.key < $1.key }.map { user, r -> [String: Any] in
                var row: [String: Any] = ["id": user, "name": name(user), "rights": r.keeps]
                if let until = r.until { row["until"] = until }
                return row
            }]
        case "restrict_member":
            let user = text(json["user_id"])
            guard groupMembers[conversationID]?.contains(where: { $0.id == user && $0.role == "member" }) == true else { fail(id, "Remove their admin rights first.", code: 403); return }
            let allowed = groupMemberRights[conversationID] ?? 7, keeps = (json["rights"] as? Int ?? 0) & allowed
            let until = (json["until"] as? Int).flatMap { $0 > 0 ? $0 : nil }
            if keeps == allowed { restrictions[conversationID]?[user] = nil } else { restrictions[conversationID, default: [:]][user] = (keeps, until) }
        case "group_unban":
            groupBans[conversationID]?.removeAll { $0 == text(json["user_id"]) }
        case "contacts":
            data = ["users": people.filter { $0.id != demoSelfID }.map { p in ["id": p.id, "name": p.name, "username": p.username as Any].compactMapValues { $0 is NSNull ? nil : $0 } }]
        case "group_create":
            next += 1
            let groupID = String(next), users = (json["user_ids"] as? [String] ?? []).filter { u in people.contains { $0.id == u } }
            var group = Conversation(id: groupID, peer_id: "", name: text(json["title"]), is_pinned: false, is_muted: false, is_archived: false, marked_unread: false)
            group.kind = "group"; group.role = "owner"; group.rights = 255
            groupMembers[groupID] = [(demoSelfID, "owner")] + users.map { ($0, "member") }
            next += 1
            messages.append(Message(id: String(next), conversation_id: groupID, sender_id: demoSelfID, text: "", created_at: Date().timeIntervalSince1970, service: ServiceAction(type: "create", title: group.name, users: users)))
            conversations.insert(group, at: 0); previews()
            data = ["conversation": encode(conversations[0]), "refused": [String]()]
        case "group_add", "group_remove", "group_leave", "group_role", "group_edit", "group_delete":
            guard var members = groupMembers[conversationID] else { fail(id, "The group is unavailable.", code: 404); return }
            var action: ServiceAction?
            switch op {
            case "group_add":
                let wanted = (json["user_ids"] as? [String] ?? []).filter { u in people.contains { $0.id == u } && !members.contains { $0.id == u } }
                let banned = wanted.filter { (groupBans[conversationID] ?? []).contains($0) }, added = wanted.filter { !banned.contains($0) }
                members += added.map { ($0, "member") }; action = added.isEmpty ? nil : ServiceAction(type: "add", users: added); data = ["added": added, "refused": banned]
            case "group_remove":
                let user = text(json["user_id"]); members.removeAll { $0.id == user }; action = ServiceAction(type: "remove", user: user)
                if json["ban"] as? Bool == true { groupBans[conversationID, default: []].insert(user, at: 0) }
            case "group_role":
                let user = text(json["user_id"]), role = text(json["role"])
                let wasAdmin = members.first { $0.id == user }?.role == "admin"
                if let index = members.firstIndex(where: { $0.id == user }) { members[index].role = role }
                if role == "admin" { adminRights[conversationID, default: [:]][user] = (json["admin_rights"] as? Int) ?? 96; appointedByMe.insert(conversationID + ":" + user) }
                else { adminRights[conversationID]?[user] = nil; appointedByMe.remove(conversationID + ":" + user) }
                // Changing an admin's rights is not announced.
                action = role == "admin" && wasAdmin ? nil : ServiceAction(type: "role", user: user, role: role)
                if role == "owner", let me = members.firstIndex(where: { $0.id == demoSelfID }), let index = conversations.firstIndex(where: { $0.id == conversationID }) {
                    members[me].role = "admin"; conversations[index].role = "admin"; conversations[index].rights = 255
                }
            case "group_edit":
                if let title = json["title"] as? String, let index = conversations.firstIndex(where: { $0.id == conversationID }) {
                    conversations[index].name = title; action = ServiceAction(type: "title", title: title)
                }
                if let about = json["about"] as? String { groupAbout[conversationID] = about }
                if let rights = json["member_rights"] as? Int { groupMemberRights[conversationID] = rights }
                if let history = json["history_visible"] as? Bool { groupHistory[conversationID] = history }
                if let slow = json["slow_mode"] as? Int, let index = conversations.firstIndex(where: { $0.id == conversationID }) { conversations[index].slow_mode = slow > 0 ? slow : nil }
                if let photo = json["photo_upload_id"] as? String { groupPhotos[conversationID] = photo; action = ServiceAction(type: "photo") }
                else if json["remove_photo"] as? Bool == true, groupPhotos.removeValue(forKey: conversationID) != nil { action = ServiceAction(type: "photo", removed: true) }
            default:
                groupMembers[conversationID] = nil
                conversations.removeAll { $0.id == conversationID }; messages.removeAll { $0.conversation_id == conversationID }
                reply(id, data); return
            }
            groupMembers[conversationID] = members
            if let action { next += 1; messages.append(Message(id: String(next), conversation_id: conversationID, sender_id: demoSelfID, text: "", created_at: Date().timeIntervalSince1970, service: action)) }
            previews(); changed(["event": "message", "conversation_id": conversationID])
        case "pin_message":
            guard let index = conversations.firstIndex(where: { $0.id == conversationID }) else { fail(id, "The chat is unavailable.", code: 404); return }
            let onlyMe = json["only_me"] as? Bool == true && groupMembers[conversationID] == nil
            guard onlyMe || GroupRights.canPin(conversations[index]) else { fail(id, "Only admins can pin messages here.", code: 403); return }
            let messageID = text(json["message_id"])
            var list = demoPins[conversationID] ?? []
            if json["pinned"] as? Bool == true {
                guard let message = messages.first(where: { $0.id == messageID && $0.conversation_id == conversationID && $0.service == nil }) else { fail(id, "The message is unavailable.", code: 404); return }
                if !list.contains(where: { $0.id == messageID }) {
                    list.append((messageID, onlyMe)); list.sort { ChatIDs.before($1.id, $0.id) }
                    if groupMembers[conversationID] != nil {
                        next += 1
                        var action = ServiceAction(type: "pin", message_id: message.id)
                        if json["silent"] as? Bool == true { action.silent = true }
                        messages.append(Message(id: String(next), conversation_id: conversationID, sender_id: demoSelfID, text: "", created_at: Date().timeIntervalSince1970, service: action))
                    }
                }
            } else if json["all"] as? Bool == true { list = [] }
            else { list.removeAll { $0.id == messageID } }
            demoPins[conversationID] = list
            conversations[index].pinned = list.first.flatMap { p in messages.first { $0.id == p.id } }.map { PinnedMessage(id: $0.id, text: messageText($0)) }
            conversations[index].pinned_count = list.count
            previews(); changed(["event": "message", "conversation_id": conversationID])
        case "space_invite":
            // Invitations to a community in personal chats, as the gateway sends them.
            let space = text(json["space_id"])
            guard let (title, members) = spaces.invited(space) else { fail(id, Strings.SpaceInvite.sendFailed, code: 404); return }
            // Ids as the socket gives them: strings in JSON, numbers once through the binary protocol.
            let wanted = ((json["user_ids"] as? [Any]) ?? []).map { "\($0)" }
            var sent: [[String: Any]] = [], refused: [String] = [], pending: [String] = []
            for person in wanted where !members.contains(person) {
                // My invitation to them still waiting: not sent again, as the gateway does.
                if messages.contains(where: { $0.sender_id == demoSelfID && $0.invite?.space_id == space && $0.invite?.recipient_id == person && $0.invite?.answer == nil }) {
                    pending.append(person); continue
                }
                guard let chat = conversations.first(where: { $0.peer_id == person && !$0.isShared }) else { refused.append(person); continue }
                next += 1
                var created = Message(id: String(next), conversation_id: chat.id, sender_id: demoSelfID, text: Self.inviteText(title, InviteCode.url(DemoInvite.community)),
                                      created_at: Date().timeIntervalSince1970)
                created.invite = SpaceInviteInfo(space_id: space, code: DemoInvite.community, title: title, recipient_id: person)
                messages.append(created)
                sent.append(["user_id": person, "conversation_id": chat.id, "message_id": created.id])
            }
            if !sent.isEmpty { previews(); changed() }
            // Answered once, by the reply after the switch.
            data = ["sent": sent, "members": wanted.filter(members.contains), "refused": refused, "pending": pending]
        case "space_invite_answer":
            let messageID = text(json["message_id"])
            guard let index = messages.firstIndex(where: { $0.id == messageID }), var invite = messages[index].invite, invite.recipient_id == demoSelfID else {
                fail(id, Strings.SpaceInvite.answerFailed, code: 404); return
            }
            let join = (json["join"] as? Bool) == true
            if let answered = invite.answer {
                // The same answer again is what it already is; the other one is refused.
                guard join ? answered != "declined" : answered == "declined" else { fail(id, Strings.SpaceInvite.answerFailed, code: 409); return }
                var answer: [String: Any] = ["invite": encode(invite)]
                if answered == "joined" { answer["conversation_id"] = invite.space_id }
                data = answer
                break
            }
            var joined: String?
            if join {
                let result = spaces.handle("invite_join", ["op": "invite_join", "code": invite.code]) ?? [:]
                if let message = result["error"] as? String { fail(id, message, code: (result["code"] as? Int) ?? 400); return }
                joined = result["conversation_id"] as? String
                invite.answer = "joined"
            } else {
                invite.answer = "declined"
            }
            messages[index].invite = invite
            var answer: [String: Any] = ["invite": encode(invite)]
            if let joined { answer["conversation_id"] = joined }
            if joined != nil { changed() }
            data = answer
        case "vote_poll", "close_poll", "poll_voters":
            let messageID = text(json["message_id"])
            guard let index = messages.firstIndex(where: { $0.id == messageID }), let pollID = messages[index].poll?.id, var state = demoPolls[pollID] else {
                fail(id, "The poll is unavailable.", code: 404); return
            }
            if op == "poll_voters" {
                let option = json["option"] as? Int ?? 0
                let users = state.votes.filter { $0.value.contains(option) }.map(\.key).sorted()
                data = ["users": users.map { ["id": $0, "name": name($0)] }, "count": users.count]
                break
            }
            if op == "close_poll" {
                guard state.author == demoSelfID || conversations.first(where: { $0.id == messages[index].conversation_id }).map({ GroupRights.has($0.rights, GroupRights.deleteMessages) }) == true else {
                    fail(id, "Only the poll's author or an admin can do this.", code: 403); return
                }
                state.poll.closed = true
            } else {
                guard !state.poll.closed else { fail(id, "The poll has ended or you have already answered the quiz.", code: 409); return }
                if state.poll.quiz && state.votes[demoSelfID] != nil { fail(id, "The poll has ended or you have already answered the quiz.", code: 409); return }
                let chosen = (json["options"] as? [Int] ?? []).filter { (0..<state.poll.options.count).contains($0) }
                state.votes[demoSelfID] = chosen.isEmpty ? nil : Set(chosen)
                // The demo group answers too, so results have something to show.
                if !chosen.isEmpty, state.votes.count == 1 { state.votes["102"] = [0]; state.votes["104"] = [state.poll.options.count - 1] }
            }
            demoPolls[pollID] = state
            data = ["message": encode(enriched(messages[index]))]
        case "reactors":
            let messageID = text(json["message_id"])
            guard let m = messages.first(where: { $0.id == messageID }) else { fail(id, "The message is unavailable.", code: 404); return }
            let emoji = json["emoji"] as? String
            let users = (m.reactions ?? []).filter { emoji == nil || $0.emoji == emoji }
                .flatMap { reaction in reactors(of: m, reaction).map { ["id": $0, "name": name($0), "emoji": reaction.emoji] } }
            data = ["users": users, "count": users.count]
        case "poll_results":
            let ids = json["message_ids"] as? [String] ?? []
            data = ["messages": messages.filter { ids.contains($0.id) }.map { encode(enriched($0)) }]
        case "pinned_messages":
            let list = demoPins[conversationID] ?? []
            data = ["messages": list.compactMap { p in messages.first { $0.id == p.id }.map { encode(enriched($0)) } }, "only_me": list.filter(\.onlyMe).map(\.id)]
        case "group_privacy": data = ["group_privacy": text(json["value"])]
        // Scheduled messages: kept here and sent at their time.
        case "schedule_message":
            let input = json["message"] as? [String: Any] ?? [:]
            let chat = text(input["conversation_id"]), key = text(input["client_message_id"])
            let words = text(input["text"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard conversations.contains(where: { $0.id == chat }), !words.isEmpty else { fail(id, "A message must be 1 to 4000 characters.", code: 400); return }
            if let existing = demoScheduled.first(where: { $0.key == key }) { data = ["message": encode(existing.item)]; break }
            next += 1
            let item = ScheduledMessage(id: String(next), conversation_id: chat, text: words, send_at: (json["send_at"] as? NSNumber)?.doubleValue ?? 0,
                                        entities: entities(input["entities"]), reply_to_id: (input["reply_to_id"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                        silent: input["silent"] as? Bool == true ? true : nil)
            demoScheduled.append((key, item)); dueLater(item)
            scheduledCounts(); data = ["message": encode(item)]; changed(["event": "scheduled", "conversation_id": chat])
        case "scheduled_messages":
            data = ["messages": demoScheduled.map(\.item).filter { $0.conversation_id == conversationID }.sorted { $0.send_at < $1.send_at }.map(encode)]
        case "scheduled_edit":
            guard let index = demoScheduled.firstIndex(where: { $0.item.id == text(json["message_id"]) && $0.item.conversation_id == conversationID }) else {
                fail(id, "The scheduled message was already sent or deleted.", code: 404); return
            }
            if let at = json["send_at"] as? NSNumber { demoScheduled[index].item.send_at = at.doubleValue; dueLater(demoScheduled[index].item) }
            if let words = json["text"] as? String { demoScheduled[index].item.text = words; demoScheduled[index].item.entities = entities(json["entities"]) }
            data = ["message": encode(demoScheduled[index].item)]; changed(["event": "scheduled", "conversation_id": conversationID])
        case "scheduled_delete", "scheduled_send_now":
            let ids = Set(json["ids"] as? [String] ?? [])
            let chosen = demoScheduled.filter { $0.item.conversation_id == conversationID && ids.contains($0.item.id) }
            demoScheduled.removeAll { entry in chosen.contains { $0.key == entry.key } }
            if op == "scheduled_send_now" { chosen.forEach(sendScheduled); changed(["event": "message", "conversation_id": conversationID]) }
            scheduledCounts(); changed(["event": "scheduled", "conversation_id": conversationID])
        case "person":
            let accounts = ["102": "demo-1", "103": "demo-2", "104": "demo-3", "105": "demo-5", "107": "demo-4", "108": "demo-6"]
            let user = text(json["user_id"]), account = text(json["mobile_account_id"])
            let found = people.first { !user.isEmpty ? $0.id == user : accounts[$0.id] == account && !account.isEmpty }
            guard let found, user.isEmpty != account.isEmpty else { fail(id, Strings.Profile.personUnavailable, code: user.isEmpty == account.isEmpty ? 400 : 404); return }
            let dialog = conversations.first { $0.peer_id == found.id && !$0.isGroup && !$0.is_saved }
            let displayName = dialog?.name ?? found.name
            var person: [String: Any] = ["id": found.id, "name": displayName]
            if let pub = dialog?.public_name ?? (found.id == "108" ? nil : found.name) { person["public_name"] = pub }
            if let username = found.username { person["username"] = username }
            if let known = accounts[found.id] { person["mobile_account_id"] = known }
            let isContact = dialog?.isContact ?? ["102", "103", "104"].contains(found.id)
            var page: [String: Any] = ["person": person, "can_message": true, "is_contact": isContact]
            if let dialog { page["conversation_id"] = dialog.id }
            if found.id == "102", let dialog, dialog.name != dialog.public_name {
                page["custom_name"] = dialog.name
                page["note"] = "Works on iOS layouts, prefers short voice notes."
            }
            data = page
        case "request_accept":
            guard let idx = conversations.firstIndex(where: { $0.id == conversationID }) else { fail(id, Strings.Profile.personUnavailable, code: 404); return }
            conversations[idx].is_request = false
            changed(["event": "message", "conversation_id": conversationID])
        case "request_decline":
            guard let idx = conversations.firstIndex(where: { $0.id == conversationID }) else { fail(id, Strings.Profile.personUnavailable, code: 404); return }
            conversations.remove(at: idx)
            changed(["event": "deleted", "conversation_id": conversationID])
        case "message_privacy": data = ["message_privacy": text(json["value"])]
        case "call_privacy":
            let value = text(json["who_can_call"])
            if !value.isEmpty { guard CallPrivacy.accepted.contains(value) else { fail(id, "Invalid request."); return }; callPrivacy = CallPrivacy.canonical(value) }
            data = ["who_can_call": callPrivacy]
        case "auto_delete":
            let seconds = (json["seconds"] as? NSNumber)?.intValue ?? 0
            guard let index = conversations.firstIndex(where: { $0.id == conversationID }), AutoDelete.seconds.contains(seconds) else { fail(id, "The chat is unavailable.", code: 404); return }
            if (conversations[index].auto_delete ?? 0) != seconds {
                conversations[index].auto_delete = seconds > 0 ? seconds : nil
                var action = ServiceAction(type: "auto_delete"); action.seconds = seconds
                next += 1
                messages.append(Message(id: String(next), conversation_id: conversationID, sender_id: demoSelfID, text: "", created_at: Date().timeIntervalSince1970, service: action))
                previews(); changed(["event": "message", "conversation_id": conversationID])
            }
        // card.set of an app open here: I am the only one moving, so the card says only what the app says, never my turn.
        case "app_card":
            guard let index = messages.firstIndex(where: { $0.id == text(json["message_id"]) }), let app = messages[index].app else {
                fail(id, "The message is unavailable.", code: 404); return
            }
            let line = (json["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let line, line.isEmpty || line.count > AppCard.textLimit || line.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                fail(id, "A card is one line of up to 60 characters."); return
            }
            let mine = (json["turn"] as? [Any])?.contains { $0 as? String == DemoAppsBackend.appUser } == true
            var updated = app
            updated.card = line == nil && !mine ? nil : AppCard(text: line, your_turn: mine, updated_at: Date().timeIntervalSince1970.rounded())
            messages[index].app = updated
            changed(["event": "reaction", "conversation_id": messages[index].conversation_id, "message_id": messages[index].id])
        // Who is in the apps of a chat: Dexter plays the game of his chat.
        case "app_present":
            data = ["apps": Self.present.filter { item in item.chat == conversationID && messages.contains { $0.id == item.message } }
                .map { ["conversation_id": $0.chat, "message_id": $0.message, "users": $0.users] }]
        case "voice_listened":
            guard let index = messages.firstIndex(where: { $0.id == text(json["message_id"]) }) else { fail(id, "The message is unavailable.", code: 404); return }
            if messages[index].listened == false, messages[index].sender_id != demoSelfID { messages[index].listened = true }
        case "save_draft":
            guard let index = conversations.firstIndex(where: { $0.id == conversationID }) else { fail(id, "The chat is unavailable.", code: 404); return }
            let value = text(json["text"]).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text(json["text"])
            if conversations[index].draft != value { conversations[index].draft = value; conversations[index].draft_at = Date().timeIntervalSince1970 }
            data = ["draft_at": conversations[index].draft_at ?? 0]
        case "media":
            let category = text(json["category"]).isEmpty ? "media" : text(json["category"])
            let items = messages.filter { m in
                m.conversation_id == conversationID && ((category == "voice" && m.media?.kind == .voice) || (category == "files" && m.media?.kind == .file) || (category == "media" && (m.photo_id != nil || m.media?.kind == .video))
                    || (category == "links" && SharedLink.of(m) != nil) || (category == "apps" && m.app != nil))
            }.reversed().map { $0 }
            let cursor = text(json["cursor"])
            let start = max(0, items.firstIndex { $0.id == cursor } ?? 0)
            let page = Array(cursor.isEmpty ? items.prefix(20) : items.dropFirst(start + 1).prefix(20))
            data = ["messages": page.map { encode(enriched($0)) }, "next_cursor": page.count == 20 ? (page.last?.id ?? "") : ""]
        default: break
        }
        reply(id, data)
    }

    // MARK: Scheduled messages

    /// Each chat's count in the list, as the server gives it.
    private func scheduledCounts() {
        for index in conversations.indices {
            let count = demoScheduled.filter { $0.item.conversation_id == conversations[index].id }.count
            conversations[index].scheduled_count = count > 0 ? count : nil
        }
    }
    /// At its time it goes, unless it was moved, sent or removed meanwhile.
    private func dueLater(_ item: ScheduledMessage) {
        let at = item.send_at
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, at - Date().timeIntervalSince1970) * 1_000_000_000))
            guard let self, let index = self.demoScheduled.firstIndex(where: { $0.item.id == item.id }), self.demoScheduled[index].item.send_at == at else { return }
            let entry = self.demoScheduled.remove(at: index)
            self.sendScheduled(entry)
            self.scheduledCounts()
            self.changed(["event": "scheduled", "conversation_id": item.conversation_id])
            self.changed(["event": "message", "conversation_id": item.conversation_id])
        }
    }
    private func sendScheduled(_ entry: (key: String, item: ScheduledMessage)) {
        next += 1
        var created = Message(id: String(next), conversation_id: entry.item.conversation_id, sender_id: demoSelfID, text: entry.item.text,
                              created_at: Date().timeIntervalSince1970, client_message_id: entry.key, reply_to_id: entry.item.reply_to_id)
        created.entities = entry.item.entities
        messages.append(created); sent[entry.key] = created
        previews()
    }

    // MARK: Invite links

    private func newCode() -> String { String((0..<22).map { _ in "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".randomElement()! }) }
    private func newLink(_ conversation: String, primary: Bool, title: String? = nil, expires: Double? = nil, limit: Int? = nil, approval: Bool = false) -> InviteLink {
        next += 1
        let code = newCode()
        let link = InviteLink(id: String(next), code: code, url: InviteCode.url(code), title: title, created_by: demoSelfID, creator_name: "You",
                              created_at: Date().timeIntervalSince1970, expires_at: expires, usage_limit: limit, requires_approval: approval, primary: primary)
        invites[conversation, default: []].insert(link, at: 0)
        return link
    }
    private func primaryLink(_ conversation: String) -> InviteLink {
        invites[conversation]?.first { $0.primary && !$0.revoked } ?? newLink(conversation, primary: true)
    }
    private func encoded(_ link: InviteLink) -> Any {
        var copy = link
        copy.pending = joinRequests.values.joined().filter { $0.invite_id == link.id }.count
        return encode(copy)
    }
    private func invite(_ op: String, _ json: [String: Any], _ conversation: String) -> [String: Any] {
        func gone() -> [String: Any] { ["error": "The link is invalid: it was revoked, expired or ran out of places.", "code": 404] }
        switch op {
        case "invite_action":
            let inviteID = text(json["invite_id"])
            switch text(json["action"]) {
            case "primary": return ["link": encoded(primaryLink(conversation))]
            case "reset":
                invites[conversation] = invites[conversation]?.map { var l = $0; if l.primary { l.revoked = true }; return l }
                return ["link": encoded(newLink(conversation, primary: true))]
            case "revoke":
                guard let index = invites[conversation]?.firstIndex(where: { $0.id == inviteID }) else { return ["error": "Link not found.", "code": 404] }
                invites[conversation]?[index].revoked = true
                if invites[conversation]?[index].primary == true { return ["link": encoded(newLink(conversation, primary: true))] }
                return ["link": encoded(invites[conversation]![index])]
            case "delete": invites[conversation]?.removeAll { $0.id == inviteID && $0.revoked }; return [:]
            case "delete_revoked": invites[conversation]?.removeAll { $0.revoked }; return [:]
            default: return ["error": "Invalid action."]
            }
        case "invite_save":
            let title = text(json["title"]).trimmingCharacters(in: .whitespaces)
            let expires = (json["expires_at"] as? Int).flatMap { $0 > 0 ? Double($0) : nil }
            let limit = json["usage_limit"] as? Int, approval = json["requires_approval"] as? Bool ?? false
            if let inviteID = json["invite_id"] as? String, let index = invites[conversation]?.firstIndex(where: { $0.id == inviteID }) {
                invites[conversation]?[index].title = title.isEmpty ? nil : title
                invites[conversation]?[index].expires_at = expires; invites[conversation]?[index].usage_limit = limit
                invites[conversation]?[index].requires_approval = approval
                return ["link": encoded(invites[conversation]![index])]
            }
            return ["link": encoded(newLink(conversation, primary: false, title: title.isEmpty ? nil : title, expires: expires, limit: limit, approval: approval))]
        case "invite_links":
            _ = primaryLink(conversation)
            let revoked = json["revoked"] as? Bool ?? false
            return ["links": (invites[conversation] ?? []).filter { $0.revoked == revoked }.map(encoded)]
        case "invite_joined":
            return ["users": [["id": "106", "name": name("106")]]]
        case "invite_resolve", "invite_join":
            guard let code = InviteCode.parse(text(json["code"])) else { return gone() }
            if code == DemoInvite.foreign {
                let joined = conversations.contains { $0.id == DemoInvite.foreignID }
                if op == "invite_join" {
                    if !joined {
                        var group = Conversation(id: DemoInvite.foreignID, peer_id: "", name: "Photo club", is_pinned: false, is_muted: false, is_archived: false, marked_unread: false)
                        group.kind = "group"; group.role = "member"; group.rights = 7
                        groupMembers[DemoInvite.foreignID] = [("107", "owner"), ("105", "member"), (demoSelfID, "member")]
                        next += 1
                        messages.append(Message(id: String(next), conversation_id: DemoInvite.foreignID, sender_id: demoSelfID, text: "", created_at: Date().timeIntervalSince1970,
                                                service: ServiceAction(type: "join", via: "link")))
                        conversations.insert(group, at: 0)
                    }
                    return ["conversation_id": DemoInvite.foreignID, "state": joined ? "member" : "joined"]
                }
                return ["conversation_id": DemoInvite.foreignID, "code": code, "title": "Photo club", "about": "Weekend photo walks and friendly critiques.",
                        "member_count": joined ? 3 : 2, "requires_approval": false, "member": joined, "requested": false]
            }
            guard let (owner, link) = invites.lazy.flatMap({ key, links in links.map { (key, $0) } }).first(where: { $0.1.code == code }), link.working() else { return gone() }
            // A link of one of my communities (DemoSpaces.swift): I am in it already.
            let community = spaces.title(owner)
            let member = conversations.contains { $0.id == owner } || community != nil
            if op == "invite_join" { return ["conversation_id": owner, "state": member ? "member" : link.requires_approval ? "requested" : "joined"] }
            var preview: [String: Any] = ["conversation_id": owner, "code": code, "title": conversations.first { $0.id == owner }?.name ?? community ?? "Group", "about": "",
                                          "member_count": groupMembers[owner]?.count ?? 1, "requires_approval": link.requires_approval, "member": member, "requested": false]
            if community != nil { preview["kind"] = "community" }
            return preview
        case "join_requests":
            let only = json["invite_id"] as? String
            return ["requests": (joinRequests[conversation] ?? []).filter { only == nil || $0.invite_id == only }.map { encode($0) }]
        case "join_request_decide":
            let all = json["all"] as? Bool ?? false, users = json["user_ids"] as? [String] ?? []
            let chosen = (joinRequests[conversation] ?? []).filter { all || users.contains($0.id) }
            joinRequests[conversation]?.removeAll { r in chosen.contains { $0.id == r.id } }
            guard json["approve"] as? Bool == true, !chosen.isEmpty else { return ["approved": [String](), "refused": [String]()] }
            groupMembers[conversation, default: []] += chosen.map { ($0.id, "member") }
            next += 1
            messages.append(Message(id: String(next), conversation_id: conversation, sender_id: demoSelfID, text: "", created_at: Date().timeIntervalSince1970,
                                    service: ServiceAction(type: "join", users: chosen.map(\.id), via: "request")))
            return ["approved": chosen.map(\.id), "refused": [String]()]
        case "join_request_cancel": return [:]
        default: return ["error": "Invalid request."]
        }
    }
}

/// `ChatTransport` over the demo server: frames are delivered after the server's delays, in order.
public final class DemoTransport: ChatTransport, @unchecked Sendable {
    public let frames: AsyncStream<ServerFrame>
    private var continuation: AsyncStream<ServerFrame>.Continuation?
    private let server: DemoChatServer
    private var closed = false
    public init(server: DemoChatServer) {
        self.server = server
        var stored: AsyncStream<ServerFrame>.Continuation?
        frames = AsyncStream { stored = $0 }
        continuation = stored
    }
    public func open(url: URL) async throws {
        await MainActor.run {
            server.emit = { [weak self] frame in
                guard let self, !self.closed else { return }
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(frame.delay * 1_000_000_000))
                    guard let self, !self.closed, let data = try? JSONSerialization.data(withJSONObject: frame.json), let text = String(data: data, encoding: .utf8),
                          let decoded = try? ChatProtocol.decode(text) else { return }
                    self.continuation?.yield(decoded)
                }
            }
        }
    }
    public func send(_ data: Data) async throws {
        guard !closed, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ChatError.transport("closed") }
        await MainActor.run { server.handle(json) }
    }
    public func close() { closed = true; continuation?.finish() }
}

public final class DemoTransportFactory: ChatTransportFactory, @unchecked Sendable {
    public let server: DemoChatServer
    public init(server: DemoChatServer) { self.server = server }
    public func make() -> ChatTransport { DemoTransport(server: server) }
}

/// The demonstration never talks to the API: a fixed ticket, or the configured error scenario.
public final class DemoSessionProvider: SessionProvider {
    public let scenario: DemoScenario
    public init(scenario: DemoScenario) { self.scenario = scenario }
    public func ticket() async throws -> ChatTicket {
        if scenario == .error { throw ChatError.ticket(code: 403, message: "Couldn't connect to the chat.") }
        return ChatTicket(ticket: "preview", url: URL(string: "ws://preview.invalid")!)
    }
    public func avatar(account: String) async throws -> String? { nil }
}

/// Demo attachments live in memory: the bundled photo plus whatever was sent during the session.
@MainActor public final class DemoMediaStore {
    public private(set) var photos: [String: Data] = [:]
    public private(set) var media: [String: MediaDraft] = [:]
    public init() {
        let placeholder = Data(base64Encoded: demoPhotoBase64)
        photos[demoPhotoID] = placeholder
        for picture in DemoPhoto.allCases { photos[picture.id] = picture.data ?? placeholder }
        media[DemoFile.id] = MediaDraft(id: DemoFile.id, kind: .file, name: DemoFile.name, size: Int64(DemoFile.pdf.count), bytes: DemoFile.pdf)
        if let video = DemoClip.data { media[DemoClip.id] = MediaDraft(id: DemoClip.id, kind: .video, name: DemoClip.name, size: Int64(video.count), metadata: DemoClip.metadata, bytes: video) }
    }
    /// How long the demonstration pretends an attachment goes up, for its ring; 0: at once.
    public var uploadSeconds: TimeInterval = 0
    func pretendUpload(_ progress: UploadProgress) async throws {
        guard uploadSeconds > 0 else { return }
        for step in 1...40 {
            try await Task.sleep(nanoseconds: UInt64(uploadSeconds / 40 * 1_000_000_000))
            progress(Double(step) / 40)
        }
    }
    public func put(photo id: String, jpeg: Data) { photos[id] = jpeg }
    public func put(media draft: MediaDraft) { media[draft.id] = draft }

}

/// The demonstration's invite links: one to a group the reader is not in.
public enum DemoInvite {
    public static let foreign = "DemoInvitePhotoClub2026x"
    public static let foreignID = "207"
    /// A public community the reader is not in: its link shows it and «Вступить».
    public static let community = "DemoInvitePairxNews2026x"
}
