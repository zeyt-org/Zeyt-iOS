import XCTest
@testable import PairxChatCore

final class DeviceModelTests: XCTestCase {
    func testKnownModelsHaveTheirMarketingName() {
        XCTAssertEqual(DeviceModel.name("iPhone16,1", fallback: "iPhone"), "iPhone 15 Pro")
        XCTAssertEqual(DeviceModel.name("iPhone18,4", fallback: "iPhone"), "iPhone Air")
        XCTAssertEqual(DeviceModel.name("iPhone10,4", fallback: "iPhone"), "iPhone 8")
    }

    func testAnUnknownModelKeepsTheGenericName() {
        XCTAssertEqual(DeviceModel.name("iPhone99,1", fallback: "iPhone"), "iPhone")
        XCTAssertEqual(DeviceModel.name("arm64", fallback: "iPhone"), "iPhone")
    }

    func testTheIdentifierIsReadable() {
        XCTAssertFalse(DeviceModel.identifier.isEmpty)
    }
}
