import UIKit

// MARK: - Model

/// One formatting run of a message. Offsets are UTF-16 code units.
struct MessageTextEntity: Equatable, Hashable {
    let range: NSRange
    let kind: Kind

    enum Kind: Equatable, Hashable {
        case bold, italic, underline, strikethrough, code, spoiler, blockQuote
        case pre(language: String?)
        case textUrl(url: String)
        case mention(userId: Int)
        case roleMention(roleId: Int)
    }
}

// In an extension, so that the memberwise init stays available.
extension MessageTextEntity {
    init?(_ run: TextEntity) {
        guard run.offset >= 0, run.length > 0 else { return nil }
        let kind: Kind
        switch run.type {
        case "bold": kind = .bold
        case "italic": kind = .italic
        case "underline": kind = .underline
        case "strikethrough": kind = .strikethrough
        case "spoiler": kind = .spoiler
        case "code": kind = .code
        case "blockquote": kind = .blockQuote
        case "pre": kind = .pre(language: run.language)
        case "text_link":
            guard let url = run.url else { return nil }
            kind = .textUrl(url: url)
        default: return nil
        }
        self.init(range: NSRange(location: run.offset, length: run.length), kind: kind)
    }

    /// The server's form. Mentions have none: they travel by other ways.
    var run: TextEntity? {
        func plain(_ type: String, url: String? = nil, language: String? = nil) -> TextEntity {
            TextEntity(type: type, offset: range.location, length: range.length, url: url, language: language)
        }
        switch kind {
        case .bold: return plain("bold")
        case .italic: return plain("italic")
        case .underline: return plain("underline")
        case .strikethrough: return plain("strikethrough")
        case .spoiler: return plain("spoiler")
        case .code: return plain("code")
        case .blockQuote: return plain("blockquote")
        case .pre(let language): return plain("pre", language: language?.isEmpty == true ? nil : language)
        case .textUrl(let url): return plain("text_link", url: url)
        case .mention, .roleMention: return nil
        }
    }
}

// MARK: - State keys

/// Keys that say what the text *is*. How it looks is always derived from them, never the other way round.
enum MessageTextAttributes {
    static let bold = NSAttributedString.Key("zeyt.format.bold")
    static let italic = NSAttributedString.Key("zeyt.format.italic")
    static let underline = NSAttributedString.Key("zeyt.format.underline")
    static let strikethrough = NSAttributedString.Key("zeyt.format.strikethrough")
    static let code = NSAttributedString.Key("zeyt.format.code")
    static let pre = NSAttributedString.Key("zeyt.format.pre")
    static let spoiler = NSAttributedString.Key("zeyt.format.spoiler")
    static let textUrl = NSAttributedString.Key("zeyt.format.textUrl")
    static let blockQuote = NSAttributedString.Key("zeyt.format.blockQuote")

    /// The order also settles ties in `MessageTextEntityGenerator`.
    fileprivate static let ordered = [blockQuote, pre, textUrl, spoiler, bold, italic, underline, strikethrough, code]
}

// MARK: - From state to look

/// The formatting that is in force on one stretch of text.
private struct FormatMarks {
    var bold = false
    var italic = false
    var underline = false
    var strikethrough = false
    var code = false
    var spoiler = false
    var blockQuote = false
    var preLanguage: String?     // "" is a block without a language, nil is no block
    var url: String?
    var mentionedUser: Int?
    var roleMention = false

    init() {}

    /// Reads the state keys of a character.
    init(_ attributes: [NSAttributedString.Key: Any]) {
        typealias Keys = MessageTextAttributes
        bold = attributes[Keys.bold] != nil
        italic = attributes[Keys.italic] != nil
        underline = attributes[Keys.underline] != nil
        strikethrough = attributes[Keys.strikethrough] != nil
        code = attributes[Keys.code] != nil
        spoiler = attributes[Keys.spoiler] != nil
        blockQuote = attributes[Keys.blockQuote] != nil
        if let value = attributes[Keys.pre] { preLanguage = value as? String ?? "" }
        url = attributes[Keys.textUrl] as? String
    }

