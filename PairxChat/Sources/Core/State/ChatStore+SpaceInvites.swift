import Foundation

/// What `space_invite` did: who got the invitation, who is already in the community, who takes no messages from me, and
/// whom my earlier invitation still waits for (not sent again).
public struct SpaceInviteResult: Decodable, Equatable, Sendable {
    public struct Sent: Decodable, Equatable, Sendable {
        public let user_id: String; public let conversation_id: String; public let message_id: String
        public init(user_id: String, conversation_id: String, message_id: String) { self.user_id = user_id; self.conversation_id = conversation_id; self.message_id = message_id }
    }
    /// A protected personal chat the server did not write into: this device seals the invitation there itself.
    public struct SealedTo: Decodable, Equatable, Sendable { public let user_id: String; public let conversation_id: String }
    /// What it seals: the card and, for an app that does not draw it, the link as words in my language.
    public struct Card: Decodable, Equatable, Sendable {
        public let space_id: String; public let code: String; public let title: String; public let photo: String?; public let text: String
    }
    public internal(set) var sent: [Sent]
    public let members: [String]
    public internal(set) var refused: [String]
    public let pending: [String]
    /// Left to this device by the server, before `inviteToSpace` sends them; empty in what it returns.
    public internal(set) var sealed: [SealedTo]
    public let card: Card?
    enum CodingKeys: String, CodingKey { case sent, members, refused, pending, sealed, card }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sent = try c.decodeIfPresent([Sent].self, forKey: .sent) ?? []
        members = try c.decodeIfPresent([String].self, forKey: .members) ?? []
        refused = try c.decodeIfPresent([String].self, forKey: .refused) ?? []
        pending = try c.decodeIfPresent([String].self, forKey: .pending) ?? []
        sealed = try c.decodeIfPresent([SealedTo].self, forKey: .sealed) ?? []
        card = try c.decodeIfPresent(Card.self, forKey: .card)
    }
}
private struct SpaceInviteAnswerReply: Decodable { let invite: SpaceInviteInfo; let conversation_id: String? }
private struct SpaceInviteSentReply: Decodable { let message: Message }
private struct SpaceInviteChatReply: Decodable { let conversation: Conversation }

/// Invitations to a community sent to personal chats: nobody is added; whoever
/// may invite sends the people they choose the community's link, and each joins or declines on the message. The answer
/// is the server's, so the inviter sees it too: it comes back as an `invite` event and the message is read again.
extension ChatStore {
    /// Sends the invitation to each of `people` in their personal chat with me. Into a protected chat the server writes
    /// nothing: where this device reads them, it seals the invitation there itself, with the
    /// card inside, and names the message to the server, which keeps its answer (`space_invite_sealed`). Those it could
    /// not send to are among `refused`, as the server's own.
    public func inviteToSpace(_ space: String, people: [String]) async throws -> SpaceInviteResult {
        var params: [String: Any] = ["space_id": space, "user_ids": people]
        let seals = features.contains("space_invites_sealed") && sealedReady
        if seals { params["sealed"] = true }
        var result = try await client.request("space_invite", params, as: SpaceInviteResult.self)
        let targets = result.sealed
        result.sealed = []
        guard !targets.isEmpty else { return result }
        guard seals, let card = result.card, card.space_id == space, SealedContent.Invite.isCode(card.code) else {
            result.refused += targets.map(\.user_id)
            return result
        }
        // One after another: each is sealed by its chat's group, and a few people take a moment, not a burst.
        for target in targets {
            if let message = await sealedInvite(card, to: target) {
                result.sent.append(.init(user_id: target.user_id, conversation_id: target.conversation_id, message_id: message))
            } else {
                result.refused.append(target.user_id)
            }
        }
        return result
    }

