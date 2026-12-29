import Foundation

/// Stories in the demonstration (`preview`): people of the demo chat with a few stories each, all in memory; files
/// are drawn on the device (`media`). Nothing reaches the network, as everywhere in the demo.
@MainActor public final class DemoStoriesService: StoriesService {
    public var onFrame: ((StoryFrame) -> Void)?
    private let selfID: String
    private var people: [StoryUser]
    private var stories: [Story] = []
    private var reads: [String: Int64] = [:]
    private var views: [String: [StoryViewer]] = [:]
    private var highlights: [StoryHighlight] = []
    private var settingsValue = StorySettings.initial
    private var close: [String] = ["102"]
    private var hiddenFrom: [String] = []
    private var hiddenPeers: Set<String> = []
    private var uploads: [String: (kind: String, file: URL?)] = [:]
    private var next: Int64 = 9000
    /// Draws a demo story picture: index, caption → a JPEG file.
    private let media: (Int, String) -> URL?

    public init(selfID: String = demoSelfID, empty: Bool = false, media: @escaping (Int, String) -> URL?) {
        self.selfID = selfID
        self.media = media
        // My own name, as the demonstration's chat and profile call me: my archive's header showed «В» of «Вы».
        people = [StoryUser(id: "102", name: "Adam", username: "adam"), StoryUser(id: "103", name: "John", username: "john"),
                  StoryUser(id: "104", name: "Ethan", username: "ethan"), StoryUser(id: "105", name: "Noah", username: "noah"),
                  StoryUser(id: "107", name: "Ryan", username: "rdev"), StoryUser(id: selfID, name: DemoText.selfName)]
        guard !empty else { return }
        let now = Date().timeIntervalSince1970
        let script: [(String, [String])] = [
            ("102", ["Road trip", "Almost there"]), ("103", ["Release day"]),
            ("104", ["Morning run", "Coffee first", "Ready to go"]),
            ("105", ["Soundcheck"]), ("107", ["New setup"]),
        ]
        var index = 0
        for (author, captions) in script {
            for caption in captions {
                index += 1
                next += 1
                stories.append(make(id: next, author: author, caption: caption, at: now - Double(3600 * (8 - index)), index: index, close: author == "102" && index == 2))
            }
        }
        // My own stories that have ended: only the archive shows them (its owner alone).
        for (days, caption) in [(9.0, "Sunset by the lake"), (3.0, "Late night coding"), (1.5, "First snow")] {
            index += 1
            next += 1
            var story = make(id: next, author: selfID, caption: caption, at: now - 86_400 * days, index: index, close: false)
            story.active = false
            stories.append(story)
            views[story.id] = [StoryViewer(user_id: "102", viewed_at: story.date + 600, reaction: "❤️"),
                               StoryViewer(user_id: "104", viewed_at: story.date + 1800, reaction: nil)]
        }
        reads["103"] = stories.first { $0.user_id == "103" }?.numericID ?? 0
        // Noah takes no replies: his story shows that instead of the reply field.
        for index in stories.indices where stories[index].user_id == "105" { stories[index].can_reply = false }
        if let first = stories.first(where: { $0.user_id == "104" }) {
            highlights = [StoryHighlight(id: "1", title: "Mornings", count: 1, cover: StoryHighlightCover(story_id: first.id, poster: first.media?.poster ?? "", thumb: ""), max_id: first.id, story_ids: [first.id])]
        }
    }

    private func make(id: Int64, author: String, caption: String, at: Double, index: Int, close: Bool) -> Story {
        let file = media(index, caption)?.absoluteString ?? ""
        var story = Story(id: String(id), user_id: author, date: at, expires_at: at + 86_400,
                          media: StoryMedia(kind: "photo", url: file, poster: file, thumb: "", width: 1080, height: 1920, duration_ms: nil), caption: caption)
        story.close_friends = close
        story.active = true
        story.allow_sharing = true
        return story
    }

