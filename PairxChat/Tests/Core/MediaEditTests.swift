import CoreGraphics
import ImageIO
import XCTest
@testable import PairxChatCore

private func key(_ n: Int) -> String { "00000000-0000-4000-8000-" + String(format: "%012d", n) }
private let jpeg = Data(base64Encoded: demoPhotoBase64)!

private func assertRect(_ a: CGRect, _ b: CGRect, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.minX, b.minX, accuracy: 0.0001, message, file: file, line: line)
    XCTAssertEqual(a.minY, b.minY, accuracy: 0.0001, message, file: file, line: line)
    XCTAssertEqual(a.width, b.width, accuracy: 0.0001, message, file: file, line: line)
    XCTAssertEqual(a.height, b.height, accuracy: 0.0001, message, file: file, line: line)
}

/// A picture of coloured pixels, row by row from the top: 0 red, 1 green, 2 blue, 3 white.
private func picture(_ rows: [[Int]]) -> CGImage {
    let height = rows.count, width = rows[0].count
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    let colours: [[UInt8]] = [[255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 255], [0, 0, 0]]
    for (y, row) in rows.enumerated() { for (x, value) in row.enumerated() { for c in 0..<3 { bytes[(y * width + x) * 4 + c] = colours[value][c] } } }
    let provider = CGDataProvider(data: Data(bytes) as CFData)!
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}

