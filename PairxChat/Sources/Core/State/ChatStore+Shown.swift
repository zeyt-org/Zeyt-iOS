import Foundation

// One reaction of mine told the screens of a change seven times: the tap, the server's answer, the event of the log, the list,
// the page and the end of the pass, most of which say what is shown already. Each time the open chat's whole state is built
// again. A pass of the sync asks for them to be told only if it brought something (`notifyIfShown`).

extension ChatStore {
    /// Everything a pass of the sync may change of what the screens show. What anything else changes is told with `notify`,
    /// whatever is written here: a field that a pass begins to write and a screen reads belongs in this list.
    struct Shown {
        /// Of the rows and messages, arrays that did not change share their storage and compare at once.
        var conversations: [Conversation], chosen: Conversation?, messages: [Message], attached: [Message]?
        var rest: Rest
        struct Rest: Equatable {
            var part: Int?, partCursor: String?, cursor: String, newWhileAway: Int
            var state: ConnectionState, banner: ConnectionBanner, error: String, errorRetry: Bool
            var loading: Bool, nothingLoaded: Bool, reaching: Bool, moreBusy: Bool, jumpBusy: Bool, historyFresh: Bool, openedWhole: Bool
            var openedUnreadCount: Int, openedReadMark: String?, readingBottom: Bool, mentionQueue: [String]
            var reply: Message?, editing: Message?, editText: String
            var drafts: [String: String], draftRevision: Int, threadDrafts: [String: String], thread: ThreadInfo?
            var pending: [PendingMessage], waitingForChat: Set<String>, settling: Set<String>
            var pins: [Message], pinsOnlyMe: Set<String>, infoOpen: Bool, groupRevisions: [String: Int]
            var presence: [String: Presence]
            var spaces: [SpaceSummary]?, spaceRevisions: [String: Int], spacesStale: Set<String>, spaceToOpen: String?
        }

        func says(_ other: Shown) -> Bool {
            rest == other.rest && Self.same(chosen, other.chosen) && Self.same(conversations, other.conversations, Self.same)
                && Self.same(messages, other.messages, Self.same) && Self.same(attached ?? [], other.attached ?? [], Self.same)
                && (attached == nil) == (other.attached == nil)
        }
        private static func same<T: Equatable>(_ a: [T], _ b: [T], _ alike: (T, T) -> Bool) -> Bool {
            guard a.count == b.count else { return false }
            // Shared storage says so at once; otherwise each is looked at once, not again after `==` met a difference.
            let shared = a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { a.baseAddress == $0.baseAddress } }
            return shared || zip(a, b).allSatisfy(alike)
        }
        /// The place in the log moves with every event, and no screen reads it. No mentions are none, whether the server says so or not.
        private static func same(_ a: Conversation, _ b: Conversation) -> Bool {
            if a == b { return true }
            guard a.pts != b.pts || a.unread_mentions != b.unread_mentions, (a.unread_mentions ?? 0) == (b.unread_mentions ?? 0) else { return false }
            var moved = a; moved.pts = b.pts; moved.unread_mentions = b.unread_mentions
            return moved == b
        }
        private static func same(_ a: Conversation?, _ b: Conversation?) -> Bool {
            guard let a, let b else { return a == nil && b == nil }
            return same(a, b)
        }
        /// Whether the server has my words and reactions yet is not shown (ChatStore+Wishes.swift).
        private static func same(_ a: Message, _ b: Message) -> Bool {
            if a == b { return true }
            guard a.wishedWords != b.wishedWords || a.wishedReactions != b.wishedReactions else { return false }
            var known = a; known.wishedWords = b.wishedWords; known.wishedReactions = b.wishedReactions
            return known == b
        }
    }

    var shown: Shown {
        Shown(conversations: conversations, chosen: chosen, messages: messages, attached: window?.attached, rest: .init(
            part: window?.id, partCursor: window?.cursor, cursor: cursor, newWhileAway: newWhileAway,
            state: state, banner: banner, error: error, errorRetry: errorRetry,
            loading: loading, nothingLoaded: nothingLoaded, reaching: reaching, moreBusy: moreBusy, jumpBusy: jumpBusy, historyFresh: historyFresh, openedWhole: openedWhole,
            openedUnreadCount: openedUnreadCount, openedReadMark: openedReadMark, readingBottom: readingBottom, mentionQueue: mentionQueue,
            reply: reply, editing: editing, editText: editText,
            drafts: drafts, draftRevision: draftRevision, threadDrafts: threadState.drafts, thread: openThread,
            pending: pending, waitingForChat: waitingForChat, settling: Set(protectedChats.settling.keys),
            pins: pins, pinsOnlyMe: pinsOnlyMe, infoOpen: infoOpen, groupRevisions: groupRevisions,
            presence: presence.known,
            spaces: spacesState.summaries, spaceRevisions: spacesState.revisions, spacesStale: spacesState.stale, spaceToOpen: spacesState.pendingOpen?.space))
    }
}
