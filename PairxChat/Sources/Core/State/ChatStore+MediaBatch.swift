import Foundation

/// Photos and videos sent from the gallery or the review screen at once: in the order picked,
/// as one album (a grid) or one after another, with the caption on the album or on the first of them.
extension ChatStore {
    /// Whether picked items may go one after another: not while slow mode would refuse the second.
    public var separateMediaAllowed: Bool {
        guard let selected else { return false }
        return !SlowMode.holds(conversations.first { $0.id == selected.id } ?? selected)
    }

    /// HD photos (2560 px): where the media storage takes them; the older upload stops at 2048 px. The demonstration
    /// keeps them on the phone.
    public var hdPhotosSupported: Bool { storageOffered || demo != nil }

    /// The most items picked at once here: an album's ten, or one in a thread where the server takes no album and
    /// slow mode allows a single message.
    public var mediaPickLimit: Int { albumsSupported ? OutboxLimits.albumItems : (separateMediaAllowed ? OutboxLimits.albumItems : 1) }

    /// Sends `items` to the open chat `conversation` as they are, now (`sendMedia(_:caption:grouped:mentions:entities:using:)`).
    /// Returns false when nothing could be sent (the reason is on screen).
    @discardableResult
    public func sendMedia(_ items: [AlbumItemDraft], caption: String, grouped: Bool, to conversation: String, silent: Bool = false,
                          mentions tokens: [String: String] = [:], entities runs: [TextEntity] = []) -> Bool {
        // A bad item stops the whole send here: the picker is still open to change it.
        guard selected?.id == conversation, !items.isEmpty, items.allSatisfy({ problem($0, limit: fileLimit) == nil }) else {
            if let reason = items.lazy.compactMap({ self.problem($0, limit: self.fileLimit) }).first { setError(reason) }
            return false
        }
        let kinds = items.map { SendItem($0.photo != nil ? .photo : $0.media?.kind == .file ? .file : .video, bytes: $0.media?.byteCount) }
        guard let prepared = prepareSend(silent: silent, items: kinds, grouped: grouped, caption: caption) else { return false }
        guard prepared.left.isEmpty || prepared.slow else { cancelSend(prepared); if let reason = prepared.leftReason { setError(reason) }; return false }
        let sent = sendMedia(prepared.taken.map { items[$0] }, caption: caption, grouped: grouped, mentions: tokens, entities: runs, using: prepared)
        if !sent { cancelSend(prepared) } else if let reason = prepared.leftReason { setError(reason) }
        return sent
    }

    /// Sends `items` in their order into the chat `prepareSend` captured, whatever is on screen by now. `grouped` (and the
    /// server taking albums) makes them one album; otherwise each is its own message, the next sent only once the one before
    /// is done, so they arrive in order. The reply goes with the album or the first message.
    /// `entities`: the caption's formatting, offsets in `caption` as given.
    /// Returns false when nothing could be sent (the reason is on screen); the caller then gives the reply back (`cancelSend`).
    @discardableResult
    public func sendMedia(_ items: [AlbumItemDraft], caption: String, grouped: Bool, mentions tokens: [String: String] = [:], entities runs: [TextEntity] = [],
                          using prepared: PreparedSend) -> Bool {
        guard isCurrent(prepared), !items.isEmpty, outboxReady else { return false }
        // From here they wait for their places themselves (`enqueue`).
        reserved[prepared.id] = nil
        // What became too big only when it was made ready stays out, and is said; the others go.
        let reasons = items.map { problem($0, limit: prepared.bigFiles ? MediaFile.maxSize : Int64(MediaLimits.mediaBytes)) }
        let items = zip(items, reasons).filter { $0.1 == nil }.map(\.0)
        if let reason = reasons.compactMap({ $0 }).first { setError(reason) }
        guard !items.isEmpty else { return false }
        guard let messages = compose(items, caption: caption, grouped: grouped, mentions: tokens, entities: runs, using: prepared) else { return false }
        enqueue(messages, in: prepared)
        return true
    }

    /// The messages a send of `items` makes; nil, with the reason on screen, when the caption is too long. `placed`: the items
    /// are still being made ready and carry what is expected of them.
    func compose(_ items: [AlbumItemDraft], caption: String, grouped: Bool, mentions tokens: [String: String], entities runs: [TextEntity],
                 using prepared: PreparedSend, placed: Bool = false) -> [PendingMessage]? {
        let chat = known(prepared.conversation.id) ?? prepared.conversation
        let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.unicodeScalars.count <= OutboxLimits.textCodePoints else { setError(Strings.Error.messageTooLong); return nil }
        // Files (sent without compression) go one by one: an album holds photos and videos only.
        let asAlbum = items.count > 1 && grouped && prepared.albums && !items.contains { $0.media?.kind == .file }
        let batch = Array(items.prefix(!asAlbum && prepared.slow ? 1 : OutboxLimits.albumItems))
        if batch.count < items.count { setError((prepared.slow && !asAlbum ? SlowMode.hint(chat) : nil) ?? Strings.Attach.limit(OutboxLimits.albumItems)) }
        let mentions = chat.isShared && !tokens.isEmpty ? MentionScan.find(in: text, tokens: tokens) : []
        let entities = prepared.formatting ? TextEntity.trimmed(runs, in: caption) : []
        func message(key: String, first: Bool) -> PendingMessage {
            var item = prepared.message(key: key, text: first ? text : "", reply: first)
            if first, !text.isEmpty, !mentions.isEmpty { item.mentions = mentions }
            if first, !text.isEmpty, !entities.isEmpty { item.entities = entities }
            return item
        }
        var messages: [PendingMessage] = []
        if asAlbum {
            let album = batch.map { entry -> AlbumItemDraft in
                var copy = entry; copy.key = ChatIDs.isUUID(entry.key) ? entry.key : ChatIDs.messageKey(); if !placed { copy.media?.size = entry.media?.byteCount ?? 0 }; return copy
            }
            var item = message(key: album[0].key, first: true)
            item.album = album
            item.displayText = text.isEmpty ? AlbumText.label(album) : nil
            messages.append(item)
        } else {
            for (index, entry) in batch.enumerated() {
                var item = message(key: ChatIDs.isUUID(entry.key) ? entry.key : ChatIDs.messageKey(), first: index == 0)
                if let photo = entry.photo { item.photo = photo }
                if var media = entry.media {
                    if !placed { media.size = media.byteCount }
                    // The frame the picker took stays with the video: its bubble shows it until the server's preview.
                    if media.poster == nil { media.poster = entry.poster }
                    item.media = media
                }
                messages.append(item)
            }
        }
        return messages
    }

    /// Why this one cannot go; nil when it can.
    func problem(_ item: AlbumItemDraft, limit: Int64) -> String? {
        if let photo = item.photo {
            guard let jpeg = Data(base64Encoded: photo.image), MediaValidation.isJPEG(jpeg), jpeg.count <= MediaLimits.photoBytes else { return Strings.Store.badPhoto }
            return nil
        }
        guard let media = item.media, media.kind == .video || media.kind == .file, media.byteCount > 0 else { return Strings.Attach.someFailed }
        return media.byteCount <= (media.file != nil ? limit : Int64(MediaLimits.mediaBytes)) ? nil : Strings.Attach.tooLarge
    }
}
