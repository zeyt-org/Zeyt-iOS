import UIKit
import AVFoundation
import Combine
import QuickLook
import SwiftUI

/// Hosts Oplexx's UIKit presentation while Pairx remains the owner of chat data.
final class PairxChatController: UIViewController, UITableViewDataSource, UITableViewDelegate, ChatInputToolbarDelegate, AttachmentKeyboardDelegate {
    var onAction: (([String: String]) -> Void)?
    /// Where the reader left a chat (chat, thread, topmost message or nil at the bottom, its offset); the store keeps it
    /// across launches (ReadingMarks).
    var onReadingPosition: ((_ conversation: String, _ thread: String?, _ message: String?, _ offset: Double) -> Void)?
    /// A chat's messages for its preview held on its row (ChatPeek.swift): what the device keeps, and the server's
    /// latest pages (back to the first unread message); `peekPage` gives what stops them. Set by the host, which has the store.
    var peekMessages: ((String) -> [PairxMessage])?
    var peekPage: ((String, @escaping ([PairxMessage]) -> Void) -> () -> Void)?
    /// The preview on screen, and what lets its hold begin only over a chat's row.
    var peek: ChatPeekController?
    var chatPeekRules: NSObject?
    let table = UITableView(frame: .zero, style: .plain)
    let collection = ChatCollectionViewController()
    let composer = ChatInputToolbar()
    /// Group members suggested for the «@» being typed, and the names picked so far (text → member id).
    let mentionPanel = MentionSuggestionsView()
    /// Bots (Bots/PairxChatController+Bots.swift): inline results, a bot's commands, «Начать», live drafts, the consent asked.
    let botPanel = BotInlinePanel()
    let commandsPanel = BotCommandsPanel()
    let startBar = BotStartBar()
    let botDraftView = BotDraftBubbleView()
    var consentShown: String?
    let botReplyKeyboard = BotReplyKeyboardView()
    /// The bot keyboard shown in place of the system one, and the message whose keyboard was last offered.
    var botKeyboardOn = false
    /// The system keyboard is up: the bot's panel steps aside for it.
    var botSystemKeyboardUp = false
    var botKeyboardSeen: String?
    /// The one-time keyboard last folded after a press: folded once, then the person decides.
    var botKeyboardFolded: String?
    /// Messages whose callback button waits for the bot's answer.
    var botCallbacksWaiting = Set<Int>()
    /// «/» pressed over other text: the commands open over it, for as long as that text stays as it was.
    var commandsMenuFor: String?
    var mentionTokens: [String: String] = [:]
    var mentionRange: NSRange?
    private var attachmentKeyboard: AttachmentKeyboardView?
    private var attachMenu: AttachMenuController?
    /// The «+» sheet from iOS 26 (AttachSheetController), kept untyped for the older systems.
    private weak var attachSheet: UIViewController?
    /// The sticker panel while it stands in for the keyboard, and an emoji's stickers over the composer (PairxChatController+Stickers.swift).
    var stickerPanel: StickerPanelView?
    let stickerSuggestions = StickerSuggestionsView()
    private var attachmentContext: (account: String, conversation: String)?
    let nav = UINavigationBar()
    /// The photo and the name over the messages, as in Messages (ChatHeaderView); the bar keeps back and call.
    let header = ChatHeaderView()
    private let connectionTitle = ChatConnectionTitleView()
    let topEdgeBlur = ChatEdgeBlurView(edge: .top)
    private(set) var hasFloatingChrome = false
    let status = PairxChatStatusLabel()
    /// Under the line in an open chat, where messages pass behind it.
    private let statusPlate = PairxChatStatusLabel.plate()
    private(set) var snapshot: ChatViewState? { didSet { ChatFolderSettings.shared.update(snapshot, from: self) } }
    /// Block observers of this controller. One is made for every conversation opened: without removal each left its own
    /// behind for the life of the app.
    private var observers: [NSObjectProtocol] = []
    deinit {
        watchPollTimer?.invalidate()
        observers.forEach(NotificationCenter.default.removeObserver)
    }
    /// The messages being forwarded, in the chat's order, while the chat picker shows.
    var forwarding: [Int]? {
        didSet {
            if forwarding == nil { replyPick = nil }
            if forwarding != oldValue { forwardOrder = [] }
            if (forwarding == nil) != (oldValue == nil) { forwardingChanged() }
        }
    }
    private(set) lazy var pickerSwipe = PickerSwipe(on: view) { [weak self] in self?.cancelForwarding() }
    /// The picker's rows as it opened (PickerOrder): a chat a new message moves up stays where the person saw it.
    var forwardOrder: [String] = []
    /// «Переслать в…»: the words the chats to pick from are narrowed to (PairxChatController+List.swift).
    var forwardQuery = ""
    lazy var forwardSearch: UISearchBar = {
        let bar = UISearchBar()
        bar.searchBarStyle = .minimal
        bar.placeholder = Strings.Chat.forwardSearch
        bar.autocorrectionType = .no
        bar.delegate = self
        bar.sizeToFit()
        return bar
    }()
    /// The picker answers the message in the chat picked rather than forwarding it (PairxChatController+Quotes.swift).
    var replyPick: ReplyPick?
    /// The bar that takes the composer's place while messages are selected (PairxChatController+Selection.swift).
    let selectionBar = ChatSelectionBar()
    let messageRequestBar = MessageRequestBar()
    let keyHoldBar = KeyHoldBar()
    var selecting: Bool { collection.isSelectionMode }
    // List (PairxChatController+List.swift).
    /// Stories (UI/Stories/ChatHostController+Stories.swift): rings on photos, the bar folded into the list title.
    var storyRing: ((_ user: String) -> StoryRing?)?
    var onStoryAvatar: ((_ user: String) -> Void)?
    /// Who of the group has read my message, as faces: asked as its menu opens (`seenAction`).
    var loadReaders: ((_ messageID: String) async throws -> [ReactionFace])?
    /// The same as last answered, at once.
    var knownReaders: ((_ messageID: String) -> [ReactionFace]?)?
    /// The store recordings go to: their chat is taken at the tap (`prepareSend`), and they reach it wherever the person
    /// has gone by the time they are ready.
    weak var recordings: ChatStore?
    /// Sends what was ticked in the gallery panel at once; false when nothing may go now, and the panel keeps its ticks.
    var sendPicked: (([String], String) -> Bool)?
    /// Opens the review screen on photos picked in the «+» sheet, with the caption written there.
    var reviewPicked: (([String], String) -> Void)?
    /// A screen of the «+» sheet: its way back to the photos, and the sheet's closing with what runs after it.
    var attachPage: ((AttachPage, @escaping () -> Void, @escaping ((() -> Void)?) -> Void) -> UIViewController?)?
    let storiesTitle = StoriesTitleView()
    private(set) var storiesTitleShown = false
    /// The stories strip over the search field: hidden until the list is pulled down, open until the list is
    /// scrolled again (UI/Stories/ChatHostController+Stories.swift).
    let storiesHost = UIView()
    weak var storiesStrip: StoriesBarView?
    var storiesExpanded = false
    /// The pull of the list opens the stories; the list's own refresh waits here meanwhile.
    var keptRefresh: UIRefreshControl?
    var listUI = ChatListUIState()
    /// The archive taken back with a swipe from the left edge, as a chat is (PairxChatController+ArchiveSwipe.swift).
    let archiveEdge = UIPanGestureRecognizer()
    var archiveSwipe: ArchiveSwipe?
    /// The catalog's part of the search (PairxChatController+List.swift), and where its results open.
    var catalogSearch: Task<Void, Never>?
    var onCatalog: ((_ app: CatalogApp?, _ query: String) -> Void)?
    var listSections: [ChatListSection] = []
    var presentations: [String: ConversationData] = [:]
    let folderTabs = ChatFolderTabsView()
    var folderTabsVisible = false
    let listSearchBar = ChatListSearchBar()
    var listHeaderVisible = false
    /// The archive and folder the list showed last: a change of them reloads instead of animating (rebuildList).
    var listContext = ""
    /// The pull has gone far enough to bring a hidden archive out on release (PairxChatController+List.swift).
    var archivePullArmed = false
    /// How far the next rebuild moves the list's offset: a hidden archive row coming in or going out above the chats
    /// without moving them on screen.
    var archiveShift: CGFloat = 0
    let searchEmpty = ChatSearchEmptyView()
    let editBar = ChatListEditBar()
    weak var foldersController: ChatFoldersController?
    // Conversation chrome (PairxChatController+ChatSearch.swift).
    let chatSearchBar = ChatListSearchBar(showsBrowser: false)
    let chatSearchPanel = ChatSearchResultsPanel()
    var chatSearchActive = false
    var chatSearchIndex: Int?
    var chatSearchQuery = ""
    var chatSearchList = false
    var chatSearchPendingOlder = false
    /// A jump was asked of the store and may still load its page; the one asked for meanwhile (`jump`).
    var jumpAsked = false
    var waitingJump: (action: String, id: String)?
    let jumpButton = ChatJumpToBottomButton()
    let mentionButton = ChatJumpToBottomButton(symbol: "at")
    /// The chat's pinned message under the header.
    let pinnedBar = ChatPinnedBar()
    /// Join requests waiting, for those who decide them, above the pinned message.
    let requestsBar = ChatPinnedBar()
    /// Which of several pins the bar shows (0 the newest) in which chat; a tap moves to the next older.
    var pinIndex = 0
    var pinChat = ""
    /// Whether the bars under the header belong to the chat that was already on screen (`setTopBar`).
    var topBarsMove = false
    /// A video chat running in the open group.
    let callBar = ChatCallBar()
    /// A Watch Together room running in the open chat/group.
    let watchBar = ChatWatchBar()
    private var watchCheckedChatID: String?
    private var watchPollTimer: Timer?
    /// A community's chats over one of them, and, once, what it is.
    let channelStrip = ChatChannelStrip()
    /// A post's comments in a system sheet over its announcements (ChatHostController.showComments): no
    /// back button, channel strip or bars of the chat; «Комментарии · N» and a close button instead.
    var inSheet = false
    /// The conversation shows its header in the system bar of the navigation controller it is the first page of: the pages pushed over it — the profile, the group, the media — share that one bar, so its
    /// buttons flow into theirs and back as the system's own pages do. The list and the comments sheet keep their own bar.
    var systemBar = false
    /// The screen whose bar item the header goes into instead of this controller's own: the list under the stack over the
    /// tabs puts its buttons into that stack's bar (ChatHostController.claimRootBar), so they flow into a chat's and a
    /// page's and back, all of them in one bar.
    weak var barOwner: UIViewController?
    private var barItem: UINavigationItem { (barOwner ?? self).navigationItem }
    /// The header put into the bar again: another tab had it.
    func reclaimBar() {
        claiming = true
        lastNavigationState = nil; renderCurrent()
        claiming = false
    }
    /// The chats are coming to the front (reclaimBar): the bar is theirs though the list is not in the window yet.
    private var claiming = false
    /// The list may write into the stack's bar: its tab is in front, or coming to the front.
    private var ownsBar: Bool { barOwner == nil || claiming || ChatRuntime.shared.frontTab == "chat" }
    /// In a stack of another tab (a friend's page in the profile, ChatHostController.openChat(in:)): the system's own back
    /// button, which the swipe back follows, in place of the chat's own; told when it is left and when it is in front again.
    var systemBack = false
    var onLeftStack: (() -> Void)?
    var onBackInFront: (() -> Void)?
    private var navHeight: NSLayoutConstraint?
    /// The status line stands under the bar, and under the chat's photo and name when they hang from it (`layoutHeader`).
    private var statusTop: NSLayoutConstraint?
    /// The field was tapped in the sheet at half height: the sheet goes to full, the keyboard has its room.
    var onExpand: (() -> Void)?
    private let sheetTitle = ChatSheetTitleView()
    let stripHint = PaddedHintLabel()
    var chatNearBottom = true
    let rowSwipe = ChatRowSwipe()
    weak var linkedPager: UIScrollView?
    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var recordingTimer: Timer?
    /// The recorder's meter, sampled while recording: the waveform of the bubble that appears on release.
    private var recordingMeter: Timer?
    private var recordingContext: (account: String, conversation: String)?
    /// What has been recorded, in pieces split by pauses (VoiceDraft); `recorder` writes the next piece.
    private var voiceDraft: VoiceDraft?
    /// A pause being read or a trim being written: «Продолжить запись» waits for it, «Отправить» sends after it.
    private var voiceDraftWork: Task<Void, Never>?
    /// The longest voice message, whatever its pauses.
    private static let voiceLimit: TimeInterval = 120
    private var mediaTask: Task<Void, Never>?
    /// The file a tap asked to open, still downloading: it opens when it comes, unless another was asked for since.
    private var pendingFile: URL?
    private var photoViewer: PhotoViewerController?
    /// Round video messages: recording, the flight of a sent one and the floating player.
    private(set) lazy var videoCircles = ChatVideoCircles(owner: self)
    private var lastHighlight = ""
    private var lastHighlightRevision = 0
    private(set) var searching = false
    private var updating = false
    private var draftRevision = 0
    private var composerBottom: NSLayoutConstraint?
    /// The keyboard was up when a message's menu opened, and comes back with the chat (onContextMenuWillDismiss).
    private var menuTookKeyboard = false
    private var lastNavigationState: NavigationRenderState?
    private var lastListState: ListRenderState?
    private var lastMessageState: MessageRenderState?
    /// The voice messages as last registered with the player: under which name, and which registration it was.
    private var voiceQueue: (title: String, revision: Int)?
    /// Each message as the list last drew it, by id: only one that changed is made again (updates only the
    /// items that changed; every message was converted on every update before, typing and presence included).
    private var presented: [String: (source: PairxMessage, notes: Bool, data: MessageData)] = [:]
    private var presentedRevision = 0
    /// The same for the chats' rows: every change of the store brings every chat here, and nearly all are as they were.
    private var presentedChats: [String: (source: PairxConversation, data: ConversationData)] = [:]
    /// The list under an open chat changed while it was hidden: it is built when it shows (forwarding, the chat's search).
    private var listStale = false
    /// The host kept its changes from the list while a chat covered it (ChatHostController.applyList): the rows are
    /// reloaded with the next state, not moved in sight.
    func listWasCovered() { listStale = true }
    /// The open chat's bubbles as last shown, and those of messages I deleted held out of the list until the server
    /// takes them out (`retract`).
    private var chatSource: [MessageData] = []
    private var retracting = Set<Int>()
    private var lastDrafts: [String: String] = [:]
    private var lastUnsent: [String: String] = [:]
    private var lastComposerState: ComposerRenderState?
    private lazy var voiceOverlay = PairxVoiceOverlay(owner: self)
    /// The room the playing bar takes over the chat list, under its header; none in a chat, where it is a top bar.
    var listPlayerRoom: CGFloat {
        let inConversation = snapshot?.selected != nil && forwarding == nil
        return inConversation || voiceOverlay.view.isHidden ? 0 : PairxVoiceOverlay.barHeight + 8
    }
    /// Over the list the bar stands under the search field and folder tabs, next to the rows, as in a chat.
    func placeListPlayer(top: CGFloat) {
        guard listPlayerRoom > 0 else { return }
        voiceOverlay.view.frame = CGRect(x: 12, y: top, width: view.bounds.width - 24, height: PairxVoiceOverlay.barHeight)
    }
    /// The middle of an empty conversation (ChatEmptyStateView).
    private let emptyState = ChatEmptyStateView()
    private var lostConnection = false

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        leavesStack = false
        syncSystemBar(animated: animated)
        // Photos show under the clock (setSoftTopEdge): by itself it turns light over a dark one, as in Messages.
        if #available(iOS 26.0, *), snapshot?.selected != nil, !inSheet { StatusBarOwner.take(self) }
    }
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        StatusBarOwner.give(self)
        leavesStack = isMovingFromParent
    }
    /// On its way out of the stack: the bar's height is the next page's already, and the place read must not move with it.
    private var leavesStack = false
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        onBackInFront?()
        // The «+» sheet's photos, read once the chat has settled, so its first opening has them.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            if self?.view.window != nil { AttachLibrary.refresh() }
        }
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent { onLeftStack?() }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // The panels in place of the keyboard take its height (SystemKeyboardHeight); while one is up it is not the system's.
        SystemKeyboardHeight.watch { [weak self] in self.map { $0.stickerPanel != nil || $0.attachmentKeyboard != nil } ?? false }
        SystemKeyboardHeight.start()
        table.dataSource = self; table.delegate = self
        table.separatorStyle = .none
        table.register(ChatListCell.self, forCellReuseIdentifier: ChatListCell.reuseId)
        table.rowHeight = ChatListCell.rowHeight
        table.keyboardDismissMode = .interactive
        // The table starts below our own navigation bar; do not add UIKit insets again.
        table.contentInsetAdjustmentBehavior = .never
        table.sectionHeaderTopPadding = 0
        table.refreshControl = PairxRefreshControl()
        table.refreshControl?.addTarget(self, action: #selector(refresh), for: .valueChanged)
        composer.delegate = self
        composer.onPlusHold = { [weak self] gesture in self?.plusHeld(gesture) }
        composer.onPlusDown = { AttachLibrary.refresh() }
        composer.onBannerDismiss = { [weak self] in self?.emit("cancelComposer") }
        composer.onURLPreviewDismiss = { [weak self] _ in self?.emit("closeLink") }
        composer.onAlbumRemove = { [weak self] key in self?.emit("removeAlbumItem", id: key) }
        // A pasted picture waits in the composer as a photo picked from the gallery would, for a caption and «Отправить».
        composer.onPasteImage = { [weak self] image in
            Task.detached(priority: .userInitiated) {
                guard let jpeg = PhotoPreparer.jpeg(image) else { return }
                await MainActor.run { self?.emit("photoData", text: jpeg.base64EncodedString()) }
            }
        }
        composer.onHoldHint = { [weak self] text in self?.photoNotice(text, "hand.tap") }
        status.font = .preferredFont(forTextStyle: .footnote); status.adjustsFontForContentSizeCategory = true
        // An error is read whole, on the largest text too: its end is often what matters («10 МБ»).
        status.numberOfLines = 0
        status.textAlignment = .center
        status.isUserInteractionEnabled = true
        status.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(refresh)))
        addChild(collection); view.addSubview(collection.view); collection.didMove(toParent: self)
        // Content (messages, list) → edge effect → floating controls.
        view.addSubview(table)
        view.addSubview(emptyState)
        emptyState.onAction = { [weak self] in
            guard let self else { return }
            self.view.endEditing(true)
            if self.emptyState.kind == .offline { self.refresh() } else { self.emit("newChat") }
        }
        topEdgeBlur.isHidden = true
        view.addSubview(topEdgeBlur)
        // Folder tabs and the list search bar are frame-driven by the list offset.
        // The header over the messages and their top fade, under the bars that drop from it.
        header.isHidden = true
        view.addSubview(header)
        statusPlate.isHidden = true
        for v in [folderTabs, listSearchBar, nav, statusPlate, status, channelStrip, stripHint, requestsBar, pinnedBar, callBar, watchBar, composer, chatSearchPanel, selectionBar, messageRequestBar, keyHoldBar, jumpButton, mentionButton, chatSearchBar, editBar] { view.addSubview(v) }
        if #available(iOS 26.0, *) {
            // The soft edge covers the messages behind these.
            for part in [header, channelStrip] as [UIView] { collection.extendTopEdge(under: part) }
            // The bars are not in it: over a dark photo it turned their glass grey in a light chat, with white words on it.
            // Their own backing keeps the messages from reading through the glass.
            for bar in [requestsBar, pinnedBar, callBar, watchBar, voiceOverlay.view] {
                let backing = UIView(frame: bar.bounds)
                backing.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                backing.isUserInteractionEnabled = false
                backing.backgroundColor = .appBackground.withAlphaComponent(0.9)
                backing.cornerConfiguration = .capsule()
                bar.insertSubview(backing, at: 0)
            }
        }
        // Over the navigation bar: the circles fly out of the title's capsule (layoutListHeader).
        view.insertSubview(storiesHost, aboveSubview: nav)
        for v in [nav, status, table, composer, chatSearchPanel, selectionBar, messageRequestBar, keyHoldBar, collection.view!] { v.translatesAutoresizingMaskIntoConstraints = false }
        setUpList()
        setUpConversationChrome()
        composerBottom = composer.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor)
        let navHeight = nav.heightAnchor.constraint(equalToConstant: systemBar ? 0 : 44)
        self.navHeight = navHeight
        let statusTop = status.topAnchor.constraint(equalTo: nav.bottomAnchor)
        self.statusTop = statusTop
        if systemBar { nav.isHidden = true }
        NSLayoutConstraint.activate([
            navHeight,
            // Below the sheet's grabber in the comments sheet.
            nav.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: inSheet ? 10 : 0), nav.leadingAnchor.constraint(equalTo: view.leadingAnchor), nav.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusTop, status.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 26), status.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -26),
            table.topAnchor.constraint(equalTo: view.topAnchor), table.leadingAnchor.constraint(equalTo: view.leadingAnchor), table.trailingAnchor.constraint(equalTo: view.trailingAnchor), table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            composer.leadingAnchor.constraint(equalTo: view.leadingAnchor), composer.trailingAnchor.constraint(equalTo: view.trailingAnchor), composerBottom!,
            chatSearchPanel.leadingAnchor.constraint(equalTo: view.leadingAnchor), chatSearchPanel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            chatSearchPanel.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor), chatSearchPanel.heightAnchor.constraint(equalToConstant: ChatSearchResultsPanel.height),
            selectionBar.leadingAnchor.constraint(equalTo: view.leadingAnchor), selectionBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            selectionBar.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor), selectionBar.heightAnchor.constraint(equalToConstant: 60),
            messageRequestBar.leadingAnchor.constraint(equalTo: view.leadingAnchor), messageRequestBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            messageRequestBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            keyHoldBar.leadingAnchor.constraint(equalTo: view.leadingAnchor), keyHoldBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            keyHoldBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            // Messages scroll underneath the glass; insets keep resting content
            // clear of the controls without clipping the blur's source content.
            collection.view.topAnchor.constraint(equalTo: view.topAnchor), collection.view.leadingAnchor.constraint(equalTo: view.leadingAnchor), collection.view.trailingAnchor.constraint(equalTo: view.trailingAnchor), collection.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        table.contentInset.bottom = Self.tabBarInset
        setUpSelection()
        collection.actions.onJumpToMessage = { [weak self] id in
            // The line where protection begins is no message: it opens what protection means (ProtectedChatSheet.swift).
            if String(id) == Message.protectedStartID { self?.showProtectedInfo(); return }
            if Message.isKeyChangeID(String(id)) { self?.showSafetyCode(); return }
            self?.jump("jump", id: String(id))
        }
        collection.onReadingPlaceForgotten = { [weak self] in self?.emit("stopReaching") }
        collection.actions.onViaTap = { [weak self] bot in self?.emit("openBot", text: bot) }
        collection.actions.onBotButton = { [weak self] id, row, column in self?.pressBotButton(id, row, column) }
        collection.actions.onOpenElsewhere = { [weak self] chat, id in self?.emit("openElsewhere", id: String(id), text: String(chat)) }
        // A call record's button calls back, as the header's call button does.
        collection.actions.onCallBack = { [weak self] _, _, _, video in self?.emit("call", text: video ? "video" : "audio") }
        pinnedBar.isHidden = true
        requestsBar.isHidden = true
        requestsBar.onTap = { [weak self] in self?.emit("joinRequests") }
        pinnedBar.onTap = { [weak self] in
            guard let self, let id = self.pinnedBar.messageID else { return }
            self.jump("jump", id: id)
            // The next tap goes to the next older pin, around to the newest.
            let count = max(self.snapshot?.pins.count ?? 1, 1)
            self.pinIndex = (self.pinIndex + 1) % count
            self.renderCurrent()
        }
        pinnedBar.onList = { [weak self] in self?.emit("pinnedList") }
        pinnedBar.onUnpin = { [weak self] in self?.whenFree { [weak self] in self?.confirmUnpin() } }
        callBar.isHidden = true
        callBar.onTap = { [weak self] in self?.emit("videoChat") }
        watchBar.isHidden = true
        watchBar.onTap = { [weak self] in
            guard let chat = self?.snapshot?.selected else { return }
            BrowserRuntime.shared.joinOrStartWatchRoom(conversationID: chat.id, conversationTitle: chat.name)
        }
        watchBar.onClose = { [weak self] in self?.confirmLeaveWatchRoom() }
        channelStrip.isHidden = true
        channelStrip.onSelect = { [weak self] id in self?.emit("openSection", id: id) }
        stripHint.isHidden = true
        stripHint.onTap = { [weak self] in ChatChannelStrip.hintSeen = true; self?.stripHint.isHidden = true; self?.view.setNeedsLayout() }
        observers.append(NotificationCenter.default.addObserver(forName: .pairxGroupCallsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let value = self?.snapshot { self?.updateCallBar(value) } }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .pairxWatchStatusChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let value = self?.snapshot { self?.updateWatchBar(value) } }
        })
        // A voice message is recorded only while the person is here: leaving the app (a notification, Control Centre,
        // another app, the lock button) or a call stops the microphone, and the recording waits to be sent or deleted.
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pauseRecording() }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.returnedToApp() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let began = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init) == .began
            MainActor.assumeIsolated { if began { self?.pauseRecording() } }
        })
        // A voice message the device could not recognise (TranscriptionService): said where the chat is open.
        for name in [TranscriptionService.didFail, TranscriptionService.notice] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let text = note.object as? String
                MainActor.assumeIsolated {
                    guard let self, let text, self.snapshot?.selected != nil, self.viewIfLoaded?.window != nil else { return }
                    self.photoNotice(text, "waveform")
                }
            })
        }
        // The first voice message transcribed: the enhanced model is offered by the chat it was asked in.
        observers.append(NotificationCenter.default.addObserver(forName: TranscriptionService.offerModel, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.offerSpeechModel() }
        })
        // Writing in the comments sheet at half height: the sheet goes to full first, the keyboard has its room.
        composer.onBeginEditing = { [weak self] in if self?.inSheet == true { self?.onExpand?() } }
        // Comments are words only: the field alone, no «+», microphone or stickers.
        composer.textOnly = inSheet
        // A colour someone chose for their avatar arrived (AvatarColors): the rows and the open chat's header redraw.
        observers.append(NotificationCenter.default.addObserver(forName: AvatarColors.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.viewIfLoaded != nil else { return }
                self.table.reloadData()
                self.renderCurrent()
            }
        })
        // The list follows the text size setting while the app runs, as the chat's bubbles (ChatListCell.scale). Each
        // controller compares its own rows: the scale is shared, and the first to hear of the change makes it.
        observers.append(NotificationCenter.default.addObserver(forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                ChatListCell.refreshScale()
                guard let self, self.table.rowHeight != ChatListCell.rowHeight else { return }
                self.table.rowHeight = ChatListCell.rowHeight
                self.table.reloadData()
            }
        })
        // A call's record is not answered, as other service messages.
        keyHoldBar.isHidden = true
        keyHoldBar.onCompare = { [weak self] in self?.showSafetyCode() }
        keyHoldBar.onGoOn = { [weak self] in self?.askToGoOn() }
        messageRequestBar.isHidden = true
        messageRequestBar.onAccept = { [weak self] in
            guard let id = self?.snapshot?.selected?.id else { return }
            self?.emit("requestAccept", id: id)
        }
        messageRequestBar.onDelete = { [weak self] in
            guard let self, let selected = self.snapshot?.selected else { return }
            let alert = UIAlertController(title: Strings.Chat.requestDeleteTitle, message: Strings.Chat.requestDeleteNote, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
            alert.addAction(UIAlertAction(title: Strings.Chat.requestDelete, style: .destructive) { [weak self] _ in
                self?.emit("requestDecline", id: selected.id, text: "delete")
            })
            self.whenFree { [weak self] in self?.present(alert, animated: true) }
        }
        messageRequestBar.onBlock = { [weak self] in
            guard let self, let selected = self.snapshot?.selected else { return }
            let alert = UIAlertController(title: Strings.Chat.requestBlockTitle(selected.name), message: Strings.Chat.requestBlockNote(selected.name), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
            alert.addAction(UIAlertAction(title: Strings.Chat.requestBlock, style: .destructive) { [weak self] _ in
                self?.emit("requestDecline", id: selected.id, text: "block")
            })
            self.whenFree { [weak self] in self?.present(alert, animated: true) }
        }
        collection.actions.onReply = { [weak self] m in if self?.canWrite == true, (m as? MessageData)?.call == nil { self?.emit("reply", id: String(m.id)) } }
        collection.actions.canReply = { [weak self] m in self?.canWrite == true && (m as? MessageData)?.call == nil }
        collection.actions.onReactionTap = { [weak self] id, emoji in self?.react(id, emoji) }
        collection.actions.onReactionHold = { [weak self] id, emoji in
            guard let self, id > 0, self.snapshot?.reactorsSupported == true, self.snapshot?.selected?.isGroup == true else { return false }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self.emit("reactors", id: String(id), text: emoji)
            return true
        }
        collection.actions.onOpenEmojiPicker = { [weak self] id in self?.whenFree { [weak self] in self?.openEmojiPicker(id) } }
        collection.actions.onDoubleTap = { [weak self] id in
            guard let self else { return }
            // A double tap toggles the reaction chosen in «Поведение» (❤️ until chosen); a server that takes only the
            // basic set gets ❤️ for one outside it. Only putting it flies.
            let chosen = DoubleTapReaction.emoji()
            let emoji = self.collection.moreReactions || EmojiCatalog.basic.contains(chosen) ? chosen : DoubleTapReaction.standard
            let mine = self.snapshot?.messages.first { $0.id == String(id) }?.reactions?.contains { $0.emoji == emoji && $0.me } ?? false
            if !mine, self.snapshot?.selected?.may_react == false { return }
            if !mine { EmojiRecents.used(emoji); ChatReactionBurst.expect(emoji, message: id) }
            self.emit("react", id: String(id), text: emoji)
        }
        collection.actions.onPollVote = { [weak self] id, options in
            if self?.snapshot?.selected?.may_vote == false, let why = self?.snapshot?.selected?.barred { self?.photoNotice(why, "exclamationmark.circle"); return }
            self?.emit("vote", id: String(id), text: options.map(String.init).joined(separator: ","))
        }
        collection.actions.onPollResults = { [weak self] id in self?.emit("pollResults", id: String(id)) }
        collection.actions.onAppOpen = { [weak self] id in self?.emit("openApp", id: String(id)) }
        // A story in a message plays in the viewer while the reader may see it.
        collection.actions.onStickerTap = { [weak self] sticker in self?.showStickerSet(of: sticker) }
        collection.actions.onThreadTap = { [weak self] root in self?.emit("threadOpen", id: String(root)) }
        collection.actions.onInviteAnswer = { [weak self] id, join in self?.emit("inviteAnswer", id: String(id), text: join ? "join" : "decline") }
        collection.actions.onInviteOpen = { [weak self] invite in self?.emit("openSpace", id: invite.space_id) }
        // A card of «Файлы»: what it points to opens over the chat (an invitation is taken first).
        collection.actions.onDriveOpen = { link in Task { @MainActor in await FilesChatOpen.open(link, preview: ChatDriveCell.preview) } }
        collection.actions.onStoryTap = { [weak self] ref in
            Task { @MainActor in
                guard let kit = StoryPresenter.kit else { return }
                if let story = await kit.store.fetch(ref) {
                    StoryPresenter.open(title: kit.store.name(of: ref.user_id), stories: [story])
                } else {
                    let alert = UIAlertController(title: Strings.Chat.storyUnavailable, message: Strings.Chat.storyUnavailableNote, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default))
                    self?.present(alert, animated: true)
                }
            }
        }
        collection.actions.onQueuedTap = { [weak self] id, held, cell in self?.whenFree { [weak self, weak cell] in self?.queuedTapped(id, held: held, cell: cell) } }
        collection.actions.onLoadMore = { [weak self] in if self?.snapshot?.hasMore == true { self?.emit("more") } }
        collection.actions.onLoadNewer = { [weak self] in if self?.snapshot?.part != nil { self?.emit("newer") } }
        // As in Messages, the keyboard leaves as the menu opens (it covered the actions until the finger lifted) and comes
        // back when the menu closes with nothing picked. A panel in its place (stickers, photos) only leaves.
        collection.actions.onContextMenuWillPresent = { [weak self] in
            guard let self else { return }
            self.menuTookKeyboard = self.composer.isTyping
            self.view.endEditing(true)
        }
        collection.actions.onContextMenuWillDismiss = { [weak self] returning in
            guard let self, self.menuTookKeyboard else { return }
            self.menuTookKeyboard = false
            guard returning, self.view.window != nil else { return }
            self.composer.activateTextInput()
            self.view.layoutIfNeeded()
        }
        collection.actions.onSendFlightStarted = { [weak self] in self?.composer.hideSentWords() }
        collection.actions.selectionActionsBuilder = { [weak self] message, _, range in self?.selectionActions(message, range: range) ?? [] }
        collection.actions.onContextMenuExpected = { [weak self] message, mine in self?.prepareMenu(message, mine: mine) }
        collection.actions.contextActionsBuilder = { [weak self] message, mine in
            guard let self else { return [] }
            // A call's record: call back, or take it out of my history.
            if let call = (message as? MessageData)?.call {
                return [ChatContextAction(title: call.video ? Strings.Chat.videoCall : Strings.Chat.call, image: UIImage(systemName: call.video ? "video" : "phone"), isDestructive: false,
                                          handler: { [weak self] in self?.emit("call", text: call.video ? "video" : "audio") }),
                        ChatContextAction(title: Strings.ChatList.deleteForMe, image: UIImage(systemName: "trash"), isDestructive: true, handler: { [weak self] in self?.emit("deleteSelf", id: String(message.id)) })]
            }
            // An open poll is not forwarded: its voters would be seen elsewhere.
            let forwardable = (message as? MessageData)?.poll.map { $0.anonymous } ?? true
            // Where I may not write there is nothing to answer or correct.
            let writes = self.canWrite
            var actions = writes ? [self.action(Strings.Chat.reply, "arrowshape.turn.up.left", "reply", message.id)] : []
            // Over the actions, under the views or reactions: several messages at once,
            // from this one (PairxChatController+Selection.swift).
            if message.id > 0, message.chatServiceText == nil {
                actions.insert(ChatContextAction(title: Strings.Chat.select, image: UIImage(systemName: "checkmark.circle"), isDestructive: false, handler: { [weak self] in self?.beginSelection(message.id) }), at: 0)
            }
            // Above everything: who has read my group message, with the reactions under it; on someone else's message, who put
            // the reactions, with the faces of the latest.
            if let seen = self.seenAction(message, mine: mine) { actions.insert(seen, at: 0) }
            else if let reactors = self.reactorsAction(message) { actions.insert(reactors, at: 0) }
            // A sticker is neither quoted, copied nor edited: its set opens instead.
            let sticker = (message as? MessageData)?.sticker
            if sticker == nil, let quote = self.quoteAction(message, mine: mine) { actions.append(quote) }
            // A thread from the message of a community's chat, or the one it has.
            if message.id > 0, let selected = self.snapshot?.selected, selected.thread == nil {
                if let thread = (message as? MessageData)?.thread {
                    actions.append(self.action(thread.isComments ? Strings.Chat.comments : Strings.Chat.openThread, "bubble.left.and.bubble.right", "threadOpen", message.id))
                } else if selected.can_start_thread, (message as? MessageData)?.serviceText == nil {
                    actions.append(ChatContextAction(title: Strings.Chat.createThread, image: UIImage(systemName: "bubble.left.and.bubble.right"), isDestructive: false,
                                                     handler: { [weak self] in self?.askThreadTitle(root: message.id, text: message.text) }))
                }
            }
            if forwardable {
                actions.append(ChatContextAction(title: Strings.Chat.forward, image: UIImage(systemName: "arrowshape.turn.up.right"), isDestructive: false, handler: { [weak self] in self?.forwarding = [message.id]; self?.renderCurrent() }))
            }
            if let sticker {
                // A tap on the sticker opens its set already; the menu keeps the favourites, which only made stickers have.
                if StickerCatalog.isMade(sticker), let library = StickerSheets.library, library.available {
                    let favorite = library.isFavorite(sticker)
                    actions.append(ChatContextAction(title: favorite ? Strings.Sticker.unfavorite : Strings.Sticker.favorite,
                                                     image: UIImage(systemName: favorite ? "star.slash" : "star"), isDestructive: false, handler: { [weak self] in
                        Task { @MainActor in
                            do { try await library.favorite(sticker, !favorite) }
                            catch { self?.photoNotice(Strings.Store.actionFailed, "exclamationmark.triangle") }
                        }
                    }))
                }
            } else if !(message.text.isEmpty ? (message.forwardText ?? "") : message.text).isEmpty || Self.photoURL(message) != nil {
                // Only what has something to copy: a voice or round video message, or a file without a caption, has none.
                actions += [
                           ChatContextAction(title: Strings.Chat.copy, image: UIImage(systemName: "doc.on.doc"), isDestructive: false, handler: { [weak self] in
                               let text = message.text.isEmpty ? message.forwardText : message.text
                               if text?.isEmpty != false, let photo = Self.photoURL(message) { self?.exportPhoto(photo, save: false) }
                               else { UIPasteboard.general.string = text; self?.photoNotice(Strings.Chat.textCopied, "doc.on.doc") }
                           })]
                let searchable = (message.text.isEmpty ? (message.forwardText ?? "") : message.text).trimmingCharacters(in: .whitespacesAndNewlines)
                if !searchable.isEmpty, message.chatServiceText == nil {
                    let messageID = message.id > 0 ? String(message.id) : nil
                    actions.append(ChatContextAction(title: Strings.Browser.searchIn, image: UIImage(systemName: "magnifyingglass"), isDestructive: false, handler: { [weak self] in
                        BrowserRuntime.shared.search(searchable, origin: self?.currentBrowserOrigin(messageID: messageID))
                    }))
                }
            }
            if let photo = Self.photoURL(message) {
                actions.append(ChatContextAction(title: Strings.Chat.saveToPhotos, image: UIImage(systemName: "square.and.arrow.down"), isDestructive: false, handler: { [weak self] in self?.exportPhoto(photo, save: true) }))
                // A sticker from the photo.
                if StickerSheets.library?.available == true {
                    actions.append(ChatContextAction(title: Strings.Chat.makeSticker, image: UIImage(systemName: "face.smiling"), isDestructive: false, handler: { [weak self] in self?.stickerFromPhoto(photo) }))
                }
            }
            let poll = (message as? MessageData)?.poll
            // An app is not edited: its author sends a new version instead.
            // The core's rule (Message.editable), as the bubble knows it: a text or a caption, not a voice or round video
            // message, a forward, a poll, an app, a sticker or a story's card with nothing written to it.
            let data = message as? MessageData
            let editable = message.forwardSenderName == nil && poll == nil && data?.app == nil && sticker == nil && message.chatServiceText == nil
                && message.attachmentType != .voice && message.attachmentType != .videoCircle
                && !(data?.story != nil && message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if writes && mine && editable { actions.append(self.action(Strings.Chat.edit, "pencil", "edit", message.id)) }
            // A poll's own actions.
            if let poll {
                if poll.voted && !poll.quiz && !poll.closed && self.snapshot?.selected?.may_vote != false { actions.append(self.action(Strings.Chat.retractVote, "arrow.uturn.backward", "unvote", message.id)) }
                if !poll.anonymous && poll.results_visible { actions.append(self.action(Strings.Chat.results, "chart.bar", "pollResults", message.id)) }
                if poll.can_close == true {
                    actions.append(ChatContextAction(title: poll.quiz ? Strings.Chat.stopQuiz : Strings.Chat.stopPoll, image: UIImage(systemName: "stop.circle"), isDestructive: false, handler: { [weak self] in
                        self?.confirmClosePoll(id: message.id, quiz: poll.quiz)
                    }))
                }
            }
            // Pinned for everyone in the chat, by those who may.
            if message.id > 0, message.chatServiceText == nil, let selected = self.snapshot?.selected {
                let pin = self.snapshot?.pins.first { $0.id == String(message.id) }
                if let pin, selected.can_pin || pin.onlyMe {
                    actions.append(self.action(Strings.ChatList.unpin, "pin.slash", "unpin", message.id))
                // Not in a thread or comments: a pin is the chat's, not theirs.
                } else if pin == nil, selected.thread == nil, selected.can_pin || !selected.isGroup {
                    actions.append(ChatContextAction(title: Strings.ChatList.pin, image: UIImage(systemName: "pin"), isDestructive: false, handler: { [weak self] in
                        self?.choosePin(message.id, chat: selected)
                    }))
                }
            }
            if !mine && self.snapshot?.reportsSupported == true && self.snapshot?.selected?.is_saved != true {
                actions.append(ChatContextAction(title: Strings.Chat.report, image: UIImage(systemName: "exclamationmark.bubble"), isDestructive: false, handler: { [weak self] in self?.chooseReportReason(messageID: message.id) }))
            }
            // A moderator's «Удалить» on someone else's message offers the whole moderation.
            // A group's moderation sheet is a group's: in a community's chat (and its comments) the moderator deletes for
            // everyone through the plain question, which offers it — the sheet refused a community and the tap did nothing.
            let moderates = !mine && message.chatServiceText == nil && self.snapshot?.selected.map { $0.isGroup && !$0.isSection && GroupRights.has($0.rights, GroupRights.deleteMessages) } == true
            actions.append(ChatContextAction(title: Strings.Common.delete, image: UIImage(systemName: "trash"), isDestructive: true, handler: { [weak self] in
                if moderates { self?.emit("moderate", id: String(message.id)) } else { self?.confirmDelete(id: message.id, mine: mine) }
            }))
            return actions
        }
        collection.actions.onImageTap = { [weak self] url in self?.openAttachment(url) }
        collection.actions.onVideoTap = { [weak self] url in self?.openAttachment(url) }
        collection.actions.onFileTap = { [weak self] url, _ in self?.openAttachment(url) }
        collection.actions.onLinkTap = { [weak self] url, concealed in
            self?.handleChatLinkTap(url, concealed: concealed, messageID: nil)
        }
        collection.actions.onMessageLinkTap = { [weak self] url, concealed, messageID in
            self?.handleChatLinkTap(url, concealed: concealed, messageID: messageID > 0 ? String(messageID) : nil)
        }
        collection.actions.onLinkOpenInBackground = { [weak self] url, messageID in
            guard let self else { return }
            let origin = self.currentBrowserOrigin(messageID: messageID > 0 ? String(messageID) : nil)
            BrowserRuntime.shared.openInBackground(url: url, origin: origin)
        }
        collection.actions.onSenderTap = { [weak self] id in self?.emit("memberProfile", id: String(id)) }
        collection.actions.onLinkShare = { [weak self] url in
            guard let self else { return }
            let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
            controller.popoverPresentationController?.sourceView = self.view
            self.present(controller, animated: true)
        }
    }
    /// Without the keyboard the composer rests part of the way into the home indicator's area, as the system's own
    /// bars do: a whole safe area under it left the field and its buttons standing high above the screen's edge.
    /// It comes back up as the keyboard rises, so over the keyboard nothing changes.
    private static let composerDrop: CGFloat = 14
    private func lowerComposer() {
        let safe = view.safeAreaInsets.bottom
        // Only where there is a home indicator to share the room with.
        let room = safe >= 20 ? Self.composerDrop : 0
        let raised = max(0, view.keyboardLayoutGuide.layoutFrame.height - safe)
        // The system keyboard came up (the field was tapped): the bot's buttons give way to it, and its toggle offers
        // them back.
        let keyboardUp = raised > 0
        if keyboardUp != botSystemKeyboardUp {
            botSystemKeyboardUp = keyboardUp
            if keyboardUp, botKeyboardOn, composer.botKeyboardState != nil { botKeyboardOn = false; composer.botKeyboardState = false }
            updateBotKeyboardPanel()
        }
        // The bot's panel stands under the composer, in the room the keyboard would take.
        let panel = botKeyboardShown ? botReplyKeyboard.preferredHeight + 10 : 0
        let drop = panel > 0 ? -panel : max(0, room - raised)
        if composerBottom?.constant != drop { composerBottom?.constant = drop }
        if panel > 0 {
            let top = view.keyboardLayoutGuide.layoutFrame.minY - panel + 6
            botReplyKeyboard.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: botReplyKeyboard.preferredHeight)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        lowerComposer()
        if !mentionPanel.isHidden { layoutMentions() }
        if botPanel.superview != nil { layoutBots() }
        layoutStickerSuggestions()
        voiceOverlay.layout()
        videoCircles.syncOverlay()
        // The list scrolls under the navigation bar; keep its resting
        // position where the old top constraint put it.
        let listTop = listContentTop()
        if abs(table.contentInset.top - listTop) > 0.5 {
            let atRest = table.contentOffset.y <= -table.contentInset.top + 0.5
            table.contentInset.top = listTop
            table.verticalScrollIndicatorInsets.top = listTop
            if atRest { table.contentOffset.y = -listTop }
        }
        layoutEditBar()
        layoutListHeader()
        linkPagerToRowSwipes()
        let headerBottom = layoutHeader()
        layoutStatus(under: headerBottom)
        guard hasFloatingChrome else { return }
        // The top fade extends past the controls into the content; nothing shows under the clock. The
        // bottom has none, under the tab bar or the composer.
        // The list sets its own top fade as it scrolls (layoutListHeader).
        let inConversation = snapshot?.selected != nil && forwarding == nil
        topEdgeBlur.asMessages = inConversation
        topEdgeBlur.underTitle = inConversation && selecting
        // iOS 26's own soft edge, as in Messages: the messages blur and pale under the header and the bars. A plain title has
        // neither photo nor glass of its own and needs the cover: «Выбрано: N», the comments sheet. So does the
        // search field, whose glass is too clear for a query over a message.
        var systemEdge = false
        if #available(iOS 26.0, *) { systemEdge = inConversation && !selecting && !chatSearchActive && !inSheet }
        collection.setSoftTopEdge(systemEdge)
        topEdgeBlur.isHidden = !hasFloatingChrome || systemEdge
        guard inConversation else {
            // layoutListHeader() sizes the top edge; it follows the collapsing header.
            // The shell's floating tab bar covers the list's bottom inset.
            let tabBarTop = view.bounds.maxY - Self.tabBarInset
            // An empty list's card in the room under its rows (only «Избранное» there), above the tab bar.
            if !emptyState.isHidden {
                let rowsBottom = table.convert(table.rect(forSection: max(0, table.numberOfSections - 1)), to: view).maxY
                let top = max(rowsBottom, view.safeAreaInsets.top) + 16
                let size = emptyState.fittingSize(in: view.bounds.width, room: tabBarTop - top)
                let middle = (top + tabBarTop) / 2
                emptyState.frame = CGRect(x: (view.bounds.width - size.width) / 2, y: max(top, middle - size.height / 2), width: size.width, height: size.height)
            }
            return
        }
        // In-chat search swaps the header for a glass field and the composer for the results bar.
        chatSearchBar.frame = CGRect(x: 0, y: view.safeAreaInsets.top + 8, width: view.bounds.width, height: ChatListSearchBar.height)
        let isRequest = !messageRequestBar.isHidden
        let bottomChrome: UIView = chatSearchActive ? chatSearchPanel : selecting ? selectionBar : isRequest ? messageRequestBar : !keyHoldBar.isHidden ? keyHoldBar : composer
        // The comments sheet's title has the date of the post under it with room to breathe.
        // Under the name the line takes room only while its plate shows (below): empty, it stands there all the same.
        var top = chatSearchActive ? chatSearchBar.frame.maxY + 8 : (headerBottom == nil ? max(nav.frame.maxY, status.frame.maxY) : nav.frame.maxY) + (inSheet ? 16 : 8)
        // The photo and the name hang from the bar, the messages start under the name.
        if let headerBottom { top = max(top, headerBottom + 10) }
        if !statusPlate.isHidden { top = max(top, statusPlate.frame.maxY + 8) }
        if !channelStrip.isHidden {
            channelStrip.frame = CGRect(x: 0, y: top - 4, width: view.bounds.width, height: ChatChannelStrip.height)
            top = channelStrip.frame.maxY + 6
        }
        if !stripHint.isHidden {
            let size = stripHint.sizeThatFits(CGSize(width: view.bounds.width - 24, height: .greatestFiniteMagnitude))
            stripHint.frame = CGRect(x: 12, y: top, width: view.bounds.width - 24, height: size.height)
            top = stripHint.frame.maxY + 8
        }
        if !callBar.isHidden {
            callBar.frame = CGRect(x: 12, y: top - 2, width: view.bounds.width - 24, height: ChatCallBar.height)
            top = callBar.frame.maxY + 8
        }
        if !watchBar.isHidden {
            watchBar.frame = CGRect(x: 12, y: top - 2, width: view.bounds.width - 24, height: ChatWatchBar.height)
            top = watchBar.frame.maxY + 8
        }
        if !requestsBar.isHidden {
            requestsBar.frame = CGRect(x: 12, y: top - 2, width: view.bounds.width - 24, height: ChatPinnedBar.height)
            top = requestsBar.frame.maxY + 8
        }
        if !pinnedBar.isHidden {
            pinnedBar.frame = CGRect(x: 12, y: top - 2, width: view.bounds.width - 24, height: ChatPinnedBar.height)
            top = pinnedBar.frame.maxY + 8
        }
        // What is playing comes last, next to the messages: it comes and goes, and the bars that stay keep their place.
        let player = voiceOverlay.view
        if voiceOverlay.docked, !player.isHidden {
            player.frame = CGRect(x: 12, y: top - 2, width: view.bounds.width - 24, height: PairxVoiceOverlay.barHeight)
            top = player.frame.maxY + 8
        }
        var bottomEdgeY = bottomChrome.frame.minY
        if !startBar.isHidden { bottomEdgeY = min(bottomEdgeY, startBar.frame.minY) }
        // The last bubble's tail keeps off the draft.
        if !botDraftView.isHidden { bottomEdgeY = min(bottomEdgeY, botDraftView.frame.minY - 8) }
        // And off a bar that has no room of its own above it, as the composer has.
        if bottomChrome === messageRequestBar || bottomChrome === keyHoldBar { bottomEdgeY -= 8 }
        // A bot not started yet is described once: by the card, or by «Начать»'s bar where the card has no room.
        if !startBar.isHidden {
            startBar.describes = false
            layoutBots()
            let room = max(0, min(bottomChrome.frame.minY, startBar.frame.minY) - top)
            if emptyState.isHidden || emptyState.fittingSize(in: view.bounds.width, room: room).height > room - 16 {
                startBar.describes = true
                layoutBots()
            }
            bottomEdgeY = min(bottomChrome.frame.minY, startBar.frame.minY)
        }
        let bottom = max(0, view.bounds.maxY - bottomEdgeY)
        if !emptyState.isHidden {
            let room = max(0, bottomEdgeY - top)
            let size = emptyState.fittingSize(in: view.bounds.width, room: room)
            let fitsWithStartBar = startBar.isHidden || !startBar.describes
            emptyState.alpha = fitsWithStartBar ? 1 : 0
            let middle = (top + bottomEdgeY) / 2
            emptyState.frame = CGRect(x: (view.bounds.width - size.width) / 2, y: max(top, middle - size.height / 2), width: size.width, height: min(size.height, room))
        }
        jumpButton.bounds = CGRect(x: 0, y: 0, width: ChatJumpToBottomButton.size, height: ChatJumpToBottomButton.size)
        jumpButton.center = CGPoint(x: view.bounds.width - 16 - ChatJumpToBottomButton.size / 2, y: bottomEdgeY - 8 - ChatJumpToBottomButton.size / 2)
        // Above «↓» while that one shows, in its place otherwise.
        mentionButton.bounds = jumpButton.bounds
        mentionButton.center = CGPoint(x: jumpButton.center.x, y: jumpButton.center.y - (jumpButton.alpha > 0 ? ChatJumpToBottomButton.size + 10 : 0))
        // This fade is for iOS before 26 and where the system's edge gives way to it (`systemEdge` above).
        // Under the call, requests and pinned bars the chat is covered as under the clock, so messages do not read
        // through the stacked glass; below them the usual fade.
        let barred = !channelStrip.isHidden || !callBar.isHidden || !watchBar.isHidden || !requestsBar.isHidden || !pinnedBar.isHidden
            || (voiceOverlay.docked && !player.isHidden)
        // «Выбрано: N» stands in the bar with no photo and name under it: the whole bar is covered, or it lies on the messages.
        let covered = barred || selecting
        // Plain, it is Messages': from the bar's buttons to a little under the name (10 pt over `top`).
        let fade = ChatEdgeBlurView.messagesFade
        topEdgeBlur.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: covered ? top + 34 : top - 10 + fade.below)
        topEdgeBlur.fadeLength = covered ? 44 : fade.above + fade.below
        topEdgeBlur.solidLength = covered ? top - 22 : 0
        if !leavesStack, abs(collection.additionalTopInset - top) > 0.5 || abs(collection.additionalBottomInset - bottom) > 0.5 {
            collection.additionalTopInset = top
            collection.additionalBottomInset = bottom
            collection.view.setNeedsLayout()
            collection.view.layoutIfNeeded()
        }
    }

    private func updateFloatingChrome(_ enabled: Bool) {
        guard hasFloatingChrome != enabled else { return }
        hasFloatingChrome = enabled
        topEdgeBlur.isHidden = !enabled
        let appearance = UINavigationBarAppearance()
        if enabled { appearance.configureWithTransparentBackground() }
        else { appearance.configureWithDefaultBackground() }
        nav.standardAppearance = appearance
        nav.scrollEdgeAppearance = appearance
        nav.compactAppearance = appearance
        nav.compactScrollEdgeAppearance = appearance
        nav.isTranslucent = true
        if systemBar, ownsBar {
            barItem.standardAppearance = appearance; barItem.scrollEdgeAppearance = appearance
            barItem.compactAppearance = appearance; barItem.compactScrollEdgeAppearance = appearance
        }
        view.setNeedsLayout()
    }

    /// The open chat lets me write: not blocked, and in a group not restricted (`composer_restriction`).
    var canWrite: Bool { snapshot?.selected.map { !$0.blocked && !$0.is_request && $0.composer_restriction == nil } ?? false }

    /// «5 участников».
    /// A small picture of the photo waiting to be sent, for the composer's banner.
    static func thumbnail(_ photo: PhotoDraft) -> UIImage? {
        guard let data = Data(base64Encoded: photo.image), let image = UIImage(data: data) else { return nil }
        return image.preparingThumbnail(of: CGSize(width: 108, height: 108)) ?? image
    }
    /// «Ветка в # общий», «Закрытая ветка в # общий».
    static func threadSubtitle(_ chat: PairxConversation) -> String {
        if chat.thread?.isComments == true { return Strings.Chat.threadBackToPost(chat.name) }
        return chat.thread?.locked == true ? Strings.Chat.lockedThreadIn(chat.name) : Strings.Chat.threadIn(chat.name)
    }
    static func members(_ count: Int) -> String { Strings.Chat.membersCount(count) }

    func apply(_ value: ChatViewState) throws {
        loadViewIfNeeded()
        var presentations: [String: ConversationData] = [:]
        var chats: [String: (source: PairxConversation, data: ConversationData)] = [:]
        presentations.reserveCapacity(value.conversations.count); chats.reserveCapacity(value.conversations.count)
        for c in value.conversations {
            if let cached = presentedChats[c.id], cached.source == c { presentations[c.id] = cached.data; chats[c.id] = cached; continue }
            let data = try c.presentation()
            presentations[c.id] = data; chats[c.id] = (c, data)
        }
        presentedChats = chats
        // The notes have one reader: their messages show no ticks.
        let notes = value.selected?.is_saved == true
        guard value.selfID.isEmpty || Int(value.selfID) != nil else { throw ChatViewStateError.invalidID }
        updating = true; defer { updating = false }
        let changedChat = snapshot?.selected?.id != value.selected?.id
        let changedThread = snapshot?.selected?.thread?.root_id != value.selected?.thread?.root_id
        if snapshot?.account != value.account { ChatListStore.shared.clear(); lastDrafts = [:]; lastUnsent = [:]; presented = [:] }
        if snapshot?.account != value.account || changedChat {
            photoViewer?.close(animated: false)
            collection.invalidateBottomAnchor()
            // The chat left keeps its place first; then the list waits for this one's.
            suspend(stopAudio: snapshot != nil && snapshot?.account != value.account)
            collection.returnTo(value.readingMark.flatMap { mark in ChatIDs.int(mark.message).map { .init(message: $0, offset: mark.offset) } })
            forwarding = nil; draftRevision = 0
            jumpAsked = false; waitingJump = nil
            if selecting { collection.setSelectionMode(false) }
            mentionTokens = [:]; mentionRange = nil
        } else if changedThread, value.selected != nil {
            // A thread opens over its chat in the same list, and the chat comes back there: each stands where it was left.
            rememberReadingPosition()
            collection.returnTo(value.readingMark.flatMap { mark in ChatIDs.int(mark.message).map { .init(message: $0, offset: mark.offset) } })
        }
        PairxChatMedia.configure(account: value.account, ticket: value.mediaTicket)
        if value.active { awayFromApp = false }
        else if awayFromApp || UIApplication.shared.applicationState == .background { leaveApp() }
        else { suspend() }
        // The list marks the chats that hold a message that did not go out; the conversation's own state covers only itself.
        let unsent = value.selected != nil ? lastUnsent : Dictionary(value.pending.filter(\.failed).map { ("dm_" + $0.conversation, $0.text) }, uniquingKeysWith: { _, last in last })
        let listChanged = self.presentations != presentations || lastDrafts != value.drafts || lastUnsent != unsent || snapshot?.dark != value.dark
        if lastUnsent != unsent { ChatListStore.shared.setUnsent(unsent); lastUnsent = unsent }
        if snapshot?.account != value.account { resetList() }
        // Also when a new ticket came: the old one may be why they failed.
        let mediaBack = value.connected && (snapshot?.connected == false || snapshot?.mediaTicket != value.mediaTicket)
        let rested = snapshot?.loading == true && !value.loading
        snapshot = value; self.presentations = presentations
        if rested { historyRested() }
        if mediaBack { DispatchQueue.main.async { [weak self] in self?.collection.retryFailedImages() } }
        // In a chat the player stands under the header with the other bars, over the list under its header.
        voiceOverlay.onShownChange = { [weak self] in
            guard let self else { return }
            self.setTopBar(self.voiceOverlay.view, visible: self.voiceOverlay.shown)
        }
        voiceOverlay.docked = true
        voiceOverlay.configure(account: value.account, dark: value.dark) { [weak self] item in
            self?.emit("openMessage", id: String(item.messageId), text: item.conversationID)
        }
        normalizeListUI()
        let chatSearchToggled = syncChatSearch(value)
        ChatListStore.shared.setTyping(Dictionary(value.conversations.compactMap { c in c.typing_text.map { ("dm_" + c.id, $0) } }, uniquingKeysWith: { first, _ in first }))
        if lastDrafts != value.drafts {
            for id in lastDrafts.keys where value.drafts[id] == nil {
                ChatListStore.shared.setDraft("", for: "dm_" + id)
            }
            for (id, text) in value.drafts { ChatListStore.shared.setDraft(text, for: "dm_" + id) }
            lastDrafts = value.drafts
        }
        overrideUserInterfaceStyle = value.dark ? .dark : .light
        // The scroll edge turns the traits of what stands on it dark over dark messages (extendTopEdge): the strip keeps the
        // chat's theme.
        for part in channelStrip.subviews { part.overrideUserInterfaceStyle = overrideUserInterfaceStyle }
        let palette = PairxChatPalette.resolved(dark: value.dark)
        view.backgroundColor = palette.background; table.backgroundColor = palette.background
        topEdgeBlur.color = palette.background
        view.tintColor = palette.accent; status.textColor = palette.muted
        let emptyMessageSearch = value.connected && value.messageSearch && !value.searchBusy && value.searchResults.isEmpty && !value.searchQuery.isEmpty
        let emptyConversation = value.connected && value.selected != nil && !value.loading && value.messages.isEmpty && value.pending.isEmpty && value.error.isEmpty
        let emptyChats = value.connected && value.selected == nil && !value.loading && value.conversations.isEmpty && value.communities.isEmpty && value.error.isEmpty
        let searchHint = value.connected && value.messageSearch && value.searchQuery.isEmpty && !value.searchBusy ? Strings.Chat.searchHint : nil
        // The connection is told in the title (ChatStore+Connection.swift); this line only says what the screen lacks.
        // «Загрузка…» is for a screen with nothing on it yet, not for every pass or older page.
        let nothingShown = value.selected == nil ? value.conversations.isEmpty : value.messages.isEmpty && value.pending.isEmpty
        // An empty conversation is told by the card in its middle; a notice is only read, a failed load is repeated by a tap.
        // A community's chat switched from its strip says nothing while it loads: the line would push the strip down and back.
        let quietLoad = !value.channelStrip.isEmpty
        status.text = value.error.isEmpty ? ((value.loading && nothingShown && !quietLoad) || value.searchBusy ? Strings.Common.loading : searchHint ?? (emptyMessageSearch ? Strings.Chat.searchNothing : value.stopped ? Self.retryable(value.status) : "")) : value.errorRetry ? value.error + " · " + Strings.Chat.tapToRetry : value.error
        // A list with no conversations shows the same card, with «Новый чат», instead of a grey line under the title.
        let emptyList = emptyChats && !listUI.searchActive && !listUI.archive && !listUI.requests && forwarding == nil
        // Lost until the chat connects again: its retries pass through «connecting» and must not blink the card away.
        if value.connected { lostConnection = false } else if value.offline { lostConnection = true }
        let offlineList = lostConnection && value.selected == nil && value.conversations.isEmpty && !listUI.searchActive && !listUI.archive && !listUI.requests && forwarding == nil
        let showsEmpty = (emptyConversation && !value.messageSearch && forwarding == nil) || emptyList || offlineList
        if let selected = value.selected, showsEmpty {
            emptyState.configure(selected.is_saved ? .saved : selected.isGroup ? .group : value.botChat.map { .bot(name: selected.name, about: $0.about) } ?? .personal,
                                 accent: palette.accent, dark: value.dark)
        } else if emptyList {
            emptyState.configure(.chats, accent: palette.accent, dark: value.dark)
        } else if offlineList {
            emptyState.configure(.offline, accent: palette.accent, dark: value.dark)
        }
        if emptyState.isHidden == showsEmpty { emptyState.isHidden = !showsEmpty; view.setNeedsLayout() }
        // Queued messages are shown where they belong: as bubbles in their conversation and on its row in the list.
        let stray = strayPending(value)
        if !stray.isEmpty && value.error.isEmpty { status.text = Strings.Chat.unsentCount(stray.count) }
        if value.selected == nil, !value.messageSearch, let text = listStatus(value) { status.text = text }
        searching = value.messageSearch
        if !value.loading { table.refreshControl?.endRefreshing() }
        let navigationState = NavigationRenderState(account: value.account, selected: value.selected, messageSearch: value.messageSearch, forwarding: forwarding,
                                                    selection: selecting ? collection.selectedMessageIds.count : nil, pending: value.pending,
                                                    list: listUI, editing: table.isEditing, chatList: value.chatList == true, calls: value.calls, callsOnline: value.callsOnline, banner: value.banner)
        let navigationChanged = navigationState != lastNavigationState
        if let selected = value.selected, forwarding == nil {
            // A text channel is «# общий», as Discord names it; announcements by their name; the community's photo and name under it.
            // A thread over its chat is named by its title, its chat under it, as Discord's.
            let name = selected.thread?.title ?? (selected.is_saved ? Strings.ChatList.notes : selected.isSection && selected.section_kind == "text" ? "# " + selected.name : selected.name)
            header.protected = selected.protected && selected.thread == nil
            header.official = selected.is_official && selected.thread == nil
            header.configure(name: name, avatarUrl: selected.avatar_url, isSaved: selected.is_saved,
                             seed: selected.isSection ? UIAvatarView.colorSeed(id: selected.space_id, name: selected.space_title ?? "") : selected.colorSeed,
                             initialsOf: selected.isSection ? selected.space_title : nil)
            // A connection that is not back yet shows in the name's place; nothing else does (Messages'
            // header has no second line: who is typing is a bubble in the messages).
            header.show(notice: value.banner.title.map { $0.lowercased() })
            // The store owns opening/loading state; the host chooses a profile push or saved-chat sheet.
            header.onTap = { [weak self] in self?.emit("info") }
            // Holding the name searches the chat, the search button having gone to the profile.
            header.onHold = { [weak self] in self?.beginSearch() }
        }
        if inSheet, let thread = value.selected?.thread {
            sheetTitle.configure(title: Strings.Chat.comments,
                                 subtitle: thread.message_count > 0 ? Strings.Thread.comments(thread.message_count) : Strings.Thread.noComments)
        }
        if navigationChanged {
            let item = UINavigationItem(title: value.selected.map { $0.is_saved ? Strings.ChatList.notes : $0.name } ?? Strings.ChatList.title)
            item.leftBarButtonItem = value.selected == nil ? nil : UIBarButtonItem(image: UIImage(systemName: "chevron.backward"), style: .plain, target: self, action: #selector(back))
            // In a chat only the call is on the right, as in Messages: its search is on the profile and
            // under a held name, in «Заметки» on the right; the list keeps «new chat».
            item.rightBarButtonItem = value.selected == nil ? UIBarButtonItem(barButtonSystemItem: .compose, target: self, action: #selector(beginSearch)) : nil
            item.leftBarButtonItem?.accessibilityLabel = Strings.Common.back
            if value.selected != nil, #available(iOS 26.0, *) {
                let unread = otherChatsUnread(value)
                item.leftBarButtonItem?.badge = unread > 0 ? .count(unread) : nil
                if unread > 0 { item.leftBarButtonItem?.accessibilityLabel = Strings.Chat.backUnread(unread) }
            }
            item.rightBarButtonItem?.accessibilityLabel = Strings.Chat.newChat
            if let selected = value.selected, value.calls, !selected.isGroup, !selected.is_saved, !selected.is_bot, !selected.blocked, forwarding == nil {
                // A personal chat: the call, its menu audio or video (and the queue of unsent messages while there is
                // one); block and report stay in the profile.
                let call = UIBarButtonItem(image: UIImage(systemName: "phone"), menu: callMenu())
                // Offline the button stays where it is, dimmed, instead of turning into «…» and back.
                call.isEnabled = value.callsOnline
                call.accessibilityLabel = Strings.Chat.call
                item.rightBarButtonItems = [call]
            } else if let selected = value.selected, selected.isGroup, !selected.isSection, selected.thread == nil, forwarding == nil {
                // A group: its video chat, to start one or join the running one, as the group's page offers it; held, the
                // queue of unsent messages while there is one. Its sound and page are on the page behind the name.
                if value.calls {
                    let video = UIBarButtonItem(primaryAction: UIAction(image: UIImage(systemName: "video")) { [weak self] _ in self?.emit("videoChat") },
                                                menu: value.pending.isEmpty ? nil : queueMenu())
                    video.isEnabled = value.callsOnline
                    video.accessibilityLabel = Strings.Group.videoChat
                    item.rightBarButtonItems = [video]
                } else if !value.pending.isEmpty {
                    item.rightBarButtonItems = [UIBarButtonItem(image: UIImage(systemName: "clock.arrow.circlepath"), menu: queueMenu())]
                }
            } else if let selected = value.selected, selected.is_saved, selected.thread == nil, forwarding == nil {
                // «Заметки» have nobody to call: the search of the chat stands in the call's place, the queue
                // of unsent messages beside it while something in it can be done: words on their way for a moment don't blink it.
                let search = UIBarButtonItem(image: UIImage(systemName: "magnifyingglass"), style: .plain, target: self, action: #selector(beginSearch))
                search.accessibilityLabel = Strings.ChatList.search
                item.rightBarButtonItems = [search]
                if value.pending.contains(where: { !$0.sending || $0.fileCancellable }) {
                    let queue = UIBarButtonItem(image: UIImage(systemName: "clock.arrow.circlepath"), menu: queueMenu())
                    queue.accessibilityLabel = Strings.Chat.sendQueue
                    item.rightBarButtonItems = [search, queue]
                }
            } else if let selected = value.selected, selected.thread != nil || selected.threads_supported {
                // A thread (its following, name and archive) and a community's channel (its threads) keep their «…»: they
                // have no page of their own to hold them.
                let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: optionsMenu())
                more.accessibilityLabel = Strings.Chat.moreActions
                item.rightBarButtonItems = [more]
            } else if value.selected != nil, !value.pending.isEmpty {
                item.rightBarButtonItems = [UIBarButtonItem(image: UIImage(systemName: "clock.arrow.circlepath"), menu: queueMenu())]
            } else if value.selected == nil, !value.pending.isEmpty {
                let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: optionsMenu())
                more.accessibilityLabel = Strings.Chat.moreActions
                item.rightBarButtonItems = [item.rightBarButtonItem!, more]
            }
            if forwarding != nil {
                // The picker's own header: «Отмена» and the title. The conversation's search did nothing here, its «…»
                // acted on the chat behind, and the back button's unread count belongs to the chat screen.
                item.title = replyPick != nil ? Strings.Chat.replyIn : Strings.Chat.forwardTo
                item.leftBarButtonItem = UIBarButtonItem(title: Strings.Common.cancel, style: .plain, target: self, action: #selector(cancelForwarding))
                item.rightBarButtonItems = []
            }
            if value.selected != nil, forwarding == nil, !selecting { item.titleView = header.barSpot }
            // How many are selected, and «Отмена» in place of the chat's own buttons.
            if value.selected != nil, forwarding == nil, selecting {
                item.title = SelectionText.title(collection.selectedMessageIds.count)
                item.leftBarButtonItem = nil
                item.rightBarButtonItems = [UIBarButtonItem(title: Strings.Common.cancel, style: .plain, target: self, action: #selector(cancelSelection))]
            }
            if value.selected == nil, !value.messageSearch, forwarding == nil { configureListNavigation(item, value) }
            // The comments sheet: its title, its own «…» (following, closing them) and a close button.
            if inSheet, value.selected != nil, forwarding == nil, !selecting {
                item.titleView = sheetTitle
                let more = item.rightBarButtonItems?.first { $0.menu != nil }
                item.leftBarButtonItem = more
                let close = UIBarButtonItem(barButtonSystemItem: .close, target: self, action: #selector(back))
                close.accessibilityLabel = Strings.Common.close
                item.rightBarButtonItems = [close]
            }
            // The list's title becomes the connection state while one lasts.
            if value.selected == nil, !value.messageSearch, forwarding == nil, !listUI.searchActive, let text = value.banner.title {
                connectionTitle.text = text
                item.titleView = connectionTitle
            }
            if systemBar { adoptSystemBar(item) } else { nav.setItems([item], animated: false) }
            lastNavigationState = navigationState
        }
        table.isHidden = value.selected != nil && forwarding == nil && !(chatSearchActive && chatSearchList)
        collection.view.isHidden = value.selected == nil || forwarding != nil || (chatSearchActive && chatSearchList)
        collection.playbackSyncRests = value.selected == nil
        let composerWasHidden = composer.isHidden, selectionBarWasHidden = selectionBar.isHidden
        let pendingRequest = value.selected?.is_request == true && !searching && forwarding == nil && !selecting
        if let selected = value.selected, pendingRequest { messageRequestBar.configure(peerName: selected.name) }
        messageRequestBar.isHidden = !pendingRequest
        // A blocked person's chat says that first.
        let keyHold = value.selected.map { $0.key_hold && !$0.blocked } == true && !pendingRequest && !searching && forwarding == nil && !selecting
        if let selected = value.selected, keyHold { keyHoldBar.configure(peerName: selected.name) }
        keyHoldBar.isHidden = !keyHold
        composer.isHidden = value.selected == nil || searching || forwarding != nil || selecting || pendingRequest || keyHold
        selectionBar.isHidden = value.selected == nil || searching || forwarding != nil || !selecting
        // Selection switched on or off inside a chat: the bar that takes the other's place comes out of the clear
        // while the rows glide (ChatListMotion), instead of the two swapping in one frame.
        if view.window != nil, composerWasHidden != composer.isHidden, selectionBarWasHidden != selectionBar.isHidden,
           !UIAccessibility.isReduceMotionEnabled {
            let coming: UIView = selecting ? selectionBar : composer
            coming.alpha = 0
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { coming.alpha = 1 }
        }
        // A bar in place of the field stands over the feed as the field does: without this its messages lay under it.
        updateFloatingChrome(!composer.isHidden || !selectionBar.isHidden || !table.isHidden || chatSearchActive || pendingRequest || keyHold)
        view.setNeedsLayout()
        renderMentions(value)
        renderBots(value)
        // The server refuses anyway, the field says why instead of failing a send.
        // A blocked peer closes the field the same way, and a tap on it offers to unblock.
        composer.restriction = value.selected?.blocked == true ? Strings.Chat.youBlocked : value.selected?.composer_restriction
        // Slow mode: the field stays open and says how often I may write.
        composer.hint = value.slowModeHint ?? (inSheet ? Strings.Thread.commentPlaceholder : nil) ?? value.botKeyboard?.placeholder
        composer.onRestrictionTap = { [weak self] in
            guard let self else { return }
            // Before a community's rules are accepted, the field that says so opens them.
            if self.snapshot?.selected?.rules_pending == true { self.emit("communityRules") } else { self.whenFree { [weak self] in self?.offerUnblock() } }
        }
        collection.reactable = value.selected?.may_react != false
        composer.mediaAllowed = value.selected.map { !$0.isGroup || GroupRights.has($0.rights, GroupRights.media) } ?? true
        updatePinnedBar(value)
        updateCallBar(value)
        updateWatchBar(value)
        updateJumpButton()
        // A service line of a group is deleted by those who delete messages there.
        let moderates = value.selected.map { $0.isGroup && GroupRights.has($0.rights, GroupRights.deleteMessages) } ?? false
        collection.actions.onServiceHold = moderates ? { [weak self] id in self?.whenFree { [weak self] in self?.confirmDeleteService(id) } } : nil
        let messageState = MessageRenderState(account: value.account, selectedID: value.selected?.id, dark: value.dark, selfID: value.selfID, mediaTicket: value.mediaTicket, messages: value.messages,
                                              pending: value.selected == nil ? [] : value.pending, refreshed: collection.hasRefreshedFromNetwork, loadingMore: collection.isLoadingMore, part: value.part)
        let messagesChanged = messageState != lastMessageState
        // The queue of voice messages is read from the messages, so only when they changed, or another page (shared media,
        // the comments) registered its own since.
        if let selected = value.selected, messagesChanged || voiceQueue?.title != selected.name || voiceQueue?.revision != AudioPlayerManager.shared.preparedRevision {
            AudioPlayerManager.shared.prepare(value.messages, chatTitle: selected.name, selfID: value.selfID)
            voiceQueue = (selected.name, AudioPlayerManager.shared.preparedRevision)
        }
        collection.part = value.part
        collection.newWhileAway = value.newWhileAway
        // Who is typing is a bubble at the foot of the messages, as in Messages, a group's typist's photo beside it. A
        // message that ends the typing takes its bubble's place in the same change of the list.
        if let selected = value.selected {
            // Its place is after the newest message.
            let typing = value.typing.contains(selected.id) && !selected.is_saved && value.part == nil
                ? ChatTypingIndicator(sender: selected.isGroup ? value.typingSenders.first.flatMap(Int.init) : nil) : nil
            collection.setTyping(typing, withMessages: messagesChanged)
        }
        if messagesChanged {
            collection.theme = value.dark ? .dark : .light
            collection.currentUserId = Int(value.selfID)
            collection.isGroup = value.selected?.isGroup == true
            collection.moreReactions = value.reactionsAny
            // Only bubbles still going up keep their ring: a sent, failed or removed one forgets it.
            collection.keepUploads(of: Set(value.pending.filter(\.sending).map(\.bubbleID)))
            // An album's messages are one bubble (`send_album`).
            chatSource = AlbumFold.fold(try present(value.messages, notes: notes)) + (value.part == nil ? queuedBubbles(value) : [])
            // A message I deleted that the server has taken out has nothing more to hold back.
            retracting.formIntersection(chatSource.flatMap { [$0.id] + $0.albumTiles.map(\.id) })
            collection.chatItems = buildChatItems(from: shownSource())
            collection.replyLookup = replyLookup(value)
            collection.commentsRoot = inSheet ? value.selected?.thread.flatMap { Int($0.root_id) } : nil
            if changedChat { collection.bypassRevealAnimation() }
            collection.applySnapshot(animated: false)
            lastMessageState = messageState
            // The list may sit at its top already: what scrolling would ask for is asked for now.
            // After this pass: the request notifies the store, which must not draw this screen again from inside it.
            if value.hasMore || value.part != nil { DispatchQueue.main.async { [weak self] in self?.collection.loadMoreIfNearTop() } }
        }
        composer.formattingEnabled = value.formatting
        composer.sendOptions = (value.silentSend, value.scheduleSend, value.selected?.is_saved == true)
        composer.scheduledCount = value.editing ? 0 : value.scheduledCount
        composer.stickersShown = value.stickers
        // An open panel follows the theme, as the keyboard does.
        stickerPanel?.overrideUserInterfaceStyle = value.dark ? .dark : .light
        if !value.stickers { closeStickerPanel() }
        let composerState = ComposerRenderState(account: value.account, selectedID: value.selected?.id, draft: value.draft, editing: value.editing, attachmentName: value.attachmentName, attachmentPhotoID: value.attachmentPhoto?.id ?? value.attachmentVideo?.id, album: value.composerAlbum.map(\.key), replyName: value.replyName, replyText: value.replyText, replyQuote: value.replyQuote, replyChat: value.replyChat, draftRevision: value.draftRevision)
        if composerState != lastComposerState {
            // «Ответить» or «Редактировать» in the open chat puts the cursor in the field.
            let sameChat = lastComposerState?.selectedID == value.selected?.id
            let banner = value.editing || (value.attachmentName == nil && value.replyText != nil)
            let hadBanner = lastComposerState.map { $0.editing || ($0.attachmentName == nil && $0.replyText != nil) } ?? false
            if value.draftRevision >= draftRevision && composer.text != value.draft {
                // The edited message comes into the field with its formatting.
                let runs = value.editing && value.formatting ? value.editEntities.compactMap(MessageTextEntity.init) : []
                if runs.isEmpty { if value.editing || !composer.takeOutSentWords(leaving: value.draft) { composer.text = value.draft } }
                else { composer.attributedText = MessageTextEntityGenerator.stateAttributed(text: value.draft, entities: runs, baseAttributes: [:]) }
            }
            composer.isEditingMessage = value.editing
            if value.editing { composer.showEditBanner(text: value.replyText ?? value.draft) }
            else if !value.composerAlbum.isEmpty {
                composer.showAlbumBanner(items: value.composerAlbum.map { ($0.key, ImageCache.shared.getFromMemory($0.image), $0.video) })
            }
            else if let name = value.attachmentName {
                // A video shows its first frame and its length, as a photo shows itself.
                let video = value.attachmentVideo
                let length = video?.duration.map { String(format: "%d:%02d", Int($0) / 60, Int($0) % 60) }
                composer.showAttachmentBanner(name: [name, length].compactMap { $0 }.joined(separator: " · "),
                                              thumbnail: value.attachmentPhoto.flatMap(Self.thumbnail) ?? video.flatMap { ImageCache.shared.getFromMemory($0.image) })
            }
            else if let text = value.replyText {
                composer.showReplyBanner(senderName: value.replyName ?? Strings.Chat.toMessage, previewText: value.replyQuote ?? PreviewMark.plain(text),
                                         quote: value.replyQuote != nil, chat: value.replyChat)
            }
            // A link's card keeps its place while the text is typed; it goes below with the card itself.
            else if case .urlPreview = composer.bannerKind {}
            else { composer.hideBanner() }
            composer.hasPendingAttachment = value.attachmentName != nil || value.editing
            lastComposerState = composerState
            // Not on the list's page, which hears of the reply too: its own hidden field took the cursor, and the keyboard
            // came up over the list each time the chat closed.
            if value.selected != nil, sameChat && banner && !hadBanner { composer.activateTextInput() }
        }
        // The card of the link being typed (`link_preview`), over the composer unless a reply,
        // an edit or an attachment holds that place.
        let shownLink: String? = { if case .urlPreview(let url) = composer.bannerKind { return url }; return nil }()
        if let link = value.composerLink, shownLink != link.url, composer.bannerKind == .none || shownLink != nil {
            composer.showURLPreviewBanner(url: link.url, siteName: link.site_name, title: link.title ?? link.description)
        } else if value.composerLink == nil, shownLink != nil {
            composer.hideURLPreviewBanner()
        }
        // A bubble just sent flies once the composer has its height without the banner the send took away, and the
        // list its place above it (ChatCollectionViewController.launchSendFlight).
        if collection.hasPendingFlight {
            view.layoutIfNeeded()
            collection.launchSendFlight()
        }
        // Each jump lights its message up, the same one again too.
        if !value.highlight.isEmpty && (lastHighlight != value.highlight || lastHighlightRevision != value.highlightRevision), let id = Int(value.highlight) {
            collection.scrollToMessage(id: id)
        }
        lastHighlight = value.highlight
        lastHighlightRevision = value.highlightRevision
        videoCircles.sync(value, changedChat: changedChat)
        if let kept = Self.kept, kept.account != value.account { kept.draft.discard(); Self.kept = nil }
        if changedChat || changedThread, Self.kept != nil { DispatchQueue.main.async { [weak self] in self?.takeKeptRecording() } }
        photoViewer?.update(photoItems(value.messages, value))
        // Pairx's row and search follow the choice made on this device (AppPairx.swift); set before the
        // comparison below, which decides whether the rows are built again.
        listUI.pairx = PairxEntry.shared.inChats
        listUI.pairxSearch = PairxEntry.shared.available
        listUI.chatApps = AppsRuntime.shared.chatApps
        let listState = ListRenderState(conversations: value.conversations, communities: value.communities, messageSearch: value.messageSearch, searchResults: value.searchResults, searchHasMore: value.searchHasMore,
                                        folders: value.folders, listSearch: value.listSearch, list: listUI, forwarding: forwarding)
        // Every key written in the open chat changes the list (its draft): hidden under the chat, the list is not built and
        // reloaded for each of them, but once, when it shows.
        if listChanged || listState != lastListState {
            if table.isHidden { listStale = true } else { rebuildList(animated: !listStale); lastListState = listState; listStale = false }
        } else if listStale, !table.isHidden {
            rebuildList(animated: false); listStale = false
        }
        updateListChrome(value)
        updateArchiveSwipe()
        updateConversationChrome(value, searchToggled: chatSearchToggled)
        if chatSearchToggled { syncSystemBar(animated: view.window != nil) }
    }
    /// The pinned message's bar: shown in the conversation itself, not over its search or a forward.
    private func updatePinnedBar(_ value: ChatViewState) {
        // A bar that comes or goes in the chat on screen does so in a motion; one that belongs to the chat just
        // opened is simply there, and the previous chat's is simply gone.
        topBarsMove = value.selected != nil && pinChat == value.selected?.id
        if pinChat != value.selected?.id { pinChat = value.selected?.id ?? ""; pinIndex = 0 }
        // The pins of the open chat once read; until then the latest one the list names.
        let pins = value.pins.isEmpty ? value.selected.flatMap { c in c.pinned_id.map { [ChatViewState.Pin(id: $0, text: c.pinned_text ?? "", onlyMe: false)] } } ?? [] : value.pins
        if pinIndex >= pins.count { pinIndex = 0 }
        let visible = !pins.isEmpty && forwarding == nil && !chatSearchActive && !inSheet
        if let chat = value.selected, !pins.isEmpty {
            let pin = pins[pinIndex]
            pinnedBar.configure(id: pin.id, text: pin.text, canUnpin: chat.can_pin || pin.onlyMe, index: pinIndex, count: pins.count)
        }
        setTopBar(pinnedBar, visible: visible)
        let strip = !value.channelStrip.isEmpty && value.selected != nil && forwarding == nil && !chatSearchActive && !inSheet
        channelStrip.configure(value.channelStrip, dark: value.dark)
        if channelStrip.isHidden == strip { channelStrip.isHidden = !strip; view.setNeedsLayout() }
        let hint = strip && !ChatChannelStrip.hintSeen
        if hint, let open = value.channelStrip.first(where: \.selected) {
            stripHint.text = Strings.Chat.communityStripHint(open.title)
        }
        if stripHint.isHidden == hint { stripHint.isHidden = !hint; view.setNeedsLayout() }
        let requests = value.selected?.pending_requests ?? 0
        let showRequests = requests > 0 && forwarding == nil && !chatSearchActive && !inSheet
        if showRequests {
            requestsBar.configure(title: Strings.Chat.joinRequests, text: Strings.Chat.joinRequestsCount(requests),
                                  symbol: "person.badge.plus")
        }
        setTopBar(requestsBar, visible: showRequests)
    }

    /// Shows or hides a bar under the chat's header (the pinned message, join requests, the video chat). In the
    /// chat on screen it comes down out of the clear and leaves the same way, instead of being there or not from
    /// one frame to the next; the bars under it and the list's top follow once it has its room or has given it up.
    private func setTopBar(_ bar: UIView, visible: Bool) {
        let leaving = !bar.isHidden && bar.alpha == 0
        let moves = topBarsMove && view.window != nil && !UIAccessibility.isReduceMotionEnabled
        if visible {
            if bar.isHidden {
                bar.isHidden = false
                view.setNeedsLayout()
                guard moves else { bar.alpha = 1; return }
                view.layoutIfNeeded()
                bar.alpha = 0
                // Its frame is the layout's to set, so the way down is added to its layer and leaves the frame alone.
                ChatListMotion.glide(bar, from: CGPoint(x: 0, y: -10))
            } else if !leaving { return }
            guard moves else { bar.alpha = 1; return }
            UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) { bar.alpha = 1 }
        } else {
            guard !bar.isHidden, !leaving else { return }
            guard moves else { bar.isHidden = true; bar.alpha = 1; view.setNeedsLayout(); return }
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) { bar.alpha = 0 } completion: { [weak self] _ in
                // Asked back meanwhile: it stays.
                guard bar.alpha == 0 else { return }
                bar.isHidden = true
                bar.alpha = 1
                self?.view.setNeedsLayout()
            }
        }
    }
    /// In a group whether to notify everyone, in a personal dialog whether to pin for both.
    private func choosePin(_ id: Int, chat: PairxConversation) {
        if chat.is_saved { emit("pin", id: String(id)); return }
        let alert = UIAlertController(title: Strings.Chat.pinQuestion, message: nil, preferredStyle: .actionSheet)
        if chat.isGroup {
            alert.addAction(UIAlertAction(title: Strings.Chat.pinNotify, style: .default) { [weak self] _ in self?.emit("pin", id: String(id)) })
            alert.addAction(UIAlertAction(title: Strings.Chat.pinSilent, style: .default) { [weak self] _ in self?.emit("pin", id: String(id), text: "silent") })
        } else {
            if chat.can_pin {
                alert.addAction(UIAlertAction(title: Strings.Chat.pinForBoth(chat.name), style: .default) { [weak self] _ in self?.emit("pin", id: String(id)) })
            }
            alert.addAction(UIAlertAction(title: Strings.Chat.pinForMe, style: .default) { [weak self] _ in self?.emit("pin", id: String(id), text: "only_me") })
        }
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.popoverPresentationController?.sourceView = view
        present(alert, animated: true)
    }
    /// Closing is final: everyone sees the results and nobody votes again.
    private func confirmClosePoll(id: Int, quiz: Bool) {
        let alert = UIAlertController(title: quiz ? Strings.Chat.stopQuizQuestion : Strings.Chat.stopPollQuestion,
                                      message: Strings.Chat.stopPollNote, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Strings.Chat.stop, style: .destructive) { [weak self] _ in self?.emit("closePoll", id: String(id)) })
        present(alert, animated: true)
    }
    /// The open group's video chat, while I am not in it: «Присоединиться».
    func updateCallBar(_ value: ChatViewState) {
        let call = value.selected.flatMap { $0.isGroup ? CallCenter.shared.groupCall(for: $0.id) : nil }
        let visible = call != nil && value.calls && value.callsOnline && forwarding == nil && !chatSearchActive && !inSheet
        if let call { callBar.configure(participants: call.participants ?? 0, app: call.app?.name) }
        setTopBar(callBar, visible: visible)
    }

    /// An active Watch Together room in the open chat/group.
    func updateWatchBar(_ value: ChatViewState) {
        let selected = value.selected
        if let chat = selected, !chat.is_saved, !chat.blocked, watchCheckedChatID != chat.id {
            watchCheckedChatID = chat.id
            BrowserRuntime.shared.refreshWatchStatus(for: chat.id)
            startWatchStatusPolling(for: chat.id)
        } else if selected == nil || selected?.is_saved == true || selected?.blocked == true {
            watchCheckedChatID = nil
            stopWatchStatusPolling()
        }
        let status = selected.flatMap { !$0.is_saved ? BrowserRuntime.shared.watch.status(for: $0.id) : nil }
        // Beside the room itself (split view) the bar stays away. A room being entered has no status yet, but has a way out.
        let isJoined = selected.map { BrowserRuntime.shared.isInWatchRoom(of: $0.id) && BrowserRuntime.shared.watch.statusHiddenFor != $0.id } ?? false
        let visible = (status != nil || isJoined) && forwarding == nil && !chatSearchActive && !inSheet
        if visible {
            watchBar.configure(hostName: status?.hostName ?? "", viewersCount: status?.viewersCount ?? 1, isJoined: isJoined)
        }
        setTopBar(watchBar, visible: visible)
    }

    /// The close button of the Watch Together bar. A host with others in the room chooses between leaving and ending it.
    private func confirmLeaveWatchRoom() {
        let runtime = BrowserRuntime.shared
        guard runtime.watch.exitNeedsChoice else { runtime.exitWatchRoom(); return }
        let alert = UIAlertController(title: Strings.Browser.watchExitTitle, message: Strings.Browser.watchExitMessage, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Browser.watchExit, style: .default) { _ in runtime.exitWatchRoom() })
        alert.addAction(UIAlertAction(title: Strings.Browser.watchCloseRoom, style: .destructive) { _ in runtime.exitWatchRoom(endForEveryone: true) })
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        present(alert, animated: true)
    }

    private func startWatchStatusPolling(for conversationID: String) {
        watchPollTimer?.invalidate()
        watchPollTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.view.window != nil, self.snapshot?.selected?.id == conversationID else { return }
                BrowserRuntime.shared.refreshWatchStatus(for: conversationID)
            }
        }
    }

    private func stopWatchStatusPolling() {
        watchPollTimer?.invalidate()
        watchPollTimer = nil
    }
    private func confirmUnpin() {
        guard let id = pinnedBar.messageID else { return }
        let alert = UIAlertController(title: Strings.Chat.unpinQuestion, message: snapshot?.selected?.isGroup == true ? Strings.Chat.unpinNoteGroup : snapshot?.selected?.is_saved == true ? nil : Strings.Chat.unpinNoteBoth, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Strings.ChatList.unpin, style: .destructive) { [weak self] _ in self?.emit("unpin", id: id) })
        present(alert, animated: true)
    }
    /// «Создать ветку»: its title, the message's beginning to start with, as Discord's.
    func askThreadTitle(root: Int, text: String) {
        let alert = UIAlertController(title: Strings.Chat.newThread, message: Strings.Chat.newThreadNote, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = Strings.Chat.threadName
            field.text = String(text.split(separator: "\n").first ?? "").trimmingCharacters(in: .whitespaces).prefix(60).description
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .sentences
        }
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Strings.Chat.create, style: .default) { [weak self, weak alert] _ in
            let title = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            self?.emit("threadCreate", id: String(root), text: title.isEmpty ? Strings.Chat.thread : String(title.prefix(100)))
        })
        present(alert, animated: true)
    }
    /// «Переименовать ветку».
    func askThreadRename(_ thread: ThreadInfo) {
        let alert = UIAlertController(title: Strings.Chat.threadName, message: nil, preferredStyle: .alert)
        alert.addTextField { field in field.text = thread.title; field.clearButtonMode = .whileEditing }
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Strings.Common.save, style: .default) { [weak self, weak alert] _ in
            let title = (alert?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty, title != thread.title { self?.emit("threadEdit", id: thread.root_id, text: "title", extra: ["value": String(title.prefix(100))]) }
        })
        present(alert, animated: true)
    }

    /// The messages for the list, made again only where they changed since the last time.
    private func present(_ messages: [PairxMessage], notes: Bool) throws -> [MessageData] {
        var next: [String: (source: PairxMessage, notes: Bool, data: MessageData)] = [:]
        next.reserveCapacity(messages.count)
        let result = try messages.map { source -> MessageData in
            if let cached = presented[source.id], cached.notes == notes, cached.source == source {
                next[source.id] = cached
                return cached.data
            }
            var data = try source.presentation()
            data.hidesTicks = notes
            presentedRevision &+= 1
            data.revision = presentedRevision
            next[source.id] = (source, notes, data)
            return data
        }
        presented = next
        return result
    }

    func emit(_ action: String, id: String = "", text: String = "", extra: [String: String] = [:]) {
        guard let snapshot else { return }
        // Gone to another message, the reader is not taken back to where the chat was left.
        if ["jump", "searchJump", "openMessage"].contains(action) { collection.forgetReadingPlace() }
        // A message I delete leaves at once, before the server's answer takes it out.
        if ["deleteSelf", "deleteAll", "deleteMany"].contains(action) {
            retract(Set(id.split(separator: ",").compactMap { Int($0) }))
        }
        onAction?(["action": action, "id": id, "text": text, "account": snapshot.account, "conversation": snapshot.selected?.id ?? ""].merging(extra) { current, _ in current })
    }
    /// Takes the messages I delete out of the list at once, drawing back (ChatRemovalMotion), and holds them out
    /// until the server takes them out; one it keeps comes back after a while.
    private func retract(_ ids: Set<Int>) {
        let bubbles = collection.bubbleIds(ids).subtracting(retracting)
        guard !bubbles.isEmpty else { return }
        collection.prepareRemoval(of: bubbles)
        // An album's items too: one taken out before the others leaves the album under its next item's id.
        retracting.formUnion(collection.bubbleMembers(bubbles))
        showChatSource()
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, !self.retracting.isDisjoint(with: bubbles) else { return }
            self.collection.prepareRemoval(of: [])
            self.retracting.subtract(self.collection.bubbleMembers(bubbles))
            self.showChatSource()
        }
    }
    /// The bubbles to show: none that holds a message I deleted.
    private func shownSource() -> [MessageData] {
        retracting.isEmpty ? chatSource : chatSource.filter { message in
            !retracting.contains(message.id) && !message.albumTiles.contains { retracting.contains($0.id) }
        }
    }
    private func showChatSource() {
        collection.chatItems = buildChatItems(from: shownSource())
        collection.applySnapshot(animated: false)
    }
    /// «N реакций» with the faces of the latest who put them, in a group or a community's chat: it opens who put each. A personal chat has two people, and its reactions show them already.
    private func reactorsAction(_ message: any ChatMessageProtocol) -> ChatContextAction? {
        guard message.id > 0, snapshot?.reactorsSupported == true, snapshot?.selected?.isGroup == true,
              let reactions = snapshot?.messages.first(where: { $0.id == String(message.id) })?.reactions, !reactions.isEmpty else { return nil }
        let total = reactions.reduce(0) { $0 + $1.count }
        var faces: [ReactionFace] = []
        for face in reactions.flatMap({ $0.recent ?? [] }) where !faces.contains(where: { $0.id == face.id }) { faces.append(face) }
        var action = ChatContextAction(title: Strings.Chat.reactionsCount(total), image: UIImage(systemName: "face.smiling"), isDestructive: false,
                                       handler: { [weak self] in self?.emit("reactors", id: String(message.id)) })
        action.faces = Array(faces.prefix(3))
        return action
    }
    private static func seenTitle(_ faces: [ReactionFace]) -> String { faces.isEmpty ? Strings.Chat.seenNone : Strings.Chat.seenCount(faces.count) }
    private func showsReaders(_ message: any ChatMessageProtocol, mine: Bool) -> Bool {
        guard mine, message.id > 0, loadReaders != nil, let selected = snapshot?.selected else { return false }
        return selected.isGroup && !selected.isSection && (selected.member_count ?? 0) <= 100
    }
    /// A finger rests on a message: who has read it is asked before its menu opens, which then has it from the start.
    private func prepareMenu(_ message: any ChatMessageProtocol, mine: Bool) {
        guard showsReaders(message, mine: mine), let load = loadReaders else { return }
        let id = String(message.id)
        Task { _ = try? await load(id) }
    }
    /// «5 просмотров» with the faces of who has read my message in a group of up to 100, first in its menu: the names are
    /// asked as the menu opens, so the count needs no tap, and the reactions stand under it. A tap opens both lists.
    private func seenAction(_ message: any ChatMessageProtocol, mine: Bool) -> ChatContextAction? {
        guard showsReaders(message, mine: mine), let load = loadReaders else { return nil }
        let id = String(message.id)
        let reactions = snapshot?.reactorsSupported == true ? snapshot?.messages.first(where: { $0.id == id })?.reactions ?? [] : []
        let total = reactions.reduce(0) { $0 + $1.count }
        let known = knownReaders?(id)
        var action = ChatContextAction(title: known.map(Self.seenTitle) ?? Strings.Chat.seen, image: UIImage(systemName: "eye"), isDestructive: false,
                                       handler: { [weak self] in self?.emit("readers", id: id) })
        if total > 0 { action.subtitle = Strings.Chat.reactionsCount(total) }
        if let known { action.faces = Array(known.prefix(3)) }
        action.live = { update in
            Task { @MainActor in
                do {
                    let faces = try await load(id)
                    update(ChatContextLive(title: Self.seenTitle(faces), faces: Array(faces.prefix(3))))
                } catch {
                    // The row stays as it was; the tap opens the list, which asks once more.
                }
            }
        }
        return action
    }
    private func action(_ title: String, _ icon: String, _ command: String, _ id: Int) -> ChatContextAction {
        ChatContextAction(title: title, image: UIImage(systemName: icon), isDestructive: false, handler: { [weak self] in self?.emit(command, id: String(id)) })
    }
    private func confirmDelete(id: Int, mine: Bool) {
        // An album goes as a whole (ChatStore.delete), and the question says so.
        let album = snapshot?.messages.first { $0.id == String(id) }?.album_id != nil
        let alert = UIAlertController(title: album ? Strings.Chat.deleteAlbumQuestion : Strings.Chat.deleteMessageQuestion, message: nil, preferredStyle: .actionSheet)
        // The notes have one reader: nothing to choose between, as in the selection's «Удалить».
        let notes = snapshot?.selected?.is_saved == true
        alert.addAction(UIAlertAction(title: notes ? Strings.Common.delete : Strings.ChatList.deleteForMe, style: .destructive) { [weak self] _ in self?.emit("deleteSelf", id: String(id)) })
        // In a group, an admin with the right to delete messages removes anyone's.
        let moderates = snapshot?.selected.map { $0.isGroup && GroupRights.has($0.rights, GroupRights.deleteMessages) } ?? false
        if !notes, mine || moderates { alert.addAction(UIAlertAction(title: Strings.Chat.deleteForEveryone, style: .destructive) { [weak self] _ in self?.emit("deleteAll", id: String(id)) }) }
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.popoverPresentationController?.sourceView = view
        whenFree { [weak self] in self?.present(alert, animated: true) }
    }
    /// As on the person's profile: blocking is asked first.
    func confirmBlock() {
        guard let selected = snapshot?.selected, !selected.blocked, !selected.isGroup, !isCovered else { return }
        let alert = UIAlertController(title: Strings.Chat.blockQuestion(selected.name), message: Strings.Chat.blockNote, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Strings.Chat.block, style: .destructive) { [weak self] _ in self?.emit("block") })
        whenFree { [weak self] in self?.present(alert, animated: true) }
    }
    func offerUnblock() {
        guard let selected = snapshot?.selected, selected.blocked, presentedViewController == nil else { return }
        let alert = UIAlertController(title: Strings.Chat.unblockQuestion(selected.name), message: Strings.Chat.unblockNote, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Strings.Chat.unblock, style: .default) { [weak self] _ in self?.emit("block") })
        present(alert, animated: true)
    }
    private func confirmDeleteService(_ id: Int) {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: nil, message: Strings.Chat.deleteServiceNote, preferredStyle: .actionSheet)
        alert.addAction(UIAlertAction(title: Strings.Common.delete, style: .destructive) { [weak self] _ in self?.emit("deleteAll", id: String(id)) })
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.popoverPresentationController?.sourceView = view
        present(alert, animated: true)
    }
    /// Reasons accepted by the server (`chat_reports.reason`); the same list as `src/chat/reports.ts`.
    static var reportReasons: [(id: String, title: String)] { [
        ("spam", Strings.Chat.reportSpam), ("abuse", Strings.Chat.reportAbuse), ("illegal", Strings.Chat.reportIllegal), ("other", Strings.Chat.reportOther),
    ] }
    private func chooseReportReason(messageID: Int) {
        let alert = UIAlertController(title: Strings.Chat.reportMessage, message: snapshot?.selected?.protected == true ? Strings.Chat.reportProtectedNote : nil,
                                      preferredStyle: .actionSheet)
        for reason in Self.reportReasons {
            alert.addAction(UIAlertAction(title: reason.title, style: .default) { [weak self] _ in self?.emit("report", id: String(messageID), text: reason.id) })
        }
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.popoverPresentationController?.sourceView = view
        whenFree { [weak self] in self?.present(alert, animated: true) }
    }
    @objc private func back() {
        view.endEditing(true)
        if forwarding != nil { forwarding = nil; renderCurrent(); return }
        if selecting { cancelSelection(); return }
        emit("back")
    }
    /// The picker's «Отмена»: back to the chat it was opened from. Not `back`, whose place in the system bar the back chevron
    /// takes (`adoptSystemBar`), and that one leaves the chat too.
    @objc private func cancelForwarding() {
        guard forwarding != nil else { return }
        back()
    }
    @objc private func refresh() { if let snapshot, snapshot.error.isEmpty, !strayPending(snapshot).isEmpty { showPendingQueue() } else { emit("refresh") } }
    /// The header's item put into the navigation controller's own bar (`systemBar`).
    private func adoptSystemBar(_ item: UINavigationItem) {
        // The bar of the stack over the tabs is another tab's while the chats are not on screen (the
        // chats' buttons came over the profile after «Заметки» closed); the chats put theirs back as they come (reclaimBar).
        if !ownsBar { return }
        let own = barItem
        // The chat's photo and name are its header over the messages (ChatHeaderView); in the bar only the spot over the
        // photo, which hands it the taps the bar takes. The name as the bar's own title would show again under it.
        let spot = item.titleView === header.barSpot
        own.titleView = item.titleView
        own.title = spot ? nil : item.title
        // The system's back button leads back to the page under the chat; another left item (the picker's «Отмена») stays.
        let left = systemBack && item.leftBarButtonItem?.action == #selector(back) ? nil : item.leftBarButtonItems
        own.leftBarButtonItems = left
        own.leftItemsSupplementBackButton = false
        own.rightBarButtonItems = item.rightBarButtonItems
        // The pages over the chat show the chevron alone: the chat's name is in its header already.
        own.backButtonDisplayMode = .minimal
    }

    /// The photo and the name hang from the bar while a chat is open (not searched, selected or in the comments' sheet);
    /// returns where the name ends, nil while they don't show.
    @discardableResult private func layoutHeader() -> CGFloat? {
        let bar = headerBar
        let shows = snapshot?.selected != nil && forwarding == nil && !chatSearchActive && !inSheet && !selecting && bar != nil
        if header.isHidden == shows { header.isHidden = !shows }
        guard shows, let bar else { return nil }
        return header.place(barMidY: bar.midY, width: view.bounds.width)
    }
    /// Where the bar whose buttons the header stands level with is, in the chat's view: the navigation controller's own
    /// (`systemBar`) or the chat's.
    private var headerBar: CGRect? {
        guard systemBar else { return nav.isHidden ? nil : nav.frame }
        guard let bar = navigationController?.navigationBar, !bar.isHidden, bar.window != nil, view.window != nil else { return nil }
        return view.convert(bar.bounds, from: bar)
    }

    /// The system bar steps aside while the chat is searched: the search field takes the header's place.
    func syncSystemBar(animated: Bool) {
        let owner = barOwner ?? self
        guard systemBar, let navigation = owner.navigationController, navigation.topViewController === owner,
              ownsBar else { return }
        // In the list, its search takes the header's place too.
        let hidden = chatSearchActive || (snapshot?.selected == nil && listHeaderVisible && listUI.searchActive)
        if navigation.isNavigationBarHidden != hidden { navigation.setNavigationBarHidden(hidden, animated: animated) }
        navigation.navigationBar.tintColor = .pairxText
    }

    @objc func beginSearch() {
        // Forwarding owns the list selection mode. Do not let the search action
        // turn it into a mixed search/forward state with ambiguous row actions.
        guard forwarding == nil else { return }
        view.endEditing(true); emit(snapshot?.selected == nil ? "newChat" : "search")
    }
    func renderCurrent() { if let value = snapshot { try? apply(value) } }

    /// Stories changed without the chat (UI/Stories): the list title, the header's ring and the visible rows' rings.
    func refreshStoryChrome(available: Bool) {
        if available != storiesTitleShown {
            storiesTitleShown = available
            lastNavigationState = nil
            renderCurrent()
        }
        guard snapshot?.messageSearch != true else { return }
        for path in table.indexPathsForVisibleRows ?? [] {
            guard let cell = table.cellForRow(at: path) as? ChatListCell, case .chat(let c)? = listRow(path) else { continue }
            let ring = !c.isGroup && !c.is_saved && !table.isEditing && forwarding == nil ? storyRing?(c.peer_id) : nil
            cell.storyRing = ring
            cell.onStoryAvatar = ring == nil ? nil : { [weak self] in self?.onStoryAvatar?(c.peer_id) }
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let s = snapshot else { return 0 }
        if s.messageSearch { return s.searchResults.count + (s.searchHasMore ? 1 : 0) }
        return listSections.indices.contains(section) ? listSections[section].rows.count : 0
    }
    func numberOfSections(in tableView: UITableView) -> Int { searching ? 1 : max(1, listSections.count) }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let s = snapshot else { return UITableViewCell() }
        if s.messageSearch, indexPath.row < s.searchResults.count {
            return chatSearchResultCell(tableView, indexPath, s)
        }
        if searching {
            let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
            cell.backgroundColor = .clear; cell.textLabel?.textColor = .pairxText; cell.detailTextLabel?.textColor = .pairxMuted
            if indexPath.row < s.searchResults.count {
                let m = s.searchResults[indexPath.row]
                cell.textLabel?.text = m.text.isEmpty ? m.forward_text ?? m.media?.name ?? Strings.Chat.previewPhoto : m.text
                cell.textLabel?.numberOfLines = 2
                cell.detailTextLabel?.text = Date(timeIntervalSince1970: m.created_at).formatted(date: .abbreviated, time: .shortened)
            } else { cell.textLabel?.text = Strings.Chat.moreResults }
            cell.accessibilityLabel = cell.textLabel?.text
            return cell
        }
        return listCell(tableView, indexPath, s)
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard let s = snapshot else { return }
        if !s.messageSearch { listDidSelect(tableView, indexPath); return }
        if s.messageSearch {
            if indexPath.row < s.searchResults.count {
                // A picked result returns to the conversation and stays in search.
                chatSearchList = false
                selectChatSearchResult(indexPath.row, s.searchResults)
                UIView.transition(with: view, duration: 0.2, options: .transitionCrossDissolve) { self.renderCurrent() }
            }
            else { emit("searchMore") }
            return
        }
    }
    /// Every way out of a chat (back, a swipe, another chat) passes here. Kept on the device: the chat
    /// opens there after a restart too, and older pages are loaded to reach it (ChatStore.reachBack).
    private func rememberReadingPosition() {
        guard let selected = snapshot?.selected, collection.hasShownMessages else { return }
        let position = collection.readingPosition()
        onReadingPosition?(selected.id, selected.thread?.root_id, position.map { String($0.message) }, position?.offset ?? 0)
    }

    func suspend(stopAudio: Bool = true) {
        putAway()
        cancelRecording()
        if stopAudio { AudioPlayerManager.shared.stop() }
    }
    private func putAway() {
        rememberReadingPosition()
        closeAttachments(animated: false)
        attachMenu?.close(animated: false)
        attachSheet?.presentingViewController?.dismiss(animated: false)
        collection.dismissContextMenu()
        videoCircles.cancel()
        view.endEditing(true); mediaTask?.cancel(); mediaTask = nil
        pendingFile = nil
    }

    /// The app itself went away (the screen locked, another app), not the chats inside it: what plays goes on, with its
    /// controls on the lock screen (VoiceNowPlaying), and a voice recording waits, paused, to be sent or deleted.
    private var awayFromApp = false
    private func leaveApp() {
        guard !awayFromApp else { return }
        awayFromApp = true
        putAway()
        // Usually paused already, as the app stopped being in front. It never sends itself.
        pauseRecording()
        composer.voiceDraftPanel.stop()
        // The microphone's session is given back, so other apps' sound goes on; «Продолжить запись» takes it again.
        if voiceDraft != nil, AudioPlayerManager.shared.currentItem == nil { AppAudio.release() }
    }
    /// Back in the app. The shell says a moment later that the chats are in front again (`active`); if it does not,
    /// another tab was opened on the way back, and the chats are left as by its button.
    private func returnedToApp() {
        guard awayFromApp else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.awayFromApp, UIApplication.shared.applicationState == .active else { return }
            self.awayFromApp = false
            if self.snapshot?.active == false { self.suspend() }
        }
    }
    func showBridgeError() { loadViewIfNeeded(); suspend(); emit("nativeError"); status.text = Strings.Chat.openFailed }
    func showPendingQueue() {
        guard let items = snapshot?.pending else { return }
        let menu = UIAlertController(title: Strings.Chat.sendQueue, message: nil, preferredStyle: .actionSheet)
        for item in items {
            let label = String(item.text.prefix(40)) + (item.sending ? Strings.Chat.queueSending : item.waiting ? Strings.Chat.queueWaiting : " · " + (item.error ?? Strings.Chat.notSent))
            let action = UIAlertAction(title: label, style: .default) { [weak self] _ in self?.pendingActions(item) }
            action.isEnabled = !item.sending || item.cancellable; menu.addAction(action)
        }
        menu.addAction(UIAlertAction(title: Strings.Common.close, style: .cancel)); menu.popoverPresentationController?.sourceView = nav
        present(menu, animated: true)
    }
    private func pendingActions(_ item: ChatViewState.Pending, cell: UIView? = nil) {
        let menu = UIAlertController(title: item.sending ? Strings.Chat.sendingTitle : item.waiting ? Strings.Chat.waitingTitle : Strings.Chat.notSentTitle,
                                     message: item.sending ? nil : item.waiting ? Strings.Chat.waitingNote : item.error, preferredStyle: .actionSheet)
        if item.failed { menu.addAction(UIAlertAction(title: Strings.Chat.sendAgain, style: .default) { [weak self] _ in self?.emit("retryPending", id: item.key) }) }
        menu.addAction(UIAlertAction(title: Strings.Common.delete, style: .destructive) { [weak self] _ in self?.emit("removePending", id: item.key) })
        menu.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel)); menu.popoverPresentationController?.sourceView = cell ?? nav
        // The menu grows out of the message's own corner, where its mark is.
        if let cell { menu.popoverPresentationController?.sourceRect = CGRect(x: cell.bounds.maxX - 56, y: 0, width: 48, height: cell.bounds.height) }
        present(menu, animated: true)
    }
    /// A queued attachment's upload moved on: its bubble's ring follows without rebuilding the chat.
    func uploadProgressed(key: String, fraction: Double) {
        collection.setUploadProgress(fraction, forMessage: ChatViewState.Pending.bubbleID(key: key))
    }
    /// How far a queued message's big files are (ChatStore.transfer), by its key.
    var transfer: ((String) -> TransferMeter.Reading?)? {
        didSet {
            collection.uploadReading = { [weak self] id in
                guard let self, let item = self.snapshot?.pending.first(where: { $0.bubbleID == id }) else { return nil }
                return self.transfer?(item.key)
            }
        }
    }
    /// Bubbles for the messages still queued on the device, below the history.
    private func queuedBubbles(_ value: ChatViewState) -> [MessageData] {
        guard let selected = value.selected, let conversation = Int(selected.id), let me = Int(value.selfID) else { return [] }
        var floor = value.messages.last?.created_at ?? 0
        return value.pending.map { item in
            var bubble = item.presentation(conversation: conversation, sender: me, notBefore: floor)
            bubble.hidesTicks = selected.is_saved
            floor = max(floor, item.queuedAt ?? floor)
            return bubble
        }
    }
    /// A message that failed offers to send it again or to delete it;
    /// one that waits for the connection, or is on its way but has not gone yet, can be held to delete it. The file
    /// on its way offers that at a tap too, as its ring does everywhere else.
    private func queuedTapped(_ id: Int, held: Bool, cell: UIView?) {
        guard let snapshot, snapshot.selected != nil, presentedViewController == nil,
              let item = snapshot.pending.first(where: { $0.bubbleID == id }), item.failed || (held && (item.waiting || item.cancellable))
                || item.fileCancellable else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        pendingActions(item, cell: cell)
    }
    /// Unsent messages whose chat has no row to carry the mark: only these still need the line above the list.
    private func strayPending(_ value: ChatViewState) -> [ChatViewState.Pending] {
        guard value.selected == nil else { return [] }
        return value.pending.filter { item in item.failed && !value.conversations.contains { $0.id == item.conversation && $0.is_archived != true } }
    }
    func inputToolbarDidTapSend(text: String, entities: [MessageTextEntity]) {
        guard snapshot?.canSend == true else { return }
        var extra = mentionExtra()
        // The formatting goes with the text (`entities`); the store moves it as it trims.
        let runs = entities.compactMap(\.run)
        if !runs.isEmpty, let json = try? JSONEncoder().encode(runs) { extra["entities"] = String(decoding: json, as: UTF8.self) }
        // Markdown read on send changes the words: the draft to clear is what the field holds.
        if composer.text != text { extra["typed"] = composer.text }
        // Words alone fly out of the field into their bubble (ChatCollectionViewController.flySent).
        if snapshot?.editing == false, snapshot?.attachmentName == nil, !UIAccessibility.isReduceMotionEnabled {
            collection.sendFlight = composer.takeSendFlight()
        }
        emit("send", text: text, extra: extra)
    }
    /// The held «Отправить»: the words go without a sound, or at
    /// the moment picked, read from the field when it is picked.
    func inputToolbarDidChooseSend(silent: Bool, later: Bool) {
        guard let s = snapshot, s.canSend, let chat = s.selected?.id else { return }
        let send = { [weak self] (at: Date?) in
            guard let self, self.snapshot?.selected?.id == chat, self.snapshot?.canSend == true else { return }
            let message = self.composer.outgoing()
            guard !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            var extra = self.mentionExtra()
            let runs = message.entities.compactMap(\.run)
            if !runs.isEmpty, let json = try? JSONEncoder().encode(runs) { extra["entities"] = String(decoding: json, as: UTF8.self) }
            if self.composer.text != message.text { extra["typed"] = self.composer.text }
            if silent { extra["silent"] = "1" }
            if let at { extra["send_at"] = String(Int(at.timeIntervalSince1970)) }
            self.emit("send", text: message.text, extra: extra)
        }
        guard later else { send(nil); return }
        let saved = s.selected?.is_saved == true
        let sheet = UIHostingController(rootView: ScheduleTimeSheet(action: saved ? Strings.Chat.remind : Strings.Chat.send, initial: Date().addingTimeInterval(3600)) { at in send(at) }
            .pairxTint().environment(\.colorScheme, s.dark ? .dark : .light))
        whenFree { [weak self] in self?.present(sheet, animated: true) }
    }
    /// «Улучшенная расшифровка» (SpeechModelOfferSheet), asked once at the first voice message transcribed. Closed
    /// without an answer, it asks again at the next one.
    func offerSpeechModel() {
        guard let s = snapshot, s.selected != nil, viewIfLoaded?.window != nil, presentedViewController == nil,
              TranscriptionService.shared.claimOffer() else { return }
        final class Answer { var given = false; weak var sheet: UIViewController? }
        let answer = Answer()
        let view = SpeechModelOfferSheet(size: SpeechModelCenter.shared.size) { choice in
            answer.given = true
            answer.sheet?.dismiss(animated: true)
            TranscriptionService.shared.answerOffer(choice)
        }
        .onDisappear { if !answer.given { TranscriptionService.shared.answerOffer(nil) } }
        .environment(\.colorScheme, s.dark ? .dark : .light)
        let sheet = UIHostingController(rootView: view)
        answer.sheet = sheet
        if let controller = sheet.sheetPresentationController {
            controller.detents = [.custom(identifier: .init("speech-model")) { min($0.maximumDetentValue, 410) }, .large()]
            controller.prefersGrabberVisible = true
        }
        present(sheet, animated: true)
    }
    func inputToolbarDidTapScheduled() { emit("scheduledList") }
    func inputToolbarDidTapStickers() { if inSheet { onExpand?() }; toggleStickerPanel() }
    func closeAttachmentsIfOpen() { if attachmentKeyboard != nil { closeAttachments() } }
    func inputToolbarDidTapPlus() {
        // The sheet grows to the full chat: a layer made at the old «+» would stand in the wrong place.
        if inSheet { onExpand?() }
        closeStickerPanel()
        if attachmentKeyboard != nil { closeAttachments(); composer.activateTextInput(); return }
        // An attachment waiting in the field stays: «+» threw it away without a word. Its own «×» takes it out, and another
        // file picked asks before it takes its place (PickerCoordinator.send).
        if snapshot?.editing == true { emit("cancelComposer"); return }
        openAttachMenu()
    }
    /// «+» held: the photos at once, as Messages' held «+» does: in place of the keyboard, and from iOS 26 the same sheet a
    /// tap opens.
    private func plusHeld(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, attachmentKeyboard == nil,
              snapshot?.selected != nil, !isCovered else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if inSheet { onExpand?() }
        closeStickerPanel()
        if #available(iOS 26.0, *) { openAttachMenu() } else { openRecentPhotos() }
    }
    /// «+»: from iOS 26 the sheet with the photos and the rest in its bar (AttachSheetController), before it Messages'
    /// list in a popover (AttachMenuController). Its items are made as it opens, from what this chat takes at that moment.
    private func openAttachMenu() {
        let chat = snapshot?.selected?.id
        // Before iOS 26 the menu is a popover without the zoom, and waits as the rest do.
        whenFree(turnsBack: true) { [weak self] in
            // Another chat opened while the last sheet was closing: the tap was not for it.
            if self?.snapshot?.selected?.id == chat { self?.showAttachMenu() }
        }
    }
    private func showAttachMenu() {
        // No look at `attachMenu`: nothing stands over the chat here, and a menu closed by another screen never told of it.
        guard let s = snapshot, view.window != nil else { return }
        let items = attachMenuItems()
        guard !items.isEmpty else { return }
        if #available(iOS 26.0, *) {
            // The camera is the grid's first tile, the photos the grid itself: only the rest stands in the bar.
            composer.deactivateTextInput()
            let sheet = AttachSheetController(items: Array(items.dropFirst(2)), limit: s.mediaPickLimit, dark: s.dark, source: composer.plusView, camera: items[0].run)
            sheet.onSend = { [weak self] ids, caption in self?.sendPicked?(ids, caption) ?? false }
            sheet.onReview = { [weak self] ids, caption in self?.reviewPicked?(ids, caption) }
            sheet.refusal = { [weak self] in
                let reason = self?.recordings?.error ?? ""
                self?.recordings?.setError("")
                return reason.isEmpty ? Strings.Store.waitSending : reason
            }
            sheet.makePage = { [weak self] page, back, close in self?.attachPage?(page, back, close) }
            attachSheet = sheet
            present(sheet, animated: true)
            return
        }
        let menu = AttachMenuController(items: items, source: composer.plusView)
        menu.overrideUserInterfaceStyle = s.dark ? .dark : .light
        menu.onClose = { [weak self, weak menu] in if self?.attachMenu === menu { self?.attachMenu = nil } }
        attachMenu = menu
        present(menu, animated: true)
    }
    private func attachMenuItems() -> [AttachMenuController.Item] {
        guard let s = snapshot, let selected = s.selected else { return [] }
        let sends = !selected.isGroup || GroupRights.has(selected.rights, GroupRights.send)
        // Each with its own colour, as Messages' list: a white symbol on a round icon of that colour.
        func item(_ title: String, _ icon: String, _ color: UIColor, page: AttachPage? = nil, _ run: @escaping (PairxChatController) -> Void) -> AttachMenuController.Item {
            AttachMenuController.Item(title: title, icon: icon, color: color, run: { [weak self] in
                guard let self else { return }
                if self.inSheet { self.onExpand?() }
                self.closeStickerPanel()
                run(self)
            }, page: page)
        }
        var items = [
            // The camera first: a moment of the day sent without leaving the chat for the system Camera.
            item(Strings.Attach.camera, "camera.fill", .systemGray, { $0.didTapCamera() }),
            // The recent photos under the field, as the panel was; the whole library from there.
            item(Strings.Attach.photos, "photo.on.rectangle.angled", .systemPink, { $0.openRecentPhotos() }),
            item(L10n.attachment.file, "doc.fill", .systemBlue, page: .file, { $0.didTapFile() }),
        ]
        // «Файлы»: once the server has the storage or they are on here, as in the profile (ProfileFilesAction); where a link
        // and an attachment may go — not Saved Messages, not a blocked dialog.
        let files = FilesPresentation.shared(preview: ChatDriveCell.preview).store
        if (files.offered || files.isOn) && !selected.is_saved && !selected.blocked && selected.thread == nil && sends {
            items.append(item(Strings.Files.title, "folder.fill", .systemCyan, page: .files, { $0.didTapFiles() }))
        }
        if s.polls && selected.isGroup && GroupRights.has(selected.rights, GroupRights.send) {
            items.append(item(Strings.Attach.poll, "chart.bar.xaxis", .systemGreen, page: .poll, { $0.didTapPoll() }))
        }
        // Not in a thread or comments: the server takes no app there.
        if s.apps && selected.thread == nil && (!selected.isGroup || GroupRights.has(selected.rights, GroupRights.media)) {
            items.append(item(Strings.ChatList.app, "pairx.apps", .systemPurple, page: .app, { $0.didTapApp() }))
        }
        // «Открытая вкладка»: the active browser tab's link into the field, when one is open and the chat takes messages.
        if BrowserRuntime.shared.activeTab?.url != nil && !selected.blocked && sends {
            items.append(item(Strings.Browser.openTabName, "pairx.browser", .systemIndigo, { $0.didTapBrowserTab() }))
        }
        // «Смотреть вместе»: start or join a Watch Together room of this dialog or group.
        if !selected.is_saved && !selected.is_bot && !selected.blocked && selected.thread == nil && sends {
            items.append(item(Strings.Browser.watchTogether, "person.2.wave.2.fill", .systemOrange, { $0.didTapWatchTogether() }))
        }
        return items
    }
    /// «Фото»: the recent photos and videos in place of the keyboard, «+» turned to «×» while they are open.
    private func openRecentPhotos() {
        guard let s = snapshot, let selected = s.selected else { return }
        attachmentContext = (s.account, selected.id)
        let keyboard = AttachmentKeyboardView(delegate: self, limit: s.mediaPickLimit)
        keyboard.overrideUserInterfaceStyle = s.dark ? .dark : .light
        attachmentKeyboard = keyboard
        composer.markProgrammatic(); composer.setCustomInputView(keyboard)
        composer.setAttachmentMode(true, animated: true); composer.activateTextInput()
    }
    /// `animated`: «×» breathes back into «+» where the person sees it close (ChatInputToolbar.setAttachmentMode).
    private func closeAttachments(animated: Bool = true) {
        attachmentContext = nil; attachmentKeyboard?.delegate = nil; attachmentKeyboard = nil
        composer.setCustomInputView(nil); composer.setAttachmentMode(false, animated: animated && view.window != nil)
    }
    func didChooseRecentMedia(_ ids: [String], review: Bool) {
        guard let context = attachmentContext, snapshot?.account == context.account, snapshot?.selected?.id == context.conversation, !ids.isEmpty else { return }
        // The library ids, in the order picked; the host makes them ready (and opens the review screen) for this chat.
        if !review, let sendPicked { guard sendPicked(ids, "") else { sayRefused(); return } }
        else { emit("recentMedia", id: review ? "review" : "send", text: ids.joined(separator: "\n")) }
        closeAttachments()
        if review { composer.deactivateTextInput() } else { composer.activateTextInput() }
    }
    func didTapPhotos() { closeAttachments(); composer.deactivateTextInput(); emit("photo") }
    func didTapCamera() { closeAttachments(); composer.deactivateTextInput(); emit("camera") }
    func didTapFile() { closeAttachments(); composer.deactivateTextInput(); emit("file") }
    func didTapPoll() { closeAttachments(); composer.deactivateTextInput(); emit("newPoll") }
    func didTapApp() { closeAttachments(); composer.deactivateTextInput(); emit("newApp") }
    func didTapFiles() { closeAttachments(); composer.deactivateTextInput(); emit("filesSend") }
    func didTapBrowserTab() {
        closeAttachments()
        if BrowserRuntime.shared.insertActiveTabInCurrentChat() {
            composer.activateTextInput()
        }
    }
    func didTapWatchTogether() {
        closeAttachments()
        composer.deactivateTextInput()
        guard let chat = snapshot?.selected else { return }
        BrowserRuntime.shared.openWatchStart(conversationID: chat.id, conversationTitle: chat.name)
    }
    func inputToolbarDidTapCamera() { emit("photo") }
    func inputToolbarDidBeginVoiceRecording() { beginRecording() }
    func inputToolbarDidLockVoiceRecording() { /* Toolbar owns the locked recording presentation. */ }
    func inputToolbarDidCancelVoiceRecording() { cancelRecording() }
    func inputToolbarDidFinishVoiceRecording() { finishRecording() }
    func inputToolbarDidInterruptVoiceRecording() { pauseRecording() }
    func inputToolbarDidPauseVoiceRecording() { pauseRecording() }
    func inputToolbarDidResumeVoiceRecording() { resumeRecording() }
    func inputToolbarDidBeginVideoRecording() { videoCircles.begin() }
    func inputToolbarDidLockVideoRecording() { videoCircles.lock() }
    func inputToolbarDidCancelVideoRecording() { videoCircles.cancel() }
    func inputToolbarDidFinishVideoRecording() { videoCircles.finish() }
    func inputToolbarDidUpdateVideoRecordingDrag(translation: CGPoint) { videoCircles.drag(translation) }
    func inputToolbarTextDidChange(_ text: String) {
        if !updating { draftRevision += 1; emit("draft", id: String(draftRevision), text: text) }
        updateMentionQuery()
        updateStickerSuggestions()
    }
    func inputToolbarDidChangeHeight() { view.setNeedsLayout() }
    func inputToolbarDidTapReplyBanner() { presentReplyOptions() }
    func inputToolbarDidTapTextView() {
        if stickerPanel != nil { closeStickerPanel(); composer.activateTextInput() }
        if attachmentKeyboard != nil { closeAttachments(); composer.activateTextInput() }
    }
    func inputToolbarDidEndEditing() {
        // A background tap/interactive drag can resign the text view without
        // going through the plus button. Clear the custom-input state only
        // after UIKit confirms editing really ended; explicit picker/system
        // transitions clear attachmentKeyboard first and remain unaffected.
        if attachmentKeyboard != nil { closeAttachments() }
        closeStickerPanel()
    }
    func inputToolbarRequestsLinkEditor(currentUrl: String?, applyLink: @escaping (String?) -> Void) {
        presentLinkEditor(current: currentUrl, typed: currentUrl, message: L10n.chat.fmtLinkMessage, apply: applyLink)
    }
    /// «Ссылка…» of the composer's «Форматирование»: the address behind the selected words. A wrong one asks again.
    private func presentLinkEditor(current: String?, typed: String?, message: String, apply: @escaping (String?) -> Void) {
        let alert = UIAlertController(title: L10n.chat.fmtLinkTitle, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = typed; field.placeholder = "https://"; field.keyboardType = .URL
            field.autocapitalizationType = .none; field.autocorrectionType = .no; field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: L10n.chat.cancel, style: .cancel))
        if current != nil { alert.addAction(UIAlertAction(title: L10n.chat.fmtLinkRemove, style: .destructive) { _ in apply(nil) }) }
        alert.addAction(UIAlertAction(title: L10n.chat.fmtLinkApply, style: .default) { [weak self, weak alert] _ in
            let text = alert?.textFields?.first?.text ?? ""
            if let link = Self.webLink(text) { apply(link) }
            else { self?.presentLinkEditor(current: current, typed: text, message: L10n.chat.fmtLinkInvalid, apply: apply) }
        })
        present(alert, animated: true)
    }
    /// A web address as the server takes one behind words: http or https; one typed without a scheme reads as https.
    static func webLink(_ typed: String) -> String? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard link.utf8.count <= 2048, !link.contains(where: { $0.isWhitespace }), let url = URL(string: link),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host, host.contains(".") else { return nil }
        return link
    }
    /// Current conversation context passed to tabs opened from this chat.
    func currentBrowserOrigin(messageID: String? = nil) -> BrowserOrigin? {
        guard let selected = snapshot?.selected else { return nil }
        return BrowserOrigin(conversationID: selected.id, conversationName: selected.is_saved ? Strings.ChatList.notes : selected.name, messageID: messageID)
    }
    private func handleChatLinkTap(_ url: URL, concealed: String?, messageID: String?) {
        // «Подтвердить» under a protected chat's message on an iPhone that is not confirmed: the step opens (AppShell).
        if url.absoluteString == Message.confirmDeviceURL { NotificationCenter.default.post(name: .zeytConfirmDevice, object: nil); return }
        // The two under a message that waits for the code to be compared, as in the bar below (KeyHoldBar.swift).
        if url.absoluteString == Message.compareKeyURL { showSafetyCode(); return }
        if url.absoluteString == Message.goOnURL { askToGoOn(); return }
        // A mention opens the member's profile.
        if url.scheme == MessageTextRenderer.mentionScheme, let id = url.host {
            // «@все» reads as a mention of me: there is nobody else to open.
            if id != snapshot?.selfID { emit("memberProfile", id: id) }
            return
        }
        // A group invite opens inside the app.
        if let code = InviteCode.parse(url.absoluteString) { emit("invite", text: code); return }
        // So does a public community's: its preview.
        if let name = SpaceName.link(url.absoluteString) { emit("findSpace", text: name); return }
        guard ["https", "http", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "") else { return }
        let origin = currentBrowserOrigin(messageID: messageID)
        if let concealed { confirmOpening(url, shown: concealed, origin: origin) } else { AppLinks.follow(url, origin: origin) }
    }
    /// A link whose words hide its address asks before it opens.
    private func confirmOpening(_ url: URL, shown: String, origin: BrowserOrigin? = nil) {
        let resolvedOrigin = origin ?? currentBrowserOrigin()
        let alert = UIAlertController(title: L10n.chat.concealedLinkTitle, message: L10n.chat.concealedLinkMessage(shown, url.absoluteString), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L10n.chat.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: L10n.chat.linkOpen, style: .default) { _ in AppLinks.follow(url, origin: resolvedOrigin) })
        whenFree { [weak self] in self?.present(alert, animated: true) }
    }
}

