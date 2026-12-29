import XCTest
@testable import PairxChatCore

/// Group chats in the client core.
@MainActor final class GroupsTests: XCTestCase {
    var store: ChatStore!

    func make() async {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false, group: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
    }
    override func tearDown() { store?.teardown(); store = nil }
    func waitUntil(_ condition: @escaping () -> Bool, _ what: String) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func testAPinnedMessageIsSetByThoseWhoMayAndAnnouncedInAGroup() async {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 6 }, "connected")
        let group = store.conversations.first { $0.id == "206" }!
        store.open(id: group.id)
        await waitUntil({ self.store.messages.contains { $0.service == nil } }, "group history")
        let message = store.messages.last { $0.service == nil }!
        XCTAssertTrue(GroupRights.canPin(store.selected!), "the demo group lets members pin")
        store.pin(message.id)
        await waitUntil({ self.store.selected?.pinned?.id == message.id && self.store.isPinned(message.id) }, "pinned")
        XCTAssertEqual(store.selected?.pinned?.text, messageText(message))
        await waitUntil({ self.store.messages.last?.service?.type == "pin" }, "the service message")
        XCTAssertEqual(store.messages.last?.service?.message_id, message.id)
        store.unpin(message.id)
        await waitUntil({ self.store.selected?.pinned == nil && !self.store.isPinned(message.id) }, "unpinned")
        var restricted = group; restricted.rights = GroupRights.send
        XCTAssertFalse(GroupRights.canPin(restricted))
        var dialog = Conversation(id: "1", peer_id: "2", name: "Аня"); XCTAssertTrue(GroupRights.canPin(dialog), "either person in a dialog")
        dialog.blocked = true; XCTAssertFalse(GroupRights.canPin(dialog))
    }

    func testATypistNamedByNoMessageIsAskedOfTheGroupOnce() async {
        let server = DemoChatServer(empty: false, group: true)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
        await waitUntil({ self.store.connected && self.store.conversations.contains { $0.id == "206" } }, "connected")
        let group = store.conversations.first { $0.id == "206" }!
        let last = group.last_sender_id ?? ""
        let typist: String = ["102", "104", "106"].first { $0 != last }!
        XCTAssertNil(store.typistNames[typist])
        server.push(["type": "typing", "conversation_id": "206", "user_id": typist, "typing": true])
        await waitUntil({ self.store.typistNames[typist] != nil }, "the typist's name")
        let member = try? await store.groupMember("206", user: typist)
        XCTAssertEqual(store.typistNames[typist], member?.name)
        XCTAssertEqual(store.typists(in: "206"), [typist])
    }

    func testRestrictionsReadAsInTelegram() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 16, hour: 12))!
        func at(_ day: Int, _ hour: Int, year: Int = 2026) -> Double { calendar.date(from: DateComponents(year: year, month: 10, day: day, hour: hour))!.timeIntervalSince1970 }
        var group = Conversation(id: "1", peer_id: "", name: "Г"); group.kind = "group"; group.rights = GroupRights.media
        XCTAssertEqual(RestrictionText.composer(group, now: now, calendar: calendar), "Only admins can write")
        group.restricted = true
        XCTAssertEqual(RestrictionText.composer(group, now: now, calendar: calendar), "Admins have banned you from writing in this group")
        group.restricted_until = at(16, 18)
        XCTAssertEqual(RestrictionText.composer(group, now: now, calendar: calendar), "Admins have banned you from writing until 18:00")
        group.restricted_until = at(17, 9)
        XCTAssertEqual(RestrictionText.composer(group, now: now, calendar: calendar), "Admins have banned you from writing until tomorrow, 09:00")
        group.restricted_until = at(21, 18)
        XCTAssertEqual(RestrictionText.composer(group, now: now, calendar: calendar), "Admins have banned you from writing until 21 октября, 18:00")
        group.restricted_until = at(21, 18, year: 2027)
        XCTAssertEqual(RestrictionText.composer(group, now: now, calendar: calendar), "Admins have banned you from writing until 21 октября 2027, 18:00")
        group.rights = GroupRights.send
        XCTAssertNil(RestrictionText.composer(group, now: now, calendar: calendar), "a restriction that leaves writing")
        XCTAssertEqual(RestrictionText.summary(keeps: GroupRights.invite, allowed: 7, until: at(16, 18), now: now, calendar: calendar), "No messages, no media · until 18:00")
        XCTAssertEqual(RestrictionText.summary(keeps: 0, allowed: GroupRights.send, until: nil, now: now, calendar: calendar), "No messages · forever",
                       "only what the group allows is named")
    }

    func testAMemberIsRestrictedAndListedForModerators() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 6 }, "connected")
        let until = Date().addingTimeInterval(3600)
        try await store.restrictMember("206", user: "104", keep: GroupRights.invite, until: until)
        let listed = try await store.restrictedMembers("206")
        XCTAssertEqual(listed.map(\.id), ["104"]); XCTAssertEqual(listed.first?.rights, GroupRights.invite)
        XCTAssertEqual(listed.first?.until, Double(Int64(until.timeIntervalSince1970)))
        let member = try await store.groupMember("206", user: "104")
        XCTAssertEqual(member?.restricted_rights, GroupRights.send | GroupRights.media)
        XCTAssertTrue(member?.isRestricted == true)
        try await store.restrictMember("206", user: "104", keep: 7, until: nil)
        let none = try await store.restrictedMembers("206")
        XCTAssertEqual(none, [], "keeping everything lifts it")
        do { try await store.restrictMember("206", user: "103", keep: 0, until: nil); XCTFail("the owner is not restricted") } catch {}
    }

    func testAModeratorErasesEverythingAMemberWroteAndRestrictsThem() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 6 }, "connected")
        store.open(id: "206")
        await waitUntil({ self.store.messages.contains { $0.sender_id == "102" } }, "the group's history")
        let message = store.messages.last { $0.sender_id == "102" }!
        let deleted = try await store.moderate("206", user: "102", message: message.id, deleteAll: true, action: .restrict(keep: GroupRights.media), until: nil, report: true)
        XCTAssertGreaterThan(deleted, 0)
        XCTAssertFalse(store.messages.contains { $0.sender_id == "102" && $0.service == nil }, "gone from the screen at once")
        let restricted = try await store.restrictedMembers("206")
        XCTAssertEqual(restricted.map(\.id), ["102"])
        store.purged(conversation: "206", user: "104", upTo: "0")
        XCTAssertTrue(store.messages.contains { $0.sender_id == "104" }, "a purge up to an earlier message leaves later ones")
    }

    func testTheListIsReadWhenMyRestrictionEnds() async {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 6 }, "connected")
        var group = store.conversations.first { $0.id == "206" }!
        group.restricted = true; group.restricted_until = Date().timeIntervalSince1970 + 0.2
        let before = store.revision
        store.conversations(store.conversations.map { $0.id == "206" ? group : $0 })
        XCTAssertNotNil(store.restrictionEnd)
        await waitUntil({ self.store.revision > before }, "the list read when the term ends")
    }

    func testSeveralPinsSilentlyOrForMeAlone() async {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 6 }, "connected")
        store.open(id: "206")
        await waitUntil({ self.store.messages.filter { $0.service == nil }.count >= 3 }, "group history")
        let texts = store.messages.filter { $0.service == nil }.suffix(3).map(\.id)
        store.pin(texts[0]); await waitUntil({ self.store.pins.count == 1 }, "one")
        store.pin(texts[1], silent: true); await waitUntil({ self.store.pins.count == 2 }, "two")
        XCTAssertEqual(store.pins.map(\.id), [texts[1], texts[0]], "newest first")
        XCTAssertEqual(store.selected?.pinned_count, 2)
        await waitUntil({ self.store.messages.last?.service?.silent == true }, "a silent pin's service message")
        store.unpin(nil); await waitUntil({ self.store.pins.isEmpty && self.store.selected?.pinned == nil }, "all unpinned")
        // A personal dialog: a pin for me alone.
        store.open(id: "201")
        await waitUntil({ self.store.selected?.id == "201" && !self.store.messages.isEmpty }, "dialog")
        let mine = store.messages.last { $0.service == nil }!.id
        store.pin(mine, onlyMe: true)
        await waitUntil({ self.store.pinsOnlyMe.contains(mine) }, "for me alone")
        store.open(id: "206"); store.open(id: "201")
        await waitUntil({ self.store.pins.map(\.id) == [mine] && self.store.pinsOnlyMe == [mine] }, "read back from the server")
    }

    func testPinningReadsWithWhatWasPinned() {
        let pin = ServiceAction(type: "pin", message_id: "5")
        XCTAssertEqual(ServiceText.describe(pin, actor: "Иван", actorID: "1", selfID: "9", quote: "Встреча в 10"), "Иван pinned «Встреча в 10»")
        XCTAssertEqual(ServiceText.describe(pin, actor: "Иван", actorID: "9", selfID: "9"), "You pinned a message", "the message is not on screen")
        XCTAssertEqual(ServiceText.describe(pin, actor: "Иван", actorID: "1", quote: String(repeating: "а", count: 40)), "Иван pinned «\(String(repeating: "а", count: 30))…»")
        let row = try! JSONDecoder().decode(Conversation.self, from: Data(#"{"id":"1","peer_id":"","name":"Г","last_text":"","unread":0,"blocked":false,"is_saved":false,"pinned":{"id":"5","text":"Встреча"}}"#.utf8))
        XCTAssertEqual(row.pinned, PinnedMessage(id: "5", text: "Встреча"))
    }

    func testServiceMessagesReadAsInTelegram() {
        let names = ["2": "Пётр", "3": "Анна"]
        func say(_ action: ServiceAction, by actor: String = "1") -> String { ServiceText.describe(action, actor: "Иван", actorID: actor, selfID: "9", names: names) }
        XCTAssertEqual(say(ServiceAction(type: "create", title: "Курс")), "Иван created the group «Курс»")
        XCTAssertEqual(say(ServiceAction(type: "create", title: "Курс"), by: "9"), "You created the group «Курс»")
        XCTAssertEqual(say(ServiceAction(type: "add", users: ["2", "3"])), "Иван added Пётр, Анна")
        XCTAssertEqual(say(ServiceAction(type: "add", users: ["2", "7", "8"])), "Иван added 3 members", "unknown names are counted")
        XCTAssertEqual(say(ServiceAction(type: "add", users: ["9"])), "Иван added you")
        XCTAssertEqual(say(ServiceAction(type: "remove", user: "3")), "Иван removed Анна")
        XCTAssertEqual(say(ServiceAction(type: "leave")), "Иван left the group")
        XCTAssertEqual(say(ServiceAction(type: "title", title: "Курс 2")), "Иван changed the group name to «Курс 2»")
        XCTAssertEqual(say(ServiceAction(type: "role", user: "9", role: "owner")), "You are now the group owner")
        XCTAssertEqual(say(ServiceAction(type: "role", user: "2", role: "admin")), "Иван made Пётр an admin")
        XCTAssertEqual(ServiceText.describe(ServiceAction(type: "remove", user: "7", names: ["7": "Олег"]), actor: "Иван", actorID: "1", selfID: "9"),
                       "Иван removed Олег", "the server names the people the action is about")
        XCTAssertEqual(ServiceText.plural(21, "участник", "участника", "участников"), "участник")
        XCTAssertEqual(ServiceText.plural(12, "участник", "участника", "участников"), "участников")
    }

    func testAGroupDecodesWithItsRightsAndServiceMessages() throws {
        let json = #"{"id":"5","peer_id":"","name":"Курс","last_text":"","unread":1,"blocked":false,"is_saved":false,"kind":"group","member_count":12,"role":"admin","rights":103,"unread_mentions":2,"last_service":{"type":"add","users":["7"]},"pts":"41"}"#
        let group = try JSONDecoder().decode(Conversation.self, from: Data(json.utf8))
        XCTAssertTrue(group.isGroup); XCTAssertEqual(group.member_count, 12); XCTAssertEqual(group.unread_mentions, 2)
        XCTAssertTrue(GroupRights.has(group.rights, GroupRights.ban)); XCTAssertFalse(GroupRights.has(group.rights, GroupRights.addAdmins))
        XCTAssertEqual(group.last_service, ServiceAction(type: "add", users: ["7"])); XCTAssertEqual(group.pts, "41")
        let message = try JSONDecoder().decode(Message.self, from: Data(#"{"id":"9","conversation_id":"5","sender_id":"7","text":"","created_at":1,"service":{"type":"leave"},"sender_name":"Анна"}"#.utf8))
        XCTAssertEqual(messageText(message), "Анна left the group")
        XCTAssertFalse(try JSONDecoder().decode(Conversation.self, from: Data(#"{"id":"1","peer_id":"2","name":"А","last_text":"","unread":0,"blocked":false,"is_saved":false}"#.utf8)).isGroup)
    }

    func testAGroupIsCreatedOpenedAndManaged() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 6 }, "connected")
        XCTAssertTrue(store.groupsSupported)
        let study = try XCTUnwrap(store.conversations.first { $0.isGroup })
        XCTAssertEqual(study.member_count, 5)
        let members = try await store.groupMembers(study.id)
        XCTAssertEqual(members.members.first?.role, "owner")
        let refused = try await store.createGroup(title: "Лаба", members: ["102", "104"])
        XCTAssertEqual(refused, [])
        await waitUntil({ self.store.selected?.name == "Лаба" && !self.store.messages.isEmpty }, "opened")
        let created = try XCTUnwrap(store.selected)
        XCTAssertTrue(created.isGroup); XCTAssertEqual(store.messages.first?.service?.type, "create")
        _ = try await store.addMembers(created.id, ["106"])
        let after = try await store.groupMembers(created.id)
        XCTAssertEqual(after.count, 4)
        try await store.editGroup(created.id, title: "Лаба №3")
        // The group page shows the shared media through the conversation's media list; leaving closes both.
        store.info()
        try await store.leaveGroup(created.id)
        XCTAssertNil(store.selected)
        XCTAssertFalse(store.infoOpen)
    }

    func testTheGroupPhotoMentionsReadersAndOneMember() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 6 }, "connected")
        XCTAssertEqual(store.conversations.first { $0.id == "206" }?.unread_mentions, 1)
        store.open(id: "206")
        await waitUntil({ self.store.mentionQueue == ["864"] && self.store.groupOnline["206"] == 2 }, "the «@» queue and who is online")
        store.nextMention()
        XCTAssertEqual(store.mentionQueue, [])
        let member = try await store.groupMember("206", user: "102"), readers = try await store.readers("863")
        XCTAssertEqual(member?.name, "Adam")
        XCTAssertEqual(readers.count, 3, "my message of three hours ago")
        try await store.setGroupPhoto("206", jpeg: Data([0xff, 0xd8, 0xff]))
        await waitUntil({ self.store.conversations.first { $0.id == "206" }?.photo != nil }, "the photo is listed")
        XCTAssertEqual(store.conversations.first { $0.id == "206" }?.last_service?.type, "photo")
        try await store.removeGroupPhoto("206")
        await waitUntil({ self.store.conversations.first { $0.id == "206" }?.photo == nil }, "the photo is gone")
        XCTAssertEqual(store.conversations.first { $0.id == "206" }?.last_service?.removed, true)
        XCTAssertEqual(ServiceText.describe(ServiceAction(type: "photo", removed: true), actor: "Иван", actorID: "1"), "Иван removed the group photo")
    }

    func testMentionsAreFoundWhereTheirNamesStand() {
        let found = MentionScan.find(in: "Привет, @elliot и Saul Goodman! @elliotx нет", tokens: ["@elliot": "102", "Saul Goodman": "104", "@el": "9"])
        XCTAssertEqual(found, [Mention(user_id: "102", offset: 8, length: 7), Mention(user_id: "104", offset: 18, length: 12)],
                       "only whole words: «@elliotx» is someone else, «@el» is inside «@elliot»")
        XCTAssertEqual(MentionScan.find(in: "😀 @elliot", tokens: ["@elliot": "102"]).first?.offset, 3, "offsets count UTF-16 units")
    }

    func testAMessageNamesTheMembersPickedInTheComposer() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 6 }, "connected")
        store.open(id: "206")
        await waitUntil({ self.store.selected?.id == "206" && !self.store.loading }, "opened")
        store.findMentions("ada")
        await waitUntil({ self.store.mentionResults.map(\.id) == ["102"] }, "suggested")
        store.send("  @adam, глянь", mentions: ["@adam": "102"])
        await waitUntil({ self.store.messages.contains { $0.text == "@adam, глянь" } }, "sent")
        XCTAssertEqual(store.messages.last { $0.text == "@adam, глянь" }?.mentions, [Mention(user_id: "102", offset: 0, length: 5)],
                       "offsets are taken after the text is trimmed")
        store.findMentions(nil)
        XCTAssertEqual(store.mentionResults, [])
    }
}
