import SwiftUI
import UIKit

/// The chat tab: the list controller lives here, an open conversation is presented full screen in its own
/// navigation controller (the peer profile pushes onto it) and moves as a pushed screen, see `ConversationTransition`. State comes from the store, intents go back
/// through the dispatcher.
@MainActor final class ChatHostController: UIViewController, UINavigationControllerDelegate, UIGestureRecognizerDelegate {
    var onFallback: ((String) -> Void)?
    private(set) var session: ChatSession?
    let list = PairxChatController()
    /// The list and the conversations opened from it in one navigation stack with one system bar:
    /// the list's buttons flow into the chat's and back, as between the system's own pages. A community's pages are pushed
    /// into it too, and its chats over them; a person's page over the list alone is still presented over it.
    private lazy var listNav: UINavigationController = {
        list.systemBar = true
        let nav = UINavigationController(rootViewController: list)
        nav.delegate = self
        // The chat's back button is its own (it carries the other chats' unread count), and UIKit turns the swipe back
        // off for a page with its own: it is let through again whenever there is a page to go back to.
        nav.interactivePopGestureRecognizer?.delegate = self
        if #available(iOS 26.0, *) { nav.interactiveContentPopGestureRecognizer?.delegate = self }
        return nav
    }()

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        listNav.viewControllers.count > 1 && listNav.transitionCoordinator == nil
    }
    /// Where conversations and community pages are pushed: the stack over the app's tabs, so the tab bar is covered by them and comes back with the tabs as a swipe back moves.
    /// The list's own stack only when the chats run outside the tabs.
    private var stackNav: UINavigationController { ChatRuntime.shared.rootNav ?? listNav }
    /// The stories bar over the chat list.
    let storiesBar = StoriesBarView()
    private(set) var conversation: PairxChatController?
    /// The open conversation, for the stories ring in its header.
    var openConversation: PairxChatController? { conversation }
    private var conversationNav: UINavigationController?
    /// The stack the next conversation opens in, when it is not the chats' own: a friend's page in the profile
    /// (openChat(in:)).
    private weak var arrivalNav: UINavigationController?
    /// The open conversation is outside the list's own stack: in the one over the tabs.
    private var conversationElsewhere: Bool { conversationNav != nil && conversationNav !== listNav }
    /// A post's comments in a system sheet over the open announcements: a second chat screen showing the
    /// thread, while the one beneath keeps the feed as it was.
    private var comments: PairxChatController?
    private var commentsNav: UINavigationController?
    /// The comments just closed and the store is loading the feed again: the screen beneath keeps it as it was until then,
    /// rather than going empty and back under the sheet's way down.
    private var feedHeld = false
    /// Where the chat's own sheets and pages go: over the comments while they are open.
    var chatPresenter: UINavigationController? { commentsNav ?? pageLayer ?? conversationNav }
    /// A community's pages over the list; its channel opens over them, as any chat.
    private(set) var communities: CommunitiesPresentation?
    /// The community pages in the list's stack.
    private var communityPages: [CommunitySpacePage] { stackNav.viewControllers.compactMap { $0 as? CommunitySpacePage } }
    /// What lies under the community pages in their stack: the tabs, or the list.
    private var underCommunities: [UIViewController] {
        Array(stackNav.viewControllers.prefix { !($0 is CommunitySpacePage) && !($0 is ChatFeedPage) && $0 !== conversation })
    }
    /// «Новое сообщество», a sheet over the chats.
    private weak var createSheet: UIViewController?
    /// A community asked for while a conversation was in the way: shown once it is gone.
    private var pendingCommunity: CommunityRoute?
    /// The person's page, or «Заметки» (their own page as it was) for Saved Messages.
    private var profile: PairxProfilePage?
    /// The layer the chat's page is on over the conversation (ProfileOverChat): `profile` or `groupPage`; nil where it is pushed instead.
    private var pageLayer: ProfileOverChat?
    /// A group's page, pushed over its conversation instead of a peer profile.
    private var groupPage: UIViewController?
    private var groupModel: GroupInfoModel?
    /// A person's page pushed over the open conversation (a group's member, a story's author), and who it shows.
    private var memberPage: PairxProfileController?
    private var member: PersonProfile?
    /// A person's page over the list (a people search, a story's author), sliding in as a conversation does.
    private var personNav: UINavigationController?
    private var personTransition: ConversationTransition?
    private var person: PersonProfile?
    private var dispatcher: ChatActionDispatcher?
    /// The open «Закреплённые сообщения» sheet's model, told of every store change.
    private weak var pinnedModel: PinnedMessagesModel?
    private weak var scheduledModel: ScheduledMessagesModel?
    private(set) lazy var pickers = PickerCoordinator(host: self, session: session!)
    private var presenting = false
    /// The comments wait for another sheet to go; the chat is drawn again after it.
    private var commentsAwaited = false
    /// The conversation waiting for its first page before it slides in, and whether the wait ran out.
    private var awaited: (id: String, expired: Bool)?
    /// The page on top as the wait began.
    private weak var awaitedFrom: UIViewController?
    /// A friendship change from the peer profile: in flight, and the last failure to show.
    private var friendBusy = false, friendNotice = ""
    private var lastConversationID: String?
    var attachmentPresenter: UIViewController { chatPresenter?.topViewController ?? self }

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(listNav); view.addSubview(listNav.view); listNav.didMove(toParent: self)
        ChatFolderSettings.shared.list = list
        list.onAction = { [weak self] event in self?.listTapped(event) }
        list.onCatalog = { [weak self] app, query in self?.showCatalog(app, query: query) }
        // Pairx's row comes and goes with the choice made on this device (AppPairx.swift).
        PairxEntry.shared.onChange = { [weak self] in self?.renderListAgain() }
        // Mini apps added to the chats come and go with the person's list (AppsRuntime.chatApps).
        NotificationCenter.default.addObserver(forName: AppsRuntime.chatAppsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.renderListAgain() }
        }
    }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); listNav.view.frame = view.bounds }
    /// A conversation chosen while the tab was hidden (a push, the friends screen) is shown once the tab is back.
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshList()
        claimRootBar()
    }
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        render(); showPendingCommunity()
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Another tab chosen while a chat tapped here waited for its first page: it does not slide in over that tab.
        if ChatRuntime.shared.frontTab != "chat", arrivalNav == nil { dropAwaited() }
    }
    /// The list's buttons in the bar of the stack over the tabs, its own bar hidden: a chat and the pages pushed over the
    /// tabs have that bar, and buttons flow only between the pages of one bar («как у Телеграма»).
    /// Again each time the chats come to the front: another tab's buttons were there.
    private func claimRootBar() {
        guard let root = ChatRuntime.shared.rootNav?.viewControllers.first else { list.barOwner = nil; return }
        list.barOwner = root
        if !listNav.isNavigationBarHidden { listNav.setNavigationBarHidden(true, animated: false) }
        list.reclaimBar()
    }

    func attach(_ session: ChatSession) {
        guard self.session !== session else { render(); return }
        self.session = session
        dispatcher = ChatActionDispatcher(session: session, host: self)
        pickers = PickerCoordinator(host: self, session: session)
        closeCommunities()
        communities?.teardown()
        let communities = CommunitiesPresentation(account: session.config.account, dark: session.current.dark)
        communities.show = { [weak self] route in self?.showCommunity(route) }
        communities.openInfo = { [weak self] model in self?.pushCommunityInfo(model) }
        communities.replaceTop = { [weak self] route in self?.replaceCommunityPage(route) }
        communities.closeSpace = { [weak self] id in self?.closeSpace(id) }
        communities.closeCreate = { [weak self] in self?.createSheet?.dismiss(animated: true) }
        communities.openPerson = { [weak self] known in self?.showPerson(known) }
        self.communities = communities
        ChatRuntime.shared.showCommunity = { [weak self] name in self?.showCommunity(.preview(name)) }
        ChatRuntime.shared.uncover = { [weak self] in self?.settleLeaving(); self?.uncover() }
        ChatRuntime.shared.takesChat = { [weak self] id in self?.takesChat(id) ?? true }
        ChatRuntime.shared.openChatIn = { [weak self] nav, open in self?.openChat(in: nav, open) }
        if view.window != nil { claimRootBar() }
        ChatRuntime.shared.resumeStickerSet()
        ChatRuntime.shared.resumeBotLink()
        session.store.onChange = { [weak self] in self?.render() }
        session.store.onNotice = { [weak self] title, text in self?.notice(title, text) }
        session.store.onScrollTarget = { [weak self] _ in self?.render() }
        session.store.onUploadProgress = { [weak self] key, fraction in self?.conversation?.uploadProgressed(key: key, fraction: fraction) }
        // The list shows a part of the history away from the newest messages, and asks for what is below it (ChatStore+Window.swift).
        session.store.showsWindows = true
        // After a failed page of older history, while the list still shows its top (ChatStore.more()).
        session.store.onMoreRetry = { [weak self] in (self?.comments ?? self?.conversation)?.collection.loadMoreIfNearTop() }
        session.avatars.onChange = { [weak self] in self?.renderForPhotos() }
        session.feedMediaTicket()
        setUpStories(session)
        // A chat held on its row is looked into without opening it (ChatPeek.swift, ChatStore+Peek.swift).
        list.peekMessages = { [weak self] id in
            guard let session = self?.session else { return [] }
            return Self.peekMessages(session.store.peekMessages(id), chat: id, session: session)
        }
        list.peekPage = { [weak self] id, done in
            let load = Task { @MainActor [weak self] in
                guard let session = self?.session else { return }
                let page = await session.store.peekPage(id)
                guard !Task.isCancelled, self?.session === session else { return }
                done(Self.peekMessages(page ?? [], chat: id, session: session))
            }
            return { load.cancel() }
        }
        render()
    }

    /// A chat's messages as its open screen shows them, those whose auto-delete ran out left out.
    private static func peekMessages(_ messages: [Message], chat id: String, session: ChatSession) -> [PairxMessage] {
        let store = session.store
        let conversation = store.conversations.first { $0.id == id }
        let now = Date().timeIntervalSince1970
        return messages.filter { !AutoDelete.gone($0.expires_at, now: now) }.map {
            ChatViewStateBuilder.message($0, in: conversation, selfID: store.selfID, origin: store.media?.origin, account: store.account,
                                         demoURL: session.demoAttachment($0), demoPoster: session.demoPoster($0), avatars: session.avatars)
        }
    }

    func fallback(reason: String) {
        guard let session else { return }
        ChatRuntime.shared.reset(account: session.config.account)
        dismissConversation()
        closeCommunities()
        communities?.teardown(); communities = nil
        self.session = nil
        onFallback?(reason)
    }

    private func notice(_ title: String, _ text: String) {
        let alert = UIAlertController(title: title, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: Strings.Common.ok, style: .default))
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        // Over a sheet on its way out the system shows nothing: the words come right after it.
        top.whenFree(tap: false) { [weak top] in top?.present(alert, animated: true) }
    }

    /// People's photos come one by one, a list's worth of them as the app starts: those that came in one turn of the
    /// main queue are drawn in one pass instead of a whole pass each.
    private var photosWaiting = false
    private func renderForPhotos() {
        guard !photosWaiting else { return }
        photosWaiting = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.photosWaiting = false
            self.render()
        }
    }

    func render() {
        guard let session, isViewLoaded else { return }
        let store = session.store
        followTheme(session.current.dark)
        if communities?.dark != session.current.dark { communities?.dark = session.current.dark }
        showInviteIfAny()
        if listCovered(session) { listStale = true } else {
            do { try applyList(session) } catch { fallback(reason: "snapshot"); return }
        }
        renderStories()
        if let selected = store.selected {
            // Another chat asked for from the chats (the list, a push, a link) while one is open in another tab's stack: that one
            // gives way, this one opens here.
            if let nav = conversationNav, nav !== stackNav, selected.id != lastConversationID, let current = conversation {
                forgetConversation()
                if let under = pages(under: current, in: nav) { nav.setViewControllers(under, animated: false) }
            }
            // Another chat asked for while the last one still slides away: that one is over, this one opens. Its end came later
            // and closed the new chat with it.
            if selected.id != lastConversationID, conversationGoing { forgetConversation() }
            if readyToPresent(selected.id, store: store) { presentConversationIfNeeded() }
            syncFeedPage(store)
            if conversation != nil {
                if store.openThread?.isComments == true { showComments() } else { hideComments() }
            }
            // While the comments are open the feed beneath stays as it was: the store's history is theirs until they close.
            if feedHeld, comments == nil, !(store.loading && store.messages.isEmpty) { feedHeld = false }
            let commentsWait = comments == nil && store.openThread?.isComments == true && conversationNav?.presentedViewController?.isLeaving == true
            // Nothing else draws the chat again once that sheet is gone.
            if commentsWait, !commentsAwaited { conversationNav?.whenFree(tap: false) { [weak self] in self?.render() } }
            commentsAwaited = commentsWait
            if let conversation = comments ?? (feedHeld || commentsWait ? nil : conversation) {
                if conversation.snapshot?.selected?.id != selected.id {
                    conversation.collection.resetUnreadDivider(count: store.openedUnreadCount, after: store.openedReadMark.flatMap(ChatIDs.int))
                } else if conversation.snapshot?.selected?.thread?.root_id != store.openThread?.root_id {
                    // A thread opens over its chat in the same list, and the chat comes back there.
                    conversation.collection.restartUnreadDivider(count: store.openedUnreadCount, after: store.openedReadMark.flatMap(ChatIDs.int))
                } else {
                    // A list kept while the app was away was stale: the count the server gives, until the divider is placed.
                    conversation.collection.updateUnreadCount(store.openedUnreadCount, after: store.openedReadMark.flatMap(ChatIDs.int))
                }
                // The divider goes where the server's page says, not where a cache without the new messages would put it: at once
                // when what is kept is known to have them all.
                let settled = store.connected && !store.loading && store.historyFresh
                conversation.collection.hasRefreshedFromNetwork = store.openedWhole || settled
                conversation.collection.historySettled = settled
                conversation.collection.isLoadingMore = store.moreBusy
                do { try conversation.apply(ChatViewStateBuilder.snapshot(session: session, role: .conversation)) } catch { fallback(reason: "snapshot"); return }
            }
            if lastConversationID != selected.id { popProfile(); popGroupPage(); popMemberPage(); lastConversationID = selected.id }
            if let memberPage, let member { memberPage.apply(member.snapshot()) }
            groupModel?.storeChanged()
            pinnedModel?.storeChanged()
            scheduledModel?.storeChanged()
            if let profile { profile.apply(ChatViewStateBuilder.profile(session: session, conversation: selected, busy: friendBusy, notice: friendNotice)) }
            if !store.infoOpen { popProfile() }
        } else {
            lastConversationID = nil; awaited = nil
            if conversation == nil { dropFeedPage() }
            dismissConversation()
        }
    }

    // MARK: A tap while a chat comes or goes

    /// The chat was left by a tap on back or a swipe let go, and its screen still slides away. In its stack no more, but on
    /// screen: one asked for during another's move is not in the stack yet either.
    private var conversationGoing: Bool {
        guard conversationElsewhere, let conversation, let nav = conversationNav else { return false }
        return Self.going(conversation, from: nav)
    }
    private static func going(_ page: UIViewController, from nav: UINavigationController) -> Bool {
        guard !nav.viewControllers.contains(page), page.viewIfLoaded?.window != nil else { return false }
        // Under a finger, or let go too early, it may stay.
        guard let move = nav.transitionCoordinator else { return true }
        return !move.isInteractive && !move.isCancelled
    }
    /// For the next tap a chat sliding away is gone already.
    private func settleLeaving() {
        if conversationGoing, let conversation { leftElsewhere(conversation) }
    }
    /// Whether a tap opens this chat now: not when it is on its way in already (a second tap on its row).
    private func takesChat(_ id: String) -> Bool {
        settleLeaving()
        guard session?.store.selected?.id == id else { return true }
        if conversation != nil || awaited?.id == id { return false }
        // Chosen with no screen of its own: it opens anew.
        leaveStore()
        return true
    }
    /// The chat waiting for its first page is no longer wanted.
    private func dropAwaited() {
        guard awaited != nil, conversation == nil, session?.store.selected != nil else { return }
        leaveStore()
    }
    /// The chat's screen is gone, so the store leaves the chat whole: `back()` takes one step, and with a search or a profile
    /// open the chat stayed chosen and came up again by itself. `toFeed`: out of a thread the way back is the chat's feed.
    private func leaveStore(toFeed: Bool = false) {
        guard let store = session?.store, store.selected != nil else { return }
        awaited = nil
        if store.infoOpen { store.closeInfo() }
        if store.messageSearch { store.back() }
        if let thread = store.openThread {
            store.back()
            if toFeed, !thread.isComments { return }
        }
        store.back()
    }

    private static let listOpens: Set<String> = ["open", "openSaved", "openSpace", "openMessage", "createPerson", "findSpace", "newChat", "newCommunity"]
    private static let listChanges: Set<String> = Set(ChatListAction.allCases.map(\.rawValue)).union(["pinSpace", "muteSpace", "archiveSpace", "leaveSpace", "readSpace",
        "requestDecline", "saveFolder", "deleteFolder", "reorderFolders", "listQuery", "listSearchMore"])
    /// The list speaks for no open chat, and the dispatcher drops what does not match the store's. So every tap on it was lost
    /// while the last chat slid away, or while the one tapped before waited for its first page (up to 0.6 s). The last tap wins.
    private func listTapped(_ event: [String: String]) {
        guard let store = session?.store, let action = event["action"], (event["conversation"] ?? "").isEmpty else { dispatcher?.handle(event); return }
        var event = event
        if Self.listOpens.contains(action) {
            if action == "open", !takesChat(event["id"] ?? "") { return }
            settleLeaving()
            if conversation == nil, store.selected != nil { leaveStore() }
        } else if Self.listChanges.contains(action) {
            settleLeaving()
            // The chat on its way in goes on.
            if conversation == nil, let selected = store.selected { event["conversation"] = selected.id }
        }
        dispatcher?.handle(event)
    }
    /// Puts a page away even while it is still coming up: the system ignores that until the page has come, and it stayed with
    /// nobody left to close it.
    private static func putAway(_ page: UIViewController, animated: Bool, then: (() -> Void)? = nil) {
        if page.isBeingPresented, let coming = page.transitionCoordinator {
            coming.animate(alongsideTransition: nil) { _ in
                DispatchQueue.main.async { putAway(page, animated: animated, then: then) }
            }
            return
        }
        guard let under = page.presentingViewController else { then?(); return }
        under.dismiss(animated: animated, completion: then)
    }
    /// A sheet asked for with a tap in the open chat: once the last one has gone, if the same chat is still open.
    private func overChat(_ show: @escaping (ChatSession, UINavigationController) -> Void) {
        let layers: [UINavigationController?] = [commentsNav, pageLayer, conversationNav]
        guard let session, let nav = layers.compactMap({ $0 }).first(where: { !$0.isBeingDismissed }) else { return }
        let chat = session.store.selected?.id
        nav.whenFree { [weak self, weak nav] in
            guard let self, let nav, self.session === session, session.store.selected?.id == chat, self.chatPresenter === nav else { return }
            show(session, nav)
        }
    }

    /// A chat stands over the list: every key written in it changed the list too, which was built each time for nobody to
    /// see. It is left as it is until it is about to show (`refreshList`).
    private var listStale = false
    /// Covered: a chat is open and the list is out of the window, no page on its way back to it. What is read from the list
    /// meanwhile keeps it up to date: the folders' sheet and their row in the profile (ChatFolderSettings), the marks of
    /// messages that did not go out, which «Переслать в…» shows too, the chats coming to the front or leaving it, and the
    /// media ticket, which the list hands on each time it is drawn (PairxChatMedia).
    private func listCovered(_ session: ChatSession) -> Bool {
        let store = session.store
        guard store.selected != nil, conversation != nil, !presenting, list.viewIfLoaded?.window == nil,
              conversationNav?.transitionCoordinator == nil, list.foldersController == nil, let shown = list.snapshot else { return false }
        return shown.account == store.account && shown.active == session.current.active && shown.mediaTicket == (PairxChatMedia.ticket ?? "")
            && shown.chatList == store.chatListReady && shown.folders?.count == store.folders.count
            && shown.pending.allSatisfy { !$0.failed } && store.pending.allSatisfy { $0.status == .sending }
    }
    private func applyList(_ session: ChatSession) throws {
        if listStale { list.listWasCovered() }
        try list.apply(ChatViewStateBuilder.snapshot(session: session, role: .list))
        listStale = false
    }
    /// What this device adds to the rows changed. A list kept as it was takes it with the state it missed: its old one drawn
    /// again would tell who was typing then.
    private func renderListAgain() { if !listStale { list.renderCurrent() } }
    /// The list is about to show (back, the start of a swipe back, its tab): what it missed comes before its first frame.
    private func refreshList() {
        guard listStale, let session else { return }
        // A state it cannot show is told by the render that follows.
        try? applyList(session)
    }

    /// A theme change while a mini-app, a person's page or the folders are open over the chat: they were presented with the theme of
    /// their moment and now take the new one, as the chat beneath does. The story, camera and photo viewers are dark
    /// whatever the theme, and keep it.
    private func followTheme(_ dark: Bool) {
        let style: UIUserInterfaceStyle = dark ? .dark : .light
        var top = view.window?.rootViewController?.presentedViewController
        while let controller = top {
            let follows = controller is AppContainerController || controller is ProfileOverChat || (controller as? UINavigationController)?.viewControllers.first is ChatFoldersController
            if follows, controller.overrideUserInterfaceStyle != style { controller.overrideUserInterfaceStyle = style }
            top = controller.presentedViewController
        }
    }

    /// A conversation slides in with its messages: an empty screen that fills while it moves looks
    /// broken. A cached history is there at once; otherwise the first page is awaited, but not longer than 0.6 s.
    private func readyToPresent(_ id: String, store: ChatStore) -> Bool {
        guard conversationNav == nil else { awaited = nil; return true }
        // Opened from another tab before the chats are shown: it is there when they are, nothing slides.
        if view.window == nil, arrivalNav == nil, stackNav === listNav { awaited = nil; return true }
        if !store.loading || !store.messages.isEmpty || !store.connected { awaited = nil; return true }
        if let awaited, awaited.id == id { return awaited.expired }
        awaited = (id, false); awaitedFrom = stackNav.topViewController
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            guard let self, self.awaited?.id == id else { return }
            self.awaited = (id, true); self.render()
        }
        return false
    }
    private func presentConversationIfNeeded() {
        // Asked for in another tab's stack (openChat(in:)): pushed there, over the page that asked, as from the list.
        let target = arrivalNav.flatMap { $0.view.window != nil ? $0 : nil } ?? stackNav
        let elsewhere = target !== listNav
        // Not on screen (asked for from another tab, AppScreens.openChatFirst): pushed at once, the chats show it when they come.
        let offscreen = !elsewhere && view.window == nil
        guard conversationNav == nil, !presenting, elsewhere || offscreen || presentedViewController == nil else { return }
        let controller = PairxChatController()
        controller.onAction = { [weak self] event in self?.dispatcher?.handle(event) }
        // The peer's stories ring in the header (UI/Stories/ChatHostController+Stories.swift).
        controller.storyRing = list.storyRing
        controller.onStoryAvatar = list.onStoryAvatar
        controller.loadReaders = { [weak self] id in try await self?.loadReaders(id) ?? [] }
        controller.transfer = { [weak self] key in self?.session?.store.transfer(key) }
        controller.knownReaders = { [weak self] id in self?.knownReaders(id) }
        controller.recordings = session?.store
        controller.sendPicked = { [weak self] ids, caption in self?.pickers.chooseAssets(ids, review: false, caption: caption) ?? false }
        controller.reviewPicked = { [weak self] ids, caption in self?.pickers.chooseAssets(ids, review: true, caption: caption) }
        controller.attachPage = { [weak self] page, back, close in self?.attachPage(page, back: back, close: close) }
        controller.onReadingPosition = { [weak self] conversation, thread, message, offset in
            self?.session?.store.rememberReading(conversation: conversation, thread: thread, message: message, offset: offset)
        }
        // The conversation's header is the navigation controller's own bar (PairxChatController.systemBar): the pages
        // pushed over the chat share it, and their buttons flow into the chat's and back.
        controller.systemBar = true
        // Pushed into the list's stack, so the list's bar flows into the chat's; a community's channel over its page, and back
        // leads to it again.
        if elsewhere {
            controller.systemBack = true
            controller.onLeftStack = { [weak self, weak controller] in self?.leftElsewhere(controller) }
            controller.onBackInFront = { [weak self, weak target, weak controller] in
                guard let self, let target, let controller else { return }
                // Left already, and brought back by a swipe let go halfway: nobody would answer its buttons.
                if self.conversation !== controller { self.popForgotten(controller, from: target); return }
                self.pagesLeft(target)
            }
        }
        conversation = controller; conversationNav = target; arrivalNav = nil
        presenting = true
        // The chat runs while it is open, whichever tab is under it.
        if elsewhere { ChatRuntime.shared.chatElsewhereChanged?(true) }
        if !elsewhere { listNav.setNavigationBarHidden(false, animated: false) }
        if let feed = target.topViewController as? ChatFeedPage {
            // Back from a thread: the chat stands where the picture of its feed slid out from under the thread.
            feed.onLeft = nil; feedPage = nil
            controller.view.frame = target.view.bounds
            target.setViewControllers(target.viewControllers.dropLast() + [controller], animated: false)
        } else {
            target.topViewController?.navigationItem.backButtonDisplayMode = .minimal
            target.pushViewController(controller, animated: !offscreen)
        }
        if let coordinator = target.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak self, weak controller] _ in
                // Left meanwhile, with the next one already coming: that one's end is its own.
                guard let self, self.conversation === controller else { return }
                self.presenting = false; self.render()
            }
        } else { presenting = false; render() }
    }
    private func dismissConversation() {
        guard let nav = conversationNav else { return }
        let controller = conversation
        // Left from its own page (a group left or deleted there): the chat goes from under the page, and the page folds away.
        let layer = pageLayer
        pageLayer = nil
        forgetConversation()
        if let layer, layer.presentingViewController != nil {
            if let controller, let under = pages(under: controller, in: nav)?.last {
                nav.popToViewController(under, animated: false)
            }
            layer.dismiss(animated: true) { [weak self] in self?.showPendingCommunity() }
            return
        }
        // Back to the page under it, the list or a community's; a finger swiping back is already taking it there.
        guard let controller else { afterTransition(of: nav) { [weak self] in self?.showPendingCommunity() }; return }
        popForgotten(controller, from: nav) { [weak self] in self?.showPendingCommunity() }
    }
    /// A chat no longer followed goes from its stack, once whatever moves there has ended: still sliding in when it was closed,
    /// it stayed on screen with dead buttons.
    private func popForgotten(_ controller: UIViewController, from nav: UINavigationController, then: @escaping () -> Void = {}) {
        guard nav.transitionCoordinator == nil else {
            afterTransition(of: nav) { [weak self, weak nav] in
                DispatchQueue.main.async {
                    guard let self, let nav else { return }
                    // Another move began at once: that one is not waited for.
                    self.popSettled(controller, from: nav, then: then)
                }
            }
            return
        }
        popSettled(controller, from: nav, then: then)
    }
    private func popSettled(_ controller: UIViewController, from nav: UINavigationController, then: @escaping () -> Void) {
        if let index = nav.viewControllers.firstIndex(of: controller), let under = pages(under: controller, in: nav) {
            if nav.viewControllers[(index + 1)...].contains(where: { $0 === conversation || $0 is CommunitySpacePage }) {
                // The next chat or a community is over it already: only this one goes.
                nav.setViewControllers(under + nav.viewControllers[(index + 1)...], animated: false)
            } else {
                nav.popToViewController(under[under.count - 1], animated: true)
            }
        }
        afterTransition(of: nav, then)
    }
    private func afterTransition(of nav: UINavigationController, _ then: @escaping () -> Void) {
        if let coordinator = nav.transitionCoordinator { coordinator.animate(alongsideTransition: nil) { _ in then() } } else { then() }
    }
    /// The words were not taken (too long, slow mode): they stay in the field, and nothing flies out of it later.
    func sendRefused() { (comments ?? conversation)?.collection.sendFlight = nil }

    /// A chat asked for from outside the chats (a push, a banner) comes out from under what covers them: it opened beneath
    /// a list, a person's photo or a settings sheet, and the tap seemed to do nothing. What holds work — a typed poll,
    /// picked photos, an unsaved name, a mini app — stays, and the chat is there once it closes.
    private func uncover(then: (() -> Void)? = nil) {
        guard let first = presentedViewController, first !== commentsNav else { return }
        // Already on its way out.
        if first.isBeingDismissed { if let then { stackNav.whenFree(then) }; return }
        var next: UIViewController? = first
        while let controller = next {
            guard Self.idle(controller) else { return }
            next = controller.presentedViewController
        }
        first.presentingViewController?.dismiss(animated: true) { [weak self] in if let then { self?.stackNav.whenFree(then) } }
    }
    private static func idle(_ controller: UIViewController) -> Bool {
        if controller is UIAlertController { return false }
        let top = (controller as? UINavigationController)?.topViewController
        if controller.isModalInPresentation || top?.isModalInPresentation == true { return false }
        // The browser keeps its own page open and puts itself away.
        if String(describing: type(of: top ?? controller)).hasPrefix("Browser") { return false }
        if controller is ProfileOverChat { return true }
        return controller is PhotoViewerController || controller.modalPresentationStyle == .pageSheet || controller.modalPresentationStyle == .formSheet
            || controller.modalPresentationStyle == .automatic
    }

    // MARK: The feed under a thread

    /// A thread takes its chat's place on the same screen, so the system's back button and the swipe took both away, and the chat
    /// then slid in again. While a thread is open a picture of the feed lies under it: back uncovers that, and the chat takes its
    /// place there (`presentConversationIfNeeded`).
    private weak var feedPage: ChatFeedPage?
    /// Before the thread's first drawing: the screen still shows the feed.
    private func syncFeedPage(_ store: ChatStore) {
        guard conversationElsewhere, !presenting, let conversation, let nav = conversationNav, nav.transitionCoordinator == nil,
              nav.viewControllers.contains(conversation) else { return }
        guard let thread = store.openThread, !thread.isComments else {
            // Back by the thread's own steps (a jump into the chat, the thread deleted): the feed is on this screen again.
            if let feedPage, nav.viewControllers.contains(feedPage) {
                feedPage.onLeft = nil
                nav.setViewControllers(nav.viewControllers.filter { $0 !== feedPage }, animated: false)
            }
            feedPage = nil
            return
        }
        guard feedPage == nil, nav.topViewController === conversation, conversation.view.window != nil, let shown = conversation.snapshot?.selected,
              shown.id == store.selected?.id, shown.thread == nil, let picture = conversation.view.snapshotView(afterScreenUpdates: false) else { return }
        let page = ChatFeedPage(picture: picture, title: shown.name)
        // Left before the chat was back in its place: the chat is left too.
        page.onLeft = { [weak self] in
            guard let self, self.conversation == nil else { return }
            self.leaveStore()
        }
        feedPage = page
        nav.setViewControllers(nav.viewControllers.flatMap { $0 === conversation ? [page, conversation] : [$0] }, animated: false)
    }
    /// The chat is gone while only the picture of its feed is there: the picture goes too.
    private func dropFeedPage() {
        guard let page = feedPage, let nav = page.navigationController, let under = pages(under: page, in: nav)?.last else { return }
        page.onLeft = nil; feedPage = nil
        afterTransition(of: nav) { [weak nav] in nav?.popToViewController(under, animated: true) }
    }
    /// What lies under a page in its stack, without the picture of the feed; nil for a page that is not there or is the first.
    private func pages(under page: UIViewController, in nav: UINavigationController) -> [UIViewController]? {
        guard let index = nav.viewControllers.firstIndex(of: page) else { return nil }
        let under = nav.viewControllers[..<index].filter { !($0 is ChatFeedPage) }
        return under.isEmpty ? nil : under
    }

    /// The conversation and the pages over it are no longer this host's to follow.
    private func forgetConversation() {
        if conversationElsewhere { ChatRuntime.shared.chatElsewhereChanged?(false) }
        if let sheet = commentsNav { comments?.suspend(stopAudio: false); comments = nil; commentsNav = nil; Self.putAway(sheet, animated: false) }
        conversation?.suspend(stopAudio: false)
        presenting = false
        conversationNav = nil; conversation = nil; leaveLayer(animated: false)
        groupPage = nil; groupModel = nil; memberPage = nil; member = nil
    }
    /// The swipe from the edge has dismissed the conversation; the store hears of it as it does of the back button.
    private func swipedAway(_ nav: UINavigationController?) {
        guard let nav, conversationNav === nav else { return }
        conversation?.suspend(stopAudio: false)
        conversationNav = nil; conversation = nil; leaveLayer(animated: false)
        leaveStore()
    }

    // MARK: Comments

    /// A post's comments, from «Прокомментировать» under it: a system sheet at half
    /// height over the feed, full height with the keyboard, away with a swipe down. Before it they replaced the feed in
    /// place and read as a chat of their own.
    private func showComments() {
        guard comments == nil, let session, let nav = conversationNav, nav.presentedViewController == nil, !presenting, nav.view.window != nil else { return }
        let controller = PairxChatController()
        controller.inSheet = true
        controller.onAction = { [weak self] event in
            // The close button tapped twice as the sheet goes: the second one left the chat beneath too.
            if event["action"] == "back", self?.session?.store.openThread?.isComments != true { return }
            self?.dispatcher?.handle(event)
        }
        controller.storyRing = list.storyRing
        controller.onStoryAvatar = list.onStoryAvatar
        controller.loadReaders = { [weak self] id in try await self?.loadReaders(id) ?? [] }
        controller.transfer = { [weak self] key in self?.session?.store.transfer(key) }
        controller.knownReaders = { [weak self] id in self?.knownReaders(id) }
        controller.recordings = session.store
        controller.sendPicked = { [weak self] ids, caption in self?.pickers.chooseAssets(ids, review: false, caption: caption) ?? false }
        controller.reviewPicked = { [weak self] ids, caption in self?.pickers.chooseAssets(ids, review: true, caption: caption) }
        controller.attachPage = { [weak self] page, back, close in self?.attachPage(page, back: back, close: close) }
        controller.onReadingPosition = { [weak self] conversation, thread, message, offset in
            self?.session?.store.rememberReading(conversation: conversation, thread: thread, message: message, offset: offset)
        }
        let sheetNav = UINavigationController(rootViewController: controller)
        sheetNav.isNavigationBarHidden = true
        sheetNav.delegate = self
        sheetNav.overrideUserInterfaceStyle = session.current.dark ? .dark : .light
        sheetNav.modalPresentationStyle = .pageSheet
        if let sheet = sheetNav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.delegate = self
        }
        controller.onExpand = { [weak sheetNav] in
            guard let sheet = sheetNav?.sheetPresentationController, sheet.selectedDetentIdentifier != .large else { return }
            sheet.animateChanges { sheet.selectedDetentIdentifier = .large }
        }
        controller.loadViewIfNeeded()
        comments = controller; commentsNav = sheetNav
        nav.present(sheetNav, animated: true)
    }
    /// The store left the comments (the close button, a jump elsewhere): the sheet goes, the feed beneath takes the history again.
    private func hideComments() {
        guard let sheetNav = commentsNav else { return }
        comments?.suspend(stopAudio: false)
        comments = nil; commentsNav = nil; feedHeld = true
        if let memberPage, sheetNav.viewControllers.contains(memberPage) { self.memberPage = nil; member = nil }
        guard sheetNav.presentingViewController != nil, !sheetNav.isBeingDismissed else { return }
        // Another post's comments asked for meanwhile open once this sheet has gone.
        Self.putAway(sheetNav, animated: true) { [weak self] in DispatchQueue.main.async { self?.render() } }
    }

    // MARK: Communities

    /// A community's pages, pushed into the list's stack as a conversation is (the bar's buttons flow from the
    /// list into the community and its chats and back): its row, the search, a link or a push. An open conversation gives way
    /// first; pages of another community already open give way to the one asked for. «Новое сообщество» is a sheet.
    func showCommunity(_ route: CommunityRoute) {
        guard let communities else { return }
        if conversationNav != nil || presenting { pendingCommunity = route; leaveStore(); return }
        // Another tab on screen without the stack over the tabs: the chats come first, the community once they appear.
        guard view.window != nil || stackNav !== listNav else {
            pendingCommunity = route
            if let account = session?.config.account { ChatRuntime.shared.sendEvent?("onShowChats", ["account": account]) }
            return
        }
        if presentedViewController != nil {
            if route == .create { stackNav.whenFree { [weak self] in self?.showCommunity(route) }; return }
            // A push or a link over a sheet did nothing at all: the sheet goes, then the community comes.
            uncover { [weak self] in self?.showCommunity(route) }
            return
        }
        if route == .create {
            let sheet = UIHostingController(rootView: CommunityRouteView(model: communities, route: .create))
            sheet.modalPresentationStyle = .pageSheet
            createSheet = sheet
            present(sheet, animated: true)
            return
        }
        let stack = stackNav
        // A second tap on its row as the page comes in.
        if route == comingCommunity, stack.transitionCoordinator != nil, stack.topViewController is CommunitySpacePage { return }
        comingCommunity = route
        let page = communityPage(route)
        communities.visible = true
        if stack === listNav { listNav.setNavigationBarHidden(false, animated: false) }
        // The chevron alone back to what is under it, as the system's pages have it on iOS 26.
        stack.topViewController?.navigationItem.backButtonDisplayMode = .minimal
        // Entered on a chat, the page comes at once and the chat slides in over it: one move, not two.
        let onChat: Bool = { if case .page(_, _?, _) = route { return session?.store.space(route.spaceID ?? "") != nil } else { return false } }()
        ready(page, in: stack)
        if communityPages.isEmpty { stack.pushViewController(page, animated: !onChat) }
        else { stack.setViewControllers(underCommunities + [page], animated: !onChat) }
    }
    /// A community's row tapped: its page, every chat and room of it with what goes on there, as Discord on a phone opens a
    /// server (one way, no choice of opening on a chat).
    func enterCommunity(_ id: String) { showCommunity(.page(id)) }

    /// The community's page last asked for, known while it slides in.
    private var comingCommunity: CommunityRoute?
    /// The community's info page over its chats. Tapped while a page still slides back, it comes right after that.
    private func pushCommunityInfo(_ model: CommunityModel, waited: Bool = false) {
        settleLeaving()
        guard let communities, conversationNav == nil, !(stackNav.topViewController is CommunityPageHost<CommunityInfoView>) else { return }
        if stackNav.transitionCoordinator != nil {
            guard !waited else { return }
            afterTransition(of: stackNav) { [weak self] in DispatchQueue.main.async { self?.pushCommunityInfo(model, waited: true) } }
            return
        }
        stackNav.topViewController?.navigationItem.backButtonDisplayMode = .minimal
        let bar = CommunityBar()
        let page = CommunityPageHost(CommunityInfoView(model: model, tab: communities, bar: bar), space: model.id, bar: bar, transparent: true)
        ready(page, in: stackNav)
        stackNav.pushViewController(page, animated: true)
    }
    /// The page drawn once before it is pushed, so its view hands the bar its title and buttons (CommunityBar.prepare)
    /// and they come in with the push, flowing from the page under it.
    private func ready(_ page: UIViewController, in stack: UINavigationController) {
        page.view.frame = stack.view.bounds
        page.view.layoutIfNeeded()
    }
    private func communityPage(_ route: CommunityRoute) -> UIViewController {
        let bar = CommunityBar()
        // The community's colour is behind the top of each of its pages: no bar background over it.
        let page = CommunityPageHost(CommunityRouteView(model: communities!, route: route, bar: bar), space: route.spaceID, bar: bar, transparent: true)
        page.onLeft = { [weak self] in self?.communityPageLeft() }
        return page
    }
    /// A community created or joined takes the place of the form or the preview it came from.
    private func replaceCommunityPage(_ route: CommunityRoute) {
        guard communities != nil else { return }
        if let sheet = createSheet {
            createSheet = nil
            sheet.dismiss(animated: true) { [weak self] in self?.showCommunity(route) }
            return
        }
        var stack = stackNav.viewControllers
        guard stack.last is CommunitySpacePage, conversationNav == nil else { showCommunity(route); return }
        stack[stack.count - 1] = communityPage(route)
        stackNav.setViewControllers(stack, animated: false)
    }
    /// I left the community or lost it: its pages go, with a chat of it open over them, back to what was under them.
    private func closeSpace(_ id: String) {
        let stack = stackNav.viewControllers
        guard let first = stack.firstIndex(where: { ($0 as? CommunitySpacePage)?.space == id }), first > 0 else { return }
        if presentedViewController != nil { dismiss(animated: true) }
        if let conversation, let index = stack.firstIndex(of: conversation), index > first {
            forgetConversation()
            leaveStore()
        }
        stackNav.popToViewController(stack[first - 1], animated: true)
    }
    /// Another account or the session's end: the pages go at once.
    private func closeCommunities() {
        createSheet?.dismiss(animated: false); createSheet = nil
        if !communityPages.isEmpty {
            if conversationNav === stackNav { forgetConversation() }
            stackNav.setViewControllers(underCommunities, animated: false)
        }
        communities?.visible = false
    }
    /// A community page went off the stack (back, a swipe): with none left the communities are no longer on screen.
    private func communityPageLeft() {
        communities?.visible = !communityPages.isEmpty
        // Left while a chat tapped on it waited for its first page: it does not slide in over the list.
        if let from = awaitedFrom, from is CommunitySpacePage, !stackNav.viewControllers.contains(from) { dropAwaited() }
        if conversationNav == nil { showPendingCommunity() }
    }
    private func showPendingCommunity() {
        guard let route = pendingCommunity, conversationNav == nil, !presenting else { return }
        pendingCommunity = nil
        showCommunity(route)
    }

    // MARK: Peer profile

    func navigationController(_ navigationController: UINavigationController, willShow viewController: UIViewController, animated: Bool) {
        // The tab bar is no one's to hide: the pages go over it, in the stack over the tabs.
        if viewController === list { refreshList() }
    }
    func navigationController(_ navigationController: UINavigationController, didShow viewController: UIViewController, animated: Bool) {
        // A swipe or the system's back button left the conversation: the store hears of it as of the chat's own back button.
        if navigationController === listNav {
            // Not a chat on its way in: a push that cut a pop short reports the pop's end before the chat is in the stack.
            if conversationNav === listNav, !presenting, let conversation, !listNav.viewControllers.contains(conversation) {
                swipedAway(listNav)
                groupPage = nil; groupModel = nil; memberPage = nil; member = nil
            }
            communities?.visible = !communityPages.isEmpty
            if conversationNav == nil { showPendingCommunity() }
        }
        // The comments sheet holds only a member's page over them: the conversation's pages are not in it.
        if navigationController === commentsNav {
            if let memberPage, !navigationController.viewControllers.contains(memberPage) { self.memberPage = nil; member = nil }
            return
        }
        pagesLeft(navigationController)
    }
    /// The conversation's pages no longer in its stack (popped back to the chat) are closed for the store too.
    private func pagesLeft(_ navigationController: UINavigationController) {
        // The pages are in the layer over the chat, not in the chat's own stack.
        if let pageLayer, navigationController !== pageLayer { return }
        if let groupPage, !navigationController.viewControllers.contains(groupPage) { closedGroupPage() }
        if let memberPage, !navigationController.viewControllers.contains(memberPage) { self.memberPage = nil; member = nil }
        guard let profile, !navigationController.viewControllers.contains(profile) else { return }
        self.profile = nil
        session?.store.closeInfo()
    }

    // MARK: A chat in another tab's stack

    /// «Написать» on a friend's page in the profile: the chat is pushed over that page,
    /// in that tab's own stack — the bar's buttons flow into the chat's, the swipe back returns to the page, the tab stays.
    /// One conversation is open at a time: one already open (here or in the chats) gives way first. The chat runs as if its
    /// tab were in front (`chatElsewhereChanged`) before `open` asks for it, as a chat not yet made needs that.
    func openChat(in nav: UINavigationController, _ open: @escaping () -> Void) {
        guard let session else { open(); return }
        // A second tap as the chat comes in: it is not taken out and pushed again.
        if presenting, conversationNav === nav { open(); return }
        if let current = conversation, let currentNav = conversationNav {
            forgetConversation()
            if let under = pages(under: current, in: currentNav) { currentNav.setViewControllers(under, animated: false) }
            leaveStore()
        }
        arrivalNav = nav
        ChatRuntime.shared.chatElsewhereChanged?(true)
        Task { @MainActor [weak session] in
            for _ in 0..<30 where session?.store.active != true { try? await Task.sleep(nanoseconds: 50_000_000) }
            open()
        }
    }
    /// The chat in another tab's stack was left by its back button or a swipe: the store hears of it as of the chat's own.
    private func leftElsewhere(_ controller: PairxChatController?) {
        guard let controller, conversation === controller else { return }
        let left = lastConversationID
        // Back from a thread leads to its feed; left past it (the back button's menu), the chat is left with its thread.
        let toFeed = feedPage.map { conversationNav?.viewControllers.contains($0) == true } ?? true
        forgetConversation()
        // Another one was asked for as this one went: it stays chosen.
        if let left, session?.store.selected?.id != left { render() } else { leaveStore(toFeed: toFeed) }
        showPendingCommunity()
    }

    func showProfile() {
        if waitsForLayer(then: { [weak self] in self?.showProfile() }) { return }
        guard let session, let selected = session.store.selected, !selected.isGroup, let nav = conversationNav, profile == nil else { return }
        session.store.info()
        let over = ProfileOverChat.available && nav.presentedViewController == nil
        let controller: PairxProfilePage
        if selected.is_saved {
            controller = PairxNotesProfileController()
        } else {
            let page = PairxProfileController()
            page.pushesShared = true
            page.opensFromChat = true
            controller = page
        }
        controller.onAction = { [weak self] action, id, text in self?.profileAction(action, id: id, text: text) }
        controller.onMediaForward = { [weak self] id in self?.forwardProfileMedia(id) }
        friendNotice = ""
        controller.overChat = over
        controller.apply(ChatViewStateBuilder.profile(session: session, conversation: selected, busy: friendBusy))
        profile = controller
        open(controller, over: over, in: nav)
    }
    /// The chat's page grows out of the header's photo: on a layer over the chat, or pushed where there is no such layer.
    private func open(_ page: UIViewController, over: Bool, in nav: UINavigationController) {
        guard #available(iOS 18.0, *), over else {
            zoomsFromHeader(page)
            nav.pushViewController(page, animated: true)
            return
        }
        let layer = ProfileOverChat(page: page, dark: session?.current.dark == true) { [weak self] in self?.conversation?.header.zoomSource }
        // A member's page pushed over the group's: its swipe back is heard here (`pagesLeft`).
        layer.delegate = self
        layer.onClosed = { [weak self, weak layer] in
            guard let self, self.pageLayer === layer else { return }
            self.pageLayer = nil
            self.profile = nil; self.memberPage = nil; self.member = nil
            self.groupPage = nil; self.groupModel = nil
            if self.session?.store.infoOpen == true { self.session?.store.closeInfo() }
        }
        pageLayer = layer
        nav.view.endEditing(true)
        nav.present(layer, animated: true)
    }
    /// The header tapped while the page before, or a sheet, is still on its way out: the new one opens once it has gone.
    private func waitsForLayer(then: @escaping () -> Void) -> Bool {
        guard let nav = conversationNav, nav.presentedViewController?.isBeingDismissed == true else { return false }
        let chat = session?.store.selected?.id
        nav.whenFree { [weak self] in if self?.session?.store.selected?.id == chat { then() } }
        return true
    }
    /// The page is no longer the host's; its layer goes with whatever is over it.
    private func leaveLayer(animated: Bool) {
        profile = nil
        guard let layer = pageLayer else { return }
        pageLayer = nil
        memberPage = nil; member = nil
        layer.presentingViewController?.dismiss(animated: animated)
        // Asked while the page was still growing and not taken: again once it has grown.
        if layer.isBeingPresented, !layer.isBeingDismissed { Self.putAway(layer, animated: animated) }
    }
    /// A page opened from the chat's header grows out of its photo and folds back into it, as Messages' contact page does: the system's zoom transition, the same on the way back by the button and under the finger.
    private func zoomsFromHeader(_ page: UIViewController) {
        guard #available(iOS 18.0, *) else { return }
        page.preferredTransition = .zoom { [weak self] _ in self?.conversation?.header.zoomSource }
    }
    // MARK: Groups

    func showGroupInfo() {
        if waitsForLayer(then: { [weak self] in self?.showGroupInfo() }) { return }
        guard let session, let selected = session.store.selected, selected.isGroup, let nav = conversationNav, groupPage == nil else { return }
        let over = ProfileOverChat.available && nav.presentedViewController == nil
        let model = GroupInfoModel(session: session, id: selected.id)
        // «Показать в чате» on shared media: the conversation scrolls to it, as from a profile. A tap opens it in place.
        model.onJump = { [weak self, weak session] id in session?.store.mediaJump(id); self?.popGroupPage() }
        model.onSearch = { [weak self] in self?.popGroupPage(); self?.searchChat() }
        model.onMember = { [weak self, weak session] m in
            // A bot's page is its own: asked first, so the page opens with its description and commands.
            guard m.isBot, let store = session?.store else { self?.showMemberProfile(m.id, known: (m.name, m.mobile_account_id, m.username)); return }
            Task { @MainActor in
                let page = self?.groupPage
                _ = try? await store.botInfo(userID: m.id)
                // The group's page was left meanwhile: the bot's does not come up over whatever is there now.
                guard let page, self?.groupPage === page, page.navigationController?.topViewController === page else { return }
                self?.showMemberProfile(m.id, known: (m.name, m.mobile_account_id, m.username))
            }
        }
        model.onOpenPhoto = { [weak self] id in self?.openGroupPhoto(id) ?? false }
        model.onMedia = { [weak self] id, action in self?.openGroupMedia(id, action: action) }
        model.onForward = { [weak self] id in self?.forwardProfileMedia(id) }
        let page = GroupPageController(rootView: GroupInfoScreen(model: model, overChat: over) { [weak self] in self?.popGroupPage() })
        page.view.backgroundColor = over ? .clear : .appBackground
        page.onBack = { [weak self] in self?.popGroupPage() }
        // A round video's bar leads to its message, as from the chat's bar.
        page.configureVoice(account: session.store.account, dark: session.current.dark) { [weak model] item in model?.jump(String(item.messageId)) }
        groupPage = page; groupModel = model
        model.storeChanged()
        page.bind(model)
        open(page, over: over, in: nav)
    }
    /// A photo of the group page's media in the conversation's viewer, paging through the page's photos oldest first;
    /// «Показать в чате» in it goes to the message as a tap on the page did.
    private func openGroupPhoto(_ id: String) -> Bool {
        guard let session, let page = groupPage, let group = session.store.selected, group.isGroup, !page.isCovered else { return false }
        let store = session.store, origin = store.media?.origin
        // In a group each photo is signed by whoever sent it. In the grid's own order (the server's, newest first):
        // the one to the right of a cell there is the next one to the right here.
        let items = store.infoItems.filter { $0.conversation_id == group.id }.compactMap { m in
            PhotoViewerItem(ChatViewStateBuilder.message(m, in: group, selfID: store.selfID, origin: origin, account: store.account, demoURL: session.demoAttachment(m), demoPoster: session.demoPoster(m)),
                            selfID: store.selfID, peer: m.sender_name ?? group.name)
        }
        guard let viewer = PhotoViewerController(items: items, current: id) else { return false }
        viewer.actions.showInChat = { [weak self] id in self?.groupModel?.jump(id) }
        if store.connected { viewer.actions.forward = { [weak self] id in self?.forwardProfileMedia(id) } }
        page.whenFree { [weak page] in page?.present(viewer, animated: false) }
        return true
    }
    /// A file of the group page opened, shared or saved to Files: downloaded first (AttachmentStore, its ring on the row),
    /// then handed over only if the page is still the one on screen — as on a person's page of shared things.
    private func openGroupMedia(_ id: String, action: GroupInfoModel.MediaAction) {
        guard let session, let model = groupModel, let page = groupPage, let group = session.store.selected, group.isGroup,
              let m = session.store.infoItems.first(where: { $0.id == id && $0.conversation_id == group.id }),
              let url = model.attachment(m) else { groupModel?.notice = Strings.Profile.attachmentOpenFailed; return }
        let message = model.presentation(m)
        Task { [weak self, weak page, weak model] in
            do {
                let file = try await PairxSharedMediaController.localFile(message, url: url)
                guard let self, let page, let model, self.groupPage === page, page.view.window != nil, page.presentedViewController == nil,
                      page.navigationController?.topViewController === page else { return }
                switch action {
                case .open:
                    let mine = message.sender_id == session.store.selfID
                    let author = message.forward_sender_name ?? (mine ? Strings.Chat.you : message.sender_name ?? group.name)
                    let forward: ((String) -> Void)? = session.store.connected ? { [weak self] id in self?.forwardProfileMedia(id) } : nil
                    // A picture sent as a file in the photo viewer, alone; any other file as a page (DocumentReaderController).
                    if let viewer = PhotoViewerController.imageFile(file, message: message, author: author, mine: mine) {
                        viewer.actions.showInChat = { [weak model] id in model?.jump(id) }
                        if let forward { viewer.actions.forward = forward }
                        page.present(viewer, animated: false)
                    } else {
                        var actions = DocumentReaderController.Actions()
                        actions.showInChat = { [weak model] in model?.jump(id) }
                        if let forward { actions.forward = { forward(id) } }
                        DocumentReaderController(file: file, name: message.media?.name, author: author, dark: session.current.dark, actions: actions).show(from: page)
                    }
                case .share:
                    let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
                    sheet.popoverPresentationController?.sourceView = page.view
                    page.present(sheet, animated: true)
                case .save:
                    page.present(UIDocumentPickerViewController(forExporting: [file], asCopy: true), animated: true)
                }
            } catch {
                // A download stopped by a second tap on its row is no failure.
                guard let self, let model, self.groupModel === model, model.stopped.remove(id) == nil else { return }
                model.notice = Strings.Profile.attachmentOpenFailed
            }
        }
    }
    @discardableResult func popGroupPage() -> Bool {
        guard let groupPage, let nav = conversationNav else { return false }
        if pageLayer != nil {
            leaveLayer(animated: true)
            closedGroupPage()
            return true
        }
        // With a member's page over it, both go: popping only the top one left this group's page over the next chat.
        Self.pop(groupPage, in: nav)
        closedGroupPage()
        return true
    }
    /// The page used the conversation's media list for its tabs; that list closes with it.
    private func closedGroupPage() {
        groupPage = nil; groupModel = nil
        if profile == nil, session?.store.infoOpen == true { session?.store.closeInfo() }
    }
    /// Who of the group has read my message, with its reactions (MessageSeenSheet); the names its menu asked for open
    /// at once. A person opens their page.
    func showReaders(_ messageID: String) {
        overChat { [weak self] session, nav in
            guard let self else { return }
            nav.present(self.chatSheet(MessageSeenSheet(session: session, messageID: messageID, readers: session.store.knownReaders(messageID)) { [weak self, weak nav] id in
                nav?.dismiss(animated: true) { self?.showMemberProfile(id) }
            }), animated: true)
        }
    }
    /// Who has read my message, for its menu (PairxChatController.seenAction); the store keeps it for the sheet a tap opens.
    func loadReaders(_ messageID: String) async throws -> [ReactionFace] {
        guard let session else { return [] }
        let account = session.store.account
        let readers = try await session.store.readers(messageID)
        guard self.session === session, session.store.account == account else { return [] }
        return Self.faces(readers, session)
    }
    /// The same as last answered: the menu opens with it.
    private func knownReaders(_ messageID: String) -> [ReactionFace]? {
        guard let session else { return nil }
        return session.store.knownReaders(messageID).map { Self.faces($0, session) }
    }
    private static func faces(_ readers: [GroupReader], _ session: ChatSession) -> [ReactionFace] {
        readers.map { ReactionFace(id: $0.id, name: $0.name, avatar: session.avatars.url(for: $0.mobile_account_id)) }
    }

    /// Who put the reactions of a message; a person opens their page.
    func showReactors(_ messageID: String, emoji: String?) {
        overChat { [weak self] session, nav in
            guard let self else { return }
            nav.present(self.chatSheet(ReactorsSheet(session: session, messageID: messageID, emoji: emoji) { [weak self, weak nav] id in
                nav?.dismiss(animated: true) { self?.showMemberProfile(id) }
            }), animated: true)
        }
    }

    /// A SwiftUI sheet over the chat, all alike: the chat's theme and the brand accent (some had the system blue),
    /// half height with a grabber unless it is a form of its own (a new poll, the app picker).
    func chatSheet<V: View>(_ root: V, detents: Bool = true) -> UIViewController {
        let dark = session?.current.dark == true
        let sheet = UIHostingController(rootView: root.pairxTint().environment(\.colorScheme, dark ? .dark : .light))
        if detents {
            sheet.sheetPresentationController?.detents = [.medium(), .large()]
            sheet.sheetPresentationController?.prefersGrabberVisible = true
        }
        return sheet
    }

    /// An invite link opened from outside or tapped in a message: the sheet that shows the group,
    /// once nothing else is presented over the chat.
    private func showInviteIfAny() {
        guard let session, session.store.invite != nil, view.window != nil else { return }
        let presenter = chatPresenter ?? self
        // Tapped as the last sheet goes: nothing would draw the chat again after it, and the invite waited for the next change.
        if presenter.presentedViewController?.isLeaving == true { presenter.whenFree(tap: false) { [weak self] in self?.showInviteIfAny() }; return }
        guard presenter.presentedViewController == nil, let code = session.store.takeInvite() else { return }
        presenter.present(chatSheet(GroupInviteSheet(session: session, code: code)), animated: true)
    }
    /// «Новый опрос» in the open group.
    func showPollComposer() {
        overChat { [weak self] _, nav in
            guard let self, let composer = self.pollComposer() else { return }
            nav.present(self.chatSheet(composer, detents: false), animated: true)
        }
    }
    private func pollComposer() -> PollComposer? {
        guard let session, let group = session.store.selected, group.isGroup else { return nil }
        return PollComposer(protected: group.isProtected || GroupInfoModel.demoE2EE) { draft in
            // Another chat opened under it meanwhile (a banner tapped): the poll goes to its own group, which comes back.
            if session.store.selected?.id != group.id { session.store.openConversation(id: group.id) }
            guard session.store.selected?.id == group.id, session.store.outboxReady else { return Strings.Store.waitConnection }
            guard session.store.hasRoomForWords() else { return Strings.Store.waitSending }
            session.store.sendPoll(draft)
            return nil
        }
    }
    /// A screen of the «+» sheet, shown in it (AttachSheetController); nil when it cannot open now.
    func attachPage(_ page: AttachPage, back: @escaping () -> Void, close: @escaping ((() -> Void)?) -> Void) -> UIViewController? {
        guard let session, let chat = session.store.selected else { return nil }
        switch page {
        case .file: return pickers.documentPage(back: back) { close(nil) }
        case .files:
            return FilesChatSend.page(in: chat, preview: ChatDriveCell.preview, back: back, close: close) { [weak self] url in self?.pickers.send(file: url, to: chat.id) }
        case .poll: return pollComposer().map { chatSheet($0.environment(\.attachBack, back), detents: false) }
        case .app:
            guard let backend = AppsRuntime.shared.backend else { return nil }
            let store = session.store
            return chatSheet(AppPickerSheet(backend: backend) { app in store.sendApp(app) }.environment(\.attachBack, back), detents: false)
        }
    }
    /// «Приложение» in the attachments: one's apps or a new one from code; the choice goes to the open chat.
    func showAppPicker() {
        overChat { [weak self] session, nav in
            guard let self, session.store.selected != nil, let backend = AppsRuntime.shared.backend else { return }
            let store = session.store
            nav.present(self.chatSheet(AppPickerSheet(backend: backend) { app in store.sendApp(app) }, detents: false), animated: true)
        }
    }
    /// An app of the catalog found in the search of chats, or the whole catalog with the same words: «Открыть» in
    /// one's own context, «Отправить» through the chat picker of «Переслать».
    func showCatalog(_ app: CatalogApp?, query: String) { whenFree { [weak self] in self?.presentCatalog(app, query: query) } }
    private func presentCatalog(_ app: CatalogApp?, query: String) {
        guard let session, let backend = AppsRuntime.shared.backend, presentedViewController == nil else { return }
        let dark = session.current.dark
        let open: (CatalogApp) -> Void = { app in
            guard let presenter = AppsRuntime.topController() else { return }
            AppsRuntime.shared.open(appID: app.id, dark: dark, from: presenter, known: app)
        }
        let send: ((CatalogApp) -> Void)? = session.store.appsSupported ? { [weak self] app in self?.sendCatalogApp(AppRef(id: app.id, name: app.name)) } : nil
        // «Все приложения»: the apps' screen the attachments have, with the same words, «Отправить» through a choice of chat.
        guard let app else {
            let screen = AppPickerSheet(backend: backend, initialQuery: query) { [weak self] app in self?.sendCatalogApp(app) }
            present(UIHostingController(rootView: screen.environment(\.colorScheme, dark ? .dark : .light)), animated: true)
            return
        }
        let page = AnyView(AppCatalogPage(app: app, send: send, open: open))
        let sheet = UIHostingController(rootView: AnyView(
            NavigationStack {
                page.toolbar { ToolbarItem(placement: .cancellationAction) { Button(Strings.Common.close) { [weak self] in self?.dismiss(animated: true) } } }
            }
            .pairxTint()
            .environment(\.colorScheme, dark ? .dark : .light)))
        present(sheet, animated: true)
    }

    private func sendCatalogApp(_ app: AppRef) {
        // The apps' screen closes itself after a choice; a catalog page is closed here.
        let close: (@escaping () -> Void) -> Void = { [weak self] done in
            guard let self else { return }
            if self.isCovered { self.dismiss(animated: true) { [weak self] in self?.whenFree(done) } } else { self.whenFree(done) }
        }
        close { [weak self] in
            guard let self, let session = self.session else { return }
            let picker = UIHostingController(rootView: AnyView(EmptyView()))
            picker.rootView = AnyView(ForwardPicker(session: session) { [weak self, weak picker] target in
                picker?.dismiss(animated: true) {
                    guard let session = self?.session, let destination = target ?? session.store.saved else { return }
                    session.store.open(destination)
                    session.store.sendApp(app)
                }
            } cancel: { [weak picker] in picker?.dismiss(animated: true) }
                .pairxTint().environment(\.colorScheme, session.current.dark ? .dark : .light))
            picker.sheetPresentationController?.detents = [.medium(), .large()]
            picker.sheetPresentationController?.prefersGrabberVisible = true
            self.present(picker, animated: true)
        }
    }

    /// The app of a chat message, full screen.
    func showApp(_ messageID: String, author: String?) {
        guard let session, let nav = chatPresenter else { return }
        AppsRuntime.shared.openInChat(messageID: messageID, author: author, dark: session.current.dark, from: nav)
    }
    /// An open poll's results with who voted for what.
    func showPollResults(_ messageID: String) {
        overChat { [weak self] session, nav in
            guard let self else { return }
            nav.present(self.chatSheet(PollResultsSheet(session: session, messageID: messageID)), animated: true)
        }
    }

    /// «Закреплённые сообщения» of the open chat, from the pinned bar.
    func showPinnedList() {
        overChat { [weak self] session, nav in
            guard let self, session.store.selected != nil else { return }
            let model = PinnedMessagesModel()
            self.pinnedModel = model
            nav.present(self.chatSheet(PinnedMessagesSheet(session: session, model: model) { [weak self] id in self?.dispatcher?.handle(["action": "jump", "id": id,
                "account": session.store.account, "conversation": session.store.selected?.id ?? ""]) }), animated: true)
        }
    }

    /// «Ветки» of the open community's chat, from its «…».
    func showThreads() {
        overChat { [weak self] session, nav in
            guard let self, session.store.selected?.isSection == true else { return }
            nav.present(self.chatSheet(ThreadsSheet(session: session)), animated: true)
        }
    }

    /// «Правила сообщества» of the open chat's community, from its closed field.
    func showCommunityRules() {
        overChat { [weak self] session, nav in
            guard let self, let communities = self.communities, let id = session.store.selected?.space_id, session.store.space(id) != nil else { return }
            nav.present(self.chatSheet(RulesSheet(model: CommunityModel(id: id, tab: communities))), animated: true)
        }
    }

    /// «Отложенные сообщения» of the open chat (in «Избранное» — «Напоминания»), from the calendar by the field.
    func showScheduledList() {
        overChat { [weak self] session, nav in
            guard let self, let chat = session.store.selected else { return }
            let model = ScheduledMessagesModel()
            self.scheduledModel = model
            nav.present(self.chatSheet(ScheduledMessagesSheet(session: session, conversation: chat.id, saved: chat.is_saved, model: model)), animated: true)
        }
    }

    /// «Заявки на вступление» of the open group, from the bar over it.
    func showJoinRequests() {
        overChat { [weak self] session, nav in
            guard let self, let group = session.store.selected, group.isGroup else { return }
            nav.present(self.chatSheet(NavigationStack { GroupJoinRequestsRoot(model: GroupInvitesModel(session: session, id: group.id)) }), animated: true)
        }
    }

    /// «Удалить сообщение» for a moderator: the message, everything its author wrote, a
    /// restriction or a ban and a spam report, in one sheet.
    func showModeration(_ messageID: String) {
        overChat { [weak self] session, nav in
            guard let self, let group = session.store.selected, group.isGroup,
                  let message = session.store.messages.first(where: { $0.id == messageID && $0.conversation_id == group.id }),
                  message.sender_id != session.store.selfID, message.service == nil else { return }
            nav.present(self.chatSheet(GroupModerationSheet(session: session, conversation: group, message: message)), animated: true)
        }
    }

    /// A group member's profile, opened from their avatar, name or a mention: the person's page every door opens
    /// (PersonProfile). What the conversation already knows shows at once; the server adds the rest.
    /// `known`: what the group page already shows of them.
    func showMemberProfile(_ user: String, known page: (name: String, account: String?, username: String?)? = nil) {
        guard let session, let group = session.store.selected, group.isGroup else { return }
        let known = session.store.messages.last { $0.sender_id == user }
        showPerson(.init(user: user, account: page?.account ?? known?.sender_account_id, name: page?.name ?? known?.sender_name ?? Strings.ChatSearch.member,
                         username: page?.username))
    }

    /// A person's page from anywhere in the chats: pushed over the open conversation, else sliding in over the list.
    func showPerson(_ known: PersonProfile.Known) {
        guard let session, known.user != session.store.selfID else { return }
        // Over a community's pages too, from its members: pushed into the stack once their sheet has gone.
        if conversationNav == nil, !communityPages.isEmpty, let sheet = presentedViewController {
            if sheet.isBeingDismissed { stackNav.whenFree { [weak self] in self?.showPerson(known) }; return }
            sheet.dismiss(animated: true) { [weak self] in self?.showPerson(known) }
            return
        }
        if conversationNav != nil || !communityPages.isEmpty {
            guard let nav = chatPresenter ?? (conversationNav == nil ? stackNav : nil) else { return }
            // The person before is still sliding away.
            if let left = memberPage, Self.going(left, from: nav) { memberPage = nil; member = nil }
            guard memberPage == nil, profile == nil else { return }
            let controller = PairxProfileController()
            controller.pushesShared = true
            let person = PersonProfile(session: session, known: known)
            person.close = { [weak self] in self?.popMemberPage() }
            // Into the personal chat with them, as from a profile in Telegram.
            // Over a group's page the whole layer folds away with the group's chat: no slide back within it first.
            person.openChat = { [weak self] then in if self?.pageLayer == nil { self?.popMemberPage() }; then() }
            person.onChange = { [weak self] in self?.render() }
            controller.onAction = { [weak person] action, id, text in person?.handle(action, id, text) }
            controller.apply(person.snapshot())
            member = person; memberPage = controller
            nav.pushViewController(controller, animated: true)
            person.load()
            return
        }
        guard personNav == nil || personNav?.isBeingDismissed == true, !presenting, view.window != nil else { return }
        // Tapped while the person before, or a sheet, is still on its way out.
        if presentedViewController != nil { whenFree { [weak self] in self?.showPerson(known) }; return }
        guard personNav == nil else { return }
        let controller = PairxProfileController()
        let person = PersonProfile(session: session, known: known)
        let nav = UINavigationController(rootViewController: controller)
        nav.isNavigationBarHidden = true
        nav.modalPresentationStyle = .overFullScreen
        nav.modalPresentationCapturesStatusBarAppearance = true
        controller.pushesShared = true
        let transition = ConversationTransition()
        transition.install(on: nav)
        transition.swipeAllowed = { [weak nav] in nav?.viewControllers.count == 1 }
        transition.onSwipedAway = { [weak self, weak nav] in if let self, self.personNav === nav { self.closedPerson() } }
        person.close = { [weak self] in self?.closePerson(animated: true) }
        // The chat opens over the list once the page is gone, as from the list itself.
        person.openChat = { [weak self] then in
            guard let self, let nav = self.personNav else { then(); return }
            self.closedPerson()
            Self.putAway(nav, animated: false) { then() }
        }
        person.onChange = { [weak controller, weak person] in if let person { controller?.apply(person.snapshot()) } }
        controller.onAction = { [weak person] action, id, text in person?.handle(action, id, text) }
        controller.apply(person.snapshot())
        self.person = person; personNav = nav; personTransition = transition
        present(nav, animated: true)
        person.load()
    }
    private func closePerson(animated: Bool) {
        guard let nav = personNav else { return }
        let transition = personTransition
        closedPerson()
        if transition?.interacting == true { transition?.finishInteraction() } else {
            // The navigation keeps its transition weakly: it is held until the page has gone.
            Self.putAway(nav, animated: animated) { _ = transition }
        }
    }
    private func closedPerson() { personNav = nil; personTransition = nil; person = nil }
    @discardableResult func popMemberPage() -> Bool {
        guard let memberPage, let nav = chatPresenter ?? stackNav as UINavigationController? else { return false }
        self.memberPage = nil; member = nil
        Self.pop(memberPage, in: nav)
        return true
    }
    /// The page and whatever was opened over it leave the stack together.
    private static func pop(_ page: UIViewController, in nav: UINavigationController) {
        if let index = nav.viewControllers.firstIndex(of: page), index > 0 { nav.popToViewController(nav.viewControllers[index - 1], animated: true) }
    }

    /// Members, then the name; the new group opens once the sheet is gone.
    /// «Новый чат»: a sheet over the list with a new group, friends and the people of
    /// my dialogs, and search. The dialog with the person picked opens once the sheet has gone.
    func showNewChat() { whenFree { [weak self] in self?.presentNewChat() } }
    private func presentNewChat() {
        guard let session, presentedViewController == nil else { return }
        let sheet = UIHostingController(rootView: AnyView(EmptyView()))
        let community: () -> Void = { [weak self, weak sheet] in sheet?.dismiss(animated: true) { self?.showCommunity(.create) } }
        sheet.rootView = AnyView(NewChatFlow(session: session, community: community) { [weak self, weak sheet, weak session] person in
            sheet?.dismiss(animated: true) {
                if let person { session?.store.create(person: person) }
                self?.render()
            }
        }.pairxTint().environment(\.colorScheme, session.current.dark ? .dark : .light))
        present(sheet, animated: true)
    }

    /// «Поиск» on a person's or a group's page: the chat's search opens once the page has gone back to it, so its field
    /// comes in over the chat, not over the page leaving.
    private func searchChat() {
        guard let session, let stack = conversationNav else { return }
        // The person's page is a layer over the chat: its own way out is awaited.
        let nav = stack.presentedViewController as? ProfileOverChat ?? stack
        let open = { [weak session] in session?.store.openSearch() }
        if let coordinator = nav.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { context in if !context.isCancelled { open() } }
        } else { open() }
    }

    @discardableResult func popProfile() -> Bool {
        guard let profile, let nav = conversationNav else { return false }
        if pageLayer != nil {
            leaveLayer(animated: true)
            if session?.store.infoOpen == true { session?.store.closeInfo() }
            return true
        }
        self.profile = nil
        // With the page of shared things over it, both go.
        if let index = nav.viewControllers.firstIndex(of: profile), index > 0 { nav.popToViewController(nav.viewControllers[index - 1], animated: true) }
        if session?.store.infoOpen == true { session?.store.closeInfo() }
        return true
    }
    private func profileAction(_ action: String, id: String, text: String) {
        guard let session, let selected = session.store.selected else { return }
        let store = session.store
        switch action {
        case "addFriend", "removeFriend": friendAction(action, peer: selected)
        case "noteSaved": render()
        case "back", "message": popProfile()
        case "searchChat": popProfile(); searchChat()
        case "mute": store.setConversationPreference("mute", text == "true" ? true : text == "false" ? false : nil)
        case "pin": store.setConversationPreference("pin", text == "true" ? true : text == "false" ? false : nil)
        case "block": store.block()
        case "botCommand":
            guard let info = store.knownBot(selected), let command = info.commands.first(where: { $0.command == text }) else { return }
            popProfile()
            store.sendBotCommand(command, of: info)
        case "botInline":
            guard let info = store.knownBot(selected) else { return }
            Task { do { try await store.setInlineAllowed(text == "true", username: info.username) } catch { store.setError((error as? ChatError)?.message ?? Strings.Store.settingFailed) } }
        case "botRestart":
            popProfile()
            Task { do { try await store.restartBot(selected) } catch { store.setError((error as? ChatError)?.message ?? Strings.Store.blockFailed) } }
        case "call": CallCenter.shared.call(selected, video: text == "video")
        case "autoDelete": if let seconds = Int(text) { store.changeAutoDelete(seconds) }
        case "report": if let reason = ReportReason(rawValue: text) { store.report(.conversation(selected.id), reason: reason) }
        case "mediaCategory": if let category = MediaCategory(rawValue: text) { store.mediaCategory(category) }
        case "mediaMore": store.mediaMore()
        case "mediaRetry": store.mediaRetry()
        case "mediaJump": store.mediaJump(id)
        // An invite among the shared links: its sheet, as from a message (PairxSharedMediaController.openLink).
        case "invite": if let code = InviteCode.parse(text) { store.openInvite(code) }
        case "voiceMessage": store.openMessage(id, in: text)
        default: break
        }
    }

    /// Adds or removes a one-way contact directly from the peer profile.
    private func friendAction(_ action: String, peer: Conversation) {
        guard let session, let account = peer.mobile_account_id, !account.isEmpty, let run = ChatRuntime.shared.friendAction, !friendBusy else { return }
        let change: FriendsChange = action == "addFriend" ? .addAccount(account) : .remove(account)
        let owner = session.config.account
        friendBusy = true; friendNotice = ""; render()
        Task { [weak self] in
            do { try await run(owner, change) } catch {
                self?.friendNotice = (error as? ApiError)?.message ?? Strings.Friends.changeFailed
            }
            self?.friendBusy = false; self?.render()
        }
    }

    /// A photo or file of the profile's media goes to another chat through the same sheet.
    private func forwardProfileMedia(_ id: String) {
        // The page of shared things when it is open over the profile, else the profile; or the group's page.
        guard let session, let selected = session.store.selected,
              let base = profile.map({ $0.navigationController?.topViewController ?? $0 }) ?? groupPage,
              session.store.infoItems.contains(where: { $0.id == id && $0.conversation_id == selected.id }) else { return }
        let sheet = UIHostingController(rootView: AnyView(EmptyView()))
        sheet.rootView = AnyView(ForwardPicker(session: session) { [weak self, weak presenterBase = base, weak session] target in
            // Everything over the profile goes (the sheet, and the photo viewer when the forward came from it).
            presenterBase?.dismiss(animated: true) {
                guard let self, let session, self.session === session,
                      session.store.selected?.id == selected.id, session.store.infoOpen else { return }
                session.store.forwardMedia(id, to: target)
            }
        } cancel: { [weak sheet] in sheet?.dismiss(animated: true) }
            .pairxTint().environment(\.colorScheme, session.current.dark ? .dark : .light))
        sheet.sheetPresentationController?.detents = [.medium(), .large()]
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        // Over the photo viewer when the forward comes from it.
        var presenter: UIViewController = base
        while let top = presenter.presentedViewController, !top.isBeingDismissed { presenter = top }
        presenter.whenFree { [weak presenter] in presenter?.present(sheet, animated: true) }
    }
}

