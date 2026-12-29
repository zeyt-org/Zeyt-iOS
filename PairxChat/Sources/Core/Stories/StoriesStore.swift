import Foundation

/// The ring around a person's photo: new stories, close friends' (green), all seen (grey), or my upload going.
public struct StoryRing: Equatable, Sendable {
    public var unread: Bool
    public var closeFriends: Bool
    public init(unread: Bool, closeFriends: Bool) { self.unread = unread; self.closeFriends = closeFriends }
}

/// Stories of this account: the feed over the chat list, each person's stories, read
/// state shared with my other devices, views sent in batches, rings for any person on screen. One per signed-in
/// chat; a sign-out drops it with everything it holds.
@MainActor public final class StoriesStore {
    public var onChange: (() -> Void)?
    /// The feed came with something new in it: the first stories may be fetched ahead.
    public var onFeed: (() -> Void)?
    /// The chat user ID of this account; known once the socket said `ready`.
    public private(set) var selfID: String
    public let service: StoriesService

    /// My active stories, first in the bar.
    public private(set) var mine: StoryPeer?
    /// Friends with stories I may see, unread first.
    public private(set) var peers: [StoryPeer] = []
    /// People whose stories I hid: «Скрытые» at the end of the bar.
    public private(set) var hiddenPeers: [StoryPeer] = []
    public private(set) var hiddenCount = 0
    public private(set) var users: [String: StoryUser] = [:]
    public private(set) var loaded = false
    public private(set) var lastError: String?

    private var feedState: String?
    private var hiddenState: String?
    /// Every story I know in full or as a placeholder, per author, in order.
    private var byAuthor: [String: [Story]] = [:]
    /// What I watched on this device, ahead of the server.
    private var localRead: [String: Int64] = [:]
    private var rings: [String: (ring: StoryRing?, at: Date)] = [:]
    private var ringQueue: Set<String> = []
    private var ringTask: Task<Void, Never>?
    private var views: [String: Set<String>] = [:]
    private var viewTask: Task<Void, Never>?
    private var feedTask: Task<Void, Never>?
    private var refreshAgain = false
    /// «Уведомлять» chosen on this device for people outside the feed.
    private var notifyOverrides: [String: Bool] = [:]

    /// How long a ring of someone outside the feed is trusted; frames refresh friends at once.
    public var ringLifetime: TimeInterval = 60
    /// Views go out in batches this often (and when the viewer closes).
    public var viewDelay: UInt64 = 2_000_000_000

    public init(service: StoriesService, selfID: String) {
        self.service = service; self.selfID = selfID
        service.onFrame = { [weak self] frame in self?.handle(frame) }
    }

    private func notify() { onChange?() }

    public func setSelf(_ id: String) {
        guard !id.isEmpty, id != selfID else { return }
        selfID = id
        feedState = nil
    }

    // MARK: - Feed

    /// The bar over the chat list. Repeated calls while one is running ask for one more pass after it.
    public func refresh() {
        if feedTask != nil { refreshAgain = true; return }
        feedTask = Task { [weak self] in
            guard let self else { return }
            repeat {
                self.refreshAgain = false
                await self.loadFeed()
            } while self.refreshAgain
            self.feedTask = nil
        }
    }

    public func loadFeed() async {
        do {
            let feed = try await service.feed(state: feedState, hidden: false)
            lastError = nil
            loaded = true
            if feed.not_modified == true { return }
            feedState = feed.state
            apply(users: feed.users ?? [])
            let all = feed.peers ?? []
            for peer in all { merge(peer) }
            mine = all.first { $0.user_id == selfID }.map(withLocalRead)
            peers = all.filter { $0.user_id != selfID }.map(withLocalRead)
            hiddenCount = feed.hidden_count ?? 0
            for peer in all { rings[peer.user_id] = (ring(of: peer), Date()) }
            notify()
            onFeed?()
        } catch {
            lastError = (error as? ChatError)?.message ?? Strings.Story.temporarilyUnavailable
            notify()
        }
    }

    public func loadHidden() async {
        guard let feed = try? await service.feed(state: hiddenState, hidden: true), feed.not_modified != true else { return }
        hiddenState = feed.state
        apply(users: feed.users ?? [])
        for peer in feed.peers ?? [] { merge(peer) }
        hiddenPeers = (feed.peers ?? []).map(withLocalRead)
        notify()
    }

    /// The people of the bar in order: me, then friends (unread first, as the server sorts them, with what I
    /// watched here since moved back).
    public var bar: [StoryPeer] {
        let ordered = peers.enumerated().sorted { a, b in
            let (ua, ub) = (unread(a.element), unread(b.element))
            return ua != ub ? ua : a.offset < b.offset
        }.map(\.element)
        return (mine.map { [$0] } ?? []) + ordered
    }

