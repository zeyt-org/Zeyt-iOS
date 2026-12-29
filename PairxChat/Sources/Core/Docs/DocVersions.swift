import Combine
import Foundation

// «Прежние версии»: the list, its days and labels, the chosen version's text and
// «Показать изменения», restore, copy and names — shared by the iPhone and the Mac; the screens only show it.
// A version is a snapshot: the source lists snapshots and named versions as the server has them.

/// One version in the list.
public struct DocVersionItem: Identifiable, Equatable, Sendable {
    public var id: String
    /// When the edits it closes were made (the snapshot's time, by the server).
    public var at: Date
    /// Who edited in this session, as names.
    public var authors: [String]
    /// «Назвать версию»: named ones stay, at the top.
    public var name: String?
    /// A newcomer's snapshot: «Автор снимка: Аня» — the history before it is that person's word.
    public var snapshotAuthor: String?
    /// The document as it is now (the first row, nothing to restore).
    public var isCurrent: Bool
    public init(id: String, at: Date, authors: [String], name: String? = nil, snapshotAuthor: String? = nil, isCurrent: Bool = false) {
        self.id = id; self.at = at; self.authors = authors; self.name = name; self.snapshotAuthor = snapshotAuthor; self.isCurrent = isCurrent
    }
}

/// A piece of «Показать изменения» with its author (the model's DocRedline, peer → person by the source).
public struct DocRedlinePiece: Equatable, Sendable {
    public enum Mark: Equatable, Sendable { case kept, inserted, deleted }
    public var text: String
    public var mark: Mark
    /// nil: unknown author (a newcomer's history, an unbound node) — drawn in a neutral colour.
    public var author: DocCoauthor?
    public init(text: String, mark: Mark, author: DocCoauthor?) { self.text = text; self.mark = mark; self.author = author }
}

/// An earlier version, read only (the model's DocVersionView).
public protocol DocVersionReading: AnyObject {
    func runs() -> [DocRun]
    func table(id: String) -> DocTable?
    func image(id: String) -> DocImage?
    /// «Показать изменения» from the version before it to this one.
    func changes() throws -> [DocRedlinePiece]
}

/// Where the versions come from: the document's stream and the model (DocText), or the demonstration.
@MainActor public protocol DocVersionSource: AnyObject {
    func versions() -> [DocVersionItem]
    func open(_ id: String) throws -> DocVersionReading
    /// «Восстановить эту версию»: a new edit on top of the document, seen by co-authors, one step of undo.
    func restore(_ id: String) throws
    /// «Сохранить копию»: a new document with this version's text (its runs; the source writes the state).
    func copy(_ id: String) throws -> DocTextModel
    /// «Назвать версию» (1–128 characters, one line) or nil to take the name off.
    func name(_ id: String, _ name: String?) throws
}

@MainActor public final class DocVersions: ObservableObject {
    @Published public private(set) var items: [DocVersionItem] = []
    @Published public var selected: String? { didSet { if selected != oldValue { read() } } }
    @Published public var showChanges = false { didSet { if showChanges != oldValue { read() } } }
    /// The chosen version: its text, or its changes when «Показать изменения» is on.
    @Published public private(set) var reading: DocVersionReading?
    @Published public private(set) var changes: [DocRedlinePiece] = []
    @Published public private(set) var failed = false

    public let source: DocVersionSource

    public init(source: DocVersionSource) {
        self.source = source
        reload()
    }

    public func reload() {
        items = source.versions().sorted { a, b in a.isCurrent != b.isCurrent ? a.isCurrent : a.at > b.at }
        if selected == nil || !items.contains(where: { $0.id == selected }) { selected = items.first { !$0.isCurrent }?.id ?? items.first?.id }
        read()
    }

    private func read() {
        guard let id = selected else { reading = nil; changes = []; return }
        do {
            let r = try source.open(id)
            reading = r
            changes = showChanges ? try r.changes() : []
            failed = false
        } catch {
            reading = nil; changes = []; failed = true
        }
    }

