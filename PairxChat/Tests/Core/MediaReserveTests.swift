import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// How quickly media come (MediaSpeed), on a clock that is moved by hand.
final class MediaSpeedEstimateTests: XCTestCase {
    private final class Line: @unchecked Sendable {
        private let lock = NSLock()
        private var time = 0.0, kind = MediaNetwork.wifi
        var now: Double { lock.withLock { time } }
        var network: MediaNetwork { get { lock.withLock { kind } } set { lock.withLock { kind = newValue } } }
        func pass(_ seconds: Double) { lock.withLock { time += seconds } }
    }
    private let line = Line()
    private func speed() -> MediaSpeed { MediaSpeed(clock: { [line] in line.now }, network: { [line] in line.network }) }
    private func load(_ speed: MediaSpeed, _ bytes: Int, in seconds: Double) { speed.began(); line.pass(seconds); speed.came(bytes); speed.ended() }

    func testTheEstimateMovesWithTheDownloads() throws {
        let speed = speed()
        XCTAssertNil(speed.now)
        load(speed, 1_000_000, in: 1)
        XCTAssertEqual(try XCTUnwrap(speed.now), 1_000_000, accuracy: 1)
        load(speed, 2_000_000, in: 1)
        XCTAssertEqual(try XCTUnwrap(speed.now), 1_300_000, accuracy: 1, "part of the way to the new one")
    }
    func testEachNetworkHasItsOwn() throws {
        let speed = speed()
        load(speed, 1_000_000, in: 1)
        line.network = .mobile
        XCTAssertNil(speed.now)
        load(speed, 500_000, in: 1)
        XCTAssertEqual(try XCTUnwrap(speed.now), 500_000, accuracy: 1)
        line.network = .wifi
        XCTAssertEqual(try XCTUnwrap(speed.now), 1_000_000, accuracy: 1)
    }
    func testDownloadsAtOnceAreMeasuredTogether() throws {
        let speed = speed()
        speed.began(); speed.began()
        line.pass(1)
        speed.came(200_000); speed.came(200_000)
        speed.ended(); speed.ended()
        XCTAssertEqual(try XCTUnwrap(speed.now), 400_000, accuracy: 1)
    }
    func testAThumbnailSaysNothingAndASlowLineIsNoticed() throws {
        let speed = speed()
        load(speed, 20_000, in: 0.5)
        XCTAssertNil(speed.now, "that was the wait for an answer")
        load(speed, 100_000, in: 4)
        XCTAssertEqual(try XCTUnwrap(speed.now), 25_000, accuracy: 1)
        load(speed, 0, in: 10)
        XCTAssertEqual(try XCTUnwrap(speed.now), 25_000, accuracy: 1, "without a network nothing came: that is not the line")
    }
    func testANetworkChangedOnTheWayBeginsAnew() {
        let speed = speed()
        speed.began(); line.pass(10)
        line.network = .mobile
        speed.came(1_000_000)
        speed.ended()
        XCTAssertNil(speed.now, "part of it came over the other one")
    }
}

