import XCTest
@testable import PairxChatCore

/// Link previews in the client core (`link_preview`).
@MainActor final class LinkPreviewTests: XCTestCase {
    var store: ChatStore!

    func make() async {
        let dependencies = ChatStore.Dependencies(session: DemoSessionProvider(scenario: .data), transports: DemoTransportFactory(server: DemoChatServer(empty: false, group: true)),
                                                  outbox: Outbox(storage: MemoryOutboxStorage()), history: HistoryCache(account: "preview", storage: MemoryHistoryStorage()),
                                                  media: nil, demoMedia: DemoMediaStore())
        store = ChatStore(account: "preview", demo: .data, dependencies: dependencies, requestTimeout: 2)
        store.setActive(true)
        await store.start()
    }
    override func tearDown() { store?.teardown(); store = nil }
    func waitUntil(_ condition: @escaping () -> Bool, _ what: String) async {
        let deadline = Date().addingTimeInterval(3)
        while !condition() && Date() < deadline { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), "timed out waiting: \(what)")
    }

    func testTheComposerTakesTheFirstWebLink() {
        XCTAssertEqual(LinkPreview.firstLink(in: "смотри pairx.org/a и https://b.ru"), "https://pairx.org/a", "a bare link is https on every system")
        XCTAssertEqual(LinkPreview.firstLink(in: "старый http://pairx.org/a"), "http://pairx.org/a", "a written scheme is kept")
        XCTAssertEqual(LinkPreview.firstLink(in: "https://b.ru/путь?x=1 потом"), "https://b.ru/%D0%BF%D1%83%D1%82%D1%8C?x=1")
        XCTAssertNil(LinkPreview.firstLink(in: "почта a@b.ru и телефон +7 999 000-00-00"), "mail and phones are no web pages")
        XCTAssertNil(LinkPreview.firstLink(in: ""))
    }

    func testAMessageReadsItsCard() throws {
        let json = #"{"id":"1","conversation_id":"2","sender_id":"3","text":"https://pairx.org","created_at":0,"link_preview":{"id":"0123456789abcdef0123456789abcdef","url":"https://pairx.org/","site_name":"Pairx","title":"Pairx","description":null,"photo":{"width":640,"height":320}}}"#
        let message = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
        XCTAssertEqual(message.link_preview?.photo, LinkPreview.Photo(width: 640, height: 320))
        XCTAssertTrue(message.link_preview?.showable == true)
        XCTAssertFalse(LinkPreview(id: "x", url: "https://a.ru").showable, "a card with nothing in it is not shown")
        let base = URL(string: "https://api.zeyt.org")!
        XCTAssertEqual(MediaURL.linkPhoto(base: base, id: "0123456789ABCDEF0123456789abcdef")?.absoluteString, "https://api.zeyt.org/chat/photos/link/0123456789abcdef0123456789abcdef")
        XCTAssertNil(MediaURL.linkPhoto(base: base, id: "../../secret"))
    }

    func testTheCardFollowsTheTextAndCanBeClosed() async throws {
        await make()
        await waitUntil({ self.store.connected && !self.store.conversations.isEmpty }, "connected")
        XCTAssertTrue(store.linkPreviewsSupported)
        store.open(id: "204")
        await waitUntil({ self.store.selected?.id == "204" && !self.store.loading }, "opened")
        store.draft("смотри https://zeyt.org/x")
        await waitUntil({ self.store.shownLink?.title == "Zeyt — chats, calls and communities" }, "the card comes")
        // Closed: it does not come back for the same link, and the message goes without one.
        store.closeLink()
        XCTAssertNil(store.shownLink)
        store.draft("смотри https://zeyt.org/x ")
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertNil(store.shownLink)
        store.send("смотри https://zeyt.org/x")
        await waitUntil({ self.store.messages.contains { $0.text == "смотри https://zeyt.org/x" } }, "sent")
        XCTAssertNil(store.messages.last { $0.text == "смотри https://zeyt.org/x" }?.link_preview)
        // Another link gets its card, and the message carries it.
        store.draft("а вот https://example.org")
        await waitUntil({ self.store.shownLink?.site_name == "example.org" }, "the new card comes")
        store.send("а вот https://example.org")
        await waitUntil({ self.store.messages.contains { $0.text == "а вот https://example.org" } }, "sent with a card")
        XCTAssertEqual(store.messages.last { $0.text == "а вот https://example.org" }?.link_preview?.site_name, "example.org")
        XCTAssertNil(store.shownLink, "the composer's card goes with the message")
    }
}
