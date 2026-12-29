import XCTest
@testable import PairxChatCore

/// Sticker sets people make end to end through the demonstration server: the
/// library, a set's sheet operations and sending one of its stickers.
@MainActor final class StickerSetsTests: XCTestCase {
    var store: ChatStore!

    override func tearDown() { store?.teardown(); store = nil }

    func make() async {
        let server = DemoChatServer(empty: false, group: true)
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: server),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
    }

    func waitUntil(_ condition: @escaping () -> Bool, timeout: TimeInterval = 3, _ what: String) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func testTheLibraryAddsFavouritesAndOrdersSets() async throws {
        await make()
        let library = store.stickerLibrary
        await waitUntil({ library.library.sets.count == 3 }, "library on connect")
        XCTAssertEqual(library.library.sets.map(\.set), ["study_mood", "bird_moves", "my_doodles"])
        XCTAssertEqual(library.library.favorites.count, 1)

        // Someone's set from a sticker in the group: not added; adding puts it first.
        let cats = try await library.set(named: "cats_daily")
        XCTAssertFalse(cats.added)
        XCTAssertEqual(cats.stickers.count, 6)
        let added = try await library.add("cats_daily")
        XCTAssertTrue(added.added)
        XCTAssertEqual(library.library.sets.first?.set, "cats_daily")
        XCTAssertNotNil(library.known("cats_daily"))

        // Favourites: at most five, a sixth pushes out the oldest.
        for sticker in cats.refs { try await library.favorite(sticker, true) }
        XCTAssertEqual(library.library.favorites.count, 5)
        XCTAssertTrue(library.isFavorite(cats.refs[5]))
        XCTAssertFalse(library.isFavorite(cats.refs[0]))

        try await library.order(["my_doodles"])
        XCTAssertEqual(library.library.sets.first?.set, "my_doodles")
        try await library.archive("study_mood", true)
        await waitUntil({ library.library.archived.map(\.set) == ["study_mood"] }, "archived")
        try await library.remove("cats_daily")
        XCTAssertFalse(library.library.sets.contains { $0.set == "cats_daily" })
        XCTAssertTrue(library.suggestible.contains { $0.1.contains("✨") }, "suggestions come from the panel's sets")
    }

    func testOwnSetsAreEditedAndOthersAreNot() async throws {
        await make()
        let library = store.stickerLibrary
        await waitUntil({ self.store.connected }, "connected")
        let mine = try await library.mine()
        XCTAssertEqual(mine.map(\.set), ["my_doodles"])
        let first = mine[0].stickers[0]
        let renamed = try await library.edit("my_doodles", title: "Каракули")
        XCTAssertEqual(renamed.title, "Каракули")
        let moved = try await library.editSticker(first.id, emoji: ["🌟", "⭐"], position: 2)
        XCTAssertEqual(moved.stickers[2].id, first.id)
        XCTAssertEqual(moved.stickers[2].emoji, ["🌟", "⭐"])
        let fewer = try await library.deleteSticker(first.id)
        XCTAssertEqual(fewer.stickers.count, 3)
        do { _ = try await library.edit("study_mood", title: "Чужое"); XCTFail("someone else's set") }
        catch { XCTAssertEqual((error as? ChatError)?.code, 403) }
        try await library.delete("my_doodles")
        XCTAssertFalse(library.library.sets.contains { $0.set == "my_doodles" })
        do { _ = try await library.set(named: "my_doodles"); XCTFail("deleted") } catch { XCTAssertEqual((error as? ChatError)?.code, 404) }
    }

    func testAMadeStickerIsSentWithItsPicture() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.contains { $0.id == "206" } }, "list")
        store.open(id: "206")
        await waitUntil({ !self.store.loading && self.store.messages.contains { $0.sticker?.set == "cats_daily" } }, "the cat in the group")
        let set = try await store.stickerLibrary.set(named: "study_mood")
        let sticker = set.refs[1]
        XCTAssertTrue(StickerCatalog.isMade(sticker))
        store.sendSticker(sticker)
        await waitUntil({ self.store.messages.contains { $0.sender_id == "101" && $0.sticker?.name == sticker.name } }, "sent")
        let sent = store.messages.last { $0.sticker?.name == sticker.name }
        XCTAssertEqual(sent?.sticker?.file, sticker.file)
        XCTAssertEqual(sent?.text, "📚")
        // A sticker of a set that is not there is refused by the server.
        store.sendSticker(StickerRef(set: "gone_set", name: "1", emoji: "🙂", file: String(repeating: "a", count: 32)))
        await waitUntil({ self.store.pending.contains { $0.sticker?.set == "gone_set" && $0.status == .failed } || !self.store.outboxError.isEmpty }, "refused")
        XCTAssertFalse(store.messages.contains { $0.sticker?.set == "gone_set" })
    }

    struct Uploader: StickerUploading {
        func put(_ png: Data, ticket: StickerUploadTicket) async throws -> String {
            XCTAssertTrue(ticket.path.hasPrefix("/stickers/upload/"))
            return UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        }
    }

    func testAMadeStickerStartsASetAndJoinsOne() async throws {
        await make()
        let library = store.stickerLibrary
        await waitUntil({ library.library.sets.count == 3 }, "library")
        let file = try await library.upload(Data([0x89, 0x50]), with: Uploader())
        XCTAssertEqual(file.count, 32)
        let created = try await library.create(title: "Новые", shortName: "fresh_set", file: file, emoji: ["🐦"])
        XCTAssertEqual(created.set, "fresh_set")
        XCTAssertTrue(created.mine)
        XCTAssertEqual(created.stickers.count, 1)
        await waitUntil({ library.library.sets.first?.set == "fresh_set" }, "the new set is first in the panel")
        let second = try await library.upload(Data([0x89, 0x50]), with: Uploader())
        let grown = try await library.addSticker(to: "fresh_set", file: second, emoji: ["🙂", "👍"])
        XCTAssertEqual(grown.stickers.last?.file, second)
        XCTAssertEqual(library.known("fresh_set")?.stickers.count, 2, "an open sheet sees the new sticker")
        do { _ = try await library.create(title: "x", shortName: "pairx_more", file: second, emoji: ["🙂"]); XCTFail("the apps' names") }
        catch { XCTAssertEqual((error as? ChatError)?.code, 409) }
        do { _ = try await library.addSticker(to: "study_mood", file: second, emoji: ["🙂"]); XCTFail("someone else's set") }
        catch { XCTAssertEqual((error as? ChatError)?.code, 403) }
        let generated = try await library.create(title: "Без ссылки", shortName: nil, file: second, emoji: ["🙂"])
        XCTAssertTrue(generated.set.hasPrefix("set_"))
    }

    struct VideoUploader: StickerUploading {
        func put(_ body: Data, ticket: StickerUploadTicket) async throws -> String {
            XCTAssertTrue(ticket.isVideo)
            XCTAssertEqual(ticket.max_bytes, 4 * 1024 * 1024)
            XCTAssertEqual(ticket.seconds, 3)
            let file = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            await MainActor.run { _ = DemoStickerSets.madeVideos.insert(file) }
            return file
        }
    }

    /// Video stickers: a video link, a set that says which stickers move, and a sent sticker
    /// that keeps `video`.
    func testAVideoStickerGoesUpJoinsASetAndIsSentAsOne() async throws {
        await make()
        let library = store.stickerLibrary
        await waitUntil({ library.library.sets.count == 3 }, "library")
        let moving = try XCTUnwrap(library.library.sets.first { $0.set == "bird_moves" })
        XCTAssertTrue(moving.stickers.allSatisfy(\.video))
        XCTAssertTrue(moving.refs.allSatisfy(\.video))
        let file = try await library.upload(Data([0, 0, 0, 24]), video: true, with: VideoUploader())
        let created = try await library.create(title: "Живые", shortName: "alive_set", file: file, emoji: ["🎬"])
        XCTAssertEqual(created.stickers.first?.video, true)
        let plain = try await library.upload(Data([0x89, 0x50]), with: Uploader())
        let grown = try await library.addSticker(to: "alive_set", file: plain, emoji: ["🙂"])
        XCTAssertEqual(grown.stickers.map(\.video), [true, false])

        await waitUntil({ self.store.connected && self.store.conversations.contains { $0.id == "206" } }, "list")
        store.open(id: "206")
        await waitUntil({ !self.store.loading }, "the group")
        let sticker = moving.refs[0]
        store.sendSticker(sticker)
        await waitUntil({ self.store.messages.contains { $0.sender_id == "101" && $0.sticker?.name == sticker.name } }, "sent")
        XCTAssertEqual(store.messages.last { $0.sticker?.name == sticker.name }?.sticker?.video, true)
    }

    /// An import by a link through the demonstration: preview, the import on its clock, the
    /// set in the panel marked with where it came from.
    func testASetIsImportedByALinkAndJoinsThePanel() async throws {
        await make()
        let library = store.stickerLibrary
        await waitUntil({ library.library.sets.count == 3 }, "library on connect")
        let none = try await library.importStatus()
        XCTAssertNil(none, "nothing imported yet")
        do { _ = try await library.importPreview("https://example.com/x"); XCTFail("a wrong link is refused") } catch {}

        let preview = try await library.importPreview("https://t.me/addstickers/Birds_by_demo")
        XCTAssertEqual(preview.source, "Birds_by_demo")
        XCTAssertEqual(preview.animated, 1)
        XCTAssertEqual(preview.importable, preview.count - 1)
        let started = try await library.importStart("t.me/addstickers/Birds_by_demo")
        XCTAssertTrue(started.running)
        do { _ = try await library.importStart("Birds_by_demo"); XCTFail("one import at a time") } catch {}

        var state = started
        let deadline = Date().addingTimeInterval(8)
        while state.running && Date() < deadline {
            try await Task.sleep(nanoseconds: 300_000_000)
            state = try await library.importStatus(started.id) ?? state
        }
        XCTAssertTrue(state.finished, "the import finished")
        XCTAssertEqual(state.skipped, 1)
        let set = try XCTUnwrap(state.set)
        XCTAssertTrue(set.imported && set.mine)
        XCTAssertEqual(set.source?.link?.absoluteString, "https://t.me/addstickers/Birds_by_demo")
        XCTAssertEqual(set.stickers.filter(\.video).count, 2)
        await waitUntil({ library.library.sets.first?.set == set.set }, "the imported set first in the panel")
        let latest = try await library.importStatus()
        XCTAssertEqual(latest?.id, started.id)
    }

    func testAnImportAndItsOriginAreRead() throws {
        let running = try JSONDecoder().decode(StickerImport.self, from: Data(#"{"import_id":"7","source":"Birds","title":"Птицы","status":"running","total":10,"done":4}"#.utf8))
        XCTAssertEqual(running.id, "7")
        XCTAssertEqual(running.fraction, 0.4, accuracy: 0.001)
        XCTAssertEqual(running.skipped, 0, "the binary protocol leaves zeros out")
        let set = try JSONDecoder().decode(MadeStickerSet.self, from: Data(#"{"set":"set_1","title":"Птицы","stickers":[],"source":{"kind":"telegram","name":"Birds","url":"https://t.me/addstickers/Birds"}}"#.utf8))
        XCTAssertTrue(set.imported)
        XCTAssertNotNil(set.source?.link)
        let plain = try JSONDecoder().decode(MadeStickerSet.self, from: Data(#"{"set":"my_birds","title":"Мои"}"#.utf8))
        XCTAssertFalse(plain.imported)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("source"), "a made set is written as before")
        let elsewhere = StickerSetOrigin(kind: "telegram", name: "x", url: "https://evil.example/addstickers/x")
        XCTAssertNil(elsewhere.link, "only Telegram's own hosts open")
    }

    func testAStickerReadsVideoOnlyWhenItIsOne() throws {
        let old = try JSONDecoder().decode(StickerRef.self, from: Data(#"{"set":"my_birds","name":"42","emoji":"🐦","file":"0123456789abcdef0123456789abcdef"}"#.utf8))
        XCTAssertFalse(old.video, "an older server says nothing")
        let moving = try JSONDecoder().decode(StickerRef.self, from: Data(#"{"set":"my_birds","name":"43","emoji":"🎬","file":"0123456789abcdef0123456789abcdef","video":true}"#.utf8))
        XCTAssertTrue(moving.video)
        let written = String(decoding: try JSONEncoder().encode(old), as: UTF8.self)
        XCTAssertFalse(written.contains("video"), "a request reads as before")
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(moving), as: UTF8.self).contains(#""video":true"#))
    }

    func testTheBuiltInSetKeepsItsPlace() {
        let defaults = UserDefaults(suiteName: "stickers-place-\(UUID().uuidString)")!
        XCTAssertEqual(StickerCarriedPlace.merge(carried: ["pairx"], made: ["a", "b"], defaults), ["pairx", "a", "b"], "first by default")
        StickerCarriedPlace.set(2, defaults)
        XCTAssertEqual(StickerCarriedPlace.merge(carried: ["pairx"], made: ["a", "b"], defaults), ["a", "b", "pairx"])
        XCTAssertEqual(StickerCarriedPlace.merge(carried: ["pairx"], made: ["a"], defaults), ["a", "pairx"], "a removed set leaves it at the end")
    }

    func testEmojiAndNames() {
        XCTAssertEqual(StickerEmoji.parse("😂"), ["😂"])
        XCTAssertEqual(StickerEmoji.parse(" 👩‍💻 🇷🇺 😂😂"), ["👩‍💻", "🇷🇺", "😂"], "joined emoji and flags count once; repeats too")
        XCTAssertNil(StickerEmoji.parse(""))
        XCTAssertNil(StickerEmoji.parse("ab"))
        XCTAssertNil(StickerEmoji.parse("1"))
        XCTAssertNil(StickerEmoji.parse("😂👍🔥🎉"))
        XCTAssertTrue(StickerCatalog.isName("my_birds"))
        XCTAssertTrue(StickerCatalog.isMade(StickerRef(set: "my_birds", name: "42", emoji: "🐦", file: "0123456789abcdef0123456789abcdef")))
        XCTAssertFalse(StickerCatalog.isMade(StickerRef(set: "pairx", name: "laugh", emoji: "😂", file: "0123456789abcdef0123456789abcdef")))
        XCTAssertFalse(StickerCatalog.isMade(StickerRef(set: "my_birds", name: "42", emoji: "🐦", file: "../x")))
        XCTAssertFalse(StickerCatalog.isMade(StickerRef(set: "my_birds", name: "42", emoji: "🐦")))
    }
}
