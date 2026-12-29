import XCTest
@testable import PairxChatCore

/// A stand-in for `pairx-stories` behind the socket: answers as the server does and records what it was asked.
@MainActor final class FakeStoriesService: StoriesService {
    var onFrame: ((StoryFrame) -> Void)?
    var feedAnswer = StoryFeed(state: "s1", not_modified: nil, peers: [], hidden_count: 0, users: [])
    var peers: [String: StoryPeer] = [:]
    var full: [String: Story] = [:]
    var viewed: [(String, [String])] = []
    var reads: [(String, String)] = []
    var reactions: [(String, String?)] = []
    var failReaction = false
    var tickets = 0
    var sent: [[String: Any]] = []
    var sendError: Error?
    /// Holds the answer of `send` back.
    var beforeAnswer: (@MainActor () async -> Void)?

    func feed(state: String?, hidden: Bool) async throws -> StoryFeed {
        if let state, state == feedAnswer.state { return StoryFeed(state: state, not_modified: true, peers: nil, hidden_count: nil, users: nil) }
        return feedAnswer
    }
    var askedPeers: [String] = []
    func peer(_ user: String) async throws -> (StoryPeer, [StoryUser]) {
        askedPeers.append(user)
        await Task.yield()
        return (peers[user] ?? StoryPeer(user_id: user, max_id: nil, max_read_id: nil, close_friends: nil, count: 0, hidden: nil, notify: nil, stories: []), [])
    }
    func stories(_ user: String, ids: [String]) async throws -> ([Story], [StoryUser]) { (ids.compactMap { full[$0] }, []) }
    func maxIDs(_ users: [String]) async throws -> [StoryPeer] { users.compactMap { peers[$0] } }
    func read(_ user: String, maxID: String) async throws { reads.append((user, maxID)) }
    func view(_ user: String, ids: [String]) async throws { viewed.append((user, ids)) }
    func react(_ user: String, story: String, reaction: String?) async throws {
        if failReaction { throw ChatError.server(code: 404, message: "История недоступна.") }
        reactions.append((story, reaction))
    }
    func viewers(story: String, cursor: String?, query: String?, friendsOnly: Bool, reactionsFirst: Bool) async throws -> StoryViewersPage {
        StoryViewersPage(expired: false, viewers: [], counters: StoryCounters(views: 0, reactions: 0, shares: 0), next_cursor: nil, users: [])
    }
    func archive(cursor: String?) async throws -> StoryPage { StoryPage(stories: [], next: nil, users: []) }
    func beginUpload(kind: String, size: Int, sha256: String, coverMs: Int) async throws -> StoryUploadTicket {
        tickets += 1
        return StoryUploadTicket(upload_id: "u\(tickets)", upload_url: "https://api.zeyt.org/stories/upload/t\(tickets)", chunk: 1 << 20,
                                 expires_at: Date().timeIntervalSince1970 + 86_400)
    }
    /// What a request for a cancelled story is answered: whether the server has it (StoryUploadQueue.recall).
    var has: Set<String> = [], looked: [String] = []
    func send(_ payload: [String: Any]) async throws -> Story {
        if let id = payload["client_request_id"] as? String, let upload = payload["upload_id"] as? String, !upload.hasPrefix("u") {
            looked.append(id)
            if let sendError { throw sendError }
            throw ChatError.server(code: has.contains(id) ? 409 : 400, message: "", reason: has.contains(id) ? "publish_other_data" : "file_missing")
        }
        sent.append(payload)
        await beforeAnswer?()
        if let sendError { throw sendError }
        return story("900", "me", media: true)
    }
    func edit(story: String, changes: [String: Any]) async throws -> Story { full[story]! }
    var deleted: [String] = [], deleteError: Error?
    func delete(_ ids: [String]) async throws {
        if let deleteError { throw deleteError }
        deleted += ids
    }
    func highlights(_ user: String) async throws -> [StoryHighlight] { [] }
    /// Pages of a section by the cursor that asks for them ("" the first); one that is missing fails.
    var highlightPages: [String: StoryPage] = ["": StoryPage(stories: [], next: nil, users: [])]
    func highlightStories(_ id: String, cursor: String?) async throws -> StoryPage {
        guard let page = highlightPages[cursor ?? ""] else { throw ChatError.transport("offline") }
        return page
    }
    func saveHighlight(_ payload: [String: Any]) async throws -> StoryHighlight? { nil }
    func deleteHighlight(_ id: String) async throws {}
    func reorderHighlights(_ ids: [String]) async throws {}
    func settings(_ changes: [String: Any]) async throws -> StorySettings { .initial }
    func closeFriends(_ ids: [String]?) async throws -> [String] { ids ?? [] }
    var hidden: [String] = []
    var hiddenWrites = 0
    func hiddenFrom(_ ids: [String]?) async throws -> [String] {
        if let ids { hidden = ids; hiddenWrites += 1 }
        return hidden
    }
    func hidePeer(_ user: String, hidden: Bool) async throws {}
    func notify(_ user: String, on: Bool) async throws {}
    func report(_ user: String, story: String, reason: String, comment: String) async throws {}
    func share(_ user: String, story: String, conversations: [String], comment: String, key: String) async throws -> StoryShareResult {
        StoryShareResult(sent: conversations.count, failed: [])
    }
}

private func story(_ id: String, _ user: String, media: Bool = true, skipped: Bool = false) -> Story {
    let now = Date().timeIntervalSince1970
    var value = Story(id: id, user_id: user, date: now - 60, expires_at: now + 3600,
                      media: media ? StoryMedia(kind: "photo", url: "https://api.zeyt.org/stories/media/\(id).jpg?exp=1&sig=x",
                                                poster: "https://api.zeyt.org/stories/media/\(id).jpg?exp=1&sig=x", thumb: "", width: 1080, height: 1920, duration_ms: nil) : nil)
    if skipped { value.skipped = true; value.media = nil }
    return value
}

