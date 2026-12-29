import Combine
import Foundation
import LocalAuthentication
import Network
#if os(iOS)
import UIKit
#endif

/// The signed-in account's KeysStore (end-to-end encryption). It outlives the shell's screens,
/// which are drawn anew for a language: a link waiting for its grant must not start over. The chat tells it what the
/// server offers (`mls`) and «Новый вход» (`key_link`).
@MainActor final class AppKeys {
    static let shared = AppKeys()
    private(set) var store: KeysStore?
    /// The account signed in now («Файлы» name it to their extension, FilesGateProtocol).
    private(set) var account: String?
    /// The chat that reads protected chats with this device's keys, while it is confirmed (`attach`).
    private weak var chat: ChatStore?
    private var confirmed: AnyCancellable?
    private var verified: AnyCancellable?

    /// The delivery service's key built into this build (Info.plist `ZeytMLSServerKey`); nil: no end-to-end encryption.
    static let serverKey: Data? = {
        guard let text = Brand.launch("--mls-key=") ?? Bundle.main.object(forInfoDictionaryKey: "ZeytMLSServerKey") as? String,
              let key = Data(base64Encoded: text), key.count == 32 else { return nil }
        return key
    }()
    static var directory: URL {
        Brand.support.appendingPathComponent("zeyt-keys", isDirectory: true)
    }

    /// The encrypted archive of `account`'s protected chats (SealedArchive.swift) when its chat is not in memory: a reply
    /// from a notification waits there. The same folder and key as `KeysStore.sealedArchive`.
    static func archive(account: String) -> SealedArchive? {
        guard let keys = try? KeychainKeyVault().load(account), keys.current != nil, let key = keys.archiveKey else { return nil }
        return SealedArchive.open(folder: directory.appendingPathComponent(KeysAPI.hex(Data(account.utf8)), isDirectory: true), key: key)
    }

    private init() {
        // Only a build that can do it asks the chat for `key_link` and the groups' frames.
        if Self.serverKey != nil, !ChatClient.extraCapabilities.contains("mls") { ChatClient.extraCapabilities.append("mls") }
        // And reads protected chats: without it the server gives «Обновите приложение» for a block.
        if Self.serverKey != nil, !ChatClient.extraCapabilities.contains("e2ee") { ChatClient.extraCapabilities.append("e2ee") }
    }

