import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// What the phone loads by itself: the table, the server's word, the person's choices
/// and a network that changes on the way.
final class MediaRulesTests: XCTestCase {
    private var defaults: UserDefaults!, suite = ""
    override func setUp() { suite = "media-rules-" + UUID().uuidString; defaults = UserDefaults(suiteName: suite) }
    override func tearDown() { defaults.removePersistentDomain(forName: suite) }
    private func json(_ text: String) -> Data { Data(text.utf8) }

    func testTheBuiltInTable() {
        let rules = MediaRules.builtIn, megabyte: Int64 = 1 << 20
        XCTAssertTrue(rules.loads(.photo, size: megabyte, on: .wifi)); XCTAssertTrue(rules.loads(.photo, size: megabyte, on: .mobile))
        XCTAssertFalse(rules.loads(.photo, size: megabyte, on: .saver))
        XCTAssertTrue(rules.loads(.video, size: 20 * megabyte, on: .wifi)); XCTAssertFalse(rules.loads(.video, size: 20 * megabyte + 1, on: .wifi))
        XCTAssertFalse(rules.loads(.video, size: 1, on: .mobile))
        XCTAssertTrue(rules.loads(.videoStart, size: 900 * megabyte, on: .mobile)); XCTAssertFalse(rules.loads(.videoStart, size: 1, on: .saver))
        for network in MediaNetwork.allCases {
            XCTAssertFalse(rules.loads(.file, size: 1, on: network))
            for what in [MediaWhat.photo, .video, .videoStart, .file] {
                XCTAssertFalse(rules.loads(what, size: nil, on: network), "a message that says no size waits for a tap")
                XCTAssertFalse(rules.loads(what, size: 0, on: network))
            }
        }
    }

    func testVoiceMessagesCirclesAndTheNextStoryStopOnlyInLowDataModeAndWhenSwitchedOff() {
        let most = VoiceAhead.largest, little = VoiceAhead.largestMetered
        for network in [MediaNetwork.wifi, .mobile] {
            var rules = MediaRules.builtIn
            rules[network] = MediaRules.Network(photos: false, videoMax: 0, videoStart: false, fileMax: 0)
            for what in [MediaWhat.nextVoice, .circle, .nextStory] { XCTAssertTrue(rules.loads(what, size: nil, on: network), "no switch of a kind is theirs") }
            XCTAssertTrue(rules.loads(.voice, size: little, on: network))
            var off = MediaChoices()
            off[network] = MediaChoices.Network(off: true)
            for what in [MediaWhat.voice, .nextVoice, .circle, .nextStory] {
                XCTAssertFalse(off.over(rules).loads(what, size: 1, on: network)); XCTAssertFalse(rules.loads(what, size: 1, on: .saver))
            }
        }
        let rules = MediaRules.builtIn
        XCTAssertTrue(rules.loads(.voice, size: most, on: .wifi)); XCTAssertFalse(rules.loads(.voice, size: most + 1, on: .wifi)); XCTAssertTrue(rules.loads(.voice, size: 0, on: .wifi))
        XCTAssertFalse(rules.loads(.voice, size: little + 1, on: .mobile)); XCTAssertFalse(rules.loads(.voice, size: 0, on: .mobile))
    }

