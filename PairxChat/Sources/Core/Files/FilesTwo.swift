import Foundation

/// «Две версии», as the Mac's FilesTwo: a file changed in two
/// places while they did not see each other. Both edits are kept — one under the file's name, the other beside it as
/// «… (копия с …)» — and the person may choose one, keep both or not decide at all. Every device of the person asks the
/// same question (the engine's `twoVersions`), answered once (`keepVersion`).

/// One side of a question: who made its content and when.
struct FilesTwoSide: Equatable, Sendable {
    /// The item's File Provider identifier, as the engine names it.
    var item: String
    var name: String
    var size: UInt64?
    /// Seconds Unix of its content; 0 when it cannot be read now.
    var at: Int64
    /// The account whose device made it; nil when it does not open.
    var account: String?
    /// Made by this iPhone.
    var mine: Bool
    /// Where it is in «Файлы» (an entry's id, its path); nil when it is not there.
    var entry: String?
}

/// The file in its place and the copy beside it.
struct FilesTwoPair: Equatable, Identifiable, Sendable {
    var original: FilesTwoSide
    var copy: FilesTwoSide
    var since: UInt64
    var id: String { copy.item }
}

/// What the engine answered to a choice.
enum FilesTwoReply: Sendable { case done, refused, offline, gone }

/// The engine's two calls; the demonstration keeps its pairs in memory.
@MainActor protocol FilesTwoBackend: AnyObject {
    /// Nil when it cannot be read.
    func twoVersions() async -> [FilesTwoPair]?
    /// `keep`: "original", "copy" or "both".
    func keepVersion(copy: String, keep: String) async -> FilesTwoReply
}

@MainActor final class FilesTwoStore {
    var onChange: (() -> Void)?
    private let backend: FilesTwoBackend
    private let files: FilesStore
    private let shares: FilesShareStore
    private let defaults: UserDefaults
    private(set) var pairs: [FilesTwoPair] = []
    /// The shared folder each pair is in, by the pair's id: its people and its rights.
    private var shareOf: [String: String] = [:]
    /// «Позже»: the pairs hidden until either version changes (the copy's identifier → the sides' times).
    private var later: [String: String]
    private(set) var notice: Notice?

    static let laterKey = "files.two.later"

    init(backend: FilesTwoBackend, files: FilesStore, shares: FilesShareStore, defaults: UserDefaults = .standard) {
        self.backend = backend; self.files = files; self.shares = shares; self.defaults = defaults
        later = defaults.dictionary(forKey: Self.laterKey) as? [String: String] ?? [:]
    }

    /// The capsule after a choice: what was kept, and «Вернуть» when it can be undone.
    struct Notice: Equatable, Identifiable {
        let id = UUID()
        let text: String
        var undo: Undo?
        static func == (a: Notice, b: Notice) -> Bool { a.id == b.id }
    }
    enum Undo: Equatable { case bringBack(name: String, at: Date), previousVersion(entry: String) }
    enum Answer { case done, failed, viewOnly, gone
        /// No answer in time (FilesLate): the choice may be made; the capsule says so and the pairs are read again.
        case unanswered
    }

    // MARK: What the screens read

    /// The cards of «Требует внимания»: what «Позже» did not hide.
    var shown: [FilesTwoPair] { pairs.filter { later[$0.id] != Self.stamp($0) } }
    /// Both sides of every pair: their rows carry the mark of a decision.
    var marked: Set<String> { Set(pairs.flatMap { [$0.original.entry, $0.copy.entry] }.compactMap { $0 }) }
    /// The copies: their rows say «Две версии».
    var copies: Set<String> { Set(pairs.compactMap(\.copy.entry)) }

    func refresh() async {
        guard let found = await backend.twoVersions() else { return }
        var places: [String: String] = [:]
        for pair in found {
            if let entry = pair.original.entry, let share = await shares.share(ofEntry: entry) { places[pair.id] = share }
        }
        let changed = found != pairs || places != shareOf
        pairs = found; shareOf = places
        // A «Позже» whose pair is gone is forgotten.
        let alive = Set(found.map(\.id))
        if later.keys.contains(where: { !alive.contains($0) }) { later = later.filter { alive.contains($0.key) }; saveLater() }
        if changed { tellFiles(); onChange?() }
    }

    func hide(_ pair: FilesTwoPair) {
        later[pair.id] = Self.stamp(pair)
        saveLater(); tellFiles(); onChange?()
    }
    private func saveLater() { defaults.set(later, forKey: Self.laterKey) }
    private static func stamp(_ pair: FilesTwoPair) -> String { "\(pair.original.at)-\(pair.copy.at)" }
    /// «Требует внимания» counts the shown pairs instead of the engine's questions they are (FilesStore.attention).
    private func tellFiles() { files.setTwo(pairs: pairs.count, shown: shown.count) }

