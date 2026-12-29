import Foundation

/// A scheduled message: mine, waiting on the
/// server to be sent at its time. Port of ChatStoreScheduled.kt.
public struct ScheduledMessage: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var conversation_id: String
    public var text: String
    /// Unix seconds.
    public var send_at: Double
    public var entities: [TextEntity]?
    public var reply_to_id: String?
    public var silent: Bool?
    /// Why it could not go when it was due: it waits for me to send it again, move it or remove it.
    public var error: String?
    /// Its own key, and — in a protected chat — the block it waits as: the words
    /// are then opened by this device, and `text` is what they said once they are.
    public var client_message_id: String?
    public var sealed: Sealed?
    public struct Sealed: Codable, Equatable, Sendable {
        public var block: String
        public var group_id: String
    }
    public init(id: String, conversation_id: String, text: String, send_at: Double, entities: [TextEntity]? = nil, reply_to_id: String? = nil, silent: Bool? = nil, error: String? = nil) {
        self.id = id; self.conversation_id = conversation_id; self.text = text; self.send_at = send_at; self.entities = entities
        self.reply_to_id = reply_to_id; self.silent = silent; self.error = error
    }
    public var failure: String? { error.flatMap { $0.isEmpty ? nil : $0 } }
}

/// When a scheduled message goes: «Сегодня в 18:00», «Завтра в 9:05», «26 октября в 9:00», another
/// year with it.
public enum ScheduledTime {
    public static func text(_ sendAt: Double, now: Date = Date(), calendar: Calendar = .current) -> String {
        let at = Date(timeIntervalSince1970: sendAt)
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.locale; formatter.timeZone = calendar.timeZone
        func format(_ template: String) -> String { formatter.dateFormat = template; return formatter.string(from: at) }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: at)).day ?? 0
        let time = format("H:mm")
        if days == 0 { return Strings.Scheduled.todayAt(time) }
        if days == 1 { return Strings.Scheduled.tomorrowAt(time) }
        if calendar.component(.year, from: at) == calendar.component(.year, from: now) { return Strings.Scheduled.dateAt(format("d MMMM"), time) }
        return Strings.Scheduled.dateAt(format("d MMMM yyyy"), time)
    }
    /// The earliest moment one may be set to: a minute ahead.
    public static func earliest(now: Date = Date()) -> Date { now.addingTimeInterval(60) }
    /// The server keeps them a year ahead at most.
    public static func latest(now: Date = Date()) -> Date { now.addingTimeInterval(365 * 86_400) }
}

/// The lists read so far, by chat: the first to go first.
public struct ScheduledBook: Sendable {
    private var lists: [String: [ScheduledMessage]] = [:]
    public internal(set) var loading: String?
    public internal(set) var error = ""
    public init() {}

    public func of(_ conversation: String) -> [ScheduledMessage]? { lists[conversation] }
    mutating func put(_ conversation: String, _ items: [ScheduledMessage]) {
        lists[conversation] = items.sorted { ($0.send_at, $0.id.count, $0.id) < ($1.send_at, $1.id.count, $1.id) }
    }
    mutating func added(_ conversation: String, _ item: ScheduledMessage) {
        if let list = lists[conversation] { put(conversation, list.filter { $0.id != item.id } + [item]) }
    }
    mutating func removed(_ conversation: String, _ ids: Set<String>) {
        if let list = lists[conversation] { put(conversation, list.filter { !ids.contains($0.id) }) }
    }
    mutating func clear() { lists.removeAll(); loading = nil; error = "" }
}

private struct ScheduledList: Decodable { let messages: [ScheduledMessage]? }
private struct ScheduledOne: Decodable { let message: ScheduledMessage? }

/// «Отправить позже» is `schedule`; the chat's list is read when its page opens and again when the server says it changed
/// (`changed` «scheduled»: another device, or one went out).
extension ChatStore {
    /// «Отправить без звука» and «Отправить позже».
    public var silentSupported: Bool { client.offers("silent_messages") || demo != nil }
    public var scheduledSupported: Bool { client.supports("scheduled_messages") || demo != nil }

