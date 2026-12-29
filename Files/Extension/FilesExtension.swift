import FileProvider
import os
import Foundation
import UniformTypeIdentifiers

/// What the system still has to do.
final class Pending: NSObject, NSFileProviderEnumerationObserver {
    private var items: [NSFileProviderItem] = []
    private let done: (Pending, [NSFileProviderItem]) -> Void
    /// When it was asked: one the system never answers is given up after a while (FileProviderExtension.lookAtPending).
    let since = Date()

    init(done: @escaping (Pending, [NSFileProviderItem]) -> Void) { self.done = done }

    func didEnumerate(_ updated: [any NSFileProviderItemProtocol]) { items += updated }
    func finishEnumerating(upTo nextPage: NSFileProviderPage?) { done(self, items) }
    func finishEnumeratingWithError(_ error: Error) { done(self, items) }
}

/// Passes the requests of the system to the Rust provider. It can be killed at any moment: the system asks again.
final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension, NSFileProviderServicing {
    private let manager: NSFileProviderManager?
    let domain: NSFileProviderDomain
    /// The storage once this Mac is in it: until then the system's requests wait (the folder is empty, nothing is lost).
    private var drive: Drive? {
        driveLock.lock(); defer { driveLock.unlock() }
        return openedDrive
    }
    private var openedDrive: Drive?
    /// Not nil while this Mac waits to be let in: whether the recovery code can let it in (under `driveLock`).
    private var waiting: Bool?
    /// This device's state here is sealed with another key than the config's (an earlier turn-on left it): no try opens
    /// it, so none is made; the app sets it aside and turns «Файлы» on as for a new device (under `driveLock`).
    private var stale = false
    /// The server said this device is removed from the storage: what «Файлы» keep here is being erased (`erase`), once
    /// (under `driveLock`).
    private var erasing = false
    /// This instance let the storage go (`letGo`), or found «Файлы» turned on again while it erased: it serves and joins
    /// nothing more — the new turn-on has its own (under `driveLock`).
    private var gone = false
    /// The device this instance joined or opened the storage with (Config.deviceID; under `driveLock`): an erase or a
    /// letting go is of it only (FilesLeaving).
    private var device: String?
    private let driveLock = NSLock()
    private var lastAdmit = Date.distantPast
    private var lastEnding = Date.distantPast
    private let queue = DispatchQueue(label: "org.zeyt.mac.files.requests", attributes: .concurrent)
    private let background = DispatchQueue(label: "org.zeyt.mac.files.background")
    /// Opening a folder waits for this extension, so nothing else may wait for that.
    private let opening = OperationQueue()
    private var opened: Set<String> = []
    private var timer: DispatchSourceTimer?
    /// With the File Provider push on (FilesShared.pushOn), the engine asks the server at the latest this long after it
    /// last had nothing to do; a change here, the system asking or a push wakes it at once. Without push: every tick.
    private static let quietFor: TimeInterval = 300
    private var quietUntil = Date.distantPast
    /// When this extension last signalled the working set itself: what the system asks right after is that, not a push.
    private var signalled = Date.distantPast
    private var told: Data?
    private var pending: (Pending, any NSFileProviderPendingSetEnumerator)?
    private static let pendingFor: TimeInterval = 120
    private var looked = Date.distantPast
    /// Joining that has not come in yet (waiting to be let in, or failing): since when, and the next try (on `background`).
    /// A device let in by another one learns it only by asking, so it asks — but not every 2 s for days (`joinPause`).
    private var joiningSince: Date?
    private var nextJoin = Date.distantPast
    /// How long after a try that did not come in the next one is made, by how long joining has gone on: the first two
    /// minutes every tick (turning on, the person at the other device), then every 10 s, after ten minutes every 25 s — with
    /// the 2 s tick, a device let in comes in within half a minute. The screen's question, a push and the system asking
    /// try at once.
    static func joinPause(after elapsed: TimeInterval) -> TimeInterval {
        elapsed < 120 ? 0 : elapsed < 600 ? 10 : 25
    }
    /// The next tick tries to join (a screen asked, a push came, the system asked): from any thread.
    private func joinSoon() { background.async { [weak self] in self?.nextJoin = .distantPast } }

    /// How many times in a row an item was waiting.
    private var waited: [NSFileProviderItemIdentifier: Int] = [:]
    /// The system was told «no network» (`serverUnreachable`) for a request that met none: it waits until told the server
    /// answers again (`work`).
    private let unreachable = Mark()

    /// Files that a killed process had downloaded and not given to the system.
    private static var cleaned = false
    private static let prefix = "zeyt-files-"

    required init(domain: NSFileProviderDomain) {
        manager = NSFileProviderManager(for: domain)
        self.domain = domain
        super.init()
        service = makeService()
        background.async { [weak self] in
            self?.clean()
            self?.connect()
            self?.work()
        }
        let timer = DispatchSource.makeTimerSource(queue: background)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.connect()
            // A session written down when «Файлы» were let go for another account, not ended yet for lack of network:
            // tried again once a minute.
            if self.lastEnding < Date().addingTimeInterval(-60) {
                self.lastEnding = Date()
                Task { await FilesShared.finishEnding() }
            }
            if Date() >= self.quietUntil { self.work() }
            self.lookAtPending()
        }
        timer.resume()
        self.timer = timer
    }

    /// Zeyt's screens of «Файлы» ask the engine's state here (FilesServiceSource.swift). Made in `init`: a lazy one was
    /// made on the system's thread and read by `erase` and `letGo` on another.
    private var service: FilesServiceSource!

    private func makeService() -> FilesServiceSource {
        let made = FilesServiceSource { [weak self] in self?.drive }
        made.changed = { [weak self] in self?.manager?.signalEnumerator(for: .workingSet) { _ in } }
        #if os(macOS)
        // The items wait for the working set's news, where the system reads their new policy.
        made.kept = { [weak self] ids in self?.keptChanged(ids) }
        #endif
        made.join = { [weak self] in
            guard let self else { return FilesJoin(joined: false, waiting: false, code: false) }
            self.driveLock.lock(); defer { self.driveLock.unlock() }
            return FilesJoin(joined: self.openedDrive != nil, waiting: self.waiting != nil, code: self.waiting == true,
                             stale: self.stale ? true : nil, removed: FilesShared.wasRemoved() ? true : nil)
        }
        made.enter = { [weak self] code in self?.enter(code) ?? .failed }
        made.joinAsked = { [weak self] in self?.joinSoon() }
        made.foreign = { [weak self] in self?.letGo() }
        return made
    }

    func supportedServiceSources(for itemIdentifier: NSFileProviderItemIdentifier,
                                 completionHandler: @escaping ([NSFileProviderServiceSource]?, Error?) -> Void) -> Progress {
        completionHandler([service], nil)
        let progress = Progress(totalUnitCount: 1)
        progress.completedUnitCount = 1
        return progress
    }

    func invalidate() {
        timer?.cancel()
    }

    private func clean() {
        guard !Self.cleaned, let folder = try? manager?.temporaryDirectoryURL() else { return }
        Self.cleaned = true
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where file.lastPathComponent.hasPrefix(Self.prefix) {
            // Another one can have been made by a request since then.
            let made = (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if made < Date().addingTimeInterval(-60) { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Into the person's storage: the first Mac makes it, a later one waits until a Mac
    /// already in lets it in. Once in, every half minute this Mac lets in the person's other Macs that wait, and settles
    /// what a removal it did not make leaves: a Mac whose session ended in «Устройства» is removed with this Mac's
    /// signature, and the person key moves on when one is due.
    private func connect() {
        driveLock.lock(); let over = gone; driveLock.unlock()
        if over { return }
        if let drive {
            // Removed from the storage, whichever call heard it (a screen's question, a download, the two below): one way
            // out, `erase`. `settle` and `admitWaiting` say it as `DeviceRemoved`, which `try?` used to drop.
            if drive.removed() { return erase() }
            if lastAdmit < Date().addingTimeInterval(-30) {
                lastAdmit = Date()
                if Self.removed(by: { _ = try drive.admitWaiting() }) || Self.removed(by: { _ = try drive.settle() }) {
                    return erase()
                }
            }
            return
        }
        // Marked removed, and something of «Файлы» is still here: an erase cut off midway (the process killed) is
        // finished. The mark is written first and goes only when «Файлы» turn on again, before the new keys.
        if FilesShared.wasRemoved(), FilesShared.config() != nil || (try? FilesShared.space()).map({ FileManager.default.fileExists(atPath: $0) }) == true {
            erase()
            return
        }
        guard var config = FilesShared.config(), let folder = try? FilesShared.space() else { return }
        driveLock.lock(); device = config.deviceID; driveLock.unlock()
        // A leaving of a device turned off before (FilesShared.leftByChoice) is not this one's.
        if !FilesShared.leftByChoice() { FilesShared.setLeft(nil) }
        driveLock.lock(); let known = stale || erasing; driveLock.unlock()
        if known { return }
        // A wrong key is not a failure to try again (every 2 s, for ever): it is told apart from a busy database or the
        // disk, which are asked again on the next tick.
        switch driveKeyFit(folder: folder, storageKey: config.storageKey) {
        case .fits: break
        case .unknown:
            said("the state here cannot be told now (busy, the disk): asked again")
            return
        case .other:
            #if DEBUG
            Self.errors.error("the state here is sealed with another key: left to the app to set aside")
            #endif
            driveLock.lock(); stale = true; waiting = nil; driveLock.unlock()
            return
        }
        let credentials = FilesCredentials(accounts: config.accounts)
        let remote = DriveRemote(url: config.drive, account: config.account, accountKey: config.accountKey,
                                 deviceSeed: config.deviceSeed, deviceId: config.deviceID, storageKey: config.storageKey)
        if let seed = config.accountSeed {
            let now = Date()
            guard now >= nextJoin else { return }
            // A try that did not come in: the next one after a pause that grows with how long joining has gone on.
            func later() {
                let since = joiningSince ?? now
                joiningSince = since
                nextJoin = now.addingTimeInterval(Self.joinPause(after: now.timeIntervalSince(since)))
            }
            do {
                switch try driveJoin(folder: folder, remote: remote, accountSeed: seed, credentials: credentials) {
                case .in:
                    // In: the account key is not needed here any more.
                    config.accountSeed = nil
                    FilesShared.save(config)
                    joiningSince = nil; nextJoin = .distantPast
                case .waiting(let code):
                    driveLock.lock(); waiting = code; driveLock.unlock()
                    later()
                    return
                }
            } catch DriveError.DeviceRemoved {
                erase()
                return
            } catch {
                said("joining the storage failed: \(error)")
                later()
                return
            }
        }
        open(folder: folder, remote: remote, credentials: credentials)
    }

    /// Whether a call of the bridge says this device is removed from the storage; any other failure is tried again later.
    private static func removed(by call: () throws -> Void) -> Bool {
        do { try call() } catch DriveError.DeviceRemoved { return true } catch {}
        return false
    }

    /// Why the last tick did not come in, said once while it stays the same (a tick is every 2 s): a stop that used to be
    /// silent shows in the journal (Docs' «Файлы не готовы», 13.12).
    private var lastSaid: String?
    private func said(_ why: String?) {
        guard why != lastSaid else { return }
        lastSaid = why
        #if DEBUG
        if let why { Self.errors.error("not in yet: \(why, privacy: .public)") }
        #endif
    }

    private func open(folder: String, remote: DriveRemote, credentials: FilesCredentials) {
        let opened: Drive
        do {
            opened = try Drive.openRemote(folder: folder, remote: remote, credentials: credentials)
        } catch DriveError.DeviceRemoved {
            erase()
            return
        } catch {
            said("opening the storage failed: \(error)")
            return
        }
        said(nil)
        driveLock.lock(); openedDrive = opened; waiting = nil; driveLock.unlock()
        // What was turned away while the storage was not open (`enumerator`) is asked for again now.
        manager?.signalErrorResolved(NSFileProviderError(.serverUnreachable)) { _ in }
        manager?.signalEnumerator(for: .workingSet) { _ in }
    }

    /// The server says this device is removed from the storage (`device_removed`: another device of the person removed
    /// it, or its session ended). As for another account (№26), but at once and keeping
    /// nothing: the device may be in a thief's hands. The engine is let go; the config, the session, the gate's secret
    /// and the device's keys leave the keychain; the extension's state goes (`driveWipe`), what never reached the storage
    /// with it; the domain goes with its local copies, nothing preserved. Only the fact stays (FilesShared.wasRemoved),
    /// for the app and Zeyt Docs to say so; the person's other devices change the keys.
    /// The device left by the person's choice (FilesShared.leftByChoice): the storage is only let go.
    private func erase() {
        if FilesShared.leftByChoice() { return letGo() }
        driveLock.lock()
        let already = erasing || gone
        erasing = true; openedDrive = nil; waiting = nil
        driveLock.unlock()
        guard !already else { return }
        // What is erased, read before the removal's mark is written: the app shows «Включить снова» as soon as the mark
        // is there, and a turn-on meanwhile is not this erase's to end, clear, wipe or remove.
        driveLock.lock(); let mine = device; driveLock.unlock()
        let leaving = FilesLeaving.begin(removal: true, of: mine)
        service.close()
        background.async { [self] in
            #if DEBUG
            Self.errors.error("this device is removed from the storage: what Files keep here is erased")
            #endif
            // The system's requests on their way hold the engine: they end first (the server refuses them now), so the
            // wipe does not erase a database still written to. Not for ever: a wipe cut short is finished by `connect`.
            let drained = DispatchSemaphore(value: 0)
            queue.async(flags: .barrier) { drained.signal() }
            _ = drained.wait(timeout: .now() + 30)
            joiningSince = nil; nextJoin = .distantPast
            // The session at the server ends too, if it has not (written down first, sent when it can be): the one this
            // erase began with, whatever the keychain holds now.
            leaving?.endSession()
            guard let leaving, leaving.still() else { return superseded() }
            FilesShared.clear()
            Self.forgetMemory()
            guard leaving.still() else { return superseded() }
            if let folder = try? FilesShared.space(), !driveWipe(folder: folder) {
                #if DEBUG
                Self.errors.error("the state of Files here is not all erased")
                #endif
            }
            // Done: the next start finds nothing to finish; the mark stays for the app and Docs.
            driveLock.lock(); erasing = false; driveLock.unlock()
            guard leaving.still() else { return superseded() }
            #if os(macOS)
            NSFileProviderManager.remove(domain, mode: .removeAll) { _, _ in }
            #else
            NSFileProviderManager.remove(domain) { _ in }
            #endif
        }
    }

    /// «Файлы» were turned on again while this instance erased them: the rest is not done, and it serves and joins nothing
    /// more (the new turn-on's instance does).
    private func superseded() {
        #if DEBUG
        Self.errors.error("Files were turned on again meanwhile: the rest is left to the new turn-on")
        #endif
        driveLock.lock(); gone = true; erasing = false; driveLock.unlock()
    }

    #if os(macOS)
    /// «Доступно без сети» of these items changed (the app's switch or Finder's action): the working set tells the system
    /// their policy, and what became kept is asked for at once — the policy downloads eagerly only what changes after,
    /// and a folder's files one by one (the system does not download a folder deep).
    func keptChanged(_ ids: [String]) {
        KeptItems.shared.reload(changed: ids)
        manager?.signalEnumerator(for: .workingSet) { _ in }
        let kept = ids.filter { KeptItems.shared.contains($0) }
        guard !kept.isEmpty else { return }
        background.async { [weak self] in
            guard let self, let drive = self.drive, let manager = self.manager else { return }
            var files: [String] = [], folders = kept, asked = 0
            while let folder = folders.popLast(), asked < 10_000 {
                guard let item = try? drive.item(of: folder) else { continue }
                if item.size != nil { files.append(folder); continue }
                var after: String?
                repeat {
                    guard let page = try? drive.page(folder: folder, after: after) else { break }
                    for child in page.items { if child.size != nil { files.append(child.id) } else { folders.append(child.id) } }
                    after = page.next
                    asked += 1
                } while after != nil && asked < 10_000
            }
            for id in files.prefix(10_000) {
                manager.requestDownloadForItem(withIdentifier: systemId(id), requestedRange: NSRange(location: NSNotFound, length: 0)) { _ in }
            }
        }
    }
    #endif

    /// Zeyt's app is signed in to another account than this storage's (FilesGate), or this device left the storage by the
    /// person's choice (`erase`): nothing more of the storage is served or sent, as at signing out — the engine is let go,
    /// the session's secret, the config and the gate's secret leave the keychain, and the domain goes (the app, told
    /// «не ваш том» or turning «Файлы» off, does the same from its side and removes the folder). Once; never a turn-on
    /// made since (FilesLeaving).
    private func letGo() {
        driveLock.lock()
        let already = gone, mine = device
        gone = true; openedDrive = nil; waiting = nil
        driveLock.unlock()
        guard !already else { return }
        let leaving = FilesLeaving.begin(removal: false, of: mine)
        service.close()
        background.async { [self] in
            joiningSince = nil; nextJoin = .distantPast
            // The session at the server ends too (written down first, sent when it can be); the rest goes at once.
            leaving?.endSession()
            guard let leaving, leaving.still() else { return }
            FilesShared.clear()
            Self.forgetMemory()
            NSFileProviderManager.remove(domain) { _ in }
        }
    }

    /// What this process read of the storage's files that clear() took from the disk: never shown to the next account.
    private static func forgetMemory() {
        TrashList.shared.forget()
        #if os(macOS)
        KeptItems.shared.forget()
        #endif
    }

    /// The recovery code typed on Zeyt's screen for a waiting Mac (way 2). In the same queue as joining, so
    /// the two never race.
    private func enter(_ code: String) -> FilesCodeAnswer {
        background.sync {
            guard drive == nil else { return .joined }
            driveLock.lock(); let over = gone || erasing; driveLock.unlock()
            if over { return .failed }
            guard var config = FilesShared.config(), let seed = config.accountSeed, let folder = try? FilesShared.space() else { return .failed }
            let credentials = FilesCredentials(accounts: config.accounts)
            let remote = DriveRemote(url: config.drive, account: config.account, accountKey: config.accountKey,
                                     deviceSeed: config.deviceSeed, deviceId: config.deviceID, storageKey: config.storageKey)
            let answer: DriveByCode
            do {
                answer = try driveJoinWithCode(folder: folder, remote: remote, accountSeed: seed, code: code, credentials: credentials)
            } catch DriveError.DeviceRemoved {
                // As at joining (`connect`): erased; the screen learns it from `join` (FilesJoin.removed).
                erase()
                return .failed
            } catch {
                return .failed
            }
            switch answer {
            case .in:
                config.accountSeed = nil
                FilesShared.save(config)
                open(folder: folder, remote: remote, credentials: credentials)
                return drive == nil ? .failed : .joined
            case .wrong: return .wrong
            case .tooMany: return .tooMany
            case .noCopy: return .noCopy
            }
        }
    }

    // What nobody asks for: checks, repairs, news and the answers of a person.

    /// Something to do now: a change here, the system asking for news (also after a File Provider push).
    func nudge() {
        background.async { [weak self] in
            self?.quietUntil = .distantPast
            // Not in yet: a push or the system asking may say that another device let this one in.
            self?.nextJoin = .distantPast
        }
    }

    /// The system asked for news: a push, unless it is the answer to this extension's own signal.
    private func asked() {
        background.async { [weak self] in
            guard let self, Date().timeIntervalSince(self.signalled) > 3 else { return }
            self.quietUntil = .distantPast
            self.nextJoin = .distantPast
        }
    }

    /// After the engine had nothing left to do: with push on and nothing on its way, ask the server again only later.
    private func rest(busy: Bool) {
        guard FilesShared.pushOn(), !busy, !unreachable.isSet, let status = try? drive?.status(), !status.sending, status.asked == 0,
              status.checking == 0, status.unreachableSince == nil else {
            quietUntil = .distantPast
            return
        }
        quietUntil = Date().addingTimeInterval(Self.quietFor)
    }

    private func work() {
        guard let drive, let manager else { return }
        quietUntil = .distantPast
        for _ in 0..<1000 {
            let work: DriveWork
            do {
                work = try drive.work()
            } catch {
                // Removed from the storage: not a failure to try again, everything here goes.
                if case DriveError.DeviceRemoved = error { erase() } else if drive.removed() { erase() }
                return
            }
            if told != work.anchor {
                told = work.anchor
                signalled = Date()
                manager.signalEnumerator(for: .workingSet) { _ in }
            }
            let reach = driveReach()
            // The service refused the token this process holds (401): the next request refreshes it, not the same token
            // until it runs out (Credentials.swift).
            if reach == .signedOut { FilesCredentials.State.process.tokenRefused() }
            // A person answered (`Held`), or the server answers again after «no network»: what waits is asked again.
            if work.answered || (reach == .reached && unreachable.take()) {
                manager.signalErrorResolved(NSFileProviderError(.serverUnreachable)) { _ in }
            }
            for id in work.wanted {
                manager.requestModification(of: .contents, forItemWithIdentifier: systemId(id)) { error in
                    // The system does not have it either.
                    if (error as? CocoaError)?.code == .ubiquitousFileUnavailable { try? drive.notHere(of: id) }
                }
            }
            if !work.more {
                rest(busy: !work.wanted.isEmpty || work.answered)
                return
            }
        }
    }

    func pendingItemsDidChange(completionHandler: @escaping () -> Void) {
        nudge()
        background.async { [weak self] in
            self?.drive?.note(text: "pending items have changed")
            self?.lookAtPending()
        }
        completionHandler()
    }

    /// A change can wait forever with no error. Two such cases are known, and nobody else will notice them:
    /// - somebody has moved the file into a folder that is not listed on this Mac, for example one that came back
    ///   because its deletion was rejected. The system goes on when this folder is opened;
    /// - a file was moved here and soon deleted with its new folder, and its deletion is never sent. This was seen twice,
    ///   only after forced stops. The system goes on when this item comes in the news again;
    /// - the place of an item is taken by something with the same name that is only here, for example when somebody has
    ///   put a file in the place of a folder in which the person works. The system could not place the item, and did
    ///   not send what was here either. This was seen twice, also after forced stops. The system went on at once when
    ///   the item got another name, so here it has one until it is placed.
    private func lookAtPending(after pause: TimeInterval = 5) {
        // A list the system never finished would stop these looks for the life of the process: given up after two
        // minutes, its late answer ignored.
        if let asked = pending?.0, asked.since.timeIntervalSinceNow < -Self.pendingFor { pending = nil }
        guard let manager, pending == nil, looked.timeIntervalSinceNow < -pause else { return }
        looked = Date()
        let observer = Pending { [weak self] observer, items in
            self?.background.async {
                guard let self, self.pending?.0 === observer else { return }
                self.pending = nil
                self.giveNamesBack(items)
                // Those without a name are nowhere any more: neither here nor on the server.
                self.help(items.filter {
                    $0.isUploaded == false && ($0.uploadingError ?? nil) == nil && !$0.filename.isEmpty
                })
            }
        }
        let enumerator = manager.enumeratorForPendingItems()
        pending = (observer, enumerator)
        enumerator.enumerateItems(for: observer, startingAt: NSFileProviderPage(Data()))
    }

    private func help(_ waiting: [NSFileProviderItem]) {
        let before = waited
        waited = [:]
        for item in waiting { waited[item.itemIdentifier] = (before[item.itemIdentifier] ?? 0) + 1 }
        guard let longest = waited.values.max() else { return }
        func code(_ item: NSFileProviderItem) -> String {
            ((item.downloadingError ?? nil) as NSError?).map { ", \($0.domain) \($0.code)" } ?? ""
        }
        let list = waiting.map { "\($0.itemIdentifier.rawValue) \(waited[$0.itemIdentifier] ?? 0)\(code($0))" }
        drive?.note(text: "waiting: \(list)")
        for item in waiting { open(foldersAbove(item)) }
        // The iPhone has no download on request: the next coordinated reading asks again (Files).
        #if os(macOS)
        for item in waiting where [2, 4].contains(waited[item.itemIdentifier]) {
            guard let error = (item.downloadingError ?? nil) as NSError?, error.domain == NSCocoaErrorDomain,
                  error.code == NSFileWriteFileExistsError else { continue }
            let id = item.itemIdentifier
            let all = NSRange(location: NSNotFound, length: 0)
            Task { [manager, drive] in
                do {
                    try await manager?.requestDownloadForItem(withIdentifier: id, requestedRange: all)
                    drive?.note(text: "download of \(id.rawValue): asked")
                } catch { drive?.note(text: "download of \(id.rawValue): \((error as NSError).domain) \((error as NSError).code)") }
            }
        }
        #endif
        for item in waiting where waited[item.itemIdentifier] == 3 {
            let id = item.itemIdentifier.rawValue
            if item.isDownloaded == false { try? drive?.aside(of: id, aside: true) } else { try? drive?.announce(of: id) }
        }
        if longest == 3 { work() }
        // The system stops an extension that has nothing to do, so there is no time to wait for the timer.
        if longest < 4 { background.asyncAfter(deadline: .now() + 2) { [weak self] in self?.lookAtPending(after: 1) } }
    }

    /// The list of what is pending can be cut short, and then it does not say what is placed.
    private func giveNamesBack(_ items: [NSFileProviderItem]) {
        guard items.count < 100 else { return }
        let pending = Set(items.map(\.itemIdentifier.rawValue))
        for id in drive?.allAside() ?? [] where !pending.contains(id) { try? drive?.aside(of: id, aside: false) }
    }

    /// Where the item is on the server, from the top. The system knows a folder only after the one above it is listed.
    private func foldersAbove(_ item: NSFileProviderItem) -> [String] {
        var folders: [String] = []
        var id = driveId(item.parentItemIdentifier)
        while id != driveRoot(), !folders.contains(id), let folder = try? drive?.item(of: id) {
            folders.insert(id, at: 0)
            id = folder.parent
        }
        return folders
    }

    private func open(_ folders: [String]) {
        guard let last = folders.last, opened.insert(last).inserted else { return }
        openNext(folders[...], last)
    }

    private func openNext(_ folders: ArraySlice<String>, _ last: String) {
        guard let folder = folders.first else { return ended(last, "done") }
        manager?.getUserVisibleURL(for: systemId(folder)) { [self] url, error in
            guard let url else { return ended(last, "\(folder) has no URL, \(error.map { ($0 as NSError).code } ?? 0)") }
            let allowed = url.startAccessingSecurityScopedResource()
            // Only a coordinated reading makes the system list the folder: the extension itself may not do that.
            NSFileCoordinator().coordinate(with: [.readingIntent(with: url)], queue: opening) { [self] error in
                if allowed { url.stopAccessingSecurityScopedResource() }
                if let error = error as NSError? { return ended(last, "\(folder): \(error.domain) \(error.code)") }
                openNext(folders.dropFirst(), last)
            }
        }
    }

    private func ended(_ folder: String, _ text: String) {
        drive?.note(text: "open \(folder): \(text)")
        background.async { [weak self] in self?.opened.remove(folder) }
    }

    /// Only errors of two domains are allowed. Those that make the system wait until it is told are used only when
    /// there is somebody to tell it.
    private func system(_ error: Error, deleting id: String? = nil) -> Error {
        // Not in the storage yet (`run`): «no network for now», as it is; the system asks again once `open` resolves it.
        if let error = error as? NSFileProviderError, error.code == .serverUnreachable, drive == nil { return error }
        // Final: the system does not try it again until the item changes on the disk.
        if let error = error as? NSFileProviderError, error.code == .cannotSynchronize { return error }
        let again = NSError(domain: NSCocoaErrorDomain, code: NSXPCConnectionReplyInvalid, userInfo: [NSUnderlyingErrorKey: error])
        guard let error = error as? DriveError else { return again }
        switch error {
        case .Again(let why) where why == "Net":
            // No answer from the service: «no network» as the system shows it, not «Ошибка» under the file; asked again
            // once the server answers (`work`).
            unreachable.set()
            return NSFileProviderError(.serverUnreachable)
        case .Again: return again
        case .Full: return CocoaError(.fileWriteOutOfSpace)
        case .NoSuchItem(let id): return NSError.fileProviderErrorForNonExistentItem(withIdentifier: systemId(id))
        case .Rejected:
            // The system brings back exactly this item.
            guard let id, let item = try? drive?.item(of: id) else { return again }
            return NSError.fileProviderErrorForRejectedDeletion(of: Item(item))
        case .NotEmpty: return NSFileProviderError(.directoryNotEmpty)
        case .Held: return NSFileProviderError(.serverUnreachable)
        case .Expired: return NSFileProviderError(.syncAnchorExpired)
        case .DeviceRemoved:
            // Removed from the storage: everything here goes, the domain with it.
            erase()
            return NSFileProviderError(.notAuthenticated)
        }
    }

    /// A change of the Trash that cannot be made (a rename in it, a second move into it): `featureUnsupported` went out as
    /// «try again» (`system`), and the system tried it again and again in vain.
    private static let cannot = NSFileProviderError(.cannotSynchronize)

    private func run(_ request: @escaping (Drive) throws -> Void, failed: @escaping (Error) -> Void) -> Progress {
        let progress = Progress(totalUnitCount: 1)
        queue.async { [self] in
            do {
                // Not in the storage yet: «no network for now», asked again at once when `open` says it is resolved.
                // «Try again» (`again`) showed «Ошибка» under a file put in right after the storage was added.
                guard let drive else { throw NSFileProviderError(.serverUnreachable) }
                try request(drive)
            } catch {
                failed(error)
            }
            #if DEBUG
            Self.journal(drive)
            #endif
            progress.completedUnitCount = 1
            background.async { [weak self] in self?.work() }
        }
        return progress
    }

    #if DEBUG
    /// The journal of errors of a Debug build: failed and refused requests with their
    /// item ids and codes, the provider's reasons and the server's codes — no names, paths or keys, so the lines are public
    /// in the system's log: `log stream --predicate 'subsystem == "org.zeyt.mac.files"'`.
    private static let errors = Logger(subsystem: "org.zeyt.mac.files", category: "errors")

    /// The first bytes of a version, for the journal.
    private static func hex(_ data: Data) -> String { data.prefix(6).map { String(format: "%02x", $0) }.joined() }

    private static func journal(_ drive: Drive?) {
        for line in drive?.diagnostics() ?? [] {
            errors.log("\(line, privacy: .public)")
        }
    }
    #endif

    private func place(_ version: NSFileProviderItemVersion) -> Data {
        guard version.metadataVersion != NSFileProviderItemVersion.beforeFirstSyncComponent else { return Data("new".utf8) }
        // Without the part that Item.itemVersion adds after it: 8 bytes of fields, on the Mac one more of «kept». A place is
        // longer than 32 bytes once the item came back from the bin (it counts the returns), so the end is cut, not the start.
        #if os(macOS)
        let added = 9
        #else
        let added = 8
        #endif
        let metadata = version.metadataVersion
        return metadata.count > added ? Data(metadata.dropLast(added)) : metadata
    }

    private func content(_ version: NSFileProviderItemVersion) -> Data {
        version.contentVersion == NSFileProviderItemVersion.beforeFirstSyncComponent ? Data("new".utf8) : version.contentVersion
    }

    // Requests.

    func item(
        for identifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void
    ) -> Progress {
        // The top needs nothing of the storage: the Files app shows the place at once, also before it is in.
        if identifier == .rootContainer {
            completionHandler(Root(), nil)
            let progress = Progress(totalUnitCount: 1)
            progress.completedUnitCount = 1
            return progress
        }
        return run { drive in
            if identifier == .trashContainer {
                completionHandler(nil, NSError.fileProviderErrorForNonExistentItem(withIdentifier: identifier))
            } else if let trashed = TrashList.shared.entry(identifier.rawValue) {
                completionHandler(TrashItem(trashed), nil)
            } else {
                completionHandler(Item(try drive.item(of: identifier.rawValue)), nil)
            }
        } failed: { [self] in
            completionHandler(nil, system($0))
        }
    }

    func fetchContents(
        for itemIdentifier: NSFileProviderItemIdentifier,
        version requestedVersion: NSFileProviderItemVersion?,
        request: NSFileProviderRequest,
        completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void
    ) -> Progress {
        // A change here, or a file wanted: the engine works at once, push or not.
        nudge()
        return run { [self] drive in
            guard let manager else { throw CocoaError(.fileNoSuchFile) }
            let url = try manager.temporaryDirectoryURL().appendingPathComponent(Self.prefix + UUID().uuidString)
            let item: DriveItem
            do {
                item = try drive.fetch(of: itemIdentifier.rawValue, to: url.path)
            } catch {
                // What a failed download wrote goes now: `clean` looks only once a process, and a long-lived one filled
                // the disk with failed tries of a large file.
                try? FileManager.default.removeItem(at: url)
                throw error
            }
            completionHandler(url, Item(item), nil)
        } failed: { [self] in
            completionHandler(nil, nil, system($0))
        }
    }

    func createItem(
        basedOn itemTemplate: NSFileProviderItem,
        fields: NSFileProviderItemFields,
        contents url: URL?,
        options: NSFileProviderCreateItemOptions = [],
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
    ) -> Progress {
        // A change here, or a file wanted: the engine works at once, push or not.
        nudge()
        #if DEBUG
        // The system's own identifier of the new item (no name), when it asks and what it is told: a creation done on the
        // server whose answer a stop lost shows as «asked» without «answered».
        let asked = itemTemplate.itemIdentifier.rawValue
        Self.errors.log("create asked \(asked, privacy: .public)\(options.contains(.mayAlreadyExist) ? " may exist" : "", privacy: .public)")
        #endif
        return run { drive in
            let type = itemTemplate.contentType ?? .data
            let folder = type.conforms(to: .directory)
            guard !type.conforms(to: .symbolicLink), !type.conforms(to: .package),
                  itemTemplate.parentItemIdentifier != .trashContainer else {
                // Links and packages are not synchronized in the prototype, and stay on this Mac. The system gives a
                // package as one item, and its content is a folder. The product needs packages: many documents are.
                throw NSFileProviderError(.excludedFromSync)
            }
            // A «.zdoc» / «.zsheet» made by the system as a file — a copy of a shortcut (a conflict's or a bounce's «Plan 2»,
            // a duplicate): the shortcut it copies when that is this volume's node, so the system merges the copy into it
            // and removes it from disk; any other stays on this device, off the storage — never uploaded as a mute file
            // that opens nothing (stand 13), as Google Drive does not take a .gdoc as a file.
            if !folder, ["zdoc", "zsheet"].contains((itemTemplate.filename as NSString).pathExtension.lowercased()) {
                #if DEBUG
                Self.errors.log("create asked \(asked, privacy: .public): a shortcut's copy")
                #endif
                // The bridge refuses such a file too (Drive.create, 88bd78399): this is where it is told apart.
                guard let url, let same = try drive.docCopy(parent: driveId(itemTemplate.parentItemIdentifier), contents: url.path) else {
                    throw NSFileProviderError(.excludedFromSync)
                }
                // The existing identifier: the system keeps one item, named and filled as the shortcut is (its bytes
                // fetched again, whatever the copy held).
                completionHandler(Item(same), [], true, nil)
                return
            }
            let done = try drive.create(new: DriveNew(
                key: itemTemplate.itemIdentifier.rawValue,
                parent: driveId(itemTemplate.parentItemIdentifier),
                name: itemTemplate.filename,
                folder: folder,
                contents: url?.path,
                attributes: Field.read(itemTemplate, fields, known: [:]),
                mayExist: options.contains(.mayAlreadyExist),
                conflict: options.contains(.deletionConflicted)
            ))
            #if DEBUG
            Self.errors.log("create answered \(asked, privacy: .public): \(done.item?.id ?? "no item", privacy: .public)")
            #endif
            completionHandler(done.item.map(Item.init), [], done.fetch, nil)
        } failed: { [self] in
            let error = ($0 as? NSFileProviderError) ?? system($0)
            #if DEBUG
            Self.errors.log("create answered \(asked, privacy: .public): \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
            #endif
            completionHandler(nil, [], false, error)
        }
    }

    func modifyItem(
        _ item: NSFileProviderItem,
        baseVersion version: NSFileProviderItemVersion,
        changedFields: NSFileProviderItemFields,
        contents newContents: URL?,
        options: NSFileProviderModifyItemOptions = [],
        request: NSFileProviderRequest,
        completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void
    ) -> Progress {
        // A change here, or a file wanted: the engine works at once, push or not.
        nudge()
        return run { [self] drive in
            if item.itemIdentifier == .rootContainer {
                completionHandler(Root(), [], false, nil)
                return
            }
            let id = item.itemIdentifier.rawValue
            // Into the Trash (FilesTrash.swift): removed as a deletion is, into the storage's bin for 30 days.
            if item.parentItemIdentifier == .trashContainer {
                guard changedFields.contains(.parentItemIdentifier), !TrashList.shared.contains(id) else {
                    throw Self.cannot
                }
                let current = try drive.item(of: id)
                #if DEBUG
                let asked = Self.hex(place(version)), now = Self.hex(current.placeVersion)
                Self.errors.log("trash asked \(id, privacy: .public): place \(asked, privacy: .public) now \(now, privacy: .public)")
                #endif
                try drive.delete(of: id, baseContent: content(version), basePlace: place(version), recursive: true)
                let entry = TrashList.Entry(id: id, parent: current.parent, name: current.name, folder: current.size == nil,
                                            size: current.size, at: Date())
                TrashList.shared.put(entry)
                completionHandler(TrashItem(entry), [], false, nil)
                return
            }
            // Out of the Trash («Вернуть», or a drag): the removal comes back whole under the same ids.
            if let trashed = TrashList.shared.entry(id) {
                guard changedFields.contains(.parentItemIdentifier) else { throw Self.cannot }
                // Not taken by the server yet (the deletion waits in the queue): the system asks again later.
                let removal = try drive.trashed(ids: [id]).first
                #if DEBUG
                Self.errors.log("put back asked \(id, privacy: .public): removal \(removal.map { String($0.seq) } ?? "not yet", privacy: .public)")
                #endif
                guard let removal else { throw NSFileProviderError(.serverUnreachable) }
                _ = try drive.restoreTrashed(of: id, seq: removal.seq, into: driveId(item.parentItemIdentifier))
                TrashList.shared.remove(id)
                #if DEBUG
                let back = (try? drive.item(of: id)).map { Self.hex($0.placeVersion) } ?? "none"
                Self.errors.log("put back \(id, privacy: .public): place \(back, privacy: .public)")
                #endif
                // The engine reads it back with the working set; until then it is where the system put it.
                completionHandler((try? drive.item(of: id)).map(Item.init) ?? TrashItem(trashed, parent: item.parentItemIdentifier),
                                  [], false, nil)
                // The working set tells it again as it is now: the system keeps the Trash's version otherwise.
                manager?.signalEnumerator(for: .workingSet) { _ in }
                return
            }
            // Without the content there is nothing that could be called saved.
            guard !changedFields.contains(.contents) || newContents != nil else { throw CocoaError(.fileNoSuchFile) }
            let known = changedFields.contains(.extendedAttributes) ? (try? drive.item(of: id).attributes) ?? [:] : [:]
            let done = try drive.modify(of: id, edit: DriveEdit(
                baseContent: content(version),
                basePlace: place(version),
                contents: changedFields.contains(.contents) ? newContents?.path : nil,
                moved: changedFields.contains(.parentItemIdentifier),
                renamed: changedFields.contains(.filename),
                parent: driveId(item.parentItemIdentifier),
                name: item.filename,
                attributes: Field.read(item, changedFields, known: known)
            ))
            completionHandler(done.item.map(Item.init), [], done.fetch, nil)
        } failed: { [self] in
            completionHandler(nil, [], false, system($0))
        }
    }

    func deleteItem(
        identifier: NSFileProviderItemIdentifier,
        baseVersion version: NSFileProviderItemVersion,
        options: NSFileProviderDeleteItemOptions = [],
        request: NSFileProviderRequest,
        completionHandler: @escaping (Error?) -> Void
    ) -> Progress {
        // A change here, or a file wanted: the engine works at once, push or not.
        nudge()
        #if DEBUG
        // When the system asks and what it is told, at once: a stop between the two shows.
        Self.errors.log("delete asked \(identifier.rawValue, privacy: .public)")
        #endif
        return run { [self] drive in
            // Emptied from the Trash: it leaves the Trash only, the bin keeps it its 30 days.
            if TrashList.shared.contains(identifier.rawValue) {
                #if DEBUG
                Self.errors.log("emptied from the Trash \(identifier.rawValue, privacy: .public): kept in the bin")
                #endif
                TrashList.shared.remove(identifier.rawValue)
                completionHandler(nil)
                return
            }
            try drive.delete(
                of: identifier.rawValue,
                baseContent: content(version),
                basePlace: place(version),
                recursive: options.contains(.recursive)
            )
            #if DEBUG
            Self.errors.log("delete answered \(identifier.rawValue, privacy: .public): done")
            #endif
            completionHandler(nil)
        } failed: { [self] in
            let error = system($0, deleting: identifier.rawValue)
            #if DEBUG
            let code = (error as NSError).domain + " " + String((error as NSError).code)
            Self.errors.log("delete answered \(identifier.rawValue, privacy: .public): \(code, privacy: .public)")
            #endif
            completionHandler(error)
        }
    }

    func enumerator(
        for containerItemIdentifier: NSFileProviderItemIdentifier,
        request: NSFileProviderRequest
    ) throws -> NSFileProviderEnumerator {
        // Not in the storage yet (joining, waiting to be let in): «no network for now», which the system shows softly and
        // asks again once `open` says it is resolved. `featureUnsupported` was final: the Files app showed an error on the
        // first look and stayed so until the person reloaded (iPhone).
        guard drive != nil else {
            // The system asks (the Files app opened, a push): a device waiting to be let in asks the server at once.
            joinSoon()
            throw NSFileProviderError(.serverUnreachable)
        }
        // The engine as it is at each question, not as it was when the system asked for the enumerator: once the storage
        // is let go or erased, an enumerator the system still holds serves nothing of it.
        let current = { [weak self] in self?.drive }
        if containerItemIdentifier == .trashContainer { return TrashEnumerator(drive: current, queue: queue) }
        let all = containerItemIdentifier == .workingSet
        return Enumerator(drive: current, folder: all ? nil : driveId(containerItemIdentifier), queue: queue, asked: { [weak self] in self?.asked() }) { [self] in system($0) }
    }
}

/// The working set is everything, with changes. A folder is only a list: what the system has seen is known from the
/// anchors of the working set, so nothing else may give them.
final class Enumerator: NSObject, NSFileProviderEnumerator {
    private let drive: () -> Drive?
    private let folder: String?
    private let queue: DispatchQueue
    private let system: (Error) -> Error
    /// The system asks for the working set's news (FilesExtension.asked): maybe after a push.
    private let asked: () -> Void

    init(drive: @escaping () -> Drive?, folder: String?, queue: DispatchQueue, asked: @escaping () -> Void = {},
         system: @escaping (Error) -> Error) {
        (self.drive, self.folder, self.queue, self.asked, self.system) = (drive, folder, queue, asked, system)
    }

    func invalidate() {}

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        let first = page.rawValue == NSFileProviderPage.initialPageSortedByName as Data
            || page.rawValue == NSFileProviderPage.initialPageSortedByDate as Data
        let after = first ? nil : String(data: page.rawValue, encoding: .utf8)
        queue.async { [self] in
            guard let drive = drive() else {
                observer.finishEnumeratingWithError(NSFileProviderError(.serverUnreachable))
                return
            }
            do {
                let page = try drive.page(folder: folder, after: after)
                var items: [NSFileProviderItem] = page.items.map(Item.init)
                // The working set holds the Trash too (FilesTrash.swift), after everything else.
                if folder == nil, page.next == nil { items += TrashList.shared.all().map { TrashItem($0) } }
                observer.didEnumerate(items)
                observer.finishEnumerating(upTo: page.next.map { NSFileProviderPage(Data($0.utf8)) })
            } catch {
                observer.finishEnumeratingWithError(system(error))
            }
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        guard folder == nil else {
            observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
            return
        }
        asked()
        queue.async { [self] in
            guard let drive = drive() else {
                observer.finishEnumeratingWithError(NSFileProviderError(.serverUnreachable))
                return
            }
            // A short name whose anchor is no longer kept: the system enumerates the working set again.
            guard let full = Anchors.full(anchor) else {
                observer.finishEnumeratingWithError(NSFileProviderError(.syncAnchorExpired))
                return
            }
            do {
                let news = try drive.news(anchor: full)
                var updated: [NSFileProviderItem] = news.updated.map(Item.init)
                // The Trash (FilesTrash.swift): what this device put there is removed in the storage, but stays in the
                // Trash; one back in the storage leaves the Trash; one no longer in the bin goes.
                let trash = TrashList.shared
                trash.refresh(drive)
                for item in news.updated where trash.contains(item.id) { trash.remove(item.id) }
                var deleted = news.deleted.filter { !trash.contains($0) }
                updated += news.deleted.compactMap { trash.entry($0) }.map { TrashItem($0) }
                deleted += trash.takeDropped()
                #if os(macOS)
                // Kept or no longer kept since (FilesShared.kept): their policy is in the item, so the system reads them.
                let known = Set(news.updated.map(\.id)).union(news.deleted)
                for id in KeptItems.shared.takeChanged() where !known.contains(id) {
                    if let item = try? drive.item(of: id) { updated.append(Item(item)) }
                }
                #endif
                if !updated.isEmpty { observer.didUpdate(updated) }
                if !deleted.isEmpty { observer.didDeleteItems(withIdentifiers: deleted.map(systemId)) }
                observer.finishEnumeratingChanges(upTo: Anchors.short(news.anchor), moreComing: false)
            } catch {
                observer.finishEnumeratingWithError(system(error))
            }
        }
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        guard folder == nil else {
            completionHandler(nil)
            return
        }
        queue.async { [self] in
            completionHandler((try? drive()?.anchor()).map(Anchors.short))
        }
    }
}

/// A mark set from any thread and taken once.
final class Mark: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
    /// Whether it was set; it is not any more.
    func take() -> Bool {
        lock.lock(); defer { lock.unlock() }
        defer { value = false }
        return value
    }
}
