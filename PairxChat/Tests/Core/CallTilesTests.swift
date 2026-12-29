import XCTest
@testable import PairxChatCore

final class CallTilesTests: XCTestCase {
    private let phone = CGSize(width: 386, height: 700)

    func testTilesFillTheScreenWithoutOverlap() {
        for size in [phone, CGSize(width: 1000, height: 700)] {
            for count in 1...CallTiles.most {
                for focus in [nil] + (0..<count).map(Optional.some) {
                    let frames = CallTiles.frames(count, in: size, spacing: 8, focus: focus)
                    XCTAssertEqual(frames.count, count)
                    XCTAssertEqual(frames.map(\.maxX).max() ?? 0, size.width, accuracy: 0.01)
                    XCTAssertEqual(frames.map(\.maxY).max() ?? 0, size.height, accuracy: 0.01)
                    for (i, a) in frames.enumerated() {
                        for b in frames.dropFirst(i + 1) {
                            let common = a.insetBy(dx: 0.01, dy: 0.01).intersection(b.insetBy(dx: 0.01, dy: 0.01))
                            XCTAssertTrue(common.isNull || common.isEmpty, "\(count) tiles, focus \(String(describing: focus))")
                        }
                    }
                }
            }
        }
    }

    func testTheSpeakerIsLargestAndKeepsTheirPlace() {
        for count in 2...CallTiles.most {
            for focus in 0..<count {
                let calm = CallTiles.frames(count, in: phone, spacing: 8), talk = CallTiles.frames(count, in: phone, spacing: 8, focus: focus)
                XCTAssertGreaterThan(talk[focus].width * talk[focus].height, calm[focus].width * calm[focus].height)
                // The order is the same: who stood to the left or above still does.
                for i in 1..<count { XCTAssertTrue(talk[i].minY > talk[i - 1].minY || talk[i].minX > talk[i - 1].minX) }
            }
        }
    }

    func testNoRoomAndAStrangeFocusAreHarmless() {
        XCTAssertEqual(CallTiles.frames(3, in: .zero, spacing: 8), [.zero, .zero, .zero])
        XCTAssertEqual(CallTiles.frames(0, in: phone, spacing: 8), [])
        XCTAssertEqual(CallTiles.frames(4, in: phone, spacing: 8, focus: 9), CallTiles.frames(4, in: phone, spacing: 8))
    }
}
