import Foundation

private struct PinnedReply: Decodable, RowsOfOneChat {
    var messages: [Message]; let only_me: [String]?
    mutating func keep(only chat: String) { messages.removeAll { $0.conversation_id != chat } }
}

/// Pinned messages: many per chat; in a group pinned by those with PIN, with
/// or without a notification; in a personal dialog for both or for me alone. The open chat keeps its pins newest
/// first; the list tells when they changed.
extension ChatStore {
    /// Reads the open chat's pins again when the list says they changed, or forgets them when no chat is open.
    func syncPins() {
        guard let chat = selected else {
            if !pins.isEmpty || !pinsSignature.isEmpty { pins = []; pinsOnlyMe = []; pinsSignature = ""; pinsRun += 1 }
            return
        }
        let signature = pinsSignature(of: chat)
        guard signature != pinsSignature else { return }
        pinsSignature = signature
        // The chat is opened again while a change made in it is on its way.
        let going = pinsGoing[chat.id]
        if chat.isSection, pins.contains(where: { $0.conversation_id != chat.id }) { pins = []; pinsOnlyMe = [] }
        if let shown = going?.laid { pins = shown.pins; pinsOnlyMe = shown.onlyMe }
        // Nothing tells of a community's channel whether it has any: they are asked for.
        if !chat.isSection, chat.pinned == nil, (chat.pinned_count ?? 0) == 0 {
            if going == nil { pins = []; pinsOnlyMe = [] }
            pinsRun += 1
            return
        }
        reloadPins()
    }
    /// The open chat's pins from the server.
    func reloadPins() {
        // Not read now, the next list reads them (`syncPins`): the signature stands only for what was.
        guard let chat = selected, connected else { pinsSignature = ""; return }
        pinsRun += 1
        let run = pinsRun, id = chat.id
        Task { [weak self] in
            let answer = try? await self?.client.request("pinned_messages", ["conversation_id": id], as: PinnedReply.self)
            guard let self, run == self.pinsRun, self.selected?.id == id else { return }
            guard let reply = answer else { self.pinsSignature = ""; return }
            // The server words nothing of a protected chat here either.
            let read = PinsState(pins: self.guardsChats ? reply.messages.map(self.protectedChats.taken) : reply.messages, onlyMe: Set(reply.only_me ?? []))
            // Changes still on their way are laid over what the server has.
            self.pinsGoing[id]?.confirmed = read
            let shown = self.pinsGoing[id]?.laid ?? read
            self.pins = shown.pins; self.pinsOnlyMe = shown.onlyMe
            self.notify()
        }
    }
    public func isPinned(_ messageID: String) -> Bool { pins.contains { $0.id == messageID } }

