import Foundation

// Forwarding to several chats at once, with a comment: nothing is opened, each chat gets the
// comment and then the messages. Every message has its own key from the start, so a repeat sends nothing twice.

/// What one chat is to get, in its order.
public struct ForwardJob: Equatable, Sendable {
    public let chat: Conversation
    public let items: [PendingMessage]
}

public struct ForwardOutcome: Sendable {
    public var sent: [Conversation] = []
    /// Where it waits in the queue for the connection.
    public var waiting: [Conversation] = []
    /// What did not go, as it is to be sent again (`resend`), and the last reason said.
    public var failed: [ForwardJob] = []
    public var reason: String?
}

extension ChatStore {
    /// The most chats at once.
    public static let forwardTargets = 20
    /// How long a comment whose fate is not known holds its chat's messages, before the chat counts as not reached.
    static var forwardPatience: TimeInterval = 60

    /// Why these messages cannot go to a chat, as far as this device knows; nil when they may.
    public func forwardObstacle(_ messageIDs: [String], to target: Conversation) -> String? {
        obstacle(selection(messageIDs), to: target)
    }
    private func obstacle(_ sources: [Message], to target: Conversation) -> String? {
        if target.blocked { return Strings.Chat.forwardReadOnly }
        if target.isShared {
            guard GroupRights.has(target.rights, GroupRights.send) else { return Strings.Chat.forwardReadOnly }
            let carries = sources.contains { $0.photo_id != nil || $0.media != nil || $0.file != nil || $0.sticker != nil || $0.app != nil }
            if carries, !GroupRights.has(target.rights, GroupRights.media) { return Strings.Chat.forwardUnavailable }
            if let wait = SlowMode.wait(target, now: Date().timeIntervalSince1970) { return Strings.Slow.wait(SlowMode.left(wait)) }
        }
        // A poll goes to groups only, and not one that shows its voters.
        if sources.contains(where: { $0.poll.map { !$0.anonymous || !target.isShared } ?? false }) { return Strings.Chat.forwardUnavailable }
        if forwardsByHand(sources, to: target) {
            let seals = sealsInto(target)
            for source in sources {
                guard let content = forwardable(source), seals || content.files.isEmpty else { return Strings.Chat.forwardUnavailable }
            }
            // Out of a protected chat each is a message of its own: slow mode takes one.
            if sources.count > 1, SlowMode.holds(target) { return Strings.Chat.forwardUnavailable }
        }
        return nil
    }
    /// Slow mode takes one message at a time there: the messages go without the comment.
    public func forwardLeavesComment(_ target: Conversation) -> Bool { SlowMode.holds(target) }

    /// Forwards the messages to every chat of `targets` (and to Saved Messages, made on demand, with `saved`), staying
    /// where the person is. `entities`: the comment's formatting, offsets in `comment` as given. False when nothing was
    /// taken, the reason on screen; else `done` says how it ended.
    @discardableResult
    public func forward(_ messageIDs: [String], to targets: [Conversation], saved toSaved: Bool = false, comment: String = "", entities runs: [TextEntity] = [],
                        done: @escaping @MainActor (ForwardOutcome) -> Void) -> Bool {
        let sources = selection(messageIDs)
        guard !sources.isEmpty, outboxReady else { return false }
        guard sources.count <= OutboxLimits.selected else { setError(SelectionText.tooMany); return false }
        var seen = Set<String>()
        let chats = targets.filter { seen.insert($0.id).inserted }
        guard !chats.isEmpty || toSaved, chats.count + (toSaved ? 1 : 0) <= Self.forwardTargets else { return false }
        let text = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.unicodeScalars.count <= OutboxLimits.textCodePoints else { return false }
        let entities = formattingSupported ? TextEntity.trimmed(runs, in: comment) : []
        // What each says is taken now, while it is at hand: the chat may be left.
        let contents = Dictionary(sources.compactMap { source in signed(source).map { (source.id, $0) } }, uniquingKeysWith: { first, _ in first })

        var outcome = ForwardOutcome()
        var jobs: [ForwardJob] = []
        func add(_ chat: Conversation) {
            let reason = obstacle(sources, to: chat)
            guard reason == nil, let items = items(sources, contents, to: chat, text: text, entities: entities) else {
                outcome.failed.append(ForwardJob(chat: chat, items: []))
                outcome.reason = reason ?? Strings.Chat.forwardUnavailable
                return
            }
            jobs.append(ForwardJob(chat: chat, items: items))
        }
        chats.forEach(add)
        if toSaved, let saved { add(saved) }
        hold(jobs)
        let needsSaved = toSaved && saved == nil
        let mount = mountRevision
        Task { [weak self] in
            if needsSaved, let self {
                do {
                    let made = try await self.client.request("create", ["user_id": self.selfID], as: ConversationResponse.self).conversation
                    guard self.mountRevision == mount else { return }
                    if let items = self.items(sources, contents, to: made, text: text, entities: entities) {
                        let job = ForwardJob(chat: made, items: items)
                        self.hold([job]); jobs.append(job)
                    }
                } catch {
                    guard self.mountRevision == mount else { return }
                    self.setError((error as? ChatError)?.message ?? Strings.Chat.forwardUnavailable)
                }
            }
            await self?.run(jobs, outcome, mount: mount, done: done)
        }
        return true
    }

