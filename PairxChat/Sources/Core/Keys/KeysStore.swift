import Combine
import Foundation
import ZeytCrypto

/// This device's place in the account's end-to-end encryption: the account key, this device's
/// certificate and MLS database, confirming a new device, the recovery code and safety numbers.
///
/// The first device of an account makes the account key without asking. Every later one starts unconfirmed: it is
/// confirmed by an old device (its QR, or 8 digits when there is no camera), by the recovery code, or — when nothing is
/// left — by a new account key behind the password and a letter's code. The service relays and stores; everything it hands
/// back is checked again here. Nothing is shown until the chat's server announces `mls` and the app carries the delivery
/// service's key. A device whose app was installed again still holds the account key and confirms itself (`comeBack`),
/// and so does a phone whose session ended without anyone disconnecting it, once it knows its owner's face (`comeBackByKey`).
@MainActor final class KeysStore: ObservableObject {
    enum Phase: Equatable {
        /// The server or this build does not do end-to-end encryption yet: no screen mentions it.
        case off
        case checking
        /// The account has a key and this device does not hold it.
        case unconfirmed(Unconfirmed)
        case confirmed
        /// The check could not finish (no network); `retry` starts again.
        case failed(String)
    }
    struct Unconfirmed: Equatable {
        /// Confirmed phones and computers of the account, which can confirm this one; never what this one was before.
        var otherDevices: Int
        var hasBackup: Bool
        /// This device was confirmed, and the account's key was replaced since: what it has is kept.
        var replaced = false
    }
    /// The new device's side of a link.
    enum Link: Equatable {
        case idle, starting
        /// The QR to show the old device, until `expires`.
        case showing(qr: String, expires: Date)
        /// The code went through; waiting for the old device's «Подтвердить».
        case codeAccepted
        case finishing
        case failed(String)
    }
    /// A new device asking to be confirmed, as the old device shows it.
    struct Approval: Equatable, Identifiable {
        let id: Data
        let qrText: String
        let request: Data
        let device: KeysAPI.LinkDevice
        let kind: DeviceKindValue
    }
    /// The old device's side of a link.
    enum Approve: Equatable {
        case idle, starting
        /// The 8 digits to type on the new device.
        case code(String, expires: Date)
        /// A sign-in after the password: the 6 digits to type on the device signing in, who it is, and whether the code
        /// shown before did not match.
        case signInCode(String, device: KeysAPI.LinkDevice, wrong: Bool, expires: Date)
        case checking
        case asking(Approval)
        case sending
        case approved, denied
        case failed(String)
    }
    enum Verification: Equatable { case unverified, verified, changed }
    struct Safety: Equatable {
        let digits: String
        /// What the QR code shows (`ZEYTSAFE1-…`).
        let qrText: String
        let state: Verification
        /// The person's account key now, for `markVerified`.
        let theirKey: Data
    }
    struct Environment {
        var api: KeysAPI
        var vault: KeyVault
        /// Application Support/Keys: one SQLCipher database per account, excluded from backups.
        var directory: URL
        /// The delivery service's external-sender key built into the app; nil: no E2EE.
        var serverKey: Data?
        var now: @Sendable () -> Date = { Date() }
        var pause: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
        /// Where the reminders about the way back are kept (WaysBack.swift).
        var defaults: UserDefaults = .standard
        /// Knows the owner by face or fingerprint; nil (the Mac, the demonstration): this device never comes back by its key.
        var marker: ReturnMarker?
        /// Proves the owner to the service (OwnerProof.swift); nil (the Mac, the demonstration): this device has no such key.
        var ownerKey: OwnerKey?
    }

    /// How long a link waits (the relay's `LINK_TTL`).
    static let linkLifetime: TimeInterval = 600
    /// Key packages kept on the service for others to add this device; refilled below `packagesLow`.
    static let packagesKept = 50
    static let packagesLow = 20

    @Published private(set) var phase: Phase = .off
    /// Moves when someone is marked verified or no longer is.
    @Published private(set) var verifiedRevision = 0
    @Published private(set) var link: Link = .idle
    @Published private(set) var approve: Approve = .idle
    /// «Новый вход»: a new device of the account put its link on the relay (the chat's `key_link` frame).
    @Published private(set) var waitingLink: Data?
    /// The waiting link is a sign-in: only a camera approves it,
    /// so a computer sends the person to the phone.
    @Published private(set) var waitingSignIn = false
    /// Who waits, once the relay said: «MacBook Pro · Алматы» on the «Новый вход» sheet.
    @Published private(set) var waitingDevice: KeysAPI.LinkDevice?
    /// The waiting sign-in types a code: «Одобрить» shows 6 digits here, on a phone or a computer.
    var waitingCode: Bool { waitingDevice?.code == true }
    /// The sign-in being approved by code, for «Повторить».
    private(set) var signInLink: Data?
    /// The account's confirmed devices, ids in hex: «Устройства» marks their sessions.
    @Published private(set) var confirmedDevices: Set<String> = []
    /// Of those, the phones and computers the service has seen within a week: they can approve a sign-in. nil until asked.
    @Published private var recentDevices: Set<String>?
    @Published private(set) var backup: KeysAPI.BackupStatus? { didSet { noteCode(); askForCode() } }
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    /// «Устройство украдено», from the moment the device is being disconnected until everything is done.
    @Published private(set) var replacement: KeyReplacement?
    /// A new account key asked for here without a confirmed device: the service makes it the account's when the wait
    /// ends, unless a confirmed device or the code from the letter stops it.
    @Published private(set) var keyWait: PendingAction?
    /// The hour before the recovery code may be replaced or deleted, begun here (В2).
    @Published private(set) var backupWait: PendingAction?
    /// The account's passkeys and whether the service does them;
    /// nil until asked.
    @Published private(set) var passkeys: KeysAPI.Passkeys?
    /// The hour before a passkey may be deleted or another one added, begun here: the recovery code's hour.
    @Published private(set) var passkeyWait: PendingAction?
    /// The system's passkeys with the PRF extension; nil where there are none (before iOS 18): nothing about passkeys
    /// is shown then.
    var passkeySystem: PasskeySystem?
    /// The sign-in's own requests, which need no session: a passkey is answered through them.
    var signInClient: AuthClient?
    /// The server replaces the account key without losing the history (`key_replace`).
    @Published private(set) var replaces = false
    /// The history is being put into the archive: how far that is, or what stopped it.
    @Published private(set) var saving: SealedChats.Progress?
    @Published private(set) var savingFailed: String?
    /// The chats go on under the new key: how far that is.
    @Published private(set) var moving: SealedChats.Progress?
    /// The service said at the last check that this device does not count.
    private var denied = false
    private var keptRead: KeptRead?
    /// Moves when this becomes another device of the account, confirmed all along (`followConfirmed`).
    @Published private(set) var deviceRevision = 0
    /// A device of the account was revoked here: the protected chats remove it now, not when the server proposes it.
    var onRevoked: (() -> Void)?
    /// Face ID, Touch ID or the device's passcode before what a thief with the unlocked app would do first (package В2,
    /// as Apple's Stolen Device Protection asks): disconnecting a device, replacing or deleting the recovery code. The
    /// reason is shown with the system's prompt. nil in tests and the demonstration: nothing is asked.
    var confirmOwner: (@MainActor (String) async -> Bool)?
    /// Asked before this device confirms itself after the app was installed again (`comeBack`): the app may have had a
    /// passcode of its own, which went with its files. nil: nothing is asked.
    enum Consent: Equatable { case given, refused, impossible }
    var confirmReturn: (@MainActor () async -> Consent)?
    /// The owner said no: not asked again until «Повторить» or the next launch.
    private var returnRefused = false
    /// This phone may come back by its own key once the person shows their face: the button on «Подтвердите этот iPhone».
    @Published private(set) var canReturn = false
    /// The person is being asked for it: whatever ends this store's account takes the prompt away.
    private var asking: Task<ReturnCheck, Never>?
    /// The device whose mark is known to be tried: not asked of the Keychain again.
    private var marked: Data?
    /// The device whose owner key was sent to the service in this launch, taken or not.
    private var ownerSent: Data?
    /// The owner was just asked, for the step this one goes on with: asked once, not twice in a row.
    private var ownerAt: Date?
    private func owner(_ reason: String) async -> Bool {
        guard let confirmOwner else { return true }
        if let at = ownerAt, environment.now().timeIntervalSince(at) < 120 { ownerAt = nil; return true }
        if await confirmOwner(reason) { return true }
        notice = Strings.Owner.cancelled
        return false
    }

    private let environment: Environment
    private let preview: Bool
    private var account: String?
    private var enabled = false
    /// What is kept for the account, as it is saved.
    private var record: AccountKeys? {
        didSet {
            if replacement != record?.replacement { replacement = record?.replacement }
            if keyWait != record?.keyWait { keyWait = record?.keyWait }
        }
    }
    /// The device in use and its database: the record's current one, while the service counts it.
    private var keys: DeviceKeys?
    private var device: MlsDevice?
    /// The staged device's open database.
    private var made: (id: Data, device: MlsDevice)?
    /// The engine over `device`, one for as long as it is open (`sealedChats`).
    private var engine: (device: MlsDevice, chats: SealedChats)?
    private var generation = 0
    private var linkTask: Task<Void, Never>?
    private var approveTask: Task<Void, Never>?
    /// The new device's offer while it links: its signer goes into the database once the grant comes.
    private var offer: (offer: LinkOffer, signer: MlsSigner, deviceID: Data, expires: Date)?
    /// The state of the letter whose code is being typed. The screens follow it (`awaitingReplaceCode`).
    @Published private var replacing: String?
    private var savingTask: Task<Void, Never>?
    private var finishing: Task<Void, Never>?

    init(environment: Environment, preview: Bool = false) {
        self.environment = environment; self.preview = preview
        if preview {
            phase = .confirmed
            // `--keep-access` and `--check-code` (a Dev build, Brand.launch): the demonstration's account with no way back,
            // and one whose recovery code was not checked for long.
            backup = KeysAPI.BackupStatus(exists: Brand.launch("--keep-access") == nil, version: 1)
            passkeys = KeysAPI.Passkeys(available: true, rpID: Passkey.relyingParty, passkeys: [])
            replaces = true
            if Brand.launch("--check-code") != nil { reminders = ("", KeyReminders(code: CodeReminder(.distantPast))) }
        }
    }

    var api: KeysAPI { environment.api }
    /// The demo: screens show sample keys and never call the service.
    var isPreview: Bool { preview }
    /// This device's id in hex, to tell it among the account's devices.
    var deviceID: String? { keys.map { KeysAPI.hex($0.deviceID) } }
    /// What «Файлы» on the Mac needs of this confirmed device: who the account is, its key and
    /// the key's seed to sign the Mac's record in the storage, and this device's id. nil while it is not confirmed.
    var filesIdentity: (account: String, accountKey: Data, accountSeed: Data, deviceID: Data)? {
        guard phase == .confirmed, let keys, let key = try? AccountKey.fromSeed(seed: keys.accountSeed).publicKey() else { return nil }
        return (keys.accountID, key, keys.accountSeed, keys.deviceID)
    }

    // MARK: Protected chats

    /// What is known of this device for its protected chats. `unknown`: nobody has answered yet, for want of a network or
    /// of time; `refused`: the service said that it does not count, or there is no end-to-end encryption.
    enum Standing { case confirmed, unknown, refused }
    var standing: Standing {
        switch phase {
        case .confirmed: return .confirmed
        case .unconfirmed: return .refused
        case .off: return account == nil ? .unknown : .refused
        // Refused, and then the connection went: it is refused all the same.
        case .checking, .failed: return denied ? .refused : .unknown
        }
    }

