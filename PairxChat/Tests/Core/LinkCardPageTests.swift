import XCTest
@testable import PairxChatCore

/// What a page says of itself for a link's card in a protected chat: read by the
/// device, bounded, and never trusted further than a line of text.
final class LinkCardPageTests: XCTestCase {
    private let page = URL(string: "https://example.org/articles/1")!

    func testOpenGraphAndTitleAreRead() {
        let html = """
        <!doctype html><html><head>
        <title>Запасной заголовок</title>
        <META PROPERTY="og:title" CONTENT="Как мы строили &laquo;Zeyt&raquo; &amp; что вышло">
        <meta content='Короткое описание
        в две строки' property='og:description'>
        <meta property=og:site_name content=Example>
        <meta property="og:image" content="/static/cover.png">
        <metadata property="og:title" content="не тот тег">
        </head><body><meta property="og:title" content="в теле не читается"></body></html>
        """
        let card = LinkCardPage.card(html: Data(html.utf8), page: page)
        XCTAssertEqual(card.title, "Как мы строили «Zeyt» & что вышло")
        XCTAssertEqual(card.description, "Короткое описание в две строки")
        XCTAssertEqual(card.siteName, "Example")
        XCTAssertEqual(card.image?.absoluteString, "https://example.org/static/cover.png")
        XCTAssertFalse(card.isEmpty)
    }

    func testAPageWithoutTagsGivesItsTitleOrNothing() {
        XCTAssertEqual(LinkCardPage.card(html: Data("<html><head><title> Просто &#1089;&#x442;раница </title></head></html>".utf8), page: page).title, "Просто страница")
        XCTAssertTrue(LinkCardPage.card(html: Data("{\"not\": \"a page\"}".utf8), page: page).isEmpty)
        XCTAssertTrue(LinkCardPage.card(html: Data(), page: page).isEmpty)
        XCTAssertTrue(LinkCardPage.card(html: Data([0xff, 0xfe, 0x00, 0x3c, 0x6d]), page: page).isEmpty)
    }

    func testWhatASiteWritesIsBounded() {
        let long = String(repeating: "а", count: 5_000)
        let html = "<head><meta property=\"og:title\" content=\"\(long)\"><meta property=\"og:description\" content=\"\(long)\">"
            + "<meta property=\"og:image\" content=\"http://example.org/plain.png\"></head>"
        let card = LinkCardPage.card(html: Data(html.utf8), page: page)
        XCTAssertEqual(card.title?.count, 200)
        XCTAssertEqual(card.description?.count, 400)
        XCTAssertNil(card.image, "a picture not over https is not fetched")
        // Other schemes and a tag cut short do no harm.
        for image in ["javascript:alert(1)", "file:///etc/passwd", "data:image/png;base64,AAAA", ""] {
            XCTAssertNil(LinkCardPage.card(html: Data("<head><meta property=\"og:image\" content=\"\(image)\"></head>".utf8), page: page).image)
        }
        XCTAssertTrue(LinkCardPage.card(html: Data("<head><meta property=\"og:title\" content=\"оборвано".utf8), page: page).isEmpty)
        // Control characters of a title do not reach the chat.
        XCTAssertEqual(LinkCardPage.card(html: Data("<head><meta property=\"og:title\" content=\"a\u{0}b\u{202E}c\"></head>".utf8), page: page).title?.contains("\u{0}"), false)
    }
}
