import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// A vault whose writes can fail, as a locked Keychain's do.
final class FailingKeyVault: KeyVault, @unchecked Sendable {
    private let kept = MemoryKeyVault()
    var fails = false
    func load(_ account: String) throws -> AccountKeys? { try kept.load(account) }
    func save(_ keys: AccountKeys) throws { if fails { throw CocoaError(.fileWriteUnknown) }; try kept.save(keys) }
    func clear(_ account: String) throws { try kept.clear(account) }
}

/// The key directory of `accounts` as far as the apps see it, in memory: enough of its rules to run two phones of one
/// account through KeysStore on the real libzeyt (the server's code has the real ones and their tests).
@MainActor final class FakeKeysServer {
    struct Device {
        let account: String; let id: Data; let cert: Data; var session: String; var revocation: Data?
        /// Revoked by the service without a signature: its app was installed again.
        var replaced = false
        /// Its session ended without anyone disconnecting it, and nothing was done about the account since.
        var mayReturn = false
    }
    struct Link {
        let kind: String; let account: String; let createdBy: String
        var request: Data?; var grant: Data?; var approverMessage: Data?; var newMessage: Data?; var newSession: String?
        var sealedQR: Data?; var done = false
    }
    var keys: [String: (version: UInt32, key: Data)] = [:]
    var devices: [Device] = []
    /// Devices unused for a week: the service lists them with `recent: false`.
    var unused: Set<Data> = []
    var packages: [String: (count: Int, last: Bool)] = [:]
    /// Of those, the ones an earlier build of the app made; nil: a service that does not tell. `staleApp`: what the app
    /// uploads is outdated too.
    var outdated: [String: (count: Int, last: Bool)]?
    var staleApp = false
    var replacements = 0
    var backups: [String: (Data, UInt32)] = [:]
    var links: [String: Link] = [:]
    var denied: [String] = []
    var replaceCodes: [String: (session: String, code: String)] = [:]
    /// The recovery code changes an hour after it began (В2): whether it asks, and whether the hour is over.
    var backupWaits = false
    var backupWaitOver = false
    var backupWaitStarted = 0
    /// A new key without a confirmed device waits (package Г): by id, until `finishWaits` or a cancel.
    var waitsKeys = false
    var keyWaits: [String: (account: String, session: String, cert: Data)] = [:]
    /// The days are over: every waiting key is the account's.
    func finishWaits() {
        for (_, wait) in keyWaits {
            let info = try! deviceCertRead(cert: wait.cert)
            for index in devices.indices where devices[index].account == wait.account { devices[index].revocation = Data([1]) }
            keys[wait.account] = (info.accountKeyVersion, info.accountKey)
            backups[wait.account] = nil
            try! register(wait.account, wait.session, wait.cert)
        }
        keyWaits = [:]
    }
    /// The next request with this method and path ("POST /keys/account") is carried out and its answer lost.
    var loseAnswer: String?
    /// Every request with one of these paths is not carried out: no connection, or the failure given.
    var unreachable: [String: Int] = [:]
    /// Requests ("GET /keys/account") answered 200 with an empty object: a service or proxy that lost the fields.
    var broken: Set<String> = []
    /// Requests that did not get through, to be carried out late (`deliverLate`).
    var delayed: [() throws -> Data] = []
    var requests: [String] = []
    /// The service puts an app installed again in the place of its own device (accounts' `replace_own`); one before does not.
    var replacesOwn = true
    /// A service from before the return: it says nothing of it.
    var tellsReturn = true
    /// Devices revoked more than 30 days ago: neither listed nor revoked by a signature.
    var unlisted: Set<Data> = []
    /// The password was reset, or the session expired: the device goes with it, and may come back.
    func sessionEnds(of id: Data) {
        let index = devices.firstIndex { $0.id == id }!
        devices[index].replaced = true; devices[index].session = ""; devices[index].mayReturn = true
    }
    /// When the devices were registered, by the service's clock.
    var registeredAt = 1
    /// Sessions ended with their device.
    var ended: [String] = []
    /// The accounts' passwords, where a test asks about them.
    var passwords: [String: String] = [:]
    /// An account's key was replaced: the chat's server hears of it.
    var replaced: ((_ account: String) -> Void)?
    /// Runs before a request is carried out, and holds it up.
    var before: ((String) async -> Void)?
    func deliverLate() { let late = delayed; delayed = []; for request in late { _ = try? request() } }

    func phone(_ account: String, _ session: String) -> KeysAPI {
        KeysAPI { method, path, body in
            await self.before?("\(method) \(path)")
            return try self.handle(account, session, method, path, body)
        }
    }

    private func fail(_ status: Int = 409) -> ApiError { ApiError(message: "refused", status: status) }
    private func reply(_ value: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: value) }
    private func hex(_ data: Data) -> String { KeysAPI.hex(data) }
    private func ownDevice(_ session: String) -> Device? { devices.first { $0.session == session && $0.revocation == nil && !$0.replaced } }

    func handle(_ me: String, _ session: String, _ method: String, _ path: String, _ body: Data?) throws -> Data {
        let json = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        func bytes(_ key: String) -> Data { Data(base64Encoded: json[key] as? String ?? "") ?? Data() }
        let route = path.split(separator: "?").first.map(String.init) ?? path
        let parts = route.split(separator: "/").map(String.init)
        requests.append("\(method) \(route)")
        if let status = unreachable["\(method) \(route)"] {
            delayed.append { try self.answer(me, session, method, route, parts, path, json, bytes) }
            throw ApiError(message: "unreachable", status: status)
        }
        if broken.contains("\(method) \(route)") { return reply([:]) }
        let result = try answer(me, session, method, route, parts, path, json, bytes)
        if loseAnswer == "\(method) \(route)" { loseAnswer = nil; throw ApiError(message: "no response", status: 0) }
        return result
    }

    private func answer(_ me: String, _ session: String, _ method: String, _ route: String, _ parts: [String], _ path: String,
                        _ json: [String: Any], _ bytes: (String) -> Data) throws -> Data {
        switch (method, route) {
        case ("GET", "/keys/account"):
            let account = String(path.split(separator: "=").last ?? "")
            guard let key = keys[account] else { return reply(["account_id": account, "version": NSNull(), "public_key": NSNull()]) }
            return reply(["account_id": account, "version": key.version, "public_key": key.key.base64EncodedString()])
        case ("POST", "/keys/account"):
            let info = try deviceCertRead(cert: bytes("cert"))
            guard keys[me] == nil else { throw fail() }
            keys[me] = (info.accountKeyVersion, info.accountKey)
            try register(me, session, bytes("cert"))
            return reply(["version": 1])
        case ("POST", "/keys/devices"):
            let info = try deviceCertRead(cert: bytes("cert"))
            guard let key = keys[me], key.key == info.accountKey, key.version == info.accountKeyVersion else { throw fail(400) }
            if let own = ownDevice(session) {
                if own.cert == bytes("cert") { return reply([:]) }
                if replacesOwn, try deviceCertRead(cert: own.cert).createdAt < info.createdAt {
                    let index = devices.firstIndex { $0.id == own.id }!
                    devices[index].replaced = true; devices[index].session = ""
                    packages[session] = nil
                }
            }
            try register(me, session, bytes("cert"))
            return reply([:])
        case ("POST", "/keys/devices/return"):
            let info = try deviceCertRead(cert: bytes("cert"))
            guard let key = keys[me], key.key == info.accountKey, key.version == info.accountKeyVersion else { throw fail(400) }
            if let own = ownDevice(session) {
                if own.cert == bytes("cert") { return reply([:]) }
                throw fail()
            }
            guard let earlier = devices.first(where: { $0.account == me && hex($0.id) == json["previous"] as? String && $0.mayReturn && $0.revocation == nil }) else { throw fail() }
            guard try deviceCertRead(cert: earlier.cert).createdAt < info.createdAt else { throw fail(400) }
            try register(me, session, bytes("cert"))
            return reply([:])
        case ("GET", "/keys/devices"):
            let mine = devices.filter { $0.account == me }
            return reply(["account_id": me, "devices": mine.filter { $0.revocation == nil && !$0.replaced }.map { ["device_id": hex($0.id), "cert": $0.cert.base64EncodedString(), "kind": "full", "created_at": registeredAt, "recent": !unused.contains($0.id)] },
                          "revoked": mine.filter { ($0.revocation != nil || $0.replaced) && !unlisted.contains($0.id) }.map { d -> [String: Any] in
                              var row: [String: Any] = ["device_id": hex(d.id), "revoked_at": 2, "revocation": d.revocation?.base64EncodedString() ?? NSNull()]
                              if tellsReturn { row["may_return"] = d.mayReturn }
                              return row
                          }])
        case ("POST", "/keys/devices/revoke"):
            let info = try revocationRead(revocation: bytes("revocation"))
            guard ownDevice(session) != nil, keys[me]?.key == info.accountKey,
                  let index = devices.firstIndex(where: { $0.account == me && $0.id == info.deviceId && !unlisted.contains($0.id) }) else { throw fail(400) }
            if !devices[index].session.isEmpty { ended.append(devices[index].session) }
            devices[index].revocation = bytes("revocation"); devices[index].mayReturn = false
            return reply([:])
        case ("GET", "/keys/packages/count"):
            let have = packages[session] ?? (0, false)
            var told: [String: Any] = ["count": have.count, "last_resort": have.last]
            if let outdated { told["outdated"] = outdated[session]?.count ?? 0; told["last_resort_outdated"] = outdated[session]?.last ?? false }
            return reply(told)
        case ("POST", "/keys/packages"):
            let sent = (json["packages"] as? [String] ?? []).count
            var have = packages[session] ?? (0, false)
            let last = json["last_resort"] as? Bool == true
            if json["replace"] as? Bool == true {
                replacements += 1
                if outdated != nil, !staleApp { have.count -= outdated?[session]?.count ?? 0; outdated?[session]?.count = 0 }
            }
            if last { have.last = true } else { have.count += sent }
            packages[session] = have
            guard outdated != nil else { return reply(["stored": sent]) }
            if last { outdated?[session]?.last = staleApp } else if staleApp { outdated?[session]?.count += sent }
            return reply(["stored": sent, "outdated": staleApp ? sent : 0])
        case ("GET", "/keys/backup/status"):
            return reply(["exists": backups[me] != nil] .merging(backups[me].map { ["account_key_version": $0.1] } ?? [:]) { $1 })
        case ("PUT", "/keys/backup"):
            guard ownDevice(session) != nil else { throw fail() }
            backups[me] = (bytes("backup"), UInt32(json["account_key_version"] as? Int ?? 0))
            return reply([:])
        case ("GET", "/keys/backup"):
            guard let stored = backups[me] else { throw fail() }
            return reply(["backup": stored.0.base64EncodedString(), "account_key_version": stored.1])
        case ("DELETE", "/keys/backup"):
            backups[me] = nil
            return reply([:])
        case ("POST", "/keys/account/replace/start"):
            let state = UUID().uuidString
            replaceCodes[state] = (session, "123456")
            return reply(["state": state])
        case ("POST", "/keys/backup/wait"):
            guard ownDevice(session) != nil else { throw fail() }
            if backups[me] == nil || !backupWaits { return reply(["ready": true]) }
            if backupWaitOver { return reply(["ready": true, "pending": ["id": "b1", "kind": "backup", "ends_at": 1]]) }
            backupWaitStarted += 1
            return reply(["ready": false, "pending": ["id": "b1", "kind": "backup", "ends_at": 1_900_000_000]])
        case ("GET", "/account/pending"):
            return reply(["pending": keyWaits.filter { $0.value.account == me }.map { id, wait in
                ["id": id, "kind": "account_key", "ends_at": 1_900_000_000, "email": NSNull(), "mine": wait.session == session] as [String: Any]
            }])
        case ("POST", "/keys/account/replace/cancel"):
            replaceCodes = replaceCodes.filter { $0.value.session != session }
            keyWaits = keyWaits.filter { $0.value.session != session }
            return reply(keys[me].map { ["version": $0.version, "public_key": $0.key.base64EncodedString()] } ?? ["version": NSNull(), "public_key": NSNull()])
        case ("POST", "/keys/account/replace/confirm"):
            let info = try deviceCertRead(cert: bytes("cert"))
            if ownDevice(session)?.cert == bytes("cert"), keys[me]?.key == info.accountKey { return reply(["version": info.accountKeyVersion]) }
            func waiting(_ id: String) -> Data { reply(["pending": ["id": id, "kind": "account_key", "ends_at": 1_900_000_000]]) }
            if let same = keyWaits.first(where: { $0.value.session == session && $0.value.cert == bytes("cert") }) { return waiting(same.key) }
            guard let sent = replaceCodes[json["state"] as? String ?? ""], sent.session == session else { throw fail() }
            guard sent.code == json["code"] as? String else { throw fail(400) }
            replaceCodes[json["state"] as? String ?? ""] = nil
            guard info.accountKeyVersion == (keys[me]?.version ?? 0) + 1 else { throw fail(400) }
            if waitsKeys, ownDevice(session) == nil {
                let id = UUID().uuidString
                keyWaits[id] = (me, session, bytes("cert"))
                return waiting(id)
            }
            for index in devices.indices where devices[index].account == me { devices[index].revocation = Data([1]) }
            keys[me] = (info.accountKeyVersion, info.accountKey)
            backups[me] = nil
            try register(me, session, bytes("cert"))
            replaced?(me)
            return reply(["version": info.accountKeyVersion])
        // All of it or nothing, and a repeat is told whether its password and backup are the ones that count.
        case ("POST", "/keys/account/replace/switch"):
            let info = try deviceCertRead(cert: bytes("cert"))
            let backup = (json["backup"] as? String).flatMap { Data(base64Encoded: $0) }, password = json["password"] as? String ?? ""
            func done() -> Data {
                reply(["version": info.accountKeyVersion, "password_set": passwords[me] == password, "backup_set": backups[me]?.0 == backup])
            }
            if ownDevice(session)?.cert == bytes("cert"), keys[me]?.key == info.accountKey { return done() }
            let state = json["state"] as? String ?? ""
            guard let sent = replaceCodes[state], sent.session == session else { throw fail() }
            guard sent.code == json["code"] as? String, password != passwords[me] else { throw fail(400) }
            guard ownDevice(session) != nil else { throw fail() }
            guard backups[me] == nil || backup != nil else { throw ApiError(message: "refused", status: 409, reason: "keys_backup_required") }
            guard info.accountKeyVersion == (keys[me]?.version ?? 0) + 1 else { throw fail(400) }
            replaceCodes[state] = nil
            for index in devices.indices where devices[index].account == me && devices[index].revocation == nil { devices[index].revocation = Data([1]) }
            keys[me] = (info.accountKeyVersion, info.accountKey)
            backups[me] = backup.map { ($0, info.accountKeyVersion) }
            passwords[me] = password
            try register(me, session, bytes("cert"))
            replaced?(me)
            return done()
        case ("POST", "/keys/packages/claim"): return reply(["packages": [Any]()])
        case ("POST", "/keys/links"):
            guard ownDevice(session) == nil else { throw fail() }
            links[json["id"] as? String ?? ""] = Link(kind: "qr", account: me, createdBy: session, request: bytes("request"))
            return reply(["expires_in": 600])
        case ("POST", "/keys/links/code"):
            guard ownDevice(session) != nil else { throw fail() }
            let id = hex(KeysStore.random(16))
            links[id] = Link(kind: "code", account: me, createdBy: session)
            return reply(["id": id, "expires_in": 600])
        case ("GET", "/keys/links/code/open"):
            guard let open = links.first(where: { $0.value.kind == "code" && $0.value.account == me && $0.value.newMessage == nil && !$0.value.done && $0.value.createdBy != session })
            else { throw fail() }
            return reply(["id": open.key])
        default: break
        }
        // /keys/links/{id}[/…] and /keys/links/code/{id}/…
        if parts.count >= 3, parts[0] == "keys", parts[1] == "links" {
            if parts[2] == "code", parts.count == 5 {
                let id = parts[3]
                guard var link = links[id], link.account == me, !link.done else { throw fail() }
                switch (method, parts[4]) {
                case ("POST", "message"):
                    if json["side"] as? String == "approver" { link.approverMessage = bytes("message") }
                    else { guard link.newMessage == nil else { throw fail() }; link.newMessage = bytes("message"); link.newSession = session }
                case ("GET", "message"):
                    let approver = path.hasSuffix("side=approver")
                    links[id] = link
                    let message = approver ? link.newMessage : link.approverMessage
                    return reply(message.map { ["message": $0.base64EncodedString()] } ?? [:])
                case ("POST", "qr"): link.sealedQR = bytes("sealed")
                case ("GET", "qr"):
                    guard let sealed = link.sealedQR else { return reply([:]) }
                    link.done = true; links[id] = link
                    return reply(["sealed": sealed.base64EncodedString()])
                default: throw fail(404)
                }
                links[id] = link
                return reply([:])
            }
            let id = parts[2]
            guard var link = links[id], link.account == me, !link.done else { throw fail() }
            switch (method, parts.count == 4 ? parts[3] : "") {
            case ("GET", ""):
                guard ownDevice(session) != nil, let request = link.request else { throw fail() }
                return reply(["request": request.base64EncodedString(), "device": ["platform": "ios", "name": "iPhone 17", "city": "Алматы", "signed_in_at": 5]])
            case ("POST", "grant"): guard ownDevice(session) != nil, link.grant == nil else { throw fail() }; link.grant = bytes("grant")
            case ("GET", "grant"):
                guard let grant = link.grant else { return reply([:]) }
                link.done = true; links[id] = link
                return reply(["grant": grant.base64EncodedString()])
            case ("POST", "deny"): guard ownDevice(session) != nil else { throw fail() }; link.done = true; denied.append(id)
            default: throw fail(404)
            }
            links[id] = link
            return reply([:])
        }
        throw fail(404)
    }

    private func register(_ account: String, _ session: String, _ cert: Data) throws {
        let info = try deviceCertRead(cert: cert)
        guard ownDevice(session) == nil, !devices.contains(where: { $0.id == info.deviceId }) else { throw fail() }
        // Whatever device is confirmed, nobody comes back by an earlier one.
        for index in devices.indices where devices[index].account == account { devices[index].mayReturn = false }
        devices.append(Device(account: account, id: info.deviceId, cert: cert, session: session))
    }
}

