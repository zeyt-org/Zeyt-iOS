import XCTest
@testable import PairxChatCore

/// A reaction, an edit and a deletion made without a connection, or whose answer was lost (ChatStore+Wishes.swift).
@MainActor final class OfflineActionsTests: ScriptedChatCase {
    /// The chat's messages on the server, 1…5: the odd ones are mine.
    private var rows: [Message] = []
    /// What the server refuses, by the operation, and what it does without its answer getting back.
    private var refuses: [String: ScriptedServer.Refusal] = [:]
    private var loses: Set<String> = []
    private var clock = 100.0

    override func setUp() async throws {
        rows = (1...5).map { message($0, "5", from: $0 % 2 == 1 ? "1" : "2") }
        refuses = [:]; loses = []; clock = 100
        server.features += ["message_selection", "formatting"]
        serve()
    }
    private func serve() {
        server.answer = { [unowned self] op, params in
            if let refusal = self.refuses[op] { return refusal }
            let id = params["message_id"] as? String ?? ""
            switch op {
            case "list": return self.list(self.chat("5", last: self.rows.last?.id))
            case "messages": return ["messages": self.rows.filter { id.isEmpty || $0.id == id }.map { self.json($0) }, "next_cursor": ""]
            case "react":
                guard let index = self.rows.firstIndex(where: { $0.id == id }) else { return ScriptedServer.Refusal(code: 404) }
                let tap = ActionWish.Tap(emoji: params["emoji"] as? String ?? "", active: params["active"] as? Bool ?? false)
                self.rows[index].reactions = ActionWishes.reactions(self.rows[index].reactions ?? [], [tap])
            case "edit":
                guard let index = self.rows.firstIndex(where: { $0.id == id }) else { return ScriptedServer.Refusal(code: 404) }
                self.write(index, params["text"] as? String ?? "")
            case "delete":
                guard self.rows.contains(where: { $0.id == id }) else { return ScriptedServer.Refusal(code: 404) }
                self.rows.removeAll { $0.id == id }
            case "delete_messages":
                let ids = params["message_ids"] as? [String] ?? []
                guard ids.allSatisfy({ id in self.rows.contains { $0.id == id } }) else { return ScriptedServer.Refusal(code: 404) }
                self.rows.removeAll { ids.contains($0.id) }
            default: break
            }
            return self.loses.contains(op) ? nil : [String: Any]()
        }
    }
    private func write(_ index: Int, _ text: String) { clock += 1; rows[index].text = text; rows[index].edited_at = clock }

    private func stand(_ history: HistoryStorage = MemoryHistoryStorage(), timeout: TimeInterval = 2) async -> ChatStore {
        let store = await make(history: history, timeout: timeout)
        store.resendPauses = [0.1, 0.1]; store.resendEvery = 0.2...0.25; store.wishLookPause = 0.05
        await wait("the first list") { store.connected && !store.conversations.isEmpty && !store.loading }
        await open(store, "5", shows: rows.count)
        return store
    }
    private func away(_ store: ChatStore) async { server.drop(); await wait("away") { !store.connected } }
    private func back(_ store: ChatStore) async { server.networkGone = false; await wait("back") { store.connected && !store.catchingUp } }
    private func gone(_ store: ChatStore) async { await wait("nothing waits") { store.wishes.isEmpty && !store.wishesGoing } }
    private func edit(_ store: ChatStore, _ id: String, _ text: String) {
        guard let message = store.messages.first(where: { $0.id == id }) else { return XCTFail("no message \(id)") }
        store.edit(message)
        XCTAssertTrue(store.send(text)); XCTAssertNil(store.editing)
    }
    private func shown(_ store: ChatStore, _ id: String) -> Message? { store.messages.first { $0.id == id } }
    /// The person's own steps as the server got them, in order.
    private func steps() -> [String] {
        server.log.filter { ["react", "edit", "delete", "delete_messages"].contains($0.op) }
            .map { $0.op + " " + ($0.params["message_id"] as? String ?? (($0.params["message_ids"] as? [String]) ?? []).joined(separator: ",")) }
    }

