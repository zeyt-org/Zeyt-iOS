import Foundation

/// The state of «Файлы» on this iPhone for the screens: the list, the engine's
/// summary and what is in flight. It reads again every few seconds while a screen of «Файлы» is open. An update that
/// fails keeps what is shown.
@MainActor final class FilesStore {
    var onChange: (() -> Void)?
    let preview: Bool
    private let backend: FilesBackend
    private(set) var phase: FilesPhase = .off
    private(set) var entries: [FilesEntry] = []
    /// The list could not be read whole: said under it.
    private(set) var partial = false
    private(set) var summary: FilesSummary?
    /// True until the first list has come.
    private(set) var loading = true
    /// No list has ever been read: the overview shows «Не получилось загрузить» or «Нет сети», not an empty storage. A list once shown stays when a later read fails.
    private(set) var readFailed = false
    var offline: Bool { summary?.unreachableSince != nil }
    private(set) var busy = false
    /// Marked «Сохранить на iPhone», by entry id; a folder keeps all inside it.
    private(set) var kept: Set<String>
    /// The server announced the storage (`drive` in the chat's `ready.features`): only then is the way in shown.
    private(set) var offered = false
    private var active = 0
    private var ticker: Task<Void, Never>?
    private var reading = false
    /// A refresh was asked while one was reading (after an action, mostly): it runs once that one ends, so the list
    /// shows the change now, not at the next tick.
    private var readAgain = false
    /// A read is under way (tests wait for it to end).
    var isReading: Bool { reading }
    /// Grows when «Файлы» are turned off here: a read begun before brings nothing back after it.
    private var generation = 0

    /// Files of an earlier install that never reached the storage, kept until they are put into «Файлы» (FilesUnsent).
    let unsent: FilesUnsent
    /// How many wait, read again with each refresh; 0 hides the offer. «Позже» hides it until the app starts again.
    private(set) var unsentFiles = 0
    private(set) var unsentLater = false

    init(preview: Bool, backend: FilesBackend, unsent: FilesUnsent? = nil) {
        self.preview = preview; self.backend = backend
        // The demonstration keeps none of its own: nothing of a real install is shown over its files.
        self.unsent = unsent ?? (preview ? FilesUnsent(folder: FileManager.default.temporaryDirectory.appendingPathComponent("FilesUnsentDemo")) : .shared)
        kept = backend.kept()
        phase = backend.isOn ? .joining : .off
    }

    // MARK: What the screens read

    var isOn: Bool { phase != .off }
    /// Since when this iPhone has been joining without a step on: past `joiningPatience` the overview says what to do,
    /// with «Повторить».
    private(set) var joiningSince: Date?
    var joiningPatience: TimeInterval = 20
    var now: () -> Date = Date.init
    var joiningLong: Bool {
        guard phase == .joining, let since = joiningSince else { return false }
        return now().timeIntervalSince(since) >= joiningPatience
    }
    /// «Повторить» under a long «Подключаем этот iPhone»: the wait starts again, and the phase is asked now.
    func retryJoining() {
        if phase == .joining { joiningSince = now() }
        onChange?()
        refresh()
    }
    var files: [FilesEntry] { entries.filter { !$0.isFolder } }
    var saving: Int { files.filter { $0.state == .saving }.count }
    var onlyHere: [FilesEntry] { files.filter { if case .onlyHere = $0.state { return true }; return false } }
    /// The ten last changed files (4.2).
    var recent: [FilesEntry] { Array(recentAll.prefix(10)) }
    var recentAll: [FilesEntry] { files.filter { $0.modified != nil }.sorted { $0.modified! > $1.modified! } }
    var size: Int64 { files.reduce(0) { $0 + ($1.size ?? 0) } }
    var sizeHere: Int64 { files.filter(\.downloaded).reduce(0) { $0 + ($1.size ?? 0) } }
    /// What «Сохранить на iPhone» takes, shown in the settings of «Файлы».
    var sizeKept: Int64 { files.filter { isKept($0) }.reduce(0) { $0 + ($1.size ?? 0) } }
    /// What has to be answered or looked at (4.6): the engine's questions and no network for long.
    /// «Две версии» (FilesTwoStore) are the engine's questions too: the shown pairs are counted instead of all of them, so
    /// those hidden with «Позже» wait until either version changes.
    var attention: Int { questions + two.shown + (unreachableLong ? 1 : 0) + Int(summary?.damaged ?? 0) + (showsUnsent ? 1 : 0) }
    /// The card of files an earlier install never sent (FilesUnsent): once this iPhone is let in, until «Позже».
    var showsUnsent: Bool { unsentFiles > 0 && !unsentLater && phase == .ready }
    /// The engine's questions other than «Две версии».
    var questions: Int { max(0, Int(summary?.asked ?? 0) - two.pairs) }
    private var two: (pairs: Int, shown: Int) = (0, 0)
    func setTwo(pairs: Int, shown: Int) {
        guard two != (pairs, shown) else { return }
        two = (pairs, shown); onChange?()
    }
    var unreachableLong: Bool {
        guard let since = summary?.unreachableSince else { return false }
        return Date().timeIntervalSince1970 - TimeInterval(since) > 600
    }

