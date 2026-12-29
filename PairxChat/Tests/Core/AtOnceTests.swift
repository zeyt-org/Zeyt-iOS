import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// What the person does shows at once and waits for nothing it does not need (ChatStore+AtOnce.swift): the server's answer
/// confirms it or takes it back.
@MainActor final class AtOnceTests: ScriptedChatCase {
    /// What the server does with each operation instead of taking it.
    private var answers: [String: ([String: Any]) -> Any?] = [:]
    /// The history as the server has it.
    private var rows: [Message] = []
    private var chats: [Conversation] = []

    private func serve() {
        rows = (11...20).map { message($0, "500", from: $0 > 15 ? "1" : "2") }
        chats = [chat("500", last: "20"), chat("501")]
        server.answer = { [unowned self] op, params in
            if let given = self.answers[op] { return given(params) }
            switch op {
            case "list": return ["conversations": self.chats.map { self.json($0) }]
            // One message by its id, as the gateway gives it, or a page of the history.
            case "messages" where params["message_id"] != nil:
                return ["messages": self.rows.filter { $0.id == params["message_id"] as? String }.map { self.json($0) }]
            case "messages": return params["conversation_id"] as? String == "500" ? ["messages": self.rows.map { self.json($0) }, "next_cursor": "older"] : ["messages": [Any]()]
            default: return [String: Any]()
            }
        }
    }
    private func opened(history: HistoryStorage = MemoryHistoryStorage()) async -> ChatStore {
        serve()
        let store = await connected(history: history)
        await open(store, "500", shows: 10)
        server.log = []
        return store
    }
    private func text(_ store: ChatStore, _ id: String) -> String? { store.messages.first { $0.id == id }?.text }
    private func edit(_ store: ChatStore, _ id: String, _ words: String) {
        store.edit(store.messages.first { $0.id == id }!)
        XCTAssertTrue(store.send(words))
    }

    // MARK: A list still on its way

    /// The list of every chat takes long on a slow network: a group just made is ready to be written in before it comes.
    func testANewGroupIsReadyBeforeTheListComes() async throws {
        let store = await opened()
        let made = chat("7100", group: true)
        var held: [ScriptedServer.Held] = []
        answers["list"] = { _ in let answer = ScriptedServer.Held(); held.append(answer); return answer }
        answers["group_create"] = { [unowned self] _ in ["conversation": self.json(made), "refused": [Any]()] as [String: Any] }
        try await store.createGroup(title: made.name, members: ["2"])
        XCTAssertEqual(store.selected?.id, "7100")
        XCTAssertFalse(store.loading)
        await wait("the list asked for") { !held.isEmpty }
        XCTAssertFalse(store.loading); XCTAssertEqual(store.error, "")
    }
    /// The other person read on while the list was on its way: what the list says of it is older, and their mark stays.
    func testAReadMarkIsNotTakenBackByAnOlderList() async {
        let store = await opened()
        chats[0].peer_read_id = "17"
        store.refresh(); await wait("the mark of the list") { store.conversations.first { $0.id == "500" }?.peer_read_id == "17" }
        var held: ScriptedServer.Held?
        answers["list"] = { _ in held = .init(); return held }
        store.refresh(); await wait("asked again") { held != nil }
        server.push(["type": "changed", "event": "read", "conversation_id": "500", "reader_id": "2", "read_id": "20", "seq": "1"])
        await wait("read on") { store.conversations.first { $0.id == "500" }?.peer_read_id == "20" }
        chats[0].name = "renamed"; answers["list"] = nil
        held?.go?(["conversations": chats.map { json($0) }])
        await wait("the older list") { store.conversations.first { $0.id == "500" }?.name == "renamed" }
        XCTAssertEqual(store.conversations.first { $0.id == "500" }?.peer_read_id, "20")
    }

    /// The first page failed: the chat is still loading, and does not say that there is nothing in it.
    func testAChatWhosePageFailedIsNotAnEmptyOne() async {
        let store = await opened()
        XCTAssertFalse(store.nothingLoaded)
        answers["messages"] = { _ in ScriptedServer.Refusal(code: 503) }
        store.open(store.conversations.first { $0.id == "501" }!)
        await wait("the page failed") { store.nothingLoaded }
        XCTAssertTrue(store.messages.isEmpty)
        answers["messages"] = nil
        store.refresh(); await wait("read") { store.historyFresh && !store.loading }
        XCTAssertFalse(store.nothingLoaded); XCTAssertTrue(store.messages.isEmpty, "there is nothing in it")
    }

    // MARK: Jumps

    func testALoadedMessageIsGoneToWithoutTheServerAndWithoutAConnection() async {
        let store = await opened()
        store.jump(to: "12"); await wait("there") { store.highlight == "12" }
        XCTAssertEqual(server.count("messages"), 0)
        XCTAssertFalse(store.jumpBusy)
        server.drop(); await wait("offline") { !store.connected }
        store.jump(to: "14"); await wait("there offline") { store.highlight == "14" }
        XCTAssertEqual(store.error, "")
    }
    /// A far jump still reading history does not pull the list away from where a newer one went.
    func testANewerJumpIsNotTakenAwayByAnEarlierFarOne() async {
        let store = await opened()
        var held: ScriptedServer.Held?
        answers["messages"] = { [unowned self] params in
            if params["cursor"] != nil { held = .init(); return held }
            return self.page(3...3, "500")
        }
        store.jump(to: "3"); await wait("on its way") { held != nil }
        store.jump(to: "13"); await wait("there") { store.highlight == "13" }
        held?.go?(page(1...10, "500")); await wait("read") { store.messages.count == 20 && !store.jumpBusy }
        XCTAssertEqual(store.highlight, "13")
    }

    // MARK: Steps

    func testASecondDeletionIsSentWhileTheFirstOneWaits() async {
        let store = await opened()
        var held: [ScriptedServer.Held] = []
        answers["delete"] = { _ in let one = ScriptedServer.Held(); held.append(one); return one }
        store.delete("17", forEveryone: true); store.delete("18", forEveryone: true); store.delete("18", forEveryone: true)
        await wait("both went, each once") { held.count == 2 }
        await pause(0.05); XCTAssertEqual(held.count, 2)
        store.send("слова"); await wait("nor does a message wait for them") { self.server.count("send") == 1 }
        rows.removeAll { ["17", "18"].contains($0.id) }
        held.forEach { $0.go?([String: Any]()) }
        await wait("gone") { !store.actionBusy }
        XCTAssertNil(text(store, "17")); XCTAssertNil(text(store, "18"))
    }
    func testAnEditAndADeletionOfOneMessageGoInTheirOrder() async {
        let store = await opened()
        var held: ScriptedServer.Held?
        answers["edit"] = { _ in held = .init(); return held }
        answers["delete"] = { [unowned self] _ in self.rows.removeAll { $0.id == "17" }; return [String: Any]() }
        edit(store, "17", "правка"); await wait("the edit") { held != nil }
        store.delete("17", forEveryone: true); await pause(0.05)
        XCTAssertEqual(server.count("delete"), 0)
        held?.go?([String: Any]())
        await wait("then the deletion") { self.server.count("delete") == 1 && self.text(store, "17") == nil }
    }