extension PairxChatController {
    private func beginRecording() {
        guard let s = snapshot, s.active, s.selected != nil, recordingContext == nil else { composer.forceResetRecordingUI(); return }
        // The microphone and the audio session are the call's (AppAudio).
        if AppAudio.inCall { composer.forceResetRecordingUI(); photoNotice(Strings.Chat.recordInCall, "phone"); return }
        let context = (account: s.account, conversation: s.selected!.id)
        recordingContext = context
        Self.requestMicrophone { [weak self] granted in
            DispatchQueue.main.async {
                // The answer to a press let go already may come under the next one: one recording begins, not two.
                guard let self, self.voiceDraft == nil, self.recordingContext?.account == context.account,
                      self.recordingContext?.conversation == context.conversation else { return }
                guard granted else { self.cancelRecording(); self.offerMicrophoneSettings(); return }
                do {
                    AudioPlayerManager.shared.stop()
                    try AppAudio.take(.playAndRecord, options: [.defaultToSpeaker, .allowBluetoothHFP])
                    self.voiceDraft = VoiceDraft()
                    // The handles of the last recording cut this one, sent without a pause.
                    self.composer.voiceDraftPanel.clear()
                    try self.startVoiceSegment()
                } catch { self.cancelRecording(); self.photoNotice(Strings.Chat.recordFailed, "mic.slash") }
            }
        }
    }
    /// Starts writing the next piece of the recording, after the ones already closed.
    private func startVoiceSegment() throws {
        guard let draft = voiceDraft else { throw URLError(.cannotCreateFile) }
        let url = VoiceDraft.segmentURL()
        let recorder = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000])
        recorder.isMeteringEnabled = true
        guard recorder.record() else { try? FileManager.default.removeItem(at: url); throw URLError(.cannotCreateFile) }
        self.recorder = recorder
        recordingURL = url
        let meter = Timer(timeInterval: VoiceDraft.meterStep, repeats: true) { [weak self] _ in
            guard let self, let recorder = self.recorder, let draft = self.voiceDraft else { return }
            recorder.updateMeters(); draft.levels.append(VoiceWaveform.amplitude(decibels: recorder.peakPower(forChannel: 0)))
        }
        RunLoop.main.add(meter, forMode: .common); recordingMeter = meter
        // At the limit the microphone stops and the recording waits, paused; it is sent only by the person.
        let left = max(0.5, Self.voiceLimit - draft.duration)
        recordingTimer = Timer.scheduledTimer(withTimeInterval: left, repeats: false) { [weak self] _ in self?.pauseRecording() }
    }
    /// Closes the piece being written into the draft.
    private func closeVoiceSegment() {
        recordingTimer?.invalidate(); recordingTimer = nil
        recordingMeter?.invalidate(); recordingMeter = nil
        guard let recorder, let url = recordingURL else { return }
        // Read before `stop()`, which resets the recorder's clock.
        let length = recorder.currentTime
        recorder.stop(); self.recorder = nil; recordingURL = nil
        voiceDraft?.append(url, duration: length)
    }
    /// Stops listening and shows what was recorded, to hear, trim, record on, send or delete (a tap on «pause», a
    /// call, the app leaving the screen, the time limit): nothing is sent without the person.
    /// Before the microphone has started (its question is on screen) there is nothing to keep, so the attempt ends.
    private func pauseRecording() {
        guard recordingContext != nil else { return }
        guard recorder != nil || voiceDraft?.segments.isEmpty == false else { cancelRecording(); return }
        guard recorder != nil else { return }
        closeVoiceSegment()
        composer.pauseVoiceRecording()
        showVoiceDraft()
    }
    private func showVoiceDraft() {
        guard let draft = voiceDraft, let context = recordingContext else { return }
        voiceDraftWork = Task { [weak self] in
            let asset = await draft.composition()
            guard let self, self.voiceDraft === draft, self.recordingContext?.conversation == context.conversation else { return }
            self.voiceDraftWork = nil
            guard let asset else { self.cancelRecording(); self.photoNotice(Strings.Chat.recordFailed, "mic.slash"); return }
            self.composer.showVoiceDraft(asset: asset, duration: draft.duration, levels: draft.levels)
        }
    }
    /// «Продолжить запись»: a trimmed recording keeps only its kept part (asked once), then a new
    /// piece is written after it.
    private func resumeRecording() {
        guard let draft = voiceDraft, recorder == nil, voiceDraftWork == nil, recordingContext != nil,
              draft.duration < Self.voiceLimit - 0.5 else { composer.resumeVoiceRecordingFailed(); return }
        if AppAudio.inCall { composer.resumeVoiceRecordingFailed(); photoNotice(Strings.Chat.recordInCall, "phone"); return }
        let go = { [weak self] in
            guard let self else { return }
            // A call may have come, or the app been left, while the recording was trimmed or its question was on screen: the
            // recording waits, as it is by now.
            if AppAudio.inCall || self.awayFromApp {
                self.composer.resumeVoiceRecordingFailed(); self.showVoiceDraft()
                if AppAudio.inCall { self.photoNotice(Strings.Chat.recordInCall, "phone") }
                return
            }
            do {
                // Given back when the app went away, or taken by a call in between.
                AudioPlayerManager.shared.stop()
                try AppAudio.take(.playAndRecord, options: [.defaultToSpeaker, .allowBluetoothHFP])
                try self.startVoiceSegment()
                self.composer.resumeVoiceRecording(from: draft.duration)
            } catch { self.composer.resumeVoiceRecordingFailed(); self.photoNotice(Strings.Chat.recordFailed, "mic.slash") }
        }
        guard let trim = composer.voiceDraftPanel.trim else { go(); return }
        let apply = { [weak self] in
            guard let self else { return }
            self.voiceDraftWork = Task { [weak self] in
                let kept: Bool
                do { try await draft.keep(trim); kept = true } catch { kept = false }
                guard let self, self.voiceDraft === draft else { return }
                self.voiceDraftWork = nil
                guard kept else { self.composer.resumeVoiceRecordingFailed(); self.photoNotice(Strings.Chat.recordFailed, "mic.slash"); return }
                go()
            }
        }
        let asked = "voiceRecordMoreTrimAsked"
        if UserDefaults.standard.bool(forKey: asked) { apply(); return }
        let alert = UIAlertController(title: Strings.Composer.recordMoreTrimmedTitle, message: Strings.Composer.recordMoreTrimmedText, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel) { [weak self] _ in self?.composer.resumeVoiceRecordingFailed() })
        alert.addAction(UIAlertAction(title: Strings.Composer.recordMoreTrimmedProceed, style: .default) { _ in
            UserDefaults.standard.set(true, forKey: asked)
            apply()
        })
        present(alert, animated: true)
    }
    private func cancelRecording() {
        recordingContext = nil; recordingTimer?.invalidate(); recordingTimer = nil
        recordingMeter?.invalidate(); recordingMeter = nil
        let wasRecording = recorder != nil || voiceDraft != nil
        recorder?.stop(); recorder = nil
        if let url = recordingURL { try? FileManager.default.removeItem(at: url) }; recordingURL = nil
        voiceDraftWork?.cancel(); voiceDraftWork = nil
        voiceDraft?.discard(); voiceDraft = nil
        composer.forceResetRecordingUI()
        if wasRecording { AppAudio.release() }
    }
    private func finishRecording() {
        guard let draft = voiceDraft else { cancelRecording(); return }
        // The part chosen by the handles, read before the field forgets the panel.
        let trim = composer.voiceDraftPanel.trim
        closeVoiceSegment()
        // Let go at once: nothing is sent, and the toast says how the mic works.
        if draft.duration < 0.3 { cancelRecording(); photoNotice(Strings.Chat.holdToRecord, "hand.tap"); return }
        guard let context = recordingContext,
              snapshot?.account == context.account, snapshot?.selected?.id == context.conversation else { cancelRecording(); return }
        guard let store = recordings, let prepared = store.prepareSend() else {
            // Nothing may go now (the reason is on screen): the recording waits for another «Отправить».
            composer.keepVoiceRecording()
            showVoiceDraft()
            sayRefused()
            return
        }
        // A trim still being written is waited for: the pieces are its, then, and are not cut by the same handles again.
        let work = voiceDraftWork, whole = draft.duration
        recordingContext = nil; voiceDraft = nil; voiceDraftWork = nil
        composer.forceResetRecordingUI()
        AppAudio.release()
        let time = BackgroundTime("voice-send")
        Task { @MainActor [weak self] in
            defer { time.end() }
            await work?.value
            let part = abs(draft.duration - whole) < 0.01 ? trim : nil
            let levels = draft.waveform(part)
            do {
                let file = try await draft.export(part)
                let sent = (try? Data(contentsOf: file.url)).map { store.sendVoice($0, duration: file.duration, waveform: levels, using: prepared) != nil } ?? false
                // Untrimmed, the one piece was the file itself: it is the draft's again when it was not taken.
                if !sent, draft.segments.isEmpty { draft.append(file.url, duration: file.duration) }
                else { try? FileManager.default.removeItem(at: file.url) }
                if sent { draft.discard(); return }
                // The queue has no room for it (the reason is on screen): the recording comes back to its field.
                store.cancelSend(prepared)
                Self.giveBack(draft, context, thread: prepared.thread, to: self)
            } catch {
                store.cancelSend(prepared)
                Self.giveBack(draft, context, thread: prepared.thread, to: self)
                // Said where the person is by now.
                if let self, self.viewIfLoaded?.window != nil { self.photoNotice(Strings.Chat.notSentTitle, "exclamationmark.circle") }
                else { store.setError(Strings.Chat.notSentTitle) }
            }
        }
    }
    /// A recording that could not be sent after its chat was left: it waits for the chat to be opened again.
    private static var kept: (account: String, conversation: String, thread: String?, draft: VoiceDraft)?
    private static func giveBack(_ draft: VoiceDraft, _ context: (account: String, conversation: String), thread: String?, to screen: PairxChatController?) {
        // One waits at a time, the latest.
        kept?.draft.discard()
        kept = (context.account, context.conversation, thread, draft)
        screen?.takeKeptRecording()
    }
    /// Puts the kept recording of the open chat into its field, paused, as it was before «Отправить».
    private func takeKeptRecording() {
        guard let kept = Self.kept, let s = snapshot, s.active, s.account == kept.account, s.selected?.id == kept.conversation,
              s.selected?.thread?.root_id == kept.thread, recordingContext == nil, !composer.isRecording, composer.actionMode == .audio, !composer.textOnly else { return }
        Self.kept = nil
        recordingContext = (kept.account, kept.conversation)
        voiceDraft = kept.draft
        composer.keepVoiceRecording()
        showVoiceDraft()
    }
    private func openAttachment(_ url: URL, message: PairxMessage? = nil) {
        guard let snapshot, AttachmentURL.canLoad(url) else { return }
        let found = message ?? snapshot.messages.first(where: { $0.attachment_url == url.absoluteString })
        // A photo or a video opens in the gallery; a video plays there as it downloads (VideoStream).
        if let photo = found, photo.photo_id != nil || photo.media?.kind == "video", openPhoto(photo) { return }
        // A file is kept on the phone once downloaded (AttachmentStore): here it opens at once; on its way a tap
        // cancels it; otherwise the bubble's ring follows the download and the file opens when it has come.
        let store = AttachmentStore.shared
        switch store.state(for: url) {
        case .local(let file):
            store.touch(file)
            presentFile(file, message: found)
        case .loading:
            store.cancel(url)
            pendingFile = nil
        case .remote:
            let account = snapshot.account, conversation = snapshot.selected?.id
            let task = store.download(url, name: found?.media?.name ?? Strings.Chat.previewFile, size: found?.media?.size)
            pendingFile = url
            Task { [weak self] in
                let outcome = await task.value
                guard let self, self.snapshot?.account == account, self.snapshot?.selected?.id == conversation else { return }
                switch outcome {
                case .file(let file):
                    // Only the file asked for last, and only while nothing else is over the chat.
                    guard self.pendingFile == url, !self.isCovered, self.view.window != nil else { return }
                    self.pendingFile = nil
                    self.presentFile(file, message: self.snapshot?.messages.first(where: { $0.attachment_url == url.absoluteString }) ?? found)
                case .failed:
                    if self.pendingFile == url { self.pendingFile = nil }
                    self.photoNotice(Strings.Chat.attachmentFailed, "exclamationmark.triangle")
                    self.emit("refreshMedia")
                case .cancelled:
                    if self.pendingFile == url { self.pendingFile = nil }
                }
            }
        }
    }
    /// A downloaded file as a page over the chat (DocumentReaderController); a picture sent as a file in the photo viewer.
    /// Forward and «Показать в чате» act on its message.
    private func presentFile(_ file: URL, message: PairxMessage?) {
        let chat = snapshot?.selected?.id
        whenFree { [weak self] in
            guard let self, self.snapshot?.selected?.id == chat else { return }
            self.showFile(file, message: message)
        }
    }
    private func showFile(_ file: URL, message: PairxMessage?) {
        guard let value = snapshot,
              navigationController.map({ $0.topViewController === self && $0.transitionCoordinator == nil }) ?? true else { return }
        let peer = value.selected.map { $0.is_saved ? Strings.ChatList.notes : $0.name } ?? ""
        let mine = message?.sender_id == value.selfID
        let author = message?.forward_sender_name ?? (mine ? Strings.Chat.you : message?.sender_name ?? peer)
        let id = message?.id
        if let message, let viewer = PhotoViewerController.imageFile(file, message: message, author: author, mine: mine) {
            viewer.actions.showInChat = { [weak self] id in self?.emit("jump", id: id) }
            viewer.actions.reply = { [weak self] id in self?.emit("reply", id: id) }
            viewer.actions.forward = { [weak self] id in self?.forwarding = Int(id).map { [$0] }; self?.renderCurrent() }
            view.endEditing(true)
            present(viewer, animated: false)
            return
        }
        var actions = DocumentReaderController.Actions()
        if let id {
            actions.forward = { [weak self] in self?.forwarding = Int(id).map { [$0] }; self?.renderCurrent() }
            actions.showInChat = { [weak self] in self?.emit("jump", id: id) }
        }
        DocumentReaderController(file: file, name: message?.media?.name, author: author, dark: value.dark, actions: actions).show(from: self)
    }
    /// The system's question about the microphone: `AVAudioApplication` from iOS 17 (the session's own is deprecated).
    private static func requestMicrophone(_ done: @escaping (Bool) -> Void) {
        if #available(iOS 17.0, *) { AVAudioApplication.requestRecordPermission(completionHandler: done) }
        else { AVAudioSession.sharedInstance().requestRecordPermission(done) }
    }
    /// The microphone was refused: the way to allow it, as the system apps offer.
    private func offerMicrophoneSettings() {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: Strings.Chat.noMicrophone, message: Strings.Chat.noMicrophoneNote, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Strings.Chat.openSettings, style: .default) { _ in
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        })
        present(alert, animated: true)
    }

    // MARK: Photos

    private func photoItems(_ messages: [PairxMessage], _ value: ChatViewState) -> [PhotoViewerItem] {
        let peer = value.selected.map { $0.is_saved ? Strings.ChatList.notes : $0.name } ?? ""
        return messages.compactMap { PhotoViewerItem($0, selfID: value.selfID, peer: peer) }
    }

    /// A photo opens in the viewer over the conversation's photos. False leaves the attachment to the
    /// generic preview.
    private func openPhoto(_ message: PairxMessage) -> Bool {
        guard let value = snapshot else { return false }
        if photoViewer != nil { return true }
        // The last screen is still on its way out: the photo opens after it, not in the generic preview.
        if presentedViewController?.isBeingDismissed == true {
            let chat = value.selected?.id
            whenFree { [weak self] in
                guard let self, self.snapshot?.selected?.id == chat else { return }
                _ = self.openPhoto(message)
            }
            return true
        }
        guard presentedViewController == nil,
              let viewer = PhotoViewerController(items: photoItems(value.messages, value), current: message.id) else { return false }
        viewer.actions.source = { [weak self] id in
            guard let collection = self?.collection, let photo = Int(id).flatMap({ collection.photoView(messageId: $0) }) else { return nil }
            return PhotoViewerSource(view: photo.view, image: photo.view.image, radius: photo.radius, under: collection.scroller)
        }
        viewer.actions.hide = { [weak self] id in self?.collection.hiddenPhotoMessageId = id.flatMap { Int($0) } }
        viewer.actions.showInChat = { [weak self] id in self?.emit("jump", id: id) }
        viewer.actions.reply = { [weak self] id in self?.emit("reply", id: id) }
        viewer.actions.forward = { [weak self] id in self?.forwarding = Int(id).map { [$0] }; self?.renderCurrent() }
        viewer.actions.deleteForEveryone = value.selected?.is_saved != true
        viewer.actions.delete = { [weak self] id, everyone in self?.emit(everyone ? "deleteAll" : "deleteSelf", id: id) }
        viewer.actions.reachedOldest = { [weak self] in if self?.snapshot?.hasMore == true { self?.emit("more") } }
        viewer.actions.loadFailed = { [weak self] in self?.emit("refreshMedia") }
        viewer.actions.closed = { [weak self, weak viewer] in if self?.photoViewer === viewer { self?.photoViewer = nil } }
        photoViewer = viewer
        view.endEditing(true)
        present(viewer, animated: false)
        return true
    }

    private static func photoURL(_ message: any ChatMessageProtocol) -> URL? {
        guard message.attachmentType == .image, let url = message.attachmentUrl.flatMap(URL.init(string:)), AttachmentURL.canLoad(url) else { return nil }
        return url
    }

    /// Long-press actions on a photo: «Сохранить в Фото» and copying a photo that has no caption.
    private func exportPhoto(_ url: URL, save: Bool) {
        guard let scope = snapshot else { return }
        Task { [weak self] in
            let data = try? await FetchWant.$current.withValue(.opened) { try await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url)).0 }
            guard let self, self.snapshot?.account == scope.account, self.snapshot?.selected?.id == scope.selected?.id else { return }
            guard let data else { self.photoNotice(Strings.Chat.photoLoadFailed, "exclamationmark.triangle"); self.emit("refreshMedia"); return }
            if save {
                let result = PhotoExport.notice(for: await PhotoExport.save(data))
                self.photoNotice(result.text, result.symbol)
            } else {
                PhotoExport.copy(data)
                self.photoNotice(Strings.Chat.photoCopied, "doc.on.doc")
            }
        }
    }
    /// «Сделать стикер» on a photo: the photo loaded as «Сохранить в Фото» loads it, then the editor.
    private func stickerFromPhoto(_ url: URL) {
        guard let scope = snapshot else { return }
        Task { [weak self] in
            let data = try? await FetchWant.$current.withValue(.opened) { try await PairxChatMedia.session.data(for: AttachmentURL.authorizedRequest(url)).0 }
            guard let self, self.snapshot?.account == scope.account, self.snapshot?.selected?.id == scope.selected?.id else { return }
            guard let data, let image = UIImage(data: data) else { self.photoNotice(Strings.Chat.photoLoadFailed, "exclamationmark.triangle"); self.emit("refreshMedia"); return }
            self.makeSticker(from: image)
        }
    }
    /// A reaction from the bar or the picker; a message already holding twenty different takes only those.
    private func react(_ id: Int, _ emoji: String) {
        let reactions = snapshot?.messages.first { $0.id == String(id) }?.reactions ?? []
        let mine = reactions.contains { $0.emoji == emoji && $0.me }
        if !mine, let selected = snapshot?.selected, !selected.may_react {
            // Without a reason of the moment, the store says the community allows none here.
            if let why = selected.barred { photoNotice(why, "exclamationmark.circle") } else { emit("react", id: String(id), text: emoji) }
            return
        }
        if !reactions.contains(where: { $0.emoji == emoji }), Set(reactions.map(\.emoji)).count >= EmojiCatalog.maxDifferent {
            photoNotice(Strings.Chat.reactionsLimit(EmojiCatalog.maxDifferent), "exclamationmark.circle")
            return
        }
        if !mine { EmojiRecents.used(emoji); ChatReactionBurst.expect(emoji, message: id) }
        emit("react", id: String(id), text: emoji)
    }
    /// «+» on the reaction bar: every emoji in a sheet.
    private func openEmojiPicker(_ id: Int) {
        guard let snapshot, presentedViewController == nil,
              let message = snapshot.messages.first(where: { $0.id == String(id) }) else { return }
        let mine = Set((message.reactions ?? []).filter(\.me).map(\.emoji))
        let sheet = EmojiReactionPicker.sheet(mine: mine, dark: snapshot.dark) { [weak self] emoji in self?.react(id, emoji) }
        view.endEditing(true)
        present(sheet, animated: true)
    }
    /// What each reply shows of the message it answers (ChatReplyInfo), by the reply's id: as the server gave it, and for
    /// one still in the queue as the chat has the message, with the quote it carries.
    private func replyLookup(_ value: ChatViewState) -> [Int: ChatReplyInfo] {
        var lookup: [Int: ChatReplyInfo] = [:]
        for message in value.messages {
            guard let reply = message.reply_preview, let id = Int(message.id) else { continue }
            lookup[id] = ChatReplyInfo(sender: reply.sender_name, text: reply.text, entities: (reply.entities ?? []).compactMap(MessageTextEntity.init),
                                       quote: reply.quote == true, quoteOffset: reply.quote_offset, chatID: reply.conversation_id.flatMap { Int($0) },
                                       chat: reply.conversation_name)
        }
        for item in value.pending {
            guard let target = item.replyTo else { continue }
            let message = value.messages.first { $0.id == target }
            let sender = message.map { $0.sender_id == value.selfID ? Strings.Chat.you : ($0.sender_name ?? value.selected?.name ?? "") } ?? "…"
            let text = item.replyQuote ?? message.map { $0.text.isEmpty ? ($0.forward_text ?? Strings.Chat.message) : $0.text } ?? Strings.Chat.messageFromOtherChat
            lookup[item.bubbleID] = ChatReplyInfo(sender: sender, text: text, quote: item.replyQuote != nil)
        }
        return lookup
    }
    /// Why nothing went, over the field: the line under the header, where the store's errors stand, is lost over a photo.
    private func sayRefused() {
        let reason = recordings?.error ?? ""
        recordings?.setError("")
        photoNotice(reason.isEmpty ? Strings.Store.waitSending : reason, "exclamationmark.circle")
    }
    func photoNotice(_ text: String, _ symbol: String) {
        PhotoToast.show(text, symbol: symbol, in: view, above: max(view.bounds.maxY - composer.frame.minY, view.safeAreaInsets.bottom) + 12)
    }
}

