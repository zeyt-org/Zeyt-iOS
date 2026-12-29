import Foundation

// In-app notifications: while the app is open the server
// sends no push, so a new message of another chat is told by a banner at the top of the screen, with a sound and a
// vibration. Which messages are worth one follows the server's pushes.

/// A new message worth a banner: the chat it came to, as the list has it, and the message itself.
public struct InAppNotice: Equatable, Sendable {
    public var conversation: Conversation
    public var message: Message
    /// It names me (a mention or «@все») or answers my message: what still sounds in a muted group.
    public var addressed: Bool
    /// Of a community's channel: the community, and the root of the thread or comments the message is in.
    public var space: String?
    public var thread: String?
    public init(conversation: Conversation, message: Message, addressed: Bool, space: String? = nil, thread: String? = nil) {
        self.conversation = conversation; self.message = message; self.addressed = addressed; self.space = space; self.thread = thread
    }
    /// A channel is titled with its community, as its push is.
    public var title: String { conversation.spaceTitle.map { $0 + " · " + conversation.name } ?? conversation.name }
    /// The line under the title: in a group «Автор: текст», as the push words it.
    public var text: String {
        // A protected chat's message this device could not read (in time): what its push says then.
        if message.sealed != nil, message.sealedState != .opened { return Strings.Push.newMessage }
        let body = listPreview(message)
        guard conversation.isShared, message.service == nil, let author = message.sender_name, !author.isEmpty else { return body }
        return Strings.InApp.authorText(author, body)
    }
}

public enum InAppNoticeRule {
    /// A message older than this when its event comes is no news: a socket that caught up after a pause.
    public static let fresh: TimeInterval = 60

    /// The banner a live message deserves, or nil. `open` is the chat on screen; `mine` tells my own messages that are known.
    public static func notice(_ message: Message, in chat: Conversation?, me: String, open: String?, mine: (String) -> Bool,
                              now: TimeInterval = Date().timeIntervalSince1970) -> InAppNotice? {
        guard let chat, !me.isEmpty, message.sender_id != me, chat.id == message.conversation_id, chat.id != open else { return nil }
        // Notes, a blocked person, a pending message request and a thread's message are no banner; a community's channel not on screen sends no message
        // event at all, only a hint (ChatStore+Spaces.swift).
        guard !chat.is_saved, !chat.blocked, !chat.isRequest, !chat.isSection, message.thread_id == nil else { return nil }
        guard now - message.created_at < fresh else { return nil }
        if let service = message.service {
            // Of a group's service lines only a pin announced aloud is news; a personal chat's call already rang.
            guard chat.isGroup, service.type == "pin", service.silent != true else { return nil }
        }
        let addressed = chat.isGroup && (message.mentions?.contains { $0.user_id == me } == true || message.reply_to_id.map(mine) == true)
        // A muted chat is silent, except a mention of me or a reply to me in a group.
        if chat.is_muted == true, !addressed { return nil }
        return InAppNotice(conversation: chat, message: message, addressed: addressed)
    }

    /// The banner of a mention of me in a community's channel or a thread over it, or nil. Muted, it is told all the same, as in a
    /// group; «Ничего» of the channel or the community is silent for the threads as well.
    public static func mention(_ message: Message, in section: SpaceSection, of space: Space, me: String, now: TimeInterval = Date().timeIntervalSince1970) -> InAppNotice? {
        guard !me.isEmpty, message.sender_id != me, message.conversation_id == section.id, message.service == nil,
              now - message.created_at < fresh, space.notifyLevel(section) != "none" else { return nil }
        return InAppNotice(conversation: SpaceLayout.conversation(space, section), message: message, addressed: true, space: space.id, thread: message.thread_id)
    }
}

/// My messages this session saw, newest last: whether a reply in a muted group answers me. The open chat's history adds
/// what was loaded; a reply to an older message of mine the phone never saw stays quiet there.
struct RecentIDs {
    private(set) var order: [String] = []
    private var set: Set<String> = []
    let limit: Int
    init(limit: Int = 500) { self.limit = limit }
    func contains(_ id: String) -> Bool { set.contains(id) }
    mutating func insert(_ id: String) {
        guard set.insert(id).inserted else { return }
        order.append(id)
        if order.count > limit { set.remove(order.removeFirst()) }
    }
    mutating func removeAll() { order = []; set = [] }
}

