import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// The mark of the person's face without a Keychain: it opens to the faces enrolled when it was made.
final class FakeReturnMarker: ReturnMarker, @unchecked Sendable {
    /// The faces enrolled on the phone now; nil: none, or the phone has no passcode.
    var faces: String? = "owner"
    var answer = ReturnCheck.passed
    var locked = false
    /// The app is in front of the person.
    var active = true
    /// The prompt stays up until this is false.
    var holds = false
    /// Runs while the prompt is up.
    var during: (@MainActor () -> Void)?
    private(set) var made: [Data] = []
    private(set) var asked = 0
    private(set) var marks: [String: (device: Data, faces: String)] = [:]
    private(set) var notes: [String: Data] = [:]

    func tried(_ account: String) throws -> Data? { notes[account] }
    @MainActor func make(_ account: String, for device: Data) throws {
        if locked { throw CocoaError(.fileReadNoPermission) }
        notes[account] = device; marks[account] = nil
        made.append(device)
        if let faces { marks[account] = (device, faces) }
    }
    func exists(_ account: String) -> Bool { marks[account].map { $0.faces == faces } ?? false }
    @MainActor func ready() async -> Bool {
        while !active {
            if Task.isCancelled { return false }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return !Task.isCancelled
    }
    @MainActor func check(_ account: String, for device: Data, reason: String) async -> ReturnCheck {
        asked += 1
        during?()
        // As a prompt that the system leaves up a moment longer: the store must not rely on it going away.
        while holds { try? await Task.sleep(nanoseconds: 1_000_000) }
        guard answer == .passed else { return answer }
        return exists(account) && marks[account]?.device == device ? .passed : .gone
    }
    func clear(_ account: String) { marks[account] = nil; notes[account] = nil }
    /// The app before this version: nothing was tried yet.
    func neverTried() { marks = [:]; notes = [:]; made = [] }
}

/// A phone whose session ended without anyone disconnecting it comes back by its own key: only the owner's phone, only by the owner's face.
@MainActor final class KeysReturnTests: XCTestCase {
    private let me = "acc_alice"
    private let serverKey = try! AccountKey.generate().publicKey()
    private var folders: [URL] = []
    private let plain = "POST /keys/devices", back = "POST /keys/devices/return", revoke = "POST /keys/devices/revoke"

    override func setUp() async throws {
        for version in 1...3 { UserDefaults.standard.removeObject(forKey: KeyReminders.key(me, UInt32(version))) }
        UserDefaults.standard.removeObject(forKey: "zeyt.keys.session.new.\(me)")
    }
    override func tearDown() async throws { for folder in folders { try? FileManager.default.removeItem(at: folder) } }

    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<2000 where !condition() { try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(condition(), what)
        if !condition() { throw XCTSkip("gave up waiting: \(what)") }
    }

    /// One phone: what it keeps over launches, sessions and installations of the app.
    @MainActor private struct Phone {
        let server = FakeKeysServer(), vault = FailingKeyVault(), marker = FakeReturnMarker()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("return-\(UUID().uuidString)")
        var keys: AccountKeys? { (try? vault.load("acc_alice")) ?? nil }
        func place(_ keys: DeviceKeys) -> URL {
            let account = folder.appendingPathComponent(KeysAPI.hex(Data("acc_alice".utf8)))
            return keys.place.map { account.appendingPathComponent($0) } ?? account
        }
        func hasDatabase(_ keys: DeviceKeys) -> Bool { FileManager.default.fileExists(atPath: place(keys).appendingPathComponent("device.db").path) }
        func sent(_ request: String) -> Int { server.requests.filter { $0 == request }.count }
    }

    /// The app's next launch, in `session`.
    private func launch(_ phone: Phone, _ session: String, marked: Bool = true) -> KeysStore {
        let store = KeysStore(environment: .init(api: phone.server.phone(me, session), vault: phone.vault, directory: phone.folder, serverKey: serverKey,
                                                 pause: { _ in try await Task.sleep(nanoseconds: 1_000_000) }, marker: marked ? phone.marker : nil))
        store.start(account: me, enabled: true)
        return store
    }
    private func confirmed(_ store: KeysStore) async throws { try await eventually("confirmed") { store.phase == .confirmed } }
    private func unconfirmed(_ store: KeysStore) async throws {
        try await eventually("waits to be confirmed") { if case .unconfirmed = store.phase { return true }; return false }
    }

