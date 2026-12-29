import Foundation

/// The secrets of this device's end-to-end encryption for one account. They never leave the
/// device: the Keychain keeps them `ThisDeviceOnly`, never in a backup or iCloud. The MLS signature key is not here: it
/// lives in the device's SQLCipher database, which `storageKey` opens.
struct DeviceKeys: Codable, Equatable, Sendable {
    var accountID: String
    /// The account key (Ed25519 seed): every confirmed phone and computer holds it.
    var accountSeed: Data
    var accountKeyVersion: UInt32
    var deviceID: Data
    var cert: Data
    /// 32 bytes for SQLCipher.
    var storageKey: Data
    /// How the certificate still has to reach the service; nil once it has.
    var pending: Registration?
    /// People whose safety number this person compared: their account key as it was then. The recovery
    /// backup carries them.
    var verified: [String: Data] = [:]
    /// The folder of this device's database and of its groups' state, inside the account's; nil: the account's own
    /// folder, where earlier builds kept the only device.
    var place: String?
    /// `Registration.returning`: the device this one comes back as, disconnected with its session.
    var previous: Data?
    /// The device whose confirmation made the mark of the person's face (ReturnMarker), when this one only took its place:
    /// after the app was installed again, or by its own key. nil: this device's own confirmation makes it.
    var markerOf: Data?

    /// The device `ReturnMarker` is for.
    var markerDevice: Data { markerOf ?? deviceID }
}

/// All of an account's keys on this device. They are saved as one item: a change of them happens whole or not at all.
struct AccountKeys: Codable, Equatable, Sendable {
    var accountID: String
    /// This device, once it has been confirmed.
    var current: DeviceKeys?
    /// A device made to take its place, until the service has surely taken or refused it. Its account key may already
    /// be the account's only one, and nobody else holds it: without a sure refusal it stays.
    var staged: DeviceKeys?
    /// What this device was before, oldest first. Nothing is written with these any more; they are what its earlier
    /// groups can still be read with.
    var past: [DeviceKeys] = []
    /// Opens the archive of protected chats (SealedArchive.swift): one for every device this one has been.
    var archiveKey: Data?
    /// «Устройство украдено»: where the replacement of the account key stands, until all of it is done. `staged` is
    /// the device of the new key then.
    var replacement: KeyReplacement?
    /// The service keeps `staged` for 7 days before it is the account's key (a replacement without a confirmed device).
    /// Until the wait is gone from `/account/pending`, the staged key is neither taken nor refused.
    var keyWait: PendingAction?
    /// The person was asked for their face by itself after this sign-in: from then on only the button asks.
    var returnAsked: Bool?

    init(accountID: String) { self.accountID = accountID }

    /// This device was confirmed for the account, now or before: the protected chats it could read open with these keys.
    var wasConfirmed: Bool { current != nil || !past.isEmpty }

    /// The item an earlier build kept: the one device, or one whose registration was not answered.
    init(_ device: DeviceKeys) {
        accountID = device.accountID
        if device.pending == nil { current = device } else { staged = device }
        archiveKey = device.storageKey
    }

    static func decode(_ data: Data) throws -> AccountKeys {
        let decoder = PropertyListDecoder()
        if let device = try? decoder.decode(DeviceKeys.self, from: data) { return AccountKeys(device) }
        return try decoder.decode(AccountKeys.self, from: data)
    }
}

enum Registration: String, Codable, Sendable {
    /// The account's first key with its first device (`keys/account`).
    case account
    /// A device of the current key (`keys/devices`): linked or restored.
    case device
    /// A new account key, registered by the letter's code (`keys/account/replace/confirm`).
    case replacement
    /// A new account key that keeps the history (`keys/account/replace/switch`). Its device waits while everything is
    /// prepared, which may take days: only the person's word, or the account having another key, ends that.
    case switching
    /// A phone whose session ended without anyone disconnecting it, by the account key it kept (`keys/devices/return`,
    /// `DeviceKeys.previous`). Never sent to `keys/devices`. A build before this one cannot read an item with it: it fails to
    /// load the keys, sends nothing and changes nothing.
    case returning

