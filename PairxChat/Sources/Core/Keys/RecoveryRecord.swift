import Foundation
import ZeytCrypto

/// The recovery code as a record of the password manager: what it is called, and what one that
/// the person picked holds. The system's own sheets are behind `PasswordsSystem`, as with passkeys, so the core needs no
/// AuthenticationServices.
enum RecoveryRecord {
    /// The passkeys' domain: the app is bound to it already, and it has no pages that could ask for the record.
    static let domain = Passkey.relyingParty
    /// The same in every language and on every platform, so a new code replaces the old one in the same record. Without it
    /// the record would be the account's password, and the code would wipe it.
    private static let mark = " (recovery code)"

    static func user(_ account: AccountInfo) -> String { (account.email.flatMap { $0.isEmpty ? nil : $0 } ?? account.name) + mark }

    /// The code in a record's password, in the form it is shown in; nil for a record of something else.
    static func code(_ password: String) -> String? { code(anyCase: password) }

    /// What is typed or pasted into the code's field: the code, its lines and dashes as another app copied them, or the
    /// text of its QR.
    static func code(typed text: String) -> String? {
        code(anyCase: String(text.map { $0.isWhitespace || $0 == "\u{2013}" || $0 == "\u{2014}" || $0 == "\u{2011}" ? "-" : $0 }))
    }

    private static func code(anyCase text: String) -> String? {
        if case .code(let code) = RecoveryQR.read(text) { return code }
        return try? recoveryCodeNormalize(code: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// A recovery code never goes to the service as a password: the password
/// manager offers its record in the password's field too, and the service keeps the copy that code opens. Every request
/// of the account's client passes here before it is sent.
enum RecoveryCodeGuard {
    static let reason = "recovery_code_as_password"

    static func check(_ body: Data?) throws {
        guard let body, body.range(of: Data("password".utf8)) != nil,
              let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return }
        for (name, value) in object where name.contains("password") {
            if let text = value as? String, isCode(text) { throw ApiError(message: Strings.RecoveryCode.notAPassword, status: 400, reason: reason) }
        }
    }

    /// Whether a password is a recovery code: as it is shown, as its QR says it, or the 32 letters in a row in capitals.
    /// In a row with small letters it may be somebody's real password, and refusing it would lock them out.
    static func isCode(_ password: String) -> Bool {
        let text = password.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .code = RecoveryQR.read(text) { return true }
        guard (try? recoveryCodeNormalize(code: text)) != nil else { return false }
        let groups = text.split(omittingEmptySubsequences: false) { $0 == "-" || $0 == " " }
        return groups.count == 8 && groups.allSatisfy { $0.count == 4 } || groups.count == 1 && text == text.uppercased()
    }
}

/// The system's sheets of saved passwords (UI/Keys/KeysPasswords.swift).
@MainActor protocol PasswordsSystem: AnyObject {
    /// Asks the system to keep the record. Returning says only that the system took the request: whether it was kept is
    /// known once it is read back.
    func save(user: String, password: String, title: String) async throws
    /// The password of the record the person picks. `PasswordsFailure.cancelled` when the sheet was closed, `.nothing` when
    /// there was nothing to show in it.
    func pick() async throws -> String
}
enum PasswordsFailure: Error, Equatable {
    case cancelled, nothing, failed
    /// With no record of the app the system shows nothing and answers «cancelled» at once (iOS 26.5: in milliseconds). Nobody
    /// closes a sheet that soon, and the person is owed a word: otherwise the button seems dead.
    static func closed(after seconds: TimeInterval) -> PasswordsFailure { seconds < 0.8 ? .nothing : .cancelled }
}