    mutating func add(_ kind: MessageTextEntity.Kind) {
        switch kind {
        case .bold: bold = true
        case .italic: italic = true
        case .underline: underline = true
        case .strikethrough: strikethrough = true
        case .code: code = true
        case .spoiler: spoiler = true
        case .blockQuote: blockQuote = true
        case .pre(let language): preLanguage = language ?? ""
        case .textUrl(let address): url = address
        case .mention(let userId): mentionedUser = userId
        case .roleMention: roleMention = true
        }
    }

    var isBlock: Bool { blockQuote || preLanguage != nil }

    var stateAttributes: [NSAttributedString.Key: Any] {
        typealias Keys = MessageTextAttributes
        var state: [NSAttributedString.Key: Any] = [:]
        if bold { state[Keys.bold] = true }
        if italic { state[Keys.italic] = true }
        if underline { state[Keys.underline] = true }
        if strikethrough { state[Keys.strikethrough] = true }
        if code { state[Keys.code] = true }
        if spoiler { state[Keys.spoiler] = true }
        if blockQuote { state[Keys.blockQuote] = true }
        if let preLanguage { state[Keys.pre] = preLanguage }
        if let url { state[Keys.textUrl] = url }
        return state
    }
}

/// Turns marks into drawing attributes. Bubbles and the composer share it, so they cannot drift apart.
private struct FormatLook {
    let baseFont: UIFont
    let boldFont: UIFont
    let italicFont: UIFont
    let boldItalicFont: UIFont
    let monospaceFont: UIFont
    let baseColor: UIColor
    let linkColor: UIColor