    public var selectedItem: DocVersionItem? { items.first { $0.id == selected } }

    // MARK: The list

    public struct Section: Identifiable, Equatable {
        public var id: String { title }
        public var title: String
        public var items: [DocVersionItem]
    }

    /// Named versions first, then the rest by day («Сегодня», «Вчера», «2 декабря»), newest first; the current
    /// document is the first row of its day.
    public func sections(now: Date = Date(), calendar: Calendar = .current, locale: Locale = AppLanguage.locale) -> [Section] {
        var out: [Section] = []
        let named = items.filter { $0.name != nil && !$0.isCurrent }
        if !named.isEmpty { out.append(Section(title: Strings.DocsVersions.named, items: named)) }
        var days: [(Date, [DocVersionItem])] = []
        for item in items where item.name == nil || item.isCurrent {
            let day = calendar.startOfDay(for: item.at)
            if let i = days.firstIndex(where: { $0.0 == day }) { days[i].1.append(item) } else { days.append((day, [item])) }
        }
        let format = DateFormatter()
        format.locale = locale
        format.doesRelativeDateFormatting = true
        format.dateStyle = .medium
        format.timeStyle = .none
        let plain = DateFormatter()
        plain.locale = locale
        plain.setLocalizedDateFormatFromTemplate(calendar.component(.year, from: now) == calendar.component(.year, from: Date()) ? "dMMMM" : "dMMMMy")
        for (day, list) in days.sorted(by: { $0.0 > $1.0 }) {
            let relative = calendar.isDateInToday(day) || calendar.isDateInYesterday(day)
            let title = relative ? format.string(from: day) : plain.string(from: day)
            out.append(Section(title: title.prefix(1).uppercased() + title.dropFirst(), items: list))
        }
        return out
    }

    /// «14:20 · Аня, Борис»: the time and who edited (the day is the section's).
    public static func label(_ item: DocVersionItem, locale: Locale = AppLanguage.locale) -> String {
        if item.isCurrent { return Strings.DocsVersions.current }
        let time = DateFormatter()
        time.locale = locale
        time.dateStyle = .none
        time.timeStyle = .short
        let who = item.authors.isEmpty ? "" : " · " + item.authors.joined(separator: ", ")
        return time.string(from: item.at) + who
    }

    /// The day and time in a copy's name, in numbers as the region writes them («, 14:20»): short enough for a
    /// row of «Файлы» to show it whole, the year kept (a file's name outlives the year), the time as the version's row
    /// says it (`label`).
    public static func copyDay(_ item: DocVersionItem, locale: Locale = AppLanguage.locale) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate("dMyjmm")
        // A file's name has no «/» (the US writes 12/5/2026).
        return f.string(from: item.at).replacingOccurrences(of: "/", with: "-")
    }

    /// «Документ станет таким, как 2 декабря в 14:20. Нынешний вариант останется в прежних версиях.»
    public static func restoreNote(_ item: DocVersionItem, locale: Locale = AppLanguage.locale) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.dateStyle = .long
        f.timeStyle = .short
        return Strings.DocsVersions.restoreNote(f.string(from: item.at))
    }

    /// A version's name: one line, 1–128 characters after trimming; nil when it does not fit.
    public static func cleanName(_ text: String) -> String? {
        let one = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return one.isEmpty || one.count > 128 ? nil : one
    }

    // MARK: Actions

    public func restore() throws {
        guard let id = selected, selectedItem?.isCurrent == false else { return }
        try source.restore(id)
        reload()
    }

    public func copy() throws -> DocTextModel? {
        guard let id = selected else { return nil }
        return try source.copy(id)
    }

    public func name(_ text: String?) throws {
        guard let id = selected else { return }
        try source.name(id, text.flatMap(Self.cleanName))
        reload()
    }
}

