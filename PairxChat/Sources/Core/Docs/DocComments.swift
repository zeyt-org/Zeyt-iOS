import Combine
import Foundation

/// Where an account document's comment events go (DocNetDocument): each change becomes a signed event of the thread.
/// `target` is the entry's id (its record's hash) for an edit or a delete.
@MainActor public protocol DocCommentSink: AnyObject {
    func comment(_ event: DocEvent, thread: String, target: String?, text: String, mentions: [String])
}

/// A person who can be mentioned with «@» in a comment: people with access first, then Zeyt contacts.
public struct DocMentionCandidate: Identifiable, Equatable, Sendable {
    public var id: String          // account
    public var name: String
    public var seed: Int
    /// Has access to the document; without it a mention asks «Дать доступ и упомянуть» / «Упомянуть без доступа».
    public var hasAccess: Bool
    public init(id: String, name: String, seed: Int, hasAccess: Bool) { self.id = id; self.name = name; self.seed = seed; self.hasAccess = hasAccess }
}

/// A document's comment threads, the same for the iPhone and the Mac: the panel or sheet only shows
/// this and calls it. Anchors live in the text (`DocTextModel.addAnchor` with the thread's 16 bytes); entries
/// are the thread's events (`DocSession.writeComment`, later — the demonstration keeps them here).
@MainActor public final class DocComments: ObservableObject {
    @Published public private(set) var threads: [DocCommentThread]
    /// The thread at the caret or chosen in the panel.
    @Published public var activeThread: String?
    /// A new thread being written: its anchor exists, its first entry not yet.
    @Published public private(set) var draftAnchor: String?
    /// The thread whose reply field should take the keyboard.
    @Published public var replyFocus: String?

    public let me: DocCoauthor
    private let text: DocTextModel
    /// Called after the text changed (an anchor added or removed): the editor applies the model's changes.
    public var onTextChange: () -> Void = {}
    /// An account document's events; nil in the demonstration, where the threads live here only.
    public weak var sink: DocCommentSink?

    /// The threads as the document's events fold them (an account document, after each comment record). A thread
    /// being written here and not yet sent stays.
    public func replace(threads folded: [DocCommentThread]) {
        var next = folded
        if let draft = draftAnchor, !next.contains(where: { $0.id == draft }), let local = threads.first(where: { $0.id == draft }) { next.append(local) }
        threads = next
    }

    public init(text: DocTextModel, threads: [DocCommentThread], me: DocCoauthor) {
        self.text = text
        self.threads = threads
        self.me = me
    }

    // MARK: Writing

    /// A new thread over `[from, to)`: an anchor with a fresh 16-byte thread id; returns the id (= the anchor's).
    @discardableResult
    public func begin(from: UInt32, to: UInt32) -> String? {
        guard to > from else { return nil }
        var thread = Data(count: 16)
        for i in 0..<16 { thread[i] = UInt8.random(in: 0...255) }
        guard let id = try? text.addAnchor(from: from, to: to, thread: thread) else { return nil }
        onTextChange()
        draftAnchor = id
        activeThread = id
        return id
    }

    /// The draft closed without a word: its anchor goes.
    public func cancelDraft() {
        if let id = draftAnchor { try? text.removeAnchor(id: id); onTextChange() }
        draftAnchor = nil
    }