    // MARK: Edits

    func testAnEditShowsAtOnceAndIsNotKeptBeforeItsAnswer() async {
        let disk = MemoryHistoryStorage(), store = await opened(history: disk)
        var held: ScriptedServer.Held?
        answers["edit"] = { _ in held = .init(); return held }
        edit(store, "17", "правка")
        XCTAssertEqual(text(store, "17"), "правка"); XCTAssertNil(store.editing)
        // Whatever comes meanwhile does not take it back.
        store.messages = rows
        XCTAssertEqual(text(store, "17"), "правка")
        await wait("asked") { held != nil }; await pause(0.05); await store.history.flush()
        XCTAssertEqual(store.history.messages("500").first { $0.id == "17" }?.text, "m17", "the cache has the server's words")
        rows[6].text = "правка"; held?.go?([String: Any]())
        await wait("kept once it is made") { store.history.messages("500").first { $0.id == "17" }?.text == "правка" }
        XCTAssertEqual(text(store, "17"), "правка")
    }
    func testARefusedEditGivesTheOldWordsBackToTheChatAndTheNewOnesToTheField() async {
        let store = await opened()
        answers["edit"] = { _ in ScriptedServer.Refusal(code: 403) }
        edit(store, "17", "правка"); await wait("refused") { store.editing != nil }
        XCTAssertEqual(text(store, "17"), "m17")
        XCTAssertEqual(store.editText, "правка"); XCTAssertEqual(store.editing?.id, "17"); XCTAssertEqual(store.error, "refused")
        // Something else is being written: it stays.
        store.cancelComposer(); edit(store, "18", "ещё"); store.draft("новое"); await wait("refused again") { self.text(store, "18") == "m18" }
        XCTAssertNil(store.editing); XCTAssertEqual(store.drafts["500"], "новое")
    }
    func testARefusedEditDoesNotTakeBackANewerOne() async {
        let store = await opened()
        var held: [ScriptedServer.Held] = [], first: ScriptedServer.Held?
        answers["edit"] = { _ in let one = ScriptedServer.Held(); if first == nil { first = one } else { held.append(one) }; return one }
        edit(store, "17", "раз"); await wait("the first went") { first != nil }
        edit(store, "17", "два"); first?.go?(ScriptedServer.Refusal(code: 403))
        await wait("the second went") { held.count == 1 }
        XCTAssertEqual(text(store, "17"), "два"); XCTAssertNil(store.editing)
        rows[6].text = "два"; held[0].go?([String: Any]()); await pause(0.1)
        XCTAssertEqual(text(store, "17"), "два")
    }
    /// No answer came: the edit is not sent again, the message is read.
    func testAnEditWithoutAnAnswerIsReadInsteadOfSentAgain() async {
        let store = await opened()
        store.resendPauses = [0.05]; store.wishLookPause = 0.05
        answers["edit"] = { [unowned self] _ in self.rows[6].text = "правка"; return ScriptedServer.Refusal(code: 504) }
        edit(store, "17", "правка"); await wait("answered") { store.wishes.isEmpty }
        XCTAssertEqual(text(store, "17"), "правка"); XCTAssertNil(store.editing); XCTAssertEqual(server.count("edit"), 1)
        answers["edit"] = { _ in ScriptedServer.Refusal(code: 504) }
        edit(store, "18", "ещё"); await wait("not made") { store.wishes.isEmpty }
        XCTAssertEqual(text(store, "18"), "m18"); XCTAssertEqual(store.editText, "ещё"); XCTAssertEqual(server.count("edit"), 2)
    }

    /// Refused after the person left the chat, or while something else is written there: the words wait for that message.
    func testTheWordsOfARefusedEditAreOfferedWhenItIsEditedAgain() async {
        let store = await opened()
        answers["edit"] = { _ in nil }
        edit(store, "17", "правка"); await wait("asked") { self.server.count("edit") == 1 }
        await open(store, "501", shows: 0)
        server.push(["id": server.log.last { $0.op == "edit" }!.params["id"] as! Int, "ok": false, "code": 403, "message": "refused"])
        await wait("said") { !store.error.isEmpty }
        XCTAssertTrue(store.error.hasPrefix("chat500: "), "another chat is open: the error names its own")
        XCTAssertNil(store.editing); XCTAssertEqual(store.editText, "")
        await pause(0.1); XCTAssertFalse(store.error.isEmpty, "the pass that follows does not take it away")

        await open(store, "500", shows: 10)
        XCTAssertEqual(store.error, "")
        XCTAssertEqual(text(store, "17"), "m17")
        store.edit(store.messages.first { $0.id == "17" }!)
        XCTAssertEqual(store.editText, "правка"); XCTAssertEqual(store.editing?.text, "правка")
        XCTAssertEqual(text(store, "17"), "m17")
        // Given up by the person, they are gone.
        store.cancelComposer(); store.edit(store.messages.first { $0.id == "17" }!)
        XCTAssertEqual(store.editText, "m17")
        store.cancelComposer()

        answers["edit"] = { _ in ScriptedServer.Refusal(code: 403) }
        edit(store, "18", "ещё"); store.draft("новое"); await wait("refused") { !store.editsKept.isEmpty }
        XCTAssertNil(store.editing); XCTAssertEqual(store.drafts["500"], "новое"); XCTAssertEqual(store.error, "refused")
        store.edit(store.messages.first { $0.id == "18" }!)
        XCTAssertEqual(store.editText, "ещё")
        store.teardown(); XCTAssertTrue(store.editsKept.isEmpty)
    }
    func testASecondTapOnSendDoesNotSendTheEditedWordsAsAMessage() async {
        let store = await opened()
        answers["send"] = { [unowned self] params in
            ["message": self.json(self.message(100 + self.server.count("send"), "500", params["text"] as? String, from: "1", key: params["client_message_id"] as? String))]
        }
        func sent(_ words: String) -> Bool { server.log.contains { $0.op == "send" && $0.params["text"] as? String == words } }
        edit(store, "17", "правка")
        XCTAssertFalse(store.send("правка")); XCTAssertFalse(store.send(" правка\n"))
        // Nor does the field, not drawn again yet, leave them as the chat's draft.
        store.draft("правка"); XCTAssertEqual(store.drafts["500"] ?? "", "")
        await pause(0.1); XCTAssertEqual(server.count("send"), 0); XCTAssertEqual(server.count("edit"), 1)
        XCTAssertTrue(store.send("другое")); await wait("another message goes") { sent("другое") }
        await wait("the same words, later") { store.editLeft == nil }
        XCTAssertTrue(store.send("правка")); await wait("are a message") { sent("правка") }
    }

    // MARK: Pins and votes