    /// «Отправить позже»: the composer's words, their formatting, mentions and reply go to the server to be sent at
    /// `sendAt`. Text only; the composer clears once the server has it.
    public func schedule(_ nativeText: String?, at sendAt: Date, mentions tokens: [String: String] = [:], entities runs: [TextEntity] = [], typed: String? = nil, silent: Bool = false) {
        // A comment or a thread's message is not scheduled: the server would post it to the chat itself.
        guard let target = selected, threadRoot == nil else { return }
        let raw = nativeText ?? drafts[target.id] ?? ""
        let words = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, editing == nil, photos[target.id] == nil, mediaDrafts[target.id] == nil, albums[target.id] == nil, scheduledSupported else { return }
        guard connected else { setError(Strings.Scheduled.offline); return }
        let entities = formattingSupported ? TextEntity.trimmed(runs, in: raw) : []
        let mentions = target.isShared ? MentionScan.find(in: words, tokens: tokens) : []
        // An answer lost on the way leaves the words in the field: sent again, they are the same message (`client_message_id`).
        let repeated = StagedDraft(conversation: target.id, thread: nil, text: words, attachments: [reply?.id].compactMap { $0 })
        let key = scheduling.flatMap { $0.draft == repeated ? $0.key : nil } ?? ChatIDs.messageKey()
        scheduling = (repeated, key)
        var message: [String: Any] = ["conversation_id": target.id, "text": words, "client_message_id": key]
        if let reply { message["reply_to_id"] = reply.id }
        if !entities.isEmpty { message["entities"] = TextEntity.payload(entities) }
        if !mentions.isEmpty { message["mentions"] = mentions.map(\.wire) }
        if silent && silentSupported { message["silent"] = true }
        let draft = typed ?? words
        // Into a protected chat it waits sealed, as it will go; the time signed inside is the time it is due.
        var waiting = PendingMessage(key: key, conversation: target.id, text: words, reply_to_id: reply?.id,
                                     status: .sending, entities: entities)
        waiting.silent = silent && silentSupported ? true : nil
        stopTyping()
        Task { [weak self] in
            guard let self else { return }
            await self.groupSettled(target.id)
            let result: ScheduledOne
            do {
                if let sealed = try await self.sealedSend(waiting, file: nil, at: sendAt) { message = sealed }
                result = try await self.client.request("schedule_message", ["message": message, "send_at": Int(sendAt.timeIntervalSince1970)], as: ScheduledOne.self)
            }
            catch {
                // A refusal is an answer: the next try is another message.
                if let code = (error as? ChatError)?.code, (400..<500).contains(code), self.scheduling?.key == key { self.scheduling = nil }
                self.setError((error as? ChatError)?.message ?? Strings.Scheduled.failed); return
            }
            if self.scheduling?.key == key { self.scheduling = nil }
            if var item = self.scheduledOf(result.message, in: target.id) {
                if item.sealed != nil { item.text = words; item.entities = entities.isEmpty ? nil : entities }
                self.scheduled.added(target.id, item)
                // The first try had reached the server after all, with the time picked then.
                if abs(item.send_at - sendAt.timeIntervalSince1970) > 1 { self.reschedule(target.id, item.id, at: sendAt) }
            }
            // As after a send: the reply goes, and the draft it was clears; what was typed after it meanwhile stays.
            if self.selected?.id == target.id {
                self.reply = nil
                if let left = Self.draft(self.drafts[target.id] ?? "", without: draft) { self.drafts[target.id] = left; self.draftChanged(target.id) }
            }
            self.notify()
        }
    }

    /// A scheduled message the server gave for a chat, as this device may show it there; nil: it names another chat.
    /// In a protected chat the server has none that waits in the open: such a one is nobody's, and none of its words
    /// are shown as mine. It stays in the list, to be removed. To one that is sealed the server adds nothing: what it
    /// says is in its block (`openedScheduled`).
    func scheduledOf(_ given: ScheduledMessage?, in conversation: String) -> ScheduledMessage? {
        guard let given, guardsChats else { return given }
        guard given.conversation_id == conversation else { return nil }
        let nobodys = given.sealed == nil
        guard !nobodys || isClosed(conversation) else { return given }
        var item = ScheduledMessage(id: given.id, conversation_id: conversation, text: nobodys ? Strings.Chat.sealedUnverified : "", send_at: given.send_at,
                                    reply_to_id: nobodys ? nil : given.reply_to_id, silent: given.silent, error: given.failure.map { _ in Strings.Scheduled.sendFailed })
        item.client_message_id = given.client_message_id
        item.sealed = given.sealed
        return item
    }

    /// Reads the chat's scheduled messages (its page opened, or the server said they changed).
    public func loadScheduled(_ conversation: String) {
        guard ChatIDs.isSnowflake(conversation), scheduledSupported else { return }
        scheduled.loading = conversation; scheduled.error = ""; notify()
        Task { [weak self] in
            guard let self else { return }
            do {
                let list = try await self.client.request("scheduled_messages", ["conversation_id": conversation], as: ScheduledList.self)
                var items = (list.messages ?? []).filter { ChatIDs.isSnowflake($0.id) }.compactMap { self.scheduledOf($0, in: conversation) }
                // A protected chat's wait as blocks: this device opens each for the list (ChatStore+Sealed.swift).
                for index in items.indices where items[index].sealed != nil { items[index] = await self.openedScheduled(items[index]) }
                self.scheduled.put(conversation, items)
            } catch { self.scheduled.error = (error as? ChatError)?.message ?? Strings.Scheduled.loadFailed }
            if self.scheduled.loading == conversation { self.scheduled.loading = nil }
            self.notify()
        }
    }