@MainActor final class KeysStoreTests: XCTestCase {
    private var folders: [URL] = []
    private let serverKey = try! AccountKey.generate().publicKey()

    /// The reminders about the way back are kept in UserDefaults, shared by the tests: each test starts with none.
    override func setUp() async throws {
        for account in ["acc_alice", "acc_bob"] {
            for version in 1...3 { UserDefaults.standard.removeObject(forKey: KeyReminders.key(account, UInt32(version))) }
        }
    }

    override func tearDown() async throws {
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
    }

    private func phone(_ server: FakeKeysServer, _ account: String, _ session: String, vault: KeyVault = MemoryKeyVault(),
                       folder: URL? = nil) -> KeysStore {
        let directory = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        folders.append(directory)
        return KeysStore(environment: .init(api: server.phone(account, session), vault: vault, directory: directory, serverKey: serverKey,
                                            pause: { _ in try await Task.sleep(nanoseconds: 1_000_000) }))
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<2000 where !condition() { try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(condition(), what)
        if !condition() { throw XCTSkip("gave up waiting: \(what)") }
    }

    /// What the phone does after it is confirmed ends with it, before it has begun if nobody holds it by then: a test that
    /// waits for that keeps the store to its end (`withExtendedLifetime`), as the app does.
    private func confirmedPhone(_ server: FakeKeysServer, _ account: String = "acc_alice", _ session: String = "s1") async throws -> KeysStore {
        let store = phone(server, account, session)
        store.start(account: account, enabled: true)
        try await eventually("the first phone confirms itself") { store.phase == .confirmed }
        return store
    }

    private var qr: (KeysStore) -> String? = { store in if case .showing(let qr, _) = store.link { return qr }; return nil }

    func testNothingHappensWithoutTheServerOrTheKey() async throws {
        let server = FakeKeysServer()
        let store = phone(server, "acc_alice", "s1")
        store.start(account: "acc_alice", enabled: false)
        XCTAssertEqual(store.phase, .off)
        let keyless = KeysStore(environment: .init(api: server.phone("acc_alice", "s1"), vault: MemoryKeyVault(),
                                                   directory: FileManager.default.temporaryDirectory, serverKey: nil))
        keyless.start(account: "acc_alice", enabled: true)
        XCTAssertEqual(keyless.phase, .off)
        XCTAssertTrue(server.keys.isEmpty)
    }

    func testTheFirstPhoneMakesTheAccountKeyAndItsPackages() async throws {
        let server = FakeKeysServer()
        let store = try await confirmedPhone(server)
        XCTAssertEqual(server.keys["acc_alice"]?.version, 1)
        XCTAssertEqual(server.devices.count, 1)
        try await eventually("key packages are uploaded") { server.packages["s1"]?.count == KeysStore.packagesKept && server.packages["s1"]?.last == true }
        XCTAssertEqual(store.confirmedDevices, [KeysAPI.hex(server.devices[0].id)])
        store.protects(true)
        try await eventually("there is no way back yet") { store.shouldKeepAccess }
    }

    /// An update of the app does not wait until the packages of the earlier build run out: no group chat takes those.
    func testAnUpdatedPhoneReplacesThePackagesOfItsEarlierBuild() async throws {
        let server = FakeKeysServer()
        server.packages["s1"] = (40, true); server.outdated = ["s1": (38, true)]
        let store = try await confirmedPhone(server)
        defer { withExtendedLifetime(store) {} }
        try await eventually("all of them are replaced") { server.replacements == 1 && server.outdated?["s1"]?.count == 0 && server.outdated?["s1"]?.last == false }
        XCTAssertEqual(server.packages["s1"]?.count, KeysStore.packagesKept)
    }

    /// An app older than the service's rules would only put the same ones again: it keeps what there is.
    func testAnAppOlderThanTheServiceReplacesNothing() async throws {
        let server = FakeKeysServer()
        server.staleApp = true
        server.packages["s1"] = (40, true); server.outdated = ["s1": (40, true)]
        let store = try await confirmedPhone(server)
        defer { withExtendedLifetime(store) {} }
        try await eventually("it tried with the last-resort one") { server.requests.contains("POST /keys/packages") }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(server.requests.filter { $0 == "POST /keys/packages" }.count, 1)
        XCTAssertEqual([server.packages["s1"]?.count, server.replacements], [40, 0])
    }

    /// A service that does not tell of outdated ones: topped up below 20, as before.
    func testAServiceBeforeOutdatedPackagesIsToppedUpAsBefore() async throws {
        let server = FakeKeysServer()
        server.packages["s1"] = (19, true)
        let store = try await confirmedPhone(server)
        defer { withExtendedLifetime(store) {} }
        try await eventually("topped up") { server.packages["s1"]?.count == KeysStore.packagesKept }
        XCTAssertEqual(server.replacements, 0)
        let full = FakeKeysServer()
        full.packages["s1"] = (20, true)
        let other = try await confirmedPhone(full)
        defer { withExtendedLifetime(other) {} }
        try await eventually("asked") { full.requests.contains("GET /keys/packages/count") }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(full.requests.contains("POST /keys/packages"))
    }

    /// The app gives the chat its engine when the store says the device is confirmed. Told too early — inside the
    /// change itself — the store still answered that it was not, and the chat got neither the engine nor the archive:
    /// nothing could be written into a protected chat until the app was started again.
    func testWhoFollowsTheConfirmationGetsTheEngineAndTheArchiveAtOnce() async throws {
        let server = FakeKeysServer()
        let store = phone(server, "acc_alice", "s1")
        var told: [Bool] = []
        var had: [Bool] = []
        let following = store.followConfirmed { standing in
            told.append(standing == .confirmed)
            had.append(store.sealedArchive() != nil)
        }
        defer { following.cancel() }
        store.start(account: "acc_alice", enabled: true)
        try await eventually("the follower hears of the confirmation") { told.last == true }
        XCTAssertEqual(had.last, true, "the archive is there the moment the follower is told")
        XCTAssertFalse(zip(told, had).contains { $0 != $1 }, "told and given together: \(told) \(had)")
    }

    /// A chat made anew, or the server's features going and coming back, gives the same engine over the same open
    /// database: two would not know of each other's turns.
    func testADeviceHasOneEngine() async throws {
        let server = FakeKeysServer()
        let store = try await confirmedPhone(server)
        let stand = SealedStand()
        let first = try XCTUnwrap(store.sealedChats(link: stand.link("first", account: "acc_alice")))
        let second = try XCTUnwrap(store.sealedChats(link: stand.link("second", account: "acc_alice")))
        XCTAssertTrue(first === second)
        _ = try await first.ownGroupID()
        XCTAssertEqual(stand.lock.withLock { stand.requests.first?.name }, "second", "over the chat's connection of now")

        store.start(account: "acc_alice", enabled: false)
        XCTAssertNil(store.sealedChats(link: stand.link("third", account: "acc_alice")))
        store.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed again") { store.phase == .confirmed }
        let third = try XCTUnwrap(store.sealedChats(link: stand.link("third", account: "acc_alice")))
        XCTAssertTrue(first === third)
        store.teardown()
        XCTAssertNil(store.sealedChats(link: stand.link("fourth", account: "acc_alice")))
    }

    func testARestartOpensTheSameDeviceAndALostAnswerIsNotASecondDevice() async throws {
        let server = FakeKeysServer()
        let vault = MemoryKeyVault()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        server.loseAnswer = "POST /keys/account"
        let first = phone(server, "acc_alice", "s1", vault: vault, folder: folder)
        first.start(account: "acc_alice", enabled: true)
        try await eventually("the lost answer fails the start") { if case .failed = first.phase { return true }; return false }
        XCTAssertEqual(server.devices.count, 1, "the service has the device")
        first.retry()
        try await eventually("the retry recognises it") { first.phase == .confirmed }
        XCTAssertEqual(server.devices.count, 1)
        XCTAssertNil(try vault.load("acc_alice")?.staged)
        XCTAssertNil(try vault.load("acc_alice")?.current?.pending)

        let again = phone(server, "acc_alice", "s1", vault: vault, folder: folder)
        again.start(account: "acc_alice", enabled: true)
        try await eventually("a restart opens the database") { again.phase == .confirmed }
        XCTAssertEqual(again.deviceID, first.deviceID)
    }

    /// Before the service has answered, the archive alone is given, to read what is kept; a device it refused gets none, also
    /// when the network goes after that.
    func testTheArchiveIsReadBeforeTheAnswerButNotAfterARefusal() async throws {
        let server = FakeKeysServer(), vault = MemoryKeyVault()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        let new = phone(server, "acc_alice", "s1", vault: vault, folder: folder)
        let nothing = await new.keptArchive(of: "acc_alice")
        XCTAssertNil(nothing, "nothing was ever kept here")
        new.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed") { new.phase == .confirmed }
        XCTAssertNotNil(new.sealedArchive())
        new.teardown()

        let again = phone(server, "acc_alice", "s1", vault: vault, folder: folder)
        XCTAssertEqual(again.standing, .unknown)
        let kept = await again.keptArchive(of: "acc_alice")
        XCTAssertNotNil(kept)
        let other = await again.keptArchive(of: "acc_bob")
        XCTAssertNil(other)
        server.unreachable["GET /keys/account"] = 0
        again.start(account: "acc_alice", enabled: true)
        try await eventually("no network") { if case .failed = again.phase { return true }; return false }
        XCTAssertEqual(again.standing, .unknown)
        server.unreachable = [:]
        again.retry()
        try await eventually("confirmed again") { again.phase == .confirmed }
        XCTAssertTrue(again.sealedArchive() === kept, "the file is open once")

        // Disconnected from another device, and the connection goes before the rest is asked.
        again.teardown()
        server.devices = []
        again.start(account: "acc_alice", enabled: true)
        try await eventually("refused") { if case .unconfirmed = again.phase { return true }; return false }
        XCTAssertEqual(again.standing, .refused)
        server.unreachable["GET /keys/backup/status"] = 0
        again.retry()
        try await eventually("no network after the refusal") { if case .failed = again.phase { return true }; return false }
        XCTAssertEqual(again.standing, .refused)
        let refused = await again.keptArchive(of: "acc_alice")
        XCTAssertNil(refused)
    }

    /// Owner: a phone unused for a week cannot approve, so the new one is not sent to it for the QR.
    func testAPhoneUnusedForAWeekIsNotAskedToApprove() async throws {
        let server = FakeKeysServer()
        _ = try await confirmedPhone(server)
        server.unused = Set(server.devices.map(\.id))
        let new = phone(server, "acc_alice", "s2")
        new.start(account: "acc_alice", enabled: true)
        try await eventually("the new phone has nobody to ask") { new.phase == .unconfirmed(.init(otherDevices: 0, hasBackup: false)) }
    }

    func testASecondPhoneLinksByQr() async throws {
        let server = FakeKeysServer()
        let old = try await confirmedPhone(server)
        let new = phone(server, "acc_alice", "s2")
        new.start(account: "acc_alice", enabled: true)
        try await eventually("the new phone waits") { new.phase == .unconfirmed(.init(otherDevices: 1, hasBackup: false)) }
        new.startLink()
        try await eventually("its QR shows") { self.qr(new) != nil }
        let qr = try XCTUnwrap(self.qr(new))
        old.heard(link: try linkQrId(qrText: qr))
        XCTAssertNotNil(old.waitingLink, "«Новый вход»")
        old.scan(qr)
        try await eventually("the old phone asks") { if case .asking = old.approve { return true }; return false }
        guard case .asking(let approval) = old.approve else { return }
        XCTAssertEqual(approval.device.name, "iPhone 17")
        XCTAssertEqual(approval.kind, .full)
        XCTAssertNil(old.waitingLink)
        old.confirmApproval()
        try await eventually("the old phone sent the grant") { old.approve == .approved }
        try await eventually("the new phone is confirmed") { new.phase == .confirmed }
        XCTAssertEqual(server.devices.count, 2)
        XCTAssertEqual(new.link, .idle)
    }

    func testAPhoneWithoutACameraLinksByCodeAndAWrongCodeStops() async throws {
        let server = FakeKeysServer()
        let old = try await confirmedPhone(server)
        let new = phone(server, "acc_alice", "s2")
        new.start(account: "acc_alice", enabled: true)
        try await eventually("the new phone waits") { if case .unconfirmed = new.phase { return true }; return false }
        new.startLink()
        try await eventually("its offer is ready") { self.qr(new) != nil }

        // A wrong code: the old phone cannot open the QR and says so; nothing is granted.
        old.showCode()
        try await eventually("the code shows") { if case .code = old.approve { return true }; return false }
        let entered = await new.enterCode("1234-5678")
        XCTAssertTrue(entered, "the new side cannot tell a wrong code")
        try await eventually("the old phone refuses") { old.approve == .failed(Strings.Keys.wrongCode) }

        // The right code.
        old.showCode()
        try await eventually("a fresh code shows") { if case .code = old.approve { return true }; return false }
        guard case .code(let code, _) = old.approve else { return }
        let accepted = await new.enterCode(code)
        XCTAssertTrue(accepted)
        try await eventually("the old phone asks") { if case .asking = old.approve { return true }; return false }
        old.confirmApproval()
        try await eventually("the new phone is confirmed") { new.phase == .confirmed }
    }

    /// A replacement left after the new code took the old one's record in the password manager: said until a code that
    /// works is in hand again, also after the next launch.
    func testARecordWithACodeNotInForceIsRemembered() async throws {
        let server = FakeKeysServer(), vault = MemoryKeyVault()
        let account = "acc_" + UUID().uuidString.lowercased()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        let before = phone(server, account, "s1", vault: vault, folder: folder)
        before.start(account: account, enabled: true)
        try await eventually("confirmed") { before.phase == .confirmed }
        // The first code: there is no other one in force to mislead about.
        before.recoveryRecordPending = true
        XCTAssertFalse(before.recoveryRecordUnfinished)
        let first = try XCTUnwrap(before.newRecoveryCode())
        let saved = await before.saveRecoveryCode(first)
        XCTAssertTrue(saved)
        XCTAssertFalse(before.recoveryRecordUnfinished)
        // Its replacement is in the record, and the person left.
        before.recoveryRecordPending = true
        XCTAssertTrue(before.recoveryRecordUnfinished)
        before.teardown()

        let store = phone(server, account, "s1", vault: vault, folder: folder)
        store.start(account: account, enabled: true)
        try await eventually("the next launch knows") { store.recoveryRecordUnfinished }
        // A wrong code changes nothing; the one in force settles it, as finishing the replacement does.
        // The password manager gives the new one: why it does not open is said, wherever the code is asked for.
        let wrong = await store.checkRecoveryCode(try XCTUnwrap(store.newRecoveryCode()))
        XCTAssertFalse(wrong)
        XCTAssertTrue(store.recoveryRecordUnfinished)
        XCTAssertEqual(store.notice, Strings.RecoveryCode.unfinished)
        let right = await store.checkRecoveryCode(first)
        XCTAssertTrue(right)
        XCTAssertFalse(store.recoveryRecordUnfinished)
        let stranger = await store.checkRecoveryCode(try XCTUnwrap(store.newRecoveryCode()))
        XCTAssertFalse(stranger)
        XCTAssertEqual(store.notice, Strings.Keys.wrongRecoveryCode)
        store.recoveryRecordPending = true
        XCTAssertTrue(store.recoveryRecordUnfinished)
        let replaced = await store.saveRecoveryCode(try XCTUnwrap(store.newRecoveryCode()))
        XCTAssertTrue(replaced)
        XCTAssertFalse(store.recoveryRecordUnfinished)
    }

    /// The service took the new code and its answer was lost: the old one opens nothing any more, and the app does not say
    /// that it is in force.
    func testALostAnswerToANewCodeIsFoundOut() async throws {
        let server = FakeKeysServer(), store = try await confirmedPhone(server, "acc_" + UUID().uuidString.lowercased())
        let account = try XCTUnwrap(server.keys.keys.first)
        let first = try XCTUnwrap(store.newRecoveryCode()), second = try XCTUnwrap(store.newRecoveryCode()), third = try XCTUnwrap(store.newRecoveryCode())
        let saved = await store.saveRecoveryCode(first)
        XCTAssertTrue(saved)

        store.recoveryRecordPending = true
        server.loseAnswer = "PUT /keys/backup"
        let replaced = await store.saveRecoveryCode(second)
        XCTAssertTrue(replaced, store.notice ?? "")
        XCTAssertFalse(store.recoveryRecordUnfinished)
        XCTAssertNoThrow(try backupRestore(code: second, backup: try XCTUnwrap(server.backups[account]).0, accountId: account))

        // One that never got there is not in force, and nothing says it is.
        store.recoveryRecordPending = true
        server.unreachable["PUT /keys/backup"] = 0
        let lost = await store.saveRecoveryCode(third)
        XCTAssertFalse(lost)
        XCTAssertTrue(store.recoveryRecordUnfinished)
        XCTAssertNotNil(store.notice)

        // Taken, and neither answer came: the next try finds it out.
        server.unreachable = ["GET /keys/backup": 0]
        server.loseAnswer = "PUT /keys/backup"
        let unknown = await store.saveRecoveryCode(third)
        XCTAssertFalse(unknown)
        server.unreachable = ["PUT /keys/backup": 409]
        let found = await store.saveRecoveryCode(third)
        XCTAssertTrue(found, store.notice ?? "")
        XCTAssertFalse(store.recoveryRecordUnfinished)
    }

    func testThisIsNotMeDeniesTheLink() async throws {
        let server = FakeKeysServer()
        let old = try await confirmedPhone(server)
        let new = phone(server, "acc_alice", "s2")
        new.start(account: "acc_alice", enabled: true)
        try await eventually("the new phone waits") { if case .unconfirmed = new.phase { return true }; return false }
        new.startLink()
        try await eventually("its QR shows") { self.qr(new) != nil }
        let id = try linkQrId(qrText: try XCTUnwrap(self.qr(new)))
        old.heard(link: id)
        old.deny(link: id)
        try await eventually("denied") { old.approve == .denied }
        XCTAssertEqual(server.denied, [KeysAPI.hex(id)])
        XCTAssertNil(old.waitingLink)
    }

    /// The sign-in scanner shown the recovery code's sheet: said as it is, and nothing of it goes to the service.
    func testTheSignInScannerDoesNotTakeTheRecoveryCode() async throws {
        let server = FakeKeysServer()
        let store = try await confirmedPhone(server)
        let before = server.requests.count
        let text = try XCTUnwrap(RecoveryQR.text(for: try XCTUnwrap(store.newRecoveryCode())))
        store.scan(text)
        try await eventually("refused") { store.approve == .failed(Strings.RecoveryCode.showNobody) }
        store.closeApprove()
        store.scan("https://example.org")
        try await eventually("a foreign QR") { store.approve == .failed(Strings.Keys.notALinkQr) }
        // What the store asks by itself once confirmed (its ways back, its key packages) may still be on its way: the
        // scanner asked for no link.
        XCTAssertEqual(server.requests.dropFirst(before).filter { $0.contains("links") }, [])
    }

    func testTheRecoveryCodeConfirmsANewPhoneAndAWrongOneDoesNot() async throws {
        let server = FakeKeysServer()
        let old = try await confirmedPhone(server)
        old.markVerified(peer: "acc_bob", key: Data(repeating: 5, count: 32))
        let code = try XCTUnwrap(old.newRecoveryCode())
        let saved = await old.saveRecoveryCode(code)
        XCTAssertTrue(saved)
        XCTAssertEqual(old.backup, KeysAPI.BackupStatus(exists: true, version: 1))
        let checked = await old.checkRecoveryCode(code.lowercased())
        XCTAssertTrue(checked)

        let new = phone(server, "acc_alice", "s2")
        new.start(account: "acc_alice", enabled: true)
        try await eventually("the new phone waits") { new.phase == .unconfirmed(.init(otherDevices: 1, hasBackup: true)) }
        let wrong = await new.restore(code: try XCTUnwrap(recoveryCodeGenerate()))
        XCTAssertFalse(wrong)
        XCTAssertEqual(new.notice, Strings.Keys.wrongRecoveryCode, "not the words about a device's digits")
        let restored = await new.restore(code: code)
        XCTAssertTrue(restored)
        XCTAssertEqual(new.phase, .confirmed)
        XCTAssertEqual(server.devices.count, 2)
    }

    func testANewAccountKeyNeedsTheLettersCode() async throws {
        let server = FakeKeysServer()
        let old = try await confirmedPhone(server)
        // «Позже» for the first key…
        old.protects(true)
        try await eventually("there is no way back") { old.shouldKeepAccess }
        old.keepAccessClosed()
        XCTAssertFalse(old.shouldKeepAccess)
        let new = phone(server, "acc_alice", "s2")
        new.start(account: "acc_alice", enabled: true)
        try await eventually("the new phone waits") { if case .unconfirmed = new.phase { return true }; return false }
        let started = await new.replaceStart(password: "correct horse")
        XCTAssertTrue(started)
        let refused = await new.replaceConfirm(code: "000000")
        XCTAssertFalse(refused)
        XCTAssertNotNil(new.notice)
        XCTAssertEqual(server.keys["acc_alice"]?.version, 1)
        if case .unconfirmed = new.phase {} else { XCTFail("a refused code leaves the phone unconfirmed") }
        let replaced = await new.replaceConfirm(code: "123456")
        XCTAssertTrue(replaced, new.notice ?? "")
        XCTAssertEqual(new.phase, .confirmed)
        XCTAssertEqual(server.keys["acc_alice"]?.version, 2)
        // …says nothing of the new one, which no code opens yet (N9 of the keys review).
        new.protects(true)
        try await eventually("asked anew for the new key") { new.shouldKeepAccess }
        new.keepAccessClosed()
        XCTAssertFalse(new.shouldKeepAccess)

        // The old phone finds its key replaced on its next start and waits to be confirmed again.
        old.teardown()
        old.start(account: "acc_alice", enabled: true)
        try await eventually("the old phone is unconfirmed now") { if case .unconfirmed = old.phase { return true }; return false }
    }

    // MARK: Nothing goes on the service's word

    /// A phone that has read and written: its chats' archive, its groups' database, whose keys it knows.
    private struct Lived {
        let server: FakeKeysServer, store: KeysStore, vault: MemoryKeyVault, folder: URL
        var account: URL { folder.appendingPathComponent(KeysAPI.hex(Data("acc_alice".utf8))) }
        func place(_ keys: DeviceKeys) -> URL { keys.place.map { account.appendingPathComponent($0) } ?? account }
    }

    private func lived() async throws -> Lived {
        let server = FakeKeysServer(), vault = MemoryKeyVault()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        let store = phone(server, "acc_alice", "s1", vault: vault, folder: folder)
        store.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed") { store.phase == .confirmed }
        let lived = Lived(server: server, store: store, vault: vault, folder: folder)
        store.markVerified(peer: "acc_bob", key: Data(repeating: 5, count: 32))
        store.sealedArchive()?.setNote("drafts", Data("черновик".utf8))
        var state = SealedChatsState()
        state.pins = ["acc_bob": Data(repeating: 5, count: 32)]; state.past = ["acc_bob": [Data(repeating: 4, count: 32)]]
        state.closed = ["group": 100]; state.cursors = ["group": 7]
        FileSealedChatsStorage(url: lived.place(try XCTUnwrap(vault.load("acc_alice")?.current)).appendingPathComponent("chats.json")).save(state)
        return lived
    }

    /// «Продолжить без сверки» takes the mark of the key before, and only once that is kept.
    func testGoingOnUnverifiedTakesTheMarkOnlyWhenItIsKept() async throws {
        let server = FakeKeysServer(), vault = FailingKeyVault()
        let store = phone(server, "acc_alice", "s1", vault: vault)
        let before = Data(repeating: 5, count: 32), now = Data(repeating: 6, count: 32)
        XCTAssertFalse(store.goOnUnverified(peer: "acc_bob", under: now), "no keys here")
        store.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed") { store.phase == .confirmed }
        XCTAssertTrue(store.goOnUnverified(peer: "acc_bob", under: now), "never verified: nothing to take")
        XCTAssertNil(store.verifiedKey("acc_bob"))

        store.markVerified(peer: "acc_bob", key: before)
        let revision = store.verifiedRevision
        vault.fails = true
        XCTAssertFalse(store.goOnUnverified(peer: "acc_bob", under: now))
        XCTAssertEqual(store.verifiedKey("acc_bob"), before, "not kept: the chat still waits")
        XCTAssertEqual(store.verifiedRevision, revision)
        vault.fails = false
        XCTAssertTrue(store.goOnUnverified(peer: "acc_bob", under: now))
        XCTAssertNil(store.verifiedKey("acc_bob"))
        XCTAssertNil(try vault.load("acc_alice")?.current?.verified["acc_bob"])
        XCTAssertEqual(store.verifiedRevision, revision + 1)

        // Compared meanwhile: the mark of the new key is not taken.
        store.markVerified(peer: "acc_bob", key: now)
        XCTAssertTrue(store.goOnUnverified(peer: "acc_bob", under: now))
        XCTAssertEqual(store.verifiedKey("acc_bob"), now)
    }

    /// Confirms `store` with the account's key as it is now, from a backup under a fresh code.
    private func restored(_ store: KeysStore, _ server: FakeKeysServer, from other: KeysStore) async throws {
        let code = try XCTUnwrap(other.newRecoveryCode())
        let saved = await other.saveRecoveryCode(code)
        XCTAssertTrue(saved, other.notice ?? "")
        let done = await store.restore(code: code)
        XCTAssertTrue(done, store.notice ?? "")
        XCTAssertEqual(store.phase, .confirmed)
    }

    private func unconfirmed(_ store: KeysStore) async throws {
        try await eventually("waits to be confirmed") { if case .unconfirmed = store.phase { return true }; return false }
    }

    func testAnotherKeySetsThisDeviceAsideWholeAndConfirmingItGivesEverythingBack() async throws {
        let old = try await lived()
        let before = try XCTUnwrap(old.vault.load("acc_alice")?.current)
        let other = phone(old.server, "acc_alice", "s2")
        other.start(account: "acc_alice", enabled: true)
        try await unconfirmed(other)
        _ = await other.replaceStart(password: "x")
        let replaced = await other.replaceConfirm(code: "123456")
        XCTAssertTrue(replaced)

        // It is not used, and nothing of it is gone.
        old.store.teardown()
        old.store.start(account: "acc_alice", enabled: true)
        try await unconfirmed(old.store)
        XCTAssertNil(old.store.sealedArchive())
        XCTAssertNil(old.store.deviceID)
        XCTAssertEqual(try old.vault.load("acc_alice")?.current, before)

        // Confirmed again, it is another device with the same archive, and knows people as before.
        try await restored(old.store, old.server, from: other)
        let record = try XCTUnwrap(old.vault.load("acc_alice")), now = try XCTUnwrap(record.current)
        XCTAssertNotEqual(now.deviceID, before.deviceID)
        XCTAssertEqual(now.accountKeyVersion, 2)
        XCTAssertEqual(record.past, [before])
        XCTAssertNil(record.staged)
        XCTAssertEqual(old.store.sealedArchive()?.note("drafts"), Data("черновик".utf8))
        XCTAssertEqual(old.store.verifiedKey("acc_bob"), Data(repeating: 5, count: 32))
        let trust = FileSealedChatsStorage(url: old.place(now).appendingPathComponent("chats.json")).load()
        XCTAssertEqual(trust.pins, ["acc_bob": Data(repeating: 5, count: 32)])
        XCTAssertEqual(trust.past, ["acc_bob": [Data(repeating: 4, count: 32)]])
        XCTAssertEqual(trust.closed, ["group": 100])
        XCTAssertEqual(trust.cursors, [:], "its places in the logs are its own")
        // The groups of before still open with what is kept of the earlier device.
        XCTAssertNoThrow(try MlsDevice.open(path: old.place(before).appendingPathComponent("device.db").path, storageKey: before.storageKey))

        // A restart uses the new one; signing out leaves nothing.
        let again = phone(old.server, "acc_alice", "s1", vault: old.vault, folder: old.folder)
        again.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed after a restart") { again.phase == .confirmed }
        XCTAssertEqual(again.deviceID, KeysAPI.hex(now.deviceID))
        XCTAssertEqual(again.sealedArchive()?.note("drafts"), Data("черновик".utf8))
        again.forget(account: "acc_alice")
        XCTAssertNil(try old.vault.load("acc_alice"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.account.path))
    }

    /// The service forgot the device, or the key, by mistake: once it answers as before, so does the phone.
    func testAMistakeOfTheServiceMendsItself() async throws {
        let old = try await lived()
        let devices = old.server.devices, keys = old.server.keys, id = old.store.deviceID
        old.server.devices = []
        old.store.teardown()
        old.store.start(account: "acc_alice", enabled: true)
        try await unconfirmed(old.store)
        old.server.devices = devices; old.server.keys = [:]
        old.store.retry()
        try await eventually("no key is no reason to make another") { if case .failed = old.store.phase { return true }; return false }
        XCTAssertTrue(old.server.keys.isEmpty)
        old.server.keys = keys
        old.store.retry()
        try await eventually("confirmed again") { old.store.phase == .confirmed }
        XCTAssertEqual(old.store.deviceID, id)
        XCTAssertEqual(old.store.sealedArchive()?.note("drafts"), Data("черновик".utf8))
    }

    /// N8 (the keys review): a 200 that lacks the fields is a broken answer, not «no key» and not «no
    /// devices». Nothing is set aside or made anew; the device waits and comes back whole when the answers are right.
    func testAnAnswerWithoutItsFieldsChangesNothing() async throws {
        let old = try await lived()
        let id = old.store.deviceID, keys = old.server.keys
        for broken in ["GET /keys/account", "GET /keys/devices"] {
            old.server.broken = [broken]
            old.server.requests = []
            old.store.teardown()
            old.store.start(account: "acc_alice", enabled: true)
            try await eventually("\(broken) without its fields is a failure") { if case .failed = old.store.phase { return true }; return false }
            XCTAssertFalse(old.server.requests.contains("POST /keys/account"), "\(broken): no new key")
            XCTAssertEqual(old.server.keys["acc_alice"]?.key, keys["acc_alice"]?.key)
            old.server.broken = []
            old.store.retry()
            try await eventually("confirmed again after \(broken)") { old.store.phase == .confirmed }
            XCTAssertEqual(old.store.deviceID, id)
            XCTAssertEqual(old.store.sealedArchive()?.note("drafts"), Data("черновик".utf8))
        }
    }

    /// What the service surely refused goes; what this phone was stays.
    func testARefusedDeviceLeavesEverythingAsItWas() async throws {
        let old = try await lived()
        let devices = old.server.devices
        let code = try XCTUnwrap(old.store.newRecoveryCode())
        _ = await old.store.saveRecoveryCode(code)
        old.server.devices = []
        old.store.teardown()
        old.store.start(account: "acc_alice", enabled: true)
        try await unconfirmed(old.store)
        // The session has its device after all, and the service is one that gives its place to no other.
        old.server.devices = devices
        old.server.replacesOwn = false
        let before = try old.vault.load("acc_alice")
        let done = await old.store.restore(code: code)
        XCTAssertFalse(done)
        XCTAssertEqual(old.store.notice, "refused")
        XCTAssertEqual(try old.vault.load("acc_alice"), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: old.account.appendingPathComponent("devices").path).count, 1)
        old.store.retry()
        try await eventually("confirmed again") { old.store.phase == .confirmed }
    }