    func testMadeWithoutAConnectionTheyShowAtOnceAndGoInTheirOrder() async {
        let store = await stand()
        await away(store)
        store.react("2", emoji: "👍")
        edit(store, "3", "исправлено")
        var told: Set<String> = []
        store.onDeleted = { told.formUnion($0) }
        store.delete("1", forEveryone: true)
        XCTAssertEqual(shown(store, "2")?.reactions, [Reaction(emoji: "👍", count: 1, me: true)])
        XCTAssertEqual(shown(store, "3")?.text, "исправлено"); XCTAssertNotNil(shown(store, "3")?.edited_at)
        XCTAssertNil(shown(store, "1")); XCTAssertEqual(told, ["1"])
        XCTAssertEqual(store.error, ""); XCTAssertEqual(steps(), [])
        await back(store); await gone(store); await pause(0.1)
        XCTAssertEqual(steps(), ["react 2", "edit 3", "delete 1"])
        XCTAssertEqual(store.messages.map(\.id), ["2", "3", "4", "5"])
        XCTAssertEqual(store.messages.map(\.text), ["m2", "исправлено", "m4", "m5"])
        XCTAssertEqual(shown(store, "2")?.reactions, [Reaction(emoji: "👍", count: 1, me: true)])
        XCTAssertTrue(store.messages.allSatisfy { $0.wishedWords == nil && $0.wishedReactions == nil }); XCTAssertTrue(store.wishBase.isEmpty)
    }

    /// Whatever the server brings while they wait does not take them back, and the reaction of another counts beside mine.
    func testAPageAndAnEventDoNotTakeThemBack() async {
        let store = await stand()
        let held = ScriptedServer.Held(), answers = server.answer
        server.answer = { op, params in ["react", "edit", "delete"].contains(op) ? held as Any : answers(op, params) }
        store.react("2", emoji: "👍"); edit(store, "3", "исправлено"); store.delete("1", forEveryone: false)
        await wait("the first left") { held.go != nil }
        rows[1].reactions = [Reaction(emoji: "👍", count: 1, me: false)]
        await store.sync?.sync()
        store.messageChanged(id: "3", replacement: rows[2])
        XCTAssertEqual(shown(store, "2")?.reactions, [Reaction(emoji: "👍", count: 2, me: true)])
        XCTAssertEqual(shown(store, "3")?.text, "исправлено"); XCTAssertNil(shown(store, "1"))
        XCTAssertEqual(steps(), ["react 2"], "one at a time")
    }

    func testTheyOutliveARestart() async {
        let disk = MemoryHistoryStorage()
        let first = await stand(disk)
        await away(first)
        first.react("2", emoji: "👍"); edit(first, "3", "исправлено"); first.delete("1", forEveryone: true)
        await pause(0.05); await first.history.flush()
        // The cache keeps what the server has; the wishes are beside it.
        XCTAssertEqual(first.history.messages("5").map(\.text), ["m1", "m2", "m3", "m4", "m5"])
        XCTAssertNil(first.history.messages("5")[1].reactions)
        first.teardown(); await pause(0.05)
        let second = await make(history: disk)
        second.open(id: "5")
        await wait("from the device") { second.messages.count == 4 }
        XCTAssertEqual(second.messages.map(\.text), ["m2", "исправлено", "m4", "m5"])
        XCTAssertEqual(shown(second, "2")?.reactions, [Reaction(emoji: "👍", count: 1, me: true)])
        XCTAssertEqual(steps(), [])
        await back(second); await gone(second)
        XCTAssertEqual(steps(), ["react 2", "edit 3", "delete 1"])
        XCTAssertEqual(rows.map(\.text), ["m2", "исправлено", "m4", "m5"])
        XCTAssertNil(disk.rows[ActionWishFile.key(account)], "nothing is left on the disk")
    }

    /// Deleted one after another from the oldest end: the cache keeps each until the server has done it, and a refusal brings
    /// them back; a message older than what is loaded makes no hole in it.
    func testTheOldestOnesDeletedStayInTheCache() async {
        let store = await stand()
        await away(store)
        store.delete("1", forEveryone: true); store.delete("2", forEveryone: false)
        await pause(0.05)
        XCTAssertEqual(store.history.messages("5").map(\.id), ["1", "2", "3", "4", "5"])
        XCTAssertEqual(store.wishEdge?.id, "1")
        store.messages = [message(20, "5"), message(21, "5")]
        XCTAssertEqual(store.withoutWishes(store.messages, of: "5").map(\.id), ["20", "21"])
    }

    /// The first tap is on its way as the person takes it back: both reach the server, in their order.
    func testATapUndoneOnItsWay() async {
        let store = await stand()
        let held = ScriptedServer.Held(), answers = server.answer
        var first = true
        server.answer = { op, params in
            let answer = answers(op, params)
            guard op == "react", first else { return answer }
            first = false
            return held
        }
        store.react("2", emoji: "👍")
        await wait("the first left") { held.go != nil }
        store.react("2", emoji: "👍")
        XCTAssertNil(shown(store, "2")?.reactions)
        held.go?([String: Any]())
        await gone(store); await pause(0.1)
        XCTAssertEqual(server.log.filter { $0.op == "react" }.map { $0.params["active"] as? Bool }, [true, false])
        XCTAssertEqual(rows[1].reactions ?? [], []); XCTAssertEqual(shown(store, "2")?.reactions ?? [], [])
    }

