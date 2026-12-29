import Foundation

/// What is picked, as the send is told of it before it is made ready.
public struct SendItem: Sendable {
    public enum Kind: Sendable { case photo, video, file }
    public var kind: Kind
    /// Of what goes as it is; nil when only the export will tell.
    public var bytes: Int64?
    public init(_ kind: Kind, bytes: Int64? = nil) { self.kind = kind; self.bytes = bytes }
}

/// Where and how something goes, taken at the tap on «Отправить» for what is ready only later — a video being exported, a
/// voice message being trimmed: the chat, its thread, the reply with its quote, «без звука» and slow mode are those of that
/// moment, wherever the person has gone since. Only another account makes it nothing.
public struct PreparedSend: Sendable {
    var id = UUID()
    public let conversation: Conversation
    /// The thread or the post's comments it goes into.
    public let thread: String?
    let silent: Bool
    let reply: Message?
    let quote: QuoteDraft?
    let origin: ReplyOrigin?
    /// What the server offered at that moment, and whether slow mode takes one message there.
    let albums: Bool
    let formatting: Bool
    let quotes: Bool
    let slow: Bool
    /// Files of up to 2 GiB may go.
    public let bigFiles: Bool
    /// Of the items named to `prepareSend`: those that go, in their order, those that do not fit, and why not.
    public var taken: [Int] = []
    public var left: [Int] = []
    public var leftReason: String?
    /// Whose it is, and the store's life at that moment (`mountRevision`).
    let account: String
    let mount: Int

    /// A message of the queue into that chat; `reply` for the one that carries the reply.
    func message(key: String, text: String, reply answers: Bool) -> PendingMessage {
        var item = PendingMessage(key: key, conversation: conversation.id, conversation_name: conversation.name, is_saved: conversation.is_saved, text: text,
                                  reply_to_id: answers ? reply?.id : nil, status: .sending)
        item.thread_id = thread
        if conversation.isShared { item.shared = true }
        if silent { item.silent = true }
        if answers, reply != nil, quotes { item.quote = quote; item.reply_to_conversation_id = origin?.conversation_id }
        return item
    }
}

extension ChatStore {
    /// Takes the open chat for a send that is made ready after this moment. The reply leaves the composer with it. nil when
    /// nothing may be sent now — the queue is not read yet, or slow mode holds the person (the reason is on screen): what
    /// was recorded or picked must then stay where it is.
    ///
    /// `items`: everything that would stop them later is asked now, while the person still has them before them. What fits is
    /// `taken`, the rest `left` with the reason; none fitting is a refusal. Their places in the queue are kept for them until
    /// `sendMedia` or `cancelSend`. `place`: the chat and thread they were picked in, when another is open by now; the reply
    /// being written is that one's and stays.
    public func prepareSend(silent: Bool = false, items: [SendItem] = [], grouped: Bool = false, caption: String = "",
                            to place: (chat: Conversation, thread: String?)? = nil) -> PreparedSend? {
        guard outboxReady, let chat = place.map({ known($0.chat.id) ?? $0.chat }) ?? selected, slowModeAllows(chat) else { return nil }
        let thread = place.map(\.thread) ?? threadRoot
        guard !items.isEmpty else { return capture(chat, thread: thread, silent: silent, reply: place == nil) }
        guard caption.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count <= OutboxLimits.textCodePoints else { setError(Strings.Error.messageTooLong); return nil }
        let limit = fileLimit
        var taken: [Int] = [], left: [Int: String] = [:]
        for (index, item) in items.enumerated() {
            if item.kind != .photo, let bytes = item.bytes, bytes > limit { left[index] = Strings.Attach.tooLarge } else { taken.append(index) }
        }
        let album = taken.count > 1 && grouped && albumsOffered && thread == nil && !taken.contains { items[$0].kind == .file }
        // Slow mode takes one message; a send, ten items; the queue, what it has room for — with a connection each separate
        // message holds one place at a time, without one all of them wait in it.
        let free = OutboxLimits.items - placesTaken
        let slow = SlowMode.holds(chat)
        var most = OutboxLimits.albumItems, reason = Strings.Attach.limit(OutboxLimits.albumItems)
        if !album, !connected, free < most { most = free; reason = Strings.Store.waitSending }
        if free <= 0 { most = 0; reason = Strings.Store.waitSending }
        if !album, slow, most > 1 { most = 1; reason = SlowMode.hint(chat) ?? reason }
        for index in taken.dropFirst(max(0, most)) { left[index] = reason }
        taken = Array(taken.prefix(max(0, most)))
        let why = left.min { $0.key < $1.key }?.value
        guard !taken.isEmpty else { setError(why ?? Strings.Store.waitSending); return nil }
        var prepared = capture(chat, thread: thread, silent: silent, reply: place == nil)
        prepared.taken = taken; prepared.left = left.keys.sorted(); prepared.leftReason = why
        reserved[prepared.id] = (album || connected ? 1 : taken.count, Date())
        return prepared
    }
    /// For a recording: it cannot be made again, so neither slow mode (the server's to refuse) nor a queue not read yet stops
    /// it here. nil only when no chat is open.
    public func prepareRecording() -> PreparedSend? { selected.map { capture($0, thread: threadRoot, silent: false, reply: true) } }
    /// The send did not come about (the export failed, it was refused): the reply returns to the composer it was taken from,
    /// unless another was begun there.
    public func cancelSend(_ prepared: PreparedSend) {
        reserved[prepared.id] = nil
        guard isCurrent(prepared), let answered = prepared.reply, selected?.id == prepared.conversation.id, threadRoot == prepared.thread,
              reply == nil, editing == nil else { return }
        reply = answered
        replyQuote = prepared.quote; replyOrigin = prepared.origin
        notify()
    }
    /// Whether it is still this account's.
    func isCurrent(_ prepared: PreparedSend) -> Bool { prepared.account == account && prepared.mount == mountRevision }

