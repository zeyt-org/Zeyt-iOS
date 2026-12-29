import FileProvider
import Foundation
import os
import Security

/// Turning «Файлы» on and off on this iPhone (4.1 and 4.11), as the Mac does it. The app only prepares: it makes the extension's own session
/// (`POST /auth/companion`), puts who this iPhone is into the keychain it shares with the extension (FilesShared) and adds
/// the place to the Files app. Everything else — joining the storage, syncing — is the extension's (Files).
@MainActor final class FilesSetup: ObservableObject {
    static let shared = FilesSetup()
    @Published private(set) var on: Bool
    /// An earlier install's leftovers being set aside (init): turning on waits for it.
    private var earlier: Task<Void, Never>?

    private init() {
        // A reinstall keeps the keychain — the earlier install's keys — and the system's place, but not the app's own
        // defaults: keys without this install's marker are not «Файлы» on here. They are set aside at once, not when the
        // extension notices: in a place the Files app does not allow it never starts (Docs, stand 12, simulator B).
        if FilesEarlier.leftByEarlierInstall(hasConfig: FilesShared.config() != nil, defaults: .standard) {
            let secret = FilesShared.refreshSecret()
            FilesShared.clear()
            Self.log.notice("keys of an earlier install found: set aside, Files off until turned on")
            earlier = Task {
                if let secret, let base = Self.apiBase { await Self.signOut(secret, base: base) }
                await Self.setAsideEarlier()
            }
        }
        on = FilesShared.config() != nil
    }
    @Published private(set) var busy = false
    /// Why the last attempt failed, for the screen to show; nil when it did not.
    @Published var problem: String?
    /// This iPhone was removed from the storage by another device of the person, or its session ended: the extension
    /// erased what «Файлы» kept here (FilesShared.wasRemoved). The screen says so until they turn on again, as a new device.
    @Published private(set) var removed = FilesOwnEnd.isRemoval(marked: FilesShared.wasRemoved(), defaults: .standard,
                                                                keys: FilesShared.config() != nil)
        || FilesSetup.stateForCheck == "removed"
    /// «Отключить» or a restart of a stale state is under way in this process (FilesOwnEnd).
    private var ending = false
    /// Zeyt Docs, in the app's process on the main thread, after it erased its own data of a removed device: the app opens
    /// this screen.
    nonisolated static let docsDeviceRemoved = Notification.Name("org.zeyt.docs.deviceRemoved")

    /// Only a confirmed device: its account key signs this iPhone's record in the storage.
    var possible: Bool { AppKeys.shared.store?.filesIdentity != nil }

    enum Failure: Error { case notConfirmed, badReply, keychain }

