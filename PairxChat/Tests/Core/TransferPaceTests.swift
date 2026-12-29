import Foundation
import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// How much goes at once, up and down, on a storage as far away as ours: 0.3 s before an answer, 7 MB/s for each connection.
final class TransferPaceTests: XCTestCase {
    private var stand: MediaStand!, files: [URL] = []
    override func setUp() async throws { stand = try await MediaStand.start() }
    override func tearDown() { stand.stop(); files.forEach { try? FileManager.default.removeItem(at: $0) }; files = [] }
    private func temporary() -> URL { files.append(FileManager.default.temporaryDirectory.appendingPathComponent("pace-" + UUID().uuidString)); return files.last! }
    private func media() -> EncryptedMedia {
        let media = EncryptedMedia(), stand = stand!
        media.connect(hosts: [stand.host], links: { ids in MediaURLs(urls: Dictionary(uniqueKeysWithValues: ids.map { ($0, stand.url("get/" + $0)) }), expiresIn: 900) })
        return media
    }

    func testThePaceFollowsTheNetwork() {
        let pace = PartPace()
        XCTAssertEqual(pace.width, 3)
        pace.took(2); pace.took(2); XCTAssertEqual(pace.width, 4, "no more than the connections there are")
        pace.took(12); XCTAssertEqual(pace.width, 2)
        pace.took(30); XCTAssertEqual(pace.width, 1)
        pace.took(1); XCTAssertEqual(pace.width, 2)
        pace.failed(); XCTAssertEqual(pace.width, 1)
    }

    func testABigFileGoesUpInSeveralPartsAtOnce() async throws {
        let content = Data(count: 40 << 20), source = temporary()
        try content.write(to: source)
        stand.latency = 0.3; stand.rate = 7e6
        var took: [Double] = [], most: [Int] = []
        for pace in [PartPace(start: 1, most: 2), PartPace()] {
            let media = media(); media.pace = pace
            stand.resetCounts()
            let began = Date(), sent = try await media.upload(source, conversation: "1", request: stand.request)
            took.append(Date().timeIntervalSince(began)); most.append(stand.mostAtOnce)
            XCTAssertNotNil(stand.object(sent.object))
        }
        print("PACE upload 40 MiB before \(took[0]) after \(took[1])")
        // The times are printed, not compared: on a busy machine they say nothing. What goes at once is what is promised.
        XCTAssertLessThanOrEqual(most[0], 2)
        XCTAssertGreaterThanOrEqual(most[1], 3); XCTAssertLessThanOrEqual(most[1], 4)
    }

    func testTheWindowLastsTwelveSeconds() {
        XCTAssertEqual(EncryptedStream.window(size: 5_000_000, duration: nil), EncryptedStream.near)
        XCTAssertEqual(EncryptedStream.window(size: 1_000_000, duration: 60), EncryptedStream.near, "a light video keeps what it had")
        XCTAssertEqual(EncryptedStream.window(size: 30_000_000, duration: 60), 92, "4 Mbit/s: 6 MB")
        XCTAssertEqual(EncryptedStream.window(size: 900_000_000, duration: 60), EncryptedStream.far)
    }

    func testASlowLineIsReadFurtherAhead() {
        XCTAssertEqual(EncryptedStream.lasting(rate: 500_000, speed: nil), 12, "not measured yet")
        XCTAssertEqual(EncryptedStream.lasting(rate: 500_000, speed: 5_000_000), 12)
        XCTAssertEqual(EncryptedStream.lasting(rate: 500_000, speed: 1_500_000), 12)
        XCTAssertEqual(EncryptedStream.lasting(rate: 500_000, speed: 1_000_000), 21)
        XCTAssertEqual(EncryptedStream.lasting(rate: 500_000, speed: 100_000), 30)
        XCTAssertEqual(EncryptedStream.window(size: 30_000_000, duration: 60, speed: 5_000_000), 92, "as before")
        XCTAssertEqual(EncryptedStream.window(size: 15_000_000, duration: 60, speed: 250_000), 115, "2 Mbit/s: half a minute")
        XCTAssertEqual(EncryptedStream.window(size: 30_000_000, duration: 60, speed: 500_000), EncryptedStream.far, "and never more than the most")
        XCTAssertEqual(EncryptedStream.window(size: 5_000_000, duration: nil, speed: 1), EncryptedStream.near)
    }

    func testAHeavyVideoIsReadAheadInSeveralRequests() async throws {
        let content = Data((0..<24_000_000).map { UInt8(truncatingIfNeeded: $0 >> 7) }), plain = temporary(), sealed = temporary()
        try content.write(to: plain)
        let file = try mediaEncryptFile(source: plain.path, destination: sealed.path)
        stand.latency = 0.3; stand.rate = 7e6
        var took: [Double] = [], asked: [Int] = [], most: [Int] = []
        for (requests, duration) in [(1, nil), (3, 24.0)] as [(Int, Double?)] {
            let id = UUID().uuidString.lowercased()
            stand.put(object: id, try Data(contentsOf: sealed)); stand.resetCounts()
            let object = EncryptedObject(object: id, key: file.key, sha256: file.sha256, size: Int64(file.size), mime: "video/mp4", duration: duration)
            let stream = EncryptedStream(object, media: media(), requests: requests), began = Date()
            let read = try await stream.read(offset: 0, length: content.count)
            took.append(Date().timeIntervalSince(began)); asked.append(stand.reads.count); most.append(stand.mostAtOnce)
            XCTAssertEqual(read, content)
            XCTAssertEqual(Set(stand.reads.map(\.range)).count, stand.reads.count, "nothing is asked for twice")
        }
        print("PACE video 24 MB before \(took[0]) after \(took[1]) requests \(asked)")
        XCTAssertLessThan(most[0], most[1])
        XCTAssertGreaterThanOrEqual(most[1], 2); XCTAssertLessThanOrEqual(most[1], 4)
    }