    static let blockParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = 12
        style.headIndent = 12
        style.paragraphSpacingBefore = 4
        style.paragraphSpacing = 4
        return style
    }()

    var plain: [NSAttributedString.Key: Any] {
        [.font: baseFont, .foregroundColor: baseColor]
    }

    func attributes(for marks: FormatMarks) -> [NSAttributedString.Key: Any] {
        let isLinkColored = marks.url != nil || marks.mentionedUser != nil || marks.roleMention
        var look: [NSAttributedString.Key: Any] = [
            .font: font(for: marks),
            // A spoiler comes first: a link over it must not give its words away.
            .foregroundColor: marks.spoiler ? UIColor.clear : (isLinkColored ? linkColor : baseColor),
        ]
        // A link in the colour of the text could not be told from it without a line.
        let needsLinkLine = marks.url != nil && linkColor.isEqual(baseColor)
        if marks.underline || needsLinkLine { look[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if marks.strikethrough { look[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if marks.isBlock { look[.paragraphStyle] = Self.blockParagraph }
        if let link = link(for: marks) { look[.link] = link }
        return look
    }

    private func font(for marks: FormatMarks) -> UIFont {
        if marks.code || marks.preLanguage != nil { return monospaceFont }
        switch (marks.bold, marks.italic) {
        case (true, true): return boldItalicFont
        case (true, false): return boldFont
        case (false, true): return italicFont
        case (false, false): return baseFont
        }
    }

    private func link(for marks: FormatMarks) -> URL? {
        if let address = marks.url { return URL(string: address) }
        if let userId = marks.mentionedUser { return URL(string: "\(MessageTextRenderer.mentionScheme)://\(userId)") }
        return nil
    }
}

// MARK: - Rendering

enum MessageTextRenderer {
    static let mentionScheme = "pairx-mention"

    static func render(text: String, entities: [MessageTextEntity],
                       baseFont: UIFont, boldFont: UIFont, italicFont: UIFont, boldItalicFont: UIFont, monospaceFont: UIFont,
                       baseColor: UIColor, linkColor: UIColor,
                       revealedSpoilerRanges: [NSRange] = []) -> NSAttributedString {
        guard !text.isEmpty else { return NSAttributedString() }
        let look = FormatLook(baseFont: baseFont, boldFont: boldFont, italicFont: italicFont,
                              boldItalicFont: boldItalicFont, monospaceFont: monospaceFont,
                              baseColor: baseColor, linkColor: linkColor)
        let result = NSMutableAttributedString(string: text, attributes: look.plain)
        let spans = visibleSpans(entities, length: result.length, revealed: revealedSpoilerRanges)
        guard !spans.isEmpty else { return result }

        // Formatting can only change where a span starts or ends, so each piece between two such places
        // is styled once, however many spans overlap on it.
        let edges = Set(spans.flatMap { [$0.range.lowerBound, $0.range.upperBound] }).sorted()
        var upcoming = spans.sorted { $0.range.lowerBound < $1.range.lowerBound }[...]
        var active: [Span] = []
        result.beginEditing()
        for (start, end) in zip(edges, edges.dropFirst()) {
            active.removeAll { $0.range.upperBound <= start }
            while let next = upcoming.first, next.range.lowerBound <= start {
                active.append(next)
                upcoming.removeFirst()
            }
            guard !active.isEmpty else { continue }
            var marks = FormatMarks()
            for span in active { marks.add(span.kind) }
            let attributes = look.attributes(for: marks).merging(marks.stateAttributes) { drawn, _ in drawn }
            result.setAttributes(attributes, range: NSRange(location: start, length: end - start))
        }
        result.endEditing()
        return result
    }

    private struct Span {
        let range: Range<Int>
        let kind: MessageTextEntity.Kind
    }

    /// Entities cut to the text, without the broken ones and without revealed spoilers.
    private static func visibleSpans(_ entities: [MessageTextEntity], length: Int, revealed: [NSRange]) -> [Span] {
        entities.compactMap { entity in
            let start = entity.range.location
            guard start >= 0, start < length, entity.range.length > 0 else { return nil }
            // Subtraction, not addition: a hostile length must not overflow.
            let end = start + min(entity.range.length, length - start)
            if entity.kind == .spoiler,
               revealed.contains(where: { $0.location >= 0 && $0.location <= start && $0.length >= end - $0.location }) {
                return nil
            }
            return Span(range: start..<end, kind: entity.kind)
        }
    }
}

// MARK: - Attributed text <-> entities

enum MessageTextEntityGenerator {
    static func generate(from attributedText: NSAttributedString) -> [MessageTextEntity] {
        let everything = NSRange(location: 0, length: attributedText.length)
        var found: [(entity: MessageTextEntity, rank: Int)] = []
        for (rank, key) in MessageTextAttributes.ordered.enumerated() {
            attributedText.enumerateAttribute(key, in: everything) { value, range, _ in
                guard let value, let kind = kind(of: key, value: value) else { return }
                found.append((MessageTextEntity(range: range, kind: kind), rank))
            }
        }
        found.sort { left, right in
            let (a, b) = (left.entity.range, right.entity.range)
            if a.location != b.location { return a.location < b.location }
            if a.length != b.length { return a.length > b.length }
            return left.rank < right.rank
        }
        return found.map(\.entity)
    }

    static func stateAttributed(text: String, entities: [MessageTextEntity],
                                baseAttributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: baseAttributes)
        for entity in entities {
            let range = entity.range
            guard range.location >= 0, range.length > 0,
                  range.location <= result.length, range.length <= result.length - range.location else { continue }
            var marks = FormatMarks()
            marks.add(entity.kind)
            result.addAttributes(marks.stateAttributes, range: range)
        }
        return result
    }

    private static func kind(of key: NSAttributedString.Key, value: Any) -> MessageTextEntity.Kind? {
        switch key {
        case MessageTextAttributes.bold: return .bold
        case MessageTextAttributes.italic: return .italic
        case MessageTextAttributes.underline: return .underline
        case MessageTextAttributes.strikethrough: return .strikethrough
        case MessageTextAttributes.code: return .code
        case MessageTextAttributes.spoiler: return .spoiler
        case MessageTextAttributes.blockQuote: return .blockQuote
        case MessageTextAttributes.pre: return .pre(language: value as? String)
        case MessageTextAttributes.textUrl: return (value as? String).map { .textUrl(url: $0) }
        default: return nil
        }
    }
}

// MARK: - Composer

@MainActor
enum ComposerFormatter {
    struct Theme {
        let baseFont: UIFont
        let baseColor: UIColor
        let linkColor: UIColor
    }

    /// Makes the field look the way its state keys say. Only stretches that look wrong are touched, and in
    /// place: assigning the text anew would cost undo, the selection and a half-typed word.
    static func refreshAttributes(in textView: UITextView, theme: Theme) {
        let storage = textView.textStorage
        let look = makeLook(theme)
        let selection = textView.selectedRange
        let repairs = characterRepairs(in: storage, look: look) + paragraphRepairs(in: storage)
        if !repairs.isEmpty {
            storage.beginEditing()
            for repair in repairs {
                for key in repair.stale { storage.removeAttribute(key, range: repair.range) }
                storage.addAttributes(repair.wanted, range: repair.range)
            }
            storage.endEditing()
            if textView.selectedRange != selection { textView.selectedRange = selection }
        }
        refreshTypingAttributes(in: textView, theme: theme)
    }

    static func refreshTypingAttributes(in textView: UITextView, theme: Theme) {
        let storage = textView.textStorage
        let look = makeLook(theme)
        let caret = textView.selectedRange
        var wanted = look.plain
        if caret.length == 0, caret.location > 0, caret.location <= storage.length {
            let previous = storage.attributes(at: caret.location - 1, effectiveRange: nil)
            wanted = look.attributes(for: FormatMarks(previous))
            // New words become part of the link at the next refresh; until then its colour is enough.
            wanted[.link] = nil
            for key in MessageTextAttributes.ordered { wanted[key] = previous[key] }
        }
        // Setting them resets the keyboard's idea of the current word, so not without need.
        if !(textView.typingAttributes as NSDictionary).isEqual(wanted as NSDictionary) {
            textView.typingAttributes = wanted
        }
    }

    static func toggleAttribute(_ key: NSAttributedString.Key, value: Any = true, in textView: UITextView, theme: Theme) {
        guard let selection = selectedWords(in: textView) else { return }
        let words = NSMutableAttributedString(attributedString: textView.textStorage.attributedSubstring(from: selection))
        let all = NSRange(location: 0, length: words.length)
        var selected = selection
        if isPresent(key, throughout: all, of: words) {
            words.removeAttribute(key, range: all)
        } else {
            for rival in rivals(of: key) { words.removeAttribute(rival, range: all) }
            words.addAttribute(key, value: value, range: all)
            if key == MessageTextAttributes.blockQuote || key == MessageTextAttributes.pre {
                selected.location += separateParagraph(words, of: selection, in: textView, theme: theme)
            }
        }
        put(words, at: selection, selecting: selected, in: textView, theme: theme)
    }

    static func applyTextUrl(_ url: String?, in textView: UITextView, theme: Theme) {
        guard let selection = selectedWords(in: textView) else { return }
        let words = NSMutableAttributedString(attributedString: textView.textStorage.attributedSubstring(from: selection))
        let all = NSRange(location: 0, length: words.length)
        if let url, !url.isEmpty {
            words.addAttribute(MessageTextAttributes.textUrl, value: url, range: all)
        } else {
            words.removeAttribute(MessageTextAttributes.textUrl, range: all)
        }
        put(words, at: selection, selecting: selection, in: textView, theme: theme)
    }

    // MARK: Undo

    /// Puts formatted words in place of a stretch of the text, as one step of undo. Undoing goes through here too, which
    /// gives redo. A step is reversed exactly, so those typed before it still point at the right places.
    private static func put(_ words: NSAttributedString, at range: NSRange, selecting selection: NSRange,
                            in textView: UITextView, theme: Theme) {
        let storage = textView.textStorage
        let before = storage.attributedSubstring(from: range)
        let selectionBefore = textView.selectedRange
        if before.string != words.string {
            // Through the field, which otherwise forgets the steps of the typing before; its own step would be a second
            // one for the same change.
            guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
                  let end = textView.position(from: start, offset: range.length),
                  let place = textView.textRange(from: start, to: end) else { return }
            textView.undoManager?.disableUndoRegistration()
            textView.replace(place, withText: words.string)
            textView.undoManager?.enableUndoRegistration()
        }
        // Where only the marks differ the letters stay, and with them a half-typed word.
        storage.beginEditing()
        words.enumerateAttributes(in: NSRange(location: 0, length: words.length)) { attributes, part, _ in
            storage.setAttributes(attributes, range: NSRange(location: range.location + part.location, length: part.length))
        }
        storage.endEditing()
        if textView.selectedRange != selection { textView.selectedRange = selection }
        refreshAttributes(in: textView, theme: theme)

        let after = NSRange(location: range.location, length: words.length)
        textView.undoManager?.registerUndo(withTarget: textView) { textView in
            // The text may have been replaced from outside (a sent message, another draft): then nothing is undone.
            guard NSMaxRange(after) <= textView.textStorage.length,
                  textView.textStorage.mutableString.substring(with: after) == words.string else { return }
            put(before, at: after, selecting: selectionBefore, in: textView, theme: theme)
            if before.string != words.string { textView.delegate?.textViewDidChange?(textView) }
        }
    }

    // MARK: Selection

    private static func selectedWords(in textView: UITextView) -> NSRange? {
        let selection = textView.selectedRange
        let length = textView.textStorage.length
        guard selection.length > 0, selection.location >= 0, selection.location <= length,
              selection.length <= length - selection.location else { return nil }
        return selection
    }

    private static func isPresent(_ key: NSAttributedString.Key, throughout range: NSRange, of text: NSAttributedString) -> Bool {
        var isEverywhere = true
        text.enumerateAttribute(key, in: range) { value, _, stop in
            guard value == nil else { return }
            isEverywhere = false
            stop.pointee = true
        }
        return isEverywhere
    }

    /// A covered word has no visible code style, so the two cannot be on the same letters.
    private static func rivals(of key: NSAttributedString.Key) -> [NSAttributedString.Key] {
        switch key {
        case MessageTextAttributes.code, MessageTextAttributes.pre: return [MessageTextAttributes.spoiler]
        case MessageTextAttributes.spoiler: return [MessageTextAttributes.code, MessageTextAttributes.pre]
        default: return []
        }
    }

    /// Adds plain line feeds around the words where the text has none, and returns by how much the words moved.
    private static func separateParagraph(_ words: NSMutableAttributedString, of range: NSRange, in textView: UITextView,
                                          theme: Theme) -> Int {
        let lineFeed: unichar = 0x0A
        let text = textView.textStorage.mutableString
        let end = NSMaxRange(range)
        let lineBreak = NSAttributedString(string: "\n", attributes: makeLook(theme).plain)
        if end < text.length, text.character(at: end) != lineFeed { words.append(lineBreak) }
        guard range.location > 0, text.character(at: range.location - 1) != lineFeed else { return 0 }
        words.insert(lineBreak, at: 0)
        return 1
    }

    // MARK: Look

    private static func makeLook(_ theme: Theme) -> FormatLook {
        FormatLook(baseFont: theme.baseFont,
                   boldFont: ChatMessageCell.boldFont(matching: theme.baseFont),
                   italicFont: ChatMessageCell.italicFont(matching: theme.baseFont),
                   boldItalicFont: ChatMessageCell.boldItalicFont(matching: theme.baseFont),
                   monospaceFont: ChatMessageCell.monospaceFont(matching: theme.baseFont),
                   baseColor: theme.baseColor, linkColor: theme.linkColor)
    }

    private struct Repair {
        let range: NSRange
        let stale: [NSAttributedString.Key]
        let wanted: [NSAttributedString.Key: Any]
    }

    /// Everything that can change how a character looks, except the paragraph style (see `paragraphRepairs`).
    private static let characterLookKeys: [NSAttributedString.Key] = [
        .font, .foregroundColor, .underlineStyle, .strikethroughStyle, .link,
        .backgroundColor, .underlineColor, .strikethroughColor, .strokeColor, .strokeWidth, .shadow, .textEffect,
        .kern, .tracking, .ligature, .baselineOffset, .obliqueness, .expansion, .writingDirection, .attachment,
    ]

    /// Where the text system swaps the font for one that has the character (emoji), it keeps the asked one here.
    private static let requestedFontKey = NSAttributedString.Key("NSOriginalFont")

    private static func characterRepairs(in storage: NSTextStorage, look: FormatLook) -> [Repair] {
        var repairs: [Repair] = []
        storage.enumerateAttributes(in: NSRange(location: 0, length: storage.length)) { attributes, range, _ in
            var wanted = look.attributes(for: FormatMarks(attributes))
            wanted[.paragraphStyle] = nil
            let stale = characterLookKeys.filter { attributes[$0] != nil && wanted[$0] == nil }
            let isRight = stale.isEmpty && wanted.allSatisfy { key, value in
                let present = key == .font ? attributes[requestedFontKey] ?? attributes[key] : attributes[key]
                return looksSame(present, value)
            }
            guard !isRight else { return }
            // The kept font goes too: next to a new font it would be out of date.
            repairs.append(Repair(range: range, stale: stale + [requestedFontKey], wanted: wanted))
        }
        return repairs
    }

    /// The text system spreads the style of a paragraph's first character over all of it. The same is asked
    /// for here; anything else would be found "wrong" again at every key press.
    private static func paragraphRepairs(in storage: NSTextStorage) -> [Repair] {
        let text = storage.mutableString
        var repairs: [Repair] = []
        var start = 0
        while start < storage.length {
            let paragraph = text.paragraphRange(for: NSRange(location: start, length: 0))
            let isBlock = FormatMarks(storage.attributes(at: start, effectiveRange: nil)).isBlock
            let wanted: NSParagraphStyle = isBlock ? FormatLook.blockParagraph : .default
            var isRight = true
            storage.enumerateAttribute(.paragraphStyle, in: paragraph) { value, _, stop in
                guard !((value as? NSParagraphStyle) ?? .default).isEqual(wanted) else { return }
                isRight = false
                stop.pointee = true
            }
            if !isRight {
                repairs.append(Repair(range: paragraph, stale: isBlock ? [] : [.paragraphStyle],
                                      wanted: isBlock ? [.paragraphStyle: wanted] : [:]))
            }
            start = max(NSMaxRange(paragraph), start + 1)
        }
        return repairs
    }

    private static func looksSame(_ present: Any?, _ wanted: Any) -> Bool {
        guard let present else { return false }
        if (present as AnyObject).isEqual(wanted) { return true }
        // Two dynamic colours made by the same code are not "equal", though they paint the same.
        guard let first = present as? UIColor, let second = wanted as? UIColor else { return false }
        return [UIUserInterfaceStyle.light, .dark].allSatisfy { style in
            let traits = UITraitCollection(userInterfaceStyle: style)
            return first.resolvedColor(with: traits).isEqual(second.resolvedColor(with: traits))
        }
    }
}

// MARK: - Markdown on send

enum MarkdownParser {
    static func convert(_ text: NSAttributedString) -> NSAttributedString {
        let units = Array(text.string.utf16)
        guard units.contains(where: MarkdownScanner.isMarkerUnit) else { return NSAttributedString(attributedString: text) }

        var scanner = MarkdownScanner(units: units, isFormatted: handFormatted(text))
        let matches = scanner.scan()
        guard !matches.isEmpty else { return NSAttributedString(attributedString: text) }

        let result = NSMutableAttributedString()
        var copied = 0
        func copy(upTo end: Int) {
            guard end > copied else { return }
            result.append(text.attributedSubstring(from: NSRange(location: copied, length: end - copied)))
        }
        for match in matches {
            copy(upTo: match.whole.lowerBound)
            let words = NSRange(location: match.content.lowerBound, length: match.content.count)
            let marked = NSMutableAttributedString(attributedString: text.attributedSubstring(from: words))
            marked.addAttribute(match.key, value: match.value, range: NSRange(location: 0, length: marked.length))
            result.append(marked)
            copied = match.whole.upperBound
        }
        copy(upTo: units.count)
        return result
    }

    /// For each character, whether it carries any state key.
    private static func handFormatted(_ text: NSAttributedString) -> [Bool] {
        var flags = [Bool](repeating: false, count: text.length)
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            guard MessageTextAttributes.ordered.contains(where: { attributes[$0] != nil }) else { return }
            for index in range.location..<NSMaxRange(range) { flags[index] = true }
        }
        return flags
    }
}

/// Reads the text once from left to right. Every cursor in it only moves forward, so a text full of
/// unclosed markers still takes linear time.
private struct MarkdownScanner {
    struct Match {
        let whole: Range<Int>       // with the markers
        let content: Range<Int>     // what stays
        let key: NSAttributedString.Key
        let value: Any
    }

    private static let backquote: UInt16 = 0x60
    private static let longestLanguage = 32

    private let units: [UInt16]
    private let isFormatted: [Bool]
    private var blockClosings = ClosingSearch(unit: MarkdownScanner.backquote, width: 3, forbidsSpaceBefore: false)
    private var inlineMarkers: [(closings: ClosingSearch, key: NSAttributedString.Key)] = [
        (ClosingSearch(unit: 0x2A, width: 2), MessageTextAttributes.bold),             // **
        (ClosingSearch(unit: 0x5F, width: 2), MessageTextAttributes.italic),           // __
        (ClosingSearch(unit: 0x7E, width: 2), MessageTextAttributes.strikethrough),    // ~~
        (ClosingSearch(unit: 0x7C, width: 2), MessageTextAttributes.spoiler),          // ||
        (ClosingSearch(unit: MarkdownScanner.backquote, width: 1), MessageTextAttributes.code),
    ]
    private var knownLineEnd = -1

    init(units: [UInt16], isFormatted: [Bool]) {
        self.units = units
        self.isFormatted = isFormatted
    }

    mutating func scan() -> [Match] {
        var matches: [Match] = []
        var index = 0
        while index < units.count {
            guard Self.isMarkerUnit(units[index]),
                  index == 0 || Self.isWhitespace(units[index - 1]),
                  let match = match(at: index) else {
                index += 1
                continue
            }
            // What was formatted by hand is left alone, together with its markers.
            if !isFormatted[match.whole].contains(true) { matches.append(match) }
            index = match.whole.upperBound
        }
        return matches
    }

    private mutating func match(at start: Int) -> Match? {
        // A block goes first: its marker begins with the one of inline code.
        if let block = codeBlock(at: start) { return block }
        return inline(at: start)
    }

    private mutating func inline(at start: Int) -> Match? {
        for index in inlineMarkers.indices {
            let marker = inlineMarkers[index].closings
            guard marker.matches(units, at: start) else { continue }
            let contentStart = start + marker.width
            guard contentStart < units.count, !Self.isWhitespace(units[contentStart]),
                  let closing = inlineMarkers[index].closings.first(from: contentStart + 1, in: units),
                  closing < lineEnd(from: start) else { return nil }
            let content = contentStart..<closing
            guard hasWords(content, besides: marker.unit) else { return nil }
            return Match(whole: start..<(closing + marker.width), content: content,
                         key: inlineMarkers[index].key, value: true)
        }
        return nil
    }

    private mutating func codeBlock(at start: Int) -> Match? {
        guard blockClosings.matches(units, at: start) else { return nil }
        let inside = start + blockClosings.width
        guard let closing = blockClosings.first(from: inside + 1, in: units) else { return nil }

        var content = inside..<closing
        var language = ""
        if let name = languageName(in: content) {
            language = String(decoding: units[name], as: UTF16.self)
            content = (name.upperBound + lineBreakLength(at: name.upperBound, before: closing))..<closing
        } else {
            content = (inside + lineBreakLength(at: inside, before: closing))..<closing
        }
        content = content.lowerBound..<(closing - lineBreakLength(endingAt: closing, after: content.lowerBound))
        guard hasWords(content, besides: Self.backquote) else { return nil }
        return Match(whole: start..<(closing + blockClosings.width), content: content,
                     key: MessageTextAttributes.pre, value: language)
    }

    /// A name counts as a language only if it has the first line for itself.
    private func languageName(in content: Range<Int>) -> Range<Int>? {
        let end = units[content].prefix(Self.longestLanguage + 1).firstIndex { !Self.isLanguageUnit($0) }
        guard let end, end > content.lowerBound, Self.isLineBreak(units[end]) else { return nil }
        return content.lowerBound..<end
    }

    /// Whether a pair holds more than further markers: a typed row such as `*****` is not markup.
    private func hasWords(_ content: Range<Int>, besides marker: UInt16) -> Bool {
        units[content].contains { $0 != marker }
    }

    // MARK: Lines

    /// The first line break at or after `index`, or the end of the text. Asked with growing indexes only.
    private mutating func lineEnd(from index: Int) -> Int {
        if knownLineEnd < index {
            knownLineEnd = units[index...].firstIndex(where: Self.isLineBreak) ?? units.count
        }
        return knownLineEnd
    }

    /// CR LF is one break.
    private func lineBreakLength(at index: Int, before end: Int) -> Int {
        guard index < end, Self.isLineBreak(units[index]) else { return 0 }
        return units[index] == 0x0D && index + 1 < end && units[index + 1] == 0x0A ? 2 : 1
    }

    private func lineBreakLength(endingAt end: Int, after start: Int) -> Int {
        guard end > start, Self.isLineBreak(units[end - 1]) else { return 0 }
        return units[end - 1] == 0x0A && end - 2 >= start && units[end - 2] == 0x0D ? 2 : 1
    }

    // MARK: Characters

    static func isMarkerUnit(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x2A, 0x5F, 0x7E, 0x7C, 0x60: return true      // * _ ~ | `
        default: return false
        }
    }

    static func isLineBreak(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x0A...0x0D, 0x85, 0x2028, 0x2029: return true
        default: return false
        }
    }

    static func isWhitespace(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x09, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000: return true
        default: return isLineBreak(unit)
        }
    }

    private static func isLanguageUnit(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: return true    // 0-9 A-Z a-z
        case 0x2B, 0x23, 0x2E, 0x5F, 0x2D: return true             // + # . _ -
        default: return false
        }
    }
}