    /// The one line of the overview and of the profile's row (4.2), in its order: a question, no network,
    /// a transfer, something only here, then all saved. Without the network it never says «saved»: nothing can be.
    enum Line: Equatable {
        case off, hidden, joining, waiting, saved, saving(Int), offline(Int), unsaved(Int), decide(Int), checking(Int)
        /// The same step with another number is not a change of state: it is shown at once.
        var step: Int {
            switch self {
            case .off: return 0
            case .hidden: return 1
            case .joining: return 2
            case .waiting: return 3
            case .decide: return 4
            case .offline: return 5
            case .saving: return 6
            case .unsaved: return 7
            case .checking: return 8
            case .saved: return 9
            }
        }
        /// One of the steps of a storage that is in: these wait out short changes; the phases do not.
        var settled: Bool { step >= 4 }
    }
    var line: Line {
        switch phase {
        case .off: return .off
        case .hidden: return .hidden
        case .joining: return .joining
        case .waiting: return .waiting
        case .ready: break
        }
        // «Две версии» stop nothing — both are saved, deciding is not required: they are
        // cards in «Требует внимания», not «Нужно ваше решение» of the line.
        // Nor does the card of an earlier install's unsent files: they wait safely on this iPhone.
        let asks = attention - two.shown - (showsUnsent ? 1 : 0)
        if asks > 0 { return .decide(asks) }
        if summary?.unreachableSince != nil { return .offline(onlyHere.count + saving) }
        if saving > 0 || summary?.sending == true || transfer != nil { return .saving(max(transfer?.files ?? saving, max(saving, 1))) }
        if !onlyHere.isEmpty { return .unsaved(onlyHere.count) }
        if let checking = summary?.checking, checking > 0 { return .checking(Int(checking)) }
        return .saved
    }
    /// Why something stays only here, as the system said it for the first such file; nil when it did not.
    var unsavedReason: String? { onlyHere.lazy.compactMap { if case .onlyHere(let why) = $0.state { return why }; return nil }.first }

    /// What is on its way up now (the system's count).
    private(set) var transfer: FilesTransfer?
    /// The line the screens show: a new state is shown once it has held `hold` seconds, so short transfers do not jerk
    /// the screen; a phase, a first state and a new number in the same state come at once.
    private(set) var shownLine: Line = .off
    var hold: TimeInterval = 2
    private var coming: (line: Line, since: Date)?
    private var settling: Task<Void, Never>?