/// The picture's pixels back as colour numbers, row by row from the top.
private func pixels(_ image: CGImage) -> [[Int]] {
    var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
    let context = CGContext(data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return (0..<image.height).map { y in (0..<image.width).map { x in
        let p = Array(bytes[(y * image.width + x) * 4..<(y * image.width + x) * 4 + 3]).map { $0 > 127 }
        switch (p[0], p[1], p[2]) { case (true, false, false): return 0; case (false, true, false): return 1; case (false, false, true): return 2; default: return 3 }
    } }
}

final class MediaEditTests: XCTestCase {
    func testTurningFourTimesOrFlippingTwiceIsTheOriginal() {
        var edit = MediaEdit(crop: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.3))
        let start = edit
        for _ in 0..<4 { edit = edit.rotatedLeft() }
        XCTAssertEqual(edit.quarterTurns, 0); assertRect(edit.crop, start.crop)
        edit = edit.mirroredHorizontally().mirroredHorizontally()
        XCTAssertFalse(edit.mirrored); assertRect(edit.crop, start.crop)
        // Flipped, a turn to the left still turns what is shown to the left: four of them come back too.
        edit = start.mirroredHorizontally()
        for _ in 0..<4 { edit = edit.rotatedLeft() }
        XCTAssertTrue(edit.mirrored); XCTAssertEqual(edit.quarterTurns, 0)
        XCTAssertTrue(MediaEdit().isIdentity)
        XCTAssertFalse(MediaEdit().rotatedLeft().isIdentity)
        XCTAssertTrue(start.rotatedLeft().resetPicture().isIdentity)
    }

    func testTheCropTurnsAndFlipsWithThePicture() {
        // The top-left quarter of a picture turned to the left is its bottom-left quarter.
        let edit = MediaEdit(crop: CGRect(x: 0, y: 0, width: 0.5, height: 0.5)).rotatedLeft()
        assertRect(edit.crop, CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5))
        // A strip along the left becomes one along the bottom.
        assertRect(MediaEdit(crop: CGRect(x: 0, y: 0, width: 0.25, height: 1)).rotatedLeft().crop, CGRect(x: 0, y: 0.75, width: 1, height: 0.25))
        assertRect(MediaEdit(crop: CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)).mirroredHorizontally().crop, CGRect(x: 0.6, y: 0.2, width: 0.3, height: 0.4))
        XCTAssertEqual(MediaEdit().rotatedLeft().turnedSize(CGSize(width: 400, height: 300)), CGSize(width: 300, height: 400))
        XCTAssertEqual(MediaEdit(crop: CGRect(x: 0, y: 0, width: 0.5, height: 1)).outputSize(CGSize(width: 400, height: 300)), CGSize(width: 200, height: 300))
    }

    func testARatioTakesTheLargestCropOfItsProportion() {
        let size = CGSize(width: 4000, height: 3000)
        let square = MediaEdit().cropped(toRatio: 1, pictureSize: size)
        assertRect(square.crop, CGRect(x: 0.125, y: 0, width: 0.75, height: 1))
        XCTAssertEqual(square.outputSize(size), CGSize(width: 3000, height: 3000))
        let wide = MediaEdit().cropped(toRatio: 16.0 / 9, pictureSize: size)
        XCTAssertEqual(wide.crop.width, 1, accuracy: 0.0001)
        XCTAssertEqual(wide.outputSize(size).width / wide.outputSize(size).height, 16.0 / 9, accuracy: 0.01)
        // Turned, the picture is tall: a square is as wide as it.
        let turned = MediaEdit().rotatedLeft().cropped(toRatio: 1, pictureSize: size)
        assertRect(turned.crop, CGRect(x: 0, y: 0.125, width: 1, height: 0.75))
        XCTAssertEqual(CropRatio.original.value(pictureSize: CGSize(width: 300, height: 400))!, 0.75, accuracy: 0.0001)
        XCTAssertNil(CropRatio.free.value(pictureSize: size))
        // Moved past the edge, the crop stays inside the picture and never shrinks to a sliver.
        assertRect(MediaEdit.clamped(CGRect(x: 0.9, y: -0.2, width: 0.5, height: 0.01)), CGRect(x: 0.5, y: 0, width: 0.5, height: MediaEdit.minimumCropSide))
    }

    func testATrimKeepsAtLeastASecondInsideTheVideo() {
        XCTAssertNil(MediaEdit.clampedTrim(0...10, duration: 10), "all of it is no trim")
        XCTAssertEqual(MediaEdit.clampedTrim(2...5, duration: 10), 2...5)
        XCTAssertEqual(MediaEdit.clampedTrim(4...4.2, duration: 10), 4...5)
        XCTAssertEqual(MediaEdit.clampedTrim(9.8...12, duration: 10), 9...10)
        XCTAssertEqual(MediaEdit.clampedTrim(-3...2, duration: 10), 0...2)
        let edit = MediaEdit(trim: 2...6)
        XCTAssertEqual(edit.duration(of: 10), 4)
        XCTAssertEqual(edit.estimatedBytes(1000, duration: 10), 400)
        XCTAssertFalse(edit.changesPicture)
        XCTAssertFalse(edit.isIdentity)
    }

    func testEditsUndoAndRedoInOrder() {
        var history = MediaEditHistory()
        XCTAssertFalse(history.canUndo)
        history.apply(history.current.rotatedLeft())
        history.apply(history.current.mirroredHorizontally())
        history.apply(history.current)
        history.undo()
        XCTAssertEqual(history.current.quarterTurns, 1); XCTAssertFalse(history.current.mirrored)
        history.undo()
        XCTAssertTrue(history.current.isIdentity); XCTAssertFalse(history.canUndo)
        history.redo(); history.redo()
        XCTAssertTrue(history.current.mirrored); XCTAssertFalse(history.canRedo)
        history.undo()
        history.apply(MediaEdit(muted: true))
        XCTAssertFalse(history.canRedo, "a new change drops what was undone")
    }

    func testThePhotoSentIsTurnedFlippedAndCutAsShown() {
        // red green
        // blue white
        let image = picture([[0, 1], [2, 3]])
        XCTAssertEqual(pixels(MediaEditRendering.render(image, edit: .identity, longEdge: 100)!), [[0, 1], [2, 3]])
        // Turned to the left, the right column comes to the top.
        XCTAssertEqual(pixels(MediaEditRendering.render(image, edit: MediaEdit().rotatedLeft(), longEdge: 100)!), [[1, 3], [0, 2]])
        XCTAssertEqual(pixels(MediaEditRendering.render(image, edit: MediaEdit().mirroredHorizontally(), longEdge: 100)!), [[1, 0], [3, 2]])
        // Turned and then flipped, as shown on screen.
        XCTAssertEqual(pixels(MediaEditRendering.render(image, edit: MediaEdit().rotatedLeft().mirroredHorizontally(), longEdge: 100)!), [[3, 1], [2, 0]])
        // Flipped and then turned is not the same.
        XCTAssertEqual(pixels(MediaEditRendering.render(image, edit: MediaEdit().mirroredHorizontally().rotatedLeft(), longEdge: 100)!), [[0, 2], [1, 3]])
        // The bottom row only, then the right half of a turned picture.
        XCTAssertEqual(pixels(MediaEditRendering.render(image, edit: MediaEdit(crop: CGRect(x: 0, y: 0.5, width: 1, height: 0.5)), longEdge: 100)!), [[2, 3]])
        let turnedRight = MediaEdit().rotatedLeft()
        var cut = turnedRight; cut.crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1)
        XCTAssertEqual(pixels(MediaEditRendering.render(image, edit: cut, longEdge: 100)!), [[3], [2]])
    }

    func testALargePhotoIsScaledToItsLongEdgeAndDecodedLargerForACrop() {
        let wide = picture(Array(repeating: Array(repeating: 2, count: 40), count: 10))
        let sent = MediaEditRendering.render(wide, edit: .identity, longEdge: 20)!
        XCTAssertEqual(sent.width, 20); XCTAssertEqual(sent.height, 5)
        XCTAssertEqual(MediaEditRendering.decodeEdge(for: .identity, longEdge: 1600), 1600)
        XCTAssertEqual(MediaEditRendering.decodeEdge(for: MediaEdit(crop: CGRect(x: 0, y: 0, width: 0.5, height: 1)), longEdge: 1600), 3200)
        XCTAssertEqual(MediaEditRendering.decodeEdge(for: MediaEdit(crop: CGRect(x: 0, y: 0, width: 0.1, height: 0.1)), longEdge: 1600), 4096)
    }

    func testAPhotosFileIsDecodedUprightAndNoLargerThanAsked() throws {
        // Lying on its side, red at the left and blue at the right; orientation 6 stands it up with red at the top.
        let lying = picture(Array(repeating: Array(repeating: 0, count: 200) + Array(repeating: 2, count: 200), count: 200))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("decode-\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, lying, [kCGImagePropertyOrientation: 6] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let small = try XCTUnwrap(MediaEditRendering.decode(file, maxEdge: 100))
        XCTAssertEqual(small.width, 50); XCTAssertEqual(small.height, 100)
        let shown = pixels(small)
        XCTAssertEqual(shown[10][25], 0); XCTAssertEqual(shown[90][25], 2)
        let whole = try XCTUnwrap(MediaEditRendering.decode(file, maxEdge: 2560))
        XCTAssertEqual(whole.width, 200, "a smaller photo is not enlarged"); XCTAssertEqual(whole.height, 400)
    }
}

