import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import PairxChatCore

/// «Экспортировать как → Word» with a photo (c507da175, bb7a7bbec): a JPEG goes in as itself, named .jpeg in
/// word/media; unreadable bytes are an error, a picture not here is said missing.
final class DocWordExportTests: XCTestCase {
    private func jpeg() throws -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 40))
        let image = try XCTUnwrap(context.makeImage())
        let out = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return out as Data
    }

    private func model(mime: String) throws -> DocText {
        let model = try DocText.create(peer: 0x51)
        try model.replace(from: 0, to: 0, text: "Отчёт\nФото ниже.\n")
        _ = try model.insertImage(at: model.lengthUtf16() - 1,
                                  image: DocImageRef(blob: "local:photo", mime: mime, width: 64, height: 40, alt: "Фото"))
        return model
    }

    func testAPhotoGoesAsJpeg() throws {
        let photo = try jpeg()
        let exported = try model(mime: "image/jpeg").docxExport(images: ["local:photo": photo], comments: [])
        // The zip's names are stored as they are: word/media/<name>.jpeg, and the photo's own bytes inside.
        XCTAssertNotNil(exported.bytes.range(of: Data("word/media/".utf8)))
        XCTAssertNotNil(exported.bytes.range(of: Data(".jpeg".utf8)))
        XCTAssertNil(exported.bytes.range(of: Data("word/media/image1.png".utf8)))
    }

    func testUnreadableBytesAreAnError() throws {
        let broken = Data("not a picture at all".utf8)
        XCTAssertThrowsError(try model(mime: "image/jpeg").docxExport(images: ["local:photo": broken], comments: [])) { error in
            guard case DocModelError.DocxPictureUnreadable = error else { return XCTFail("\(error)") }
        }
    }

    /// No bytes for it (not downloaded): not an error — the export says the pictures are missing (the sheet, as before).
    func testAPictureNotHereIsSaidMissing() throws {
        let exported = try model(mime: "image/jpeg").docxExport(images: [:], comments: [])
        XCTAssertTrue(exported.simplified.contains(.missingPictures))
    }
}