    /// Made with the connection up, but it never left: after the connection was lost it is as one made without it.
    func testOneThatNeverLeftLooksFirstAfterTheConnectionWasLost() async {
        let store = await stand()
        let held = ScriptedServer.Held(), answers = server.answer
        server.answer = { op, params in let answer = answers(op, params); return op == "react" ? held : answer }
        store.react("2", emoji: "👍"); edit(store, "3", "с телефона")
        await wait("the first left") { held.go != nil }
        await away(store)
        XCTAssertTrue(store.wishesFresh.isEmpty)
        server.answer = answers
        write(2, "с компьютера")
        await back(store); await gone(store); await pause(0.1)
        XCTAssertEqual(rows[2].text, "с компьютера"); XCTAssertEqual(server.count("edit"), 0)
        XCTAssertEqual(store.error, Strings.Store.editConflict)
    }
    /// The same with the connection up all the while: another device's edit came as the person's waited for its turn.
    func testAFreshOneLooksFirstWhenTheMessageHasChanged() async {
        let store = await stand()
        let held = ScriptedServer.Held(), answers = server.answer
        server.answer = { op, params in op == "react" ? held as Any : answers(op, params) }
        store.react("2", emoji: "👍"); edit(store, "3", "с телефона")
        await wait("the first left") { held.go != nil }
        write(2, "с компьютера")
        store.messageChanged(id: "3", replacement: rows[2])
        held.go?([String: Any]())
        await gone(store); await pause(0.1)
        XCTAssertEqual(rows[2].text, "с компьютера"); XCTAssertEqual(server.count("edit"), 0)
        XCTAssertEqual(store.error, Strings.Store.editConflict)
    }

    /// One person has blocked the other: the server calls the message missing, and it is there.
    func testAMessageThatIsThereIsARefusalNotASilence() async {
        let store = await stand()
        await away(store)
        refuses["react"] = .init(code: 404)
        store.react("2", emoji: "👍")
        await back(store)
        await wait("said") { store.error == "refused" }
        await gone(store)
        XCTAssertNil(shown(store, "2")?.reactions); XCTAssertEqual(shown(store, "2")?.text, "m2")
    }

    func testTheWordsOfARefusedEditAreNotLost() async {
        let store = await stand()
        refuses["edit"] = .init(code: 403)
        // Nothing is being written: the edit opens again.
        edit(store, "3", "исправлено")
        await wait("open again") { store.editing?.id == "3" }
        XCTAssertEqual(store.editText, "исправлено"); XCTAssertEqual(store.editing?.text, "исправлено")
        XCTAssertEqual(shown(store, "3")?.text, "m3"); XCTAssertEqual(store.error, "refused")
        // Another edit is open: the words wait as the chat's draft.
        store.cancelComposer()
        edit(store, "5", "тоже")
        store.edit(rows[0])
        await wait("a draft") { store.drafts["5"] == "тоже" }
        XCTAssertEqual(store.editing?.id, "1")
        // Something is written there already: it stays.
        store.cancelComposer()
        edit(store, "3", "ещё раз")
        await gone(store)
        XCTAssertEqual(store.drafts["5"], "тоже"); XCTAssertNil(store.editing)
    }
    func testTheWordsOfARefusedEditOfAClosedChatAreItsDraft() async {
        let store = await stand()
        await away(store)
        refuses["edit"] = .init(code: 403)
        edit(store, "3", "исправлено")
        store.back()
        await back(store)
        await wait("a draft") { store.drafts["5"] == "исправлено" }
        XCTAssertNil(store.editing); XCTAssertEqual(store.error, "chat5: refused", "the chat is closed: the error names it")
    }

    /// They go while their chat is closed: what is kept of it follows, though nothing reads the chat again.
    func testWhatIsKeptOfAClosedChatFollows() async {
        let store = await stand()
        await away(store)
        store.react("2", emoji: "👍"); edit(store, "3", "исправлено"); store.delete("1", forEveryone: true)
        await pause(0.05)
        store.back()
        let answers = server.answer
        server.answer = { op, params in op == "messages" && params["message_id"] == nil ? nil : answers(op, params) }
        await back(store); await gone(store)
        XCTAssertEqual(store.history.messages("5").map(\.text), ["m2", "исправлено", "m4", "m5"])
        XCTAssertEqual(store.history.messages("5").first?.reactions, [Reaction(emoji: "👍", count: 1, me: true)])
    }

