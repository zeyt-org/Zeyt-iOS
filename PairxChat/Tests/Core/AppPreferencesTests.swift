import XCTest
@testable import PairxChatCore

/// The profile's preferences, the friends document and chat push targets.
final class AppPreferencesTests: XCTestCase {
    func testPreferencesKeepHapticsBoundTheGroupAndIgnoreTheStudyKeys() {
        let result = AppPreferences.read(["visibleTabs": ["maps"], "reminders": ["enabled": true], "haptics": false, "group": String(repeating: "a", count: 100)])
        XCTAssertFalse(result.haptics)
        XCTAssertEqual(result.group.count, 40)
        XCTAssertEqual(AppPreferences.read(result.json), result)
        XCTAssertEqual(AppPreferences.read(nil), AppPreferences())
    }
    func testFriendsRefuseMalformedRows() throws {
        let friends = try AppFriendsData.decode(JSONSerialization.data(withJSONObject: ["allow_marking": true, "friends": [["id": 7, "name": "А", "authorized": true, "favorite": 1]], "incoming": [], "outgoing": []]))
        XCTAssertEqual(friends, AppFriendsData(allowMarking: true, friends: [AppFriend(id: "7", name: "А", authorized: true)]))
        let full = try AppFriendsData.decode(JSONSerialization.data(withJSONObject: [
            "code": "ab12", "username": "", "username_change_at": 5, "allow_marking": false,
            "contacts": [["id": "1", "name": "Б", "public_name": "Б", "username": "b_user"]],
            // Personal names come sealed (ChatStore+PersonalNames.swift); a plain one, whatever its shape, is left out.
            "notes": [["id": "9", "sealed": ["block": "AQ==", "entry_id": "Ag==", "group_id": "Aw=="], "updated_at": 5],
                      ["id": "8", "legacy": ["custom_name": "Не контакт", "note": "Тест"]],
                      ["id": "7", "custom_name": "Так сервер больше не пишет"]]
        ]))
        XCTAssertNil(full.username)
        XCTAssertEqual(full.sealedNotes, [SealedNoteRow(id: "9", sealed: .init(block: "AQ==", entryID: "Ag==", groupID: "Aw=="), updatedAt: 5)])
        let document = try JSONSerialization.jsonObject(with: full.document) as? [String: Any]
        XCTAssertEqual(document?["code"] as? String, "ab12")
        XCTAssertNil(document?["allow_marking"])
        XCTAssertEqual((document?["contacts"] as? [[String: Any]])?.first?["publicName"] as? String, "Б")
        XCTAssertNil((document?["contacts"] as? [[String: Any]])?.first?["customName"], "the server sends no personal name")
        XCTAssertEqual((document?["notes"] as? [[String: Any]])?.isEmpty, true, "only names the chat opened are notes")
        XCTAssertEqual((document?["incoming"] as? [[String: Any]])?.isEmpty, true)
        XCTAssertThrowsError(try AppFriendsData.decode(JSONSerialization.data(withJSONObject: ["contacts": [1]])))
    }
    func testOnlyChatPushesWithANumericConversationOpenAChat() {
        XCTAssertEqual(AppPushTarget.conversation(["type": "chat", "conversation_id": "123"]), "123")
        XCTAssertNil(AppPushTarget.conversation(["type": "chat", "conversation_id": 123]))
        XCTAssertNil(AppPushTarget.conversation(["type": "other", "conversation_id": "123"]))
        XCTAssertNil(AppPushTarget.conversation(["type": "chat", "conversation_id": "12a"]))
        XCTAssertNil(AppPushTarget.conversation(["type": "chat", "conversation_id": String(repeating: "1", count: 20)]))
    }
}
