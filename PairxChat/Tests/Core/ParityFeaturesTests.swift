import XCTest
@testable import PairxChatCore

/// What iOS took over from Android: cloud drafts, «Прослушано», «@все», «Ссылки», scheduled and silent
/// messages, auto-delete, slow mode, «Кто может мне звонить», a lesson shared to a chat and the passcode.
@MainActor final class ParityFeaturesTests: XCTestCase {
    var store: ChatStore!
    var server: DemoChatServer!

    func make() async {
        server = DemoChatServer(empty: false, group: true)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
        await waitUntil({ self.store.connected && !self.store.conversations.isEmpty }, "connected")
    }
    override func tearDown() { store?.teardown(); store = nil; server = nil }
    func waitUntil(_ condition: @escaping () -> Bool, _ what: String, seconds: TimeInterval = 3) async {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }
    private func open(_ id: String) async {
        store.open(id: id)
        await waitUntil({ self.store.selected?.id == id && !self.store.loading }, "opened \(id)")
    }

    // MARK: Drafts

    func testADraftGoesUpWhenTheChatIsLeftAndANewerOneComesDown() async {
        await make()
        await open("201")
        store.draft("Начало мысли")
        XCTAssertTrue(store.draftsDirty.contains("201"))
        store.back()
        await waitUntil({ !self.store.draftsDirty.contains("201") }, "sent on leaving")
        // Another device wrote later: the list brings it into the chat that is not open.
        var other = store.conversations.first { $0.id == "201" }!
        other.draft = "С другого телефона"; other.draft_at = Date().timeIntervalSince1970 + 60
        store.conversations(store.conversations.map { $0.id == "201" ? other : $0 })
        XCTAssertEqual(store.drafts["201"], "С другого телефона")
    }

    func testMyOwnWordsInTheOpenChatWinOverAnotherDevice() async {
        await make()
        await open("201")
        store.draftsAt["201"] = 0
        store.drafts["201"] = "Моё"
        var other = store.conversations.first { $0.id == "201" }!
        other.draft = "Чужое"; other.draft_at = Date().timeIntervalSince1970 + 60
        store.conversations(store.conversations.map { $0.id == "201" ? other : $0 })
        XCTAssertEqual(store.drafts["201"], "Моё")
    }

    func testSharedWordsGoAfterTheDraft() async {
        await make()
        store.drafts["201"] = "Привет  "
        store.shareText("Матанализ", to: "201")
        XCTAssertEqual(store.drafts["201"], "Привет\nМатанализ")
    }

    // MARK: Listened

    func testPlayingSomeoneElsesVoiceMarksItListened() async {
        await make()
        await open("201")
        var voice = Message(id: "9001", conversation_id: "201", sender_id: "102", text: "", created_at: 1, media: MediaAttachment(id: "v", kind: .voice, name: "v.m4a", size: 1))
        voice.listened = false
        store.messages { $0 + [voice] }
        store.markListened("9001")
        XCTAssertEqual(store.messages.first { $0.id == "9001" }?.listened, true)
    }

    // MARK: Mentions, links

    func testEveryoneIsOfferedWhileTheWordCanStillBecomeIt() {
        XCTAssertTrue(MentionAll.offered(""))
        XCTAssertTrue(MentionAll.offered("вс"))
        XCTAssertTrue(MentionAll.offered("AL"))
        XCTAssertFalse(MentionAll.offered("ваня"))
        XCTAssertFalse(MentionAll.offered("всеми"))
    }

    func testASharedLinkIsTheCardOrTheFirstAddress() {
        let plain = Message(id: "1", conversation_id: "2", sender_id: "3", text: "смотри www.pairx.org/app, там всё.", created_at: 0)
        XCTAssertEqual(SharedLink.of(plain), SharedLink(url: "https://www.pairx.org/app", title: "pairx.org", site: "pairx.org"))
        var card = plain
        card.link_preview = LinkPreview(id: "x", url: "https://example.org", site_name: "Университет", title: "Университет")
        XCTAssertEqual(SharedLink.of(card)?.title, "Университет")
        XCTAssertEqual(SharedLink.of(card)?.shown, "example.org")
        XCTAssertNil(SharedLink.of(Message(id: "1", conversation_id: "2", sender_id: "3", text: "нет ссылок, user@mail.ru", created_at: 0)))
    }

