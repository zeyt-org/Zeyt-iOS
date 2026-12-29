import CoreGraphics
import ImageIO
import XCTest
@testable import PairxChatCore

/// What spares the main thread: a photo's one copy (AvatarFiles.settled), the keys of built texts and pictures
/// (TextCacheKey), a photo decoded at its circle's size (AvatarThumbnail).
final class MainThreadCachesTests: XCTestCase {
    private func storage(_ text: String?) -> UnsafePointer<UInt8>? { text?.utf8.withContiguousStorageIfAvailable { $0.baseAddress } ?? nil }

    func testAnEqualAnswerKeepsTheShownCopy() {
        let shown = "data:image/jpeg;base64," + String(repeating: "QUJD", count: 100)
        let answer = String(decoding: Array(shown.utf8), as: UTF8.self)
        XCTAssertNotEqual(storage(answer), storage(shown), "two copies to begin with")
        XCTAssertEqual(storage(AvatarFiles.settled(answer, shown: shown)), storage(shown))
        XCTAssertEqual(AvatarFiles.settled("data:new", shown: shown), "data:new")
        XCTAssertNil(AvatarFiles.settled(nil, shown: shown), "they took their photo down")
        XCTAssertEqual(AvatarFiles.settled(answer, shown: nil), answer)
    }

    func testKeysAreEqualOnlyWithEveryPart() {
        let key = TextCacheKey("привет", [["bold"] as [String], 17.0, true])
        XCTAssertEqual(key, TextCacheKey("привет", [["bold"] as [String], 17.0, true]))
        XCTAssertEqual(key.hash, TextCacheKey("привет", [["bold"] as [String], 17.0, true]).hash)
        XCTAssertNotEqual(key, TextCacheKey("привет!", [["bold"] as [String], 17.0, true]))
        XCTAssertNotEqual(key, TextCacheKey("привет", [["italic"] as [String], 17.0, true]))
        XCTAssertNotEqual(key, TextCacheKey("привет", [["bold"] as [String], 19.0, true]))
        XCTAssertNotEqual(key, TextCacheKey("привет", [["bold"] as [String], 17.0, false]))

        // Found by isEqual and hash, as in NSCache, which may let an entry go at any moment.
        let cache = NSMapTable<TextCacheKey, NSNumber>.strongToStrongObjects()
        cache.setObject(1, forKey: key)
        XCTAssertEqual(cache.object(forKey: TextCacheKey("привет", [["bold"] as [String], 17.0, true])), 1)
        XCTAssertNil(cache.object(forKey: TextCacheKey("привет", [["bold"] as [String], 17.0, false])))
    }

    func testLongTextsDifferByAnyPlace() {
        let long = String(repeating: "a", count: 5000)
        XCTAssertEqual(TextCacheKey(long, [1]).hash, TextCacheKey(String(repeating: "a", count: 5000), [1]).hash)
        XCTAssertNotEqual(TextCacheKey(long + "b", [1]), TextCacheKey(long + "c", [1]), "the end is not in the hash, but it is compared")
    }

    func testThumbnailFillsTheCircleAndNeverGrows() {
        XCTAssertEqual(AvatarThumbnail.step(96), 132); XCTAssertEqual(AvatarThumbnail.step(180), 192)
        XCTAssertEqual(AvatarThumbnail.step(192), 192); XCTAssertEqual(AvatarThumbnail.step(500), 500)
        XCTAssertEqual(AvatarThumbnail.longSide(width: 512, height: 512, side: 192), 192)
        XCTAssertEqual(AvatarThumbnail.longSide(width: 300, height: 600, side: 192), 384, "the short side fills the circle")
        XCTAssertEqual(AvatarThumbnail.longSide(width: 600, height: 300, side: 192), 384)
        XCTAssertEqual(AvatarThumbnail.longSide(width: 100, height: 160, side: 192), 160)
    }

    func testDecodesADataURLAtTheAskedSize() throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 512, height: 512, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let file = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(file, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        let bytes = try XCTUnwrap(AvatarThumbnail.bytes(of: "data:image/jpeg;base64," + (file as Data).base64EncodedString()))
        let image = try XCTUnwrap(AvatarThumbnail.image(bytes, side: 192))
        XCTAssertEqual(image.width, 192); XCTAssertEqual(image.height, 192)
        XCTAssertEqual(AvatarThumbnail.image(bytes, side: 700)?.width, 512)
        XCTAssertNil(AvatarThumbnail.image(Data([1, 2, 3]), side: 192)); XCTAssertNil(AvatarThumbnail.bytes(of: "data:image/jpeg;base64,!"))
    }
}
