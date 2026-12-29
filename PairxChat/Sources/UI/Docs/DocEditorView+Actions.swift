import PhotosUI
import UIKit

/// What the keyboard bar, the «Aa» sheet and the edit menu do. Every action is one model call (or a
/// few, grouped by the model's undo), then the model's delta is shown.
extension DocEditorView {
    /// The state of the bar's buttons and of «Aa»: what the selection has (Word, Docs: «Ж» is pressed on bold text).
    struct Selection: Equatable {
        var bold = false
        var italic = false
        var underline = false
        var strike = false
        var font = DocFont.system
        var color: DocColor?
        var highlight: DocColor?
        var block = DocBlock.paragraph
        var align = DocAlign.left
        var canUndo = false
        var canRedo = false
    }

    /// Read from the storage's model attributes (`.zeytDoc`), not from the model: it runs on every selection change.
    var selectionState: Selection {
        var state = Selection()
        state.canUndo = model.canUndo()
        state.canRedo = model.canRedo()
        let length = storage.length
        guard length > 0 else { return state }
        let range = textView.selectedRange
        let at = max(0, min(range.location, length - 1))
        state.block = (storage.attribute(.docBlock, at: at, effectiveRange: nil) as? DocBlockBox)?.block ?? .paragraph
        state.align = DocStorage.align(storage, at: at)
        var marks: [DocAttrs] = []
        if range.length > 0 {
            storage.enumerateAttribute(.zeytDoc, in: range) { value, run, _ in
                guard let attrs = (value as? DocAttrsBox)?.attrs, attrs.object == nil, attrs.block == nil else { return }
                marks.append(attrs)
            }
        } else {
            var typed = (textView.typingAttributes[.zeytDoc] as? DocAttrsBox)?.attrs ?? .plain
            if let v = pendingMarks[.bold] { typed.bold = v }
            if let v = pendingMarks[.italic] { typed.italic = v }
            if let v = pendingMarks[.underline] { typed.underline = v }
            if let v = pendingMarks[.strike] { typed.strike = v }
            marks = [typed]
        }
        guard let first = marks.first else { return state }
        state.bold = marks.allSatisfy(\.bold)
        state.italic = marks.allSatisfy(\.italic)
        state.underline = marks.allSatisfy(\.underline)
        state.strike = marks.allSatisfy(\.strike)
        state.font = marks.allSatisfy { $0.font == first.font } ? first.font : .system
        state.color = marks.allSatisfy { $0.color == first.color } ? first.color : nil
        state.highlight = marks.allSatisfy { $0.highlight == first.highlight } ? first.highlight : nil
        return state
    }

    // MARK: - Marks

    /// The focused cell's marks; nil outside a table.
    var cellMarks: DocAttrs? {
        guard let focused = attachments.focused, let cell = attachments.tables[focused.table]?.focusedCell else { return nil }
        let text = cell.textStorage
        guard text.length > 0 else { return DocAttrs.with(bold: focused.row == 0) }
        let at = min(max(cell.selectedRange.location - (cell.selectedRange.length == 0 ? 1 : 0), 0), text.length - 1)
        return (text.attribute(.zeytDoc, at: at, effectiveRange: nil) as? DocAttrsBox)?.attrs ?? .plain
    }

    /// Bold, italic, underline, strikethrough: on or off by what the selection has.
    func toggle(_ mark: DocMark) {
        guard store.role.edits else { return }
        let current = cellMarks ?? {
            let s = selectionState
            return DocAttrs.with(bold: s.bold, italic: s.italic, underline: s.underline, strike: s.strike)
        }()
        let on: Bool
        switch mark {
        case .bold: on = !current.bold
        case .italic: on = !current.italic
        case .underline: on = !current.underline
        case .strike: on = !current.strike
        case .link, .font, .color, .highlight: return
        }
        set(mark, on: on)
        UIAccessibility.post(notification: .announcement, argument: on ? Strings.Docs.markOn(mark.title) : Strings.Docs.markOff(mark.title))
    }

