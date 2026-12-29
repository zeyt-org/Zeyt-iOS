import XCTest
@testable import PairxChatCore

/// Screens opened again show what they had (ScreenMemory), people's photos outlive the launch (AvatarFiles).
@MainActor final class ScreenMemoryTests: ScriptedChatCase {
    func testKeepsTheLatestUsedAndForgetsByPrefix() {
        let memory = ScreenMemory(limit: 2)
        memory.keep(1, "a:1"); memory.keep(2, "a:2")
        XCTAssertEqual(memory.recall("a:1"), 1)
        memory.keep(3, "b:1")
        XCTAssertNil(memory.recall("a:2", as: Int.self), "the least recently used goes")
        XCTAssertEqual(memory.recall("a:1"), 1)
        XCTAssertNil(memory.recall("a:1", as: String.self), "another type is not what was kept")
        memory.forget(prefix: "a:")
        XCTAssertNil(memory.recall("a:1", as: Int.self)); XCTAssertEqual(memory.recall("b:1"), 3)
    }

    func testAsksOnceAtATimeAndKeepsNothingAfterTheSessionEnds() async throws {
        let memory = ScreenMemory()
        var asked = 0
        let work: @MainActor () async throws -> Int = { asked += 1; try await Task.sleep(nanoseconds: 30_000_000); return asked }
        async let first = memory.ask("k", work)
        async let second = memory.ask("k", work)
        let both = try await [first, second]
        XCTAssertEqual(both, [1, 1]); XCTAssertEqual(asked, 1); XCTAssertEqual(memory.recall("k"), 1)
        let again = try await memory.ask("k", work)
        XCTAssertEqual(again, 2, "an answer kept is no reason not to ask")

        let late = Task { try await memory.ask("late", work) }
        while asked < 3 { await Task.yield() }
        memory.close()
        _ = try await late.value
        XCTAssertNil(memory.recall("late", as: Int.self)); XCTAssertNil(memory.recall("k", as: Int.self))
    }

    func testAFailedAnswerLeavesTheOneBefore() async throws {
        let memory = ScreenMemory()
        memory.keep(5, "k")
        do { _ = try await memory.ask("k") { () async throws -> Int in throw ChatError.transport("no network") }; XCTFail("it failed") } catch {}
        XCTAssertEqual(memory.recall("k"), 5)
        let value = try await memory.ask("k") { 6 }
        XCTAssertEqual(value, 6)
    }

    // MARK: Readers and reactions

    func testReadersAreKnownAfterTheFirstAnswerAndAskedAgain() async throws {
        var count = 1
        server.answer = { [unowned self] op, _ in
            switch op {
            case "list": return self.list(self.chat("10", group: true))
            case "readers":
                return ["readers": (1...count).map { ["id": "\($0)", "name": "n\($0)", "mobile_account_id": "pulse:\($0)", "read_at": 1.0] as [String: Any] }, "count": count]
            default: return [String: Any]()
            }
        }
        let store = await connected()
        XCTAssertNil(store.knownReaders("7"))
        async let menu = store.readers("7")
        async let sheet = store.readers("7")
        let both = try await [menu.count, sheet.count]
        XCTAssertEqual(both, [1, 1]); XCTAssertEqual(server.count("readers"), 1, "the menu and the sheet share a request on its way")
        count = 2
        XCTAssertEqual(store.knownReaders("7")?.count, 1)
        _ = try await store.readers("7")
        XCTAssertEqual(store.knownReaders("7")?.count, 2); XCTAssertEqual(server.count("readers"), 2)
        store.teardown()
        XCTAssertNil(store.knownReaders("7"))
    }

