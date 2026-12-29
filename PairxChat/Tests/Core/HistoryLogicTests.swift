import XCTest
@testable import PairxChatCore

private func m(_ id: String, text: String? = nil, sender: String = "2") -> Message {
    Message(id: id, conversation_id: "1", sender_id: sender, text: text ?? id, created_at: 1)
}

final class MessageMergeTests: XCTestCase {
    func testHistoryMergesPagesWithoutRoundingOrDuplicatingSnowflakeIDs() {
        let merged = MessageMerge.merge([m("9007199254740993", text: ""), m("10", text: "")], [m("9007199254740992", text: ""), m("10", text: "updated")])
        XCTAssertEqual(merged.map { [$0.id, $0.text] }, [["10", "updated"], ["9007199254740992", ""], ["9007199254740993", ""]])
    }
    func testRestartsPaginationAfterABurstLargerThanASnapshotPage() {
        let overlap = MessageMerge.reconcile(existing: [m("1"), m("2")], page: [m("2"), m("3")], previousTop: "2")
        XCTAssertFalse(overlap.reset)
        XCTAssertEqual(overlap.messages.map(\.id), ["1", "2", "3"])
        // A send acknowledgement for 99 must not conceal the missing 3..49 interval.
        let gap = MessageMerge.reconcile(existing: [m("1"), m("2"), m("99")], page: [m("50"), m("99")], previousTop: "2")
        XCTAssertTrue(gap.reset)
        XCTAssertEqual(gap.messages.map(\.id), ["50", "99"])
    }
    func testSnapshotsRemoveDeletedBubblesInsideTheCoveredPage() {
        XCTAssertEqual(MessageMerge.reconcile(existing: [m("1"), m("2"), m("3"), m("4")], page: [m("2"), m("4")], previousTop: "4").messages.map(\.id), ["1", "2", "4"])
        XCTAssertEqual(MessageMerge.reconcile(existing: [m("1"), m("2")], page: [], previousTop: nil, complete: true).messages, [])
        XCTAssertEqual(MessageMerge.reconcile(existing: [m("1"), m("2"), m("3")], page: [m("3")], previousTop: "3", complete: true).messages.map(\.id), ["3"])
    }
    func testTargetedMutationUpdatesOlderMessagesAndQuotesWithoutAddingUnloadedHistory() {
        var reply = m("100"); reply.reply_to_id = "1"; reply.reply_preview = QuotePreview(id: "1", sender_name: "Алина", text: "1")
        let edited = MessageMerge.applyChange([m("1"), reply], id: "1", replacement: m("1", text: "edited"))
        XCTAssertEqual(edited[0].text, "edited"); XCTAssertEqual(edited[1].reply_preview?.text, "edited")
        let removed = MessageMerge.applyChange(edited, id: "1", replacement: nil)
        XCTAssertEqual(removed.map(\.id), ["100"]); XCTAssertNil(removed[0].reply_preview)
        XCTAssertEqual(MessageMerge.applyChange([reply], id: "2", replacement: m("2")), [reply])
    }
    func testMessageTextLabelsAttachments() {
        var photo = m("1", text: ""); photo.photo_id = "x"
        XCTAssertEqual(messageText(photo), "Photo")
        var voice = m("1", text: ""); voice.media = MediaAttachment(id: "x", kind: .voice, name: "v.m4a", size: 1)
        XCTAssertEqual(messageText(voice), "Voice message")
        var file = m("1", text: ""); file.media = MediaAttachment(id: "x", kind: .file, name: "notes.pdf", size: 1)
        XCTAssertEqual(messageText(file), "notes.pdf")
        var forward = m("1", text: ""); forward.forward_text = "fwd"
        XCTAssertEqual(messageText(forward), "fwd")
    }
}

