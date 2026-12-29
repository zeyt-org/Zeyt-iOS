import XCTest
@testable import PairxChatCore

/// Turning «Файлы» on after a reinstall (Docs, stand 12, simulator B): the keychain kept the earlier install's keys and
/// the system its place, which the Files app no longer allowed, so the extension — the only one that noticed — never
/// started, and «Файлы» never came on. The earlier place and state go before this turn-on is written and registered.
@MainActor final class FilesEarlierTests: XCTestCase {
    private var dir: URL!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("FilesEarlierTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: "FilesEarlierTests-\(UUID().uuidString)")
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    /// A system that writes down what was asked of it, in order.
    final class Place: FilesPlaceSystem, @unchecked Sendable {
        var log: [String] = []
        var exists: Bool
        var answers = true
        var refusesAdd = false
        let space: URL?
        init(exists: Bool, space: URL?) { self.exists = exists; self.space = space }
        func placeExists() async -> Bool { log.append("exists?"); return exists }
        func rescueUnsent(into unsent: FilesUnsent) async -> Int? { log.append("rescue"); return answers ? 1 : nil }
        func removePlace() async { log.append("remove"); exists = false }
        func addPlace() async throws {
            if refusesAdd { log.append("add refused"); throw CocoaError(.featureUnsupported) }
            log.append(space.map { FileManager.default.fileExists(atPath: $0.path) ? "add over the old state" : "add" } ?? "add")
            exists = true
        }
    }

    private func oldState() throws -> URL {
        let space = dir.appendingPathComponent("Files")
        try FileManager.default.createDirectory(at: space.appendingPathComponent("work/remote"), withIntermediateDirectories: true)
        try Data("sealed with the earlier key".utf8).write(to: space.appendingPathComponent("work/remote/keys.db"))
        return space
    }

    /// An update from a build before the marker: «Файлы» on, the app's defaults kept with traces of its launches. Nothing
    /// is reset — no new device, no confirmation, no card — and the marker is written for the next launches.
    func testAnUpdateFromABuildWithoutTheMarkerKeepsFilesOnAndWritesTheMarker() {
        defaults.set(true, forKey: "pairx.launch.signed-in.v1")
        XCTAssertFalse(FilesEarlier.leftByEarlierInstall(hasConfig: true, defaults: defaults), "an update, not a reinstall")
        XCTAssertTrue(defaults.bool(forKey: FilesEarlier.markerKey))
        // Signed out at the last launch counts as well: the key is there with false.
        let out = UserDefaults(suiteName: "FilesEarlierTests-\(UUID().uuidString)")!
        out.set(false, forKey: "pairx.launch.signed-in.v1")
        XCTAssertFalse(FilesEarlier.leftByEarlierInstall(hasConfig: true, defaults: out))
    }

    func testKeysWithoutThisInstallsMarkerAreAnEarlierInstalls() {
        XCTAssertTrue(FilesEarlier.leftByEarlierInstall(hasConfig: true, defaults: defaults), "a reinstall: keychain kept, defaults gone")
        XCTAssertFalse(defaults.bool(forKey: FilesEarlier.markerKey), "nothing marked: the earlier install's keys are set aside")
        XCTAssertFalse(FilesEarlier.leftByEarlierInstall(hasConfig: false, defaults: defaults))
        defaults.set(true, forKey: FilesEarlier.markerKey)
        XCTAssertFalse(FilesEarlier.leftByEarlierInstall(hasConfig: true, defaults: defaults), "turned on by this install")
    }

    func testThePlaceThereAndNoStateHereIsSetAsideBeforeTheNewOneIsWrittenAndRegistered() async throws {
        let space = try oldState()
        let place = Place(exists: true, space: space)
        let unsent = FilesUnsent(folder: dir.appendingPathComponent("kept"))
        var written: [String] = []
        let report = try await FilesEarlier.turnOn(system: place, unsent: unsent, defaults: defaults) {
            written = place.log
            return true
        }
        XCTAssertEqual(written, ["exists?", "rescue", "remove"], "the earlier place goes before the new keys are written")
        XCTAssertEqual(place.log, ["exists?", "rescue", "remove", "add"], "registered with the old state already aside")
        XCTAssertEqual(report, FilesEarlier.Report(kept: 1, placeAnswered: true, removed: true, setAside: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: space.path))
        let aside = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("Files set aside ") }
        XCTAssertEqual(aside.count, 1, "moved, never erased")
        XCTAssertTrue(defaults.bool(forKey: FilesEarlier.markerKey), "this install's own turn-on")
        XCTAssertFalse(FilesEarlier.leftByEarlierInstall(hasConfig: true, defaults: defaults))
    }

    func testAPlaceThatDoesNotAnswerIsStillRemovedAndTurningOnGoesOn() async throws {
        let place = Place(exists: true, space: try oldState())
        place.answers = false
        let report = try await FilesEarlier.turnOn(system: place, unsent: FilesUnsent(folder: dir.appendingPathComponent("kept")),
                                                   defaults: defaults) { true }
        XCTAssertFalse(report.placeAnswered)
        XCTAssertEqual(place.log, ["exists?", "rescue", "remove", "add"])
    }

    func testNothingEarlierChangesNothingAndARefusedKeychainRegistersNoPlace() async throws {
        let fresh = Place(exists: false, space: dir.appendingPathComponent("Files"))
        let report = try await FilesEarlier.turnOn(system: fresh, unsent: FilesUnsent(folder: dir.appendingPathComponent("kept")),
                                                   defaults: defaults) { true }
        XCTAssertEqual(report, FilesEarlier.Report(kept: 0, placeAnswered: true, removed: false, setAside: false))
        XCTAssertEqual(fresh.log, ["exists?", "add"])

        let refused = Place(exists: false, space: nil)
        let other = UserDefaults(suiteName: "FilesEarlierTests-\(UUID().uuidString)")!
        _ = try await FilesEarlier.turnOn(system: refused, unsent: FilesUnsent(folder: dir.appendingPathComponent("kept")), defaults: other) { false }
        XCTAssertEqual(refused.log, ["exists?"], "keys not written: no place")
        XCTAssertFalse(other.bool(forKey: FilesEarlier.markerKey))
    }

    /// The system refuses the place after the keys are written: they are taken back (the session ends), the error
    /// goes on to the screen, and no marker says «Файлы» are on.
    func testARefusedPlaceTakesTheWrittenKeysBack() async throws {
        let place = Place(exists: false, space: nil)
        place.refusesAdd = true
        var written = false, undone = false
        do {
            _ = try await FilesEarlier.turnOn(system: place, unsent: FilesUnsent(folder: dir.appendingPathComponent("kept")),
                                              defaults: defaults) { written = true; return true } undo: { undone = true }
            XCTFail("the refusal goes on")
        } catch {}
        XCTAssertTrue(written)
        XCTAssertTrue(undone, "keys written for a place never added are taken back")
        XCTAssertEqual(place.log, ["exists?", "add refused"])
        XCTAssertFalse(defaults.bool(forKey: FilesEarlier.markerKey))
    }
}