    private func withLocalRead(_ peer: StoryPeer) -> StoryPeer {
        var copy = peer
        if let local = localRead[peer.user_id], local > (Int64(peer.max_read_id ?? "") ?? 0) { copy.max_read_id = String(local) }
        return copy
    }

    private func unread(_ peer: StoryPeer) -> Bool { withLocalRead(peer).hasUnread }

    private func ring(of peer: StoryPeer) -> StoryRing? {
        guard peer.max_id != nil else { return nil }
        return StoryRing(unread: withLocalRead(peer).hasUnread, closeFriends: peer.close_friends ?? false)
    }

    private func apply(users list: [StoryUser]) {
        for user in list { users[user.id] = user }
    }

    /// Keeps full stories I already have when the server sends placeholders for them.
    private func merge(_ peer: StoryPeer) {
        var known = Dictionary(uniqueKeysWithValues: (byAuthor[peer.user_id] ?? []).map { ($0.id, $0) })
        for story in peer.stories where story.isFull || known[story.id] == nil { known[story.id] = story }
        byAuthor[peer.user_id] = known.values.filter { $0.unavailable != true }.sorted { $0.numericID < $1.numericID }
    }

    // MARK: - A person's stories

    /// What I know of a person's active stories, in order (placeholders included).
    public func stories(of user: String) -> [Story] {
        let now = Date().timeIntervalSince1970
        return (byAuthor[user] ?? []).filter { $0.expires_at > now || user == selfID }
    }

    /// Fetches a person's stories in full (their profile, a ring in a chat, the viewer reaching them).
    @discardableResult public func load(_ user: String) async -> [Story] {
        do {
            let (peer, list) = try await service.peer(user)
            apply(users: list)
            byAuthor[user] = []
            merge(peer)
            rings[user] = (ring(of: peer), Date())
            if user == selfID { mine = peer.stories.isEmpty ? nil : withLocalRead(peer) }
            else if let index = peers.firstIndex(where: { $0.user_id == user }) {
                if peer.stories.isEmpty { peers.remove(at: index) } else { peers[index] = withLocalRead(peer) }
            }
            notify()
            return stories(of: user)
        } catch {
            return stories(of: user)
        }
    }

    private var opening: [String: Task<[Story], Never>] = [:]
    /// `load`, asked once however many want it: the viewer coming to a person already being fetched ahead waits for that answer.
    @discardableResult public func open(_ user: String) async -> [Story] {
        if let task = opening[user] { return await task.value }
        let task = Task { await self.load(user) }
        opening[user] = task
        defer { opening[user] = nil }
        return await task.value
    }

    /// Friends with something I have not seen, in the bar's order.
    public var unseen: [String] { bar.filter { $0.user_id != selfID && unread($0) }.map(\.user_id) }

    /// The story the viewer would open this person at, in full, or nil when it cannot be had. Asks only for what is missing,
    /// and nothing of it counts as seen.
    public func upcoming(_ user: String) async -> Story? {
        if stories(of: user).isEmpty { await open(user) }
        await ensureFull(user, around: startIndex(of: user))
        let list = stories(of: user), index = startIndex(of: user)
        return index < list.count && list[index].isFull ? list[index] : nil
    }

    /// Placeholders around `index` become full stories before the viewer reaches them.
    public func ensureFull(_ user: String, around index: Int) async {
        let list = stories(of: user)
        guard !list.isEmpty else { return }
        let range = max(0, index - 1)..<min(list.count, index + 10)
        let missing = list[range].filter { !$0.isFull }.map(\.id)
        guard !missing.isEmpty, let (found, people) = try? await service.stories(user, ids: Array(missing.prefix(30))) else { return }
        apply(users: people)
        var current = byAuthor[user] ?? []
        for story in found {
            if let at = current.firstIndex(where: { $0.id == story.id }) {
                if story.unavailable == true { current.remove(at: at) } else { current[at] = story }
            }
        }
        byAuthor[user] = current
        notify()
    }

    /// A story by ID for a reply or a share in a chat: from what I know, or asked once.
    public func story(_ user: String, _ id: String) -> Story? { byAuthor[user]?.first { $0.id == id && $0.isFull } }

    public func fetch(_ ref: StoryRef) async -> Story? {
        if let known = story(ref.user_id, ref.story_id) { return known }
        guard let (found, people) = try? await service.stories(ref.user_id, ids: [ref.story_id]), let story = found.first, story.isFull else { return nil }
        apply(users: people)
        return story
    }

    /// Where the viewer opens a person: at the first story I have not seen, or at the start.
    public func startIndex(of user: String) -> Int {
        let list = stories(of: user)
        let read = max(localRead[user] ?? 0, Int64(peerFor(user)?.max_read_id ?? "") ?? 0)
        return list.firstIndex { $0.numericID > read } ?? 0
    }

