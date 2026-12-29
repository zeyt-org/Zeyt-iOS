import CryptoKit
import Foundation
@preconcurrency import LocalAuthentication
import Security
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// This iPhone's or Mac's owner key (Core's OwnerKey): it lives in the Secure Enclave and signs only for the faces and fingerprints
/// enrolled when it was made. Two items of the Keychain for an account, on this device only:
///
/// - the key as the Secure Enclave wrapped it, with its public key and what the system says of the enrolled faces
///   (`evaluatedPolicyDomainState`), readable without asking;
/// - a probe closed as the key is. The system may tell the same faces otherwise after a big update, so then this one says
///   whether they really changed.
struct EnclaveOwnerKey: OwnerKey {
    private static let note = Brand.keychain("org.zeyt.keys.owner.v1")
    private static let probe = Brand.keychain("org.zeyt.keys.owner.probe.v1")
    private static var system: Int { ProcessInfo.processInfo.operatingSystemVersion.majorVersion }

    private struct Kept: Codable {
        let key, publicKey, faces: Data
        let system: Int
    }

    private static func query(_ service: String, _ account: String) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
                                    kSecAttrSynchronizable as String: false]
        // The Mac's other keychain, the login one, knows nothing of Touch ID.
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }
    @MainActor private static var unlocked: Bool {
        #if os(macOS)
        NSApplication.shared.isProtectedDataAvailable
        #else
        UIApplication.shared.isProtectedDataAvailable
        #endif
    }
    private static func access(_ flags: SecAccessControlCreateFlags) -> SecAccessControl? {
        SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, flags, nil)
    }
    /// nil: there is none. Throws when that is not known.
    private static func kept(_ account: String) throws -> Kept? {
        var item: CFTypeRef?
        let query = Self.query(Self.note, account).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainLocked() }
        return try PropertyListDecoder().decode(Kept.self, from: data)
    }

    @MainActor func state(_ account: String) -> OwnerKeyState {
        // The simulator opens such a key without asking anybody.
        #if targetEnvironment(simulator)
        return .unknown
        #else
        guard Self.unlocked else { return .unknown }
        let kept: Kept?
        do { kept = try Self.kept(account) } catch { return .unknown }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            switch error?.code {
            case LAError.Code.biometryNotEnrolled.rawValue, LAError.Code.passcodeNotSet.rawValue: return .noBiometry
            // The Mac says the same without a sensor, with its lid closed and with the keyboard that has one away: nothing sure.
            // A Mac that never sent a key is asked for the password.
            #if os(iOS)
            // A phone that has no sensor. With one, the app may only have been refused Face ID in Settings.
            case LAError.Code.biometryNotAvailable.rawValue where kept == nil && context.biometryType == .none: return .noBiometry
            #endif
            default: return .unknown
            }
        }
        guard let faces = context.evaluatedPolicyDomainState else { return .unknown }
        guard let kept else { return .changed }
        if kept.faces == faces { return .ready(kept.publicKey) }
        if kept.system == Self.system { return .changed }
        switch Self.probed(account) {
        case true?: return .ready(kept.publicKey)
        case false?: return .changed
        case nil: return .unknown
        }
        #endif
    }
    /// Whether the probe would still open to a face enrolled now; nil: not known.
    private static func probed(_ account: String) -> Bool? {
        let context = LAContext()
        context.interactionNotAllowed = true
        let query = Self.query(Self.probe, account).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
                                                   kSecUseAuthenticationContext as String: context]) { $1 }
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        // One that is there answers that it has to ask.
        case errSecInteractionNotAllowed: return true
        case errSecItemNotFound, errSecAuthFailed: return false
        default: return nil
        }
    }

    @MainActor func make(_ account: String) throws -> Data {
        let context = LAContext()
        guard Self.unlocked, context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
              let faces = context.evaluatedPolicyDomainState, let closed = Self.access([.privateKeyUsage, .biometryCurrentSet]),
              let probeClosed = Self.access(.biometryCurrentSet) else { throw KeychainLocked() }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: closed)
        let publicKey = key.publicKey.x963Representation
        let kept = try PropertyListEncoder().encode(Kept(key: key.dataRepresentation, publicKey: publicKey, faces: faces, system: Self.system))
        clear(account)
        let probed = SecItemAdd(Self.query(Self.probe, account).merging([
            kSecValueData as String: Data([1]), kSecAttrAccessControl as String: probeClosed,
        ]) { $1 } as CFDictionary, nil)
        guard probed == errSecSuccess else { throw KeychainLocked() }
        let saved = SecItemAdd(Self.query(Self.note, account).merging([
            kSecValueData as String: kept, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 } as CFDictionary, nil)
        guard saved == errSecSuccess else { throw KeychainLocked() }
        return publicKey
    }

    /// The system's prompt, then the signature it allows.
    @MainActor func sign(_ message: Data, _ account: String, reason: String) async -> OwnerSignature {
        guard let kept = try? Self.kept(account) else { return .failed }
        let context = LAContext()
        // No «Enter Passcode»: the key would not sign after it.
        context.localizedFallbackTitle = ""
        do { _ = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) } catch {
            switch (error as? LAError)?.code {
            case .userCancel?, .systemCancel?, .appCancel?: return .cancelled
            default: return .failed
            }
        }
        // Should the system ask again after all, it waits for the person: not on the main thread.
        return await withCheckedContinuation { (answer: CheckedContinuation<OwnerSignature, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: kept.key, authenticationContext: context)
                    answer.resume(returning: .signed(try key.signature(for: message).derRepresentation))
                } catch {
                    // Made for other faces than the one that passed.
                    answer.resume(returning: .failed)
                }
            }
        }
    }

    func clear(_ account: String) {
        SecItemDelete(Self.query(Self.note, account) as CFDictionary)
        SecItemDelete(Self.query(Self.probe, account) as CFDictionary)
    }
}