final class MediaEditorModelTests: XCTestCase {
    /// The average colour of a picture, 0…1 per channel.
    private func average(_ image: CGImage) -> (r: Double, g: Double, b: Double) {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return (Double(bytes[0]) / 255, Double(bytes[1]) / 255, Double(bytes[2]) / 255)
    }
    private func grey(_ side: Int = 16, level: Int = 3) -> CGImage { picture(Array(repeating: Array(repeating: level, count: side), count: side)) }

    func testStraighteningFillsTheFrameAndTurnsWithIt() {
        XCTAssertEqual(MediaEdit.straightenScale(0, frame: CGSize(width: 4, height: 3)), 1)
        // At 45° a square frame needs √2.
        XCTAssertEqual(MediaEdit.straightenScale(.pi / 4, frame: CGSize(width: 1, height: 1)), 2.squareRoot(), accuracy: 0.0001)
        XCTAssertEqual(MediaEdit().straightened(2).straighten, MediaEdit.maxStraighten)
        let edit = MediaEdit().straightened(0.2)
        XCTAssertEqual(edit.rotatedLeft().straighten, 0.2, "a quarter turn keeps the small one")
        XCTAssertEqual(edit.mirroredHorizontally().straighten, -0.2, "a mirror turns it the other way")
        XCTAssertTrue(edit.changesGeometry)
        XCTAssertFalse(edit.rotatedLeft().mirroredHorizontally().resetGeometry().changesGeometry)
        // A straightened red square stays red to its corners: the enlargement leaves nothing empty.
        let red = grey(40, level: 0)
        let turned = MediaEditRendering.render(red, edit: MediaEdit().straightened(0.3), longEdge: 100)!
        XCTAssertEqual(turned.width, 40); XCTAssertEqual(turned.height, 40)
        XCTAssertEqual(pixels(turned)[0][0], 0); XCTAssertEqual(pixels(turned)[39][39], 0)
        XCTAssertEqual(MediaEditRendering.decodeEdge(for: MediaEdit().straightened(.pi / 4), longEdge: 1000), 1415)
    }

    func testLightAndColourChangeThePictureTheWayTheirNamesSay() {
        let mid = picture(Array(repeating: Array(repeating: 3, count: 8), count: 8))
        var values = MediaAdjustments()
        XCTAssertTrue(values.isIdentity)
        values[.warmth] = 1
        values[.vignette] = -3
        XCTAssertEqual(values.vignette, 0, "one-sided values stop at 0")
        // A grey picture (white here, darkened first so the warmth can show).
        var warm = MediaEdit(); warm.adjustments.exposure = -0.4
        let neutral = average(MediaEditRendering.render(mid, edit: warm, longEdge: 8)!)
        warm.adjustments.warmth = 1
        let warmed = average(MediaEditRendering.render(mid, edit: warm, longEdge: 8)!)
        XCTAssertGreaterThan(warmed.r - warmed.b, neutral.r - neutral.b + 0.03, "warmer is yellower")
        warm.adjustments.warmth = -1
        let cooled = average(MediaEditRendering.render(mid, edit: warm, longEdge: 8)!)
        XCTAssertLessThan(cooled.r - cooled.b, neutral.r - neutral.b - 0.03, "cooler is bluer")
        var bright = MediaEdit(); bright.adjustments.exposure = -0.5
        let darker = average(MediaEditRendering.render(mid, edit: bright, longEdge: 8)!)
        XCTAssertLessThan(darker.r, 0.9)
        // Fade lifts the blacks.
        let black = picture(Array(repeating: Array(repeating: 4, count: 8), count: 8))
        var faded = MediaEdit(); faded.adjustments.fade = 1
        let lifted0 = average(MediaEditRendering.render(black, edit: faded, longEdge: 8)!).r
        XCTAssertGreaterThan(lifted0, 0.1, "faded black \(lifted0)")
        XCTAssertEqual(MediaFilters.curve(faded.adjustments).first!, 0.22, accuracy: 0.001)
        var lifted = MediaAdjustments(); lifted.shadows = 1; lifted.curve = [0, 0.5, 0.4, 0.75, 1]
        XCTAssertEqual(lifted.effectiveCurve, [0, 0.62, 0.62, 0.75, 1], "the curve never falls")
        var blurred = MediaEdit(); blurred.adjustments.blur.mode = .radial
        XCTAssertNotNil(MediaEditRendering.render(mid, edit: blurred, longEdge: 8))
        blurred.adjustments.blur.mode = .linear
        blurred.adjustments.grain = 1; blurred.adjustments.sharpen = 1; blurred.adjustments.vignette = 1; blurred.adjustments.enhance = 1
        blurred.adjustments.shadowsTint = MediaColor(r: 0, g: 0, b: 1, a: 0.5)
        blurred.adjustments.highlightsTint = MediaColor(r: 1, g: 0.5, b: 0, a: 0.5)
        let all = MediaEditRendering.render(mid, edit: blurred, longEdge: 8)!
        XCTAssertEqual(all.width, 8)
    }