    /// A mark on the selection (or the focused cell), or for what is typed next when nothing is selected.
    func set(_ mark: DocMark, on: Bool) {
        guard store.role.edits else { return }
        if let focused = attachments.focused, let cell = attachments.tables[focused.table]?.focusedCell {
            // In a cell: the selection, or the whole cell when nothing is selected.
            let range = cell.selectedRange.length > 0 ? cell.selectedRange : NSRange(location: 0, length: cell.textStorage.length)
            try? model.cellSetMark(id: focused.table, row: UInt32(focused.row), col: UInt32(focused.col), from: UInt32(range.location),
                                   to: UInt32(NSMaxRange(range)), mark: mark, on: on)
            pull()
            return
        }
        let range = textView.selectedRange
        if range.length == 0 {
            switch mark {
            case .bold, .italic, .underline, .strike:
                pendingMarks[mark] = on
                typingAttributesFromSelection()
                onSelection?()
                return
            default:
                break
            }
        }
        guard range.length > 0 else { return }
        try? model.setMark(from: UInt32(range.location), to: UInt32(NSMaxRange(range)), mark: mark, on: on)
        pull()
        textView.selectedRange = range
    }

    /// Typeface, text colour, highlight: nil takes the colour off.
    func setFont(_ font: DocFont) { set(.font(font: font), on: true) }
    func setColor(_ color: DocColor?) {
        if let color { set(.color(color: color), on: true) } else { set(.color(color: .gray), on: false) }
    }
    func setHighlight(_ color: DocColor?) {
        if let color { set(.highlight(color: color), on: true) } else { set(.highlight(color: .gray), on: false) }
    }

    func setAlign(_ align: DocAlign) {
        guard store.role.edits else { return }
        let selection = textView.selectedRange
        try? model.setAlign(from: UInt32(selection.location), to: UInt32(NSMaxRange(selection)), align: align)
        pull()
        textView.selectedRange = selection
    }

    // MARK: - Paragraphs

    /// The paragraphs of the selection, as the model counts them.
    private var paragraphs: (from: UInt32, to: UInt32) {
        let range = textView.selectedRange
        return (UInt32(range.location), UInt32(NSMaxRange(range)))
    }

    func setBlock(_ kind: DocBlockKind) {
        guard store.role.edits else { return }
        let current = selectionState.block
        // The same list again takes it off, as in Notes and Pages.
        let same: Bool
        switch (current.kind, kind) {
        case (.bullet, .bullet), (.numbered, .numbered), (.task, .task): same = true
        case (.heading(let a), .heading(let b)): same = a == b
        default: same = false
        }
        let next = same && kind != .paragraph ? DocBlock.paragraph : DocBlock(kind: kind, depth: kind.isListKind ? current.depth : 0)
        let selection = textView.selectedRange
        try? model.setBlock(from: paragraphs.from, to: paragraphs.to, block: next)
        pull()
        textView.selectedRange = selection
    }

    /// One level deeper or shallower; outside a list, deeper makes a bulleted item.
    func indent(_ delta: Int) {
        guard store.role.edits else { return }
        let block = selectionState.block
        let next: DocBlock
        if block.isList {
            let depth = Int(block.depth) + delta
            if depth < 0 { next = .paragraph } else { next = DocBlock(kind: block.kind, depth: UInt8(min(depth, 8)), list: block.list) }
        } else if delta > 0 {
            next = DocBlock(kind: .bullet, depth: 0)
        } else { return }
        let selection = textView.selectedRange
        try? model.setBlock(from: paragraphs.from, to: paragraphs.to, block: next)
        pull()
        textView.selectedRange = selection
    }

    // MARK: - Typing rules