    func testTwoRefusedPinsLeaveNeither() async {
        let store = await opened()
        answers["pin_message"] = { _ in ScriptedServer.Refusal(code: 403) }
        store.pin("17"); store.pin("18")
        XCTAssertEqual(store.pins.map(\.id), ["18", "17"]); XCTAssertEqual(store.selected?.pinned_count, 2)
        await wait("both refused") { store.pinsGoing.isEmpty }
        XCTAssertTrue(store.pins.isEmpty); XCTAssertNil(store.selected?.pinned); XCTAssertTrue(store.rowWishes.isEmpty)
        XCTAssertEqual(server.count("pin_message"), 2)
    }
    func testARefusedPinLeavesTheOneTakenBeforeIt() async {
        let store = await opened()
        answers["pinned_messages"] = { [unowned self] _ in ["messages": [self.json(self.rows[6])]] }
        answers["pin_message"] = { [unowned self] params in
            guard params["message_id"] as? String == "17" else { return ScriptedServer.Refusal(code: 403) }
            self.chats[0].pinned = PinnedMessage(id: "17", text: "m17"); self.chats[0].pinned_count = 1
            return [String: Any]()
        }
        store.pin("17"); store.pin("18")
        await wait("answered") { store.pinsGoing.isEmpty }
        XCTAssertEqual(store.pins.map(\.id), ["17"]); XCTAssertEqual(store.selected?.pinned?.id, "17"); XCTAssertEqual(store.selected?.pinned_count, 1)
    }

    func testARefusedPinGoesBack() async {
        let store = await opened()
        var held: ScriptedServer.Held?
        answers["pin_message"] = { _ in held = .init(); return held }
        store.pin("17")
        XCTAssertTrue(store.isPinned("17")); XCTAssertEqual(store.selected?.pinned?.id, "17")
        await wait("asked") { held != nil }
        store.conversations(chats)
        XCTAssertTrue(store.isPinned("17"), "a list from before it changes nothing")
        answers["pinned_messages"] = { [unowned self] _ in ["messages": [self.json(self.rows[6])]] }
        chats[0].pinned = PinnedMessage(id: "17", text: "m17"); chats[0].pinned_count = 1
        held?.go?([String: Any]()); await wait("read again") { self.server.count("pinned_messages") > 0 }
        await pause(0.1); XCTAssertTrue(store.isPinned("17"))

        answers["pin_message"] = { _ in ScriptedServer.Refusal(code: 403) }
        store.pin("18"); XCTAssertTrue(store.isPinned("18"))
        await wait("taken back") { !store.isPinned("18") }
        XCTAssertTrue(store.isPinned("17")); XCTAssertEqual(store.selected?.pinned?.id, "17")
        XCTAssertEqual(store.error, "refused")
    }
    func testMyVoteIsMarkedAtOnceAndTheSharesComeFromTheServer() async {
        serve()
        rows[9].poll = Poll(id: "p", question: "?", options: [Poll.Option(text: "a"), Poll.Option(text: "b")])
        let store = await connected(); await open(store, "500", shows: 10)
        var held: ScriptedServer.Held?
        answers["vote_poll"] = { _ in held = .init(); return held }
        var poll: Poll? { store.messages.last?.poll }
        store.vote("20", options: [1])
        XCTAssertEqual(poll?.options.map(\.chosen), [false, true]); XCTAssertEqual(poll?.voted, false); XCTAssertEqual(poll?.results_visible, false)
        await wait("asked") { held != nil }
        var counted = rows[9]; counted.poll?.options[1] = Poll.Option(text: "b", voters: 1, chosen: true)
        counted.poll?.voted = true; counted.poll?.results_visible = true; counted.poll?.total_voters = 1
        held?.go?(["message": json(counted)]); await wait("counted") { poll?.voted == true }
        XCTAssertEqual(poll?.percents, [0, 100])
        answers["vote_poll"] = { _ in ScriptedServer.Refusal(code: 409) }
        store.vote("20", options: [0]); XCTAssertEqual(poll?.options.map(\.chosen), [true, false])
        await wait("taken back") { poll?.options.map(\.chosen) == [false, true] }
    }

    // MARK: Rows

    func testARowChangesAtOnceAndGoesBackWhenRefused() async {
        serve()
        chats[1].is_request = true
        let store = await connected()
        func row(_ id: String) -> Conversation? { store.conversations.first { $0.id == id } }
        var held: ScriptedServer.Held?
        answers["mute"] = { _ in held = .init(); return held }
        let mute = Task { try await store.setPreference("mute", conversation: "500", true) }
        await wait("muted") { row("500")?.is_muted == true && held != nil }
        store.conversations(chats)
        XCTAssertEqual(row("500")?.is_muted, true, "a list from before it changes nothing")
        chats[0].is_muted = true
        held?.go?([String: Any]()); try? await mute.value
        XCTAssertEqual(row("500")?.is_muted, true); XCTAssertTrue(store.rowWishes.isEmpty)

        for op in ["pin", "block", "request_accept"] { answers[op] = { _ in ScriptedServer.Refusal(code: 403) } }
        do { try await store.setPreference("pin", conversation: "500", true); XCTFail("refused") } catch {}
        do { try await store.setBlocked("9500", true); XCTFail("refused") } catch {}
        do { try await store.acceptRequest("501"); XCTFail("refused") } catch {}
        XCTAssertNotEqual(row("500")?.is_pinned, true); XCTAssertEqual(row("500")?.blocked, false); XCTAssertEqual(row("501")?.isRequest, true)
    }
    /// Closed before the answers, the app does not open with changes nobody confirmed.
    func testWhatIsNotAnsweredForIsNotKeptOfARow() async {
        let disk = MemoryHistoryStorage(), store = await opened(history: disk)
        for op in ["mute", "block", "pin_message"] { answers[op] = { _ in nil } }
        Task { try? await store.setPreference("mute", conversation: "500", true) }
        Task { try? await store.setBlocked("9500", true) }
        store.pin("17")
        await wait("shown") { store.selected?.is_muted == true && store.selected?.blocked == true && store.selected?.pinned?.id == "17" }
        await pause(0.05); await store.history.flush()
        let kept = store.history.conversations.first { $0.id == "500" }
        XCTAssertNotNil(kept)
        XCTAssertNotEqual(kept?.is_muted, true); XCTAssertEqual(kept?.blocked, false); XCTAssertNil(kept?.pinned); XCTAssertNil(kept?.pinned_count)
    }
    /// A list that came with the wished value and then a refusal: the row ends as the server has it.
    func testARefusedChangeEndsWithWhatTheServerHas() async {
        let store = await opened()
        answers["mute"] = { [unowned self] _ in self.chats[0].is_muted = true; return ScriptedServer.Refusal(code: 403) }
        do { try await store.setPreference("mute", conversation: "500", true); XCTFail("refused") } catch {}
        await wait("read again") { store.selected?.is_muted == true }
    }
    /// Two choices refused one after the other: neither stays, for any of the settings.
    func testRefusedPrivacyChoicesGoBackToWhatTheServerHas() async {
        server.features += ["calls", "contacts", "message_privacy"]
        serve()
        answers["call_privacy"] = { _ in ["who_can_call": "everyone"] }
        let store = await connected()
        await store.loadCallPrivacy(); XCTAssertEqual(store.callPrivacy, "everyone")
        answers["call_privacy"] = { _ in ScriptedServer.Refusal(code: 403) }
        store.setCallPrivacy("contacts"); store.setCallPrivacy("nobody")
        XCTAssertEqual(store.callPrivacy, "nobody")
        await wait("both refused") { store.privacyGoing.isEmpty }
        XCTAssertEqual(store.callPrivacy, "everyone")

        store.groupPrivacy = "everyone"
        var taken = 0
        answers["group_privacy"] = { _ in taken += 1; if taken == 1 { return [String: Any]() }; return ScriptedServer.Refusal(code: 403) }
        store.setGroupPrivacy("contacts"); store.setGroupPrivacy("everyone")
        await wait("the second refused") { store.privacyGoing.isEmpty }
        XCTAssertEqual(store.groupPrivacy, "contacts", "the first one was taken")
    }
    func testABlockThatFailedIsSaid() async {
        let store = await opened()
        var said: [String] = []
        store.onNotice = { title, _ in said.append(title) }
        answers["block"] = { _ in ScriptedServer.Refusal(code: 500) }
        store.block(); await wait("said") { said == [Strings.Store.blockFailed] }
        XCTAssertEqual(store.selected?.blocked, false)
    }
    func testAPersonIHaveAChatWithOpensWithoutARequest() async {
        serve()
        let store = await connected()
        server.drop(); await wait("offline") { !store.connected }
        store.create(person: Person(id: "9501", name: "Аня"))
        XCTAssertEqual(store.selected?.id, "501"); XCTAssertEqual(server.count("create"), 0)
    }

