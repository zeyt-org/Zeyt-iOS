import XCTest
@testable import PairxChatCore

/// A new name or photo of the person of a personal chat.
final class ProfileChangeTests: XCTestCase {
    func testTheChangeNamesThePersonOfThatChat() {
        var anna = Conversation(id: "11", peer_id: "2", name: "Аня"); anna.mobile_account_id = "acc-anna"
        var group = Conversation(id: "12", peer_id: "", name: "Группа"); group.kind = "group"; group.mobile_account_id = "acc-group"
        let noAccount = Conversation(id: "13", peer_id: "3", name: "Борис")
        let list = [anna, group, noAccount]
        XCTAssertEqual(ChatStore.profileAccount(ChatChange(event: "profile", conversation_id: "11"), in: list), "acc-anna")
        XCTAssertNil(ChatStore.profileAccount(ChatChange(event: "profile", conversation_id: "12"), in: list), "a group is nobody's profile")
        XCTAssertNil(ChatStore.profileAccount(ChatChange(event: "profile", conversation_id: "13"), in: list), "no account, nothing to read again")
        XCTAssertNil(ChatStore.profileAccount(ChatChange(event: "profile", conversation_id: "99"), in: list), "a chat not in the list")
        XCTAssertNil(ChatStore.profileAccount(ChatChange(event: "poll", conversation_id: "11"), in: list), "another change")
    }
}
