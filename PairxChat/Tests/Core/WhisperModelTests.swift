import CryptoKit
import Foundation
import XCTest
@testable import PairxChatCore

final class WhisperModelTests: XCTestCase {
    /// Serves files from memory; can stop a file part-way (a broken connection) and counts what it was asked for.
    private final class Bucket: SpeechModelFetching, @unchecked Sendable {
        var files: [String: Data] = [:]
        var breakAfter: [String: Int] = [:]
        var asked: [(path: String, offset: Int64)] = []
        private let lock = NSLock()

        func fetch(_ url: URL, from offset: Int64, appendingTo file: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
            let path = url.pathComponents.drop { $0 != "model" }.dropFirst().joined(separator: "/")
            let (data, cut) = lock.withLock { () -> (Data?, Int?) in
                asked.append((path, offset))
                return (files[path], breakAfter.removeValue(forKey: path))
            }
            guard let data else { throw URLError(.badServerResponse) }
            var rest = data.dropFirst(Int(offset))
            if let cut { rest = rest.prefix(cut) }
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: rest)
            try handle.close()
            progress(Int64(rest.count))
            if cut != nil { throw URLError(.networkConnectionLost) }
        }
    }

    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("speech-models-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func manifest(_ files: [String: Data]) -> SpeechModelManifest {
        SpeechModelManifest(name: "test_model", base: URL(string: "https://bucket.test/model/")!, files: files.keys.sorted().map { path in
            let data = files[path]!
            return .init(path: path, size: Int64(data.count), sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
        })
    }

    private func sample() -> [String: Data] {
        ["Encoder.mlmodelc/weights/weight.bin": Data((0..<5000).map { UInt8($0 % 251) }),
         "config.json": Data("{}".utf8),
         "tokenizer/tokenizer.json": Data(repeating: 7, count: 300)]
    }

    func testInstallsEveryFileAndReportsTheWholeSize() async throws {
        let files = sample(), bucket = Bucket()
        bucket.files = files
        let installer = SpeechModelInstaller(manifest: manifest(files), root: root, fetcher: bucket)
        XCTAssertNil(installer.installed)
        let last = Box(Int64(0))
        let folder = try await installer.install(available: 1 << 40) { last.value = $0 }
        XCTAssertEqual(folder, installer.installed)
        XCTAssertEqual(last.value, installer.manifest.size)
        for (path, data) in files { XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(path)), data) }
        XCTAssertFalse(installer.started)
        XCTAssertEqual(installer.fetchedBytes(), installer.manifest.size)
    }

    func testABrokenConnectionContinuesFromWhereItStopped() async throws {
        let files = sample(), bucket = Bucket()
        bucket.files = files
        bucket.breakAfter = ["Encoder.mlmodelc/weights/weight.bin": 1200]
        let installer = SpeechModelInstaller(manifest: manifest(files), root: root, fetcher: bucket)
        do {
            _ = try await installer.install(available: 1 << 40) { _ in }
            XCTFail("the connection broke")
        } catch let failure as SpeechModelFailure {
            XCTAssertEqual(failure, .network)
        }
        XCTAssertTrue(installer.started)
        XCTAssertEqual(installer.fetchedBytes(), 1200)
        _ = try await installer.install(available: 1 << 40) { _ in }
        XCTAssertNotNil(installer.installed)
        let weights = bucket.asked.filter { $0.path == "Encoder.mlmodelc/weights/weight.bin" }.map(\.offset)
        XCTAssertEqual(weights, [0, 1200])
    }

    func testAChangedFileIsRefusedAndFetchedWholeNextTime() async throws {
        let files = sample(), bucket = Bucket()
        bucket.files = files
        bucket.files["config.json"] = Data("{\"x\":1}".utf8)
        let installer = SpeechModelInstaller(manifest: manifest(files), root: root, fetcher: bucket)
        do {
            _ = try await installer.install(available: 1 << 40) { _ in }
            XCTFail("the file differs from the list")
        } catch let failure as SpeechModelFailure {
            XCTAssertEqual(failure, .corrupt)
        }
        XCTAssertNil(installer.installed)
        bucket.files = files
        _ = try await installer.install(available: 1 << 40) { _ in }
        XCTAssertNotNil(installer.installed)
        XCTAssertEqual(bucket.asked.filter { $0.path == "config.json" }.map(\.offset), [0, 0])
    }

    func testRefusesWithoutRoomForTheRestAndTheReserve() async throws {
        let files = sample(), bucket = Bucket()
        bucket.files = files
        let installer = SpeechModelInstaller(manifest: manifest(files), root: root, fetcher: bucket)
        do {
            _ = try await installer.install(available: SpeechModelInstaller.reserve) { _ in }
            XCTFail("no room")
        } catch let failure as SpeechModelFailure {
            XCTAssertEqual(failure, .noSpace)
        }
        XCTAssertTrue(bucket.asked.isEmpty)
    }

    func testRemoveTakesTheModelAndEarlierOnesAway() async throws {
        let files = sample(), bucket = Bucket()
        bucket.files = files
        try FileManager.default.createDirectory(at: root.appendingPathComponent("old_model"), withIntermediateDirectories: true)
        let installer = SpeechModelInstaller(manifest: manifest(files), root: root, fetcher: bucket)
        _ = try await installer.install(available: 1 << 40) { _ in }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("old_model").path))
        installer.remove()
        XCTAssertNil(installer.installed)
        XCTAssertEqual(installer.fetchedBytes(), 0)
    }

    func testTheBuiltInListIsOurBucketAndAboutSixHundredFiftyMegabytes() {
        let model = SpeechModelManifest.whisper
        XCTAssertEqual(model.base.host, "zeyt-models.s3.de.io.cloud.ovh.net")
        XCTAssertTrue(model.base.absoluteString.hasSuffix("/\(model.name)/"))
        XCTAssertEqual(model.size, 648_432_373)
        XCTAssertTrue(model.files.contains { $0.path == "\(SpeechModelManifest.tokenizerFolder)/tokenizer.json" })
        for file in model.files {
            XCTAssertFalse(file.path.contains("..") || file.path.hasPrefix("/"), file.path)
            XCTAssertEqual(file.sha256.count, 64, file.path)
        }
    }

    func testThePreferenceStartsUndecidedAndIsKept() {
        let defaults = UserDefaults(suiteName: "speech-model-\(UUID().uuidString)")!
        let preference = SpeechModelPreference(defaults: defaults)
        XCTAssertEqual(preference.choice, .undecided)
        preference.choice = .builtIn
        XCTAssertEqual(SpeechModelPreference(defaults: defaults).choice, .builtIn)
    }
}

private final class Box<T>: @unchecked Sendable {
    var value: T
    init(_ value: T) { self.value = value }
}