/// Which chats are opened more (ChatHabits).
@MainActor final class ChatHabitsTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func day(_ days: Double) -> Date { start.addingTimeInterval(days * 86_400) }

    func testAnOpeningCountsHalfAsMuchAWeekLater() {
        let habits = ChatHabits(account: "a", storage: MemoryHistoryStorage())
        for _ in 0..<3 { habits.opened("1", now: start) }
        habits.opened("2", now: day(7)); habits.opened("3", now: day(7)); habits.opened("3", now: day(7))
        XCTAssertEqual(habits.first(5, now: day(7)), ["3", "1", "2"], "2, 1.5 and 1")
        habits.opened("2", now: day(21))
        XCTAssertEqual(habits.first(2, now: day(21)), ["2", "3"])
        XCTAssertEqual(habits.first(0, now: day(21)), [])
    }
    func testItIsTheAccountsAndGoesWithIt() {
        let storage = MemoryHistoryStorage()
        let habits = ChatHabits(account: "a", storage: storage)
        habits.opened("1", now: start); habits.spend(100, now: start)
        XCTAssertEqual(ChatHabits(account: "a", storage: storage).first(5, now: start), ["1"], "kept for the next launch")
        XCTAssertEqual(ChatHabits(account: "a", storage: storage).spent(now: start), 100)
        XCTAssertEqual(ChatHabits(account: "b", storage: storage).first(5, now: start), [])
        LocalData.signOut(account: "a", history: storage, temporary: false)
        XCTAssertTrue(storage.rows.isEmpty)
    }
    func testNothingIsWrittenOnceSignedOut() {
        let storage = MemoryHistoryStorage(), cache = HistoryCache(account: "a", storage: storage), habits = cache.habits
        habits.opened("1", now: start)
        XCTAssertFalse(storage.rows.isEmpty)
        LocalData.signOut(account: "a", history: storage, temporary: false)
        habits.opened("1", now: start)
        XCTAssertTrue(storage.rows.isEmpty)
    }
    func testADamagedFileIsAnEmptyOne() {
        let storage = MemoryHistoryStorage()
        storage.rows[ChatHabits.key("a")] = "{"
        XCTAssertEqual(ChatHabits(account: "a", storage: storage).first(5, now: start), [])
    }
    func testTheDaysBytes() {
        let habits = ChatHabits(account: "a", storage: MemoryHistoryStorage())
        habits.spend(100, now: start); habits.spend(50, now: day(0.9))
        XCTAssertEqual(habits.spent(now: day(0.99)), 150)
        XCTAssertEqual(habits.spent(now: day(1)), 0)
        habits.spend(7, now: day(1.5))
        XCTAssertEqual(habits.spent(now: day(2)), 7)
        XCTAssertEqual(habits.spent(now: start), 7, "a clock put back does not begin a new day")
    }
}

/// When the smart reserve works and what it takes.
@MainActor final class MediaReserveTests: XCTestCase {
    private let megabyte: Int64 = 1 << 20
    private var defaults: UserDefaults!, suite = ""
    private var autoload: MediaAutoload!, habits: ChatHabits!
    private var phone = MediaReserveTests.phone, items: [MediaReserve.Item] = [], here: Set<String> = [], counted: Int64 = 0, asked: [Int] = []
    private let fetched = Fetched()

