import Foundation

private struct StoryConversation: Decodable { let conversation: Conversation }

// MARK: - Replies to stories

extension ChatStore {
    /// A reply from the story viewer: a message in the personal chat with the author (opened if there is none yet),
    /// queued like any message, so it survives a lost connection and is never sent twice.
    /// `photo` (a JPEG) answers with a picture, with or without words; a sticker is sent as its emoji.
    public func sendStoryReply(author: String, authorName: String, story: String, text: String, photo: Data? = nil) async -> String? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty || photo != nil else { return Strings.StoryReply.write }
        if let photo, !MediaValidation.isJPEG(photo) || photo.count > MediaLimits.photoBytes { return Strings.Store.badPhoto }
        guard outboxReady else { return Strings.StoryReply.loading }
        let conversation: Conversation
        if let known = conversations.first(where: { $0.peer_id == author && !$0.isGroup && $0.is_saved != true }) {
            conversation = known
        } else {
            guard connected else { return Strings.StoryReply.noConnection }
            do { conversation = taken(try await client.request("create", ["user_id": author], as: StoryConversation.self).conversation) }
            catch { return (error as? ChatError)?.message ?? Strings.Store.openChatFailed }
        }
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: conversation.id, conversation_name: conversation.name.isEmpty ? authorName : conversation.name,
                                  is_saved: false, text: words, status: .sending,
                                  photo: photo.map { PhotoDraft(id: ChatIDs.messageKey(), image: $0.base64EncodedString()) })
        item.reply_to_story = StoryRef(user_id: author, story_id: story, kind: "reply")
        await transmitKeepingDraft(item)
        return nil
    }

    /// «Заблокировать» from the viewers of my story: the same block as in the chat, for someone who may have no chat yet.
    public func blockPerson(_ user: String) async -> String? {
        guard user != selfID else { return nil }
        guard connected else { return Strings.StoryReply.noConnection }
        do {
            _ = try await client.request("block", ["user_id": user, "blocked": true], as: EmptyPayload.self)
            refresh()
            return nil
        } catch { return (error as? ChatError)?.message ?? Strings.StoryReply.blockFailed }
    }
}
