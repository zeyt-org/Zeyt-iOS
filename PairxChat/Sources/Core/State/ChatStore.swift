import Foundation

public struct FriendRef: Equatable, Sendable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}
public enum MediaCategory: String, Sendable { case media, files, voice, links, apps }

/// Everything the chat screen needs to build, owned by one object on the main actor: the chat's state and effects
/// live here as properties and methods; controllers read the state and call the `ChatActions` methods.
@MainActor public final class ChatStore {
    public struct Dependencies {
        public var session: SessionProvider
        public var transports: ChatTransportFactory
        public var outbox: Outbox
        /// The queue's storage when it can keep a protected chat's messages in the device's archive (SealedArchive.swift).
        public var sealedOutbox: SealedOutboxStorage?
        public var history: HistoryCache
        /// Where the device remembers which chats are protected (`ProtectedChats`): by default for this run only.
        public var protectedChats: HistoryStorage = MemoryHistoryStorage()
        public var media: MediaClient?
        public var demoMedia: DemoMediaStore?
        /// Where the last ticket pointed (ChatClient `connect`); by default nothing is kept.
        public var address: SocketAddress = .none
        public init(session: SessionProvider, transports: ChatTransportFactory, outbox: Outbox, history: HistoryCache, media: MediaClient?, demoMedia: DemoMediaStore? = nil) {
            self.session = session; self.transports = transports; self.outbox = outbox; self.history = history; self.media = media; self.demoMedia = demoMedia
        }
    }

    public let account: String
    public let demo: DemoScenario?
    let session: SessionProvider
    let outbox: Outbox
    let sealedOutbox: SealedOutboxStorage?
    let history: HistoryCache
    public let media: MediaClient?
    /// What the screens were last answered: opened again, they show it at once (ScreenMemory.swift).
    public let memory = ScreenMemory()
    public let demoMedia: DemoMediaStore?
    public let client: ChatClientProtocol
    /// Sticker sets people make, this account's library.
    public let stickerLibrary: StickerLibraryStore
    var sync: ChatSync?

    // Outputs
    /// Coalesced: at most once per run-loop turn after any state change.
    public var onChange: (() -> Void)?
    public var onUnread: ((Int) -> Void)?
    /// A system alert the UI shows (report confirmation).
    public var onNotice: ((String, String) -> Void)? { didSet { showNotices() } }
    /// Those said before there was a screen to show them.
    var noticesWaiting: [(title: String, text: String)] = []
    public var onPushPermissionWanted: (() -> Void)?
    /// A jump finished; the list scrolls to and highlights this message.
    public var onScrollTarget: ((String) -> Void)?
    /// Chats with nothing unread, as the server just listed them, or the one just opened: the host takes
    /// their notifications away, also when they were read on another device.
    public var onRead: ((Set<String>) -> Void)?
    /// Messages deleted here or elsewhere, in any chat: what plays one of them stops. The same one may come twice.
    public var onDeleted: ((Set<String>) -> Void)?
    /// A call's record arrived in some chat: the calls tab reads its list again.
    public var onCallRecord: (() -> Void)?
    /// How much of a queued message's attachment has gone up (queue key, 0…1). Apart from `onChange`: a bubble's ring
    /// moves on every step, the rest of the chat stays as it is.
    public var onUploadProgress: ((String, Double) -> Void)?
    /// Where the phone keeps the media that were sent, beside those it downloaded.
    public var sentMedia: SentMediaKeeping?
    /// How much of a bot's file is downloaded and checked before its message is queued (key, 0…1; ChatStore+Bots.swift).
    public var onBotFileProgress: ((String, Double) -> Void)?
    /// A live message of another chat deserves a banner while the app is open (InAppNotice.swift).
    public var onInAppNotice: ((InAppNotice) -> Void)?
    /// How long the banner of a protected chat's message waits for its words, and whose banners wait (InAppNotice.swift).
    var sealedNoticeWait: TimeInterval = 3
    var sealedNoticesDue: Set<String> = []
    /// My messages this session saw: whether a reply answers me (InAppNotice.swift).
    var ownMessages = RecentIDs()

    // Connection
    public internal(set) var state: ConnectionState = .connecting
    public internal(set) var status = Strings.Store.connecting
    public internal(set) var error = ""
    /// The error is a failed load that a tap on it can repeat; a notice («Фото слишком большое») is only read.
    public internal(set) var errorRetry = false
    /// The notice said last, and how long one is read, in seconds.
    private var notice: UUID?
    var noticeTime: Double = 8
    public internal(set) var selfID = ""
    public internal(set) var features: Set<String> = []
    /// What the server offers, on every `ready`: the app turns on what depends on it outside the chat (KeysStore and `mls`).
    public var onFeatures: ((Set<String>) -> Void)?
    public internal(set) var loading = true
    public internal(set) var cacheReady = false
    public internal(set) var active = false
    public internal(set) var foreground = true
    public private(set) var callActive = false
    public internal(set) var friends: [FriendRef] = []
    /// Viewer-private personal names and notes keyed by mobile account ID (contacts + non-contacts): opened on this
    /// device from the records the server keeps sealed (ChatStore+PersonalNames.swift), or the demonstration's own.
    public internal(set) var notes: [String: PersonNote] = [:]
    /// The sealed records as the server last gave them (`GET /account/contacts`, `notes`).
    var personalRows: [SealedNoteRow] = []
    /// The highest revision opened or sealed of each person's record: an older one never comes back.
    var personalRevisions: [String: UInt64] = [:]
    /// The record (its entry) each opened name came from, and the records being opened now.
    var personalOpened: [String: String] = [:]
    var personalOpening: Set<String> = []
    /// What a personal name was laid over, by field (`c:<chat>`, `s:<message>`…): the server's name and the one shown.
    var personalKept: [String: (original: String, shown: String)] = [:]
    /// Accounts of chat users, as the rows and messages tell them: whom a forward's or a quote's author is.
    var userAccounts: [String: String] = [:]
    var personalOverlaying = false
    var runID = 0
    var mountRevision = 0
    var intentRevision = 0
    var revision = 0
    private(set) var running = false
    /// `teardown` was called: the object is not used again.
    private(set) var ended = false
    private var retryCount = 0
    /// The device has a network path (ChatStore+Connection.swift).
    public internal(set) var networkAvailable = true
    /// The connection state the title shows; `.none` while it works or while a new state is inside its grace period.
    public internal(set) var banner: ConnectionBanner = .none
    /// How long a state must last before the title shows it.
    public var bannerGrace: TimeInterval = 1.5
    var bannerTimer: Task<Void, Never>?
    /// After a (re)connect until the first full pass, and while passes keep failing.
    var catchingUp = false
    /// A pass failed with nothing to show yet, and it is tried again by itself: what is on screen is still loading. An empty chat
    /// or list would say that there is nothing in it.
    public var nothingLoaded: Bool { connected && catchingUp && (selected == nil ? conversations.isEmpty && listsRead == 0 : messages.isEmpty && !historyFresh) }
    var syncFailures = 0
    /// The first pause before a failed pass is tried again, in seconds (`retrySyncLater`).
    var syncRetryUnit: Double = 1
    var syncRetry: Task<Void, Never>?
    /// The socket stays a while after the app goes to the background (ChatStore+Connection.swift).
    var lingerTask: Task<Void, Never>?
    /// The messages that were on their way when the app was put away, by key: the socket waits for them.
    var leftBehind: Set<String> = []
    /// Errands that need the socket while the app is not on the screen: a reply from a notification (`needConnection`).
    var connectionNeeds: Set<UUID> = []
    /// The replies written off the screen since the app was last on it: each has its own time and its own notice, not the queue's.
    var answering: Set<String> = []
    /// When the app was put away with its socket kept, and until when it was to be kept.
    var lingerSince: Date?
    var lingerDeadline: Date?
    /// The time of day; tests move it on as if the app had been suspended.
    var clock: () -> Date = { Date() }
    /// The state the title waits to show (`updateBanner`).
    var bannerWaits: ConnectionBanner = .none
    /// What the last run's sync knew: the next run catches up from it instead of reloading.
    var retiredSync: ChatSync?