    private func peerFor(_ user: String) -> StoryPeer? {
        if user == selfID { return mine }
        return peers.first { $0.user_id == user } ?? hiddenPeers.first { $0.user_id == user }
    }

    // MARK: - Watching

    /// The story was on screen: read state moves forward here at once, the server hears in a batch.
    public func seen(_ story: Story) {
        let id = story.numericID
        if id > (localRead[story.user_id] ?? 0) {
            localRead[story.user_id] = id
            rings[story.user_id] = rings[story.user_id].map { entry in
                (entry.ring.map { StoryRing(unread: (Int64(self.maxID(story.user_id) ?? "") ?? 0) > id, closeFriends: $0.closeFriends) }, entry.at)
            }
            notify()
        }
        // Views of my story come without a frame: the counters are read when I open it.
        if story.user_id != selfID { views[story.user_id, default: []].insert(story.id) } else { Task { await refreshOwn(story.id) } }
        scheduleViews()
    }

    private func maxID(_ user: String) -> String? { peerFor(user)?.max_id ?? byAuthor[user]?.last?.id }

    private func scheduleViews() {
        guard viewTask == nil else { return }
        viewTask = Task { [weak self, viewDelay] in
            try? await Task.sleep(nanoseconds: viewDelay)
            guard let self else { return }
            self.viewTask = nil
            await self.flushViews()
        }
    }

    /// Sends what was seen: views (up to 200 a request) and how far each person was watched.
    public func flushViews() async {
        let batch = views
        views.removeAll()
        for (user, ids) in batch {
            let sorted = ids.sorted { (Int64($0) ?? 0) < (Int64($1) ?? 0) }
            for chunk in stride(from: 0, to: sorted.count, by: 200).map({ Array(sorted[$0..<min(sorted.count, $0 + 200)]) }) {
                do { try await service.view(user, ids: chunk) } catch { views[user, default: []].formUnion(chunk) }
            }
        }
        for (user, read) in localRead {
            let known = Int64(peerFor(user)?.max_read_id ?? "") ?? 0
            guard read > known else { continue }
            do {
                try await service.read(user, maxID: String(read))
                updatePeer(user) { $0.max_read_id = String(read) }
            } catch {}
        }
        if !views.isEmpty { scheduleViews() }
    }

    private func updatePeer(_ user: String, _ change: (inout StoryPeer) -> Void) {
        if user == selfID, var me = mine { change(&me); mine = me }
        if let index = peers.firstIndex(where: { $0.user_id == user }) { change(&peers[index]) }
        if let index = hiddenPeers.firstIndex(where: { $0.user_id == user }) { change(&hiddenPeers[index]) }
    }

    private func updateStory(_ user: String, _ id: String, _ change: (inout Story) -> Void) {
        guard let index = byAuthor[user]?.firstIndex(where: { $0.id == id }) else { return }
        change(&byAuthor[user]![index])
    }

    /// My reaction as a wanted state; shown at once and taken back if the server refuses.
    public func react(_ story: Story, _ reaction: String?) async -> String? {
        let previous = self.story(story.user_id, story.id)?.reaction
        updateStory(story.user_id, story.id) { $0.reaction = reaction }
        notify()
        do {
            try await service.react(story.user_id, story: story.id, reaction: reaction)
            return nil
        } catch {
            updateStory(story.user_id, story.id) { $0.reaction = previous }
            notify()
            return (error as? ChatError)?.message ?? Strings.Story.reactionFailed
        }
    }

    /// «Скрыть мои истории» from my viewers: one more person in the list my stories are hidden from.
    public func hideMine(from user: String) async -> String? {
        do {
            let current = try await service.hiddenFrom(nil)
            if !current.contains(user) { _ = try await service.hiddenFrom(current + [user]) }
            return nil
        } catch {
            return (error as? ChatError)?.message ?? Strings.Story.hideFailed
        }
    }

    // MARK: - Rings anywhere

    /// The ring for a person on screen (chat list, header, profile); asks the server in batches when unknown or old.
    public func ring(for user: String) -> StoryRing? {
        if let entry = rings[user], Date().timeIntervalSince(entry.at) < ringLifetime { return entry.ring.map { ring in
            StoryRing(unread: ring.unread && (Int64(maxID(user) ?? "") ?? Int64.max) > (localRead[user] ?? 0), closeFriends: ring.closeFriends)
        } }
        ringQueue.insert(user)
        scheduleRings()
        return rings[user]?.ring
    }