    /// Deleted without a connection, a message is nowhere: not the chat's line, a pin, nor what was found.
    func testADeletedMessageIsNowhereOnTheScreen() async {
        let disk = MemoryHistoryStorage()
        let store = await stand(disk)
        store.pins = [rows[4], rows[1]]; store.searchResults = [rows[4]]; store.infoItems = [rows[4], rows[0]]
        store.listHits = [ChatListHit(id: "5", conversation_id: "5", sender_id: "1", text: "m5", created_at: 5)]
        await away(store)
        store.delete("5", forEveryone: true)
        XCTAssertEqual(store.conversations.first?.last_id, "4"); XCTAssertEqual(store.conversations.first?.last_text, "m4")
        XCTAssertEqual(store.pins.map(\.id), ["2"]); XCTAssertEqual(store.searchResults, []); XCTAssertEqual(store.infoItems.map(\.id), ["1"])
        XCTAssertEqual(store.listHits, [])
        store.delete("4", forEveryone: false); edit(store, "3", "исправлено")
        XCTAssertEqual(store.conversations.first?.last_text, "исправлено")
        edit(store, "3", "m3")
        XCTAssertEqual(store.conversations.first?.last_text, "m3", "taken back")
        await pause(0.05); await store.history.flush(); store.teardown()
        // The server's own list does not bring it back while the deletion waits.
        let answers = server.answer
        server.answer = { op, params in op.hasPrefix("delete") ? nil : answers(op, params) }
        let second = await make(history: disk)
        XCTAssertEqual(second.conversations.first?.last_id, "3")
        server.networkGone = false
        await wait("the list") { second.connected && !second.catchingUp }
        XCTAssertEqual(second.conversations.first?.last_id, "3"); XCTAssertEqual(second.conversations.first?.last_text, "m3")
    }

    /// The file cannot be read as the app starts: it is read later, and nothing it has is written over.
    func testAFileThatCouldNotBeReadIsReadLater() async {
        let disk = LockedStorage()
        let first = await stand(disk)
        await away(first)
        first.react("2", emoji: "👍"); await pause(0.05); await first.history.flush(); first.teardown()
        disk.locked = true
        let second = await make(history: disk)
        XCTAssertTrue(second.wishes.isEmpty); XCTAssertFalse(second.wishesRead)
        disk.locked = false
        second.setForeground(false); second.setForeground(true)
        XCTAssertEqual(second.wishes.items.map(\.message), ["2"])
        disk.locked = true
        let third = await make(history: disk)
        disk.locked = false
        third.open(id: "5")
        await wait("from the device") { third.messages.count == 5 }
        third.react("4", emoji: "👍")
        XCTAssertEqual(third.wishes.items.map(\.message), ["2", "4"], "the next wish reads it too")
        XCTAssertEqual(HistoryCache(account: account, storage: disk).wishes.load()?.map(\.message), ["2", "4"])
    }

    /// The reads of single messages, by which what became of a change is found out.
    private var looks: Int { server.log.filter { $0.op == "messages" && $0.params["message_id"] != nil }.count }
    /// The server fails on `op`, having done it or not, and on every reading of a single message until `readable`.
    private func trouble(_ op: String, does: Bool, readable: @escaping () -> Bool = { true }) {
        let answers = server.answer
        server.answer = { asked, params in
            if asked == op { if does { _ = answers(asked, params) }; return ScriptedServer.Refusal(code: 503) }
            if asked == "messages", params["message_id"] != nil, !readable() { return ScriptedServer.Refusal(code: 503) }
            return answers(asked, params)
        }
    }

    /// After a success one that waits for its turn is looked for soon, not when its long pause ends.
    func testASuccessShortensThePauses() async {
        let store = await stand()
        store.resendPauses = [0.1, 60]
        var readable = false
        trouble("react", does: true) { readable }
        store.react("2", emoji: "👍")
        await wait("asked in vain") { self.looks == 1 && !store.wishesGoing }
        readable = true
        await pause(0.3)
        XCTAssertEqual(looks, 1, "it waits a minute")
        store.delete("1", forEveryone: true)
        await gone(store)
        XCTAssertEqual(shown(store, "2")?.reactions, [Reaction(emoji: "👍", count: 1, me: true)]); XCTAssertEqual(server.count("react"), 1)
    }

    // MARK: Without an answer a change is not sent again