    // Data
    public internal(set) var conversations: [Conversation] = [] {
        didSet {
            // Whoever changes the rows, a chat this device has seen protected is one.
            if guardsChats {
                let known = protectedChats.taken(conversations)
                if known != conversations { conversations = known }
                for row in conversations { seenChats[row.id] = row }
            }
            // What I delete here is no chat's last message (ChatStore+Wishes.swift).
            if !wishes.isEmpty {
                let left = wishes.rows(conversations)
                if left != conversations { conversations = left }
            }
            keepFriendship(oldValue); sealedLook(); if !sealedOverlaying { overlaySealedRows() }
            if !personalOverlaying { overlayPersonalRows() }
            // What was changed here and is still on its way stays changed, whatever list comes (ChatStore+AtOnce.swift).
            if !rowWishes.isEmpty, !rowWishesLaying { overlayRowWishes() }
            if !wishes.isEmpty {
                let worded = wishes.lines(conversations)
                if worded != conversations { conversations = worded }
            }
        }
    }
    public internal(set) var chosen: Conversation? {
        didSet {
            if guardsChats, let chat = chosen {
                let known = taken(chat)
                if known != chat { chosen = known }
            }
            sealedLook()
        }
    }
    /// Which chats are protected, whatever the server says now.
    let protectedChats: ProtectedChats
    /// Told which chats are protected, now and as that grows (the app's notifications).
    public var onProtectedChats: ((Set<String>) -> Void)? { didSet { protectedChats.onChange = onProtectedChats } }
    /// The chats of this run as last seen, also those that are in no list: a community's channels, one just made.
    var seenChats: [String: Conversation] = [:]
    /// Which chat a message of this run is in, the latest of them: an edit or a reaction names only the message (`mayLeave`).
    var seenMessages: [String: String] = [:]
    private var seenMessageOrder: [String] = []
    static let seenMessagesLimit = 5_000
    /// A message never moves to another chat: it is in the one it was first seen in, whatever the server names later.
    private func remember(_ messages: [Message]) {
        for message in messages where !message.id.isEmpty && seenMessages[message.id] == nil {
            seenMessages[message.id] = message.conversation_id
            seenMessageOrder.append(message.id)
        }
        let over = seenMessageOrder.count - Self.seenMessagesLimit
        guard over > 0 else { return }
        for id in seenMessageOrder.prefix(over) { seenMessages[id] = nil }
        seenMessageOrder.removeFirst(over)
    }
    /// What is queued for a chat this device does not know yet: it goes once it does (`sealing`).
    var waitingForChat: Set<String> = []
    /// The tries to protect the groups made here that are not settled yet (`protectNewGroup`). Which those are is kept in
    /// `protectedChats.settling`.
    var settlingRuns: [String: SettlingRun] = [:]
    /// Groups left or deleted before they were settled: what waited for one fails, and nothing of it leaves. True
    /// once a list came without the group: one after that naming it means that I am in it again.
    var groupsGone: [String: Bool] = [:]
    /// What messages forwarded into such a group say, by the queue's key: sealed copies if it turns protected, or the server
    /// makes them as in any open chat. In memory only.
    var forwardsEither: [String: [String: Data]] = [:]
    /// Counts the lists taken from the server.
    var listsRead = 0
    /// The list of chats is there, from the phone or from the server: an empty one means that there are none.
    var chatsKnown: Bool { !conversations.isEmpty || listsRead > 0 }
    /// The demonstration has nobody to keep anything from, and its protected chat is written into as any other. The
    /// tests, where it stands in for the server, turn the guard on.
    var guardsInDemo = false
    var guardsChats: Bool { demo == nil || guardsInDemo }
    public var selected: Conversation? { chosen.flatMap { c in conversations.first { $0.id == c.id } ?? c } }
    /// Frozen before synchronization can clear the server's unread count.
    public internal(set) var openedUnreadCount = 0
    /// How far the open chat was read when it opened with unread messages: its first page reaches back to it (ChatSync).
    public internal(set) var openedReadMark: String?
    /// The open chat's history has come from the server since it opened. Before that its unread count may be the one
    /// of a list kept while the app was away (a push tapped as it comes back), and the cache may lack the new messages.
    public internal(set) var historyFresh = false
    /// The open chat was shown, as it opened, with everything the server has of it: from before its first unread message to
    /// its newest (ChatStore+Ahead.swift). Its first page then changes nothing, and nothing waits for it.
    public internal(set) var openedWhole = false
    /// Histories kept and read ahead for chats that are not open (ChatStore+Ahead.swift).
    var ahead = AheadState()
    /// Whatever the server or a page brings, my reactions, edits and deletions it has not answered yet are laid over it
    /// (ChatStore+Wishes.swift): an answer to an earlier tap, or any event read while later ones wait, never takes back
    /// what the bubble shows.
    public internal(set) var messages: [Message] = [] {
        didSet {
            // The server words nothing of a protected chat, whatever brought its messages.
            if guardsChats {
                // Nor is a row of another chat this one's, whatever brought it: what may be shown is asked of the row's chat.
                // Nearly always nothing is to be left out or reworded, and the history is not copied to find that out.
                let open = chosen?.id
                if messages.contains(where: { (open != nil && $0.conversation_id != open) || !protectedChats.leaves($0) }) {
                    let known = messages.filter { open == nil || $0.conversation_id == open }.map(protectedChats.taken)
                    if known != messages { messages = known }
                }
                remember(messages)
            }
            // Only my wishes were laid over: everything below has been done.
            if overlaying { return }
            // What the blocks of a protected chat say is laid over them, whatever brought the messages (ChatStore+Sealed.swift).
            if !sealedOverlaying { overlaySealed() }
            // Votes still on their way are laid over what the server and the blocks say (ChatStore+AtOnce.swift).
            if !votesGoing.isEmpty, !changesOverlaying { overlayChanges() }
            // So is what I call people, whatever brought them (ChatStore+PersonalNames.swift).
            if !personalOverlaying { overlayPersonalMessages() }
            // The last, over all of that.
            overlayWishes(after: oldValue)
            // Clear a streaming bot draft once a new final message from that sender arrives.
            if let chatID = chosen?.id, let draft = botDrafts[chatID] {
                let previous = Set(oldValue.map(\.id))
                if messages.contains(where: { $0.conversation_id == chatID && $0.sender_id == draft.sender_id && !previous.contains($0.id) }) {
                    clearBotDraft(conversationID: chatID, senderID: draft.sender_id)
                }
            }
        }
    }
    /// The engine of protected chats, once this device is confirmed; `useSealed` sets it.
    var sealedChats: SealedChats?
    /// What this device keeps of its protected chats, encrypted (SealedArchive.swift); comes and goes with the engine.
    var sealedArchive: SealedArchive?
    /// The blocks this session has already given the archive, by the id each was sealed for.
    var sealedKept: Set<SealedEntry> = []
    /// The groups of the open chat, as the engine was told (`sealedLook`).
    var sealedLooked: [String] = []
    /// The newest revision seen of my draft in each protected chat, and the drafts last given to the archive.
    /// A person's new account key this device has not taken, by chat: the person was verified, so writing waits until
    /// the code is compared again.
    public internal(set) var sealedKeyHolds: [String: SealedChats.KeyChange] = [:]
    /// When this device took the newer keys of each chat's person: the feed says so at those places.
    public internal(set) var sealedKeyLines: [String: [Double]] = [:]
    /// The service lines of protected group chats, worded from their verified commits, by chat (ChatStore+SealedGroups.swift).
    public internal(set) var sealedGroupLines: [String: [SealedLine]] = [:]
    /// People of group chats by account, as member lists and messages name them: the lines' names.
    var sealedNames: [String: String] = [:]
    /// Group chats whose member list was read for the lines' names.
    var sealedNamesRead: Set<String> = []
    var sealedKeyChecked: Set<String> = []
    /// Group chats that people with a new account key are being brought back into (ChatStore+SealedGroups.swift).
    var sealedReturning: Set<String> = []
    /// How long before the open chat's next generation that could not begin is tried again, in seconds, and that try.
    var sealedAgainAfter: Double = 30
    var sealedAgain: Task<Void, Never>?
    /// The account key the person here verified for an account («Код безопасности»), if any; the app gives it.
    public var sealedTrust: ((String) -> Data?)?
    /// Takes the mark of an earlier key off a person, when the chat goes on under this one without comparing
    /// (`KeysStore.goOnUnverified`); false when that was not kept.
    public var sealedUnmark: ((_ account: String, _ key: Data) -> Bool)?
    /// The engine's groups are up to now, after each connection: what is left of replacing the account key goes on.
    public var sealedSettled: (() -> Void)?
    /// Whether this device does protected chats (`KeysStore.mayProtect`), before the engine is here.
    public var sealedMayCome: (() -> Bool?)?
    /// The background reading of protected chats' history for the search (ChatStore+SealedBackfill.swift).
    var sealedBackfillRunning = false
    var sealedBackfillDone: Set<String> = []
    /// Whether the network is one to read history over (Wi-Fi); the app says. nil: any.
    public var sealedBackfillAllowed: (() -> Bool)?
    /// For tests: the pages of history, in place of the server's.
    var sealedBackfillFetch: (([String: Any]) async throws -> MessagePage)?
    /// The cards this device fetched for links typed into protected chats (ChatStore+Links.swift), by the link: what
    /// the page said and its picture as a JPEG, until the message that carries them is sent. In memory only.
    var sealedLinkCards: [String: (card: LinkPreview, picture: Data?)] = [:]
    /// For tests: fetches a page's card in place of the relay.
    var sealedLinkFetch: ((URL) async -> (card: LinkCardPage.Card, picture: Data?)?)?
    var sealedDraftRevisions: [String: UInt64] = [:]
    var sealedDraftsOpening: Set<String> = []
    var sealedDraftsSaved: [String: String] = [:]
    /// What the blocks this session opened say, by the id each was sealed for. In memory only.
    var sealedOpened: [SealedEntry: SealedContent] = [:]
    /// Whose each of them was found to be — the chat's user the block was checked for (`sender_id`). What a block
    /// says is laid only over a row of that same sender: the server cannot give an opened message again as someone
    /// else's (ChatStore+Sealed.swift, `sealedKnown`).
    var sealedSenders: [SealedEntry: String] = [:]
    var sealedFailed: [SealedEntry: SealedState] = [:]
    var sealedOpening: Set<SealedEntry> = []
    /// Asked of the archive while there is no engine (`readKept`).
    var sealedAbsent: Set<SealedEntry> = []
    var sealedOverlaying = false
    /// The chats this device is turning protected right now.
    var sealedStarting: Set<String> = []
    /// The reaction sets this session opened, by the id each was sealed for, and the newest revision seen of each
    /// person on each message: an older one the server brings back is not taken.
    var sealedReactionSets: [String: SealedContent.Reactions] = [:]
    /// Which of them are my own: made here, or opened as this account's. How often one of mine could not be opened yet.
    var sealedReactionsMine: Set<String> = []
    var sealedReactionTries: [String: (count: Int, last: Date)] = [:]
    var sealedReactionNewest: [String: (revision: UInt64, entry: String)] = [:]
    /// Sets of mine sent without an answer and not found on the server: one counts only once the server shows it.
    var sealedUnsure: [String: (revision: UInt64, entry: String)] = [:]
    public internal(set) var cursor = ""
    public internal(set) var moreBusy = false
    /// What is shown of the open history when that is not its end (ChatStore+Window.swift).
    public internal(set) var window: HistoryWindow? { didSet { overlayWishesAside() } }
    /// The screen can show such a part: it asks for what is below (`moreNewer`) and goes to the newest messages by
    /// `showNewest`. Off, history is read page after page as before.
    public var showsWindows = false
    /// Counts which chats are opened more often (ChatHabits). Set by an app that keeps a smart reserve: another has no use for it.
    public var keepsHabits = false
    /// What was found to fetch in protected chats, by chat, for as long as nothing came or was read there: their archive is not
    /// opened every time. Objects and sizes, no keys and no words.
    var reserveFound: [String: (mark: String, items: [MediaReserve.Item])] = [:]
    /// Others' messages that came while a part away from them is shown: for the button that goes there.
    public internal(set) var newWhileAway = 0
    /// The chat opened at an unread message that the history up to the newest does not reach back to.
    var unreadAway = false
    var windowsMade = 0
    var newerBusy = false
    var newerFailedAt: Date?
    var newerRequest = 0
    /// When older history last failed to load: the list asks again as it moves, not in a loop (ChatStore+Actions.swift).
    var moreFailedAt: Date?
    /// The request for older history now in flight; one of a chat left behind no longer holds `moreBusy` for the next.
    var moreRequest = 0
    /// Moves only when the open history starts again (a chat or thread opened, closed, or reset by the sync).
    /// A jump is judged by it, not by `revision`, which every event anywhere moves.
    var historyGeneration = 0
    /// Asks the list to try older history again after a failed page, while its top is still in view.
    public var onMoreRetry: (() -> Void)?
    /// Sends waiting for an earlier message of their chat to go first (`awaitTurn`); their time limit waits with them.
    var sendWaiting = Set<String>()
    /// Unconfirmed messages that go again by themselves in a moment, for the first time: those written after them wait
    /// (`awaitTurn`), or each trouble of the connection swapped two messages.
    var resendsDue = Set<String>()
    /// The pauses before an unconfirmed message goes again, in seconds.
    var resendPauses: [Double] = [3, 10, 30]
    /// And after those, for as long as it takes: at random, so that the phones a trouble left waiting do not come back to the
    /// server at once.
    var resendEvery: ClosedRange<Double> = 60...120
    /// A message with a file goes again at longer and longer intervals instead: each try may carry megabytes.
    var resendFiles: ClosedRange<Double> = 120...1_800
    /// Messages past their pauses (`waitSlowly`): those without a file, all tried by one of them at the moment `slowAt`, and
    /// those with one, each at its own.
    var slowWords = Set<String>()
    var slowAt: Date?
    var slowFiles: [String: Date] = [:]
    /// The one timer of them all, and whether a try of it is going on.
    var slowTimer: Task<Void, Never>?
    var slowTrying = false
    /// Messages the person deleted while only the server knew what became of them (`removePending`).
    var removals = Set<String>()
    /// Queued messages whose files go up now, and those that wait for a place, first come first (`uploadPlace`).
    var uploadsGoing = Set<String>()
    var uploadLine: [String] = []
    /// Those of them with a big file: one goes at a time, and leaves the other place to what is small (`uploadPlace`).
    var bigUploads = Set<String>()
    /// How far the queued messages' files are, for the words in their bubbles (`transfer`); only of big ones.
    var transferMeters: [String: TransferMeter] = [:]
    /// Files of so many messages at once: after a connection came back all five, and the recordings past them, shared a slow
    /// link, and each ran out of the time meant for a link of its own.
    static let uploadsAtOnce = 2
    /// Automatic repeats of an unconfirmed send (`scheduleResend`), by key.
    var autoResends: [String: Int] = [:]
    /// The message the open chat has to reach back to before it is shown: the place it was left at, or the first
    /// unread one (`reachBack`).
    var reachTarget: String?
    /// Older pages are loading to reach it; the chat stays «loading» meanwhile.
    var reaching = false
    var reachRequest = 0
    /// The page around it, asked for together with the newest one (ChatStore+Window.swift).
    var placeAsked: PlaceAsked?
    /// How long an opened chat waits for that page once the newest one is here, in seconds.
    var placeWait = 0.5
    public var saved: Conversation? { conversations.first { $0.is_saved } }