    func testTheDrawingStaysOnThePictureWhenTurnedFlippedOrReset() {
        var edit = MediaEdit()
        edit.overlay.strokes = [MediaStroke(tool: .pen, color: .white, width: 0.02, points: [CGPoint(x: 0.1, y: 0.2), CGPoint(x: 0.3, y: 0.2)])]
        edit.overlay.entities = [MediaEntity(kind: .text("Привет", .filled), center: CGPoint(x: 0.25, y: 0.75), rotation: 0.1)]
        XCTAssertFalse(edit.overlay.isEmpty)
        XCTAssertTrue(edit.changesPicture)
        let turned = edit.rotatedLeft()
        XCTAssertEqual(turned.overlay.strokes[0].points[0], CGPoint(x: 0.2, y: 0.9))
        XCTAssertEqual(turned.overlay.entities[0].center, CGPoint(x: 0.75, y: 0.75))
        XCTAssertEqual(turned.overlay.entities[0].rotation, 0.1 - .pi / 2, accuracy: 0.0001)
        let flipped = edit.mirroredHorizontally()
        XCTAssertEqual(flipped.overlay.entities[0].center.x, 0.75, accuracy: 0.0001)
        XCTAssertEqual(flipped.overlay.entities[0].rotation, -0.1, accuracy: 0.0001)
        let back = edit.rotatedLeft().mirroredHorizontally().rotatedLeft().resetGeometry()
        XCTAssertEqual(back.overlay.strokes[0].points[0].x, 0.1, accuracy: 0.0001)
        XCTAssertEqual(back.overlay.strokes[0].points[0].y, 0.2, accuracy: 0.0001)
        XCTAssertEqual(back.overlay.entities[0].rotation, 0.1, accuracy: 0.0001)
        XCTAssertTrue(MediaOverlay(strokes: [MediaStroke(tool: .eraser, color: .white, width: 0.1)]).isEmpty, "an eraser alone draws nothing")
        let entity = edit.overlay.entities[0]
        XCTAssertTrue(edit.overlay.replacing(entity.id, with: nil).entities.isEmpty)
        var moved = entity; moved.center = .zero
        XCTAssertEqual(edit.overlay.replacing(entity.id, with: moved).entities.first?.center, .zero)
    }

    func testStrokesAreThinnedAndAnArrowPointsTheWayDrawn() {
        let points = (0...100).map { CGPoint(x: Double($0) / 100, y: 0.5) }
        let thinned = MediaStroke.thinned(points, spacing: 0.05)
        XCTAssertEqual(thinned.first, points.first); XCTAssertEqual(thinned.last, points.last)
        XCTAssertLessThan(thinned.count, 25)
        let arrow = MediaStroke(tool: .arrow, color: .white, width: 0.01, points: [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.9, y: 0.5)])
        let head = arrow.arrowHead(frame: CGSize(width: 1000, height: 1000))!
        XCTAssertEqual(head.1, CGPoint(x: 900, y: 500))
        XCTAssertLessThan(head.0.x, 900); XCTAssertLessThan(head.2.x, 900)
        XCTAssertGreaterThan(head.0.y, 500); XCTAssertLessThan(head.2.y, 500)
        XCTAssertNil(MediaStroke(tool: .pen, color: .white, width: 0.01, points: arrow.points).arrowHead(frame: CGSize(width: 10, height: 10)))
    }

    func testTheOverlayIsDrawnWhereTheCropPutsIt() {
        // A frame 400×300 cropped to its right half and sent 100 px wide: the crop's corner is the picture's.
        let edit = MediaEdit(crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        let output = MediaEditRendering.outputSize(CGSize(width: 400, height: 300), edit: edit, longEdge: 300)
        XCTAssertEqual(output, CGSize(width: 200, height: 300))
        let t = MediaEditRendering.overlayTransform(CGSize(width: 400, height: 300), edit: edit, output: CGSize(width: 100, height: 150))
        XCTAssertEqual(CGPoint(x: 200, y: 0).applying(t), .zero)
        XCTAssertEqual(CGPoint(x: 400, y: 300).applying(t), CGPoint(x: 100, y: 150))
        // An overlay image laid over: its red shows where it is opaque.
        let base = grey(4)
        let red = picture([[0, 0], [0, 0]])
        let drawn = MediaEditRendering.render(base, edit: MediaEdit(overlay: MediaOverlay(entities: [MediaEntity(kind: .emoji("🙂"))])), longEdge: 4, overlay: MediaEditRendering.scaled(red, longEdge: 4))
        XCTAssertNotNil(drawn)
    }
}

@MainActor extension DemoStoreTests {
    private func photoItem(_ n: Int) -> AlbumItemDraft {
        AlbumItemDraft(key: key(n), photo: PhotoDraft(id: key(100 + n), image: jpeg.base64EncodedString()), width: 4, height: 3)
    }