    func enable(client: AuthClient?) async {
        guard !busy else { return }
        guard let client, let base = Self.apiBase, let identity = AppKeys.shared.store?.filesIdentity else {
            problem = Strings.Error.noConnection
            return
        }
        busy = true; problem = nil
        defer { busy = false }
        // A sign-out (or another account) while this waits on the server: nothing of the earlier account is written
        // after it, and the session just made for it ends.
        let epoch = Self.epoch
        func stillHere() -> Bool { Self.epoch == epoch && AppKeys.shared.store?.filesIdentity?.account == identity.account }
        do {
            var device = AppSession.device()
            // The model, as the app's own session: never the person's phone name (AppSession.device).
            device["name"] = Strings.Files.sessionName(device["name"] ?? "iPhone")
            let body = try JSONSerialization.data(withJSONObject: ["device": device])
            let answer = (try JSONSerialization.jsonObject(with: try await client.post("/auth/companion", body: body))) as? [String: Any]
            guard let secret = answer?["refresh_token"] as? String else { throw Failure.badReply }
            guard stillHere() else { await Self.abandon(secret, base: base); return }
            // The extension's session, so that File Provider pushes of its own changes do not wake it (FilesPush).
            FilesPush.keep(session: FilesPush.session(ofAccess: answer?["access_token"] as? String))
            // A device of its own each time «Файлы» turn on, as on the Mac: a new key under an old id would be handed the
            // copy sealed for the old key, and could never come in again.
            // What an earlier turn-on left — a place in the Files app, the extension's state sealed with its key — goes
            // before this one's key is written: its unsent files are kept for the person, its state set aside, never
            // erased; otherwise the new key meets the old database and «Файлы» never come on (a reinstall).
            await earlier?.value
            guard stillHere() else { await Self.abandon(secret, base: base); return }
            guard let seed = Self.random(32), let storage = Self.random(32), let deviceID = Self.random(16) else { throw Failure.badReply }
            let config = FilesShared.Config(accounts: base, drive: Brand.drive, account: identity.account, accountKey: Self.hex(identity.accountKey),
                                            deviceSeed: Self.hex(seed), deviceID: Self.hex(deviceID), storageKey: Self.hex(storage),
                                            accountSeed: Self.hex(identity.accountSeed))
            // A removal's mark goes before the new device's keys are written: an extension that finds the mark beside a
            // config takes it for an erase cut off midway and finishes it.
            FilesShared.setRemoved(nil)
            FilesOwnEnd.cleared(.standard)
            var saved = false
            let report = try await FilesEarlier.turnOn(system: SystemPlace(), unsent: .shared, defaults: .standard) {
                guard stillHere() else { return false }
                saved = FilesShared.saveRefresh(secret) && FilesShared.save(config)
                return saved
            } undo: {
                // The system refused the place: the keys written go, and the session made for them ends.
                FilesShared.clear()
                saved = false
                await Self.abandon(secret, base: base)
            }
            Self.journal(report)
            // Signed out while the place was being added: it goes, as at signing out.
            if saved, !stillHere() {
                try? await NSFileProviderManager.remove(FilesShared.domain)
                Self.forgetHere()
                saved = false
            }
            guard saved else {
                if !stillHere() { await Self.abandon(secret, base: base); return }
                FilesShared.clear()
                // The session just made has nowhere to live: it ends now, not in 180 days.
                await Self.signOut(secret, base: base)
                throw Failure.keychain
            }
            on = true
            removed = false
            FilesPush.shared.enabled()
            // The person's waiting devices are let in from now on, not only from the app's next return to the front: the
            // loop of FilesSync ends at once while «Файлы» are off.
            FilesSync.admitWhileActive()
        } catch {
            problem = (error as? ApiError)?.message ?? Strings.Error.noConnection
        }
    }

    /// The extension found this iPhone's state sealed with another key than the config's (FilesJoin.stale): no try
    /// opens it. It is set aside as at turning on, and «Файлы» turn on again as a new device — let in by another device
    /// or the recovery code, no way around it. Without the network they stay off, the way back is the
    /// screen's «Включить».
    func restartStale(client: AuthClient?) async {
        guard on, !busy, !restarting else { return }
        restarting = true
        defer { restarting = false }
        // Its session ends here on purpose (FilesOwnEnd); turning on again clears the note.
        FilesOwnEnd.began(.standard)
        ending = true
        defer { ending = false }
        if let secret = FilesShared.refreshSecret(), let base = Self.apiBase { await Self.signOut(secret, base: base) }
        await Self.setAsideEarlier()
        Self.forgetHere()
        on = false
        await enable(client: client)
    }

    /// A place of an earlier turn-on can outlive the app (a reinstall keeps the system's copy of its items and, on some
    /// systems, the group's folder): its files that never reached the storage are copied for the person (FilesUnsent),
    /// the place goes (else its files would land in this storage, perhaps another account's), and the extension's old
    /// state is moved aside, dated. iOS has no «keep the unsent files» removal (macOS only), hence the copy first.
    nonisolated static func setAsideEarlier() async {
        journal(await FilesEarlier.setAside(system: SystemPlace(), unsent: .shared))
    }