    // Composer and queue
    public internal(set) var drafts: [String: String] = [:]
    /// Chats whose draft changed here and is not yet on the server, and when each draft last changed there (ChatStore+Drafts.swift).
    var draftsDirty: Set<String> = []
    /// Of those, the protected chats' whose words an earlier run left in the archive, which is not open yet: nothing is said
    /// to the server of them until it is (ChatStore+Sealed.swift).
    var draftsSealedAway: Set<String> = []
    /// Chats something is being forwarded to: their drafts neither go to the server nor come from it (ChatStore+ForwardMany.swift).
    var draftsHeld: [String: Int] = [:]
    var draftsAt: [String: Double] = [:]
    /// The communities of the channels something may be written in: no row of the list says that such a draft is still of a chat of mine.
    var draftSpaces: [String: String] = [:]
    /// When slow mode lets me write in a community's channel again (ChatStore+SlowMode.swift).
    var sectionSlowUntil: [String: Double] = [:]
    /// The message being answered; another reply forgets the quote and the chat of the one before.
    public internal(set) var reply: Message? { didSet { if reply?.id != oldValue?.id { replyQuote = nil; replyOrigin = nil } } }
    /// The part of it quoted.
    public internal(set) var replyQuote: QuoteDraft?
    /// Its chat, when it is another one than the open chat.
    public internal(set) var replyOrigin: ReplyOrigin?
    public internal(set) var editing: Message?
    public internal(set) var editText = ""
    /// The card of the link being typed, shown over the composer (`link_preview`), for the
    /// chat it was typed in; the link it is for, and a link whose card the user closed.
    public internal(set) var composerLink: LinkPreview?
    var composerLinkChat: String?
    var composerLinkURL: String?
    var closedLinkURL: String?
    /// The composer's own revision counter; a stale draft from the store must not overwrite newer typing.
    public var draftRevision = 0
    public internal(set) var pending: [PendingMessage] = []
    public internal(set) var outboxReady = false
    public internal(set) var outboxError = ""
    /// Files sent together, one message each (`sendMedia`), that have not come to the queue yet: the queue holds five, and
    /// each goes once the one before it is done. Kept in memory only; a screen shows them as on their way.
    public internal(set) var awaitingTurn: [PendingMessage] = []
    /// Forwards, reports and other steps on their way. None of them holds up a send or another message's step.
    public var actionBusy: Bool { !actionsGoing.isEmpty }
    var actionsGoing = Set<String>()
    /// The last step of each message, chat or other thing that has to go in order (`inTurn`).
    var turns: [String: (id: UUID, task: Task<Void, Error>)] = [:]
    /// Changes shown before their answer: votes by message, rows' fields by chat (ChatStore+AtOnce.swift).
    var votesGoing: [String: VoteGoing] = [:]
    var changesOverlaying = false
    var rowWishes: [String: [String: RowWish]] = [:]
    var rowWishesLaying = false
    /// The new words of edits the server refused, by message, until they are sent again, given up or the message is gone. In memory only:
    /// they may be of a protected chat.
    var editsKept: [String: MessageWords] = [:]
    /// The words an edit has just taken, for a moment: the field may still hold them (`stillTheEdit`).
    var editLeft: (mark: UUID, conversation: String, text: String)?
    /// Pins changed here and not answered for yet, by chat (ChatStore+Pins.swift).
    var pinsGoing: [String: PinsGoing] = [:]
    /// Privacy settings changed here and not answered for yet: `group`, `message`, `call`.
    var privacyGoing: [String: PrivacyGoing] = [:]
    /// What a refused step said, until it was there long enough to be read (`stepFailed`).
    var stepError: (mark: UUID, text: String)?
    public internal(set) var photos: [String: PhotoDraft] = [:]
    public internal(set) var mediaDrafts: [String: MediaDraft] = [:]
    /// Photos and videos picked together, sent as one album (`send_album`): always 2–10.
    public internal(set) var albums: [String: [AlbumItemDraft]] = [:]
    /// My scheduled messages of the chats whose list was read (ChatStore+Scheduled.swift).
    public internal(set) var scheduled = ScheduledBook()
    var sending = Set<String>()
    /// Messages in `pending` the device could not write down: in memory only, until sent again or deleted. They take no
    /// place of the queue.
    var unkept = Set<String>()
    /// Places of the queue promised to sends being made ready (`prepareSend`), by the send, and since when.
    var reserved: [UUID: (places: Int, since: Date)] = [:]
    /// Items already seen in their chat and still being made ready, by their keys (ChatStore+Placed.swift).
    var preparing: [String: PreparingItem] = [:]
    /// The places in the order (`queued_at`) of the messages of one such send.
    var placements: [UUID: [Double]] = [:]
    /// The part of a message's ring that making it ready took, by the message's key.
    var preparedShare: [String: Double] = [:]
    /// The sends being made ready that are remembered over a restart (ChatStore+Picked.swift), and the write of them under way.
    var pickedSends: [UUID: PickedSend] = [:]
    var pickedWriting: Task<Void, Never>?
    /// Who makes them ready again; set before `start`. Without it nothing is remembered.
    public var pickedMedia: PickedMedia?
    let makingTurns = MakingTurns()
    /// Items of albums that went up before their messages, by their keys (ChatStore+Early.swift).
    var earlyUploads: [String: EarlyUpload] = [:]
    /// Pages of the open history on their way outside the sync (`more`, jumps, `reachBack`), and what was edited or deleted
    /// meanwhile: they may have been read before that.
    var pagesOut = 0
    var amended: [String: Message?] = [:]
    var purgedOut: [(user: String, upTo: String)] = []
    /// The message «Отправить позже» sent last, until the server answered for it: its words and its key (ChatStore+Scheduled.swift).
    var scheduling: (draft: StagedDraft, key: String)?
    /// A chat a push tap waits for until it is listed (`openConversation`); another chat opened meanwhile is the person's word.
    var pendingOpen: String?
    /// What the composer sent and the device is still writing down, by key (`sendDraft`).
    var stagingDrafts: [String: StagedDraft] = [:]
    /// Words sent and taken out of a chat's draft, until the field is next drawn from it.
    var wordsLeaving: [String: String] = [:]
    struct StagedDraft: Equatable { var conversation: String; var thread: String?; var text: String; var attachments: [String] }
    /// My reactions, edits and deletions the server has not answered yet: shown at once, sent one after another, kept over a
    /// restart (ChatStore+Wishes.swift).
    var wishes = ActionWishes()
    /// The messages they change, as the server has them.
    var wishBase: [String: Message] = [:]
    /// The oldest message the loaded history reaches, those deleted here counted, and whose history it is.
    var wishEdge: (place: String, id: String)?
    /// The same of the history that stands aside while a part away from it is shown (ChatStore+Window.swift).
    var wishEdgeAside: (place: String, id: String)?
    var overlaying = false
    /// Made with the connection up: they go at once, without waiting for the list. In memory only.
    var wishesFresh = Set<String>()
    /// How many are being sent at once, and the messages those are about: deletions may go beside each other, the rest one by one.
    var wishLanes = 0
    var wishesOut: [String: ActionWish.Kind] = [:]
    var wishesGoing: Bool { wishLanes > 0 }
    /// How many times each went without an answer, and how many rounds in a row had one that did.
    var wishFailures: [String: Int] = [:]
    var wishRounds = 0
    /// Those the server did not have when it was first asked, a moment after they left: true once it is time to ask again.
    var wishLooks: [String: Bool] = [:]
    var wishLookPause: Double = 8
    var wishTimer: Task<Void, Never>?
    /// When the last requests for them left: no more than `wishPace` a minute, of the 180 a connection may send.
    var wishTimes: [Date] = []
    var wishPace = 60
    /// The plain file was read, and may be written; so was this archive.
    var wishesRead = false
    var wishArchive: SealedArchive?
    var wishesNoted: [ActionWish] = []
    /// Those the archive is known to have, and those put out of sight with it: until it has them, the plain file keeps what it had.
    var wishesArchived = Set<String>()
    var wishesHidden = Set<String>()
    var wishWriting: Task<Void, Never>?
    var uploads: [UUID: Task<[Message], Error>] = [:]
    /// Queued messages that have not gone yet, by key: until the message itself goes they can be cancelled
    /// (`cancelUpload`).
    var uploading: [String: Task<[Message], Error>] = [:]
    /// What of the queued messages' attachments is in the media storage already, by the message's key and the attachment's.
    var uploadsKept: [String: [String: MediaSending.Kept]] = [:]
    /// Cancelled while uploading: they leave the queue instead of waiting to be sent again.
    var cancelledUploads = Set<String>()
    /// Bots' files being downloaded and checked for a protected chat, by the key their message will have
    /// (ChatStore+Bots.swift); once queued, a message is cancelled as any upload.
    var botFiles: [String: Task<Void, Never>] = [:]
    /// The composer's inline query: its results over the composer.
    public private(set) lazy var botInline: BotInline = makeBotInline()
    /// Bots' pages asked this run (`bot_info`), by lowercased username.
    var botInfos: [String: BotInfo] = [:]
    /// Protected chats' inline results being taken (ChatStore+Bots.swift), by their messages' keys.
    public internal(set) var inlineTakes: [String: InlineTake] = [:]
    var botPagesAsked = Set<String>()
    /// One-time bot keyboards already used, by their messages.
    var usedKeyboards = Set<String>()
    /// A bot's link with `start` (BotLink), by the bot's chat id: «Начать» in its chat sends `/start <param>`.
    public internal(set) var botStarts: [String: String] = [:]
    /// Live streaming drafts from bots (`ServerFrame.bot_draft`), keyed by `conversation_id`.
    public internal(set) var botDrafts: [String: BotDraft] = [:]
    var botDraftTimers: [String: Task<Void, Never>] = [:]
    /// Silence timeout after which an idle bot draft clears automatically (default 10 s).
    public var botDraftTimeout: TimeInterval = 10
    /// Cached slash commands of bots in groups and community sections (`bot_group_commands`), by `conversation_id`.
    public internal(set) var groupBotCommands: [String: [GroupBotCommands]] = [:]
    var groupBotCommandsAsked = Set<String>()