    // MARK: Words

    /// Both sides older first: the upper card is the earlier change.
    func sides(_ pair: FilesTwoPair) -> [FilesTwoSide] {
        pair.original.at <= pair.copy.at ? [pair.original, pair.copy] : [pair.copy, pair.original]
    }

    /// In a shared folder the sides are people, in the person's own files devices.
    func isShared(_ pair: FilesTwoPair) -> Bool {
        guard shareOf[pair.id] != nil else { return false }
        return [pair.original.account, pair.copy.account].contains { $0 != nil && $0 != shares.me }
    }

    /// One who only looks at the shared folder compares but does not choose.
    func canChoose(_ pair: FilesTwoPair) -> Bool {
        guard let share = shareOf[pair.id] else { return true }
        return shares.role(share) != "view"
    }

    /// The device named in the copy's mark «(копия с …)», in whatever language that device spoke.
    func copyDevice(_ pair: FilesTwoPair) -> String? {
        let name = (pair.copy.name as NSString).deletingPathExtension
        guard name.hasSuffix(")"), let open = name.range(of: " (", options: .backwards) else { return nil }
        let mark = String(name[open.upperBound..<name.index(before: name.endIndex)])
        for prefix in Self.copyPrefixes where mark.hasPrefix(prefix) {
            let device = String(mark.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            return device.isEmpty ? nil : device
        }
        return nil
    }

    /// The mark's words before the device in every language of the app (files.copy_label).
    private static let copyPrefixes: [String] = {
        var out: Set<String> = []
        let formats = Bundle.main.localizations.compactMap { language -> String? in
            guard let path = Bundle.main.path(forResource: language, ofType: "lproj"), let bundle = Bundle(path: path) else { return nil }
            return bundle.localizedString(forKey: "files.copy_label", value: nil, table: "Localizable")
        } + [Strings.Files.copyLabel("%@")]
        for format in formats {
            if let at = format.range(of: "%@"), at.lowerBound > format.startIndex { out.insert(String(format[..<at.lowerBound])) }
        }
        return out.sorted { $0.count > $1.count }
    }()

    private func device(_ side: FilesTwoSide, _ pair: FilesTwoPair) -> String? { side.item == pair.copy.item ? copyDevice(pair) : nil }
    private func person(_ account: String?) -> String? {
        account.map { $0 == shares.me ? Strings.Files.you : shares.name($0) ?? Strings.Files.someone }
    }

    /// «Этот iPhone» / «MacBook Ани» / «Вы» / «Аня Ким» over a card.
    func source(_ side: FilesTwoSide, _ pair: FilesTwoPair) -> String {
        if isShared(pair) { return side.mine ? Strings.Files.you : person(side.account) ?? Strings.Files.twoOtherDevice }
        if side.mine { return Strings.Files.thisIphoneTitle }
        return device(side, pair) ?? Strings.Files.twoOtherDevice
    }

    func title(_ pair: FilesTwoPair) -> String { Strings.Files.twoTitle(pair.original.name) }

    func note(_ pair: FilesTwoPair) -> String {
        let both = sides(pair)
        if isShared(pair) {
            let who = { (side: FilesTwoSide) in side.mine ? Strings.Files.twoYou : self.person(side.account) ?? Strings.Files.twoOnOther }
            return Strings.Files.twoNotePeople(who(both[0]), who(both[1]))
        }
        let on = { (side: FilesTwoSide) in side.mine ? Strings.Files.twoOnThisIphone : self.device(side, pair) ?? Strings.Files.twoOnOther }
        return Strings.Files.twoNoteDevices(on(both[0]), on(both[1]))
    }

    private func kept(_ side: FilesTwoSide, _ pair: FilesTwoPair) -> String {
        let copy = side.item == pair.copy.item
        if isShared(pair) {
            let who = side.mine ? Strings.Files.you : person(side.account) ?? Strings.Files.twoOtherDevice
            return copy ? Strings.Files.twoKeptCopyNamed(who) : Strings.Files.twoKeptNamed(who)
        }
        let from = side.mine ? Strings.Files.twoFromThisIphone : device(side, pair) ?? Strings.Files.twoFromOther
        return copy ? Strings.Files.twoKeptCopy(from) : Strings.Files.twoKept(from)
    }

    // MARK: Choosing

    /// `side`: the version kept (the other goes to the bin), nil for «Оставить обе».
    func keep(_ pair: FilesTwoPair, _ side: FilesTwoSide?) async -> Answer {
        let keep = side == nil ? "both" : side?.item == pair.copy.item ? "copy" : "original"
        let at = Date()
        let (reply, late) = await FilesLate.watch { await backend.keepVersion(copy: pair.copy.item, keep: keep) }
        if late {
            tell(Notice(text: Strings.Files.unanswered, undo: nil))
            files.refresh()
            await refresh()
            return .unanswered
        }
        switch reply {
        case .done:
            pairs.removeAll { $0.id == pair.id }
            // «Вернуть» in one's own files; a shared folder's bin is its own (not yet on the iPhone).
            if let side { tell(Notice(text: kept(side, pair), undo: shareOf[pair.id] == nil ? undo(pair, keep: keep, at: at) : nil)) }
            tellFiles(); onChange?()
            files.refresh()
            return .done
        case .refused: return canChoose(pair) ? .gone : .viewOnly
        case .gone: return .gone
        case .offline: return .failed
        }
    }

    /// The copy back from the bin, or the file's content before the copy's.
    private func undo(_ pair: FilesTwoPair, keep: String, at: Date) -> Undo? {
        keep == "original" ? .bringBack(name: pair.copy.name, at: at) : pair.original.entry.map { .previousVersion(entry: $0) }
    }

    /// «Вернуть» of the capsule.
    func undo(_ undo: Undo) async {
        clearNotice()
        switch undo {
        case .bringBack(let name, let at):
            guard let removal = await files.bin()?.filter({ $0.name == name && $0.at >= at.addingTimeInterval(-5) }).max(by: { $0.at < $1.at }) else { return }
            _ = await files.bringBack(removal)
        case .previousVersion(let id):
            guard let entry = files.entry(id), let versions = await files.versions(of: entry),
                  let previous = versions.filter({ !$0.current && $0.available }).max(by: { $0.at < $1.at }) else { return }
            _ = await files.restore(previous, of: entry)
        }
        files.refresh()
        await refresh()
    }

    /// The pair was decided on another device while its sheet was open.
    func tellGone() { tell(Notice(text: Strings.Files.twoGone, undo: nil)) }
    func clearNotice() { guard notice != nil else { return }; notice = nil; onChange?() }
    private func tell(_ next: Notice) { notice = next; onChange?() }
}

/// The demonstration's questions: the notes changed on this iPhone and on Ann's MacBook, and the budget in the shared
/// «Проекты» changed by Gleb and by the person. Choosing only removes the pair.
@MainActor final class FilesTwoDemo: FilesTwoBackend {
    private var pairs: [FilesTwoPair]