    // MARK: Scheduled

    func testAScheduledMessageWaitsThenGoesNow() async {
        await make()
        await open("201")
        store.draft("Напомни про зачёт")
        store.schedule("Напомни про зачёт", at: Date().addingTimeInterval(3600), silent: true)
        await waitUntil({ self.store.scheduled.of("201")?.count == 1 || self.store.conversations.first { $0.id == "201" }?.scheduled_count == 1 }, "scheduled")
        store.loadScheduled("201")
        await waitUntil({ self.store.scheduled.of("201")?.count == 1 }, "listed")
        let item = store.scheduled.of("201")![0]
        XCTAssertEqual(item.silent, true)
        XCTAssertEqual(store.drafts["201"], "", "the composer clears once the server has it")
        store.sendScheduledNow("201", item.id)
        await waitUntil({ self.store.scheduled.of("201")?.isEmpty == true }, "sent now")
    }

    func testScheduledTimeReadsAsTelegramSaysIt() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 10, day: 27, hour: 12))!
        XCTAssertEqual(ScheduledTime.text(now.addingTimeInterval(6 * 3600).timeIntervalSince1970, now: now, calendar: calendar), "Today at 18:00")
        XCTAssertEqual(ScheduledTime.text(now.addingTimeInterval(21 * 3600 + 300).timeIntervalSince1970, now: now, calendar: calendar), "Tomorrow at 9:05")
        XCTAssertEqual(ScheduledTime.text(now.addingTimeInterval(70 * 86_400).timeIntervalSince1970, now: now, calendar: calendar), "5 января 2027 at 12:00")
    }

    // MARK: Auto-delete, slow mode

    func testAutoDeleteIsSetAndSaidAndItsMessagesGo() async {
        await make()
        await open("201")
        store.changeAutoDelete(86_400)
        await waitUntil({ self.store.conversations.first { $0.id == "201" }?.auto_delete == 86_400 }, "timer on")
        XCTAssertEqual(ServiceText.describe(ServiceAction(type: "auto_delete", seconds: 0), actor: "Иван", actorID: "102"), "Иван turned off auto-delete")
        XCTAssertEqual(ServiceText.describe(ServiceAction(type: "auto_delete", seconds: 86_400), actor: "Иван", actorID: "102"),
                       Strings.Service.autoDeleteOn("Иван", AutoDelete.title(86_400)))
        // Nothing is said of a time the server did not name.
        XCTAssertEqual(ServiceText.describe(ServiceAction(type: "auto_delete"), actor: "Иван", actorID: "102"), Strings.Profile.autoDeleteTitle)
        XCTAssertTrue(AutoDelete.gone(10, now: 11))
        XCTAssertFalse(AutoDelete.gone(nil, now: 11))
    }

    func testSlowModeHoldsAMemberAndSaysHowLong() {
        var group = Conversation(id: "1", peer_id: "", name: "Группа")
        group.kind = "group"; group.role = "member"; group.slow_mode = 30; group.slow_mode_until = 100
        XCTAssertEqual(SlowMode.wait(group, now: 58), 42)
        XCTAssertEqual(SlowMode.left(250), "4 min 10 s")
        XCTAssertEqual(SlowMode.hint(group), "Slow mode: one message every 30 seconds")
        group.role = "admin"
        XCTAssertNil(SlowMode.wait(group, now: 58), "admins are not held")
    }

    // MARK: Calls, lessons, passcode

    func testWhoMayCallMeIsReadAndSet() async {
        await make()
        await store.loadCallPrivacy()
        XCTAssertEqual(store.callPrivacy, "everyone")
        store.setCallPrivacy("friends")
        XCTAssertEqual(store.callPrivacy, "contacts")
        store.setCallPrivacy("contacts")
        XCTAssertEqual(store.callPrivacy, "contacts")
    }

    func testThePasscodeMatchesOnlyItselfAndWrongTriesWait() {
        let settings = Passcode.settings("1234", biometric: false, autoLockSeconds: 60)
        XCTAssertTrue(Passcode.matches("1234", settings))
        XCTAssertFalse(Passcode.matches("4321", settings))
        XCTAssertFalse(Passcode.matches("12a4", settings))
        XCTAssertEqual(LockPolicy.waitAfter(4), 0)
        XCTAssertEqual(LockPolicy.waitAfter(5), 30)
        XCTAssertEqual(LockPolicy.waitAfter(6), 60)
        XCTAssertEqual(LockPolicy.waitAfter(40), 600)
        XCTAssertEqual(LockPolicy.waitEnds(10_000, now: 100, failures: 5), 130, "a wait from before a restart starts over")
        XCTAssertEqual(LockPolicy.waitText(65), "Try again in 2 min")
    }
}

