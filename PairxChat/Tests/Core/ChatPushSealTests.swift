import CryptoKit
import XCTest
@testable import PairxChatCore

/// Sealed chat pushes on iOS: opened with this phone's key only, and worded as Android's app words them.
final class ChatPushSealTests: XCTestCase {
    private let key = Data(repeating: 3, count: 32)

    func testASealedPushOpensWithItsKeyOnly() throws {
        let data = ["type": "chat", "account": "acc-1", "conversation_id": "42", "text": "Привет"]
        let push = try XCTUnwrap(ChatPushSeal.seal(data, key: key))
        XCTAssertFalse(push["sealed"]!.contains("Привет"))
        XCTAssertEqual(ChatPushSeal.open(push, key: key), data)
        XCTAssertNil(ChatPushSeal.open(push, key: Data(repeating: 4, count: 32)), "another key opens nothing")
        var changed = push; changed["v"] = "2"
        XCTAssertNil(ChatPushSeal.open(changed, key: key), "another version is dropped")
        var broken = push
        var bytes = Data(base64Encoded: push["sealed"]!)!; bytes[bytes.count - 1] ^= 1
        broken["sealed"] = bytes.base64EncodedString()
        XCTAssertNil(ChatPushSeal.open(broken, key: key), "a changed push is dropped")
    }

