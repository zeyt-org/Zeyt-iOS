import Combine
import UIKit

/// The document's text on TextKit 2: a `UITextView` whose storage follows the model.
///
/// - Own typing: the text view edits its storage itself (marked text, autocorrection, dictation and Writing Tools keep
///   working) and the same edit goes to `replace` at once; when the model normalises it (a table keeps its own
///   paragraph), the text view's edit is refused and the model's delta is shown instead.
/// - Others' edits and undo come as deltas from `takeChanges`: applied in one editing transaction, the selection and
///   the line at the top of the screen kept where they were.
/// - The storage carries the screen's attributes only; paragraphs touched by a change are styled again from the
///   model's runs, so the model is the one truth.
@MainActor final class DocEditorView: UIView {
    let model: DocTextModel
    let store: DocEditorStore
    let textView: DocTextView
    let cursors = DocCursorsView()
    let attachments: DocAttachments

    /// The header shrinks while scrolling down.
    var onScroll: ((_ offset: CGFloat, _ down: Bool) -> Void)?
    /// The keyboard bar follows the selection.
    var onSelection: (() -> Void)?
    /// The grey hints of an empty document (DocEditorView+Hints).
    let titleHint = UILabel(), bodyHint = UILabel()
    private var focusedNew = false
    /// A sheet or an alert the editor asks the screen for.
    var present: ((UIViewController) -> Void)?

    /// The bar over the keyboard, shared by the text and the table cells.
    private(set) lazy var bar = DocKeyboardBar(editor: self)
    /// The system formatting panel's delegate while it is shown.
    var formattingHolder: AnyObject?
    /// Marks chosen with an empty selection, for the next typed text (Word, Docs).
    var pendingMarks: [DocMark: Bool] = [:]
    /// Where typing left the caret: a selection change to there keeps `pendingMarks`.
    private var pendingAt = -1
    private var applying = false
    private var lastOffset: CGFloat = 0
    /// What the text view inserted itself and still needs styling, once marked text is done.
    var unstyled: NSRange?
    var storage: NSTextStorage { textView.textStorage }
    private weak var numberPress: UILongPressGestureRecognizer?
    private weak var checkTap: UITapGestureRecognizer?
    weak var commentTap: UITapGestureRecognizer?
    /// Resolved threads: their words lose the dotted line.
    var resolvedThreads: Set<String> = []
    var commentsWatch: AnyCancellable?
    /// The model's numbers of numbered items while a restyle runs: paragraph start → number.
    private var listNumbers: [UInt32: UInt32]?

    init(store: DocEditorStore) {
        self.store = store
        self.model = store.model
        textView = DocTextView(usingTextLayoutManager: true)
        attachments = DocAttachments(model: store.model, preview: store.preview)
        super.init(frame: .zero)
        attachments.loadBlob = { [weak store] ref in await store?.picture(ref) }
        backgroundColor = .appBackground
        configure()
        #if DEBUG
        DocBench.measureOpen({ reload() }, length: Int(store.model.lengthUtf16()))
        #else
        reload()
        #endif
    }