final class ReadStateTests: XCTestCase {
    let me = "9223372036854775800", peer = "9223372036854775801"
    func chat(_ configure: (inout Conversation) -> Void = { _ in }) -> Conversation {
        var c = Conversation(id: "1", peer_id: peer, name: "Алина", last_at: 1); configure(&c); return c
    }
    func testOutgoingReadOncePeerCursorReachesIt() {
        let c = chat { $0.peer_read_id = "100"; $0.read_id = "50" }
        XCTAssertTrue(ReadState.messageRead(m("100", sender: me), in: c, selfID: me))
        XCTAssertFalse(ReadState.messageRead(m("101", sender: me), in: c, selfID: me))
        XCTAssertTrue(ReadState.messageRead(m("50", sender: peer), in: c, selfID: me))
        XCTAssertFalse(ReadState.messageRead(m("51", sender: peer), in: c, selfID: me))
        XCTAssertFalse(ReadState.messageRead(m("1", sender: me), in: chat(), selfID: me), "no cursor yet")
        XCTAssertFalse(ReadState.messageRead(m("1", sender: me), in: nil, selfID: me))
    }
    func testListDoubleCheckFollowsPeerCursorAndFallsBackToLastRead() {
        XCTAssertTrue(ReadState.lastMessageRead(chat { $0.last_sender_id = self.me; $0.last_id = "7"; $0.peer_read_id = "7" }, selfID: me))
        XCTAssertFalse(ReadState.lastMessageRead(chat { $0.last_sender_id = self.me; $0.last_id = "8"; $0.peer_read_id = "7" }, selfID: me))
        XCTAssertFalse(ReadState.lastMessageRead(chat { $0.last_sender_id = self.me; $0.last_id = "8"; $0.peer_read_id = "7"; $0.last_read = true }, selfID: me), "cursors win")
        XCTAssertTrue(ReadState.lastMessageRead(chat { $0.last_sender_id = self.me; $0.last_read = true }, selfID: me), "legacy flag without cursors")
        XCTAssertFalse(ReadState.lastMessageRead(chat { $0.last_sender_id = self.peer; $0.last_id = "7"; $0.peer_read_id = "7" }, selfID: me))
        XCTAssertFalse(ReadState.lastMessageRead(chat { $0.last_sender_id = self.me; $0.last_id = "7"; $0.peer_read_id = "7"; $0.is_saved = true }, selfID: me))
        XCTAssertFalse(ReadState.lastMessageRead(chat { $0.last_sender_id = self.me; $0.last_id = "7"; $0.peer_read_id = "7" }, selfID: ""))
    }
    func testCursorsOnlyMoveForward() {
        let c = chat { $0.read_id = "10" }
        XCTAssertEqual(ReadState.withCursor(c, .mine, "9"), c)
        XCTAssertEqual(ReadState.withCursor(c, .mine, "10"), c)
        XCTAssertEqual(ReadState.withCursor(c, .mine, "11").read_id, "11")
        XCTAssertEqual(ReadState.withCursor(chat(), .peer, "3").peer_read_id, "3")
    }
    func testReadChangeMovesMatchingCursorAndNeedsNoResyncForPeer() {
        let list = [chat { $0.id = "1"; $0.peer_read_id = "5" }, chat { $0.id = "2"; $0.peer_read_id = "5" }]
        let byPeer = ChatChange(event: "read", conversation_id: "1", reader_id: peer, read_id: "9")
        XCTAssertEqual(ReadState.applyReadChange(list, byPeer, selfID: me).map(\.peer_read_id), ["9", "5"])
        XCTAssertTrue(ReadState.changeIsLocal(byPeer, selfID: me))
        let byMe = ChatChange(event: "read", conversation_id: "1", reader_id: me, read_id: "9")
        XCTAssertEqual(ReadState.applyReadChange(list, byMe, selfID: me)[0].read_id, "9")
        XCTAssertEqual(ReadState.applyReadChange(list, byMe, selfID: me)[0].peer_read_id, "5")
        XCTAssertFalse(ReadState.changeIsLocal(byMe, selfID: me))
        XCTAssertEqual(ReadState.applyReadChange(list, ChatChange(event: "read", conversation_id: "1", reader_id: peer, read_id: "4"), selfID: me), list)
        XCTAssertEqual(ReadState.applyReadChange(list, ChatChange(event: "read", conversation_id: "1"), selfID: me), list)
        XCTAssertFalse(ReadState.changeIsLocal(ChatChange(event: "read", conversation_id: "1"), selfID: me))
        XCTAssertEqual(ReadState.applyReadChange(list, ChatChange(event: "edited", conversation_id: "1", message_id: "9"), selfID: me), list)
    }
}