    // MARK: Search and folders

    func testOneSearchDoesNotWaitForTheOther() async {
        serve()
        let store = await connected()
        var held: ScriptedServer.Held?
        answers["search"] = { _ in held = .init(); return held }
        answers["search_all"] = { [unowned self] _ in
            ["messages": [self.json(ChatListHit(id: "11", conversation_id: "500", sender_id: "2", text: "m11", created_at: 11)),
                          self.json(ChatListHit(id: "12", conversation_id: "500", sender_id: "2", text: "m12", created_at: 12))], "next_cursor": ""]
        }
        store.setListQuery("m1"); await wait("the messages first") { store.listHits.map(\.id) == ["12", "11"] }
        XCTAssertTrue(store.listBusy)
        await wait("both were asked") { held != nil }
        held?.go?(["users": [json(Person(id: "7", name: "m1"))]]); await wait("then the people") { !store.listBusy }
        XCTAssertEqual(store.listPeople.map(\.id), ["7"])
        answers["search"] = { _ in ScriptedServer.Refusal(code: 500) }
        store.setListQuery("m11"); await wait("one failed") { !store.listBusy }
        XCTAssertEqual(store.listHits.count, 2); XCTAssertEqual(store.listError, "refused")
    }
    func testTheFoldersAreShownFromTheCacheUntilTheServerListsThem() async throws {
        serve()
        let folder = ChatFolder(id: "1", name: "Учёба", conversation_ids: ["500"], exclude_muted: false, exclude_read: false)
        answers["folders"] = { [unowned self] _ in ["folders": [self.json(folder)]] }
        let disk = MemoryHistoryStorage(), first = await connected(history: disk)
        await wait("listed") { first.folders == [folder] }; await pause(0.05); await first.history.flush()
        first.teardown()
        server.networkGone = true
        let second = await make(history: disk)
        XCTAssertEqual(second.folders, [folder])
        second.teardown()
        // A cache from before the folders is read as it was.
        let old = try XCTUnwrap(HistoryCache.encode(.empty(account)))
        XCTAssertFalse(old.contains("folders"))
        XCTAssertNil(try JSONDecoder().decode(HistorySnapshot.self, from: Data(old.utf8)).folders)
        server.networkGone = false; answers["folders"] = { _ in ["folders": [Any]()] }
        let third = await connected(history: disk); await wait("replaced") { third.folders.isEmpty }
    }
}

/// A vote in a protected chat goes as my whole sealed set: one that did not reach the server is not my newest.
@MainActor final class SealedVoteTests: ScriptedChatCase {
    private var folder: URL!, stand: SealedStand!, keys: [String: AccountKey] = [:], alice: SealedChats!, bob: SealedChats!, group = Data()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("sealed-vote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        stand = SealedStand(); keys = [:]
        alice = try stand.engine("alice", 1, in: folder, keys: &keys)
        bob = try stand.engine("bob", 2, in: folder, keys: &keys)
        group = try await alice.protect(conversation: "7001", peer: "bob")
        await bob.connected()
    }
    override func tearDown() async throws {
        try await super.tearDown()
        try? FileManager.default.removeItem(at: folder)
    }