    /// It was prepared for one session, and is not sent in the next: a return needs the person's face anew, and a device
    /// certified for an ended session counts for nothing in another. The others hold an account key that may be nowhere else.
    var endsWithSession: Bool { self == .returning || self == .device }
}

/// The journal of «Устройство украдено». What is sent is saved here first, so
/// the same is sent again, and whatever stops the app, it goes on from the same step.
struct KeyReplacement: Codable, Equatable, Sendable {
    enum Step: Equatable, Sendable { case disconnect, sessions, history, code, password, finishing }

    /// The stolen device, and its revocation as it was signed.
    var stolen: Data
    var revocation: Data
    /// What the person knows the device as: its session goes with it.
    var name = ""
    /// The service took the revocation: until then the device may still have its access.
    var disconnected = false
    /// The person went through the account's other sessions.
    var sessionsChecked = false
    /// All there is to read was put into the archive of the new key, and read back.
    var archived = false
    /// The new key sealed under the new recovery code, opened again with it. Without one, `withoutCode`: the account
    /// had none, and the person chose to go on like that.
    var backup: Data?
    var withoutCode = false
    /// A recovery code was made after «Без кода» was chosen: the new key needs one too, and that one will do. nil in what
    /// an earlier build wrote.
    var codeMade: Bool?
    /// The switch was sent, and what became of it is not known.
    var sent = false
    /// The new key is the account's: there is no way back, and what is left is done by itself.
    var switched = false

    var step: Step {
        if switched { return .finishing }
        if !disconnected { return .disconnect }
        if !sessionsChecked { return .sessions }
        if !archived { return .history }
        return backup == nil && !withoutCode ? .code : .password
    }
}

/// What became of the question to the person: `failed` is another face, which may be tried again; `gone`, there is no mark to
/// open any more.
enum ReturnCheck: Equatable, Sendable { case passed, cancelled, failed, gone }

/// The mark by which a phone knows its owner when it comes back by its own key (`KeysStore.returnAccess`): a secret of the
/// Keychain that opens only to the faces and fingerprints enrolled when the device was confirmed, never to the phone's
/// passcode. One for an account, made once for a confirmed device: whoever enrols a face later gets no new one. The app's
/// is `KeychainReturnMarker`; the Mac has none, so it never comes back this way.
protocol ReturnMarker: Sendable {
    /// The device a mark was last made for, or tried to be: outlives the mark itself and the app. Throws when it cannot be read.
    func tried(_ account: String) throws -> Data?
    /// Notes the device as tried, then makes its mark in place of any earlier one. Where there is no face or fingerprint the
    /// device goes without. Throws only when nothing was tried (a locked phone): then another time will do.
    @MainActor func make(_ account: String, for device: Data) throws
    /// Whether there is a mark to open at all; asks nobody.
    func exists(_ account: String) -> Bool
    /// Waits until the app is in front of the person. False: cancelled before that.
    @MainActor func ready() async -> Bool
    /// The system's prompt, and the mark read through it. Cancelling the task takes the prompt away.
    @MainActor func check(_ account: String, for device: Data, reason: String) async -> ReturnCheck
    /// The mark and the note that it was tried.
    func clear(_ account: String)
}

/// Where `AccountKeys` are kept; the app's is `KeychainKeyVault`.
protocol KeyVault: Sendable {
    func load(_ account: String) throws -> AccountKeys?
    func save(_ keys: AccountKeys) throws
    func clear(_ account: String) throws
}

/// For tests and the demo.
final class MemoryKeyVault: KeyVault, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: AccountKeys] = [:]
    init() {}
    func load(_ account: String) throws -> AccountKeys? { lock.withLock { items[account] } }
    func save(_ keys: AccountKeys) throws { lock.withLock { items[keys.accountID] = keys } }
    func clear(_ account: String) throws { _ = lock.withLock { items.removeValue(forKey: account) } }
}
