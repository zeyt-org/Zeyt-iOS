import XCTest
@testable import PairxChatCore

private func key(_ n: Int) -> String { "00000000-0000-4000-8000-" + String(format: "%012d", n) }

/// Selected messages (`forward_messages`): forwarded as one entry of the queue, deleted at once.
final class SelectionTests: XCTestCase {
    func testForwardsAreQueuedUnderTheirFirstKey() {
        func queued(_ forwards: [ForwardDraft]) -> PendingMessage {
            var item = PendingMessage(key: forwards.first?.key ?? key(1), conversation: "123", text: "", status: .sending)
            item.forwards = forwards
            return item
        }
        let two = [ForwardDraft(key: key(1), message_id: "901"), ForwardDraft(key: key(2), message_id: "902")]
        XCTAssertNoThrow(try OutboxValidation.validate(queued(two)))
        XCTAssertThrowsError(try OutboxValidation.validate(queued([])))
        XCTAssertThrowsError(try OutboxValidation.validate(queued((1...101).map { ForwardDraft(key: key($0), message_id: String(900 + $0)) })), "a hundred at most")
        XCTAssertThrowsError(try OutboxValidation.validate(queued([two[0], ForwardDraft(key: key(1), message_id: "903")])), "a key of its own for every copy")
        XCTAssertThrowsError(try OutboxValidation.validate(queued([two[0], ForwardDraft(key: key(2), message_id: "901")])), "every message once")
        var other = queued(two); other.key = key(9)
        XCTAssertThrowsError(try OutboxValidation.validate(other))
        XCTAssertEqual(SelectionText.forwarded(1), "1 forwarded messages")
        XCTAssertEqual(SelectionText.forwarded(3), "3 forwarded messages")
        XCTAssertEqual(SelectionText.forwarded(12), "12 forwarded messages")
        XCTAssertEqual(SelectionText.title(0), "Select Messages")
        XCTAssertEqual(SelectionText.title(4), "Selected: 4")
    }
}

@MainActor extension DemoStoreTests {
    func testSelectedMessagesGoInOrderAndAnAlbumStaysWhole() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading }, "history")
        let jpeg = Data(base64Encoded: demoPhotoBase64)!.base64EncodedString()
        store.attach(album: [AlbumItemDraft(key: key(31), photo: PhotoDraft(id: key(41), image: jpeg)), AlbumItemDraft(key: key(32), photo: PhotoDraft(id: key(42), image: jpeg))], to: "201")
        store.send("С пары")
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.last?.album_id != nil }, "album sent")
        let album = store.album(of: store.messages.last!)
        // The album's last item stands for the album; the text comes after it in the selection, as in the chat.
        let selection = [album[1].id, "901"]
        XCTAssertEqual(store.selection(selection).map(\.id), ["901"] + album.map(\.id), "albums whole, in the chat's order")
        XCTAssertFalse(store.canDeleteForEveryone(selection), "901 is the peer's")
        XCTAssertTrue(store.canDeleteForEveryone(album.map(\.id)))

        let target = store.conversations.first { $0.id == "203" }!
        store.forward(selection, to: target)
        await waitUntil({ self.store.selected?.id == "203" && self.store.pending.isEmpty && self.server.messages.filter { $0.conversation_id == "203" && $0.forward_sender_name != nil }.count == 3 }, "forwarded")
        let copies = server.messages.filter { $0.conversation_id == "203" && $0.forward_sender_name != nil }
        XCTAssertEqual(copies.map(\.forward_text), ["Are we still on for Saturday? 🏔", "С пары", ""])
        XCTAssertNil(copies[0].album_id)
        XCTAssertNotNil(copies[1].album_id); XCTAssertEqual(copies[1].album_id, copies[2].album_id)

        // Deleted at once; for everyone only what may be.
        store.delete(copies.map(\.id), forEveryone: true)
        await waitUntil({ !self.store.messages.contains { $0.forward_sender_name != nil && $0.conversation_id == "203" } }, "deleted")
        // They leave the screen before the server has answered.
        await waitUntil({ !self.server.messages.contains { copies.map(\.id).contains($0.id) } }, "deleted on the server")
    }
}