    /// A confirmed phone that has read and written, whose session then ended; nothing of the first launch goes on.
    private func ended(code: Bool = false) async throws -> (phone: Phone, before: DeviceKeys, code: String?) {
        let phone = Phone()
        folders.append(phone.folder)
        let store = launch(phone, "s1")
        try await confirmed(store)
        store.sealedArchive()?.setNote("drafts", Data("черновик".utf8))
        store.markVerified(peer: "acc_bob", key: Data(repeating: 5, count: 32))
        var typed: String?
        if code {
            let made = try XCTUnwrap(store.newRecoveryCode())
            let saved = await store.saveRecoveryCode(made)
            XCTAssertTrue(saved)
            typed = made
        }
        try await eventually("its packages are there") { (phone.server.packages["s1"]?.count ?? 0) == KeysStore.packagesKept }
        store.teardown()
        KeysStore.newSession(of: me)
        let before = try XCTUnwrap(phone.keys?.current)
        phone.server.sessionEnds(of: before.deviceID)
        phone.server.requests = []
        return (phone, before, typed)
    }

    // MARK: It comes back

    func testThePhoneComesBackByItsOwnKey() async throws {
        let (phone, before, _) = try await ended()
        XCTAssertEqual(phone.marker.made, [before.deviceID], "made when the phone was confirmed")
        let store = launch(phone, "s2")
        try await confirmed(store)
        XCTAssertEqual(phone.marker.asked, 1)
        XCTAssertEqual(phone.sent(back), 1)
        XCTAssertEqual(phone.sent(plain), 0)
        let now = try XCTUnwrap(phone.keys?.current)
        XCTAssertNotEqual(now.deviceID, before.deviceID)
        XCTAssertEqual(now.accountSeed, before.accountSeed)
        XCTAssertNil(now.pending); XCTAssertNil(now.previous); XCTAssertNil(phone.keys?.staged)
        XCTAssertFalse(store.canReturn)

        // The archive goes on, and so does what is known of people.
        XCTAssertEqual(store.sealedArchive()?.note("drafts"), Data("черновик".utf8))
        XCTAssertEqual(store.verifiedKey("acc_bob"), Data(repeating: 5, count: 32))
        // The earlier device is revoked by the account key, and its database stays: its history is nowhere else.
        try await eventually("signed") { phone.server.devices.first { $0.id == before.deviceID }?.revocation != nil }
        XCTAssertEqual(phone.keys?.past.map(\.deviceID), [before.deviceID])
        XCTAssertNoThrow(try MlsDevice.open(path: phone.place(before).appendingPathComponent("device.db").path, storageKey: before.storageKey))

        // The mark is still the first one, and serves the next time too.
        XCTAssertEqual(phone.marker.made, [before.deviceID])
        store.teardown()
        KeysStore.newSession(of: me)
        phone.server.sessionEnds(of: now.deviceID)
        let again = launch(phone, "s3")
        try await confirmed(again)
        XCTAssertEqual(phone.marker.asked, 2)
        XCTAssertEqual(phone.marker.made, [before.deviceID])
        XCTAssertEqual(phone.sent(plain), 0)
        XCTAssertEqual(phone.keys?.current?.markerDevice, before.deviceID)
        withExtendedLifetime(again) {}
    }

    /// Also when the app was deleted meanwhile: the same rules, the face included.
    func testAnAppInstalledAgainAfterItsSessionEndedReturnsByTheSameRules() async throws {
        for owner in [true, false] {
            let (phone, before, _) = try await ended()
            try FileManager.default.removeItem(at: phone.folder)
            if !owner { phone.marker.faces = "thief" }
            let store = launch(phone, "s2")
            if owner {
                try await confirmed(store)
                XCTAssertEqual(phone.marker.asked, 1)
                XCTAssertEqual(phone.sent(back), 1)
                try await eventually("nothing is left to keep") { phone.keys?.past.isEmpty == true }
                XCTAssertNotNil(phone.server.devices.first { $0.id == before.deviceID }?.revocation)
            } else {
                try await unconfirmed(store)
                XCTAssertEqual(phone.sent(back), 0)
            }
            XCTAssertEqual(phone.sent(plain), 0)
            XCTAssertEqual(phone.marker.made, [before.deviceID])
            store.teardown()
        }
    }

    // MARK: It does not

