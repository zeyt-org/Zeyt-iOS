import FileProvider
import Foundation
import Security

/// What Zeyt and its File Provider extension share for «Файлы»: the domain in Finder, the
/// folder of the extension's state in the group container, and — in the keychain of that group, never in a file — who
/// this Mac is in the storage and the refresh secret of the extension's own session (`POST /auth/companion`).
enum FilesShared {
    /// The app group of this build (Info.plist `ZeytFilesGroup`): the app's, or a copy for checks' own.
    static let group = (Bundle.main.object(forInfoDictionaryKey: "ZeytFilesGroup") as? String) ?? "group.org.example.zeyt"
    /// The keychain group the app and the extension share (Info.plist `ZeytFilesKeychain`, entitlement
    /// `keychain-access-groups`): the items of «Файлы» live there, apart from the app's own.
    static let keychainGroup = (Bundle.main.object(forInfoDictionaryKey: "ZeytFilesKeychain") as? String) ?? "group.org.example.zeyt.shared"
    /// «Zeyt Drive» in Finder and in iOS «Файлы» (the service's name outside the app; inside it is «Файлы»). The system
    /// keeps the name it was added with: a place turned on before keeps «Zeyt» until it is turned on again, and the
    /// identifier "zeyt" never changes, so nothing is moved or lost.
    /// The service's name, the place's in Finder and the root's in the app's lists («Zeyt Drive · сегодня»); a brand, not
    /// translated.
    static let name = "Zeyt Drive"
    static let domain: NSFileProviderDomain = {
        let instance = (Bundle.main.object(forInfoDictionaryKey: "ZeytInstance") as? String) ?? ""
        return NSFileProviderDomain(identifier: NSFileProviderDomainIdentifier("zeyt"), displayName: instance.isEmpty ? name : "\(name) \(instance)")
    }()

