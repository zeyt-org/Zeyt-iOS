import SwiftUI
import UIKit

// MARK: - Stories in the chat tab

extension ChatHostController {
    func setUpStories(_ session: ChatSession) {
        let kit = session.stories!
        kit.onChange = { [weak self] in self?.renderStories() }
        storiesBar.onOpen = { [weak self] user in self?.openStories(start: user) }
        storiesBar.onAdd = { [weak self] in self?.createStory() }
        storiesBar.onHidden = { [weak self] in self?.openHiddenStories() }
        storiesBar.onHide = { user, hidden in Task { _ = await kit.store.setHidden(user, hidden) } }
        storiesBar.onProfile = { [weak self] user in self?.openPerson(user) }
        storiesBar.onQueue = { [weak self] in self?.queueActions() }
        list.storiesTitle.onPlayNew = { [weak self] in self?.openNewStories() }
        // Rings anywhere a person's photo is: the chat list and the conversation header.
        list.storyRing = { [weak kit] user in
            guard let kit, kit.available, user != kit.store.selfID else { return nil }
            return kit.store.ring(for: user)
        }
        list.onStoryAvatar = { [weak self] user in self?.openStories(of: user) }
    }

    /// My story on its way: cancel it; failed: try again or throw it away.
    func queueActions() {
        guard let session, let kit = session.stories, let item = kit.queue.items.first else { return }
        let failed = item.phase == .failed
        let sheet = UIAlertController(title: failed ? Strings.Story.publishFailed : Strings.Story.sending,
                                      message: failed ? (item.error ?? Strings.Common.tryAgain) : "\(Int(item.progress * 100))%", preferredStyle: .actionSheet)
        if failed {
            sheet.addAction(UIAlertAction(title: Strings.Common.retry, style: .default) { _ in kit.queue.retry(item.id) })
            sheet.addAction(UIAlertAction(title: Strings.Common.delete, style: .destructive) { _ in kit.queue.cancel(item.id) })
        } else {
            sheet.addAction(UIAlertAction(title: Strings.Story.cancelSending, style: .destructive) { _ in kit.queue.cancel(item.id) })
        }
        if kit.store.mine != nil { sheet.addAction(UIAlertAction(title: Strings.Story.myStories, style: .default) { [weak self] _ in self?.openStories(start: kit.store.selfID) }) }
        sheet.addAction(UIAlertAction(title: Strings.Common.close, style: .cancel))
        presentOnTop { $0.present(sheet, animated: true) }
    }

    /// The bar over the list follows the store, the queue and the connection.
    func renderStories() {
        guard let session, let kit = session.stories else { return }
        kit.sync(connected: session.store.connected, selfID: session.store.selfID)
        openConversation?.refreshStoryChrome(available: kit.available)
        guard kit.available else { list.setStoriesHeader(nil); list.refreshStoryChrome(available: false); return }
        let palette = PairxChatPalette.resolved(dark: session.current.dark)
        let items = kit.barItems(me: (session.current.name, session.current.account)) { session.avatars.url(for: $0) }
        storiesBar.update(items, text: palette.text, muted: palette.muted, backdrop: palette.background)
        list.storiesTitle.update(items, text: palette.text, accent: palette.accent, surface: palette.surface)
        list.setStoriesHeader(storiesBar)
        list.refreshStoryChrome(available: true)
    }

    /// The viewer from someone in the bar, through everyone after them.
    func openStories(start user: String) {
        guard let session, let kit = session.stories else { return }
        let order = kit.store.bar.map(\.user_id)
        presentViewer(kit: kit, session: session, peers: order.contains(user) ? order : [user], start: user)
    }

    /// «N новых» in the title: every new story in a row, person after person, without choosing whom.
    func openNewStories() {
        guard let session, let kit = session.stories else { return }
        let fresh = kit.barItems { session.avatars.url(for: $0) }.filter { $0.kind == .peer && $0.ring.unread > 0 }.map(\.userID)
        guard let first = fresh.first else { return }
        presentViewer(kit: kit, session: session, peers: fresh, start: first)
    }

    /// A person's stories from a ring elsewhere (chat list avatar, header, profile).
    func openStories(of user: String) {
        guard let session, let kit = session.stories else { return }
        presentViewer(kit: kit, session: session, peers: [user], start: user)
    }

    private func presentViewer(kit: StoriesKit, session: ChatSession, peers: [String], start: String) {
        let viewer = StoryViewerController(kit: kit, session: session, peers: peers, start: start)
        viewer.onProfile = { [weak self] user in self?.openPerson(user) }
        viewer.onPlace = { room, title in StoryPlaces.open(room: room, title: title) }
        presentOnTop { $0.present(viewer, animated: true) }
    }

    func createStory() {
        guard let session, let kit = session.stories else { return }
        presentOnTop { StoryComposer.start(kit: kit, session: session, from: $0) }
    }

