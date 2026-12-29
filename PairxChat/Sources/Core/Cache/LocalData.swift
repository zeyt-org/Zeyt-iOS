import Foundation

/// Removes what the chat keeps on the device for an account. Best effort: a failed step never blocks signing out.
public enum LocalData {
    /// Where the app keeps the chat's cache (ChatRuntime).
    public static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("pairx-chat/history-v1", isDirectory: true)
    }

    /// The account is gone for good: the cached history, the transcripts of its voice messages, the unsent messages with
    /// their attachments, the sticker library.
    public static func erase(account: String, documents: URL, history: HistoryStorage) {
        clear(account, history)
        if let outbox = try? FileOutboxStorage(account: account, documents: documents) { try? outbox.removeAll() }
    }

    /// «Выйти»: what was read here goes. What the person wrote and did not send stays for their next
    /// sign-in on this device: the queue, and of the cached history only the drafts. What they wrote into protected chats
    /// was in the device's archive, which goes with its keys (KeysStore.forget).
    /// `documents`: where the queue is; photos and videos still being made ready there are read, not written: they go.
    /// `temporary`: the media's temporary files go too; a folder other copies of the app share is not a test's to clear.
    @MainActor public static func signOut(account: String, history: HistoryStorage, documents: URL? = nil, temporary: Bool = true) {
        HistoryGate.close(HistoryCache.key(account))
        let kept = (try? history.read(key: HistoryCache.key(account))).flatMap { $0 }
            .flatMap { try? JSONDecoder().decode(HistorySnapshot.self, from: Data($0.utf8)) }
        let held = ProtectedChats.heldAtSignOut(account, history)
        clear(account, history)
        // The queue and the drafts below may have words for a group held until it is settled whether it is protected.
        if let held { try? history.write(key: ProtectedChats.key(account), value: held) }
        if let kept, kept.version == 1, kept.account == account, let drafts = kept.drafts, !drafts.isEmpty {
            var only = HistorySnapshot.empty(account)
            only.drafts = drafts
            only.draftsDirty = kept.draftsDirty.map { $0.filter { drafts[$0] != nil } }
            only.draftsAt = kept.draftsAt.map { $0.filter { drafts[$0.key] != nil } }
            only.draftSpaces = kept.draftSpaces
            if let text = HistoryCache.encode(only) { try? history.write(key: HistoryCache.key(account), value: text) }
        }
        if let documents { try? FileOutboxStorage(account: account, documents: documents).erasePicked() }
        if temporary { MediaTemporary.removeAll() }
    }

    private static func clear(_ account: String, _ history: HistoryStorage) {
        // First what may still write: a write queued a moment ago brought the words back after they were erased.
        HistoryGate.close(HistoryCache.key(account))
        try? history.remove(key: HistoryCache.key(account))
        try? history.remove(key: TranscriptStore.key(account))
        try? history.remove(key: ReadingMarks.key(account))
        try? history.remove(key: ChatHabits.key(account))
        try? history.remove(key: ActionWishFile.key(account))
        try? history.remove(key: KeptSpaces.key(account))
        try? history.remove(key: ProtectedChats.key(account))
        AvatarFiles.erase(account: account)
        try? FileManager.default.removeItem(at: StickerLibraryStore.file(account: account))
    }
}