    func testTheServersTableReplacesTheBuiltInOne() throws {
        let rules = try XCTUnwrap(MediaRules.served(json(#"""
        {"version":1,"wifi":{"photos":false,"video_max":1000,"video_start":false,"file_max":5000,"stickers":true},
         "mobile":{"video_max":104857600},"reserve":{"enabled":false,"daily_bytes":1073741824,"chats":20},"later":[1]}
        """#)))
        XCTAssertEqual(rules.wifi, MediaRules.Network(photos: false, videoMax: 1000, videoStart: false, fileMax: 5000))
        XCTAssertEqual(rules.mobile, MediaRules.Network(photos: true, videoMax: 100 << 20, videoStart: true, fileMax: 0), "the rest is built in")
        XCTAssertEqual(rules.reserve, MediaRules.Reserve(enabled: false, dailyBytes: 1 << 30, chats: 20))
    }

    func testAWrongFieldIsTheBuiltInOneAndAnotherVersionNone() throws {
        let rules = try XCTUnwrap(MediaRules.served(json(#"""
        {"version":1,"wifi":{"photos":1,"video_max":104857601,"video_start":"yes","file_max":-1},"mobile":[],
         "reserve":{"enabled":0,"daily_bytes":1073741825,"chats":21}}
        """#)))
        XCTAssertEqual(rules, .builtIn)
        let fraction = try XCTUnwrap(MediaRules.served(json(#"{"version":1,"wifi":{"video_max":1.5,"file_max":true}}"#)))
        XCTAssertEqual(fraction, .builtIn)
        for text in [#"{"version":2,"wifi":{"photos":false}}"#, #"{"wifi":{"photos":false}}"#, #"{"version":"1"}"#, "[]", "x"] { XCTAssertNil(MediaRules.served(json(text)), text) }
    }

    func testTheServerCannotSpendInLowDataMode() throws {
        let rules = try XCTUnwrap(MediaRules.served(json(#"{"version":1,"saver":{"photos":true,"video_max":1000,"video_start":true,"file_max":1000}}"#)))
        XCTAssertEqual(rules.saver, .nothing)
    }

    /// The bytes the gateway sends, through the generated types and the schema (ChatWire).
    func testTheyArriveOverTheBinaryFrames() throws {
        var ready = Pairx_Chat_V1_ServerFrame()
        ready.ready = .with {
            $0.userID = 1
            $0.mediaRules = .with {
                $0.version = 1
                $0.wifi = .with { $0.photos = false; $0.videoMax = 0; $0.fileMax = 5_242_880 }
                $0.reserve = .with { $0.enabled = false; $0.dailyBytes = 1 << 30; $0.chats = 20 }
            }
        }
        guard case .ready(_, _, _, _, _, _, _, _, let json) = try ChatWire.serverFrame(fromBinary: try ready.serializedData()) else { return XCTFail("not ready") }
        let rules = try XCTUnwrap(json.flatMap(MediaRules.served))
        XCTAssertEqual(rules.wifi, MediaRules.Network(photos: false, videoMax: 0, videoStart: true, fileMax: 5 << 20), "false and 0 are said, the rest is built in")
        XCTAssertEqual(rules.mobile, MediaRules.builtIn.mobile); XCTAssertEqual(rules.saver, .nothing)
        XCTAssertEqual(rules.reserve, MediaRules.Reserve(enabled: false, dailyBytes: 1 << 30, chats: 20))
        ready.ready.clearMediaRules()
        guard case .ready(_, _, _, _, _, _, _, _, let none) = try ChatWire.serverFrame(fromBinary: try ready.serializedData()) else { return XCTFail("not ready") }
        XCTAssertNil(none, "a server that sets none")
    }

    func testTheReadyFrameCarriesThem() throws {
        let frame = try ChatProtocol.decode(#"{"type":"ready","user_id":"1","features":[],"media_rules":{"version":1,"wifi":{"photos":false}}}"#)
        guard case .ready(_, _, _, _, _, _, _, _, let rules) = frame else { return XCTFail("not ready") }
        XCTAssertEqual(rules.flatMap(MediaRules.served)?.wifi.photos, false)
        guard case .ready(_, _, _, _, _, _, _, _, let none) = try ChatProtocol.decode(#"{"type":"ready","user_id":"1","features":[]}"#) else { return XCTFail("not ready") }
        XCTAssertNil(none)
    }

    func testTheLastWordStaysForTheTimesWithoutAConnection() {
        let first = MediaAutoload(defaults: defaults)
        first.served(json(#"{"version":1,"wifi":{"file_max":7}}"#))
        XCTAssertEqual(MediaAutoload(defaults: defaults).rules.wifi.fileMax, 7)
        first.served(nil)
        XCTAssertEqual(MediaAutoload(defaults: defaults).rules, .builtIn, "a server that sets none: the table of the app")
    }

    func testThePersonsChoiceWinsAndTheRestFollowsTheServer() {
        let autoload = MediaAutoload(defaults: defaults)
        autoload.choices[.mobile].videoMax = 5 << 20
        autoload.served(json(#"{"version":1,"mobile":{"photos":false,"video_max":50}}"#))
        XCTAssertEqual(autoload.rules.mobile, MediaRules.Network(photos: false, videoMax: 5 << 20, videoStart: true, fileMax: 0))
        XCTAssertEqual(autoload.offered.mobile.videoMax, 50)
        XCTAssertEqual(MediaAutoload(defaults: defaults).rules, autoload.rules, "kept on the device")
        autoload.choices[.wifi].off = true
        XCTAssertFalse(autoload.rules.loads(.photo, size: 1, on: .wifi)); XCTAssertFalse(autoload.rules.loads(.videoStart, size: 1, on: .wifi))
        autoload.choices[.wifi] = MediaChoices.Network(); autoload.choices[.mobile] = MediaChoices.Network()
        XCTAssertEqual(autoload.choices, MediaChoices()); XCTAssertEqual(autoload.rules, autoload.offered)
    }

    func testUntilTheNetworkIsKnownItIsAMobileOne() {
        let autoload = MediaAutoload(defaults: defaults)
        XCTAssertTrue(autoload.loads(.photo, size: 1)); XCTAssertFalse(autoload.loads(.video, size: 1))
        autoload.network = .wifi
        XCTAssertTrue(autoload.loads(.video, size: 1))
    }

    // MARK: A network that changes on the way

    private final class Count: @unchecked Sendable {
        private let lock = NSLock(); private var value = 0
        var now: Int { lock.withLock { value } }
        func add() { lock.withLock { value += 1 } }
    }
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<3000 where !condition() { try await Task.sleep(nanoseconds: 1_000_000) }
        XCTAssertTrue(condition())
    }

    func testWhatTheNewNetworkDoesNotAllowStopsAndTheRestGoesOn() async throws {
        let autoload = MediaAutoload(defaults: defaults), begun = Count(), finish = Count()
        autoload.network = .wifi
        let work: @Sendable () async throws -> Int = {
            begun.add()
            while finish.now == 0 { try await Task.sleep(nanoseconds: 1_000_000) }
            return 1
        }
        let video = Task { try await autoload.whileAllowed(.video, size: 10, work) }
        let photo = Task { try await autoload.whileAllowed(.photo, size: 10, work) }
        try await until { begun.now == 2 }
        let told = expectation(forNotification: MediaAutoload.changed, object: nil)
        autoload.network = .mobile
        do { _ = try await video.value; XCTFail("not on a mobile network") } catch { XCTAssertEqual(error as? MediaNotLoaded, MediaNotLoaded()) }
        await fulfillment(of: [told], timeout: 5)
        finish.add()
        let value = try await photo.value
        XCTAssertEqual(value, 1)
        do { _ = try await autoload.whileAllowed(.video, size: 10, work); XCTFail("nor does it begin") } catch { XCTAssertTrue(error is MediaNotLoaded) }
        XCTAssertEqual(begun.now, 2)
    }

    func testACancelledLoadIsCancelledNotRefused() async throws {
        let autoload = MediaAutoload(defaults: defaults), begun = Count()
        let photo = Task { try await autoload.whileAllowed(.photo, size: 10) { begun.add(); try await Task.sleep(nanoseconds: 60_000_000_000) } }
        try await until { begun.now == 1 }
        photo.cancel()
        do { try await photo.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError) }
    }
}

/// A video fetched whole before it is tapped (EncryptedStream.load), and a file that is more than its message said.
final class MediaAheadTests: XCTestCase {
    private var stand: MediaStand!, files: [URL] = []
    override func setUp() async throws { stand = try await MediaStand.start() }
    override func tearDown() { stand.stop(); files.forEach { try? FileManager.default.removeItem(at: $0) }; files = [] }
    private func temporary() -> URL { files.append(FileManager.default.temporaryDirectory.appendingPathComponent("ahead-" + UUID().uuidString)); return files.last! }
    private func media() -> EncryptedMedia {
        let media = EncryptedMedia(), stand = stand!
        media.connect(hosts: [stand.host], links: { ids in MediaURLs(urls: Dictionary(uniqueKeysWithValues: ids.map { ($0, stand.url("get/" + $0)) }), expiresIn: 900) })
        return media
    }
    private func put(_ content: Data, says size: Int64? = nil) throws -> EncryptedObject {
        let plain = temporary(), sealed = temporary(), id = UUID().uuidString.lowercased()
        try content.write(to: plain)
        let file = try mediaEncryptFile(source: plain.path, destination: sealed.path)
        stand.put(object: id, try Data(contentsOf: sealed))
        return EncryptedObject(object: id, key: file.key, sha256: file.sha256, size: size ?? Int64(file.size), mime: "video/mp4", duration: 10)
    }
    private func content(_ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: $0 >> 7) }) }

    func testItsDownloadsTellHowQuickTheLineIs() async throws {
        let media = media(), object = try put(Data(count: 600_000))
        XCTAssertNil(media.dispatcher.measured)
        try await EncryptedStream(object, media: media).load()
        XCTAssertGreaterThan(try XCTUnwrap(media.dispatcher.measured), 0)
    }

    func testAVideoFetchedAheadIsKeptAndPlaysWithoutTheNetwork() async throws {
        let content = content(5_000_000), object = try put(content), stream = EncryptedStream(object, media: media())
        let kept = expectation(description: "kept"), target = temporary()
        await stream.whenWhole { file in try? FileManager.default.moveItem(at: file, to: target); kept.fulfill() }
        try await stream.load()
        await fulfillment(of: [kept], timeout: 5)
        XCTAssertEqual(try Data(contentsOf: target), content)
        XCTAssertEqual(Set(stand.reads.map(\.range)).count, stand.reads.count, "nothing is asked for twice")
        let asked = stand.reads.count, read = try await stream.read(offset: 1_000_000, length: 2_000_000)
        XCTAssertEqual(read, content[1_000_000..<3_000_000]); XCTAssertEqual(stand.reads.count, asked)
    }

    /// Opened while the reserve fetches it, it plays from what is here: none of that is asked for again.
    func testAVideoOpenedWhileAllOfItIsFetchedPlaysFromTheSameSegments() async throws {
        let content = content(6_000_000), object = try put(content), stream = EncryptedStream(object, media: media())
        // Everything after the first three megabytes keeps silent for a moment.
        stand.held = { $0 >= 3 << 20 ? 0.5 : 0 }
        func starts() -> [Int] { stand.reads.compactMap { $0.range.flatMap { Int($0.dropFirst(6).prefix { $0 != "-" }) } } }
        let whole = Task { try await stream.load(want: .reserve) }
        for _ in 0..<3000 where !starts().contains(where: { $0 >= 3 << 20 }) { try await Task.sleep(nanoseconds: 1_000_000) }
        let asked = starts().filter { $0 < 2_000_000 }.count
        let read = try await stream.read(offset: 0, length: 2_000_000)
        XCTAssertEqual(read, content[0..<2_000_000])
        try await whole.value
        XCTAssertEqual(starts().filter { $0 < 2_000_000 }.count, asked)
    }

    func testAVideoLeftOnTheWayGoesOnFromWhatHasCome() async throws {
        let content = content(8_000_000), object = try put(content), stream = EncryptedStream(object, media: media())
        // Everything after the first two megabytes keeps silent for now.
        stand.held = { $0 >= 2 << 20 ? 60 : 0 }
        let first = Task { try await stream.load() }
        func starts() -> [Int] { stand.reads.compactMap { $0.range.flatMap { Int($0.dropFirst(6).prefix { $0 != "-" }) } } }
        for _ in 0..<3000 where !starts().contains(where: { $0 >= 2 << 20 }) { try await Task.sleep(nanoseconds: 1_000_000) }
        first.cancel()
        do { try await first.value; XCTFail("scrolled away") } catch {}
        stand.held = nil; stand.resetCounts()
        try await stream.load()
        XCTAssertGreaterThan(try XCTUnwrap(starts().min()), 0, "the beginning stayed")
        let read = try await stream.read(offset: 0, length: content.count)
        XCTAssertEqual(read, content)
    }

    func testAFileBiggerThanItsMessageSaysIsStopped() async throws {
        let object = try put(content(3_000_000), says: 1_000_000), media = media()
        do { _ = try await media.ciphertext(object); XCTFail("it is not that file") } catch { XCTAssertEqual((error as? ChatError)?.code, 413) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: EncryptedMedia.partial(object.object).path))
        // Its own size, padded and sealed, is no more than was said.
        for size in [1, 541, 65_520, 1_000_003] {
            let honest = try put(content(size)), file = try await media.ciphertext(honest)
            files.append(file)
            XCTAssertEqual(try Data(contentsOf: file), stand.object(honest.object))
        }
    }
}
