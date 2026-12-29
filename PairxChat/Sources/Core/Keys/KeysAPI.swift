import Foundation

/// The key directory of the accounts service (`/keys/…`;). Bytes travel as base64, link ids as lowercase hex. The service relays and stores; what it
/// hands back is checked again here (certificates against the pinned account key, grants against the QR).
struct KeysAPI: Sendable {
    /// method, path, JSON body (nil for GET and DELETE).
    typealias Send = @MainActor @Sendable (_ method: String, _ path: String, _ body: Data?) async throws -> Data

    struct AccountKey: Equatable, Sendable { let version: UInt32; let publicKey: Data }
    struct Device: Equatable, Sendable {
        let id: Data; let cert: Data; let kind: String; let createdAt: Date
        /// In use in the last week, so it can approve a sign-in (the server's code approval.rs `approvers`). Told for the
        /// own account only; true when the service does not say.
        var recent = true
    }
    struct Revoked: Equatable, Sendable { let id: Data; let revokedAt: Date; let reason: String?; let revocation: Data?
        /// This phone may come back by its own key (`returnDevice`). Told to the own account only; false when the service does
        /// not say.
        var mayReturn = false
    }
    /// What the waiting session told at sign-in, for «Войти на iPhone 17, Алматы?».
    struct LinkDevice: Equatable, Sendable {
        var platform, name, osVersion, city, countryCode: String?
        var signedInAt: Date?
        /// A sign-in: `qr` or `password`; nil for a device linking
        /// after it signed in.
        var method: String? = nil
        /// The new device is in another city than this one: a red mark on the screen.
        var cityMismatch = false
        /// A sign-in after the password whose device types a code: «Одобрить» shows 6 digits instead of a camera.
        var code = false
    }
    /// `requiredByFiles`: «Файлы» are on, so the code is replaced, never deleted.
    struct BackupStatus: Equatable, Sendable { let exists: Bool; let version: UInt32?; var requiredByFiles = false }
    enum Side: String, Sendable { case approver, new }
    /// A passkey of the account; `id` is the service's.
    struct Passkey: Equatable, Sendable, Identifiable { let id: String; let name: String; let createdAt: Date; let lastUsedAt: Date? }
    /// `available`: the service does passkeys at all.
    struct Passkeys: Equatable, Sendable { var available: Bool; var rpID: String; var passkeys: [Passkey] }
    /// What the system needs to create a passkey: the service's challenge, the domain and who the account is.
    struct PasskeyChallenge: Equatable, Sendable {
        let challenge: Data
        let rpID: String
        let userID: Data
        let userName, displayName: String
        /// Passkeys the account has: the system does not make a second one in the same place.
        let exclude: [Data]
    }

    let send: Send

    // MARK: Account key

