import Foundation

/// A person in the document now: the presence of another device (`DocSeen`) with the name the app knows.
public struct DocCoauthor: Identifiable, Equatable, Sendable {
    public var id: String          // account
    public var name: String
    /// `Palette.tone` seed: the person's muted avatar colour.
    public var seed: Int
    /// `DocText.cursor` of the caret and of the selection's other end (equal: no selection).
    public var caret: Data?
    public var anchor: Data?
    /// When the caret last moved: the name label shows for 2 s after (UX 3.6).
    public var moved: Date
    public init(id: String, name: String, seed: Int, caret: Data? = nil, anchor: Data? = nil, moved: Date = .distantPast) {
        self.id = id; self.name = name; self.seed = seed; self.caret = caret; self.anchor = anchor; self.moved = moved
    }
}

/// A comment thread as the panel shows it: the fold of its signed events (`DocThread`), tied to an anchor of the text.
public struct DocCommentThread: Identifiable, Equatable, Sendable {
    public struct Entry: Identifiable, Equatable, Sendable {
        public var id: String
        public var author: String
        public var authorSeed: Int
        public var text: String
        public var at: Date
        public var edited: Bool
        /// The author's account, for an account document's entries (whose `id` is the record's hash in hex).
        public var account: String? = nil
        /// Brought by a move: the name of who moved it — the author and time are that person's word.
        public var carriedBy: String? = nil
        /// From an imported Word file: the name the file gives, never an account; nil without one.
        public var fileAuthor: String? = nil
        /// The file's date of it (`w:date`), shown without a time.
        public var fileDate: Date? = nil
    }
    /// The anchor's id: the thread's 16 bytes as 32 hex digits (`DocText.addAnchor`: DocThread.id == anchor id).
    public var id: String
    public var entries: [Entry]
    public var resolved: Bool
}

/// A comment's time: today only the time («7:21»), then «вчера, 7:21», «2 дек., 7:21»,
/// in an earlier year «2 дек. 2025»; `full` for the tooltip and VoiceOver. The system's formatters in the app's language.
public enum DocCommentTime {
    public static func short(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = AppLanguage.locale) -> String {
        let time = DateFormatter()
        time.locale = locale
        time.dateStyle = .none
        time.timeStyle = .short
        if calendar.isDate(date, inSameDayAs: now) { return time.string(from: date) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            let day = DateFormatter()
            day.locale = locale
            day.dateStyle = .medium
            day.timeStyle = .none
            day.doesRelativeDateFormatting = true
            // «вчера, 7:21»: the relative word in the middle of a line is lower-case in Russian.
            let word = day.string(from: date)
            let shown = locale.language.languageCode?.identifier == "ru" ? word.lowercased(with: locale) : word
            return shown + ", " + time.string(from: date)
        }
        let day = DateFormatter()
        day.locale = locale
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            day.setLocalizedDateFormatFromTemplate("dMMM")
            return day.string(from: date) + ", " + time.string(from: date)
        }
        day.setLocalizedDateFormatFromTemplate("dMMMy")
        return day.string(from: date)
    }

    public static func full(_ date: Date, locale: Locale = AppLanguage.locale) -> String {
        let f = DateFormatter()
        f.locale = locale
        f.dateStyle = .full
        f.timeStyle = .short
        return f.string(from: date)
    }
}

/// The demonstration's document: every kind of content the editor shows, two co-authors and two comment
/// threads, in the app's language, without the network. Shared by the iPhone and the Mac.
public enum DocDemo {
    public static let me = DocCoauthor(id: "demo-me", name: DemoText.selfName, seed: 0)
    public static var anna: DocCoauthor { DocCoauthor(id: "demo-anna", name: "Anna", seed: 3) }
    public static var boris: DocCoauthor { DocCoauthor(id: "demo-boris", name: "Boris", seed: 5) }

    public static var title: String { "Quarterly report" }
    /// What Anna types in the demonstration — and the sentence Boris took out of «До совета» (the versions).
    static var boardPhrase: String { " The board meets on the 20th." }
    /// The demonstration's two threads (16-byte ids, as hex).
    public static let growthThread = "000000000000000000000000000000a1"
    public static let planThread = "000000000000000000000000000000a2"

