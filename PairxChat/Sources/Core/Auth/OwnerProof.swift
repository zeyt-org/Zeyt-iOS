import Foundation

/// The proof that the person at this device is the account's owner, asked for by the service (409, `needed`) before what a
/// thief would do first: stopping a wait, ending sessions, deleting the account. `AuthClient` answers it in one place for
/// every request: the device's owner key signs a challenge (`OwnerKey`), or the person types the password, and the request
/// goes once more.
enum OwnerProof {
    /// The refusal's `reason`.
    static let needed = "owner_proof_required"
    /// Set around what the app does by itself: such a request asks nobody, it fails and is tried another time.
    @TaskLocal static var quiet = false

    /// What the owner key signs.
    static func message(account: String, session: String, challenge: String) -> Data {
        Data(["zeyt-owner-v1", account, session, challenge].joined(separator: "\0").utf8)
    }
    /// Whose the access token (a JWT) is, and of which session.
    static func holder(of token: String?) -> (account: String, session: String)? {
        guard let parts = token?.split(separator: "."), parts.count == 3 else { return nil }
        var text = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let data = Data(base64Encoded: text), let claims = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let account = claims["sub"] as? String, let session = claims["sid"] as? String else { return nil }
        return (account, session)
    }
}

enum OwnerSignature: Equatable, Sendable { case signed(Data), cancelled, failed }

/// Asks the person: `OwnerPrompt` on the iPhone, `MacOwnerPrompt` on the Mac. With none the refusal is shown as it came.
protocol OwnerProver: Sendable {
    /// `message` signed by the account's owner key (DER), after the person showed their face or finger.
    @MainActor func sign(_ message: Data, account: String) async -> OwnerSignature
    /// The account's password. `refusal`: what the service said of the one typed before. nil: the person cancelled.
    @MainActor func password(refusal: String?) async -> String?
}

enum OwnerKeyState: Equatable, Sendable {
    /// Opens to the faces and fingerprints enrolled now; its public key.
    case ready(Data)
    /// There is none for them: none was made yet, or they surely changed since.
    case changed
    /// The phone surely has no face or fingerprint.
    case noBiometry
    /// Nothing sure can be said now (a locked phone, too many wrong faces, an unreadable Keychain). The key, if there is
    /// one, stays: a new one would count only from today.
    case unknown
}

/// The key by which the owner of a confirmed device is told from whoever holds it: it signs only after a face or fingerprint
/// enrolled when it was made, never after the phone's passcode. One for an account; it outlives the app's installation, not
/// a sign-out. The app's is `EnclaveOwnerKey`; the demonstration has none.
protocol OwnerKey: Sendable {
    /// Asks nobody.
    @MainActor func state(_ account: String) -> OwnerKeyState
    /// A new key in place of any earlier; its public key (P-256, 65 bytes). Throws when it cannot be made now.
    @MainActor func make(_ account: String) throws -> Data
    func clear(_ account: String)
}

/// For tests: opens to `faces`, as they were when it was made.
final class MemoryOwnerKey: OwnerKey, @unchecked Sendable {
    /// nil: no face or fingerprint on the phone.
    var faces: String? = "owner"
    /// Nothing can be said now.
    var locked = false
    private(set) var made = 0
    private var keys: [String: (publicKey: Data, faces: String)] = [:]

    init() {}
    @MainActor func state(_ account: String) -> OwnerKeyState {
        if locked { return .unknown }
        guard let faces else { return .noBiometry }
        guard let key = keys[account], key.faces == faces else { return .changed }
        return .ready(key.publicKey)
    }
    @MainActor func make(_ account: String) throws -> Data {
        guard !locked, let faces else { throw CocoaError(.fileReadNoPermission) }
        made += 1
        let publicKey = Data([4]) + Data(repeating: UInt8(made), count: 64)
        keys[account] = (publicKey, faces)
        return publicKey
    }
    func clear(_ account: String) { keys[account] = nil }
}
