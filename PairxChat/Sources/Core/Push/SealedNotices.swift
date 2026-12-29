import Foundation
import Security
import SwiftProtobuf
import ZeytCrypto

/// What opens the notifications of one protected chat: the notice keys
/// of the ring versions a new message may still come with (libzeyt gives only those: the ones made since a device was
/// last removed, so a removed device's notice opens nothing), and whose messages they are. A notice key opens the
/// texts of notifications and nothing of the history; the chat's ring and the device's database stay with the app.
///
/// One Keychain item per chat, replaced whole. `format` is this record's: a build reads only the formats it knows, so
/// the record can change (more authors for a group chat, say) without an older extension misreading it.
public struct SealedNoticeGroup: Codable, Equatable, Sendable {
    public static let format = 1
    public var format = SealedNoticeGroup.format
    /// The other person of the chat: only they write notifications to this account.
    public var author: String
    /// The account keys this device trusts for them.
    public var authorKeys: [Data]
    public struct Key: Codable, Equatable, Sendable {
        public var version: UInt32
        public var key: Data
        public init(version: UInt32, key: Data) { self.version = version; self.key = key }
    }
    public struct Revoked: Codable, Equatable, Sendable {
        public var deviceId: Data
        public var revokedAt: UInt64
        public init(deviceId: Data, revokedAt: UInt64) { self.deviceId = deviceId; self.revokedAt = revokedAt }
    }
    public var keys: [Key]
    /// Revoked devices of `author` known to the app, checked inside `recordNoticeOpen` against the signing device
    /// certified inside the decrypted notice block.
    public var revoked: [Revoked]
    public init(author: String, authorKeys: [Data], keys: [Key], revoked: [Revoked] = []) {
        self.author = author; self.authorKeys = authorKeys; self.keys = keys; self.revoked = revoked
    }
    private enum CodingKeys: String, CodingKey { case format, author, authorKeys, keys, revoked }
    public init(from decoder: Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decode(Int.self, forKey: .format)
        author = try c.decode(String.self, forKey: .author)
        authorKeys = try c.decode([Data].self, forKey: .authorKeys)
        keys = try c.decode([Key].self, forKey: .keys)
        revoked = try c.decodeIfPresent([Revoked].self, forKey: .revoked) ?? []
    }
}

/// Where the app leaves the notice keys for its notification extension.
public protocol SealedNoticeStore: Sendable {
    func load(group: Data) -> SealedNoticeGroup?
    func save(group: Data, _ value: SealedNoticeGroup)
    func remove(group: Data)
    func removeAll()
}

public final class MemorySealedNoticeStore: SealedNoticeStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Data: SealedNoticeGroup] = [:]
    public init() {}
    public func load(group: Data) -> SealedNoticeGroup? { lock.withLock { items[group] } }
    public func save(group: Data, _ value: SealedNoticeGroup) { lock.withLock { items[group] = value } }
    public func remove(group: Data) { lock.withLock { items[group] = nil } }
    public func removeAll() { lock.withLock { items = [:] } }
}

/// The Keychain group the app and its notification extension share (`ChatPushKey.accessGroup`): readable after the
/// first unlock — a push comes while the phone is locked — and never leaving this phone or entering a backup.
public struct KeychainSealedNoticeStore: SealedNoticeStore {
    private static let service = Brand.keychain("org.example.zeyt.notice-keys")
    public init() {}
    private func query(_ group: Data?) -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service]
        if let group { query[kSecAttrAccount as String] = group.base64EncodedString() }
        if let accessGroup = ChatPushKey.accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }
    public func load(group: Data) -> SealedNoticeGroup? {
        var read = query(group); read[kSecReturnData as String] = true; read[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(read as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        guard let value = try? JSONDecoder().decode(SealedNoticeGroup.self, from: data), value.format == SealedNoticeGroup.format else { return nil }
        return value
    }
    public func remove(group: Data) { SecItemDelete(query(group) as CFDictionary) }
    public func save(group: Data, _ value: SealedNoticeGroup) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        let status = SecItemUpdate(query(group) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return }
        var add = query(group); add[kSecValueData as String] = data; add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
    public func removeAll() { SecItemDelete(query(nil) as CFDictionary) }
}

public enum SealedNotices {
    /// Maximum age and future skew accepted for a push notice (`sent_at`), and replay window size.
    private static let maxAge: UInt64 = 86_400
    private static let maxFuture: UInt64 = 600
    private static let seenCap = 256
    private static let seenLock = NSLock()
    private static var seenOrder: [String] = []
    private static var seenSet: Set<String> = []

    /// Extracts the ring version from a `zeyt-content` block header (`[format=1, version: u32 BE]`).
    private static func blockRingVersion(_ block: Data) -> UInt32? {
        guard block.count >= 5, block[block.startIndex] == 1 else { return nil }
        let b0 = UInt32(block[block.index(block.startIndex, offsetBy: 1)])
        let b1 = UInt32(block[block.index(block.startIndex, offsetBy: 2)])
        let b2 = UInt32(block[block.index(block.startIndex, offsetBy: 3)])
        let b3 = UInt32(block[block.index(block.startIndex, offsetBy: 4)])
        return (b0 << 24) | (b1 << 16) | (b2 << 8) | b3
    }

    private static func isFresh(_ timestamp: UInt64, now: UInt64) -> Bool {
        if timestamp > now + maxFuture { return false }
        if now > maxAge && timestamp < now - maxAge { return false }
        return true
    }

    public static func markDelivered(group: String, entry: String) -> Bool {
        let key = group + "|" + entry
        return seenLock.withLock {
            if seenSet.contains(key) { return false }
            seenSet.insert(key)
            seenOrder.append(key)
            if seenOrder.count > seenCap {
                let oldest = seenOrder.removeFirst()
                seenSet.remove(oldest)
            }
            return true
        }
    }

    /// The text of a protected chat's push (`e2ee_group`, `e2ee_entry`, `e2ee_notice`), opened with the notice key the
    /// app left and checked to be its author's (libzeyt). nil when it cannot be: the notification keeps «Новое сообщение».
    public static func text(_ data: [String: String], store: SealedNoticeStore) -> String? {
        guard let group = data["e2ee_group"].flatMap({ Data(base64Encoded: $0) }), let entry = data["e2ee_entry"], !entry.isEmpty,
              let block = data["e2ee_notice"].flatMap({ Data(base64Encoded: $0) }), let chat = data["conversation_id"].flatMap(Int64.init),
              let blockVersion = blockRingVersion(block),
              let kept = store.load(group: group) else { return nil }
        // The server names the author; in this chat it can only be the other person.
        if let named = data["sender_account"], named != kept.author { return nil }
        let now = UInt64(max(0, Date().timeIntervalSince1970))
        let at = data["sent_at"].flatMap(UInt64.init) ?? now
        guard let key = kept.keys.first(where: { $0.version == blockVersion }) else { return nil }
        let revoked = kept.revoked.map { RevokedDeviceValue(deviceId: $0.deviceId, revokedAt: $0.revokedAt) }
        guard let opened = try? recordNoticeOpen(noticeKey: key.key, expectedRingVersion: key.version, groupId: group, conversationId: chat,
                                                 entryId: Data(entry.utf8), author: kept.author, accountKeys: kept.authorKeys,
                                                 revokedDevices: revoked, recordedAt: at, block: block) else { return nil }
        guard let read = try? Zeyt_Content_V1_ZeytContent(serializedBytes: opened.content), read.hasNotice else { return nil }
        if read.sentAt > 0, !isFresh(read.sentAt / 1000, now: now) { return nil }
        let text = read.notice.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : String(text.prefix(200))
    }
}
