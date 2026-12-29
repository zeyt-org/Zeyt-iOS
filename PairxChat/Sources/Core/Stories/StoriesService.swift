import Foundation

public struct StoryUploadTicket: Codable, Equatable, Sendable {
    public var upload_id: String
    public var upload_url: String
    public var chunk: Int
    public var expires_at: Double
}

public struct StoryPage: Equatable, Sendable {
    public var stories: [Story]
    public var next: String?
    public var users: [StoryUser]
}

public struct StoryShareResult: Equatable, Sendable {
    public var sent: Int
    public var failed: [String]
}

/// Server operations of stories: `story_*` over the chat socket (`ChatStoriesService`) or the demo.
@MainActor public protocol StoriesService: AnyObject {
    /// `{"type":"stories"}` hints about stories of people I may see.
    var onFrame: ((StoryFrame) -> Void)? { get set }
    func feed(state: String?, hidden: Bool) async throws -> StoryFeed
    func peer(_ user: String) async throws -> (StoryPeer, [StoryUser])
    func stories(_ user: String, ids: [String]) async throws -> ([Story], [StoryUser])
    func maxIDs(_ users: [String]) async throws -> [StoryPeer]
    func read(_ user: String, maxID: String) async throws
    func view(_ user: String, ids: [String]) async throws
    func react(_ user: String, story: String, reaction: String?) async throws
    func viewers(story: String, cursor: String?, query: String?, friendsOnly: Bool, reactionsFirst: Bool) async throws -> StoryViewersPage
    func archive(cursor: String?) async throws -> StoryPage
    func beginUpload(kind: String, size: Int, sha256: String, coverMs: Int) async throws -> StoryUploadTicket
    func send(_ payload: [String: Any]) async throws -> Story
    func edit(story: String, changes: [String: Any]) async throws -> Story
    func delete(_ ids: [String]) async throws
    func highlights(_ user: String) async throws -> [StoryHighlight]
    func highlightStories(_ id: String, cursor: String?) async throws -> StoryPage
    /// A new section or changes to one; nil when the section was left empty and deleted.
    func saveHighlight(_ payload: [String: Any]) async throws -> StoryHighlight?
    func deleteHighlight(_ id: String) async throws
    func reorderHighlights(_ ids: [String]) async throws
    func settings(_ changes: [String: Any]) async throws -> StorySettings
    func closeFriends(_ ids: [String]?) async throws -> [String]
    func hiddenFrom(_ ids: [String]?) async throws -> [String]
    func hidePeer(_ user: String, hidden: Bool) async throws
    func notify(_ user: String, on: Bool) async throws
    func report(_ user: String, story: String, reason: String, comment: String) async throws
    func share(_ user: String, story: String, conversations: [String], comment: String, key: String) async throws -> StoryShareResult
}

extension StoriesService {
    /// Every story of a section in its order, the pages to the last one. Throws when any of them did not come: saving a
    /// section replaces its whole list on the server, so a part of it must not be edited.
    public func allHighlightStories(_ id: String) async throws -> [String] {
        var ids: [String] = []
        var asked: Set<String> = []
        var cursor: String?
        repeat {
            let page = try await highlightStories(id, cursor: cursor)
            ids += page.stories.map(\.id)
            cursor = page.next
            // The same page again: a broken answer would never end.
            if let next = cursor, !asked.insert(next).inserted { throw ChatError.server(code: 502, message: Strings.Error.badResponse) }
        } while cursor != nil
        return ids
    }
}

/// `story_*` operations over the chat socket.
@MainActor public final class ChatStoriesService: StoriesService {
    public var onFrame: ((StoryFrame) -> Void)?
    private let client: ChatClientProtocol
    public init(client: ChatClientProtocol) { self.client = client }