final class UnreadCounterTests: XCTestCase {
    func conversation(_ unread: Int, _ configure: (inout Conversation) -> Void = { _ in }) -> Conversation {
        var c = Conversation(id: UUID().uuidString, peer_id: "", name: "", unread: unread); configure(&c); return c
    }
    func testUnreadCountSkipsMutedChatsAndSavedMessages() {
        XCTAssertEqual(UnreadCounter.count([conversation(2), conversation(3), conversation(5) { $0.is_muted = true }, conversation(7) { $0.is_saved = true }, conversation(-1)]), 5)
        XCTAssertEqual(UnreadCounter.count([]), 0)
    }
    func testAChatMarkedUnreadCountsOnce() {
        XCTAssertEqual(UnreadCounter.count([conversation(0) { $0.marked_unread = true }, conversation(2) { $0.marked_unread = true }, conversation(0) { $0.marked_unread = true; $0.is_muted = true }]), 3)
    }
    func testBadgeText() { XCTAssertEqual([0, -3, 1, 99, 100].map(UnreadCounter.badgeText), ["", "", "1", "99", "99+"]) }
    func testFolderCounter() {
        let a = conversation(2) { $0.id = "1" }, mm = conversation(1) { $0.id = "2"; $0.is_muted = true }, k = conversation(0) { $0.id = "3"; $0.is_archived = true }
        XCTAssertEqual(UnreadCounter.unreadChats([a, mm, k]), 1)
        XCTAssertEqual(UnreadCounter.unreadChats([a, mm, k], folder: ChatFolder(id: "9", name: "Учёба", conversation_ids: ["1", "2"], exclude_muted: true, exclude_read: false)), 1)
        XCTAssertEqual(UnreadCounter.others([a, mm, k], except: "1"), 0)
        XCTAssertEqual(UnreadCounter.others([a, mm, k], except: nil), 2)
    }
}

final class ConversationOrderTests: XCTestCase {
    func testPinnedFirstThenByLastMessageSavedNotSpecial() {
        func c(_ id: String, _ configure: (inout Conversation) -> Void) -> Conversation { var v = Conversation(id: id, peer_id: "", name: id); configure(&v); return v }
        let input = [c("old") { $0.last_at = 1 }, c("saved") { $0.is_saved = true; $0.last_at = 3 }, c("new") { $0.last_at = 5 }, c("pinned") { $0.is_pinned = true }]
        XCTAssertEqual(ConversationOrder.sorted(input).map(\.id), ["pinned", "new", "saved", "old"])
        XCTAssertEqual(input.map(\.id), ["old", "saved", "new", "pinned"])
    }
}