private struct NavigationRenderState: Equatable {
    let account: String
    let selected: PairxConversation?
    let messageSearch: Bool
    let forwarding: [Int]?
    /// How many messages are selected; nil outside selection mode.
    let selection: Int?
    let pending: [ChatViewState.Pending]
    let list: ChatListUIState
    let editing: Bool
    let chatList: Bool
    let calls: Bool
    let callsOnline: Bool
    let banner: ConnectionBanner
}

private struct ListRenderState: Equatable {
    let conversations: [PairxConversation]
    /// Communities are rows among the chats.
    let communities: [ChatViewState.Community]
    let messageSearch: Bool
    let searchResults: [PairxMessage]
    let searchHasMore: Bool
    let folders: [ChatViewState.Folder]?
    let listSearch: ChatViewState.ListSearch?
    let list: ChatListUIState
    let forwarding: [Int]?
}

private struct MessageRenderState: Equatable {
    let account: String
    let selectedID: String?
    let dark: Bool
    let selfID: String
    let mediaTicket: String
    let messages: [PairxMessage]
    let pending: [ChatViewState.Pending]
    let refreshed: Bool
    let loadingMore: Bool
    let part: Int?
}

private struct ComposerRenderState: Equatable {
    let account: String
    let selectedID: String?
    let draft: String
    let editing: Bool
    let attachmentName: String?
    let attachmentPhotoID: String?
    let album: [String]
    let replyName: String?
    let replyText: String?
    let replyQuote: String?
    let replyChat: String?
    let draftRevision: Int
}

