import Foundation
@preconcurrency import LocalAuthentication
import Security
import UIKit

/// The mark by which this iPhone knows its owner when it comes back by its own key (Core's ReturnMarker). Two items of the Keychain for an account, on this device only:
///
/// - the mark itself, which the system opens only to the faces and fingerprints enrolled when it was made: another one
///   enrolled, or the phone's passcode turned off, and it is gone. The passcode never opens it, unlike `OwnerCheck`;
/// - the device it was made for, readable without asking. It stays when the mark is gone, also over an installation of the
///   app, so a mark that the system destroyed is never made again for the same device.
struct KeychainReturnMarker: ReturnMarker {
    private static let mark = Brand.keychain("org.zeyt.keys.return.mark.v1")
    private static let note = Brand.keychain("org.zeyt.keys.return.tried.v1")

    private static func query(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }

    func tried(_ account: String) throws -> Data? {
        var item: CFTypeRef?
        let query = Self.query(Self.note, account).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainLocked() }
        return data
    }

    @MainActor func make(_ account: String, for device: Data) throws {
        // The mark is made only on an unlocked phone. Neither that nor too many wrong faces is a reason to go without one.
        guard UIApplication.shared.isProtectedDataAvailable else { throw KeychainLocked() }
        if Self.lockedOut { throw KeychainLocked() }
        let biometric = LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)

        // Noted first: an app that ends right here goes without a mark rather than makes one later, for whoever holds the phone.
        SecItemDelete(Self.query(Self.note, account) as CFDictionary)
        let noted = SecItemAdd(Self.query(Self.note, account).merging([
            kSecValueData as String: device, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]) { $1 } as CFDictionary, nil)
        guard noted == errSecSuccess else { throw KeychainLocked() }
        SecItemDelete(Self.query(Self.mark, account) as CFDictionary)
        guard biometric, let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil) else { return }
        let made = SecItemAdd(Self.query(Self.mark, account).merging([
            kSecValueData as String: device, kSecAttrAccessControl as String: access,
        ]) { $1 } as CFDictionary, nil)
        // Locked in this very moment: there never was a mark, so it may be made at another time.
        if made == errSecInteractionNotAllowed {
            SecItemDelete(Self.query(Self.note, account) as CFDictionary)
            throw KeychainLocked()
        }
    }

    /// Too many wrong faces: the system asks for no more of them until the phone's passcode is typed.
    private static var lockedOut: Bool {
        var error: NSError?
        return !LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) && error?.code == LAError.Code.biometryLockout.rawValue
    }

    func exists(_ account: String) -> Bool {
        // The simulator opens such an item without asking anybody.
        #if targetEnvironment(simulator)
        return false
        #else
        let context = LAContext()
        context.interactionNotAllowed = true
        let query = Self.query(Self.mark, account).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
                                                            kSecUseAuthenticationContext as String: context]) { $1 }
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        // One that is there answers that it has to ask.
        case errSecInteractionNotAllowed: return true
        // It would not open now: either only for a while, or to nobody any more.
        case errSecAuthFailed: return Self.lockedOut
        default: return false
        }
        #endif
    }

    /// Not while the app's own passcode is asked either: one question at a time. A push may have woken the app.
    @MainActor func ready() async -> Bool {
        while UIApplication.shared.applicationState != .active || AppLock.shared.locked {
            if Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return !Task.isCancelled
    }

    @MainActor func check(_ account: String, for device: Data, reason: String) async -> ReturnCheck {
        guard exists(account) else { return .gone }
        let context = LAContext()
        context.localizedReason = reason
        // No «Enter Passcode»: the item would not open to it.
        context.localizedFallbackTitle = ""
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (answer: CheckedContinuation<ReturnCheck, Never>) in
                // The read waits for the person, so not on the main thread.
                DispatchQueue.global(qos: .userInitiated).async {
                    let query = Self.query(Self.mark, account).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne,
                                                                        kSecUseAuthenticationContext as String: context]) { $1 }
                    var item: CFTypeRef?
                    let status = SecItemCopyMatching(query as CFDictionary, &item)
                    switch status {
                    case errSecSuccess: answer.resume(returning: item as? Data == device ? .passed : .gone)
                    case errSecUserCanceled: answer.resume(returning: .cancelled)
                    case errSecItemNotFound: answer.resume(returning: .gone)
                    // Another face, or too many of them.
                    default: answer.resume(returning: .failed)
                    }
                }
            }
        } onCancel: {
            context.invalidate()
        }
    }

    func clear(_ account: String) {
        SecItemDelete(Self.query(Self.mark, account) as CFDictionary)
        SecItemDelete(Self.query(Self.note, account) as CFDictionary)
    }
}
