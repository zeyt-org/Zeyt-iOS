import Foundation

/// «Файлы» in the demonstration: made-up files in memory, nothing reaches the server or the
/// system. Opening a file writes a small text stand-in to the caches, so the preview has something to show.
@MainActor final class FilesDemo: FilesBackend {
    private var on: Bool
    private var items: [String: FilesEntry]
    private var removed: [FilesRemovalRow]
    private var marks: Set<String> = []
    private static let day: TimeInterval = 86_400

    /// `two`: with the copies of «Две версии» (FilesTwoDemo), as the app's demonstration has them.
    init(on: Bool = true, two: Bool = false) {
        self.on = on
        let now = Date()
        func file(_ id: String, _ size: Int64, _ ago: TimeInterval, _ state: FilesEntry.State = .saved, here: Bool = true) -> FilesEntry {
            FilesEntry(id: id, name: (id as NSString).lastPathComponent, isFolder: false, size: size, modified: now.addingTimeInterval(-ago),
                       state: state, downloaded: here || state != .cloud)
        }
        func folder(_ id: String, _ ago: TimeInterval) -> FilesEntry {
            FilesEntry(id: id, name: (id as NSString).lastPathComponent, isFolder: true, size: nil, modified: now.addingTimeInterval(-ago),
                       state: .folder, downloaded: true)
        }
        // The names in the person's language, as the rest of the demonstration.
        let docs = "Documents", photos = "Photos", projects = "Projects"
        let trip = "\(photos)/Lake Baikal, July"
        let list = [
            folder(docs, 3_600), folder(photos, 7_200), folder(trip, 40 * Self.day), folder(projects, 2 * Self.day),
            file("\(docs)/Lease Agreement.pdf", 1_240_000, 1_800),
            file("\(docs)/November Report.docx", 384_000, 5_400, .saving),
            file("\(docs)/Passport Scan.pdf", 2_900_000, 30 * Self.day, .cloud, here: false),
            file("\(photos)/IMG_2187.heic", 3_100_000, 2 * 3_600),
            file("\(trip)/IMG_1044.heic", 2_800_000, 40 * Self.day, .cloud, here: false),
            file("\(trip)/IMG_1052.mov", 48_000_000, 40 * Self.day, .cloud, here: false),
            file("\(projects)/Launch Plan.key", 12_400_000, 2 * Self.day),
            file("\(projects)/Budget 2027.xlsx", 96_000, 3 * Self.day, .onlyHere(nil)),
            // A Zeyt document: a shortcut Docs open (FilesForDocs.openers), never a preview. No sheet: Tables is paused.
            file("\(docs)/Meeting Minutes.zdoc", 180, 4 * 3_600),
            file("Meeting Notes.txt", 4_200, 20 * 60),
        ] + (two ? [
            // «Две версии» (FilesTwoDemo): the copies beside the notes and the budget.
            file("Meeting Notes (conflicted copy from Anna’s MacBook).txt", 4_600, 12 * 60),
            file("\(projects)/Budget 2027 (conflicted copy from iPhone).xlsx", 97_500, 2 * Self.day),
        ] : [])
        items = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        removed = [
            FilesRemovalRow(seq: 41, at: now.addingTimeInterval(-3 * Self.day), until: now.addingTimeInterval(27 * Self.day),
                            name: "Letter Draft.docx", folder: false, count: 1, size: 52_000),
            FilesRemovalRow(seq: 37, at: now.addingTimeInterval(-12 * Self.day), until: now.addingTimeInterval(18 * Self.day),
                            name: "Old Scans", folder: true, count: 14, size: 31_000_000),
        ]
    }