    /// nil only when the service says so with `null` in both fields for this very account. A reply that lacks them, or is
    /// of another account, is a broken answer, never «no key»: a device must not take it for a reason to start over.
    func accountKey(_ account: String) async throws -> AccountKey? {
        let object = try await get("/keys/account?account_id=\(Self.query(account))")
        guard object["account_id"] as? String == account else { throw Self.bad }
        return try Self.key(object)
    }
    /// A key, or nil for explicit nulls in both fields; anything else is a broken answer.
    private static func key(_ object: [String: Any]) throws -> AccountKey? {
        if object["version"] is NSNull, object["public_key"] is NSNull { return nil }
        guard let version = uint(object["version"]), let key = bytes(object["public_key"]) else { throw bad }
        return AccountKey(version: version, publicKey: key)
    }
    /// The account's first key, with this device's certificate signed by it.
    func createAccount(cert: Data) async throws { _ = try await post("/keys/account", ["cert": cert.base64EncodedString()]) }
    /// A new account key: the password now, the letter's code in `replaceConfirm`.
    func replaceStart(password: String) async throws -> String {
        guard let state = try await post("/keys/account/replace/start", ["password": password])["state"] as? String else { throw Self.bad }
        return state
    }
    /// The key now, or — without a confirmed device, once the service asks for that — in 7 days, if nobody stops it.
    enum Replaced: Equatable, Sendable { case now(UInt32), waiting(PendingAction) }
    func replaceConfirm(state: String, code: String, cert: Data) async throws -> Replaced {
        let object = try await post("/keys/account/replace/confirm", ["state": state, "code": code, "cert": cert.base64EncodedString()])
        if let version = Self.uint(object["version"]) { return .now(version) }
        guard let waiting = PendingAction.one(object["pending"] as? [String: Any], kind: .accountKey) else { throw Self.bad }
        return .waiting(waiting)
    }
    /// Before a recovery code is replaced or deleted: `nil` when it may be now, or the hour that goes on (В2, as Apple's
    /// Stolen Device Protection asks). A service before the hour does not know the path: nothing waits there.
    func backupWait() async throws -> PendingAction? {
        let object: [String: Any]
        do { object = try await post("/keys/backup/wait", [:]) } catch let error as ApiError where error.status == 404 { return nil }
        if object["ready"] as? Bool == true { return nil }
        guard let wait = PendingAction.one(object["pending"] as? [String: Any], kind: .backup) else { throw Self.bad }
        return wait
    }
    /// The account's name and address.
    func accountInfo() async throws -> AccountInfo { try AccountInfo.decode(try await send("GET", "/account", nil)) }
    /// The account's waits (`/account/pending`).
    func pending() async throws -> [PendingAction] { try PendingAction.list(try await get("/account/pending")) }
    /// A new account key that keeps the history (`keys/account/replace/switch`): the new password and the backup under
    /// the new code come in with it. Of two requests the first one counts, so the answer says whether this one's
    /// password and backup are the account's now.
    func replaceSwitch(state: String, code: String, cert: Data, password: String, backup: Data?) async throws -> (version: UInt32, passwordSet: Bool, backupSet: Bool) {
        let object = try await post("/keys/account/replace/switch", ["state": state, "code": code, "cert": cert.base64EncodedString(), "password": password,
                                                                     "backup": backup?.base64EncodedString() ?? NSNull()])
        guard let version = Self.uint(object["version"]) else { throw Self.bad }
        return (version, object["password_set"] as? Bool ?? false, object["backup_set"] as? Bool ?? false)
    }
    /// Ends this session's replacement: what is still on its way changes nothing any more. The account's key after that.
    func replaceCancel() async throws -> AccountKey? {
        return try Self.key(try await post("/keys/account/replace/cancel", [:]))
    }

    // MARK: Devices

    func addDevice(cert: Data) async throws { _ = try await post("/keys/devices", ["cert": cert.base64EncodedString()]) }
    /// A phone disconnected with its session comes back in a new one; `previous` is the device it was.
    func returnDevice(cert: Data, previous: Data) async throws {
        _ = try await post("/keys/devices/return", ["cert": cert.base64EncodedString(), "previous": Self.hex(previous)])
    }
    func devices(_ account: String) async throws -> (active: [Device], revoked: [Revoked]) {
        let object = try await get("/keys/devices?account_id=\(Self.query(account))")
        // Both lists, of this account, every row whole: a missing device would set this one aside for nothing. Services
        // before the account id in this answer are still taken; once every one sends it, it is required.
        guard let devices = object["devices"] as? [[String: Any]], let revokedRows = object["revoked"] as? [[String: Any]] else { throw Self.bad }
        if let id = object["account_id"], id as? String != account { throw Self.bad }
        let active = try devices.map { item -> Device in
            guard let id = Self.hex(item["device_id"]), let cert = Self.bytes(item["cert"]) else { throw Self.bad }
            return Device(id: id, cert: cert, kind: item["kind"] as? String ?? "", createdAt: Self.date(item["created_at"]) ?? .distantPast,
                          recent: item["recent"] as? Bool ?? true)
        }
        let revoked = try revokedRows.map { item -> Revoked in
            guard let id = Self.hex(item["device_id"]) else { throw Self.bad }
            return Revoked(id: id, revokedAt: Self.date(item["revoked_at"]) ?? .distantPast, reason: item["reason"] as? String,
                           revocation: Self.bytes(item["revocation"]), mayReturn: item["may_return"] as? Bool ?? false)
        }
        return (active, revoked)
    }
    func revoke(_ revocation: Data) async throws { _ = try await post("/keys/devices/revoke", ["revocation": revocation.base64EncodedString()]) }