    /// The document and its comment threads.
    public static func make() -> (text: DocTextStub, threads: [DocCommentThread]) {
        func p(_ text: String, _ attrs: DocAttrs = .plain) -> DocRun { DocRun(text: text, attrs: attrs) }
        func end(_ kind: DocBlockKind = .paragraph, depth: UInt8 = 0, list: String? = nil) -> DocRun {
            DocRun(text: "\n", attrs: DocAttrs.with(block: DocBlock(kind: kind, depth: depth, list: list)))
        }
        let highlights = "000000000000000000000000000000b1", plan = "000000000000000000000000000000b2", tasks = "000000000000000000000000000000b3"
        let bold = DocAttrs.with(bold: true), italic = DocAttrs.with(italic: true)
        let marked = DocAttrs.with(highlight: .yellow), underlined = DocAttrs.with(underline: true)
        let growth = DocAttrs.with(comments: [growthThread]), planned = DocAttrs.with(comments: [planThread])
        let runs: [DocRun] = [
            p(title), end(.heading(level: 1)),
            p("Revenue grew by "), DocRun(text: "12\u{00A0}%", attrs: DocAttrs.with(bold: true, comments: [growthThread])),
            DocRun(text: " over the quarter", attrs: growth),
            p(", mostly thanks to the new subscriptions. Details are in the "),
            DocRun(text: "team's notes", attrs: DocAttrs.with(link: "https://zeyt.org")), p("."), end(),
            p("The numbers below are "), p("preliminary", italic), p(" until the close of the month."), end(),
            p("The goal for the year is "), p("reached", marked), p(" ahead of "), p("schedule", underlined), p("."), end(),
            p("“Grow calmly: every subscriber stays.”"), end(.quote),
            p("Highlights"), end(.heading(level: 2)),
            p("Subscriptions: "), p("+18\u{00A0}%", bold), end(.bullet, list: highlights),
            p("Returns fell to 2\u{00A0}%"), end(.bullet, list: highlights),
            p("Support answers within an hour"), end(.bullet, depth: 1, list: highlights),
            p("Plan for the next quarter"), end(.heading(level: 2)),
            p("Open the second office"), end(.numbered, list: plan),
            DocRun(text: "Hire two engineers", attrs: planned), end(.numbered, list: plan),
            p("Send the report to the board"), end(.task(done: true), list: tasks),
            p("Check the numbers with accounting"), end(.task(done: false), list: tasks),
            p("Formula of the plan"), end(.heading(level: 3)),
            p("revenue = subscribers × price"), end(.code),
            p("growth  = revenue / last − 1"), end(.code),
            DocRun(text: "\u{FFFC}", attrs: DocAttrs.with(object: .divider)), end(),
            p("By month"), end(.heading(level: 3)),
            DocRun(text: "\u{FFFC}", attrs: DocAttrs.with(object: .table(id: "t-months"))), end(),
            DocRun(text: "\u{FFFC}", attrs: DocAttrs.with(object: .image(id: "i-desk"))), end(),
            p("Next review: in January."), DocRun(text: "\n", attrs: DocAttrs.with(block: .paragraph, align: .center)),
        ]
        let text = DocTextStub(runs: runs)
        text.seedTable(id: "t-months", cells: [
            ["Month", "Revenue", "Change"],
            ["October", "1\u{00A0}240\u{00A0}000", "+4\u{00A0}%"],
            ["November", "1\u{00A0}310\u{00A0}000", "+6\u{00A0}%"],
        ])
        let photo = DemoPhoto.desk
        text.seedImage(id: "i-desk", image: DocImageRef(blob: "demo:\(photo.rawValue)", mime: "image/jpeg", width: UInt32(photo.size.width), height: UInt32(photo.size.height), alt: "The team's desk"))
        let now = Date()
        let threads = [
            DocCommentThread(id: growthThread, entries: [
                .init(id: "e1", author: anna.name, authorSeed: anna.seed, text: "Is this before or after returns?", at: Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now, edited: false),
                .init(id: "e2", author: boris.name, authorSeed: boris.seed, text: "After. I'll add a footnote.", at: now.addingTimeInterval(-3_600 * 2), edited: false),
                .init(id: "e2b", author: me.name, authorSeed: me.seed, text: "Thanks, then it stays as is.", at: now.addingTimeInterval(-60 * 40), edited: false),
            ], resolved: false),
            DocCommentThread(id: planThread, entries: [
                .init(id: "e3", author: boris.name, authorSeed: boris.seed, text: "Two or three? Let's decide on Friday.", at: Calendar.current.date(byAdding: .day, value: -6, to: now) ?? now, edited: false),
            ], resolved: false),
        ]
        return (text, threads)
    }

    /// The co-authors' demonstration: Anna types into the second paragraph a letter at a time, Boris moves his
    /// selection over the list. `step()` is called by the editor every 150 ms and makes at most one edit.
    public final class Script {
        public private(set) var coauthors: [DocCoauthor]
        private let text: DocTextStub
        private var tick = 0
        private var typed = 0
        private var phrase: [String] { DocDemo.boardPhrase.map(String.init) }