    /// «Скрытые»: the people whose stories I hid, with a way back.
    func openHiddenStories() {
        guard let session, let kit = session.stories else { return }
        weak var shown: UIViewController?
        let sheet = UIHostingController(rootView: HiddenStoriesSheet(kit: kit, session: session, open: { [weak self] user, peers in
            // A second tap while the sheet leaves opens nothing more.
            guard let shown, !shown.isBeingDismissed else { return }
            shown.dismiss(animated: true) { self?.presentViewer(kit: kit, session: session, peers: peers, start: user) }
        }).environment(\.colorScheme, session.current.dark ? .dark : .light).pairxTint())
        sheet.sheetPresentationController?.detents = [.medium(), .large()]
        sheet.sheetPresentationController?.prefersGrabberVisible = true
        shown = sheet
        presentOnTop { $0.present(sheet, animated: true) }
        Task { await kit.store.loadHidden() }
    }

    /// A person from a story: their page, the same as from anywhere else (PersonProfile).
    func openPerson(_ user: String) {
        guard let session, user != session.store.selfID else { return }
        let dialog = session.store.conversations.first { !$0.isGroup && !$0.is_saved && $0.peer_id == user }
        showPerson(.init(user: user, account: dialog?.mobile_account_id, name: dialog?.name ?? session.stories.store.name(of: user), username: dialog?.username))
    }

    private var topPresenter: UIViewController {
        var top: UIViewController = attachmentPresenter.navigationController ?? self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    /// A tap that opens a screen: right after the one before has gone, and not a second time over one still coming.
    private func presentOnTop(_ present: @escaping @MainActor (UIViewController) -> Void) {
        let top = topPresenter
        guard !top.isBeingPresented else { return }
        top.whenFree { [weak top] in if let top { present(top) } }
    }
}

extension PairxChatController {
    /// The stories strip over the search field, hidden until the list is pulled down (layoutListHeader); nil removes it.
    /// The pull then belongs to the stories, so the list's own pull-to-refresh is set aside (the chat refreshes itself).
    func setStoriesHeader(_ bar: StoriesBarView?) {
        if table.tableHeaderView is StoriesBarView { table.tableHeaderView = nil }
        guard storiesStrip !== bar else { return }
        storiesStrip?.removeFromSuperview()
        storiesStrip = bar
        if let bar {
            storiesHost.addSubview(bar)
            if let refresh = table.refreshControl { keptRefresh = refresh; table.refreshControl = nil }
        } else {
            storiesExpanded = false
            if table.refreshControl == nil, let refresh = keptRefresh { table.refreshControl = refresh }
        }
        view.setNeedsLayout()
    }
}

/// People whose stories I hid; a tap watches them, a swipe shows them in the bar again.
struct HiddenStoriesSheet: View {
    let kit: StoriesKit
    let session: ChatSession
    let open: (String, [String]) -> Void
    @State private var tick = 0
    @State private var listener: UUID?

    var body: some View {
        NavigationStack {
            List {
                ForEach(kit.store.hiddenPeers, id: \.user_id) { peer in
                    Button { open(peer.user_id, kit.store.hiddenPeers.map(\.user_id)) } label: {
                        HStack(spacing: 12) {
                            // The ring of the bar: who has something new.
                            ChatAvatar(url: session.avatars.url(for: kit.store.users[peer.user_id]?.mobile_account_id), name: kit.store.name(of: peer.user_id),
                                       seed: Int(peer.user_id), size: 40).padding(4)
                                .overlay(StoryRingCircle(ring: StoryRing(unread: peer.hasUnread, closeFriends: peer.close_friends ?? false), lineWidth: 2.5))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kit.store.name(of: peer.user_id))
                                Text(peer.hasUnread ? Strings.Story.newStories : Strings.Story.seen).font(.caption).foregroundStyle(Color.friendsMuted)
                            }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        // A fill under white text: the brand blue, not the dark theme's pale accent.
                        .swipeActions { Button(Strings.Story.unhide) { Task { _ = await kit.store.setHidden(peer.user_id, false) } }.tint(.friendsAccentFill) }
                }
                if kit.store.hiddenPeers.isEmpty {
                    Text(Strings.Story.hiddenEmpty)
                        .foregroundStyle(Color.friendsMuted).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.vertical, 24)
                        .listRowBackground(Color.clear)
                }
            }
            .id(tick)
            .navigationTitle(Strings.Story.hiddenStories).navigationBarTitleDisplayMode(.inline)
        }
        .onAppear { listener = kit.listen { tick += 1 } }
        .onDisappear { if let listener { kit.stopListening(listener) } }
    }
}

/// A place sticker with a room of the campus map opens the map on that room: the mini app
/// Pairx's map, which has the campus since the native study screens left. The room is `campus/floor/id` of
/// the room index; the mini app finds it by its label, the sticker's title.
enum StoryPlaces {
    @MainActor static func open(room: String, title: String) {
        // The composer named campus rooms «В-78 · А-301»; the map searches as the schedule writes them, «А-301 · В-78».
        let parts = title.components(separatedBy: " · ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let label = parts.count == 2 ? "\(parts[1]) · \(parts[0])" : title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty else { PairxMiniApp.open(start: "maps"); return }
        PairxMiniApp.open(start: PairxMiniApp.roomStart(label: label))
    }
}