    func testAReactionWithoutAnAnswerIsLookedForAndNotSentAgain() async {
        let store = await stand(), answers = server.answer
        trouble("react", does: true)
        store.react("2", emoji: "👍"); await gone(store)
        XCTAssertEqual(shown(store, "2")?.reactions, [Reaction(emoji: "👍", count: 1, me: true)]); XCTAssertEqual(store.error, "")
        server.answer = answers; trouble("react", does: false)
        let before = looks
        store.react("4", emoji: "👍")
        XCTAssertEqual(shown(store, "4")?.reactions, [Reaction(emoji: "👍", count: 1, me: true)])
        await gone(store); await pause(0.2)
        XCTAssertNil(shown(store, "4")?.reactions); XCTAssertEqual(store.error, Strings.Store.reactionFailed)
        XCTAssertEqual(looks - before, 2, "asked twice before it is given up")
        XCTAssertEqual(server.count("react"), 2)
    }
    /// The first reading came before the server was done with it.
    func testOneTheServerWasStillAtIsFoundTheSecondTime() async {
        let store = await stand(), answers = server.answer
        store.wishLookPause = 0.3
        trouble("react", does: false)
        store.react("2", emoji: "👍"); await wait("not there yet") { self.looks == 1 }
        rows[1].reactions = [Reaction(emoji: "👍", count: 1, me: true)]
        await gone(store)
        XCTAssertEqual(shown(store, "2")?.reactions, [Reaction(emoji: "👍", count: 1, me: true)]); XCTAssertEqual(store.error, "")
        XCTAssertEqual(server.count("react"), 1)
        server.answer = answers
    }
    func testADeletionWithoutAnAnswerIsLookedForAndNotSentAgain() async {
        let store = await stand(), answers = server.answer
        trouble("delete", does: true)
        store.delete("1", forEveryone: true); await gone(store); await pause(0.1)
        XCTAssertEqual(store.messages.map(\.id), ["2", "3", "4", "5"]); XCTAssertEqual(store.error, "")
        server.answer = answers; trouble("delete", does: false)
        store.delete("3", forEveryone: true); XCTAssertNil(shown(store, "3"))
        await gone(store); await pause(0.2)
        XCTAssertEqual(store.messages.map(\.id), ["2", "3", "4", "5"], "it is back in its place"); XCTAssertEqual(store.error, Strings.Store.actionFailed)
        server.answer = answers; trouble("delete_messages", does: false)
        store.delete(["3", "5"], forEveryone: true); await gone(store); await pause(0.2)
        XCTAssertEqual(store.messages.map(\.id), ["2", "3", "4", "5"])
        XCTAssertEqual(steps(), ["delete 1", "delete 3", "delete_messages 3,5"])
    }
    /// The app is ended while the request is on its way: that it left is on the disk, and the next run only looks.
    func testTheAppEndedAfterSendingDoesNotSendAgain() async {
        for does in [true, false] {
            rows = (1...5).map { message($0, "5", from: $0 % 2 == 1 ? "1" : "2") }
            server.log = []; server.networkGone = false; serve()
            let disk = MemoryHistoryStorage(), first = await stand(disk), answers = server.answer
            var kept = ""
            server.answer = { [unowned self] op, params in
                guard ["react", "edit", "delete"].contains(op) else { return answers(op, params) }
                kept = disk.rows[ActionWishFile.key(self.account)] ?? ""
                if does { _ = answers(op, params) }
                return nil
            }
            first.react("2", emoji: "👍"); await wait("it left") { self.steps().count == 1 }
            XCTAssertTrue(kept.contains("\"tried\":true"), "the mark is there before it leaves")
            first.teardown(); await pause(0.05)
            let second = await make(history: disk)
            second.resendPauses = [0.1]; second.wishLookPause = 0.05
            await wait("back") { second.connected && !second.catchingUp && second.wishes.isEmpty && !second.wishesGoing }
            await open(second, "5", shows: 5)
            XCTAssertEqual(steps(), ["react 2"])
            XCTAssertEqual(shown(second, "2")?.reactions, does ? [Reaction(emoji: "👍", count: 1, me: true)] : nil)
            second.teardown()
        }
    }
    /// Made without a connection, each goes exactly once, however often the connection comes and goes before.
    func testNeverSentItGoesExactlyOnce() async {
        let store = await stand()
        await away(store)
        store.react("2", emoji: "👍"); edit(store, "3", "исправлено"); store.delete("1", forEveryone: true)
        XCTAssertFalse(store.wishes.items.contains(where: \.uncertain))
        await pause(0.1); XCTAssertEqual(steps(), [])
        await back(store); await gone(store)
        await away(store); await back(store); await pause(0.2)
        XCTAssertEqual(steps(), ["react 2", "edit 3", "delete 1"])
    }
    /// The server had no room for it: it was not done, and goes again.
    func testOneThatWasNotDoneForCertainGoesAgain() async {
        let store = await stand()
        refuses["react"] = .init(code: 429)
        store.react("2", emoji: "👍")
        await wait("not taken") { self.server.count("react") == 1 && !store.wishesGoing }
        XCTAssertFalse(store.wishes.items.contains(where: \.uncertain)); XCTAssertEqual(looks, 0)
        refuses = [:]
        await gone(store)
        XCTAssertEqual(rows[1].reactions, [Reaction(emoji: "👍", count: 1, me: true)]); XCTAssertEqual(server.count("react"), 2)
    }

