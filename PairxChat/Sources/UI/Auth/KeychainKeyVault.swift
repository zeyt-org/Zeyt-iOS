import Foundation
import Security

/// This device's end-to-end encryption keys (AccountKeys) in the keychain, one item per account:
/// this device only, never in a backup or iCloud Keychain, readable after the first unlock since the phone started — a call
/// or message on a locked phone needs them, as it needs the refresh token (KeychainTokenStore).
struct KeychainKeyVault: KeyVault {
    private static let service = Brand.keychain("org.zeyt.keys.device.v1")
    private static let accessible = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }
    func load(_ account: String) throws -> AccountKeys? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(Self.query(account).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        if status == errSecInteractionNotAllowed { throw KeychainLocked() }
        guard status == errSecSuccess, let data = item as? Data else { throw Self.failure(status) }
        return try AccountKeys.decode(data)
    }
    func save(_ keys: AccountKeys) throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(keys)
        let query = Self.query(keys.accountID)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data, kSecAttrAccessible as String: Self.accessible] as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging([kSecValueData as String: data, kSecAttrAccessible as String: Self.accessible]) { $1 } as CFDictionary, nil)
        }
        if status == errSecInteractionNotAllowed { throw KeychainLocked() }
        guard status == errSecSuccess else { throw Self.failure(status) }
    }
    func clear(_ account: String) throws {
        let status = SecItemDelete(Self.query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.failure(status) }
    }
    /// The accounts with keys here: the Keychain's items of this service (AccountSwitch.admit). Throws when they
    /// cannot be read: that is not the same as none.
    static func accounts() throws -> [String] {
        var items: CFTypeRef?
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true]
        let status = SecItemCopyMatching(query as CFDictionary, &items)
        if status == errSecItemNotFound { return [] }
        if status == errSecInteractionNotAllowed { throw KeychainLocked() }
        guard status == errSecSuccess, let list = items as? [[String: Any]] else { throw failure(status) }
        return list.compactMap { $0[kSecAttrAccount as String] as? String }
    }
    private static func failure(_ status: OSStatus) -> ApiError { ApiError(message: Strings.Error.keychain(status), status: 0) }
}