    func testAVoteWithoutAnAnswerCountsOnlyIfTheServerHasIt() async throws {
        let content = try SealedContent(sentAt: 1_000_000, poll: SealedContent.SealedPoll(question: "Куда?", options: ["Кино", "Парк", "Дом"])).encoded()
        let block = try await bob.seal(.message, conversation: 7001, group: group, peer: "alice", entry: Data("p1".utf8), content: content).block
        var poll = message(9001, "7001", "", key: "p1")
        poll.sealed = SealedBlock(block: block.base64EncodedString(), group_id: group.base64EncodedString(), ring_version: 1, entry_id: "p1")
        var row = chat("7001", last: "9001")
        row.peer_id = "2"; row.mobile_account_id = "bob"; row.e2ee_since = "9000"
        row.generations = [ChatGeneration(group_id: group.base64EncodedString(), from_message_id: "9000")]
        // Whether the server keeps the set, and whether it answers so.
        var keeps = true, answers = true
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(row)
            case "messages": return ["messages": [self.json(poll)], "next_cursor": ""]
            case "react":
                if keeps, let set = params["sealed"] as? [String: String] {
                    poll.sealed_reactions = [SealedReactionRow(user_id: "1", block: set["block"]!, entry_id: set["entry_id"]!, group_id: set["group_id"]!)]
                }
                if answers { return [String: Any]() }
                return ScriptedServer.Refusal(code: 504)
            default: return [String: Any]()
            }
        }
        let store = await phone(alice)
        defer { store.teardown() }
        await open(store, "7001", shows: 1)
        var chosen: [Bool]? { store.messages.first?.poll?.options.map(\.chosen) }
        await wait("the poll opens") { chosen == [false, false, false] }

        store.vote("9001", options: [0]); await wait("taken") { store.votesGoing.isEmpty }
        XCTAssertEqual(chosen, [true, false, false])
        // Taken, but the answer was lost: the vote stays, and nothing is said.
        answers = false
        store.vote("9001", options: [1]); await wait("read") { store.votesGoing.isEmpty }
        XCTAssertEqual(chosen, [false, true, false]); XCTAssertEqual(store.error, "")
        let mine = store.sealedReactionNewest["9001|1"]?.entry
        // Not taken: the vote before it is mine again, also in the next set.
        keeps = false
        store.vote("9001", options: [2]); XCTAssertEqual(chosen, [false, false, true])
        await wait("read again") { store.votesGoing.isEmpty }
        XCTAssertEqual(chosen, [false, true, false]); XCTAssertEqual(store.error, "refused")
        XCTAssertEqual(store.sealedReactionNewest["9001|1"]?.entry, mine)
        await pause(0.1); XCTAssertEqual(chosen, [false, true, false]); XCTAssertEqual(server.count("react"), 3, "nothing is sent again")
    }

    func testAnEmojiThatDidNotReachTheServerTakesNothingWithIt() async throws {
        let content = try SealedContent(sentAt: 1_000_000, text: "привет").encoded()
        let block = try await bob.seal(.message, conversation: 7001, group: group, peer: "alice", entry: Data("m1".utf8), content: content).block
        var said = message(9001, "7001", "", key: "m1")
        said.sealed = SealedBlock(block: block.base64EncodedString(), group_id: group.base64EncodedString(), ring_version: 1, entry_id: "m1")
        var row = chat("7001", last: "9001")
        row.peer_id = "2"; row.mobile_account_id = "bob"; row.e2ee_since = "9000"
        row.generations = [ChatGeneration(group_id: group.base64EncodedString(), from_message_id: "9000")]
        var keeps = true, answers = true
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(row)
            case "messages": return ["messages": [self.json(said)], "next_cursor": ""]
            case "react":
                if keeps, let set = params["sealed"] as? [String: String] {
                    said.sealed_reactions = [SealedReactionRow(user_id: "1", block: set["block"]!, entry_id: set["entry_id"]!, group_id: set["group_id"]!)]
                }
                if answers { return [String: Any]() }
                return ScriptedServer.Refusal(code: 504)
            default: return [String: Any]()
            }
        }
        let store = await phone(alice)
        defer { store.teardown() }
        await open(store, "7001", shows: 1)
        await wait("opened") { store.messages.first?.text == "привет" }
        var mine: Set<String> { Set((store.messages.first?.reactions ?? []).filter(\.me).map(\.emoji)) }

        store.react("9001", emoji: "👍"); await wait("taken") { store.wishes.isEmpty && !store.wishesGoing }
        XCTAssertEqual(mine, ["👍"])
        let first = store.sealedReactionNewest["9001|1"]?.entry
        // Not taken: only the new one goes.
        keeps = false; answers = false; store.resendPauses = [0.05]; store.wishLookPause = 0.05
        store.react("9001", emoji: "🔥"); XCTAssertEqual(mine, ["👍", "🔥"])
        await wait("read") { store.wishes.isEmpty && !store.wishesGoing }
        XCTAssertEqual(mine, ["👍"]); XCTAssertEqual(store.sealedReactionNewest["9001|1"]?.entry, first)
        XCTAssertEqual(store.error, Strings.Store.reactionFailed)
        // Taken, but the answer was lost: both are there.
        keeps = true
        store.react("9001", emoji: "🔥"); await wait("read again") { store.wishes.isEmpty && !store.wishesGoing }
        XCTAssertEqual(mine, ["👍", "🔥"])
        await pause(0.1); XCTAssertEqual(mine, ["👍", "🔥"]); XCTAssertEqual(server.count("react"), 3, "nothing is sent again")
        XCTAssertEqual(store.sealedReactionNewest["9001|1"]?.entry, said.sealed_reactions?.first?.entry_id)
    }

    // MARK: A vote and an emoji of mine on one poll are one set

    /// Bob's poll as the server has it, and what it does with my sets.
    private final class PollStand { var row: Message; var held: ScriptedServer.Held?; var holds = false, fails = false; init(_ row: Message) { self.row = row } }
    private func polled() async throws -> (store: ChatStore, poll: PollStand) {
        let content = try SealedContent(sentAt: 1_000_000, poll: SealedContent.SealedPoll(question: "Куда?", options: ["Кино", "Парк"])).encoded()
        let block = try await bob.seal(.message, conversation: 7001, group: group, peer: "alice", entry: Data("p1".utf8), content: content).block
        var said = message(9001, "7001", "", key: "p1")
        said.sealed = SealedBlock(block: block.base64EncodedString(), group_id: group.base64EncodedString(), ring_version: 1, entry_id: "p1")
        var row = chat("7001", last: "9001")
        row.peer_id = "2"; row.mobile_account_id = "bob"; row.e2ee_since = "9000"
        row.generations = [ChatGeneration(group_id: group.base64EncodedString(), from_message_id: "9000")]
        let poll = PollStand(said), listed = row
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(listed)
            case "messages": return ["messages": [self.json(poll.row)], "next_cursor": ""]
            case "react":
                if poll.fails { return ScriptedServer.Refusal(code: 429) }
                if let set = params["sealed"] as? [String: String] {
                    poll.row.sealed_reactions = [SealedReactionRow(user_id: "1", block: set["block"]!, entry_id: set["entry_id"]!, group_id: set["group_id"]!)]
                }
                if poll.holds { poll.holds = false; let one = ScriptedServer.Held(); poll.held = one; return one }
                return [String: Any]()
            default: return [String: Any]()
            }
        }
        let store = await phone(alice)
        store.resendPauses = [0.1]; store.resendEvery = 0.1...0.1
        await open(store, "7001", shows: 1)
        await wait("the poll opens") { store.messages.first?.poll?.options.count == 2 }
        return (store, poll)
    }
    private func emoji(_ store: ChatStore) -> Set<String> { Set((store.messages.first?.reactions ?? []).filter(\.me).map(\.emoji)) }
    private func chosen(_ store: ChatStore) -> [Bool]? { store.messages.first?.poll?.options.map(\.chosen) }
    /// What the server has of mine now, as my own set says.
    private func kept(_ store: ChatStore, _ poll: PollStand) -> PairxChatCore.SealedContent.Reactions? { poll.row.sealed_reactions?.first.flatMap { store.sealedReactionSets[$0.entry_id] } }

    /// The vote is on its way as the emoji is put: the emoji's set carries the vote.
    func testAnEmojiAfterAVoteKeepsTheVote() async throws {
        let (store, poll) = try await polled()
        defer { store.teardown() }
        poll.holds = true
        store.vote("9001", options: [1]); await wait("the vote went") { poll.held != nil }
        store.react("9001", emoji: "👍"); await pause(0.1)
        XCTAssertEqual(server.count("react"), 1, "one set at a time"); XCTAssertEqual(emoji(store), ["👍"]); XCTAssertEqual(chosen(store), [false, true])
        poll.held?.go?([String: Any]())
        await wait("both") { store.wishes.isEmpty && !store.wishesGoing && store.votesGoing.isEmpty }; await pause(0.1)
        XCTAssertEqual(server.count("react"), 2)
        XCTAssertEqual(kept(store, poll)?.emoji, ["👍"]); XCTAssertEqual(kept(store, poll)?.choices, [1])
        XCTAssertEqual(emoji(store), ["👍"]); XCTAssertEqual(chosen(store), [false, true])
    }
    /// And the other way round: the vote's set carries the emoji.
    func testAVoteAfterAnEmojiKeepsTheEmoji() async throws {
        let (store, poll) = try await polled()
        defer { store.teardown() }
        poll.holds = true
        store.react("9001", emoji: "👍"); await wait("the emoji went") { poll.held != nil }
        store.vote("9001", options: [0]); await pause(0.1)
        XCTAssertEqual(server.count("react"), 1, "one set at a time"); XCTAssertEqual(emoji(store), ["👍"]); XCTAssertEqual(chosen(store), [true, false])
        poll.held?.go?([String: Any]())
        await wait("both") { store.wishes.isEmpty && !store.wishesGoing && store.votesGoing.isEmpty }; await pause(0.1)
        XCTAssertEqual(kept(store, poll)?.emoji, ["👍"]); XCTAssertEqual(kept(store, poll)?.choices, [0])
        XCTAssertEqual(emoji(store), ["👍"]); XCTAssertEqual(chosen(store), [true, false])
    }
    /// An emoji that waits goes by itself: a vote cast before its next try does not take it along, and neither loses the other.
    func testAVoteDoesNotTakeAWaitingEmojiAlong() async throws {
        let (store, poll) = try await polled()
        defer { store.teardown() }
        store.resendPauses = [60]; poll.fails = true
        store.react("9001", emoji: "👍")
        await wait("asked in vain") { self.server.count("react") == 1 && !store.wishesGoing }
        poll.fails = false
        store.vote("9001", options: [1]); await wait("the vote") { store.votesGoing.isEmpty }
        XCTAssertEqual(server.count("react"), 2)
        XCTAssertEqual(kept(store, poll)?.emoji, []); XCTAssertEqual(kept(store, poll)?.choices, [1])
        XCTAssertEqual(emoji(store), ["👍"], "it is still wanted"); XCTAssertEqual(chosen(store), [false, true])
        store.sendWishes(anew: true)
        await wait("the emoji") { store.wishes.isEmpty && !store.wishesGoing }; await pause(0.1)
        XCTAssertEqual(server.count("react"), 3)
        XCTAssertEqual(kept(store, poll)?.emoji, ["👍"]); XCTAssertEqual(kept(store, poll)?.choices, [1])
        XCTAssertEqual(emoji(store), ["👍"]); XCTAssertEqual(chosen(store), [false, true])
    }
}