    /// The server said this chat's scheduled messages changed: a list already read is read again.
    func scheduledChanged(_ conversation: String) {
        if scheduled.of(conversation) != nil { loadScheduled(conversation) }
    }

    /// «Отправить сейчас»: it goes in a moment and arrives as any message.
    public func sendScheduledNow(_ conversation: String, _ id: String) {
        // A sealed one is signed for the time it was due: sent now it goes as a new message, signed for now.
        if let item = scheduled.of(conversation)?.first(where: { $0.id == id }), item.sealed != nil {
            guard !item.text.isEmpty else { setError(Strings.Scheduled.sendFailed); return }
            Task { [weak self] in
                guard let self else { return }
                var message = PendingMessage(key: ChatIDs.messageKey(), conversation: conversation, text: item.text, reply_to_id: item.reply_to_id, status: .sending, entities: item.entities)
                message.silent = item.silent
                message.sealed = true
                // Neither gone nor kept by the queue: the scheduled one is the only copy there is.
                guard await self.transmit(message) else { self.setError(self.outboxError.isEmpty ? Strings.Scheduled.sendFailed : self.outboxError); return }
                // It went (or waits in the queue, which keeps it): the scheduled one is not sent a second time.
                self.scheduledAction("scheduled_delete", conversation, id, failure: Strings.Scheduled.deleteFailed)
            }
            return
        }
        scheduledAction("scheduled_send_now", conversation, id, failure: Strings.Scheduled.sendFailed)
    }
    /// «Удалить»: it never goes.
    public func deleteScheduled(_ conversation: String, _ id: String) {
        scheduledAction("scheduled_delete", conversation, id, failure: Strings.Scheduled.deleteFailed)
    }
    /// «Изменить время». One that could not go is tried again at the new time.
    public func reschedule(_ conversation: String, _ id: String, at sendAt: Date) {
        guard ChatIDs.isSnowflake(conversation), ChatIDs.isSnowflake(id) else { return }
        // A sealed one is signed for its time: at another time it is sealed anew — the new one first, then the old
        // one goes, so that it is never lost between the two.
        if let item = scheduled.of(conversation)?.first(where: { $0.id == id }), item.sealed != nil {
            guard !item.text.isEmpty else { setError(Strings.Scheduled.timeFailed); return }
            Task { [weak self] in
                guard let self else { return }
                var waiting = PendingMessage(key: ChatIDs.messageKey(), conversation: conversation, text: item.text, reply_to_id: item.reply_to_id, status: .sending, entities: item.entities)
                waiting.silent = item.silent
                do {
                    guard let message = try await self.sealedSend(waiting, file: nil, at: sendAt) else { throw ChatError.server(code: 412, message: Strings.Scheduled.timeFailed, reason: "e2ee_required") }
                    let made = try await self.client.request("schedule_message", ["message": message, "send_at": Int(sendAt.timeIntervalSince1970)], as: ScheduledOne.self).message
                    _ = try await self.client.request("scheduled_delete", ["conversation_id": conversation, "ids": [id]], as: EmptyPayload.self)
                    self.scheduled.removed(conversation, [id])
                    if var made = self.scheduledOf(made, in: conversation) { made.text = item.text; made.entities = item.entities; self.scheduled.added(conversation, made) }
                } catch { self.setError((error as? ChatError)?.message ?? Strings.Scheduled.timeFailed) }
                self.notify()
            }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let params: [String: Any] = ["conversation_id": conversation, "message_id": id, "send_at": Int(sendAt.timeIntervalSince1970)]
                let moved = try await self.client.request("scheduled_edit", params, as: ScheduledOne.self).message
                if let item = self.scheduledOf(moved, in: conversation) { self.scheduled.added(conversation, item) }
            } catch { self.setError((error as? ChatError)?.message ?? Strings.Scheduled.timeFailed) }
            self.notify()
        }
    }

    private func scheduledAction(_ op: String, _ conversation: String, _ id: String, failure: String) {
        guard ChatIDs.isSnowflake(conversation), ChatIDs.isSnowflake(id) else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.client.request(op, ["conversation_id": conversation, "ids": [id]], as: EmptyPayload.self)
                self.scheduled.removed(conversation, [id])
            } catch { self.setError((error as? ChatError)?.message ?? failure) }
            self.notify()
        }
    }
}
