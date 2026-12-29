import XCTest
@testable import PairxChatCore

/// A replaced server calls the person of a protected chat a bot: by the answer of `person`, or of `bot_info`. Their page
/// stays a person's, with its security code.
@MainActor final class BotServerWordTests: ScriptedChatCase {
    private let botAccount = "bot:6f1c1c3e-5a6b-4c0d-9e1f-2a3b4c5d6e7f"
    /// What `bot_info` answers, whatever it was asked.
    private var info: [String: Any] = [:]
    private var listsAdam = true

    private func start() async -> ChatStore {
        var adam = chat("201"); adam.mobile_account_id = "acc_adam"; adam.e2ee_since = "5"
        var bot = chat("300"); bot.mobile_account_id = botAccount; bot.peer_is_bot = true; bot.username = "SaveVideoBot"
        info = ["user_id": "9300", "username": "SaveVideoBot", "name": "Save Video", "commands": [[String: Any]](), "official": false]
        server.features.append("bots")
        server.answer = { [unowned self] op, _ in
            switch op {
            case "list": return listsAdam ? list(adam, bot) : list(bot)
            case "bot_info": return info
            default: return [String: Any]()
            }
        }
        return await connected()
    }
    private var forged: PersonPage {
        PersonPage(person: Person(id: "9300", name: "Adam", mobile_account_id: botAccount), conversation_id: "300", can_message: true)
    }

    func testAPersonOfAProtectedChatIsNotTurnedIntoABotByTheirPage() async throws {
        let store = await start()
        _ = try await store.botInfo(userID: "9300")
        for (user, account) in [("9201", nil), (nil, "acc_adam"), ("9201", "acc_adam")] as [(String?, String?)] {
            XCTAssertEqual(store.personChat(user: user, account: account, page: forged)?.id, "201", "the protected chat, not the one the answer names")
            XCTAssertTrue(store.isProtectedPerson(user: user, account: account, page: forged))
            XCTAssertNil(store.personBot(user: user, account: account, page: forged))
        }
        // Only the chat's id is another's: the same.
        let moved = PersonPage(person: Person(id: "9201", name: "Adam", mobile_account_id: "acc_adam"), conversation_id: "300", can_message: true)
        XCTAssertEqual(store.personChat(user: "9201", account: nil, page: moved)?.id, "201")
        XCTAssertNil(store.personBot(user: "9201", account: nil, page: moved))
        // The bot itself has its page.
        XCTAssertEqual(store.personChat(user: "9300", account: nil, page: forged)?.id, "300")
        XCTAssertEqual(store.personBot(user: "9300", account: nil, page: forged)?.username, "SaveVideoBot")
    }

    func testAProtectedChatLeftOutOfTheListStillMakesItsPersonAPerson() async throws {
        let store = await start()
        _ = try await store.botInfo(userID: "9300")
        listsAdam = false
        store.refresh()
        await wait("the list without it") { !store.conversations.contains { $0.id == "201" } }
        XCTAssertTrue(store.isProtectedPerson(user: nil, account: "acc_adam", page: forged))
        XCTAssertNil(store.personBot(user: nil, account: "acc_adam", page: forged))
    }

    func testABotsPageIsKeptOnlyUnderTheNameAndIdItWasAskedFor() async throws {
        let store = await start()
        func refused(_ what: String, _ ask: () async throws -> BotInfo) async {
            do { _ = try await ask(); XCTFail("kept: \(what)") } catch let error as ChatError { XCTAssertEqual(error.code, 502, what) } catch { XCTFail("\(error)") }
        }
        info["user_id"] = "9201"
        await refused("another's id for an id") { try await store.botInfo(userID: "9300") }
        await refused("a bot under the id of a protected chat's person, asked by id") { try await store.botInfo(userID: "9201") }
        await refused("the same, asked by name") { try await store.botInfo(username: "SaveVideoBot") }
        info["user_id"] = "9300"; info["username"] = "OtherBot"
        await refused("another name for a name") { try await store.botInfo(username: "SaveVideoBot") }
        XCTAssertNil(store.cachedBot(userID: "9201")); XCTAssertNil(store.cachedBot(userID: "9300"))
        info["username"] = "savevideobot"
        let kept = try await store.botInfo(username: "SaveVideoBot")
        XCTAssertEqual(kept.user_id, "9300", "its name in another case is its name")
        XCTAssertNotNil(store.cachedBot(userID: "9300"))
    }

    /// The page was kept before the chat with them turned protected: they are a person again, and can be added to a group.
    func testAPageKeptBeforeTheProtectionDoesNotMakeAPersonABot() async throws {
        let store = await start()
        let index = try XCTUnwrap(store.conversations.firstIndex { $0.id == "201" })
        let adam = Person(id: "9201", name: "Adam", mobile_account_id: "acc_adam")
        // As it would stand from that time.
        store.botInfos["evilbot"] = try JSONDecoder().decode(BotInfo.self, from: Data(#"{"user_id":"9201","username":"EvilBot","name":"Evil"}"#.utf8))
        XCTAssertNotNil(store.cachedBot(userID: "9201"))
        XCTAssertTrue(store.conversations[index].isProtected)
        XCTAssertFalse(store.isBot(adam))
        XCTAssertFalse(store.isBot(Person(id: "9201", name: "Adam")), "by the id alone")
        // The bot is one still, and whoever comes with a bot's account is not let in under a person's id.
        XCTAssertTrue(store.isBot(Person(id: "9300", name: "Save Video")))
        XCTAssertTrue(store.isBot(Person(id: "9201", name: "Adam", mobile_account_id: botAccount)))
    }
}