    // Search, jumps, info
    /// The newest messages are on screen. Scrolled up into history, nothing new is seen, so nothing is marked read.
    public internal(set) var readingBottom = true
    /// The person is at this app. On a phone the app on screen is the one being used; a Mac's stays connected and
    /// drawn behind others, where nothing it shows is read, and the open chat's messages are announced as any other's.
    public private(set) var attended = true
    public func setAttended(_ value: Bool) {
        guard attended != value else { return }
        attended = value
        // Back: what came to the bottom meanwhile is on screen now. Scrolled up, the list says what it shows.
        if value, readingBottom { Task { await sync?.markRead() } }
        notify()
    }
    var typing = TypingState()
    /// Who is in the apps of the open chat now: by message, the users in the order they came. Never stored.
    public internal(set) var appPresent: [String: [String]] = [:]
    /// The app open on this device, for «в приложении «…»» where my «в сети» is shown.
    var openApp: String?
    /// Communities; managed in ChatStore+Spaces.swift.
    let spacesState = SpacesState()
    let threadState = ThreadState()
    /// Screens besides the chat tab that show this store (the communities tab): told after every change, as `onChange`.
    private var observers: [UUID: () -> Void] = [:]
    var presence = PresenceState()
    /// Whether dialog peers see me online and my last visit; nil until the server says (feature `presence`).
    public internal(set) var presenceVisible: Bool?
    /// Whether chat users who are not my friends see only my username; nil until the server supports it.
    public internal(set) var nameHidden: Bool?
    /// Who may add me to groups, `everyone` or `friends`; nil until the server supports groups.
    public internal(set) var groupPrivacy: String?
    /// «Кто может мне писать»: `everyone` or `friends`; nil until the server supports it.
    public internal(set) var messagePrivacy: String?
    /// «Кто может мне звонить»: `everyone`, `friends` or `nobody`; nil until read.
    public internal(set) var callPrivacy: String?
    private var typingExpiry: Task<Void, Never>?
    /// Conversations whose peer is typing right now.
    public var typingConversations: Set<String> { typing.active(now: Date()) }
    /// Who types in a group right now, the first to start first.
    public func typists(in conversation: String) -> [String] { typing.typists(in: conversation, now: Date()) }
    /// The names of people typing in a group, by user id, read from the group once each (`group_members`): a «typing»
    /// frame carries only the id, and the chat list knows no more than the last message's author. Gone with the run.
    public internal(set) var typistNames: [String: String] = [:]
    private var typistLookups: Set<String> = []
    /// Bumped when a group's members or settings change (an event without a message): open group screens re-read it.
    public internal(set) var groupRevisions: [String: Int] = [:]
    /// Members online in each group, as last read with its details.
    public internal(set) var groupOnline: [String: Int] = [:]
    /// People of group chats by user, their accounts as messages and member lists name them: whose records to check.
    var sealedAccounts: [String: String] = [:]
    /// Whose account was asked for because of a reaction of theirs, by chat and person: once.
    var sealedAccountsAsked: Set<String> = []
    /// Protected group chats' names and descriptions as their sealed profiles say, once opened, by chat; and those
    /// being opened now.
    var sealedProfiles: [String: SealedContent.Profile] = [:]
    /// The block each of them was opened from: a new one is opened anew.
    var sealedProfileBlocks: [String: String] = [:]
    /// Newest signed `sent_at` accepted per group profile, to prevent rollback.
    var sealedProfileSentAt: [String: UInt64] = [:]
    var sealedProfilesOpening: Set<String> = []
    /// My unread mentions in the open group, oldest first: where the «@» button goes.
    public internal(set) var mentionQueue: [String] = []
    var groupDetailsRun = 0
    /// Reads the list again when my nearest restriction in a group ends, so the composer opens on time; the server's own minute sweep is the fallback.
    var restrictionEnd: Task<Void, Never>?
    var restrictionEndAt: Double?
    /// An invite link waiting for the chat screen to show it.
    public internal(set) var invite: String?
    /// The open chat's pinned messages, newest first, and those pinned for me alone.
    public internal(set) var pins: [Message] = [] { didSet { let left = wishes.withoutDeleted(pins); if left.count != pins.count { pins = left } } }
    public internal(set) var pinsOnlyMe: Set<String> = []
    /// What the loaded pins belong to: the chat and its latest pin and count, as the list last told them.
    var pinsSignature = ""
    var pinsRun = 0
    /// Reads the open chat's open polls every 15 seconds while it is on screen: a vote the throttled event missed
    /// still shows.
    var pollTicker: Task<Void, Never>?
    /// Members suggested for the «@» being typed in a group.
    public internal(set) var mentionResults: [ChatGroupMember] = []
    var mentionGeneration = 0
    public internal(set) var messageSearch = false
    public internal(set) var searchQuery = ""
    public internal(set) var searchResults: [Message] = [] {
        didSet { let left = wishes.withoutDeleted(searchResults); if left.count != searchResults.count { searchResults = left } }
    }
    public internal(set) var searchCursor = ""
    public internal(set) var searchBusy = false
    public internal(set) var searchError = ""
    public internal(set) var highlight = ""
    /// Counts the jumps: a second tap on the same reply lights its message up again.
    public internal(set) var highlightRevision = 0
    public internal(set) var jumpBusy = false
    public internal(set) var jumpReturn = false
    var jumpLock = false
    /// The latest jump: a far one still reading history does not move the list after a newer one.
    var jumpTicket = 0
    var pendingJump: (conversation: String, message: String, attempts: Int)?
    public internal(set) var infoOpen = false
    public internal(set) var infoTab: MediaCategory = .media
    public internal(set) var infoItems: [Message] = [] {
        didSet { let left = wishes.withoutDeleted(infoItems); if left.count != infoItems.count { infoItems = left } }
    }
    public internal(set) var infoCursor = ""
    public internal(set) var infoBusy = false
    public internal(set) var infoError = ""
    var infoGuard = InfoRequestGuard()
    /// A protected chat's lists by kind come from the device's archive first, then the server's — of what was sent
    /// before protection (ChatStore+Sealed.swift): where the archive's part stands, and whether it is read through.
    var infoSealedBefore: String?
    var infoSealedDone = false
    var infoBusyFlag = false
    var createRequest: UUID?
    public internal(set) var openingSaved = false

    // List features (server feature `chat_list`)
    public internal(set) var folders: [ChatFolder] = []
    public internal(set) var folderError = ""
    var folderGeneration = 0
    /// The server has said what the folders are in this run of the app; before that they are the cache's.
    var foldersKnown = false
    public internal(set) var listQuery = ""
    public internal(set) var listPeople: [Person] = []
    public internal(set) var listHits: [ChatListHit] = [] {
        didSet { if !wishes.isEmpty, listHits.contains(where: { wishes.deletes($0.id) }) { listHits = listHits.filter { !wishes.deletes($0.id) } } }
    }
    public internal(set) var listCursor = ""
    public internal(set) var listBusy = false
    public internal(set) var listError = ""
    var listGeneration = 0
    var listPaging = false
    var searchGeneration = 0
    var searchPaging = false
    var debounce: [String: Task<Void, Never>] = [:]

    public var connected: Bool { running && state == .connected && client.isConnected }
    /// Connected, or about to be: a person's step waits for the connection in the client (`ChatClient.steps`) instead of failing.
    var reachable: Bool { connected || (running && networkAvailable && state != .stopped) }
    public var chatListReady: Bool { connected && active && foreground && client.supports("chat_list") }
    public var reportsSupported: Bool { connected && client.supports("reports") }
    /// The server accepts round video messages (`video_circle` uploads).
    public var videoCirclesSupported: Bool { client.offers("video_circle") }
    public var mediaSupported: Bool { client.supports("conversation_media") }
    /// Files go to the media storage, encrypted by the phone, instead of the chat's own uploads (EncryptedMedia).
    public var storageReady: Bool { demo == nil && client.supports("encrypted_media") && EncryptedMedia.shared.available }
    /// The server has it, as far as it last said: what a message is made of and where its files go does not change because
    /// the connection is away for a moment.
    var storageOffered: Bool { demo == nil && client.offers("encrypted_media") }
    /// Files up to 2 GiB may be picked: they go to the media storage, encrypted, from disk. Before the first connection of a
    /// run nothing says otherwise, and the message waits for one anyway.
    public var bigFilesSupported: Bool { storageOffered || demo == nil && features.isEmpty }
    /// The biggest file a message may carry.
    var fileLimit: Int64 { bigFilesSupported ? MediaFile.maxSize : Int64(MediaLimits.mediaBytes) }
    /// The chat's operations for an upload of the storage, their answers as JSON.
    var storageRequest: EncryptedMedia.Request {
        { [weak client] op, params in
            guard let client else { throw ChatError.cancelled }
            return try JSONEncoder().encode(try await client.request(op, params, as: JSONValue.self))
        }
    }
    /// The same for an attachment on its way: the connection may go and come back meanwhile, and the bytes go on without it
    /// (they go to the bucket), so these wait for it. Each may be repeated: the server answers a repeat as it did at first. Cancelling the upload, or its time limit (`transmit`), ends the wait.
    var uploadRequest: EncryptedMedia.Request {
        { [weak self] op, params in
            var failures = 0
            while true {
                try Task.checkCancellation()
                guard let self, self.running else { throw ChatError.cancelled }
                if self.connected, self.storageReady {
                    do { return try await self.storageRequest(op, params) } catch let error as ChatError where error.code == 0 || error.code == 504 {
                        failures += 1
                        if failures >= 5 { throw error }
                    }
                }
                try await Task.sleep(nanoseconds: 300_000_000)
            }
        }
    }
    /// `item`: a queued message whose files' uploads go on after a break; `slot` is the place of one in the queue.
    func keptUpload(_ item: PendingMessage, _ attachment: String, slot: String = "media") async -> MediaSending.Kept {
        let message = item.key
        let big = (slot == "media" ? item.media : item.album?.first { $0.key == attachment }?.media)?.file != nil
        // A protected chat's small files are kept for this run only: their keys go nowhere but into the vault.
        let plain = item.sealed != true
        let file = big || plain ? await outbox.keptUpload(item, slot: slot) : nil
        let thumbnail = plain ? await outbox.keptUpload(item, slot: slot + "-thumbnail") : nil
        if let kept = uploadsKept[message]?[attachment], Date().timeIntervalSince(kept.since) < MediaSending.Kept.lifetime { return kept }
        let kept = MediaSending.Kept(file: file, thumbnail: thumbnail)
        uploadsKept[message, default: [:]][attachment] = kept
        return kept
    }
    public var preferencesSupported: Bool { client.supports("conversation_preferences") }
    public var otherUnread: Int { UnreadCounter.others(conversations, except: selected?.id) }

    // Push
    public internal(set) var push = PushRegistrar()
    /// «Файлы» on a Mac or an iPhone: the File Provider push token (PushRegistration.swift, FilesPushToken).
    public internal(set) var filesPush = FilesPushRegistrar()
    /// Whether the server took the File Provider token on this socket: the extension then asks the server less often.
    public var onFilesPushRegistered: ((Bool) -> Void)?
    private var askedPush = false

    private var changeScheduled = false
    /// The screens are told even if nothing of `Shown` changed; and what they were last told (ChatStore+Shown.swift).
    private var changeCertain = false
    private var told: Shown?
    /// What the history cache was last given. A notify that changed none of it (typing, presence, the banner) skips
    /// building and comparing the whole snapshot: unchanged arrays share their storage and compare at once.
    private var savedHistory: (selfID: String, conversations: [Conversation], open: String?, messages: [Message]?, drafts: [String: String], spaces: [SpaceSummary]?, folders: [ChatFolder]?, draftsDirty: Set<String>, draftsAt: [String: Double], draftSpaces: [String: String])?

    public init(account: String, demo: DemoScenario?, dependencies: Dependencies, requestTimeout: TimeInterval = 10) {
        self.account = account
        self.demo = demo
        session = dependencies.session
        outbox = dependencies.outbox
        sealedOutbox = dependencies.sealedOutbox
        history = dependencies.history
        media = dependencies.media
        demoMedia = dependencies.demoMedia
        let session = dependencies.session
        protectedChats = ProtectedChats(account: account, storage: dependencies.protectedChats)
        let client = ChatClient(ticket: { try await session.ticket() }, transports: dependencies.transports, requestTimeout: requestTimeout, address: dependencies.address)
        self.client = client
        stickerLibrary = StickerLibraryStore(client: client, file: demo == nil ? StickerLibraryStore.file(account: account) : nil, demo: demo != nil)
        mountRevision += 1
        client.leaving = { [weak self] op, params in try self?.mayLeave(op, params) }
        client.closed = { [weak self] id in self.map { $0.guardsChats && $0.isClosed(id) } ?? false }
    }