/// «Кто может мне писать» (#183): read from `ready`, changed at once, put back on a refusal.
@MainActor final class MessagePrivacyTests: XCTestCase {
    func testReadyCarriesItAndTheStoreChangesIt() async throws {
        let frame = try ChatProtocol.decode(#"{"type":"ready","user_id":"1","features":["message_privacy"],"message_privacy":"friends"}"#)
        guard case .ready(_, _, _, _, _, _, let value, _, _) = frame else { return XCTFail("not ready") }
        XCTAssertEqual(value, "friends")
        let server = DemoChatServer(empty: false, group: true)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        let store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        defer { store.teardown() }
        store.setActive(true)
        await store.start()
        let deadline = Date().addingTimeInterval(3)
        while !(store.connected && store.messagePrivacy != nil) && Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(store.messagePrivacy, "everyone")
        store.setMessagePrivacy("friends")
        XCTAssertEqual(store.messagePrivacy, "contacts")
        store.setMessagePrivacy("nobody")
        XCTAssertEqual(store.messagePrivacy, "contacts", "only everyone or contacts")
    }
}

/// Apps in group video chats (#186) and the apps' screen's «Недавние» (#188).
@MainActor final class CallAppsAndRecentTests: XCTestCase {
    func testAVideoChatCarriesItsAppAndTheStoreChangesIt() async throws {
        let json = #"{"id":"c1","conversation_id":"206","kind":"group","video":true,"state":"active","created_by":"1","app":{"message_id":"77","app_id":"a","name":"Крокодил","started_by":"5","started_at":10}}"#
        let call = try JSONDecoder().decode(CallInfo.self, from: Data(json.utf8))
        XCTAssertEqual(call.app?.name, "Крокодил")
        XCTAssertNil(try JSONDecoder().decode(CallInfo.self, from: Data(#"{"id":"c","conversation_id":"1","kind":"group","video":false,"state":"active","created_by":"1"}"#.utf8)).app,
                     "an older server sends none")
        let service = DemoCallService(selfID: "1", pace: 0)
        let store = CallStore(placing: .group, conversation: "206", title: "Группа", avatarURL: nil, video: false, call: call, selfID: "1",
                              service: service, media: DemoCallMedia(people: [], pace: 0))
        XCTAssertFalse(store.mayChangeApp, "someone else's app, and I am no admin")
        try await store.setApp(CallApp(message_id: "78", app_id: "b", name: "Шахматы", started_by: ""))
        XCTAssertEqual(store.app?.name, "Шахматы")
        XCTAssertEqual(store.app?.started_by, "1")
        XCTAssertTrue(store.mayChangeApp)
        try await store.setApp(nil)
        XCTAssertNil(store.app)
    }

    func testRecentAppsComeByTheirLastOpening() throws {
        let old = try JSONDecoder().decode(OpenedApp.self, from: Data(#"{"id":"a","name":"A","permissions":[],"granted_at":5}"#.utf8))
        XCTAssertEqual(old.openedAt, 5, "an older service: the consent's time")
        let new = OpenedApp(id: "b", name: "B", permissions: [], granted_at: 1, icon: nil, official: true, opened_at: 9)
        XCTAssertEqual([old, new].sorted { $0.openedAt > $1.openedAt }.map(\.id), ["b", "a"])
    }
}