    var isOn: Bool { on }
    func phase() async -> FilesPhase { !on ? .off : joining ? .joining : hidden ? .hidden : waiting ? .waiting(code: true) : .ready }
    /// Not in the storage yet, for as long as a check wants (`--files-state=joining`).
    var joining = false
    func scan() async -> (entries: [FilesEntry], whole: Bool) {
        // As the system's place not allowed in the Files app: reading it waits for ever (getattrlistbulk, the Docs stand).
        if hidden { try? await Task.sleep(nanoseconds: 3_600_000_000_000) }
        return failRead ? ([], false) : (on ? Array(items.values) : [], true)
    }
    /// The place not allowed in the Files app yet (FilesPhase.hidden): only for checks.
    var hidden = false
    /// A list that cannot be read, and an iPhone waiting to be let in: only for checks of the scenes.
    var failRead = false
    var waiting = false
    /// A check's state (`--files-state=offline|error|waiting|joining|removed`, a Dev build's launch argument): never in the demonstration
    /// itself.
    func force(_ state: String) {
        switch state {
        case "offline": offline = true; failRead = true
        case "error": failRead = true
        case "waiting": waiting = true
        case "joining": joining = true
        // This iPhone removed on another device (FilesSetup.removed): «Файлы» are off, the screen says why.
        case "removed": on = false
        default: break
        }
    }
    /// The report in «Документы» is 40 % of the way up.
    func transfer() async -> FilesTransfer? {
        let saving = items.values.filter { $0.state == .saving }
        return on && !failRead && !saving.isEmpty ? FilesTransfer(files: saving.count, done: 1_250_000, total: 3_100_000) : nil
    }
    func summary() async -> FilesSummary? {
        on ? FilesSummary(sending: !failRead && items.values.contains { $0.state == .saving }, unreachableSince: offline ? UInt64(Date().timeIntervalSince1970) - 60 : nil) : nil
    }
    /// The lease was saved a moment ago and is still checked.
    func marks() async -> [String: FilesEntry.State] {
        await beforeMarks?()
        return on && !failRead ? ["Documents/Lease Agreement.pdf": .checking] : [:]
    }
    /// Tests only: a read that takes its time, held between the list and the engine's marks.
    var beforeMarks: (@MainActor () async -> Void)?
    /// No network in the demonstration: the state line says it.
    var offline = false
    /// A file of the demonstration gets another state.
    func set(_ id: String, _ state: FilesEntry.State) { items[id] = items[id]?.with(state: state, downloaded: true) }