    /// This session's device proves its owner by this key from now on (OwnerProof.swift); nil: it has no face or fingerprint.
    func setOwnerKey(_ publicKey: Data?) async throws {
        _ = try await call("PUT", "/keys/devices/owner", ["public_key": publicKey?.base64EncodedString() ?? NSNull()])
    }

    // MARK: Key packages

    /// `replace`: this device's one-use packages of an earlier build go as these come. How many of these the service
    /// finds outdated itself: then this app is older than what groups require now, and has nothing to replace them with.
    @discardableResult
    func addPackages(_ packages: [Data], lastResort: Bool, replace: Bool = false) async throws -> Int {
        var body: [String: Any] = ["packages": packages.map { $0.base64EncodedString() }, "last_resort": lastResort]
        if replace { body["replace"] = true }
        return (try await post("/keys/packages", body)["outdated"] as? NSNumber)?.intValue ?? 0
    }
    /// The most accounts one claim, or one question who is ready, names.
    static let accountsAtOnce = 100
    /// One key package of each confirmed device of these accounts, with the account and the device it is of: whoever
    /// adds them to a group. The asker's own device is among its account's. `group`: only those a protected group chat
    /// takes; a service before that word gives whatever it has.
    func claimPackages(of accounts: [String], group: Bool = false) async throws -> [(account: String, device: Data, package: Data)] {
        var found: [(account: String, device: Data, package: Data)] = []
        for start in stride(from: 0, to: accounts.count, by: Self.accountsAtOnce) {
            var body: [String: Any] = ["account_ids": Array(accounts[start..<min(start + Self.accountsAtOnce, accounts.count)])]
            if group { body["purpose"] = "group" }
            let object = try await post("/keys/packages/claim", body)
            found += ((object["packages"] as? [[String: Any]]) ?? []).compactMap { row in
                guard let account = row["account_id"] as? String, let device = (row["device_id"] as? String).flatMap(Self.hex),
                      let package = Self.bytes(row["package"]) else { return nil }
                return (account, device, package)
            }
        }
        return found
    }
    /// Whether these accounts can be brought into a protected group chat now: the service's word for each (`ready`,
    /// `no_key`, `no_device`, `outdated`, `no_packages`). It uses up nobody's packages. nil: a service of before that
    /// question. An account it said nothing of is a broken answer, never «ready».
    func packagesReady(of accounts: [String]) async throws -> [String: String]? {
        var states: [String: String] = [:]
        for start in stride(from: 0, to: accounts.count, by: Self.accountsAtOnce) {
            let part = Array(accounts[start..<min(start + Self.accountsAtOnce, accounts.count)])
            let object: [String: Any]
            do { object = try await post("/keys/packages/ready", ["account_ids": part, "purpose": "group"]) }
            catch let error as ApiError where error.status == 404 { return nil }
            for row in object["accounts"] as? [[String: Any]] ?? [] {
                if let account = row["account_id"] as? String, let state = row["state"] as? String { states[account] = state }
            }
            guard part.allSatisfy({ states[$0] != nil }) else { throw Self.bad }
        }
        return states
    }
    /// `outdated`, `lastResortOutdated`: made by an earlier build of the app, so not every chat there is now takes them.
    func packageCount() async throws -> (count: Int, lastResort: Bool, outdated: Int, lastResortOutdated: Bool) {
        let object = try await get("/keys/packages/count")
        return ((object["count"] as? NSNumber)?.intValue ?? 0, object["last_resort"] as? Bool ?? false,
                (object["outdated"] as? NSNumber)?.intValue ?? 0, object["last_resort_outdated"] as? Bool ?? false)
    }

    // MARK: Recovery backup

