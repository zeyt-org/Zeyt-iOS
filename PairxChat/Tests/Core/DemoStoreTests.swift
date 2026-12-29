import XCTest
@testable import PairxChatCore

/// The store driven end to end through the demonstration server: the same flow the App Review login shows.
@MainActor final class DemoStoreTests: XCTestCase {
    var store: ChatStore!
    var server: DemoChatServer!
    var unread: [Int] = []

    func make(scenario: DemoScenario = .data) async {
        server = DemoChatServer(empty: scenario == .empty)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: scenario), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: scenario, dependencies: dependencies, requestTimeout: 2)
        store.onUnread = { [weak self] in self?.unread.append($0) }
        store.setActive(true)
        await store.start()
    }
    override func tearDown() { store?.teardown(); store = nil; server = nil }

    func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 3, _ what: String) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    /// A busy chat has some event during nearly every jump. A jump is judged by its own history, not by every change
    /// anywhere: it failed with «chat changed» before.
    func testAJumpSurvivesAnUnrelatedChangeWhileItLoads() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "list")
        store.open(id: "201")
        await waitUntil({ self.store.messages.count == 4 && !self.store.loading }, "history")
        let jump = Task { try await self.store.jumpTo("902") }
        await Task.yield()
        store.refresh()
        store.refresh()
        try await jump.value
        XCTAssertEqual(store.highlight, "902")
        XCTAssertFalse(store.jumpLock)
    }

    func testConnectsListsOpensSendsAndSeesThePeerRead() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "list")
        XCTAssertEqual(store.selfID, "101")
        XCTAssertEqual(store.conversations.map(\.id), ["201", "203", "205", "204", "202"], "pinned first, then by last message")
        XCTAssertEqual(unread.last, 5, "2 + archived 1 + marked 1 + the unread community 1; muted skipped")
        await waitUntil({ self.store.folders.count == 1 }, "folders")

        store.open(id: "201")
        XCTAssertEqual(store.openedUnreadCount, 2)
        await waitUntil({ self.store.messages.count == 4 && !self.store.loading }, "history")
        XCTAssertEqual(store.messages.map(\.id), ["901", "902", "903", "904"])
        XCTAssertEqual(store.selected?.unread, 2, "opened at the first unread message: nothing is read before it is shown")
        // The message list reports what it shows: first only 903, then the bottom.
        store.seen(upTo: "903")
        await waitUntil({ self.store.selected?.read_id == "903" }, "read as far as seen")
        XCTAssertEqual(store.selected?.unread, 1, "904 is still unread")
        store.nearBottom(true)
        await waitUntil({ self.store.selected?.unread == 0 && self.store.selected?.read_id == "904" }, "marked read")
        XCTAssertEqual(store.selected?.read_id, "904")
        XCTAssertEqual(store.openedUnreadCount, 2, "the UI divider retains the count from opening even if presentation was delayed")
        XCTAssertEqual(unread.last, 3, "with the unread community")
        XCTAssertTrue(ReadState.messageRead(store.messages[1], in: store.selected, selfID: "101"), "own message already read by the peer")

        store.draft("Проверка галочек")
        store.send(nil)
        await waitUntil({ self.store.messages.contains { $0.text == "Проверка галочек" } }, "sent")
        XCTAssertEqual(store.pending, [], "confirmed messages leave the queue")
        XCTAssertEqual(store.drafts["201"], "")
        let sent = store.messages.last!
        XCTAssertFalse(ReadState.messageRead(sent, in: store.selected, selfID: "101"))
        await waitUntil({ ReadState.messageRead(sent, in: self.store.selected, selfID: "101") }, timeout: 4, "peer read")

        store.edit(sent); store.draft("Изменено"); store.send(nil)
        await waitUntil({ self.store.messages.last?.text == "Изменено" && self.store.editing == nil }, "edited")
        store.react(sent.id, emoji: "❤️")
        await waitUntil({ self.store.messages.last?.reactions?.first?.emoji == "❤️" }, "reaction")
        store.replyTo(store.messages[0]); store.draft("Ответ"); store.send(nil)
        await waitUntil({ self.store.messages.last?.reply_preview?.text == "Are we still on for Saturday? 🏔" }, "reply quote")
        var deleted: Set<String> = []
        store.onDeleted = { deleted.formUnion($0) }
        let gone = store.messages.last!.id
        store.delete(gone, forEveryone: true)
        await waitUntil({ !self.store.messages.contains { $0.text == "Ответ" } }, "deleted")
        XCTAssertEqual(deleted, [gone], "whoever plays it is told")

        store.info()
        await waitUntil({ self.store.infoItems.count == 1 && !self.store.infoBusy }, "gallery")
        XCTAssertEqual(store.infoItems[0].photo_id, DemoPhoto.lake.id)
        store.closeInfo()
        XCTAssertTrue(store.back())
        XCTAssertNil(store.selected)
    }

    func testMyOwnCursorEchoRecountsTheOpenChatBeforeTheReply() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "list")
        store.open(id: "201")
        await waitUntil({ self.store.messages.count == 4 && !self.store.loading }, "history")
        // The server announces my cursor to every device, this one included, just before it answers the request: hold
        // the answers back, so the echo alone moves the cursor.
        guard let deliver = server.emit else { return XCTFail("no transport") }
        final class Held { var frames: [DemoChatServer.Frame] = [] }
        let held = Held()
        server.emit = { frame in if frame.json["ok"] != nil { held.frames.append(frame) } else { deliver(frame) } }
        store.seen(upTo: "903")
        await waitUntil({ self.store.selected?.read_id == "903" }, "the echo moved the cursor")
        XCTAssertEqual(store.selected?.unread, 1, "only 904 is after the cursor: the badge does not wait for the answer")
        server.emit = deliver
        held.frames.forEach(deliver)
    }

    /// Someone's call I answered or turned down is no news; a missed one is, and it is not read along with a later one.
    func testACallThePersonTookIsNotUnread() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 && !self.store.loading }, "list")
        func unreadAfter(_ id: String, _ reason: String) -> Int? {
            XCTAssertTrue(store.received(Message(id: id, conversation_id: "202", sender_id: "103", text: "", created_at: Date().timeIntervalSince1970,
                                                 service: ServiceAction(type: "call", call: CallRecord(id: "c" + id, video: false, reason: reason)))))
            return store.conversations.first { $0.id == "202" }?.unread
        }
        XCTAssertEqual(unreadAfter("990", "hangup"), 0); XCTAssertEqual(unreadAfter("991", "declined"), 0)
        XCTAssertEqual(unreadAfter("992", "missed"), 1); XCTAssertEqual(unreadAfter("993", "hangup"), 2)
    }

    func testADeliveredMessageUpdatesTheListAndTheOpenHistoryWithoutTheServer() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 && !self.store.loading }, "list")
        let now = Date().timeIntervalSince1970
        XCTAssertTrue(store.received(Message(id: "990", conversation_id: "202", sender_id: "103", text: "Ты где?", created_at: now)))
        var row = store.conversations.first { $0.id == "202" }!
        XCTAssertEqual([row.last_text, row.last_id, row.last_sender_id], ["Ты где?", "990", "103"]); XCTAssertEqual(row.unread, 1)
        XCTAssertEqual(store.conversations.map(\.id).prefix(2), ["201", "202"], "moved up, below the pinned chat")
        XCTAssertEqual(unread.last, 6, "with the unread community")
        XCTAssertTrue(store.received(Message(id: "990", conversation_id: "202", sender_id: "103", text: "Ты где?", created_at: now)))
        XCTAssertEqual(store.conversations.first { $0.id == "202" }?.unread, 1, "the same message twice counts once")
        XCTAssertTrue(store.received(Message(id: "991", conversation_id: "205", sender_id: "101", text: "", created_at: now, photo_id: demoPhotoID)))
        row = store.conversations.first { $0.id == "205" }!
        XCTAssertEqual(row.last_text, "Photo"); XCTAssertEqual(row.unread, 0); XCTAssertEqual(row.marked_unread, false, "writing clears my unread mark")
        XCTAssertTrue(store.received(Message(id: "992", conversation_id: "203", sender_id: "104", text: "Тихо", created_at: now)))
        XCTAssertEqual(unread.last, 5, "muted counts in its row only; the mark on 205 is gone")
        XCTAssertFalse(store.received(Message(id: "993", conversation_id: "204", sender_id: "105", text: "Ау", created_at: now)), "the server returns an archived chat")
        XCTAssertFalse(store.received(Message(id: "994", conversation_id: "777", sender_id: "105", text: "Новый", created_at: now)), "not in the list yet")

        store.open(id: "202")
        store.nearBottom(true)
        await waitUntil({ !self.store.loading && self.store.selected?.unread == 0 && !self.store.messages.isEmpty }, "history")
        let count = store.messages.count
        XCTAssertTrue(store.received(Message(id: "995", conversation_id: "202", sender_id: "103", text: "Иду", created_at: now)))
        XCTAssertEqual(store.messages.last?.id, "995"); XCTAssertEqual(store.messages.count, count + 1)
        XCTAssertEqual(store.selected?.unread, 0, "read as it arrives")
        store.nearBottom(false)
        XCTAssertTrue(store.received(Message(id: "996", conversation_id: "202", sender_id: "103", text: "Жду", created_at: now)))
        XCTAssertEqual(store.selected?.unread, 1, "scrolled up into history")

        // An archived chat that is open still shows what arrives; only its row waits for the server.
        store.open(id: "204")
        await waitUntil({ !self.store.loading && self.store.selected?.id == "204" && !self.store.messages.isEmpty }, "archived history")
        XCTAssertFalse(store.received(Message(id: "997", conversation_id: "204", sender_id: "105", text: "Ты тут?", created_at: now)))
        XCTAssertEqual(store.messages.last?.id, "997", "shown in the open archived chat")
    }
    func testProfileMediaJumpLoadsMessageOutsideHistoryAndClosesInfo() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        store.nearBottom(true)  // a short chat: the list reports its bottom on screen
        await waitUntil({ !self.store.loading && !self.store.messages.isEmpty }, "history")
        store.info()
        await waitUntil({ !self.store.infoBusy && !self.store.infoItems.isEmpty }, "gallery")
        let attachment = store.infoItems[0]
        store.messages.removeAll { $0.id == attachment.id }
        store.mediaJump(attachment.id)
        XCTAssertFalse(store.infoOpen)
        XCTAssertTrue(store.infoItems.isEmpty)
        await waitUntil({ self.store.highlight == attachment.id && self.store.messages.contains { $0.id == attachment.id } }, "message loaded and highlighted")
        XCTAssertEqual(store.selected?.id, attachment.conversation_id)
    }

    func testProfileForwardsAttachmentOutsideLoadedHistory() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        store.nearBottom(true)  // a short chat: the list reports its bottom on screen
        await waitUntil({ !self.store.loading && !self.store.messages.isEmpty }, "history")
        store.info()
        await waitUntil({ !self.store.infoBusy && !self.store.infoItems.isEmpty }, "gallery")
        let attachment = store.infoItems[0]
        store.messages.removeAll { $0.id == attachment.id }
        store.forwardMedia(attachment.id, to: nil)
        await waitUntil({ self.store.selected?.is_saved == true && self.store.messages.contains { $0.photo_id == attachment.photo_id } }, "forward to Saved Messages")
        XCTAssertFalse(store.infoOpen)
    }

    func testProfileMediaActionsRejectClosedAndForeignGallery() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        store.nearBottom(true)  // a short chat: the list reports its bottom on screen
        await waitUntil({ !self.store.loading && !self.store.messages.isEmpty }, "history")
        store.info()
        await waitUntil({ !self.store.infoBusy && !self.store.infoItems.isEmpty }, "gallery")
        let attachment = store.infoItems[0]
        store.closeInfo()
        store.mediaJump(attachment.id); store.forwardMedia(attachment.id, to: nil)
        XCTAssertFalse(store.actionBusy)
        XCTAssertEqual(store.selected?.id, "201")
        store.open(id: "203")
        await waitUntil({ !self.store.loading }, "other conversation")
        store.infoOpen = true; store.infoItems = [attachment]
        store.mediaJump(attachment.id); store.forwardMedia(attachment.id, to: nil)
        XCTAssertTrue(store.infoOpen)
        XCTAssertFalse(store.actionBusy)
        XCTAssertEqual(store.selected?.id, "203")
    }

    func testSearchFoldersAndListActions() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "list")
        store.setListQuery("release")
        await waitUntil({ !self.store.listBusy && !self.store.listHits.isEmpty }, "list search")
        XCTAssertTrue(store.listHits.allSatisfy { $0.conversation_id == "202" })
        store.openMessage(store.listHits.last!.id, in: "202")
        await waitUntil({ self.store.selected?.id == "202" && self.store.highlight == self.store.listHits.last!.id }, timeout: 5, "jump from a hit")

        store.openSearch(); store.query("mockups")
        await waitUntil({ !self.store.searchBusy && self.store.searchResults.count == 4 }, "in-chat search")
        store.back(); XCTAssertFalse(store.messageSearch)
        store.back()

        store.listAction(.archiveChat, id: "201", text: "true")
        XCTAssertEqual(store.conversations.first { $0.id == "201" }?.is_archived, true)
        XCTAssertEqual(store.conversations.first { $0.id == "201" }?.is_pinned, false, "archiving unpins")
        await waitUntil({ self.server.conversations.first { $0.id == "201" }?.is_archived == true }, "server archived")
        store.saveFolder(FolderDraft(name: "Новая", conversation_ids: ["202"], exclude_muted: false, exclude_read: false))
        await waitUntil({ self.store.folders.count == 2 }, "folder saved")
        store.deleteFolder(store.folders[1].id)
        await waitUntil({ self.store.folders.count == 1 }, "folder deleted")

        // «Новый чат» finds people through the server's search and writes to the one picked.
        let found = try await store.findPeople("john")
        XCTAssertEqual(found.map(\.id), ["103"])
        store.create(person: found[0])
        await waitUntil({ self.store.selected?.peer_id == "103" }, "existing chat with john opened")
        store.back()
        store.openSaved()
        await waitUntil({ self.store.selected?.is_saved == true }, "saved messages created")
        await waitUntil({ self.store.conversations.filter { $0.is_saved }.count == 1 }, "saved messages listed once")
    }

    /// A person's page from any door (`person`): who they are by chat id or account, our chat, whether a message reaches
    /// them; and our chat's settings changed from the page while the chat itself is not open.
    func testAPersonsPageAndItsChatOutsideTheChat() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "list")
        XCTAssertTrue(store.personSupported)
        let john = try await store.person(user: nil, account: "demo-2")
        XCTAssertEqual([john.person.id, john.person.username], ["103", "john"])
        XCTAssertTrue(john.can_message)
        XCTAssertEqual(john.is_contact, true)
        let dialog = try XCTUnwrap(john.conversation_id)
        XCTAssertEqual(store.conversations.first { $0.id == dialog }?.peer_id, "103")
        let mark = try await store.person(user: "108", account: nil)
        XCTAssertNil(mark.conversation_id)
        XCTAssertTrue(mark.can_message, "message requests allow messaging even when contacts-only")
        XCTAssertEqual(mark.is_contact, false)
        do { _ = try await store.person(user: nil, account: "demo-404"); XCTFail("an unknown account has no page") } catch {}

        XCTAssertNil(store.selected)
        try await store.setPreference("pin", conversation: dialog, true)
        XCTAssertEqual(store.conversations.first { $0.id == dialog }?.is_pinned, true)
        XCTAssertEqual(server.conversations.first { $0.id == dialog }?.is_pinned, true)
        try await store.setPreference("mute", conversation: dialog, true)
        XCTAssertEqual(store.conversations.first { $0.id == dialog }?.is_muted, true)
        try await store.setBlocked("103", true)
        XCTAssertEqual(store.conversations.first { $0.id == dialog }?.blocked, true)
    }

    func testEmptyAndErrorScenarios() async throws {
        await make(scenario: .empty)
        await waitUntil({ self.store.connected && !self.store.loading }, "empty connected")
        XCTAssertEqual(store.conversations, [])
        store.teardown()
        await make(scenario: .error)
        await waitUntil({ self.store.state == .stopped }, "error scenario stops")
        XCTAssertFalse(store.loading)
    }

    func testOfflineSendStaysQueuedAndGoesOutByItselfAfterReconnect() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "203")
        await waitUntil({ !self.store.loading }, "history")
        store.setForeground(false)
        XCTAssertFalse(store.connected)
        store.draft("Офлайн"); store.send(nil)
        await waitUntil({ self.store.pending.count == 1 }, "queued")
        XCTAssertEqual(store.pending[0].status, .uncertain)
        store.setForeground(true)
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.last?.text == "Офлайн" }, "delivered")
        XCTAssertEqual(server.messages.filter { $0.text == "Офлайн" }.count, 1)
    }

    func testQueuedMessagesGoOutInOrderAndARefusedOneWaitsForTheUser() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "203")
        await waitUntil({ !self.store.loading }, "history")
        store.setForeground(false)
        for text in ["Первое", "Второе"] {
            let queued = store.pending.count
            store.draft(text); store.send(nil)
            await waitUntil({ self.store.pending.count == queued + 1 }, "queued \(text)")
        }
        let refused = PendingMessage(key: ChatIDs.messageKey(), conversation: "203", text: "Отклонено", status: .failed, error: "Диалог недоступен.")
        store.pending.append(refused)
        store.setForeground(true)
        await waitUntil({ self.store.pending == [refused] }, "the two that waited are delivered")
        XCTAssertEqual(server.messages.suffix(2).map(\.text), ["Первое", "Второе"])
        // Sending it again without a connection puts it back to waiting; it then goes out on its own as well.
        store.setForeground(false)
        store.retryPending(refused.key)
        await waitUntil({ self.store.pending.first?.status == .uncertain }, "waiting again")
        store.setForeground(true)
        await waitUntil({ self.store.pending.isEmpty && self.server.messages.last?.text == "Отклонено" }, "delivered after the retry")
    }

    func testDemoAttachmentsAndRemovingOfflinePending() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading }, "history")
        let jpeg = Data(base64Encoded: demoPhotoBase64)!
        store.attach(photo: jpeg, to: "201"); store.send("Фото")
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.last?.text == "Фото" }, "photo sent")
        XCTAssertEqual(store.demoMedia?.photos[store.messages.last!.photo_id!], jpeg)
        for kind in [MediaKind.file, .video, .voice] {
            let draft = MediaDraft(id: ChatIDs.messageKey(), kind: kind, name: "demo.dat", size: 3, bytes: Data([1, 2, 3]))
            store.attach(media: draft, to: "201"); store.send(kind.rawValue)
            await waitUntil({ self.store.pending.isEmpty && self.store.messages.last?.media?.id == draft.id }, "\(kind.rawValue) sent")
            XCTAssertEqual(store.messages.last?.media?.kind, kind)
            XCTAssertEqual(store.demoMedia?.media[draft.id]?.bytes, draft.bytes)
        }
        store.setForeground(false)
        store.draft("Удалить из очереди"); store.send(nil)
        await waitUntil({ self.store.pending.count == 1 }, "queued")
        store.removePending(store.pending[0].key)
        await waitUntil({ self.store.pending.isEmpty }, "removed")
        XCTAssertFalse(store.messages.contains { $0.text == "Удалить из очереди" })
    }

    /// Russian for the labels a list words itself; the package has no catalog of its own.
    private func speakRussian() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lang-\(UUID().uuidString)/ru.lproj")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let words = ["chat.preview_photo": "Фото", "chat.sticker": "Стикер", "chat.album": "Альбом", "chat.preview_video": "Видео",
                     "chat.preview_voice": "Голосовое сообщение", "chat.preview_file": "Файл"]
        try (words as NSDictionary).write(to: folder.appendingPathComponent("Localizable.strings"))
        guard let bundle = Bundle(path: folder.path) else { return XCTFail("no bundle") }
        let before = (AppLanguage.bundle, AppLanguage.locale)
        AppLanguage.speak(bundle, locale: Locale(identifier: "ru"))
        addTeardownBlock { AppLanguage.speak(before.0, locale: before.1) }
        XCTAssertEqual(Strings.Chat.previewPhoto, "Фото")
    }

    /// A language chosen in the app words the labels of the list again at once (: «Photo» and «😹 Sticker»
    /// stayed English after switching to Russian): the open chat's from its loaded message, before the server answers.
    func testALanguageChoiceWordsTheOpenChatsLabelAgainAtOnce() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 && !self.store.loading }, "list")
        store.open(id: "205")
        await waitUntil({ !self.store.loading && !self.store.messages.isEmpty }, "history")
        let now = Date().timeIntervalSince1970
        XCTAssertTrue(store.received(Message(id: "991", conversation_id: "205", sender_id: "101", text: "", created_at: now, photo_id: demoPhotoID)))
        XCTAssertTrue(store.received(Message(id: "992", conversation_id: "202", sender_id: "103", text: "Photo", created_at: now)))
        XCTAssertEqual(store.conversations.first { $0.id == "205" }?.last_text, "Photo")
        // No answer comes: what changes, changes on this device.
        server.emit = { _ in }
        try speakRussian()
        store.languageChanged()
        XCTAssertEqual(store.conversations.first { $0.id == "205" }?.last_text, "Фото")
        XCTAssertEqual(store.conversations.first { $0.id == "202" }?.last_text, "Photo", "what people wrote stays as it is")
    }

    /// A sticker reads as the server's list words it, «😹 Стикер», and follows the language too.
    func testAStickerIsListedByItsLabel() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 && !self.store.loading }, "list")
        store.open(id: "205")
        await waitUntil({ !self.store.loading && !self.store.messages.isEmpty }, "history")
        var sticker = Message(id: "993", conversation_id: "205", sender_id: "101", text: "😹", created_at: Date().timeIntervalSince1970)
        sticker.sticker = StickerRef(set: "cats", name: "laugh", emoji: "😹")
        XCTAssertTrue(store.received(sticker))
        XCTAssertEqual(store.conversations.first { $0.id == "205" }?.last_text, "😹 Sticker")
        server.emit = { _ in }
        try speakRussian()
        store.languageChanged()
        XCTAssertEqual(store.conversations.first { $0.id == "205" }?.last_text, "😹 Стикер")
    }

    /// The rest comes from the server: the socket connects anew in the language, and its list words every label in it.
    func testALanguageChoiceReadsTheListAgainInTheLanguage() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 && !self.store.loading }, "list")
        let labelled = store.conversations.filter { $0.last_text == "Photo" || $0.last_text.hasSuffix(" Sticker") }
        let written = store.conversations.filter { !labelled.contains($0) && $0.last_service == nil }
        XCTAssertFalse(labelled.isEmpty, "the demonstration lists a photo or a sticker")
        try speakRussian()
        store.languageChanged()
        await waitUntil({
            labelled.allSatisfy { row in
                let now = self.store.conversations.first { $0.id == row.id }?.last_text
                return now == (row.last_text == "Photo" ? "Фото" : row.last_text.replacingOccurrences(of: " Sticker", with: " Стикер"))
            }
        }, "the labels in Russian")
        for row in written { XCTAssertEqual(store.conversations.first { $0.id == row.id }?.last_text, row.last_text, row.id) }
    }
}