    func testANewerOneReplacesAndAnUndoneOneNeverGoes() async {
        let store = await stand()
        await away(store)
        store.react("2", emoji: "👍"); store.react("2", emoji: "👍")
        XCTAssertNil(shown(store, "2")?.reactions)
        store.react("4", emoji: "👍"); store.react("4", emoji: "👍"); store.react("4", emoji: "🔥")
        edit(store, "3", "раз"); edit(store, "3", "два")
        edit(store, "5", "раз"); edit(store, "5", "m5")
        XCTAssertNil(shown(store, "5")?.edited_at, "as it was")
        store.react("1", emoji: "👍"); store.delete("1", forEveryone: true)
        await back(store); await gone(store); await pause(0.1)
        XCTAssertEqual(steps(), ["react 4", "edit 3", "delete 1"])
        XCTAssertEqual(rows.first { $0.id == "3" }?.text, "два")
        XCTAssertEqual(rows.first { $0.id == "4" }?.reactions, [Reaction(emoji: "🔥", count: 1, me: true)])
    }

    func testARefusalBringsTheMessagesBackAndIsSaidOnce() async {
        let store = await stand()
        await away(store)
        for op in ["react", "edit", "delete"] { refuses[op] = .init(code: 403) }
        store.react("2", emoji: "👍"); edit(store, "3", "исправлено"); store.delete("1", forEveryone: true)
        await back(store)
        await wait("said") { store.error == "refused" }
        await gone(store); await pause(0.1)
        XCTAssertEqual(store.messages.map(\.text), ["m1", "m2", "m3", "m4", "m5"])
        XCTAssertNil(shown(store, "2")?.reactions); XCTAssertNil(shown(store, "3")?.edited_at)
        XCTAssertEqual(store.error, "refused", "the pass after it does not wipe it at once")
        XCTAssertEqual(steps().count, 3, "a refusal is final")
    }

    func testAnEditGivesWayToAnotherDevices() async {
        let store = await stand()
        await away(store)
        edit(store, "3", "с телефона"); edit(store, "5", "тоже с телефона"); store.react("3", emoji: "👍")
        write(2, "с компьютера")
        await back(store); await gone(store); await pause(0.1)
        XCTAssertEqual(rows.map(\.text), ["m1", "m2", "с компьютера", "m4", "тоже с телефона"])
        XCTAssertEqual(steps(), ["edit 5", "react 3"], "the reaction still goes")
        XCTAssertEqual(shown(store, "3")?.text, "с компьютера")
        XCTAssertEqual(store.error, Strings.Store.editConflict)
    }

    func testAMessageGoneMeanwhileIsNoError() async {
        let store = await stand()
        await away(store)
        store.react("2", emoji: "👍"); edit(store, "3", "исправлено"); store.delete("1", forEveryone: true)
        rows.removeAll { ["1", "2", "3"].contains($0.id) }
        await back(store); await gone(store); await pause(0.1)
        XCTAssertEqual(store.messages.map(\.id), ["4", "5"]); XCTAssertEqual(store.error, "")
    }

