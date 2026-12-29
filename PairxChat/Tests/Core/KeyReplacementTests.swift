import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// «Устройство украдено» in KeysStore, with the real engine over the stands of
/// accounts and of the chat: each step, whatever stops it, and what is kept at every moment.
@MainActor final class KeyReplacementTests: XCTestCase {
    private let me = "acc_alice"
    private let notes: Int64 = 8
    private var root = FileManager.default.temporaryDirectory.appendingPathComponent("replace-\(UUID().uuidString)")
    private let serverKey = try! AccountKey.generate().publicKey()

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private final class Vault: KeyVault, @unchecked Sendable {
        let inner = MemoryKeyVault()
        var saves = 0
        /// The save with this number fails, once.
        var fails: Int?
        func load(_ account: String) throws -> AccountKeys? { try inner.load(account) }
        func save(_ keys: AccountKeys) throws {
            saves += 1
            if saves == fails { throw ApiError(message: "locked", status: 0) }
            try inner.save(keys)
        }
        func clear(_ account: String) throws { try inner.clear(account) }
    }

    /// A phone of Alice's: its keychain and files stay when the app starts anew.
    private final class Phone {
        let session: String
        let vault = Vault()
        let folder: URL
        var store: KeysStore!
        var chats: SealedChats?
        var following: Any?
        init(_ session: String, _ folder: URL) { self.session = session; self.folder = folder }
    }

    @MainActor private final class World {
        let server = FakeKeysServer()
        let stand = SealedStand()
        var group = Data()
        var note = (entry: Data(), block: Data())
    }

    private func name(_ store: KeysStore) -> String { "\(me)-\(store.deviceID ?? "")" }

    /// The app starts, or starts anew.
    private func start(_ phone: Phone, _ world: World) {
        phone.store?.teardown()
        phone.chats = nil
        phone.store = KeysStore(environment: .init(api: world.server.phone(me, phone.session), vault: phone.vault, directory: phone.folder, serverKey: serverKey,
                                                   pause: { _ in try await Task.sleep(nanoseconds: 1_000_000) }))
        phone.store.serves(["mls", "key_replace"])
        phone.store.start(account: me, enabled: true)
    }

