import XCTest
@testable import PairxChatCore

/// Communities on iOS: the store against the demonstration's server. Port of SpacesTest.kt.
@MainActor final class SpacesTests: XCTestCase {
    var store: ChatStore!

    func make() async {
        let server = DemoChatServer(empty: false)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
        await waitUntil({ self.store.connected && self.store.spaces != nil }, "connected with the communities")
    }
    override func tearDown() { store?.teardown(); store = nil }
    func waitUntil(_ condition: @escaping () -> Bool, _ what: String, seconds: TimeInterval = 4) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }
    private func failure(_ block: () async throws -> Void) async -> Error? {
        do { try await block(); return nil } catch { return error }
    }

    func testTheListBringsMyCommunitiesAndKeepsChannelRowsOut() async throws {
        await make()
        XCTAssertTrue(store.spacesSupported)
        let spaces = try XCTUnwrap(store.spaces)
        XCTAssertEqual(spaces.map(\.id).sorted(), ["401", "402"])
        let club = try XCTUnwrap(spaces.first { $0.id == "401" })
        XCTAssertTrue(club.unread, "a message after my cursor"); XCTAssertEqual(club.unread_mentions, 1)
        XCTAssertEqual(club.last_section, "general"); XCTAssertEqual(club.last_sender_name, "Noah")
        XCTAssertFalse(try XCTUnwrap(spaces.first { $0.id == "402" }).unread)
        XCTAssertEqual(store.spaceMentions, 1, "the tab's badge")
        var channel = Conversation(id: "900", peer_id: "", name: "Блог")
        channel.kind = "channel"; channel.space_id = "901"
        store.conversations(store.conversations + [channel])
        XCTAssertFalse(store.conversations.contains { $0.kind == "channel" }, "Pairx has no channels as Telegram's")
    }

    /// Who is in a voice room shows on the page; entering one goes through the room's own call, the last one out closes it.
    func testVoiceRoomsShowWhoIsInsideAndTakeMeInAndOut() async throws {
        await make()
        XCTAssertTrue(store.voiceSupported)
        let club = try await store.loadSpace("401")
        let lobby = try XCTUnwrap(club.section("417"))
        XCTAssertEqual(lobby.call?.participants, 2)
        XCTAssertEqual(lobby.call?.people.map(\.id), ["104", "102"])
        XCTAssertNil(club.section("418")?.call, "nobody in «Игра 1»")
        // The page shows what goes on in each chat, and who is on.
        let general = try XCTUnwrap(club.section("413"))
        XCTAssertEqual(general.last_sender_name, "Noah"); XCTAssertNotNil(general.last_text); XCTAssertNotNil(general.last_at)
        XCTAssertGreaterThan(club.online ?? 0, 0)
        // And how many came since, as a forum topic counts them; a voice room's chat is not counted.
        XCTAssertGreaterThan(general.unread_count, 0)
        XCTAssertEqual(lobby.unread_count, 0)
        store.markSectionRead("401", "413")
        XCTAssertEqual(store.space("401")?.section("413")?.unread_count, 0, "read at once, before the server answers")
        XCTAssertEqual(store.spaces?.first { $0.id == "401" }?.voice_people, 2)
        let service = ChatCallService(client: store.client)
        let call = try await service.start(conversation: "418", video: false, requestID: "r1")
        XCTAssertEqual(call.kind, .voice)
        _ = try await service.join(call: call.id)
        store.voiceChanged("401", "418", CallInfo(id: call.id, conversation_id: "418", kind: .voice, video: false, state: "active", created_by: store.selfID, participants: 1).voice)
        XCTAssertEqual(store.space("401")?.section("418")?.call?.participants, 1)
        try await service.leave(call: call.id)
        store.voiceChanged("401", "418", nil)
        XCTAssertNil(store.space("401")?.section("418")?.call)
    }

    /// A community's row stands among the chats: pinned, archived and counted on the chat tab as a chat.
    func testACommunityRowIsPinnedArchivedAndCountedAsAChat() async throws {
        await make()
        var counted: [Int] = []
        store.onUnread = { counted.append($0) }
        try await store.pinSpace("402", pinned: true)
        XCTAssertEqual(store.spaces?.first?.id, "402", "a pinned community comes first at once")
        await waitUntil({ self.store.spaces?.first { $0.id == "402" }?.is_pinned == true && self.store.spaces?.first?.id == "402" }, "the list keeps it pinned")
        try await store.archiveSpace("402", archived: true)
        let archived = try XCTUnwrap(store.spaces?.first { $0.id == "402" })
        XCTAssertTrue(archived.is_archived); XCTAssertFalse(archived.is_pinned, "archiving unpins, as a chat's")
        await waitUntil({ self.store.spaces?.first { $0.id == "402" }?.is_archived == true }, "the list keeps it archived")
        let chats = UnreadCounter.count(store.conversations)
        XCTAssertEqual(UnreadCounter.communities(store.spaces), 1, "the unread community with sound")
        try await store.muteSpace("401", muted: true)
        XCTAssertEqual(UnreadCounter.communities(store.spaces), 0, "a muted one does not count")
        XCTAssertEqual(counted.last, chats, "the chat tab's badge follows")
    }

    func testACommunityOpensItsChannelAsAChatAtItsFirstUnread() async throws {
        await make()
        let club = try await store.loadSpace("401")
        XCTAssertEqual(SpaceLayout.groups(club).map { $0.category?.name }, ["Text channels", "Voice rooms"])
        let news = try XCTUnwrap(club.section("411"))
        XCTAssertFalse(SpaceRights.has(news.rights, SpaceRights.send), "announcements: a member reads them")
        let general = try XCTUnwrap(club.section("413"))
        XCTAssertTrue(general.unread); XCTAssertEqual(general.unread_mentions, 1)
        store.openSection(club, general)
        await waitUntil({ !self.store.loading && self.store.messages.count == 4 }, "the channel's history")
        let open = try XCTUnwrap(store.selected)
        XCTAssertTrue(open.isSection); XCTAssertTrue(open.isShared); XCTAssertFalse(open.isGroup)
        XCTAssertEqual(open.name, "general"); XCTAssertEqual(open.spaceTitle, "Night Raid"); XCTAssertEqual(open.space_id, "401")
        XCTAssertEqual(store.messages.map(\.id), ["951", "952", "953", "954"])
        XCTAssertEqual(store.messages.last?.sender_name, "Noah")
        XCTAssertEqual(store.openedUnreadCount, 1, "one came from someone else after my cursor")
        XCTAssertEqual(RestrictionText.composer(open), nil, "a member writes in a text channel")
        store.nearBottom(true)
        await waitUntil({ self.store.space("401")?.section("413")?.read_id == "954" }, "read on screen")
        XCTAssertFalse(try XCTUnwrap(store.space("401")?.section("413")).unread)
        await waitUntil({ self.store.spaces?.first { $0.id == "401" }?.unread == false }, "the community's dot goes with the list")
        // A voice room's chat opens as any chat: links and pictures while it goes on.
        store.back()
        store.openSection(club, try XCTUnwrap(club.section("417")))
        XCTAssertEqual(store.selected?.id, "417")
        store.back()
        // Announcements: the composer says why it is closed.
        XCTAssertEqual(RestrictionText.composer(SpaceLayout.conversation(club, news)), "Only organisers post here")
    }

    func testTheOpenChannelGetsMessagesWholeAndTheOthersAsHints() async throws {
        await make()
        let games = try await store.loadSpace("402")
        store.openSection(games, try XCTUnwrap(games.section("421")))
        await waitUntil({ !self.store.loading && self.store.selected?.id == "421" }, "opened")
        store.send("I'll bring the cards")
        await waitUntil({ self.store.messages.last?.text == "Got it 👍" }, "the member answers in the channel on screen")
        XCTAssertEqual(store.messages.last?.sender_name, "Adam")
        // Another channel: the answer comes as a hint once the screen left it.
        store.back()
        let fresh = try XCTUnwrap(store.space("402"))
        store.openSection(fresh, try XCTUnwrap(fresh.section("422")))
        await waitUntil({ !self.store.loading && self.store.selected?.id == "422" }, "opened the other")
        store.send("Мем дня")
        await waitUntil({ self.store.messages.contains { $0.text == "Мем дня" && !$0.id.isEmpty && Int($0.id) != nil } }, "sent")
        store.back()
        await waitUntil({ self.store.space("402")?.section("422")?.unread == true }, "the hint bolds the channel")
        await waitUntil({ self.store.spaces?.first { $0.id == "402" }?.unread == true }, "and the community")
    }

    func testATemplateMakesTheCommunityAndARepeatReturnsIt() async throws {
        await make()
        let key = "11111111-1111-4111-8111-111111111111"
        let made = try await store.createSpace(template: "games", title: "Клан «Север»", about: "Играем по выходным", publicName: "sever_clan", requestID: key)
        XCTAssertTrue(made.isOwner); XCTAssertTrue(made.canEdit); XCTAssertTrue(made.canManageSections)
        XCTAssertEqual(made.sections.filter { !$0.isCategory }.map(\.name), ["news", "general", "looking-for-group", "clips", "Lobby", "Squad 1", "Squad 2"])
        XCTAssertEqual(made.roles.map(\.name), ["Moderators"])
        await waitUntil({ self.store.spaces?.contains { $0.id == made.id } == true }, "listed")
        let again = try await store.createSpace(template: "games", title: "Клан «Север»", about: nil, publicName: nil, requestID: key)
        XCTAssertEqual(again.id, made.id, "the same request makes one community")
        let resolved = try await store.resolveSpace("zeyt.me/c/sever_clan")
        XCTAssertEqual(resolved.public_name, "sever_clan")
        let taken = await failure { _ = try await self.store.createSpace(template: "empty", title: "Другой", about: nil, publicName: "sever_clan") }
        XCTAssertNotNil(taken, "a taken name")
    }

    func testAPublicCommunityIsJoinedByNameAndLeft() async throws {
        await make()
        let preview = try await store.resolveSpace("@pairx_news")
        XCTAssertEqual(preview.title, "Zeyt: news and ideas"); XCTAssertFalse(preview.member)
        // Before joining, what is inside: its chats and rooms by category, and how many are in a room, not who.
        XCTAssertEqual(preview.sections.map(\.name), ["news", "general", "ideas", "General"])
        XCTAssertEqual(preview.sections.first { $0.isVoice }?.voice_people, 2)
        XCTAssertEqual(preview.sections.first?.category, "Text channels")
        XCTAssertNotNil(preview.online)
        let joined = try await store.joinSpace("pairx_news")
        XCTAssertEqual(joined.id, "403")
        await waitUntil({ self.store.spaces?.contains { $0.id == "403" } == true }, "listed")
        XCTAssertEqual(store.spaces?.first { $0.id == "403" }?.unread, false, "everything before joining is read")
        try await store.leaveSpace("403")
        await waitUntil({ self.store.spaces?.contains { $0.id == "403" } == false }, "gone from the list")
        XCTAssertNil(store.space("403"))
    }

    /// A list read before I left (or deleted) a community and answered after must not bring it back; joining again does.
    func testALateListDoesNotBringBackACommunityJustLeft() async throws {
        await make()
        _ = try await store.joinSpace("pairx_news")
        await waitUntil({ self.store.spaces?.contains { $0.id == "403" } == true }, "listed")
        let before = try XCTUnwrap(store.spaces)
        try await store.leaveSpace("403")
        store.spaces(before)
        XCTAssertEqual(store.spaces?.contains { $0.id == "403" }, false, "the late list leaves it out")
        XCTAssertNil(store.space("403"))
        _ = try await store.joinSpace("pairx_news")
        await waitUntil({ self.store.spaces?.contains { $0.id == "403" } == true }, "joined again: listed")
    }

    func testAnInviteLinkToACommunityOpensItsPage() async throws {
        await make()
        let preview = try await store.resolveInvite(DemoInvite.community)
        XCTAssertEqual(preview.kind, "community")
        let joined = try await store.joinInvite(DemoInvite.community, community: true)
        XCTAssertEqual(joined.state, "joined")
        let open = store.takeOpenSpace()
        XCTAssertEqual(open?.space, "403"); XCTAssertNil(open?.section)
        XCTAssertNil(store.takeOpenSpace(), "asked once")
        XCTAssertNil(store.selected, "no chat opens for it")
    }

    func testACommunityGoneClosesItsOpenChannel() async throws {
        await make()
        let club = try await store.loadSpace("401")
        store.openSection(club, try XCTUnwrap(club.section("414")))
        await waitUntil({ !self.store.loading }, "opened")
        store.spaces(store.spaces?.filter { $0.id != "401" })
        XCTAssertNil(store.selected)
        XCTAssertEqual(store.error, "You’re no longer a member of the community «Night Raid».")
        XCTAssertNil(store.space("401"))
    }

    /// Its row on the community's page kept the message before mine.
    func testWhatIsWrittenShowsOnTheChannelsRowAndALateAnswerDoesNotTakeItBack() async throws {
        await make()
        let before = try await store.loadSpace("402")
        store.openSection(before, try XCTUnwrap(before.section("421")))
        await waitUntil({ !self.store.loading && self.store.selected?.id == "421" }, "opened")
        store.send("Bring the cards")
        let row = { self.store.space("402")?.section("421") }
        await waitUntil({ row()?.last_text == "Bring the cards" }, "the row says it")
        XCTAssertEqual(row()?.last_sender_id, store.selfID); XCTAssertEqual(row()?.unread, false, "mine is no news")
        XCTAssertEqual(store.spaces?.first { $0.id == "402" }?.last_text, "Bring the cards", "nor does the community's row wait for the list")
        store.keepSpace(before, asked: 0)
        XCTAssertEqual(row()?.last_text, "Bring the cards", "read before it, answered after it")
        // A hint does not say whose message it is: mine is taken off the count again.
        XCTAssertTrue(store.spaceChanged(ChatChange(event: "space", conversation_id: "422", message_id: "9000000000000000001", space_id: "402")))
        XCTAssertEqual(store.space("402")?.section("422")?.unread_count, 1)
        XCTAssertTrue(store.awaitsReading("402", shown: true), "the page on screen reads it again"); XCTAssertFalse(store.awaitsReading("402", shown: false))
        store.sectionSent([Message(id: "9000000000000000001", conversation_id: "422", sender_id: store.selfID, text: "Meme", created_at: 9_000_000_000)])
        XCTAssertEqual(store.space("402")?.section("422")?.unread_count, 0); XCTAssertEqual(store.space("402")?.section("422")?.last_text, "Meme")
    }

    func testAChannelReadOnAnotherDeviceIsReadHere() async throws {
        await make()
        let club = try await store.loadSpace("401")
        XCTAssertEqual(club.section("413")?.unread, true)
        var read: Set<String> = []
        store.onRead = { read.formUnion($0) }
        XCTAssertFalse(store.spaceChanged(ChatChange(event: "read", conversation_id: "413", reader_id: store.selfID, read_id: "954")))
        let general = try XCTUnwrap(store.space("401")?.section("413"))
        XCTAssertFalse(general.unread); XCTAssertEqual(general.unread_mentions, 0)
        XCTAssertTrue(read.contains("413"), "its notifications go")
        // Mine is the last one, past my cursor: nothing is new where the server counts; a server that does not has only the cursor.
        var mine = general; mine.last_id = "999"
        XCTAssertFalse(mine.unread)
        mine.uncounted = true
        XCTAssertTrue(mine.unread)
    }

    func testAChannelTakenAwayClosesWithItsThread() async throws {
        await make()
        var club = try await store.loadSpace("401")
        store.openSection(club, try XCTUnwrap(club.section("413")))
        await waitUntil({ !self.store.loading && self.store.messages.contains { $0.id == "951" } }, "the chat")
        _ = try await store.createThread(root: "951", title: "Tonight")
        XCTAssertNotNil(store.openThread)
        club.sections.removeAll { $0.id == "413" }
        store.keepSpace(club)
        XCTAssertNil(store.openThread); XCTAssertNil(store.selected, "not only the thread")
        XCTAssertEqual(store.takeSectionGone("401"), Strings.Store.chatGone("general"))
        XCTAssertNil(store.takeSectionGone("401"), "said once")
    }

    func testMentionsInAChannelSuggestTheCommunitysMembers() async throws {
        await make()
        let club = try await store.loadSpace("401")
        store.openSection(club, try XCTUnwrap(club.section("413")))
        await waitUntil({ !self.store.loading }, "opened")
        store.findMentions("Et")
        await waitUntil({ !self.store.mentionResults.isEmpty }, "suggestions")
        XCTAssertEqual(store.mentionResults.map(\.name), ["Ghost"], "found by his name, named by his nickname there")
    }

    func testARoleIsOfferedForAtAndGoesAsARole() async throws {
        await make()
        let club = try await store.loadSpace("401")
        store.openSection(club, try XCTUnwrap(club.section("413")))
        await waitUntil({ !self.store.loading }, "opened")
        store.findMentions("Cap")
        await waitUntil({ self.store.mentionResults.contains { $0.id == Mention.role("4012") } }, "the role among the suggestions")
        XCTAssertEqual(store.mentionResults.first?.name, "Captains", "a role before the people")
        store.send("@Captains, on deck", mentions: ["@Captains": Mention.role("4012")])
        await waitUntil({ self.store.messages.contains { $0.text == "@Captains, on deck" } }, "sent")
        let sent = try XCTUnwrap(store.messages.last { $0.text == "@Captains, on deck" })
        XCTAssertEqual(sent.role_mentions, [RoleMention(role_id: "4012", offset: 0, length: 9)])
        XCTAssertNil(sent.mentions?.first { $0.user_id.hasPrefix(Mention.rolePrefix) }, "a role is no member")
    }

    func testAThreadOpensOverItsChatAndKeepsItsMessagesApart() async throws {
        await make()
        let club = try await store.loadSpace("401")
        store.openSection(club, try XCTUnwrap(club.section("413")))
        await waitUntil({ !self.store.loading && self.store.messages.contains { $0.id == "951" } }, "the chat")
        XCTAssertTrue(store.canStartThread())
        store.drafts["413"] = "черновик чата"
        let thread = try await store.createThread(root: "951", title: "Лобби сегодня")
        XCTAssertEqual(store.openThread?.root_id, "951", "it opens at once")
        await waitUntil({ !self.store.loading && self.store.messages.map(\.id) == ["951"] }, "the thread starts with its root")
        XCTAssertEqual(store.drafts["413"], "", "the chat's draft waits outside")

        store.send("Я буду в девять")
        await waitUntil({ self.store.messages.contains { $0.text == "Я буду в девять" } }, "sent into the thread")
        let answer = try XCTUnwrap(store.messages.last)
        XCTAssertEqual(answer.thread_id, "951")

        // Back in the chat: its own history, its draft, and the root counts the thread.
        XCTAssertTrue(store.back())
        XCTAssertNil(store.openThread)
        XCTAssertEqual(store.selected?.id, "413", "back to the chat, not out of it")
        XCTAssertEqual(store.drafts["413"], "черновик чата")
        await waitUntil({ !self.store.loading && self.store.messages.contains { $0.id == "951" } }, "the chat again")
        XCTAssertFalse(store.messages.contains { $0.thread_id != nil }, "no thread's message in the chat")
        XCTAssertEqual(store.messages.first { $0.id == "951" }?.thread?.message_count, 1)

        // A thread's message arriving while the chat is open counts on its root, not in the chat.
        var other = answer; other.id = "999999"; other.sender_id = "104"; other.client_message_id = nil; other.text = "И я"
        XCTAssertTrue(store.received(other))
        XCTAssertFalse(store.messages.contains { $0.id == "999999" })
        XCTAssertEqual(store.messages.first { $0.id == "951" }?.thread?.unread_count, 1)
        let listed = try await store.threads()
        XCTAssertEqual(listed.threads.map(\.title), ["Лобби сегодня"])
        XCTAssertEqual(listed.roots.map(\.id), ["951"])
        _ = thread
    }

    func testAPostOfAnnouncementsHasItsViewsAndComments() async throws {
        await make()
        let club = try await store.loadSpace("401")
        store.openSection(club, try XCTUnwrap(club.section("411")))
        await waitUntil({ !self.store.loading && !self.store.messages.isEmpty }, "the announcements")
        XCTAssertTrue(store.commentsOpen)
        let post = try XCTUnwrap(store.messages.last { $0.service == nil })
        XCTAssertNotNil(post.views, "a post has its views")
        store.openComments(post)
        XCTAssertEqual(store.openThread?.isComments, true)
        await waitUntil({ !self.store.loading && self.store.messages.map(\.id) == [post.id] }, "comments open with the post")
        store.send("Я в деле")
        await waitUntil({ self.store.messages.contains { $0.text == "Я в деле" } }, "commented")
        // A reader of announcements has no right to attach there, which the server holds in the comments too: no stickers.
        XCTAssertFalse(store.canSendSticker)
        XCTAssertFalse(store.albumsSupported, "one photo at a time in comments")
        XCTAssertTrue(store.back())
        await waitUntil({ !self.store.loading && self.store.messages.contains { $0.id == post.id } }, "the announcements again")
        XCTAssertEqual(store.messages.first { $0.id == post.id }?.thread?.message_count, 1)
        XCTAssertFalse(store.messages.contains { $0.text == "Я в деле" }, "a comment stays under its post")
    }

    func testACommunityKeepsOrderInTheDemo() async throws {
        await make()
        // «Friday Game Night» is mine: I change its order and am not asked to accept its rules.
        _ = try await store.loadSpace("402")
        try await store.setSpaceAutomod("402", SpaceAutomod(words: ["спойлер"], links: true, max_mentions: 3))
        XCTAssertEqual(store.space("402")?.automod, SpaceAutomod(words: ["спойлер"], links: true, max_mentions: 3))
        let log = try await store.spaceAudit("402")
        XCTAssertEqual(log.first?.action, "automod")
        XCTAssertNil(log.first?.actor_id, "automoderation acts by itself")
        try await store.setSpaceRules("402", "1. Без спойлеров")
        let mine = try XCTUnwrap(store.space("402"))
        XCTAssertEqual(mine.rules, "1. Без спойлеров")
        XCTAssertFalse(mine.mustAcceptRules, "the owner is not asked")
        // In someone else's community I take no part in its order.
        _ = try await store.loadSpace("401")
        do { try await store.setSpaceAutomod("401", SpaceAutomod(links: true)); XCTFail("a member changed automoderation") }
        catch { XCTAssertEqual((error as? ChatError)?.code, 403) }
    }

    func testTheSearchOfAllChatsFindsAChannelsMessage() async throws {
        await make()
        store.setListQuery("After eight")
        await waitUntil({ self.store.listHits.contains { $0.space_id != nil } }, "the channel's message")
        let hit = try XCTUnwrap(store.listHits.first { $0.space_id != nil })
        XCTAssertEqual(hit.space_id, "401"); XCTAssertEqual(hit.conversation_id, "413"); XCTAssertEqual(hit.section_name, "general")
        // What a community says of itself, and what an older server does not say.
        let space = try JSONDecoder().decode(Space.self, from: Data(#"{"id":"1","title":"t","member_count":900,"default_notify":"all","pending_requests":2}"#.utf8))
        XCTAssertEqual(space.pending_requests, 2); XCTAssertEqual(space.notifyLevel, "all")
        let older = try JSONDecoder().decode(Space.self, from: Data(#"{"id":"1","title":"t","member_count":900}"#.utf8))
        XCTAssertNil(older.pending_requests); XCTAssertEqual(older.notifyLevel, "mentions")
    }

    func testRolesOfferedForAtFollowWhoMayMentionThem() {
        let roles = [SpaceRole(id: "1", name: "Ведущие эфиров", color: nil, position: 2, permissions: 0, mentionable: true),
                     SpaceRole(id: "2", name: "Админы", color: nil, position: 3, permissions: 0, mentionable: false)]
        XCTAssertEqual(MentionRole.offered(roles, query: "эф", all: false).map(\.name), ["Ведущие эфиров"], "any word of the name")
        XCTAssertEqual(MentionRole.offered(roles, query: "", all: false).map(\.name), ["Ведущие эфиров"], "a role not to mention stays out")
        XCTAssertEqual(MentionRole.offered(roles, query: "", all: true).map(\.name), ["Админы", "Ведущие эфиров"], "highest first")
        XCTAssertEqual(Mention(user_id: Mention.role("2"), offset: 1, length: 6).wire["role_id"] as? String, "2")
        XCTAssertEqual(Mention(user_id: "7", offset: 1, length: 6).wire["user_id"] as? String, "7")
    }

    func testPublicNamesAreReadFromWhatPeopleType() {
        XCTAssertEqual(SpaceName.parse("https://zeyt.me/c/cyberclub/"), "cyberclub")
        XCTAssertEqual(SpaceName.parse("https://zeyt.me/c/cyberclub"), "cyberclub")
        XCTAssertEqual(SpaceName.parse("zeyt.org/c/Cyberclub/"), "cyberclub")
        XCTAssertEqual(SpaceName.url("cyberclub"), "https://zeyt.me/c/cyberclub")
        XCTAssertEqual(SpaceName.parse("@CyberClub"), "cyberclub")
        XCTAssertNil(SpaceName.parse("abc"))
        XCTAssertNil(SpaceName.parse("zeyt.me/join/abc"))
        XCTAssertNotNil(SpaceName.parse("pairx_news"))
    }

    func testOnlyAddressesOfACommunityAreItsLinks() {
        XCTAssertEqual(SpaceName.link("https://zeyt.me/c/CyberClub"), "cyberclub")
        XCTAssertEqual(SpaceName.link("https://www.zeyt.org/c/cyberclub/?from=tg"), "cyberclub")
        XCTAssertEqual(SpaceName.link("https://zeyt.me/c/cyberclub"), "cyberclub", "links sent before the rename still open")
        XCTAssertNil(SpaceName.link("cyberclub"), "a bare name is something typed, not a link")
        XCTAssertNil(SpaceName.link("zeyt.me/c/cyberclub"), "an address without its scheme is typed text too")
        XCTAssertNil(SpaceName.link("https://zeyt.me/join/abcdefghijklmnopqrstu"))
        XCTAssertNil(SpaceName.link("https://zeyt.me/c/abc"))
        XCTAssertNil(SpaceName.link("https://zeyt.me/c/cyberclub/members"))
        XCTAssertNil(SpaceName.link("https://zeyt.me.evil.com/c/cyberclub"))
        XCTAssertNil(SpaceName.link("pairx://c/cyberclub"))
    }

    /// The server names a post's comments «Комментарии» in every language: they open as comments in English too, and a
    /// thread of a text chat with a week to go quiet is still a thread.
    func testCommentsAreKnownByTheServersTitleInAnyLanguage() {
        let comments = ThreadInfo(conversation_id: "1", root_id: "2", title: "Комментарии", created_by: "3", archive_after: 604800)
        XCTAssertTrue(comments.isComments)
        XCTAssertEqual(ThreadInfo.serverComments, "Комментарии")
        XCTAssertFalse(ThreadInfo(conversation_id: "1", root_id: "2", title: "Рейд в субботу", created_by: "3", archive_after: 604800).isComments)
        XCTAssertFalse(ThreadInfo(conversation_id: "1", root_id: "2", title: "Комментарии", created_by: "3", archive_after: 86400).isComments)
    }

    /// Whatever goes from a thread goes into it (a sticker from the comments went to the chat itself):
    /// a sticker and a voice message, the words typed and not sent come back, and nothing is scheduled there.
    func testEverythingSentFromAThreadStaysInIt() async throws {
        await make()
        let club = try await store.loadSpace("401")
        store.openSection(club, try XCTUnwrap(club.section("413")))
        await waitUntil({ !self.store.loading && self.store.messages.contains { $0.id == "951" } }, "the chat")
        _ = try await store.createThread(root: "951", title: "Лобби сегодня")
        await waitUntil({ !self.store.loading && self.store.messages.map(\.id) == ["951"] }, "the thread")
        XCTAssertTrue(store.canSendSticker, "a member who may attach sends stickers in a thread")
        XCTAssertFalse(store.albumsSupported, "the server takes no album in a thread")
        let sticker = try await store.stickerLibrary.set(named: "study_mood").refs[1]
        store.sendSticker(sticker)
        await waitUntil({ self.store.messages.contains { $0.sticker?.name == sticker.name && $0.thread_id == "951" } }, "a sticker in the thread")
        let voice = store.sendVoice(Data(repeating: 1, count: 2048), duration: 2)
        XCTAssertNotNil(voice)
        await waitUntil({ self.store.messages.contains { $0.media?.kind == .voice && $0.thread_id == "951" } }, "a voice message in the thread")
        store.schedule("Потом", at: Date().addingTimeInterval(3600))
        // Words typed in the thread wait for it when it is closed by mistake.
        store.draft("Почти дописал")
        XCTAssertTrue(store.back())
        await waitUntil({ !self.store.loading && self.store.messages.contains { $0.id == "951" } }, "the chat again")
        XCTAssertFalse(store.messages.contains { $0.sticker?.name == sticker.name }, "the sticker is not the chat's")
        XCTAssertEqual(store.drafts["413"] ?? "", "", "the thread's words are not the chat's")
        let root = try XCTUnwrap(store.messages.first { $0.id == "951" })
        store.openThread(try XCTUnwrap(root.thread))
        XCTAssertEqual(store.drafts["413"], "Почти дописал")
        if store.scheduledSupported {
            store.loadScheduled("413")
            await waitUntil({ self.store.scheduled.of("413") != nil }, "the chat's scheduled messages")
            XCTAssertEqual(store.scheduled.of("413")?.count ?? 0, 0, "nothing was scheduled from the thread")
        }
    }

    /// The post under discussion deleted while its comments are open: they close with it, back to the chat.
    func testCommentsCloseWhenTheirPostIsDeleted() async throws {
        await make()
        let club = try await store.loadSpace("401")
        store.openSection(club, try XCTUnwrap(club.section("411")))
        await waitUntil({ !self.store.loading && !self.store.messages.isEmpty }, "the announcements")
        let post = try XCTUnwrap(store.messages.last { $0.service == nil })
        store.openComments(post)
        await waitUntil({ !self.store.loading && self.store.messages.map(\.id) == [post.id] }, "comments")
        store.messageChanged(id: post.id, replacement: nil)
        XCTAssertNil(store.openThread)
        XCTAssertEqual(store.selected?.id, "411", "back in the announcements")
    }
}