    /// Sends again what did not go: the same messages under the same keys.
    public func resend(_ jobs: [ForwardJob], done: @escaping @MainActor (ForwardOutcome) -> Void) {
        let jobs = jobs.filter { !$0.items.isEmpty }
        guard !jobs.isEmpty, outboxReady else { return }
        hold(jobs)
        let mount = mountRevision
        Task { [weak self] in await self?.run(jobs, ForwardOutcome(), mount: mount, done: done) }
    }

    // MARK: What goes

    /// A message's content with whose words they are, for a copy this device makes itself; nil when it cannot be one.
    private func signed(_ source: Message) -> Data? {
        guard var content = forwardable(source), let chat = conversations.first(where: { $0.id == source.conversation_id }) ?? selected else { return nil }
        let earlier = source.forward_sender_name.flatMap { $0.isEmpty ? nil : $0 }
        let safeName: String?
        if let earlier {
            safeName = earlier
        } else if source.sender_id == selfID {
            safeName = nil
        } else {
            safeName = publicDisplayName(userID: source.sender_id, accountID: source.sender_account_id, fallback: source.sender_name ?? chat.name, in: chat)
        }
        content.forward = .init(fromName: safeName)
        return try? content.encoded()
    }

    /// Messages the server is to forward into a group not settled yet (`protectNewGroup`): what they say is taken now, for
    /// their sealed copies if it turns protected.
    func keepForwards(_ key: String, _ sources: [Message], to chat: Conversation) {
        guard groupSettles(chat.id) else { return }
        forwardsEither[key] = Dictionary(sources.compactMap { source in signed(source).map { (source.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    private func items(_ sources: [Message], _ contents: [String: Data], to chat: Conversation, text: String, entities: [TextEntity]) -> [PendingMessage]? {
        func message(_ key: String, _ text: String) -> PendingMessage {
            PendingMessage(key: key, conversation: chat.id, conversation_name: chat.name, is_saved: chat.is_saved, text: text, status: .sending)
        }
        let byHand = forwardsByHand(sources, to: chat)
        let forwards = sources.map { ForwardDraft(key: ChatIDs.messageKey(), message_id: $0.id, content: byHand ? contents[$0.id] : nil) }
        if byHand {
            guard forwards.allSatisfy({ $0.content != nil }) else { return nil }
            // The plain queue's entry is small (ChatStore+Actions.swift, `forward`).
            if !sealsInto(chat), forwards.reduce(0, { $0 + ($1.content?.count ?? 0) }) > OutboxLimits.manifestBytes / 3 { return nil }
        }
        var forward = message(forwards[0].key, "")
        forward.displayText = sources.count == 1 ? messageText(sources[0]) : SelectionText.forwarded(sources.count)
        if !byHand { keepForwards(forward.key, sources, to: chat) }
        if sources.count == 1, !byHand { forward.forward_message_id = sources[0].id } else { forward.forwards = forwards }
        guard !text.isEmpty, !forwardLeavesComment(chat) else { return [forward] }
        var comment = message(ChatIDs.messageKey(), text)
        if !entities.isEmpty { comment.entities = entities }
        return [comment, forward]
    }

    // MARK: How it goes

    private enum ForwardFate { case gone, queued, failed(String?), stopped }

    /// Shown in their chats and counted as waiting at once. Their drafts stay as they are: the server clears a chat's
    /// draft with every message, and these are not what was being written there.
    private func hold(_ jobs: [ForwardJob]) {
        for job in jobs {
            holdDraft(job.chat.id)
            for item in job.items where !awaitingTurn.contains(where: { $0.key == item.key }) && !pending.contains(where: { $0.key == item.key }) {
                awaitingTurn.append(item)
            }
            sendingHere(job.items.first)
        }
        notify()
    }

    private func run(_ jobs: [ForwardJob], _ start: ForwardOutcome, mount: Int, done: @MainActor (ForwardOutcome) -> Void) async {
        var outcome = start
        for job in jobs {
            var left = job.items, failure: String?, failed = false, queued = false
            while let item = left.first {
                switch await send(item, mount: mount) {
                case .stopped: return
                case .gone: left.removeFirst()
                case .queued: left.removeFirst(); queued = true
                case .failed(let reason): failed = true; failure = reason
                }
                if failed { break }
            }
            release(job, mount: mount)
            if failed {
                // Not in the queue, where they would take the others' room: they are in the outcome, to be sent again.
                awaitingTurn.removeAll { item in left.contains { $0.key == item.key } }
                for item in left where pending.contains(where: { $0.key == item.key && $0.status == .failed }) { removePending(item.key) }
                outcome.failed.append(ForwardJob(chat: job.chat, items: left))
                outcome.reason = failure ?? outcome.reason
            } else {
                slowModeSent(job.chat.id)
                if queued { outcome.waiting.append(job.chat) } else { outcome.sent.append(job.chat) }
            }
            notify()
        }
        done(outcome)
    }

    /// One message, once the queue has room, until its fate is known.
    private func send(_ item: PendingMessage, mount: Int) async -> ForwardFate {
        while mountRevision == mount, !pending.contains(where: { $0.key == item.key }), !hasRoom(for: item) {
            // Only what the person must decide on is there: nothing will make room.
            if !pending.contains(where: { $0.kind == item.kind && $0.status != .failed }), stagingDrafts.isEmpty { return .failed(Strings.Store.waitSending) }
            guard awaitingTurn.contains(where: { $0.key == item.key }) else { return .gone }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        guard mountRevision == mount else { return .stopped }
        // Cancelled before its turn came.
        guard awaitingTurn.contains(where: { $0.key == item.key }) || pending.contains(where: { $0.key == item.key }) else { return .gone }
        await transmit(item)
        guard mountRevision == mount else { return .stopped }
        // Still waiting: it could not be saved.
        if awaitingTurn.contains(where: { $0.key == item.key }) { return .failed(outboxError.isEmpty ? Strings.Store.saveFailed : outboxError) }
        let deadline = Date().addingTimeInterval(Self.forwardPatience)
        while mountRevision == mount, let now = pending.first(where: { $0.key == item.key }) {
            if now.status == .failed { return .failed(now.error) }
            // Without a connection it waits in the queue, which keeps the order.
            if !connected { return .queued }
            // It may be there already: it tries again by itself, and what follows it must not come first.
            if Date() > deadline { return .failed(now.error) }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return mountRevision == mount ? .gone : .stopped
    }

    /// The chat's draft goes back to the server once nothing of this is on its way there.
    private func release(_ job: ForwardJob, mount: Int) {
        releaseDraft(job.chat.id, after: Set(job.items.map(\.key)))
    }
}
