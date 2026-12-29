import Foundation

/// A placed send this device remembers over a restart (PickedRecord).
struct PickedSend {
    var record: PickedRecord
    let originals: [String: URL]
    let prepared: PreparedSend
    /// The places of its messages in the order: their keys change when the first item of an album falls out.
    let places: [Double]
    /// It came back after a restart: nobody is waiting before the screen for its outcome.
    var restored = false
    var told = false
}

/// How an item is made ready.
public struct PlacedWork {
    let key: String
    let make: @MainActor (_ turns: MakingTurns, _ progress: @escaping @Sendable (Double) -> Void) async throws -> AlbumItemDraft
    public init(key: String, make: @escaping @MainActor (_ turns: MakingTurns, _ progress: @escaping @Sendable (Double) -> Void) async throws -> AlbumItemDraft) {
        self.key = key; self.make = make
    }
}

extension ChatStore {
    // MARK: Making ready

    /// Makes the items of a placed send ready side by side, as `MakingTurns` lets them; each takes its place, or leaves the chat
    /// with the reason, as soon as it is done. Returns when all have. `ChatError` in `make` is a reason to be shown.
    public func makePlaced(_ works: [PlacedWork], using prepared: PreparedSend) async {
        let tasks = works.filter { isPreparing($0.key) }.map { work -> Task<Void, Never> in
            let key = work.key, turns = makingTurns
            let task = Task { @MainActor [weak self] in
                do {
                    let made = try await work.make(turns) { fraction in Task { @MainActor in self?.mediaProgress(key, fraction) } }
                    if self?.mediaMade(key, made, using: prepared) != true, let file = made.media?.file { try? FileManager.default.removeItem(at: file) }
                } catch {
                    self?.mediaNotMade(key, (error as? ChatError)?.message ?? (works.count == 1 ? Strings.Attach.photoPrepareFailed : Strings.Attach.someFailed), using: prepared)
                }
            }
            whilePreparing(key) { task.cancel() }
            return task
        }
        for task in tasks { await task.value }
    }

    // MARK: The record

    /// From now on the send is remembered. Without a source for each of its items it could not be made anew.
    func rememberPicked(_ items: [String: PickedItem], messages: [PendingMessage], in prepared: PreparedSend) {
        let keys = messages.flatMap(Self.itemKeys)
        guard demo == nil, pickedMedia != nil, keys.allSatisfy({ items[$0] != nil }) else { return }
        pickedSends[prepared.id] = PickedSend(record: PickedRecord(id: prepared.id, messages: messages, sources: items.mapValues(\.source), bigFiles: prepared.bigFiles),
                                              originals: items.compactMapValues(\.original), prepared: prepared, places: messages.compactMap(\.queued_at))
        savePicked(prepared.id)
    }

    /// Writes the record as the send is by then: without the messages that are in the queue or were taken back, and not at
    /// all once none is left. One write after another.
    func savePicked(_ id: UUID) {
        guard pickedSends[id] != nil else { return }
        let before = pickedWriting, mount = mountRevision, outbox = outbox
        pickedWriting = Task { [weak self] in
            await before?.value
            guard let self, self.mountRevision == mount, var send = self.pickedSends[id] else { return }
            var messages = self.awaitingTurn.filter { $0.queued_at.map(send.places.contains) == true }
            guard let first = messages.first else {
                self.pickedSends[id] = nil
                await outbox.removePicked(id)
                return
            }
            if self.sealedInQueue(first) { for index in messages.indices { messages[index].sealed = true } }
            send.record.messages = messages; send.record.trim()
            self.pickedSends[id] = send
            await outbox.keepPicked(send.record, originals: send.originals)
        }
    }
    /// The message at that place changed or left.
    func savePicked(with place: Double?) {
        guard let place, let id = pickedSends.first(where: { $0.value.places.contains(place) })?.key else { return }
        savePicked(id)
    }

    // MARK: After a restart