    private var active: [Story] { stories.filter { $0.expires_at > Date().timeIntervalSince1970 } }

    private func peer(of author: String) -> StoryPeer? {
        let list = active.filter { $0.user_id == author }
        guard let last = list.last else { return nil }
        return StoryPeer(user_id: author, max_id: last.id, max_read_id: String(reads[author] ?? 0), close_friends: list.contains { $0.close_friends == true },
                         count: list.count, hidden: hiddenPeers.contains(author), notify: false, stories: list.map(personal))
    }

    /// My own stories carry the author's fields.
    private func personal(_ story: Story) -> Story {
        guard story.user_id == selfID else { return story }
        var copy = story
        copy.views = views[story.id]?.count ?? 0
        copy.reactions = views[story.id]?.filter { $0.reaction != nil }.count ?? 0
        copy.shares = 0
        // The viewer list lives until a day after the story ends, then only the counts.
        copy.viewers_expired = story.expires_at + 86_400 < Date().timeIntervalSince1970
        copy.audience = copy.audience ?? .friends
        copy.in_highlight = highlights.contains { $0.story_ids?.contains(story.id) == true }
        copy.highlight_ids = highlights.filter { $0.story_ids?.contains(story.id) == true }.map(\.id)
        return copy
    }

    public func feed(state: String?, hidden: Bool) async throws -> StoryFeed {
        let authors = Array(Set(active.map(\.user_id))).sorted()
        var peers = authors.filter { hidden ? hiddenPeers.contains($0) : !hiddenPeers.contains($0) || $0 == selfID }.compactMap(peer(of:))
        peers.sort { a, b in
            if a.user_id == selfID { return true }
            if b.user_id == selfID { return false }
            return a.hasUnread && !b.hasUnread
        }
        return StoryFeed(state: nil, not_modified: nil, peers: peers, hidden_count: hidden ? nil : authors.filter { hiddenPeers.contains($0) }.count, users: people)
    }
    public func peer(_ user: String) async throws -> (StoryPeer, [StoryUser]) {
        (peer(of: user) ?? StoryPeer(user_id: user, max_id: nil, max_read_id: nil, close_friends: nil, count: 0, hidden: nil, notify: nil, stories: []), people)
    }
    public func stories(_ user: String, ids: [String]) async throws -> ([Story], [StoryUser]) {
        (ids.map { id in stories.first { $0.id == id && $0.user_id == user }.map(personal) ?? {
            var gone = Story(id: id, user_id: user, date: 0, expires_at: 0); gone.unavailable = true; return gone }() }, people)
    }
    public func maxIDs(_ users: [String]) async throws -> [StoryPeer] { users.compactMap(peer(of:)) }
    public func read(_ user: String, maxID: String) async throws { reads[user] = max(reads[user] ?? 0, Int64(maxID) ?? 0) }
    public func view(_ user: String, ids: [String]) async throws {}
    public func react(_ user: String, story: String, reaction: String?) async throws {
        if let index = stories.firstIndex(where: { $0.id == story }) { stories[index].reaction = reaction }
    }
    public func viewers(story: String, cursor: String?, query: String?, friendsOnly: Bool, reactionsFirst: Bool) async throws -> StoryViewersPage {
        let list = views[story] ?? []
        let expired = stories.first { $0.id == story }.map { $0.expires_at + 86_400 < Date().timeIntervalSince1970 } ?? false
        return StoryViewersPage(expired: expired, viewers: expired ? [] : list,
                                counters: StoryCounters(views: list.count, reactions: list.filter { $0.reaction != nil }.count, shares: 0),
                                next_cursor: nil, users: people)
    }
    public func archive(cursor: String?) async throws -> StoryPage {
        StoryPage(stories: stories.filter { $0.user_id == selfID }.sorted { $0.date > $1.date }.map(personal), next: nil, users: people)
    }
    public func beginUpload(kind: String, size: Int, sha256: String, coverMs: Int) async throws -> StoryUploadTicket {
        let id = UUID().uuidString.lowercased()
        uploads[id] = (kind, nil)
        return StoryUploadTicket(upload_id: id, upload_url: "demo:" + id, chunk: 1 << 20, expires_at: Date().timeIntervalSince1970 + 86_400)
    }
    /// The demo uploader hands the file over here.
    public func accept(upload: String, file: URL) { uploads[upload]?.file = file }
    public func send(_ payload: [String: Any]) async throws -> Story {
        guard let upload = payload["upload_id"] as? String, let entry = uploads[upload], let file = entry.file else {
            throw ChatError.server(code: 400, message: "File not found. Upload it again.")
        }
        uploads[upload] = nil
        next += 1
        let now = Date().timeIntervalSince1970
        let period = Double(payload["period"] as? Int ?? 86_400)
        var story = Story(id: String(next), user_id: selfID, date: now, expires_at: now + period,
                          media: StoryMedia(kind: entry.kind, url: file.absoluteString, poster: file.absoluteString, thumb: "", width: 1080, height: 1920,
                                            duration_ms: entry.kind == "video" ? 6000 : nil),
                          caption: payload["caption"] as? String)
        story.audience = StoryAudience(rawValue: payload["audience"] as? String ?? "friends")
        story.allow_sharing = payload["allow_sharing"] as? Bool ?? true
        story.close_friends = story.audience == .close_friends
        story.period = Int(period)
        story.active = true
        if let areas = payload["areas"] as? [[String: Any]], let data = try? JSONSerialization.data(withJSONObject: areas) {
            story.areas = try? JSONDecoder().decode([StoryArea].self, from: data)
        }
        stories.append(story)
        reads[selfID] = story.numericID
        // The demo's friends watch it a moment later.
        views[story.id] = [StoryViewer(user_id: "102", viewed_at: now + 5, reaction: "🔥"), StoryViewer(user_id: "104", viewed_at: now + 8, reaction: nil)]
        if let ids = payload["highlight_ids"] as? [String] {
            for id in ids { if let index = highlights.firstIndex(where: { $0.id == id }) { highlights[index].story_ids?.append(story.id); highlights[index].count += 1 } }
        }
        return personal(story)
    }
    public func edit(story: String, changes: [String: Any]) async throws -> Story {
        guard let index = stories.firstIndex(where: { $0.id == story && $0.user_id == selfID }) else { throw ChatError.server(code: 404, message: "The story is unavailable.") }
        if let caption = changes["caption"] as? String { stories[index].caption = caption }
        if let audience = (changes["audience"] as? String).flatMap(StoryAudience.init(rawValue:)) { stories[index].audience = audience }
        if let sharing = changes["allow_sharing"] as? Bool { stories[index].allow_sharing = sharing }
        if let list = changes["entities"] as? [[String: Any]], let data = try? JSONSerialization.data(withJSONObject: list) {
            stories[index].entities = try? JSONDecoder().decode([StoryEntity].self, from: data)
        }
        if let list = changes["areas"] as? [[String: Any]], let data = try? JSONSerialization.data(withJSONObject: list) {
            stories[index].areas = try? JSONDecoder().decode([StoryArea].self, from: data)
        }
        if let allow = changes["allow"] as? [String] { stories[index].allow = allow }
        if let except = changes["except"] as? [String] { stories[index].except = except }
        stories[index].edited = true
        return personal(stories[index])
    }
    public func delete(_ ids: [String]) async throws { stories.removeAll { ids.contains($0.id) && $0.user_id == selfID } }
    public func highlights(_ user: String) async throws -> [StoryHighlight] {
        guard user == selfID || user == "104" else { return [] }
        return highlights.filter { highlight in user == selfID ? highlight.story_ids?.contains(where: { id in stories.contains { $0.id == id && $0.user_id == selfID } }) == true
                                                                : highlight.id == "1" }
    }
    public func highlightStories(_ id: String, cursor: String?) async throws -> StoryPage {
        let ids = highlights.first { $0.id == id }?.story_ids ?? []
        return StoryPage(stories: ids.compactMap { id in stories.first { $0.id == id }.map(personal) }, next: nil, users: people)
    }
    public func saveHighlight(_ payload: [String: Any]) async throws -> StoryHighlight? {
        let ids = payload["story_ids"] as? [String]
        if let id = payload["highlight_id"] as? String, let index = highlights.firstIndex(where: { $0.id == id }) {
            if let title = payload["title"] as? String { highlights[index].title = title }
            if let ids { highlights[index].story_ids = ids }
            if let add = payload["add_ids"] as? [String] { highlights[index].story_ids?.append(contentsOf: add) }
            if let remove = payload["remove_ids"] as? [String] { highlights[index].story_ids?.removeAll { remove.contains($0) } }
            highlights[index].count = highlights[index].story_ids?.count ?? 0
            if highlights[index].count == 0 { highlights.remove(at: index); return nil }
            return highlights[index]
        }
        next += 1
        let first = ids?.first.flatMap { id in stories.first { $0.id == id } }
        let highlight = StoryHighlight(id: String(next), title: payload["title"] as? String ?? "Highlights", count: ids?.count ?? 0,
                                       cover: first.map { StoryHighlightCover(story_id: $0.id, poster: $0.media?.poster ?? "", thumb: "") }, max_id: ids?.last, story_ids: ids)
        highlights.append(highlight)
        return highlight
    }
    public func deleteHighlight(_ id: String) async throws { highlights.removeAll { $0.id == id } }
    public func reorderHighlights(_ ids: [String]) async throws {
        highlights.sort { (ids.firstIndex(of: $0.id) ?? 0) < (ids.firstIndex(of: $1.id) ?? 0) }
    }
    public func settings(_ changes: [String: Any]) async throws -> StorySettings {
        if let audience = (changes["default_audience"] as? String).flatMap(StoryAudience.init(rawValue:)) { settingsValue.default_audience = audience }
        if let period = changes["default_period"] as? Int { settingsValue.default_period = period }
        if let archive = changes["archive"] as? Bool { settingsValue.archive = archive }
        if let replies = changes["replies"] as? String { settingsValue.replies = replies }
        if let notify = changes["notify_reactions"] as? Bool { settingsValue.notify_reactions = notify }
        settingsValue.close_friends_count = close.count
        settingsValue.hidden_from_count = hiddenFrom.count
        return settingsValue
    }
    public func closeFriends(_ ids: [String]?) async throws -> [String] { if let ids { close = ids }; return close }
    public func hiddenFrom(_ ids: [String]?) async throws -> [String] { if let ids { hiddenFrom = ids }; return hiddenFrom }
    public func hidePeer(_ user: String, hidden: Bool) async throws { if hidden { hiddenPeers.insert(user) } else { hiddenPeers.remove(user) } }
    public func notify(_ user: String, on: Bool) async throws {}
    public func report(_ user: String, story: String, reason: String, comment: String) async throws {}
    public func share(_ user: String, story: String, conversations: [String], comment: String, key: String) async throws -> StoryShareResult {
        StoryShareResult(sent: conversations.count, failed: [])
    }
}

/// The demo's uploader: the file stays on the device and goes straight to the demo service.
public struct DemoStoryUploader: StoryUploading {
    private let service: DemoStoriesService
    public init(service: DemoStoriesService) { self.service = service }
    public func upload(file: URL, size: Int, ticket: StoryUploadTicket, progress: @escaping @Sendable (Double) -> Void) async throws {
        let id = String(ticket.upload_id)
        await MainActor.run { service.accept(upload: id, file: file) }
        progress(1)
    }
}