    func testPickedMediaGoAsOneAlbumInTheOrderPicked() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading }, "history")
        let items = [photoItem(3), photoItem(1), photoItem(2)]
        XCTAssertTrue(store.sendMedia(items, caption: " С пары ", grouped: true, to: "201"))
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.suffix(3).allSatisfy { $0.album_id != nil } }, "album sent")
        let sent = Array(store.messages.suffix(3))
        XCTAssertEqual(Set(sent.map(\.album_id)).count, 1)
        XCTAssertEqual(sent.map(\.client_message_id), items.map(\.key), "the album keeps the order picked")
        XCTAssertEqual(sent.map(\.text), ["С пары", "", ""])
        XCTAssertFalse(store.sendMedia(items, caption: "", grouped: true, to: "202"), "only to the chat still open")
    }

    func testACaptionKeepsItsFormattingOnAnAlbumAndOnTheFirstOfSeparateItems() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading }, "history")
        // «пары» in the caption as it is typed, with the space that is cut before it goes.
        let runs = [TextEntity(type: "bold", offset: 3, length: 4), TextEntity(type: "text_link", offset: 3, length: 4, url: "https://zeyt.org")]
        let sent = [TextEntity(type: "bold", offset: 2, length: 4), TextEntity(type: "text_link", offset: 2, length: 4, url: "https://zeyt.org")]
        XCTAssertTrue(store.sendMedia([photoItem(61), photoItem(62)], caption: " С пары ", grouped: true, to: "201", entities: runs))
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.suffix(2).allSatisfy { $0.album_id != nil } }, "album sent")
        XCTAssertEqual(store.messages.suffix(2).map(\.entities), [sent, nil])
        let before = store.messages.count
        XCTAssertTrue(store.sendMedia([photoItem(63), photoItem(64)], caption: " С пары ", grouped: false, to: "201", entities: runs))
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.count >= before + 2 }, "both sent")
        XCTAssertEqual(store.messages.suffix(2).map(\.entities), [sent, nil])
        XCTAssertEqual(store.messages.suffix(2).map(\.text), ["С пары", ""])
    }

    func testFilesSentWithoutCompressionGoOneByOneEvenAsked() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading }, "history")
        let before = store.messages.count
        let files = (21...22).map { n in AlbumItemDraft(key: key(n), media: MediaDraft(id: key(100 + n), kind: .file, name: "IMG_\(n).HEIC", size: 3, bytes: Data([1, 2, 3]))) }
        XCTAssertTrue(store.sendMedia(files, caption: "Оригиналы", grouped: true, to: "201"))
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.count >= before + 2 }, "both files sent")
        let sent = Array(store.messages.suffix(2))
        XCTAssertEqual(sent.map(\.client_message_id), files.map(\.key))
        XCTAssertTrue(sent.allSatisfy { $0.album_id == nil && $0.media?.kind == .file }, "files never make an album")
        XCTAssertEqual(sent.first?.text, "Оригиналы")
        XCTAssertTrue(store.hdPhotosSupported, "the demonstration takes HD photos")
    }

    func testPickedMediaSentSeparatelyArriveOneAfterAnotherInOrder() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading }, "history")
        let before = store.messages.count
        let items = [photoItem(13), photoItem(11), photoItem(12)]
        XCTAssertTrue(store.sendMedia(items, caption: "Подпись", grouped: false, to: "201"))
        await waitUntil({ self.store.pending.isEmpty && self.store.messages.count >= before + 3 }, "all three sent")
        let sent = Array(store.messages.suffix(3))
        XCTAssertEqual(sent.map(\.client_message_id), items.map(\.key))
        XCTAssertTrue(sent.allSatisfy { $0.album_id == nil && $0.photo_id != nil })
        XCTAssertEqual(sent.map(\.text), ["Подпись", "", ""], "the caption goes with the first")
        XCTAssertTrue(store.awaitingTurn.isEmpty)
    }

    /// The queue holds five: with more sent together and no room left in the middle, the rest used to be lost.
    func testFilesSentTogetherWaitForRoomInTheQueueAndNoneIsLost() async throws {
        await make()
        await waitUntil({ self.store.connected && self.store.conversations.count == 5 }, "connected")
        store.open(id: "201")
        await waitUntil({ !self.store.loading }, "history")
        let before = store.messages.count
        store.demoMedia?.uploadSeconds = 0.2
        let files = (31...38).map { n in AlbumItemDraft(key: key(n), media: MediaDraft(id: key(100 + n), kind: .file, name: "\(n).pdf", size: 3, bytes: Data([1, 2, 3]))) }
        XCTAssertTrue(store.sendMedia(files, caption: "Все", grouped: false, to: "201"))
        XCTAssertEqual(store.awaitingTurn.map(\.key), files.map(\.key), "all are seen at once")
        // One is taken back before its turn.
        XCTAssertTrue(store.canCancelUpload(files[7].key))
        XCTAssertTrue(store.cancelUpload(files[7].key))
        await waitUntil({ self.store.messages.contains { $0.client_message_id == files[0].key } }, "the first is sent")
        // Others' files that wait for a connection take every place.
        let waiting = (51...55).map { PendingMessage(key: key($0), conversation: "202", text: "ждёт", status: .uncertain, media: MediaDraft(id: key(200 + $0), kind: .file, name: "w.pdf", size: 3, bytes: Data([1, 2, 3]))) }
        store.pending += waiting
        try await Task.sleep(nanoseconds: 1_200_000_000)
        let left = store.awaitingTurn.count
        XCTAssertGreaterThan(left, 0, "what does not fit waits")
        XCTAssertEqual(store.messages.filter { m in files.contains { $0.key == m.client_message_id } }.count + left, 7, "sent or waiting, none lost")
        store.pending.removeAll { p in waiting.contains { $0.key == p.key } }
        await waitUntil({ self.store.awaitingTurn.isEmpty && self.store.pending.isEmpty && self.store.messages.count >= before + 7 }, "the rest is sent")
        XCTAssertEqual(store.messages.suffix(7).map(\.client_message_id), files.prefix(7).map(\.key), "in their order, without the one taken back")
        XCTAssertEqual(store.messages.suffix(7).first?.text, "Все")
    }
}