    /// Pins a message of the open chat: in a group for everyone (`silent` keeps the notification back); in a personal
    /// dialog for both or (`onlyMe`) for me alone.
    public func pin(_ messageID: String, silent: Bool = false, onlyMe: Bool = false) {
        guard let chat = selected, onlyMe ? !chat.isGroup : GroupRights.canPin(chat),
              let message = messages.first(where: { $0.id == messageID && $0.conversation_id == chat.id }), message.service == nil else { return }
        changePins(chat, ["message_id": messageID, "pinned": true, "silent": silent, "only_me": onlyMe && !chat.isGroup]) { state in
            if !state.pins.contains(where: { $0.id == message.id }) {
                state.pins.append(message); state.pins.sort { ChatIDs.before($1.id, $0.id) }
            }
            if onlyMe { state.onlyMe.insert(message.id) }
        }
    }
    /// Unpins one message, or (`messageID` nil) everything pinned that I may unpin.
    public func unpin(_ messageID: String?) {
        guard let chat = selected, GroupRights.canPin(chat) || (messageID.map { pinsOnlyMe.contains($0) } ?? !chat.isGroup) else { return }
        var params: [String: Any] = ["pinned": false]
        if let messageID { params["message_id"] = messageID } else { params["all"] = true }
        changePins(chat, params) { state in
            if let messageID { state.pins.removeAll { $0.id == messageID }; state.onlyMe.remove(messageID) }
            else { state.pins = []; state.onlyMe = [] }
        }
    }
    /// Shows a change of pins at once and sends it. Each one is laid over the pins the server is known to have, so that
    /// refusals, however many were on their way, leave just those. The pins are read again once the last change is answered:
    /// what came between them belongs to neither.
    private func changePins(_ chat: Conversation, _ params: [String: Any], apply: @escaping (inout PinsState) -> Void) {
        guard reachable else { setError(Strings.Store.waitConnection); return }
        var request = params; request["conversation_id"] = chat.id
        let change = UUID()
        var going = pinsGoing[chat.id] ?? PinsGoing(confirmed: PinsState(pins: pins, onlyMe: pinsOnlyMe))
        going.changes.append((id: change, apply: apply))
        pinsGoing[chat.id] = going
        // A page of pins asked for before this may not have it.
        pinsRun += 1
        layPins(chat.id, going.laid)
        notify()
        inTurn(["pins:" + chat.id]) { [weak self] in
            guard let self else { return }
            var failure: Error?
            do { _ = try await self.client.request("pin_message", request, as: EmptyPayload.self) } catch { failure = error }
            guard !self.ended else { return }
            self.pinsAnswered(chat.id, change, made: failure == nil)
            if let failure { self.stepFailed(failure, in: chat.id, or: Strings.Store.pinsFailed) }
            self.notify()
        }
    }
    private func pinsAnswered(_ id: String, _ change: UUID, made: Bool) {
        guard var going = pinsGoing[id], let place = going.changes.firstIndex(where: { $0.id == change }) else { return }
        let answered = going.changes.remove(at: place)
        // A page of pins asked for before the answer may not know it.
        pinsRun += 1
        if made {
            answered.apply(&going.confirmed)
            if let row = conversations.first(where: { $0.id == id }) {
                let now = pinned(row, going.confirmed)
                rowWishes[id]?["pinned"]?.settle(now); rowWishes[id]?["pinned_count"]?.settle(now)
            }
        }
        guard going.changes.isEmpty else { pinsGoing[id] = going; layPins(id, going.laid); return }
        pinsGoing[id] = nil
        let wishes = ["pinned", "pinned_count"].compactMap { rowWishes[id]?[$0] }
        forgetWish(id, "pinned"); forgetWish(id, "pinned_count")
        if let index = conversations.firstIndex(where: { $0.id == id }) {
            var row = conversations[index]
            for wish in wishes { wish.restore(&row) }
            conversations[index] = row
        }
        if let chat = selected, chat.id == id {
            pins = going.confirmed.pins; pinsOnlyMe = going.confirmed.onlyMe
            pinsSignature = pinsSignature(of: chat)
            reloadPins()
        }
        refresh()
    }
    /// The chat's row and, when it is open, its pins show `shown`.
    private func layPins(_ id: String, _ shown: PinsState) {
        if let index = conversations.firstIndex(where: { $0.id == id }) {
            var row = conversations[index]
            let now = pinned(row, shown)
            layRow(&row, \Conversation.pinned, to: now.pinned, op: "pinned")
            layRow(&row, \Conversation.pinned_count, to: now.pinned_count, op: "pinned_count")
            conversations[index] = row
        }
        guard let chat = selected, chat.id == id else { return }
        pins = shown.pins; pinsOnlyMe = shown.onlyMe
        pinsSignature = pinsSignature(of: chat)
    }
    /// The row with these pins, worded as a list would bring it: a protected chat's row has no words.
    private func pinned(_ row: Conversation, _ shown: PinsState) -> Conversation {
        var out = row
        out.pinned = shown.pins.first.map { PinnedMessage(id: $0.id, text: messageText($0)) }
        out.pinned_count = shown.pins.count
        return guardsChats ? protectedChats.taken([out])[0] : out
    }
    private func pinsSignature(of chat: Conversation) -> String {
        [chat.id, chat.pinned?.id ?? "", String(chat.pinned_count ?? (chat.pinned == nil ? 0 : 1))].joined(separator: "|")
    }
}