    /// Tells whether this device is confirmed: what it is now, then every change, also to another device that is —
    /// each time after the store itself says so. `$phase` tells of a change before the value is set, and whoever asked
    /// the store for its engine or its archive in that moment got nothing: the chat was left without them until the
    /// app's next launch.
    func followConfirmed(_ tell: @escaping @MainActor (Standing) -> Void) -> AnyCancellable {
        var told: (standing: Standing, device: Int)?
        return $phase.map { _ in }.merge(with: $deviceRevision.map { _ in }).receive(on: DispatchQueue.main).sink { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let now = (standing: self.standing, device: self.deviceRevision)
                guard told?.standing != now.standing || (now.standing == .confirmed && told?.device != now.device) else { return }
                told = now
                tell(now.standing)
            }
        }
    }

    /// Whether this device does protected chats: true also while that is being checked or the check could not finish; false:
    /// it is not confirmed; nil: neither is said, the server does not offer them or was not asked yet.
    var mayProtect: Bool? {
        switch phase { case .checking, .confirmed, .failed: true; case .unconfirmed: false; case .off: nil }
    }

    /// The engine of protected chats on this device, once it is confirmed: its groups live in
    /// the device's own database, its state beside it. nil until then, and in the demonstration. One engine for a
    /// device: a chat made anew gets the same one, over its own connection (`link`).
    func sealedChats(link: SealedLink, notices: SealedNoticeStore? = nil) -> SealedChats? {
        guard !preview, phase == .confirmed, let keys, let device, let account else { return nil }
        if let engine, engine.device === device {
            engine.chats.use(link)
            return engine.chats
        }
        guard let secret = try? AccountKey.fromSeed(seed: keys.accountSeed) else { return nil }
        // A device this one took the place of follows no group any more: nothing would let its changes go.
        for before in record?.past ?? [] where before.deviceID != keys.deviceID && folder(account, before) != folder(account, keys) {
            try? FileManager.default.removeItem(at: folder(account, before).appendingPathComponent("changes"))
        }
        let chats = SealedChats(device: device, me: .init(account: account, key: secret.publicKey(), version: keys.accountKeyVersion), account: secret, link: link,
                           directory: KeysSealedDirectory(api: api, device: keys.deviceID),
                           storage: FileSealedChatsStorage(url: folder(account, keys).appendingPathComponent("chats.json")),
                           changes: SealedChanges(folder: folder(account, keys).appendingPathComponent("changes", isDirectory: true), storageKey: keys.storageKey), notices: notices, verified: keys.verified)
        engine = (device, chats)
        return chats
    }

    /// What this device keeps of its protected chats, whatever device of the account it has been; nil until it is
    /// confirmed, and in the demonstration.
    func sealedArchive() -> SealedArchive? {
        guard !preview, phase == .confirmed, let account, let key = record?.archiveKey else { return nil }
        // The one read before the confirmation (`keptArchive`) goes on: the file is open once.
        if let read = keptRead, read.account == account, let archive = read.archive { return archive }
        return SealedArchive.open(folder: folder(account), key: key)
    }

    /// The same archive while nothing is known of this device yet (`standing`), for reading alone: what it opened before is
    /// shown without a network. Only of a device that was confirmed here, and only one that is there already.
    private struct KeptRead { let account: String; weak var archive: SealedArchive? }
    func keptArchive(of account: String) async -> SealedArchive? {
        guard !preview, standing == .unknown, let kept = try? environment.vault.load(account), kept.current != nil, let key = kept.archiveKey else { return nil }
        let folder = folder(account)
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("vault.db").path) else { return nil }
        let archive = await Task.detached(priority: .userInitiated) { SealedArchive.open(folder: folder, key: key) }.value
        guard standing == .unknown, self.account == nil || self.account == account else { return nil }
        if let archive { keptRead = KeptRead(account: account, archive: archive) }
        return archive
    }

    // MARK: Start and end

    /// After sign-in and whenever the chat's server says whether it does `mls`: the screens follow `enabled`.
    func start(account: String, enabled: Bool) {
        guard !preview else { return }
        let same = self.account == account && self.enabled == enabled
        guard !same || phase == .off || isFailed else { return }
        self.account = account; self.enabled = enabled
        generation += 1
        cancelTasks()
        // What went on is not this start's, and does not end it.
        busy = false
        guard enabled, environment.serverKey != nil else { phase = .off; return }
        phase = .checking
        let token = generation
        // The person asked for none of it, so nothing here asks them to prove who they are.
        Task { [weak self] in await OwnerProof.$quiet.withValue(true) { await self?.check(account, token) } }
    }
    func retry() { if let account { returnRefused = false; phase = .off; start(account: account, enabled: enabled) } }
    /// Sign-out or a switch of account: requests stop and late answers are dropped.
    func teardown() {
        generation += 1
        cancelTasks()
        account = nil; denied = false; keptRead = nil; record = nil; keys = nil; device = nil; made = nil; engine = nil; offer = nil; replacing = nil; backupWait = nil
        if !preview { passkeys = nil }
        passkeyWait = nil; returnRefused = false; canReturn = false; marked = nil; ownerSent = nil
        phase = preview ? .confirmed : .off
        link = .idle; approve = .idle; waitingLink = nil; confirmedDevices = []; recentDevices = nil; waysAsked = nil; reminders = nil; hasProtected = false; protectsKnown = false
        backup = nil; busy = false; notice = nil
        replaces = false; saving = nil; savingFailed = nil; moving = nil
    }
    /// The session ended for good: this device's keys go with it (the service revoked the device with the session).
    func forget(account: String) {
        engine?.chats.changes?.close()
        teardown()
        try? environment.vault.clear(account)
        environment.marker?.clear(account)
        environment.ownerKey?.clear(account)
        environment.defaults.removeObject(forKey: Self.ownerMark(account))
        try? FileManager.default.removeItem(at: folder(account))
    }
    /// The account's session ended, or it signed in anew: its keys stay, but what one session prepared is not sent in the
    /// next (`Registration.endsWithSession`). Only noted here, outside the Keychain, which may be closed now: the next check
    /// lets go of it before anything is sent, and sends nothing until it could (`leaveEarlierSession`).
    static func newSession(of account: String, in defaults: UserDefaults = .standard) { defaults.set(true, forKey: sessionMark(account)) }
    private static func sessionMark(_ account: String) -> String { "zeyt.keys.session.new.\(account)" }
    private func leaveEarlierSession(_ account: String) throws {
        guard environment.defaults.bool(forKey: Self.sessionMark(account)) else { return }
        if let staged = record?.staged, staged.pending?.endsWithSession == true { try drop(staged) }
        if record?.returnAsked != nil { try save(account) { $0.returnAsked = nil } }
        environment.defaults.removeObject(forKey: Self.sessionMark(account))
    }
    func clearNotice() { notice = nil }

    private var isFailed: Bool { if case .failed = phase { return true }; return false }
    private func cancelTasks() {
        asking?.cancel(); asking = nil
        linkTask?.cancel(); linkTask = nil; approveTask?.cancel(); approveTask = nil
        savingTask?.cancel(); savingTask = nil; saving = nil
        finishing?.cancel(); finishing = nil
    }

    private func check(_ account: String, _ token: Int) async {
        do {
            record = try environment.vault.load(account)
            try leaveEarlierSession(account)
            try await settleWait(token)
            let lost = record?.staged.map { $0.pending == .switching && isLost($0) } ?? false
            switch record?.staged?.pending {
            // A replacement whose code is being typed goes on, and one that waits on the service.
            case .replacement where replacing != nil || record?.keyWait != nil: break
            // Its database went with the app's files, or is damaged: there is nothing to go on with, only its outcome to
            // find out.
            case .switching where lost: try await settleLostSwitch(account, token)
            // One being prepared waits for the person. Only if its switch was sent is there anything to find out, and
            // until that is known this device is neither the one nor the other.
            case .switching: if record?.replacement?.sent == true, try await settleSwitch(token) == false { record = try environment.vault.load(account) }
            default: _ = try await settle(token)
            }
            guard generation == token else { return }
            let opened = try record?.current.flatMap { try openDevice(account, $0) }
            if let stored = record?.current, let opened {
                keys = stored; device = opened
                let confirmed = try await stillConfirmed(account, stored)
                guard generation == token else { return }
                denied = !confirmed
                if confirmed {
                    phase = .confirmed
                    refreshAfterConfirming(token)
                    return
                }
            }
            // A sign-in approved by another device, or opened with the recovery code, brought the keys with it: they take
            // this device's place now, with nothing more for the person to do.
            if let given = Self.signedIn, given.account == account {
                Self.signedIn = nil
                keys = nil; device = nil; engine = nil
                try await install(account: account, key: given.key, version: 0, cert: given.cert, signer: given.signer, deviceID: given.deviceID,
                                  pending: .device, verified: given.verified, token)
                return
            }
            // The database is gone, the account has another key, or the service does not count this device. Nothing
            // goes on the service's word: the device is not used until a check finds it confirmed, and stays where it
            // is when a new one takes its place.
            keys = nil; device = nil; engine = nil
            let key = try await api.accountKey(account)
            guard generation == token else { return }
            if let key {
                if let stored = record?.current, opened == nil, try await comeBack(account, as: stored, key, token) { return }
                guard generation == token else { return }
                if let stored = record?.current, try await comeBackByKey(account, as: stored, key, asked: false, token) { return }
                guard generation == token else { return }
                try await showUnconfirmed(account, token, replaced: record?.current.map { $0.accountKeyVersion < key.version } ?? false)
            } else if record?.current == nil, record?.past.isEmpty != false {
                try await createFirst(account, token)
            } else {
                // The account had a key, so this is no reason to make another.
                throw KeysAPI.bad
            }
        } catch {
            guard generation == token else { return }
            phase = .failed(Self.message(error))
        }
    }

    /// The app was deleted and installed again, or the phone restored from its backup, or the
    /// database was damaged on the disk: the keychain kept this device's record with the account key, its database is gone
    /// or will never open. The key certifies a new device here, as after the recovery code, and the service puts it in the
    /// place of the earlier one, in the same session.
    ///
    /// Only when this very device still counts: its key is the account's now, and the service lists it among the active
    /// ones. One disconnected from another device is not listed, one of an earlier key does not match, and both go the
    /// ordinary way, as does one the service refuses. Its word can only stop this: what it could wrongly allow is what
    /// the key here allows anyway. False: the ordinary way.
    private func comeBack(_ account: String, as stored: DeviceKeys, _ key: KeysAPI.AccountKey, _ token: Int) async throws -> Bool {
        let secret = try AccountKey.fromSeed(seed: stored.accountSeed)
        guard key.version == stored.accountKeyVersion, key.publicKey == secret.publicKey() else { return false }
        let devices = try await api.devices(account)
        guard generation == token else { throw CancellationError() }
        // Revocations are listed for 30 days only, so «not among the revoked» would say nothing.
        guard devices.active.contains(where: { $0.id == stored.deviceID && $0.cert == stored.cert }),
              !devices.revoked.contains(where: { $0.id == stored.deviceID }) else { return false }
        if let confirmReturn {
            if returnRefused { throw ApiError(message: Strings.Owner.cancelled, status: 0) }
            let consent = await confirmReturn()
            guard generation == token else { throw CancellationError() }
            switch consent {
            case .given: break
            case .impossible: return false
            case .refused:
                returnRefused = true
                throw ApiError(message: Strings.Owner.cancelled, status: 0)
            }
        }
        do {
            try await install(account: account, key: secret, version: stored.accountKeyVersion, cert: nil, signer: nil, deviceID: nil, pending: .device,
                              markerOf: stored.markerDevice, token)
        } catch is Refusal { return false }
        // A new key asked for while this device could not be confirmed is not needed any more: `install` has cancelled it.
        if generation == token, record?.keyWait != nil, record?.staged == nil { try save(account) { $0.keyWait = nil } }
        return true
    }

    /// This phone's session ended without anyone disconnecting it — the password was reset, or the session expired — and no
    /// other device of the account is left to confirm it. The
    /// account key it kept certifies a new device here, if all of it is true:
    ///
    /// - the account's key is still this one, of the same version;
    /// - the service says of this very device that it may come back, and there is no signed revocation of it;
    /// - the person passes the biometric check of the mark made when the device was confirmed (ReturnMarker);
    /// - no new account key was asked for here: coming back would cancel it, and may be refused after that.
    ///
    /// The person is asked by itself once after signing in; after that only when they press the button (`asked`). False:
    /// the ordinary way.
    private func comeBackByKey(_ account: String, as stored: DeviceKeys, _ key: KeysAPI.AccountKey, asked: Bool, _ token: Int) async throws -> Bool {
        let secret = try AccountKey.fromSeed(seed: stored.accountSeed)
        var may = false
        if let marker = environment.marker, (try? marker.tried(account)) == stored.markerDevice, marker.exists(account),
           key.version == stored.accountKeyVersion, key.publicKey == secret.publicKey(),
           record?.keyWait == nil, record?.staged?.pending != .replacement, replacing == nil {
            let devices = try await api.devices(account)
            guard generation == token else { throw CancellationError() }
            let revoked = devices.revoked.first { $0.id == stored.deviceID }
            may = revoked?.mayReturn == true && revoked?.revocation == nil && !devices.active.contains { $0.id == stored.deviceID }
        }
        if canReturn != may { canReturn = may }
        guard may, let marker = environment.marker else {
            if asked { notice = Strings.Keys.returnFailed }
            return false
        }
        denied = true
        guard asked || record?.returnAsked != true else { return false }
        let question = Task { @MainActor [weak self] () -> ReturnCheck in
            guard await marker.ready(), let self, self.generation == token else { return .cancelled }
            // Noted before the prompt: however the app ends meanwhile, it does not come by itself again.
            if !asked { do { try self.save(account) { $0.returnAsked = true } } catch { return .cancelled } }
            return await marker.check(account, for: stored.markerDevice, reason: Strings.Keys.returnReason)
        }
        asking = question
        let answer = await question.value
        // Signed out, or another account opened, while the prompt was up: nothing is sent.
        guard generation == token else { throw CancellationError() }
        asking = nil
        // Another device confirmed this one meanwhile.
        guard record?.current?.deviceID == stored.deviceID else { return phase == .confirmed }
        switch answer {
        case .passed: break
        case .cancelled: return false
        case .failed, .gone:
            // The faces are others now: there is nothing to try again with, and no button for it.
            if answer == .gone || !marker.exists(account) { canReturn = false }
            notice = Strings.Keys.returnFailed
            return false
        }
        do {
            try await install(account: account, key: secret, version: stored.accountKeyVersion, cert: nil, signer: nil, deviceID: nil, pending: .returning,
                              previous: stored.deviceID, markerOf: stored.markerDevice, token)
        } catch let refusal as Refusal {
            guard generation == token else { throw CancellationError() }
            canReturn = false
            notice = refusal.error.message
            return false
        }
        return true
    }

    /// «Вернуть доступ»: the same, asked for by the person.
    func returnAccess() async -> Bool {
        guard case .unconfirmed = phase, canReturn, let account, !busy, replacing == nil, link != .finishing else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            // One sent before whose answer was lost: the person was asked for it already.
            if record?.staged?.pending == .returning, case .taken = try await settle(token) {
                guard generation == token else { return false }
                try adopt(account, token)
                return true
            }
            guard generation == token, let key = try await api.accountKey(account), generation == token, let stored = record?.current else { return false }
            return try await comeBackByKey(account, as: stored, key, asked: true, token) && generation == token
        } catch {
            guard generation == token else { return false }
            notice = Self.message(error)
            return false
        }
    }

    /// The mark of the person's face for this confirmed device: made once, when it is confirmed or at the first start of a
    /// build that knows of it. A phone that came back or whose app was installed again goes on with the one it had, whole or
    /// not (`DeviceKeys.markerOf`).
    private func makeMarker() {
        guard !preview, phase == .confirmed, let marker = environment.marker, let account, let device = keys?.markerDevice, marked != device else { return }
        do {
            if try marker.tried(account) != device { try marker.make(account, for: device) }
            marked = device
        } catch {}  // the Keychain is locked: when the app is opened next (`refreshWaysBack`)
    }

    /// This confirmed device's owner key on the service: made and sent when the device is confirmed, or at the first start of a
    /// build that knows of it; made anew only when the faces surely changed, for it counts from the day it is sent. What the
    /// service took is remembered; a failure — also a service of before it (404) — waits in silence for the next launch.
    private func registerOwnerKey() {
        guard !preview, phase == .confirmed, let owner = environment.ownerKey, let account, let device = keys?.deviceID, ownerSent != device else { return }
        let publicKey: Data?
        switch owner.state(account) {
        case .ready(let key): publicKey = key
        case .changed:
            guard let key = try? owner.make(account) else { return }
            publicKey = key
        case .noBiometry: owner.clear(account); publicKey = nil
        case .unknown: return  // when the app is opened next (`refreshWaysBack`)
        }
        ownerSent = device
        let mark = Self.ownerMark(account), value = KeysAPI.hex(device) + " " + (publicKey?.base64EncodedString() ?? "none")
        guard environment.defaults.string(forKey: mark) != value else { return }
        Task { [weak self] in
            guard let self, (try? await self.api.setOwnerKey(publicKey)) != nil, self.account == account else { return }
            self.environment.defaults.set(value, forKey: mark)
        }
    }
    static func ownerMark(_ account: String) -> String { "zeyt.keys.owner.sent.\(account)" }

    /// What this device was before the app was installed again, or before it was confirmed anew: its revocation signed by
    /// the account key, so that every app refuses it without the service's word. One that is not taken now — in the first day after a sign-in by QR — is
    /// sent later. Once the service has it, nothing is left to keep the earlier device for — unless its database is still
    /// here: its history is in there alone, and stays until a new account key's archive has it (`finishReplacement`).
    /// Its time is after the new device was registered, by the service's clock as well: what the earlier one wrote is
    /// recorded by that clock, and only what was recorded before the revocation stays verified — for everyone in the chats. A
    /// phone whose clock is behind would otherwise strike out its own last messages. The service's word moves it by a day
    /// at most.
    private func endEarlier(_ token: Int) async {
        guard let account, let keys, let secret = try? AccountKey.fromSeed(seed: keys.accountSeed) else { return }
        let earlier = (record?.past ?? []).filter { $0.accountKeyVersion == keys.accountKeyVersion && $0.deviceID != keys.deviceID }
        guard !earlier.isEmpty, let devices = try? await api.devices(account) else { return }
        let now = environment.now().timeIntervalSince1970
        let registered = devices.active.first { $0.id == keys.deviceID }?.createdAt.timeIntervalSince1970 ?? now
        let ended = UInt64(max(now, min(registered, now + 86_400))) + 1
        for one in earlier {
            guard generation == token else { return }
            let revoked = devices.revoked.first { $0.id == one.deviceID }
            if revoked?.revocation == nil, revoked != nil || devices.active.contains(where: { $0.id == one.deviceID }) {
                guard let revocation = try? secret.revoke(accountId: account, accountKeyVersion: keys.accountKeyVersion, deviceId: one.deviceID, revokedAt: ended),
                      (try? await OwnerProof.$quiet.withValue(true, operation: { try await api.revoke(revocation) })) != nil else { continue }
                guard generation == token else { return }
                try? device?.noteRevoked(revocation: revocation)
                confirmedDevices.remove(KeysAPI.hex(one.deviceID))
                recentDevices?.remove(KeysAPI.hex(one.deviceID))
                onRevoked?()
            }
            if !hasDatabase(one) { try? letGo(of: one) }
        }
    }

    private func hasDatabase(_ device: DeviceKeys) -> Bool {
        FileManager.default.fileExists(atPath: folder(device.accountID, device).appendingPathComponent("device.db").path)
    }

    /// A device's database; nil when it is gone, does not open with the kept key (the app installed again, a restored
    /// phone: the keychain item stays behind, the files do not) or is damaged, which only a new device mends (`comeBack`).
    /// Any other failure — a locked phone, no space — is not a reason for one: the file is read the next time. A damaged one
    /// stays where it is, in the folder of a device this one was, until that is let go of (`finishReplacement`) or the
    /// person signs out.
    private func openDevice(_ account: String, _ stored: DeviceKeys) throws -> MlsDevice? {
        let file = folder(account, stored).appendingPathComponent("device.db").path
        guard FileManager.default.fileExists(atPath: file) else { return nil }
        // Checked again while it is open (the server's features changed, a retry): the same one, not a second over the
        // same database.
        if let device, keys?.accountID == account, keys?.deviceID == stored.deviceID { return device }
        if let made, made.id == stored.deviceID { return made.device }
        do { return try MlsDevice.open(path: file, storageKey: stored.storageKey) }
        catch GroupError.WrongStorageKey { return nil }
        catch GroupError.Damaged { return nil }
    }
    /// Whether the device's database is surely gone or damaged: one that cannot be read now is not.
    private func isLost(_ device: DeviceKeys) -> Bool {
        do { return try openDevice(device.accountID, device) == nil } catch { return false }
    }

    /// Whether the service still counts this device under the current account key.
    private func stillConfirmed(_ account: String, _ keys: DeviceKeys) async throws -> Bool {
        async let key = api.accountKey(account)
        async let listed = api.devices(account)
        let (current, devices) = try await (key, listed)
        if let revoked = devices.revoked.first(where: { $0.id == keys.deviceID }) {
            if let revocation = revoked.revocation { try? device?.noteRevoked(revocation: revocation) }
            return false
        }
        note(devices.revoked)
        noteActive(devices.active)
        return current?.version == keys.accountKeyVersion && devices.active.contains { $0.id == keys.deviceID }
    }

    private func showUnconfirmed(_ account: String, _ token: Int, replaced: Bool = false) async throws {
        async let listed = api.devices(account)
        async let status = api.backupStatus()
        // A new key deletes the passkeys: the screen that offers one says first that there are some. Without an answer it
        // offers what it knows of.
        async let ways = try? api.passkeys()
        let (devices, backup, passkeys) = try await (listed, status, ways)
        guard generation == token else { return }
        self.backup = backup
        self.passkeys = passkeys
        noteActive(devices.active)
        // What this phone was itself before the app was installed again is nobody to ask.
        let own = ownDevices
        // Only a device in use lately can approve: with none, the screen offers the code or a new key,
        // and the service makes the key without the days.
        let phones = devices.active.filter { $0.kind == "full" && $0.recent && !own.contains($0.id) }.count
        phase = .unconfirmed(Unconfirmed(otherDevices: phones, hasBackup: backup.exists, replaced: replaced))
    }

    /// Every device of the account this one is or has been. The service may go on listing an earlier one as active and in
    /// use: until its revocation goes through (`endEarlier`) it knows nothing of the app installed again.
    private var ownDevices: Set<Data> { Set(([record?.current, record?.staged].compactMap { $0 } + (record?.past ?? [])).map(\.deviceID)) }

    /// The account's first device: the account key is made here, silently.
    private func createFirst(_ account: String, _ token: Int) async throws {
        let key = try AccountKey.generate()
        do {
            try await install(account: account, key: key, version: 1, cert: nil, signer: nil, deviceID: nil, pending: .account, token)
        } catch let refusal as Refusal where refusal.error.status == 409 {
            // Another device of the account was first: this one links to it.
            guard generation == token else { return }
            try await showUnconfirmed(account, token)
        }
    }

    // MARK: Taking a place

    /// The service surely did not take the staged device, and never will.
    private struct Refusal: Error { let error: ApiError }

    private enum Settled { case nothing, taken, refused(ApiError) }

    private func save(_ account: String, _ change: (inout AccountKeys) -> Void) throws {
        // Never over what is kept: only an account with nothing kept starts with nothing.
        let kept = record?.accountID == account ? record : try environment.vault.load(account)
        var changed = kept ?? AccountKeys(accountID: account)
        change(&changed)
        try environment.vault.save(changed)
        record = changed
    }

    /// Makes a device, registers it and puts it in this one's place. `cert` nil: the account key certifies a fresh
    /// device itself (first device, recovery); otherwise the old device's grant carries it.
    private func install(account: String, key: AccountKey, version: UInt32, cert: Data?, signer: MlsSigner?, deviceID: Data?,
                         pending: Registration, verified: [String: Data] = [:], previous: Data? = nil, markerOf: Data? = nil, _ token: Int) async throws {
        // One staged before may turn out to be this device already.
        if case .taken = try await settle(token) {
            guard generation == token else { return }
            return try adopt(account, token)
        }
        guard generation == token else { return }
        try stage(account: account, key: key, version: version, cert: cert, signer: signer, deviceID: deviceID, pending: pending, verified: verified,
                  previous: previous, markerOf: markerOf)
        let settled = try await settle(token)
        guard generation == token else { return }
        if case .refused(let error) = settled { throw Refusal(error: error) }
        try adopt(account, token)
    }

    /// Makes a device's keys and database beside what is there, which stays as it is, and saves it as the staged one:
    /// from here on its registration may be sent.
    private func stage(account: String, key: AccountKey, version: UInt32, cert certGiven: Data?, signer: MlsSigner?, deviceID given: Data?,
                       pending: Registration, verified: [String: Data] = [:], previous: Data? = nil, markerOf: Data? = nil) throws {
        guard let serverKey = environment.serverKey else { throw KeysAPI.bad }
        let signer = try signer ?? MlsSigner.generate()
        let before = record?.current ?? record?.past.last
        // Later than the device it takes the place of, whatever the clock says: the service tells by that a new device from
        // a request that was late.
        let last = try before.map { try deviceCertRead(cert: $0.cert).createdAt } ?? 0
        let createdAt = max(UInt64(environment.now().timeIntervalSince1970), last + 1)
        // A grant certifies the offer's own device; otherwise the account key certifies a fresh one here.
        let id = given ?? Self.random(16)
        let cert = try certGiven ?? key.issueCert(accountId: account, accountKeyVersion: version, deviceId: id, signatureKey: try signer.publicKey(),
                                                  kind: .full, createdAt: createdAt)
        let info = try deviceCertCheck(cert: cert, accountId: account, pinnedKey: key.publicKey())
        // Whom the person here compared codes with does not depend on the device. What this one knows is newer than
        // what a backup brings.
        let stored = DeviceKeys(accountID: account, accountSeed: key.seed(), accountKeyVersion: info.accountKeyVersion, deviceID: info.deviceId,
                                cert: cert, storageKey: Self.random(32), pending: pending,
                                verified: verified.merging(before?.verified ?? [:]) { $1 }, place: "devices/" + KeysAPI.hex(info.deviceId),
                                previous: previous, markerOf: markerOf)
        let folder = folder(account, stored)
        try Self.prepare(self.folder(account))
        do {
            try Self.prepare(folder)
            let device = try MlsDevice.create(path: folder.appendingPathComponent("device.db").path, storageKey: stored.storageKey,
                                              signer: signer, cert: cert, serverKey: serverKey)
            if let before { try passTrust(from: before, to: stored) }
            try save(account) { $0.staged = stored }
            made = (stored.deviceID, device)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Finds out what became of the staged device. The one the service has takes this device's place; one it surely
    /// never takes goes. Throws while neither is known: a lost answer says nothing.
    private func settle(_ token: Int) async throws -> Settled {
        guard let staged = record?.staged else { return .nothing }
        do {
            switch staged.pending {
            case .account: try await api.createAccount(cert: staged.cert)
            case .device: try await api.addDevice(cert: staged.cert)
            case .returning:
                guard let previous = staged.previous else { throw ApiError(message: Strings.Keys.checkFailed, status: 400) }
                do { try await api.returnDevice(cert: staged.cert, previous: previous) }
                // A service that no longer knows the request takes no return.
                catch let error as ApiError where error.status == 404 { throw ApiError(message: error.message, status: 409) }
            // Only the letter's code registers it, and that can still be on its way: not once the service has
            // cancelled it. The answer is the account's key after that. One that was being prepared is asked about
            // here only when this device is not the account's any more: another replacement came first.
            case .replacement, .switching:
                guard let key = try await api.replaceCancel() else { throw KeysAPI.bad }
                if key.publicKey != (try Self.accountKey(staged)) { throw ApiError(message: Strings.Keys.checkFailed, status: 409) }
            case nil: break
            }
        } catch let error as ApiError where Self.refuses(error) {
            // The same request, answered once already and lost, is refused the second time.
            if try await !taken(staged) {
                guard generation == token else { throw CancellationError() }
                try drop(staged)
                if staged.pending == .switching { try save(staged.accountID) { $0.replacement = nil } }
                return .refused(error)
            }
        }
        guard generation == token else { throw CancellationError() }
        try promote(staged)
        return .taken
    }

    /// The app was installed again while a new key was being prepared («Устройство украдено»). If the switch was carried
    /// out, the new key is this device's all the same, and it comes back with it. If not, nothing sent does anything after
    /// this: the stolen device stays disconnected, and the key is prepared anew.
    private func settleLostSwitch(_ account: String, _ token: Int) async throws {
        guard let staged = record?.staged, let key = try await api.replaceCancel() else { throw KeysAPI.bad }
        guard generation == token else { throw CancellationError() }
        if key.publicKey == (try Self.accountKey(staged)) { return try promote(staged) }
        try drop(staged)
        try save(account) { record in
            record.replacement?.sent = false
            record.replacement?.archived = false
            record.replacement?.backup = nil
            record.replacement?.withoutCode = false
        }
    }

    /// Whether an answer of the service is its refusal of the request itself. No connection, a failure inside the
    /// service, a limit or the session's end say nothing of it, nor does a service that does not know the request.
    private static func refuses(_ error: ApiError) -> Bool { [400, 403, 409, 422].contains(error.status) }

    private static func accountKey(_ keys: DeviceKeys) throws -> Data { try deviceCertRead(cert: keys.cert).accountKey }

    /// Whether the service has this device, under its account key.
    private func taken(_ staged: DeviceKeys) async throws -> Bool {
        async let key = api.accountKey(staged.accountID)
        async let listed = api.devices(staged.accountID)
        let (current, devices) = try await (key, listed)
        return try current?.publicKey == Self.accountKey(staged) && devices.active.contains { $0.id == staged.deviceID }
    }

    /// This device is now the staged one; what it was before is set aside whole. While the service was asked about it,
    /// it may have been put in its place already, or gone.
    private func promote(_ staged: DeviceKeys) throws {
        if record?.current?.deviceID == staged.deviceID { return }
        guard record?.staged?.deviceID == staged.deviceID else { throw KeysAPI.bad }
        // What this device learned of people while the new one waited. Without it the app asks about them again.
        if staged.pending == .switching, let before = record?.current { try? passTrust(from: before, to: staged) }
        try save(staged.accountID) { record in
            if let before = record.current { record.past.append(before) }
            record.current = staged
            record.current?.pending = nil
            record.current?.previous = nil
            record.returnAsked = nil
            if staged.pending == .switching {
                if let before = record.past.last { record.current?.verified = before.verified }
                record.replacement?.switched = true
                record.replacement?.sent = false
                record.replacement?.backup = nil
            }
            record.staged = nil
            record.archiveKey = record.archiveKey ?? staged.storageKey
        }
    }

    private func drop(_ staged: DeviceKeys) throws {
        guard record?.staged?.deviceID == staged.deviceID else { throw KeysAPI.bad }
        try save(staged.accountID) { $0.staged = nil }
        made = nil
        removeFiles(of: staged)
    }

    /// The device's own files; the archive of messages, which earlier builds kept beside them, stays.
    private func removeFiles(of device: DeviceKeys) {
        let folder = folder(device.accountID, device)
        if device.place != nil {
            try? FileManager.default.removeItem(at: folder)
        } else {
            for name in ["device.db", "device.db-wal", "device.db-shm", "chats.json", "changes"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        }
    }

    /// What a device knows of people goes to the one that takes its place, before that has known anything itself.
    private func passTrust(from before: DeviceKeys, to device: DeviceKeys) throws {
        let trust = FileSealedChatsStorage(url: folder(before.accountID, before).appendingPathComponent("chats.json")).load().trust
        let kept = FileSealedChatsStorage(url: folder(device.accountID, device).appendingPathComponent("chats.json"))
        kept.save(trust)
        guard kept.load() == trust else { throw KeysAPI.bad }
    }

    /// Uses the device that has just taken its place.
    private func adopt(_ account: String, _ token: Int) throws {
        guard let stored = record?.current, let opened = try openDevice(account, stored) else { throw KeysAPI.bad }
        engine?.chats.changes?.close()
        engine = nil
        keys = stored; device = opened; made = nil
        denied = false; canReturn = false
        deviceRevision += 1
        // Another key or another device of it: which of the others can approve now is asked again.
        recentDevices = nil
        phase = .confirmed
        confirmedDevices.insert(KeysAPI.hex(stored.deviceID))
        refreshAfterConfirming(token)
    }

    /// After confirming: the key packages others need to add this device, and whether a backup exists.
    private func refreshAfterConfirming(_ token: Int) {
        makeMarker()
        registerOwnerKey()
        Task { [weak self] in
            guard let self else { return }
            await self.endEarlier(token)
            await self.askWays(token, devices: self.recentDevices == nil)
            await self.topUpPackages(token)
        }
    }
    /// What the account has to come back with, as the service has it now. Passkeys are asked about also where this system
    /// has none: one made on another phone is a way back all the same.
    private func askWays(_ token: Int, devices: Bool) async {
        // An answer from before a code or a passkey was made or deleted here is not taken over what is known since.
        let edits = waysEdits
        let status = try? await api.backupStatus()
        guard generation == token, waysEdits == edits else { return }
        if let status { backup = status }
        let list: KeysAPI.Passkeys?
        do { list = try await api.passkeys() }
        // A service that knows nothing of passkeys has none.
        catch let error as ApiError where error.status == 404 { list = KeysAPI.Passkeys(available: false, rpID: "", passkeys: []) }
        catch { list = nil }
        guard generation == token, waysEdits == edits else { return }
        if let list { passkeys = list }
        if devices, let account {
            let listed = try? await api.devices(account)
            guard generation == token else { return }
            if let listed { note(listed.revoked); noteActive(listed.active) } else { return }
        }
        if status != nil, list != nil { waysAsked = environment.now() }
    }
    /// Packages this device made before its app was updated do not say what the app can do now, and a group chat refuses
    /// them: they are replaced, not waited out. The
    /// last-resort one goes first, and the service says of it whether this build is of today; an app older than the
    /// service's rules would only put the same ones again.
    private func topUpPackages(_ token: Int) async {
        guard let device, let have = try? await api.packageCount(), generation == token else { return }
        func make(_ count: Int, lastResort: Bool) async -> [Data]? {
            let made = try? await Task.detached { try (0..<count).map { _ in try device.keyPackage(lastResort: lastResort) } }.value
            return generation == token ? made : nil
        }
        var replace = false
        if !have.lastResort || have.lastResortOutdated || have.outdated > 0 {
            guard let last = await make(1, lastResort: true) else { return }
            let outdated = try? await api.addPackages(last, lastResort: true)
            replace = outdated == 0 && have.outdated > 0
        }
        let good = replace ? have.count - have.outdated : have.count
        let missing = replace ? max(Self.packagesKept - good, 1) : good < Self.packagesLow ? Self.packagesKept - good : 0
        guard missing > 0, let fresh = await make(missing, lastResort: false) else { return }
        _ = try? await api.addPackages(fresh, lastResort: false, replace: replace)
    }

    // MARK: Signing in with approval

    /// The keys a sign-in brought: the approving device's grant,
    /// or the account key the recovery code opened, with the device it certified. Kept until the store of that account
    /// checks this device, which installs them at once.
    struct SignedIn {
        let account: String
        let key: AccountKey
        let cert: Data
        let signer: MlsSigner
        let deviceID: Data
        var verified: [String: Data] = [:]
    }
    static var signedIn: SignedIn?

    // MARK: The new device

    /// Shows this device's QR; the old device scans it. The grant is awaited until it comes or the link expires.
    func startLink() {
        guard case .unconfirmed = phase, let account, link == .idle || isLinkFailed else { return }
        link = .starting
        let token = generation
        linkTask = Task { [weak self] in
            guard let self else { return }
            do {
                let signer = try MlsSigner.generate(), deviceID = Self.random(16)
                let offer = try LinkOffer(deviceId: deviceID, signatureKey: try signer.publicKey(), kind: .full)
                try await self.api.createLink(id: offer.linkId(), request: offer.request())
                guard self.generation == token else { return }
                let expires = self.environment.now().addingTimeInterval(Self.linkLifetime)
                self.offer = (offer, signer, deviceID, expires)
                self.link = .showing(qr: offer.qrText(), expires: expires)
                let sealed = try await self.poll(until: expires, token) { try await self.api.takeGrant(id: offer.linkId()) }
                self.link = .finishing
                let linked = try offer.accept(sealed: sealed, accountId: account)
                guard let key = linked.account else { throw KeysAPI.bad }
                try await self.install(account: account, key: key, version: 0, cert: linked.cert, signer: signer, deviceID: deviceID,
                                       pending: .device, token)
                if self.generation == token { self.offer = nil; self.link = .idle }
            } catch {
                guard self.generation == token, !(error is CancellationError) else { return }
                self.offer = nil
                self.link = .failed(Self.message(error))
            }
        }
    }
    /// The 8 digits the old device shows: the code carries this device's QR to it, sealed by a key only the two derive.
    func enterCode(_ typed: String) async -> Bool {
        let code = typed.filter(\.isNumber)
        guard code.count == 8 else { notice = Strings.Keys.enterEightDigits; return false }
        guard let offer = offer?.offer, !busy else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            let id = try await api.openCode()
            let exchange = try LinkCodeExchange(code: code, sessionId: id, side: .newDevice)
            try await api.postMessage(id: id, side: .new, message: exchange.message())
            let expires = environment.now().addingTimeInterval(Self.linkLifetime)
            let theirs = try await poll(until: expires, token) { try await self.api.message(id: id, side: .new) }
            let key = try exchange.finish(peer: theirs)
            try await api.postQR(id: id, sealed: key.sealQr(offer: offer))
            guard generation == token else { return false }
            link = .codeAccepted
            return true
        } catch {
            guard generation == token else { return false }
            notice = Self.message(error)
            return false
        }
    }
    func cancelLink() { linkTask?.cancel(); linkTask = nil; offer = nil; link = .idle; notice = nil }
    private var isLinkFailed: Bool { if case .failed = link { return true }; return false }

    /// The recovery code: the backup the service keeps opens with it (Argon2id, off the main thread).
    func restore(code typed: String) async -> Bool {
        guard case .unconfirmed = phase, let account, !busy else { return false }
        guard let code = try? recoveryCodeNormalize(code: typed) else { notice = Strings.Keys.wrongRecoveryCode; return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            async let stored = api.backup()
            async let current = api.accountKey(account)
            let (backup, key) = try await (stored, current)
            let restored = try await Task.detached { try backupRestore(code: code, backup: backup.backup, accountId: account) }.value
            guard let key, restored.account.publicKey() == key.publicKey, restored.accountKeyVersion == key.version else {
                throw ApiError(message: Strings.Keys.backupOutdated, status: 409)
            }
            var verified: [String: Data] = [:]
            for person in restored.verified { verified[person.accountId] = person.accountKey }
            try await install(account: account, key: restored.account, version: restored.accountKeyVersion, cert: nil, signer: nil,
                              deviceID: nil, pending: .device, verified: verified, token)
            return generation == token
        } catch {
            guard generation == token else { return false }
            notice = Self.recoveryMessage(error)
            return false
        }
    }

    /// Whether a passkey of the account can confirm this device: the system answers with it, and the service has one.
    var passkeyConfirms: Bool {
        guard case .unconfirmed = phase, passkeySystem != nil, signInClient != nil, let passkeys else { return false }
        return passkeys.available && !passkeys.passkeys.isEmpty
    }
    /// The same as the recovery code by the account's passkey: its
    /// copy of the account key certifies this device, in the session it has.
    func restorePasskey() async -> Bool {
        guard case .unconfirmed = phase, let account, let client = signInClient, let system = passkeySystem, !busy else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            async let current = api.accountKey(account)
            let answer = try await PasskeySignIn.open(client: client, system: system, offer: try SignInFlow.Offer.make(now: environment.now()))
            // The person may have picked the passkey of another account of theirs.
            guard answer.opened.account == account else { throw PasskeyFailure.refused }
            let restored = answer.restored
            guard let key = try await current, try restored.account.publicKey() == key.publicKey, restored.accountKeyVersion == key.version else {
                throw PasskeyFailure.refused
            }
            guard generation == token else { return false }
            var verified: [String: Data] = [:]
            for person in restored.verified { verified[person.accountId] = person.accountKey }
            try await install(account: account, key: restored.account, version: restored.accountKeyVersion, cert: nil, signer: nil,
                              deviceID: nil, pending: .device, verified: verified, token)
            return generation == token
        } catch PasskeyFailure.cancelled {
            return false
        } catch {
            guard generation == token else { return false }
            notice = Passkey.message(error)
            return false
        }
    }

    /// A new account key when no device and no code is left: the password now, the letter's code in `replaceConfirm`.
    /// Every other device and the old backup stop counting; shared folders keep the people, who see «Ключ изменился».
    func replaceStart(password: String) async -> Bool {
        guard case .unconfirmed = phase, !busy, !password.isEmpty else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            // One prepared here for a replacement that another device was ahead of. Asking about it cancels the codes
            // of this session, so it is done before there is one.
            if record?.staged?.pending == .switching, case .taken = try await settle(token) {
                guard generation == token, let account else { return false }
                try adopt(account, token)
                return false
            }
            let state = try await api.replaceStart(password: password)
            guard generation == token else { return false }
            replacing = state
            return true
        } catch {
            guard generation == token else { return false }
            notice = Self.message(error)
            return false
        }
    }
    /// The new key is saved before it is sent, and the same one goes with every try: whatever became of the answers, the
    /// account never has a key that nobody holds.
    func replaceConfirm(code typed: String) async -> Bool {
        let code = typed.filter(\.isNumber)
        guard code.count == 6 else { notice = Strings.Account.enterCode; return false }
        guard case .unconfirmed = phase, let account, let state = replacing, !busy else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            let version = (try await api.accountKey(account)?.version ?? 0) + 1
            guard generation == token else { return false }
            if let staged = record?.staged {
                if staged.pending != .replacement {
                    _ = try await settle(token)
                } else if staged.accountKeyVersion != version, try await !taken(staged), generation == token {
                    // Versions only grow: one made for an earlier version is the key already, or never will be.
                    try drop(staged)
                }
                guard generation == token else { return false }
            }
            if record?.staged == nil {
                try stage(account: account, key: try AccountKey.generate(), version: version, cert: nil, signer: nil, deviceID: nil, pending: .replacement)
            }
            guard let staged = record?.staged else { return false }
            do {
                if case .waiting(let wait) = try await api.replaceConfirm(state: state, code: code, cert: staged.cert) {
                    guard generation == token else { return false }
                    // The key stays staged: it is the account's in 7 days, if nobody stops it.
                    try save(account) { $0.keyWait = wait }
                    replacing = nil
                    return true
                }
            } catch {
                guard (try? await taken(staged)) == true else { throw error }
            }
            guard generation == token else { return false }
            try promote(staged)
            replacing = nil
            try adopt(account, token)
            return true
        } catch {
            guard generation == token else { return false }
            notice = Self.message(error)
            return false
        }
    }
    func cancelReplace() { replacing = nil; notice = nil }

    /// Takes back the new key this device waits for: the service forgets the wait, and the key made for it goes.
    func cancelKeyWait() async -> Bool {
        if preview { record?.keyWait = nil; return true }
        guard record?.keyWait != nil, let account, !busy else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            try save(account) { $0.keyWait = nil }
            // Cancelling the replacement cancels its wait; what the account has after that decides about the key here.
            _ = try await settle(token)
            guard generation == token else { return false }
            await check(account, token)
            return true
        } catch {
            guard generation == token else { return false }
            notice = Self.message(error)
            return false
        }
    }

    /// A new key that waits on the service: still waiting, the account's now, or stopped. Only once the wait is gone
    /// from the list is the key asked about, so a wait ending meanwhile is never taken for a stopped one.
    private func settleWait(_ token: Int) async throws {
        guard let wait = record?.keyWait else { return }
        guard let staged = record?.staged, staged.pending == .replacement else {
            // Nothing staged is left to wait for.
            if let accountID = record?.accountID { try save(accountID) { $0.keyWait = nil } }
            _ = wait
            return
        }
        let waits = try await api.pending()
        guard generation == token else { throw CancellationError() }
        if waits.contains(where: { $0.id == wait.id }) { return }
        let made = try await taken(staged)
        guard generation == token else { throw CancellationError() }
        try save(staged.accountID) { $0.keyWait = nil }
        if made { try promote(staged) } else { try drop(staged) }
    }
    var awaitingReplaceCode: Bool { replacing != nil }

    // MARK: «Устройство украдено»

    /// What the chat's server does: it names `key_replace` when it can.
    func serves(_ features: Set<String>) { if replaces != features.contains("key_replace") { replaces = features.contains("key_replace") } }

    /// Step 1: the device loses its access at once, with no password and no code. Its revocation is signed and saved
    /// before it is sent, and the same one goes with every try. False: whether it was taken is not known.
    func disconnectStolen(device hexID: String, name: String = "") async -> Bool {
        if preview {
            replacement = KeyReplacement(stolen: KeysAPI.hex(hexID) ?? Data(), revocation: Data(), name: name, disconnected: true)
            return true
        }
        guard phase == .confirmed, let keys, let account, let id = KeysAPI.hex(hexID), id != keys.deviceID, !busy, !preview else { return false }
        // Past the switch there is another key: a device stolen now is another replacement's, once this one is done.
        guard record?.replacement?.switched != true else { return false }
        // Asked once, when it begins: a retry goes on with what the owner confirmed.
        if record?.replacement?.stolen != id { guard await owner(Strings.Owner.stolen) else { return false } }
        guard !busy else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        let before = record?.replacement, begins = before?.stolen != id
        do {
            if begins {
                let revocation = try AccountKey.fromSeed(seed: keys.accountSeed).revoke(
                    accountId: account, accountKeyVersion: keys.accountKeyVersion, deviceId: id, revokedAt: UInt64(environment.now().timeIntervalSince1970))
                try save(account) { record in
                    // Of another device stolen meanwhile: what was prepared stays good, whose sessions they are does not.
                    var replacement = record.replacement ?? KeyReplacement(stolen: id, revocation: revocation)
                    replacement.stolen = id; replacement.revocation = revocation; replacement.name = name
                    replacement.disconnected = false; replacement.sessionsChecked = false
                    record.replacement = replacement
                }
            }
            return try await sendRevocation(token)
        } catch {
            guard generation == token else { return false }
            // The owner was not proven: the device was surely not disconnected, and nothing has begun.
            if begins, (error as? ApiError)?.reason == OwnerProof.needed { change(account) { $0.replacement = before } }
            notice = Self.message(error)
            return false
        }
    }
    /// «Повторить» when there was no answer.
    func retryDisconnect() async -> Bool {
        guard phase == .confirmed, let replacement else { return false }
        return await disconnectStolen(device: KeysAPI.hex(replacement.stolen), name: replacement.name)
    }
    private func sendRevocation(_ token: Int) async throws -> Bool {
        guard let account, let replacement = record?.replacement else { return false }
        try await api.revoke(replacement.revocation)
        guard generation == token, record?.replacement?.stolen == replacement.stolen else { return false }
        try? device?.noteRevoked(revocation: replacement.revocation)
        try save(account) { $0.replacement?.disconnected = true }
        confirmedDevices.remove(KeysAPI.hex(replacement.stolen)); recentDevices?.remove(KeysAPI.hex(replacement.stolen))
        onRevoked?()
        return true
    }

    /// Step 2: the person went through the sessions, and the rest are theirs.
    func sessionsChecked() {
        if preview { replacement?.sessionsChecked = true; return }
        guard let account, record?.replacement?.disconnected == true else { return }
        change(account) { $0.replacement?.sessionsChecked = true }
    }
    private func change(_ account: String, _ change: (inout AccountKeys) -> Void) {
        do { try save(account, change) } catch { notice = Self.message(error) }
    }

    /// Steps 3 and 4: the new key and its device are made beside what there is, and all that this account can read
    /// passes to them through the archive. It goes on without the screen, and a repeat goes on from where it stopped.
    func saveHistory() {
        if preview { replacement?.archived = true; return }
        guard phase == .confirmed, replaces, record?.replacement?.sessionsChecked == true, record?.replacement?.switched == false,
              savingTask == nil, let account, let chats = engine?.chats else { return }
        saving = SealedChats.Progress(done: 0, total: 0); savingFailed = nil
        let token = generation
        savingTask = Task { [weak self] in
            guard let self else { return }
            do {
                let heir = try await self.prepared(account, token)
                try await chats.pass(to: heir) { [weak self] progress in
                    Task { @MainActor in if let self, self.generation == token, self.saving != nil { self.saving = progress } }
                }
                guard self.generation == token else { return }
                try self.save(account) { $0.replacement?.archived = true }
            } catch {
                guard self.generation == token else { return }
                self.savingFailed = Self.message(error)
            }
            self.saving = nil; self.savingTask = nil
        }
    }

    /// The device of the account's next key, made if there is none yet.
    private func prepared(_ account: String, _ token: Int) async throws -> KeyHeir {
        if let staged = record?.staged, staged.pending != .switching { _ = try await settle(token) }
        guard generation == token, let keys else { throw CancellationError() }
        // One of another version is of no use any more: the account got that key in another way, and this is after it.
        if let staged = record?.staged, staged.accountKeyVersion != keys.accountKeyVersion + 1 { try drop(staged) }
        if record?.staged == nil {
            try save(account) { $0.replacement?.archived = false; $0.replacement?.backup = nil }
            try stage(account: account, key: try AccountKey.generate(), version: keys.accountKeyVersion + 1, cert: nil, signer: nil, deviceID: nil, pending: .switching)
        }
        return try heir()
    }

    private func heir() throws -> KeyHeir {
        guard let staged = record?.staged, staged.pending == .switching, let device = try openDevice(staged.accountID, staged) else { throw KeysAPI.bad }
        if made == nil { made = (staged.deviceID, device) }
        return KeyHeir(device: device, account: try AccountKey.fromSeed(seed: staged.accountSeed), accountID: staged.accountID, version: staged.accountKeyVersion)
    }

    /// Step 5: the new key under the new code, once the person has shown that they kept the code. What was sealed is
    /// opened again with it. Nothing is sent: the code of now works until the switch.
    func sealForSwitch(code: String) async -> Bool {
        if preview { replacement?.backup = Data(); return true }
        guard let staged = record?.staged, staged.pending == .switching, let current = keys, record?.replacement?.archived == true, !busy else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            let verified = current.verified.map { VerifiedPerson(accountId: $0.key, accountKey: $0.value) }.sorted { $0.accountId < $1.accountId }
            let key = try AccountKey.fromSeed(seed: staged.accountSeed)
            let (account, version) = (staged.accountID, staged.accountKeyVersion)
            let sealed = try await Task.detached {
                let sealed = try backupSeal(code: code, accountId: account, accountKeyVersion: version, account: key, verified: verified)
                let opened = try backupRestore(code: code, backup: sealed, accountId: account)
                guard opened.account.publicKey() == key.publicKey(), opened.accountKeyVersion == version else { throw KeysAPI.bad }
                return sealed
            }.value
            guard generation == token, record?.staged?.deviceID == staged.deviceID else { return false }
            try save(account) { $0.replacement?.backup = sealed; $0.replacement?.withoutCode = false; $0.replacement?.codeMade = nil }
            return true
        } catch {
            guard generation == token else { return false }
            notice = Self.message(error)
            return false
        }
    }
    /// «Без кода»: only of an account that has none.
    var mayGoWithoutCode: Bool { backup?.exists == false }
    func goWithoutCode() {
        guard let account, mayGoWithoutCode else { return }
        change(account) { $0.replacement?.withoutCode = true; $0.replacement?.backup = nil; $0.replacement?.codeMade = nil }
    }
    /// The account has a code, made after «Без кода» was chosen — here or on another device: the service takes no switch
    /// without one any more (`keys_backup_required`), so the replacement goes back to the step of the code. Not while a
    /// switch that was sent may have been carried out.
    private func askForCode() {
        guard backup?.exists == true, let account, let replacement = record?.replacement, replacement.withoutCode, !replacement.sent, !replacement.switched else { return }
        change(account) { $0.replacement?.withoutCode = false; $0.replacement?.codeMade = true }
    }
    /// Whether the code the account has now may go on with the new key: only one made after the stolen device was
    /// disconnected. An earlier one may be known to whoever has the device, and is replaced.
    var currentCodeServes: Bool { replacement?.codeMade == true && backup?.exists == true }
    /// «Ввести текущий код»: checked with the service's copy, then the new key goes under it.
    func keepCodeForSwitch(_ typed: String) async -> Bool {
        guard currentCodeServes, await checkRecoveryCode(typed), let code = try? recoveryCodeNormalize(code: typed) else { return false }
        return await sealForSwitch(code: code)
    }

    /// The password of now; the letter with the code comes. What was sent before is cancelled first: a code that is
    /// still on its way does nothing after this, and if it has been used, this is how that is found out.
    func startSwitch(password: String) async -> Bool {
        if preview { replacing = "demo"; return true }
        guard phase == .confirmed, record?.replacement?.step == .password, !busy, !password.isEmpty else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            if try await settleSwitch(token) { return false }
            // What was sent before may have been refused for want of a code.
            guard record?.replacement?.step == .password else { return false }
            let state = try await api.replaceStart(password: password)
            guard generation == token else { return false }
            replacing = state
            return true
        } catch {
            guard generation == token else { return false }
            notice = Self.message(error)
            return false
        }
    }

    /// Step 6: the archive takes what is new, and the account's key, code and password change together. Until it is
    /// known that they did, or never will, this device changes no group: what it would make is in no archive.
    func confirmSwitch(code typed: String, password: String) async -> Bool {
        let code = typed.filter(\.isNumber)
        guard code.count == 6 else { notice = Strings.Account.enterCode; return false }
        // Refused here, before the switch counts as sent.
        guard !RecoveryCodeGuard.isCode(password) else { notice = Strings.RecoveryCode.notAPassword; return false }
        if preview { replacing = nil; replacement?.switched = true; moving = .init(done: 34, total: 120); return true }
        guard phase == .confirmed, let account, let state = replacing, let replacement = record?.replacement, replacement.step == .password,
              let chats = engine?.chats, !busy else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        // Whether the switch may have been carried out.
        var sent = replacement.sent
        await chats.hold(true)
        do {
            let heir = try heir()
            try await chats.pass(to: heir)
            guard generation == token, let staged = record?.staged, record?.replacement == replacement else { throw CancellationError() }
            try save(account) { $0.replacement?.sent = true }
            sent = true
            do {
                let answer = try await api.replaceSwitch(state: state, code: code, cert: staged.cert, password: password, backup: replacement.backup)
                guard generation == token else { return false }
                replacing = nil
                try take(staged, account, token)
                // Another request of this replacement was first, with what was typed then.
                if !answer.passwordSet { notice = Strings.Keys.switchedWithEarlierPassword }
                return true
            } catch let error as ApiError where Self.refuses(error) && !replacement.sent {
                // Nothing else of this replacement is on its way, so this is all there is to know. The code may still
                // be good: a mistyped one, a password that is not allowed.
                if try await taken(staged) {
                    guard generation == token else { return false }
                    replacing = nil
                    try take(staged, account, token)
                    return true
                }
                guard generation == token else { return false }
                try save(account) { $0.replacement?.sent = false }
                sent = false
                throw error
            } catch {
                guard generation == token else { return false }
                // It may still be on its way. The service is asked to let nothing of it through any more.
                if (try? await settleSwitch(token)) == true { return true }
                throw error
            }
        } catch {
            // Also when the store was started anew meanwhile: the engine may be the same one.
            if !sent { await chats.hold(false) }
            guard generation == token else { return false }
            if record?.replacement?.sent == false { await chats.hold(false) }
            // A code was made on another device meanwhile: the sheet asks for one and says why. The letter is still good.
            if (error as? ApiError)?.reason == Self.codeRequired {
                waysEdits += 1
                backup = KeysAPI.BackupStatus(exists: true, version: keys?.accountKeyVersion, requiredByFiles: backup?.requiredByFiles ?? false)
                if record?.replacement?.step == .code { return false }
            }
            notice = Self.message(error)
            return false
        }
    }

    /// Ends what was sent of the switch, and finds out whether it was carried out: then this is the new device. The
    /// codes sent before do nothing after this. Throws when that is not known; what is prepared stays in any case.
    private func settleSwitch(_ token: Int) async throws -> Bool {
        guard let staged = record?.staged, staged.pending == .switching, let account else { return false }
        guard let key = try await api.replaceCancel() else { throw KeysAPI.bad }
        guard generation == token else { throw CancellationError() }
        replacing = nil
        if key.publicKey == (try Self.accountKey(staged)) {
            try take(staged, account, token)
            return true
        }
        try save(account) { $0.replacement?.sent = false }
        askForCode()
        await engine?.chats.hold(false)
        return false
    }
    /// The service's refusal of a switch without a recovery code, of an account that has one.
    private static let codeRequired = "keys_backup_required"

    private func take(_ staged: DeviceKeys, _ account: String, _ token: Int) throws {
        try promote(staged)
        backup = KeysAPI.BackupStatus(exists: backup?.exists ?? false, version: staged.accountKeyVersion)
        recoveryRecordPending = false
        try adopt(account, token)
    }

    /// «Не сейчас» for good, before the switch: the new key goes, with what was prepared. The stolen device stays
    /// disconnected. Not while a switch that was sent may have been carried out.
    func abandonReplacement() async -> Bool {
        if preview { replacement = nil; return true }
        guard let account, let replacement = record?.replacement, !replacement.switched, savingTask == nil, !busy else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            if let staged = record?.staged, staged.pending == .switching {
                if try await settleSwitch(token) { return false }
                guard generation == token else { return false }
                try drop(staged)
            }
            try save(account) { $0.replacement = nil }
            return true
        } catch {
            guard generation == token else { return false }
            notice = Self.message(error)
            return false
        }
    }

    /// Steps 7 to 9, on every device of the account, each time the chat's connection is open and its groups are up to
    /// now: the chats go on under the new key, and what this device was before is let go of once the archive has all
    /// it had.
    func finishReplacement() {
        guard phase == .confirmed, replaces, finishing == nil, let account, let keys, let chats = engine?.chats, keys.accountKeyVersion > 1 else { return }
        let token = generation
        finishing = Task { [weak self] in
            await chats.moveChats { progress in
                Task { @MainActor [weak self] in if let self, self.generation == token { self.moving = progress } }
            }
            guard let self, self.generation == token else { return }
            for earlier in self.record?.past ?? [] where earlier.accountKeyVersion < keys.accountKeyVersion {
                // Whatever fails leaves it here for the next time.
                if await self.inherited(from: earlier, chats), self.generation == token {
                    try? self.letGo(of: earlier)
                }
                guard self.generation == token else { return }
            }
            let left = self.record?.past.contains { $0.accountKeyVersion < keys.accountKeyVersion } ?? false
            if await chats.hasMoved, !left, self.generation == token, self.record?.replacement?.switched == true {
                try? self.save(account) { $0.replacement = nil }
            }
            if self.generation == token { self.finishing = nil }
        }
    }

    private func inherited(from earlier: DeviceKeys, _ chats: SealedChats) async -> Bool {
        let file = folder(earlier.accountID, earlier).appendingPathComponent("device.db").path
        // Its database is gone: there is nothing to bring.
        guard FileManager.default.fileExists(atPath: file) else { return true }
        let old: MlsDevice
        do { old = try MlsDevice.open(path: file, storageKey: earlier.storageKey) }
        // Nor can anything be brought from a damaged one: waiting for it would leave the replacement without an end.
        catch GroupError.WrongStorageKey { return true }
        catch GroupError.Damaged { return true }
        catch { return false }
        guard let key = try? AccountKey.fromSeed(seed: earlier.accountSeed) else { return false }
        return (try? await chats.inherit(from: old, id: earlier.deviceID, account: key, version: earlier.accountKeyVersion)) == true
    }

    /// The keys go first: without them the files are of no use.
    private func letGo(of earlier: DeviceKeys) throws {
        try save(earlier.accountID) { $0.past.removeAll { $0.deviceID == earlier.deviceID } }
        removeFiles(of: earlier)
    }

    // MARK: The old device

    /// The chat's `key_link` frame: «Новый вход» until it is handled, dismissed or expires.
    func heard(link id: Data) {
        guard phase == .confirmed, id != offer?.offer.linkId() else { return }
        // An approval by code already shows this device's request.
        if case .code = approve { return }
        if case .signInCode = approve { return }
        waitingLink = id
        waitingSignIn = false
        waitingDevice = nil
        let token = generation
        Task { [weak self] in
            guard let self, let (_, device) = try? await self.api.linkRequest(id: id), self.generation == token, self.waitingLink == id else { return }
            self.waitingSignIn = device.method != nil
            self.waitingDevice = device
        }
    }
    func dismissWaiting() { waitingLink = nil; waitingSignIn = false; waitingDevice = nil }

    /// A scanned QR: the request it names comes from the relay, checked against the QR when approved.
    func scan(_ qrText: String) {
        guard phase == .confirmed else { return }
        approveTask?.cancel()
        approve = .checking
        let token = generation
        approveTask = Task { [weak self] in
            guard let self else { return }
            do { try await self.ask(qrText, token) } catch { self.failApprove(error, token) }
        }
    }
    private func ask(_ qrText: String, _ token: Int) async throws {
        guard let id = try? linkQrId(qrText: qrText) else {
            throw ApiError(message: RecoveryQR.isRecovery(qrText) ? Strings.RecoveryCode.showNobody : Strings.Keys.notALinkQr, status: 400)
        }
        let (request, device) = try await api.linkRequest(id: id)
        guard generation == token else { return }
        if waitingLink == id { waitingLink = nil }
        approve = .asking(Approval(id: id, qrText: qrText, request: request, device: device, kind: try linkRequestKind(request: request)))
    }
    /// «Подтвердить»: the account key and this device's certificate for it, sealed to the key the QR named.
    func confirmApproval() {
        guard case .asking(let approval) = approve, let keys, let account else { return }
        let token = generation
        approveTask = Task { [weak self] in
            guard let self else { return }
            // Face ID or the passcode first: whoever holds the unlocked phone does not let a stranger in.
            guard await self.owner(Strings.Keys.approveReason), self.generation == token, case .asking = self.approve else { return }
            self.approve = .sending
            do {
                let key = try AccountKey.fromSeed(seed: keys.accountSeed)
                let grant = try linkApprove(qrText: approval.qrText, request: approval.request, account: key, accountId: account,
                                            accountKeyVersion: keys.accountKeyVersion, now: UInt64(self.environment.now().timeIntervalSince1970))
                try await self.api.grant(id: approval.id, sealed: grant)
                guard self.generation == token else { return }
                self.approve = .approved
                self.refreshDevices(token)
            } catch { self.failApprove(error, token) }
        }
    }
    /// «Одобрить» on a sign-in that types a code: Face ID or the passcode, then 6 digits for the device
    /// signing in. SPAKE2 on them brings its QR here sealed, and from there it is a scan: the request checked against it,
    /// the keys sealed to it. A wrong code spends its round and a new one is shown; after five the sign-in is declined.
    func approveSignIn(link id: Data) {
        guard phase == .confirmed else { return }
        if waitingLink == id { dismissWaiting() }
        let expires = environment.now().addingTimeInterval(Self.linkLifetime)
        // The demo shows what the screen looks like and never calls the service.
        if preview {
            signInLink = id
            approve = .signInCode("381204", device: KeysAPI.LinkDevice(platform: "windows", name: "DESKTOP-PC", code: true), wrong: false,
                                  expires: expires)
            return
        }
        guard let keys, let account else { return }
        signInLink = id
        approveTask?.cancel()
        approve = .starting
        let token = generation
        approveTask = Task { [weak self] in
            guard let self else { return }
            // Face ID or the passcode before any code: whoever holds the unlocked phone does not let a stranger in.
            guard await self.owner(Strings.Keys.approveReason), self.generation == token else {
                if self.generation == token { self.approve = .idle; self.signInLink = nil }
                return
            }
            do {
                let (request, device) = try await self.api.linkRequest(id: id)
                var wrong = false
                while true {
                    let code = try signInCode()
                    let exchange = try LinkCodeExchange(code: code, sessionId: id, side: .approver)
                    let round: Int
                    do { round = try await self.api.showSignInCode(id: id, message: exchange.message()) } catch let error as ApiError where error.reason == "sign_in_code_spent" {
                        // Five codes did not match: someone guesses. The sign-in is declined, and the new device hears it.
                        try? await self.api.deny(id: id)
                        throw error
                    }
                    guard self.generation == token else { return }
                    self.approve = .signInCode(code, device: device, wrong: wrong, expires: expires)
                    let answer = try await self.poll(until: expires, token) {
                        try await self.api.signInCodeAnswer(id: id).flatMap { $0.round == round ? $0 : nil }
                    }
                    self.approve = .checking
                    let qrText: String
                    do { qrText = try exchange.finish(peer: answer.message).openQr(sealed: answer.sealed) } catch KeysError.BadCode {
                        wrong = true
                        continue
                    }
                    self.approve = .sending
                    let key = try AccountKey.fromSeed(seed: keys.accountSeed)
                    let grant = try linkApprove(qrText: qrText, request: request, account: key, accountId: account,
                                                accountKeyVersion: keys.accountKeyVersion, now: UInt64(self.environment.now().timeIntervalSince1970))
                    try await self.api.grant(id: id, sealed: grant)
                    guard self.generation == token else { return }
                    self.approve = .approved
                    self.signInLink = nil
                    self.refreshDevices(token)
                    return
                }
            } catch { self.failApprove(error, token) }
        }
    }
    /// «Это не я»: the session asking ends now.
    func deny(link id: Data) {
        guard phase == .confirmed else { return }
        if waitingLink == id { waitingLink = nil }
        approve = .sending
        let token = generation
        approveTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.api.deny(id: id)
                if self.generation == token { self.approve = .denied }
            } catch { self.failApprove(error, token) }
        }
    }
    /// «Показать код» for a new device without a camera: 8 digits, then the new device's QR arrives sealed under them.
    func showCode() {
        guard phase == .confirmed else { return }
        // The demo shows what the screen looks like and never calls the service.
        if preview { approve = .code("27184039", expires: environment.now().addingTimeInterval(Self.linkLifetime)); return }
        approveTask?.cancel()
        approve = .starting
        let token = generation
        approveTask = Task { [weak self] in
            guard let self else { return }
            do {
                let id = try await self.api.createCode()
                let code = try linkCode()
                let exchange = try LinkCodeExchange(code: code, sessionId: id, side: .approver)
                try await self.api.postMessage(id: id, side: .approver, message: exchange.message())
                let expires = self.environment.now().addingTimeInterval(Self.linkLifetime)
                guard self.generation == token else { return }
                self.approve = .code(code, expires: expires)
                let theirs = try await self.poll(until: expires, token) { try await self.api.message(id: id, side: .approver) }
                let key = try exchange.finish(peer: theirs)
                let sealed = try await self.poll(until: expires, token) { try await self.api.takeQR(id: id) }
                self.approve = .checking
                try await self.ask(try key.openQr(sealed: sealed), token)
            } catch { self.failApprove(error, token) }
        }
    }
    func closeApprove() { approveTask?.cancel(); approveTask = nil; approve = .idle; signInLink = nil }
    private func failApprove(_ error: Error, _ token: Int) {
        guard generation == token, !(error is CancellationError) else { return }
        approve = .failed(Self.message(error))
    }

    // MARK: Devices

    private func noteActive(_ active: [KeysAPI.Device]) {
        confirmedDevices = Set(active.map { KeysAPI.hex($0.id) })
        recentDevices = Set(active.filter { $0.kind == "full" && $0.recent }.map { KeysAPI.hex($0.id) })
    }
    /// The account's devices another of its devices revoked: this one's next change of each group removes them, whether
    /// the server proposes that or not. libzeyt takes only revocations signed by the account key.
    private func note(_ revoked: [KeysAPI.Revoked]) {
        for revocation in revoked.compactMap(\.revocation) { try? device?.noteRevoked(revocation: revocation) }
    }
    func refreshDevices() { refreshDevices(generation) }
    private func refreshDevices(_ token: Int) {
        guard let account, phase == .confirmed, !preview else { return }
        Task { [weak self] in
            guard let self, let devices = try? await self.api.devices(account), self.generation == token else { return }
            self.note(devices.revoked)
            self.noteActive(devices.active)
        }
    }
    /// «Завершить сеанс» of a confirmed device: a revocation signed by the account key, which also ends its session. Every
    /// app checks it, so the service cannot revoke a device on its own or keep a revoked one.
    func revoke(device hexID: String) async -> Bool {
        if preview { notice = Strings.Common.demoUnchanged; return false }
        guard let keys, let account, let id = KeysAPI.hex(hexID), !busy else { return false }
        guard await owner(Strings.Owner.sessions), !busy else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            let revocation = try AccountKey.fromSeed(seed: keys.accountSeed).revoke(
                accountId: account, accountKeyVersion: keys.accountKeyVersion, deviceId: id, revokedAt: UInt64(environment.now().timeIntervalSince1970))
            try await api.revoke(revocation)
            try? device?.noteRevoked(revocation: revocation)
            guard generation == token else { return false }
            onRevoked?()
            confirmedDevices.remove(hexID); recentDevices?.remove(hexID)
            return true
        } catch {
            guard generation == token else { return false }
            notice = Self.message(error)
            return false
        }
    }

    // MARK: Recovery code

    /// What the code's record in the password manager is called (`RecoveryRecord`): by the account's address.
    func recoveryRecordName() async throws -> String {
        if preview { return RecoveryRecord.user(AccountInfo(name: DemoText.selfName, email: "demo@example.com", hasPassword: true, emailAvailable: true)) }
        return RecoveryRecord.user(try await api.accountInfo())
    }
    /// The new code took the old one's record in the password manager, and is not in force yet: only `saveRecoveryCode` (or
    /// the switch of a stolen device's account) makes it so. Remembered across launches, or a replacement left halfway would
    /// leave a record that opens nothing, and nobody would know.
    var recoveryRecordPending: Bool {
        get { account.map { UserDefaults.standard.bool(forKey: Self.recordMark($0)) } ?? false }
        set {
            guard let account, !preview else { return }
            if newValue { UserDefaults.standard.set(true, forKey: Self.recordMark(account)) } else { UserDefaults.standard.removeObject(forKey: Self.recordMark(account)) }
        }
    }
    /// A replacement was left halfway: the record has a code that is not known to be in force.
    var recoveryRecordUnfinished: Bool { backup?.exists == true && recoveryRecordPending }
    private static func recordMark(_ account: String) -> String { "zeyt.keys.recovery.record.unfinished.\(account)" }
    /// A fresh code to show once; nothing is stored until `saveRecoveryCode`.
    func newRecoveryCode() -> String? { try? recoveryCodeGenerate() }
    /// Seals the account key and the verified people under the code and gives the backup to the service, replacing the
    /// old one: the old code stops working.
    func saveRecoveryCode(_ code: String) async -> Bool {
        if preview { notice = Strings.Common.demoUnchanged; return false }
        guard let keys, !busy else { return false }
        // The first code is part of setting up; one that replaces a code is what a thief would do to keep the account.
        if backup?.exists == true { guard await owner(Strings.Owner.recovery), !busy else { return false } }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            let verified = keys.verified.map { VerifiedPerson(accountId: $0.key, accountKey: $0.value) }.sorted { $0.accountId < $1.accountId }
            let key = try AccountKey.fromSeed(seed: keys.accountSeed)
            let (account, version) = (keys.accountID, keys.accountKeyVersion)
            let sealed = try await Task.detached {
                try backupSeal(code: code, accountId: account, accountKeyVersion: version, account: key, verified: verified)
            }.value
            do { try await api.putBackup(sealed, version: version) } catch {
                // The service may have taken it with this request, or with the one before it whose answer was lost.
                // A plain refusal says it did not; the hour's (409) also comes when the one before it was taken.
                let status = (error as? ApiError)?.status ?? 0
                guard generation == token, status == 0 || status == 409 || status >= 500, await isInForce(code, account, key) else { throw error }
            }
            guard generation == token else { return false }
            waysEdits += 1
            backup = KeysAPI.BackupStatus(exists: true, version: version, requiredByFiles: backup?.requiredByFiles ?? false)
            backupWait = nil
            recoveryRecordPending = false
            // A new code is checked anew, whatever became of the one before it.
            remind { $0.code = CodeReminder(environment.now()) }
            return true
        } catch {
            guard generation == token else { return false }
            notice = Self.message(error)
            return false
        }
    }
    /// Whether the backup the service has now opens with this code and holds this key; false also when it cannot be asked.
    private func isInForce(_ code: String, _ account: String, _ key: AccountKey) async -> Bool {
        guard let stored = try? await api.backup() else { return false }
        let mine = key.publicKey()
        return await Task.detached { (try? backupRestore(code: code, backup: stored.backup, accountId: account))?.account.publicKey() == mine }.value
    }
    /// «Проверить код»: opens the service's backup with the typed code without changing anything.
    func checkRecoveryCode(_ typed: String) async -> Bool {
        if preview { remind { $0.code?.checked(environment.now()) }; return true }
        guard let keys, !busy else { return false }
        guard let code = try? recoveryCodeNormalize(code: typed) else { notice = Strings.Keys.wrongRecoveryCode; return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            let stored = try await api.backup()
            let account = keys.accountID
            let restored = try await Task.detached { try backupRestore(code: code, backup: stored.backup, accountId: account) }.value
            guard generation == token else { return false }
            guard try restored.account.publicKey() == AccountKey.fromSeed(seed: keys.accountSeed).publicKey() else {
                notice = Strings.Keys.backupOutdated; return false
            }
            recoveryRecordPending = false
            remind { $0.code?.checked(environment.now()) }
            return true
        } catch {
            guard generation == token else { return false }
            notice = Self.recoveryMessage(error, unfinished: recoveryRecordUnfinished)
            return false
        }
    }
    /// Before the recovery code is replaced or deleted: true when it may be now. Otherwise its hour begins (with Face ID,
    /// as Apple asks) or goes on, and `backupWait` says until when; the change itself asks Face ID once more.
    func prepareRecoveryChange() async -> Bool {
        if preview || backup?.exists != true { return true }
        guard !busy else { return false }
        if backupWait == nil {
            guard await owner(Strings.Owner.recovery), !busy else { return false }
            // Without an hour to wait, the change goes on now: it does not ask again.
            ownerAt = environment.now()
        }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            let wait = try await api.backupWait()
            guard generation == token else { return false }
            backupWait = wait
            if wait != nil { ownerAt = nil }
            return wait == nil
        } catch {
            guard generation == token else { return false }
            notice = Self.message(error)
            return false
        }
    }
    /// The code stops working; a lost one should be replaced, not kept.
    func deleteRecoveryCode() async -> Bool {
        if preview { notice = Strings.Common.demoUnchanged; return false }
        guard keys != nil, !busy else { return false }
        guard await owner(Strings.Owner.recovery), !busy else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            try await api.deleteBackup()
            if generation == token { waysEdits += 1; backup = KeysAPI.BackupStatus(exists: false, version: nil); backupWait = nil; noteWayDeleted() }
            return generation == token
        } catch {
            guard generation == token else { return false }
            notice = Self.message(error)
            // Refused (e.g. «Файлы» were turned on meanwhile): the status says why the next time.
            if (error as? ApiError)?.status == 409, let status = try? await api.backupStatus(), generation == token { backup = status }
            return false
        }
    }
    // MARK: The way back

    /// When every answer about the ways back last came.
    private var waysAsked: Date?
    /// Codes and passkeys made or deleted here.
    private var waysEdits = 0
    /// How old the answers may be for a sheet to come by itself: another device may have made a code meanwhile.
    static let waysFresh: TimeInterval = 86_400
    private static let waysAgain: TimeInterval = 3_600
    /// As read or written last, with the key they are of: another account key has its own.
    @Published private var reminders: (key: String, value: KeyReminders)?

    /// Something is written in the protected chats here (`Conversation.hasProtectedMessages`): there is something to lose.
    /// The app tells, whenever the chats change.
    @Published private(set) var hasProtected = false
    /// The app has told of the chats: until then `hasProtected` says nothing.
    private var protectsKnown = false
    func protects(_ has: Bool) { protectsKnown = true; if hasProtected != has { hasProtected = has } }

    /// What would bring the person back without this device; nil until the service has said, and nothing is claimed then.
    var waysBack: WaysBack? {
        guard phase == .confirmed, let backup, let passkeys else { return nil }
        let passkey = passkeys.available && !passkeys.passkeys.isEmpty
        if preview { return WaysBack(passkey: passkey, code: backup.exists, devices: 0) }
        guard let keys, let recentDevices else { return nil }
        // Never this phone itself, nor what it was before the app was installed again.
        let own = Set(ownDevices.map(KeysAPI.hex)).union([KeysAPI.hex(keys.deviceID)])
        return WaysBack(passkey: passkey, code: backup.exists, devices: recentDevices.subtracting(own).count)
    }
    /// The app came to the front: asked again when the answers are an hour old.
    func refreshWaysBack() {
        guard !preview, phase == .confirmed, !busy else { return }
        makeMarker()
        registerOwnerKey()
        if let waysAsked, abs(environment.now().timeIntervalSince(waysAsked)) < Self.waysAgain { return }
        let token = generation
        Task { [weak self] in
            await self?.endEarlier(token)
            await self?.askWays(token, devices: true)
        }
    }
    /// The row «Сохраните доступ к переписке» in «Аккаунт»: there is something to lose and no way back to it.
    var accessAtRisk: Bool { hasProtected && waysBack?.any == false }
    /// What signing out here does to the protected chats: with a way back they open again, without one (`lost`) never, and
    /// before the chats are known and the service has said which it is, nothing is promised (`unknown`).
    enum SignOutLoss: Equatable { case nothing, unknown, lost }
    var signOutLoss: SignOutLoss { signOutLoss(of: account) }
    /// `signedIn`: whose store this is, which it knows itself only after `start`.
    func signOutLoss(of signedIn: String?) -> SignOutLoss {
        guard phase == .confirmed else { return Self.signOutLoss(of: signedIn, in: environment.vault) }
        guard hasProtected else { return protectsKnown ? .nothing : .unknown }
        guard let waysBack else { return .unknown }
        return waysBack.any ? .nothing : .lost
    }
    /// The same while this device is not known to be confirmed — not checked yet, refused, its database damaged, no
    /// network — or before there is a store. The keys of a device confirmed here before may be the only ones that open the
    /// protected chats, so nothing is promised; nor when what is kept cannot be read.
    static func signOutLoss(of account: String?, in vault: KeyVault) -> SignOutLoss {
        guard let account else { return .unknown }
        do { return try vault.load(account)?.wasConfirmed == true ? .unknown : .nothing } catch { return .unknown }
    }
    /// The same sheet coming by itself. Not while a replacement of the key goes on: it offers a code of its own.
    var shouldKeepAccess: Bool {
        accessAtRisk && replacement == nil && waysAreFresh && currentReminders?.access.isDue(environment.now()) == true
    }
    /// The sheet was closed. With a way back made there is nothing to put off; one opened from its row between two
    /// reminders moves neither.
    func keepAccessClosed() {
        guard waysBack?.any != true, currentReminders?.access.isDue(environment.now()) == true else { return }
        remind { $0.access.later(environment.now()) }
    }
    /// «Код восстановления ещё у вас?»: the person relies on the code — there is no passkey, or «Файлы» open with the code
    /// only — and it was not checked for long.
    var shouldCheckCode: Bool {
        guard phase == .confirmed, backup?.exists == true, let passkeys, replacement == nil, backupWait == nil, waysAreFresh else { return false }
        guard !passkeys.available || passkeys.passkeys.isEmpty || backup?.requiredByFiles == true else { return false }
        return codeIsDue
    }
    /// A reminder that comes by itself: «Сохраните доступ к переписке» or «Код восстановления ещё у вас?».
    enum Reminder: Equatable { case keepAccess, checkCode }
    /// What comes by itself over a computer's window now, if anything: the sheet first, the check of the code after it.
    /// Never in the middle of something (`ReminderMoment`), nor while «Новый вход» waits for an answer.
    func reminder(at moment: ReminderMoment) -> Reminder? {
        guard moment.free, waitingLink == nil else { return nil }
        if shouldKeepAccess { return .keepAccess }
        return shouldCheckCode ? .checkCode : nil
    }
    /// It was closed: put off, unless the code was checked or a new one was made.
    func codeCheckClosed() { if codeIsDue { remind { $0.code?.later(environment.now()) } } }
    private var codeIsDue: Bool { currentReminders?.code?.isDue(environment.now()) == true }

    private var waysAreFresh: Bool { preview || waysAsked.map { abs(environment.now().timeIntervalSince($0)) < Self.waysFresh } == true }
    private var remindersKey: String? { keys.map { KeyReminders.key($0.accountID, $0.accountKeyVersion) } }
    private var currentReminders: KeyReminders? {
        // The demonstration remembers them until it ends.
        if preview { return reminders?.value ?? KeyReminders() }
        guard let key = remindersKey else { return nil }
        if let reminders, reminders.key == key { return reminders.value }
        return KeyReminders.load(environment.defaults, key)
    }
    private func remind(_ change: (inout KeyReminders) -> Void) {
        guard let key = preview ? "" : remindersKey, var changed = currentReminders else { return }
        change(&changed)
        reminders = (key, changed)
        if !preview { changed.save(environment.defaults, key) }
    }
    /// A code this device has not heard of yet: its first check is counted from now. One that is gone is not asked about.
    private func noteCode() {
        guard !preview, phase == .confirmed, let backup, (currentReminders?.code != nil) != backup.exists else { return }
        remind { $0.code = backup.exists ? CodeReminder(environment.now()) : nil }
    }
    private func noteWayDeleted() {
        guard waysBack?.any != true else { return }
        remind { $0.access.wayDeleted(environment.now()) }
    }

    // MARK: Passkeys

    /// Whether «Ключ входа» is shown at all: a confirmed device, a system with passkeys and a service that does them.
    var passkeysShown: Bool { phase == .confirmed && passkeySystem != nil && passkeys?.available == true }
    /// The page was opened: the list as the service has it now (another device may have changed it).
    func refreshPasskeys() {
        guard !preview, phase == .confirmed, passkeySystem != nil else { return }
        let token = generation
        Task { [weak self] in
            guard let self, let list = try? await self.api.passkeys(), self.generation == token else { return }
            self.passkeys = list
        }
    }
    /// Before a passkey is deleted or another one added: true when it may be now. The first passkey needs no hour.
    /// Otherwise the hour begins (with Face ID) or goes on, and `passkeyWait` says until when — as the recovery code's.
    func preparePasskeyChange() async -> Bool {
        if preview || passkeys?.passkeys.isEmpty != false { return true }
        guard !busy else { return false }
        if passkeyWait == nil {
            guard await owner(Strings.Owner.passkey), !busy else { return false }
            // Without an hour to wait, the change goes on now: it does not ask again.
            ownerAt = environment.now()
        }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            let wait = try await api.passkeyWait()
            guard generation == token else { return false }
            passkeyWait = wait
            if wait != nil { ownerAt = nil }
            return wait == nil
        } catch {
            guard generation == token else { return false }
            notice = Self.message(error)
            return false
        }
    }
    /// Creates a passkey and gives the service the copy of the account key under its secret: Face ID in the app, the
    /// service's challenge, the system's sheet, then the copy sealed as the recovery code's is. A passkey whose provider
    /// has no PRF extension is not given to the service. `name` is how the list shows it.
    func createPasskey(name: String) async -> Bool {
        if preview {
            passkeys?.passkeys.append(KeysAPI.Passkey(id: "demo-\(passkeys?.passkeys.count ?? 0)", name: name, createdAt: environment.now(), lastUsedAt: nil))
            return true
        }
        guard let keys, let system = passkeySystem, phase == .confirmed, !busy else { return false }
        guard await preparePasskeyChange() else { return false }
        guard await owner(Strings.Owner.passkey), !busy else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            let start = try await api.passkeyStart()
            guard generation == token else { return false }
            let made = try await system.create(PasskeyRegistration(challenge: start.challenge, rpID: start.rpID, userID: start.userID, userName: start.userName,
                                                                  displayName: start.displayName, exclude: start.exclude))
            var secret = made.secret
            // A registration that did not answer the PRF: the passkey is asked once, right away. The challenge is this
            // device's own, the signature is not sent anywhere.
            if secret == nil { secret = try await system.assert(challenge: Self.random(32), rpID: start.rpID, allow: [made.credentialID]).secret }
            guard let secret, secret.count == Passkey.secretLength else { throw PasskeyFailure.noSecret }
            guard generation == token else { return false }
            let verified = keys.verified.map { VerifiedPerson(accountId: $0.key, accountKey: $0.value) }.sorted { $0.accountId < $1.accountId }
            let sealed = try backupSealPasskey(secret: secret, accountId: keys.accountID, accountKeyVersion: keys.accountKeyVersion,
                                               account: try AccountKey.fromSeed(seed: keys.accountSeed), verified: verified)
            let id = try await api.addPasskey(clientData: made.clientData, attestation: made.attestation, backup: sealed, version: keys.accountKeyVersion, name: name)
            guard generation == token else { return false }
            waysEdits += 1
            passkeyWait = nil
            if let list = try? await api.passkeys(), generation == token { passkeys = list }
            else if generation == token { passkeys?.passkeys.append(KeysAPI.Passkey(id: id, name: name, createdAt: environment.now(), lastUsedAt: nil)) }
            return generation == token
        } catch PasskeyFailure.cancelled {
            // The person closed the system's sheet.
            return false
        } catch {
            guard generation == token else { return false }
            await passkeyRefused(error, token)
            return false
        }
    }
    /// The service forgets the passkey and its copy: it signs in no more. What the password manager keeps stays there.
    /// A passkey made within the last day goes at once; an older one waits the hour, which begins when the service
    /// says so (`passkeyRefused`).
    func deletePasskey(_ id: String) async -> Bool {
        if preview { passkeys?.passkeys.removeAll { $0.id == id }; return true }
        guard keys != nil, !busy else { return false }
        guard await owner(Strings.Owner.passkey), !busy else { return false }
        busy = true; notice = nil
        let token = generation
        defer { if generation == token { busy = false } }
        do {
            try await api.deletePasskey(id)
            guard generation == token else { return false }
            waysEdits += 1
            passkeys?.passkeys.removeAll { $0.id == id }
            passkeyWait = nil
            noteWayDeleted()
            return true
        } catch {
            guard generation == token else { return false }
            await passkeyRefused(error, token)
            return false
        }
    }
    /// What a refused change says. The hour's refusal (`passkey_wait`; `keys_backup_wait` from a service before it) is
    /// the page's own words: the hour as it stands now, or that it has to begin again.
    private func passkeyRefused(_ error: Error, _ token: Int) async {
        guard let reason = (error as? ApiError)?.reason, ["passkey_wait", "keys_backup_wait"].contains(reason) else { notice = Passkey.message(error); return }
        let wait = try? await api.passkeyWait()
        guard generation == token else { return }
        passkeyWait = wait
        notice = wait == nil ? Strings.Passkey.waitRefused : nil
    }

    // MARK: Safety numbers

    /// The safety number with `peer`: 60 digits and the QR, and whether it changed since it was compared.
    /// nil when the person has no account key yet.
    func safety(with peer: String) async throws -> Safety? {
        if preview { return try Self.demoSafety(peer) }
        guard let keys, let account else { return nil }
        guard let theirs = try await api.accountKey(peer) else { return nil }
        let mine = try AccountKey.fromSeed(seed: keys.accountSeed).publicKey()
        let number = try safetyNumber(myId: account, myKey: mine, theirId: peer, theirKey: theirs.publicKey)
        let state: Verification = switch keys.verified[peer] {
        case nil: .unverified
        case theirs.publicKey: .verified
        default: .changed
        }
        return Safety(digits: number.digits, qrText: number.qrText, state: state, theirKey: theirs.publicKey)
    }
    /// The QR scanned from the other person's screen: true when it is this number, and the person counts as verified.
    func verify(peer: String, scanned: String, safety: Safety) -> Bool {
        if preview { return true }
        guard let keys, let account, let mine = try? AccountKey.fromSeed(seed: keys.accountSeed).publicKey(),
              (try? safetyNumberMatchesText(myId: account, myKey: mine, theirId: peer, theirKey: safety.theirKey, scanned: scanned)) == true else {
            return false
        }
        markVerified(peer: peer, key: safety.theirKey)
        return true
    }
    /// «Отметить как проверенный» after comparing the digits aloud or in person.
    func markVerified(peer: String, key: Data) { setVerified(peer, key) }
    func clearVerified(peer: String) { if keys?.verified[peer] != nil { setVerified(peer, nil) } }
    /// «Продолжить без сверки»: the person here chose to go on under `key`, the new
    /// one their chat waits with, and compared nothing. The mark goes, and no other takes its place: the new key is not a
    /// verified one. Compared meanwhile, it stays. Only once that is kept may the chat go on: false when it was not —
    /// nothing changes then, or the old mark would be back with the next launch.
    func goOnUnverified(peer: String, under key: Data) -> Bool {
        guard let account = keys?.accountID else { return false }
        guard let known = keys?.verified[peer], known != key else { return true }
        do { try save(account) { $0.current?.verified[peer] = nil } } catch { return false }
        keys?.verified[peer] = nil
        verifiedRevision += 1
        return true
    }
    private func setVerified(_ peer: String, _ key: Data?) {
        guard let account = keys?.accountID else { return }
        keys?.verified[peer] = key
        try? save(account) { $0.current?.verified[peer] = key }
        if let key, let chats = engine?.chats { Task { await chats.compared(key, of: peer) } }
        verifiedRevision += 1
    }
    /// The account key the person here verified for `peer`, if any: a protected chat does not go on under another one
    /// until the code is compared again.
    func verifiedKey(_ peer: String) -> Data? { keys?.verified[peer] }

    private static func demoSafety(_ peer: String) throws -> Safety {
        let mine = try AccountKey.fromSeed(seed: Data(repeating: 0x11, count: 32)).publicKey()
        let theirs = try AccountKey.fromSeed(seed: Data(repeating: 0x22, count: 32)).publicKey()
        let number = try safetyNumber(myId: "demo", myKey: mine, theirId: peer, theirKey: theirs)
        return Safety(digits: number.digits, qrText: number.qrText, state: .unverified, theirKey: theirs)
    }

    // MARK: Plumbing

    /// Asks every two seconds until there is an answer, the link expires or the store moves on.
    private func poll<T>(until expires: Date, _ token: Int, _ step: () async throws -> T?) async throws -> T {
        while true {
            guard generation == token else { throw CancellationError() }
            if let value = try await step() { return value }
            guard environment.now() < expires else { throw ApiError(message: Strings.Keys.linkExpired, status: 409) }
            try await environment.pause(2)
        }
    }
    private func folder(_ account: String) -> URL { environment.directory.appendingPathComponent(KeysAPI.hex(Data(account.utf8)), isDirectory: true) }
    /// A device's own folder: its database and its groups' state. The archive is in the account's, beside it.
    private func folder(_ account: String, _ device: DeviceKeys) -> URL {
        device.place.map { folder(account).appendingPathComponent($0, isDirectory: true) } ?? folder(account)
    }
    private static func prepare(_ folder: URL) throws {
        var attributes: [FileAttributeKey: Any] = [:]
        #if os(iOS)
        // Readable after the first unlock, as the refresh token: a call or message on a locked phone needs it.
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        var url = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
    static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        precondition(SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess, "the system random source failed")
        return Data(bytes)
    }
    /// What a recovery code that did not open the copy is told: `message` speaks of the digits of a device's code.
    /// `unfinished`: the password manager gives the code of a replacement left halfway, and that is why.
    static func recoveryMessage(_ error: Error, unfinished: Bool = false) -> String {
        guard case KeysError.BadCode = error else { return message(error) }
        return unfinished ? Strings.RecoveryCode.unfinished : Strings.Keys.wrongRecoveryCode
    }
    static func message(_ error: Error) -> String {
        switch error {
        case let failure as ApiError: failure.message
        case let refusal as Refusal: refusal.error.message
        case KeysError.BadCode: Strings.Keys.wrongCode
        case KeysError.Mismatch, KeysError.BadSignature: Strings.Keys.checkFailed
        default: Strings.Keys.somethingFailed
        }
    }
}