import AVFoundation
import VideoToolbox

final class MediaVideoEditTests: XCTestCase {
    /// A second of plain green video, `width`×`height`.
    private func greenVideo(width: Int, height: Int) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("green-\(UUID().uuidString).mp4")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<30 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            let base = CVPixelBufferGetBaseAddress(buffer!)!.assumingMemoryBound(to: UInt8.self)
            let row = CVPixelBufferGetBytesPerRow(buffer!)
            for y in 0..<height { for x in 0..<width { let p = base + y * row + x * 4; p[0] = 0; p[1] = 200; p[2] = 0; p[3] = 255 } }
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        input.markAsFinished()
        await writer.finishWriting()
        return url
    }

    func testAnEditedVideoIsCroppedAndDrawnOnEveryFrame() async throws {
        let source = try await greenVideo(width: 160, height: 120)
        defer { try? FileManager.default.removeItem(at: source) }
        // The right half kept, its left half covered by a red drawing.
        var edit = MediaEdit(crop: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        edit.overlay.entities = [MediaEntity(kind: .emoji("🙂"))]
        let output = MediaEditRendering.outputSize(CGSize(width: 160, height: 120), edit: edit, longEdge: 1920)
        XCTAssertEqual(output, CGSize(width: 80, height: 120))
        let context = CGContext(data: nil, width: 80, height: 120, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 120))
        let overlay = context.makeImage()!
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("edited-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: destination) }
        try await MediaEditRendering.export(AVURLAsset(url: source), edit: edit, overlay: overlay, to: destination)
        let asset = AVURLAsset(url: destination)
        let track = try await asset.loadTracks(withMediaType: .video).first!
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 80, height: 120))
        let generator = AVAssetImageGenerator(asset: asset)
        let frame = try await generator.image(at: CMTime(value: 15, timescale: 30)).image
        var pixel = [UInt8](repeating: 0, count: 4 * 80 * 120)
        let reader = CGContext(data: &pixel, width: 80, height: 120, bitsPerComponent: 8, bytesPerRow: 320, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        reader.draw(frame, in: CGRect(x: 0, y: 0, width: 80, height: 120))
        let left = Array(pixel[(60 * 80 + 10) * 4..<(60 * 80 + 10) * 4 + 3]), right = Array(pixel[(60 * 80 + 70) * 4..<(60 * 80 + 70) * 4 + 3])
        XCTAssertGreaterThan(left[0], 180, "the drawing is on the frame: \(left)"); XCTAssertLessThan(left[1], 80)
        XCTAssertGreaterThan(right[1], 140, "the picture is under it: \(right)"); XCTAssertLessThan(right[0], 80)
    }

    func testAVideoIsMadeSmallerForTheQualityChosen() async throws {
        let source = try await greenVideo(width: 320, height: 240)
        defer { try? FileManager.default.removeItem(at: source) }
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("small-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: destination) }
        try await MediaEditRendering.export(AVURLAsset(url: source), edit: .identity, longEdge: 160, to: destination)
        let track = try await AVURLAsset(url: destination).loadTracks(withMediaType: .video).first!
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 160, height: 120))
    }

    /// `seconds` of noise that moves, turned as a phone held upright writes it, with a tone: a picture that takes all the bits given.
    private func noisyVideo(seconds: Int, frames: Int, hdr: Bool = false, rate: Int = 12_000_000) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("noise-\(UUID().uuidString).mov")
        let width = 1920, height = 1080
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        var settings: [String: Any] = [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height]
        var compression: [String: Any] = [AVVideoAverageBitRateKey: rate]
        if hdr {
            compression[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel as String
            settings[AVVideoColorPropertiesKey] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                                                   AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020]
        }
        settings[AVVideoCompressionPropertiesKey] = compression
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(height), ty: 0)
        let format = hdr ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: format, kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height])
        let sound = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000])
        writer.add(input); writer.add(sound)
        writer.startWriting(); writer.startSession(atSourceTime: .zero)
        var noise = [UInt8](repeating: 0, count: 1 << 20), seed: UInt32 = 7
        for i in noise.indices { seed = seed &* 1664525 &+ 1013904223; noise[i] = 96 + UInt8(seed >> 27) }
        async let tone: Void = {
            let block = 4800, format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true)!
            for part in 0..<(seconds * 10) {
                while !sound.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
                let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(block))!
                pcm.frameLength = AVAudioFrameCount(block)
                let samples = pcm.int16ChannelData![0]
                for i in 0..<block { let v = Int16(8000 * sin(Double(part * block + i) * 2 * .pi * 440 / 48_000)); samples[2 * i] = v; samples[2 * i + 1] = v }
                var sample: CMSampleBuffer?, timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000), presentationTimeStamp: CMTime(value: CMTimeValue(part * block), timescale: 48_000), decodeTimeStamp: .invalid)
                CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: format.formatDescription,
                                     sampleCount: block, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
                CMSampleBufferSetDataBufferFromAudioBufferList(sample!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: pcm.audioBufferList)
                sound.append(sample!)
            }
            sound.markAsFinished()
        }()
        for frame in 0..<(seconds * frames) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &made)
            let buffer = made!
            CVPixelBufferLockBaseAddress(buffer, [])
            for plane in 0..<2 {
                let base = CVPixelBufferGetBaseAddressOfPlane(buffer, plane)!, row = CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
                for y in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
                    let from = (y * 977 + frame * 4099) % (noise.count - row)
                    noise.withUnsafeBytes { memcpy(base + y * row, $0.baseAddress! + (plane == 0 ? from : 0), row) }
                }
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(frames)))
        }
        input.markAsFinished()
        try await tone
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
        return url
    }

    private func bytes(_ url: URL) -> Int64 { ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0 }

    func testAQualityTakesAboutWhatItPromised() async throws {
        let source = try await noisyVideo(seconds: 12, frames: 60)
        defer { try? FileManager.default.removeItem(at: source) }
        for quality in [VideoQuality.p480, .p720] {
            let made = FileManager.default.temporaryDirectory.appendingPathComponent("made-\(UUID().uuidString).mov")
            defer { try? FileManager.default.removeItem(at: made) }
            let steps = Steps(), began = Date()
            try await MediaEditRendering.export(AVURLAsset(url: source), edit: .identity, longEdge: quality.longEdge, bitsPerSecond: quality.bitsPerSecond, to: made) { steps.add($0) }
            let promised = quality.estimatedBytes(duration: 12, originalBytes: bytes(source), originalDuration: 12)
            print("QUALITY", quality.title, "source", bytes(source), "promised", promised, "made", bytes(made), "seconds", Date().timeIntervalSince(began))
            XCTAssertEqual(Double(bytes(made)), Double(promised), accuracy: Double(promised) * 0.15)
            let asset = AVURLAsset(url: made)
            let (size, turned) = try await asset.loadTracks(withMediaType: .video).first!.load(.naturalSize, .preferredTransform)
            let shown = size.applying(turned)
            XCTAssertEqual(Int(max(abs(shown.width), abs(shown.height))), quality.longEdge)
            XCTAssertGreaterThan(abs(shown.height), abs(shown.width), "upright, as it was held")
            let length = try await asset.load(.duration).seconds
            XCTAssertEqual(length, 12, accuracy: 0.1)
            let sound = try await asset.loadTracks(withMediaType: .audio)
            XCTAssertEqual(sound.count, 1)
            // The index is in front: the file plays from its first bytes.
            let head = try FileHandle(forReadingFrom: made).read(upToCount: 4096)!
            XCTAssertNotNil(head.range(of: Data("moov".utf8)))
            XCTAssertEqual(steps.all.last, 1)
            XCTAssertEqual(steps.all, steps.all.sorted(), "it never goes back")
        }
    }

    func testAHeavyVideoOfTheRightSizeBecomesLighterOnly() async throws {
        let large = try await noisyVideo(seconds: 12, frames: 30)
        let source = FileManager.default.temporaryDirectory.appendingPathComponent("heavy-\(UUID().uuidString).mov"), made = FileManager.default.temporaryDirectory.appendingPathComponent("made-\(UUID().uuidString).mov")
        defer { for file in [large, source, made] { try? FileManager.default.removeItem(at: file) } }
        try await MediaEditRendering.export(AVURLAsset(url: large), edit: .identity, longEdge: 1280, bitsPerSecond: 11_000_000, to: source)
        XCTAssertTrue(VideoQuality.p720.isExceeded(bytes: bytes(source), duration: 12))
        try await MediaEditRendering.export(AVURLAsset(url: source), edit: .identity, longEdge: 1280, bitsPerSecond: VideoQuality.p720.bitsPerSecond, to: made)
        let promised = Double(VideoQuality.p720.estimatedBytes(duration: 12, originalBytes: bytes(source), originalDuration: 12))
        print("QUALITY heavy", bytes(source), "promised", promised, "made", bytes(made))
        XCTAssertEqual(Double(bytes(made)), promised, accuracy: promised * 0.15)
        let size = try await AVURLAsset(url: made).loadTracks(withMediaType: .video).first!.load(.naturalSize)
        XCTAssertEqual(Set([size.width, size.height]), [720, 1280])
    }

    func testAnHDRVideoIsBroughtToTheOrdinaryRangeAndTrimmed() async throws {
        let source = try await noisyVideo(seconds: 4, frames: 30, hdr: true)
        defer { try? FileManager.default.removeItem(at: source) }
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("made-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: made) }
        try await MediaEditRendering.export(AVURLAsset(url: source), edit: MediaEdit(trim: 1...3, muted: true), longEdge: 1280, bitsPerSecond: VideoQuality.p720.bitsPerSecond, to: made)
        let asset = AVURLAsset(url: made)
        let length = try await asset.load(.duration).seconds
        XCTAssertEqual(length, 2, accuracy: 0.1)
        let sound = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertTrue(sound.isEmpty)
        let format = try await asset.loadTracks(withMediaType: .video).first!.load(.formatDescriptions).first!
        XCTAssertEqual(CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String, kCMFormatDescriptionTransferFunction_ITU_R_709_2 as String)
    }

    func testAStoppedExportLeavesNothing() async throws {
        let source = try await noisyVideo(seconds: 12, frames: 60)
        defer { try? FileManager.default.removeItem(at: source) }
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("made-\(UUID().uuidString).mov")
        let moved = expectation(description: "it began"); moved.assertForOverFulfill = false
        let work = Task {
            try await MediaEditRendering.export(AVURLAsset(url: source), edit: .identity, longEdge: 1280, bitsPerSecond: 2_800_000, to: made) { if $0 > 0.05 { moved.fulfill() } }
        }
        await fulfillment(of: [moved], timeout: 20)
        work.cancel()
        do { try await work.value; XCTFail("it was stopped") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: made.path))
    }

    private final class Steps: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [Double] = []
        var all: [Double] { lock.withLock { kept } }
        func add(_ value: Double) { lock.withLock { kept.append(value) } }
    }

    func testTheEncoderNeverTakesMoreThanTheSourceHas() {
        let small = VideoEncoder.target(quality: 2_800_000, output: CGSize(width: 720, height: 1280), source: 1_400_000, frames: 60)
        XCTAssertEqual(small, VideoEncoder.Target(bitsPerSecond: 1_400_000, framesPerSecond: 30))
        // Drawn on at its own size: about as good as it was, not the hundred megabits of a 4K original.
        let drawn = VideoEncoder.target(quality: nil, output: CGSize(width: 1080, height: 1920), source: 100_000_000, frames: 30)
        XCTAssertEqual(drawn, VideoEncoder.Target(bitsPerSecond: 10_000_000, framesPerSecond: 30))
    }
}