private func peer(_ user: String, _ stories: [Story], read: String = "0", close: Bool = false) -> StoryPeer {
    StoryPeer(user_id: user, max_id: stories.last?.id, max_read_id: read, close_friends: close, count: stories.count, hidden: nil, notify: nil, stories: stories)
}

final class StoryModelTests: XCTestCase {
    func testServerAnswersDecode() throws {
        let json = """
        {"state":"ab","hidden_count":1,"users":[{"id":"2","name":"Аня","username":"anya","mobile_account_id":"acc"}],
         "peers":[{"user_id":"2","max_id":"11","max_read_id":"10","close_friends":true,"count":2,"stories":[
           {"id":"11","user_id":"2","date":1,"expires_at":2,"caption":"Привет","entities":[{"type":"mention","offset":0,"length":3,"user_id":"5"}],
            "areas":[{"type":"link","x":10,"y":10,"w":30,"h":8,"rotation":0,"url":"https://pairx.org"}],"allow_sharing":false,"edited":false,
            "close_friends":true,"active":true,"media":{"kind":"video","url":"https://api.zeyt.org/stories/media/abc.mp4?exp=1&sig=s",
            "poster":"https://api.zeyt.org/stories/media/def.jpg?exp=1&sig=s","thumb":"AAEC","width":720,"height":1280,"duration_ms":15000}}]}]}
        """
        let feed = try JSONDecoder().decode(StoryFeed.self, from: Data(json.utf8))
        let peer = try XCTUnwrap(feed.peers?.first)
        XCTAssertTrue(peer.hasUnread)
        XCTAssertEqual(peer.storyCount, 2)
        let story = try XCTUnwrap(peer.stories.first)
        XCTAssertEqual(story.media?.duration, 15)
        XCTAssertEqual(story.media?.cacheKey, "abc.mp4", "the file key does not change with the signed link")
        XCTAssertFalse(story.sharable)
        XCTAssertEqual(story.areas?.first?.url, "https://pairx.org")
        XCTAssertEqual(feed.users?.first?.username, "anya")
    }