final class ListCommandTests: XCTestCase {
    let chat = Conversation(id: "9223372036854775807", peer_id: "2", name: "Алина", last_at: 1, unread: 3)
    func testListActionsMapToServerCommandsWithOptimisticPatches() {
        let pin = ListCommands.command(.pinChat, conversation: chat, text: "true")!
        XCTAssertEqual(pin.op, "pin"); XCTAssertEqual(pin.requestParams["pinned"] as? Bool, true); XCTAssertEqual(pin.requestParams["conversation_id"] as? String, chat.id)
        var patched = chat; pin.patch?(&patched); XCTAssertEqual(patched.is_pinned, true)
        let mute = ListCommands.command(.muteChat, conversation: chat, text: "false")!
        XCTAssertEqual(mute.requestParams["muted"] as? Bool, false)
        let archive = ListCommands.command(.archiveChat, conversation: chat, text: "true")!
        var archived = chat; archived.is_pinned = true; archive.patch?(&archived)
        XCTAssertEqual(archived.is_archived, true); XCTAssertEqual(archived.is_pinned, false, "archiving unpins")
        let read = ListCommands.command(.readChat, conversation: chat, text: "")!
        XCTAssertEqual(read.op, "read_all"); var readPatched = chat; readPatched.marked_unread = true; read.patch?(&readPatched)
        XCTAssertEqual(readPatched.unread, 0); XCTAssertEqual(readPatched.marked_unread, false)
        XCTAssertEqual(ListCommands.command(.unreadChat, conversation: chat, text: "true")?.op, "mark_unread")
        let delete = ListCommands.command(.deleteChat, conversation: chat, text: "all")!
        XCTAssertEqual(delete.op, "delete_conversation"); XCTAssertEqual(delete.requestParams["for_all"] as? Bool, true); XCTAssertTrue(delete.removes)
        XCTAssertEqual(ListCommands.command(.deleteChat, conversation: chat, text: "me")?.requestParams["for_all"] as? Bool, false)
    }
    func testAmbiguousOrSavedMessagesListActionsAreRejected() {
        for action in [ChatListAction.pinChat, .muteChat, .archiveChat, .unreadChat] { XCTAssertNil(ListCommands.command(action, conversation: chat, text: ""), action.rawValue) }
        XCTAssertNil(ListCommands.command(.deleteChat, conversation: chat, text: "true"))
        var saved = chat; saved.id = "5"; saved.is_saved = true; saved.unread = 0
        for action in [ChatListAction.muteChat, .archiveChat, .unreadChat, .deleteChat] {
            XCTAssertNil(ListCommands.command(action, conversation: saved, text: action == .deleteChat ? "me" : "true"), action.rawValue)
        }
        XCTAssertNotNil(ListCommands.command(.pinChat, conversation: saved, text: "true"))
    }
    func testFolderDraftsFromNativeCodeAreValidated() {
        let draft = FolderDraft.parse(#"{"name":"  Учёба  ","conversation_ids":["9223372036854775807"],"exclude_muted":true}"#)
        XCTAssertEqual(draft, FolderDraft(name: "Учёба", conversation_ids: ["9223372036854775807"], exclude_muted: true, exclude_read: false))
        XCTAssertEqual(FolderDraft.parse(#"{"folder_id":"7","name":"A","conversation_ids":["1"]}"#)?.folder_id, "7")
        XCTAssertNil(FolderDraft.parse(#"{"name":"A","conversation_ids":[1]}"#), "ids stay strings")
        XCTAssertNil(FolderDraft.parse(#"{"name":"A","conversation_ids":["1"],"folder_id":"x"}"#))
        XCTAssertNil(FolderDraft.parse("{"))
        XCTAssertEqual(FolderDraft.parse(#"{"name":"Очень длинное название папки","conversation_ids":["1"]}"#)?.name, "Очень длинно")
    }
}

final class HistoryPagingTests: XCTestCase {
    func testJumpLoadsInterveningHistoryAndPreservesSnowflakePrecision() async throws {
        let ids = ["999999999999999991", "999999999999999992", "999999999999999993", "999999999999999994"]
        var calls: [String] = []
        let result = try await HistoryPaging.historyThroughMessage(target: ids[0], loaded: [m(ids[3])], cursor: ids[3], fetchPage: { cursor in
            calls.append(cursor)
            return cursor == ids[3] ? MessagePage(messages: [m(ids[2]), m(ids[1])], next_cursor: ids[1]) : MessagePage(messages: [m(ids[0])], next_cursor: "")
        }, check: {})
        XCTAssertEqual(result.messages.map(\.id), ids)
        XCTAssertEqual(calls, [ids[3], ids[1]])
        XCTAssertEqual(result.next_cursor, "")
    }
    func testJumpAbortsWhenHistoryChangesDuringARequest() async {
        var changed = false
        do {
            _ = try await HistoryPaging.historyThroughMessage(target: "1", loaded: [m("3")], cursor: "3", fetchPage: { _ in changed = true; return MessagePage(messages: [m("1")]) },
                                                           check: { if changed { throw ChatError.transport("stale") } })
            XCTFail("expected stale")
        } catch { XCTAssertEqual(error as? ChatError, .transport("stale")) }
    }
    func testJumpRejectsMissingTargetsAndStuckPagination() async {
        do {
            _ = try await HistoryPaging.historyThroughMessage(target: "2", loaded: [m("3")], cursor: "3", fetchPage: { _ in MessagePage(messages: [m("1")], next_cursor: "1") }, check: {})
            XCTFail()
        } catch { XCTAssertTrue((error as? ChatError)?.message.contains("isn’t available") == true) }
        var calls = 0
        do {
            _ = try await HistoryPaging.historyThroughMessage(target: "1", loaded: [m("3")], cursor: "3", fetchPage: { _ in calls += 1; return MessagePage(messages: [], next_cursor: "3") }, check: {})
            XCTFail()
        } catch { XCTAssertEqual(calls, 1) }
    }
    func testJumpToLoadedMessageDoesNotFetch() async throws {
        let result = try await HistoryPaging.historyThroughMessage(target: "2", loaded: [m("2"), m("3")], cursor: "2", fetchPage: { _ in throw ChatError.transport("unexpected") }, check: {})
        XCTAssertEqual(result.next_cursor, "2"); XCTAssertEqual(result.messages.map(\.id), ["2", "3"])
    }
}

final class ChatProtocolTests: XCTestCase {
    func testDecodesFramesAndKeepsIdsAsStrings() throws {
        XCTAssertEqual(try ChatProtocol.decode(#"{"type":"ready","user_id":"1000000000000","features":["push",7]}"#), .ready(userID: "1000000000000", features: ["push"], presenceVisible: nil))
        XCTAssertEqual(try ChatProtocol.decode(#"{"type":"changed","event":"read","conversation_id":"5","reader_id":"7","read_id":"999999999999999997","message_id":3}"#),
                       .changed(ChatChange(event: "read", conversation_id: "5", message_id: nil, reader_id: "7", read_id: "999999999999999997")))
        XCTAssertEqual(try ChatProtocol.decode(#"{"type":"closed","code":401}"#), .closed(code: 401, message: nil))
        guard case .response(let id, let ok, let data, _, _, _) = try ChatProtocol.decode(#"{"id":3,"ok":true,"data":{"id":"999999999999999999"}}"#) else { return XCTFail() }
        XCTAssertEqual(id, 3); XCTAssertTrue(ok)
        struct Payload: Decodable { let id: String }
        XCTAssertEqual(try ChatProtocol.decodePayload(Payload.self, from: data).id, "999999999999999999")
        guard case .response(_, let failed, _, let code, let message, _) = try ChatProtocol.decode(#"{"id":4,"ok":false,"code":409,"message":"dup"}"#) else { return XCTFail() }
        XCTAssertFalse(failed); XCTAssertEqual(code, 409); XCTAssertEqual(message, "dup")
        // The words are in the app's language; code compares the server's reason.
        guard case .response(_, _, _, _, _, let reason) = try ChatProtocol.decode(#"{"id":5,"ok":false,"code":409,"message":"The call was answered on another device.","reason":"answered_elsewhere"}"#) else { return XCTFail() }
        XCTAssertEqual(reason, "answered_elsewhere")
        XCTAssertEqual(ChatError.server(code: 409, message: "x", reason: reason).reason, "answered_elsewhere")
        XCTAssertNil(ChatError.server(code: 409, message: "x").reason)
        XCTAssertThrowsError(try ChatProtocol.decode("not json"))
    }
    func testEncodesRequestsWithIdAndFrameLimit() throws {
        let data = try ChatProtocol.encode(op: "send", id: 7, params: ["text": "hi", "client_message_id": "k"])
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(object?["op"] as? String, "send"); XCTAssertEqual(object?["id"] as? Int, 7)
        XCTAssertThrowsError(try ChatProtocol.encode(op: "send", id: 1, params: ["text": String(repeating: "x", count: 40_000)]))
    }
}