    /// The same with the service as it is now: the device the code certifies takes the place of the session's own one, and
    /// what this phone was stays beside it with all it had.
    func testTheCodeTakesThePlaceOfTheSessionsOwnDevice() async throws {
        let old = try await lived()
        let devices = old.server.devices
        let code = try XCTUnwrap(old.store.newRecoveryCode())
        _ = await old.store.saveRecoveryCode(code)
        old.server.devices = []
        old.store.teardown()
        old.store.start(account: "acc_alice", enabled: true)
        try await unconfirmed(old.store)
        old.server.devices = devices
        let before = try XCTUnwrap(old.vault.load("acc_alice")?.current)
        let done = await old.store.restore(code: code)
        XCTAssertTrue(done, old.store.notice ?? "")
        XCTAssertEqual(old.store.phase, .confirmed)
        let record = try XCTUnwrap(old.vault.load("acc_alice")), now = try XCTUnwrap(record.current)
        XCTAssertNotEqual(now.deviceID, before.deviceID)
        XCTAssertEqual(old.server.devices.filter { $0.revocation == nil && !$0.replaced }.map(\.id), [now.deviceID])
        XCTAssertEqual(old.server.ended, [], "the session goes on")
        XCTAssertEqual(record.past, [before])
        XCTAssertNil(record.staged)
        XCTAssertNoThrow(try MlsDevice.open(path: old.place(before).appendingPathComponent("device.db").path, storageKey: before.storageKey))
        XCTAssertEqual(old.store.sealedArchive()?.note("drafts"), Data("черновик".utf8))
        XCTAssertEqual(old.store.verifiedKey("acc_bob"), Data(repeating: 5, count: 32))
        old.store.retry()
        try await eventually("the same one at the next start") { old.store.phase == .confirmed }
        XCTAssertEqual(old.store.deviceID, KeysAPI.hex(now.deviceID))
    }