    init() { pairs = [Self.notes(Self.now), Self.budget(Self.now)] }
    /// One moment for every demonstration of a run: «Позже» remembers the sides' times.
    private static let now = Int64(Date().timeIntervalSince1970)

    /// The notes at the top of «Файлы», changed here and on Ann's MacBook.
    static func notes(_ now: Int64) -> FilesTwoPair {
        let name = "Meeting Notes", copy = "Meeting Notes (conflicted copy from Anna’s MacBook)"
        return FilesTwoPair(
            original: FilesTwoSide(item: "demo-two-1", name: "\(name).txt", size: 4_200, at: now - 20 * 60, account: nil, mine: true, entry: "\(name).txt"),
            copy: FilesTwoSide(item: "demo-two-1c", name: "\(copy).txt", size: 4_600, at: now - 12 * 60, account: nil, mine: false, entry: "\(copy).txt"),
            since: UInt64(now - 12 * 60))
    }

    /// The budget in the shared «Проекты», changed by Gleb and by the person.
    static func budget(_ now: Int64) -> FilesTwoPair {
        let folder = "Projects", name = "Budget 2027"
        let copy = "\(name) (conflicted copy from iPhone)"
        return FilesTwoPair(
            original: FilesTwoSide(item: "demo-two-2", name: "\(name).xlsx", size: 96_000, at: now - 3 * 86_400, account: "demo-gleb", mine: false,
                                   entry: "\(folder)/\(name).xlsx"),
            copy: FilesTwoSide(item: "demo-two-2c", name: "\(copy).xlsx", size: 97_500, at: now - 2 * 86_400, account: "demo-me", mine: true,
                               entry: "\(folder)/\(copy).xlsx"),
            since: UInt64(now - 2 * 86_400))
    }

    func twoVersions() async -> [FilesTwoPair]? { pairs }
    /// Tests only: the choice gets no answer in time (FilesLate).
    var unanswered = false
    func keepVersion(copy: String, keep: String) async -> FilesTwoReply {
        if unanswered { FilesLate.watching?.mark(); return .offline }
        pairs.removeAll { $0.id == copy }
        return .done
    }
}
