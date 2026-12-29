import Foundation

private struct PollReply: Decodable { let message: Message }
private struct PollMessages: Decodable { let messages: [Message] }
private struct PollVotersReply: Decodable { let users: [GroupReader]; let next_cursor: String?; let count: Int }

/// Polls: sent through the outbox like any message; votes and closing answer with the message
/// as the reader now sees it; results others change come as a `poll` event and are read again for what is on screen.
extension ChatStore {
    public var pollsSupported: Bool { client.supports("polls") || demo != nil }

    /// Queues a poll in the open group; it goes out like a message and survives a lost connection.
    public func sendPoll(_ draft: PollDraft) {
        guard let selected, selected.isShared, draft.problem == nil, outboxReady else { return }
        if !hasRoomForWords() { setError(Strings.Store.waitSending); return }
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: selected.id, conversation_name: selected.name, is_saved: false,
                                  text: draft.question.trimmingCharacters(in: .whitespacesAndNewlines), displayText: "📊 " + draft.question, status: .sending)
        item.poll = draft
        Task { [weak self] in await self?.transmitKeepingDraft(item) }
    }

    /// Votes for `options` (empty takes the vote back). They are marked in the bubble at once (`layVote`); the shares, and
    /// what a quiz says of the answer, come with the server's.
    public func vote(_ messageID: String, options: [Int]) {
        guard let message = messages.first(where: { $0.id == messageID }), let poll = message.poll, !poll.closed else { return }
        if heldBack() { return }
        // A quiz is answered once, also while the answer is on its way.
        if poll.quiz, poll.voted || votesGoing[messageID] != nil { return }
        // A protected group's poll: my vote is my sealed reaction set (ChatStore+SealedPolls.swift).
        if isSealedPoll(message) { sealedVote(message, options: options); return }
        guard connected else { setError(Strings.Store.waitConnection); return }
        let token = layVote(message, poll, options)
        inTurn(["vote:" + messageID]) { [weak self] in
            guard let self else { return }
            // Changed again before it went: only the latest vote is cast.
            guard self.votesGoing[messageID]?.token == token else { return }
            do {
                let reply = try await self.client.request("vote_poll", ["message_id": messageID, "options": options], as: PollReply.self)
                guard !self.ended else { return }
                // Another vote cast meanwhile stays marked over this answer.
                if self.votesGoing[messageID]?.token == token { self.votesGoing[messageID] = nil }
                else if let counted = reply.message.poll { self.votesGoing[messageID]?.base = counted }
                self.messageChanged(id: reply.message.id, replacement: reply.message)
            } catch {
                guard !self.ended else { return }
                self.voteAnswered(messageID, token)
                self.stepFailed(error, in: message.conversation_id, or: Strings.Store.voteFailed)
                // Whether it was counted is not always known: the poll is read, the vote is not sent again.
                self.refreshPolls([messageID])
            }
        }
    }
    public func closePoll(_ messageID: String) {
        if let message = messages.first(where: { $0.id == messageID }), isSealedPoll(message) { sealedClosePoll(message); return }
        pollRequest("close_poll", messageID, ["message_id": messageID])
    }
    private func pollRequest(_ op: String, _ messageID: String, _ params: [String: Any]) {
        guard connected else { setError(Strings.Store.waitConnection); return }
        inTurn(["vote:" + messageID]) { [weak self] in
            guard let self else { return }
            do {
                let reply = try await self.client.request(op, params, as: PollReply.self)
                self.messageChanged(id: reply.message.id, replacement: reply.message)
            } catch { self.setError((error as? ChatError)?.message ?? Strings.Store.voteFailed) }
        }
    }
    /// Who voted for one option of an open poll, 50 at a time.
    public func pollVoters(_ messageID: String, option: Int, cursor: String? = nil) async throws -> (users: [GroupReader], next: String?, count: Int) {
        if let message = messages.first(where: { $0.id == messageID }), isSealedPoll(message) {
            return cursor == nil ? try await sealedPollVoters(message, option: option) : ([], nil, 0)
        }
        var params: [String: Any] = ["message_id": messageID, "option": option]
        if let cursor { params["cursor"] = cursor }
        let reply = try await client.request("poll_voters", params, as: PollVotersReply.self)
        return (reply.users, reply.next_cursor, reply.count)
    }
    /// Reads the open chat's polls again: after a `poll` event, and while open polls are on screen.
    public func refreshPolls(_ ids: [String]? = nil) {
        guard let chat = selected, connected else { return }
        let wanted = ids ?? loadedRows.filter { $0.poll.map { !$0.closed } ?? false }.map(\.id)
        // A protected group's polls are counted here, from the sets that come with the messages.
        let present = wanted.filter { id in loadedRows.contains { $0.id == id && $0.poll != nil && $0.sealed == nil } }
        guard !present.isEmpty else { return }
        Task { [weak self] in
            guard let self, let reply = try? await self.client.request("poll_results", ["conversation_id": chat.id, "message_ids": Array(present.prefix(50))], as: PollMessages.self),
                  self.selected?.id == chat.id else { return }
            for message in reply.messages { self.messageChanged(id: message.id, replacement: message) }
        }
    }
    /// Starts the 15-second reading of open polls for the chat just opened; it stops when the chat closes.
    func startPollTicker() {
        pollTicker?.cancel()
        guard selected?.isShared == true else { pollTicker = nil; return }
        pollTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self else { return }
                if self.active && self.foreground { self.refreshPolls() }
            }
        }
    }
}
