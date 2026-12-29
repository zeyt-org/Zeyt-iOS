import FileProvider
import Foundation

/// «Файлы» on this iPhone for FilesStore: the place the system made for the File Provider extension, read and changed as
/// any app changes files there (coordinated, so the system hands every change to the extension), and the engine's answers
/// through the extension's service (FilesConnection). Nothing here opens the storage's database.
@MainActor final class FilesSystemBackend: FilesBackend {
    private let client: AuthClient?
    private var root: URL?
    private static let marks = "zeyt.files.kept.v1"

    init(client: AuthClient?) { self.client = client }

    var isOn: Bool { FilesShared.config() != nil }

    func phase() async -> FilesPhase {
        // Removed from the storage: the extension erased its side, the app forgets its own and says so (.off, FilesSetup.removed).
        if FilesShared.wasRemoved() { await FilesSetup.shared.noticeRemoved(); return .off }
        guard isOn else { return .off }
        // Questions the system or the extension may never answer (a reinstall's place): unanswered, «Файлы» are still
        // being joined, and the next refresh asks again — the screen never waits on them.
        guard let allowed = await FilesDeadline.within(15, async: { await FilesConnection.shared.allowed() }) else { return .joining }
        if !allowed { return .hidden }
        guard let join = await FilesDeadline.within(20, async: { await FilesConnection.shared.join() }) ?? nil else { return .joining }
        if join.removed == true { await FilesSetup.shared.noticeRemoved(); return .off }
        if join.stale == true {
            // An earlier install's state, sealed with another key: set aside, on again as a new device (FilesSetup).
            await FilesSetup.shared.restartStale(client: client)
            root = nil
            return FilesSetup.shared.on ? .joining : .off
        }
        let phase: FilesPhase = join.joined ? .ready : join.waiting ? .waiting(code: join.code) : .joining
        // Seen waiting: a later device, it owes no code (FilesBegin).
        FilesBegin.saw(phase, defaults: .standard)
        return phase
    }

    private func top() async -> URL? {
        if let root { return root }
        root = await FilesConnection.shared.root()
        return root
    }
    private func url(_ id: String) async -> URL? {
        guard let top = await top() else { return nil }
        return id.isEmpty ? top : top.appendingPathComponent(id)
    }

    // MARK: The list

    func scan() async -> (entries: [FilesEntry], whole: Bool) {
        guard let top = await top(), !Self.scanning else { return ([], false) }
        // A read the place never answers fails this read (the list shown stays); no second one waits beside it until it
        // ends at last.
        Self.scanning = true
        return await FilesDeadline.within(30) {
            let read = Self.scan(top)
            Task { @MainActor in Self.scanning = false }
            return read
        } ?? ([], false)
    }
    /// A read of the place is under way, also one that outlived its time (FilesDeadline).
    private static var scanning = false

    /// Every file and folder, with what the system knows of it. A file only in the cloud stays so: nothing is downloaded
    /// to read the list.
    /// A time the engine did not know comes as the start of 1970: no date is shown rather than that one.
    nonisolated private static func known(_ date: Date?) -> Date? {
        guard let date, date.timeIntervalSince1970 > 86_400 else { return nil }
        return date
    }

