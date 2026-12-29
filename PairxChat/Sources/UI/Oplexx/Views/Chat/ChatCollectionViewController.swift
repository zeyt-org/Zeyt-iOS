// Adapted from Oplexx Views/Chat/ChatCollectionViewController.swift
import Combine
import SwiftUI
import UIKit

// MARK: - Data Types

enum ChatSection: Hashable { case main }

enum ChatRow: Hashable {
    case topSpacer
    case message(id: Int)
    case dateSeparator(id: String)
    case loadingIndicator
    /// "Unread messages" banner inserted once per chat-open session, right
    /// above the first incoming message that wasn't read when we opened the
    /// chat. The payload is the message ID it precedes — used for stable
    /// diffable-identity so the snapshot apply doesn't reinsert it.
    case unreadDivider(aboveMessageId: Int)
    /// Pairx: a service message of a group, centred like the date.
    case service(id: Int)
    /// Pairx: a poll, a bubble of its own.
    case poll(id: Int)
    /// Pairx: an app, a card of its own.
    case app(id: Int)
    /// Pairx: a story in a message, a card of its own.
    case story(id: Int)
    /// Pairx: an invitation to a community in a personal chat, a card of its own.
    case invite(id: Int)
    /// Pairx: a link of «Файлы» alone, as its card.
    case drive(id: Int)
    /// Pairx: a sticker, without a bubble.
    case sticker(id: Int)
    /// Pairx: the thread under its root in a community's chat.
    case thread(rootId: Int)
    /// Pairx: someone types, a bubble of dots at the foot of the messages (ChatTypingCell), as in Messages.
    case typing

    func hash(into hasher: inout Hasher) {
        switch self {
        case .topSpacer: hasher.combine(4)
        case .message(let id): hasher.combine(0); hasher.combine(id)
        case .dateSeparator(let id): hasher.combine(1); hasher.combine(id)
        case .loadingIndicator: hasher.combine(2)
        case .unreadDivider(let id): hasher.combine(5); hasher.combine(id)
        case .service(let id): hasher.combine(6); hasher.combine(id)
        case .poll(let id): hasher.combine(7); hasher.combine(id)
        case .app(let id): hasher.combine(9); hasher.combine(id)
        case .story(let id): hasher.combine(8); hasher.combine(id)
        case .invite(let id): hasher.combine(12); hasher.combine(id)
        case .drive(let id): hasher.combine(13); hasher.combine(id)
        case .sticker(let id): hasher.combine(10); hasher.combine(id)
        case .thread(let id): hasher.combine(11); hasher.combine(id)
        case .typing: hasher.combine(14)
        }
    }

    static func == (lhs: ChatRow, rhs: ChatRow) -> Bool {
        switch (lhs, rhs) {
        case (.topSpacer, .topSpacer): return true
        case (.message(let a), .message(let b)): return a == b
        case (.dateSeparator(let a), .dateSeparator(let b)): return a == b
        case (.loadingIndicator, .loadingIndicator): return true
        case (.typing, .typing): return true
        case (.unreadDivider(let a), .unreadDivider(let b)): return a == b
        case (.service(let a), .service(let b)): return a == b
        case (.poll(let a), .poll(let b)): return a == b
        case (.app(let a), .app(let b)): return a == b
        case (.story(let a), .story(let b)): return a == b
        case (.invite(let a), .invite(let b)): return a == b
        case (.drive(let a), .drive(let b)): return a == b
        case (.sticker(let a), .sticker(let b)): return a == b
        case (.thread(let a), .thread(let b)): return a == b
        default: return false
        }
    }
}

// MARK: - Actions

struct ChatCollectionActions {
    var onReply: ((any ChatMessageProtocol) -> Void)?
    /// Whether the message may be answered now (not a call's record, and only where I may write): the swipe to reply
    /// does not even start otherwise, so a bubble does not slide out for nothing.
    var canReply: ((any ChatMessageProtocol) -> Bool)?
    var onJumpToMessage: ((Int) -> Void)?
    /// Pairx: a reply's message in another chat (chat, message), to open there.
    var onOpenElsewhere: ((Int, Int) -> Void)?
    var onImageTap: ((URL) -> Void)?
    var onVideoTap: ((URL) -> Void)?
    var onFileTap: ((URL, String?) -> Void)?
    var onLinkTap: ((URL, String?) -> Void)?
    var onMessageLinkTap: ((URL, String?, Int) -> Void)?
    var onLinkOpenInBackground: ((URL, Int) -> Void)?
    /// Pairx: the author's avatar or name over a group message was tapped.
    var onSenderTap: ((Int) -> Void)?
    /// Pairx bots: «через @бот» tapped — the bot's username.
    var onViaTap: ((String) -> Void)?
    /// Pairx bots: a button under a bot's message pressed (message, row, column).
    var onBotButton: ((Int, Int, Int) -> Void)?
    var onLinkShare: ((URL) -> Void)?
    var onReactionTap: ((Int, String) -> Void)?
    /// A hold on a reaction: true when it opened who put it, instead of the message's menu.
    var onReactionHold: ((Int, String) -> Bool)?
    var onDoubleTap: ((Int) -> Void)?
    /// Pairx polls: a vote (no options takes it back), and «Результаты» of an open poll.
    var onPollVote: ((Int, [Int]) -> Void)?
    var onPollResults: ((Int) -> Void)?
    /// Pairx apps: «Открыть» on an app card.
    var onAppOpen: ((Int) -> Void)?
    /// Pairx: a story card was tapped.
    var onStoryTap: ((StoryRef) -> Void)?
    /// Pairx: the invited person's answer on an invitation's card (join or decline), and «Открыть» after joining.
    var onInviteAnswer: ((Int, Bool) -> Void)?
    var onInviteOpen: ((SpaceInviteInfo) -> Void)?
    /// Pairx: a tap on a card of «Файлы» this person can open (an invitation is taken first).
    var onDriveOpen: ((FilesShareLink) -> Void)?
    /// Pairx: a sticker was tapped: the sheet of its set.
    var onStickerTap: ((StickerRef) -> Void)?
    /// Pairx: a service line was held; set only for those who may delete it.
    var onServiceHold: ((Int) -> Void)?
    /// Pairx: a thread under its root was tapped.
    var onThreadTap: ((Int) -> Void)?
    var onLoadMore: (() -> Void)?
    /// The end of a part away from the newest messages is near (`part`): what is below it is wanted.
    var onLoadNewer: (() -> Void)?
    /// The bubble of words just sent began to grow out of the field (flySent).
    var onSendFlightStarted: (() -> Void)?
    var onNearBottomChanged: ((Bool) -> Void)?
    /// Pairx: the newest message that has been on screen. A message is read once it was seen.
    var onSeen: ((Int) -> Void)?
    /// Called whenever the computed "unread incoming" count changes.
    /// Feeds the jump-to-bottom button's red badge.
    var onUnreadCountChanged: ((Int) -> Void)?
    /// Fires when at least one incoming message entered the snapshot
    /// *and* the user is currently near the bottom (i.e. they actually
    /// see the new message). The host VC uses this to send a server
    /// `markRead`.
    var onIncomingBecameVisible: (() -> Void)?
    var contextActionsBuilder: ((any ChatMessageProtocol, Bool) -> [ChatContextAction])?
    /// A finger has rested on a message: its menu is likely to open in a moment.
    var onContextMenuExpected: ((any ChatMessageProtocol, Bool) -> Void)?
    /// What the message menu offers for words selected in the bubble (UTF-16 range of the message's text).
    var selectionActionsBuilder: ((any ChatMessageProtocol, Bool, NSRange) -> [ChatContextAction])?
    var onOpenEmojiPicker: ((Int) -> Void)?
    var onToggleSelection: ((Int) -> Void)?
    /// Pairx: the selection changed — a tap on a message, or two fingers drawn across several (which also begins it).
    var onSelectionChange: ((Set<Int>) -> Void)?
    var onCallBack: ((Int, String, String?, Bool) -> Void)? // (userId, name, avatarUrl, isVideo)
    var onContextMenuWillPresent: (() -> Void)? = nil
    /// The menu starts closing; true when the chat is to be as it was before it (nothing picked, or a reaction).
    var onContextMenuWillDismiss: ((Bool) -> Void)? = nil
    var onContextMenuDidDismiss: (() -> Void)? = nil
    /// Pairx: a bubble still queued on the device (negative id) was tapped, or held; the view is its cell.
    var onQueuedTap: ((Int, _ held: Bool, UIView?) -> Void)? = nil
}

// MARK: - ChatCollectionViewController
// Signal-style NON-INVERTED collection view.
// Standard top-to-bottom layout. Oldest messages at index 0 (top), newest at end (bottom).
// Uses lastKnownDistanceFromBottom for scroll position preservation during updates.

final class ChatCollectionViewController: UIViewController {

    // Public state
    var chatItems: [ChatItem] = []
    /// ID of the logged-in user. `nil` until `AppState.loadProfile()`
    /// resolves — can happen *after* this VC is configured, so we
    /// re-snapshot on change so "own vs other" bubbles flip to the
    /// correct side once the profile lands.
    ///
    /// `applySnapshot()` short-circuits when rows haven't changed, so
    /// we force-invalidate the measurement cache and reload the data
    /// source so every `cellForItemAt` re-evaluates `isMine`.
    var currentUserId: Int? {
        didSet {
            guard oldValue != currentUserId, isViewLoaded else { return }
            measurementCache.removeAll(keepingCapacity: true)
            var snapshot = dataSource.snapshot()
            let allItems = snapshot.itemIdentifiers
            if !allItems.isEmpty {
                snapshot.reconfigureItems(allItems)
                dataSource.apply(snapshot, animatingDifferences: false)
                // The rows take the new heights too, not only the cells their new contents.
                collectionView.collectionViewLayout.invalidateLayout()
            }
        }
    }
    var isGroup = false
    var friendId: Int = 0
    var friendName: String = ""
    var friendAvatarUrl: String?
    var isLoadingMore = false
    /// The part of the history shown when it is not the one with the newest messages (ChatStore+Window.swift); nil when it is.
    /// Its end is not the chat's: it is never «at the bottom», and what is loaded below it is no new message.
    var part: Int? {
        didSet {
            guard oldValue != part else { return }
            // What is on screen there is told anew, also above what was seen before.
            lastSeenMessageId = 0
            if oldValue == nil { badgeBefore = jumpButtonBadgeCount }
            if part != nil { isCurrentlyNearBottom = false; headingToBottom = nil } else { settlesBottom = true }
            placesPart = true
            // The new rows and the way to the message are one pass of the screen: whatever came of it, it is over by then.
            DispatchQueue.main.async { [weak self] in self?.partPlaced() }
        }
    }
    /// The rows were changed for another part's and the list has not gone to its place among them yet: where it stands says
    /// nothing of what the reader sees, and nobody is told (`reportReadingPosition`).
    private var placesPart = false
    private func partPlaced() {
        guard placesPart else { return }
        placesPart = false
        if isViewLoaded { reportReadingPosition() }
    }
    /// How many messages came to the chat while a part is shown: they are not among its rows.
    var newWhileAway = 0 {
        didSet {
            guard part != nil, jumpButtonBadgeCount != badgeBefore + newWhileAway else { return }
            jumpButtonBadgeCount = badgeBefore + newWhileAway
            actions.onUnreadCountChanged?(jumpButtonBadgeCount)
        }
    }
    private var badgeBefore = 0
    /// Back at the newest messages: whether the reader stands at their end is found once they are laid out.
    private var settlesBottom = false
    private var appliedPart: Int?
    /// The newest messages were asked for from a part: the list goes to their end as they come.
    var goesToNewest = false
    /// Opened at a place far above the first unread message: its line is placed once that is loaded.
    private var dividerOwed = false
    var highlightedMessageId: Int?
    /// Pairx: the quote a tap on a reply goes to, for its message's flash; forgotten after a while.
    private var pendingQuote: (id: Int, offset: Int, text: String, at: Date)?
    var actions = ChatCollectionActions()
    /// The server takes any emoji (`reactions_any`): the reaction bar ends with «+».
    var moreReactions = false
    /// New reactions may be put here; without, the menu has no bar and a double tap only takes mine off.
    var reactable = true
    /// The photo open in the full-screen viewer; its place in the chat stays empty meanwhile.
    var hiddenPhotoMessageId: Int? {
        didSet {
            guard oldValue != hiddenPhotoMessageId, isViewLoaded else { return }
            for cell in collectionView.visibleCells {
                if let cell = cell as? ChatMessageCell { cell.setPhotoHidden(hiddenPhotoMessageId) }
            }
        }
    }
    /// What each reply shows of the message it answers, by the reply's id.
    var replyLookup: [Int: ChatReplyInfo] = [:]
    /// Pairx: the upload of each queued bubble (negative id) still in flight, kept for cells configured later.
    private var uploadProgress: [Int: Double] = [:]
    /// Moves the ring of a queued bubble without a new snapshot; nil forgets it (sent, failed or removed).
    func setUploadProgress(_ value: Double?, forMessage id: Int) {
        uploadProgress[id] = value
        guard isViewLoaded else { return }
        for case let cell as ChatMessageCell in collectionView.visibleCells where cell.messageId == id { cell.setUploadProgress(value); if transferClock == nil { showTransfer(in: cell) } }
    }
    func keepUploads(of ids: Set<Int>) { uploadProgress = uploadProgress.filter { ids.contains($0.key) } }