    private func scheduleRings() {
        guard ringTask == nil else { return }
        ringTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self else { return }
            let users = Array(self.ringQueue.prefix(200))
            self.ringQueue.subtract(users)
            if !users.isEmpty, let found = try? await self.service.maxIDs(users) {
                let now = Date()
                for user in users { self.rings[user] = (nil, now) }
                for peer in found {
                    self.rings[peer.user_id] = (StoryRing(unread: self.withLocalRead(peer).hasUnread, closeFriends: peer.close_friends ?? false), now)
                    if self.byAuthor[peer.user_id] == nil { self.byAuthor[peer.user_id] = [] }
                }
                self.notify()
            }
            self.ringTask = nil
            if !self.ringQueue.isEmpty { self.scheduleRings() }
        }
    }

    // MARK: - Live hints

    func handle(_ frame: StoryFrame) {
        switch frame.event {
        case "story":
            refresh()
            if frame.userID == selfID || byAuthor[frame.userID] != nil { Task { await load(frame.userID) } }
        case "deleted":
            let gone = Set(frame.storyIDs)
            byAuthor[frame.userID]?.removeAll { gone.contains($0.id) }
            refresh()
            notify()
        case "read":
            if let max = frame.maxID.flatMap({ Int64($0) }), max > (localRead[frame.userID] ?? 0) { localRead[frame.userID] = max }
            updatePeer(frame.userID) { if let max = frame.maxID { $0.max_read_id = max } }
            notify()
        case "reaction":
            if let story = frame.storyID { Task { await self.refreshOwn(story) } }
        default:
            break
        }
    }

    /// My story's counters after a reaction or a view.
    public func refreshOwn(_ story: String) async {
        guard let (found, _) = try? await service.stories(selfID, ids: [story]), let fresh = found.first, fresh.isFull else { return }
        updateStory(selfID, story) { $0 = fresh }
        notify()
    }

    // MARK: - My stories

    /// After a publication: my ring and the bar follow.
    public func published(_ story: Story) {
        var list = byAuthor[selfID] ?? []
        list.removeAll { $0.id == story.id }
        list.append(story)
        byAuthor[selfID] = list.sorted { $0.numericID < $1.numericID }
        var me = mine ?? StoryPeer(user_id: selfID, max_id: nil, max_read_id: nil, close_friends: nil, count: 0, hidden: nil, notify: nil, stories: [])
        me.max_id = story.id
        me.max_read_id = story.id
        me.stories = byAuthor[selfID] ?? []
        me.count = me.stories.count
        mine = me
        localRead[selfID] = max(localRead[selfID] ?? 0, story.numericID)
        notify()
        refresh()
    }

    public func delete(_ ids: [String]) async -> String? {
        do {
            try await service.delete(ids)
            let gone = Set(ids)
            byAuthor[selfID]?.removeAll { gone.contains($0.id) }
            if let list = byAuthor[selfID], var me = mine {
                me.stories = list.filter { $0.expires_at > Date().timeIntervalSince1970 }
                me.count = me.stories.count
                mine = me.stories.isEmpty ? nil : me
            }
            notify()
            refresh()
            return nil
        } catch {
            return (error as? ChatError)?.message ?? Strings.Story.deleteFailed
        }
    }

    public func replace(_ story: Story) {
        updateStory(story.user_id, story.id) { $0 = story }
        notify()
    }

    public func setHidden(_ user: String, _ hidden: Bool) async -> String? {
        do {
            try await service.hidePeer(user, hidden: hidden)
            if hidden, let index = peers.firstIndex(where: { $0.user_id == user }) {
                hiddenPeers.append(peers.remove(at: index)); hiddenCount += 1
            } else if !hidden, let index = hiddenPeers.firstIndex(where: { $0.user_id == user }) {
                peers.append(hiddenPeers.remove(at: index)); hiddenCount = max(0, hiddenCount - 1)
            }
            notify()
            refresh()
            return nil
        } catch {
            return (error as? ChatError)?.message ?? Strings.Common.settingFailed
        }
    }

    /// What the feed says about a person (their read state, close friends, «Уведомлять»).
    public func peer(_ user: String) -> StoryPeer? { peerFor(user) }

    /// «Уведомлять о новых историях» for a person, on or off; nil when changed.
    public func setNotify(_ user: String, _ on: Bool) async -> String? {
        do {
            try await service.notify(user, on: on)
            notifyOverrides[user] = on
            updatePeer(user) { $0.notify = on }
            notify()
            return nil
        } catch {
            return (error as? ChatError)?.message ?? Strings.Common.settingFailed
        }
    }

    /// Whether new stories of the person are announced: what I chose here, or what the feed said.
    public func notifies(_ user: String) -> Bool { notifyOverrides[user] ?? peerFor(user)?.notify ?? false }

    public func name(of user: String) -> String { users[user]?.name ?? Strings.Story.user }
    public func remember(_ list: [StoryUser]) { apply(users: list) }

    /// The socket came back: whatever changed meanwhile is fetched, views waiting go out.
    public func reconnected() {
        feedState = nil
        refresh()
        Task { await flushViews() }
    }
}
