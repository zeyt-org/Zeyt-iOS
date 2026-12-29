import XCTest
@testable import PairxChatCore

/// every notice and network code to its phrase, place and action.
final class DocProblemsTests: XCTestCase {
    func testCodesToPhrases() {
        let mac = DocProblem.Device.mac
        // A signature that did not check names nobody.
        let unknown = DocProblem.from(.editsFailedCheck, author: nil, serverTime: nil, snapshotDate: nil, device: mac)
        XCTAssertEqual(unknown?.phrase, 1)
        XCTAssertEqual(unknown?.lock, true)
        XCTAssertEqual(unknown?.detail, Strings.DocsProblem.editUnknown)
        XCTAssertEqual(DocProblem.from(.twoEditsHidden, author: "Anna", serverTime: nil, snapshotDate: nil, device: mac)?.phrase, 2)
        XCTAssertEqual(DocProblem.from(.waiting, author: nil, serverTime: nil, snapshotDate: nil, device: mac)?.delay, 10)
        XCTAssertEqual(DocProblem.from(.snapshotNotUsed, author: nil, serverTime: nil, snapshotDate: Date(), device: mac)?.fades, true)
        XCTAssertEqual(DocProblem.from(.documentNotFile, author: nil, serverTime: nil, snapshotDate: nil, device: mac)?.place, .screen)
        XCTAssertNil(DocProblem.from(.nothing, author: nil, serverTime: nil, snapshotDate: nil, device: mac))
        // The network: silent where the client handles it, phrase 6 with the decision only for a copy or signing in.
        XCTAssertNil(DocProblem.from(.offline, device: mac))
        XCTAssertNil(DocProblem.from(.refusedRecord(staleKeyOrRotate: true), device: mac))
        XCTAssertNil(DocProblem.from(.server, lasting: 30, device: mac))
        XCTAssertEqual(DocProblem.from(.server, lasting: 61, device: mac)?.action, .retry)
        XCTAssertEqual(DocProblem.from(.server, lasting: 61, device: mac)?.needsDecision, false)
        XCTAssertEqual(DocProblem.from(.forbidden, device: mac)?.needsDecision, true)
        // the header keeps the role; the line names the reason alone.
        XCTAssertNil(DocProblem.from(.forbidden, device: mac)?.header)
        XCTAssertEqual(DocProblem.from(.forbidden, device: mac)?.detail, Strings.Docs.viewOnlyNow)
        XCTAssertEqual(DocProblem.from(.auth, device: mac)?.header, Strings.DocsProblem.notSaving)
        XCTAssertEqual(DocProblem.from(.unsupportedVersion, device: mac)?.phrase, 8)
    }

    /// the light text values hold 4.5:1 on white, and the text colour on the highlight on light.
    func testPaletteContrast() {
        func luminance(_ rgb: UInt32) -> Double {
            func channel(_ v: UInt32) -> Double { let c = Double(v) / 255; return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * channel(rgb >> 16 & 0xFF) + 0.7152 * channel(rgb >> 8 & 0xFF) + 0.0722 * channel(rgb & 0xFF)
        }
        func ratio(_ a: UInt32, _ b: UInt32) -> Double { let (x, y) = (luminance(a), luminance(b)); return (max(x, y) + 0.05) / (min(x, y) + 0.05) }
        for color in DocColor.allCases {
            XCTAssertGreaterThanOrEqual(ratio(DocPalette.text(color).light, 0xFFFFFF), 4.5, "\(color) on white")
            XCTAssertGreaterThanOrEqual(ratio(DocPalette.text(color).dark, 0x000000), 4.5, "\(color) on black")
            XCTAssertGreaterThanOrEqual(ratio(DocPalette.text(color).light, DocPalette.highlight(color).light), 4.5, "\(color) on its highlight")
        }
    }
}