    /// Pairx: how far a queued bubble's big files are, by its negative id; asked by the visible bubbles.
    var uploadReading: ((Int) -> TransferMeter.Reading?)?
    /// Once a second while something visible moves or waits: the time left and «ждёт сети» come without a byte moving.
    private var transferClock: Timer?
    private func reading(for cell: ChatMessageCell) -> TransferMeter.Reading? {
        if cell.messageId < 0 { return uploadReading?(cell.messageId) }
        return cell.fileURL.flatMap { AttachmentStore.shared.transfer(for: $0) }
    }
    private func showTransfer(in cell: ChatMessageCell) {
        let value = reading(for: cell)
        cell.setTransfer(value)
        guard value != nil, transferClock == nil else { return }
        let clock = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                var moving = false
                for case let cell as ChatMessageCell in self.collectionView.visibleCells {
                    let value = self.reading(for: cell)
                    moving = moving || value != nil
                    cell.setTransfer(value)
                }
                if !moving { timer.invalidate(); self.transferClock = nil }
            }
        }
        // While the chat is scrolled too.
        RunLoop.main.add(clock, forMode: .common)
        transferClock = clock
    }

    /// The list as it stood just before a removal, for the next `applySnapshot` to move from (ChatRemovalMotion).
    private var pendingMotion: ChatRemovalMotion.Before?
    /// The rows still gliding to their places after the last removal.
    private var glide: UIViewPropertyAnimator?

    /// The bubbles of messages: an album's item is in its album's bubble.
    func bubbleIds(_ ids: Set<Int>) -> Set<Int> { Set(ids.map { albumHosts[$0] ?? $0 }) }
    /// The messages in the bubbles `hosts`: an album's bubble holds all its items.
    func bubbleMembers(_ hosts: Set<Int>) -> Set<Int> { hosts.union(albumHosts.filter { hosts.contains($0.value) }.map(\.key)) }

    /// Called just before the messages `ids` (mine to delete) leave the list, or before ones held back come back
    /// (`ids` empty): the next `applySnapshot` draws them back and glides the rest from where they stand now.
    func prepareRemoval(of ids: Set<Int>) {
        guard isViewLoaded, hasLoadedInitialData, !UIAccessibility.isReduceMotionEnabled else { return }
        pendingMotion = captureMotion(leaving: ids, mine: true)
    }

    /// What is on screen now: where each row stands, in the view's coordinates, and the pictures of those leaving.
    private func captureMotion(leaving ids: Set<Int>, mine: Bool, arrival: Bool = false, typingEnds: Bool = false) -> ChatRemovalMotion.Before {
        // Rows still gliding stop where they are seen, which is where the next glide starts.
        glide?.stopAnimation(true)
        glide = nil
        // A row stopped that way keeps its place by its transform; an arrival's motion works from the rows' own
        // places, so it takes that over: the row goes home and the motion starts from where it was seen.
        // One stopped while it faded in is whole again too, or it stayed half-clear for good (a day's line under the pill
        // is clear on purpose).
        let stopped = arrival ? collectionView.visibleCells.filter { !$0.transform.isIdentity || ($0.alpha < 1 && !($0 is ChatDateCell)) } : []
        collectionView.layoutIfNeeded()
        var frames: [ChatRow: CGRect] = [:]
        var heights: [ChatRow: CGFloat] = [:]
        var leaving: [ChatRemovalMotion.Leaving] = []
        for cell in collectionView.visibleCells {
            guard let path = collectionView.indexPath(for: cell), let row = dataSource.itemIdentifier(for: path) else { continue }
            let frame = view.convert(cell.frame, from: collectionView)
            frames[row] = Self.anchor(of: cell, at: frame)
            heights[row] = cell.bounds.height
            if stopped.contains(cell) { cell.transform = .identity; cell.alpha = 1 }
            if typingEnds, row == .typing, let typing = cell as? ChatTypingCell, let picture = typing.contentView.snapshotView(afterScreenUpdates: false) {
                leaving.append(.init(row: row, picture: picture, frame: frame, cornerX: typing.tailX))
            }
            guard let id = Self.messageId(of: row), ids.contains(id), frame.height > 0,
                  let picture = cell.contentView.snapshotView(afterScreenUpdates: false) else { continue }
            // The author's side: a bubble shows it by where it stands (one deleted elsewhere is no longer in `messageMap`).
            let isMine = messageMap[id].map { $0.msg.senderId == currentUserId } ?? false
            let corner: CGFloat
            if case .service = row {
                corner = frame.width / 2
            } else if let bubble = (cell as? ChatMessageCell)?.bubbleFrameInContent, bubble.width > 0 {
                corner = bubble.midX > frame.width / 2 ? bubble.maxX : bubble.minX
            } else {
                corner = isMine ? frame.width - 16 : 16
            }
            leaving.append(.init(row: row, picture: picture, frame: frame, cornerX: corner))
        }
        return .init(order: dataSource.snapshot().itemIdentifiers, frames: frames, leaving: leaving, mine: mine, heights: heights, arrival: arrival)
    }

    /// What of a row stays put to the eye: a bubble whose spacing changes with its group (one that becomes the first
    /// of its group gets more room above) moves by its bubble, not by its cell's edge.
    private static func anchor(of cell: UICollectionViewCell, at frame: CGRect) -> CGRect {
        guard let message = cell as? ChatMessageCell else { return frame }
        // A cell configured again lays its bubble out on its next pass.
        message.layoutIfNeeded()
        let bubble = message.bubbleFrameInContent
        guard bubble.height > 0 else { return frame }
        return CGRect(x: frame.minX, y: frame.minY + bubble.minY, width: frame.width, height: bubble.height)
    }

    /// The message a row shows (a thread's row goes with its root).
    private static func messageId(of row: ChatRow) -> Int? {
        switch row {
        case .message(let id), .service(let id), .poll(let id), .app(let id), .story(let id), .invite(let id), .drive(let id), .sticker(let id): return id
        case .thread(let id): return id
        default: return nil
        }
    }
    /// The message a row draws itself, whatever it is drawn as: a bubble, a sticker, a card or a service line. Not its
    /// thread's row, which has the same message and stands under it.
    private static func shownMessageId(of row: ChatRow) -> Int? {
        if case .thread = row { return nil }
        return messageId(of: row)
    }

    /// Plays `pendingMotion` once the new rows are laid out: each row that moved is put back where it was seen and
    /// glides to its place, one that came back fades in, and the bubbles that went draw back into their corners on
    /// the same curve, their bottoms riding to where the gap closes.
    private func playPendingMotion() {
        // A menu closing over the list takes its message's picture along with the row (`sourceMoved`).
        if let menu = activeContextMenu { collectionView.layoutIfNeeded(); menu.sourceMoved() }
        guard let before = pendingMotion else { return }
        pendingMotion = nil
        collectionView.layoutIfNeeded()
        let order = dataSource.snapshot().itemIdentifiers
        let present = Set(order), known = Set(before.order)
        func laidOut(_ row: ChatRow) -> CGRect? {
            guard let path = dataSource.indexPath(for: row), let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return nil }
            return view.convert(frame, from: collectionView)
        }
        // The rows on screen now, top to bottom, with where they stand at rest.
        var shown: [(row: ChatRow, cell: UICollectionViewCell, frame: CGRect)] = []
        for cell in collectionView.visibleCells {
            guard let path = collectionView.indexPath(for: cell), let row = dataSource.itemIdentifier(for: path), let frame = laidOut(row) else { continue }
            shown.append((row, cell, Self.anchor(of: cell, at: frame)))
        }
        shown.sort { $0.frame.minY < $1.frame.minY }
        var offsets: [ChatRow: CGPoint] = [:]
        for item in shown { if let old = before.frames[item.row] { offsets[item.row] = CGPoint(x: old.minX - item.frame.minX, y: old.minY - item.frame.minY) } }
        // A row that was in the list off screen moves with its nearest neighbour that was seen.
        for (index, item) in shown.enumerated() where offsets[item.row] == nil && known.contains(item.row) {
            let seen = shown[(index + 1)...].first { before.frames[$0.row] != nil } ?? shown[..<index].last { before.frames[$0.row] != nil }
            offsets[item.row] = CGPoint(x: 0, y: seen.flatMap { offsets[$0.row]?.y } ?? 0)
        }
        // A message that came rises into its place with the rows above it, from behind the composer.
        if before.arrival {
            for (index, item) in shown.enumerated() where !known.contains(item.row) {
                guard let above = shown[..<index].last(where: { known.contains($0.row) }), let offset = offsets[above.row] else { continue }
                offsets[item.row] = CGPoint(x: 0, y: offset.y)
            }
        }
        let appearing = shown.filter { !known.contains($0.row) }.map(\.cell)
        let moving = shown.filter { (offsets[$0.row].map { abs($0.x) + abs($0.y) } ?? 0) > 0.5 }
        // The typing ended with a message: it stands where the dots were, and comes out of their tail as they fade.
        let answer = before.leaving.contains { $0.row == .typing } ? shown.last { !known.contains($0.row) && Self.messageId(of: $0.row) != nil } : nil
        for leaving in before.leaving where !present.contains(leaving.row) {
            if leaving.row == .typing, answer != nil { ChatRemovalMotion.giveWay(leaving, in: view, above: collectionView); continue }
            // Its bottom ends where the row after it now starts, or where the row before it now ends.
            let index = before.order.firstIndex(of: leaving.row) ?? 0
            let after = before.order[(index + 1)...].first { present.contains($0) }.flatMap(laidOut)?.minY
            let previous = before.order[..<index].last { present.contains($0) }.flatMap(laidOut)?.maxY
            ChatRemovalMotion.drawBack(leaving, to: after ?? previous ?? leaving.frame.maxY, mine: before.mine, in: view, above: collectionView)
        }
        guard !moving.isEmpty || !appearing.isEmpty else {
            // Nothing to move: a row whose fade was stopped for this is seen whole.
            for item in shown where item.cell.alpha < 1 && !(item.cell is ChatDateCell) { item.cell.alpha = 1 }
            return
        }
        if before.arrival {
            // Added to the rows' layers, on top of any motion still running: nothing is stopped and nothing is left
            // half-way, the rows already stand where they end (ChatListMotion).
            // Words just sent: the list makes room on the bubble's own curve and time.
            let sending = sendFlight != nil
            for item in moving {
                if sending { ChatListMotion.glide(item.cell, from: offsets[item.row] ?? .zero, spring: Self.sendRise.animation) }
                else { ChatListMotion.glide(item.cell, from: offsets[item.row] ?? .zero) }
            }
            for cell in appearing { ChatListMotion.appear(cell) }
            if let cell = answer?.cell as? ChatMessageCell {
                let bubble = cell.bubbleFrameInContent
                ChatListMotion.comeOut(cell.contentView, of: CGPoint(x: bubble.minX, y: bubble.maxY))
            }
            for item in shown { if let old = before.heights[item.row] { ChatListMotion.uncover(item.cell.contentView, from: old, to: item.cell.bounds.size) } }
            return
        }
        for item in moving {
            let offset = offsets[item.row] ?? .zero
            item.cell.transform = CGAffineTransform(translationX: offset.x, y: offset.y)
        }
        for cell in appearing { cell.alpha = 0 }
        let animator = UIViewPropertyAnimator(duration: ChatRemovalMotion.duration, timingParameters: ChatRemovalMotion.curve)
        animator.addAnimations {
            for item in moving { item.cell.transform = .identity }
            // Every row, not only the new ones: one caught mid-fade by an earlier change ends whole too.
            for item in shown { item.cell.alpha = 1 }
        }
        animator.addCompletion { [weak self, weak animator] _ in if self?.glide === animator { self?.glide = nil } }
        glide = animator
        animator.startAnimation()
    }
    /// What a double tap puts (DoubleTapReaction, «Поведение»), for VoiceOver's quick reaction too.
    var doubleTapEmoji: String { DoubleTapReaction.emoji() }
    /// A switch of the theme with the chat open (the system's at sunset, or the profile's setting) repaints every
    /// bubble: their rows are unchanged, so `applySnapshot()` alone would leave them in the old colours.
    var theme: AppTheme = .dark {
        didSet {
            guard oldValue != theme, isViewLoaded, hasLoadedInitialData else { return }
            var snapshot = dataSource.snapshot()
            guard !snapshot.itemIdentifiers.isEmpty else { return }
            snapshot.reconfigureItems(snapshot.itemIdentifiers)
            dataSource.apply(snapshot, animatingDifferences: false)
        }
    }
    /// Pairx: who is typing in this chat, its bubble at the foot of the messages (ChatTypingCell); nil while nobody is.
    var typing: ChatTypingIndicator? {
        didSet {
            guard oldValue != typing, !typingWaits, isViewLoaded, hasLoadedInitialData else { return }
            if oldValue != nil, typing != nil, dataSource.snapshot().itemIdentifiers.contains(.typing) {
                var snapshot = dataSource.snapshot()
                // Another typist in the same bubble: only its photo changes.
                snapshot.reconfigureItems([.typing])
                dataSource.apply(snapshot, animatingDifferences: false)
                return
            }
            applySnapshot(animated: true)
        }
    }
    /// The next `applySnapshot` brings the change of typing along with its messages.
    private var typingWaits = false
    /// `withMessages`: the messages change too, and are applied right after this. The bubble then comes or goes with
    /// them, in one motion; on its own it moved the list down and the message moved it up again.
    func setTyping(_ next: ChatTypingIndicator?, withMessages: Bool) {
        typingWaits = withMessages && (typing == nil) != (next == nil)
        typing = next
        typingWaits = false
    }
    /// The typing bubble in the chat's colours, a group's typist's photo beside it (from their newest message here).
    private func configureTyping(_ cell: ChatTypingCell) {
        var photo: (url: String?, name: String?, seed: Int)?
        if isGroup, let sender = typing?.sender {
            let known = chatItems.reversed().lazy.compactMap { item -> (any ChatMessageProtocol)? in
                if case .message(let msg, _) = item, msg.senderId == sender { return msg }; return nil
            }.first
            photo = (known?.chatSenderAvatarUrl, known?.chatSenderName, sender)
        }
        cell.configure(photo: photo, isGroup: isGroup, bubbleColor: UIColor(theme.bubbleIncoming), label: Strings.Chat.typing)
    }
    var additionalTopInset: CGFloat = 0 {
        didSet {
            // Keep the sticky date pill anchored just below the nav bar.
            floatingDateTopConstraint?.constant = additionalTopInset
        }
    }
    var additionalBottomInset: CGFloat = 0
    var isSelectionMode = false
    var selectedMessageIds: Set<Int> = []

    // Internal
    private var topSpacerHeight: CGFloat = 0
    private var collectionView: UICollectionView!
    private var dataSource: UICollectionViewDiffableDataSource<ChatSection, ChatRow>!
    private(set) var isCurrentlyNearBottom = true
    // A keyboard/reply resize can run through several nested layout passes.
    // Capture the user's bottom intent before changing insets, then consume it
    // only after the collection view has laid out the new geometry.
    private var bottomAnchorGeneration: UInt = 0
    private var pendingBottomAnchor: (generation: UInt, context: UInt)?
    private var layoutContextGeneration: UInt = 0
    private var lastLaidOutBounds: CGSize = .zero
    private var hasLoadedInitialData = false
    /// The chat's first page has been laid out: before that there is no place of the reader's to keep.
    var hasShownMessages: Bool { hasLoadedInitialData }
    /// We hide the collection view (alpha 0) until the first applySnapshot
    /// finishes laying out and we've parked the contentOffset at the
    /// bottom (or unread divider). Without this, opening a chat shows the
    /// list at top for one frame and then "scrolls" to the bottom, which
    /// reads as a jarring flash. Telegram/Signal/WhatsApp all do this
    /// kind of cover-up.
    private var hasRevealedCollectionView = false
    /// Once computed (on first applySnapshot after open), holds the ID of
    /// the first incoming unread message. The divider is rendered ABOVE
    /// that message in the list. Stays pinned even after messages get
    /// marked read, so the banner doesn't jump around. Cleared when the
    /// VC is deallocated / the chat is left.
    private var firstUnreadMessageId: Int?
    /// The reader's read mark when the chat opened: the divider goes before the first incoming message after it.
    private var unreadAfterId: Int?
    private var didComputeUnreadDivider = false
    /// What the host was last told about the reader's view (`reportReadingPosition`).
    private var lastSeenMessageId = 0
    /// Pairx: service messages of a group, worded, and the heights they take.
    private var serviceTexts: [Int: String] = [:]
    private var serviceHeights: [Int: CGFloat] = [:]
    private var pollHeights: [Int: CGFloat] = [:]
    private var storyHeights: [Int: CGFloat] = [:]
    private var inviteHeights: [Int: CGFloat] = [:]
    private var driveHeights: [Int: CGFloat] = [:]
    private var stickerHeights: [Int: CGFloat] = [:]
    /// Pairx: the threads under their roots, by the root's id.
    private var threadInfos: [Int: ThreadInfo] = [:]
    /// The post whose comments this collection shows (their sheet): its line under it divides it from them.
    var commentsRoot: Int?
    /// What each root's pill showed: a new count, time or views redraws it (they were kept as first drawn).
    private struct ThreadRowState: Equatable { let thread: ThreadInfo?; let views: Int?; let divider: Bool }
    private var threadStates: [Int: ThreadRowState] = [:]
    private var pollStates: [Int: (poll: Poll, read: Bool)] = [:]
    private var appHeights: [Int: CGFloat] = [:]
    private var appStates: [Int: (app: AppRef, read: Bool)] = [:]
    private var reportedNearBottom: Bool?
    /// Opened at the unread divider before the screen had its insets (a conversation that slides in with its
    /// messages): the divider is placed again under the header once they are known, until the reader scrolls.
    private var holdsUnreadDivider = false
    /// The chat opened where the reader had stood: a divider placed later does not move it.
    private var openedAtReadingPosition = false
    /// The place it opened at.
    private var openedAt: RowAnchor?
    /// Set to true by the parent VC the moment the initial network
    /// refresh completes (or fails). Until then, `applySnapshot` may
    /// fire from cache-only data; we don't want the unread divider to
    /// pin to a position computed against a stale cache that's missing
    /// recently-arrived unread messages. The flag also guards send/
    /// online updates that race against the initial fetch.
    var hasRefreshedFromNetwork = false
    /// Nothing the chat opens with is on its way any more. Not so yet when the newest messages are known from what the
    /// device keeps: the place the chat was left at may be older than those.
    var historySettled = false
    /// Snapshot of `conversation.unreadCount` taken the moment the chat was
    /// opened — BEFORE any `markRead` call flips the store to 0. Used to
    /// place the unread divider: we walk the message list from newest
    /// backwards and divider goes above the Nth-from-end incoming message
    /// (where N = this count). The server's `Message.is_read` field
    /// returns `false` for every message unconditionally (it tracks per-
    /// user read state via `channel_members.last_read_message_id`, not
    /// per-message), so we can't use it to find the boundary client-side.
    var initialUnreadCount: Int = 0
    /// Running count of incoming messages that arrived while the user was
    /// NOT near the bottom. Resets to 0 the moment they scroll back down.
    /// This — not `!isRead` — drives the jump-to-bottom badge. `isRead` stays
    /// `false` locally even after the server mark-read, so using it would
    /// leave the badge stuck at its initial value.
    private var jumpButtonBadgeCount: Int = 0
    /// Snapshot of message IDs seen in the previous applySnapshot, used to
    /// compute the set of newly-inserted messages on each update.
    private var previousMessageIds: Set<Int> = []
    /// The newest server message of the previous applySnapshot: only what arrives after it is new. An older page
    /// loaded above (scrolling up) is history, not new mail.
    private var previousNewestMessageId: Int?
    /// Floating "date pill" that hovers over the list while scrolling.
    /// Reflects the date of the topmost visible message.
    private let floatingDateView = ChatFloatingDateView()
    /// A day line is not drawn because the pill stands for it.
    private var dateLineHeldByPill = false
    private var lastMeasuredSelectionMode = false
    private var messageMap: [Int: (msg: any ChatMessageProtocol, grouping: MessageGrouping)] = [:]
    /// Pairx: the bubble of an album by each of its items (`send_album`), and its last item.
    private var albumHosts: [Int: Int] = [:]
    private var albumLast: [Int: Int] = [:]
    private var dateSeparatorDates: [String: Date] = [:]
    private var messageContentHash: [Int: Int] = [:]
    private var measurementCache: [Int: ChatCellMeasurement] = [:]
    /// A bubble's measurement, made now when the cache has none. The cache is emptied by things that change every
    /// height (the user, text size) and those redraw the rows at once: a row read before its next
    /// measuring pass took 50 pt and kept the frames of whatever message its cell showed before, so bubbles overlapped
    /// and showed another message's shape.
    private func measurement(of id: Int) -> ChatCellMeasurement? {
        if let cached = measurementCache[id] { return cached }
        guard let entry = messageMap[id], let collectionView, collectionView.bounds.width > 0 else { return nil }
        let measured = ChatMessageCell.measure(message: entry.msg, isMine: entry.msg.senderId == currentUserId, grouping: entry.grouping,
                                               isGroup: isGroup, replyInfo: resolveReply(for: entry.msg), cellWidth: collectionView.bounds.width,
                                               isSelectionActive: isSelectionMode)
        measurementCache[id] = measured
        // Measured outside applySnapshot: its next pass measures it again with its own inputs.
        measuredInputs[id] = nil
        return measured
    }
    /// What each cached measurement was made from (applySnapshot): the same inputs keep it.
    private struct MeasureInputs: Equatable {
        let revision: Int; let isMine: Bool; let grouping: MessageGrouping; let isGroup: Bool
        let reply: ChatReplyInfo?; let width: CGFloat; let selection: Bool
    }
    private var measuredInputs: [Int: MeasureInputs] = [:]
    /// The revision and group place each row's content hash was taken for: an unchanged message keeps its hash.
    private var hashedRevisions: [Int: (revision: Int, grouping: MessageGrouping)] = [:]
    /// When each message on the list was last edited: one whose stamp moves has new words, which come in softly.
    private var editStamps: [Int: String] = [:]

    // Context menu (Signal-style)
    private(set) var activeContextMenu: MessageContextMenuController?

    /// My messages new in the snapshot being applied: sending always brings the list to its bottom.
    private var pendingSendAnimationIds: Set<Int> = []
    /// The field the words were just sent from (ChatInputToolbar.takeSendFlight): the bubble that comes for them
    /// grows out of it. Frames in window coordinates.
    struct SendFlight {
        let field: UIView?
        let fieldFrame: CGRect
        let fieldRadius: CGFloat
        let words: UIView
        let wordsFrame: CGRect
        /// Where the first letter stood in the field.
        let firstGlyph: CGPoint
        let at: CFTimeInterval
    }
    var sendFlight: SendFlight?
    /// As in Messages, the bubble just sent rises on a spring that carries it a little past its place and settles it
    /// back (`sendRise`), while its width and the sideways move take a spring without a bounce (`sendSettle`); the list
    /// makes room on the rising one. Quick, as Messages' own (0.42/0.34 s and then 0.3/0.24 s were
    /// still slow). The real bubble takes over at `sendDuration`, when the springs are within a hundredth of a point of
    /// rest: Core Animation's settling time waits for far less and kept the bubble hidden after it had landed.
    static let sendRise = SendSpring(response: 0.25, bounce: 0.15)
    static let sendSettle = SendSpring(response: 0.2, bounce: 0)
    static let sendDuration: CFTimeInterval = 0.42
    /// A spring given as SwiftUI's (how long one swing takes, how much it bounces), made into Core Animation's.
    struct SendSpring {
        let stiffness: CGFloat, damping: CGFloat
        init(response: CGFloat, bounce: CGFloat) {
            stiffness = pow(2 * .pi / response, 2)
            damping = 4 * .pi * (1 - bounce) / response
        }
        func animation(_ key: String) -> CASpringAnimation {
            let a = CASpringAnimation(keyPath: key)
            a.mass = 1; a.stiffness = stiffness; a.damping = damping; a.initialVelocity = 0
            a.duration = a.settlingDuration
            return a
        }
    }
    /// The cells hidden under a flight: whatever the list does meanwhile (the queued bubble confirmed), they stay
    /// hidden until it lands.
    private var flightHidden: [Int: UICollectionViewCell] = [:]
    private var flightRunning = false
    /// Which flight is the latest: an earlier one's end must not uncover the bubble of the next.
    private var flightNumber: UInt = 0

    // Swipe-to-reply
    private let replyThreshold: CGFloat = 50
    /// Reply icon lives only during an active swipe. Only one cell can swipe
    /// at a time (`gestureRecognizerShouldBegin` enforces exclusivity via the
    /// velocity check), so a single reference is sufficient.
    private var activeSwipeIcon: ChatReplyIconView?

    // Playback sync (voice messages & video circles)
    private var playbackSyncLink: CADisplayLink?
    /// The bubbles give a little as the chat is scrolled.
    private lazy var rowSpring = ChatRowSpring(list: collectionView)

    // Prefetch
    private var prefetchTasks: [Int: Task<Void, Never>] = [:]

    // Scroll management (Signal-style)
    private var isUserScrolling = false
    private var lastKnownDistanceFromBottom: CGFloat = 0

    deinit {
        playbackSyncLink?.invalidate()
        prefetchTasks.values.forEach { $0.cancel() }
        prefetchTasks.removeAll()
        activeContextMenu?.dismissMenu()
    }

    /// The text size setting changed while the chat is open: the bubbles and cards are measured with the new fonts and
    /// every cell takes them; before, a change applied only after the app was started again.
    @objc private func contentSizeChanged() {
        ChatMessageCell.refreshFonts()
        // The poll, app and story cards follow it as the bubbles do; applySnapshot measures them again.
        ChatPollCell.refreshFonts()
        ChatAppCell.refreshFonts()
        ChatStoryCell.refreshFonts()
        ChatInviteCell.refreshFonts()
        ChatDriveCell.refreshFonts()
        ChatStickerCell.refreshFonts()
        measurementCache.removeAll(keepingCapacity: true)
        guard isViewLoaded, hasLoadedInitialData else { return }
        applySnapshot(animated: false)
        var snapshot = dataSource.snapshot()
        guard !snapshot.itemIdentifiers.isEmpty else { return }
        snapshot.reconfigureItems(snapshot.itemIdentifiers)
        dataSource.apply(snapshot, animatingDifferences: false)
        collectionView.collectionViewLayout.invalidateLayout()
    }

    /// Back under a swipe or from another tab: the round videos on screen start again as the chat comes into sight.
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        wakePlaybackSync()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        wakePlaybackSync()
        // Safety net: if applySnapshot never fires (network down + empty
        // cache + the VM bails before pushing a snapshot), don't leave the
        // user staring at a blank pane forever. The sync cache prime in
        // the parent's `viewDidLoad` handles the common case (cache hit →
        // `bypassRevealAnimation` already ran). This timer only matters
        // when there's no cache AND the network is slow, so we give it
        // generous time before showing the empty pane.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.revealCollectionView()
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupCollectionView()
        setupDataSource()
        startPlaybackSync()
        NotificationCenter.default.addObserver(self, selector: #selector(contentSizeChanged), name: UIContentSizeCategory.didChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(transcriptChanged(_:)), name: TranscriptionService.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(playbackChanged), name: AudioPlayerManager.didChange, object: nil)
        // Pairx: a file's download moves its bubble's ring (AttachmentStore).
        NotificationCenter.default.addObserver(self, selector: #selector(attachmentChanged(_:)), name: AttachmentStore.changed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(mediaRulesChanged), name: MediaAutoload.changed, object: nil)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()

        // Fixed insets: top clears nav bar, bottom clears toolbar/keyboard
        let minTop = max(view.safeAreaInsets.top, additionalTopInset)
        let neededBottom = additionalBottomInset

        let insetChanged = abs(collectionView.contentInset.bottom - neededBottom) > 0.5
        let boundsChanged = abs(collectionView.bounds.width - lastLaidOutBounds.width) > 0.5
            || abs(collectionView.bounds.height - lastLaidOutBounds.height) > 0.5
        let anchorContext = hasLoadedInitialData && (insetChanged || boundsChanged) && isCurrentlyNearBottom
            ? captureBottomAnchorIntent() : nil
        lastLaidOutBounds = collectionView.bounds.size
        // Kept history is here before the list has its insets: they would move the place the chat was left at, so the list goes
        // there again once it has them.
        let place = collectionView.contentInset.top == 0 && minTop > 0 ? openedAt : nil

        if abs(collectionView.contentInset.top - minTop) > 0.5 {
            collectionView.contentInset.top = minTop
            collectionView.verticalScrollIndicatorInsets.top = minTop
        }

        if insetChanged {
            let oldBottom = collectionView.contentInset.bottom
            collectionView.contentInset.bottom = neededBottom
            collectionView.verticalScrollIndicatorInsets.bottom = neededBottom
            // Scrolled up, the messages in sight go up with the keyboard, a growing draft or a reply banner, and come
            // back down with them: before, only the bottom of the chat followed, and the keyboard
            // covered the message the reader was about to answer. Inside the keyboard's own animation, so on its curve.
            if anchorContext == nil, hasLoadedInitialData, !isUserScrolling, !collectionView.isDecelerating {
                let delta = neededBottom - oldBottom
                let minY = -collectionView.adjustedContentInset.top
                let maxY = max(minY, collectionView.contentSize.height + neededBottom - collectionView.bounds.height)
                let y = min(max(collectionView.contentOffset.y + delta, minY), maxY)
                if abs(y - collectionView.contentOffset.y) > 0.5 { collectionView.contentOffset.y = y }
            }
        }

        if let place { _ = restoreRowAnchor(place) }

        // Pin-to-bottom for short chats: the topSpacer row is computed at
        // applySnapshot time from then-current insets/bounds. If insets
        // change later (keyboard show/hide, voice-banner appears, dismiss
        // animation) the spacer becomes stale and short content stops
        // sticking to the bottom — visually "floating in the middle".
        // Recompute the spacer in place without rebuilding the whole
        // snapshot — cheap, only a single row gets resized.
        let spacerApplyPending = refreshTopSpacerIfNeeded(anchorContext: anchorContext)
        if let anchorContext, !spacerApplyPending {
            finishBottomAnchor(anchorContext)
        }
        if holdsUnreadDivider, !isUserScrolling, collectionView.bounds.height > 0 { scrollToUnreadDivider(animated: false) }
        reportReadingPosition()
    }

    /// Tells the host what the reader can see: whether the bottom is in view, and the newest message on screen.
    /// Opened at the first unread message, a chat is read only as far as it is shown — also when nothing scrolls,
    /// as in a short chat, so the first report does not wait for a scroll.
    private func reportReadingPosition() {
        // Off screen, before the conversation slides in, the insets are not final yet and nothing has been seen.
        guard hasLoadedInitialData, !placesPart, dataSource != nil, collectionView.bounds.height > 0, view.window != nil else { return }
        if awaitsPlace { return }
        let near = nearBottomNow
        if settlesBottom {
            settlesBottom = false
            isCurrentlyNearBottom = near
            if near, jumpButtonBadgeCount != 0 { jumpButtonBadgeCount = 0; actions.onUnreadCountChanged?(0) }
        }
        if reportedNearBottom != near { reportedNearBottom = near; actions.onNearBottomChanged?(near) }
        let visible = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        var newest = 0
        for indexPath in collectionView.indexPathsForVisibleItems {
            // Half of the bubble (or 40 pt of a tall one) above the composer counts as seen.
            guard let frame = collectionView.layoutAttributesForItem(at: indexPath)?.frame,
                  frame.maxY > visible.minY, frame.minY + min(frame.height / 2, 40) <= visible.maxY else { continue }
            switch dataSource.itemIdentifier(for: indexPath) {
            // An album is seen to its last item.
            case let row?: if let id = Self.shownMessageId(of: row) { newest = max(newest, albumLast[id] ?? id) }
            case nil: break
            }
        }
        guard newest > lastSeenMessageId else { return }
        lastSeenMessageId = newest
        actions.onSeen?(newest)
    }
    /// Unread messages wait for their divider: a cache shown at the bottom first is not the bottom read, nor is the end the
    /// list still stands at while it is laid out on its way to the divider.
    var awaitsPlace: Bool { placesDivider || (initialUnreadCount > 0 && !didComputeUnreadDivider) }
    private var placesDivider = false
    /// Another history has taken the list (`restartUnreadDivider`): its first rows are not told from where the last one stood,
    /// and until its page is in nothing in it counts as just come.
    private var historySwapped = false, countsNone = false
    private var nearBottomNow: Bool {
        guard part == nil else { return false }
        let maxOffsetY = collectionView.contentSize.height + collectionView.contentInset.bottom - collectionView.bounds.height
        return collectionView.contentOffset.y >= maxOffsetY - 100
    }
    /// An animated scroll to the end under way (`scrollToBottom`): where it goes, and until when it counts. A row that grows
    /// meanwhile — a file card whose line or «Запросить доступ» is read as it comes into view — was measured against where
    /// the list passed, not where it was heading, and the list stopped at the old end with the last card half under the
    /// composer. It ends only on arriving: the scroll a grown row turns to the new end cuts the old one short, and that one
    /// reports its end too. Bounded in time, so a scroll cut short some other way does not leave it set.
    private var headingToBottom: (target: CGFloat, until: CFTimeInterval)?
    private var headsToBottom: Bool { headingToBottom.map { CACurrentMediaTime() < $0.until } ?? false }
    /// Whether a row that grows keeps the list at its end: it is there, or on its way there. Not for what the reader has
    /// seen (`reportReadingPosition` goes by `nearBottomNow` alone).
    private var holdsBottomNow: Bool { nearBottomNow || headsToBottom }

    private var lastSpacerVisibleHeight: CGFloat = -1
    private var lastSpacerContentHeight: CGFloat = -1

    /// Recalculate the pin-to-bottom topSpacer row from the *current*
    /// visible-area math and either insert / remove / resize it. No-op
    /// when inputs match the last computation (cheap to call from
    /// `viewDidLayoutSubviews`, which fires on every layout pass).
    @discardableResult
    private func refreshTopSpacerIfNeeded(anchorContext: (generation: UInt, context: UInt)?) -> Bool {
        guard collectionView != nil, dataSource != nil, hasLoadedInitialData else { return false }

        let snapshot = dataSource.snapshot()
        let items = snapshot.itemIdentifiers
        guard !items.isEmpty else { return false }

        let minTop = max(view.safeAreaInsets.top, additionalTopInset)
        let visible = collectionView.bounds.height - minTop - additionalBottomInset
        var content: CGFloat = 0
        for row in items {
            switch row {
            case .topSpacer:
                continue
            case .message(let id):
                content += measurement(of: id)?.cellHeight ?? 50
            case .dateSeparator:
                content += ChatDateCell.cellHeight
            case .loadingIndicator:
                content += 40
            case .typing:
                content += ChatTypingCell.cellHeight
            case .unreadDivider:
                content += unreadDividerSpacing(in: items).height
            case .service(let id):
                content += serviceHeights[id] ?? 36
            case .poll(let id):
                content += pollHeights[id] ?? 240
            case .app(let id):
                content += appHeights[id] ?? 120
            case .story(let id):
                content += storyHeights[id] ?? 260
            case .invite(let id):
                content += inviteHeights[id] ?? 150
            case .drive(let id):
                content += driveHeights[id] ?? 90
            case .sticker(let id):
                content += stickerHeights[id] ?? 170
            case .thread:
                content += ChatThreadCell.cellHeight
            }
        }

        if abs(visible - lastSpacerVisibleHeight) < 0.5,
           abs(content - lastSpacerContentHeight) < 0.5 {
            return false
        }
        lastSpacerVisibleHeight = visible
        lastSpacerContentHeight = content

        let newSpacer = max(0, visible - content)
        let hadSpacer = items.contains(.topSpacer)
        let resized = abs(newSpacer - topSpacerHeight) > 0.5

        guard resized || (newSpacer > 0) != hadSpacer else { return false }
        topSpacerHeight = newSpacer

        var newSnap = snapshot
        if newSpacer > 0 && !hadSpacer {
            if let first = items.first {
                newSnap.insertItems([.topSpacer], beforeItem: first)
            } else {
                newSnap.appendItems([.topSpacer])
            }
            dataSource.apply(newSnap, animatingDifferences: false) { [weak self] in
                if let anchorContext { self?.finishBottomAnchor(anchorContext) }
            }
            return anchorContext != nil
        } else if newSpacer == 0 && hadSpacer {
            newSnap.deleteItems([.topSpacer])
            dataSource.apply(newSnap, animatingDifferences: false) { [weak self] in
                if let anchorContext { self?.finishBottomAnchor(anchorContext) }
            }
            return anchorContext != nil
        } else {
            // Same row, just different height — pickup happens via the
            // sizeForItemAt path; invalidate to force a re-query.
            collectionView.collectionViewLayout.invalidateLayout()
            if let anchorContext { finishBottomAnchor(anchorContext) }
            return false
        }
    }

    private func captureBottomAnchorIntent() -> (generation: UInt, context: UInt) {
        bottomAnchorGeneration &+= 1
        let intent = (generation: bottomAnchorGeneration, context: layoutContextGeneration)
        pendingBottomAnchor = intent
        return intent
    }

    private func finishBottomAnchor(_ intent: (generation: UInt, context: UInt)) {
        guard pendingBottomAnchor?.generation == intent.generation,
              pendingBottomAnchor?.context == intent.context,
              layoutContextGeneration == intent.context else { return }
        collectionView.layoutIfNeeded()

        // `layoutIfNeeded()` can synchronously re-enter viewDidLayoutSubviews
        // and capture a newer intent (for example while the keyboard is
        // settling). Do not let this completion consume that newer request.
        guard pendingBottomAnchor?.generation == intent.generation,
              pendingBottomAnchor?.context == intent.context,
              layoutContextGeneration == intent.context else { return }
        scrollToBottom(animated: false)
        pendingBottomAnchor = nil
    }

    /// Cancel a layout-time bottom pin when the host is switching the
    /// collection to a different conversation. The controller is reused, so
    /// a stale diffable completion must not scroll the newly selected chat.
    func invalidateBottomAnchor() {
        pendingBottomAnchor = nil
        layoutContextGeneration &+= 1
    }

    /// The unread count of the open chat changed before its divider was placed (ChatStore.reanchorUnread).
    func updateUnreadCount(_ count: Int, after readId: Int? = nil) {
        if !didComputeUnreadDivider { initialUnreadCount = count; unreadAfterId = readId }
    }

    func resetUnreadDivider(count: Int, after readId: Int? = nil) {
        restartUnreadDivider(count: count, after: readId)
        previousMessageIds.removeAll()
        previousNewestMessageId = nil
    }
    /// Another history in the same list (a thread over its chat, and back): the messages shown before stay known, so that
    /// the ones that take their place are not counted as just come.
    func restartUnreadDivider(count: Int, after readId: Int? = nil) {
        initialUnreadCount = count
        unreadAfterId = readId
        openedAtReadingPosition = false; openedAt = nil
        firstUnreadMessageId = nil
        didComputeUnreadDivider = false
        if jumpButtonBadgeCount != 0 { jumpButtonBadgeCount = 0; actions.onUnreadCountChanged?(0) }
        historySwapped = hasLoadedInitialData; countsNone = hasLoadedInitialData
        lastSeenMessageId = 0; reportedNearBottom = nil; holdsUnreadDivider = false
        goesToNewest = false; dividerOwed = false; badgeBefore = 0
    }

    // MARK: - Playback Sync

    /// A display link holds its target strongly, so the chat's own link would keep every opened chat (its cells and
    /// messages) alive with a timer running after it closed. This target holds the chat weakly and ends the link
    /// with it.
    @MainActor private final class PlaybackLinkTarget: NSObject {
        weak var owner: ChatCollectionViewController?
        @objc func step(_ link: CADisplayLink) {
            if let owner { owner.syncPlayback() } else { link.invalidate() }
        }
    }

    private func startPlaybackSync() {
        let target = PlaybackLinkTarget(); target.owner = self
        let link = CADisplayLink(target: target, selector: #selector(PlaybackLinkTarget.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 20)
        link.add(to: .main, forMode: .common)
        playbackSyncLink = link
    }

    /// A screen with no chat open (the chats' list keeps this collection hidden under it) has nothing to follow: its
    /// link rests instead of waking the main thread twenty times a second for as long as the app is open. Set with every
    /// state of the chat, whose rows may have changed with it.
    var playbackSyncRests = false {
        didSet { if playbackSyncRests { playbackSyncLink?.isPaused = true } else { wakePlaybackSync() } }
    }

    /// An open chat has something to follow only while a message plays or a round video is on screen. Whatever may change
    /// that — the player, a row coming into sight, the chat's return — wakes the link for one step, which decides again.
    private func wakePlaybackSync() {
        guard !playbackSyncRests, playbackSyncLink?.isPaused == true else { return }
        playbackSyncLink?.isPaused = false
    }
    @objc private func playbackChanged() { wakePlaybackSync() }

    private func syncPlayback() {
        // Paused, it has nothing to follow: resuming, a seek and closing the player each tell of themselves (playbackChanged).
        var follows = AudioPlayerManager.shared.isPlaying
        for cell in collectionView.visibleCells {
            guard let msgCell = cell as? ChatMessageCell else { continue }
            msgCell.syncVoiceWithGlobalPlayback()
            msgCell.syncVideoCircleWithGlobalPlayback()
            if msgCell.showsVideoCircle { follows = true }
        }
        syncExpandedVideoCircle()
        if !follows { playbackSyncLink?.isPaused = true }
    }

    /// Pairx: the round video that plays with sound grows to nearly the width of the chat,
    /// and returns to its size when the playback ends or moves to another message.
    private func syncExpandedVideoCircle() {
        let item = AudioPlayerManager.shared.currentItem
        let playing = item.flatMap { $0.type == .videoCircle && messageMap[$0.messageId]?.msg.attachmentType == .videoCircle ? $0.messageId : nil }
        let previous = ChatMessageCell.expandedVideoCircleId
        guard playing != previous else { return }
        // The mark is shared by every chat screen; only the one that holds the message may clear it.
        if playing == nil, let previous, messageMap[previous] == nil { return }
        ChatMessageCell.expandedVideoCircleId = playing
        let width = collectionView.bounds.width
        var changed: Set<Int> = []
        for id in [previous, playing].compactMap({ $0 }) {
            guard let entry = messageMap[id] else { continue }
            measurementCache[id] = ChatMessageCell.measure(message: entry.msg, isMine: entry.msg.senderId == currentUserId, grouping: entry.grouping, isGroup: isGroup,
                                                           replyInfo: resolveReply(for: entry.msg), cellWidth: width, isSelectionActive: isSelectionMode)
            changed.insert(id)
        }
        guard !changed.isEmpty, view.window != nil else { return }
        updateLastKnownDistanceFromBottom()
        let distance = lastKnownDistanceFromBottom
        UIView.animate(withDuration: 0.4, delay: 0, usingSpringWithDamping: 0.88, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
            self.collectionView.performBatchUpdates(nil)
            for case let cell as ChatMessageCell in self.collectionView.visibleCells where changed.contains(cell.messageId) {
                if let measurement = self.measurementCache[cell.messageId] { cell.applyMeasurement(measurement); cell.layoutIfNeeded() }
            }
            // At the bottom of the chat the circle grows upwards: the newest messages stay in view.
            if distance < 160 { self.collectionView.layoutIfNeeded(); self.restoreDistanceFromBottom(max(0, distance)) }
        }
    }

    // MARK: - Top edge

    /// The system's soft edge under the header, as in Messages (iOS 26).
    func setSoftTopEdge(_ shown: Bool) {
        guard #available(iOS 26.0, *), collectionView.topEdgeEffect.isHidden == shown else { return }
        collectionView.topEdgeEffect.isHidden = !shown
    }

    /// A view that floats over the top of the messages: the soft edge covers them behind it too.
    @available(iOS 26.0, *) func extendTopEdge(under view: UIView) {
        let interaction = UIScrollEdgeElementContainerInteraction()
        interaction.scrollView = collectionView
        interaction.edge = .top
        view.addInteraction(interaction)
    }

    // MARK: - Setup

    private func setupCollectionView() {
        let layout = UICollectionViewFlowLayout()
        layout.scrollDirection = .vertical
        layout.minimumLineSpacing = 0
        layout.minimumInteritemSpacing = 0

        collectionView = UICollectionView(frame: view.bounds, collectionViewLayout: layout)
        // Shown by the chat's layout (setSoftTopEdge), never together with its own fade: the two darkened the messages twice.
        if #available(iOS 26.0, *) {
            collectionView.topEdgeEffect.style = .soft
            collectionView.topEdgeEffect.isHidden = true
        }
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = .clear
        // Hidden until the first snapshot lands at the bottom — see
        // `hasRevealedCollectionView` doc above and `revealCollectionView()`.
        collectionView.alpha = 0
        collectionView.delegate = self
        collectionView.keyboardDismissMode = .interactive
        collectionView.alwaysBounceVertical = true

        // Non-inverted: standard top-to-bottom layout
        collectionView.contentInsetAdjustmentBehavior = .never

        // Tap to dismiss keyboard (only fires on empty space, not on cells)
        let dismissTap = UITapGestureRecognizer(target: self, action: #selector(handleDismissTap(_:)))
        dismissTap.cancelsTouchesInView = false
        dismissTap.name = Self.dismissKeyboardTap
        dismissTap.delegate = self
        collectionView.addGestureRecognizer(dismissTap)

        // Pairx: two fingers drawn up or down select messages (ChatSelectionPanGesture); one finger scrolls.
        collectionView.panGestureRecognizer.maximumNumberOfTouches = 1
        let selectionPan = ChatSelectionPanGesture(target: self, action: #selector(handleSelectionPan(_:)))
        selectionPan.delegate = self
        collectionView.addGestureRecognizer(selectionPan)

        collectionView.register(ChatMessageCell.self, forCellWithReuseIdentifier: ChatMessageCell.reuseId)
        collectionView.register(ChatDateCell.self, forCellWithReuseIdentifier: ChatDateCell.reuseId)
        collectionView.register(ChatServiceCell.self, forCellWithReuseIdentifier: ChatServiceCell.reuseId)
        collectionView.register(ChatPollCell.self, forCellWithReuseIdentifier: ChatPollCell.reuseId)
        collectionView.register(ChatAppCell.self, forCellWithReuseIdentifier: ChatAppCell.reuseId)
        collectionView.register(ChatStoryCell.self, forCellWithReuseIdentifier: ChatStoryCell.reuseId)
        collectionView.register(ChatInviteCell.self, forCellWithReuseIdentifier: ChatInviteCell.reuseId)
        collectionView.register(ChatDriveCell.self, forCellWithReuseIdentifier: ChatDriveCell.reuseId)
        collectionView.register(ChatStickerCell.self, forCellWithReuseIdentifier: ChatStickerCell.reuseId)
        collectionView.register(ChatUnreadDividerCell.self, forCellWithReuseIdentifier: ChatUnreadDividerCell.reuseId)
        collectionView.register(ChatThreadCell.self, forCellWithReuseIdentifier: ChatThreadCell.reuseId)
        collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "loading")
        collectionView.register(UICollectionViewCell.self, forCellWithReuseIdentifier: "spacer")
        collectionView.register(ChatTypingCell.self, forCellWithReuseIdentifier: ChatTypingCell.reuseId)
        collectionView.prefetchDataSource = self

        view.addSubview(collectionView)

        // Sticky date pill — placed ABOVE the collection view so it stays
        // fixed on screen while the list scrolls underneath.
        floatingDateView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(floatingDateView)
        floatingDateView.onIdleFade = { [weak self] in self?.showDateLines(animated: true) }
        NSLayoutConstraint.activate([
            floatingDateView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            floatingDateView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            floatingDateView.heightAnchor.constraint(equalToConstant: ChatDateCell.cellHeight),
        ])
        floatingDateTopConstraint = floatingDateView.topAnchor.constraint(equalTo: view.topAnchor)
        floatingDateTopConstraint.isActive = true
    }

    private var floatingDateTopConstraint: NSLayoutConstraint!

    private func setupDataSource() {
        dataSource = UICollectionViewDiffableDataSource<ChatSection, ChatRow>(
            collectionView: collectionView
        ) { [weak self] collectionView, indexPath, item in
            guard let self else { return UICollectionViewCell() }
            switch item {
            case .topSpacer:
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "spacer", for: indexPath)
                cell.backgroundColor = .clear
                cell.isUserInteractionEnabled = false
                return cell
            case .message(let id):
                return self.configureMessageCell(collectionView: collectionView, indexPath: indexPath, messageId: id)
            case .dateSeparator(let id):
                return self.configureDateCell(collectionView: collectionView, indexPath: indexPath, dateId: id)
            case .loadingIndicator:
                return self.configureLoadingCell(collectionView: collectionView, indexPath: indexPath)
            case .typing:
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChatTypingCell.reuseId, for: indexPath) as! ChatTypingCell
                self.configureTyping(cell)
                return cell
            case .unreadDivider:
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChatUnreadDividerCell.reuseId, for: indexPath)
                (cell as? ChatUnreadDividerCell)?.stripTop = self.unreadDividerSpacing(in: self.dataSource.snapshot().itemIdentifiers).top
                cell.isUserInteractionEnabled = false
                return cell
            case .service(let id):
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChatServiceCell.reuseId, for: indexPath) as! ChatServiceCell
                let target = (self.messageMap[id]?.msg as? MessageData)?.serviceTarget
                cell.configure(text: self.serviceTexts[id] ?? "",
                               onTap: target.map { target in { [weak self] in self?.actions.onJumpToMessage?(target) } },
                               onHold: self.actions.onServiceHold.map { hold in { hold(id) } })
                return cell
            case .poll(let id):
                return self.configurePollCell(collectionView: collectionView, indexPath: indexPath, messageId: id)
            case .app(let id):
                return self.configureAppCell(collectionView: collectionView, indexPath: indexPath, messageId: id)
            case .story(let id):
                return self.configureStoryCell(collectionView: collectionView, indexPath: indexPath, messageId: id)
            case .invite(let id):
                return self.configureInviteCell(collectionView: collectionView, indexPath: indexPath, messageId: id)
            case .drive(let id):
                return self.configureDriveCell(collectionView: collectionView, indexPath: indexPath, messageId: id)
            case .sticker(let id):
                return self.configureStickerCell(collectionView: collectionView, indexPath: indexPath, messageId: id)
            case .thread(let id):
                let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChatThreadCell.reuseId, for: indexPath) as! ChatThreadCell
                let mine = self.messageMap[id]?.msg.senderId == self.currentUserId
                let views = (self.messageMap[id]?.msg as? MessageData)?.views
                if id == self.commentsRoot, let thread = self.threadInfos[id] {
                    cell.configureDivider(thread)
                } else if self.threadInfos[id] == nil, let views {
                    cell.configure(views: views, mine: mine, leading: self.isGroup && !mine ? 52 : 12)
                } else if let thread = self.threadInfos[id] {
                    cell.configure(thread, mine: mine, leading: self.isGroup && !mine ? 52 : 12, accent: UIColor(self.theme.accent), views: views) { [weak self] in
                        self?.actions.onThreadTap?(id)
                    }
                }
                // While messages are selected it stands by its message, and a tap on it opens nothing.
                cell.shiftContent(self.isSelectionMode && self.threadRowShifts(id) ? ChatMessageCell.selectionOffset : 0)
                cell.isUserInteractionEnabled = !self.isSelectionMode
                return cell
            }
        }
    }

    // MARK: - Cell Configuration (Pure UIKit)

    private func configureStoryCell(collectionView: UICollectionView, indexPath: IndexPath, messageId: Int) -> UICollectionViewCell {
        guard let entry = messageMap[messageId], let message = entry.msg as? MessageData, let story = message.story else {
            return collectionView.dequeueReusableCell(withReuseIdentifier: "loading", for: indexPath)
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChatStoryCell.reuseId, for: indexPath) as! ChatStoryCell
        let mine = message.senderId == currentUserId
        let mark = messageId < 0 ? ChatMessageCell.clock(color: .secondaryLabel)
            : message.hidesTicks ? nil : message.isRead ? ChatMessageCell.doubleCheck(color: UIColor(theme.accent)) : ChatMessageCell.singleCheck(color: .secondaryLabel)
        cell.configure(messageId: messageId, story: story, text: message.text, isMine: mine, showsSender: isGroup && !mine, senderName: message.senderName,
                       senderColor: UIColor(theme.senderColor(for: message.senderId)), time: Date(isoString: message.createdAt)?.timeOnly ?? "",
                       bubbleColor: UIColor(mine ? theme.bubbleOutgoing : theme.bubbleIncoming), status: mine ? mark : nil)
        describeCard(cell, message, isMine: mine, card: cell.accessibilityLabel ?? "")
        cell.onTap = { [weak self] in self?.actions.onStoryTap?(story) }
        addLongPressIfNeeded(to: cell, messageId: messageId)
        // Pairx: selected as a message is (ChatSelection.swift).
        addSelectionTapIfNeeded(to: cell, messageId: messageId)
        applyCardSelection(cell, messageId: messageId)
        return cell
    }


    private func configureDriveCell(collectionView: UICollectionView, indexPath: IndexPath, messageId: Int) -> UICollectionViewCell {
        guard let entry = messageMap[messageId], let message = entry.msg as? MessageData, let link = FilesShareLink.parse(message.text) else {
            return collectionView.dequeueReusableCell(withReuseIdentifier: "loading", for: indexPath)
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChatDriveCell.reuseId, for: indexPath) as! ChatDriveCell
        let mine = message.senderId == currentUserId
        let mark = messageId < 0 ? ChatMessageCell.clock(color: .secondaryLabel)
            : message.hidesTicks ? nil : message.isRead ? ChatMessageCell.doubleCheck(color: UIColor(theme.accent)) : ChatMessageCell.singleCheck(color: .secondaryLabel)
        // Before configure: its first paint may already find the card changed since it was measured.
        cell.onOpen = { [weak self] link in self?.actions.onDriveOpen?(link) }
        cell.onResize = { [weak self] in DispatchQueue.main.async { self?.driveResized(messageId) } }
        cell.onSenderTap = { [weak self] id in self?.actions.onSenderTap?(id) }
        // In a group another's card names its author and stands by their avatar, as their bubbles do.
        let group = isGroup ? (color: UIColor(theme.senderColor(for: message.senderId)), id: message.senderId, avatarURL: message.chatSenderAvatarUrl,
                               first: entry.grouping.isFirstInGroup, last: entry.grouping.isLastInGroup) : nil
        cell.configure(link: link, sender: message.senderName ?? "", preview: ChatDriveCell.preview, isMine: mine,
                       bubbleColor: UIColor(mine ? theme.bubbleOutgoing : theme.bubbleIncoming),
                       textColor: UIColor(theme.fgPrimary), mutedColor: UIColor(theme.fgSecondary),
                       time: Date(isoString: message.createdAt)?.timeOnly ?? "", status: mine ? mark : nil,
                       height: driveHeights[messageId] ?? 0, group: group)
        describeCard(cell, message, isMine: mine, card: (cell.accessibilityElements?.first as? NSObject)?.accessibilityLabel ?? "")
        addLongPressIfNeeded(to: cell, messageId: messageId)
        addSelectionTapIfNeeded(to: cell, messageId: messageId)
        applyCardSelection(cell, messageId: messageId)
        return cell
    }

    /// A card's height: the time beside its second line, or in a row of its own (ChatDriveCell).
    private func driveHeight(_ message: MessageData, _ link: FilesShareLink) -> CGFloat {
        let mine = message.senderId == currentUserId
        let first = messageMap[message.id]?.grouping.isFirstInGroup ?? true
        return ChatDriveCell.height(link, preview: ChatDriveCell.preview, time: Date(isoString: message.createdAt)?.timeOnly ?? "",
                                    ticks: mine && (message.id < 0 || !message.hidesTicks),
                                    named: isGroup && !mine && first && !(message.senderName ?? "").isEmpty)
    }

    /// A card's «Запросить доступ» came or went (the shares were read, access given): its row takes its new height,
    /// the rows around it glide, and a chat read at its end stays at its end.
    private func driveResized(_ messageId: Int) {
        guard let message = messageMap[messageId]?.msg as? MessageData, let link = FilesShareLink.parse(message.text) else { return }
        let height = driveHeight(message, link)
        guard driveHeights[messageId] != height else { return }
        let keepsBottom = holdsBottomNow
        driveHeights[messageId] = height
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.25) {
            self.collectionView.collectionViewLayout.invalidateLayout()
            self.collectionView.layoutIfNeeded()
        }
        if keepsBottom { scrollToBottom(animated: true) }
    }

    private func configureInviteCell(collectionView: UICollectionView, indexPath: IndexPath, messageId: Int) -> UICollectionViewCell {
        guard let entry = messageMap[messageId], let message = entry.msg as? MessageData, let invite = message.invite else {
            return collectionView.dequeueReusableCell(withReuseIdentifier: "loading", for: indexPath)
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChatInviteCell.reuseId, for: indexPath) as! ChatInviteCell
        let mine = message.senderId == currentUserId
        let mark = messageId < 0 ? ChatMessageCell.clock(color: .secondaryLabel)
            : message.hidesTicks ? nil : message.isRead ? ChatMessageCell.doubleCheck(color: UIColor(theme.accent)) : ChatMessageCell.singleCheck(color: .secondaryLabel)
        cell.configure(messageID: String(messageId), invite: invite, photo: message.invitePhotoUrl, state: ChatInviteCell.state(invite, mine: mine), isMine: mine, accent: UIColor(theme.accent),
                       bubbleColor: UIColor(mine ? theme.bubbleOutgoing : theme.bubbleIncoming), time: Date(isoString: message.createdAt)?.timeOnly ?? "",
                       status: mine ? mark : nil)
        describeCard(cell, message, isMine: mine, card: invite.title)
        cell.onAnswer = { [weak self] join in self?.actions.onInviteAnswer?(messageId, join) }
        cell.onOpen = { [weak self] in self?.actions.onInviteOpen?(invite) }
        addLongPressIfNeeded(to: cell, messageId: messageId)
        addSelectionTapIfNeeded(to: cell, messageId: messageId)
        applyCardSelection(cell, messageId: messageId)
        return cell
    }

    private func configureStickerCell(collectionView: UICollectionView, indexPath: IndexPath, messageId: Int) -> UICollectionViewCell {
        guard let entry = messageMap[messageId], let message = entry.msg as? MessageData, let sticker = message.sticker else {
            return collectionView.dequeueReusableCell(withReuseIdentifier: "loading", for: indexPath)
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChatStickerCell.reuseId, for: indexPath) as! ChatStickerCell
        let mine = message.senderId == currentUserId
        let mark = messageId < 0 ? (message.isUnsent ? nil : ChatMessageCell.clock(color: .secondaryLabel))
            : message.hidesTicks ? nil : message.isRead ? ChatMessageCell.doubleCheck(color: UIColor(theme.accent)) : ChatMessageCell.singleCheck(color: .secondaryLabel)
        cell.configure(messageId: messageId, sticker: sticker, isMine: mine, showsSender: isGroup && !mine && entry.grouping.isFirstInGroup, senderName: message.senderName,
                       senderColor: UIColor(theme.senderColor(for: message.senderId)), reply: resolveReply(for: message), accent: UIColor(theme.accent),
                       time: Date(isoString: message.createdAt)?.timeOnly ?? "", status: mine ? mark : nil, unsent: message.isUnsent, reactions: message.reactions,
                       palette: theme.palette, avatarColumn: isGroup, showsAvatar: entry.grouping.isLastInGroup, senderID: message.senderId,
                       senderAvatarURL: message.chatSenderAvatarUrl)
        describeCard(cell, message, isMine: mine, card: Strings.Bubble.stickerLabel(sticker.emoji), reacts: true)
        cell.onTap = { [weak self] in self?.actions.onStickerTap?(sticker) }
        cell.onSenderTap = { [weak self] id in self?.actions.onSenderTap?(id) }
        cell.onReactionTap = { [weak self] emoji in self?.actions.onReactionTap?(messageId, emoji) }
        cell.onReplyTap = { [weak self] in
            guard let self, let reply = message.replyToId else { return }
            self.actions.onJumpToMessage?(reply)
        }
        addLongPressIfNeeded(to: cell, messageId: messageId)
        // Pairx: a sticker is answered with a swipe to the left, as a bubble is.
        addSwipeGestureIfNeeded(to: cell, messageId: messageId)
        addSelectionTapIfNeeded(to: cell, messageId: messageId)
        applyCardSelection(cell, messageId: messageId)
        return cell
    }

    private func configurePollCell(collectionView: UICollectionView, indexPath: IndexPath, messageId: Int) -> UICollectionViewCell {
        guard let entry = messageMap[messageId], let message = entry.msg as? MessageData, let poll = message.poll else {
            return collectionView.dequeueReusableCell(withReuseIdentifier: "loading", for: indexPath)
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChatPollCell.reuseId, for: indexPath) as! ChatPollCell
        let mine = message.senderId == currentUserId
        let mark = messageId < 0 ? ChatMessageCell.clock(color: .secondaryLabel)
            : message.hidesTicks ? nil : message.isRead ? ChatMessageCell.doubleCheck(color: UIColor(theme.accent)) : ChatMessageCell.singleCheck(color: .secondaryLabel)
        cell.configure(messageId: messageId, poll: poll, isMine: mine, isGroup: isGroup, senderName: message.senderName,
                       senderColor: UIColor(theme.senderColor(for: message.senderId)), time: Date(isoString: message.createdAt)?.timeOnly ?? "",
                       bubbleColor: UIColor(mine ? theme.bubbleOutgoing : theme.bubbleIncoming),
                       status: mark, senderId: message.senderId, avatarURL: message.chatSenderAvatarUrl, lastInRun: entry.grouping.isLastInGroup)
        cell.onSenderTap = { [weak self] id in self?.actions.onSenderTap?(id) }
        describeCard(cell, message, isMine: mine, card: poll.question)
        cell.actions.vote = { [weak self] id, options in self?.actions.onPollVote?(id, options) }
        cell.actions.results = { [weak self] id in self?.actions.onPollResults?(id) }
        addLongPressIfNeeded(to: cell, messageId: messageId)
        // Pairx: selected as a message is (ChatSelection.swift).
        addSelectionTapIfNeeded(to: cell, messageId: messageId)
        applyCardSelection(cell, messageId: messageId)
        return cell
    }

    private func configureAppCell(collectionView: UICollectionView, indexPath: IndexPath, messageId: Int) -> UICollectionViewCell {
        guard let entry = messageMap[messageId], let message = entry.msg as? MessageData, let app = message.app else {
            return collectionView.dequeueReusableCell(withReuseIdentifier: "loading", for: indexPath)
        }
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChatAppCell.reuseId, for: indexPath) as! ChatAppCell
        let mine = message.senderId == currentUserId
        let mark = messageId < 0 ? ChatMessageCell.clock(color: .secondaryLabel)
            : message.hidesTicks ? nil : message.isRead ? ChatMessageCell.doubleCheck(color: UIColor(theme.accent)) : ChatMessageCell.singleCheck(color: .secondaryLabel)
        cell.configure(messageId: messageId, app: app, isMine: mine, isGroup: isGroup, senderName: message.senderName,
                       senderColor: UIColor(theme.senderColor(for: message.senderId)), time: Date(isoString: message.createdAt)?.timeOnly ?? "",
                       bubbleColor: UIColor(mine ? theme.bubbleOutgoing : theme.bubbleIncoming),
                       textColor: UIColor(theme.fgPrimary), mutedColor: UIColor(theme.fgSecondary), accent: UIColor(theme.accent), status: mark,
                       senderId: message.senderId, avatarURL: message.chatSenderAvatarUrl, lastInRun: entry.grouping.isLastInGroup)
        cell.onSenderTap = { [weak self] id in self?.actions.onSenderTap?(id) }
        describeCard(cell, message, isMine: mine, card: app.name)
        cell.onOpen = { [weak self] id in self?.actions.onAppOpen?(id) }
        addLongPressIfNeeded(to: cell, messageId: messageId)
        // Pairx: selected as a message is (ChatSelection.swift).
        addSelectionTapIfNeeded(to: cell, messageId: messageId)
        applyCardSelection(cell, messageId: messageId)
        return cell
    }

    private func configureMessageCell(collectionView: UICollectionView, indexPath: IndexPath, messageId: Int) -> UICollectionViewCell {
        guard let entry = messageMap[messageId] else {
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "loading", for: indexPath)
            return cell
        }

        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChatMessageCell.reuseId, for: indexPath) as! ChatMessageCell


        let msg = entry.msg
        let grouping = entry.grouping
        let isMine = msg.senderId == currentUserId
        let replyInfo = resolveReply(for: msg)

        cell.configure(
            message: msg,
            isMine: isMine,
            grouping: grouping,
            isGroup: isGroup,
            theme: theme,
            replyInfo: replyInfo,
            // Pairx: a queued message has nothing to open yet; the cell-level tap handles it whole.
            onImageTap: messageId < 0 ? nil : actions.onImageTap,
            onVideoTap: messageId < 0 ? nil : actions.onVideoTap,
            onFileTap: messageId < 0 ? nil : actions.onFileTap
        )
        cell.setPhotoHidden(hiddenPhotoMessageId)
        cell.setUploadProgress(messageId < 0 ? uploadProgress[messageId] : nil)
        if let url = cell.fileURL { cell.setDownload(AttachmentStore.shared.state(for: url)) }
        showTransfer(in: cell)
        // The message menu's actions, plus the quick reaction a double tap puts, as VoiceOver's rotor actions.
        let menu = spokenActions(msg, isMine: isMine), quickReaction = spokenReaction(msg.id)
        // Pairx: the transcribe button, out of VoiceOver's reach inside the message (ChatTranscript.swift).
        var transcribe: [UIAccessibilityCustomAction] = []
        if messageId > 0, msg.attachmentType == .voice,
           let string = msg.attachmentUrl, let url = URL(string: string, relativeTo: PairxChatMedia.baseURL) {
            let name = TranscriptionService.shared.phase(messageId) == .expanded ? Strings.Bubble.hideTranscript : Strings.Bubble.transcribe
            transcribe = [UIAccessibilityCustomAction(name: name) { _ in TranscriptionService.shared.toggle(messageId: messageId, url: url); return true }]
        }
        cell.configureAccessibility(label: spokenText(msg, isMine: isMine, reply: replyInfo), actions: messageId < 0 ? [] : menu + transcribe + (reactable ? [quickReaction] : []),
                                    kind: messageId < 0 ? nil : msg.attachmentType)
        cell.onReactionTap = { [weak self] msgId, emoji in
            self?.actions.onReactionTap?(msgId, emoji)
        }
        cell.onSenderTap = { [weak self] id in self?.actions.onSenderTap?(id) }
        cell.onViaTap = { [weak self] bot in self?.actions.onViaTap?(bot) }
        cell.onBotButton = { [weak self] row, column in self?.actions.onBotButton?(messageId, row, column) }
        cell.onLinkTap = { [weak self] url, concealed in
            if let handler = self?.actions.onMessageLinkTap {
                handler(url, concealed, messageId)
            } else {
                self?.actions.onLinkTap?(url, concealed)
            }
        }
        cell.onLinkOpenInBackground = { [weak self] url in
            self?.actions.onLinkOpenInBackground?(url, messageId)
        }
        cell.onLinkShare = { [weak self] url in
            self?.actions.onLinkShare?(url)
        }
        cell.onLinkPreviewLoaded = { [weak self] msgId in
            self?.reloadCellForLinkPreview(messageId: msgId)
        }
        cell.onImageSizeResolved = { [weak self] msgId in
            self?.reloadCellForImageSize(messageId: msgId)
        }
        cell.onExpandMessage = { [weak self] msgId in
            self?.expandMessage(messageId: msgId)
        }
        // Pairx: a quote lights up its own words in the message it is taken from (`highlightMessage`).
        let quote = replyInfo.flatMap { info in info.quote ? info.quoteOffset.map { (offset: $0, text: info.text) } : nil }
        cell.onReplyElsewhereTap = { [weak self] chat, message in
            self?.pendingQuote = quote.map { (message, $0.offset, $0.text, Date()) }
            self?.actions.onOpenElsewhere?(chat, message)
        }
        cell.onReplyPreviewTap = { [weak self] targetId in
            self?.pendingQuote = quote.map { (targetId, $0.offset, $0.text, Date()) }
            if let action = self?.actions.onJumpToMessage { action(targetId) }
            else { self?.scrollToMessage(id: targetId, animated: true, highlight: true) }
        }
        if msg.attachmentType == .call {
            cell.onCallBack = { [weak self] in
                guard let self else { return }
                let peerId = isMine ? self.friendId : msg.senderId
                // Pairx: back with the kind of call it was.
                let record = (msg as? MessageData)?.call
                let isVideo = record?.video ?? false
                let back = { [weak self] in
                    guard let self else { return }
                    self.actions.onCallBack?(peerId, self.friendName, self.friendAvatarUrl, isVideo)
                }
                // A call people were added to: come back into it while it goes on, call everyone again once it is over. Its record's ID begins with the call's.
                if record?.group == true, let call = record?.id.split(separator: "-").first.map(String.init), !call.isEmpty {
                    CallCenter.shared.openGroupCall(call, fallback: back)
                } else { back() }
            }
        }

        // Apply pre-calculated measurement
        if let measurement = measurement(of: messageId) {
            cell.applyMeasurement(measurement)
        }

        // Selection mode
        cell.setSelectionMode(
            active: isSelectionMode,
            selected: selectedMessageIds.contains(messageId),
            animated: false
        )

        // Clean up any stale highlight overlay
        cell.contentView.viewWithTag(9999)?.removeFromSuperview()

        addSwipeGestureIfNeeded(to: cell, messageId: messageId)
        addDoubleTapIfNeeded(to: cell, messageId: messageId)
        addLongPressIfNeeded(to: cell, messageId: messageId)
        addSelectionTapIfNeeded(to: cell, messageId: messageId)
        return cell
    }

    private func configureDateCell(collectionView: UICollectionView, indexPath: IndexPath, dateId: String) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: ChatDateCell.reuseId, for: indexPath) as! ChatDateCell
        let date = dateSeparatorDates[dateId] ?? Date()
        cell.configure(date: date)
        // A cell that stood for a line the pill was holding comes back for another day.
        cell.alpha = 1
        return cell
    }

    private func configureLoadingCell(collectionView: UICollectionView, indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "loading", for: indexPath)
        if cell.contentView.viewWithTag(888) == nil {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.tag = 888
            spinner.startAnimating()
            spinner.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(spinner)
            NSLayoutConstraint.activate([
                spinner.centerXAnchor.constraint(equalTo: cell.contentView.centerXAnchor),
                spinner.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor),
                spinner.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 10),
                spinner.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -10),
            ])
        }
        // The row is used again for each page: a wheel taken off screen stops turning and came back standing still.
        (cell.contentView.viewWithTag(888) as? UIActivityIndicatorView)?.startAnimating()
        return cell
    }

    // MARK: - Apply Data

    func applySnapshot(animated: Bool = false) {
        // A data refresh normally supersedes an in-flight spacer completion.
        // Preserve a bottom intent already captured for a keyboard/reply or
        // bounds transition: the inset pass can transiently make
        // `isCurrentlyNearBottom` false, so waiting for a fresh capture would
        // lose the user's request to stay pinned. A manual drag clears this
        // intent before an unrelated snapshot reaches here.
        if pendingBottomAnchor == nil {
            layoutContextGeneration &+= 1
        }
        // Rows of a part, or in place of one, are history: none of them has just come or been sent, but for those queued here.
        let elsewhere = part != nil || appliedPart != part
        appliedPart = part
        messageMap.removeAll(keepingCapacity: true)
        albumHosts.removeAll(keepingCapacity: true); albumLast.removeAll(keepingCapacity: true)
        dateSeparatorDates.removeAll(keepingCapacity: true)
        var rows: [ChatRow] = []

        if isLoadingMore { rows.append(.loadingIndicator) }

        let maxWidth = collectionView?.bounds.width ?? UIScreen.main.bounds.width
        // A message already on screen that changed height (a first reaction, an edit): the layout keeps the old
        // height until it is invalidated, so the bubble would overlap the next one.
        var resized = false

        for item in chatItems {
            switch item {
            case .message(let msg, let grouping):
                messageMap[msg.id] = (msg, grouping)
                // Pairx: a group's service message is a centred line, not a bubble.
                if let text = (msg as? MessageData)?.serviceText {
                    serviceTexts[msg.id] = text
                    serviceHeights[msg.id] = ChatServiceCell.height(for: text, width: maxWidth)
                    rows.append(.service(id: msg.id))
                    continue
                }
                // Pairx: a sticker stands without a bubble.
                if let message = msg as? MessageData, message.sticker != nil {
                    let mine = msg.senderId == currentUserId
                    let before = stickerHeights[msg.id]
                    let height = ChatStickerCell.height(showsSender: isGroup && !mine && grouping.isFirstInGroup, hasReply: msg.replyToId != nil,
                                                        reactions: msg.reactions, width: maxWidth)
                    stickerHeights[msg.id] = height
                    // A first reaction or the last one taken back changes the row's height, as a bubble's.
                    if let before, before != height { resized = true }
                    rows.append(.sticker(id: msg.id))
                    continue
                }
                // Pairx: a link of «Файлы» alone is its card: a message with nothing else
                // (no reply, no forward, no attachment), as the Mac draws it.
                if let message = msg as? MessageData, message.attachmentType == nil, message.replyToId == nil,
                   message.forwardSenderName == nil, let link = FilesShareLink.parse(message.text) {
                    let before = driveHeights[msg.id], height = driveHeight(message, link)
                    driveHeights[msg.id] = height
                    if let before, before != height { resized = true }
                    rows.append(.drive(id: msg.id))
                    continue
                }
                // Pairx: an invitation to a community is a card with its answers.
                if let invite = (msg as? MessageData)?.invite {
                    inviteHeights[msg.id] = ChatInviteCell.height(invite: invite)
                    rows.append(.invite(id: msg.id))
                    continue
                }
                // Pairx: a story in a message is a card of its own.
                if let story = (msg as? MessageData)?.story {
                    let mine = msg.senderId == currentUserId
                    storyHeights[msg.id] = ChatStoryCell.height(story: story, text: msg.text, width: maxWidth, showsSender: isGroup && !mine)
                    rows.append(.story(id: msg.id))
                    continue
                }
                // Pairx: a poll is a bubble of its own.
                if let poll = (msg as? MessageData)?.poll {
                    let mine = msg.senderId == currentUserId
                    pollHeights[msg.id] = ChatPollCell.height(poll: poll, width: maxWidth, isGroup: isGroup, isMine: mine, showsSender: isGroup && !mine)
                    rows.append(.poll(id: msg.id))
                    continue
                }
                // Pairx: an app is a card of its own.
                if let app = (msg as? MessageData)?.app {
                    let mine = msg.senderId == currentUserId
                    appHeights[msg.id] = ChatAppCell.height(app: app, width: maxWidth, isGroup: isGroup, isMine: mine, showsSender: isGroup && !mine)
                    rows.append(.app(id: msg.id))
                    continue
                }
                rows.append(.message(id: msg.id))
                // Pairx: a root's thread stands under it, as Discord shows a thread's starter.
                // A post of announcements has its views there, with comments switched off too.
                let data = msg as? MessageData
                threadInfos[msg.id] = data?.thread
                if data?.thread != nil || data?.views != nil { rows.append(.thread(rootId: msg.id)) }
                for tile in msg.albumTiles { albumHosts[tile.id] = msg.id }
                if let last = msg.albumTiles.last { albumLast[msg.id] = last.id }

                // Pre-calculate measurement
                let isMine = msg.senderId == currentUserId
                let replyInfo = resolveReply(for: msg)
                // Measured again only when something it depends on changed: the same message (its revision), place in
                // its group, quote, width and selection mode keep the height measured before. Anything else that
                // changes every height (text size, the user) empties the cache.
                let inputs = data?.revision.map { MeasureInputs(revision: $0, isMine: isMine, grouping: grouping, isGroup: isGroup, reply: replyInfo,
                                                                 width: maxWidth, selection: isSelectionMode) }
                if let inputs, measurementCache[msg.id] != nil, measuredInputs[msg.id] == inputs { continue }
                let before = measurementCache[msg.id]?.cellHeight
                let measured = ChatMessageCell.measure(
                    message: msg, isMine: isMine, grouping: grouping,
                    isGroup: isGroup, replyInfo: replyInfo, cellWidth: maxWidth,
                    isSelectionActive: isSelectionMode
                )
                measurementCache[msg.id] = measured
                measuredInputs[msg.id] = inputs
                if let before, before != measured.cellHeight { resized = true }
            case .dateSeparator(let date):
                // Bucket by start-of-day so successive page loads return
                // the same row id for the same day. Keying by raw
                // `timeIntervalSince1970` made the diffable data source
                // delete-and-reinsert the separator on every page fetch.
                let day = Calendar.current.startOfDay(for: date)
                let id = "date_\(Int(day.timeIntervalSince1970))"
                dateSeparatorDates[id] = date
                rows.append(.dateSeparator(id: id))
            }
        }

        // Deduplicate rows (safety net against duplicate message IDs)
        var seenRows = Set<ChatRow>()
        rows = rows.filter { seenRows.insert($0).inserted }

        // Non-inverted: rows stay in natural order (oldest first = index 0 = visual top)

        // --- Unread divider ---------------------------------------------------
        // On the first applySnapshot after the VC loads (once we actually
        // know currentUserId), scan chatItems for the oldest incoming
        // message with `isRead == false` — that's where the divider goes.
        // The result is cached in `firstUnreadMessageId` and *not*
        // recomputed on subsequent snapshots, so messages being marked read
        // (as the user scrolls past them) don't make the banner move.
        // Defer divider computation until the network refresh has
        // landed — otherwise a cache that's missing recently-arrived
        // unreads would pin the banner to the wrong message, and the
        // pin-once policy means it would stay wrong for the session.
        var placedDivider = false
        if !didComputeUnreadDivider, currentUserId != nil, hasRefreshedFromNetwork {
            didComputeUnreadDivider = true
            placedDivider = true
            dividerOwed = part != nil && initialUnreadCount > 0 && unreadAfterId.map { !hasIncoming(after: $0) } ?? false
            firstUnreadMessageId = dividerOwed ? nil : Self.findFirstUnreadIncoming(
                chatItems: chatItems,
                currentUserId: currentUserId,
                unreadCount: initialUnreadCount,
                after: unreadAfterId
            )
        } else if dividerOwed, let mark = unreadAfterId, hasIncoming(after: mark), let first = firstServerId, first <= mark {
            dividerOwed = false
            firstUnreadMessageId = Self.findFirstUnreadIncoming(chatItems: chatItems, currentUserId: currentUserId, unreadCount: initialUnreadCount, after: mark)
        }
        if let unreadId = firstUnreadMessageId,
           let idx = rows.firstIndex(where: { Self.shownMessageId(of: $0) == unreadId }) {
            rows.insert(.unreadDivider(aboveMessageId: unreadId), at: idx)
        }
        // Someone types: the bubble of dots after the newest message, where theirs will stand.
        if typing != nil, !rows.isEmpty { rows.append(.typing) }

        // --- Jump-to-bottom badge count -------------------------------------
        // Count NEW incoming messages that appear since the last snapshot
        // while the user is NOT near the bottom. On the initial load, seed
        // the id set without incrementing (those aren't "new", they're just
        // history).
        let currentIncomingIds = Set(chatItems.flatMap { item -> [Int] in
            switch item {
            case .message(let msg, _):
                return (msg.senderId != currentUserId) ? [msg.id] : []
            case .dateSeparator: return []
            }
        })
        // Only below the previous newest message: an older page loaded above holds history, not new messages.
        let orderedIds = chatItems.compactMap { item -> Int? in
            if case .message(let msg, _) = item { return msg.id }; return nil
        }
        let newer: Set<Int>? = previousNewestMessageId.flatMap { orderedIds.lastIndex(of: $0) }.map { Set(orderedIds[($0 + 1)...]) }
        var newIncoming = currentIncomingIds.subtracting(previousMessageIds)
        if let newer { newIncoming.formIntersection(newer) }
        if hasLoadedInitialData, !elsewhere, !countsNone {
            if !newIncoming.isEmpty && !isCurrentlyNearBottom {
                jumpButtonBadgeCount += newIncoming.count
                actions.onUnreadCountChanged?(jumpButtonBadgeCount)
            }
        }
        // Read semantics: signal "user has seen incoming"
        // iff the delta contains an incoming message AND the user is
        // actually at the bottom (where the new content lands). The VC
        // funnels this into a server `markRead`.
        if !newIncoming.isEmpty && isCurrentlyNearBottom {
            actions.onIncomingBecameVisible?()
        }
        if didComputeUnreadDivider { countsNone = false }
        previousMessageIds = currentIncomingIds
        previousNewestMessageId = orderedIds.last { $0 > 0 }
        // ---------------------------------------------------------------------

        // Pin-to-bottom: compute spacer height from pre-calculated measurements
        let minTop = max(view.safeAreaInsets.top, additionalTopInset)
        let boundsHeight = collectionView?.bounds.height ?? UIScreen.main.bounds.height
        let visibleHeight = boundsHeight - minTop - additionalBottomInset
        var totalContentHeight: CGFloat = 0
        for row in rows {
            switch row {
            case .message(let id):
                totalContentHeight += measurement(of: id)?.cellHeight ?? 50
            case .dateSeparator:
                totalContentHeight += ChatDateCell.cellHeight
            case .loadingIndicator:
                totalContentHeight += 40
            case .typing:
                totalContentHeight += ChatTypingCell.cellHeight
            case .unreadDivider:
                totalContentHeight += unreadDividerSpacing(in: rows).height
            case .service(let id):
                totalContentHeight += serviceHeights[id] ?? 36
            case .poll(let id):
                totalContentHeight += pollHeights[id] ?? 240
            case .app(let id):
                totalContentHeight += appHeights[id] ?? 120
            case .story(let id):
                totalContentHeight += storyHeights[id] ?? 260
            case .invite(let id):
                totalContentHeight += inviteHeights[id] ?? 150
            case .drive(let id):
                totalContentHeight += driveHeights[id] ?? 90
            case .sticker(let id):
                totalContentHeight += stickerHeights[id] ?? 170
            case .thread:
                totalContentHeight += ChatThreadCell.cellHeight
            case .topSpacer:
                break
            }
        }
        topSpacerHeight = max(0, visibleHeight - totalContentHeight)
        if topSpacerHeight > 0 {
            rows.insert(.topSpacer, at: 0)
        }

        // Check if structure changed (skip full apply if only content changed)
        let oldSnapshot = dataSource.snapshot()
        let oldItems = oldSnapshot.itemIdentifiers
        let structureChanged = rows != oldItems

        // Compute content hashes for reconfiguration
        let existingIds = Set(oldItems.compactMap { item -> Int? in
            switch item { case .message(let id), .invite(let id), .drive(let id), .sticker(let id), .story(let id): return id; default: return nil }
        })
        var changedRows: [ChatRow] = []
        var newHashes: [Int: Int] = [:]
        // Pairx: a poll changes with every vote; its bubble is redrawn, and laid out again when its height changed.
        var pollResized = false
        var newPollStates: [Int: (poll: Poll, read: Bool)] = [:]
        for row in rows {
            guard case .poll(let id) = row, let message = messageMap[id]?.msg as? MessageData, let poll = message.poll else { continue }
            newPollStates[id] = (poll, message.isRead)
            if let old = pollStates[id], old.poll != poll || old.read != message.isRead {
                changedRows.append(row)
                if old.poll.results_visible != poll.results_visible || old.poll.explanation != poll.explanation { pollResized = true }
            }
        }
        pollStates = newPollStates
        // An app card changes with its read mark, its live card and who is in it; a line
        // that comes or goes changes its height.
        var newAppStates: [Int: (app: AppRef, read: Bool)] = [:]
        for row in rows {
            guard case .app(let id) = row, let message = messageMap[id]?.msg as? MessageData, let app = message.app else { continue }
            newAppStates[id] = (app, message.isRead)
            if let old = appStates[id], old.app != app || old.read != message.isRead {
                changedRows.append(row)
                if old.app.card?.text != app.card?.text || old.app.present != app.present { pollResized = true }
            }
        }
        appStates = newAppStates
        var newThreadStates: [Int: ThreadRowState] = [:]
        for row in rows {
            guard case .thread(let id) = row else { continue }
            let state = ThreadRowState(thread: threadInfos[id], views: (messageMap[id]?.msg as? MessageData)?.views, divider: id == commentsRoot)
            newThreadStates[id] = state
            if let old = threadStates[id], old != state { changedRows.append(row) }
        }
        threadStates = newThreadStates
        for row in rows {
            if case .message(let id) = row, let entry = messageMap[id] {
                // The same message in the same place: its hash is the one taken before, without hashing it again.
                let revision = (entry.msg as? MessageData)?.revision
                if let revision, let old = hashedRevisions[id], old.revision == revision, old.grouping == entry.grouping, let hash = messageContentHash[id] {
                    newHashes[id] = hash
                    continue
                }
                var hasher = Hasher()
                hasher.combine(entry.msg.text)
                hasher.combine(entry.msg.isRead)
                hasher.combine(entry.msg.editedAt)
                hasher.combine(entry.msg.metaNote)
                hasher.combine(entry.msg.reactions.map { "\($0.emoji)\($0.count)\($0.me)" + ($0.faces ?? []).map { "\($0.id)\($0.avatar ?? "")" }.joined(separator: ",") })
                hasher.combine(entry.grouping)
                hasher.combine(entry.msg.attachmentUrl)
                hasher.combine(entry.msg.isUnsent)
                hasher.combine(entry.msg.albumTiles)
                hasher.combine(entry.msg.listenedState)
                // What comes or changes without the message's edit mark: a bot's buttons (editMessageReplyMarkup), the
                // link's card, the answered message, the author's photo, a file put in place of another.
                let drawn = entry.msg as? MessageData
                hasher.combine(drawn?.botButtons)
                hasher.combine(drawn?.viaBot)
                let card = entry.msg.linkPreviewData
                hasher.combine([card?.url, card?.title, card?.description, card?.siteName, card?.image])
                let reply = resolveReply(for: entry.msg)
                hasher.combine([reply?.sender, reply?.text, reply?.chat])
                hasher.combine(reply?.entities)
                hasher.combine(entry.msg.entities)
                hasher.combine([entry.msg.chatSenderName, entry.msg.chatSenderAvatarUrl, entry.msg.attachmentThumbUrl, entry.msg.fileName, entry.msg.forwardText])
                hasher.combine(entry.msg.fileSize)
                hasher.combine(entry.msg.duration)
                let hash = hasher.finalize()
                newHashes[id] = hash
                hashedRevisions[id] = revision.map { ($0, entry.grouping) }
                if existingIds.contains(id), messageContentHash[id] != hash {
                    changedRows.append(row)
                }
            } else if case .sticker(let id) = row, let entry = messageMap[id] {
                // Pairx: a sticker is drawn anew with its reactions, its ticks and its group place, as a bubble is.
                var hasher = Hasher()
                hasher.combine(entry.msg.isRead)
                hasher.combine(entry.msg.reactions.map { "\($0.emoji)\($0.count)\($0.me)" + ($0.faces ?? []).map { "\($0.id)\($0.avatar ?? "")" }.joined(separator: ",") })
                hasher.combine(entry.grouping)
                hasher.combine(entry.msg.isUnsent)
                hasher.combine(entry.msg.replyToId)
                let hash = hasher.finalize()
                newHashes[id] = hash
                if existingIds.contains(id), messageContentHash[id] != hash { changedRows.append(row) }
            } else if case .invite(let id) = row, let invite = (messageMap[id]?.msg as? MessageData)?.invite {
                // Pairx: an invitation's card changes with its answer, here or from the other person.
                var hasher = Hasher()
                hasher.combine(invite)
                hasher.combine(messageMap[id]?.msg.isRead)
                let hash = hasher.finalize()
                newHashes[id] = hash
                if existingIds.contains(id), messageContentHash[id] != hash { changedRows.append(row) }
            } else if let id = Self.shownMessageId(of: row), case let message? = messageMap[id]?.msg, row == .story(id: id) || row == .drive(id: id) {
                // A story's or a file's card changes when it is read, and with its words.
                var hasher = Hasher()
                hasher.combine(message.isRead)
                hasher.combine(message.text)
                let hash = hasher.finalize()
                newHashes[id] = hash
                if existingIds.contains(id), messageContentHash[id] != hash { changedRows.append(row) }
            }
        }
        messageContentHash = newHashes

        // Force full reload when selection mode changes (measurements differ)
        let selectionModeChanged = lastMeasuredSelectionMode != isSelectionMode
        lastMeasuredSelectionMode = isSelectionMode

        // If structure hasn't changed and we have data, skip full apply
        if !structureChanged && !selectionModeChanged && hasLoadedInitialData {
            // The history came without the place the chat was left at: it is waited for no longer.
            _ = placeToReturnTo(in: rows, sent: false)
            historySwapped = false
            if !changedRows.isEmpty || resized {
                // A poll or a bubble that grows at the bottom (results, a quiz's explanation, a reaction) stays above
                // the composer.
                let grew = pollResized || resized
                let keepsBottom = grew && holdsBottomNow
                // The rows round a bubble that changed its height glide to their places (ChatListMotion).
                if grew, pendingMotion == nil, !UIAccessibility.isReduceMotionEnabled {
                    pendingMotion = captureMotion(leaving: [], mine: false, arrival: true)
                }
                if !changedRows.isEmpty {
                    var snap = oldSnapshot
                    snap.reconfigureItems(changedRows)
                    dataSource.apply(snap, animatingDifferences: false)
                }
                if grew {
                    collectionView.collectionViewLayout.invalidateLayout()
                    // On the way down the list goes on gliding to the new end; a jump there would be seen.
                    let heading = headsToBottom
                    if keepsBottom { collectionView.layoutIfNeeded(); scrollToBottom(animated: heading || pendingMotion == nil) }
                }
            }
            // Nothing left after all (the rows were already gone): the rows stopped mid-glide still settle.
            playPendingMotion()
            return
        }

        // Detect newly sent own messages for spring animation
        if hasLoadedInitialData && structureChanged {
            // A sticker, a poll or a card is sent as words are; a service line is not (mine too: a pin, a new title).
            func sendable(_ row: ChatRow) -> Int? {
                if case .service = row { return nil }
                return Self.shownMessageId(of: row)
            }
            let newMsgIds = Set(rows.compactMap(sendable)), oldMsgIds = Set(oldItems.compactMap(sendable))
            // Pairx: a queued bubble (negative id) that the server has just confirmed is replaced by the
            // real message in place, so that one does not fly in a second time.
            let confirmed = oldMsgIds.contains { $0 < 0 && !newMsgIds.contains($0) }
            // Only rows below the previous last message are new: an older page loaded above (scrolling up) holds
            // the person's own old messages, which must neither fly in as sent nor pull the list down to the bottom.
            let previousLast = oldItems.last { sendable($0) != nil }
            var newIds = newMsgIds.subtracting(oldMsgIds)
            if let floor = previousLast.flatMap({ rows.firstIndex(of: $0) }) {
                newIds.formIntersection(rows[(floor + 1)...].compactMap(sendable))
            } else if !confirmed {
                // Nothing was shown yet, or the history was replaced: the person's own messages on that page were sent long
                // ago. Taken for new ones, they pulled the list to the bottom, past the unread messages.
                newIds = newIds.filter { $0 < 0 }
            }
            if elsewhere { newIds = newIds.filter { $0 < 0 } }
            pendingSendAnimationIds.formIntersection(newMsgIds)
            let dataRows = Set(rows)
            for id in newIds {
                if confirmed && id > 0 {
                    // Its first tick writes itself, a photo's upload ring closes into a tick (ChatMotion.swift).
                    if messageMap[id]?.msg.senderId == currentUserId, dataRows.contains(.message(id: id)) { ChatMessageCell.confirmed.insert(id) }
                    continue
                }
                if let entry = messageMap[id], entry.msg.senderId == currentUserId {
                    pendingSendAnimationIds.insert(id)
                }
            }
        }

        let sentRows = pendingSendAnimationIds
        // Edited here or by its author elsewhere: its new words cross-fade over the old ones.
        var edited: [Int] = []
        var stamps: [Int: String] = [:]
        for row in rows {
            guard case .message(let id) = row, let stamp = messageMap[id]?.msg.editedAt else { continue }
            stamps[id] = stamp
            if let old = editStamps[id], old != stamp { edited.append(id) }
            else if editStamps[id] == nil, existingIds.contains(id) { edited.append(id) }
        }
        editStamps = stamps
        // Messages deleted elsewhere (their author, an admin, my other device) leave the same way as mine: a change
        // that only takes rows out glides the rest together instead of letting them jump.
        if pendingMotion == nil, hasLoadedInitialData, !selectionModeChanged, !UIAccessibility.isReduceMotionEnabled {
            let gone = Set(oldItems.compactMap(Self.messageId(of:)).filter { $0 > 0 })
                .subtracting(rows.compactMap(Self.messageId(of:)))
            let added = Set(rows).subtracting(oldItems)
            if !gone.isEmpty, !added.contains(where: { Self.messageId(of: $0) != nil }) {
                pendingMotion = captureMotion(leaving: gone, mine: false)
            }
        }

        var snapshot = NSDiffableDataSourceSnapshot<ChatSection, ChatRow>()
        snapshot.appendSections([.main])
        snapshot.appendItems(rows, toSection: .main)
        if !changedRows.isEmpty {
            snapshot.reconfigureItems(changedRows)
        }

        // Signal-style: save distance from bottom before update
        updateLastKnownDistanceFromBottom()
        // Scrolled up, the rows in sight hold their place whatever comes below them (new messages) or above them (an
        // older page): the list keeps the topmost of them where it stands.
        let rowAnchor = hasLoadedInitialData && !isCurrentlyNearBottom ? captureRowAnchor(keeping: Set(rows)) : nil

        placesDivider = placedDivider && firstUnreadMessageId != nil
        if !hasLoadedInitialData && !rows.isEmpty {
            // First load: synchronous reloadData path. If we computed an
            // unread-divider row, land on it (so the user sees what they
            // missed); otherwise default to the newest message at the bottom.
            hasLoadedInitialData = true
            dataSource.applySnapshotUsingReloadData(snapshot)
            // Force the collection view to lay out cells NOW, so
            // `contentSize` is correct when scrollToBottom reads it. Without
            // this the offset clamps to a stale (smaller) contentSize and
            // the list ends up parked above the last message.
            collectionView.layoutIfNeeded()
            // Left scrolled up, the chat opens where the reader stood. A place that is not loaded yet waits.
            if goToReadingPlace(placeToReturnTo(in: rows, sent: false)) {
            } else if scrollToUnreadDivider(animated: false) {
                holdsUnreadDivider = true
            } else {
                scrollToBottom(animated: false)
            }
            revealCollectionView()
        } else if selectionModeChanged {
            // Selection mode changed: force full reload to re-query cell sizes
            // Preserve scroll by anchoring to first visible cell
            let anchor = saveScrollAnchor()
            // Every row is drawn anew for the mode. They go to their new places in one motion (ChatListMotion):
            // up or down where a height changed, sideways where a bubble makes room for its circle.
            let slides = !UIAccessibility.isReduceMotionEnabled
            var bubbleX: [Int: CGFloat] = [:]
            if slides {
                if pendingMotion == nil { pendingMotion = captureMotion(leaving: [], mine: false, arrival: true) }
                for case let cell as ChatMessageCell in collectionView.visibleCells { bubbleX[cell.messageId] = cell.selectionAnchor?.minX }
            }
            dataSource.applySnapshotUsingReloadData(snapshot)
            restoreScrollAnchor(anchor)
            if slides {
                collectionView.layoutIfNeeded()
                for case let cell as ChatMessageCell in collectionView.visibleCells {
                    cell.layoutIfNeeded()
                    let now = cell.selectionAnchor?.minX ?? 0
                    cell.slideForSelection(shift: (bubbleX[cell.messageId] ?? now) - now, entering: isSelectionMode)
                }
                // The cards without a bubble (a sticker, a poll, an app, a story, an invitation) and their marks.
                for cell in collectionView.visibleCells where !(cell is ChatMessageCell) {
                    guard let path = collectionView.indexPath(for: cell) else { continue }
                    // A thread's row has no mark of its own and goes with the message over it.
                    if case .thread(let root)? = dataSource.itemIdentifier(for: path) {
                        if threadRowShifts(root) {
                            let from = ChatMessageCell.selectionOffset
                            ChatListMotion.glide(cell.contentView, from: CGPoint(x: isSelectionMode ? -from : from, y: 0))
                        }
                        continue
                    }
                    guard let id = cardMessageId(path), id > 0 else { continue }
                    let incoming = messageMap[id].map { $0.msg.senderId != currentUserId } ?? false
                    cell.slideCardSelection(entering: isSelectionMode, incoming: incoming, shift: ChatMessageCell.selectionOffset)
                }
            }
        } else {
            // Subsequent updates — restore scroll position after apply
            let wasAtBottom = isCurrentlyNearBottom || historySwapped
            historySwapped = false
            let savedDistance = lastKnownDistanceFromBottom
            let hasNewOutgoing = !pendingSendAnimationIds.isEmpty
            let arrives = goesToNewest && part == nil
            if arrives { goesToNewest = false }
            pendingSendAnimationIds.removeAll()
            // A message that comes while the reader is at the bottom: the old last row is still there and something
            // came after it. The rows rise together to make room and the message rises with them (ChatListMotion),
            // on one curve, instead of the list scrolling at the system's pace under a bubble that moves on its own.
            // The typing bubble always stands last: what came is told by the row before it.
            let previousLast = oldSnapshot.itemIdentifiers.last { $0 != .typing }
            let typed = oldSnapshot.itemIdentifiers.last == .typing, types = rows.last == .typing
            let grewAtEnd = previousLast.map { last in (types && !typed) || (rows.last { $0 != .typing } != last && rows.contains(last)) } ?? false
            // The page with the place the chat was left at has come: the list goes there.
            let returnsTo = placeToReturnTo(in: rows, sent: hasNewOutgoing || arrives)
            let rises = returnsTo == nil && wasAtBottom && (grewAtEnd || typed != types) && pendingMotion == nil && !UIAccessibility.isReduceMotionEnabled
            if rises { pendingMotion = captureMotion(leaving: [], mine: false, arrival: true, typingEnds: typed && !types) }
            dataSource.apply(snapshot, animatingDifferences: false)
            // `dataSource.apply` schedules layout but doesn't run it
            // synchronously. We need an up-to-date `contentSize` for
            // scrollToBottom / restoreDistanceFromBottom — otherwise a tall
            // outgoing message gets `maxOffsetY` computed against the OLD
            // height and the list parks above the new bubble (visible as
            // older content peeking out from under the translucent header).
            collectionView.layoutIfNeeded()
            // Telegram behavior: when the user sends a message (detected
            // via `pendingSendAnimationIds` — set above when an own new
            // message appears in the diff), ALWAYS jump to bottom, even if
            // they were scrolled up. The message they just pressed send on
            // should be visible; otherwise send feels "lost".
            if goToReadingPlace(returnsTo) {
            } else if placedDivider, !openedAtReadingPosition, !hasNewOutgoing, !isUserScrolling, scrollToUnreadDivider(animated: false) {
                // The chat showed its cache first (or a list kept while the app was away): once the server's page has
                // come, it moves to the first unread message, as it would have opened with that page.
                holdsUnreadDivider = true
            } else if wasAtBottom || hasNewOutgoing || arrives {
                // Sent from further up the history, the list scrolls down to the message at the system's pace.
                scrollToBottom(animated: !rises && (hasNewOutgoing || grewAtEnd || arrives))
            } else if structureChanged {
                // Restore scroll position: the row in sight stays put; keeping the distance from the bottom instead
                // carried the list down by every message that came below.
                if rowAnchor.map(restoreRowAnchor) != true { restoreDistanceFromBottom(savedDistance) }
            }
        }

        pendingSendAnimationIds.removeAll()
        playPendingMotion()
        if !sentRows.isEmpty {
            // Not yet: the same render goes on to the composer, and a reply's or a link's banner that leaves with the
            // send lowers it and the list after it. Launched once that is laid out (the host's launchSendFlight, or the
            // next turn of the run loop without one), the bubble flies to where it then stands; launched here it flew
            // to its place over the banner and the real bubble showed below it at the landing.
            pendingFlight = (sentRows, rows)
            DispatchQueue.main.async { [weak self] in self?.launchSendFlight() }
        } else { keepFlightHidden(rows) }
        if !edited.isEmpty, !UIAccessibility.isReduceMotionEnabled {
            for id in edited {
                guard let path = dataSource.indexPath(for: .message(id: id)), let cell = collectionView.cellForItem(at: path) else { continue }
                let fade = CATransition()
                fade.type = .fade
                fade.duration = 0.18
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                cell.contentView.layer.add(fade, forKey: "edited")
            }
        }
        if placesDivider { placesDivider = false; isCurrentlyNearBottom = nearBottomNow }
        reportReadingPosition()

        // Empty chat (no rows) on first apply still needs to be revealed —
        // otherwise the placeholder behind the collection view stays hidden
        // forever and the user sees a blank pane.
        if !hasRevealedCollectionView && rows.isEmpty {
            hasLoadedInitialData = true
            revealCollectionView()
        }
    }

    /// The bubble just sent, waiting for the composer to take its new height (see applySnapshot).
    private var pendingFlight: (ids: Set<Int>, rows: [ChatRow])?
    var hasPendingFlight: Bool { pendingFlight != nil }
    /// Sends the waiting bubble on its way, from where the list stands now.
    func launchSendFlight() {
        guard let pending = pendingFlight else { return }
        pendingFlight = nil
        flySent(pending.ids, in: pending.rows)
    }
    /// The bubble of words just sent grows out of the field. Its shape starts as the field itself and
    /// takes its own size and place (sideways on the quick curve, up on the soft one), the field's background fading
    /// out of it in 0.15 s; the words leave their place in the field and settle where they stand in the bubble,
    /// handing over from the field's own words within 0.1 s; the time and ticks come out last. The list makes room on
    /// the same curve. Built over the list from the bubble's own parts, so the real bubble shows exactly as it lands.
    /// Only a bubble on screen flies; one sent from far up the history is scrolled to instead.
    /// Pairx bots: the spinner on a pressed button of a message on screen, or none.
    func setBotButtonBusy(_ messageId: Int, _ position: (Int, Int)?) {
        guard let path = dataSource.indexPath(for: .message(id: messageId)), let cell = collectionView.cellForItem(at: path) as? ChatMessageCell else { return }
        cell.setBotButtonBusy(position)
    }

    private func flySent(_ ids: Set<Int>, in rows: [ChatRow]) {
        guard let flight = sendFlight else { return }
        sendFlight = nil
        guard CACurrentMediaTime() - flight.at < 1.5, !UIAccessibility.isReduceMotionEnabled, let window = view.window,
              let row = rows.last(where: { if case .message(let id) = $0 { return ids.contains(id) }; return false }),
              case .message(let id) = row, let path = dataSource.indexPath(for: row) else { return }
        collectionView.layoutIfNeeded()
        guard let cell = collectionView.cellForItem(at: path) as? ChatMessageCell, let parts = cell.sendFlightParts() else { return }
        let bubble = cell.contentView.convert(parts.bubble, to: window)
        guard window.bounds.intersects(bubble) else { return }
        // The real bubble waits under the flight; its own rise from behind the composer gives way to it.
        cell.layer.removeAllAnimations(); cell.contentView.layer.removeAllAnimations()
        cell.contentView.alpha = 0
        flightHidden[id] = cell
        flightRunning = true
        flightNumber &+= 1
        let number = flightNumber
        // The words leave the field now: it shows them no more, though the store clears it a moment later.
        actions.onSendFlightStarted?()

        let ghost = UIView(frame: window.bounds)
        ghost.isUserInteractionEnabled = false
        window.addSubview(ghost)
        let duration = Self.sendDuration
        func move(_ layer: CALayer, from start: CGRect, to end: CGRect) {
            // Up on the spring that overshoots, sideways and its size on the one that does not.
            let pairs: [(String, CGFloat, CGFloat, SendSpring)] = [
                ("position.x", start.midX, end.midX, Self.sendSettle), ("bounds.size.width", start.width, end.width, Self.sendSettle),
                ("position.y", start.midY, end.midY, Self.sendRise), ("bounds.size.height", start.height, end.height, Self.sendSettle),
            ]
            for (key, from, to, spring) in pairs where abs(from - to) > 0.25 {
                let a = spring.animation(key)
                a.fromValue = from; a.toValue = to
                a.fillMode = .backwards
                layer.add(a, forKey: key)
            }
        }
        func fade(_ layer: CALayer, from: Float, to: Float, duration: CFTimeInterval) {
            layer.opacity = to
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = from; a.toValue = to
            a.duration = duration
            layer.add(a, forKey: "fade")
        }
        // The shape: the bubble's own picture, its corners and tail kept while it stretches; the tail is there from the
        // field on, as in Messages.
        let outset = UIEdgeInsets(top: -parts.shapeOutset.top, left: -parts.shapeOutset.left,
                                  bottom: -parts.shapeOutset.bottom, right: -parts.shapeOutset.right)
        let shape = UIImageView(image: parts.shape)
        shape.frame = bubble.inset(by: outset)
        ghost.addSubview(shape)
        move(shape.layer, from: flight.fieldFrame.inset(by: outset), to: bubble.inset(by: outset))
        fade(shape.layer, from: 0, to: 1, duration: 0.1)
        // The field's background, leaving: it takes the same way and is gone within 0.15 s.
        if let field = flight.field {
            field.frame = bubble
            field.clipsToBounds = true
            field.layer.cornerRadius = 18
            ghost.addSubview(field)
            move(field.layer, from: flight.fieldFrame, to: bubble)
            let radius = Self.sendSettle.animation("cornerRadius")
            radius.fromValue = flight.fieldRadius; radius.toValue = 18
            field.layer.add(radius, forKey: "radius")
            fade(field.layer, from: 1, to: 0, duration: 0.15)
        }
        // The words: from their place in the field to theirs in the bubble.
        if let text = parts.text {
            let target = text.frame.offsetBy(dx: bubble.minX, dy: bubble.minY)
            let words = UIImageView(image: text.image)
            words.frame = target
            ghost.addSubview(words)
            let shift = CGPoint(x: flight.firstGlyph.x - (bubble.minX + parts.firstGlyph.x), y: flight.firstGlyph.y - (bubble.minY + parts.firstGlyph.y))
            move(words.layer, from: target.offsetBy(dx: shift.x, dy: shift.y), to: target)
            fade(words.layer, from: 0, to: 1, duration: 0.08)
            let field = flight.words
            field.frame = flight.wordsFrame
            ghost.addSubview(field)
            move(field.layer, from: flight.wordsFrame, to: flight.wordsFrame.offsetBy(dx: -shift.x, dy: -shift.y))
            field.frame = flight.wordsFrame.offsetBy(dx: -shift.x, dy: -shift.y)
            fade(field.layer, from: 1, to: 0, duration: 0.1)
        }
        // The message answered: it leaves from the top of the field, where its banner stood, riding with the bubble's
        // top edge, and comes out as the bubble takes its place, instead of appearing at the landing.
        if let reply = parts.reply {
            let target = reply.frame.offsetBy(dx: bubble.minX, dy: bubble.minY)
            let quote = UIImageView(image: reply.image)
            quote.frame = target
            ghost.addSubview(quote)
            move(quote.layer, from: target.offsetBy(dx: flight.fieldFrame.minX - bubble.minX, dy: flight.fieldFrame.minY - bubble.minY), to: target)
            fade(quote.layer, from: 0, to: 1, duration: 0.15)
        }
        // The time and ticks: they ride with the bubble's trailing edge and come out last.
        let grow = bubble.width - flight.fieldFrame.width
        for item in parts.meta {
            let target = item.frame.offsetBy(dx: bubble.minX, dy: bubble.minY)
            let meta = UIImageView(image: item.image)
            meta.frame = target
            ghost.addSubview(meta)
            move(meta.layer, from: target.offsetBy(dx: -grow, dy: flight.fieldFrame.maxY - bubble.maxY), to: target)
            // Out only as the bubble arrives (a key frame rather than a begin time: delayed fades stayed invisible).
            let late = CAKeyframeAnimation(keyPath: "opacity")
            late.values = [0, 0, 1]; late.keyTimes = [0, 0.5, 1]; late.duration = 0.25
            meta.layer.add(late, forKey: "fade")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            guard let self else { ghost.removeFromSuperview(); return }
            // Another message was sent meanwhile: its bubble is still on the way and stays hidden, only this one shows.
            guard self.flightNumber == number else {
                if let landed = self.flightHidden.removeValue(forKey: id), !self.flightHidden.values.contains(where: { $0 === landed }) { landed.contentView.alpha = 1 }
                ghost.removeFromSuperview()
                return
            }
            self.flightRunning = false
            // The real bubble takes the ghost's place in the same frame: nothing moves at the hand-over.
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for cell in self.flightHidden.values { cell.contentView.alpha = 1 }
            self.flightHidden.removeAll()
            ghost.removeFromSuperview()
            CATransaction.commit()
        }
    }

    /// While a flight runs, the newest own bubble stays hidden whatever cell it is drawn in now (the queued one
    /// confirmed comes as a new row).
    private func keepFlightHidden(_ rows: [ChatRow]) {
        guard flightRunning else { return }
        guard let row = rows.last(where: { row in
            guard case .message(let id) = row else { return false }
            return messageMap[id]?.msg.senderId == currentUserId
        }), case .message(let id) = row, let path = dataSource.indexPath(for: row),
              let cell = collectionView.cellForItem(at: path) else { return }
        for (other, hidden) in flightHidden where hidden !== cell { hidden.contentView.alpha = 1; flightHidden[other] = nil }
        cell.layer.removeAllAnimations()
        cell.contentView.alpha = 0
        flightHidden[id] = cell
    }

    /// Fade the collection view in once it's parked at the bottom. A short
    /// duration is enough to mask the layout pass without feeling laggy.
    private func revealCollectionView() {
        guard !hasRevealedCollectionView else { return }
        hasRevealedCollectionView = true
        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.collectionView.alpha = 1
        }
    }

    /// Skip the alpha-0 → reveal fade entirely. Called when the caller has
    /// applied the snapshot synchronously in `viewDidLoad`, before the
    /// view is on screen — at that point a fade would just produce a
    /// visible transition where there should be none. Must be invoked
    /// before `applySnapshot` so the path-A reveal short-circuits.
    func bypassRevealAnimation() {
        hasRevealedCollectionView = true
        collectionView.alpha = 1
    }

    // Anchor-based scroll preservation (for selection mode toggle)
    private struct ScrollAnchor {
        let indexPath: IndexPath
        let offsetFromTop: CGFloat // distance from cell top to visible top
    }

    private func saveScrollAnchor() -> ScrollAnchor? {
        let visibleTop = collectionView.contentOffset.y + collectionView.contentInset.top
        guard let firstVisible = collectionView.indexPathsForVisibleItems.sorted().first,
              let attrs = collectionView.layoutAttributesForItem(at: firstVisible) else {
            return nil
        }
        return ScrollAnchor(indexPath: firstVisible, offsetFromTop: attrs.frame.origin.y - visibleTop)
    }

    private func restoreScrollAnchor(_ anchor: ScrollAnchor?) {
        guard let anchor else { return }
        collectionView.layoutIfNeeded()
        guard let attrs = collectionView.layoutAttributesForItem(at: anchor.indexPath) else { return }
        let targetY = attrs.frame.origin.y - anchor.offsetFromTop - collectionView.contentInset.top
        let maxY = collectionView.contentSize.height + collectionView.contentInset.bottom - collectionView.bounds.height
        let clampedY = max(-collectionView.contentInset.top, min(targetY, maxY))
        collectionView.contentOffset = CGPoint(x: 0, y: clampedY)
    }

    /// Where the reader stood in a chat they left scrolled up: the topmost message in sight and how far below the list's
    /// visible top it stood.
    private struct ReadingPosition {
        let messageId: Int
        let offsetFromTop: CGFloat
    }

    /// The way back to where the chat was left: there instead of to the unread strip or the bottom, once it is loaded.
    private var readingReturn = ReadingReturn()
    /// The reader went elsewhere before the place came: its page is not needed any more (ChatStore.stopReaching).
    var onReadingPlaceForgotten: (() -> Void)?

    /// Set before the chat's first page lands.
    func returnTo(_ place: ReadingReturn.Place?) { readingReturn.begin(place) }
    func forgetReadingPlace() {
        guard readingReturn.waits else { return }
        readingReturn.forget()
        onReadingPlaceForgotten?()
    }
    private func placeToReturnTo(in rows: [ChatRow], sent: Bool) -> ReadingReturn.Place? {
        guard readingReturn.waits else { return nil }
        let place = readingReturn.next(settled: historySettled, sent: sent) { rows.contains(.message(id: $0)) }
        // Not from inside this pass: the store shows its messages anew.
        if sent { DispatchQueue.main.async { [weak self] in self?.onReadingPlaceForgotten?() } }
        return place
    }
    private func goToReadingPlace(_ place: ReadingReturn.Place?) -> Bool {
        guard let place else { return false }
        let anchor = RowAnchor(row: .message(id: place.message), offsetFromTop: CGFloat(place.offset))
        guard restoreRowAnchor(anchor) else { return false }
        readingReturn.arrived()
        openedAtReadingPosition = true; openedAt = anchor
        holdsUnreadDivider = false
        // A keyboard that rose meanwhile kept the bottom in view.
        invalidateBottomAnchor()
        return true
    }

    /// The place to come back to; nil at the bottom (the chat opens there anyway) and before the first page.
    func readingPosition() -> ReadingReturn.Place? {
        readingReturn.left(at: shownPosition().map { .init(message: $0.messageId, offset: Double($0.offsetFromTop)) })
    }
    private func shownPosition() -> ReadingPosition? {
        guard hasLoadedInitialData, !isCurrentlyNearBottom else { return nil }
        let visibleTop = collectionView.contentOffset.y + collectionView.contentInset.top
        let visibleBottom = collectionView.contentOffset.y + collectionView.bounds.height - collectionView.contentInset.bottom
        var best: ReadingPosition?
        for path in collectionView.indexPathsForVisibleItems {
            // A message still going out has no id of its own yet.
            guard case .message(let id) = dataSource.itemIdentifier(for: path), id > 0,
                  let frame = collectionView.layoutAttributesForItem(at: path)?.frame,
                  frame.maxY > visibleTop, frame.minY < visibleBottom else { continue }
            let offset = frame.minY - visibleTop
            if best == nil || offset < best!.offsetFromTop { best = ReadingPosition(messageId: id, offsetFromTop: offset) }
        }
        return best
    }

    /// A row in sight and how far below the list's visible top it stands.
    private struct RowAnchor {
        let row: ChatRow
        let offsetFromTop: CGFloat
    }

    /// The topmost row in sight that stays in the next snapshot (`rows`); the spacer and the loading row are not ones.
    private func captureRowAnchor(keeping rows: Set<ChatRow>) -> RowAnchor? {
        let visibleTop = collectionView.contentOffset.y + collectionView.contentInset.top
        let visibleBottom = collectionView.contentOffset.y + collectionView.bounds.height - collectionView.contentInset.bottom
        var best: (row: ChatRow, y: CGFloat)?
        for path in collectionView.indexPathsForVisibleItems {
            guard let row = dataSource.itemIdentifier(for: path), rows.contains(row),
                  let frame = collectionView.layoutAttributesForItem(at: path)?.frame,
                  frame.maxY > visibleTop, frame.minY < visibleBottom else { continue }
            switch row { case .topSpacer, .loadingIndicator, .typing: continue; default: break }
            if best == nil || frame.minY < best!.y { best = (row, frame.minY) }
        }
        return best.map { RowAnchor(row: $0.row, offsetFromTop: $0.y - visibleTop) }
    }

    /// Puts the anchor's row back where it stood; false when it is no longer in the list.
    private func restoreRowAnchor(_ anchor: RowAnchor) -> Bool {
        guard let path = dataSource.indexPath(for: anchor.row),
              let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return false }
        let targetY = frame.minY - anchor.offsetFromTop - collectionView.contentInset.top
        let maxY = collectionView.contentSize.height + collectionView.contentInset.bottom - collectionView.bounds.height
        let clampedY = max(-collectionView.contentInset.top, min(targetY, max(maxY, -collectionView.contentInset.top)))
        // Unmoved, the offset is left alone so a scroll still coasting goes on undisturbed.
        if abs(clampedY - collectionView.contentOffset.y) > 0.5 { collectionView.contentOffset.y = clampedY }
        return true
    }

    // Signal-style scroll preservation
    private func updateLastKnownDistanceFromBottom() {
        let contentHeight = collectionView.contentSize.height
        let maxOffsetY = contentHeight + collectionView.contentInset.bottom - collectionView.bounds.height
        lastKnownDistanceFromBottom = maxOffsetY - collectionView.contentOffset.y
    }

    private func restoreDistanceFromBottom(_ distance: CGFloat) {
        let contentHeight = collectionView.contentSize.height
        let maxOffsetY = contentHeight + collectionView.contentInset.bottom - collectionView.bounds.height
        let targetY = maxOffsetY - distance
        let clampedY = max(-collectionView.contentInset.top, min(targetY, maxOffsetY))
        collectionView.contentOffset = CGPoint(x: 0, y: clampedY)
    }

    // MARK: - Scrolling

    func scrollToBottom(animated: Bool = true) {
        holdsUnreadDivider = false
        guard dataSource.snapshot().numberOfItems > 0 else { return }
        // Non-inverted: "bottom" = max content offset (newest messages at end)
        let contentHeight = collectionView.contentSize.height
        let boundsHeight = collectionView.bounds.height
        let bottomInset = collectionView.contentInset.bottom
        let maxOffsetY = contentHeight + bottomInset - boundsHeight
        guard maxOffsetY > -collectionView.contentInset.top else { return }
        if animated, isFar(maxOffsetY - collectionView.contentOffset.y) {
            travel { collectionView.setContentOffset(CGPoint(x: 0, y: maxOffsetY), animated: false) }
            return
        }
        let moves = abs(maxOffsetY - collectionView.contentOffset.y) > 0.5
        let animated = animated && !placesPart
        headingToBottom = animated && moves ? (maxOffsetY, CACurrentMediaTime() + 1) : nil
        collectionView.setContentOffset(CGPoint(x: 0, y: maxOffsetY), animated: animated)
    }

    /// Further than a screen and a half: too far to scroll in sight (`ChatListMotion.travel`).
    private func isFar(_ distance: CGFloat) -> Bool {
        !UIAccessibility.isReduceMotionEnabled && view.window != nil && abs(distance) > collectionView.bounds.height * 1.5
    }
    private weak var travelPicture: UIView?

    /// Puts the list at a far destination with `move` and shows only the arrival: the screen as it was slides away,
    /// the destination follows it in from the side it lies on.
    private func travel(_ move: () -> Void) {
        travelPicture?.removeFromSuperview()
        let from = collectionView.contentOffset.y
        let picture = collectionView.snapshotView(afterScreenUpdates: false)
        // A scroll still coasting would carry the list on past the destination.
        collectionView.setContentOffset(collectionView.contentOffset, animated: false)
        UIView.performWithoutAnimation {
            move()
            collectionView.layoutIfNeeded()
        }
        let moved = collectionView.contentOffset.y - from
        guard let picture, abs(moved) > 1 else { pendingHighlight?(); return }
        picture.frame = collectionView.frame
        picture.isUserInteractionEnabled = false
        view.insertSubview(picture, aboveSubview: collectionView)
        travelPicture = picture
        let distance = collectionView.bounds.height * (moved > 0 ? 1 : -1)
        ChatListMotion.travel(collectionView, leaving: picture, distance: distance) { [weak self] in self?.pendingHighlight?() }
    }

    func scrollToMessage(id: Int, animated: Bool = true, highlight: Bool = true) {
        readingReturn.forget()
        holdsUnreadDivider = false
        let snapshot = dataSource.snapshot()
        // An item of an album is in its album's bubble.
        let id = albumHosts[id] ?? id
        let itemIndex = snapshot.itemIdentifiers.firstIndex(where: { Self.shownMessageId(of: $0) == id })
        guard let itemIndex else {
            Log.chat.error("scrollToMessage(\(id)): not found in snapshot (\(snapshot.itemIdentifiers.count) items)")
            return
        }
        let path = IndexPath(item: itemIndex, section: 0)
        // Already whole in view between the bars: nothing has to move, it is only pointed at, and at once.
        let inView = collectionView.bounds.inset(by: collectionView.adjustedContentInset)
        if animated, let frame = collectionView.layoutAttributesForItem(at: path)?.frame, inView.contains(frame) {
            if highlight { highlightMessage(id: id, afterScroll: false) }
            return
        }
        // Among rows just changed for another part's there is no way to scroll in sight: a near place is taken at once.
        if animated, placesPart, let frame = collectionView.layoutAttributesForItem(at: path)?.frame, !isFar(frame.midY - inView.midY) {
            collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false)
            if highlight { highlightMessage(id: id, afterScroll: false) }
            return
        }
        // The highlight is asked for first: a far jump ends by firing it.
        if highlight { highlightMessage(id: id, afterScroll: animated) }
        if animated, let frame = collectionView.layoutAttributesForItem(at: path)?.frame, isFar(frame.midY - inView.midY) {
            travel { collectionView.scrollToItem(at: path, at: .centeredVertically, animated: false) }
            return
        }
        collectionView.scrollToItem(at: path, at: .centeredVertically, animated: animated)
    }

    /// Jump to the persistent "Unread messages" banner, if one has been
    /// computed for this chat-open session. Returns true if the divider
    /// existed and was scrolled to; false otherwise (caller typically
    /// falls back to `scrollToBottom`).
    @discardableResult
    /// The unread strip's room above and below: `ChatUnreadDividerCell.gap` of clear space on each side, less what the
    /// rows around it already keep (a bubble's 1 pt under it or 4 under its reactions, a service line's 6, a message's
    /// own 12 or 2 above its bubble).
    func unreadDividerSpacing(in rows: [ChatRow]) -> (top: CGFloat, height: CGFloat) {
        guard let index = rows.firstIndex(where: { if case .unreadDivider = $0 { return true }; return false }) else {
            return (0, ChatUnreadDividerCell.stripHeight)
        }
        func below(_ row: ChatRow) -> CGFloat {
            switch row {
            case .message(let id):
                guard let m = measurementCache[id] else { return 0 }
                return max(0, m.cellHeight - max(m.bubbleFrame.maxY, m.reactionsFrame?.maxY ?? 0))
            case .service: return 6
            default: return 0
            }
        }
        func above(_ row: ChatRow) -> CGFloat {
            switch row {
            case .message(let id): return measurementCache[id].map { max(0, $0.bubbleFrame.minY) } ?? 0
            case .service: return 6
            default: return 0
            }
        }
        let previous = index > 0 ? below(rows[index - 1]) : 0
        let next = index + 1 < rows.count ? above(rows[index + 1]) : 0
        let top = max(0, ChatUnreadDividerCell.gap - previous), bottom = max(0, ChatUnreadDividerCell.gap - next)
        return (top, ChatUnreadDividerCell.height(top: top, bottom: bottom))
    }

    func scrollToUnreadDivider(animated: Bool = false) -> Bool {
        guard firstUnreadMessageId != nil else { return false }
        let snapshot = dataSource.snapshot()
        guard let itemIndex = snapshot.itemIdentifiers.firstIndex(where: {
            if case .unreadDivider = $0 { return true }
            return false
        }) else { return false }
        collectionView.scrollToItem(
            at: IndexPath(item: itemIndex, section: 0),
            at: .top,
            animated: animated
        )
        return true
    }

    /// True iff the current snapshot contains the unread-divider row.
    /// The host VC consults this at first-load time to decide between
    /// "scroll to unread" and "scroll to bottom".
    var hasUnreadDivider: Bool {
        firstUnreadMessageId != nil
    }

    /// Someone else's message after `mark` is loaded, and the oldest loaded one (queued bubbles have ids below zero).
    private func hasIncoming(after mark: Int) -> Bool {
        chatItems.contains { if case .message(let msg, _) = $0 { return msg.id > mark && msg.senderId != currentUserId }; return false }
    }
    private var firstServerId: Int? {
        chatItems.lazy.compactMap { item -> Int? in if case .message(let msg, _) = item, msg.id > 0 { return msg.id }; return nil }.first
    }
    /// Locate the first-unread-incoming message ID by walking the list
    /// newest→oldest and counting `unreadCount` incoming messages.
    ///
    /// Why the reverse walk: the server's `Message.is_read` field always
    /// returns `false`, so we can't use it as a per-message boundary. The
    /// authoritative source is `conversation.unread_count`, which counts
    /// incoming messages past the user's `last_read_message_id` watermark
    /// on the server. Those are always the most-recent N incoming
    /// messages — the divider goes above the oldest of those N.
    ///
    /// Returns `nil` when there are no unreads (clean chat → no divider).
    private static func findFirstUnreadIncoming(
        chatItems: [ChatItem],
        currentUserId: Int?,
        unreadCount: Int,
        after readId: Int? = nil
    ) -> Int? {
        guard unreadCount > 0 else { return nil }
        // By the read mark: counting incoming messages from the bottom went wrong when the history
        // held messages the count does not (service lines) or did not hold all of the unread ones.
        if let readId {
            for case .message(let msg, _) in chatItems where msg.id > readId && msg.senderId != currentUserId { return msg.id }
        }

        var remaining = unreadCount
        var oldestUnreadId: Int?
        for item in chatItems.reversed() {
            switch item {
            case .message(let msg, _):
                guard msg.senderId != currentUserId else { continue }
                oldestUnreadId = msg.id
                remaining -= 1
                if remaining <= 0 { return oldestUnreadId }
            case .dateSeparator:
                continue
            }
        }
        // Fewer loaded incomings than unread count (edge case: user has
        // never scrolled to load history). Fall back to whatever we got.
        return oldestUnreadId
    }

    /// The message reached lights up for a moment. Pairx: in its bubble's own shape, or with a quote only
    /// the quoted words (ChatMessageCell.flashHighlight).
    func highlightMessage(id: Int, afterScroll: Bool = true) {
        highlightedMessageId = id
        var quote: (offset: Int, text: String)?
        if let pending = pendingQuote, pending.id == id, Date().timeIntervalSince(pending.at) < 30 { quote = (pending.offset, pending.text) }
        pendingQuote = nil

        // The message lights up the moment the list comes to rest on it (`scrollViewDidEndScrollingAnimation`),
        // not a fixed time after the scroll began: a long way no longer lights it mid-flight, a short one does not
        // keep the reader waiting. A scroll that had nowhere to go ends without a word, so a timer stands behind it.
        highlightGeneration &+= 1
        let generation = highlightGeneration
        let flash = { [weak self] in
            guard let self, self.highlightGeneration == generation, self.pendingHighlight != nil else { return }
            self.pendingHighlight = nil
            let snapshot = self.dataSource.snapshot()
            guard let itemIndex = snapshot.itemIdentifiers.firstIndex(where: { Self.shownMessageId(of: $0) == id }) else { return }
            let indexPath = IndexPath(item: itemIndex, section: 0)
            guard let cell = self.collectionView.cellForItem(at: indexPath) else { return }
            if let message = cell as? ChatMessageCell {
                message.flashHighlight(quote: quote)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { self.highlightedMessageId = nil }
                return
            }

            // Add overlay with fade-in. Jump-to-reply highlight
            // uses a warm yellow wash (`theme.chat.message.highlighted`);
            // roughly matches #FFD54F at 22% opacity on a dark background.
            // Jumped to again while still lit: one light, not one over another.
            cell.contentView.viewWithTag(9999)?.removeFromSuperview()
            let overlay = UIView()
            overlay.tag = 9999
            overlay.backgroundColor = UIColor(red: 0xFF/255, green: 0xD5/255, blue: 0x4F/255, alpha: 0.22)
            // Over the sticker or the card itself, as a bubble lights up in its own shape; a service line as a whole row.
            if let card = Self.contextMenuPressView(of: cell) {
                cell.layoutIfNeeded()
                overlay.frame = card.convert(card.bounds, to: cell.contentView)
                overlay.layer.cornerRadius = 18
                overlay.layer.cornerCurve = .continuous
            } else {
                overlay.frame = cell.contentView.bounds
                overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            }
            overlay.isUserInteractionEnabled = false
            overlay.alpha = 0
            cell.contentView.addSubview(overlay)

            UIView.animate(withDuration: 0.2) {
                overlay.alpha = 1
            }

            // Auto-dismiss after 2 seconds with 0.3s fade-out
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                self.highlightedMessageId = nil
                UIView.animate(withDuration: 0.3, animations: {
                    overlay.alpha = 0
                }, completion: { _ in
                    overlay.removeFromSuperview()
                })
            }
        }
        pendingHighlight = flash
        if afterScroll {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { flash() }
        } else {
            collectionView.layoutIfNeeded()
            flash()
        }
    }
    /// The highlight waiting for the list to come to rest, and which request it belongs to.
    private var pendingHighlight: (() -> Void)?
    private var highlightGeneration: UInt = 0

    /// The message menu's actions as VoiceOver's rotor actions.
    private func spokenActions(_ msg: any ChatMessageProtocol, isMine: Bool) -> [UIAccessibilityCustomAction] {
        guard msg.id > 0 else { return [] }
        // Pairx bots: the buttons under a bot's message come first; the bubble is one element, so they are its actions.
        let buttons = ((msg as? MessageData)?.botButtons ?? []).enumerated().flatMap { row, items in
            items.enumerated().map { column, item in
                UIAccessibilityCustomAction(name: item.text) { [weak self] _ in self?.actions.onBotButton?(msg.id, row, column); return true }
            }
        }
        return buttons + (actions.contextActionsBuilder?(msg, isMine) ?? []).map { action in
            UIAccessibilityCustomAction(name: action.title) { _ in action.handler(); return true }
        }
    }
    /// The quick reaction a double tap puts.
    private func spokenReaction(_ id: Int) -> UIAccessibilityCustomAction {
        UIAccessibilityCustomAction(name: Strings.Bubble.reactionAction(doubleTapEmoji)) { [weak self] _ in
            guard let self else { return false }
            self.actions.onReactionTap?(id, self.doubleTapEmoji)
            return true
        }
    }
    /// A sticker or a card for VoiceOver, as a bubble is: who, what and when on its first element, and the menu's actions,
    /// which a hold alone reached. A card's own buttons stay elements of their own.
    private func describeCard(_ cell: UICollectionViewCell, _ message: MessageData, isMine: Bool, card: String, reacts: Bool = false) {
        let first: NSObject? = cell.isAccessibilityElement ? cell : cell.accessibilityElements?.first as? NSObject
        guard let first else { return }
        first.accessibilityLabel = spokenText(message, isMine: isMine, reply: resolveReply(for: message), card: card)
        first.accessibilityCustomActions = spokenActions(message, isMine: isMine) + (reacts && reactable && message.id > 0 ? [spokenReaction(message.id)] : [])
    }

    /// A message as VoiceOver says it: «Анна, ответ Борису, Фото, Привет, 12:30, изменено, прочитано, реакции: ❤️ 2».
    /// `card`: what a message without a bubble is (a sticker, a poll's question, an app), in place of its words.
    private func spokenText(_ msg: any ChatMessageProtocol, isMine: Bool, reply: ChatReplyInfo?, card: String? = nil) -> String {
        var parts: [String] = []
        if isMine { parts.append(Strings.Chat.you) } else if isGroup, let name = msg.chatSenderName, !name.isEmpty { parts.append(name) }
        if let from = msg.forwardSenderName, !from.isEmpty { parts.append(Strings.Bubble.forwardedFromLower(from)) }
        if let reply { parts.append(Strings.Bubble.replyToLower(reply.sender)) }
        // An album says how many it holds (`send_album`).
        if let card { parts.append(card) }
        else if msg.albumTiles.count > 1 { parts.append(Strings.Bubble.albumCount(msg.albumTiles.count)) }
        else { switch msg.attachmentType {
        case .image: parts.append(Strings.Chat.previewPhoto)
        case .gif: parts.append("GIF")
        case .video: parts.append(Strings.Chat.previewVideo)
        case .voice: parts.append(msg.duration.map { Strings.Bubble.voiceLength(Int($0.rounded())) } ?? Strings.Chat.previewVoice)
        case .videoCircle: parts.append(msg.duration.map { Strings.Bubble.videoMessageLength(Int($0.rounded())) } ?? Strings.Composer.videoMessage)
        case .file: parts.append(Strings.Chat.previewFile + (msg.fileName.map { " \($0)" } ?? ""))
        case .call, nil: break
        } }
        // The dot after a voice or round video message's length: nobody has played it yet.
        if msg.listenedState == false { parts.append(Strings.Bubble.notListened) }
        // Only a voice message has a transcript: one an earlier build kept for a round video is neither shown nor read.
        if msg.attachmentType == .voice, let shown = TranscriptionService.shared.shown(msg.id), !shown.running { parts.append(shown.text.isEmpty ? ChatTranscriptView.nothing : shown.text) }
        // A spoiler is not read out: its words are «скрытый текст», as the bubble hides them.
        let text = msg.text.isEmpty ? TextEntity.hidingSpoilers(msg.forwardText ?? "", msg.forwardEntities.compactMap(\.run)) : TextEntity.hidingSpoilers(msg.text, msg.entities.compactMap(\.run))
        if !text.isEmpty, card == nil { parts.append(text.replacingOccurrences(of: "•+", with: Strings.Bubble.hiddenText, options: .regularExpression)) }
        if let time = Date(isoString: msg.createdAt)?.timeOnly { parts.append(time) }
        if msg.editedAt != nil { parts.append(Strings.Bubble.edited) }
        if (msg as? MessageData)?.delayed == true { parts.append(Strings.Chat.sealedDelayed) }
        if msg.isUnsent { parts.append(Strings.Bubble.notSent) }
        else if isMine && msg.id > 0 && !msg.hidesTicks { parts.append(msg.isRead ? Strings.Bubble.read : Strings.Bubble.delivered) }
        if !msg.reactions.isEmpty {
            parts.append(Strings.Bubble.reactionsPrefix + msg.reactions.map { "\($0.emoji) \($0.count)" }.joined(separator: ", "))
        }
        return parts.joined(separator: ", ")
    }

    // MARK: - Swipe-to-Reply

    // A reused cell keeps its recognizers and only learns its new message: creating four of them on every
    // configuration cost a scroll frame and left subview taps waiting for long presses that were gone.
    private func addSwipeGestureIfNeeded(to cell: UICollectionViewCell, messageId: Int) {
        if let existing = cell.gestureRecognizers?.first(where: { $0 is SwipeToReplyGesture }) as? SwipeToReplyGesture {
            existing.messageId = messageId; return
        }
        let pan = SwipeToReplyGesture(target: self, action: #selector(handleSwipeToReply(_:)))
        pan.messageId = messageId
        pan.delegate = self
        cell.addGestureRecognizer(pan)
    }

    private func addDoubleTapIfNeeded(to cell: UICollectionViewCell, messageId: Int) {
        if let existing = cell.gestureRecognizers?.first(where: { $0 is DoubleTapGesture }) as? DoubleTapGesture {
            existing.messageId = messageId; return
        }
        let doubleTap = DoubleTapGesture(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.messageId = messageId
        doubleTap.numberOfTapsRequired = 2
        doubleTap.cancelsTouchesInView = false
        doubleTap.delaysTouchesBegan = false
        doubleTap.delaysTouchesEnded = false
        doubleTap.delegate = self
        cell.addGestureRecognizer(doubleTap)

        // Single-tap gestures on interactive subviews no longer need to wait
        // for double-tap to fail — the double-tap recognizer itself declines
        // to begin via `gestureRecognizerShouldBegin` when the first touch
        // lands on an interactive subview (imageView, link preview, file,
        // voice button, reaction button, link inside textLabel). This keeps
        // single taps on those subviews snappy.
    }

    @objc private func handleDoubleTap(_ gesture: DoubleTapGesture) {
        guard reactable || messageMap[gesture.messageId]?.msg.reactions.contains(where: { $0.me && $0.emoji == doubleTapEmoji }) == true else { return }
        actions.onDoubleTap?(gesture.messageId)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func addLongPressIfNeeded(to cell: UICollectionViewCell, messageId: Int) {
        let lp: ContextMenuLongPress
        if let existing = cell.gestureRecognizers?.first(where: { $0 is ContextMenuLongPress }) as? ContextMenuLongPress {
            lp = existing
        } else {
            lp = ContextMenuLongPress(target: self, action: #selector(handleContextMenuLongPress(_:)))
            lp.minimumPressDuration = 0.2
            lp.delegate = self
            lp.onRest = { [weak self] id in self?.expectContextMenu(for: id) }
            cell.addGestureRecognizer(lp)
        }
        lp.messageId = messageId

        // Ensure long-press can fire even when touching interactive subviews
        // (imageView, videoCircle) that have their own tap gestures.
        func allowLongPressFromSubviews(in view: UIView) {
            for gesture in view.gestureRecognizers ?? [] where gesture is UITapGestureRecognizer {
                gesture.require(toFail: lp)
            }
            for sub in view.subviews { allowLongPressFromSubviews(in: sub) }
        }
        allowLongPressFromSubviews(in: cell)
    }

    /// Hit-tests `point` against `cell`'s subviews; returns true if the topmost
    /// hit view (or any ancestor up to the cell) carries its own tap gesture or
    /// is a `UIControl` — in which case the cell-level double-tap / long-press
    /// recognizers should defer (subview owns the interaction).
    fileprivate static func pointIsOnInteractiveSubview(cell: UIView, point: CGPoint) -> Bool {
        guard let hit = cell.hitTest(point, with: nil), hit !== cell else { return false }
        var node: UIView? = hit
        while let v = node, v !== cell {
            if v is UIControl { return true }
            if let recognizers = v.gestureRecognizers, recognizers.contains(where: { rec in
                rec is UITapGestureRecognizer
                    && !(rec is DoubleTapGesture)
                    && !(rec is SelectionTapGesture)
            }) {
                return true
            }
            node = v.superview
        }
        return false
    }

    // MARK: - Selection Tap

    private func addSelectionTapIfNeeded(to cell: UICollectionViewCell, messageId: Int) {
        if let existing = cell.gestureRecognizers?.first(where: { $0 is SelectionTapGesture }) as? SelectionTapGesture {
            existing.messageId = messageId; return
        }
        let tap = SelectionTapGesture(target: self, action: #selector(handleSelectionTap(_:)))
        tap.messageId = messageId
        tap.cancelsTouchesInView = true
        tap.delegate = self
        cell.addGestureRecognizer(tap)
    }

    @objc private func handleSelectionTap(_ gesture: SelectionTapGesture) {
        // Pairx: outside selection mode this tap begins only on a queued bubble.
        if !isSelectionMode, gesture.messageId < 0 { actions.onQueuedTap?(gesture.messageId, false, gesture.view); return }
        guard isSelectionMode, gesture.messageId > 0 else { return }
        if selectedMessageIds.remove(gesture.messageId) == nil { selectedMessageIds.insert(gesture.messageId) }
        UISelectionFeedbackGenerator().selectionChanged()
        updateSelectionState(animated: true)
        actions.onSelectionChange?(selectedMessageIds)
    }

    /// Pairx: begins or ends selection mode; the bubbles move aside for their marks.
    func setSelectionMode(_ active: Bool, selecting ids: Set<Int> = []) {
        guard active != isSelectionMode || ids != selectedMessageIds else { return }
        selectedMessageIds = active ? ids : []
        if active != isSelectionMode {
            isSelectionMode = active
            if isViewLoaded, hasLoadedInitialData { applySnapshot(animated: false) }
        }
        updateSelectionState(animated: true)
    }

    /// Update all visible cells with current selection state (animated)
    func updateSelectionState(animated: Bool) {
        for cell in collectionView.visibleCells {
            if let msgCell = cell as? ChatMessageCell {
                let msgId = msgCell.messageId
                msgCell.setSelectionMode(
                    active: isSelectionMode,
                    selected: selectedMessageIds.contains(msgId),
                    animated: animated
                )
            } else if let indexPath = collectionView.indexPath(for: cell), let id = cardMessageId(indexPath) {
                applyCardSelection(cell, messageId: id)
            }
        }
    }

    /// Pairx: the message of a card row (a poll, an app, a story).
    private func cardMessageId(_ indexPath: IndexPath) -> Int? {
        switch dataSource.itemIdentifier(for: indexPath) {
        case .poll(let id)?, .app(let id)?, .story(let id)?, .invite(let id)?, .drive(let id)?, .sticker(let id)?: return id
        default: return nil
        }
    }
    /// The row under someone else's message (its thread, a post's comments and views) makes room with it; the line between
    /// a post and its comments stays in the middle.
    private func threadRowShifts(_ root: Int) -> Bool {
        guard root != commentsRoot || threadInfos[root] == nil, let message = messageMap[root]?.msg else { return false }
        return message.senderId != currentUserId
    }
    private func applyCardSelection(_ cell: UICollectionViewCell, messageId: Int) {
        let incoming = messageMap[messageId].map { $0.msg.senderId != currentUserId } ?? false
        cell.applySelection(active: isSelectionMode && messageId > 0, selected: selectedMessageIds.contains(messageId), incoming: incoming, shift: ChatMessageCell.selectionOffset)
    }

    // MARK: - Selection by two fingers (Pairx)

    /// The selection when the fingers came down, the message they began on and whether they select or unselect: what lies between the first message and the fingers takes that state, the rest keeps its own.
    private var selectionPan: (before: Set<Int>, start: Int, selecting: Bool)?
    private var selectionScroll: CADisplayLink?
    private var selectionScrollSpeed: CGFloat = 0
    private var selectionPanLocation: CGPoint = .zero

    /// The messages in the order they stand, with the place of each row.
    private func selectableRows() -> [(row: Int, id: Int)] {
        dataSource.snapshot().itemIdentifiers.enumerated().compactMap { index, row in
            switch row {
            case .message(let id), .poll(let id), .app(let id), .story(let id), .invite(let id), .drive(let id), .sticker(let id): return id > 0 ? (index, id) : nil
            default: return nil
            }
        }
    }
    private func selectableMessage(at point: CGPoint) -> Int? {
        guard let indexPath = collectionView.indexPathForItem(at: point) else { return nil }
        switch dataSource.itemIdentifier(for: indexPath) {
        case .message(let id)?, .poll(let id)?, .app(let id)?, .story(let id)?, .invite(let id)?, .drive(let id)?, .sticker(let id)?: return id > 0 ? id : nil
        default: return nil
        }
    }

    @objc private func handleSelectionPan(_ gesture: ChatSelectionPanGesture) {
        let point = gesture.location(in: collectionView)
        switch gesture.state {
        case .began:
            guard let id = selectableMessage(at: point) else { gesture.state = .cancelled; return }
            if !isSelectionMode { setSelectionMode(true) }
            selectionPan = (selectedMessageIds, id, !selectedMessageIds.contains(id))
            selectionPanLocation = point
            extendSelectionPan(to: point)
        case .changed:
            selectionPanLocation = point
            extendSelectionPan(to: point)
            autoscrollSelection(near: gesture.location(in: view))
        default:
            selectionPan = nil
            selectionScroll?.invalidate(); selectionScroll = nil
        }
    }

    private func extendSelectionPan(to point: CGPoint) {
        guard let pan = selectionPan, let current = selectableMessage(at: point) else { return }
        let rows = selectableRows()
        guard let from = rows.firstIndex(where: { $0.id == pan.start }), let to = rows.firstIndex(where: { $0.id == current }) else { return }
        let range = Set(rows[min(from, to)...max(from, to)].map(\.id))
        var next = pan.before
        if pan.selecting { next.formUnion(range) } else { next.subtract(range) }
        guard next != selectedMessageIds else { return }
        selectedMessageIds = next
        UISelectionFeedbackGenerator().selectionChanged()
        updateSelectionState(animated: true)
        actions.onSelectionChange?(selectedMessageIds)
    }

    /// Near the top or the bottom the chat scrolls by itself, faster the closer the fingers are to the edge.
    private func autoscrollSelection(near point: CGPoint) {
        let band: CGFloat = 60
        let top = view.safeAreaInsets.top + additionalTopInset, bottom = view.bounds.height - additionalBottomInset
        if point.y < top + band { selectionScrollSpeed = -(top + band - point.y) / band * 12 }
        else if point.y > bottom - band { selectionScrollSpeed = (point.y - (bottom - band)) / band * 12 }
        else { selectionScrollSpeed = 0 }
        if selectionScrollSpeed == 0 { selectionScroll?.invalidate(); selectionScroll = nil; return }
        if selectionScroll == nil {
            let link = CADisplayLink(target: self, selector: #selector(selectionScrollTick))
            link.add(to: .main, forMode: .common)
            selectionScroll = link
        }
    }
    @objc private func selectionScrollTick() {
        let minY = -collectionView.adjustedContentInset.top
        let maxY = max(minY, collectionView.contentSize.height + collectionView.adjustedContentInset.bottom - collectionView.bounds.height)
        let y = min(maxY, max(minY, collectionView.contentOffset.y + selectionScrollSpeed))
        guard y != collectionView.contentOffset.y else { return }
        let moved = y - collectionView.contentOffset.y
        collectionView.contentOffset.y = y
        selectionPanLocation.y += moved
        extendSelectionPan(to: selectionPanLocation)
    }

    /// Returns how far the row moves for a given finger distance.
    /// Up to `limit` the row follows the finger exactly. Past it the row moves at 0.4 of the
    /// finger's speed, slowing smoothly, and never gets more than 100 pt beyond `limit`.
    private static func resisted(_ distance: CGFloat, past limit: CGFloat) -> CGFloat {
        guard distance > limit else { return distance }
        let maximumExtra: CGFloat = 100
        let initialSpeed: CGFloat = 0.4
        let slowedExtra = (distance - limit) * initialSpeed
        return limit + maximumExtra * slowedExtra / (maximumExtra + slowedExtra)
    }

    @objc private func handleSwipeToReply(_ gesture: SwipeToReplyGesture) {
        guard let cell = gesture.view as? UICollectionViewCell else { return }
        let dx = gesture.translation(in: collectionView).x
        switch gesture.state {
        case .changed:
            // Only accept leftward swipes; snap back instantly if dragged right.
            if dx >= 0 {
                cell.transform = .identity
                activeSwipeIcon?.alpha = 0
                return
            }
            // Rubber-band: linear to threshold, asymptotic beyond, hard cap ±180 pt.
            let abs = Swift.min(-dx, 180)
            let banded = Self.resisted(abs, past: replyThreshold)
            cell.transform = CGAffineTransform(translationX: -banded, y: 0)

            // Lazily create the indicator the first time a .changed event fires.
            let icon: ChatReplyIconView
            if let existing = activeSwipeIcon {
                icon = existing
            } else {
                let new = ChatReplyIconView(frame: CGRect(origin: .zero, size: CGSize(width: 32, height: 32)))
                // White was invisible on the light chat background (#f5f6f8): the arrow takes the theme's ink.
                new.tintColor_ = theme == .dark ? UIColor.white.withAlphaComponent(0.85) : UIColor.black.withAlphaComponent(0.45)
                collectionView.addSubview(new)
                activeSwipeIcon = new
                icon = new
            }
            // Anchor the icon to a FIXED position (right edge of the collection
            // view, vertically centered on the cell's pre-transform frame).
            // Telegram achieves this by translating `bounds.origin.x` on a
            // bubble node that has an icon sibling — the icon doesn't share
            // the bubble's bounds so it stays put. In UIKit we translate the
            // cell via `transform`, so `cell.frame.maxX` moves with the cell
            // and can't be used as an anchor. Use the collection-view layout
            // attributes, which report the cell's resting rect.
            let originalCellFrame: CGRect
            if let indexPath = collectionView.indexPath(for: cell),
               let attrs = collectionView.layoutAttributesForItem(at: indexPath) {
                originalCellFrame = attrs.frame
            } else {
                // Unlikely fallback: derive from the transformed frame by
                // inverting the current translation.
                originalCellFrame = cell.frame.offsetBy(
                    dx: -cell.transform.tx,
                    dy: -cell.transform.ty
                )
            }
            let iconCenterY = originalCellFrame.midY
            let iconCenterX = collectionView.bounds.maxX - 24
            icon.center = CGPoint(x: iconCenterX, y: iconCenterY)

            let progress = Swift.min(1, abs / replyThreshold)
            icon.progress = progress
            icon.alpha = Swift.min(1, progress * 1.3)

            if progress >= 1 && !gesture.hasTriggered {
                gesture.hasTriggered = true
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                icon.playSuccess()
            }
        case .ended, .cancelled:
            let triggered = gesture.hasTriggered
            let icon = activeSwipeIcon
            activeSwipeIcon = nil
            // IMPORTANT: if `playSuccess()` fired a scale bounce a few ms ago
            // (fast swipe past threshold, then immediate release), its
            // `CAKeyframeAnimation` on keyPath `transform.scale` is still on
            // the layer. Our spring-back below animates keyPath `transform` —
            // CoreAnimation treats those as DIFFERENT keys and applies both
            // simultaneously, so the pulse's peak composes on top of
            // the spring's current scale and produces a visible flash-zoom.
            // Explicitly cancel the bounce so only spring-back drives scale.
            icon?.layer.removeAnimation(forKey: "success-bounce")
            // The bubble goes home from the finger's own speed and settles without swinging past its place: a fixed
            // push, whatever the hand was doing, made a slow release lurch and a bubble let go overshoot its column.
            let away = -cell.transform.tx
            let speed = away > 1 ? max(-6, min(6, gesture.velocity(in: collectionView).x / away)) : 0
            let home = UIViewPropertyAnimator(duration: 0.35, timingParameters: UISpringTimingParameters(
                dampingRatio: 1, initialVelocity: CGVector(dx: speed, dy: 0)))
            home.addAnimations {
                cell.transform = .identity
                icon?.alpha = 0
                icon?.transform = CGAffineTransform(scaleX: 0.2, y: 0.2)
            }
            home.addCompletion { _ in icon?.removeFromSuperview() }
            home.startAnimation()
            // Only a finger lifted answers: a swipe the system took away (a call, the row reused) does not.
            if triggered, gesture.state == .ended, let entry = messageMap[gesture.messageId] {
                actions.onReply?(entry.msg)
            }
            gesture.hasTriggered = false
        default: break
        }
    }

    // MARK: - Helpers

    /// Pairx: by the reply's own id, so that two replies to one message may quote different parts of it.
    private func resolveReply(for msg: any ChatMessageProtocol) -> ChatReplyInfo? {
        guard msg.replyToId != nil else { return nil }
        return replyLookup[msg.id] ?? ChatReplyInfo(sender: "...", text: L10n.chat.deletedMessage)
    }

    /// Called when a link preview finishes loading — re-measure and reload the cell
    private func reloadCellForLinkPreview(messageId: Int) {
        guard let entry = messageMap[messageId] else { return }
        let msg = entry.msg
        let isMine = msg.senderId == currentUserId
        let replyInfo = resolveReply(for: msg)
        let maxWidth = collectionView.bounds.width

        let newMeasurement = ChatMessageCell.measure(
            message: msg, isMine: isMine, grouping: entry.grouping,
            isGroup: isGroup, replyInfo: replyInfo, cellWidth: maxWidth,
            isSelectionActive: isSelectionMode
        )

        applyGrowth(messageId: messageId, to: newMeasurement)
    }

    /// A bubble that changed height by itself (a link card, a picture's size, a transcript came): it is drawn again
    /// in place, not made anew (that flickered), and the rows above make room on the list's one curve while its new
    /// part is uncovered (ChatListMotion). A bubble still below the screen moves nothing in sight: the list kept
    /// shifting by its growth before, and what the reader was looking at jumped.
    private func applyGrowth(messageId: Int, to measurement: ChatCellMeasurement) {
        let heightDelta = measurement.cellHeight - (measurementCache[messageId]?.cellHeight ?? measurement.cellHeight)
        measurementCache[messageId] = measurement
        var snapshot = dataSource.snapshot()
        let row = ChatRow.message(id: messageId)
        guard let index = snapshot.indexOfItem(row) else { return }
        snapshot.reconfigureItems([row])
        let visibleBottom = collectionView.contentOffset.y + collectionView.bounds.height - collectionView.contentInset.bottom
        let below = collectionView.layoutAttributesForItem(at: IndexPath(item: index, section: 0)).map { $0.frame.minY >= visibleBottom } ?? true
        let shifts = abs(heightDelta) >= 1 && !below
        if shifts, pendingMotion == nil, !UIAccessibility.isReduceMotionEnabled {
            pendingMotion = captureMotion(leaving: [], mine: false, arrival: true)
        }
        let savedOffset = collectionView.contentOffset
        UIView.performWithoutAnimation {
            dataSource.apply(snapshot, animatingDifferences: false)
            if abs(heightDelta) >= 1 {
                collectionView.collectionViewLayout.invalidateLayout()
                collectionView.layoutIfNeeded()
            }
            if shifts { collectionView.contentOffset = CGPoint(x: savedOffset.x, y: savedOffset.y + heightDelta) }
        }
        playPendingMotion()
    }

    @objc private func attachmentChanged(_ note: Notification) {
        // A key names one attachment; none means the cache was cleared, and every file bubble is told again.
        let key = note.object as? String
        let store = AttachmentStore.shared
        for case let cell as ChatMessageCell in collectionView.visibleCells {
            if let url = cell.fileURL, key == nil || store.key(for: url) == key { cell.setDownload(store.state(for: url)); showTransfer(in: cell) }
            cell.attachmentChanged(key)
        }
    }

    @objc private func mediaRulesChanged() {
        for case let cell as ChatMessageCell in collectionView.visibleCells { cell.reconsider() }
    }

    @objc private func transcriptChanged(_ note: Notification) {
        if let id = note.object as? Int { reloadCellForTranscription(messageId: id) }
    }

    private func reloadCellForTranscription(messageId: Int) {
        guard let entry = messageMap[messageId] else { return }
        let msg = entry.msg
        let isMine = msg.senderId == currentUserId
        let replyInfo = resolveReply(for: msg)
        let maxWidth = collectionView.bounds.width

        let newMeasurement = ChatMessageCell.measure(
            message: msg, isMine: isMine, grouping: entry.grouping,
            isGroup: isGroup, replyInfo: replyInfo, cellWidth: maxWidth,
            isSelectionActive: isSelectionMode
        )

        applyGrowth(messageId: messageId, to: newMeasurement)
    }

    /// The connection is back: photos on screen that could not be loaded are asked for again.
    func retryFailedImages() {
        guard isViewLoaded else { return }
        for case let cell as ChatMessageCell in collectionView.visibleCells { cell.retryImage() }
    }

    /// Re-measure cell after image dimensions become known (was using default size)
    private func reloadCellForImageSize(messageId: Int) {
        guard let entry = messageMap[messageId] else { return }
        let msg = entry.msg
        let isMine = msg.senderId == currentUserId
        let replyInfo = resolveReply(for: msg)
        let maxWidth = collectionView.bounds.width

        let newMeasurement = ChatMessageCell.measure(
            message: msg, isMine: isMine, grouping: entry.grouping,
            isGroup: isGroup, replyInfo: replyInfo, cellWidth: maxWidth,
            isSelectionActive: isSelectionMode
        )

        // Only reload if height actually changed (avoid flicker for already-cached images)
        guard let old = measurementCache[messageId], abs(old.cellHeight - newMeasurement.cellHeight) >= 1 else {
            return
        }

        applyGrowth(messageId: messageId, to: newMeasurement)
    }

    /// Toggle expand/collapse for a long message — re-measure and reload
    private func expandMessage(messageId: Int) {
        // Cell already toggled expandedMessageIds
        guard let entry = messageMap[messageId] else { return }
        let msg = entry.msg
        let isMine = msg.senderId == currentUserId
        let replyInfo = resolveReply(for: msg)
        let maxWidth = collectionView.bounds.width

        measurementCache[messageId] = ChatMessageCell.measure(
            message: msg, isMine: isMine, grouping: entry.grouping,
            isGroup: isGroup, replyInfo: replyInfo, cellWidth: maxWidth,
            isSelectionActive: isSelectionMode
        )

        var snapshot = dataSource.snapshot()
        let row = ChatRow.message(id: messageId)
        guard snapshot.itemIdentifiers.contains(row) else { return }
        snapshot.reconfigureItems([row])
        // The text unfolds while the rows under it glide down, and folds back the same way (ChatListMotion).
        if pendingMotion == nil, !UIAccessibility.isReduceMotionEnabled {
            pendingMotion = captureMotion(leaving: [], mine: false, arrival: true)
        }
        dataSource.apply(snapshot, animatingDifferences: false)
        collectionView.collectionViewLayout.invalidateLayout()
        playPendingMotion()
    }
    /// Pairx: the name of the tap that closes the keyboard, so a sticker row's own tap lets it through.
    static let dismissKeyboardTap = "dismissKeyboard"
    @objc private func handleDismissTap(_ gesture: UITapGestureRecognizer) {
        view.window?.endEditing(true)
    }
}

// MARK: - UICollectionViewDelegate

extension ChatCollectionViewController: UICollectionViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // Non-inverted: "near bottom" = contentOffset near maxOffset
        let contentHeight = scrollView.contentSize.height
        let maxOffsetY = contentHeight + scrollView.contentInset.bottom - scrollView.bounds.height
        let nearBottom = part == nil && scrollView.contentOffset.y >= maxOffsetY - 100
        if nearBottom != isCurrentlyNearBottom, !placesPart {
            isCurrentlyNearBottom = nearBottom
            // Told again once the list stands at its place.
            reportedNearBottom = awaitsPlace ? nil : nearBottom
            actions.onNearBottomChanged?(nearBottom)
            // Re-entering the bottom region clears the jump-to-bottom
            // badge — the user has now "seen" those messages.
            if nearBottom && jumpButtonBadgeCount != 0 {
                jumpButtonBadgeCount = 0
                actions.onUnreadCountChanged?(0)
            }
        }

        updateFloatingDatePill()
        reportReadingPosition()
        loadMoreIfNearTop()
    }

    /// Older history is asked for while the person scrolls within three screens of the top, so that a page usually comes
    /// before its place is reached, and after a data change
    /// while the first rows are on screen — not only when one of them is about to show: a page that failed, or came
    /// while those rows were already on screen, left nothing to ask again, and the chat stopped there. Only a moving
    /// list or rows already shown count, so opening a chat asks for no more than before. The owner of `onLoadMore`
    /// keeps it to one request at a time.
    func loadMoreIfNearTop() {
        guard let collectionView, collectionView.contentSize.height > 0 else { return }
        if collectionView.isTracking || collectionView.isDecelerating {
            let fromTop = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
            if fromTop < collectionView.bounds.height * 3 { actions.onLoadMore?() }
            if part != nil, collectionView.contentSize.height - collectionView.contentOffset.y - collectionView.bounds.height < collectionView.bounds.height * 3 { actions.onLoadNewer?() }
            return
        }
        let offset = dataSource.itemIdentifier(for: IndexPath(item: 0, section: 0)) == .topSpacer ? 1 : 0
        if let first = collectionView.indexPathsForVisibleItems.map(\.item).min(), first <= offset + 7 { actions.onLoadMore?() }
        if part != nil, let last = collectionView.indexPathsForVisibleItems.map(\.item).max(), last >= collectionView.numberOfItems(inSection: 0) - Self.rowsBelow { actions.onLoadNewer?() }
    }
    /// How many rows before the end of a part what is below it is asked for: about two screens, so that it is there first.
    private static let rowsBelow = 25

    /// The floating day pill, a sticky header made of two parts that look the same: the pill over the list and the
    /// day lines in it. While the list moves, the pill names the day of the topmost message. A day line that has
    /// gone up past the pill's place is that same name, so the pill stands for it and the line is not drawn; the
    /// moment the line comes back down to the pill's place it is drawn again and the pill is gone, one capsule
    /// throughout. The next day's line coming up from below pushes the pill out under the bar ahead of itself.
    /// Before, the pill vanished as soon as a day line showed from under the bar, and going the other way it kept
    /// the old day while the new day's line passed through it.
    private func updateFloatingDatePill() {
        // Only while the user is moving the list: a programmatic offset change (a message arriving at the bottom)
        // must not make the pill flash, and gives every day line back to the list.
        guard collectionView.isDragging || collectionView.isDecelerating else {
            if dateLineHeldByPill { showDateLines(animated: false) }
            return
        }
        let restY = collectionView.contentOffset.y + floatingDateTopConstraint.constant
        var passed: IndexPath?   // the last day line above the pill's place
        var day: Date?           // the day the pill names
        var next: CGFloat?       // the top of the next day's line, coming up from below
        // Each frame of a scroll: the rows are looked up one by one, never by copying the whole snapshot.
        rows: for ip in collectionView.indexPathsForVisibleItems.sorted() {
            guard let row = dataSource.itemIdentifier(for: ip),
                  let frame = collectionView.layoutAttributesForItem(at: ip)?.frame else { continue }
            switch row {
            case .dateSeparator:
                if frame.minY < restY { passed = ip; continue }
                // At or below the pill's place with no message above it: it heads the history itself.
                if day != nil { next = frame.minY }
                break rows
            default:
                guard day == nil, frame.maxY > restY, let id = Self.shownMessageId(of: row) else { continue }
                day = messageMap[id].flatMap { Date(isoString: $0.msg.createdAt) }
            }
        }
        let held = day != nil ? passed : nil
        for case let cell as ChatDateCell in collectionView.visibleCells {
            cell.alpha = held != nil && collectionView.indexPath(for: cell) == held ? 0 : 1
        }
        dateLineHeldByPill = held != nil
        guard let day else {
            floatingDateView.hideImmediately()
            return
        }
        floatingDateView.setDate(day)
        let push = next.map { min(0, $0 - restY - ChatDateCell.cellHeight) } ?? 0
        floatingDateView.transform = CGAffineTransform(translationX: 0, y: push)
        // Taking a line's place, the pill is there at once: faded in, the name would blink.
        floatingDateView.show(immediately: held != nil)
    }

    /// The pill is going or the list moved by itself: every day line is drawn in the list again.
    private func showDateLines(animated: Bool) {
        dateLineHeldByPill = false
        let lines = collectionView.visibleCells.filter { $0 is ChatDateCell && $0.alpha < 1 }
        guard !lines.isEmpty else { return }
        if animated { UIView.animate(withDuration: 0.3) { lines.forEach { $0.alpha = 1 } } }
        else { lines.forEach { $0.alpha = 1 } }
    }

    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        forgetReadingPlace()
        return true
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isUserScrolling = true
        forgetReadingPlace()
        partPlaced()
        headingToBottom = nil
        holdsUnreadDivider = false
        // A pending keyboard/rotation pin belongs to the previous position.
        // Do not let its diffable-data-source completion snap a user drag back
        // to the bottom after the gesture has begun.
        pendingBottomAnchor = nil
        layoutContextGeneration &+= 1
        // The rows trail from the one under the finger, or the nearest to it.
        let finger = collectionView.panGestureRecognizer.location(in: collectionView)
        let nearest = collectionView.visibleCells.min { abs($0.center.y - finger.y) < abs($1.center.y - finger.y) }
        let held = collectionView.indexPathForItem(at: CGPoint(x: collectionView.bounds.midX, y: finger.y)) ?? nearest.flatMap { collectionView.indexPath(for: $0) }
        if let held, let row = dataSource.itemIdentifier(for: held) {
            rowSpring.begin { [weak self] in self?.dataSource.indexPath(for: row)?.item }
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            isUserScrolling = false
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        isUserScrolling = false
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if let heading = headingToBottom, abs(scrollView.contentOffset.y - heading.target) < 1 { headingToBottom = nil }
        pendingHighlight?()
    }

    func collectionView(_ collectionView: UICollectionView, didEndDisplaying cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        (cell as? ChatMessageCell)?.videoCircleDidEndDisplaying()
        (cell as? ChatMessageCell)?.rest()
        // A card lit by a jump (highlightMessage) must not light the message its row is used for next.
        cell.contentView.viewWithTag(9999)?.removeFromSuperview()
        // A row that leaves the screen while still gliding (ChatListMotion) must not bring the rest of that motion
        // to the row it is used for next.
        cell.layer.removeAllAnimations()
        ChatRowSpring.release(cell)
    }

    func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
        wakePlaybackSync()
        (cell as? ChatMessageCell)?.wake()
        // Non-inverted: oldest messages are at LOW indices (visual top).
        // Trigger load-more when approaching the beginning (skip spacer).
        let offset = dataSource.itemIdentifier(for: IndexPath(item: 0, section: 0)) == .topSpacer ? 1 : 0
        // Seven rows ahead (date lines count as rows), so the next page is there before the top is.
        if indexPath.item <= offset + 7, indexPath.item >= offset {
            actions.onLoadMore?()
        }
        if part != nil, indexPath.item >= collectionView.numberOfItems(inSection: 0) - Self.rowsBelow { actions.onLoadNewer?() }
    }

    // MARK: - Context Menu (Signal-style)

    @objc private func handleContextMenuLongPress(_ gesture: ContextMenuLongPress) {
        switch gesture.state {
        case .began:
            // Pairx: a queued bubble has a short menu of its own; the hold must not also count as a tap.
            if gesture.messageId < 0 {
                for tap in gesture.view?.gestureRecognizers ?? [] where tap is SelectionTapGesture { tap.isEnabled = false; tap.isEnabled = true }
                actions.onQueuedTap?(gesture.messageId, true, gesture.view)
                return
            }
            // A hold on a reaction opens who put it.
            if let view = gesture.view, let chip = Self.reactionChip(at: gesture.location(in: view), in: view),
               actions.onReactionHold?(gesture.messageId, chip.emoji) == true { return }
            presentContextMenu(for: gesture.messageId, gesture: gesture)
        case .changed:
            guard let menu = activeContextMenu else { return }
            let loc = gesture.location(in: collectionView.window)
            menu.handleGestureChanged(locationInWindow: loc)
        case .ended:
            guard let menu = activeContextMenu else { return }
            let loc = gesture.location(in: collectionView.window)
            menu.handleGestureEnded(locationInWindow: loc)
            collectionView.isScrollEnabled = true
        case .cancelled, .failed:
            activeContextMenu?.handleGestureCancelled()
            collectionView.isScrollEnabled = true
        default:
            break
        }
    }

    private static func reactionChip(at point: CGPoint, in view: UIView) -> ChatReactionChip? {
        var hit = view.hitTest(point, with: nil)
        while let current = hit, current !== view {
            if let chip = current as? ChatReactionChip { return chip }
            hit = current.superview
        }
        return nil
    }

    private func expectContextMenu(for messageId: Int) {
        guard let message = messageMap[messageId]?.msg else { return }
        actions.onContextMenuExpected?(message, message.senderId == currentUserId)
    }

    private func presentContextMenu(for messageId: Int, gesture: UILongPressGestureRecognizer) {
        guard activeContextMenu == nil,
              let entry = messageMap[messageId],
              let window = collectionView.window,
              let builder = actions.contextActionsBuilder else { return }

        // Find the row — this might be a single-message cell OR a
        // media-group mosaic that contains the message. Both cell
        // types now expose `contextMenuSnapshot()`; we used to fail
        // the cast to ChatMessageCell and silently no-op when the
        // user long-pressed a tile in a photo mosaic.
        let snapshot = dataSource.snapshot()
        var foundCell: UICollectionViewCell?
        var foundSnapshot: (view: UIView, frame: CGRect)?

        if let itemIndex = snapshot.itemIdentifiers.firstIndex(of: .message(id: messageId)),
           let cell = collectionView.cellForItem(at: IndexPath(item: itemIndex, section: 0)) as? ChatMessageCell {
            foundCell = cell
            foundSnapshot = cell.contextMenuSnapshot()
        } else if let itemIndex = snapshot.itemIdentifiers.firstIndex(of: .poll(id: messageId)),
                  let cell = collectionView.cellForItem(at: IndexPath(item: itemIndex, section: 0)) as? ChatPollCell {
            foundCell = cell
            foundSnapshot = cell.contextMenuSnapshot()
        } else if let itemIndex = snapshot.itemIdentifiers.firstIndex(of: .app(id: messageId)),
                  let cell = collectionView.cellForItem(at: IndexPath(item: itemIndex, section: 0)) as? ChatAppCell {
            foundCell = cell
            foundSnapshot = cell.contextMenuSnapshot()
        } else if let itemIndex = snapshot.itemIdentifiers.firstIndex(of: .story(id: messageId)),
                  let cell = collectionView.cellForItem(at: IndexPath(item: itemIndex, section: 0)) as? ChatStoryCell {
            foundCell = cell
            foundSnapshot = cell.contextMenuSnapshot()
        } else if let itemIndex = snapshot.itemIdentifiers.firstIndex(of: .invite(id: messageId)),
                  let cell = collectionView.cellForItem(at: IndexPath(item: itemIndex, section: 0)) as? ChatInviteCell {
            foundCell = cell
            foundSnapshot = cell.contextMenuSnapshot()
        } else if let itemIndex = snapshot.itemIdentifiers.firstIndex(of: .drive(id: messageId)),
                  let cell = collectionView.cellForItem(at: IndexPath(item: itemIndex, section: 0)) as? ChatDriveCell {
            foundCell = cell
            foundSnapshot = cell.contextMenuSnapshot()
            foundCell = cell
            foundSnapshot = cell.contextMenuSnapshot()
        } else if let itemIndex = snapshot.itemIdentifiers.firstIndex(of: .sticker(id: messageId)),
                  let cell = collectionView.cellForItem(at: IndexPath(item: itemIndex, section: 0)) as? ChatStickerCell {
            foundCell = cell
            foundSnapshot = cell.contextMenuSnapshot()
        }

        guard let cell = foundCell, let (snapshotView, frame) = foundSnapshot else { return }

        let msg = entry.msg
        let isMine = msg.senderId == currentUserId
        let contextActions = builder(msg, isMine)
        let currentReaction = msg.reactions.first(where: { $0.me })?.emoji
        // Words are selected right in the bubble: its text, laid out as there, over the picture.
        var textSelection: MessageContextTextSelection?
        if let selectionBuilder = actions.selectionActionsBuilder, let text = (cell as? ChatMessageCell)?.contextMenuText() {
            textSelection = MessageContextTextSelection(text: text.text, frame: text.frame) { range in selectionBuilder(msg, isMine, range) }
        }

        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        collectionView.isScrollEnabled = false

        let isOutgoing = frame.midX > window.bounds.midX

        let menu = MessageContextMenuController(
            snapshot: snapshotView,
            frame: frame,
            actions: contextActions,
            isOutgoing: isOutgoing,
            currentReaction: currentReaction,
            cell: cell,
            safeArea: window.safeAreaInsets,
            textSelection: textSelection,
            reactable: reactable,
            onQuickReaction: { [weak self] emoji in
                self?.actions.onReactionTap?(msg.id, emoji)
            },
            onEmojiPicker: moreReactions ? { [weak self] in
                self?.actions.onOpenEmojiPicker?(msg.id)
            } : nil
        )

        menu.overrideUserInterfaceStyle = theme == .dark ? .dark : .light
        window.addSubview(menu.view)
        menu.present(in: window.bounds)
        // In the same frame, but after the menu has taken the message's place in its row: the keyboard leaving moves the rows
        // at once, and the picture then came back a keyboard's height off.
        actions.onContextMenuWillPresent?()

        let gesturePoint = gesture.location(in: window)
        menu.setGestureStart(gesturePoint)

        menu.onWillDismiss = { [weak self] returning in
            guard let self else { return }
            self.actions.onContextMenuWillDismiss?(returning)
            self.collectionView.layoutIfNeeded()
        }
        menu.onDismissed = { [weak self] in
            self?.activeContextMenu = nil
            self?.collectionView.isScrollEnabled = true
            DispatchQueue.main.async {
                self?.actions.onContextMenuDidDismiss?()
            }
        }
        activeContextMenu = menu
    }

    /// Where the messages lie, under the chat's header and field: a photo flies in it to and from its bubble (PhotoViewerSource).
    var scroller: UIScrollView { collectionView }

    /// The on-screen view of a photo message and its corner radius, for the full-screen viewer's flight out of the bubble and back.
    func photoView(messageId: Int) -> (view: UIImageView, radius: CGFloat)? {
        for cell in collectionView.visibleCells {
            // A photo of an album is its tile, with square corners.
            if let cell = cell as? ChatMessageCell, cell.messageId == (albumHosts[messageId] ?? messageId) {
                return cell.photoView(for: messageId).map { ($0, albumHosts[messageId] == nil ? 18 : 0) }
            }
        }
        return nil
    }

    /// The circle of a round video message while its cell is on screen, in window coordinates.
    func videoCircleFrame(messageId: Int) -> CGRect? {
        for case let cell as ChatMessageCell in collectionView.visibleCells where cell.messageId == messageId {
            guard let frame = cell.videoCircleFrameInWindow, let window = view.window else { return nil }
            // Under the header or the composer it does not count as visible.
            let visible = view.convert(view.bounds.inset(by: UIEdgeInsets(top: additionalTopInset, left: 0, bottom: additionalBottomInset, right: 0)), to: window)
            return frame.intersection(visible).height > frame.height * 0.35 ? frame : nil
        }
        return nil
    }

    func dismissContextMenu() {
        // One already on its way back ends now: left to finish later, it took the next menu for itself and forgot it.
        if let menu = activeContextMenu, !menu.finishIfClosing() { menu.dismissMenu(animated: false) }
        activeContextMenu = nil
        collectionView.isScrollEnabled = true
    }
}

// MARK: - UICollectionViewDelegateFlowLayout

extension ChatCollectionViewController: UICollectionViewDelegateFlowLayout {
    func collectionView(_ collectionView: UICollectionView, layout collectionViewLayout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        let width = collectionView.bounds.width
        // Asked for every row on every layout pass: a copy of the snapshot here made each pass quadratic.
        guard let row = dataSource.itemIdentifier(for: indexPath) else { return CGSize(width: width, height: 50) }

        switch row {
        case .topSpacer:
            return CGSize(width: width, height: topSpacerHeight)
        case .message(let id):
            if let measurement = measurement(of: id) {
                return CGSize(width: width, height: measurement.cellHeight)
            }
            return CGSize(width: width, height: 50)
        case .dateSeparator:
            return CGSize(width: width, height: ChatDateCell.cellHeight)
        case .loadingIndicator:
            return CGSize(width: width, height: 40)
        case .typing:
            return CGSize(width: width, height: ChatTypingCell.cellHeight)
        case .unreadDivider:
            return CGSize(width: width, height: unreadDividerSpacing(in: dataSource.snapshot().itemIdentifiers).height)
        case .service(let id):
            return CGSize(width: width, height: serviceHeights[id] ?? 36)
        case .poll(let id):
            return CGSize(width: width, height: pollHeights[id] ?? 240)
        case .app(let id):
            return CGSize(width: width, height: appHeights[id] ?? 120)
        case .story(let id):
            return CGSize(width: width, height: storyHeights[id] ?? 260)
        case .invite(let id):
            return CGSize(width: width, height: inviteHeights[id] ?? 150)
        case .drive(let id):
            return CGSize(width: width, height: driveHeights[id] ?? 90)
        case .sticker(let id):
            return CGSize(width: width, height: stickerHeights[id] ?? 170)
        case .thread:
            return CGSize(width: width, height: ChatThreadCell.cellHeight)
        }
    }
}

// MARK: - UIGestureRecognizerDelegate

extension ChatCollectionViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // Selection tap only fires in selection mode
        if let tap = gestureRecognizer as? SelectionTapGesture {
            return isSelectionMode || tap.messageId < 0
        }
        // Pairx: two fingers select in and out of selection mode, over a message.
        if gestureRecognizer is ChatSelectionPanGesture {
            return selectableMessage(at: gestureRecognizer.location(in: collectionView)) != nil && activeContextMenu == nil
        }
        // Block all other custom gestures in selection mode
        if isSelectionMode {
            return false
        }
        // Pairx: a queued bubble (negative id) takes no reaction and cannot be replied to.
        if ((gestureRecognizer as? DoubleTapGesture)?.messageId ?? 0) < 0 || ((gestureRecognizer as? SwipeToReplyGesture)?.messageId ?? 0) < 0 {
            return false
        }
        if let swipe = gestureRecognizer as? SwipeToReplyGesture, let entry = messageMap[swipe.messageId], actions.canReply?(entry.msg) == false {
            return false
        }
        // Defer the cell-level double-tap / long-press when the first touch
        // lands on an interactive subview (image, link preview, file, voice
        // button, link inside text). This avoids a 0.2-0.3 s delay on those
        // subview taps that otherwise had to wait via require(toFail:).
        if let doubleTap = gestureRecognizer as? DoubleTapGesture, let cell = doubleTap.view {
            let point = doubleTap.location(in: cell)
            if Self.pointIsOnInteractiveSubview(cell: cell, point: point) {
                return false
            }
        }
        if let hold = gestureRecognizer as? ContextMenuLongPress {
            // A menu still on its way back does not refuse the next hold: refused, the hold ended as a tap and opened the
            // photo under it, or only closed the keyboard.
            if let menu = activeContextMenu, !menu.finishIfClosing() { return false }
            // A hold on a reaction, under the bubble, opens who put it (handleContextMenuLongPress).
            if let view = hold.view, Self.reactionChip(at: hold.location(in: view), in: view) != nil { return actions.onReactionHold != nil }
            // Pairx: only a hold on the message itself (bubble, sticker, circle) opens its menu, not the empty row beside it.
            if let press = Self.contextMenuPressView(of: hold.view),
               !press.bounds.contains(hold.location(in: press)) { return false }
            // NOTE: long-press fires on EVERY part of a
            // message cell, including image/GIF/video/file/voice/link-in-
            // text subviews. We used to skip long-press when the touch
            // landed on an interactive subview (same rule as the double-
            // tap recognizer above) but that killed the context menu on
            // photos. Short taps and long presses don't race physically:
            // a quick tap fires its own recognizer instantly, and the
            // long-press only activates after the hold threshold. Let
            // them both begin.
            return true
        }
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: pan.view)
        return abs(velocity.x) > abs(velocity.y) * 2.0 && velocity.x < 0
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Pairx: a sticker row takes every tap on it (the sticker plays); the keyboard still closes, as on any other message.
        for (tap, other) in [(gestureRecognizer, otherGestureRecognizer), (otherGestureRecognizer, gestureRecognizer)]
        where tap.name == Self.dismissKeyboardTap && other.view is ChatStickerCell {
            return true
        }
        // Allow long-press to coexist with scroll gesture
        if gestureRecognizer is ContextMenuLongPress || otherGestureRecognizer is ContextMenuLongPress {
            return true
        }
        // Pairx: the tap on a queued bubble is taken wherever it lands, over its picture or file too.
        if ((gestureRecognizer as? SelectionTapGesture)?.messageId ?? 0) < 0 || ((otherGestureRecognizer as? SelectionTapGesture)?.messageId ?? 0) < 0 {
            return true
        }
        // Allow navigation back swipe to work alongside our gestures
        if otherGestureRecognizer is UIScreenEdgePanGestureRecognizer {
            return true
        }
        if gestureRecognizer is UIScreenEdgePanGestureRecognizer {
            return true
        }
        // Allow full-width swipe-back gesture (from View+SwipeBack)
        if let pan = otherGestureRecognizer as? UIPanGestureRecognizer, pan.name == "swipeBack" {
            return true
        }
        return false
    }
}

