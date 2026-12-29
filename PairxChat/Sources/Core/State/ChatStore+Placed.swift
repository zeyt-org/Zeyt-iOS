import Foundation

/// One item of a send that is seen already and is still being made ready.
struct PreparingItem {
    var fraction: Double = 0
    /// Gives up the work on it.
    var stop: (() -> Void)?
}

/// Photos and videos seen in the chat at the tap on «Отправить», while they are still being made ready. The message has its
/// key, chat, caption, reply and place in the order from that moment; what was made takes its place without a jump.
extension ChatStore {
    /// How much of the ring making a video ready takes; its upload has the rest.
    static let preparingShare = 0.3

    /// Shows `items` as sent into the chat `prepareSend` captured. Each carries what is known of it: its keys, a picture, sizes,
    /// the length and the size expected. `picked`: what each is made of, so that the app closed meanwhile makes it anew. Then, for each still `isPreparing`, `mediaMade` or `mediaNotMade` must follow.
    /// False when nothing could be shown (the reason is on screen).
    @discardableResult
    public func placeMedia(_ items: [AlbumItemDraft], caption: String, grouped: Bool, mentions tokens: [String: String] = [:], entities runs: [TextEntity] = [],
                           picked: [String: PickedItem] = [:], using prepared: PreparedSend) -> Bool {
        guard isCurrent(prepared), !items.isEmpty, outboxReady,
              var messages = compose(items, caption: caption, grouped: grouped, mentions: tokens, entities: runs, using: prepared, placed: true) else { return false }
        // Between what was queued before and the whole millisecond the queue gives to whatever is written next.
        // A send taken back in this very millisecond keeps its place too: its record is told from this one by it.
        let before = ((pending + awaitingTurn).compactMap(\.queued_at) + pickedSends.values.flatMap(\.places)).max() ?? 0
        let first = max((Date().timeIntervalSince1970 * 1000).rounded(.down) - 0.5, before + 0.01)
        for index in messages.indices { messages[index].queued_at = first + Double(index) * 0.01 }
        let keys = messages.flatMap(Self.itemKeys)
        for key in keys { preparing[key] = PreparingItem() }
        let going = Set((pending + awaitingTurn).map(\.key))
        preparedShare = preparedShare.filter { going.contains($0.key) }
        awaitingTurn += messages
        sendingHere(messages.first)
        holdDraft(prepared.conversation.id)
        notify()
        placements[prepared.id] = messages.compactMap(\.queued_at)
        rememberPicked(picked, messages: messages, in: prepared)
        sendPlaced(messages.compactMap(\.queued_at), in: prepared)
        releaseDraft(prepared.conversation.id, after: Set(keys))
        return true
    }

    /// Whether the item with that key is still wanted: not cancelled, not left out, the account still the same.
    public func isPreparing(_ key: String) -> Bool { preparing[key] != nil }
    /// How to give up the work on an item when its message is cancelled or the account is left.
    public func whilePreparing(_ key: String, stop: @escaping () -> Void) { preparing[key]?.stop = stop }

    /// A video is being made ready: the message's ring moves.
    public func mediaProgress(_ key: String, _ fraction: Double) {
        guard let known = preparing[key], fraction > known.fraction, let item = placed(with: key) else { return }
        preparing[key]?.fraction = min(1, fraction)
        let keys = Self.itemKeys(item)
        let whole = keys.reduce(0) { $0 + (preparing[$1]?.fraction ?? 1) } / Double(keys.count)
        preparedShare[item.key] = Self.preparingShare
        onUploadProgress?(item.key, whole * Self.preparingShare)
    }

    /// The item is ready: it takes the place of what was shown, under the same keys. False when nobody waits for it any more.
    @discardableResult
    public func mediaMade(_ key: String, _ made: AlbumItemDraft, using prepared: PreparedSend) -> Bool {
        guard preparing[key] != nil, isCurrent(prepared), let index = awaitingTurn.firstIndex(where: { Self.itemKeys($0).contains(key) }) else { return false }
        if let reason = problem(made, limit: prepared.bigFiles ? MediaFile.maxSize : Int64(MediaLimits.mediaBytes)) { mediaNotMade(key, reason, using: prepared); return false }
        var message = awaitingTurn[index]
        func filled(photo: PhotoDraft?, media: MediaDraft?, poster: Data?) -> (PhotoDraft?, MediaDraft?) {
            var newPhoto = made.photo, newMedia = made.media
            // The bubble finds the picture it shows by these.
            if let photo { newPhoto?.id = photo.id }
            if let media { newMedia?.id = media.id }
            newMedia?.size = made.media?.byteCount ?? 0
            if newMedia?.kind == .video { newMedia?.poster = made.media?.poster ?? made.poster ?? poster }
            return (newPhoto, newMedia)
        }
        if let at = message.album?.firstIndex(where: { $0.key == key }), let shown = message.album?[at] {
            let (photo, media) = filled(photo: shown.photo, media: shown.media, poster: shown.poster)
            message.album?[at] = AlbumItemDraft(key: key, photo: photo, media: media, width: made.width ?? shown.width, height: made.height ?? shown.height, poster: made.poster ?? shown.poster)
        } else {
            (message.photo, message.media) = filled(photo: message.photo, media: message.media, poster: message.media?.poster)
        }
        awaitingTurn[index] = message
        preparing[key] = nil
        uploadEarly(message, key)
        notify()
        return true
    }

