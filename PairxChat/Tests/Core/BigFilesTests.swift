import Foundation
import Network
import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// Big files over a connection that breaks: an upload goes on with the parts the storage has not got, in this run or the
/// next; a download with the bytes it has not got.
final class BigFilesTests: XCTestCase {
    private var folder: URL!
    private var bucket: Bucket!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("big-files-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        bucket = try await Bucket.start()
        BucketRoute.shared.retryDelays = []
    }
    override func tearDown() async throws {
        bucket.stop()
        BucketRoute.shared.retryDelays = [2, 5]
        MediaUploads.shared.away = false
        try? FileManager.default.removeItem(at: folder)
    }

    /// A process of its own: nothing remembered but what is on the disk.
    private func media() -> EncryptedMedia {
        let media = EncryptedMedia()
        let bucket = self.bucket!
        media.connect(hosts: ["127.0.0.1:\(bucket.port)"], links: { objects in
            MediaURLs(urls: Dictionary(uniqueKeysWithValues: objects.map { ($0, bucket.url("get/" + $0)) }), expiresIn: 900)
        })
        return media
    }
    private func plain(_ size: Int) throws -> URL {
        let file = folder.appendingPathComponent("plain-\(size)")
        try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 ^ ($0 >> 9)) }).write(to: file)
        return file
    }
    private func queued() throws -> FileKeptUpload {
        let entry = folder.appendingPathComponent("queued", isDirectory: true)
        try FileManager.default.createDirectory(at: entry, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: entry.appendingPathComponent("message.json"))
        return FileKeptUpload(folder: entry, slot: "media")
    }

    func testAnUploadGoesOnFromItsPartsInTheNextRun() async throws {
        let file = try plain(1_000_000), kept = try queued()
        bucket.refuseParts(from: 4, with: 400)
        do { _ = try await media().upload(file, conversation: "1", request: bucket.request, kept: kept); XCTFail("it broke off") } catch {}
        XCTAssertEqual(bucket.parts.keys.sorted(), [1, 2, 3])
        let record = try XCTUnwrap(kept.read())
        XCTAssertNotNil(record.upload)

        bucket.refuseParts(from: nil, with: 0); bucket.putNumbers = []
        let shares = Shares()
        let object = try await media().upload(file, conversation: "1", request: bucket.request, progress: { shares.add($0) }, kept: kept)
        XCTAssertEqual(Set(bucket.begun.map(\.request)), [record.request], "the storage is asked for the same upload")
        XCTAssertTrue(bucket.putNumbers.allSatisfy { $0 > 3 }, "what it has does not go again: \(bucket.putNumbers)")
        XCTAssertGreaterThan(try XCTUnwrap(shares.all.first), 0.2, "the ring starts from where the last attempt got to")
        XCTAssertEqual(try XCTUnwrap(shares.all.last), 1, accuracy: 0.001)

        let whole = folder.appendingPathComponent("whole"), opened = folder.appendingPathComponent("opened")
        try bucket.assembled.write(to: whole)
        try mediaDecryptFile(key: object.key, sha256: object.sha256, size: UInt64(object.size), source: whole.path, destination: opened.path)
        XCTAssertEqual(try Data(contentsOf: opened), try Data(contentsOf: file))
    }

    func testAnUploadTheStorageForgotBeginsAnewWithTheSameBytes() async throws {
        let file = try plain(500_000), kept = try queued()
        bucket.refuseParts(from: 2, with: 400)
        _ = try? await media().upload(file, conversation: "1", request: bucket.request, kept: kept)
        bucket.refuseParts(from: nil, with: 0)
        bucket.forget()
        _ = try await media().upload(file, conversation: "1", request: bucket.request, kept: kept)
        XCTAssertEqual(Set(bucket.begun.map(\.request)).count, 2)
        XCTAssertEqual(Set(bucket.begun.map(\.sha)).count, 1, "nothing is encrypted twice")
    }

    /// A small file, a protected chat's too: its repeats are one upload, not one more of the few that may be open.
    func testASmallFilesRepeatsAreOneUpload() async throws {
        let kept = MemoryKeptUpload(), file = try plain(300_000)
        bucket.refuseParts(from: 1, with: 400)
        for _ in 1...3 { _ = try? await media().upload(file, conversation: "1", request: bucket.request, kept: kept) }
        bucket.refuseParts(from: nil, with: 0)
        _ = try await media().upload(file, conversation: "1", request: bucket.request, kept: kept)
        XCTAssertEqual(bucket.begun.count, 4); XCTAssertEqual(Set(bucket.begun.map(\.request)).count, 1)
        XCTAssertEqual(Set(bucket.begun.map(\.sha)).count, 1)
    }

    func testABrokenCiphertextIsMadeAgain() async throws {
        let file = try plain(500_000), kept = try queued()
        bucket.refuseParts(from: 2, with: 400)
        _ = try? await media().upload(file, conversation: "1", request: bucket.request, kept: kept)
        bucket.refuseParts(from: nil, with: 0)
        try Data([1, 2, 3]).write(to: kept.sealed)
        _ = try await media().upload(file, conversation: "1", request: bucket.request, kept: kept)
        XCTAssertEqual(Set(bucket.begun.map(\.sha)).count, 2)
    }

    /// Links live an hour, a slow upload longer: a refused one is asked for again, once.
    func testAnEndedLinkIsAskedForAgain() async throws {
        let file = try plain(500_000)
        bucket.endLinks()
        _ = try await media().upload(file, conversation: "1", request: bucket.request, kept: try queued())
        XCTAssertGreaterThan(bucket.asked["media_upload_status"] ?? 0, 0)
        XCTAssertEqual(bucket.parts.count, bucket.partCount)
    }

    func testAPartTheStorageMissesAtTheEndGoesAgain() async throws {
        bucket.loseOnFinish = 2
        _ = try await media().upload(try plain(500_000), conversation: "1", request: bucket.request, kept: try queued())
        XCTAssertEqual(bucket.asked["media_upload_finish"], 2)
        XCTAssertEqual(bucket.putNumbers.filter { $0 == 2 }.count, 2)
    }

    /// The app put away hands the system many parts at once: it runs no more to give them one by one.
    func testPartsAreGivenAheadOnceTheAppIsAway() async throws {
        MediaUploads.shared.away = true
        bucket.delay = 0.05
        _ = try await media().upload(try plain(1_000_000), conversation: "1", request: bucket.request, kept: try queued())
        XCTAssertEqual(bucket.parts.count, bucket.partCount)
    }

    /// With the app away there may be no socket to ask a link by: what the system has already goes on.
    func testAPartWithoutALinkDoesNotTakeBackTheOthers() async throws {
        MediaUploads.shared.away = true
        bucket.delay = 0.3
        let bucket = self.bucket!
        var asked = 0
        let request: EncryptedMedia.Request = { op, params in
            if op == "media_upload_status" { asked += 1; throw ChatError.cancelled }
            return try await bucket.request(op, params)
        }
        let kept = try queued(), file = try plain(1_000_000)
        do { _ = try await media().upload(file, conversation: "1", request: request, kept: kept); XCTFail("no links") } catch {}
        XCTAssertEqual(bucket.parts.keys.sorted(), [1, 2, 3, 4], "those that had a link")
        XCTAssertGreaterThan(asked, 0)
        MediaUploads.shared.away = false; bucket.delay = 0; bucket.putNumbers = []
        _ = try await media().upload(file, conversation: "1", request: bucket.request, kept: kept)
        XCTAssertEqual(bucket.putNumbers.sorted(), Array(5...bucket.partCount))
    }
    /// With the app away the parts lie in the system's queue longer than a PUT may be silent on the screen: they stay there.
    func testPartsInTheSystemsQueueAreNotTakenBack() async throws {
        let patience = BucketRoute.shared.directPatience
        defer { BucketRoute.shared.directPatience = patience }
        BucketRoute.shared.directPatience = 1
        _ = try await media().upload(try plain(200_000), conversation: "1", request: bucket.request, kept: nil)
        bucket.forget(); bucket.putNumbers = []
        MediaUploads.shared.away = true
        bucket.delay = 2.5
        _ = try await media().upload(try plain(600_000), conversation: "1", request: bucket.request, kept: try queued())
        XCTAssertEqual(bucket.putNumbers.sorted(), Array(1...bucket.partCount), "each once")
        XCTAssertFalse(BucketRoute.shared.runsOnlyWithTheApp)
    }
    /// Many parts begin at once and need links: one question brings them all.
    func testPartsGivenAheadAskForTheirLinksOnce() async throws {
        MediaUploads.shared.away = true
        bucket.delay = 0.05
        _ = try await media().upload(try plain(3_000_000), conversation: "1", request: bucket.request, kept: try queued())
        XCTAssertEqual(bucket.asked["media_upload_status"], 1)
    }

    func testADownloadGoesOnFromItsBytes() async throws {
        let file = try plain(20 << 20), sealed = folder.appendingPathComponent("sealed")
        let made = try mediaEncryptFile(source: file.path, destination: sealed.path)
        bucket.object = try Data(contentsOf: sealed)
        let id = UUID().uuidString.lowercased()
        let object = EncryptedObject(object: id, key: made.key, sha256: made.sha256, size: Int64(made.size), mime: "application/octet-stream")
        defer { try? FileManager.default.removeItem(at: EncryptedMedia.partial(id)) }
        bucket.breakGets(after: 17 << 20)
        // The app is closed while the bucket is silent: nobody cancels the download, it is just gone. Here it ends by a
        // refusal of the bucket.
        bucket.refuseGets(after: 1)
        do { _ = try await media().ciphertext(object); XCTFail("it broke off") } catch {}
        let have = try XCTUnwrap(EncryptedMedia.byteCount(EncryptedMedia.partial(id)), "what came stays")
        XCTAssertGreaterThan(have, 0)

        bucket.breakGets(after: nil); bucket.refuseGets(after: nil); bucket.ranges = []
        let shares = Shares()
        let whole = try await media().ciphertext(object, progress: { shares.add($0) })
        defer { try? FileManager.default.removeItem(at: whole) }
        XCTAssertEqual(bucket.ranges.first, have, "the next run goes on from there")
        XCTAssertGreaterThan(try XCTUnwrap(shares.all.first), 0.1)
        XCTAssertEqual(try Data(contentsOf: whole), bucket.object)
        XCTAssertFalse(FileManager.default.fileExists(atPath: EncryptedMedia.partial(id).path))

        // Closed with every byte here, before the file was taken: nothing comes a second time.
        try bucket.object.write(to: EncryptedMedia.partial(id))
        bucket.ranges = []
        let again = try await media().ciphertext(object)
        defer { try? FileManager.default.removeItem(at: again) }
        XCTAssertEqual(bucket.ranges, [Int64(bucket.object.count)])
        XCTAssertEqual(try Data(contentsOf: again), bucket.object)
    }

    /// A photo on a poor link: what came before the tries ended is not asked for again.
    func testASmallerDownloadGoesOnFromItsBytesToo() async throws {
        let file = try plain(3 << 20), sealed = folder.appendingPathComponent("sealed")
        let made = try mediaEncryptFile(source: file.path, destination: sealed.path)
        bucket.object = try Data(contentsOf: sealed)
        let id = UUID().uuidString.lowercased()
        let object = EncryptedObject(object: id, key: made.key, sha256: made.sha256, size: Int64(made.size), mime: "image/jpeg")
        defer { try? FileManager.default.removeItem(at: EncryptedMedia.partial(id)) }
        bucket.breakGets(after: 1 << 20); bucket.refuseGets(after: 1)
        do { _ = try await media().ciphertext(object); XCTFail("it broke off") } catch {}
        let have = try XCTUnwrap(EncryptedMedia.byteCount(EncryptedMedia.partial(id)), "what came stays")
        XCTAssertGreaterThan(have, 0)
        bucket.breakGets(after: nil); bucket.refuseGets(after: nil); bucket.ranges = []
        let whole = try await media().ciphertext(object)
        defer { try? FileManager.default.removeItem(at: whole) }
        XCTAssertEqual(bucket.ranges, [have], "the next run goes on from there")
        XCTAssertEqual(try Data(contentsOf: whole), bucket.object)
        XCTAssertFalse(FileManager.default.fileExists(atPath: EncryptedMedia.partial(id).path))
    }

    /// Scrolled away and back: the photo goes on. Stopped by the person: nothing of it stays.
    func testADownloadLeftBehindKeepsItsBytesAndOneStoppedDoesNot() async throws {
        let file = try plain(3 << 20), sealed = folder.appendingPathComponent("sealed")
        let made = try mediaEncryptFile(source: file.path, destination: sealed.path)
        bucket.object = try Data(contentsOf: sealed)
        let id = UUID().uuidString.lowercased(), media = media(), place = EncryptedMedia.partial(id)
        defer { try? FileManager.default.removeItem(at: place) }
        EncryptedFiles.shared.remember(MediaFile(object: id, key: made.key.base64EncodedString(), sha256: made.sha256.base64EncodedString(), size: Int64(made.size), kind: "photo", mime: "image/jpeg"))
        bucket.breakGets(after: 1 << 20, holds: true)
        func begin() async throws -> Task<URL, Error> {
            let work = Task { try await media.open(id) }
            for _ in 0..<1000 where (EncryptedMedia.byteCount(place) ?? 0) < 1 << 20 { try await Task.sleep(nanoseconds: 5_000_000) }
            return work
        }
        let scrolled = try await begin()
        scrolled.cancel(); _ = try? await scrolled.value
        try await Task.sleep(nanoseconds: 200_000_000)
        let have = try XCTUnwrap(EncryptedMedia.byteCount(place), "what came stays")
        XCTAssertEqual(have, 1 << 20)
        bucket.breakGets(after: nil); bucket.ranges = []
        let whole = try await media.open(id)
        defer { try? FileManager.default.removeItem(at: whole) }
        XCTAssertEqual(bucket.ranges, [have]); XCTAssertEqual(try Data(contentsOf: whole), try Data(contentsOf: file))

        for stop in [{ media.discard(id) }, { media.discardAll() }, { media.forget() }] {
            bucket.breakGets(after: 1 << 20, holds: true)
            if !media.available { break }
            let work = try await begin()
            stop()
            work.cancel(); stop()
            _ = try? await work.value
            for _ in 0..<200 where FileManager.default.fileExists(atPath: place.path) { try await Task.sleep(nanoseconds: 5_000_000) }
            XCTAssertFalse(FileManager.default.fileExists(atPath: place.path))
            EncryptedFiles.shared.remember(MediaFile(object: id, key: made.key.base64EncodedString(), sha256: made.sha256.base64EncodedString(), size: Int64(made.size), kind: "photo", mime: "image/jpeg"))
        }
    }
    func testAFileTheStorageHasNotLeavesNothingAndThePartsHaveALimit() async throws {
        let id = UUID().uuidString.lowercased(), media = media()
        let object = EncryptedObject(object: id, key: Data(count: 32), sha256: Data(count: 32), size: 1 << 20, mime: "image/jpeg")
        // Refused before its first byte.
        bucket.object = Data(count: 1 << 20); bucket.refuseGets(after: 0)
        do { _ = try await media.ciphertext(object); XCTFail("refused") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: EncryptedMedia.partial(id).path), "an empty part is not kept")

        let names = (0..<4).map { _ in UUID().uuidString.lowercased() }
        defer { names.forEach { try? FileManager.default.removeItem(at: EncryptedMedia.partial($0)) } }
        EncryptedMedia.erasePartials()
        for (index, name) in names.enumerated() {
            try Data(count: 1000).write(to: EncryptedMedia.partial(name))
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(index - 10))], ofItemAtPath: EncryptedMedia.partial(name).path)
        }
        func left() -> [Bool] { names.map { FileManager.default.fileExists(atPath: EncryptedMedia.partial($0).path) } }
        media.trimPartials(besides: names[3], limit: 2500)
        XCTAssertEqual(left(), [false, false, true, true], "the oldest go")
        media.trimPartials(besides: names[2], limit: 10)
        XCTAssertEqual(left(), [false, false, true, false], "the one just stopped stays")
    }

    func testACancelledDownloadLeavesNothing() async throws {
        bucket.object = Data(count: 20 << 20); bucket.breakGets(after: 4 << 20, holds: true)
        let id = UUID().uuidString.lowercased(), media = media()
        let object = EncryptedObject(object: id, key: Data(count: 32), sha256: Data(count: 32), size: 20 << 20, mime: "application/octet-stream")
        let work = Task { try await media.ciphertext(object) }
        while (EncryptedMedia.byteCount(EncryptedMedia.partial(id)) ?? 0) == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        work.cancel()
        _ = try? await work.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: EncryptedMedia.partial(id).path))
    }

    /// A protected chat's file: its key is nowhere but in the vault, and its encrypted copy in the queue is what goes up.
    func testAProtectedChatsUploadIsKeptInTheVault() throws {
        let archive = try XCTUnwrap(SealedArchive.open(folder: folder.appendingPathComponent("archive"), key: Data(repeating: 7, count: 32)))
        let documents = folder.appendingPathComponent("documents")
        let storage = SealedOutboxStorage(plain: try FileOutboxStorage(account: "a", documents: documents))
        storage.use(archive)
        let file = try plain(300_000)
        var item = PendingMessage(key: ChatIDs.messageKey(), conversation: "1", text: "", status: .uncertain, queued_at: 1,
                                  media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "a.bin", size: 300_000, bytes: Data(), file: file))
        item.sealed = true
        try storage.write(item)
        let kept = try XCTUnwrap(storage.keptUpload(item, slot: "media"))
        XCTAssertFalse(kept.replaceable)
        var record = try XCTUnwrap(kept.read())
        XCTAssertEqual(record.total, EncryptedMedia.byteCount(kept.sealed)); XCTAssertEqual(record.size, 300_000)
        record.upload = "u1"
        kept.write(record)
        XCTAssertEqual(kept.read(), record, "the next run asks for the same upload")
        XCTAssertEqual(try storage.item(key: item.key)?.media?.size, 300_000)
        let key = record.key.base64EncodedString()
        for case let url as URL in FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)! {
            guard let bytes = try? Data(contentsOf: url) else { continue }
            XCTAssertNil(bytes.range(of: Data(key.utf8)), url.lastPathComponent)
            XCTAssertNil(bytes.range(of: record.key), url.lastPathComponent)
        }
        try storage.remove(key: item.key)
        kept.write(record)
        XCTAssertNil(try storage.item(key: item.key), "a deleted message does not come back")
    }

    /// The same through a break: the app closed, the archive and the media opened anew, only the missing parts go up.
    func testAProtectedChatsUploadGoesOnInTheNextRun() async throws {
        let home = folder.appendingPathComponent("archive"), secret = Data(repeating: 7, count: 32), documents = folder.appendingPathComponent("documents")
        let file = try plain(1_000_000), content = try Data(contentsOf: file)
        let key = ChatIDs.messageKey()
        func run() throws -> SealedOutboxStorage {
            let storage = SealedOutboxStorage(plain: try FileOutboxStorage(account: "a", documents: documents))
            storage.use(try XCTUnwrap(SealedArchive.open(folder: home, key: secret)))
            return storage
        }
        /// As the queue sends it: what it holds, by its own file and its own record.
        func send(_ storage: SealedOutboxStorage, progress: UploadProgress? = nil) async throws -> UploadedObject {
            let item = try XCTUnwrap(try storage.item(key: key))
            return try await media().upload(try XCTUnwrap(item.media?.file), conversation: "1", request: bucket.request, progress: progress, kept: try XCTUnwrap(storage.keptUpload(item, slot: "media")))
        }
        do {
            let storage = try run()
            var item = PendingMessage(key: key, conversation: "1", text: "", status: .uncertain, queued_at: 1,
                                      media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "a.bin", size: Int64(content.count), bytes: Data(), file: file))
            item.sealed = true
            try storage.write(item)
            bucket.refuseParts(from: 4, with: 400)
            do { _ = try await send(storage); XCTFail("it broke off") } catch {}
            storage.use(nil)
        }
        XCTAssertEqual(bucket.parts.keys.sorted(), [1, 2, 3])
        // The system cleared the opened copy meanwhile: the queue's own encrypted one is enough.
        try? FileManager.default.removeItem(at: MediaDraft.drafts.appendingPathComponent("sealed-\(key)-media.bin"))

        bucket.refuseParts(from: nil, with: 0); bucket.putNumbers = []
        let storage = try run(), shares = Shares()
        let object = try await send(storage, progress: { shares.add($0) })
        XCTAssertEqual(bucket.begun.count, 2)
        XCTAssertEqual(Set(bucket.begun.map(\.request)).count, 1, "the storage is asked for the same upload")
        XCTAssertEqual(Set(bucket.begun.map(\.sha)).count, 1, "nothing is encrypted twice")
        XCTAssertEqual(bucket.putNumbers.sorted(), Array(4...bucket.partCount), "only what it has not got goes up")
        XCTAssertGreaterThan(try XCTUnwrap(shares.all.first), 0.2)

        let whole = folder.appendingPathComponent("whole"), opened = folder.appendingPathComponent("opened")
        try bucket.assembled.write(to: whole)
        try mediaDecryptFile(key: object.key, sha256: object.sha256, size: UInt64(object.size), source: whole.path, destination: opened.path)
        XCTAssertEqual(try Data(contentsOf: opened), content)
        try storage.remove(key: key)
    }

    /// A video goes without its metadata (MediaSending.video), in a protected chat too: the queue's copy, encrypted as it was
    /// picked, is not what goes up. What goes is kept beside it and made once.
    func testAProtectedChatsVideoIsNotSentAsItWasPicked() async throws {
        let home = folder.appendingPathComponent("archive"), secret = Data(repeating: 7, count: 32), key = ChatIDs.messageKey()
        func run() throws -> SealedOutboxStorage {
            let storage = SealedOutboxStorage(plain: try FileOutboxStorage(account: "a", documents: folder.appendingPathComponent("documents")))
            storage.use(try XCTUnwrap(SealedArchive.open(folder: home, key: secret)))
            return storage
        }
        let clean = Data(repeating: 9, count: 900_000)
        var made = 0
        func send(_ storage: SealedOutboxStorage) async throws -> UploadedObject {
            let item = try XCTUnwrap(try storage.item(key: key))
            return try await media().upload(try XCTUnwrap(item.media?.file), conversation: "1", request: bucket.request, kept: try XCTUnwrap(storage.keptUpload(item, slot: "media"))) {
                made += 1
                let file = EncryptedMedia.temporary("source")
                try clean.write(to: file)
                return file
            }
        }
        var item = PendingMessage(key: key, conversation: "1", text: "", status: .uncertain, queued_at: 1,
                                  media: MediaDraft(id: ChatIDs.messageKey(), kind: .video, name: "a.mov", size: 1_000_000, bytes: Data(), file: try plain(1_000_000)))
        item.sealed = true
        let first = try run()
        try first.write(item)
        bucket.refuseParts(from: 4, with: 400)
        do { _ = try await send(first); XCTFail("it broke off") } catch {}
        first.use(nil)

        bucket.refuseParts(from: nil, with: 0); bucket.putNumbers = []
        let storage = try run(), object = try await send(storage)
        XCTAssertEqual(made, 1); XCTAssertEqual(Set(bucket.begun.map(\.sha)).count, 1); XCTAssertEqual(Set(bucket.begun.map(\.request)).count, 1)
        XCTAssertEqual(bucket.putNumbers.sorted(), Array(4...bucket.partCount))
        let whole = folder.appendingPathComponent("whole"), opened = folder.appendingPathComponent("opened")
        try bucket.assembled.write(to: whole)
        try mediaDecryptFile(key: object.key, sha256: object.sha256, size: UInt64(object.size), source: whole.path, destination: opened.path)
        XCTAssertEqual(try Data(contentsOf: opened), clean)
        for case let url as URL in FileManager.default.enumerator(at: home, includingPropertiesForKeys: nil)! {
            XCTAssertNil((try? Data(contentsOf: url))?.range(of: object.key), "its key is only in the vault: \(url.lastPathComponent)")
        }
        try storage.remove(key: key)
        XCTAssertFalse(FileManager.default.enumerator(at: home, includingPropertiesForKeys: nil)!.contains { ($0 as? URL)?.lastPathComponent == "media-sent" })
    }

    func testTheMeterTellsTheTimeLeftAndTheWait() throws {
        XCTAssertNil(TransferMeter(total: 1_000_000))
        var meter = try XCTUnwrap(TransferMeter(total: 100_000_000))
        XCTAssertEqual(meter.reading(at: 0).state, .preparing)
        // It goes on from a half: that is no speed.
        meter.moved(to: 0.5, at: 0)
        XCTAssertNil(meter.reading(at: 1).secondsLeft)
        for second in 1...20 { meter.moved(to: 0.5 + Double(second) / 100, at: Double(second)) }
        XCTAssertEqual(meter.reading(at: 20).secondsLeft, 30)
        XCTAssertEqual(meter.reading(at: 20).done, 70_000_000)
        XCTAssertEqual(meter.reading(at: 36).state, .waiting)
        meter.moved(to: 0.71, at: 60)
        XCTAssertEqual(meter.reading(at: 60).state, .moving); XCTAssertNil(meter.reading(at: 60).secondsLeft)
        meter.pause()
        XCTAssertEqual(meter.reading(at: 61).state, .waiting)
        XCTAssertFalse(TransferText.line(meter.reading(at: 61)).isEmpty)
    }

    /// A narrow bubble drops the sizes and keeps the time left; the kind of line stays as the numbers change.
    func testANarrowBubbleKeepsTheTimeLeft() {
        func reading(_ state: TransferMeter.State, _ done: Int64, _ left: Int?) -> TransferMeter.Reading { .init(state: state, done: done, total: 1_280_000_000, secondsLeft: left) }
        let moving = reading(.moving, 64_000_000, 240), waiting = reading(.waiting, 64_000_000, nil)
        let whole = TransferText.longest(total: 1_280_000_000), compact = TransferText.longest(total: 1_280_000_000) { $0.count < whole.count }
        XCTAssertLessThan(compact.count, whole.count)
        XCTAssertEqual(TransferText.fitting(moving) { $0.count <= whole.count }, TransferText.line(moving))
        // This line would fit, a longer one of the same file would not.
        let narrow = TransferText.fitting(moving) { $0.count < whole.count }
        XCTAssertNotEqual(narrow, TransferText.line(moving)); XCTAssertTrue(narrow.contains(TransferText.time(240)), narrow)
        XCTAssertNotEqual(TransferText.fitting(waiting) { $0.count <= compact.count }, TransferText.fitting(reading(.moving, 64_000_000, nil)) { $0.count <= compact.count })
        let time = TransferText.fitting(moving) { $0.count < compact.count }
        XCTAssertTrue(time.contains(TransferText.time(240)) && !time.contains("%"), time)
        // Hours take more room than was kept for them: shorter still, never cut.
        let hours = TransferText.fitting(reading(.moving, 64_000_000, 11 * 3600 + 55 * 60)) { $0.count <= compact.count }
        XCTAssertLessThanOrEqual(hours.count, compact.count)
        XCTAssertFalse(TransferText.fitting(reading(.moving, 1_279_999_999, nil)) { $0.count < 6 }.contains("100"))
    }
}

