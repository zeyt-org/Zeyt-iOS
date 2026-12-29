import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// The entries of the groups' logs a device keeps for a server that has forgotten them (SealedChanges.swift).
final class SealedChangesTests: XCTestCase {
    private var dir: URL!
    private var folder: URL { dir.appendingPathComponent("changes", isDirectory: true) }
    private let group = Data([1, 2]), other = Data([3])
    private let secret = Data(repeating: 7, count: 32)
    private let day: TimeInterval = 24 * 60 * 60
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func entry(_ seq: UInt64, epoch: UInt64? = nil, commit: Bool = true, bytes: Int = 10) -> SealedChanges.Entry {
        .init(seq: seq, epoch: epoch ?? seq, commit: commit, message: Data(repeating: UInt8(truncatingIfNeeded: seq), count: bytes))
    }
    private func files() -> [String] {
        (FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { !$0.hasDirectoryPath }.map(\.lastPathComponent)
    }

    func testWhatIsKeptIsThereAfterARestartInItsOrder() {
        let changes = SealedChanges(folder: folder, storageKey: secret)
        let entries = [entry(9, epoch: 9), entry(10, epoch: 9, commit: false), entry(11, epoch: 10)]
        for entry in entries { XCTAssertTrue(changes.keep(entry, of: group, at: now)) }
        changes.keep(entry(1), of: other, at: now)
        XCTAssertEqual(changes.entries(of: group), entries)
        XCTAssertEqual(SealedChanges(folder: folder, storageKey: secret).entries(of: group), entries)
        XCTAssertEqual(SealedChanges(folder: folder, storageKey: secret).entries(of: other), [entry(1)])
    }

    /// A server put back from a copy numbers what comes next as it did what it has forgotten.
    func testAnotherHistoryDoesNotTakeThePlaceOfTheOneKept() {
        let changes = SealedChanges(folder: folder, storageKey: secret)
        changes.keep(entry(1), of: group, at: now)
        changes.keep(entry(2), of: group, at: now)
        var forged = entry(2); forged.message = Data([9])
        XCTAssertFalse(changes.keep(forged, of: group, at: now))
        XCTAssertFalse(changes.keep(entry(3, epoch: 1), of: group, at: now))
        XCTAssertEqual(changes.entries(of: group), [entry(1), entry(2)])
    }

    func testNothingBeforeAGapIsGivenBack() {
        let changes = SealedChanges(folder: folder, storageKey: secret)
        for seq in [1, 2, 4, 5] as [UInt64] { changes.keep(entry(seq), of: group, at: now) }
        XCTAssertEqual(changes.entries(of: group), [entry(4), entry(5)])
        // The device's own commit came after a proposal it had not read: the commits go on without it.
        changes.keep(entry(7, epoch: 6), of: group, at: now)
        XCTAssertEqual(changes.entries(of: group).map(\.seq), [4, 5, 7])
    }

    func testTheDiskTellsNeitherTheGroupNorTheEntry() throws {
        let changes = SealedChanges(folder: folder, storageKey: secret)
        let words = Data("acc_alice".utf8)
        changes.keep(.init(seq: 1, epoch: 1, commit: true, message: words), of: words, at: now)
        let file = try XCTUnwrap((FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.allObjects as? [URL])?.first { !$0.hasDirectoryPath })
        XCTAssertNil(try Data(contentsOf: file).range(of: words))
        XCTAssertFalse(file.path.contains(words.map { String(format: "%02x", $0) }.joined()))
        XCTAssertEqual(SealedChanges(folder: folder, storageKey: Data(repeating: 8, count: 32)).entries(of: words), [])
        // Moved to another place in the log, it does not open.
        try FileManager.default.moveItem(at: file, to: file.deletingLastPathComponent().appendingPathComponent("2-2-commit-1800000000"))
        XCTAssertEqual(SealedChanges(folder: folder, storageKey: secret).entries(of: words), [])
    }

    func testWhatIsOldGoesThoughTheGroupIsQuiet() {
        let changes = SealedChanges(folder: folder, storageKey: secret)
        changes.keep(entry(1), of: group, at: now)
        changes.keep(entry(2), of: group, at: now + 10 * day)
        changes.keep(entry(1), of: other, at: now)
        changes.trim(at: now + 13 * day)
        XCTAssertEqual(files().count, 3)
        // Another launch of the app.
        let later = SealedChanges(folder: folder, storageKey: secret)
        later.trim(at: now + 15 * day)
        XCTAssertEqual(later.entries(of: group), [entry(2)])
        XCTAssertEqual(later.entries(of: other), [])
        later.trim(at: now + 25 * day)
        XCTAssertEqual(files(), [])
    }

    /// The clock was set a year ahead for a while.
    func testAnEntryOfAWrongClockGoes() {
        let changes = SealedChanges(folder: folder, storageKey: secret)
        changes.keep(entry(1), of: group, at: now + 365 * day)
        changes.keep(entry(2), of: group, at: now)
        XCTAssertEqual(changes.entries(of: group), [entry(2)])
        XCTAssertEqual(files().count, 1)
    }

    func testNoMoreIsKeptThanAllowed() {
        var limits = SealedChanges.Limits()
        limits.entries = 3; limits.groupBytes = 100; limits.allBytes = 150
        let changes = SealedChanges(folder: folder, storageKey: secret, limits: limits)
        for seq in 1...5 as ClosedRange<UInt64> { changes.keep(entry(seq), of: group, at: now) }
        XCTAssertEqual(changes.entries(of: group).map(\.seq), [3, 4, 5])
        changes.keep(entry(6, bytes: 90), of: group, at: now + 1)
        XCTAssertEqual(changes.entries(of: group).map(\.seq), [5, 6])
        // One that is larger than all a group may have is kept alone.
        changes.keep(entry(7, bytes: 120), of: group, at: now + 2)
        XCTAssertEqual(changes.entries(of: group).map(\.seq), [7])
        // The device has room for no more: the oldest goes, whosever it is.
        changes.keep(entry(1, bytes: 60), of: other, at: now + 3)
        XCTAssertEqual(changes.entries(of: group), [])
        XCTAssertEqual(changes.entries(of: other).map(\.seq), [1])
        XCTAssertEqual(files().count, 1)
    }

    func testAForgottenGroupAndARefusedEntryLeaveNothing() {
        let changes = SealedChanges(folder: folder, storageKey: secret)
        changes.keep(entry(1), of: group, at: now)
        changes.keep(entry(2), of: group, at: now)
        changes.drop(2, of: group)
        XCTAssertEqual(changes.entries(of: group), [entry(1)])
        XCTAssertTrue(changes.keep(entry(2), of: group, at: now))
        changes.keep(entry(1), of: other, at: now)
        changes.forget(group)
        XCTAssertEqual(files().count, 1)
        XCTAssertEqual(changes.entries(of: group), [])
    }

    /// A sign-out erases the device's folder while its engine may still be answering the server.
    func testNothingComesBackAfterTheDevicesFolderIsGone() throws {
        let changes = SealedChanges(folder: folder, storageKey: secret)
        changes.keep(entry(1), of: group, at: now)
        try FileManager.default.removeItem(at: dir)
        XCTAssertFalse(changes.keep(entry(2), of: group, at: now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
    }

    func testNothingIsWrittenOnceItIsClosed() {
        let changes = SealedChanges(folder: folder, storageKey: secret)
        changes.close()
        XCTAssertFalse(changes.keep(entry(1), of: group, at: now))
        XCTAssertEqual(files(), [])
    }

    // MARK: With the engine

    /// Whoever made a change and whoever read it keep the same: the server's log, whatever became of the answers.
    func testBothSidesKeepTheLogAsTheServerHasIt() async throws {
        let stand = SealedStand()
        var keys: [String: AccountKey] = [:]
        let mine = SealedChanges(folder: dir.appendingPathComponent("mine"), storageKey: secret), theirs = SealedChanges(folder: dir.appendingPathComponent("theirs"), storageKey: secret),
            tablets = SealedChanges(folder: dir.appendingPathComponent("tablets"), storageKey: secret)
        let alice = try stand.engine("alice", 1, in: dir, keys: &keys, changes: mine)
        let bob = try stand.engine("bob", 1, in: dir, keys: &keys, changes: theirs)
        await alice.connected(); await bob.connected()
        let group = try await alice.protect(conversation: "chat", peer: "bob")
        _ = try await bob.joined(group)
        // The answer to a change is lost, and it is sent again.
        stand.fail("alice-1", "commit", .lostAnswer)
        _ = try? await alice.rotate(group: group)
        await alice.connected()
        // A second device comes in by itself.
        let tablet = try stand.engine("bob", 2, in: dir, keys: &keys, changes: tablets)
        _ = try await tablet.joined(group)
        await alice.connected()
        await bob.connected()

        let log = stand.lock.withLock { stand.spaces[group]?.entries ?? [] }.map { SealedChanges.Entry(seq: $0.seq, epoch: $0.epoch, commit: $0.kind == "commit", message: $0.message) }
        XCTAssertGreaterThanOrEqual(log.count, 3)
        XCTAssertEqual(mine.entries(of: group), log)
        XCTAssertEqual(theirs.entries(of: group), Array(log.dropFirst()))
        XCTAssertEqual(tablets.entries(of: group), Array(log.suffix(1)))
        // The group is left: nothing of it stays.
        try await bob.forget(group)
        XCTAssertEqual(theirs.entries(of: group), [])
    }
}