    func testReactorsKnownFromTheMessageOrTheLastAnswer() async throws {
        server.answer = { [unowned self] op, _ in
            switch op {
            case "list": return self.list(self.chat("10", group: true))
            case "reactors": return ["users": (1...4).map { ["id": "\($0)", "name": "n\($0)", "emoji": "👍"] }, "count": 4]
            default: return [String: Any]()
            }
        }
        let store = await connected()
        let me = store.selfID
        var heart = Reaction(emoji: "❤️", count: 2, me: false); heart.recent = [ReactionPerson(id: "8", name: "a"), ReactionPerson(id: "9", name: "b")]
        var thumb = Reaction(emoji: "👍", count: 4, me: false); thumb.recent = [ReactionPerson(id: "3", name: "c")]
        XCTAssertEqual(store.knownReactors("7", emoji: "❤️", reactions: [heart, thumb])?.users.map(\.id), ["8", "9"])
        XCTAssertEqual(store.knownReactors("7", emoji: "❤️", reactions: [heart, thumb])?.partial, false)
        let some = store.knownReactors("7", emoji: "👍", reactions: [heart, thumb])
        XCTAssertEqual(some?.users.map(\.id), ["3"]); XCTAssertEqual(some?.partial, true, "one of the four is all the message names")
        XCTAssertNil(store.knownReactors("7", emoji: "👍", reactions: [Reaction(emoji: "👍", count: 4, me: false)]))
        _ = try await store.reactors("7", emoji: "👍")
        let last = store.knownReactors("7", emoji: "👍", reactions: [heart, thumb])
        XCTAssertEqual(last?.users.count, 4); XCTAssertEqual(last?.partial, false)
        // Mine, taken back a moment ago, is not shown among the names left.
        var left = Reaction(emoji: "🔥", count: 1, me: false); left.recent = [ReactionPerson(id: me, name: "me"), ReactionPerson(id: "5", name: "d")]
        XCTAssertEqual(store.knownReactors("7", emoji: "🔥", reactions: [left])?.users.map(\.id), ["5"])
    }

    func testSharedMediaIsKnownUntilSomethingIsDeleted() async throws {
        server.features.append("conversation_media")
        server.answer = { [unowned self] op, _ in
            switch op {
            case "list": return self.list(self.chat("10"))
            case "media": return self.page(1...3, "10")
            default: return [String: Any]()
            }
        }
        let store = await connected()
        guard store.mediaSupported else { return XCTFail("the scripted server should offer media") }
        _ = try await store.conversationMedia("10", category: .media)
        XCTAssertEqual(store.knownMedia("10", category: .media).count, 3)
        server.push(["type": "changed", "event": "deleted", "conversation_id": "10", "message_id": "2", "seq": "1"])
        await wait("the kept list goes") { store.knownMedia("10", category: .media).isEmpty }
    }

    // MARK: Contacts

    func testContactsOpenedAgainShowTheListAndTheAppsPhotos() async {
        let memory = ScreenMemory()
        let data = Data(#"{"code":"0a1b2c3d4e5f","contacts":[{"id":"pulse:1","name":"Anna"}],"notes":[]}"#.utf8)
        var asked: [String] = []
        let first = FriendsStore(preview: false, scenario: "") { call in asked.append(call.path); return data }
        first.memory = memory
        first.setActive(true)
        await wait("the list") { first.document != nil }
        let second = FriendsStore(preview: false, scenario: "") { call in asked.append(call.path); throw ChatError.transport("no network") }
        second.memory = memory
        second.photos = { $0 == "pulse:1" ? "data:image/png;base64,AA==" : nil }
        XCTAssertEqual(second.document?.friends.map(\.id), ["pulse:1"], "before any answer")
        XCTAssertEqual(second.avatar(for: "pulse:1"), "data:image/png;base64,AA==")
        XCTAssertNil(second.avatar(for: "pulse:2"))
        second.setActive(true)
        await wait("the refusal") { second.error != nil }
        XCTAssertEqual(second.document?.friends.count, 1, "a failed refresh erases nothing")
        XCTAssertFalse(asked.contains { $0.contains("avatar") }, "the photos are the app's, not asked for by the screen")
    }

    // MARK: Photos on the device

    func testPhotosOutliveTheLaunchAndGoWithTheAccount() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("avatars-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let photo = "data:image/jpeg;base64,/9j/", files = AvatarFiles(account: "me", directory: folder)
        files.save(photo, of: "pulse:1"); files.save("not a photo", of: "pulse:2"); files.flush()
        XCTAssertEqual(AvatarFiles(account: "me", directory: folder).photo(of: "pulse:1"), photo)
        XCTAssertNil(files.photo(of: "pulse:2"))
        XCTAssertNil(AvatarFiles(account: "other", directory: folder).photo(of: "pulse:1"), "another account's are its own")
        let names = try FileManager.default.subpathsOfDirectory(atPath: folder.path)
        XCTAssertFalse(names.contains { $0.contains("pulse") || $0.contains("me/") }, "the names do not say whose they are")

        files.save(nil, of: "pulse:1"); files.flush()
        XCTAssertNil(files.photo(of: "pulse:1"), "they took their photo down")

        files.save(photo, of: "pulse:1"); files.flush()
        AvatarFiles.erase(account: "me", directory: folder)
        files.save(photo, of: "pulse:1"); files.flush()
        XCTAssertNil(files.photo(of: "pulse:1"), "a late write does not bring it back after signing out")
    }
}