// MARK: - Prefetching

extension ChatCollectionViewController: UICollectionViewDataSourcePrefetching {
    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            guard case .message(let id) = dataSource.itemIdentifier(for: indexPath), let entry = messageMap[id] else { continue }
            guard prefetchTasks[id] == nil else { continue }

            let msg = entry.msg
            var urlsToPrefetch: [URL] = []
            // Without a thumbnail it is the photo itself, for the rules to decide (MediaAutoload).
            var photo: URL?

            // Attachment thumbnail (images & videos only). A picture may be fetched itself; a video or a file never is:
            // without a thumbnail its address is the whole file, up to two gigabytes of it.
            let picture = msg.attachmentType == .image || msg.attachmentType == .gif
            if let thumbUrlStr = msg.attachmentThumbUrl ?? (picture ? msg.attachmentUrl : nil),
               msg.attachmentType != .voice && msg.attachmentType != .videoCircle {
                if let url = URL(string: thumbUrlStr, relativeTo: PairxChatMedia.baseURL) {
                    urlsToPrefetch.append(url)
                    if msg.attachmentThumbUrl == nil { photo = url }
                }
            }

            // Group chat sender avatar
            // Pairx: avatars arrive as data URLs and need no fetch.
            if isGroup, let avatarStr = msg.chatSenderAvatarUrl, !avatarStr.hasPrefix("data:"),
               let url = URL(string: avatarStr, relativeTo: PairxChatMedia.baseURL) {
                urlsToPrefetch.append(url)
            }

