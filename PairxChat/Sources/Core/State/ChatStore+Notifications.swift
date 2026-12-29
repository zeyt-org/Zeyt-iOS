import Foundation

// «Ответить» and «Прочитано» on a chat's notification, with this account's chat
// in memory: the reply goes through the queue like one written in the chat. With the app off the screen the socket comes up for
// it, as on Android; what did not go by then waits in the queue for the next connection.

/// What became of a reply from a notification.
public enum NotificationReply: Equatable, Sendable {
    case sent
    /// In the queue: it goes by itself on the next connection.
    case waiting
    /// The server refused it, or the queue did not take it: the words are then in the chat's field.
    case refused
}

extension ChatStore {
    /// True once the reply is out; false when it waits in the queue (sent on the next connection) or could not be queued:
    /// its words are then in the chat's field, never gone.
    /// The chat is then read up to `readUpTo`: what the reply answered. `shared`: a community's channel, which is in no list.
    @discardableResult
    public func replyFromNotification(conversation: String, text raw: String, readUpTo: String?, shared: Bool = false) async -> Bool {
        await answerNotification(conversation: conversation, text: raw, readUpTo: readUpTo, shared: shared) == .sent
    }

    /// The same, told apart. Off the screen the connection is up for at most `patience` seconds,
    /// and closes after it unless the app came back or has a call.
    /// `thread`: the root of a community's thread, or of a post's comments, whose message is answered; the reply goes there.
    public func answerNotification(conversation: String, text raw: String, readUpTo: String?, shared: Bool = false, thread: String? = nil, patience: TimeInterval = 20) async -> NotificationReply {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard demo == nil || guardsInDemo, ChatIDs.isDigits(conversation), !text.isEmpty else { return .refused }
        let need = needConnection()
        let limit = need.map { need in
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(patience * 1_000_000_000))
                if !Task.isCancelled { self?.needNoMore(need) }
            }
        }
        defer {
            limit?.cancel()
            if let need { needNoMore(need) }
        }
        // The notification may have started the app: the queue is read in a moment.
        for _ in 0..<100 where !outboxReady { try? await Task.sleep(nanoseconds: 50_000_000) }
        let chat = conversations.first { $0.id == conversation }
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: conversation, conversation_name: chat?.name, is_saved: chat?.is_saved,
                                  text: text, status: .sending)
        if shared { item.shared = true }
        item.thread_id = thread
        if need != nil { answering.insert(item.key) }
        guard await transmitKeepingDraft(item) else {
            if let thread {
                let before = (threadRoot == thread ? drafts[conversation] : threadState.drafts[thread])?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let words = before.isEmpty ? text : before + "\n" + text
                if threadRoot == thread { drafts[conversation] = words; draftRevision += 1 } else { threadState.drafts[thread] = words }
                notify()
                return .refused
            }
            let before = chatDraft(conversation).trimmingCharacters(in: .whitespacesAndNewlines)
            setChatDraft(conversation, before.isEmpty ? text : before + "\n" + text)
            draftRevision += 1
            draftChanged(conversation, inChat: true)
            notify()
            return .refused
        }
        // Written down before there was a connection, it goes with the queue once there is one.
        if let need {
            while connectionNeeds.contains(need), state != .stopped, goingKeys.contains(item.key) { try? await Task.sleep(nanoseconds: 50_000_000) }
        }
        if let left = pending.first(where: { $0.key == item.key }) { return left.status == .failed ? .refused : .waiting }
        if let readUpTo { await readFromNotification(conversation: conversation, upTo: readUpTo, thread: thread) }
        return .sent
    }

    /// Marks the chat read up to `message` when connected; otherwise opening the chat reads it. The server never moves it back.
    public func readFromNotification(conversation: String, upTo message: String, thread: String? = nil) async {
        guard demo == nil, connected, ChatIDs.isDigits(conversation), ChatIDs.isDigits(message) else { return }
        // A thread has a cursor of its own; the channel's stays where it is.
        if let thread {
            if let read = try? await client.request("thread_edit", ["conversation_id": conversation, "root_id": thread, "read_message_id": message], as: ThreadInfo.self) { keepThread(read) }
            return
        }
        _ = try? await client.request("read", ["conversation_id": conversation, "message_id": message], as: EmptyPayload.self)
    }
}