    #if DEBUG
    private var frames: DocBench.Frames?
    /// The measurements' part of `didMoveToWindow` (DocBench).
    private func benchMovedToWindow() {
        guard window != nil else { return }
        if DocBench.measuring, frames == nil {
            let frames = DocBench.Frames()
            frames.start(textView)
            self.frames = frames
        }
        if DocBench.axDump {
            // Every 5 s for a minute: the keyboard bar and the table's cells come and go.
            for i in 0..<12 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3 + Double(i) * 5) { [weak self] in
                    guard let window = self?.window else { return }
                    DocBench.dumpAccessibility(window)
                }
            }
        }
    }

    /// Scrolling stopped: the frames so far.
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { frames?.report() }
    #endif

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func configure() {
        textView.editor = self
        textView.delegate = self
        textView.backgroundColor = .appBackground
        textView.textColor = .pairxText
        textView.tintColor = .pairxText
        textView.adjustsFontForContentSizeCategory = true
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        // The caret and the selection's lower handle stay above the bar over the keyboard (review 1 п. 6):
        // the view ends at the bar, and the text keeps a margin over it when it scrolls itself to the caret.
        textView.contentInset.bottom = 24
        textView.verticalScrollIndicatorInsets.bottom = 8
        textView.textContainerInset = UIEdgeInsets(top: 12, left: DocTextStyle.margin - 5, bottom: 40, right: DocTextStyle.margin - 5)
        textView.linkTextAttributes = [.foregroundColor: UIColor.pairxAccent, .underlineStyle: NSUnderlineStyle.single.rawValue]
        textView.isEditable = store.role.edits
        textView.smartInsertDeleteType = .default
        if #available(iOS 16.0, *) { textView.isFindInteractionEnabled = true }
        textView.textLayoutManager?.delegate = self
        textView.accessibilityLabel = store.name
        textView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textView)
        NSLayoutConstraint.activate([
            textView.leadingAnchor.constraint(equalTo: leadingAnchor), textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.topAnchor.constraint(equalTo: topAnchor), textView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        cursors.editor = self
        textView.addSubview(cursors)
        attachments.editor = self
        if store.role.edits { textView.inputAccessoryView = bar }
        onSelection = { [weak self] in
            guard let self else { return }
            self.bar.update(); self.updateAccessibilityActions()
            self.store.selectionChanged(self.textView.selectedRange)
        }
        setUpAccessibility()

        let check = UITapGestureRecognizer(target: self, action: #selector(tapCheck(_:)))
        check.delegate = self
        textView.addGestureRecognizer(check)
        checkTap = check
        // A long press on a list's number: «Начать заново с 1», «Продолжить нумерацию».
        let number = UILongPressGestureRecognizer(target: self, action: #selector(pressNumber(_:)))
        number.delegate = self
        number.minimumPressDuration = 0.4
        textView.addGestureRecognizer(number)
        numberPress = number
        // A tap on commented text while reading opens its thread; while typing the tap places the caret and
        // «💬» on the bar opens it.
        let commentTap = UITapGestureRecognizer(target: self, action: #selector(tapComment(_:)))
        commentTap.delegate = self
        textView.addGestureRecognizer(commentTap)
        self.commentTap = commentTap
        watchComments()
        NotificationCenter.default.addObserver(self, selector: #selector(sizeCategoryChanged), name: UIContentSizeCategory.didChangeNotification, object: nil)
    }

    // MARK: - Whole document

    /// Everything again from the model: on opening, after `reset`, and when the storage and the model disagree.
    func reload() {
        let selection = textView.selectedRange
        applying = true
        storage.beginEditing()
        storage.setAttributedString(NSAttributedString(string: model.plainText()))
        storage.endEditing()
        restyle(NSRange(location: 0, length: storage.length))
        applying = false
        let length = storage.length
        textView.selectedRange = NSRange(location: min(selection.location, max(length - 1, 0)), length: 0)
        cursors.refresh()
        refreshHints()
    }

    @objc private func sizeCategoryChanged() { restyle(NSRange(location: 0, length: storage.length)); attachments.relayoutAll() }

    // MARK: - Styling from the model

    /// Styles the paragraphs `range` touches from the model's runs, then the list markers after them.
    func restyle(_ range: NSRange) {
        let text = storage.string as NSString
        guard text.length > 0 else { return }
        let paragraphs = text.paragraphRange(for: NSRange(location: min(range.location, text.length - 1),
                                                          length: min(range.length, text.length - min(range.location, text.length - 1))))
        let wasApplying = applying
        applying = true
        // Numbers only from the model (lists by id, «Начать заново с 1» lives there), once per restyle.
        listNumbers = Dictionary(model.listNumbers().map { ($0.at, $0.number) }, uniquingKeysWith: { a, _ in a })
        defer { listNumbers = nil }
        storage.beginEditing()
        var at = paragraphs.location
        while at < NSMaxRange(paragraphs) {
            let p = text.paragraphRange(for: NSRange(location: at, length: 0))
            style(paragraph: p)
            at = NSMaxRange(p)
        }
        // A numbered list after the change counts on: its markers again, up to the first paragraph outside a list.
        while at < text.length {
            let p = text.paragraphRange(for: NSRange(location: at, length: 0))
            guard let block = (storage.attribute(.docBlock, at: p.location, effectiveRange: nil) as? DocBlockBox)?.block, block.isList else { break }
            style(paragraph: p)
            at = NSMaxRange(p)
        }
        speakStructure(NSRange(location: paragraphs.location, length: at - paragraphs.location))
        markVersionChanges(NSRange(location: paragraphs.location, length: at - paragraphs.location))
        storage.endEditing()
        applying = wasApplying
        typingAttributesFromSelection()
    }

    private func style(paragraph p: NSRange) {
        guard p.length > 0, let runs = try? model.runsIn(from: UInt32(p.location), to: UInt32(NSMaxRange(p))) else { return }
        let end = runs.last?.attrs
        let block = end?.block ?? .paragraph
        let marker = block.marker(number: Int(listNumbers?[UInt32(p.location)] ?? 1))
        apply(runs, at: p.location, block: block, align: end?.align ?? .left, marker: marker)
    }

    /// VoiceOver reads the structure with the text: a heading's level, an item's place in its list
    /// («пункт 2 из 3»), a task's state — on the paragraph's characters, so reading by line or by paragraph says it.
    /// After styling, over whole lists: an item's place depends on its neighbours.
    private func speakStructure(_ range: NSRange) {
        let text = storage.string as NSString
        guard text.length > 0 else { return }
        func block(_ q: NSRange) -> DocBlock? { (storage.attribute(.docBlock, at: q.location, effectiveRange: nil) as? DocBlockBox)?.block }
        var start = text.paragraphRange(for: NSRange(location: min(range.location, text.length - 1), length: 0)).location
        while start > 0, block(text.paragraphRange(for: NSRange(location: start - 1, length: 0)))?.isList == true {
            start = text.paragraphRange(for: NSRange(location: start - 1, length: 0)).location
        }
        var at = start
        let limit = min(NSMaxRange(range), text.length)
        while at < text.length {
            let p = text.paragraphRange(for: NSRange(location: at, length: 0))
            guard let b = block(p) else { at = NSMaxRange(p); continue }
            if at >= limit, !b.isList { break }
            let spoken = NSRange(location: p.location, length: max(p.length - 1, 1))
            storage.removeAttribute(.accessibilityTextHeadingLevel, range: spoken)
            storage.removeAttribute(.accessibilityTextCustom, range: spoken)
            if let level = b.headingLevel {
                storage.addAttribute(.accessibilityTextHeadingLevel, value: level, range: spoken)
            } else if b.isList {
                let (index, total) = listPlace(of: p, block: b)
                var words = [Strings.Docs.listItem(index, total)]
                if case .task(let done) = b.kind { words.append(done ? Strings.Docs.taskDoneState : Strings.Docs.taskUndoneState) }
                storage.addAttribute(.accessibilityTextCustom, value: words, range: spoken)
            }
            at = NSMaxRange(p)
        }
    }

    /// An item's place among the items of its list at its depth: the list goes on while paragraphs are list items no
    /// shallower than it.
    private func listPlace(of p: NSRange, block: DocBlock) -> (Int, Int) {
        let text = storage.string as NSString
        func sameList(_ q: NSRange) -> Bool? {
            guard let b = (storage.attribute(.docBlock, at: q.location, effectiveRange: nil) as? DocBlockBox)?.block, b.isList,
                  b.depth >= block.depth else { return nil }
            // Items count in their own list (the model's id), at their own level.
            if b.depth == block.depth, b.list != block.list || b.listFamily != block.listFamily { return nil }
            return b.depth == block.depth
        }
        var index = 1, total = 1
        var at = p.location
        while at > 0 {
            let prev = text.paragraphRange(for: NSRange(location: at - 1, length: 0))
            guard let counts = sameList(prev) else { break }
            if counts { index += 1; total += 1 }
            at = prev.location
        }
        at = NSMaxRange(p)
        while at < text.length {
            let next = text.paragraphRange(for: NSRange(location: at, length: 0))
            guard let counts = sameList(next) else { break }
            if counts { total += 1 }
            at = NSMaxRange(next)
        }
        return (index, total)
    }

    private func apply(_ runs: [DocRun], at start: Int, block: DocBlock, align: DocAlign, marker: String?) {
        var at = start
        for run in runs {
            let length = (run.text as NSString).length
            // A resolved thread leaves the document: no dotted line; the model keeps its anchor.
            var shown = run.attrs
            if !shown.comments.isEmpty { shown.comments = store.paper ? [] : shown.comments.filter { !resolvedThreads.contains($0) } }
            var attributes = DocTextStyle.attributes(shown, block: block, align: align, marker: marker)
            attributes[.zeytDoc] = DocAttrsBox(run.attrs)
            if let thread = shown.comments.first { attributes[.docComment] = thread }
            if let object = run.attrs.object { attributes[.attachment] = attachments.attachment(for: object) }
            else if run.text == "\u{FFFC}" { attributes[.attachment] = DocAttachments.nothing }
            storage.setAttributes(attributes, range: NSRange(location: at, length: length))
            at += length
        }
    }

    /// What was just typed into a paragraph, without a line break: only those characters from the model, with the
    /// paragraph's look already in the storage. The cost of a keystroke does not grow with its paragraph (§9 п. 6).
    func restyleTyped(_ range: NSRange) {
        let text = storage.string as NSString
        guard range.length > 0, NSMaxRange(range) < text.length,
              text.rangeOfCharacter(from: .newlines, options: [], range: range).location == NSNotFound,
              let end = DocStorage.paragraphEnd(storage, at: range.location),
              let runs = try? model.runsIn(from: UInt32(range.location), to: UInt32(NSMaxRange(range))) else {
            restyle(range)
            return
        }
        let block = end.block ?? .paragraph
        let marker = storage.attribute(.docMarker, at: text.paragraphRange(for: NSRange(location: range.location, length: 0)).location,
                                       effectiveRange: nil) as? String
        let wasApplying = applying
        applying = true
        storage.beginEditing()
        apply(runs, at: range.location, block: block, align: end.align ?? .left, marker: marker)
        // The typed characters say the paragraph's structure as the rest of it does.
        let first = text.paragraphRange(for: NSRange(location: range.location, length: 0)).location
        let from = first < range.location ? first : NSMaxRange(range)
        if from < text.length {
            for key in [NSAttributedString.Key.accessibilityTextHeadingLevel, .accessibilityTextCustom] {
                if let value = storage.attribute(key, at: from, effectiveRange: nil) { storage.addAttribute(key, value: value, range: range) }
            }
        }
        storage.endEditing()
        applying = wasApplying
        typingAttributesFromSelection()
    }


    // MARK: - Deltas

    /// Pulls the model's changes and shows them. `own`: the local text deltas too (when the text view refused its edit).
    func pull(own: Bool = false, caret: Int? = nil) {
        let changes = model.takeChanges()
        guard !changes.isEmpty else { return }
        show(changes, own: own, caret: caret)
    }

    func show(_ changes: [DocTextChange], own: Bool, caret: Int? = nil) {
        var selection = textView.selectedRange
        var touched: [NSRange] = []
        let anchor = topAnchorOffset()
        var anchorOffset = anchor?.offset
        var remoteText = false

        applying = true
        textView.inputDelegate?.textWillChange(textView)
        storage.beginEditing()
        for change in changes {
            switch change {
            case .text(let origin, let ops):
                if origin == .local && !own {
                    // The text view already holds it; only the restyled ranges matter.
                    var at = 0
                    for op in ops {
                        switch op {
                        case .retain(let n, let restyled):
                            if restyled { touched.append(NSRange(location: at, length: Int(n))) }
                            at += Int(n)
                        case .insert(let t, _): touched.append(NSRange(location: at, length: (t as NSString).length)); at += (t as NSString).length
                        case .delete: touched.append(NSRange(location: at, length: 0))
                        }
                    }
                    continue
                }
                remoteText = remoteText || origin == .remote
                // The shared half (Core/Docs, the Mac's too): the delta on the storage and the map of positions.
                // Restyled ranges are read from the model once the whole batch is in (all touched paragraphs below).
                let applied = DocStorage.apply(ops, to: storage)
                let map = applied.map
                func moved(_ r: NSRange) -> NSRange {
                    let start = map(r.location)
                    return NSRange(location: start, length: max(0, map(NSMaxRange(r)) - start))
                }
                selection = moved(selection)
                touched = touched.map(moved) + applied.touched + applied.restyled
                anchorOffset = anchorOffset.map(map)
            case .table(_, let id), .image(_, let id):
                attachments.reload(id)
            case .reset:
                storage.endEditing()
                textView.inputDelegate?.textDidChange(textView)
                applying = false
                reload()
                return
            }
        }
        storage.endEditing()
        for range in touched { restyle(range) }
        let length = storage.length
        if let caret { selection = NSRange(location: min(caret, max(length - 1, 0)), length: 0) }
        selection.location = min(selection.location, max(length - 1, 0))
        selection.length = min(selection.length, length - selection.location)
        if textView.selectedRange != selection {
            textView.inputDelegate?.selectionWillChange(textView)
            textView.selectedRange = selection
            textView.inputDelegate?.selectionDidChange(textView)
        }
        textView.inputDelegate?.textDidChange(textView)
        applying = false
        refreshHints()
        store.textChanged()
        if remoteText, let anchor, let anchorOffset { keepTop(anchor, at: anchorOffset) }
        if storage.length != Int(model.lengthUtf16()) {
            #if DEBUG
            if DocBench.measuring { NSLog("docbench resync: storage %d, model %d", storage.length, Int(model.lengthUtf16())) }
            #endif
            reload()
        }
        cursors.refresh()
        onSelection?()
    }

    // MARK: - The line at the top stays

    private func topAnchorOffset() -> (offset: Int, dy: CGFloat)? {
        guard let tlm = textView.textLayoutManager, let tcs = tlm.textContentManager else { return nil }
        let top = textView.contentOffset.y + textView.adjustedContentInset.top - textView.textContainerInset.top
        guard top > 0, let fragment = tlm.textLayoutFragment(for: CGPoint(x: 0, y: top)) else { return nil }
        let offset = tcs.offset(from: tcs.documentRange.location, to: fragment.rangeInElement.location)
        return (offset, top - fragment.layoutFragmentFrame.minY)
    }

    private func keepTop(_ anchor: (offset: Int, dy: CGFloat), at offset: Int) {
        guard let tlm = textView.textLayoutManager, let tcs = tlm.textContentManager,
              let location = tcs.location(tcs.documentRange.location, offsetBy: offset) else { return }
        tlm.ensureLayout(for: NSTextRange(location: location))
        guard let fragment = tlm.textLayoutFragment(for: location) else { return }
        let y = fragment.layoutFragmentFrame.minY + anchor.dy + textView.textContainerInset.top - textView.adjustedContentInset.top
        let maxY = max(textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom, -textView.adjustedContentInset.top)
        textView.contentOffset.y = min(max(y, -textView.adjustedContentInset.top), maxY)
    }

    // MARK: - Typing attributes

    func typingAttributesFromSelection() {
        let length = storage.length
        guard length > 0 else { return }
        let at = max(0, min(textView.selectedRange.location, length - 1))
        let block = (storage.attribute(.docBlock, at: at, effectiveRange: nil) as? DocBlockBox)?.block ?? .paragraph
        let end = DocStorage.paragraphEnd(storage, at: at)
        // What the model's growth rule gives the next character (bold, italic, underline, strike, typeface, colours).
        let location = textView.selectedRange.location
        let before = location > 0 ? DocStorage.attrs(storage, at: location - 1) : nil
        var attrs = (before?.block == nil ? before?.grown : nil) ?? .plain
        if let bold = pendingMarks[.bold] { attrs.bold = bold }
        if let italic = pendingMarks[.italic] { attrs.italic = italic }
        if let underline = pendingMarks[.underline] { attrs.underline = underline }
        if let strike = pendingMarks[.strike] { attrs.strike = strike }
        textView.typingAttributes = DocTextStyle.attributes(attrs, block: block, align: end?.align ?? .left, marker: nil)
    }

    // MARK: - The task check

    @objc private func pressNumber(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, let (offset, block) = check(at: gesture.location(in: textView)), case .numbered = block.kind else { return }
        askNumbering(at: offset)
    }

    /// The number's choices; also the VoiceOver action of a numbered item.
    func askNumbering(at offset: Int) {
        let sheet = UIAlertController(title: nil, message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: Strings.Docs.restartNumbering, style: .default) { [weak self] _ in
            try? self?.model.restartList(at: UInt32(offset)); self?.pull()
        })
        sheet.addAction(UIAlertAction(title: Strings.Docs.continueNumbering, style: .default) { [weak self] _ in
            try? self?.model.continueList(at: UInt32(offset)); self?.pull()
        })
        sheet.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        present?(sheet)
    }

    @objc private func tapCheck(_ gesture: UITapGestureRecognizer) {
        guard let (offset, block) = check(at: gesture.location(in: textView)), case .task(let done) = block.kind else { return }
        try? model.setBlock(from: UInt32(offset), to: UInt32(offset), block: DocBlock(kind: .task(done: !done), depth: block.depth, list: block.list))
        UISelectionFeedbackGenerator().selectionChanged()
        pull()
    }

    /// The task paragraph whose round check is under the point.
    func check(at point: CGPoint) -> (Int, DocBlock)? {
        guard store.role.edits, let tlm = textView.textLayoutManager, let tcs = tlm.textContentManager else { return nil }
        let inner = CGPoint(x: point.x - textView.textContainerInset.left, y: point.y - textView.textContainerInset.top)
        guard let fragment = tlm.textLayoutFragment(for: CGPoint(x: 60, y: inner.y)) as? DocParagraphFragment,
              let rect = fragment.checkRect() else { return nil }
        let local = CGPoint(x: inner.x - fragment.layoutFragmentFrame.minX, y: inner.y - fragment.layoutFragmentFrame.minY)
        guard rect.contains(local) else { return nil }
        let offset = tcs.offset(from: tcs.documentRange.location, to: fragment.rangeInElement.location)
        guard let block = (storage.attribute(.docBlock, at: offset, effectiveRange: nil) as? DocBlockBox)?.block else { return nil }
        return (offset, block)
    }

    // MARK: - Undo (the model's)

    func undo() { if (try? model.undo()) == true { pull(); textView.scrollRangeToVisible(textView.selectedRange) } }
    func redo() { if (try? model.redo()) == true { pull(); textView.scrollRangeToVisible(textView.selectedRange) } }

    /// A document just made opens with the caret and the keyboard in its title (as Notes and Google Docs);
    /// any other opens without the keyboard, which comes with a touch on the text.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        #if DEBUG
        benchMovedToWindow()
        #endif
        guard window != nil, store.request.created, store.role.edits, !focusedNew else { return }
        focusedNew = true
        textView.selectedRange = NSRange(location: 0, length: 0)
        textView.becomeFirstResponder()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cursors.frame = CGRect(origin: .zero, size: CGSize(width: textView.bounds.width, height: max(textView.contentSize.height, textView.bounds.height)))
        refreshHints()
    }
}

// MARK: - The text view's edits

extension DocEditorView: UITextViewDelegate {
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard !applying else { return true }
        guard store.role.edits else { return false }
        #if DEBUG
        DocBench.editBegan()
        #endif
        if let handled = special(range, text) { return handled }
        let before = storage.length
        let removed = range.length > 0 ? (storage.string as NSString).substring(with: range) : ""
        let removedBreak = removed.contains("\n") || removed.contains("\u{FFFC}")
        do {
            try model.replace(from: UInt32(range.location), to: UInt32(NSMaxRange(range)), text: text)
            #if DEBUG
            DocBench.lap("1 model")
            #endif
        } catch {
            return false
        }
        let length = (text as NSString).length
        // The model did what the text view is about to do: let it. Otherwise (normalisation) show the model's version.
        let same = Int(model.lengthUtf16()) == before - range.length + length
            && (length == 0 || (try? model.runsIn(from: UInt32(range.location), to: UInt32(range.location + length)))?.map(\.text).joined() == text)
        if same {
            // Marks chosen before typing go on what is typed, in the same unit of undo.
            if length > 0 {
                for (mark, on) in pendingMarks {
                    try? model.setMark(from: UInt32(range.location), to: UInt32(range.location + length), mark: mark, on: on)
                }
                pendingAt = range.location + length
            }
            let changes = model.takeChanges()
            // A deletion inside a paragraph leaves the rest as it was; across a line break or an object, the joined
            // paragraph takes its look again.
            unstyled = length == 0 && !removedBreak ? nil : NSRange(location: range.location, length: length)
            // Others' changes taken with it (none while composing, see DocEditorStore.composing) are shown after.
            let others = changes.filter { if case .text(.local, _) = $0 { return false } else { return true } }
            if !others.isEmpty { DispatchQueue.main.async { self.show(others, own: false) } }
            return true
        }
        // The caret goes after what was typed (as on the Mac): past a line break the model put before it (after a
        // table), not past one it put after it (before a table).
        let first = (try? model.runsIn(from: UInt32(range.location), to: UInt32(range.location + 1)))?.first?.text
        let ledBreak = first == "\n" && !text.hasPrefix("\n") && Int(model.lengthUtf16()) > before - range.length + length
        pull(own: true, caret: range.location + length + (ledBreak ? 1 : 0))
        return false
    }

    func textViewDidChange(_ textView: UITextView) {
        guard !applying else { return }
        store.composing = textView.markedTextRange != nil
        #if DEBUG
        DocBench.lap("2 textview")
        #endif
        if let range = unstyled, !store.composing {
            unstyled = nil
            restyleTyped(range)
            // A line break the text view put in itself: what is typed next takes the new paragraph's look.
            if (storage.string as NSString).rangeOfCharacter(from: .newlines, options: [], range: NSIntersectionRange(range, NSRange(location: 0, length: storage.length))).location != NSNotFound {
                typingAttributesFromSelection()
            }
        }
        #if DEBUG
        DocBench.lap("3 style")
        #endif
        if storage.length != Int(model.lengthUtf16()) {
            #if DEBUG
            if DocBench.measuring { NSLog("docbench resync: storage %d, model %d", storage.length, Int(model.lengthUtf16())) }
            #endif
            reload()
        }
        cursors.refresh()
        refreshHints()
        store.textChanged()
        #if DEBUG
        DocBench.lap("4 cursors")
        #endif
        onSelection?()
        #if DEBUG
        DocBench.lap("5 bar")
        DocBench.editEnded(storage: storage.length, model: Int(model.lengthUtf16()))
        #endif
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !applying else { return }
        // The model's text always ends with its last paragraph's «\n»: a caret past it (a tap below the text) is on a line
        // that does not exist, and what is typed there the model puts before the «\n» — the text view's own edit is then
        // refused and redrawn, and the keyboard, its context gone, takes everything typed since for one word and
        // «corrects» it on the next space («Stand check» → «Stand»). The caret goes back before the «\n» at once.
        let length = storage.length
        if textView.markedTextRange == nil, length > 0, textView.selectedRange.location == length,
           (storage.string as NSString).character(at: length - 1) == 0x0A {
            textView.selectedRange = NSRange(location: length - 1, length: 0)
            return
        }
        // The caret moved by typing keeps the chosen marks; moved elsewhere, it drops them.
        if textView.markedTextRange == nil, textView.selectedRange != NSRange(location: pendingAt, length: 0) { pendingMarks = [:] }
        typingAttributesFromSelection()
        onSelection?()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let y = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        defer { lastOffset = y }
        guard scrollView.isTracking || scrollView.isDecelerating else { return }
        // The bounce at the end is not a scroll up: the header stays as it is.
        let bottom = scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        guard scrollView.contentOffset.y <= bottom else { return }
        onScroll?(y, y > lastOffset)
    }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        var extra: [UIMenuElement] = []
        if store.role.edits {
            if let url = link(at: range) {
                extra.append(UIAction(title: Strings.Docs.openLink, image: UIImage(systemName: "safari")) { _ in UIApplication.shared.open(url) })
                extra.append(UIAction(title: Strings.Docs.editLink, image: UIImage(systemName: "pencil")) { [weak self] _ in guard let self else { return }; self.askLink(range: self.textView.selectedRange) })
                extra.append(UIAction(title: Strings.Docs.removeLink, image: UIImage(systemName: "link.badge.minus")) { [weak self] _ in guard let self else { return }; self.removeLink(range: self.textView.selectedRange) })
            }
            if range.length > 0 { extra.append(lookMenu()) }
            if link(at: range) == nil, range.length > 0 {
                extra.append(UIAction(title: Strings.Docs.link, image: UIImage(systemName: "link")) { [weak self] _ in guard let self else { return }; self.askLink(range: self.textView.selectedRange) })
            }
            // «Комментировать» in the edit menu, as Docs and Word.
            if range.length > 0 {
                extra.append(UIAction(title: Strings.Docs.comment, image: UIImage(systemName: "text.bubble")) { [weak self] _ in self?.comment() })
            }
        } else if let url = link(at: range) {
            extra.append(UIAction(title: Strings.Docs.openLink, image: UIImage(systemName: "safari")) { _ in UIApplication.shared.open(url) })
        }
        if let thread = thread(at: range.location) {
            extra.append(UIAction(title: Strings.Docs.openComment, image: UIImage(systemName: "text.bubble")) { [weak self] _ in self?.open(.thread(thread)) })
        }
        return UIMenu(children: suggestedActions + extra)
    }
}