    /// Enter and Backspace in lists and headings, Markdown marks at the start of a paragraph, deleting around objects.
    /// nil: an ordinary edit.
    func special(_ range: NSRange, _ text: String) -> Bool? {
        let string = storage.string as NSString
        guard string.length > 0 else { return nil }
        let p = string.paragraphRange(for: NSRange(location: min(range.location, string.length - 1), length: 0))
        let block = (storage.attribute(.docBlock, at: p.location, effectiveRange: nil) as? DocBlockBox)?.block ?? .paragraph
        let empty = p.length <= 1

        if text == "\n", range.length == 0, textView.markedTextRange == nil {
            // Enter in an empty item leaves the list (one level at a time), as Notes does.
            if (block.isList || block.kind == .quote || block.kind == .code), empty {
                let next = block.depth > 0 ? DocBlock(kind: block.kind, depth: block.depth - 1, list: block.list) : .paragraph
                try? model.setBlock(from: UInt32(p.location), to: UInt32(p.location), block: next)
                pull()
                return false
            }
            // After a heading comes text; after a done task, a new one to do.
            let resetsTo: DocBlock?
            switch block.kind {
            case .heading where range.location == NSMaxRange(p) - 1: resetsTo = .paragraph
            case .task(true): resetsTo = DocBlock(kind: .task(done: false), depth: block.depth, list: block.list)
            default: resetsTo = nil
            }
            if let resetsTo {
                do { try model.replace(from: UInt32(range.location), to: UInt32(range.location), text: "\n") } catch { return false }
                try? model.setBlock(from: UInt32(range.location + 1), to: UInt32(range.location + 1), block: resetsTo)
                // The text view puts the line break in itself, as with any typing: refusing its edit and redrawing
                // would take the keyboard's context, and fast typing after Enter would be «corrected» into one word
                // («First version of the text.» → «first.»). Both paragraphs take their look once it is in.
                let others = model.takeChanges().filter { if case .text(.local, _) = $0 { return false } else { return true } }
                unstyled = NSRange(location: range.location, length: 2)
                if !others.isEmpty { DispatchQueue.main.async { self.show(others, own: false) } }
                return true
            }
            return nil
        }

        if text.isEmpty, range.length == 1 {
            let deleted = string.character(at: range.location)
            // Backspace at the start of an item takes the list off first (Notes, Pages, Docs).
            if deleted == 0x0A, textView.selectedRange == NSRange(location: NSMaxRange(range), length: 0) {
                let current = string.paragraphRange(for: NSRange(location: NSMaxRange(range), length: 0))
                let b = (storage.attribute(.docBlock, at: min(current.location, string.length - 1), effectiveRange: nil) as? DocBlockBox)?.block ?? .paragraph
                if b.isList {
                    let next = b.depth > 0 ? DocBlock(kind: b.kind, depth: b.depth - 1, list: b.list) : DocBlock.paragraph
                    try? model.setBlock(from: UInt32(current.location), to: UInt32(current.location), block: next)
                    pull()
                    textView.selectedRange = NSRange(location: current.location, length: 0)
                    return false
                }
                // Backspace after a table or a picture glues nothing.
                if range.location > 0, storage.attribute(.docObject, at: range.location - 1, effectiveRange: nil) != nil {
                    return false
                }
            }
        }

        // Markdown at the start of a paragraph: «# », «- », «1. », «[] ».
        if text == " ", range.length == 0, textView.markedTextRange == nil, store.markdownShortcuts {
            let typed = string.substring(with: NSRange(location: p.location, length: range.location - p.location))
            let kind: DocBlockKind?
            switch typed {
            case "#": kind = .heading(level: 1)
            case "##": kind = .heading(level: 2)
            case "###": kind = .heading(level: 3)
            case "-", "*", "•": kind = .bullet
            case "1.", "1)": kind = .numbered
            case "[]", "[ ]": kind = .task(done: false)
            case "[x]", "[X]": kind = .task(done: true)
            case ">": kind = .quote
            case "```": kind = .code
            default: kind = nil
            }
            if let kind, block.kind == .paragraph {
                do { try model.replace(from: UInt32(p.location), to: UInt32(range.location), text: "") } catch { return nil }
                try? model.setBlock(from: UInt32(p.location), to: UInt32(p.location), block: DocBlock(kind: kind, depth: 0))
                pull(own: true, caret: p.location)
                return false
            }
        }
        return nil
    }

    // MARK: - Links