    /// The server did it and the answer was lost: each is found made.
    func testALostAnswerDoesNothingTwice() async {
        let store = await stand(timeout: 0.2)
        loses = ["react", "edit", "delete"]
        edit(store, "3", "исправлено")
        await wait("made") { self.rows[2].text == "исправлено" }
        let written = rows[2].edited_at
        await wait("without an answer", 6) { store.wishFailures.count == 1 }
        XCTAssertEqual(shown(store, "3")?.text, "исправлено"); XCTAssertEqual(store.error, "")
        loses = []
        await gone(store); await pause(0.1)
        XCTAssertEqual(server.count("edit"), 1); XCTAssertEqual(rows[2].edited_at, written)
        loses = ["react", "delete"]
        store.react("2", emoji: "👍")
        await wait("without an answer", 6) { store.wishFailures.count == 1 }
        store.delete("1", forEveryone: true)
        await wait("both", 6) { self.server.count("delete") >= 1 && self.server.count("react") >= 1 }
        loses = []
        await wait("nothing waits", 6) { store.wishes.isEmpty }; await pause(0.1)
        XCTAssertEqual(rows.first { $0.id == "2" }?.reactions, [Reaction(emoji: "👍", count: 1, me: true)])
        XCTAssertEqual(store.messages.map(\.id), ["2", "3", "4", "5"]); XCTAssertEqual(store.error, "")
        XCTAssertEqual(server.count("react"), 1); XCTAssertEqual(server.count("delete"), 1)
    }
    /// The answer to the first edit was lost, and the person has written another since: the words on the server are mine.
    func testALaterEditGoesOverAnEarlierOneThatLanded() async {
        let store = await stand()
        let answers = server.answer
        server.answer = { [unowned self] op, params in
            guard op == "edit" else { return answers(op, params) }
            _ = answers(op, params)
            self.server.networkGone = true
            return nil
        }
        edit(store, "3", "раз")
        await wait("made") { self.rows[2].text == "раз" }
        await away(store)
        server.answer = answers
        edit(store, "3", "два")
        await back(store); await gone(store); await pause(0.1)
        XCTAssertEqual(rows[2].text, "два"); XCTAssertEqual(shown(store, "3")?.text, "два"); XCTAssertEqual(store.error, "")
    }

    func testAServerInTroubleIsAskedSeldom() async {
        let store = await stand()
        store.resendPauses = [0.2]; store.resendEvery = 0.4...0.4
        var readable = false
        trouble("react", does: false) { readable }
        store.react("2", emoji: "👍")
        await pause(1.2)
        XCTAssertGreaterThan(looks, 1); XCTAssertLessThan(looks, 7); XCTAssertEqual(server.count("react"), 1)
        XCTAssertEqual(shown(store, "2")?.reactions, [Reaction(emoji: "👍", count: 1, me: true)]); XCTAssertEqual(store.error, "")
        // What the person does now is not held by it.
        store.delete("1", forEveryone: true)
        await wait("deleted") { !self.rows.contains { $0.id == "1" } }
        readable = true
        await gone(store)
        XCTAssertNil(shown(store, "2")?.reactions); XCTAssertEqual(server.count("react"), 1); XCTAssertEqual(store.error, Strings.Store.reactionFailed)
    }
    func testManyOfThemKeepToTheirShareOfTheLimit() async {
        let store = await stand()
        store.wishPace = 3
        await away(store)
        for id in 1...5 { store.react(String(id), emoji: "👍") }
        await back(store); await wait("the first") { self.server.count("react") == 3 }; await pause(0.3)
        XCTAssertEqual(server.count("react"), 3)
        // The person's own tap does not wait for the minute to end.
        store.delete("5", forEveryone: true)
        await wait("deleted") { self.server.count("delete") == 1 }
    }

    func testASelectionGoesAtOnceAndByOneWhenAPartOfItIsGone() async {
        let store = await stand()
        await away(store)
        store.delete(["1", "3", "5"], forEveryone: true)
        XCTAssertEqual(store.messages.map(\.id), ["2", "4"])
        rows.removeAll { $0.id == "3" }
        await back(store); await gone(store); await pause(0.1)
        XCTAssertEqual(steps(), ["delete_messages 1,3,5", "delete 1", "delete 3", "delete 5"])
        XCTAssertEqual(rows.map(\.id), ["2", "4"]); XCTAssertEqual(store.messages.map(\.id), ["2", "4"]); XCTAssertEqual(store.error, "")
    }

    func testThereIsRoomForTwoHundred() async {
        rows = (1...201).map { message($0, "5") }
        let store = await stand()
        await away(store)
        for id in 1...200 { store.react(String(id), emoji: "👍") }
        XCTAssertEqual(store.wishes.items.count, 200); XCTAssertEqual(store.error, "")
        store.react("201", emoji: "👍")
        XCTAssertEqual(store.error, Strings.Store.waitSending)
        XCTAssertNil(shown(store, "201")?.reactions); XCTAssertEqual(store.wishes.items.count, 200)
    }