    private nonisolated static func journal(_ report: FilesEarlier.Report) {
        if report.kept > 0 { log.notice("kept \(report.kept) unsent files of an earlier turn-on") }
        if !report.placeAnswered { log.error("an earlier turn-on's place did not answer: its unsent files were not kept") }
        if report.removed { log.notice("an earlier turn-on's place removed") }
        if report.setAside { log.notice("an earlier turn-on's state set aside") }
    }

    /// The system's side of FilesEarlier: the File Provider domain and the group's folder.
    private struct SystemPlace: FilesPlaceSystem {
        func placeExists() async -> Bool {
            (try? await NSFileProviderManager.domains())?.contains { $0.identifier == FilesShared.domain.identifier } == true
        }
        func rescueUnsent(into unsent: FilesUnsent) async -> Int? {
            guard let ours = (try? await NSFileProviderManager.domains())?.first(where: { $0.identifier == FilesShared.domain.identifier }),
                  let manager = NSFileProviderManager(for: ours),
                  let root = await FilesDeadline.within(15, async: { try? await manager.getUserVisibleURL(for: .rootContainer) }) ?? nil
            else { return nil }
            // A place the Files app does not serve makes the walk wait for ever (FilesDeadline): then nothing is kept,
            // and turning on goes on. iOS has no «keep the unsent files» removal (macOS only), hence the copy first.
            return await FilesDeadline.within(60) {
                // Outside the app's sandbox on a device: without the place's scope the walk found nothing, and the files
                // only this iPhone had went with the place right after (FilesConnection.root).
                let scoped = root.startAccessingSecurityScopedResource()
                defer { if scoped { root.stopAccessingSecurityScopedResource() } }
                return unsent.rescue(from: root) { file in
                    let values = try? file.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemDownloadingStatusKey])
                    // Here whole, and never sent: what only this iPhone has.
                    return values?.ubiquitousItemIsUploaded == false && values?.ubiquitousItemDownloadingStatus == .current
                }
            }
        }
        func removePlace() async {
            _ = await FilesDeadline.within(20, async: { try? await NSFileProviderManager.remove(FilesShared.domain) })
        }
        func addPlace() async throws { try await NSFileProviderManager.add(FilesShared.domain) }
        var space: URL? { (try? FilesShared.space()).map { URL(fileURLWithPath: $0) } }
    }
    nonisolated private static let log = Logger(subsystem: "org.example.zeyt", category: "files")
    /// Screens ask the phase every few seconds: one restart at a time.
    private var restarting = false

    /// «Отключить файлы на этом iPhone»: the place leaves the Files app, the extension's session ends, its keys here go. The
    /// files stay in the storage and on the person's other devices. The screen first shows what is only here (4.11).
    func disable() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        // The server takes this iPhone as removed now: a mark the extension writes for it is not a removal (FilesOwnEnd).
        FilesOwnEnd.began(.standard)
        ending = true
        defer { ending = false }
        await FilesPush.shared.disabled()
        FilesConnection.shared.release()
        try? await NSFileProviderManager.remove(FilesShared.domain)
        if let secret = FilesShared.refreshSecret(), let base = Self.apiBase { await Self.signOut(secret, base: base) }
        Self.forgetHere()
        FilesShared.setRemoved(nil)
        on = false
        removed = false
    }

    /// The extension says this iPhone is removed from the storage (FilesJoin.removed, FilesShared.wasRemoved): it erased
    /// its side at once. The app's side goes as at turning off, keeping nothing — the files of an earlier turn-on it kept
    /// too, the iPhone may be in a thief's hands — and the screen says what happened.
    func noticeRemoved() async {
        guard FilesShared.wasRemoved() else { return }
        // Ended here by the person (FilesOwnEnd): the extension's mark of it goes, nothing is said or erased.
        guard FilesOwnEnd.isRemoval(marked: true, defaults: .standard, keys: FilesShared.config() != nil, ending: ending) else {
            FilesShared.setRemoved(nil); return
        }
        if on || !removed {
            await FilesPush.shared.disabled()
            FilesConnection.shared.release()
            try? await NSFileProviderManager.remove(FilesShared.domain)
            Self.forgetHere()
            FilesUnsent.shared.forget()
        }
        on = false
        removed = true
    }

    /// An account's screens open (AppShell): «Файлы» set up here for another account — one the app lost without a sign-out
    /// on this screen, its session ended by the server — go before anything of them is shown or used.
    static func signedIn(account: String) {
        // A removal of another account's device is not this one's to show.
        if let removed = FilesShared.removedAccount(), removed != account { FilesShared.setRemoved(nil); shared.removed = false }
        guard let config = FilesShared.config() else { return }
        guard config.account != account else { Task { await rename() }; return }
        // At once, not on a later turn: the account's screens are being made now and read «Файлы» as they are.
        epoch += 1
        FilesConnection.shared.release()
        Task { try? await NSFileProviderManager.remove(FilesShared.domain) }
        forgetHere()
        shared.on = false
        FilesPresentation.forget()
    }

    /// A place turned on before keeps the name it was added with («Zeyt»): adding the domain again under the same
    /// identifier only gives it today's name («Zeyt Drive», FilesShared.name) — its files, state and permission stay.
    /// Only a place that is there: «Файлы» turned off are not turned on by this.
    private static func rename() async {
        guard let ours = (try? await NSFileProviderManager.domains())?.first(where: { $0.identifier == FilesShared.domain.identifier }),
              ours.displayName != FilesShared.domain.displayName else { return }
        try? await NSFileProviderManager.add(FilesShared.domain)
    }

    /// Signing out of Zeyt or a deleted account: the server ended the extension's session with the app's; the place in the
    /// Files app and the keys here go.
    nonisolated static func forget() {
        // Signing out ends the extension's session too: its mark of a removal then is not one (FilesOwnEnd).
        FilesOwnEnd.began(.standard)
        FilesShared.setRemoved(nil)
        Task { try? await NSFileProviderManager.remove(FilesShared.domain) }
        forgetHere()
        Task { @MainActor in
            epoch += 1
            FilesConnection.shared.release()
            shared.on = false; FilesPresentation.forget()
        }
    }
    /// Grows at every sign-out and change of account: a turn-on begun before it writes nothing after it (`enable`).
    private static var epoch = 0

    private nonisolated static func forgetHere() {
        FilesShared.clear()
        UserDefaults.standard.removeObject(forKey: FilesEarlier.markerKey)
        FilesBegin.paid(.standard)
        if let folder = try? FilesShared.space() { try? FileManager.default.removeItem(atPath: folder) }
        if let versions = FilesShared.versions() { try? FileManager.default.removeItem(at: versions) }
        // «Сохранить на iPhone» marks (FilesSystemBackend) are this iPhone's choice for this storage only.
        UserDefaults.standard.removeObject(forKey: "zeyt.files.kept.v1")
        FilesPush.keep(session: nil)
    }

    /// The mobile API root the app itself uses (AppSession.production): the extension refreshes its session there.
    private static var apiBase: String? {
        let origin = Bundle.main.object(forInfoDictionaryKey: "PairxAPIURL") as? String ?? Brand.api
        #if DEBUG
        let development = URLComponents(string: origin)?.host.map { ["127.0.0.1", "localhost", "::1"].contains($0) } ?? false
        #else
        let development = false
        #endif
        return AuthConfig.apiBase(origin, development: development)
    }

    /// A turn-on cut off by a sign-out: the session made for it ends, and nothing of it stays here.
    private static func abandon(_ secret: String, base: String) async {
        FilesPush.keep(session: nil)
        await signOut(secret, base: base)
    }

    /// Ends the extension's session (`/auth/logout` with its own secret).
    private static func signOut(_ secret: String, base: String) async {
        guard let url = URL(string: base + "/auth/logout") else { return }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["refresh_token": secret])
        _ = try? await URLSession.shared.data(for: request)
    }

    private static func random(_ count: Int) -> Data? {
        var bytes = Data(count: count)
        return bytes.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }) == errSecSuccess ? bytes : nil
    }

    private static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}
