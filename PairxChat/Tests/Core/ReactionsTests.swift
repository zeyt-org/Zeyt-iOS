import XCTest
@testable import PairxChatCore

/// The reactions a bubble shows before the server answers (ChatStore.react): the same rules as messaging Reactions.kt.
final class ReactionsTests: XCTestCase {
    func testAddsMineToANewOrAnExistingEmoji() {
        XCTAssertEqual(ChatStore.reactions([], emoji: "❤️", active: true), [Reaction(emoji: "❤️", count: 1, me: true)])
        XCTAssertEqual(ChatStore.reactions([Reaction(emoji: "❤️", count: 2, me: false)], emoji: "❤️", active: true),
                       [Reaction(emoji: "❤️", count: 3, me: true)])
    }

    func testRemovesMineAndDropsAnEmptyOne() {
        XCTAssertEqual(ChatStore.reactions([Reaction(emoji: "👍", count: 2, me: true)], emoji: "👍", active: false),
                       [Reaction(emoji: "👍", count: 1, me: false)])
        XCTAssertEqual(ChatStore.reactions([Reaction(emoji: "👍", count: 1, me: true), Reaction(emoji: "🔥", count: 1, me: false)], emoji: "👍", active: false),
                       [Reaction(emoji: "🔥", count: 1, me: false)])
    }

    func testAFourthOfMineWaitsForTheServer() {
        let three = [Reaction(emoji: "❤️", count: 1, me: true), Reaction(emoji: "👍", count: 1, me: true), Reaction(emoji: "🔥", count: 1, me: true)]
        // The server replaces the oldest of the three, which the client cannot tell: nothing changes until it answers.
        XCTAssertEqual(ChatStore.reactions(three, emoji: "😂", active: true), three)
    }

    func testRemovingOneThatIsNotMineChangesNothing() {
        let others = [Reaction(emoji: "❤️", count: 4, me: false)]
        XCTAssertEqual(ChatStore.reactions(others, emoji: "❤️", active: false), others)
    }
}