    /// The item could not be made ready: it leaves the chat with the reason on screen. The caption and the reply go with the
    /// next item of the same send, or back to the field when none is left.
    public func mediaNotMade(_ key: String, _ reason: String, using prepared: PreparedSend) {
        guard preparing[key] != nil, isCurrent(prepared), let index = awaitingTurn.firstIndex(where: { Self.itemKeys($0).contains(key) }) else { return }
        preparing[key] = nil
        sayNotMade(reason, of: prepared)
        defer { savePicked(prepared.id); notify() }
        var message = awaitingTurn[index]
        if var album = message.album, album.count > 1 {
            album.removeAll { $0.key == key }
            let share = preparedShare.removeValue(forKey: message.key)
            message.key = album[0].key
            preparedShare[message.key] = share
            if message.displayText != nil { message.displayText = AlbumText.label(album) }
            if album.count == 1 {
                message.album = nil; message.displayText = nil
                message.photo = album[0].photo; message.media = album[0].media
                if message.media?.poster == nil { message.media?.poster = album[0].poster }
            } else { message.album = album }
            awaitingTurn[index] = message
            return
        }
        awaitingTurn.remove(at: index)
        // Only the first message of a send carries them.
        guard !message.text.isEmpty || message.reply_to_id != nil else { return }
        if let next = awaitingTurn.firstIndex(where: { $0.queued_at.map { placements[prepared.id]?.contains($0) == true } ?? false }) {
            awaitingTurn[next].text = message.text
            awaitingTurn[next].mentions = message.mentions; awaitingTurn[next].entities = message.entities
            awaitingTurn[next].reply_to_id = message.reply_to_id; awaitingTurn[next].quote = message.quote
            awaitingTurn[next].reply_to_conversation_id = message.reply_to_conversation_id
            return
        }
        cancelSend(prepared)
        giveBack(message.text, to: prepared)
    }

    /// Words of a send that did not come about return to the field they would be written in, before what is there by now.
    public func giveBack(_ caption: String, to prepared: PreparedSend) {
        let words = caption.trimmingCharacters(in: .whitespacesAndNewlines), chat = prepared.conversation.id
        guard !words.isEmpty, isCurrent(prepared) else { return }
        func joined(_ now: String) -> String { now.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? words : words + "\n" + now }
        if let root = prepared.thread {
            if threadRoot == root, selected?.id == chat { drafts[chat] = joined(drafts[chat] ?? "") } else { threadState.drafts[root] = joined(threadState.drafts[root] ?? "") }
        } else {
            setChatDraft(chat, joined(chatDraft(chat)))
            draftChanged(chat, inChat: true)
        }
        draftRevision += 1
        notify()
    }

    /// Whether some of the message is still being made ready.
    func isPreparing(_ item: PendingMessage) -> Bool { Self.itemKeys(item).contains { preparing[$0] != nil } }
    static func itemKeys(_ item: PendingMessage) -> [String] { item.album?.map(\.key) ?? [item.key] }
    private func placed(with key: String) -> PendingMessage? { awaitingTurn.first { Self.itemKeys($0).contains(key) } }

    /// Its message was cancelled: the work on it stops.
    func stopPreparing(_ item: PendingMessage) {
        for key in Self.itemKeys(item) { preparing.removeValue(forKey: key)?.stop?() }
        forgetEarly(Self.itemKeys(item))
        savePicked(with: item.queued_at)
    }

    /// Whether something sent earlier into the chat is still on its way to the queue, so that what was written later waits for
    /// it. A big file holds nobody (`awaitTurn`), nor does one the queue has no room for: those in it would wait for ever.
    func placedEarlier(than mine: Double, in conversation: String) -> Bool {
        awaitingTurn.contains { other in
            guard other.conversation == conversation, let at = other.queued_at, at < mine, !other.hasBigFile else { return false }
            let sizes = (other.album ?? []).compactMap { $0.media?.size } + [other.media?.size ?? 0]
            return (sizes.max() ?? 0) <= Int64(MediaLimits.mediaBytes) && hasRoom(for: other)
        }
    }

    /// Sends what was placed one after another, each once it is ready and the queue has room. A message is known by its place:
    /// its key changes when the first item of an album falls out.
    func sendPlaced(_ places: [Double], in prepared: PreparedSend) {
        let chat = prepared.conversation.id, mount = mountRevision
        Task { [weak self] in
            for (index, place) in places.enumerated() {
                while true {
                    guard let self, self.mountRevision == mount else { return }
                    // Cancelled, or could not be made ready.
                    guard let item = self.awaitingTurn.first(where: { $0.queued_at == place }) else { break }
                    guard !self.isPreparing(item), self.hasRoom(for: item) else { try? await Task.sleep(nanoseconds: 50_000_000); continue }
                    // The place kept for it is the one it takes.
                    let left = places.count - index - 1
                    if let kept = self.reserved[prepared.id] { self.reserved[prepared.id] = left > 0 ? (min(kept.places, left), Date()) : nil }
                    let done = await self.deliver(item) {
                        self.slowModeSent(chat)
                        // It is in the queue: the record goes on without it.
                        self.savePicked(prepared.id)
                    }
                    if done == .full { try? await Task.sleep(nanoseconds: 100_000_000); continue }
                    guard self.mountRevision == mount else { return }
                    if done == .refused, self.awaitingTurn.contains(where: { $0.key == item.key }) {
                        self.awaitingTurn.removeAll { $0.key == item.key }
                        self.setError(self.outboxError.isEmpty ? Strings.Store.saveFailed : self.outboxError)
                        self.savePicked(prepared.id)
                        self.notify()
                    }
                    break
                }
            }
            guard let self, self.mountRevision == mount else { return }
            self.reserved[prepared.id] = nil; self.placements[prepared.id] = nil
        }
    }
}