// MARK: - Paragraph fragments

extension DocEditorView: NSTextLayoutManagerDelegate {
    nonisolated func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation,
                                       in textElement: NSTextElement) -> NSTextLayoutFragment {
        guard let paragraph = textElement as? NSTextParagraph, paragraph.attributedString.length > 0,
              let block = (paragraph.attributedString.attribute(.docBlock, at: 0, effectiveRange: nil) as? DocBlockBox)?.block,
              block.decorated else {
            return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
        }
        let fragment = DocParagraphFragment(textElement: textElement, range: textElement.elementRange)
        fragment.depth = Int(block.depth)
        switch block.kind {
        case .task(let done): fragment.decoration = .task(done)
        case .quote: fragment.decoration = .quote
        case .code: fragment.decoration = .code
        default: fragment.decoration = .marker(paragraph.attributedString.attribute(.docMarker, at: 0, effectiveRange: nil) as? String ?? "")
        }
        return fragment
    }
}

extension DocEditorView: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === commentTap { return commentThread(at: touch.location(in: textView)) != nil }
        guard let (_, block) = check(at: touch.location(in: textView)) else { return false }
        if gestureRecognizer === numberPress { if case .numbered = block.kind { return true } else { return false } }
        if case .task = block.kind { return true } else { return false }
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { false }
    /// On a check or a number the text view's own taps and loupe wait: otherwise they win the touch now and then, and
    /// the press only places the caret. Elsewhere these two do not take the touch at all, so nothing waits.
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === checkTap || gestureRecognizer === numberPress || gestureRecognizer === commentTap else { return false }
        return other !== checkTap && other !== numberPress && other !== commentTap && other.view === textView
    }
}