    /// The extension's own folder: the Rust part marks it and keeps its state there.
    /// Where earlier versions are written to be looked at or copied, apart from the storage's own state. Emptied when
    /// Zeyt's «Файлы» open and after each use.
    static func versions() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("Versions", isDirectory: true)
    }

    static func space() throws -> String {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw CocoaError(.fileNoSuchFile)
        }
        return url.appendingPathComponent("Files").path
    }

    /// Who this Mac is in the storage and where the services are. Hex, as the bridge takes it.
    struct Config: Codable, Equatable {
        /// The mobile API root (`…/api/mobile/v2`) for the session's refresh.
        var accounts: String
        /// The origin of the drive service (`/drive/v1` is added by the bridge).
        var drive: String
        var account: String
        var accountKey: String
        var deviceSeed: String
        var deviceID: String
        /// Seals this Mac's own state of the storage on the disk: the extension's database and key cache.
        var storageKey: String
        /// The account key's seed until this Mac is in the storage: it signs this Mac's record. Gone after.
        var accountSeed: String?
    }

    static func config() -> Config? {
        read("config").flatMap { try? JSONDecoder().decode(Config.self, from: $0) }
    }
    @discardableResult static func save(_ config: Config) -> Bool {
        guard let data = try? JSONEncoder().encode(config) else { return false }
        return write("config", data)
    }
    /// The app has registered this Mac's File Provider push with the server (Sources/Files/FilesPush.swift): news of the
    /// storage comes by push, and the extension asks the server every 5 minutes instead of every 2 seconds. A mark in
    /// the group container; gone with «Файлы» and whenever the registration is not confirmed.
    /// This device was removed from the storage (`device_removed`): the extension erased what
    /// «Файлы» kept here, and the app says so until they turn on again as a new device — to the account it was of only
    /// (`removedAccount`), never to another one signed in later. `clear` leaves it.
    static func wasRemoved() -> Bool {
        mark("removed").map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }
    /// This device left the storage by the person's choice («Отключить файлы»: `leave`, through the extension's service):
    /// the server says `device_removed` from then on, and the extension only lets the storage go — no removal's mark,
    /// nothing erased, the unsent files kept. Written before `leave` is sent, with the device it was for; it outlives the
    /// extension's process and `clear()` (the app clears the keys while the extension may still be asking), and counts no
    /// more once «Файлы» are turned on again here as another device.
    static func leftByChoice() -> Bool {
        guard let url = mark("left"), let device = try? String(contentsOf: url, encoding: .utf8) else { return false }
        guard let now = config()?.deviceID else { return true }
        return now == device
    }
    /// `device`: this device's id in the storage (Config.deviceID); nil takes the mark away.
    static func setLeft(_ device: String?) {
        guard let url = mark("left") else { return }
        if let device { try? Data(device.utf8).write(to: url, options: .atomic) } else { try? FileManager.default.removeItem(at: url) }
    }

    /// The account whose storage this device was removed from; nil when it was not.
    static func removedAccount() -> String? {
        mark("removed").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }
    /// `account`: the storage's account at the removal; nil takes the mark away.
    static func setRemoved(_ account: String?) {
        guard let url = mark("removed") else { return }
        if let account { FileManager.default.createFile(atPath: url.path, contents: Data(account.utf8)) } else { try? FileManager.default.removeItem(at: url) }
    }

    /// A text with its short words (one or two letters: «и», «в», «на») kept with the next one by a no-break space, as
    /// Russian typography wants: no «и» or «В» left hanging at the end of a line. For showing only; the catalog stays as
    /// it is.
    static func keepingShortWords(_ text: String) -> String {
        var out = "", word = ""
        for character in text {
            guard character == " " else { word.append(character); continue }
            let short = !word.isEmpty && word.count <= 2 && word.allSatisfy(\.isLetter)
            out += word + (short ? "\u{00A0}" : " ")
            word = ""
        }
        return out + word
    }

    static func pushOn() -> Bool {
        mark("push-on").map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }
    static func setPushOn(_ on: Bool) {
        guard let url = mark("push-on") else { return }
        if on { FileManager.default.createFile(atPath: url.path, contents: Data()) } else { try? FileManager.default.removeItem(at: url) }
    }
    /// The extension's own session (`sid` of its access token): the app names it when it registers the push, so the
    /// changes this Mac makes do not wake it. Not a secret: an id, as in «Устройства».
    static func filesSession() -> String? {
        mark("files-session").flatMap { try? String(contentsOf: $0, encoding: .utf8) }.flatMap { $0.isEmpty ? nil : $0 }
    }
    static func saveFilesSession(_ session: String) {
        guard let url = mark("files-session"), filesSession() != session else { return }
        try? Data(session.utf8).write(to: url, options: .atomic)
    }
    /// «Доступно без сети» on the Mac: the File Provider identifiers the person keeps on this Mac. The
    /// extension gives them the policy that downloads them and keeps them (what is inside a kept folder inherits it).
    /// Written by the app, read by the extension; a mark in the group container, gone with «Файлы».
    static func kept() -> Set<String> {
        guard let url = mark("kept"), let data = try? Data(contentsOf: url), let ids = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return Set(ids)
    }
    static func saveKept(_ ids: Set<String>) {
        guard let url = mark("kept") else { return }
        if ids.isEmpty { try? FileManager.default.removeItem(at: url) } else { try? JSONEncoder().encode(ids.sorted()).write(to: url, options: .atomic) }
    }
    private static func mark(_ name: String) -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent(name)
    }

    static func refreshSecret() -> String? { read("refresh").flatMap { String(data: $0, encoding: .utf8) } }
    @discardableResult static func saveRefresh(_ secret: String) -> Bool { write("refresh", Data(secret.utf8)) }
    /// The gate's secret (FilesGateProtocol): 32 bytes from SecRandomCopyBytes, made by the app when missing, read by the
    /// extension; this device only, never synced. A new one after «Файлы» are turned off and after signing out (clear).
    static func gateSecret(create: Bool) -> Data? {
        if let found = read("gate"), found.count == 32 { return found }
        guard create else { return nil }
        var bytes = Data(count: 32)
        guard bytes.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }) == errSecSuccess,
              write("gate", bytes) else { return nil }
        return bytes
    }
    /// Equal secrets, compared in the same time whatever they hold.
    static func sameSecret(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// The extension's session is ended at the server before «Файлы» here are let go for another account (FilesGate): it
    /// is written down first (FilesEnding: its refresh secret, address and time — a keychain item `clear` leaves) and sent
    /// to `/auth/logout`, as «Отключить файлы» does. Without the network it stays written down and goes at the next
    /// chance (`finishEnding`, from the extension's timer and from the app's next connection), for 30 days at most;
    /// everything else here is cleared at once all the same. Run before `clear`.
    static func endSession() async {
        await endSession(secret: refreshSecret(), base: config()?.accounts)
    }
    /// The session of this secret, whatever the keychain holds now (the extension's erase and letting go end the one they
    /// began with, never one turned on since).
    static func endSession(secret: String?, base: String?) async {
        if let secret, let base, let data = try? JSONEncoder().encode(FilesEnding(secret: secret, base: base, at: Date())) {
            _ = write("ending", data)
        }
        await finishEnding()
    }

    /// One try of a session written down by `endSession` (FilesEnding.attempt): the item goes once the server ended it,
    /// does not know it, or it is too old; it stays otherwise.
    static func finishEnding() async {
        guard let data = read("ending") else { return }
        guard let ending = try? JSONDecoder().decode(FilesEnding.self, from: data) else {
            SecItemDelete(query("ending") as CFDictionary)
            return
        }
        let next = await FilesEnding.attempt(ending, now: Date()) { request in
            (try? await URLSession.shared.data(for: request)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
        }
        if next == .done { SecItemDelete(query("ending") as CFDictionary) }
    }

    /// Everything of «Файлы» on this Mac in the keychain goes.
    static func clear() {
        for name in ["config", "refresh", "gate"] { SecItemDelete(query(name) as CFDictionary) }
        for name in ["push-on", "files-session", "kept"] { if let url = mark(name) { try? FileManager.default.removeItem(at: url) } }
        // Earlier versions written out decrypted for Quick Look: they are the account's files and leave with it.
        if let versions = versions() { try? FileManager.default.removeItem(at: versions) }
        // The extension's long sync anchors (Anchors): they name the account's shares and leave with it.
        if let space = try? space() {
            try? FileManager.default.removeItem(atPath: space + "/anchors")
            // What this device put in the Trash (FilesTrash.swift): the account's too.
            try? FileManager.default.removeItem(atPath: space + "/trash.json")
        }
    }

    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "org.zeyt.mac.files" + (group.hasSuffix(".dev") ? ".dev" : ""), kSecAttrAccount as String: name,
         kSecAttrAccessGroup as String: keychainGroup, kSecUseDataProtectionKeychain as String: true]
    }
    private static func read(_ name: String) -> Data? {
        var q = query(name)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
    private static func write(_ name: String, _ data: Data) -> Bool {
        let update = [kSecValueData as String: data] as CFDictionary
        if SecItemUpdate(query(name) as CFDictionary, update) == errSecSuccess { return true }
        var add = query(name)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