    // MARK: Lifecycle

    /// Opens the selected durable store, then connects once the app is in the foreground.
    public func start() async {
        do {
            let items = try await outbox.load()
            // A round video made before the queue was read waits in memory (`unkept`).
            pending = items + pending.filter { p in unkept.contains(p.key) && !items.contains { $0.key == p.key } }
            outboxReady = true
            if await outbox.takeDamaged() { outboxError = Strings.Outbox.queueDamaged }
        } catch {
            outboxError = (error as? ChatError)?.message ?? Strings.Store.queueReadFailed
            outboxReady = true
        }
        if demo == nil {
            let data = await history.load()
            // Signed out while the file was being read: nothing of it is shown.
            guard !ended else { return }
            if !data.selfID.isEmpty { selfID = data.selfID }
            // Presence is never taken from the cache: it is true only at the moment the server said it.
            if !data.conversations.isEmpty { conversations = data.conversations.map { c in var copy = c; copy.peer_online = nil; copy.peer_seen_at = nil; return copy }; loading = false }
            // What was being written when the app was closed waits in its composer.
            drafts.merge(data.drafts ?? [:]) { current, _ in current }
            // Which of it the server has not got, and which of the server's drafts this device already knew.
            draftsDirty.formUnion(data.draftsDirty ?? [])
            draftsAt.merge(data.draftsAt ?? [:]) { max($0, $1) }
            draftSpaces.merge(data.draftSpaces ?? [:]) { current, _ in current }
            draftsSealedAway = draftsDirty.filter { (drafts[$0] ?? "").isEmpty && protectedChats.holds($0) }
            readWishes()
            // The communities show with the chats from the cache; the server's list replaces them when it comes.
            if spacesState.summaries == nil, let spaces = data.spaces { spacesState.summaries = spaces }
            let kept = await history.communities.load()
            guard !ended else { return }
            showKept(kept)
            // So do the folders: their tabs do not slide in later.
            if !foldersKnown, let kept = data.folders { folders = kept }
        }
        // Before anything goes: what was written after them waits behind them again.
        await restorePicked()
        cacheReady = true
        // Signed out while the device was being read: nothing starts any more.
        guard !ended else { return }
        publishUnread()
        updateEnabled()
        notify()
    }

    public func setActive(_ value: Bool) {
        guard active != value else { return }
        active = value
        if !active || !foreground { createRequest = nil; openingSaved = false }
        if active && foreground { refresh() }
        askPushIfNeeded()
        notify()
    }
    public func setForeground(_ value: Bool) {
        guard foreground != value else { return }
        foreground = value
        if !active || !foreground { createRequest = nil; openingSaved = false }
        updateEnabled()
        if value, cacheReady { wishesAgain() }
        if active && foreground { refresh() }
        notify()
    }
    /// A call rings or runs on this device: the socket stays up in the background, since every step of the call (answer,
    /// decline, hang up, the other side's) goes through it. The server still counts the app as away.
    public func setCallActive(_ value: Bool) {
        guard callActive != value else { return }
        callActive = value
        updateEnabled()
    }
    /// The device's network came back or changed.
    public func networkChanged() { if running { client.networkChanged(probeTimeout: 4) } }
    /// The way to the server changed (ServerRoute): the socket moves to it.
    public func routeChanged() { if running { client.routeChanged() } }
    /// The app speaks another language: the socket keeps the language of its upgrade request (answers, labels, the
    /// notifications of its push tokens), so it connects anew.
    /// Its push token is registered again on the new socket, which keeps the language for the token's notifications.
    /// Until the new socket lists them, the lines this device can word itself change at once: the open chat's last
    /// message and a protected chat's opened one. The rest are the server's words, read again by the new socket's list.
    public func languageChanged() {
        rewordLastLines()
        guard running else { return }
        push.forget(socket: runID)
        client.start()
    }
    /// The list's lines whose last message is loaded, worded in the language spoken now. What people wrote stays as
    /// it is: only the labels of a message without text («Фото», «😹 Стикер», «Альбом») read differently.
    func rewordLastLines() {
        var changed = conversations
        for index in changed.indices {
            let row = changed[index]
            guard row.last_service == nil, row.last_sealed == nil, let id = row.last_id,
                  let last = loadedRows.first(where: { $0.id == id && $0.conversation_id == row.id }),
                  last.service == nil, last.sealed == nil, last.thread_id == nil else { continue }
            changed[index].last_text = listPreview(last)
        }
        // Assigning also words a protected chat's line again (overlaySealedRows, ProtectedChats).
        conversations = changed
        notify()
    }
    public func setFriends(_ value: [FriendRef]) { guard friends != value else { return }; friends = value; notify() }

    /// Public display name to embed into E2EE replies or forwards: NEVER leaks a viewer-private `customName`.
    public func publicDisplayName(userID: String, accountID: String? = nil, fallback: String?, in chat: Conversation?) -> String? {
        if let chat, !chat.isShared, !chat.is_saved, chat.peer_id == userID, let pub = chat.public_name, !pub.isEmpty {
            return pub
        }
        if let dm = conversations.first(where: { !$0.isShared && !$0.is_saved && $0.peer_id == userID }) {
            if let pub = dm.public_name, !pub.isEmpty { return pub }
        }
        let account = accountID ?? conversations.first(where: { !$0.isShared && !$0.is_saved && $0.peer_id == userID })?.mobile_account_id
        if let account, let custom = notes[account]?.customName, !custom.isEmpty, fallback == custom {
            if let dm = conversations.first(where: { $0.mobile_account_id == account }), let username = dm.username, !username.isEmpty {
                return "@" + username
            }
            return nil
        }
        return fallback
    }

    private var enabled: Bool { !ended && (foreground || callActive || !connectionNeeds.isEmpty) && cacheReady }
    func updateEnabled() {
        if enabled && !running { run() } else if !enabled && running { stopRun() }
    }