    /// What was being made ready when the app was closed is back in its chat, in its place, and is made ready again. Called
    /// once the queue is read; and when the archive is here, for what waits there.
    func restorePicked() async {
        guard demo == nil, let media = pickedMedia, outboxReady else { return }
        let mount = mountRevision
        let kept = await outbox.picked()
        if await outbox.takeDamaged() { outboxError = Strings.Outbox.queueDamaged; notify() }
        guard mountRevision == mount, !ended else { return }
        // Written for a chat turned protected since, or as the archive went and came: those of this run are known.
        pickedSends.keys.forEach(savePicked)
        // One that came to the queue as the app was closed is there, whole.
        let queued = Set((pending + awaitingTurn).flatMap(Self.itemKeys))
        for (found, originals) in kept.sorted(by: { ($0.record.messages.first?.queued_at ?? 0) < ($1.record.messages.first?.queued_at ?? 0) }) where pickedSends[found.id] == nil {
            var record = found
            record.messages = record.messages.filter { queued.isDisjoint(with: Self.itemKeys($0)) }
            record.trim()
            guard let first = record.messages.first, !record.keys.isEmpty else { await outbox.removePicked(record.id); continue }
            var chat = known(first.conversation) ?? Conversation(id: first.conversation, peer_id: "", name: first.conversation_name ?? "")
            if known(first.conversation) == nil, first.shared == true { chat.kind = "group" }
            let prepared = PreparedSend(id: record.id, conversation: chat, thread: first.thread_id, silent: first.silent == true, reply: nil, quote: nil, origin: nil, albums: first.album != nil,
                                        formatting: true, quotes: true, slow: SlowMode.holds(chat), bigFiles: record.bigFiles, account: account, mount: mountRevision)
            guard record.tries < PickedRecord.limit, record.keys.allSatisfy({ record.sources[$0] != nil }) else {
                tell(Strings.Attach.someFailed, of: chat)
                for message in record.messages { giveBack(message.text, to: prepared) }
                await outbox.removePicked(record.id)
                guard mountRevision == mount else { return }
                continue
            }
            for index in record.messages.indices { record.messages[index].status = .sending; record.messages[index].error = nil }
            for key in record.keys { preparing[key] = PreparingItem() }
            let places = record.messages.compactMap(\.queued_at)
            awaitingTurn += record.messages
            pickedSends[record.id] = PickedSend(record: record, originals: originals, prepared: prepared, places: places, restored: true)
            placements[record.id] = places
            reserved[record.id] = (first.album != nil || connected ? 1 : record.messages.count, Date())
            sendPlaced(places, in: prepared)
            makeAgain(record, originals, prepared, media)
        }
        notify()
    }

    private func makeAgain(_ record: PickedRecord, _ originals: [String: URL], _ prepared: PreparedSend, _ media: PickedMedia) {
        let id = record.id, mount = mountRevision, keys = record.messages.flatMap(Self.itemKeys)
        Task { [weak self] in
            for key in keys { if let shown = await media.shown(key, record.sources[key]!, original: originals[key]) { self?.show(shown, for: key, mount: mount) } }
        }
        Task { [weak self] in
            // Woken off the screen the app has seconds and no encoder: that is no try.
            while let self, self.mountRevision == mount, !self.foreground { try? await Task.sleep(nanoseconds: 300_000_000) }
            guard let self, self.mountRevision == mount, self.pickedSends[id] != nil else { return }
            self.pickedSends[id]?.record.tries += 1
            self.savePicked(id)
            await self.pickedWriting?.value
            await self.makePlaced(keys.map { key in
                PlacedWork(key: key) { turns, progress in
                    try await media.make(record.sources[key]!, original: originals[key], big: record.bigFiles, turns: turns, progress: progress)
                }
            }, using: prepared)
        }
    }

    /// The picture of an item not ready yet: the record keeps none.
    private func show(_ shown: AlbumItemDraft, for key: String, mount: Int) {
        guard mountRevision == mount, preparing[key] != nil, let index = awaitingTurn.firstIndex(where: { Self.itemKeys($0).contains(key) }) else { return }
        if let at = awaitingTurn[index].album?.firstIndex(where: { $0.key == key }) {
            if let image = shown.photo?.image { awaitingTurn[index].album?[at].photo?.image = image }
            awaitingTurn[index].album?[at].poster = shown.poster
        } else {
            if let image = shown.photo?.image { awaitingTurn[index].photo?.image = image }
            awaitingTurn[index].media?.poster = shown.poster ?? shown.media?.poster
        }
        notify()
    }

    /// Why an item of the send fell out: on the screen it was sent from, or, after a restart, as a notice, once for a send.
    func sayNotMade(_ reason: String, of prepared: PreparedSend) {
        guard let send = pickedSends[prepared.id], send.restored else { setError(reason); return }
        guard !send.told else { return }
        pickedSends[prepared.id]?.told = true
        tell(reason, of: prepared.conversation)
    }
    /// A notice that waits for a screen to show it.
    private func tell(_ reason: String, of chat: Conversation) {
        noticesWaiting.append((reason, chat.name))
        showNotices()
    }
    func showNotices() {
        guard let onNotice, !noticesWaiting.isEmpty else { return }
        let all = noticesWaiting; noticesWaiting = []
        for notice in all { onNotice(notice.title, notice.text) }
    }

    /// Whether the queue keeps the message in the archive alone, as `deliver` decides it.
    func sealedInQueue(_ item: PendingMessage) -> Bool {
        switch sealing(item.conversation, marked: item.sealed == true, shared: item.shared == true) {
        case .sealed: return true
        case .waits where protectedChats.holds(item.conversation): return true
        case .open, .waits: return item.sealed == true
        }
    }
}