    func testStoryFramesAndRefsDecode() throws {
        let frame = try ChatProtocol.decode(#"{"type":"stories","event":"deleted","user_id":"2","story_ids":["5","6"]}"#)
        XCTAssertEqual(frame, .stories(StoryFrame(event: "deleted", userID: "2", storyIDs: ["5", "6"])))
        let message = try JSONDecoder().decode(Message.self, from: Data(#"{"id":"1","conversation_id":"2","sender_id":"3","text":"","created_at":1,"story":{"user_id":"3","story_id":"9","kind":"share"}}"#.utf8))
        XCTAssertEqual(message.story, StoryRef(user_id: "3", story_id: "9", kind: "share"))
    }

    func testDraftPayloadSendsOnlyWhatTheAudienceUses() {
        var draft = StoryDraft()
        draft.caption = "Привет"
        draft.audience = .selected
        draft.allow = ["5"]; draft.except = ["6"]
        draft.areas = [StoryArea(type: "reaction", x: 50, y: 50, w: 20, h: 10, emoji: "🔥")]
        let payload = draft.payload(uploadID: "u", requestID: "r")
        XCTAssertEqual(payload["allow"] as? [String], ["5"])
        XCTAssertNil(payload["except"], "exceptions do not apply to chosen people")
        XCTAssertEqual((payload["areas"] as? [[String: Any]])?.first?["emoji"] as? String, "🔥")
        draft.audience = .friends
        XCTAssertNil(draft.payload(uploadID: "u", requestID: "r")["allow"])
        XCTAssertEqual(draft.payload(uploadID: "u", requestID: "r")["except"] as? [String], ["6"])
    }
}

@MainActor final class StoriesStoreTests: XCTestCase {
    func testFeedPutsMeFirstThenUnreadAndSkipsUnchangedAnswers() async {
        let service = FakeStoriesService()
        service.feedAnswer.peers = [peer("me", [story("1", "me")], read: "1"), peer("2", [story("2", "2")], read: "2"), peer("3", [story("3", "3")], close: true)]
        let store = StoriesStore(service: service, selfID: "me")
        await store.loadFeed()
        XCTAssertEqual(store.bar.map(\.user_id), ["me", "3", "2"], "mine first, then unread")
        XCTAssertEqual(store.ring(for: "3"), StoryRing(unread: true, closeFriends: true))
        var changes = 0
        store.onChange = { changes += 1 }
        await store.loadFeed()
        XCTAssertEqual(changes, 0, "not_modified changes nothing")
    }

    func testWatchingMovesTheRingAtOnceAndSendsViewsAndReadInABatch() async {
        let service = FakeStoriesService()
        service.feedAnswer.peers = [peer("2", [story("5", "2"), story("6", "2")])]
        let store = StoriesStore(service: service, selfID: "me")
        store.viewDelay = 50_000_000
        await store.loadFeed()
        XCTAssertEqual(store.startIndex(of: "2"), 0)
        store.seen(story("5", "2"))
        XCTAssertEqual(store.startIndex(of: "2"), 1, "the next unread")
        XCTAssertEqual(store.ring(for: "2")?.unread, true, "one still unread")
        store.seen(story("6", "2"))
        XCTAssertEqual(store.ring(for: "2")?.unread, false)
        XCTAssertEqual(store.bar.first?.user_id, "2")
        await store.flushViews()
        XCTAssertEqual(service.viewed.first?.0, "2")
        XCTAssertEqual(Set(service.viewed.flatMap(\.1)), ["5", "6"])
        XCTAssertEqual(service.reads.last?.1, "6", "read up to the last seen")
        service.reads.removeAll()
        await store.flushViews()
        XCTAssertTrue(service.reads.isEmpty, "nothing new, nothing sent")
    }

    func testMyOwnViewsAreNotCounted() async {
        let service = FakeStoriesService()
        let store = StoriesStore(service: service, selfID: "me")
        store.seen(story("7", "me"))
        await store.flushViews()
        XCTAssertTrue(service.viewed.isEmpty)
    }

    /// Views of my story come without a frame: opening it reads the counters again.
    func testOpeningMyStoryReadsItsCountersAgain() async {
        let service = FakeStoriesService()
        let store = StoriesStore(service: service, selfID: "me")
        var mine = story("8", "me"); mine.views = 0
        store.published(mine)
        mine.views = 1
        service.full["8"] = mine
        let refreshed = expectation(description: "counters")
        store.onChange = { if store.story("me", "8")?.views == 1 { refreshed.fulfill() } }
        store.seen(store.story("me", "8")!)
        await fulfillment(of: [refreshed], timeout: 2)
    }

    func testAReactionShowsAtOnceAndIsTakenBackOnRefusal() async {
        let service = FakeStoriesService()
        service.feedAnswer.peers = [peer("2", [story("5", "2")])]
        let store = StoriesStore(service: service, selfID: "me")
        await store.loadFeed()
        let target = store.stories(of: "2")[0]
        let first = await store.react(target, "🔥")
        XCTAssertNil(first)
        XCTAssertEqual(store.story("2", "5")?.reaction, "🔥")
        service.failReaction = true
        let refused = await store.react(target, "❤️")
        XCTAssertNotNil(refused)
        XCTAssertEqual(store.story("2", "5")?.reaction, "🔥", "back to what the server has")
    }

    func testPlaceholdersBecomeFullStoriesAndDeletedOnesDisappear() async {
        let service = FakeStoriesService()
        service.feedAnswer.peers = [peer("2", [story("5", "2"), story("6", "2", skipped: true), story("7", "2", skipped: true)])]
        service.full = ["6": story("6", "2")]
        var gone = story("7", "2"); gone.unavailable = true; gone.media = nil
        service.full["7"] = gone
        let store = StoriesStore(service: service, selfID: "me")
        await store.loadFeed()
        await store.ensureFull("2", around: 0)
        XCTAssertEqual(store.stories(of: "2").map(\.id), ["5", "6"])
        XCTAssertTrue(store.stories(of: "2").allSatisfy(\.isFull))
        store.handle(StoryFrame(event: "deleted", userID: "2", storyIDs: ["5"]))
        XCTAssertEqual(store.stories(of: "2").map(\.id), ["6"])
    }

    /// Saving a section replaces its list on the server: a part of it must never pass for the whole.
    func testASectionIsReadWholeOrNotAtAll() async throws {
        let service = FakeStoriesService()
        service.highlightPages = ["": StoryPage(stories: [story("1", "me")], next: "a", users: []), "a": StoryPage(stories: [story("2", "me")], next: nil, users: [])]
        let ids = try await service.allHighlightStories("7")
        XCTAssertEqual(ids, ["1", "2"])
        service.highlightPages["a"] = nil
        do { _ = try await service.allHighlightStories("7"); XCTFail("a missing page passed for the end") } catch {}
    }

    /// What the viewer would open next is fetched before it is asked for, once, and counts as seen by nobody.
    func testLookingAheadFindsTheFirstUnseenStoryAndMarksNothing() async {
        let service = FakeStoriesService()
        service.feedAnswer = StoryFeed(state: "s1", not_modified: nil, peers: [
            peer("101", [story("5", "101")], read: "0"),
            peer("2", [story("10", "2"), story("11", "2", skipped: true)], read: "10"),
            peer("3", [story("20", "3")], read: "20"),
        ], hidden_count: 0, users: [])
        service.full = ["11": story("11", "2")]
        service.peers = ["4": peer("4", [story("30", "4"), story("31", "4")], read: "0")]
        let store = StoriesStore(service: service, selfID: "101")
        var fed = 0
        store.onFeed = { fed += 1 }
        await store.loadFeed()
        XCTAssertEqual(fed, 1)
        await store.loadFeed()
        XCTAssertEqual(fed, 1, "an unchanged feed has nothing to fetch")
        XCTAssertEqual(store.unseen, ["2"], "neither mine nor a person seen to the end")
        let next = await store.upcoming("2")
        XCTAssertEqual(next?.id, "11", "the first unseen, not the first")
        XCTAssertEqual(next?.isFull, true)
        // A person of whom nothing is known: asked once, by two at the same time.
        async let ahead = store.open("4")
        async let viewer = store.open("4")
        let both = await (ahead, viewer)
        XCTAssertEqual(both.0.map(\.id), ["30", "31"]); XCTAssertEqual(both.1.map(\.id), ["30", "31"])
        XCTAssertEqual(service.askedPeers, ["4"])
        let gone = await store.upcoming("9")
        XCTAssertNil(gone)
        await store.flushViews()
        XCTAssertTrue(service.viewed.isEmpty && service.reads.isEmpty)
        XCTAssertEqual(store.unseen, ["2"])
    }

    func testReadOnAnotherDeviceArrivesAsAFrame() async {
        let service = FakeStoriesService()
        service.feedAnswer.peers = [peer("2", [story("5", "2")])]
        let store = StoriesStore(service: service, selfID: "me")
        await store.loadFeed()
        store.handle(StoryFrame(event: "read", userID: "2", maxID: "5"))
        XCTAssertEqual(store.ring(for: "2")?.unread, false)
    }
}

/// The upload queue with a stand-in uploader: tickets, uploads, the publication and what is kept on disk.
private final class FakeUploader: StoryUploading, @unchecked Sendable {
    var outcomes: [Error?] = []
    var calls = 0
    func upload(file: URL, size: Int, ticket: StoryUploadTicket, progress: @escaping @Sendable (Double) -> Void) async throws {
        calls += 1
        if !outcomes.isEmpty, let error = outcomes.removeFirst() { throw error }
        progress(1)
    }
}

/// An uploader that does with each file what the test says.
private final class ScriptedUploader: StoryUploading, @unchecked Sendable {
    private let work: @Sendable (URL) async throws -> Void
    init(_ work: @escaping @Sendable (URL) async throws -> Void) { self.work = work }
    func upload(file: URL, size: Int, ticket: StoryUploadTicket, progress: @escaping @Sendable (Double) -> Void) async throws { try await work(file) }
}
private final class Marks: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [String] = []
    func add(_ mark: String) { lock.withLock { all.append(mark) } }
    func has(_ mark: String) -> Bool { lock.withLock { all.contains(mark) } }
    func count(_ mark: String) -> Int { lock.withLock { all.filter { $0 == mark }.count } }
}

@MainActor final class StoryUploadQueueTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("story-queue-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: directory) }

    private func source() throws -> URL {
        let file = directory.appendingPathComponent("source-\(UUID().uuidString).jpg")
        try Data(repeating: 7, count: 4096).write(to: file)
        return file
    }

    private func wait(_ condition: @escaping () -> Bool) async {
        for _ in 0..<1000 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    func testAStoryUploadsAndPublishesOnceWithItsRequestID() async throws {
        let service = FakeStoriesService(), uploader = FakeUploader()
        let queue = StoryUploadQueue(directory: directory.appendingPathComponent("q"), service: service, uploader: uploader)
        var published: [Story] = []
        queue.onPublished = { published.append($0) }
        var draft = StoryDraft(); draft.caption = "Привет"
        let item = try queue.enqueue(file: try source(), kind: "photo", draft: draft)
        XCTAssertEqual(item.sha256.count, 64)
        queue.setConnected(true)
        await wait { !published.isEmpty }
        XCTAssertEqual(published.count, 1)
        XCTAssertEqual(service.sent.first?["client_request_id"] as? String, item.requestID)
        XCTAssertEqual(service.sent.first?["caption"] as? String, "Привет")
        XCTAssertTrue(queue.items.isEmpty)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("q").path))?.count, 0, "nothing left on disk")
    }