    func open(_ id: String) async -> URL? {
        guard let entry = items[id], !entry.isFolder else { return nil }
        items[id] = entry.with(state: entry.state == .cloud ? .saved : entry.state, downloaded: true)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("zeyt-files-demo", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ext = (entry.name as NSString).pathExtension.lowercased()
        // A Zeyt document's content is its shortcut (isomorph/crates/bridge/src/docs.rs), made up here.
        if ext == "zdoc" || ext == "zsheet" {
            let url = folder.appendingPathComponent(entry.name)
            let kind = ext == "zdoc" ? "doc" : "sheet"
            let node = String(format: "%032x", abs(entry.id.hashValue))
            try? Data(#"{"v":1,"kind":"\#(kind)","volume":"demo","node":"\#(node)","doc_id":"demo-\#(kind)"}"#.utf8).write(to: url)
            return url
        }
        let url = folder.appendingPathComponent((entry.name as NSString).deletingPathExtension + ".txt")
        try? Data(entry.name.utf8).write(to: url)
        return url
    }
    func createFolder(named name: String, in folder: String) async -> Bool {
        let id = (folder as NSString).appendingPathComponent(name)
        guard items[id] == nil else { return false }
        items[id] = FilesEntry(id: id, name: name, isFolder: true, size: nil, modified: Date(), state: .folder, downloaded: true)
        return true
    }
    func rename(_ id: String, to name: String) async -> Bool {
        guard let entry = items[id] else { return false }
        return relocate(id, to: ((entry.folder as NSString).appendingPathComponent(name)))
    }
    func move(_ id: String, to folder: String) async -> Bool {
        guard let entry = items[id] else { return false }
        return relocate(id, to: (folder as NSString).appendingPathComponent(entry.name))
    }
    func delete(_ id: String) async -> Bool {
        guard let entry = items[id] else { return false }
        let inside = items.keys.filter { $0 == id || $0.hasPrefix(id + "/") }
        let size = inside.compactMap { items[$0]?.size }.reduce(0, +)
        inside.forEach { items.removeValue(forKey: $0) }
        let now = Date()
        removed.insert(FilesRemovalRow(seq: (removed.map(\.seq).max() ?? 0) + 1, at: now, until: now.addingTimeInterval(30 * Self.day),
                                       name: entry.name, folder: entry.isFolder, count: UInt64(max(inside.count - (entry.isFolder ? 1 : 0), 1)),
                                       size: UInt64(size)), at: 0)
        return true
    }
    func add(_ files: [URL], to folder: String) async -> Int {
        for url in files {
            let id = (folder as NSString).appendingPathComponent(url.lastPathComponent)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 }.map(Int64.init) ?? 0
            items[id] = FilesEntry(id: id, name: url.lastPathComponent, isFolder: false, size: size, modified: Date(), state: .saved, downloaded: true)
        }
        return files.count
    }
    func download(_ id: String) async {
        guard let entry = items[id] else { return }
        items[id] = entry.with(state: entry.state == .cloud ? .saved : entry.state, downloaded: true)
    }
    func free(_ id: String) async {
        guard let entry = items[id], entry.state == .saved else { return }
        items[id] = entry.with(state: .cloud, downloaded: false)
    }
    func versions(of id: String) async -> [FilesVersionRow]? {
        guard let entry = items[id], !entry.isFolder else { return nil }
        let now = entry.modified ?? Date()
        return [
            FilesVersionRow(seq: 9, at: now, size: entry.size.map(UInt64.init), current: true, mine: true, available: true),
            FilesVersionRow(seq: 6, at: now.addingTimeInterval(-Self.day), size: entry.size.map { UInt64($0 * 9 / 10) }, current: false, mine: false, available: true,
                            account: "demo-gleb"),
            FilesVersionRow(seq: 2, at: now.addingTimeInterval(-6 * Self.day), size: entry.size.map { UInt64($0 * 3 / 4) }, current: false, mine: true, available: true,
                            account: "demo-me"),
        ]
    }
    /// Tests only: every change gets no answer in time, as the extension's after 60 s (FilesLate).
    var unanswered = false
    private func late() -> Bool { if unanswered { FilesLate.watching?.mark() }; return unanswered }
    func restore(_ version: FilesVersionRow, of id: String) async -> Bool {
        if late() { return false }
        guard let entry = items[id] else { return false }
        items[id] = entry.with(modified: Date())
        return true
    }
    func copy(_ version: FilesVersionRow, of id: String) async -> URL? { await open(id) }
    func bin() async -> [FilesRemovalRow]? { removed }
    func bringBack(_ removal: FilesRemovalRow) async -> Bool {
        if late() { return false }
        guard let index = removed.firstIndex(of: removal) else { return false }
        removed.remove(at: index)
        if let name = removal.name {
            items[name] = FilesEntry(id: name, name: name, isFolder: removal.folder, size: removal.folder ? nil : Int64(removal.size),
                                     modified: removal.at, state: removal.folder ? .folder : .cloud, downloaded: removal.folder)
        }
        return true
    }
    func devices() async -> [FilesDeviceRow]? {
        [FilesDeviceRow(id: "a1", since: Date().addingTimeInterval(-20 * Self.day), me: true, name: "iPhone 17 Pro"),
         FilesDeviceRow(id: "b2", since: Date().addingTimeInterval(-45 * Self.day), me: false, name: "MacBook Pro")]
    }
    func remove(_ device: FilesDeviceRow) async -> Bool { late() ? false : !device.me }
    func enterCode(_ code: String) async -> FilesEnableResult { if late() { return .failed }; on = true; return .ready }
    func enable(code: String?) async -> FilesEnableResult { on = true; owes = false; return .ready }
    /// The demonstration's iPhone makes the storage: the code next.
    func begin() async -> FilesEnableResult { on = true; owes = true; return .first }
    private var owes = false
    var codeOwed: Bool { owes && on }
    func disable() async { on = false }
    func kept() -> Set<String> { marks }
    func setKept(_ ids: Set<String>) { marks = ids }

    private func relocate(_ id: String, to new: String) -> Bool {
        guard items[new] == nil else { return false }
        for key in items.keys where key == id || key.hasPrefix(id + "/") {
            guard let entry = items.removeValue(forKey: key) else { continue }
            let moved = new + key.dropFirst(id.count)
            items[moved] = FilesEntry(id: moved, name: (moved as NSString).lastPathComponent, isFolder: entry.isFolder, size: entry.size,
                                      modified: entry.modified, state: entry.state, downloaded: entry.downloaded)
        }
        return true
    }
}

extension FilesEntry {
    func with(state: State? = nil, downloaded: Bool? = nil, modified: Date? = nil) -> FilesEntry {
        FilesEntry(id: id, name: name, isFolder: isFolder, size: size, modified: modified ?? self.modified, state: state ?? self.state,
                   downloaded: downloaded ?? self.downloaded)
    }
}
