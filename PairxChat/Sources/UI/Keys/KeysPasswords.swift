import AuthenticationServices
import Security
import UIKit
import ZeytCrypto

/// The recovery code's record in the password manager (Core/Keys/RecoveryRecord.swift).
enum KeysPasswords {
    @MainActor static var system: PasswordsSystem { SystemPasswords.shared }
    /// The demonstration keeps the record in memory and shows none of the system's sheets.
    @MainActor static func of(demo: Bool) -> PasswordsSystem { demo ? DemoPasswords.shared : SystemPasswords.shared }
    @MainActor static func of(_ keys: KeysStore) -> PasswordsSystem { of(demo: keys.isPreview) }
}

/// Saving goes to the password manager the person has chosen (iOS 26.2), before it to Apple's keychain alone; reading is
/// the system's sheet with the records of the app's domains, after Face ID. One sheet at a time.
@MainActor private final class SystemPasswords: NSObject, PasswordsSystem, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    static let shared = SystemPasswords()
    private var waiting: CheckedContinuation<String, Error>?
    private var controller: ASAuthorizationController?
    private var asked = Date()

    func save(user: String, password: String, title: String) async throws {
        if #available(iOS 26.2, *) {
            do {
                try await ASCredentialDataManager().save(password: ASPasswordCredential(user: user, password: password),
                                                         for: ASAutoFillURLScope(host: RecoveryRecord.domain), title: title, anchor: anchor)
            } catch { throw Self.failure(error) }
        } else {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                SecAddSharedWebCredential(RecoveryRecord.domain as CFString, user as CFString, password as CFString) { error in
                    done.resume(with: error == nil ? .success(()) : .failure(PasswordsFailure.failed))
                }
            }
        }
    }

    func pick() async throws -> String {
        guard waiting == nil else { throw PasswordsFailure.failed }
        let controller = ASAuthorizationController(authorizationRequests: [ASAuthorizationPasswordProvider().createRequest()])
        controller.delegate = self
        controller.presentationContextProvider = self
        self.controller = controller
        return try await withCheckedThrowingContinuation { continuation in
            waiting = continuation
            asked = Date()
            controller.performRequests()
        }
    }
    private func finish(_ result: Result<String, Error>) {
        controller = nil
        let continuation = waiting
        waiting = nil
        continuation?.resume(with: result)
    }
    private static func failure(_ error: Error) -> PasswordsFailure {
        (error as? ASAuthorizationError)?.code == .canceled ? .cancelled : .failed
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        finish((authorization.credential as? ASPasswordCredential).map { .success($0.password) } ?? .failure(PasswordsFailure.failed))
    }
    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        let failure = Self.failure(error)
        finish(.failure(failure == .cancelled ? PasswordsFailure.closed(after: Date().timeIntervalSince(asked)) : failure))
    }
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor { anchor }
    private var anchor: ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow ?? scene?.windows.first ?? ASPresentationAnchor()
    }
}

/// What was saved is what is picked; with nothing saved, a made-up code.
@MainActor private final class DemoPasswords: PasswordsSystem {
    static let shared = DemoPasswords()
    private var saved: String?
    func save(user: String, password: String, title: String) async throws { saved = password }
    func pick() async throws -> String {
        if let saved { return saved }
        guard let code = try? recoveryCodeGenerate() else { throw PasswordsFailure.failed }
        return code
    }
}
