import XCTest
@testable import PairxChatCore

/// Folder types and exclusions.
final class FolderRulesTests: XCTestCase {
    private func dm(_ id: String, friend: Bool?, muted: Bool = false, unread: Int = 0, archived: Bool = false) -> Conversation {
        var c = Conversation(id: id, peer_id: "p" + id, name: id, unread: unread, is_muted: muted, is_archived: archived)
        c.is_friend = friend
        return c
    }
    private func group(_ id: String, archived: Bool = false) -> Conversation {
        var c = Conversation(id: id, peer_id: "", name: id, is_archived: archived)
        c.kind = "group"
        return c
    }

    func testTypesTakeChatsIn() {
        let member = FolderMembership(conversationIDs: [], excludeMuted: false, excludeRead: false, rules: FolderRules(include_kinds: ["friends", "groups"]))
        XCTAssertTrue(member.contains(dm("1", friend: true)))
        XCTAssertFalse(member.contains(dm("2", friend: false)), "not a friend: «Не друзья», not taken")
        XCTAssertFalse(member.contains(dm("3", friend: nil)), "friendship unknown: no type yet")
        XCTAssertTrue(member.contains(group("4")))
        var notes = dm("5", friend: nil); notes.is_saved = true
        XCTAssertFalse(member.contains(notes), "the notes are of no type")
    }

    func testByHandAndLeftOutByHand() {
        let rules = FolderRules(include_kinds: ["groups"], exclude_archived: true, exclude_ids: ["4"])
        let member = FolderMembership(conversationIDs: ["2", "7"], excludeMuted: false, excludeRead: false, rules: rules)
        XCTAssertTrue(member.contains(dm("2", friend: false)), "added by hand")
        XCTAssertFalse(member.contains(group("4")), "left out by hand wins over the type")
        XCTAssertFalse(member.contains(group("5", archived: true)), "an archived chat of the type is left out")
        XCTAssertTrue(member.contains(dm("7", friend: false, archived: true)), "an archived chat added by hand stays")
    }

    func testMutedAndReadLeaveEvenChatsAddedByHand() {
        let member = FolderMembership(conversationIDs: ["1", "2"], excludeMuted: true, excludeRead: true, rules: nil)
        XCTAssertFalse(member.contains(dm("1", friend: true, muted: true, unread: 3)))
        XCTAssertFalse(member.contains(dm("2", friend: true)))
        XCTAssertTrue(member.contains(dm("2", friend: true, unread: 1)))
    }

    func testCounterFollowsTheTypes() {
        let folder = ChatFolder(id: "9", name: "Группы", conversation_ids: [], exclude_muted: false, exclude_read: false, rules: FolderRules(include_kinds: ["groups"]))
        var unread = group("1"); unread.unread = 2
        XCTAssertEqual(UnreadCounter.unreadChats([unread, group("2"), dm("3", friend: true, unread: 5)], folder: folder), 1)
    }

    func testDraftCarriesRules() throws {
        let text = #"{"name":"Личные","conversation_ids":[],"exclude_muted":false,"exclude_read":false,"rules":{"include_kinds":["friends","others"],"exclude_archived":true,"exclude_ids":["12"]}}"#
        let draft = try XCTUnwrap(FolderDraft.parse(text))
        XCTAssertEqual(draft.rules, FolderRules(include_kinds: ["friends", "others"], exclude_archived: true, exclude_ids: ["12"]))
        let rules = try XCTUnwrap(draft.params["rules"] as? [String: Any])
        XCTAssertEqual(rules["include_kinds"] as? [String], ["friends", "others"])
        XCTAssertNil(FolderDraft.parse(#"{"name":"x","conversation_ids":[],"rules":{"include_kinds":["channels"]}}"#), "an unknown type is refused")
        XCTAssertNil(FolderDraft.parse(#"{"name":"x","conversation_ids":["1"]}"#)?.rules, "an editor before types sends none: the folder keeps its own")
    }

    func testRulesFromAServerBeforeThem() throws {
        let rules = try JSONDecoder().decode(FolderRules.self, from: Data("{}".utf8))
        XCTAssertEqual(rules, FolderRules(), "a server before folder types sends none of the fields")
    }
}
