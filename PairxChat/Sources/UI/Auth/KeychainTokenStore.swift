import Foundation
import Security

/// The phone has not been unlocked since it started: the keychain keeps the refresh token closed until it is. Not a
/// failed sign-in, and not a reason to forget the session: it is read again once the phone is unlocked (AppSession).
struct KeychainLocked: Error {}

/// The refresh token in the keychain: this device only, never synchronised, readable after the first unlock since the phone
/// started: a call answered on a locked phone wakes the app, which has to sign in to take it. It was readable only while unlocked before; such an item moves over on its first read.
/// A new item, not the one React Native wrote: the first native launch asks for a fresh sign-in.
struct KeychainTokenStore: AuthTokenStore {
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "org.example.zeyt.session", kSecAttrAccount as String: "refresh.v1"]
    private static let accessible = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    func get() async throws -> String? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(Self.query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        if status == errSecInteractionNotAllowed { throw KeychainLocked() }
        guard status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8) else { throw Self.failure(status) }
        // Read, so the phone is unlocked now: an item saved readable only while unlocked becomes readable after the first unlock.
        // A failure leaves it as it was, to move over on the next read.
        _ = SecItemUpdate(Self.query as CFDictionary, [kSecAttrAccessible as String: Self.accessible] as CFDictionary)
        return value
    }
    func set(_ value: String) async throws {
        let data = Data(value.utf8)
        var status = SecItemUpdate(Self.query as CFDictionary, [kSecValueData as String: data, kSecAttrAccessible as String: Self.accessible] as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(Self.query.merging([kSecValueData as String: data, kSecAttrAccessible as String: Self.accessible]) { $1 } as CFDictionary, nil)
        }
        if status == errSecInteractionNotAllowed { throw KeychainLocked() }
        guard status == errSecSuccess else { throw Self.failure(status) }
    }
    func clear() async throws {
        let status = SecItemDelete(Self.query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.failure(status) }
    }
    private static func failure(_ status: OSStatus) -> ApiError { ApiError(message: Strings.Error.keychain(status), status: 0) }
}

/// Whose session it is, beside its token and as closed as it (AuthClient writes it): the chats open at once at launch.
/// Nil also before the phone's first unlock since it started, when neither can be read.
struct KeychainUserStore: AuthUserStore {
    private struct Kept: Codable { let id, name: String }
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "org.example.zeyt.session", kSecAttrAccount as String: "user.v1"]
    func get() -> AuthUser? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(Self.query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data, let kept = try? JSONDecoder().decode(Kept.self, from: data), !kept.id.isEmpty else { return nil }
        return AuthUser(id: kept.id, fullName: kept.name)
    }
    func set(_ user: AuthUser?) {
        guard let user, let data = try? JSONEncoder().encode(Kept(id: user.id, name: user.fullName)) else { SecItemDelete(Self.query as CFDictionary); return }
        let value: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(Self.query as CFDictionary, value as CFDictionary) == errSecItemNotFound { SecItemAdd(Self.query.merging(value) { $1 } as CFDictionary, nil) }
    }
}

/// A seven-day sign-in without another device (SignInFlow): its link and the secret that asks about it stay in the
/// keychain of this device only, so the app opened on the day signs in.
enum KeychainSignInWait {
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "org.example.zeyt.sign-in-wait",
                                               kSecAttrAccount as String: "wait.v1"]
    static func load() -> SignInWaiting? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(SignInWaiting.self, from: data)
    }
    static func save(_ waiting: SignInWaiting?) {
        SecItemDelete(query as CFDictionary)
        guard let waiting, let data = try? JSONEncoder().encode(waiting) else { return }
        SecItemAdd(query.merging([kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
    }
}

/// The account opened last on this phone (Core's AccountSwitch), beside the session: this device only, never in a backup.
/// Read as nil when it cannot be read — then nothing is erased, the safe way.
enum KeychainLastAccount {
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "org.example.zeyt.session", kSecAttrAccount as String: "last-account.v1"]
    static func get() -> String? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func set(_ account: String) {
        let data = Data(account.utf8)
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging([kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        }
    }
}