    private struct PeerAnswer: Decodable {
        let user_id: String; let max_id: String?; let max_read_id: String?; let close_friends: Bool?; let hidden: Bool?; let notify: Bool?
        let stories: [Story]; let users: [StoryUser]?
    }
    private struct StoriesAnswer: Decodable { let stories: [Story]; let users: [StoryUser]?; let next_cursor: String? }
    private struct PeersAnswer: Decodable { let peers: [StoryPeer] }
    struct StoryAnswer: Decodable {
        let story: Story
        private struct Gone: Decodable { let deleted: Bool? }
        private enum Keys: CodingKey { case story }
        /// Of a story deleted since only the ID is told (`story_json`).
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: Keys.self)
            if try values.decode(Gone.self, forKey: .story).deleted == true { throw StoryDeleted() }
            story = try values.decode(Story.self, forKey: .story)
        }
    }
    private struct HighlightsAnswer: Decodable { let highlights: [StoryHighlight] }
    private struct HighlightAnswer: Decodable { let highlight: StoryHighlight?; let deleted: Bool? }
    private struct IDsAnswer: Decodable { let user_ids: [String] }
    private struct ShareAnswer: Decodable {
        struct Failed: Decodable { let conversation_id: String }
        let sent: [EmptyPayload]; let failed: [Failed]
    }

    public func feed(state: String?, hidden: Bool) async throws -> StoryFeed {
        var params: [String: Any] = ["hidden": hidden]
        if let state { params["state"] = state }
        return try await client.request("stories_feed", params, as: StoryFeed.self)
    }
    public func peer(_ user: String) async throws -> (StoryPeer, [StoryUser]) {
        let answer = try await client.request("stories_peer", ["user_id": user], as: PeerAnswer.self)
        let peer = StoryPeer(user_id: answer.user_id, max_id: answer.max_id, max_read_id: answer.max_read_id, close_friends: answer.close_friends,
                             count: answer.stories.count, hidden: answer.hidden, notify: answer.notify, stories: answer.stories)
        return (peer, answer.users ?? [])
    }
    public func stories(_ user: String, ids: [String]) async throws -> ([Story], [StoryUser]) {
        let answer = try await client.request("stories_get", ["user_id": user, "ids": ids], as: StoriesAnswer.self)
        return (answer.stories, answer.users ?? [])
    }
    public func maxIDs(_ users: [String]) async throws -> [StoryPeer] {
        try await client.request("stories_max_ids", ["user_ids": users], as: PeersAnswer.self).peers
    }
    public func read(_ user: String, maxID: String) async throws {
        _ = try await client.request("stories_read", ["user_id": user, "max_id": maxID], as: EmptyPayload.self)
    }
    public func view(_ user: String, ids: [String]) async throws {
        _ = try await client.request("stories_view", ["user_id": user, "ids": ids], as: EmptyPayload.self)
    }
    public func react(_ user: String, story: String, reaction: String?) async throws {
        _ = try await client.request("story_react", ["user_id": user, "story_id": story, "reaction": reaction ?? NSNull()], as: EmptyPayload.self)
    }
    public func viewers(story: String, cursor: String?, query: String?, friendsOnly: Bool, reactionsFirst: Bool) async throws -> StoryViewersPage {
        var params: [String: Any] = ["story_id": story, "friends_only": friendsOnly, "reactions_first": reactionsFirst]
        if let cursor { params["cursor"] = cursor }
        if let query, !query.isEmpty { params["query"] = query }
        return try await client.request("story_viewers", params, as: StoryViewersPage.self)
    }
    public func archive(cursor: String?) async throws -> StoryPage {
        let answer = try await client.request("stories_archive", cursor.map { ["cursor": $0] } ?? [:], as: StoriesAnswer.self)
        return StoryPage(stories: answer.stories, next: answer.next_cursor, users: answer.users ?? [])
    }
    public func beginUpload(kind: String, size: Int, sha256: String, coverMs: Int) async throws -> StoryUploadTicket {
        try await client.request("story_upload_begin", ["kind": kind, "size": size, "sha256": sha256, "cover_ms": coverMs], as: StoryUploadTicket.self)
    }
    public func send(_ payload: [String: Any]) async throws -> Story {
        try await client.request("story_send", payload, as: StoryAnswer.self).story
    }
    public func edit(story: String, changes: [String: Any]) async throws -> Story {
        var params = changes; params["story_id"] = story
        return try await client.request("story_edit", params, as: StoryAnswer.self).story
    }
    public func delete(_ ids: [String]) async throws {
        _ = try await client.request("story_delete", ["story_ids": ids], as: EmptyPayload.self)
    }
    public func highlights(_ user: String) async throws -> [StoryHighlight] {
        try await client.request("highlights", ["user_id": user], as: HighlightsAnswer.self).highlights
    }
    public func highlightStories(_ id: String, cursor: String?) async throws -> StoryPage {
        var params: [String: Any] = ["highlight_id": id]
        if let cursor { params["cursor"] = cursor }
        let answer = try await client.request("highlight_stories", params, as: StoriesAnswer.self)
        return StoryPage(stories: answer.stories, next: answer.next_cursor, users: answer.users ?? [])
    }
    public func saveHighlight(_ payload: [String: Any]) async throws -> StoryHighlight? {
        let answer = try await client.request("highlight_save", payload, as: HighlightAnswer.self)
        return answer.deleted == true ? nil : answer.highlight
    }
    public func deleteHighlight(_ id: String) async throws {
        _ = try await client.request("highlight_delete", ["highlight_id": id], as: EmptyPayload.self)
    }
    public func reorderHighlights(_ ids: [String]) async throws {
        _ = try await client.request("highlights_reorder", ["highlight_ids": ids], as: EmptyPayload.self)
    }
    public func settings(_ changes: [String: Any]) async throws -> StorySettings {
        try await client.request("stories_settings", changes, as: StorySettings.self)
    }
    public func closeFriends(_ ids: [String]?) async throws -> [String] {
        try await client.request("close_friends", ids.map { ["user_ids": $0] } ?? [:], as: IDsAnswer.self).user_ids
    }
    public func hiddenFrom(_ ids: [String]?) async throws -> [String] {
        try await client.request("stories_hidden_from", ids.map { ["user_ids": $0] } ?? [:], as: IDsAnswer.self).user_ids
    }
    public func hidePeer(_ user: String, hidden: Bool) async throws {
        _ = try await client.request("stories_hide_peer", ["user_id": user, "hidden": hidden], as: EmptyPayload.self)
    }
    public func notify(_ user: String, on: Bool) async throws {
        _ = try await client.request("stories_notify", ["user_id": user, "notify": on], as: EmptyPayload.self)
    }
    public func report(_ user: String, story: String, reason: String, comment: String) async throws {
        _ = try await client.request("story_report", ["user_id": user, "story_id": story, "reason": reason, "comment": comment], as: EmptyPayload.self)
    }
    public func share(_ user: String, story: String, conversations: [String], comment: String, key: String) async throws -> StoryShareResult {
        // The server writes the story and the comment into the chats itself: into a protected one it cannot, and the
        // comment is not for it to read.
        let closed = (client as? ChatClient)?.closed
        let open = conversations.filter { closed?($0) != true }, rest = conversations.filter { !open.contains($0) }
        guard !open.isEmpty else { throw ChatError.server(code: 412, message: Strings.Story.sendFailed, reason: "e2ee_required") }
        let answer = try await client.request("story_share", ["user_id": user, "story_id": story, "conversation_ids": open, "comment": comment,
                                                              "client_message_id": key], as: ShareAnswer.self)
        return StoryShareResult(sent: answer.sent.count, failed: answer.failed.map(\.conversation_id) + rest)
    }
}