    func backupStatus() async throws -> BackupStatus {
        let object = try await get("/keys/backup/status")
        return BackupStatus(exists: object["exists"] as? Bool ?? false, version: Self.uint(object["account_key_version"]),
                            requiredByFiles: object["required_by_files"] as? Bool ?? false)
    }
    func putBackup(_ backup: Data, version: UInt32) async throws {
        _ = try await call("PUT", "/keys/backup", ["backup": backup.base64EncodedString(), "account_key_version": version])
    }
    func backup() async throws -> (backup: Data, version: UInt32) {
        let object = try await get("/keys/backup")
        guard let backup = Self.bytes(object["backup"]), let version = Self.uint(object["account_key_version"]) else { throw Self.bad }
        return (backup, version)
    }
    func deleteBackup() async throws { _ = try await call("DELETE", "/keys/backup", nil) }

    // MARK: Passkeys

    func passkeys() async throws -> Passkeys {
        let object = try await get("/keys/passkeys")
        guard let available = object["available"] as? Bool else { throw Self.bad }
        let rows = object["passkeys"] as? [[String: Any]] ?? []
        return Passkeys(available: available, rpID: object["rp_id"] as? String ?? "", passkeys: try rows.map { row in
            guard let id = row["id"] as? String, !id.isEmpty else { throw Self.bad }
            return Passkey(id: id, name: row["name"] as? String ?? "", createdAt: Self.date(row["created_at"]) ?? .distantPast, lastUsedAt: Self.date(row["last_used_at"]))
        })
    }
    /// Before a passkey is deleted or another one added: `nil` when it may be now, or the hour that goes on — the same
    /// hour as the recovery code's (`backupWait`).
    func passkeyWait() async throws -> PendingAction? {
        let object = try await post("/keys/passkeys/wait", [:])
        if object["ready"] as? Bool == true { return nil }
        guard let wait = PendingAction.one(object["pending"] as? [String: Any], kind: .backup) else { throw Self.bad }
        return wait
    }
    /// The challenge for creating a passkey: five minutes, for this session only.
    func passkeyStart() async throws -> PasskeyChallenge {
        let object = try await post("/keys/passkeys/start", [:])
        let rp = object["rp"] as? [String: Any] ?? [:], user = object["user"] as? [String: Any] ?? [:]
        guard let challenge = Self.bytes(object["challenge"]), let rpID = rp["id"] as? String, !rpID.isEmpty, let userID = Self.bytes(user["id"]),
              let name = user["name"] as? String else { throw Self.bad }
        let exclude = try (object["exclude"] as? [Any] ?? []).map { item -> Data in
            guard let id = Self.bytes(item) else { throw Self.bad }
            return id
        }
        return PasskeyChallenge(challenge: challenge, rpID: rpID, userID: userID, userName: name, displayName: user["display_name"] as? String ?? name, exclude: exclude)
    }
    /// The system's answer and the copy of the account key under the passkey's secret; the service's id of the passkey.
    func addPasskey(clientData: Data, attestation: Data, backup: Data, version: UInt32, name: String) async throws -> String {
        let object = try await post("/keys/passkeys", ["client_data": clientData.base64EncodedString(), "attestation": attestation.base64EncodedString(),
                                                       "backup": backup.base64EncodedString(), "account_key_version": version, "name": name])
        guard let id = object["id"] as? String, !id.isEmpty else { throw Self.bad }
        return id
    }
    func deletePasskey(_ id: String) async throws { _ = try await call("DELETE", "/keys/passkeys/\(Self.query(id))", nil) }

    // MARK: Linking by QR

