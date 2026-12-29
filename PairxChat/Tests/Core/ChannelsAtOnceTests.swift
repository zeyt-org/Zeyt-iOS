import XCTest
@testable import PairxChatCore

/// A community's channel and a thread open with what is kept of them, as a chat does, and their page takes its place.
@MainActor final class ChannelsAtOnceTests: ScriptedChatCase {
    /// The channel's messages and those of the thread under 12.
    private var rows = [11, 12, 13, 14], replies = [21, 22]
    private var refusal: Int?
    /// While it is not nil, the pages wait here.
    private var late: [(held: ScriptedServer.Held, params: [String: Any])]?

    private func ids(_ store: ChatStore) -> [Int] { store.messages.compactMap { Int($0.id) } }
    private func section(_ id: String, read: Int? = nil, last: Int? = nil) -> SpaceSection {
        SpaceSection(id: id, type: "section", kind: "text", name: "s" + id, last_id: last.map(String.init), read_id: read.map(String.init))
    }
    private func history(_ params: [String: Any]) -> [String: Any] {
        let root = params["thread_id"] as? String
        guard params["conversation_id"] as? String == "41" else { return ["messages": [Any](), "next_cursor": ""] }
        let all = root == nil ? rows : [12] + replies
        let given = (params["message_id"] as? String).flatMap { Int($0) }.map { one in all.filter { $0 == one } } ?? all
        return ["messages": given.map { id -> Any in
            var row = message(id, "41"); if id != 12 { row.thread_id = root }
            return json(row)
        }, "next_cursor": ""]
    }
    private func serve() {
        server.features += ["channels", "threads"]
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return ["conversations": [self.json(self.chat("1"))], "spaces": [self.json(SpaceSummary(id: "40", title: "Club"))]] as [String: Any]
            case "messages":
                if let code = self.refusal { return ScriptedServer.Refusal(code: code) }
                if self.late != nil { let held = ScriptedServer.Held(); self.late?.append((held, params)); return held }
                return self.history(params)
            default: return [String: Any]()
            }
        }
    }
    private func release() { let waiting = late ?? []; late = nil; waiting.forEach { $0.held.go?(history($0.params)) } }
    private func enter(_ store: ChatStore, _ given: SpaceSection? = nil) {
        let one = given ?? section("41"), space = Space(id: "40", title: "Club", sections: [one])
        store.keepSpace(space); store.openSection(space, one)
    }
    private func thread(_ store: ChatStore) { store.openThread(ThreadInfo(conversation_id: "41", root_id: "12", title: "t", created_by: "2")) }
    private func settled(_ store: ChatStore) async {
        await wait("the page") { store.historyFresh && !store.loading }
        await pause(0.05)
    }
    /// The channel was open, and was left.
    private func seen(_ store: ChatStore) async { enter(store); await settled(store); store.back(); await pause(0.05) }

    func testAChannelSeenOpensWithWhatIsKeptAlsoAfterALaunch() async {
        serve()
        let disk = MemoryHistoryStorage(), first = await connected(history: disk)
        late = []
        enter(first)
        XCTAssertTrue(first.loading && first.messages.isEmpty, "nothing of it is known yet: it is loading, not empty")
        await pause(0.05); release(); await settled(first)
        XCTAssertEqual(ids(first), [11, 12, 13, 14])
        first.back(); await pause(0.05)
        late = []
        enter(first)
        XCTAssertEqual(ids(first), [11, 12, 13, 14], "before any answer")
        XCTAssertFalse(first.loading); XCTAssertFalse(first.historyFresh)
        release(); await settled(first)
        await first.history.flush(); first.teardown()

        rows = [11, 12, 14, 15]
        let again = await connected(history: disk)
        late = []
        enter(again)
        XCTAssertEqual(ids(again), [11, 12, 13, 14])
        await pause(0.05); release(); await settled(again)
        XCTAssertEqual(ids(again), [11, 12, 14, 15], "as the server has it")
    }

    /// A community read once opens without the network, and leaves the device with the account.
    func testACommunityOpensFromTheDevice() async {
        serve()
        let disk = MemoryHistoryStorage(), first = await connected(history: disk)
        await seen(first)
        await wait("the community on the disk") { disk.rows[KeptSpaces.key(self.account)] != nil }
        await first.history.flush(); first.teardown()

        server.networkGone = true
        let again = await make(history: disk)
        XCTAssertEqual(again.space("40")?.sections.map(\.id), ["41"])
        XCTAssertTrue(again.spaceIsKept("40"), "shown from memory, not as the server has it now")
        enterKept(again)
        XCTAssertEqual(ids(again), [11, 12, 13, 14], "with the channel's history")
        again.teardown()
        LocalData.erase(account: account, documents: FileManager.default.temporaryDirectory, history: disk)
        XCTAssertNil(disk.rows[KeptSpaces.key(account)])
    }
    private func enterKept(_ store: ChatStore) {
        guard let space = store.space("40"), let one = space.section("41") else { return XCTFail("no community") }
        store.openSection(space, one)
    }

    /// By the thread's own mark, not the channel's, and never at the message it is about.
    func testAThreadOpensAtItsUnreadReplies() async {
        serve(); replies = [21, 22, 23]
        let store = await connected()
        func open(unread: Int, read: String?) {
            store.openThread(ThreadInfo(conversation_id: "41", root_id: "12", title: "t", created_by: "2", unread_count: unread, read_message_id: read))
        }
        enter(store, section("41", read: 14, last: 14)); await settled(store)
        open(unread: 2, read: "21")
        XCTAssertFalse(store.readingBottom, "only what is seen of it is read")
        await settled(store)
        XCTAssertEqual(store.openedUnreadCount, 2); XCTAssertEqual(store.openedReadMark, "21")
        XCTAssertEqual(store.selected?.last_id, "14", "a thread's messages are not the channel's")
        store.back(); await settled(store)
        XCTAssertEqual(store.openedUnreadCount, 0)
        open(unread: 3, read: nil); await settled(store)
        XCTAssertEqual(store.openedUnreadCount, 3, "nothing of it was read: all its replies"); XCTAssertEqual(store.openedReadMark, "12")
        store.back(); await settled(store)
        open(unread: 0, read: "23")
        XCTAssertTrue(store.readingBottom); await settled(store); XCTAssertEqual(store.openedUnreadCount, 0)
    }

    /// Read to its end, left and opened again before the server took the mark: nothing in it is unread any more.
    func testAThreadReadHereOpensReadBeforeTheAnswer() async {
        serve()
        let store = await connected(), given = server.answer
        server.answer = { op, params in op == "thread_edit" ? ScriptedServer.Held() : given(op, params) }
        let info = ThreadInfo(conversation_id: "41", root_id: "12", title: "t", created_by: "2", last_message_id: "22", unread_count: 2, read_message_id: "12")
        enter(store); await settled(store)
        store.openThread(info); await settled(store)
        store.seen(upTo: "21"); await pause(0.05); store.back(); await settled(store)
        store.openThread(info); await settled(store)
        XCTAssertEqual(store.openedUnreadCount, 1, "only what was not seen"); XCTAssertEqual(store.openedReadMark, "21")
        store.seen(upTo: "22"); await pause(0.05); store.back(); await settled(store)
        store.openThread(info)
        XCTAssertEqual(store.openedUnreadCount, 0); XCTAssertTrue(store.readingBottom)
    }

    /// Left further back than is kept, it shows the message it is about while the rest is read, not an empty screen.
    func testAThreadLeftFurtherBackThanIsKeptIsNotEmpty() async {
        serve(); rows = [1011, 1012, 1013]; replies = [1021, 1022]
        let store = await connected()
        enter(store); await settled(store)
        let info = ThreadInfo(conversation_id: "41", root_id: "1012", title: "t", created_by: "2")
        store.rememberReading(conversation: "41", thread: "1012", message: "1015", offset: 0)
        late = []
        store.openThread(info)
        XCTAssertEqual(ids(store), [1012])
        late = nil
    }

    func testAThreadIsKeptApartFromItsChannel() async {
        serve()
        let store = await connected()
        enter(store); await settled(store)
        thread(store); XCTAssertTrue(store.loading)
        XCTAssertEqual(ids(store), [12], "the message it is about is there before any answer")
        await settled(store)
        XCTAssertEqual(ids(store), [12, 21, 22])
        store.back()
        XCTAssertEqual(ids(store), [11, 12, 13, 14], "the channel is there as the thread closes")
        await settled(store)
        late = []
        thread(store)
        XCTAssertEqual(ids(store), [12, 21, 22]); XCTAssertFalse(store.loading)
        await pause(0.05); release(); await settled(store)
        XCTAssertEqual(ids(store), [12, 21, 22])
    }

    /// What is kept ends where the channel was left: a message that comes before the page would hide what lies between.
    func testALiveMessageWaitsForThePage() async {
        serve()
        let store = await connected()
        await seen(store)
        rows.append(15); late = []
        enter(store); await pause(0.05)
        rows.append(16); server.push(arrives(message(16, "41"), seq: 1)); await pause(0.05)
        XCTAssertEqual(ids(store), [11, 12, 13, 14])
        release()
        await wait("the page and what came") { self.ids(store) == [11, 12, 13, 14, 15, 16] }
    }

    func testItOpensAtItsFirstUnreadMessageAlsoWhenSomeOfItIsRead() async {
        serve()
        let store = await connected()
        await seen(store)
        rows.append(15); late = []
        enter(store, section("41", read: 12, last: 15)); await pause(0.05)
        // What is kept was read on the screen before the page came.
        store.markedRead(conversation: "41", message: "14")
        release(); await settled(store)
        XCTAssertEqual(store.openedUnreadCount, 3, "13, 14 and 15, as it was opened")
    }

    func testAChannelTakenAwayGoesFromTheScreenAndTheDevice() async throws {
        serve()
        let disk = MemoryHistoryStorage(), store = await connected(history: disk)
        enter(store); await settled(store); thread(store); await settled(store)
        store.back(); await settled(store); store.back(); await pause(0.05)
        await store.history.flush()
        XCTAssertTrue(try XCTUnwrap(disk.rows[HistoryCache.key(account)]).contains("m13"))
        refusal = 404
        enter(store); XCTAssertEqual(ids(store), [11, 12, 13, 14])
        await wait("off the screen") { store.messages.isEmpty }
        XCTAssertTrue(store.loading || store.nothingLoaded, "not «empty»")
        XCTAssertTrue(store.channelKept("41").isEmpty); XCTAssertTrue(store.channelKept("41", thread: "12").isEmpty, "its threads too")
        await pause(0.05); await store.history.flush()
        XCTAssertFalse(try XCTUnwrap(disk.rows[HistoryCache.key(account)]).contains("m13"))
    }

    func testAFailureOfTheNetworkLeavesWhatIsKept() async {
        serve()
        let store = await connected()
        await seen(store)
        refusal = 503
        enter(store); await pause(0.1)
        XCTAssertEqual(ids(store), [11, 12, 13, 14])
    }

    func testWhatIsKeptGoesWithTheCommunityAndWithTheChannel() async {
        serve()
        let store = await connected()
        await seen(store); XCTAssertEqual(store.channelKept("41").count, 4)
        store.keepSpace(Space(id: "40", title: "Club", sections: [section("42")]))
        XCTAssertTrue(store.channelKept("41").isEmpty, "the community does not show it any more")
        await seen(store); XCTAssertEqual(store.channelKept("41").count, 4)
        store.spaces([])
        XCTAssertTrue(store.channelKept("41").isEmpty, "not my community any more")
    }

    func testAMessageDeletedAfterTheChannelWasLeftDoesNotComeBack() async {
        serve()
        let store = await connected()
        await seen(store)
        store.keptDeleted("13", in: "41")
        XCTAssertEqual(store.channelKept("41").map(\.id), ["11", "12", "14"])
    }

    func testTheFileHasRoomForChannelsAndSigningOutTakesThem() async throws {
        let disk = MemoryHistoryStorage(), cache = HistoryCache(account: "a", storage: disk)
        cache.writeDelay = 0
        let chats = (1...30).map { chat(String($0)) }, long = String(repeating: "x", count: 30_000)
        for chat in chats { cache.save(self: "1", conversations: chats, open: chat.id, messages: [message(1, chat.id, long)], drafts: ["1": "draft"]) }
        for i in 100...140 { cache.keepChannel(String(i), space: "40", (1...60).map { message($0, String(i)) }) }
        await cache.flush()
        XCTAssertLessThanOrEqual(try XCTUnwrap(disk.rows["a"]).utf16.count, HistoryCache.maxChars)
        let read = await HistoryCache(account: "a", storage: disk).load(), channels = try XCTUnwrap(read.channels)
        XCTAssertEqual(channels.first?.scope, "140"); XCTAssertEqual(channels.first?.rows.count, 50)
        XCTAssertLessThanOrEqual(channels.count, HistoryCache.maxChannels); XCTAssertNotNil(read.histories["30"], "the chat last on screen")
        LocalData.signOut(account: "a", history: disk, temporary: false)
        let left = await HistoryCache(account: "a", storage: disk).load()
        XCTAssertNil(left.channels); XCTAssertEqual(left.drafts, ["1": "draft"])
    }
}
