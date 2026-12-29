import Foundation
import ZeytCrypto

/// The recovery code as a QR: on the sheet a person prints or keeps as a PDF, and read back by
/// the camera instead of typing 32 characters. The code itself is as it always was; only the text around it is new:
/// «ZEYTRECOVERY1-» and the 32 characters without dashes. The prefix keeps it apart from the sign-in QR and the safety
/// number's, so each scanner says what it was shown instead of «неверный код». Nothing here goes to the network.
enum RecoveryQR {
    private static let family = "ZEYTRECOVERY"
    private static let version = "1"

    /// What a scanned QR is.
    enum Reading: Equatable {
        /// A recovery code in the form it is shown in: `ABCD-EFGH-…`.
        case code(String)
        /// The QR of a new device signing in, not a recovery code.
        case signIn
        /// The QR of a person's safety number.
        case safety
        /// A recovery code of a later format: this build has to be updated.
        case newer
        /// It says it is a recovery code, and is not one.
        case damaged
        /// Somebody else's QR.
        case other
    }

    /// The QR's text for a code as it was shown, or nil when it is not a code.
    static func text(for code: String) -> String? {
        guard let code = try? recoveryCodeNormalize(code: code) else { return nil }
        return family + version + "-" + code.replacingOccurrences(of: "-", with: "")
    }

    static func read(_ scanned: String) -> Reading {
        let text = scanned.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if isOne(text, of: "ZEYTLINK") { return .signIn }
        if isOne(text, of: "ZEYTSAFE") { return .safety }
        guard text.hasPrefix(family) else { return .other }
        let rest = text.dropFirst(family.count)
        guard let dash = rest.firstIndex(of: "-") else { return .damaged }
        let number = rest[..<dash]
        guard number == version else { return isVersion(number) ? .newer : .damaged }
        guard let code = try? recoveryCodeNormalize(code: String(rest[rest.index(after: dash)...])) else { return .damaged }
        return .code(code)
    }

    /// Whether a scanner of something else was shown this code, readable or not: it says so and keeps the text to itself.
    static func isRecovery(_ scanned: String) -> Bool {
        switch read(scanned) {
        case .code, .newer, .damaged: true
        case .signIn, .safety, .other: false
        }
    }

    /// What the scanner of the code says of a QR that is not one; nil for a code.
    static func refusal(_ reading: Reading) -> String? {
        switch reading {
        case .code: nil
        case .signIn: Strings.RecoveryCode.qrIsSignIn
        case .safety: Strings.RecoveryCode.qrIsSafety
        case .newer: Strings.RecoveryCode.qrIsNewer
        case .damaged: Strings.RecoveryCode.qrIsDamaged
        case .other: Strings.RecoveryCode.qrIsOther
        }
    }

    /// Whether `text` is of one of Zeyt's other QRs, whatever its version.
    private static func isOne(_ text: String, of family: String) -> Bool {
        guard text.hasPrefix(family) else { return false }
        let rest = text.dropFirst(family.count)
        guard let dash = rest.firstIndex(of: "-") else { return false }
        return isVersion(rest[..<dash])
    }
    /// A version as it is written: digits, no leading zero.
    private static func isVersion(_ text: Substring) -> Bool {
        !text.isEmpty && text.first != "0" && text.allSatisfy { $0.isASCII && $0.isNumber }
    }
}

/// A reading printed into a log or a crash report never shows the code.
extension RecoveryQR.Reading: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var description: String {
        switch self {
        case .code: "code(…)"
        case .signIn: "signIn"
        case .safety: "safety"
        case .newer: "newer"
        case .damaged: "damaged"
        case .other: "other"
        }
    }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }
}