    /// Any one of the conditions is missing: nobody is asked and nothing is sent.
    func testWithoutAnyOneOfTheConditionsNothingIsSent() async throws {
        let cases: [(String, @MainActor (Phone, DeviceKeys) throws -> Void)] = [
            ("the service does not allow it", { phone, _ in phone.server.devices[0].mayReturn = false }),
            ("the service says nothing of it", { phone, _ in phone.server.tellsReturn = false }),
            ("the service does not list the device", { phone, before in phone.server.unlisted = [before.deviceID] }),
            ("the owner disconnected it", { phone, before in
                let secret = try AccountKey.fromSeed(seed: before.accountSeed)
                phone.server.devices[0].revocation = try secret.revoke(accountId: "acc_alice", accountKeyVersion: 1, deviceId: before.deviceID, revokedAt: 5)
            }),
            ("the account has another key", { phone, _ in phone.server.keys["acc_alice"] = (2, try AccountKey.generate().publicKey()) }),
            ("the same version of another key", { phone, _ in phone.server.keys["acc_alice"] = (1, try AccountKey.generate().publicKey()) }),
            ("another version of the key", { phone, _ in phone.server.keys["acc_alice"]?.version = 2 }),
            ("another face was enrolled", { phone, _ in phone.marker.faces = "thief" }),
            ("no faces or no passcode any more", { phone, _ in phone.marker.faces = nil }),
            ("there never was a mark", { phone, _ in phone.marker.neverTried() }),
            ("the mark is of another device", { phone, _ in try phone.marker.make("acc_alice", for: Data([1])) }),
        ]
        for (what, change) in cases {
            let (phone, before, _) = try await ended()
            try change(phone, before)
            let kept = phone.keys, made = phone.marker.made
            let store = launch(phone, "s2")
            try await unconfirmed(store)
            XCTAssertFalse(store.canReturn, what)
            let pressed = await store.returnAccess()
            XCTAssertFalse(pressed, what)
            XCTAssertEqual(phone.marker.asked, 0, what)
            XCTAssertEqual(phone.sent(back), 0, what)
            XCTAssertEqual(phone.sent(plain), 0, what)
            XCTAssertEqual(phone.keys, kept, what)
            XCTAssertEqual(phone.marker.made, made, "\(what): no mark for a phone that is not confirmed")
            store.teardown()
        }
    }

    /// The Mac has no mark, and never comes back.
    func testWithoutAMarkOfTheSystemNothingIsSent() async throws {
        let (phone, _, _) = try await ended()
        let store = launch(phone, "s2", marked: false)
        try await unconfirmed(store)
        XCTAssertFalse(store.canReturn)
        XCTAssertEqual(phone.sent(back) + phone.sent(plain), 0)
    }

    /// The prompt itself finds out that the faces changed: nothing is left to try again with.
    func testAFaceThatDoesNotOpenTheMarkSendsNothing() async throws {
        let (phone, before, _) = try await ended()
        phone.marker.during = { phone.marker.faces = "thief" }
        let store = launch(phone, "s2")
        try await unconfirmed(store)
        XCTAssertEqual(store.notice, Strings.Keys.returnFailed)
        XCTAssertFalse(store.canReturn)
        XCTAssertEqual(phone.marker.asked, 1)
        XCTAssertEqual(phone.sent(back) + phone.sent(plain), 0)
        XCTAssertEqual(phone.keys?.current, before)
    }

    // MARK: The mark

    func testTheMarkIsMadeOnceForAConfirmedDevice() async throws {
        let phone = Phone()
        folders.append(phone.folder)
        // Confirmed before this version, and opened first on a locked phone.
        var store = launch(phone, "s1", marked: false)
        try await confirmed(store)
        let device = try XCTUnwrap(phone.keys?.current?.deviceID)
        store.teardown()
        phone.marker.locked = true
        store = launch(phone, "s1")
        try await confirmed(store)
        XCTAssertEqual(phone.marker.made, [])
        phone.marker.locked = false
        store.refreshWaysBack()
        try await eventually("made once the phone is open") { phone.marker.made == [device] }

        // Another face: the mark is broken, and no launch and no installation makes another.
        phone.marker.faces = "thief"
        store.teardown()
        store = launch(phone, "s1")
        try await confirmed(store)
        store.refreshWaysBack()
        store.teardown()
        try FileManager.default.removeItem(at: phone.folder)
        phone.server.requests = []
        store = launch(phone, "s1")
        try await confirmed(store)
        XCTAssertEqual(phone.sent(plain), 1, "the app installed again confirms itself as before")
        XCTAssertNotEqual(phone.keys?.current?.deviceID, device)
        store.teardown()
        store = launch(phone, "s1")
        try await confirmed(store)
        XCTAssertEqual(phone.marker.made, [device])
        XCTAssertEqual(phone.marker.asked, 0)
        XCTAssertFalse(phone.marker.exists(me))
    }