    func createLink(id: Data, request: Data) async throws {
        _ = try await post("/keys/links", ["id": Self.hex(id), "request": request.base64EncodedString()])
    }
    func linkRequest(id: Data) async throws -> (request: Data, device: LinkDevice) {
        let object = try await get("/keys/links/\(Self.hex(id))")
        guard let request = Self.bytes(object["request"]) else { throw Self.bad }
        let device = object["device"] as? [String: Any] ?? [:]
        func text(_ key: String) -> String? { (device[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return (request, LinkDevice(platform: text("platform"), name: text("name"), osVersion: text("os_version"), city: text("city"),
                                    countryCode: text("country_code"), signedInAt: Self.date(device["signed_in_at"]),
                                    method: (object["method"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                    cityMismatch: object["city_mismatch"] as? Bool ?? false, code: object["code"] as? Bool ?? false))
    }
    func grant(id: Data, sealed: Data) async throws { _ = try await post("/keys/links/\(Self.hex(id))/grant", ["grant": sealed.base64EncodedString()]) }
    /// nil while the old device has not answered.
    func takeGrant(id: Data) async throws -> Data? { Self.bytes(try await get("/keys/links/\(Self.hex(id))/grant")["grant"]) }
    /// «Это не я»: the waiting session ends.
    func deny(id: Data) async throws { _ = try await post("/keys/links/\(Self.hex(id))/deny", [:]) }

    // MARK: Approving a sign-in by code

    /// This device's SPAKE2 message for the 6 digits it is about to show; the round it begins.
    func showSignInCode(id: Data, message: Data) async throws -> Int {
        guard let round = (try await post("/keys/links/\(Self.hex(id))/code", ["message": message.base64EncodedString()])["round"] as? NSNumber)?.intValue else {
            throw Self.bad
        }
        return round
    }
    /// The new device's answer to the code this device shows, nil while it has not typed it.
    func signInCodeAnswer(id: Data) async throws -> (round: Int, message: Data, sealed: Data)? {
        let object = try await get("/keys/links/\(Self.hex(id))/code")
        guard let round = (object["round"] as? NSNumber)?.intValue else { throw Self.bad }
        guard let message = Self.bytes(object["message"]), let sealed = Self.bytes(object["sealed"]) else { return nil }
        return (round, message, sealed)
    }

    // MARK: Linking by code

    func createCode() async throws -> Data {
        guard let id = Self.hex(try await post("/keys/links/code", [:])["id"]) else { throw Self.bad }
        return id
    }
    func openCode() async throws -> Data {
        guard let id = Self.hex(try await get("/keys/links/code/open")["id"]) else { throw Self.bad }
        return id
    }
    func postMessage(id: Data, side: Side, message: Data) async throws {
        _ = try await post("/keys/links/code/\(Self.hex(id))/message", ["side": side.rawValue, "message": message.base64EncodedString()])
    }
    /// The other side's message, nil while it is not there.
    func message(id: Data, side: Side) async throws -> Data? {
        Self.bytes(try await get("/keys/links/code/\(Self.hex(id))/message?side=\(side.rawValue)")["message"])
    }
    func postQR(id: Data, sealed: Data) async throws { _ = try await post("/keys/links/code/\(Self.hex(id))/qr", ["sealed": sealed.base64EncodedString()]) }
    func takeQR(id: Data) async throws -> Data? { Self.bytes(try await get("/keys/links/code/\(Self.hex(id))/qr")["sealed"]) }

    // MARK: Plumbing

    private func get(_ path: String) async throws -> [String: Any] { try await call("GET", path, nil) }
    private func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] { try await call("POST", path, body) }
    private func call(_ method: String, _ path: String, _ body: [String: Any]?) async throws -> [String: Any] {
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        let reply = try await send(method, path, data)
        // An empty body is an empty answer; anything else must be a JSON object, or it is a broken answer, not an empty one.
        if reply.isEmpty { return [:] }
        guard let object = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] else { throw Self.bad }
        return object
    }
    static var bad: ApiError { ApiError(message: Strings.Apps.badResponse, status: 502) }
    static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    static func hex(_ value: Any?) -> Data? {
        guard let text = value as? String, text.count % 2 == 0, !text.isEmpty else { return nil }
        var out = Data(capacity: text.count / 2), index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            out.append(byte); index = next
        }
        return out
    }
    private static func bytes(_ value: Any?) -> Data? { (value as? String).flatMap { Data(base64Encoded: $0) }.flatMap { $0.isEmpty ? nil : $0 } }
    private static func uint(_ value: Any?) -> UInt32? { (value as? NSNumber).flatMap { $0.int64Value >= 0 ? UInt32(exactly: $0.int64Value) : nil } }
    private static func date(_ value: Any?) -> Date? { (value as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) } }
    /// RFC 3986 unreserved characters stay as they are; account ids are made of them.
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static func query(_ value: String) -> String { value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? value }
}