/// A word-level diff for the demonstration's «Показать изменения» (shortest edit script over words and spaces).
enum DocRedlineDiff {
    static func tokens(_ s: String) -> [String] {
        var out: [String] = []
        var current = ""
        for ch in s {
            let space = ch == " " || ch == "\n"
            if space { if !current.isEmpty { out.append(current); current = "" }; out.append(String(ch)) } else { current.append(ch) }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    /// Paragraphs first (a paragraph only in one of them is inserted or deleted whole, in its place), then words inside a
    /// paragraph that changed: a deleted sentence stays at the end of its own paragraph, not among the next one's words.
    static func words(from old: String, to new: String, author: DocCoauthor?) -> [DocRedlinePiece] {
        func paragraphs(_ s: String) -> [String] {
            var out: [String] = [], current = ""
            for ch in s { current.append(ch); if ch == "\n" { out.append(current); current = "" } }
            if !current.isEmpty { out.append(current) }
            return out
        }
        var out: [DocRedlinePiece] = []
        func add(_ text: String, _ mark: DocRedlinePiece.Mark) {
            guard !text.isEmpty else { return }
            if let last = out.last, last.mark == mark { out[out.count - 1].text += text }
            else { out.append(DocRedlinePiece(text: text, mark: mark, author: mark == .kept ? nil : author)) }
        }
        let a = paragraphs(old), b = paragraphs(new)
        for step in lcs(a, b) {
            switch step {
            case .kept(let i, _): add(a[i], .kept)
            case .inserted(let j): add(b[j], .inserted)
            case .deleted(let i): add(a[i], .deleted)
            case .changed(let i, let j):
                // The same paragraph edited: by words, its line break kept.
                for piece in tokensDiff(a[i], b[j]) { add(piece.text, piece.mark) }
            }
        }
        return out
    }

    private enum Step { case kept(Int, Int), inserted(Int), deleted(Int), changed(Int, Int) }

    /// Paragraph alignment: equal ones kept; a deleted and an inserted one side by side that share most words are one
    /// changed paragraph.
    private static func lcs(_ a: [String], _ b: [String]) -> [Step] {
        var t = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                t[i][j] = a[i] == b[j] ? t[i + 1][j + 1] + 1 : max(t[i + 1][j], t[i][j + 1])
            }
        }
        var steps: [Step] = [], i = 0, j = 0
        func similar(_ x: String, _ y: String) -> Bool {
            let wx = Set(tokens(x).filter { $0 != " " && $0 != "\n" }), wy = Set(tokens(y).filter { $0 != " " && $0 != "\n" })
            guard !wx.isEmpty, !wy.isEmpty else { return false }
            return Double(wx.intersection(wy).count) / Double(max(wx.count, wy.count)) >= 0.5
        }
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] { steps.append(.kept(i, j)); i += 1; j += 1 }
            else if i < a.count, j < b.count, t[i + 1][j] == t[i][j + 1], similar(a[i], b[j]) { steps.append(.changed(i, j)); i += 1; j += 1 }
            else if j < b.count, i == a.count || t[i][j + 1] >= t[i + 1][j] { steps.append(.inserted(j)); j += 1 }
            else { steps.append(.deleted(i)); i += 1 }
        }
        return steps
    }

    private static func tokensDiff(_ old: String, _ new: String) -> [(text: String, mark: DocRedlinePiece.Mark)] {
        let a = tokens(old), b = tokens(new)
        var t = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                t[i][j] = a[i] == b[j] ? t[i + 1][j + 1] + 1 : max(t[i + 1][j], t[i][j + 1])
            }
        }
        var out: [(text: String, mark: DocRedlinePiece.Mark)] = [], i = 0, j = 0
        // Deletions before insertions at one place: «3 %» struck, then «2 %».
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, a[i] == b[j] { out.append((b[j], .kept)); i += 1; j += 1 }
            else if i < a.count, j == b.count || t[i + 1][j] >= t[i][j + 1] { out.append((a[i], .deleted)); i += 1 }
            else { out.append((b[j], .inserted)); j += 1 }
        }
        return out
    }
}
