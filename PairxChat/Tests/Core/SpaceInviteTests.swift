import XCTest
@testable import PairxChatCore

/// An invitation to a community in a personal chat: the message carries the
/// community and the invited person's answer, and stays as it was sent.
final class SpaceInviteTests: XCTestCase {
    func testAMessageCarriesItsInvitationAndAnswer() throws {
        let json = #"{"id":"7","conversation_id":"3","sender_id":"1","text":"Вступайте в сообщество «Клуб» в Zeyt: https://zeyt.me/join/AbCdEfGhIjKlMnOpQrStUv","created_at":1760000000,"invite":{"space_id":"5","code":"AbCdEfGhIjKlMnOpQrStUv","title":"Клуб","photo":"42","recipient_id":"9","answer":"declined"}}"#
        let message = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        XCTAssertEqual(message.invite, SpaceInviteInfo(space_id: "5", code: "AbCdEfGhIjKlMnOpQrStUv", title: "Клуб", photo: "42", recipient_id: "9", answer: "declined"))
        XCTAssertFalse(message.editable, "an invitation is not edited into another")
    }

    /// Protected chats the server leaves to this device: whom, and the card to seal (space_invites.rs).
    func testTheProtectedChatsComeWithTheCardToSeal() throws {
        let json = #"{"sent":[],"members":[],"refused":[],"pending":[],"sealed":[{"user_id":"9","conversation_id":"3"}],"card":{"space_id":"5","code":"AbCdEfGhIjKlMnOpQrStUv","title":"Клуб","photo":null,"text":"Вступайте"}}"#
        let result = try JSONDecoder().decode(SpaceInviteResult.self, from: Data(json.utf8))
        XCTAssertEqual(result.sealed, [.init(user_id: "9", conversation_id: "3")])
        XCTAssertEqual(result.card?.code, "AbCdEfGhIjKlMnOpQrStUv")
        XCTAssertNil(result.card?.photo)
        // A server before them says nothing of either.
        let older = try JSONDecoder().decode(SpaceInviteResult.self, from: Data(#"{"sent":[],"members":[],"refused":["9"],"pending":[]}"#.utf8))
        XCTAssertEqual([older.sealed.count, older.refused.count], [0, 1])
        XCTAssertNil(older.card)
    }

    func testAnUnansweredInvitationHasNoAnswer() throws {
        let json = #"{"id":"8","conversation_id":"3","sender_id":"1","text":"x","created_at":1760000000,"invite":{"space_id":"5","code":"AbCdEfGhIjKlMnOpQrStUv","title":"Клуб","recipient_id":"9"}}"#
        let message = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        XCTAssertNil(message.invite?.answer)
        XCTAssertNil(message.invite?.photo)
    }
}

/// The whole way through the demonstration's server, as through the gateway: an invitation sent once, the card answered
/// once (the same answer again is no error, the other one is refused), the person in the community after joining.
@MainActor final class DemoSpaceInviteTests: XCTestCase {
    var store: ChatStore!
    override func tearDown() { store?.teardown(); store = nil }

    private func start() async {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false, group: true, calls: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
        let deadline = Date().addingTimeInterval(3)
        while !(store.connected && store.conversations.count >= 6) && Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    func testAnInvitationIsSentOnceAndAnsweredOnce() async throws {
        await start()
        // Mine: «Ночной рейд» to Lucas (106), who is not in it; again, it waits.
        let first = try await store.inviteToSpace("401", people: ["106"])
        XCTAssertEqual(first.sent.map(\.user_id), ["106"])
        let again = try await store.inviteToSpace("401", people: ["106"])
        XCTAssertEqual([again.sent.count, again.pending.count], [0, 1], "\(again)")

        // Ethan's to me (message 806 in our chat): joining opens the community, again is the same, declining now is refused.
        store.open(id: "203")
        let deadline = Date().addingTimeInterval(3)
        while !store.messages.contains(where: { $0.id == "806" }) && Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertNil(store.messages.first { $0.id == "806" }?.invite?.answer)
        let opened = try await store.answerInvite("806", join: true)
        XCTAssertEqual(opened, "403")
        XCTAssertEqual(store.messages.first { $0.id == "806" }?.invite?.answer, "joined", "the card shows the answer at once")
        let repeated = try await store.answerInvite("806", join: true)
        XCTAssertEqual(repeated, "403", "a second tap is no error")
        do { _ = try await store.answerInvite("806", join: false); XCTFail("declining after joining") } catch {}
    }
}