    private static var phone: MediaReserve.Phone {
        MediaReserve.Phone(network: .wifi, busy: false, battery: 0.5, charging: false, lowPower: false, free: 10 << 30, limit: 0, speed: 5_000_000)
    }
    /// What was fetched; one named in `held` waits until it is stopped, one in `bad` fails.
    private final class Fetched: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = [], wants: [FetchWant] = [], waits: Set<String> = [], fails: Set<String> = []
        var all: [String] { lock.withLock { log } }
        var urgencies: [FetchWant] { lock.withLock { wants } }
        var held: Set<String> { get { lock.withLock { waits } } set { lock.withLock { waits = newValue } } }
        var bad: Set<String> { get { lock.withLock { fails } } set { lock.withLock { fails = newValue } } }
        func fetch(_ item: MediaReserve.Item) async throws {
            lock.withLock { log.append(item.object); wants.append(FetchWant.current) }
            if bad.contains(item.object) { throw ChatError.server(code: 404, message: "") }
            while held.contains(item.object) { try await Task.sleep(nanoseconds: 1_000_000) }
        }
    }

    override func setUp() async throws {
        suite = "media-reserve-" + UUID().uuidString; defaults = UserDefaults(suiteName: suite)
        autoload = MediaAutoload(defaults: defaults); autoload.network = .wifi
        habits = ChatHabits(account: "a", storage: MemoryHistoryStorage())
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func reserve(_ now: @escaping () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) }) -> MediaReserve {
        let source = MediaReserve.Source(phone: { self.phone }, used: { self.counted }, items: { count in self.asked.append(count); return self.items },
                                         has: { self.here.contains($0.object) }, fetch: { [fetched] in try await fetched.fetch($0) })
        // Its clock stands: only `round` does anything.
        return MediaReserve(habits: habits, source: source, autoload: autoload, now: now, sleep: { _ in try await Task.sleep(nanoseconds: 60_000_000_000) })
    }
    private func photo(_ name: String, _ size: Int64 = 1_000) -> MediaReserve.Item { .init(object: name, size: size, video: false) }
    private func video(_ name: String, _ size: Int64) -> MediaReserve.Item { .init(object: name, size: size, video: true) }
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<3000 where !condition() { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(condition())
    }

    private let rule = MediaRules.builtIn.reserve
    private func room(_ change: (inout MediaReserve.Phone) -> Void = { _ in }, spent: Int64 = 0) -> MediaReserve.Room? {
        var phone = Self.phone
        change(&phone)
        return MediaReserve.room(phone, rule, spent: spent)
    }

    func testEachConditionHoldsIt() {
        XCTAssertEqual(room(), MediaReserve.Room(bytes: 200 * megabyte, videos: true))
        for network in [MediaNetwork.mobile, .saver, nil] { XCTAssertNil(room { $0.network = network }) }
        XCTAssertNil(room { $0.busy = true }, "a call, something going up, another download")
        XCTAssertNil(room { $0.lowPower = true })
        XCTAssertNil(room { $0.battery = 0.19 })
        XCTAssertNotNil(room { $0.battery = 0.2 })
        XCTAssertNotNil(room { $0.battery = 0.05; $0.charging = true })
        XCTAssertNil(room { $0.lowPower = true; $0.charging = true })
        XCTAssertNil(room { $0.free = 1 << 30 })
        XCTAssertNil(room { $0.free = nil })
        XCTAssertEqual(room { $0.free = (1 << 30) + 5 }?.bytes, 5, "the last gigabyte is not touched")
        XCTAssertNil(room(spent: 200 * megabyte))
        XCTAssertEqual(room(spent: 150 * megabyte)?.bytes, 50 * megabyte)
        var off = rule; off.enabled = false
        XCTAssertNil(MediaReserve.room(Self.phone, off, spent: 0))
    }
    func testTheCacheIsFilledToFourFifthsAndNoMore() {
        XCTAssertNil(room { $0.limit = 1_000; $0.used = 800 })
        XCTAssertEqual(room { $0.limit = 1_000; $0.used = 700 }?.bytes, 100)
        XCTAssertNotNil(room { $0.limit = 0; $0.used = 1 << 40 }, "no limit was chosen")
    }
    func testASlowNetworkBringsPhotosOnly() {
        XCTAssertEqual(room { $0.speed = 256 * 1024 - 1 }?.videos, false)
        XCTAssertEqual(room { $0.speed = 256 * 1024 }?.videos, true)
        XCTAssertEqual(room { $0.speed = nil }?.videos, true, "not measured is not slow")
    }

    func testItFetchesOneAfterAnotherAsTheReserve() async {
        items = [photo("a"), video("b", 20 * megabyte), video("long", 20 * megabyte + 1), photo("c")]; here = ["a"]
        let reserve = reserve()
        var came = await reserve.round()
        XCTAssertTrue(came); XCTAssertEqual(fetched.all, ["b"])
        here.insert("b")
        came = await reserve.round()
        XCTAssertTrue(came); XCTAssertEqual(fetched.all, ["b", "c"], "a long video waits for a tap")
        here.insert("c")
        came = await reserve.round()
        XCTAssertFalse(came)
        XCTAssertEqual(fetched.urgencies, [.reserve, .reserve])
        XCTAssertEqual(Set(asked), [5], "so many chats as the rules say")
        XCTAssertEqual(habits.spent(now: Date(timeIntervalSince1970: 1_800_000_000)), 20 * megabyte + 1_000)
    }
    func testNothingIsLookedForWhileItMayNotWork() async {
        items = [photo("a")]; phone.busy = true
        let came = await reserve().round()
        XCTAssertFalse(came); XCTAssertTrue(asked.isEmpty); XCTAssertTrue(fetched.all.isEmpty)
    }
    func testOnlyWhatFitsIsTaken() async {
        items = [video("big", 10 * megabyte), photo("small")]
        phone.limit = 100 * megabyte; counted = 75 * megabyte
        let came = await reserve().round()
        XCTAssertTrue(came); XCTAssertEqual(fetched.all, ["small"])
    }
    func testTheDayEnds() async {
        items = [video("a", 15 * megabyte), video("b", 15 * megabyte)]
        autoload.served(Data(#"{"version":1,"reserve":{"daily_bytes":20971520}}"#.utf8))
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let reserve = reserve { now }
        var came = await reserve.round()
        XCTAssertTrue(came)
        here = ["a"]
        came = await reserve.round()
        XCTAssertFalse(came, "15 of 20 MB are spent")
        now += 86_400
        came = await reserve.round()
        XCTAssertTrue(came); XCTAssertEqual(fetched.all, ["a", "b"])
    }
    func testThePersonsChoicesHoldForItToo() async {
        items = [photo("a"), video("b", megabyte)]
        autoload.choices[.wifi] = MediaChoices.Network(photos: false)
        var came = await reserve().round()
        XCTAssertTrue(came); XCTAssertEqual(fetched.all, ["b"])
        autoload.choices[.wifi] = MediaChoices.Network(off: true)
        came = await reserve().round()
        XCTAssertFalse(came)
    }
    func testOffWiFiItStopsAndGoesOnLater() async throws {
        items = [photo("a")]; fetched.held = ["a"]
        let reserve = reserve(), first = Task { await reserve.round() }
        try await until { fetched.all.count == 1 }
        autoload.network = .mobile
        reserve.networkChanged()
        let stopped = await first.value
        XCTAssertFalse(stopped, "the rules let photos in on a mobile network, the reserve does not")
        autoload.network = .wifi; fetched.held = []
        let came = await reserve.round()
        XCTAssertTrue(came); XCTAssertEqual(fetched.all, ["a", "a"])
        XCTAssertEqual(habits.spent(now: Date(timeIntervalSince1970: 1_800_000_000)), 1_000, "counted once")
    }
    func testWhatIsNotThereIsNotAskedForAgain() async {
        items = [photo("a"), photo("b")]; fetched.bad = ["a"]
        let reserve = reserve()
        var came = await reserve.round()
        XCTAssertFalse(came)
        came = await reserve.round()
        XCTAssertTrue(came); XCTAssertEqual(fetched.all, ["a", "b"])
    }
    func testItWorksOnlyBetweenStartAndStop() async throws {
        items = [photo("a")]; fetched.held = ["a"]
        let reserve = reserve()
        reserve.start(); reserve.start()
        try await until { fetched.all.count == 1 }
        reserve.stop()
        reserve.start()
        try await until { fetched.all.count == 2 }
        reserve.stop()
    }

    func testAMessageGivesOnlyPhotosAndShortVideos() {
        func file(_ kind: String, round: Bool? = nil) -> MediaFile {
            MediaFile(object: UUID().uuidString.lowercased(), key: Data(repeating: 1, count: 32).base64EncodedString(), sha256: Data(repeating: 2, count: 32).base64EncodedString(),
                      size: 10, kind: kind, mime: "application/octet-stream", round: round)
        }
        XCTAssertEqual(MediaReserve.Item(file("photo"))?.video, false)
        XCTAssertEqual(MediaReserve.Item(file("video"))?.video, true)
        for item in [file("video", round: true), file("voice"), file("file")] { XCTAssertNil(MediaReserve.Item(item)) }
        var broken = file("photo"); broken.key = "x"
        XCTAssertNil(MediaReserve.Item(broken))
    }
}

/// What of the chats the reserve takes: the unread messages this device has, of the chats opened most.
@MainActor final class ReserveItemsTests: ScriptedChatCase {
    override var account: String { "reserve-account" }
    private func file(_ kind: String = "photo") -> MediaFile {
        MediaFile(object: UUID().uuidString.lowercased(), key: Data(repeating: 1, count: 32).base64EncodedString(), sha256: Data(repeating: 2, count: 32).base64EncodedString(),
                  size: 1_000, kind: kind, mime: kind == "photo" ? "image/jpeg" : "video/mp4")
    }
    private func carrying(_ file: MediaFile, _ id: Int, _ chat: String, from sender: String = "2") -> Message {
        var row = message(id, chat, from: sender)
        row.file = file
        return row
    }
    private func row(_ id: String, unread: Int, last: String, read: String?) -> Conversation {
        var row = chat(id, unread: unread, last: last)
        row.read_id = read
        return row
    }

    func testUnreadMediaOfTheChatsOpenedMostTheNewestFirst() async {
        let files = (0..<6).map { file($0 == 2 ? "video" : "photo") }
        let first = [carrying(files[0], 1, "100"), carrying(files[1], 2, "100"), carrying(files[2], 3, "100"), carrying(files[3], 4, "100", from: "1")]
        let second = [carrying(files[4], 5, "110")], third = [carrying(files[5], 6, "120")]
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.row("100", unread: 2, last: "4", read: "1"), self.row("110", unread: 1, last: "5", read: "4"), self.row("120", unread: 1, last: "6", read: "5"))
            case "messages":
                let rows = ["100": first, "110": second, "120": third][params["conversation_id"] as? String ?? ""] ?? []
                return ["messages": rows.map { self.json($0) }, "next_cursor": ""] as [String: Any]
            default: return [String: Any]()
            }
        }
        let store = await connected()
        await wait("the histories") { ["100", "110", "120"].allSatisfy { !store.history.messages($0).isEmpty } }
        let asked = server.count("messages")
        store.history.habits.opened("110"); store.history.habits.opened("100"); store.history.habits.opened("100")
        let items = await store.reserveItems(chats: 5)
        XCTAssertEqual(items.map(\.object), [files[2], files[1], files[4]].map(\.object), "not the read one, not mine, not of a chat never opened")
        XCTAssertEqual(items.map(\.video), [true, false, false])
        let one = await store.reserveItems(chats: 1)
        XCTAssertEqual(one.count, 2)
        XCTAssertEqual(server.count("messages"), asked, "no history is asked for")
    }

    func testAProtectedChatsMediaComeFromTheArchive() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("reserve-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = try XCTUnwrap(SealedArchive.open(folder: folder, key: Data(repeating: 1, count: 32)))
        let history = MemoryHistoryStorage(), photo = file()
        var block = message(7, "130", "")
        block.client_message_id = "e7"; block.sealed = SealedBlock(block: "AQID", group_id: "Zw==", ring_version: 1, entry_id: "e7")
        let sealed = block
        try archive.keep(sealed, content: SealedContent(sentAt: 1, text: "тайное слово", files: [photo]))
        var protected = row("130", unread: 1, last: "7", read: "6")
        protected.e2ee_since = "1"
        let listed = protected
        server.answer = { [unowned self] op, _ in op == "list" ? self.list(listed) : op == "messages" ? ["messages": [self.json(sealed)], "next_cursor": ""] as [String: Any] : [String: Any]() }
        let store = await connected(history: history)
        store.history.habits.opened("130")
        var items = await store.reserveItems(chats: 5)
        XCTAssertTrue(items.isEmpty, "without the archive nothing is known of it")
        store.readKept(archive)
        items = await store.reserveItems(chats: 5)
        XCTAssertEqual(items.map(\.object), [photo.object])
        await store.history.flush()
        let kept = history.rows.values.joined()
        XCTAssertFalse(kept.contains("тайное")); XCTAssertFalse(kept.contains(photo.key)); XCTAssertFalse(kept.contains(photo.object))
    }

    func testOpeningsAreCountedOnlyWhereAReserveIsKept() async {
        server.answer = { [unowned self] op, params in
            op == "list" ? self.list(self.chat("100"), self.chat("110")) : self.page(1...1, params["conversation_id"] as? String ?? "100")
        }
        let store = await connected()
        store.open(id: "100")
        XCTAssertEqual(store.history.habits.first(5), [])
        store.keepsHabits = true
        store.open(id: "110")
        XCTAssertEqual(store.history.habits.first(5), ["110"])
    }
}
