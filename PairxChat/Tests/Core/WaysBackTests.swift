import XCTest
import ZeytCrypto
@testable import PairxChatCore

/// «Есть ли у человека способ вернуться» and the reminders about it (WaysBack.swift, KeysStore).
@MainActor final class WaysBackTests: XCTestCase {
    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_800_000_000) }
    private let day: TimeInterval = 86_400
    private let clock = Clock()
    private let serverKey = try! MlsSigner.generate().publicKey()
    private var folders: [URL] = []
    private var defaults: UserDefaults!
    private let suite = "ways-back-\(UUID().uuidString)"

    override func setUp() async throws { defaults = try XCTUnwrap(UserDefaults(suiteName: suite)) }
    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        for folder in folders { try? FileManager.default.removeItem(at: folder) }
    }
    private func eventually(_ what: String, _ condition: () -> Bool) async throws {
        for _ in 0..<2000 where !condition() { try await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(condition(), what)
        if !condition() { throw XCTSkip("gave up waiting: \(what)") }
    }
    private func store(_ service: FakePasskeyService, _ session: String = "s1", passkeys: Bool = true,
                       vault: KeyVault = MemoryKeyVault(), folder: URL? = nil) -> KeysStore {
        let directory = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("ways-\(UUID().uuidString)")
        folders.append(directory)
        let clock = clock
        let store = KeysStore(environment: .init(api: service.phone("acc_alice", session), vault: vault, directory: directory, serverKey: serverKey,
                                                 now: { clock.now }, pause: { _ in try await Task.sleep(nanoseconds: 1_000_000) }, defaults: defaults))
        store.passkeySystem = passkeys ? FakePasskeySystem() : nil
        store.protects(true)
        return store
    }
    private func confirmed(_ service: FakePasskeyService, _ session: String = "s1", passkeys: Bool = true) async throws -> KeysStore {
        let store = store(service, session, passkeys: passkeys)
        store.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed") { store.phase == .confirmed }
        try await eventually("the ways back are known") { store.waysBack != nil }
        return store
    }
    /// The app in front after `days`, with the service asked again.
    private func pass(_ days: Double, _ store: KeysStore, _ service: FakePasskeyService) async throws {
        clock.now += days * day
        let asked = service.requests.filter { $0 == "GET /keys/passkeys" }.count
        store.refreshWaysBack()
        try await eventually("asked again") { service.requests.filter { $0 == "GET /keys/passkeys" }.count > asked }
        // The devices are the last of the answers.
        try await Task.sleep(nanoseconds: 30_000_000)
    }

    // MARK: The schedule

    func testTheSheetComesAtOnceThenAfterAWeekAndAMonthAndNoMore() {
        let start = clock.now
        var reminder = AccessReminder()
        XCTAssertTrue(reminder.isDue(start))
        reminder.later(start)
        XCTAssertFalse(reminder.isDue(start))
        XCTAssertFalse(reminder.isDue(start + 7 * day - 1))
        XCTAssertTrue(reminder.isDue(start + 7 * day))
        let second = start + 9 * day
        reminder.later(second)
        XCTAssertFalse(reminder.isDue(second + 30 * day - 1), "a month from the second «Позже», not from the first")
        XCTAssertTrue(reminder.isDue(second + 30 * day))
        reminder.later(second + 30 * day)
        XCTAssertFalse(reminder.isDue(second + 4000 * day), "the row stays, the sheet does not come again")
    }

    func testAClockThatWasAheadDoesNotSilenceTheReminders() {
        let start = clock.now
        var access = AccessReminder()
        access.later(start + 3650 * day)
        XCTAssertTrue(access.isDue(start))
        var code = CodeReminder(start + 3650 * day)
        XCTAssertTrue(code.isDue(start))
        // Minutes of correction change nothing.
        access = AccessReminder(); access.later(start)
        XCTAssertFalse(access.isDue(start - 300))
        code = CodeReminder(start); code.checked(start); code.checked(start); code.checked(start)
        XCTAssertFalse(code.isDue(start - 300))
    }

    func testTheCodeIsAskedAboutMoreRarelyAfterEachCheck() {
        var at = clock.now
        var reminder = CodeReminder(at)
        for days in [14.0, 30, 90, 180, 180] {
            XCTAssertFalse(reminder.isDue(at + days * day - 1), "\(days)")
            XCTAssertTrue(reminder.isDue(at + days * day), "\(days)")
            at += days * day
            reminder.checked(at)
        }
        reminder = CodeReminder(clock.now)
        reminder.later(clock.now + 14 * day)
        XCTAssertFalse(reminder.isDue(clock.now + 44 * day - 1))
        XCTAssertTrue(reminder.isDue(clock.now + 44 * day), "«Позже» puts it off for a month")
        XCTAssertEqual(reminder.checks, 0)
    }

    func testTheYearIsSaidOnlyWhenItIsAnotherOne() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Almaty"))
        func at(_ year: Int, _ month: Int, _ day: Int) -> Date { calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 14, minute: 30))! }
        let ru = Locale(identifier: "ru"), en = Locale(identifier: "en_US")
        // The system keeps «2027 г.» on one line with a space of its own kind, not the same one in every version.
        func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{202f}", with: " ").replacingOccurrences(of: "\u{a0}", with: " ") }
        XCTAssertEqual(WaitDay.day(at(2026, 12, 27), now: at(2026, 12, 20), locale: ru, calendar: calendar), "27 декабря")
        XCTAssertEqual(WaitDay.day(at(2026, 12, 27), now: at(2026, 12, 20), locale: en, calendar: calendar), "December 27")
        // The wait goes over the New Year.
        XCTAssertEqual(plain(WaitDay.day(at(2027, 1, 3), now: at(2026, 12, 27), locale: ru, calendar: calendar)), "3 января 2027 г", "the text's own full stop follows")
        XCTAssertEqual(plain(WaitDay.day(at(2027, 1, 3), endsSentence: false, now: at(2026, 12, 27), locale: ru, calendar: calendar)), "3 января 2027 г.")
        XCTAssertEqual(WaitDay.day(at(2027, 1, 3), now: at(2026, 12, 27), locale: en, calendar: calendar), "January 3, 2027")
        let moment = plain(WaitDay.moment(at(2027, 1, 3), now: at(2026, 12, 27), locale: ru, calendar: calendar))
        XCTAssertTrue(moment.hasPrefix("3 января 2027 г.") && moment.hasSuffix("14:30"), moment)
        XCTAssertFalse(WaitDay.moment(at(2026, 12, 27), now: at(2026, 12, 20), locale: ru, calendar: calendar).contains("2026"))
    }

    func testOnlyAChatWithSomethingWrittenUnderProtectionCounts() {
        var chat = Conversation(id: "1", peer_id: "2", name: "Bob")
        chat.last_id = "900"
        XCTAssertFalse(chat.hasProtectedMessages, "an open chat")
        chat.e2ee_since = "900"
        XCTAssertFalse(chat.hasProtectedMessages, "just turned protected")
        chat.last_id = "1001"
        XCTAssertTrue(chat.hasProtectedMessages)
        chat.is_request = true
        XCTAssertFalse(chat.hasProtectedMessages, "a stranger's message not accepted yet")
        var notes = Conversation(id: "3", peer_id: "1", name: "", is_saved: true)
        notes.e2ee_since = "0"
        XCTAssertFalse(notes.hasProtectedMessages)
        notes.last_id = "5"
        XCTAssertTrue(notes.hasProtectedMessages, "«Заметки» are lost with the key as well")
    }

    // MARK: The rule

    /// Until the list of chats is there, an account with nothing to lose looks the same as one whose chats are not known.
    func testSigningOutPromisesNothingUntilTheChatsAreKnown() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ways-\(UUID().uuidString)")
        folders.append(folder)
        let store = KeysStore(environment: .init(api: FakePasskeyService(keys: FakeKeysServer()).phone("acc_alice", "s1"), vault: MemoryKeyVault(), directory: folder,
                                                 serverKey: serverKey, pause: { _ in try await Task.sleep(nanoseconds: 1_000_000) }, defaults: defaults))
        store.start(account: "acc_alice", enabled: true)
        try await eventually("the ways back are known") { store.waysBack != nil }
        XCTAssertEqual(store.signOutLoss, .unknown)
        store.protects(false)
        XCTAssertEqual(store.signOutLoss, .nothing)
        store.protects(true)
        XCTAssertEqual(store.signOutLoss, .lost)

        // Signed out and in again: they are not known again.
        store.teardown()
        store.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed again") { store.waysBack != nil }
        XCTAssertEqual(store.signOutLoss, .unknown)
    }

    func testOnePhoneWithNothingIsAtRiskOnceThereIsSomethingToLose() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer())
        let store = try await confirmed(service)
        XCTAssertEqual(store.waysBack, WaysBack(passkey: false, code: false, devices: 0))
        store.protects(false)
        XCTAssertFalse(store.shouldKeepAccess)
        XCTAssertFalse(store.accessAtRisk)
        store.protects(true)
        XCTAssertTrue(store.shouldKeepAccess)

        store.keepAccessClosed()
        XCTAssertFalse(store.shouldKeepAccess)
        XCTAssertTrue(store.accessAtRisk, "the row in «Аккаунт» stays")
        try await pass(6.9, store, service)
        XCTAssertFalse(store.shouldKeepAccess)
        try await pass(0.2, store, service)
        XCTAssertTrue(store.shouldKeepAccess)
        store.keepAccessClosed()
        try await pass(29, store, service)
        XCTAssertFalse(store.shouldKeepAccess)
        try await pass(1, store, service)
        XCTAssertTrue(store.shouldKeepAccess)
        store.keepAccessClosed()
        try await pass(400, store, service)
        XCTAssertFalse(store.shouldKeepAccess)
        XCTAssertTrue(store.accessAtRisk)
    }

    func testTheSheetOpenedFromItsRowDoesNotMoveTheReminders() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer())
        let store = try await confirmed(service)
        store.keepAccessClosed()
        try await pass(3, store, service)
        // Opened from «Аккаунт» and closed, twice.
        store.keepAccessClosed(); store.keepAccessClosed()
        try await pass(4, store, service)
        XCTAssertTrue(store.shouldKeepAccess, "still a week after the first time")
        // Made there: nothing is put off, and deleting the passkey later begins anew.
        _ = await store.createPasskey(name: "iPhone 17")
        store.keepAccessClosed()
        XCTAssertFalse(store.accessAtRisk)
    }

    func testTheDemonstrationRemembersUntilItEnds() {
        let store = KeysStore(environment: .init(api: KeysAPI { _, _, _ in throw ApiError(message: "", status: 0) }, vault: MemoryKeyVault(),
                                                 directory: FileManager.default.temporaryDirectory, defaults: defaults), preview: true)
        store.protects(true)
        XCTAssertEqual(store.waysBack?.code, true, "the demonstration's account has a code")
        XCTAssertFalse(store.accessAtRisk)
        XCTAssertFalse(store.shouldCheckCode)
        store.keepAccessClosed(); store.codeCheckClosed()
        XCTAssertNil(defaults.persistentDomain(forName: suite), "nothing is written")
    }

    func testLaterIsRememberedAcrossLaunches() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer()), vault = MemoryKeyVault()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ways-\(UUID().uuidString)")
        for launch in 0..<2 {
            let store = store(service, vault: vault, folder: folder)
            store.start(account: "acc_alice", enabled: true)
            try await eventually("the ways back are known") { store.waysBack != nil && service.requests.contains("GET /keys/passkeys") }
            try await Task.sleep(nanoseconds: 30_000_000)
            XCTAssertEqual(store.shouldKeepAccess, launch == 0)
            store.keepAccessClosed()
        }
    }

    func testAPasskeyIsAWayBackOnlyWhileTheServiceTakesIt() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer())
        let store = try await confirmed(service)
        let created = await store.createPasskey(name: "iPhone 17")
        XCTAssertTrue(created)
        XCTAssertEqual(store.waysBack?.passkey, true)
        XCTAssertFalse(store.shouldKeepAccess)
        XCTAssertFalse(store.accessAtRisk)
        service.available = false
        try await pass(1, store, service)
        XCTAssertEqual(store.waysBack?.any, false)
    }

    func testAPasskeyMadeElsewhereCountsOnASystemWithoutPasskeys() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer())
        service.kept = [.init(id: "pk-1", account: "acc_alice", credential: Data([1]), backup: Data([1]), version: 1, name: "iPhone 17")]
        let store = try await confirmed(service, passkeys: false)
        XCTAssertFalse(store.passkeysShown)
        XCTAssertEqual(store.waysBack?.passkey, true)
        XCTAssertFalse(store.accessAtRisk)
    }

    func testACodeIsAWayBackAndDeletingItIsAsPuttingItOff() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer())
        let store = try await confirmed(service)
        let saved = await store.saveRecoveryCode(try XCTUnwrap(store.newRecoveryCode()))
        XCTAssertTrue(saved)
        XCTAssertEqual(store.waysBack, WaysBack(passkey: false, code: true, devices: 0))
        XCTAssertFalse(store.shouldKeepAccess)
        let deleted = await store.deleteRecoveryCode()
        XCTAssertTrue(deleted, store.notice ?? "")
        XCTAssertTrue(store.accessAtRisk)
        XCTAssertFalse(store.shouldKeepAccess, "the person has just been told")
        try await pass(7, store, service)
        XCTAssertTrue(store.shouldKeepAccess)
    }

    func testAnotherDeviceCountsOnlyWhileItWasInUseLately() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer())
        let old = try await confirmed(service)
        let code = try XCTUnwrap(old.newRecoveryCode())
        _ = await old.saveRecoveryCode(code)
        let new = store(service, "s2")
        new.start(account: "acc_alice", enabled: true)
        try await eventually("the new phone waits") { if case .unconfirmed = new.phase { return true }; return false }
        let restored = await new.restore(code: code)
        XCTAssertTrue(restored, new.notice ?? "")
        _ = await old.deleteRecoveryCode()
        try await pass(1, old, service)
        XCTAssertEqual(old.waysBack, WaysBack(passkey: false, code: false, devices: 1))
        XCTAssertFalse(old.accessAtRisk)

        // The other phone lies in a drawer: the service will not ask it to approve.
        let other = try XCTUnwrap(service.keys.devices.last?.id)
        service.keys.unused = [other]
        try await pass(8, old, service)
        XCTAssertEqual(old.waysBack?.devices, 0)
        XCTAssertTrue(old.shouldKeepAccess)
        // This phone itself is never its own way back.
        XCTAssertEqual(KeysAPI.hex(try XCTUnwrap(service.keys.devices.first?.id)), old.deviceID)
    }

    /// The app deleted and installed again: the phone confirms itself with the key the keychain
    /// kept. What it was before is no other device, whether or not its revocation has gone through: in the first day after a
    /// sign-in by QR the service does not take one and goes on listing it as a device in use.
    func testAPhoneInstalledAgainIsNotItsOwnWayBack() async throws {
        for (session, refused) in [("s1", false), ("s2", false), ("s2", true)] {
            let what = "\(session), \(refused ? "the revocation refused" : "revoked")"
            let service = FakePasskeyService(keys: FakeKeysServer()), vault = MemoryKeyVault()
            let old = store(service, vault: vault)
            old.start(account: "acc_alice", enabled: true)
            try await eventually("the ways back are known") { old.waysBack != nil }
            old.keepAccessClosed()
            let before = try XCTUnwrap(old.deviceID)
            old.teardown()
            // The app's own files and defaults go with it.
            defaults.removePersistentDomain(forName: suite)
            if refused { service.keys.unreachable["POST /keys/devices/revoke"] = 403 }
            let again = store(service, session, vault: vault)
            again.start(account: "acc_alice", enabled: true)
            try await eventually("\(what): it confirms itself") { again.phase == .confirmed }
            try await eventually("\(what): the ways back are known") { again.waysBack != nil }
            XCTAssertNotEqual(again.deviceID, before)
            XCTAssertEqual(service.keys.devices.contains { KeysAPI.hex($0.id) == before && $0.revocation == nil && !$0.replaced }, refused, what)
            XCTAssertEqual(again.waysBack, WaysBack(passkey: false, code: false, devices: 0), what)
            try await eventually("\(what): the sheet comes") { again.shouldKeepAccess }
            // A way back that is there counts all the same.
            let saved = await again.saveRecoveryCode(try XCTUnwrap(again.newRecoveryCode()))
            XCTAssertTrue(saved, what)
            XCTAssertFalse(again.accessAtRisk, what)
            again.teardown()
        }
    }

    func testNothingIsSaidWhileTheServiceHasNotAnswered() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer())
        service.keys.unreachable["GET /keys/backup/status"] = 0
        let store = store(service)
        store.start(account: "acc_alice", enabled: true)
        try await eventually("confirmed") { store.phase == .confirmed }
        try await eventually("the passkeys are known") { store.passkeys != nil }
        try await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertNil(store.waysBack)
        XCTAssertFalse(store.accessAtRisk)
        XCTAssertFalse(store.shouldKeepAccess)
        service.keys.unreachable = [:]
        store.refreshWaysBack()
        try await eventually("asked again at once") { store.shouldKeepAccess }
        // Answers of days ago are not enough for a sheet that comes by itself: another phone may have made a code.
        clock.now += 2 * day
        XCTAssertFalse(store.shouldKeepAccess)
        XCTAssertTrue(store.accessAtRisk)
    }

    func testALateAnswerDoesNotForgetTheCodeJustMade() async throws {
        let server = FakeKeysServer(), phone = server.phone("acc_alice", "s1"), clock = clock
        // The status is answered before the code is made and arrives after it.
        var held: CheckedContinuation<Void, Never>?
        var holds = false
        let api = KeysAPI { method, path, body in
            let answer = try await phone.send(method, path, body)
            if await MainActor.run(body: { holds && path == "/keys/backup/status" }) {
                await withCheckedContinuation { waiting in Task { @MainActor in held = waiting } }
            }
            return answer
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ways-\(UUID().uuidString)")
        folders.append(folder)
        let store = KeysStore(environment: .init(api: api, vault: MemoryKeyVault(), directory: folder, serverKey: serverKey,
                                                 now: { clock.now }, defaults: defaults))
        store.protects(true)
        store.start(account: "acc_alice", enabled: true)
        // This service knows nothing of passkeys (404): the rest is known all the same.
        try await eventually("known") { store.shouldKeepAccess }
        clock.now += day / 2
        holds = true
        store.refreshWaysBack()
        try await eventually("the answer is on its way") { held != nil }
        let saved = await store.saveRecoveryCode(try XCTUnwrap(store.newRecoveryCode()))
        XCTAssertTrue(saved)
        holds = false
        held?.resume()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(store.waysBack?.code, true)
        XCTAssertFalse(store.accessAtRisk)
        clock.now += 14 * day
        store.refreshWaysBack()
        try await eventually("its check is still counted") { store.shouldCheckCode }
    }

    /// On a computer the sheet comes over the window by itself, but never in the middle of something: words being
    /// written, a call, the screen shown, a viewer, a sheet or a menu over the window, or Zeyt not in front.
    func testTheSheetDoesNotBreakIntoWhatThePersonIsDoing() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer())
        let store = try await confirmed(service)
        XCTAssertTrue(store.shouldKeepAccess)
        XCTAssertEqual(store.reminder(at: ReminderMoment()), .keepAccess)
        let busy: [(String, ReminderMoment)] = [
            ("typing", ReminderMoment(typing: true)), ("a call", ReminderMoment(inCall: true)),
            ("the screen shown", ReminderMoment(sharingScreen: true)), ("a viewer", ReminderMoment(viewing: true)),
            ("a sheet or a menu", ReminderMoment(covered: true)), ("another app in front", ReminderMoment(atZeyt: false)),
        ]
        for (what, moment) in busy {
            XCTAssertFalse(moment.free, what)
            XCTAssertNil(store.reminder(at: moment), what)
        }
        XCTAssertTrue(store.shouldKeepAccess, "only put off, not closed")

        // With a code that is due, the check comes the same way, once the sheet is not owed any more.
        let code = try XCTUnwrap(store.newRecoveryCode())
        _ = await store.saveRecoveryCode(code)
        XCTAssertNil(store.reminder(at: ReminderMoment()), "there is a way back now, and the code is new")
        try await pass(14, store, service)
        XCTAssertEqual(store.reminder(at: ReminderMoment()), .checkCode)
        for (what, moment) in busy { XCTAssertNil(store.reminder(at: moment), what) }
    }

    // MARK: Checking the code

    func testTheCodeIsAskedAboutUntilThereIsAPasskey() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer())
        let store = try await confirmed(service)
        XCTAssertFalse(store.shouldCheckCode, "no code")
        let code = try XCTUnwrap(store.newRecoveryCode())
        _ = await store.saveRecoveryCode(code)
        XCTAssertFalse(store.shouldCheckCode)
        try await pass(14, store, service)
        XCTAssertTrue(store.shouldCheckCode)
        let wrong = await store.checkRecoveryCode(try XCTUnwrap(recoveryCodeGenerate()))
        XCTAssertFalse(wrong)
        XCTAssertTrue(store.shouldCheckCode, "a wrong code is not a check")
        let right = await store.checkRecoveryCode(code)
        XCTAssertTrue(right)
        XCTAssertFalse(store.shouldCheckCode)
        try await pass(30, store, service)
        XCTAssertTrue(store.shouldCheckCode)
        store.codeCheckClosed()
        XCTAssertFalse(store.shouldCheckCode)
        try await pass(30, store, service)
        XCTAssertTrue(store.shouldCheckCode)
        _ = await store.createPasskey(name: "iPhone 17")
        XCTAssertFalse(store.shouldCheckCode, "the passkey brings the chats back without the code")
    }

    func testACodeMadeOnAnotherPhoneIsAskedAboutFromWhenItIsFirstSeen() async throws {
        let service = FakePasskeyService(keys: FakeKeysServer())
        let store = try await confirmed(service)
        try await pass(100, store, service)
        service.keys.backups["acc_alice"] = (Data([1]), 1)
        try await pass(1, store, service)
        XCTAssertEqual(store.waysBack?.code, true)
        XCTAssertFalse(store.shouldCheckCode)
        try await pass(14, store, service)
        XCTAssertTrue(store.shouldCheckCode)
    }
}