    func link(at range: NSRange) -> URL? {
        guard storage.length > 0 else { return nil }
        let at = min(range.location, storage.length - 1)
        return storage.attribute(.link, at: at, effectiveRange: nil) as? URL
    }

    /// «Ссылка»: the address for the selection, or the selected word.
    func askLink(range: NSRange) {
        guard store.role.edits else { return }
        var range = range
        var current: String?
        if let url = link(at: range) {
            var effective = NSRange()
            _ = storage.attribute(.link, at: min(range.location, storage.length - 1), longestEffectiveRange: &effective,
                                  in: NSRange(location: 0, length: storage.length))
            range = effective
            current = url.absoluteString
        } else if range.length == 0, let word = textView.tokenizer.rangeEnclosingPosition(
            textView.position(from: textView.beginningOfDocument, offset: range.location) ?? textView.beginningOfDocument,
            with: .word, inDirection: .storage(.backward)) {
            range = NSRange(location: textView.offset(from: textView.beginningOfDocument, to: word.start),
                            length: textView.offset(from: word.start, to: word.end))
        }
        guard range.length > 0 else { return }
        // Others may edit while the alert is open: the range is held by the model's cursors (its first and last
        // character), not by numbers that would point elsewhere by the time «Сохранить» is pressed.
        guard let first = try? model.cursor(at: UInt32(range.location), before: false),
              let last = try? model.cursor(at: UInt32(NSMaxRange(range) - 1), before: true) else { return }
        let alert = UIAlertController(title: current == nil ? Strings.Docs.addLink : Strings.Docs.editLink, message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = current
            field.placeholder = "https://"
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: Strings.Common.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: Strings.Docs.saveLink, style: .default) { [weak self, weak alert] _ in
            guard let self, var url = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else { return }
            if !url.contains(":") { url = "https://" + url }
            do {
                guard let from = self.model.resolve(cursor: first), let to = self.model.resolve(cursor: last), to >= from else { return }
                try self.model.setMark(from: from, to: to + 1, mark: .link(url: url), on: true)
                self.pull()
            } catch {
                self.store.say(.badLink)
            }
        })
        present?(alert)
    }

    func removeLink(range: NSRange) {
        guard link(at: range) != nil else { return }
        var effective = NSRange()
        _ = storage.attribute(.link, at: min(range.location, storage.length - 1), longestEffectiveRange: &effective,
                              in: NSRange(location: 0, length: storage.length))
        try? model.setMark(from: UInt32(effective.location), to: UInt32(NSMaxRange(effective)), mark: .link(url: ""), on: false)
        pull()
    }

    // MARK: - Objects

    /// The start of the paragraph after the caret's, where an object goes: a table or a picture is a paragraph of its
    /// own, below the line being written (an empty line takes it in its place).
    private var objectPlace: UInt32 {
        let string = storage.string as NSString
        let p = string.paragraphRange(for: NSRange(location: min(textView.selectedRange.location, max(string.length - 1, 0)), length: 0))
        return UInt32(p.length <= 1 ? p.location : NSMaxRange(p))
    }

    func insertTable() {
        guard store.role.edits else { return }
        var at = objectPlace
        // The table cannot be the last paragraph: the model always ends with an empty one after it.
        if at >= model.lengthUtf16() {
            try? model.replace(from: at - 1, to: at - 1, text: "\n")
            at = model.lengthUtf16() - 1
        }
        guard let id = try? model.insertTable(at: at, rows: 3, cols: 3) else { return }
        pull(own: true, caret: Int(at) + 2)
        // The first cell takes the caret, as in Notes.
        DispatchQueue.main.async { self.attachments.focus(table: id, row: 0, col: 0) }
    }

    func insertDivider() {
        guard store.role.edits else { return }
        var at = objectPlace
        if at >= model.lengthUtf16() {
            try? model.replace(from: at - 1, to: at - 1, text: "\n")
            at = model.lengthUtf16() - 1
        }
        guard (try? model.insertDivider(at: at)) != nil else { return }
        pull(own: true, caret: Int(at) + 2)
    }

    func insertImage(_ image: UIImage) {
        guard store.role.edits, let (ref, data) = attachments.store(image) else { return }
        var at = objectPlace
        if at >= model.lengthUtf16() {
            try? model.replace(from: at - 1, to: at - 1, text: "\n")
            at = model.lengthUtf16() - 1
        }
        guard (try? model.insertImage(at: at, image: ref)) != nil else { return }
        pull(own: true, caret: Int(at) + 2)
        // An account's document: sealed, sent, named as this document's, then in place of the local one (Core's
        // placePicture); shown from memory meanwhile.
        store.upload(ref, data: data) { [weak self] sealed in
            guard let self, let sealed else { return }
            if let shown = UIImage(data: data) { self.attachments.remember(shown, as: sealed) }
            self.pull()
        }
    }

    /// The object's character and its paragraph's end go together.
    func deleteObject(id: String) {
        let string = storage.string as NSString
        var found: Int?
        storage.enumerateAttribute(.docObject, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if value as? String == id { found = range.location; stop.pointee = true }
        }
        guard let at = found else { return }
        let end = at + 1 < string.length - 1 && string.character(at: at + 1) == 0x0A ? at + 2 : at + 1
        try? model.replace(from: UInt32(at), to: UInt32(end), text: "")
        pull(own: true, caret: at)
    }

    func pickPhoto() {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = attachments
        present?(picker)
    }

    // MARK: - Outline

    /// Scrolls to a heading of «Оглавление».
    func show(offset: Int) {
        let range = NSRange(location: min(offset, max(storage.length - 1, 0)), length: 0)
        textView.selectedRange = range
        textView.scrollRangeToVisible(range)
        if let tlm = textView.textLayoutManager, let tcs = tlm.textContentManager,
           let location = tcs.location(tcs.documentRange.location, offsetBy: range.location),
           let fragment = tlm.textLayoutFragment(for: location) {
            let y = fragment.layoutFragmentFrame.minY + textView.textContainerInset.top - textView.adjustedContentInset.top - 8
            textView.setContentOffset(CGPoint(x: 0, y: max(-textView.adjustedContentInset.top, y)), animated: true)
        }
    }

    func find() {
        if #available(iOS 16.0, *) { textView.findInteraction?.presentFindNavigator(showingReplace: store.role.edits) }
    }
}