    /// Without faces at the confirmation there is no mark, also when they are enrolled later.
    func testFacesEnrolledLaterMakeNoMark() async throws {
        let phone = Phone()
        folders.append(phone.folder)
        phone.marker.faces = nil
        var store = launch(phone, "s1")
        try await confirmed(store)
        store.teardown()
        phone.marker.faces = "owner"
        store = launch(phone, "s1")
        try await confirmed(store)
        XCTAssertEqual(phone.marker.made.count, 1)
        XCTAssertFalse(phone.marker.exists(me))
    }

    /// The recovery code is a confirmation of its own: the mark is made anew.
    func testAnotherConfirmationMakesTheMarkAnew() async throws {
        let (phone, before, code) = try await ended(code: true)
        phone.marker.faces = "new"
        let store = launch(phone, "s2")
        try await unconfirmed(store)
        let restored = await store.restore(code: try XCTUnwrap(code))
        XCTAssertTrue(restored, store.notice ?? "")
        let now = try XCTUnwrap(phone.keys?.current)
        XCTAssertNil(now.markerOf)
        XCTAssertEqual(phone.marker.made, [before.deviceID, now.deviceID])
        XCTAssertTrue(phone.marker.exists(me))
        XCTAssertEqual(phone.sent(back), 0)
        XCTAssertEqual(phone.sent(plain), 1)
    }

    func testSigningOutErasesTheMark() async throws {
        let phone = Phone()
        folders.append(phone.folder)
        let store = launch(phone, "s1")
        try await confirmed(store)
        XCTAssertTrue(phone.marker.exists(me))
        store.forget(account: me)
        XCTAssertFalse(phone.marker.exists(me))
        XCTAssertNil(try phone.marker.tried(me))
    }

    // MARK: The prompt

    func testACancelledPromptDoesNotComeAgainAndTheButtonTriesAgain() async throws {
        let (phone, before, _) = try await ended()
        phone.marker.answer = .cancelled
        var store = launch(phone, "s2")
        try await unconfirmed(store)
        XCTAssertTrue(store.canReturn)
        XCTAssertNil(store.notice)
        store.retry()
        try await eventually("checked again") { store.phase == .checking }
        try await unconfirmed(store)
        store.teardown()
        store = launch(phone, "s2")
        try await unconfirmed(store)
        XCTAssertEqual(phone.marker.asked, 1, "by itself only once, also over a launch")
        XCTAssertTrue(store.canReturn)
        XCTAssertEqual(phone.sent(back), 0)

        phone.marker.answer = .failed
        let failed = await store.returnAccess()
        XCTAssertFalse(failed)
        XCTAssertEqual(store.notice, Strings.Keys.returnFailed)
        XCTAssertTrue(store.canReturn)
        XCTAssertEqual(phone.keys?.current, before)

        phone.marker.answer = .passed
        let returned = await store.returnAccess()
        XCTAssertTrue(returned, store.notice ?? "")
        XCTAssertEqual(store.phase, .confirmed)
        XCTAssertEqual(phone.marker.asked, 3)
        XCTAssertEqual(phone.sent(back), 1)
        XCTAssertEqual(phone.sent(plain), 0)
        XCTAssertFalse(store.busy)
    }

    func testSigningOutWhileThePromptIsUpSendsNothing() async throws {
        for keeps in [false, true] {
            let (phone, before, _) = try await ended()
            phone.marker.holds = true
            let store = launch(phone, "s2")
            try await eventually("asked") { phone.marker.asked == 1 }
            // «Выйти», or another account opened.
            if keeps { store.teardown() } else { store.forget(account: me) }
            phone.server.requests = []
            phone.marker.holds = false
            try await Task.sleep(nanoseconds: 50_000_000)
            XCTAssertEqual(phone.server.requests, [])
            XCTAssertEqual(store.phase, .off)
            XCTAssertNil(phone.keys?.staged)
            XCTAssertEqual(phone.keys?.current, keeps ? before : nil)
            XCTAssertEqual(try phone.marker.tried(me), keeps ? before.deviceID : nil)
        }
    }

