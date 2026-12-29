import Foundation

/// Stickers: a sticker goes to the chat on screen at once, through the outbox like a text,
/// with the reply the composer holds.
extension ChatStore {
    /// The server takes stickers; the demonstration does too.
    public var stickersSupported: Bool { client.supports("stickers") || demo != nil }
    /// The server keeps sets people make; the demonstration does too.
    public var stickerSetsSupported: Bool { client.supports("sticker_sets") || demo != nil }

    /// Whether the chat on screen takes a sticker from me: in a group it needs the right to attach, as a photo does; in a
    /// thread or a post's comments, the right to write there, as a text does (ChatStore+Threads.swift).
    public var canSendSticker: Bool {
        guard stickersSupported, let selected, !selected.blocked else { return false }
        // A community's chat asks for the right to attach as a group does (messaging-rs `send.rs`: a sticker is media there);
        // in a thread or comments the right to write there stands for the chat's own.
        let writes = threadRoot != nil ? mayWriteInThread : !selected.isShared || GroupRights.has(selected.rights, GroupRights.send)
        return writes && (!selected.isShared || GroupRights.has(selected.rights, GroupRights.media))
    }

    public func sendSticker(_ sticker: StickerRef) {
        guard let selected, canSendSticker, StickerCatalog.carries(sticker) || (StickerCatalog.isMade(sticker) && stickerSetsSupported), outboxReady else { return }
        if !hasRoomForWords() { setError(Strings.Store.waitSending); return }
        guard slowModeAllows(selected) else { return }
        stopTyping()
        StickerRecents.used(sticker)
        let replyTo = reply?.id
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: selected.id, conversation_name: selected.name, is_saved: selected.is_saved,
                                  text: sticker.emoji, reply_to_id: replyTo, displayText: sticker.label, status: .sending)
        item.sticker = sticker
        // Into the open thread or comments, as a text goes: without it the sticker went to the chat itself, unseen in the sheet.
        item.thread_id = threadRoot
        quoteReply(&item)
        Task { [weak self] in
            guard let self else { return }
            await self.transmitKeepingDraft(item) {
                self.slowModeSent(selected.id)
                if self.reply?.id == replyTo { self.reply = nil }
            }
        }
    }
}