    private func settle(now: Date = Date()) {
        let next = line
        guard next != shownLine else { coming = nil; return }
        if next.step == shownLine.step || !next.settled || !shownLine.settled {
            shownLine = next; coming = nil; return
        }
        if coming?.line.step != next.step { coming = (next, now) } else { coming?.line = next }
        guard let coming else { return }
        let left = hold - now.timeIntervalSince(coming.since)
        if left <= 0 { shownLine = next; self.coming = nil; return }
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.settle(); self.onChange?()
        }
    }

    /// The glass capsule over the bottom while something goes up («Сохраняется: 3 · 40 %»): it stays
    /// `hold` seconds after the end, then goes.
    private(set) var capsule: FilesTransfer?
    private var capsuleGoing: Task<Void, Never>?
    private func updateCapsule() {
        let now = phase != .ready ? nil : transfer ?? (saving > 0 ? FilesTransfer(files: saving, done: 0, total: 0) : nil)
        if let now {
            capsuleGoing?.cancel(); capsuleGoing = nil
            capsule = now
        } else if capsule != nil, capsuleGoing == nil {
            let wait = hold
            capsuleGoing = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                self.capsule = nil; self.capsuleGoing = nil; self.onChange?()
            }
        }
    }

    func entry(_ id: String) -> FilesEntry? { entries.first { $0.id == id } }
    func children(of folder: String, order: FilesOrder = .name) -> [FilesEntry] {
        entries.filter { $0.folder == folder }.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            switch order {
            case .name: return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .date: return (a.modified ?? .distantPast) > (b.modified ?? .distantPast)
            case .size: return (a.size ?? 0) > (b.size ?? 0)
            }
        }
    }
    /// What a folder holds at every depth, as this iPhone knows it (a folder's «Сведения»): its files, their bytes, and
    /// when the newest of them changed — a folder's own date says nothing about its contents.
    struct Contents: Equatable, Sendable {
        var files = 0
        var bytes: Int64 = 0
        var modified: Date?
    }
    func contents(of folder: String) -> Contents {
        var contents = Contents()
        for entry in entries where !entry.isFolder && entry.id.hasPrefix(folder + "/") {
            contents.files += 1
            contents.bytes += entry.size ?? 0
            if let modified = entry.modified, modified > (contents.modified ?? .distantPast) { contents.modified = modified }
        }
        return contents
    }
    /// Every folder but `id` itself and what is inside it: where it can be moved to. "" is the top.
    func folders(except id: String? = nil) -> [String] {
        [""] + entries.filter { $0.isFolder && (id == nil || ($0.id != id && !$0.id.hasPrefix(id! + "/"))) }.map(\.id).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }
    /// Names and folders, on this iPhone: the server knows no names (4.3).
    func search(_ text: String) -> [FilesEntry] {
        let words = text.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return [] }
        return entries.filter { entry in words.allSatisfy { entry.id.lowercased().contains($0) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    /// Kept itself, or inside a kept folder.
    func isKept(_ entry: FilesEntry) -> Bool { isKept(id: entry.id) }
    /// The same by its path, for what is not in the list yet (a document Docs opened from a chat).
    func isKept(id: String) -> Bool {
        kept.contains(id) || kept.contains { id.hasPrefix($0 + "/") }
    }
    /// Posted (object: the store) when «Доступно без сети» changes for anything: Docs keep or drop their copy of a
    /// document as its node says (FilesForDocs).
    static let keptChanged = Notification.Name("FilesStore.keptChanged")
    /// Only what is saved: an unsaved or unchecked change stays.
    func canFree(_ entry: FilesEntry) -> Bool {
        !entry.isFolder && entry.downloaded && entry.state == .saved && (summary?.checking ?? 0) == 0
    }
    /// A name a new file or folder may have in `folder`: not empty, no «/», not taken.
    func nameProblem(_ name: String, in folder: String, except id: String? = nil) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.hasPrefix(".") else { return true }
        return entries.contains { $0.folder == folder && $0.id != id && $0.name.compare(trimmed, options: .caseInsensitive) == .orderedSame }
    }

    // MARK: Reading

    /// A screen of «Файлы» is open: read now and every five seconds until the last one closes.
    /// A screen of «Файлы» is open.
    var isActive: Bool { active > 0 }
    func setActive(_ on: Bool) {
        active += on ? 1 : -1
        if active > 0, ticker == nil {
            refresh()
            ticker = Task { [weak self] in
                while !Task.isCancelled {
                    // Every second while something goes up: the capsule's percent moves with it.
                    let busy = self?.capsule != nil
                    try? await Task.sleep(nanoseconds: busy ? 1_000_000_000 : 5_000_000_000)
                    self?.refresh()
                }
            }
        } else if active <= 0 {
            active = 0
            ticker?.cancel(); ticker = nil
        }
    }

    /// The chat's `ready`: whether the server has the storage.
    func serves(_ features: Set<String>) {
        // The demo of a released build shows what people have: Apple's reviewer must not find what the server keeps off.
        #if DEBUG
        let next = features.contains("drive") || preview
        #else
        let next = features.contains("drive")
        #endif
        guard next != offered else { return }
        offered = next; onChange?()
    }

    func refresh() {
        guard !reading else { readAgain = true; return }
        reading = true
        readAgain = false
        let started = generation
        Task {
            defer {
                reading = false
                if readAgain { refresh() }
            }
            let next = await backend.phase()
            guard generation == started else { return }
            phase = next
            joiningSince = next == .joining ? (joiningSince ?? now()) : nil
            if next == .off { entries = []; summary = nil; transfer = nil }
            // Not in the storage yet, or the place not allowed in the Files app: there is no list to read, and reading the
            // system's place then can wait for ever (a reinstall's place, «Enabled: false» — the screen stayed on its first
            // state, «Включите…» with no way on). The phase's own page says what to do.
            else if next != .ready { transfer = nil }
            else {
                let (found, whole) = await backend.scan()
                guard generation == started else { return }
                // A failed read keeps what is shown.
                if !found.isEmpty || whole {
                    // The engine's own marks over the system's (a question first, then on its way, then checked).
                    let marks = await backend.marks()
                    guard generation == started else { return }
                    entries = marks.isEmpty ? found : found.map { entry in
                        guard !entry.isFolder, let mark = marks[entry.id] else { return entry }
                        return entry.with(state: mark)
                    }
                    partial = !whole; readFailed = false
                }
                else if entries.isEmpty { readFailed = true }
                let read = await backend.summary()
                guard generation == started else { return }
                if let read { summary = read }
                // Nothing goes up before this iPhone is let in.
                let going = await backend.transfer()
                guard generation == started else { return }
                transfer = going
                keepDownloaded()
            }
            unsentFiles = unsent.count
            loading = false
            settle()
            updateCapsule()
            onChange?()
        }
    }

    /// What is marked and not here comes down (4.9): iOS may have freed it, or it changed elsewhere.
    private func keepDownloaded() {
        guard !kept.isEmpty else { return }
        for entry in files where !entry.downloaded && isKept(entry) {
            Task { await backend.download(entry.id) }
        }
    }

    // MARK: Actions (4.3)

    func open(_ entry: FilesEntry) async -> URL? {
        let url = await backend.open(entry.id)
        if url == nil { tell(.openFailed) }
        refresh()
        return url
    }
    func createFolder(_ name: String, in folder: String) async -> Bool {
        await run { await $0.createFolder(named: name.trimmingCharacters(in: .whitespaces), in: folder) }
    }
    /// A Zeyt document named by its first line (Docs' editor after a pause and on closing): `title` without
    /// «.zdoc»; the name it has after, without «.zdoc», for Docs' header. A name another file in the folder has (any
    /// case) gets the next free number, as Dropbox does — «План», «План (2)», «План (3)»; a document already named so
    /// stays as it is. nil for an empty title (Docs keep the name it had) or when the rename failed. No «Не получилось»
    /// over the list: the editor asked, not the person in «Файлы».
    func renameDocument(_ entry: FilesEntry, to title: String) async -> String? {
        guard entry.isZeytDoc, let name = Self.documentName(title) else { return nil }
        let current = (entry.name as NSString).deletingPathExtension
        if Self.isNumbered(current, as: name) { return current }
        let taken = Set(children(of: entry.folder).filter { $0.id != entry.id }.map { $0.name.lowercased() })
        var final = name
        var number = 2
        while taken.contains((final + ".zdoc").lowercased()) { final = "\(name) (\(number))"; number += 1 }
        if final == current { return current }
        return await rename(entry, to: final + ".zdoc", report: false) ? final : nil
    }
    /// Whether `current` is `name` itself or `name (n)` with n ≥ 2: the title did not change.
    nonisolated static func isNumbered(_ current: String, as name: String) -> Bool {
        if current == name { return true }
        guard current.hasPrefix(name + " ("), current.hasSuffix(")") else { return false }
        let number = current.dropFirst(name.count + 2).dropLast()
        return Int(number).map { $0 >= 2 } ?? false
    }
    /// The file name a document's title gives, without «.zdoc»; nil when nothing is left.
    nonisolated static func documentName(_ title: String) -> String? {
        let line = title.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let name = String(line.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces).prefix(200)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name.allSatisfy({ $0 == "." }) ? nil : name
    }
    func rename(_ entry: FilesEntry, to name: String, report: Bool = true) async -> Bool {
        let done = await run(report: report) { await $0.rename(entry.id, to: name.trimmingCharacters(in: .whitespaces)) }
        if done { moveKept(entry.id, to: ((entry.folder as NSString).appendingPathComponent(name.trimmingCharacters(in: .whitespaces)))) }
        return done
    }
    func move(_ entry: FilesEntry, to folder: String) async -> Bool {
        let done = await run { await $0.move(entry.id, to: folder) }
        if done { moveKept(entry.id, to: (folder as NSString).appendingPathComponent(entry.name)) }
        return done
    }
    /// Into the bin of Zeyt for 30 days: the screen says so before.
    func delete(_ entries: [FilesEntry]) async -> Bool {
        var all = true
        undoable = (entries.map(\.name), Date())
        for entry in entries {
            let done = await run(report: false) { await $0.delete(entry.id) }
            all = all && done
            if done { setKept(entry, false) }
        }
        tell(all ? .deleted(entries.count) : .failed)
        return all
    }
    func add(_ files: [URL], to folder: String) async -> Int {
        busy = true; onChange?()
        let count = await backend.add(files, to: folder)
        busy = false
        tell(count == files.count ? .added(count) : .failed)
        refresh()
        return count
    }
    /// «Положить в «Файлы»»: the kept files of an earlier install go into a folder of their own at the top
    /// («Не отправлено до переустановки», a taken name gets the next number), then the kept copies go. Only once this
    /// iPhone is let in: before, nothing reaches the storage. Partly put — the copies stay, nothing is lost.
    @discardableResult
    func placeUnsent() async -> Bool {
        let items = unsent.items
        guard phase == .ready, !items.isEmpty else { return false }
        busy = true; onChange?()
        let taken = Set(children(of: "").map { $0.name.lowercased() })
        var name = Strings.Files.unsentFolder, n = 2
        while taken.contains(name.lowercased()) { name = "\(Strings.Files.unsentFolder) \(n)"; n += 1 }
        let made = await backend.createFolder(named: name, in: "")
        let count = made ? await backend.add(items, to: name) : 0
        busy = false
        let done = made && count == items.count
        if done { unsent.forget() }
        unsentFiles = unsent.count
        tell(done ? .added(count) : .failed)
        refresh()
        return done
    }
    func laterUnsent() { unsentLater = true; onChange?() }

    func setKept(_ entry: FilesEntry, _ on: Bool) { setKept(id: entry.id, on) }
    func setKept(id: String, _ on: Bool) {
        var next = kept
        if on { next.insert(id) } else { next = next.filter { $0 != id && !$0.hasPrefix(id + "/") } }
        guard next != kept else { return }
        kept = next
        backend.setKept(kept)
        if on { keepDownloaded() }
        onChange?()
        NotificationCenter.default.post(name: Self.keptChanged, object: self)
    }
    func free(_ entry: FilesEntry) async {
        guard canFree(entry) else { return }
        setKept(entry, false)
        await backend.free(entry.id)
        refresh()
    }
    /// Everything saved here that is not marked to stay (4.11).
    func freeAll() async {
        for entry in files where canFree(entry) && !isKept(entry) { await backend.free(entry.id) }
        tell(.freed)
        refresh()
    }

    // MARK: Versions, bin, devices (4.4, 4.5, 4.11)

    func versions(of entry: FilesEntry) async -> [FilesVersionRow]? { await backend.versions(of: entry.id) }
    func restore(_ version: FilesVersionRow, of entry: FilesEntry) async -> Bool {
        let (done, late) = await FilesLate.watch { await backend.restore(version, of: entry.id) }
        tell(late ? .unanswered : done ? .restored : .changedMeanwhile)
        refresh()
        return done
    }
    func copy(_ version: FilesVersionRow, of entry: FilesEntry) async -> URL? {
        let url = await backend.copy(version, of: entry.id)
        if url == nil { tell(.failed) }
        return url
    }
    func bin() async -> [FilesRemovalRow]? { await backend.bin() }
    /// What the last deletion took and when, for «Вернуть» in its banner.
    private var undoable: (names: [String], at: Date)?
    var canUndo: Bool { if case .deleted = lastNotice { return undoable != nil }; return false }
    /// «Вернуть» right after deleting: the removals of those names since then, once the extension has sent them (it may
    /// take a moment, so the bin is asked again for a few seconds).
    func undoDelete() async -> Bool {
        guard let (names, at) = undoable else { return false }
        undoable = nil
        clearNotice()
        var left = names, late = false
        for attempt in 0..<10 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            guard let rows = await backend.bin() else { continue }
            for row in rows where row.at >= at.addingTimeInterval(-2) {
                guard let name = row.name, let index = left.firstIndex(of: name) else { continue }
                let brought = await FilesLate.watch { await backend.bringBack(row) }
                if brought.value { left.remove(at: index) }
                // No answer: it may be back already — never asked a second time.
                if brought.late { late = true; left.remove(at: index) }
            }
            if left.isEmpty { break }
        }
        tell(late ? .unanswered : left.isEmpty ? .broughtBack : .failed)
        refresh()
        return left.isEmpty
    }
    func bringBack(_ removal: FilesRemovalRow) async -> Bool {
        let (done, late) = await FilesLate.watch { await backend.bringBack(removal) }
        tell(late ? .unanswered : done ? .broughtBack : .failed)
        refresh()
        return done
    }
    func devices() async -> [FilesDeviceRow]? { await backend.devices() }
    func remove(_ device: FilesDeviceRow) async -> Bool {
        let (done, late) = await FilesLate.watch { await backend.remove(device) }
        if late { tell(.unanswered) } else if !done { tell(.failed) }
        return done
    }

    // MARK: On and off (4.1, 4.11)

    func enable(code: String?) async -> FilesEnableResult {
        busy = true; onChange?()
        let (result, late) = await FilesLate.watch { await backend.enable(code: code) }
        busy = false
        refresh()
        // Sealing the key for the code or coming in by it got no answer: it may be done — the phase read now says.
        if late, result != .ready { return .unanswered }
        return result
    }
    /// Turning on without the code: see FilesBegin.
    func begin() async -> FilesEnableResult {
        busy = true; onChange?()
        let result = await backend.begin()
        busy = false
        refresh()
        return result
    }
    /// The first device still owes the recovery code (FilesBegin).
    var codeOwed: Bool { backend.codeOwed }
    func enterCode(_ code: String) async -> FilesEnableResult {
        busy = true; onChange?()
        let (result, late) = await FilesLate.watch { await backend.enterCode(code) }
        busy = false
        refresh()
        if late, result != .ready { return .unanswered }
        return result
    }
    func disable() async {
        busy = true; onChange?()
        await backend.disable()
        generation += 1
        kept = []; backend.setKept([])
        entries = []; summary = nil; phase = .off; busy = false; transfer = nil; capsule = nil; shownLine = .off; coming = nil
        onChange?()
    }

    // MARK: Notices

    enum Notice: Equatable {
        case deleted(Int), added(Int), restored, changedMeanwhile, broughtBack, freed, openFailed, failed
        /// A change got no answer in time: it may have been made (FilesLate); the list is read again.
        case unanswered
    }
    private(set) var lastNotice: Notice?
    func clearNotice() { guard lastNotice != nil else { return }; lastNotice = nil; onChange?() }
    private func tell(_ notice: Notice) { lastNotice = notice; onChange?() }
    /// «Не удалось открыть» from outside the store: a Zeyt document with nobody to open it (FilesForDocs.openers).
    func tellOpenFailed() { tell(.openFailed) }

    private func run(report: Bool = true, _ work: (FilesBackend) async -> Bool) async -> Bool {
        busy = true; onChange?()
        let done = await work(backend)
        busy = false
        if report, !done { tell(.failed) }
        refresh()
        onChange?()
        return done
    }

    private func moveKept(_ old: String, to new: String) {
        guard kept.contains(where: { $0 == old || $0.hasPrefix(old + "/") }) else { return }
        kept = Set(kept.map { $0 == old ? new : $0.hasPrefix(old + "/") ? new + $0.dropFirst(old.count) : $0 })
        backend.setKept(kept)
    }
}
