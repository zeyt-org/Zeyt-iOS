import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// The order media is fetched in: what goes, what waits, what stops and goes
/// on, and who gets the file.
final class MediaDispatcherTests: XCTestCase {
    /// Downloads that go on until they are let go, with what became of them.
    private final class Source: @unchecked Sendable {
        private let lock = NSLock()
        private var ready: Set<String> = [], log: [String] = []
        var events: [String] { lock.withLock { log } }
        func count(_ event: String) -> Int { events.filter { $0 == event }.count }
        func note(_ event: String) { lock.withLock { log.append(event) } }
        func finish(_ name: String) { lock.withLock { _ = ready.insert(name) } }
        private func isReady(_ name: String) -> Bool { lock.withLock { ready.contains(name) } }

        func work(_ name: String) async throws {
            note("+" + name)
            while !isReady(name) {
                do { try await Task.sleep(nanoseconds: 1_000_000) } catch { note("-" + name); throw error }
            }
            note("=" + name)
        }
        func file(_ name: String) async throws -> URL {
            try await work(name)
            let url = EncryptedMedia.temporary("plain")
            try Data(name.utf8).write(to: url)
            return url
        }
    }

    /// A clock that stands until it is moved.
    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var pauses: [TimeInterval] = [], gone = false
        var asked: [TimeInterval] { lock.withLock { pauses } }
        func pass() { lock.withLock { gone = true } }
        func sleep(_ seconds: TimeInterval) async throws {
            lock.withLock { pauses.append(seconds) }
            while !lock.withLock({ gone }) { try await Task.sleep(nanoseconds: 1_000_000) }
        }
    }

    private let source = Source()

    private func until(_ what: String = "", _ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<3000 where !condition() { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(condition(), what + " \(source.events)", line: line)
    }

    private func load(_ name: String, _ want: FetchWant, in dispatcher: MediaDispatcher, small: Bool = false, progress: MediaDispatcher.Progress? = nil) -> Task<URL, Error> {
        FetchWant.$current.withValue(want) {
            Task { [source] in try await dispatcher.file(name, small: small, progress: progress) { _ in try await source.file(name) } }
        }
    }

    private func text(_ task: Task<URL, Error>) async throws -> String {
        let file = try await task.value
        defer { try? FileManager.default.removeItem(at: file) }
        return String(decoding: try Data(contentsOf: file), as: UTF8.self)
    }

    // MARK: The plan

    private func item(_ want: FetchWant, _ order: Int, small: Bool = false, running: Bool = false) -> MediaDispatcher.Item {
        MediaDispatcher.Item(id: UUID(), want: want, small: small, running: running, order: order)
    }
    /// The places in `items` of those that go.
    private func goes(_ items: [MediaDispatcher.Item], call: Bool = false, upload: Bool = false) -> [Int] {
        let chosen = MediaDispatcher.plan(items, call: call, upload: upload)
        return items.indices.filter { chosen.contains(items[$0].id) }
    }

    func testOfEqualsTheLastAskedForGoesFirstAndNoneIsStoppedForThem() {
        let waiting = (0..<6).map { item(.shown, $0) }
        XCTAssertEqual(goes(waiting), [2, 3, 4, 5])
        let running = (0..<4).map { item(.shown, $0, running: true) }
        XCTAssertEqual(goes(running + [item(.shown, 9)]), [0, 1, 2, 3])
    }

    func testWhatIsOpenedNeverWaitsAndLeavesOnePlaceToTheScreen() {
        let opened = (0..<5).map { item(.opened, $0) }
        XCTAssertEqual(goes(opened), [1, 2, 3, 4])
        let going = (0..<4).map { item(.opened, $0, running: true) }
        XCTAssertEqual(goes(going + [item(.opened, 9)]), [1, 2, 3, 4], "a fifth takes the place of the first")
        XCTAssertEqual(goes(going + [item(.opened, 9, small: true)]), [0, 1, 2, 3, 4])
        XCTAssertEqual(goes([item(.shown, 9, running: true), item(.next, 10, running: true), item(.opened, 0)]), [0, 2], "nothing less urgent holds it up")
        XCTAssertEqual(goes([item(.opened, 0), item(.shown, 1, running: true), item(.shown, 2), item(.next, 3, running: true), item(.reserve, 4, running: true)]), [0, 1])
    }

    func testThumbnailsHavePlacesOfTheirOwn() {
        let photos = (0..<4).map { item(.shown, $0, running: true) }, small = (4..<10).map { item(.shown, $0, small: true) }
        XCTAssertEqual(goes(photos + small), [0, 1, 2, 3, 6, 7, 8, 9])
        XCTAssertEqual(goes([item(.opened, 0), item(.shown, 1, small: true), item(.next, 2, small: true)]), [0, 1])
    }

    func testWhatIsNeededInAMomentTakesTwoPlacesAndMakesWay() {
        XCTAssertEqual(goes((0..<3).map { item(.next, $0) }), [1, 2])
        let next = [item(.next, 0, running: true), item(.next, 1, running: true)]
        XCTAssertEqual(goes(next + (2..<5).map { item(.shown, $0) }), [1, 2, 3, 4], "the screen goes first")
        XCTAssertEqual(goes((0..<3).map { item(.next, $0, running: true) }), [0, 1, 2], "less urgent on the way, none is stopped for nobody")
    }

    func testTheReserveGoesAloneAndOnlyWhenNothingElseIsAskedFor() {
        XCTAssertEqual(goes([item(.reserve, 0), item(.reserve, 1)]), [1])
        XCTAssertEqual(goes([item(.reserve, 0, running: true), item(.shown, 1, small: true)]), [1])
        XCTAssertEqual(goes([item(.reserve, 0, running: true)], upload: true), [])
        XCTAssertEqual(goes([item(.next, 0)], upload: true), [0])
    }

    func testDuringACallOnlyTheScreenAndWhatIsOpenedAreFetched() {
        XCTAssertEqual(goes([item(.reserve, 0)], call: true), [])
        XCTAssertEqual(goes([item(.next, 0, running: true), item(.shown, 1)], call: true), [1])
        XCTAssertEqual(goes([item(.opened, 0)], call: true), [0])
    }

    // MARK: On the way

    func testWhatIsStoppedGoesOnByItself() async throws {
        let dispatcher = MediaDispatcher()
        let video = load("video", .next, in: dispatcher)
        try await until { source.count("+video") == 1 }
        let photo = load("photo", .opened, in: dispatcher)
        try await until { source.count("+photo") == 1 && source.count("-video") == 1 }
        XCTAssertEqual(source.count("+video"), 1, "it waits")
        source.finish("photo")
        let photoText = try await text(photo)
        XCTAssertEqual(photoText, "photo")
        try await until { source.count("+video") == 2 }
        source.finish("video")
        let videoText = try await text(video)
        XCTAssertEqual(videoText, "video")
    }

    /// The download is told that it was stopped for something else, not given up: it keeps its bytes then.
    func testAStoppedDownloadKnowsItIsToGoOn() async throws {
        let dispatcher = MediaDispatcher(), source = source
        let video = FetchWant.$current.withValue(.next) {
            Task { try await dispatcher.file("video") { _ in
                do { return try await source.file("video") } catch { source.note(FetchLine.current?.left == true ? "kept" : "dropped"); throw error }
            } }
        }
        try await until { source.count("+video") == 1 }
        let photo = load("photo", .opened, in: dispatcher)
        try await until { source.count("kept") == 1 }
        photo.cancel(); _ = try? await photo.value
        try await until { source.count("+video") == 2 }
        video.cancel(); _ = try? await video.value
        try await until { source.count("kept") == 2 }
        XCTAssertEqual(source.count("dropped"), 0)
    }

    func testTheMostImpatientDecidesAndLeavesItsUrgencyWithIt() async throws {
        let dispatcher = MediaDispatcher()
        let ahead = load("a", .next, in: dispatcher)
        try await until { source.count("+a") == 1 }
        let tapped = load("a", .opened, in: dispatcher)
        try await until { dispatcher.waiters(of: "a") == 2 }
        let other = load("b", .next, in: dispatcher)
        try await until { dispatcher.waits(for: "b") }
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(source.events, ["+a"], "one download, and the other stands while it is opened")
        tapped.cancel()
        do { _ = try await tapped.value; XCTFail("it has left") } catch { XCTAssertTrue(error is CancellationError) }
        try await until { source.count("+b") == 1 }
        XCTAssertEqual(source.count("-a"), 0)
        source.finish("a"); source.finish("b")
        let aheadText = try await text(ahead)
        XCTAssertEqual(aheadText, "a")
        let otherText = try await text(other)
        XCTAssertEqual(otherText, "b")
    }

    func testAWishChangesOnTheWay() async throws {
        let dispatcher = MediaDispatcher(), source = source, wish = FetchWish(.next)
        let page = FetchWish.$current.withValue(wish) { Task { try await dispatcher.file("page") { _ in try await source.file("page") } } }
        try await until { source.count("+page") == 1 }
        let opened = load("opened", .opened, in: dispatcher)
        try await until { source.count("-page") == 1 }
        // The viewer has turned to it.
        wish.want = .opened
        try await until { source.count("+page") == 2 }
        XCTAssertEqual(source.count("-opened"), 0)
        source.finish("page"); source.finish("opened")
        _ = try await text(page); _ = try await text(opened)
    }

    func testWhatIsOpenedOnTheWayIsTheLastAskedFor() async throws {
        let dispatcher = MediaDispatcher(), source = source, wish = FetchWish(.next)
        let page = FetchWish.$current.withValue(wish) { Task { try await dispatcher.file("page") { _ in try await source.file("page") } } }
        try await until { source.count("+page") == 1 }
        var opened: [Task<URL, Error>] = []
        for name in ["1", "2", "3", "4"] {
            opened.append(load(name, .opened, in: dispatcher))
            try await until { source.count("+" + name) == 1 }
        }
        wish.want = .opened
        try await until { source.count("+page") == 2 && source.count("-1") == 1 }
        source.finish("page")
        _ = try await text(page)
        try await until { source.count("+1") == 2 }
        for name in ["1", "2", "3", "4"] { source.finish(name) }
        for task in opened { _ = try await text(task) }
    }

    func testTheReserveStandsWhileAFileGoesUpAndDuringACall() async throws {
        let dispatcher = MediaDispatcher()
        dispatcher.upload(true); dispatcher.upload(true)
        let reserve = load("r", .reserve, in: dispatcher)
        try await until { dispatcher.waits(for: "r") }
        dispatcher.upload(false)
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(source.events, [])
        dispatcher.upload(false)
        try await until { source.count("+r") == 1 }
        dispatcher.inCall = true
        try await until { source.count("-r") == 1 }
        dispatcher.inCall = false
        try await until { source.count("+r") == 2 }
        source.finish("r")
        _ = try await text(reserve)
    }

    /// A download the network refused leaves its place while it waits, and asks for a turn again.
    func testARetryWaitsForItsTurn() async throws {
        let clock = Clock(), dispatcher = MediaDispatcher(sleep: { try await clock.sleep($0) }), source = source
        let poor = FetchWant.$current.withValue(.reserve) {
            Task { try await dispatcher.file("poor") { _ in
                source.note("try")
                try await FetchLine.pause(7)
                source.note("again")
                return try await source.file("poor")
            } }
        }
        try await until { clock.asked == [7] }
        let other = load("other", .reserve, in: dispatcher)
        try await until { source.count("+other") == 1 }
        clock.pass()
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(source.count("again"), 0, "the place is taken")
        source.finish("other"); source.finish("poor")
        _ = try await text(other)
        let poorText = try await text(poor)
        XCTAssertEqual(poorText, "poor")
        XCTAssertEqual(source.count("try"), 1)
    }

    func testAFileTheStorageHasNotIsAskedForAgainOnlyByATap() async throws {
        let dispatcher = MediaDispatcher(), source = source
        let missing: MediaDispatcher.Fetch = { _ in source.note("asked"); throw ChatError.server(code: 404, message: "") }
        for _ in 0..<2 {
            do { _ = try await dispatcher.file("x", fetch: missing); XCTFail("there is none") } catch { XCTAssertEqual((error as? ChatError)?.code, 404) }
        }
        XCTAssertEqual(source.count("asked"), 1); XCTAssertTrue(dispatcher.isGone("x"))
        source.finish("x")
        _ = try await text(load("x", .opened, in: dispatcher))
        XCTAssertFalse(dispatcher.isGone("x"))
    }

    func testOtherDownloadsTakeTurnsToo() async throws {
        let dispatcher = MediaDispatcher(), source = source
        let segment = FetchWant.$current.withValue(.reserve) { Task { try await dispatcher.run { try await source.work("segment"); return 7 } } }
        try await until { source.count("+segment") == 1 }
        let photo = load("photo", .shown, in: dispatcher)
        try await until { source.count("-segment") == 1 }
        source.finish("photo"); source.finish("segment")
        _ = try await text(photo)
        let value = try await segment.value
        XCTAssertEqual(value, 7)
    }

    // MARK: The requests of one video

    private func request(_ name: String, of group: FetchGroup, _ wish: FetchWish = FetchWish(.opened), in dispatcher: MediaDispatcher) -> Task<Void, Error> {
        FetchWish.$current.withValue(wish) { Task { [source] in try await dispatcher.run(in: group) { try await source.work(name) } } }
    }

    func testAVideosRequestsNeverStopEachOtherNorAFileOpenedBesideThem() async throws {
        let dispatcher = MediaDispatcher(), video = FetchGroup(), names = (0..<6).map { "v\($0)" }
        var tasks: [Task<Void, Error>] = []
        for name in names {
            tasks.append(request(name, of: video, in: dispatcher))
            try await until { source.count("+" + name) == 1 }
        }
        let files = ["1", "2", "3"].map { load($0, .opened, in: dispatcher) }
        try await until { ["+1", "+2", "+3"].allSatisfy { source.count($0) == 1 } }
        tasks.append(request("v6", of: video, in: dispatcher))
        try await until { source.count("+v6") == 1 }
        XCTAssertTrue(source.events.allSatisfy { $0.hasPrefix("+") }, "all of them take one place: \(source.events)")
        for name in names + ["v6", "1", "2", "3"] { source.finish(name) }
        for task in tasks { try await task.value }
        for file in files { _ = try await text(file) }
    }

    func testOfFiveVideosTheFirstWaitsWholeAndGoesOn() async throws {
        let dispatcher = MediaDispatcher(), videos = (0..<5).map { _ in FetchGroup() }
        var tasks: [Task<Void, Error>] = []
        for (number, video) in videos.enumerated() {
            for part in ["a", "b"] {
                tasks.append(request("\(number)\(part)", of: video, in: dispatcher))
                try await until { source.count("+\(number)\(part)") == 1 }
            }
        }
        try await until { source.count("-0a") == 1 && source.count("-0b") == 1 }
        XCTAssertEqual(source.events.filter { $0.hasPrefix("-") }.count, 2, "only the first one stands")
        // Its next request waits with it: it does not make it the last asked for.
        tasks.append(request("0c", of: videos[0], in: dispatcher))
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(source.count("+0c"), 0)
        source.finish("4a")
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(source.count("+0a"), 1, "the place is free with the last of its requests")
        source.finish("4b")
        try await until { source.count("+0a") == 2 && source.count("+0b") == 2 && source.count("+0c") == 1 }
        for number in 0..<4 { source.finish("\(number)a"); source.finish("\(number)b") }
        source.finish("0c")
        for task in tasks { try await task.value }
    }

    func testAVideoIsAsUrgentAsItsMostImpatientRequest() async throws {
        let dispatcher = MediaDispatcher(), video = FetchGroup(), wishes = [FetchWish(.next), FetchWish(.reserve)]
        let tasks = [request("a", of: video, wishes[0], in: dispatcher), request("b", of: video, wishes[1], in: dispatcher)]
        try await until { source.count("+a") == 1 && source.count("+b") == 1 }
        let file = load("file", .opened, in: dispatcher)
        try await until { source.count("-a") == 1 && source.count("-b") == 1 && source.count("+file") == 1 }
        wishes[1].want = .opened
        try await until { source.count("+a") == 2 && source.count("+b") == 2 }
        XCTAssertEqual(source.count("-file"), 0)
        for name in ["a", "b", "file"] { source.finish(name) }
        for task in tasks { try await task.value }
        _ = try await text(file)
    }

    func testWhatBecomesLessUrgentInOneStepIsNotStopped() async throws {
        let dispatcher = MediaDispatcher(), source = source, video = FetchGroup(), wishes = (0..<6).map { _ in FetchWish(.opened) }
        // Three requests of a video and three downloads on their own.
        var tasks: [Task<Void, Error>] = []
        for (number, wish) in wishes.enumerated() {
            if number < 3 { tasks.append(request("\(number)", of: video, wish, in: dispatcher)); continue }
            tasks.append(FetchWish.$current.withValue(wish) { Task { try await dispatcher.run { try await source.work("\(number)") } } })
        }
        try await until { (0..<6).allSatisfy { source.count("+\($0)") == 1 } }
        dispatcher.together { for wish in wishes { wish.want = .next } }
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertTrue(source.events.allSatisfy { $0.hasPrefix("+") }, "\(source.events)")
        for number in 0..<6 { source.finish("\(number)") }
        for task in tasks { try await task.value }
    }

    // MARK: Another account

    func testAnotherAccountLetsEverybodyGoAndTakesNothingLate() async throws {
        let dispatcher = MediaDispatcher(), source = source
        let running = load("running", .opened, in: dispatcher)
        try await until { source.count("+running") == 1 }
        let waiting = load("waiting", .reserve, in: dispatcher)
        // It does not hear that it was stopped, and brings its answer after that.
        let deaf = FetchWant.$current.withValue(.opened) {
            Task { try await dispatcher.run { source.note("+deaf"); _ = await Task.detached { try? await source.work("answer") }.value; return 1 } }
        }
        try await until { source.count("+answer") == 1 && dispatcher.waits(for: "waiting") }
        dispatcher.stop()
        for task in [running, waiting] {
            do { _ = try await task.value; XCTFail("another account") } catch { XCTAssertTrue(error is CancellationError) }
        }
        source.finish("answer")
        do { _ = try await deaf.value; XCTFail("a late answer") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertFalse(dispatcher.waits(for: "running")); XCTAssertEqual(source.count("+waiting"), 0)
        // The next account's downloads go.
        source.finish("new")
        _ = try await text(load("new", .shown, in: dispatcher))
    }

    /// Asked for while the one before is putting it in its place, and again after that: it comes once, and each has its own file.
    func testAFileBeingPutInItsPlaceDoesNotComeAgain() async throws {
        let dispatcher = MediaDispatcher(), source = source, place = EncryptedMedia.temporary("plain")
        defer { try? FileManager.default.removeItem(at: place) }
        let here: @Sendable () -> URL? = { FileManager.default.fileExists(atPath: place.path) ? place : nil }
        source.finish("a")
        let first = Task {
            try await dispatcher.file("a", fetch: { _ in try await source.file("a") }, here: here) { file -> String in
                try await source.work("placing")
                try FileManager.default.moveItem(at: file, to: place)
                return "first"
            }
        }
        try await until { source.count("+placing") == 1 }
        XCTAssertFalse(dispatcher.waits(for: "a"))
        let ask: @Sendable () async throws -> String = {
            try await dispatcher.file("a", fetch: { _ in try await source.file("a") }, here: here) { file in
                defer { try? FileManager.default.removeItem(at: file) }
                return String(decoding: try Data(contentsOf: file), as: UTF8.self)
            }
        }
        let second = Task { try await ask() }
        try await until { dispatcher.waits(for: "a") }
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(source.count("+a"), 1, "it waits for the first to put it in its place")
        source.finish("placing")
        let one = try await first.value, two = try await second.value, three = try await ask()
        XCTAssertEqual([one, two, three], ["first", "a", "a"]); XCTAssertEqual(source.count("+a"), 1)
        XCTAssertNotNil(here(), "the kept one stays")
    }

    /// One who could not put it in its place holds up nobody: the next brings it.
    func testAFileThatWasNotKeptComesAgain() async throws {
        let dispatcher = MediaDispatcher(), source = source
        source.finish("b")
        for _ in 1...2 {
            do {
                _ = try await dispatcher.file("b", fetch: { _ in try await source.file("b") }, here: { nil }) { file -> String in
                    try? FileManager.default.removeItem(at: file)
                    throw URLError(.cannotCreateFile)
                }
                XCTFail("it was not kept")
            } catch { XCTAssertTrue(error is URLError) }
        }
        XCTAssertEqual(source.count("+b"), 2)
    }

    func testAStoryThatCameForTheLastAccountIsNotKept() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("story-account-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let media = EncryptedMedia(), key = "\(UUID().uuidString.lowercased()).jpg", object = String(key.dropLast(4))
        EncryptedFiles.shared.remember(MediaFile(object: object, key: Data(count: 32).base64EncodedString(), sha256: Data(count: 32).base64EncodedString(),
                                                 size: 10, kind: "photo", mime: "image/jpeg"))
        let cache = StoryMediaCache(directory: folder, origin: nil, media: media), source = source
        // A download that ends by hand, and the cache joined to it.
        let held = Task { try await media.dispatcher.file(object) { _ in try await source.file("story") } }
        try await until { source.count("+story") == 1 }
        let asked = Task { try await cache.file(url: "zeyt-story:" + object, key: key) }
        try await until { media.dispatcher.waiters(of: object) == 2 }
        await cache.clear()
        source.finish("story")
        do { _ = try await asked.value; XCTFail("it is the last account's") } catch {}
        _ = try await text(held)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    // MARK: Playback

    func testAPlayerWithEnoughInHandGivesWayUntilItRunsLow() {
        let start = Date(timeIntervalSince1970: 1000)
        // A segment plays for a second.
        var need = PlaybackNeed(at: 0, secondsInSegment: 1, now: start)
        need.look(at: 11, now: start); XCTAssertFalse(need.gathered)
        need.look(at: 14, now: start.addingTimeInterval(2)); XCTAssertTrue(need.gathered)
        need.look(at: 14, now: start.addingTimeInterval(9)); XCTAssertTrue(need.gathered, "five seconds are left")
        need.look(at: 14, now: start.addingTimeInterval(10)); XCTAssertFalse(need.gathered)
        need.look(at: 20, now: start.addingTimeInterval(10)); XCTAssertFalse(need.gathered, "it gathers all of it again")
        var unknown = PlaybackNeed(at: 0, secondsInSegment: nil, now: start)
        unknown.look(at: 500, now: start); XCTAssertFalse(unknown.gathered, "the message says no length")
    }
}