    /// One sealed invitation: the message, then its name to the server. nil when it did not go — or when nothing says
    /// that it went, which is not sent again (no repeat after an unknown result).
    private func sealedInvite(_ card: SpaceInviteResult.Card, to target: SpaceInviteResult.SealedTo) async -> String? {
        guard ChatIDs.isSnowflake(target.conversation_id), ChatIDs.isSnowflake(target.user_id) else { return nil }
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: target.conversation_id, text: String(card.text.prefix(OutboxLimits.textCodePoints)),
                                  status: .sending)
        item.sealed = true; item.no_link_preview = true
        item.space_invite = SpaceInviteInfo(space_id: card.space_id, code: card.code, title: card.title, photo: card.photo, recipient_id: target.user_id)
        do {
            // The chat as the server has it now, where this device knows it otherwise or not at all.
            if known(target.conversation_id)?.isProtected != true {
                let chat = taken(try await client.request("create", ["user_id": target.user_id], as: SpaceInviteChatReply.self).conversation)
                guard chat.id == target.conversation_id else { return nil }
            }
            // Only sealed: a chat this device does not see as protected gets nothing from here.
            guard let params = try await sealedSend(item, file: nil) else { return nil }
            let sent = try await client.request("send", params, as: SpaceInviteSentReply.self).message
            guard !sent.id.isEmpty else { return nil }
            await inviteSealed(card.space_id, message: sent.id)
            return sent.id
        } catch {
            return nil
        }
    }

    /// The server hears which message is the invitation, so that its answer is kept. Naming it again is no error, so a
    /// lost answer is asked again; if it never arrives, the card still shows and «Вступить» joins by its link.
    func inviteSealed(_ space: String, message: String) async {
        for attempt in 0..<3 {
            if (try? await client.request("space_invite_sealed", ["space_id": space, "message_id": message], as: SpaceInviteAnswerReply.self)) != nil { return }
            try? await Task.sleep(nanoseconds: UInt64(attempt + 1) * 700_000_000)
        }
    }

    /// The invited person's answer on the message: join (or ask to) or decline. Returns the community to open once joined.
    @discardableResult
    public func answerInvite(_ messageID: String, join: Bool) async throws -> String? {
        let shown = messages.first(where: { $0.id == messageID })
        let reply: SpaceInviteAnswerReply
        do {
            reply = try await client.request("space_invite_answer", ["message_id": messageID, "join": join], as: SpaceInviteAnswerReply.self)
        } catch let error as ChatError where error.code == 404 && join {
            // A sealed invitation the server never heard of (its sender's app did not name it): its link still opens
            // the community, as the link itself would.
            guard let message = shown, message.sealed != nil, let invite = message.invite, SealedContent.Invite.isCode(invite.code) else { throw error }
            // It opens the community itself; the card shows what happened, on this device.
            let joined = try await joinInvite(invite.code, community: true)
            if var changed = messages.first(where: { $0.id == messageID }) {
                changed.invite?.answer = joined.state == "requested" ? "requested" : "joined"
                messageChanged(id: messageID, replacement: changed)
            }
            return nil
        }
        if var message = messages.first(where: { $0.id == messageID }) {
            if message.sealed != nil, let card = message.invite {
                // Of a sealed one only the answer is the server's; the card stays the block's.
                if card.space_id == reply.invite.space_id { message.invite?.answer = reply.invite.answer; message.invite?.recipient_id = reply.invite.recipient_id }
            } else {
                message.invite = reply.invite
            }
            messageChanged(id: messageID, replacement: message)
        }
        guard reply.invite.answer == "joined" else { return nil }
        // Joined again right after leaving: mine again, as by a link.
        if let space = reply.conversation_id { spacesState.forgotten[space] = nil }
        return reply.conversation_id
    }

    /// An invitation in the open chat was answered (here or on another device, or by the person I invited): the
    /// message is read again for its answer.
    func inviteChanged(conversation: String, message: String) {
        guard selected?.id == conversation, connected, loadedRows.contains(where: { $0.id == message }) else { return }
        Task { [weak self] in
            guard let self, let page = try? await self.client.request("messages", ["conversation_id": conversation, "message_id": message], as: MessagePage.self),
                  self.selected?.id == conversation, let fresh = page.messages.first(where: { $0.id == message }) else { return }
            self.messageChanged(id: message, replacement: fresh)
        }
    }
}