    func testARejectedFileFailsAndAnExpiredLinkIsRenewed() async throws {
        let service = FakeStoriesService(), uploader = FakeUploader()
        uploader.outcomes = [StoryUploadError.expired, nil]
        let queue = StoryUploadQueue(directory: directory.appendingPathComponent("q"), service: service, uploader: uploader)
        queue.retryDelay = 20_000_000
        var published = 0
        queue.onPublished = { _ in published += 1 }
        try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        queue.setConnected(true)
        await wait { published == 1 }
        XCTAssertEqual(service.tickets, 2, "a new link after the old one expired")
        uploader.outcomes = [StoryUploadError.rejected("Видео должно быть в H.264.")]
        let bad = try queue.enqueue(file: try source(), kind: "video", draft: StoryDraft())
        await wait { queue.items.first?.phase == .failed }
        XCTAssertEqual(queue.items.first?.error, "Видео должно быть в H.264.")
        XCTAssertEqual(queue.items.first?.id, bad.id)
        queue.cancel(bad.id)
        XCTAssertTrue(queue.items.isEmpty)
    }

    /// «Повторить» after a refusal asks for a new upload link: retrying the refused one could never succeed.
    func testRetryAfterARefusalUploadsWithANewTicket() async throws {
        let service = FakeStoriesService(), uploader = FakeUploader()
        uploader.outcomes = [StoryUploadError.rejected("Invalid upload link."), nil]
        let queue = StoryUploadQueue(directory: directory.appendingPathComponent("q"), service: service, uploader: uploader)
        var published = 0
        queue.onPublished = { _ in published += 1 }
        let item = try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        queue.setConnected(true)
        await wait { queue.items.first?.phase == .failed }
        XCTAssertEqual(service.tickets, 1)
        queue.retry(item.id)
        await wait { published == 1 }
        XCTAssertEqual(published, 1)
        XCTAssertEqual(service.tickets, 2, "the retry starts over with a new link")
    }

    func testWaitingStoriesSurviveARestartAndGoOutWhenConnected() async throws {
        let folder = directory.appendingPathComponent("q")
        let service = FakeStoriesService(), uploader = FakeUploader()
        do {
            let queue = StoryUploadQueue(directory: folder, service: service, uploader: uploader)
            try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
            XCTAssertEqual(uploader.calls, 0, "offline: nothing is sent")
        }
        let reopened = StoryUploadQueue(directory: folder, service: service, uploader: uploader)
        XCTAssertEqual(reopened.items.count, 1)
        var published = 0
        reopened.onPublished = { _ in published += 1 }
        reopened.setConnected(true)
        await wait { published == 1 }
        XCTAssertEqual(published, 1)
    }

