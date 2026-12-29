import XCTest
@testable import PairxChatCore

final class PhotoGalleryTests: XCTestCase {
    func testTitleCountsFromOne() {
        var gallery = PhotoGallery(ids: ["1", "2", "3"], current: "2")!
        XCTAssertEqual(gallery.title, "2 of 3")
        gallery.select("3"); XCTAssertEqual(gallery.title, "3 of 3")
        gallery.select("missing"); XCTAssertEqual(gallery.current, "3")
        XCTAssertEqual(PhotoGallery(ids: ["7"], current: "7")!.title, "")
        XCTAssertNil(PhotoGallery(ids: ["1"], current: "2"))
    }
    func testOlderHistoryKeepsThePhotoOnScreen() {
        var gallery = PhotoGallery(ids: ["5", "6"], current: "5")!
        XCTAssertTrue(gallery.update(ids: ["1", "2", "5", "6"]))
        XCTAssertEqual(gallery.current, "5"); XCTAssertEqual(gallery.title, "3 of 4")
    }
    func testDeletedPhotoHandsOverToTheNearestNeighbour() {
        var gallery = PhotoGallery(ids: ["1", "2", "3", "4"], current: "2")!
        XCTAssertTrue(gallery.update(ids: ["1", "3", "4"])); XCTAssertEqual(gallery.current, "3")
        gallery.select("4")
        XCTAssertTrue(gallery.update(ids: ["1", "3"])); XCTAssertEqual(gallery.current, "3")
        XCTAssertTrue(gallery.update(ids: ["1"])); XCTAssertEqual(gallery.current, "1")
        XCTAssertFalse(gallery.update(ids: [])); XCTAssertEqual(gallery.current, "1")
    }
    func testFittedPhotoIsCentred() {
        let screen = CGSize(width: 400, height: 800)
        XCTAssertEqual(PhotoViewerGeometry.fitted(CGSize(width: 1000, height: 500), in: screen), CGRect(x: 0, y: 300, width: 400, height: 200))
        XCTAssertEqual(PhotoViewerGeometry.fitted(CGSize(width: 100, height: 400), in: screen), CGRect(x: 100, y: 0, width: 200, height: 800))
        XCTAssertEqual(PhotoViewerGeometry.fitted(CGSize(width: 0, height: 0), in: screen), CGRect(x: 0, y: 0, width: 400, height: 800))
    }
    func testZoomLimits() {
        let screen = CGSize(width: 400, height: 800)
        let landscape = CGSize(width: 1000, height: 500), same = CGSize(width: 200, height: 400)
        XCTAssertEqual(PhotoViewerGeometry.fillZoom(content: landscape, bounds: screen), 4)
        XCTAssertEqual(PhotoViewerGeometry.doubleTapZoom(content: landscape, bounds: screen), 4)
        XCTAssertEqual(PhotoViewerGeometry.doubleTapZoom(content: same, bounds: screen), 2)
        XCTAssertEqual(PhotoViewerGeometry.maximumZoom(content: same, bounds: screen), 4)
        XCTAssertEqual(PhotoViewerGeometry.maximumZoom(content: CGSize(width: 1000, height: 100), bounds: screen), 20)
        XCTAssertEqual(PhotoViewerGeometry.zoomRect(around: CGPoint(x: 100, y: 200), scale: 2, bounds: screen), CGRect(x: 0, y: 0, width: 200, height: 400))
    }
    func testDragFadesAndCloses() {
        XCTAssertEqual(PhotoViewerGeometry.dragScale(0), 1)
        XCTAssertEqual(PhotoViewerGeometry.dragScale(200), 0.825, accuracy: 0.0001); XCTAssertEqual(PhotoViewerGeometry.dragScale(-200), 0.825, accuracy: 0.0001)
        XCTAssertGreaterThan(PhotoViewerGeometry.dragScale(100_000), 0.65)
        XCTAssertEqual(PhotoViewerGeometry.chromeAlpha(scale: 1), 1); XCTAssertEqual(PhotoViewerGeometry.chromeAlpha(scale: PhotoViewerGeometry.dragScale(50)), 0, accuracy: 0.0001)
        XCTAssertEqual(PhotoViewerGeometry.chromeAlpha(scale: 0.5), 0)
        XCTAssertEqual(PhotoViewerGeometry.backdropAlpha(scale: 1.2), 1); XCTAssertEqual(PhotoViewerGeometry.backdropAlpha(scale: 0.825), 0.5, accuracy: 0.0001)
        XCTAssertEqual(PhotoViewerGeometry.backdropAlpha(scale: 0.3), 0)
        // Taken 100 pt right of the middle and halved, the page goes 50 pt right for that point to stay under the finger.
        XCTAssertEqual(PhotoViewerGeometry.follow(moved: .zero, grip: CGPoint(x: 100, y: -40), scale: 0.5), CGPoint(x: 50, y: -20))
        XCTAssertEqual(PhotoViewerGeometry.follow(moved: CGPoint(x: 10, y: 20), grip: CGPoint(x: 100, y: 0), scale: 1), CGPoint(x: 10, y: 20))
        XCTAssertTrue(PhotoViewerGeometry.dismisses(pinch: 0.7, velocity: 0)); XCTAssertTrue(PhotoViewerGeometry.dismisses(pinch: 0.9, velocity: -2))
        XCTAssertFalse(PhotoViewerGeometry.dismisses(pinch: 0.9, velocity: 0)); XCTAssertFalse(PhotoViewerGeometry.dismisses(pinch: 0.7, velocity: 3))
        XCTAssertFalse(PhotoViewerGeometry.dismisses(pinch: 1.3, velocity: -9))
        XCTAssertFalse(PhotoViewerGeometry.dismisses(drag: 40, velocity: 200))
        XCTAssertTrue(PhotoViewerGeometry.dismisses(drag: 120, velocity: 0)); XCTAssertTrue(PhotoViewerGeometry.dismisses(drag: -120, velocity: 0))
        XCTAssertTrue(PhotoViewerGeometry.dismisses(drag: 20, velocity: 1500)); XCTAssertTrue(PhotoViewerGeometry.dismisses(drag: -20, velocity: -1500))
        XCTAssertFalse(PhotoViewerGeometry.dismisses(drag: 120, velocity: -1500))
        // A short flick, not a very fast one.
        XCTAssertTrue(PhotoViewerGeometry.dismisses(drag: 60, velocity: 640)); XCTAssertFalse(PhotoViewerGeometry.dismisses(drag: 10, velocity: 400))
    }
}