    nonisolated private static func scan(_ root: URL) -> ([FilesEntry], Bool) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .ubiquitousItemIsUploadedKey,
                                      .ubiquitousItemIsUploadingKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemUploadingErrorKey]
        var whole = true
        let allowed = root.startAccessingSecurityScopedResource()
        defer { if allowed { root.stopAccessingSecurityScopedResource() } }
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles],
                                                        errorHandler: { _, _ in whole = false; return true }) else { return ([], false) }
        let base = root.standardizedFileURL.pathComponents.count
        var found: [FilesEntry] = []
        for case let url as URL in walk {
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { whole = false; continue }
            let id = url.standardizedFileURL.pathComponents.dropFirst(base).joined(separator: "/")
            let isFolder = values.isDirectory ?? false
            let downloaded = values.ubiquitousItemDownloadingStatus == .current
            let state: FilesEntry.State
            if isFolder { state = .folder }
            else if values.ubiquitousItemIsUploading == true { state = .saving }
            else if values.ubiquitousItemIsUploaded == false { state = .onlyHere(values.ubiquitousItemUploadingError?.localizedDescription) }
            else if !downloaded { state = .cloud }
            else { state = .saved }
            found.append(FilesEntry(id: id, name: url.lastPathComponent, isFolder: isFolder, size: isFolder ? nil : values.fileSize.map(Int64.init),
                                    modified: Self.known(values.contentModificationDate), state: state, downloaded: downloaded))
        }
        return (found, whole)
    }

    func summary() async -> FilesSummary? {
        guard let s = await FilesConnection.shared.status() else { return nil }
        return FilesSummary(sending: s.sending, asked: s.asked, checking: s.checking, damaged: s.damaged, reachedAt: s.reachedAt,
                            unreachableSince: s.unreachableSince)
    }

    /// The system's own count of what goes up for this domain: files and bytes. It is read, not observed:
    /// the store reads every second while something is on its way.
    /// The engine's marks by entry id: each marked identifier's place in «Файлы», asked of the system (shares too).
    func marks() async -> [String: FilesEntry.State] {
        guard let found = await FilesConnection.shared.marks(), let manager = NSFileProviderManager(for: FilesShared.domain),
              let root = await top() else { return [:] }
        let base = root.standardizedFileURL.path
        var out: [String: FilesEntry.State] = [:]
        // Least first: a question wins over a transfer, a transfer over a check.
        for (ids, state) in [(found.checking, FilesEntry.State.checking), (found.sending, .saving), (found.asked, .decide)] {
            for id in ids.prefix(500) {
                guard let url = try? await manager.getUserVisibleURL(for: NSFileProviderItemIdentifier(id)) else { continue }
                let path = url.standardizedFileURL.path
                guard path.hasPrefix(base + "/") else { continue }
                out[String(path.dropFirst(base.count + 1))] = state
            }
        }
        return out
    }

    func transfer() async -> FilesTransfer? {
        guard let manager = NSFileProviderManager(for: FilesShared.domain) else { return nil }
        let progress = manager.globalProgress(for: .uploading)
        let files = progress.fileTotalCount ?? 0
        guard !progress.isFinished, files > 0 || progress.totalUnitCount > 0 else { return nil }
        return FilesTransfer(files: max(files - (progress.fileCompletedCount ?? 0), 1), done: progress.completedUnitCount,
                             total: progress.totalUnitCount)
    }

    // MARK: Files: coordinated, as the Files app does it

    func open(_ id: String) async -> URL? {
        guard let url = await url(id) else { return nil }
        // A coordinated reading makes the system download a file that is only in the cloud.
        let read = await Self.coordinate { coordinator, error in
            var ok = false
            coordinator.coordinate(readingItemAt: url, options: [], error: error) { _ in ok = true }
            return ok
        }
        return read ? url : nil
    }

    func createFolder(named name: String, in folder: String) async -> Bool {
        guard let parent = await url(folder) else { return false }
        let target = parent.appendingPathComponent(name, isDirectory: true)
        return await Self.coordinate { coordinator, error in
            var ok = false
            coordinator.coordinate(writingItemAt: target, options: .forReplacing, error: error) { url in
                ok = (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)) != nil
            }
            return ok
        }
    }

    func rename(_ id: String, to name: String) async -> Bool {
        guard let source = await url(id) else { return false }
        return await Self.relocate(source, to: source.deletingLastPathComponent().appendingPathComponent(name))
    }

    func move(_ id: String, to folder: String) async -> Bool {
        guard let source = await url(id), let parent = await url(folder) else { return false }
        return await Self.relocate(source, to: parent.appendingPathComponent(source.lastPathComponent))
    }

    private static func relocate(_ source: URL, to target: URL) async -> Bool {
        guard !FileManager.default.fileExists(atPath: target.path) else { return false }
        return await coordinate { coordinator, error in
            var ok = false
            coordinator.coordinate(writingItemAt: source, options: .forMoving, writingItemAt: target, options: .forReplacing, error: error) { from, to in
                guard (try? FileManager.default.moveItem(at: from, to: to)) != nil else { return }
                coordinator.item(at: from, didMoveTo: to)
                ok = true
            }
            return ok
        }
    }

    /// Into the bin of Zeyt: the extension sends the deletion, the storage keeps it 30 days.
    func delete(_ id: String) async -> Bool {
        guard !id.isEmpty, let target = await url(id) else { return false }
        return await Self.coordinate { coordinator, error in
            var ok = false
            coordinator.coordinate(writingItemAt: target, options: .forDeleting, error: error) { url in
                ok = (try? FileManager.default.removeItem(at: url)) != nil
            }
            return ok
        }
    }

    /// Copies, never moves: the photo or the file stays where it was. A taken name gets « 2», « 3», as the Files app does.
    func add(_ files: [URL], to folder: String) async -> Int {
        guard let parent = await url(folder) else { return 0 }
        var count = 0
        for file in files {
            let target = Self.free(name: file.lastPathComponent, in: parent)
            let allowed = file.startAccessingSecurityScopedResource()
            let done = await Self.coordinate { coordinator, error in
                var ok = false
                coordinator.coordinate(readingItemAt: file, options: .withoutChanges, writingItemAt: target, options: .forReplacing, error: error) { from, to in
                    ok = (try? FileManager.default.copyItem(at: from, to: to)) != nil
                }
                return ok
            }
            if allowed { file.stopAccessingSecurityScopedResource() }
            if done { count += 1 }
        }
        return count
    }

    nonisolated static func free(name: String, in folder: URL) -> URL {
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            n += 1
        }
        return candidate
    }

    func download(_ id: String) async {
        guard let url = await url(id) else { return }
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
    }

    func free(_ id: String) async {
        guard let url = await url(id) else { return }
        try? FileManager.default.evictUbiquitousItem(at: url)
    }

    // MARK: The engine

    private func item(_ id: String) async -> String? {
        guard let url = await url(id) else { return nil }
        return await withCheckedContinuation { continuation in
            NSFileProviderManager.getIdentifierForUserVisibleFile(at: url) { item, _, _ in continuation.resume(returning: item?.rawValue) }
        }
    }

    func versions(of id: String) async -> [FilesVersionRow]? {
        guard let item = await item(id), let list = await FilesConnection.shared.versions(item: item) else { return nil }
        return list.map { FilesVersionRow(seq: $0.seq, at: Date(timeIntervalSince1970: TimeInterval($0.at)), size: $0.size, current: $0.current,
                                          mine: $0.mine, available: $0.available, account: $0.account) }
    }

    func restore(_ version: FilesVersionRow, of id: String) async -> Bool {
        guard let item = await item(id) else { return false }
        return await FilesConnection.shared.restoreVersion(item: item, seq: version.seq)
    }

    /// Written by the extension into the group's «Versions» folder, under the file's name so the preview knows its kind;
    /// gone when «Файлы» open next time.
    func copy(_ version: FilesVersionRow, of id: String) async -> URL? {
        guard let item = await item(id), let base = FilesShared.versions() else { return nil }
        let folder = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
        let file = folder.appendingPathComponent((id as NSString).lastPathComponent)
        guard await FilesConnection.shared.saveVersion(item: item, seq: version.seq, to: file.path) else {
            try? FileManager.default.removeItem(at: folder)
            return nil
        }
        return file
    }

    func bin() async -> [FilesRemovalRow]? {
        await FilesConnection.shared.bin()?.map {
            FilesRemovalRow(seq: $0.seq, at: Date(timeIntervalSince1970: TimeInterval($0.at)), until: Date(timeIntervalSince1970: TimeInterval($0.until)),
                            name: $0.name, folder: $0.folder, count: $0.count, size: $0.size)
        }
    }

    func bringBack(_ removal: FilesRemovalRow) async -> Bool {
        let brought = await FilesConnection.shared.restore(seq: removal.seq)
        FilesSync.nudge()
        return brought > 0
    }

    /// The devices in the storage with their names from «Устройства» (their «Файлы — …» sessions).
    func devices() async -> [FilesDeviceRow]? {
        guard let list = await FilesConnection.shared.devices() else { return nil }
        var names: [String: String] = [:]
        if let client, let data = try? await client.get("/account/sessions"), let reply = try? SessionsReply.decode(data) {
            let prefix = Strings.Files.sessionName("")
            for session in reply.sessions {
                guard let name = session.name else { continue }
                names[session.id] = name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
            }
        }
        return list.filter { !$0.removed }.sorted { $0.me && !$1.me }.map {
            FilesDeviceRow(id: $0.author, since: Date(timeIntervalSince1970: TimeInterval($0.at)), me: $0.me, name: $0.session.flatMap { names[$0] })
        }
    }

    /// The storage refuses it at once and the person's key moves on; then its «Файлы» session ends in `accounts`.
    func remove(_ device: FilesDeviceRow) async -> Bool {
        guard !device.me, let session = await FilesConnection.shared.removeDevice(device.id) else { return false }
        if !session.isEmpty, let client, let body = try? JSONSerialization.data(withJSONObject: ["session_id": session]) {
            _ = try? await client.post("/account/sessions/revoke", body: body)
        }
        return true
    }

    // MARK: On and off

    func enable(code: String?) async -> FilesEnableResult {
        let setup = FilesSetup.shared
        if !setup.on { await setup.enable(client: client) }
        guard setup.on else { return .failed }
        root = nil
        guard let code else { return .ready }
        let result = Self.result(await FilesConnection.shared.finishSetup(code: code))
        // In with the code sealed, or let in by it: nothing is owed.
        if result == .ready { FilesBegin.paid(.standard) }
        return result
    }

    /// on without the code, then where the extension says this iPhone is (FilesBegin).
    func begin() async -> FilesEnableResult {
        let setup = FilesSetup.shared
        if !setup.on { await setup.enable(client: client) }
        guard setup.on else { return .failed }
        root = nil
        return await FilesBegin.run(defaults: .standard) { await self.phase() }
    }

    var codeOwed: Bool { FilesSetup.shared.on && FilesBegin.owed(.standard) }

    func enterCode(_ code: String) async -> FilesEnableResult {
        switch await FilesConnection.shared.enterCode(code) {
        case .joined: return .ready
        case .wrong: return .wrongCode
        case .tooMany: return .tooMany
        case .noCopy: return .waiting
        case .failed: return .failed
        }
    }

    func disable() async {
        await FilesSetup.shared.disable()
        root = nil
    }

    private static func result(_ setup: FilesSetupResult) -> FilesEnableResult {
        switch setup {
        case .ready: return .ready
        case .waiting: return .waiting
        case .wrongCode: return .wrongCode
        case .tooMany: return .tooMany
        case .failed: return .failed
        }
    }

    // MARK: «Сохранить на iPhone» (4.9): this iPhone's own marks

    func kept() -> Set<String> { Set(UserDefaults.standard.stringArray(forKey: Self.marks) ?? []) }
    func setKept(_ ids: Set<String>) {
        if ids.isEmpty { UserDefaults.standard.removeObject(forKey: Self.marks) }
        else { UserDefaults.standard.set(Array(ids).sorted(), forKey: Self.marks) }
    }

    /// The coordinator waits for the extension, so it runs off the main thread.
    private static func coordinate(_ work: @escaping @Sendable (NSFileCoordinator, NSErrorPointer) -> Bool) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            var error: NSError?
            let ok = work(NSFileCoordinator(), &error)
            return ok && error == nil
        }.value
    }
}