    func testAnUncertainPublicationIsRepeatedWithTheSameRequest() async throws {
        let service = FakeStoriesService(), uploader = FakeUploader()
        service.sendError = ChatError.server(code: 504, message: "Нет подтверждения от сервера.")
        let queue = StoryUploadQueue(directory: directory.appendingPathComponent("q"), service: service, uploader: uploader)
        queue.retryDelay = 20_000_000
        var published = 0
        queue.onPublished = { _ in published += 1 }
        try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        queue.setConnected(true)
        await wait { service.sent.count >= 1 }
        service.sendError = nil
        queue.setConnected(true)
        await wait { published == 1 }
        let keys = Set(service.sent.compactMap { $0["client_request_id"] as? String })
        XCTAssertEqual(keys.count, 1, "the server returns the same story for the same request")
        XCTAssertEqual(uploader.calls, 1, "the file is not uploaded again")
    }

    private func left() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("q").path)) ?? [] }

    /// Cancelled while it uploads: the upload stops, nothing is published, and the next story goes.
    func testACancelledStoryStopsAndIsNeverPublished() async throws {
        let marks = Marks(), service = FakeStoriesService()
        let uploader = ScriptedUploader { _ in
            marks.add("begun")
            guard !marks.has("open") else { return }
            do { while true { try await Task.sleep(nanoseconds: 5_000_000) } } catch { marks.add("stopped"); throw error }
        }
        let queue = StoryUploadQueue(directory: directory.appendingPathComponent("q"), service: service, uploader: uploader)
        var published = 0
        queue.onPublished = { _ in published += 1 }
        let first = try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        queue.setConnected(true)
        await wait { marks.has("begun") }
        marks.add("open")
        queue.cancel(first.id)
        XCTAssertTrue(queue.items.isEmpty)
        await wait { marks.has("stopped") }
        XCTAssertTrue(marks.has("stopped"))
        let second = try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        await wait { published == 1 }
        XCTAssertEqual(service.sent.map { $0["client_request_id"] as? String }, [second.requestID])
        XCTAssertTrue(queue.items.isEmpty); XCTAssertEqual(left(), [])
    }

    /// The upload had just ended when the story was cancelled: it neither comes back nor goes out.
    func testAnUploadThatEndsAfterTheCancelSendsNothing() async throws {
        let marks = Marks(), service = FakeStoriesService()
        let uploader = ScriptedUploader { _ in
            marks.add("begun")
            // Deaf to the cancelling.
            while !marks.has("open") { await Task.detached { try? await Task.sleep(nanoseconds: 5_000_000) }.value }
            marks.add("ended")
        }
        let queue = StoryUploadQueue(directory: directory.appendingPathComponent("q"), service: service, uploader: uploader)
        var published = 0
        queue.onPublished = { _ in published += 1 }
        let first = try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        queue.setConnected(true)
        await wait { marks.has("begun") }
        queue.cancel(first.id)
        marks.add("open")
        await wait { marks.has("ended") }
        let second = try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        await wait { published == 1 }
        XCTAssertEqual(service.sent.map { $0["client_request_id"] as? String }, [second.requestID])
        XCTAssertTrue(queue.items.isEmpty); XCTAssertEqual(left(), [])
    }

    /// The server is already making it: the story is deleted as soon as it has answered, and never shown.
    func testAStoryCancelledWhileItIsPublishedIsDeleted() async throws {
        let marks = Marks(), service = FakeStoriesService()
        service.beforeAnswer = { while !marks.has("answer") { try? await Task.sleep(nanoseconds: 5_000_000) } }
        let queue = StoryUploadQueue(directory: directory.appendingPathComponent("q"), service: service, uploader: FakeUploader())
        var published = 0
        queue.onPublished = { _ in published += 1 }
        let item = try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        queue.setConnected(true)
        await wait { service.sent.count == 1 }
        queue.cancel(item.id)
        XCTAssertTrue(queue.items.isEmpty)
        marks.add("answer")
        await wait { self.left().isEmpty }
        XCTAssertEqual(service.deleted, ["900"]); XCTAssertEqual(published, 0)
        XCTAssertEqual(service.sent.count, 1); XCTAssertEqual(service.looked, [])
    }

    /// The answer was lost, then the story was cancelled and the app closed: the next run finds it and deletes it.
    func testAStoryCancelledAfterALostAnswerIsFoundAndDeleted() async throws {
        let service = FakeStoriesService(), folder = directory.appendingPathComponent("q")
        service.sendError = ChatError.transport("")
        let first = StoryUploadQueue(directory: folder, service: service, uploader: FakeUploader())
        first.retryDelay = 60_000_000_000
        let item = try first.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        first.setConnected(true)
        await wait { service.sent.count == 1 }
        first.setConnected(false)
        first.cancel(item.id)
        XCTAssertTrue(first.items.isEmpty); XCTAssertEqual(left(), [item.id], "remembered")

        service.sendError = nil; service.has = [item.requestID]
        let next = StoryUploadQueue(directory: folder, service: service, uploader: FakeUploader())
        next.retryDelay = 1_000_000
        var published = 0
        next.onPublished = { _ in published += 1 }
        XCTAssertTrue(next.items.isEmpty, "a cancelled story is not shown again")
        next.setConnected(true)
        await wait { self.left().isEmpty }
        XCTAssertEqual(service.deleted, ["900"]); XCTAssertEqual(service.looked, [item.requestID])
        XCTAssertEqual(service.sent.map { $0["client_request_id"] as? String }, [item.requestID, item.requestID])
        XCTAssertEqual(published, 0); XCTAssertEqual(left(), [])
    }

    /// It was deleted, and the answer to that was lost too: the server tells only that it is gone, or no longer has its file.
    func testACancelledStoryDeletedBeforeIsForgotten() async throws {
        let answer = Data(#"{"story":{"id":"900","deleted":true}}"#.utf8)
        XCTAssertThrowsError(try ChatProtocol.decodePayload(ChatStoriesService.StoryAnswer.self, from: answer)) { XCTAssertTrue($0 is StoryDeleted) }
        let gone: [Error] = [StoryDeleted(), ChatError.server(code: 400, message: "", reason: "file_missing")]
        for error in gone {
            let service = FakeStoriesService()
            service.sendError = ChatError.transport("")
            let queue = StoryUploadQueue(directory: directory.appendingPathComponent("q"), service: service, uploader: FakeUploader())
            queue.retryDelay = 1_000_000
            var published = 0
            queue.onPublished = { _ in published += 1 }
            let item = try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
            queue.setConnected(true)
            await wait { service.sent.count >= 1 }
            queue.setConnected(false)
            queue.cancel(item.id)
            service.has = [item.requestID]; service.sendError = nil
            service.beforeAnswer = { service.sendError = error }
            queue.setConnected(true)
            await wait { self.left().isEmpty }
            XCTAssertEqual(left(), []); XCTAssertEqual(published, 0); XCTAssertEqual(service.deleted, [])
        }
    }

    /// The server never had it: looking makes nothing, and it is forgotten; a delete that fails is repeated.
    func testACancelledStoryTheServerNeverHadIsForgotten() async throws {
        let service = FakeStoriesService()
        service.sendError = ChatError.transport("")
        let queue = StoryUploadQueue(directory: directory.appendingPathComponent("q"), service: service, uploader: FakeUploader())
        queue.retryDelay = 1_000_000
        var published = 0
        queue.onPublished = { _ in published += 1 }
        let never = try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        queue.setConnected(true)
        await wait { service.sent.count >= 1 }
        queue.setConnected(false)
        queue.cancel(never.id)
        let asked = service.sent.count
        service.sendError = nil
        queue.setConnected(true)
        await wait { self.left().isEmpty }
        XCTAssertEqual(service.looked.suffix(2), [never.requestID, never.requestID])
        XCTAssertEqual(service.sent.count, asked, "it is not published to be deleted")
        XCTAssertEqual(service.deleted, []); XCTAssertEqual(published, 0); XCTAssertEqual(left(), [])
    }

    func testAMissingOrChangedFileFailsAndTheNextStoryGoes() async throws {
        let service = FakeStoriesService()
        let queue = StoryUploadQueue(directory: directory.appendingPathComponent("q"), service: service, uploader: FakeUploader())
        var published = 0
        queue.onPublished = { _ in published += 1 }
        let gone = try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        let changed = try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        let good = try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        try FileManager.default.removeItem(at: queue.fileURL(gone))
        try Data([1]).write(to: queue.fileURL(changed))
        queue.setConnected(true)
        await wait { published == 1 }
        XCTAssertEqual(service.sent.map { $0["client_request_id"] as? String }, [good.requestID])
        XCTAssertEqual(queue.items.map(\.id), [gone.id, changed.id])
        XCTAssertEqual(queue.items.map(\.phase), [.failed, .failed])
        XCTAssertEqual(queue.items.map(\.error), [Strings.Media.attachmentUnreadable, Strings.Story.fileChanged])
    }

    /// One that keeps failing lets the others go, and goes itself when it can.
    func testAStoryThatKeepsFailingDoesNotHoldTheOthers() async throws {
        let marks = Marks(), service = FakeStoriesService()
        let uploader = ScriptedUploader { file in
            if marks.has(file.deletingLastPathComponent().lastPathComponent), !marks.has("open") { throw StoryUploadError.transient("") }
        }
        let queue = StoryUploadQueue(directory: directory.appendingPathComponent("q"), service: service, uploader: uploader)
        queue.retryDelay = 1_000_000
        var published = 0
        queue.onPublished = { _ in published += 1 }
        let stuck = try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        marks.add(stuck.id)
        let second = try queue.enqueue(file: try source(), kind: "photo", draft: StoryDraft())
        queue.setConnected(true)
        await wait { published == 1 }
        XCTAssertEqual(service.sent.map { $0["client_request_id"] as? String }, [second.requestID])
        XCTAssertEqual(queue.items.map(\.id), [stuck.id])
        marks.add("open")
        await wait { published == 2 }
        XCTAssertEqual(service.sent.map { $0["client_request_id"] as? String }, [second.requestID, stuck.requestID])
    }

    /// Through the media storage: a repeat goes on with the same ciphertext and the parts the storage has.
    func testARepeatGoesOnWithTheKeptUpload() async throws {
        let stand = try await MediaStand.start(partSize: 4096, partsFrom: 1)
        BucketRoute.shared.retryDelays = []
        defer { stand.stop(); BucketRoute.shared.retryDelays = [2, 5]; EncryptedMedia.shared.forget() }
        EncryptedMedia.shared.connect(hosts: [stand.host], links: { _ in MediaURLs(urls: [:], expiresIn: 0) })
        let marks = Marks(), begun = Begun(), service = FakeStoriesService()
        let request: EncryptedMedia.Request = { op, params in
            if op == "media_upload_begin" { begun.requests.append(params["client_request_id"] as? String ?? ""); begun.hashes.append(params["sha256"] as? String ?? "") }
            if op == "media_upload_finish", !marks.has("open") {
                begun.whole.insert(params["upload_id"] as? String ?? "")
                throw ChatError.server(code: 0, message: "")
            }
            return try await stand.request(op, params)
        }
        let queue = StoryUploadQueue(directory: directory.appendingPathComponent("q"), service: service, uploader: FakeUploader())
        queue.storage = { request }
        queue.retryDelay = 10_000_000
        var published = 0
        queue.onPublished = { _ in published += 1 }
        let picture = directory.appendingPathComponent("picture.jpg")
        try XCTUnwrap(Data(base64Encoded: demoPhotoBase64)).write(to: picture)
        let item = try queue.enqueue(file: picture, kind: "photo", draft: StoryDraft())
        queue.setConnected(true)
        await wait { !begun.whole.isEmpty && begun.requests.count > 2 }
        XCTAssertTrue(FileManager.default.fileExists(atPath: queue.fileURL(item).deletingLastPathComponent().appendingPathComponent("sealed-file").path))
        marks.add("open")
        await wait { published == 1 }
        XCTAssertEqual(published, 1)
        XCTAssertEqual(Set(begun.requests).count, 2, "one upload for the file, one for its thumbnail")
        XCTAssertEqual(Set(begun.hashes).count, 2, "nothing is encrypted twice")
        for id in begun.whole {
            let puts = stand.log.filter { $0.hasPrefix("PUT /put/\(id)/") }
            XCTAssertFalse(puts.isEmpty)
            XCTAssertEqual(puts.count, Set(puts).count, "what the storage has does not go again")
        }
        XCTAssertEqual(service.sent.count, 1); XCTAssertEqual(left(), [])
    }
}
@MainActor private final class Begun { var requests: [String] = [], hashes: [String] = [], whole: Set<String> = [] }