        public init(text: DocTextStub) {
            self.text = text
            coauthors = [anna, boris]
            place()
        }

        /// The starting places: Anna at the end of the second paragraph, Boris over «Returns…».
        private func place() {
            let plain = text.plainText() as NSString
            let second = plain.range(of: "the month.")
            if second.location != NSNotFound, let c = try? text.cursor(at: UInt32(NSMaxRange(second)), before: true) {
                coauthors[0].caret = c; coauthors[0].anchor = c; coauthors[0].moved = Date()
            }
            let returns = plain.range(of: "Returns fell")
            if returns.location != NSNotFound,
               let a = try? text.cursor(at: UInt32(returns.location), before: false),
               let b = try? text.cursor(at: UInt32(NSMaxRange(returns)), before: true) {
                coauthors[1].anchor = a; coauthors[1].caret = b; coauthors[1].moved = Date()
            }
        }

        /// One step; true if the text or a cursor changed.
        @discardableResult
        public func step() -> Bool {
            tick += 1
            // Anna types her sentence, pauses, and types it again after a while (the label shows again).
            let cycle = tick % 260
            if cycle >= 20, cycle < 20 + phrase.count * 2, cycle % 2 == 0 {
                guard let caret = coauthors[0].caret, let at = text.resolve(cursor: caret) else { return false }
                let letter = phrase[typed % phrase.count]
                typed += 1
                text.remote { try? $0.replace(from: at, to: at, text: letter) }
                if let c = try? text.cursor(at: at + UInt32(letter.utf16.count), before: true) {
                    coauthors[0].caret = c; coauthors[0].anchor = c; coauthors[0].moved = Date()
                }
                return true
            }
            if cycle == 20 + phrase.count * 2 + 40 {
                // She takes her sentence away again, so the demonstration does not grow without end.
                guard let caret = coauthors[0].caret, let at = text.resolve(cursor: caret) else { return false }
                let length = UInt32(phrase.joined().utf16.count)
                if at >= length { text.remote { try? $0.replace(from: at - length, to: at, text: "") } }
                if let c = try? text.cursor(at: at >= length ? at - length : at, before: true) {
                    coauthors[0].caret = c; coauthors[0].anchor = c; coauthors[0].moved = Date()
                }
                return true
            }
            // Boris's selection grows and shrinks over the list item now and then.
            if tick % 60 == 30 {
                coauthors[1].moved = Date()
                return true
            }
            return false
        }
    }
}

/// Whether a storage node shows its document (FORMATS de9ad041): right after a restore from the bin the new node exists
/// before the storage has written its `zeyt.doc-id` again. Until then the screen waits («Документ открывается…»); only an
/// attribute that is there and names another document is «Документ не совпадает с файлом».
public enum DocBinding: Equatable, Sendable {
    case waiting, matches, mismatch

    /// `attribute`: the node's opened `zeyt.doc-id`, nil while it is not written; `docId`: the stream's.
    public static func state(attribute: Data?, docId: Data) -> DocBinding {
        guard let attribute else { return .waiting }
        return attribute == docId ? .matches : .mismatch
    }
}

public extension DocDemo {
    /// The demonstration's people for «@»: the co-authors with access, a contact without it.
    static var mentionable: [DocMentionCandidate] {
        [DocMentionCandidate(id: anna.id, name: anna.name, seed: anna.seed, hasAccess: true),
         DocMentionCandidate(id: boris.id, name: boris.name, seed: boris.seed, hasAccess: true),
         DocMentionCandidate(id: "demo-vera", name: "Vera", seed: 1, hasAccess: false)]
    }
}

// MARK: - The demonstration's versions

/// The demonstration's history: earlier states of the demo document by its co-authors, as a stand-in answers them.
/// With the model's versions in the bridge, this becomes replicas of DocText with their own nodes.
@MainActor public final class DocDemoVersions: DocVersionSource {
    private struct Version { var item: DocVersionItem; var runs: [DocRun]; var author: DocCoauthor? }
    private var list: [Version]
    private let text: DocTextStub