/// An empty connection status must not reserve a line between the bar and chats.
extension PairxChatController {
    /// The photo and the name hang below the bar in an open chat: the line goes under the name, on a plate of its own.
    /// In the list and in the comments sheet it stands right under the bar.
    private func layoutStatus(under headerBottom: CGFloat?) {
        let padding = CGSize(width: 14, height: 7)
        let offset = headerBottom.map { max(0, $0 + 8 + padding.height - nav.frame.maxY) } ?? 0
        if let statusTop, abs(statusTop.constant - offset) > 0.5 { statusTop.constant = offset; view.layoutIfNeeded() }
        let shows = headerBottom != nil && !status.isHidden
        if statusPlate.isHidden == shows { statusPlate.isHidden = !shows }
        guard shows else { return }
        let room = CGSize(width: view.bounds.width - 24 - 2 * padding.width, height: .greatestFiniteMagnitude)
        let text = status.sizeThatFits(room)
        let width = min(text.width, room.width) + 2 * padding.width
        statusPlate.frame = CGRect(x: (view.bounds.width - width) / 2, y: status.frame.minY - padding.height, width: width, height: status.frame.height + 2 * padding.height)
        statusPlate.layer.cornerRadius = min(18, statusPlate.bounds.height / 2)
    }

    /// A connection that stopped for good is retried by a tap on its line (`refresh`): the line says so, as a failed
    /// load does.
    static func retryable(_ status: String) -> String {
        let text = status.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return text.isEmpty ? "" : text + " · " + Strings.Chat.tapToRetry
    }
}

final class PairxChatStatusLabel: UILabel {
    static func plate() -> UIView {
        let plate = UIView()
        plate.backgroundColor = .pairxSurface
        plate.layer.cornerCurve = .continuous
        plate.isUserInteractionEnabled = false
        return plate
    }
    override var text: String? {
        didSet {
            isHidden = text?.isEmpty != false
            // A line that offers to retry («Нажмите, чтобы повторить») is a button for VoiceOver, as it is for a tap.
            accessibilityTraits = text?.contains(Strings.Chat.tapToRetry) == true ? .button : .staticText
            invalidateIntrinsicContentSize()
        }
    }
    override var intrinsicContentSize: CGSize {
        text?.isEmpty != false ? CGSize(width: UIView.noIntrinsicMetric, height: 0) : super.intrinsicContentSize
    }
}