/// A stand-in for the upload endpoint: parts in order, `GET` for the position, a broken connection once.
private final class UploadServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var received = 0
    nonisolated(unsafe) static var size = 0
    nonisolated(unsafe) static var breakOnce = true
    nonisolated(unsafe) static var puts = 0

    override class func canInit(with request: URLRequest) -> Bool { request.url?.path.hasPrefix("/stories/upload/") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        func answer(_ code: Int, _ state: String) {
            let body = try! JSONSerialization.data(withJSONObject: ["received": Self.received, "size": Self.size, "state": state])
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        if request.httpMethod == "GET" { answer(200, Self.received == Self.size ? "ready" : "receiving"); return }
        Self.puts += 1
        let range = request.value(forHTTPHeaderField: "Content-Range") ?? ""
        let start = Int(range.dropFirst(6).split(separator: "-").first ?? "") ?? -1
        let body = request.httpBodyStream.map { stream -> Data in
            stream.open(); defer { stream.close() }
            var data = Data(); var buffer = [UInt8](repeating: 0, count: 65_536)
            while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
            return data
        } ?? request.httpBody ?? Data()
        guard start == Self.received else { answer(409, "receiving"); return }
        Self.received += body.count
        if Self.breakOnce && Self.puts == 2 {
            Self.breakOnce = false
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        answer(200, Self.received == Self.size ? "ready" : "receiving")
    }
    override func stopLoading() {}
}

final class StoryHTTPUploaderTests: XCTestCase {
    func testPartsGoOnFromWhereTheServerStoppedAfterABrokenConnection() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString).bin")
        let bytes = Data((0..<(700 * 1024)).map { UInt8($0 % 251) })
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        UploadServer.received = 0; UploadServer.size = bytes.count; UploadServer.breakOnce = true; UploadServer.puts = 0
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UploadServer.self]
        let uploader = StoryHTTPUploader(origin: URL(string: "https://api.zeyt.org")!, configuration: configuration)
        let ticket = StoryUploadTicket(upload_id: "u", upload_url: "https://api.zeyt.org/stories/upload/t", chunk: 256 * 1024, expires_at: 0)
        try await uploader.upload(file: file, size: bytes.count, ticket: ticket) { _ in }
        XCTAssertEqual(UploadServer.received, bytes.count, "every byte once, though a reply was lost")
        let foreign = StoryUploadTicket(upload_id: "u", upload_url: "https://evil.example/stories/upload/t", chunk: 1, expires_at: 0)
        do { try await uploader.upload(file: file, size: bytes.count, ticket: foreign) { _ in }; XCTFail("a foreign link") }
        catch { XCTAssertEqual(error as? StoryUploadError, .rejected("Invalid upload link.")) }
    }
}