/// A second big file waits for the first and holds nobody behind it; a message whose file found no place at the storage waits.
@MainActor final class UploadPlaceTests: ScriptedChatCase {
    func testTooManyUploadsIsAWaitAndTheRepeatAsksForTheSameUpload() async throws {
        server.features += ["encrypted_media"]; server.hosts = ["127.0.0.1:9"]
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.chat("220"))
            case "messages": return self.page(50...50, params["conversation_id"] as! String)
            case "media_upload_begin": return ScriptedServer.Refusal(code: 429, reason: "media_too_many_uploads")
            default: return [String: Any]()
            }
        }
        defer { EncryptedMedia.shared.forget() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("places-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let disk = try FileOutboxStorage(account: "a", documents: folder)
        let item = PendingMessage(key: ChatIDs.messageKey(), conversation: "220", text: "", status: .uncertain, queued_at: 1,
                                  media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "a.txt", size: 3, bytes: Data([1, 2, 3])))
        try disk.write(item)
        let store = await connected(outbox: disk)
        await wait("refused") { self.server.count("media_upload_begin") >= 1 && store.pending.first?.status == .uncertain && !store.sending.contains(item.key) }
        await store.transmit(item)
        let requests = server.log.filter { $0.op == "media_upload_begin" }.compactMap { $0.params["client_request_id"] as? String }
        XCTAssertGreaterThanOrEqual(requests.count, 2); XCTAssertEqual(Set(requests).count, 1)
        XCTAssertEqual(store.pending.first?.status, .uncertain, "not refused for good")
    }

    // MARK: The app put away with a file on its way (ChatStore.putAway)

    private var bucket: Bucket!
    private var folder: URL!
    private var ends: [String?] = []
    /// A chat with a file of 24 parts on its way, a few of them in the bucket.
    private func sendingAFile() async throws -> (store: ChatStore, item: PendingMessage, sending: Task<Bool, Never>) {
        let bucket = try await Bucket.start(), folder = FileManager.default.temporaryDirectory.appendingPathComponent("away-" + UUID().uuidString)
        self.bucket = bucket; self.folder = folder; ends = []
        BucketRoute.shared.retryDelays = []
        addTeardownBlock { @MainActor in
            bucket.stop(); BucketRoute.shared.retryDelays = [2, 5]; MediaUploads.shared.away = false
            EncryptedMedia.shared.forget(); try? FileManager.default.removeItem(at: folder)
        }
        server.features += ["encrypted_media"]; server.hosts = ["127.0.0.1:\(bucket.port)"]
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.chat("220"))
            case "messages": return self.page(50...50, params["conversation_id"] as! String)
            case "send": return ["message": self.json(self.message(60, "220", "", from: "1", key: params["client_message_id"] as? String))]
            case let op where op.hasPrefix("media_upload_"):
                do { return try bucket.answers(op, params) } catch let error as ChatError { return ScriptedServer.Refusal(code: error.code, reason: error.reason) } catch { return nil }
            default: return [String: Any]()
            }
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("big.bin"), size = 3_000_000
        try Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 ^ ($0 >> 9)) }).write(to: file)
        let store = await connected(outbox: try FileOutboxStorage(account: "a", documents: folder))
        bucket.delay = 0.15
        let item = PendingMessage(key: ChatIDs.messageKey(), conversation: "220", text: "", status: .sending, queued_at: 1,
                                  media: MediaDraft(id: ChatIDs.messageKey(), kind: .file, name: "big.bin", size: Int64(size), bytes: Data(), file: file))
        let sending = Task { await store.transmit(item) }
        await wait("on its way") { bucket.parts.count >= 2 }
        return (store, item, sending)
    }
    private func putAway(_ store: ChatStore) {
        MediaUploads.shared.away = true; store.setActive(false)
        store.putAway(linger: 0.1) { self.ends.append($0) }
    }
    private func comeBack(_ store: ChatStore) { MediaUploads.shared.away = false; store.leaveBackground(); store.setActive(true) }
    /// Put away, and iOS took the time back: the socket is gone, the system has the parts.
    private func closed(_ store: ChatStore) async {
        putAway(store)
        await pause(0.2)
        XCTAssertEqual(store.endBackground(), "220", "the person is told that it waits")
        XCTAssertFalse(store.running)
        XCTAssertLessThan(bucket.parts.count, bucket.partCount)
    }

    /// The upload goes on past the usual time of the socket, and after iOS took the time back as well. The message waits, not
    /// refused, and goes on return.
    func testAFileOnItsWayIsNotCutShortWhenTheAppIsPutAway() async throws {
        let (store, _, sending) = try await sendingAFile()
        putAway(store)
        let before = bucket.parts.count
        await wait("it goes on past the usual time") { self.bucket.parts.count >= before + 4 }
        XCTAssertTrue(store.connected); XCTAssertTrue(ends.isEmpty); XCTAssertEqual(store.pending.first?.status, .sending)

        XCTAssertEqual(store.endBackground(), "220", "the person is told that it waits")
        XCTAssertFalse(store.connected)
        XCTAssertLessThan(bucket.parts.count, bucket.partCount)
        await wait("the system brings up the rest without the socket") { self.bucket.parts.count == self.bucket.partCount }
        _ = await sending.value
        XCTAssertEqual(store.pending.map(\.status), [.uncertain], "not refused")
        XCTAssertEqual(server.count("send"), 0)

        bucket.putNumbers = []; bucket.delay = 0
        comeBack(store)
        await wait("it goes") { store.pending.isEmpty && self.server.count("send") == 1 }
        XCTAssertTrue(bucket.putNumbers.isEmpty, "what the storage has does not go again")
        XCTAssertEqual(Set(bucket.begun.map(\.sha)).count, 1); XCTAssertEqual(Set(bucket.begun.map(\.request)).count, 1)
    }

    /// Back on the screen while the first attempt still uploads over the socket it no longer has: it goes on, one message goes,
    /// and at no moment is it said to have stopped.
    func testComingBackInTheMiddleOfAnUploadSendsOneMessage() async throws {
        let (store, item, _) = try await sendingAFile()
        await closed(store)
        var said: Set<String> = []
        let watch = Task { while !Task.isCancelled { store.pending.forEach { said.insert($0.status.rawValue) }; try? await Task.sleep(nanoseconds: 1_000_000) } }
        comeBack(store)
        await wait("it goes") { store.pending.isEmpty && !store.sending.contains(item.key) }
        await pause(0.5)
        watch.cancel()
        XCTAssertEqual(server.count("send"), 1); XCTAssertEqual(said, ["sending"])
        XCTAssertEqual(bucket.putNumbers.count, bucket.partCount, "each part went once")
        XCTAssertEqual(bucket.begun.count, 1)
    }

    /// The system wakes the app when it is done with the parts: the message goes without the app coming to the screen.
    func testTheMessageGoesOnceTheSystemIsDoneWithTheParts() async throws {
        let (store, _, _) = try await sendingAFile()
        await closed(store)
        await wait("the system is done") { self.bucket.parts.count == self.bucket.partCount }
        let done = await store.finishUploads(patience: 4)
        XCTAssertTrue(done); XCTAssertEqual(server.count("send"), 1); XCTAssertTrue(store.pending.isEmpty)
        XCTAssertFalse(store.foreground); XCTAssertFalse(store.running)
        XCTAssertTrue((server.identified.last?["capabilities"] as? [String])?.contains("background") == true)
    }
    /// Its time runs out with the file still going up: the socket closes again, the parts go on.
    func testTheAppWokenForAMomentDoesNotStopTheRest() async throws {
        let (store, _, _) = try await sendingAFile()
        await closed(store)
        let done = await store.finishUploads(patience: 0.1)
        XCTAssertFalse(done); XCTAssertFalse(store.running)
        XCTAssertLessThan(bucket.parts.count, bucket.partCount)
        await wait("the rest") { self.bucket.parts.count == self.bucket.partCount }
        let sent = await store.finishUploads(patience: 4)
        XCTAssertTrue(sent); XCTAssertEqual(server.count("send"), 1)
    }

    func testCancellingStopsWhatOutlivedTheSocket() async throws {
        let (store, item, sending) = try await sendingAFile()
        await closed(store)
        store.removePending(item.key)
        _ = await sending.value
        await pause(0.4)
        let had = bucket.parts.count
        await pause(0.6)
        XCTAssertEqual(bucket.parts.count, had); XCTAssertLessThan(had, bucket.partCount)
        XCTAssertTrue(store.pending.isEmpty)
        comeBack(store)
        await wait("connected") { store.connected }
        await pause(0.3)
        XCTAssertEqual(server.count("send"), 0)
        XCTAssertTrue(try FileOutboxStorage(account: "a", documents: folder).keys().isEmpty, "off the disk as well")
    }
    func testLeavingTheAccountStopsWhatOutlivedTheSocket() async throws {
        let (store, _, sending) = try await sendingAFile()
        await closed(store)
        store.teardown()
        _ = await sending.value
        await pause(0.4)
        let had = bucket.parts.count
        await pause(0.6)
        XCTAssertEqual(bucket.parts.count, had); XCTAssertLessThan(had, bucket.partCount)
        XCTAssertEqual(server.count("send"), 0)
    }

    func testABigFileLeavesAPlaceToSmallOnes() async {
        let store = await make(starts: false)
        try? await store.uploadPlace("big one", big: true)
        let second = Task { try await store.uploadPlace("big two", big: true) }
        await wait("in line") { store.uploadLine == ["big two"] }
        let small = Task { try await store.uploadPlace("small") }
        await wait("the small one goes past") { store.uploadsGoing == ["big one", "small"] }
        store.leaveUploads("small")
        await pause(0.15)
        XCTAssertEqual(store.uploadsGoing, ["big one"])
        store.leaveUploads("big one")
        await wait("then the second") { store.uploadsGoing == ["big two"] }
        _ = try? await second.value; _ = try? await small.value
    }
}

