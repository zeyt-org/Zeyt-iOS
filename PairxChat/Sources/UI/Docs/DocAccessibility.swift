import UIKit

/// VoiceOver in the document: the text view reads the text; headings, lists and links
/// are reachable by the rotor, a task is marked by an action (its round check is drawn, not a view), and the
/// co-authors' carets are not read at all.
extension DocEditorView {
    func setUpAccessibility() {
        textView.accessibilityCustomRotors = [
            paragraphRotor(.heading) { $0.headingLevel != nil },
            paragraphRotor(.list) { $0.isList },
            linkRotor(),
            objectRotor(.table) { $0.attachments.tables[$1]?.orderedCells ?? [] },
            objectRotor(.image) { editor, id in editor.attachments.images[id].map { [$0.focusTarget] } ?? [] },
        ]
        updateAccessibilityActions()
    }

    /// The caret's paragraph is a task: «Отметить выполненной» or «Снять отметку».
    func updateAccessibilityActions() {
        // «Открыть комментарий» for every role: «Просмотр» reads comments too.
        textView.accessibilityCustomActions = structureActions() + commentActions
    }

    /// The caret's paragraph: a numbered item's numbering, a task's check.
    private func structureActions() -> [UIAccessibilityCustomAction] {
        guard store.role.edits, storage.length > 0 else { return [] }
        let at = min(textView.selectedRange.location, storage.length - 1)
        guard let block = (storage.attribute(.docBlock, at: at, effectiveRange: nil) as? DocBlockBox)?.block else { return [] }
        if case .numbered = block.kind {
            let start = (storage.string as NSString).paragraphRange(for: NSRange(location: at, length: 0)).location
            return [
                UIAccessibilityCustomAction(name: Strings.Docs.restartNumbering) { [weak self] _ in
                    try? self?.model.restartList(at: UInt32(start)); self?.pull(); return true
                },
                UIAccessibilityCustomAction(name: Strings.Docs.continueNumbering) { [weak self] _ in
                    try? self?.model.continueList(at: UInt32(start)); self?.pull(); return true
                },
            ]
        }
        guard case .task(let done) = block.kind else { return [] }
        let p = (storage.string as NSString).paragraphRange(for: NSRange(location: at, length: 0))
        return [
            UIAccessibilityCustomAction(name: done ? Strings.Docs.taskUndone : Strings.Docs.taskDone) { [weak self] _ in
                guard let self else { return false }
                try? self.model.setBlock(from: UInt32(p.location), to: UInt32(p.location), block: DocBlock(kind: .task(done: !done), depth: block.depth, list: block.list))
                self.pull()
                return true
            },
        ]
    }

    private func textRange(_ range: NSRange) -> UITextRange? {
        guard let start = textView.position(from: textView.beginningOfDocument, offset: range.location),
              let end = textView.position(from: start, offset: range.length) else { return nil }
        return textView.textRange(from: start, to: end)
    }

    private func startOffset(_ predicate: UIAccessibilityCustomRotorSearchPredicate) -> Int? {
        guard let range = predicate.currentItem.targetRange else { return nil }
        return textView.offset(from: textView.beginningOfDocument, to: range.start)
    }

    private func paragraphRotor(_ type: UIAccessibilityCustomRotor.SystemRotorType, _ match: @escaping (DocBlock) -> Bool) -> UIAccessibilityCustomRotor {
        UIAccessibilityCustomRotor(systemType: type) { [weak self] predicate in
            MainActor.assumeIsolated {
                guard let self else { return nil }
                let text = self.storage.string as NSString
                guard text.length > 0 else { return nil }
                let forward = predicate.searchDirection == .next
                var at: Int
                if let start = self.startOffset(predicate) {
                    let current = text.paragraphRange(for: NSRange(location: min(start, text.length - 1), length: 0))
                    at = forward ? NSMaxRange(current) : current.location - 1
                } else {
                    at = forward ? 0 : text.length - 1
                }
                while at >= 0, at < text.length {
                    let p = text.paragraphRange(for: NSRange(location: at, length: 0))
                    if let block = (self.storage.attribute(.docBlock, at: p.location, effectiveRange: nil) as? DocBlockBox)?.block,
                       match(block), p.length > 1, let range = self.textRange(NSRange(location: p.location, length: p.length - 1)) {
                        return UIAccessibilityCustomRotorItemResult(targetElement: self.textView, targetRange: range)
                    }
                    at = forward ? NSMaxRange(p) : p.location - 1
                }
                return nil
            }
        }
    }

    /// Tables' cells and pictures live inside the text view, which VoiceOver reads as one element: the rotor reaches
    /// them in the document's order.
    private func objectRotor(_ type: UIAccessibilityCustomRotor.SystemRotorType,
                             _ elements: @escaping (DocEditorView, String) -> [UIView]) -> UIAccessibilityCustomRotor {
        UIAccessibilityCustomRotor(systemType: type) { [weak self] predicate in
            MainActor.assumeIsolated {
                guard let self else { return nil }
                var targets: [UIView] = []
                self.storage.enumerateAttribute(.docObject, in: NSRange(location: 0, length: self.storage.length)) { value, _, _ in
                    if let id = value as? String { targets += elements(self, id) }
                }
                guard !targets.isEmpty else { return nil }
                let current = (predicate.currentItem.targetElement as? UIView).flatMap { view in targets.firstIndex { $0 === view } }
                let next: Int
                switch (current, predicate.searchDirection) {
                case (nil, .next): next = 0
                case (nil, _): next = targets.count - 1
                case (let i?, .next): next = i + 1
                case (let i?, _): next = i - 1
                }
                guard targets.indices.contains(next) else { return nil }
                return UIAccessibilityCustomRotorItemResult(targetElement: targets[next], targetRange: nil)
            }
        }
    }

    private func linkRotor() -> UIAccessibilityCustomRotor {
        UIAccessibilityCustomRotor(systemType: .link) { [weak self] predicate in
            MainActor.assumeIsolated {
                guard let self else { return nil }
                var links: [NSRange] = []
                self.storage.enumerateAttribute(.link, in: NSRange(location: 0, length: self.storage.length)) { value, range, _ in
                    if value != nil { links.append(range) }
                }
                let start = self.startOffset(predicate)
                let next: NSRange?
                if predicate.searchDirection == .next {
                    next = links.first { start == nil || $0.location > start! }
                } else {
                    next = links.last { start == nil || $0.location < start! }
                }
                guard let next, let range = self.textRange(next) else { return nil }
                return UIAccessibilityCustomRotorItemResult(targetElement: self.textView, targetRange: range)
            }
        }
    }
}
