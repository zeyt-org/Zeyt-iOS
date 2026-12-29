import Foundation

/// Polls of protected group chats: the question and options are the sealed
/// message, each person's vote is in their sealed reaction set on it, and every device counts them. The server keeps
/// the sets and never reads them; it can hold a vote back, not forge or move one. A poll ends by its author's edit
/// (`closed`) or by its signed end; votes cast after that are not counted. Anonymous polls are not offered: a signed
/// vote shows who cast it.
extension ChatStore {
    /// The poll of a sealed message as the opened sets count it; nil for a message that is not one.
    func sealedPoll(_ message: Message) -> Poll? {
        guard var poll = message.poll, let entry = SealedEntry(message), let content = sealedKnown(entry, from: message.sender_id),
              let sealed = content.poll else { return nil }
        let votes = sealedVotes(message, sealed, content: content)
        var counts = Array(repeating: 0, count: sealed.options.count)
        for choices in votes.values { for choice in choices { counts[choice] += 1 } }
        let mine = votes[selfID] ?? []
        let ended = sealed.closed || sealed.closesAt.map { Double($0) / 1000 <= Date().timeIntervalSince1970 } == true
        poll.closed = ended
        poll.voted = !mine.isEmpty
        poll.total_voters = votes.count
        // As an open poll that is not anonymous: the shares once I voted or it ended; the right answer of a quiz too.
        poll.results_visible = poll.voted || ended
        poll.can_close = !ended && message.sender_id == selfID ? true : nil
        poll.options = sealed.options.enumerated().map { index, text in
            Poll.Option(text: text, voters: poll.results_visible ? counts[index] : 0, chosen: mine.contains(index),
                        correct: poll.results_visible && sealed.correctOption == index)
        }
        return poll
    }

    /// Who voted for what: each person's newest set on the message, its choices as the poll takes them, cast before it
    /// ended. A closed poll's end is the time its author signed the closing edit.
    private func sealedVotes(_ message: Message, _ poll: SealedContent.SealedPoll, content: SealedContent) -> [String: [Int]] {
        let closedAt = poll.closed ? content.sentAt : nil
        var out: [String: [Int]] = [:]
        for row in message.sealed_reactions ?? [] {
            guard let set = sealedReactionSets[row.entry_id], set.clientMessageID == (message.client_message_id ?? ""),
                  sealedReactionNewest[message.id + "|" + row.user_id]?.entry == row.entry_id,
                  poll.takes(set.castAt), closedAt.map({ set.castAt <= $0 }) ?? true,
                  let choices = poll.valid(set.choices), !choices.isEmpty else { continue }
            out[row.user_id] = choices
        }
        return out
    }

    /// Whether the message is a poll of a protected chat: its votes and end are sealed, not the server's.
    func isSealedPoll(_ message: Message) -> Bool { message.poll != nil && message.sealed != nil }

    /// Casts or takes back (`options` empty) my vote, as my whole reaction set on the poll. My options are marked at once;
    /// the counts follow as soon as the server has the set. A reaction is in the same set, and goes in turn with it
    /// (`carryReaction`): each starts from the set the one before it left there.
    func sealedVote(_ message: Message, options: [Int]) {
        guard connected else { setError(Strings.Store.waitConnection); return }
        // A reaction that waits goes by itself: the vote takes along only the emoji the server has.
        let message = unwished(message)
        guard let poll = message.poll else { return }
        let token = layVote(message, poll, options), who = message.id + "|" + selfID
        inTurn(["vote:" + message.id]) { [weak self] in
            guard let self else { return }
            // Changed again before it went: only the latest vote is cast.
            guard self.votesGoing[message.id]?.token == token else { return }
            var before = self.sealedReactionNewest[who], made: (revision: UInt64, entry: String)?
            do {
                // My set there may not be opened yet: its emoji would be lost.
                if self.sealedChats != nil {
                    try await self.openMissingReactions(on: self.loadedRows.first { $0.id == message.id } ?? message)
                    before = self.sealedReactionNewest[who]
                }
                if let params = try await self.sealedReaction(message, mine: nil, choices: options) {
                    made = self.sealedReactionNewest[who]
                    _ = try await self.client.request("react", params, as: EmptyPayload.self)
                    self.voteAnswered(message.id, token)
                    // The set the server has just taken counts here at once, before the message is read again.
                    self.sealedCount(params, on: message.id)
                } else { self.voteAnswered(message.id, token) }
            } catch {
                guard !self.ended else { return }
                // A set the server is not known to have does not count, nor does an emoji put from now on cast its vote.
                var taken = false
                if let made { taken = await self.sealedTaken(made, before: before, on: message, error) }
                guard !self.ended else { return }
                self.voteAnswered(message.id, token)
                if !taken { self.stepFailed(error, in: message.conversation_id, or: Strings.Store.voteFailed) }
            }
            guard !self.ended else { return }
            self.overlaySealed()
            self.refresh(ChatChange(event: "reaction", conversation_id: message.conversation_id, message_id: message.id))
            self.notify()
        }
    }

    /// Ends my poll: the same poll with `closed`, sealed in its place. Votes cast after this are not counted.
    func sealedClosePoll(_ message: Message) {
        guard message.sender_id == selfID, let entry = SealedEntry(message), sealedKnown(entry, from: message.sender_id)?.poll != nil else { return }
        guard connected else { setError(Strings.Store.waitConnection); return }
        runAction("close:" + message.id, messages: ["vote:" + message.id]) { [weak self] current in
            guard let self, let params = try await self.sealedReplacing(message, { $0.poll?.closed = true }) else { return }
            _ = try await self.client.request("edit", params, as: EmptyPayload.self)
            guard current() else { return }
            self.refresh(ChatChange(event: "edited", conversation_id: message.conversation_id, message_id: message.id))
        }
    }

    /// Who voted for one option, from the sets this device opened: the group's people by name.
    func sealedPollVoters(_ message: Message, option: Int) async throws -> (users: [GroupReader], next: String?, count: Int) {
        guard let entry = SealedEntry(message), let content = sealedKnown(entry, from: message.sender_id), let poll = content.poll else {
            return ([], nil, 0)
        }
        let voters = sealedVotes(message, poll, content: content).filter { $0.value.contains(option) }.map(\.key)
        guard !voters.isEmpty else { return ([], nil, 0) }
        let members = try await allGroupMembers(message.conversation_id)
        let named = Dictionary(members.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let users = voters.sorted().map { id in
            GroupReader(id: id, name: named[id]?.name ?? Strings.Group.formerMember, mobile_account_id: named[id]?.mobile_account_id)
        }
        return (users, nil, users.count)
    }
}