    var albumsOffered: Bool { client.offers("albums") || demo != nil }
    private func capture(_ chat: Conversation, thread: String?, silent: Bool, reply answers: Bool) -> PreparedSend {
        let taken = PreparedSend(conversation: chat, thread: thread, silent: silent && silentSupported, reply: answers ? reply : nil, quote: answers ? replyQuote : nil,
                                 origin: answers ? replyOrigin : nil, albums: albumsOffered && thread == nil, formatting: formattingSupported, quotes: quotesSupported,
                                 slow: SlowMode.holds(conversations.first { $0.id == chat.id } ?? chat), bigFiles: bigFilesSupported, account: account, mount: mountRevision)
        if answers, reply != nil { reply = nil; notify() }
        return taken
    }
    /// A recording sent at once from the open chat. Slow mode is the server's to refuse here: it is then in the queue, not lost.
    func captured(_ send: (PreparedSend) -> String?) -> String? {
        guard let prepared = prepareRecording() else { return nil }
        let key = send(prepared)
        if key == nil { cancelSend(prepared) }
        return key
    }

    /// Whether the queue takes it now: each kind has its own places (`OutboxLimits`).
    func hasRoom(for item: PendingMessage, among others: [PendingMessage]? = nil) -> Bool {
        let queued = (others ?? pending).filter { !unkept.contains($0.key) && $0.key != item.key }
        switch item.kind {
        case .words: return wordsTaken(among: queued) < OutboxLimits.texts
        case .file: return filesTaken(among: queued) < OutboxLimits.items
        case .recording:
            let recordings = queued.filter(\.isRecording)
            guard recordings.count < OutboxLimits.recordings else { return false }
            return (recordings + [item]).reduce(0) { $0 + ($1.media?.byteCount ?? 0) } <= Int64(OutboxLimits.recordingsBytes)
        }
    }

    /// Places for files already taken: by what is in the queue, what is being written down, and what was promised (for half an
    /// hour at most: a screen that went without a word gives them back).
    var placesTaken: Int {
        reserved = reserved.filter { Date().timeIntervalSince($0.value.since) < 1_800 }
        return filesTaken(among: pending.filter { !unkept.contains($0.key) }) + reserved.values.reduce(0) { $0 + $1.places }
    }
    private func filesTaken(among queued: [PendingMessage]) -> Int {
        queued.count { $0.kind == .file } + stagingDrafts.values.count { !$0.attachments.isEmpty }
    }
    private func wordsTaken(among queued: [PendingMessage]) -> Int {
        queued.count { $0.kind == .words } + stagingDrafts.values.count { $0.attachments.isEmpty }
    }
    /// Whether the queue takes so many more messages with files.
    func hasRoomForFiles(_ many: Int = 1) -> Bool { placesTaken + many <= OutboxLimits.items }
    /// Whether the queue takes so many more messages without a file: a text, a sticker, a poll, an app, a forward.
    public func hasRoomForWords(_ many: Int = 1) -> Bool {
        wordsTaken(among: pending.filter { !unkept.contains($0.key) }) + many <= OutboxLimits.texts
    }
    /// A message the device did not write down stays in its chat, in memory, to be sent again or deleted.
    func keepUnsent(_ item: PendingMessage, _ reason: String) {
        var copy = item
        copy.status = .failed; copy.error = reason
        unkept.insert(item.key)
        upsertPending(copy)
        notify()
    }

    /// Sends the messages of one prepared send one after another. They are seen at once (`awaitingTurn`) and go to the queue
    /// as it has room. What is being written in the chat's field is something else: its draft stays (`holdDraft`).
    func enqueue(_ messages: [PendingMessage], in prepared: PreparedSend) {
        let chat = prepared.conversation.id, mount = mountRevision
        awaitingTurn += messages
        sendingHere(messages.first)
        holdDraft(chat)
        notify()
        Task { [weak self] in
            for item in messages {
                var done = Delivery.full
                // The connection may go in the middle: what does not fit the queue then waits here for room, also when the room
                // there seemed to be was taken while it was being written down. It was lost.
                while done == .full {
                    while let store = self, store.mountRevision == mount, store.awaitingTurn.contains(where: { $0.key == item.key }), !store.hasRoom(for: item) {
                        try? await Task.sleep(nanoseconds: 300_000_000)
                    }
                    guard let self, self.mountRevision == mount else { return }
                    // Cancelled before its turn came.
                    guard self.awaitingTurn.contains(where: { $0.key == item.key }) else { done = .kept; break }
                    done = await self.deliver(item) { self.slowModeSent(chat) }
                    if done == .full { try? await Task.sleep(nanoseconds: 100_000_000) }
                }
                guard let self, self.mountRevision == mount else { return }
                // Into the queue it left `awaitingTurn` (`upsertPending`); not kept, it could not be saved. Said, never silent.
                if done == .refused, self.awaitingTurn.contains(where: { $0.key == item.key }) {
                    self.awaitingTurn.removeAll { $0.key == item.key }
                    // A recording cannot be made again: it stays in the chat, in memory, to be sent again or deleted.
                    if item.isRecording { self.keepUnsent(item, self.outboxError) }
                    self.setError(self.outboxError.isEmpty ? Strings.Store.saveFailed : self.outboxError)
                }
            }
        }
        releaseDraft(chat, after: Set(messages.map(\.key)))
    }
}
