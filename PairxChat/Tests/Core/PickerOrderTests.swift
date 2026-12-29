import XCTest
@testable import PairxChatCore

final class PickerOrderTests: XCTestCase {
    func testKeepsTheOrderThePickerOpenedWith() {
        // A new message moved "c" to the top of the live list, "d" is new and "b" is gone.
        let live = ["c", "d", "a", "e"]
        XCTAssertEqual(PickerOrder.arrange(live, frozen: ["a", "b", "c", "e"], key: { $0 }), ["a", "c", "e", "d"])
    }

    func testNewOnesKeepTheirOwnOrderAfterTheFrozenOnes() {
        XCTAssertEqual(PickerOrder.arrange(["y", "a", "x"], frozen: ["a"], key: { $0 }), ["a", "y", "x"])
    }

    func testNothingFrozenKeepsTheLiveOrder() {
        XCTAssertEqual(PickerOrder.arrange(["b", "a"], frozen: [], key: { $0 }), ["b", "a"])
    }
}