    /// Older pages were loaded, and one of their messages is deleted: refused, it comes back to its place and nothing around it
    /// moves; the cache keeps it all the while.
    func testOneDeletedInTheOlderPartComesBackToItsPlace() async {
        rows = (1...6).map { message($0, "5", from: "1") }
        let answers = server.answer
        server.answer = { [unowned self] op, params in
            guard op == "messages", params["message_id"] == nil else { return answers(op, params) }
            let older = params["cursor"] != nil
            return ["messages": (older ? self.rows.filter { Int($0.id)! <= 3 } : self.rows.filter { Int($0.id)! > 3 }).map { self.json($0) }, "next_cursor": older ? "" : "older"]
        }
        let store = await make()
        store.resendPauses = [0.1, 0.1]; store.resendEvery = 0.2...0.25; store.wishLookPause = 0.05
        await wait("the first list") { store.connected && !store.conversations.isEmpty && !store.loading }
        await open(store, "5", shows: 3)
        store.more(); await wait("the older part") { store.messages.count == 6 && !store.moreBusy }
        let held = ScriptedServer.Held(), paged = server.answer
        server.answer = { op, params in op == "delete" ? held as Any : paged(op, params) }
        store.delete("2", forEveryone: true); await wait("asked") { held.go != nil }
        XCTAssertEqual(store.messages.map(\.id), ["1", "3", "4", "5", "6"])
        await pause(0.05); await store.history.flush()
        XCTAssertTrue(store.history.messages("5").contains { $0.id == "2" }, "the cache has what the server has")
        held.go?(ScriptedServer.Refusal(code: 403)); await gone(store)
        XCTAssertEqual(store.messages.map(\.id), ["1", "2", "3", "4", "5", "6"]); XCTAssertEqual(store.error, "refused")
    }

    /// The words of a refused edit wait as the draft of the closed chat; taken up as the edit again, they are no draft any more.
    func testTheWordsTakenUpAgainAreNoDraft() async {
        let store = await stand()
        await away(store)
        refuses["edit"] = .init(code: 403)
        edit(store, "3", "исправлено")
        store.back()
        await back(store); await wait("a draft") { store.drafts["5"] == "исправлено" }
        await open(store, "5", shows: 5)
        store.edit(shown(store, "3")!)
        XCTAssertEqual(store.editText, "исправлено"); XCTAssertEqual(store.drafts["5"] ?? "", "")
        refuses = [:]
        XCTAssertTrue(store.send("исправлено")); await gone(store)
        XCTAssertEqual(rows[2].text, "исправлено"); XCTAssertTrue(store.editsKept.isEmpty)
    }

    /// Two last messages deleted, the earlier one done first: the chat's line does not come back to it.
    func testTheLineSkipsAMessageDeletedBefore() {
        var wishes = ActionWishes()
        var last = ActionWish(kind: .delete, message: "5", conversation: "5"), before = ActionWish(kind: .delete, message: "4", conversation: "5")
        last.before = ActionWish.Before(id: "4", line: "m4"); before.before = ActionWish.Before(id: "3", line: "m3")
        XCTAssertTrue(wishes.delete([last])); XCTAssertTrue(wishes.delete([before]))
        wishes.passOver("4"); wishes.remove([before.id])
        XCTAssertEqual(wishes.rows([chat("5", last: "5")]).first?.last_id, "3")
    }

    func testSigningOutErasesThem() async {
        let disk = MemoryHistoryStorage()
        let store = await stand(disk)
        await away(store)
        edit(store, "3", "тайная правка")
        XCTAssertTrue(disk.rows[ActionWishFile.key(account)]?.contains("тайная правка") == true)
        // Another account of the same device sees nothing of it.
        XCTAssertEqual(HistoryCache(account: "another", storage: disk).wishes.load(), [])
        store.teardown()
        LocalData.signOut(account: account, history: disk, temporary: false)
        XCTAssertFalse(disk.rows.values.contains { $0.contains("тайная правка") })
        // A run that ends late writes nothing.
        store.history.wishes.save([])
        store.history.wishes.save([ActionWish(kind: .delete, message: "1", conversation: "5")])
        XCTAssertNil(disk.rows[ActionWishFile.key(account)])
        let again = await make(history: disk)
        XCTAssertTrue(again.wishes.isEmpty)
        await back(again); await pause(0.1)
        XCTAssertEqual(steps(), [])
    }
}

/// A disk whose file of wishes cannot be read for a while, as before the device is first unlocked.
private final class LockedStorage: HistoryStorage {
    private let disk = MemoryHistoryStorage()
    var locked = false
    func read(key: String) throws -> String? {
        if locked, key.hasSuffix(".actions") { throw CocoaError(.fileReadNoPermission) }
        return try disk.read(key: key)
    }
    func write(key: String, value: String) throws { try disk.write(key: key, value: value) }
    func remove(key: String) throws { try disk.remove(key: key) }
}