extension DocBlockKind {
    var isListKind: Bool {
        switch self {
        case .bullet, .numbered, .task: return true
        case .paragraph, .heading, .quote, .code: return false
        }
    }
}

extension DocMark {
    var title: String {
        switch self {
        case .bold: return Strings.Docs.bold
        case .italic: return Strings.Docs.italic
        case .underline: return Strings.Docs.underline
        case .strike: return Strings.Docs.strikethrough
        case .link: return Strings.Docs.link
        case .font: return Strings.Docs.typeface
        case .color: return Strings.DocsColor.text
        case .highlight: return Strings.DocsColor.highlight
        }
    }
}

// MARK: - Paste with formatting

extension DocEditorView {
    /// The pasteboard's formatted text over the selection: DocPaste (Core/Docs) puts it into the model in one moment, one
    /// step of undo. False — nothing formatted to read: the text view pastes plain text itself.
    func pasteRich() -> Bool {
        guard store.role.edits else { return false }
        switch DocPasteboard.read(.general) {
        case .none:
            return false
        case .tooLarge:
            store.network(failed: .tooLarge)
            return true
        case .items(let items):
            // A caret after the last «\n» is the last paragraph's end for the model: DocPaste.apply counts from there.
            let range = textView.selectedRange
            do {
                let caret = try DocPaste.apply(items, to: model, from: UInt32(range.location), to: UInt32(NSMaxRange(range)))
                pull(own: true, caret: Int(caret))
                textView.scrollRangeToVisible(textView.selectedRange)
            } catch DocPaste.Failure.tooLarge {
                store.network(failed: .tooLarge)
            } catch {
                return false
            }
            return true
        }
    }
}

