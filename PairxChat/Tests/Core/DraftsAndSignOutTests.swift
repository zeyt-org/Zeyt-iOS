import XCTest
@testable import PairxChatCore

/// What was written and not sent is never lost, and what was read goes when the person signs out.
@MainActor final class DraftsAndSignOutTests: ScriptedChatCase {
    /// An account for each test: they look for its files on the disk, and run in processes side by side.
    override var account: String { "scripted-" + name.filter { $0.isLetter || $0.isNumber } }

    /// The server keeps `draft_at` after every message sent (0040_drafts.sql): the first list after a launch must not put its
    /// older, empty draft over what was written without a connection.
    func testADraftWrittenOfflineSurvivesARestartAndGoesToTheServer() async {
        let history = MemoryHistoryStorage()
        var row = chat("100", last: "50"); row.draft_at = 1_000
        server.answer = { [unowned self] op, _ in
            switch op {
            case "list": return self.list(row)
            case "save_draft": return ["draft_at": 2_000]
            default: return self.page(50...50, "100")
            }
        }
        let first = await connected(history: history)
        await open(first, "100", shows: 1)
        server.drop(); await wait("offline") { !first.connected }
        first.draft("важный черновик"); await pause(0.2)
        first.teardown(); await pause(0.2)

        server.networkGone = false; server.log = []
        let second = await make(history: history)
        XCTAssertEqual(second.drafts["100"], "важный черновик")
        await wait("it goes to the server") { self.server.log.contains { $0.op == "save_draft" && $0.params["text"] as? String == "важный черновик" } }
        XCTAssertEqual(second.drafts["100"], "важный черновик")
        await wait("the server has it") { !second.draftsDirty.contains("100") }
        XCTAssertEqual(second.draftsAt["100"], 2_000)
        // What another device changes later still comes.
        row.draft = "с другого устройства"; row.draft_at = 3_000
        second.refresh()
        await wait("the newer one") { second.drafts["100"] == "с другого устройства" }
    }

    /// A voice message, media, a sticker or a poll is not what is being written in the field, though the server clears the
    /// chat's draft with every message.
    func testAVoiceMessageKeepsTheDraftBeingWritten() async {
        server.answer = { [unowned self] op, params in
            switch op {
            case "list": return self.list(self.chat("110"))
            case "save_draft": return ["draft_at": 2_000]
            case "send": return ["message": self.json(self.message(60, "110", "", from: "1", key: params["client_message_id"] as? String))]
            default: return self.page(50...50, "110")
            }
        }
        let store = await connected()
        await open(store, "110", shows: 1)
        store.draft("пишу дальше")
        await wait("kept on the server") { self.server.count("save_draft") == 1 && !store.draftsDirty.contains("110") }
        XCTAssertNotNil(store.sendVoice(Data([1, 2, 3]), duration: 1))
        XCTAssertEqual(store.draftsHeld["110"], 1)
        await wait("put back after the message", 6) { self.server.count("save_draft") == 2 }
        XCTAssertEqual(server.log.last { $0.op == "save_draft" }?.params["text"] as? String, "пишу дальше")
        XCTAssertEqual(store.drafts["110"], "пишу дальше")
    }