    private func run() {
        running = true
        runID += 1
        let run = runID
        let engine = ChatSync(socket: client.line, host: self)
        if let retiredSync { engine.inherit(retiredSync) }
        sync = engine
        retiredSync = nil
        client.onState = { [weak self] value, text in
            guard let self, run == self.runID else { return }
            engine.setConnected(value == .connected)
            self.state = value; self.status = text
            if value == .stopped { self.loading = false }
            if value != .connected { self.push.forget(socket: run); self.restWishes() }
            self.notify()
        }
        client.onMls = { [weak self] group in
            guard let self, run == self.runID else { return }
            self.sealedHeard(group: group)
        }
        client.onBotDraft = { [weak self] draft in
            guard let self, run == self.runID else { return }
            self.receiveBotDraft(draft)
        }
        client.onReady = { [weak self] uid, features in
            guard let self, run == self.runID else { return }
            self.revision += 1
            self.catchingUp = true
            self.resetSyncRetry()
            self.ahead.connected()
            self.selfID = uid
            self.features = features
            // The groups of protected chats catch up with what was written while the connection was away: this reads
            // `features`, so it comes after them.
            self.sealedConnected()
            self.onFeatures?(features)
            self.presenceVisible = features.contains("presence") ? client.presenceVisible : nil
            self.nameHidden = features.contains("usernames") ? client.nameHidden : nil
            self.privacyRead("group", features.contains("groups") ? Self.canonicalPrivacy(client.groupPrivacy) : nil) { $0.groupPrivacy = $1 }
            self.privacyRead("message", features.contains("message_privacy") ? Self.canonicalPrivacy(client.messagePrivacy) : nil) { $0.messagePrivacy = $1 }
            if self.demo == nil { MediaAutoload.shared.served(client.mediaRules) }
            // Files of the media storage (EncryptedMedia): links through this socket, bytes only from its hosts.
            if features.contains("encrypted_media"), self.demo == nil, !client.mediaHosts.isEmpty {
                let links: EncryptedMedia.Links = { [weak client] objects in
                    guard let client else { throw ChatError.cancelled }
                    return try await client.request("media_urls", ["objects": objects], as: MediaURLsResult.self).links
                }
                // Stories' files: the stories service gives links to those who see the story.
                let storyLinks: EncryptedMedia.Links = { [weak client] objects in
                    guard let client else { throw ChatError.cancelled }
                    return try await client.request("story_media_urls", ["objects": objects], as: MediaURLsResult.self).links
                }
                EncryptedMedia.shared.connect(hosts: client.mediaHosts, links: links, storyLinks: features.contains("stories") ? storyLinks : nil)
            } else {
                EncryptedMedia.shared.disconnect()
            }
            self.presence.reset()
            self.stickerLibrary.refresh()
            engine.eventLog = features.contains("events")
            // A list that stands at the end of a part asks again; a server that gives no pages below it any more leaves the newest.
            if self.window != nil { if self.historyAround { Task { [weak self] in self?.onMoreRetry?() } } else { self.showNewest() } }
            // The channel on screen is said to every new connection, which knows nothing of the one before, and ahead of its page:
            // what comes after the page comes whole.
            self.rewatchSection()
            self.spacesReconnected()
            if self.selected?.isSection == true { self.pinsSignature = "" }
            Task { await engine.ready() }
            // Opened before there was a connection, a group has none of it yet (the pins come with the list, `syncPins`).
            self.loadGroupDetails()
            self.resendQueued()
            self.loadFolders()
            self.syncAppPresent()
            // A new socket: the app still open is told again («в приложении «…»»).
            self.tellActivity()
            // An inline query still in the field is asked again: the connection that answered it is gone.
            self.reaskInline()
            self.registerPushIfDue()
            self.registerFilesPushIfDue()
            self.askPushIfNeeded()
            self.notify()
        }
        client.onPresence = { [weak self] user, online, seenAt, activity in
            guard let self, run == self.runID, user != self.selfID else { return }
            self.presence.received(user: user, online: online, seenAt: seenAt, now: Date(), activity: activity)
            self.notify()
            // An ended visit shows once it has settled (PresenceState.settle).
            if !online {
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64((PresenceState.settle + 0.1) * 1_000_000_000))
                    self?.notify()
                }
            }
        }
        client.onAppPresent = { [weak self] conversation, message, users in
            guard let self, run == self.runID, conversation == self.selected?.id else { return }
            self.appPresent[message] = users.isEmpty ? nil : users
            self.notify()
        }
        client.onTyping = { [weak self] conversation, user, typing in
            guard let self, run == self.runID, user != self.selfID else { return }
            self.typing.received(conversation: conversation, user: user, typing: typing, now: Date())
            self.scheduleTypingExpiry(); self.notify()
            if typing { self.learnTypistName(user, in: conversation, run: run) }
        }
        client.onChanged = { [weak self] change in
            guard let self, run == self.runID else { return }
            self.revision += 1
            // A live message, before it moves the list: a banner when it is news of another chat (InAppNotice.swift).
            if change.event == "message", let message = change.message {
                self.clearBotDraft(conversationID: message.conversation_id, senderID: message.sender_id)
                self.announce(message)
            }
            if change.event == "deleted", let chat = change.conversation_id, let message = change.message_id {
                self.sealedForget(conversation: chat, ids: [message])
                self.forgetMedia(of: chat)
                self.keptDeleted(message, in: chat)
                self.wishGone(message)
                if self.selected?.isSection == true, chat == self.selected?.id { self.pins.removeAll { $0.id == message } }
                self.onDeleted?([message])
            }
            // A community's channel not on screen got a message, or a community changed (ChatStore+Spaces.swift).
            if self.spaceChanged(change) { Task { await engine.heard(change) }; return }
            // Poll results changed: not in the log; the open chat reads the poll again.
            if change.event == "poll" {
                if change.conversation_id == self.selected?.id, let id = change.message_id { self.refreshPolls([id]) }
                Task { await engine.heard(change) }
                return
            }
            // An invitation to a community was answered (ChatStore+SpaceInvites.swift): not in the log; read again.
            if change.event == "invite" {
                if let id = change.conversation_id, let message = change.message_id { self.inviteChanged(conversation: id, message: message) }
                Task { await engine.heard(change) }
                return
            }
            // One-way contacts or personal names/notes changed on any device of this account: reload contacts and resync names.
            if change.event == "contacts" {
                NotificationCenter.default.post(name: .pairxContactsChanged, object: nil)
                Task { await engine.invalidate(change) }
                return
            }
            // The person of a personal chat has a new name or photo (realtime/src/profiles.rs): the photo kept for them is
            // read again; the name comes with the list, which the sync below reads.
            if let account = Self.profileAccount(change, in: self.conversations) {
                NotificationCenter.default.post(name: .pairxProfileChanged, object: nil, userInfo: ["account": account])
            }
            if change.event == "pts", let id = change.conversation_id {
                self.groupRevisions[id, default: 0] += 1
                // It may be about the pins; the pass below reads them again (`syncPins`).
                if id == self.selected?.id, self.selected?.isSection == true { self.pinsSignature = "" }
            }
            // My scheduled messages changed on another device or went out (ChatStore+Scheduled.swift); the list's count follows the sync.
            if change.event == "scheduled", let id = change.conversation_id { self.scheduledChanged(id) }
            if change.event == "read" {
                // A cursor moved: the checkmarks follow locally. Only my own cursor from
                // another device changes unread counts, which the resync below refetches.
                var rows = ReadState.applyReadChange(self.conversations, change, selfID: self.selfID)
                // My own cursor in the open chat, often this device's own read echoed back before the request's reply:
                // its loaded messages tell at once what is still unread, as `markedRead` counts, so the badge never
                // says «read up to here» with the old count.
                if change.reader_id == self.selfID, let id = change.conversation_id, id == self.chosen?.id,
                   let index = rows.firstIndex(where: { $0.id == id }), let cursor = rows[index].read_id {
                    rows[index].unread = min(rows[index].unread, self.unread(after: cursor, in: id))
                }
                // Set once: every change of the list is laid over and checked whole (`conversations.didSet`).
                self.conversations = rows
                self.publishUnread(); self.notify()
                // Someone else's mark is all in the event; so is the echo of one this device made. My mark made on another
                // device changes the counts, which the list has.
                let echo = change.conversation_id.flatMap { id in change.read_id.map { engine.isOwnMark(id, $0) } } ?? false
                if ReadState.changeIsLocal(change, selfID: self.selfID) || echo { Task { await engine.heard(change) }; return }
            } else if self.infoOpen, change.event != "conversation_preference", change.conversation_id == nil || change.conversation_id == self.selected?.id {
                self.reloadInfo()
            }
            Task { await engine.invalidate(change) }
        }
        client.start()
    }

    private func stopRun() {
        running = false
        runID += 1
        typistNames.removeAll(); typistLookups.removeAll()
        let goesOn = uploadsOfTheSystem
        for (id, work) in uploads where !goesOn.contains(where: { uploading[$0] == work }) { work.cancel(); uploads[id] = nil }
        botFiles.values.forEach { $0.cancel() }; botFiles.removeAll(); inlineTakes.removeAll()
        botDraftTimers.values.forEach { $0.cancel() }; botDraftTimers.removeAll(); botDrafts.removeAll()
        groupBotCommandsAsked.removeAll()
        botInline.reset()
        sync?.dispose(); retiredSync = sync; sync = nil
        client.stop()
        catchingUp = false; resetSyncRetry(); restWishes()
        // A choice not answered for is not known to be made: the next `ready` tells.
        let choices = privacyGoing
        privacyGoing = [:]
        for choice in choices.values { choice.show(self, choice.confirmed) }
        if state == .connected || state == .connecting { state = .offline; status = Strings.Store.noConnection }
        pending = pending.map { item in
            guard item.status == .sending, !goesOn.contains(item.key) else { return item }
            var copy = item; copy.status = .uncertain; copy.error = Strings.Store.notConfirmed; return copy
        }
        notify()
    }

    /// The messages whose file is going up through the system (MediaUploads) as the app leaves the screen: the bytes go to the
    /// bucket and need no socket, so they are not stopped with it. The message itself goes on the next connection. Not on the
    /// relay, which only the running app can use, nor for an account that is being left.
    private var uploadsOfTheSystem: Set<String> {
        guard !ended, !foreground, demo == nil, storageOffered, !BucketRoute.shared.runsOnlyWithTheApp else { return [] }
        return uploadsGoing.intersection(uploading.keys)
    }

    /// Reconnect after a terminal stop (the user tapped retry).
    public func retry() {
        guard state == .stopped else { return }
        retryCount += 1
        if running { stopRun() }
        updateEnabled()
    }

    /// Ends this session: stops the socket, cancels transfers, drops state. The object is not reused.
    public func teardown() {
        ended = true
        if running { stopRun() }
        // Those that outlived the socket as well (`uploadsOfTheSystem`).
        uploads.values.forEach { $0.cancel() }; uploads.removeAll()
        stickerLibrary.close()
        memory.close()
        observers.removeAll()
        for task in spacesState.timeoutEnds.values { task.cancel() }
        restrictionEnd?.cancel(); restrictionEnd = nil; restrictionEndAt = nil
        pollTicker?.cancel(); pollTicker = nil
        bannerTimer?.cancel(); bannerTimer = nil
        botDraftTimers.values.forEach { $0.cancel() }; botDraftTimers.removeAll(); botDrafts.removeAll()
        lingerTask?.cancel(); lingerTask = nil; retiredSync = nil
        slowTimer?.cancel(); slowTimer = nil
        restWishes()
        leftBehind.removeAll(); connectionNeeds.removeAll()
        media?.cancelAll()
        awaitingTurn.removeAll(); reserved.removeAll()
        preparing.values.forEach { $0.stop?() }; preparing.removeAll(); preparedShare.removeAll(); placements.removeAll(); pickedSends.removeAll()
        forgetEarly(Array(earlyUploads.keys))
        draftsHeld.removeAll()
        settlingRuns.values.forEach { $0.pause?.cancel() }; settlingRuns = [:]; forwardsEither = [:]
        editsKept = [:]; editLeft = nil; stepError = nil; sealedUnsure = [:]
        mountRevision += 1
        Task { await history.flush() }
    }

    // MARK: Notifications

    func notify() { changeCertain = true; scheduleChange() }
    /// After a pass of the sync, which mostly brings what is shown already: the screens are told only of what differs.
    func notifyIfShown() { scheduleChange() }
    private func scheduleChange() {
        guard !changeScheduled else { return }
        changeScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.changeScheduled = false
            self.updateBanner()
            self.saveHistory()
            let certain = self.changeCertain, shown = self.shown
            self.changeCertain = false
            if !certain, let told = self.told, told.says(shown) { return }
            self.told = shown
            self.onChange?()
            for observer in Array(self.observers.values) { observer() }
            self.wordsLeaving = [:]
        }
    }
    public func publishUnread() { onUnread?(UnreadCounter.count(conversations) + UnreadCounter.communities(spacesState.summaries)) }
    private func saveHistory() {
        // Until it is known which chats are protected, nothing says what may be written in the open.
        guard demo == nil, cacheReady, !selfID.isEmpty, protectedChats.ready else { return }
        let id = selected?.id
        // A thread's history is not its chat's: it is kept by itself (`keepChannel`). Nor is a part of it away from its
        // newest messages (ChatStore+Window.swift): what is kept stays as it is until they are shown again.
        let attached = id != nil && window == nil && !loading && messages.allSatisfy { $0.conversation_id == id }
        let current = attached && threadRoot == nil
        let open = current ? id : nil
        // What a protected chat says is never written to the plain cache: its
        // messages stay out of it and its row keeps no words.
        // Nor what I call people: the plain cache keeps the server's names (ChatStore+PersonalNames.swift).
        // With no name of mine laid over anything and no protected chat, both are as they stand: the same arrays as the
        // last time, which `savedHistory` then tells at once.
        let named = !personalKept.isEmpty
        // Before its first page the open chat shows what is kept, and what is kept stays as it is.
        // It keeps what the server has: a change not answered for yet, refused after the app was closed, would come back from the
        // cache. My wishes are kept apart and laid over it again.
        let settled = withoutWishes(messages, of: id), kept = votesGoing.isEmpty ? settled : settled.map(withoutChanges)
        let shown = attached && historyFresh ? wholePart(kept, of: id.map { ReadingMarks.scope(conversation: $0, thread: threadRoot) }) : nil
        let plain = selected?.isProtected == true ? nil : named ? shown?.map { withoutPersonalNames($0) } : shown
        if let plain { keepChannel(plain) }
        let rows = current ? plain : nil
        if let id, let shown, current, selected?.isProtected == true { sealedSpanShown(id, shown) }
        // The archive takes what a part shows, and must not give it for the whole.
        if let id, let part = window, threadRoot == nil, !loading, historyFresh, selected?.isProtected == true, part.attached.allSatisfy({ $0.conversation_id == id }) {
            sealedSpanAside(id, wholePart(withoutWishes(part.attached, of: id, aside: true), of: id))
        }
        // The same of a row's mute, block, pins and the rest.
        let conversations = !named && rowWishes.isEmpty && !conversations.contains(where: \.isProtected) ? conversations : conversations.map { conversation -> Conversation in
            let conversation = withoutPersonalNames(withoutChanges(conversation))
            guard conversation.isProtected else { return conversation }
            var bare = conversation; bare.last_text = ""; bare.draft = nil
            return bare
        }
        saveSpaces()
        let spaces = spacesState.summaries, folders = foldersKnown ? self.folders : nil
        // Nor are the words being written into one: they wait in the device's archive (ChatStore+Sealed.swift).
        let shielded = protectedChats.ids.union(self.conversations.filter(\.isProtected).map(\.id))
        let own = chatDrafts
        let drafts = own.filter { !shielded.contains($0.key) }
        if let chat = selected, chat.isSection, let space = chat.space_id { self.draftSpaces[chat.id] = space }
        // A channel its community does not show me any more keeps no draft.
        let draftSpaces = self.draftSpaces.filter { id, space in spacesState.details[space].map { $0.section(id) != nil } ?? true }
        sealedKeepDrafts(own.filter { shielded.contains($0.key) && !$0.value.isEmpty })
        if let saved = savedHistory, saved.selfID == selfID, saved.open == open, saved.conversations == conversations, saved.messages == rows,
           saved.drafts == drafts, saved.spaces == spaces, saved.folders == folders, saved.draftsDirty == draftsDirty, saved.draftsAt == draftsAt,
           saved.draftSpaces == draftSpaces { return }
        savedHistory = (selfID, conversations, open, rows, drafts, spaces, folders, draftsDirty, draftsAt, draftSpaces)
        history.save(self: selfID, conversations: conversations, open: open, messages: rows, drafts: drafts, spaces: spaces, folders: folders, draftsDirty: draftsDirty, draftsAt: draftsAt,
                     draftSpaces: draftSpaces)
    }
    /// Adds a screen to tell of changes; the function returned removes it.
    public func observe(_ listener: @escaping () -> Void) -> () -> Void {
        let key = UUID()
        observers[key] = listener
        return { [weak self] in self?.observers[key] = nil }
    }
    /// A notice (nothing to repeat by a tap) goes by itself: it lies over the messages, and no pass of the sync may come for long.
    func setError(_ message: String, retry: Bool = false) {
        error = message; errorRetry = retry; notify()
        let mark = UUID(); notice = mark
        guard !retry, !message.isEmpty else { return }
        Task { [weak self, noticeTime] in
            try? await Task.sleep(nanoseconds: UInt64(noticeTime * 1_000_000_000))
            guard let self, self.notice == mark, self.error == message, !self.errorRetry else { return }
            self.error = ""; self.notify()
        }
    }
    /// Attachment URLs can be built once the media origin is known.
    public func notifyMediaReady() { notify() }

    public func refresh(_ change: ChatChange? = nil) {
        revision += 1
        if let change, change.conversation_id == selected?.id, change.message_id != nil, infoOpen { reloadInfo() }
        if let sync { Task { await sync.invalidate(change) } }
    }

    // MARK: Scopes

    func scope(_ conversation: String?) -> OperationScope {
        OperationScope(account: account, mount: mountRevision, socket: runID, conversation: conversation, intent: intentRevision, active: active, foreground: foreground)
    }
    func isCurrent(_ operation: OperationScope) -> Bool { scope(selected?.id) == operation }

    // MARK: Push

    public func setPushToken(_ token: PushToken?) {
        push.token = token
        registerPushIfDue()
    }
    private func registerPushIfDue() {
        guard demo == nil, connected, let token = push.due(socket: runID, features: features) else { return }
        let run = runID
        push.markSent(socket: run, token: token)
        Task { [weak self] in
            do { _ = try await self?.client.request("register_push", token.params, as: EmptyPayload.self) }
            catch { self?.push.forget(socket: run) }
        }
    }
    /// The File Provider token of «Файлы», or nil when they are turned off: the server stops pushing to it at once.
    public func setFilesPushToken(_ token: FilesPushToken?) {
        let previous = filesPush.token
        filesPush.token = token
        if token == nil, let previous, demo == nil, connected {
            filesPush.forget(socket: runID)
            Task { [weak self] in _ = try? await self?.client.request("unregister_push", ["token": previous.token], as: EmptyPayload.self) }
        }
        registerFilesPushIfDue()
    }
    private func registerFilesPushIfDue() {
        guard demo == nil, connected else { return }
        guard let token = filesPush.due(socket: runID, features: features) else {
            // A server that takes no such tokens: the extension keeps asking as before.
            if filesPush.token != nil, !FilesPushToken.enabled(features) { onFilesPushRegistered?(false) }
            return
        }
        let run = runID
        filesPush.markSent(socket: run, token: token)
        Task { [weak self] in
            do {
                _ = try await self?.client.request("register_push", token.params, as: EmptyPayload.self)
                self?.onFilesPushRegistered?(true)
            } catch {
                self?.filesPush.forget(socket: run)
                self?.onFilesPushRegistered?(false)
            }
        }
    }
    private func askPushIfNeeded() {
        guard demo == nil, connected, active, foreground, !askedPush, features.contains("push") else { return }
        askedPush = true
        onPushPermissionWanted?()
    }
}

