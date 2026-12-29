import Foundation
import Security

/// The signed-in account's documents on this iPhone: its queue of own records and its
/// encrypted copies, Core's `DocFileStore`, in Application Support/Zeyt/Docs/<account>. The two keys (32 bytes each) are
/// this app's Keychain items, this device only, never in a backup or iCloud Keychain, readable after the first unlock —
/// as the device's end-to-end keys (KeychainKeyVault). The Mac's DocAccountMac is the same with its own Keychain helper.
/// Signing out closes the store and removes its folder and keys: nothing of the account stays on the phone.
@MainActor enum DocAccount {
    private static var account: String?
    private static var store: DocFileStore?

    /// Signed in (AppShell): the documents of `account` open through its store; the demonstration has none.
    static func signedIn(account: String, name: String, preview: Bool) {
        // A shortcut tapped in «Файлы» opens here (FilesForDocs.openers, as Android's FilesDocs.openers).
        DocOpener.register(preview: preview)
        DocExportFiles.sweep()
        guard !preview else { DocEditorStore.localStore = nil; DocEditorStore.autoNames = nil; DocEditorStore.me = nil; return }
        if Self.account != account { store = nil; names = nil; Self.account = account }
        myName = name
        DocEditorStore.me = { DocCoauthor(id: account, name: DocAccount.myName, seed: DocAccount.seed(account)) }
        DocEditorStore.localStore = { DocAccount.current() }
        DocEditorStore.autoNames = { DocAccount.autoNames() }
        DocNetDocument.onDeviceRemoved = { DocAccount.deviceRemoved() }
        // A move made on opening (movePending): the storage takes the document off «документы перенесены».
        DocNetDocument.onMoveConfirmed = { docId in
            Task { @MainActor in _ = await FilesConnection.shared.ask(false) { proxy, reply in proxy.docMoveDone(docId: docId, reply: reply) } }
        }
        // Queues left from before (offline edits, a copy written as the app was killed) go now and on every return.
        DocFlush.start()
        #if DEBUG
        DocOpener.debugOpenWord()
        #endif
    }

    private static var names: DocAutoNames?
    private static var myName = ""

    /// A person's name as the app knows people (as the Mac's DocAccountMac.name): the same
    /// source as «Поделиться» in «Файлы» and the person's page — the cache first, then the chat's `person` (asked once;
    /// the name shows from the next change of the document's people); «Участник» while unknown, never an id. Read on
    /// the main thread only, where the documents' records and presence arrive; elsewhere «Участник».
    nonisolated static func name(of account: String) -> String? {
        guard Thread.isMainThread else { return Strings.Files.someone }
        return MainActor.assumeIsolated {
            if account == Self.account { return myName.isEmpty ? Strings.Files.someone : myName }
            return FilesPresentation.shared(preview: false).shares.name(account) ?? Strings.Files.someone
        }
    }

    /// The avatar colour of an account, steady across launches (as the Mac's).
    nonisolated static func seed(_ account: String) -> Int {
        Int(account.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 } % 8)
    }
    /// The account's last names given from first lines (DocEditorStore+Name), beside its documents.
    static func autoNames() -> DocAutoNames? {
        guard let account else { return nil }
        if let names { return names }
        let folder = folder(account)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        names = DocAutoNames(folder: folder)
        return names
    }

    /// The store of the account signed in now, made on first use; nil when its keys cannot be read (the phone locked
    /// since it started) — the document then says it could not load and «Повторить» tries again.
    static func current() -> DocLocalStore? {
        guard let account else { return nil }
        if let store { return store }
        // The copies live in the queue's encrypted base now (Core 4ef8d1008): one key. An older «copies.» key goes.
        guard let outboxKey = DocKeychain.key("outbox." + account) else { return nil }
        DocKeychain.remove("copies." + account)
        let made = try? DocFileStore(folder: folder(account), outboxKey: outboxKey, names: { DocAccount.name(of: $0) })
        store = made
        return made
    }

    /// Signed out (AppSession): the queue, the copies and their keys go.
    static func signedOut() {
        DocOpener.unregister()
        DocFlush.stop()
        DocExportFiles.sweep()
        DocEditorStore.localStore = nil
        DocEditorStore.autoNames = nil
        DocEditorStore.me = nil
        myName = ""
        guard let account else { return }
        store = nil; names = nil
        DocFileStore.wipe(folder: folder(account))
        DocKeychain.remove("outbox." + account)
        DocKeychain.remove("copies." + account)
        Self.account = nil
    }

    /// This device was removed from «Файлы» (net/README §6а, the design notes; the design: least harm to
    /// a thief). Steps 1–5 in order: the open documents close without copies, the base is erased inside (`wipeAll`), let
    /// go and its file removed, its key removed from the Keychain, and what Docs put outside it (the blobs handed to the
    /// extension, exported copies) goes. The account stays signed in: a new store with a new key is made if «Файлы» are
    /// turned on again. A repeat finds nothing left and does nothing harmful.
    /// Posted on the main thread once the Docs data is wiped; the Files screen shows «removed here» (drive-keys).
    static let deviceRemovedNotice = Notification.Name("org.zeyt.docs.deviceRemoved")

    static func deviceRemoved() {
        defer { NotificationCenter.default.post(name: deviceRemovedNotice, object: nil) }
        DocOpener.closeAll()
        DocFlush.stop()
        guard let account else { return }
        store?.wipeAll()
        store = nil
        names = nil
        DocFileStore.wipe(folder: folder(account))
        DocKeychain.remove("outbox." + account)
        DocKeychain.remove("copies." + account)
        DocExportFiles.sweep()
        DocDriveFiles.sweepBlobs()
        NSLog("docs: this device was removed from Files: the account's documents are wiped")
    }

    /// Another account opened on this phone (Core's AccountSwitch, fix/ios-restore-signout): what is left of `account`'s
    /// documents — its folder and its two keys — goes, as at its sign-out.
    static func forget(account gone: String) {
        if account == gone { signedOut(); return }
        DocFileStore.wipe(folder: folder(gone))
        DocKeychain.remove("outbox." + gone)
        DocKeychain.remove("copies." + gone)
    }

    private static func folder(_ account: String) -> URL {
        Brand.support.appendingPathComponent("Docs", isDirectory: true).appendingPathComponent(account, isDirectory: true)
    }
}

/// The documents' keys in the Keychain: made once (32 random bytes), then read.
enum DocKeychain {
    private static let service = Brand.keychain("org.zeyt.docs.store.v1")

    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: name,
         kSecAttrSynchronizable as String: false]
    }

    static func key(_ name: String) -> Data? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query(name).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, data.count == 32 { return data }
        guard status == errSecItemNotFound else { return nil }
        var bytes = Data(count: 32)
        guard bytes.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }) == errSecSuccess else { return nil }
        let added = SecItemAdd(query(name).merging([kSecValueData as String: bytes,
                                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
        return added == errSecSuccess ? bytes : nil
    }

    static func remove(_ name: String) {
        SecItemDelete(query(name) as CFDictionary)
    }
}