private final class Shares: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    var all: [Double] { lock.withLock { values } }
    func add(_ value: Double) { lock.withLock { values.append(value) } }
}

/// The chat's upload operations and the bucket behind them, on this Mac's loopback. One upload, parts of 128 KB.
private final class Bucket: @unchecked Sendable {
    private static let partSize = 128 * 1024
    private let listener: NWListener
    private let queue = DispatchQueue(label: "bucket")
    private let lock = NSRecursiveLock()
    var port: UInt16 { listener.port!.rawValue }

    private var _parts: [Int: Data] = [:], _numbers: [Int] = [], _begun: [(request: String, sha: String)] = [], _asked: [String: Int] = [:], _ranges: [Int64] = []
    private var _object = Data(), _delay = 0.0, _lose: Int?
    private var refusedFrom: Int?, refusal = 0, signature = 0, total = 0, upload = UUID().uuidString.lowercased(), known: String?, getBytes: Int?, holdsGets = false, getsBeforeRefusal: Int?
    var parts: [Int: Data] { lock.withLock { _parts } }
    var begun: [(request: String, sha: String)] { lock.withLock { _begun } }
    var asked: [String: Int] { lock.withLock { _asked } }
    var partCount: Int { lock.withLock { (total + Self.partSize - 1) / Self.partSize } }
    var assembled: Data { lock.withLock { _parts.keys.sorted().reduce(into: Data()) { $0.append(_parts[$1]!) } } }
    var putNumbers: [Int] { get { lock.withLock { _numbers } } set { lock.withLock { _numbers = newValue } } }
    var ranges: [Int64] { get { lock.withLock { _ranges } } set { lock.withLock { _ranges = newValue } } }
    var object: Data { get { lock.withLock { _object } } set { lock.withLock { _object = newValue } } }
    var delay: Double { get { lock.withLock { _delay } } set { lock.withLock { _delay = newValue } } }
    var loseOnFinish: Int? { get { lock.withLock { _lose } } set { lock.withLock { _lose = newValue } } }
    func refuseParts(from: Int?, with status: Int) { lock.withLock { refusedFrom = from; refusal = status } }
    /// The links given with the start are refused; those asked for after it are good.
    func endLinks() { lock.withLock { signature = -1 } }
    func forget() { lock.withLock { known = nil; _parts = [:]; upload = UUID().uuidString.lowercased() } }
    /// An answer to a GET stops after so many bytes: the connection dies, or (`holds`) stays silent.
    func breakGets(after bytes: Int?, holds: Bool = false) { lock.withLock { getBytes = bytes; holdsGets = holds } }
    /// After so many GETs the bucket refuses the rest.
    func refuseGets(after count: Int?) { lock.withLock { getsBeforeRefusal = count } }
    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)/\(path)")! }

    static func start() async throws -> Bucket {
        let bucket = Bucket(listener: try NWListener(using: .tcp, on: .any))
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            bucket.listener.stateUpdateHandler = { if case .ready = $0 { bucket.listener.stateUpdateHandler = nil; ready.resume() } }
            bucket.listener.newConnectionHandler = { bucket.serve($0) }
            bucket.listener.start(queue: bucket.queue)
        }
        return bucket
    }
    private init(listener: NWListener) { self.listener = listener }
    func stop() { listener.cancel() }

    var request: EncryptedMedia.Request {
        { op, params in
            let answer = try self.lock.withLock { try self.answer(op, params) }
            return try JSONSerialization.data(withJSONObject: answer)
        }
    }
    func answers(_ op: String, _ params: [String: Any]) throws -> [String: Any] { try lock.withLock { try answer(op, params) } }
    private func answer(_ op: String, _ params: [String: Any]) throws -> [String: Any] {
        _asked[op, default: 0] += 1
        func links(_ numbers: [Int], signature: Int) -> [[String: Any]] {
            numbers.map { ["number": $0, "link": ["url": url("put/\($0)?s=\(signature)").absoluteString, "headers": [String: String]()]] }
        }
        let gone = ChatError.server(code: 404, message: "gone", reason: "media_upload_gone")
        switch op {
        case "media_upload_begin":
            let request = params["client_request_id"] as! String
            _begun.append((request, params["sha256"] as! String))
            if let known, known != request { _parts = [:]; upload = UUID().uuidString.lowercased() }
            // The first of a forgotten upload's repeats: the storage knows the id, but its day is over.
            if known == nil, _begun.dropLast().contains(where: { $0.request == request }) { throw gone }
            known = request; total = Int(params["size"] as! String)!
            return ["upload_id": upload, "mode": "parts", "part_size": String(Self.partSize), "part_count": partCount, "parts": links(Array(1...min(4, partCount)), signature: signature), "expires_in": 3600]
        case "media_upload_status":
            if signature < 0 { signature = 0 }
            return ["upload_id": upload, "received": _parts.map { ["number": $0.key, "size": String($0.value.count)] as [String: Any] }, "parts": links(params["numbers"] as! [Int], signature: signature), "expires_in": 3600]
        default:
            if let lost = _lose { _lose = nil; _parts[lost] = nil }
            guard _parts.count == partCount else { throw ChatError.server(code: 409, message: "incomplete", reason: "media_incomplete") }
            return ["object": upload]
        }
    }

    // One request a connection.
    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, Data())
    }
    private func read(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { bytes, _, ended, error in
            let data = before + (bytes ?? Data())
            if let end = data.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: data[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                func header(_ name: String) -> String? { lines.first { $0.lowercased().hasPrefix(name + ":") }.map { $0.dropFirst(name.count + 1).trimmingCharacters(in: .whitespaces) } }
                let length = Int(header("content-length") ?? "0") ?? 0
                if data.count - end.upperBound >= length {
                    let body = Data(data[end.upperBound...])
                    self.queue.asyncAfter(deadline: .now() + self.delay) { self.reply(connection, lines[0].components(separatedBy: " "), header("range"), body) }
                    return
                }
            }
            if ended || error != nil { connection.cancel() } else { self.read(connection, data) }
        }
    }
    private func reply(_ connection: NWConnection, _ line: [String], _ range: String?, _ body: Data) {
        let parts = URLComponents(string: line[1])!
        var status = 200, headers = "", content = Data(), length = 0, holds = false
        lock.withLock {
            if line[0] == "PUT" {
                let number = Int(parts.path.split(separator: "/").last!)!
                _numbers.append(number)
                if parts.queryItems?.first?.value == "-1" { status = 403 }
                else if let refusedFrom, number >= refusedFrom { status = refusal }
                else { _parts[number] = body }
            } else {
                // «bytes=N-», «bytes=N-M», or no range at all.
                let bounds = (range?.dropFirst("bytes=".count).split(separator: "-") ?? []).compactMap { Int64($0) }
                let start = bounds.first ?? 0, end = min(Int64(_object.count) - 1, bounds.count > 1 ? bounds[1] : .max)
                _ranges.append(start)
                if start >= _object.count { status = 416; return }
                if let left = getsBeforeRefusal { if left == 0 { status = 400; return }; getsBeforeRefusal = left - 1 }
                content = _object[Int(start)...Int(end)]
                length = content.count
                if range != nil { status = 206; headers = "Content-Range: bytes \(start)-\(end)/\(_object.count)\r\n" }
                if let most = getBytes, content.count > most { content = content.prefix(most); holds = holdsGets }
            }
        }
        let head = "HTTP/1.1 \(status) X\r\nContent-Length: \(length)\r\nConnection: close\r\n\(headers)\r\n"
        connection.send(content: Data(head.utf8) + content, completion: .contentProcessed { _ in if !holds { connection.cancel() } })
    }
}