/// Finds the places where one marker may close. It remembers how far it has read and never goes back.
private struct ClosingSearch {
    let unit: UInt16
    let width: Int
    var forbidsSpaceBefore = true
    private var position = 0

    init(unit: UInt16, width: Int, forbidsSpaceBefore: Bool = true) {
        self.unit = unit
        self.width = width
        self.forbidsSpaceBefore = forbidsSpaceBefore
    }

    func matches(_ units: [UInt16], at index: Int) -> Bool {
        guard index + width <= units.count else { return false }
        return (index..<(index + width)).allSatisfy { units[$0] == unit }
    }

    /// The nearest closing marker at or after `minimum`, which must be above zero and must not decrease.
    mutating func first(from minimum: Int, in units: [UInt16]) -> Int? {
        position = max(position, minimum)
        while position + width <= units.count {
            if canClose(units, at: position) { return position }
            position += 1
        }
        return nil
    }

    private func canClose(_ units: [UInt16], at index: Int) -> Bool {
        guard matches(units, at: index) else { return false }
        if forbidsSpaceBefore, MarkdownScanner.isWhitespace(units[index - 1]) { return false }
        let next = index + width
        guard next < units.count else { return true }
        switch units[next] {
        case 0x2E, 0x2C, 0x3A, 0x3B, 0x21, 0x3F: return true    // . , : ; ! ?
        default: return MarkdownScanner.isWhitespace(units[next])
        }
    }
}