    // MARK: The recovery code's hour (В2)

    /// A code that is there is replaced an hour after it began, with Face ID at the start and at the change.
    func testARecoveryCodeChangesAnHourAfterItBegan() async throws {
        let server = FakeKeysServer()
        let store = try await confirmedPhone(server)
        var asked: [String] = []
        store.confirmOwner = { asked.append($0); return true }
        let first = try XCTUnwrap(store.newRecoveryCode())
        let firstSaved = await store.saveRecoveryCode(first)
        XCTAssertTrue(firstSaved)
        XCTAssertTrue(asked.isEmpty, "the first code is part of setting up")
        let firstReady = await store.prepareRecoveryChange()
        XCTAssertTrue(firstReady, "a service that does not ask lets it be now")
        let replaced = await store.saveRecoveryCode(try XCTUnwrap(store.newRecoveryCode()))
        XCTAssertTrue(replaced)
        XCTAssertEqual(asked.count, 1, "asked once for the whole change")
        asked = []

        server.backupWaits = true
        let notYet = await store.prepareRecoveryChange()
        XCTAssertFalse(notYet)
        XCTAssertEqual(store.backupWait?.kind, .backup)
        XCTAssertEqual(asked.count, 1, "Face ID when the hour begins")
        let stillNot = await store.prepareRecoveryChange()
        XCTAssertFalse(stillNot)
        XCTAssertEqual(asked.count, 1, "not again while it goes on")

        server.backupWaitOver = true
        let ready = await store.prepareRecoveryChange()
        XCTAssertTrue(ready)
        let saved = await store.saveRecoveryCode(try XCTUnwrap(store.newRecoveryCode()))
        XCTAssertTrue(saved)
        XCTAssertEqual(asked.count, 2, "and Face ID at the change")
        XCTAssertNil(store.backupWait)

        // Refused: nothing begins.
        store.confirmOwner = { _ in false }
        server.backupWaitOver = false
        let before = server.backupWaitStarted
        let refused = await store.prepareRecoveryChange()
        XCTAssertFalse(refused)
        XCTAssertEqual(server.backupWaitStarted, before)
    }