final class StoryMediaCacheTests: XCTestCase {
    /// A file on the device is known without loading or touching it: the viewer then shows no spinner.
    func testAKeptFileIsKnown() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stories-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = StoryMediaCache(directory: directory, origin: URL(string: "https://api.zeyt.org"))
        let link = "https://api.zeyt.org/stories/media/a.jpg?exp=1&sig=x"
        var here = await cache.has(url: link, key: "a.jpg")
        XCTAssertFalse(here)
        try Data([1]).write(to: directory.appendingPathComponent("a.jpg"))
        here = await cache.has(url: link, key: "a.jpg")
        XCTAssertTrue(here)
        here = await cache.has(url: directory.appendingPathComponent("demo.jpg").absoluteString, key: "demo.jpg")
        XCTAssertTrue(here, "the demonstration's files are local")
    }
}

final class StoryCaptionTests: XCTestCase {
    /// What a changed client marks as a link opens only if it is a web address.
    func testOnlyWebAddressesOpen() {
        let caption = "tel:+79001234567 tg://resolve pairx.org"
        XCTAssertNil(StoryCaption.target(of: StoryEntity(type: "url", offset: 0, length: 16), in: caption))
        XCTAssertNil(StoryCaption.target(of: StoryEntity(type: "url", offset: 17, length: 12), in: caption))
        XCTAssertEqual(StoryCaption.target(of: StoryEntity(type: "url", offset: 30, length: 9), in: caption), "https://pairx.org")
        XCTAssertNil(StoryCaption.target(of: StoryEntity(type: "text_link", offset: 0, length: 3, url: "javascript:alert(1)"), in: caption))
    }