    public init(text: DocTextStub, now: Date = Date()) {
        self.text = text
        let calendar = Calendar.current
        let current = text.runs()
        // Earlier states: whole runs taken out (a sentence, a paragraph), as the co-authors wrote them in.
        func without(_ pieces: [String], from runs: [DocRun]) -> [DocRun] { runs.filter { !pieces.contains($0.text) } }
        func withoutParagraph(starting first: String, from runs: [DocRun]) -> [DocRun] {
            guard let start = runs.firstIndex(where: { $0.text == first }),
                  let end = runs[start...].firstIndex(where: { $0.text == "\n" }) else { return runs }
            return Array(runs[..<start] + runs[(end + 1)...])
        }
        let later = without([" ahead of ", "schedule"], from: current)
        // «До совета»: no goal paragraph yet, the returns at 3 %, a shorter heading and a sentence Борис took out later —
        // so «Показать изменения» of 09:40 has text added and deleted, in a heading and in a list.
        func replacing(_ old: String, _ new: String, in runs: [DocRun]) -> [DocRun] {
            runs.map { run in
                guard run.text.contains(old) else { return run }
                var changed = run
                changed.text = run.text.replacingOccurrences(of: old, with: new)
                return changed
            }
        }
        var early = withoutParagraph(starting: "The goal for the year is ", from: current)
        // (Made from the document's own words: the demonstration's texts are in the catalog's count, l10n-baseline.)
        early = replacing(" 2\u{00A0}%", " 3\u{00A0}%", in: early)
        if let heading = early.indices.filter({ if case .heading(level: 2)? = early[$0].attrs.block?.kind { return true }; return false }).dropFirst().first,
           let at = early[..<heading].lastIndex(where: { $0.attrs.block == nil && !$0.text.isEmpty }) {
            // The second heading one word shorter («План на квартал»).
            var words = early[at].text.split(separator: " ", omittingEmptySubsequences: false)
            if words.count >= 4 { words.remove(at: 2); early[at].text = words.joined(separator: " ") }
        }
        if let i = early.firstIndex(where: { $0.attrs.block == nil && $0.text.hasSuffix(".") && $0.text.hasPrefix(" ") }) {
            early[i].text += DocDemo.boardPhrase
        }
        let at = { (days: Int, hour: Int, minute: Int) -> Date in
            let day = calendar.date(byAdding: .day, value: -days, to: now) ?? now
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        }
        list = [
            Version(item: DocVersionItem(id: "now", at: now, authors: [], isCurrent: true), runs: current, author: nil),
            Version(item: DocVersionItem(id: "v3", at: at(0, 9, 40), authors: [DocDemo.boris.name]), runs: later, author: DocDemo.boris),
            Version(item: DocVersionItem(id: "v2", at: at(1, 18, 5), authors: [DocDemo.anna.name, DocDemo.boris.name],
                                         name: "Before the board"), runs: early, author: DocDemo.anna),
            Version(item: DocVersionItem(id: "v1", at: at(6, 11, 20), authors: [DocDemo.anna.name], snapshotAuthor: DocDemo.anna.name),
                    runs: withoutParagraph(starting: "Highlights", from: early), author: DocDemo.anna),
        ]
    }

    public func versions() -> [DocVersionItem] { list.map(\.item) }

    public func open(_ id: String) throws -> DocVersionReading {
        guard let i = list.firstIndex(where: { $0.item.id == id }) else { throw DocModelError.NoSuchObject(id: id) }
        let before = i + 1 < list.count ? list[i + 1].runs : []
        let runs = id == "now" ? text.runs() : list[i].runs
        return DemoReading(runs: runs, before: before, author: list[i].author ?? DocDemo.me, text: text)
    }

    public func restore(_ id: String) throws {
        guard let v = list.first(where: { $0.item.id == id }), !v.item.isCurrent else { return }
        try text.replaceAll(with: v.runs)
    }

    public func copy(_ id: String) throws -> DocTextModel {
        let reading = try open(id)
        return DocTextStub(runs: reading.runs())
    }

    public func name(_ id: String, _ name: String?) throws {
        guard let i = list.firstIndex(where: { $0.item.id == id }) else { return }
        list[i].item.name = name
    }

    /// A demonstration version: its runs, and its changes against the one before by words (the model's are by
    /// characters and nodes).
    private final class DemoReading: DocVersionReading {
        let all: [DocRun]
        let before: [DocRun]
        let author: DocCoauthor
        weak var text: DocTextStub?
        init(runs: [DocRun], before: [DocRun], author: DocCoauthor, text: DocTextStub) { all = runs; self.before = before; self.author = author; self.text = text }
        func runs() -> [DocRun] { all }
        func table(id: String) -> DocTable? { text?.table(id: id) }
        func image(id: String) -> DocImage? { text?.image(id: id) }
        func changes() throws -> [DocRedlinePiece] { DocRedlineDiff.words(from: before.map(\.text).joined(), to: all.map(\.text).joined(), author: author) }
    }
}
