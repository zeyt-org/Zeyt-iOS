import Foundation

// «Поделиться» from another app (Core/Share/ShareInbox.swift): the chats the Share Extension offers, and what it left,
// sent through the chat's queue as Android's ChatStore.share sends several files.

extension ChatStore {
    /// Where a share may go, as Android's «Отправить в…» offers it: Saved Messages, a dialog not blocked, a group or channel
    /// where I may write. Pinned first, as the list orders them; the archive after the rest.
    public func sharedChats() -> [SharedChat] {
        let chats = conversations.compactMap { c -> SharedChat? in
            if c.is_saved { return SharedChat(id: c.id, name: Strings.ChatList.notes, saved: true, group: false, media: true, archived: false, subtitle: nil) }
            if c.isShared {
                guard GroupRights.has(c.rights, GroupRights.send) else { return nil }
                return SharedChat(id: c.id, name: c.name, saved: false, group: true, media: GroupRights.has(c.rights, GroupRights.media), archived: c.is_archived == true,
                                  subtitle: c.member_count.map { Strings.Chat.membersCount($0) } ?? (c.isSection ? Strings.Share.communityChat : Strings.Share.group))
            }
            guard !c.blocked else { return nil }
            return SharedChat(id: c.id, name: c.name, saved: false, group: false, media: true, archived: c.is_archived == true,
                              subtitle: c.username.map { "@" + $0 }.flatMap { $0 == c.name ? nil : $0 })
        }
        return chats.filter { !$0.archived } + chats.filter(\.archived)
    }

    /// Sends one share: its words as the first file's caption, or as a message of their own; each file a message, in the
    /// order shared. False while it cannot go yet (the queue not read, or too full): it waits for the next time.
    /// `read` gives a file's bytes. True once every message is in the queue; the keys make a repeat the same messages.
    public func sendShared(_ entry: ShareEntry, read: (ShareEntry.Item) -> Data?) async -> Bool {
        guard demo == nil, outboxReady, entry.account == account, let chat = conversations.first(where: { $0.id == entry.conversation }) else { return false }
        var items: [PendingMessage] = []
        for (index, file) in entry.items.enumerated() {
            guard ChatIDs.isUUID(file.key), let bytes = read(file) else { continue }
            let words = index == 0 ? entry.text : ""
            var item = PendingMessage(key: file.key, conversation: chat.id, conversation_name: chat.name, is_saved: chat.is_saved, text: words, status: .sending)
            switch file.kind {
            case .photo:
                guard MediaValidation.isJPEG(bytes), bytes.count <= MediaLimits.photoBytes else { continue }
                item.photo = PhotoDraft(id: file.key, image: bytes.base64EncodedString())
            case .video, .file:
                guard !bytes.isEmpty, bytes.count <= MediaLimits.mediaBytes, let name = try? MediaValidation.safeMediaName(file.name) else { continue }
                let metadata = file.kind == .video ? AttachmentMetadata(width: file.width, height: file.height, duration: file.duration) : nil
                item.media = MediaDraft(id: file.key, kind: file.kind == .video ? .video : .file, name: name, size: Int64(bytes.count), metadata: metadata, bytes: bytes)
            }
            items.append(item)
        }
        if items.isEmpty, !entry.text.isEmpty, ChatIDs.isUUID(entry.textKey) {
            items.append(PendingMessage(key: entry.textKey, conversation: chat.id, conversation_name: chat.name, is_saved: chat.is_saved, text: entry.text, status: .sending))
        } else if let first = items.first, first.text.isEmpty, !entry.text.isEmpty {
            // The first file could not be read: the words go with the first that could.
            items[0].text = entry.text
        }
        let waiting = Set(pending.map(\.key))
        let new = items.filter { !waiting.contains($0.key) }
        let words = new.count { $0.kind == .words }, files = new.count - words
        guard words == 0 || hasRoomForWords(words), files == 0 || hasRoomForFiles(files) else { return false }
        // One after another, so they arrive in the order they were shared.
        holdDraft(chat.id)
        for item in items { await transmit(item) }
        releaseDraft(chat.id, after: Set(items.map(\.key)))
        return true
    }
}