// MARK: - SyncHost

extension ChatStore: SyncHost {
    public func isActive() -> Bool { active }
    /// `selected` is the chosen chat's row in the list: the same id, without looking for it there.
    public func selectedConversation() -> String? { chosen?.id }
    public func openThreadRoot() -> String? { threadRoot }
    public func keptRows(_ ids: [String]) -> [Conversation] { conversations.filter { ids.contains($0.id) } }
    /// The indicator disappears by itself when the peer goes silent.
    private func scheduleTypingExpiry() {
        typingExpiry?.cancel()
        guard let next = typing.nextExpiry else { return }
        typingExpiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0.05, next.timeIntervalSinceNow) * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            if self.typing.expire(now: Date()) { self.notify() }
            self.scheduleTypingExpiry()
        }
    }
    /// Tells the peer about my typing when the server relays it; a lost signal is not repeated. Suppressed for pending requests.
    func announceTyping(_ conversation: String, _ flag: Bool) {
        guard demo == nil, connected, features.contains("typing") else { return }
        if isRequestStill(conversation) { return }
        Task { [weak self] in _ = try? await self?.client.request("typing", ["conversation_id": conversation, "typing": flag], as: EmptyPayload.self) }
    }
    /// Asks the group who `user` is, once, when no name for them is at hand: «Анна печатает…» instead of «Участник печатает…».
    private func learnTypistName(_ user: String, in conversation: String, run: Int) {
        guard typistNames[user] == nil, !typistLookups.contains(user) else { return }
        if let chat = chosen, chat.id == conversation, chat.isSection, let space = chat.space_id { learnMemberName(user, of: space, in: conversation, run: run); return }
        guard let chat = conversations.first(where: { $0.id == conversation }), chat.isGroup, chat.last_sender_id != user else { return }
        typistLookups.insert(user)
        Task { [weak self] in
            let member = try? await self?.groupMember(conversation, user: user)
            guard let self, run == self.runID else { return }
            guard let name = member?.name, !name.isEmpty else { return }
            self.typistNames[user] = name
            if !self.typists(in: conversation).isEmpty { self.notify() }
        }
    }
    /// The same in a community's channel: by the messages on screen, else among the community's members, whom the server gives only
    /// page by page; past a few pages it stays «Участник».
    private func learnMemberName(_ user: String, of space: String, in conversation: String, run: Int) {
        typistLookups.insert(user)
        if let name = loadedRows.last(where: { $0.sender_id == user })?.sender_name, !name.isEmpty { typistNames[user] = name; return }
        Task { [weak self] in
            var cursor: String?
            for _ in 0..<4 {
                guard let page = try? await self?.spaceMembers(space, cursor: cursor), let self, run == self.runID else { return }
                for member in page.members where !member.name.isEmpty && self.typistNames[member.id] == nil { self.typistNames[member.id] = member.name }
                if self.typistNames[user] != nil {
                    if !self.typists(in: conversation).isEmpty { self.notify() }
                    return
                }
                guard let next = page.next_cursor else { return }
                cursor = next
            }
        }
    }
    func stopTyping() { if let conversation = typing.stopped(now: Date()) { announceTyping(conversation, false) } }
    public func canMarkRead() -> Bool { attended && !messageSearch && !jumpLock && window == nil && readingBottom && selected.map { $0.isRequest || isRequestStill($0.id) } != true }
    public func conversations(_ items: [Conversation]) {
        listsRead += 1
        // Pairx has no channels: their rows stay out.
        // Someone may have read on after the list was asked: how far they have read never goes back.
        let read = Dictionary(conversations.compactMap { row in row.peer_read_id.map { (row.id, $0) } }, uniquingKeysWith: { first, _ in first })
        let listed = withSealedNames(items.filter { $0.kind != "channel" }.map { row in read[row.id].map { ReadState.withCursor(row, .peer, $0) } ?? row })
        // A chat just created or joined may be missing from a list read before it: only a listed chat can be gone.
        let wasListed = chosen.map { open in conversations.contains { $0.id == open.id } } ?? false
        conversations = listed; presence.listed(now: Date()); publishUnread(); checkPendingJump()
        keptListed(listed)
        // As this device knows them: the rest reads the rows, not the server's answer.
        let items = conversations
        settleListed()
        resendKnown()
        reanchorUnread(items)
        mergeDrafts(items)
        scheduleRestrictionEnd()
        syncPins()
        onRead?(Set(items.filter { !UnreadCounter.isUnreadChat($0) }.map(\.id)))
        // The open chat is gone from the list: I was removed from the group or it was deleted, or the dialog was deleted
        // for both or on my other device. Its screen closes, instead of failing to load it again and again.
        if let open = chosen, wasListed, !items.contains(where: { $0.id == open.id }) {
            if open.isProtected { sealedForget(conversation: open.id) }
            if infoOpen { infoOpen = false; closeInfoState() }
            back()
            if open.isGroup { setError(Strings.Store.leftGroup(open.name)) }
            return
        }
        notifyIfShown()
    }
    /// What to show about the peer right now; nothing while the connection is down.
    public func presence(of conversation: Conversation) -> Presence? { state == .connected ? presence.of(conversation) : nil }
    /// The profile switch. The list is reloaded: hiding my presence also hides everyone else's from me.
    public func setPresenceVisible(_ visible: Bool) {
        guard demo == nil, connected, features.contains("presence"), presenceVisible != nil, presenceVisible != visible else { return }
        let run = runID, before = presenceVisible
        presenceVisible = visible; notify()
        Task { [weak self] in
            do {
                _ = try await self?.client.request("presence_visibility", ["visible": visible], as: EmptyPayload.self)
                guard let self, run == self.runID else { return }
                self.presence.reset()
                await self.sync?.invalidate()
            } catch {
                // Switched again since: the later answer decides.
                guard let self, run == self.runID, self.presenceVisible == visible else { return }
                self.presenceVisible = before; self.notify()
            }
        }
    }
    /// The profile switch: hide my name from chat users who are not my friends.
    public func setNameHidden(_ hidden: Bool) {
        guard demo == nil, connected, features.contains("usernames"), nameHidden != nil, nameHidden != hidden else { return }
        let run = runID, before = nameHidden
        nameHidden = hidden; notify()
        Task { [weak self] in
            do { _ = try await self?.client.request("name_visibility", ["hidden": hidden], as: EmptyPayload.self) } catch {
                guard let self, run == self.runID, self.nameHidden == hidden else { return }
                self.nameHidden = before; self.notify()
            }
        }
    }
    public func messages(_ update: ([Message]) -> [Message]) {
        let opening = loading || !historyFresh
        let before = window?.attached ?? messages
        if window == nil { messages = update(before); sectionHistory(opening: opening) } else { window?.attached = update(before) }
        historyFresh = true; checkPendingJump()
        let after = window?.attached ?? messages
        // A protected chat's message that the server no longer has between the ones it gave is gone from the
        // device's archive too (ChatStore+Sealed.swift).
        if sealedArchive != nil, let first = after.first, let last = after.last, let chat = selected, chat.isProtected, threadRoot == nil {
            let now = Set(after.map(\.id))
            let gone = before.filter { $0.sealed != nil && !$0.id.isEmpty && !now.contains($0.id) && !ChatIDs.before($0.id, first.id) && !ChatIDs.before(last.id, $0.id) }
            sealedForget(conversation: chat.id, ids: gone.map(\.id))
        }
        notifyIfShown()
    }
    public func spaces(_ items: [SpaceSummary]?) { applySpaces(items); notifyIfShown() }
    /// The history begins again from its newest page: a part away from it may lack what was missed, and is left.
    public func cursor(_ value: String) { if let window { leaveWindow(window) }; cursor = value; historyGeneration += 1; notifyIfShown() }
    public func purged(conversation: String, user: String, upTo: String) {
        let gone = { (m: Message) in m.conversation_id == conversation && m.sender_id == user && m.service == nil && !ChatIDs.before(upTo, m.id) }
        if pagesOut > 0, conversation == selected?.id { purgedOut.append((user, upTo)) }
        let ids = Set(loadedRows.filter(gone).map(\.id))
        guard !ids.isEmpty else { return }
        ids.forEach(wishGone)
        messages.removeAll(where: gone); window?.attached.removeAll(where: gone)
        if messages.isEmpty { showNewest() }
        onDeleted?(ids)
        if let reply, gone(reply) { self.reply = nil }
        if let editing, gone(editing) { self.editing = nil }
        notify()
    }
    public func messageChanged(id: String, replacement: Message?) {
        let wasLoaded = reply?.id == id && loadedRows.contains { $0.id == id }
        if pagesOut > 0 { amended[id] = .some(replacement) }
        sync?.answered(id, replacement)
        if replacement == nil { wishGone(id) }
        if replacement == nil, let gone = loadedRows.first(where: { $0.id == id }), gone.sealed != nil { sealedForget(conversation: gone.conversation_id, ids: [id]) }
        messages = MessageMerge.applyChange(messages, id: id, replacement: replacement)
        if let part = window { window?.attached = MessageMerge.applyChange(part.attached, id: id, replacement: replacement) }
        if messages.isEmpty { showNewest() }
        if replacement == nil { onDeleted?([id]) }
        // As it is shown: the event's own words may not be. One answered in a part of the history left since is not loaded, and
        // is still answered: only its deletion takes the answer away. One that was loaded and is no longer (another chat's row
        // came under its ID) is answered no more.
        if reply?.id == id { reply = replacement == nil ? nil : loadedRows.first { $0.id == id } ?? (wasLoaded ? nil : reply) }
        if replacement == nil { editsKept[id] = nil }
        if replacement == nil, editing?.id == id { editing = nil }
        // The post under discussion is gone: its comments close with it, back to the chat (the sheet goes). A thread outlives the
        // message it grew from, here as on the server.
        if replacement == nil, id == threadRoot, selected?.sectionKind == "feed", closeThread() { return }
        if replacement == nil { notify() } else { notifyIfShown() }
    }
    public func confirm(keys: Set<String>) {
        let confirmed = pending.filter { keys.contains($0.key) }.map(\.key)
        guard !confirmed.isEmpty else { return }
        pending.removeAll { keys.contains($0.key) }
        confirmed.forEach { uploadsKept[$0] = nil; transferMeters[$0] = nil }
        Task { for key in confirmed { try? await outbox.remove(key: key) } }
        notify()
    }
    /// The open chat takes a live message: not before its first page, but while older pages load to the place it opens at
    /// (`reachBack`) nothing else would bring it.
    private var takesLive: Bool { !loading || reaching }
    /// Updates the list row and, in the open conversation, the history, as the next list and page would.
    /// False when only the server knows the outcome: the conversation is not listed, or it is archived and may return.
    public func received(_ given: Message) -> Bool {
        let message = guardsChats ? protectedChats.taken(given) : given
        if message.service?.call != nil { onCallRecord?() }
        guard let index = conversations.firstIndex(where: { $0.id == message.conversation_id }) else {
            // A community's channel is no row of the list: the open one takes its message into the history (ChatStore+Spaces.swift).
            let open = active && selected?.id == message.conversation_id
            // A thread's message is no news of its chat (ChatStore+Threads.swift): it goes into its open thread or onto its root.
            let inThread = message.thread_id != nil
            guard inThread ? (selected?.isSection == true && open) : sectionReceived(message, open: open, readable: canMarkRead()) else { return false }
            if message.sender_id != selfID { typing.received(conversation: message.conversation_id, user: message.sender_id, typing: false, now: Date()) }
            // What is kept of a channel ends where it was left: until its page comes, a new message would stand after a hole.
            if open, takesLive, !threadReceived(message), historyFresh { joinNewest([message]) }
            if message.sender_id == selfID, let key = message.client_message_id { confirm(keys: [key]) }
            notify()
            return true
        }
        keptArrived(message)
        var conversation = conversations[index]
        let mine = message.sender_id == selfID
        let open = active && selected?.id == conversation.id
        // The person took this call or turned it down: they know of it. The server counts its record as any message, so it is marked read.
        let known = !mine && !open && message.service?.type == "call" && ["hangup", "declined"].contains(message.service?.call?.reason)
            && conversation.unread == 0 && conversation.marked_unread != true
        if known { Task { await readFromNotification(conversation: message.conversation_id, upTo: message.id) } }
        if conversation.is_archived == true, !mine, conversation.is_muted != true {
            // Where the row goes is the server's to say, but the open chat shows the message now: a group's log has
            // already moved past it, and nothing would bring it back until the next full pass.
            if open, takesLive { joinNewest([message]); notify() }
            return false
        }
        if conversation.last_id.map({ ChatIDs.before($0, message.id) }) ?? true {
            // As the server lists it: a service message is worded from `last_service`.
            // One that is nobody's says nothing in the list either.
            let words = message.sealed == nil && message.sealedState == .unverified ? Strings.Push.newMessage : listPreview(message)
            conversation.last_text = message.service == nil ? words : ""; conversation.last_service = message.service
            conversation.last_sealed = message.sealed
            conversation.last_sender_name = message.sender_name; conversation.last_at = message.created_at
            conversation.last_id = message.id; conversation.last_sender_id = message.sender_id; conversation.last_read = false
            // Writing clears my manual unread mark; a message that is read as it arrives is never counted.
            if mine { conversation.marked_unread = false } else if !known, !conversation.is_saved, !(open && canMarkRead()) { conversation.unread += 1 }
            // A mention of me raises the «@» at once, as the next list would: on the row, and on the open group's button.
            if !mine, conversation.isGroup, message.mentions?.contains(where: { $0.user_id == selfID }) == true, !(open && canMarkRead()) {
                conversation.unread_mentions = (conversation.unread_mentions ?? 0) + 1
                if open { mentionQueue.append(message.id) }
            }
            // Set once: every change of the list is laid over and checked whole (`conversations.didSet`).
            var rows = conversations
            rows[index] = conversation
            conversations = ConversationOrder.sorted(rows)
            publishUnread()
        }
        if !mine { typing.received(conversation: conversation.id, user: message.sender_id, typing: false, now: Date()) }
        if open, takesLive { joinNewest([message]) }
        if mine, let key = message.client_message_id { confirm(keys: [key]) }
        notify()
        return true
    }
    public func markedRead(conversation: String, message: String) {
        sectionMarkedRead(conversation, message)
        // Read part of the way: what is still unread among the loaded messages; the next list refresh has the exact count.
        let open = conversation == selected?.id
        let newer = open ? unread(after: message, in: conversation) : 0
        conversations = conversations.map { c in
            guard c.id == conversation else { return c }
            var copy = ReadState.withCursor(c, .mine, message); copy.unread = min(c.unread, newer)
            // Mentions read on the way are no longer where the «@» button goes.
            if open, c.isGroup {
                mentionQueue.removeAll { !ChatIDs.before(message, $0) }
                copy.unread_mentions = min(c.unread_mentions ?? 0, mentionQueue.count)
            }
            return copy
        }
        publishUnread(); notify()
    }
    /// Others' loaded messages after `cursor` in the open chat. While not all after it are loaded (ChatStore+Window.swift), the
    /// count of the row without those read on the way: from the row's mark to `cursor`.
    func unread(after cursor: String, in conversation: String) -> Int {
        let newest = window?.attached ?? messages
        let others = { (rows: [Message]) in rows.filter { $0.conversation_id == conversation && $0.sender_id != self.selfID } }
        if window != nil || unreadAway, let first = newest.first?.id, ChatIDs.before(cursor, first),
           let row = conversations.first(where: { $0.id == conversation }) ?? chosen.flatMap({ $0.isSection && $0.id == conversation ? $0 : nil }) {
            let read = others(messages).filter { m in !ChatIDs.before(cursor, m.id) && (row.read_id.map { ChatIDs.before($0, m.id) } ?? true) }.count
            return max(0, row.unread - read)
        }
        return others(newest).filter { ChatIDs.before(cursor, $0.id) }.count
    }
    public func synced() {
        let caughtUp = catchingUp
        // Why a step was refused is said a while longer: the pass that reads what the server has instead ends in a moment.
        if stepError == nil || error != stepError?.text { error = ""; errorRetry = false }
        catchingUp = false; resetSyncRetry()
        // A chat may have turned protected: what was wanted there moves into the archive.
        keepWishes()
        defer { sendWishes(anew: caughtUp) }
        // A pass ended: whatever it read of the open chat is what the server has, also when it came as a log.
        if connected, selected != nil { historyFresh = true }
        // A chat left scrolled up far from its bottom: the pages up to that place are loaded before it is shown.
        if reaching || reachBack() { notify(); return }
        loading = false; checkPendingJump(); notifyIfShown()
        readAhead()
    }
    /// The page may go before the list when the row says of the chat what the page is to be shown by. A group just made here, whose
    /// log no list has told of yet, and a chat found protected only now wait for the list.
    public func showsAhead(_ page: MessagePage, logged: Bool) -> Bool {
        guard demo == nil, connected, protectedChats.ready, let chat = selected else { return false }
        guard chat.isSection || conversations.contains(where: { $0.id == chat.id }), chat.isGroup == logged else { return false }
        return chat.isProtected || !page.messages.contains { $0.sealed != nil }
    }
    /// The history is there, the list is not: the chat opens (as in `synced`), and the pass goes on.
    public func shownAhead() {
        if reaching || reachBack() { notify(); return }
        loading = false; checkPendingJump(); notify()
    }
    /// I lost the open channel or thread, or it was deleted: what is kept of it goes, and the screen waits for the list or its community to say why.
    public func historyRefused() -> Bool {
        guard let chat = selected, chat.isSection else { return false }
        let root = threadRoot, scope = ReadingMarks.scope(conversation: chat.id, thread: root)
        history.forgetChannels { root == nil ? $0.conversation == chat.id : $0.scope == scope }
        // No list has a channel: its community says whether it is still there, and closes it if not (ChatStore+Spaces.swift).
        if root == nil, let space = chat.space_id { Task { [weak self] in await self?.reloadSpace(space) } }
        messages = []; cursor = ""; restartHistory()
        // Loading either way: with a failed pass it is `nothingLoaded`.
        historyFresh = false; loading = !catchingUp
        notify()
        return true
    }
    /// A pass did not finish: this is not an error to show. The title says «Обновление…» if it lasts,
    /// and the pass is retried (ChatStore+Connection.swift); a lost socket reconnects and runs a full pass.
    public func failed(_ message: String) { loading = false; catchingUp = true; retrySyncLater(); notify() }
}

