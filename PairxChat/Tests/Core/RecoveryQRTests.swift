import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// The recovery code's QR: the vector there, the round trip, and what each other QR is read as.
final class RecoveryQRTests: XCTestCase {
    /// The code of the bytes 0…19, the vector of the document: every platform gives the same text.
    private let code = "AAAS-EA2E-AWDA-QCAK-BJFS-2DJQ-B6JB-CESV"
    private let text = "ZEYTRECOVERY1-AAASEA2EAWDAQCAKBJFS2DJQB6JBCESV"

    func testVector() {
        XCTAssertEqual(RecoveryQR.text(for: code), text)
        XCTAssertEqual(RecoveryQR.read(text), .code(code))
    }

    func testEveryNewCodeComesBackAsShown() throws {
        for _ in 0..<50 {
            let code = try recoveryCodeGenerate()
            let text = try XCTUnwrap(RecoveryQR.text(for: code))
            XCTAssertEqual(text.count, 46)
            // QR's alphanumeric mode: a smaller code that a worn sheet still gives up.
            XCTAssertTrue(text.allSatisfy { "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-".contains($0) })
            XCTAssertEqual(RecoveryQR.read(text), .code(code))
        }
    }

    /// Case, spaces and dashes do not matter, as in a typed code.
    func testReadsAsATypedCodeIsRead() {
        XCTAssertEqual(RecoveryQR.read(" zeytrecovery1-aaas-ea2e-awda-qcak-bjfs-2djq-b6jb-cesv\n"), .code(code))
        XCTAssertEqual(RecoveryQR.text(for: "aaas ea2e awda qcak bjfs 2djq b6jb cesv"), text)
    }

    func testNoQROfWhatIsNotACode() {
        for wrong in ["", "AAAS", code + "-AAAA", "AAAS-EA2E-AWDA-QCAK-BJFS-2DJQ-B6JB-CES0", "пароль"] {
            XCTAssertNil(RecoveryQR.text(for: wrong), wrong)
        }
    }

    /// The real QRs of the sign-in and of the safety number are named as what they are, and neither of their scanners
    /// takes the recovery code.
    func testZeytsOtherQRsAreToldApart() throws {
        let signer = try MlsSigner.generate()
        let offer = try LinkOffer(deviceId: Data(repeating: 7, count: 16), signatureKey: try signer.publicKey(), kind: .full)
        XCTAssertEqual(RecoveryQR.read(offer.qrText()), .signIn)
        XCTAssertEqual(RecoveryQR.read("ZEYTLINK1-AAAA"), .signIn)
        XCTAssertEqual(RecoveryQR.read("ZEYTSAFE1-AHUSA4KQNQ9JYF87"), .safety)
        XCTAssertThrowsError(try linkQrId(qrText: text))
    }

    func testALaterFormatAsksForAnUpdate() {
        XCTAssertEqual(RecoveryQR.read("ZEYTRECOVERY2-AAASEA2EAWDAQCAKBJFS2DJQB6JBCESV"), .newer)
        XCTAssertEqual(RecoveryQR.read("ZEYTRECOVERY10-ANYTHING"), .newer)
    }

    func testDamaged() {
        for wrong in ["ZEYTRECOVERY", "ZEYTRECOVERY1", "ZEYTRECOVERY1-", "ZEYTRECOVERY-AAAS", "ZEYTRECOVERY01-AAASEA2EAWDAQCAKBJFS2DJQB6JBCESV",
                      String(text.dropLast()), text + "A", String(text.dropLast()) + "0", String(text.dropLast()) + "О"] {
            XCTAssertEqual(RecoveryQR.read(wrong), .damaged, wrong)
        }
    }

    func testForeignQRs() {
        // A bare code has no prefix: it is not our sheet, the person types or pastes it.
        for foreign in ["", " ", code, "https://zeyt.me/join/abc", "https://zeyt.org/#" + text, "WIFI:S:home;T:WPA;P:secret;;", "ZEYTLINK", "ZEYTLINKS-A",
                        "otpauth://totp/a?secret=AAAS", String(repeating: "Я", count: 1024)] {
            XCTAssertEqual(RecoveryQR.read(foreign), .other, foreign)
        }
    }

    /// Whatever prints a reading — a log, a failed assertion, a crash report — does not print the code.
    func testPrintedReadingHidesTheCode() {
        let reading = RecoveryQR.read(text)
        var dumped = ""
        dump(reading, to: &dumped)
        for shown in ["\(reading)", String(reflecting: reading), String(describing: Optional(reading)), dumped] {
            XCTAssertFalse(shown.contains("AAAS"), shown)
        }
    }
}