    // MARK: A replacement that waits (package Г)

    /// Without a confirmed device the new key waits 7 days on the service: the phone keeps it staged through restarts, and
    /// takes it once the wait is over.
    func testANewKeyThatWaitsIsKeptAndTakenWhenTheDaysAreOver() async throws {
        let server = FakeKeysServer(), vault = MemoryKeyVault(), folder = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        let first = try await confirmedPhone(server)
        server.waitsKeys = true
        let old = server.keys["acc_alice"]?.key
        let store = try await replacing(server, vault: vault, folder: folder)
        let done = await store.replaceConfirm(code: "123456")
        XCTAssertTrue(done, store.notice ?? "")
        XCTAssertNotNil(store.keyWait)
        XCTAssertFalse(store.awaitingReplaceCode)
        XCTAssertEqual(server.keys["acc_alice"]?.key, old, "nothing changes on the service yet")
        let staged = try XCTUnwrap(heldKey(vault) { $0.staged })

        // A restart: the check does not cancel what waits.
        store.teardown()
        let again = phone(server, "acc_alice", "s2", vault: vault, folder: folder)
        again.start(account: "acc_alice", enabled: true)
        try await unconfirmed(again)
        XCTAssertEqual(server.keyWaits.count, 1)
        XCTAssertNotNil(again.keyWait)
        XCTAssertEqual(try heldKey(vault) { $0.staged }, staged)

        server.finishWaits()
        again.retry()
        try await eventually("the new key is this phone's") { again.phase == .confirmed }
        XCTAssertNil(again.keyWait)
        XCTAssertEqual(try heldKey(vault) { $0.current }, staged)
        XCTAssertEqual(server.keys["acc_alice"]?.key, staged)
        _ = first
    }

    /// Stopped by a confirmed device, or taken back here: the key made for it goes, and the phone still waits to be
    /// confirmed.
    func testAWaitStoppedElsewhereOrHereDropsItsKey() async throws {
        for here in [false, true] {
            let server = FakeKeysServer(), vault = MemoryKeyVault(), folder = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
            _ = try await confirmedPhone(server)
            server.waitsKeys = true
            let store = try await replacing(server, vault: vault, folder: folder)
            let done = await store.replaceConfirm(code: "123456")
            XCTAssertTrue(done, store.notice ?? "")
            if here {
                let cancelled = await store.cancelKeyWait()
                XCTAssertTrue(cancelled, store.notice ?? "")
            } else {
                server.keyWaits = [:]
                store.retry()
            }
            try await eventually("the wait is gone") { store.keyWait == nil }
            try await unconfirmed(store)
            XCTAssertTrue(server.keyWaits.isEmpty)
            XCTAssertNil(try vault.load("acc_alice")?.staged)
        }
    }

    // MARK: A replacement without an answer

    private func replacing(_ server: FakeKeysServer, vault: MemoryKeyVault, folder: URL) async throws -> KeysStore {
        let store = phone(server, "acc_alice", "s2", vault: vault, folder: folder)
        store.start(account: "acc_alice", enabled: true)
        try await unconfirmed(store)
        let started = await store.replaceStart(password: "x")
        XCTAssertTrue(started)
        return store
    }

    private func heldKey(_ vault: MemoryKeyVault, _ keys: (AccountKeys) -> DeviceKeys?) throws -> Data? {
        try vault.load("acc_alice").flatMap(keys).map { try AccountKey.fromSeed(seed: $0.accountSeed).publicKey() }
    }

    func testALostAnswerToTheReplacementIsFoundOut() async throws {
        let server = FakeKeysServer(), vault = MemoryKeyVault(), folder = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        _ = try await confirmedPhone(server)
        let store = try await replacing(server, vault: vault, folder: folder)
        server.loseAnswer = "POST /keys/account/replace/confirm"
        let done = await store.replaceConfirm(code: "123456")
        XCTAssertTrue(done, store.notice ?? "")
        XCTAssertEqual(store.phase, .confirmed)
        XCTAssertEqual(try heldKey(vault) { $0.current }, server.keys["acc_alice"]?.key)
    }

    /// Nothing answers for a while: the same key goes again, with the code that the first request may have used up.
    func testTheSameKeyGoesWithEveryTry() async throws {
        let server = FakeKeysServer(), vault = MemoryKeyVault(), folder = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        _ = try await confirmedPhone(server)
        for arrives in [true, false] {
            let store = try await replacing(server, vault: vault, folder: folder)
            if arrives { server.loseAnswer = "POST /keys/account/replace/confirm" }
            else { server.unreachable["POST /keys/account/replace/confirm"] = 503 }
            server.unreachable["GET /keys/devices"] = 0
            let lost = await store.replaceConfirm(code: "123456")
            XCTAssertFalse(lost)
            XCTAssertNotNil(store.notice)
            let staged = try XCTUnwrap(heldKey(vault) { $0.staged })
            XCTAssertEqual(server.keys["acc_alice"]?.key == staged, arrives, "only the service knows, and the phone holds the key")
            // A wrong code and a refusal change nothing of that.
            server.unreachable = [:]
            if !arrives {
                let wrong = await store.replaceConfirm(code: "000000")
                XCTAssertFalse(wrong)
                XCTAssertEqual(try heldKey(vault) { $0.staged }, staged)
            }
            let done = await store.replaceConfirm(code: "123456")
            XCTAssertTrue(done, store.notice ?? "")
            XCTAssertEqual(server.keys["acc_alice"]?.key, staged)
            XCTAssertEqual(try heldKey(vault) { $0.current }, staged)
            server.deliverLate()
            XCTAssertEqual(server.keys["acc_alice"]?.key, staged, "the first request, late, changes nothing")
            // The next round is another replacement, by this same phone's session made new.
            store.forget(account: "acc_alice")
            server.devices.removeAll { $0.session == "s2" }
        }
    }

