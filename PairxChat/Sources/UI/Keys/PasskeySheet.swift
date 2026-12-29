import AuthenticationServices
import CryptoKit
import LocalAuthentication
import UIKit

/// What this iPhone can do with passkeys (Core/Keys/Passkeys.swift).
enum PasskeyDevice {
    /// The system's passkeys with the PRF extension: iOS 18. nil before it, and nothing about passkeys is shown.
    @MainActor static var system: PasskeySystem? {
        if #available(iOS 18.0, *) { return SystemPasskeys.shared }
        return nil
    }
    /// How this phone calls what the system's passkey sheet asks for; «Face ID» where there is nothing but the passcode.
    static let biometry: String = {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        switch context.biometryType {
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return "Face ID"
        }
    }()
    /// How the account's list names a passkey made here: the phone's model, as the list of devices names it.
    @MainActor static var name: String { DeviceModel.name(DeviceModel.identifier, fallback: UIDevice.current.model) }
}

/// Platform passkeys of the domain (iCloud Keychain or the person's password manager) through AuthenticationServices,
/// always with the person checked and with `Passkey.prfInput` as the PRF extension's first input. One sheet at a time.
@available(iOS 18.0, *)
@MainActor private final class SystemPasskeys: NSObject, PasskeySystem, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    static let shared = SystemPasskeys()
    private var waiting: CheckedContinuation<ASAuthorization, Error>?
    private var controller: ASAuthorizationController?

    func create(_ request: PasskeyRegistration) async throws -> PasskeyCreated {
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: request.rpID)
        let registration = provider.createCredentialRegistrationRequest(challenge: request.challenge, name: request.userName, userID: request.userID)
        registration.displayName = request.displayName
        registration.userVerificationPreference = .required
        registration.attestationPreference = .none
        registration.excludedCredentials = request.exclude.map { ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0) }
        registration.prf = .inputValues(.init(saltInput1: Passkey.prfInput))
        guard let made = try await perform(registration).credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration,
              let attestation = made.rawAttestationObject else { throw PasskeyFailure.failed }
        return PasskeyCreated(credentialID: made.credentialID, clientData: made.rawClientDataJSON, attestation: attestation,
                              secret: made.prf?.first.map(Self.bytes))
    }

    func assert(challenge: Data, rpID: String, allow: [Data]) async throws -> PasskeyAnswer {
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: rpID)
        let assertion = provider.createCredentialAssertionRequest(challenge: challenge)
        assertion.userVerificationPreference = .required
        assertion.allowedCredentials = allow.map { ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0) }
        assertion.prf = .inputValues(.init(saltInput1: Passkey.prfInput))
        guard let answer = try await perform(assertion).credential as? ASAuthorizationPlatformPublicKeyCredentialAssertion else { throw PasskeyFailure.failed }
        return PasskeyAnswer(credentialID: answer.credentialID, clientData: answer.rawClientDataJSON, authenticatorData: answer.rawAuthenticatorData,
                             signature: answer.signature, secret: answer.prf.map { Self.bytes($0.first) })
    }

    private static func bytes(_ key: SymmetricKey) -> Data { key.withUnsafeBytes { Data($0) } }

    private func perform(_ request: ASAuthorizationRequest) async throws -> ASAuthorization {
        guard waiting == nil else { throw PasskeyFailure.failed }
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        return try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
            controller.performRequests()
        }
    }
    private func finish(_ result: Result<ASAuthorization, Error>) {
        controller = nil
        let continuation = waiting
        waiting = nil
        continuation?.resume(with: result)
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        finish(.success(authorization))
    }
    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        switch (error as? ASAuthorizationError)?.code {
        case .canceled: finish(.failure(PasskeyFailure.cancelled))
        case .matchedExcludedCredential: finish(.failure(PasskeyFailure.exists))
        default: finish(.failure(PasskeyFailure.failed))
        }
    }
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow ?? scene?.windows.first ?? ASPresentationAnchor()
    }
}