    /// A push woke the app: the prompt waits for the person, and does not come after they have signed out.
    func testThePromptWaitsForTheAppInFront() async throws {
        let (phone, _, _) = try await ended()
        phone.marker.active = false
        let store = launch(phone, "s2")
        try await eventually("looked at the devices") { phone.sent("GET /keys/devices") >= 2 }
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(phone.marker.asked, 0)
        store.teardown()
        phone.marker.active = true
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(phone.marker.asked, 0)
        let next = launch(phone, "s2")
        try await confirmed(next)
        XCTAssertEqual(phone.marker.asked, 1, "it had not come yet")
    }

    // MARK: The answer of the service

    func testARestartSendsAPreparedReturnOnlyAsAReturn() async throws {
        for status in [0, 401, 503] {
            let (phone, before, _) = try await ended()
            phone.server.unreachable = [back: status]
            var store = launch(phone, "s2")
            try await eventually("no answer") { if case .failed = store.phase { return true }; return false }
            let staged = try XCTUnwrap(phone.keys?.staged)
            XCTAssertEqual(staged.pending, .returning)
            XCTAssertEqual(staged.previous, before.deviceID)
            XCTAssertEqual(phone.keys?.current, before)
            XCTAssertEqual(try AccountKeys.decode(PropertyListEncoder().encode(try XCTUnwrap(phone.keys))), phone.keys)

            phone.server.unreachable = [:]
            store.teardown()
            store = launch(phone, "s2")
            try await confirmed(store)
            XCTAssertEqual(store.deviceID, KeysAPI.hex(staged.deviceID))
            XCTAssertEqual(phone.sent(plain), 0)
            XCTAssertEqual(phone.sent(back), 2)
            XCTAssertEqual(phone.marker.asked, 1)
            XCTAssertEqual(phone.server.devices.count, 2)
            store.teardown()
        }
    }

    func testALostAnswerToTheReturnIsNotAnotherDevice() async throws {
        let (phone, _, _) = try await ended()
        phone.server.loseAnswer = back
        let store = launch(phone, "s2")
        try await eventually("the answer is lost") { if case .failed = store.phase { return true }; return false }
        store.retry()
        try await confirmed(store)
        XCTAssertEqual(phone.server.devices.count, 2)
        XCTAssertEqual(phone.sent(plain), 0)
        XCTAssertEqual(phone.marker.asked, 1)
    }

    /// A refusal is final: what was prepared goes, and the phone stays what it was. 404: a service put back to before.
    func testARefusedReturnIsDropped() async throws {
        for status in [409, 400, 404] {
            let (phone, before, _) = try await ended()
            phone.server.unreachable = [back: status]
            let store = launch(phone, "s2")
            try await unconfirmed(store)
            XCTAssertNil(phone.keys?.staged)
            XCTAssertEqual(phone.keys?.current, before)
            XCTAssertTrue(phone.hasDatabase(before))
            XCTAssertFalse(store.canReturn)
            XCTAssertEqual(phone.sent(back), 1)
            XCTAssertEqual(phone.sent(plain), 0)
            store.teardown()
        }
    }

    /// The key was replaced, or the owner acted, while the person was asked.
    func testWhatChangedDuringThePromptRefusesTheReturn() async throws {
        for replaced in [true, false] {
            let (phone, before, _) = try await ended()
            let other = try AccountKey.generate().publicKey()
            phone.marker.during = {
                if replaced { phone.server.keys["acc_alice"] = (2, other) } else { phone.server.devices[0].mayReturn = false }
            }
            let store = launch(phone, "s2")
            try await unconfirmed(store)
            XCTAssertEqual(phone.sent(back), 1)
            XCTAssertNil(phone.keys?.staged)
            XCTAssertEqual(phone.keys?.current, before)
            store.teardown()
        }
    }

    /// The session ended before the prepared return was answered: the next one asks the person again, also when the Keychain
    /// could not be written at first.
    func testAReturnPreparedInOneSessionIsNotSentInAnother() async throws {
        let (phone, before, _) = try await ended()
        phone.server.unreachable = [back: 0]
        let store = launch(phone, "s2")
        try await eventually("no answer") { if case .failed = store.phase { return true }; return false }
        let staged = try XCTUnwrap(phone.keys?.staged)
        store.teardown()
        KeysStore.newSession(of: me)
        phone.server.unreachable = [:]; phone.server.requests = []
        phone.marker.answer = .cancelled
        phone.vault.fails = true
        let next = launch(phone, "s3")
        try await eventually("the Keychain is closed") { if case .failed = next.phase { return true }; return false }
        XCTAssertEqual(phone.server.requests, [])
        XCTAssertEqual(phone.keys?.staged, staged)

        phone.vault.fails = false
        next.retry()
        try await unconfirmed(next)
        XCTAssertNil(phone.keys?.staged)
        XCTAssertFalse(phone.hasDatabase(staged))
        XCTAssertEqual(phone.keys?.current, before)
        XCTAssertEqual(phone.marker.asked, 2)
        XCTAssertEqual(phone.sent(back) + phone.sent(plain), 0)

        // An account key being made may be nowhere else, and does not go with a session.
        XCTAssertEqual([Registration.account, .device, .replacement, .switching, .returning].map(\.endsWithSession), [false, true, false, false, true])
    }