    func testARestartFindsOutWhatBecameOfTheReplacement() async throws {
        for arrives in [true, false] {
            let server = FakeKeysServer(), vault = MemoryKeyVault(), folder = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
            let first = try await confirmedPhone(server)
            let store = try await replacing(server, vault: vault, folder: folder)
            if arrives { server.loseAnswer = "POST /keys/account/replace/confirm" } else { server.unreachable["POST /keys/account/replace/confirm"] = 0 }
            server.unreachable["GET /keys/devices"] = 0
            _ = await store.replaceConfirm(code: "123456")
            let staged = try XCTUnwrap(heldKey(vault) { $0.staged })
            store.teardown()

            // The service does not answer: the key stays.
            server.unreachable = ["POST /keys/account/replace/cancel": 500]
            let again = phone(server, "acc_alice", "s2", vault: vault, folder: folder)
            again.start(account: "acc_alice", enabled: true)
            try await eventually("nothing is known yet") { if case .failed = again.phase { return true }; return false }
            XCTAssertEqual(try heldKey(vault) { $0.staged }, staged)
            // Nor does it go when the service says there is no key at all.
            server.unreachable = [:]
            let key = server.keys.removeValue(forKey: "acc_alice")
            again.retry()
            try await eventually("that is no answer") { if case .failed = again.phase { return true }; return false }
            XCTAssertEqual(try heldKey(vault) { $0.staged }, staged)

            server.keys["acc_alice"] = key
            again.retry()
            if arrives {
                try await eventually("the new key is this phone's") { again.phase == .confirmed }
                XCTAssertEqual(try heldKey(vault) { $0.current }, staged)
                XCTAssertEqual(server.keys["acc_alice"]?.key, staged)
            } else {
                try await unconfirmed(again)
                XCTAssertNil(try vault.load("acc_alice")?.staged)
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent(KeysAPI.hex(Data("acc_alice".utf8)) + "/devices").path), [])
                server.deliverLate()
                XCTAssertEqual(server.keys["acc_alice"]?.version, 1, "cancelled, it does nothing when it comes late")
                // And the phone can be confirmed as any other.
                try await restored(again, server, from: first)
            }
        }
    }

    /// Another device replaced the key first: the one made here can never be taken.
    func testAReplacementThatLostTheRaceMakesItsKeyAnew() async throws {
        let server = FakeKeysServer(), vault = MemoryKeyVault(), folder = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        _ = try await confirmedPhone(server)
        let store = try await replacing(server, vault: vault, folder: folder)
        let wrong = await store.replaceConfirm(code: "000000")
        XCTAssertFalse(wrong)
        let staged = try XCTUnwrap(heldKey(vault) { $0.staged })
        let winner = phone(server, "acc_alice", "s3")
        winner.start(account: "acc_alice", enabled: true)
        try await unconfirmed(winner)
        _ = await winner.replaceStart(password: "x")
        _ = await winner.replaceConfirm(code: "123456")
        XCTAssertEqual(server.keys["acc_alice"]?.version, 2)
        let done = await store.replaceConfirm(code: "123456")
        XCTAssertTrue(done, store.notice ?? "")
        XCTAssertEqual(server.keys["acc_alice"]?.version, 3)
        XCTAssertNotEqual(server.keys["acc_alice"]?.key, staged)
    }

    /// Two ways of confirming at once, by a grant and by the recovery code, find the same staged device: what one of
    /// them learns of it is not done to the device the other has staged since.
    func testWhatIsLearnedOfOneStagedDeviceIsNotDoneToAnother() async throws {
        let server = FakeKeysServer(), vault = MemoryKeyVault(), folder = FileManager.default.temporaryDirectory.appendingPathComponent("keys-\(UUID().uuidString)")
        let first = try await confirmedPhone(server)
        let code = try XCTUnwrap(first.newRecoveryCode())
        let saved = await first.saveRecoveryCode(code)
        XCTAssertTrue(saved)
        let store = try await replacing(server, vault: vault, folder: folder)
        server.unreachable = ["POST /keys/account/replace/confirm": 0, "GET /keys/devices": 0]
        _ = await store.replaceConfirm(code: "123456")
        XCTAssertNotNil(try heldKey(vault) { $0.staged })
        server.unreachable = [:]

        // The grant's way asks first and hears last; by then the code's has staged its own device and asks to add it.
        var cancelled = 0, adding = false
        server.before = { request in
            if request == "POST /keys/account/replace/cancel" {
                cancelled += 1
                if cancelled == 1 { for _ in 0..<2_000 where !adding { try? await Task.sleep(nanoseconds: 1_000_000) } }
            } else if request == "POST /keys/devices", !adding {
                adding = true
                for _ in 0..<2_000 { if case .failed = store.link { break }; try? await Task.sleep(nanoseconds: 1_000_000) }
            }
        }
        store.startLink()
        try await eventually("its QR shows") { self.qr(store) != nil }
        first.scan(try XCTUnwrap(qr(store)))
        try await eventually("the first phone asks") { if case .asking = first.approve { return true }; return false }
        first.confirmApproval()
        try await eventually("the grant came") { cancelled == 1 }
        let restored = await store.restore(code: code)
        XCTAssertTrue(restored, store.notice ?? "")
        XCTAssertEqual(cancelled, 2)
        XCTAssertEqual(store.phase, .confirmed)
        XCTAssertNotNil(store.sealedArchive())
        let kept = try XCTUnwrap(try vault.load("acc_alice"))
        XCTAssertNil(kept.staged)
        XCTAssertTrue(server.devices.contains { $0.id == kept.current?.deviceID })
    }

    /// The keychain cannot be written (a locked phone): the service has the device, and the next try finds it.
    func testAFailureToSaveLosesNothing() async throws {
        final class Failing: KeyVault, @unchecked Sendable {
            let inner = MemoryKeyVault()
            var fails: (AccountKeys) -> Bool = { _ in false }
            func load(_ account: String) throws -> AccountKeys? { try inner.load(account) }
            func save(_ keys: AccountKeys) throws { if fails(keys) { throw ApiError(message: "locked", status: 0) }; try inner.save(keys) }
            func clear(_ account: String) throws { try inner.clear(account) }
        }
        let server = FakeKeysServer(), vault = Failing()
        let store = phone(server, "acc_alice", "s1", vault: vault)
        vault.fails = { $0.staged != nil }
        store.start(account: "acc_alice", enabled: true)
        try await eventually("not saved") { if case .failed = store.phase { return true }; return false }
        XCTAssertTrue(server.keys.isEmpty, "nothing is sent before it is saved")
        XCTAssertFalse(server.requests.contains("POST /keys/account"))
        vault.fails = { $0.current != nil }
        store.retry()
        try await eventually("not saved again") { server.devices.count == 1 && { if case .failed = store.phase { return true }; return false }() }
        vault.fails = { _ in false }
        store.retry()
        try await eventually("found out") { store.phase == .confirmed }
        XCTAssertEqual(server.devices.map { KeysAPI.hex($0.id) }, [try XCTUnwrap(store.deviceID)])
    }

    /// What an earlier build kept is one device in the account's own folder: it goes on, and so does its archive.
    func testTheKeysOfAnEarlierBuildAreReadAsTheyWere() async throws {
        let old = try await lived()
        var kept = try XCTUnwrap(old.vault.load("acc_alice")?.current)
        old.store.teardown()
        for name in ["device.db", "device.db-wal", "device.db-shm", "chats.json"] where FileManager.default.fileExists(atPath: old.place(kept).appendingPathComponent(name).path) {
            try FileManager.default.moveItem(at: old.place(kept).appendingPathComponent(name), to: old.account.appendingPathComponent(name))
        }
        let archive = try XCTUnwrap(try old.vault.load("acc_alice")?.archiveKey)
        XCTAssertEqual(archive, kept.storageKey)
        kept.place = nil
        // The item as it was written then.
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var read = try AccountKeys.decode(try encoder.encode(kept))
        XCTAssertEqual(read.current, kept); XCTAssertNil(read.staged); XCTAssertEqual(read.archiveKey, kept.storageKey)
        XCTAssertEqual(try AccountKeys.decode(try encoder.encode(read)), read, "and as it is written now")
        try old.vault.save(read)
        let store = phone(old.server, "acc_alice", "s1", vault: old.vault, folder: old.folder)
        store.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed") { store.phase == .confirmed }
        XCTAssertEqual(store.sealedArchive()?.note("drafts"), Data("черновик".utf8))
        store.teardown()

        // One whose registration was not answered: refused now, it goes, and the archive beside it stays.
        kept.pending = .device
        read = try AccountKeys.decode(try encoder.encode(kept))
        XCTAssertNil(read.current); XCTAssertEqual(read.staged, kept)
        try old.vault.save(read)
        old.server.devices = []
        old.server.keys["acc_alice"] = (2, try AccountKey.generate().publicKey())
        let changes = old.account.appendingPathComponent("changes")
        try FileManager.default.createDirectory(at: changes, withIntermediateDirectories: true)
        store.start(account: "acc_alice", enabled: true)
        try await unconfirmed(store)
        XCTAssertFalse(FileManager.default.fileExists(atPath: changes.path))
        XCTAssertNil(try old.vault.load("acc_alice")?.staged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.account.appendingPathComponent("device.db").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.account.appendingPathComponent("vault.db").path))
    }

    // MARK: Signing out of a phone that is not confirmed

    /// The kept keys may be all that opens the protected chats, so signing out promises nothing while this phone is not
    /// known to be confirmed: before the check, without a network, and after a refusal.
    func testSigningOutPromisesNothingWhileTheKeptDeviceIsNotConfirmed() async throws {
        let old = try await lived()
        old.store.teardown()
        XCTAssertEqual(KeysStore.signOutLoss(of: "acc_alice", in: old.vault), .unknown, "before there is a store")
        let store = phone(old.server, "acc_alice", "s1", vault: old.vault, folder: old.folder)
        XCTAssertEqual(store.phase, .off)
        XCTAssertEqual(store.signOutLoss(of: "acc_alice"), .unknown, "a store nobody started")

        old.server.unreachable["GET /keys/account"] = 0
        store.start(account: "acc_alice", enabled: true)
        XCTAssertEqual(store.phase, .checking)
        XCTAssertEqual(store.signOutLoss, .unknown)
        try await eventually("no network") { if case .failed = store.phase { return true }; return false }
        XCTAssertEqual(store.signOutLoss, .unknown)

        // The service refuses it, though the keys are here.
        old.server.unreachable = [:]
        old.server.devices = []
        store.retry()
        try await unconfirmed(store)
        XCTAssertEqual(store.signOutLoss, .unknown)
    }

    /// Its files are gone and the check cannot finish: the keychain still has the account key.
    func testSigningOutOfADamagedPhonePromisesNothing() async throws {
        let old = try await lived()
        let store = try installedAgain(old)
        old.server.unreachable["GET /keys/account"] = 0
        store.start(account: "acc_alice", enabled: true)
        try await eventually("no network") { if case .failed = store.phase { return true }; return false }
        XCTAssertEqual(store.signOutLoss, .unknown)
    }

    /// Garbage in the database, past its first page or from its first byte (B11): the file will never open again, and the phone
    /// takes its own place with the account key it kept, as after the app was installed again.
    func testAPhoneWithADamagedDatabaseConfirmsItself() async throws {
        for kept in [4096, 0] {
            let old = try await lived()
            let before = try XCTUnwrap(old.vault.load("acc_alice")?.current)
            old.store.teardown()
            try await damage(old, before, keeping: kept)
            // Without a network nothing is done yet, and nothing is lost.
            let record = try old.vault.load("acc_alice")
            old.server.unreachable["GET /keys/account"] = 0
            let store = phone(old.server, "acc_alice", "s1", vault: old.vault, folder: old.folder)
            store.start(account: "acc_alice", enabled: true)
            try await eventually("no network") { if case .failed = store.phase { return true }; return false }
            XCTAssertEqual(store.signOutLoss, .unknown)
            XCTAssertEqual(try old.vault.load("acc_alice"), record)

            old.server.unreachable = [:]
            store.retry()
            try await eventually("it confirms itself") { store.phase == .confirmed }
            XCTAssertEqual(store.signOutLoss, .unknown)
            let now = try XCTUnwrap(old.vault.load("acc_alice")?.current)
            XCTAssertNotEqual(now.deviceID, before.deviceID)
            XCTAssertEqual(now.accountSeed, before.accountSeed, "the account key is the same")
            XCTAssertEqual(now.accountKeyVersion, before.accountKeyVersion)
            XCTAssertEqual(old.server.keys["acc_alice"]?.version, 1)
            XCTAssertEqual(active(old.server), [now.deviceID])
            // What was not in that file is all here.
            XCTAssertEqual(store.sealedArchive()?.note("drafts"), Data("черновик".utf8))
            XCTAssertEqual(store.verifiedKey("acc_bob"), Data(repeating: 5, count: 32))
            // The earlier device is revoked, and its file is set aside, not deleted.
            try await eventually("revoked") { old.server.devices.first { $0.id == before.deviceID }?.revocation != nil }
            try await eventually("others can add it") { (old.server.packages["s1"]?.count ?? 0) == KeysStore.packagesKept }
            XCTAssertEqual(try old.vault.load("acc_alice")?.past.map(\.deviceID), [before.deviceID])
            XCTAssertTrue(FileManager.default.fileExists(atPath: old.place(before).appendingPathComponent("device.db").path))
            store.teardown()
        }
    }

    /// A file that cannot be read now is still this device's: nothing is made in its place, and it opens the next time.
    func testADatabaseThatCannotBeReadNowIsNotDamaged() async throws {
        let old = try await lived()
        let before = try XCTUnwrap(old.vault.load("acc_alice"))
        let file = old.place(try XCTUnwrap(before.current)).appendingPathComponent("device.db"), away = old.folder.appendingPathComponent("away.db")
        old.store.teardown()
        try await eventually("closed") { !FileManager.default.fileExists(atPath: file.path + "-wal") }
        try FileManager.default.moveItem(at: file, to: away)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        old.server.requests = []
        let store = phone(old.server, "acc_alice", "s1", vault: old.vault, folder: old.folder)
        store.start(account: "acc_alice", enabled: true)
        try await eventually("the check fails") { if case .failed = store.phase { return true }; return false }
        XCTAssertEqual(old.server.requests.filter { $0.hasPrefix("POST") }, [])
        XCTAssertEqual(try old.vault.load("acc_alice"), before)
        XCTAssertEqual(store.signOutLoss, .unknown)

        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: away, to: file)
        store.retry()
        try await eventually("confirmed") { store.phase == .confirmed }
        XCTAssertEqual(store.deviceID, before.current.map { KeysAPI.hex($0.deviceID) })
    }

    /// Disconnected from another device, a phone with a damaged database does not come back by itself.
    func testADisconnectedPhoneWithADamagedDatabaseDoesNotConfirmItself() async throws {
        let old = try await lived()
        let before = try XCTUnwrap(old.vault.load("acc_alice"))
        old.store.teardown()
        try await damage(old, try XCTUnwrap(before.current), keeping: 4096)
        old.server.devices = []
        let store = phone(old.server, "acc_alice", "s1", vault: old.vault, folder: old.folder)
        store.start(account: "acc_alice", enabled: true)
        try await unconfirmed(store)
        XCTAssertEqual(active(old.server), [])
        XCTAssertEqual(try old.vault.load("acc_alice"), before, "the account key is still here")
    }

    /// Garbage in the device's database past `kept` bytes.
    private func damage(_ old: Lived, _ keys: DeviceKeys, keeping kept: Int) async throws {
        let place = old.place(keys), file = place.appendingPathComponent("device.db")
        // Closed, the database is one file again; another is put in its place, not written over under its reader.
        try await eventually("closed") { !FileManager.default.fileExists(atPath: file.path + "-wal") }
        var bytes = try Data(contentsOf: file)
        XCTAssertGreaterThan(bytes.count, 8192)
        bytes = bytes.prefix(kept) + Data(repeating: 7, count: bytes.count - kept)
        for name in ["device.db", "device.db-shm"] { try? FileManager.default.removeItem(at: place.appendingPathComponent(name)) }
        try bytes.write(to: file)
    }

    func testSigningOutOfAPhoneNeverConfirmedLosesNothing() async throws {
        let server = FakeKeysServer()
        let first = try await confirmedPhone(server)
        let new = phone(server, "acc_alice", "s2")
        XCTAssertEqual(new.signOutLoss(of: "acc_alice"), .nothing)
        new.start(account: "acc_alice", enabled: true)
        try await unconfirmed(new)
        XCTAssertEqual(new.signOutLoss, .nothing)
        withExtendedLifetime(first) {}
    }

    func testSigningOutWithAKeychainThatCannotBeReadPromisesNothing() {
        struct Closed: KeyVault {
            func load(_ account: String) throws -> AccountKeys? { throw CocoaError(.fileReadUnknown) }
            func save(_ keys: AccountKeys) throws {}
            func clear(_ account: String) throws {}
        }
        XCTAssertEqual(KeysStore.signOutLoss(of: "acc_alice", in: Closed()), .unknown)
        XCTAssertEqual(KeysStore.signOutLoss(of: nil, in: MemoryKeyVault()), .unknown)
        XCTAssertEqual(KeysStore.signOutLoss(of: "acc_alice", in: MemoryKeyVault()), .nothing)
    }

    // MARK: The app deleted and installed again

    /// The phone after its app was deleted and installed again: the keychain and the session stayed, the files did not.
    private func installedAgain(_ old: Lived, session: String = "s1") throws -> KeysStore {
        old.store.teardown()
        try? FileManager.default.removeItem(at: old.folder)
        return phone(old.server, "acc_alice", session, vault: old.vault, folder: old.folder)
    }
    private func active(_ server: FakeKeysServer) -> [Data] { server.devices.filter { $0.revocation == nil && !$0.replaced }.map(\.id) }

    func testAnAppInstalledAgainConfirmsItself() async throws {
        let old = try await lived()
        let before = try XCTUnwrap(old.vault.load("acc_alice")?.current)
        let again = try installedAgain(old)
        var revokedHere = 0
        again.onRevoked = { revokedHere += 1 }
        old.server.requests = []
        again.start(account: "acc_alice", enabled: true)
        try await eventually("it confirms itself") { again.phase == .confirmed }
        let now = try XCTUnwrap(old.vault.load("acc_alice")?.current)
        XCTAssertNotEqual(now.deviceID, before.deviceID)
        XCTAssertEqual(now.accountSeed, before.accountSeed)
        XCTAssertGreaterThan(try deviceCertRead(cert: now.cert).createdAt, try deviceCertRead(cert: before.cert).createdAt)
        XCTAssertEqual(active(old.server), [now.deviceID])
        XCTAssertFalse(old.server.requests.contains { $0.contains("/keys/links") }, "nobody else is asked")

        // The earlier one is revoked with the account key's signature, the session goes on, and nothing of it is kept.
        try await eventually("the earlier device is let go of") { (try? old.vault.load("acc_alice"))??.past.isEmpty == true }
        let revocation = try XCTUnwrap(old.server.devices.first { $0.id == before.deviceID }?.revocation)
        XCTAssertEqual(try revocationRead(revocation: revocation).deviceId, before.deviceID)
        XCTAssertEqual(old.server.ended, [])
        XCTAssertEqual(revokedHere, 1, "the protected chats remove it now")
        XCTAssertEqual(again.confirmedDevices, [KeysAPI.hex(now.deviceID)])
        try await eventually("others can add it") { (old.server.packages["s1"]?.count ?? 0) == KeysStore.packagesKept }

        // What the keychain knew is known; the archive begins anew and opens.
        XCTAssertEqual(again.verifiedKey("acc_bob"), Data(repeating: 5, count: 32))
        XCTAssertNotNil(again.sealedArchive())

        // The next launch is the same device.
        again.teardown()
        let next = phone(old.server, "acc_alice", "s1", vault: old.vault, folder: old.folder)
        next.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed") { next.phase == .confirmed }
        XCTAssertEqual(next.deviceID, KeysAPI.hex(now.deviceID))
        XCTAssertEqual(old.server.devices.count, 2)

        // And again: every time the place is taken anew, and nothing piles up.
        next.teardown()
        let third = try installedAgain(old)
        third.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed once more") { third.phase == .confirmed }
        try await eventually("nothing is left of it") { (try? old.vault.load("acc_alice"))??.past.isEmpty == true }
        XCTAssertEqual(active(old.server).count, 1)
    }

    /// The person signed in again: the earlier device is of another session, which ends with it.
    func testAnAppInstalledAgainInANewSessionConfirmsItself() async throws {
        let old = try await lived()
        let again = try installedAgain(old, session: "s2")
        again.start(account: "acc_alice", enabled: true)
        try await eventually("it confirms itself") { again.phase == .confirmed }
        try await eventually("the earlier device is let go of") { (try? old.vault.load("acc_alice"))??.past.isEmpty == true }
        XCTAssertEqual(active(old.server), [try XCTUnwrap(old.vault.load("acc_alice")?.current).deviceID])
        XCTAssertEqual(old.server.ended, ["s1"])
    }

    /// Disconnected from another device, the phone does not come back by itself — neither while its revocation is listed
    /// nor after the 30 days, when the service lists nothing of it.
    func testADisconnectedPhoneInstalledAgainDoesNotConfirmItself() async throws {
        let old = try await lived()
        let before = try XCTUnwrap(old.vault.load("acc_alice"))
        let id = try XCTUnwrap(before.current).deviceID
        let secret = try AccountKey.fromSeed(seed: try XCTUnwrap(before.current).accountSeed)
        old.server.devices[0].revocation = try secret.revoke(accountId: "acc_alice", accountKeyVersion: 1, deviceId: id, revokedAt: 5)
        let again = try installedAgain(old, session: "s2")
        again.start(account: "acc_alice", enabled: true)
        try await unconfirmed(again)
        XCTAssertEqual(active(old.server), [])
        old.server.devices = []
        again.retry()
        try await eventually("checked again") { again.phase == .checking }
        try await unconfirmed(again)
        XCTAssertEqual(old.server.devices.count, 0)
        XCTAssertFalse(old.server.requests.contains("POST /keys/devices"))
        XCTAssertEqual(try old.vault.load("acc_alice"), before, "nothing is gone on the service's word")
    }

    func testAPhoneOfAnEarlierKeyInstalledAgainDoesNotConfirmItself() async throws {
        let old = try await lived()
        let before = try XCTUnwrap(old.vault.load("acc_alice"))
        let other = phone(old.server, "acc_alice", "s2")
        other.start(account: "acc_alice", enabled: true)
        try await unconfirmed(other)
        _ = await other.replaceStart(password: "x")
        let replaced = await other.replaceConfirm(code: "123456")
        XCTAssertTrue(replaced)
        // Even if the service still lists the earlier device as one that counts.
        for lists in [false, true] {
            if lists { old.server.devices[0].revocation = nil }
            let again = try installedAgain(old)
            again.start(account: "acc_alice", enabled: true)
            try await eventually("it goes the ordinary way") { if case .unconfirmed(let state) = again.phase { return state.replaced && state.otherDevices == 1 }; return false }
            XCTAssertEqual(try old.vault.load("acc_alice"), before)
            again.teardown()
        }
        XCTAssertFalse(old.server.requests.contains("POST /keys/devices"))
    }

    func testALostAnswerToTheComebackIsNotAnotherDevice() async throws {
        let old = try await lived()
        let again = try installedAgain(old)
        old.server.loseAnswer = "POST /keys/devices"
        again.start(account: "acc_alice", enabled: true)
        try await eventually("the answer is lost") { if case .failed = again.phase { return true }; return false }
        let staged = try XCTUnwrap(old.vault.load("acc_alice")?.staged)
        XCTAssertEqual(active(old.server), [staged.deviceID], "the service has it")
        again.retry()
        try await eventually("the same device") { again.phase == .confirmed }
        XCTAssertEqual(again.deviceID, KeysAPI.hex(staged.deviceID))
        try await eventually("the first one is let go of") { (try? old.vault.load("acc_alice"))??.past.isEmpty == true }
        XCTAssertEqual(old.server.devices.count, 2)

        // Deleted once more before the answer: the device nobody has the keys of gives way as well.
        again.teardown()
        let third = try installedAgain(old)
        old.server.loseAnswer = "POST /keys/devices"
        third.start(account: "acc_alice", enabled: true)
        try await eventually("the answer is lost again") { if case .failed = third.phase { return true }; return false }
        let fourth = try installedAgain(old)
        third.teardown()
        fourth.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed") { fourth.phase == .confirmed }
        try await eventually("nothing is left of them") { (try? old.vault.load("acc_alice"))??.past.isEmpty == true }
        XCTAssertEqual(active(old.server), [try XCTUnwrap(old.vault.load("acc_alice")?.current).deviceID])
        XCTAssertEqual(old.server.ended, [])
    }

    /// Without a network nothing changes, at whatever request it is lost; a request that arrives late changes nothing either.
    func testWithoutANetworkTheComebackWaits() async throws {
        let old = try await lived()
        let before = try XCTUnwrap(old.vault.load("acc_alice")?.current)
        let again = try installedAgain(old)
        for path in ["GET /keys/account", "GET /keys/devices", "POST /keys/devices"] {
            old.server.unreachable = [path: 0]
            again.retry()
            if again.phase == .off { again.start(account: "acc_alice", enabled: true) }
            try await eventually("no network") { if case .failed = again.phase { return true }; return false }
            XCTAssertEqual(try old.vault.load("acc_alice")?.current, before)
            XCTAssertEqual(active(old.server), [before.deviceID])
        }
        old.server.unreachable = [:]
        // Both at once, as two connections of the chat would: one device.
        again.retry(); again.retry()
        try await eventually("the network is back") { again.phase == .confirmed }
        let now = try XCTUnwrap(again.deviceID)
        old.server.deliverLate()
        XCTAssertEqual(active(old.server).map(KeysAPI.hex), [now])
        XCTAssertEqual(old.server.devices.count, 2)
    }

    /// A service from before refuses a second device in the session: as before, but the phone is not sent to itself.
    func testAServiceThatDoesNotKnowItLeavesTheOrdinaryWay() async throws {
        let old = try await lived()
        old.server.replacesOwn = false
        let before = try XCTUnwrap(old.vault.load("acc_alice"))
        let again = try installedAgain(old)
        again.start(account: "acc_alice", enabled: true)
        try await unconfirmed(again)
        XCTAssertEqual(again.phase, .unconfirmed(.init(otherDevices: 0, hasBackup: false)))
        XCTAssertEqual(try old.vault.load("acc_alice"), before)
        XCTAssertEqual(active(old.server), [try XCTUnwrap(before.current).deviceID])
        old.server.replacesOwn = true
        again.retry()
        try await eventually("confirmed once the service can") { again.phase == .confirmed }
    }

    /// The signed revocation is not taken in the first day after a sign-in by QR: it goes at a later start.
    func testTheSignedRevocationIsSentLater() async throws {
        let old = try await lived()
        let before = try XCTUnwrap(old.vault.load("acc_alice")?.current)
        let again = try installedAgain(old)
        old.server.unreachable = ["POST /keys/devices/revoke": 409]
        again.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed") { again.phase == .confirmed }
        try await eventually("refused") { old.server.requests.contains("POST /keys/devices/revoke") }
        try await eventually("the rest goes on") { (old.server.packages["s1"]?.count ?? 0) > 0 }
        XCTAssertEqual(try old.vault.load("acc_alice")?.past.map(\.deviceID), [before.deviceID])
        old.server.unreachable = [:]
        again.teardown()
        again.start(account: "acc_alice", enabled: true)
        try await eventually("signed") { old.server.devices.first { $0.id == before.deviceID }?.revocation != nil }
        try await eventually("let go of") { (try? old.vault.load("acc_alice"))??.past.isEmpty == true }
    }

    /// The phone's clock is behind the service's: the revocation is still after all the earlier device wrote. A service
    /// that names a time far ahead moves it by a day at most.
    func testTheRevocationIsAfterWhatTheEarlierDeviceWrote() async throws {
        for (ahead, expected) in [(600.0, 601.0), (-600, 1), (10 * 86_400, 86_401)] {
            let old = try await lived()
            let before = try XCTUnwrap(old.vault.load("acc_alice")?.current)
            old.store.teardown()
            try FileManager.default.removeItem(at: old.folder)
            let now = Date(timeIntervalSince1970: 2_000_000_000)
            old.server.registeredAt = Int(now.timeIntervalSince1970 + ahead)
            let again = KeysStore(environment: .init(api: old.server.phone("acc_alice", "s1"), vault: old.vault, directory: old.folder, serverKey: serverKey,
                                                     now: { now }, pause: { _ in try await Task.sleep(nanoseconds: 1_000_000) }))
            again.start(account: "acc_alice", enabled: true)
            try await eventually("signed") { old.server.devices.first { $0.id == before.deviceID }?.revocation != nil }
            let info = try revocationRead(revocation: XCTUnwrap(old.server.devices.first { $0.id == before.deviceID }?.revocation))
            XCTAssertEqual(Double(info.revokedAt) - now.timeIntervalSince1970, expected)
        }
    }

    /// The app had a passcode of its own: without the design nothing is confirmed, and they are not asked over and over.
    func testTheOwnerIsAskedWhereTheAppHadAPasscode() async throws {
        let old = try await lived()
        let before = try XCTUnwrap(old.vault.load("acc_alice"))
        let again = try installedAgain(old)
        var asked = 0, answer = KeysStore.Consent.refused
        again.confirmReturn = { asked += 1; return answer }
        again.start(account: "acc_alice", enabled: true)
        try await eventually("not confirmed") { if case .failed = again.phase { return true }; return false }
        again.start(account: "acc_alice", enabled: true)
        try await eventually("asked once") { if case .failed = again.phase { return true }; return false }
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(try old.vault.load("acc_alice"), before)
        XCTAssertFalse(old.server.requests.contains("POST /keys/devices"))
        answer = .impossible
        again.retry()
        try await unconfirmed(again)
        XCTAssertEqual(asked, 2)
        XCTAssertFalse(old.server.requests.contains("POST /keys/devices"))
        answer = .given
        again.retry()
        try await eventually("confirmed") { again.phase == .confirmed }
        XCTAssertEqual(asked, 3)
    }

    /// The recovery code confirms the phone in the same session too, and what it was before is revoked.
    func testTheRecoveryCodeWorksInTheSameSession() async throws {
        let old = try await lived()
        let code = try XCTUnwrap(old.store.newRecoveryCode())
        _ = await old.store.saveRecoveryCode(code)
        let again = try installedAgain(old)
        again.confirmReturn = { .impossible }
        again.start(account: "acc_alice", enabled: true)
        try await eventually("only the code is offered") { again.phase == .unconfirmed(.init(otherDevices: 0, hasBackup: true)) }
        let restored = await again.restore(code: code)
        XCTAssertTrue(restored, again.notice ?? "")
        try await eventually("let go of") { (try? old.vault.load("acc_alice"))??.past.isEmpty == true }
        XCTAssertEqual(active(old.server).map(KeysAPI.hex), [try XCTUnwrap(again.deviceID)])
    }

    /// A new key asked for while the phone could not be confirmed: it comes back with the key it has, and the wait ends.
    func testAWaitForANewKeyEndsWithTheComeback() async throws {
        let old = try await lived()
        let key = old.server.keys["acc_alice"]?.key
        old.server.replacesOwn = false
        let again = try installedAgain(old, session: "s2")
        old.server.unreachable = ["POST /keys/devices": 409]
        old.server.waitsKeys = true
        again.start(account: "acc_alice", enabled: true)
        try await unconfirmed(again)
        _ = await again.replaceStart(password: "x")
        let waits = await again.replaceConfirm(code: "123456")
        XCTAssertTrue(waits)
        XCTAssertNotNil(again.keyWait)
        old.server.unreachable = [:]
        again.teardown()
        again.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed") { again.phase == .confirmed }
        XCTAssertNil(again.keyWait)
        XCTAssertNil(try old.vault.load("acc_alice")?.staged)
        XCTAssertTrue(old.server.keyWaits.isEmpty)
        XCTAssertEqual(old.server.keys["acc_alice"]?.key, key)
    }

    func testARevokedPhoneStartsOverAndTheRevocationIsSigned() async throws {
        let server = FakeKeysServer()
        let old = try await confirmedPhone(server)
        let other = phone(server, "acc_alice", "s2")
        other.start(account: "acc_alice", enabled: true)
        try await eventually("waits") { if case .unconfirmed = other.phase { return true }; return false }
        let code = try XCTUnwrap(old.newRecoveryCode())
        _ = await old.saveRecoveryCode(code)
        _ = await other.restore(code: code)
        let target = try XCTUnwrap(other.deviceID)
        var told = 0
        old.onRevoked = { told += 1 }
        let revoked = await old.revoke(device: target)
        XCTAssertTrue(revoked)
        XCTAssertEqual(told, 1, "the protected chats remove it now")
        XCTAssertFalse(old.confirmedDevices.contains(target))
        XCTAssertNotNil(server.devices.first { KeysAPI.hex($0.id) == target }?.revocation)
        other.teardown()
        other.start(account: "acc_alice", enabled: true)
        try await eventually("the revoked phone starts over") { if case .unconfirmed = other.phase { return true }; return false }
    }

    func testSafetyNumbersMatchBothWaysAndAChangedKeyShows() async throws {
        let server = FakeKeysServer()
        let alice = try await confirmedPhone(server, "acc_alice", "s1")
        let bob = try await confirmedPhone(server, "acc_bob", "s2")
        let mine = try await XCTUnwrapAsync(try await alice.safety(with: "acc_bob"))
        let theirs = try await XCTUnwrapAsync(try await bob.safety(with: "acc_alice"))
        XCTAssertEqual(mine.digits, theirs.digits)
        XCTAssertEqual(mine.digits.count, 60)
        XCTAssertEqual(mine.state, .unverified)
        XCTAssertFalse(alice.verify(peer: "acc_bob", scanned: "nonsense", safety: mine))
        XCTAssertTrue(alice.verify(peer: "acc_bob", scanned: theirs.qrText, safety: mine))
        let after = try await alice.safety(with: "acc_bob")
        XCTAssertEqual(after?.state, .verified)
        server.keys["acc_bob"] = (2, try AccountKey.generate().publicKey())
        let changed = try await alice.safety(with: "acc_bob")
        XCTAssertEqual(changed?.state, .changed)
        let nobody = try await alice.safety(with: "acc_carol")
        XCTAssertNil(nobody)
    }

    func testTheChatTellsANewSignInByItsLinkId() throws {
        let frame = try ChatProtocol.decode(#"{"type":"key_link","link_id":"0123456789abcdef0123456789abcdef"}"#)
        XCTAssertEqual(frame, .keyLink(KeysAPI.hex("0123456789abcdef0123456789abcdef")!))
        XCTAssertEqual(try ChatProtocol.decode(#"{"type":"key_link","link_id":"short"}"#), .unknown)
    }

    private func XCTUnwrapAsync<T>(_ value: T?) async throws -> T { try XCTUnwrap(value) }
}