extension ChatHostController: UISheetPresentationControllerDelegate {
    /// The comments swiped away: the store closes them as the close button does.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard presentationController.presentedViewController === commentsNav else { return }
        comments?.suspend(stopAudio: false)
        comments = nil; commentsNav = nil; feedHeld = true
        memberPage = nil; member = nil
        if session?.store.openThread?.isComments == true { session?.store.back() }
    }
}

/// A community's page in the list's stack, and which community it belongs to (ChatHostController.closeSpace).
protocol CommunitySpacePage: UIViewController { var space: String? { get } }
/// Typed, not `AnyView`: a hosting controller of an erased view did not bridge its title and buttons into UIKit's bar.
final class CommunityPageHost<Content: View>: UIHostingController<Content>, CommunitySpacePage {
    let space: String?
    private let bar: CommunityBar
    /// Off its stack (back, a swipe): the stack over the tabs is SwiftUI's, its delegate is not the host's to have.
    var onLeft: (() -> Void)?
    /// No bar background over the top of the page, where the community's colour is (its info page, a preview).
    private let transparent: Bool
    init(_ content: Content, space: String?, bar: CommunityBar, transparent: Bool = false) {
        self.space = space
        self.transparent = transparent
        self.bar = bar
        super.init(rootView: content)
        bar.page = self
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        bar.prepare?()
        SystemNavigationBar.appear(self, animated: animated, transparent: transparent)
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        bar.restore()
    }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent { onLeft?() }
    }
}

/// A picture of a chat's feed under the thread open over it (`ChatHostController.syncFeedPage`).
private final class ChatFeedPage: UIViewController {
    var onLeft: (() -> Void)?
    init(picture: UIView, title: String) {
        super.init(nibName: nil, bundle: nil)
        self.title = title
        navigationItem.titleView = UIView()
        navigationItem.backButtonDisplayMode = .minimal
        view.addSubview(picture)
        picture.frame = view.bounds
        picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.accessibilityElementsHidden = true
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isMovingFromParent { onLeft?() }
    }
}