final class MediaQualityTests: XCTestCase {
    func testOnlySmallerQualitiesAreOfferedWithTheirSizes() {
        XCTAssertEqual(VideoQuality.choices(sourceLongEdge: 1920), [.p480, .p720, .original])
        XCTAssertEqual(VideoQuality.choices(sourceLongEdge: 3840), [.p480, .p720, .p1080, .original])
        XCTAssertEqual(VideoQuality.choices(sourceLongEdge: 640), [.original], "nothing smaller than a small video")
        // A minute at 720p is about 21 MB, never more than the original would be.
        XCTAssertEqual(VideoQuality.p720.estimatedBytes(duration: 60, originalBytes: 200_000_000, originalDuration: 60), 21_000_000)
        XCTAssertEqual(VideoQuality.p1080.estimatedBytes(duration: 10, originalBytes: 1_000_000, originalDuration: 10), 1_000_000)
        XCTAssertEqual(VideoQuality.original.estimatedBytes(duration: 5, originalBytes: 1_000, originalDuration: 10), 500)
    }

    func testAVideoGoesAt720pUnlessItIsLightEnough() {
        // A minute of 720 × 1280: at 16 Mbit/s, just past the slack, just within it.
        let heavy: Int64 = 120_000_000, over: Int64 = 26_500_000, within: Int64 = 26_000_000
        XCTAssertEqual(VideoQuality.choices(sourceLongEdge: 1280, originalBytes: heavy, duration: 60), [.p480, .p720, .original])
        XCTAssertEqual(VideoQuality.initial(sourceLongEdge: 1280, originalBytes: heavy, duration: 60), .p720)
        XCTAssertEqual(VideoQuality.initial(sourceLongEdge: 1280, originalBytes: over, duration: 60), .p720)
        XCTAssertEqual(VideoQuality.initial(sourceLongEdge: 1280, originalBytes: within, duration: 60), .original, "it goes as it is")
        XCTAssertEqual(VideoQuality.choices(sourceLongEdge: 1280, originalBytes: within, duration: 60), [.p480, .original])
        XCTAssertEqual(VideoQuality.initial(sourceLongEdge: 1920, originalBytes: within, duration: 60), .p720)
        XCTAssertEqual(VideoQuality.choices(sourceLongEdge: 640, originalBytes: heavy, duration: 60), [.p480, .p720, .original])
        XCTAssertEqual(VideoQuality.choices(sourceLongEdge: 1920, originalBytes: heavy, duration: 60), [.p480, .p720, .p1080, .original])
        XCTAssertEqual(VideoQuality.pictureBits(of: 2_800_000), 2_672_000)
        XCTAssertEqual(VideoQuality.pictureBits(of: 200_000), 300_000)
        XCTAssertEqual(VideoQuality.pictureBits(of: 90_000_000), 20_000_000)
    }

    func testAnHDPhotoStepsItsQualityDownToFitTheLimit() throws {
        // Noise compresses badly: a large noisy picture needs lower qualities to fit.
        let side = 900
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        var seed: UInt32 = 7
        for index in stride(from: 0, to: bytes.count, by: 4) {
            for c in 0..<3 { seed = seed &* 1664525 &+ 1013904223; bytes[index + c] = UInt8(seed >> 24) }
            bytes[index + 3] = 255
        }
        let image = CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: Data(bytes) as CFData)!,
                            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        let best = MediaEditRendering.jpeg(image, maxBytes: .max, qualities: [0.86])!
        let fitted = try XCTUnwrap(MediaEditRendering.jpeg(image, maxBytes: best.count - 1), "a lower quality fits")
        XCTAssertLessThan(fitted.count, best.count)
        XCTAssertTrue(MediaValidation.isJPEG(fitted))
        XCTAssertNil(MediaEditRendering.jpeg(image, maxBytes: 1000), "nothing fits a kilobyte")
    }
}