// MARK: - The text view

/// The model's undo, the keyboard's ⌘B and ⌘I, and the editor's own accessory bar.
final class DocTextView: UITextView {
    weak var editor: DocEditorView?
    private lazy var docUndo: DocUndoManager = {
        let manager = DocUndoManager()
        manager.editor = editor
        return manager
    }()

    override var undoManager: UndoManager? { docUndo }

    override func toggleBoldface(_ sender: Any?) { editor?.toggle(.bold) }
    override func toggleItalics(_ sender: Any?) { editor?.toggle(.italic) }
    override func toggleUnderline(_ sender: Any?) {}

    /// Formatted text (RTF, HTML from Word, Google Docs, Pages, Notes) goes through DocPaste as one step of undo; plain
    /// text takes the text view's own way.
    override func paste(_ sender: Any?) {
        if let editor, DocPasteboard.hasRich(.general), editor.pasteRich() { return }
        super.paste(sender)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(toggleBoldface(_:)), #selector(toggleItalics(_:)): return isEditable
        case #selector(toggleUnderline(_:)): return false
        default: return super.canPerformAction(action, withSender: sender)
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        guard isEditable else { return super.keyCommands }
        return (super.keyCommands ?? []) + [
            UIKeyCommand(title: Strings.Docs.bold, action: #selector(toggleBoldface(_:)), input: "b", modifierFlags: .command),
            UIKeyCommand(title: Strings.Docs.italic, action: #selector(toggleItalics(_:)), input: "i", modifierFlags: .command),
            UIKeyCommand(title: Strings.Docs.link, action: #selector(linkKey), input: "k", modifierFlags: .command),
        ]
    }

    @objc private func linkKey() { editor?.askLink(range: selectedRange) }
}

/// Undo is the model's: own edits only, grouped by the model. What the text view registers is dropped.
final class DocUndoManager: UndoManager {
    weak var editor: DocEditorView?

    override init() {
        super.init()
        disableUndoRegistration()
    }

    override var canUndo: Bool { MainActor.assumeIsolated { editor?.model.canUndo() ?? false } }
    override var canRedo: Bool { MainActor.assumeIsolated { editor?.model.canRedo() ?? false } }
    override func undo() { MainActor.assumeIsolated { editor?.undo() } }
    override func redo() { MainActor.assumeIsolated { editor?.redo() } }
    override func registerUndo(withTarget target: Any, selector: Selector, object anObject: Any?) {}
    override func enableUndoRegistration() {}
    override var undoActionName: String { "" }
    override var redoActionName: String { "" }
}

// MARK: - Typeface and colours

extension DocEditorView {
    /// «Оформление» in the selection's edit menu: the three typefaces, the nine text colours and highlights of the
    /// palette and «Без цвета». Checked as the selection has them.
    func lookMenu() -> UIMenu {
        let state = selectionState
        let fonts: [(DocFont, String)] = [(.system, Strings.Docs.fontSystem), (.serif, Strings.Docs.fontSerif), (.mono, Strings.Docs.fontMono)]
        let typeface = UIMenu(title: Strings.Docs.typeface, image: UIImage(systemName: "textformat"), children: fonts.map { font, title in
            UIAction(title: title, state: state.font == font ? .on : .off) { [weak self] _ in self?.setFont(font) }
        })
        func colours(_ title: String, symbol: String, chosen: DocColor?, highlight: Bool, set: @escaping (DocColor?) -> Void) -> UIMenu {
            var items: [UIMenuElement] = [UIAction(title: Strings.DocsColor.none, state: chosen == nil ? .on : .off) { _ in set(nil) }]
            for color in DocColor.allCases {
                let swatch = UIImage(systemName: highlight ? "square.fill" : "circle.fill")?
                    .withTintColor(DocTextStyle.color(color, highlight: highlight).resolvedColor(with: traitCollection), renderingMode: .alwaysOriginal)
                items.append(UIAction(title: color.title, image: swatch, state: chosen == color ? .on : .off) { _ in set(color) })
            }
            return UIMenu(title: title, image: UIImage(systemName: symbol), children: items)
        }
        return UIMenu(title: Strings.Docs.textLook, image: UIImage(systemName: "paintpalette"), children: [
            typeface,
            colours(Strings.DocsColor.text, symbol: "character", chosen: state.color, highlight: false) { [weak self] in self?.setColor($0) },
            colours(Strings.DocsColor.highlight, symbol: "highlighter", chosen: state.highlight, highlight: true) { [weak self] in self?.setHighlight($0) },
        ])
    }
}

extension DocColor {
    var title: String {
        switch self {
        case .gray: return Strings.DocsColor.gray
        case .brown: return Strings.DocsColor.brown
        case .orange: return Strings.DocsColor.orange
        case .yellow: return Strings.DocsColor.yellow
        case .green: return Strings.DocsColor.green
        case .blue: return Strings.DocsColor.blue
        case .purple: return Strings.DocsColor.purple
        case .pink: return Strings.DocsColor.pink
        case .red: return Strings.DocsColor.red
        }
    }
}

extension DocBlock {
    /// Bulleted, numbered and task items make separate lists.
    var listFamily: Int {
        switch kind {
        case .bullet: return 1
        case .numbered: return 2
        case .task: return 3
        default: return 0
        }
    }
}