extension ChatStore {
    /// A live message event (not a catch-up): tells `onInAppNotice` when it deserves a banner. Called before the message
    /// moves the list, so the chat is as it was when the message came.
    func announce(_ given: Message) {
        let message = guardsChats ? protectedChats.taken(given) : given
        // One that is nobody's is announced as nobody's.
        if message.sealed == nil, message.sealedState == .unverified { return }
        if message.sender_id == selfID { ownMessages.insert(message.id); return }
        if announceInOpenSection(message) { return }
        guard let notice = inAppNotice(message) else { return }
        guard message.sealed != nil, message.sealedState != .opened else { onInAppNotice?(notice); return }
        announceSealed(message)
    }

    /// A mention in a channel this socket does not show, told by a hint without words (`event: space`, `mention`): the message is read
    /// for its banner. The community's page counts it by itself.
    func announceMention(space spaceID: String, section id: String, message messageID: String, thread: String?) {
        guard onInAppNotice != nil, foreground, !(active && attended && selected?.id == id && threadRoot == thread), !spacesState.announced.contains(messageID) else { return }
        spacesState.announced.insert(messageID)
        let run = runID
        Task { [weak self] in
            guard let self else { return }
            var space = self.space(spaceID)
            if space?.section(id) == nil { space = try? await self.loadSpace(spaceID) }
            // «Ничего»: nothing is even read for it.
            guard let space, let section = space.section(id), space.notifyLevel(section) != "none",
                  let message = try? await self.message(messageID, in: id, thread: thread), run == self.runID, self.foreground,
                  !(self.active && self.attended && self.selected?.id == id && self.threadRoot == thread),
                  let notice = InAppNoticeRule.mention(message, in: section, of: space, me: self.selfID) else { return }
            self.onInAppNotice?(notice)
        }
    }
    /// The channel left open under another tab, or under a thread, gets its messages whole, with no hint: a mention among them is told from the message.
    /// True: it is that channel's, and nothing else decides about it.
    private func announceInOpenSection(_ message: Message) -> Bool {
        guard let open = selected, open.isSection, open.id == message.conversation_id else { return false }
        guard onInAppNotice != nil, foreground, !(active && attended && threadRoot == message.thread_id), message.mentions?.contains(where: { $0.user_id == selfID }) == true,
              !spacesState.announced.contains(message.id), let space = open.space_id.flatMap({ self.space($0) }), let section = space.section(open.id),
              let notice = InAppNoticeRule.mention(message, in: section, of: space, me: selfID) else { return true }
        spacesState.announced.insert(message.id)
        onInAppNotice?(notice)
        return true
    }

    private func inAppNotice(_ message: Message) -> InAppNotice? {
        guard onInAppNotice != nil, foreground else { return nil }
        let chat = conversations.first { $0.id == message.conversation_id }
        let open = active && attended ? selected?.id : nil
        return InAppNoticeRule.notice(message, in: chat, me: selfID, open: open, mine: { [ownMessages, messages, selfID] id in
            ownMessages.contains(id) || messages.contains { $0.id == id && $0.sender_id == selfID }
        })
    }

    /// A protected chat's message comes as a block with no words: the banner waits until it is
    /// read, but no longer than `sealedNoticeWait` — reading may need the network for newer keys — and then says
    /// «Новое сообщение». By then the chat may be on screen, muted, or the app put away: the rule is asked again.
    private func announceSealed(_ message: Message) {
        guard sealedNoticesDue.insert(message.id).inserted else { return }
        let run = runID
        Task { [weak self] in
            guard let read = await self?.sealedRead([message]).first else { return }
            self?.announceRead(read, of: message, run: run)
        }
        Task { [weak self] in
            guard let wait = self?.sealedNoticeWait else { return }
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            self?.announceRead(message, of: message, run: run)
        }
    }

    /// Whichever comes first, what the message says or the end of the wait, is told; the other finds nothing due.
    private func announceRead(_ read: Message, of message: Message, run: Int) {
        guard sealedNoticesDue.remove(message.id) != nil, run == runID, var notice = inAppNotice(message) else { return }
        notice.message = read
        onInAppNotice?(notice)
    }
}

/// «Профиль → Уведомления → В приложении»: the banner, its sound and its vibration, each on unless turned off.
/// Kept on this phone: they are how this phone behaves, not the account's.
public enum InAppAlerts {
    public enum Setting: String, CaseIterable, Sendable { case banners = "inapp.banners.v1", sound = "inapp.sound.v1", vibrate = "inapp.vibrate.v1" }
    public static func isOn(_ setting: Setting, _ defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: setting.rawValue) as? Bool ?? true }
    public static func set(_ setting: Setting, _ value: Bool, _ defaults: UserDefaults = .standard) { defaults.set(value, forKey: setting.rawValue) }
}
