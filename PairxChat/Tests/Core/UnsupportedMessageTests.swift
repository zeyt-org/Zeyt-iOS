import XCTest
@testable import PairxChatCore

/// A message of a kind this version does not show: a notice
/// with a link to update, whether the server said so or sent it bare.
final class UnsupportedMessageTests: XCTestCase {
    private func message(_ fields: String) throws -> Message {
        let json = #"{"id":"7","conversation_id":"3","sender_id":"1","created_at":1760000000,"# + fields + "}"
        return try JSONDecoder().decode(Message.self, from: Data(json.utf8))
    }

    func testTheServersMarkMakesANotice() throws {
        let m = try message(#""text":"Это сообщение не поддерживается вашей версией Zeyt.","unsupported":{"kind":"location"}"#)
        XCTAssertEqual(m.unsupported, UnsupportedInfo(kind: "location"))
        XCTAssertTrue(m.isUnsupported)
        XCTAssertFalse(m.editable, "a notice is not edited")
    }

    func testAMessageWithNothingToDrawIsANotice() throws {
        XCTAssertTrue(try message(#""text":"""#).isUnsupported)
        XCTAssertTrue(try message(#""text":"  ","location":{"lat":55.7}"#).isUnsupported, "a field this version does not know")
    }

    func testOrdinaryMessagesAreNot() throws {
        XCTAssertFalse(try message(#""text":"привет""#).isUnsupported)
        XCTAssertFalse(try message(#""text":"","photo_id":"p1""#).isUnsupported)
        XCTAssertFalse(try message(#""text":"","sticker":{"set":"pairx","name":"laugh","emoji":"😂"}"#).isUnsupported)
        XCTAssertFalse(try message(#""text":"","service":{"type":"create"}"#).isUnsupported)
        XCTAssertFalse(try message(#""text":"","forward_sender_name":"Анна","forward_text":"привет""#).isUnsupported)
    }

    func testTheNoticeLinksToTheDownloadPage() {
        let notice = Message.unsupportedNotice
        let units = Array(notice.text.utf16)
        XCTAssertEqual(notice.entities.map(\.type), ["italic", "text_link"])
        let link = notice.entities[1]
        XCTAssertEqual(String(utf16CodeUnits: Array(units[link.offset..<link.offset + link.length]), count: link.length), Strings.Chat.unsupportedUpdate)
        XCTAssertEqual(link.url, "https://zeyt.org/download")
        XCTAssertTrue(notice.text.hasPrefix(Strings.Chat.unsupportedMessage))
    }
}