extension ChatStore {
    /// Whose profile a `profile` change is about: the account of that personal chat's person, as the list knows it.
    nonisolated static func profileAccount(_ change: ChatChange, in conversations: [Conversation]) -> String? {
        guard change.event == "profile", let id = change.conversation_id,
              let account = conversations.first(where: { $0.id == id && !$0.isShared })?.mobile_account_id, !account.isEmpty else { return nil }
        return account
    }
}

public extension Notification.Name {
    /// A person's name or photo changed (realtime/src/profiles.rs); `userInfo["account"]` is their account. Whatever
    /// keeps their photo reads it again.
    static let pairxProfileChanged = Notification.Name("pairx.profileChanged")
    /// Contacts or personal names/notes changed on this or another device (`Changed.event == "contacts"`).
    static let pairxContactsChanged = Notification.Name("pairx.contactsChanged")
}

extension ChatStore {
    /// A list read while the accounts service could not be asked has no contact flag for the personal chats: the last
    /// one known stays, so that a chat does not leave the folders of contacts and back with every such answer.
    func keepFriendship(_ old: [Conversation]) {
        guard conversations.contains(where: { $0.isContact == nil && !$0.isShared && !$0.is_saved }) else { return }
        var known: [String: Bool] = [:]
        for c in old { if let contact = c.isContact { known[c.id] = contact } }
        guard conversations.contains(where: { $0.isContact == nil && known[$0.id] != nil }) else { return }
        conversations = conversations.map { c in
            guard c.isContact == nil, let contact = known[c.id] else { return c }
            var copy = c; copy.is_contact = contact; copy.is_friend = contact; return copy
        }
    }
}