    /// No room for the copy: only the last segments are in memory. One request is late, and those after it must not push each other
    /// out before they are read.
    func testWithoutRoomForTheCopyNothingIsFetchedTwice() async throws {
        let content = Data((0..<24_000_000).map { UInt8(truncatingIfNeeded: $0 >> 7) }), plain = temporary(), sealed = temporary(), id = UUID().uuidString.lowercased()
        try content.write(to: plain)
        let file = try mediaEncryptFile(source: plain.path, destination: sealed.path)
        stand.put(object: id, try Data(contentsOf: sealed))
        stand.held = { (80 * 65_536..<96 * 65_536).contains($0) ? 2 : 0 }
        let object = EncryptedObject(object: id, key: file.key, sha256: file.sha256, size: Int64(file.size), mime: "video/mp4", duration: 24)
        // A handle that cannot be written to refuses as a full disk does.
        let stream = EncryptedStream(object, media: media(), requests: 3, copyHandle: { try FileHandle(forReadingFrom: $0) })
        let whole = Flag()
        await stream.whenWhole { _ in whole.set() }
        let reading = Task { try await stream.read(offset: 0, length: content.count) }
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let starts = stand.reads.compactMap { $0.range.flatMap { Int($0.dropFirst(6).prefix { $0 != "-" }) } }
        XCTAssertTrue(starts.contains { (80 * 65_536..<96 * 65_536).contains($0) }, "the late request is on its way")
        XCTAssertLessThanOrEqual((starts.max() ?? 0) / 65_536, 96 + Int(EncryptedStream.near), "no more than 2 MiB ahead of the read")
        let read = try await reading.value
        XCTAssertEqual(read, content)
        // Every byte of the object once: the requests end where the next begin.
        let ranges = stand.reads.compactMap { $0.range?.dropFirst(6).split(separator: "-").compactMap { Int($0) } }.sorted { $0[0] < $1[0] }
        for (one, next) in zip(ranges, ranges.dropFirst()) { XCTAssertEqual(one[1] + 1, next[0], "asked for twice") }
        XCTAssertFalse(whole.isSet, "there is no copy to keep")
    }
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var on = false
        func set() { lock.withLock { on = true } }
        var isSet: Bool { lock.withLock { on } }
    }

    /// Four files opened after a video take its place: it stands, and goes on without what it has already.
    func testAVideoStoppedForOthersKeepsItsSegments() async throws {
        let content = Data((0..<6_000_000).map { UInt8(truncatingIfNeeded: $0 >> 7) }), plain = temporary(), sealed = temporary(), id = UUID().uuidString.lowercased()
        try content.write(to: plain)
        let file = try mediaEncryptFile(source: plain.path, destination: sealed.path)
        stand.put(object: id, try Data(contentsOf: sealed))
        let media = media(), object = EncryptedObject(object: id, key: file.key, sha256: file.sha256, size: Int64(file.size), mime: "video/mp4", duration: 10)
        let stream = EncryptedStream(object, media: media), here = 2_900_000
        // What comes after the first read keeps silent.
        stand.held = { $0 >= here ? 60 : 0 }
        let first = try await stream.read(offset: 0, length: here)
        XCTAssertEqual(first, content.prefix(here))
        func starts() -> [Int] { stand.reads.compactMap { $0.range.flatMap { Int($0.dropFirst(6).prefix { $0 != "-" }) } } }
        func until(_ condition: () -> Bool) async throws {
            for _ in 0..<3000 where !condition() { try await Task.sleep(nanoseconds: 1_000_000) }
            XCTAssertTrue(condition())
        }
        let rest = Task { try await stream.read(offset: Int64(here), length: content.count - here) }
        try await until { starts().contains { $0 >= here } }
        let before = starts().filter { $0 < here }, begun = (0..<4).map { _ in Flag() }, go = Flag()
        let others = FetchWant.$current.withValue(.opened) {
            begun.map { flag -> Task<Void, Error> in
                Task {
                    try await media.dispatcher.run { () async throws -> Void in
                        flag.set()
                        while !go.isSet { try await Task.sleep(nanoseconds: 1_000_000) }
                    }
                }
            }
        }
        try await until { begun.allSatisfy(\.isSet) }
        stand.held = nil
        go.set()
        for other in others { try await other.value }
        let read = try await rest.value
        XCTAssertEqual(read, content.dropFirst(here))
        XCTAssertEqual(starts().filter { $0 < here }, before, "what has come is not asked for again")
        XCTAssertGreaterThan(starts().filter { $0 >= here }.count, Set(starts().filter { $0 >= here }).count, "it was stopped on the way")
    }

    /// What nobody reads yet is not fetched beyond the window: a video opened and closed costs its beginning only.
    func testNoMoreThanTheReadIsAskedFor() async throws {
        let content = Data(count: 24_000_000), plain = temporary(), sealed = temporary(), id = UUID().uuidString.lowercased()
        try content.write(to: plain)
        let file = try mediaEncryptFile(source: plain.path, destination: sealed.path)
        stand.put(object: id, try Data(contentsOf: sealed))
        let stream = EncryptedStream(EncryptedObject(object: id, key: file.key, sha256: file.sha256, size: Int64(file.size), mime: "video/mp4", duration: 24), media: media())
        _ = try await stream.read(offset: 0, length: 1_000_000)
        try await Task.sleep(nanoseconds: 300_000_000)
        let furthest = stand.reads.compactMap { $0.range?.split(separator: "-").last.flatMap { Int($0) } }.max() ?? 0
        XCTAssertLessThan(furthest, 17 * 65_536)
    }
}