    func testMentionsStayWhereTheirTextIsAndLinksAreFound() {
        let caption = "Пара с @Аня и @Аня 🙂 https://pairx.org/a тут"
        let entities = StoryCaption.entities(caption: caption, mentions: [StoryMentionLabel(text: "@Аня", userID: "5"), StoryMentionLabel(text: "@Аня", userID: "6")])
        XCTAssertEqual(entities.map(\.type), ["mention", "mention", "url"])
        XCTAssertEqual(entities[0].offset, 7, "UTF-16 offsets")
        XCTAssertEqual(entities[1].user_id, "6", "the second mention takes the next place with that text")
        XCTAssertEqual((caption as NSString).substring(with: NSRange(location: entities[2].offset, length: entities[2].length)), "https://pairx.org/a")
        let edited = StoryCaption.entities(caption: "Пара с Аней", mentions: [StoryMentionLabel(text: "@Аня", userID: "5")])
        XCTAssertTrue(edited.isEmpty, "an erased mention is dropped")
    }

    func testAPublishedCaptionGivesBackItsMentions() {
        let caption = "Привет, @Борис!"
        let mentions = StoryCaption.mentions(caption: caption, entities: [StoryEntity(type: "mention", offset: 8, length: 6, user_id: "9"), StoryEntity(type: "bold", offset: 0, length: 6)])
        XCTAssertEqual(mentions, [StoryMentionLabel(text: "@Борис", userID: "9")])
    }
}

final class StoryMediaCacheLimitTests: XCTestCase {
    private var folder: URL!

    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("story-cache-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    /// A file of so many megabytes that takes no room on the disk, last used `age` seconds ago.
    private func put(_ name: String, megabytes: UInt64, age: TimeInterval) throws -> URL {
        let file = folder.appendingPathComponent(name)
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: nil))
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: megabytes * 1024 * 1024)
        try handle.close()
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: file.path)
        return file
    }
    private var names: Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }

    func testTheOldestFilesGoOverTheLimit() async throws {
        let cache = StoryMediaCache(directory: folder, origin: nil)
        _ = try put("old.mp4", megabytes: 2, age: 300)
        _ = try put("middle.mp4", megabytes: 2, age: 200)
        _ = try put("new.mp4", megabytes: 2, age: 100)
        await cache.trim(limit: 4 * 1024 * 1024)
        XCTAssertEqual(names, ["middle.mp4", "new.mp4"])
    }

    func testLoadedFilesAreCountedAndTheCacheTrimmed() async throws {
        let cache = StoryMediaCache(directory: folder, origin: nil)
        _ = try put("old.mp4", megabytes: 290, age: 300)
        let first = try put("first.mp4", megabytes: 15, age: 100)
        await cache.count(first)
        XCTAssertEqual(names, ["old.mp4", "first.mp4"], "less than 20 MB came")
        let second = try put("second.mp4", megabytes: 15, age: 0)
        await cache.count(second)
        XCTAssertEqual(names, ["first.mp4", "second.mp4"])
    }
}

final class StoryDraftStoreTests: XCTestCase {
    func testADraftIsKeptWithItsSourceAndDrawingAndWipedAfter() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("story-draft-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("draft-source-\(UUID().uuidString).jpg")
        try Data(repeating: 1, count: 100).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let store = StoryDraftStore(directory: folder)
        var item = StoryEditorDraft.Item(kind: "text", x: 0.5, y: 0.3, scale: 1.2, rotation: 15)
        item.text = "Привет"; item.style = 1; item.color = 2; item.font = 3
        var settings = StoryDraft(); settings.caption = "Подпись"
        let draft = StoryEditorDraft(kind: "photo", file: "source.jpg", items: [item], canvasWidth: 390, story: settings, savedAt: Date().timeIntervalSince1970)
        try store.save(draft, source: source, drawing: Data([1, 2, 3]))
        let back = try XCTUnwrap(store.load())
        XCTAssertEqual(back.items, [item])
        XCTAssertEqual(back.story.caption, "Подпись")
        XCTAssertTrue(back.drawing)
        XCTAssertEqual(try Data(contentsOf: store.drawingURL), Data([1, 2, 3]))
        XCTAssertEqual(try Data(contentsOf: store.sourceURL(back)).count, 100)
        try store.save(back, source: nil, drawing: nil)
        XCTAssertFalse(try XCTUnwrap(store.load()).drawing, "a cleared drawing goes")
        XCTAssertNil(store.load(now: Date().addingTimeInterval(8 * 86_400)), "an old draft is not offered")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }
}

@MainActor final class StoryNotifyTests: XCTestCase {
    func testNotifyTurnsOnAndOff() async {
        let service = FakeStoriesService()
        service.feedAnswer.peers = [peer("2", [story("5", "2")])]
        let store = StoriesStore(service: service, selfID: "me")
        await store.loadFeed()
        XCTAssertFalse(store.notifies("2"))
        let on = await store.setNotify("2", true)
        XCTAssertNil(on)
        XCTAssertTrue(store.notifies("2"))
        _ = await store.setNotify("2", false)
        XCTAssertFalse(store.notifies("2"))
        XCTAssertEqual(AppPushTarget.story(["type": "story", "user_id": "102", "story_id": "9"]), "102")
        XCTAssertNil(AppPushTarget.story(["type": "chat", "user_id": "102"]))
    }

    /// «Скрыть мои истории» from the viewers adds one person to the list, keeps the others and writes nothing twice.
    func testHideMineAddsOnce() async {
        let service = FakeStoriesService()
        service.hidden = ["7"]
        let store = StoriesStore(service: service, selfID: "me")
        let first = await store.hideMine(from: "9")
        XCTAssertNil(first)
        XCTAssertEqual(service.hidden, ["7", "9"])
        _ = await store.hideMine(from: "9")
        XCTAssertEqual(service.hidden, ["7", "9"])
        XCTAssertEqual(service.hiddenWrites, 1)
    }
}