private extension ScriptedChatCase {
    /// Alice's phone, connected: the engine's account is the store's.
    func phone(_ alice: SealedChats, outbox: OutboxStorage = MemoryOutboxStorage(), kept: HistoryStorage = MemoryHistoryStorage(),
               history: HistoryStorage = MemoryHistoryStorage(), keys: Bool = true) async -> ChatStore {
        var dependencies = ChatStore.Dependencies(session: ScriptedSession(), transports: server, outbox: Outbox(storage: outbox),
                                                  history: HistoryCache(account: "alice", storage: history), media: nil)
        dependencies.protectedChats = kept
        let store = ChatStore(account: "alice", demo: nil, dependencies: dependencies, requestTimeout: 2)
        (store.client as? ChatClient)?.delay = { (_: Int) in 0.02 }
        store.sealedBackfillAllowed = { false }
        store.setActive(true); await store.start()
        if keys { store.useSealed(alice) }
        await wait("the first list") { store.connected && !store.conversations.isEmpty && !store.loading }
        return store
    }
}

/// A group just made turns protected behind its open chat: what is written there at once waits until that is settled.
@MainActor final class NewGroupTests: ScriptedChatCase {
    private var folder: URL!, stand: SealedStand!, keys: [String: AccountKey] = [:], alice: SealedChats!, bob: SealedChats!
    private var made = false, gone = false, pauses: [TimeInterval] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("new-group-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        stand = SealedStand(); keys = [:]; made = false; gone = false
        pauses = ChatStore.settlingPauses; ChatStore.settlingPauses = [0.02, 0.05]
        alice = try stand.engine("alice", 1, in: folder, keys: &keys)
        bob = try stand.engine("bob", 2, in: folder, keys: &keys)
        await bob.connected()
        server.features += ["e2ee_dm"]
    }
    override func tearDown() async throws {
        ChatStore.settlingPauses = pauses
        try await super.tearDown()
        try? FileManager.default.removeItem(at: folder)
    }