    /// What the app does once the device is confirmed: the engine over the chat's connection, caught up.
    private func connect(_ phone: Phone, _ world: World) async throws {
        let name = name(phone.store)
        let chats = try XCTUnwrap(phone.store.sealedChats(link: world.stand.link(name, account: me)))
        phone.chats = chats
        await chats.connected(copies: true, sync: true, archive: true)
    }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<2000 where !condition() { try await Task.sleep(nanoseconds: 2_000_000) }
        guard condition() else { XCTFail(what); throw SealedFailure.unavailable }
    }

    /// Alice's phone with notes, and another of hers, which will be stolen. She has a recovery code unless `code` is false.
    private func world(code: Bool = true) async throws -> (world: World, phone: Phone, stolen: Data) {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let world = World(), phone = Phone("s1", root.appendingPathComponent("phone-\(UUID().uuidString)"))
        world.server.passwords = [me: "old password"]
        world.stand.keepsCopies = true
        world.server.replaced = { [unowned world] account in
            // The delivery service learns of the revoked devices, and of the key with the new one.
            let key = world.server.keys[account]!
            let gone = world.server.devices.filter { $0.account == account && $0.revocation != nil }.map { "\(account)-\(KeysAPI.hex($0.id))" }
            world.stand.lock.withLock { world.stand.keys[account] = (key.version, key.key); world.stand.revoked.formUnion(gone) }
        }
        start(phone, world)
        try await eventually("confirmed") { phone.store.phase == .confirmed }
        let key = world.server.keys[me]!
        world.stand.lock.withLock { world.stand.keys[me] = (key.version, key.key) }
        try await connect(phone, world)
        world.group = try await phone.chats!.protect(conversation: "8", peer: nil)
        let entry = Data("note".utf8)
        let sealed = try await phone.chats!.seal(.message, conversation: notes, group: world.group, peer: nil, entry: entry, content: Data("заметка".utf8))
        world.note = (entry, sealed.block)
        let other = try AccountKey.fromSeed(seed: XCTUnwrap(phone.vault.load(me)?.current?.accountSeed))
        let stolen = Data(repeating: 7, count: 16)
        let cert = try other.issueCert(accountId: me, accountKeyVersion: 1, deviceId: stolen, signatureKey: try MlsSigner.generate().publicKey(), kind: .full, createdAt: 1)
        world.server.devices.append(.init(account: me, id: stolen, cert: cert, session: "s-stolen"))
        if code {
            let saved = await phone.store.saveRecoveryCode(try XCTUnwrap(phone.store.newRecoveryCode()))
            XCTAssertTrue(saved, phone.store.notice ?? "")
        } else {
            try await eventually("no backup is known of") { phone.store.backup?.exists == false }
        }
        return (world, phone, stolen)
    }

    private func reads(_ phone: Phone, _ world: World) async throws -> String {
        let opened = try await XCTUnwrap(phone.chats).open(.message, conversation: notes, group: world.group, peer: nil, entry: world.note.entry, author: me,
                                                           recordedAt: 1_000, block: world.note.block)
        return String(decoding: opened.content, as: UTF8.self)
    }

    /// Up to the password, which comes next, of an account that had no recovery code: making one takes a while.
    private func preparedWithoutCode(_ phone: Phone, _ stolen: Data) async throws {
        let gone = await phone.store.disconnectStolen(device: KeysAPI.hex(stolen))
        XCTAssertTrue(gone, phone.store.notice ?? "")
        phone.store.sessionsChecked()
        phone.store.saveHistory()
        try await eventually("the history is saved") { phone.store.saving == nil }
        try await eventually("no backup is known of") { phone.store.mayGoWithoutCode }
        phone.store.goWithoutCode()
        XCTAssertEqual(phone.store.replacement?.step, .password, phone.store.savingFailed ?? "")
    }

    /// Up to the password, which comes next.
    private func prepared(_ phone: Phone, _ stolen: Data) async throws -> String {
        let gone = await phone.store.disconnectStolen(device: KeysAPI.hex(stolen))
        XCTAssertTrue(gone, phone.store.notice ?? "")
        phone.store.sessionsChecked()
        phone.store.saveHistory()
        try await eventually("the history is saved") { phone.store.saving == nil }
        XCTAssertEqual(phone.store.replacement?.step, .code, phone.store.savingFailed ?? "")
        let code = try XCTUnwrap(phone.store.newRecoveryCode())
        let sealed = await phone.store.sealForSwitch(code: code)
        XCTAssertTrue(sealed, phone.store.notice ?? "")
        XCTAssertEqual(phone.store.replacement?.step, .password)
        return code
    }

    private func finished(_ phone: Phone, _ world: World) async throws {
        try await connect(phone, world)
        phone.store.finishReplacement()
        try await eventually("everything is done") { phone.store.replacement == nil }
    }

    private func files(_ phone: Phone) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: phone.folder.appendingPathComponent(KeysAPI.hex(Data(me.utf8)) + "/devices").path).sorted()
    }

    /// Whatever happened, the account's key is one this phone holds.
    private func holdsTheKey(_ phone: Phone, _ world: World, _ what: String) throws {
        let record = try XCTUnwrap(phone.vault.load(me))
        let held = try [record.current, record.staged].compactMap { try $0.map { try AccountKey.fromSeed(seed: $0.accountSeed).publicKey() } }
        XCTAssertTrue(held.contains(try XCTUnwrap(world.server.keys[me]).key), "the account's key is lost: \(what)")
    }

    // MARK: The whole of it

    func testEveryStepInTurnAndNothingIsLost() async throws {
        let (world, phone, stolen) = try await world()
        var told = 0
        phone.following = phone.store.followConfirmed { standing in if standing == .confirmed { told += 1 } }
        try await eventually("told once") { told == 1 }
        let before = try XCTUnwrap(phone.vault.load(me)?.current), old = phone.chats

        let oldBackup = world.server.backups[me]?.0
        let code = try await prepared(phone, stolen)
        XCTAssertEqual(world.server.devices.first { $0.id == stolen }?.revocation, phone.store.replacement?.revocation)
        // Nothing has changed for the account yet: its key, its code and this device.
        XCTAssertEqual(world.server.keys[me]?.version, 1)
        XCTAssertEqual(world.server.backups[me]?.0, oldBackup)
        XCTAssertEqual(phone.store.deviceID, KeysAPI.hex(before.deviceID))
        let still = try await reads(phone, world)
        XCTAssertEqual(still, "заметка")
        phone.store.markVerified(peer: "acc_bob", key: Data(repeating: 5, count: 32))

        let started = await phone.store.startSwitch(password: "old password")
        XCTAssertTrue(started, phone.store.notice ?? "")
        // The new recovery code in the new password's field: refused here, and the switch does not count as sent.
        let requests = world.server.requests.count
        let refused = await phone.store.confirmSwitch(code: "123456", password: code)
        XCTAssertFalse(refused)
        XCTAssertEqual(phone.store.notice, Strings.RecoveryCode.notAPassword)
        XCTAssertEqual(world.server.requests.count, requests)
        XCTAssertNotEqual(try phone.vault.load(me)?.replacement?.sent, true)
        let done = await phone.store.confirmSwitch(code: "123 456", password: "new password")
        XCTAssertTrue(done, phone.store.notice ?? "")
        XCTAssertNil(phone.store.notice)
        let now = try XCTUnwrap(phone.vault.load(me))
        XCTAssertEqual(now.current?.accountKeyVersion, 2)
        XCTAssertNil(now.current?.pending)
        XCTAssertEqual(now.past, [before].map { var one = $0; one.verified["acc_bob"] = Data(repeating: 5, count: 32); return one })
        XCTAssertEqual(phone.store.verifiedKey("acc_bob"), Data(repeating: 5, count: 32), "learned while the new device waited")
        XCTAssertEqual(now.replacement?.step, .finishing)
        XCTAssertNil(now.replacement?.backup)
        XCTAssertEqual(world.server.passwords[me], "new password")
        let opened = try backupRestore(code: code, backup: XCTUnwrap(world.server.backups[me]).0, accountId: me)
        XCTAssertEqual(opened.account.publicKey(), world.server.keys[me]?.key)
        XCTAssertEqual(phone.store.backup, .init(exists: true, version: 2))
        // Whoever uses the device is told that it is another one, and gets another engine.
        try await eventually("told again") { told == 2 }
        try await connect(phone, world)
        XCTAssertFalse(phone.chats === old)
        let words = try await reads(phone, world)
        XCTAssertEqual(words, "заметка")

        // The notes go on, and what this device was is let go of, with its keys and files.
        XCTAssertEqual(try files(phone).count, 2)
        try await finished(phone, world)
        XCTAssertEqual(world.stand.generations["8"]?.count, 2)
        XCTAssertEqual(try phone.vault.load(me)?.past, [])
        XCTAssertEqual(try files(phone), [try XCTUnwrap(phone.store.deviceID)])
        XCTAssertEqual(told, 2)
        let after = try await reads(phone, world)
        XCTAssertEqual(after, "заметка")

        // All the same after a restart.
        start(phone, world)
        try await eventually("confirmed after a restart") { phone.store.phase == .confirmed }
        try await connect(phone, world)
        let again = try await reads(phone, world)
        XCTAssertEqual(again, "заметка")
    }

    // MARK: Failures

    /// Every request of the process is lost on its way there or back, and the app is started anew after it. Then the
    /// process is done from where it stands, and all is as if nothing had happened.
    func testAnyRequestMayBeLostAndTheAppStartedAnew() async throws {
        let paths = ["POST /keys/devices/revoke", "POST /keys/account/replace/start", "POST /keys/account/replace/switch", "POST /keys/account/replace/cancel"]
        for path in paths {
            for arrives in [true, false] {
                let (world, phone, stolen) = try await world(code: false)
                let what = "\(path), \(arrives ? "its answer" : "itself") lost"
                var failed = false
                func fail(_ now: String) {
                    guard now == path, !failed else { return }
                    failed = true
                    if arrives { world.server.loseAnswer = path } else { world.server.unreachable[path] = 0 }
                }
                /// After the failure: the connection is back, and the app has been started anew.
                func again() async throws {
                    world.server.unreachable = [:]
                    try holdsTheKey(phone, world, what)
                    start(phone, world)
                    try await eventually("confirmed again: \(what)") { phone.store.phase == .confirmed }
                    try await connect(phone, world)
                }

                fail(paths[0])
                let gone = await phone.store.disconnectStolen(device: KeysAPI.hex(stolen))
                if path == paths[0] {
                    XCTAssertFalse(gone)
                    XCTAssertEqual(phone.store.replacement?.step, .disconnect, "not known to be disconnected")
                    let signed = phone.store.replacement?.revocation
                    try await again()
                    let retried = await phone.store.retryDisconnect()
                    XCTAssertTrue(retried, what)
                    XCTAssertEqual(world.server.devices.first { $0.id == stolen }?.revocation, signed, "the same one")
                }
                try await preparedWithoutCode(phone, stolen)
                let key = try XCTUnwrap(phone.vault.load(me)?.staged).cert

                fail(paths[3]); fail(paths[1])
                let started = await phone.store.startSwitch(password: "old password")
                if path == paths[1] || path == paths[3] { XCTAssertFalse(started); try await again() }
                if !started {
                    let retried = await phone.store.startSwitch(password: "old password")
                    XCTAssertTrue(retried, what)
                }
                fail(paths[2])
                var done = await phone.store.confirmSwitch(code: "123456", password: "new password")
                if path == paths[2] {
                    // The service was asked what became of it, so this is known already.
                    XCTAssertEqual(done, arrives, what)
                    try await again()
                    XCTAssertEqual(phone.store.replacement?.switched, arrives)
                }
                if !done {
                    XCTAssertEqual(world.server.keys[me]?.version, 1)
                    let retried = await phone.store.startSwitch(password: "old password")
                    XCTAssertTrue(retried, what)
                    done = await phone.store.confirmSwitch(code: "123456", password: "another password")
                    XCTAssertEqual(world.server.passwords[me], "another password")
                }
                XCTAssertTrue(done, what + (phone.store.notice ?? ""))
                XCTAssertEqual(try phone.vault.load(me)?.current?.cert, key, "the same key and device all along: \(what)")
                world.server.deliverLate()
                XCTAssertEqual(world.server.keys[me]?.version, 2)
                try holdsTheKey(phone, world, what)
                try await finished(phone, world)
                let words = try await reads(phone, world)
                XCTAssertEqual(words, "заметка", what)
            }
        }
    }

    /// There is no connection at all after the switch was sent: nothing is decided, nothing is dropped and no group is
    /// changed, until the service answers — now, or after a restart.
    func testASwitchOfUnknownOutcomeWaits() async throws {
        for arrives in [true, false] {
            for restarts in [true, false] {
                let (world, phone, stolen) = try await world(code: false)
                let what = "arrives: \(arrives), restarts: \(restarts)"
                try await preparedWithoutCode(phone, stolen)
                _ = await phone.store.startSwitch(password: "old password")
                world.server.unreachable["POST /keys/account/replace/cancel"] = 503
                if arrives { world.server.loseAnswer = "POST /keys/account/replace/switch" } else { world.server.unreachable["POST /keys/account/replace/switch"] = 0 }
                let done = await phone.store.confirmSwitch(code: "123456", password: "new password")
                XCTAssertFalse(done)
                XCTAssertNotNil(phone.store.notice)
                XCTAssertEqual(phone.store.replacement?.sent, true)
                XCTAssertEqual(phone.store.replacement?.switched, false)
                try holdsTheKey(phone, world, what)
                do { try await phone.chats?.rotate(group: world.group); XCTFail("changed a group: \(what)") } catch {}
                let gone = await phone.store.abandonReplacement()
                XCTAssertFalse(gone, "the key may be the account's: \(what)")
                try holdsTheKey(phone, world, what)
                if restarts {
                    start(phone, world)
                    try await eventually("nothing is known yet: \(what)") { if case .failed = phone.store.phase { return true }; return false }
                    XCTAssertNil(phone.store.sealedChats(link: world.stand.link("x", account: me)))
                    world.server.unreachable = [:]
                    phone.store.retry()
                    try await eventually("confirmed: \(what)") { phone.store.phase == .confirmed }
                    XCTAssertEqual(phone.store.replacement?.switched, arrives)
                } else {
                    world.server.unreachable = [:]
                    let started = await phone.store.startSwitch(password: "old password")
                    XCTAssertEqual(started, !arrives, what)
                }
                XCTAssertEqual(phone.store.replacement?.sent, false)
                if !arrives {
                    try await connect(phone, world)
                    try await phone.chats?.rotate(group: world.group)
                    if restarts { _ = await phone.store.startSwitch(password: "old password") }
                    world.server.deliverLate()
                    XCTAssertEqual(world.server.keys[me]?.version, 1, "cancelled, it does nothing when it comes late")
                    // The cancellation came late, too, and took the new letter's code with it. That costs another letter.
                    let late = await phone.store.confirmSwitch(code: "123456", password: "third password")
                    XCTAssertFalse(late)
                    XCTAssertEqual(world.server.keys[me]?.version, 1)
                    _ = await phone.store.startSwitch(password: "old password")
                    let again = await phone.store.confirmSwitch(code: "123456", password: "third password")
                    XCTAssertTrue(again, phone.store.notice ?? "")
                }
                XCTAssertEqual(world.server.keys[me]?.version, 2)
                try holdsTheKey(phone, world, what)
                try await finished(phone, world)
                let words = try await reads(phone, world)
                XCTAssertEqual(words, "заметка", what)
            }
        }
    }

    /// The app was deleted and installed again in the middle of it: the stolen device stays
    /// disconnected, and what was being prepared is prepared anew. A switch that was sent and carried out is found out.
    func testTheAppInstalledAgainGoesOnWithTheReplacement() async throws {
        for arrives in [nil, false, true] as [Bool?] {
            let (world, phone, stolen) = try await world(code: false)
            let what = "arrives: \(String(describing: arrives))"
            try await preparedWithoutCode(phone, stolen)
            if let arrives {
                _ = await phone.store.startSwitch(password: "old password")
                world.server.unreachable["POST /keys/account/replace/cancel"] = 503
                if arrives { world.server.loseAnswer = "POST /keys/account/replace/switch" } else { world.server.unreachable["POST /keys/account/replace/switch"] = 0 }
                let done = await phone.store.confirmSwitch(code: "123456", password: "new password")
                XCTAssertFalse(done)
                world.server.unreachable = [:]
            }
            phone.store.teardown()
            try FileManager.default.removeItem(at: phone.folder)
            start(phone, world)
            try await eventually("confirmed: \(what)") { phone.store.phase == .confirmed }
            world.server.deliverLate()
            let record = try XCTUnwrap(phone.vault.load(me))
            XCTAssertNil(record.staged, what)
            XCTAssertEqual(phone.store.replacement?.disconnected, true, what)
            XCTAssertNotNil(world.server.devices.first { $0.id == stolen }?.revocation, what)
            XCTAssertEqual(world.server.keys[me]?.version, arrives == true ? 2 : 1, what)
            XCTAssertEqual(record.current?.accountKeyVersion, arrives == true ? 2 : 1, what)
            XCTAssertEqual(phone.store.replacement?.step, arrives == true ? .finishing : .history, what)
            try holdsTheKey(phone, world, what)
        }
    }

    /// The database of the device being prepared is damaged (B11): it is prepared anew, as when the app's files are gone. The
    /// earlier device's one, damaged after the switch, does not leave the replacement without an end.
    func testDamagedDatabasesDoNotStopTheReplacement() async throws {
        let (world, phone, stolen) = try await world(code: false)
        try await preparedWithoutCode(phone, stolen)
        let lost = try XCTUnwrap(phone.vault.load(me)?.staged)
        phone.store.teardown()
        phone.chats = nil
        phone.store = nil
        try await damage(phone, lost)
        start(phone, world)
        try await eventually("confirmed") { phone.store.phase == .confirmed }
        XCTAssertNil(try phone.vault.load(me)?.staged)
        XCTAssertEqual(phone.store.replacement?.disconnected, true)
        XCTAssertEqual(phone.store.replacement?.step, .history)
        try await connect(phone, world)
        try await preparedWithoutCode(phone, stolen)
        XCTAssertNotEqual(try phone.vault.load(me)?.staged?.deviceID, lost.deviceID)
        _ = await phone.store.startSwitch(password: "old password")
        let done = await phone.store.confirmSwitch(code: "123456", password: "new password")
        XCTAssertTrue(done, phone.store.notice ?? "")

        let earlier = try XCTUnwrap(phone.vault.load(me)?.past.last)
        phone.store.teardown()
        phone.chats = nil
        phone.store = nil
        try await damage(phone, earlier)
        start(phone, world)
        try await eventually("confirmed again") { phone.store.phase == .confirmed }
        try await finished(phone, world)
        XCTAssertEqual(try phone.vault.load(me)?.past, [])
        let words = try await reads(phone, world)
        XCTAssertEqual(words, "заметка")
    }

    /// Garbage past the first page of a device's database, once nobody has it open.
    private func damage(_ phone: Phone, _ keys: DeviceKeys) async throws {
        let place = phone.folder.appendingPathComponent(KeysAPI.hex(Data(me.utf8))).appendingPathComponent(try XCTUnwrap(keys.place))
        let file = place.appendingPathComponent("device.db")
        try await eventually("closed") { !FileManager.default.fileExists(atPath: file.path + "-wal") }
        let bytes = try Data(contentsOf: file)
        for name in ["device.db", "device.db-shm"] { try? FileManager.default.removeItem(at: place.appendingPathComponent(name)) }
        try (bytes.prefix(4096) + Data(repeating: 7, count: bytes.count - 4096)).write(to: file)
    }

    /// The keychain cannot be written, at each save in turn: whatever was sent before is found out, and the account
    /// never has a key that nobody holds.
    func testAnySaveMayFail() async throws {
        var number = 1
        while true {
            let (world, phone, stolen) = try await world(code: false)
            let base = phone.vault.saves
            phone.vault.fails = base + number
            for _ in 0..<8 where phone.store.replacement?.switched != true {
                switch phone.store.replacement?.step {
                case nil, .disconnect: _ = await phone.store.disconnectStolen(device: KeysAPI.hex(stolen))
                case .sessions: phone.store.sessionsChecked()
                case .history:
                    phone.store.saveHistory()
                    try await eventually("the history is saved") { phone.store.saving == nil }
                case .code:
                    try await eventually("no backup is known of") { phone.store.mayGoWithoutCode }
                    phone.store.goWithoutCode()
                case .password:
                    _ = await phone.store.startSwitch(password: "old password")
                    if phone.store.awaitingReplaceCode { _ = await phone.store.confirmSwitch(code: "123456", password: "new password") }
                case .finishing: break
                }
                try holdsTheKey(phone, world, "save \(number)")
                if phone.vault.saves >= base + number, phone.vault.fails != nil {
                    phone.vault.fails = nil
                    start(phone, world)
                    try await eventually("confirmed again: save \(number)") { phone.store.phase == .confirmed }
                    try await connect(phone, world)
                }
            }
            XCTAssertEqual(phone.store.replacement?.switched, true, "save \(number): \(phone.store.notice ?? "")")
            XCTAssertEqual(world.server.keys[me]?.version, 2)
            let failed = phone.vault.fails == nil
            phone.vault.fails = nil
            try await finished(phone, world)
            let words = try await reads(phone, world)
            XCTAssertEqual(words, "заметка", "save \(number)")
            if !failed { break }
            number += 1
        }
        XCTAssertGreaterThan(number, 7, "every save of the process failed once")
    }

    /// The archive is not what was put: the switch is not even begun, and a repeat goes on.
    func testWithoutTheWholeHistoryThereIsNoSwitch() async throws {
        let (world, phone, stolen) = try await world()
        _ = await phone.store.disconnectStolen(device: KeysAPI.hex(stolen))
        phone.store.saveHistory()
        XCTAssertNil(phone.store.saving, "the sessions come first")
        phone.store.sessionsChecked()
        world.stand.hides = [world.group]
        phone.store.saveHistory()
        try await eventually("it stopped") { phone.store.saving == nil }
        XCTAssertNotNil(phone.store.savingFailed)
        XCTAssertEqual(phone.store.replacement?.step, .history)
        let early = await phone.store.startSwitch(password: "old password")
        XCTAssertFalse(early)
        world.stand.hides = []
        _ = try await prepared(phone, stolen)

        // What the server hides right before the switch stops that too, and what was prepared stays.
        _ = await phone.store.startSwitch(password: "old password")
        world.stand.hides = [world.group]
        let done = await phone.store.confirmSwitch(code: "123456", password: "new password")
        XCTAssertFalse(done)
        XCTAssertFalse(world.server.requests.contains("POST /keys/account/replace/switch"))
        XCTAssertEqual(phone.store.replacement?.sent, false)
        try await phone.chats?.rotate(group: world.group)
        world.stand.hides = []
        let again = await phone.store.confirmSwitch(code: "123456", password: "new password")
        XCTAssertTrue(again, phone.store.notice ?? "")
    }

    /// A mistyped code and a password that is not allowed cost nothing: the letter is still good.
    func testARefusalLeavesTheLetterGood() async throws {
        let (world, phone, stolen) = try await world()
        _ = try await prepared(phone, stolen)
        _ = await phone.store.startSwitch(password: "old password")
        for (code, password) in [("000000", "new password"), ("123456", "old password"), ("12", "new password")] {
            let done = await phone.store.confirmSwitch(code: code, password: password)
            XCTAssertFalse(done)
            XCTAssertNotNil(phone.store.notice)
            XCTAssertTrue(phone.store.awaitingReplaceCode)
            XCTAssertEqual(phone.store.replacement?.sent, false)
            XCTAssertEqual(world.server.keys[me]?.version, 1)
            try await phone.chats?.rotate(group: world.group)
        }
        let done = await phone.store.confirmSwitch(code: "123456", password: "new password")
        XCTAssertTrue(done, phone.store.notice ?? "")
    }

    // MARK: Choices

    func testOnlyAnAccountWithoutACodeGoesOnWithoutOne() async throws {
        let (_, phone, stolen) = try await world()
        _ = try await prepared(phone, stolen)
        XCTAssertFalse(phone.store.mayGoWithoutCode)
        XCTAssertFalse(phone.store.currentCodeServes, "the code of before the theft is replaced")
        phone.store.goWithoutCode()
        XCTAssertEqual(phone.store.replacement?.withoutCode, false)
        XCTAssertNotNil(phone.store.replacement?.backup)

        let (world, other, theirs) = try await world(code: false)
        _ = await other.store.disconnectStolen(device: KeysAPI.hex(theirs))
        other.store.sessionsChecked()
        other.store.saveHistory()
        try await eventually("the history is saved") { other.store.saving == nil }
        XCTAssertTrue(other.store.mayGoWithoutCode)
        other.store.goWithoutCode()
        XCTAssertEqual(other.store.replacement?.step, .password)
        _ = await other.store.startSwitch(password: "old password")
        let done = await other.store.confirmSwitch(code: "123456", password: "new password")
        XCTAssertTrue(done, other.store.notice ?? "")
        XCTAssertNil(world.server.backups[me])
    }

    /// «Без кода» was chosen, and a recovery code was made after that (B10): the service takes no switch without one, so the
    /// replacement goes back to the code. The one just made goes on with the new key.
    func testACodeMadeAfterWithoutCodeGoesOnWithTheNewKey() async throws {
        let (world, phone, stolen) = try await world(code: false)
        try await preparedWithoutCode(phone, stolen)
        let code = try XCTUnwrap(phone.store.newRecoveryCode())
        let made = await phone.store.saveRecoveryCode(code)
        XCTAssertTrue(made, phone.store.notice ?? "")
        XCTAssertEqual(phone.store.replacement?.step, .code)
        XCTAssertTrue(phone.store.currentCodeServes)
        XCTAssertFalse(phone.store.mayGoWithoutCode)
        // It stays so after a restart.
        start(phone, world)
        try await eventually("confirmed") { phone.store.phase == .confirmed }
        try await connect(phone, world)
        try await eventually("the code is known of") { phone.store.currentCodeServes }
        XCTAssertEqual(phone.store.replacement?.step, .code)

        let other = await phone.store.keepCodeForSwitch(try XCTUnwrap(phone.store.newRecoveryCode()))
        XCTAssertFalse(other, "another code is not the account's")
        XCTAssertEqual(phone.store.replacement?.step, .code)
        let kept = await phone.store.keepCodeForSwitch(code)
        XCTAssertTrue(kept, phone.store.notice ?? "")
        XCTAssertEqual(phone.store.replacement?.step, .password)
        _ = await phone.store.startSwitch(password: "old password")
        let done = await phone.store.confirmSwitch(code: "123456", password: "new password")
        XCTAssertTrue(done, phone.store.notice ?? "")
        let opened = try backupRestore(code: code, backup: XCTUnwrap(world.server.backups[me]).0, accountId: me)
        XCTAssertEqual(opened.account.publicKey(), world.server.keys[me]?.key)
        XCTAssertEqual(world.server.keys[me]?.version, 2)
    }

    /// The same of a code made on another device, which this one hears of from the refusal alone: the sheet asks for a code,
    /// and the letter is still good.
    func testACodeMadeElsewhereIsAskedForAfterTheRefusal() async throws {
        let (world, phone, stolen) = try await world(code: false)
        try await preparedWithoutCode(phone, stolen)
        let key = try AccountKey.fromSeed(seed: XCTUnwrap(phone.vault.load(me)?.current?.accountSeed))
        let theirs = try backupSeal(code: recoveryCodeGenerate(), accountId: me, accountKeyVersion: 1, account: key, verified: [])
        world.server.backups[me] = (theirs, 1)
        _ = await phone.store.startSwitch(password: "old password")
        let refused = await phone.store.confirmSwitch(code: "123456", password: "new password")
        XCTAssertFalse(refused)
        XCTAssertEqual(phone.store.replacement?.step, .code, "a screen leads back to the code")
        XCTAssertEqual(phone.store.replacement?.sent, false)
        XCTAssertTrue(phone.store.currentCodeServes)
        XCTAssertEqual(world.server.keys[me]?.version, 1)
        try await phone.chats?.rotate(group: world.group)

        let code = try XCTUnwrap(phone.store.newRecoveryCode())
        let sealed = await phone.store.sealForSwitch(code: code)
        XCTAssertTrue(sealed, phone.store.notice ?? "")
        XCTAssertFalse(phone.store.currentCodeServes)
        XCTAssertTrue(phone.store.awaitingReplaceCode)
        let done = await phone.store.confirmSwitch(code: "123456", password: "new password")
        XCTAssertTrue(done, phone.store.notice ?? "")
        XCTAssertNoThrow(try backupRestore(code: code, backup: XCTUnwrap(world.server.backups[me]).0, accountId: me))
    }

    /// «Не сейчас»: the new key goes with all that was prepared. The stolen device stays out, and the next time
    /// everything is made anew.
    func testAnAbandonedReplacementLeavesTheAccountAsItWas() async throws {
        let (world, phone, stolen) = try await world()
        _ = try await prepared(phone, stolen)
        _ = await phone.store.startSwitch(password: "old password")
        let staged = try XCTUnwrap(phone.vault.load(me)?.staged)
        let gone = await phone.store.abandonReplacement()
        XCTAssertTrue(gone, phone.store.notice ?? "")
        XCTAssertNil(phone.store.replacement)
        XCTAssertNil(try phone.vault.load(me)?.staged)
        XCTAssertEqual(try files(phone), [try XCTUnwrap(phone.store.deviceID)])
        XCTAssertNotNil(world.server.devices.first { $0.id == stolen }?.revocation)
        XCTAssertTrue(world.server.replaceCodes.isEmpty)
        let words = try await reads(phone, world)
        XCTAssertEqual(words, "заметка")
        _ = try await prepared(phone, stolen)
        XCTAssertNotEqual(try phone.vault.load(me)?.staged?.cert, staged.cert)
    }

    /// Another device is found stolen before the switch: it is disconnected too, and the sessions are gone through again.
    func testAnotherStolenDeviceIsDisconnectedInTheSameReplacement() async throws {
        let (world, phone, stolen) = try await world()
        _ = try await prepared(phone, stolen)
        let key = try AccountKey.fromSeed(seed: XCTUnwrap(phone.vault.load(me)?.current?.accountSeed)), second = Data(repeating: 8, count: 16)
        let cert = try key.issueCert(accountId: me, accountKeyVersion: 1, deviceId: second, signatureKey: try MlsSigner.generate().publicKey(), kind: .full, createdAt: 1)
        world.server.devices.append(.init(account: me, id: second, cert: cert, session: "s-second"))
        // The same device again: what was done stays done, and the very same paper is sent.
        let before = try phone.vault.load(me)?.replacement
        let again = await phone.store.disconnectStolen(device: KeysAPI.hex(stolen), name: "iPhone")
        XCTAssertTrue(again)
        XCTAssertEqual(try phone.vault.load(me)?.replacement, before)
        XCTAssertEqual(phone.store.replacement?.step, .password)
        let staged = try phone.vault.load(me)?.staged
        let gone = await phone.store.disconnectStolen(device: KeysAPI.hex(second))
        XCTAssertTrue(gone, phone.store.notice ?? "")
        XCTAssertEqual(phone.store.replacement?.step, .sessions)
        XCTAssertEqual(try phone.vault.load(me)?.staged, staged)
        XCTAssertEqual(world.server.devices.filter { $0.revocation != nil }.map(\.id), [stolen, second])
        // Not this very device.
        let own = await phone.store.disconnectStolen(device: try XCTUnwrap(phone.store.deviceID))
        XCTAssertFalse(own)
        XCTAssertEqual(phone.store.replacement?.stolen, second)
    }

    /// The store starts anew while the archive takes what is new: the switch was not sent, and the engine is the same one.
    /// This device may change its groups again.
    func testStartedAnewBeforeTheSwitchIsSentTheGroupsGoOn() async throws {
        let (world, phone, stolen) = try await world(code: false)
        try await preparedWithoutCode(phone, stolen)
        let started = await phone.store.startSwitch(password: "old password")
        XCTAssertTrue(started, phone.store.notice ?? "")
        let store = phone.store!, me = me
        world.stand.fail(name(store), "archive", .meanwhile {
            await MainActor.run { store.start(account: me, enabled: false); store.start(account: me, enabled: true) }
        })
        let switched = await store.confirmSwitch(code: "123456", password: "new password")
        XCTAssertFalse(switched)
        try await eventually("confirmed again") { store.phase == .confirmed }
        XCTAssertEqual(store.replacement?.sent, false)
        XCTAssertFalse(store.busy, "nothing goes on, and everything can be asked for again")
        XCTAssertEqual(world.server.keys[me]?.version, 1)
        let chats = try XCTUnwrap(store.sealedChats(link: world.stand.link(name(store), account: me)))
        XCTAssertTrue(chats === phone.chats, "the same engine")
        try await chats.rotate(group: world.group)
    }

    /// A request of unknown outcome is still on its way when a mistyped code is refused: that says nothing of the first.
    func testARefusalSaysNothingOfAnEarlierRequest() async throws {
        let (world, phone, stolen) = try await world(code: false)
        try await preparedWithoutCode(phone, stolen)
        _ = await phone.store.startSwitch(password: "old password")
        world.server.unreachable = ["POST /keys/account/replace/cancel": 503, "POST /keys/account/replace/switch": 0]
        let first = await phone.store.confirmSwitch(code: "123456", password: "new password")
        XCTAssertFalse(first)
        world.server.unreachable["POST /keys/account/replace/switch"] = nil
        let mistyped = await phone.store.confirmSwitch(code: "000000", password: "new password")
        XCTAssertFalse(mistyped)
        XCTAssertEqual(phone.store.replacement?.sent, true)
        do { try await phone.chats?.rotate(group: world.group); XCTFail("changed a group") } catch {}
        // It comes now, and the key is replaced by it.
        world.server.deliverLate()
        XCTAssertEqual(world.server.keys[me]?.version, 2)
        try holdsTheKey(phone, world, "late")
        world.server.unreachable = [:]
        let started = await phone.store.startSwitch(password: "old password")
        XCTAssertFalse(started, "it was replaced already")
        XCTAssertEqual(phone.store.replacement?.switched, true)
        try await finished(phone, world)
        let words = try await reads(phone, world)
        XCTAssertEqual(words, "заметка")
    }

    // MARK: Other devices

    /// Two phones prepare a replacement. The first to switch wins; the other is set aside with all it has, its new key
    /// goes only when it is confirmed, and then it brings what it had.
    func testOfTwoReplacementsTheFirstWinsAndTheOtherPhoneBringsItsData() async throws {
        let (world, phone, stolen) = try await world()
        let laptop = Phone("s2", root.appendingPathComponent("laptop"))
        start(laptop, world)
        try await eventually("waits to be confirmed") { if case .unconfirmed(let waiting) = laptop.store.phase { return !waiting.replaced }; return false }
        let code = try XCTUnwrap(phone.store.newRecoveryCode())
        _ = await phone.store.saveRecoveryCode(code)
        let confirmed = await laptop.store.restore(code: code)
        XCTAssertTrue(confirmed, laptop.store.notice ?? "")
        try await connect(laptop, world)
        _ = try await reads(laptop, world)
        _ = try await prepared(laptop, stolen)
        let lost = try XCTUnwrap(laptop.vault.load(me)?.staged)
        _ = await laptop.store.startSwitch(password: "old password")

        let newCode = try await prepared(phone, stolen)
        _ = await phone.store.startSwitch(password: "old password")
        let done = await phone.store.confirmSwitch(code: "123456", password: "new password")
        XCTAssertTrue(done, phone.store.notice ?? "")
        let late = await laptop.store.confirmSwitch(code: "123456", password: "third password")
        XCTAssertFalse(late)
        XCTAssertEqual(world.server.keys[me]?.version, 2)
        XCTAssertEqual(world.server.passwords[me], "new password")

        start(laptop, world)
        // It says why it has to be confirmed again; before it was ever confirmed, there was nothing to say.
        try await eventually("set aside") { if case .unconfirmed(let waiting) = laptop.store.phase { return waiting.replaced }; return false }
        let before = try XCTUnwrap(laptop.vault.load(me)?.current)
        let restored = await laptop.store.restore(code: newCode)
        XCTAssertTrue(restored, laptop.store.notice ?? "")
        XCTAssertNil(laptop.store.replacement)
        XCTAssertNil(try laptop.vault.load(me)?.staged)
        XCTAssertFalse(try files(laptop).contains(KeysAPI.hex(lost.deviceID)))
        XCTAssertEqual(try laptop.vault.load(me)?.past.map(\.deviceID), [before.deviceID])
        try await connect(laptop, world)
        let words = try await reads(laptop, world)
        XCTAssertEqual(words, "заметка")

        // While the archive does not give it all back, nothing of the earlier device goes.
        world.stand.hides = [world.group]
        laptop.store.finishReplacement()
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(try laptop.vault.load(me)?.past.count, 1)
        XCTAssertEqual(try files(laptop).count, 2)
        world.stand.hides = []
        try await connect(laptop, world)
        laptop.store.finishReplacement()
        try await eventually("let go of") { (try? laptop.vault.load(self.me)?.past.isEmpty) == true }
        XCTAssertEqual(try files(laptop), [try XCTUnwrap(laptop.store.deviceID)])
        try await finished(phone, world)
        let after = try await reads(laptop, world)
        XCTAssertEqual(after, "заметка")
    }

    /// An earlier build's item has no journal, and reads as before; a journal reads back as it was written.
    func testTheJournalIsKeptWithTheKeys() throws {
        var keys = AccountKeys(accountID: me)
        let encoder = PropertyListEncoder()
        XCTAssertEqual(try AccountKeys.decode(encoder.encode(keys)), keys)
        XCTAssertNil(try AccountKeys.decode(encoder.encode(keys)).replacement)
        var replacement = KeyReplacement(stolen: Data([1]), revocation: Data([2]))
        var steps = [replacement.step]
        replacement.disconnected = true; steps.append(replacement.step)
        replacement.sessionsChecked = true; steps.append(replacement.step)
        replacement.archived = true; steps.append(replacement.step)
        replacement.withoutCode = true; steps.append(replacement.step)
        replacement.switched = true; steps.append(replacement.step)
        XCTAssertEqual(steps, [.disconnect, .sessions, .history, .code, .password, .finishing])
        keys.replacement = replacement
        XCTAssertEqual(try AccountKeys.decode(encoder.encode(keys)), keys)
    }
}
