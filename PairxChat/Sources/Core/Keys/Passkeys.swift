import Foundation
import ZeytCrypto

/// Passkeys (owner): coming back to the account without
/// another device, as Apple ID, 1Password and WhatsApp do. A passkey of the domain proves the person to the service, and
/// its PRF extension answers 32 bytes only that passkey knows: they open the copy of the account key the service keeps
/// beside it, the same copy the recovery code has. The system's sheet is behind `PasskeySystem`, so the core and its
/// tests need no AuthenticationServices.
enum Passkey {
    /// What every app gives the PRF extension as its first input.
    static let prfInput = Data("zeyt-passkey-prf-v1".utf8)
    /// The relying party the passkeys are of (the app's `webcredentials` entitlement names it). The requests take it
    /// from the service's answers; this is for what has no answer (the demonstration).
    static let relyingParty = "id.zeyt.org"
    /// The PRF's answer the copy is sealed with.
    static let secretLength = 32

    /// What to tell the person; a closed sheet (`PasskeyFailure.cancelled`) is never shown, callers leave before this.
    @MainActor static func message(_ error: Error) -> String {
        switch error {
        case PasskeyFailure.noSecret: Strings.Passkey.noPrf
        case PasskeyFailure.exists: Strings.Passkey.existsHere
        // The service does not take the passkey (deleted, of a replaced account key, a bad signature), or the copy is
        // another passkey's: one message, and the other ways to sign in.
        case PasskeyFailure.refused, KeysError.BadCode: Strings.Passkey.wrong
        case is PasskeyFailure: Strings.Passkey.failed
        default: KeysStore.message(error)
        }
    }
}

/// Whether «Войти с Face ID» is shown before anyone is signed in: the service's last answer to `GET auth/passkey`, kept
/// on the device so the link neither blinks in on the next launch nor shows where passkeys are off.
struct PasskeyAvailability {
    static let key = "zeyt.passkey.sign-in.available.v1"
    var defaults: UserDefaults = .standard
    /// The last answer; false until the service said yes.
    var remembered: Bool { defaults.bool(forKey: Self.key) }
    /// Asks the service and keeps what it said; a failure counts as a no.
    func ask(_ client: AuthClient) async -> Bool {
        let available = await client.passkeySignInAvailable()
        defaults.set(available, forKey: Self.key)
        return available
    }
}

/// What the system is asked to create.
struct PasskeyRegistration: Equatable, Sendable {
    let challenge: Data
    let rpID: String
    let userID: Data
    let userName, displayName: String
    let exclude: [Data]
}
/// A created passkey as the service checks it; `secret` is the PRF's answer when the registration already gave it.
struct PasskeyCreated: Equatable, Sendable {
    let credentialID, clientData, attestation: Data
    var secret: Data?
}
/// A passkey's signature over a challenge, with the PRF's answer.
struct PasskeyAnswer: Equatable, Sendable {
    let credentialID, clientData, authenticatorData, signature: Data
    var secret: Data?
}
enum PasskeyFailure: Error, Equatable {
    /// The person closed the system's sheet: not an error to show.
    case cancelled
    /// The place the passkey would go to already has one of this account.
    case exists
    /// The passkey's provider has no PRF extension: nothing to seal the copy with.
    case noSecret
    /// The service did not take the passkey's answer at sign-in (`keys_bad`).
    case refused
    case failed
}
/// The system's passkeys of the domain (iOS 18: AuthenticationServices with the PRF extension, UI/Keys/PasskeySheet.swift).
/// Both calls give `Passkey.prfInput` to the PRF extension and ask for the person (Face ID, Touch ID or the passcode).
@MainActor protocol PasskeySystem: AnyObject {
    func create(_ request: PasskeyRegistration) async throws -> PasskeyCreated
    /// `allow` empty: any passkey of the domain, picked by the person without typing an address.
    func assert(challenge: Data, rpID: String, allow: [Data]) async throws -> PasskeyAnswer
}

/// «Войти с Face ID»: the device puts its key request on the relay as for the sign-in QR, a passkey of the domain signs
/// the service's challenge, the service finds the account by it and hands out the copy, the PRF's secret opens it, and the
/// account key certifies this very device — the session and the device come together, as with the recovery code.
enum PasskeySignIn {
    /// Throws `PasskeyFailure.cancelled` when the sheet was closed. The keys wait in `KeysStore.signedIn` for the
    /// account's store, as after any sign-in that brings them.
    @MainActor static func run(client: AuthClient, system: PasskeySystem, now: Date = Date()) async throws -> AuthUser {
        let offer = try SignInFlow.Offer.make(now: now)
        let (waiting, opened, restored) = try await open(client: client, system: system, offer: offer)
        let cert = try restored.account.issueCert(accountId: opened.account, accountKeyVersion: restored.accountKeyVersion, deviceId: offer.deviceID,
                                                  signatureKey: try offer.signer.publicKey(), kind: .full, createdAt: UInt64(now.timeIntervalSince1970))
        let user = try await client.recoverSignIn(waiting, cert: cert)
        var verified: [String: Data] = [:]
        for person in restored.verified { verified[person.accountId] = person.accountKey }
        KeysStore.signedIn = .init(account: user.id, key: restored.account, cert: cert, signer: offer.signer, deviceID: offer.deviceID, verified: verified)
        return user
    }

    /// The account key under a passkey the person picks, and whose it is. No session comes of it: `recoverSignIn` makes
    /// one, and a device that is signed in already (`KeysStore.restorePasskey`) needs none.
    @MainActor static func open(client: AuthClient, system: PasskeySystem, offer: SignInFlow.Offer) async throws
        -> (waiting: SignInWaiting, opened: PasskeyOpened, restored: RestoredAccount) {
        let link = offer.link
        let start = try await client.startPasskeySignIn(id: link.id, request: link.request)
        let answer = try await system.assert(challenge: start.challenge, rpID: start.rpID, allow: [])
        guard let secret = answer.secret, secret.count == Passkey.secretLength else { throw PasskeyFailure.noSecret }
        let opened: PasskeyOpened
        do {
            opened = try await client.openPasskey(start.waiting, credentialID: answer.credentialID, clientData: answer.clientData,
                                                  authenticatorData: answer.authenticatorData, signature: answer.signature)
        } catch let error as ApiError where error.reason == "keys_bad" { throw PasskeyFailure.refused }
        return (start.waiting, opened, try backupRestorePasskey(secret: secret, backup: opened.backup, accountId: opened.account))
    }
}