            guard !urlsToPrefetch.isEmpty else { continue }

            prefetchTasks[id] = Task { [photo] in
                for url in urlsToPrefetch {
                    guard !Task.isCancelled else { return }
                    let key = url.absoluteString
                    if ImageCache.shared.getFromMemory(key) != nil { continue }
                    if await ImageCache.shared.get(key) != nil { continue }

                    if let data = try? await FetchWant.$current.withValue(.next, operation: {
                        try await (url == photo ? BubblePhoto.bytes(url) : PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url)).0)
                    }), let image = UIImage(data: data) {
                        // Prefetched photos are decoded ahead too, so they do not decode on their first draw.
                        await ImageCache.shared.set(await image.byPreparingForDisplay() ?? image, for: key)
                    }
                }
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths {
            guard case .message(let id) = dataSource.itemIdentifier(for: indexPath) else { continue }
            prefetchTasks[id]?.cancel()
            prefetchTasks[id] = nil
        }
    }
}

// MARK: - Custom Gestures

private class SwipeToReplyGesture: UIPanGestureRecognizer {
    var messageId: Int = 0
    var hasTriggered = false
}

private class DoubleTapGesture: UITapGestureRecognizer {
    var messageId: Int = 0
}

extension ChatCollectionViewController {
    /// The part of a message row that takes the hold for the menu; nil for a row without one (the whole row takes it).
    fileprivate static func contextMenuPressView(of cell: UIView?) -> UIView? {
        switch cell {
        case let cell as ChatMessageCell: return cell.contextMenuPressView
        case let cell as ChatStickerCell: return cell.contextMenuPressView
        case let cell as ChatPollCell: return cell.contextMenuPressView
        case let cell as ChatAppCell: return cell.contextMenuPressView
        case let cell as ChatStoryCell: return cell.contextMenuPressView
        case let cell as ChatInviteCell: return cell.contextMenuPressView
        case let cell as ChatDriveCell: return cell.contextMenuPressView
        default: return nil
        }
    }
}

private class ContextMenuLongPress: UILongPressGestureRecognizer {
    var messageId: Int = 0
    /// The finger has stayed put for a moment, before the hold is long enough: not a scroll.
    var onRest: ((Int) -> Void)?
    private var rest: DispatchWorkItem?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        rest?.cancel()
        let id = messageId
        let work = DispatchWorkItem { [weak self] in if let self, self.state == .possible, self.messageId == id { self.onRest?(id) } }
        rest = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: work)
    }
    override func reset() { super.reset(); rest?.cancel(); rest = nil }
}

private class SelectionTapGesture: UITapGestureRecognizer {
    var messageId: Int = 0
}