    private func row() -> Conversation {
        var row = chat("7100", group: true, last: "8000")
        // As the server: protected once a device began its group.
        if let group = stand.lock.withLock({ stand.chats["7100"] }) {
            row.e2ee_since = "8000"; row.generations = [ChatGeneration(group_id: group.base64EncodedString(), from_message_id: "8000")]
        }
        return row
    }
    private func serve() {
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.made && !self.gone ? self.list(self.chat("500"), self.row()) : self.list(self.chat("500"))
            case "messages": return ["messages": [Any](), "next_cursor": ""]
            case "group_create": self.made = true; return ["conversation": self.json(self.row()), "refused": [Any]()] as [String: Any]
            case "group_info":
                return ["id": "7100", "title": "Друзья", "about": "", "member_count": 2, "role": "owner", "rights": 255, "member_rights": 1, "history_visible": true] as [String: Any]
            case "group_members":
                if self.gone { return ScriptedServer.Refusal(code: 404) }
                let people = [("1", "alice", "owner"), ("2", "bob", "member")].map { id, account, role in
                    ChatGroupMember(id: id, name: account, mobile_account_id: account, role: role, admin_rights: 0, appointed_by_me: false, username: nil)
                }
                return ["members": people.map { self.json($0) }, "count": 2] as [String: Any]
            case "send":
                return ["message": self.json(self.message(8000 + self.server.count("send"), "7100", params["text"] as? String, from: "1", key: params["client_message_id"] as? String))]
            default: return [String: Any]()
            }
        }
    }
    /// The group made, and a message written into it at once: it is in the chat, and nothing of it has left.
    private func written(outbox: OutboxStorage = MemoryOutboxStorage(), kept: HistoryStorage = MemoryHistoryStorage()) async throws -> ChatStore {
        serve()
        let store = await phone(alice, outbox: outbox, kept: kept)
        try await store.createGroup(title: "Друзья", members: ["2"])
        XCTAssertEqual(store.selected?.id, "7100"); XCTAssertTrue(store.groupSettles("7100"))
        XCTAssertTrue(store.send("привет"))
        await wait("in the chat") { store.pending.first?.text == "привет" }
        XCTAssertEqual(store.pending.first?.status, .sending)
        return store
    }
    private var sent: [String: Any]? { server.log.first { $0.op == "send" }?.params }

    func testWhatIsWrittenAtOnceGoesSealedIntoAGroupThatTurnsProtected() async throws {
        stand.fail("alice-1", "start", .after { try? await Task.sleep(nanoseconds: 300_000_000) })
        let store = try await written()
        defer { store.teardown() }
        await pause(0.1)
        XCTAssertEqual(server.count("send"), 0); XCTAssertTrue(store.groupSettles("7100"))
        await wait("gone") { store.pending.isEmpty && self.sent != nil }
        XCTAssertNotNil(sent?["sealed"]); XCTAssertEqual(store.selected?.isProtected, true); XCTAssertEqual(server.count("send"), 1)
        XCTAssertFalse(server.log.contains { "\($0.params)".contains("привет") }, "its words went nowhere")

        // What the server was to forward goes as this device's own sealed copy.
        store.protectedChats.settle("7100", SettlingGroup(chosen: ["2"]))
        store.keepForwards("f1", [message(400, "500", "чужое")], to: store.selected!)
        store.protectedChats.settle("7100", nil)
        let forward = try await store.settled(PendingMessage(key: "f1", conversation: "7100", text: "", forward_message_id: "400", status: .sending))
        XCTAssertNil(forward.forward_message_id); XCTAssertEqual(forward.forwards?.map(\.key), ["f1"]); XCTAssertNotNil(forward.forwards?.first?.content)
    }
    func testAGroupThatStaysOpenLetsItGo() async throws {
        // Bob's app is too old to be in one.
        stand.unready = ["bob": .outdated]
        let store = try await written()
        defer { store.teardown() }
        await wait("gone") { self.sent != nil && store.pending.isEmpty }
        XCTAssertEqual(sent?["text"] as? String, "привет"); XCTAssertNil(sent?["sealed"]); XCTAssertFalse(store.groupSettles("7100"))
        XCTAssertEqual(store.selected?.isProtected, false)
    }
    /// The server refuses to have Bob in it, and says so.
    func testARefusedProtectionLetsItGo() async throws {
        stand.unwelcome = ["bob"]
        let store = try await written()
        defer { store.teardown() }
        await wait("gone") { self.sent != nil && store.pending.isEmpty }
        XCTAssertEqual(sent?["text"] as? String, "привет"); XCTAssertFalse(store.groupSettles("7100"))
    }
    /// However often it fails nothing goes open; once it works, all goes sealed, into the one group made at first.
    func testAProtectionThatFailsIsTriedAgain() async throws {
        lose("start")
        let store = try await written()
        defer { store.teardown() }
        await wait("several tries") { self.tries > 4 }
        XCTAssertEqual(server.count("send"), 0); XCTAssertTrue(store.groupSettles("7100")); XCTAssertEqual(store.pending.first?.status, .sending)
        XCTAssertTrue(store.canCancelUpload(store.pending[0].key), "it can be taken back")
        stand.lock.withLock { stand.faults = [:] }
        await wait("gone") { self.sent != nil && store.pending.isEmpty }
        XCTAssertNotNil(sent?["sealed"]); XCTAssertEqual(groupsMade, 1); XCTAssertEqual(server.count("send"), 1)
        XCTAssertFalse(server.log.contains { "\($0.params)".contains("привет") }, "its words went nowhere")
    }
    /// Who is in it is not known: that opens nothing either.
    func testAPlanThatFailsIsTriedAgain() async throws {
        serve()
        let answers = server.answer
        var fails = true
        let store = await phone(alice)
        defer { store.teardown() }
        server.answer = { op, params in op == "group_members" && fails ? ScriptedServer.Refusal(code: 503) : answers(op, params) }
        try await store.createGroup(title: "Друзья", members: ["2"])
        XCTAssertTrue(store.send("привет"))
        await wait("several tries") { self.server.count("group_members") > 4 }
        XCTAssertEqual(server.count("send"), 0); XCTAssertTrue(store.groupSettles("7100"))
        fails = false
        await wait("gone") { self.sent != nil && store.pending.isEmpty }
        XCTAssertNotNil(sent?["sealed"]); XCTAssertEqual(groupsMade, 1)
    }
    /// The app was closed before it was settled: the next start holds what waits, and goes on with the same group.
    func testARestartStillSealsIt() async throws {
        lose("start")
        let outbox = MemoryOutboxStorage(), kept = MemoryHistoryStorage()
        let first = try await written(outbox: outbox, kept: kept)
        await wait("a try") { self.tries > 0 }
        await wait("on the disk") { (try? outbox.list().count) == 1 }
        first.teardown()
        XCTAssertEqual(ProtectedChats(account: "alice", storage: kept).settling["7100"]?.chosen, ["2"])

        let store = await phone(alice, outbox: outbox, kept: kept)
        defer { store.teardown() }
        let before = tries
        await wait("tried again") { self.tries > before + 1 }
        XCTAssertEqual(server.count("send"), 0); XCTAssertEqual(store.pending.map(\.text), ["привет"])
        stand.lock.withLock { stand.faults = [:] }
        await wait("gone") { self.sent != nil && store.pending.isEmpty }
        XCTAssertNotNil(sent?["sealed"]); XCTAssertEqual(groupsMade, 1); XCTAssertEqual(server.count("send"), 1)
        XCTAssertTrue(ProtectedChats(account: "alice", storage: kept).settling.isEmpty)
    }
    /// Deleted from another device before it was settled: what waited for it fails, and the next start does not send it.
    func testWhatWaitsForAGroupThatIsGoneFails() async throws {
        lose("start")
        let outbox = MemoryOutboxStorage()
        let store = try await written(outbox: outbox)
        defer { store.teardown() }
        await wait("a try") { self.tries > 0 && store.conversations.contains { $0.id == "7100" } }
        gone = true
        await wait("failed") { store.pending.first?.status == .failed }
        XCTAssertEqual(store.pending.first?.error, Strings.Error.chatUnavailable); XCTAssertFalse(store.groupSettles("7100"))
        await wait("off the disk") { (try? outbox.list().isEmpty) == true }
        XCTAssertEqual(server.count("send"), 0)
    }
    /// «Выйти» before it was settled: what was written waits for the next sign-in, and so does the hold; nothing else stays.
    func testSigningOutKeepsTheHold() async throws {
        lose("start")
        let outbox = MemoryOutboxStorage(), kept = MemoryHistoryStorage()
        let first = try await written(outbox: outbox, kept: kept)
        await wait("a try") { self.tries > 0 }
        await wait("on the disk") { (try? outbox.list().count) == 1 }
        first.teardown()
        XCTAssertNotNil(ProtectedChats(account: "alice", storage: kept).settling["7100"]?.group)
        LocalData.signOut(account: "alice", history: kept, temporary: false)
        XCTAssertEqual(ProtectedChats(account: "alice", storage: kept).settling, ["7100": SettlingGroup(chosen: ["2"])])

        // The keys are not here yet, nor is it said that they come: it waits all the same.
        let store = await phone(alice, outbox: outbox, kept: kept, keys: false)
        defer { store.teardown() }
        store.sealedMayCome = { false }
        await pause(0.3)
        XCTAssertEqual(server.count("send"), 0); XCTAssertTrue(store.groupSettles("7100"))
        stand.lock.withLock { stand.faults = [:] }
        store.useSealed(alice)
        await wait("gone") { self.sent != nil && store.pending.isEmpty }
        XCTAssertNotNil(sent?["sealed"]); XCTAssertEqual(server.count("send"), 1)
        LocalData.erase(account: "alice", documents: folder, history: kept)
        XCTAssertTrue(kept.rows.isEmpty)
    }
    /// The server made the group and its answer was lost: the group is held as soon as it is listed, through a restart too,
    /// and the same request, sent again, tells which it is.
    func testAGroupWhoseAnswerWasLostIsHeldAndAskedForAgain() async throws {
        serve()
        let answers = server.answer
        var lost = true
        server.answer = { op, params in
            let answer = answers(op, params)
            if op == "group_create", lost { return ScriptedServer.Refusal(code: 504) }
            return answer
        }
        let outbox = MemoryOutboxStorage(), kept = MemoryHistoryStorage()
        let first = await phone(alice, outbox: outbox, kept: kept)
        do { try await first.createGroup(title: "Друзья", members: ["2"]); XCTFail("it had no answer") } catch {}
        first.refresh()
        await wait("listed") { first.conversations.contains { $0.id == "7100" } }
        XCTAssertTrue(first.groupSettles("7100")); XCTAssertFalse(first.groupSettles("500"))
        first.open(id: "7100")
        XCTAssertTrue(first.send("привет"))
        await wait("on the disk") { (try? outbox.list().count) == 1 }
        first.teardown()

        let store = await phone(alice, outbox: outbox, kept: kept)
        defer { store.teardown() }
        let asked = server.count("group_create")
        await wait("asked again") { self.server.count("group_create") > asked + 1 }
        XCTAssertEqual(server.count("send"), 0); XCTAssertTrue(store.groupSettles("7100"))
        lost = false
        await wait("gone") { self.sent != nil && store.pending.isEmpty }
        XCTAssertNotNil(sent?["sealed"]); XCTAssertEqual(server.count("send"), 1)
        XCTAssertEqual(Set(server.log.filter { $0.op == "group_create" }.compactMap { $0.params["client_request_id"] as? String }).count, 1, "one request")
        XCTAssertTrue(store.protectedChats.creating.isEmpty)
    }
    /// The person's second try is the same request too; a refusal leaves nothing to ask for.
    func testTheSecondTapIsTheSameRequest() async throws {
        serve()
        let answers = server.answer
        var code: Int? = 504
        server.answer = { op, params in
            if op == "group_create", let code { return ScriptedServer.Refusal(code: code) }
            return answers(op, params)
        }
        ChatStore.settlingPauses = [30]
        let store = await phone(alice)
        defer { store.teardown() }
        do { try await store.createGroup(title: "Друзья", members: ["2"]); XCTFail("it had no answer") } catch {}
        code = nil
        try await store.createGroup(title: "Друзья", members: ["2"])
        XCTAssertEqual(Set(server.log.filter { $0.op == "group_create" }.compactMap { $0.params["client_request_id"] as? String }).count, 1)
        XCTAssertTrue(store.protectedChats.creating.isEmpty)
        code = 403
        do { try await store.createGroup(title: "Лаба", members: ["2"]); XCTFail("it was refused") } catch {}
        XCTAssertTrue(store.protectedChats.creating.isEmpty)
    }
    /// The keys are still being checked: it is held; confirmed, the device protects it.
    func testAGroupMadeWhileTheKeysAreCheckedIsHeld() async throws {
        for confirmed in [true, false] {
            made = false; server.log = []
            serve()
            let store = await phone(alice, keys: false)
            defer { store.teardown() }
            var state: Bool? = true
            store.sealedMayCome = { state }
            try await store.createGroup(title: "Друзья", members: ["2"])
            XCTAssertTrue(store.groupSettles("7100"))
            XCTAssertTrue(store.send("привет"))
            await pause(0.3)
            XCTAssertEqual(server.count("send"), 0)
            if confirmed { store.useSealed(alice) } else { state = false }
            await wait("gone") { self.sent != nil && store.pending.isEmpty }
            XCTAssertEqual(sent?["sealed"] != nil, confirmed)
            stand.lock.withLock { stand.chats = [:] }
        }
        // Known not to be confirmed, it holds nothing.
        made = false
        let store = await phone(alice, keys: false)
        defer { store.teardown() }
        store.sealedMayCome = { false }
        try await store.createGroup(title: "Друзья", members: ["2"])
        XCTAssertFalse(store.groupSettles("7100"))
    }
    /// The keys went away in the middle: that is not the server's word that the group stays open.
    func testKeysThatAreGoneOpenNothing() async throws {
        lose("start")
        let store = try await written()
        defer { store.teardown() }
        await wait("a try") { self.tries > 0 }
        store.useSealed(nil)
        for work in [{ try await store.protectGroup("7100", people: []) }, { _ = try await store.groupProtectionPlan("7100") }] as [@MainActor () async throws -> Void] {
            do { try await work(); XCTFail("without keys") } catch { XCTAssertNotEqual((error as? ChatError)?.reason, "e2ee_not_started") }
        }
        await pause(0.3)
        XCTAssertEqual(server.count("send"), 0); XCTAssertTrue(store.groupSettles("7100"))
    }
    /// A key package that is none: Bob cannot be in it, whatever the directory says.
    func testAKeyPackageNobodyTakesLetsItGo() async throws {
        stand.unready = [:]; stand.unfit = ["bob"]
        let store = try await written()
        defer { store.teardown() }
        await wait("gone") { self.sent != nil && store.pending.isEmpty }
        XCTAssertEqual(sent?["text"] as? String, "привет"); XCTAssertFalse(store.groupSettles("7100"))
    }
    private func lose(_ op: String) { for _ in 0..<500 { stand.fail("alice-1", op, .lostRequest) } }
    private var tries: Int { stand.lock.withLock { stand.asked["alice-1"]?.filter { $0 == "start" }.count ?? 0 } }
    private var groupsMade: Int { stand.lock.withLock { stand.spaces.values.filter { $0.purpose == "group" }.count } }
    /// The server took the group and its answer was lost: the list says so before anything is let go.
    func testAProtectionWhoseAnswerWasLostStillSealsIt() async throws {
        stand.fail("alice-1", "start", .lostAnswer)
        let store = try await written()
        defer { store.teardown() }
        await wait("gone") { self.sent != nil && store.pending.isEmpty }
        XCTAssertNotNil(sent?["sealed"]); XCTAssertNotEqual(sent?["text"] as? String, "привет")
    }
    /// The list says nothing new of the profile here, so only the change itself can tell the screens.
    func testTheScreensHearOfAProfileChangedHereAndOfItsReturn() async throws {
        let store = try await written()
        defer { store.teardown() }
        await wait("protected") { store.pending.isEmpty && !store.groupSettles("7100") && store.selected?.isProtected == true }
        await pause(0.3)
        let bytes = Data(repeating: 7, count: 32).base64EncodedString()
        store.laySealedProfile("7100", .init(title: "Друзья", about: nil, photo: MediaFile(object: "0b8f3c0e-6f0a-4c56-9d1e-2f7a5c1d9e10", key: bytes, sha256: bytes, size: 1000, kind: "photo", mime: "image/jpeg")))
        await pause(0.1)
        var names: [String?] = [], about: String?, pictured = true
        store.onChange = {
            names.append(store.conversations.first { $0.id == "7100" }?.name)
            about = store.sealedProfiles["7100"]?.about; pictured = store.sealedPhoto("7100") != nil
        }
        defer { store.onChange = nil }
        try await store.editGroup("7100", title: "Новое", about: "О нас"); await pause(0.2)
        XCTAssertEqual(names.last, "Новое"); XCTAssertEqual(about, "О нас"); XCTAssertTrue(pictured)

        let answers = server.answer
        server.answer = { $0 == "group_edit" ? ScriptedServer.Refusal(code: 403) : answers($0, $1) }
        names = []
        do { try await store.editGroup("7100", title: "Отказ", about: "Нет"); XCTFail("it was refused") } catch {}
        await pause(0.2)
        XCTAssertTrue(names.contains("Отказ")); XCTAssertEqual(names.last, "Новое"); XCTAssertEqual(about, "О нас")

        server.answer = answers
        try await store.removeGroupPhoto("7100"); await pause(0.2)
        XCTAssertFalse(pictured); XCTAssertEqual(names.last, "Новое")
    }
}