/// Forwarding to several chats with a comment (ChatStore+ForwardMany.swift).
@MainActor extension DemoStoreTests {
    private func openForForwarding() async {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading && self.store.messages.count == 4 }, "history")
    }
    private func chat(_ id: String) -> Conversation { store.conversations.first { $0.id == id }! }
    private func mine(_ id: String) -> [Message] { server.messages.filter { $0.conversation_id == id && $0.sender_id == demoSelfID && $0.client_message_id != nil } }

    func testForwardsToSeveralChatsWithTheCommentFirst() async throws {
        await openForForwarding()
        var outcome: ForwardOutcome?
        let bold = TextEntity(type: "bold", offset: 2, length: 5)
        XCTAssertTrue(store.forward(["901", "902"], to: [chat("203"), chat("205"), chat("203")], comment: "  Гляди ", entities: [bold]) { outcome = $0 })
        XCTAssertEqual(store.awaitingTurn.count + store.pending.count, 4, "kept at once: the quit asks about them; a chat named twice gets them once")
        await waitUntil({ outcome != nil }, "done")
        XCTAssertEqual(outcome?.sent.map(\.id), ["203", "205"])
        XCTAssertEqual(outcome?.failed, [])
        XCTAssertEqual(store.selected?.id, "201", "nothing is opened")
        XCTAssertEqual(store.pending, []); XCTAssertEqual(store.awaitingTurn, [])
        for id in ["203", "205"] {
            let got = mine(id).suffix(3)
            XCTAssertEqual(got.map(\.text), ["Гляди", "", ""], "the comment, then the messages")
            XCTAssertEqual(got.first?.entities?.first?.offset, 0, "its formatting moves with the trimmed spaces")
            XCTAssertEqual(got.dropFirst().compactMap(\.forward_sender_name).count, 2)
        }
    }

    func testMoreChatsThanTheQueueHoldsAllGetIt() async throws {
        await openForForwarding()
        var outcome: ForwardOutcome?
        let targets = store.conversations.filter { !$0.blocked }
        // One place is left beside what waits for the person: each message takes it in its turn.
        store.pending = (0..<OutboxLimits.texts - 1).map { _ in PendingMessage(key: ChatIDs.messageKey(), conversation: "203", text: "x", status: .failed) }
        XCTAssertGreaterThan(targets.count * 2, OutboxLimits.texts - store.pending.count)
        store.forward(["901"], to: targets, comment: "Всем") { outcome = $0 }
        await waitUntil({ outcome != nil }, timeout: 10, "done")
        XCTAssertEqual(outcome?.sent.count, targets.count)
        XCTAssertFalse(store.forward(["901"], to: []) { _ in }, "nowhere")
        let many = (0...ChatStore.forwardTargets).map { Conversation(id: String(5000 + $0), peer_id: "", name: "x") }
        XCTAssertFalse(store.forward(["901"], to: many) { _ in }, "twenty at most")
    }

    /// The server clears a chat's draft with every message: not the one being written in a chat something is forwarded to.
    func testDraftsStayWhereSomethingIsForwarded() async throws {
        await openForForwarding()
        store.open(id: "203"); store.draft("Недописанное")
        await waitUntil({ self.server.conversations.first { $0.id == "203" }?.draft == "Недописанное" }, timeout: 4, "draft kept")
        store.open(id: "201")
        await waitUntil({ !self.store.loading && self.store.messages.contains { $0.id == "901" } }, "back")
        var outcome: ForwardOutcome?
        store.forward(["901"], to: [chat("203")], comment: "Вот") { outcome = $0 }
        await waitUntil({ outcome != nil }, "done")
        XCTAssertEqual(store.drafts["203"], "Недописанное")
        store.refresh()
        await waitUntil({ self.server.conversations.first { $0.id == "203" }?.draft == "Недописанное" && self.store.draftsHeld.isEmpty }, timeout: 4, "back on the server")
        XCTAssertEqual(store.drafts["203"], "Недописанное")
    }

    /// The phones' forward (one chat, opened) keeps the draft there too.
    func testTheDraftStaysWhereOneChatIsForwardedTo() async throws {
        await openForForwarding()
        store.open(id: "203"); store.draft("Ещё пишу")
        await waitUntil({ self.server.conversations.first { $0.id == "203" }?.draft == "Ещё пишу" }, timeout: 4, "draft kept")
        store.open(id: "201")
        await waitUntil({ !self.store.loading && self.store.messages.contains { $0.id == "901" } }, "back")
        store.forward("901", to: chat("203"))
        await waitUntil({ self.store.selected?.id == "203" && self.store.pending.isEmpty && self.store.draftsHeld.isEmpty }, timeout: 4, "forwarded")
        store.refresh()
        await waitUntil({ self.server.conversations.first { $0.id == "203" }?.draft == "Ещё пишу" }, timeout: 4, "back on the server")
        XCTAssertEqual(store.drafts["203"], "Ещё пишу")
        // What the server sends straight away keeps them too.
        try await store.keepingDrafts(of: ["203"]) { XCTAssertEqual(self.store.draftsHeld["203"], 1) }
        await waitUntil({ self.store.draftsHeld.isEmpty }, "released")
    }

    func testARefusedChatIsNamedAndTheRestGo() async throws {
        await openForForwarding()
        var outcome: ForwardOutcome?
        let gone = Conversation(id: "777777", peer_id: "", name: "Нет такого")
        store.forward(["901", "902"], to: [gone, chat("203")]) { outcome = $0 }
        await waitUntil({ outcome != nil }, timeout: 6, "done")
        XCTAssertEqual(outcome?.sent.map(\.id), ["203"])
        XCTAssertEqual(outcome?.failed.map(\.chat.id), ["777777"])
        XCTAssertNotNil(outcome?.reason)
        XCTAssertEqual(store.pending, [], "it does not take the others' room")
        // Again: the same keys, so what is there already stays single.
        let before = mine("203").count
        let key = outcome!.failed[0].items[0].key
        var again: ForwardOutcome?
        store.resend(outcome!.failed) { again = $0 }
        await waitUntil({ again != nil }, timeout: 6, "again")
        XCTAssertEqual(again?.failed.first?.items.first?.key, key)
        XCTAssertEqual(mine("203").count, before)
    }

    /// Without a connection what fits waits in the queue, the rest behind it; with it, each chat gets all in its order.
    func testWithoutAConnectionItWaitsAndKeepsTheOrder() async throws {
        await openForForwarding()
        store.client.stop()
        await waitUntil({ !self.store.connected }, "offline")
        var outcome: ForwardOutcome?
        // Five places are left beside what waits for the person.
        let refused = (0..<OutboxLimits.texts - 5).map { _ in PendingMessage(key: ChatIDs.messageKey(), conversation: "203", text: "x", status: .failed) }
        store.pending = refused
        let targets = [chat("203"), chat("205"), chat("204")]
        XCTAssertTrue(store.forward(["901"], to: targets, comment: "Позже") { outcome = $0 })
        await waitUntil({ self.store.pending.count == OutboxLimits.texts }, "the queue is full")
        XCTAssertEqual(store.awaitingTurn.count, 1, "the sixth waits for room")
        XCTAssertNil(outcome)
        XCTAssertFalse(store.draftsHeld.isEmpty, "held until it has gone")
        store.client.start()
        await waitUntil({ outcome != nil && self.store.pending == refused }, timeout: 10, "sent")
        XCTAssertEqual(outcome?.failed, [])
        XCTAssertEqual((outcome?.sent ?? []).count + (outcome?.waiting ?? []).count, 3)
        for id in targets.map(\.id) {
            let got = mine(id).suffix(2)
            XCTAssertEqual(got.first?.text, "Позже"); XCTAssertNotNil(got.last?.forward_sender_name, id)
            XCTAssertEqual(mine(id).filter { $0.text == "Позже" }.count, 1)
        }
        await waitUntil({ self.store.draftsHeld.isEmpty }, "released")
    }

    func testWhereMessagesMayNotGo() async throws {
        await openForForwarding()
        var group = Conversation(id: "9", peer_id: "", name: "Г"); group.kind = "group"; group.role = "member"
        group.rights = 0
        XCTAssertEqual(store.forwardObstacle(["901"], to: group), Strings.Chat.forwardReadOnly)
        group.rights = GroupRights.send
        XCTAssertNil(store.forwardObstacle(["901"], to: group))
        let photo = try XCTUnwrap(store.messages.first { $0.photo_id != nil }).id
        XCTAssertEqual(store.forwardObstacle([photo], to: group), Strings.Chat.forwardUnavailable, "no right to attachments")
        group.slow_mode = 60
        XCTAssertNil(store.forwardObstacle(["901"], to: group)); XCTAssertTrue(store.forwardLeavesComment(group))
        group.slow_mode_until = Date().timeIntervalSince1970 + 30
        XCTAssertNotNil(store.forwardObstacle(["901"], to: group))
        XCTAssertFalse(store.forwardLeavesComment(chat("203")))
    }
}