    /// The server's layout: nonce (12) ‖ ciphertext ‖ tag (16), associated data «pairx-push-v1» (push_seal.rs).
    func testItOpensTheServersLayout() throws {
        let nonce = try AES.GCM.Nonce(data: Data((0..<12).map { UInt8($0) }))
        let box = try AES.GCM.seal(Data(#"{"type":"chat","badge":3}"#.utf8), using: SymmetricKey(data: key), nonce: nonce, authenticating: Data("pairx-push-v1".utf8))
        let bytes = Data(nonce) + box.ciphertext + box.tag
        XCTAssertEqual(ChatPushSeal.open(["type": "sealed", "v": "1", "sealed": bytes.base64EncodedString()], key: key), ["type": "chat", "badge": "3"])
    }

    func testAFriendRequestOpensTheFriendsScreen() throws {
        let data = ["type": "friend_request", "account": "acc-1", "title": "Анна", "body": "хочет добавить вас в друзья", "from": "acc-9"]
        let notice = try XCTUnwrap(ChatPushNotice.friendRequest(data, account: "acc-1"))
        XCTAssertEqual(notice.title, "Анна"); XCTAssertEqual(notice.body, "хочет добавить вас в друзья"); XCTAssertEqual(notice.thread, "friends")
        XCTAssertEqual(notice.userInfo, ["type": "friend_request", "from": "acc-9"])
        XCTAssertTrue(AppPushTarget.friendRequest(notice.userInfo))
        XCTAssertNil(ChatPushNotice.friendRequest(data, account: "acc-2"), "another account's push shows nothing")
        XCTAssertNil(ChatPushNotice.friendRequest(data, account: nil), "signed out")
        XCTAssertNil(ChatPushNotice.from(data, account: "acc-1", showsText: true), "not a chat's message")
        var bare = data; bare["title"] = nil; bare["body"] = nil
        XCTAssertEqual(ChatPushNotice.friendRequest(bare, account: "acc-1")?.title, "Friend request")
    }

    func testAMessageIsWordedAsAndroidWordsIt() throws {
        let dialog = ["type": "chat", "account": "acc-1", "conversation_id": "42", "message_id": "7", "sender_name": "Анна", "sender_account": "acc-9", "text": "Привет"]
        let notice = try XCTUnwrap(ChatPushNotice.from(dialog, account: "acc-1", showsText: true))
        XCTAssertEqual(notice.title, "Анна"); XCTAssertEqual(notice.subtitle, ""); XCTAssertEqual(notice.body, "Привет")
        XCTAssertEqual(notice.thread, "chat-42"); XCTAssertEqual(notice.category, ChatPushNotice.replyCategory)
        XCTAssertEqual(notice.userInfo, ["type": "chat", "conversation_id": "42", "message_id": "7"])
        XCTAssertEqual(ChatPushNotice.from(dialog, account: "acc-1", showsText: false)?.body, "New message", "«Показывать текст» off")
        XCTAssertNil(ChatPushNotice.from(dialog, account: "acc-2", showsText: true), "another account's push shows nothing")
        XCTAssertNil(ChatPushNotice.from(dialog, account: nil, showsText: true), "signed out")

        var group = dialog; group["title"] = "ГР-01"; group["space_id"] = "401"
        let inGroup = try XCTUnwrap(ChatPushNotice.from(group, account: "acc-1", showsText: true))
        XCTAssertEqual(inGroup.title, "ГР-01"); XCTAssertEqual(inGroup.subtitle, "Анна"); XCTAssertEqual(inGroup.userInfo["space_id"], "401")

        let turn = ["type": "app_turn", "account": "acc-1", "conversation_id": "42", "message_id": "8", "title": "Анна", "body": "Ваш ход в «Крокодил»"]
        XCTAssertEqual(ChatPushNotice.from(turn, account: "acc-1", showsText: true)?.body, "Ваш ход в «Крокодил»")
        XCTAssertNil(ChatPushNotice.from(turn, account: "acc-1", showsText: true)?.category, "no reply to a turn")

        let invite = ["type": "call_invite", "account": "acc-1", "conversation_id": "42", "call_id": "c7", "title": "Друзья", "body": "Анна зовёт вас в видеочат"]
        let invitation = try XCTUnwrap(ChatPushNotice.from(invite, account: "acc-1", showsText: false), "shown with the text off too: it says no message")
        XCTAssertEqual(invitation.body, "Анна зовёт вас в видеочат")
        XCTAssertEqual(invitation.userInfo["call_id"], "c7")
        XCTAssertEqual(AppPushTarget.videoChat(invitation.userInfo), "c7", "a tap opens the video chat")
        XCTAssertEqual(AppPushTarget.conversation(invitation.userInfo), "42", "and its group")
        XCTAssertNil(AppPushTarget.videoChat(["type": "chat", "conversation_id": "42"]))
        var bare = invite; bare["call_id"] = nil
        XCTAssertNil(ChatPushNotice.from(bare, account: "acc-1", showsText: true))

        // A thread's message: a group of notifications and a target of its own; the channel's leave without it.
        var reply = group; reply["thread_id"] = "700"
        let thread = try XCTUnwrap(ChatPushNotice.from(reply, account: "acc-1", showsText: true))
        XCTAssertEqual(thread.thread, "chat-42-700"); XCTAssertEqual(AppPushTarget.thread(thread.userInfo), "700")
        XCTAssertFalse(AppPushTarget.isRead(thread.userInfo, ["42"])); XCTAssertTrue(AppPushTarget.isRead(inGroup.userInfo, ["42"]))
        XCTAssertTrue(AppPushTarget.isRead(thread.userInfo, ["42/700"])); XCTAssertTrue(AppPushTarget.isRead(thread.userInfo, ["42/*"]))
        // A request to join waits: the community's page, with nothing to answer.
        let request = try XCTUnwrap(ChatPushNotice.from(["type": "chat", "account": "acc-1", "conversation_id": "401", "space_id": "401", "title": "Клуб", "text": "1", "service": "1"],
                                                        account: "acc-1", showsText: true))
        XCTAssertEqual(AppPushTarget.community(request.userInfo), "401"); XCTAssertNil(request.category)
        XCTAssertNil(AppPushTarget.community(thread.userInfo))

        let read = ["type": "chat_read", "account": "acc-1", "conversation_id": "42", "read_id": "7"]
        XCTAssertNil(ChatPushNotice.from(read, account: "acc-1", showsText: true), "a read never shows")
        XCTAssertEqual(ChatPushNotice.read(read, account: "acc-1")?.chat, "42")
        XCTAssertNil(ChatPushNotice.read(read, account: "acc-1")?.thread)
        let threadRead = ["type": "thread_read", "account": "acc-1", "conversation_id": "42", "thread_id": "5"]
        XCTAssertEqual(ChatPushNotice.read(threadRead, account: "acc-1")?.thread, "5")
        XCTAssertEqual(ChatPushNotice.story(["type": "story", "account": "acc-1", "user_id": "5", "title": "Анна", "body": "Новая история"], account: "acc-1")?.userInfo["user_id"], "5")
    }
}