    /// The store of `account`, made once per account; the demo never calls the service.
    func store(account: String, client: AuthClient?, preview: Bool) -> KeysStore {
        if let store, self.account == account { return store }
        store?.teardown()
        let send: KeysAPI.Send = { method, path, body in
            guard let client else { throw ApiError(message: Strings.Error.noConnection, status: 0) }
            return try await client.send(method, path, body: body)
        }
        // The iPhone comes back by its own key once it knows its owner's face; the Mac has no such mark.
        #if os(iOS)
        let marker: ReturnMarker? = preview ? nil : KeychainReturnMarker()
        #else
        let marker: ReturnMarker? = nil
        #endif
        let ownerKey: OwnerKey? = preview ? nil : EnclaveOwnerKey()
        let made = KeysStore(environment: .init(api: KeysAPI(send: send), vault: KeychainKeyVault(), directory: Self.directory,
                                                serverKey: Self.serverKey, marker: marker, ownerKey: ownerKey),
                             preview: preview)
        if !preview { made.confirmOwner = { await OwnerCheck.confirm($0) } }
        // Passkeys with the PRF extension: the iPhone from iOS 18 (UI/Keys/PasskeySheet.swift); the Mac has none yet.
        #if os(iOS)
        made.passkeySystem = PasskeyDevice.system
        made.signInClient = client
        made.confirmReturn = { await Self.confirmReturn() }
        #endif
        store = made; self.account = account
        return made
    }
    #if os(iOS)
    /// The app was installed again and this phone is about to confirm itself (KeysStore.comeBack): Face ID or the phone's
    /// passcode, if the app had a passcode of its own before. It is asked once the app is on the screen: a call's push
    /// may have woken it. A phone with no passcode has nothing to ask with, so it goes the ordinary way.
    private static func confirmReturn() async -> KeysStore.Consent {
        guard AppLock.shared.lostWithTheApp else { return .given }
        guard LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return .impossible }
        while UIApplication.shared.applicationState != .active {
            if Task.isCancelled { return .refused }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        guard await OwnerCheck.confirm(Strings.Owner.comeBack) else { return .refused }
        AppLock.shared.forgetLost()
        return .given
    }
    #endif
    /// The chat's `ready`: the screens appear only once the server says it does `mls`.
    func features(account: String, _ features: Set<String>) {
        guard self.account == account else { return }
        store?.serves(features)
        store?.start(account: account, enabled: features.contains("mls"))
        // «Файлы»: their way in shows only once the server has the storage.
        // «Файлы» on the iPhone (UI/Files); the Mac, which compiles this file too, has its own.
        #if os(iOS)
        FilesPresentation.serves(features)
        #endif
    }
    /// The account's chat: it gets the engine of protected chats while this device is confirmed, and loses it when it
    /// no longer is (a revoked device reads nothing new). Until the service has answered, the chat reads what the device
    /// kept (`readKept`): without a network that answer does not come.
    func attach(chat: ChatStore, account: String) {
        guard self.account == account, let store else { return }
        self.chat = chat
        // A chat whose person was verified waits for the code to be compared again when their key changes.
        chat.sealedTrust = { [weak store] account in store?.verifiedKey(account) }
        chat.sealedUnmark = { [weak store] account, key in store?.goOnUnverified(peer: account, under: key) ?? false }
        chat.sealedMayCome = { [weak store] in store?.mayProtect }
        // The history for the search is read over Wi-Fi only.
        chat.sealedBackfillAllowed = { UnmeteredNetwork.shared.available }
        UnmeteredNetwork.shared.onAvailable = { [weak chat] in chat?.sealedBackfillKick() }
        store.onRevoked = { [weak chat] in chat?.sealedConnected() }
        chat.sealedSettled = { [weak store] in store?.finishReplacement() }
        verified = store.$verifiedRevision.dropFirst().sink { [weak chat] _ in DispatchQueue.main.async { chat?.sealedTrustChanged() } }
        confirmed = store.followConfirmed { [weak self, weak chat] standing in
            guard let self, let chat, let keys = self.store else { return }
            guard standing == .confirmed else {
                chat.useSealed(nil)
                guard standing == .unknown else { return }
                Task { [weak self, weak chat] in
                    guard let archive = await keys.keptArchive(of: account), let self, let chat, self.store === keys, self.chat === chat, keys.standing == .unknown else { return }
                    chat.readKept(archive)
                }
                return
            }
            chat.useSealed(keys.sealedChats(link: ChatSealedLink(client: chat.client), notices: KeychainSealedNoticeStore()), archive: keys.sealedArchive())
        }
    }
    /// «Поделиться историей» on «Код безопасности» (UI/Keys/KeysSafety.swift): whether the chat with this person has
    /// history from before their key changed, and the sharing itself — after the QR was scanned.
    func hasHistoryToShare(with peer: String) -> Bool { chat?.hasHistoryToShare(with: peer) ?? false }
    func historyIsElsewhere(with peer: String) async -> Bool { await chat?.historyIsElsewhere(with: peer) ?? false }
    func shareHistory(with peer: String) async throws {
        guard let chat else { throw ApiError(message: Strings.Error.noConnection, status: 0) }
        try await chat.shareHistory(with: peer)
    }
    /// A tapped «Новый вход» push: the account's store shows it as the chat's `key_link` would.
    func signInPushed(_ id: Data) { store?.heard(link: id) }
    func keyLink(account: String, _ id: Data) {
        guard self.account == account else { return }
        store?.heard(link: id)
    }
    /// An account opens on this phone: only its end-to-end keys stay — every other account's Keychain item and folder go
    /// (Core's AccountSwitch.admit), leftovers of accounts lost without a sign-out included. If those keys open protected
    /// chats, the person is asked first: nothing goes until this is called with `agreed`.
    func keepOnly(account opening: String, previous: String?, agreed: Bool) -> AccountSwitch.Entry {
        let vault = KeychainKeyVault()
        let entry = AccountSwitch.admit(opening: opening, previous: previous, agreed: agreed, preview: false, directory: Self.directory,
                                        accounts: KeychainKeyVault.accounts, load: vault.load) {
            try? vault.clear($0)
            #if os(iOS)
            KeychainReturnMarker().clear($0)
            #endif
            EnclaveOwnerKey().clear($0)
        }
        guard case .opens(let swept) = entry, !swept.isEmpty else { return entry }
        if let account, swept.contains(account) { signedOut() }
        KeychainSealedNoticeStore().removeAll()
        return entry
    }
    /// What signing out of `account` does to its protected chats, also before its store is made (the lock screen at launch).
    func signOutLoss(of account: String) -> KeysStore.SignOutLoss {
        if let store, self.account == account { return store.signOutLoss(of: account) }
        return KeysStore.signOutLoss(of: account, in: KeychainKeyVault())
    }
    /// Signed out: the session and its device are revoked on the service, the keys go too — unless the server refused the
    /// session (`keepingKeys`): then only this run lets go of them; they stay for the same account signing in again.
    func signedOut(keepingKeys: Bool = false) {
        if let account, !keepingKeys { store?.forget(account: account) } else { store?.teardown() }
        // Also at launch, when the session was refused before the account's store was made.
        #if os(iOS)
        if keepingKeys, let refused = account ?? KeychainLastAccount.get() { KeysStore.newSession(of: refused) }
        #endif
        confirmed = nil; verified = nil; chat?.sealedTrust = nil; chat?.sealedUnmark = nil; chat?.sealedSettled = nil; chat?.sealedMayCome = nil; chat?.useSealed(nil); chat = nil
        // The notification extension opens nothing of an account that is no longer here.
        KeychainSealedNoticeStore().removeAll()
        store = nil; account = nil
    }
}

/// Whether the device is on a network that costs nothing to read history over: Wi-Fi or a cable, not marked expensive
/// or constrained (Low Data Mode). The background reading of protected chats' history waits for it. It also tells the media
/// rules which network this is (MediaAutoload).
final class UnmeteredNetwork: @unchecked Sendable {
    static let shared = UnmeteredNetwork()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var unmetered = false
    private var ahead = false
    /// Called on the main queue when such a network comes.
    var onAvailable: (() -> Void)?
    var available: Bool { lock.withLock { unmetered } }
    /// Something small may be fetched before it is asked for: there is a network, and it is not in Low Data Mode. False until the
    /// first look at the network has come.
    var mayFetchAhead: Bool { lock.withLock { ahead } }

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let now = path.status == .satisfied && !path.isExpensive && !path.isConstrained
                && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
            let ahead = path.status == .satisfied && !path.isConstrained
            let came = self.lock.withLock { () -> Bool in let before = self.unmetered; self.unmetered = now; self.ahead = ahead; return now && !before }
            // Without a network the last one stays: the next is told as it comes.
            if path.status == .satisfied { MediaAutoload.shared.network = path.isConstrained ? .saver : path.isExpensive ? .mobile : .wifi }
            if came { DispatchQueue.main.async { self.onAvailable?() } }
        }
        monitor.start(queue: DispatchQueue(label: "org.zeyt.unmetered"))
    }
}