    private func keepStickers() -> URL {
        let file = StickerLibraryStore.file(account: account)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertNotNil(try? Data("{}".utf8).write(to: file))
        return file
    }
    /// «Выйти»: nothing read stays on the disk, not even by a write queued a moment before; drafts do.
    func testSigningOutLeavesOnlyTheDrafts() async {
        let history = MemoryHistoryStorage()
        server.answer = { [unowned self] op, _ in
            op == "list" ? self.list(self.chat("170"), self.chat("171")) : op == "messages" ? ["messages": [self.json(self.message(5, "170", "тайна"))]] : ["draft_at": 7]
        }
        let store = await make(history: history, writeDelay: 300_000_000)
        await wait("the list") { store.conversations.count == 2 }
        store.draft("x")
        store.open(store.conversations.first { $0.id == "170" }!)
        await wait("the history") { store.messages.count == 1 }
        store.draft("недописанное"); await pause(0.5)
        XCTAssertTrue(history.rows.values.contains { $0.contains("тайна") })
        store.rememberReading(conversation: "171", thread: nil, message: "5", offset: 1)
        let stickers = keepStickers()
        store.received(message(6, "170", "ещё тайна")); await pause(0.02)   // a write is queued
        store.teardown()
        LocalData.signOut(account: account, history: history, temporary: false)
        store.rememberReading(conversation: "170", thread: nil, message: "5", offset: 0)   // the screen closing late
        await pause(1)
        XCTAssertEqual(Array(history.rows.keys), [HistoryCache.key(account)])
        XCTAssertFalse(FileManager.default.fileExists(atPath: stickers.path), "the sticker library goes too")
        XCTAssertFalse(history.rows.values.contains { $0.contains("тайна") || $0.contains("chat170") })
        // The same person again: the words are there before any list, and after it.
        let again = await make(history: history)
        XCTAssertEqual(again.drafts["170"], "недописанное")
        await wait("the list") { again.conversations.count == 2 }; await pause(0.2)
        XCTAssertEqual(again.drafts["170"], "недописанное")
    }
    func testADeletedAccountLeavesNothing() async {
        let history = MemoryHistoryStorage()
        server.answer = { [unowned self] op, _ in op == "list" ? self.list(self.chat("170")) : ["messages": [self.json(self.message(5, "170", "тайна"))]] }
        let store = await make(history: history, writeDelay: 200_000_000)
        await wait("the list") { !store.conversations.isEmpty }
        let stickers = keepStickers()
        store.teardown()
        LocalData.erase(account: account, documents: FileManager.default.temporaryDirectory, history: history)
        await pause(0.6)
        XCTAssertTrue(history.rows.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stickers.path))
    }

    func testOldTemporaryFilesOfMediaAreSweptAndNothingElse() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("sweep-\(UUID().uuidString)"), drafts = folder.appendingPathComponent("drafts")
        defer { try? files.removeItem(at: folder) }
        try files.createDirectory(at: drafts, withIntermediateDirectories: true)
        let mine = ["zeyt-sealed-\(UUID().uuidString)", "zeyt-source-\(UUID().uuidString).mp4",
                    "story-camera-\(UUID().uuidString).mov", "story-pick-\(UUID().uuidString).heic"], others = ["zeyt-sealed-notes.txt", "zeyt-story-\(UUID().uuidString).mp4", "story-pick-notes.mov", "photo.jpg"]
        for name in mine + others { try Data([1]).write(to: folder.appendingPathComponent(name)) }
        for name in ["picked.mov", "sealed-key-media.bin"] { try Data([1]).write(to: drafts.appendingPathComponent(name)) }
        let names = { (url: URL) in Set((try? files.contentsOfDirectory(atPath: url.path)) ?? []) }
        MediaTemporary.sweep(in: folder, drafts: drafts)
        XCTAssertEqual(names(folder), Set(mine + others + ["drafts"]), "not a day old")
        MediaTemporary.sweep(now: Date().addingTimeInterval(90_000), in: folder, drafts: drafts)
        XCTAssertEqual(names(folder), Set(others + ["drafts"]))
        XCTAssertEqual(names(drafts), ["sealed-key-media.bin"], "what waits in the encrypted queue is in use")
        MediaTemporary.removeAll(in: folder, drafts: drafts)
        XCTAssertEqual(names(drafts), [])
    }

    func testOldCopiesOfOpenedAttachmentsAreSweptAndNothingElse() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("copies-\(UUID().uuidString)")
        defer { try? files.removeItem(at: folder) }
        let old = "zeyt-copy-\(UUID().uuidString)", edited = "zeyt-copy-\(UUID().uuidString)"
        let others = ["zeyt-copy-notes", "zeyt-copy-\(UUID().uuidString)-mine", "copy-\(UUID().uuidString)"]
        let later = Date().addingTimeInterval(90_000)
        for name in [old, edited] + others {
            let copy = folder.appendingPathComponent(name)
            try files.createDirectory(at: copy, withIntermediateDirectories: true)
            try Data([1]).write(to: copy.appendingPathComponent("Plan.pdf"))
        }
        // A file of that name is not one of ours: the copies are folders.
        let file = "zeyt-copy-\(UUID().uuidString)"
        try Data([1]).write(to: folder.appendingPathComponent(file))
        // Another app saved into it an hour before.
        try files.setAttributes([.modificationDate: later.addingTimeInterval(-3_600)], ofItemAtPath: folder.appendingPathComponent(edited + "/Plan.pdf").path)
        let names = { Set((try? files.contentsOfDirectory(atPath: folder.path)) ?? []) }
        MediaTemporary.sweepCopies(in: folder)
        XCTAssertEqual(names(), Set([old, edited, file] + others), "not a day old")
        MediaTemporary.sweepCopies(now: later, in: folder)
        XCTAssertEqual(names(), Set([edited, file] + others))
    }

    func testAStorysOriginalGoesOnlyFromTheTemporaryFolder() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("story-source-\(UUID().uuidString)"), drafts = folder.appendingPathComponent("drafts")
        defer { try? files.removeItem(at: folder) }
        try files.createDirectory(at: drafts, withIntermediateDirectories: true)
        let name = "story-camera-\(UUID().uuidString).mov"
        let recorded = folder.appendingPathComponent(name), other = folder.appendingPathComponent("source.mov"), inDraft = drafts.appendingPathComponent(name)
        for file in [recorded, other, inDraft] { try Data([1]).write(to: file); MediaTemporary.removeStorySource(file, in: folder) }
        XCTAssertFalse(files.fileExists(atPath: recorded.path))
        XCTAssertTrue(files.fileExists(atPath: other.path))
        XCTAssertTrue(files.fileExists(atPath: inDraft.path), "a draft's source is the draft's")
    }

    func testADraftKeepsItsVideoAfterTheOriginalGoes() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("story-draft-\(UUID().uuidString)")
        defer { try? files.removeItem(at: folder) }
        let recorded = files.temporaryDirectory.appendingPathComponent("story-pick-\(UUID().uuidString).mov")
        try Data([1, 2, 3]).write(to: recorded)
        let store = StoryDraftStore(directory: folder)
        try store.save(StoryEditorDraft(kind: "video", file: "source.mov", canvasWidth: 390, savedAt: Date().timeIntervalSince1970), source: recorded, drawing: nil)
        MediaTemporary.removeStorySource(recorded)
        XCTAssertFalse(files.fileExists(atPath: recorded.path))
        XCTAssertEqual(try Data(contentsOf: store.sourceURL(XCTUnwrap(store.load()))), Data([1, 2, 3]))
    }
}
