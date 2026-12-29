import XCTest
@testable import PairxChatCore

final class ProfileGeometryTests: XCTestCase {
    func testCenteredLandscapeCropMatchesPreview() {
        let crop = ProfileCropGeometry(width: 1200, height: 800, viewport: 280, zoom: 1, x: 0, y: 0)
        XCTAssertEqual(crop.x, 200); XCTAssertEqual(crop.y, 0); XCTAssertEqual(crop.side, 800)
        XCTAssertEqual(crop.shownWidth, 420); XCTAssertEqual(crop.shownHeight, 280)
    }
    func testExtremeDragNeverExposesPixelsOutsideSource() {
        for width in [512.0, 2048] {
            for height in [512.0, 1536] {
                for zoom in [-1.0, 1, 2.5, 4, 12] {
                    for offset in [-10000.0, 0, 10000] {
                        let crop = ProfileCropGeometry(width: width, height: height, viewport: 240, zoom: zoom, x: offset, y: -offset)
                        XCTAssertGreaterThanOrEqual(crop.x, 0); XCTAssertGreaterThanOrEqual(crop.y, 0)
                        XCTAssertLessThanOrEqual(crop.x + crop.side, width); XCTAssertLessThanOrEqual(crop.y + crop.side, height)
                        XCTAssertLessThanOrEqual(abs(crop.dx), (crop.shownWidth - 240) / 2)
                        XCTAssertLessThanOrEqual(abs(crop.dy), (crop.shownHeight - 240) / 2)
                    }
                }
            }
        }
    }
    func testMotionLimitKeepsTheWindowCovered() {
        let landscape = ProfileCropMotion.limit(width: 1200, height: 800, viewport: 300, zoom: 1)
        XCTAssertEqual(landscape.x, 75); XCTAssertEqual(landscape.y, 0)
        let zoomed = ProfileCropMotion.limit(width: 1200, height: 800, viewport: 300, zoom: 2)
        XCTAssertEqual(zoomed.x, 300); XCTAssertEqual(zoomed.y, 150)
        // Squeezed below the fill zoom, the photo has nowhere to move.
        XCTAssertEqual(ProfileCropMotion.limit(width: 800, height: 800, viewport: 300, zoom: 0.8).x, 0)
        // The limits agree with the crop: at the limit the crop touches the photo's edge and stays inside it.
        let crop = ProfileCropGeometry(width: 1200, height: 800, viewport: 300, zoom: 2, x: zoomed.x, y: -zoomed.y)
        XCTAssertEqual(crop.x, 0); XCTAssertEqual(crop.y + crop.side, 800)
    }
    func testElasticGivesOnlyPartOfTheOvershoot() {
        XCTAssertEqual(ProfileCropMotion.elastic(50, -100...100, give: 0.35), 50)
        XCTAssertEqual(ProfileCropMotion.elastic(200, -100...100, give: 0.35), 135)
        XCTAssertEqual(ProfileCropMotion.elastic(-300, -100...100, give: 0.5), -200)
        XCTAssertEqual(ProfileCropMotion.elastic(0.5, ProfileCropMotion.zoom, give: 0.4), 0.8, accuracy: 1e-9)
        XCTAssertEqual(ProfileCropMotion.clamp(7, ProfileCropMotion.zoom), 4)
        XCTAssertEqual(ProfileCropMotion.clamp(0.2, ProfileCropMotion.zoom), 1)
    }
    func testPortraitZoomAndBoundaryDrag() {
        let crop = ProfileCropGeometry(width: 800, height: 1200, viewport: 280, zoom: 2, x: 10000, y: -10000)
        XCTAssertEqual(crop.x, 0); XCTAssertEqual(crop.y, 800); XCTAssertEqual(crop.side, 400)
    }
}