    /// A new account key asked for here goes on: no return is offered while its code is typed, nor while it waits.
    func testNoReturnWhileANewKeyIsAskedFor() async throws {
        let (phone, before, _) = try await ended()
        phone.marker.answer = .cancelled
        phone.server.waitsKeys = true
        var store = launch(phone, "s2")
        try await unconfirmed(store)
        XCTAssertTrue(store.canReturn)
        phone.marker.answer = .passed
        let started = await store.replaceStart(password: "x")
        XCTAssertTrue(started)
        var pressed = await store.returnAccess()
        XCTAssertFalse(pressed, "the code is being typed")
        let waits = await store.replaceConfirm(code: "123456")
        XCTAssertTrue(waits)
        let staged = try XCTUnwrap(phone.keys?.staged)
        XCTAssertEqual(staged.pending, .replacement)
        pressed = await store.returnAccess()
        XCTAssertFalse(pressed, "the key waits")

        // Nor by itself in another session.
        store.teardown()
        KeysStore.newSession(of: me)
        store = launch(phone, "s2")
        try await unconfirmed(store)
        XCTAssertFalse(store.canReturn)
        XCTAssertNotNil(store.keyWait)
        XCTAssertEqual(phone.keys?.staged, staged)
        XCTAssertEqual(phone.server.keyWaits.count, 1, "the wait is not cancelled")
        XCTAssertEqual(phone.marker.asked, 1)
        XCTAssertEqual(phone.sent(back) + phone.sent(plain), 0)

        // Taken back, the return is offered again.
        let cancelled = await store.cancelKeyWait()
        XCTAssertTrue(cancelled, store.notice ?? "")
        try await confirmed(store)
        XCTAssertEqual(phone.sent(back), 1)
        XCTAssertEqual(phone.keys?.past.map(\.deviceID), [before.deviceID])
    }

    /// An app that does not know a kind of registration reads nothing of the item, so it cannot send it as another kind.
    func testARegistrationUnknownToABuildIsNotRead() async throws {
        let (phone, _, _) = try await ended()
        var kept = try XCTUnwrap(phone.keys)
        kept.staged = kept.current; kept.staged?.pending = .returning
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        let text = String(decoding: try encoder.encode(kept), as: UTF8.self)
        XCTAssertTrue(text.contains("<string>returning</string>"))
        XCTAssertThrowsError(try AccountKeys.decode(Data(text.replacingOccurrences(of: "<string>returning</string>", with: "<string>later</string>").utf8)))
    }

    // MARK: The earlier device

    /// Refused in the first day after the sign-in, the revocation is sent later; the database of the earlier device stays,
    /// also when the service no longer lists it and there is nothing to revoke.
    func testTheRevocationOfTheEarlierDeviceIsSentLaterAndItsDatabaseStays() async throws {
        for listed in [true, false] {
            let (phone, before, _) = try await ended()
            phone.server.unreachable = [revoke: 409]
            var store = launch(phone, "s2")
            try await confirmed(store)
            try await eventually("refused") { phone.sent(self.revoke) > 0 }
            try await eventually("the rest goes on") { (phone.server.packages["s2"]?.count ?? 0) > 0 }
            XCTAssertTrue(phone.hasDatabase(before))
            store.teardown()

            phone.server.unreachable = [:]; phone.server.requests = []
            if !listed { phone.server.unlisted = [before.deviceID] }
            store = launch(phone, "s2")
            if listed {
                try await eventually("signed") { phone.server.devices.first { $0.id == before.deviceID }?.revocation != nil }
            } else {
                try await eventually("checked") { phone.sent("GET /keys/packages/count") > 0 }
            }
            XCTAssertEqual(phone.sent(revoke), listed ? 1 : 0)
            XCTAssertEqual(phone.keys?.past.map(\.deviceID), [before.deviceID])
            XCTAssertTrue(phone.hasDatabase(before))
            store.teardown()
        }
    }
}