    /// The first entry of a draft or a reply. Mentions are the accounts named with «@» (`mentions(in:among:)`).
    public func send(_ message: String, to thread: String, mentions: [String] = []) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let entry = DocCommentThread.Entry(id: UUID().uuidString, author: me.name, authorSeed: me.seed, text: trimmed, at: Date(), edited: false,
                                           account: sink == nil ? nil : me.id)
        let isNew = !threads.contains { $0.id == thread && !$0.entries.isEmpty }
        sink?.comment(isNew ? .create : .reply, thread: thread, target: nil, text: trimmed, mentions: mentions)
        if let index = threads.firstIndex(where: { $0.id == thread }) {
            threads[index].entries.append(entry)
        } else {
            threads.append(DocCommentThread(id: thread, entries: [entry], resolved: false))
        }
        if draftAnchor == thread { draftAnchor = nil }
    }

    /// «Изменить» on my own entry.
    public func edit(_ entry: String, in thread: String, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let t = threads.firstIndex(where: { $0.id == thread }),
              let e = threads[t].entries.firstIndex(where: { $0.id == entry }) else { return }
        threads[t].entries[e].text = trimmed
        threads[t].entries[e].edited = true
        sink?.comment(.edit, thread: thread, target: entry, text: trimmed, mentions: [])
    }

    /// «Удалить»: the entry goes; a thread with nothing left goes with its anchor.
    public func delete(_ entry: String, in thread: String) {
        guard let t = threads.firstIndex(where: { $0.id == thread }) else { return }
        sink?.comment(.delete, thread: thread, target: entry, text: "", mentions: [])
        threads[t].entries.removeAll { $0.id == entry }
        if threads[t].entries.isEmpty {
            threads.remove(at: t)
            try? text.removeAnchor(id: thread)
            onTextChange()
        }
    }

    /// «Решено» / «Открыть снова».
    public func resolve(_ thread: String, _ resolved: Bool) {
        guard let index = threads.firstIndex(where: { $0.id == thread }) else { return }
        sink?.comment(resolved ? .resolve : .reopen, thread: thread, target: nil, text: "", mentions: [])
        threads[index].resolved = resolved
        if resolved, activeThread == thread { activeThread = nil }
    }

    /// Mine: «Изменить» and «Удалить» show only on these.
    public func isMine(_ entry: DocCommentThread.Entry) -> Bool { entry.account.map { $0 == me.id } ?? (entry.author == me.name) }

    // MARK: Reading

    /// The first range of a thread's anchor in the text (UTF-16).
    public func range(of thread: String) -> NSRange? {
        guard let r = text.anchors().first(where: { $0.id == thread })?.ranges.first else { return nil }
        return NSRange(location: Int(r.from), length: Int(r.to - r.from))
    }

    /// Where a thread's anchor starts: the panel's order.
    public func position(of thread: String) -> Int { range(of: thread)?.location ?? .max }

    /// The anchored words, for the card's quote.
    public func quote(of thread: String) -> String {
        guard let r = range(of: thread), let runs = try? text.runsIn(from: UInt32(r.location), to: UInt32(NSMaxRange(r))) else { return "" }
        return runs.map(\.text).joined().replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Open or resolved threads in the order of their text.
    public func ordered(resolved: Bool) -> [DocCommentThread] {
        // The anchors are read once: reading them walks the whole document, and the sort asked for them at every
        // comparison. A thread's place is its first anchor's first range, as `position(of:)` says.
        var places: [String: Int] = [:], seen = Set<String>()
        for anchor in text.anchors() where seen.insert(anchor.id).inserted {
            if let first = anchor.ranges.first { places[anchor.id] = Int(first.from) }
        }
        return threads.filter { $0.resolved == resolved }.sorted { (places[$0.id] ?? .max) < (places[$1.id] ?? .max) }
    }

    /// The next (`step` 1) or previous (−1) open thread from the active one, wrapping around; nil without threads.
    public func step(_ step: Int) -> String? {
        let open = ordered(resolved: false)
        guard !open.isEmpty else { return nil }
        let current = open.firstIndex { $0.id == activeThread }
        let next = current.map { ($0 + step + open.count) % open.count } ?? (step > 0 ? 0 : open.count - 1)
        return open[next].id
    }

    // MARK: Mentions

    /// The word being typed after «@» at the caret (UTF-16), or nil when the caret is not in a mention.
    public static func mentionQuery(in text: String, caret: Int) -> String? {
        let ns = text as NSString
        guard caret <= ns.length else { return nil }
        var i = caret
        while i > 0 {
            let c = ns.character(at: i - 1)
            if c == 64 /* @ */ {
                // «@» starts a mention at the start or after a space or an opening bracket.
                if i == 1 || [32, 10, 40, 0xAB].contains(ns.character(at: i - 2)) { return ns.substring(with: NSRange(location: i, length: caret - i)) }
                return nil
            }
            if c == 32 || c == 10 { return nil }
            i -= 1
        }
        return nil
    }

    /// Candidates for a query: people with access first, then contacts; by name, case and «ё» ignored.
    public static func candidates(_ query: String, among people: [DocMentionCandidate], limit: Int = 8) -> [DocMentionCandidate] {
        func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let q = fold(query)
        let found = people.filter { q.isEmpty || fold($0.name).hasPrefix(q) || fold($0.name).contains(" " + q) }
        return Array((found.filter(\.hasAccess) + found.filter { !$0.hasAccess }).prefix(limit))
    }

    /// The accounts mentioned in a finished text: «@Имя» of people among `people` (longest names first).
    public static func mentions(in text: String, among people: [DocMentionCandidate]) -> [DocMentionCandidate] {
        // Longest names first, each taken out once found: «@Аня Смирнова» is not also «@Аня».
        var rest = text
        var out: [DocMentionCandidate] = []
        for person in people.sorted(by: { $0.name.count > $1.name.count }) where rest.contains("@" + person.name) && !out.contains(person) {
            out.append(person)
            rest = rest.replacingOccurrences(of: "@" + person.name, with: " ")
        }
        return out
    }

    /// Who is mentioned without access: the sheet «У Бориса нет доступа к документу» asks before sending.
    public static func withoutAccess(_ mentioned: [DocMentionCandidate]) -> [DocMentionCandidate] { mentioned.filter { !$0.hasAccess } }
}
